// c/src/codec/codec.h — Shared Zero-libc codec contracts (deflate/gzip, images, Ptex, PLY, NanoVDB).
#pragma once

#include "sys/types.h"

// ============================================================================
// 1. Deflate / Zlib / Gzip (RFC 1951 / 1950 / 1952)
// ============================================================================

u32  c_crc32(u32 crc, const u8 *data, usize len);
u32  c_adler32(u32 adler, const u8 *data, usize len);

// Returns heap-allocated buffer (sys_free by caller) or nullptr on error.
[[nodiscard]] u8 *c_inflate_raw(const u8 *src, usize src_len, usize *out_len, usize max_out);
[[nodiscard]] u8 *c_zlib_decompress(const u8 *src, usize src_len, usize *out_len);
[[nodiscard]] u8 *c_gzip_decompress(const u8 *src, usize src_len, usize *out_len);

// Into caller-provided output buffer (fast path for EXR/PNG/Ptex tiles/scanlines).
// Returns decompressed byte count, or -1 on error.
isize c_inflate_raw_into(const u8 *src, usize src_len, u8 *dst, usize dst_cap);
isize c_zlib_decompress_into(const u8 *src, usize src_len, u8 *dst, usize dst_cap);

// Compression (zlib / raw deflate / gzip). Returns heap buffer (sys_free by caller).
[[nodiscard]] u8 *c_deflate_raw(const u8 *src, usize src_len, usize *out_len, i32 level);
[[nodiscard]] u8 *c_zlib_compress(const u8 *src, usize src_len, usize *out_len, i32 level);
[[nodiscard]] u8 *c_gzip_compress(const u8 *src, usize src_len, usize *out_len, i32 level);

// ============================================================================
// 2. Unified Image Container (PNG, EXR, PFM, QOI, TGA, HDR)
// ============================================================================

typedef enum : u8 {
    CIMG_FMT_U8    = 0, // 8-bit unsigned (sRGB for color, linear for alpha/encoding=linear)
    CIMG_FMT_HALF  = 1, // IEEE-754 binary16
    CIMG_FMT_FLOAT = 2, // IEEE-754 binary32
} CImgPixelFmt;

typedef enum : u8 {
    CIMG_ENC_AUTO   = 0, // sRGB for U8 PNG/TGA/QOI, linear for EXR/PFM/HDR
    CIMG_ENC_SRGB   = 1,
    CIMG_ENC_LINEAR = 2,
    CIMG_ENC_GAMMA  = 3,
} CImgEncoding;

typedef enum : u8 {
    CIMG_CS_SRGB       = 0,
    CIMG_CS_DCI_P3     = 1,
    CIMG_CS_REC2020    = 2,
    CIMG_CS_ACES2065_1 = 3,
} CImgColorSpace;

// OpenEXR m44f attributes are row-major binary32 values in both builds.
typedef struct {
    bool has_view, has_projection;
    f32 world_to_camera[16];
    f32 world_to_ndc[16];
} CImgCameraMetadata;

typedef struct {
    i32            width;
    i32            height;
    i32            n_channels;   // 1 (Y/A), 3 (RGB), 4 (RGBA), or N for generic EXR
    CImgPixelFmt   fmt;
    CImgColorSpace colorspace;
    bool           has_alpha;
    bool           source_nonopaque_alpha; // retained before rounding PNG16 to half
    bool           alpha_linear; // true: channel 3 is linear (e.g. PNG RGBA alpha, matches v4)
    bool           texture_only_alpha; // v4 ReadTexture keeps this channel, Image::Read drops it
    CImgEncoding   u8_encoding;  // encoding of pixels_u8 color channels when pixels_f32 == nullptr
    f32            u8_gamma;     // gamma exponent when u8_encoding == CIMG_ENC_GAMMA
    f32           *pixels_f32;   // interleaved [y * width * n_channels + x * n_channels + c]
    u8            *pixels_u8;    // optional compact u8 storage when loaded with keep_u8
    // Optional metadata (EXR dataWindow / displayWindow)
    i32            data_x0, data_y0, data_x1, data_y1;
    i32            full_w, full_h;
    f32            render_time_sec;
    i32            spp;
    CImgCameraMetadata camera_metadata;
} CImage;

void c_image_free(CImage *img);

// Auto-dispatch by extension / magic bytes (PNG, EXR, PFM, QOI, TGA, HDR)
bool c_image_read(const char *path, CImgEncoding enc, f32 gamma, CImage *out);
// The MIPMap reader retains PNG source texels as U8 or linear Half values.
bool c_image_read_compact(const char *path, CImgEncoding enc, Float gamma, CImage *out);
bool c_image_write(const char *path, const CImage *img);

