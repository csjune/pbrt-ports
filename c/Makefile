# c/Makefile — Zero-CRT, Zero-libc C23 build system (Clang 23 + lld)
LLVM_BIN ?= $(shell if [ -x "$$HOME/.local/llvm-23/bin/clang" ]; then echo "$$HOME/.local/llvm-23/bin"; else dirname "$$(which clang-23 2>/dev/null || which clang)"; fi)
CC       := $(LLVM_BIN)/clang
READOBJ  := $(LLVM_BIN)/llvm-readobj
BUILD    := build

BUILD_NATIVE ?= 1
LTO          ?= full
PGO          ?= $(if $(LTO_FLAGS),1,0)

ARCH_FLAGS := $(if $(filter 1,$(BUILD_NATIVE)),-march=native,-march=x86-64-v3)
ifeq ($(LTO),full)
LTO_FLAGS   := -flto=full
LTO_LDFLAGS := -Wl,--lto-O3,--icf=safe
else ifneq ($(filter 1 thin,$(LTO)),)
LTO_FLAGS   := -flto=thin
LTO_LDFLAGS := -Wl,--lto-O3,--icf=safe,-mllvm,-import-instr-limit=800
else
LTO_FLAGS   :=
LTO_LDFLAGS :=
endif

CFLAGS_COMMON := -std=c23 -O3 $(ARCH_FLAGS) $(LTO_FLAGS) \
                 -ffreestanding -nostdlib -nodefaultlibs \
                 -fno-math-errno -fno-trapping-math -fno-plt \
                 -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables \
                 -ffunction-sections -fdata-sections \
                 -Wall -Wextra -Werror=implicit-function-declaration -Wno-unused-function \
                 -MMD -MP -Isrc

LDFLAGS := -fuse-ld=lld -nostdlib -nodefaultlibs $(LTO_FLAGS) $(LTO_LDFLAGS) \
           -Wl,-e,_start,--gc-sections,--build-id=none

SYS_ASM  := src/sys/start_x86_64.S
SYS_SRCS := src/sys/math.c src/sys/thread.c src/sys/io_fmt.c
MEM_SRC  := src/sys/mem.c

DATA_SRCS := src/data/primes_data.c src/data/spectrum_data.c src/data/embedded_luts.c

CODEC_SRCS := src/codec/deflate.c src/codec/img_png.c src/codec/img_pfm.c \
              src/codec/img_exr.c src/codec/img_ptex.c src/codec/ply.c src/codec/nanovdb.c

CORE_SRCS := src/core/sampling.c src/core/spectrum.c src/core/bxdf.c src/core/bssrdf.c \
             src/core/texture.c src/core/film_camera.c

GEO_SRCS := src/geo/shapes.c src/geo/bvh.c src/geo/media.c src/geo/lights.c

SCENE_SRCS := src/scene/lexer.c src/scene/parser.c src/scene/material.c src/scene/scene.c

INT_SRCS := src/integrators/path.c src/integrators/bdpt.c \
            src/integrators/sppm.c src/integrators/wavefront.c

SYS_OBJS := $(BUILD)/obj/sys/start_x86_64.o \
            $(BUILD)/obj/sys/mem.o \
            $(patsubst src/%.c,$(BUILD)/obj/%.o,$(SYS_SRCS))

DATA_OBJS  := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(DATA_SRCS))
CODEC_OBJS := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(CODEC_SRCS))
CORE_OBJS  := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(CORE_SRCS))
GEO_OBJS   := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(GEO_SRCS))
SCENE_OBJS := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(SCENE_SRCS))
INT_OBJS   := $(patsubst src/%.c,$(BUILD)/obj/%.o,$(INT_SRCS))

APP_BINS  := $(BUILD)/pbrt $(BUILD)/imgtool $(BUILD)/plytool $(BUILD)/rgb2spec_opt \
             $(BUILD)/pspec $(BUILD)/nanovdb2pbrt $(BUILD)/cyhair2pbrt

