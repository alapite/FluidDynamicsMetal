"""Visual-mathematics plan V1: the same fluid under every compatible tool, and native navigation's engine side.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest discover -s Tests/Integration -p 'test_vision_workspace.py' -v

Raw metrics go to .build/vision/V1/. The timing tests run without Metal validation; run them after builds and
simulator tests. test_paired_baseline_costs alternates the frozen V0 copy's driver (recorded in
.build/vision/CURRENT_RUN) with this checkout's; it is skipped when no frozen copy is recorded.
"""
import importlib.util
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import unittest

try:
    from .lab_harness import ROOT, LabHarnessTestCase
except ImportError:
    from lab_harness import ROOT, LabHarnessTestCase

OUTPUT = ROOT / ".build/vision/V1"
PAIRS = 5


class VisionWorkspaceTests(LabHarnessTestCase):
    HARNESS = "VisionWorkspaceHarness.swift"
    TOPIC = "vision-workspace"

    def metrics(self, mode, **kwargs):
        stdout = self.run_mode(mode, **kwargs)
        lines = [line for line in stdout.splitlines() if line.startswith("VISION-METRICS ")]
        self.assertEqual(len(lines), 1, stdout)
        value = json.loads(lines[0][len("VISION-METRICS "):])
        OUTPUT.mkdir(parents=True, exist_ok=True)
        (OUTPUT / f"workspace-{mode}.json").write_text(json.dumps(value, indent=1, sort_keys=True), encoding="utf-8")
        return value

    def assertFiniteTree(self, value, path="metrics"):
        if isinstance(value, dict):
            for key, item in value.items():
                self.assertFiniteTree(item, f"{path}.{key}")
        elif isinstance(value, list):
            for index, item in enumerate(value):
                self.assertFiniteTree(item, f"{path}[{index}]")
        elif isinstance(value, float):
            self.assertTrue(math.isfinite(value), path)

    def test_first_delivery_journey(self):
        value = self.metrics("journey", timeout=600)
        self.assertFiniteTree(value)
        self.assertEqual(set(value["journey"]), {"320x180", "180x320"})
        for name, run in value["journey"].items():
            readings = run["readings"]
            self.assertGreater(readings["probe"]["coreCurl"], readings["probe"]["rimCurl"], name)
            self.assertAlmostEqual(readings["gridReleaseRatio"], 1, delta=1e-4)
            self.assertNotEqual(run["paused"]["velocity"], run["stepped"]["velocity"], name)

    def test_observation_invariant(self):
        value = self.metrics("invariant", timeout=1200)
        self.assertEqual(len(value["invariant"]), 4)
        for name, run in value["invariant"].items():
            self.assertTrue({"0", "1", "100", "600"} <= set(run["off"]), name)

    def test_thousand_free_play_steps(self):
        value = self.metrics("freeplay", timeout=900)
        self.assertFiniteTree(value)
        self.assertIn("1000", value["freeplay"]["common"])
        self.assertTrue(math.isfinite(value["freeplay"]["areaRatio1000"]))

    def test_resize(self):
        value = self.metrics("resize", timeout=600)
        self.assertEqual(set(value["resize"]), {"320x180->400x300", "320x180->180x320"})

    def test_allocation_failure(self):
        value = self.metrics("allocation", timeout=600)
        self.assertEqual(set(value["allocation"]), {"materialGrid", "seedTracer", "labTools", "probeSampler"})

    def test_enter_exit_cycles(self):
        value = self.metrics("cycles", timeout=600)
        self.assertEqual(len(value["cycles"]["allocatedBytes"]), 20)
        self.assertLessEqual(value["cycles"]["growthAfterSecondCycle"], 1 << 20)

    def test_tool_overlay_costs(self):
        """Same-candidate off/on: every tool shown is a standard 2D overlay set (target median paired ratio ≤ 1.25)."""
        value = self.metrics("timing", validation=False, timeout=900)
        self.assertFiniteTree(value)
        for name, item in value["timing"].items():
            self.assertEqual(len(item["ratios"]), 5, name)
            self.assertLessEqual(item["pairedRatio"], 1.25, f"{name}: tools-on cost {item['pairedRatio']:.3f}× tools-off")


def _baseline_root():
    marker = ROOT / ".build/vision/CURRENT_RUN"
    if not marker.is_file():
        return None
    root = Path(marker.read_text().strip()) / "V0-test"
    return root if root.is_dir() and root.resolve() != ROOT.resolve() else None


