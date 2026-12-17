"""Fluid Lab D1–D2 projection trace checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_projection
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabProjectionTests(LabHarnessTestCase):
    HARNESS = "LabProjectionHarness.swift"
    TOPIC = "projection"

    def test_d1_capture_leaves_the_step_unchanged(self):
        self.run_mode("capture", timeout=900)

    def test_d1_trace_lifecycle_and_recovery(self):
        self.run_mode("lifecycle")

    def test_d2_operators_against_cpu_stencil(self):
        self.run_mode("numerics", timeout=600)

    def test_d2_lesson_fixtures(self):
        self.run_mode("fixtures", timeout=900)


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
