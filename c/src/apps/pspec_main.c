// c/src/apps/pspec_main.c — Zero-CRT C23 port of pbrt-v4 pspec.
// Computes 2D Fourier power spectra (EXR/PFM + radial average TXT) of all 16 pbrt-v4
// sampler point sets, parallelized across CPU cores via sys_parallel_for.

#include "codec/codec.h"
#include "core/sampling.h"
#include "core/vecmath.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"
#include "sys/types.h"

// ============================================================================
// Sampler IDs (all 16 pbrt-v4 / ll samplers)
// ============================================================================

typedef enum : i32 {
    SM_INVALID         = -1,
    SM_GRID            = 0,
    SM_LHS             = 1,
    SM_HALTON          = 2,
    SM_HALTON_PERM     = 3,
    SM_HALTON_OWEN     = 4,
    SM_INDEPENDENT     = 5,
    SM_STRATIFIED      = 6,
    SM_PMJ02BN         = 7,
    SM_SOBOL           = 8,
    SM_SOBOL_PERM      = 9,
    SM_SOBOL_FASTOWEN  = 10,
    SM_SOBOL_OWEN      = 11,
    SM_SOBOL_Z         = 12,
    SM_STDIN_BINARY    = 13,
    SM_STDIN_DAT       = 14,
    SM_CWD_PTS         = 15,
} SamplerId;

