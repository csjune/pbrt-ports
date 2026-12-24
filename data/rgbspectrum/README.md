# Shared RGB-to-Spectrum Tables (`res=64`)

These four little-endian binary files are the canonical 64³ Jakob–Hanika RGB-to-spectrum sigmoid polynomial lookup tables shared across `c/`, `ll/`, `cs/`, and `v4o/`:

- `rgbspectrum_srgb.bin` (`sRGB`, 9,437,444 bytes)
- `rgbspectrum_dci_p3.bin` (`DCI_P3`, 9,437,444 bytes)
- `rgbspectrum_rec2020.bin` (`REC2020`, 9,437,444 bytes)
- `rgbspectrum_aces2065_1.bin` (`ACES2065_1`, 9,437,444 bytes)

## Provenance & Format

- **Source**: generated once from upstream `pbrt-v4` `5345b61` `rgb2spec_opt` (`res=64`) on Linux x86-64 (glibc `libm` `cbrt`), verified bit-exact (0 scale, 0 coefficient mismatches across all 9,437,440 coefficients) against `v4o` and `cs` `rgb2spec_opt` as well as round-tripped C++ output from `tools/bin_to_rgbspectrum_cpp.py`.
- **Binary layout**: `int32 res` (64), `float32 scale[res]`, `float32 data[3][res][res][res][3]` (little-endian).
- **Checksums**: see `SHA256SUMS`.

## Consumers

- `c/`: embedded directly via C23 `#embed` in `c/src/data/embedded_luts.c`.
- `ll/`: embedded directly via `.incbin` in `ll/lib/data/rgb2spec_tables.ll`.
- `cs/`: embedded directly as `EmbeddedResource` in `cs/src/Pbrt/Pbrt.csproj` (set `-p:PbrtRegenerateRgbTables=true` to regenerate via `Pbrt.Rgb2SpecOpt`).
- `v4o/`: converted to `rgbspectrum_*.cpp` at build time by `tools/bin_to_rgbspectrum_cpp.py` (set `-DPBRT_REGENERATE_RGB_TO_SPECTRUM_TABLES=ON` to run `rgb2spec_opt`).

All standalone `rgb2spec_opt` binaries remain intact (including Zero-CRT `c` and `ll` builds).
