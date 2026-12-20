import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionFieldsHarness {
    static func main() throws {
        try runLabHarness(["geometry": { ($0 as! FieldCheck).geometry() },
                           "anatomy": { ($0 as! FieldCheck).anatomy() }],
                          make: { FieldCheck(device:$0,library:$1) })
    }
}

@MainActor
final class FieldCheck: LabCheck {
    lazy var science = ScientificRenderer(metal:metal)!
    lazy var visualization = FieldVisualization(metal:metal)
    lazy var sim = FluidSimulation(width:n,height:n,metal:metal)
    func sample(_ data: [SIMD2<Float>], index: Int = 0, extent: Float = 1, contours: Bool = true) -> (ContourSample,[SIMD4<Float>]) {
        let command = metal.newCommandBuffer(), target = renderTarget()
        Slab.clearInitialFields(sim.allTextures, commandBuffer:command)
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from:texture(data),to:sim.field(DisplayField(rawValue:index) ?? .velocity)); blit.endEncoding()
        visualization.encodeStatistics(command:command,simulation:sim,includeDye:index == 0)
        var result: ContourSample?
        science.encode(command:command,simulation:sim,statistics:visualization.statistics,destination:target,
                       viewport:.init(originX:0,originY:0,width:256,height:256,znear:0,zfar:1),
                       index:index,scale:.init(mode:1,extent:extent,count:4,spacing:0.5),
                       contours:contours,paused:true) { result = $0 }
        finish(command); spin(until:{ result != nil },"contour readback")
        return (result!,pixels(target))
    }
    func geometry() {
        let plane = field { x,_ in SIMD2(x/256,0) }
        let (a,_) = sample(plane)
        require(a.segments.count == 255 && a.peak == 255.5/256,"plane count and maximum")
        for line in a.segments { require(abs(line.x-128)<0.1 && abs(line.z-128)<0.1,"straight level") }
        require(!a.labels(size:.init(512,512),grid:.init(256,256)).isEmpty,"joined labels")
        let uniform = Array(repeating:SIMD2<Float>(0.5,0),count:n*n)
        require(sample(uniform).0.segments.isEmpty,"equality plateau")
        let locked = sample(plane,contours:false).1
        let ramp = sample(field { x,y in SIMD2((x+2*y)/768,0) },contours:false).1
        for row in [0,1,77,255] {
            for column in [0,1,128,255] {
                let raw = (Double(column)+0.5+2*(255.5-Double(row)))/768
                let red = 0.015+(0.94-0.015)*raw
                require(abs(Double(ramp[row*n+column].x)-red)<0.003,"gather orientation or border")
            }
        }
        var brighter = plane; brighter[0].x = 3
        require(sample(brighter,contours:false).1[72] == locked[72],"locked colour changed")
        let stripes = sample(uniform,extent:0.25,contours:false).1
        require(stripes[0] != stripes[5],"clipping stripes")
        for high: Float in [0.625,0.75,1] {
            var saddle = Array(repeating:SIMD2<Float>(0.25,0),count:n*n)
            saddle[0].x = high; saddle[n+1].x = high
            let r = sample(saddle).0
            let top = r.segments.first { $0.y == 0.5 && $0.x < 1.5 }!
            require(high >= 0.75 ? top.z == 1.5 : top.z == 0.5,"asymptotic decider \(top)")
        }
        let (r,_) = lessonRenderer(.advection)
        r.allocationPolicy.failNextAllocationForTesting(.scientific)
        r.setScience(true)
        require(r.state.science.failed && !r.state.science.enabled && r.state.stepCount == 0,"allocation")
        r.setScience(true); require(r.state.science.enabled,"retry")
        let before = read(r.simulation!.velocity.ping)
        let saved = r.state.stepCount
        for index in 0...4 {
            r.perform(.choose("vision.fields.quantity",index))
            r.perform(.choose("vision.fields.levels",3))
            r.perform(.press("vision.fields.finer"))
            let scale = r.state.science.scales[index]
            require(scale.spacing > 0 && scale.spacing.isFinite,"numeric spacing")
        }
        r.setScience(false)
        require(r.state.stepCount == saved && read(r.simulation!.velocity.ping) == before,"control side effects")
        note("plane and saddles, equality, clipping, lock, labels and retry")
    }
    func anatomy() {
        let a = 1.0/64
        for spin in [false,true] {
            let data = field { x,y in spin ? a*SIMD2(128-y,x-128) : a*SIMD2(x-128,128-y) }
            let (r,p) = sample(data,index:4,extent:Float(4*a*a),contours:false)
            let c = p[n*128+128]
            require(r.peak == Float(4*a*a) && (spin ? c.z > c.x : c.x > c.z),"W sign or magnitude \(r.peak) \(c)")
        }
        for cells in [32,64,128] {
            let setup = PhysicalExperiment.taylorGreen.setup(nu:0.1,resolution:cells)
            let solver = PhysicalFluid2D(metal:metal,setup:setup,historyCapacity:32)!
            let command = metal.newCommandBuffer()
            solver.encodeReset(command:command); finish(command)
            for step in 0...1 {
                if step == 1 {
                    let advance = metal.newCommandBuffer()
                    solver.encodeStep(command:advance,count:1); finish(advance)
                }
                let faces = solver.faceValues()
                let solved = PeriodicStream.solve(setup,u:faces.u,v:faces.v)!
                require(solved.validated && solved.error < 0.001,"reconstruction \(solved.error)")
                require(abs(solved.psi.map(Double.init).reduce(0,+)) < 0.001,"null mode")
                var worst = 0.0
                for j in 0..<cells { for i in 0..<cells {
                    let k = j*cells+i, x = Double(i)*setup.dx, y = Double(j)*setup.dy
                    let gx = Double(solved.psi[j*cells+(i+1)%cells]-solved.psi[j*cells+(i+cells-1)%cells])/(2*setup.dx)
                    let gy = Double(solved.psi[(k+cells)%(cells*cells)]-solved.psi[(k+cells*cells-cells)%(cells*cells)])/(2*setup.dy)
                    worst = max(worst,abs(gx*sin(x)*cos(y)-gy*cos(x)*sin(y)))
                } }
                require(worst < 0.001,"tangency")
                require(PeriodicStream.solve(setup,u:faces.u.map { $0+1 },v:faces.v) == nil,"mean flow")
                var walls = setup
                walls.y = .walls
                require(PeriodicStream.solve(walls,u:faces.u,v:faces.v) == nil,"nonperiodic")
                let divergent = (0..<faces.u.count).map { Float(sin(Double($0%(cells+1))*setup.dx)) }
                let invalid = PeriodicStream.solve(setup,u:divergent,v:Array(repeating:0,count:faces.v.count))
                require(invalid?.validated == false && invalid!.error > 0.99,"divergent flow accepted")
                note("\(cells) step \(step): relative L2 \(solved.error), max tangent residual \(worst)")
            }
        }
        note("rotation and strain W = ±\(4*a*a)")
    }
}
