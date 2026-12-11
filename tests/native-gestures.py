"""Replay native gestures offscreen, or measure AppKit presentation in a visible window."""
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
parser.add_argument("--edges", action="store_true", help="hold new worker batches and check every exterior border")
parser.add_argument("--window", action="store_true", help="open and activate a visible AppKit benchmark window")
parser.add_argument("--interrupt", action="store_true", help="reverse after a partial pass at the turn camera")
args = parser.parse_args()
if args.interrupt and args.window:
    parser.error("--interrupt uses the offscreen input hook")

# Keep measurement hooks out of the shipped viewer and use its normal frame loop.
setup = """
  int mode = atoi(getenv("MSET_CASE"));
  bool exterior = mode == 0 || getenv("MSET_EDGES");
  viewer.nav.seek(exterior ? -1.6 : -.5190637251986551, exterior ? .8 : .47663772949624233,
                  exterior ? 32 : mode == 2 || mode == 4 ? 5.11729180433479 : 40.93833443467833);
  bool started = false;
  Camera last = {0};
  double start = 0, finished = 0;
"""
measure = """
    double now = Time.monotonic().total_seconds();
    if (started && !viewer.raster.camera.same_view(last)) {
      last = viewer.raster.camera;
      if (getenv("MSET_EDGES")) {
        for (int y=0; y<last.height; y++) for (int x=0; x<last.width; x++) {
          if (x >= 4 && y >= 4 && x < last.width-4 && y < last.height-4) continue;
          cui_color p = viewer.raster.display[y*last.width + x];
          if (!(p.r || p.g || p.b)) return 4;
        }
      }
      printf("FRAME %.6f %.17g %.17g %.17g %d %d\\n", now - start, viewer.nav.real,
             viewer.nav.imaginary, viewer.nav.zoom, last.width, last.height);
    }
    if (!started && !viewer.raster.step && !viewer.raster.fading) {
      started = true;
      start = now;
      last = viewer.raster.camera;
      printf("ORIGIN %.17g %.17g %.17g\\n", viewer.nav.real, viewer.nav.imaginary, viewer.nav.zoom);
      if (getenv("MSET_EDGES") && !getenv("MSET_INTERRUPT")) setenv("MSET_HOLD", "1", 1);
      START_INPUT
    }
    if (!finished && INPUT_FINISHED) finished = now;
    if (finished && now - finished > .4) break;
    cui_request_redraw(viewer.ui);
"""
# The same logical window can use a 1x or 2x pixel grid. Zoom snaps
# the camera differently on each grid, so keep exact endpoints for both.
ends = {
    (768, 512): [(-1.6966552734375, .79998779296875, 32),
                 (-.5186917175119035, .47632616884095325, 5.11729180433479),
                 (-.5186917175119035, .47632616884095325, 40.93833443467833)],
    (1536, 1024): [(-1.6966552734375, .79998779296875, 32),
                   (-.5192642249263757, .47632616884095325, 5.11729180433479),
                   (-.5192642249263757, .47689867625542554, 40.93833443467833)],
}

with tempfile.TemporaryDirectory(prefix="mset-gesture-") as temp:
    tree = Path(temp)
    archive = subprocess.check_output(["git", "archive", args.revision], cwd=root)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(tree, filter="data")
    main = tree / "native/main.x"
    source = main.read_text()
    loop = "  while (menu ? menu.frame() : app.frame()) {"
    if loop not in source:
        loop = "  while (app.frame()) {"
    draw = "    if (!_draw_frame(viewer)) return 1;"
    assert source.count(loop) == source.count(draw) == 1
    if args.edges:
        if ".raster.shown()" in source:
            measure = measure.replace("viewer.raster.display[", "viewer.raster.shown()[")
        assert source.count("  e.workers.frame(") == 1
        source = source.replace("  e.workers.frame(", '  if (!getenv("MSET_HOLD")) e.workers.frame(')
    if args.window:
        timing = measure.replace("START_INPUT", "test_inputs(viewer.window, mode);")
        timing = timing.replace("INPUT_FINISHED", "test_inputs_finished()")
        source = source.replace(loop, setup + loop).replace(draw, draw + timing)
        header_path = tree / ("native/host.h" if (tree / "native/host.h").exists() else "native/mac.h")
        with header_path.open("a") as header:
            header.write("\nvoid test_inputs(void *window, int mode);\nint test_inputs_finished(void);\n")
        with (tree / "native/mac.m").open("a") as mac:
            mac.write("\n" + (root / "tests/native-gestures.m.in").read_text())
    else:
        source = source.replace('import "x2cui" with App, AppMenu, Ui;', 'import "x2cui" with App, Offscreen, Ui;')
        source = source.replace('import "x2cui" with App, Ui;', 'import "x2cui" with App, Offscreen, Ui;')
        source = '#include <unistd.h>\n' + source
        fixture = (root / "tests/native-gestures-offscreen.x.in").read_text()
        timing = measure.replace("START_INPUT", "").replace("INPUT_FINISHED", "sent == 48")
        start = source.index("int main(")
        end = source.index("static bool _draw_frame(Explorer", start)
        source = source[:start] + fixture.replace("TEST_SETUP", setup).replace("TEST_MEASURE", timing) + source[end:]
    main.write_text(source)
    subprocess.run(["make", "native"], cwd=tree, stdout=subprocess.DEVNULL, check=True)

    for run in range(args.runs):
        for mode, kind in enumerate(("pan", "out", "in", "out-in", "in-out")):
            if (args.interrupt and mode < 3) or (args.edges and kind == "in"):
                continue
            env = {**os.environ, "MSET_CASE": str(mode)}
            if args.edges:
                env["MSET_EDGES"] = "1"
            if args.interrupt:
                env["MSET_INTERRUPT"] = "1"
            output = subprocess.check_output([tree / "builds/mset"], cwd=tree, text=True, timeout=30, env=env)
            if args.interrupt:
                assert any(line.startswith("TURN ") for line in output.splitlines()), "no interrupted pass"
            frames = [list(map(float, line.split()[1:])) for line in output.splitlines() if line.startswith("FRAME ")]
            assert len(frames) >= 2, (kind, output)
            size = tuple(frames[0][-2:])
            assert size in ends and (args.window or size == (1536, 1024)), (kind, size)
            assert all(tuple(row[-2:]) == size for row in frames), (kind, output)
            origin = next(list(map(float, line.split()[1:])) for line in output.splitlines()
                          if line.startswith("ORIGIN "))
            if mode >= 3:
                zooms = [f[3] for f in frames]
                excursion = origin[2] / min(zooms) if mode == 3 else max(zooms) / origin[2]
                assert excursion > 2.5, "gesture did not reach the turn"
                end = origin
            elif args.edges and mode == 1:
                end = (-1.599609375, .7998046875, 4)
            else:
                end = ends[size][mode]
            assert all(abs(a-b) < 1e-8 for a, b in zip(frames[-1][1:4], end)), (frames[-1], end)
            gaps = sorted(1000*(b[0]-a[0]) for a, b in zip(frames, frames[1:]))
            print(json.dumps(dict(revision=args.revision, run=run+1, kind=kind, edges=args.edges, interrupted=args.interrupt, cameras=len(frames),
                                  host="AppKit" if args.window else "offscreen",
                                  rasterWidth=int(size[0]), rasterHeight=int(size[1]),
                                  medianMs=statistics.median(gaps), p95Ms=gaps[math.ceil(.95*len(gaps))-1])), flush=True)
