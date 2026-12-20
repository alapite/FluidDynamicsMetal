"""Shared runner for the Fluid Lab release 2 and 3 GPU harnesses.

Each test module compiles Sources/Shared, LabHarnessSupport.swift and its own harness against the
freshly built Mac Debug metallib, then runs one mode per test with Metal validation enabled.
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
    "Renderer.swift", "LabInspection.swift", "ProbeSampler.swift", "LabTools.swift", "LabReadback.swift",
    "MaterialGrid.swift", "FlowLines.swift", "CirculationMeasurement.swift", "LabToolsEngine.swift", "ProjectionTrace.swift", "ProjectionLab.swift", "ComparisonSession.swift", "PhysicalLabSession.swift", "FlowDiagnostics.swift", "ComparisonLab.swift", "LabPanel.swift",
    "SimulationTypes3D.swift", "VolumeField3D.swift", "FluidSimulation3D.swift", "PressureProjection3D.swift",
    "TracerSystem3D.swift", "ExperimentRecipes3D.swift", "FieldVisualization3D.swift", "VolumeRenderer3D.swift", "Streamtubes3D.swift",
    "InspectionState3D.swift", "Camera3D.swift", "PhysicalFluid2D.swift", "PhysicalBoundaries.swift", "CylinderExperiment.swift", "Prescribed.swift", "PrescribedCanvas.swift", "VelocityExpression.swift", "PhysicalLab.swift", "GridGeometry2D.swift"]]
EVIDENCE = ROOT / ".build/fluid-lab-evidence"


class LabHarnessTestCase(unittest.TestCase):
    HARNESS = None   # file name in Tests/Integration
    TOPIC = None
    EXTRA = ()       # further Tests/Integration files compiled with the harness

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
        cls.directory = tempfile.TemporaryDirectory(prefix=f"fluid-lab-{cls.TOPIC}-")
        cls.addClassCleanup(cls.directory.cleanup)
        cls.executable = Path(cls.directory.name) / f"lab-{cls.TOPIC}"
        here = Path(__file__).parent
        result = subprocess.run(
            ["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O", "-D", "VISION_TESTING", *map(str, SOURCES),
             str(here / "LabHarnessSupport.swift"), *[str(here / name) for name in cls.EXTRA], str(here / cls.HARNESS),
             "-o", str(cls.executable)],
            capture_output=True, text=True, timeout=400)
        if result.returncode != 0:
            raise AssertionError(result.stdout + result.stderr)
        EVIDENCE.mkdir(parents=True, exist_ok=True)

    def run_mode(self, mode, timeout=300, validation=True):
        env = dict(os.environ, MTL_DEBUG_LAYER="1") if validation else {k: v for k, v in os.environ.items() if k != "MTL_DEBUG_LAYER"}
        result = subprocess.run([str(self.executable), str(self.library), mode], capture_output=True, text=True,
                                timeout=timeout, env=env)
        (EVIDENCE / f"lab-{self.TOPIC}-{mode}.log").write_text(result.stdout + result.stderr, encoding="utf-8")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"PASS: {mode}", result.stdout)
        return result.stdout
