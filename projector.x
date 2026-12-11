/* projector.x -- retained Mandelbrot textures and WebGPU passes

   The host owns the device and submits the frame. The projector owns the
   textures that can survive a frame, including the image used for export.
*/
#include "gpu-projector.h"
#include "gpu-projector-wgsl.h"

#include <stdlib.h>
#include <string.h>

typedef MsetGpuProjector *Projector;

typedef struct TexturePlane {
  WGPUTexture texture;
  WGPUTextureView view;
  uint32_t width;
  uint32_t height;
} TexturePlane;

enum { MAX_SOURCE_CACHE = 32, MAX_PROJECTION_LAYERS = 24 };

typedef struct CachedPlane {
  TexturePlane image;
  uint64_t identity, used;
  uint32_t level;
} CachedPlane;

// The WGSL uniforms use this field order for both passes.
typedef struct FilterPass {
  float x, y, scale;
  uint32_t phases, axis, samples;
} FilterPass;

typedef struct ZoomLayer {
  TexturePlane phases;
  WGPUBuffer across, down;
} ZoomLayer;

typedef struct PixelBounds {
  uint32_t x, y, width, height;
} PixelBounds;

struct MsetGpuProjector {
  WGPUDevice device;
  WGPUQueue queue;
  WGPURenderPipeline lookup;
  WGPURenderPipeline show;
  WGPURenderPipeline filter, over, fade;
  WGPUBuffer motion;
  WGPUSampler linear;
  TexturePlane keys;
  TexturePlane palette;
  TexturePlane output;
  // Alternate the projected planes. A new gesture can also freeze the
  // composited output, including a fade that has not finished.
  TexturePlane scratch, projected[2], captured;
  CachedPlane sources[MAX_SOURCE_CACHE];
  ZoomLayer layers[MAX_PROJECTION_LAYERS];
  uint64_t frame;
  unsigned front;
  bool projected_frame, previous_is_capture, have_output;
  MsetGpuPlacement last_position;
  MsetGpuMotion transform;
  double started;
  int last_opacity;
  int (*opacity_at)(double);
  bool positioned;
  WGPUBindGroup lookup_bindings;
  WGPUBindGroup show_bindings;
  uint64_t key_revision;
  bool have_keys;
};

static void _release_image(TexturePlane &image) {
  if (image.view) wgpuTextureViewRelease(image.view);
  if (image.texture) wgpuTextureRelease(image.texture);
  image = (TexturePlane){0};
}

static bool _resize_image(WGPUDevice device, TexturePlane &image, uint32_t width,
  uint32_t height, WGPUTextureFormat format, WGPUTextureUsage usage) {
  WGPUTextureDescriptor descriptor = WGPU_TEXTURE_DESCRIPTOR_INIT;
  descriptor.usage = usage;
  descriptor.size = (WGPUExtent3D){width, height, 1};
  descriptor.format = format;
  WGPUTexture texture = wgpuDeviceCreateTexture(device, &descriptor);
  if (!texture) return false;
  WGPUTextureView view = wgpuTextureCreateView(texture, NULL);
  if (!view) {
    wgpuTextureRelease(texture);
    return false;
  }

  // Replace the retained plane only after both WebGPU objects exist.
  _release_image(image);
  image = (TexturePlane){texture, view, width, height};
  return true;
}

static WGPUStringView _string_view(const char *text) =>
  (WGPUStringView){text, WGPU_STRLEN};

static WGPURenderPipeline _pipeline(WGPUDevice device, WGPUShaderModule shader,
  const char *entry, WGPUTextureFormat format, bool blend) {
  WGPUColorTargetState color = WGPU_COLOR_TARGET_STATE_INIT;
  color.format = format;
  WGPUBlendState over = {
    .color = { .operation = WGPUBlendOperation_Add, .srcFactor = WGPUBlendFactor_One,
         .dstFactor = WGPUBlendFactor_OneMinusSrcAlpha },
    .alpha = { .operation = WGPUBlendOperation_Add, .srcFactor = WGPUBlendFactor_One,
         .dstFactor = WGPUBlendFactor_OneMinusSrcAlpha }
  };
  if (blend) color.blend = &over;
  WGPUFragmentState fragment = WGPU_FRAGMENT_STATE_INIT;
  fragment.module = shader;
  fragment.entryPoint = _string_view(entry);
  fragment.targetCount = 1;
  fragment.targets = &color;
  WGPURenderPipelineDescriptor descriptor = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
  descriptor.vertex.module = shader;
  descriptor.vertex.entryPoint = _string_view("fullscreen");
  descriptor.fragment = &fragment;
  return wgpuDeviceCreateRenderPipeline(device, &descriptor);
}

