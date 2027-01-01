# c/Makefile — Zero-CRT, Zero-libc C23 build system (Linux x86-64/aarch64, macOS arm64; Windows via tools/build.py)
LLVM_BIN ?= $(shell if [ -x "$$HOME/.local/llvm-23/bin/clang" ]; then echo "$$HOME/.local/llvm-23/bin"; else dirname "$$(which clang-23 2>/dev/null || which clang)"; fi)
CC       := $(LLVM_BIN)/clang
LLVM_LINK := $(LLVM_BIN)/llvm-link
READOBJ  := $(LLVM_BIN)/llvm-readobj

HOST_OS   := $(shell uname -s)
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_OS),Darwin)
  DEFAULT_TARGET := macos-arm64
else ifneq (,$(filter aarch64 arm64,$(HOST_ARCH)))
  DEFAULT_TARGET := linux-arm64
else
  DEFAULT_TARGET := linux-x64
endif
TARGET ?= $(DEFAULT_TARGET)

ifeq ($(TARGET),linux-x64)
  TRIPLE     := x86_64-unknown-linux-gnu
  IS_LINUX   := 1
  IS_MACOS   := 0
  IS_ARM64   := 0
  SYS_ASM    := src/sys/start_x86_64.S
  SYS_OS_SRC :=
else ifeq ($(TARGET),linux-arm64)
  TRIPLE     := aarch64-unknown-linux-gnu
  IS_LINUX   := 1
  IS_MACOS   := 0
  IS_ARM64   := 1
  SYS_ASM    := src/sys/start_aarch64.S
  SYS_OS_SRC :=
else ifeq ($(TARGET),macos-arm64)
  TRIPLE     := arm64-apple-macos11
  IS_LINUX   := 0
  IS_MACOS   := 1
  IS_ARM64   := 1
  SYS_ASM    :=
  SYS_OS_SRC := src/sys/os_macos.c
else
  $(error Unsupported Makefile TARGET=$(TARGET); use tools/build.py for Windows targets)
endif

IS_CROSS := $(if $(filter $(TARGET),$(DEFAULT_TARGET)),0,1)

BUILD_NATIVE    ?= $(if $(filter 1,$(IS_CROSS)),0,1)
FLOAT_AS_DOUBLE ?= 0
LTO             ?= full
BUILD           ?= $(if $(filter 1,$(FLOAT_AS_DOUBLE)),build-double,build)

ifeq ($(IS_ARM64),1)
  ARCH_FLAGS := $(if $(filter 1,$(BUILD_NATIVE)),-mcpu=native,-march=armv8-a+simd) -mno-outline-atomics
else
  ARCH_FLAGS := $(if $(filter 1,$(BUILD_NATIVE)),-march=native,-march=x86-64-v3)
endif

ifeq ($(LTO),full)
  LTO_FLAGS   := -flto=full
ifeq ($(IS_LINUX),1)
  LTO_LDFLAGS := -Wl,--lto-O3,--icf=safe
else
  LTO_LDFLAGS :=
endif
else ifneq ($(filter 1 thin,$(LTO)),)
  LTO_FLAGS   := -flto=thin
ifeq ($(IS_LINUX),1)
  LTO_LDFLAGS := -Wl,--lto-O3,--icf=safe,-mllvm,-import-instr-limit=800
else
  LTO_LDFLAGS :=
endif
else
  LTO_FLAGS   :=
  LTO_LDFLAGS :=
endif

PGO ?= $(if $(filter 1,$(FLOAT_AS_DOUBLE)),0,$(if $(and $(filter 1,$(IS_LINUX)),$(filter 0,$(IS_CROSS)),$(LTO_FLAGS)),1,0))

FP64_FLAGS := $(if $(filter 1,$(FLOAT_AS_DOUBLE)),-DPBRT_FLOAT_AS_DOUBLE,)

CFLAGS_COMMON := -std=c23 -O3 -target $(TRIPLE) $(ARCH_FLAGS) $(LTO_FLAGS) $(FP64_FLAGS) \
                 -ffreestanding -nostdlib -nodefaultlibs \
                 -fno-math-errno -fno-trapping-math -ffp-contract=off $(if $(filter 1,$(IS_LINUX)),-fno-plt,) \
                 -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables \
                 -ffunction-sections -fdata-sections \
                 -Wall -Wextra -Werror=implicit-function-declaration -Wno-unused-function \
                 -MMD -MP -Isrc

