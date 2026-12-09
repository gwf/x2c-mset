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
ASSETS := default-palette.json still-embed.html still.html still.js still-worker.js palette-images.js footer.js palettes.js PALETTE-LICENSES.txt
LIB := builds/obj/wasm/libmandelbrot.a
FLAGS := -O2 --no-entry $(LIB) "$(WASM_RUNTIME)" -sALLOW_MEMORY_GROWTH=1 -sMODULARIZE=1 -sEXPORT_ES6=1
SAMPLER := _malloc,_free,_mandelbrot_checkpoint_region,_mandelbrot_strided_region,_mandelbrot_selected_region,_colorize_cyclic

.PHONY: build web web-build serve force-link
force-link:

$(PRESET): web/default-palette.json tools/palette-constants.py
	mkdir -p "$(@D)"
	python3 tools/palette-constants.py "$<" "$@"

build: native web-build
web-build: $(addprefix $(STILL_OUTPUT)/,$(ASSETS)) $(STILL_OUTPUT)/index.html $(STILL_OUTPUT)/footer-ui.wasm $(STILL_OUTPUT)/sampler.wasm

web: web-build
	python3 tools/serve.py --port "$(PORT)" --open "$(STILL_OUTPUT)"

serve: web-build
	python3 tools/serve.py --port "$(PORT)" "$(STILL_OUTPUT)"

$(addprefix $(STILL_OUTPUT)/,$(ASSETS)): $(STILL_OUTPUT)/%: web/%
	mkdir -p "$(STILL_OUTPUT)"
	cp "$<" "$@"

$(STILL_OUTPUT)/index.html: web/still-embed.html
	mkdir -p "$(STILL_OUTPUT)"
	cp web/still-embed.html "$@"

ifeq ($(wildcard $(STILL_OUTPUT)/sampler.js),)
$(STILL_OUTPUT)/sampler.wasm: force-link
endif
$(STILL_OUTPUT)/sampler.wasm: $(SOURCES) Makefile web/wasm-cc $(WASM_RUNTIME) $(X2C)
	mkdir -p "$(STILL_OUTPUT)" "builds/obj/wasm"
	"$(X2C)" build --kind static-library -O2 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm" --output "$(LIB)" $(SOURCES)
	"$(WASM_CC)" $(FLAGS) -sENVIRONMENT=worker -sEXPORTED_FUNCTIONS=$(SAMPLER) \
	  -sEXPORTED_RUNTIME_METHODS=HEAPF32,HEAPF64,HEAPU8 -o "$(STILL_OUTPUT)/sampler.js"

SPIKE_SOURCES := web/render-bridge.x navigation.x render.x $(SOURCES)
SPIKE_EXPORTS := _view_motion_opacity,_view_take_margin,_view_publication,_view_layer_data,_view_project_layers,_view_cache_layers,_view_origin_layer,_view_phases,_view_seek,_view_frame,_view_move,_view_scroll,_view_home,_view_depth,_view_zoom,_view_real,_view_imaginary,_view_slider,_view_at_home,_view_flying,_view_colors,_view_positions,_view_palette,_view_pixels,_view_present,_view_fading,_view_step,_view_covered,_view_preview_ready,_view_points,_view_jobs,_view_take,_view_run,_view_accept
.PHONY: spike spike-web check-spike
spike-web: spike
	python3 tools/serve.py --port "$(PORT)" --open --page "shared.html?page&layers" "$(STILL_OUTPUT)"

check-spike: spike check-native
	node tests/shared-viewer.cjs

spike: web-build $(STILL_OUTPUT)/project.js $(STILL_OUTPUT)/shared.html $(STILL_OUTPUT)/shared.js $(STILL_OUTPUT)/shared-worker.js $(STILL_OUTPUT)/render.wasm

$(STILL_OUTPUT)/shared.html: web/still.html
	mkdir -p "$(@D)"
	sed 's/still.js?preview=8/shared.js/' "$<" > "$@"

$(STILL_OUTPUT)/project.js $(STILL_OUTPUT)/shared.js $(STILL_OUTPUT)/shared-worker.js: $(STILL_OUTPUT)/%: web/%
	mkdir -p "$(@D)"
	cp "$<" "$@"

$(STILL_OUTPUT)/render.wasm: $(SPIKE_SOURCES) Makefile web/wasm-cc $(WASM_RUNTIME) $(X2C)
	mkdir -p "$(STILL_OUTPUT)" builds/obj/wasm/spike
	"$(X2C)" build --kind static-library -O2 -Xcc -msimd128 --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" --build-dir builds/obj/wasm/spike \
	  --output builds/obj/wasm/librender.a $(SPIKE_SOURCES)
	"$(WASM_CC)" -O2 -msimd128 --no-entry builds/obj/wasm/librender.a "$(WASM_RUNTIME)" -sALLOW_MEMORY_GROWTH=1 \
	  -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web,worker -sEXPORTED_FUNCTIONS=$(SPIKE_EXPORTS) \
	  -sEXPORTED_RUNTIME_METHODS=HEAPU8 -o "$(STILL_OUTPUT)/render.js"

