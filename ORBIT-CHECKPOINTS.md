# Resuming orbits after an iteration-limit increase

The local prototype builds on the interrupted-pan viewer at `d0d72ed`. The previous palette and pan optimizations are included. The comparison uses that commit's JavaScript and the pinned original sampler. Only the two still-viewer JavaScript modules and the sampler JS/Wasm pair differ in the checkpoint build.

## What the viewer retains

At an iteration limit below the maximum, sampling workers retain the current view's orbit states. An unfinished point keeps its completed iteration, complex position, and the earlier position used by the existing periodicity check. Escaped and proven-interior points keep terminal states. When the user raises the limit on the same grid, the worker can advance an unfinished orbit from its saved iteration or return a terminal value immediately.

Each rectangle stays with the worker that computed it. The page continues distributing unclaimed rectangles to available workers. The detail passes may select different points after a limit change, so the worker indexes the states by tile coordinates and returns answers in the requested order. Margin and flight jobs use ordinary sampling. A job that already has saved samples from an interrupted pan retains its existing sampling path.

The prototype uses the kernel's existing five-double representation, 40 bytes per slot. It divides a 64 MiB payload budget among the sampling workers. An indexed tile reserves slots for its full rectangle. Once a worker exhausts its share, it computes new rectangles normally. On a large canvas, early passes get most of the coverage. The budget is additional to the interrupted-pan cache, the palette samples, and worker runtime memory.

Navigation, a changed grid, and a lower limit invalidate the states. A same-limit replay starts fresh. At the maximum limit, the viewer can consume checkpoints from the preceding limit and releases them when the full image is ready. Starting at the default 65,536 iterations allocates no checkpoint blocks. A worker with the older pinned sampler falls back to ordinary sampling.

## How the comparison was measured

The browser tests ran in fresh headless Chrome processes, alternating which build ran first. Each measured pair used the same deep view, palette, 16 detail updates, 100% smoothing, and 500 ms fade. The initial limit was 2,048. After the view settled, the test changed the iteration control to 8,192.

Cold timing starts at the viewer's render-start mark. Limit-change timing starts at the input event. First preview ends at the 32-pixel preview mark. Final detail ends when the last detail target is ready for presentation. Settled time includes the last fade. These are browser wall-clock measurements. Separate runs measured memory and counted reused samples.

For a second comparison, both sides used the checkpoint implementation and the rebuilt sampler. One side released the states immediately before the limit increase and recorded fresh ones. This isolates the effect of keeping the previous pass's work within the same compiled build.

## Results

Median browser wall-clock times in milliseconds from three paired trials per canvas are shown below. Each cell gives the previous interrupted-pan prototype followed by the checkpoint prototype.

| Backing pixels | Cold final detail at 2,048 | First preview after increase | Final detail at 8,192 | Final fade complete at 8,192 |
| --- | ---: | ---: | ---: | ---: |
| 896 × 576 | 218.1 → 225.7 | 0.9 → 1.0 | 305.9 → 188.9 | 818.3 → 697.4 |
| 4112 × 2658 | 4,401.2 → 4,211.0 | 6.9 → 9.8 | 5,961.7 → 5,548.4 | 6,465.6 → 6,063.0 |

At 896 × 576, the prototype spent an additional 7.6 ms on the initial render and saved 117.0 ms on the increase. Across the three increases, final detail ranged from 304.2–313.9 ms for the previous build and 187.2–195.0 ms with checkpoints. The Retina ranges were 5,928.4–6,453.8 ms and 5,510.3–5,766.2 ms.

The cold render cannot reuse a previous limit. Differences in cold times include the changed scheduling and rebuilt sampler as well as the cost of recording. The 896 × 576 test used device scale factor 1. The Retina test used a 2056 × 1329 CSS viewport at scale factor 2.

With the same compiled sampler on both sides, retaining the states reduced median final-detail time from 324.3 to 199.8 ms at 896 × 576. At Retina resolution, the medians were 5,865.0 and 5,746.0 ms. Retaining the states was faster in two of three Retina pairs. In the third, it took 6,444.5 ms against 5,859.6 ms after discarding the states. The Retina benefit was less consistent in this control.

