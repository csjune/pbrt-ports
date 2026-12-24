# Shared renderer-only Release pipeline for the freestanding ports. Keep the
# input objects and companion tools uninstrumented. Manual profile.py outputs
# live outside pgo/ and cannot be mistaken for an up-to-date Release build.
PGO ?= 1
PGO_DIR := $(BUILD)/pgo
PGO_SCENES := ../tools/pgo/surface.pbrt ../tools/pgo/volume.pbrt
PGO_LINK := PATH="$(LLVM_BIN):$$PATH" python3 ../tools/profile.py $(PGO_PORT) --build $(PGO_BUILD)

ifeq ($(PGO),1)
ifeq ($(PGO_PORT):$(LTO_FLAGS),c:)
$(error PGO=1 requires LTO=full or LTO=thin)
endif
$(PGO_DIR)/trainer: $(PGO_INPUTS) ../tools/profile.py ../tools/profile_writer.c ../tools/pgo.mk
	@mkdir -p $(PGO_DIR)
	$(PGO_LINK) --generate --output $@

$(PGO_DIR)/train.profdata: $(PGO_DIR)/trainer ../tools/train_pgo.py $(PGO_SCENES)
	PATH="$(LLVM_BIN):$$PATH" python3 ../tools/train_pgo.py $(PGO_PORT) $< $@ $(PGO_SCENES)

$(PGO_DIR)/pbrt: $(PGO_DIR)/train.profdata $(PGO_INPUTS) ../tools/profile.py
	$(PGO_LINK) --use $< --output $@

RENDERER := $(PGO_DIR)/pbrt
else ifeq ($(PGO),0)
RENDERER := $(PGO_BASE)
else
$(error PGO must be 0 or 1)
endif

# Switching modes must also work when the selected binary is older than pbrt.
.PHONY: FORCE
$(BUILD)/pbrt: $(RENDERER) FORCE
	@cmp -s $< $@ || { cp $< $@.tmp && mv -f $@.tmp $@; }