FAST_TEST_BINS := $(BUILD)/c_test $(BUILD)/test_codec_img $(BUILD)/test_codec_geo \
                  $(BUILD)/test_core_optics $(BUILD)/test_tex_film \
                  $(BUILD)/test_geo_bvh $(BUILD)/test_media_lights \
                  $(BUILD)/test_parser $(BUILD)/test_material \
                  $(BUILD)/test_imgtool

INT_TEST_BINS  := $(BUILD)/test_scene $(BUILD)/test_path $(BUILD)/test_bdpt \
                  $(BUILD)/test_sppm $(BUILD)/test_wavefront

TEST_BINS := $(FAST_TEST_BINS) $(INT_TEST_BINS)
ALL_BINS  := $(APP_BINS) $(TEST_BINS)

RGB2SPEC_DATA := data/rgbspectrum_srgb.bin data/rgbspectrum_dci_p3.bin \
                 data/rgbspectrum_rec2020.bin data/rgbspectrum_aces2065_1.bin

.PHONY: all apps gen-rgb2spec test test-fast check-zero-crt check-apps-zero-crt clean

all: apps

apps: $(APP_BINS)

# Make does not track flag changes. Invalidate old bitcode on a mode change,
# including the first build after upgrading from the previous ThinLTO default.
LTO_STAMP := $(BUILD)/obj/.lto
.PHONY: FORCE
$(LTO_STAMP): FORCE
	@mkdir -p $(dir $@)
	@if [ ! -f $@ ] || [ "$$(cat $@)" != "$(LTO_FLAGS)" ]; then printf '%s\n' '$(LTO_FLAGS)' > $@; fi

$(BUILD)/obj/sys/start_x86_64.o: $(SYS_ASM)
	@mkdir -p $(dir $@)
	$(CC) -c $< -o $@

