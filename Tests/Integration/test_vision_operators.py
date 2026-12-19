"""V2: GPU reads and mathematical operators on stored values."""
from pathlib import Path

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class VisionOperatorsTests(LabHarnessTestCase):
    HARNESS = "VisionOperatorsHarness.swift"
    TOPIC = "vision-operators"

    def measured(self, mode):
        output = self.run_mode(mode)
        self.assertIn("Maximum absolute component errors:", output)
        directory = Path(__file__).resolve().parents[2] / ".build/vision/V2"
        directory.mkdir(exist_ok=True, parents=True)
        (directory / f"measured-{mode}.log").write_text(output, encoding="utf-8")
        return output

    def test_stencils(self):
        self.assertIn("18 affine cases", self.measured("stencils"))

    def test_steps(self):
        self.assertIn("20 trace cycles", self.measured("steps"))
