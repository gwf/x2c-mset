"""Replay 48 drag or scroll events in a dedicated Retina window at a specified revision."""
import argparse
import io
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tarfile
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("revision", nargs="?", default="HEAD")
parser.add_argument("--runs", type=int, default=3)
args = parser.parse_args()

# Keep measurement hooks out of the shipped viewer and use its normal frame loop.
setup = """
  int mode = atoi(getenv("MSET_CASE"));
  viewer.nav.seek(mode ? -.5190637251986551 : -1.6, mode ? .47663772949624233 : .8,
                  mode == 2 ? 5.11729180433479 : mode ? 40.93833443467833 : 32);
  bool started = false;
  Camera last = {0};
  double start = 0;
"""
measure = """
    double now = Time.monotonic().total_seconds();
    if (started && !viewer.raster.camera.same_view(last)) {
      last = viewer.raster.camera;
      printf("FRAME %.6f %.17g %.17g %.17g %d %d\\n", now - start, viewer.nav.real,
             viewer.nav.imaginary, viewer.nav.zoom, last.width, last.height);
    }
    if (!started && !viewer.raster.step && !viewer.raster.fading) {
      started = true;
      start = now;
      last = viewer.raster.camera;
      test_inputs(viewer.window, mode);
    }
    if (started && now - start > 2) break;
    cui_request_redraw(viewer.ui);
"""
ends = [(-1.6966552734375, .79998779296875, 32),
        (-.5192642249263757, .47632616884095325, 5.11729180433479),
        (-.5192642249263757, .47689867625542554, 40.93833443467833)]

with tempfile.TemporaryDirectory(prefix="mset-gesture-") as temp:
    tree = Path(temp)
    archive = subprocess.check_output(["git", "archive", args.revision], cwd=root)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(tree, filter="data")
    main = tree / "native/main.x"
    source = main.read_text()
    loop = "  while (app.frame()) {"
    draw = "    if (!_draw_frame(viewer)) return 1;"
    assert source.count(loop) == source.count(draw) == 1
    main.write_text(source.replace(loop, setup + loop).replace(draw, draw + measure))
    with (tree / "native/mac.h").open("a") as header:
        header.write("\nvoid test_inputs(void *window, int mode);\n")
    with (tree / "native/mac.m").open("a") as mac:
        mac.write("\n" + (root / "tests/native-gestures.m.in").read_text())
    subprocess.run(["make", "native"], cwd=tree, stdout=subprocess.DEVNULL, check=True)

    for run in range(args.runs):
        for mode, kind in enumerate(("pan", "out", "in")):
            output = subprocess.check_output([tree / "builds/mset"], cwd=tree, text=True, timeout=30,
                                             env={**os.environ, "MSET_CASE": str(mode)})
            frames = [list(map(float, line.split()[1:])) for line in output.splitlines() if line.startswith("FRAME ")]
            assert len(frames) >= 2 and all(row[-2:] == [1536, 1024] for row in frames)
            assert all(abs(a-b) < 1e-8 for a, b in zip(frames[-1][1:4], ends[mode]))
            gaps = sorted(1000*(b[0]-a[0]) for a, b in zip(frames, frames[1:]))
            print(json.dumps(dict(revision=args.revision, run=run+1, kind=kind, cameras=len(frames),
                                  medianMs=statistics.median(gaps), p95Ms=gaps[math.ceil(.95*len(gaps))-1])), flush=True)
