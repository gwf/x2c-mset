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
SOURCES := mandelbrot.x fractal.x palettes.x footer.x
ASSETS := still-embed.html still.html still.js still-worker.js palette-images.js footer.js palettes.js PALETTE-LICENSES.txt
LIB := builds/obj/wasm/libmandelbrot.a
FLAGS := -O2 --no-entry $(LIB) "$(WASM_RUNTIME)" -sALLOW_MEMORY_GROWTH=1 -sMODULARIZE=1 -sEXPORT_ES6=1
SAMPLER := _malloc,_free,_mandelbrot_checkpoint_region,_mandelbrot_strided_region,_mandelbrot_selected_region,_colorize_cyclic


.PHONY: build web web-build serve force-link
force-link:
build: web-build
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
	"$(X2C_HOME)/bin/x2c" build --kind static-library -O2 -D MANDELBROT_WEB=1 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm" --output "$(LIB)" $(SOURCES)
	"$(WASM_CC)" $(FLAGS) -sENVIRONMENT=worker -sEXPORTED_FUNCTIONS=$(SAMPLER) \
	  -sEXPORTED_RUNTIME_METHODS=HEAPF32,HEAPF64,HEAPU8 -o "$(STILL_OUTPUT)/sampler.js"

FOOTER_UI_EXPORTS := _footer_init,_footer_frame,_footer_pointer,_footer_key,_footer_mirror_focus,_footer_scroll,_footer_leave,_footer_focus,_footer_set_ramp_count,_footer_colors,_footer_positions,_footer_stats,_footer_adjust,_footer_value,_footer_popup,_footer_over_panel,_footer_over_info,_footer_bounds,_footer_events,_footer_post_notice,_mandelbrot_footer_state,_mandelbrot_footer_step
ifeq ($(wildcard $(STILL_OUTPUT)/footer-ui.js),)
$(STILL_OUTPUT)/footer-ui.wasm: force-link
endif
$(STILL_OUTPUT)/footer-ui.wasm: footer-ui.x footer.x web/footer-host.c web/wasm-cc Makefile $(WASM_RUNTIME) $(X2C) $(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a $(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a
	mkdir -p "$(STILL_OUTPUT)" "builds/obj/wasm/footer-ui"
	"$(X2C_HOME)/bin/x2c" build --kind static-library -O2 -D MANDELBROT_WEB=1 \
	  --package-dir "$(WASM_PACKAGES)" --cc "$(WASM_CC)" --ar emar --meta-cc cc \
	  -I "$(WASM_CUI_INCLUDE)" --c-include-dir "$(WASM_CUI_INCLUDE)" \
	  --build-dir "builds/obj/wasm/footer-ui" --output "builds/obj/wasm/libfooter-ui.a" footer-ui.x footer.x
	"$(WASM_CC)" -O2 --no-entry -I "$(WASM_CUI_INCLUDE)" web/footer-host.c "builds/obj/wasm/libfooter-ui.a" \
	  "$(WASM_PACKAGES)/x2cui/wasm/lib/libx2cui.a" "$(WASM_PACKAGES)/x2cui/wasm/lib/libcui.a" "$(WASM_RUNTIME)" \
	  -sALLOW_MEMORY_GROWTH=1 -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=web -sMAX_WEBGL_VERSION=2 \
	  -sGL_ENABLE_GET_PROC_ADDRESS=1 -sEXPORTED_FUNCTIONS=$(FOOTER_UI_EXPORTS) -sEXPORTED_RUNTIME_METHODS=HEAPU8 \
	  -o "$(STILL_OUTPUT)/footer-ui.js"

NATIVE_CUI := $(X2C_HOME)/packages/x2cui/native/include
.PHONY: footer-shots check-footer-shots
footer-shots:
	mkdir -p builds/footer-shots
	"$(X2C_HOME)/bin/x2c" build --package-dir "$(WASM_PACKAGES)" -D MANDELBROT_WEB=1 \
	  -I "$(NATIVE_CUI)" --c-include-dir "$(NATIVE_CUI)" --build-dir builds/obj/footer-shots \
	  --output builds/footer-shots/render tests/footer-shots.x footer-ui.x footer.x
	builds/footer-shots/render builds/footer-shots

check-footer-shots: footer-shots
	@for reference in tests/footer-reference/*.png; do \
	  cmp "$$reference" "builds/footer-shots/$${reference##*/}" || exit 1; done
