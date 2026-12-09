// The browser owns the frame loop. Only this canvas is bound to CUI's GL renderer.
#include <emscripten/html5_webgl.h>
#include <GLES3/gl3.h>
#include <cui/cui.h>
#include <cui/cui_render.h>

static cui_gl_renderer *renderer;
static cui_ctx *controls;
extern void footer_web_draw(cui_ctx *ui, float width, float height, float reveal);

extern void footer_bind_wheel(cui_ctx *ui);

int footer_init(void) {
    EmscriptenWebGLContextAttributes attrs;
    emscripten_webgl_init_context_attributes(&attrs);
    attrs.majorVersion = 2;
    attrs.alpha = true;
    attrs.antialias = false;
    attrs.depth = false;
    attrs.stencil = false;
    attrs.premultipliedAlpha = true;
    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE gl = emscripten_webgl_create_context("#controls-overlay", &attrs);
    if (gl <= 0 || emscripten_webgl_make_context_current(gl) != EMSCRIPTEN_RESULT_SUCCESS) return 0;
    renderer = cui_gl_create(emscripten_webgl_get_proc_address);
    if (!renderer) return 0;
    controls = cui_create(&(cui_ctx_desc){.renderer = cui_gl_iface(renderer), .theme = CUI_THEME_DARK});
    if (!controls) return 0;
    footer_bind_wheel(controls);
    return 1;
}
float footer_frame(float w, float h, float ratio, float dt, float reveal, int reduced_motion) {
    cui_set_viewport(controls, w, h, ratio);
    cui_set_reduced_motion(controls, reduced_motion);
    cui_begin_frame(controls, dt);
    footer_web_draw(controls, w, h, reveal);
    cui_end_frame(controls);
    glClearColor(0,0,0,0);
    glClear(GL_COLOR_BUFFER_BIT);
    cui_gl_render(renderer,cui_get_draw_data(controls),false);
    return cui_needs_redraw(controls) ? 0 : cui_next_wakeup(controls);
}
void footer_pointer(float x,float y,int button) {
    cui_input_mouse_move(controls,x,y);
    if (button>=0) cui_input_mouse_button(controls,CUI_MOUSE_LEFT,button!=0);
}
void footer_key(int key, int down, int mods) { cui_input_key(controls,key,down,mods); }
void footer_leave(void) { cui_input_mouse_leave(controls); }
void footer_focus(int active) { cui_input_focus(controls,active); }
