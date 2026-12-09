# mset

Explore the Mandelbrot set in a native macOS window or a browser. Each viewer opens at the full set, centered on (−0.5, 0) at 1×. Drag to pan, scroll or pinch to zoom, and use the footer to change the palette. The info card lets you copy a view link, copy an iframe, save the visible fractal as a PNG, or prepare a social post.

[![Mandelbrot set in the mset viewer](docs/viewer.png)](https://flake.org/apps/mset/)

[Open the live viewer and quick guide](https://flake.org/apps/mset/). Choose **Copy embed** below the viewer to put the current view and palette on another website. Choose **About → Copy link** inside the viewer to share a full-page view.

## Run a download

Download the native app or the static web viewer from the [private releases](https://github.com/gwf/x2c-mset/releases).

- **macOS.** Unzip the native download and open `mset.app`. The executable inside the bundle is named `mset`. The app is ad hoc signed.
- **Browser.** Unzip `mset-web.zip`. From the extracted `mset-web` folder, run `python3 serve.py --open`. This starts a local server and opens one tab. Press Control-C to stop it.

## Run from source

With the toolchain installed, run either command from the repository root.

| Command | Result |
| --- | --- |
| `make web` | Build the Wasm viewer, start the loopback server on port 4416, and open one tab in the default browser. |
| `make run` | Build and launch the native x2cui application on macOS. |

`make native` builds `builds/mset.app` and the command-line entry point `builds/mset`. Native refinement uses up to two sampling batches while the camera moves. After 50 ms without a camera change, it can use one batch per available logical core.

`make web-build` writes the static viewer to `builds/viewer/`. Serve this directory over HTTP. Its index opens the landing page. Open `still-embed.html` for the resizable viewer. Native and Wasm use the same x2c renderer for sampling, refinement, and palette arithmetic. Chrome caches settled palette indices on the GPU for brightness and saturation changes. Open `?full` for the full-page view. Back to mset or Escape returns to the guide with the current camera and palette. The viewer uses WebAssembly Memory64, Web Workers, and WebGL 2. We test with Chrome.

### Share a view

A copied link or iframe carries the camera coordinates, magnification, and palette settings. The web viewer uses its current URL. The native app uses `http://127.0.0.1:4416/` by default. Local links work on the same machine while the server is running.

To use a different port, run `make web PORT=4500`. Then launch native with `MSET_VIEWER_URL=http://127.0.0.1:4500/ make run`. To share native views through the public viewer, launch with `MSET_VIEWER_URL=https://flake.org/apps/mset/ make run`. PNG export works offline in the native app.

### Install the build tools

On macOS, the build uses Apple Command Line Tools, Git, Make, Python 3, Node.js, and Emscripten with `emcc` and `emar` on PATH. The browser build also uses SDL2 through Emscripten. The first build downloads this port. The tested compiler versions are x2c 0.16.3 and Emscripten 6.0.13-git.

The Makefile defaults to `~/.local/x2c`. If that installation already contains x2cui for native and Wasm plus the Wasm x2c runtime, use it directly. To build the prerequisites in a new private prefix, run:

```sh
tools/build-toolchain "$PWD/builds/toolchain"
export X2C_HOME="$PWD/builds/toolchain"
make web
```

The setup script builds x2c and both x2cui targets from x2c revision `dc79240c51daa27ecd445f3e06abdd2cde8562e6`. The x2cui dependency manifest pins CUI at `532c9c23fcbc`. Use a new destination directory for each install. No sibling source checkout is required.

## Verify and package

On macOS with Google Chrome installed, run:

```sh
npm ci
make check
make dist
```

The checks exercise native sampling after interrupted pans, deep zoom, native/Wasm pixel equality, palette controls, saved links, a cross-origin iframe, exported PNG pixels, and the desktop social-post payload. The footer checks compare eight reference images. To benchmark native refinement and gesture frame times against another revision, run `python3 tests/native-refinement.py <revision>`.

`make dist` writes the macOS app and static web ZIPs to `builds/dist/`. Each includes third-party notices. `make serve` runs the source build without opening a browser.

### Publish the hosted viewer

Run `tools/stage-site <release-tag> /path/to/gwf.github.io` to stage the tagged release under `apps/mset/` in the flake.org checkout. Review and commit that directory, then push the site commit. After GitHub Pages deploys, run `node tests/site.cjs https://flake.org/apps/mset/` to verify the public viewer, shared views, embeds, and PNG export.
