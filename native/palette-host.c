#include "host.h"
#include <JavaScriptCore/JavaScript.h>
#include <string.h>

static JSValueRef property(JSGlobalContextRef ctx, JSObjectRef object, const char *name) {
    JSStringRef key = JSStringCreateWithUTF8CString(name);
    JSValueRef value = JSObjectGetProperty(ctx, object, key, NULL);
    JSStringRelease(key);
    return value;
}

static bool copy_array(JSGlobalContextRef ctx, JSObjectRef palette, const char *name,
                       void *destination, size_t bytes) {
    JSObjectRef array = JSValueToObject(ctx, property(ctx, palette, name), NULL);
    if (!array || JSObjectGetTypedArrayByteLength(ctx, array, NULL) != bytes) return false;
    void *data = JSObjectGetTypedArrayBytesPtr(ctx, array, NULL);
    if (data) memcpy(destination, data, bytes);
    return data != NULL;
}

bool mset_palette(unsigned seed, unsigned count, unsigned contrast,
                  unsigned char *colors, float *positions) {
    static JSGlobalContextRef ctx;
    if (!ctx) {
        static const char source[] = {
#include "palette-script.inc"
            , 0
        };
        ctx = JSGlobalContextCreate(NULL);
        JSStringRef script = JSStringCreateWithUTF8CString(source);
        JSValueRef result = JSEvaluateScript(ctx, script, NULL, NULL, 1, NULL);
        JSStringRelease(script);
        if (!result) return false;
    }
    JSObjectRef fn = JSValueToObject(ctx, property(ctx, JSContextGetGlobalObject(ctx), "paletteWithStops"), NULL);
    if (!fn || !JSObjectIsFunction(ctx, fn)) return false;
    JSValueRef args[] = { JSValueMakeNumber(ctx, seed), JSValueMakeNumber(ctx, count),
                          JSValueMakeNumber(ctx, contrast) };
    JSValueRef value = JSObjectCallAsFunction(ctx, fn, NULL, 3, args, NULL);
    if (!value || !JSValueIsObject(ctx, value)) return false;
    JSValueProtect(ctx, value);
    JSObjectRef palette = JSValueToObject(ctx, value, NULL);
    bool ok = copy_array(ctx, palette, "colors", colors, count * 4)
           && copy_array(ctx, palette, "positions", positions, count * sizeof(float));
    JSValueUnprotect(ctx, value);
    return ok;
}
