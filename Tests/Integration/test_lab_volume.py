"""Fluid Lab H1–H2 volume rendering, clip plane, combined mode and streamtubes against the freshly built
Mac metallib (docs/3d-volume-contract.md).

Build the Mac Debug scheme first. Run with:
    python3 -m unittest -v Tests.Integration.test_lab_volume
"""
import unittest

try:
    from .lab_harness import LabHarnessTestCase
except ImportError:
    from lab_harness import LabHarnessTestCase


class LabVolumeTests(LabHarnessTestCase):
    HARNESS = "VolumeHarness.swift"
    TOPIC = "volume"

    def test_h1_volume_reference(self):
        self.run_mode("volume", timeout=900)

    def test_h2_streamtubes(self):
        self.run_mode("tubes", timeout=600)

    def test_h1_h2_production_presentation(self):
        self.run_mode("presentation", timeout=900)

    def test_h1_h2_gpu_timing(self):
        self.run_mode("timing", timeout=600, validation=False)


    def test_review_captures(self):
        # Writes PNGs to $VOLUME_CAPTURES, or .build/fluid-lab-evidence by default.
        self.run_mode("captures", timeout=600)


if __name__ == "__main__":
    unittest.main()
