"""Investigation only: compile PressureInvestigationHarness against production sources and run its modes.

Build the Mac Debug scheme first. Usage: python3 pressure_investigation.py [mode ...]
Logs go to docs/verification/fluid-lab/logs/pressure-investigation-<mode>.log; images to captures/.
"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
TEST = ROOT / "Tests/Integration"
sys.path.insert(0, str(TEST))
from lab_harness import SOURCES  # noqa: E402

FLUID_LAB = ROOT / "docs/verification/fluid-lab"


def metallib():
    settings = subprocess.run(
        ["xcodebuild", "-project", str(ROOT / "FluidDynamicsMetal.xcodeproj"), "-scheme", "FluidDynamicsMetalOSX",
         "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64", "CODE_SIGNING_ALLOWED=NO",
         "-showBuildSettings", "-json"], capture_output=True, text=True, check=True)
    target = next(i["buildSettings"] for i in json.loads(settings.stdout) if i["target"] == "FluidDynamicsMetalOSX")
    return Path(target["TARGET_BUILD_DIR"]) / target["WRAPPER_NAME"] / "Contents/Resources/default.metallib"


def main(modes):
    library = metallib()
    with tempfile.TemporaryDirectory(prefix="pressure-investigation-") as tmp:
        binary = Path(tmp) / "pressure-investigation"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O", *map(str, SOURCES),
                        str(TEST / "LabHarnessSupport.swift"), str(HERE / "PressureInvestigationHarness.swift"), "-o", str(binary)],
                       check=True)
        env = {k: v for k, v in os.environ.items() if k != "MTL_DEBUG_LAYER"}
        for mode in modes:
            result = subprocess.run([str(binary), str(library), mode, str(FLUID_LAB / "captures")],
                                    capture_output=True, text=True, env=env)
            log = FLUID_LAB / "logs" / f"pressure-investigation-{mode}.log"
            log.write_text(result.stdout + result.stderr, encoding="utf-8")
            print(f"{mode}: exit {result.returncode} → {log}")
            if result.returncode != 0:
                print(result.stdout[-3000:] + result.stderr[-3000:])
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] or ["sanity", "projection", "drift", "stability"]))
