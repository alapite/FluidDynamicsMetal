"""V4 quantitative rendering checks."""
try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionFieldsTests(LabHarnessTestCase):
    HARNESS = "VisionFieldsHarness.swift"
    TOPIC = "vision-fields"

    def test_geometry(self):
        self.assertIn("plane and saddles", self.run_mode("geometry"))

    def test_anatomy(self):
        self.assertIn("rotation and strain", self.run_mode("anatomy"))
