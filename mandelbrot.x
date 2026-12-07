#include <math.h>
#include <stdbool.h>
#include <string.h>
#include "fractal.x"

enum { MANDELBROT_SETTLED_ITERATIONS = 16384 };

int mandelbrot_iteration_budget(double zoom_octaves) {
  // Keep the overview cheap and spend more on orbits as boundary detail fills the view.
  double depth = fmax(0, zoom_octaves);
  double limit = depth <= 12 ? 512 + 384 * depth : 5120 + 408 * (depth - 12);
  return (int)fmin(MANDELBROT_SETTLED_ITERATIONS, 512 * floor(limit / 512));
}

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

static void mandelbrot_row(float *samples, int width, double real, double imaginary,
                           double x_offset, double scale, int limit) {
  mandelbrot_row_orbits(samples, width, real, imaginary, x_offset, scale, limit, NULL, 0, false, NULL, 0);
}

const Fractal mandelbrot = {
  .sample_row = mandelbrot_row,
  .iteration_budget = mandelbrot_iteration_budget,
  .settled_iterations = MANDELBROT_SETTLED_ITERATIONS,
  .home_real = -0.5,
  .home_width = 4.0,
  .home_height = 3.0,
};

#ifdef MANDELBROT_WEB
// The sampling worker links the same numerical implementation as the viewer.
void mandelbrot_region(float *samples, double real, double imaginary, double scale,
                       int width, int height, int guard, int first, int last,
                       int left, int right, int iterations) {
  int stride = width + 2 * guard;
  double x_offset = -(width - 1) * 0.5 - guard;
  for (int row = first; row < last; row++) {
    double y_offset = (height - 1) * 0.5 + guard - row;
    mandelbrot_row(samples + (size_t)row * stride + left, right - left, real,
                   imaginary + y_offset * scale, x_offset + left, scale, iterations);
  }
}

