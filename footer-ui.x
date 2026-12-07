import "x2cui" with Ui;
#include "footer.x"
#include <stdio.h>
#include <string.h>
#include <time.h>

// These IDs also identify the equivalent accessible controls in footer.js.
enum { HOME=1, PREVIOUS, NEXT, RAMP, TRAY, FULLSCREEN, DEPTH, INFO,
       COPY_LINK, COPY_EMBED, AUTHOR_LINK, X2C_LINK, DOWNLOAD_IMAGE, POST_VIEW, STOPS, CYCLES, PHASE, SATURATION, CONTRAST, BRIGHTNESS,
       ACCEPT_PALETTE, RESET_PALETTE, CANCEL_PALETTE, CONTROL_COUNT };
static cui_rect bounds[CONTROL_COUNT];
static Ui context;
static unsigned events;
static int fps, cap=65536, live=1, native_full, at_home;
static float depth;
static double magnification=1;
static MapSettings opening;
static MapSettings *editing;
static bool close_palette, dismissing_tray;
static unsigned char ramp_colors[24*4];
static float ramp_positions[24];
static int ramp_count;
void footer_set_ramp_count(int count) { ramp_count = count; }
unsigned char *footer_colors(void) {return ramp_colors;}
float *footer_positions(void) {return ramp_positions;}
static int mirror_focus;
// footer.js reports what a Post click did: 1 copied the image, 2 could not.
static int post_notice;
void footer_post_notice(int notice) { post_notice = notice; }
void footer_mirror_focus(int id) { mirror_focus = id; }
static void highlight(Ui ui,int id) {
  if(id == mirror_focus && bounds[id].w > 0)
    cui_draw_rect_border(ui,bounds[id],CUI_CORNERS(3),CUI_RGBA(0),CUI_RGB(0xc9dfff),2);
}
static void mark(Ui ui,int id) {
  bounds[id] = ui.last_rect();
  highlight(ui,id);
}
static void changed(int id) {events |= 1u << id;}
unsigned footer_events(void) {unsigned result=events; events=0; return result;}
cui_rect *footer_bounds(void) {return bounds;}
int footer_popup(void) {
  return context ? (context.popover_is_open("info") ? 1 : 0) | (context.popover_is_open("palette") ? 2 : 0) : 0;
}
int footer_over_panel(float x,float y) {
  const char *ids[] = {"info","palette"};
  for(int i=0;i<2;i++) {
    if(!context.popover_is_open(ids[i])) continue;
    cui_rect r = cui_get_rect(context,cui_make_id(context,ids[i]));
    if(x>=r.x && x<r.x+r.w && y>=r.y && y<r.y+r.h) return 1;
  }
  return 0;
}
int footer_over_info(float x,float y) {
  if(!context) return 0;
  cui_rect pill=cui_get_rect(context,cui_make_id(context,"info-pill"));
  return x>=pill.x && x<pill.x+pill.w && y>=pill.y && y<pill.y+pill.h;
}
void footer_stats(int frames,double zoom,int limit,float position,int mask,int full,int home) {
  fps=frames; magnification=zoom; cap=limit; depth=position; live=mask; native_full=full; at_home=home;
}
float footer_value(int id) { return id == DEPTH ? depth : live; }

static void restore_palette(void) {
  if(editing) {
    *editing = opening;
    changed(RESET_PALETTE);
  }
}