// Detailed variants return nullptr on success or a static error description.
const char *c_image_write_error(const char *path, const CImage *img);
const char *c_png_write_error(const char *path, const CImage *img);
const char *c_exr_write_error(const char *path, const CImage *img, bool write_half, const f32 xy[8]);

// Format-specific readers & writers
bool c_png_read_mem(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out);
bool c_png_read_mem_u8(const u8 *data, usize len, CImgEncoding enc, Float gamma, CImage *out);
bool c_png_write(const char *path, const CImage *img);
bool c_pfm_read_mem(const u8 *data, usize len, CImage *out);
bool c_pfm_write(const char *path, const CImage *img);
bool c_qoi_read_mem(const u8 *data, usize len, CImgEncoding enc, CImage *out);
bool c_qoi_read_mem_gamma(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out);
bool c_qoi_write(const char *path, const CImage *img);
bool c_tga_read_mem(const u8 *data, usize len, CImgEncoding enc, CImage *out);
bool c_tga_read_mem_gamma(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out);
bool c_hdr_read_mem(const u8 *data, usize len, CImage *out);
bool c_exr_read_mem(const u8 *data, usize len, CImage *out);
bool c_exr_write(const char *path, const CImage *img, bool write_half);
// Optional R,G,B,white xy pairs from the actual output color space.
bool c_exr_write_chromaticities(const char *path, const CImage *img, bool write_half,
                                const f32 xy[8]);

// ============================================================================
// 3. Ptex Texture Reader & Filter (kroken)
// ============================================================================

typedef struct CPtexTexture CPtexTexture;

CPtexTexture *c_ptex_open(const char *path);
void          c_ptex_close(CPtexTexture *ptx);
i32           c_ptex_num_faces(const CPtexTexture *ptx);
i32           c_ptex_num_channels(const CPtexTexture *ptx);
// Evaluates Ptex face at (u, v) with filter footprint (du, dv) into out_rgba[4].
void          c_ptex_eval(const CPtexTexture *ptx, i32 face_id, f32 u, f32 v,
                          f32 dudx, f32 dvdx, f32 dudy, f32 dvdy, f32 out_rgba[4]);

// ============================================================================
// 4. PLY TriQuadMesh (ASCII + fast Binary-LE/BE + gzip + #556 tri/quad face_indices)
// ============================================================================

typedef struct {
    Float *p;              // 3 * n_verts (x, y, z)
    Float *n;              // 3 * n_verts or nullptr
    Float *uv;             // 2 * n_verts or nullptr
    i32   n_verts;
    i32  *tri_indices;     // 3 * n_tris
    i32   n_tris;
    i32  *quad_indices;    // 4 * n_quads (BLP order: 0,1,3,2 matching pbrt-v4)
    i32   n_quads;
    i32  *tri_face_indices;  // n_tris or nullptr (#556)
    i32  *quad_face_indices; // n_quads or nullptr (#556)
} CTriQuadMesh;

void c_triquad_free(CTriQuadMesh *m);
bool c_ply_read(const char *path, CTriQuadMesh *out);
bool c_ply_write(const char *path, const CTriQuadMesh *m);
void c_triquad_convert_to_only_triangles(CTriQuadMesh *m);
void c_triquad_compute_normals(CTriQuadMesh *m);

typedef Float (*CDisplaceDistFn)(const Float p0[3], const Float p1[3], void *ctx);
typedef void  (*CDisplaceEvalFn)(Float *p, const Float *n, const Float *uv, i32 n_verts, void *ctx);
bool c_triquad_displace(const CTriQuadMesh *in, CDisplaceDistFn dist_fn, Float max_dist,
                        CDisplaceEvalFn disp_fn, void *ctx, CTriQuadMesh *out);

// ============================================================================
// 5. NanoVDB Grid Reader & MajorantGrid (bunny-cloud, disney-cloud, explosion)
// ============================================================================

typedef struct CNanoVdbGrid CNanoVdbGrid;

// Stack/thread-local 3-level ReadAccessor cache (reuse across ray-marching steps)
typedef struct CNanoVdbAccessor {
    const CNanoVdbGrid *grid;
    const f32          *leaf_vals; // direct pointer to cached Float leaf's 512 voxels (nullptr if non-float/uncached)
    i32   leaf_kx, leaf_ky, leaf_kz;
    i32   lower_kx, lower_ky, lower_kz;
    i32   upper_kx, upper_ky, upper_kz;
    usize leaf_off;
    usize lower_off;
    usize upper_off;
    bool  is_float_grid;
} CNanoVdbAccessor;

