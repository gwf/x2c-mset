// One instance owns the raster. Each worker instance uses only the job buffer.
#include "../navigation.x"

static Raster raster;
static Navigation nav;
static Camera pointer_origin;
static MapSettings settings;
static ColorRamp ramp;
static IndexedPalette indexed;
static RenderBatch batch;
static unsigned texture_id;

void view_seek(double real, double imaginary, double zoom) {
  if (!nav.zoom) nav = home_navigation();
  nav.seek(real, imaginary, zoom);
}
int view_frame(int w, int h) {
  if (!nav.zoom) nav = home_navigation();
  return nav.frame(raster, w, h, settings, ramp);
}
void view_begin_move(void) { pointer_origin = nav.camera(raster.camera.width, raster.camera.height); }
void view_move(double x, double y, double to_x, double to_y, double factor) {
  nav.move(pointer_origin, x, y, to_x, to_y, factor);
}
void view_scroll(double x, double y, double octaves) {
  nav.scroll(raster.camera.width, raster.camera.height, x, y, octaves);
}
void view_depth(double value) { nav.depth(value, nav.max_zoom(raster.camera.width, raster.camera.height)); }
double view_zoom(void) => nav.zoom;
double view_real(void) => nav.zoom == 1 ? -.5 : nav.real;
double view_imaginary(void) => nav.zoom == 1 ? 0 : nav.imaginary;
double view_slider(void) => log(nav.zoom) / log(nav.max_zoom(raster.camera.width, raster.camera.height));

cui_color *view_colors(void) => ramp.colors;
float *view_positions(void) => ramp.positions;
void view_palette(int count, int rotation, int cycles, int saturation, int brightness) {
  ramp.indexed = &indexed;
  ramp.count = count;
  settings = (MapSettings){.rotation = rotation, .cycles = cycles, .saturation = saturation, .brightness = brightness};
  raster.recolor(settings, ramp);
}
void view_adjust(int saturation, int brightness) {
  settings.saturation = saturation;
  settings.brightness = brightness;
}
void view_apply_adjustment(void) {
  update_color_table(settings, ramp);
  raster.adjust_filters(settings, ramp);
}
const uint16_t *view_color_keys(void) => raster.step ? NULL : raster.keys;
int view_table_rows(void) => (FIRST_COLOR + ramp.count * SEGMENT_COLORS + 255) / 256;
const cui_color *view_color_table(void) {
  update_color_table(settings, ramp);
  return indexed.adjusted;
}

const cui_color *view_pixels(void) => raster.shown();
int view_present(double now, double duration) { return raster.present(now, duration); }
int view_fading(void) => raster.fading || raster.motion.active;
int view_step(void) => raster.step;
int view_covered(void) => raster.covered;
int view_preview_ready(void) => raster.limit == DETAIL_LIMIT || !raster.step;
int view_points(void) => (int)raster.points;
RenderBatch *view_jobs(void) => &batch;
int view_take(void) {
  if (!raster.take(batch)) return 0;
  return offsetof(RenderBatch, jobs) + batch.count * sizeof(RenderJob);
}
void view_run(void) { batch.run(); }
int view_accept(void) {
  int step = raster.step, limit = raster.limit;
  raster.receive(batch);
  return step != raster.step || limit != raster.limit;
}

typedef struct ProjectionLayer {
  double pixels, cols, rows, x, y, scale, step, left, top, right, bottom, sparse, id, order;
} ProjectionLayer;
enum { MAX_LAYERS = 8 + MAX_PREVIEWS };
static ProjectionLayer descriptors[MAX_LAYERS + 1]; // Last row is the displayed camera, outside the source stack.
static Camera source_cameras[MAX_LAYERS + 1], destination;
static int source_count, origin_index;

ProjectionLayer *view_layer_data(void) => descriptors;
int view_origin_layer(void) => origin_index;
unsigned view_publication(void) => raster.publication;
int view_motion_opacity(double elapsed) => motion_opacity(elapsed);
float *view_phases(double width, int dense, int six) => projection_phases(width, dense, six);

static ProjectionLayer describe(const SampleImage &layer) {
  int step = layer.step;
  return (ProjectionLayer){.pixels = (uintptr_t)layer.colors,
      .cols = (layer.camera.width + step - 1) / step, .rows = (layer.camera.height + step - 1) / step,
      .step = step, .sparse = layer.sparse, .id = layer.texture_id};
}

int view_cache_layers(void) {
  source_count = 0;
  origin_index = -1;
  if (!raster.pixels) return 0;
  SampleImage origin = {raster.camera, 1, raster.samples, raster.pixels};
  SampleImage *layers[MAX_LAYERS];
  int count = raster.source_layers(raster.camera, layers, &origin);
  for (int i = 0; i < count; i++) {
    SampleImage *layer = layers[i];
    if (!layer->colors) continue;

    if (layer == &origin) origin_index = source_count;
    else if (!layer->texture_id) layer->texture_id = ++texture_id;
    source_cameras[source_count] = layer->camera;
    descriptors[source_count++] = describe(*layer);
  }
  source_cameras[source_count] = raster.camera;
  descriptors[source_count] = describe(origin);
  return source_count;
}

int view_project_layers(void) {
  Camera view = nav.camera(raster.camera.width, raster.camera.height);
  destination = view;
  int order[MAX_LAYERS];
  double spacing[MAX_LAYERS];
  int first = -1;
  for (int i = 0; i <= source_count; i++) {
    Camera src = source_cameras[i];
    ProjectionLayer *layer = descriptors + i;
    // Compute the source sample at destination pixel zero first, as in the
    // software projector. Subtract deep world coordinates before converting to GPU floats.
    double ratio = view.scale / src.scale;
    double dx = fma(view.left, ratio, -src.left) + view.offset_x*ratio - src.offset_x;
    double dy = fma(view.top, ratio, -src.top) + view.offset_y*ratio - src.offset_y;
    layer->x = .5 - (dx + .5*layer->step)/ratio;
    layer->y = .5 - (dy + .5*layer->step)/ratio;
    layer->scale = layer->step/ratio;
    layer->left = fmax(0, ceil((-.5 - dx)/ratio));
    layer->top = fmax(0, ceil((-.5 - dy)/ratio));
    layer->right = fmin(view.width, ceil((src.width - .5 - dx)/ratio));
    layer->bottom = fmin(view.height, ceil((src.height - .5 - dy)/ratio));
    if (i == source_count) break;
    spacing[i] = src.sample_spacing(view, (int)layer->step);
    int j = i;
    while (j && spacing[order[j-1]] < spacing[i]) { order[j] = order[j-1]; j--; }
    order[j] = i;
  }
  for (int i = 0; i < source_count; i++) {
    descriptors[i].order = order[i];
    ProjectionLayer *layer = descriptors + order[i];
    if (!layer->sparse && layer->left == 0 && layer->top == 0 &&
        layer->right == view.width && layer->bottom == view.height) first = i;
  }
  return first;
}

// During wheel input, sample the next three-viewport margin.
// Retain the preceding margins at their original positions through reversals.
int view_take_margin(void) {
  batch.count = 0;
  while (batch.count < JOBS_PER_BATCH && raster.take_surroundings(batch.jobs[batch.count], destination, true))
    batch.count++;
  return batch.count ? offsetof(RenderBatch, jobs) + batch.count * sizeof(RenderJob) : 0;
}
