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
int view_frame(int w, int h, bool preserve_center) {
  if (!nav.zoom) nav = home_navigation();
  if (preserve_center) {
    // A resize needs a new pixel grid. Keep the shared coordinates so changing
    // the viewport and changing it back cannot accumulate rounding error.
    Navigation layout = nav;
    Camera camera = layout.camera(w, h);
    if (nav.zoom > nav.deep_zoom) {
      nav.deep_real = nav.real;
      nav.deep_imaginary = nav.imaginary;
      nav.deep_zoom = nav.zoom;
    }
    return raster.set_view(camera, settings, ramp);
  }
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
  source_count = raster.source_layers(layers, origin);
  for (int i = 0; i < source_count; i++) {
    SampleImage *layer = layers[i];
    if (layer == &origin) origin_index = i;
    else if (!layer.texture_id) layer.texture_id = ++texture_id;
    source_cameras[i] = layer.camera;
    descriptors[i] = describe(*layer);
  }
  source_cameras[source_count] = raster.camera;
  descriptors[source_count] = describe(origin);
  return source_count;
}

int view_project_layers(void) {
  Camera view = nav.camera(raster.camera.width, raster.camera.height);
  destination = view;
  LayerPlan plan = {0};
  for (int i = 0; i <= source_count; i++) {
    ProjectionLayer *layer = descriptors + i;
    Placement place = view.place(source_cameras[i], (int)layer.step, layer.sparse);
    if (!place.ratio && i == source_count) return 0;
    if (place.ratio) place.texture_transform((int)layer.step, layer.x, layer.y, layer.scale);
    layer.left = place.bounds.x;
    layer.top = place.bounds.y;
    layer.right = place.bounds.right;
    layer.bottom = place.bounds.bottom;
    if (i < source_count) plan.add(i, place);
  }
  plan.select((Bounds){0, 0, view.width, view.height});
  if (!plan.covered) return 0; // The software renderer can supply a new backdrop.
  int visible = 0;
  for (int i = 0; i < plan.count; i++) {
    int slot = plan.order[i];
    if (!plan.hidden[slot]) descriptors[visible++].order = slot;
  }
  return visible;
}

// During wheel input, sample the next three-viewport margin.
// Retain the preceding margins at their original positions through reversals.
int view_take_margin(void) {
  batch.count = 0;
  while (batch.count < JOBS_PER_BATCH && raster.take_surroundings(batch.jobs[batch.count], destination, true))
    batch.count++;
  return batch.count ? offsetof(RenderBatch, jobs) + batch.count * sizeof(RenderJob) : 0;
}
