# One x2c viewer, two hosts

The spike demonstrates a shared x2c renderer. The frozen browser at `ba2033a` remains the reference for interaction quality. Native and Wasm use the same camera, progressive renderer, palette application, display fade, and cache. The native app still opens an x2cui window. The browser still runs orbit calculations in parallel Web Workers. The transition checks below compare moving frames with fully sampled images at the same camera.

## What became simpler

Zoom out once. Some of the old image still covers the window. A coarse margin can supply color for the newly exposed border. Neither source establishes the exact escape value at a different sample coordinate. The shared raster displays those provisional colors immediately and schedules the missing samples. On a same-grid pan, it keeps the exact overlapping samples.

That decision is now in one place. The owner sends small batches of sample coordinates to workers. Each worker returns escape values and coarse orbit checkpoints. Only the owner updates the raster. A reply for an earlier camera generation cannot overwrite a newer view. The owner also retains up to three completed sample planes within a 64 MiB history budget. A palette change can therefore recolor a restored view without running the orbit calculation again.

macOS schedules batches with Grand Central Dispatch and uploads a texture through x2cui. The browser transfers batches to workers and paints an RGBA buffer to a canvas. Both hosts translate input into the same navigation operations. Window management, accessibility, clipboard, and download APIs still require platform code. The original browser controller is preserved in the frozen baseline.

## What ran

The native test compared each settled escape value with an independent single pass through the orbit kernel. It covered interrupted pans, deep zoom, parallel workers, cached returns, late replies, and an outward projection. Headless Chrome matched the native RGBA fixtures for a filtered palette at 320×240 and the default palette at 321×241.

At 320×240, the spike requested 77,100 foreground samples on first opening a 16× view. An eight-pixel horizontal pan required 1,920 samples, exactly the exposed strip. A scale change required 77,100 samples. Returning to each of the two completed views required zero. These counts include the low-budget foreground preview and exclude the samples used for the surrounding area.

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

The Home button and automatic flights were removed after these measurements. The flight results below describe earlier revisions.

In headless Chrome on this Mac, the starting camera was centred at (−0.5422583224920906, 0.5959923494262303) at 30,315×. Each captured 480×320 frame was compared with a fresh, fully sampled render at its own snapped camera and palette. The figures are mean absolute RGB channel differences on a 0–255 scale. Smaller values indicate closer agreement.

| Workload | Initial spike | Revised spike | Frozen browser at `ba2033a` |
| --- | ---: | ---: | ---: |
| Eight inward wheel steps with new worker replies held | 18.2 | 14.6 | 14.5 |
| Twelve inward wheel steps with workers running | 14.1 | 14.1 | 16.0 |
| Outward Home flight, mean over five moving frames | 54.9 | 10.6 | 11.7 |

The flight frames were captured as magnification crossed 12,000×, 3,000×, 700×, 150×, and 30×. Actual capture magnifications varied slightly with the animation frames. At 1536×1024, a separate run reached the vicinity of Home in 2.7 seconds on the initial spike, 10.0 seconds on the revision, and 14.7 seconds on the checkpoint browser. The 95th percentile interval between camera changes was 18 ms on the revision. The slowest interval was 360 ms. Those are observations from one flight.

## Pan and zoom at `f640933`

At `55d4cac`, the shared renderer started sampling the surrounding area only after the current view settled. A long gesture could outrun the available samples. Native collected worker results for up to five milliseconds before painting and paused detail requests during input. The browser could paint immediately and continued requesting detail. Both displayed individual worker samples before the neighboring samples arrived.

The revision prepares a reusable grid of up to 2,048 surrounding samples before showing an exposed area. Both hosts now accept detail work during gestures and publish a refinement after its sampling pass completes. An integer pan preserves the visible fade across the overlap. When zooming out, the renderer averages the source cells covered by each destination pixel.

A 24-frame pan at 32× moved from (−1.6, 0.8) to (−1.15, 0.8). Another 24-frame gesture zoomed from 32× to 4× at the starting center. We held browser worker replies after the starting view settled. In the upper 640×320 pixels of the 640×400 canvas, the old spike reached 204,800 black pixels during the pan and 188,800 during the zoom. The revision reached zero on both paths. With workers running freely, both spikes kept that exterior region colored on this machine.

For the boundary test, the camera stayed at (−0.5190637251986551, 0.47663772949624233) while magnification decreased from 40.94× to 5.12× in 24 steps. The native offscreen window used the production frame loop. Chrome used its canvas and workers. We compared the upper 640×320 pixels to a settled image at each camera, using the demo palette. Each host ran with its own worker timing.

| Boundary zoom-out | Prior spike | Revision |
| --- | ---: | ---: |
| Native mean absolute RGB channel error, 0–255 | 12.32 | 5.38 |
| Browser mean absolute RGB channel error, 0–255 | 10.12 | 5.27 |
| Mean absolute RGB channel difference between hosts, 0–255 | 5.53 | 1.94 |
| Native isolated high-contrast pixels absent in the reference, mean per frame | 352 | 129 |

An isolated pixel differed from each of its four neighbors by at least 50 in at least one RGB channel. This measure captures one visible source of sparkle. The frozen browser had a mean RGB error of 8.71 on the same camera path. These frame comparisons do not measure trackpad responsiveness or certify the appearance of the on-screen macOS window.

The higher quality has a cost. In two 1536×1024 Chrome runs on the same boundary path, median time inside the camera update rose from 12.7 and 13.9 ms to 32.2 and 31.2 ms. Those times exclude the subsequent canvas paint. The revision still needs work to sustain smooth full-resolution gestures.

The regression suite also compares the displayed RGBA buffers for a zoom and two pans with new worker replies held. Both targets produce identical bytes at all three cameras. Separate checks cover incomplete grid publication, a pan during a fade, minification of alternating stripes, and newly exposed exterior pixels.

## Full-resolution gestures at `55f3cd5`

The revised browser and macOS viewers recovered the frozen browser's typical 60 Hz cadence. The frozen browser still produced more even zoom intervals. Both spike hosts kept the exposed edges colored.

Chrome received 48 trusted drag or wheel events over 800 ms. A separate native test window received the corresponding AppKit events through its Cocoa responders. Each viewer drew 1536×1024 pixels in a 768×512 viewport. The drag moved 528 logical pixels at 32× in the exterior. The wheel gestures moved between 5.12× and 40.94× near (−0.51906, 0.47664). Each run started with a settled image, used the same palette, and verified the endpoint.

| Viewer | Pan p95 gap | Zoom out p95 gap | Zoom in p95 gap |
| --- | ---: | ---: | ---: |
| Frozen browser, `ba2033a` | 17.6 ms | 17.4 ms | 17.5 ms |
| Revised browser | 17.4 ms | 23.6 ms | 22.2 ms |
| Revised macOS window | 20.0 ms | 25.3 ms | 25.2 ms |

Each cell gives the median of three runs' 95th-percentile intervals between different camera views. Chrome sampled the camera drawn to the canvas once per animation frame. Native recorded completion of the frame function after the texture upload. The Mac's Retina display supports 120 Hz. The test supplied input at 60 Hz and used software timestamps.

The previous spike browser at `f640933` showed 26 distinct outward zoom positions in one timing run. Its p95 gap was 58.1 ms. The revision showed 45–47 positions in three runs, against 46 on the frozen browser. Native submitted all 48 positions in every revised run. The frozen and revised browsers showed their first outward zoom position after approximately 50 ms and 49 ms respectively. The median time to the last position was 817 ms and 822 ms.

On a pan, the shared renderer copies the overlap by row and restricts sampling, interpolation, and final coloring to the area still missing exact pixels. For zooms, it reuses horizontally filtered rows and caches successively halved versions of completed images within the history budget. The browser combines inputs within a display refresh. Native collects ready worker batches immediately during motion. Full-resolution refinement continues during gestures.

### Moving-image quality

Separate captures withheld all new worker replies after the initial exterior view settled. An eightfold zoom-out and the 528-point drag produced zero black pixels in the four-pixel perimeter of every observed moving frame, on both hosts.

For the boundary zoom, we compared a 384×384 center crop of each captured frame with settled pixels at the same camera. A candidate sparkle pixel differed from each of its four neighbors by 50 or more in at least one RGB channel and lacked that feature in the settled image. We counted it as a one-frame outlier only if it disappeared at the same world location in both neighboring frames, allowing one pixel of positional tolerance.

During outward zoom, one-frame outliers per frame fell from 30 to 22 on native and from 36 to 19 in Chrome, compared with `f640933`. Inward zoom still showed more sparkle than the frozen browser. Across 36 browser frame triples with matching camera positions, the frozen crop averaged zero one-frame outliers and the revised crop averaged 18. On the 15 matched inward native triples, the previous and revised spike both averaged 16. These measurements cover one part of the boundary and one palette.

