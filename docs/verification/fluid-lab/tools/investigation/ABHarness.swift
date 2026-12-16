import Foundation
import MetalKit
@main @MainActor struct ABHarness {
    static func main() throws {
        let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
        let oldLib = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))   // old metallib
        let newLib = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[2]))   // current metallib
        func pipeline(_ lib: MTLLibrary, _ name: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: "vertexShader"); d.fragmentFunction = lib.makeFunction(name: name)
            d.colorAttachments[0].pixelFormat = .rg16Float; return try device.makeRenderPipelineState(descriptor: d)
        }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 256, height: 256, mipmapped: false); td.usage = [.shaderRead, .renderTarget]
        var textures = (0..<3).map { _ in device.makeTexture(descriptor: td)! }
        let verts: [Float] = [-1, -1, 0, 1, 1, -1, 1, 1, -1, 1, 0, 0, 1, 1, 1, 0]   // matches indexData order is irrelevant for timing
        struct Data { var raw = [Float](repeating: 0, count: 64) }
        var data = [Float](repeating: 0, count: 64); data[40] = 1 / 256; data[41] = 1 / 256; data[42] = 256; data[43] = 256
        _ = verts
        func run(_ passes: [MTLRenderPipelineState]) -> Double {
            var times: [Double] = []
            for _ in 0..<300 {
                let c = queue.makeCommandBuffer()!
                for p in passes {
                    let rp = MTLRenderPassDescriptor(); rp.colorAttachments[0].texture = textures[1]; rp.colorAttachments[0].loadAction = .dontCare; rp.colorAttachments[0].storeAction = .store
                    let e = c.makeRenderCommandEncoder(descriptor: rp)!; e.setRenderPipelineState(p)
                    e.setFragmentTexture(textures[0], index: 0); e.setFragmentTexture(textures[2], index: 1)
                    e.setFragmentBytes(&data, length: 256, index: 0); e.setVertexBytes(&data, length: 256, index: 0)
                    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6); e.endEncoding()
                    textures.swapAt(0, 1)
                }
                c.commit(); c.waitUntilCompleted(); times.append((c.gpuEndTime - c.gpuStartTime) * 1000)
            }
            let s = times.dropFirst(20).sorted(); return s[s.count / 2]
        }
        let jacobi = try pipeline(oldLib, "jacobi"), red = try pipeline(newLib, "pressureRed"), black = try pipeline(newLib, "pressureBlack")
        for round in 0..<3 {
            let a = run(Array(repeating: jacobi, count: 40)), b = run((0..<20).flatMap { _ in [red, black] })
            print(String(format: "round %d: 40 Jacobi passes median %.3f ms; 20 red-black sweeps (40 passes) median %.3f ms", round, a, b))
        }
    }
}