Projector mset_gpu_create(WGPUDevice device, WGPUTextureFormat target) {
  Projector p = calloc(1, sizeof *p);
  if (!p) return NULL;
  p.device = device;
  p.queue = wgpuDeviceGetQueue(device);
  WGPUShaderSourceWGSL source = WGPU_SHADER_SOURCE_WGSL_INIT;
  source.code = _string_view((const char *)gpu_projector_wgsl);
  WGPUShaderModuleDescriptor desc = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
  desc.nextInChain = &source.chain;
  WGPUShaderModule shader = wgpuDeviceCreateShaderModule(device, &desc);
  if (shader) {
    p.lookup = _pipeline(device, shader, "lookup", WGPUTextureFormat_RGBA8Unorm, false);
    p.show = _pipeline(device, shader, "show", target, false);
    p.filter = _pipeline(device, shader, "resample", WGPUTextureFormat_RGBA8Unorm, false);
    p.over = _pipeline(device, shader, "resample", WGPUTextureFormat_RGBA8Unorm, true);
    p.fade = _pipeline(device, shader, "fade", WGPUTextureFormat_RGBA8Unorm, false);
    wgpuShaderModuleRelease(shader);
  }
  if (!p.lookup || !p.show || !p.filter || !p.over || !p.fade) {
    mset_gpu_destroy(p);
    return NULL;
  }
  return p;
}

void mset_gpu_destroy(Projector p) {
  if (!p) return;
  if (p.lookup_bindings) wgpuBindGroupRelease(p.lookup_bindings);
  if (p.show_bindings) wgpuBindGroupRelease(p.show_bindings);
  _release_image(p.keys);
  _release_image(p.palette);
  _release_image(p.output);
  if (p.lookup) wgpuRenderPipelineRelease(p.lookup);
  if (p.show) wgpuRenderPipelineRelease(p.show);
  if (p.filter) wgpuRenderPipelineRelease(p.filter);
  if (p.over) wgpuRenderPipelineRelease(p.over);
  if (p.fade) wgpuRenderPipelineRelease(p.fade);
  if (p.motion) wgpuBufferRelease(p.motion);
  if (p.linear) wgpuSamplerRelease(p.linear);
  _release_image(p.scratch);
  _release_image(p.projected[0]);
  _release_image(p.projected[1]);
  _release_image(p.captured);
  for (int i = 0; i < MAX_SOURCE_CACHE; i++) _release_image(p.sources[i].image);
  for (int i = 0; i < MAX_PROJECTION_LAYERS; i++) {
    ZoomLayer *layer = &p.layers[i];
    _release_image(layer.phases);
    if (layer.across) wgpuBufferRelease(layer.across);
    if (layer.down) wgpuBufferRelease(layer.down);
  }
  if (p.queue) wgpuQueueRelease(p.queue);
  free(p);
}

static void _write_image(WGPUQueue queue, TexturePlane image, const void *bytes, uint32_t pixel_size) {
  WGPUTexelCopyTextureInfo target = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
  target.texture = image.texture;
  WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
  layout.bytesPerRow = image.width * pixel_size;
  WGPUExtent3D size = {image.width, image.height, 1};
  wgpuQueueWriteTexture(queue, &target, bytes,
             (size_t)layout.bytesPerRow * image.height, &layout, &size);
}

static WGPUBindGroup _bindings(WGPUDevice device, WGPURenderPipeline pass,
  const WGPUBindGroupEntry *entries, size_t count) {
  WGPUBindGroupLayout layout = wgpuRenderPipelineGetBindGroupLayout(pass, 0);
  WGPUBindGroupDescriptor descriptor = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
  descriptor.layout = layout;
  descriptor.entryCount = count;
  descriptor.entries = entries;
  WGPUBindGroup group = wgpuDeviceCreateBindGroup(device, &descriptor);
  // A direct release avoids an exception frame on every filter pass.
  wgpuBindGroupLayoutRelease(layout);
  return group;
}

static void _replace_binding(WGPUBindGroup &slot, WGPUBindGroup binding) {
  if (slot) wgpuBindGroupRelease(slot);
  slot = binding;
}