The reduction in outward sparkle also cost some fidelity on this fixture. At 12 positions along the outward path, native mean absolute RGB error rose from 3.88 to 4.71 and browser error rose from 3.51 to 3.83 on a 0–255 scale. The frozen browser measured 2.66. Pixel capture and readback ran separately from the timing runs.

### Reproduce the gestures

Run `node tests/gesture-timing.cjs <frozen-still.html URL> <spike-shared.html URL>` for headless Chrome. Use `python3 tests/native-gestures.py HEAD --runs 1` for the native offscreen replay. Add `--edges` to either command to withhold new worker results and check the four-pixel perimeter on the exterior path.

The native replay creates a CUI software surface and sends drag and wheel input through the viewer's normal input hook. It exercises the native draw loop, worker pool and texture upload without opening a window. Its timing includes software rendering. For AppKit delivery and window timing, the harness has an explicit `--window` option. That mode activates windows on the login desktop where it runs.

## Inward sparkle and reversals at `228afe6`

Magnifying one completed image reproduced the inward sparkle. We replayed the 5.12× to 40.94× boundary zoom, counted one-frame outliers in the same 384×384 crop, and changed worker delivery and fading independently.

| Viewer | Normal | Worker results held | Fade disabled | Both |
| --- | ---: | ---: | ---: | ---: |
| Previous spike browser, 55f3cd5 | 23.1 | 22.0 | 23.1 | 23.9 |
| Previous spike native, 55f3cd5 | 26.5 | 26.5 | 26.5 | 26.5 |
| Frozen browser, ba2033a | 1.0 | 23.0 | — | — |

During magnification the shared renderer now averages the interpolated source across a small interval. The interval grows from zero at the original scale to one source pixel at 8/7 magnification. This softens isolated peaks between exact renders. Returning to an aligned image restores the original pixels. The horizontal and vertical filters run in x2c on both hosts.

Comparing three consecutive frames at matching cameras controls for coalesced inputs. On 43 matching native triples, the previous and revised spikes averaged 19.6 and 5.7 outliers. On 42 matching browser triples, they averaged 24.1 and 6.2. At 12 inward camera positions, mean absolute RGB error on the 0–255 scale moved from 2.91 to 2.95 on native and from 2.91 to 2.97 in Chrome. The frozen viewer measured 3.36.

Reversals changed direction on wheel event 25 of 48, with no pause. Each viewer reached at least a 2.5× change in magnification and returned to its starting camera. These counts average all sampled frame triples in each individual capture.

| Gesture | Frozen browser | Shared browser | Shared native |
| --- | ---: | ---: | ---: |
| Inward | 0.8 | 6.0 | 7.5 |
| Outward then inward | 78.5 | 27.0 | 27.1 |
| Inward then outward | 17.3 | 21.2 | 23.2 |

### Slow frames

On the previous spike, one 25.2 ms browser reversal interval included 8.4 ms reprojecting source images within an 8.6 ms camera update. The same interval included 4.5 ms accepting worker results and 0.1 ms submitting the canvas upload. A 25.5 ms native inward interval included 5.0 ms of projection and 1.0 ms of texture upload. The incoming AppKit callback waited 12.8 ms on the main queue. These observations cover CPU work and queue delay. They do not measure physical display latency.

The shared renderer now blends contiguous opaque spans together and checks individual alpha values only for sparse sources. In paired browser traces, median projection time went from 5.7 to 4.0 ms outward, 6.3 to 5.2 ms inward, and 7.3 to 6.3 ms on the inward-first reversal.

The table gives the median of the per-run p95 gaps between changed-camera frames, in milliseconds. Each host received 48 drag or wheel events over 800 ms at 1536×1024. We ran six trials per browser and three in an AppKit window. Native measurements use texture submissions. Chrome measurements observe canvas changes on animation frames. Capturing pixels and reading back edges ran separately.

| Viewer | Pan | Outward | Inward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen browser, ba2033a | 17.5 | 17.4 | 17.6 | 20.6 | 17.3 |
| Shared browser | 17.4 | 24.4 | 23.1 | 21.6 | 23.8 |
| Shared native window | 25.0 | 18.6 | 25.4 | 25.1 | 25.5 |

With worker results held after the initial view settled, the four-pixel perimeter contained zero black pixels on the exterior pan, outward zoom and both reversal paths. We checked 184 changed-camera frames in Chrome and 192 native display buffers submitted to the texture. This check distinguishes missing edge coverage from legitimate black pixels inside the Mandelbrot set.

## Deep zoom and moving pixels at `47667db`

At (−0.5484206059584551, 0.562676750934939), the center escapes after about 30,319 iterations. The previous backdrop stopped after 2,048 iterations and colored unresolved samples black. During a zoom, the projector exposed those colors wherever finer samples did not cover the new view. A short pass could also discard a usable preview even if none of its orbits had finished.

The backdrop now keeps the inexpensive samples it can resolve. It evaluates up to 96 difficult samples at the full 65,536-iteration limit. If more need evaluation, it increases the grid spacing and finishes the smaller grid. Adjacent grid colors contribute to the displayed estimate. A pass with no resolved samples keeps the preceding preview. The numerical kernel still computes final pixels at the original resolution.

For magnification, the shared renderer averages two linear samples along each axis. Their separation increases with the size of the source cell on screen. Aligned exact pixels are copied directly. For a fresh view, the renderer paints the finest opaque source first and fills its uncovered margins. It blends contiguous opaque spans a row at a time.

### Black flash checks

The browser replay used a 1536×1024 canvas, the reported palette, and 12 inputs per gesture. It panned, zoomed inward and outward, and reversed in each direction. Each canvas submission contributed 77 probe positions, including 32 on its perimeter. For black probes, a separate escape calculation checked whether the point escaped within the detail limit.

| Browser scene | Worker results | Previous false-black probes / submissions | Revised false-black probes / submissions |
| --- | --- | ---: | ---: |
| Reported 469,803,902× view | Held from launch | 3,622 / 61 | 0 / 61 |
| Reported view | Live | 11,260 / 226 | 0 / 224 |
| Near the double-precision camera limit | Held from launch | 4,697 / 61 | 0 / 61 |
| Near the double-precision camera limit | Live | 1,608 / 243 | 0 / 231 |

The second scene used (−0.743643887037151, 0.13182590420533) and requested 10¹⁴×. The camera clamps magnification to the representable grid. A native regression also checks every pixel on a slow-escaping exterior near the cusp, an interrupted zoom before a fine grid completes, and a solid black interior.

### Gesture comparison

The values below are the median of three per-run p95 gaps between changed-camera frames, in milliseconds. Each run delivered 48 inputs over 800 ms on the previously measured 5.12× to 40.94× boundary path. Chrome used trusted drag and wheel events. Native ran the real input hook, worker pool and software drawing loop offscreen. Its intervals include software presentation. AppKit window latency was not remeasured.

| Viewer | Pan | Outward | Inward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen browser, ba2033a | 17.3 | 17.6 | 17.2 | 21.4 | 17.7 |
| Previous browser, 228afe6 | 17.0 | 21.7 | 18.2 | 18.3 | 17.5 |
| Revised browser | 17.3 | 21.5 | 21.4 | 18.4 | 20.9 |
| Previous native offscreen, 228afe6 | 20.1 | 26.5 | 23.2 | 23.3 | 23.5 |
| Revised native offscreen | 18.8 | 21.5 | 21.2 | 21.6 | 21.3 |

Native p95 gaps fell in each direction. In Chrome, inward zoom and the inward-then-outward reversal slowed compared with the previous spike. We also replayed each wheel gesture twice at the reported deep location, starting 550 ms after the first coarse pass. With live workers, the two inward p95 readings were 21.2 and 21.8 ms on the revised viewer, and 17.7 and 17.4 ms on the frozen viewer.

The following counts are mean one-frame outliers per 384×384 crop. Each candidate differed from its four neighbors and lacked the corresponding feature in a settled render. We tracked the world coordinate into both adjacent frames. Pixel readback ran separately from timing.

| Viewer | Outward | Inward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: |
| Frozen browser | 157.6 | 1.0 | 78.5 | 17.6 |
| Revised browser | 21.6 | 0.4 | 27.2 | 8.2 |
| Previous native offscreen | 21.4 | 8.0 | 25.6 | 25.6 |
| Revised native offscreen | 21.7 | 2.1 | 26.8 | 6.1 |

The smoother moving image costs some fine contrast. Across 12 inward camera positions, mean absolute RGB error rose from 2.97 to 3.15 in Chrome and from 2.97 to 3.15 on native, on a 0–255 scale. The frozen viewer measured 3.40. Settled RGBA and the matched native/Wasm motion fixture are checked separately by `make check-spike`.

