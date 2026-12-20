// Check native scheduling against a single pass of the shared numerical kernel.
import "x2cui" with Offscreen, Ui;
#include "../canvas.x"
#include "../palette-generator.x"
#include "../native/workers.x"
#include "../native/resume.x"
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static void _require(bool condition, const char *message) {
  if (condition) return;
  fprintf(stderr, "native-render: %s\n", message);
  exit(1);
}

static void _check_canvas(ColorRamp &ramp) {
  Offscreen screen = auto Offscreen.open(320, 240);
  Ui ui = screen.ui();
  ui.set_viewport(320, 240, 2);
  for (int i = 0; i < 3; i++) {
    screen.begin();
    viewer_canvas(ui, (cui_vec2){320, 240}, 1, ramp, NULL, NULL);
    screen.end();
  }
  // Use the same monotonic clock for input and drawing, including the idle interval.
  footer_proximity(239, 240, true, false, true, 1);
  footer_reveal_at(ui, 1);
  _require(fabs(footer_reveal_at(ui, 1.09) - .875) < .001, "footer entry curve");
  footer_hide(1.09, false);
  _require(footer_reveal_at(ui, 1.33) == 1, "footer hid before the hover delay");
  footer_reveal_at(ui, 1.35);
  float leaving = footer_reveal_at(ui, 1.42);
  _require(fabs(leaving - .875) < .001, "footer exit curve");
  footer_proximity(239, 240, true, false, true, 1.42);
  _require(footer_reveal_at(ui, 1.42) == leaving, "reversing the footer jumped");
  footer_keyboard(true, 1.5);
  _require(!footer_hide(1.5, false), "focused footer scheduled a hide");
  footer_keyboard(false, 1.5);
  cui_set_reduced_motion(ui, true);
  _require(footer_reveal_at(ui, 1.76) == 0, "reduced motion kept the closing animation");
  _require((footer_proximity(239, 240, false, true, false, 2) & REVEAL_TOUCH) != 0,
           "first touch activated the closed row");
  footer_hide(2, true);
  _require(footer_reveal_at(ui, 4.19) == 1 && footer_reveal_at(ui, 4.21) == 0, "touch hide delay");
  CanvasGesture g = {0};
  _require(g.down(ui, 1, 2, 230, 640, 480, true, true, 5) == POINTER_FOOTER, "toolbar padding routed to plot");
  _require(g.down(ui, 2, 80, 100, 640, 480, false, false, 5) == POINTER_NONE, "second contact stole footer drag");
  _require(g.up(2, false, 5) == POINTER_NONE, "unrelated release ended footer drag");
  _require(g.motion(ui, 1, 80, 100, true, true, true, 5) == POINTER_FOOTER, "footer lost drag over plot");
  _require(g.up(1, true, 5) == POINTER_FOOTER, "footer lost release");
  _require(g.down(ui, 1, 80, 100, 640, 480, false, true, 6) == POINTER_PLOT, "plot press was lost");
  _require(g.motion(ui, 1, 95.5, 230, false, true, true, 6) == POINTER_PLOT, "crossing the toolbar released the drag");
  _require(g.move.from.x == 160 && g.move.to.x == 191 && g.move.to.y == 460, "drag anchor or density");
  _require(g.down(ui, 2, 145.5, 230, 640, 480, false, false, 6) == POINTER_PLOT, "second contact lost over toolbar");
  _require(g.down(ui, 3, 150, 100, 640, 480, false, false, 6) == POINTER_NONE, "third contact replaced a pinch contact");
  _require(g.motion(ui, 2, 195.5, 230, false, false, true, 6) == POINTER_PLOT, "pinch move was lost");
  _require(g.move.from.x == 241 && g.move.to.x == 291 && g.move.factor == 2, "pinch center or ratio");
  _require(g.up(1, false, 6) == POINTER_PLOT && g.motion(ui, 2, 197.5, 232, false, false, true, 6) == POINTER_PLOT,
           "surviving contact lost after first release");
  _require(g.move.from.x == 391 && g.move.to.x == 395 && g.move.factor == 1, "pinch to pan jumped");
  _require(g.up(2, false, 6) == POINTER_PLOT && g.motion(ui, 2, 100, 100, false, false, true, 6) == POINTER_NONE,
           "released contact moved the view");
}

static void _settle(Raster &r) {
  while (r.step)
    r.batch();
  Camera c = r.camera;
  int count = c.width * c.height;
  float *expected = malloc(count * sizeof *expected);
  _require(expected != NULL, "could not allocate reference samples");
  defer free(expected);
  mandelbrot_strided_region(expected, c.left + c.offset_x, c.top + c.offset_y, c.scale, 1, c.width,
                            c.height, DETAIL_LIMIT);
  for (int i = 0; i < count; i++)
    _require(r.exact[i] && r.samples[i] == expected[i], "sample differs from single pass");
}

