import Foundation

// Fluid Lab F5: state and copy for the physical experiments (docs/physical-2d-contract.md). Pure value types; the
// Renderer owns the GPU session. Only the regimes verified in F2–F4 are offered: changing a preset changes ν (and
// for Taylor–Green and the channel nothing else); every change restarts the experiment.

enum PhysicalExperiment: Int, CaseIterable, Equatable, Sendable {
    case taylorGreen, channel, cylinder, shear, couette, oseen, cavity

    var title: String {
        switch self {
        case .taylorGreen: return "Decaying swirl"
        case .channel: return "Channel flow"
        case .cylinder: return "Flow past a cylinder"
        case .shear: return "Kelvin–Helmholtz shear"
        case .couette: return "Couette flow"
        case .oseen: return "Lamb–Oseen vortex"
        case .cavity: return "Lid-driven cavity"
        }
    }
    var question: String {
        switch self {
        case .taylorGreen: return "How fast does viscosity drain a swirl's energy?"
        case .channel: return "What speed profile does a steady push through a channel settle into?"
        case .cylinder: return "When does the wake behind a cylinder start to swing from side to side?"
        case .shear: return "Can sideways motion grow while total energy falls?"
        case .couette: return "How does a moving wall pull the fluid along?"
        case .oseen: return "What happens to the fastest ring as a vortex ages?"
        case .cavity: return "The lid slides right. Which way will the main vortex turn?"
        }
    }
    /// The verified viscosities (L²/T) offered for this experiment.
    var viscosities: [Double] {
        switch self {
        case .taylorGreen: return [0.01, 0.1]
        case .channel: return [PhysicalPresets.channelViscosity]
        case .shear: return [0.001]
        case .couette: return [0.1]
        case .oseen: return [0.05]
        case .cavity: return [0.01]
        case .cylinder: return [20.0, 100.0].map(CylinderExperiment.viscosity(reynolds:))
        }
    }
    /// Verified resolutions: cells per side (swirl), cells across the gap (channel), cells per diameter (cylinder).
    var resolutions: [Int] {
        switch self {
        case .taylorGreen: return [32, 64, 128]
        case .channel: return [16, 32, 64]
        case .cylinder: return [10, 20]
        case .shear, .oseen: return [256]
        case .couette: return [64]
        case .cavity: return [128]
        }
    }
    var defaultResolution: Int { self == .taylorGreen ? 1 : self == .channel ? 1 : 0 }
    func resolutionTitle(_ cells: Int) -> String {
        switch self {
        case .taylorGreen, .shear, .couette, .oseen, .cavity: return "\(cells)²"
        case .channel: return "\(cells) across"
        case .cylinder: return "\(cells) per D"
        }
    }
    func viscosityTitle(_ nu: Double) -> String {
        self == .cylinder ? "Re \(Int(CylinderExperiment.reynolds(viscosity: nu).rounded()))" : "ν = \(PhysicalFormat.number(nu))"
    }
    /// The verified end time (T).
    func endTime(nu: Double) -> Double {
        switch self {
        case .taylorGreen, .shear, .oseen: return 1
        case .channel, .couette: return 8
        case .cavity: return 22
        case .cylinder: return CylinderExperiment.reynolds(viscosity: nu) < 40 ? 6 : 12
        }
    }
    func setup(nu: Double, resolution cells: Int) -> PhysicalSetup {
        switch self {
        case .taylorGreen: return PhysicalPresets.taylorGreen(cells: cells, nu: nu)
        case .channel: return PhysicalPresets.channel(cellsAcross: cells, nu: nu)
        case .shear: return PhysicalPresets.shear(cells,delta:0.05)
        case .couette: return PhysicalPresets.couette(cells)
        case .oseen: return PhysicalPresets.oseen(cells)
        case .cavity: return PhysicalPresets.cavity(cells)
        case .cylinder: return CylinderExperiment.setup(reynolds: CylinderExperiment.reynolds(viscosity: nu), cellsPerDiameter: cells)
        }
    }
    var predictions: [String] {
        switch self {
        case .taylorGreen: return ["With ν ten times larger, the energy drops faster", "Energy drops at the same rate", "With ν ten times larger, the energy drops more slowly"]
        case .channel: return ["The centre keeps speeding up", "The centre levels off at a steady speed", "The flow swings back and forth"]
        case .shear: return ["Sideways energy grows", "Sideways energy only falls"]
        case .couette: return ["The profile approaches a straight line", "The centre moves fastest"]
        case .oseen: return ["The fastest ring moves outward", "The fastest ring moves inward"]
        case .cavity: return ["Clockwise", "Anticlockwise", "No main vortex forms"]
        case .cylinder: return ["Both wakes stay steady", "At Re 100 the wake swings from side to side; at Re 20 it stays steady", "Both wakes swing"]
        }
    }
    /// Index of the prediction the verified runs support.
    var supportedPrediction: Int { switch self { case .taylorGreen, .shear, .couette, .oseen, .cavity: return 0; case .channel, .cylinder: return 1 } }
}