On the reported view, an offscreen native replay with worker results held also checked the probe coordinates. The previous renderer produced 9,924 false-black probes in 149 changed-camera frames. The revised renderer produced 0 in 212. The slow-escaping cusp fixture checked every pixel across 206 full-resolution native frames.

## Feathered coverage and Chrome presentation at `bc871bf`

The web recording shows a sharp rectangle of detail surrounded by broad areas of color around six seconds in. The shared renderer publishes sampling passes after their neighbors arrive. The visible rectangle marks the edge of a previously sampled camera. The sharp edge can remain visible even when workers return no results.

A replay started at (−0.5530783061305256, 0.5564263460994396) at 2,600.60× and zoomed outward with worker replies held. At 1,838.90×, the mean adjacent-pixel RGB jump at the left coverage boundary fell from 33.5 to less than 0.1 on a 0–255 scale. All 1,572,864 RGBA pixels in that Chrome frame matched the native raster at the same camera with the same source coverage.

Both hosts blend the inside edge of a projected image with the available exterior color. The blend width increases with the coarser sample spacing, up to 48 backing pixels. Missing samples contribute fractional coverage when filtered. The source samples remain available for exact rendering. A wide area outside all detailed coverage still looks coarse until more samples arrive.

### Wheel input to visible frame

Run `node tests/gesture-timing.cjs --trace-wheel <viewer-url>` in a checkout with the browser dependencies installed. Each gesture sends 48 trusted wheel inputs over 800 ms to headless Chrome at 1536×1024. The trace matches the requested zoom and the last camera submitted during a main-thread animation frame to Chrome's presentation feedback for that frame. Superseded cameras contribute no timing sample. These measurements end at compositor presentation feedback. They exclude physical input-device and monitor delays.

On the boundary path, the table gives the median of three per-run p95 gaps between presented camera positions, in milliseconds.

| Chrome viewer | Outward | Inward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: |
| Frozen browser, ba2033a | 17.6 | 17.5 | 18.4 | 17.6 |
| Spike, 228afe6 | 17.8 | 17.2 | 17.8 | 17.6 |
| Spike, 47667db | 19.9 | 20.0 | 17.8 | 18.3 |
| Revised spike, bc871bf | 17.5 | 18.5 | 17.9 | 17.7 |

The earlier slowdown appeared in frame spacing. Per-event traces give a different result for response time. From Chrome's dispatch to compositor presentation, inward p95 improved from 12.3 ms at `228afe6` to 9.6 ms at `47667db`. The inward-first reversal improved from 12.2 to 10.0 ms. In one slow pair on `47667db`, the events arrived at the handler 20.9 ms apart, canvas submissions were 21.2 ms apart, and presentations were 21.5 ms apart. Most of that particular gap was already present at dispatch.

The previous spike sent a median 16,494 worker packets during inward zoom and 16,446 during the inward-first reversal. While a dense source covers the view at four backing pixels per sample or finer, Chrome now postpones new refinement work until wheel input pauses for 50 ms. The revised counts were 5,436 and zero. The renderer continues refinement when detail becomes coarser or the gesture exposes a margin. It also reuses unaligned incomplete frame buffers and returned worker packet buffers.

Inward p95 now measures 4.7 ms from dispatch to canvas submission and 4.3 ms from canvas submission to presentation. Chrome reported 8.8 ms for the whole dispatch-to-presentation interval, compared with 2.0 ms for the frozen viewer. The equivalent reversal readings were 9.5 and 2.1 ms. Across the entire path from event timestamp to presentation, inward p95 was 41.3 ms revised and 35.1 ms frozen. Reversal p95 was 41.5 and 35.0 ms. Quantiles for separate stages need not add to the quantile for the complete path.

At the 2,600.60× recording location, a separate run in each viewer gave inward frame gaps of 18.9 ms before, 19.2 ms revised and 18.2 ms frozen. Inward-first reversal gaps were 17.7, 17.3 and 18.1 ms. This scene did not reproduce the boundary workload's inward cadence improvement.

### Black edges, sparkle and native timing

On the two deep scenes above, 576 Chrome canvas submissions yielded 44,352 probes and zero false-black results, with workers both held and live. Native also passed the slow-escaping exterior check across 203 full frames. The reported deep location had zero false-black probes across 208 changed native frames. Exterior perimeter tests passed for pan, outward zoom, and both reversals on both hosts.

On matched three-frame sequences, mean inward one-frame outliers per 384×384 crop remained 0.4 in Chrome over 45 sequences, and 3.3 on native over 20 sequences. On the inward-first reversal, Chrome stayed at 8.4 over 42 sequences and native at 3.2 over 18. Across independently timed native captures, reversal outliers rose from 6.1 to 12.1. Different intermediate camera positions still affect what the user sees.

Offscreen native frame timing varied across runs. In the contemporaneous three-run comparison, inward p95 gaps rose from 22.0 to 26.9 ms and inward-first reversal gaps fell from 27.6 to 24.4 ms. A second revised run pair measured 24.7 and 22.2 ms respectively. With workers held and the same 48 camera positions, native inward projection p95 alone fell from 3.75 to 2.80 ms and inward-first reversal from 3.76 to 3.05 ms. The complete native frame loop still has an inward timing gap. AppKit window latency was not measured.

## Removing the visible frame at `05bd730`

The second web recording showed a band around cached detail and stripes during a drag. Extending the outermost color up to 48 pixels into the image created a rectangular border. The previous seam check measured only adjacent pixels across one edge. It missed the rest of the band.

After the visible samples finish, workers sample a region twice the viewport width and height on a coarse grid. They then refine a region 1.5 times the width and height, at full resolution when it fits within 4,194,304 samples. At 1536×1024, the two completed sample and color buffers use 30 MiB before reduced-resolution copies. A replacement grid temporarily needs additional storage. Interior points come from the completed view. Both hosts project these samples at their world coordinates. Neither adds an edge color to the detailed image. The extra work runs after the visible image settles. On one 1536×1024 Chrome replay, both margins finished another 96 ms later at 5.12× and 1,158 ms later at 2,600.60×. Large gestures and early interruptions can still expose coarser coverage.

During a pan, each preview pass now samples the same world grid. A Chrome replay stopped refinement after the 16-pixel pass, dragged diagonally in six increments and reversed. Across 14,808,768 comparisons at matching world coordinates, 2,227,617 exceeded 12 levels of mean absolute RGB change on the previous build. All of the revised comparisons were byte-identical. This test holds refinement quality fixed to isolate sparkle caused by moving the grid.

At 2,600.60×, an additional replay prepared the margins and withheld all subsequent worker replies. In the tenth diagonal pan frame, mean absolute RGB error against a fresh numerical render dropped from 24.97 to 0.48 in a 352×700 exposed strip. Both builds preserved the 384×384 overlap exactly. In the tenth outward wheel frame, error in the outer 300×700 strip fell from 27.46 to 11.24. The 384×384 center crop became slightly softer, with error rising from 2.05 to 2.12. These gestures reproduce the artifact class in the recording. The recording contains no camera or input log.

The held-worker replay also tracked an 864×824 region of the original filaments through each zoom. At each fixed world position we bilinearly sampled the three adjacent frames. We counted a flash when one RGB channel peaked or dipped more than 20 levels relative to both neighbors. Over 7,119,360 comparisons, the outward count fell from 42,031 to 823 and the outward-then-inward count fell from 62,967 to 2,152. Those counts include resampling differences and capture no contribution from newly arriving worker results.

### Sparkle during live gestures

The table gives mean one-frame outliers per 384×384 crop against a numerical reference. Both Chrome builds received 48 trusted wheel events per gesture at the 2,600.60× location.

| Chrome viewer | Inward | Outward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: |
| Previous | 0.0 | 42.2 | 70.5 | 2.1 |
| Revised | 0.0 | 24.8 | 34.6 | 2.1 |

On the established 5.12×–40.94× boundary workload, the same four counts were 0.4, 16.9, 13.6, 8.2 in Chrome, and 1.9, 15.4, 13.3, 12.7 on offscreen native.

The exterior border checks passed on native and Wasm. Across 580 deep Chrome submissions, the two scenes with live and withheld workers produced 0 false-black probes in 44,660 comparisons. Native and Wasm matched the prepared-margin motion fixture.

One separate timing run per build measured p95 gaps between Chrome presentations on the 5.12×–40.94× boundary path, in milliseconds. Concurrent machine load and the single run limit timing conclusions.

| Chrome viewer | Inward | Outward | Out then in | In then out |
| --- | ---: | ---: | ---: | ---: |
| Revised | 20.3 | 18.3 | 18.0 | 17.7 |
| Previous, bc871bf | 18.5 | 18.1 | 17.6 | 17.5 |
| Frozen, ba2033a | 17.8 | 17.4 | 18.8 | 17.4 |