static bool _ensure_palette_images(Projector p, uint32_t width, uint32_t height,
  uint32_t rows) {
  const WGPUTextureUsage sampled = WGPUTextureUsage_CopyDst | WGPUTextureUsage_TextureBinding;
  if (p.keys.width != width || p.keys.height != height) {
    if (!_resize_image(p.device, p.keys, width, height, WGPUTextureFormat_R16Uint, sampled))
      return false;
    p.have_keys = false;
    _replace_binding(p.lookup_bindings, NULL);
  }
  if (p.palette.height != rows) {
    if (!_resize_image(p.device, p.palette, 256, rows, WGPUTextureFormat_RGBA8Unorm, sampled))
      return false;
    _replace_binding(p.lookup_bindings, NULL);
  }
  if (!p.lookup_bindings) {
    WGPUBindGroupEntry entries[] = {WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT};
    entries[0].textureView = p.keys.view;
    entries[1].binding = 1;
    entries[1].textureView = p.palette.view;
    p.lookup_bindings = _bindings(p.device, p.lookup, entries, 2);
  }
  return p.lookup_bindings != NULL;
}

static bool _ensure_output(Projector p, uint32_t width, uint32_t height) {
  if (p.output.width != width || p.output.height != height) {
    const WGPUTextureUsage retained = WGPUTextureUsage_RenderAttachment |
                     WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
                     WGPUTextureUsage_CopyDst;
    if (!_resize_image(p.device, p.output, width, height, WGPUTextureFormat_RGBA8Unorm, retained))
      return false;
    p.have_output = false;
    _replace_binding(p.show_bindings, NULL);
  }
  if (!p.show_bindings) {
    WGPUBindGroupEntry entry = WGPU_BIND_GROUP_ENTRY_INIT;
    entry.binding = 2;
    entry.textureView = p.output.view;
    p.show_bindings = _bindings(p.device, p.show, &entry, 1);
  }
  return p.show_bindings != NULL;
}

static void _draw(WGPUCommandEncoder encoder, WGPUTextureView target,
  WGPURenderPipeline pipeline, WGPUBindGroup group,
  WGPULoadOp load, PixelBounds clip) {
  WGPURenderPassColorAttachment attachment = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
  attachment.view = target;
  attachment.loadOp = load;
  attachment.storeOp = WGPUStoreOp_Store;
  WGPURenderPassDescriptor descriptor = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
  descriptor.colorAttachmentCount = 1;
  descriptor.colorAttachments = &attachment;
  WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(encoder, &descriptor);
  if (clip.width) wgpuRenderPassEncoderSetScissorRect(pass, clip.x, clip.y, clip.width, clip.height);
  wgpuRenderPassEncoderSetPipeline(pass, pipeline);
  wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, NULL);
  wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
  wgpuRenderPassEncoderEnd(pass);
  wgpuRenderPassEncoderRelease(pass);
}

bool mset_gpu_palette(Projector p, WGPUCommandEncoder encoder,
  int width, int height, uint64_t revision, const uint16_t *keys,
  const void *palette, int rows) {
  if (!_ensure_palette_images(p, width, height, rows) || !_ensure_output(p, width, height))
    return false;
  // Saturation and brightness change the lookup table without changing
  // the key plane. Upload the keys only when their identity changes.
  if (!p.have_keys || p.key_revision != revision) {
    _write_image(p.queue, p.keys, keys, sizeof *keys);
    p.key_revision = revision;
    p.have_keys = true;
  }
  _write_image(p.queue, p.palette, palette, 4);
  _draw(encoder, p.output.view, p.lookup, p.lookup_bindings, WGPULoadOp_Clear, (PixelBounds){0});
  p.have_output = true;
  mset_gpu_reset_projection(p);
  return true;
}

void mset_gpu_show(Projector p, WGPUCommandEncoder encoder, WGPUTextureView target) {
  _draw(encoder, target, p.show, p.show_bindings, WGPULoadOp_Clear, (PixelBounds){0});
}

bool mset_gpu_pixels(Projector p, int width, int height, const void *rgba) {
  if (!_ensure_output(p, width, height)) return false;
  _write_image(p.queue, p.output, rgba, 4);
  p.have_output = true;
  mset_gpu_reset_projection(p);
  return true;
}

