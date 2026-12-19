import Foundation
import MetalKit
import simd

/// Fluid Lab B1/B2: material grid transport and cell area. Usage: lab-grid <metallib> <mode>
@main
@MainActor
struct LabGridHarness {
    static func main() throws {
        try runLabHarness(["transport": { try ($0 as! GridCheck).transport() },
                           "area": { try ($0 as! GridCheck).area() }],
                          make: { GridCheck(device: $0, library: $1) })
    }
}

@MainActor
final class GridCheck: LabCheck {
    var size: SIMD2<Float> { SIMD2(Float(n), Float(n)) }
    func nodes(_ grid: MaterialGrid) -> [MaterialNode] { readBuffer(grid.nodes, as: MaterialNode.self, count: MaterialLattice.nodeCount) }
    func initialNodes() -> [MaterialNode] {
        (0..<MaterialLattice.nodeCount).map { let p = MaterialLattice.initialPosition(id: $0) / size; return SIMD4(p.x, p.y, 0, 0) }
    }
    func advance(_ grid: MaterialGrid, velocity: MTLTexture, steps: Int, from start: Int = 0) {
        let command = metal.newCommandBuffer()
        for step in start..<(start + steps) { grid.encodeAdvance(command: command, velocity: velocity, step: step) }
        finish(command)
    }
    func freshGrid() -> MaterialGrid {
        guard let grid = MaterialGrid(metal: metal) else { require(false, "Material grid allocation failed"); fatalError() }
        let command = metal.newCommandBuffer(); grid.encodeReset(command: command, grid: size); finish(command)
        return grid
    }

