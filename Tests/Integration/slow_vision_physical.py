"""Explicit, serial V7 qualification. Not run by default discovery."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
from unittest.mock import patch

try:
    from .lab_harness import LabHarnessTestCase, ROOT
except ImportError:
    from lab_harness import LabHarnessTestCase, ROOT


class Qualification(LabHarnessTestCase):
    HARNESS = "VisionPhysicalHarness.swift"
    TOPIC = "vision-physical"
    EXTRA = ("PhysicalReference.swift",)

    def test_2_couette(self):
        self.run_mode("couetteLong",timeout=900,validation=False)

    def test_3_cavity(self):
        self.run_mode("cavityLong",timeout=6000,validation=False)

    def test_4_oseen(self):
        self.run_mode("oseenLong",timeout=2700,validation=False)

    def test_5_sessions(self):
        self.run_mode("sessions",timeout=1200,validation=False)

    def test_1_shear(self):
        path = ROOT / ".build/vision/V7"
        path.mkdir(parents=True, exist_ok=True)
        identity = b"512 MAC SSP-RK3 C=D=0.2 nu=0.001 delta=0.05"
        for command in [["xcrun","swift","--version"],["xcodebuild","-version"],["sw_vers"],["sysctl","-n","machdep.cpu.brand_string"]]:
            identity += subprocess.check_output(command)
        for name in [self.HARNESS,*self.EXTRA,"lab_harness.py"]:
            identity += Path(__file__).with_name(name).read_bytes()
        cache = path / ("reference-"+hashlib.sha256(identity).hexdigest()+".log")
        if not cache.exists():
            result = self.run_mode("shearReference",timeout=3600,validation=False)
            cache.write_text(result)
        values = re.findall(r"^reference (?:0\.25|0\.5) (\S+)",cache.read_text(),re.M)
        self.assertEqual(len(values),2)
        with patch.dict(os.environ,SHEAR_REFERENCE=",".join(values)):
            self.run_mode("shearLong",timeout=3600,validation=False)
