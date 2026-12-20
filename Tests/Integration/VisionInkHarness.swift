import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionInkHarness {
    static func main() throws {
        try runLabHarness(["transport": { ($0 as! InkCheck).transport() },
                           "lic": { ($0 as! InkCheck).lic() },
                           "timing": { ($0 as! InkCheck).timing() },
                           "playback": { ($0 as! InkCheck).playback() }],
                          make: { InkCheck(device:$0,library:$1) })
    }
}

@MainActor
final class InkCheck: LabCheck {
    func lic() {
        let v = texture(Array(repeating:SIMD2<Float>(1,0),count:n*n))
        let layer = MovingLIC(metal:metal,size:.init(n,n))!
        func frame(_ generation: UInt64, _ step: Int) -> [Float] {
            let command = metal.newCommandBuffer()
            layer.advance(command,velocity:v,generation:generation,step:step)
            let buffer = device.makeBuffer(length:n*n*2,options:.storageModeShared)!
            let b = command.makeBlitCommandEncoder()!
            b.copy(from:layer.output,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(),sourceSize:.init(width:n,height:n,depth:1),
                   to:buffer,destinationOffset:0,destinationBytesPerRow:2*n,destinationBytesPerImage:2*n*n)
            b.endEncoding(); finish(command)
            return Array(UnsafeBufferPointer(start:buffer.contents().assumingMemoryBound(to:Float16.self),count:n*n)).map(Float.init)
        }
        let first = frame(1,1)
        require(first == frame(1,1) && layer.passes == 1,"redraw")
        let second = frame(1,2)
        require(first != second && frame(2,1) == first,"motion or reset")
        var dx: Float = 0, dy: Float = 0, drift: Float = 0
        for j in 8..<n-8 { for i in 8..<n-8 {
            let k = j*n+i
            dx += abs(second[k]-second[k-1]); dy += abs(second[k]-second[k-n])
            drift += abs(second[k]-first[k-1])
        } }
        require(dx < dy*0.5 && drift < dx,"horizontal anisotropy or advection")
        let view = MTKView(frame:CGRect(x:0,y:0,width:160,height:96),device:device)
        let renderer = Renderer(metalView:view,metal:metal)
        renderer.setDisplayStyle(.engraved)
        renderer.allocationPolicy.failNextAllocationForTesting(.movingLIC)
        renderer.draw(in:view)
        require(renderer.movingLIC == nil && renderer.state.stepCount == 1 && renderer.state.licStatus.contains("allocation"),"LIC fallback")
        renderer.setDisplayStyle(.engraved)
        renderer.draw(in:view)
        require(renderer.movingLIC?.passes == 1,"retry")
        renderer.drawPresentationOnly(in:view)
        require(renderer.movingLIC?.passes == 1,"display-only frame")
        renderer.reduceMotion = true; renderer.draw(in:view)
        require(renderer.movingLIC == nil && renderer.state.licStatus.contains("Reduce Motion"),"accessibility")
        renderer.reduceMotion = false
        var sizes: [Int] = []
        for _ in 0..<20 {
            renderer.setDisplayStyle(.engraved)
            renderer.draw(in:view); renderer.setDisplayStyle(.plain)
            drainGPU()
            require(renderer.movingLIC == nil,"release")
            sizes.append(device.currentAllocatedSize)
        }
        let growth = sizes.last!-sizes[1]
        require(growth <= 1 << 20,"moving texture retention \(sizes)")
        note("LIC 20 cycles: \(growth) B growth")
        note("horizontal LIC: dx/dy \(dx/dy), transported residual \(drift/dx)")
    }

