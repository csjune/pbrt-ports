// c/src/scene/parser.h — Zero-CRT C23 PBRT-v4 Lexer, Typed Parameter List, Parser & Formatter.
// Implements all #556 fixes: exact INT_MIN parsing, strict number validation (rejecting bare +/-/./1e+),
// normalized Include cycle detection, and strict typed parameter array checking.
#pragma once

#include "core/vecmath.h"
#include "sys/mem.h"
#include "sys/types.h"

static_assert(sizeof(Vec2f) == 2 * sizeof(Float), "Vec2f must be tightly packed f32[2]");
static_assert(sizeof(Vec3f) == 3 * sizeof(Float), "Vec3f must be tightly packed f32[3]");

// ============================================================================
// 1. Source Locations & Error Reporting
// ============================================================================

typedef struct PbrtFileLoc {
    const char *filename; // stable for duration of parse
    u32         line;     // 1-based
    u32         column;   // 1-based
} PbrtFileLoc;

typedef struct PbrtParseError {
    bool        has_error;
    PbrtFileLoc loc;
    char        filename[512];
    char        message[512];
} PbrtParseError;

PBRT_INLINE void pbrt_parse_error_set_loc(PbrtParseError *e, PbrtFileLoc loc) {
    if (!e) return;
    e->loc.line   = loc.line;
    e->loc.column = loc.column;
    if (loc.filename && loc.filename[0]) {
        if (loc.filename != e->filename) {
            usize n = strlen(loc.filename);
            if (n >= sizeof(e->filename)) n = sizeof(e->filename) - 1;
            memcpy(e->filename, loc.filename, n);
            e->filename[n] = '\0';
        }
        e->loc.filename = e->filename;
    } else {
        e->filename[0] = '\0';
        e->loc.filename = nullptr;
    }
}

PBRT_INLINE void pbrt_parse_error_copy(PbrtParseError *dst, const PbrtParseError *src) {
    if (!dst || !src) return;
    if (dst != src) *dst = *src;
    if (dst->filename[0]) {
        dst->loc.filename = dst->filename;
    } else if (src->loc.filename && src->loc.filename[0]) {
        pbrt_parse_error_set_loc(dst, src->loc);
    } else {
        dst->loc.filename = nullptr;
    }
}

// ============================================================================
// 2. Zero-Copy Streaming / Mmap Lexer (implemented in lexer.c)
// ============================================================================

typedef enum : u8 {
    PBRT_TOK_EOF     = 0,
    PBRT_TOK_IDENT   = 1, // unquoted directive, identifier, number, or true/false
    PBRT_TOK_STRING  = 2, // quoted string (dequoted content in ptr[0..len))
    PBRT_TOK_LBRACK  = 3, // '['
    PBRT_TOK_RBRACK  = 4, // ']'
    PBRT_TOK_COMMENT = 5, // '#...' (emitted only when lex->emit_comments == true)
    PBRT_TOK_ERROR   = 6, // lex error (details in lex->err)
} PbrtTokenKind;

typedef struct PbrtToken {
    PbrtTokenKind kind;
    const char   *ptr;  // zero-copy slice into source buffer (or lex->scratch if escaped)
    usize         len;
    PbrtFileLoc   loc;
} PbrtToken;

typedef enum : u8 {
    PBRT_LEX_SRC_BORROWED = 0, // caller owns buffer
    PBRT_LEX_SRC_MMAP     = 1, // unmap via sys_munmap_file(..., true)
    PBRT_LEX_SRC_HEAP     = 2, // free via sys_free
} PbrtLexSrcKind;

typedef struct PbrtLexer {
    const char    *buf;
    usize          len;
    usize          pos;
    const char    *line_start;
    u32            line;
    const char    *filename;
    bool           owns_filename;
    bool           emit_comments;
    PbrtLexSrcKind src_kind;

    // 1-token lookahead / unget buffer
    bool           has_peek;
    PbrtToken      peek_tok;

    // Scratch buffer for unescaping quoted strings
    char          *scratch;
    usize          scratch_cap;

    // Last lexer error
    PbrtParseError err;
} PbrtLexer;

// Lifecycle: open plain .pbrt, .pbrt.gz (via c_gzip_decompress), "-" (stdin), or in-memory buffer.
bool pbrt_lexer_open_file(PbrtLexer *lex, const char *path, PbrtParseError *out_err);
bool pbrt_lexer_init_memory(PbrtLexer *lex, const char *src, usize len, const char *filename,
                            PbrtParseError *out_err);
void pbrt_lexer_close(PbrtLexer *lex);