// Exercise the native sampling pool and collect late batches after a camera change.
static void _check_workers(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  NativeWorkers workers = {0};
  _require(workers.open(), "could not allocate refinement workers");
  defer workers.close();
  Camera a = centered_camera(320, 240, -.738, .135, home_scale(320, 240) / 16);
  Camera b = a;
  b.left += 8;
  Camera c = centered_camera(320, 240, -.738, .135, a.scale * 1.44);
  Camera path[] = {a, b, c, b, a};
  for (int i = 0; i < 5; i++) {
    _require(r.set_view(path[i], s, ramp), "could not open worker view");
    if (!i) {
      workers.poll(r, MOTION_WORKERS);
      int expected = workers.capacity < MOTION_WORKERS ? workers.capacity : MOTION_WORKERS;
      _require(workers.active == expected, "moving view exceeded or underfilled its worker limit");
    }
    while (r.step || workers.active) {
      workers.poll(r, workers.capacity);
      usleep(100);
    }
    _settle(r);
    printf("Native requested %zu sample points at path position %d.\n", r.points, i);
    if (i == 1) {
      _require(!r.points, "pan resampled the prepared margin");
      _require(r.work.x >= r.work.right || r.work.y >= r.work.bottom,
               "pan repainted the exact overlap");
    }
    if (i >= 3) _require(!r.points, "return to a complete view issued work");
  }
  _require(r.set_view(centered_camera(321, 241, -.5, 0, .02), s, ramp), "resize failed");
  workers.poll(r, workers.capacity);
  _require(workers.active >= (workers.capacity == 1 ? 1 : 2), "missing parallel work");
  _require(r.set_view(c, s, ramp), "could not cancel resize");
  while (workers.active) workers.poll(r, MOTION_WORKERS);
  _require(!r.step && !r.points, "late workers replaced the cached view");
  _settle(r);
  Camera coast = centered_camera(320, 240, -1.8, .05, home_scale(320, 240) / 8);
  _require(r.set_view(coast, s, ramp), "could not open margin fixture");
  while (r.step || workers.active) workers.poll(r, workers.capacity);
  Camera outward = centered_camera(320, 240, (coast.left + 160) * coast.scale,
                                   -(coast.top + 120) * coast.scale, coast.scale * 1.44);
  _require(r.set_view(outward, s, ramp), "could not project the margin");
  for (int y = 0; y < 240; y++) for (int x = 0; x < 320; x++) {
    if (x >= 15 && x < 305 && y >= 15 && y < 225) continue;
    int i = y * 320 + x;
    _require((r.pixels[i].r || r.pixels[i].g || r.pixels[i].b) && !r.exact[i], "margin was missing or marked exact");
  }
  _settle(r);
}

// This exterior point escapes after the preview cutoff. Near the precision
// limit its entire neighborhood escapes, so any black border is spurious.
static void _check_deep_backdrop(const MapSettings &s, const ColorRamp &ramp) {
  int w = 96, h = 64;
  double real = .250001, imaginary = 0;
  Camera origin = centered_camera(w, h, real, imaginary, 0);
  Raster r = {0};
  defer r.close();
  // Start cold, then pan and reverse zooms without receiving any new jobs.
  const double scales[] = {1, 1, 2, 4, 2, 1};
  for (int frame = 0; frame < 6; frame++) {
    Camera c = centered_camera(w, h, real, imaginary, origin.scale * scales[frame]);
    if (frame) c.left += w / 3;
    _require(r.set_view(c, s, ramp), "could not open deep exterior");
    r.present(frame + 1, .5);
    float samples[96 * 64];
    mandelbrot_strided_region(samples, c.left + c.offset_x, c.top + c.offset_y,
                              c.scale, 1, w, h, DETAIL_LIMIT);
    for (int i = 0; i < w * h; i++) {
      _require(samples[i] > PREVIEW_LIMIT, "deep exterior fixture changed");
      cui_color p = r.shown()[i];
      _require(p.a == 255 && (p.r || p.g || p.b), "unfinished orbit flashed black");
    }
    if (!frame) _settle(r);
  }
  Camera interior = centered_camera(w, h, -.5, 0, origin.scale);
  _require(r.set_view(interior, s, ramp), "could not open interior");
  r.present(7, .5);
  for (int i = 0; i < w * h; i++) {
    cui_color p = r.shown()[i];
    _require(p.a == 255 && !(p.r || p.g || p.b), "backdrop smoothing colored a solid interior");
  }
}

static void _check_interrupted_preview(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera c = centered_camera(96, 64, .250001, 0, 1e-14);
  _require(r.set_view(c, s, ramp), "could not start deep preview");
  while (r.step == PREVIEW_STEP) r.batch();
  _require(r.previews[0].colors && r.previews[0].camera.same_view(c), "missing full-depth coarse grid");

  Camera next = centered_camera(96, 64, .250001, 0, c.scale * .8);
  _require(r.set_view(next, s, ramp), "could not interrupt deep preview");
  while (r.limit == PREVIEW_LIMIT) r.batch();
  _require(r.previews[0].colors && r.previews[0].camera.same_view(c), "empty pass discarded the last colored grid");
}

