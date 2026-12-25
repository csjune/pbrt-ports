# zig/Makefile — Zero-CRT Zig 0.17.1 build wrapper matching c/Makefile & cpp/Makefile conventions.
ZIG ?= $(shell if [ -x "$$HOME/.local/zig-0.17.1/zig" ]; then echo "$$HOME/.local/zig-0.17.1/zig"; else which zig; fi)
PYTHON ?= python3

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

IS_CROSS        := $(if $(filter $(TARGET),$(DEFAULT_TARGET)),0,1)
BUILD_NATIVE    ?= $(if $(filter 1,$(IS_CROSS)),0,1)
FLOAT_AS_DOUBLE ?= 0
BUILD           ?= $(if $(filter 1,$(FLOAT_AS_DOUBLE)),build-double,build)

BUILD_FLAGS := --zig "$(ZIG)" --target "$(TARGET)" --out-dir "$(BUILD)"
ifeq ($(FLOAT_AS_DOUBLE),1)
  BUILD_FLAGS += --float-as-double
endif
ifeq ($(BUILD_NATIVE),1)
  BUILD_FLAGS += --native
endif

.PHONY: all apps test test-debug check-zero-crt check-all-targets gen-tables clean

all: apps

gen-tables:
	cd .. && $(PYTHON) zig/tools/gen_tables.py

apps:
	$(PYTHON) tools/build.py $(BUILD_FLAGS)

check-zero-crt:
	$(PYTHON) tools/build.py $(BUILD_FLAGS) --check-zero-crt

test:
	$(PYTHON) tools/build.py $(BUILD_FLAGS) --check-zero-crt --test

test-debug:
	$(PYTHON) tools/build.py $(BUILD_FLAGS) --debug --test

check-all-targets:
	@for t in linux-x64 linux-arm64 windows-x64 windows-arm64 macos-arm64; do \
	  echo "=== Building & verifying Zero-CRT for $$t ==="; \
	  $(PYTHON) tools/build.py --zig "$(ZIG)" --target "$$t" $(if $(filter 1,$(FLOAT_AS_DOUBLE)),--float-as-double,) --check-zero-crt || exit 1; \
	done

clean:
	rm -rf build build-double zig-out .zig-cache
