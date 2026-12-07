// Check native scheduling against a single pass of the shared numerical kernel.
#include "../native/render.x"
#include <assert.h>
#include <stdio.h>

static void settle(Raster *r) {
  while (r->step)
    raster_batch(r);
  Camera c = r->camera;
  int count = c.width * c.height;
  float *expected = malloc(count * sizeof *expected);
  assert(expected);
  mandelbrot_strided_region(expected, c.left + c.offset_x, c.top + c.offset_y, c.scale, 1, c.width,
                            c.height, DETAIL_LIMIT);
  for (int i = 0; i < count; i++)
    assert(r->exact[i] && r->samples[i] == expected[i]);
  free(expected);
}

int main(int argc, char **argv) {
  assert(argc == 2);
  Raster r = {0};
  assert(raster_palette(&r));
  double scale = home_scale(320, 240) / 16;
  Camera c = centered_camera(320, 240, -.738, .135, scale);
  assert(raster_view(&r, c));
  while (r.step > 4)
    raster_batch(&r);
  for (int i = 0; i < 20; i++)
    raster_batch(&r);
  c.left += 7;
  c.top -= 3;
  assert(raster_view(&r, c));
  c.left -= 3;
  c.top += 2;
  assert(raster_view(&r, c));
  int retained = 0;
  for (int i = 0; i < c.width * c.height; i++)
    retained += r.exact[i];
  assert(retained > 0 && retained < c.width * c.height);
  settle(&r);
  // Reopen one fixed camera with a chosen palette for the browser comparison.
  c = centered_camera(320, 240, -.738, .135, scale);
  assert(raster_view(&r, c));
  settle(&r);
  MapSettings *s = mandelbrot_footer_state();
  s->seed = 42;
  s->rotation = 90;
  s->stops = 6;
  s->cycles = 4;
  assert(raster_palette(&r));
  assert(r.step == 0);
  FILE *out = fopen(argv[1], "wb");
  assert(out &&
         fwrite(r.pixels, sizeof *r.pixels, c.width * c.height, out) == (size_t)c.width * c.height);
  assert(fclose(out) == 0);
  Camera deep = centered_camera(198, 131, -.552269972639047, .472756529840722, 0x1p-35);
  assert(raster_view(&r, deep));
  settle(&r);
  raster_close(&r);
  puts("Matched single-pass samples after two interrupted pans and at deep zoom.");
  return 0;
}