# mem.c MUST be compiled with -fno-builtin so memcpy/memset/memmove never self-recurse
$(BUILD)/obj/sys/mem.o: $(MEM_SRC) src/sys/mem.h src/sys/types.h src/sys/syscall.h $(LTO_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -fno-builtin -c $< -o $@

$(BUILD)/obj/data/embedded_luts.o: src/data/embedded_luts.c $(RGB2SPEC_DATA) $(LTO_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

$(BUILD)/obj/%.o: src/%.c $(LTO_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

$(BUILD)/obj/tests/%.o: tests/%.c $(LTO_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

# All 7 Zero-CRT, Zero-libc PBRT-v4 CLI Binaries
PBRT_OBJS := $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(INT_OBJS) $(BUILD)/obj/apps/pbrt_main.o

# Only renderer inputs, in link order (no stale test or tool objects).
$(BUILD)/pbrt.objects: $(PBRT_OBJS) Makefile
	@printf '%s\n' $(abspath $(PBRT_OBJS)) > $@

$(BUILD)/pbrt-base: $(PBRT_OBJS)
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

PGO_PORT := c
PGO_BUILD := $(BUILD)
PGO_INPUTS := $(BUILD)/pbrt.objects
PGO_BASE := $(BUILD)/pbrt-base
include ../tools/pgo.mk

$(BUILD)/rgb2spec_opt: $(SYS_OBJS) $(BUILD)/obj/apps/rgb2spec_opt_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/imgtool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/spectrum.o $(BUILD)/obj/apps/imgtool_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/plytool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/apps/plytool_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/pspec: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/sampling.o $(BUILD)/obj/apps/pspec_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/nanovdb2pbrt: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/apps/nanovdb2pbrt_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/cyhair2pbrt: $(SYS_OBJS) $(BUILD)/obj/apps/cyhair2pbrt_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

# Generate 64^3 RGB->Spectrum tables with our own Zero-CRT rgb2spec_opt
data/rgbspectrum_srgb.bin: $(BUILD)/rgb2spec_opt
	@mkdir -p data
	./$(BUILD)/rgb2spec_opt 64 $@ sRGB

data/rgbspectrum_dci_p3.bin: $(BUILD)/rgb2spec_opt
	@mkdir -p data
	./$(BUILD)/rgb2spec_opt 64 $@ DCI_P3

data/rgbspectrum_rec2020.bin: $(BUILD)/rgb2spec_opt
	@mkdir -p data
	./$(BUILD)/rgb2spec_opt 64 $@ REC2020

data/rgbspectrum_aces2065_1.bin: $(BUILD)/rgb2spec_opt
	@mkdir -p data
	./$(BUILD)/rgb2spec_opt 64 $@ ACES2065_1

gen-rgb2spec: $(RGB2SPEC_DATA)

# Freestanding Zero-CRT Unit Test Binaries
$(BUILD)/c_test: $(SYS_OBJS) $(BUILD)/obj/tests/test_main.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_codec_img: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/tests/test_codec_img.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_codec_geo: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/tests/test_codec_geo.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_core_optics: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/tests/test_core_optics.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_tex_film: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/tests/test_tex_film.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_geo_bvh: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(BUILD)/obj/tests/test_geo_bvh.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_media_lights: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(BUILD)/obj/tests/test_media_lights.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_parser: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/scene/lexer.o $(BUILD)/obj/scene/parser.o $(BUILD)/obj/tests/test_parser.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_material: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/scene/material.o $(BUILD)/obj/tests/test_material.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_scene: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/tests/test_scene.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_imgtool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/spectrum.o $(BUILD)/obj/tests/test_imgtool.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_path: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/path.o $(BUILD)/obj/tests/test_path.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_bdpt: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/bdpt.o $(BUILD)/obj/tests/test_bdpt.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_sppm: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/sppm.o $(BUILD)/obj/tests/test_sppm.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

$(BUILD)/test_wavefront: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/wavefront.o $(BUILD)/obj/tests/test_wavefront.o
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@

check-apps-zero-crt: $(APP_BINS)
	@for bin in $(APP_BINS); do \
	  out="$$($(READOBJ) --needed-libs "$$bin")"; \
	  echo "$$out" | awk '/NeededLibraries[[:space:]]*\[/{if($$0~/\[[[:space:]]*\][[:space:]]*$$/){ok=1;next} in_nl=1;next} in_nl&&/^[[:space:]]*\][[:space:]]*$$/{ok=1;in_nl=0;next} in_nl&&/[^[:space:]]/{bad=1} END{exit !(ok&&!bad)}' || { echo "FAIL Zero-CRT: $$bin"; echo "$$out"; exit 1; }; \
	  echo "Zero-CRT OK: $$bin ($$(stat -c%s "$$bin") bytes)"; \
	done

check-zero-crt: $(ALL_BINS)
	@for bin in $(ALL_BINS); do \
	  out="$$($(READOBJ) --needed-libs "$$bin")"; \
	  echo "$$out" | awk '/NeededLibraries[[:space:]]*\[/{if($$0~/\[[[:space:]]*\][[:space:]]*$$/){ok=1;next} in_nl=1;next} in_nl&&/^[[:space:]]*\][[:space:]]*$$/{ok=1;in_nl=0;next} in_nl&&/[^[:space:]]/{bad=1} END{exit !(ok&&!bad)}' || { echo "FAIL Zero-CRT: $$bin"; echo "$$out"; exit 1; }; \
	  echo "Zero-CRT OK: $$bin ($$(stat -c%s "$$bin") bytes)"; \
	done

test-fast: $(FAST_TEST_BINS) $(APP_BINS) check-apps-zero-crt
	@for bin in $(FAST_TEST_BINS); do \
	  ./"$$bin" || exit 1; \
	done

test: $(ALL_BINS) check-zero-crt
	@for bin in $(TEST_BINS); do \
	  ./"$$bin" || exit 1; \
	done

clean:
	rm -rf $(BUILD)

-include $(shell find $(BUILD)/obj -name '*.d' 2>/dev/null)