// Token operations
PbrtToken pbrt_lexer_next(PbrtLexer *lex);
PbrtToken pbrt_lexer_peek(PbrtLexer *lex);
void      pbrt_lexer_unget(PbrtLexer *lex, PbrtToken tok);

// Token comparison helpers
PBRT_INLINE bool pbrt_tok_eq(PbrtToken t, const char *lit) {
    usize n = strlen(lit);
    return t.len == n && (n == 0 || memcmp(t.ptr, lit, n) == 0);
}

// Strict #556 number parsers (reject bare +, -, ., +., -., 1e, 1e+, trailing junk; exact INT_MIN)
bool pbrt_lex_parse_i32(const char *s, usize len, i32 *out);
bool pbrt_lex_parse_i64(const char *s, usize len, i64 *out);
bool pbrt_lex_parse_f64(const char *s, usize len, f64 *out);
bool pbrt_lex_parse_f32(const char *s, usize len, Float *out);

// High-throughput direct array scanners (after '[' has been consumed, when !emit_comments).
// Allocates final array in `arena` (exact size, zero doubling waste for small arrays <= 256).
bool pbrt_lex_scan_float_array(PbrtLexer *lex, SysArena *arena, Float **out_data, u32 *out_count,
                               PbrtFileLoc start_loc, PbrtParseError *out_err);
bool pbrt_lex_scan_int_array(PbrtLexer *lex, SysArena *arena, i32 **out_data, u32 *out_count,
                             PbrtFileLoc start_loc, PbrtParseError *out_err);

// ============================================================================
// 3. Typed Parameter List (SysArena-backed, zero per-directive malloc churn)
// ============================================================================

typedef enum : u8 {
    PBRT_PARAM_UNKNOWN   = 0,
    PBRT_PARAM_BOOL      = 1,
    PBRT_PARAM_INTEGER   = 2,
    PBRT_PARAM_FLOAT     = 3,
    PBRT_PARAM_POINT2    = 4,
    PBRT_PARAM_VECTOR2   = 5,
    PBRT_PARAM_POINT3    = 6,
    PBRT_PARAM_VECTOR3   = 7,
    PBRT_PARAM_NORMAL3   = 8,
    PBRT_PARAM_SPECTRUM  = 9,
    PBRT_PARAM_RGB       = 10,
    PBRT_PARAM_BLACKBODY = 11,
    PBRT_PARAM_TEXTURE   = 12,
    PBRT_PARAM_STRING    = 13,
} PbrtParamType;

typedef enum : u8 {
    PBRT_VAL_NONE   = 0,
    PBRT_VAL_FLOAT  = 1,
    PBRT_VAL_INT    = 2,
    PBRT_VAL_BOOL   = 3,
    PBRT_VAL_STRING = 4,
} PbrtValKind;

typedef enum : u8 {
    PBRT_SPEC_NONE         = 0,
    PBRT_SPEC_RGB          = 1, // "rgb" / "color" (3 floats)
    PBRT_SPEC_BLACKBODY    = 2, // "blackbody" (1 float temp, or legacy 2 floats temp + scale)
    PBRT_SPEC_INLINE_PAIRS = 3, // "spectrum" [ lambda0 val0 lambda1 val1 ... ]
    PBRT_SPEC_NAMED        = 4, // "spectrum" "metal-Cu-eta" (no '/', '\\', '.')
    PBRT_SPEC_FILENAME     = 5, // "spectrum" "spds/foo.spd" (contains '/', '\\', or '.')
    PBRT_SPEC_TEXTURE      = 6, // "texture" "texname"
} PbrtSpectrumKind;

typedef struct PbrtParsedParam {
    PbrtParamType type;
    PbrtValKind   val_kind;
    bool          used;
    bool          may_be_unused;
    u32           count;     // scalar element count (floats, ints, bools, or strings)
    const char   *name;      // NUL-terminated, arena-backed
    const char   *raw_type;  // original type keyword (e.g. "normal", "point", "color")
    union {
        Float         *floats;
        i32         *ints;
        u8          *bools;
        const char **strings;
        void        *raw;
    } values;
    PbrtFileLoc   loc;
} PbrtParsedParam;

typedef struct PbrtParamList {
    PbrtParsedParam *params;
    u32              count;
    u32              cap;
} PbrtParamList;

// Canonical type keyword ("bool", "integer", "float", "point2", "vector2", "point3",
// "vector3", "normal", "spectrum", "rgb", "blackbody", "texture", "string").
const char   *pbrt_param_type_name(PbrtParamType type);
PbrtParamType pbrt_param_type_from_str(const char *s, usize len);

