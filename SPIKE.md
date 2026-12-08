# One x2c viewer, two hosts

The spike supports moving the viewer into x2c. Native and Wasm use the same camera, progressive renderer, palette application, display fade, and cache. The native app still opens an x2cui window. The browser still runs orbit calculations in parallel Web Workers. The transition checks below compare moving frames with fully sampled images at the same camera.

## What became simpler

Zoom out once. Some of the old image still covers the window. A coarse margin can supply color for the newly exposed border. Neither source establishes the exact escape value at a different sample coordinate. The shared raster displays those provisional colors immediately and schedules the missing samples. On a same-grid pan, it keeps the exact overlapping samples.

That decision is now in one place. The owner sends small batches of sample coordinates to workers. Each worker returns escape values and coarse orbit checkpoints. Only the owner updates the raster. A reply for an earlier camera generation cannot overwrite a newer view. The owner also retains up to three completed sample planes within a 64 MiB history budget. A palette change can therefore recolor a restored view without running the orbit calculation again.

macOS schedules batches with Grand Central Dispatch and uploads a texture through x2cui. The browser transfers batches to workers and paints an RGBA buffer to a canvas. Both hosts translate input into the same navigation operations. Window management, accessibility, clipboard, and download APIs still require platform code. The original browser controller remains on this branch for side-by-side comparison.

## What ran

The native test compared each settled escape value with an independent single pass through the orbit kernel. It covered interrupted pans, deep zoom, parallel workers, cached returns, late replies, and an outward projection. Headless Chrome matched the native RGBA fixtures for a filtered palette at 320×240 and the default palette at 321×241.

At 320×240, the spike requested 77,100 foreground samples on first opening a 16× view. An eight-pixel horizontal pan required 1,920 samples, exactly the exposed strip. A scale change required 77,100 samples. Returning to each of the two completed views required zero. These counts include the low-budget foreground preview and exclude background margin work.

A noninteger wheel zoom-out produced the same settled pixels as opening its URL fresh. The frozen browser at `ba2033a` and the checkpoint browser at `054abc5` each produced different pixels on those two paths. All three matched on the directly opened starting fixture.

The margin test let each viewer prepare its backdrop, then withheld new worker replies during an outward wheel step. Both browser renderers supplied color for all 15,900 pixels in the outer 15-pixel strip. The spike without the backdrop had supplied zero. The native test also checked that the projected border stayed provisional before settling against the numerical reference. This fixture measures coverage, not the fidelity of every preview color.

## Initial spike timing on this Mac

These are elapsed milliseconds on an Apple M4 Max. Each row compares the same workload within one host at the initial spike checkpoint, `fbbbaa4`.

| Workload | Checkpoint | Spike |
| --- | ---: | ---: |
| Native 320×240, first 16× view, exact sampling complete | 65 | 25 |
| Native 320×240, eight-pixel pan, exact sampling complete | 2.1 | 2.0 |
| Native 320×240, supplied 2.26-trillion× view, exact sampling complete | 2,938 | 325 |
| Chrome 768×512, first visible pass at 16×, fade disabled | 41 | 46 |
| Chrome 768×512, settled image at 16×, fade disabled | 131 | 78 |

The native rows are medians of three runs through the actual frame function using an offscreen x2cui surface and a nominal 60 Hz input loop. They exclude window creation and the tail of the display fade. The browser rows are medians of three page loads per implementation, measured from navigation. The browser checkpoint's first pass uses 32-pixel spacing. The spike starts at 16 pixels with a lower iteration budget. The settled images matched byte for byte.

Native scheduling made a material difference. Polling for results only once per display frame took about 450 ms on the 16× fixture. Giving the adapter a five-millisecond budget to collect and refill work between display refreshes removed most of that wait. Slow jobs can finish on later frames. Texture uploads, interpolation, and the display fade are additional UI work.

## Transition quality

The initial spike repeatedly magnified its last display using nearest-neighbor sampling. It also painted solid blocks as coarse worker batches arrived. A wheel gesture now projects a sampled grid directly at each new camera and interpolates between neighboring colors. A completed coarse pass can fill missing regions while finer samples already on screen retain their detail. Wheel events at the same pointer share an anchor, so equal forward and reverse steps restore the same grid.

During Home flights the workers prepare the wider view for each octave while the previous view is on screen. Both hosts use the same two-pixel sample spacing and full iteration limit. The camera uses measured preparation time to pace the flight and waits if an upcoming image is late. A user gesture can interrupt the flight and reuse its prepared detail. The browser and native hosts still use their existing worker pools.

In headless Chrome on this Mac, the starting camera was centred at (−0.5422583224920906, 0.5959923494262303) at 30,315×. Each captured 480×320 frame was compared with a fresh, fully sampled render at its own snapped camera and palette. The figures are mean absolute RGB channel differences on a 0–255 scale. Smaller values indicate closer agreement.

| Workload | Initial spike | Revised spike | Frozen browser at `ba2033a` |
| --- | ---: | ---: | ---: |
| Eight inward wheel steps with new worker replies held | 18.2 | 14.6 | 14.5 |
| Twelve inward wheel steps with workers running | 14.1 | 14.1 | 16.0 |
| Outward Home flight, mean over five moving frames | 54.9 | 10.6 | 11.7 |

The flight frames were captured as magnification crossed 12,000×, 3,000×, 700×, 150×, and 30×. Actual capture magnifications varied slightly with the animation frames. At 1536×1024, a separate run reached the vicinity of Home in 2.7 seconds on the initial spike, 10.0 seconds on the revision, and 14.7 seconds on the checkpoint browser. The 95th percentile interval between camera changes was 18 ms on the revision. The slowest interval was 360 ms. Those are observations from one flight.

## Remaining differences

The original browser scatters individual high-contrast pixels across 16 waves and refines its offscreen margin. The shared renderer prioritizes tiles and uses a coarse interpolated margin. The order of refinement and the fade during a reversal still differ. Long interactive sessions, memory pressure, and other browsers remain unverified.

## Run the comparison

From this worktree with the repository prerequisites installed, `make spike-web PORT=4427` opens the spike. `make run` opens the native app. The original browser remains available at `/still.html?page` on the spike server.

Run `make check-spike` for the cross-host pixel and worker tests. Set `BASELINE_URL` to a separately running frozen viewer to include its navigation result. Run `make check` for the original browser and footer suite. Run `python3 tests/native-frames.py` to repeat the offscreen timings against the committed checkout.
