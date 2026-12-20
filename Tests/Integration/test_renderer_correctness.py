"""Exercise production renderer helpers against the freshly built Mac shaders."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class RendererCorrectnessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        settings = subprocess.run(
            ["xcodebuild", "-project", str(ROOT / "FluidDynamicsMetal.xcodeproj"),
             "-scheme", "FluidDynamicsMetalOSX", "-configuration", "Debug",
             "-destination", "platform=macOS,arch=arm64", "CODE_SIGNING_ALLOWED=NO",
             "-showBuildSettings", "-json"], capture_output=True, text=True, check=True)
        target = next(item["buildSettings"] for item in json.loads(settings.stdout)
                      if item["target"] == "FluidDynamicsMetalOSX")
        cls.library = Path(target["TARGET_BUILD_DIR"]) / target["WRAPPER_NAME"] / "Contents/Resources/default.metallib"
        if not cls.library.is_file():
            raise AssertionError("Build the Mac Debug scheme before running GPU checks")
        cls.directory = tempfile.TemporaryDirectory(prefix="fluid-correctness-")
        cls.addClassCleanup(cls.directory.cleanup)
        cls.executable = Path(cls.directory.name) / "renderer-check"
        cls.optimized_executable = Path(cls.directory.name) / "renderer-check-optimized"
        sources = [ROOT / "Sources/Shared" / name for name in
                   ["MetalDevice.swift", "RenderShader.swift", "Slab.swift",
                    "SimulationState.swift", "SimulationTypes.swift", "ExperimentRecipes.swift", "FluidSimulation.swift", "FieldVisualization.swift", "ParticleSystem.swift", "Renderer.swift", "LabInspection.swift", "ProbeSampler.swift", "LabTools.swift", "GridGeometry2D.swift", "LabReadback.swift", "MaterialGrid.swift", "FlowLines.swift", "CirculationMeasurement.swift", "LabToolsEngine.swift", "ProjectionTrace.swift", "ProjectionLab.swift", "ComparisonSession.swift", "PhysicalFluid2D.swift", "PhysicalBoundaries.swift", "CylinderExperiment.swift", "Prescribed.swift", "PrescribedCanvas.swift", "VelocityExpression.swift", "PhysicalLab.swift", "PhysicalLabSession.swift", "FlowDiagnostics.swift", "ComparisonLab.swift",
                      "SimulationTypes3D.swift", "VolumeField3D.swift", "FluidSimulation3D.swift",
                      "PressureProjection3D.swift", "TracerSystem3D.swift", "ExperimentRecipes3D.swift", "FieldVisualization3D.swift", "VolumeRenderer3D.swift", "Streamtubes3D.swift",
                     "InspectionState3D.swift", "Camera3D.swift"]]
        for executable, optimization in [(cls.executable, "-Onone"), (cls.optimized_executable, "-O")]:
            result = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", optimization,
                 *map(str, sources), str(Path(__file__).with_suffix(".swift")),
                 "-o", str(executable)], capture_output=True, text=True, timeout=120)
            if result.returncode != 0:
                raise AssertionError(result.stdout + result.stderr)

    def run_check(self, mode, optimized=False):
        executable = self.optimized_executable if optimized else self.executable
        environment = dict(os.environ, MTL_DEBUG_LAYER="1")
        return subprocess.run([str(executable), str(self.library), mode],
                              capture_output=True, text=True, timeout=60, env=environment)

    def test_initial_fields_are_cleared_and_remain_zero_without_input(self):
        result = self.run_check("initialization")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: initialization", result.stdout)

    def test_pipeline_factory_preserves_missing_function_errors(self):
        result = self.run_check("factory-errors")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: factory-errors", result.stdout)

    def test_pipeline_cache_separates_names_and_formats(self):
        result = self.run_check("cache")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: cache", result.stdout)

    def test_mouse_origin_injects_one_splat_and_release_stops_dye(self):
        result = self.run_check("mouse-origin")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: mouse-origin", result.stdout)

    def test_shader_wrapper_fails_immediately_with_context(self):
        for mode, vertex, fragment in [("missing-vertex", "missingVertex", "advect"),
                                       ("missing-fragment", "vertexShader", "missingFragment")]:
            for optimized in [False, True]:
                with self.subTest(mode=mode, optimized=optimized):
                    result = self.run_check(mode, optimized=optimized)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Metal render pipeline initialization failed", result.stderr)
                    self.assertIn(f"vertex: {vertex}", result.stderr)
                    self.assertIn(f"fragment: {fragment}", result.stderr)
                    self.assertIn("pixel format: 65", result.stderr)  # MTLPixelFormat.rg16Float
                    self.assertIn("failedToCreateFunction", result.stderr)


if __name__ == "__main__":
    unittest.main()
