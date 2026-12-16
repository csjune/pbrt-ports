#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.local/llvm-23/bin:$PATH"
LML="${LML:-lml}"

(cd "$ROOT/apps/rgb2spec_opt" && "$LML" build)
mkdir -p "$ROOT/lib/data/bin"
"$ROOT/apps/rgb2spec_opt/build/rgb2spec_opt" 64 "$ROOT/lib/data/bin/rgbspectrum_srgb.bin" sRGB
"$ROOT/apps/rgb2spec_opt/build/rgb2spec_opt" 64 "$ROOT/lib/data/bin/rgbspectrum_dci_p3.bin" DCI_P3
"$ROOT/apps/rgb2spec_opt/build/rgb2spec_opt" 64 "$ROOT/lib/data/bin/rgbspectrum_rec2020.bin" REC2020
"$ROOT/apps/rgb2spec_opt/build/rgb2spec_opt" 64 "$ROOT/lib/data/bin/rgbspectrum_aces2065_1.bin" ACES2065_1