## Zoom-out before the current view finishes

The frozen viewer at `ba2033a` and the standalone main branch use the same browser drawing code. At the default 100% blur, Chrome interpolates coarse samples linearly, with each sample centered on its world coordinate. The previous shared renderer averaged two interpolated positions per axis. At an eight-pixel sample center, the previous filter assigned 50% of the weight to the center and 25% to each neighbor along each axis. The shared renderer now uses linear interpolation for magnified coarse grids. It still filters moving full-resolution history and smooths the sparse emergency backdrop. Both viewers default to a 500 ms refinement fade. The frozen viewer retains two time averages and reprojects them during a gesture. The shared viewer uses one exponential blend.

After the first visible jobs start, the same workers sample an area three viewport widths by three viewport heights. On cold start, a coarse grid of up to 16,384 samples provides coverage while a finer grid of up to 262,144 samples is prepared. The grids stay in world coordinates through camera changes. During visible refinement, the renderer limits the number of outstanding surrounding samples to one or two batches' worth. Both hosts postpone new visible work for a covered zoom burst. They resume after a 50 ms pause or when the sampled image no longer covers the view at sufficient resolution.

A 2104×2390 backing canvas reproduced the rectangular gradient at the recording location, near 487,941×. A headless Chrome replay began each gesture during the two-pixel pass and zoomed out to approximately 227,633×. In each captured frame with at least 22% reduction in projected width, we compared adjacent-pixel color differences in strips immediately outside and inside the left edge of the original viewport. We measured a 352×400 thumbnail. The weakest outside-to-inside contrast ratio rose from about 0.01 on the previous spike to 0.50 during zoom-out, 0.53 during out-then-in and 0.56 during in-then-out. A difference in sharpness is still visible. At the earliest 16-pixel pass the results varied more. The revised minimum ratios were 0.36, 0.81 and 0.41 on one run.

At 1536×1024, a separate 36-event Chrome replay started while the final one-pixel pass was running. We followed matching world positions through three visible camera frames. A one-frame excursion required a peak or dip of more than 20 channel levels against both adjacent frames. The table shows the percentage of valid probes in a 160×384 exposed-side crop.

| Viewer | Zoom out | Out then in | In then out |
| --- | ---: | ---: | ---: |
| Earlier shared renderer | 5.600% | 4.900% | 2.541% |
| Revised shared renderer | 0.154% | 0.157% | 0.166% |
| Frozen browser | 0.015% | 0.001% | 0.010% |

In the 384×384 center crop, the revised percentages were 3.706%, 3.955% and 0.976%. The frozen viewer measured 4.005%, 1.374% and 0.005%. These figures include differences from resampling fine detail. On the same three gestures, offscreen native began during the four-pixel pass. In the exposed strip at the widest view, mean absolute RGB error against a fully computed image fell from 33.48, 31.96 and 33.04 to 26.79 in all three cases. Native had few one-frame excursions in either build. The two hosts reached different refinement levels before input.

On a separate cold navigation to the 487,941× scene, Chrome finished the visible samples at 588 ms on the previous build and 668 ms on the revision, measured from navigation start in one run each. The wide grid trades some time to full detail for coverage when motion interrupts refinement.

## Retaining detail between wheel events

At 538,425×, a two-pixel preview was still visible when the first wheel event interrupted refinement. On `9dc5596`, the next 16-pixel pass replaced that preview in the cache. The second wheel event then projected a coarser grid across the overlap.

The shared raster now retains sampled grids in their original coordinates. A dense grid can displace another when it covers its whole footprint at equal or finer world-space spacing. On projection, each opaque source supplies its overlap and the coarser sources fill the exposed rectangles. Missing samples in a sparse grid show the best available underlay. Exact destination samples still take precedence. The preview cache retains up to 16 grids with a 32 MiB budget, allowing a single larger grid. Under pressure, it evicts offscreen grids first, then the coarsest grids.

The native two-wheel regression projects the original fine grid and the newer grid separately as references. It checks the overlap in both directions and the newly exposed margin on zoom-out. Six cases interrupt after a 16-, 4- or 2-pixel pass, including small zoom ticks where both source grids have two-pixel spacing at different scales. The Wasm test replays those passes through the production wheel and worker functions and compares all six displayed frames byte for byte with native.

A separate headless Chrome replay sent two wheel events at the black boundary near `-0.5468087837409003, 0.5534959793891939`. The control received no new worker results between events. On the previous build, allowing the middle 16-pixel pass to finish changed 12,727 of 14,336 overlap pixels on zoom-in and 12,140 on zoom-out. On the revised build, both crops matched their controls exactly.

## Small zooms from a fully rendered view

The shared renderer previously moved two samples apart until the filter reached its full width at a 12.5% change in source spacing. The revised filter blends linear interpolation with a fixed one-cell filter. It increases the blend smoothly from zero at the original scale to full strength at a 20% change. Both filters use the same three neighboring samples. Returning to the original grid copies the exact colors.

Headless Chrome received 32 wheel ticks on a 1536×1024 canvas. Eight ticks increased zoom by 12.38%, sixteen decreased it to 11.01% below the origin, and eight returned to the start. The first replay held worker results after the starting view finished. Every viewer then projected its original samples through the same cameras. The table shows the deep scene at `-0.6445365216307005, 0.4238504960836727`, starting at 349,897,759×. Contrast is the mean absolute channel difference between adjacent pixels in a 224×224 crop.

| Measurement | Previous shared | Revised shared | Frozen browser |
| --- | ---: | ---: | ---: |
| Contrast at rest | 54.77 | 54.77 | 54.77 |
| Contrast after one inward tick (+1.47%) | 36.17 | 36.13 | 36.48 |
| Contrast after four inward ticks (+6.01%) | 31.20 | 31.44 | 35.35 |
| Contrast at the inward limit | 20.96 | 23.97 | 34.46 |
| Contrast at the outward limit | 22.30 | 26.24 | 38.94 |
| One-frame excursions at the inward limit | 2.787% | 0.221% | 6.401% |
| One-frame excursions at the outward limit | 3.422% | 2.634% | 19.329% |

Each excursion counts a world position where a color channel briefly rose or fell by more than 20 levels relative to both adjacent frames. The steady inward and outward rates changed from 2.59% and 3.42% to 1.68% and 3.40%. At the 538,425× boundary, reversal rates fell from 0.077% and 0.135% to 0% and 0.077%. A trial that simply narrowed the old filter restored more contrast but increased reversal flashes.

With live workers, the frozen browser sometimes replaced the projected detail during the burst. In the deep replay its contrast at the inward limit was 11.99 and at the outward limit was 38.94. Its one-frame excursions at the two turns measured 0% and 11.38%. The revised shared crops matched the held-worker replay on all 33 frames in both scenes. Capture cadence and worker scheduling affect this comparison.

The offscreen native frame loop received the same 32 wheel steps in each scene. A separate Chrome replay rounded each wheel delta to native input precision so both hosts reached identical cameras. All 66 captured 256×256 RGBA crops matched byte for byte. The exterior-border checks passed during pan, zoom-out and both reversals.

## Live 60 ms motion fade

Native and Wasm now reproject the previous camera's displayed refinement into the next camera. It starts at 40% opacity and eases to zero over 60 ms. Newly exposed pixels come directly from the current view. An exact cache hit restores its pixels immediately. The blend stays in the presentation path, so no blended pixel can become a fractal sample or accumulate across wheel ticks.

The replay experiment used several recent images and a bounded cubic reconstruction. Projecting several full-resolution images live pushed median presentation gaps above 30 ms on the initial Chrome run. The live implementation projects one unblended image per camera change, using separable two-sample interpolation with smoothstep weights. Each redraw at the same camera only updates opacity. The two temporary RGBA buffers occupy 12 MiB at 1536×1024. The spatial filter ramps up over a 25% change in source spacing during a motion fade, compared with 20% otherwise.

The 32-tick deep replay above produced these results in Chrome. Both shared builds sampled the same cameras. The frozen browser produced different images depending on whether workers could publish new refinement during the gesture.

| Measurement | Previous shared | 60 ms fade | Frozen, live workers | Frozen, starting samples held |
| --- | ---: | ---: | ---: | ---: |
| Contrast at +6% zoom | 31.44 | 30.04 | 15.92 | 35.35 |
| Contrast at the inward limit | 23.97 | 25.04 | 12.22 | 34.46 |
| Contrast at the outward limit | 26.24 | 26.72 | 38.94 | 38.94 |
| One-frame excursions on steady inward zoom | 1.681% | 0.829% | 0.032% | 3.409% |
| One-frame excursions on steady outward zoom | 3.400% | 1.583% | 2.824% | 6.713% |
| Excursions at the in-to-out reversal | 0.221% | 0.125% | 0% | 6.401% |
| Excursions at the out-to-in reversal | 2.634% | 0.971% | 11.380% | 19.329% |

