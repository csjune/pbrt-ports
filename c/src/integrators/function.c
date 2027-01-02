// SPDX-License-Identifier: Apache-2.0
#include "function.h"
#include "scene/number.h"
#include "sys/io_fmt.h"
#include "sys/mem.h"
#include "sys/thread.h"

PbrtFunction pbrt_function_make(PbrtFunctionKind kind) {
    PbrtFunction fn = { .kind = kind };
    if (kind == PBRT_FUNCTION_ROTATED_CHECKERBOARD) {
        f64 angle = pbrt_radians(45);
        fn.sine = c_sin(angle);
        fn.cosine = c_cos(angle);
    } else if (kind == PBRT_FUNCTION_GAUSSIAN) {
        f64 integral = c_erf(0.5 / (0.25 * 1.414213562373095));
        fn.gain = 1 / c_sqrt(2 * PBRT_PI * 0.25 * 0.25);
        fn.norm = integral * integral;
    }
    return fn;
}

static Float checker(Float x, Float y) {
    return (((i32)(10 * x) ^ (i32)(10 * y)) & 1) ? 2 : 0;
}

Float pbrt_function_eval(const PbrtFunction *fn, Float x, Float y) {
    switch (fn->kind) {
    case PBRT_FUNCTION_STEP: return x < PBRT_F(0.5) ? 2 : 0;
    case PBRT_FUNCTION_DIAGONAL: return x + y < 1 ? 2 : 0;
    case PBRT_FUNCTION_DISK: {
        Float dx = x - PBRT_F(0.5), dy = y - PBRT_F(0.5);
        return cf_sqrt(dx * dx + dy * dy) < PBRT_F(0.5) ? (Float)(1 / (PBRT_PI * 0.25)) : 0;
    }
    case PBRT_FUNCTION_CHECKERBOARD: return checker(x, y);
    case PBRT_FUNCTION_ROTATED_CHECKERBOARD: {
        Float rx = (Float)(10 + x * fn->cosine - y * fn->sine);
        Float ry = (Float)(10 + x * fn->sine + y * fn->cosine);
        return (Float)(checker(rx, ry) / 1.00006866455078125);
    }
    case PBRT_FUNCTION_GAUSSIAN: {
        f64 dx = x - 0.5, dy = y - 0.5;
        f64 gx = fn->gain * c_exp(-(dx * dx) / 0.125);
        f64 gy = fn->gain * c_exp(-(dy * dy) / 0.125);
        return (Float)(gx * gy / fn->norm);
    }
    }
    return 0;
}

PbrtFunctionAction pbrt_function_action(PbrtSamplerKind kind, i32 n, bool skip_bad) {
    if (skip_bad) {
        if (kind == PBRT_SAMPLER_STRATIFIED) {
            i32 root = (i32)c_sqrt(n);
            if (root * root != n) return PBRT_FUNCTION_SKIP;
        } else if (kind == PBRT_SAMPLER_PADDED_SOBOL) {
            if (n & (n - 1)) return PBRT_FUNCTION_ACCUMULATE;
        } else if (kind == PBRT_SAMPLER_HALTON) {
            while (n > 1 && n % 6 == 0) n /= 6;
            if (n != 1) return PBRT_FUNCTION_ACCUMULATE;
        }
    }
    return PBRT_FUNCTION_REPORT;
}

typedef struct { u32 seed[2]; } PixelKeys;

// Halton draws both dimensions' digit seeds before the Owen hashes. Hash
// randomizers use only the low word, drawn second from the default PCG.
static void initialize_keys(PixelKeys *keys, i64 count, const PbrtSampler *sampler) {
    PbrtRNG rng = pbrt_rng_default();
    bool halton = sampler->kind == PBRT_SAMPLER_HALTON;
    bool permute = halton && sampler->randomize == PBRT_RAND_PERMUTE_DIGITS;
    if (halton && !permute) pbrt_rng_advance(&rng, 2 * count);
    for (i32 d = 0; d < 2; ++d) {
        for (i64 i = 0; i < count; ++i) {
            if (!permute) (void)pbrt_rng_u32(&rng);
            keys[i].seed[d] = pbrt_rng_u32(&rng);
        }
    }
}

