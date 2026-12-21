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

    def test_v9_ring(self):
        self.run_mode("ring", timeout=900)

    def test_v9_surface(self):
        self.run_mode("surface", timeout=900)

    def test_v9_integrated_cost(self):
        self.run_mode("lightingCost", timeout=3600, validation=False)

    def test_h1_volume_reference(self):
        self.run_mode("volume", timeout=900)

    def test_h2_streamtubes(self):
        self.run_mode("tubes", timeout=600)

    def test_h1_h2_production_presentation(self):
        self.run_mode("presentation", timeout=900)

    def test_h1_h2_gpu_timing(self):
        self.run_mode("timing", timeout=600, validation=False)


    def test_h3_fewer_rays_while_dragging(self):
        self.run_mode("interactive", timeout=600)

    def test_g7_layers_on_off_and_concentration_versus_opacity(self):
        self.run_mode("diagnostics", timeout=1800)

    def test_g7_repeated_two_d_three_d_transitions(self):
        self.run_mode("transitions", timeout=900)

    def test_g7_performance_600_step_runs(self):
        self.run_mode("performance", timeout=3600, validation=False)

    def test_review_captures(self):
        # Writes PNGs to $VOLUME_CAPTURES, or .build/fluid-lab-evidence by default.
        self.run_mode("captures", timeout=600)


if __name__ == "__main__":
    unittest.main()