At the 538,425× boundary, the revised shared browser had 0% and 0.038% excursions at the two reversals. At the deep location, offscreen native measured 0.260% and 1.509%, compared with 0.298% and 3.162% on the previous native build. Both shared viewers restored their original crops byte for byte. The cross-host test also compares full RGBA frames at the start, midpoint and end of a timed reversal.

At 1536×1024, three alternating 32-tick deep runs measured the time inside the Wasm frame and present calls. The median rose from 5.3 to 7.4 ms, and p95 rose from 6.6 to 8.7 ms. These timings exclude canvas upload and compositing. On the separate 60 Hz boundary trace, p95 gaps between presented frames ranged from 17.35 to 18.35 ms with the fade. Median wheel-dispatch-to-presentation times were 9.62–16.64 ms with the fade, 7.02–10.85 ms on the previous build, and 0.99–2.37 ms on the frozen browser. Input acquisition and display refresh can add more time. Run the three local viewer URLs through `node tests/gesture-timing.cjs --trace-wheel` to repeat the presentation trace.

The native offscreen input hook and draw loop repeated the same deep path three times per build, after the starting view settled. Across 96 wheel frames, median draw time including the texture upload and offscreen presentation rose from 21.37 to 21.97 ms. The p95 rose from 22.10 to 22.61 ms. This measures draw work on this Mac. It excludes window-server presentation latency.

## Zoom-out sharpness against the separate viewers

The revised shared renderer is `7702967`. The performance and fidelity baseline is `054abc5`, the last commit with separate native and browser renderers. We also ran the frozen web prototype at `ba2033a` and the preceding shared renderer at `d9321f6`. All runs used the same palette at 1536×1024 on an Apple M4 Max running macOS 27.2.1, x2c 0.16.3 and Chrome 158.0.8127.38.

During a small zoom-out, the shared renderer now combines six neighboring samples in each direction when it projects a dense, full-resolution grid. A windowed sinc filter retains contrast in bands several pixels wide and attenuates alternating pixels near the destination sampling limit. The weights sum to one at each subpixel position, including the boundaries. The 60 ms fade still aligns the prior frame to the new camera. Reducing the earlier blur alone increased brief flashes on reversals.

### Fidelity during gestures

Headless Chrome received 32 trusted wheel events after refinement settled. Native used the production input hook, worker pool and draw loop on an offscreen surface. Both hosts took eight steps inward, sixteen outward and eight inward. The limits were 1.124× and 0.890× the starting zoom. We captured one displayed camera per tick with workers running. Native and browser wheel inputs can snap to slightly different coordinates.

At the 349.9-million× scene, the separate and frozen browsers gave the same outward contrast and reversal rate. The old native viewer produced a solid black 256×256 crop at the outward limit. Its zero excursions at the turn reflect that loss of detail.

| Deep scene | Separate web | Frozen web | Previous shared web | Revised shared web | Separate native | Revised shared native |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Contrast at the inward limit | 12.18 | 12.22 | 25.04 | 25.04 | 0.00 | 24.96 |
| Contrast at the outward limit | 38.94 | 38.94 | 26.83 | 28.23 | 0.00 | 28.32 |
| One-frame excursions at in→out | 0% | 0% | 0.125% | 0.125% | 0% | 0.260% |
| One-frame excursions at out→in | 11.380% | 11.380% | 1.028% | 0.807% | 0% | 1.298% |
| Excursions over the next three frames | 1.326% | 1.326% | 0.663% | 0.311% | 0% | 0.660% |
| Outward RGB error against fresh samples | 48.67 | 48.67 | 50.75 | 51.39 | 66.83 | 50.99 |

Contrast measures how much adjacent pixels differ. We averaged absolute differences in each RGB channel over both axes of a 224×224 crop. An excursion counts a world position where a channel rose or fell more than 20 levels relative to both adjacent frames. We aligned 10,404 positions across the three frames before counting. For RGB error, we recomputed a central 160×160 crop at each displayed camera with the full iteration limit. The table gives mean absolute channel error on a 0–255 scale. Every starting crop matched its fresh reference. Both shared viewers restored their original crops byte for byte at the end of the gesture. The separate browsers sometimes published new worker results during a burst, so these live fidelity measurements can vary between runs.

At the 675,030× coastline, outward contrast was 17.28 on the separate browser, 11.55 on the preceding shared build and 12.74 on this revision. Excursions at the outward reversal were 4.143%, 0.029% and 0.038%, respectively. At the 538,425× boundary, contrast was 10.76, 7.66 and 8.41. The revised reversal had five excursions in 10,404 probes there, against four on the previous shared build. At 3,169×, native outward RGB error fell from 10.17 on the separate viewer to 2.15 on the shared viewer.

We also replayed a wider wheel gesture in Chrome, reaching 0.747× the starting zoom at the deep scene. Outward contrast was 40.75 on the separate browser, 22.29 on the previous shared browser and 23.77 on the revision. Outward reversal excursions were 21.594%, 0.984% and 0.766% over the same 6,400 positions within that gesture. The narrower probe region kept all positions visible through the wider motion. Outward RGB error on that path was 48.91 on the separate browser, 51.85 on the preceding shared browser and 51.69 on this revision.

### Gesture performance

Chrome received 48 wheel events over 800 ms on the 5.12× to 40.94× boundary path. Each reversal changed direction after input 24. We used Chrome presentation traces and ran each viewer three times, alternating their order. The table gives the median of the three per-run measurements, in milliseconds. Dispatch latency starts when Chrome dispatches the wheel event. Presentation gap measures the interval between successive presented camera changes.

| Gesture | Separate dispatch to presentation, median | Shared dispatch to presentation, median | Separate presentation gap, p95 | Shared presentation gap, p95 |
| --- | ---: | ---: | ---: | ---: |
| Out | 2.24 | 16.44 | 18.75 | 18.54 |
| In | 1.24 | 9.02 | 18.47 | 18.34 |
| Out→in | 1.83 | 16.64 | 18.87 | 18.67 |
| In→out | 1.10 | 9.53 | 18.36 | 19.05 |

Native timing used the same 32-tick path as the fidelity replay. Each trial started from a fully rendered view. Each input produced one draw. We timed the production frame function, texture upload and offscreen presentation, with pixel capture disabled. Each row covers 96 draws per build. These timings exclude AppKit and WindowServer latency.

| Native starting view | Separate median, ms | Shared median, ms | Separate p95, ms | Shared p95, ms |
| --- | ---: | ---: | ---: | ---: |
| 3,169× | 22.59 | 22.67 | 23.18 | 24.94 |
| 349.9 million× | 26.84 | 23.02 | 27.17 | 25.92 |

The extra filter initially pushed the Chrome out→in p95 presentation gap above 40 ms. Inspection of generated C showed volatile loop counters in the per-pixel work under deferred cleanup. Releasing row buffers explicitly allowed the compiler to optimize those loops. The new regression checks four-pixel bands, alternating pixels, and constant color channels. A second fixture compares full native and Wasm frames on zoom-out and reversal. Exterior-border tests withheld worker replies during pan, zoom-out and both reversals. They found zero black border pixels across 185 changed Chrome frames and 93 native frames.

## Chrome wheel dispatch to presentation

The spike now writes the camera URL after 50 ms without a wheel event. Copy link still reads the live camera. The shared six-tap filter now processes two neighboring RGBA samples at a time. Native and Wasm use the same weights, rounding, clipping and 60 ms motion fade.

We compared the separate browser at `054abc5`, the preceding shared build at `a996b6b`, and this revision. Each trial sent 48 trusted wheel events over 800 ms to headless Chrome at 1536×1024. Each reversal switched direction after event 24. We rotated the three viewers' order across three trials. The table shows median wheel dispatch to Chrome presentation feedback, then the 95th percentile interval between presented camera changes. Each value is the median of three trial statistics, in milliseconds.

| Gesture | Separate latency | Prior shared latency | Revised latency | Separate frame interval, p95 | Prior shared interval, p95 | Revised interval, p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Out | 0.97 | 16.63 | 9.78 | 17.42 | 17.46 | 17.54 |
| In | 1.32 | 9.25 | 8.83 | 17.89 | 17.94 | 17.52 |
| Out→in | 1.89 | 16.63 | 12.27 | 18.04 | 18.50 | 21.14 |
| In→out | 1.13 | 9.59 | 9.47 | 17.66 | 17.48 | 17.39 |

