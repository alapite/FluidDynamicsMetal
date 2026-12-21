import Foundation
import Metal
import simd
import ImageIO
import MetalKit
import UniformTypeIdentifiers

/// Fluid Lab H1–H2: volume rendering, clip plane, combined mode and streamtubes
/// (docs/3d-volume-contract.md). Usage: lab-volume <metallib> <mode>
@main @MainActor struct VolumeHarness {
    static func main() throws {
        try runLabHarness(["volume": { try ($0 as! VolumeCheck).volume() },
                           "ring": { try ($0 as! VolumeCheck).ring() },
                           "surface": { try ($0 as! VolumeCheck).surface() },
                           "lightingCost": { try ($0 as! VolumeCheck).performance(lighting: true) },
                           "tubes": { try ($0 as! VolumeCheck).tubes() },
                           "presentation": { try ($0 as! VolumeCheck).presentation() },
                           "timing": { try ($0 as! VolumeCheck).timing() },
                           "captures": { try ($0 as! VolumeCheck).captures() },
                           "interactive": { try ($0 as! VolumeCheck).interactive() },
                           "diagnostics": { try ($0 as! VolumeCheck).diagnostics() },
                           "transitions": { try ($0 as! VolumeCheck).transitions() },
                           "performance": { try ($0 as! VolumeCheck).performance() }],
                          make: { VolumeCheck(device: $0, library: $1) })
    }
}

/// Independent Double camera: rays come from the eye and the camera basis, not
/// from inverting the projection matrix that the shader uses.
struct HarnessCamera {
    let eye: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>
    let aspect: Double, near: Double, far: Double
    let halfFOV = Double.pi / 9

    init(eye: SIMD3<Double>, forward f: SIMD3<Double>, aspect: Double, near: Double = 0.05, far: Double = 10) {
        let forward = simd_normalize(f)
        let worldUp = abs(forward.y) > 0.99 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(0, 1, 0)
        right = simd_normalize(simd_cross(worldUp, forward)); up = simd_cross(forward, right)
        self.eye = eye; self.forward = forward; self.aspect = aspect; self.near = near; self.far = far
    }
    init(frame: CameraFrame3D, aspect: Double) {
        eye = SIMD3<Double>(frame.eye); right = SIMD3<Double>(frame.right); up = SIMD3<Double>(frame.up)
        forward = SIMD3<Double>(frame.forward); self.aspect = aspect; near = frame.near; far = frame.far
    }
    var worldToClip: simd_float4x4 {
        let view = simd_double4x4(rows: [SIMD4(right, -simd_dot(right, eye)), SIMD4(up, -simd_dot(up, eye)),
                                         SIMD4(forward, -simd_dot(forward, eye)), SIMD4(0, 0, 0, 1)])
        let s = 1 / tan(halfFOV)
        let projection = simd_double4x4(rows: [SIMD4(s / aspect, 0, 0, 0), SIMD4(0, s, 0, 0),
                                               SIMD4(0, 0, far / (far - near), -near * far / (far - near)), SIMD4(0, 0, 1, 0)])
        let m = projection * view
        return simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                       SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }
    /// Ray through a viewport position (pixels, top-left origin), starting on the near plane.
    func ray(_ x: Double, _ y: Double, width: Int, height: Int) -> (SIMD3<Double>, SIMD3<Double>) {
        let ndcX = x / Double(width) * 2 - 1, ndcY = 1 - y / Double(height) * 2
        let d = forward + ndcX * tan(halfFOV) * aspect * right + ndcY * tan(halfFOV) * up
        return (eye + near * d, simd_normalize(d))
    }
}

struct RayLimits {
    var clipAxis = 2, clipDepth = 0.5, clip = VolumeClip3D.off
    var occluderZ: Double? = nil   // an opaque plane z = constant covering the view
}

/// Path length inside [0,1]³ ∩ clip half-space, up to an opaque plane. nil when missed.
func pathInterval(_ o: SIMD3<Double>, _ d: SIMD3<Double>, _ limits: RayLimits) -> (Double, Double)? {
    var t0 = 0.0, t1 = Double.infinity
    for axis in 0..<3 {
        if abs(d[axis]) < 1e-15 {
            if o[axis] < 0 || o[axis] > 1 { return nil }
        } else {
            let a = (0 - o[axis]) / d[axis], b = (1 - o[axis]) / d[axis]
            t0 = max(t0, min(a, b)); t1 = min(t1, max(a, b))
        }
    }
    if limits.clip != .off {
        let axis = limits.clipAxis, keepAbove = limits.clip == .keepAbove
        if abs(d[axis]) < 1e-15 {
            if keepAbove ? o[axis] < limits.clipDepth : o[axis] > limits.clipDepth { return nil }
        } else {
            let t = (limits.clipDepth - o[axis]) / d[axis]
            if (d[axis] > 0) == keepAbove { t0 = max(t0, t) } else { t1 = min(t1, t) }
        }
    }
    if let z = limits.occluderZ, abs(d.z) > 1e-15 {
        let t = (z - o.z) / d.z
        if t > 0 { t1 = min(t1, t) }
    }
    return t1 > t0 ? (t0, t1) : nil
}

@MainActor final class VolumeCheck: LabCheck {
    func ring() throws {
        let x = 0.125, y = -0.25, z = -0.125, r = hypot(x,y)
        let g = exp(-(pow(r-0.22,2)+pow(z+0.15,2))/pow(0.055,2))
        require(abs(RingRecipe3D.source(5,2,3,n:8,axis:0) -
                    RingRecipe3D.profile(0.1875,y,z)*(-y)/hypot(0.1875,y)) < 1e-14, "x edge")
        require(abs(RingRecipe3D.source(5,2,3,n:8,axis:1) -
                    RingRecipe3D.profile(x,-0.1875,z)*x/hypot(x,-0.1875)) < 1e-14, "y edge")
        require(RingRecipe3D.source(5,2,3,n:8,axis:2) == 0 && abs(g-RingRecipe3D.profile(x,y,z)) < 1e-14, "profile")
        require(RingRecipe3D.make(n:8) != nil, "tiny-grid div curl")
        let start = Date()
        guard let seed = RingRecipe3D.cached else { fatalError("ring CG or div curl failed") }
        note("CG \(seed.relativeResidual), Double divergence \(seed.divergence), seed time \(Date().timeIntervalSince(start)) s")
        let initial = seed.fields
        for sign: Float in [1,-1] {
            let sim = try FluidSimulation3D(metal: metal)
            let input = Fluid3DInitialState(u: initial.u.map { sign*$0 }, v: initial.v.map { sign*$0 },
                                           w: initial.w.map { sign*$0 }, dye: initial.dye)
            var mass0 = 0.0, z0 = 0.0, displacement = 0.0, maxDiv: Float = 0
            for step in 0...120 {
                let c = metal.newCommandBuffer()
                let slot = try step == 0 ? sim.encodeReset(command:c, initialState:input) : sim.encodeStep(command:c)
                finish(c)
                let d = slot.diagnostics()
                require(d.failure == .none && d.converged && !d.capHit && d.trueResidualDTInf <= 1e-5 &&
                        d.projectedDivergenceDTInf <= 1e-5 && d.identityDTError <= 2e-5 && d.maximumWallNormalValue == 0,
                        "ring sign \(sign) step \(step) \(d)")
                maxDiv = max(maxDiv, Float(d.projectedDivergenceDTInf))
                guard step % 20 == 0 else { continue }
                func readField(_ field: VolumeField3D) throws -> [Float] {
                    let command = metal.newCommandBuffer()
                    let buffer = try field.encodeReadback(from: field.ping, command: command)
                    finish(command)
                    let values = try field.decodeReadback(buffer)
                    require(values.allSatisfy(\.isFinite), "nonfinite ring field")
                    return values
                }
                let dye = try readField(sim.dye)
                if step == 0 {
                    let u = try readField(sim.u), v = try readField(sim.v), w = try readField(sim.w)
                    var peak: Float = 0, symmetry: Float = 0
                    for k in 0..<64 { for j in 0..<64 { for i in 0..<64 {
                        let a = k*4160+j*65+i, b = k*4160+j*64+i, p = k*4096+j*64+i
                        let centre = SIMD3(u[a]+u[a+1],v[b]+v[b+64],w[p]+w[p+4096])*0.5
                        peak = max(peak,simd_length(centre))
                        symmetry = max(symmetry, abs(u[a]-v[k*4160+i*64+j]), abs(w[p]-w[k*4096+i*64+j]))
                    } } }
                    require(abs(peak-0.234375) < 2e-5 && symmetry < 2e-5, "peak \(peak) symmetry \(symmetry)")
                }
                var mass = 0.0, moment = 0.0, second = 0.0, wall = 0.0
                for p in dye.indices {
                    let i = p%64, j = (p/64)%64, k = p/4096
                    let dr = hypot(Double(i)-31.5,Double(j)-31.5) - 0.22*64
                    let value = Double(dye[p])
                    mass += value
                    moment += Double(k)*value
                    second += (dr*dr+Double(k*k))*value
                    if min(i,j,k) == 0 || max(i,j,k) == 63 { wall = max(wall,value) }
                }
                let centre = moment/mass
                if step == 0 { mass0 = mass; z0 = centre }
                let shift = (centre-z0)*Double(sign)
                if wall < 0.001 { displacement = max(displacement,shift) }
                note("sign \(sign) step \(step) dz \(centre-z0) cells loss \(1-mass/mass0) RMS core \(sqrt(second/mass-centre*centre)) cells wall \(wall) max dt div \(maxDiv)")
            }
            require(displacement >= 2, "insufficient pre-contact translation \(displacement)")
        }
    }
    // MARK: Helpers

