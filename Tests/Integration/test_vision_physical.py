"""V7 bounded stage/operator checks. Full endpoints live in slow_vision_physical.py."""
try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionPhysicalTests(LabHarnessTestCase):
    HARNESS = "VisionPhysicalHarness.swift"
    TOPIC = "vision-physical"
    EXTRA = ("PhysicalReference.swift",)

    def test_operators(self):
        self.assertIn("basis matrices", self.run_mode("operators"))

    def test_shear(self):
        self.assertIn("FFT projection", self.run_mode("shear"))

    def test_couette(self):
        self.assertIn("Couette", self.run_mode("couette"))

    def test_cavity(self):
        self.assertIn("cavity 128", self.run_mode("cavity"))

    def test_oseen(self):
        self.assertIn("Oseen", self.run_mode("oseen"))

    def test_pilot(self):
        self.assertIn("projected seconds", self.run_mode("pilot",validation=False))
