//
//  Slab.swift
//  FluidDynamicsMetal
//
//  Created by Andrei-Sergiu Pițiș on 15/08/2017.
//  Copyright © 2017 Andrei-Sergiu Pițiș. All rights reserved.
//

import Foundation
import Metal

@MainActor
class Slab {
    var ping: MTLTexture!
    var pong: MTLTexture!

    init?(replicating source: Slab) {
        let texture = source.ping!
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                        height: texture.height, mipmapped: false)
        d.usage = texture.usage
        guard let first = texture.device.makeTexture(descriptor: d),
              let second = texture.device.makeTexture(descriptor: d) else { return nil }
        ping = first
        pong = second
    }

    init(width: Int, height: Int, format: MTLPixelFormat = .rgba16Float, usage: MTLTextureUsage = .unknown, name: String? = nil, metalDevice: MetalDevice = .sharedInstance) {
        let textureDescriptor = MTLTextureDescriptor()
        textureDescriptor.pixelFormat = format
        textureDescriptor.usage = MTLTextureUsage(rawValue: MTLTextureUsage.shaderRead.rawValue | MTLTextureUsage.renderTarget.rawValue)
        textureDescriptor.width = width
        textureDescriptor.height = height

        ping = metalDevice.device.makeTexture(descriptor: textureDescriptor)!
        pong = metalDevice.device.makeTexture(descriptor: textureDescriptor)!

        ping.label = name
        pong.label = name
    }

    func swap() {
        let temp = ping
        ping = pong
        pong = temp
    }

    // Callers supply both ping and pong for a complete reset.
    static func clearInitialFields(_ textures: [MTLTexture], commandBuffer: MTLCommandBuffer) {
        for texture in textures {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                fatalError("Unable to create initialization encoder for \(texture.label ?? "fluid field")")
            }
            encoder.endEncoding()
        }
    }
}
