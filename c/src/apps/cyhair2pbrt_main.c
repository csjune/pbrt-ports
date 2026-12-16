// c/src/apps/cyhair2pbrt_main.c — Zero-CRT C23 port of pbrt-v4 cyhair2pbrt.
// Converts Cem Yuksel CyHair (.hair) binary files to pbrt-v4 cubic Bezier Shape "curve" statements.

#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/types.h"

// ============================================================================
// Fast 64 KiB Buffered Output & Fixed-6 Formatter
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

static void ob_push_u64(OutBuf *ob, u64 v) {
    char tmp[24];
    usize n = 0;
    if (v == 0) {
        tmp[n++] = '0';
    } else {
        while (v > 0) {
            tmp[n++] = (char)('0' + (v % 10ull));
            v /= 10ull;
        }
    }
    for (usize i = n; i-- > 0;)
        ob_push_char(ob, tmp[i]);
}

static void ob_push_i64(OutBuf *ob, i64 v) {
    if (v < 0) {
        ob_push_char(ob, '-');
        ob_push_u64(ob, (u64)(-(v + 1)) + 1ull);
    } else {
        ob_push_u64(ob, (u64)v);
    }
}

static void ob_push_f64_fixed6(OutBuf *ob, f64 v) {
    if (PBRT_UNLIKELY(c_isnan(v))) {
        ob_push_cstr(ob, "NaN");
        return;
    }
    bool neg = (f64_to_u64(v) >> 63) != 0;
    f64 av   = c_fabs(v);
    if (PBRT_UNLIKELY(c_isinf(v))) {
        if (neg) ob_push_char(ob, '-');
        ob_push_cstr(ob, "Inf");
        return;
    }
    if (neg)
        ob_push_char(ob, '-');

    if (PBRT_LIKELY(av < 4503599627370496.0)) { // < 2^52
        f64 fl   = c_floor(av);
        f64 frac = av - fl;
        u64 fint = (u64)c_floor(frac * 1000000.0 + 0.5);
        u64 ip   = (u64)fl;
        if (PBRT_UNLIKELY(fint >= 1000000ull)) {
            fint -= 1000000ull;
            ++ip;
        }
        ob_push_u64(ob, ip);
        char fbuf[7];
        fbuf[0] = '.';
        for (i32 k = 6; k >= 1; --k) {
            fbuf[k] = (char)('0' + (fint % 10ull));
            fint /= 10ull;
        }
        ob_push_bytes(ob, fbuf, 7);
        return;
    }
    if (av < 1e19) {
        ob_push_u64(ob, (u64)av);
        ob_push_cstr(ob, ".000000");
        return;
    }
    if (av == 1e30) {
        ob_push_cstr(ob, "1000000000000000019884624838656.000000");
        return;
    }
    f64 sv = av;
    i32 nz = 0;
    while (sv >= 1e18) {
        sv /= 10.0;
        ++nz;
    }
    ob_push_u64(ob, (u64)sv);
    for (i32 i = 0; i < nz; ++i)
        ob_push_char(ob, '0');
    ob_push_cstr(ob, ".000000");
}

// ============================================================================
// Binary File Read Helper
// ============================================================================

static bool read_exact(i32 fd, void *buf, usize n) {
    u8 *p = (u8 *)buf;
    usize got = 0;
    while (got < n) {
        isize r = sys_read(fd, p + got, n - got);
        if (r < 0) {
            if (r == -EINTR) continue;
            return false;
        }
        if (r == 0)
            return false;
        got += (usize)r;
    }
    return true;
}

// ============================================================================
// CyHair Binary Format & Loader
// ============================================================================

typedef struct {
    char magic[4];
    u32  num_strands;
    u32  total_points;
    u32  flags;
    u32  default_segments;
    f32  default_thickness;
    f32  default_transparency;
    f32  default_color[3];
    char information[88];
} CyHairHeader;
static_assert(sizeof(CyHairHeader) == 128, "CyHairHeader must be 128 bytes");

typedef struct {
    u16 *segments;
    f32 *points;         // 3 * total_points
    f32 *thicknesses;    // total_points or nullptr
    f32 *transparencies; // total_points or nullptr
    f32 *colors;         // 3 * total_points or nullptr
    u64 *strand_offsets; // num_strands
    u32  flags;
    u32  num_strands;
    u32  total_points;
    i32  default_segments;
    f32  default_thickness;
} CyHair;

