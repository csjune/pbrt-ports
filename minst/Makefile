# Native targets execute the suites. Cross targets use check-zero-crt.
PYTHON ?= python3
FLOAT_AS_DOUBLE ?= 0
OPT ?= O3
TARGET ?=
JOBS ?= 6

export MINST LML LLVM_BIN CPU

PROGRAMS := pbrt imgtool cyhair2pbrt nanovdb2pbrt plytool pspec rgb2spec_opt pbrt_test imgtool_test
GOALS := all apps test check check-zero-crt tables $(PROGRAMS)
WANTED := $(if $(MAKECMDGOALS),$(filter $(GOALS),$(MAKECMDGOALS)),all)
FLAGS := $(if $(filter 1,$(FLOAT_AS_DOUBLE)),--double) $(if $(TARGET),--target $(TARGET))

.PHONY: $(GOALS) build-selected
$(GOALS): build-selected
build-selected:
	$(PYTHON) tools/build.py $(FLAGS) --opt $(OPT) -j $(JOBS) $(WANTED)
