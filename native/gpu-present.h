#pragma once
#include <cui/cui.h>
#include <cui/cui_app.h>
#include <stdint.h>

typedef struct MsetGpuDisplay MsetGpuDisplay;

MsetGpuDisplay *mset_present_open(cui_app *);
void mset_present_image(MsetGpuDisplay *, int width, int height, const cui_color *pixels,
                        bool changed, uint64_t key_revision, const uint16_t *keys,
                        const cui_color *palette, int rows, unsigned palette_revision);
bool mset_present_export(MsetGpuDisplay *, void *window, bool post, const char *fragment);
bool mset_present_pending(const MsetGpuDisplay *);
