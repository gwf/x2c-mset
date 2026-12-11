"""Compare committed or working-tree native schedulers in paired offscreen runs."""
import argparse
import io
import json
import math
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tarfile
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("baseline")
parser.add_argument("candidate", nargs="?", default="WORKTREE")
parser.add_argument("--pairs", type=int, default=6)
parser.add_argument("--json", type=Path, help="save every measured frame")
args = parser.parse_args()
if args.pairs < 1:
    parser.error("--pairs must be positive")
cases = ["still-16x", "still-deep", "pan-reversal", "zoom-reversal"]


def build(tree, revision):
    tree.mkdir()
    if revision == "WORKTREE":
        files = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
        for file in filter(None, files):
            (tree / file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(root / file, tree / file)
    else:
        data = subprocess.check_output(["git", "archive", revision], cwd=root)
        with tarfile.open(fileobj=io.BytesIO(data)) as snapshot:
            snapshot.extractall(tree, filter="data")
    main = tree / "native/main.x"
    app = main.read_text().replace('with App, AppMenu, Ui;', 'with App, Offscreen, Ui;')
    app = app.replace('with App, Ui;', 'with App, Offscreen, Ui;')
    app = '#include <unistd.h>\n' + app
    fixture = (root / "tests/native-refinement.x.in").read_text()
    main.write_text(app[:app.index("int main(")] + fixture + app[app.index("static bool _draw_frame"):])
    subprocess.run(["make", "native"], cwd=tree, check=True, stdout=subprocess.DEVNULL)
    return tree / "builds/mset"


def measure(binary, case):
    env = {**os.environ, "MSET_CASE": str(case)}
    output = subprocess.check_output([binary], env=env, text=True, timeout=75)
    rows = [line.split() for line in output.splitlines()]
    frames = [float(row[2]) for row in rows if row[0] == "frame"]
    active = [int(row[3]) for row in rows if row[0] == "frame"]
    done, elapsed, resume, peak, interrupt, last, pixels = rows[-1]
    assert done == "done" and len(frames) == (48 if case >= 2 else 0)
    return dict(elapsed=float(elapsed), resume=float(resume), peak=int(peak),
                at_interrupt=int(interrupt), last_active=int(last), pixels=pixels,
                frames=frames, active=active)


results = []
with tempfile.TemporaryDirectory(prefix="mset-refinement-") as temp:
    binaries = {name: build(Path(temp) / name, rev) for name, rev in
                [("baseline", args.baseline), ("candidate", args.candidate)]}
    for pair in range(args.pairs):
        for case, name in enumerate(cases):
            hashes = set()
            for build_name in (list(binaries) if (pair+case)%2 == 0 else list(reversed(binaries))):
                run = measure(binaries[build_name], case)
                hashes.add(run["pixels"])
                results.append(dict(pair=pair+1, case=name, build=build_name, **run))
            if len(hashes) != 1:
                raise ValueError(f"Different settled pixels in pair {pair+1}, {name}")
        print(f"Finished pair {pair+1}", flush=True)
if args.json:
    args.json.write_text(json.dumps(results))
for name in cases:
    for build_name in binaries:
        group = [r for r in results if r["case"] == name and r["build"] == build_name]
        frames = sorted(t for r in group for t in r["frames"])
        if frames:
            print(name, build_name, "draw p95 / median run max / absolute max (ms)",
                  *(round(x,2) for x in (frames[math.ceil(len(frames)*.95)-1],
                    statistics.median(max(r["frames"]) for r in group), max(frames))))
        else:
            print(name, build_name, "median refinement (ms)",
                  round(statistics.median(r["elapsed"] for r in group),2))
