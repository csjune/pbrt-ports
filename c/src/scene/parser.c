// c/src/scene/parser.c — Zero-CRT C23 PBRT-v4 Scene Parser, Typed Param Accessors & Formatter.
// Implements complete PBRT-v4 directive dispatch, #556 fixes, normalized Include cycle detection,
// Import hooks, and --format / --upgrade / --toply FormattingParserTarget.
#include "scene/parser.h"
#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"

// ============================================================================
// 1. Parameter Type Classification & PbrtParamList Typed Accessors
// ============================================================================

const char *pbrt_param_type_name(PbrtParamType type) {
    switch (type) {
        case PBRT_PARAM_BOOL:      return "bool";
        case PBRT_PARAM_INTEGER:   return "integer";
        case PBRT_PARAM_FLOAT:     return "float";
        case PBRT_PARAM_POINT2:    return "point2";
        case PBRT_PARAM_VECTOR2:   return "vector2";
        case PBRT_PARAM_POINT3:    return "point3";
        case PBRT_PARAM_VECTOR3:   return "vector3";
        case PBRT_PARAM_NORMAL3:   return "normal";
        case PBRT_PARAM_SPECTRUM:  return "spectrum";
        case PBRT_PARAM_RGB:       return "rgb";
        case PBRT_PARAM_BLACKBODY: return "blackbody";
        case PBRT_PARAM_TEXTURE:   return "texture";
        case PBRT_PARAM_STRING:    return "string";
        default:                   return "unknown";
    }
}

PBRT_INLINE bool slice_eq(const char *s, usize len, const char *lit) {
    usize n = strlen(lit);
    return len == n && memcmp(s, lit, n) == 0;
}

PbrtParamType pbrt_param_type_from_str(const char *s, usize len) {
    if (!s || len == 0)
        return PBRT_PARAM_UNKNOWN;
    switch (s[0]) {
        case 'b':
            if (slice_eq(s, len, "bool"))      return PBRT_PARAM_BOOL;
            if (slice_eq(s, len, "blackbody")) return PBRT_PARAM_BLACKBODY;
            return PBRT_PARAM_UNKNOWN;
        case 'c':
            if (slice_eq(s, len, "color"))     return PBRT_PARAM_RGB;
            return PBRT_PARAM_UNKNOWN;
        case 'f':
            if (slice_eq(s, len, "float"))     return PBRT_PARAM_FLOAT;
            return PBRT_PARAM_UNKNOWN;
        case 'i':
            if (slice_eq(s, len, "integer"))   return PBRT_PARAM_INTEGER;
            return PBRT_PARAM_UNKNOWN;
        case 'n':
            if (slice_eq(s, len, "normal") || slice_eq(s, len, "normal3"))
                return PBRT_PARAM_NORMAL3;
            return PBRT_PARAM_UNKNOWN;
        case 'p':
            if (slice_eq(s, len, "point3") || slice_eq(s, len, "point"))
                return PBRT_PARAM_POINT3;
            if (slice_eq(s, len, "point2"))    return PBRT_PARAM_POINT2;
            return PBRT_PARAM_UNKNOWN;
        case 'r':
            if (slice_eq(s, len, "rgb"))       return PBRT_PARAM_RGB;
            return PBRT_PARAM_UNKNOWN;
        case 's':
            if (slice_eq(s, len, "string"))    return PBRT_PARAM_STRING;
            if (slice_eq(s, len, "spectrum"))  return PBRT_PARAM_SPECTRUM;
            return PBRT_PARAM_UNKNOWN;
        case 't':
            if (slice_eq(s, len, "texture"))   return PBRT_PARAM_TEXTURE;
            return PBRT_PARAM_UNKNOWN;
        case 'v':
            if (slice_eq(s, len, "vector3") || slice_eq(s, len, "vector"))
                return PBRT_PARAM_VECTOR3;
            if (slice_eq(s, len, "vector2"))   return PBRT_PARAM_VECTOR2;
            return PBRT_PARAM_UNKNOWN;
        default:
            return PBRT_PARAM_UNKNOWN;
    }
}

PBRT_INLINE bool param_type_is_float_only(PbrtParamType t) {
    switch (t) {
        case PBRT_PARAM_FLOAT:
        case PBRT_PARAM_POINT2:
        case PBRT_PARAM_VECTOR2:
        case PBRT_PARAM_POINT3:
        case PBRT_PARAM_VECTOR3:
        case PBRT_PARAM_NORMAL3:
        case PBRT_PARAM_RGB:
        case PBRT_PARAM_BLACKBODY:
            return true;
        default:
            return false;
    }
}

PbrtParsedParam *pbrt_param_find(const PbrtParamList *pl, const char *name) {
    if (!pl || !pl->params || !name)
        return nullptr;
    for (u32 i = pl->count; i-- > 0;) {
        PbrtParsedParam *p = &pl->params[i];
        if (p->name && c_streq(p->name, name))
            return p;
    }
    return nullptr;
}

PbrtParsedParam *pbrt_param_find_typed(const PbrtParamList *pl, const char *name,
                                       PbrtParamType type) {
    if (!pl || !pl->params || !name)
        return nullptr;
    for (u32 i = pl->count; i-- > 0;) {
        PbrtParsedParam *p = &pl->params[i];
        if (p->type == type && p->name && c_streq(p->name, name))
            return p;
    }
    return nullptr;
}

static bool string_looks_like_path(const char *s) {
    if (!s)
        return false;
    for (const char *p = s; *p; ++p) {
        if (*p == '/' || *p == '\\' || *p == '.')
            return true;
    }
    return false;
}

PbrtParsedParam *pbrt_param_find_spectrum(const PbrtParamList *pl, const char *name,
                                          PbrtSpectrumKind *out_kind) {
    if (out_kind)
        *out_kind = PBRT_SPEC_NONE;
    if (!pl || !pl->params || !name)
        return nullptr;

    for (u32 i = pl->count; i-- > 0;) {
        PbrtParsedParam *p = &pl->params[i];
        if (!p->name || !c_streq(p->name, name))
            continue;
        switch (p->type) {
            case PBRT_PARAM_RGB:
                if (p->val_kind == PBRT_VAL_FLOAT && p->count >= 3) {
                    p->used = true;
                    if (out_kind) *out_kind = PBRT_SPEC_RGB;
                    return p;
                }
                break;
            case PBRT_PARAM_BLACKBODY:
                if (p->val_kind == PBRT_VAL_FLOAT && p->count >= 1) {
                    p->used = true;
                    if (out_kind) *out_kind = PBRT_SPEC_BLACKBODY;
                    return p;
                }
                break;
            case PBRT_PARAM_SPECTRUM:
                if (p->val_kind == PBRT_VAL_FLOAT && p->count >= 2) {
                    p->used = true;
                    if (out_kind) *out_kind = PBRT_SPEC_INLINE_PAIRS;
                    return p;
                }
                if (p->val_kind == PBRT_VAL_STRING && p->count >= 1 && p->values.strings[0]) {
                    p->used = true;
                    if (out_kind) {
                        *out_kind = string_looks_like_path(p->values.strings[0])
                                        ? PBRT_SPEC_FILENAME
                                        : PBRT_SPEC_NAMED;
                    }
                    return p;
                }
                break;
            case PBRT_PARAM_TEXTURE:
                if (p->val_kind == PBRT_VAL_STRING && p->count >= 1 && p->values.strings[0]) {
                    p->used = true;
                    if (out_kind) *out_kind = PBRT_SPEC_TEXTURE;
                    return p;
                }
                break;
            default:
                break;
        }
    }
    return nullptr;
}

Float pbrt_param_get_one_float(const PbrtParamList *pl, const char *name, Float def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 1)
        return def;
    p->used = true;
    return p->values.floats[0];
}

i32 pbrt_param_get_one_int(const PbrtParamList *pl, const char *name, i32 def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_INTEGER);
    if (!p || p->val_kind != PBRT_VAL_INT || p->count < 1)
        return def;
    p->used = true;
    return p->values.ints[0];
}

bool pbrt_param_get_one_bool(const PbrtParamList *pl, const char *name, bool def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_BOOL);
    if (!p || p->val_kind != PBRT_VAL_BOOL || p->count < 1)
        return def;
    p->used = true;
    return p->values.bools[0] != 0;
}

const char *pbrt_param_get_one_string(const PbrtParamList *pl, const char *name, const char *def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_STRING);
    if (!p || p->val_kind != PBRT_VAL_STRING || p->count < 1)
        return def;
    p->used = true;
    return p->values.strings[0];
}

Vec2f pbrt_param_get_one_point2(const PbrtParamList *pl, const char *name, Vec2f def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_POINT2);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 2)
        return def;
    p->used = true;
    return (Vec2f){ p->values.floats[0], p->values.floats[1] };
}

Vec2f pbrt_param_get_one_vector2(const PbrtParamList *pl, const char *name, Vec2f def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_VECTOR2);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 2)
        return def;
    p->used = true;
    return (Vec2f){ p->values.floats[0], p->values.floats[1] };
}

Vec3f pbrt_param_get_one_point3(const PbrtParamList *pl, const char *name, Vec3f def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_POINT3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3)
        return def;
    p->used = true;
    return (Vec3f){ p->values.floats[0], p->values.floats[1], p->values.floats[2] };
}

Vec3f pbrt_param_get_one_vector3(const PbrtParamList *pl, const char *name, Vec3f def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_VECTOR3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3)
        return def;
    p->used = true;
    return (Vec3f){ p->values.floats[0], p->values.floats[1], p->values.floats[2] };
}

Vec3f pbrt_param_get_one_normal3(const PbrtParamList *pl, const char *name, Vec3f def) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_NORMAL3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3)
        return def;
    p->used = true;
    return (Vec3f){ p->values.floats[0], p->values.floats[1], p->values.floats[2] };
}

Vec3f pbrt_param_get_one_rgb(const PbrtParamList *pl, const char *name, Vec3f def,
                             bool *out_found) {
    if (out_found)
        *out_found = false;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_RGB);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3)
        return def;
    p->used = true;
    if (out_found)
        *out_found = true;
    return (Vec3f){ p->values.floats[0], p->values.floats[1], p->values.floats[2] };
}

const char *pbrt_param_get_texture(const PbrtParamList *pl, const char *name) {
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_TEXTURE);
    if (!p || p->val_kind != PBRT_VAL_STRING || p->count < 1)
        return nullptr;
    p->used = true;
    return p->values.strings[0];
}

const Float *pbrt_param_get_floats(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count == 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count;
    return p->values.floats;
}

const i32 *pbrt_param_get_ints(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_INTEGER);
    if (!p || p->val_kind != PBRT_VAL_INT || p->count == 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count;
    return p->values.ints;
}

const u8 *pbrt_param_get_bools(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_BOOL);
    if (!p || p->val_kind != PBRT_VAL_BOOL || p->count == 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count;
    return p->values.bools;
}

const char *const *pbrt_param_get_strings(const PbrtParamList *pl, const char *name,
                                          u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_STRING);
    if (!p || p->val_kind != PBRT_VAL_STRING || p->count == 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count;
    return p->values.strings;
}

const Vec2f *pbrt_param_get_point2s(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_POINT2);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 2 || (p->count % 2u) != 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count / 2u;
    return (const Vec2f *)p->values.floats;
}

const Vec2f *pbrt_param_get_vector2s(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_VECTOR2);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 2 || (p->count % 2u) != 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count / 2u;
    return (const Vec2f *)p->values.floats;
}

const Vec3f *pbrt_param_get_point3s(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_POINT3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3 || (p->count % 3u) != 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count / 3u;
    return (const Vec3f *)p->values.floats;
}

const Vec3f *pbrt_param_get_vector3s(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_VECTOR3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3 || (p->count % 3u) != 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count / 3u;
    return (const Vec3f *)p->values.floats;
}

const Vec3f *pbrt_param_get_normal3s(const PbrtParamList *pl, const char *name, u32 *out_count) {
    if (out_count) *out_count = 0;
    PbrtParsedParam *p = pbrt_param_find_typed(pl, name, PBRT_PARAM_NORMAL3);
    if (!p || p->val_kind != PBRT_VAL_FLOAT || p->count < 3 || (p->count % 3u) != 0)
        return nullptr;
    p->used = true;
    if (out_count) *out_count = p->count / 3u;
    return (const Vec3f *)p->values.floats;
}

bool pbrt_param_has_unused(const PbrtParamList *pl, const PbrtParsedParam **out_first_unused) {
    if (out_first_unused)
        *out_first_unused = nullptr;
    if (!pl || !pl->params)
        return false;
    // Report in lookup order, as ParameterDictionary::ReportUnused does.
    for (u32 i = pl->count; i-- > 0;) {
        const PbrtParsedParam *p = &pl->params[i];
        if (p->used || p->may_be_unused)
            continue;
        // Shadowed by a later declaration of the same (type, name) that was used (matches pbrt-v4)
        bool shadowed = false;
        for (u32 j = i + 1; j < pl->count; ++j) {
            const PbrtParsedParam *q = &pl->params[j];
            if (q->used && !q->may_be_unused && q->type == p->type && c_streq(q->name, p->name)) {
                shadowed = true;
                break;
            }
        }
        if (!shadowed) {
            if (out_first_unused)
                *out_first_unused = p;
            return true;
        }
    }
    return false;
}

