# MSet

Explore the Mandelbrot set on macOS, on Linux, or in a browser. Each viewer opens at the full set, centered on (−0.5, 0) at 1×. Drag to pan, scroll or pinch to zoom, and use the footer to change the palette. The info card lets you copy a view link, copy an iframe, save the visible fractal as a PNG, or prepare a social post.

**Download MSet** · [Mac (Apple Silicon ZIP)](https://flake.org/downloads/mset/mset-macos-arm64.zip) · [Linux (Ubuntu 24.04 x86-64 DEB)](https://flake.org/downloads/mset/mset-linux-amd64.deb)

[![Mandelbrot set in the MSet viewer](docs/viewer.png)](https://flake.org/apps/mset/)

[Open the live viewer and quick guide](https://flake.org/apps/mset/). Choose **Download snapshot** below the viewer to save the current view as a PNG. Inside **Help & Share**, choose **Copy link** to share a full-page view or **Copy embed** to put the interactive viewer on another website.

## Run a download

- **Mac.** Unzip the download and open `MSet.app`. This Apple Silicon build requires macOS 27.2 or later and is ad hoc signed. It has no Apple notarization. If macOS blocks the first launch, use System Settings → Privacy & Security → Open Anyway.
- **Linux.** On Ubuntu 24.04 x86-64, run `sudo apt install ./mset-linux-amd64.deb` to install the app and its dependencies. Start **MSet** from the app menu or run `mset` in a terminal. The viewer uses X11 and can run under XWayland. Drag to pan and scroll to zoom.
- **Browser.** To run the web package locally, unzip `mset-web.zip` and run `python3 serve.py --open` in the extracted directory.

On macOS or Ubuntu, choose **MSet → Check for Updates…**, then **Update and Restart**. On Ubuntu, approve the package manager's authorization prompt. MSet reopens at the same view and zoom with the selected palette and its adjustments. For histories longer than 1,800 entries, MSet retains the closest 1,800 entries including the selection.

After a native crash, the next launch can show **View Report**. You can
inspect the diagnostic, copy it, and open this repository's Issues page.
Sharing is manual. A browser failure can show the same controls on the page.

## Run from source

With the toolchain installed, run either command from the repository root.

| Command | Result |
| --- | --- |
| `make web` | Build the Wasm viewer, start the loopback server on port 4416, and open one tab in the default browser. |
| `make run` | Build and launch the native x2cui application. |

On macOS, `make native` builds `builds/MSet.app` and the command-line entry point `builds/mset`. Native refinement uses up to two sampling batches while the camera moves. After 50 ms without a camera change, it can use one batch per available logical core.

`make web-build` writes the static viewer to `builds/viewer/`. Serve this directory over HTTP. Its index opens the landing page. Open `still-embed.html` for the resizable viewer. Native and Wasm use the same x2c renderer for sampling, refinement, seeded palette generation, and palette arithmetic. Chrome caches settled palette indices on the GPU for brightness and saturation changes. Open `?full` for the full-page view. Back to MSet or Escape returns to the guide with the current camera and palette. The viewer uses WebAssembly Memory64, Web Workers, and WebGL 2. We test with Chrome.

On Linux, `make native` builds `builds/mset`. Install `imagemagick` before running `make native-dist`. The Debian build uses `convert` to resize the launcher icon to 512 pixels for Ubuntu's hicolor theme.

### Preview GPU rendering

Use the matching x2c toolchain with `gpu` and its CUI adapter installed.
To include them in a fresh toolchain, run `GPU=1 tools/build-toolchain`
with the installation path. Use that path as `X2C_HOME`.

```sh
make GPU=1 native web-build
MSET_GPU=1 builds/mset
python3 tools/serve.py --port 4416 builds/viewer
```

Open `still.html?gpu&page` in Chrome with WebGPU and Memory64. The GPU
viewer caches the settled palette indices and applies brightness and
saturation changes on the GPU. It also projects retained layers while
zooming when those layers cover the view. PNG export copies the visible
fractal.
The regular viewer launches with the existing renderer.

[The raster](render.x) computes and retains sample grids for all presenters.
[The GPU projection plan](gpu-projection.x) gives each visible grid its
placement, texture identity, and filter coefficients.
[The WebGPU projector](projector.x) uploads those grids, applies the filters
in two passes, and keeps the displayed image available for PNG export.

### Share a view

A copied link or iframe carries the camera coordinates, magnification, and palette settings. The web viewer uses its current URL. Downloaded native apps share through `https://flake.org/apps/mset/`. When launched with `make run`, the native app shares through the local server. Local links work on the same machine while the server is running.

To use a different port, run `make web PORT=4500`. Then launch native with `MSET_VIEWER_URL=http://127.0.0.1:4500/ make run`. To share native views through the public viewer, launch with `MSET_VIEWER_URL=https://flake.org/apps/mset/ make run`. PNG export works offline in the native app.

### Install the build tools

On macOS, the build uses Apple Command Line Tools, Git, Make, Python 3, Node.js, and Emscripten with `emcc` and `emar` on PATH. The browser build also uses SDL2 through Emscripten. The first build downloads this port. The tested compiler versions are x2c 0.16.3 and Emscripten 6.0.13-git.

The Makefile defaults to `~/.local/x2c`. If that installation already contains app_native and its dependencies, x2cui for native and Wasm, and the Wasm x2c runtime, use it directly. To build the prerequisites in a new private prefix, run:

```sh
tools/build-toolchain "$PWD/builds/toolchain"
export X2C_HOME="$PWD/builds/toolchain"
make web
```

For a native-only Ubuntu 24.04 build, install `build-essential clang cmake git curl python3 pkg-config libgl-dev libx11-dev libglib2.0-dev`. Run `tools/build-toolchain "$PWD/builds/toolchain" --native-only`, set `X2C_HOME` to that directory, and run `make native-dist`.

The setup script builds x2c, x2cui, app_update, file_store, app_crash and app_native from x2c revision `8cb79d69f42cb08df92977762a4ef08a20e0f121`. Set `X2C_REPOSITORY` to an absolute path to build from a local Git repository containing that revision. Use a new destination directory for each install. No sibling source checkout is required.

MSet marks `CUI_SCREENSHOT` launches as automated runs. For other native automation, set `X2C_APP_TEST=1` only on the test process. This keeps test crashes out of the normal crash notice.

## Verify and package

On macOS with Google Chrome installed, run:

```sh
npm ci
make check
make dist
```

The checks exercise native sampling after interrupted pans, deep zoom, native/Wasm pixel equality, palette controls, saved links, a cross-origin iframe, exported PNG pixels, and the desktop social-post payload. The footer checks compare eight reference images. To benchmark native refinement and gesture frame times against another revision, run `python3 tests/native-refinement.py <revision>`.

With the GPU toolchain, run `make GPU=1 check-gpu` to check native WebGPU
palette lookup, zoom, and readback. Run `MSET_GPU_TEST=1 make GPU=1 check`
to include the browser WebGPU checks.

`make dist` writes the macOS app and static web ZIPs to `builds/dist/`. Each includes third-party notices. `make serve` runs the source build without opening a browser.

### Publish the hosted viewer

The packager derives the slug and both standard download names. Keep
`.git-archive-id` with the source when exporting a release. The Debian
target selects the standard app_native dependencies with `--native-app`.

The application identity and packaging metadata live in `app-release.json`. Use the toolchain built by `tools/build-toolchain` and set `X2C_HOME` to that installation. From the release tag, run `make GPU=1 native-dist` on macOS for the opt-in GPU preview. On Ubuntu 24.04 x86-64, use the native-only stock toolchain and run `make native-dist`. Gather both packages in one directory.

With the GPU-enabled toolchain, run `GPU=1 "$X2C_HOME/bin/x2c-app-package" stage <release-tag> /path/to/gwf.github.io --downloads <package-directory>`. This stages the viewer under `apps/mset/` and the native packages under `downloads/mset/`. Review and publish both directories together. After GitHub Pages deploys, run `node tests/site.cjs https://flake.org/apps/mset/` to verify the public viewer, shared views, embeds, and PNG export. Open `/apps/mset/still.html?gpu&page` to try the GPU preview.

Keep the `builds/private/*-symbols.zip` archives from each release build with its tag for crash diagnosis.

### Build the offline viewer

Use the GPU toolchain from this revision and a checkout of x2c containing
`tools/app-package/home-screen`. Use Node 26 with support for
`Uint8Array.toBase64`. Export the committed source so Git records the
revision in `.git-archive-id`. Keep the build separate from ordinary web
and native builds.

```sh
export X2C_HOME=/path/to/gpu-toolchain
work=$(mktemp -d)
mkdir "$work/src"
git archive HEAD | tar -xf - -C "$work/src"
cd "$work/src"
npm ci
tools/build-home-screen /path/to/x2c "$work/offline"
```

The output is the complete static directory for `/apps/mset-offline/`.
Keep that URL stable for installed updates and saved views. Record both
source revisions and the file hashes before publishing. The command
does not change the hosted viewer or publish files.

For a local check, serve the directory on loopback and run
`node tests/home-screen.mjs http://127.0.0.1:PORT/` with Playwright Chromium
installed. The test restarts Chromium offline with a disposable profile.
On macOS, run `swiftc -parse-as-library tests/home-screen.swift -o "$work/check"`
and `"$work/check" "$work/offline"`. This check stops its private server
and reopens the app in the same WebKit session.

### Pair the landing page with the offline viewer

When both directories are hosted on one HTTPS origin, run
`tools/build-landing "$work/landing"` from the same export. Stage its five
files under `/apps/mset/` alongside the ordinary web assets. Keep the
complete offline package at `/apps/mset-offline/`. The ordinary web build
alone still uses its own viewer and manifest.

The guide loads the installed viewer code in `/apps/mset/guide.html`.
This keeps the frame outside the offline worker's scope while an older
installation is open. Existing embeds continue to use `still.html`.

Check the guide, embedded viewer, Download snapshot, Full screen and Back.
Both the guide and the installed viewer share links under `/apps/mset/?full`
and embeds at `/apps/mset/still.html`. Opening a link in the browser must
leave the recipient's saved offline view and palette intact.
In Safari, use Add to Home Screen on the guide itself. The icon should
open only the viewer. Wait for offline setup before checking a relaunch
without a network connection.
