# mset

An interactive Mandelbrot viewer written in x2c. Drag to pan, scroll or pinch to zoom, and use the footer to change the palette. Open the info card to copy a view link, copy an iframe, save the visible image, or prepare a social post.

## Browser

With the toolchain installed, run:

```sh
make web
```

This builds the viewer, serves it on loopback at port 4416 and opens one tab in your default browser. Press Control-C to stop the server. Use `make web PORT=4500` to select a different port. Use `make serve` to print the URL without opening a tab.

`make web-build` builds the static site in `builds/viewer/`. Serve this directory over HTTP. Its index opens the resizable prototype. Open `still.html?page` for the full-page view. Links contain the camera and palette, and use the current host. Loopback links open on the same machine while the server runs. Serve the same files at an HTTPS URL to share views with other people.

## Source

The initial import, tagged `mset-baseline`, is the exact `mandelbrot/` tree from [gwf/x2c-ux at ba2033a](https://github.com/gwf/x2c-ux/commit/ba2033afa973201c8d0aad7d5026ea9478dc95cf). The prototype remains in that repository. The standalone build uses installed tools and packages.