Float pbrt_function_qmc(PbrtSamplerKind kind, PbrtRandomizeStrategy mode, i32 index, i32 dim, u32 seed) {
    if (kind == PBRT_SAMPLER_PADDED_SOBOL) return pbrt_sobol_sample(index, dim, mode, seed);
    if (mode == PBRT_RAND_NONE) return pbrt_radical_inverse(dim, (u64)index);
    if (mode != PBRT_RAND_PERMUTE_DIGITS) return pbrt_owen_scrambled_radical_inverse(dim, (u64)index, seed);

    // Only the first two Halton dimensions are needed. Generate each digit
    // directly instead of allocating a full permutation table per pixel.
    u32 base = (u32)(2 + dim), a = (u32)index;
    u64 rev = 0, limit = (~0ULL) / base - base;
    Float inv = PBRT_F(1.0) / (Float)base, weight = 1;
    for (i32 d = 0; 1 - (Float)(base - 1) * weight < 1 && rev < limit; ++d) {
        u32 key = (u32)pbrt_hash_i32_3((i32)base, d, (i32)seed);
        rev = rev * base + (u32)pbrt_permutation_element(a % base, base, key);
        a /= base;
        weight *= inv;
    }
    return cf_min(weight * (Float)rev, PBRT_ONE_MINUS_EPS);
}

typedef struct {
    const PbrtScene *scene;
    PbrtFunction fn;
    PixelKeys *keys;
    f64 *sums;
    i32 width, n, factor, taken;
} FunctionPass;

static f64 stratified(const FunctionPass *pass, i64 pixel) {
    PbrtRNG rng = pbrt_rng_make((u64)pixel, pbrt_mix_bits((u64)pass->n));
    Float total = 0;
    i32 nx = pass->factor, ny = pass->n / nx;
    for (i32 x = 0; x < nx; ++x) {
        for (i32 y = 0; y < ny; ++y) {
            Float u = ((Float)x + pbrt_rng_float(&rng)) / (Float)nx;
            Float v = ((Float)y + pbrt_rng_float(&rng)) / (Float)ny;
            total += pbrt_function_eval(&pass->fn, u, v);
        }
    }
    // This grid replaces all previous ones. Cancel the common MSE divisor.
    return total * (Float)pass->taken / (Float)pass->n;
}

static void evaluate_range(i64 start, i64 end, i32 tid, void *ctx) {
    (void)tid;
    const FunctionPass *pass = ctx;
    PbrtSampler sampler;
    pbrt_sampler_clone(&sampler, &pass->scene->sampler);
    Point2i origin = pass->scene->film.pixel_bounds.pmin;
    for (i64 i = start; i < end; ++i) {
        Vec2f u;
        if (sampler.kind == PBRT_SAMPLER_STRATIFIED) {
            pass->sums[i] = stratified(pass, i);
            continue;
        } else if (sampler.kind == PBRT_SAMPLER_HALTON || sampler.kind == PBRT_SAMPLER_PADDED_SOBOL) {
            PixelKeys key = pass->keys ? pass->keys[i] : (PixelKeys){};
            u.x = pbrt_function_qmc(sampler.kind, sampler.randomize, pass->n - 1, 0, key.seed[0]);
            u.y = pbrt_function_qmc(sampler.kind, sampler.randomize, pass->n - 1, 1, key.seed[1]);
        } else {
            Point2i p = pt2i(origin.x + (i32)(i % pass->width), origin.y + (i32)(i / pass->width));
            pbrt_sampler_start_pixel(&sampler, p, pass->n - 1, 0);
            u = pbrt_sampler_get_pixel_2d(&sampler);
        }
        pass->sums[i] += pbrt_function_eval(&pass->fn, u.x, u.y);
    }
    pbrt_sampler_destroy(&sampler);
}

Float pbrt_function_mse(const f64 *sums, i64 count, i32 taken) {
    f64 error = 0;
    for (i64 i = 0; i < count; ++i) {
        f64 diff = sums[i] / taken - 1;
        error += diff * diff;
    }
    return (Float)(error / (f64)count);
}

