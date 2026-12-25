// c/src/apps/plytool_main.c — Zero-CRT C23 port of pbrt-v4 plytool.
// Subcommands: help, cat, info, displace, split (including #556 mixed tri+quad & face_indices),
// plus triangulate, normals, and convert.

#include "codec/codec.h"
#include "core/vecmath.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"
#include "sys/types.h"

// ============================================================================
// Buffered Output Helper (64 KiB staging buffer)
// ============================================================================

typedef struct {
    i32   fd;
    char *data;
    usize len;
    usize cap;
    bool  err;
} OutBuf;

static bool ob_init(OutBuf *ob, i32 fd, usize cap) {
    ob->fd   = fd;
    ob->data = (char *)sys_alloc(cap);
    ob->len  = 0;
    ob->cap  = ob->data ? cap : 0;
    ob->err  = (ob->data == nullptr);
    return !ob->err;
}

static bool ob_flush(OutBuf *ob) {
    if (ob->len == 0)
        return !ob->err;
    if (!sys_write_all(ob->fd, ob->data, ob->len))
        ob->err = true;
    ob->len = 0;
    return !ob->err;
}

static void ob_free(OutBuf *ob) {
    sys_free(ob->data);
    ob->data = nullptr;
    ob->len  = 0;
    ob->cap  = 0;
}

static void ob_push_bytes(OutBuf *ob, const char *s, usize n) {
    if (ob->err || n == 0)
        return;
    if (n <= ob->cap - ob->len) {
        memcpy(ob->data + ob->len, s, n);
        ob->len += n;
        return;
    }
    ob_flush(ob);
    if (ob->err)
        return;
    if (n >= ob->cap) {
        if (!sys_write_all(ob->fd, s, n))
            ob->err = true;
        return;
    }
    memcpy(ob->data, s, n);
    ob->len = n;
}

PBRT_INLINE void ob_push_char(OutBuf *ob, char c) {
    if (ob->err)
        return;
    if (PBRT_UNLIKELY(ob->len == ob->cap)) {
        ob_flush(ob);
        if (ob->err)
            return;
    }
    ob->data[ob->len++] = c;
}

PBRT_INLINE void ob_push_cstr(OutBuf *ob, const char *s) {
    ob_push_bytes(ob, s, strlen(s));
}

static void ob_push_i64(OutBuf *ob, i64 v) {
    char tmp[32];
    usize n = 0;
    u64 uv;
    if (v < 0) {
        ob_push_char(ob, '-');
        uv = (u64)(-(v + 1)) + 1ull;
    } else {
        uv = (u64)v;
    }
    if (uv == 0) {
        tmp[n++] = '0';
    } else {
        while (uv > 0) {
            tmp[n++] = (char)('0' + (uv % 10ull));
            uv /= 10ull;
        }
    }
    for (usize i = n; i-- > 0;)
        ob_push_char(ob, tmp[i]);
}

// ============================================================================
// Exact Shortest Round-Trip Float Formatter (matches pbrt-v4 FloatToString)
// ============================================================================

static const f64 g_pow10_d[23] = {
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
};

static const i64 g_pow10_i[10] = {
    1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000
};

static f64 mul_pow10_d(f64 x, i32 p) {
    if (p == 0)
        return x;
    if (p > 0) {
        while (p > 22) {
            x *= 1e22;
            p -= 22;
        }
        return x * g_pow10_d[p];
    }
    i32 np = -p;
    while (np > 22) {
        x /= 1e22;
        np -= 22;
    }
    return x / g_pow10_d[np];
}

static void ob_push_f32_compact(OutBuf *ob, f32 v) {
    u32 bits  = f32_to_u32(v);
    bool neg  = (bits >> 31) != 0;
    u32 abs_b = bits & 0x7FFFFFFFu;
    u32 exp_b = abs_b >> 23;

    if (exp_b == 255u) {
        if ((abs_b & 0x7FFFFFu) != 0)
            ob_push_cstr(ob, "NaN");
        else
            ob_push_cstr(ob, neg ? "-Inf" : "Inf");
        return;
    }
    if (abs_b == 0) {
        ob_push_cstr(ob, neg ? "-0" : "0");
        return;
    }

    f32 abs_f = u32_to_f32(abs_b);
    f64 d     = (f64)abs_f;
    i32 e10   = 0;
    static const i32 steps[6] = { 32, 16, 8, 4, 2, 1 };
    if (d >= 10.0) {
        for (i32 i = 0; i < 6; ++i) {
            i32 cand = e10 + steps[i];
            if (d >= mul_pow10_d(1.0, cand))
                e10 = cand;
        }
    } else if (d < 1.0) {
        for (i32 i = 0; i < 6; ++i) {
            i32 cand = e10 - steps[i];
            if (d < mul_pow10_d(1.0, cand + 1))
                e10 = cand;
        }
    }
    while (d >= mul_pow10_d(1.0, e10 + 1))
        ++e10;
    while (d < mul_pow10_d(1.0, e10))
        --e10;

    i64 best_m  = 0;
    i32 best_ep = e10;
    bool found  = false;
    i64 m0_last = 0;

    for (i32 k = 1; k <= 9; ++k) {
        i32 p = e10 - (k - 1);
        f64 scaled = mul_pow10_d(d, -p);
        i64 m0 = (i64)c_floor(scaled + 0.5);
        m0_last = m0;
        i64 p10k   = g_pow10_i[k];
        i64 p10km1 = g_pow10_i[k - 1];

        f64 best_err = DBL_MAX;
        i64 best_odd = 2;
        static const i64 dm[3] = { 0, -1, 1 };
        for (i32 j = 0; j < 3; ++j) {
            i64 m_raw = m0 + dm[j];
            if (m_raw <= 0)
                continue;
            i64 m_cur   = m_raw;
            i32 ep_cur  = e10;
            i32 peff    = p;
            if (m_raw >= p10k) {
                m_cur  = m_raw / 10;
                ep_cur = e10 + 1;
                peff   = p + 1;
            } else if (m_raw < p10km1) {
                continue;
            }
            f64 cand_d = mul_pow10_d((f64)m_cur, peff);
            f32 cand_f = (f32)cand_d;
            if (f32_to_u32(cand_f) != abs_b)
                continue;
            f64 err = c_fabs(cand_d - d);
            i64 odd = m_cur & 1;
            if (!found || err < best_err || (err == best_err && odd < best_odd)) {
                found    = true;
                best_err = err;
                best_odd = odd;
                best_m   = m_cur;
                best_ep  = ep_cur;
            }
        }
        if (found)
            break;
    }

    i64 tm = found ? best_m : m0_last;
    i32 ep = found ? best_ep : e10;
    while (tm >= 10 && (tm % 10) == 0)
        tm /= 10;

    char rev[16], digs[16];
    i32 nd = 0;
    do {
        rev[nd++] = (char)('0' + (tm % 10));
        tm /= 10;
    } while (tm > 0);
    for (i32 i = 0; i < nd; ++i)
        digs[i] = rev[nd - 1 - i];

    if (neg)
        ob_push_char(ob, '-');

    if (ep >= -6 && ep <= 8) {
        if (ep >= nd - 1) {
            ob_push_bytes(ob, digs, (usize)nd);
            for (i32 i = 0; i < ep - (nd - 1); ++i)
                ob_push_char(ob, '0');
        } else if (ep >= 0) {
            i32 n_pre = ep + 1;
            ob_push_bytes(ob, digs, (usize)n_pre);
            ob_push_char(ob, '.');
            ob_push_bytes(ob, digs + n_pre, (usize)(nd - n_pre));
        } else {
            ob_push_cstr(ob, "0.");
            for (i32 i = 0; i < -ep - 1; ++i)
                ob_push_char(ob, '0');
            ob_push_bytes(ob, digs, (usize)nd);
        }
    } else {
        ob_push_char(ob, digs[0]);
        if (nd > 1) {
            ob_push_char(ob, '.');
            ob_push_bytes(ob, digs + 1, (usize)(nd - 1));
        }
        ob_push_char(ob, 'e');
        ob_push_i64(ob, (i64)ep);
    }
}

