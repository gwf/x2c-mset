X2C_HOME ?= $(HOME)/.local/x2c
APP_PACKAGE ?= $(X2C_HOME)/bin/x2c-app-package
PACKAGE = "$(APP_PACKAGE)" $(if $(VERSION),--version "$(VERSION)")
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
GPU ?= 0
GPU_PACKAGE := $(X2C_HOME)/packages/gpu
STILL_OUTPUT ?= builds/viewer
PORT ?= 4416
X2C := $(X2C_HOME)/bin/x2c
.DEFAULT_GOAL := build
PRESET := builds/palette-defaults.x
SOURCES := mandelbrot.x palettes.x $(PRESET)
ASSETS := default-palette.json still-embed.html still.html shared.js shared-worker.js project.js footer.js share.js
SITE_FILES := index.html landing.css landing.js
WEB_SUPPORT := app-support.js app-identity.js
WEB_FILES := $(WEB_SUPPORT) $(ASSETS) $(SITE_FILES) shared.html footer-ui.js footer-ui.wasm render.js render.wasm

.PHONY: build web web-build serve force-link
force-link:

$(PRESET): web/default-palette.json tools/palette-constants.py
	mkdir -p "$(@D)"
	python3 tools/palette-constants.py "$<" "$@"

build: native web-build
web-build: $(STILL_OUTPUT)/app-icon.png $(STILL_OUTPUT)/app.webmanifest
web-build: $(addprefix $(STILL_OUTPUT)/,$(WEB_SUPPORT)) $(addprefix $(STILL_OUTPUT)/,$(ASSETS) $(SITE_FILES)) $(STILL_OUTPUT)/footer-ui.wasm $(STILL_OUTPUT)/render.wasm $(STILL_OUTPUT)/shared.html
	@$(RM) "$(STILL_OUTPUT)/PALETTE-LICENSES.txt" "$(STILL_OUTPUT)/palettes.js"

web: web-build
	python3 tools/serve.py --port "$(PORT)" --open --page still-embed.html "$(STILL_OUTPUT)"

serve: web-build
	python3 tools/serve.py --port "$(PORT)" "$(STILL_OUTPUT)"

$(STILL_OUTPUT)/app-support.js: $(X2C_HOME)/etc/app-support.js
	mkdir -p "$(@D)"
	cp "$<" "$@"

$(STILL_OUTPUT)/app-identity.js: app-release.json $(APP_PACKAGE) force-link
	$(PACKAGE) identity-js "$@"

# web-zip generates both files. Use the same output for local previews,
# without packaging the viewer again on every Wasm rebuild.
builds/web-icon.zip: app-release.json art/app-icon.png $(APP_PACKAGE)
	mkdir -p builds/web-icon/empty
	$(PACKAGE) web-zip builds/web-icon/empty builds/web-icon/empty "$@"

$(STILL_OUTPUT)/app-icon.png $(STILL_OUTPUT)/app.webmanifest: $(STILL_OUTPUT)/%: builds/web-icon.zip
	mkdir -p "$(@D)"
	python3 -c 'import pathlib, sys, zipfile; pathlib.Path(sys.argv[1]).write_bytes(zipfile.ZipFile("$<").read("mset-web/$*"))' "$@"

$(addprefix $(STILL_OUTPUT)/,$(ASSETS)): $(STILL_OUTPUT)/%: web/%
	mkdir -p "$(STILL_OUTPUT)"
	cp "$<" "$@"

$(addprefix $(STILL_OUTPUT)/,$(SITE_FILES)): $(STILL_OUTPUT)/%: site/%
	mkdir -p "$(STILL_OUTPUT)"
	cp "$<" "$@"

WEB_RENDER_SOURCES := web/render-bridge.x palette-generator.x navigation.x render.x $(SOURCES)
WEB_RENDER_EXPORTS := _view_motion_opacity,_view_take_margin,_view_publication,_view_layer_data,_view_project_layers,_view_cache_layers,_view_origin_layer,_view_phases,_view_seek,_view_frame,_view_begin_move,_view_move,_view_scroll,_view_depth,_view_zoom,_view_real,_view_imaginary,_view_slider,_view_colors,_view_positions,_view_palette,_view_adjust,_view_apply_adjustment,_view_color_keys,_view_color_table,_view_table_rows,_view_pixels,_view_present,_view_fading,_view_step,_view_covered,_view_preview_ready,_view_points,_view_jobs,_view_take,_view_run,_view_accept
WEB_RENDER_CC := $(WASM_CC)
ifeq ($(GPU),1)
WEB_GPU := $(GPU_PACKAGE)/wasm
WEB_RENDER_CC := $(GPU_PACKAGE)/tools/wasm-cc
WEB_RENDER_SOURCES += gpu-projection.x projector.x web/gpu-projector-bridge.x
WEB_RENDER_DEPS := gpu-projector.h gpu-projector-layout.h builds/gpu-projector-wgsl.h $(WEB_GPU)/builds/libgpu.a $(WEB_RENDER_CC)
WEB_RENDER_FLAGS := -D MSET_GPU --c-include-dir builds --c-include-dir "$(WEB_GPU)/src"
WEB_RENDER_LINK := -sDEFAULT_TO_CXX "$(WEB_GPU)/builds/libgpu.a"
WEB_RENDER_EXPORTS := $(WEB_RENDER_EXPORTS),_mset_web_gpu_tick,_mset_web_gpu_palette,_mset_web_gpu_snapshot,_mset_web_gpu_snapshot_status,_mset_web_gpu_snapshot_pixels,_mset_web_gpu_snapshot_end,_mset_web_gpu_zoom,_mset_web_gpu_fade,_mset_web_gpu_reset
endif

