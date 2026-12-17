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

    static let production = VolumeSettings3D(absorption: 10, stepLength: 1.0 / 128, terminationTransmittance: 1.0 / 256)
}

enum VolumeRenderer3DError: Error, LocalizedError {
    case pipelineFunctionUnavailable(String)
    case samplerUnavailable
    case invalidSettings
    case invalidInput

    var errorDescription: String? {
        switch self {
        case .pipelineFunctionUnavailable(let name): "Unable to create the 3D volume pipeline: missing function \(name)"
        case .samplerUnavailable: "Unable to create the 3D volume sampler"
        case .invalidSettings: "3D volume settings must be finite and positive"
        case .invalidInput: "3D volume input textures, matrix or viewport are invalid"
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
    }

    private struct Palette: BitwiseCopyable {
        var black: SIMD4<Float>
        var amber: SIMD4<Float>
        var cream: SIMD4<Float>
        var stops: SIMD4<Float>
    }

    let pixelFormat: MTLPixelFormat
    let usesHardwareFiltering: Bool
    private let pipeline: MTLRenderPipelineState
    /// The cube-guide pipeline for a pass without a depth attachment.
    let overlayGuidePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    /// `hardwareFiltering` defaults to the device's 32-bit float filtering support;
    /// otherwise the shader reads the eight neighbours itself.
    init(metal: MetalDevice, pixelFormat: MTLPixelFormat = FieldVisualization3D.destinationPixelFormat,
         hardwareFiltering: Bool? = nil) throws {
        let device = metal.device, library = metal.defaultLibrary
        self.pixelFormat = pixelFormat
        usesHardwareFiltering = (hardwareFiltering ?? true) && device.supports32BitFloatFiltering
        let fragmentName = usesHardwareFiltering ? "fluid3DVolumeFragment" : "fluid3DVolumeFragmentManual"
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else {
                throw VolumeRenderer3DError.pipelineFunctionUnavailable(name)
            }
            return function
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "3D volume"
        descriptor.vertexFunction = try function("fluid3DVolumeVertex")
        descriptor.fragmentFunction = try function(fragmentName)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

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
        precondition(MemoryLayout<Uniforms>.stride == 112 && MemoryLayout<Uniforms>.offset(of: \.viewport) == 64)
    }

    /// Encodes the volume over the current contents of `encoder`'s colour target.
    /// `sceneDepth` is the opaque pass's depth32Float attachment (1 where empty).
    func encode(encoder: MTLRenderCommandEncoder, dye: MTLTexture, sceneDepth: MTLTexture, worldToClip: simd_float4x4,
                viewport: MTLViewport, plane: InspectionPlane3D, depth: Float, clip: VolumeClip3D,
                settings: VolumeSettings3D = .production) throws {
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
            march: SIMD4(settings.absorption, settings.stepLength, settings.terminationTransmittance, 0),
            clip: SIMD4(min(1, max(0, depth)), Float(plane.normalAxis), Float(clip.rawValue), 0)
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