static void _check_projection_sampling(void) {
  Sampling identity = projection_sampling(1, 1, 7, 3, false, true, true);
  _require(!identity.level && identity.phases == INTERPOLATION_PHASES && !identity.smoothing, "1:1 sampling");
  Sampling outward = projection_sampling(1.125, 1, 7, 3, false, true, true);
  _require(!outward.level && outward.phases == SIX_TAP_PHASES && outward.smoothing == .5, "small outward motion");
  Sampling sparse = projection_sampling(1.125, 1, 7, 3, true, true, true);
  Sampling still = projection_sampling(1.125, 1, 7, 3, false, true, false);
  _require(sparse.phases == INTERPOLATION_PHASES && still.phases == INTERPOLATION_PHASES &&
           still.smoothing > outward.smoothing, "sparse and still interpolation");
  Sampling reduced = projection_sampling(2, 1, 7, 3, false, true, true);
  _require(reduced.level == 1 && reduced.width == 1 && reduced.phases == INTERPOLATION_PHASES, "first reduced level");
  Sampling narrow = projection_sampling(32, 1, 1, 5, false, true, true);
  _require(narrow.level == 3 && narrow.width == 4 && narrow.phases == AREA_FILTER, "last level of an odd grid");
  Sampling coarse = projection_sampling(12, 4, 7, 3, false, true, true);
  Sampling base = projection_sampling(3, 1, 7, 3, false, false, true);
  _require(!coarse.level && coarse.phases == AREA_FILTER && !coarse.smoothing &&
           !base.level && base.phases == AREA_FILTER, "area filtering without reduced levels");
}

static void _check_minification(void) {
  Camera src = {.width = 32, .height = 32, .scale = 1};
  cui_color stripes[32 * 32], result[4 * 4] = {0};
  for (int i = 0; i < 32 * 32; i++) stripes[i] = i % 2 ? CUI_RGB(0xffffff) : CUI_RGB(0);
  SampleImage image = {.camera = src, .step = 1, .colors = stripes};
  Camera dst = {.width = 4, .height = 4, .left = 1, .top = 1, .scale = 4};
  image.project(dst, result, NULL);
  for (int i = 0; i < 16; i++)
    _require(result[i].r == 128 && result[i].a == 255, "fine stripes aliased when zooming out");
}

// Four-pixel bands retain contrast during a small reduction. Alternating
// pixels exceed the destination's Nyquist limit and must lose contrast.
static void _check_outward_detail(const MapSettings &settings, const ColorRamp &ramp) {
  enum { W = 64, H = 32 };
  Camera src = {.width = W, .height = H, .scale = .001};
  Raster r = {0};
  defer r.close();
  _require(r.set_view(src, settings, ramp), "could not open outward detail fixture");
  _settle(r);
  unsigned char band[] = {0, 128, 255, 128};
  for (int i = 0; i < W * H; i++)
    r.pixels[i] = r.display[i] = (cui_color){band[i % 4], i % 2 ? 0 : 255, 37, 255};
  r.present(0, .5);
  Camera dst = src;
  dst.scale *= 1.125;
  _require(r.set_view(dst, settings, ramp), "could not reduce stripe fixture");
  cui_color peak = r.pixels[8 * W + 16];
  _require(peak.r >= 227 && peak.r <= 235, "four-pixel bands lost contrast on zoom-out");
  _require(peak.g >= 132 && peak.g <= 148, "alternating pixels aliased on zoom-out");
  for (int y = 0; y < 28; y++) for (int x = 0; x < 56; x++) {
    cui_color p = r.pixels[y * W + x];
    _require(p.b == 37 && p.a == 255, "zoom-out changed a flat channel");
  }
}

static void _check_magnification(void) {
  Camera src = {.width = 8, .height = 4, .scale = 1};
  cui_color stripes[32], result[12] = {0};
  for (int i = 0; i < 32; i++) stripes[i] = i % 2 ? CUI_RGB(0xffffff) : CUI_RGB(0);
  SampleImage image = {.camera = src, .step = 1, .colors = stripes};
  Camera dst = {.width = 6, .height = 2, .left = 2, .top = 2, .scale = .5};
  image.project(dst, result, NULL);
  // At 2x, the two sample positions average opposite stripes at any phase.
  for (int i = 0; i < 12; i++)
    _require(result[i].r == 128 && result[i].a == 255, "magnified stripe flickered");
  // At a 6% scale change, keep a dark stripe distinct. At a quarter-cell
  // offset, damp the same stripe by the same fraction of its linear contrast.
  for (int direction = -1; direction <= 1; direction += 2) {
    dst.scale = 1 + direction * .06;
    dst.left = 2 / dst.scale;
    image.project(dst, result, NULL);
    int center = result[0].r;
    _require(center >= 20 && center <= 36, "small zoom lost stripe contrast");
    dst.left = 2.25 / dst.scale;
    image.project(dst, result, NULL);
    _require(abs(2 * result[0].r - center - 128) <= 2, "small zoom filter changed strength between sample centers");
  }
  dst.scale = 1;
  dst.left = dst.top = 0;
  image.project(dst, result, NULL);
  for (int i = 0; i < 12; i++)
    _require(result[i].r == (i % 2 ? 255 : 0), "aligned stripe lost contrast");
}