// Parameter lookup (reverse scan: later declaration shadows earlier, matching pbrt-v4)
PbrtParsedParam *pbrt_param_find(const PbrtParamList *pl, const char *name);
PbrtParsedParam *pbrt_param_find_typed(const PbrtParamList *pl, const char *name, PbrtParamType type);
PbrtParsedParam *pbrt_param_find_spectrum(const PbrtParamList *pl, const char *name,
                                          PbrtSpectrumKind *out_kind);

// Scalar getters (mark matched param->used = true)
Float         pbrt_param_get_one_float(const PbrtParamList *pl, const char *name, Float def);
i32         pbrt_param_get_one_int(const PbrtParamList *pl, const char *name, i32 def);
bool        pbrt_param_get_one_bool(const PbrtParamList *pl, const char *name, bool def);
const char *pbrt_param_get_one_string(const PbrtParamList *pl, const char *name, const char *def);
Vec2f       pbrt_param_get_one_point2(const PbrtParamList *pl, const char *name, Vec2f def);
Vec2f       pbrt_param_get_one_vector2(const PbrtParamList *pl, const char *name, Vec2f def);
Vec3f       pbrt_param_get_one_point3(const PbrtParamList *pl, const char *name, Vec3f def);
Vec3f       pbrt_param_get_one_vector3(const PbrtParamList *pl, const char *name, Vec3f def);
Vec3f       pbrt_param_get_one_normal3(const PbrtParamList *pl, const char *name, Vec3f def);
Vec3f       pbrt_param_get_one_rgb(const PbrtParamList *pl, const char *name, Vec3f def,
                                   bool *out_found);
const char *pbrt_param_get_texture(const PbrtParamList *pl, const char *name);

// Array getters (mark matched param->used = true; out_count = item count, e.g. # of Vec3f)
const Float         *pbrt_param_get_floats(const PbrtParamList *pl, const char *name, u32 *out_count);
const i32         *pbrt_param_get_ints(const PbrtParamList *pl, const char *name, u32 *out_count);
const u8          *pbrt_param_get_bools(const PbrtParamList *pl, const char *name, u32 *out_count);
const char *const *pbrt_param_get_strings(const PbrtParamList *pl, const char *name, u32 *out_count);
const Vec2f       *pbrt_param_get_point2s(const PbrtParamList *pl, const char *name, u32 *out_count);
const Vec2f       *pbrt_param_get_vector2s(const PbrtParamList *pl, const char *name, u32 *out_count);
const Vec3f       *pbrt_param_get_point3s(const PbrtParamList *pl, const char *name, u32 *out_count);
const Vec3f       *pbrt_param_get_vector3s(const PbrtParamList *pl, const char *name, u32 *out_count);
const Vec3f       *pbrt_param_get_normal3s(const PbrtParamList *pl, const char *name, u32 *out_count);

bool pbrt_param_has_unused(const PbrtParamList *pl, const PbrtParsedParam **out_first_unused);

// ============================================================================
// 4. Complete PBRT-v4 Directive Callback Interface (PbrtParserTarget)
// ============================================================================

typedef enum : u8 {
    PBRT_ACTIVE_XFORM_ALL        = 0,
    PBRT_ACTIVE_XFORM_START_TIME = 1,
    PBRT_ACTIVE_XFORM_END_TIME   = 2,
} PbrtActiveTransform;