ifeq ($(IS_MACOS),1)
  SDKROOT := $(shell xcrun --show-sdk-path 2>/dev/null)
  LDFLAGS := -target $(TRIPLE) -isysroot $(SDKROOT) -nostdlib -Wl,-dead_strip -Wl,-e,_main -lSystem
else
  LDFLAGS := -target $(TRIPLE) -fuse-ld=lld -nostdlib -nodefaultlibs $(LTO_FLAGS) $(LTO_LDFLAGS) \
             -Wl,-e,_start,--gc-sections,--build-id=none
endif

# perf DWARF diagnostics must not reuse or replace release objects.
ifeq ($(UNWIND),1)
  ifneq ($(TARGET)/$(PGO),linux-x64/0)
    $(error UNWIND=1 requires linux-x64 and PGO=0)
  endif
  override BUILD := $(BUILD)/unwind
  CFLAGS_COMMON := $(filter-out -fno-asynchronous-unwind-tables -fno-unwind-tables,$(CFLAGS_COMMON)) -fasynchronous-unwind-tables
  LDFLAGS += -Wl,-z,separate-code
endif

SYS_SRCS := src/sys/math.c src/sys/thread.c src/sys/io_fmt.c src/sys/display.c $(SYS_OS_SRC)
MEM_SRC  := src/sys/mem.c

DATA_SRCS := src/data/primes_data.c src/data/spectrum_data.c src/data/embedded_luts.c

CODEC_SRCS := src/codec/deflate.c src/codec/img_png.c src/codec/img_pfm.c \
              src/codec/img_exr.c src/codec/img_ptex.c src/codec/ply.c src/codec/nanovdb.c

CORE_SRCS := src/core/sampling.c src/core/spectrum.c src/core/bxdf.c src/core/bssrdf.c \
             src/core/texture.c src/core/film_camera.c

GEO_SRCS := src/geo/shapes.c src/geo/bvh.c src/geo/media.c src/geo/lights.c

SCENE_SRCS := src/scene/lexer.c src/scene/parser.c src/scene/material.c src/scene/scene.c

INT_SRCS := src/integrators/path.c src/integrators/bdpt.c \
            src/integrators/sppm.c src/integrators/wavefront.c src/integrators/function.c

SYS_ASM_OBJ := $(if $(SYS_ASM),$(patsubst src/%.S,$(BUILD)/obj/%.o,$(SYS_ASM)),)
SYS_OBJS    := $(SYS_ASM_OBJ) \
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
                  $(BUILD)/test_imgtool $(BUILD)/test_cli

INT_TEST_BINS  := $(BUILD)/test_scene $(BUILD)/test_path $(BUILD)/test_bdpt \
                  $(BUILD)/test_sppm $(BUILD)/test_wavefront $(BUILD)/test_function

TEST_BINS := $(FAST_TEST_BINS) $(INT_TEST_BINS)
ALL_BINS  := $(APP_BINS) $(TEST_BINS)

RGB2SPEC_DATA := ../data/rgbspectrum/rgbspectrum_srgb.bin ../data/rgbspectrum/rgbspectrum_dci_p3.bin \
                 ../data/rgbspectrum/rgbspectrum_rec2020.bin ../data/rgbspectrum/rgbspectrum_aces2065_1.bin

.PHONY: all apps gen-rgb2spec test test-fast check-zero-crt check-apps-zero-crt clean

all: apps

apps: $(APP_BINS)

# Make does not track flag changes. Invalidate old bitcode on a mode change.
LTO_STAMP := $(BUILD)/obj/.lto
FP64_STAMP := $(BUILD)/obj/.fp64
TARGET_STAMP := $(BUILD)/obj/.target
.PHONY: FORCE
$(LTO_STAMP): FORCE
	@mkdir -p $(dir $@)
	@if [ ! -f $@ ] || [ "$$(cat $@)" != "$(LTO_FLAGS)" ]; then printf '%s\n' '$(LTO_FLAGS)' > $@; fi
$(FP64_STAMP): FORCE
	@mkdir -p $(dir $@)
	@if [ ! -f $@ ] || [ "$$(cat $@)" != "$(FLOAT_AS_DOUBLE)" ]; then printf '%s\n' '$(FLOAT_AS_DOUBLE)' > $@; fi
