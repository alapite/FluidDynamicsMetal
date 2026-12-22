import Foundation
import MetalKit

extension SIMD4 where Scalar == Float {
    var xy: SIMD2<Float> { SIMD2(x, y) }
}

/// Shared helpers for the Fluid Lab release 2 and 3 GPU harnesses (test_lab_*.py).
func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
    if !condition() {
        FileHandle.standardError.write(("FAIL: " + message() + "\n").data(using: .utf8)!)
        exit(1)
    }
}

@MainActor
class LabCheck {
    let device: MTLDevice
    let metal: MetalDevice
    let n = ExperimentRecipes.gridSize
    var report: [String] = []

    init(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        metal = MetalDevice(device: device, library: library)
    }
    func note(_ line: String) { report.append(line); print(line) }
    func finish(_ command: MTLCommandBuffer) {
        command.commit(); command.waitUntilCompleted()
        require(command.status == .completed, "GPU failure: \(String(describing: command.error))")
    }
    func drainGPU() { finish(metal.newCommandBuffer()) }
    func spin(until condition: () -> Bool, _ what: String, timeout: TimeInterval = 15) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            require(Date() < deadline, "Timed out waiting for \(what)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }
    /// rg16Float texture from storage components (y down).
    func texture(_ values: [SIMD2<Float>]) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: n, height: n, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        let halves = values.flatMap { [Float16($0.x), Float16($0.y)] }
        halves.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
        return texture
    }
    /// r32Float texture (the pressure slab's format) from scalar values (y down).
    func scalarTexture(_ values: [Float]) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: n, height: n, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
        return texture
    }
    /// Storage velocity for a field given in mathematical components at texel centres (x right, y up).
    func field(_ f: (Double, Double) -> SIMD2<Double>) -> [SIMD2<Float>] {
        (0..<(n * n)).map { i in
            let x = Double(i % n) + 0.5, yUp = Double(n) - (Double(i / n) + 0.5)
            let u = f(x, yUp)
            return SIMD2(Float(u.x), Float(-u.y))
        }
    }
    /// rg16Float texels as (x, y); r32Float texels (pressure) as (value, 0).
    /// Fills a timing target with a colour no field uses, so `requireFieldDrawn` can tell a drawn frame from a skipped one.
    func markUndrawn(_ target: MTLTexture) {
        let pass = MTLRenderPassDescriptor(), command = metal.newCommandBuffer()
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(1, 0, 1, 1)
        command.makeRenderCommandEncoder(descriptor: pass)!.endEncoding(); finish(command)
    }
    /// A timed frame must contain the field: a run that skips it is cheaper and makes every ratio against it wrong.
    func requireFieldDrawn(_ target: MTLTexture, _ what: String) {
        autoreleasepool {
            precondition(target.pixelFormat == .bgra8Unorm)
            let w = target.width, h = target.height, buffer = device.makeBuffer(length: w * h * 4, options: .storageModeShared)!
            let command = metal.newCommandBuffer(), blit = command.makeBlitCommandEncoder()!
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
            blit.endEncoding(); finish(command)
            let pixels = buffer.contents().bindMemory(to: UInt32.self, capacity: w * h)
            let undrawn = (0..<(w * h)).count { pixels[$0] == 0xFFFF00FF }
            require(undrawn == 0, "\(what): the timed frame never drew the field (\(undrawn) of \(w * h) pixels untouched)")
        }
    }
    func read(_ texture: MTLTexture) -> [SIMD2<Float>] {
        let w = texture.width, h = texture.height
        let buffer = device.makeBuffer(length: w * h * 4, options: .storageModeShared)!
        let command = metal.newCommandBuffer()
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding(); finish(command)
        if texture.pixelFormat == .r32Float {
            let floats = buffer.contents().bindMemory(to: Float.self, capacity: w * h)
            return (0..<(w * h)).map { SIMD2(floats[$0], 0) }
        }
        precondition(texture.pixelFormat == .rg16Float, "read() handles rg16Float and r32Float")
        let halves = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 2)
        return (0..<(w * h)).map { SIMD2(Float(halves[2 * $0]), Float(halves[2 * $0 + 1])) }
    }
    func readBuffer<T>(_ source: MTLBuffer, as: T.Type, count: Int) -> [T] {
        let shared = device.makeBuffer(length: source.length, options: .storageModeShared)!
        let command = metal.newCommandBuffer(); let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: source, sourceOffset: 0, to: shared, destinationOffset: 0, size: source.length); blit.endEncoding(); finish(command)
        let pointer = shared.contents().bindMemory(to: T.self, capacity: count)
        return (0..<count).map { pointer[$0] }
    }
    func lessonRenderer(_ lesson: ExperimentID, adjustment: ExperimentAdjustment? = nil) -> (Renderer, MTKView) {
        let view = MTKView(frame: .zero, device: device)
        let renderer = Renderer(metalView: view, metal: metal)
        renderer.selectMode(.experiment(lesson))
        if let adjustment { renderer.setExperimentAdjustment(adjustment) }
        return (renderer, view)
    }
    /// Advances a paused lesson by `count` accepted steps through the production draw path.
    func step(_ renderer: Renderer, _ view: MTKView, _ count: Int) {
        let target = renderer.state.stepCount + count
        for _ in 0..<count { renderer.requestSingleStep() }
        spin(until: { renderer.state.stepCount >= target }, "\(count) steps", timeout: 120)
        drainGPU()
    }
    /// Offscreen bgra8 render target and its pixels as (r, g, b, a) in [0, 1].
    func renderTarget(side: Int = 256) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)!
    }
    func pixels(_ target: MTLTexture) -> [SIMD4<Float>] {
        let w = target.width, h = target.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        return (0..<(w * h)).map { SIMD4(Float(bytes[4 * $0 + 2]), Float(bytes[4 * $0 + 1]), Float(bytes[4 * $0]), Float(bytes[4 * $0 + 3])) / 255 }
    }
    func rawPixels(_ target: MTLTexture) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: target.width * target.height * 4)
        bytes.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0) }
        return bytes
    }
}

/// Runs `body(check)` for the mode named on the command line and prints PASS on success.
@MainActor
func runLabHarness(_ modes: [String: (LabCheck) throws -> Void], make: (MTLDevice, MTLLibrary) -> LabCheck) throws {
    let device = MTLCreateSystemDefaultDevice()!
    let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
    let mode = CommandLine.arguments[2]
    guard let body = modes[mode] else { fatalError("Unknown mode \(mode)") }
    try body(make(device, library))
    print("PASS: \(mode)")
}