def _harness_for(root, directory):
    """Compiles `root`'s own VisionBaselineHarness with `root`'s own source list and returns (executable, metallib)."""
    spec = importlib.util.spec_from_file_location(f"lab_harness_{abs(hash(str(root)))}", root / "Tests/Integration/lab_harness.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    settings = subprocess.run(
        ["xcodebuild", "-project", str(root / "FluidDynamicsMetal.xcodeproj"), "-scheme", "FluidDynamicsMetalOSX",
         "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64", "CODE_SIGNING_ALLOWED=NO",
         "-showBuildSettings", "-json"], capture_output=True, text=True, check=True)
    target = next(item["buildSettings"] for item in json.loads(settings.stdout) if item["target"] == "FluidDynamicsMetalOSX")
    library = Path(target["TARGET_BUILD_DIR"]) / target["WRAPPER_NAME"] / "Contents/Resources/default.metallib"
    if not library.is_file():
        raise AssertionError(f"Build the Mac Debug scheme in {root} first")
    executable = Path(directory) / f"baseline-driver-{abs(hash(str(root)))}"
    here = root / "Tests/Integration"
    result = subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O", *map(str, module.SOURCES),
                             str(here / "LabHarnessSupport.swift"), str(here / "VisionBaselineHarness.swift"), "-o", str(executable)],
                            capture_output=True, text=True, timeout=400)
    if result.returncode != 0:
        raise AssertionError(result.stdout + result.stderr)
    return executable, library, target["TARGET_BUILD_DIR"]


def _timing(executable, library):
    env = {k: v for k, v in os.environ.items() if k != "MTL_DEBUG_LAYER"}
    result = subprocess.run([str(executable), str(library), "timing"], capture_output=True, text=True, timeout=900, env=env)
    if result.returncode != 0 or "PASS: timing" not in result.stdout:
        raise AssertionError(result.stdout + result.stderr)
    line = next(line for line in result.stdout.splitlines() if line.startswith("VISION-METRICS "))
    return json.loads(line[len("VISION-METRICS "):]), result.stdout


class VisionPairedBaselineCosts(unittest.TestCase):
    def test_paired_baseline_costs(self):
        """V0-test driver vs this checkout's driver, alternating, tools disabled (target median paired ratio ≤ 1.10)."""
        baseline = _baseline_root()
        if baseline is None:
            self.skipTest("no frozen V0 copy recorded in .build/vision/CURRENT_RUN")
        with tempfile.TemporaryDirectory(prefix="vision-paired-") as directory:
            base_exe, base_lib, base_dir = _harness_for(baseline, directory)
            cand_exe, cand_lib, cand_dir = _harness_for(ROOT, directory)
            self.assertNotEqual(base_dir, cand_dir, "shared build products invalidate a pair")
            pairs, logs = [], []
            for index in range(PAIRS):
                # Alternate which side runs first, so drift affects both equally.
                order = [("baseline", base_exe, base_lib), ("candidate", cand_exe, cand_lib)]
                if index % 2:
                    order.reverse()
                pair = {}
                for name, exe, lib in order:
                    pair[name], stdout = _timing(exe, lib)
                    logs.append(f"--- pair {index} {name}\n{stdout}")
                pairs.append(pair)
        OUTPUT.mkdir(parents=True, exist_ok=True)
        (OUTPUT / "paired-baseline.log").write_text("\n".join(logs), encoding="utf-8")
        summary = {}
        for config in pairs[0]["baseline"]["timing"]:
            ratios = [p["candidate"]["timing"][config]["medianGPUmsPerStep"] / p["baseline"]["timing"][config]["medianGPUmsPerStep"]
                      for p in pairs]
            busy = [p["candidate"]["timing"][config]["busyMsPerStep"] / p["baseline"]["timing"][config]["busyMsPerStep"] for p in pairs]
            summary[config] = {"pairedRatios": ratios, "medianRatio": statistics.median(ratios), "busyRatios": busy,
                               "medianBusyRatio": statistics.median(busy),
                               "baselinePeak": max(p["baseline"]["timing"][config]["peakAllocatedBytes"] for p in pairs),
                               "candidatePeak": max(p["candidate"]["timing"][config]["peakAllocatedBytes"] for p in pairs)}
        (OUTPUT / "paired-baseline.json").write_text(json.dumps({"baseline": str(baseline), "summary": summary,
                                                                  "pairs": pairs}, indent=1, sort_keys=True), encoding="utf-8")
        for config, item in summary.items():
            self.assertLessEqual(item["medianRatio"], 1.10, f"{config}: candidate {item['medianRatio']:.3f}× V0")


if __name__ == "__main__":
    unittest.main()
