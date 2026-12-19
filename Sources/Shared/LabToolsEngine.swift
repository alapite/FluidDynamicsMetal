import Metal
import simd

/// Every material-grid node and the selected cell's area, from one bounded copy.
struct GridSnapshot: Sendable {
    let nodes: [MaterialNode]
    let assessment: CellAreaAssessment?
}

/// GPU resources for the release 2 and 3 tools, created on first use. It never reads or writes
/// simulation state; the Renderer schedules it and publishes results through SimulationState.
@MainActor
final class LabToolsEngine {
    let flowLines: FlowLines
    let circulation: CirculationMeasurement
    let grid: LabReadback<GridSnapshot>
    let paths: LabReadback<PathComparison>
    let loops: LabReadback<[CirculationReading]>
    /// Latest delivered node positions, for selecting a cell by clicking its current outline.
    var latestNodes: [MaterialNode]?
    /// Step at which the seed marker was last released.
    var trailStartStep = 0
    /// Set when a request found no free slot; the next delivery asks again.
    var retryPending = false

    init?(metal: MetalDevice) {
        guard let circulation = try? CirculationMeasurement(metal: metal),
              let grid = LabReadback<GridSnapshot>(metal: metal, bytesPerSlot: MaterialLattice.nodeCount * MemoryLayout<MaterialNode>.stride,
                                                   label: "Material grid readback"),
              let paths = LabReadback<PathComparison>(metal: metal, bytesPerSlot: FlowLines.readbackBytes, label: "Streamline readback"),
              let loops = LabReadback<[CirculationReading]>(metal: metal, bytesPerSlot: CirculationMeasurement.polygonGroups * 16,
                                                            label: "Circulation results") else { return nil }
        flowLines = FlowLines(metal: metal)
        self.circulation = circulation; self.grid = grid; self.paths = paths; self.loops = loops
    }
    var inFlightCount: Int { grid.inFlightCount + paths.inFlightCount + loops.inFlightCount }
    func resetTransientState() {
        latestNodes = nil; trailStartStep = 0; retryPending = false
        flowLines.invalidateLIC()
    }
}
