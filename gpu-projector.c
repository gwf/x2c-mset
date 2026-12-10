#include "gpu-projector.h"
#include "gpu-projector-wgsl.h"

#include <stdlib.h>

typedef struct Image {
    WGPUTexture texture;
    WGPUTextureView view;
    uint32_t width;
    uint32_t height;
} Image;

struct MsetGpuProjector {
    WGPUDevice device;
    WGPUQueue queue;
    WGPURenderPipeline lookup;
    WGPURenderPipeline show;
    Image keys;
    Image palette;
    Image output;
    bool have_output;
    WGPUBindGroup lookup_bindings;
    WGPUBindGroup show_bindings;
    uint64_t key_revision;
    bool have_keys;
};

static void release_image(Image *image) {
    if (image->view) wgpuTextureViewRelease(image->view);
    if (image->texture) wgpuTextureRelease(image->texture);
    *image = (Image){0};
}

static bool resize_image(WGPUDevice device, Image *image, uint32_t width,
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
    release_image(image);
    *image = (Image){texture, view, width, height};
    return true;
}

static WGPUStringView string_view(const char *text) {
    return (WGPUStringView){text, WGPU_STRLEN};
}

static WGPURenderPipeline pipeline(WGPUDevice device, WGPUShaderModule shader,
                                  const char *entry, WGPUTextureFormat format) {
    WGPUColorTargetState color = WGPU_COLOR_TARGET_STATE_INIT;
    color.format = format;
    WGPUFragmentState fragment = WGPU_FRAGMENT_STATE_INIT;
    fragment.module = shader;
    fragment.entryPoint = string_view(entry);
    fragment.targetCount = 1;
    fragment.targets = &color;
    WGPURenderPipelineDescriptor descriptor = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
    descriptor.vertex.module = shader;
    descriptor.vertex.entryPoint = string_view("fullscreen");
    descriptor.fragment = &fragment;
    return wgpuDeviceCreateRenderPipeline(device, &descriptor);
}

MsetGpuProjector *mset_gpu_create(WGPUDevice device, WGPUTextureFormat target) {
    MsetGpuProjector *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->device = device;
    p->queue = wgpuDeviceGetQueue(device);
    WGPUShaderSourceWGSL source = WGPU_SHADER_SOURCE_WGSL_INIT;
    source.code = string_view((const char *)gpu_projector_wgsl);
    WGPUShaderModuleDescriptor desc = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
    desc.nextInChain = &source.chain;
    WGPUShaderModule shader = wgpuDeviceCreateShaderModule(device, &desc);
    if (shader) {
        p->lookup = pipeline(device, shader, "lookup", WGPUTextureFormat_RGBA8Unorm);
        p->show = pipeline(device, shader, "show", target);
        wgpuShaderModuleRelease(shader);
    }
    if (!p->lookup || !p->show) {
        mset_gpu_destroy(p);
        return NULL;
    }
    return p;
}

void mset_gpu_destroy(MsetGpuProjector *p) {
    if (!p) return;
    if (p->lookup_bindings) wgpuBindGroupRelease(p->lookup_bindings);
    if (p->show_bindings) wgpuBindGroupRelease(p->show_bindings);
    release_image(&p->keys);
    release_image(&p->palette);
    release_image(&p->output);
    if (p->lookup) wgpuRenderPipelineRelease(p->lookup);
    if (p->show) wgpuRenderPipelineRelease(p->show);
    if (p->queue) wgpuQueueRelease(p->queue);
    free(p);
}

static void write_image(WGPUQueue queue, Image image, const void *bytes, uint32_t pixel_size) {
    WGPUTexelCopyTextureInfo target = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    target.texture = image.texture;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.bytesPerRow = image.width * pixel_size;
    WGPUExtent3D size = {image.width, image.height, 1};
    wgpuQueueWriteTexture(queue, &target, bytes,
                          (size_t)layout.bytesPerRow * image.height, &layout, &size);
}

static WGPUBindGroup bindings(WGPUDevice device, WGPURenderPipeline pass,
                             const WGPUBindGroupEntry *entries, size_t count) {
    WGPUBindGroupLayout layout = wgpuRenderPipelineGetBindGroupLayout(pass, 0);
    WGPUBindGroupDescriptor descriptor = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    descriptor.layout = layout;
    descriptor.entryCount = count;
    descriptor.entries = entries;
    WGPUBindGroup binding = wgpuDeviceCreateBindGroup(device, &descriptor);
    wgpuBindGroupLayoutRelease(layout);
    return binding;
}

static void replace_binding(WGPUBindGroup *slot, WGPUBindGroup binding) {
    if (*slot) wgpuBindGroupRelease(*slot);
    *slot = binding;
}

static bool ensure_palette_images(MsetGpuProjector *p, uint32_t width, uint32_t height,
                                  uint32_t rows) {
    const WGPUTextureUsage sampled = WGPUTextureUsage_CopyDst | WGPUTextureUsage_TextureBinding;
    if (p->keys.width != width || p->keys.height != height) {
        if (!resize_image(p->device, &p->keys, width, height, WGPUTextureFormat_R16Uint, sampled))
            return false;
        p->have_keys = false;
        replace_binding(&p->lookup_bindings, NULL);
    }
    if (p->palette.height != rows) {
        if (!resize_image(p->device, &p->palette, 256, rows, WGPUTextureFormat_RGBA8Unorm, sampled))
            return false;
        replace_binding(&p->lookup_bindings, NULL);
    }
    if (!p->lookup_bindings) {
        WGPUBindGroupEntry entries[] = {WGPU_BIND_GROUP_ENTRY_INIT, WGPU_BIND_GROUP_ENTRY_INIT};
        entries[0].textureView = p->keys.view;
        entries[1].binding = 1;
        entries[1].textureView = p->palette.view;
        p->lookup_bindings = bindings(p->device, p->lookup, entries, 2);
    }
    return p->lookup_bindings != NULL;
}