// ============================================================================
// 2. Parser Context, Include Stack & Normalized Cycle Detection
// ============================================================================

constexpr u32 PBRT_MAX_INCLUDE_DEPTH = 64;

typedef struct {
    PbrtLexer lex;
    char     *dir;        // directory of this file for resolving relative includes
    char     *canon_path; // canonical normalized absolute path (for cycle detection)
    u64       dev;
    u64       ino;
    bool      import_scope;
} IncludeFrame;

typedef struct {
    IncludeFrame      stack[PBRT_MAX_INCLUDE_DEPTH];
    u32               depth;
    char             *root_dir;
    PbrtParserTarget *target;
    SysArena          pl_arena;
    SysArena          fname_arena;
    PbrtParseError   *err;
    bool              failed;
} ParseCtx;

static const char *copy_tok_snip(char buf[65], const char *s, usize len) {
    usize n = len < 64 ? len : 64;
    if (n > 0 && s)
        memcpy(buf, s, n);
    buf[n] = '\0';
    return buf;
}

static void ctx_set_err(ParseCtx *ctx, PbrtFileLoc loc, const char *fmt, ...)
    __attribute__((format(printf, 3, 4)));

static void ctx_set_err(ParseCtx *ctx, PbrtFileLoc loc, const char *fmt, ...) {
    ctx->failed = true;
    if (!ctx->err || ctx->err->has_error)
        return;
    ctx->err->has_error = true;
    pbrt_parse_error_set_loc(ctx->err, loc);
    va_list ap;
    va_start(ap, fmt);
    (void)c_vsnprintf(ctx->err->message, sizeof(ctx->err->message), fmt, ap);
    va_end(ap);
}

static char *arena_strndup(SysArena *a, const char *s, usize n) {
    char *dst = (char *)sys_arena_alloc(a, n + 1, 1);
    if (!dst)
        return nullptr;
    if (n > 0)
        memcpy(dst, s, n);
    dst[n] = '\0';
    return dst;
}

