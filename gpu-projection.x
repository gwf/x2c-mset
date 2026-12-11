/* gpu-projection.x -- package the retained sample grids for WebGPU

   The layer plan chooses coverage and draw order for every presenter.
   Here each selected layer receives a texture identity and its own filter
   coefficients. The WebGPU presenter borrows them for the draw.
*/
#include "render.x"
#include "gpu-projector-layout.h"

typedef struct GpuProjectionPlan {
  // The raster owns the origin's samples and colors. This plan owns its mips.
  SampleImage origin;
  MsetGpuLayer layers[MAX_LAYERS];
  PhaseTable coefficients[MAX_LAYERS];
} GpuProjectionPlan;

void GpuProjectionPlan.invalidate(GpuProjectionPlan &p) {
  p.origin.drop_mips();
  p.origin = (SampleImage){0};
}

static bool _gpu_layer(SampleImage &image, const Placement &place, MsetGpuLayer &layer,
                       PhaseTable &coefficients) {
  int w = sample_grid_extent(image.camera.width, image.step);
  int h = sample_grid_extent(image.camera.height, image.step);
  Sampling sampling = projection_sampling(place.ratio, image.step, w, h, image.sparse, true, true);
  if (sampling.width > 8) return false;
  const cui_color *pixels = image.colors;
  if (sampling.level) {
    if (!image.build_mips(w, h)) return false;
    size_t offset = 0;
    for (int level = 0; level < sampling.level; level++) {
      w = (w + 1) / 2;
      h = (h + 1) / 2;
      pixels = &image.mips[offset];
      offset += (size_t)w * h;
    }
  }
  if (!image.texture_id) image.texture_id = next_texture_id();
  double x, y, scale;
  place.texture_transform(image.step, x, y, scale);
  sampling.fill_phases(coefficients);
  layer = (MsetGpuLayer){
    .rgba = pixels, .coefficients = &coefficients.weights[0][0][0],
    .identity = image.texture_id,
    .width = w, .height = h, .level = sampling.level,
    .left = place.bounds.x, .top = place.bounds.y,
    .right = place.bounds.right, .bottom = place.bounds.bottom,
    .x = x, .y = y, .scale = scale * (1u << sampling.level),
    .phases = sampling.phases, .sparse = image.sparse
  };
  return true;
}

int GpuProjectionPlan.prepare(GpuProjectionPlan &p, Raster &r, const Camera &view,
                              MsetGpuPlacement &position) {
  if (!r.pixels) return 0;
  if (!r.step && !r.texture_id) r.texture_id = next_texture_id();
  if (p.origin.texture_id != r.texture_id || p.origin.colors != r.pixels) {
    p.invalidate();
    p.origin = (SampleImage){r.camera, 1, r.samples, r.pixels, .texture_id = r.texture_id};
  }
  Placement origin = view.place(r.camera, 1, false);
  if (!origin.ratio) return 0;
  double x, y, scale;
  origin.texture_transform(1, x, y, scale);
  position = (MsetGpuPlacement){x, y, scale, false};

  SampleSources images;
  int count = r.source_layers(images, p.origin);
  LayerPlan plan = {0};
  for (int i = 0; i < count; i++) {
    const SampleImage *image = images[i];
    plan.add(i, view.place(image.camera, image.step, image.sparse));
  }
  plan.select((Bounds){0, 0, view.width, view.height});
  if (!plan.covered) return 0;

  int visible = 0;
  for (int i = 0; i < plan.count; i++) {
    int slot = plan.order[i];
    if (plan.hidden[slot]) continue;
    SampleImage *image = images[slot];
    if (!_gpu_layer(*image, plan.slots[slot], p.layers[visible], p.coefficients[visible]))
      return 0;
    MsetGpuLayer layer = p.layers[visible];
    if (!visible && !layer.sparse && image.step == 1 &&
        layer.scale == 1 && !layer.level && !layer.x && !layer.y)
      position.exact = true;
    visible++;
  }
  return visible;
}