FOOTER_UI_EXPORTS := _footer_init,_footer_frame,_footer_pointer,_footer_key,_footer_mirror_focus,_footer_scroll,_footer_leave,_footer_focus,_footer_set_ramp_count,_footer_colors,_footer_positions,_footer_set_view,_footer_adjust,_footer_depth,_footer_popup,_footer_over_panel,_footer_over_info,_footer_bounds,_footer_events,_footer_post_notice,_mandelbrot_footer_state,_mandelbrot_footer_step
ifeq ($(wildcard $(STILL_OUTPUT)/footer-ui.js),)
$(STILL_OUTPUT)/footer-ui.wasm: force-link
endif
$(STILL_OUTPUT)/footer-ui.wasm: web/footer-bridge.x footer-ui.x footer.x palettes.x $(PRESET) web/footer-host.c web/wasm-cc Makefile $(WASM_RUNTIME) $(X2C) $(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a $(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a
	mkdir -p "$(STILL_OUTPUT)" "builds/obj/wasm/footer-ui"
	"$(X2C)" build --kind static-library -O2 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm/footer-ui" --output "builds/obj/wasm/libfooter-ui.a" web/footer-bridge.x footer-ui.x footer.x palettes.x $(PRESET)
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

# Wasm rounds multiply and add separately in the orbit iteration.
NATIVE_FLAGS := -O2 -Xcc -ffp-contract=off -I "$(NATIVE_CUI)" --c-include-dir "$(NATIVE_CUI)" --c-include-dir "$(CURDIR)/native"
RENDER_SOURCES := native/palette.x render.x $(SOURCES)
NATIVE_SOURCES := native/workers.x navigation.x $(RENDER_SOURCES) footer.x footer-ui.x

.PHONY: native run
native: builds/mset $(APP)/Info.plist $(APP)/Resources/licenses/PALETTE-LICENSES.txt
	@codesign --verify --strict builds/mset.app 2>/dev/null || codesign --force --sign - --timestamp=none builds/mset.app

builds/mset: $(APP)/MacOS/mset
	ln -sf mset.app/Contents/MacOS/mset "$@"

run: native
	"$(APP)/MacOS/mset"

$(APP)/Info.plist: native/Info.plist
	mkdir -p "$(@D)"
	cp "$<" "$@"

$(APP)/Resources/licenses/PALETTE-LICENSES.txt: web/PALETTE-LICENSES.txt $(X2C_HOME)/packages/x2cui/BUNDLE.json
	mkdir -p "$(@D)/x2c" "$(@D)/x2cui"
	cp "$(X2C_HOME)/licenses/"* "$(@D)/x2c/"
	cp "$(X2C_HOME)/packages/x2cui/LICENSES/"* "$(@D)/x2cui/"
	cp "$<" "$@"

builds/obj/native/palette-script.inc: web/palettes.js
	mkdir -p "$(@D)"
	sed 's/^export //' "$<" | xxd -i > "$@"

builds/obj/native/mac.o: native/mac.m native/mac.h builds/obj/native/palette-script.inc
	$(CC) -O2 -fobjc-arc -I builds/obj/native -c "$<" -o "$@"

$(APP)/MacOS/mset: native/main.x $(NATIVE_SOURCES) native/mac.h builds/obj/native/mac.o Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) --build-dir builds/obj/native/app --output "$@" \
	  native/main.x $(NATIVE_SOURCES) builds/obj/native/mac.o -framework JavaScriptCore

.PHONY: check-native
check-native: builds/checks/native-render
	"$<" builds/checks/native.rgba builds/checks/native-filtered.rgba builds/checks/home.rgba builds/checks/motion.rgba builds/checks/two-wheels.rgba

builds/checks/native-render: tests/native-render.x native/workers.x navigation.x $(RENDER_SOURCES) builds/obj/native/mac.o Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) --build-dir builds/obj/native/check --output "$@" \
	  tests/native-render.x native/workers.x navigation.x $(RENDER_SOURCES) builds/obj/native/mac.o -framework JavaScriptCore


.PHONY: check dist
check: native web-build check-native check-footer-shots
	node tests/viewer.cjs

dist: native web-build
	mkdir -p builds/dist
	ditto -c -k --keepParent builds/mset.app "builds/dist/mset-macos-$(shell uname -m).zip"
	python3 tools/package-web.py "$(STILL_OUTPUT)" "$(APP)/Resources/licenses" builds/dist/mset-web.zip