static char *make_canonical_path(const char *path) {
    if (!path || !path[0])
        return c_strdup(".");
    bool is_drive = ((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z')) && path[1] == ':';
    if (path[0] == '/' || path[0] == '\\' || is_drive)
        return c_path_normalize(path);
    char cwd[4096];
    isize r = sys_getcwd(cwd, sizeof(cwd));
    if (r > 0) {
        char *joined = c_path_join(cwd, path);
        if (!joined)
            return c_path_normalize(path);
        char *norm = c_path_normalize(joined);
        sys_free(joined);
        return norm;
    }
    return c_path_normalize(path);
}

static void stat_file_id(const char *path, u64 *out_dev, u64 *out_ino) {
    *out_dev = 0;
    *out_ino = 0;
    if (!path || c_streq(path, "-"))
        return;
    (void)sys_file_id(path, out_dev, out_ino);
}

static void ctx_pop_frame(ParseCtx *ctx) {
    if (ctx->depth == 0)
        return;
    --ctx->depth;
    IncludeFrame *f = &ctx->stack[ctx->depth];
    pbrt_lexer_close(&f->lex);
    sys_free(f->dir);
    sys_free(f->canon_path);
    memset(f, 0, sizeof(*f));
}

static void ctx_cleanup(ParseCtx *ctx) {
    while (ctx->depth > 0)
        ctx_pop_frame(ctx);
    sys_free(ctx->root_dir);
    ctx->root_dir = nullptr;
    if (ctx->err)
        ctx->err->loc.filename = ctx->err->filename[0] ? ctx->err->filename : nullptr;
    sys_arena_destroy(&ctx->pl_arena);
    sys_arena_destroy(&ctx->fname_arena);
}

static bool ctx_check_include_cycle(ParseCtx *ctx, const char *canon, u64 dev, u64 ino,
                                    const char *display_path, PbrtFileLoc loc) {
    for (u32 i = 0; i < ctx->depth; ++i) {
        const IncludeFrame *f = &ctx->stack[i];
        if ((!ino || !f->ino) && f->canon_path && canon && c_streq(f->canon_path, canon)) {
            ctx_set_err(ctx, loc, "%s: recursive Include of file", display_path);
            return false;
        }
        if (ino != 0 && f->ino == ino && f->dev == dev) {
            ctx_set_err(ctx, loc, "%s: recursive Include of file", display_path);
            return false;
        }
    }
    return true;
}

static bool ctx_push_file(ParseCtx *ctx, const char *path, PbrtFileLoc inc_loc) {
    if (ctx->depth >= PBRT_MAX_INCLUDE_DEPTH) {
        ctx_set_err(ctx, inc_loc, "%s: maximum Include depth (%u) exceeded",
                    path, PBRT_MAX_INCLUDE_DEPTH);
        return false;
    }

    char *canon = c_streq(path, "-") ? c_strdup("<stdin>") : make_canonical_path(path);
    u64 dev = 0, ino = 0;
    stat_file_id(path, &dev, &ino);

    if (!ctx_check_include_cycle(ctx, canon, dev, ino, path, inc_loc)) {
        sys_free(canon);
        return false;
    }

    IncludeFrame *f = &ctx->stack[ctx->depth];
    memset(f, 0, sizeof(*f));

    PbrtParseError open_err = {};
    if (!pbrt_lexer_open_file(&f->lex, path, &open_err)) {
        sys_free(canon);
        if (open_err.has_error)
            ctx_set_err(ctx, inc_loc.filename ? inc_loc : open_err.loc, "%s", open_err.message);
        else
            ctx_set_err(ctx, inc_loc, "%s: unable to open file", path);
        return false;
    }

    // Intern filename into fname_arena so PbrtFileLoc.filename outlives include pop
    const char *stable_fn = arena_strndup(&ctx->fname_arena, f->lex.filename, strlen(f->lex.filename));
    if (stable_fn) {
        if (f->lex.owns_filename)
            sys_free((void *)(uintptr_t)f->lex.filename);
        f->lex.filename      = stable_fn;
        f->lex.owns_filename = false;
    }

    f->lex.emit_comments = (ctx->target && ctx->target->on_comment != nullptr);
    f->dir        = c_streq(path, "-") ? c_strdup(".") : c_path_dirname(path);
    f->canon_path = canon;
    f->dev        = dev;
    f->ino        = ino;
    ++ctx->depth;
    return true;
}

static bool ctx_push_memory(ParseCtx *ctx, const char *src, usize len, const char *filename) {
    if (ctx->depth >= PBRT_MAX_INCLUDE_DEPTH) {
        ctx_set_err(ctx, (PbrtFileLoc){ filename, 1, 1 }, "maximum include depth exceeded");
        return false;
    }
    IncludeFrame *f = &ctx->stack[ctx->depth];
    memset(f, 0, sizeof(*f));

    const char *fn = filename ? filename : "<string>";
    const char *stable_fn = arena_strndup(&ctx->fname_arena, fn, strlen(fn));
    PbrtParseError init_err = {};
    if (!pbrt_lexer_init_memory(&f->lex, src, len, stable_fn ? stable_fn : fn, &init_err)) {
        ctx_set_err(ctx, init_err.loc, "%s", init_err.message);
        return false;
    }
    f->lex.emit_comments = (ctx->target && ctx->target->on_comment != nullptr);
    f->dir        = c_strdup(".");
    f->canon_path = nullptr;
    ++ctx->depth;
    return true;
}

static PbrtToken ctx_next_token(ParseCtx *ctx, bool required) {
    for (;;) {
        if (ctx->depth == 0) {
            PbrtFileLoc eof_loc = { "<eof>", 1, 1 };
            if (required)
                ctx_set_err(ctx, eof_loc, "premature end of file");
            return (PbrtToken){ .kind = PBRT_TOK_EOF, .loc = eof_loc };
        }

        PbrtLexer *lex = &ctx->stack[ctx->depth - 1].lex;
        PbrtToken tok = pbrt_lexer_next(lex);

        if (PBRT_UNLIKELY(tok.kind == PBRT_TOK_ERROR)) {
            ctx_set_err(ctx, lex->err.loc, "%s", lex->err.message);
            return tok;
        }
        if (PBRT_UNLIKELY(tok.kind == PBRT_TOK_EOF)) {
            PbrtFileLoc last_loc = tok.loc;
            // Parameter lookahead can reach EOF before dispatching the last
            // directive. Finish it inside the imported graphics state.
            if (ctx->stack[ctx->depth - 1].import_scope) {
                if (required) ctx_set_err(ctx, last_loc, "premature end of file");
                return tok;
            }
            ctx_pop_frame(ctx);
            if (ctx->depth == 0) {
                if (required)
                    ctx_set_err(ctx, last_loc, "premature end of file");
                return (PbrtToken){ .kind = PBRT_TOK_EOF, .loc = last_loc };
            }
            continue;
        }
        if (PBRT_UNLIKELY(tok.kind == PBRT_TOK_COMMENT)) {
            if (ctx->target && ctx->target->on_comment)
                ctx->target->on_comment(ctx->target->user, tok.ptr, tok.len, tok.loc);
            continue;
        }
        return tok;
    }
}

static void ctx_unget_token(ParseCtx *ctx, PbrtToken tok) {
    if (ctx->depth > 0)
        pbrt_lexer_unget(&ctx->stack[ctx->depth - 1].lex, tok);
}

static bool ctx_expect_string(ParseCtx *ctx, const char **out_str) {
    PbrtToken t = ctx_next_token(ctx, true);
    if (ctx->failed)
        return false;
    if (t.kind != PBRT_TOK_STRING) {
        char snip[65];
        ctx_set_err(ctx, t.loc, "\"%s\": expected quoted string",
                    copy_tok_snip(snip, t.ptr, t.len));
        return false;
    }
    char *s = arena_strndup(&ctx->pl_arena, t.ptr, t.len);
    if (!s) {
        ctx_set_err(ctx, t.loc, "out of memory");
        return false;
    }
    *out_str = s;
    return true;
}

static bool ctx_expect_float(ParseCtx *ctx, Float *out_val) {
    PbrtToken t = ctx_next_token(ctx, true);
    if (ctx->failed)
        return false;
    if (t.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_f32(t.ptr, t.len, out_val)) {
        char snip[65];
        ctx_set_err(ctx, t.loc, "\"%s\": expected floating-point value",
                    copy_tok_snip(snip, t.ptr, t.len));
        return false;
    }
    return true;
}

// ============================================================================
// 3. Typed Parameter List Parser (with Fast Array Paths & Strict #556 Checks)
// ============================================================================

static bool param_list_push(PbrtParamList *pl, SysArena *arena, PbrtParsedParam param) {
    if (pl->count == pl->cap) {
        u32 ncap = pl->cap ? pl->cap * 2 : 16;
        PbrtParsedParam *np = (PbrtParsedParam *)sys_arena_alloc(
            arena, (usize)ncap * sizeof(PbrtParsedParam), alignof(PbrtParsedParam));
        if (!np)
            return false;
        if (pl->count > 0)
            memcpy(np, pl->params, (usize)pl->count * sizeof(PbrtParsedParam));
        pl->params = np;
        pl->cap    = ncap;
    }
    pl->params[pl->count++] = param;
    return true;
}

static bool parse_bool_token(PbrtToken t, bool upgrade_mode, u8 *out) {
    if (t.kind == PBRT_TOK_IDENT) {
        if (pbrt_tok_eq(t, "true"))  { *out = 1; return true; }
        if (pbrt_tok_eq(t, "false")) { *out = 0; return true; }
        return false;
    }
    if (upgrade_mode && t.kind == PBRT_TOK_STRING) {
        if (pbrt_tok_eq(t, "true"))  { *out = 1; return true; }
        if (pbrt_tok_eq(t, "false")) { *out = 0; return true; }
    }
    return false;
}

// Generic growable staging helper for non-fast-path arrays (strings, bools, spectrum, or comment-mode)
typedef struct {
    u8   *data;
    u32   count;
    u32   cap;
    usize elem_sz;
    bool  on_heap;
} StageVec;

static bool stage_push(StageVec *sv, void *stack_buf, u32 stack_cap, const void *elem) {
    if (sv->count == sv->cap) {
        u32 ncap = sv->cap ? sv->cap * 2 : stack_cap;
        if (!sv->on_heap && sv->data == nullptr) {
            sv->data = (u8 *)stack_buf;
            sv->cap  = stack_cap;
        } else {
            if (ncap <= sv->cap || ncap > (1u << 28))
                return false;
            u8 *nb;
            if (!sv->on_heap) {
                nb = (u8 *)sys_alloc((usize)ncap * sv->elem_sz);
                if (nb && sv->count > 0)
                    memcpy(nb, sv->data, (usize)sv->count * sv->elem_sz);
            } else {
                nb = (u8 *)sys_realloc(sv->data, (usize)ncap * sv->elem_sz);
            }
            if (!nb)
                return false;
            sv->data    = nb;
            sv->cap     = ncap;
            sv->on_heap = true;
        }
    }
    memcpy(sv->data + (usize)sv->count * sv->elem_sz, elem, sv->elem_sz);
    ++sv->count;
    return true;
}

static void stage_free(StageVec *sv) {
    if (sv->on_heap && sv->data)
        sys_free(sv->data);
    sv->data    = nullptr;
    sv->on_heap = false;
}

static bool parse_bracketed_general(ParseCtx *ctx, PbrtParsedParam *param, PbrtFileLoc lbrack_loc) {
    const bool upgrade = ctx->target && ctx->target->upgrade_mode;

    Float         f_stack[64];
    i32         i_stack[64];
    u8          b_stack[64];
    const char *s_stack[64];

    StageVec sv = {};
    void *stack_ptr = nullptr;
    u32   stack_cap = 64;

    PbrtValKind locked_kind = PBRT_VAL_NONE;
    if (param->type == PBRT_PARAM_BOOL) {
        locked_kind = PBRT_VAL_BOOL;
        sv.elem_sz  = sizeof(u8);
        stack_ptr   = b_stack;
    } else if (param->type == PBRT_PARAM_INTEGER) {
        locked_kind = PBRT_VAL_INT;
        sv.elem_sz  = sizeof(i32);
        stack_ptr   = i_stack;
    } else if (param_type_is_float_only(param->type)) {
        locked_kind = PBRT_VAL_FLOAT;
        sv.elem_sz  = sizeof(Float);
        stack_ptr   = f_stack;
    } else if (param->type == PBRT_PARAM_STRING || param->type == PBRT_PARAM_TEXTURE) {
        locked_kind = PBRT_VAL_STRING;
        sv.elem_sz  = sizeof(const char *);
        stack_ptr   = s_stack;
    } else if (param->type == PBRT_PARAM_SPECTRUM) {
        // Locked by first element (either FLOAT pairs or STRING name/filename)
        locked_kind = PBRT_VAL_NONE;
    }

    for (;;) {
        PbrtToken et = ctx_next_token(ctx, true);
        if (ctx->failed) {
            stage_free(&sv);
            return false;
        }
        if (et.kind == PBRT_TOK_RBRACK)
            break;
        if (et.kind == PBRT_TOK_LBRACK) {
            stage_free(&sv);
            ctx_set_err(ctx, et.loc, "unexpected '[' inside parameter array");
            return false;
        }

        if (locked_kind == PBRT_VAL_NONE) {
            // First element of a "spectrum" array determines FLOAT vs STRING
            if (et.kind == PBRT_TOK_STRING) {
                locked_kind = PBRT_VAL_STRING;
                sv.elem_sz  = sizeof(const char *);
                stack_ptr   = s_stack;
            } else if (et.kind == PBRT_TOK_IDENT) {
                locked_kind = PBRT_VAL_FLOAT;
                sv.elem_sz  = sizeof(Float);
                stack_ptr   = f_stack;
            } else {
                stage_free(&sv);
                ctx_set_err(ctx, et.loc, "expected string or numeric value for spectrum");
                return false;
            }
        }

        switch (locked_kind) {
            case PBRT_VAL_BOOL: {
                u8 bv = 0;
                if (!parse_bool_token(et, upgrade, &bv)) {
                    stage_free(&sv);
                    char snip[65];
                    ctx_set_err(ctx, et.loc, "\"%s\": expected boolean value",
                                copy_tok_snip(snip, et.ptr, et.len));
                    return false;
                }
                if (!stage_push(&sv, stack_ptr, stack_cap, &bv)) {
                    stage_free(&sv);
                    ctx_set_err(ctx, et.loc, "out of memory");
                    return false;
                }
                break;
            }
            case PBRT_VAL_INT: {
                i32 iv = 0;
                if (et.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_i32(et.ptr, et.len, &iv)) {
                    stage_free(&sv);
                    char snip[65];
                    ctx_set_err(ctx, et.loc, "\"%s\": expected 32-bit integer value",
                                copy_tok_snip(snip, et.ptr, et.len));
                    return false;
                }
                if (!stage_push(&sv, stack_ptr, stack_cap, &iv)) {
                    stage_free(&sv);
                    ctx_set_err(ctx, et.loc, "out of memory");
                    return false;
                }
                break;
            }
            case PBRT_VAL_FLOAT: {
                Float fv = PBRT_F(0.0);
                if (et.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_f32(et.ptr, et.len, &fv)) {
                    stage_free(&sv);
                    char snip[65];
                    ctx_set_err(ctx, et.loc, "\"%s\": expected floating-point value",
                                copy_tok_snip(snip, et.ptr, et.len));
                    return false;
                }
                if (!stage_push(&sv, stack_ptr, stack_cap, &fv)) {
                    stage_free(&sv);
                    ctx_set_err(ctx, et.loc, "out of memory");
                    return false;
                }
                break;
            }
            case PBRT_VAL_STRING: {
                if (et.kind != PBRT_TOK_STRING) {
                    stage_free(&sv);
                    char snip[65];
                    ctx_set_err(ctx, et.loc, "\"%s\": expected string value",
                                copy_tok_snip(snip, et.ptr, et.len));
                    return false;
                }
                const char *cp = arena_strndup(&ctx->pl_arena, et.ptr, et.len);
                if (!cp || !stage_push(&sv, stack_ptr, stack_cap, &cp)) {
                    stage_free(&sv);
                    ctx_set_err(ctx, et.loc, "out of memory");
                    return false;
                }
                break;
            }
            default:
                stage_free(&sv);
                return false;
        }
    }

    if (sv.count == 0) {
        stage_free(&sv);
        ctx_set_err(ctx, lbrack_loc, "empty parameter array for \"%s\"", param->name);
        return false;
    }

    usize align = sv.elem_sz >= 8 ? 8 : (sv.elem_sz >= 4 ? 4 : 1);
    void *dst = sys_arena_alloc(&ctx->pl_arena, (usize)sv.count * sv.elem_sz, align);
    if (!dst) {
        stage_free(&sv);
        ctx_set_err(ctx, lbrack_loc, "out of memory");
        return false;
    }
    memcpy(dst, sv.data, (usize)sv.count * sv.elem_sz);
    stage_free(&sv);

    param->val_kind   = locked_kind;
    param->count      = sv.count;
    param->values.raw = dst;
    return true;
}

static bool parse_single_param_value(ParseCtx *ctx, PbrtParsedParam *param, PbrtToken v0) {
    const bool upgrade = ctx->target && ctx->target->upgrade_mode;

    if (v0.kind == PBRT_TOK_RBRACK) {
        ctx_set_err(ctx, v0.loc, "unexpected ']'");
        return false;
    }

    char snip[65];
    switch (param->type) {
        case PBRT_PARAM_BOOL: {
            u8 bv = 0;
            if (!parse_bool_token(v0, upgrade, &bv)) {
                ctx_set_err(ctx, v0.loc, "\"%s\": expected boolean value",
                            copy_tok_snip(snip, v0.ptr, v0.len));
                return false;
            }
            u8 *dst = (u8 *)sys_arena_alloc(&ctx->pl_arena, 1, 1);
            if (!dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
            dst[0] = bv;
            param->val_kind     = PBRT_VAL_BOOL;
            param->count        = 1;
            param->values.bools = dst;
            return true;
        }
        case PBRT_PARAM_INTEGER: {
            i32 iv = 0;
            if (v0.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_i32(v0.ptr, v0.len, &iv)) {
                ctx_set_err(ctx, v0.loc, "\"%s\": expected 32-bit integer value",
                            copy_tok_snip(snip, v0.ptr, v0.len));
                return false;
            }
            i32 *dst = (i32 *)sys_arena_alloc(&ctx->pl_arena, sizeof(i32), alignof(i32));
            if (!dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
            dst[0] = iv;
            param->val_kind    = PBRT_VAL_INT;
            param->count       = 1;
            param->values.ints = dst;
            return true;
        }
        case PBRT_PARAM_FLOAT:
        case PBRT_PARAM_POINT2:
        case PBRT_PARAM_VECTOR2:
        case PBRT_PARAM_POINT3:
        case PBRT_PARAM_VECTOR3:
        case PBRT_PARAM_NORMAL3:
        case PBRT_PARAM_RGB:
        case PBRT_PARAM_BLACKBODY: {
            Float fv = PBRT_F(0.0);
            if (v0.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_f32(v0.ptr, v0.len, &fv)) {
                ctx_set_err(ctx, v0.loc, "\"%s\": expected floating-point value",
                            copy_tok_snip(snip, v0.ptr, v0.len));
                return false;
            }
            Float *dst = (Float *)sys_arena_alloc(&ctx->pl_arena, sizeof(Float), alignof(Float));
            if (!dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
            dst[0] = fv;
            param->val_kind      = PBRT_VAL_FLOAT;
            param->count         = 1;
            param->values.floats = dst;
            return true;
        }
        case PBRT_PARAM_STRING:
        case PBRT_PARAM_TEXTURE: {
            if (v0.kind != PBRT_TOK_STRING) {
                ctx_set_err(ctx, v0.loc, "\"%s\": expected string value",
                            copy_tok_snip(snip, v0.ptr, v0.len));
                return false;
            }
            const char *cp = arena_strndup(&ctx->pl_arena, v0.ptr, v0.len);
            const char **dst = (const char **)sys_arena_alloc(
                &ctx->pl_arena, sizeof(const char *), alignof(const char *));
            if (!cp || !dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
            dst[0] = cp;
            param->val_kind       = PBRT_VAL_STRING;
            param->count          = 1;
            param->values.strings = dst;
            return true;
        }
        case PBRT_PARAM_SPECTRUM: {
            if (v0.kind == PBRT_TOK_STRING) {
                const char *cp = arena_strndup(&ctx->pl_arena, v0.ptr, v0.len);
                const char **dst = (const char **)sys_arena_alloc(
                    &ctx->pl_arena, sizeof(const char *), alignof(const char *));
                if (!cp || !dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
                dst[0] = cp;
                param->val_kind       = PBRT_VAL_STRING;
                param->count          = 1;
                param->values.strings = dst;
                return true;
            }
            Float fv = PBRT_F(0.0);
            if (v0.kind != PBRT_TOK_IDENT || !pbrt_lex_parse_f32(v0.ptr, v0.len, &fv)) {
                ctx_set_err(ctx, v0.loc, "\"%s\": expected string or floating-point value for spectrum",
                            copy_tok_snip(snip, v0.ptr, v0.len));
                return false;
            }
            Float *dst = (Float *)sys_arena_alloc(&ctx->pl_arena, sizeof(Float), alignof(Float));
            if (!dst) { ctx_set_err(ctx, v0.loc, "out of memory"); return false; }
            dst[0] = fv;
            param->val_kind      = PBRT_VAL_FLOAT;
            param->count         = 1;
            param->values.floats = dst;
            return true;
        }
        default:
            ctx_set_err(ctx, v0.loc, "unknown parameter type");
            return false;
    }
}

static bool parse_param_list(ParseCtx *ctx, PbrtParamList *out) {
    memset(out, 0, sizeof(*out));
    const bool has_comments = (ctx->target && ctx->target->on_comment != nullptr);

    for (;;) {
        PbrtToken decl_tok = ctx_next_token(ctx, false);
        if (ctx->failed)
            return false;
        if (decl_tok.kind == PBRT_TOK_EOF)
            return true;
        if (decl_tok.kind != PBRT_TOK_STRING) {
            ctx_unget_token(ctx, decl_tok);
            return true;
        }

        // Split "type name" inside decl_tok.ptr[0..decl_tok.len)
        const char *p   = decl_tok.ptr;
        const char *end = decl_tok.ptr + decl_tok.len;
        while (p < end && (*p == ' ' || *p == '\t')) ++p;
        const char *type_s = p;
        while (p < end && *p != ' ' && *p != '\t') ++p;
        usize type_len = (usize)(p - type_s);
        if (type_len == 0) {
            char snip[65];
            ctx_set_err(ctx, decl_tok.loc, "parameter \"%s\" missing type declaration",
                        copy_tok_snip(snip, decl_tok.ptr, decl_tok.len));
            return false;
        }

        while (p < end && (*p == ' ' || *p == '\t')) ++p;
        const char *name_s = p;
        while (p < end && *p != ' ' && *p != '\t') ++p;
        usize name_len = (usize)(p - name_s);
        if (name_len == 0) {
            char snip[65];
            ctx_set_err(ctx, decl_tok.loc, "parameter \"%s\" missing name",
                        copy_tok_snip(snip, decl_tok.ptr, decl_tok.len));
            return false;
        }

        PbrtParamType ptype = pbrt_param_type_from_str(type_s, type_len);
        if (ptype == PBRT_PARAM_UNKNOWN) {
            char snip[65];
            ctx_set_err(ctx, decl_tok.loc, "\"%s\": unknown parameter type",
                        copy_tok_snip(snip, type_s, type_len));
            return false;
        }

        char *raw_type = arena_strndup(&ctx->pl_arena, type_s, type_len);
        char *pname    = arena_strndup(&ctx->pl_arena, name_s, name_len);
        if (!raw_type || !pname) {
            ctx_set_err(ctx, decl_tok.loc, "out of memory");
            return false;
        }

        PbrtParsedParam param = {
            .type     = ptype,
            .val_kind = PBRT_VAL_NONE,
            .used     = false,
            .count    = 0,
            .name     = pname,
            .raw_type = raw_type,
            .loc      = decl_tok.loc,
        };

        PbrtToken v0 = ctx_next_token(ctx, true);
        if (ctx->failed)
            return false;

        if (v0.kind == PBRT_TOK_LBRACK) {
            PbrtLexer *cur_lex = ctx->depth > 0 ? &ctx->stack[ctx->depth - 1].lex : nullptr;
            bool fast_ok = !has_comments && cur_lex && !cur_lex->has_peek;
            if (fast_ok && param_type_is_float_only(ptype)) {
                PbrtParseError scan_err = {};
                if (!pbrt_lex_scan_float_array(cur_lex, &ctx->pl_arena,
                                               &param.values.floats, &param.count,
                                               v0.loc, &scan_err)) {
                    ctx_set_err(ctx, scan_err.loc, "%s", scan_err.message);
                    return false;
                }
                param.val_kind = PBRT_VAL_FLOAT;
            } else if (fast_ok && ptype == PBRT_PARAM_INTEGER) {
                PbrtParseError scan_err = {};
                if (!pbrt_lex_scan_int_array(cur_lex, &ctx->pl_arena,
                                             &param.values.ints, &param.count,
                                             v0.loc, &scan_err)) {
                    ctx_set_err(ctx, scan_err.loc, "%s", scan_err.message);
                    return false;
                }
                param.val_kind = PBRT_VAL_INT;
            } else {
                if (!parse_bracketed_general(ctx, &param, v0.loc))
                    return false;
            }
        } else {
            if (!parse_single_param_value(ctx, &param, v0))
                return false;
        }

        if (!param_list_push(out, &ctx->pl_arena, param)) {
            ctx_set_err(ctx, decl_tok.loc, "out of memory");
            return false;
        }
    }
}

// ============================================================================
// 4. Main Directive Loop
// ============================================================================

static bool parse_mat16(ParseCtx *ctx, Float m[16], PbrtFileLoc dir_loc) {
    PbrtToken lb = ctx_next_token(ctx, true);
    if (ctx->failed)
        return false;
    if (lb.kind != PBRT_TOK_LBRACK) {
        ctx_set_err(ctx, lb.loc, "expected '[' for 4x4 matrix");
        return false;
    }
    for (int i = 0; i < 16; ++i) {
        if (!ctx_expect_float(ctx, &m[i]))
            return false;
    }
    PbrtToken rb = ctx_next_token(ctx, true);
    if (ctx->failed)
        return false;
    if (rb.kind != PBRT_TOK_RBRACK) {
        ctx_set_err(ctx, rb.loc, "expected ']' after 16 matrix values");
        return false;
    }
    (void)dir_loc;
    return true;
}

static bool handle_include_or_import(ParseCtx *ctx, bool is_import, PbrtFileLoc loc) {
    const char *raw_fn = nullptr;
    if (!ctx_expect_string(ctx, &raw_fn))
        return false;

    const char *cur_dir = (ctx->depth > 0 && ctx->stack[ctx->depth - 1].dir)
                              ? ctx->stack[ctx->depth - 1].dir
                              : ".";

#if defined(_WIN32)
    const char *base = ctx->root_dir;
    for (u32 i = ctx->depth; i > 0; --i)
        if (ctx->stack[i - 1].import_scope) {
            base = ctx->stack[i - 1].dir;
            break;
        }
    char *joined = c_path_join(cur_dir, raw_fn);
    char *norm   = c_path_normalize(joined);
    sys_free(joined);

    if (!sys_file_exists(norm) && base && !c_streq(cur_dir, base)) {
        char *j2 = c_path_join(base, raw_fn);
        char *n2 = c_path_normalize(j2);
        sys_free(j2);
        if (sys_file_exists(n2)) {
            sys_free(norm);
            norm = n2;
        } else {
            sys_free(n2);
        }
    }

#else
    char *norm = c_resolve_scene_path(ctx->root_dir, cur_dir, raw_fn);
#endif
    if (!norm) {
        ctx_set_err(ctx, loc, "out of memory");
        return false;
    }
    if (is_import && ctx->target->on_import) {
        ctx->target->on_import(ctx->target->user, raw_fn, norm, loc);
        sys_free(norm);
        return true;
    }
    if (!is_import && ctx->target->on_include) {
        ctx->target->on_include(ctx->target->user, raw_fn, norm, loc);
        sys_free(norm);
        return true;
    }

    bool ok = ctx_push_file(ctx, norm, loc);
    sys_free(norm);
    if (ok && is_import && ctx->target->on_import_scope) {
        ctx->stack[ctx->depth - 1].import_scope = true;
        ctx->target->on_import_scope(ctx->target->user, true, loc);
    }
    return ok;
}

static void ctx_reset_pl_arena(ParseCtx *ctx) {
    if (PBRT_UNLIKELY(ctx->pl_arena.head &&
                      ctx->pl_arena.head->cap > 4u * ctx->pl_arena.default_chunk_size)) {
        sys_arena_destroy(&ctx->pl_arena);
    } else {
        sys_arena_reset(&ctx->pl_arena);
    }
}

static bool parse_directives(ParseCtx *ctx) {
    PbrtParserTarget *t = ctx->target;

    for (;;) {
        ctx_reset_pl_arena(ctx);

        PbrtToken tok = ctx_next_token(ctx, false);
        if (ctx->failed)
            return false;
        if (tok.kind == PBRT_TOK_EOF) {
            if (ctx->depth == 0) return true;
            t->on_import_scope(t->user, false, tok.loc);
            ctx_pop_frame(ctx);
            continue;
        }

        if (PBRT_UNLIKELY(tok.kind != PBRT_TOK_IDENT || tok.len == 0)) {
            char snip[65];
            ctx_set_err(ctx, tok.loc, "expected directive, got \"%s\"",
                        copy_tok_snip(snip, tok.ptr, tok.len));
            return false;
        }

        PbrtFileLoc loc = tok.loc;
        const char *name = nullptr;
        PbrtParamList pl;
        char dsnip[65];

        switch (tok.ptr[0]) {
            case 'A':
                if (pbrt_tok_eq(tok, "AttributeBegin")) {
                    if (t->on_attribute_begin) t->on_attribute_begin(t->user, loc);
                } else if (pbrt_tok_eq(tok, "AttributeEnd")) {
                    if (t->on_attribute_end) t->on_attribute_end(t->user, loc);
                } else if (pbrt_tok_eq(tok, "Attribute")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_attribute) t->on_attribute(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "ActiveTransform")) {
                    PbrtToken m = ctx_next_token(ctx, true);
                    if (ctx->failed) return false;
                    PbrtActiveTransform mode;
                    if (m.kind == PBRT_TOK_IDENT && pbrt_tok_eq(m, "All"))
                        mode = PBRT_ACTIVE_XFORM_ALL;
                    else if (m.kind == PBRT_TOK_IDENT && pbrt_tok_eq(m, "StartTime"))
                        mode = PBRT_ACTIVE_XFORM_START_TIME;
                    else if (m.kind == PBRT_TOK_IDENT && pbrt_tok_eq(m, "EndTime"))
                        mode = PBRT_ACTIVE_XFORM_END_TIME;
                    else {
                        ctx_set_err(ctx, m.loc, "unknown ActiveTransform mode \"%s\"",
                                    copy_tok_snip(dsnip, m.ptr, m.len));
                        return false;
                    }
                    if (t->on_active_transform) t->on_active_transform(t->user, mode, loc);
                } else if (pbrt_tok_eq(tok, "AreaLightSource")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_area_light_source) t->on_area_light_source(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "Accelerator")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_accelerator) t->on_accelerator(t->user, name, &pl, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'C':
                if (pbrt_tok_eq(tok, "Camera")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_camera) t->on_camera(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "ColorSpace")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_color_space) t->on_color_space(t->user, name, loc);
                } else if (pbrt_tok_eq(tok, "ConcatTransform")) {
                    Float m[16];
                    if (!parse_mat16(ctx, m, loc)) return false;
                    if (t->on_concat_transform) t->on_concat_transform(t->user, m, loc);
                } else if (pbrt_tok_eq(tok, "CoordinateSystem")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_coordinate_system) t->on_coordinate_system(t->user, name, loc);
                } else if (pbrt_tok_eq(tok, "CoordSysTransform")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_coord_sys_transform) t->on_coord_sys_transform(t->user, name, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'F':
                if (pbrt_tok_eq(tok, "Film")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_film) t->on_film(t->user, name, &pl, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'I':
                if (pbrt_tok_eq(tok, "Identity")) {
                    if (t->on_identity) t->on_identity(t->user, loc);
                } else if (pbrt_tok_eq(tok, "Include")) {
                    if (!handle_include_or_import(ctx, false, loc)) return false;
                } else if (pbrt_tok_eq(tok, "Import")) {
                    if (!handle_include_or_import(ctx, true, loc)) return false;
                } else if (pbrt_tok_eq(tok, "Integrator")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_integrator) t->on_integrator(t->user, name, &pl, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'L':
                if (pbrt_tok_eq(tok, "LightSource")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_light_source) t->on_light_source(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "LookAt")) {
                    Float v[9];
                    for (int i = 0; i < 9; ++i)
                        if (!ctx_expect_float(ctx, &v[i])) return false;
                    if (t->on_look_at)
                        t->on_look_at(t->user, v[0], v[1], v[2], v[3], v[4], v[5],
                                      v[6], v[7], v[8], loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'M':
                if (pbrt_tok_eq(tok, "Material")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_material) t->on_material(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "MakeNamedMaterial")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_make_named_material) t->on_make_named_material(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "MakeNamedMedium")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_make_named_medium) t->on_make_named_medium(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "MediumInterface")) {
                    const char *inside = nullptr;
                    if (!ctx_expect_string(ctx, &inside)) return false;
                    const char *outside = inside;
                    PbrtToken second = ctx_next_token(ctx, false);
                    if (ctx->failed) return false;
                    if (second.kind == PBRT_TOK_STRING) {
                        outside = arena_strndup(&ctx->pl_arena, second.ptr, second.len);
                        if (!outside) { ctx_set_err(ctx, second.loc, "out of memory"); return false; }
                    } else if (second.kind != PBRT_TOK_EOF) {
                        ctx_unget_token(ctx, second);
                    }
                    if (t->on_medium_interface) t->on_medium_interface(t->user, inside, outside, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'N':
                if (pbrt_tok_eq(tok, "NamedMaterial")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_named_material) t->on_named_material(t->user, name, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'O':
                if (pbrt_tok_eq(tok, "ObjectBegin")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_object_begin) t->on_object_begin(t->user, name, loc);
                } else if (pbrt_tok_eq(tok, "ObjectEnd")) {
                    if (t->on_object_end) t->on_object_end(t->user, loc);
                } else if (pbrt_tok_eq(tok, "ObjectInstance")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    if (t->on_object_instance) t->on_object_instance(t->user, name, loc);
                } else if (pbrt_tok_eq(tok, "Option")) {
                    if (!ctx_expect_string(ctx, &name)) return false;
                    PbrtToken vt = ctx_next_token(ctx, true);
                    if (ctx->failed) return false;
                    char *val_str = nullptr;
                    if (vt.kind == PBRT_TOK_STRING) {
                        val_str = (char *)sys_arena_alloc(&ctx->pl_arena, vt.len + 3, 1);
                        if (!val_str) { ctx_set_err(ctx, vt.loc, "out of memory"); return false; }
                        val_str[0] = '"';
                        memcpy(val_str + 1, vt.ptr, vt.len);
                        val_str[vt.len + 1] = '"';
                        val_str[vt.len + 2] = '\0';
                    } else {
                        val_str = arena_strndup(&ctx->pl_arena, vt.ptr, vt.len);
                        if (!val_str) { ctx_set_err(ctx, vt.loc, "out of memory"); return false; }
                    }
                    if (t->on_option) t->on_option(t->user, name, val_str, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'P':
                if (pbrt_tok_eq(tok, "PixelFilter")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_pixel_filter) t->on_pixel_filter(t->user, name, &pl, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'R':
                if (pbrt_tok_eq(tok, "ReverseOrientation")) {
                    if (t->on_reverse_orientation) t->on_reverse_orientation(t->user, loc);
                } else if (pbrt_tok_eq(tok, "Rotate")) {
                    Float v[4];
                    for (int i = 0; i < 4; ++i)
                        if (!ctx_expect_float(ctx, &v[i])) return false;
                    if (t->on_rotate) t->on_rotate(t->user, v[0], v[1], v[2], v[3], loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'S':
                if (pbrt_tok_eq(tok, "Shape")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_shape) t->on_shape(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "Sampler")) {
                    if (!ctx_expect_string(ctx, &name) || !parse_param_list(ctx, &pl)) return false;
                    if (t->on_sampler) t->on_sampler(t->user, name, &pl, loc);
                } else if (pbrt_tok_eq(tok, "Scale")) {
                    Float v[3];
                    for (int i = 0; i < 3; ++i)
                        if (!ctx_expect_float(ctx, &v[i])) return false;
                    if (t->on_scale) t->on_scale(t->user, v[0], v[1], v[2], loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'T':
                if (pbrt_tok_eq(tok, "Texture")) {
                    const char *tname = nullptr, *ttype = nullptr, *texcls = nullptr;
                    if (!ctx_expect_string(ctx, &tname) ||
                        !ctx_expect_string(ctx, &ttype) ||
                        !ctx_expect_string(ctx, &texcls) ||
                        !parse_param_list(ctx, &pl))
                        return false;
                    if (t->on_texture) t->on_texture(t->user, tname, ttype, texcls, &pl, loc);
                } else if (pbrt_tok_eq(tok, "Transform")) {
                    Float m[16];
                    if (!parse_mat16(ctx, m, loc)) return false;
                    if (t->on_transform) t->on_transform(t->user, m, loc);
                } else if (pbrt_tok_eq(tok, "Translate")) {
                    Float v[3];
                    for (int i = 0; i < 3; ++i)
                        if (!ctx_expect_float(ctx, &v[i])) return false;
                    if (t->on_translate) t->on_translate(t->user, v[0], v[1], v[2], loc);
                } else if (pbrt_tok_eq(tok, "TransformTimes")) {
                    Float v[2];
                    if (!ctx_expect_float(ctx, &v[0]) || !ctx_expect_float(ctx, &v[1]))
                        return false;
                    if (t->on_transform_times) t->on_transform_times(t->user, v[0], v[1], loc);
                } else if (pbrt_tok_eq(tok, "TransformBegin")) {
                    if (t->on_transform_begin) t->on_transform_begin(t->user, loc);
                    else if (t->on_attribute_begin) t->on_attribute_begin(t->user, loc);
                } else if (pbrt_tok_eq(tok, "TransformEnd")) {
                    if (t->on_transform_end) t->on_transform_end(t->user, loc);
                    else if (t->on_attribute_end) t->on_attribute_end(t->user, loc);
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            case 'W':
                if (pbrt_tok_eq(tok, "WorldBegin")) {
                    if (t->on_world_begin) t->on_world_begin(t->user, loc);
                } else if (pbrt_tok_eq(tok, "WorldEnd")) {
                    if (t->on_world_end) {
                        t->on_world_end(t->user, loc);
                    } else if (!t->upgrade_mode) {
                        ctx_set_err(ctx, loc, "Unknown directive: WorldEnd");
                        return false;
                    }
                } else {
                    ctx_set_err(ctx, loc, "Unknown directive: %s",
                                copy_tok_snip(dsnip, tok.ptr, tok.len));
                    return false;
                }
                break;

            default:
                ctx_set_err(ctx, loc, "Unknown directive: %s",
                            copy_tok_snip(dsnip, tok.ptr, tok.len));
                return false;
        }

        if (PBRT_UNLIKELY(t->abort_parse)) {
            ctx_set_err(ctx, loc, "%s", t->abort_msg[0] ? t->abort_msg : "parse aborted by target");
            return false;
        }
    }
}

// ============================================================================
// 5. Public Parser Entrypoints
// ============================================================================

bool pbrt_parse_files(const char *const *paths, u32 n_paths, PbrtParserTarget *target,
                      PbrtParseError *out_err) {
    if (out_err)
        memset(out_err, 0, sizeof(*out_err));
    if (!target)
        return false;

    target->abort_parse  = false;
    target->abort_msg[0] = '\0';

    ParseCtx ctx = {};
    ctx.target = target;
    ctx.err    = out_err;
    sys_arena_init(&ctx.pl_arena, 65536);
    sys_arena_init(&ctx.fname_arena, 8192);

    bool ok = true;
    if (!paths || n_paths == 0) {
        ctx.root_dir = c_strdup(".");
        ok = ctx_push_file(&ctx, "-", (PbrtFileLoc){ "<stdin>", 1, 1 }) &&
             parse_directives(&ctx);
    } else {
        for (u32 i = 0; i < n_paths && ok; ++i) {
            sys_free(ctx.root_dir);
            ctx.root_dir = (paths[i] && !c_streq(paths[i], "-"))
                               ? c_path_dirname(paths[i])
                               : c_strdup(".");
            ok = ctx_push_file(&ctx, paths[i], (PbrtFileLoc){ paths[i], 1, 1 }) &&
                 parse_directives(&ctx);
        }
    }

    if (ok && target->on_end_of_files)
        target->on_end_of_files(target->user);

    ctx_cleanup(&ctx);
    return ok && !ctx.failed && !target->abort_parse;
}

bool pbrt_parse_file(const char *path, PbrtParserTarget *target, PbrtParseError *out_err) {
    return pbrt_parse_files(&path, 1, target, out_err);
}

bool pbrt_parse_string(const char *src, usize len, const char *filename,
                       PbrtParserTarget *target, PbrtParseError *out_err) {
    if (out_err)
        memset(out_err, 0, sizeof(*out_err));
    if (!target)
        return false;

    target->abort_parse  = false;
    target->abort_msg[0] = '\0';

    ParseCtx ctx = {};
    ctx.target   = target;
    ctx.err      = out_err;
    ctx.root_dir = c_strdup(".");
    sys_arena_init(&ctx.pl_arena, 65536);
    sys_arena_init(&ctx.fname_arena, 4096);

    bool ok = ctx_push_memory(&ctx, src, len, filename) && parse_directives(&ctx);
    if (ok && target->on_end_of_files)
        target->on_end_of_files(target->user);

    ctx_cleanup(&ctx);
    return ok && !ctx.failed && !target->abort_parse;
}

// ============================================================================
// 6. Built-In Formatting / Upgrade / ToPly Target (pbrt --format/--upgrade/--toply)
// ============================================================================

typedef struct {
    char *key;
    char *val;
} FmtMapEntry;

typedef struct {
    FmtMapEntry *items;
    u32          count;
    u32          cap;
} FmtStrMap;

static const char *fmt_map_get(const FmtStrMap *m, const char *key) {
    for (u32 i = 0; i < m->count; ++i)
        if (c_streq(m->items[i].key, key))
            return m->items[i].val;
    return nullptr;
}

static void fmt_map_put(FmtStrMap *m, const char *key, const char *val) {
    for (u32 i = 0; i < m->count; ++i) {
        if (c_streq(m->items[i].key, key)) {
            sys_free(m->items[i].val);
            m->items[i].val = c_strdup(val);
            return;
        }
    }
    if (m->count == m->cap) {
        u32 ncap = m->cap ? m->cap * 2 : 32;
        FmtMapEntry *ni = (FmtMapEntry *)sys_realloc(m->items, (usize)ncap * sizeof(FmtMapEntry));
        if (!ni)
            return;
        m->items = ni;
        m->cap   = ncap;
    }
    m->items[m->count].key = c_strdup(key);
    m->items[m->count].val = c_strdup(val);
    ++m->count;
}

static void fmt_map_free(FmtStrMap *m) {
    for (u32 i = 0; i < m->count; ++i) {
        sys_free(m->items[i].key);
        sys_free(m->items[i].val);
    }
    sys_free(m->items);
    memset(m, 0, sizeof(*m));
}

struct PbrtFormatState {
    PbrtParserTarget *target;
    PbrtFormatConfig  cfg;
    char             *ply_dir;
    char             *ply_prefix;

    char             *buf;
    usize             len;
    usize             cap;

    i32               indent_spaces;
    u32               ply_count;
    u32               tex_rename_cnt;
    u32               mat_rename_cnt;
    u32               obj_rename_cnt;

    FmtStrMap         defined_textures;
    FmtStrMap         defined_materials;
    FmtStrMap         defined_objects;
};

static void fmt_flush(PbrtFormatState *st) {
    if (!st->cfg.capture_to_buf && st->cfg.out_fd >= 0 && st->len > 0) {
        (void)sys_write_all(st->cfg.out_fd, st->buf, st->len);
        st->len = 0;
    }
}

static void fmt_append_n(PbrtFormatState *st, const char *s, usize n) {
    if (n == 0)
        return;
    if (!st->cfg.capture_to_buf && st->cfg.out_fd >= 0 && st->len >= 65536)
        fmt_flush(st);
    if (st->len + n + 1 > st->cap) {
        usize ncap = st->cap ? st->cap * 2 : 4096;
        while (ncap < st->len + n + 1)
            ncap *= 2;
        char *nb = (char *)sys_realloc(st->buf, ncap);
        if (!nb)
            return;
        st->buf = nb;
        st->cap = ncap;
    }
    memcpy(st->buf + st->len, s, n);
    st->len += n;
    st->buf[st->len] = '\0';
}

static void fmt_puts(PbrtFormatState *st, const char *s) {
    if (s)
        fmt_append_n(st, s, strlen(s));
}

static void fmt_putc(PbrtFormatState *st, char c) {
    fmt_append_n(st, &c, 1);
}

static void fmt_printf(PbrtFormatState *st, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));

static void fmt_printf(PbrtFormatState *st, const char *fmt, ...) {
    char tmp[512];
    va_list ap;
    va_start(ap, fmt);
    usize n = c_vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n < sizeof(tmp)) {
        fmt_append_n(st, tmp, n);
    } else {
        char *big = (char *)sys_alloc(n + 1);
        if (!big)
            return;
        va_start(ap, fmt);
        (void)c_vsnprintf(big, n + 1, fmt, ap);
        va_end(ap);
        fmt_append_n(st, big, n);
        sys_free(big);
    }
}

static void fmt_indent(PbrtFormatState *st, i32 extra_levels) {
    i32 n = st->indent_spaces + extra_levels * 4;
    if (n <= 0)
        return;
    static const char spaces[] = "                                ";
    while (n >= 32) {
        fmt_append_n(st, spaces, 32);
        n -= 32;
    }
    if (n > 0)
        fmt_append_n(st, spaces, (usize)n);
}

static void fmt_quoted(PbrtFormatState *st, const char *s) {
    fmt_putc(st, '"');
    if (s) {
        for (const char *p = s; *p; ++p) {
            switch (*p) {
                case '"':  fmt_append_n(st, "\\\"", 2); break;
                case '\\': fmt_append_n(st, "\\\\", 2); break;
                case '\n': fmt_append_n(st, "\\n", 2);  break;
                case '\r': fmt_append_n(st, "\\r", 2);  break;
                case '\t': fmt_append_n(st, "\\t", 2);  break;
                case '\b': fmt_append_n(st, "\\b", 2);  break;
                case '\f': fmt_append_n(st, "\\f", 2);  break;
                default:   fmt_putc(st, *p);            break;
            }
        }
    }
    fmt_putc(st, '"');
}

// Editable shallow copy of PbrtParamList for --upgrade / --toply mutations
typedef struct {
    PbrtParamType type;
    PbrtValKind   val_kind;
    const char   *type_str;
    const char   *name;
    u32           count;
    const Float    *floats;
    const i32    *ints;
    const u8     *bools;
    const char  **strings;
    bool          removed;
    bool          owns_strings;
} FmtParam;

typedef struct {
    FmtParam *items;
    u32       count;
    bool      on_heap;
} FmtParamWork;

static void fmt_work_init(FmtParamWork *w, FmtParam *stack_arr, u32 stack_cap,
                          const PbrtParamList *pl, bool upgrade) {
    w->count   = pl ? pl->count : 0;
    w->on_heap = false;
    if (w->count == 0) {
        w->items = nullptr;
        return;
    }
    if (w->count <= stack_cap) {
        w->items = stack_arr;
    } else {
        w->items   = (FmtParam *)sys_alloc((usize)w->count * sizeof(FmtParam));
        w->on_heap = true;
    }
    for (u32 i = 0; i < w->count; ++i) {
        const PbrtParsedParam *src = &pl->params[i];
        FmtParam *dst = &w->items[i];
        memset(dst, 0, sizeof(*dst));
        dst->type     = src->type;
        dst->val_kind = src->val_kind;
        dst->name     = src->name;
        dst->count    = src->count;
        if (upgrade) {
            dst->type_str = pbrt_param_type_name(src->type);
        } else {
            dst->type_str = src->raw_type ? src->raw_type : pbrt_param_type_name(src->type);
        }
        if (src->val_kind == PBRT_VAL_FLOAT)  dst->floats  = src->values.floats;
        if (src->val_kind == PBRT_VAL_INT)    dst->ints    = src->values.ints;
        if (src->val_kind == PBRT_VAL_BOOL)   dst->bools   = src->values.bools;
        if (src->val_kind == PBRT_VAL_STRING) dst->strings = src->values.strings;
    }
}

static void fmt_work_free(FmtParamWork *w) {
    for (u32 i = 0; i < w->count; ++i) {
        if (w->items[i].owns_strings)
            sys_free((void *)w->items[i].strings);
    }
    if (w->on_heap && w->items)
        sys_free(w->items);
    w->items   = nullptr;
    w->count   = 0;
    w->on_heap = false;
}

static FmtParam *fmt_work_find(FmtParamWork *w, const char *name, PbrtParamType type) {
    for (u32 i = w->count; i-- > 0;) {
        if (!w->items[i].removed && w->items[i].type == type && c_streq(w->items[i].name, name))
            return &w->items[i];
    }
    return nullptr;
}

static void fmt_work_remove(FmtParamWork *w, const char *name, PbrtParamType type) {
    for (u32 i = 0; i < w->count; ++i) {
        if (!w->items[i].removed && w->items[i].type == type && c_streq(w->items[i].name, name))
            w->items[i].removed = true;
    }
}

static void fmt_work_remove_spectrum(FmtParamWork *w, const char *name) {
    fmt_work_remove(w, name, PBRT_PARAM_SPECTRUM);
    fmt_work_remove(w, name, PBRT_PARAM_RGB);
    fmt_work_remove(w, name, PBRT_PARAM_BLACKBODY);
}

static void fmt_work_rename(FmtParamWork *w, const char *before, const char *after) {
    for (u32 i = 0; i < w->count; ++i) {
        if (!w->items[i].removed && c_streq(w->items[i].name, before))
            w->items[i].name = after;
    }
}

static void fmt_work_rename_textures(FmtParamWork *w, const FmtStrMap *tex_map) {
    for (u32 i = 0; i < w->count; ++i) {
        FmtParam *p = &w->items[i];
        if (p->removed || p->type != PBRT_PARAM_TEXTURE || p->count < 1 || !p->strings)
            continue;
        const char *mapped = fmt_map_get(tex_map, p->strings[0]);
        if (mapped && !c_streq(mapped, p->strings[0])) {
            const char **copy = (const char **)sys_alloc((usize)p->count * sizeof(const char *));
            if (!copy)
                continue;
            memcpy(copy, p->strings, (usize)p->count * sizeof(const char *));
            copy[0] = mapped;
            if (p->owns_strings)
                sys_free((void *)p->strings);
            p->strings      = copy;
            p->owns_strings = true;
        }
    }
}

static bool fmt_work_rgb_is_constant(FmtParamWork *w, const char *name, Float target_val) {
    FmtParam *p = fmt_work_find(w, name, PBRT_PARAM_RGB);
    if (!p || p->count < 3)
        return false;
    return p->floats[0] == target_val && p->floats[1] == target_val && p->floats[2] == target_val;
}

static Float fmt_work_upgrade_blackbody(FmtParamWork *w, const char *name) {
    Float scale = PBRT_F(1.0);
    for (u32 i = 0; i < w->count; ++i) {
        FmtParam *p = &w->items[i];
        if (!p->removed && p->type == PBRT_PARAM_BLACKBODY && c_streq(p->name, name) &&
            p->count == 2 && p->floats) {
            scale *= p->floats[1];
            p->count = 1;
        }
    }
    return scale;
}

static void fmt_emit_param_list(PbrtFormatState *st, const FmtParamWork *w, bool single_line) {
    for (u32 i = 0; i < w->count; ++i) {
        const FmtParam *p = &w->items[i];
        if (p->removed)
            continue;
        if (!single_line)
            fmt_indent(st, 1);
        fmt_printf(st, "\"%s %s\" [ ", p->type_str, p->name);
        if (p->val_kind == PBRT_VAL_FLOAT) {
            for (u32 j = 0; j < p->count; ++j)
                fmt_printf(st, "%.9g ", (f64)p->floats[j]);
        } else if (p->val_kind == PBRT_VAL_INT) {
            for (u32 j = 0; j < p->count; ++j)
                fmt_printf(st, "%d ", p->ints[j]);
        } else if (p->val_kind == PBRT_VAL_BOOL) {
            for (u32 j = 0; j < p->count; ++j)
                fmt_puts(st, p->bools[j] ? "true " : "false ");
        } else if (p->val_kind == PBRT_VAL_STRING) {
            for (u32 j = 0; j < p->count; ++j) {
                fmt_quoted(st, p->strings[j]);
                fmt_putc(st, ' ');
            }
        }
        fmt_puts(st, "]\n");
    }
}

// --- Directive callbacks for FormattingParserTarget ---

static void fmt_on_comment(void *user, const char *text, usize len, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_append_n(st, text, len);
    fmt_putc(st, '\n');
}

static void fmt_on_option(void *user, const char *name, const char *value, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "Option ");
    fmt_quoted(st, name);
    fmt_printf(st, " %s\n", value);
}

static void fmt_on_color_space(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "ColorSpace ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');
}

static void fmt_on_identity(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "Identity\n");
}

static void fmt_on_translate(void *user, Float dx, Float dy, Float dz, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_printf(st, "Translate %.9g %.9g %.9g\n", (f64)dx, (f64)dy, (f64)dz);
}

static void fmt_on_scale(void *user, Float sx, Float sy, Float sz, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_printf(st, "Scale %.9g %.9g %.9g\n", (f64)sx, (f64)sy, (f64)sz);
}

static void fmt_on_rotate(void *user, Float angle, Float ax, Float ay, Float az, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_printf(st, "Rotate %.9g %.9g %.9g %.9g\n", (f64)angle, (f64)ax, (f64)ay, (f64)az);
}

static void fmt_on_look_at(void *user, Float ex, Float ey, Float ez, Float lx, Float ly, Float lz,
                           Float ux, Float uy, Float uz, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_printf(st, "LookAt %.9g %.9g %.9g\n", (f64)ex, (f64)ey, (f64)ez);
    fmt_indent(st, 1);
    fmt_printf(st, "%.9g %.9g %.9g\n", (f64)lx, (f64)ly, (f64)lz);
    fmt_indent(st, 1);
    fmt_printf(st, "%.9g %.9g %.9g\n", (f64)ux, (f64)uy, (f64)uz);
}

static void fmt_on_transform(void *user, const Float m[16], PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "Transform [ ");
    for (int i = 0; i < 16; ++i)
        fmt_printf(st, "%.9g ", (f64)m[i]);
    fmt_puts(st, "]\n");
}

static void fmt_on_concat_transform(void *user, const Float m[16], PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "ConcatTransform [ ");
    for (int i = 0; i < 16; ++i)
        fmt_printf(st, "%.9g ", (f64)m[i]);
    fmt_puts(st, "]\n");
}

static void fmt_on_coordinate_system(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "CoordinateSystem ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');
}

static void fmt_on_coord_sys_transform(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "CoordSysTransform ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');
}

static void fmt_on_transform_times(void *user, Float start, Float end, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_printf(st, "TransformTimes %.9g %.9g\n", (f64)start, (f64)end);
}

static void fmt_on_active_transform(void *user, PbrtActiveTransform mode, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    if (mode == PBRT_ACTIVE_XFORM_ALL)             fmt_puts(st, "ActiveTransform All\n");
    else if (mode == PBRT_ACTIVE_XFORM_START_TIME) fmt_puts(st, "ActiveTransform StartTime\n");
    else                                           fmt_puts(st, "ActiveTransform EndTime\n");
}

static void fmt_on_pixel_filter(void *user, const char *name, const PbrtParamList *pl,
                                PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    fmt_indent(st, 0);
    fmt_puts(st, "PixelFilter ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        FmtParam *xw = fmt_work_find(&w, "xwidth", PBRT_PARAM_FLOAT);
        if (xw && xw->count >= 1) {
            Float v = xw->floats[0];
            xw->removed = true;
            fmt_indent(st, 1);
            fmt_printf(st, "\"float xradius\" [ %.9g ]\n", (f64)v);
        }
        FmtParam *yw = fmt_work_find(&w, "ywidth", PBRT_PARAM_FLOAT);
        if (yw && yw->count >= 1) {
            Float v = yw->floats[0];
            yw->removed = true;
            fmt_indent(st, 1);
            fmt_printf(st, "\"float yradius\" [ %.9g ]\n", (f64)v);
        }
        if (c_streq(name, "gaussian")) {
            FmtParam *al = fmt_work_find(&w, "alpha", PBRT_PARAM_FLOAT);
            if (al && al->count >= 1 && al->floats[0] > PBRT_F(0.0)) {
                Float sigma = PBRT_F(1.0) / cf_sqrt(PBRT_F(2.0) * al->floats[0]);
                al->removed = true;
                fmt_indent(st, 1);
                fmt_printf(st, "\"float sigma\" [ %.9g ]\n", (f64)sigma);
            }
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_film(void *user, const char *type, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_type = (st->cfg.upgrade && c_streq(type, "image")) ? "rgb" : type;
    fmt_indent(st, 0);
    fmt_puts(st, "Film ");
    fmt_quoted(st, out_type);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        FmtParam *ml = fmt_work_find(&w, "maxsampleluminance", PBRT_PARAM_FLOAT);
        if (ml && ml->count >= 1) {
            Float v = ml->floats[0];
            ml->removed = true;
            fmt_indent(st, 1);
            fmt_printf(st, "\"float maxcomponentvalue\" [ %.9g ]\n", (f64)v);
        }
        FmtParam *sc = fmt_work_find(&w, "scale", PBRT_PARAM_FLOAT);
        if (sc && sc->count >= 1) {
            Float v = PBRT_F(100.0) * sc->floats[0];
            sc->removed = true;
            fmt_indent(st, 1);
            fmt_printf(st, "\"float iso\" [ %.9g ]\n", (f64)v);
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_sampler(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = name;
    if (st->cfg.upgrade) {
        if (c_streq(name, "lowdiscrepancy") || c_streq(name, "02sequence"))
            out_name = "paddedsobol";
        else if (c_streq(name, "maxmindist"))
            out_name = "pmj02bn";
        else if (c_streq(name, "random"))
            out_name = "independent";
    }
    fmt_indent(st, 0);
    fmt_puts(st, "Sampler ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_accelerator(void *user, const char *name, const PbrtParamList *pl,
                               PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    fmt_indent(st, 0);
    fmt_puts(st, "Accelerator ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');
    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_integrator(void *user, const char *name, const PbrtParamList *pl,
                              PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    bool is_dl = st->cfg.upgrade && c_streq(name, "directlighting");
    fmt_indent(st, 0);
    fmt_puts(st, "Integrator ");
    fmt_quoted(st, is_dl ? "path" : name);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        fmt_work_remove(&w, "rrthreshold", PBRT_PARAM_FLOAT);
        if (c_streq(name, "sppm")) {
            fmt_work_remove(&w, "imagewritefrequency", PBRT_PARAM_INTEGER);
            fmt_work_remove(&w, "numiterations", PBRT_PARAM_INTEGER);
        }
        FmtParam *lss = fmt_work_find(&w, "lightsamplestrategy", PBRT_PARAM_STRING);
        if (lss && lss->count >= 1 && c_streq(lss->strings[0], "spatial")) {
            lss->removed = true;
            fmt_indent(st, 1);
            fmt_puts(st, "\"string lightsamplestrategy\" [ \"bvh\" ]\n");
        }
        if (is_dl) {
            fmt_indent(st, 1);
            fmt_puts(st, "\"integer maxdepth\" [ 1 ]\n");
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_camera(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    fmt_indent(st, 0);
    if (st->cfg.upgrade && c_streq(name, "environment")) {
        fmt_puts(st, "Camera \"spherical\" \"string mapping\" \"equirectangular\"\n");
    } else {
        fmt_puts(st, "Camera ");
        fmt_quoted(st, name);
        fmt_putc(st, '\n');
    }
    if (st->cfg.upgrade && c_streq(name, "realistic"))
        fmt_work_remove(&w, "simpleweighting", PBRT_PARAM_BOOL);

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_make_named_medium(void *user, const char *name, const PbrtParamList *pl,
                                     PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = (st->cfg.upgrade && c_streq(name, "heterogeneous"))
                               ? "uniformgrid" : name;
    fmt_indent(st, 0);
    fmt_puts(st, "MakeNamedMedium ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_medium_interface(void *user, const char *inside, const char *outside,
                                    PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "MediumInterface ");
    fmt_quoted(st, inside);
    fmt_putc(st, ' ');
    fmt_quoted(st, outside);
    fmt_putc(st, '\n');
}

static void fmt_on_world_begin(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_puts(st, "\nWorldBegin\n\n");
}

static void fmt_on_world_end(void *user, PbrtFileLoc loc) {
    (void)user;
    (void)loc;
    // Swallowed in --format / --upgrade (matching pbrt-v4)
}

static void fmt_on_attribute_begin(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "AttributeBegin\n");
    st->indent_spaces += 4;
}

static void fmt_on_attribute_end(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    if (st->indent_spaces >= 4)
        st->indent_spaces -= 4;
    fmt_indent(st, 0);
    fmt_puts(st, "AttributeEnd\n");
}

static void fmt_on_attribute(void *user, const char *target_name, const PbrtParamList *pl,
                             PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    fmt_indent(st, 0);
    fmt_puts(st, "Attribute ");
    fmt_quoted(st, target_name);
    if (w.count == 1) {
        fmt_putc(st, ' ');
        fmt_emit_param_list(st, &w, true);
    } else {
        fmt_putc(st, '\n');
        fmt_emit_param_list(st, &w, false);
    }
    fmt_work_free(&w);
}

static void fmt_on_reverse_orientation(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "ReverseOrientation\n");
}

static void fmt_on_texture(void *user, const char *name, const char *type, const char *texname,
                           const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = name;
    char renamed_buf[256];
    if (st->cfg.upgrade) {
        if (fmt_map_get(&st->defined_textures, name) != nullptr) {
            c_snprintf(renamed_buf, sizeof(renamed_buf), "%s-renamed-%u",
                       name, st->tex_rename_cnt++);
            fmt_map_put(&st->defined_textures, name, renamed_buf);
            out_name = fmt_map_get(&st->defined_textures, name);
        } else {
            fmt_map_put(&st->defined_textures, name, name);
        }

        if (c_streq(texname, "scale")) {
            if (c_streq(type, "float")) {
                fmt_work_rename(&w, "tex1", "tex");
                fmt_work_rename(&w, "tex2", "scale");
            } else {
                for (u32 i = 0; i < w.count; ++i) {
                    FmtParam *p = &w.items[i];
                    if (!c_streq(p->name, "tex1") && !c_streq(p->name, "tex2"))
                        continue;
                    if (p->type == PBRT_PARAM_RGB && p->count >= 3 &&
                        p->floats[0] == p->floats[1] && p->floats[1] == p->floats[2]) {
                        p->type     = PBRT_PARAM_FLOAT;
                        p->type_str = "float";
                        p->name     = "scale";
                        p->count    = 1;
                    } else {
                        p->name = "tex";
                    }
                }
            }
        }
        fmt_work_rename_textures(&w, &st->defined_textures);
    }

    const char *out_type = (st->cfg.upgrade && c_streq(type, "color")) ? "spectrum" : type;
    fmt_indent(st, 0);
    fmt_puts(st, "Texture ");
    fmt_quoted(st, out_name);
    fmt_putc(st, ' ');
    fmt_quoted(st, out_type);
    fmt_putc(st, ' ');
    fmt_quoted(st, texname);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        if (c_streq(texname, "imagemap")) {
            FmtParam *tri = fmt_work_find(&w, "trilinear", PBRT_PARAM_BOOL);
            if (tri && tri->count >= 1) {
                bool bv = tri->bools[0] != 0;
                tri->removed = true;
                fmt_indent(st, 1);
                fmt_printf(st, "\"string filter\" [ \"%s\" ]\n", bv ? "trilinear" : "bilinear");
            }
        }
        if (c_streq(texname, "imagemap") || c_streq(texname, "ptex")) {
            FmtParam *gf = fmt_work_find(&w, "gamma", PBRT_PARAM_FLOAT);
            if (gf && gf->count >= 1 && gf->floats[0] != PBRT_F(0.0)) {
                Float g = gf->floats[0];
                gf->removed = true;
                fmt_indent(st, 1);
                fmt_printf(st, "\"string encoding\" [ \"gamma %.9g\" ]\n", (f64)g);
            } else {
                FmtParam *gb = fmt_work_find(&w, "gamma", PBRT_PARAM_BOOL);
                if (gb && gb->count >= 1) {
                    bool bv = gb->bools[0] != 0;
                    gb->removed = true;
                    fmt_indent(st, 1);
                    fmt_printf(st, "\"string encoding\" [ \"%s\" ]\n", bv ? "sRGB" : "linear");
                }
            }
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_upgrade_material_common(PbrtFormatState *st, const char **io_name,
                                        FmtParamWork *w, char *extra, usize extra_cap) {
    usize elen = 0;
    extra[0] = '\0';
    const char *nm = *io_name;

    if (c_streq(nm, "glass") || c_streq(nm, "uber")) {
        FmtParam *itex = fmt_work_find(w, "index", PBRT_PARAM_TEXTURE);
        if (itex && itex->count >= 1) {
            elen += c_snprintf(extra + elen, extra_cap - elen,
                               "\"texture eta\" [ \"%s\" ]\n", itex->strings[0]);
            itex->removed = true;
        } else {
            FmtParam *iflt = fmt_work_find(w, "index", PBRT_PARAM_FLOAT);
            if (iflt && iflt->count >= 1) {
                elen += c_snprintf(extra + elen, extra_cap - elen,
                                   "\"float eta\" [ %.9g ]\n", (f64)iflt->floats[0]);
                iflt->removed = true;
            }
        }
    }

    fmt_work_rename(w, "bumpmap", "displacement");

    if (c_streq(nm, "uber")) {
        *io_name = "coateddiffuse";
        if (fmt_work_rgb_is_constant(w, "Ks", PBRT_F(0.0))) {
            *io_name = "diffuse";
            fmt_work_remove(w, "eta", PBRT_PARAM_FLOAT);
            fmt_work_remove(w, "roughness", PBRT_PARAM_FLOAT);
        }
        fmt_work_remove_spectrum(w, "Ks");
        fmt_work_remove(w, "Ks", PBRT_PARAM_TEXTURE);
        fmt_work_remove_spectrum(w, "Kr");
        fmt_work_remove(w, "Kr", PBRT_PARAM_TEXTURE);
        fmt_work_remove_spectrum(w, "Kt");
        fmt_work_remove(w, "Kt", PBRT_PARAM_TEXTURE);
        fmt_work_rename(w, "Kd", "reflectance");
        if (fmt_work_rgb_is_constant(w, "opacity", PBRT_F(1.0)))
            fmt_work_remove_spectrum(w, "opacity");
    } else if (c_streq(nm, "mix")) {
        FmtParam *amt = fmt_work_find(w, "amount", PBRT_PARAM_RGB);
        if (amt && amt->count >= 3) {
            Float avg = (amt->floats[0] + amt->floats[1] + amt->floats[2]) / PBRT_F(3.0);
            elen += c_snprintf(extra + elen, extra_cap - elen,
                               "\"float amount\" [ %.9g ]\n", (f64)avg);
            fmt_work_remove_spectrum(w, "amount");
        }
        FmtParam *m1 = fmt_work_find(w, "namedmaterial1", PBRT_PARAM_STRING);
        FmtParam *m2 = fmt_work_find(w, "namedmaterial2", PBRT_PARAM_STRING);
        if (m1 && m2 && m1->count >= 1 && m2->count >= 1) {
            // Note: swapped order vs pbrt-v3!
            elen += c_snprintf(extra + elen, extra_cap - elen,
                               "\"string materials\" [ \"%s\" \"%s\" ]\n",
                               m2->strings[0], m1->strings[0]);
            m1->removed = true;
            m2->removed = true;
        }
    } else if (c_streq(nm, "substrate")) {
        *io_name = "coateddiffuse";
        fmt_work_remove_spectrum(w, "Ks");
        fmt_work_rename(w, "Kd", "reflectance");
    } else if (c_streq(nm, "glass")) {
        *io_name = "dielectric";
        fmt_work_remove_spectrum(w, "Kr");
        fmt_work_remove_spectrum(w, "Kt");
    } else if (c_streq(nm, "plastic")) {
        *io_name = "coateddiffuse";
        if (fmt_work_rgb_is_constant(w, "Ks", PBRT_F(0.0))) {
            *io_name = "diffuse";
            fmt_work_remove(w, "roughness", PBRT_PARAM_FLOAT);
            fmt_work_remove(w, "eta", PBRT_PARAM_FLOAT);
        }
        fmt_work_remove_spectrum(w, "Ks");
        fmt_work_rename(w, "Kd", "reflectance");
    } else if (c_streq(nm, "kdsubsurface")) {
        *io_name = "subsurface";
        fmt_work_rename(w, "Kd", "reflectance");
    } else if (c_streq(nm, "matte")) {
        *io_name = "diffuse";
        fmt_work_rename(w, "Kd", "reflectance");
        fmt_work_remove(w, "sigma", PBRT_PARAM_FLOAT);
        fmt_work_remove(w, "sigma", PBRT_PARAM_TEXTURE);
    } else if (c_streq(nm, "metal")) {
        *io_name = "conductor";
        fmt_work_remove_spectrum(w, "Kr");
    } else if (c_streq(nm, "translucent")) {
        *io_name = "diffusetransmission";
        fmt_work_rename(w, "Kd", "transmittance");
        fmt_work_remove_spectrum(w, "reflect");
        fmt_work_remove_spectrum(w, "transmit");
        fmt_work_remove_spectrum(w, "Ks");
        fmt_work_remove(w, "roughness", PBRT_PARAM_FLOAT);
    } else if (c_streq(nm, "mirror")) {
        *io_name = "conductor";
        elen += c_snprintf(extra + elen, extra_cap - elen,
                           "\"float roughness\" [ 0 ]\n"
                           "\"spectrum eta\" [ \"metal-Ag-eta\" ]\n"
                           "\"spectrum k\" [ \"metal-Ag-k\" ]\n");
        fmt_work_remove_spectrum(w, "Kr");
    } else if (c_streq(nm, "disney")) {
        *io_name = "diffuse";
        fmt_work_rename(w, "color", "reflectance");
    } else if (c_streq(nm, "hair")) {
        fmt_work_rename(w, "color", "reflectance");
    } else if (nm[0] == '\0' || c_streq(nm, "none")) {
        *io_name = "interface";
    }
    (void)st;
}

static void fmt_emit_indented_lines(PbrtFormatState *st, const char *lines, i32 extra_lvl) {
    if (!lines || !lines[0])
        return;
    const char *p = lines;
    while (*p) {
        const char *nl = c_strchr(p, '\n');
        fmt_indent(st, extra_lvl);
        if (nl) {
            fmt_append_n(st, p, (usize)(nl - p + 1));
            p = nl + 1;
        } else {
            fmt_puts(st, p);
            fmt_putc(st, '\n');
            break;
        }
    }
}

static void fmt_on_material(void *user, const char *name, const PbrtParamList *pl,
                            PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = name;
    char extra[512];
    extra[0] = '\0';
    if (st->cfg.upgrade) {
        fmt_work_rename_textures(&w, &st->defined_textures);
        fmt_upgrade_material_common(st, &out_name, &w, extra, sizeof(extra));
    }

    fmt_indent(st, 0);
    fmt_puts(st, "Material ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
    fmt_emit_indented_lines(st, extra, 1);
    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_make_named_material(void *user, const char *name, const PbrtParamList *pl,
                                       PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = name;
    char renamed_buf[256];
    char extra[512];
    extra[0] = '\0';

    if (st->cfg.upgrade) {
        fmt_work_rename_textures(&w, &st->defined_textures);
        if (fmt_map_get(&st->defined_materials, name) != nullptr) {
            c_snprintf(renamed_buf, sizeof(renamed_buf), "%s-renamed-%u",
                       name, st->mat_rename_cnt++);
            fmt_map_put(&st->defined_materials, name, renamed_buf);
            out_name = fmt_map_get(&st->defined_materials, name);
        } else {
            fmt_map_put(&st->defined_materials, name, name);
        }
        FmtParam *tp = fmt_work_find(&w, "type", PBRT_PARAM_STRING);
        const char *mat_type = (tp && tp->count >= 1) ? tp->strings[0] : "";
        if (tp)
            tp->removed = true;
        fmt_upgrade_material_common(st, &mat_type, &w, extra, sizeof(extra));
        fmt_indent(st, 0);
        fmt_puts(st, "MakeNamedMaterial ");
        fmt_quoted(st, out_name);
        fmt_putc(st, '\n');
        fmt_indent(st, 1);
        fmt_puts(st, "\"string type\" [ ");
        fmt_quoted(st, mat_type);
        fmt_puts(st, " ]\n");
        fmt_emit_indented_lines(st, extra, 1);
    } else {
        fmt_indent(st, 0);
        fmt_puts(st, "MakeNamedMaterial ");
        fmt_quoted(st, out_name);
        fmt_putc(st, '\n');
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_named_material(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    const char *out_name = name;
    if (st->cfg.upgrade) {
        const char *mapped = fmt_map_get(&st->defined_materials, name);
        if (mapped)
            out_name = mapped;
    }
    fmt_indent(st, 0);
    fmt_puts(st, "NamedMaterial ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
}

static bool fmt_upgrade_rgb_to_scale(FmtParamWork *w, const char *name, Float *total_scale) {
    FmtParam *p = fmt_work_find(w, name, PBRT_PARAM_RGB);
    if (!p)
        return true;
    if (p->count < 3 || p->floats[0] != p->floats[1] || p->floats[1] != p->floats[2])
        return false;
    *total_scale *= p->floats[0];
    p->removed = true;
    return true;
}

static void fmt_on_light_source(void *user, const char *name, const PbrtParamList *pl,
                                PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    fmt_indent(st, 0);
    fmt_puts(st, "LightSource ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        Float total_scale = PBRT_F(1.0);
        (void)fmt_upgrade_rgb_to_scale(&w, "scale", &total_scale);
        fmt_work_remove(&w, "samples", PBRT_PARAM_INTEGER);

        FmtParam *mp = fmt_work_find(&w, "mapname", PBRT_PARAM_STRING);
        if (mp && mp->count >= 1) {
            if (c_streq(name, "infinite"))
                (void)fmt_upgrade_rgb_to_scale(&w, "L", &total_scale);
            else if (c_streq(name, "projection"))
                (void)fmt_upgrade_rgb_to_scale(&w, "I", &total_scale);
        }

        total_scale *= fmt_work_upgrade_blackbody(&w, "I");
        total_scale *= fmt_work_upgrade_blackbody(&w, "L");

        if (mp && mp->count >= 1) {
            const char *fn = mp->strings[0];
            mp->removed = true;
            fmt_indent(st, 1);
            fmt_puts(st, "\"string filename\" [ ");
            fmt_quoted(st, fn);
            fmt_puts(st, " ]\n");
        }

        if (total_scale != PBRT_F(1.0)) {
            FmtParam *sc = fmt_work_find(&w, "scale", PBRT_PARAM_FLOAT);
            if (sc && sc->count >= 1) {
                total_scale *= sc->floats[0];
                sc->removed = true;
            }
            fmt_indent(st, 1);
            fmt_printf(st, "\"float scale\" [ %.9g ]\n", (f64)total_scale);
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_area_light_source(void *user, const char *name, const PbrtParamList *pl,
                                     PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    const char *out_name = (st->cfg.upgrade && c_streq(name, "area")) ? "diffuse" : name;
    fmt_indent(st, 0);
    fmt_puts(st, "AreaLightSource ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        Float total_scale = PBRT_F(1.0);
        (void)fmt_upgrade_rgb_to_scale(&w, "scale", &total_scale);
        total_scale *= fmt_work_upgrade_blackbody(&w, "L");
        fmt_work_remove(&w, "nsamples", PBRT_PARAM_INTEGER);
        if (total_scale != PBRT_F(1.0)) {
            FmtParam *sc = fmt_work_find(&w, "scale", PBRT_PARAM_FLOAT);
            if (sc && sc->count >= 1) {
                total_scale *= sc->floats[0];
                sc->removed = true;
            }
            fmt_indent(st, 1);
            fmt_printf(st, "\"float scale\" [ %.9g ]\n", (f64)total_scale);
        }
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_shape(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    FmtParam stack_p[16];
    FmtParamWork w;
    fmt_work_init(&w, stack_p, 16, pl, st->cfg.upgrade);

    // --toply: convert inline trianglemesh -> binary .ply + Shape "plymesh"
    if (st->cfg.to_ply && c_streq(name, "trianglemesh")) {
        u32 min_idx = st->cfg.ply_min_indices > 0 ? st->cfg.ply_min_indices : 500u;
        u32 n_idx = 0, n_pts = 0, n_nrm = 0, n_uv = 0, n_fi = 0;
        const i32   *idx = pbrt_param_get_ints(pl, "indices", &n_idx);
        const Vec3f *pts = pbrt_param_get_point3s(pl, "P", &n_pts);

        bool can_ply = (idx && pts && n_idx >= min_idx && n_idx >= 3 && (n_idx % 3u) == 0 && n_pts > 0);
        if (can_ply) {
            for (u32 i = 0; i < n_idx; ++i) {
                if (idx[i] < 0 || (u32)idx[i] >= n_pts) {
                    can_ply = false;
                    break;
                }
            }
        }

        if (can_ply) {
            const Vec3f *nrm = pbrt_param_get_normal3s(pl, "N", &n_nrm);
            const Vec2f *uv  = pbrt_param_get_point2s(pl, "uv", &n_uv);
            if (!uv)
                uv = pbrt_param_get_point2s(pl, "st", &n_uv);
            const Float *uv_f = nullptr;
            if (!uv) {
                u32 n_uvf = 0;
                uv_f = pbrt_param_get_floats(pl, "uv", &n_uvf);
                if (!uv_f)
                    uv_f = pbrt_param_get_floats(pl, "st", &n_uvf);
                if (uv_f && n_uvf == n_pts * 2u)
                    n_uv = n_pts;
                else
                    uv_f = nullptr;
            }
            const i32 *fi = pbrt_param_get_ints(pl, "faceIndices", &n_fi);
            u32 n_tris = n_idx / 3u;

            const Float *uv_src = (uv && n_uv == n_pts) ? (const Float *)uv : uv_f;
            CTriQuadMesh mesh = {
                .p                 = (Float *)(uintptr_t)pts,
                .n                 = (nrm && n_nrm == n_pts) ? (Float *)(uintptr_t)nrm : nullptr,
                .uv                = (Float *)(uintptr_t)uv_src,
                .n_verts           = (i32)n_pts,
                .tri_indices       = (i32 *)(uintptr_t)idx,
                .n_tris            = (i32)n_tris,
                .quad_indices      = nullptr,
                .n_quads           = 0,
                .tri_face_indices  = (fi && n_fi == n_tris) ? (i32 *)(uintptr_t)fi : nullptr,
                .quad_face_indices = nullptr,
            };

            char rel_name[128];
            c_snprintf(rel_name, sizeof(rel_name), "%s_%05u.ply",
                       st->ply_prefix, ++st->ply_count);
            char *full_path = c_path_join(st->ply_dir, rel_name);
            bool wrote = full_path && c_ply_write(full_path, &mesh);
            sys_free(full_path);

            if (!wrote) {
                st->target->abort_parse = true;
                c_snprintf(st->target->abort_msg, sizeof(st->target->abort_msg),
                           "%s: unable to write PLY file", rel_name);
                fmt_work_free(&w);
                return;
            }

            fmt_work_remove(&w, "indices", PBRT_PARAM_INTEGER);
            fmt_work_remove(&w, "P", PBRT_PARAM_POINT3);
            fmt_work_remove(&w, "N", PBRT_PARAM_NORMAL3);
            fmt_work_remove(&w, "S", PBRT_PARAM_VECTOR3);
            fmt_work_remove(&w, "uv", PBRT_PARAM_POINT2);
            fmt_work_remove(&w, "st", PBRT_PARAM_POINT2);
            fmt_work_remove(&w, "uv", PBRT_PARAM_FLOAT);
            fmt_work_remove(&w, "st", PBRT_PARAM_FLOAT);
            fmt_work_remove(&w, "faceIndices", PBRT_PARAM_INTEGER);

            fmt_indent(st, 0);
            fmt_puts(st, "Shape \"plymesh\" \"string filename\" ");
            fmt_quoted(st, rel_name);
            fmt_putc(st, '\n');
            fmt_emit_param_list(st, &w, false);
            fmt_work_free(&w);
            return;
        }
    }

    fmt_indent(st, 0);
    fmt_puts(st, "Shape ");
    fmt_quoted(st, name);
    fmt_putc(st, '\n');

    if (st->cfg.upgrade) {
        if (c_streq(name, "trianglemesh")) {
            FmtParam *idx = fmt_work_find(&w, "indices", PBRT_PARAM_INTEGER);
            FmtParam *pts = fmt_work_find(&w, "P", PBRT_PARAM_POINT3);
            if (idx && pts && idx->count == 3 && pts->count == 9 &&
                idx->ints[0] == 0 && idx->ints[1] == 1 && idx->ints[2] == 2) {
                idx->removed = true;
            }
            // Upgrade "point2 st", "float uv", "float st" -> "point2 uv"
            FmtParam *st_p2 = fmt_work_find(&w, "st", PBRT_PARAM_POINT2);
            if (st_p2) {
                st_p2->name = "uv";
            } else {
                FmtParam *uv_f = fmt_work_find(&w, "uv", PBRT_PARAM_FLOAT);
                if (!uv_f) uv_f = fmt_work_find(&w, "st", PBRT_PARAM_FLOAT);
                if (uv_f) {
                    uv_f->type     = PBRT_PARAM_POINT2;
                    uv_f->type_str = "point2";
                    uv_f->name     = "uv";
                }
            }
        }
        if (c_streq(name, "bilinearmesh")) {
            FmtParam *idx = fmt_work_find(&w, "indices", PBRT_PARAM_INTEGER);
            FmtParam *pts = fmt_work_find(&w, "P", PBRT_PARAM_POINT3);
            if (idx && pts && idx->count == 4 && pts->count == 12 &&
                idx->ints[0] == 0 && idx->ints[1] == 1 &&
                idx->ints[2] == 2 && idx->ints[3] == 3) {
                idx->removed = true;
            }
        }
        if (c_streq(name, "loopsubdiv")) {
            FmtParam *nl = fmt_work_find(&w, "nlevels", PBRT_PARAM_INTEGER);
            if (nl)
                nl->name = "levels";
        }
        if (c_streq(name, "trianglemesh") || c_streq(name, "plymesh")) {
            fmt_work_remove(&w, "discarddegenerateUVs", PBRT_PARAM_BOOL);
            fmt_work_remove(&w, "shadowalpha", PBRT_PARAM_TEXTURE);
        }
        fmt_work_rename(&w, "Kd", "reflectance");
    }

    fmt_emit_param_list(st, &w, false);
    fmt_work_free(&w);
}

static void fmt_on_object_begin(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    const char *out_name = name;
    char renamed_buf[256];
    if (st->cfg.upgrade) {
        if (fmt_map_get(&st->defined_objects, name) != nullptr) {
            c_snprintf(renamed_buf, sizeof(renamed_buf), "%s-renamed-%u",
                       name, st->obj_rename_cnt++);
            fmt_map_put(&st->defined_objects, name, renamed_buf);
            out_name = fmt_map_get(&st->defined_objects, name);
        } else {
            fmt_map_put(&st->defined_objects, name, name);
        }
    }
    fmt_indent(st, 0);
    fmt_puts(st, "ObjectBegin ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
}

static void fmt_on_object_end(void *user, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "ObjectEnd\n");
}

static void fmt_on_object_instance(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    const char *out_name = name;
    if (st->cfg.upgrade) {
        const char *mapped = fmt_map_get(&st->defined_objects, name);
        if (mapped)
            out_name = mapped;
    }
    fmt_indent(st, 0);
    fmt_puts(st, "ObjectInstance ");
    fmt_quoted(st, out_name);
    fmt_putc(st, '\n');
}

static void fmt_on_include(void *user, const char *raw_fn, const char *resolved, PbrtFileLoc loc) {
    (void)resolved;
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "Include ");
    fmt_quoted(st, raw_fn);
    fmt_putc(st, '\n');
}

static void fmt_on_import(void *user, const char *raw_fn, const char *resolved, PbrtFileLoc loc) {
    (void)resolved;
    (void)loc;
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_indent(st, 0);
    fmt_puts(st, "Import ");
    fmt_quoted(st, raw_fn);
    fmt_putc(st, '\n');
}

static void fmt_on_end_of_files(void *user) {
    PbrtFormatState *st = (PbrtFormatState *)user;
    fmt_flush(st);
}

PbrtFormatState *pbrt_format_target_init(PbrtParserTarget *target, const PbrtFormatConfig *cfg) {
    if (!target)
        return nullptr;
    PbrtFormatState *st = (PbrtFormatState *)sys_alloc_zero(sizeof(PbrtFormatState));
    if (!st)
        return nullptr;

    st->target = target;
    if (cfg) {
        st->cfg = *cfg;
    } else {
        st->cfg.out_fd = 1;
    }
    st->ply_dir    = c_strdup(st->cfg.ply_dir && st->cfg.ply_dir[0] ? st->cfg.ply_dir : ".");
    st->ply_prefix = c_strdup(st->cfg.ply_prefix && st->cfg.ply_prefix[0] ? st->cfg.ply_prefix : "mesh");

    memset(target, 0, sizeof(*target));
    target->user         = st;
    target->upgrade_mode = st->cfg.upgrade;

    target->on_comment             = fmt_on_comment;
    target->on_option              = fmt_on_option;
    target->on_color_space         = fmt_on_color_space;
    target->on_film                = fmt_on_film;
    target->on_camera              = fmt_on_camera;
    target->on_sampler             = fmt_on_sampler;
    target->on_integrator          = fmt_on_integrator;
    target->on_pixel_filter        = fmt_on_pixel_filter;
    target->on_accelerator         = fmt_on_accelerator;
    target->on_world_begin         = fmt_on_world_begin;
    target->on_world_end           = fmt_on_world_end;
    target->on_identity            = fmt_on_identity;
    target->on_translate           = fmt_on_translate;
    target->on_scale               = fmt_on_scale;
    target->on_rotate              = fmt_on_rotate;
    target->on_look_at             = fmt_on_look_at;
    target->on_coordinate_system   = fmt_on_coordinate_system;
    target->on_coord_sys_transform = fmt_on_coord_sys_transform;
    target->on_transform           = fmt_on_transform;
    target->on_concat_transform    = fmt_on_concat_transform;
    target->on_transform_times     = fmt_on_transform_times;
    target->on_active_transform    = fmt_on_active_transform;
    target->on_attribute_begin     = fmt_on_attribute_begin;
    target->on_attribute_end       = fmt_on_attribute_end;
    target->on_transform_begin     = fmt_on_attribute_begin;
    target->on_transform_end       = fmt_on_attribute_end;
    target->on_attribute           = fmt_on_attribute;
    target->on_reverse_orientation = fmt_on_reverse_orientation;
    target->on_texture             = fmt_on_texture;
    target->on_material            = fmt_on_material;
    target->on_make_named_material = fmt_on_make_named_material;
    target->on_named_material      = fmt_on_named_material;
    target->on_make_named_medium   = fmt_on_make_named_medium;
    target->on_medium_interface    = fmt_on_medium_interface;
    target->on_light_source        = fmt_on_light_source;
    target->on_area_light_source   = fmt_on_area_light_source;
    target->on_shape               = fmt_on_shape;
    target->on_object_begin        = fmt_on_object_begin;
    target->on_object_end          = fmt_on_object_end;
    target->on_object_instance     = fmt_on_object_instance;
    target->on_include             = fmt_on_include;
    target->on_import              = fmt_on_import;
    target->on_end_of_files        = fmt_on_end_of_files;
    return st;
}

const char *pbrt_format_target_output(const PbrtFormatState *st, usize *out_len) {
    if (out_len)
        *out_len = st ? st->len : 0;
    return (st && st->buf) ? st->buf : "";
}

u32 pbrt_format_target_ply_count(const PbrtFormatState *st) {
    return st ? st->ply_count : 0;
}

void pbrt_format_target_destroy(PbrtFormatState *st) {
    if (!st)
        return;
    fmt_flush(st);
    sys_free(st->buf);
    sys_free(st->ply_dir);
    sys_free(st->ply_prefix);
    fmt_map_free(&st->defined_textures);
    fmt_map_free(&st->defined_materials);
    fmt_map_free(&st->defined_objects);
    sys_free(st);
}
