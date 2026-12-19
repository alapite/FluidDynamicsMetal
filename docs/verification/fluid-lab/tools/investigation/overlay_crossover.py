"""Scratch-only: build both shaders, run the real gate and a balanced ordering diagnostic."""
from pathlib import Path
import hashlib
import os
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
TEST = ROOT / "Tests/Integration"
sys.path.insert(0, str(TEST))
from lab_harness import SOURCES


def run(*args):
    subprocess.run(args, check=True, env={k: v for k, v in os.environ.items() if k != "MTL_DEBUG_LAYER"})


def compile_harness(source, binary):
    run("xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
        *SOURCES, TEST / "LabHarnessSupport.swift", source, "-o", binary)


def diagnostic(tmp):
    text = (TEST / "LabGateHarness.swift").read_text()
    start = text.index("            var runs:")
    end = text.index('        print("device ', start)
    text = text[:start] + '''            let b = Configuration.baseline, o = Configuration.overlays, l = Configuration.overlaysEngraved
            for (block, order) in [[b,o,l],[o,l,b],[l,b,o],[l,o,b],[o,b,l],[b,l,o]].enumerated() {
                for config in order {
                    let values = timedRun(config, lesson: lesson, adjustment: adjustment, steps: 600, target: target, tools: tools)
                    print("\\(lesson.title) block=\\(block) \\(config.rawValue) p95=\\(p95(values))")
                }
            }
        }
    }
}
'''
    text = text.replace("var overBudget: [String] = []", "")
    text = text.replace("var times: [Double]", "var first: MTLCommandBuffer?; var last: MTLCommandBuffer?; var times: [Double]")
    text = text.replace("command.commit(); inFlight", "if first == nil { first = command }; last = command; command.commit(); inFlight")
    text = text.replace("times.append((done.", "precondition(done.status == .completed); times.append((done.")
    text = text.replace("        return times", '''        let span = (last!.gpuEndTime - first!.gpuStartTime) * 1000 / Double(steps)
        print(String(format: "span_ms_per_frame=%.6f ", span), terminator: "")
        return times''')
    source = tmp / "Crossover.swift"
    source.write_text(text)
    compile_harness(source, tmp / "cross")


def main(tmp, mode):
    shader = tmp / "Sources/Shared/Shaders.metal"
    shader.parent.mkdir(parents=True)
    shader.write_bytes((ROOT / "Sources/Shared/Shaders.metal").read_bytes())
    for name in ["stock", "trim"]:
        if name == "trim":
            subprocess.run(["git", "apply", HERE / "overlay-shader-prototype.patch"], cwd=tmp, check=True)
        run("xcrun", "metal", shader, "-o", tmp / f"{name}.metallib")
    if mode == "gate":
        compile_harness(TEST / "LabGateHarness.swift", tmp / "gate")
        for name in ["stock", "trim", "trim", "stock"]:
            print(name, flush=True)
            run(tmp / "gate", tmp / f"{name}.metallib", "timing")
    elif mode == "order":
        diagnostic(tmp)
        for name in ["stock", "trim"]:
            print(name, flush=True)
            run(tmp / "cross", tmp / f"{name}.metallib", "timing")
    elif mode == "pixels":
        source = tmp / "Dump.swift"
        text = (HERE / "PixelDumpHarness.swift").read_text()
        text = text.replace("let side = 2048", "let side = Int(CommandLine.arguments[4])!")
        text = text.replace("contourExtent: 0.0784", "contourExtent: Float(CommandLine.arguments[5])!")
        source.write_text(text)
        compile_harness(source, tmp / "dump")
        for side, extent in [(2048, "0.0784"), (777, "0.08"), (513, "0.00001"), (321, "0.012")]:
            hashes = []
            for name in ["stock", "trim"]:
                folder = tmp / f"{name}-{side}"
                folder.mkdir()
                run(tmp / "dump", tmp / f"{name}.metallib", "dump", folder, str(side), extent)
                files = list(folder.glob("*.raw"))
                assert len(files) == 16 and all(f.stat().st_size == side * side * 4 for f in files)
                hashes.append({f.name: hashlib.sha256(f.read_bytes()).digest() for f in files})
            print(side, extent, "differing frames:", [f for f in hashes[0] if hashes[0][f] != hashes[1].get(f)])
            assert hashes[0] == hashes[1]
    else:
        raise SystemExit("choose gate, order or pixels")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        main(Path(folder), sys.argv[1])
