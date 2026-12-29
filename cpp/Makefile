PYTHON ?= python3
LLVM_BIN ?= $(shell if [ -x "$$HOME/.local/llvm-23/bin/clang" ]; then echo "$$HOME/.local/llvm-23/bin"; else dirname "$$(which clang-23 2>/dev/null || which clang)"; fi)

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
IS_CROSS := $(if $(filter $(TARGET),$(DEFAULT_TARGET)),0,1)
IS_LINUX := $(if $(filter linux-%,$(TARGET)),1,0)

BUILD_NATIVE    ?= $(if $(filter 1,$(IS_CROSS)),0,1)
FLOAT_AS_DOUBLE ?= 0
LTO             ?= full
JOBS            ?=
BUILD           ?= $(if $(filter 1,$(FLOAT_AS_DOUBLE)),build-double,build)
PGO             ?= $(if $(filter 1,$(FLOAT_AS_DOUBLE)),0,$(if $(and $(filter 1,$(IS_LINUX)),$(filter 0,$(IS_CROSS)),$(filter full thin,$(LTO))),1,0))

EXTRA_FLAGS := --target $(TARGET) --llvm-bin $(LLVM_BIN) --lto $(LTO)
ifeq ($(BUILD_NATIVE),1)
EXTRA_FLAGS += --native
endif
ifeq ($(FLOAT_AS_DOUBLE),1)
EXTRA_FLAGS += --float-as-double
endif
ifneq ($(JOBS),)
EXTRA_FLAGS += --jobs $(JOBS)
endif

.PHONY: all apps test check-zero-crt clean pbrt-pgo-link

ifeq ($(PGO),1)
LTO_FLAGS := -flto=$(LTO)
PGO_PORT := cpp
PGO_BUILD := $(BUILD)
PGO_INPUTS := $(BUILD)/pbrt.objects
PGO_BASE := $(BUILD)/pbrt-base
include ../tools/pgo.mk
endif

all:
ifeq ($(PGO),1)
	$(PYTHON) tools/build.py --mode all --pbrt-output-name pbrt-base --check-zero-crt $(EXTRA_FLAGS)
	$(MAKE) $(BUILD)/pbrt
	$(LLVM_BIN)/llvm-readobj --needed-libs $(BUILD)/pbrt | awk '/NeededLibraries[[:space:]]*\[/{if($$0~/\[[[:space:]]*\][[:space:]]*$$/){ok=1;next} in_nl=1;next} in_nl&&/^[[:space:]]*\][[:space:]]*$$/{ok=1;in_nl=0;next} in_nl&&/[^[:space:]]/{bad=1} END{exit !(ok&&!bad)}'
	@echo "Zero-CRT OK: $(BUILD)/pbrt ($$(wc -c < $(BUILD)/pbrt | tr -d ' ') bytes)"
	@cd $(BUILD) && ./test_zstd
	$(PYTHON) tools/run_tests.py $(BUILD)/pbrt_test
else
	$(PYTHON) tools/build.py --mode all --test --check-zero-crt $(EXTRA_FLAGS)
endif

apps:
ifeq ($(PGO),1)
	$(PYTHON) tools/build.py --mode apps --pbrt-output-name pbrt-base --check-zero-crt $(EXTRA_FLAGS)
	$(MAKE) $(BUILD)/pbrt
	$(LLVM_BIN)/llvm-readobj --needed-libs $(BUILD)/pbrt | awk '/NeededLibraries[[:space:]]*\[/{if($$0~/\[[[:space:]]*\][[:space:]]*$$/){ok=1;next} in_nl=1;next} in_nl&&/^[[:space:]]*\][[:space:]]*$$/{ok=1;in_nl=0;next} in_nl&&/[^[:space:]]/{bad=1} END{exit !(ok&&!bad)}'
	@echo "Zero-CRT OK: $(BUILD)/pbrt ($$(wc -c < $(BUILD)/pbrt | tr -d ' ') bytes)"
else
	$(PYTHON) tools/build.py --mode apps $(EXTRA_FLAGS)
endif

test:
	$(PYTHON) tools/build.py --mode tests --test $(EXTRA_FLAGS)

check-zero-crt:
	$(PYTHON) tools/build.py --mode all --check-zero-crt $(EXTRA_FLAGS)

clean:
	rm -rf build build-double