The separate viewer scales cached layers using Canvas `drawImage`. The shared viewer reconstructs the image and aligns the fade from retained sample grids in Wasm. On the prior build, camera projection took a median 4.50 ms on zoom-out and 8.48 ms on out→in. Blending added about 1.1 ms before the canvas upload. The six-tap horizontal pass was the largest part of projection near the original zoom. The separate viewer avoids that pixel loop when moving a cached layer.

The JavaScript call to update the URL took about 0.12 ms. Its larger effect appeared after canvas submission. Two trials paired the old Wasm binary with the revised URL handling. Zoom-out medians were 8.75 and 10.25 ms. The reverse pairing, with the revised Wasm binary and the old URL handling, took 16.39 and 16.65 ms. Changing the canvas upload API alone did not reliably reduce latency. Chrome's compositor and presentation timing varied between runs. The trace establishes the effect of removing the per-event history write, but does not isolate a fixed cost inside Chrome's GPU process.

For the combined change, median zoom-out time to canvas submission moved from 5.97 to 5.78 ms. The subsequent wait for presentation fell from 10.55 to 4.14 ms. On out→in, submission fell from 10.02 to 7.99 ms and the subsequent wait fell from 6.63 to 4.26 ms. Independent medians need not add to the end-to-end median. From the input event timestamp, including Chrome's queue, zoom-out took 33.73 ms on the separate build, 49.08 ms on the prior shared build and 41.59 ms on the revision.

Chrome still presented the revised out→in frames less evenly at the slow end. In the median trial count, 45 of 48 wheel events matched a distinct presented camera, compared with 46 on the preceding shared viewer. The frame interval includes time between those matched presentations. Native offscreen tests measure rendered output and draw time. They exclude physical display latency.

### Image checks

We repeated the 32-tick inward, outward and inward gesture with workers running at four starting views. All 132 captured 256×256 crops matched the preceding shared viewer byte for byte, including both reversal frames. With worker completions and time controlled, 192 full-frame RGBA hashes matched across changes in scale and direction. The fixed-clock replay covered the 40.94× boundary at 1536×1024 and the 349.9-million× scene at 768×512.

At 349.9 million×, outward contrast was 38.94 on the separate browser and 28.23 on both shared builds. At out→in, 11.380% of aligned world positions had a one-frame excursion above 20 RGB levels on the separate browser, compared with 0.759% on both shared builds. The inward reversal measured 0% and 0.125%, respectively. At the coastline, outward contrast was 17.28 and 12.74. Out→in excursions were 4.143% and 0.038%.

The offscreen native replay matched all 66 crops from the preceding shared native build across the 3,169× and 349.9-million× scenes. The interrupted-wheel fixtures also matched native and Wasm pixels. With worker replies withheld, the exterior-border check found zero black pixels across 185 changed Chrome cameras and 146 changed native cameras. The check covered pan, zoom-out and both reversal directions.

## What the frozen viewer draws on a wheel event

We compared the JavaScript served by the frozen viewer on port 4415 with `ba2033a:mandelbrot/web/still.js` from x2c-ux. The files matched byte for byte. In that source, follow the wheel handler through `moveView`, `navigate`, `detailLayers`, `paintNavigation` and `project`. Separately follow `startLevel` through `present`, `startFade` and `paintFade`. Those paths do different work.

* **Navigation draws from original sample grids.** The wheel handler resolves the camera against the start of the gesture. If an opaque source covers the destination, it immediately projects retained images in order of world-space sample size. The cached images carry the camera coordinates at which the samples were taken.
* **Refinement can continue during motion.** Inward navigation can start a render on the next animation frame. When a pass publishes new detail, the original viewer can start a fade. On a wheel event it transforms the existing fade into the requested camera and keeps the pass's original start time.
* **Zoom-out samples ahead.** The original keeps the fade and margin history from the start of an outward burst. Around each additional 1.5× change in scale it can request more margin samples. If no opaque source covers the requested camera, it keeps the previous display until it has coverage.

In headless Chrome, we traced 48 trusted wheel events on each of four paths at 1536×1024. On the frozen out→in path we counted 48 calls to `paintNavigation`, 249 calls to `project` and 23 calls to `paintFade` **inside** the event handlers. The count excludes rendering between events. On the same path the shared software viewer submitted 46 full RGBA frames from Wasm during the handlers. Its worker pool transferred zero new packets during the gesture.

We then disabled one behavior at a time in the original, via a test-only response rewrite. We kept its camera, palette, source data and wheel input. Delaying refinement until the wheel stopped increased the deep inward-reversal flashes. Omitting the active fade overlay on the projected camera increased outward-reversal flashes. Simply projecting the shared sample grids through Canvas produced the same failure as withholding refinement in the original.

### Cached texture projection in the shared spike

`make spike-web` opens `shared.html?page&layers`. Omit `layers` for the shared software comparison. Chrome uploads each published sample grid and reuses its texture while refinement continues. Wasm supplies coverage, source order, camera coordinates, reconstruction coefficients and the motion-fade curve. WebGL2 applies the horizontal and vertical filters to resident textures. It keeps the unblended frame for the next motion fade. Continuous zoom-out requests additional sampled margins through the existing Wasm worker pool. The software renderer resumes refinement at the final camera.

The cached path handles wheel input during refinement as well as from a settled view. Unsupported texture sizes, unavailable WebGL2 and missing coverage use software projection. Pan and pinch use software projection. Native uses the software compositor. Pixel comparisons at rest are exact. GPU and software filtering can round differently during motion.

On this Mac, Chrome received 48 wheel events over 800 ms at 1536×1024. Each reversal changed direction after event 24. We ran each viewer three times and varied their order. Values below are median wheel dispatch to Chrome presentation feedback in milliseconds, taking the median of the three trials.

| Gesture | Frozen web `ba2033a` | Separate web `054abc5` | Shared software | Shared cached textures |
| --- | ---: | ---: | ---: | ---: |
| Out | 0.86 | 0.98 | 9.69 | 1.97 |
| In | 1.23 | 1.23 | 9.12 | 1.30 |
| Out→in | 1.89 | 1.94 | 12.54 | 1.92 |
| In→out | 1.07 | 1.03 | 9.49 | 1.33 |

The cached path submitted all 48 wheel positions on every gesture in all three trials. Chrome can coalesce positions before presentation. On zoom-out, the 95th percentile gap between presented cameras was 17.50 ms on the cached viewer and 17.21 ms on the frozen viewer. On out→in it was 17.46 ms and 19.11 ms, respectively. Including Chrome's input queue, median zoom-out latency was 34.66 ms on cached textures, 41.81 ms on shared software and 33.47 ms on the frozen viewer.

The fidelity replay used 32 wheel events at 349.9 million×. We measured contrast at each turn and counted one-frame excursions greater than 20 RGB levels at 10,404 aligned world positions. Higher contrast indicates stronger differences between neighboring pixels. A larger excursion count indicates more isolated flashes.

| Deep-scene replay | Inward contrast | Outward contrast | Flashes at in→out | Flashes at out→in |
| --- | ---: | ---: | ---: | ---: |
| Frozen viewer | 12.22 | 38.94 | 0 | 1,184 |
| Frozen, refinement held until idle | 34.46 | 38.94 | 666 | 2,011 |
| Frozen, projected fade overlay omitted | 12.23 | 38.94 | 0 | 2,011 |
| Shared software | 25.04 | 28.23 | 13 | 79 |
| Shared cached textures | 25.03 | 28.24 | 14 | 80 |

The cached path preserves the shared renderer's outward contrast at this scene. The frozen viewer retains more outward contrast and produces more outward-reversal flashes. At rest, reversing wheel input restored the identical RGBA grid at 538,425× and 2.26 trillion×. We also held worker replies, reversed during unfinished refinement, released the replies, and compared the settled pixels to a cold software render. All 66 recorded native crops at 3,169× and 349.9 million× matched the prior shared native build.

The held-worker exterior test found zero black border pixels across 184 changed Chrome frames and 149 changed native frames during pan, zoom-out and both reversals. During the long held-worker zoom-out the cached path submitted 25 of 48 wheel positions before software filled the uncovered margin. With workers enabled, the next sampled margin arrived in time for the cached path to submit all 48.

To repeat the measurements against separately served builds, supply one or more viewer URLs to `node tests/gesture-timing.cjs --trace-wheel` or `node tests/reversal-fidelity.cjs`. The fidelity test accepts `--hold-refinement` and `--omit-overlay` for the frozen viewer. Run `node tests/cached-projection.cjs http://127.0.0.1:62205/shared.html` to check input during refinement, reversals and exact settled output.

### Reversing before refinement completes

The previous browser spike waited for the entire view and worker pool to settle before uploading the sample grids. An interrupted pass therefore sent a wheel reversal through software projection, even when the previous full-resolution grid still covered the camera.

