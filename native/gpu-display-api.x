#include <cui/cui.h>
#include <cui/cui_app.h>
#include "../gpu-projector-layout.h"

typedef struct GpuDisplay *GpuDisplay;

// These planes are borrowed from the raster until CUI presents the frame.
typedef struct RasterFrame {
  const cui_color *pixels, *palette;
  const uint16_t *keys;
  int width, height, palette_rows;
  uint64_t key_revision;
  unsigned palette_revision;
} RasterFrame;

typedef struct ZoomFrame {
  const MsetGpuLayer *layers;
  unsigned count;
  MsetGpuPlacement placement;
  double now;
  bool capture, keep;
  int (*opacity)(double);
} ZoomFrame;

GpuDisplay GpuDisplay.open(cui_app *app);
void GpuDisplay.stage(GpuDisplay d, const RasterFrame &image, bool changed);
void GpuDisplay.zoom(GpuDisplay d, const ZoomFrame &zoom);
void GpuDisplay.tick(GpuDisplay d, double now);
void GpuDisplay.reset(GpuDisplay d);
bool GpuDisplay.export_image(GpuDisplay d, void *window, bool post, const char *fragment);
bool GpuDisplay.export_pending(GpuDisplay d);
