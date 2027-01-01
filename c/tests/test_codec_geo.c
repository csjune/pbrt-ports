// c/tests/test_codec_geo.c — Zero-CRT C23 unit & integration tests for PLY & NanoVDB codecs.

#include "codec/codec.h"
#ifndef STUB_GZIP
#include "gzip_fixture.h"
#endif
#include "nanovdb_fixture.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"
#include "sys/thread.h"
#include "sys/types.h"

#ifdef STUB_GZIP
u8 *c_gzip_decompress(const u8 *src, usize src_len, usize *out_len) {
    (void)src; (void)src_len;
    if (out_len) *out_len = 0;
    return nullptr;
}
isize c_zlib_decompress_into(const u8 *src, usize src_len, u8 *dst, usize dst_cap) {
    (void)src; (void)src_len; (void)dst; (void)dst_cap;
    return -1;
}
#endif

// ============================================================================
// Helper: Byte Buffer Builder for Synthetic Binary PLY & NanoVDB Files
// ============================================================================

typedef struct {
    u8   *data;
    usize len;
    usize cap;
} ByteBuf;

static void bbuf_reserve(ByteBuf *b, usize extra) {
    if (b->len + extra <= b->cap) return;
    usize nc = b->cap ? b->cap * 2 : 1024;
    while (nc < b->len + extra) nc *= 2;
    b->data = (u8 *)sys_realloc(b->data, nc);
    b->cap  = nc;
}

static void bbuf_append(ByteBuf *b, const void *src, usize n) {
    bbuf_reserve(b, n);
    memcpy(b->data + b->len, src, n);
    b->len += n;
}

static void bbuf_str(ByteBuf *b, const char *s) { bbuf_append(b, s, strlen(s)); }
static void bbuf_u8(ByteBuf *b, u8 v)           { bbuf_append(b, &v, 1); }
static void bbuf_u16_le(ByteBuf *b, u16 v)      { bbuf_append(b, &v, 2); }
static void bbuf_u16_be(ByteBuf *b, u16 v)      { u16 s = __builtin_bswap16(v); bbuf_append(b, &s, 2); }
static void bbuf_i32_le(ByteBuf *b, i32 v)      { bbuf_append(b, &v, 4); }
static void bbuf_i32_be(ByteBuf *b, i32 v)      { u32 s = __builtin_bswap32((u32)v); bbuf_append(b, &s, 4); }
static void bbuf_f32_le(ByteBuf *b, f32 v)      { bbuf_append(b, &v, 4); }
static void bbuf_f64_be(ByteBuf *b, f64 v)      { u64 s = __builtin_bswap64(f64_to_u64(v)); bbuf_append(b, &s, 8); }
static void bbuf_free(ByteBuf *b)               { sys_free(b->data); b->data = nullptr; b->len = b->cap = 0; }

// ============================================================================
// 1. PLY ASCII Mixed Tri + Pentagon + Quad + #556 face_indices
// ============================================================================

static void test_ply_ascii_precision(void) {
    const char *path = "build/test_tmp/c23_test_ascii_precision.ply";
    const char *ply =
        "ply\n"
        "format ascii 1.0\n"
        "element vertex 3\n"
        "property float x\n"
        "property float32 y\n"
        "property double z\n"
        "element face 1\n"
        "property list uchar int vertex_indices\n"
        "end_header\n"
        "2.6 0.3 2.6\n"
        "0 1 0\n"
        "1 0 0\n"
        "3 0 1 2\n";
    EXPECT_TRUE(sys_write_entire_file(path, ply, strlen(ply)));
    CTriQuadMesh m = {};
    EXPECT_TRUE(c_ply_read(path, &m));
    EXPECT_TRUE(m.p[0] == 2.6f);
    EXPECT_TRUE(m.p[1] == 0.3f);
    EXPECT_TRUE(m.p[2] == PBRT_F(2.6));
    c_triquad_free(&m);
}