// A prepared margin must survive cancellation and paint exterior coordinates
// from the wider grid without extending any exterior color into the overlap.
static void _check_coverage_edge(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera c = centered_camera(192, 128, -1.6, .8, home_scale(192, 128) / 32);
  _require(r.set_view(c, s, ramp), "could not open coverage fixture");
  _settle(r);
  while (!r.margin.colors) r.batch();
  for (int i = 0; i < c.width * c.height; i++) r.pixels[i] = CUI_RGB(0xffffff);
  int step = r.margin.step, cols = (r.margin.camera.width + step - 1) / step;
  for (int i = 0; i < cols * ((r.margin.camera.height + step - 1) / step); i++)
    r.margin.colors[i] = CUI_RGB(0x0000ff);
  Camera wider = centered_camera(192, 128, -1.6, .8, c.scale * 1.5);
  _require(r.set_view(wider, s, ramp), "could not expose the cached edge");
  cui_color *row = r.display + 64 * 192;
  _require(!row[0].r && row[0].b == 255 && row[96].r == 255, "lost sampled exterior or central detail");
  for (int x = 0; x < 192; x++) _require(row[x].r == 0 || row[x].r == 255, "margin color leaked inside the sharp image");
  _settle(r);
  RenderJob late;
  _require(r.next(late) && late.kind == MARGIN_JOB, "missing new margin work");
  _require(r.set_view(c, s, ramp) && !r.accept(late), "stale margin worker replaced the cache");
}

static void _check_early_margin(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera c = centered_camera(192, 128, -.2187530563, .7717757571, home_scale(192, 128) / 487941);
  _require(r.set_view(c, s, ramp), "could not open interrupted view");
  RenderJob job = {0};
  while (r.next(job) && job.kind != SURROUND_JOB) { job.run(); r.accept(job); }
  _require(r.step && job.kind == SURROUND_JOB, "margin waited for full detail");
  Camera wider = centered_camera(192, 128, -.2187530563, .7717757571, c.scale * 2);
  _require(r.set_view(wider, s, ramp), "could not interrupt margin sampling");
  job.run();
  _require(r.accept(job), "camera motion discarded valid surrounding samples");
  while (!r.surroundings.colors && r.step) r.batch();
  _require(r.step && r.surroundings.colors && r.surroundings.camera.scale == c.scale,
           "original surrounding grid failed to finish during refinement");
  _require(r.set_view(c, s, ramp) && r.covered, "reversal lost the sampled margin");
}

// A sparse pass must leave its underlay in the draw list. Equal-pitch
// grids retain publication order, and offscreen grids never claim a slot.
static void _check_layer_plan(void) {
  Camera view = {.left = 0x1p52, .top = -0x1p52, .scale = 0x1p-50, .width = 32, .height = 24};
  Camera part = view;
  part.left += 4;
  part.top += 3;
  part.width = 8;
  part.height = 6;
  Placement placed = view.place(part, 1, false);
  _require(placed.aligned && placed.x0 == -4 && placed.y0 == -3, "lost aligned source offset");
  _require(placed.bounds.x == 4 && placed.bounds.right == 12 && placed.bounds.y == 3 &&
           placed.bounds.bottom == 9, "wrong deep layer bounds");
  double x, y, scale;
  placed.texture_transform(1, x, y, scale);
  _require(x == 4 && y == 3 && scale == 1, "texture and software placement disagree");

  Camera offscreen = part;
  offscreen.left += 64;
  LayerPlan plan = {0};
  plan.add(0, view.place(view, 4, false));
  plan.add(1, view.place(part, 1, false));
  plan.add(2, view.place(view, 2, true));
  plan.add(3, placed);
  plan.add(4, view.place(offscreen, 1, false));
  plan.select((Bounds){0, 0, 32, 24});
  _require(plan.covered && plan.count == 4, "wrong visible extent");
  _require(plan.order[0] == 0 && plan.order[1] == 2 && plan.order[2] == 1 &&
           plan.order[3] == 3, "wrong layer priority");
  _require(!plan.hidden[0] && !plan.hidden[2] && plan.hidden[1] && !plan.hidden[3],
           "sparse grid hid its underlay or older duplicate survived");
}

static void _check_coarse_interpolation(void) {
  Camera c = {.width = 24, .height = 8, .scale = 1};
  cui_color colors[] = {CUI_RGB(0), CUI_RGB(0xffffff), CUI_RGB(0)};
  cui_color result[24 * 8] = {0};
  SampleImage image = {.camera = c, .step = 8, .colors = colors};
  image.project(c, result, NULL);
  _require(result[0].r == 0 && result[4].r == 128 && result[8].r == 255,
           "coarse preview shifted or softened its sample centers");
}

static void _check_pan_grid(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera c = centered_camera(131, 95, -.553, .556, home_scale(131, 95) / 2600);
  Camera previous = {0};
  cui_color pixels[131 * 95];
  for (int frame = 0; frame < 3; frame++) {
    _require(r.set_view(c, s, ramp), "could not pan the unfinished grid");
    while (r.step >= PREVIEW_STEP) r.batch();
    Camera grid = r.previews[0].camera;
    _require(r.previews[0].colors && !fmod(grid.left, PREVIEW_STEP) && !fmod(grid.top, PREVIEW_STEP),
             "pan shifted the world positions of the preview samples");
    if (frame) {
      int dx = (int)(c.left - previous.left), dy = (int)(c.top - previous.top);
      for (int y = 32; y < c.height - 32; y++) for (int x = 32; x < c.width - 32; x++)
        _require(!memcmp(r.pixels + y * c.width + x, pixels + (y + dy) * c.width + x + dx,
                         sizeof *pixels), "coarse color flickered at the same world coordinate");
    }
    memcpy(pixels, r.pixels, sizeof pixels);
    previous = c;
    c.left += frame ? -7 : 7;
    c.top += frame ? 3 : -3;
  }
}

