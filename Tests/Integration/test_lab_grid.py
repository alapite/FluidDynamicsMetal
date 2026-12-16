"""Fluid Lab B1/B2 material grid transport and area checks against the freshly built Mac metallib.

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_grid
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabGridTests(LabHarnessTestCase):
    HARNESS = "LabGridHarness.swift"
    TOPIC = "grid"

    def test_b1_material_transport(self):
        self.run_mode("transport")

    def test_b2_cell_area_and_reliability(self):
        self.run_mode("area", timeout=600)


del LabHarnessTestCase

if __name__ == "__main__":
    unittest.main()