typedef struct PbrtParserTarget {
    void *user;

    // Mode flags
    bool  upgrade_mode;   // allow legacy v3 bool strings, WorldEnd, TransformBegin/End
    bool  abort_parse;    // callback may set true to halt parsing immediately
    char  abort_msg[256]; // optional error message when abort_parse == true

    // Options & Globals
    void (*on_option)(void *user, const char *name, const char *value, PbrtFileLoc loc);
    void (*on_color_space)(void *user, const char *name, PbrtFileLoc loc);
    void (*on_film)(void *user, const char *type, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_camera)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_sampler)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_integrator)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_pixel_filter)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_accelerator)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_world_begin)(void *user, PbrtFileLoc loc);
    void (*on_world_end)(void *user, PbrtFileLoc loc); // legacy v3

    // Transforms
    void (*on_identity)(void *user, PbrtFileLoc loc);
    void (*on_translate)(void *user, Float dx, Float dy, Float dz, PbrtFileLoc loc);
    void (*on_scale)(void *user, Float sx, Float sy, Float sz, PbrtFileLoc loc);
    void (*on_rotate)(void *user, Float angle, Float ax, Float ay, Float az, PbrtFileLoc loc);
    void (*on_look_at)(void *user, Float ex, Float ey, Float ez, Float lx, Float ly, Float lz,
                       Float ux, Float uy, Float uz, PbrtFileLoc loc);
    void (*on_coordinate_system)(void *user, const char *name, PbrtFileLoc loc);
    void (*on_coord_sys_transform)(void *user, const char *name, PbrtFileLoc loc);
    void (*on_transform)(void *user, const Float m[16], PbrtFileLoc loc);
    void (*on_concat_transform)(void *user, const Float m[16], PbrtFileLoc loc);
    void (*on_transform_times)(void *user, Float start, Float end, PbrtFileLoc loc);
    void (*on_active_transform)(void *user, PbrtActiveTransform mode, PbrtFileLoc loc);

    // State & Scopes
    void (*on_attribute_begin)(void *user, PbrtFileLoc loc);
    void (*on_attribute_end)(void *user, PbrtFileLoc loc);
    void (*on_transform_begin)(void *user, PbrtFileLoc loc); // if nullptr, falls back to on_attribute_begin
    void (*on_transform_end)(void *user, PbrtFileLoc loc);   // if nullptr, falls back to on_attribute_end
    void (*on_attribute)(void *user, const char *target_name, const PbrtParamList *params,
                         PbrtFileLoc loc);
    void (*on_reverse_orientation)(void *user, PbrtFileLoc loc);

    // Materials & Textures
    void (*on_texture)(void *user, const char *name, const char *type, const char *texname,
                       const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_material)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_make_named_material)(void *user, const char *name, const PbrtParamList *params,
                                   PbrtFileLoc loc);
    void (*on_named_material)(void *user, const char *name, PbrtFileLoc loc);

    // Media
    void (*on_make_named_medium)(void *user, const char *name, const PbrtParamList *params,
                                 PbrtFileLoc loc);
    void (*on_medium_interface)(void *user, const char *inside, const char *outside, PbrtFileLoc loc);

    // Lights & Shapes
    void (*on_light_source)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_area_light_source)(void *user, const char *name, const PbrtParamList *params,
                                 PbrtFileLoc loc);
    void (*on_shape)(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc);
    void (*on_object_begin)(void *user, const char *name, PbrtFileLoc loc);
    void (*on_object_end)(void *user, PbrtFileLoc loc);
    void (*on_object_instance)(void *user, const char *name, PbrtFileLoc loc);

    // Optional File / Comment / Completion Hooks
    // If on_include == nullptr: parser resolves relative to current file dir, checks normalized
    //   cycles, and expands inline. If non-null: callback receives raw & resolved path instead.
    // If on_import == nullptr: parser expands inline with cycle detection. If non-null: callback
    //   handles v4 parallel/isolated Import cleanly.
    void (*on_include)(void *user, const char *raw_filename, const char *resolved_path, PbrtFileLoc loc);
    void (*on_import)(void *user, const char *raw_filename, const char *resolved_path, PbrtFileLoc loc);
    void (*on_comment)(void *user, const char *text, usize len, PbrtFileLoc loc);
    void (*on_end_of_files)(void *user);
} PbrtParserTarget;

// ============================================================================
// 5. Public Parser Entrypoints & Formatting / Upgrade / ToPly Target
// ============================================================================

bool pbrt_parse_file(const char *path, PbrtParserTarget *target, PbrtParseError *out_err);
bool pbrt_parse_files(const char *const *paths, u32 n_paths, PbrtParserTarget *target,
                      PbrtParseError *out_err);
bool pbrt_parse_string(const char *src, usize len, const char *filename,
                       PbrtParserTarget *target, PbrtParseError *out_err);

// Built-in pretty-printer target for --format, --upgrade (v3->v4), and --toply
typedef struct PbrtFormatConfig {
    bool        upgrade;         // rewrite v3 syntax/materials/lights/filters to v4
    bool        to_ply;          // convert inline trianglemesh -> binary .ply + plymesh
    u32         ply_min_indices; // 0 => default 500 (matching pbrt-v4); e.g. 1 forces all meshes
    const char *ply_dir;         // output dir for .ply files (nullptr => ".")
    const char *ply_prefix;      // filename prefix (nullptr => "mesh")
    i32         out_fd;          // output fd when !capture_to_buf (e.g. 1 for stdout)
    bool        capture_to_buf;  // true => buffer output in memory (read via pbrt_format_target_output)
} PbrtFormatConfig;

typedef struct PbrtFormatState PbrtFormatState;

[[nodiscard]] PbrtFormatState *pbrt_format_target_init(PbrtParserTarget *target,
                                                       const PbrtFormatConfig *cfg);
const char *pbrt_format_target_output(const PbrtFormatState *st, usize *out_len);
u32         pbrt_format_target_ply_count(const PbrtFormatState *st);
void        pbrt_format_target_destroy(PbrtFormatState *st);
