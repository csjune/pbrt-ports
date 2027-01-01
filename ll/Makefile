# LML --profile expects sample profiles, not the IR instrumentation counts
# used here. Keep its binary and validated link stamp separate from Release.
LLVM_BIN ?= $(shell dirname "$$(command -v clang)")
LML ?= lml
FLOAT_AS_DOUBLE ?= 0
UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)
TARGET ?=
BUILD_NATIVE ?= $(if $(TARGET),0,1)
TARGET_FLAG := $(if $(TARGET),--target $(TARGET),)
ifeq ($(BUILD_NATIVE),0)
  ifeq ($(TARGET),linux-x86_64)
    CPU_FLAG := --cpu x86-64-v3
  else ifeq ($(TARGET),)
    ifeq ($(UNAME_S)/$(UNAME_M),Linux/x86_64)
      CPU_FLAG := --cpu x86-64-v3
    else
      CPU_FLAG :=
    endif
  else
    CPU_FLAG :=
  endif
else
  CPU_FLAG :=
endif
EXE_EXT := $(if $(filter windows%,$(TARGET)),.exe,)
TABLES := $(wildcard lib/data/bin/*.bin) $(wildcard ../data/rgbspectrum/*.bin)

.PHONY: all release test FORCE

ifeq ($(FLOAT_AS_DOUBLE),1)
BUILD := build-double
FP64_PROJ := $(BUILD)/project
FP64_SRCS := lml.json lml.lock tools/gen_fp64.py tools/gen_tables.py tools/fhex.py \
	$(wildcard lib/*.ll lib/*/*.ll lib/*/*.json src/*.ll tests/*.ll) $(TABLES) \
	$(wildcard tests/data/* ../cs/tests/Pbrt.Tests/Data/*.exr)

all: release
release: $(BUILD)/pbrt$(EXE_EXT)

$(FP64_PROJ)/.stamp: $(FP64_SRCS)
	@mkdir -p $(BUILD)
	python3 tools/gen_fp64.py $(FP64_PROJ)
	@touch $@

$(BUILD)/pbrt$(EXE_EXT): $(FP64_PROJ)/.stamp
	cd $(FP64_PROJ) && PATH="$(LLVM_BIN):$$PATH" $(LML) lint
	cd $(FP64_PROJ) && PATH="$(LLVM_BIN):$$PATH" $(LML) build $(TARGET_FLAG) $(CPU_FLAG) --lto full -o build/pbrt$(EXE_EXT)
	cp -f $(FP64_PROJ)/build/pbrt$(EXE_EXT) $@

test: $(FP64_PROJ)/.stamp
	python3 tests/test_literals.py
	python3 tests/test_fp64_fixtures.py
	python3 tests/check_packages.py --fp64-ir $(FP64_PROJ)
	python3 tests/check_fp64_keys.py $(FP64_PROJ)/lib/core/bvh.ll
	cd $(FP64_PROJ) && PATH="$(LLVM_BIN):$$PATH" $(LML) test $(CPU_FLAG)
else
BUILD := build
# Automatic IR PGO is enabled only on native Linux builds.
ifeq ($(UNAME_S)$(TARGET),Linux)
PGO ?= 1
else
PGO ?= 0
endif
PGO_PORT := ll
PGO_BUILD := $(BUILD)/unprofiled
PGO_BASE := $(PGO_BUILD)/pbrt$(EXE_EXT)
PGO_INPUTS := $(PGO_BASE) $(TABLES)

all: release
release: $(BUILD)/pbrt$(EXE_EXT)

# LML resolves transitive packages and updates the binary only on a change.
# The assembler's .incbin dependencies are not visible to the LML cache.
$(PGO_BASE): $(TABLES) FORCE
	@mkdir -p $(PGO_BUILD)
	PATH="$(LLVM_BIN):$$PATH" $(LML) build $(TARGET_FLAG) $(CPU_FLAG) --lto full $(if $(filter $(TABLES),$?),--rebuild) -o $@

test:
	PATH="$(LLVM_BIN):$$PATH" $(LML) test $(CPU_FLAG)

ifeq ($(PGO),1)
include ../tools/pgo.mk
else
$(BUILD)/pbrt$(EXE_EXT): $(PGO_BASE)
	cp -f $< $@
endif
endif

# Linux x64, O3, Full LTO only. Never replace the normal renderer or its stamp.
LML_UNWIND ?= $(dir $(shell command -v $(LML)))../tools/unwind.py
UNWIND_PROJECT := $(if $(filter 1,$(FLOAT_AS_DOUBLE)),$(FP64_PROJ),.)
.PHONY: unwind
unwind: $(if $(filter 1,$(FLOAT_AS_DOUBLE)),$(FP64_PROJ)/.stamp,)
	@test "$(UNAME_S)/$(UNAME_M)/$(TARGET)/$(PGO)" = Linux/x86_64//0 || { echo 'unwind requires native Linux x64 and PGO=0'; exit 1; }
	@test -f "$(LML_UNWIND)" || { echo 'Set LML_UNWIND to the LML checkout tools/unwind.py'; exit 1; }
	cd $(UNWIND_PROJECT) && PATH="$(LLVM_BIN):$$PATH" $(LML) lint
	cd $(UNWIND_PROJECT) && PATH="$(LLVM_BIN):$$PATH" $(LML) build $(CPU_FLAG) --lto full --rebuild -o build/control/pbrt
	cd $(UNWIND_PROJECT) && PATH="$(LLVM_BIN):$$PATH" python3 "$(abspath $(LML_UNWIND))" build/control/pbrt