static void test_ply_ascii_mixed_556(void) {
    const char *path = "build/test_tmp/c23_test_ascii_556.ply";
    const char *ply =
        "ply\n"
        "format ascii 1.0\n"
        "comment synthetic mixed tri+pentagon+quad with s/t UVs and face_indices\n"
        "element vertex 6\n"
        "property float x\n"
        "property float y\n"
        "property float z\n"
        "property float nx\n"
        "property float ny\n"
        "property float nz\n"
        "property float s\n"
        "property float t\n"
        "element face 4\n"
        "property list uchar int vertex_indices\n"
        "property int face_indices\n"
        "end_header\n"
        "0 0 0  0 0 1  0.0 0.0\n"
        "1 0 0  0 0 1  1.0 0.0\n"
        "1 1 0  0 0 1  1.0 1.0\n"
        "0 1 0  0 0 1  0.0 1.0\n"
        "2 0 0  0 0 1  2.0 0.0\n"
        "2 1 0  0 0 1  2.0 1.0\n"
        "3 0 1 2 10\n"
        "5 0 1 4 5 3 99\n"
        "4 0 1 2 3 20\n"
        "3 1 4 5 30\n";

    EXPECT_TRUE(sys_write_entire_file(path, ply, strlen(ply)));
    CTriQuadMesh m = {};
    EXPECT_TRUE(c_ply_read(path, &m));
    EXPECT_EQ_I64(m.n_verts, 6);
    EXPECT_EQ_I64(m.n_tris, 2);
    EXPECT_EQ_I64(m.n_quads, 1);
    EXPECT_TRUE(m.p != nullptr && m.n != nullptr && m.uv != nullptr);
    EXPECT_TRUE(m.tri_face_indices != nullptr && m.quad_face_indices != nullptr);

    // Check vertex 2 coords, normal, s/t UV
    EXPECT_NEAR_F32(m.p[2 * 3 + 0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(m.p[2 * 3 + 1], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(m.n[2 * 3 + 2], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(m.uv[2 * 2 + 0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(m.uv[2 * 2 + 1], 1.0f, 1e-6f);

    // Check triangles
    EXPECT_EQ_I64(m.tri_indices[0], 0);
    EXPECT_EQ_I64(m.tri_indices[1], 1);
    EXPECT_EQ_I64(m.tri_indices[2], 2);
    EXPECT_EQ_I64(m.tri_indices[3], 1);
    EXPECT_EQ_I64(m.tri_indices[4], 4);
    EXPECT_EQ_I64(m.tri_indices[5], 5);

    // Check quad stored in BLP order [0, 1, 3, 2] from PLY cyclic [0, 1, 2, 3]
    EXPECT_EQ_I64(m.quad_indices[0], 0);
    EXPECT_EQ_I64(m.quad_indices[1], 1);
    EXPECT_EQ_I64(m.quad_indices[2], 3);
    EXPECT_EQ_I64(m.quad_indices[3], 2);

    // Check #556 face_indices split (pentagon face_index 99 dropped!)
    EXPECT_EQ_I64(m.tri_face_indices[0], 10);
    EXPECT_EQ_I64(m.tri_face_indices[1], 30);
    EXPECT_EQ_I64(m.quad_face_indices[0], 20);

    c_triquad_free(&m);
    (void)sys_unlink(path);
}

// ============================================================================
// 2. PLY Binary-LE (Fast Path + Reversed Prop Order) & Binary-BE
// ============================================================================

static void test_ply_binary_le_and_be(void) {
    // 2a. Fast Binary-LE mixed tri + pentagon + quad with face_indices
    {
        const char *path = "build/test_tmp/c23_test_ble_556.ply";
        ByteBuf b = {};
        bbuf_str(&b,
                 "ply\nformat binary_little_endian 1.0\n"
                 "element vertex 5\n"
                 "property float x\nproperty float y\nproperty float z\n"
                 "property float u\nproperty float v\n"
                 "element face 3\n"
                 "property list uchar int vertex_indices\n"
                 "property int face_indices\n"
                 "end_header\n");
        f32 pts[5][5] = {
            {0, 0, 0, 0, 0}, {1, 0, 0, 1, 0}, {1, 1, 0, 1, 1},
            {0, 1, 0, 0, 1}, {2, 0, 0, 2, 0},
        };
        for (int i = 0; i < 5; ++i)
            for (int j = 0; j < 5; ++j)
                bbuf_f32_le(&b, pts[i][j]);
        // face 0: tri (0,1,2), fi=100
        bbuf_u8(&b, 3); bbuf_i32_le(&b, 0); bbuf_i32_le(&b, 1); bbuf_i32_le(&b, 2); bbuf_i32_le(&b, 100);
        // face 1: pentagon (0,1,4,2,3), fi=555 (dropped)
        bbuf_u8(&b, 5); bbuf_i32_le(&b, 0); bbuf_i32_le(&b, 1); bbuf_i32_le(&b, 4); bbuf_i32_le(&b, 2); bbuf_i32_le(&b, 3); bbuf_i32_le(&b, 555);
        // face 2: quad (0,1,2,3), fi=200
        bbuf_u8(&b, 4); bbuf_i32_le(&b, 0); bbuf_i32_le(&b, 1); bbuf_i32_le(&b, 2); bbuf_i32_le(&b, 3); bbuf_i32_le(&b, 200);

        EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len));
        bbuf_free(&b);

        CTriQuadMesh m = {};
        EXPECT_TRUE(c_ply_read(path, &m));
        EXPECT_EQ_I64(m.n_verts, 5);
        EXPECT_EQ_I64(m.n_tris, 1);
        EXPECT_EQ_I64(m.n_quads, 1);
        EXPECT_EQ_I64(m.quad_indices[0], 0);
        EXPECT_EQ_I64(m.quad_indices[1], 1);
        EXPECT_EQ_I64(m.quad_indices[2], 3);
        EXPECT_EQ_I64(m.quad_indices[3], 2);
        EXPECT_TRUE(m.tri_face_indices && m.quad_face_indices);
        EXPECT_EQ_I64(m.tri_face_indices[0], 100);
        EXPECT_EQ_I64(m.quad_face_indices[0], 200);
        c_triquad_free(&m);
        (void)sys_unlink(path);
    }

    // 2b. Binary Big-Endian with double xyz, texture_u/texture_v, ushort indices, face_indices BEFORE vertex_index
    {
        const char *path = "build/test_tmp/c23_test_bbe_556.ply";
        ByteBuf b = {};
        bbuf_str(&b,
                 "ply\nformat binary_big_endian 1.0\n"
                 "element vertex 4\n"
                 "property double x\nproperty double y\nproperty double z\n"
                 "property double texture_u\nproperty double texture_v\n"
                 "element face 3\n"
                 "property int face_indices\n"
                 "property list uchar ushort vertex_index\n"
                 "end_header\n");
        f64 pts[4][5] = {
            {0.0, 0.0, 1.5, 0.0, 0.0},
            {2.0, 0.0, 1.5, 1.0, 0.0},
            {2.0, 2.0, 1.5, 1.0, 1.0},
            {0.0, 2.0, 1.5, 0.0, 1.0},
        };
        for (int i = 0; i < 4; ++i)
            for (int j = 0; j < 5; ++j)
                bbuf_f64_be(&b, pts[i][j]);
        // face 0: quad (0,1,2,3), fi=77
        bbuf_i32_be(&b, 77); bbuf_u8(&b, 4); bbuf_u16_be(&b, 0); bbuf_u16_be(&b, 1); bbuf_u16_be(&b, 2); bbuf_u16_be(&b, 3);
        // face 1: 2-gon degenerate (0,1), fi=88 (dropped)
        bbuf_i32_be(&b, 88); bbuf_u8(&b, 2); bbuf_u16_be(&b, 0); bbuf_u16_be(&b, 1);
        // face 2: tri (0,2,3), fi=99
        bbuf_i32_be(&b, 99); bbuf_u8(&b, 3); bbuf_u16_be(&b, 0); bbuf_u16_be(&b, 2); bbuf_u16_be(&b, 3);

        EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len));
        bbuf_free(&b);

        CTriQuadMesh m = {};
        EXPECT_TRUE(c_ply_read(path, &m));
        EXPECT_EQ_I64(m.n_verts, 4);
        EXPECT_EQ_I64(m.n_tris, 1);
        EXPECT_EQ_I64(m.n_quads, 1);
        EXPECT_NEAR_F32(m.p[2 * 3 + 0], 2.0f, 1e-6f);
        EXPECT_NEAR_F32(m.p[2 * 3 + 2], 1.5f, 1e-6f);
        EXPECT_TRUE(m.uv != nullptr);
        EXPECT_NEAR_F32(m.uv[2 * 2 + 1], 1.0f, 1e-6f);
        EXPECT_EQ_I64(m.quad_indices[2], 3); // BLP order
        EXPECT_EQ_I64(m.quad_indices[3], 2);
        EXPECT_TRUE(m.tri_face_indices && m.quad_face_indices);
        EXPECT_EQ_I64(m.quad_face_indices[0], 77);
        EXPECT_EQ_I64(m.tri_face_indices[0], 99);
        c_triquad_free(&m);
        (void)sys_unlink(path);
    }
}

// ============================================================================
// 3. ConvertToOnlyTriangles, ComputeNormals & WritePLY Roundtrip
// ============================================================================

static void test_ply_convert_normals_roundtrip(void) {
    const char *path = "build/test_tmp/c23_test_roundtrip.ply";

    Float p[5 * 3] = {
        0, 0, 0,
        1, 0, 0,
        1, 1, 0,
        0, 1, 0,
        2, 0.5f, 0,
    };
    Float uv[5 * 2] = { 0,0, 1,0, 1,1, 0,1, 2,0.5f };
    i32 tris[3]   = { 1, 4, 2 };
    i32 quads[4]  = { 0, 1, 3, 2 }; // BLP order for cyclic (0,1,2,3)
    i32 tfi[1]    = { 11 };
    i32 qfi[1]    = { 22 };

    CTriQuadMesh src = {};
    src.n_verts           = 5;
    src.p                 = (Float *)sys_alloc(sizeof(p));  memcpy(src.p, p, sizeof(p));
    src.uv                = (Float *)sys_alloc(sizeof(uv)); memcpy(src.uv, uv, sizeof(uv));
    src.n_tris            = 1;
    src.tri_indices       = (i32 *)sys_alloc(sizeof(tris)); memcpy(src.tri_indices, tris, sizeof(tris));
    src.n_quads           = 1;
    src.quad_indices      = (i32 *)sys_alloc(sizeof(quads)); memcpy(src.quad_indices, quads, sizeof(quads));
    src.tri_face_indices  = (i32 *)sys_alloc(sizeof(tfi)); memcpy(src.tri_face_indices, tfi, sizeof(tfi));
    src.quad_face_indices = (i32 *)sys_alloc(sizeof(qfi)); memcpy(src.quad_face_indices, qfi, sizeof(qfi));

    c_triquad_compute_normals(&src);
    EXPECT_TRUE(src.n != nullptr);
    for (int i = 0; i < 5; ++i) {
        EXPECT_NEAR_F32(src.n[3 * i + 0], 0.0f, 1e-5f);
        EXPECT_NEAR_F32(src.n[3 * i + 1], 0.0f, 1e-5f);
        EXPECT_NEAR_F32(src.n[3 * i + 2], 1.0f, 1e-5f);
    }

    // WritePLY -> ReadPLY roundtrip
    EXPECT_TRUE(c_ply_write(path, &src));
    CTriQuadMesh rt = {};
    EXPECT_TRUE(c_ply_read(path, &rt));
    EXPECT_EQ_I64(rt.n_verts, 5);
    EXPECT_EQ_I64(rt.n_tris, 1);
    EXPECT_EQ_I64(rt.n_quads, 1);
    EXPECT_TRUE(rt.n != nullptr && rt.uv != nullptr);
    EXPECT_TRUE(rt.tri_face_indices != nullptr && rt.quad_face_indices != nullptr);
    EXPECT_EQ_I64(rt.quad_indices[0], 0);
    EXPECT_EQ_I64(rt.quad_indices[1], 1);
    EXPECT_EQ_I64(rt.quad_indices[2], 3);
    EXPECT_EQ_I64(rt.quad_indices[3], 2);
    EXPECT_EQ_I64(rt.tri_face_indices[0], 11);
    EXPECT_EQ_I64(rt.quad_face_indices[0], 22);
    for (int i = 0; i < 15; ++i)
        EXPECT_NEAR_F32(rt.p[i], src.p[i], 1e-6f);

    // ConvertToOnlyTriangles
    c_triquad_convert_to_only_triangles(&rt);
    EXPECT_EQ_I64(rt.n_quads, 0);
    EXPECT_EQ_I64(rt.n_tris, 3);
    EXPECT_TRUE(rt.quad_indices == nullptr && rt.quad_face_indices == nullptr);
    // Split quad (0,1,3,2) -> (0,1,2) and (0,2,3)
    EXPECT_EQ_I64(rt.tri_indices[3], 0);
    EXPECT_EQ_I64(rt.tri_indices[4], 1);
    EXPECT_EQ_I64(rt.tri_indices[5], 2);
    EXPECT_EQ_I64(rt.tri_indices[6], 0);
    EXPECT_EQ_I64(rt.tri_indices[7], 2);
    EXPECT_EQ_I64(rt.tri_indices[8], 3);
    // Face indices duplicated
    EXPECT_EQ_I64(rt.tri_face_indices[0], 11);
    EXPECT_EQ_I64(rt.tri_face_indices[1], 22);
    EXPECT_EQ_I64(rt.tri_face_indices[2], 22);

    c_triquad_free(&src);
    c_triquad_free(&rt);
    (void)sys_unlink(path);
}

// ============================================================================
// 4. Displace: Serial DFS & Parallel BFS (with #556 face_indices inheritance)
// ============================================================================

static void wave_displace_eval(Float *p, const Float *n, const Float *uv, i32 nv, void *ctx) {
    Float amp = *(const Float *)ctx;
    for (i32 i = 0; i < nv; ++i) {
        Float u = uv[2 * i + 0], v = uv[2 * i + 1];
        Float d = amp * cf_sin(PBRT_PI * u) * cf_sin(PBRT_PI * v);
        p[3 * i + 0] += d * n[3 * i + 0];
        p[3 * i + 1] += d * n[3 * i + 1];
        p[3 * i + 2] += d * n[3 * i + 2];
    }
}

static void test_ply_normal_rounding(void) {
    // Cross of the two edges is (0,-1,7). v4 divides each component
    // separately, first for the face and again for the vertex sum.
    Float p[] = {0,0,0, 1,0,0, 0,7,1};
    i32 tris[] = {0,1,2};
    CTriQuadMesh m = {.n_verts = 3, .p = p, .n_tris = 1, .tri_indices = tris};
    c_triquad_compute_normals(&m);
    EXPECT_TRUE(m.n != nullptr);
    Float y = -1 / cf_sqrt(50), z = 7 / cf_sqrt(50);
    Float len = cf_sqrt(y * y + z * z);
    EXPECT_TRUE(m.n[1] == y / len && m.n[2] == z / len);
    sys_free(m.n);
}

static void test_ply_normal_order(void) {
    // Non-coplanar faces sharing a vertex across multiple parallel work ranges.
    // Each range has a different normal, so reordering the sums is observable.
    Float p[] = {0,0,0, 1,0,0, 0,1,1, 0,1,-2, 0,2,3, 0,1,0};
    constexpr i32 count = 4 * 4096;
    i32 *tris = sys_alloc((usize)count * 3 * sizeof(i32));
    EXPECT_TRUE(tris != nullptr);
    for (i32 i = 0; i < count; ++i) {
        tris[3*i] = 0;
        tris[3*i + 1] = 1;
        tris[3*i + 2] = 2 + i / 4096;
    }
    CTriQuadMesh m = {.n_verts = 6, .p = p, .n_tris = count, .tri_indices = tris};
    sys_parallel_init(1);
    c_triquad_compute_normals(&m);
    EXPECT_TRUE(m.n != nullptr);
    Float reference[18];
    memcpy(reference, m.n, sizeof(reference));
    sys_parallel_init(4);
    c_triquad_compute_normals(&m);
    sys_parallel_cleanup();
    EXPECT_TRUE(m.n != nullptr && memcmp(reference, m.n, sizeof(reference)) == 0);
    sys_free(m.n);
    sys_free(tris);
}

static void test_ply_displacement_order(void) {
    // Adjacent triangles with unequal refinement depths finish in different
    // orders under DFS and BFS. Face order also controls the normal sum.
    Float p[] = { 0,0,0, 10,0,0, 10,10,0, 0,1,0 };
    Float uv[] = { 0,0, 1,0, 1,1, 0,0.1f };
    i32 tris[] = { 0,1,2, 0,2,3 }, faces[] = { 7, 42 };
    CTriQuadMesh in = { .p = p, .uv = uv, .n_verts = 4, .n_tris = 2,
                        .tri_indices = tris, .tri_face_indices = faces };
    CTriQuadMesh a = {}, b = {};
    Float amp = PBRT_F(0.5);
    sys_parallel_init(1);
    EXPECT_TRUE(c_triquad_displace(&in, nullptr, PBRT_F(0.12), wave_displace_eval, &amp, &a));
    sys_parallel_init(4);
    EXPECT_TRUE(c_triquad_displace(&in, nullptr, PBRT_F(0.12), wave_displace_eval, &amp, &b));
    sys_parallel_cleanup();
    // Threads can claim shared midpoints in any order. Compare the actual
    // corner attributes, not the allocation-dependent vertex indices.
    bool same = a.n_tris > 8192 && a.n_tris == b.n_tris && a.n_verts == b.n_verts &&
                memcmp(a.tri_face_indices, b.tri_face_indices, (usize)a.n_tris * sizeof(i32)) == 0;
    // Recursive subdivision emits every descendant of face 7 before face 42.
    // A breadth-first traversal can agree across worker counts and still fail this.
    for (i32 i = 1; same && i < a.n_tris; ++i)
        same = a.tri_face_indices[i - 1] <= a.tri_face_indices[i];
    EXPECT_TRUE(a.n_tris > 0 && a.tri_face_indices[0] == 7 && a.tri_face_indices[a.n_tris - 1] == 42);
    for (i32 i = 0; same && i < 3 * a.n_tris; ++i) {
        i32 ia = a.tri_indices[i], ib = b.tri_indices[i];
        same = memcmp(a.p + 3 * ia, b.p + 3 * ib, 3 * sizeof(Float)) == 0 &&
               memcmp(a.n + 3 * ia, b.n + 3 * ib, 3 * sizeof(Float)) == 0 &&
               memcmp(a.uv + 2 * ia, b.uv + 2 * ib, 2 * sizeof(Float)) == 0;
    }
    EXPECT_TRUE(same);
    c_triquad_free(&a);
    c_triquad_free(&b);
}

static void test_ply_displace_dfs_and_bfs(void) {
    // 4a. Small mesh -> Serial DFS path (with quad + tri + face_indices)
    {
        Float p[5 * 3]  = { 0,0,0,  1,0,0,  1,1,0,  0,1,0,  2,0.5f,0 };
        Float uv[5 * 2] = { 0,0,    1,0,    1,1,    0,1,    2,0.5f };
        i32 tris[3]   = { 1, 4, 2 };
        i32 quads[4]  = { 0, 1, 3, 2 }; // BLP order
        i32 tfi[1]    = { 101 };
        i32 qfi[1]    = { 202 };

        CTriQuadMesh in = {};
        in.n_verts = 5; in.p = p; in.uv = uv;
        in.n_tris = 1; in.tri_indices = tris; in.tri_face_indices = tfi;
        in.n_quads = 1; in.quad_indices = quads; in.quad_face_indices = qfi;

        Float amp = PBRT_F(0.2);
        CTriQuadMesh out = {};
        EXPECT_TRUE(c_triquad_displace(&in, nullptr, PBRT_F(0.25), wave_displace_eval, &amp, &out));
        EXPECT_EQ_I64(out.n_quads, 0);
        EXPECT_TRUE(out.n_tris > 40);
        EXPECT_TRUE(out.n_verts > 25);
        EXPECT_TRUE(out.n != nullptr && out.tri_face_indices != nullptr);

        i32 cnt101 = 0, cnt202 = 0;
        for (i32 i = 0; i < out.n_tris; ++i) {
            i32 fi = out.tri_face_indices[i];
            if (fi == 101) ++cnt101;
            else if (fi == 202) ++cnt202;
            else EXPECT_TRUE(false);
        }
        EXPECT_TRUE(cnt101 > 10 && cnt202 > 20);

        // Verify displaced vertices near center have z > 0.15 and unit normals
        bool saw_peak = false;
        for (i32 i = 0; i < out.n_verts; ++i) {
            if (out.p[3 * i + 2] > PBRT_F(0.15)) saw_peak = true;
            Float nx = out.n[3 * i + 0], ny = out.n[3 * i + 1], nz = out.n[3 * i + 2];
            EXPECT_NEAR_F32((f32)(nx * nx + ny * ny + nz * nz), 1.0f, 1e-4f);
        }
        EXPECT_TRUE(saw_peak);
        c_triquad_free(&out);
    }

    // 4b. Large refinement -> Parallel BFS path (est_tris >= 8192 with 4 threads)
    {
        sys_parallel_init(4);
        Float p[4 * 3]  = { 0,0,0,  10,0,0,  10,10,0,  0,10,0 };
        Float uv[4 * 2] = { 0,0,    1,0,     1,1,      0,1 };
        i32 tris[6]   = { 0, 1, 2,  0, 2, 3 };
        i32 tfi[2]    = { 7, 42 };

        CTriQuadMesh in = {};
        in.n_verts = 4; in.p = p; in.uv = uv;
        in.n_tris = 2; in.tri_indices = tris; in.tri_face_indices = tfi;

        Float amp = PBRT_F(0.5);
        CTriQuadMesh out = {};
        EXPECT_TRUE(c_triquad_displace(&in, nullptr, PBRT_F(0.12), wave_displace_eval, &amp, &out));
        EXPECT_EQ_I64(out.n_quads, 0);
        EXPECT_TRUE(out.n_tris >= 16384);
        EXPECT_TRUE(out.n_verts >= 8192);
        EXPECT_TRUE(out.tri_face_indices != nullptr && out.n != nullptr);

        i32 c7 = 0, c42 = 0;
        for (i32 i = 0; i < out.n_tris; ++i) {
            for (i32 k = 0; k < 3; ++k)
                EXPECT_TRUE(out.tri_indices[3 * i + k] >= 0 && out.tri_indices[3 * i + k] < out.n_verts);
            if (out.tri_face_indices[i] == 7) ++c7;
            else if (out.tri_face_indices[i] == 42) ++c42;
            else EXPECT_TRUE(false);
        }
        EXPECT_EQ_I64(c7, c42);
        EXPECT_EQ_I64(c7 + c42, out.n_tris);
        for (i32 i = 0; i < out.n_verts; ++i) {
            Float nx = out.n[3 * i + 0], ny = out.n[3 * i + 1], nz = out.n[3 * i + 2];
            EXPECT_NEAR_F32((f32)(nx * nx + ny * ny + nz * nz), 1.0f, 1e-3f);
        }
        c_printf("    Parallel BFS Displace: %d tris, %d verts (fi 7:%d, 42:%d)\n",
                 out.n_tris, out.n_verts, c7, c42);
        c_triquad_free(&out);

        // Also test parallel BFS with tri_face_indices == nullptr (zero-overhead path)
        in.tri_face_indices = nullptr;
        CTriQuadMesh out2 = {};
        EXPECT_TRUE(c_triquad_displace(&in, nullptr, PBRT_F(0.12), wave_displace_eval, &amp, &out2));
        EXPECT_TRUE(out2.tri_face_indices == nullptr);
        EXPECT_TRUE(out2.n_tris >= 16384);
        c_triquad_free(&out2);
        sys_parallel_cleanup();
    }
}

#ifdef PBRT_FLOAT_AS_DOUBLE
static void disp_const_z_eval(Float *p, const Float *n, const Float *uv, i32 nv, void *ctx) {
    (void)uv;
    Float d = *(const Float *)ctx;
    for (i32 i = 0; i < nv; ++i) {
        p[3 * i + 0] += d * n[3 * i + 0];
        p[3 * i + 1] += d * n[3 * i + 1];
        p[3 * i + 2] += d * n[3 * i + 2];
    }
}

static void test_ply_displace_fp64_precision(void) {
    const Float off = 1e8;
    Float p[3 * 3] = { off, 0.0, 0.0,  off + 1.0, 0.0, 0.0,  off, 1.0, 0.0 };
    Float uv[3 * 2] = { 0.0, 0.0,  1.0, 0.0,  0.0, 1.0 };
    i32 tris[3] = { 0, 1, 2 };
    CTriQuadMesh in = { .p = p, .uv = uv, .n_verts = 3, .n_tris = 1, .tri_indices = tris };
    Float dz = 1e-4;
    CTriQuadMesh out = {};
    EXPECT_TRUE(c_triquad_displace(&in, nullptr, 0.25, disp_const_z_eval, &dz, &out));
    EXPECT_TRUE(out.n_tris > 1 && out.n_verts > 3 && out.n != nullptr);
    bool found_mid = false;
    for (i32 i = 0; i < out.n_verts; ++i) {
        Float x = out.p[3 * i + 0], y = out.p[3 * i + 1], z = out.p[3 * i + 2];
        EXPECT_TRUE(c_fabs(z - 1e-4) < 1e-12);
        EXPECT_TRUE(c_fabs(out.n[3 * i + 2] - 1.0) < 1e-12);
        if (c_fabs(x - (off + 0.5)) < 1e-12 && c_fabs(y) < 1e-12)
            found_mid = true;
    }
    EXPECT_TRUE(found_mid);
    c_triquad_free(&out);
}
#endif

// ============================================================================
// 5. Real Production PLY & .ply.gz Tests
// ============================================================================

static void test_ply_real_files(void) {
    char bistro_ply[512];
    if (test_scene_asset(bistro_ply, sizeof(bistro_ply), "bistro/geometry/mesh_00010.ply")) {
        CTriQuadMesh m = {};
        EXPECT_TRUE(c_ply_read(bistro_ply, &m));
        EXPECT_TRUE(m.n_verts > 0 && (m.n_tris > 0 || m.n_quads > 0));
        c_printf("    bistro/mesh_00010.ply: verts=%d tris=%d quads=%d has_n=%d has_uv=%d\n",
                 m.n_verts, m.n_tris, m.n_quads, m.n != nullptr, m.uv != nullptr);
        c_triquad_free(&m);
    }

#ifndef STUB_GZIP
    char ganesha_gz[512];
    if (test_scene_asset(ganesha_gz, sizeof(ganesha_gz), "ganesha/geometry/ganesha.ply.gz")) {
        f64 t0 = sys_time_sec();
        CTriQuadMesh m = {};
        EXPECT_TRUE(c_ply_read(ganesha_gz, &m));
        f64 dt = sys_time_sec() - t0;
        EXPECT_TRUE(m.n_verts > 100000 && m.n_tris > 100000);
        c_printf("    ganesha.ply.gz: verts=%d tris=%d quads=%d (%.3fs)\n",
                 m.n_verts, m.n_tris, m.n_quads, dt);
        c_triquad_free(&m);
    }
#endif
}

// ============================================================================
// 6. Synthetic NanoVDB Tests (Float, Double, Half, Fp4, Fp8, Fp16, FpN)
// ============================================================================

static bool write_synth_nvdb_file(const char *path, const char *name0, const u8 *g0, usize sz0,
                                  const char *name1, const u8 *g1, usize sz1) {
    ByteBuf b = {};
    u64 magic = 0x304244566f6e614eull;
    u32 ver   = 32u << 21;
    u16 gcnt  = g1 ? 2u : 1u;
    u16 codec = 0u; // uncompressed
    bbuf_append(&b, &magic, 8);
    bbuf_append(&b, &ver, 4);
    bbuf_u16_le(&b, gcnt);
    bbuf_u16_le(&b, codec);

    const char *names[2] = {name0, name1};
    const usize sizes[2] = {sz0, sz1};
    for (u16 i = 0; i < gcnt; ++i) {
        u8 md[176];
        memset(md, 0, sizeof(md));
        u32 nsz = (u32)strlen(names[i]) + 1u;
        wr_u64(md + 0, (u64)sizes[i]);
        wr_u64(md + 8, (u64)sizes[i]);
        wr_u64(md + 16, test_nvdb_strhash(names[i]));
        wr_u32(md + 136, nsz);
        bbuf_append(&b, md, 176);
        bbuf_append(&b, names[i], nsz);
    }
    bbuf_append(&b, g0, sz0);
    if (g1) bbuf_append(&b, g1, sz1);
    bool ok = sys_write_entire_file(path, b.data, b.len);
    bbuf_free(&b);
    return ok;
}

static void test_nanovdb_synthetic_types(void) {
    const char *path = "build/test_tmp/c23_test_synth.nvdb";

    // Multi-grid Float file ("other" + "density")
    usize sz0 = 0, sz1 = 0;
    u8 *g0 = make_synth_nvdb_grid(1, 0, 1.0f, 2.0f, 3.0f, &sz0);
    u8 *g1 = make_synth_nvdb_grid(1, 0, 0.5f, 4.0f, 8.0f, &sz1);
    EXPECT_TRUE(write_synth_nvdb_file(path, "other", g0, sz0, "density", g1, sz1));
    sys_free(g0); sys_free(g1);

    CNanoVdbGrid *g_miss = c_nanovdb_load(path, "missing");
    EXPECT_TRUE(g_miss == nullptr);

    CNanoVdbGrid *g = c_nanovdb_load(path, "density");
    EXPECT_TRUE(g != nullptr);
    EXPECT_NEAR_F32(c_nanovdb_max_value(g), 8.0f, 1e-6f);
    f32 bmin[3], bmax[3];
    c_nanovdb_world_bounds(g, bmin, bmax);
    EXPECT_NEAR_F32(bmin[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(bmax[2], 6.5f, 1e-6f);
    i32 imin[3], imax[3];
    c_nanovdb_index_bounds(g, imin, imax);
    EXPECT_EQ_I64(imin[0], 0);
    EXPECT_EQ_I64(imax[2], 7);
    EXPECT_NEAR_F32(c_nanovdb_get_voxel(g, 0, 0, 0), 0.5f, 1e-6f);
    EXPECT_NEAR_F32(c_nanovdb_get_voxel(g, 1, 2, 3), 4.0f, 1e-6f);
    EXPECT_NEAR_F32(c_nanovdb_get_voxel(g, 7, 7, 7), 8.0f, 1e-6f);
    EXPECT_NEAR_F32(c_nanovdb_get_voxel(g, -1, 0, 0), 0.0f, 1e-6f);
    // Trilinear midpoint between (1,2,3)=4.0 and (2,2,3)=0.0 -> 2.0
    EXPECT_NEAR_F32(c_nanovdb_sample_index(g, 1.5f, 2.0f, 3.0f), 2.0f, 1e-5f);
    // Leaf boundary trilinear at (7.5, 7.0, 7.0) -> 0.5 * 8.0 = 4.0
    EXPECT_NEAR_F32(c_nanovdb_sample_index(g, 7.5f, 7.0f, 7.0f), 4.0f, 1e-5f);
    // World sample: idx=(1,2,3) -> world=(1.5, 3.0, 4.5)
    Float pw[3] = {1.5f, 3.0f, 4.5f};
    EXPECT_NEAR_F32(c_nanovdb_sample_world(g, pw), 4.0f, 1e-5f);

    // MajorantGrid 4x4x4
    f32 maj[64];
    c_nanovdb_build_majorant(g, 4, 4, 4, maj);
    f32 maj_max = 0.0f;
    for (int i = 0; i < 64; ++i)
        if (maj[i] > maj_max) maj_max = maj[i];
    EXPECT_NEAR_F32(maj_max, 8.0f, 1e-5f);
    c_nanovdb_free(g);

    // Test Double(2), Half(9), Fp4(13), Fp8(14), Fp16(15), FpN(16, bits=1,2,4,8,16)
    struct { u32 gt; u8 fpn_b; f32 tol; } cases[] = {
        {2,  0, 1e-5f},
        {9,  0, 1e-2f},
        {13, 0, 0.6f},
        {14, 0, 0.05f},
        {15, 0, 1e-3f},
        {16, 0, 0.01f}, // 1-bit: values 0 or 8 -> test (0, 8, 8)
        {16, 1, 0.05f}, // 2-bit: 0, 2.67, 8
        {16, 2, 0.6f},  // 4-bit
        {16, 3, 0.05f}, // 8-bit
        {16, 4, 1e-3f}, // 16-bit
    };
    for (usize ci = 0; ci < ARRAY_LEN(cases); ++ci) {
        f32 a = (cases[ci].gt == 16 && cases[ci].fpn_b == 0) ? 0.0f : 2.0f;
        f32 b = (cases[ci].gt == 16 && cases[ci].fpn_b == 0) ? 8.0f : 4.0f;
        f32 c = 8.0f;
        if (cases[ci].gt == 16 && cases[ci].fpn_b == 1) { a = 0.0f; b = 8.0f / 3.0f; }
        usize sz = 0;
        u8 *gb = make_synth_nvdb_grid(cases[ci].gt, cases[ci].fpn_b, a, b, c, &sz);
        EXPECT_TRUE(write_synth_nvdb_file(path, "density", gb, sz, nullptr, nullptr, 0));
        sys_free(gb);

        CNanoVdbGrid *gt = c_nanovdb_load(path, nullptr);
        EXPECT_TRUE(gt != nullptr);
        EXPECT_NEAR_F32(c_nanovdb_get_voxel(gt, 0, 0, 0), a, cases[ci].tol);
        EXPECT_NEAR_F32(c_nanovdb_get_voxel(gt, 1, 2, 3), b, cases[ci].tol);
        EXPECT_NEAR_F32(c_nanovdb_get_voxel(gt, 7, 7, 7), c, cases[ci].tol);
        c_nanovdb_free(gt);
    }

    (void)sys_unlink(path);
}

static void check_nvdb_majorant_8corner_case(const char *path,
                                             const f64 mat[9],
                                             const f64 inv_mat[9],
                                             const f64 vec[3]) {
    usize sz = 0;
    u8 *gb = make_synth_nvdb_grid(1, 0, 0.5f, 4.0f, 8.0f, &sz);
    // Overwrite both float and double Map fields and recompute 8-corner mWorldBBox.
    f32 matf[9], imatf[9], vecf[3];
    for (int i = 0; i < 9; ++i) { matf[i] = (f32)mat[i]; imatf[i] = (f32)inv_mat[i]; }
    for (int i = 0; i < 3; ++i) vecf[i] = (f32)vec[i];
    memcpy(gb + 296,       matf,    36);
    memcpy(gb + 296 + 36,  imatf,   36);
    memcpy(gb + 296 + 72,  vecf,    12);
    wr_f32(gb + 296 + 84,  1.0f);
    memcpy(gb + 296 + 88,  mat,     72);
    memcpy(gb + 296 + 160, inv_mat, 72);
    memcpy(gb + 296 + 232, vec,     24);
    wr_f64(gb + 296 + 256, 1.0);

    f64 wmin[3] = { 1e300,  1e300,  1e300};
    f64 wmax[3] = {-1e300, -1e300, -1e300};
    for (int corner = 0; corner < 8; ++corner) {
        f64 ix = (corner & 1) ? 7.0 : 0.0;
        f64 iy = (corner & 2) ? 7.0 : 0.0;
        f64 iz = (corner & 4) ? 7.0 : 0.0;
        f64 wx = mat[0] * ix + mat[1] * iy + mat[2] * iz + vec[0];
        f64 wy = mat[3] * ix + mat[4] * iy + mat[5] * iz + vec[1];
        f64 wz = mat[6] * ix + mat[7] * iy + mat[8] * iz + vec[2];
        if (wx < wmin[0]) wmin[0] = wx;
        if (wx > wmax[0]) wmax[0] = wx;
        if (wy < wmin[1]) wmin[1] = wy;
        if (wy > wmax[1]) wmax[1] = wy;
        if (wz < wmin[2]) wmin[2] = wz;
        if (wz > wmax[2]) wmax[2] = wz;
    }
    wr_f64(gb + 560, wmin[0]); wr_f64(gb + 568, wmin[1]); wr_f64(gb + 576, wmin[2]);
    wr_f64(gb + 584, wmax[0]); wr_f64(gb + 592, wmax[1]); wr_f64(gb + 600, wmax[2]);

    EXPECT_TRUE(write_synth_nvdb_file(path, "density", gb, sz, nullptr, nullptr, 0));
    sys_free(gb);

    CNanoVdbGrid *g = c_nanovdb_load(path, "density");
    EXPECT_TRUE(g != nullptr);
    const i32 R = 16;
    f32 *maj = (f32 *)sys_alloc_zero((usize)(R * R * R) * sizeof(f32));
    c_nanovdb_build_majorant(g, R, R, R, maj);

    f32 maj_max = 0.0f;
    for (i32 i = 0; i < R * R * R; ++i)
        if (maj[i] > maj_max) maj_max = maj[i];
    EXPECT_NEAR_F32(maj_max, 8.0f, 1e-5f);

    Float wbmin[3], wbmax[3];
    c_nanovdb_render_bounds(g, wbmin, wbmax);
    for (i32 z = 0; z < R; ++z) {
        for (i32 y = 0; y < R; ++y) {
            for (i32 x = 0; x < R; ++x) {
                f32 cm = maj[(usize)x + (usize)R * ((usize)y + (usize)R * (usize)z)];
                for (int sz_i = 0; sz_i < 2; ++sz_i) {
                    for (int sy_i = 0; sy_i < 2; ++sy_i) {
                        for (int sx_i = 0; sx_i < 2; ++sx_i) {
                            f32 fx = ((f32)x + 0.25f + 0.5f * (f32)sx_i) / (f32)R;
                            f32 fy = ((f32)y + 0.25f + 0.5f * (f32)sy_i) / (f32)R;
                            f32 fz = ((f32)z + 0.25f + 0.5f * (f32)sz_i) / (f32)R;
                            Float p[3] = {
                                wbmin[0] + fx * (wbmax[0] - wbmin[0]),
                                wbmin[1] + fy * (wbmax[1] - wbmin[1]),
                                wbmin[2] + fz * (wbmax[2] - wbmin[2]),
                            };
                            Float sv = c_nanovdb_sample_world(g, p);
                            EXPECT_TRUE(sv <= cm + 1e-5f);
                        }
                    }
                }
            }
        }
    }
    sys_free(maj);
    c_nanovdb_free(g);
    (void)sys_unlink(path);
}

static CNanoVdbGrid *load_nvdb_fixture(const u8 *raw, usize size) {
    const char *path = "build/test_tmp/c23_test_nvdb_precision.nvdb";
    if (!sys_write_entire_file(path, raw, size)) return nullptr;
    CNanoVdbGrid *g = c_nanovdb_load(path, nullptr);
    sys_unlink(path);
    return g;
}

static void test_nanovdb_signed_stencil(void) {
    usize size;
    u8 *raw = make_synth_nvdb_grid(1, 0, 0, 0, 0, &size);
    wr_f32(raw + 764, 0.25f);  // background
    wr_i64(raw + 808, 0);      // constant root tile
    wr_f32(raw + 820, 0.75f);
    for (int axis = 0; axis < 3; ++axis) {
        for (int high = 0; high < 2; ++high) {
            i32 endpoint = high ? INT32_MAX : INT32_MIN;
            wr_u64(raw + 800, (u64)((u32)endpoint >> 12) << (42 - 21 * axis));
            CNanoVdbGrid *g = load_nvdb_fixture(raw, size);
            EXPECT_TRUE(g != nullptr);
            if (!g) continue;
            CNanoVdbAccessor acc;
            c_nanovdb_accessor_init(&acc, g);
            Float limit = (Float)endpoint;
            Float below = bits_to_Float(high ? Float_to_bits(limit) - 1 : Float_to_bits(limit) + 1);
            // INT32_MIN has a valid upper neighbor. INT32_MAX does not.
            Float probes[] = {high ? below : limit, high ? limit : below, PBRT_INF, -PBRT_INF, PBRT_NAN};
            for (usize i = 0; i < sizeof(probes) / sizeof(*probes); ++i) {
                Float p[3] = {};
                p[axis] = probes[i];
                Float want = i == 0 ? PBRT_F(0.75) : PBRT_F(0.25);
                EXPECT_TRUE(c_nanovdb_sample_index(g, p[0], p[1], p[2]) == want);
                EXPECT_TRUE(c_nanovdb_sample_index_acc_fast(&acc, p[0], p[1], p[2]) == want);
            }
            c_nanovdb_free(g);
        }
    }
    sys_free(raw);
}

static void test_nanovdb_stencil_precision(void) {
    usize size;
    u8 *raw = make_synth_nvdb_grid(1, 0, 0, 0, 0, &size);
    for (u32 i = 0; i < 512; ++i)
        wr_f32(raw + TEST_NVDB_VALUES + 4*i, (f32)((37*i + 19) % 113) / 13.0f);
    CNanoVdbGrid *g = load_nvdb_fixture(raw, size);
    sys_free(raw);
    EXPECT_TRUE(g != nullptr);
    if (!g) return;
    CNanoVdbAccessor acc;
    c_nanovdb_accessor_init(&acc, g);
    // Exercise both faces of the leaf, all edge/corner fallbacks and the
    // cached interior. Fetch each of the eight samples independently.
    for (i32 edge = -1; edge <= 7; edge += 8) {
        for (int mask = 0; mask < 8; ++mask) {
            i32 x = mask & 1 ? edge : 2, y = mask & 2 ? edge : 3, z = mask & 4 ? edge : 4;
            Float px = (Float)x + PBRT_F(0.3187), py = (Float)y + PBRT_F(0.4639), pz = (Float)z + PBRT_F(0.6191);
            Float row[2];
            for (i32 dx = 0; dx < 2; ++dx) {
                Float col[2];
                for (i32 dy = 0; dy < 2; ++dy) {
                    Float a = c_nanovdb_get_voxel(g, x+dx, y+dy, z);
                    Float b = c_nanovdb_get_voxel(g, x+dx, y+dy, z+1);
                    col[dy] = a + (pz - (Float)z) * (b - a);
                }
                row[dx] = col[0] + (py - (Float)y) * (col[1] - col[0]);
            }
            Float want = row[0] + (px - (Float)x) * (row[1] - row[0]);
            EXPECT_TRUE(c_nanovdb_sample_index(g, px, py, pz) == want);
            EXPECT_TRUE(c_nanovdb_sample_index_acc(&acc, px, py, pz) == want);
            EXPECT_TRUE(c_nanovdb_sample_index_acc_fast(&acc, px, py, pz) == want);
        }
    }
    c_nanovdb_free(g);
}

static void test_nanovdb_inactive_majorants(void) {
    usize size;
    u8 *raw = make_synth_nvdb_grid(1, 0, 1, 0, 0, &size);
    test_nvdb_map(raw, 1, 0, 0, 0, 4096);
    for (int a = 0; a < 3; ++a) wr_i32(raw + 748 + 4*a, 4096);
    // Active statistics only describe the value 1. The interpolation
    // stencil also reads inactive values and both constant node tiles.
    wr_f32(raw + TEST_NVDB_VALUES + 4 * (4 << 6), 7);
    wr_f32(raw + TEST_NVDB_LOWER + 1096, 8);
    wr_f32(raw + TEST_NVDB_UPPER + 8264, 9);
    wr_f32(raw + 764, 10);
    CNanoVdbGrid *g = load_nvdb_fixture(raw, size);
    sys_free(raw);
    EXPECT_TRUE(g != nullptr);
    if (!g) return;
    const Float extents[] = {6, 126, 4094, 4095};
    for (int i = 0; i < 4; ++i) {
        Float e = extents[i], lo[3] = {}, hi[3] = { e, e, e };
        f32 v = 0;
        c_nanovdb_build_majorant_in_bounds(g, 1, 1, 1, lo, hi, &v);
        EXPECT_TRUE(v == (f32)(7 + i));
    }
    c_nanovdb_free(g);
}

static void test_nanovdb_majorant_8corner(void) {
    const char *path = "build/test_tmp/c23_test_maj_8c.nvdb";
    const f64 neg_mat[9] = {-0.5, 0.0, 0.0, 0.0, -0.5, 0.0, 0.0, 0.0, -0.5};
    const f64 neg_inv[9] = {-2.0, 0.0, 0.0, 0.0, -2.0, 0.0, 0.0, 0.0, -2.0};
    const f64 neg_vec[3] = {4.0, 4.0, 4.0};
    check_nvdb_majorant_8corner_case(path, neg_mat, neg_inv, neg_vec);

    const f64 c = c_sqrt(0.5);
    const f64 s = c;
    const f64 rot_mat[9] = {0.5 * c, -0.5 * s, 0.0, 0.5 * s, 0.5 * c, 0.0, 0.0, 0.0, -0.5};
    const f64 rot_inv[9] = {2.0 * c,  2.0 * s, 0.0, -2.0 * s, 2.0 * c, 0.0, 0.0, 0.0, -2.0};
    const f64 rot_vec[3] = {1.0, -2.0, 5.0};
    check_nvdb_majorant_8corner_case(path, rot_mat, rot_inv, rot_vec);
}

// ============================================================================
// 7. Real Production NanoVDB Files (bunny-cloud, disney-cloud, explosion)
// ============================================================================

#ifndef STUB_GZIP
static void verify_real_nvdb(const char *label, const char *path, const char *grid_name, bool build_maj) {
    f64 t0 = sys_time_sec();
    CNanoVdbGrid *g = c_nanovdb_load(path, grid_name);
    f64 t_load = sys_time_sec() - t0;
    EXPECT_TRUE(g != nullptr);
    if (!g) return;

    Float wmin[3], wmax[3];
    i32 imin[3], imax[3];
    c_nanovdb_render_bounds(g, wmin, wmax);
    c_nanovdb_index_bounds(g, imin, imax);
    f32 maxv = c_nanovdb_max_value(g);
    EXPECT_TRUE(wmin[0] < wmax[0] && wmin[1] < wmax[1] && wmin[2] < wmax[2]);
    EXPECT_TRUE(imin[0] < imax[0] && imin[1] < imax[1] && imin[2] < imax[2]);
    EXPECT_TRUE(maxv > 0.0f && c_isfinitef(maxv));

    Float center[3] = {
        0.5f * (wmin[0] + wmax[0]),
        0.5f * (wmin[1] + wmax[1]),
        0.5f * (wmin[2] + wmax[2]),
    };
    Float c_val = c_nanovdb_sample_world(g, center);
    EXPECT_TRUE(cf_isfinite(c_val) && c_val >= 0.0f && c_val <= maxv + 1e-3f);

    if (build_maj) {
        constexpr i32 R = 64;
        f32 *maj = (f32 *)sys_alloc((usize)(R * R * R) * sizeof(f32));
        EXPECT_TRUE(maj != nullptr);
        f64 tm0 = sys_time_sec();
        c_nanovdb_build_majorant(g, R, R, R, maj);
        f64 t_maj = sys_time_sec() - tm0;

        f32 m_max = 0.0f;
        i32 nonzero = 0;
        for (i32 i = 0; i < R * R * R; ++i) {
            if (maj[i] > 0.0f) ++nonzero;
            if (maj[i] > m_max) m_max = maj[i];
        }
        EXPECT_TRUE(nonzero > 1000);
        EXPECT_NEAR_F32(m_max, maxv, 1e-4f * maxv + 1e-5f);

        // Verify 512 deterministic world points satisfy sample_world(p) <= containing majorant cell
        u32 rng = 0x12345678u;
        for (int s = 0; s < 512; ++s) {
            rng = rng * 1664525u + 1013904223u;
            f32 u = (f32)(rng >> 8) * (1.0f / 16777216.0f);
            rng = rng * 1664525u + 1013904223u;
            f32 v = (f32)(rng >> 8) * (1.0f / 16777216.0f);
            rng = rng * 1664525u + 1013904223u;
            f32 w = (f32)(rng >> 8) * (1.0f / 16777216.0f);
            Float p[3] = {
                cf_lerp(u, wmin[0], wmax[0]),
                cf_lerp(v, wmin[1], wmax[1]),
                cf_lerp(w, wmin[2], wmax[2]),
            };
            i32 cx = i32_clamp((i32)(u * R), 0, R - 1);
            i32 cy = i32_clamp((i32)(v * R), 0, R - 1);
            i32 cz = i32_clamp((i32)(w * R), 0, R - 1);
            Float sv = c_nanovdb_sample_world(g, p);
            f32 mv = maj[cx + R * (cy + R * cz)];
            EXPECT_TRUE(sv <= mv + 1e-5f * maxv + 1e-6f);
        }
        c_printf("    %s [%s]: ibox=[%d..%d, %d..%d, %d..%d] max=%.4f center=%.4f maj64_nz=%d/%d (load=%.3fs maj=%.3fs)\n",
                 label, grid_name ? grid_name : "<default>",
                 imin[0], imax[0], imin[1], imax[1], imin[2], imax[2],
                 (f64)maxv, (f64)c_val, nonzero, R * R * R, t_load, t_maj);
        sys_free(maj);
    } else {
        c_printf("    %s [%s]: ibox=[%d..%d, %d..%d, %d..%d] max=%.4f center=%.4f (load=%.3fs)\n",
                 label, grid_name ? grid_name : "<default>",
                 imin[0], imax[0], imin[1], imax[1], imin[2], imax[2],
                 (f64)maxv, (f64)c_val, t_load);
    }
    c_nanovdb_free(g);
}

static void test_nanovdb_real_production(void) {
    char bunny_path[512], wdas_path[512], fire_path[512];
    bool has_bunny = test_scene_asset(bunny_path, sizeof(bunny_path), "bunny-cloud/bunny_cloud.nvdb");
    bool has_wdas  = test_scene_asset(wdas_path, sizeof(wdas_path), "disney-cloud/wdas_cloud_quarter.nvdb");
    bool has_fire  = test_scene_asset(fire_path, sizeof(fire_path), "explosion/fire.nvdb");
    if (!has_bunny && !has_wdas && !has_fire)
        return;
    sys_parallel_init(0);
    if (has_bunny)
        verify_real_nvdb("bunny_cloud.nvdb", bunny_path, "density", true);
    if (has_wdas)
        verify_real_nvdb("wdas_cloud_quarter.nvdb", wdas_path, "density", true);
    if (has_fire) {
        verify_real_nvdb("fire.nvdb", fire_path, "density", true);
        verify_real_nvdb("fire.nvdb", fire_path, "temperature", false);
        // Verify nullptr selects first grid ("density")
        verify_real_nvdb("fire.nvdb", fire_path, nullptr, false);
    }
    sys_parallel_cleanup();
}
#endif

static void test_ply_parallel_triangles_and_invalid_tail(void) {
    // One face past a 32768-face chunk boundary, with the final index at nverts-1.
    char name[64], path[128];
    c_snprintf(name, sizeof(name), "parallel_triangle_strip-%llu.ply", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    ByteBuf b = {};
    bbuf_str(&b,
        "ply\nformat binary_little_endian 1.0\n"
        "element vertex 32771\nproperty float x\nproperty float y\nproperty float z\n"
        "element face 32769\nproperty list uchar int vertex_indices\nend_header\n");
    for (i32 i = 0; i < 32771; ++i) {
        bbuf_f32_le(&b, (f32)i);
        bbuf_f32_le(&b, (f32)(i & 1));
        bbuf_f32_le(&b, -0.25f);
    }
    for (i32 i = 0; i < 32769; ++i) {
        bbuf_u8(&b, 3);
        bbuf_i32_le(&b, i);
        bbuf_i32_le(&b, i + 1);
        bbuf_i32_le(&b, i + 2);
    }
    sys_parallel_init(2);
    CTriQuadMesh mesh = {};
    EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len));
    EXPECT_TRUE(c_ply_read(path, &mesh));
    EXPECT_TRUE(mesh.n_verts == 32771 && mesh.n_tris == 32769 && mesh.n_quads == 0);
    for (i32 i = 0; i < mesh.n_tris; ++i) {
        EXPECT_TRUE(mesh.tri_indices[3 * i] == i && mesh.tri_indices[3 * i + 1] == i + 1 &&
                    mesh.tri_indices[3 * i + 2] == i + 2);
    }
    for (i32 i = 0; i < mesh.n_verts; ++i) {
        EXPECT_TRUE(mesh.p[3 * i] == (Float)i && mesh.p[3 * i + 1] == (Float)(i & 1) &&
                    mesh.p[3 * i + 2] == PBRT_F(-0.25));
    }
    c_triquad_free(&mesh);
    b.len -= 4;
    bbuf_i32_le(&b, 32771);
    EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len));
    EXPECT_TRUE(!c_ply_read(path, &mesh));
    EXPECT_TRUE(!mesh.p && !mesh.tri_indices);
    c_triquad_free(&mesh);
    sys_parallel_cleanup();
    (void)sys_unlink(path);
    bbuf_free(&b);
}

static void test_ply_mixed_thirteen_byte_average(void) {
    char name[64], path[128];
    c_snprintf(name, sizeof(name), "mixed-faces-%llu.ply", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    ByteBuf b = {};
    bbuf_str(&b,
        "ply\nformat binary_little_endian 1.0\n"
        "element vertex 4\nproperty float x\nproperty float y\nproperty float z\n"
        "element face 3\nproperty list uchar int vertex_indices\nend_header\n");
    const f32 p[12] = {0, 0, 0, 2, 0, 0, 2, 2, 0, 0, 2, 0};
    for (int i = 0; i < 12; ++i) bbuf_f32_le(&b, p[i]);
    // 13 + 9 + 17 bytes look like three triangles until the second count is inspected.
    const i32 faces[3][5] = {{3, 1, 2, 3}, {2, 0, 1}, {4, 0, 1, 2, 3}};
    for (int i = 0; i < 3; ++i) {
        bbuf_u8(&b, (u8)faces[i][0]);
        for (int j = 1; j <= faces[i][0]; ++j) bbuf_i32_le(&b, faces[i][j]);
    }
    CTriQuadMesh m = {};
    EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len));
    EXPECT_TRUE(c_ply_read(path, &m));
    EXPECT_TRUE(m.n_tris == 1 && m.n_quads == 1);
    const i32 tri[] = {1, 2, 3}, quad[] = {0, 1, 3, 2};
    EXPECT_TRUE(m.tri_indices && memcmp(m.tri_indices, tri, sizeof(tri)) == 0);
    EXPECT_TRUE(m.quad_indices && memcmp(m.quad_indices, quad, sizeof(quad)) == 0);
    EXPECT_TRUE(!m.tri_face_indices && !m.quad_face_indices);
    c_triquad_free(&m);
    EXPECT_TRUE(sys_write_entire_file(path, b.data, b.len - 1));
    EXPECT_TRUE(!c_ply_read(path, &m));
    EXPECT_TRUE(!m.p && !m.tri_indices && !m.quad_indices);
    c_triquad_free(&m);
    (void)sys_unlink(path);
    bbuf_free(&b);
}

