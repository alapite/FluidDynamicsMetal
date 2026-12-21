"""Explicit V7 investigation, separate from the unchanged qualification gate."""
from lab_harness import LabHarnessTestCase, ROOT
import unittest
import json
import math
import sys

PATH = ROOT / ".build/vision/V7/sensitivity"
MODES = ("baseline", "half", "quarter", "rk3", "loose", "tight", "strict", "cold")


def summarize():
    """Compare saved profiles without repeating the GPU runs."""
    ghia = ([-.04192,-.10150,-.15662,-.21090,-.20581,-.13641,.00332,.23151,.84123],
            [.09233,.16077,.17507,.05454,-.24533,-.22445,-.16914,-.08864])
    baseline = {}
    print("mode grid T u_RMS_Ghia v_RMS_Ghia u_RMS_shift v_RMS_shift max_abs_shift")
    for mode in MODES:
        lines = iter((PATH / f"{mode}.log").read_text().splitlines())
        for line in lines:
            if not line.startswith("sample "):
                continue
            _, grid, time, *_ = line.split()
            pair = [json.loads(next(lines)[2:]) for _ in range(2)]
            if mode == "baseline" and time == "22":
                baseline[grid] = pair
            metrics = []
            for reference in (ghia, baseline[grid]):
                differences = []
                for values, target in zip(pair, reference):
                    delta = [x-y for x,y in zip(values, target, strict=True)]
                    metrics.append(math.sqrt(sum(x*x for x in delta)/len(delta)))
                    differences.extend(delta)
            metrics.append(max(map(abs, differences)))
            print(mode, grid, time, *(f"{x:.8g}" for x in metrics))


class Sensitivity(LabHarnessTestCase):
    HARNESS = "CavitySensitivity.swift"
    TOPIC = "cavity-sensitivity"

    def test_matrix(self):
        PATH.mkdir(parents=True, exist_ok=True)
        for mode in MODES:
            with self.subTest(mode=mode):
                output = self.run_mode(mode, timeout=6000, validation=False)
                (PATH / f"{mode}.log").write_text(output)
                self.assertEqual(output.count("sample "), 12 if mode == "baseline" else 3)


if __name__ == "__main__":
    if sys.argv[1:] == ["--summary"]:
        summarize()
    else:
        unittest.main()
