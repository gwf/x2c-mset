// One instance owns the raster. Each worker instance uses only the job buffer.
#include "../navigation.x"
#include "../palette-generator.x"
#ifdef MSET_GPU
#include "../gpu-projection.x"
#endif

static Raster raster;
static Navigation nav;
static MapSettings settings;
static ColorRamp ramp;
static IndexedPalette indexed;
static RenderBatch batch;
#ifdef MSET_GPU
static GpuProjectionPlan gpu_layers;
#endif

// An incoming link can place the center between pixels on this display.
// Keep that point for sharing while native and Wasm both navigate the snapped grid.
typedef struct ViewPoint {
  double real, imaginary, zoom;
} ViewPoint;
static ViewPoint shared_center, grid_center;

static ViewPoint current_center(void) {
  if (grid_center.zoom && nav.zoom == grid_center.zoom &&
      nav.real == grid_center.real && nav.imaginary == grid_center.imaginary)
    return shared_center;
  return (ViewPoint){nav.real, nav.imaginary, nav.zoom};
}

void view_seek(double real, double imaginary, double zoom) {
  if (!nav.zoom) nav = home_navigation();
  grid_center.zoom = 0;
  nav.seek(real, imaginary, zoom);
}
int view_frame(int w, int h, bool resizing) {
  if (!nav.zoom) nav = home_navigation();
  if (resizing) {
    shared_center = current_center();
    nav.seek(shared_center.real, shared_center.imaginary, shared_center.zoom);
  }
  Camera camera = nav.camera(w, h);
  if (resizing) grid_center = (ViewPoint){nav.real, nav.imaginary, nav.zoom};
  return raster.set_view(camera, settings, ramp);
}
void view_begin_move(void) { nav.begin_move(raster.camera.width, raster.camera.height); }
void view_move(double x, double y, double to_x, double to_y, double factor) {
  nav.move_from_start(x, y, to_x, to_y, factor);
}
void view_scroll(double x, double y, double octaves) {
  nav.scroll(raster.camera.width, raster.camera.height, x, y, octaves);
}
void view_depth(double value) { nav.depth(value, nav.max_zoom(raster.camera.width, raster.camera.height)); }
double view_zoom(void) => current_center().zoom;
double view_real(void) => nav.zoom == 1 ? -.5 : current_center().real;
double view_imaginary(void) => nav.zoom == 1 ? 0 : current_center().imaginary;
double view_slider(void) => log(nav.zoom) / log(nav.max_zoom(raster.camera.width, raster.camera.height));

cui_color *view_colors(void) => ramp.colors;
float *view_positions(void) => ramp.positions;
bool view_palette(unsigned seed, int rotation, int stops, int cycles, int saturation, int contrast, int brightness) {
  MapSettings next = {.seed = seed, .rotation = rotation, .stops = stops, .cycles = cycles,
                      .saturation = saturation, .contrast = contrast, .brightness = brightness};
  bool changed = !ramp.count || seed != settings.seed || stops != settings.stops || contrast != settings.contrast;
  if (changed && !ramp.generate(next)) return false;
  settings = next;
  ramp.indexed = &indexed;
  raster.recolor(settings, ramp);
  return true;
}
void view_adjust(int saturation, int brightness) {
  settings.saturation = saturation;
  settings.brightness = brightness;
}
void view_apply_adjustment(void) {
  ramp.adjust_index(settings);
  raster.adjust_filters(settings, ramp);
}
const uint16_t *view_color_keys(void) => raster.step ? NULL : raster.keys;
int view_table_rows(void) => ramp.index_rows();
const cui_color *view_color_table(void) {
  ramp.adjust_index(settings);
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
  double pixels, cols, rows, x, y, scale, step, left, top, right, bottom, sparse, id, order, level, phases;
} ProjectionLayer;
static ProjectionLayer descriptors[MAX_LAYERS + 1]; // Last row is the displayed camera, outside the source stack.
static Sampling filters[MAX_LAYERS];
static Camera source_cameras[MAX_LAYERS + 1], destination;
static int source_count, origin_index;

ProjectionLayer *view_layer_data(void) => descriptors;
int view_origin_layer(void) => origin_index;
unsigned view_publication(void) => raster.publication;
int view_motion_opacity(double elapsed) => motion_opacity(elapsed);
float *view_phases(int slot) {
  static PhaseTable coefficients;
  filters[slot].fill_phases(coefficients);
  return &coefficients.weights[0][0][0];
}

static ProjectionLayer _describe(const SampleImage &layer) {
  int step = layer.step;
  return (ProjectionLayer){.pixels = (uintptr_t)layer.colors,
      .cols = (layer.camera.width + step - 1) / step, .rows = (layer.camera.height + step - 1) / step,
      .step = step, .sparse = layer.sparse, .id = layer.texture_id};
}

int view_cache_layers(void) {
  source_count = 0;
  origin_index = -1;
  if (!raster.pixels) return 0;
  if (!raster.step && !raster.texture_id) raster.texture_id = next_texture_id();
  SampleImage origin = {raster.camera, 1, raster.samples, raster.pixels, .texture_id = raster.texture_id};
  SampleSources layers;
  source_count = raster.source_layers(layers, origin);
  for (int i = 0; i < source_count; i++) {
    SampleImage *layer = layers[i];
    if (layer == &origin) origin_index = i;
    else if (!layer.texture_id) layer.texture_id = next_texture_id();
    source_cameras[i] = layer.camera;
    descriptors[i] = _describe(*layer);
  }
  source_cameras[source_count] = raster.camera;
  descriptors[source_count] = _describe(origin);
  return source_count;
}

static Sampling _select_filter(ProjectionLayer &layer, double ratio) {
  // The fast path always projects a retained grid during camera motion.
  Sampling filter = projection_sampling(ratio, (int)layer.step, (int)layer.cols,
                                        (int)layer.rows, layer.sparse, true, true);
  layer.level = filter.level;
  layer.phases = filter.phases;
  return filter;
}

int view_project_layers(void) {
  Camera view = nav.camera(raster.camera.width, raster.camera.height);
  destination = view;
  LayerPlan plan = {0};
  for (int i = 0; i <= source_count; i++) {
    ProjectionLayer *layer = &descriptors[i];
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
    if (plan.hidden[slot]) continue;
    filters[slot] = _select_filter(descriptors[slot], plan.slots[slot].ratio);
    descriptors[visible++].order = slot;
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

#ifdef MSET_GPU
const MsetGpuLayer *view_gpu_layers(unsigned &count, MsetGpuPlacement &position) {
  destination = nav.camera(raster.camera.width, raster.camera.height);
  count = gpu_layers.prepare(raster, destination, position);
  return gpu_layers.layers;
}

void view_gpu_invalidate_layers(void) { gpu_layers.invalidate(); }
#endif
