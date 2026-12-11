#include "../gpu-projector.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#endif

enum { WIDTH = 5, HEIGHT = 3, ROW = 256 };

static WGPUInstance instance;
static WGPUDevice device;
static WGPUAdapter adapter;
static MsetGpuProjector *projector;
static WGPUBuffer readback;
static WGPUTexture mirror;
static WGPUTextureView mirror_view;
static unsigned pass;
static bool pending, pending_snapshot, failed;

static uint16_t keys[WIDTH * HEIGHT] = {
    258, 1, 18, 255, 712, 40, 19, 98, 45, 90, 178, 260, 765, 500, 222
};
static uint8_t colors[768][4];

static void uncaptured(WGPUDevice const *dev, WGPUErrorType type, WGPUStringView message,
                       void *user, void *unused) {
    (void)dev; (void)type; (void)user; (void)unused;
    fprintf(stderr, "WebGPU: %.*s\n", (int)message.length, message.data);
    failed = true;
}

static void device_ready(WGPURequestDeviceStatus status, WGPUDevice result,
                         WGPUStringView message, void *user, void *unused) {
    (void)user; (void)unused;
    if (status != WGPURequestDeviceStatus_Success) {
        fprintf(stderr, "Device: %.*s\n", (int)message.length, message.data);
        failed = true;
        return;
    }
    device = result;
}

static void adapter_ready(WGPURequestAdapterStatus status, WGPUAdapter result,
                          WGPUStringView message, void *user, void *unused) {
    (void)user; (void)unused;
    if (status != WGPURequestAdapterStatus_Success) {
        fprintf(stderr, "Adapter: %.*s\n", (int)message.length, message.data);
        failed = true;
        return;
    }
    adapter = result;
    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    if (wgpuAdapterGetInfo(adapter, &info) == WGPUStatus_Success) {
        printf("Adapter type %d: %.*s\n", info.backendType, (int)info.device.length, info.device.data);
        wgpuAdapterInfoFreeMembers(info);
    }
    WGPUDeviceDescriptor desc = WGPU_DEVICE_DESCRIPTOR_INIT;
    desc.uncapturedErrorCallbackInfo.callback = uncaptured;
    wgpuAdapterRequestDevice(adapter, &desc, (WGPURequestDeviceCallbackInfo){
        .mode = WGPUCallbackMode_AllowProcessEvents, .callback = device_ready
    });
}

static void begin(void) {
    projector = mset_gpu_create(device, WGPUTextureFormat_RGBA8Unorm);
    WGPUTextureDescriptor texture = WGPU_TEXTURE_DESCRIPTOR_INIT;
    texture.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
    texture.size = (WGPUExtent3D){WIDTH, HEIGHT, 1};
    texture.format = WGPUTextureFormat_RGBA8Unorm;
    mirror = wgpuDeviceCreateTexture(device, &texture);
    mirror_view = wgpuTextureCreateView(mirror, NULL);
    WGPUBufferDescriptor buffer = WGPU_BUFFER_DESCRIPTOR_INIT;
    buffer.size = ROW * HEIGHT;
    buffer.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
    readback = wgpuDeviceCreateBuffer(device, &buffer);
}

static void check_pixels(const uint8_t *pixels, uint32_t stride, unsigned revision,
                          const char *operation) {
    for (int y = 0; y < HEIGHT; y++) {
        for (int x = 0; x < WIDTH; x++) {
            unsigned index = revision == 2 ? 0 : keys[y * WIDTH + x];
            if (memcmp(pixels + y * stride + x * 4, colors[index], 4)) {
                fprintf(stderr, "%s mismatch on pass %u at %d,%d (key %u)\n",
                        operation, revision, x, y, index);
                failed = true;
            }
        }
    }
}

static void snapshot(void *user, const void *pixels, uint32_t width, uint32_t height,
                     uint32_t stride) {
    unsigned revision = (unsigned)(uintptr_t)user;
    pending_snapshot = false;
    if (!pixels || width != WIDTH || height != HEIGHT) {
        failed = true;
        return;
    }
    check_pixels(pixels, stride, revision, "Snapshot");
}

static void mapped(WGPUMapAsyncStatus status, WGPUStringView message,
                   void *user, void *unused) {
    (void)message; (void)user; (void)unused;
    pending = false;
    if (status != WGPUMapAsyncStatus_Success) {
        failed = true;
        return;
    }
    const uint8_t *pixels = wgpuBufferGetConstMappedRange(readback, 0, ROW * HEIGHT);
    check_pixels(pixels, ROW, pass, "Display");
    wgpuBufferUnmap(readback);
    pass++;
}

