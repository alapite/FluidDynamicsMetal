import Metal
import simd

/// Ray-marching constants (docs/3d-volume-contract.md). Each ray segment of
/// length Δs through concentration c has opacity 1 − exp(−κ·c·Δs).
struct VolumeSettings3D: Equatable {
    /// κ, per unit concentration per cube length.
    var absorption: Float
    /// Largest segment length Δs in cube lengths; each ray uses ⌈L/Δs⌉ equal segments.
    var stepLength: Float
    /// A ray stops once its remaining transmittance is at or below this value.
    var terminationTransmittance: Float
    /// Rays are cast for one pixel in every `rayScale` × `rayScale` block and the
    /// result is upsampled; 1 casts a ray per pixel. Solver resolution never changes.
    var rayScale: Int = 1
    var curlThreshold: Float = 0
    var lightDye = false
    var reportHitPosition = false

    static let production = VolumeSettings3D(absorption: 10, stepLength: 1.0 / 128, terminationTransmittance: 1.0 / 256)
    /// Used while the camera is being dragged: a quarter of the rays.
    static let interactive = VolumeSettings3D(absorption: 10, stepLength: 1.0 / 128, terminationTransmittance: 1.0 / 256, rayScale: 2)
}

enum VolumeRenderer3DError: Error, LocalizedError {
    case pipelineFunctionUnavailable(String)
    case samplerUnavailable
    case invalidSettings
    case invalidInput
    case reducedTargetAllocationFailed(width: Int, height: Int)

    var errorDescription: String? {
        switch self {
        case .pipelineFunctionUnavailable(let name): "Unable to create the 3D volume pipeline: missing function \(name)"
        case .samplerUnavailable: "Unable to create the 3D volume sampler"
        case .invalidSettings: "3D volume settings must be finite and positive"
        case .invalidInput: "3D volume input textures, matrix or viewport are invalid"
        case .reducedTargetAllocationFailed(let width, let height): "Unable to allocate a \(width)x\(height) reduced 3D volume target"
        }
    }
}

/// Read-only front-to-back volume rendering of the cell-centred dye. It draws one
/// full-viewport triangle into an encoder whose pass has no depth attachment; the
/// opaque pass's depth texture limits each ray, so the sheet, tracers and tubes
/// occlude dye behind them. Output is premultiplied and blended over the target.
@MainActor
final class VolumeRenderer3D {
    private struct Uniforms: BitwiseCopyable {
        var clipToWorld: simd_float4x4
        var viewport: SIMD4<Float>
        var march: SIMD4<Float>
        var clip: SIMD4<Float>
        var shading: SIMD4<Float>
    }

    private struct Palette: BitwiseCopyable {
        var black: SIMD4<Float>
        var amber: SIMD4<Float>
        var cream: SIMD4<Float>
        var stops: SIMD4<Float>
    }

    private struct CompositeUniforms: BitwiseCopyable {
        var viewport: SIMD4<Float>
        var scale: SIMD4<Float>   // ray scale, reduced width, reduced height, 0
    }

    typealias TargetFactory = (MTLDevice, MTLTextureDescriptor) -> MTLTexture?
    static let reducedPixelFormat: MTLPixelFormat = .rgba16Float