#ifndef STUB_GZIP
static void test_gzip_ply_members(void) {
    const char *header =
        "ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\n"
        "property float z\nelement face 1\nproperty list uchar int vertex_ind";
    const char *body = "ices\nend_header\n0 0 0\n2 0 0\n0 3 0\n3 0 1 2\n";
    u8 buf[512];
    usize n = 0;
    bool ok = append_gzip_member(buf, sizeof(buf), &n, header, 6) &&
              append_gzip_member(buf, sizeof(buf), &n, "", 6) &&
              append_gzip_member(buf, sizeof(buf), &n, body, 0) &&
              append_gzip_member(buf, sizeof(buf), &n, "", 6);
    EXPECT_TRUE(ok);
    if (!ok) return;
    char name[80], path[128];
    c_snprintf(name, sizeof(name), "members-%llu.ply.gz", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    EXPECT_TRUE(sys_write_entire_file(path, buf, n));
    CTriQuadMesh mesh = {};
    EXPECT_TRUE(c_ply_read(path, &mesh));
    EXPECT_TRUE(mesh.n_verts == 3 && mesh.n_tris == 1 && mesh.n_quads == 0);
    EXPECT_TRUE(mesh.p && mesh.p[3] == 2 && mesh.p[7] == 3);
    const i32 indices[] = { 0, 1, 2 };
    EXPECT_TRUE(mesh.tri_indices && memcmp(mesh.tri_indices, indices, sizeof(indices)) == 0);
    c_triquad_free(&mesh);

    /* Even the empty member after a complete mesh must have a valid trailer. */
    buf[n - 4] ^= 1;
    EXPECT_TRUE(sys_write_entire_file(path, buf, n));
    EXPECT_TRUE(!c_ply_read(path, &mesh));
    EXPECT_TRUE(!mesh.p && !mesh.tri_indices && mesh.n_verts == 0 && mesh.n_tris == 0);
    c_triquad_free(&mesh);
    (void)sys_unlink(path);
}
#endif

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    (void)argc; (void)argv;     f64 t0 = sys_time_sec();
    c_printf("=== c23 Zero-CRT PLY & NanoVDB Codec Tests ===\n");
#ifndef STUB_GZIP
    TEST_RUN(gzip_ply_members);
#endif
    TEST_RUN(ply_mixed_thirteen_byte_average);
    TEST_RUN(ply_parallel_triangles_and_invalid_tail);
    TEST_RUN(ply_ascii_precision);
    TEST_RUN(ply_ascii_mixed_556);
    TEST_RUN(ply_binary_le_and_be);
    TEST_RUN(ply_convert_normals_roundtrip);
    TEST_RUN(ply_normal_rounding);
    TEST_RUN(ply_normal_order);
    TEST_RUN(ply_displace_dfs_and_bfs);
    TEST_RUN(ply_displacement_order);
#ifdef PBRT_FLOAT_AS_DOUBLE
    TEST_RUN(ply_displace_fp64_precision);
#endif
    TEST_RUN(ply_real_files);
    TEST_RUN(nanovdb_synthetic_types);
    TEST_RUN(nanovdb_signed_stencil);
    TEST_RUN(nanovdb_stencil_precision);
    TEST_RUN(nanovdb_inactive_majorants);
    TEST_RUN(nanovdb_majorant_8corner);
#ifndef STUB_GZIP
    TEST_RUN(nanovdb_real_production);
#endif
    f64 dt = sys_time_sec() - t0;
    c_printf("Summary: %d passed, %d failed (%.4fs, Peak RSS %.2f MB)\n",
             g_test_passed, g_test_failed, dt, sys_peak_rss_mb());
    return g_test_failed == 0 ? 0 : 1;
}
