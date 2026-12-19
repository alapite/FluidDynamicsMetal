"""V2: GPU reads and mathematical operators on stored values."""
try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionOperatorsTests(LabHarnessTestCase):
    HARNESS = "VisionOperatorsHarness.swift"
    TOPIC = "vision-operators"

    def test_stencils(self):
        self.assertIn("18 affine cases", self.run_mode("stencils"))

    def test_steps(self):
        self.assertIn("20 trace cycles", self.run_mode("steps"))