/// One point of a run's history, taken from the GPU's per-step records at the first step at or after each of
/// `PhysicalLab.historyLimit` evenly spaced times, so plots have a uniform time axis.
struct PhysicalTracePoint: Equatable, Sendable {
    var time: Double, energyRatio: Double, probeV: Double
    var transverse = 0.0
    /// Δt of the step that reached `time` (0 for the initial point).
    var dt = 0.0
}

/// One measured sample, read back after a command buffer completed.
struct PhysicalSample: Equatable, Sendable {
    var comparison: String?
    var faceViscosity: SIMD2<Float>?
    var time = 0.0, dt = 0.0, steps = 0
    var energy = 0.0, initialEnergy = 0.0
    var divergenceRMS = 0.0, iterationsPerSolve = 0.0, unconverged = 0
    var inletFlux = 0.0, outletFlux = 0.0, probeV = 0.0
    var maxVorticity = 0.0
    /// Cell-centred u along the vertical line x = 0 (channel profile), bottom to top.
    var profile: [Double] = []
    var verticalVelocity: [Double] = []
    var vortexCentre: SIMD2<Double>?
    var finished = false
    var halt: String?
    var wallSeconds = 0.0
    /// Trace points newly crossed since the previous sample.
    var trace: [PhysicalTracePoint] = []
}

struct PhysicalLab: Equatable, Sendable {
    var shows = false
    var pairMode = 0
    var companion: PhysicalLab? {
        guard experiment == .taylorGreen, pairMode != 0 else { return nil }
        var other = self
        other.pairMode = 0
        if pairMode == 1 { other.chooseResolution(resolutionIndex == 2 ? 1 : resolutionIndex + 1) }
        else { other.chooseViscosity(1 - viscosityIndex) }
        return other
    }
    private(set) var experiment = PhysicalExperiment.taylorGreen
    private(set) var resolutionIndex = PhysicalExperiment.taylorGreen.defaultResolution
    private(set) var viscosityIndex = 1
    var running = false
    var prediction: Int?
    var showsWhy = false, showsCalculation = false, showsLegacy = false
    /// Restart counter: samples from an older generation are ignored.
    private(set) var generation: UInt64 = 0
    var wantsStream = false
    var wantsSpectrum = false
    var spectrum: EnergySpectrum?
    var spectrumFailed = false
    var streamMessage: String?
    private(set) var latest: PhysicalSample?
    /// Energy ratio and probe v at evenly spaced times, at most `historyLimit` + 1 points.
    private(set) var trace: [PhysicalTracePoint] = []
    var failure: String?
    static let historyLimit = 240

    init() {}
    /// A closed lab whose generation continues from `previous`.
    init(after previous: PhysicalLab) { generation = previous.generation &+ 1 }

