# `pbrt-ll` ABI & Struct Layout Specification

This document is the single source of truth for cross-module `%struct.*` layouts, tagged-union IDs, and OS abstraction signatures in `pbrt-ll`.

## 1. OS & Standard Library Layer (`lml-std` + `lib/os/`)

The renderer and each tool pin their own packages. For the current calling conventions see the [standard API](https://github.com/lml-pkg/lml-std/blob/2f98dd65d95a4224ec5d6cff72ab724103139b52/docs/api/README.md) and [extension API](https://github.com/lml-pkg/lml-ext/blob/76f4d8fa402b994ffd51c6225b00de19634825fa/docs/api/README.md). Rebuild all callers together; prior link names are not aliases.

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

CPU VolPath uses two consecutive sampler dimensions to seed shadow tracking at the first unoccluded medium segment. The sequence and offset hash the first and second values separately. Vacuum and opaque blockers consume no extra dimensions. The stream continues across interfaces.

Wavefront shadow tracking uses `Hash(origin)` as the sequence and `Hash(direction) ^ Hash(pixelX, pixelY, sampleIndex, depth, seed)` as the offset. The second hash covers five consecutive 32-bit integers in that order. Field 11 of `WfShadowItem` stores the direct-light depth before continuation. Depth starts at zero and skips null interfaces.

### `%struct.PbrtSampler` (624 bytes, align 8)
```llvm
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
```
Call `@pbrt_sampler_init` then `@pbrt_sampler_set_resolution` with **full** film dimensions before `@pbrt_sampler_start_pixel`, including for a crop. Fields 0–3 are kind, spp, seed and packed log₂ sample count (bits 0–5), randomization (bits 6–7) and log₂ resolution (shift 8). Field 4 stores the sequence index, 5–8 the next dimension, pixel x/y and sample index. Field 9 holds PCG state. Halton stores the base-2/3 scales in 10–11. Sobol uses 10 for the cache tag and 12 for its eight FP32 samples. ZSobol uses 13–15 for its 64-dimension Morton prefix cache (`cachedPrefixKey`, `prefixValid` bitmask, and 64 permuted pixel prefixes). Halton and Sobol reserve dimensions 0/1 for `@pbrt_sampler_get_pixel_2d`; their regular dimensions restart at 2, without splitting 2D requests at the table end. Stratified stores grid width and disable-jitter in 10–11. Scene fields 45–47 carry randomization (`0` none, `1` permute digits, `2` FastOwen, `3` Owen), grid width (`0` factors the CLI spp override) and disable-jitter to `@pbrt_scene_init_sampler`. Independent and Stratified use a 12-byte pixel/seed key and a 2¹⁶-step PCG stride; `@pbrt_rng_uniform_f32` rounds all 32 bits before clamping below one.

`%struct.PbrtScene` fields 48–49 carry the option mask (bit 0 disables pixel jitter, bit 1 disables wavelength jitter, bit 2 disables texture filtering and bit 3 enables forced diffuse sampling) and the shared BDPT/MLT walk regularization flag. `%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }` holds the filter offset, weight, time and lens UV. `@pbrt_scene_camera_sample` consumes the pixel, time and lens dimensions even when forcing pixel centers. MLT skips the primary wavelength dimension when fixed, unlike the regular camera paths.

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
- `RGBToSpectrumTable` binary format (canonical shared tables in `../data/rgbspectrum/`, embedded via `lib/data/rgb2spec_tables.ll`; standalone `apps/rgb2spec_opt` writes the same format):
  - `i32 res` (= 64), `float scale[res]`, `float data[3][res][res][res][3]` (little-endian, 9,437,444 bytes per gamut).
- `Interval` matches `lml/math`'s `LmlInterval`. The rounded operators step outward even for exact arithmetic; constructing an interval with zero error preserves the input, including signed zero.
- `@pbrt_swl_sample_visible` stratifies four FP32 wavelengths at `u + i/4`, subtracting one only for values **greater than** one. The PDF is evaluated on the rounded wavelength. A lane outside [360, 830] nm has zero density (including a possible round-off at the upper endpoint); use safe division in sensor conversion.
- The first 104 bytes of `RGBColorSpace` match `lml-ext/color`'s `LmlColorSpace`. The renderer integrates the spectral white, passes it to `@lml_color_matrices`, and retains the two spectrum pointers. The generic space has **no** trailing pointers.
- `PiecewiseConstant1D` matches `lml-ext/sampling`'s `LmlPiecewiseConstant1D`. The renderer and `pspec` supply their own direction, point and noise tables. The renderer also owns the 32-byte-aligned SIMD Sobol cache and chooses the dimension mapping.
- The exponential sampling wrappers round the survival probability
  `1 - u` at renderer precision before passing the corresponding
  variate to LML. This matches the medium and coating samplers in v4.
- `@pbrt_mat4_invert` uses PBRT's compensated cofactor expansion for
  ordinary matrices and balances extreme affine axes before inversion.
  If neither calculation yields a valid inverse, the fallback solver
  equilibrates rows with reversible powers of two, using the largest
  translation component as a common lower bound for spatial rows.
  The destination may alias the input.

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
  %struct.Vec3f, %struct.Vec3f,               ; 15,16:shading dndu,dndv (zero if unavailable)
  %struct.Vec3f, %struct.Vec3f                ; 17,18:shading dpdu,dpdv (5,6 stay geometric)
}