// A missing red sample contributes zero coverage. Its blue underlay must
// remain visible through the interpolation without a black fringe.
static void _check_sparse_edge(void) {
  Camera src = {.width = 12, .height = 4, .scale = 1};
  cui_color colors[] = {CUI_RGB(0xff0000), {0}, {0}};
  SampleImage sparse = {.camera = src, .step = 4, .colors = colors, .sparse = true};
  cui_color row[12];
  for (int i = 0; i < 12; i++) row[i] = CUI_RGB(0x0000ff);
  Camera dst = {.width = 12, .height = 1, .scale = 1};
  sparse.project(dst, row, NULL);
  _require(row[2].r > 0 && row[2].b > 0 && row[2].r + row[2].b == 255, "missing sample produced a hard edge");
  _require(!row[10].r && row[10].b == 255, "empty coverage replaced valid color");
  // A 12-pixel output footprint also straddles the missing samples.
  Camera reduced = {.width = 1, .height = 1, .scale = 12, .left = .25};
  row[0] = CUI_RGB(0x0000ff);
  sparse.project(reduced, row, NULL);
  _require(row[0].r > 0 && row[0].b > 0 && row[0].r + row[0].b == 255, "reduced sparse edge lost coverage");
}

static void _check_reduced_history(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera src = {.width = 65, .height = 49, .scale = 1};
  _require(r.set_view(src, s, ramp), "could not open odd-sized history fixture");
  _settle(r);
  // A four-cell footprint spans two black and two white stripes, at any phase.
  for (int y = 0; y < src.height; y++) for (int x = 0; x < src.width; x++)
    r.pixels[y * src.width + x] = x % 2 ? CUI_RGB(0xffffff) : CUI_RGB(0);
  Camera dst = {.width = 11, .height = 9, .left = 1, .top = 1, .scale = 4};
  _require(r.set_view(dst, s, ramp), "could not reduce history");
  for (int i = 0; i < dst.width * dst.height; i++)
    _require(r.pixels[i].r == 128 && !r.exact[i], "reduced history aliased or became exact");
  MapSettings dark = s;
  dark.brightness = 0;
  r.recolor(dark, ramp);
  for (int i = 0; i < dst.width * dst.height; i++)
    _require(!r.pixels[i].r && !r.pixels[i].g && !r.pixels[i].b, "recolor reused old reduced colors");
}

// Hold a red vertical bar at one world position. Zoom out by two, so the bar
// moves from column 12 to column 6. The uncovered right half stays blue.
static void _check_motion_fade(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Camera src = {.width = 32, .height = 16, .scale = .001};
  _require(r.set_view(src, s, ramp), "could not start opacity fixture");
  _settle(r);
  for (int i = 0; i < 512; i++)
    r.pixels[i] = r.display[i] = i % 32 == 12 ? CUI_RGB(0xff0000) : CUI_RGB(0);
  r.present(0, .5);
  Camera dst = src;
  dst.scale *= 2;
  _require(r.set_view(dst, s, ramp), "could not zoom opacity fixture");
  for (int i = 0; i < 512; i++) r.pixels[i] = r.display[i] = CUI_RGB(0x0000ff);
  r.present(1, .5);
  _require(r.shown()[6].r == 102 && r.shown()[6].b == 153, "wrong initial motion opacity");
  _require(!r.shown()[12].r && r.shown()[20].b == 255, "motion trail or unpainted edge");
  _require(!r.pixels[6].r && !r.display[6].r, "opacity changed the refinement source");
  r.present(1.030, .5);
  _require(r.shown()[6].r == 51, "wrong midpoint of motion fade");
  r.present(1.061, .5);
  _require(!r.motion.active && r.shown()[6].b == 255, "motion history survived its deadline");
  _require(r.set_view(src, s, ramp), "could not return to cached grid");
  r.present(1.070, .5);
  _require(!r.motion.active && r.shown()[12].r == 255, "exact cache return was blurred");
  _require(r.set_view(dst, s, ramp), "could not repeat zoom");
  r.present(1.080, 0);
  _require(!r.motion.active && r.shown() == r.display, "disabled fade retained history");
}