    var nu: Double { experiment.viscosities[viscosityIndex] }
    var cells: Int { experiment.resolutions[resolutionIndex] }
    var endTime: Double { experiment.endTime(nu: nu) }
    var setup: PhysicalSetup { experiment.setup(nu: nu, resolution: cells) }
    var finished: Bool { latest?.finished == true || latest?.halt != nil }

    mutating func choose(_ value: PhysicalExperiment) {
        guard value != experiment else { return }
        pairMode = 0
        experiment = value; resolutionIndex = value.defaultResolution; viscosityIndex = value.viscosities.count - 1
        prediction = nil; restart()
    }
    mutating func chooseViscosity(_ index: Int) {
        guard experiment.viscosities.indices.contains(index), index != viscosityIndex else { return }
        viscosityIndex = index; restart()
    }
    mutating func chooseResolution(_ index: Int) {
        guard experiment.resolutions.indices.contains(index), index != resolutionIndex else { return }
        resolutionIndex = index; restart()
    }
    /// Every change restarts from t = 0, paused.
    mutating func restart() {
        generation &+= 1; latest = nil; trace = []; running = false; failure = nil
        wantsStream = false; streamMessage = nil
        wantsSpectrum = false; spectrum = nil; spectrumFailed = false
    }
    @discardableResult mutating func accept(_ sample: PhysicalSample, generation: UInt64) -> Bool {
        guard shows, generation == self.generation else { return false }
        latest = sample
        trace += sample.trace.filter { point in trace.last.map { point.time > $0.time } ?? true }
        if sample.finished || sample.halt != nil { running = false }
        return true
    }
}

enum PhysicalFormat {
    static func number(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e-3 && magnitude < 1e4 {
            let digits = magnitude >= 100 ? 1 : magnitude >= 1 ? 3 : 4
            var text = String(format: "%.\(digits)f", value)
            while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) { text.removeLast() }
            return text
        }
        return String(format: "%.2e", value)
    }
}

enum PhysicalCopy {
    static let heading = "Physical experiments"
    static let intro = "A separate solver with real units: lengths in L, times in T, viscosity ν in L²/T, density 1. Only the regimes checked against known solutions are offered."
    static let open = "Open physical experiments"
    static let legacyHeading = "Why the other modes have no viscosity"
    static let legacy = "Free Play and the lessons count steps, not time, and their motion damping multiplies every velocity by a fixed factor each step. That loss depends on how many steps run, not on how fast the velocity changes across space, so it is not viscosity, and a step count cannot be converted into seconds. Viscosity here is a diffusion term ν∇²u, and every run reports its time t."
    static let allocationFailure = "The physical experiment could not start: the GPU refused its buffers. Free Play is unchanged."

    static func units(_ lab: PhysicalLab) -> String {
        let s = lab.setup
        let grid = "\(s.nx) × \(s.ny) cells, Δx = \(PhysicalFormat.number(s.dx)) L, Δy = \(PhysicalFormat.number(s.dy)) L"
        switch lab.experiment {
        case .shear: return "Periodic unit square, δ = 0.05 L/T. \(grid). ν = 0.001 L²/T. Late roll-up is qualitative. Ends at 1 T."
        case .couette: return "Unit square, periodic x, top speed 1 L/T, bottom fixed. \(grid). ν = 0.1 L²/T. Ends at 8 T."
        case .oseen: return "Isolated vortex, initial age 1 T, Γ = 1 L²/T. Box [−4,4]² L. \(grid). ν = 0.05 L²/T. Ends at 1 T."
        case .cavity: return "Closed unit square. The lid moves right at 1 L/T. \(grid). ν = 0.01 L²/T, Re = 100. Ends at 22 T."
        case .taylorGreen:
            return "Box 2π × 2π L, periodic. \(grid). ν = \(PhysicalFormat.number(lab.nu)) L²/T. Runs to t = 1 T."
        case .channel:
            return "Channel height H = 1 L, walls at top and bottom, periodic along the flow, pushed by g = \(PhysicalFormat.number(PhysicalPresets.channelDrive)) L/T². \(grid). ν = \(PhysicalFormat.number(lab.nu)) L²/T. Runs to t = 8 T."
        case .cylinder:
            let re = CylinderExperiment.reynolds(viscosity: lab.nu)
            return "Channel 2.2 × 0.41 L, cylinder diameter D = 0.1 L, mean inflow U = 1 L/T. \(grid). ν = \(PhysicalFormat.number(lab.nu)) L²/T, so Re = UD/ν = \(Int(re.rounded())). Runs to t = \(Int(lab.endTime)) T."
        }
    }