%struct.PbrtTriMeshData = type {
  i32, i32, ; 0:n_verts, 1:n_tris
  ptr,      ; 2:P (n_verts * 3 float)
  ptr,      ; 3:N (n_verts * 3 float or null)
  ptr,      ; 4:UV (n_verts * 2 float or null)
  ptr       ; 5:indices (n_tris * 3 i32)
}
```

`PbrtMIPMap` matches `LmlMIPMap`. In FP32, `@pbrt_mipmap_init` calls
`@lml_mipmap_init_f32` for Lanczos enlargement and sequential reductions.
Call the renderer lookup functions with normalized UV derivatives. They
supply the largest absolute derivative along both axes for isotropic
level selection. For rectangular EWA, `@pbrt_rect_ewa` selects the axes
and level in normalized space and converts the ellipse to texels at
each selected level. Square chains use the LML EWA implementation.
The pyramid owns its levels independently of the source. Release it
with `@pbrt_mipmap_free`.

`@pbrt_pc1d_init` calls `@lml_pc1d_init_f32_sequential`. Each bin contributes `(abs(value) * span) / count` in FP32. Sampling and release still use the standard `LmlPiecewiseConstant1D` layout.

`@pbrt_blp_intersect_hot` takes a hot bilinear patch, the ray origin and direction, `tMax` and three writable arrays of two floats each (`t`, `u`, `v`). It returns 0–2 intersections in increasing distance order. The FP32 solver needs no caller-supplied projection frame. The second root remains available to alpha-tested traversal.

`PbrtTriMeshData` matches `LmlPlyMesh`, **not** the 80-byte `LmlPlyTriQuadMesh` used for mixed faces. The latter stores separate index buffers and optional face IDs in triangle-then-quad order. `@lml_ply_triquad_triangulate_inplace` duplicates each quad ID for both output triangles. `plytool` passes the owned mesh to `@lml_mesh_displace_triquad_from_image_inplace` and frees it with `@lml_ply_triquad_free`. The renderer keeps non-displaced quads bilinear.

Scene PLY readers pass flag 1 to both `lml_ply_triquad_read_file_with_flags` and the displacement fallback `pbrt_ply_read_with_flags`. Only triangles and quads contribute geometry and face IDs. An empty result fails the load. General mesh I/O and `plytool` keep the default polygon triangulation with flag 0.

`@pbrt_loopsubdiv_build` clamps levels to 0–5 and passes complete index triples to `@lml_mesh_loop_subdivide`. LML validates the input, assigns edge vertices in first-encounter order and emits four children per triangle. Their indices are `(a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)`. Every fourth index therefore recovers the parent mesh. Walk those levels in order and apply each v4 weight before adding the term. Retain the LML result for a non-manifold ring.

`@pbrt_loopsubdiv_normals(verts, nv, idx, ni, control_nv)` takes the original control vertex count. Positions and tangent normals both visit the ring in v4 order. Control vertices start at the last incident face, and edge vertices start at the center child of the first incident parent. Boundary walks start at the open edge. `@pbrt_loopsubdiv_limit_normals` treats all vertices as control vertices for standalone meshes. Normals use `Normalize(Cross(T, S))` with an area-weighted fallback for non-manifold or degenerate vertices.

The 64-byte renderer mesh uses field 11 for metadata. The low 31 bits
hold a one-based declaration order, so mixed primitive types can be merged
before building an accelerator. A zero word denotes a raw geometry fixture
whose hit exposes the local triangle index. The high bit indicates that
the index buffer continues with one signed face ID per triangle after
the vertex triples. Parsed meshes without a map expose texture face 0.
A light's triangle number always indexes the geometry, including when
several triangles share a texture face.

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

`@pbrt_camera_metadata(camera, view, projection)` stores the view at shutter
open and returns true when it also stores a projection. The EXR attributes
`worldToCamera` and `worldToNDC` are row-major `m44f` matrices, each 64 bytes
even in double builds. Orthographic and perspective cameras supply both
matrices. Spherical and realistic cameras supply only the view.

The image writer takes separate nullable pointers to these two attributes.
The optional output record for `@pbrt_image_read_transforms` starts with a
32-bit presence mask (bit 0 for the view, bit 1 for the projection), followed
by the two matrices. The caller zeroes this record before reading. It forms
the last 132 bytes of imgtool's 224-byte `ImgMeta`.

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

### Scene auxiliary storage

`PbrtScene.accel_aux` (field 42) points to one `PbrtSceneAux` allocated by
`lib/scene/scene.ll`. The parser, VolPath and Wavefront must declare the
same full type, even when they only read fields 3 and 4.

```llvm
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }
```

Fields 0–2 hold the instance array, count and capacity; 3–5 do the same
for object prototypes. Fields 6–7 hold the prototype hash table and its
capacity. Field 8 owns the scene's linked list of immutable `PbrtEmission`
tables (next, blackbody temperature in K or `-1` for named/piecewise-linear
spectra, CIE Y integral, visible peak, 471 FP32
samples at 360–830 nm). Free these after all lights; split mesh lights and
attribute scopes borrow the tables. Field 9 holds three scene-owned strings
for the function integrator, in order of function name, report filename and
preview filename. The last two may be null. Truncating the type breaks `lml decls`
and `lml doc` across modules.

The private allocation appends accelerator settings and a linked list of
patch sampling distributions. Each node holds the next pointer followed by
one `PiecewiseConstant2D`. The scene frees each distribution and node once,
after all patches and lights have been released.

`PbrtInstance` contains the borrowed prototype BVH, its static transform,
the handedness flag and an optional owned `AnimatedTransform` pointer.
`PbrtProto` fields 13–15 hold an array of animated children, its count
and capacity. The scene owns all prototype storage, including anonymous
leaves for moving shapes. Build those leaves before their enclosing
definitions. At traversal time, interpolate each level independently.

`@pbrt_bvh_intersect_at` and `@pbrt_bvh_intersect_p_at` take shutter time
as the final argument. Keep that time throughout the path, including
shadow and subsurface probes. Calls without the `_at` suffix use time zero.

### Phase 6 Core Tagged-Union IDs (`lib/core/`, `lib/scene/`)
- **Accelerator** (`PbrtScene.accel_kind`, field 41): `0=SAH BVH`, `1=KdTree`, `2=HLBVH`, `3=equal`, `4=middle` (when `PbrtBVH.field11 != null`, BVH intersectors delegate to KdTree).
- **Shape** (`PbrtShape.kind`): `0=Sphere`, `1=Disk`, `2=Cylinder`, `3=BilinearPatch` (`extra_ptr -> %struct.BilinearPatchData`, 144 bytes for FP32 or 272 for FP64, with fields `p00, p01, p10, p11, n00, n01, n10, n11, uv00, uv01, uv10, uv11, has_n, has_uv, distribution`; `LoopSubdiv` tessellates into `%struct.PbrtTriMesh`).
RGB source spaces are borrowed pointers to immutable built-ins (`null` = sRGB).
`PbrtGfxState` field 9 holds the active space. Fields 10–11 carry the pending
area source and its tag; field 4 carries its already photometrically normalized
scale; field 15 carries the optional borrowed `PbrtImage*` for textured area
lights. Attribute push/pop copies all fields. Film output is captured separately
at `Film` (`PbrtParseCtx` field 66). `PbrtLight` field 17 tags field 18:
0 = RGB, 1 = RGB with a baked polynomial in field 16, 2 = a borrowed
`PbrtEmission` table, which must not be rebaked as RGB. For RGB, field 18
and `PbrtTexture` field 9 are the source space at declaration, not at use.
`PbrtMaterial` field 18 and `PbrtMedium` field 25 each hold three pointers:
material coefficient slots 4/5/6, or absorption/scattering/emission respectively.
Only explicit RGB parameters inherit the active space. Built-in copper, spectra
already converted to sRGB, and decoded linear sRGB image data do not. A named
texture overrides the material literal's space when evaluating that input.

Material field 26 points to a nullable list of scene-owned spectral curves.
Each node stores a next pointer, an i32 channel, an i32 float count and
the interleaved wavelength/value pairs at byte 16. Channels 0 and 1 hold
conductor eta and k, or subsurface absorption and scattering. Channel 1
also holds hair absorption or reflectance, or subsurface mean free path,
depending on material mode. Channels 2 and 3 hold interface eta and
coating albedo. A negative count encodes a built-in ID as -1-id and needs
no trailing pairs. A zero count denotes a 24-byte reference node with a
pointer at byte 16 to the immutable curve owned by a constant texture.
Only the texture releases that curve. Each material releases its own nodes.
Bit 8 of field 12 signals a spectrally varying dielectric
eta. The full built-in ID or the original user table lives in channel 2.
User tables return zero immediately outside their original endpoints.
Zero eta falls back to one.

The material occupies 224 bytes in FP32 and 368 bytes in FP64. Medium
fields 26 and 27 borrow the optional absorption and scattering tables.
The medium stride is 352 bytes in FP32 and 608 bytes in FP64, including
the alignment of the 4×4 transforms. Copying either record preserves the
references. Only the scene frees their backing storage.

For coated diffuse and coated conductor, material fields 10/11 are literal
thickness and `g`. Fields 19–23 hold the global seed, `nsamples`, `maxdepth`,
thickness texture ID and `g` texture ID. Missing textures use -1. A zero
`maxdepth` is intentional; a manually built test material must set 10 to
request the default. Prepared BSDF fields 3, 11 and 12 cache the evaluated
thickness, originating material pointer and evaluated `g`, respectively.

For image maps, field 8 of `PbrtTexture` is null for UV mapping. Each
other declaration owns an `ImageMapping` with the render-to-texture matrix,
two planar axes and a kind (1 spherical, 2 cylindrical, 3 planar). Planar
offsets use fields 5/6. Only the MIPMap in field 7 may be shared between
image declarations. `ImageCoordinates` returns six scalars in image order
(s, 1−t, dsdx, dtdx, dsdy, dtdy).

An image with a non-unit scale or `invert` enabled has a Scale node
referencing the filtered image. In `PbrtProcTexData` field 3, bit 1 marks
this image operation and bit 0 requests inversion. Field 5 holds its
scale. Inversion clamps `1 − scaled` to zero from below per channel before
spectral conversion. The shared MIPMap holds neither option.

For ordinary float Scale nodes, bits 2 and 3 of field 3 identify v4
identity-scale aliases of constant zero and one, respectively. Only the
parser uses these bits to identify invisible emitters. Equal-valued
nonconstant masks keep their normal alpha test, as do negative values.
The primitive keeps its original mask even when the light is invisible.

Coated conductor fields 7/8 give the interface and conductor U roughness.
For textured or anisotropic roughness, bit 0 of field 25 is set. Field 24 holds
one record per layer in the same order (U texture ID, V texture ID, V literal).
A missing texture has ID -1. With bit 0 clear both axes use the scalar in
field 7 or 8. Bit 1 marks a texture on thickness or `g` for either coated
material. Bare conductors set bit 0 and use the first record only when a
roughness texture is present. Fields 7/8 hold their U/V literals and fields
2/3 hold spectral curve IDs.

- **Material** (`PbrtMaterial.kind`): `0..8` (Phases 4–5), `9=Mix` (`f1=mat_a, f2=mat_b, f3=amt_tex_id, f7=amount, f13=two consecutive i64 name hashes, f14 starts with i32 1 for named pairs`), `10=Subsurface` (`f4=sigma_a, f5=sigma_s, f7=ru, f8=rv, f9=eta, f11=g`), `11=Measured` (`f1=measured_bsdf_id`).
  For baked hair, field 16 lane 3 stores the `SigmaAFromReflectance` denominator (not its reciprocal). Re-bake materials when changing renderer versions.
  - Conductors (1) and coated conductors (5) store named eta/k curves in `f2`/`f3` as `-2-id`. A value of `-1` selects the corresponding curve from field 26 when present, with RGB as a fallback. A missing channel defaults independently to copper unless reflectance was supplied. Named and user curves bypass RGB baking and use the fractional wavelength; a coating's separate interface eta still applies. These tags are negative, never texture IDs.
- **Texture** (`PbrtTexture.kind`): `0=Constant`, `1=ImageMap`, `2=Bilerp`, `3=Checkerboard`, `4=Scale`, `5=Mix`, `6=Fbm`, `7=Wrinkled`, `8=Windy`, `9=Marble`, `10=Dots`, `11=DirectionMix` (`extra_ptr -> %struct.PbrtProcTexData`, 144B including the 64B texture-from-render matrix for 3D mappings), `12=Ptex` (`extra_ptr -> %struct.PbrtPtex`, 112B), `13=ConstantSpectrum` (`extra_ptr` owns one `PbrtSpectrumCurve` node).
  For Bilerp, integer slots 0 through 3 of the procedure record contain
  optional spectrum texture IDs in v00, v01, v10, v11 order. A value of
  -1 selects the corresponding RGB literal.
- **Medium** (`PbrtMedium.kind`): `0=Homogeneous`, `1=UniformGrid`, `2=RGBGrid`, `3=Cloud`, `4=NanoVDB` (`f14=density_grid_ptr, f15=temp_grid_ptr, f20=64x64x64 majorant`).
  Uniform grids own field 16 when it holds per-voxel normalized emission scales.
  Field 19 holds owned RGB emission voxels for RGBGrid and can point to
  scene-owned spectral samples for Homogeneous and UniformGrid media.
- **Light** (`PbrtLight.kind`): `0=Point`, `1=Spot`, `2=Distant`, `3=DiffuseArea`, `4=UniformInfinite`, `5=ImageInfinite`, `6=Projection` (`f4=pos, f6=tan_half_fov, f7=aspect, f11=img`), `7=Goniometric` (`f2=I, f4=pos, f11=opt_img`), `8=PortalImageInfinite` (`f11=img, f12=portal, f13=4*Vec3f portal_verts`).
  - `pbrt_light_sampler_sample_remapped` returns `{ i32 lightID, float uConditional }` and writes the selected PMF. Uniform remaps inside the selected interval. Power remaps inside the selected bin’s own or alias subinterval; a light may have more than one such subinterval. The light BVH passes on the residual after its infinite/tree split and final branch. Each triangle is a distinct emitter, so its position uses only the independent 2D sample, not that residual or a fourth NEE dimension. A miss returns `{-1, 0}` and zero PMF. Field 13 of `WfPathState` tracks the normal used by the light selector, field 17 the shading normal used by the directional PDF.
  - `PbrtLightSampler` kind 3 is Exhaustive. Field 5 counts the bounded lights, field 8 holds their owned `LBPrim[]` (including black entries, in scene order) instead of BVH trails. Fields 6, 7 and 10 classify infinite lights as in the BVH. Both selection and lookup use the geometric normal instead of the shading normal. No extra path sampler dimension is consumed.
  - Light BVH split costs use full bounds; compare bucket boundaries 1 through 10 and union each side in ascending order. Only traversal uses `CompactLightBounds`: encode and decode both box endpoints on the 16-bit grid of all positive-power bounded sources, the axis as an octahedral vector, and each cone cosine on its 15-bit grid. Cache the decoded values in `LightSiblingPair` for both selection and reverse PMF. `rad2` is squared distance from the decoded center to the upper corner, while `radius` is half the diagonal length used to clamp distance squared. Exhaustive bypasses compact encoding.
  - BVH and Exhaustive use `LightBounds::phi`, **not** `Phi(lambda)`. For fixed sources this depends on the visible peak of `LightBase::LookupSpectrum`: take the maximum of the complete emitted spectrum at integer wavelengths 360–830 nm. A `PbrtEmission` table (blackbody, named, or piecewise-linear) already contains that maximum. For RGB, evaluate the polynomial times the source color space's illuminant at the same wavelength. Projection and goniometric image sums use FP32 in scan order.
  - `pbrt_light_phi(light, lambda)` returns the FP32 spectrum used for Power selection. Evaluate at `SampleVisible(.5)`, divide by wavelength PDF and average in channel order; light field 15 is not the PMF. Integrate image texels in scan order (rectified map divided by `duv_dw` for portals). A black light has zero weight unless the entire set is black, in which case selection is uniform.
  - `PbrtLightSampler` field 3 is `PowerAlias = { ptr, ptr, ptr, double }` (32 bytes on 64-bit targets), replacing the old 32-byte `PiecewiseConstant1D`. The pointers span one owned block: `n` FP32 probabilities, `n` FP32 thresholds and `n` i32 aliases. Only the first pointer is freed. The final field is the FP64 sum of the input weights. Other sampler kinds leave the descriptor zeroed. A non-finite sum or allocation failure selects the uniform fallback.
  - `pbrt_alias_build(weights, aliases, n, sum, pmf)` replaces finite nonnegative weights by thresholds using the v4 LIFO balance order. Supply `n > 0` and a finite positive FP64 sum. Like v4, normalization divides by that sum converted to Float, even if the conversion overflows. `pbrt_alias_sample(q, aliases, n, u, rem)` requires a built table and `0 <= u < 1`. MLT passes null for the optional PMF array and remapped variate; Power stores the PMF once for both sampling and lookup.
  - `DiffuseArea`: `f8` is a nonnegative mesh index or the bitwise complement of a shape index. After finalization `f11` optionally borrows a `PbrtImage*` owned by `PbrtScene::images` (for textured `AreaLightSource "diffuse" "string filename"`), `f12` borrows the scene texture array and `f13` borrows the shape (null for meshes). None is owned by the light. After displacement the parser expands triangle lights in shape/face order, followed by non-area lights. `PbrtTriMesh` field 7 holds the first light ID (−1 for nonemitters); a hit adds the local triangle index to a nonnegative base. For a triangle, light field 7 stores that index as an i32 in the shared parameter slot. `f6` holds the individual face area, object-space quadric area, or a patch power estimate. Use `pbrt_area_measure` at the actual sample/hit for the reciprocal area PDF, including the local Jacobian.
  - `pbrt_path_sample_li` and `pbrt_path_area_pdf` form a pair for Path, VolPath and Wavefront. For a mesh, pass the previous shading normal (zero at a medium event), the render-space reference point and, for the PDF, the known hit face and direction. Both return conditional densities: the integrator applies the selected light PMF exactly once. An unrelated mesh face has zero density. `pbrt_tri_spherical` uses a spherical triangle for solid angles in [0.0003, 6.22] sr, with a bilinear cosine warp at surfaces only. A zero conditional density selects the uniform-area fallback in both paths. `pbrt_tri_point_uv` returns **face area**, whereas `pbrt_tri_sample_area_uv` returns its reciprocal. `pbrt_bdpt_sample_li` uses the same incident triangle proposal, full infinite-light distribution and a required output pointer to the sampled endpoint normal (zero for non-area lights). `pbrt_bdpt_sample_li_uv` also stores the sampled area coordinates in field 13 of the cleared BDPT vertex. The s=1 connection uses these coordinates for the reverse emission density. Emission still samples area. `pbrt_area_sample_position` passes a non-null error slot to `pbrt_tri_point_uv` for mesh emission and optionally writes the sampled UV to `out_uv`. The returned point and error are the midpoint and half-width of the outward-rounded position interval, using `gamma(6)` on the absolute weighted vertices. Incident samples pass null and do not request an interval. The BDPT light subpath consumes 1D + 2D + 2D at emission; a direct connection consumes 1D + 2D. LightPath draws wavelength, light, shutter time, then two 2D samples. Like BDPT, the light selector already identifies the face.
  - For `Shape "bilinearmesh"`, field 14 of `BilinearPatchData` borrows one distribution shared by all patches from that declaration. It is null for explicit UVs or an empty `emissionfilename`. Otherwise each weight is the absolute value of the mean over all channels of the vertically flipped image. The `AreaLightSource` parameter `filename` controls radiance independently. Sample and evaluate in patch parameter space, dividing by the local surface Jacobian. Use this area proposal for emission and for incident light, even on rectangles.
  - `ImageInfinite`: each packed texel is `<4 x float>` (linear RGB and **unnormalized weight**). The full and compensated maps use FP32 row-conditional and marginal CDFs; optional 16-bit guides only narrow the search. `PiecewiseConstant2D` owns the FP32 row integrals in field 12; `pbrt_pc2d_free` releases them along with the CDFs and the packed or plain weights.
  - `pbrt_pc2d_sample` returns the rounded UV unchanged. As in v4, the sample PDF multiplies the conditional and marginal densities of the selected cells. `pbrt_pc2d_pdf` locates the cell at the supplied UV and divides its weight by the total integral. These can differ by rounding or at a cell boundary. `pbrt_image_infinite_le_uv` reads the rounded UV with octahedral wrapping for both incident and emitted radiance. Do not substitute the CDF offset or reconstruct UV from a sampled direction.
  - `PortalImageInfinite`: after preprocessing `f12` owns one block for `%struct.Portal`, the rectified RGB+density texels and a zero-padded FP64 summed-area table. Direct-light samples use the window visible from the reference point; emission uses the full domain. The header stores the resolution, frame and pointers into the block.
  - `@pbrt_light_infinite_origin_pdf(light, origin, wi)` returns the directional density from `PDF_Le` for BDPT and MLT. The emitted ray travels into the scene along `-wi`. All infinite lights use their full emission distribution and ignore `origin`. Portal ray radiance and the PDF paired with `SampleLi` still reject directions outside the visible window. The escaped endpoint for `Vertex::Le` is `ray(1)`.
- **Pixel filter** (`PbrtFilter`): kind, x/y radius and two parameters. Gaussian evaluation includes the normalized density and its edge subtraction. Gaussian, Mitchell and windowed sinc use a signed 2D midpoint table sampled by a marginal y CDF followed by the conditional x CDF. Compute the absolute-mass CDFs sequentially in FP32 and keep the signed `f / (pdf_x * pdf_y)` per cell. The existing 16 process-lifetime cache slots publish immutable tables (`int(32 * radius)` per axis, clamped to 1–4096; if the product exceeds 1,048,576 cells each axis is capped at 256); a cache miss with all slots occupied still uses the uniform fallback. Film coordinates use `(integer pixel + offset) + 0.5`.
- **Camera** (`PbrtCamera.kind`): `0=Perspective`, `1=Orthographic`, `2=Spherical` (`fov >= 0` -> `equalarea`, `fov < 0` -> `equirectangular`), `>=3=Realistic` (`lens_id = kind - 3`; `@pbrt_realistic_lens_rear_z(lens_id)` exposes thick-lens autofocused rear distance).
  - Field 0 uses the header `{ i32 kind, i32 reserved, ptr motion }` in the 16 bytes before field 1. Field 1 stores the initial `renderFromCamera` transform. Field 15 stores the world position of the render origin. Standalone `pbrt_camera_init` clears both the motion pointer and this origin. The parser transfers ownership of the selected camera motion to the scene. Film resizing preserves that pointer and scene cleanup frees it.
  - `@pbrt_parse_scene_in_space(path, scene, mode)` takes the initial space as `0=CameraWorld`, `1=World`, or `2=Camera`. `@pbrt_parse_scene_file` uses CameraWorld. A Camera declaration captures both transform endpoints, their times, the outside medium and the active render space. Coordinate systems also retain both endpoints. Apply `renderFromWorld` at each declaration including media and textures. Apply `worldFromRender` on the right of instance transforms.
  - The optional `%struct.CameraMotion` holds an immutable `%struct.AnimatedTransform` and the fixed `worldFromRender` frame. `@pbrt_camera_transform_at(cam, time, scratch)` returns a borrowed inline transform or a transform interpolated into the caller's scratch storage. Time is in scene seconds. The three BDPT camera queries with a `_time` suffix take it as argument 3. The wrappers use time zero.
  - The last argument to `@pbrt_si_texture_diffs_approx`, `@pbrt_si_position_diffs` and `@pbrt_visible_capture` is the primary ray time. Wavefront stores that time in field 19 of `%struct.WfPathState`. Camera-space GBuffer samples use the instantaneous transform. World-space GBuffer samples use the fixed frame.
  - `@pbrt_bdpt_camera_we`, `@pbrt_bdpt_camera_pdf_we` and `@pbrt_bdpt_camera_sample_wi` take borrowed camera and film pointers as the first two arguments. Perspective importance and its PDF both use inclusive, per-axis sample bounds `[cropMin - radius + 0.5, cropMax + radius - 0.5]`, not the full-resolution pixel rectangle.
- **Film** (`PbrtFilm`): field 8 bits 0–2 encode kind (`0=RGB`, `1=GBuffer`, `2=Spectral`); bit 3 opts out of HALF EXR output (`savefp16=false`), bits 4–8 hold the sensor ID, bit 9 requests world-space GBuffer data, bit 10 marks an invalid coordinate system and bit 11 marks pixels already accumulated in the output RGB space (SPPM). A zero-initialized film defaults to HALF EXR output.
  - Fields 9/10 own full-resolution RGBW (4 doubles per pixel) and optional splats (3 atomic doubles per pixel). Weighted contributions are formed in `float` first. Field 11 is the filter. Field 12 is `%struct.FilmOptions = { float, ptr, i32, float, float }`: white-balance temperature in K, borrowed output RGB color space, bucket count, minimum and maximum wavelength in nm. Preserve this field and the flags across crop changes.
  - Field 13 owns the optional plane allocated at scene finalization and freed with the film. Spectral: `[nbuckets x { double sum, double weight, double splat }]` per pixel, the last member updated atomically. GBuffer: `%struct.GPixel` has a double visible weight, 3 double albedo sums, 13 floats (position, depth derivatives, two normals and UV), an `i64` count and two RGB float triples for Welford mean and sum of squared deviations. RGB has no auxiliary plane.
  - `%struct.Visible = { i32, [13 x float], <4 x float> }` holds a valid flag, visible geometry and four-wavelength albedo until path completion (field 16 of `%struct.WfPathState` in wavefront mode). Only valid surface samples update geometry and variance. Camera RGB weights include the background.
- **Realistic Camera** (`lib/core/realistic_cam.ll`). The loader `@pbrt_realistic_lens_load_mask(path, diameter, focus, diagonal, aperture)` returns an owned slot or `-1` for a missing, malformed, incomplete or oversized lens stack. Release a valid slot with `@pbrt_realistic_lens_release` or destroy the owning scene. The internal front cap, FP32 aperture image, and 64 pupil intervals are shared by forward and reverse tracing. `@pbrt_realistic_camera_eval` returns `%struct.CameraEvaluation = type { float, float, float, %struct.Vec2f }` (importance, position PDF, direction PDF, raster). `@pbrt_realistic_camera_sample_wi` writes the shared BDPT sample record. `@pbrt_camera_generate_ray_pdf` takes the same arguments as the weighted API plus an output pointer to the cached realistic direction PDF (zero for other models).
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
| `7` | `bdpt` | `@pbrt_render_bdpt` | Field 34 bit 0 selects strategy images and bit 1 selects weight images. Either caps depth at five. |
| `8` | `mlt` | `@pbrt_render_mlt` | `extra_int = bootstrapsamples`; `extra_float = sigma` (default `0.01`); scene fields 43–44 are `chains` (`i32`, default `1000`) and `largestepprobability` (`float`, default `0.3`); `mutationsperpixel` (default `100`) applied to `scene.spp` at `WorldBegin` (independent of `Sampler`, overridden by `--spp`) |
| `9` | `sppm` | `@pbrt_render_sppm` | `extra_int = photonsperiteration` (default: cropped pixel count); scene field 43 is the digit-permutation seed; `extra_float = radius` (parser default `1.0`; `<=0` = auto for programmatic callers) |
| `10` | `function` | `@pbrt_render_function` | Field 34 is `skipbad` (default 1). Field 43 selects step (0), diagonal (1), disk (2), checkerboard (3), rotatedcheckerboard (4) or gaussian (5). The sampler must differ from plain Sobol. |

Path and SPPM share `@pbrt_mis_direct(weight, L, fCos, pdf)` and
`@pbrt_mis_emission(beta, weight, Le)`. Both return a four-lane spectrum.
The scalar weight multiplies the first spectrum before the second.
The direct-light function divides the product by the scalar light PDF.
Delta lights use weight one.

`PbrtParseCtx` field 77 owns the selected integrator location until final validation. Fields 78–81 retain the final camera’s resolved lens path, aperture path or shape, stop diameter and focus distance until the film diagonal is known. Field 82 owns the pending camera motion, fields 83–84 record explicit seeds, and fields 85–86 retain the camera transform failure flag and the owned `Camera` location until the shutter, transform and lens checks finish. A new `Camera` replaces the previous state. Only the last integrator directive supplies the scene budget. SPPM requires a finite positive radius. MLT requires nonnegative depth and positive bootstrap, chain and mutation counts.

MLT samples the filter-expanded `Film::SampleBounds`. The [mutation budget](../lib/integrators/mlt.ll) is `ceil(area × mutationsperpixel)`. The resulting count divided by the area determines the normalization density. Chain RNGs select the bootstrap sample by alias index and drive acceptance. Primary streams use the selected index and scene seed, not a fresh chain seed.

Both walks keep the triangle ID and UV footprint at each surface vertex. The camera walk projects its auxiliary rays through null and specular intersections. After a non-specular event and on the light walk, use the minimum camera differentials with the sampler's pixel scale. Connections and MIS must evaluate the same filtered BSDF used when the vertex was generated.

`pbrt_bdpt_paths(local, maxDepth)` borrows a 16-byte-aligned local array of 128 `BDPTVertex` entries. Its `{ptr, ptr, ptr}` result holds disjoint camera and light paths of `maxDepth + 2` entries each and the heap allocation to release with `lml_free` (null for local paths). Both BDPT and MLT size storage once per worker invocation. An unrepresentable vertex count, primary sample index or bootstrap table is an error, not a request to reduce depth or trial count.

### Phase 7 Shared Structs (`bdpt.ll`, `mlt.ll`, `sppm.ll`)
```llvm
; Camera Wi sample (BDPT / LightPath): 0:Wi, 1:wi, 2:pdf, 3:p_raster, 4:p_lens, 5:n_lens, 6:pdf_dir
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }

; Mesh emission carries the position error for BDPT/MLT, LightPath and SPPM.
; Analytic emitters keep the legacy bound. Non-area lights set it to zero.
; Light Le emission sample: 0:L, 1:p, 2:d, 3:n, 4:pdf_pos, 5:pdf_dir, 6:has_normal, 7:valid, 8:p_err, 9:uv
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }

; BDPT subpath vertex: 0:type (0=Camera, 1=Light, 2=Surface, 3=Medium), 1:delta,
; 2:shutter time, 3:parallel orthographic screen area (zero for all other vertices),
; 4:beta, 5:pdf_fwd, 6:pdf_rev, 7:p, 8:p_err, 9:wo, 10:ng, 11:ns, 12:dpdu, 13:uv,
; 14:mat_id, 15:light_id (-2=escaped inf, -1=none, >=0=light idx),
; 16:is_on_surface, 17:is_inf_light, 18:regularize BSDF after a non-specular event,
; 19:triangle id, 20:UV and position differentials, or sampled rho in field 0
; when forcing a diffuse BSDF.
; 21,22:inside/outside medium ids (-1 for vacuum). Equal for non-transitions.
; 23:Henyey-Greenstein phase parameter for medium vertices.
; The footprint stores (dudx, dvdx, dudy, dvdy), dpdx, dpdy and the
; geometric normal for DirectionMix. A zero normal means that the
; caller supplies an explicit normal without a surface interaction.
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
; BDPT and MLT recover the normal from field 10 of the vertex.
%struct.VertexDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTVertex = type {
  i32, i32, float, float, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f, i32, i32, i32, i32, i32, i32, %struct.VertexDiffs,
  i32, i32, float
}