void mandelbrot_grid_region(float *samples, double sample_x, double sample_y, double scale,
                            int stride, int width, int height, int iterations) {
  for (int row = 0; row < height; row++) {
    double imaginary = -(sample_y + row + 0.5) * scale;
    mandelbrot_row(samples + (size_t)row * stride, width, 0, imaginary,
                   sample_x + 0.5, scale, iterations);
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

void mandelbrot_orbit_grid_region(float *samples, MandelbrotOrbit *orbits,
                                  double sample_x, double sample_y, double scale,
                                  int stride, int width, int height, int iterations,
                                  bool keep, bool seeded) {
  for (int row = 0; row < height; row++) {
    double imaginary = -(sample_y + row + 0.5) * scale;
    float *values = samples + (size_t)row * stride;
    MandelbrotOrbit *states = orbits + (size_t)row * stride;
    int column = 0;
    while (column < width) {
      if (seeded && values[column] >= 0 && !states[column].at) {
        if (keep) states[column] = (MandelbrotOrbit){ .at = -2, .x = values[column] };
        column++;
        continue;
      }
      int first = column++;
      while (column < width && (!seeded || values[column] < 0 || states[column].at)) column++;
      mandelbrot_row_orbits(values + first, column - first, 0, imaginary,
                            sample_x + 0.5 + first, scale, iterations, states + first, 1, keep, NULL, 0);
    }
  }
}

// The remainder of a grid index, which may exceed the range of an integer.
static double lattice_phase(double index, int step) => index - step * floor(index / step);

// Samples a tile in passes. Each pass doubles the points of the one before, and
// `halvings` counts the doublings still to come. A pass with an even count
// samples the square lattice of step 2^(halvings/2). A pass with an odd count
// samples the next coarser lattice and the center of each of its squares, which
// makes a checkerboard. With `seeded`, the buffer holds the pass before this
// one, and this pass samples only the points that pass lacks. A tile sampled in
// seeded passes therefore costs the same as one pass.
void mandelbrot_lattice_region(float *samples, double sample_x, double sample_y, double scale,
                               int stride, int width, int height, int iterations,
                               int halvings, int seeded, MandelbrotOrbit *orbits) {
  enum { CHUNK = 1024 };
  float values[CHUNK];
  bool centered = halvings & 1;
  int step = 1 << (halvings + 1) / 2, half = step / 2;
  for (int row = 0; row < height; row++) {
    double y = sample_y + row;
    // The points to sample on this row lie `spacing` apart, starting at `offset`.
    int spacing = step, offset = 0;
    if (centered) {
      double phase = lattice_phase(y, step);
      if (phase == half) offset = half;
      else if (phase != 0 || seeded) continue;
    } else {
      if (lattice_phase(y, step) != 0) continue;
      if (seeded) {
        spacing = 2 * step;
        offset = lattice_phase(y, spacing) == 0 ? step : 0;
      }
    }
    double first = spacing * ceil((sample_x - offset) / spacing) + offset;
    double imaginary = -(y + 0.5) * scale;
    float *output = samples + (size_t)row * stride;
    for (double x = first; x < sample_x + width; x += (double)spacing * CHUNK) {
      int count = (int)fmin(CHUNK, ceil((sample_x + width - x) / spacing));
      // Scaling by a power of two is exact, so these are the points of the full grid.
      MandelbrotOrbit *states = orbits ? orbits + (size_t)row * stride + (int)(x - sample_x) : NULL;
      mandelbrot_row_orbits(values, count, 0, imaginary, (x + 0.5) / spacing, scale * spacing,
                            iterations, states, spacing, states != NULL, NULL, 0);
      for (int i = 0; i < count; i++) output[(int)(x - sample_x) + i * spacing] = values[i];
    }
  }
}

// Completes the square lattice of step `half` in a tile that holds a checkerboard:
// the lattice of step 2 * `half` and the centers of its squares. Each missing
// point takes the mean of its sampled neighbors above, below, left, and right.
// It takes "did not escape" if at least half of them did not.
static void checkerboard_fill(float *samples, double sample_x, double sample_y,
                              int columns, int rows, int half) {
  int step = 2 * half;
  int first_x = (int)(half * ceil(sample_x / half) - sample_x);
  int first_y = (int)(half * ceil(sample_y / half) - sample_y);
  for (int row = first_y; row < rows; row += half) {
    bool even_row = lattice_phase(sample_y + row, step) == 0;
    for (int column = first_x; column < columns; column += half) {
      bool even_column = lattice_phase(sample_x + column, step) == 0;
      if (even_row == even_column) continue;
      const int across[4] = { -half, half, 0, 0 }, down[4] = { 0, 0, -half, half };
      double sum = 0;
      int escaped = 0, inside = 0;
      for (int n = 0; n < 4; n++) {
        int x = column + across[n], y = row + down[n];
        if (x < 0 || x >= columns || y < 0 || y >= rows) continue;
        float value = samples[(size_t)y * columns + x];
        if (value < 0) inside++;
        else sum += value, escaped++;
      }
      samples[(size_t)row * columns + column] = escaped > inside ? (float)(sum / escaped) : -1;
    }
  }
}

// Fills the points that a pass left out, so a partly sampled tile draws as a
// smooth image. A checkerboard pass is first completed to a square lattice. Each
// remaining point is interpolated between the four nearest lattice samples, or
// takes the nearest one beside a point that did not escape.
void mandelbrot_lattice_fill(float *samples, double sample_x, double sample_y,
                             int columns, int rows, int halvings) {
  int step = 1 << (halvings + 1) / 2;
  if (halvings & 1) {
    step /= 2;
    checkerboard_fill(samples, sample_x, sample_y, columns, rows, step);
    if (step == 1) return;
  }
  int first_x = (int)(step * ceil(sample_x / step) - sample_x);
  int first_y = (int)(step * ceil(sample_y / step) - sample_y);
  int last_x = first_x + step * ((columns - 1 - first_x) / step);
  int last_y = first_y + step * ((rows - 1 - first_y) / step);
  if (first_x >= columns || first_y >= rows) return;
  for (int row = 0; row < rows; row++) {
    int above = first_y + step * (int)floor((double)(row - first_y) / step);
    int below = above + step;
    double v = (double)(row - above) / step;
    if (above < first_y) above = first_y, v = 1;
    if (below > last_y) below = last_y;
    if (above > last_y) above = last_y;
    if (below < first_y) below = first_y;
    for (int column = 0; column < columns; column++) {
      int left = first_x + step * (int)floor((double)(column - first_x) / step);
      if (row == above && column == left && left >= first_x) continue;
      int right = left + step;
      double u = (double)(column - left) / step;
      if (left < first_x) left = first_x, u = 1;
      if (right > last_x) right = last_x;
      if (left > last_x) left = last_x;
      if (right < first_x) right = first_x;
      float a = samples[(size_t)above * columns + left], b = samples[(size_t)above * columns + right];
      float c = samples[(size_t)below * columns + left], d = samples[(size_t)below * columns + right];
      float nearest = v < 0.5 ? (u < 0.5 ? a : b) : (u < 0.5 ? c : d);
      samples[(size_t)row * columns + column] = a < 0 || b < 0 || c < 0 || d < 0
        ? nearest
        : (float)((a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + d * u) * v);
    }
  }
}

void mandelbrot_refine_grid_region(float *samples, double sample_x, double sample_y, double scale,
                                   int stride, int width, int height, int iterations) {
  for (int row = 0; row < height; row++) {
    double imaginary = -(sample_y + row + 0.5) * scale;
    refine_escape_row(&mandelbrot, samples + (size_t)row * stride, width, 0, imaginary,
                      sample_x + 0.5, scale, iterations);
  }
}

#endif
