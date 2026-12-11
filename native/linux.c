// X11 desktop services for the native x2cui viewer.
#include "host.h"
#include "app-identity.h"
#include <cui/cui.h>
#include <cui/cui_render.h>
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gio/gio.h>
#include <glib/gstdio.h>
#include <string.h>
#include <unistd.h>

static Display *display(void *window) {
    static Display *connection;
    if (window && !connection) connection = XOpenDisplay(NULL);
    return window ? connection : NULL;
}

// X11 touchpads navigate through the viewer's regular scroll and drag input.
void *mset_install_pinch(void *window, mset_pinch_fn pinch, void *user) { return NULL; }
void mset_remove_pinch(void *monitor) {}

void mset_fullscreen(void *window) {
    Display *d = display(window);
    if (!d) return;
    XEvent e = {0};
    e.xclient.type = ClientMessage;
    e.xclient.window = (Window)(uintptr_t)window;
    e.xclient.message_type = XInternAtom(d, "_NET_WM_STATE", False);
    e.xclient.format = 32;
    e.xclient.data.l[0] = 2; // EWMH toggle
    e.xclient.data.l[1] = XInternAtom(d, "_NET_WM_STATE_FULLSCREEN", False);
    e.xclient.data.l[3] = 1; // application request
    XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, &e);
    XFlush(d);
}

bool mset_is_fullscreen(void *window) {
    Display *d = display(window);
    if (!d) return false;
    Atom type, full = XInternAtom(d, "_NET_WM_STATE_FULLSCREEN", False);
    int format;
    unsigned long count, rest;
    unsigned char *data = NULL;
    bool found = false;
    if (XGetWindowProperty(d, (Window)(uintptr_t)window, XInternAtom(d,"_NET_WM_STATE",False),
                           0, 256, False, XA_ATOM, &type, &format, &count, &rest, &data) == Success
        && type == XA_ATOM && format == 32) {
        for (unsigned long i = 0; i < count; i++) if (((Atom *)data)[i] == full) found = true;
    }
    if (data) XFree(data);
    return found;
}

void mset_open_url(const char *url) {
    g_autoptr(GError) error = NULL;
    if (!g_app_info_launch_default_for_uri(url, NULL, &error)) g_warning("%s",error->message);
}

static char *view_url(const char *fragment, bool embed) {
    const char *base = g_getenv("MSET_VIEWER_URL");
    g_autofree char *relative = g_strdup_printf("%s#%s", embed ? "still.html" : "./?full", fragment);
    return g_uri_resolve_relative(base ? base : APP_HOMEPAGE, relative, G_URI_FLAGS_ENCODED, NULL);
}

void mset_copy_view(void *ui, const char *fragment, bool embed) {
    g_autofree char *url = view_url(fragment, embed);
    if (!url) return;
    g_autofree char *markup = embed ? g_markup_printf_escaped(
        "<iframe src=\"%s\" title=\"Mandelbrot viewer\" width=\"640\" height=\"427\" style=\"border:0\" "
        "allow=\"fullscreen; clipboard-write; web-share\" allowfullscreen></iframe>", url) : NULL;
    cui_set_clipboard_text(ui, embed ? markup : url);
}

void mset_save_image(const void *pixels, int width, int height) {
    char *argv[] = {"zenity","--file-selection","--save","--confirm-overwrite","--filename=mandelbrot.png",NULL};
    g_autofree char *path = NULL;
    g_autoptr(GError) error = NULL;
    int status;
    if (!g_spawn_sync(NULL, argv, NULL, G_SPAWN_SEARCH_PATH, NULL, NULL, &path, NULL, &status, &error)) {
        g_warning("%s",error->message);
        return;
    }
    if (status == 0 && !cui_write_png(g_strchomp(path), pixels, width, height, width * 4))
        g_warning("Could not save the PNG.");
}

void mset_post(void *window, const char *fragment, const void *pixels, int width, int height) {
    g_autofree char *url = view_url(fragment,false);
    if (!url) return;
    g_autofree char *dir = g_dir_make_tmp("mset-share-XXXXXX",NULL);
    if (!dir) return;
    g_autofree char *path = g_build_filename(dir,"mandelbrot.png",NULL);
    if (!cui_write_png(path,pixels,width,height,width*4)) { g_rmdir(dir); return; }
    char *argv[] = {"xdg-email","--subject","Mandelbrot view","--body",url,"--attach",path,NULL};
    g_autoptr(GError) error = NULL;
    if (!g_spawn_async(NULL,argv,NULL,G_SPAWN_SEARCH_PATH,NULL,NULL,NULL,&error)) {
        g_warning("%s",error->message);
        g_remove(path);
        g_rmdir(dir);
    }
}

typedef struct {
    GMutex mutex;
    GCond complete;
    bool finished;
    void (*run)(void *);
    void *batch;
} Job;

static void compute(gpointer data, gpointer unused) {
    Job *job = data;
    job->run(job->batch);
    g_mutex_lock(&job->mutex);
    job->finished = true;
    g_cond_signal(&job->complete);
    g_mutex_unlock(&job->mutex);
}

void *mset_submit(void (*run)(void *), void *batch) {
    static GThreadPool *pool;
    if (!pool) pool = g_thread_pool_new(compute, NULL, g_get_num_processors(), FALSE, NULL);
    Job *job = g_new0(Job,1);
    g_mutex_init(&job->mutex);
    g_cond_init(&job->complete);
    job->run = run;
    job->batch = batch;
    if (pool) {
        g_autoptr(GError) error = NULL;
        if (!g_thread_pool_push(pool,job,&error)) g_error("Could not schedule refinement: %s",error->message);
    } else compute(job,NULL);
    return job;
}

bool mset_wait(void *data, int64_t nanoseconds) {
    Job *job = data;
    g_mutex_lock(&job->mutex);
    if (nanoseconds > 0) {
        gint64 deadline = g_get_monotonic_time() + (nanoseconds + 999) / 1000;
        while (!job->finished && g_cond_wait_until(&job->complete,&job->mutex,deadline)) {}
    }
    bool finished = job->finished;
    g_mutex_unlock(&job->mutex);
    return finished;
}

void mset_join(void *data) {
    Job *job = data;
    g_mutex_lock(&job->mutex);
    while (!job->finished) g_cond_wait(&job->complete,&job->mutex);
    g_mutex_unlock(&job->mutex);
    g_cond_clear(&job->complete);
    g_mutex_clear(&job->mutex);
    g_free(job);
}
