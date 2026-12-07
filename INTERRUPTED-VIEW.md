# Reusing samples from one interrupted view

The prototype retains exact escape samples that workers have returned for the current view. When navigation interrupts the render, workers can reuse those samples on the next overlapping grid at the same scale, center offsets, and iteration limit. Each job returns the same ordered scalar and RGBA buffers to the progressive renderer. The prototype changes two browser modules, `web/still.js` and `web/still-worker.js`.

The comparison baseline is local `main` at `ae5bca3`, including palette-only recoloring. Both viewers use the pinned sampler Wasm. The baseline copy passed SHA-256 verification against that revision and the original runtime manifest. The still-viewer assets matched port 4414 during the comparison. The live copies of `mandelbrot.js` and `mandelbrot.wasm` differed from the pin. Those files belong to the separate legacy viewer.

For a late 32 CSS-pixel pan at 4112 × 2658 and the default 65,536-iteration limit, the prototype reused 10,569,149 samples. Median final detail moved from 7.47 s to 1.58 s. The first preview took 6.9 ms in the baseline and 2.9 ms in the prototype. Earlier interruptions yielded smaller savings.

## Implementation

Each grid point uses a Float32 escape value and a one-byte generation tag. The padded grid can occupy up to 64 MiB. The viewer falls back to ordinary sampling above that limit or when half-pixel grid offsets could lose precision. This limit covers the two grid arrays. Workers also use temporary buffers for their current jobs.

The arrays cover one view. A pan changes which array slot corresponds to the top-left pixel. Overlapping world positions keep their slots. A read must fall inside the interrupted view and carry that view's tag. As workers finish new jobs, they replace slots with the current generation's results. Tag rollover clears the tags. The viewer drops the grid when it publishes the complete image.

Only accepted worker replies enter the grid. Interpolated preview pixels, averaged zoom-out colors, and late replies from abandoned generations cannot enter it. Workers calculate missing points with the existing Wasm sampling routines and color every result with the current palette. The renderer receives each complete job in its original pixel order.

The first prototype, commit `2a94406`, assembled the grid on the main thread when navigation began. The revised prototype fills the grid as workers return samples. This removes the full-grid copy from the pan handler. In three 2,048-iteration Retina trials, the first version moved first preview from 4.4 to 65.6 ms and final detail from 3,918.5 to 1,760.3 ms. Each comparison used its own alternated baseline trials.

## Comparison method

Headless Chrome used a fresh process for each trial. Each pair used the same camera, controls, and interruption stage. Trial order alternated. The camera was centered at −0.5522696483636875, 0.47275670058914804 with magnification 1,517,637.66. The benchmark moved the camera 32 CSS pixels horizontally through the viewer's navigation function.

First preview measures time from navigation input to drawing the new 32-pixel preview or starting its fade. Final detail measures time through drawing the sixteenth detail target or starting its fade. Settled time includes completion of the last 500 ms fade. These are browser wall-clock milestones. The measurements exclude monitor scanout.

Memory trials ran separately. Chrome collected garbage before each sample. Main-page JavaScript heap and backing storage come from `Runtime.getHeapUsage`. The raw receipts also include summed process RSS for the private Chrome instance. RSS can count shared pages more than once. Four stage snapshots do not establish a process-wide peak.

## Timing results

Times are medians in milliseconds. Each cell gives baseline → prototype. Small-canvas results use five paired trials. Retina results use three paired trials.

| Canvas pixels | Iteration limit | Pan started after | Reused samples | First preview (ms) | Final detail (ms) | Last fade complete (ms) |
| --- | ---: | --- | ---: | ---: | ---: | ---: |
| 896 × 576 | 65,536 | 4-pixel preview | 31,465 | 10.0 → 10.6 | 348.7 → 340.4 | 876.4 → 845.4 |
| 896 × 576 | 65,536 | 2-pixel preview | 125,137 | 26.8 → 26.4 | 368.5 → 314.4 | 892.5 → 825.8 |
| 896 × 576 | 65,536 | detail update 15 of 16 | 490,474 | 26.2 → 27.7 | 365.0 → 122.7 | 891.0 → 628.4 |
| 4112 × 2658 | 2,048 | detail update 15 of 16 | 10,272,863 | 4.5 → 5.2 | 3,899.8 → 1,617.0 | 4,405.2 → 2,122.3 |
| 4112 × 2658 | 2,048 | settled image | 0 | 78.3 → 79.2 | 613.9 → 628.7 | 1,142.3 → 1,145.0 |
| 4112 × 2658 | 65,536 | detail update 15 of 16 | 10,569,149 | 6.9 → 2.9 | 7,470.7 → 1,582.3 | 7,985.2 → 2,106.1 |

The 896 × 576 canvas used device scale factor 1. The 4112 × 2658 canvas used a 2056 × 1329 CSS viewport at scale factor 2. The settled-image control waited for the margin worker to finish before panning.

## Memory results

Each entry gives the baseline and prototype medians in MiB across three trials. The Retina memory workload used 2,048 iterations. The smaller canvas used 65,536 iterations. Measurements were taken during the last-interruption workload. The settled sample followed the last fade by 400 ms.

