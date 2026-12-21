"""Fluid Lab E1–E3 and G5 comparison checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_comparison
"""
import subprocess
import unittest

try:
    from .lab_harness import EVIDENCE, LabHarnessTestCase
except ImportError:
    from lab_harness import EVIDENCE, LabHarnessTestCase


class LabComparisonTests(LabHarnessTestCase):
    HARNESS = "LabComparisonHarness.swift"
    TOPIC = "comparison"

    def test_matched_physical(self):
        self.run_mode("matched", timeout=900)

    def test_e1_identical_runs_agree_and_share_nothing(self):
        self.run_mode("paired", timeout=900)

    def test_e2_difference_and_histories(self):
        self.run_mode("difference")

    def test_e1_e3_renderer_lifecycle(self):
        self.run_mode("lifecycle", timeout=900)

    def test_g5_causal_examples(self):
        self.run_mode("causal", timeout=900)

    def test_g5_dual_session_gpu_budget(self):
        """Optimized build without Metal validation: comparison ≤ 1.25× two serial single-run advances.

        Run this on its own, after builds and simulator tests.
        """
        booted = subprocess.run(["xcrun", "simctl", "list", "devices", "booted"], capture_output=True, text=True)
        simulators = sum("(Booted)" in line for line in booted.stdout.splitlines())
        note = f"timing environment: {simulators} booted simulator(s)\n"
        try:
            self.run_mode("timing", timeout=900, validation=False)
        finally:
            log = EVIDENCE / "lab-comparison-timing.log"
            if log.exists():
                log.write_text(note + log.read_text(encoding="utf-8"), encoding="utf-8")


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
