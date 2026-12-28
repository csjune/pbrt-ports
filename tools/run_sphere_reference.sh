#!/usr/bin/env bash
# Build the oblique-sphere probe from the pinned v4 checkout on a POSIX host.
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

case "$(uname -s)" in
  Darwin) target=(-DPBRT_IS_OSX -Wl,-dead_strip) ;;
  Linux) target=(-DPBRT_IS_LINUX -Wl,--gc-sections) ;;
  *) echo "Expected macOS or Linux" >&2; exit 2 ;;
esac

compiler=${CXX:-clang++}
"$compiler" --version
for bits in 32 64; do
  precision=-UPBRT_FLOAT_AS_DOUBLE
  if [[ "$bits" == 64 ]]; then precision=-DPBRT_FLOAT_AS_DOUBLE; fi
  "$compiler" -std=c++17 -O3 -DNDEBUG -ffp-contract=off -DPBRT_HAVE_POSIX_MEMALIGN \
    -ffunction-sections -fdata-sections "${target[@]}" "$precision" \
    -Iv4/src -Iv4/src/ext -Iv4/src/ext/double-conversion \
    tools/sphere_reference.cpp v4/src/pbrt/util/{transform,stats,print,log,pstd,check}.cpp \
    -o "$work/sphere"
  "$work/sphere"
done
