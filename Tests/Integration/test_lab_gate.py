"""Fluid Lab G2/G3 gate checks: tool invariance and overlay GPU budget.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_gate
"""
import subprocess
import unittest

try:
    from .lab_harness import EVIDENCE, LabHarnessTestCase
except ImportError:
    from lab_harness import EVIDENCE, LabHarnessTestCase


class LabGateTests(LabHarnessTestCase):
    HARNESS = "LabGateHarness.swift"
    TOPIC = "gate"

    def test_gate_tools_do_not_change_simulation(self):
        self.run_mode("invariance", timeout=900)

    def test_gate_overlay_gpu_budget(self):
        """Optimized build without Metal validation: median of run GPU busy time per frame ≤ 1.25× baseline.

        Per-buffer median/p95 latency, span and CPU time are logged as diagnostics. Run this on its own, after
        builds and simulator tests; an over-budget result stands and is reported with the environment below.
        """
        booted = subprocess.run(["xcrun", "simctl", "list", "devices", "booted"], capture_output=True, text=True)
        simulators = sum("(Booted)" in line for line in booted.stdout.splitlines())
        note = f"timing environment: {simulators} booted simulator(s)\n"
        try:
            self.run_mode("timing", timeout=900, validation=False)
        finally:
            log = EVIDENCE / "lab-gate-timing.log"
            if log.exists():
                log.write_text(note + log.read_text(encoding="utf-8"), encoding="utf-8")


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