// ============================================================================
// CLI Option Matching (exact pbrt-v4 ParseArg semantics)
// ============================================================================

static char lower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

// Match option with value: returns 1=matched, 0=no match, -1=missing value, -2=empty value.
static i32 match_opt(int argc, char **argv, int *idx, const char *name, const char **out_val) {
    const char *arg = argv[*idx];
    if (arg[0] != '-')
        return 0;
    const char *body = (arg[1] == '-') ? (arg + 2) : (arg + 1);

    usize ai = 0, ni = 0;
    for (;;) {
        while (body[ai] == '-' || body[ai] == '_') ++ai;
        while (name[ni] == '-' || name[ni] == '_') ++ni;
        if (name[ni] == '\0')
            break;
        if (body[ai] == '\0' || body[ai] == '=')
            return 0;
        if (lower_ascii(body[ai]) != lower_ascii(name[ni]))
            return 0;
        ++ai;
        ++ni;
    }

    if (body[ai] == '=') {
        const char *vp = body + ai + 1;
        if (vp[0] == '\0')
            return -2;
        *out_val = vp;
        return 1;
    }
    if (body[ai] != '\0')
        return 0;
    if (*idx + 1 >= argc)
        return -1;
    ++(*idx);
    const char *nv = argv[*idx];
    if (nv[0] == '\0')
        return -2;
    *out_val = nv;
    return 1;
}

// Match boolean flag (no value): returns true if matched.
static bool match_flag(const char *arg, const char *name) {
    if (arg[0] != '-')
        return false;
    const char *body = (arg[1] == '-') ? (arg + 2) : (arg + 1);
    usize ai = 0, ni = 0;
    for (;;) {
        while (body[ai] == '-' || body[ai] == '_') ++ai;
        while (name[ni] == '-' || name[ni] == '_') ++ni;
        if (name[ni] == '\0')
            return body[ai] == '\0';
        if (body[ai] == '\0')
            return false;
        if (lower_ascii(body[ai]) != lower_ascii(name[ni]))
            return false;
        ++ai;
        ++ni;
    }
}

static bool parse_i32_strict(const char *s, i32 *out) {
    const char *ep = nullptr;
    i64 v = c_strtoll(s, &ep, 10);
    if (!ep || ep == s || *ep != '\0' || v < INT32_MIN || v > INT32_MAX)
        return false;
    *out = (i32)v;
    return true;
}

static bool parse_float_strict(const char *s, Float *out) {
    const char *ep = nullptr;
    f64 d = c_strtod(s, &ep);
    if (!ep || ep == s || *ep != '\0' || !c_isfinite(d))
        return false;
    Float f = (Float)d;
    if (!cf_isfinite(f))
        return false;
    *out = f;
    return true;
}

static void ob_push_float_compact(OutBuf *ob, Float v) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    if (c_isnan(v)) {
        ob_push_cstr(ob, "NaN");
        return;
    }
    if (c_isinf(v)) {
        ob_push_cstr(ob, v < 0.0 ? "-Inf" : "Inf");
        return;
    }
    char tmp[64];
    c_snprintf(tmp, sizeof(tmp), "%.17g", (f64)v);
    ob_push_cstr(ob, tmp);
#else
    ob_push_f32_compact(ob, v);
#endif
}

// ============================================================================
// Help & Usage
// ============================================================================

static const char g_help_main[] =
    "plytool provides a number of operations on PLY meshes.\n"
    "\n"
    "usage: plytool <command> [options]\n"
    "\n"
    "where <command> is:\n"
    "\n"
    "cat: Print a text representation of the mesh.\n"
    "\n"
    "displace: Apply displacement mapping to a mesh.\n"
    "\n"
    "info: Print general information about the mesh.\n"
    "\n"
    "split: Split the mesh into multiple PLY files.\n"
    "\n"
    "\"plytool help <command>\" provides detailed information about <command>.\n";

static const char g_help_cat[] = "usage: plytool cat <filename>\n";
static const char g_help_info[] = "usage: plytool info <filename...>\n";