    func dyeTexture(_ value: (Int, Int, Int) -> Float) -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .r32Float; d.width = 64; d.height = 64; d.depth = 64
        d.usage = [.shaderRead]; d.storageMode = .shared
        let texture = device.makeTexture(descriptor: d)!
        var values = [Float](repeating: 0, count: 64 * 64 * 64)
        for k in 0..<64 { for j in 0..<64 { for i in 0..<64 { values[(k * 64 + j) * 64 + i] = value(i, j, k) } } }
        values.withUnsafeBytes {
            texture.replace(region: MTLRegionMake3D(0, 0, 0, 64, 64, 64), mipmapLevel: 0, slice: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: 64 * 4, bytesPerImage: 64 * 64 * 4)
        }
        return texture
    }
    func faceTexture(width: Int, height: Int, depth: Int, _ value: (Int, Int, Int) -> Float) -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .r32Float; d.width = width; d.height = height; d.depth = depth
        d.usage = [.shaderRead]; d.storageMode = .shared
        let texture = device.makeTexture(descriptor: d)!
        var values = [Float](repeating: 0, count: width * height * depth)
        for k in 0..<depth { for j in 0..<height { for i in 0..<width { values[(k * height + j) * width + i] = value(i, j, k) } } }
        values.withUnsafeBytes {
            texture.replace(region: MTLRegionMake3D(0, 0, 0, width, height, depth), mipmapLevel: 0, slice: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4, bytesPerImage: width * height * 4)
        }
        return texture
    }
    func floatTarget(_ width: Int, _ height: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        return device.makeTexture(descriptor: d)!
    }
    func depthTexture(_ width: Int, _ height: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)!
    }
    func halfPixels(_ target: MTLTexture) -> [SIMD4<Float>] {
        let w = target.width, h = target.height
        var halves = [Float16](repeating: 0, count: w * h * 4)
        halves.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        return (0..<(w * h)).map { SIMD4(Float(halves[4 * $0]), Float(halves[4 * $0 + 1]), Float(halves[4 * $0 + 2]), Float(halves[4 * $0 + 3])) }
    }

    private var planePipeline: MTLRenderPipelineState?
    /// Writes depth for an opaque plane z = constant (or clears to 1 when nil).
    func fillDepth(_ depth: MTLTexture, camera: HarnessCamera, planeZ: Double?) {
        if planePipeline == nil {
            let source = """
            #include <metal_stdlib>
            using namespace metal;
            struct VOut { float4 position [[position]]; };
            vertex VOut harnessPlaneVertex(uint vid [[vertex_id]], constant float4x4 &m [[buffer(0)]], constant float &z [[buffer(1)]]) {
                float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u)) * 40.0f - 20.0f;
                VOut o; o.position = m * float4(c, z, 1.0f); return o;
            }
            fragment void harnessPlaneFragment() {}
            """
            let library = try! device.makeLibrary(source: source, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "harnessPlaneVertex")
            d.fragmentFunction = library.makeFunction(name: "harnessPlaneFragment")
            d.depthAttachmentPixelFormat = .depth32Float
            planePipeline = try! device.makeRenderPipelineState(descriptor: d)
        }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store; pass.depthAttachment.clearDepth = 1
        let command = metal.newCommandBuffer()
        let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
        if let planeZ {
            let state = MTLDepthStencilDescriptor(); state.depthCompareFunction = .lessEqual; state.isDepthWriteEnabled = true
            encoder.setDepthStencilState(device.makeDepthStencilState(descriptor: state))
            encoder.setRenderPipelineState(planePipeline!)
            encoder.setCullMode(.none)
            var m = camera.worldToClip, z = Float(planeZ)
            encoder.setVertexBytes(&m, length: 64, index: 0); encoder.setVertexBytes(&z, length: 4, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding(); finish(command)
    }

    func renderVolume(_ renderer: VolumeRenderer3D, dye: MTLTexture, camera: HarnessCamera, width: Int, height: Int,
                      settings: VolumeSettings3D, limits: RayLimits = RayLimits(), clear: SIMD4<Double> = .zero) throws -> [SIMD4<Float>] {
        let target = floatTarget(width, height), depth = depthTexture(width, height)
        fillDepth(depth, camera: camera, planeZ: limits.occluderZ)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: clear.x, green: clear.y, blue: clear.z, alpha: clear.w)
        let command = metal.newCommandBuffer()
        let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1)
        encoder.setViewport(viewport)
        let plane: InspectionPlane3D = limits.clipAxis == 2 ? .xy : limits.clipAxis == 1 ? .xz : .yz
        try renderer.encode(encoder: encoder, dye: dye, sceneDepth: depth, worldToClip: camera.worldToClip,
                            viewport: viewport, plane: plane, depth: Float(limits.clipDepth), clip: limits.clip, settings: settings)
        encoder.endEncoding(); finish(command)
        return halfPixels(target)
    }

    func surface() throws {
        let field = CurlField3D(metal: metal)!
        // Ω=(1,2,3), sampled independently at each normal face.
        let u = faceTexture(width:65,height:64,depth:64) { _,j,k in (2*Float(k)-3*Float(j)-0.5)/64 }
        let v = faceTexture(width:64,height:65,depth:64) { i,_,k in (3*Float(i)-Float(k)+1)/64 }
        let w = faceTexture(width:64,height:64,depth:65) { i,j,_ in (Float(j)-2*Float(i)-0.5)/64 }
        let command = metal.newCommandBuffer()
        try field.encode(command,u:u,v:v,w:w)
        let readback = try VolumeField3D(grid:.production,component:.cell,metal:metal)
        let copy = command.makeBlitCommandEncoder()!
        copy.copy(from: field.texture, to: readback.ping)
        copy.endEncoding()
        let buffer = try readback.encodeReadback(from:readback.ping,command:command)
        finish(command)
        let values = try readback.decodeReadback(buffer)
        var error: Float = 0
        for k in 1..<63 { for j in 1..<63 { for i in 1..<63 {
            error = max(error,abs(values[k*4096+j*64+i]-2*sqrt(Float(14))))
        } } }
        require(values.allSatisfy(\.isFinite) && error < 1e-5, "rigid curl \(error)")
        let sphere = dyeTexture { i,j,k in
            1 - simd_length(SIMD3(Float(i),Float(j),Float(k))-31.5)/64
        }
        let camera = HarnessCamera(eye:[0.5,0.5,-1],forward:[0,0,1],aspect:1)
        for hardware in [true,false] {
            let renderer = try VolumeRenderer3D(metal:metal,pixelFormat:.rgba16Float,hardwareFiltering:hardware)
            var settings = VolumeSettings3D.production
            settings.curlThreshold = 0.75
            settings.reportHitPosition = true
            func image(_ limits: RayLimits) throws -> [SIMD4<Float>] {
                try renderVolume(renderer,dye:sphere,camera:camera,width:65,height:65,settings:settings,limits:limits)
            }
            let pixels = try image(.init())
            var worst = 0.0, hits = 0
            for y in 0..<65 { for x in 0..<65 {
                let (o,d) = camera.ray(Double(x)+0.5,Double(y)+0.5,width:65,height:65)
                let b = simd_dot(o-0.5,d), discriminant = b*b-simd_length_squared(o-0.5)+0.0625
                if discriminant < 0.001 { continue }
                let expected = o + d*(-b-sqrt(discriminant))
                let pixel = pixels[y*65+x]
                require(pixel.w == 1, "sphere miss")
                worst = max(worst,abs(Double(pixel.z)-expected.z))
                hits += 1
            } }
            require(hits > 100 && worst <= 1.0/64, "sphere depth \(worst)")
            let mid = 32*65+32
            let front = try image(.init(occluderZ:0.2)), back = try image(.init(occluderZ:0.4))
            require(front[mid].w == 0 && back[mid] == pixels[mid], "opaque depth")
            for axis in 0...2 {
                for clip in [VolumeClip3D.keepAbove,.keepBelow] {
                    let clipped = try image(.init(clipAxis:axis,clipDepth:0.5,clip:clip))
                    let visible = clipped.filter { $0.w > 0 }
                    require(!visible.isEmpty && visible.allSatisfy { clip == .keepAbove ? $0[axis] >= 0.499 : $0[axis] <= 0.501 }, "clip \(axis) \(clip)")
                }
            }
            settings = .production
            let plain = try image(.init())
            settings.lightDye = true
            let lit = try image(.init())
            require(lit != plain && zip(lit,plain).allSatisfy { $0.w == $1.w && $0.x.isFinite }, "lit opacity")
            note("hardware \(hardware) rigid error \(error), sphere \(hits) hits worst depth \(worst), six clips and opacity passed")
        }
    }

    // MARK: H1 — volume reference

    func volume() throws {
        let hardware = try VolumeRenderer3D(metal: metal, pixelFormat: .rgba16Float)
        let manual = try VolumeRenderer3D(metal: metal, pixelFormat: .rgba16Float, hardwareFiltering: false)
        require(device.supports32BitFloatFiltering == hardware.usesHardwareFiltering, "Hardware filtering follows the device capability")
        note("device supports32BitFloatFiltering = \(device.supports32BitFloatFiltering)")
        let production = VolumeSettings3D.production
        require(production.absorption == 10 && production.stepLength == 1.0 / 128 && production.terminationTransmittance == 1.0 / 256,
                "Production volume constants match the contract")
        require(InspectionState3D().display == .slice && InspectionState3D().clip == .off && !InspectionState3D().showStreamtubes,
                "Slice stays the default; clip and streamtubes are off")

        // Empty cube: the volume pass leaves every pixel's bits unchanged.
        let empty = dyeTexture { _, _, _ in 0 }
        let defaultFrame = try Camera3D.frame(state: CameraState3D(), viewportSize: CGSize(width: 320, height: 240))
        let defaultCamera = HarnessCamera(frame: defaultFrame, aspect: 320.0 / 240)
        let clear = SIMD4<Double>(0.25, 0.5, 0.75, 1)
        for renderer in [hardware, manual] {
            let pixels = try renderVolume(renderer, dye: empty, camera: defaultCamera, width: 320, height: 240,
                                          settings: production, clear: clear)
            require(pixels.allSatisfy { $0 == SIMD4<Float>(clear) }, "Empty cube is transparent: every pixel keeps the clear colour exactly")
        }
        note("empty cube: 76800/76800 pixels unchanged (hardware and manual sampling)")

        // Uniform cube cases.
        func insideCamera(_ aspect: Double) -> HarnessCamera {
            HarnessCamera(eye: [0.5, 0.5, 0.5], forward: [0.3, 0.2, 1], aspect: aspect)
        }
        var zoomed = CameraState3D(); zoomed.setZoomPercent(150); zoomed.setYawDegrees(-140); zoomed.setElevationDegrees(-60)
        let wideFrame = try Camera3D.frame(state: zoomed, viewportSize: CGSize(width: 400, height: 160))
        var tallState = CameraState3D(); tallState.setZoomPercent(50); tallState.setYawDegrees(180); tallState.setElevationDegrees(75)
        let tallFrame = try Camera3D.frame(state: tallState, viewportSize: CGSize(width: 160, height: 400))
        let cases: [(String, HarnessCamera, Int, Int, RayLimits)] = [
            ("default outside 320×240", defaultCamera, 320, 240, RayLimits()),
            ("wide 400×160, zoom 150%, below", HarnessCamera(frame: wideFrame, aspect: 2.5), 400, 160, RayLimits()),
            ("tall 160×400, zoom 50%, above", HarnessCamera(frame: tallFrame, aspect: 0.4), 160, 400, RayLimits()),
            ("camera inside the cube", insideCamera(1.25), 200, 160, RayLimits()),
            ("grazing the top face (odd height)", HarnessCamera(eye: [0.5, 1, -1.5], forward: [0, 0, 1], aspect: 1), 161, 161, RayLimits()),
            ("opaque plane z = 0.5 (combined occlusion)", defaultCamera, 320, 240, RayLimits(occluderZ: 0.5)),
            ("clip XY keep z ≥ 0.3", defaultCamera, 320, 240, RayLimits(clipAxis: 2, clipDepth: 0.3, clip: .keepAbove)),
            ("clip YZ keep x ≤ 0.6", defaultCamera, 320, 240, RayLimits(clipAxis: 0, clipDepth: 0.6, clip: .keepBelow)),
            ("clip XZ keep y ≥ 0.45, inside", insideCamera(1), 160, 160, RayLimits(clipAxis: 1, clipDepth: 0.45, clip: .keepAbove)),
        ]
        print("| case | sampling | concentration | κ | Δs | hit pixels | compared | max opacity error | max colour error | missed pixels exact |")
        print("|---|---|---|---|---|---|---|---|---|---|")
        for (name, camera, width, height, limits) in cases {
            for (concentration, kappa) in [(Float(1), Float(0.8)), (Float(0.25), Float(3.2))] {
                let dye = dyeTexture { _, _, _ in concentration }
                let colour = FieldVisualization3D.encodedColor(for: concentration)
                for (renderer, label) in [(hardware, "hardware"), (manual, "manual")] {
                    for step in [Float(1.0 / 64), Float(1.0 / 256)] {
                        if label == "manual" && step != Float(1.0 / 64) { continue }
                        let settings = VolumeSettings3D(absorption: kappa, stepLength: step, terminationTransmittance: production.terminationTransmittance)
                        let pixels = try renderVolume(renderer, dye: dye, camera: camera, width: width, height: height, settings: settings, limits: limits)
                        var hits = 0, compared = 0, maxError = 0.0, maxColour = 0.0, missed = 0
                        for y in 0..<height {
                            for x in 0..<width {
                                let p = pixels[y * width + x]
                                require((0..<4).allSatisfy { p[$0].isFinite && p[$0] >= -1e-3 && p[$0] <= 1.001 },
                                        "\(name): finite, bounded output at (\(x), \(y)): \(p)")
                                let (o, d) = camera.ray(Double(x) + 0.5, Double(y) + 0.5, width: width, height: height)
                                let centre = pathInterval(o, d, limits)
                                let corners = [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)].map { dx, dy -> Double? in
                                    let (o, d) = camera.ray(Double(x) + dx, Double(y) + dy, width: width, height: height)
                                    return pathInterval(o, d, limits).map { $0.1 - $0.0 }
                                }
                                if centre == nil && corners.allSatisfy({ $0 == nil }) {
                                    missed += 1
                                    require(p == .zero, "\(name): a missed ray must leave the pixel exactly clear (\(x), \(y)): \(p)")
                                    continue
                                }
                                guard let centre else { continue }
                                hits += 1
                                let length = centre.1 - centre.0
                                let k = Double(kappa * concentration)
                                // Away from silhouettes: every corner hits and the expected opacity varies little across the pixel.
                                guard corners.allSatisfy({ $0 != nil }),
                                      corners.allSatisfy({ abs(exp(-k * $0!) - exp(-k * length)) < 0.05 }) else { continue }
                                compared += 1
                                let expected = 1 - exp(-k * length)
                                let error = abs(Double(p.w) - expected)
                                maxError = max(maxError, error)
                                require(error <= 0.01, "\(name), \(label), Δs \(step), c \(concentration): opacity \(p.w) vs analytic \(expected) at (\(x), \(y))")
                                for channel in 0..<3 {
                                    let e = abs(Double(p[channel]) - Double(colour[channel]) * Double(p.w))
                                    maxColour = max(maxColour, e)
                                    require(e <= 0.01, "\(name): premultiplied colour \(p) vs \(colour) × \(p.w) at (\(x), \(y))")
                                }
                            }
                        }
                        require(compared >= hits / 2 && compared > 500, "\(name): enough interior pixels compared (\(compared) of \(hits))")
                        print("| \(name) | \(label) | \(concentration) | \(kappa) | 1/\(Int((1 / step).rounded())) | \(hits) | \(compared) | \(String(format: "%.4f", maxError)) | \(String(format: "%.4f", maxColour)) | \(missed) |")
                    }
                }
            }
        }

        // A camera looking away from the cube misses everything.
        let away = HarnessCamera(eye: [0.5, 0.5, -1], forward: [0, 0, -1], aspect: 1)
        let full = dyeTexture { _, _, _ in 1 }
        let awayPixels = try renderVolume(hardware, dye: full, camera: away, width: 128, height: 128, settings: production, clear: clear)
        require(awayPixels.allSatisfy { $0 == SIMD4<Float>(clear) }, "A camera facing away leaves every pixel unchanged")
        note("camera facing away: 16384/16384 pixels unchanged")

        // Orientation and sampling: affine ramps along each axis against an independent fine-step integral.
        for axis in 0..<3 {
            let ramp = dyeTexture { i, j, k in 0.1 + 0.8 * (Float([i, j, k][axis]) + 0.5) / 64 }
            let camera = HarnessCamera(frame: defaultFrame, aspect: 320.0 / 240)
            let kappa = 2.0
            let settings = VolumeSettings3D(absorption: Float(kappa), stepLength: 1.0 / 128, terminationTransmittance: production.terminationTransmittance)
            for (renderer, label) in [(hardware, "hardware"), (manual, "manual")] {
                let pixels = try renderVolume(renderer, dye: ramp, camera: camera, width: 320, height: 240, settings: settings)
                var maxError = 0.0, compared = 0
                for y in stride(from: 2, to: 240, by: 3) {
                    for x in stride(from: 2, to: 320, by: 3) {
                        let (o, d) = camera.ray(Double(x) + 0.5, Double(y) + 0.5, width: 320, height: 240)
                        guard let (t0, t1) = pathInterval(o, d, RayLimits()), t1 - t0 > 0.05 else { continue }
                        let corners = [(0.0, 0.0), (1.0, 1.0), (1.0, 0.0), (0.0, 1.0)].allSatisfy { dx, dy in
                            let (o, d) = camera.ray(Double(x) + dx, Double(y) + dy, width: 320, height: 240)
                            return pathInterval(o, d, RayLimits()) != nil
                        }
                        guard corners else { continue }
                        var integral = 0.0
                        let n = 4000
                        for s in 0..<n {
                            let p = o + d * (t0 + (Double(s) + 0.5) / Double(n) * (t1 - t0))
                            let coordinate = min(63, max(0, p[axis] * 64 - 0.5))
                            integral += (0.1 + 0.8 * (coordinate + 0.5) / 64) * (t1 - t0) / Double(n)
                        }
                        let expected = 1 - exp(-kappa * integral)
                        let error = abs(Double(pixels[y * 320 + x].w) - expected)
                        maxError = max(maxError, error); compared += 1
                        require(error <= 0.01, "Ramp along axis \(axis), \(label): opacity \(pixels[y * 320 + x].w) vs \(expected) at (\(x), \(y))")
                    }
                }
                require(compared > 1000, "Ramp comparison covered the cube")
                note("ramp along axis \(["x", "y", "z"][axis]) (\(label)): \(compared) pixels, max opacity error \(String(format: "%.4f", maxError))")
            }
        }

        // Early termination: a saturated cube stops at transmittance ≤ 1/256, so opacity ≥ 0.996.
        let dense = try renderVolume(hardware, dye: full, camera: defaultCamera, width: 320, height: 240,
                                     settings: VolumeSettings3D(absorption: 200, stepLength: 1.0 / 128, terminationTransmittance: 1.0 / 256))
        var saturated: [Float] = []
        for y in 0..<240 { for x in 0..<320 {
            let (o, d) = defaultCamera.ray(Double(x) + 0.5, Double(y) + 0.5, width: 320, height: 240)
            if let (t0, t1) = pathInterval(o, d, RayLimits()), t1 - t0 >= 0.1 { saturated.append(dense[y * 320 + x].w) }
        } }
        // κL ≥ 20 makes the untruncated opacity 1 − 2e−9; termination may stop at transmittance 1/256.
        require(saturated.count > 1000 && saturated.allSatisfy { $0 >= 1 - 1.0 / 256 - 1e-3 && $0 <= 1.0005 },
                "Early termination leaves opacity at least 1 − 1/256 on long rays")
        note("early termination (κ = 200, rays ≥ 0.1 long): \(saturated.count) pixels, opacity \(saturated.min()!)…\(saturated.max()!)")
    }

    // MARK: H2 — streamtubes

    func tubes() throws {
        let tubes = try Streamtubes3D(metal: metal)
        require(Streamtubes3D.seedCount == 32 && Streamtubes3D.maxSegments == 128, "At most 32 seeds × 128 segments")

        // Seeds: a 6 × 6 sheet lattice without its corners, on the selected plane.
        for plane in InspectionPlane3D.allCases {
            for depth in [Float(0), 0.37, 1] {
                let seeds = Streamtubes3D.seeds(plane: plane, depth: depth)
                var expected: [SIMD3<Float>] = []
                for j in 0..<6 { for i in 0..<6 where !((i == 0 || i == 5) && (j == 0 || j == 5)) {
                    let s = (Float(i) + 0.5) / 6, t = (Float(j) + 0.5) / 6
                    switch plane {
                    case .xy: expected.append([s, t, depth])
                    case .xz: expected.append([s, depth, t])
                    case .yz: expected.append([depth, t, s])
                    }
                } }
                require(seeds == expected, "Seeds on plane \(plane) depth \(depth)")
            }
        }

        let uSize = (65, 64, 64), vSize = (64, 65, 64), wSize = (64, 64, 65)
        func field(_ f: @escaping (SIMD3<Double>) -> SIMD3<Double>) -> (MTLTexture, MTLTexture, MTLTexture) {
            let h = 1.0 / 64
            return (faceTexture(width: uSize.0, height: uSize.1, depth: uSize.2) { i, j, k in Float(f([Double(i) * h, (Double(j) + 0.5) * h, (Double(k) + 0.5) * h]).x) },
                    faceTexture(width: vSize.0, height: vSize.1, depth: vSize.2) { i, j, k in Float(f([(Double(i) + 0.5) * h, Double(j) * h, (Double(k) + 0.5) * h]).y) },
                    faceTexture(width: wSize.0, height: wSize.1, depth: wSize.2) { i, j, k in Float(f([(Double(i) + 0.5) * h, (Double(j) + 0.5) * h, Double(k) * h]).z) })
        }
        func trace(_ velocity: (MTLTexture, MTLTexture, MTLTexture), plane: InspectionPlane3D = .xy, depth: Float = 0.5) throws -> [[SIMD3<Float>]] {
            let command = metal.newCommandBuffer()
            try tubes.encodeTrace(command: command, u: velocity.0, v: velocity.1, w: velocity.2, plane: plane, depth: depth)
            finish(command)
            return tubes.tracedTubes()
        }

        // Zero flow and sub-threshold flow: no segments.
        for speed in [0.0, 5e-5] {
            let lines = try trace(field { _ in [speed, 0, 0] })
            require(lines.count == 32 && lines.allSatisfy { $0.count == 1 }, "Speed \(speed): tubes stop at near-zero velocity (\(lines.map(\.count)))")
        }
        let slow = try trace(field { _ in [2e-4, 0, 0] })
        require(slow.allSatisfy { $0.count > 1 }, "Speed 2e−4 is above the threshold and traces")
        note("zero flow and |u| = 5e−5: 0 segments for all 32 seeds; |u| = 2e−4 traces")

        // Constant flow: straight tubes, Δs spacing, ending on the boundary.
        print("| constant velocity | plane | seeds | segments (min–max) | max distance from line | max spacing error | max boundary error |")
        print("|---|---|---|---|---|---|---|")
        for (velocity, plane) in [(SIMD3<Double>(0.3, 0.1, 0.2), InspectionPlane3D.xy), ([-0.05, 0.4, -0.1], .xz), ([0, 0, -0.25], .xy), ([0.2, -0.2, 0.2], .yz)] {
            let lines = try trace(field { _ in velocity }, plane: plane, depth: 0.5)
            let direction = simd_normalize(velocity)
            var maxLine = 0.0, maxSpacing = 0.0, maxBoundary = 0.0
            for (index, line) in lines.enumerated() {
                let seed = SIMD3<Double>(Streamtubes3D.seeds(plane: plane, depth: 0.5)[index])
                require(SIMD3<Double>(line[0]) == seed, "Tube starts at its seed")
                // Exit distance along the line.
                var exit = Double.infinity
                for axis in 0..<3 where direction[axis] != 0 {
                    exit = min(exit, direction[axis] > 0 ? (1 - seed[axis]) / direction[axis] : -seed[axis] / direction[axis])
                }
                let ds = Double(Streamtubes3D.stepLength)
                let expectedSegments = min(128, Int((exit / ds - 1e-4).rounded(.up)))
                require(line.count - 1 == expectedSegments, "Constant flow \(velocity): \(line.count - 1) segments, expected \(expectedSegments)")
                for (k, point) in line.enumerated() {
                    let p = SIMD3<Double>(point), offset = p - seed
                    maxLine = max(maxLine, simd_length(offset - simd_dot(offset, direction) * direction))
                    if k > 0 {
                        let spacing = simd_distance(p, SIMD3<Double>(line[k - 1]))
                        if k < line.count - 1 || expectedSegments == 128 { maxSpacing = max(maxSpacing, abs(spacing - ds)) }
                        else { require(spacing <= ds + 1e-6, "Final segment is clipped to the boundary") }
                    }
                    require((0..<3).allSatisfy { p[$0] >= -1e-6 && p[$0] <= 1 + 1e-6 }, "Tube stays inside the cube")
                }
                if expectedSegments < 128 {
                    let last = SIMD3<Double>(line.last!)
                    let onBoundary = (0..<3).map { min(abs(last[$0]), abs(1 - last[$0])) }.min()!
                    maxBoundary = max(maxBoundary, onBoundary)
                }
            }
            require(maxLine < 2e-5 && maxSpacing < 2e-5 && maxBoundary < 2e-5, "Constant flow \(velocity) yields straight tubes ending on the boundary")
            let counts = lines.map { $0.count - 1 }
            print("| \(velocity) | \(plane) | 32 | \(counts.min()!)–\(counts.max()!) | \(Self.sci(maxLine)) | \(Self.sci(maxSpacing)) | \(Self.sci(maxBoundary)) |")
        }

        // Affine field against an independent Double midpoint trace, while the path stays one cell inside the walls.
        let affine: (SIMD3<Double>) -> SIMD3<Double> = { p in
            [0.12 + 0.20 * (p.y - 0.5) - 0.05 * (p.z - 0.5),
             0.05 + 0.10 * (p.z - 0.5) + 0.03 * (p.x - 0.5),
             0.09 - 0.15 * (p.x - 0.5) + 0.10 * (p.y - 0.5)]
        }
        let lines = try trace(field(affine), plane: .xy, depth: 0.4)
        var maxError = 0.0, comparedPoints = 0
        for (index, line) in lines.enumerated() {
            var p = SIMD3<Double>(Streamtubes3D.seeds(plane: .xy, depth: 0.4)[index])
            let ds = Double(Streamtubes3D.stepLength), h = 1.0 / 64
            for k in 1..<line.count {
                let v0 = affine(p), m = p + 0.5 * ds * simd_normalize(v0)
                let q = p + ds * simd_normalize(affine(m))
                guard (0..<3).allSatisfy({ q[$0] > h && q[$0] < 1 - h && m[$0] > h && m[$0] < 1 - h }) else { break }
                let error = simd_distance(q, SIMD3<Double>(line[k]))
                maxError = max(maxError, error); comparedPoints += 1
                require(error < 1e-4, "Affine trace seed \(index) point \(k): GPU \(line[k]) vs Double \(q)")
                p = q
            }
        }
        require(comparedPoints > 1000, "Affine comparison covered the tubes (\(comparedPoints) points)")
        note("affine field: \(comparedPoints) points match the independent Double midpoint trace, max error \(Self.sci(maxError))")
    }

    static func sci(_ x: Double) -> String { String(format: "%.2e", x) }

    // MARK: H1–H2 production presentation

    func readEvolution(_ simulation: FluidSimulation3D, _ tracers: TracerSystem3D) throws -> ([[UInt32]], [SIMD4<Float>]) {
        let command = metal.newCommandBuffer()
        var staged: [(VolumeField3D, MTLBuffer)] = []
        for field in [simulation.u, simulation.v, simulation.w, simulation.dye] {
            staged.append((field, try field.encodeReadback(from: field.ping, command: command)))
            staged.append((field, try field.encodeReadback(from: field.pong, command: command)))
        }
        let tracerBuffer = try tracers.encodeReadback(command: command)
        finish(command)
        return (try staged.map { try $0.0.decodeReadback($0.1).map(\.bitPattern) }, try tracers.decodeReadback(tracerBuffer))
    }

    func presentation() throws {
        let width = 512, height = 512
        let target = renderTarget(side: 512)
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1)
        var states: [InspectionState3D] = []
        for display in InspectionDisplay3D.allCases { for clip in VolumeClip3D.allCases { for plane in InspectionPlane3D.allCases {
            for tubes in [false, true] { for tracers in [false, true] {
                var s = InspectionState3D(); s.display = display; s.clip = clip; s.plane = plane
                s.showStreamtubes = tubes; s.showTracers = tracers; s.setDepth(0.2 + 0.1 * Double(plane.rawValue))
                s.camera.setYawDegrees(Double(states.count * 37 % 360) - 180); states.append(s)
            } }
        } } }

        // Evolution independence: 24 steps with no presentation versus every inspection state cycled between steps.
        func run(present: Bool) throws -> ([[UInt32]], [SIMD4<Float>], [SIMD4<Float>]) {
            let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
            let visualization = try FieldVisualization3D(metal: metal)
            if present { visualization.curlField = CurlField3D(metal: metal) }
            var command = metal.newCommandBuffer()
            try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
            let seeds = try readEvolution(simulation, tracers).1
            for step in 0..<24 {
                command = metal.newCommandBuffer()
                let status = try simulation.encodeStep(command: command)
                try tracers.encodeAdvance(command: command, simulation: simulation, status: status)
                if present {
                    for repeatIndex in 0..<3 {
                        try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                                           viewport: viewport, inspection: states[(step * 13 + repeatIndex * 41) % states.count],
                                                           pointScale: 2, increaseContrast: false)
                    }
                    var extra = InspectionState3D()
                    extra.display = .combined
                    extra.showStreamtubes = true
                    extra.showCurlSurface = step.isMultiple(of: 2)
                    extra.lightDye = !extra.showCurlSurface
                    try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers,
                        destination: target, viewport: viewport, inspection: extra, pointScale: 2, increaseContrast: false)
                }
                finish(command)
            }
            let (fields, positions) = try readEvolution(simulation, tracers)
            return (fields, positions, seeds)
        }
        let quiet = try run(present: false), shown = try run(present: true)
        require(quiet.0 == shown.0, "Presentation (display, clip, plane, tubes, tracer visibility) leaves every u/v/w/dye generation bit-identical")
        require(quiet.1.map { $0.x.bitPattern } == shown.1.map { $0.x.bitPattern } && quiet.1 == shown.1,
                "Hidden and shown tracers advance identically")
        let moved = zip(shown.1, shown.2).map { simd_distance($0.0, $0.1) }.max()!
        require(moved > 1e-3, "Tracers advanced while hidden (max displacement \(moved))")
        note("24 steps × 3 presentations of \(states.count) cycled states: evolution and tracers bit-identical to the unpresented run; tracers moved up to \(String(format: "%.4f", moved))")

        // Production images of the lesson at step 0.
        let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
        let visualization = try FieldVisualization3D(metal: metal)
        var command = metal.newCommandBuffer()
        try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
        func image(_ s: InspectionState3D, settings: VolumeSettings3D = .production, size: (Int, Int) = (512, 512), destination: MTLTexture? = nil) throws -> [UInt8] {
            let out = destination ?? target
            let command = metal.newCommandBuffer()
            try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: out,
                                               viewport: MTLViewport(originX: 0, originY: 0, width: Double(size.0), height: Double(size.1), znear: 0, zfar: 1),
                                               inspection: s, pointScale: 2, increaseContrast: false, volumeSettings: settings)
            finish(command)
            return rawPixels(out)
        }
        var base = InspectionState3D(); base.showTracers = false
        let slice = try image(base)
        var hidden = base
        hidden.lightDye = true
        hidden.showCurlSurface = true
        let hiddenSlice = try image(hidden)
        require(hiddenSlice == slice, "Slice must be bit-identical with volume options armed")
        var volumeState = base; volumeState.display = .volume
        var combinedState = base; combinedState.display = .combined
        let volumeImage = try image(volumeState), combinedImage = try image(combinedState)
        require(volumeImage != slice && combinedImage != slice && combinedImage != volumeImage, "Volume and Combined differ from Slice and from each other")
        // Outside the sheet's footprint, Combined and Volume trace identical rays.
        let frame = try Camera3D.frame(state: base.camera, viewportSize: CGSize(width: width, height: height))
        func footprint(_ s: InspectionState3D, inset: Double) -> (Int, Int) -> Bool {
            let corners: [SIMD2<Double>] = [(0, 0), (1, 0), (1, 1), (0, 1)].map { a, b in
                let world = s.plane.worldPosition(s: Float(a), t: Float(b), depth: Float(s.depth))
                let clip = frame.worldToClip * SIMD4<Float>(world, 1)
                return [Double((clip.x / clip.w + 1) * 0.5) * Double(width), Double((1 - clip.y / clip.w) * 0.5) * Double(height)]
            }
            return { x, y in
                let p = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                var sign = 0.0
                for i in 0..<4 {
                    let a = corners[i], b = corners[(i + 1) % 4], e = b - a
                    let cross = e.x * (p.y - a.y) - e.y * (p.x - a.x)
                    let distance = cross / simd_length(e)
                    if sign == 0 { sign = distance >= 0 ? 1 : -1 }
                    if distance * sign < inset { return false }
                }
                return true
            }
        }
        let outsideSheet = footprint(base, inset: -2)
        var outsideCompared = 0
        for y in 0..<height { for x in 0..<width where !outsideSheet(x, y) {
            let i = 4 * (y * width + x)
            require(combinedImage[i..<i + 4] == volumeImage[i..<i + 4], "Combined equals Volume outside the opaque sheet at (\(x), \(y))")
            outsideCompared += 1
        } }
        require(outsideCompared > 10000, "Outside-sheet comparison covered the view")
        note("Combined equals Volume at all \(outsideCompared) pixels outside the sheet footprint (rays not stopped by the sheet)")
        // An empty clip half-space shows no dye: keep z ≥ 1 and keep z ≤ 0 render identically.
        var clipAbove = volumeState; clipAbove.clip = .keepAbove; clipAbove.setDepth(1)
        var clipBelow = volumeState; clipBelow.clip = .keepBelow; clipBelow.setDepth(0)
        let emptyAbove = try image(clipAbove), emptyBelow = try image(clipBelow)
        require(emptyAbove == emptyBelow, "Empty clip half-spaces render identically")
        let dyeInEmpty = stride(from: 0, to: emptyAbove.count, by: 4).filter { i in
            let b = emptyAbove[i], g = emptyAbove[i + 1], r = emptyAbove[i + 2]
            return !(r == g && g == b)   // only black background and grey guides remain
        }.count
        require(dyeInEmpty == 0, "No dye colour when the clip keeps an empty half-space (\(dyeInEmpty) coloured pixels)")
        var halfClip = volumeState; halfClip.clip = .keepAbove; halfClip.setDepth(0.5)
        let halfImage = try image(halfClip)
        require(halfImage != volumeImage, "A clip through the dye changes the image")
        note("clip: empty half-spaces show only background and guides; a mid-depth clip changes the image")

        // Camera reversal: tubes behind the opaque sheet are hidden inside its footprint, visible after reversal.
        print("| w | camera yaw | changed pixels inside sheet | changed pixels outside sheet |")
        print("|---|---|---|---|")
        for wValue in [Float(0.3), -0.3] {
            command = metal.newCommandBuffer()
            try simulation.u.encodeUpload([Float](repeating: 0, count: 65 * 64 * 64), to: simulation.u.ping, command: command)
            try simulation.v.encodeUpload([Float](repeating: 0, count: 64 * 65 * 64), to: simulation.v.ping, command: command)
            try simulation.w.encodeUpload([Float](repeating: wValue, count: 64 * 64 * 65), to: simulation.w.ping, command: command)
            finish(command)
            var inside: [Double: Int] = [:]
            for yaw in [20.0, -160.0] {
                var s = base; s.camera.setYawDegrees(yaw); s.camera.setElevationDegrees(25)
                var withTubes = s; withTubes.showStreamtubes = true
                let plain = try image(s), tubed = try image(withTubes)
                let reversedFrame = try Camera3D.frame(state: s.camera, viewportSize: CGSize(width: width, height: height))
                let corners: [SIMD2<Double>] = [(0, 0), (1, 0), (1, 1), (0, 1)].map { a, b in
                    let clip = reversedFrame.worldToClip * SIMD4<Float>(Float(a), Float(b), 0.5, 1)
                    return [Double((clip.x / clip.w + 1) * 0.5) * Double(width), Double((1 - clip.y / clip.w) * 0.5) * Double(height)]
                }
                func insideSheet(_ x: Int, _ y: Int) -> Bool {
                    let p = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                    var sign = 0.0
                    for i in 0..<4 {
                        let a = corners[i], e = corners[(i + 1) % 4] - a
                        let distance = (e.x * (p.y - a.y) - e.y * (p.x - a.x)) / simd_length(e)
                        if sign == 0 { sign = distance >= 0 ? 1 : -1 }
                        if distance * sign < 2 { return false }
                    }
                    return true
                }
                var changedInside = 0, changedOutside = 0
                for y in 0..<height { for x in 0..<width {
                    let i = 4 * (y * width + x)
                    if plain[i..<i + 4] != tubed[i..<i + 4] { if insideSheet(x, y) { changedInside += 1 } else { changedOutside += 1 } }
                } }
                inside[yaw] = changedInside
                print("| \(wValue) | \(yaw) | \(changedInside) | \(changedOutside) |")
            }
            let (hiddenYaw, shownYaw) = wValue > 0 ? (20.0, -160.0) : (-160.0, 20.0)
            require(inside[shownYaw]! > 2000, "Tubes in front of the sheet are visible (\(inside[shownYaw]!) pixels)")
            require(Double(inside[hiddenYaw]!) <= 0.005 * Double(inside[shownYaw]!),
                    "Tubes behind the opaque sheet are hidden inside its footprint (\(inside[hiddenYaw]!) vs \(inside[shownYaw]!))")
        }
        note("camera reversal: tubes behind the sheet are hidden within its footprint and appear when the camera moves to the other side")

        // Zero viewport defers presentation without error.
        command = metal.newCommandBuffer()
        try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                           viewport: MTLViewport(originX: 0, originY: 0, width: 0, height: 0, znear: 0, zfar: 1),
                                           inspection: combinedState, pointScale: 2, increaseContrast: false)
        finish(command)

    }

    /// GPU time per frame on a 2560 × 1600 drawable; run without Metal validation.
    func timing() throws {
        let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
        let visualization = try FieldVisualization3D(metal: metal)
        var command = metal.newCommandBuffer()
        try tracers.encodeReset(command: command); finish(command)
        let large = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1600, mipmapped: false)
        large.usage = [.renderTarget]; large.storageMode = .private
        let big = device.makeTexture(descriptor: large)!
        // The lesson at step 48 gives a representative dye field.
        command = metal.newCommandBuffer(); try simulation.encodeReset(command: command); finish(command)
        for _ in 0..<48 { command = metal.newCommandBuffer(); _ = try simulation.encodeStep(command: command); finish(command) }
        print("| display | streamtubes | median GPU ms | max GPU ms |")
        print("|---|---|---|---|")
        for display in InspectionDisplay3D.allCases {
            for tubesShown in [false, true] {
                var s = InspectionState3D(); s.display = display; s.showStreamtubes = tubesShown
                var times: [Double] = []
                for index in 0..<13 {
                    let command = metal.newCommandBuffer()
                    try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: big,
                                                       viewport: MTLViewport(originX: 0, originY: 0, width: 2560, height: 1600, znear: 0, zfar: 1),
                                                       inspection: s, pointScale: 2, increaseContrast: false)
                    finish(command)
                    if index >= 3 { times.append((command.gpuEndTime - command.gpuStartTime) * 1000) }
                }
                times.sort()
                print("| \(display) | \(tubesShown) | \(String(format: "%.2f", times[times.count / 2])) | \(String(format: "%.2f", times.last!)) |")
            }
        }
    }

    /// Lesson images at step 48 for review, written as PNG to $VOLUME_CAPTURES (default .build/fluid-lab-evidence).
    func captures() throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VOLUME_CAPTURES"] ?? ".build/fluid-lab-evidence")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
        let visualization = try FieldVisualization3D(metal: metal)
        var command = metal.newCommandBuffer()
        try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
        for _ in 0..<48 {
            command = metal.newCommandBuffer()
            let status = try simulation.encodeStep(command: command)
            try tracers.encodeAdvance(command: command, simulation: simulation, status: status); finish(command)
        }
        let width = 900, height = 600
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]; d.storageMode = .shared
        let target = device.makeTexture(descriptor: d)!
        var cases: [(String, InspectionState3D)] = []
        var s = InspectionState3D(); cases.append(("slice", s))
        s.display = .volume; cases.append(("volume", s))
        s.display = .combined; cases.append(("combined", s))
        s.display = .volume; s.clip = .keepAbove; cases.append(("volume-clip-keep-above", s))
        s = InspectionState3D(); s.showStreamtubes = true; cases.append(("slice-tubes", s))
        s.display = .combined; cases.append(("combined-tubes", s))
        for (name, state) in cases {
            command = metal.newCommandBuffer()
            try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                               viewport: MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1),
                                               inspection: state, pointScale: 2, increaseContrast: false)
            finish(command)
            var bytes = rawPixels(target)
            for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2); bytes[i + 3] = 255 }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let url = directory.appendingPathComponent("H-\(name).png")
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, image, nil); CGImageDestinationFinalize(destination)
            note("wrote \(url.path)")
        }
    }

    // MARK: H3 — fewer rays while dragging

    func interactive() throws {
        require(VolumeSettings3D.interactive.rayScale == 2 && VolumeSettings3D.production.rayScale == 1
                && VolumeSettings3D.interactive.absorption == VolumeSettings3D.production.absorption
                && VolumeSettings3D.interactive.stepLength == VolumeSettings3D.production.stepLength,
                "Dragging changes only the ray count")
        var allocations: [(Int, Int)] = []
        var failNext = false
        var resources = FieldVisualization3D.SpatialResourceAllocator.production
        resources.makeVolumeTarget = { device, descriptor in
            if failNext { failNext = false; return nil }
            allocations.append((descriptor.width, descriptor.height))
            return device.makeTexture(descriptor: descriptor)
        }
        let visualization = try FieldVisualization3D(metal: metal, resources: resources)
        let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
        var command = metal.newCommandBuffer()
        try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
        for _ in 0..<48 {
            command = metal.newCommandBuffer()
            let status = try simulation.encodeStep(command: command)
            try tracers.encodeAdvance(command: command, simulation: simulation, status: status); finish(command)
        }
        let target = renderTarget(side: 512)
        func image(_ s: InspectionState3D, _ settings: VolumeSettings3D, width: Int = 512, height: Int = 512) throws -> [UInt8] {
            let command = metal.newCommandBuffer()
            try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                               viewport: MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1),
                                               inspection: s, pointScale: 2, increaseContrast: false, volumeSettings: settings)
            finish(command)
            return rawPixels(target)
        }
        let before = try readEvolution(simulation, tracers)
        print("| display | pixels differing | mean abs difference (codes) | max abs difference (codes) |")
        print("|---|---|---|---|")
        for display in [InspectionDisplay3D.volume, .combined] {
            var s = InspectionState3D(); s.display = display; s.showTracers = false
            let full = try image(s, .production), reduced = try image(s, .interactive)
            var differing = 0, total = 0, maximum = 0
            for i in 0..<full.count where i % 4 != 3 {
                let d = abs(Int(full[i]) - Int(reduced[i])); total += d; maximum = max(maximum, d); if d > 0 { differing += 1 }
            }
            let mean = Double(total) / Double(full.count / 4 * 3)
            require(differing > 0, "\(display): the reduced-ray path must actually run")
            require(mean < 1.5, "\(display): reduced rays stay close to full quality (mean \(mean) codes)")
            print("| \(display) | \(differing) | \(String(format: "%.3f", mean)) | \(maximum) |")
            // Release restores exactly the full-quality image.
            let again = try image(s, .production)
            require(again == full, "\(display): full quality returns bit-identically after dragging")
        }
        require(allocations.count == 1 && allocations[0] == (256, 256), "One 256 × 256 reduced target for a 512 × 512 view (\(allocations))")
        var volume = InspectionState3D(); volume.display = .volume
        _ = try image(volume, .interactive, width: 301, height: 199)
        require(allocations.count == 2 && allocations[1] == (151, 100), "Reduced target follows the viewport, rounded up (\(allocations))")
        _ = try image(volume, .interactive, width: 301, height: 199)
        require(allocations.count == 2, "The reduced target is reused while the viewport is unchanged")
        note("reduced targets: \(allocations.map { "\($0.0)×\($0.1)" }); slice mode never allocates one")

        // An allocation failure is reported, not hidden, and leaves the simulation untouched.
        var other = volume; other.camera.setYawDegrees(-90)
        failNext = true
        var failed = false
        command = metal.newCommandBuffer()
        do {
            try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                               viewport: MTLViewport(originX: 0, originY: 0, width: 400, height: 300, znear: 0, zfar: 1),
                                               inspection: other, pointScale: 2, increaseContrast: false, volumeSettings: .interactive)
        } catch VolumeRenderer3DError.reducedTargetAllocationFailed(let width, let height) {
            failed = width == 200 && height == 150
        }
        finish(command)
        require(failed, "A reduced-target allocation failure throws its own error")
        let after = try readEvolution(simulation, tracers)
        require(after == before, "Presentation at either quality leaves evolution and tracers bit-identical")
        note("allocation failure: reducedTargetAllocationFailed(200, 150); evolution unchanged")

        // Renderer flag: quarter rays while dragging, solver grid fixed.
        let (renderer, _) = { () -> (Renderer, MTKView) in
            let view = MTKView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), device: device)
            return (Renderer(metalView: view, metal: metal), view)
        }()
        renderer.selectMode(.dyeAdvection3D)
        require(renderer.state.mode == .dyeAdvection3D && renderer.volumeRayScale == 1, "3D starts at full quality")
        renderer.setVolumeInteraction(true)
        require(renderer.volumeRayScale == 2 && renderer.simulation3D?.configuration == .production, "Dragging lowers ray count only")
        renderer.setVolumeInteraction(false)
        require(renderer.volumeRayScale == 1, "Release restores full quality")
        note("renderer: ray scale 1 → 2 while dragging → 1 on release; solver stays 64³")
    }

    // MARK: G7 — integrated checks

    /// Read-only layers on/off at steps 0, 1, 100 and 600, and slice concentration versus volume opacity.
    func diagnostics() throws {
        let checkpoints = [0, 1, 100, 600]
        var layered: [InspectionState3D] = []
        var a = InspectionState3D(); a.display = .combined; a.showStreamtubes = true; a.clip = .keepAbove; layered.append(a)
        var b = InspectionState3D(); b.display = .volume; b.plane = .yz; b.showTracers = false; layered.append(b)
        var c = InspectionState3D(); c.showStreamtubes = true; c.plane = .xz; c.setDepth(0.3); layered.append(c)
        let target = renderTarget(side: 512)
        let viewport = MTLViewport(originX: 0, originY: 0, width: 512, height: 512, znear: 0, zfar: 1)
        func run(present: Bool) throws -> [Int: ([[UInt32]], [SIMD4<Float>])] {
            let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
            let visualization = try FieldVisualization3D(metal: metal)
            var command = metal.newCommandBuffer()
            try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
            var snapshots: [Int: ([[UInt32]], [SIMD4<Float>])] = [0: try readEvolution(simulation, tracers)]
            for step in 1...600 {
                command = metal.newCommandBuffer()
                let status = try simulation.encodeStep(command: command)
                try tracers.encodeAdvance(command: command, simulation: simulation, status: status)
                if present {
                    try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                                       viewport: viewport, inspection: layered[step % 3], pointScale: 2,
                                                       increaseContrast: false, volumeSettings: step % 2 == 0 ? .production : .interactive)
                }
                finish(command)
                if checkpoints.contains(step) { snapshots[step] = try readEvolution(simulation, tracers) }
            }
            return snapshots
        }
        let off = try run(present: false), on = try run(present: true)
        for step in checkpoints {
            require(off[step]! == on[step]!, "Step \(step): volume, clip, tubes and reduced rays leave evolution and tracers bit-identical")
        }
        note("layers on/off: u/v/w/dye (both generations) and 512 tracers bit-identical at steps \(checkpoints)")

        // Concentration on the slice versus opacity along the line of sight.
        let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
        let visualization = try FieldVisualization3D(metal: metal)
        var command = metal.newCommandBuffer()
        try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
        print("| step | sheet pixels | black on the slice but dye in the volume | dye on the slice |")
        print("|---|---|---|---|")
        var current = 0, maximumHidden = 0
        for step in [0, 100, 300, 600, 1200] {
            while current < step {
                command = metal.newCommandBuffer()
                let status = try simulation.encodeStep(command: command)
                try tracers.encodeAdvance(command: command, simulation: simulation, status: status); finish(command)
                current += 1
            }
            var sliceState = InspectionState3D(); sliceState.showTracers = false
            var volumeState = sliceState; volumeState.display = .volume
            func image(_ s: InspectionState3D) throws -> [UInt8] {
                let command = metal.newCommandBuffer()
                try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                                   viewport: viewport, inspection: s, pointScale: 2, increaseContrast: false)
                finish(command); return rawPixels(target)
            }
            let slice = try image(sliceState), volume = try image(volumeState)
            let frame = try Camera3D.frame(state: sliceState.camera, viewportSize: CGSize(width: 512, height: 512))
            let corners: [SIMD2<Double>] = [(0, 0), (1, 0), (1, 1), (0, 1)].map { x, y in
                let clip = frame.worldToClip * SIMD4<Float>(Float(x), Float(y), 0.5, 1)
                return [Double((clip.x / clip.w + 1) * 256), Double((1 - clip.y / clip.w) * 256)]
            }
            var sheet = 0, hidden = 0, onSlice = 0
            for y in 0..<512 { for x in 0..<512 {
                let p = SIMD2<Double>(Double(x) + 0.5, Double(y) + 0.5)
                var sign = 0.0, inside = true
                for i in 0..<4 {
                    let a = corners[i], e = corners[(i + 1) % 4] - a
                    let d = (e.x * (p.y - a.y) - e.y * (p.x - a.x)) / simd_length(e)
                    if sign == 0 { sign = d >= 0 ? 1 : -1 }
                    if d * sign < 3 { inside = false }
                }
                guard inside else { continue }
                sheet += 1
                let i = 4 * (y * 512 + x)
                let sliceDye = Int(slice[i + 2]) > 8, volumeDye = Int(volume[i + 2]) > 8
                if sliceDye { onSlice += 1 } else if volumeDye { hidden += 1 }
            } }
            maximumHidden = max(maximumHidden, hidden)
            print("| \(step) | \(sheet) | \(hidden) | \(onSlice) |")
        }
        require(maximumHidden > 1000, "Dye off the slice plane is visible in the volume while the slice is black there")
        note("educational distinction: up to \(maximumHidden) sheet pixels are black on the slice (no dye on that plane) but show dye in the volume")
    }

    /// Repeated 2D/3D transitions through the production renderer.
    func transitions() throws {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), device: device)
        let renderer = Renderer(metalView: view, metal: metal)
        let twoD: [SimulationMode] = [.freePlay, .experiment(.advection), .experiment(.interactingVortices), .experiment(.dyeStretching)]
        renderer.selectMode(.vortexRing3D)
        var ring = renderer.state.inspection3D
        ring.display = .combined
        ring.showCurlSurface = true
        renderer.allocationPolicy.failNextAllocationForTesting(.curlSurface)
        renderer.setInspection3D(ring)
        require(renderer.state.inspection3D.surfaceUnavailable && !renderer.state.inspection3D.showCurlSurface &&
                renderer.state.stepCount == 0 && renderer.simulation3D != nil, "Surface refusal preserves the ring")
        renderer.setInspection3D(ring)
        require(renderer.state.inspection3D == ring, "Retry curl")
        step(renderer,view,120)
        require(renderer.state.complete && renderer.state.stepCount == 120, "Ring completes at 120")
        renderer.restartCurrentSimulation()
        require(renderer.state.mode == .vortexRing3D && renderer.state.stepCount == 0 &&
                renderer.state.inspection3D == ring, "Ring restart")
        renderer.selectMode(.dyeAdvection3D); renderer.selectMode(.freePlay); drainGPU()
        let baseline = device.currentAllocatedSize
        var peak = baseline
        var perCycle: [Int] = []
        for cycle in 0..<20 { try autoreleasepool {
            renderer.selectMode(.dyeAdvection3D)
            require(renderer.state.mode == .dyeAdvection3D && renderer.state.stepCount == 0 && renderer.state.userPaused,
                    "Cycle \(cycle): 3D entry is paused at step 0")
            require(renderer.state.inspection3D == InspectionState3D() && renderer.volumeRayScale == 1,
                    "Cycle \(cycle): 3D entry restores inspection defaults and full quality")
            var s = renderer.state.inspection3D
            s.display = InspectionDisplay3D(rawValue: cycle % 3)!; s.showStreamtubes = cycle % 2 == 0
            s.showCurlSurface = cycle.isMultiple(of: 2)
            s.lightDye = !s.showCurlSurface
            s.clip = VolumeClip3D(rawValue: cycle % 3)!; s.plane = InspectionPlane3D(rawValue: (cycle / 3) % 3)!
            renderer.setInspection3D(s)
            renderer.setVolumeInteraction(cycle % 2 == 1)
            step(renderer, view, 3)
            require(renderer.state.stepCount == 3 && renderer.state.inspection3D == s, "Cycle \(cycle): 3D steps keep the inspection")
            renderer.restartCurrentSimulation(); drainGPU()
            require(renderer.state.stepCount == 0 && renderer.state.inspection3D == s, "Cycle \(cycle): Restart keeps the inspection")
            let mode = twoD[cycle % twoD.count]
            renderer.selectMode(mode)
            require(renderer.state.mode == mode && renderer.simulation3D == nil && renderer.volumeRayScale == 1,
                    "Cycle \(cycle): 2D releases 3D resources and drag quality")
            if case .experiment = mode { step(renderer, view, 2) } else { renderer.draw(in: view); renderer.draw(in: view) }
            drainGPU()
            peak = max(peak, device.currentAllocatedSize)
            perCycle.append((Int(device.currentAllocatedSize) - Int(baseline)) / 1024)
        } }
        print("allocation growth after each cycle (KiB): \(perCycle)")
        let growth = Int(device.currentAllocatedSize) - Int(baseline)
        require(growth < 16 << 20, "20 transitions do not leak GPU memory (growth \(growth) bytes)")
        note("20 cycles of 3D (all displays, clips, planes, tubes, drag quality) ↔ 2D: final allocation growth \(growth / 1024) KiB, peak \(peak / (1 << 20)) MiB")
    }

    /// §4 performance: one warm-up then three matched 600-step runs per display, p95 GPU time per frame (step + present).
    func performance(lighting: Bool = false) throws {
        let large = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2560, height: 1600, mipmapped: false)
        large.usage = [.renderTarget]; large.storageMode = .private
        let target = device.makeTexture(descriptor: large)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: 2560, height: 1600, znear: 0, zfar: 1)
        var configurations: [(String, InspectionState3D?)] = [("no presentation", nil)]
        var s = InspectionState3D(); configurations.append(("Slice (baseline)", s))
        s.showStreamtubes = true; configurations.append(("Slice + tubes", s))
        s = InspectionState3D(); s.display = .volume; configurations.append(("Volume", s))
        s.display = .combined; configurations.append(("Combined", s))
        s.showStreamtubes = true; s.clip = .keepAbove; configurations.append(("Combined + clip + tubes", s))
        if lighting {
            s = InspectionState3D()
            configurations = [("Slice (baseline)", s)]
            s.display = .volume
            s.lightDye = true
            configurations.append(("Lit dye", s))
            s.lightDye = false
            s.showCurlSurface = true
            s.display = .combined
            s.showStreamtubes = true
            configurations.append(("Combined curl + tubes", s))
        }
        print("| display | median of run p95 GPU ms | median of run medians | ratio to Slice | peak allocation MiB |")
        print("|---|---|---|---|---|")
        var sliceP95 = 0.0
        for (name, state) in configurations {
            var p95s: [Double] = [], medians: [Double] = [], peak = 0
            for run in 0..<4 {
                let simulation = try FluidSimulation3D(metal: metal), tracers = try TracerSystem3D(metal: metal)
                let visualization = try FieldVisualization3D(metal: metal)
                if state?.showCurlSurface == true { visualization.curlField = CurlField3D(metal: metal) }
                var command = metal.newCommandBuffer()
                try simulation.encodeReset(command: command); try tracers.encodeReset(command: command); finish(command)
                var times: [Double] = []
                for _ in 0..<600 {
                    command = metal.newCommandBuffer()
                    let status = try simulation.encodeStep(command: command)
                    try tracers.encodeAdvance(command: command, simulation: simulation, status: status)
                    if let state {
                        try visualization.encodeInspection(command: command, simulation: simulation, tracers: tracers, destination: target,
                                                           viewport: viewport, inspection: state, pointScale: 2, increaseContrast: false)
                    }
                    finish(command)
                    times.append((command.gpuEndTime - command.gpuStartTime) * 1000)
                    peak = max(peak, device.currentAllocatedSize)
                }
                guard run > 0 else { continue }   // warm-up
                times.sort()
                p95s.append(times[Int(Double(times.count) * 0.95)]); medians.append(times[times.count / 2])
            }
            p95s.sort(); medians.sort()
            if name == "Slice (baseline)" { sliceP95 = p95s[1] }
            let ratio = sliceP95 > 0 && state != nil ? String(format: "%.2f×", p95s[1] / sliceP95) : "—"
            print("| \(name) | \(String(format: "%.2f", p95s[1])) | \(String(format: "%.2f", medians[1])) | \(ratio) | \(peak / (1 << 20)) |")
        }
    }
}
