#include "app-identity.h"
#import <AppKit/AppKit.h>
#import "host.h"

void *mset_install_pinch(void *window, mset_pinch_fn pinch, void *user) {
    NSWindow *owner = (__bridge NSWindow *)window;
    __block bool active = false;
    id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMagnify
        handler:^NSEvent *(NSEvent *event) {
            if (event.window != owner) return event;
            NSPoint p = [owner.contentView convertPoint:event.locationInWindow fromView:nil];
            NSEventPhase phase = event.phase;
            bool begin = !active || (phase & NSEventPhaseBegan);
            bool end = phase == NSEventPhaseNone || (phase & (NSEventPhaseEnded | NSEventPhaseCancelled));
            active = !end;
            double factor = (phase & NSEventPhaseCancelled) ? 1 : fmax(.01, 1 + event.magnification);
            pinch(user, p.x, p.y, factor, begin, end);
            return nil;
        }];
    return (__bridge_retained void *)monitor;
}

void mset_remove_pinch(void *monitor) {
    if (monitor) [NSEvent removeMonitor:(__bridge_transfer id)monitor];
}

void mset_fullscreen(void *window) { [(__bridge NSWindow *)window toggleFullScreen:nil]; }
bool mset_is_fullscreen(void *window) {
    return ([(__bridge NSWindow *)window styleMask] & NSWindowStyleMaskFullScreen) != 0;
}
void mset_open_url(const char *url) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@(url)]];
}

static NSString *viewURL(const char *fragment, BOOL embedded) {
    NSString *base = NSProcessInfo.processInfo.environment[@"MSET_VIEWER_URL"] ?: @APP_HOMEPAGE;
    NSURL *page = [NSURL URLWithString:(embedded ? @"still.html" : @"./") relativeToURL:[NSURL URLWithString:base]];
    return [NSString stringWithFormat:@"%@%@#%s", page.absoluteString, embedded ? @"" : @"?full", fragment];
}

void mset_copy_view(void *ui, const char *fragment, bool embed) {
    NSString *text = viewURL(fragment, embed);
    if (embed) {
        text = [text stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
        text = [text stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
        text = [NSString stringWithFormat:@"<iframe src=\"%@\" title=\"Mandelbrot viewer\" width=\"640\" height=\"427\" style=\"border:0\" allow=\"fullscreen; clipboard-write; web-share\" allowfullscreen></iframe>", text];
    }
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
}

static NSBitmapImageRep *bitmap(const void *pixels, int width, int height) {
    NSBitmapImageRep *image = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:width*4 bitsPerPixel:32];
    if (image.bitmapData) memcpy(image.bitmapData, pixels, (size_t)width*height*4);
    return image;
}

void mset_save_image(const void *pixels, int width, int height) {
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.nameFieldStringValue = @"mandelbrot.png";
    if ([panel runModal] != NSModalResponseOK) return;
    NSData *data = [bitmap(pixels,width,height) representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSError *error = nil;
    if (![data writeToURL:panel.URL options:NSDataWritingAtomic error:&error] && error)
        [NSApp presentError:error];
}

void mset_post(void *window, const char *fragment, const void *pixels, int width, int height) {
    NSImage *image = [NSImage new];
    [image addRepresentation:bitmap(pixels,width,height)];
    NSSharingServicePicker *picker = [[NSSharingServicePicker alloc] initWithItems:@[
        image, [NSURL URLWithString:viewURL(fragment, NO)]]];
    NSView *view = [(__bridge NSWindow *)window contentView];
    [picker showRelativeToRect:view.bounds ofView:view preferredEdge:NSMaxYEdge];
}

// The UI owns each batch until the group finishes. Workers only write their batch.
void *mset_submit(void (*run)(void *), void *batch) {
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(batch); });
    return (__bridge_retained void *)group;
}

bool mset_wait(void *group, int64_t nanoseconds) {
    return dispatch_group_wait((__bridge dispatch_group_t)group, dispatch_time(DISPATCH_TIME_NOW, nanoseconds)) == 0;
}

void mset_join(void *group) {
    dispatch_group_t owned = (__bridge_transfer dispatch_group_t)group;
    dispatch_group_wait(owned, DISPATCH_TIME_FOREVER);
}
