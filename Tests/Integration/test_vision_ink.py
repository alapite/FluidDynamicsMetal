"""V5 passive inks and motion. Build the Mac app first."""
try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionInkTests(LabHarnessTestCase):
    HARNESS = "VisionInkHarness.swift"
    TOPIC = "vision-ink"

    def test_transport(self):
        self.assertIn("passive transport", self.run_mode("transport"))

    def test_playback(self):
        self.assertIn("identical at 1x", self.run_mode("playback"))

    def test_lic(self):
        self.assertIn("horizontal LIC", self.run_mode("lic"))

    def test_moving_budget(self):
        self.assertIn("LIC budget passed", self.run_mode("timing", validation=False, timeout=900))