static const char g_help_displace[] =
    "usage: plytool displace [options] <filename>\n"
    "\n"
    "options:\n"
    "  --scale <s>       Scale to apply to displacement value in image.\n"
    "                    (Default: 1)\n"
    "  --uvscale <s>     Scale to apply to uv texture coordinates in image.\n"
    "                    (Default: 1)\n"
    "  --edge-length <s> Maximum length of an edge in the undisplaced mesh.\n"
    "                    (Default: 1)\n"
    "  --max-levels <n>  Optional maximum subdivision depth cap.\n"
    "  --image <name>    Filename for image used to define displacements.\n"
    "  --outfile <name>  Filename name for emitted PLY file.\n";

static const char g_help_split[] =
    "usage: plytool split [options] <filename>\n"
    "\n"
    "options:\n"
    "  --maxfaces <n>    Maximum number of faces in an output PLY file.\n"
    "                    (Default: 1000000)\n"
    "  --by-face-index   Split mesh by distinct face_indices values.\n"
    "  --outbase <name>  Base name for emitted PLY files.  Consecutive numbers\n"
    "                    and a \".ply\" suffix will be appended to <name>.\n"
    "                    (Default: based on <source.ply>.)\n";

static const char g_help_triangulate[] =
    "usage: plytool triangulate [--outfile <out.ply>] <filename>\n";
static const char g_help_normals[] =
    "usage: plytool normals [--outfile <out.ply>] <filename>\n";
static const char g_help_convert[] =
    "usage: plytool convert [--triangulate] [--normals] --outfile <out.ply> <filename>\n";

PBRT_NORETURN static void usage_err(const char *a, const char *b) {
    c_eprintf("plytool: ");
    if (a) c_eprintf("%s", a);
    if (b) c_eprintf("%s", b);
    c_eprintf("\n\n");
    c_printf("%s", g_help_main);
    sys_exit_group(1);
}

// ============================================================================
// Subcommand: help
// ============================================================================

static int cmd_help(int argc, char **argv) {
    if (argc <= 2) {
        c_printf("%s", g_help_main);
        return 0;
    }
    for (int i = 2; i < argc; ++i) {
        const char *cmd = argv[i];
        if (c_streq(cmd, "cat"))              c_printf("%s", g_help_cat);
        else if (c_streq(cmd, "info"))        c_printf("%s", g_help_info);
        else if (c_streq(cmd, "displace"))    c_printf("%s", g_help_displace);
        else if (c_streq(cmd, "split"))       c_printf("%s", g_help_split);
        else if (c_streq(cmd, "triangulate")) c_printf("%s", g_help_triangulate);
        else if (c_streq(cmd, "normals"))     c_printf("%s", g_help_normals);
        else if (c_streq(cmd, "convert"))     c_printf("%s", g_help_convert);
        else                                  usage_err(cmd, ": command unknown");
    }
    return 0;
}

// ============================================================================
// Subcommand: cat
// ============================================================================

static int cmd_cat(int argc, char **argv) {
    if (argc <= 2)
        usage_err("must specify PLY filename.", nullptr);
    if (argc > 3)
        usage_err(argv[3], ": unexpected argument");

    const char *fname = argv[2];
    CTriQuadMesh mesh = {};
    if (!c_ply_read(fname, &mesh)) {
        c_eprintf("%s: unable to read PLY file\n", fname);
        return 1;
    }

    OutBuf ob;
    if (!ob_init(&ob, 1, 65536)) {
        c_triquad_free(&mesh);
        c_eprintf("plytool: out of memory\n");
        return 1;
    }

    for (i32 i = 0; i < mesh.n_tris; ++i) {
        ob_push_cstr(&ob, "Triangle: ");
        ob_push_i64(&ob, mesh.tri_indices[3 * i + 0]);
        ob_push_char(&ob, ' ');
        ob_push_i64(&ob, mesh.tri_indices[3 * i + 1]);
        ob_push_char(&ob, ' ');
        ob_push_i64(&ob, mesh.tri_indices[3 * i + 2]);
        ob_push_char(&ob, '\n');
    }
    for (i32 i = 0; i < mesh.n_quads; ++i) {
        ob_push_cstr(&ob, "Quad: ");
        ob_push_i64(&ob, mesh.quad_indices[4 * i + 0]);
        ob_push_char(&ob, ' ');
        ob_push_i64(&ob, mesh.quad_indices[4 * i + 1]);
        ob_push_char(&ob, ' ');
        ob_push_i64(&ob, mesh.quad_indices[4 * i + 2]);
        ob_push_char(&ob, ' ');
        ob_push_i64(&ob, mesh.quad_indices[4 * i + 3]);
        ob_push_char(&ob, '\n');
    }
    for (i32 i = 0; i < mesh.n_verts; ++i) {
        ob_push_cstr(&ob, "Vertex position ");
        ob_push_i64(&ob, i);
        ob_push_cstr(&ob, ": [ ");
        ob_push_float_compact(&ob, mesh.p[3 * i + 0]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, mesh.p[3 * i + 1]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, mesh.p[3 * i + 2]);
        ob_push_cstr(&ob, " ]\n");
    }
    if (mesh.n) {
        for (i32 i = 0; i < mesh.n_verts; ++i) {
            ob_push_cstr(&ob, "Vertex normal ");
            ob_push_i64(&ob, i);
            ob_push_cstr(&ob, ": [ ");
            ob_push_float_compact(&ob, mesh.n[3 * i + 0]);
            ob_push_cstr(&ob, ", ");
            ob_push_float_compact(&ob, mesh.n[3 * i + 1]);
            ob_push_cstr(&ob, ", ");
            ob_push_float_compact(&ob, mesh.n[3 * i + 2]);
            ob_push_cstr(&ob, " ]\n");
        }
    }
    if (mesh.uv) {
        for (i32 i = 0; i < mesh.n_verts; ++i) {
            ob_push_cstr(&ob, "Vertex uv ");
            ob_push_i64(&ob, i);
            ob_push_cstr(&ob, ": [ ");
            ob_push_float_compact(&ob, mesh.uv[2 * i + 0]);
            ob_push_cstr(&ob, ", ");
            ob_push_float_compact(&ob, mesh.uv[2 * i + 1]);
            ob_push_cstr(&ob, " ]\n");
        }
    }

    bool ok = ob_flush(&ob);
    ob_free(&ob);
    c_triquad_free(&mesh);
    return ok ? 0 : 1;
}

// ============================================================================
// Subcommand: info
// ============================================================================

