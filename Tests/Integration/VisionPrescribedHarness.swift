import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionPrescribedHarness {
    static func main() throws {
        try runLabHarness(["clock": { try ($0 as! PrescribedCheck).clock() },
                           "expressions": { try ($0 as! PrescribedCheck).expressions() },
                           "reverse": { try ($0 as! PrescribedCheck).reverse() },
                           "gyre": { try ($0 as! PrescribedCheck).gyre() }],
                          make: { PrescribedCheck(device:$0,library:$1) })
    }
}

@MainActor
final class PrescribedCheck: LabCheck {
    func expressions() throws {
        for bad in ["", "x/0","x/(t-1)","sin(","sqrt(x)","x^9","x^-1","x^10","exp(1000)",
                    "100*x","x;exit()",String(repeating:"-",count:17)+"x",String(repeating:"1",count:257),
                    String(repeating:"x+",count:65)+"x"] {
            do { _ = try VelocityExpression(bad); require(false,"accepted \(bad)") }
            catch { require(String(describing:error).contains("Character"),"location") }
        }
        for (u,v,kind) in [("-y","x","centre"),("x","-y","saddle"),("1","0",""),("0","0","uncertain")] {
            let f = try PrescribedField.custom(VelocityExpression(u),VelocityExpression(v))
            let roots = try f.roots(at:0)
            require((roots.first?.kind ?? "") == kind,"root \(kind)")
            if kind == "centre" || kind == "saddle" { require(roots.count == 1 && roots[0].position == .zero,"origin") }
        }
        let custom = try PrescribedField.custom(VelocityExpression("-sin(π*y)+x^2/2"),VelocityExpression("exp(-x^2)*cos(t)"))
        for f in PrescribedField.presets+[custom] {
            let canvas = PrescribedCanvas(metal:metal,field:f,refined:false)!
            let c = metal.newCommandBuffer(), bytes = 256*canvas.grid.height*16
            canvas.encode(c,interval:nil,time:1.25)
            let buffer = device.makeBuffer(length:bytes,options:.storageModeShared)!
            let e = c.makeBlitCommandEncoder()!
            e.copy(from:canvas.grid,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(),sourceSize:.init(width:256,height:canvas.grid.height,depth:1),
                   to:buffer,destinationOffset:0,destinationBytesPerRow:4096,destinationBytesPerImage:bytes)
            e.endEncoding(); finish(c)
            let data = buffer.contents().assumingMemoryBound(to:SIMD4<Float>.self)
            for i in stride(from:0,to:bytes/16,by:37) {
                let p = f.centre(i%256,i/256), expected = try f.velocity(p,1.25)
                let actual = WorldPoint(Double(data[i].x),Double(data[i].y))
                require(simd_distance(actual,expected)<2e-6 && abs(Double(data[i].z)-(f.stream(p,1.25) ?? 0))<2e-6,"CPU/Metal \(i)")
            }
        }
        note("bounded expressions and GPU samples")
    }
    func reverse() throws {
        var run = PrescribedSession2D(field:.gyre(oscillating:true))
        while run.time<3.14159 { try run.advance(to:3.14159) }
        let end = run.time
        var frozen = run.points
        let n = run.schedule.count
        run.reverse()
        for interval in run.schedule.reversed() {
            let reverse = try run.advance()!
            require(reverse.h == -interval.h && reverse.count == interval.count,"replay")
            for _ in 0..<interval.count {
                for i in frozen.indices {
                    let p = frozen[i], h = -interval.h
                    let a = try run.field.velocity(p,end)
                    let b = try run.field.velocity(p+a*(h/2),end)
                    let c = try run.field.velocity(p+b*(h/2),end)
                    let d = try run.field.velocity(p+c*h,end)
                    frozen[i] += (a+d+(b+c)*2)*(h/6)
                }
            }
        }
        let wrong = sqrt(frozen.indices.reduce(0) { $0+simd_distance_squared(frozen[$1],run.initial[$1]) }/Double(frozen.count))
        require(run.time == 0 && run.finished && run.history.count == n && run.exited.isEmpty && run.rms!*10<wrong,"reverse")
        note("unsteady RMS \(run.rms!) frozen \(wrong)")
        for (half,fine) in [(false,false),(true,false),(false,true)] {
            var r = PrescribedSession2D(field:.rotation,halfStep:half)
            let canvas = PrescribedCanvas(metal:metal,field:r.field,refined:fine)!
            let start = metal.newCommandBuffer(); canvas.encode(start,interval:nil,time:0); finish(start)
            for pass in 0...1 {
                if pass == 1 { r.reverse() }
                while pass == 0 ? r.time < 0.5 : !r.finished {
                    let cmd = metal.newCommandBuffer()
                    for _ in 0..<20 {
                        guard let interval = try r.advance(to:0.5) else { break }
                        canvas.encode(cmd,interval:interval,time:r.time)
                        let s = r.history.last!
                        require(simd_length(s.local)<1e-12 && simd_length(s.convective+s.point)<0.003 &&
                                simd_length(s.difference-s.convective)<1e-5,"material derivative")
                    }
                    finish(cmd)
                }
            }
            var value: Double?
            let cmd = metal.newCommandBuffer()
            canvas.measure(cmd) { value = $0 }; finish(cmd)
            spin(until:{value != nil},"dye error")
            require(value!>0 && value!<1 && r.rms!<1e-9,"return measures")
            note("half \(half) refined \(fine): RMS \(r.rms!) dye L1 \(value!)")
        }
    }
    func gyre() throws {
        for oscillating in [false,true] {
            let field = PrescribedField.gyre(oscillating:oscillating)
            for t in [0.0,2.5,7.5,13.0] {
                for i in 0...64 {
                    let x = Double(i)/64
                    for side in [0.0,1.0] {
                        let u = try field.velocity([2*side,x],t).x
                        let v = try field.velocity([2*x,side],t).y
                        require(abs(u)+abs(v)<1e-12,"normal flux")
                    }
                    let p = WorldPoint(2*x,0.34), h = 0.00001
                    let dx = try field.velocity(p+[h,0],t)-field.velocity(p-[h,0],t)
                    let dy = try field.velocity(p+[0,h],t)-field.velocity(p-[0,h],t)
                    require(abs(dx.x+dy.y)/(2*h)<1e-8,"divergence")
                    let psiY = (field.stream(p+[0,h],t)!-field.stream(p-[0,h],t)!)/(2*h)
                    let velocity = try field.velocity(p,t)
                    require(abs(psiY-velocity.x)<1e-8,"stream sign")
                }
            }
            func integrate(_ n: Int) throws -> WorldPoint {
                var p = WorldPoint(0.61,0.37), peak = 0.0
                let h = 2.0/Double(n)
                for k in 0..<n { p = try PrescribedSession2D.rk4(p,time:Double(k)*h,h:h,field:field,peak:&peak) }
                return p
            }
            let exact = try integrate(4096)
            let ratio = try simd_distance(integrate(32),exact)/simd_distance(integrate(64),exact)
            require((13...19).contains(ratio),"RK4 ratio \(ratio)")
            var run = PrescribedSession2D(field:field)
            while !run.finished { try run.advance() }
            let spread = run.points.map { abs($0.x-1) }.max()!
            require(run.time == 20 && run.exited.isEmpty && (oscillating ? spread>0.1 : spread<1e-5),"separator \(spread)")
            note("gyre oscillating \(oscillating) ratio \(ratio), spread \(spread)")
        }
    }
    func clock() throws {
        var run = PrescribedSession2D(field:.rotation)
        while !run.finished { try run.advance() }
        let final = 2*Double.pi
        require(run.time == final && run.schedule.count == 754,"exact clock")
        require(run.schedule.prefix(753).allSatisfy { $0.dt == 1.0/120 },"full intervals")
        require(abs(run.schedule.last!.dt-(final-753.0/120))<1e-12,"clipped interval")
        try run.advance()
        require(run.schedule.count == 754,"advanced past endpoint")
        for i in 0..<3 {
            let error = simd_distance(run.points[i],run.initial[i])*128
            require(error < 0.01 && !run.exited.contains(i),"rotation")
            note("rotation radius \(run.initial[i].x) error \(error) cells")
        }
        var saddle = PrescribedSession2D(field:.saddle)
        for _ in 0..<30 { try saddle.advance() }
        let area = saddle.points[0].x*saddle.points[3].y
        require(abs(area-0.0625)<1e-10,"saddle area")
        require(saddle.exited.contains(2),"open boundary")
    }
}