void mset_gpu_reset_projection(Projector p) {
  p.projected_frame = false;
  p.positioned = false;
}

void mset_gpu_invalidate_sources(Projector p) {
  for (int i = 0; i < MAX_SOURCE_CACHE; i++) _release_image(p.sources[i].image);
}

// A texture is reusable for the same immutable grid and mip level.
static TexturePlane *_cached_plane(Projector p, const MsetGpuLayer &layer) {
  CachedPlane *oldest = &p.sources[0];
  for (int i = 0; i < MAX_SOURCE_CACHE; i++) {
    CachedPlane *plane = &p.sources[i];
    if (plane.image.texture && plane.identity == layer.identity &&
      plane.level == layer.level && plane.image.width == layer.width &&
      plane.image.height == layer.height) {
      plane.used = p.frame;
      return &plane.image;
    }
    if (!plane.image.texture || plane.used < oldest.used) oldest = plane;
  }
  const WGPUTextureUsage sampled = WGPUTextureUsage_CopyDst | WGPUTextureUsage_TextureBinding;
  if (!_resize_image(p.device, oldest.image, layer.width, layer.height,
           WGPUTextureFormat_RGBA8Unorm, sampled))
    return NULL;
  oldest.identity = layer.identity;
  oldest.level = layer.level;
  oldest.used = p.frame;
  _write_image(p.queue, oldest.image, layer.rgba, 4);
  return &oldest.image;
}

static WGPUBuffer _uniform(WGPUDevice device, size_t bytes) {
  WGPUBufferDescriptor desc = WGPU_BUFFER_DESCRIPTOR_INIT;
  desc.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
  desc.size = bytes;
  return wgpuDeviceCreateBuffer(device, &desc);
}

static bool _filter_layer(Projector p, WGPUCommandEncoder encoder, const TexturePlane &target,
  const MsetGpuLayer &layer, uint32_t slot, bool first) {
  ZoomLayer *work = &p.layers[slot];
  TexturePlane *source = _cached_plane(p, layer);
  if (!source) return false;
  if (!work.phases.texture &&
    !_resize_image(p.device, work.phases, 257, 2, WGPUTextureFormat_RGBA32Float,
           WGPUTextureUsage_CopyDst | WGPUTextureUsage_TextureBinding))
    return false;
  if (!work.across) work.across = _uniform(p.device, sizeof(FilterPass));
  if (!work.down) work.down = _uniform(p.device, sizeof(FilterPass));
  if (!work.across || !work.down) return false;
  if (layer.phases) _write_image(p.queue, work.phases, layer.coefficients, 4 * sizeof(float));

  // The queue records both uniform writes before it executes either pass.
  // Each pass needs its own buffer to keep its axis and sample count.
  FilterPass params = {layer.x, layer.y, layer.scale, layer.phases, 0, layer.width};
  wgpuQueueWriteBuffer(p.queue, work.across, 0, &params, sizeof params);
  params.axis = 1;
  params.samples = layer.height;
  wgpuQueueWriteBuffer(p.queue, work.down, 0, &params, sizeof params);

  WGPUBindGroupEntry entries[] = {
    WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT
  };
  entries[0].binding = 3;
  entries[0].textureView = source.view;
  entries[1].binding = 4;
  entries[1].textureView = work.phases.view;
  entries[2].binding = 5;
  entries[2].size = sizeof params;
  entries[2].buffer = work.across;
  WGPUBindGroup across = _bindings(p.device, p.filter, entries, 3);
  uint32_t width = layer.right - layer.left;
  _draw(encoder, p.scratch.view, p.filter, across, WGPULoadOp_Clear,
    (PixelBounds){layer.left, 0, width, layer.height});
  wgpuBindGroupRelease(across);

  entries[0].textureView = p.scratch.view;
  entries[2].buffer = work.down;
  WGPURenderPipeline kernel = layer.sparse ? p.over : p.filter;
  WGPUBindGroup down = _bindings(p.device, kernel, entries, 3);
  _draw(encoder, target.view, kernel, down, first ? WGPULoadOp_Clear : WGPULoadOp_Load,
    (PixelBounds){layer.left, layer.top, width, layer.bottom - layer.top});
  wgpuBindGroupRelease(down);
  return true;
}