static int cmd_info(int argc, char **argv) {
    OutBuf ob;
    if (!ob_init(&ob, 1, 65536)) {
        c_eprintf("plytool: out of memory\n");
        return 1;
    }

    for (int fi = 2; fi < argc; ++fi) {
        const char *fname = argv[fi];
        CTriQuadMesh mesh = {};
        if (!c_ply_read(fname, &mesh)) {
            ob_flush(&ob);
            ob_free(&ob);
            c_eprintf("%s: unable to read PLY file\n", fname);
            return 1;
        }

        i32 n_n  = mesh.n  ? mesh.n_verts : 0;
        i32 n_uv = mesh.uv ? mesh.n_verts : 0;
        i32 n_fi = (mesh.tri_face_indices ? mesh.n_tris : 0) +
                   (mesh.quad_face_indices ? mesh.n_quads : 0);

        ob_push_cstr(&ob, fname);
        ob_push_cstr(&ob, ":\n");
        ob_push_cstr(&ob, "\tTriangles: ");
        ob_push_i64(&ob, mesh.n_tris);
        ob_push_char(&ob, '\n');
        ob_push_cstr(&ob, "\tQuads: ");
        ob_push_i64(&ob, mesh.n_quads);
        ob_push_char(&ob, '\n');
        ob_push_cstr(&ob, "\tVertex positions: ");
        ob_push_i64(&ob, mesh.n_verts);
        ob_push_char(&ob, '\n');
        ob_push_cstr(&ob, "\tVertex normals: ");
        ob_push_i64(&ob, n_n);
        ob_push_char(&ob, '\n');
        ob_push_cstr(&ob, "\tVertex uvs: ");
        ob_push_i64(&ob, n_uv);
        ob_push_char(&ob, '\n');
        ob_push_cstr(&ob, "\tFace indices: ");
        ob_push_i64(&ob, n_fi);
        ob_push_char(&ob, '\n');

        usize u_sz = mesh.n_verts > 0 ? (usize)mesh.n_verts : 1u;
        u8 *used = (u8 *)sys_alloc_zero(u_sz);
        if (!used) {
            ob_free(&ob);
            c_triquad_free(&mesh);
            c_eprintf("plytool: out of memory\n");
            return 1;
        }
        for (i32 i = 0; i < mesh.n_tris * 3; ++i)
            used[mesh.tri_indices[i]] = 1;
        for (i32 i = 0; i < mesh.n_quads * 4; ++i)
            used[mesh.quad_indices[i]] = 1;
        for (i32 i = 0; i < mesh.n_verts; ++i) {
            if (!used[i]) {
                ob_push_cstr(&ob, "Notice: vertex ");
                ob_push_i64(&ob, i);
                ob_push_cstr(&ob, " is not used.\n");
            }
        }
        sys_free(used);

        Float bmin[3] = { PBRT_INF, PBRT_INF, PBRT_INF };
        Float bmax[3] = { -PBRT_INF, -PBRT_INF, -PBRT_INF };
        for (i32 i = 0; i < mesh.n_verts; ++i) {
            Float px = mesh.p[3 * i + 0];
            Float py = mesh.p[3 * i + 1];
            Float pz = mesh.p[3 * i + 2];
            if (px < bmin[0]) bmin[0] = px;
            if (py < bmin[1]) bmin[1] = py;
            if (pz < bmin[2]) bmin[2] = pz;
            if (px > bmax[0]) bmax[0] = px;
            if (py > bmax[1]) bmax[1] = py;
            if (pz > bmax[2]) bmax[2] = pz;
        }

        ob_push_cstr(&ob, "\tBounding box: [ [ ");
        ob_push_float_compact(&ob, bmin[0]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, bmin[1]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, bmin[2]);
        ob_push_cstr(&ob, " ] - [ ");
        ob_push_float_compact(&ob, bmax[0]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, bmax[1]);
        ob_push_cstr(&ob, ", ");
        ob_push_float_compact(&ob, bmax[2]);
        ob_push_cstr(&ob, " ] ]\n");

        ob_flush(&ob);
        c_triquad_free(&mesh);
    }

    bool ok = !ob.err;
    ob_free(&ob);
    return ok ? 0 : 1;
}

// ============================================================================
// Subcommand: displace
// ============================================================================

typedef struct {
    const CImage *img;
    Float         scale;
    Float         uv_scale;
} DispImgCtx;

typedef struct {
    Float        *p;
    const Float  *n;
    const Float  *uv;
    const CImage *img;
    Float         scale;
    Float         uv_scale;
} DispParCtx;

static void disp_eval_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    const DispParCtx *c = (const DispParCtx *)raw;
    const CImage *img = c->img;
    i32 w   = img->width;
    i32 h   = img->height;
    i32 nch = img->n_channels;
    Float inv_nch = PBRT_F(1.0) / (Float)nch;
    const f32 *pix = img->pixels_f32;
    Float scale    = c->scale;
    Float uv_scale = c->uv_scale;

    for (i64 i = s; i < e; ++i) {
        Float su = uv_scale * c->uv[2 * i + 0];
        Float sv = PBRT_F(1.0) - uv_scale * c->uv[2 * i + 1];

        Float x  = su * (Float)w - PBRT_F(0.5);
        Float y  = sv * (Float)h - PBRT_F(0.5);
        Float fx = cf_floor(x);
        Float fy = cf_floor(y);
        if (!cf_isfinite(fx) || !cf_isfinite(fy))
            continue;
        Float dx = x - fx;
        Float dy = y - fy;
        i32 x0 = (cf_fabs(fx) < PBRT_F(1e9)) ? (i32)fx : (i32)c_fmod((f64)fx, (f64)w);
        i32 y0 = (cf_fabs(fy) < PBRT_F(1e9)) ? (i32)fy : (i32)c_fmod((f64)fy, (f64)h);

        i32 rx0 = pbrt_mod(x0, w);
        i32 rx1 = pbrt_mod(x0 + 1, w);
        i32 ry0 = pbrt_mod(y0, h);
        i32 ry1 = pbrt_mod(y0 + 1, h);

        Float w00 = (PBRT_F(1.0) - dx) * (PBRT_F(1.0) - dy);
        Float w10 = dx * (PBRT_F(1.0) - dy);
        Float w01 = (PBRT_F(1.0) - dx) * dy;
        Float w11 = dx * dy;

        const f32 *p00 = pix + ((usize)ry0 * (usize)w + (usize)rx0) * (usize)nch;
        const f32 *p10 = pix + ((usize)ry0 * (usize)w + (usize)rx1) * (usize)nch;
        const f32 *p01 = pix + ((usize)ry1 * (usize)w + (usize)rx0) * (usize)nch;
        const f32 *p11 = pix + ((usize)ry1 * (usize)w + (usize)rx1) * (usize)nch;

        Float acc = PBRT_F(0.0);
        for (i32 ch = 0; ch < nch; ++ch) {
            acc += w00 * (Float)p00[ch] + w10 * (Float)p10[ch] +
                   w01 * (Float)p01[ch] + w11 * (Float)p11[ch];
        }
        Float ds = acc * inv_nch * scale;
        c->p[3 * i + 0] += ds * c->n[3 * i + 0];
        c->p[3 * i + 1] += ds * c->n[3 * i + 1];
        c->p[3 * i + 2] += ds * c->n[3 * i + 2];
    }
}