    static func readout(_ lab: PhysicalLab) -> String {
        guard let s = lab.latest else { return "t = 0 T. Press Run or Step." }
        var parts = ["t = \(String(format: "%.3f", s.time)) T", "\(s.steps) step\(s.steps == 1 ? "" : "s")", "Δt = \(PhysicalFormat.number(s.dt)) T",
                     "RMS ∇·u = \(PhysicalFormat.number(s.divergenceRMS)) T⁻¹"]
        switch lab.experiment {
        case .shear: parts.append("Eᵥ = \(PhysicalFormat.number(lab.trace.last?.transverse ?? 0)) L⁴/T²")
        case .couette, .oseen: parts.append("Profile maximum \(PhysicalFormat.number(s.profile.max() ?? 0)) L/T")
        case .cavity:
            if let centre = s.vortexCentre {
                parts.append(String(format:"Main vortex near (%.3f, %.3f) L",centre.x,centre.y))
            } else { parts.append("No resolved vortex yet") }
        case .taylorGreen:
            parts.append("E/E₀ = \(String(format: "%.4f", s.energy / max(1e-30, s.initialEnergy))), exp(−4νt) = \(String(format: "%.4f", exp(-4 * lab.nu * s.time)))")
        case .channel:
            let centre = s.profile.isEmpty ? 0 : s.profile[s.profile.count / 2]
            parts.append("centre u = \(String(format: "%.4f", centre)) L/T (steady gH²/(8ν) = \(String(format: "%.4f", PhysicalPresets.poiseuille(y: 0.5, nu: lab.nu))))")
        case .cylinder:
            parts.append("wake v = \(String(format: "%+.4f", s.probeV)) L/T")
            parts.append("outflow ÷ inflow = \(String(format: "%.5f", s.outletFlux / max(1e-30, s.inletFlux)))")
        }
        var text = parts.joined(separator: " · ") + "."
        if let halt = s.halt { text += " " + halt } else if s.finished { text += " Finished at the verified end time." }
        return text
    }

    static func feedback(_ lab: PhysicalLab) -> String {
        guard let prediction = lab.prediction else { return "" }
        guard lab.finished, lab.latest?.halt == nil else { return "Run to the end time to check your prediction." }
        let right = prediction == lab.experiment.supportedPrediction
        let evidence: String
        switch lab.experiment {
        case .shear, .couette, .oseen, .cavity: evidence = why(lab.experiment)
        case .taylorGreen:
            evidence = "Energy decays as exp(−4νt): at t = 1 that is 0.961 for ν = 0.01 and 0.670 for ν = 0.1. Try the other ν and compare."
        case .channel:
            evidence = "Friction at the walls balances the push, so the profile stops changing and matches gy(H − y)/(2ν), with centre speed gH²/(8ν) = 1."
        case .cylinder:
            evidence = "At Re 20 viscosity damps any wobble and the wake stays steady. At Re 100 vortices are shed alternately, about St = fD/U ≈ 0.3. Run the other Re to see both."
        }
        return (right ? "Consistent with the run. " : "Not what the runs show. ") + evidence
    }