    func transport() throws {
        // Reset: stable IDs at their analytic positions.
        let grid = freshGrid()
        let initial = nodes(grid)
        require(initial == initialNodes(), "Reset must place every node at its analytic lattice position")
        note("reset: \(MaterialLattice.nodeCount) nodes (65×65, 8×8 cells, 8 subdivisions) at analytic positions 64…192")

        // Zero flow: nothing moves, bitwise.
        advance(grid, velocity: texture([SIMD2<Float>](repeating: .zero, count: n * n)), steps: 50)
        require(nodes(grid) == initial, "Zero flow must leave every node fixed")
        note("zero flow: 50 steps, every node bitwise unchanged")

        // Constant flow: each node travels exactly steps × v cells.
        let v = SIMD2<Float>(0.5, 0.25), steps = 40
        let moving = freshGrid()
        advance(moving, velocity: texture([SIMD2<Float>](repeating: v, count: n * n)), steps: steps)
        let moved = nodes(moving)
        var worst: Float = 0
        for (a, b) in zip(initial, moved) {
            require(b.z == 0, "No node may escape in a small constant flow")
            worst = max(worst, simd_length((b.xy - a.xy) * size - Float(steps) * v))
        }
        require(worst < 1e-3, "Constant flow displacement error \(worst) cells")
        note("constant flow v = (0.5, 0.25) cells/step (storage, y down): 40 steps move every node (20, 10) cells, max error \(worst) cells")

        // Same velocity sampling and displacement as the passive markers in a real lesson.
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let mode = SimulationMode.experiment(.dyeStretching), adjustment = ExperimentAdjustment.strength(.strong)
        var command = metal.newCommandBuffer()
        simulation.encodeReset(command: command, mode: mode, adjustment: adjustment)
        finish(command)
        // Start nodes at the GPU's own marker positions (bit for bit).
        let starts = readBuffer(simulation.particles.positions, as: SIMD2<Float>.self, count: ParticleSystem.count)
        var seeded = initialNodes()
        for i in 0..<ParticleSystem.count { seeded[i] = SIMD4(starts[i].x, starts[i].y, 0, 0) }
        command = metal.newCommandBuffer()
        simulation.materialGrid!.encodeUpload(seeded, command: command)
        finish(command)
        command = metal.newCommandBuffer()
        for step in 0..<120 { simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
        finish(command)
        let particles = readBuffer(simulation.particles.positions, as: SIMD2<Float>.self, count: ParticleSystem.count)
        let lesson = nodes(simulation.materialGrid!)
        var compared = 0
        for i in 0..<ParticleSystem.count where lesson[i].z == 0 {
            require(lesson[i].xy == particles[i], "Node \(i) differs from the marker started at the same point")
            compared += 1
        }
        require(compared > 200, "Too few comparable nodes (\(compared))")
        note("strong Stretching, 120 production steps: \(compared) nodes started at marker positions equal the markers bitwise (\(256 - compared) escaped, never clamped)")

        // Restart reproduces coordinates.
        func run() -> [MaterialNode] {
            let s = FluidSimulation(width: n, height: n, metal: metal)
            let c = metal.newCommandBuffer()
            s.encodeReset(command: c, mode: mode, adjustment: adjustment)
            for step in 0..<100 { s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
            finish(c); return nodes(s.materialGrid!)
        }
        require(run() == run(), "Restart must reproduce node coordinates bitwise")
        note("restart: two runs of 100 strong steps give bitwise identical nodes")

        // Escaped nodes freeze and are never recycled.
        let escaping = freshGrid(), strong = texture([SIMD2<Float>](repeating: SIMD2(3, 0), count: n * n))
        advance(escaping, velocity: strong, steps: 30)
        let at30 = nodes(escaping)
        advance(escaping, velocity: strong, steps: 30, from: 30)
        let at60 = nodes(escaping)
        let escaped30 = at30.filter { $0.z != 0 }.count, escaped60 = at60.filter { $0.z != 0 }.count
        for (a, b) in zip(at30, at60) where a.z != 0 { require(a == b, "An escaped node moved or was recycled") }
        require(escaped30 > 0 && escaped60 >= escaped30 && at60.allSatisfy { $0.z == 0 || $0.x * Float(n) <= 254.5 + 1e-3 },
                "Escape flags must persist and stay inside the domain")
        note("strong uniform flow (3 cells/step): \(escaped30) escaped by step 30, \(escaped60) by step 60; escaped nodes frozen with their step, never recycled")

        // Through the Renderer: hidden and visible grids agree, and paused redraws are inert.
        let (shown, shownView) = lessonRenderer(.dyeStretching)
        let (hidden, hiddenView) = lessonRenderer(.dyeStretching)
        shown.setGridShown(true)
        step(shown, shownView, 60); step(hidden, hiddenView, 60)
        let visible = nodes(shown.simulation.materialGrid!)
        require(visible == nodes(hidden.simulation.materialGrid!), "Hidden and visible grids must agree")
        for _ in 0..<5 { shown.draw(in: shownView); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        drainGPU()
        require(shown.state.stepCount == 60 && nodes(shown.simulation.materialGrid!) == visible, "Paused redraws must not move the grid")
        require(hidden.labTools == nil, "A hidden grid must not create the lab tool engine")
        note("Renderer: grid shown vs hidden agree bitwise after 60 steps; 5 paused redraws leave step and nodes unchanged; hidden run created no tool engine")
    }

    func area() throws {
        // Exact transformed fixtures.
        let centre = SIMD2<Double>(128, 128)
        func transformed(_ f: (SIMD2<Double>) -> SIMD2<Double>) -> [MaterialNode] {
            initialNodes().map { node in
                let p = f(SIMD2(Double(node.x), Double(node.y)) * 256) / 256
                return SIMD4(Float(p.x), Float(p.y), 0, 0)
            }
        }
        let angle = 37.0 * .pi / 180
        let cases: [(String, (SIMD2<Double>) -> SIMD2<Double>)] = [
            ("translation (+17.3, −9.1)", { $0 + SIMD2(17.3, -9.1) }),
            ("rotation 37°", { let q = $0 - centre; return centre + SIMD2(cos(angle) * q.x - sin(angle) * q.y, sin(angle) * q.x + cos(angle) * q.y) }),
            ("shear x' = x + 0.6 y (det 1)", { let q = $0 - centre; return centre + SIMD2(q.x + 0.6 * q.y, q.y) }),
            ("stretch x ×2.5, y ÷2.5 (det 1)", { let q = $0 - centre; return centre + SIMD2(q.x * 2.5, q.y / 2.5) }),
        ]
        for (name, f) in cases {
            let nodes = transformed(f)
            var worst = 0.0
            for row in 0..<8 { for column in 0..<8 {
                let a = MaterialGridMath.assess(nodes: nodes, cell: SIMD2(Int32(column), Int32(row)))!
                require(a.reliability == .reliable, "\(name): cell \(column),\(row) should be reliable, got \(a.reliability)")
                worst = max(worst, abs(a.ratio - 1))
            } }
            require(worst <= 1e-3, "\(name): area ratio error \(worst) exceeds 0.1%")
            note("\(name): all 64 cells reliable; max |A/A₀ − 1| = \(String(format: "%.2e", worst))")
        }
        // Unreliable outlines are flagged.
        var nodes = initialNodes()
        let cell = SIMD2<Int32>(3, 3), boundary = MaterialLattice.boundary(cell: cell)
        nodes[boundary[5]].z = 1
        require(MaterialGridMath.assess(nodes: nodes, cell: cell)!.reliability == .exited, "An escaped boundary node must flag the cell")
        nodes = initialNodes(); for id in boundary { nodes[id] = nodes[boundary[0]] }
        require(MaterialGridMath.assess(nodes: nodes, cell: cell)!.reliability == .degenerate, "A collapsed outline must be degenerate")
        nodes = initialNodes(); nodes.swapAt(boundary[2], boundary[18])
        require(MaterialGridMath.assess(nodes: nodes, cell: cell)!.reliability == .selfIntersecting, "A folded outline must be flagged")
        nodes = initialNodes()
        for (k, id) in boundary.enumerated() where k % 2 == 1 {
            let p = SIMD2<Double>(Double(nodes[id].x), Double(nodes[id].y)) * 256
            let middle = SIMD2<Double>(Double(cell.x) * 16 + 72, Double(cell.y) * 16 + 72)
            let q = (p + simd_normalize(p - middle) * 1.5) / 256
            nodes[id] = SIMD4(Float(q.x), Float(q.y), 0, 0)
        }
        let wavy = MaterialGridMath.assess(nodes: nodes, cell: cell)!
        require(wavy.reliability == .underResolved, "16 vs 32 point disagreement above 1% must be flagged (\(wavy.refinementDisagreement))")
        note("flags: escaped node → exited; collapse → degenerate; fold → self-intersecting; 32 vs 16 points differ \(String(format: "%.1f", 100 * wavy.refinementDisagreement))% → under-resolved")

        // Actual integration drift on the GPU, reported separately from the exact fixtures.
        func drift(_ name: String, _ u: @escaping (Double, Double) -> SIMD2<Double>, steps: Int) {
            let grid = freshGrid()
            advance(grid, velocity: texture(field(u)), steps: steps)
            let moved = self.nodes(grid)
            var worst = 0.0, reliable = 0
            for row in 0..<8 { for column in 0..<8 {
                let a = MaterialGridMath.assess(nodes: moved, cell: SIMD2(Int32(column), Int32(row)))!
                if a.reliability == .reliable { reliable += 1; worst = max(worst, abs(a.ratio - 1)) }
            } }
            note("drift \(name), \(steps) GPU steps: \(reliable)/64 cells reliable, max |A/A₀ − 1| = \(String(format: "%.2e", worst))")
        }
        drift("rigid rotation Ω = 0.02 rad/step", { x, y in SIMD2(-0.02 * (y - 128), 0.02 * (x - 128)) }, steps: 314)
        drift("steady shear u = 0.005 (y − 128)", { x, y in SIMD2(0.005 * (y - 128), 0) }, steps: 150)
        drift("translation (0.37, −0.21)", { _, _ in SIMD2(0.37, -0.21) }, steps: 100)

        // Under-resolved case: strong stirring for the whole lesson.
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let mode = SimulationMode.experiment(.dyeStretching)
        for strength in StirringStrength.allCases {
            let adjustment = ExperimentAdjustment.strength(strength)
            var command = metal.newCommandBuffer()
            simulation.encodeReset(command: command, mode: mode, adjustment: adjustment)
            finish(command)
            var timeline: [String] = [], firstUnreliable: Int?
            for checkpoint in stride(from: 30, through: 600, by: 30) {
                command = metal.newCommandBuffer()
                for step in (checkpoint - 30)..<checkpoint { simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
                finish(command)
                let a = MaterialGridMath.assess(nodes: self.nodes(simulation.materialGrid!), cell: MaterialLattice.defaultCell)!
                if a.reliability != .reliable, firstUnreliable == nil { firstUnreliable = checkpoint }
                if checkpoint % 120 == 0 || checkpoint == 30 {
                    timeline.append("step \(checkpoint) A/A₀ \(String(format: "%.4f", a.ratio)) ×\(String(format: "%.2f", a.stretch)) \(a.reliability)")
                }
            }
            note("\(strength) default cell (4, 4) timeline: " + timeline.joined(separator: "; ") + "; first unreliable at step \(firstUnreliable.map(String.init) ?? "none")")
            let moved = self.nodes(simulation.materialGrid!)
            var counts: [String: Int] = [:], worst = 0.0, stretch = 0.0
            for row in 0..<8 { for column in 0..<8 {
                let a = MaterialGridMath.assess(nodes: moved, cell: SIMD2(Int32(column), Int32(row)))!
                counts["\(a.reliability)", default: 0] += 1
                if a.reliability == .reliable { worst = max(worst, abs(a.ratio - 1)); stretch = max(stretch, a.stretch) }
            } }
            let selected = MaterialGridMath.assess(nodes: moved, cell: MaterialLattice.defaultCell)!
            note("\(strength) stirring, 600 steps: \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); reliable max |A/A₀ − 1| = \(String(format: "%.3f", worst)), max outline ×\(String(format: "%.2f", stretch)); default cell (4, 4): A/A₀ = \(String(format: "%.4f", selected.ratio)), ×\(String(format: "%.2f", selected.stretch)) longer, \(selected.reliability)")
        }

        // Through the Renderer: the published reading equals an independent assessment.
        let (renderer, view) = lessonRenderer(.dyeStretching, adjustment: .strength(.strong))
        renderer.setGridShown(true)
        step(renderer, view, 120)
        spin(until: { renderer.state.shape.result.id?.step == 120 }, "grid reading at step 120")
        let direct = MaterialGridMath.assess(nodes: self.nodes(renderer.simulation.materialGrid!), cell: renderer.state.shape.cell)
        require(renderer.state.shape.result.value == direct, "Published area must equal the independent readback assessment")
        renderer.selectGridCell(SIMD2(5, 2))
        spin(until: { renderer.state.shape.result.value?.cell == SIMD2(5, 2) }, "new cell reading")
        require(renderer.state.shape.result.id?.step == 120, "Selecting a cell while paused must not step")
        let nodesNow = self.nodes(renderer.simulation.materialGrid!)
        let initial = initialNodes()
        for row in 0..<8 { for column in 0..<8 {
            let centre = MaterialLattice.initialPosition(id: MaterialLattice.id(column: column * 8 + 4, row: row * 8 + 4))
            require(MaterialGridMath.cell(containing: centre, nodes: initial) == SIMD2(Int32(column), Int32(row)), "Initial hit test for cell \(column),\(row)")
        } }
        // The interior node at a cell's centre is material of that cell: clicking it selects the cell.
        let inner = nodesNow[MaterialLattice.id(column: 1 * 8 + 4, row: 6 * 8 + 4)].xy * 256
        let hit = MaterialGridMath.cell(containing: inner, nodes: nodesNow)
        require(hit == SIMD2(1, 6), "Clicking the deformed cell's material centre must select it, got \(String(describing: hit))")
        note("Renderer step 120 (strong): published cell (4, 4) reading equals independent assessment; reselecting while paused keeps step 120; hit tests select all 64 initial cells and the deformed cell (2, 7) at its material centre")
    }
}