| Canvas pixels | Sample time | Main JS heap | Main backing storage | Summed Chrome RSS | Prototype sample grid |
| --- | --- | ---: | ---: | ---: | ---: |
| 896 × 576 | Before pan | 2.8 → 2.8 | 4.8 → 7.3 | 776.2 → 778.2 | 2.5 |
| 896 × 576 | First new preview | 2.8 → 2.8 | 6.8 → 9.2 | 776.8 → 778.8 | 2.5 |
| 896 × 576 | Before final detail | 3.7 → 3.7 | 9.4 → 11.9 | 792.4 → 801.7 | 2.5 |
| 896 × 576 | Settled | 3.9 → 3.8 | 9.7 → 9.7 | 795.7 → 802.8 | 0.0 |
| 4112 × 2658 | Before pan | 17.0 → 17.1 | 98.0 → 151.0 | 1,239.2 → 1,298.8 | 52.9 |
| 4112 × 2658 | First new preview | 17.0 → 17.1 | 140.4 → 193.4 | 1,242.1 → 1,304.4 | 52.9 |
| 4112 × 2658 | Before final detail | 32.0 → 32.1 | 195.8 → 248.8 | 1,552.0 → 1,719.4 | 52.9 |
| 4112 × 2658 | Settled | 32.5 → 32.6 | 201.1 → 201.1 | 1,579.6 → 1,698.6 | 0.0 |

The cache occupied 2.5 MiB on the smaller canvas and 52.9 MiB on the Retina canvas. Both builds returned to the same main-page backing-storage level after settling. Chrome process RSS remained higher in the prototype. The measurements do not establish the cause or its long-run behavior.

## Cost before navigation

At 4112 × 2658 and 65,536 iterations, the cold render reached detail update 15 in 6.80 s for the baseline and 7.52 s for the prototype. The observed ranges were 6.78–6.89 s and 7.47–7.64 s. Both viewers reached the same stage before the interruption timer started.

In the 2,048-iteration settled-image control, cold final detail took 3.84 s for the baseline and 4.79 s for the prototype. The respective ranges were 3.81–4.80 s and 4.77–4.80 s. The pan after settling reused zero samples from an interrupted view.

## Pixel comparison

The visual check used a diagonal pan of 31 by −9 pixels at 896 × 576. Both builds rendered 21 destination stages with 50%, 100%, and 200% preview smoothing. The test gave successive publications the same fade times to compare identical blend histories. Worker dispatch and sampling still used the real clock.

For each smoothing setting, the test compared 283 SHA-256 hashes of full RGBA images. These cover the source and destination stages, the navigation frame, and fades at 0%, 25%, 50%, 87.5%, and 100% of their duration. All 849 pairs matched. All three settings produced distinct coarse previews. A separate real-clock mouse drag produced the same settled pixels in both builds. A footer palette change and its reversal also matched.

At 0% smoothing, the test also compared 83 images with fades disabled and 283 images with 1,000 ms fades. All 1,215 matched-stage comparisons passed. A real mouse drag in the uninstrumented embedded viewer also produced identical settled pixels. The prototype reused 117,385 samples in that run.

Earlier presentation changes which refinement stage a person sees at a given wall-clock instant. The matched-stage checks verify the smoothing and fade pixels at the same phase. The timing trials verify final pixels independently with the unmodified fade clock.

## Reproduce the comparison

From the repository root, use the pinned original runtime in `deprecated/mandelbrot-original/builds/web-still/`. Prepare the two comparison directories in this worktree.

```sh
python3 tools/prepare-mandelbrot-palette.py
compare_dir=mandelbrot/builds/interrupted-view/incremental
mkdir -p "$compare_dir/baseline" "$compare_dir/candidate"
cp mandelbrot/tests/compare-deep.html "$compare_dir/"
cp mandelbrot/builds/palette-recoloring-20261205/candidate/* "$compare_dir/candidate/"
cp "$compare_dir/candidate/"* "$compare_dir/baseline/"
for module in still.js still-worker.js palette-images.js; do
  git show "d0d72ed:mandelbrot/web/$module" > "$compare_dir/candidate/$module"
  git show "ae5bca3:mandelbrot/web/$module" > "$compare_dir/baseline/$module"
done
python3 -m http.server 4426 --bind 127.0.0.1 --directory mandelbrot/builds/interrupted-view
```

In a second terminal, use Node with the installed Playwright package on its module path and the installed Chrome channel.

```sh
export VIEWER_ORIGIN=http://127.0.0.1:4426/incremental
export REUSE_OUTPUT="$PWD/mandelbrot/builds/interrupted-view/incremental"
node mandelbrot/tests/interrupted-view.cjs time
TRIALS=3 node mandelbrot/tests/interrupted-view.cjs time retina
node mandelbrot/tests/interrupted-view.cjs memory
node mandelbrot/tests/interrupted-view.cjs memory retina
node mandelbrot/tests/interrupted-view.cjs quality
node mandelbrot/tests/interrupted-view.cjs gesture
STAGES=settled TRIALS=3 node mandelbrot/tests/interrupted-view.cjs time retina
mkdir -p "$REUSE_OUTPUT/full-default"
REUSE_OUTPUT="$REUSE_OUTPUT/full-default" ITERATIONS=65536 TRIALS=3 node mandelbrot/tests/interrupted-view.cjs time retina
```

To repeat the zero-smoothing checks, run the quality command with `QUALITY_BLURS=0` and `VIEWER_FADE=0` or `VIEWER_FADE=1000`. Set `REUSE_OUTPUT` to separate existing directories for the two runs.

Per-trial timings, heap counters, and pixel hashes are in `mandelbrot/builds/interrupted-view/incremental/`. The interactive prototype is available at `/incremental/candidate/still-embed.html` on the comparison server.

Open `/incremental/compare-deep.html` for the side-by-side comparison. The right pane loads the historical palette baseline from the comparison server.
