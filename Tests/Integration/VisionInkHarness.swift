import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionInkHarness {
    static func main() throws {
        try runLabHarness(["transport": { ($0 as! InkCheck).transport() },
                           "playback": { ($0 as! InkCheck).playback() }],
                          make: { InkCheck(device:$0,library:$1) })
    }
}

@MainActor
final class InkCheck: LabCheck {
    func playback() {
        var reference: [[SIMD2<Float>]]?
        for rate in [1,2,4] {
            let view = MTKView(frame:CGRect(x:0,y:0,width:160,height:96),device:device)
            let r = Renderer(metalView:view,metal:metal)
            r.setPlayback(rate)
            r.allocationPolicy.failNextAllocationForTesting(.inks); r.setInks(true)
            require(r.state.inks.failed && r.inkPair == nil,"refused slab")
            r.setInks(true); r.selectInk(1)
            let sim = r.simulation!
            r.enqueueTap(at:.init(80,48),in:view)
            for tick in 1...rate*18 {
                if tick == rate*4+1 { r.updateMouseInteraction(position:.init(40,35),in:view) }
                if tick == rate*5+1 { r.updateMouseInteraction(position:.init(48,41),in:view) }
                if tick == rate*8+1 { r.updateMouseInteraction(position:nil,in:view) }
                r.draw(in:view)
                require(r.state.stepCount == tick/rate,"cadence")
            }
            drainGPU()
            let ink = read(r.inkPair!.ping), legacy = read(sim.density.ping)
            require(ink.contains { $0.y>0 } && zip(ink,legacy).allSatisfy { $0.x==0 && $0.y==$1.x },"amber only")
            let fields = [legacy,ink,read(sim.velocity.ping),read(sim.pressure.ping),read(sim.finalCurl.ping)]
            if let reference { require(fields == reference,"rate changed solver") } else { reference = fields }
            r.setInks(true,ribbons:true)
            r.allocationPolicy.failNextAllocationForTesting(.bloom); r.setBloom(2)
            require(r.state.inks.bloomFailed && r.inkPair!.glow == nil,"bloom refusal")
            r.setBloom(4)
            require(r.inkPair!.glow?.vertical.width == 40,"quarter resolution")
            r.setInks(true); r.enqueueTap(at:.init(40,40),in:view)
            r.togglePause(); step(r,view,1)
            require(r.state.stepCount == 19 && read(r.inkPair!.ping).allSatisfy { $0 == .zero },"pause flush and step")
            r.setInks(false); require(r.inkPair == nil,"release")
        }
        note("identical at 1x 2x 4x tick divisors")
    }
    func transport() {
        let a = FluidSimulation(width:n,height:n,metal:metal)
        let b = FluidSimulation(width:n,height:n,metal:metal)
        let ink = InkPair(metal:metal,geometry:b.geometry)!
        let c = metal.newCommandBuffer()
        for sim in [a,b] { sim.encodeReset(command:c,mode:.freePlay,adjustment:nil) }
        ink.clear(c)
        finish(c)
        func measure() -> InkTotals {
            var result: InkTotals?
            let command = metal.newCommandBuffer()
            ink.measure(command) { result = $0 }
            finish(command); spin(until:{ result != nil },"ink moments")
            return result!
        }
        require(measure().overlap == nil,"absent dye")
        for i in 0..<20 {
            let command = metal.newCommandBuffer()
            let contacts = [FluidContact(position:.init(105+Float(i),100),impulse:.init(2,-1))]
            a.encodeStep(command:command,tuning:.init(),contacts:contacts,step:i)
            b.encodeStep(command:command,tuning:.init(),contacts:contacts,step:i,inks:ink)
            finish(command)
        }
        require(read(a.velocity.ping) == read(b.velocity.ping),"second force")
        require(read(a.density.ping) == read(b.density.ping) && read(a.density.ping) == read(ink.ping),"transport mismatch")
        let one = measure()
        require(one.a > 0 && one.b == 0 && one.overlap == 0,"one channel")
        for (pair,expected) in [(SIMD2<Float>(1,1),1.0),(SIMD2(1,3),0.5),(SIMD2(1,0),0.0)] {
            let command = metal.newCommandBuffer(), blit = command.makeBlitCommandEncoder()!
            var values = Array(repeating:pair,count:n*n)
            if expected == 0 { for i in 0..<n*n/2 { values[i] = .init(0,1) } }
            blit.copy(from:texture(values),to:ink.ping); blit.endEncoding(); finish(command)
            require(abs(measure().overlap!-expected)<1e-6,"overlap \(expected)")
        }
        let ribbon = metal.newCommandBuffer()
        ink.ribbons(ribbon,simulation:b); finish(ribbon)
        let totals = measure()
        require(totals.a > 0 && totals.b > 0 && totals.overlap! < 0.01,"ribbons")
        let before = read(ink.ping)
        func image(_ divisor: Int, view: Int = 0) -> [UInt8] {
            require(ink.configureBloom(divisor,metal:metal),"bloom allocation")
            let command = metal.newCommandBuffer(), target = renderTarget()
            ink.present(command,simulation:b,destination:target,viewport:.init(originX:0,originY:0,width:256,height:256,znear:0,zfar:1),
                        view:view,exposure:1)
            finish(command); return rawPixels(target)
        }
        let plain = image(0)
        require(plain != image(2) && plain != image(4),"glow missing")
        require(image(0,view:1) == image(2,view:1),"raw view contaminated")
        require(before == read(ink.ping) && totals == measure(),"bloom changed measurement")
        note("passive transport, absent/equal/unequal/disjoint; ribbon overlap \(totals.overlap!)")
    }
}
