# Automatic refinement after a pan

The viewer keeps an internal ceiling of 65,536 iterations. Dragging with one pointer first moves the available image. It then samples the newly exposed area on a 32-backing-pixel grid, with an initial budget of 2,048 iterations per sample. If more than half a worker strip remains unresolved, that strip can continue to 8,192. Unresolved preview samples are transparent, so existing projected color stays visible. It draws finer cached detail over the provisional image. Unresolved points can change color during refinement.

Releasing the pointer starts full refinement immediately. Holding the pointer still for 100 ms also starts refinement. Moving again cancels queued work for the old view. The full render uses the existing progressive detail passes, smoothing, fade and palette code. The provisional colors never seed the final detail grid. Where the coarse job coordinates match, workers can resume the last preview's orbits. The viewer releases those checkpoints after the first full-quality pass.

## Comparison

The baseline is the checkpoint viewer at `c99628c` with its default 65,536 ceiling. Both builds use the same Wasm sampler. The timing test uses fresh Chrome processes and alternates the order of the two builds. The view begins at center (−0.5522696483636875, 0.47275670058914804) and magnification 1,517,638×. The test drags right to offsets of 128, 160, 192 and 224 CSS pixels, waiting 40 ms after each move. The first move extends beyond the refined margin. Unless indicated, the initial image and its margin have finished rendering before the drag.

The projected-image and fresh-preview times start at the first movement event. A fresh preview ends when the viewer has drawn a target made with new samples for that view. A projected image uses samples already on hand. Time to final detail starts at the last movement event and includes the hold before pointer release. It ends when the final target is ready for the existing 500 ms fade. The timings measure canvas operations in Chrome, before physical display scanout.

## Measurements

Each cell gives the current viewer followed by the automatic preview. Times are median milliseconds from three paired trials. In the interrupted case, both initial renders stopped queuing work immediately after the four-pixel pass, before the first drag event.

| Backing pixels and initial state | Projected image | Fresh preview | Final detail from last move | Final fade complete from last move |
| --- | ---: | ---: | ---: | ---: |
| 896 × 576, settled | 0.5 → 0.6 | 213.3 → 1.7 | 179.3 → 174.5 | 690.5 → 684.0 |
| 896 × 576, interrupted | 0.4 → 0.5 | 195.7 → 1.4 | 401.8 → 395.5 | 916.4 → 906.7 |
| 4112 × 2658, settled | 0.4 → 0.4 | 267.7 → 2.9 | 1,128.2 → 1,117.3 | 1,641.1 → 1,622.9 |

The automatic viewer drew three fresh previews before the fourth movement event in each timing trial. The current viewer drew its first fresh preview after release. Final-detail times overlapped across trials in all three workloads.

Memory was measured separately in three more fresh-process pairs per size. These are median sums of Chrome process resident memory in MiB. The moving snapshot came after the last movement and before release. The settled snapshot came 400 ms after the final fade. Shared pages can count in multiple processes. These snapshots do not measure peak memory.

| Backing pixels | Before pan | During pan | Settled | Prototype checkpoint payload during pan |
| --- | ---: | ---: | ---: | ---: |
| 896 × 576 | 807.7 → 807.5 | 809.6 → 810.7 | 821.3 → 826.0 | 6,200 bytes |
| 4112 × 2658 | 1,411.9 → 1,355.0 | 1,412.6 → 1,358.0 | 1,594.1 → 1,523.2 | 55,600 bytes |

The Retina process totals already differed by 56.9 MiB before the pan. The measurements do not establish a process-wide memory saving. The checkpoint payload covers only the coarse samples in the exposed strip. The size depends on the viewport and the amount of previously sampled coverage.

## Preview quality and final pixels

A release and a 100 ms pause with the button held both triggered full refinement. The two builds produced the same settled RGBA hash in every paired comparison. Replaying from a blank canvas at the ceiling also matched after an interrupted render, a held-pointer pause, and a drag at 384,744,899,969× magnification. Both builds reused 24,505 full-quality samples when the initial render was interrupted immediately after the four-pixel pass.

The provisional preview also improved the newly exposed 224-pixel strip in two measured views. At 896 × 576, the mean absolute error per RGB channel against the settled strip fell from 45.36 with projection alone to 43.92 with the provisional pass. At the deeper magnification it fell from 29.44 to 27.09. Each channel ranges from 0 to 255. These measurements describe the two tested views. The initial implementation painted unresolved samples black and increased both errors.

## Reproduce

From the repository root, prepare and serve the two builds.

```sh
python3 tools/prepare-mandelbrot-pan.py
python3 -m http.server 4438 --bind 127.0.0.1 --directory mandelbrot/builds/adaptive-pan
```

Open `/candidate/still-embed.html` for automatic refinement or `/baseline/still-embed.html` for comparison. A normal launch hides the iteration control and ignores legacy iteration-limit links. The `test` query retains the manual control for the earlier checkpoint tests.

With Playwright on the Node module path and Chrome installed, run the measurements sequentially. Results go under `mandelbrot/builds/adaptive-pan/`.

```sh
for suite in small retina interrupted-small quality-hold quality-interrupt quality-deeper memory-small memory-retina; do
  node mandelbrot/tests/adaptive-pan.cjs "$suite" || break
done
```