static bool ensure_output(MsetGpuProjector *p, uint32_t width, uint32_t height) {
    if (p->output.width != width || p->output.height != height) {
        const WGPUTextureUsage retained = WGPUTextureUsage_RenderAttachment |
                                          WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
                                          WGPUTextureUsage_CopyDst;
        if (!resize_image(p->device, &p->output, width, height, WGPUTextureFormat_RGBA8Unorm, retained))
            return false;
        p->have_output = false;
        replace_binding(&p->show_bindings, NULL);
    }
    if (!p->show_bindings) {
        WGPUBindGroupEntry entry = WGPU_BIND_GROUP_ENTRY_INIT;
        entry.binding = 2;
        entry.textureView = p->output.view;
        p->show_bindings = bindings(p->device, p->show, &entry, 1);
    }
    return p->show_bindings != NULL;
}

static void draw(WGPUCommandEncoder encoder, WGPUTextureView target,
                 WGPURenderPipeline pipeline, WGPUBindGroup group) {
    WGPURenderPassColorAttachment attachment = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
    attachment.view = target;
    attachment.loadOp = WGPULoadOp_Clear;
    attachment.storeOp = WGPUStoreOp_Store;
    WGPURenderPassDescriptor descriptor = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    descriptor.colorAttachmentCount = 1;
    descriptor.colorAttachments = &attachment;
    WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(encoder, &descriptor);
    wgpuRenderPassEncoderSetPipeline(pass, pipeline);
    wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, NULL);
    wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);
}

bool mset_gpu_palette(MsetGpuProjector *p, WGPUCommandEncoder encoder,
                      int width, int height, uint64_t revision, const uint16_t *keys,
                      const void *palette, int rows) {
    if (!ensure_palette_images(p, width, height, rows) || !ensure_output(p, width, height))
        return false;
    if (!p->have_keys || p->key_revision != revision) {
        write_image(p->queue, p->keys, keys, sizeof *keys);
        p->key_revision = revision;
        p->have_keys = true;
    }
    write_image(p->queue, p->palette, palette, 4);
    draw(encoder, p->output.view, p->lookup, p->lookup_bindings);
    p->have_output = true;
    return true;
}

void mset_gpu_show(MsetGpuProjector *p, WGPUCommandEncoder encoder, WGPUTextureView target) {
    draw(encoder, target, p->show, p->show_bindings);
}

bool mset_gpu_pixels(MsetGpuProjector *p, int width, int height, const void *rgba) {
    if (!ensure_output(p, width, height)) return false;
    write_image(p->queue, p->output, rgba, 4);
    p->have_output = true;
    return true;
}

typedef struct Snapshot {
    WGPUBuffer buffer;
    uint32_t width, height, stride;
    MsetGpuRead read;
    void *context;
} Snapshot;

static void snapshot_mapped(WGPUMapAsyncStatus status, WGPUStringView message,
                            void *userdata, void *unused) {
    (void)message;
    (void)unused;
    Snapshot *snapshot = userdata;
    size_t bytes = (size_t)snapshot->stride * snapshot->height;
    const void *pixels = status == WGPUMapAsyncStatus_Success
        ? wgpuBufferGetConstMappedRange(snapshot->buffer, 0, bytes) : NULL;
    snapshot->read(snapshot->context, pixels, snapshot->width, snapshot->height, snapshot->stride);
    if (pixels) wgpuBufferUnmap(snapshot->buffer);
    wgpuBufferRelease(snapshot->buffer);
    free(snapshot);
}

bool mset_gpu_snapshot(MsetGpuProjector *p, WGPUCallbackMode mode, MsetGpuRead read, void *context) {
    if (!p->have_output) return false;
    Snapshot *snapshot = malloc(sizeof *snapshot);
    if (!snapshot) return false;
    uint32_t width = p->output.width, height = p->output.height;
    uint32_t stride = (4 * width + 255) & ~255u;
    size_t bytes = (size_t)stride * height;
    WGPUBufferDescriptor buffer = WGPU_BUFFER_DESCRIPTOR_INIT;
    buffer.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
    buffer.size = bytes;
    *snapshot = (Snapshot){wgpuDeviceCreateBuffer(p->device, &buffer), width, height, stride, read, context};
    if (!snapshot->buffer) {
        free(snapshot);
        return false;
    }
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(p->device, NULL);
    WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    src.texture = p->output.texture;
    WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    dst.buffer = snapshot->buffer;
    dst.layout.bytesPerRow = stride;
    dst.layout.rowsPerImage = height;
    WGPUExtent3D size = {width, height, 1};
    wgpuCommandEncoderCopyTextureToBuffer(encoder, &src, &dst, &size);
    WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
    wgpuQueueSubmit(p->queue, 1, &commands);
    wgpuCommandBufferRelease(commands);
    wgpuCommandEncoderRelease(encoder);
    wgpuBufferMapAsync(snapshot->buffer, WGPUMapMode_Read, 0, bytes, (WGPUBufferMapCallbackInfo){
        .mode = mode, .callback = snapshot_mapped, .userdata1 = snapshot
    });
    return true;
}
