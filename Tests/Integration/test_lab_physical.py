"""Fluid Lab F1–F5 physical 2D solver checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_physical
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabPhysicalTests(LabHarnessTestCase):
    HARNESS = "PhysicalHarness.swift"
    TOPIC = "physical"
    EXTRA = ("PhysicalReference.swift",)

    def test_f1_double_reference_taylor_green(self):
        self.run_mode("reference", timeout=900, validation=False)

    def test_f2_gpu_periodic_taylor_green(self):
        self.run_mode("periodic", timeout=900)

    def test_f3_wall_channel(self):
        self.run_mode("walls", timeout=900)

    def test_f4_cylinder_re20_steady_wake(self):
        self.run_mode("cylinder20", timeout=2400, validation=False)

    def test_f4_cylinder_re100_shedding(self):
        self.run_mode("cylinder100", timeout=3600, validation=False)

    def test_f5_every_preset_through_the_session(self):
        self.run_mode("presets", timeout=1800, validation=False)


if __name__ == "__main__":
    unittest.main()
