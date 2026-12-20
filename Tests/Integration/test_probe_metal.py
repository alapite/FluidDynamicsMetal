"""Speed-and-spin probe checks (Fluid Lab A1/A3/A4) against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_probe_metal
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCES = [ROOT / "Sources/Shared" / name for name in [
    "MetalDevice.swift", "RenderShader.swift", "Slab.swift", "SimulationState.swift", "SimulationTypes.swift",
    "ExperimentRecipes.swift", "FluidSimulation.swift", "FieldVisualization.swift", "ParticleSystem.swift",
    "Renderer.swift", "LabInspection.swift", "ProbeSampler.swift", "LabTools.swift", "GridGeometry2D.swift", "LabReadback.swift", "MaterialGrid.swift", "FlowLines.swift", "CirculationMeasurement.swift", "LabToolsEngine.swift", "ProjectionTrace.swift", "ProjectionLab.swift", "ComparisonSession.swift", "PhysicalFluid2D.swift", "PhysicalBoundaries.swift", "CylinderExperiment.swift", "Prescribed.swift", "PrescribedCanvas.swift", "VelocityExpression.swift", "PhysicalLab.swift", "PhysicalLabSession.swift", "FlowDiagnostics.swift", "ComparisonLab.swift",
    "SimulationTypes3D.swift", "VolumeField3D.swift", "FluidSimulation3D.swift", "PressureProjection3D.swift",
    "TracerSystem3D.swift", "ExperimentRecipes3D.swift", "FieldVisualization3D.swift", "VolumeRenderer3D.swift", "Streamtubes3D.swift",
    "InspectionState3D.swift", "Camera3D.swift"]]
EVIDENCE = ROOT / ".build/fluid-lab-evidence"


class ProbeMetalTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        settings = subprocess.run(
            ["xcodebuild", "-project", str(ROOT / "FluidDynamicsMetal.xcodeproj"), "-scheme", "FluidDynamicsMetalOSX",
             "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64", "CODE_SIGNING_ALLOWED=NO",
             "-showBuildSettings", "-json"], capture_output=True, text=True, check=True)
        target = next(item["buildSettings"] for item in json.loads(settings.stdout)
                      if item["target"] == "FluidDynamicsMetalOSX")
        cls.library = Path(target["TARGET_BUILD_DIR"]) / target["WRAPPER_NAME"] / "Contents/Resources/default.metallib"
        if not cls.library.is_file():
            raise AssertionError("Build the Mac Debug scheme before running GPU checks")
        cls.directory = tempfile.TemporaryDirectory(prefix="fluid-probe-")
        cls.addClassCleanup(cls.directory.cleanup)
        cls.executable = Path(cls.directory.name) / "probe-check"
        result = subprocess.run(
            ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O", *map(str, SOURCES),
             str(Path(__file__).with_name("ProbeHarness.swift")), "-o", str(cls.executable)],
            capture_output=True, text=True, timeout=300)
        if result.returncode != 0:
            raise AssertionError(result.stdout + result.stderr)
        EVIDENCE.mkdir(parents=True, exist_ok=True)

    def run_mode(self, mode, timeout=300):
        result = subprocess.run([str(self.executable), str(self.library), mode, str(EVIDENCE)],
                                capture_output=True, text=True, timeout=timeout,
                                env=dict(os.environ, MTL_DEBUG_LAYER="1"))
        (EVIDENCE / f"probe-{mode}.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"PASS: {mode}", result.stdout)
        return result.stdout

    def test_a1_fixture_curl_matches_independent_reference(self):
        self.run_mode("fixtures")

    def test_a1_seeded_core_and_rim_pairs(self):
        self.run_mode("seeded-pairs")

    def test_a3_sampler_lifecycle_through_renderer(self):
        self.run_mode("sampler")

    def test_a4_legends_locks_and_glyphs(self):
        self.run_mode("legends")

    def test_gate_probe_gpu_budget(self):
        """Optimized build without Metal validation: median of run p95 GPU times ≤ 1.10× baseline."""
        result = subprocess.run([str(self.executable), str(self.library), "timing", str(EVIDENCE)],
                                capture_output=True, text=True, timeout=600,
                                env={k: v for k, v in os.environ.items() if k != "MTL_DEBUG_LAYER"})
        (EVIDENCE / "probe-timing.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: timing", result.stdout)

    def test_gate_diagnostics_do_not_change_simulation(self):
        self.run_mode("regression", timeout=600)


if __name__ == "__main__":
    unittest.main()