    let pixelFormat: MTLPixelFormat
    let usesHardwareFiltering: Bool
    private let device: MTLDevice
    private let makeTarget: TargetFactory
    private let pipeline: MTLRenderPipelineState
    private let reducedPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private var reducedTarget: MTLTexture?
    /// The cube-guide pipeline for a pass without a depth attachment.
    let overlayGuidePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    /// `hardwareFiltering` defaults to the device's 32-bit float filtering support;
    /// otherwise the shader reads the eight neighbours itself.
    init(metal: MetalDevice, pixelFormat: MTLPixelFormat = FieldVisualization3D.destinationPixelFormat,
         hardwareFiltering: Bool? = nil, makeTarget: @escaping TargetFactory = { $0.makeTexture(descriptor: $1) }) throws {
        let device = metal.device, library = metal.defaultLibrary
        self.device = device
        self.makeTarget = makeTarget
        self.pixelFormat = pixelFormat
        usesHardwareFiltering = (hardwareFiltering ?? true) && device.supports32BitFloatFiltering
        let fragmentName = usesHardwareFiltering ? "fluid3DVolumeFragment" : "fluid3DVolumeFragmentManual"
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else {
                throw VolumeRenderer3DError.pipelineFunctionUnavailable(name)
            }
            return function
        }
        func premultipliedPipeline(_ label: String, fragment: String, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = try function("fluid3DVolumeVertex")
            descriptor.fragmentFunction = try function(fragment)
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = format
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        pipeline = try premultipliedPipeline("3D volume", fragment: fragmentName, format: pixelFormat)
        reducedPipeline = try premultipliedPipeline("3D volume, reduced rays", fragment: fragmentName, format: Self.reducedPixelFormat)
        compositePipeline = try premultipliedPipeline("3D volume upsample", fragment: "fluid3DVolumeComposite", format: pixelFormat)

        let guide = MTLRenderPipelineDescriptor()
        guide.label = "3D cube guide over volume"
        guide.vertexFunction = try function("fluid3DSpatialGuideVertex")
        guide.fragmentFunction = try function("fluid3DSpatialGuide")
        guide.colorAttachments[0].pixelFormat = pixelFormat
        overlayGuidePipeline = try device.makeRenderPipelineState(descriptor: guide)

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        samplerDescriptor.rAddressMode = .clampToEdge
        samplerDescriptor.normalizedCoordinates = true
        samplerDescriptor.label = "3D volume dye"
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw VolumeRenderer3DError.samplerUnavailable
        }
        self.sampler = sampler
        precondition(MemoryLayout<Uniforms>.stride == 128 && MemoryLayout<Uniforms>.offset(of: \.viewport) == 64
                     && MemoryLayout<Uniforms>.offset(of: \.shading) == 112)
    }

    /// Encodes the volume over the current contents of `encoder`'s colour target,
    /// one ray per pixel. `sceneDepth` is the opaque pass's depth32Float attachment (1 where empty).
    func encode(encoder: MTLRenderCommandEncoder, dye: MTLTexture, sceneDepth: MTLTexture, worldToClip: simd_float4x4,
                viewport: MTLViewport, plane: InspectionPlane3D, depth: Float, clip: VolumeClip3D,
                settings: VolumeSettings3D = .production) throws {
        try draw(encoder: encoder, pipeline: pipeline, dye: dye, sceneDepth: sceneDepth, worldToClip: worldToClip,
                 viewport: viewport, plane: plane, depth: depth, clip: clip, settings: settings, rayScale: 1)
    }

    /// Casts one ray per `settings.rayScale`² block into a cached reduced target and
    /// returns it for `encodeComposite`. Keep the texture alive until `command` completes.
    func encodeReduced(command: MTLCommandBuffer, dye: MTLTexture, sceneDepth: MTLTexture, worldToClip: simd_float4x4,
                       viewport: MTLViewport, plane: InspectionPlane3D, depth: Float, clip: VolumeClip3D,
                       settings: VolumeSettings3D) throws -> MTLTexture {
        guard settings.rayScale >= 2, settings.rayScale <= 8, viewport.width > 0, viewport.height > 0 else {
            throw VolumeRenderer3DError.invalidSettings
        }
        let width = Int((viewport.width / Double(settings.rayScale)).rounded(.up))
        let height = Int((viewport.height / Double(settings.rayScale)).rounded(.up))
        let target = try reducedTarget(width: width, height: height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw FieldVisualization3DError.renderEncoderUnavailable
        }
        encoder.label = "3D volume, reduced rays"
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        try draw(encoder: encoder, pipeline: reducedPipeline, dye: dye, sceneDepth: sceneDepth, worldToClip: worldToClip,
                 viewport: viewport, plane: plane, depth: depth, clip: clip, settings: settings, rayScale: settings.rayScale)
        encoder.endEncoding()
        return target
    }

    /// Upsamples a reduced target (bilinear, premultiplied) over `encoder`'s colour target.
    func encodeComposite(encoder: MTLRenderCommandEncoder, reduced: MTLTexture, viewport: MTLViewport, rayScale: Int) {
        var uniforms = CompositeUniforms(
            viewport: SIMD4(Float(viewport.originX), Float(viewport.originY), Float(viewport.width), Float(viewport.height)),
            scale: SIMD4(Float(rayScale), Float(reduced.width), Float(reduced.height), 0)
        )
        encoder.pushDebugGroup("3D volume upsample")
        encoder.setRenderPipelineState(compositePipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        encoder.setFragmentTexture(reduced, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.popDebugGroup()
    }

    private func reducedTarget(width: Int, height: Int) throws -> MTLTexture {
        if let reducedTarget, reducedTarget.width == width, reducedTarget.height == height { return reducedTarget }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.reducedPixelFormat, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = makeTarget(device, descriptor) else {
            throw VolumeRenderer3DError.reducedTargetAllocationFailed(width: width, height: height)
        }
        texture.label = "3D volume reduced \(width)x\(height)"
        reducedTarget = texture
        return texture
    }

    private func draw(encoder: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState, dye: MTLTexture, sceneDepth: MTLTexture,
                      worldToClip: simd_float4x4, viewport: MTLViewport, plane: InspectionPlane3D, depth: Float,
                      clip: VolumeClip3D, settings: VolumeSettings3D, rayScale: Int) throws {
        guard settings.absorption.isFinite, settings.absorption >= 0,
              settings.stepLength.isFinite, settings.stepLength > 0,
              settings.terminationTransmittance.isFinite, (0..<1).contains(settings.terminationTransmittance) else {
            throw VolumeRenderer3DError.invalidSettings
        }
        guard dye.textureType == .type3D, sceneDepth.pixelFormat == .depth32Float,
              depth.isFinite, viewport.width > 0, viewport.height > 0 else {
            throw VolumeRenderer3DError.invalidInput
        }
        let m = simd_double4x4(columns: (SIMD4<Double>(worldToClip.columns.0), SIMD4<Double>(worldToClip.columns.1),
                                         SIMD4<Double>(worldToClip.columns.2), SIMD4<Double>(worldToClip.columns.3)))
        guard abs(m.determinant) > 1e-12 else { throw VolumeRenderer3DError.invalidInput }
        let inverse = m.inverse
        let clipToWorld = simd_float4x4(columns: (SIMD4<Float>(inverse.columns.0), SIMD4<Float>(inverse.columns.1),
                                                  SIMD4<Float>(inverse.columns.2), SIMD4<Float>(inverse.columns.3)))
        guard [clipToWorld.columns.0, clipToWorld.columns.1, clipToWorld.columns.2, clipToWorld.columns.3]
            .allSatisfy({ c in (0..<4).allSatisfy { c[$0].isFinite } }) else {
            throw VolumeRenderer3DError.invalidInput
        }
        var uniforms = Uniforms(
            clipToWorld: clipToWorld,
            viewport: SIMD4(Float(viewport.originX), Float(viewport.originY), Float(viewport.width), Float(viewport.height)),
            march: SIMD4(settings.absorption, settings.stepLength, settings.terminationTransmittance, Float(rayScale)),
            clip: SIMD4(min(1, max(0, depth)), Float(plane.normalAxis), Float(clip.rawValue), 0),
            shading: SIMD4(settings.curlThreshold, settings.lightDye ? 1 : 0, settings.reportHitPosition ? 1 : 0, 0)
        )
        let stops = FieldVisualization3D.paletteStops
        var palette = Palette(black: SIMD4(stops[0].color, 1), amber: SIMD4(stops[1].color, 1), cream: SIMD4(stops[2].color, 1),
                              stops: SIMD4(stops[0].concentration, stops[1].concentration, stops[2].concentration, 0))
        encoder.pushDebugGroup("3D volume")
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(&palette, length: MemoryLayout<Palette>.stride, index: 1)
        encoder.setFragmentTexture(dye, index: 0)
        encoder.setFragmentTexture(sceneDepth, index: 1)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.popDebugGroup()
    }
}