static bool _capture_output(Projector p, WGPUCommandEncoder encoder) {
  const WGPUTextureUsage sampled = WGPUTextureUsage_CopyDst | WGPUTextureUsage_TextureBinding;
  uint32_t width = p.output.width, height = p.output.height;
  if (p.captured.width != width || p.captured.height != height) {
    if (!_resize_image(p.device, p.captured, width, height,
             WGPUTextureFormat_RGBA8Unorm, sampled))
      return false;
  }
  WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
  WGPUTexelCopyTextureInfo dst = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
  src.texture = p.output.texture;
  dst.texture = p.captured.texture;
  WGPUExtent3D size = {width, height, 1};
  wgpuCommandEncoderCopyTextureToTexture(encoder, &src, &dst, &size);
  return true;
}

static bool _reproject(Projector p, WGPUCommandEncoder encoder,
  uint32_t width, uint32_t height,
  const MsetGpuLayer *layers, uint32_t count) {
  if (!count || count > MAX_PROJECTION_LAYERS || !_ensure_output(p, width, height)) return false;
  uint32_t rows = 0;
  for (uint32_t i = 0; i < count; i++) {
    if (layers[i].height > rows) rows = layers[i].height;
  }
  const WGPUTextureUsage target = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;
  if (p.scratch.width != width || p.scratch.height < rows) {
    if (!_resize_image(p.device, p.scratch, width, rows, WGPUTextureFormat_RGBA8Unorm, target))
      return false;
  }
  bool retained = p.projected_frame;
  unsigned next = 1 - p.front;
  TexturePlane *image = &p.projected[next];
  if (image.width != width || image.height != height) {
    if (!_resize_image(p.device, *image, width, height, WGPUTextureFormat_RGBA8Unorm, target))
      return false;
    if (p.projected[p.front].width != width || p.projected[p.front].height != height)
      retained = false;
  }
  // The previous projected plane supplies the fade inside one wheel burst.
  // At the start of a burst the composed frame is the previous image.
  if (!retained && p.have_output && !_capture_output(p, encoder)) return false;
  p.previous_is_capture = !retained && p.have_output;
  p.frame++;
  for (uint32_t i = 0; i < count; i++) {
    if (!_filter_layer(p, encoder, *image, layers[i], i, i == 0)) return false;
  }
  p.front = next;
  p.projected_frame = true;
  return true;
}

static void _fade(Projector p, WGPUCommandEncoder encoder, MsetGpuMotion motion) {
  const TexturePlane *image = &p.projected[p.front];
  const TexturePlane *prior = p.previous_is_capture ? &p.captured : &p.projected[1 - p.front];
  if (!prior.texture) {
    prior = image;
    motion.opacity = 0;
  }
  if (!p.motion) p.motion = _uniform(p.device, sizeof motion);
  if (!p.linear) {
    WGPUSamplerDescriptor desc = WGPU_SAMPLER_DESCRIPTOR_INIT;
    desc.minFilter = WGPUFilterMode_Linear;
    desc.magFilter = WGPUFilterMode_Linear;
    p.linear = wgpuDeviceCreateSampler(p.device, &desc);
  }
  wgpuQueueWriteBuffer(p.queue, p.motion, 0, &motion, sizeof motion);
  WGPUBindGroupEntry entries[] = {
    WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT,
    WGPU_BIND_GROUP_ENTRY_INIT
  };
  entries[0].binding = 2;
  entries[0].textureView = image.view;
  entries[1].binding = 6;
  entries[1].textureView = prior.view;
  entries[2].binding = 7;
  entries[2].sampler = p.linear;
  entries[3].binding = 8;
  entries[3].buffer = p.motion;
  entries[3].size = sizeof motion;
  WGPUBindGroup fade = _bindings(p.device, p.fade, entries, 4);
  _draw(encoder, p.output.view, p.fade, fade, WGPULoadOp_Clear, (PixelBounds){0});
  wgpuBindGroupRelease(fade);
  p.have_output = true;
}

static int _motion_opacity_at(Projector p, double now) =>
  p.opacity_at ? p.opacity_at(now - p.started) : 0;

bool mset_gpu_needs_tick(Projector p, double now) {
  return p.positioned && _motion_opacity_at(p, now) != p.last_opacity;
}

bool mset_gpu_tick(Projector p, WGPUCommandEncoder encoder, double now) {
  if (!p.positioned) return false;
  int opacity = _motion_opacity_at(p, now);
  if (opacity != p.last_opacity) {
    p.last_opacity = opacity;
    p.transform.opacity = opacity / 256.0f;
    _fade(p, encoder, p.transform);
  }
  return true;
}

