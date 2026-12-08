// Check native scheduling against a single pass of the shared numerical kernel.
#include "../native/palette.x"
#include "../native/workers.x"
#include <stdio.h>
#include <unistd.h>

static void _require(bool condition, const char *message) {
  if (condition) return;
  fprintf(stderr, "native-render: %s\n", message);
  exit(1);
}

static void _settle(Raster &r, const MapSettings &s, const ColorRamp &ramp) {
  while (r.step)
    r.batch(s, ramp);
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

// Exercise the same six asynchronous slots used by the macOS frame loop.
static void _check_workers(const MapSettings &s, const ColorRamp &ramp) {
  Raster r = {0};
  defer r.close();
  NativeWorkers workers = {0};
  defer workers.close();
  Camera a = centered_camera(320, 240, -.738, .135, home_scale(320, 240) / 16);
  Camera b = a;
  b.left += 8;
  Camera c = centered_camera(320, 240, -.738, .135, a.scale * 1.44);
  Camera path[] = {a, b, c, b, a};
  for (int i = 0; i < 5; i++) {
    _require(r.set_view(path[i], s, ramp), "could not open worker view");
    while (r.step || workers.active) {
      workers.poll(r, s, ramp, false);
      usleep(100);
    }
    _settle(r, s, ramp);
    printf("Native requested %zu sample points at path position %d.\n", r.points, i);
    if (i == 1) _require(r.points >= 8 * 240 && r.points < 2048, "pan resampled the overlap");
    if (i >= 3) _require(!r.points, "return to a complete view issued work");
  }
  _require(r.set_view(centered_camera(321, 241, -.5, 0, .02), s, ramp), "resize failed");
  workers.poll(r, s, ramp, false);
  _require(workers.active > 1, "missing parallel work");
  _require(r.set_view(c, s, ramp), "could not cancel resize");
  while (workers.active) workers.poll(r, s, ramp, false);
  _require(!r.step && !r.points, "late workers replaced the cached view");
  _settle(r, s, ramp);
  Camera coast = centered_camera(320, 240, -1.8, .05, home_scale(320, 240) / 8);
  _require(r.set_view(coast, s, ramp), "could not open margin fixture");
  while (r.step || workers.active) workers.poll(r, s, ramp, false);
  Camera outward = centered_camera(320, 240, (coast.left + 160) * coast.scale,
                                   -(coast.top + 120) * coast.scale, coast.scale * 1.44);
  _require(r.set_view(outward, s, ramp), "could not project the margin");
  for (int y = 0; y < 240; y++) for (int x = 0; x < 320; x++) {
    if (x >= 15 && x < 305 && y >= 15 && y < 225) continue;
    int i = y * 320 + x;
    _require(r.samples[i] >= 0 && !r.exact[i], "margin was missing or marked exact");
  }
  _settle(r, s, ramp);
}

int main(int argc, char **argv) {
  _require(argc >= 2 && argc <= 4, "expected paths for the render and optionally its filtered and home views");
  Raster r = {0};
  defer r.close();
  MapSettings s = {.stops = DEFAULT_STOPS, .cycles = DEFAULT_CYCLES, .saturation = 100,
                   .brightness = 100, .contrast = 100};
  ColorRamp ramp = {0};
  _require(ramp.generate(s), "could not generate palette");
  _check_workers(s, ramp);
  double scale = home_scale(320, 240) / 16;
  Camera c = centered_camera(320, 240, -.738, .135, scale);
  _require(r.set_view(c, s, ramp), "could not set camera");
  while (r.step > 4)
    r.batch(s, ramp);
  for (int i = 0; i < 20; i++)
    r.batch(s, ramp);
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
  _settle(r, s, ramp);
  // Reopen one fixed camera with a chosen palette for the browser comparison.
  c = centered_camera(320, 240, -.738, .135, scale);
  _require(r.set_view(c, s, ramp), "could not set camera");
  _settle(r, s, ramp);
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
  Camera deep = centered_camera(198, 131, -.552269972639047, .472756529840722, 0x1p-35);
  _require(r.set_view(deep, s, ramp), "could not set deep camera");
  _settle(r, s, ramp);
  if (argc == 4) {
    MapSettings preset = {.seed = DEFAULT_SEED, .rotation = DEFAULT_ROTATION, .stops = DEFAULT_STOPS,
                          .cycles = DEFAULT_CYCLES, .saturation = DEFAULT_SATURATION,
                          .contrast = DEFAULT_CONTRAST, .brightness = DEFAULT_BRIGHTNESS};
    _require(ramp.generate(preset), "could not generate default palette");
    _require(r.set_view(centered_camera(321, 241, -.5, 0, home_scale(321, 241)), preset, ramp), "could not set home camera");
    _settle(r, preset, ramp);
    _write_rgba(r, argv[3]);
  }
  puts("Matched single-pass samples after two interrupted pans and at deep zoom.");
  return 0;
}

static void _write_rgba(const Raster &r, const char *path) {
  File out = File.open(path, "wb");
  size_t size = (size_t)r.camera.width * r.camera.height * sizeof *r.pixels;
  _require(out.write_all(r.pixels, size), "could not write RGBA");
  _require(out.close() == 0, "could not close RGBA file");
}
