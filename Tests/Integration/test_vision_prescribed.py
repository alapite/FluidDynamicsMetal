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