builds/gpu-projector-wgsl.h: gpu-projector.wgsl
	mkdir -p "$(@D)"
	python3 -c 'import pathlib,sys; data=pathlib.Path(sys.argv[1]).read_bytes(); print("static const char gpu_projector_wgsl[] = {", ",".join(map(str,data)), ",0};")' "$<" > "$@"

$(STILL_OUTPUT)/shared.html: web/still.html
	mkdir -p "$(@D)"
	cp "$<" "$@"

ifeq ($(wildcard $(STILL_OUTPUT)/render.js),)
$(STILL_OUTPUT)/render.wasm: force-link
endif
WEB_RENDERER := $(if $(filter 1,$(GPU)),$(GPU_PACKAGE),stock)
ifneq ($(WEB_RENDERER),$(shell cat "$(STILL_OUTPUT)/.renderer-config" 2>/dev/null))
$(STILL_OUTPUT)/render.wasm: force-link
endif
$(STILL_OUTPUT)/render.wasm: $(WEB_RENDER_SOURCES) $(WEB_RENDER_DEPS) Makefile web/wasm-cc $(WASM_RUNTIME) $(X2C)
	mkdir -p "$(STILL_OUTPUT)" builds/obj/wasm/renderer
	"$(X2C)" build --kind static-library -O2 -Xcc -msimd128 --package-dir "$(WASM_PACKAGES)" --cc "$(WEB_RENDER_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" --c-include-dir "$(CURDIR)" $(WEB_RENDER_FLAGS) --build-dir builds/obj/wasm/renderer \
	  --output builds/obj/wasm/librender.a $(WEB_RENDER_SOURCES)
	"$(WEB_RENDER_CC)" -O2 -msimd128 --no-entry builds/obj/wasm/librender.a $(WEB_RENDER_LINK) "$(WASM_RUNTIME)" -sALLOW_MEMORY_GROWTH=1 \
	  -sMODULARIZE=1 --emit-symbol-map -sEXPORT_ES6=1 -sENVIRONMENT=web,worker -sEXPORTED_FUNCTIONS=$(WEB_RENDER_EXPORTS) \
	  -sEXPORTED_RUNTIME_METHODS=HEAPU8 -o "$(STILL_OUTPUT)/render.js"
	@printf '%s\n' "$(WEB_RENDERER)" > "$(STILL_OUTPUT)/.renderer-config"