The shared raster now reports each published pass or margin. Chrome reuses the corresponding GPU textures and orders them by sample spacing at the requested camera. Missing samples expose the pixels underneath. Only a dense layer can hide another layer. The first wheel after a partial pass uses the displayed frame for the existing 60 ms motion fade. Returning to an exact grid presents its pixels immediately.

At 349.9 million×, the Chrome replay paused at the eight-pixel pass before reversing in each direction. It held subsequent worker replies until the reversing wheel, then released them. Each viewer received 32 trusted wheel events at 1536×1024. The revised browser used cached textures on all 32 events. The previous spike used them on 16.

| Interrupted deep-scene replay | Inward contrast | Outward contrast | Flashes at in→out | Flashes at out→in |
| --- | ---: | ---: | ---: | ---: |
| Frozen web `ba2033a` (median of three replays) | 25.50 | 38.94 | 143 | 594 |
| Previous spike `5b0b8c9` | 26.65 | 30.81 | 33 | 192 |
| Revised spike | 26.65 | 30.81 | 33 | 192 |

The timing replay omitted canvas readback. Chrome reported presentation feedback for all 32 wheel positions in each trial. The times below are for the first wheel after each change of direction, measured from event dispatch to presentation. Each cell is the median of three trials with the viewer order rotated.

| Viewer | In→out | Out→in |
| --- | ---: | ---: |
| Frozen web `ba2033a` | 4.50 ms | 3.40 ms |
| Previous spike `5b0b8c9` | 9.06 ms | 10.63 ms |
| Revised spike | 3.38 ms | 4.01 ms |

The revised in→out times were 3.33, 16.65 and 3.38 ms. The frozen viewer ranged from 4.10 to 4.62 ms on that turn.

We also tested carrying a second, longer refinement fade across the turn. At the same contrast it increased the two flash counts to 45 and 218. The revised viewer uses the single motion fade.

In a separate 538,425× regression, the first reverse frame restored all 640×400 pixels of a completed grid while new worker replies were held. A cold 320×240 test started with only a two-pixel grid. In both directions, the returning GPU image differed from the software reference by at most two channel levels. The exterior replay found zero black border pixels across 32 changed Chrome cameras. An offscreen native replay checked 67 changed cameras, including both interrupted reversals.

Run `node tests/reversal-fidelity.cjs --interrupt URL...` for fidelity. Add `--timing` for Chrome presentation feedback without pixel readback, or `--edges` to check the exterior. Run `python3 tests/native-gestures.py --interrupt --edges --runs 1` for the native border check. The first-frame retention regressions run in `make check-spike`.

### Where fine detail softens during zoom-out

We took one settled 1536×1024 RGBA grid at 349.9 million× and replayed 32 trusted Chrome wheel events. Wasm supplied the same destination rectangles to both projectors. We transferred the grid losslessly to the frozen viewer and verified its SHA-256 before projection. The central crop stayed inside the finest grid. No worker published new samples during the replay. At 1:1 both projectors measured 54.77 levels of neighboring-pixel contrast.

At wheel 24 the projected image was 0.889865 times its starting size. The flash count measures one-frame excursions above 20 channel levels across 10,404 world-aligned positions at the outward reversal.

| Same grid, same cameras | Outward contrast | Flashes at out→in |
| --- | ---: | ---: |
| Frozen Canvas projection at `ba2033a` | 38.91 | 2,012 |
| Shared six-tap projection before the fade | 30.82 | 298 |
| Shared projection with the 60 ms motion fade | 28.24 | 80 |
| Two-tap linear reduction before the fade | 38.93 | 1,995 |
| Two-tap linear reduction with the same motion fade | 34.12 | 696 |

The dense reduction filter accounts for 8.09 contrast levels on this camera. Blending the preceding frame accounts for another 2.58 at the start of the fade. In an isolated build we replaced only the shrinking dense-grid coefficients in `_reduction_phases` with the two adjacent linear weights. The projected contrast then matched Canvas within 0.02 levels. With live refinement interrupted at the eight-pixel pass, the linear build produced 1,256 outward-reversal flashes. We kept the six-tap filter. These measurements apply to this scene and wheel path.

Run `node tests/fine-grid.cjs SHARED_URL FROZEN_URL` to reproduce the stage comparison. Run `node tests/reversal-fidelity.cjs --interrupt --timing --cycles=8 URL` for repeated live reversals. Timing uses Chrome presentation feedback and excludes canvas readback.

### Repeated interrupted reversals

We ran four batches of eight round trips on the shared viewer and two batches on the frozen viewer. Each round trip started at the settled origin. Both turns interrupted the eight-pixel pass. Each batch used a new Chrome page. The threshold below counts delays of at least 16.0 ms from trusted wheel dispatch to presentation feedback.

| Viewer | First reversing wheel | Matched turns | Median | Maximum | At least 16 ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Frozen | in→out | 16 | 0.66 ms | 4.69 ms | 0 |
| Shared | in→out | 32 | 3.67 ms | 17.24 ms | 6 |
| Frozen | out→in | 16 | 3.05 ms | 3.58 ms | 0 |
| Shared | out→in | 32 | 4.12 ms | 16.83 ms | 3 |

Chrome matched all 1,024 shared and 512 frozen wheel positions to presentation feedback. Across the nine slow shared reversals, the viewer submitted the canvas in 0.13–0.40 ms. The subsequent wait for presentation was 16.18–17.09 ms. Seven of the nine occurred in the final eight-cycle batch. The trace measures GPU and compositor work and display scheduling together after canvas submission. It cannot attribute the delay to an individual stage in that interval.

The exterior check found zero black pixels in the four-pixel borders across 32 changed Chrome cameras and 61 changed native cameras. The native input replay ran offscreen. The native/Wasm detail-retention suite passed.

### Chrome compositor timing on a reversal

On macOS, Chrome 158 traced a 16.62 ms in→out reversal during the eight-pixel refinement pass. Viz started drawing the preceding frame 0.15 ms before the reversing wheel reached the viewer. The new surface was active 0.61 ms after dispatch. Viz drew it on the following display tick. A second trace recorded the same sequence at 17.43 ms. Several preceding refinement frames in that trace were also drawn one tick after arrival.

| In→out reversal, elapsed from wheel dispatch | Canvas submitted | Viz received surface | Viz started draw and swap | Chrome presentation feedback |
| --- | ---: | ---: | ---: | ---: |
| Shared viewer before the change, slow turn | 0.23 ms | 0.60 ms | 16.53 ms | 16.62 ms |
| Shared viewer before the change, ordinary turn | 0.12 ms | 0.41 ms | 0.44 ms | 3.71 ms |
| Frozen browser `ba2033a`, ordinary turn | 0.11 ms | 0.49 ms | 0.51 ms | 0.65 ms |
| Direct bitmap presentation, ordinary turn | 0.14 ms | 0.50 ms | 0.53 ms | 0.72 ms |

In the ordinary shared turn, Chrome's GPU process spent 3.08 ms waiting for Dawn commands to be scheduled for the IOSurface. That wait was below 0.01 ms in the 16.62 ms turn. The two delays have different causes.

The WebGL projector now transfers its completed bitmap to the visible canvas through `bitmaprenderer`. Software refinement writes a complete image to an offscreen 2D canvas and transfers it to the same visible canvas. Browsers without bitmap transfer use the previous Canvas 2D path. The six-tap projection, camera, worker scheduling and motion fade use the same code as before.

The live replay started at 349.9 million× and interrupted refinement in both directions. Each batch used a fresh headless Chrome page, a 1536×1024 canvas, and eight round trips. Timing runs used trusted wheel events and omitted pixel readback.

| Viewer | Reversals | Median in→out | Median out→in | Slowest reversal | At least 16 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Frozen browser `ba2033a` | 32 | 0.73 ms | 2.92 ms | 5.06 ms | 0 |
| Previous shared browser `e34d0e7` | 80 | 3.62 ms | 4.08 ms | 17.43 ms | 3 |
| Shared browser with direct bitmap presentation | 64 | 0.72 ms | 0.72 ms | 1.28 ms | 0 |

Chrome matched all 1,024 wheel positions in the revised viewer to presentation feedback. In those four batches, the median delay before dispatch was 30.5–31.3 ms. The table starts at dispatch. It does not measure physical display scanout.

A fixed-clock replay compared 33 complete 640×400 RGBA frames across both presentation paths. All matched byte for byte. The replay included software refinement, intermediate fades and the first wheel after each reversal. A Chrome compositor screenshot matched the corresponding 128×96 canvas crop at rest and at both first reversals. With live workers, the two viewers recorded the same 33 in→out flashes and 192 out→in flashes. Both measured 26.65 inward contrast and 30.81 outward contrast. The exterior border check found zero black pixels across 32 browser poses and 59 offscreen native poses.