static void cyhair_free(CyHair *h) {
    sys_free(h->segments);
    sys_free(h->points);
    sys_free(h->thicknesses);
    sys_free(h->transparencies);
    sys_free(h->colors);
    sys_free(h->strand_offsets);
    memset(h, 0, sizeof(*h));
}

static bool cyhair_load(CyHair *h, const char *filename) {
    memset(h, 0, sizeof(*h));
    h->default_segments  = -1;
    h->default_thickness = 0.01f;

    i32 fd = sys_openat(AT_FDCWD, filename, O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0)
        return false;

    CyHairHeader hdr;
    if (!read_exact(fd, &hdr, sizeof(hdr))) {
        (void)sys_close(fd);
        return false;
    }
    if (memcmp(hdr.magic, "HAIR", 4) != 0) {
        (void)sys_close(fd);
        return false;
    }
    if ((i32)hdr.num_strands < 0) {
        (void)sys_close(fd);
        return false;
    }

    h->flags             = hdr.flags;
    h->num_strands       = hdr.num_strands;
    h->total_points      = hdr.total_points;
    h->default_segments  = (i32)hdr.default_segments;
    h->default_thickness = hdr.default_thickness;

    bool has_seg = (hdr.flags & 0x01u) != 0;
    bool has_pts = (hdr.flags & 0x02u) != 0;
    bool has_thk = (hdr.flags & 0x04u) != 0;
    bool has_trn = (hdr.flags & 0x08u) != 0;
    bool has_col = (hdr.flags & 0x10u) != 0;

    if (!has_pts) {
        c_printf("No point data in CyHair.\n");
        (void)sys_close(fd);
        return false;
    }
    if (h->default_segments < 1 && !has_seg) {
        c_printf("No valid segment information in CyHair.\n");
        (void)sys_close(fd);
        return false;
    }

    u64 ns = (u64)h->num_strands;
    u64 tp = (u64)h->total_points;

    if (has_seg) {
        usize bytes = (usize)(ns * 2ull);
        h->segments = (u16 *)sys_alloc_zero(bytes ? bytes : 2u);
        if (!h->segments || (bytes > 0 && !read_exact(fd, h->segments, bytes))) {
            c_printf("Failed to read CyHair segments data.\n");
            (void)sys_close(fd);
            return false;
        }
    }

    c_printf("[CyHair] Has points.\n");
    {
        usize bytes = (usize)(tp * 12ull);
        h->points = (f32 *)sys_alloc_zero(bytes ? bytes : 12u);
        if (!h->points || (bytes > 0 && !read_exact(fd, h->points, bytes))) {
            c_printf("Failed to read CyHair points data.\n");
            (void)sys_close(fd);
            return false;
        }
    }

    if (has_thk) {
        c_printf("[CyHair] Has thickness.\n");
        usize bytes = (usize)(tp * 4ull);
        h->thicknesses = (f32 *)sys_alloc_zero(bytes ? bytes : 4u);
        if (!h->thicknesses || (bytes > 0 && !read_exact(fd, h->thicknesses, bytes))) {
            c_printf("Failed to read CyHair thickness data.\n");
            (void)sys_close(fd);
            return false;
        }
    }

    if (has_trn) {
        c_printf("[CyHair] Has transparency.\n");
        usize bytes = (usize)(tp * 4ull);
        h->transparencies = (f32 *)sys_alloc_zero(bytes ? bytes : 4u);
        if (!h->transparencies || (bytes > 0 && !read_exact(fd, h->transparencies, bytes))) {
            c_printf("Failed to read CyHair transparencies data.\n");
            (void)sys_close(fd);
            return false;
        }
    }

    if (has_col) {
        c_printf("[CyHair] Has color.\n");
        usize bytes = (usize)(tp * 12ull);
        h->colors = (f32 *)sys_alloc_zero(bytes ? bytes : 12u);
        if (!h->colors || (bytes > 0 && !read_exact(fd, h->colors, bytes))) {
            c_printf("Failed to read CyHair colors data.\n");
            (void)sys_close(fd);
            return false;
        }
    }

    (void)sys_close(fd);

    if (ns == 0)
        return true;

    usize off_bytes = 0;
    if (ckd_mul(&off_bytes, (usize)ns, sizeof(u64)))
        return false;
    h->strand_offsets = (u64 *)sys_alloc_zero(off_bytes);
    if (!h->strand_offsets)
        return false;

    h->strand_offsets[0] = 0;
    for (u64 i = 1; i < ns; ++i) {
        u32 nseg = h->segments ? (u32)h->segments[i - 1] : (u32)h->default_segments;
        u64 prev = h->strand_offsets[i - 1];
        u64 cur  = prev + (u64)nseg + 1ull;
        if (cur < prev || cur > tp)
            return false;
        h->strand_offsets[i] = cur;
    }
    return true;
}

