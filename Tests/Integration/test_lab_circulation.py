"""Fluid Lab C1–C3 circulation checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_circulation
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabCirculationTests(LabHarnessTestCase):
    HARNESS = "LabCirculationHarness.swift"
    TOPIC = "circulation"

    def test_c1_independent_estimators(self):
        self.run_mode("estimators", timeout=600)

    def test_c2_signed_contours(self):
        self.run_mode("contours")

    def test_c2_loop_lifecycle(self):
        self.run_mode("lifecycle")

    def test_c3_lesson_presets(self):
        self.run_mode("presets", timeout=600)


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
