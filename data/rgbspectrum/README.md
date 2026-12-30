# Shared RGB-to-spectrum tables (64³)

All seven CPU ports ship the same four Jakob–Hanika sigmoid polynomial tables.
Both FP32 and FP64 builds read **FP32 table data**, just as the reference does.
Changing a standalone optimizer must not silently change a measured build.

## Provenance and format

Generated with the [pinned v4 CPU build](../../docs/V4_REFERENCE.md)
(`25a92cfeb3181fa8e5362fa53ef306b48a20375e`, Clang 23.1.7, Linux x86-64,
`-ffp-contract=off`, host `libm`). Each file is 9,437,444 bytes, little-endian:
`int32 res`, `float32 scale[res]`, `float32 data[3][res][res][res][3]`.
The four tables contain 256 scale values and 9,437,184 coefficients in total.
See [SHA256SUMS](SHA256SUMS). Run from the repository root:

```sh
(cd data/rgbspectrum && sha256sum -c SHA256SUMS)
PBRT_V4_TABLE_DIR=v4/build python3 -m unittest discover -s tools -p test_parity.py -k tables_against_cpu_reference
```

The second check requires generated `rgbspectrum_{srgb,dci_p3,rec2020,aces}.cpp`
files from the matching v4 build. It checks the complete binary, including scale
and signs of zero, not merely the manifest. The ACES file is named
`rgbspectrum_aces2065_1.bin` here. Rebuild the consumers after replacing data.

## Consumers

- [C](../../c/src/data/embedded_luts.c) and [C++20](../../cpp/src/pbrt/util/rgb2spec_tables.cpp): `#embed`.
- [LL](../../ll/lib/data/rgb2spec_tables.ll): `.incbin`.
- Minst embeds the same files with `mem.embed` in [FP32](../../minst/src/single/tables/gamut.ms) and [FP64](../../minst/src/double/tables/gamut.ms).
- [Zig](../../zig/src/data/embedded_luts.zig): `@embedFile`.
- [C#](../../cs/src/Pbrt/Pbrt.csproj): `EmbeddedResource` (opt-out: `-p:PbrtRegenerateRgbTables=true`).
- [v4o](../../v4o/CMakeLists.txt): converted by [bin_to_rgbspectrum_cpp.py](../../tools/bin_to_rgbspectrum_cpp.py) (opt-out: `-DPBRT_REGENERATE_RGB_TO_SPECTRUM_TABLES=ON`).

The standalone `rgb2spec_opt` programs use separate multiply and add operations
in the fit and a fixed cube root in the CIE Lab transform. The fitter keeps the
rounding used to generate the shipped data even when the renderer uses a more
accurate cube root. Check the 16³ sRGB digest and all four complete 64³ fits
from C, Zig, LL and Minst without replacing the shipped files.

```sh
PBRT_FULL_RGB_FITTERS=c,zig,ll,minst python3 -m unittest discover -s tools -p test_parity.py \
    -k test_cpu_fitter_rounding -k test_full_rgb_fitters
```

Set `PBRT_C_RGB2SPEC_OPT`, `PBRT_ZIG_RGB2SPEC_OPT`, `PBRT_LL_RGB2SPEC_OPT` or
`PBRT_MINST_RGB2SPEC_OPT` to the path of a different executable to test it.
