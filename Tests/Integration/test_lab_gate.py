"""Fluid Lab G2/G3 gate checks: tool invariance and overlay GPU budget.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_gate
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabGateTests(LabHarnessTestCase):
    HARNESS = "LabGateHarness.swift"
    TOPIC = "gate"

    def test_gate_tools_do_not_change_simulation(self):
        self.run_mode("invariance", timeout=900)

    def test_gate_overlay_gpu_budget(self):
        """Optimized build without Metal validation: median of run p95 GPU times ≤ 1.25× baseline."""
        self.run_mode("timing", timeout=900, validation=False)


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