// v4's %f is the shortest round-tripping decimal, with exponents below
// -6 in scientific notation. Reuse the scene reader's exact integer
// operations to test both rounding boundaries, including powers of two.
static i32 compare(const PbrtNumberInt *a, const PbrtNumberInt *b) {
    return !number_ge(a, b) ? -1 : !number_ge(b, a) ? 1 : 0;
}

usize pbrt_function_format(char out[32], Float mse) {
    if (mse == 0) {
        out[0] = '0'; out[1] = 0;
        return 1;
    }
    if (!(mse > 0 && mse < 10)) return 0; // All six functions are bounded by 3.
    const i32 bits = sizeof(Float) == 4 ? 23 : 52;
    const i32 bias = sizeof(Float) == 4 ? 127 : 1023;
    u64 raw = Float_to_bits(mse), hidden = 1ULL << bits;
    i32 exponent = (i32)(raw >> bits);
    u64 fraction = raw & (hidden - 1), m = exponent ? fraction + hidden : fraction;
    i32 shift = bias + bits + 2 - (exponent ? exponent : 1);
    PbrtNumberInt rem = { .limb = { (u32)(m << 2), (u32)(m >> 30) }, .n = m >> 30 ? 2 : 1 };
    PbrtNumberInt den = { .n = 1 + (shift >> 5) };
    den.limb[shift >> 5] = 1u << (shift & 31);
    PbrtNumberInt lo = { .limb = { !fraction && exponent > 1 ? 1u : 2u }, .n = 1 };
    PbrtNumberInt hi = { .limb = { 2 }, .n = 1 };
    i32 power = 0, count = 0;
    char digits[18];
    for (;;) {
        if (count || !number_ge(&rem, &den)) {
            number_mul_add(&rem, 10, 0);
            number_mul_add(&lo, 10, 0);
            number_mul_add(&hi, 10, 0);
            if (!count) { --power; continue; }
        }
        i32 digit = 0;
        while (number_ge(&rem, &den)) {
            number_subtract(&rem, &den);
            ++digit;
        }
        digits[count++] = (char)('0' + digit);
        PbrtNumberInt rest = den;
        number_subtract(&rest, &rem);
        bool down = compare(&rem, &lo) < ((m & 1) ? 0 : 1);
        bool up = compare(&rest, &hi) < ((m & 1) ? 0 : 1);
        if (!down && !up) continue;
        i32 side = compare(&rem, &rest);
        if (up && (!down || side > 0 || (side == 0 && (digit & 1)))) {
            while (count && digits[count - 1] == '9') --count;
            if (!count) {
                ++power;
                digits[count++] = '1';
            } else ++digits[count - 1];
        }
        break;
    }
    char *p = out;
    if (power < 0 && power >= -6) {
        *p++ = '0'; *p++ = '.';
        for (i32 i = -1; i > power; --i) *p++ = '0';
        memcpy(p, digits, (usize)count);
        p += count;
    } else {
        *p++ = digits[0];
        if (count > 1) {
            *p++ = '.';
            memcpy(p, digits + 1, (usize)count - 1);
            p += count - 1;
        }
        if (power < -6) p += c_snprintf(p, 10, "e%d", power);
    }
    *p = 0;
    return (usize)(p - out);
}

