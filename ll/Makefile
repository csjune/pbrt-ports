# LML --profile expects sample profiles, not the IR instrumentation counts
# used here. Keep its binary and validated link stamp separate from Release.
LLVM_BIN ?= $(shell dirname "$$(command -v clang)")
LML ?= lml
BUILD := build
PGO_PORT := ll
PGO_BUILD := $(BUILD)/unprofiled
PGO_BASE := $(PGO_BUILD)/pbrt
TABLES := $(wildcard lib/data/bin/*.bin)
PGO_INPUTS := $(PGO_BASE) $(TABLES)

.PHONY: all release
all: release
release: $(BUILD)/pbrt

# LML resolves transitive packages and updates the binary only on a change.
# The assembler's .incbin dependencies are not visible to the LML cache.
$(PGO_BASE): $(TABLES) FORCE
	@mkdir -p $(PGO_BUILD)
	PATH="$(LLVM_BIN):$$PATH" $(LML) build --lto full $(if $(filter $(TABLES),$?),--rebuild) -o $@

include ../tools/pgo.mk