## Memory

Each entry gives the median in MiB from three fresh-process trials. These runs increased the limit from 2,048 to 8,192 and then to 65,536. The test sampled memory 400 ms after the last fade ended and collected garbage in the main page.

| Backing pixels | Limit | Checkpoint payload | Previous Chrome RSS | Prototype Chrome RSS |
| --- | ---: | ---: | ---: | ---: |
| 896 × 576 | 2,048 | 24.6 | 788.9 | 814.2 |
| 896 × 576 | 8,192 | 24.6 | 821.1 | 844.6 |
| 896 × 576 | 65,536 | 0 | 835.5 | 858.5 |
| 4112 × 2658 | 2,048 | 64.0 | 1,324.6 | 1,398.8 |
| 4112 × 2658 | 8,192 | 64.0 | 1,754.1 | 1,836.0 |
| 4112 × 2658 | 65,536 | 0 | 1,854.0 | 1,924.8 |

The seven workers' combined Wasm linear-memory capacity stayed at 112.9 MiB in both builds. Checkpoints occupied pages within those heaps. The page released the checkpoint blocks after the maximum-limit render. The process RSS difference persisted at the settled sample. RSS sums include shared pages and these snapshots do not establish peak or long-run process memory.

## Correctness

The home and deep views both passed the sequence 512 → 2,048 → 8,192 → 512 → 65,536. SHA-256 hashes matched for all 210 progressive targets and all ten settled images. A separate worker comparison checked Float32 escape values and RGBA bytes across 27 combinations of grid, job pattern, and limit. It included changing the selected indices between limits and integer centers at the precision boundary.

In the 896 × 576 deep view, increasing from 2,048 to 8,192 resumed 267,392 unfinished orbits and reused 249,441 terminal results. These counts include samples outside the visible edge used for interpolation. At Retina resolution the same increase resumed 870,690 unfinished orbits and reused 796,519 terminal results. Changing the limit during an unfinished render also produced the same final pixels. Pairing the new JavaScript with the original sampler exercised the fallback and returned matching final images with zero checkpoint allocation.

On the interrupted-pan workload at 2,048 iterations, 849 comparisons matched across 50%, 100%, and 200% smoothing. They included the navigation frame, intermediate stage targets, and five fade phases. A real mouse drag and palette round trip also produced matching pixels. At the default limit, both builds reused 10,569,149 samples in each of three Retina pan trials. In a separate Retina palette test at 512 iterations, changing the palette started zero new sampling jobs. The render generation and sampled-point count stayed the same.

## Reproduce

From the repository root, start with the pinned original runtime in `deprecated/mandelbrot-original/builds/web-still/`. Build with the installed x2c and Emscripten toolchains.

```sh
make prepare-checkpoints
python3 -m http.server 4437 --bind 127.0.0.1 --directory mandelbrot/builds/orbit-checkpoints
```

Open `/candidate/still-embed.html?iterations=2048` or `/baseline/still-embed.html?iterations=2048`. Use the rendering tweaks to raise the iteration limit to 8,192. The standard `web-still` target also builds the checkpoint kernel on this branch. The palette-only preparation command uses the older pinned sampler.

In a second terminal, use Node with Playwright on the module path and installed Chrome. The test driver writes per-trial measurements and image hashes under `mandelbrot/builds/orbit-checkpoints/`.

```sh
for suite in small retina memory-small memory-retina audit audit-home interrupt control-small control-retina; do
  node mandelbrot/tests/orbit-checkpoints.cjs "$suite" || break
done
TRIALS=1 node mandelbrot/tests/orbit-checkpoints.cjs fallback
TRIALS=1 node mandelbrot/tests/orbit-checkpoints.cjs coverage-retina
```

The interrupted-pan test driver can use the same server with `VIEWER_ORIGIN=http://127.0.0.1:4437`. Set `REUSE_OUTPUT` to an existing results directory before running it.