static void render(void) {
    for (unsigned i = 0; i < 768; i++) {
        colors[i][0] = (uint8_t)(i * 17 + pass * 31);
        colors[i][1] = (uint8_t)(i * 71 + pass * 12);
        colors[i][2] = (uint8_t)(i * 3 + pass * 71);
        colors[i][3] = (uint8_t)(i * 11 + pass * 17);
    }
    uint16_t zero[WIDTH * HEIGHT] = {0};
    WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(device, NULL);
    /* Pass 1 edits only the table. Pass 2 changes the settled key revision. */
    bool ok;
    if (pass < 3) {
        ok = mset_gpu_palette(projector, encoder, WIDTH, HEIGHT, pass == 2,
                              pass ? zero : keys, colors, 3);
    } else {
        uint8_t plane[HEIGHT * WIDTH][4];
        float weights[MSET_GPU_PHASE_FLOATS] = {0};
        for (unsigned i = 0; i < HEIGHT * WIDTH; i++) memcpy(plane[i], colors[keys[i]], 4);
        for (unsigned i = 0; i < 257; i++) weights[4 * i + 2] = 1;
        MsetGpuLayer layer = {
            .rgba = plane, .coefficients = weights, .identity = 1,
            .width = WIDTH, .height = HEIGHT, .right = WIDTH, .bottom = HEIGHT,
            .scale = 1, .phases = 256
        };
        MsetGpuPlacement placement = {.scale = 1, .exact = true};
        ok = mset_gpu_project(projector, encoder, WIDTH, HEIGHT, &layer, 1,
                              placement, NULL, 0, false, false, NULL);
    }
    if (!ok) {
        wgpuCommandEncoderRelease(encoder);
        failed = true;
        return;
    }
    mset_gpu_show(projector, encoder, mirror_view);
    WGPUTexelCopyTextureInfo source = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    source.texture = mirror;
    WGPUTexelCopyBufferInfo target = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    target.buffer = readback;
    target.layout.bytesPerRow = ROW;
    target.layout.rowsPerImage = HEIGHT;
    WGPUExtent3D size = {WIDTH, HEIGHT, 1};
    wgpuCommandEncoderCopyTextureToBuffer(encoder, &source, &target, &size);
    WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, NULL);
    WGPUQueue queue = wgpuDeviceGetQueue(device);
    wgpuQueueSubmit(queue, 1, &commands);
    wgpuQueueRelease(queue);
    wgpuCommandBufferRelease(commands);
    wgpuCommandEncoderRelease(encoder);
    pending_snapshot = true;
    if (!mset_gpu_snapshot(projector, WGPUCallbackMode_AllowProcessEvents, snapshot,
                           (void *)(uintptr_t)pass))
        failed = true;
    pending = true;
    wgpuBufferMapAsync(readback, WGPUMapMode_Read, 0, ROW * HEIGHT,
                       (WGPUBufferMapCallbackInfo){
                           .mode = WGPUCallbackMode_AllowProcessEvents, .callback = mapped
                       });
}

static void finish(void) {
    if (projector) {
        mset_gpu_destroy(projector);
        wgpuBufferRelease(readback);
        wgpuTextureViewRelease(mirror_view);
        wgpuTextureRelease(mirror);
    }
    if (device) wgpuDeviceRelease(device);
    if (adapter) wgpuAdapterRelease(adapter);
    wgpuInstanceRelease(instance);
    if (!failed) puts("MSet GPU projector: 60 exact palette and zoom RGBA pixels in each of display and snapshot");
}

static bool tick(void) {
    wgpuInstanceProcessEvents(instance);
    if (failed || (pass == 4 && !pending_snapshot)) return false;
    if (device && !projector) begin();
    if (projector && !pending && !pending_snapshot) render();
    return true;
}

#ifdef __EMSCRIPTEN__
static void frame(void) {
    if (tick()) return;
    finish();
    emscripten_cancel_main_loop();
    emscripten_force_exit(failed);
}
#endif

int main(void) {
    instance = wgpuCreateInstance(NULL);
    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
#ifdef __APPLE__
    options.backendType = WGPUBackendType_Metal;
#endif
    wgpuInstanceRequestAdapter(instance, &options, (WGPURequestAdapterCallbackInfo){
        .mode = WGPUCallbackMode_AllowProcessEvents, .callback = adapter_ready
    });
#ifdef __EMSCRIPTEN__
    emscripten_set_main_loop(frame, 0, 0);
#else
    for (unsigned i = 0; tick(); i++) {
        if (i == 10000) { failed = true; break; }
        nanosleep(&(struct timespec){0, 1000000}, NULL);
    }
    finish();
#endif
    return failed;
}