static void _check_transitions(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  Navigation nav = home_navigation();
  nav.seek(-.738, .135, 16);
  const int w = 320, h = 240;
  _require(nav.frame(r, w, h, s, ramp), "could not start transition fixture");
  size_t frame_bytes = (size_t)w * h * sizeof(cui_color);
  cui_color *initial = malloc(frame_bytes);
  _require(initial != NULL, "could not allocate first-frame fixture");
  defer free(initial);
  memcpy(initial, r.pixels, frame_bytes);
  r.batch();
  _require(r.outstanding == 0 && r.tile > 0 && r.tile < r.tile_count, "expected a partial grid");
  r.present(0, 0);
  _require(memcmp(initial, r.display, frame_bytes) == 0, "partial grid exposed isolated samples");
  _settle(r);
  Camera origin = r.camera;
  size_t bytes = (size_t)w * h * sizeof(cui_color);
  cui_color *direct = malloc(bytes);
  _require(direct != NULL, "could not allocate projection fixture");
  defer free(direct);
  for (int i = 1; i <= 8; i++) {
    nav.seek(-.738, .135, 16 * pow(1.2, i * .4));
    _require(nav.frame(r, w, h, s, ramp), "could not project zoom");
  }
  Camera target = r.camera;
  memcpy(direct, r.pixels, bytes);
  _require(r.set_view(origin, s, ramp) && r.set_view(target, s, ramp), "could not replay zoom");
  _require(memcmp(direct, r.pixels, bytes) == 0, "wheel steps resampled previous projections");
  while (r.step >= 4) r.batch();
  for (int y = 1; y < h; y += 2) for (int x = 1; x < w; x += 2) {
    int i = y * w + x;
    _require(memcmp(direct + i, r.pixels + i, sizeof(cui_color)) == 0, "coarse grid erased finer detail");
  }
  _settle(r);
  // Begin a second zoom, publish a coarse pass and interrupt its visible fade.
  r.present(7, 0);
  Camera fading = r.camera;
  fading.scale *= .9;
  _require(r.set_view(fading, s, ramp), "could not start fade fixture");
  r.present(8, .5);
  while (r.limit == PREVIEW_LIMIT) r.batch();
  r.present(8.01, .5);
  _require(r.fading, "expected a visible fade");
  memcpy(direct, r.display, bytes);
  fading.left += 1;
  _require(r.set_view(fading, s, ramp), "could not pan during fade");
  for (int y = 0; y < h; y++)
    _require(!memcmp(r.display + y * w, direct + y * w + 1, (w - 1) * sizeof *direct),
             "pan jumped to the unfinished fade target");
}

// Save the displayed planes along a gesture with all worker replies held.
static void _write_motion(const char *path, const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  File out = File.open(path, "wb");
  Navigation nav = home_navigation();
  double views[][3] = {{-.519, .477, 32}, {-.519, .477, 17}, {-.49, .48, 17}, {-1.6, .8, 8}};
  for (int i = 0; i < 4; i++) {
    nav.seek(views[i][0], views[i][1], views[i][2]);
    _require(nav.frame(r, 320, 240, s, ramp), "could not open motion fixture");
    if (!i) { _settle(r); while (!r.detail_margin.colors) r.batch(); }
    r.present(i, 0);
    if (i) _require(out.write_all(r.display, 320 * 240 * sizeof *r.display), "could not write motion fixture");
  }
  _require(out.close() == 0, "could not close motion fixture");
}

// Project one independent grid as an oracle for the region it covers.
static void _preview_reference(const Camera &view, SampleImage image, cui_color *pixels) {
  image.project(view, pixels, NULL);
}

static void _until_step(Raster &r, int step) {
  RenderBatch batch;
  while (r.step != step) {
    _require(r.take(batch), "refinement stopped before the requested pass");
    batch.run();
    r.receive(batch);
  }
}

static void _two_wheels(const char *path, const MapSettings &s, const ColorRamp &ramp) {
  enum { W = 320, H = 240 };
  File out = File.open(path, "wb");
  // Stop after the 16-, 4- or 2-pixel grid. The last case also exercises two
  // world spacings less than one eighth of an octave apart.
  int passes[] = {8, 2, 1};
  for (int direction = -1; direction <= 1; direction += 2) for (int j = 0; j < 3; j++) {
    int pass = passes[j];
    Raster r = {0};
    defer r.close();
    Navigation nav = home_navigation();
    nav.seek(-.5468087837409003, .5534959793891939, 538424.9067286028);
    _require(nav.frame(r, W, H, s, ramp), "could not start two-wheel case");
    _until_step(r, 1);
    _require(r.previews[0].step == 2, "missing two-pixel source");
    double octaves = direction * (pass == 1 ? .025 : .375);
    nav.scroll(W, H, W / 2, H / 2, octaves);
    Navigation last = nav;
    last.scroll(W, H, W / 2, H / 2, octaves);
    Camera final = last.camera(W, H);
    cui_color *fine = calloc(W * H, sizeof *fine), *margin = calloc(W * H, sizeof *margin);
    _require(fine && margin, "could not allocate wheel references");
    defer free(fine);
    defer free(margin);
    _preview_reference(final, r.previews[0], fine);

    _require(nav.frame(r, W, H, s, ramp), "first wheel failed");
    _until_step(r, pass);
    if (pass == 1 || (direction < 0 && pass == 2)) {
      _require(r.previews[0].step == 2 * pass, "missing newer source");
      _preview_reference(final, r.previews[0], margin);
    }
    _require(last.frame(r, W, H, s, ramp), "second wheel failed");
    r.present(2, 0);
    bool newer_finer = direction > 0 && pass == 1;
    int overlap = 0, exposed = 0;
    for (int i = 0; i < W * H; i++) {
      if (fine[i].a) {
        overlap++;
        cui_color best = newer_finer && margin[i].a ? margin[i] : fine[i];
        _require(!memcmp(r.display + i, &best, sizeof best), "second wheel lost finer overlapping pixels");
      } else if (margin[i].a) {
        exposed++;
        _require(!memcmp(r.display + i, margin + i, sizeof *margin), "second wheel lost newer margin pixels");
      }
    }
    _require(overlap > W * H / 4, "insufficient overlapping coverage");
    if (direction < 0 && pass == 2) _require(exposed > W * H / 8, "insufficient margin coverage");
    _require(out.write_all(r.display, W * H * sizeof *r.display), "could not write two-wheel fixture");
    // Reverse during motion, then sample the same camera at the midpoint and
    // after the fade. The Wasm test uses the same clock for byte comparison.
    r.present(2, .5);
    last.scroll(W, H, W / 2, H / 2, -.5 * octaves);
    _require(last.frame(r, W, H, s, ramp), "could not reverse wheel fixture");
    double times[] = {2.1, 2.13, 2.161};
    for (int k = 0; k < 3; k++) {
      r.present(times[k], .5);
      _require(r.motion.active == (k < 2), "wrong motion fade lifetime");
      _require(out.write_all(r.shown(), W * H * sizeof *r.display), "could not write timed motion fixture");
    }
  }
  // Both hosts start at a complete grid, zoom out, then reverse before
  // refinement. Compare the filtered pixels and the motion-aligned blend.
  Raster r = {0};
  defer r.close();
  Navigation nav = home_navigation();
  nav.seek(-.5468087837409003, .5534959793891939, 538424.9067286028);
  _require(nav.frame(r, W, H, s, ramp), "could not open dense wheel fixture");
  _settle(r);
  r.present(0, .5);
  double turns[] = {-.16, .08};
  for (int i = 0; i < 2; i++) {
    nav.scroll(W, H, W / 2, H / 2, turns[i]);
    _require(nav.frame(r, W, H, s, ramp), "dense wheel projection failed");
    r.present(i + 1, .5);
    _require(out.write_all(r.shown(), W * H * sizeof *r.display), "could not write dense wheel fixture");
  }
  _require(out.close() == 0, "could not close two-wheel fixture");
}

