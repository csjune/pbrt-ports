// c/src/apps/nanovdb2pbrt_main.c — Zero-CRT C23 port of pbrt-v4 nanovdb2pbrt.
// Extracts a NanoVDB (.nvdb) grid via c_nanovdb_* and emits pbrt-v4 uniformgrid
// medium parameters ("integer nx/ny/nz", "point3 p0/p1", "float <grid>").

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/types.h"

// ============================================================================
// Fast 64 KiB Buffered Output & Exact Fixed-6 Float Formatting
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

// Fast fixed-6 formatter matching pbrt-v4 "%f" / ll/apps/nanovdb2pbrt fmt_f64_fixed6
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
// CLI Option Matching (pbrt-v4 ParseArg compatible)
// ============================================================================

static char lower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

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

PBRT_NORETURN static void usage_exit(const char *msg) {
    if (msg)
        c_eprintf("nanovdb2pbrt: %s\n\n", msg);
    c_eprintf(
        "usage: nanovdb2pbrt [<options>] <filename.nvdb>\n"
        "\n"
        "Options:\n"
        "  --grid <name>        Name of grid to extract. Default: \"density\"\n"
        "  --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0\n"
    );
    sys_exit_group(msg ? 1 : 0);
}

// ============================================================================
// Entrypoint
// ============================================================================