FOOTER_UI_EXPORTS := _footer_init,_footer_frame,_viewer_pointer,_viewer_cursor,_viewer_blur,_footer_held,_footer_key,_footer_mirror_focus,_footer_wheel,_plot_contacts,_plot_move,_plot_cancel,_footer_focus,_footer_set_ramp_count,_footer_colors,_footer_positions,_footer_set_view,_footer_adjust,_footer_depth,_footer_seek,_footer_dismiss,_footer_palette_changed,_footer_popup,_footer_bounds,_footer_events,_footer_reveal,_footer_keyboard,_footer_ramp_key,_footer_post_notice,_mandelbrot_footer_state
ifeq ($(wildcard $(STILL_OUTPUT)/footer-ui.js),)
$(STILL_OUTPUT)/footer-ui.wasm: force-link
endif
$(STILL_OUTPUT)/footer-ui.wasm: web/footer-bridge.x canvas.x footer-ui.x footer.x palettes.x $(PRESET) web/footer-host.x web/wasm-cc Makefile $(WASM_RUNTIME) $(X2C) $(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a $(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a
	mkdir -p "$(STILL_OUTPUT)" "builds/obj/wasm/footer-ui"
	"$(X2C)" build --kind static-library -O2 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm/footer-ui" --output "builds/obj/wasm/libfooter-ui.a" web/footer-host.x web/footer-bridge.x canvas.x footer-ui.x footer.x palettes.x $(PRESET)
	"$(WASM_CC)" -O2 --no-entry "builds/obj/wasm/libfooter-ui.a" \
	  "$(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a" "$(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a" "$(WASM_RUNTIME)" \
	  -sALLOW_MEMORY_GROWTH=1 -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web -sMAX_WEBGL_VERSION=2 \
	  --emit-symbol-map -sGL_ENABLE_GET_PROC_ADDRESS=1 -sEXPORTED_FUNCTIONS=$(FOOTER_UI_EXPORTS) -sEXPORTED_RUNTIME_METHODS=HEAPU8 \
	  -o "$(STILL_OUTPUT)/footer-ui.js"

NATIVE_CUI := $(X2C_HOME)/packages/x2cui/native/include
NATIVE_GUI_LIBS := $(X2C_HOME)/packages/x2cui/builds/libx2cui.a $(X2C_HOME)/packages/x2cui/native/lib/libcui.a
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

NOTICES := builds/licenses
APP := builds/MSet.app
ifeq ($(shell uname -s),Linux)
NATIVE_BIN := builds/mset
PLATFORM_OBJ := builds/obj/native/linux.o
HOST_LIBS := $(shell pkg-config --libs gio-2.0 x11)
else
NATIVE_BIN := $(APP)/Contents/MacOS/mset
PLATFORM_OBJ := builds/obj/native/mac.o
endif

# Wasm rounds multiply and add separately in the orbit iteration.
CRASH_UI := $(X2C_HOME)/packages/app_crash/include
UPDATE_UI := $(X2C_HOME)/packages/app_update/include
NATIVE_FLAGS := --x-include-dir "$(CRASH_UI)" --x-include-dir "$(UPDATE_UI)" -g -I builds/generated --c-include-dir builds/generated -O2 -Xcc -ffp-contract=off -I "$(NATIVE_CUI)" --c-include-dir "$(NATIVE_CUI)" --c-include-dir "$(CURDIR)" --c-include-dir "$(CURDIR)/native"
RENDER_SOURCES := palette-generator.x render.x $(SOURCES)
NATIVE_SOURCES := native/workers.x navigation.x $(RENDER_SOURCES) canvas.x footer.x footer-ui.x

ifeq ($(GPU),1)
NATIVE_GPU_FLAGS := -D MSET_GPU --c-include-dir builds --c-include-dir "$(GPU_PACKAGE)/src" --c-include-dir "$(GPU_PACKAGE)/cui"
NATIVE_GPU_SOURCES := gpu-projection.x projector.x native/gpu-display-api.x native/gpu-display.x
NATIVE_GPU_ARCHIVES := $(GPU_PACKAGE)/builds/libgpu-cui.a $(GPU_PACKAGE)/builds/libgpu.a
NATIVE_GPU_RESPONSE := $(GPU_PACKAGE)/builds/gpu.native.rsp
NATIVE_GPU_LINK := $(shell sed 's@{package}@$(GPU_PACKAGE)@g' "$(NATIVE_GPU_RESPONSE)")
NATIVE_GPU_DEPS := gpu-projector.h gpu-projector-layout.h builds/gpu-projector-wgsl.h $(NATIVE_GPU_ARCHIVES) $(NATIVE_GPU_RESPONSE)
GPU_NOTICES := notices-gpu
endif

.PHONY: notices-gpu
notices-gpu:
	mkdir -p "$(NOTICES)/gpu"
	cp -p "$(GPU_PACKAGE)/LICENSES/"* "$(NOTICES)/gpu/"

.PHONY: native run
native: builds/mset notices
ifneq ($(shell uname -s),Linux)
	$(PACKAGE) mac-bundle builds/mset "$(NOTICES)" $(APP)
endif

run: native
	MSET_VIEWER_URL="$${MSET_VIEWER_URL:-http://127.0.0.1:$(PORT)/}" "$(NATIVE_BIN)"

builds/generated/app-identity.h: app-release.json $(APP_PACKAGE) force-link
	$(PACKAGE) identity --x2cui "$(X2C)" "$(X2C_HOME)/packages/x2cui/BUNDLE.json" "$@"

.PHONY: notices
notices: $(X2C_HOME)/packages/x2cui/BUNDLE.json $(GPU_NOTICES)
	mkdir -p "$(NOTICES)/file_store" "$(NOTICES)/app_crash" "$(NOTICES)/x2c" "$(NOTICES)/x2cui" "$(NOTICES)/app_update"
	cp -p "$(X2C_HOME)/packages/file_store/LICENSE" "$(NOTICES)/file_store/"
	cp -p "$(X2C_HOME)/packages/app_crash/LICENSE" "$(NOTICES)/app_crash/"
	cp -p "$(X2C_HOME)/packages/app_update/LICENSE" "$(NOTICES)/app_update/"
	cp -p "$(X2C_HOME)/licenses/"* "$(NOTICES)/x2c/"
	cp -p "$(X2C_HOME)/packages/x2cui/LICENSES/"* "$(NOTICES)/x2cui/"
ifneq ($(GPU),1)
	$(RM) -r "$(NOTICES)/gpu"
endif
	# Drop the obsolete palette notice from incremental builds.
	find "$(NOTICES)" -type f -name PALETTE-LICENSES.txt -delete

builds/obj/native/linux.o: native/linux.c native/host.h builds/generated/app-identity.h
	mkdir -p "$(@D)"
	$(CC) -I builds/generated -O2 -I "$(NATIVE_CUI)" $(shell pkg-config --cflags gio-2.0) -c "$<" -o "$@"

builds/obj/native/mac.o: native/mac.m native/host.h builds/generated/app-identity.h
	mkdir -p "$(@D)"
	$(CC) -I builds/generated -O2 -fobjc-arc -c "$<" -o "$@"

NATIVE_RENDERER := $(if $(filter 1,$(GPU)),$(GPU_PACKAGE),stock)
ifneq ($(NATIVE_RENDERER),$(shell cat builds/.native-renderer 2>/dev/null))
builds/mset: force-link
endif
builds/mset: $(CRASH_UI)/app-crash-notice.x $(UPDATE_UI)/app-update-dialog.x builds/generated/app-identity.h native/main.x $(NATIVE_SOURCES) native/host.h $(PLATFORM_OBJ) $(NATIVE_GUI_LIBS) $(NATIVE_GPU_SOURCES) $(NATIVE_GPU_DEPS) Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) $(NATIVE_GPU_FLAGS) --build-dir builds/obj/native/app --output "$@" \
	  native/main.x "$(CRASH_UI)/app-crash-notice.x" "$(UPDATE_UI)/app-update-dialog.x" $(NATIVE_SOURCES) $(NATIVE_GPU_SOURCES) $(PLATFORM_OBJ) $(NATIVE_GPU_ARCHIVES) $(NATIVE_GPU_LINK) $(HOST_LIBS)
	@printf '%s\n' "$(NATIVE_RENDERER)" > builds/.native-renderer

.PHONY: check-native
check-native: builds/checks/native-render
	"$<" builds/checks/native.rgba builds/checks/native-filtered.rgba builds/checks/home.rgba builds/checks/motion.rgba builds/checks/two-wheels.rgba builds/checks/dials.rgba

builds/checks/native-render: tests/native-render.x $(NATIVE_SOURCES) $(PLATFORM_OBJ) $(NATIVE_GUI_LIBS) Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build $(NATIVE_FLAGS) --build-dir builds/obj/native/check --output "$@" \
	  tests/native-render.x $(NATIVE_SOURCES) $(PLATFORM_OBJ) $(HOST_LIBS)


ifeq ($(GPU),1)
.PHONY: check-gpu
check-gpu: builds/checks/gpu-palette
	"$<"

builds/checks/gpu-palette: tests/gpu-palette.c projector.x $(NATIVE_GPU_DEPS) $(X2C) Makefile
	mkdir -p "$(@D)"
	"$(X2C)" build -O2 -Xcc -ffp-contract=off --c-include-dir builds --c-include-dir "$(CURDIR)" \
	  --build-dir builds/obj/native/gpu-check --output "$@" \
	  tests/gpu-palette.c projector.x $(NATIVE_GPU_LINK)
endif

.PHONY: check dist native-dist web-dist
check: native web-build check-native check-footer-shots
	node tests/viewer.cjs
	node tests/shared-viewer.cjs

dist: native-dist web-dist

native-dist: native
ifeq ($(shell uname -s),Linux)
	$(PACKAGE) symbols builds/private/mset-linux-symbols.zip builds/mset
	# Ubuntu's hicolor theme indexes app icons up to 512 px. Keep the
	# 1024 px source for macOS and the web, including concurrent builds.
	mkdir -p builds/deb/art
	cp app-release.json builds/deb/
	convert art/app-icon.png -resize 512x512 -strip builds/deb/art/app-icon.png
	cd builds/deb && $(PACKAGE) deb ../mset ../licenses "../dist/mset-linux-$(shell dpkg --print-architecture).deb"
else
	$(PACKAGE) symbols builds/private/mset-macos-symbols.zip builds/mset builds/mset.dSYM
	$(PACKAGE) mac-zip $(APP) "builds/dist/mset-macos-$(shell uname -m).zip"
endif

web-dist: web-build notices
	$(PACKAGE) symbols builds/private/mset-web-symbols.zip "$(STILL_OUTPUT)/render.wasm" "$(STILL_OUTPUT)/render.js.symbols" "$(STILL_OUTPUT)/footer-ui.wasm" "$(STILL_OUTPUT)/footer-ui.js.symbols"
	$(PACKAGE) web-zip "$(STILL_OUTPUT)" "$(NOTICES)" builds/dist/mset-web.zip $(WEB_FILES)