// ============================================================================
// Catmull-Rom to Cubic Bezier Conversion (Exact v4 / ll Matrices)
// ============================================================================

static const f32 g_toC2B[4][4] = {
    {  0.0f,        1.0f,        0.0f,        0.0f        },
    { -1.0f / 6.0f, 1.0f,        1.0f / 6.0f, 0.0f        },
    {  0.0f,        1.0f / 6.0f, 1.0f,       -1.0f / 6.0f },
    {  0.0f,        0.0f,        1.0f,        0.0f        },
};

static const f32 g_toC2B0[4][4] = {
    {  0.0f,        1.0f,        0.0f,        0.0f        },
    {  0.0f,        0.5f,        4.0f / 6.0f, -1.0f / 6.0f },
    {  0.0f,        1.0f / 6.0f, 1.0f,       -1.0f / 6.0f },
    {  0.0f,        0.0f,        1.0f,        0.0f        },
};

static const f32 g_toC2B1[4][4] = {
    {  0.0f,        1.0f,        0.0f,        0.0f        },
    { -1.0f / 6.0f, 1.0f,        1.0f / 6.0f, 0.0f        },
    { -1.0f / 6.0f, 4.0f / 6.0f, 0.5f,        0.0f        },
    {  0.0f,        0.0f,        1.0f,        0.0f        },
};

static void mul_mat4_r3(f32 out_q[12], const f32 mat[4][4], const f32 in_p[12]) {
    for (i32 r = 0; r < 4; ++r) {
        f32 m0 = mat[r][0], m1 = mat[r][1], m2 = mat[r][2], m3 = mat[r][3];
        out_q[3 * r + 0] = m0 * in_p[0] + m1 * in_p[3] + m2 * in_p[6] + m3 * in_p[9];
        out_q[3 * r + 1] = m0 * in_p[1] + m1 * in_p[4] + m2 * in_p[7] + m3 * in_p[10];
        out_q[3 * r + 2] = m0 * in_p[2] + m1 * in_p[5] + m2 * in_p[8] + m3 * in_p[11];
    }
}

static void catmull_rom_to_bezier(f32 out_q[12], const f32 *cps, i32 cps_size, i32 seg_idx) {
    if (cps_size == 2) {
        const f32 *a = cps + (usize)seg_idx * 3u;
        const f32 *b = cps + (usize)(seg_idx + 1) * 3u;
        for (i32 c = 0; c < 3; ++c) {
            out_q[0 + c] = a[c];
            out_q[3 + c] = (a[c] * 2.0f) / 3.0f + b[c] / 3.0f;
            out_q[6 + c] = a[c] / 3.0f + (b[c] * 2.0f) / 3.0f;
            out_q[9 + c] = b[c];
        }
        return;
    }
    f32 p[12];
    if (seg_idx == 0) {
        p[0] = p[1] = p[2] = 0.0f;
        memcpy(p + 3, cps + 0, 12);
        memcpy(p + 6, cps + 3, 12);
        memcpy(p + 9, cps + 6, 12);
        mul_mat4_r3(out_q, g_toC2B0, p);
    } else if (seg_idx == cps_size - 2) {
        memcpy(p + 0, cps + (usize)(seg_idx - 1) * 3u, 12);
        memcpy(p + 3, cps + (usize)seg_idx * 3u, 12);
        memcpy(p + 6, cps + (usize)(seg_idx + 1) * 3u, 12);
        p[9] = p[10] = p[11] = 0.0f;
        mul_mat4_r3(out_q, g_toC2B1, p);
    } else {
        memcpy(p + 0, cps + (usize)(seg_idx - 1) * 3u, 12);
        memcpy(p + 3, cps + (usize)seg_idx * 3u, 12);
        memcpy(p + 6, cps + (usize)(seg_idx + 1) * 3u, 12);
        memcpy(p + 9, cps + (usize)(seg_idx + 2) * 3u, 12);
        mul_mat4_r3(out_q, g_toC2B, p);
    }
}

// ============================================================================
// CLI Helpers (supports exact v4/ll positional args + optional --width/--type/--splitdepth)
// ============================================================================