    func timing() {
        let vis = FieldVisualization(metal:metal)
        for (w,h,side) in [(320,180,1024),(256,256,2048),(1280,800,2048)] {
            let target = renderTarget(side:side)
            let viewport = MTLViewport(originX:0,originY:0,width:Double(side),height:Double(side),znear:0,zfar:1)
            let lesson = w == 256
            let mode: SimulationMode = lesson ? .experiment(.interactingVortices) : .freePlay
            let adj: ExperimentAdjustment? = lesson ? .rotation(.same) : nil
            func run(_ cadence: Int, inks: Bool = false) -> (Double,Double,Double,Int) {
                let sim = FluidSimulation(width:w,height:h,metal:metal)
                let pair = inks ? InkPair(metal:metal,geometry:sim.geometry)! : nil
                let layer = cadence == 0 ? nil : MovingLIC(metal:metal,size:MovingLIC.size(width:side,height:side))!
                let reset = metal.newCommandBuffer()
                sim.encodeReset(command:reset,mode:mode,adjustment:adj)
                if let pair {
                    pair.ribbons(reset,simulation:sim)
                    require(pair.configureBloom(2,metal:metal),"bloom")
                }
                finish(reset)
                var commands: [MTLCommandBuffer] = [], peak = 0
                for k in 0..<360 {
                    if k>=3 { commands[k-3].waitUntilCompleted() }
                    let c = metal.newCommandBuffer()
                    let t = Float(k)*0.15
                    let points = lesson ? [] : [FluidContact(position:sim.geometry.size/2+Float(h)*0.25*SIMD2(cos(t),sin(t)),impulse:.init(3,-2))]
                    sim.encodeStep(command:c,tuning:lesson ? .lesson : .init(),contacts:points,mode:mode,adjustment:adj,step:k,inks:pair,channel:k%2)
                    layer?.advance(c,velocity:sim.velocity.ping,generation:1,step:k+1,cadence:cadence)
                    if let pair {
                        spin(until:{ pair.inFlight < Renderer.MaxBuffers },"ink slot")
                        pair.measure(c) { if $0 == nil { fatalError("timed overlap") } }
                        vis.encodeStatistics(command:c,simulation:sim,includeDye:true)
                        pair.present(c,simulation:sim,destination:target,viewport:viewport,view:0,exposure:1)
                    } else {
                        vis.encodePresentation(command:c,simulation:sim,destination:target,viewport:viewport,pointSize:.init(512,512),
                                               mode:mode,field:.density,options:.init(),style:layer == nil ? .plain : .engraved,lic:layer?.output)
                    }
                    c.commit(); commands.append(c)
                    peak = max(peak,device.currentAllocatedSize)
                }
                commands.last!.waitUntilCompleted()
                require(commands.allSatisfy { $0.status == .completed },"GPU failure")
                let intervals = commands.dropFirst(60).map { ($0.gpuStartTime,$0.gpuEndTime) }.sorted { $0.0<$1.0 }
                let times = intervals.map { 1000*($0.1-$0.0) }.sorted()
                var end = 0.0, busy = 0.0
                for (a,b) in intervals { busy += max(0,b-max(a,end)); end = max(end,b) }
                return (busy*1000/300,times[150],times[285],peak)
            }
            var ratios:[Double] = []
            for _ in 0..<5 {
                let off = run(0), on = run(MovingLIC.cadence)
                ratios.append(on.0/off.0)
                note("\(w)x\(h) → \(side) busy/median/p95 ms/bytes: \(off) → \(on)")
            }
            let ratio = ratios.sorted()[2]
            note("LIC cadence \(MovingLIC.cadence), median busy ratio \(ratio)")
            require(ratio.isFinite && ratio > 0 && ratio <= 1.25,"LIC budget exceeded: \(ratio)")
            if !lesson {
                var bloom: [Double] = []
                for _ in 0..<5 {
                    let off = run(0), on = run(0,inks:true)
                    bloom.append(on.0/off.0)
                    note("\(w)x\(h) bloom busy/median/p95 ms/bytes: \(off) → \(on)")
                }
                let cost = bloom.sorted()[2]
                require(cost.isFinite && cost > 0 && cost <= 1.25,"two inks budget \(cost)")
                note("Two inks + half bloom median busy ratio \(cost)")
            }
        }
        note("LIC budget passed")
    }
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
        let view = MTKView(frame:CGRect(x:0,y:0,width:160,height:96),device:device)
        let r = Renderer(metalView:view,metal:metal)
        r.setPlayback(4)
        for _ in 0..<2 {
            r.updateMouseInteraction(position:.init(80,48),in:view)
            r.updateMouseInteraction(position:nil,in:view)
        }
        for _ in 0..<4 { r.draw(in:view) }
        drainGPU()
        let peak = read(r.simulation!.density.ping).map(\.x).max()!
        require(peak > 1.55 && peak <= 1.61,"two clicks, one delivery each: \(peak)")
        for _ in 0..<4 { r.draw(in:view) }
        drainGPU()
        require(read(r.simulation!.density.ping).map(\.x).max()! < peak,"no repeat")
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