    static func why(_ experiment: PhysicalExperiment) -> String {
        switch experiment {
        case .shear: return "The disturbance draws energy from the opposing currents. Sideways motion grows as the layers roll up."
        case .couette: return "Viscosity transfers momentum from the lid. With no pressure drive, the steady velocity rises linearly from bottom to top."
        case .oseen: return "Viscosity spreads the spinning core. The fastest ring moves outward as its speed falls."
        case .cavity: return "The lid drags fluid right. The wall turns it downward, and the return flow moves left below the core. That clockwise loop gives negative circulation when measured anticlockwise."
        case .taylorGreen:
            return "Viscosity spreads momentum from fast to slow fluid. In this swirl, neighbouring cells move in opposite directions, so that spreading cancels the motion everywhere at once; the larger ν, the faster it goes."
        case .channel:
            return "The push g accelerates all the fluid equally, but the walls hold their layer at rest. Viscosity passes that drag inward until friction balances the push everywhere, giving the parabolic profile."
        case .cylinder:
            return "Re = UD/ν compares how strongly the flow carries momentum with how fast viscosity smooths it. At low Re viscosity wins and the wake is steady; above roughly Re 47 it swings from side to side and sheds vortices."
        }
    }

    static func calculation(_ lab: PhysicalLab) -> String {
        switch lab.experiment {
        case .shear: return "Eᵥ = ½ Δx Δy Σ v², counting each periodic face once."
        case .couette: return "ν u″ = 0 with u(0) = 0 and u(H) = U gives u = Uy/H."
        case .oseen: return "vθ = Γ[1 − exp(−r²/(4ν(t + 1)))]/(2πr). The peak radius grows as √(t + 1)."
        case .cavity: return "Re = UL/ν = 1 × 1 / 0.01 = 100. Sum u Δy upward from the bottom to get streamfunction ψ. Its interior minimum locates the main vortex. Circulation Γ = ∮ u · dl equals the signed vorticity integrated over the enclosed area."
        case .taylorGreen:
            return "u = sin x cos y e^(−2νt), v = −cos x sin y e^(−2νt), so E(t)/E(0) = e^(−4νt). With ν = \(PhysicalFormat.number(lab.nu)): E(1)/E(0) = \(String(format: "%.4f", exp(-4 * lab.nu)))."
        case .channel:
            return "Steady balance ν u″ = −g with u = 0 at both walls gives u(y) = g y(H − y)/(2ν); the centre speed is gH²/(8ν) = \(String(format: "%.3f", PhysicalPresets.channelDrive / (8 * lab.nu))) L/T and the flux gH³/(12ν) = \(String(format: "%.4f", PhysicalPresets.channelDrive / (12 * lab.nu))) L²/T."
        case .cylinder:
            let re = CylinderExperiment.reynolds(viscosity: lab.nu)
            return "Re = UD/ν = 1 × 0.1 ÷ \(PhysicalFormat.number(lab.nu)) = \(Int(re.rounded())). The shedding frequency f is measured from the wake signal; the Strouhal number St = fD/U. The checked runs give St ≈ 0.31 at Re 100 on both resolutions."
        }
    }

    static func plotTitle(_ experiment: PhysicalExperiment) -> String {
        switch experiment {
        case .taylorGreen: return "Energy E/E₀ against time: measured (solid) and e^(−4νt) (dashed)"
        case .channel: return "Speed u across the channel, bottom to top: measured (solid) and exact solution (dashed)"
        case .shear: return "Transverse kinetic energy Eᵥ (L⁴/T²) over time"
        case .couette: return "Speed (L/T) by height: measured and steady (dashed)"
        case .oseen: return "Mean tangential speed (L/T) in concentric rings"
        case .cavity: return "Centreline velocities (L/T): u bottom to top, v left to right"
        case .cylinder: return "Wake signal: cross-stream speed v behind the cylinder against time"
        }
    }
}