; Kelemen Primary Sample Space MLT
%struct.MLTPrimarySample = type { float, i64, float, i64 }
%struct.MLTSampler = type { %struct.PbrtRNG, float, float, i32, ptr, i32, i32, i64, i32, i64, i32, i32 }

; SPPM visible-point pixel & spatial hash grid node
; Textured visible points have a separate array of TextureDiffs entries.
%struct.SPPMPixel = type {
  float, %struct.Vec3f, %struct.Vec3f, float,
  i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32, <4 x float>,
  i32, i32, <4 x float> ; triangle index, hero-only flag, forced diffuse reflectance
}
%struct.SPPMGridNode = type { ptr, i32, i32, i32, i32 }
%struct.SPPMPhotonAcc = type { [3 x float], i64 }
%struct.SPPMDeposit = type { i32, %struct.Vec3f }
%struct.SPPMBlock = type { i32, [4096 x %struct.SPPMDeposit] }
%struct.SPPMBatch = type { ptr, ptr, i64 }
```

The parser snapshots the initial scene seed (`--seed`, default 0) in
`PbrtParseCtx` field 67. A `Sampler` seed overrides only the camera stream
(scene field 32); the SPPM `Integrator` seed overrides only the photon
permutations (field 43), in either directive order. Each iteration shares
base-3 wavelength and base-5 time samples. The reconstruction filter sets
the camera sample position but does not multiply visible-point throughput.

SPPM uses `Hash(Point3i) % NextPrime(nPixels)` with the cropped pixel count.
Each entry stores the pixel index and its three cell coordinates. A photon
visits only entries in its own cell, even when several cells hash to the
same bucket. Coordinates clamp to the final cell on the upper face. The
per-pixel hit count stays integral until the progressive radius update.

SPPM workers stage up to 4,096 hits per block of 64 photons, including hits
with zero flux. The merge applies **individual** FP32 additions in photon
order. The reusable log holds at most 128 blocks (8,389,120 bytes). A full
block that would overflow is retraced directly without publishing its partial
log. The same direct path works without log storage or with a single worker.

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
