# Palette-only recoloring

The original b7df347 viewer retains its numerical kernel, sampling order, navigation, spatial smoothing, and fade calculations. Workers now return their existing Float32 escape samples alongside the original Wasm-generated RGBA bytes. Palette changes use those saved samples. They do not clear the navigation cache, cancel workers, or start another render generation.

## Preserve the original appearance

The original viewer sometimes downsamples an existing color image when reusing zoom-out detail. Recoloring an average escape value would give a different result. `web/palette-images.js` therefore records palette-independent inputs to the original Canvas operations. Recoloring applies the palette first, then repeats the same interpolation, clipping, alpha, and composition operations.

Canvas operations still execute immediately through their original native contexts. The wrapper records inputs; it does not replace the original navigation or painting algorithms. Recipes refer to immutable image versions so later drawing cannot change an earlier fade snapshot. Current cached images are updated when their recipes are resolved, avoiding another rebuild during subsequent navigation. Other images update before their next use.

Raw sample copies during panning are combined into a scalar seed for the destination buffer. This removes references to preceding full-view buffers. A weak cache avoids keeping an additional reconstructed scalar grid alive solely for future copies. Dependencies for averaged color images remain because their inputs are necessary to reproduce the original result.

The recoloring calculation currently runs in JavaScript on the CPU. It is not a GPU shader update. The calculation matches the original Wasm colorizer, including Float32 rounding of the phase and escape input. Saturation and brightness retain their original CSS path.

## Verification

The runnable comparisons and receipts are under `builds/palette-recoloring-20261205/`. The unchanged comparison runtime is copied from the pinned original build after SHA-256 verification. Run:

```sh
python3 tools/prepare-mandelbrot-palette.py
python3 -m http.server 4415 --bind 127.0.0.1 --directory mandelbrot/builds/palette-recoloring-20261205
# In another terminal, from the repository root:
python3 tools/check-mandelbrot-palette.py
python3 tools/check-mandelbrot-palette.py --case mandelbrot/tests/palette-quality-case.js --label quality-final
python3 tools/check-mandelbrot-palette.py --case mandelbrot/tests/palette-active-case.js --label active
python3 tools/check-mandelbrot-palette.py --case mandelbrot/tests/palette-motion-case.js --label motion-final
python3 tools/profile-mandelbrot-palette.py --trials 3
```

The browser tools use the installed Playwright CLI wrapper in `~/.codex/skills/playwright/`. Each check owns an isolated headless Chrome context. Tests and profile data stay under this application's `builds/` directory.

Checks completed on December 5, 2026:

- Cold final pixels match the unchanged b7df347 viewer exactly.
- Same-palette replay changes zero pixels during active fades, zoom-out reuse, and panning, at preview blur settings of 50%, 100%, and 200%.
- Phase changes followed by restoration reproduce the previous image exactly, including reused color averages.
- 72 palette configurations, totaling 294,912 escape samples, match the original Wasm colorizer byte for byte. Configurations vary seed, stop count, contrast, and phase.
- Palette changes after settling send zero new sampling requests and preserve the render generation and sampled-point count.
- A palette change during a 65,536-iteration render preserves its generation while existing jobs continue. Old-palette replies are recolored before use; final same-palette replay changes zero pixels.
- Thirty successive pans, five zoom-in/out reversals, resize, and Home navigation complete without page errors. Same-palette replay changes zero pixels at every checkpoint. Motion recordings and contact-sheet inspection supplement the frame comparisons.
- All original source files outside the two JavaScript integration files and Makefile remain unchanged. All pinned Wasm binaries and unrelated runtime assets remain unchanged.

## Measurements and limits

Full-screen profiling uses a 2056 by 1329 CSS viewport at device scale 2: 4112 by 2658 backing pixels. Both viewers use 512 iterations at the same view. Three fresh-browser trials alternate original/candidate order. The palette action is the original footer's ArrowRight control, changing phase from 0 to 355 degrees.

Palette latency runs from the input event through completion and a Canvas readback. Pan and zoom recovery include the same input automation and wait for the final visible pass and outstanding worker jobs. A 250 ms settling delay is outside these latency measurements. Cold-load measurements include that delay. These are browser wall-clock measurements, not GPU timings or whole-process memory measurements.

Three-trial median milliseconds, with the observed range in parentheses:

| Workload | Original b7df347 | Palette-only viewer |
| --- | ---: | ---: |
| Cold load through final pass | 1676.0 (1675.0–1710.0) | 1742.0 (1709.0–1752.0) |
| Palette change | 1415.2 (1397.5–1432.1) | 206.1 (204.8–209.0) |
| 32 CSS-pixel pan recovery | 877.7 (859.3–992.1) | 917.4 (917.1–950.5) |
| Approximately 3x zoom-in recovery | 1386.6 (1383.3–1403.6) | 1418.1 (1405.7–1428.1) |

The palette-only viewer sends zero sampling requests for the palette action; the original sends 45,883. All six final recolored image hashes match. Pan recovery has a 39.7 ms median overhead, with overlapping trial ranges. Zoom recovery is consistently slower in these trials, with a 31.5 ms median overhead. These trials do not establish zero navigation cost.

After cold load and forced garbage collection, Chrome reports 9.0 MB of used JavaScript heap and 60.9 MB of backing storage for the original. The candidate uses 18.6 MB and 108.4 MB respectively. These are main-page CDP counters, not total browser, worker, or GPU memory. The candidate retains 44.3 MB of scalar samples at this resolution.

The 766 by 510 navigation stress test checks raw-copy compaction separately. Receipts include memory checkpoints after every five pans, zoom reversals, resize, and Home. The first prototype retained successive full-view histories. The final raw-copy policy releases those histories instead of retaining the entire pan trajectory.

The retained scalar inputs and color recipes consume additional memory. The navigation stress test measures a plateau for its repeated pans and zoom reversals; it does not establish a universal memory ceiling for arbitrary resampling histories. Exact recoloring of inherited color averages can retain older inputs. There is no claim of constant memory or of GPU-speed palette interaction at full Retina resolution.

Native rendering and the older `web/index.html` viewer are unchanged. This change applies to `still.html` and its embedded launch page.
