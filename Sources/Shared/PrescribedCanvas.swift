import MetalKit

@MainActor
final class PrescribedCanvas {
    let grid: MTLTexture
    private(set) var dye: MTLTexture
    private var spare: MTLTexture
    private let code: MTLBuffer
    private var cfg: SIMD4<Float>
    private let sample, transport, error: MTLComputePipelineState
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
              let display = try? metal.createRenderPipeline(vertexFunctionName:"vertexShader",fragmentFunctionName:"prescribedImage",pixelFormat:.bgra8Unorm),
              let dots = try? metal.createRenderPipeline(vertexFunctionName:"parcelVertex",fragmentFunctionName:"parcelColor",pixelFormat:.bgra8Unorm),
              let readback = LabReadback<Double>(metal:metal,bytesPerSlot:8192,label:"Return dye error") else { return nil }
        self.grid = grid; self.dye = dye; self.spare = spare; self.code = code
        self.sample = sample; self.transport = transport; self.error = error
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
}