CNanoVdbGrid *c_nanovdb_load(const char *path, const char *grid_name);
void          c_nanovdb_free(CNanoVdbGrid *g);
void          c_nanovdb_world_bounds(const CNanoVdbGrid *g, f32 bmin[3], f32 bmax[3]);
void          c_nanovdb_index_bounds(const CNanoVdbGrid *g, i32 imin[3], i32 imax[3]);
void          c_nanovdb_world_to_index(const CNanoVdbGrid *g, const Float pw[3], Float pi[3]);
void          c_nanovdb_world_to_index_dir(const CNanoVdbGrid *g, const Float dw[3], Float di[3]);
void          c_nanovdb_accessor_init(CNanoVdbAccessor *acc, const CNanoVdbGrid *g);
Float         c_nanovdb_sample_world(const CNanoVdbGrid *g, const Float pw[3]);
Float         c_nanovdb_sample_world_acc(CNanoVdbAccessor *acc, const Float pw[3]);
Float         c_nanovdb_sample_index(const CNanoVdbGrid *g, Float ix, Float iy, Float iz);
Float         c_nanovdb_sample_index_acc(CNanoVdbAccessor *acc, Float ix, Float iy, Float iz);
PBRT_COLD PBRT_NOINLINE PBRT_PRESERVE_ALL Float
              c_nanovdb_sample_index_acc_miss(CNanoVdbAccessor *acc, Float ix, Float iy, Float iz);

// The floor and its positive neighbor must be representable before converting to i32.
PBRT_INLINE bool c_nanovdb_valid_stencil(Float x, Float y, Float z) {
    constexpr Float lo = (Float)INT32_MIN, hi = (Float)INT32_MAX;
    return x >= lo && x < hi && y >= lo && y < hi && z >= lo && z < hi;
}

// SampleFromVoxels rounds each product before the addition, in Z, Y, X order.
// Promote the stored float voxels before subtraction, including in the cached path.
PBRT_INLINE Float c_nanovdb_trilerp(Float4 z0, Float4 z1, Float ux, Float uy, Float uz) {
    Float4 v = z0 + (Float4)uz * (z1 - z0);
    Float c0 = v[0] + uy * (v[1] - v[0]);
    Float c1 = v[2] + uy * (v[3] - v[2]);
    return c0 + ux * (c1 - c0);
}

PBRT_INLINE Float c_nanovdb_sample_index_acc_fast(CNanoVdbAccessor *acc, Float ix, Float iy, Float iz) {
    if (PBRT_UNLIKELY(!c_nanovdb_valid_stencil(ix, iy, iz)))
        return c_nanovdb_sample_index_acc_miss(acc, ix, iy, iz);
    Float fx = __builtin_elementwise_floor(ix);
    Float fy = __builtin_elementwise_floor(iy);
    Float fz = __builtin_elementwise_floor(iz);
    i32 ci = (i32)fx, cj = (i32)fy, ck = (i32)fz;
    u32 lx = (u32)ci & 7u, ly = (u32)cj & 7u, lz = (u32)ck & 7u;
    i32 lkx = ci & ~7, lky = cj & ~7, lkz = ck & ~7;
    if (PBRT_LIKELY(acc->leaf_vals != nullptr &&
                    ((((lx + 1u) | (ly + 1u) | (lz + 1u)) & 8u) == 0u) &&
                    (((lkx ^ acc->leaf_kx) | (lky ^ acc->leaf_ky) | (lkz ^ acc->leaf_kz)) == 0))) {
        const f32 *vp = acc->leaf_vals + (((usize)lx << 6) | ((usize)ly << 3) | (usize)lz);
        Float4 vz0 = { vp[0], vp[8], vp[64], vp[72] };
        Float4 vz1 = { vp[1], vp[9], vp[65], vp[73] };
        return c_nanovdb_trilerp(vz0, vz1, ix - fx, iy - fy, iz - fz);
    }
    return c_nanovdb_sample_index_acc_miss(acc, ix, iy, iz);
}
f32           c_nanovdb_get_voxel(const CNanoVdbGrid *g, i32 ix, i32 iy, i32 iz);
f32           c_nanovdb_max_value(const CNanoVdbGrid *g);

// Build a res[3] MajorantGrid (max density per macro-cell over world bounds)
// Build directly on the traversal domain (which may include temperature).
void          c_nanovdb_render_bounds(const CNanoVdbGrid *g, Float lo[3], Float hi[3]);
void          c_nanovdb_build_majorant_in_bounds(const CNanoVdbGrid *g, i32 rx, i32 ry, i32 rz,
                                                 const Float lo[3], const Float hi[3], f32 *out_max);
void          c_nanovdb_build_majorant(const CNanoVdbGrid *g, i32 rx, i32 ry, i32 rz, f32 *out_max);
