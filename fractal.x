// The numerical sampler supplies smooth escape counts and the camera bounds.
// A negative sample denotes a point that did not escape.
typedef struct Fractal {
  void (*sample_row)(float *samples, int width, double real, double imaginary,
                     double x_offset, double scale, int iterations);
  int (*iteration_budget)(double zoom_octaves);
  int settled_iterations;
  double home_real, home_imaginary, home_width, home_height;
} Fractal;

void refine_escape_row(const Fractal *fractal, float *samples, int width,
                        double real, double imaginary, double x_offset, double scale, int iterations) {
  int column = 0;
  while (column < width) {
    if (samples[column] >= 0) {
      column++;
      continue;
    }
    int first = column++;
    while (column < width && samples[column] < 0) column++;
    fractal->sample_row(samples + first, column - first, real, imaginary,
                        x_offset + first, scale, iterations);
  }
}
