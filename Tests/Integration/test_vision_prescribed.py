try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class PrescribedTests(LabHarnessTestCase):
    HARNESS = "VisionPrescribedHarness.swift"
    TOPIC = "vision-prescribed"

    def test_clock(self):
        self.assertIn("rotation", self.run_mode("clock"))

    def test_gyre(self):
        self.assertIn("spread", self.run_mode("gyre"))

    def test_expressions(self):
        self.assertIn("GPU samples", self.run_mode("expressions"))

    def test_reverse(self):
        self.assertIn("dye L1", self.run_mode("reverse"))
