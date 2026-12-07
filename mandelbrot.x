#include <math.h>
#include <stdbool.h>
#include <string.h>

static double smooth_escape(int iteration, double radius_squared) =>
  iteration + 1 - log2(log(radius_squared) / log(4));

// One iteration must wait for the one before it, so a single orbit leaves most of
// the processor idle. This row iterates four points side by side, eight iterations
// at a time, and gives the same samples as iterating each point alone.
//
// Points in the main cardioid or the period-two bulb do not escape. Their
// boundaries are left to the ordinary iteration. An orbit that returns to an
// earlier value repeats forever, so it cannot escape. Each lane compares against
// one remembered value and remembers a later one at each doubling.
enum { LANES = 4, BURST = 8 };
// at is the last completed iteration, zero for a missing checkpoint, or
// negative for a terminal sample. Escaped samples keep their color value in x.
typedef struct MandelbrotOrbit {
  double at, x, y, earlier_x, earlier_y;
} MandelbrotOrbit;

static void mandelbrot_row_orbits(float *samples, int width, double real, double imaginary,
                                 double x_offset, double scale, int limit,
                                 MandelbrotOrbit *orbits, int orbit_stride, bool keep,
                                 const unsigned short *columns, int column_origin) {
  double c[LANES] = {0}, x[LANES] = {0}, y[LANES] = {0}, earlier_x[LANES] = {0}, earlier_y[LANES] = {0};
  int iteration[LANES] = {0}, remember_at[LANES] = {0}, pixel[LANES] = {0};
  bool live[LANES] = {0};
  double imaginary_squared = imaginary * imaginary;
  int next = 0;
  for (;;) {
    int active = 0;
    for (int k = 0; k < LANES; k++) {
      while (!live[k] && next < width) {
        int p = next++;
        MandelbrotOrbit *orbit = orbits ? orbits + (size_t)(columns ? columns[p] - column_origin : p) * orbit_stride : NULL;
        if (orbit && orbit->at < 0) {
          samples[p] = orbit->at == -1 ? -1 : (float)orbit->x;
          continue;
        }
        double point = real + (x_offset + (columns ? columns[p] - column_origin : p)) * scale;
        if (orbit && orbit->at > 0 && orbit->at <= limit) {
          unsigned at = (unsigned)orbit->at;
          if (at == limit) {
            samples[p] = -1;
            continue;
          }
          c[k] = point; x[k] = orbit->x; y[k] = orbit->y;
          earlier_x[k] = orbit->earlier_x; earlier_y[k] = orbit->earlier_y;
          iteration[k] = (int)at; remember_at[k] = 1u << (32 - __builtin_clz(at));
          pixel[k] = p; live[k] = true;
          continue;
        }
        double offset = point - 0.25;
        double q = offset * offset + imaginary_squared;
        double bulb = point + 1;
        if (q * (q + offset) < 0.25 * imaginary_squared - 1e-14 ||
            bulb * bulb + imaginary_squared < 0.0625 - 1e-14) {
          samples[p] = -1;
          if (keep) orbit->at = -1;
          continue;
        }
        c[k] = point; x[k] = 0; y[k] = 0; earlier_x[k] = 0; earlier_y[k] = 0;
        iteration[k] = 0; remember_at[k] = 8; pixel[k] = p; live[k] = true;
      }
      active += live[k];
    }
    if (!active) return;
    double x0 = x[0], x1 = x[1], x2 = x[2], x3 = x[3];
    double y0 = y[0], y1 = y[1], y2 = y[2], y3 = y[3];
    double c0 = c[0], c1 = c[1], c2 = c[2], c3 = c[3];
    for (int i = 0; i < BURST; i++) {
      double n0 = x0 * x0 - y0 * y0 + c0, n1 = x1 * x1 - y1 * y1 + c1;
      double n2 = x2 * x2 - y2 * y2 + c2, n3 = x3 * x3 - y3 * y3 + c3;
      y0 = 2 * x0 * y0 + imaginary; y1 = 2 * x1 * y1 + imaginary;
      y2 = 2 * x2 * y2 + imaginary; y3 = 2 * x3 * y3 + imaginary;
      x0 = n0; x1 = n1; x2 = n2; x3 = n3;
    }
    double after_x[LANES] = { x0, x1, x2, x3 }, after_y[LANES] = { y0, y1, y2, y3 };
    for (int k = 0; k < LANES; k++) {
      if (!live[k]) continue;
      int p = pixel[k];
      MandelbrotOrbit *orbit = keep ? orbits + (size_t)(columns ? columns[p] - column_origin : p) * orbit_stride : NULL;
      double radius_squared = after_x[k] * after_x[k] + after_y[k] * after_y[k];
      if (!(radius_squared <= 4)) {
        // The orbit escaped during this burst. Repeat the burst to find the iteration.
        double px = x[k], py = y[k];
        int count = iteration[k];
        for (int i = 0; i < BURST; i++) {
          double next_x = px * px - py * py + c[k];
          py = 2 * px * py + imaginary;
          px = next_x;
          radius_squared = px * px + py * py;
          count++;
          if (radius_squared > 4) break;
        }
        samples[p] = count <= limit ? fmax(0, smooth_escape(count, radius_squared)) : -1;
        if (orbit) *orbit = (MandelbrotOrbit){ .at = count <= limit ? -2 : 0, .x = samples[p] };
        live[k] = false;
        continue;
      }
      x[k] = after_x[k];
      y[k] = after_y[k];
      iteration[k] += BURST;
      if (x[k] == earlier_x[k] && y[k] == earlier_y[k]) {
        samples[p] = -1;
        if (orbit) orbit->at = iteration[k] <= limit ? -1 : 0;
        live[k] = false;
        continue;
      }
      if (iteration[k] == remember_at[k]) {
        earlier_x[k] = x[k];
        earlier_y[k] = y[k];
        remember_at[k] *= 2;
      }
      if (iteration[k] >= limit) {
        samples[p] = -1;
        if (orbit) *orbit = iteration[k] == limit
          ? (MandelbrotOrbit){ iteration[k], x[k], y[k], earlier_x[k], earlier_y[k] }
          : (MandelbrotOrbit){0};
        live[k] = false;
      }
    }
  }
}

