/* footer-host.x -- draw CUI controls on a transparent browser canvas

   The renderer and footer have separate Wasm instances. JavaScript owns
   the frame loop and schedules the next wakeup returned by CUI.
*/
#include "footer-bridge.x"
#include <emscripten/html5_webgl.h>
#include <GLES3/gl3.h>
#include <cui/cui_render.h>

static cui_gl_renderer *renderer;
static Ui ui;

int footer_init(bool app_menu) {
  footer_app_menu(app_menu);
  EmscriptenWebGLContextAttributes attrs;
  emscripten_webgl_init_context_attributes(&attrs);
  attrs.majorVersion = 2;
  attrs.alpha = true;
  attrs.antialias = false;
  attrs.depth = false;
  attrs.stencil = false;
  attrs.premultipliedAlpha = true;
  EMSCRIPTEN_WEBGL_CONTEXT_HANDLE gl = emscripten_webgl_create_context("#controls-overlay", &attrs);
  if (gl <= 0 || emscripten_webgl_make_context_current(gl) != EMSCRIPTEN_RESULT_SUCCESS)
    return 0;

  renderer = cui_gl_create(emscripten_webgl_get_proc_address);
  if (!renderer) return 0;
  cui_ctx_desc desc = {.renderer = cui_gl_iface(renderer), .theme = CUI_THEME_DARK};
  ui = cui_create(&desc);
  if (!ui) return 0;
  footer_bind_wheel(ui);
  return 1;
}

float footer_frame(float w, float h, float ratio, float dt, double now, int reduced_motion) {
  cui_set_viewport(ui, w, h, ratio);
  cui_set_reduced_motion(ui, reduced_motion);
  cui_begin_frame(ui, dt);
  footer_web_draw(ui, w, h, now);
  cui_end_frame(ui);
  glClearColor(0, 0, 0, 0);
  glClear(GL_COLOR_BUFFER_BIT);
  cui_gl_render(renderer, cui_get_draw_data(ui), false);
  return cui_needs_redraw(ui) ? 0 : cui_next_wakeup(ui);
}

void footer_key(int key, int down, int mods) => cui_input_key(ui, key, down, mods);
void footer_focus(int active) => cui_input_focus(ui, active);