$(TARGET_STAMP): FORCE
	@mkdir -p $(dir $@)
	@if [ ! -f $@ ] || [ "$$(cat $@)" != "$(TARGET)" ]; then printf '%s\n' '$(TARGET)' > $@; fi

$(BUILD)/obj/sys/%.o: src/sys/%.S $(TARGET_STAMP)
	@mkdir -p $(dir $@)
	$(CC) -target $(TRIPLE) -c $< -o $@

# mem.c MUST be compiled with -fno-builtin so memcpy/memset/memmove never self-recurse.
# On macOS, compile mem.c without -flto so Apple ld always finds compiler-emitted memcpy/memset.
ifeq ($(IS_MACOS),1)
MEM_CFLAGS := $(filter-out -flto=%,$(CFLAGS_COMMON)) -fno-builtin
else
MEM_CFLAGS := $(CFLAGS_COMMON) -fno-builtin
endif

$(BUILD)/obj/sys/mem.o: $(MEM_SRC) src/sys/mem.h src/sys/types.h src/sys/syscall.h $(LTO_STAMP) $(FP64_STAMP) $(TARGET_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(MEM_CFLAGS) -c $< -o $@

$(BUILD)/obj/data/embedded_luts.o: src/data/embedded_luts.c $(RGB2SPEC_DATA) $(LTO_STAMP) $(FP64_STAMP) $(TARGET_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

$(BUILD)/obj/%.o: src/%.c $(LTO_STAMP) $(FP64_STAMP) $(TARGET_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

$(BUILD)/obj/tests/%.o: tests/%.c $(LTO_STAMP) $(FP64_STAMP) $(TARGET_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS_COMMON) -c $< -o $@

ifeq ($(IS_MACOS),1)
ifneq ($(strip $(LTO)),)
define LINK_BIN
	@mkdir -p $(dir $@)
	$(LLVM_LINK) $(filter-out $(BUILD)/obj/sys/mem.o,$^) -o $@.bc
	$(CC) -target $(TRIPLE) $(ARCH_FLAGS) -O3 -fno-stack-protector -c $@.bc -o $@.o
	$(CC) $(LDFLAGS) $@.o $(BUILD)/obj/sys/mem.o -o $@
	@rm -f $@.bc $@.o
endef
else
define LINK_BIN
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@
endef
endif
else
define LINK_BIN
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) $^ -o $@
endef
endif

# All 7 Zero-CRT, Zero-libc PBRT-v4 CLI Binaries
PBRT_OBJS := $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(INT_OBJS) $(BUILD)/obj/apps/pbrt_main.o

$(BUILD)/pbrt.objects: $(PBRT_OBJS) Makefile
	@printf '%s\n' $(abspath $(PBRT_OBJS)) > $@

$(BUILD)/pbrt-base: $(PBRT_OBJS)
	$(LINK_BIN)

ifeq ($(PGO),1)
PGO_PORT := c
PGO_BUILD := $(BUILD)
PGO_INPUTS := $(BUILD)/pbrt.objects
PGO_BASE := $(BUILD)/pbrt-base
include ../tools/pgo.mk
else
$(BUILD)/pbrt: $(BUILD)/pbrt-base
	@cp -f $< $@
endif

$(BUILD)/rgb2spec_opt: $(SYS_OBJS) $(BUILD)/obj/apps/rgb2spec_opt_main.o
	$(LINK_BIN)

$(BUILD)/imgtool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/spectrum.o $(BUILD)/obj/apps/imgtool_main.o
	$(LINK_BIN)

$(BUILD)/plytool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/apps/plytool_main.o
	$(LINK_BIN)

$(BUILD)/pspec: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/sampling.o $(BUILD)/obj/apps/pspec_main.o
	$(LINK_BIN)

$(BUILD)/nanovdb2pbrt: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/apps/nanovdb2pbrt_main.o
	$(LINK_BIN)

$(BUILD)/cyhair2pbrt: $(SYS_OBJS) $(BUILD)/obj/apps/cyhair2pbrt_main.o
	$(LINK_BIN)

# Optional: generate standalone 64^3 RGB->Spectrum tables with Zero-CRT rgb2spec_opt.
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

gen-rgb2spec: data/rgbspectrum_srgb.bin data/rgbspectrum_dci_p3.bin \
              data/rgbspectrum_rec2020.bin data/rgbspectrum_aces2065_1.bin

# Freestanding Zero-CRT Unit Test Binaries
$(BUILD)/c_test: $(SYS_OBJS) $(BUILD)/obj/tests/test_main.o
	$(LINK_BIN)

$(BUILD)/test_codec_img: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/tests/test_codec_img.o
	$(LINK_BIN)

$(BUILD)/test_codec_geo: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/tests/test_codec_geo.o
	$(LINK_BIN)

$(BUILD)/test_core_optics: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/tests/test_core_optics.o
	$(LINK_BIN)

$(BUILD)/test_tex_film: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/tests/test_tex_film.o
	$(LINK_BIN)

$(BUILD)/test_geo_bvh: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(BUILD)/obj/tests/test_geo_bvh.o
	$(LINK_BIN)

$(BUILD)/test_media_lights: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(BUILD)/obj/tests/test_media_lights.o
	$(LINK_BIN)

$(BUILD)/test_parser: $(SYS_OBJS) $(CODEC_OBJS) $(BUILD)/obj/scene/lexer.o $(BUILD)/obj/scene/parser.o $(BUILD)/obj/tests/test_parser.o
	$(LINK_BIN)

$(BUILD)/test_material: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(BUILD)/obj/scene/material.o $(BUILD)/obj/tests/test_material.o
	$(LINK_BIN)

$(BUILD)/test_scene: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/tests/test_scene.o
	$(LINK_BIN)

$(BUILD)/test_cli: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(INT_OBJS) $(BUILD)/obj/tests/test_cli.o
	$(LINK_BIN)

$(BUILD)/test_imgtool: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(BUILD)/obj/core/spectrum.o $(BUILD)/obj/tests/test_imgtool.o
	$(LINK_BIN)

$(BUILD)/test_path: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/path.o $(BUILD)/obj/tests/test_path.o
	$(LINK_BIN)

$(BUILD)/test_bdpt: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/bdpt.o $(BUILD)/obj/tests/test_bdpt.o
	$(LINK_BIN)

$(BUILD)/test_sppm: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/sppm.o $(BUILD)/obj/tests/test_sppm.o
	$(LINK_BIN)

$(BUILD)/test_function: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/function.o $(BUILD)/obj/tests/test_function.o
	$(LINK_BIN)

$(BUILD)/test_wavefront: $(SYS_OBJS) $(DATA_OBJS) $(CODEC_OBJS) $(CORE_OBJS) $(GEO_OBJS) $(SCENE_OBJS) $(BUILD)/obj/integrators/path.o $(BUILD)/obj/integrators/wavefront.o $(BUILD)/obj/tests/test_wavefront.o
	$(LINK_BIN)

ifeq ($(IS_MACOS),1)
define CHECK_ZERO_CRT
	@for bin in $(1); do \
	  libs="$$(otool -L "$$bin" | awk 'NR > 1 {sub(/^[[:space:]]+/, ""); sub(/ \(compatibility version .*/, ""); print}')"; \
	  if [ "$$libs" != "/usr/lib/libSystem.B.dylib" ]; then \
	    echo "FAIL Zero-CRT (macOS): $$bin -> $$libs"; exit 1; \
	  fi; \
	  echo "Zero-CRT OK: $$bin ($$(wc -c < "$$bin" | tr -d ' ') bytes, libSystem.B.dylib only)"; \
	done
endef
else
define CHECK_ZERO_CRT
	@for bin in $(1); do \
	  out="$$($(READOBJ) --needed-libs "$$bin")"; \
	  echo "$$out" | awk '/NeededLibraries[[:space:]]*\[/{if($$0~/\[[[:space:]]*\][[:space:]]*$$/){ok=1;next} in_nl=1;next} in_nl&&/^[[:space:]]*\][[:space:]]*$$/{ok=1;in_nl=0;next} in_nl&&/[^[:space:]]/{bad=1} END{exit !(ok&&!bad)}' || { echo "FAIL Zero-CRT: $$bin"; echo "$$out"; exit 1; }; \
	  echo "Zero-CRT OK: $$bin ($$(wc -c < "$$bin" | tr -d ' ') bytes)"; \
	done
endef
endif

check-apps-zero-crt: $(APP_BINS)
	$(call CHECK_ZERO_CRT,$(APP_BINS))

check-zero-crt: $(ALL_BINS)
	$(call CHECK_ZERO_CRT,$(ALL_BINS))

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
