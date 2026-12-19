import Metal
import simd

// Fluid Lab E1–E2: two independent 256² lesson runs from one recipe that differ in exactly one parameter, advanced
// by one transport clock, with GPU energy and enstrophy histories and a matched A, B and A − B presentation.
// Run A is the Renderer's own simulation; this object owns run B and every comparison resource. Nothing here
// writes run A.

@MainActor
final class ComparisonSession {
    /// Step 0 plus one entry per accepted lesson step.
    nonisolated static var historyCapacity: Int { FlowDiagnostics.historyCapacity }
    /// Test hook: refuse the next allocation.
    static var failNextAllocationForTesting = false

    let setup: ComparisonSetup
    let b: FluidSimulation
    let visualizationB: FieldVisualization
    let diagnostics: FlowDiagnostics
    var difference: MTLTexture { diagnostics.difference }
    var failNextSampleForTesting: Bool {
        get { diagnostics.failNextSampleForTesting }
        set { diagnostics.failNextSampleForTesting = newValue }
    }

    init?(metal: MetalDevice, setup: ComparisonSetup) {
        if Self.failNextAllocationForTesting { Self.failNextAllocationForTesting = false; return nil }
        guard let diagnostics = FlowDiagnostics(metal: metal) else { return nil }
        let n = ExperimentRecipes.gridSize
        self.setup = setup; self.diagnostics = diagnostics
        b = FluidSimulation(width: n, height: n, metal: metal)
        visualizationB = FieldVisualization(metal: metal)
    }

    func encodeReset(command: MTLCommandBuffer, seed: SIMD2<Float>?) {
        b.encodeReset(command: command, mode: .experiment(setup.lesson), adjustment: setup.adjustmentB, seed: seed)
    }
    /// B uses the same tuning as A on every step, so tuning sliders change both runs alike.
    func encodeStep(command: MTLCommandBuffer, step: Int, tuning: SimulationTuning = .lesson) {
        b.encodeStep(command: command, tuning: tuning, mode: .experiment(setup.lesson), adjustment: setup.adjustmentB,
                     step: step, pressurePasses: setup.pressurePassesB)
    }
    @discardableResult
    func encodeSample(command: MTLCommandBuffer, a: FluidSimulation, step: Int,
                      deliver: @escaping @MainActor (ComparisonSample?) -> Void) -> Bool {
        diagnostics.encodeSample(command: command, a: a, b: b, step: step, deliver: deliver)
    }
    nonisolated static func paneViewports(count: Int, width: Double, height: Double) -> [MTLViewport] {
        FlowDiagnostics.paneViewports(count: count, width: width, height: height)
    }
    func encodePresentation(command: MTLCommandBuffer, a: FluidSimulation, visualizationA: FieldVisualization,
                            destination: MTLTexture, panes: [(ComparisonPane, MTLViewport)], field: DisplayField) {
        diagnostics.encodePresentation(command: command, a: a, visualizationA: visualizationA, b: b, visualizationB: visualizationB,
                                       destination: destination, panes: panes, field: field)
    }
}
