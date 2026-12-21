"""Run explicitly after the Mac build. GRID_SIZES selects additional approved grids."""
import os
import unittest
from unittest.mock import patch
from lab_harness import LabHarnessTestCase
from cavity_paths import RUN


class Fields(LabHarnessTestCase):
    HARNESS = "CavitySensitivity.swift"
    TOPIC = "cavity-fields"

    def test_fields(self):
        root = RUN / "grids"
        root.mkdir(parents=True, exist_ok=True)
        with patch.dict(os.environ, CAVITY_OUTPUT=str(root)):
            for n in os.getenv("GRID_SIZES", "32 64 128 256").split():
                result = self.run_mode("grid"+n, timeout=14400, validation=False)
                (root / f"{n}.log").write_text(result)
                self.assertEqual((root / f"{n}.bin").stat().st_size,8*int(n)*(int(n)+1))

    def test_pilots(self):
        for n in (256,512):
            print(self.run_mode(f"pilot{n}",timeout=600,validation=False))


if __name__ == "__main__":
    unittest.main()