int c_main(int argc, char **argv) {

    const char *fname   = nullptr;
    const char *gname   = "density";
    const char *outfile = nullptr;
    i32 downsample      = 0;

    for (int i = 1; i < argc; ++i) {
        const char *arg = argv[i];
        if (arg[0] != '-') {
            if (!fname)
                fname = arg;
            else
                usage_exit("unexpected argument");
            continue;
        }

        const char *obody = (arg[1] == '-') ? (arg + 2) : (arg + 1);
        if (c_streq(obody, "help") || c_streq(obody, "h"))
            usage_exit(nullptr);

        const char *val = nullptr;
        i32 m;

        m = match_opt(argc, argv, &i, "grid", &val);
        if (m == -2) usage_exit("invalid value for option");
        if (m < 0)   usage_exit("missing value for option");
        if (m > 0) { gname = val; continue; }

        m = match_opt(argc, argv, &i, "downsample", &val);
        if (m == -2) usage_exit("invalid value for option");
        if (m < 0)   usage_exit("missing value for option");
        if (m > 0) {
            const char *ep = nullptr;
            i64 dv = c_strtoll(val, &ep, 10);
            if (!ep || ep == val || *ep != '\0' || dv < INT32_MIN || dv > INT32_MAX)
                usage_exit("invalid integer parameter");
            downsample = (i32)dv;
            continue;
        }

        m = match_opt(argc, argv, &i, "outfile", &val);
        if (m == -2) usage_exit("invalid value for option");
        if (m < 0)   usage_exit("missing value for option");
        if (m > 0) { outfile = val; continue; }

        usage_exit("unknown option");
    }

    if (!fname)
        usage_exit("must specify a nanovdb filename");
    if (downsample < 0)
        usage_exit("--downsample must be non-negative");

    if (!sys_file_exists(fname)) {
        c_eprintf("nanovdb: %s: Unable to open input file\n", fname);
        return 1;
    }

    CNanoVdbGrid *grid = c_nanovdb_load(fname, gname);
    if (!grid) {
        c_eprintf("%s: didn't find \"%s\" grid.\n", fname, gname);
        return 1;
    }

    f32 wmin[3], wmax[3];
    i32 imin[3], imax[3];
    c_nanovdb_world_bounds(grid, wmin, wmax);
    c_nanovdb_index_bounds(grid, imin, imax);

    if (imin[0] > imax[0] || imin[1] > imax[1] || imin[2] > imax[2]) {
        c_nanovdb_free(grid);
        c_eprintf("nanovdb: %s: Failed to read Tree from file\n", fname);
        return 1;
    }

    i32 out_fd = 1;
    bool close_out = false;
    if (outfile && !c_streq(outfile, "-")) {
        out_fd = sys_open_wo_trunc(outfile);
        if (out_fd < 0) {
            c_nanovdb_free(grid);
            c_eprintf("nanovdb2pbrt: unable to open output file \"%s\"\n", outfile);
            return 1;
        }
        close_out = true;
    }

    OutBuf ob;
    if (!ob_init(&ob, out_fd, 65536)) {
        if (close_out) (void)sys_close(out_fd);
        c_nanovdb_free(grid);
        c_eprintf("nanovdb2pbrt: out of memory\n");
        return 1;
    }

    i64 x0 = (i64)imin[0], x1 = (i64)imax[0] + 1;
    i64 y0 = (i64)imin[1], y1 = (i64)imax[1] + 1;
    i64 z0 = (i64)imin[2], z1 = (i64)imax[2] + 1;

    i64 step = 1;
    if (downsample > 0) {
        i32 ds = downsample > 30 ? 30 : downsample;
        step = (i64)1 << ds;
    }

    i64 nx = (1 + x1 - x0 + step - 1) / step;
    i64 ny = (1 + y1 - y0 + step - 1) / step;
    i64 nz = (1 + z1 - z0 + step - 1) / step;

    // Exact pbrt-v4 & ll/apps/nanovdb2pbrt header formatting (note double space before nz)
    ob_push_cstr(&ob, "\"integer nx\" ");
    ob_push_i64(&ob, nx);
    ob_push_cstr(&ob, " \"integer ny\" ");
    ob_push_i64(&ob, ny);
    ob_push_cstr(&ob, "  \"integer nz\" ");
    ob_push_i64(&ob, nz);
    ob_push_cstr(&ob, "\n\t\"point3 p0\" [ ");
    ob_push_f64_fixed6(&ob, (f64)wmin[0]);
    ob_push_char(&ob, ' ');
    ob_push_f64_fixed6(&ob, (f64)wmin[1]);
    ob_push_char(&ob, ' ');
    ob_push_f64_fixed6(&ob, (f64)wmin[2]);
    ob_push_cstr(&ob, " ] \"point3 p1\" [ ");
    ob_push_f64_fixed6(&ob, (f64)wmax[0]);
    ob_push_char(&ob, ' ');
    ob_push_f64_fixed6(&ob, (f64)wmax[1]);
    ob_push_char(&ob, ' ');
    ob_push_f64_fixed6(&ob, (f64)wmax[2]);
    ob_push_cstr(&ob, " ]\n\t\"float ");
    ob_push_cstr(&ob, gname);
    ob_push_cstr(&ob, "\" [\n");

    i64 cnt = 0;
    if (step == 1) {
        for (i64 z = z0; z <= z1 && !ob.err; ++z) {
            for (i64 y = y0; y <= y1 && !ob.err; ++y) {
                for (i64 x = x0; x <= x1; ++x) {
                    f32 d = c_nanovdb_get_voxel(grid, (i32)x, (i32)y, (i32)z);
                    if (d == 0.0f) {
                        ob_push_bytes(&ob, "0 ", 2);
                    } else {
                        ob_push_f64_fixed6(&ob, (f64)d);
                        ob_push_char(&ob, ' ');
                    }
                    if ((cnt % 20) == 19)
                        ob_push_char(&ob, '\n');
                    ++cnt;
                }
            }
        }
    } else {
        for (i64 z = z0; z <= z1 && !ob.err; z += step) {
            i64 ze = (z + step - 1 <= z1) ? (z + step - 1) : z1;
            for (i64 y = y0; y <= y1 && !ob.err; y += step) {
                i64 ye = (y + step - 1 <= y1) ? (y + step - 1) : y1;
                for (i64 x = x0; x <= x1; x += step) {
                    i64 xe = (x + step - 1 <= x1) ? (x + step - 1) : x1;
                    f64 acc = 0.0;
                    i64 n_box = 0;
                    for (i64 zz = z; zz <= ze; ++zz)
                        for (i64 yy = y; yy <= ye; ++yy)
                            for (i64 xx = x; xx <= xe; ++xx) {
                                acc += (f64)c_nanovdb_get_voxel(grid, (i32)xx, (i32)yy, (i32)zz);
                                ++n_box;
                            }
                    f32 d = n_box > 0 ? (f32)(acc / (f64)n_box) : 0.0f;
                    if (d == 0.0f) {
                        ob_push_bytes(&ob, "0 ", 2);
                    } else {
                        ob_push_f64_fixed6(&ob, (f64)d);
                        ob_push_char(&ob, ' ');
                    }
                    if ((cnt % 20) == 19)
                        ob_push_char(&ob, '\n');
                    ++cnt;
                }
            }
        }
    }

    ob_push_cstr(&ob, "]\n");
    bool ok = ob_flush(&ob);
    ob_free(&ob);
    if (close_out && sys_close(out_fd) != 0)
        ok = false;
    c_nanovdb_free(grid);

    if (!ok) {
        c_eprintf("nanovdb2pbrt: write output failed\n");
        return 1;
    }
    return 0;
}
