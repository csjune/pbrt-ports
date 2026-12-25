PYTHON ?= python3
FLOAT_AS_DOUBLE ?= 0
LTO ?= full
JOBS ?=
LLVM_BIN ?=

EXTRA_FLAGS :=
ifeq ($(FLOAT_AS_DOUBLE),1)
EXTRA_FLAGS += --float-as-double
endif
ifneq ($(JOBS),)
EXTRA_FLAGS += --jobs $(JOBS)
endif
ifneq ($(LLVM_BIN),)
EXTRA_FLAGS += --llvm-bin $(LLVM_BIN)
endif
ifneq ($(LTO),)
EXTRA_FLAGS += --lto $(LTO)
endif

.PHONY: all apps test check-zero-crt clean

all:
	$(PYTHON) tools/build.py --mode all --test --check-zero-crt $(EXTRA_FLAGS)

apps:
	$(PYTHON) tools/build.py --mode apps $(EXTRA_FLAGS)

test:
	$(PYTHON) tools/build.py --mode tests --test $(EXTRA_FLAGS)

check-zero-crt:
	$(PYTHON) tools/build.py --mode all --check-zero-crt $(EXTRA_FLAGS)

clean:
	rm -rf build build-double
