// Check native scheduling against a single pass of the shared numerical kernel.
#include "../native/render.x"
#include <stdio.h>

static void _require(bool condition, const char *message) {
  if (condition) return;
  fprintf(stderr, "native-render: %s\n", message);
  exit(1);
}

static void _settle(Raster &r) {
  while (r.step)
    raster_batch(&r);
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

int main(int argc, char **argv) {
  _require(argc == 2, "expected an RGBA output path");
  Raster r = {0};
  _require(raster_palette(&r), "could not generate palette");
  double scale = home_scale(320, 240) / 16;
  Camera c = centered_camera(320, 240, -.738, .135, scale);
  _require(raster_view(&r, c), "could not set camera");
  while (r.step > 4)
    raster_batch(&r);
  for (int i = 0; i < 20; i++)
    raster_batch(&r);
  c.left += 7;
  c.top -= 3;
  _require(raster_view(&r, c), "could not set camera");
  c.left -= 3;
  c.top += 2;
  _require(raster_view(&r, c), "could not set camera");
  int retained = 0;
  for (int i = 0; i < c.width * c.height; i++)
    retained += r.exact[i];
  _require(retained > 0 && retained < c.width * c.height, "pan did not retain a partial view");
  _settle(r);
  // Reopen one fixed camera with a chosen palette for the browser comparison.
  c = centered_camera(320, 240, -.738, .135, scale);
  _require(raster_view(&r, c), "could not set camera");
  _settle(r);
  MapSettings *s = mandelbrot_footer_state();
  s->seed = 42;
  s->rotation = 90;
  s->stops = 6;
  s->cycles = 4;
  _require(raster_palette(&r), "could not generate palette");
  _require(r.step == 0, "recolor restarted sampling");
  File out = File.open(argv[1], "wb");
  _require(out.write_all(r.pixels, (size_t)c.width * c.height * sizeof *r.pixels), "could not write RGBA");
  _require(out.close() == 0, "could not close RGBA file");
  Camera deep = centered_camera(198, 131, -.552269972639047, .472756529840722, 0x1p-35);
  _require(raster_view(&r, deep), "could not set deep camera");
  _settle(r);
  raster_close(&r);
  puts("Matched single-pass samples after two interrupted pans and at deep zoom.");
  return 0;
}