static void disp_eval_cb(Float *p, const Float *n, const Float *uv, i32 n_verts, void *ctx) {
    const DispImgCtx *dc = (const DispImgCtx *)ctx;
    DispParCtx pctx = { p, n, uv, dc->img, dc->scale, dc->uv_scale };
    if (n_verts >= 256 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, n_verts, 64, disp_eval_worker, &pctx);
    else
        disp_eval_worker(0, n_verts, 0, &pctx);
}

static Float edge_dist_3(const Float *p, i32 a, i32 b) {
    Float dx = p[3 * a + 0] - p[3 * b + 0];
    Float dy = p[3 * a + 1] - p[3 * b + 1];
    Float dz = p[3 * a + 2] - p[3 * b + 2];
    return cf_sqrt(dx * dx + dy * dy + dz * dz);
}

static int cmd_displace(int argc, char **argv) {
    const char *fname   = nullptr;
    const char *img_fn  = nullptr;
    const char *out_fn  = nullptr;
    Float scale         = PBRT_F(1.0);
    Float uv_scale      = PBRT_F(1.0);
    Float edge_len      = PBRT_F(1.0);
    i32 max_levels      = -1;

    for (int i = 2; i < argc; ++i) {
        const char *val = nullptr;
        i32 m;

        m = match_opt(argc, argv, &i, "scale", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) {
            if (!parse_float_strict(val, &scale))
                usage_err("invalid numeric parameter", nullptr);
            continue;
        }

        m = match_opt(argc, argv, &i, "uvscale", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) {
            if (!parse_float_strict(val, &uv_scale))
                usage_err("invalid numeric parameter", nullptr);
            continue;
        }

        m = match_opt(argc, argv, &i, "edge-length", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) {
            if (!parse_float_strict(val, &edge_len))
                usage_err("invalid numeric parameter", nullptr);
            if (!(edge_len > PBRT_F(0.0) && cf_isfinite(edge_len)))
                usage_err("--edge-length must be positive", nullptr);
            continue;
        }

        m = match_opt(argc, argv, &i, "max-levels", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) {
            if (!parse_i32_strict(val, &max_levels) || max_levels < 0)
                usage_err("invalid numeric parameter", nullptr);
            continue;
        }

        m = match_opt(argc, argv, &i, "image", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) { img_fn = val; continue; }

        m = match_opt(argc, argv, &i, "outfile", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) { out_fn = val; continue; }

        if (argv[i][0] == '-')
            usage_err(argv[i], ": unknown option");
        if (!fname)
            fname = argv[i];
        else
            usage_err(argv[i], ": unexpected argument");
    }

    if (!fname)  usage_err("must specify source PLY filename.", nullptr);
    if (!out_fn) usage_err("must specify output PLY filename.", nullptr);
    if (!img_fn) usage_err("must specify image displacement map.", nullptr);

    CTriQuadMesh mesh = {};
    if (!c_ply_read(fname, &mesh)) {
        c_eprintf("%s: unable to read PLY file\n", fname);
        return 1;
    }

    CImage img = {};
    if (!c_image_read(img_fn, CIMG_ENC_AUTO, 0.0f, &img) || !img.pixels_f32 ||
        img.width <= 0 || img.height <= 0 || img.n_channels <= 0) {
        c_triquad_free(&mesh);
        c_image_free(&img);
        c_eprintf("%s: unable to read image file\n", img_fn);
        return 1;
    }

    Float eff_edge_len = edge_len;
    if (max_levels == 0) {
        eff_edge_len = PBRT_INF;
    } else if (max_levels > 0 && max_levels < 32) {
        Float max_e = PBRT_F(0.0);
        for (i32 t = 0; t < mesh.n_tris; ++t) {
            i32 v0 = mesh.tri_indices[3 * t + 0];
            i32 v1 = mesh.tri_indices[3 * t + 1];
            i32 v2 = mesh.tri_indices[3 * t + 2];
            max_e = cf_max(max_e, edge_dist_3(mesh.p, v0, v1));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, v1, v2));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, v2, v0));
        }
        for (i32 q = 0; q < mesh.n_quads; ++q) {
            i32 q0 = mesh.quad_indices[4 * q + 0];
            i32 q1 = mesh.quad_indices[4 * q + 1];
            i32 q2 = mesh.quad_indices[4 * q + 2];
            i32 q3 = mesh.quad_indices[4 * q + 3];
            max_e = cf_max(max_e, edge_dist_3(mesh.p, q0, q1));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, q1, q3));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, q3, q2));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, q2, q0));
            max_e = cf_max(max_e, edge_dist_3(mesh.p, q0, q3));
        }
        Float floor_len = max_e * cf_pow(PBRT_F(0.5), PBRT_F(0.5) * (Float)max_levels);
        if (floor_len > eff_edge_len)
            eff_edge_len = floor_len;
    }

    sys_parallel_init(0);
    DispImgCtx dctx = { &img, scale, uv_scale };
    CTriQuadMesh out_mesh = {};
    bool ok = c_triquad_displace(&mesh, nullptr, eff_edge_len, disp_eval_cb, &dctx, &out_mesh);
    sys_parallel_cleanup();

    c_image_free(&img);
    c_triquad_free(&mesh);
    if (!ok)
        return 1;

    bool wrote = c_ply_write(out_fn, &out_mesh);
    c_triquad_free(&out_mesh);
    if (!wrote) {
        c_eprintf("%s: unable to write PLY file\n", out_fn);
        return 1;
    }
    return 0;
}

