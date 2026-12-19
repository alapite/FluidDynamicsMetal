"""V3 focused instrument checks (build the Mac app first)."""
try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionInstrumentsTests(LabHarnessTestCase):
    HARNESS = "VisionInstrumentsHarness.swift"
    TOPIC = "vision-instruments"

    def test_emissions(self):
        self.assertIn("1025 releases", self.run_mode("emissions"))

    def test_polygons(self):
        self.assertIn("vortex cancellation", self.run_mode("polygons"))

    def test_histories(self):
        self.assertIn("600 accepted samples", self.run_mode("histories"))