static char lower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool is_opt_arg(const char *s) {
    if (!s || s[0] != '-')
        return false;
    // "-" alone means stdout; "-1", "-.5" are negative numbers, NOT option flags!
    if (s[1] == '\0')
        return false;
    if ((s[1] >= '0' && s[1] <= '9') || s[1] == '.')
        return false;
    return true;
}

static i32 match_opt(int argc, char **argv, int *idx, const char *name, const char **out_val) {
    const char *arg = argv[*idx];
    if (!is_opt_arg(arg))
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
        if (vp[0] == '\0') return -2;
        *out_val = vp;
        return 1;
    }
    if (body[ai] != '\0')
        return 0;
    if (*idx + 1 >= argc)
        return -1;
    ++(*idx);
    const char *nv = argv[*idx];
    if (nv[0] == '\0') return -2;
    *out_val = nv;
    return 1;
}

static bool parse_i32_strict(const char *s, i32 *out) {
    const char *ep = nullptr;
    i64 v = c_strtoll(s, &ep, 10);
    if (!ep || ep == s || *ep != '\0' || v < INT32_MIN || v > INT32_MAX)
        return false;
    *out = (i32)v;
    return true;
}

static bool parse_f32_strict(const char *s, f32 *out) {
    const char *ep = nullptr;
    f64 d = c_strtod(s, &ep);
    if (!ep || ep == s || *ep != '\0' || !c_isfinite(d))
        return false;
    *out = (f32)d;
    return true;
}

static const char g_usage[] =
    "usage: cyhair2pbrt [CyHair filename] [pbrt output filename] (max strands) (thickness)\n";

// ============================================================================
// Entrypoint
// ============================================================================