// ============================================================================
// Subcommand: split (supports triangle, quad, mixed tri+quad & #556 face_indices)
// ============================================================================

static void sort_i32_heapsort(i32 *a, usize n) {
    if (n < 2)
        return;
    for (usize start = n / 2; start-- > 0;) {
        usize root = start;
        for (;;) {
            usize child = root * 2 + 1;
            if (child >= n) break;
            if (child + 1 < n && a[child] < a[child + 1]) ++child;
            if (a[root] < a[child]) {
                i32 tmp = a[root]; a[root] = a[child]; a[child] = tmp;
                root = child;
            } else {
                break;
            }
        }
    }
    for (usize end = n; --end > 0;) {
        i32 tmp = a[end]; a[end] = a[0]; a[0] = tmp;
        usize root = 0;
        for (;;) {
            usize child = root * 2 + 1;
            if (child >= end) break;
            if (child + 1 < end && a[child] < a[child + 1]) ++child;
            if (a[root] < a[child]) {
                i32 t2 = a[root]; a[root] = a[child]; a[child] = t2;
                root = child;
            } else {
                break;
            }
        }
    }
}

static char *strip_extension(const char *path) {
    usize len = strlen(path);
    usize cut = len;
    for (usize i = len; i-- > 0;) {
        if (path[i] == '.') { cut = i; break; }
        if (path[i] == '/' || path[i] == '\\') break;
    }
    return c_strndup(path, cut);
}

static bool write_submesh(const CTriQuadMesh *src, i32 *remap,
                          const i32 *tri_ids, i32 n_sub_tris,
                          const i32 *quad_ids, i32 n_sub_quads,
                          const char *out_path) {
    usize nv_src = (usize)src->n_verts;
    if (nv_src > 0)
        memset(remap, 0xFF, nv_src * sizeof(i32));

    usize max_refs = (usize)n_sub_tris * 3u + (usize)n_sub_quads * 4u;
    usize max_sv   = usize_min(nv_src, max_refs);
    if (max_sv == 0) max_sv = 1;

    CTriQuadMesh sub = {};
    sub.p = (Float *)sys_alloc(max_sv * 3u * sizeof(Float));
    if (!sub.p) goto oom;
    if (src->n) {
        sub.n = (Float *)sys_alloc(max_sv * 3u * sizeof(Float));
        if (!sub.n) goto oom;
    }
    if (src->uv) {
        sub.uv = (Float *)sys_alloc(max_sv * 2u * sizeof(Float));
        if (!sub.uv) goto oom;
    }
    if (n_sub_tris > 0) {
        sub.tri_indices = (i32 *)sys_alloc((usize)n_sub_tris * 3u * sizeof(i32));
        if (!sub.tri_indices) goto oom;
        if (src->tri_face_indices) {
            sub.tri_face_indices = (i32 *)sys_alloc((usize)n_sub_tris * sizeof(i32));
            if (!sub.tri_face_indices) goto oom;
        }
    }
    if (n_sub_quads > 0) {
        sub.quad_indices = (i32 *)sys_alloc((usize)n_sub_quads * 4u * sizeof(i32));
        if (!sub.quad_indices) goto oom;
        if (src->quad_face_indices) {
            sub.quad_face_indices = (i32 *)sys_alloc((usize)n_sub_quads * sizeof(i32));
            if (!sub.quad_face_indices) goto oom;
        }
    }

    i32 sub_nv = 0;
    for (i32 ti = 0; ti < n_sub_tris; ++ti) {
        i32 orig_t = tri_ids[ti];
        for (i32 k = 0; k < 3; ++k) {
            i32 ov = src->tri_indices[3 * orig_t + k];
            i32 mv = remap[ov];
            if (mv < 0) {
                mv = sub_nv++;
                remap[ov] = mv;
                memcpy(sub.p + (usize)mv * 3u, src->p + (usize)ov * 3u, 3u * sizeof(Float));
                if (sub.n)  memcpy(sub.n + (usize)mv * 3u, src->n + (usize)ov * 3u, 3u * sizeof(Float));
                if (sub.uv) memcpy(sub.uv + (usize)mv * 2u, src->uv + (usize)ov * 2u, 2u * sizeof(Float));
            }
            sub.tri_indices[3 * ti + k] = mv;
        }
        if (sub.tri_face_indices)
            sub.tri_face_indices[ti] = src->tri_face_indices[orig_t];
    }

    for (i32 qi = 0; qi < n_sub_quads; ++qi) {
        i32 orig_q = quad_ids[qi];
        for (i32 k = 0; k < 4; ++k) {
            i32 ov = src->quad_indices[4 * orig_q + k];
            i32 mv = remap[ov];
            if (mv < 0) {
                mv = sub_nv++;
                remap[ov] = mv;
                memcpy(sub.p + (usize)mv * 3u, src->p + (usize)ov * 3u, 3u * sizeof(Float));
                if (sub.n)  memcpy(sub.n + (usize)mv * 3u, src->n + (usize)ov * 3u, 3u * sizeof(Float));
                if (sub.uv) memcpy(sub.uv + (usize)mv * 2u, src->uv + (usize)ov * 2u, 2u * sizeof(Float));
            }
            sub.quad_indices[4 * qi + k] = mv;
        }
        if (sub.quad_face_indices)
            sub.quad_face_indices[qi] = src->quad_face_indices[orig_q];
    }

    sub.n_verts = sub_nv;
    sub.n_tris  = n_sub_tris;
    sub.n_quads = n_sub_quads;

    bool ok = c_ply_write(out_path, &sub);
    c_triquad_free(&sub);
    if (!ok) {
        c_eprintf("%s: unable to write PLY file\n", out_path);
        return false;
    }
    return true;

oom:
    c_triquad_free(&sub);
    c_eprintf("plytool: out of memory\n");
    return false;
}