Run `node tests/bitmap-presentation.cjs SHARED_URL` to compare the bitmap path with the Canvas 2D fallback at fixed times. An optional second URL compares two builds. To save a full Chrome trace with its original surface identifiers, run the following command once per viewer. The JSON report lists the reversing wheels and their trace timestamps in microseconds.

```sh
MSET_GPU_TRACE=reversal.json.gz node tests/reversal-fidelity.cjs --interrupt --timing --cycles=8 "$VIEWER_URL"
```

### Fly Home startup before removal

From the settled 349.9-million× scene at 1536×1024, we measured elapsed time from activating Home to a change in the central 64×64 pixels. The runs used the same camera and palette on each host. Chrome sampled the visible canvas once per animation frame. The native probe sampled the displayed RGBA buffer after the real offscreen draw loop.

| Host | First pixel change before | First pixel change after | First half-octave after | Reached 1× after |
| --- | ---: | ---: | ---: | ---: |
| Chrome | 2,871 ms | 16 ms | 850 ms | 19.0 s |
| Native offscreen | 3,311 ms | 62 ms | 1,438 ms | 24.6 s |

These are individual runs. The regressions at that revision also withheld worker replies and checked initial motion. The native regression checked pixel coverage during that motion.

## Default renderer review after removing Fly Home

At `c835d84` the native app already used the shared renderer. The ordinary browser build, its index and the downloadable site still used the separate browser renderer. The shared browser required `shared.html?layers` for cached GPU projection.

**Before the palette fix, editing brightness stalled the browser.** On a settled 1536×1024 canvas at 16×, eight keyboard steps increased brightness from 118 to 126. Across two runs per viewer, Chrome spent a median 52.10 ms handling each input on the shared viewer and 0.25 ms on the frozen viewer. This measures synchronous main-thread work through the input handler. The frozen viewer changes the canvas display filter. The shared renderer recolors its retained layers and visible samples. Run `node tests/palette-timing.cjs SHARED_URL FROZEN_URL` to repeat the comparison.

At 349.9 million×, the shared viewer presented seven of eight first reversing wheels in under 1 ms. One in→out reversal took 16.67 ms, including 0.20 ms to submit the canvas. The frozen viewer took 0.51–4.52 ms on those eight turns. Chrome matched all 128 inputs on each viewer. In the separate image replay, outward contrast measured 30.81 versus 38.94 on the frozen browser. The shared viewer recorded 192 out→in flashes versus 594 across 10,404 sample positions. The six-tap filter remains in use. The interrupted exterior checks found zero black border pixels across 32 Chrome and 72 native camera changes.

The 320×240 offscreen native comparison used `054abc5`, the last separate native renderer. The frozen prototype at `ba2033a` contains the browser viewer. Across three runs an eight-pixel pan finished exact sampling in a median 45.5 ms on shared native and 1.9 ms on separate native. At 2.26 trillion× the shared viewer finished in 387.5 ms and the separate viewer in 2,342.7 ms. These times measure completion of exact sampling. A projected frame can appear earlier.

### Native sampling parallelism

The fixed six-worker build permits six concurrent sampling batches on a macOS dispatch queue. We changed the slot limit in an isolated build on the 16-core M4 Max (12 performance cores, four efficiency cores). Each result used three runs with the order of limits rotated.

| Measurement | Six slots | Twelve slots | Sixteen slots |
| --- | ---: | ---: | ---: |
| Exact sampling at 16×, 768×512, median | 158.7 ms | 104.3 ms | 103.6 ms |
| Exact sampling at 2.26 trillion×, 768×512, median | 1,711.1 ms | 918.6 ms | 741.1 ms |
| Slowest draw during that deep refinement, median of three runs | 12.2 ms | 16.6 ms | 23.6 ms |
| Deep zoom and reversal, 1536×1024, median of 96 draws | 23.09 ms | 22.96 ms | 22.77 ms |
| Same gesture, 95th-percentile draw | 25.50 ms | 24.25 ms | 24.89 ms |

The gesture test exercised the production native input handler and offscreen draw loop. It excluded AppKit delivery and physical display timing. More sampling slots improved deep refinement. The cost of drawing the moving image changed little.

### Adaptive native refinement

The local adaptive build admits up to two sampling batches while the camera moves. After 50 ms without a camera change it admits one batch per online logical CPU, up to 16 on the M4 Max used here. Previously submitted batches finish asynchronously. The existing generation check discards obsolete samples. A covered zoom can reuse cached detail without submitting a batch.

We ran six paired trials per workload against the fixed six-worker build at `7dd4265`, alternating build order. Both built from the same native viewer and used the production input handler, draw loop and worker queue. The still views measured elapsed time to exact visible samples at 768×512. The gestures used a 1536×1024 raster at 2.26 trillion×. Input started 100 ms into refinement and reversed after 24 of 48 inputs. The test scheduled one input per frame at up to 60 Hz. Each frame duration includes input, texture upload and the offscreen draw. It excludes AppKit event delivery and physical display latency.

| Measurement in milliseconds | Fixed six | Adaptive, two during motion |
| --- | ---: | ---: |
| Still at 16×, median time to exact samples | 164.21 | 115.85 |
| Still at 2.26 trillion×, median time to exact samples | 1779.24 | 751.45 |
| Pan and reversal, 95th percentile draw | 19.03 | 20.49 |
| Pan and reversal, median of six run maxima | 20.00 | 21.66 |
| Pan and reversal, absolute slowest draw | 21.58 | 22.11 |
| Zoom and reversal, 95th percentile draw | 20.41 | 20.49 |
| Zoom and reversal, median of six run maxima | 21.63 | 23.13 |
| Zoom and reversal, absolute slowest draw | 27.59 | 23.37 |
| Time from final pan frame to exact samples, median | 7603.8 | 3144.3 |
| Time from final zoom frame to exact samples, median | 7601.1 | 3154.2 |

In every adaptive gesture run, 16 batches were outstanding at interruption and at most two remained outstanding at the end of each gesture frame. The two builds produced identical settled pixel hashes in all 24 pairs. The adaptive build more than halved deep refinement time. The median per-run worst draw still rose by 1.66 ms for pan and 1.50 ms for zoom. The lower absolute zoom maximum in the adaptive run did not extend to the median per-run maximum.

An earlier six-pair trial kept six batches during motion and used up to 16 while still. Median deep refinement took 699.36 ms against its fixed-six baseline of 1668.85 ms. The slowest pan draw took 27.18 ms against 20.74 ms, and the slowest zoom draw took 24.11 ms against 22.97 ms. Both trials used the same input replay.

Run `python3 tests/native-refinement.py 7dd4265 --pairs 6 --json /tmp/mset-refinement.json` to compare the working tree with the fixed-six build. The JSON includes every timed gesture frame and the outstanding batch counts.

## Remaining differences

The original browser scatters individual high-contrast pixels across 16 waves and refines its offscreen margin. The shared renderer samples wide surroundings during visible refinement and prepares two additional offscreen margins after the visible pixels are complete. The order of refinement and the fade during a reversal still differ. Long interactive sessions, memory pressure, and other browsers remain unverified.

## Palette dials on the default shared renderer

At rest, the browser caches a 16-bit palette index for each pixel. A brightness or saturation edit uploads the adjusted colors and draws the indexed image. The shared x2c color arithmetic supplies both the GPU lookup table and native pixels. When navigation resumes, the browser applies the last settings to the retained layers before projecting them.

Headless Chrome received 16 trusted keyboard steps per dial per viewer at 1536×1024 and 16× magnification. Two runs per viewer alternated the order (shared, frozen, frozen, shared). The frame column measures Chrome's presentation feedback for the next animation frame following the input. It excludes physical display timing.

| Dial | Shared handler median | Frozen handler median | Shared next frame median | Frozen next frame median |
| --- | ---: | ---: | ---: | ---: |
| Brightness | 0.55 ms | 0.30 ms | 11.78 ms | 18.36 ms |
| Saturation | 0.90 ms | 0.60 ms | 10.51 ms | 16.60 ms |

At 320×240, six combinations of brightness and saturation produced the exact native RGBA bytes in Chrome's composited screenshot and downloaded PNG. The test covers the GPU and software paths, a change with worker replies pending, and a reversal after a palette edit. The timings above apply to a settled view.

## Run the comparison

Run `make web` for the shared Wasm renderer and `make run` for the native app. Both `still.html` and existing `shared.html` links open the shared renderer. Use a separately served `ba2033a` checkout for the original viewer.

Run `make check` for the native, Wasm, footer, export, and navigation checks. Set `BASELINE_URL` to the frozen viewer's origin for the browser comparison. Run `node tests/palette-timing.cjs SHARED_URL FROZEN_URL` to compare dial input and Chrome presentation timing. Run `python3 tests/native-frames.py` for the offscreen native timings.
