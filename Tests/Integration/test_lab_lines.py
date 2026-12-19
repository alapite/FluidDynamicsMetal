"""Fluid Lab B3 streamline, trail and LIC checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_lines
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabLinesTests(LabHarnessTestCase):
    HARNESS = "LabLinesHarness.swift"
    TOPIC = "lines"

    def test_b3_frozen_streamlines(self):
        self.run_mode("streamlines")

    def test_b3_trails_separate_only_in_changing_flow(self):
        self.run_mode("trails", timeout=600)

    def test_b3_engraved_lic_cache_and_styles(self):
        self.run_mode("lic")


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