static int cmd_split(int argc, char **argv) {
    const char *in_ply   = nullptr;
    const char *out_base = nullptr;
    i32 max_faces        = 1000000;
    bool maxfaces_set    = false;
    bool by_face_index   = false;

    for (int i = 2; i < argc; ++i) {
        const char *val = nullptr;
        i32 m;

        if (match_flag(argv[i], "by-face-index") || match_flag(argv[i], "by-face-indices") ||
            match_flag(argv[i], "face-indices")) {
            by_face_index = true;
            continue;
        }

        m = match_opt(argc, argv, &i, "maxfaces", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) {
            if (!parse_i32_strict(val, &max_faces))
                usage_err("invalid numeric parameter", nullptr);
            maxfaces_set = true;
            continue;
        }

        m = match_opt(argc, argv, &i, "outbase", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) { out_base = val; continue; }

        m = match_opt(argc, argv, &i, "outfile", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) { out_base = val; continue; }

        if (argv[i][0] == '-')
            usage_err(argv[i], ": unknown option");
        if (!in_ply)
            in_ply = argv[i];
        else
            usage_err(argv[i], ": unexpected argument");
    }

    if (!in_ply)
        usage_err("must specify source PLY filename.", nullptr);
    if (max_faces <= 0)
        usage_err("--maxfaces must be positive", nullptr);

    char *base_owned = nullptr;
    if (out_base) {
        if (c_ends_with(out_base, ".ply"))
            base_owned = c_strndup(out_base, strlen(out_base) - 4);
        else
            base_owned = c_strdup(out_base);
    } else {
        base_owned = strip_extension(in_ply);
    }
    if (!base_owned) {
        c_eprintf("plytool: out of memory\n");
        return 1;
    }

    CTriQuadMesh mesh = {};
    if (!c_ply_read(in_ply, &mesh)) {
        sys_free(base_owned);
        c_eprintf("%s: unable to read PLY file\n", in_ply);
        return 1;
    }

    bool has_fi = (mesh.tri_face_indices != nullptr || mesh.quad_face_indices != nullptr);
    i32 n_faces = mesh.n_tris + mesh.n_quads;

    i32 *remap = (i32 *)sys_alloc((mesh.n_verts > 0 ? (usize)mesh.n_verts : 1u) * sizeof(i32));
    if (!remap) {
        c_triquad_free(&mesh);
        sys_free(base_owned);
        c_eprintf("plytool: out of memory\n");
        return 1;
    }

    usize base_len = strlen(base_owned);
    char *path_buf = (char *)sys_alloc(base_len + 32);
    if (!path_buf) {
        sys_free(remap);
        c_triquad_free(&mesh);
        sys_free(base_owned);
        c_eprintf("plytool: out of memory\n");
        return 1;
    }

    // Mode 1: Split by distinct #556 face_indices (explicit --by-face-index, or auto when
    // mesh has face_indices and --maxfaces was not explicitly specified)
    if (by_face_index || (has_fi && !maxfaces_set)) {
        if (!has_fi) {
            c_eprintf("%s: mesh has no face_indices to split by.\n", in_ply);
            sys_free(path_buf);
            sys_free(remap);
            c_triquad_free(&mesh);
            sys_free(base_owned);
            return 1;
        }
        usize total_fi = (usize)(mesh.tri_face_indices ? mesh.n_tris : 0) +
                         (usize)(mesh.quad_face_indices ? mesh.n_quads : 0);
        i32 *all_fi = (i32 *)sys_alloc((total_fi > 0 ? total_fi : 1u) * sizeof(i32));
        if (!all_fi) {
            c_eprintf("plytool: out of memory\n");
            sys_free(path_buf);
            sys_free(remap);
            c_triquad_free(&mesh);
            sys_free(base_owned);
            return 1;
        }
        usize k = 0;
        if (mesh.tri_face_indices) {
            for (i32 i = 0; i < mesh.n_tris; ++i)
                all_fi[k++] = mesh.tri_face_indices[i];
        }
        if (mesh.quad_face_indices) {
            for (i32 i = 0; i < mesh.n_quads; ++i)
                all_fi[k++] = mesh.quad_face_indices[i];
        }
        sort_i32_heapsort(all_fi, k);
        usize n_groups = 0;
        for (usize i = 0; i < k; ++i) {
            if (n_groups == 0 || all_fi[i] != all_fi[n_groups - 1])
                all_fi[n_groups++] = all_fi[i];
        }

        if (n_groups > 1 || by_face_index) {
            c_eprintf("%s: mesh has %d faces across %zu face_indices groups and will be split into %zu meshes.\n",
                      in_ply, n_faces, n_groups, n_groups);
            i32 *tri_ids  = mesh.n_tris > 0  ? (i32 *)sys_alloc((usize)mesh.n_tris * sizeof(i32))  : nullptr;
            i32 *quad_ids = mesh.n_quads > 0 ? (i32 *)sys_alloc((usize)mesh.n_quads * sizeof(i32)) : nullptr;
            if ((mesh.n_tris > 0 && !tri_ids) || (mesh.n_quads > 0 && !quad_ids)) {
                c_eprintf("plytool: out of memory\n");
                sys_free(tri_ids);
                sys_free(quad_ids);
                sys_free(all_fi);
                sys_free(path_buf);
                sys_free(remap);
                c_triquad_free(&mesh);
                sys_free(base_owned);
                return 1;
            }
            bool ok = true;
            for (usize g = 0; g < n_groups; ++g) {
                i32 target = all_fi[g];
                i32 nt = 0, nq = 0;
                if (mesh.tri_face_indices) {
                    for (i32 i = 0; i < mesh.n_tris; ++i)
                        if (mesh.tri_face_indices[i] == target)
                            tri_ids[nt++] = i;
                }
                if (mesh.quad_face_indices) {
                    for (i32 i = 0; i < mesh.n_quads; ++i)
                        if (mesh.quad_face_indices[i] == target)
                            quad_ids[nq++] = i;
                }
                c_snprintf(path_buf, base_len + 32, "%s-%03zu.ply", base_owned, g);
                if (!write_submesh(&mesh, remap, tri_ids, nt, quad_ids, nq, path_buf)) {
                    ok = false;
                    break;
                }
            }
            sys_free(tri_ids);
            sys_free(quad_ids);
            sys_free(all_fi);
            sys_free(path_buf);
            sys_free(remap);
            c_triquad_free(&mesh);
            sys_free(base_owned);
            return ok ? 0 : 1;
        }
        sys_free(all_fi);
    }

    // Mode 2: Standard --maxfaces chunk split (supports tris, quads, mixed tri+quad, and #556 face_indices)
    if (n_faces <= max_faces) {
        c_eprintf("%s: mesh has %d faces and so has not been split up.\n", in_ply, n_faces);
        sys_free(path_buf);
        sys_free(remap);
        c_triquad_free(&mesh);
        sys_free(base_owned);
        return 0;
    }

    i32 n_meshes = (i32)(((i64)n_faces + (i64)max_faces - 1) / (i64)max_faces);
    c_eprintf("%s: mesh has %d faces and will be split into %d meshes.\n",
              in_ply, n_faces, n_meshes);

    i32 base_f = n_faces / n_meshes;
    i32 rem_f  = n_faces % n_meshes;
    i32 *tri_ids  = mesh.n_tris > 0  ? (i32 *)sys_alloc((usize)mesh.n_tris * sizeof(i32))  : nullptr;
    i32 *quad_ids = mesh.n_quads > 0 ? (i32 *)sys_alloc((usize)mesh.n_quads * sizeof(i32)) : nullptr;
    if ((mesh.n_tris > 0 && !tri_ids) || (mesh.n_quads > 0 && !quad_ids)) {
        c_eprintf("plytool: out of memory\n");
        sys_free(tri_ids);
        sys_free(quad_ids);
        sys_free(path_buf);
        sys_free(remap);
        c_triquad_free(&mesh);
        sys_free(base_owned);
        return 1;
    }

    bool ok = true;
    for (i32 mi = 0; mi < n_meshes; ++mi) {
        i32 first_f = mi * base_f + i32_min(mi, rem_f);
        i32 last_f  = first_f + base_f + (mi < rem_f ? 1 : 0);
        i32 nt = 0, nq = 0;
        for (i32 f = first_f; f < last_f; ++f) {
            if (f < mesh.n_tris)
                tri_ids[nt++] = f;
            else
                quad_ids[nq++] = f - mesh.n_tris;
        }
        c_snprintf(path_buf, base_len + 32, "%s-%03d.ply", base_owned, mi);
        if (!write_submesh(&mesh, remap, tri_ids, nt, quad_ids, nq, path_buf)) {
            ok = false;
            break;
        }
    }

    sys_free(tri_ids);
    sys_free(quad_ids);
    sys_free(path_buf);
    sys_free(remap);
    c_triquad_free(&mesh);
    sys_free(base_owned);
    return ok ? 0 : 1;
}

