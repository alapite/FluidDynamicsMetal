"""Visual-mathematics plan V0: reference fixtures, canonical lesson values, state hashes and GPU costs.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest discover -s Tests/Integration -p 'test_vision_baseline.py' -v

Raw metrics go to .build/vision/V0/. The frozen baseline copy (recorded in .build/vision/CURRENT_RUN by the V0
procedure in docs/plans/2026-12-19-visual-fluid-gap-closure.md) runs this same driver against the pre-change sources;
from the working checkout, test_scenario_hashes then also requires every scenario hash to match that frozen run.
"""
import json
import math
import os
from pathlib import Path
import unittest

try:
    from .lab_harness import ROOT, LabHarnessTestCase
except ImportError:
    from lab_harness import ROOT, LabHarnessTestCase

OUTPUT = ROOT / ".build/vision/V0"


def frozen_scenarios():
    """The frozen V0 copy's scenario hashes, or None when this checkout is that copy or none was recorded."""
    marker = ROOT / ".build/vision/CURRENT_RUN"
    if not marker.is_file():
        return None
    path = Path(marker.read_text().strip()) / "V0-test/.build/vision/V0/scenarios.json"
    if not path.is_file() or path.resolve() == (OUTPUT / "scenarios.json").resolve():
        return None
    return json.loads(path.read_text())


class VisionBaselineTests(LabHarnessTestCase):
    HARNESS = "VisionBaselineHarness.swift"
    TOPIC = "vision-baseline"

    def metrics(self, mode, **kwargs):
        stdout = self.run_mode(mode, **kwargs)
        lines = [line for line in stdout.splitlines() if line.startswith("VISION-METRICS ")]
        self.assertEqual(len(lines), 1, stdout)
        value = json.loads(lines[0][len("VISION-METRICS "):])
        OUTPUT.mkdir(parents=True, exist_ok=True)
        (OUTPUT / f"{mode}.json").write_text(json.dumps(value, indent=1, sort_keys=True), encoding="utf-8")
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

    def test_reference_fixtures(self):
        value = self.metrics("fixtures")
        self.assertFiniteTree(value)
        a = value["a"]
        self.assertEqual(a, 1 / 64)
        self.assertEqual(sorted(value["fixtures"]), ["181x319", "256x256", "320x180"])
        for grid, fixtures in value["fixtures"].items():
            self.assertEqual(fixtures["rotation"]["curl"], 2 * a, grid)
            self.assertEqual(fixtures["rotation"]["divergence"], 0, grid)
            self.assertEqual(fixtures["saddle"]["strainEigenvalues"], [-a, a], grid)
            self.assertEqual(fixtures["dilation"]["divergence"], 2 * a, grid)
            self.assertEqual(fixtures["rotation"]["strainEigenvalues"], [0, 0], grid)
            for name in ["rest", "translation", "rotation", "saddle", "dilation"]:
                self.assertEqual(fixtures[name]["productionInteriorMaxError"], [0, 0, 0], f"{grid} {name}")
                self.assertLessEqual(fixtures[name]["maxComponent"], 2.5)
                self.assertEqual(len(fixtures[name]["velocitySHA256"]), 64)
        self.assertEqual(value["pressureGradient"], [3, -2])

    def test_canonical_lesson_values(self):
        value = self.metrics("lessons")
        self.assertFiniteTree(value)
        probe = value["probe"]
        self.assertEqual(len(probe), 8)
        same = probe["same/left/core"], probe["same/left/rim"]
        self.assertGreater(same[1]["speed"], same[0]["speed"])
        self.assertGreater(abs(same[0]["curl"]), abs(same[1]["curl"]))
        opposite = value["circulation"]["opposite"]
        self.assertLess(abs(opposite["bothCoresLine"]), 0.1 * abs(opposite["oneCoreLine"]))
        for pair in ("same", "opposite"):
            reading = value["circulation"][pair]
            self.assertLess(abs(reading["oneCoreLine"] - reading["oneCoreArea"]), 0.05 * abs(reading["oneCoreLine"]))
        grid = value["gridArea"]
        self.assertEqual(grid["reliability"], "reliable")
        self.assertLess(abs(grid["ratio"] - 1), 0.1)
        self.assertGreater(grid["stretch"], 1)
        projection = value["projection"]
        self.assertEqual(projection["iterations"], [0, 1, 5, 10, 20, 40])
        self.assertLess(projection["divergenceAfterInteriorRMS"][-1], projection["divergenceAfterInteriorRMS"][0])

    def test_scenario_hashes(self):
        value = self.metrics("scenarios", timeout=1200)
        scenarios = value["scenarios"]
        self.assertEqual(len(scenarios), 6)
        for name, steps in scenarios.items():
            self.assertEqual(sorted(steps, key=int), ["0", "1", "100", "600"], name)
            for hashes in steps.values():
                self.assertTrue({"velocity", "dye", "pressure", "curl", "particles", "particleHistory"} <= set(hashes), name)
        OUTPUT.mkdir(parents=True, exist_ok=True)
        (OUTPUT / "scenarios.json").write_text(json.dumps(scenarios, indent=1, sort_keys=True), encoding="utf-8")
        frozen = frozen_scenarios()
        if frozen is None:
            print("No frozen V0 copy to compare against (this is the frozen copy, or none is recorded).")
            return
        self.assertEqual(sorted(frozen), sorted(scenarios))
        mismatches = []
        for name, steps in frozen.items():
            for step, hashes in steps.items():
                for key, digest in hashes.items():
                    if scenarios[name][step].get(key) != digest:
                        mismatches.append(f"{name} step {step} {key}")
        (OUTPUT / "replay-vs-frozen.txt").write_text("\n".join(mismatches) or "all scenario hashes match the frozen V0 copy\n",
                                                     encoding="utf-8")
        self.assertEqual(mismatches, [], "common state differs from the frozen V0 baseline")

    def test_baseline_gpu_costs(self):
        """Without Metal validation. Run on its own, after builds and simulator tests."""
        value = self.metrics("timing", timeout=900, validation=False)
        self.assertFiniteTree(value)
        for name, timing in value["timing"].items():
            self.assertGreater(timing["medianGPUmsPerStep"], 0, name)
            self.assertEqual(len(timing["runMedians"]), 5, name)
            self.assertGreater(timing["peakAllocatedBytes"], 0, name)


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