void footer_adjust(int id,int v) {
  MapSettings *s=mandelbrot_footer_state();
  switch(id) {
    case RAMP:case PHASE:
      if ((v%360+360)%360 == (int)s->rotation) return;
      mandelbrot_footer_rotate(v);
      break;
    case STOPS:s->stops=fmax(2,fmin(24,v));break;
    case CYCLES:s->cycles=fmax(1,fmin(10,v));break;
    case SATURATION:s->saturation=fmax(0,fmin(200,v));break;
    case CONTRAST:s->contrast=fmax(0,fmin(200,v));break;
    case BRIGHTNESS:s->brightness=fmax(0,fmin(200,v));break;
    case RESET_PALETTE:restore_palette();return;
    case ACCEPT_PALETTE:editing=NULL;close_palette=true;return;
    case CANCEL_PALETTE:restore_palette();editing=NULL;close_palette=true;return;
    case INFO:context.popover_close("palette");context.popover_toggle("info");return;
    case TRAY:
      context.popover_close("info");
      if(!context.popover_is_open("palette")) {
        editing=s;
        opening=*s;
      }
      context.popover_toggle("palette");
      return;
  }
  changed(id);
}
static void paint_ramp(Ui ui,cui_rect r,void *unused) {
  MapSettings *s=mandelbrot_footer_state();
  if(ramp_count < 2 || ramp_count > 24) return;
  for(int x=0;x<ceilf(r.w);x++) {
    double t=(x+.5)/fmax(1,r.w)*s->cycles-s->rotation/360.;
    t-=floor(t);
    int i=0;
    while(i+1<ramp_count && ramp_positions[i+1]<=t)i++;
    int j=(i+1)%ramp_count;
    double f=(t-ramp_positions[i])/fmax(.000001,(j?ramp_positions[j]:1)-ramp_positions[i]);
    float rgb[3];
    for(int c=0;c<3;c++)rgb[c]=ramp_colors[4*i+c]+(ramp_colors[4*j+c]-ramp_colors[4*i+c])*f;
    float y=.2126*rgb[0]+.7152*rgb[1]+.0722*rgb[2];
    for(int c=0;c<3;c++)rgb[c]=fmin(255,fmax(0,y+(rgb[c]-y)*s->saturation/100)*s->brightness/100);
    // Shorten only the outer four columns to follow the semicircular ends.
    float edge=fmaxf(0,4-fminf(x+.5f,r.w-x-.5f));
    float half=edge>0 ? sqrtf(fmaxf(0,16-edge*edge)) : 4;
    ui.draw_rect(cui_rect.of(x:r.x+x,y:r.y+r.h/2-half,w:fminf(1,r.w-x),h:2*half),CUI_CORNERS(0),(cui_color){rgb[0],rgb[1],rgb[2],255});
  }
}
static void ramp(Ui ui) {
  static float origin;
  static int angle;
  static bool dragging;
  cui_canvas_result hit=ui.canvas_input("palette-ramp",CUI_FILL,CUI_PX(30),paint_ramp,NULL,0);
  bounds[RAMP]=hit.rect;
  highlight(ui,RAMP);
  if(hit.pressed && !dragging) {
    origin = ui.mouse_pos().x;
    angle = mandelbrot_footer_state()->rotation;
    dragging = true;
    cui_request_component_focus(ui,ui.last_id());
  }
  if(dragging && ui.mouse_down(CUI_MOUSE_LEFT))
    footer_adjust(RAMP,angle+roundf(360*mandelbrot_footer_state()->cycles*(ui.mouse_pos().x-origin)/fmaxf(1,hit.rect.w)));
  else dragging=false;
  if(cui_component_has_input(ui,ui.last_id())) {
    int value=mandelbrot_footer_state()->rotation;
    if(ui.key_pressed(CUI_KEY_LEFT))footer_adjust(RAMP,value-5);
    if(ui.key_pressed(CUI_KEY_RIGHT))footer_adjust(RAMP,value+5);
    if(ui.key_pressed(CUI_KEY_HOME))footer_adjust(RAMP,0);
    if(ui.key_pressed(CUI_KEY_END))footer_adjust(RAMP,359);
  }
}
// Match the stock slider's 22-point hit area and its nine-point end insets.
static void paint_depth(Ui ui,cui_rect r,void *unused) {
  float cy=r.y+r.h/2;
  float cx=r.x+9+depth*(r.w-18);
  ui.draw_rect(cui_rect.of(x:r.x,y:cy-1,w:r.w,h:2),CUI_CORNERS(1),CUI_RGBA(0xebe5df48));
  ui.draw_rect(cui_rect.of(x:r.x,y:cy-1,w:cx-r.x,h:2),CUI_CORNERS(1),CUI_RGBA(0xf1e9df79));
  cui_draw_circle(ui,(cui_vec2){cx,cy},5,CUI_RGBA(0xf9f2e7c4));
}
static void zoom_slider(Ui ui) {
  cui_canvas_result hit=ui.canvas_input("zoom-depth",CUI_FILL,CUI_PX(22),paint_depth,NULL,0);
  float value=depth;
  if(hit.pressed && ui.mouse_down(CUI_MOUSE_LEFT) && hit.rect.w>18) {
    if(cui_mouse_clicked(ui,CUI_MOUSE_LEFT)) cui_request_component_focus(ui,ui.last_id());
    value=(ui.mouse_pos().x-hit.rect.x-9)/(hit.rect.w-18);
  }
  if(cui_component_has_input(ui,ui.last_id())) {
    float step=(cui_key_mods(ui)&CUI_MOD_SHIFT) ? .01f : .001f;
    if(ui.key_pressed(CUI_KEY_LEFT) || ui.key_pressed(CUI_KEY_DOWN)) value-=step;
    if(ui.key_pressed(CUI_KEY_RIGHT) || ui.key_pressed(CUI_KEY_UP)) value+=step;
    if(ui.key_pressed(CUI_KEY_HOME)) value=0;
    if(ui.key_pressed(CUI_KEY_END)) value=1;
  }
  if(value!=depth) {
    value=roundf(fminf(1,fmaxf(0,value))*1000)/1000;
    if(value!=depth) {depth=value;changed(DEPTH);}
  }
  mark(ui,DEPTH);
  if(cui_focus_visible(ui,ui.last_id()))
    cui_draw_rect_border(ui,hit.rect,CUI_CORNERS(3),CUI_RGBA(0),CUI_RGB(0xc9dfff),1);
}
static void dial(Ui ui,int id,const char *label,unsigned val,int low,int high,int reset,float size,const char *unit) {
  float value=val;
  ui.column (width:62,align:center) {
    if(ui.knob(label,value,low,high,step:1,reset:reset,size:size,unit:unit))footer_adjust(id,lroundf(value));
    mark(ui,id);
  }
}
static void first_dials(Ui ui,float size) {
  MapSettings *s=mandelbrot_footer_state();
  dial(ui,STOPS,"Stops",s->stops,2,24,DEFAULT_STOPS,size,"");
  dial(ui,CYCLES,"Cycles",s->cycles,1,10,DEFAULT_CYCLES,size,"");
  dial(ui,PHASE,"Phase",s->rotation,0,359,0,size,"°");
}
static void last_dials(Ui ui,float size) {
  MapSettings *s=mandelbrot_footer_state();
  dial(ui,SATURATION,"Saturation",s->saturation,0,200,100,size,"%");
  dial(ui,CONTRAST,"Contrast",s->contrast,0,200,100,size,"%");
  dial(ui,BRIGHTNESS,"Brightness",s->brightness,0,200,100,size,"%");
}
static void actions(Ui ui) {
  if(ui.icon_button(x,size:sm,tooltip:"Cancel palette changes"))footer_adjust(CANCEL_PALETTE,0);
  mark(ui,CANCEL_PALETTE);
  if(ui.icon_button(undo_2,size:sm,tooltip:"Restore opening values"))footer_adjust(RESET_PALETTE,0);
  mark(ui,RESET_PALETTE);
  if(ui.icon_button(check,size:sm,tooltip:"Accept palette changes"))footer_adjust(ACCEPT_PALETTE,0);
  mark(ui,ACCEPT_PALETTE);
}
static void tray(Ui ui,bool compact,bool actions_below,float size) {
  ui.row (width:fill,gap:4,align:center,justify:center) {
    if(compact) {
      ui.column (gap:4) {
        ui.row (gap:4,align:center) {first_dials(ui,size);}
        ui.box (width:fill,height:1,bg:CUI_RGBA(0xffffff38)) {}
        ui.row (gap:4) {last_dials(ui,size);}
      }
    } else {
      first_dials(ui,size);
      ui.box (width:1,height:size,bg:CUI_RGBA(0xffffff38)) {}
      last_dials(ui,size);
    }
    if(!actions_below) ui.column (gap:2) {actions(ui);}
  }
  if(actions_below) ui.row (width:fill,gap:4,justify:center) {actions(ui);}
}
// The last copy action and when it happened, so its row can confirm the copy briefly.
// The wall clock times it, because the host caps each frame's step after idle.
static int copied;
static double copied_at;
static double seconds(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC,&t);
  return t.tv_sec + t.tv_nsec * 1e-9;
}
// A row in the info card: a leading icon, a title and a description.
// The whole row is the button. The browser does the work, because only it knows the page URL.
static void action(Ui ui,int id,const char *icon,const char *title,const char *detail,bool brief) {
  double since = seconds() - copied_at;
  bool done = copied == id && since < 1.5;
  if(done) cui_request_wakeup(ui,(float)(1.5 - since));
  if(ui.list_item(title,icon:done ? CUI_ICON_CHECK : icon,subtitle:brief ? NULL : done ? "Copied" : detail)) {
    changed(id);
    if(id == COPY_LINK || id == COPY_EMBED) {copied=id; copied_at=seconds();}
  }
  mark(ui,id);
}
void footer_draw(Ui ui,float width,float height,float reveal) {
  context=ui;
  if(!ui.popover_is_open("info")) post_notice=0;
  if(editing && cui_mouse_clicked(ui,CUI_MOUSE_LEFT)) {
    cui_vec2 p=ui.mouse_pos();
    cui_rect b=bounds[TRAY];
    dismissing_tray=p.x>=b.x && p.x<b.x+b.w && p.y>=b.y && p.y<b.y+b.h;
  }
  memset(bounds,0,sizeof bounds);
  // A short canvas cannot fit the info card below its button at normal spacing.
  bool tight = height < 400;
  ui.column (width:fill,height:fill) {
    ui.row (width:fill,pad:6,justify:end) {
      cui_vec2 mouse=ui.mouse_pos();
      bool emphasized=footer_over_info(mouse.x,mouse.y) || mirror_focus==INFO || ui.popover_is_open("info");
      float emphasis=cui_animate_spring(ui,cui_make_id(ui,"info-emphasis"),emphasized ? 1 : 0,.16f,0);
      cui_color background=CUI_RGBA(0x0e0f1200);
      background.a=(unsigned char)(150*emphasis);
      ui.box (id:"info-pill",dir:row,align:center,radius:14,bg:background,opacity:.6f+.4f*emphasis) {
        if(ui.icon_button(info,size:sm,tooltip:"About"))footer_adjust(INFO,0);
        mark(ui,INFO);
        ui.popover ("info",width:fminf(300,width-20),placement:bottom_end,pad:tight ? 10 : 14,gap:tight ? 3 : 6) {
          ui.heading("The Mandelbrot set",4);
          // Short canvases drop the row descriptions, and the smallest drop the instructions too.
          bool brief = tight;
          if(height >= 280) ui.secondary("Drag to pan. Scroll or pinch to zoom. Edit the color map at the bottom.");
          if(!tight) ui.gap(4);
          ui.column (width:fill,gap:0) {
            const char *posted = post_notice == 1 ? "Image copied. Paste it into your post."
              : post_notice == 2 ? "Use Download image to attach a picture." : "Share this view";
            action(ui,POST_VIEW,CUI_ICON_SHARE_2,"Social post",posted,brief);
            action(ui,COPY_LINK,CUI_ICON_LINK,"Copy link","Opens this view as a full page",brief);
            action(ui,COPY_EMBED,CUI_ICON_CODE,"Copy embed","An iframe for your own page",brief);
            action(ui,DOWNLOAD_IMAGE,CUI_ICON_DOWNLOAD,"Download image","Saves this view as a PNG",brief);
          }
          if(!tight) ui.gap(4);
          ui.row (width:fill,wrap:true,gap:4,align:center) {
            ui.secondary("Made by");
            if(ui.link("GWF"))changed(AUTHOR_LINK);
            mark(ui,AUTHOR_LINK);
            ui.secondary("in");
            ui.row (gap:0,align:center) {
              if(ui.link("x2c"))changed(X2C_LINK);
              mark(ui,X2C_LINK);
              ui.secondary(".");
            }
          }
        }
      }
    }
    ui.spacer();
    ui.column (width:fill,bg:CUI_RGBA(0x0e0f12e6),pad_x:6) {
      // Each dial gets 62 points for its label. Allow four points between
      // columns, 30 for the actions and ten points of padding at each edge.
      bool compact = width < 463;
      bool actions_below = width < 265;
      if(ui.popover_is_open("palette")) {
        // Anchor the floating tray to the full toolbar width.
        ui.canvas("palette-anchor",CUI_FILL,CUI_PX(1),NULL,NULL,0);
        ui.popover ("palette",placement:top,pad:10,gap:4,width:actions_below ? 219 : compact ? 253 : 451) {
          tray(ui,compact,actions_below,width<600 ? 34 : 44);
        }
      }
      if(!ui.popover_is_open("palette")) {
        zoom_slider(ui);
      }
      if(reveal>0) ui.box (width:fill,height:34*reveal,clip:true) {
        ui.row (width:fill,height:34,gap:2,pad_bottom:4,align:center) {
          if(ui.icon_button(house,size:sm,tooltip:at_home?"Fly back to deepest view":"Fly home"))changed(HOME);
          mark(ui,HOME);
          if(ui.icon_button(chevron_left,size:sm,disabled:mandelbrot_footer_state()->index==0,tooltip:"Previous palette"))changed(PREVIOUS);
          mark(ui,PREVIOUS);
          if(ui.icon_button(chevron_right,size:sm,tooltip:"Next palette"))changed(NEXT);
          mark(ui,NEXT);
          ui.box (width:fill,pad_x:6){ramp(ui);}
          if(ui.icon_button(sliders_horizontal,size:sm,tooltip:"Palette settings"))footer_adjust(dismissing_tray ? CANCEL_PALETTE : TRAY,0);
          mark(ui,TRAY);
          if(ui.icon_button(maximize_2,size:sm,tooltip:native_full?"Exit fullscreen":"Enter fullscreen"))changed(FULLSCREEN);
          mark(ui,FULLSCREEN);
        }
      }
    }
  }
  if(!ui.mouse_down(CUI_MOUSE_LEFT)) dismissing_tray=false;
  // Popup actions run inside a scoped widget ID. Close the outer popover
  // here, in the same ID scope where it was opened.
  if(close_palette) {
    ui.popover_close("palette");
    close_palette=false;
  }
  if(editing && !ui.popover_is_open("palette")) {
    restore_palette();
    editing=NULL;
  }
}
