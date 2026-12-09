#ifndef MSET_HOST_H
#define MSET_HOST_H
#include <stdbool.h>
#include <stdint.h>

bool mset_palette(unsigned seed, unsigned count, unsigned contrast,
                  unsigned char *colors, float *positions);
typedef void (*mset_pinch_fn)(void *user, double x, double y, double factor, bool begin, bool end);
void *mset_install_pinch(void *window, mset_pinch_fn pinch, void *user);
void mset_remove_pinch(void *monitor);
void mset_fullscreen(void *window);
bool mset_is_fullscreen(void *window);
void mset_open_url(const char *url);
void mset_copy_view(void *ui, const char *fragment, bool embed);
void mset_save_image(const void *pixels, int width, int height);
void mset_post(void *window, const char *fragment, const void *pixels, int width, int height);
void *mset_submit(void (*run)(void *), void *batch);
bool mset_wait(void *group, int64_t nanoseconds);
void mset_join(void *group);
#endif