// The progressive viewer supplies the actual first sample center. Powers of
// two in the sampling stride keep every pass on the same full-resolution grid.
static void strided_orbits(float *samples, MandelbrotOrbit *states, double first_x, double first_y,
                           double scale, int step, int width, int height, int iterations) {
  for (int row = 0; row < height; row++) {
    size_t start = (size_t)row * width;
    double imaginary = -(first_y + row * (double)step) * scale;
    mandelbrot_row_orbits(samples + start, width, 0, imaginary, first_x / step, scale * step,
                          iterations, states ? states + start : NULL, 1, states != NULL, NULL, 0);
  }
}

void mandelbrot_strided_region(float *samples, double first_x, double first_y, double scale,
                               int step, int width, int height, int iterations) {
  strided_orbits(samples, NULL, first_x, first_y, scale, step, width, height, iterations);
}

// The detail waves can visit different indices after a limit increase. Keep
// states at their tile coordinates, even though the job returns packed samples.
static void selected_orbits(float *samples, MandelbrotOrbit *states, const unsigned short *indices,
                            int count, double first_x, double first_y, double scale, int width, int iterations) {
  for (int i = 0; i < count;) {
    int begin = i, row = indices[i] / width, row_start = row * width;
    do { i++; } while (i < count && indices[i] < row_start + width);
    mandelbrot_row_orbits(samples + begin, i - begin, 0, -(first_y + row) * scale, first_x, scale,
                          iterations, states ? states + row_start : NULL, 1, states != NULL, indices + begin, row_start);
  }
}

void mandelbrot_selected_region(float *samples, const unsigned short *indices, int count,
                                double first_x, double first_y, double scale, int width, int iterations) {
  selected_orbits(samples, NULL, indices, count, first_x, first_y, scale, width, iterations);
}

void mandelbrot_checkpoint_region(float *samples, MandelbrotOrbit *states, const unsigned short *indices,
                                  int count, double first_x, double first_y, double scale,
                                  int step, int width, int height, int iterations) {
  if (indices) selected_orbits(samples, states, indices, count, first_x, first_y, scale, width, iterations);
  else strided_orbits(samples, states, first_x, first_y, scale, step, width, height, iterations);
}
