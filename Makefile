X2C_HOME ?= $(HOME)/.local/x2c
ifdef WASM_DEPS
WASM_PACKAGES ?= $(WASM_DEPS)/packages
WASM_CUI_INCLUDE ?= $(WASM_DEPS)/cui/include
WASM_RUNTIME ?= $(WASM_DEPS)/libx2c.a
endif
WASM_PACKAGES ?= $(X2C_HOME)/packages
WASM_CUI_INCLUDE ?= $(WASM_PACKAGES)/x2cui/wasm/include
WASM_RUNTIME ?= $(X2C_HOME)/lib/wasm/libx2c.a
export X2C_CACHE_DIR := $(CURDIR)/builds/cache
export EM_CACHE ?= $(CURDIR)/builds/em-cache
WASM_CC := $(CURDIR)/web/wasm-cc
STILL_OUTPUT ?= builds/viewer
PORT ?= 4416
X2C := $(X2C_HOME)/bin/x2c
.DEFAULT_GOAL := build
PRESET := builds/palette-defaults.x
SOURCES := mandelbrot.x palettes.x $(PRESET)
ASSETS := default-palette.json still-embed.html still.html shared.js shared-worker.js project.js footer.js share.js palettes.js
SITE_FILES := index.html landing.css landing.js
WEB_FILES := $(ASSETS) $(SITE_FILES) shared.html footer-ui.js footer-ui.wasm render.js render.wasm

.PHONY: build web web-build serve force-link
force-link:

$(PRESET): web/default-palette.json tools/palette-constants.py
	mkdir -p "$(@D)"
	python3 tools/palette-constants.py "$<" "$@"

build: native web-build
web-build: $(addprefix $(STILL_OUTPUT)/,$(ASSETS) $(SITE_FILES)) $(STILL_OUTPUT)/footer-ui.wasm $(STILL_OUTPUT)/render.wasm $(STILL_OUTPUT)/shared.html
	@$(RM) "$(STILL_OUTPUT)/PALETTE-LICENSES.txt"

web: web-build
	python3 tools/serve.py --port "$(PORT)" --open --page still-embed.html "$(STILL_OUTPUT)"

serve: web-build
	python3 tools/serve.py --port "$(PORT)" "$(STILL_OUTPUT)"

$(addprefix $(STILL_OUTPUT)/,$(ASSETS)): $(STILL_OUTPUT)/%: web/%
	mkdir -p "$(STILL_OUTPUT)"
	cp "$<" "$@"

$(addprefix $(STILL_OUTPUT)/,$(SITE_FILES)): $(STILL_OUTPUT)/%: site/%
	mkdir -p "$(STILL_OUTPUT)"
	cp "$<" "$@"

WEB_RENDER_SOURCES := web/render-bridge.x navigation.x render.x $(SOURCES)
WEB_RENDER_EXPORTS := _view_motion_opacity,_view_take_margin,_view_publication,_view_layer_data,_view_project_layers,_view_cache_layers,_view_origin_layer,_view_phases,_view_seek,_view_frame,_view_begin_move,_view_move,_view_scroll,_view_depth,_view_zoom,_view_real,_view_imaginary,_view_slider,_view_colors,_view_positions,_view_palette,_view_adjust,_view_apply_adjustment,_view_color_keys,_view_color_table,_view_table_rows,_view_pixels,_view_present,_view_fading,_view_step,_view_covered,_view_preview_ready,_view_points,_view_jobs,_view_take,_view_run,_view_accept
$(STILL_OUTPUT)/shared.html: web/still.html
	mkdir -p "$(@D)"
	cp "$<" "$@"

ifeq ($(wildcard $(STILL_OUTPUT)/render.js),)
$(STILL_OUTPUT)/render.wasm: force-link
endif
$(STILL_OUTPUT)/render.wasm: $(WEB_RENDER_SOURCES) Makefile web/wasm-cc $(WASM_RUNTIME) $(X2C)
	mkdir -p "$(STILL_OUTPUT)" builds/obj/wasm/renderer
	"$(X2C)" build --kind static-library -O2 -Xcc -msimd128 --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" --build-dir builds/obj/wasm/renderer \
	  --output builds/obj/wasm/librender.a $(WEB_RENDER_SOURCES)
	"$(WASM_CC)" -O2 -msimd128 --no-entry builds/obj/wasm/librender.a "$(WASM_RUNTIME)" -sALLOW_MEMORY_GROWTH=1 \
	  -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web,worker -sEXPORTED_FUNCTIONS=$(WEB_RENDER_EXPORTS) \
	  -sEXPORTED_RUNTIME_METHODS=HEAPU8 -o "$(STILL_OUTPUT)/render.js"