static const char *write_preview(const PbrtFunction *fn, const char *path, i32 width, i32 height) {
    PbrtRNG rng = pbrt_rng_default();
    usize len = strlen(path);
    bool png = len >= 4 && path[len - 4] == '.' && (path[len - 3] | 32) == 'p' &&
               (path[len - 2] | 32) == 'n' && (path[len - 1] | 32) == 'g';
    CImage image = { .width = width, .height = height, .n_channels = 1,
                     .fmt = png ? CIMG_FMT_U8 : CIMG_FMT_FLOAT, .u8_encoding = CIMG_ENC_SRGB };
    usize count = (usize)width * (usize)height;
    if (png) image.pixels_u8 = sys_alloc(count);
    else image.pixels_f32 = sys_alloc(count * sizeof(f32));
    if (!image.pixels_u8 && !image.pixels_f32) return "out of memory";
    for (i32 y = 0; y < height; ++y) {
        for (i32 x = 0; x < width; ++x) {
            Float sum = 0;
            for (i32 i = 0; i < 256; ++i) {
                Float u = ((Float)x + pbrt_rng_float(&rng)) / (Float)width;
                Float v = ((Float)y + pbrt_rng_float(&rng)) / (Float)height;
                sum += pbrt_function_eval(fn, u, v);
            }
            usize i = (usize)y * (usize)width + (usize)x;
            f32 value = (f32)(sum / 256);
            if (png) {
                f32 dither = (f32)pbrt_blue_noise(0, pt2i(x, y)) - 0.5f;
                Float q = 255 * pbrt_encode_srgb(value) + dither;
                image.pixels_u8[i] = value <= 0 ? 0 : value >= 1 ? 255 :
                    (u8)i32_clamp((i32)c_floor((f64)q + 0.5), 0, 255);
            } else image.pixels_f32[i] = value;
        }
    }
    const char *error = c_image_write_error(path, &image);
    c_image_free(&image);
    return error;
}

bool pbrt_integrate_function(const PbrtScene *scene) {
    Bounds2i bounds = scene->film.pixel_bounds;
    i32 width = bounds.pmax.x - bounds.pmin.x, height = bounds.pmax.y - bounds.pmin.y;
    i64 count = (i64)width * height;
    const PbrtIntegratorConfig *cfg = &scene->integrator;
    const PbrtSampler *sampler = &scene->sampler;
    if (width <= 0 || height <= 0 || count > INT32_MAX || sampler->spp <= 0) return false;
    FunctionPass pass = { .scene = scene, .width = width, .fn = pbrt_function_make(cfg->function_kind) };
    if (cfg->function_image) {
        const char *error = write_preview(&pass.fn, cfg->function_image, width, height);
        if (error) {
            c_eprintf("pbrt: failed to write image \"%s\": %s\n", cfg->function_image, error);
            return false;
        }
    }

    bool ok = false;
    char *report = nullptr;
    usize len = 0, cap = 0;
    pass.sums = sys_alloc_zero((usize)count * sizeof(f64));
    if (!pass.sums) goto done;
    if ((sampler->kind == PBRT_SAMPLER_HALTON || sampler->kind == PBRT_SAMPLER_PADDED_SOBOL) &&
        sampler->randomize != PBRT_RAND_NONE) {
        pass.keys = sys_alloc((usize)count * sizeof(PixelKeys));
        if (!pass.keys) goto done;
        initialize_keys(pass.keys, count, sampler);
    }

    for (i32 index = 0; index < sampler->spp; ++index) {
        pass.n = index + 1;
        PbrtFunctionAction action = pbrt_function_action(sampler->kind, pass.n, cfg->function_skip_bad);
        if (action == PBRT_FUNCTION_SKIP) continue;
        ++pass.taken;
        if (sampler->kind == PBRT_SAMPLER_STRATIFIED) {
            pass.factor = (i32)c_sqrt(pass.n);
            while (pass.n % pass.factor) --pass.factor;
        }
        sys_parallel_for(0, count, 256, evaluate_range, &pass);
        if (action == PBRT_FUNCTION_REPORT) {
            char value[32];
            if (!pbrt_function_format(value, pbrt_function_mse(pass.sums, count, pass.taken))) goto done;
            if (cap - len < 48) {
                cap = cap ? 2 * cap : 1024;
                char *next = sys_realloc(report, cap);
                if (!next) goto done;
                report = next;
            }
            len += c_snprintf(report + len, cap - len, "%d %s\n", pass.n, value);
        }
    }
    f64 sum = 0;
    for (i64 i = 0; i < count; ++i) sum += pass.sums[i];
    f64 avg = sum / ((f64)count * pass.taken);
    if (avg < 0.999 || avg > 1.001)
        c_eprintf("pbrt: warning: Average estimate is %.17g, which is suspiciously far from 1.\n", avg);
    ok = sys_write_entire_file(cfg->function_output, report, len);
done:
    if (!ok) c_eprintf("pbrt: failed to generate %s\n", cfg->function_output);
    sys_free(report);
    sys_free(pass.keys);
    sys_free(pass.sums);
    return ok;
}
