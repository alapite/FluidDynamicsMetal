"""Visual-mathematics plan V10: sessions and instruments combined. Build the Mac app first.

    python3 -m unittest discover -s Tests/Integration -p 'test_vision_journeys.py' -v

Raw metrics go to .build/vision/V10/. The native journeys are in Tests/UI/{macOS,iOS}/HUDUITests.swift.
"""
import json
import math
import unittest

try:
    from .lab_harness import ROOT, LabHarnessTestCase
except ImportError:
    from lab_harness import ROOT, LabHarnessTestCase

OUTPUT = ROOT / ".build/vision/V10"
FRAME_MS = 1000 / 60


class VisionJourneysTests(LabHarnessTestCase):
    HARNESS = "VisionJourneysHarness.swift"
    TOPIC = "vision-journeys"

    def test_background_and_foreground(self):
        self.assertIn("bitwise identical", self.run_mode("lifecycle", timeout=600))

    def test_sessions_restore_free_play(self):
        self.assertIn("matched an uncovered rotation bitwise", self.run_mode("sessions", timeout=600))

    def test_rapid_changes(self):
        self.assertIn("20 cycles through every 2D session", self.run_mode("rapid", timeout=900))

    def test_refusals_beside_other_instruments(self):
        self.assertIn("LIC refusal and Reduce Motion", self.run_mode("failures", timeout=900))

    def test_combined_costs(self):
        """Combinations of optional visuals report their own cost and must fit a 60 Hz frame on this host."""
        stdout = self.run_mode("combined", validation=False, timeout=1800)
        line = next(line for line in stdout.splitlines() if line.startswith("VISION-METRICS "))
        value = json.loads(line[len("VISION-METRICS "):])
        OUTPUT.mkdir(parents=True, exist_ok=True)
        (OUTPUT / "combined.json").write_text(json.dumps(value, indent=1, sort_keys=True), encoding="utf-8")
        self.assertEqual(len(value["combined"]), 10)
        for name, item in value["combined"].items():
            self.assertTrue(all(math.isfinite(number) and number > 0 for number in item.values()), name)
            self.assertLess(item["wallMsPerStep"], FRAME_MS, name)


if __name__ == "__main__":
    unittest.main()
