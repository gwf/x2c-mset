# Plan: x2cui footer and corner pill for the still viewer

This plan replaces the HTML footer and statistics panel of the active
viewer with controls that x2cui draws. The work is cosmetic. It does not
change the numerical kernel, sampling, navigation, fades, or palette
generation.

The design was prepared against the palette-only viewer at `ae5bca3`. Apply it to the [current viewer on main](README.md#controls-handoff), which selects iteration budgets automatically. The design is recorded in the mockups under
`footer-mock/shots-b/` in the session scratchpad.

## Decisions

- x2cui draws the footer, its palette tray, and the corner pill.
  Stock components are used wherever one exists.
- The footer keeps Home, previous palette, next palette, the palette
  ramp, and fullscreen. Dragging the ramp still rotates the palette.
- One palette button opens a popover with five knobs: Stops, Phase,
  Saturation, Contrast, and Brightness. A reset button follows them.
  The two-axis pads are removed.
- Phase and dragging the ramp change the same rotation value.
- The Step knob is left out until the generator supports it.
- The corner shows a pill. Its info button opens a card with no title.
  The card shows the how-to line, then frame rate, zoom, and iterations.
  Each statistic has a checkbox. Checked statistics stay in the pill
  after the card closes. With none checked, the pill is only the button.
- Replay and the rendering settings move into the info card.

## Component inventory

| Part | Component | Status |
|---|---|---|
| Home, previous, next, palette, fullscreen | `icon_button` | Stock |
| Palette tray | `popover` with `knob` ×5 and `icon_button` | Stock |
| Zoom depth | `slider` | Stock; styling may be too heavy (see risks) |
| Info card | `popover`, `secondary`, `checkbox`, `text`, `button` | Stock |
| Corner pill | `box` with `muted` text and `icon_button` | Stock |
| Rendering settings | `select`, `slider`, `button` in a popover or sheet | Stock |
| Palette ramp | `canvas` paint callback with `canvas_input` | **New** |

The ramp is the only new component. It draws the palette as a repeating
gradient, rotates on a horizontal drag, and takes Left, Right, Home, and
End when focused, as the HTML ramp does now.

## Phase 0: hosting spike (go or no-go)

x2cui's usual browser host does not fit this page. That host opens an
SDL2 window on one canvas, owns the event loop through JSPI, and clears
the canvas. The footer must draw over the fractal canvas instead, and the
fractal must keep receiving pan and zoom input.

The spike builds a small WebAssembly module that links x2cui without the
SDL2 app layer. JavaScript owns the frame loop and the input.

1. Add a transparent overlay canvas above the fractal canvas, with its
   own WebGL 2 context.
2. Each frame, clear it to transparent and draw with
   `cui_gl_render(..., clear: false)`. CUI documents this mode for
   drawing over an existing scene.
3. Forward pointer, wheel, and key events from the viewport to CUI with
   `cui_input_*`. Stop an event from reaching the fractal only when CUI
   reported `cui_wants_mouse` or `cui_wants_keyboard` on the last frame.
4. Draw only when input arrives, when the statistics change, or while
   `cui_next_wakeup` asks for animation. The overlay must cost nothing
   while the user only pans.
5. Draw a footer row and one open popover at device pixel ratios 1 and 2.

Fallback: if the GL path fails, draw with the software renderer
(`cui_sw_render` with `cui_sw_set_incremental`) into a 2D overlay canvas,
and copy only the damage rectangle.

The spike passes when all of these hold in the browser pane at 1094 × 688
and in fullscreen:

- The fractal shows through every area that CUI leaves empty.
- Panning and wheel zoom on the fractal behave as on the baseline.
- Clicks on footer controls do not start a pan.
- The popover opens above the footer and closes on an outside click.
- Text and icons are sharp at both pixel ratios.
- A pan with the footer hidden shows no added frame time. The
  measurement compares median frame times against the baseline on the
  same camera and pan.

If the spike fails, stop and report the failing condition before
choosing another host.

## Phase 1: footer module in x2c

1. Create `footer-ui.x`. It holds the palette history from `footer.x`
   and the drawing code. Previous and next keep their current behavior:
   each history entry keeps its own settings, and a new entry copies the
   current one.
2. Replace the pad functions with one setter per knob. Rotation becomes
   the Phase knob's value.
3. Export a small interface to JavaScript:
   - `frame(width, height, ratio, time)`, plus the input forwarders.
   - Setters for the values the module shows: frames per second, zoom,
     iteration limit, zoom depth, and the ramp's colors and positions.
   - A queue of user actions for JavaScript to read after each frame:
     Home, fullscreen, zoom seek, Replay, rendering settings changed, and
     palette changed.
4. Keep palette generation in `palettes.js`. JavaScript passes the ramp
   colors in when the seed, stop count, or contrast changes.
5. Draw the ramp with the current saturation and brightness. Today a CSS
   filter does this to both the canvas and the ramp. The overlay is a
   separate canvas, so the ramp must apply the same arithmetic itself.

## Phase 2: still viewer integration

1. Replace `mountFooter` with a loader for the new module. The
   `changePalette` callback stays the same.
2. Route the zoom seek action to the code behind the existing
   `.zoom-slider` input and change handlers. Route Home and fullscreen
   to their existing handlers.
3. Reproduce the footer reveal timing. The footer opens when the mouse
   enters the bottom zone, closes 250 ms after the mouse leaves, and
   closes 2.2 s after touch input ends.
4. Remove the HTML footer, the stats readout, and the Tweaks button from
   `still.html`. Remove `footer.css`.
5. Keep saturation and brightness as the canvas CSS filter.

## Phase 3: info card and rendering settings

1. Build the info card and the pill from the mockup.
2. Store the three checkbox choices in `localStorage`. Wrap each read
   and write in `try`/`catch`, and default to frame rate only.
3. Show zoom in the compact form `2.4e6×`. The iterations label in the
   pill needs a decision (see open questions).
4. Move the rendering settings from the HTML `#panel` into a CUI popover
   or sheet opened by the Rendering button. Keep the same five settings,
   ranges, defaults, and help text.

## Phase 4: verification

1. Add an offscreen PNG check. It renders the footer, the open tray, the
   info card, and the pill variants at 1094 × 688 and 480 × 320, then
   compares them with reviewed reference images.
2. Update `tests/palette-profile-case.js` and
   `tests/palette-motion-case.js`. They select `.footer-zone`,
   `.frame-palette`, and `#home`. Drive them through `window` test hooks
   instead of DOM selectors.
3. Run the palette quality, motion, and profile checks. Palette images
   must match the baseline bit for bit.
4. Check the real browser pane at both canvas sizes: the embedded
   1094 × 688 frame and fullscreen.
5. Update `tools/verify-mandelbrot-palette.py`. Its permitted-change
   list will reject the new and removed files. Keep the pinned original
   comparison at `codex/mandelbrot-original-b7df347` unchanged.

## Risks

- **Accessibility.** CUI has no accessibility tree. The HTML footer has
  ARIA roles, labels, and value text that screen readers use today.
  Without a fix, those are lost. A small hidden DOM mirror could keep
  the labels and values.
- **Two drawing contexts.** The fractal canvas and the overlay draw
  independently. The overlay must not delay the fractal's frames.
- **Zoom slider look.** The stock slider has a large thumb and a solid
  track. The current track is thin and translucent. Matching the current
  look may need a slider option in x2cui instead of a new component.
- **Tray position.** At both sizes, the open tray covers the zoom
  slider. Either anchor the tray above the slider row or hide the
  slider while the tray is open.
- **Narrow frames.** The tray fits 480 points only with 34-point knobs.
  Narrower frames need two rows of knobs.
- **Browser support.** The still viewer already uses 64-bit WebAssembly
  through `web/wasm-cc`. The JavaScript-owned loop avoids JSPI. Safari
  and Firefox remain untested.

## Implementation decisions

The web viewer keeps a clipped HTML mirror for keyboard and screen-reader access. The pill uses “65,536 iter”. Opening the palette tray hides the zoom slider. The iteration selector is available only in test mode.

The active build verifier is now `tools/verify-mandelbrot-viewer.py`. It checks the new controls against a fresh build. The palette and original verifiers continue to check their historical builds.

## Original open questions

1. Is losing screen-reader support acceptable for this pass, or should
   the hidden DOM mirror be in scope?
2. What should the pill call iterations: "65,536 it", "65,536 iter", or
   the bare number?
3. Should the open tray cover the zoom slider or sit above it?

## Out of scope

- The Step knob and any palette generator change.
- Sampling, navigation, fades, and the numerical kernel.
- The legacy `viewer.x` and `index.html` viewer.