bool mset_gpu_project(Projector p, WGPUCommandEncoder encoder,
  uint32_t width, uint32_t height, const MsetGpuLayer *layers,
  uint32_t count, MsetGpuPlacement next, const void *previous_cpu_rgba,
  double now, bool should_fade, bool capture, int (*opacity)(double)) {
  if (!count) return false;
  if (previous_cpu_rgba && !mset_gpu_pixels(p, width, height, previous_cpu_rgba))
    return false;
  if (capture) p.projected_frame = false;
  if (!_reproject(p, encoder, width, height, layers, count)) return false;
  MsetGpuPlacement last = p.positioned ? p.last_position : (MsetGpuPlacement){.scale = 1};
  float ratio = next.scale / last.scale;
  p.transform = (MsetGpuMotion){next.x - last.x * ratio, next.y - last.y * ratio, ratio, 0};
  p.opacity_at = should_fade && !next.exact ? opacity : NULL;
  p.started = now;
  p.last_position = next;
  p.last_opacity = -1;
  p.positioned = true;
  return mset_gpu_tick(p, encoder, now);
}

typedef struct Snapshot {
  WGPUBuffer buffer;
  uint32_t width, height, stride;
  MsetGpuRead read;
  void *context;
} Snapshot;

static void _snapshot_mapped(WGPUMapAsyncStatus status, WGPUStringView message,
  void *userdata, void *unused) {
  (void)message;
  (void)unused;
  Snapshot *snapshot = userdata;
  defer free(snapshot);
  defer wgpuBufferRelease(snapshot.buffer);
  size_t bytes = (size_t)snapshot.stride * snapshot.height;
  const void *pixels = status == WGPUMapAsyncStatus_Success
    ? wgpuBufferGetConstMappedRange(snapshot.buffer, 0, bytes) : NULL;
  snapshot.read(snapshot.context, pixels, snapshot.width, snapshot.height, snapshot.stride);
  if (pixels) wgpuBufferUnmap(snapshot.buffer);
}

bool mset_gpu_snapshot(Projector p, WGPUCallbackMode mode, MsetGpuRead read, void *context) {
  if (!p.have_output) return false;
  Snapshot *snapshot = malloc(sizeof *snapshot);
  if (!snapshot) return false;
  uint32_t width = p.output.width, height = p.output.height;
  // WebGPU buffer copies require rows aligned to 256 bytes.
  uint32_t stride = (4 * width + 255) & ~255u;
  size_t bytes = (size_t)stride * height;
  WGPUBufferDescriptor buffer = WGPU_BUFFER_DESCRIPTOR_INIT;
  buffer.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
  buffer.size = bytes;
  *snapshot = (Snapshot){
    .buffer = wgpuDeviceCreateBuffer(p.device, &buffer),
    .width = width, .height = height, .stride = stride, .read = read, .context = context
  };
  if (!snapshot.buffer) {
    free(snapshot);
    return false;
  }
  WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(p.device, NULL);
  WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
  src.texture = p.output.texture;
  WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
  dst.buffer = snapshot.buffer;
  dst.layout.bytesPerRow = stride;
  dst.layout.rowsPerImage = height;
  WGPUExtent3D size = {width, height, 1};
  wgpuCommandEncoderCopyTextureToBuffer(encoder, &src, &dst, &size);
  WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
  wgpuQueueSubmit(p.queue, 1, &commands);
  wgpuCommandBufferRelease(commands);
  wgpuCommandEncoderRelease(encoder);
  wgpuBufferMapAsync(snapshot.buffer, WGPUMapMode_Read, 0, bytes, (WGPUBufferMapCallbackInfo){
    .mode = mode, .callback = _snapshot_mapped, .userdata1 = snapshot
  });
  return true;
}

// The mapped rows have WebGPU alignment padding. Exporters own the tight copy.
void *_mset_copy_snapshot(const unsigned char *pixels, uint32_t w, uint32_t h, uint32_t stride) {
  if (!pixels) return NULL;
  size_t pitch = (size_t)w * 4;
  unsigned char *packed = malloc(pitch * h);
  if (!packed) return NULL;
  for (uint32_t y = 0; y < h; y++)
    memcpy(&packed[y * pitch], &pixels[(size_t)y * stride], pitch);
  return packed;
}