// ============================================================================
// Subcommands: triangulate, normals, convert
// ============================================================================

static int cmd_transform_mesh(int argc, char **argv, bool do_tri, bool do_norm, const char *suffix) {
    const char *in_ply  = nullptr;
    const char *out_ply = nullptr;

    for (int i = 2; i < argc; ++i) {
        const char *val = nullptr;
        if (match_flag(argv[i], "triangulate")) { do_tri  = true; continue; }
        if (match_flag(argv[i], "normals") || match_flag(argv[i], "compute-normals")) {
            do_norm = true;
            continue;
        }
        i32 m = match_opt(argc, argv, &i, "outfile", &val);
        if (m == -2) usage_err("invalid value for option", nullptr);
        if (m < 0)   usage_err("missing value for option", nullptr);
        if (m > 0) { out_ply = val; continue; }

        if (argv[i][0] == '-')
            usage_err(argv[i], ": unknown option");
        if (!in_ply)
            in_ply = argv[i];
        else if (!out_ply)
            out_ply = argv[i];
        else
            usage_err(argv[i], ": unexpected argument");
    }

    if (!in_ply)
        usage_err("must specify source PLY filename.", nullptr);

    char *out_owned = nullptr;
    if (!out_ply) {
        char *base = strip_extension(in_ply);
        if (!base) { c_eprintf("plytool: out of memory\n"); return 1; }
        usize need = strlen(base) + strlen(suffix) + 8;
        out_owned = (char *)sys_alloc(need);
        if (!out_owned) { sys_free(base); c_eprintf("plytool: out of memory\n"); return 1; }
        c_snprintf(out_owned, need, "%s%s.ply", base, suffix);
        sys_free(base);
        out_ply = out_owned;
    }

    CTriQuadMesh mesh = {};
    if (!c_ply_read(in_ply, &mesh)) {
        sys_free(out_owned);
        c_eprintf("%s: unable to read PLY file\n", in_ply);
        return 1;
    }

    if (do_tri)
        c_triquad_convert_to_only_triangles(&mesh);
    if (do_norm)
        c_triquad_compute_normals(&mesh);

    bool wrote = c_ply_write(out_ply, &mesh);
    c_triquad_free(&mesh);
    if (!wrote) {
        c_eprintf("%s: unable to write PLY file\n", out_ply);
        sys_free(out_owned);
        return 1;
    }
    sys_free(out_owned);
    return 0;
}

// ============================================================================
// Entrypoint
// ============================================================================

int c_main(int argc, char **argv) {
    if (argc < 2) {
        c_printf("%s", g_help_main);
        return 0;
    }

    const char *cmd = argv[1];
    if (c_streq(cmd, "help"))             return cmd_help(argc, argv);
    if (c_streq(cmd, "cat"))              return cmd_cat(argc, argv);
    if (c_streq(cmd, "info"))             return cmd_info(argc, argv);
    if (c_streq(cmd, "displace"))         return cmd_displace(argc, argv);
    if (c_streq(cmd, "split"))            return cmd_split(argc, argv);
    if (c_streq(cmd, "triangulate"))      return cmd_transform_mesh(argc, argv, true, false, "-tri");
    if (c_streq(cmd, "normals"))          return cmd_transform_mesh(argc, argv, false, true, "-normals");
    if (c_streq(cmd, "convert"))          return cmd_transform_mesh(argc, argv, false, false, "-out");

    usage_err(cmd, ": command unknown");
}
