import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionInkHarness {
    static func main() throws {
        try runLabHarness(["transport": { ($0 as! InkCheck).transport() }],
                          make: { InkCheck(device:$0,library:$1) })
    }
}

@MainActor
final class InkCheck: LabCheck {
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
        note("passive transport, absent/equal/unequal/disjoint; ribbon overlap \(totals.overlap!)")
    }
}