static char lower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool streq_ci(const char *a, const char *b) {
    while (*a && *b) {
        if (lower_ascii(*a) != lower_ascii(*b))
            return false;
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

static bool ends_with_ci(const char *s, const char *suf) {
    usize sl = strlen(s), xl = strlen(suf);
    if (xl > sl) return false;
    return streq_ci(s + sl - xl, suf);
}

static SamplerId lookup_sampler(const char *name) {
    if (streq_ci(name, "grid"))                 return SM_GRID;
    if (streq_ci(name, "lhs"))                  return SM_LHS;
    if (streq_ci(name, "halton"))               return SM_HALTON;
    if (streq_ci(name, "halton.permutedigits")) return SM_HALTON_PERM;
    if (streq_ci(name, "halton.owen"))          return SM_HALTON_OWEN;
    if (streq_ci(name, "independent"))          return SM_INDEPENDENT;
    if (streq_ci(name, "stratified"))           return SM_STRATIFIED;
    if (streq_ci(name, "pmj02bn"))              return SM_PMJ02BN;
    if (streq_ci(name, "sobol"))                return SM_SOBOL;
    if (streq_ci(name, "sobol.permutedigits"))  return SM_SOBOL_PERM;
    if (streq_ci(name, "sobol.fastowen"))       return SM_SOBOL_FASTOWEN;
    if (streq_ci(name, "sobol.owen"))           return SM_SOBOL_OWEN;
    if (streq_ci(name, "sobol.z") || streq_ci(name, "zsobol")) return SM_SOBOL_Z;
    if (streq_ci(name, "stdin.binary"))         return SM_STDIN_BINARY;
    if (streq_ci(name, "stdin.dat"))            return SM_STDIN_DAT;
    if (streq_ci(name, "cwd.pts"))              return SM_CWD_PTS;
    return SM_INVALID;
}

// ============================================================================
// Buffered Output & Fixed-6 Formatter (for radial average .txt)
// ============================================================================

typedef struct {
    char *data;
    usize len;
    usize cap;
    bool  oom;
} StrBuf;

static bool sb_reserve(StrBuf *sb, usize extra) {
    if (sb->oom) return false;
    if (extra <= sb->cap - sb->len) return true;
    usize nc = sb->cap ? sb->cap * 2 : 4096;
    while (nc < sb->len + extra) nc *= 2;
    char *np = (char *)sys_realloc(sb->data, nc);
    if (!np) { sb->oom = true; return false; }
    sb->data = np;
    sb->cap  = nc;
    return true;
}

static void sb_push_bytes(StrBuf *sb, const char *s, usize n) {
    if (!sb_reserve(sb, n)) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
}

static void sb_push_char(StrBuf *sb, char c) {
    if (!sb_reserve(sb, 1)) return;
    sb->data[sb->len++] = c;
}

static void sb_push_cstr(StrBuf *sb, const char *s) {
    sb_push_bytes(sb, s, strlen(s));
}

static void sb_push_u64(StrBuf *sb, u64 v) {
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
        sb_push_char(sb, tmp[i]);
}

static void sb_push_i64(StrBuf *sb, i64 v) {
    if (v < 0) {
        sb_push_char(sb, '-');
        sb_push_u64(sb, (u64)(-(v + 1)) + 1ull);
    } else {
        sb_push_u64(sb, (u64)v);
    }
}

static void sb_push_f64_fixed6(StrBuf *sb, f64 v) {
    if (c_isnan(v)) {
        sb_push_cstr(sb, "NaN");
        return;
    }
    bool neg = (f64_to_u64(v) >> 63) != 0;
    f64 av   = c_fabs(v);
    if (c_isinf(v)) {
        if (neg) sb_push_char(sb, '-');
        sb_push_cstr(sb, "Inf");
        return;
    }
    if (neg)
        sb_push_char(sb, '-');
    if (av < 4503599627370496.0) {
        f64 fl   = c_floor(av);
        f64 frac = av - fl;
        u64 fint = (u64)c_floor(frac * 1000000.0 + 0.5);
        u64 ip   = (u64)fl;
        if (fint >= 1000000ull) {
            fint -= 1000000ull;
            ++ip;
        }
        sb_push_u64(sb, ip);
        char fbuf[7];
        fbuf[0] = '.';
        for (i32 k = 6; k >= 1; --k) {
            fbuf[k] = (char)('0' + (fint % 10ull));
            fint /= 10ull;
        }
        sb_push_bytes(sb, fbuf, 7);
        return;
    }
    if (av < 1e19) {
        sb_push_u64(sb, (u64)av);
        sb_push_cstr(sb, ".000000");
        return;
    }
    f64 sv = av;
    i32 nz = 0;
    while (sv >= 1e18) { sv /= 10.0; ++nz; }
    sb_push_u64(sb, (u64)sv);
    for (i32 i = 0; i < nz; ++i) sb_push_char(sb, '0');
    sb_push_cstr(sb, ".000000");
}

// ============================================================================
// Buffered Character / Float Scanner (for stdin.dat & cwd.pts)
// ============================================================================

typedef struct {
    i32  fd;
    u8  *buf;
    i32  pos;
    i32  len;
    i32  pushback;
} CharReader;

static bool cr_init(CharReader *cr, i32 fd) {
    cr->fd       = fd;
    cr->buf      = (u8 *)sys_alloc(65536);
    cr->pos      = 0;
    cr->len      = 0;
    cr->pushback = -1;
    return cr->buf != nullptr;
}

static void cr_free(CharReader *cr) {
    sys_free(cr->buf);
    cr->buf = nullptr;
}

static i32 cr_get(CharReader *cr) {
    if (cr->pushback >= 0) {
        i32 c = cr->pushback;
        cr->pushback = -1;
        return c;
    }
    if (cr->pos >= cr->len) {
        isize got;
        do {
            got = sys_read(cr->fd, cr->buf, 65536);
        } while (got == -EINTR);
        if (got <= 0)
            return -1;
        cr->pos = 0;
        cr->len = (i32)got;
    }
    return (i32)cr->buf[cr->pos++];
}

static void cr_unget(CharReader *cr, i32 c) {
    if (c >= 0)
        cr->pushback = c;
}

static bool cr_scan_f32(CharReader *cr, f32 *out) {
    char tok[256];
    i32 n = 0;
    i32 c;
    do {
        c = cr_get(cr);
        if (c < 0) return false;
    } while (c == ' ' || (c >= '\t' && c <= '\r'));

    bool neg = false;
    if (c == '+' || c == '-') {
        neg = (c == '-');
        tok[n++] = (char)c;
        c = cr_get(cr);
        if (c < 0) return false;
    }

    if (c == 'i' || c == 'I') {
        i32 c1 = cr_get(cr);
        if (c1 != 'n' && c1 != 'N') { cr_unget(cr, c1); return false; }
        i32 c2 = cr_get(cr);
        if (c2 != 'f' && c2 != 'F') { cr_unget(cr, c2); return false; }
        i32 c3 = cr_get(cr);
        if (c3 == 'i' || c3 == 'I') {
            static const char rest[4] = { 'n', 'i', 't', 'y' };
            for (i32 k = 0; k < 4; ++k) {
                i32 ck = cr_get(cr);
                if (lower_ascii((char)ck) != rest[k]) { cr_unget(cr, ck); return false; }
            }
        } else {
            cr_unget(cr, c3);
        }
        *out = neg ? -PBRT_INF : PBRT_INF;
        return true;
    }

    if (c == 'n' || c == 'N') {
        i32 c1 = cr_get(cr);
        if (c1 != 'a' && c1 != 'A') { cr_unget(cr, c1); return false; }
        i32 c2 = cr_get(cr);
        if (c2 != 'n' && c2 != 'N') { cr_unget(cr, c2); return false; }
        i32 c3 = cr_get(cr);
        if (c3 == '(') {
            for (;;) {
                i32 cp = cr_get(cr);
                if (cp < 0 || cp == ')') break;
            }
        } else {
            cr_unget(cr, c3);
        }
        *out = neg ? -PBRT_NAN : PBRT_NAN;
        return true;
    }

    bool have_dig = false;
    while (c >= '0' && c <= '9') {
        have_dig = true;
        if (n < 220) tok[n++] = (char)c;
        c = cr_get(cr);
    }
    if (c == '.') {
        if (n < 220) tok[n++] = '.';
        c = cr_get(cr);
        while (c >= '0' && c <= '9') {
            have_dig = true;
            if (n < 220) tok[n++] = (char)c;
            c = cr_get(cr);
        }
    }
    if (!have_dig) {
        cr_unget(cr, c);
        return false;
    }
    if (c == 'e' || c == 'E') {
        if (n < 250) tok[n++] = 'e';
        c = cr_get(cr);
        if (c == '+' || c == '-') {
            if (n < 250) tok[n++] = (char)c;
            c = cr_get(cr);
        }
        bool have_exp = false;
        while (c >= '0' && c <= '9') {
            have_exp = true;
            if (n < 254) tok[n++] = (char)c;
            c = cr_get(cr);
        }
        if (!have_exp) {
            cr_unget(cr, c);
            return false;
        }
    }
    cr_unget(cr, c);
    tok[n] = '\0';
    const char *ep = nullptr;
    f64 d = c_strtod(tok, &ep);
    if (!ep || ep == tok)
        return false;
    *out = (f32)d;
    return true;
}

// ============================================================================
// Persistent Input State (stdin.dat & cwd.pts via raw SYS_GETDENTS64)
// ============================================================================

static CharReader g_stdin_reader = {};
static bool       g_stdin_init   = false;
static char     **g_cwd_files    = nullptr;
static i32        g_cwd_count    = 0;
static i32        g_cwd_offset   = 0;
static bool       g_cwd_init     = false;

typedef struct {
    u64 d_ino;
    i64 d_off;
    u16 d_reclen;
    u8  d_type;
    char d_name[];
} LinuxDirent64;

static void sort_cstrs(char **arr, i32 n) {
    for (i32 i = 1; i < n; ++i) {
        char *key = arr[i];
        i32 j = i - 1;
        while (j >= 0 && strcmp(arr[j], key) > 0) {
            arr[j + 1] = arr[j];
            --j;
        }
        arr[j + 1] = key;
    }
}

static void init_cwd_files(void) {
    if (g_cwd_init)
        return;
    g_cwd_init = true;

    i32 dirfd = sys_openat(AT_FDCWD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
    if (dirfd < 0) {
        c_eprintf("pspec: unable to open directory\n");
        sys_exit_group(1);
    }

    char **files = nullptr;
    i32 cnt = 0, cap = 0;
    alignas(8) u8 buf[16384];

    for (;;) {
        i64 nread = sys_call3(SYS_GETDENTS64, dirfd, (i64)(uintptr_t)buf, (i64)sizeof(buf));
        if (nread < 0) {
            (void)sys_close(dirfd);
            c_eprintf("pspec: unable to read directory\n");
            sys_exit_group(1);
        }
        if (nread == 0)
            break;
        for (i64 pos = 0; pos < nread;) {
            const LinuxDirent64 *de = (const LinuxDirent64 *)(buf + pos);
            pos += (i64)de->d_reclen;
            if (de->d_type == 4) // DT_DIR
                continue;
            if (!c_starts_with(de->d_name, "pts-"))
                continue;
            if (de->d_type == 0) { // DT_UNKNOWN: verify not directory
                i32 test_fd = sys_openat(AT_FDCWD, de->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
                if (test_fd >= 0) {
                    (void)sys_close(test_fd);
                    continue;
                }
            }
            if (cnt >= cap) {
                i32 ncap = cap ? cap * 2 : 16;
                char **nf = (char **)sys_realloc(files, (usize)ncap * sizeof(char *));
                if (!nf) {
                    (void)sys_close(dirfd);
                    c_eprintf("pspec: out of memory\n");
                    sys_exit_group(1);
                }
                files = nf;
                cap   = ncap;
            }
            files[cnt] = c_strdup(de->d_name);
            if (!files[cnt]) {
                (void)sys_close(dirfd);
                c_eprintf("pspec: out of memory\n");
                sys_exit_group(1);
            }
            ++cnt;
        }
    }
    (void)sys_close(dirfd);
    sort_cstrs(files, cnt);
    g_cwd_files  = files;
    g_cwd_count  = cnt;
    g_cwd_offset = 0;
}

static void cleanup_io_state(void) {
    if (g_stdin_init) {
        cr_free(&g_stdin_reader);
        g_stdin_init = false;
    }
    if (g_cwd_files) {
        for (i32 i = 0; i < g_cwd_count; ++i)
            sys_free(g_cwd_files[i]);
        sys_free(g_cwd_files);
        g_cwd_files = nullptr;
        g_cwd_count = 0;
    }
}

// ============================================================================
// All 16 Point-Set Generators (matching pbrt-v4 & ll/apps/pspec/samplers.ll)
// ============================================================================

static bool generate_samples(SamplerId sid, i32 npoints, i32 iter, i32 seed,
                             Vec2f *out_pts, i32 *out_cnt) {
    switch (sid) {
    case SM_GRID: {
        i32 sq = (i32)c_sqrt((f64)npoints);
        f32 sq_f = (f32)sq;
        i32 k = 0;
        for (i32 i = 0; i < sq; ++i)
            for (i32 j = 0; j < sq; ++j)
                out_pts[k++] = (Vec2f){ (f32)i / sq_f, (f32)j / sq_f };
        *out_cnt = k;
        return true;
    }

    case SM_LHS: {
        PbrtRNG rng = pbrt_rng_make((u64)(i64)seed, (u64)(i64)iter);
        f32 np_f = (f32)npoints;
        for (i32 i = 0; i < npoints; ++i) {
            // Match GCC/v4/ll evaluation order: y then x
            f32 uy = pbrt_rng_f32(&rng);
            f32 ux = pbrt_rng_f32(&rng);
            out_pts[i] = (Vec2f){ ((f32)i + ux) / np_f, ((f32)i + uy) / np_f };
        }
        for (i32 i = 0; i < npoints; ++i) {
            i32 other = i + (i32)pbrt_rng_u32_bounded(&rng, (u32)(npoints - i));
            f32 tmp = out_pts[i].x;
            out_pts[i].x = out_pts[other].x;
            out_pts[other].x = tmp;
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_HALTON: {
        for (i32 i = 0; i < npoints; ++i) {
            out_pts[i] = (Vec2f){
                pbrt_radical_inverse(0, (u64)i),
                pbrt_radical_inverse(1, (u64)i)
            };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_HALTON_PERM: {
        PbrtRNG rng = pbrt_rng_make((u64)(i64)seed, (u64)(i64)iter);
        u32 pseed2 = pbrt_rng_u32(&rng);
        u32 pseed3 = pbrt_rng_u32(&rng);

        u16 perm2[25][2];
        for (i32 d = 0; d < 25; ++d) {
            u32 ds = (u32)pbrt_hash_i32_3(2, d, (i32)pseed2);
            perm2[d][0] = (u16)pbrt_permutation_element(0, 2, ds);
            perm2[d][1] = (u16)pbrt_permutation_element(1, 2, ds);
        }
        u16 perm3[17][3];
        for (i32 d = 0; d < 17; ++d) {
            u32 ds = (u32)pbrt_hash_i32_3(3, d, (i32)pseed3);
            perm3[d][0] = (u16)pbrt_permutation_element(0, 3, ds);
            perm3[d][1] = (u16)pbrt_permutation_element(1, 3, ds);
            perm3[d][2] = (u16)pbrt_permutation_element(2, 3, ds);
        }

        for (i32 i = 0; i < npoints; ++i) {
            u64 a2 = (u64)i, r2 = 0;
            f32 im2 = 1.0f;
            for (i32 d = 0; d < 25 && (1.0f - im2) < 1.0f; ++d) {
                u32 dig = (u32)(a2 & 1ull);
                a2 >>= 1;
                r2 = (r2 << 1) | (u64)perm2[d][dig];
                im2 *= 0.5f;
            }
            f32 x = f32_min(im2 * (f32)r2, PBRT_ONE_MINUS_EPS);

            u64 a3 = (u64)i, r3 = 0;
            f32 im3 = 1.0f;
            constexpr f32 INV3 = 1.0f / 3.0f;
            for (i32 d = 0; d < 17 && (1.0f - 2.0f * im3) < 1.0f; ++d) {
                u64 nxt = a3 / 3ull;
                u32 dig = (u32)(a3 - nxt * 3ull);
                a3 = nxt;
                r3 = r3 * 3ull + (u64)perm3[d][dig];
                im3 *= INV3;
            }
            f32 y = f32_min(im3 * (f32)r3, PBRT_ONE_MINUS_EPS);
            out_pts[i] = (Vec2f){ x, y };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_HALTON_OWEN: {
        PbrtRNG rng = pbrt_rng_make((u64)(i64)seed, (u64)(i64)iter);
        u32 r0 = pbrt_rng_u32(&rng);
        u32 r1 = pbrt_rng_u32(&rng);
        for (i32 i = 0; i < npoints; ++i) {
            out_pts[i] = (Vec2f){
                pbrt_sobol_sample((i64)i, 0, PBRT_RAND_OWEN, r0),
                pbrt_owen_scrambled_radical_inverse(1, (u64)i, r1)
            };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_INDEPENDENT: {
        u64 h = pbrt_hash_i32_3(0, 0, seed);
        u64 m = pbrt_mix_bits(h);
        PbrtRNG rng;
        for (i32 i = 0; i < npoints; ++i) {
            pbrt_rng_set_sequence(&rng, h, m);
            pbrt_rng_advance(&rng, (i64)i * 65536ll);
            f32 ux = pbrt_rng_f32(&rng);
            f32 uy = pbrt_rng_f32(&rng);
            out_pts[i] = (Vec2f){ ux, uy };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_STRATIFIED: {
        i32 sq  = (i32)c_sqrt((f64)npoints);
        i32 spp = sq * sq;
        f32 sq_f = (f32)sq;
        u64 h3 = pbrt_hash_i32_3(0, 0, seed);
        u64 m3 = pbrt_mix_bits(h3);
        u32 h4 = (u32)pbrt_hash_i32_4(0, 0, 0, seed);
        PbrtRNG rng;
        for (i32 i = 0; i < spp; ++i) {
            pbrt_rng_set_sequence(&rng, h3, m3);
            pbrt_rng_advance(&rng, (i64)i * 65536ll);
            i32 stratum = pbrt_permutation_element((u32)i, (u32)spp, h4);
            i32 sx = stratum % sq;
            i32 sy = stratum / sq;
            f32 dx = pbrt_rng_f32(&rng);
            f32 dy = pbrt_rng_f32(&rng);
            out_pts[i] = (Vec2f){ ((f32)sx + dx) / sq_f, ((f32)sy + dy) / sq_f };
        }
        *out_cnt = spp;
        return true;
    }

    case SM_PMJ02BN: {
        if (npoints > PBRT_PMJ02BN_SAMPLES) {
            c_eprintf("pspec: PMJ02BNSampler only supports up to 65536 sample pts.\n");
            sys_exit_group(1);
        }
        // StartPixelSample({0,0}, i, 0) sets dimension=2 -> set 1 + BlueNoise(2/3, {0,0})
        f32 bn_x = pbrt_blue_noise(2, (Point2i){ 0, 0 });
        f32 bn_y = pbrt_blue_noise(3, (Point2i){ 0, 0 });
        for (i32 i = 0; i < npoints; ++i) {
            Vec2f u = pbrt_get_pmj02bn_sample(1, i);
            u.x += bn_x;
            u.y += bn_y;
            if (u.x >= 1.0f) u.x -= 1.0f;
            if (u.y >= 1.0f) u.y -= 1.0f;
            out_pts[i] = (Vec2f){ f32_min(u.x, PBRT_ONE_MINUS_EPS), f32_min(u.y, PBRT_ONE_MINUS_EPS) };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_SOBOL:
    case SM_SOBOL_PERM:
    case SM_SOBOL_FASTOWEN:
    case SM_SOBOL_OWEN: {
        PbrtRandomizeStrategy strat =
            (sid == SM_SOBOL)          ? PBRT_RAND_NONE :
            (sid == SM_SOBOL_PERM)     ? PBRT_RAND_PERMUTE_DIGITS :
            (sid == SM_SOBOL_FASTOWEN) ? PBRT_RAND_FAST_OWEN :
                                         PBRT_RAND_OWEN;
        PbrtSampler sampler;
        pbrt_sampler_init(&sampler, PBRT_SAMPLER_PADDED_SOBOL, npoints, (Point2i){ 1, 1 }, strat, seed);
        for (i32 i = 0; i < npoints; ++i) {
            pbrt_sampler_start_pixel(&sampler, (Point2i){ 0, 0 }, i, 0);
            out_pts[i] = pbrt_sampler_get_2d(&sampler);
        }
        pbrt_sampler_destroy(&sampler);
        *out_cnt = npoints;
        return true;
    }

    case SM_SOBOL_Z: {
        if (!pbrt_is_pow2((u32)npoints)) {
            c_eprintf("pspec: Must use power of 2 points for \"sobol.z\".\n");
            sys_exit_group(1);
        }
        i32 n   = 1 << (pbrt_log2_int((u32)npoints) / 2);
        i32 spp = npoints / (n * n);
        f32 nf  = (f32)n;

        PbrtSampler sampler;
        pbrt_sampler_init(&sampler, PBRT_SAMPLER_ZSOBOL, spp, (Point2i){ n, n }, PBRT_RAND_OWEN, seed);
        i32 k = 0;
        for (i32 y = 0; y < n; ++y) {
            for (i32 x = 0; x < n; ++x) {
                pbrt_sampler_start_pixel(&sampler, (Point2i){ x, y }, 0, 0);
                for (i32 s = 0; s < spp; ++s) {
                    Vec2f u = pbrt_sampler_get_2d(&sampler);
                    out_pts[k++] = (Vec2f){ ((f32)x + u.x) / nf, ((f32)y + u.y) / nf };
                }
            }
        }
        pbrt_sampler_destroy(&sampler);
        *out_cnt = k;
        return true;
    }

    case SM_STDIN_BINARY: {
        for (i32 i = 0; i < npoints; ++i) {
            u8 raw[8];
            usize got = 0;
            while (got < 8) {
                isize r = sys_read(0, raw + got, 8 - got);
                if (r < 0) {
                    if (r == -EINTR) continue;
                    r = 0;
                }
                if (r == 0) {
                    if (i > 1) {
                        c_eprintf("pspec: Partial point set provided in standard input: have %d points at EOF.\n", i);
                        sys_exit_group(1);
                    }
                    *out_cnt = 0;
                    return false;
                }
                got += (usize)r;
            }
            f32 s0, s1;
            memcpy(&s0, raw + 0, 4);
            memcpy(&s1, raw + 4, 4);
            out_pts[i] = (Vec2f){ s0, s1 };
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_STDIN_DAT: {
        if (!g_stdin_init) {
            if (!cr_init(&g_stdin_reader, 0)) {
                c_eprintf("pspec: out of memory\n");
                sys_exit_group(1);
            }
            g_stdin_init = true;
        }
        for (i32 i = 0; i < npoints; ++i) {
            f32 s0 = 0.0f, s1 = 0.0f;
            if (!cr_scan_f32(&g_stdin_reader, &s0) || !cr_scan_f32(&g_stdin_reader, &s1)) {
                if (i > 1) {
                    c_eprintf("pspec: Partial point set provided in standard input: have %d points at EOF.\n", i);
                    sys_exit_group(1);
                }
                *out_cnt = 0;
                return false;
            }
            out_pts[i] = (Vec2f){ s0, s1 };
        }
        // Skip until '#' or EOF
        for (;;) {
            i32 ch = cr_get(&g_stdin_reader);
            if (ch < 0 || ch == '#') break;
        }
        *out_cnt = npoints;
        return true;
    }

    case SM_CWD_PTS: {
        init_cwd_files();
        if (g_cwd_count <= 0) {
            c_eprintf("pspec: No *.dat files found in current directory.\n");
            sys_exit_group(1);
        }
        while (g_cwd_offset < g_cwd_count) {
            const char *fn = g_cwd_files[g_cwd_offset];
            i32 fd = sys_openat(AT_FDCWD, fn, O_RDONLY | O_CLOEXEC, 0);
            if (fd < 0) {
                c_eprintf("pspec: %s: unable to open file\n", fn);
                sys_exit_group(1);
            }
            CharReader fcr;
            if (!cr_init(&fcr, fd)) {
                (void)sys_close(fd);
                c_eprintf("pspec: out of memory\n");
                sys_exit_group(1);
            }
            bool complete = true;
            i32 i = 0;
            for (; i < npoints; ++i) {
                f32 s0 = 0.0f, s1 = 0.0f;
                if (!cr_scan_f32(&fcr, &s0) || !cr_scan_f32(&fcr, &s1)) {
                    complete = false;
                    break;
                }
                out_pts[i] = (Vec2f){ s0, s1 };
            }
            cr_free(&fcr);
            (void)sys_close(fd);
            ++g_cwd_offset;
            if (!complete) {
                c_eprintf("Warning: %s: premature EOF. Read %d / %d points. Ignoring file.\n",
                          fn, i, npoints);
                continue;
            }
            *out_cnt = npoints;
            return true;
        }
        *out_cnt = 0;
        return false;
    }

    default:
        *out_cnt = 0;
        return false;
    }
}

// ============================================================================
// Parallel 2D Fourier Transform & Normalization Workers
// ============================================================================

typedef struct {
    f32         *pspec;
    const Vec2f *pts;
    i32          res;
    i32          n_pts;
} DftCtx;

static void dft_worker(i64 y_start, i64 y_end, i32 tid, void *raw) {
    (void)tid;
    const DftCtx *c = (const DftCtx *)raw;
    f32 *pspec       = c->pspec;
    const Vec2f *pts = c->pts;
    i32 res          = c->res;
    i32 n_pts        = c->n_pts;
    i32 half         = res / 2;
    constexpr f32 NEG_2PI = -2.0f * PBRT_PI;

    for (i64 y = y_start; y < y_end; ++y) {
        f32 wy = (f32)((i32)y - half);
        f32 *row = pspec + (usize)y * (usize)res;
        for (i32 x = 0; x < res; ++x) {
            f32 wx = (f32)(x - half);
            f32 usum = 0.0f, vsum = 0.0f;
            for (i32 k = 0; k < n_pts; ++k) {
                f32 ang = NEG_2PI * (wx * pts[k].x + wy * pts[k].y);
                f32 sv, cv;
                c_sincosf(ang, &sv, &cv);
                usum += cv;
                vsum += sv;
            }
            row[x] += usum * usum + vsum * vsum;
        }
    }
}

typedef struct {
    f32 *pspec;
    f32  denom;
    i32  res;
} NormCtx;

static void norm_worker(i64 y_start, i64 y_end, i32 tid, void *raw) {
    (void)tid;
    const NormCtx *c = (const NormCtx *)raw;
    f32 denom = c->denom;
    i32 res   = c->res;
    for (i64 y = y_start; y < y_end; ++y) {
        f32 *row = c->pspec + (usize)y * (usize)res;
        for (i32 x = 0; x < res; ++x)
            row[x] /= denom;
    }
}

// ============================================================================
// CLI Option Matching & Usage
// ============================================================================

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

static const char g_usage[] =
    "usage: pspec <sampler> [<options...>]\n"
    "\n"
    "Where <sampler> is one of:\n"
    "    cwd.pts:         Each file named \"pts-*\" in the current directory is read to\n"
    "                     find the sample values for a single point set. Files are\n"
    "                     plain text and should just be whitespace-separated sample\n"
    "                     values between 0 and 1.\n"
    "    grid:            A regular grid of sample points, with floor(sqrt(npoints))\n"
    "                     samples.\n"
    "    halton:          The first two dimensions of the Halton sequence.\n"
    "    halton.owen:     The first two dimensions of the Halton sequence, randomized\n"
    "                     with Owen scrambling.\n"
    "    halton.permutedigits:\n"
    "                     The first two dimensions of the Halton sequence, randomized\n"
    "                     using random digit permutations.\n"
    "    independent:     Independent uniform random samples.\n"
    "    lhs:             Latin hypercube sampling.\n"
    "    pmj02bn:         Progressive multi-jittered (0,2) blue noise points.\n"
    "    sobol:           The first two dimensions of the Sobol' sequence.\n"
    "    sobol.fastowen:  The first two dimensions of the Sobol' sequence, randomized\n"
    "                     using a fast hashing approach.\n"
    "    sobol.owen:      The first two dimensions of the Sobol' sequence, randomized\n"
    "                     using Owen scrambling.\n"
    "    sobol.permutedigits:\n"
    "                     The first two dimensions of the Sobol' sequence, randomized\n"
    "                     with bitwise permutations.\n"
    "    sobol.z:         Randomized Morton z-curve Sobol' (ZSobolSampler).\n"
    "    stdin.binary:    Sample values read from stdin as binary 32-bit floats.\n"
    "    stdin.dat:       Sample values read from stdin as plain text numbers.\n"
    "    stratified:      A grid of stratified sample points.\n"
    "\n"
    "Options:\n"
    "  --npoints <n>        Number of sample points per set. (Default: 1024).\n"
    "  --nsets <n>          Number of independent sets. (Default: 4).\n"
    "  --outbase <name>     Base filename for saving output (.exr and .txt).\n"
    "  --resolution <res>   Resolution of power spectrum image. (Default: 1500).\n"
    "\n";

static void print_usage(const char *msg0, const char *msg1) {
    c_eprintf("\n");
    if (msg0) {
        c_eprintf("pspec: %s%s\n\n", msg0, msg1 ? msg1 : "");
    }
    c_eprintf("%s", g_usage);
}

// ============================================================================
// Entrypoint
// ============================================================================

int c_main(int argc, char **argv, char **envp) {
    (void)envp;
    if (argc < 2) {
        print_usage(nullptr, nullptr);
        return 1;
    }

    const char *sname   = nullptr;
    const char *outbase = nullptr;
    const char *outfile = nullptr;
    i32 npts            = 1024;
    i32 nsets           = 0;
    bool nsets_set      = false;
    i32 res             = 1500;

    for (int i = 1; i < argc; ++i) {
        const char *val = nullptr;
        i32 m;

        m = match_opt(argc, argv, &i, "npoints", &val);
        if (m == 0) m = match_opt(argc, argv, &i, "spp", &val);
        if (m == -2) { print_usage("invalid value for option", nullptr); return 1; }
        if (m < 0)   { print_usage("missing value for option", nullptr); return 1; }
        if (m > 0) {
            if (!parse_i32_strict(val, &npts)) { print_usage("invalid integer parameter", nullptr); return 1; }
            continue;
        }

        m = match_opt(argc, argv, &i, "resolution", &val);
        if (m == 0) m = match_opt(argc, argv, &i, "res", &val);
        if (m == -2) { print_usage("invalid value for option", nullptr); return 1; }
        if (m < 0)   { print_usage("missing value for option", nullptr); return 1; }
        if (m > 0) {
            if (!parse_i32_strict(val, &res)) { print_usage("invalid integer parameter", nullptr); return 1; }
            continue;
        }

        m = match_opt(argc, argv, &i, "outbase", &val);
        if (m == -2) { print_usage("invalid value for option", nullptr); return 1; }
        if (m < 0)   { print_usage("missing value for option", nullptr); return 1; }
        if (m > 0) { outbase = val; continue; }

        m = match_opt(argc, argv, &i, "outfile", &val);
        if (m == -2) { print_usage("invalid value for option", nullptr); return 1; }
        if (m < 0)   { print_usage("missing value for option", nullptr); return 1; }
        if (m > 0) { outfile = val; continue; }

        m = match_opt(argc, argv, &i, "nsets", &val);
        if (m == -2) { print_usage("invalid value for option", nullptr); return 1; }
        if (m < 0)   { print_usage("missing value for option", nullptr); return 1; }
        if (m > 0) {
            if (!parse_i32_strict(val, &nsets)) { print_usage("invalid integer parameter", nullptr); return 1; }
            nsets_set = true;
            continue;
        }

        if (!sname) {
            if (argv[i][0] == '-') {
                print_usage(nullptr, nullptr);
                return 0;
            }
            sname = argv[i];
        } else {
            print_usage("unknown argument ", argv[i]);
            return 1;
        }
    }

    if (!sname) {
        print_usage("Must specify name of sampler.\n", nullptr);
        return 1;
    }
    if (res <= 0 || res > INT32_MAX - 1) {
        print_usage("resolution must be positive", nullptr);
        return 1;
    }
    if (npts <= 0) {
        print_usage("npoints must be positive", nullptr);
        return 1;
    }
    if (nsets_set && nsets < 0) {
        print_usage("nsets must be non-negative", nullptr);
        return 1;
    }

    SamplerId sid = lookup_sampler(sname);
    if (sid == SM_INVALID) {
        print_usage(sname, ": sampler unknown");
        return 1;
    }

    bool is_io_sm = (sid >= SM_STDIN_BINARY);
    if (nsets_set && !is_io_sm && nsets <= 0) {
        print_usage("nsets must be positive", nullptr);
        return 1;
    }

    // Odd resolution (central DC spike at res/2)
    if ((res & 1) == 0)
        ++res;

    i32 nsets_use = nsets_set ? nsets : (is_io_sm ? 0 : 4);

    usize npix = 0, pbytes = 0;
    if (ckd_mul(&npix, (usize)res, (usize)res) || ckd_mul(&pbytes, npix, sizeof(f32))) {
        c_eprintf("pspec: out of memory\n");
        return 1;
    }

    f32   *pspec = (f32 *)sys_alloc_zero(pbytes);
    Vec2f *pts   = (Vec2f *)sys_alloc_zero((usize)npts * sizeof(Vec2f));
    if (!pspec || !pts) {
        sys_free(pspec);
        sys_free(pts);
        c_eprintf("pspec: out of memory\n");
        return 1;
    }

    sys_parallel_init(0);

    i32 actual_nsets = 0;
    for (;;) {
        i32 seed = (i32)pbrt_mix_bits((u64)(i64)actual_nsets);
        i32 gen_n = 0;
        if (!generate_samples(sid, npts, actual_nsets, seed, pts, &gen_n))
            break;
        ++actual_nsets;

        DftCtx dctx = { pspec, pts, res, gen_n };
        sys_parallel_for(0, res, 1, dft_worker, &dctx);

        if (nsets_use != 0 && actual_nsets == nsets_use)
            break;
    }

    if (actual_nsets > 0) {
        NormCtx nctx = { pspec, (f32)npts * (f32)actual_nsets, res };
        sys_parallel_for(0, res, 16, norm_worker, &nctx);
    }

    sys_parallel_cleanup();
    cleanup_io_state();
    sys_free(pts);

    // Determine output image path & base name (supports --outbase and --outfile *.exr/*.pfm)
    bool write_pfm = false;
    char *base_owned = nullptr;
    if (outfile) {
        if (ends_with_ci(outfile, ".pfm")) {
            write_pfm  = true;
            base_owned = c_strndup(outfile, strlen(outfile) - 4);
        } else if (ends_with_ci(outfile, ".exr")) {
            base_owned = c_strndup(outfile, strlen(outfile) - 4);
        } else {
            base_owned = c_strdup(outfile);
        }
    } else if (outbase) {
        base_owned = c_strdup(outbase);
    } else {
        usize need = strlen(sname) + 64;
        base_owned = (char *)sys_alloc(need);
        if (base_owned)
            c_snprintf(base_owned, need, "%s-%dpts-%dsets", sname, npts, actual_nsets);
    }

    if (!base_owned) {
        sys_free(pspec);
        c_eprintf("pspec: out of memory\n");
        return 1;
    }

    usize blen = strlen(base_owned);
    char *img_path = (char *)sys_alloc(blen + 16);
    char *txt_path = (char *)sys_alloc(blen + 16);
    if (!img_path || !txt_path) {
        sys_free(img_path);
        sys_free(txt_path);
        sys_free(base_owned);
        sys_free(pspec);
        c_eprintf("pspec: out of memory\n");
        return 1;
    }

    if (write_pfm)
        c_snprintf(img_path, blen + 16, "%s.pfm", base_owned);
    else
        c_snprintf(img_path, blen + 16, "%s.exr", base_owned);
    c_snprintf(txt_path, blen + 16, "%s.txt", base_owned);

    CImage img = {
        .width      = res,
        .height     = res,
        .n_channels = 1,
        .fmt        = CIMG_FMT_FLOAT,
        .colorspace = CIMG_CS_SRGB,
        .pixels_f32 = pspec,
        .data_x0    = 0,
        .data_y0    = 0,
        .data_x1    = res,
        .data_y1    = res,
        .full_w     = res,
        .full_h     = res,
    };

    bool img_ok = write_pfm ? c_pfm_write(img_path, &img) : c_exr_write(img_path, &img, false);
    if (!img_ok) {
        c_eprintf("pspec: could not write %s output\n", write_pfm ? "PFM" : "EXR");
        sys_free(img_path);
        sys_free(txt_path);
        sys_free(base_owned);
        sys_free(pspec);
        return 1;
    }

    // Compute radial average power spectrum
    i32 half = res / 2;
    usize hcnt = half > 0 ? (usize)half : 1u;
    f32 *sum_p = (f32 *)sys_alloc_zero(hcnt * sizeof(f32));
    i32 *cnt_p = (i32 *)sys_alloc_zero(hcnt * sizeof(i32));
    if (!sum_p || !cnt_p) {
        sys_free(sum_p);
        sys_free(cnt_p);
        sys_free(img_path);
        sys_free(txt_path);
        sys_free(base_owned);
        sys_free(pspec);
        c_eprintf("pspec: out of memory\n");
        return 1;
    }

    for (i32 y = 0; y < res; ++y) {
        i32 dy = y - half;
        if (dy < 0) dy = -dy;
        usize row = (usize)y * (usize)res;
        for (i32 x = 0; x < res; ++x) {
            i32 dx = x - half;
            if (dx < 0) dx = -dx;
            if (dx == 0 && dy == 0)
                continue;
            i32 bkt = (i32)c_sqrt((f64)((i64)dx * (i64)dx + (i64)dy * (i64)dy));
            if (bkt >= half)
                continue;
            sum_p[bkt] += pspec[row + (usize)x];
            ++cnt_p[bkt];
        }
    }

    StrBuf txt = {};
    for (i32 i = 1; i < half; ++i) {
        f32 avg = sum_p[i] / (f32)cnt_p[i];
        sb_push_i64(&txt, i);
        sb_push_char(&txt, ' ');
        sb_push_f64_fixed6(&txt, (f64)avg);
        sb_push_char(&txt, '\n');
    }

    bool txt_ok = !txt.oom && sys_write_entire_file(txt_path, txt.data ? txt.data : "", txt.len);
    sys_free(txt.data);
    sys_free(sum_p);
    sys_free(cnt_p);
    sys_free(img_path);
    sys_free(txt_path);
    sys_free(base_owned);
    sys_free(pspec);

    if (!txt_ok) {
        c_eprintf("pspec: could not write .txt output\n");
        return 1;
    }
    return 0;
}