int c_main(int argc, char **argv, char **envp) {
    (void)envp;

    if (argc <= 2 || c_streq(argv[1], "--help") || c_streq(argv[1], "-h")) {
        c_eprintf("%s", g_usage);
        return 1;
    }

    const char *in_file    = nullptr;
    const char *out_file   = nullptr;
    const char *curve_type = "cylinder";
    i32 max_strands        = -1;
    f32 user_thickness     = 1.0f;
    i32 split_depth        = -1; // -1 = omit (exact v4/ll default)
    bool has_max_flag      = false;
    bool has_width_flag    = false;

    const char *pos_args[4] = {};
    i32 n_pos = 0;

    for (int i = 1; i < argc; ++i) {
        if (c_streq(argv[i], "--help") || c_streq(argv[i], "-h")) {
            c_eprintf("%s", g_usage);
            return 1;
        }
        const char *val = nullptr;
        i32 m;

        m = match_opt(argc, argv, &i, "width", &val);
        if (m < 0) { c_eprintf("Invalid numeric argument.\n"); return 1; }
        if (m > 0) {
            if (!parse_f32_strict(val, &user_thickness)) {
                c_eprintf("Invalid numeric argument.\n");
                return 1;
            }
            has_width_flag = true;
            continue;
        }

        m = match_opt(argc, argv, &i, "thickness", &val);
        if (m < 0) { c_eprintf("Invalid numeric argument.\n"); return 1; }
        if (m > 0) {
            if (!parse_f32_strict(val, &user_thickness)) {
                c_eprintf("Invalid numeric argument.\n");
                return 1;
            }
            has_width_flag = true;
            continue;
        }

        m = match_opt(argc, argv, &i, "type", &val);
        if (m < 0) { c_eprintf("%s", g_usage); return 1; }
        if (m > 0) { curve_type = val; continue; }

        m = match_opt(argc, argv, &i, "splitdepth", &val);
        if (m < 0) { c_eprintf("Invalid numeric argument.\n"); return 1; }
        if (m > 0) {
            if (!parse_i32_strict(val, &split_depth) || split_depth < 0) {
                c_eprintf("Invalid numeric argument.\n");
                return 1;
            }
            continue;
        }

        m = match_opt(argc, argv, &i, "maxstrands", &val);
        if (m < 0) { c_eprintf("Invalid numeric argument.\n"); return 1; }
        if (m > 0) {
            if (!parse_i32_strict(val, &max_strands)) {
                c_eprintf("Invalid numeric argument.\n");
                return 1;
            }
            has_max_flag = true;
            continue;
        }

        m = match_opt(argc, argv, &i, "outfile", &val);
        if (m < 0) { c_eprintf("%s", g_usage); return 1; }
        if (m > 0) { out_file = val; continue; }

        if (is_opt_arg(argv[i])) {
            c_eprintf("%s", g_usage);
            return 1;
        }
        if (n_pos < 4)
            pos_args[n_pos++] = argv[i];
    }

    if (n_pos >= 1) in_file = pos_args[0];
    if (!out_file && n_pos >= 2) out_file = pos_args[1];
    if (!has_max_flag && n_pos >= 3) {
        if (!parse_i32_strict(pos_args[2], &max_strands)) {
            c_eprintf("Invalid numeric argument.\n");
            return 1;
        }
    }
    if (!has_width_flag && n_pos >= 4) {
        if (!parse_f32_strict(pos_args[3], &user_thickness)) {
            c_eprintf("Invalid numeric argument.\n");
            return 1;
        }
    }

    if (!in_file || !out_file || in_file[0] == '\0' || out_file[0] == '\0') {
        c_eprintf("%s", g_usage);
        return 1;
    }

    bool use_stdout = c_streq(out_file, "-");
    i32 out_fd = 1;
    if (!use_stdout) {
        out_fd = sys_openat(AT_FDCWD, out_file, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (out_fd < 0) {
            c_eprintf("%s: unable to open file\n", out_file);
            return 1;
        }
    }

    CyHair hair = {};
    if (!cyhair_load(&hair, in_file)) {
        c_eprintf("Failed to load CyHair file [ %s ]\n", in_file);
        cyhair_free(&hair);
        if (!use_stdout) (void)sys_close(out_fd);
        return 1;
    }

    if (!hair.points || !hair.strand_offsets) {
        c_eprintf("Failed to convert CyHair data\n");
        cyhair_free(&hair);
        if (!use_stdout) (void)sys_close(out_fd);
        return 1;
    }

    i32 orig_ns   = (i32)hair.num_strands;
    i32 n_strands = orig_ns;
    if (max_strands > 0 && max_strands < orig_ns)
        n_strands = max_strands;

    c_printf("[Hair] Convert first %d strands from %d strands in the original hair data.\n",
             n_strands, max_strands);

    // Pass 1: count output curves and max segments per strand
    u64 n_curves_est = 0;
    i32 max_seg      = 0;
    for (i32 i = 0; i < n_strands; ++i) {
        i32 nseg = hair.segments ? (i32)hair.segments[i] : hair.default_segments;
        if (nseg > max_seg) max_seg = nseg;
        if (nseg >= 3) n_curves_est += (u64)(nseg - 2);
    }

    usize cpts_bytes = 0, crad_bytes = 0;
    if (ckd_mul(&cpts_bytes, (usize)n_curves_est, 12u * sizeof(f32)) ||
        ckd_mul(&crad_bytes, (usize)n_curves_est, 4u * sizeof(f32))) {
        c_eprintf("Failed to convert CyHair data\n");
        cyhair_free(&hair);
        if (!use_stdout) (void)sys_close(out_fd);
        return 1;
    }

    usize seg_bytes = (max_seg > 0 ? (usize)max_seg : 1u) * 3u * sizeof(f32);
    f32 *curve_pts = (f32 *)sys_alloc_zero(cpts_bytes ? cpts_bytes : 4u);
    f32 *curve_rad = (f32 *)sys_alloc_zero(crad_bytes ? crad_bytes : 4u);
    f32 *seg_pts   = (f32 *)sys_alloc_zero(seg_bytes);
    if (!curve_pts || !curve_rad || !seg_pts) {
        sys_free(curve_pts);
        sys_free(curve_rad);
        sys_free(seg_pts);
        c_eprintf("Failed to convert CyHair data\n");
        cyhair_free(&hair);
        if (!use_stdout) (void)sys_close(out_fd);
        return 1;
    }

    f32 rad_val = (user_thickness > 0.0f) ? user_thickness : hair.default_thickness;
    f64 rad_d   = (f64)rad_val;
    f64 bmin[3] = { 1e30, 1e30, 1e30 };
    f64 bmax[3] = { -1e30, -1e30, -1e30 };

    u64 c_idx = 0;
    u64 tp64  = (u64)hair.total_points;
    for (i32 si = 0; si < n_strands; ++si) {
        if ((si % 1000) == 0)
            c_printf("%d / %u\n", si, hair.num_strands);

        i32 nseg = hair.segments ? (i32)hair.segments[si] : hair.default_segments;
        if (nseg < 2)
            continue;

        u64 soff = hair.strand_offsets[si];
        if (soff + (u64)nseg < soff || soff + (u64)nseg > tp64)
            continue;

        // Z-up -> Y-up swap: (x, z, y) matching pbrt-v4 & ll
        for (i32 k = 0; k < nseg; ++k) {
            const f32 *src = hair.points + (usize)(soff + (u64)k) * 3u;
            seg_pts[3 * k + 0] = src[0];
            seg_pts[3 * k + 1] = src[2];
            seg_pts[3 * k + 2] = src[1];
        }

        for (i32 s = 1; s < nseg - 1; ++s) {
            f32 q[12];
            catmull_rom_to_bezier(q, seg_pts, nseg, s - 1);
            f32 *dst_p = curve_pts + (usize)c_idx * 12u;
            for (i32 j = 0; j < 12; ++j) {
                dst_p[j] = q[j];
                i32 axis = j % 3;
                f64 qd   = (f64)q[j];
                if (qd - rad_d < bmin[axis]) bmin[axis] = qd - rad_d;
                if (qd + rad_d > bmax[axis]) bmax[axis] = qd + rad_d;
            }
            f32 *dst_r = curve_rad + (usize)c_idx * 4u;
            dst_r[0] = rad_val;
            dst_r[1] = rad_val;
            dst_r[2] = rad_val;
            dst_r[3] = rad_val;
            ++c_idx;
        }
    }

    OutBuf ob;
    if (!ob_init(&ob, out_fd, 65536)) {
        c_eprintf("Failed writing output.\n");
        sys_free(curve_pts);
        sys_free(curve_rad);
        sys_free(seg_pts);
        cyhair_free(&hair);
        if (!use_stdout) (void)sys_close(out_fd);
        return 1;
    }

    ob_push_cstr(&ob, "# Converted from \"");
    ob_push_cstr(&ob, in_file);
    ob_push_cstr(&ob, "\" by cyhair2pbrt\n# The number of strands = ");
    ob_push_i64(&ob, (i64)c_idx);
    ob_push_cstr(&ob, ". user_thickness = ");
    ob_push_f64_fixed6(&ob, (f64)user_thickness);
    ob_push_cstr(&ob, "\n# Scene bounds: (");
    ob_push_f64_fixed6(&ob, bmin[0]);
    ob_push_cstr(&ob, ", ");
    ob_push_f64_fixed6(&ob, bmin[1]);
    ob_push_cstr(&ob, ", ");
    ob_push_f64_fixed6(&ob, bmin[2]);
    ob_push_cstr(&ob, ") - (");
    ob_push_f64_fixed6(&ob, bmax[0]);
    ob_push_cstr(&ob, ", ");
    ob_push_f64_fixed6(&ob, bmax[1]);
    ob_push_cstr(&ob, ", ");
    ob_push_f64_fixed6(&ob, bmax[2]);
    ob_push_cstr(&ob, ")\n\n\n");

    for (u64 i = 0; i < c_idx && !ob.err; ++i) {
        ob_push_cstr(&ob, "Shape \"curve\" \"string type\" [ \"");
        ob_push_cstr(&ob, curve_type);
        ob_push_cstr(&ob, "\" ] ");
        if (split_depth >= 0) {
            ob_push_cstr(&ob, "\"integer splitdepth\" [ ");
            ob_push_i64(&ob, split_depth);
            ob_push_cstr(&ob, " ] ");
        }
        ob_push_cstr(&ob, "\"point3 P\" [ ");
        const f32 *cp = curve_pts + (usize)i * 12u;
        for (i32 j = 0; j < 12; ++j) {
            ob_push_f64_fixed6(&ob, (f64)cp[j]);
            ob_push_char(&ob, ' ');
        }
        // Exact v4 / ll double space before ']'
        ob_push_cstr(&ob, " ] \"float width0\" [ ");
        ob_push_f64_fixed6(&ob, (f64)curve_rad[(usize)i * 4u + 0]);
        ob_push_cstr(&ob, " ] \"float width1\" [ ");
        ob_push_f64_fixed6(&ob, (f64)curve_rad[(usize)i * 4u + 3]);
        ob_push_cstr(&ob, " ]\n");
    }

    bool ok = ob_flush(&ob);
    ob_free(&ob);
    if (!use_stdout && sys_close(out_fd) != 0)
        ok = false;

    sys_free(curve_pts);
    sys_free(curve_rad);
    sys_free(seg_pts);
    cyhair_free(&hair);

    if (!ok) {
        c_eprintf("Failed writing output.\n");
        return 1;
    }

    c_eprintf("Converted %lld strands.\n", (long long)c_idx);
    return 0;
}