// Emit each requested ramp as RGBA bytes followed by binary32 stop positions.
static int _write_palette_stops(void) {
  MapSettings settings = {0};
  ColorRamp ramp = {0};
  int fields;
  while ((fields = scanf("%u %u %u", &settings.seed, &settings.stops, &settings.contrast)) == 3) {
    _require(ramp.generate(settings), "could not generate requested palette");
    size_t count = ramp.count;
    _require(fwrite(ramp.colors, sizeof ramp.colors[0], count, stdout) == count, "could not write stop colors");
    _require(fwrite(ramp.positions, sizeof ramp.positions[0], count, stdout) == count, "could not write positions");
  }
  return fields == EOF && !ferror(stdin) && !fflush(stdout) ? 0 : 1;
}

static void _check_resume(void) {
  Navigation nav = home_navigation();
  const char *fixture = "--resume-view=-0.75,0.2,50,-0.742,0.216,500,1,3;"
                        "7,90,4,2,100,100,100;4294967295,359,24,10,56,75,120;98,0,2,1,50,150,80;";
  _require(resume_view(nav, fixture), "could not load restart argument");
  nav.real = -.743643887037151;
  nav.deep_zoom = 0x1p42;
  char argument[RESUME_SIZE];
  save_view(nav, argument);
  Navigation restored = home_navigation();
  _require(resume_view(restored, argument), "could not reload saved view");
  _require(restored.real == nav.real && restored.imaginary == .2 && restored.zoom == 50 &&
           restored.deep_real == -.742 && restored.deep_imaginary == .216 && restored.deep_zoom == 0x1p42,
           "restart changed camera or depth anchor");
  MapSettings *s = mandelbrot_footer_state();
  _require(s.index == 1 && s.seed == 4294967295u && s.rotation == 359 && s.stops == 24 &&
           s.cycles == 10 && s.saturation == 56 && s.contrast == 75 && s.brightness == 120,
           "restart changed selected palette");
  mandelbrot_footer_step(-1);
  _require(mandelbrot_footer_state().seed == 7, "lost previous palette");
  mandelbrot_footer_step(1);
  mandelbrot_footer_step(1);
  _require(mandelbrot_footer_state().seed == 98, "lost next palette");
  const char *invalid[] = {
    "--resume-view=nan,0,1,0,0,1,0,1;0,0,2,1,0,0,0;",
    "--resume-view=0,0,1,0,0,0,0,1;0,0,2,1,0,0,0;",
    "--resume-view=0,0,1,0,0,1,1,1;0,0,2,1,0,0,0;",
    "--resume-view=0,0,1,0,0,1,0,1;4294967296,0,2,1,0,0,0;",
    "--resume-view=0,0,1,0,0,1,0,2;0,0,2,1,0,0,0;1,0,25,1,0,0,0;",
    "--resume-view=0,0,1,0,0,1,0,1;0,0,2,1,0,0,201;",
    "--resume-view=0,0,1,0,0,1,0,1;0,0,2,1,0,0,0;x",
  };
  for (size_t i = 0; i < sizeof invalid / sizeof *invalid; i++)
    _require(!resume_view(restored, invalid[i]), "accepted invalid view");
  argument[strlen(argument) - 1] = 0;
  _require(!resume_view(restored, argument) && restored.real == nav.real &&
           mandelbrot_footer_state().seed == 98, "invalid restart changed state");

  for (unsigned i = 0; i < RESUME_MAPS; i++) {
    mandelbrot_footer_step(1);
    mandelbrot_footer_state().seed = 4294967295u - i;
  }
  mandelbrot_footer_step(-1);
  unsigned seed = mandelbrot_footer_state().seed;
  save_view(restored, argument);
  _require(resume_view(restored, argument) && mandelbrot_footer_state().seed == seed &&
           mandelbrot_footer_state().index == RESUME_MAPS - 2, "long history lost selection");
  mandelbrot_footer_step(1);
  _require(mandelbrot_footer_state().seed == seed - 1, "long history lost next palette");
}

