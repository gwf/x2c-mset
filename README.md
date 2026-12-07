# Active Mandelbrot viewer

Use the [mandelbrot directory](./) on `main` for viewer development. On Gary’s Mac the shared checkout is `/Users/gary/Git/x2c-ux/mandelbrot/`. The application builds from source with the installed x2c and Emscripten toolchains.

From the repository root run `make prepare-viewer`, then `make serve`. Open [the active viewer](http://127.0.0.1:4414/). The build writes to `mandelbrot/builds/viewer/`. The server opens `still-embed.html` and disables caching.

Run `make verify-baseline` to compare the active files with a fresh build. With the server running, `python3 tools/verify-mandelbrot-viewer.py --url http://127.0.0.1:4414` also checks the HTTP assets and default launch.

## Controls handoff

Edit [footer-ui.x](footer-ui.x) to change the footer, palette knobs, or info card. The browser builds these x2cui widgets into a separate WebAssembly module. Palette history lives in [footer.x](footer.x).

[footer.js](web/footer.js) forwards browser input and applies control actions. [footer-host.c](web/footer-host.c) draws x2cui on the transparent WebGL 2 canvas. [still.html](web/still.html) supplies the matching accessible controls. The iframe and resize handle are in [still-embed.html](web/still-embed.html).

Run `make -C mandelbrot check-footer-shots` to compare the controls at 1094 × 688 and 480 × 320, plus the compact palette tray at 320 × 240. With Playwright available, `node mandelbrot/tests/footer-browser.cjs CANDIDATE_ORIGIN BASELINE_ORIGIN` compares the running viewer with a separately served build of `5ff9779`.

The render scheduler is in [still.js](web/still.js), the worker in [still-worker.js](web/still-worker.js), and the numerical kernel in [mandelbrot.x](mandelbrot.x).

## Integrated improvements

- [Palette recoloring](PALETTE-RECOLORING.md) uses saved escape samples.
- [Interrupted-pan reuse](INTERRUPTED-VIEW.md) saves completed samples from the preceding view.
- [Orbit checkpoints](ORBIT-CHECKPOINTS.md) let workers resume unfinished orbits on a matching grid.
- [Adaptive pan previews](ADAPTIVE-PAN.md) add fresh coarse samples during motion. Releasing the pointer or pausing for 100 ms starts full detail, with an internal ceiling of 65,536.

See the [archive index](../deprecated/README.md) for earlier applications, preserved builds, and comparison URLs.
