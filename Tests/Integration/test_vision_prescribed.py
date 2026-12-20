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

    def test_session(self):
        self.assertIn("session restoration", self.run_mode("session"))

    def test_diffusion(self):
        self.assertIn("heat mass error", self.run_mode("diffusion"))

    def test_timing(self):
        self.assertIn("prescribed ratio", self.run_mode("timing", validation=False))