int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "--palette-stops")) return _write_palette_stops();
  _require(argc >= 2 && argc <= 7, "expected native render output and optional filtered, home, motion, two-wheel and dial fixtures");
  Raster r = {0};
  defer r.close();
  MapSettings s = {.stops = DEFAULT_STOPS, .cycles = DEFAULT_CYCLES, .saturation = 100,
                   .brightness = 100, .contrast = 100};
  ColorRamp ramp = {0};
  _require(ramp.generate(s), "could not generate palette");
  _check_canvas(ramp);
  _check_workers(s, ramp);
  _check_deep_backdrop(s, ramp);
  _check_interrupted_preview(s, ramp);
  _check_projection_sampling();
  _check_minification();
  _check_outward_detail(s, ramp);
  _check_magnification();
  _check_layer_plan();
  _check_coarse_interpolation();
  _check_early_margin(s, ramp);
  _check_reduced_history(s, ramp);
  _check_coverage_edge(s, ramp);
  _check_sparse_edge();
  _check_pan_grid(s, ramp);
  _check_transitions(s, ramp);
  _check_motion_fade(s, ramp);
  double scale = home_scale(320, 240) / 16;
  Camera c = centered_camera(320, 240, -.738, .135, scale);
  _require(r.set_view(c, s, ramp), "could not set camera");
  while (r.step > 4)
    r.batch();
  for (int i = 0; i < 20; i++)
    r.batch();
  c.left += 7;
  c.top -= 3;
  _require(r.set_view(c, s, ramp), "could not set camera");
  c.left -= 3;
  c.top += 2;
  _require(r.set_view(c, s, ramp), "could not set camera");
  int retained = 0;
  for (int i = 0; i < c.width * c.height; i++)
    retained += r.exact[i];
  _require(retained > 0 && retained < c.width * c.height, "pan did not retain a partial view");
  _settle(r);
  // Reopen one fixed camera with a chosen palette for the browser comparison.
  c = centered_camera(320, 240, -.738, .135, scale);
  _require(r.set_view(c, s, ramp), "could not set camera");
  _settle(r);
  s.seed = 42;
  s.rotation = 90;
  s.stops = 6;
  s.cycles = 4;
  _require(ramp.generate(s), "could not generate palette");
  r.recolor(s, ramp);
  _require(r.step == 0, "recolor restarted sampling");
  _write_rgba(r, argv[1]);
  if (argc >= 3) {
    s.saturation = 50;
    s.brightness = 120;
    r.recolor(s, ramp);
    _write_rgba(r, argv[2]);
  }
  if (argc >= 7) {
    File out = File.open(argv[6], "wb");
    int values[][2] = {{100,120}, {50,120}, {200,120}, {200,0}, {0,200}, {100,100}};
    for (int i = 0; i < 6; i++) {
      s.saturation = values[i][0];
      s.brightness = values[i][1];
      r.recolor(s, ramp);
      _require(out.write_all(r.pixels, 320 * 240 * sizeof *r.pixels), "could not write dial fixture");
    }
    _require(out.close() == 0, "could not close dial fixture");
  }
  Camera deep = centered_camera(198, 131, -.552269972639047, .472756529840722, 0x1p-35);
  _require(r.set_view(deep, s, ramp), "could not set deep camera");
  _settle(r);
  if (argc >= 4) {
    MapSettings preset = {.seed = DEFAULT_SEED, .rotation = DEFAULT_ROTATION, .stops = DEFAULT_STOPS,
                          .cycles = DEFAULT_CYCLES, .saturation = DEFAULT_SATURATION,
                          .contrast = DEFAULT_CONTRAST, .brightness = DEFAULT_BRIGHTNESS};
    _require(ramp.generate(preset), "could not generate default palette");
    _require(r.set_view(centered_camera(321, 241, -.5, 0, home_scale(321, 241)), preset, ramp), "could not set home camera");
    _settle(r);
    _write_rgba(r, argv[3]);
    if (argc >= 6) _two_wheels(argv[5], preset, ramp);
    if (argc >= 5) _write_motion(argv[4], preset, ramp);
  }
  _check_resume();
  puts("Matched single-pass samples after two interrupted pans and at deep zoom.");
  return 0;
}

static void _write_rgba(const Raster &r, const char *path) {
  File out = File.open(path, "wb");
  size_t size = (size_t)r.camera.width * r.camera.height * sizeof *r.pixels;
  _require(out.write_all(r.pixels, size), "could not write RGBA");
  _require(out.close() == 0, "could not close RGBA file");
}
