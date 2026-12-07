// Draw the production controls with a fixed palette and camera.
import "x2cui" with Offscreen, Ui;
#include "../footer-ui.x"

int main(int argc, char **argv) {
  if (argc != 2) return 1;
  ColorRamp ramp = {.count = DEFAULT_STOPS};
  for (int i = 0; i < DEFAULT_STOPS; i++) {
    ramp.positions[i] = (float)i / DEFAULT_STOPS;
    ramp.colors[i] = (cui_color){(i*53) % 256, (i*23) % 256, 255-i*15, 255};
  }
  const int widths[] = {1094,480,320};
  const int heights[] = {688,320,240};
  for (int layout = 0; layout < 3; layout++) {
    int width = widths[layout], height = heights[layout];
    for (int shot = 0; shot < 3; shot++) {
      if(layout == 2 && shot == 0) continue;
      Offscreen screen = auto Offscreen.open(width, height);
      Ui ui = screen.ui();
      ui.set_viewport(width,height,1);
      ui.set_theme(CUI_THEME_DARK);
      footer_set_view(.65, false, false);
      for (int i = 0; i < 45; i++) {
        screen.begin();
        footer_draw(ui, (cui_vec2){width, height}, 1, ramp);
        if (i == 1 && (shot == 1 || shot == 2)) footer_adjust(shot == 1 ? TRAY : INFO,0);
        screen.end();
      }
      const char *names[] = {"footer","tray","info"};
      screen.write_png(String.format("%s/%d-%s.png", argv[1], width, names[shot]));
    }
  }
  return 0;
}
