# `pbrt-ll` ABI & Struct Layout Specification

This document is the single source of truth for cross-module `%struct.*` layouts, tagged-union IDs, and OS abstraction signatures in `pbrt-ll`.

## 1. OS & Standard Library Layer (`lml-std` + `lib/os/`)

The renderer and each tool pin their own packages. For the current calling conventions see the [standard API](https://github.com/lml-pkg/lml-std/blob/161d0c127812f96ffb9562e4bc364aaf1644796b/docs/API.md) and [extension API](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/API.md). Rebuild all callers together; prior link names are not aliases.

`@pbrt_sobol_sample_block8` handles lazy setup. Call `@pbrt_sobol_sample_prepared_block8` only after the renderer's table is prepared. Both sample eight consecutive dimensions, not eight paths.

Core OS, filesystem, math, compression, threading and TCP primitives come directly from [`lml-std`](https://github.com/lml-pkg/lml-std) (`lml/core`, `lml/fs`, `lml/math`, `lml/thread`, `lml/compress`, `lml/cli`, `lml/net`):
- Process startup & args: `@lml_linux_save_startup`, `@lml_os_argc`, `@lml_os_argv`, `@lml_exit`
- Streaming file I/O: `@lml_fs_open`, `@lml_fs_read`, `@lml_fs_write`, `@lml_fs_seek`, `@lml_fs_close`
- Threading & clocks: `@lml_thread_spawn`, `@lml_thread_join`, `@lml_thread_affinity_cpu_count`, `@lml_thread_yield`, `@lml_futex_wait`, `@lml_futex_wake`, `@lml_time_monotonic_ns`, `@lml_parallel_{init,cleanup,num_threads,for,for_2d}`
- Arena, RNG, hash, fmt, libm, DEFLATE/zlib/gzip: `@lml_arena_*`, `@lml_rng_*`, `@lml_hash_*`/`@lml_mix_bits`/`@lml_murmur_hash64a`, `@lml_fmt_*`/`@lml_parse_*`, `@lml_{sin,cos,exp,pow,...}`, `@lml_{adler32,crc32,inflate_raw,deflate_raw,zlib_*,gzip_*}`
- Display transport: `@lml_ipv4_parse_endpoint` returns the IPv4 address in network byte order and the port in host byte order. `@lml_tcp_connect_ipv4`, `@lml_tcp_send_all` and `@lml_tcp_close` own the Linux socket operations; `lib/io/display.ll` owns the tev protocol.

`lib/os/` (`pbrt/os`: `os_linux.ll` + `os_linux_x64.ll`) provides the PBRT-specific ELF `_start` shim and memory helpers:

| Symbol | Signature | Description |
|---|---|---|
| `@pbrt_entry` | `i32 ()` | Implemented by executable (`pbrt_main.ll`) or test runner (`test_main.ll`); called by `_start` -> `@pbrt_linux_start` after `@lml_linux_save_startup`. |
| `@pbrt_os_mmap` | `ptr (i64 %bytes)` | Anonymous RW page mapping (`null` on error). |
| `@pbrt_os_munmap` | `void (ptr %addr, i64 %bytes)` | Unmap pages from `@pbrt_os_mmap`. |
| `@pbrt_alloc_zero_with_hugepage_hint` | `ptr (i64 %bytes)` | Zeroed `@lml_alloc_zero_with_hugepage_hint` buffer; release with `@lml_free`, **not** `@pbrt_os_munmap`. |
| `@pbrt_os_madvise_hugepage` | `void (ptr %addr, i64 %bytes)` | Best-effort `@lml_advise_hugepage` hint. Does not change ownership. |

## 2. Core Runtime Structs (`lml-std` ABI-Compatible)

`pbrt-ll` uses `lml-std` structs directly (matching `LmlThread`, `LmlArena`, `LmlRng`, `LmlByteBuf` layouts):

### `%struct.PbrtThread` (24 bytes, align 8)
```llvm
%struct.PbrtThread = type { ptr, i64, i32, i32 }
; 0: stack_base (mmap base including guard page)
; 1: stack_total_bytes
; 2: ctid (futex word; kernel zeroes and wakes on thread exit via CLONE_CHILD_CLEARTID)
; 3: tid
```

### `%struct.PbrtArenaBlock` (24 bytes, align 8) & `%struct.PbrtArena` (32 bytes, align 8)
```llvm
%struct.PbrtArenaBlock = type { ptr, i64, i64 }
; 0: next block ptr, 1: size, 2: used

%struct.PbrtArena = type { ptr, ptr, i64, i64 }
; 0: current block ptr, 1: free-list blocks ptr, 2: block_size, 3: total_allocated
```

### `%struct.PbrtRNG` (16 bytes, align 8) — PCG32 matching `pbrt-v4`
```llvm
%struct.PbrtRNG = type { i64, i64 }
; 0: state, 1: inc
```

### `%struct.LmlByteBuf` (16 bytes, align 8) — from `lml/core`
```llvm
%struct.LmlByteBuf = type { ptr, i32, i32 }
; 0: data, 1: len, 2: cap
```

## 3. Math, Sampling, Spectrum & Scattering Types (`lib/math/`, `lib/data/`)

```llvm
%struct.Interval = type { float, float }              ; 8B: low, high
%struct.Vec2f = type { float, float }                 ; 8B: x, y
%struct.Vec3f = type { float, float, float }          ; 12B: x, y, z
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f } ; 36B: x, y, z orthonormal basis
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }             ; 24B: pMin, pMax
%struct.SquareMatrix3 = type { [9 x float] }          ; 36B: row-major 3x3
%struct.SquareMatrix4 = type { [4 x <4 x float>] }    ; 64B, align 16: 4 SIMD rows
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 } ; 128B, align 16: m, mInv
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 } ; 32B: func, cdf, min, max, funcInt, count
%struct.SampledWavelengths = type { <4 x float>, <4 x float> } ; 32B, align 16: lambda[4], pdf[4]
%struct.RGBSigmoidPoly = type { float, float, float } ; 12B: c0, c1, c2
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, ; r, g, b, w chromaticity
  %struct.SquareMatrix3, %struct.SquareMatrix3,               ; XYZFromRGB, RGBFromXYZ
  ptr, ptr                                                    ; illuminant_471_ptr, rgb2spec_bin_ptr
}
%struct.TrowbridgeReitz = type { float, float }       ; 8B: alpha_x, alpha_y
```

- `SampledSpectrum`: `<4 x float>` (16 bytes, align 16).
- `RGBToSpectrumTable` binary format (produced by `apps/rgb2spec_opt` and embedded via `lib/data/rgb2spec_tables.ll`):
  - `i32 res` (= 64), `float scale[res]`, `float data[3][res][res][res][3]` (little-endian, 9,437,444 bytes per gamut).
- `Interval` matches `lml/math`'s `LmlInterval`. The rounded operators step outward even for exact arithmetic; constructing an interval with zero error preserves the input, including signed zero.
- The first 104 bytes of `RGBColorSpace` match `lml-ext/color`'s `LmlColorSpace`. The renderer integrates the spectral white, passes it to `@lml_color_matrices`, and retains the two spectrum pointers. The generic space has **no** trailing pointers.
- `PiecewiseConstant1D` matches `lml-ext/sampling`'s `LmlPiecewiseConstant1D`. The renderer and `pspec` supply their own direction, point and noise tables. The renderer also owns the 32-byte-aligned SIMD Sobol cache and chooses the dimension mapping.

### Package hierarchy (`linux-x86_64`)

| Local package | Responsibilities and dependencies |
|---|---|
| `pbrt/os` | Process startup and mapping helpers over `lml/core`. |
| `pbrt/runtime` | PBRT statistics, logging and arguments over `pbrt/os` and `lml/{core,fs,math,thread,compress,cli}`. |
| `pbrt/spectrum_data` | Embedded spectral data (`spectrum_data.ll`). |
| `pbrt/math_core` | `float_bits.ll`, `linalg_shims.ll` and `spectrum.ll` over `pbrt/{runtime,spectrum_data}` and `lml-ext/{linalg,color}`. |
| `pbrt/io` | `image.ll` dispatch and threading hooks shared by the renderer, `imgtool` and `plytool`; uses `pbrt/{runtime,math_core}` and `lml-ext/{img,exr,imgproc,ply}`. |
| `pbrt/lib` | Renderer over `pbrt/{runtime,math_core,io}`, `lml/net` and `lml-ext/{sampling,nanovdb,ptex,mesh}`. |

## 4. Zero-CRT Image Codecs & Geometry I/O (`lml-ext` + `lib/io/`)

`%struct.PbrtImage` is layout-identical to `%struct.LmlImage` from [`lml-ext/img`](https://github.com/lml-pkg/lml-ext) (40 bytes, align 8), which provides `@lml_img_*` and `@lml_{png,pfm,qoi,hdr}_{decode,encode}`.

```llvm
; Format enum: 0=U8, 1=Half, 2=Float
; Encoding enum: 0=Linear, 1=sRGB
; WrapMode enum: 0=Black, 1=Clamp, 2=Repeat, 3=OctahedralSphere
%struct.PbrtImage = type {
  i32, i32, i32, i32, ; 0:width, 1:height, 2:n_channels, 3:format
  i32, i32,           ; 4:encoding, 5:colorspace_id
  ptr, i64            ; 6:pixels, 7:data_bytes
}

%struct.PbrtMIPMap = type {
  i32, i32, i32, float, ; 0:n_levels, 1:wrap_mode, 2:filter_mode, 3:max_anisotropy
  ptr                   ; 4:levels ([n_levels x %struct.PbrtImage])
}

; Auxiliary camera rays, carried separately from Ray in path / volpath.
; An inactive state is never read. Projection replaces the origins with
; p + dpdx, p + dpdy; specular scattering then updates the directions.
%struct.PbrtRayDiff = type {
  %struct.Vec3f, %struct.Vec3f, ; rxOrigin, ryOrigin
  %struct.Vec3f, %struct.Vec3f  ; rxDirection, ryDirection
}

%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 0:p, 1:pError, 2:wo
  %struct.Vec3f, %struct.Vec3f,               ; 3:n, 4:shading n
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, ; 5:dpdu, 6:dpdv, 7:uv
  float, i32, i32, i32, i32, i32, i32,         ; 8:t, material, light, mesh, face, inside, outside
  %struct.Vec3f, %struct.Vec3f                ; 15,16:shading dndu,dndv (zero if unavailable)
}

%struct.PbrtTriMeshData = type {
  i32, i32, ; 0:n_verts, 1:n_tris
  ptr,      ; 2:P (n_verts * 3 float)
  ptr,      ; 3:N (n_verts * 3 float or null)
  ptr,      ; 4:UV (n_verts * 2 float or null)
  ptr       ; 5:indices (n_tris * 3 i32)
}
```

`PbrtMIPMap` matches `LmlMIPMap`. `@pbrt_mipmap_init` calls `@lml_mipmap_init_f32` (Lanczos enlargement, sequential FP32 reductions). Pass normalized UV derivatives directly to the `@lml_mipmap_lookup_*_f32` functions. They apply the level policy and accumulate EWA in FP32, not the wider HDR mode of the original entry points. The pyramid owns its levels independently of the source. Release with `@pbrt_mipmap_free`.

`@pbrt_pc1d_init` calls `@lml_pc1d_init_f32_sequential`. Each bin contributes `(abs(value) * span) / count` in FP32. Sampling and release still use the standard `LmlPiecewiseConstant1D` layout.

`@pbrt_blp_intersect_hot` takes a hot bilinear patch, the ray origin and direction, `tMax` and three writable arrays of two floats each (`t`, `u`, `v`). It returns 0–2 intersections in increasing distance order. The FP32 solver needs no caller-supplied projection frame. The second root remains available to alpha-tested traversal.

`PbrtTriMeshData` matches `LmlPlyMesh`, **not** the 80-byte `LmlPlyTriQuadMesh` used for mixed faces. The latter stores separate index buffers and optional face IDs in triangle-then-quad order. `@lml_ply_triquad_triangulate_inplace` duplicates each quad ID for both output triangles. `plytool` passes the owned mesh to `@lml_mesh_displace_triquad_from_image_inplace` and frees it with `@lml_ply_triquad_free`. The renderer keeps non-displaced quads bilinear. `@pbrt_loopsubdiv_build` clamps levels to 0–5 and passes whole index triples to `@lml_mesh_loop_subdivide`.

### Render-only triangle positions

`pbrt_scene_compact_meshes` is an optional, idempotent transition **after**
`pbrt_scene_finalize` and **before** starting workers. The CLI calls it by
default unless `--no-compact-meshes` is set. In a finalized scene's
`PbrtTriMesh` (not the interchange `PbrtTriMeshData` above), field 2 may then be
null for a non-emitter. `MBVH8Pack.cap_flags` bit 3 certifies that every mesh
triangle in this tree has a packed lane. The winning lane supplies positions
for shading. Rendering and scene destruction remain valid; do not re-finalize,
rebuild or query indexed triangles directly after this transition. Standalone
BVH builds never take ownership of vertex arrays.

## 5. Extended I/O & Phase 6 Tagged-Union Extensions

### Extended I/O Structs (`lml-ext/{exr,ptex,nanovdb}`)

`LmlExrMetadata` contains copied values, never pointers into the input. Bits 0–5 denote data window, display window, chromaticities, render time, samples per pixel and MSE. Both windows have inclusive maxima.

```llvm
; Channel descriptor for OpenEXR extended block decompressors (PIZ/PXR24/DWAA/DWAB)
%struct.PbrtExrChannelDesc = type { ptr, i32, i32 } ; 0:name, 1:pixel_type (0=UINT,1=HALF,2=FLOAT), 2:p_linear

%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x float], float, i32, float } ; 84 bytes, align 4

; Ptex handle (112 bytes, align 8)
%struct.PbrtPtex = type { ptr, i64, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, ptr, ptr, ptr, ptr, ptr, ptr, ptr }

; NanoVDB grid handle (112 bytes, align 8) & ReadAccessor (72 bytes, align 8)
%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }
%struct.PbrtNanoVDBAccessor = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64 }
```

`PbrtPtex`, `PbrtNanoVDBGrid` and `PbrtNanoVDBAccessor` keep the corresponding `Lml*` layouts. Ptex publishes lazy face data atomically and uses the renderer's yield hook. A NanoVDB accessor is private to one thread; field 10 holds a sticky invalid-child flag and field 11 caches a pointer into the borrowed grid. Keep the grid alive and immutable until all accessors are finished. Free both grid and texture handles only after all readers have stopped.

### Phase 6 Core Tagged-Union IDs (`lib/core/`, `lib/scene/`)
- **Accelerator** (`PbrtScene.accel_kind`, field 41): `0=SAH BVH`, `1=KdTree`, `2=HLBVH` (when `PbrtBVH.field11 != null`, BVH intersectors delegate to KdTree).
- **Shape** (`PbrtShape.kind`): `0=Sphere`, `1=Disk`, `2=Cylinder`, `3=BilinearPatch` (`extra_ptr -> %struct.BilinearPatchData`, 136B: `p00, p01, p10, p11, n00, n01, n10, n11, uv00, uv01, uv10, uv11, has_n, has_uv`; `LoopSubdiv` tessellates into `%struct.PbrtTriMesh`).
- **Material** (`PbrtMaterial.kind`): `0..8` (Phases 4–5), `9=Mix` (`f1=mat_a, f2=mat_b, f3=amt_tex_id, f7=amount`), `10=Subsurface` (`f4=sigma_a, f5=sigma_s, f7=ru, f8=rv, f9=eta, f11=g`), `11=Measured` (`f1=measured_bsdf_id`).
- **Texture** (`PbrtTexture.kind`): `0=Constant`, `1=ImageMap`, `2=Bilerp`, `3=Checkerboard`, `4=Scale`, `5=Mix`, `6=Fbm`, `7=Wrinkled`, `8=Windy`, `9=Marble`, `10=Dots`, `11=DirectionMix` (`extra_ptr -> %struct.PbrtProcTexData`, 80B), `12=Ptex` (`extra_ptr -> %struct.PbrtPtex`, 112B).
- **Medium** (`PbrtMedium.kind`): `0=Homogeneous`, `1=UniformGrid`, `2=RGBGrid`, `3=Cloud`, `4=NanoVDB` (`f14=density_grid_ptr, f15=temp_grid_ptr, f20=64x64x64 majorant`).
- **Light** (`PbrtLight.kind`): `0=Point`, `1=Spot`, `2=Distant`, `3=DiffuseArea`, `4=UniformInfinite`, `5=ImageInfinite`, `6=Projection` (`f4=pos, f6=tan_half_fov, f7=aspect, f11=img`), `7=Goniometric` (`f2=I, f4=pos, f11=opt_img`), `8=PortalImageInfinite` (`f11=img, f12=portal, f13=4*Vec3f portal_verts`).
  - `DiffuseArea`: `f8` is a nonnegative mesh index or the bitwise complement of a shape index. After finalization `f12` borrows the scene texture array and `f13` borrows the shape (null for meshes). Neither is owned by the light. `f6` holds mesh area, object-space quadric area, or a patch power estimate. Use `pbrt_area_measure` at the actual sample/hit for the reciprocal area PDF, including the local Jacobian.
  - `ImageInfinite`: the packed texel in each distribution is `<4 x float>` (linear RGB and map density). All sizes use FP32 row-conditional and marginal CDFs, not a flat alias table for small maps. Optional 16-bit guides bound the search, not the precision of a CDF entry. Sampling and evaluation read the same density.
  - `PortalImageInfinite`: after preprocessing `f12` owns one block for `%struct.Portal`, the rectified RGB+density texels and a zero-padded FP64 summed-area table. Direct-light samples use the window visible from the reference point; emission uses the full domain. The header stores the resolution, frame and pointers into the block.
- **Camera** (`PbrtCamera.kind`): `0=Perspective`, `1=Orthographic`, `2=Spherical` (`fov >= 0` -> `equalarea`, `fov < 0` -> `equirectangular`), `>=3=Realistic` (`lens_id = kind - 3`; `@pbrt_realistic_lens_rear_z(lens_id)` exposes thick-lens autofocused rear distance).
- **Film** (`PbrtFilm`): field 8 bits 0–2 encode kind (`0=RGB`, `1=GBuffer`, `2=Spectral`); bit 3 opts out of HALF EXR output (`savefp16=false`), bits 4–8 hold the sensor ID, bit 9 requests world-space GBuffer data and bit 10 marks an invalid coordinate system. A zero-initialized film defaults to HALF EXR output.
  - Fields 9/10 own full-resolution RGBW (4 doubles per pixel) and optional splats (3 atomic doubles per pixel). Weighted contributions are formed in `float` first. Field 11 is the filter. Field 12 is `%struct.FilmOptions = { float, ptr, i32, float, float }`: white-balance temperature in K, borrowed output RGB color space, bucket count, minimum and maximum wavelength in nm. Preserve this field and the flags across crop changes.
  - Field 13 owns the optional plane allocated at scene finalization and freed with the film. Spectral: `[nbuckets x { double sum, double weight, double splat }]` per pixel, the last member updated atomically. GBuffer: `%struct.GPixel` has a double visible weight, 3 double albedo sums, 13 floats (position, depth derivatives, two normals and UV), an `i64` count and two RGB float triples for Welford mean and sum of squared deviations. RGB has no auxiliary plane.
  - `%struct.Visible = { i32, [13 x float], <4 x float> }` holds a valid flag, visible geometry and four-wavelength albedo until path completion (field 16 of `%struct.WfPathState` in wavefront mode). Only valid surface samples update geometry and variance. Camera RGB weights include the background.
- **Realistic Camera Wi Sample** (`lib/core/realistic_cam.ll`): `%struct.RealisticCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec3f, %struct.Vec2f, i32 }` (`0:We, 1:wi, 2:pdf, 3:p_lens, 4:p_raster, 5:valid`), returned by `@pbrt_realistic_camera_sample_wi` / `@pbrt_realistic_camera_pdf_we` (kept distinct from Phase 7 BDPT's `@pbrt_bdpt_camera_sample_wi` / `@pbrt_bdpt_camera_pdf_we`).
- **Curve Pre-Blossom Flag** (`PbrtCurve.curve_type`, field 12): low 2 bits (`curve_type & 3`) encode geometry type (`0=Flat`, `1=Cylinder`, `2=Ribbon`); bit 8 (`256`) indicates control points `cp0..cp3` have already been pre-blossomed to `[uMin, uMax]` at parse time via `@pbrt_curve_prepare_subseg` (`w0..w1` remain full-curve widths interpolated by global `u`).

## 6. Phase 7 Integrator IDs & Bidirectional / Photon Structs (`lib/integrators/`)

### Integrator Dispatch (`PbrtScene.integrator_kind`, field 4; `extra_int`, field 34; `extra_float`, field 35)
| ID | Name(s) | Entry Point | `extra_int` / `extra_float` Convention |
|---|---|---|---|
| `0` | `path` | `@pbrt_render_path` | — |
| `1` | `volpath` | `@pbrt_render_volpath` (or `@pbrt_render_wavefront` with `--wavefront`) | — |
| `2` | `simplepath` | `@pbrt_render_simplepath` | `extra_int`: bit 0 = disable `samplelights`, bit 1 = disable `samplebsdf` |
| `3` | `simplevolpath` | `@pbrt_render_volpath` | — |
| `4` | `ambientocclusion`, `ao` | `@pbrt_render_ao` | `extra_int = 1` if `cossample=false`; `extra_float = maxdistance` (`<=0` = Inf) |
| `5` | `lightpath` | `@pbrt_render_lightpath` | — |
| `6` | `randomwalk` | `@pbrt_render_randomwalk` | — |
| `7` | `bdpt` | `@pbrt_render_bdpt` | — |
| `8` | `mlt` | `@pbrt_render_mlt` | `extra_int = bootstrapsamples`; `extra_float = sigma`; `mutationsperpixel` (default `100`) applied to `scene.spp` at `WorldBegin` (independent of `Sampler`, overridden by `--spp`) |
| `9` | `sppm` | `@pbrt_render_sppm` | `extra_int = photonsperiteration`; `extra_float = radius` (parser default `1.0`; `<=0` = auto for programmatic callers) |

### Phase 7 Shared Structs (`bdpt.ll`, `mlt.ll`, `sppm.ll`)
```llvm
; Camera Wi sample (BDPT / LightPath): 0:Wi, 1:wi, 2:pdf, 3:p_raster, 4:p_lens, 5:n_lens
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f }

; Light Le emission sample: 0:L, 1:p, 2:d, 3:n, 4:pdf_pos, 5:pdf_dir, 6:has_normal, 7:valid
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32 }

; BDPT subpath vertex: 0:type (0=Cam,1=Light,2=Surf), 1:delta, 2:beta, 3:pdf_fwd, 4:pdf_rev,
; 5:p, 6:p_err, 7:wo, 8:ng, 9:ns, 10:dpdu, 11:uv, 12:mat_id, 13:light_id, 14:is_on_surface, 15:is_inf_light
%struct.BDPTVertex = type {
  i32, i32, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f, i32, i32, i32, i32
}

; Kelemen Primary Sample Space MLT
%struct.MLTPrimarySample = type { float, i64, float, i64 }
%struct.MLTSampler = type { %struct.PbrtRNG, float, float, i32, ptr, i32, i32, i64, i32, i64, i32, i32 }

; SPPM visible-point pixel & spatial hash grid node
%struct.SPPMPixel = type {
  float, %struct.Vec3f, %struct.Vec3f, float,
  i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32, <4 x float>,
  [3 x float], i32, float
}
%struct.SPPMGridNode = type { ptr, ptr }
```

## 7. Zero-CRT Executable Targets (7 Binaries, `NeededLibraries: []`)

| Binary | Project | Purpose |
|---|---|---|
| `build/pbrt` | `lml.json` | Main spectral CPU + Wavefront renderer (10 integrators, all shapes/materials/textures/media/lights/cameras) |
| `apps/imgtool/build/imgtool` | `apps/imgtool/lml.json` | Image inspection, conversion, diff (`MAE`/`MSE`/`MRSE`/`FLIP`), EXR (incl. PIZ/PXR24/DWAA/DWAB/tiled/multipart), HDR/PNG/PFM/QOI, sky models, assemble/splitn/noisybit |
| `apps/plytool/build/plytool` | `apps/plytool/lml.json` | PLY mesh inspection and processing (`info`, `cat`, `displace`, `split`) |
| `apps/cyhair2pbrt/build/cyhair2pbrt` | `apps/cyhair2pbrt/lml.json` | Cem Yuksel `.hair` to `.pbrt` curve converter |
| `apps/nanovdb2pbrt/build/nanovdb2pbrt` | `apps/nanovdb2pbrt/lml.json` | NanoVDB `.nvdb` to `.pbrt` medium converter |
| `apps/rgb2spec_opt/build/rgb2spec_opt` | `apps/rgb2spec_opt/lml.json` | Jakob-Hanika RGB-to-spectrum 3D table optimizer |
| `apps/pspec/build/pspec` | `apps/pspec/lml.json` | 2D Fourier power spectrum analyzer for sample point sets (`halton`, `sobol`, `pmj02bn`, `stratified`, `lhs`, etc.) |
