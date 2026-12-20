import MetalKit

@MainActor
final class PrescribedCanvas {
    let grid: MTLTexture
    private(set) var dye: MTLTexture
    private var spare: MTLTexture
    private let code: MTLBuffer
    private var cfg: SIMD4<Float>
    private let sample, transport, error, diffuse: MTLComputePipelineState
    private let readback: LabReadback<Double>
    let display, dots: MTLRenderPipelineState
    let field: PrescribedField
    init?(metal: MetalDevice, field: PrescribedField, refined: Bool) {
        self.field = field
        let height = field.gyre ? 128 : 256, scale = refined ? 2 : 1
        func texture(_ format: MTLPixelFormat, _ factor: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:256*factor,height:height*factor,mipmapped:false)
            d.usage = [.shaderRead,.shaderWrite]; d.storageMode = .private
            return metal.device.makeTexture(descriptor:d)
        }
        var ops = [SIMD4<Float>.zero]
        cfg = .init(Float(PrescribedField.presets.firstIndex(of:field) ?? 5),0,0,0)
        if case let .custom(u,v) = field {
            ops = u.code+v.code; cfg.y = Float(u.code.count); cfg.z = Float(v.code.count)
        }
        guard let grid = texture(.rgba32Float,1), let dye = texture(.r32Float,scale), let spare = texture(.r32Float,scale),
              let code = metal.device.makeBuffer(bytes:ops,length:ops.count*16),
              let sample = try? metal.createComputePipeline(computeFunctionName:"prescribedGrid"),
              let transport = try? metal.createComputePipeline(computeFunctionName:"prescribedDye"),
              let error = try? metal.createComputePipeline(computeFunctionName:"prescribedError"),
              let diffuse = try? metal.createComputePipeline(computeFunctionName:"prescribedDiffuse"),
              let display = try? metal.createRenderPipeline(vertexFunctionName:"vertexShader",fragmentFunctionName:"prescribedImage",pixelFormat:.bgra8Unorm),
              let dots = try? metal.createRenderPipeline(vertexFunctionName:"parcelVertex",fragmentFunctionName:"parcelColor",pixelFormat:.bgra8Unorm),
              let readback = LabReadback<Double>(metal:metal,bytesPerSlot:8192,label:"Return dye error") else { return nil }
        self.grid = grid; self.dye = dye; self.spare = spare; self.code = code
        self.sample = sample; self.transport = transport; self.error = error
        self.diffuse = diffuse
        self.display = display; self.dots = dots; self.readback = readback
    }
    func encode(_ command: MTLCommandBuffer, interval: PrescribedInterval?, time: Double) {
        let e = command.makeComputeCommandEncoder()!
        e.setBuffer(code,offset:0,index:0)
        let group = MTLSize(width:16,height:16,depth:1)
        let dt = interval?.h ?? 0
        var h = Float(dt)
        e.setComputePipelineState(transport)
        e.setBytes(&h,length:4,index:2)
        for j in 0..<(interval?.count ?? 1) {
            cfg.w = Float((interval?.start ?? 0)+Double(j+1)*dt)
            e.setBytes(&cfg,length:16,index:1)
            e.setTexture(dye,index:0); e.setTexture(spare,index:1)
            e.dispatchThreads(.init(width:dye.width,height:dye.height,depth:1),threadsPerThreadgroup:group)
            swap(&dye,&spare)
        }
        cfg.w = Float(time)
        e.setComputePipelineState(sample)
        e.setBytes(&cfg,length:16,index:1)
        e.setTexture(grid,index:0)
        e.dispatchThreads(.init(width:grid.width,height:grid.height,depth:1),threadsPerThreadgroup:group)
        e.endEncoding()
    }
    func diffusePatch(_ command: MTLCommandBuffer, count: Int) {
        let e = command.makeComputeCommandEncoder()!
        e.setComputePipelineState(diffuse)
        for _ in 0..<count {
            e.setTexture(dye,index:0); e.setTexture(spare,index:1)
            e.dispatchThreads(.init(width:dye.width,height:dye.height,depth:1),threadsPerThreadgroup:.init(width:16,height:16,depth:1))
            swap(&dye,&spare)
        }
        e.endEncoding()
    }
    func measure(_ command: MTLCommandBuffer, deliver: @escaping @MainActor (Double?) -> Void) {
        let ok = readback.encode(command:command,write:{ buffer,offset in
            let e = command.makeComputeCommandEncoder()!
            e.setComputePipelineState(error); e.setTexture(dye,index:0); e.setBuffer(buffer,offset:offset,index:0)
            e.dispatchThreads(.init(width:1024,height:1,depth:1),threadsPerThreadgroup:.init(width:128,height:1,depth:1))
            e.endEncoding()
        },decode:{ bytes in
            let sum = bytes.values(SIMD2<Float>.self,count:1024).reduce(.zero,+)
            guard sum.x.isFinite, sum.y>0 else { return nil }
            return Double(sum.x/sum.y)
        },deliver:deliver)
        if !ok { deliver(nil) }
    }

    func draw(_ command: MTLCommandBuffer, target: MTLTexture, viewport: MTLViewport,
              geometry: FluidSimulation, run: PrescribedSession2D, lab: PrescribedLab, reduceMotion: Bool) {
        let observer = run.observer
        let selected = lab.follow ? run.points[observer] : run.initial[observer]
        func uv(_ p: WorldPoint) -> SIMD2<Float> { SIMD2<Float>((p-field.origin)/field.size) }
        let offset = lab.follow && !reduceMotion ? uv(selected)-0.5 : .zero
        var settings = SIMD4<Float>(offset.x,offset.y,Float(lab.layer),lab.contours && field.stream(selected,run.time) != nil ? 1 : 0)
        let e = FieldVisualization.encoder(command:command,destination:target,viewport:viewport,load:.clear)
        e.setRenderPipelineState(display)
        e.setVertexBuffer(geometry.vertices,offset:0,index:0)
        e.setFragmentTexture(grid,index:0); e.setFragmentTexture(dye,index:1)
        e.setFragmentBytes(&settings,length:16,index:0)
        e.drawIndexedPrimitives(type:.triangle,indexCount:6,indexType:.uint16,indexBuffer:geometry.indices,indexBufferOffset:0)
        e.setRenderPipelineState(dots)
        var pixels = SIMD2<Float>(Float(viewport.width),Float(viewport.height))
        e.setVertexBytes(&pixels,length:8,index:1)
        var points: [SIMD4<Float>] = []
        func mark(_ p: WorldPoint, _ diameter: Float, _ kind: Float) {
            let q = uv(p)-offset
            points.append(.init(q.x,q.y,diameter,kind))
        }
        for sample in lab.samples { mark(sample.point,2,2) }
        if lab.instruments {
            for p in run.lattice.compactMap({ $0 }) { mark(p,4,3) }
            for p in lab.streamline { mark(p,3,4) }
            for p in run.streak { mark(p,4,5) }
            if !lab.instrumentText.contains("unavailable") {
                for i in -16...16 {
                    let x = Double(i)/256
                    for r in [-0.0625,0.0625] { mark(selected+[x,r],2,2); mark(selected+[r,x],2,2) }
                }
            }
        }
        for i in run.points.indices where !run.exited.contains(i) { mark(run.points[i],5,0) }
        if !lab.running { for root in lab.roots { mark(root.position,9,1) } }
        if !lab.follow || !run.exited.contains(observer) {
            let centre = uv(selected)-offset
            for k in -5...5 {
                for d in [SIMD2<Float>(2,0),SIMD2<Float>(0,2)] {
                    let q = centre+Float(k)*d/pixels
                    points.append([q.x,q.y,2,2])
                }
            }
        }
        points.withUnsafeBytes { bytes in
            for i in stride(from:0,to:points.count,by:240) {
                let count = min(240,points.count-i)
                e.setVertexBytes(bytes.baseAddress!+i*16,length:count*16,index:0)
                e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:count)
            }
        }
        e.endEncoding()
    }
}