FOOTER_UI_EXPORTS := _footer_init,_footer_frame,_footer_pointer,_footer_key,_footer_mirror_focus,_footer_wheel,_plot_press,_plot_track,_plot_release,_plot_cancel,_footer_leave,_footer_focus,_footer_set_ramp_count,_footer_colors,_footer_positions,_footer_set_view,_footer_adjust,_footer_depth,_footer_seek,_footer_dismiss,_footer_palette_changed,_footer_popup,_footer_over_panel,_footer_over_info,_footer_bounds,_footer_events,_footer_proximity,_footer_hide,_footer_reveal,_footer_over_strip,_footer_keyboard,_footer_ramp_key,_footer_post_notice,_mandelbrot_footer_state
ifeq ($(wildcard $(STILL_OUTPUT)/footer-ui.js),)
$(STILL_OUTPUT)/footer-ui.wasm: force-link
endif
$(STILL_OUTPUT)/footer-ui.wasm: web/footer-bridge.x canvas.x footer-ui.x footer.x palettes.x $(PRESET) web/footer-host.c web/wasm-cc Makefile $(WASM_RUNTIME) $(X2C) $(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a $(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a
	mkdir -p "$(STILL_OUTPUT)" "builds/obj/wasm/footer-ui"
	"$(X2C)" build --kind static-library -O2 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm/footer-ui" --output "builds/obj/wasm/libfooter-ui.a" web/footer-bridge.x canvas.x footer-ui.x footer.x palettes.x $(PRESET)
	"$(WASM_CC)" -O2 --no-entry -I "$(WASM_CUI_INCLUDE)" web/footer-host.c "builds/obj/wasm/libfooter-ui.a" \
	  "$(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a" "$(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a" "$(WASM_RUNTIME)" \
	  -sALLOW_MEMORY_GROWTH=1 -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web -sMAX_WEBGL_VERSION=2 \
	  -sGL_ENABLE_GET_PROC_ADDRESS=1 -sEXPORTED_FUNCTIONS=$(FOOTER_UI_EXPORTS) -sEXPORTED_RUNTIME_METHODS=HEAPU8 \
	  -o "$(STILL_OUTPUT)/footer-ui.js"

NATIVE_CUI := $(X2C_HOME)/packages/x2cui/native/include
.PHONY: footer-shots check-footer-shots
footer-shots: $(PRESET)
	mkdir -p builds/footer-shots
	"$(X2C)" build --package-dir "$(WASM_PACKAGES)" \
	  -I "$(NATIVE_CUI)" --c-include-dir "$(NATIVE_CUI)" --build-dir builds/obj/footer-shots \
	  --output builds/footer-shots/render tests/footer-shots.x footer-ui.x footer.x palettes.x $(PRESET)
	builds/footer-shots/render builds/footer-shots

check-footer-shots: footer-shots
	@for reference in tests/footer-reference/*.png; do \
	  cmp "$$reference" "builds/footer-shots/$${reference##*/}" || exit 1; done

APP := builds/mset.app/Contents
VERSION ?= 0.2.0
ifeq ($(shell uname -s),Linux)
NATIVE_BIN := builds/mset
PLATFORM_OBJ := builds/obj/native/linux.o
JSC_CFLAGS := $(shell pkg-config --cflags javascriptcoregtk-4.1)
HOST_LIBS := $(shell pkg-config --libs gio-2.0 javascriptcoregtk-4.1 x11)
NOTICES := builds/licenses
else
NATIVE_BIN := $(APP)/MacOS/mset
PLATFORM_OBJ := builds/obj/native/mac.o
HOST_LIBS := -framework JavaScriptCore
NOTICES := $(APP)/Resources/licenses
endif
HOST_OBJECTS := $(PLATFORM_OBJ) builds/obj/native/palette-host.o

# Wasm rounds multiply and add separately in the orbit iteration.
NATIVE_FLAGS := -O2 -Xcc -ffp-contract=off -I "$(NATIVE_CUI)" --c-include-dir "$(NATIVE_CUI)" --c-include-dir "$(CURDIR)/native"
RENDER_SOURCES := native/palette.x render.x $(SOURCES)
NATIVE_SOURCES := native/workers.x navigation.x $(RENDER_SOURCES) canvas.x footer.x footer-ui.x

.PHONY: native run
ifeq ($(shell uname -s),Linux)
native: builds/mset notices
else
native: builds/mset $(APP)/Info.plist notices
	@codesign --verify --strict builds/mset.app 2>/dev/null || codesign --force --sign - --timestamp=none builds/mset.app

builds/mset: $(APP)/MacOS/mset
	ln -sf mset.app/Contents/MacOS/mset "$@"
endif

run: native
	MSET_VIEWER_URL="$${MSET_VIEWER_URL:-http://127.0.0.1:$(PORT)/}" "$(NATIVE_BIN)"

$(APP)/Info.plist: native/Info.plist
	mkdir -p "$(@D)"
	cp "$<" "$@"

.PHONY: notices
notices: $(X2C_HOME)/packages/x2cui/BUNDLE.json
	mkdir -p "$(NOTICES)/x2c" "$(NOTICES)/x2cui"
	cp -p "$(X2C_HOME)/licenses/"* "$(NOTICES)/x2c/"
	cp -p "$(X2C_HOME)/packages/x2cui/LICENSES/"* "$(NOTICES)/x2cui/"
	# Drop the obsolete palette notice from incremental builds.
	find "$(NOTICES)" -type f -name PALETTE-LICENSES.txt -delete

builds/obj/native/palette-script.inc: web/palettes.js
	mkdir -p "$(@D)"
	sed 's/^export //' "$<" | xxd -i > "$@"

builds/obj/native/palette-host.o: native/palette-host.c native/host.h builds/obj/native/palette-script.inc
	$(CC) -O2 -I builds/obj/native $(JSC_CFLAGS) -c "$<" -o "$@"

builds/obj/native/linux.o: native/linux.c native/host.h
	mkdir -p "$(@D)"
	$(CC) -O2 -I "$(NATIVE_CUI)" $(shell pkg-config --cflags gio-2.0) -c "$<" -o "$@"

builds/obj/native/mac.o: native/mac.m native/host.h
	mkdir -p "$(@D)"
	$(CC) -O2 -fobjc-arc -I builds/obj/native -c "$<" -o "$@"

$(NATIVE_BIN): native/main.x $(NATIVE_SOURCES) native/host.h $(HOST_OBJECTS) Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) --build-dir builds/obj/native/app --output "$@" \
	  native/main.x $(NATIVE_SOURCES) $(HOST_OBJECTS) $(HOST_LIBS)

.PHONY: check-native
check-native: builds/checks/native-render
	"$<" builds/checks/native.rgba builds/checks/native-filtered.rgba builds/checks/home.rgba builds/checks/motion.rgba builds/checks/two-wheels.rgba builds/checks/dials.rgba

builds/checks/native-render: tests/native-render.x $(NATIVE_SOURCES) $(HOST_OBJECTS) Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) --build-dir builds/obj/native/check --output "$@" \
	  tests/native-render.x $(NATIVE_SOURCES) $(HOST_OBJECTS) $(HOST_LIBS)


.PHONY: check dist native-dist web-dist
check: native web-build check-native check-footer-shots
	node tests/viewer.cjs
	node tests/shared-viewer.cjs

dist: native-dist web-dist

native-dist: native
ifeq ($(shell uname -s),Linux)
	sh tools/package-linux "$(VERSION)" "$(NOTICES)"
else
	mkdir -p builds/dist
	ditto -c -k --keepParent builds/mset.app "builds/dist/mset-macos-$(shell uname -m).zip"

endif

web-dist: web-build notices
	mkdir -p builds/dist
	python3 tools/package-web.py "$(STILL_OUTPUT)" "$(NOTICES)" builds/dist/mset-web.zip $(WEB_FILES)
