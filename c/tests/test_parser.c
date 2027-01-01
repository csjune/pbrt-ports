// c/tests/test_parser.c — Zero-CRT C23 unit & 19-scene production smoke tests for PBRT lexer/parser.
#include "codec/codec.h"
#include "gzip_fixture.h"
#include "scene/number.h"
#include "scene/parser.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"
#include "sys/types.h"

// ============================================================================
// Counting Target for Comprehensive & Real-Scene Smoke Tests
// ============================================================================

typedef struct {
    u64 directives;
    u64 shapes;
    u64 materials;
    u64 textures;
    u64 lights;
    u64 area_lights;
    u64 media;
    u64 transforms;
    u64 attr_begins;
    u64 attr_ends;
    u64 obj_begins;
    u64 obj_ends;
    u64 obj_instances;
    u64 world_begins;
    u64 imports;
    u64 end_of_files;
    u64 total_params;
    u64 total_vertices;
} CountStats;

static void cnt_opt(void *u, const char *a, const char *b, PbrtFileLoc l) { (void)a;(void)b;(void)l; ++((CountStats*)u)->directives; }
static void cnt_cs(void *u, const char *a, PbrtFileLoc l) { (void)a;(void)l; ++((CountStats*)u)->directives; }
static void cnt_pl(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats *)u;
    ++s->directives;
    s->total_params += pl->count;
}
static void cnt_wb(void *u, PbrtFileLoc l) { (void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->world_begins; }
static void cnt_xf0(void *u, PbrtFileLoc l) { (void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_xf2(void *u, Float a, Float b, PbrtFileLoc l) { (void)a;(void)b;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_xf3(void *u, Float a, Float b, Float c, PbrtFileLoc l) { (void)a;(void)b;(void)c;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_xf4(void *u, Float a, Float b, Float c, Float d, PbrtFileLoc l) { (void)a;(void)b;(void)c;(void)d;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_xf9(void *u, Float a, Float b, Float c, Float d, Float e, Float f, Float g, Float h, Float i, PbrtFileLoc l) {
    (void)a;(void)b;(void)c;(void)d;(void)e;(void)f;(void)g;(void)h;(void)i;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms;
}
static void cnt_xf16(void *u, const Float m[16], PbrtFileLoc l) { (void)m;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_xfs(void *u, const char *n, PbrtFileLoc l) { (void)n;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_axf(void *u, PbrtActiveTransform m, PbrtFileLoc l) { (void)m;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->transforms; }
static void cnt_ab(void *u, PbrtFileLoc l) { (void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->attr_begins; }
static void cnt_ae(void *u, PbrtFileLoc l) { (void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->attr_ends; }
static void cnt_rev(void *u, PbrtFileLoc l) { (void)l; ++((CountStats*)u)->directives; }
static void cnt_tex(void *u, const char *a, const char *b, const char *c, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)b;(void)c;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->textures; s->total_params += pl->count;
}
static void cnt_mat(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->materials; s->total_params += pl->count;
}
static void cnt_nmat(void *u, const char *a, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->materials;
}
static void cnt_med(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->media; s->total_params += pl->count;
}
static void cnt_medif(void *u, const char *a, const char *b, PbrtFileLoc l) {
    (void)a;(void)b;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->media;
}
static void cnt_light(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->lights; s->total_params += pl->count;
}
static void cnt_alight(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u; ++s->directives; ++s->area_lights; s->total_params += pl->count;
}
static void cnt_shape(void *u, const char *a, const PbrtParamList *pl, PbrtFileLoc l) {
    (void)a;(void)l;
    CountStats *s = (CountStats*)u;
    ++s->directives;
    ++s->shapes;
    s->total_params += pl->count;
    u32 n_pts = 0;
    if (pbrt_param_get_point3s(pl, "P", &n_pts))
        s->total_vertices += n_pts;
}
static void cnt_ob(void *u, const char *a, PbrtFileLoc l) { (void)a;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->obj_begins; }
static void cnt_oe(void *u, PbrtFileLoc l) { (void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->obj_ends; }
static void cnt_oi(void *u, const char *a, PbrtFileLoc l) { (void)a;(void)l; CountStats *s = (CountStats*)u; ++s->directives; ++s->obj_instances; }
static void cnt_eof(void *u) { ++((CountStats*)u)->end_of_files; }

static void init_counting_target(PbrtParserTarget *t, CountStats *stats) {
    memset(t, 0, sizeof(*t));
    memset(stats, 0, sizeof(*stats));
    t->user                   = stats;
    t->on_option              = cnt_opt;
    t->on_color_space         = cnt_cs;
    t->on_film                = cnt_pl;
    t->on_camera              = cnt_pl;
    t->on_sampler             = cnt_pl;
    t->on_integrator          = cnt_pl;
    t->on_pixel_filter        = cnt_pl;
    t->on_accelerator         = cnt_pl;
    t->on_world_begin         = cnt_wb;
    t->on_identity            = cnt_xf0;
    t->on_translate           = cnt_xf3;
    t->on_scale               = cnt_xf3;
    t->on_rotate              = cnt_xf4;
    t->on_look_at             = cnt_xf9;
    t->on_coordinate_system   = cnt_xfs;
    t->on_coord_sys_transform = cnt_xfs;
    t->on_transform           = cnt_xf16;
    t->on_concat_transform    = cnt_xf16;
    t->on_transform_times     = cnt_xf2;
    t->on_active_transform    = cnt_axf;
    t->on_attribute_begin     = cnt_ab;
    t->on_attribute_end       = cnt_ae;
    t->on_attribute           = cnt_pl;
    t->on_reverse_orientation = cnt_rev;
    t->on_texture             = cnt_tex;
    t->on_material            = cnt_mat;
    t->on_make_named_material = cnt_mat;
    t->on_named_material      = cnt_nmat;
    t->on_make_named_medium   = cnt_med;
    t->on_medium_interface    = cnt_medif;
    t->on_light_source        = cnt_light;
    t->on_area_light_source   = cnt_alight;
    t->on_shape               = cnt_shape;
    t->on_object_begin        = cnt_ob;
    t->on_object_end          = cnt_oe;
    t->on_object_instance     = cnt_oi;
    t->on_end_of_files        = cnt_eof;
}

// ============================================================================
// 1. Lexer Basics, Escapes, Line/Col Tracking & Error Cases
// ============================================================================

static void test_lexer_basics_and_errors(void) {
    // Tightly packed tokens, comments, escapes
    const char *src = "Shape\"sphere\" # foo bar [\n\"float radius\\\"\\\\\\n\\t\" [1]\n";
    PbrtLexer lex;
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, src, strlen(src), "mem.pbrt", &err));
    lex.emit_comments = true;

    PbrtToken t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_IDENT);
    EXPECT_TRUE(pbrt_tok_eq(t, "Shape"));
    EXPECT_EQ_I64(t.loc.line, 1);
    EXPECT_EQ_I64(t.loc.column, 1);

    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_STRING);
    EXPECT_TRUE(pbrt_tok_eq(t, "sphere"));
    EXPECT_EQ_I64(t.loc.line, 1);
    EXPECT_EQ_I64(t.loc.column, 6);

    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_COMMENT);
    EXPECT_TRUE(pbrt_tok_eq(t, "# foo bar ["));

    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_STRING);
    EXPECT_TRUE(pbrt_tok_eq(t, "float radius\"\\\n\t"));
    EXPECT_EQ_I64(t.loc.line, 2);
    EXPECT_EQ_I64(t.loc.column, 1);

    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_LBRACK);
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_IDENT);
    EXPECT_TRUE(pbrt_tok_eq(t, "1"));
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_RBRACK);
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_EOF);
    pbrt_lexer_close(&lex);

    // Unterminated string at newline
    const char *bad1 = "Shape \"sphere\n\"";
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, bad1, strlen(bad1), "bad1.pbrt", &err));
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_IDENT);
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_ERROR);
    EXPECT_TRUE(c_strstr(lex.err.message, "unterminated") != nullptr);
    pbrt_lexer_close(&lex);

    // Premature EOF inside string and after backslash
    const char *bad2 = "\"abc\\";
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, bad2, strlen(bad2), "bad2.pbrt", &err));
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_ERROR);
    EXPECT_TRUE(c_strstr(lex.err.message, "premature EOF") != nullptr);
    pbrt_lexer_close(&lex);

    // Invalid escape sequence
    const char *bad3 = "\"abc\\z\"";
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, bad3, strlen(bad3), "bad3.pbrt", &err));
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_ERROR);
    EXPECT_TRUE(c_strstr(lex.err.message, "escaped") != nullptr);
    pbrt_lexer_close(&lex);

    // UTF-16 BOM rejection
    const u8 utf16[4] = { 0xFF, 0xFE, 'A', 0 };
    EXPECT_TRUE(!pbrt_lexer_init_memory(&lex, (const char *)utf16, 4, "u16.pbrt", &err));
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "UTF-16") != nullptr);

    // UTF-8 BOM skipping
    const char utf8_bom[] = "\xEF\xBB\xBFWorldBegin";
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, utf8_bom, sizeof(utf8_bom) - 1, "u8.pbrt", &err));
    t = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(t.kind, PBRT_TOK_IDENT);
    EXPECT_TRUE(pbrt_tok_eq(t, "WorldBegin"));
    pbrt_lexer_close(&lex);
}

// ============================================================================
// 2. #556 Exact INT_MIN & Strict Number Validation
// ============================================================================

typedef struct {
    i32 ints[8];
    u32 n_ints;
    Float floats[8];
    u32 n_floats;
} IntFloatCap;

static void cap_integrator(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)name; (void)loc;
    IntFloatCap *c = (IntFloatCap *)user;
    u32 ni = 0, nf = 0;
    const i32 *iv = pbrt_param_get_ints(pl, "vals", &ni);
    const Float *fv = pbrt_param_get_floats(pl, "fvals", &nf);
    if (iv && ni <= 8) {
        memcpy(c->ints, iv, ni * sizeof(i32));
        c->n_ints = ni;
    }
    if (fv && nf <= 8) {
        memcpy(c->floats, fv, nf * sizeof(Float));
        c->n_floats = nf;
    }
}

static void test_issue556_numbers_and_int_min(void) {
    // Direct i32 parser checks
    i32 iv = 0;
    EXPECT_TRUE(pbrt_lex_parse_i32("-2147483648", 11, &iv) && iv == INT32_MIN);
    EXPECT_TRUE(pbrt_lex_parse_i32("2147483647", 10, &iv) && iv == INT32_MAX);
    EXPECT_TRUE(pbrt_lex_parse_i32("+2147483647", 11, &iv) && iv == INT32_MAX);
    EXPECT_TRUE(pbrt_lex_parse_i32("0", 1, &iv) && iv == 0);
    EXPECT_TRUE(pbrt_lex_parse_i32("-0", 2, &iv) && iv == 0);
    EXPECT_TRUE(pbrt_lex_parse_i32("000000000000000000042", 21, &iv) && iv == 42);
    EXPECT_TRUE(!pbrt_lex_parse_i32("2147483648", 10, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("-2147483649", 11, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("+", 1, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("-", 1, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("", 0, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("1.5", 3, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("1e2", 3, &iv));
    EXPECT_TRUE(!pbrt_lex_parse_i32("12a", 3, &iv));

    // Direct i64 parser checks (exact INT64_MIN)
    i64 i64v = 0;
    EXPECT_TRUE(pbrt_lex_parse_i64("-9223372036854775808", 20, &i64v) && i64v == INT64_MIN);
    EXPECT_TRUE(pbrt_lex_parse_i64("9223372036854775807", 19, &i64v) && i64v == INT64_MAX);
    EXPECT_TRUE(!pbrt_lex_parse_i64("9223372036854775808", 19, &i64v));
    EXPECT_TRUE(!pbrt_lex_parse_i64("-9223372036854775809", 20, &i64v));
    EXPECT_TRUE(!pbrt_lex_parse_i64("+", 1, &i64v));
    EXPECT_TRUE(!pbrt_lex_parse_i64("-", 1, &i64v));

    // Direct f64 parser checks (valid & invalid #556 edge cases)
    f64 dv = 0.0;
    EXPECT_TRUE(pbrt_lex_parse_f64("0", 1, &dv) && dv == 0.0);
    EXPECT_TRUE(pbrt_lex_parse_f64("-0.0", 4, &dv) && (f64_to_u64(dv) >> 63) == 1u);
    EXPECT_TRUE(pbrt_lex_parse_f64(".5", 2, &dv)); EXPECT_NEAR_F64(dv, 0.5, 1e-15);
    EXPECT_TRUE(pbrt_lex_parse_f64("-.75", 4, &dv)); EXPECT_NEAR_F64(dv, -0.75, 1e-15);
    EXPECT_TRUE(pbrt_lex_parse_f64("1.", 2, &dv)); EXPECT_NEAR_F64(dv, 1.0, 1e-15);
    EXPECT_TRUE(pbrt_lex_parse_f64("0.000007", 8, &dv)); EXPECT_NEAR_F64(dv, 7e-6, 1e-20);
    EXPECT_TRUE(pbrt_lex_parse_f64("10000000000", 11, &dv)); EXPECT_NEAR_F64(dv, 1e10, 1e-5);
    EXPECT_TRUE(pbrt_lex_parse_f64("-4.2861222e-16", 14, &dv)); EXPECT_NEAR_F64(dv, -4.2861222e-16, 1e-28);
    EXPECT_TRUE(pbrt_lex_parse_f64("-5e-51", 6, &dv)); EXPECT_NEAR_F64(dv, -5e-51, 1e-62);
    EXPECT_TRUE(pbrt_lex_parse_f64("1234567890123456.5", 18, &dv)); EXPECT_NEAR_F64(dv, 1234567890123456.5, 1.0);

    // Invalid floats MUST be rejected (not parsed as 0!)
    static const char *const bad_floats[] = {
        "", "+", "-", ".", "+.", "-.", "1e", "1E", "1e+", "1e-", ".5e", "1.e+",
        "e5", "E+5", ".e5", "1.2.3", "12abc", "1e2x", "abc", "true", "false"
    };
    for (usize i = 0; i < ARRAY_LEN(bad_floats); ++i) {
        EXPECT_TRUE(!pbrt_lex_parse_f64(bad_floats[i], strlen(bad_floats[i]), &dv));
    }

    // Full parser INT_MIN test matching v4 ParseIntMinValue
    IntFloatCap cap = {};
    PbrtParserTarget target = {};
    target.user          = &cap;
    target.on_integrator = cap_integrator;
    const char *scene =
        "Integrator \"path\" \"integer vals\" [ -2147483648 2147483647 0 -1 ] "
        "\"float fvals\" [ 10000000000 -0.000007 ]";
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(scene, strlen(scene), "intmin.pbrt", &target, &err));
    EXPECT_TRUE(!err.has_error);
    EXPECT_EQ_I64(cap.n_ints, 4);
    EXPECT_EQ_I64(cap.ints[0], INT32_MIN);
    EXPECT_EQ_I64(cap.ints[1], INT32_MAX);
    EXPECT_EQ_I64(cap.ints[2], 0);
    EXPECT_EQ_I64(cap.ints[3], -1);
    EXPECT_EQ_I64(cap.n_floats, 2);
    EXPECT_NEAR_F32(cap.floats[0], PBRT_F(1e10), PBRT_F(1e3));
    EXPECT_NEAR_F32(cap.floats[1], -PBRT_F(7e-6), PBRT_F(1e-10));
}

// ============================================================================
// 3. #556 Type-Mismatch & Invalid Directive Rejection
// ============================================================================

static void test_issue556_type_mismatches(void) {
    static const char *const bad_scenes[] = {
        "Integrator \"path\" \"integer x\" [ 1.5 ]",
        "Integrator \"path\" \"integer x\" [ 2147483648 ]",
        "Integrator \"path\" \"integer x\" [ -2147483649 ]",
        "Integrator \"path\" \"integer x\" [ - ]",
        "Integrator \"path\" \"integer x\" [ + ]",
        "Integrator \"path\" \"integer x\" [ \"123\" ]",
        "Integrator \"path\" \"integer x\" 1.5",
        "Integrator \"path\" \"float x\" [ \"abc\" ]",
        "Integrator \"path\" \"float x\" [ + ]",
        "Integrator \"path\" \"float x\" [ - ]",
        "Integrator \"path\" \"float x\" [ . ]",
        "Integrator \"path\" \"float x\" [ +. ]",
        "Integrator \"path\" \"float x\" [ -. ]",
        "Integrator \"path\" \"float x\" [ 1e ]",
        "Integrator \"path\" \"float x\" [ 1e+ ]",
        "Integrator \"path\" \"float x\" [ true ]",
        "Integrator \"path\" \"float x\" -",
        "Integrator \"path\" \"bool x\" [ 1 ]",
        "Integrator \"path\" \"bool x\" [ 0 ]",
        "Integrator \"path\" \"bool x\" [ \"true\" ]",
        "Integrator \"path\" \"bool x\" 1",
        "Integrator \"path\" \"string x\" [ 123 ]",
        "Integrator \"path\" \"string x\" true",
        "Integrator \"path\" \"texture x\" [ 42 ]",
        "Integrator \"path\" \"spectrum x\" [ 400 \"foo\" ]",
        "Integrator \"path\" \"spectrum x\" [ \"metal-Cu-eta\" 500 ]",
        "Integrator \"path\" \"bogustype x\" [ 1 ]",
        "Integrator \"path\" \"float x\" [ ]",
        "Integrator \"path\" \"float\" [ 1 ]",
        "Translate + 0 0",
        "Translate 1e+ 0 0",
        "Scale 1 - 1",
        "Transform [ 1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 ]", // only 15 floats
        "UnknownDirective \"foo\"",
    };

    CountStats stats;
    PbrtParserTarget target;
    for (usize i = 0; i < ARRAY_LEN(bad_scenes); ++i) {
        init_counting_target(&target, &stats);
        PbrtParseError err = {};
        bool ok = pbrt_parse_string(bad_scenes[i], strlen(bad_scenes[i]), "bad.pbrt", &target, &err);
        if (ok || !err.has_error) {
            c_eprintf("    Expected rejection for case %zu: %s\n", i, bad_scenes[i]);
            g_cur_failed = true;
        }
    }

    // Legacy quoted bool IS allowed when upgrade_mode = true
    init_counting_target(&target, &stats);
    target.upgrade_mode = true;
    PbrtParseError err = {};
    const char *v3_bool = "Integrator \"path\" \"bool regularize\" [ \"true\" ] WorldEnd";
    EXPECT_TRUE(pbrt_parse_string(v3_bool, strlen(v3_bool), "v3bool.pbrt", &target, &err));
    EXPECT_TRUE(!err.has_error);
}

// ============================================================================
// 4. #556 Normalized Include Cycle Detection & Import Hook
// ============================================================================

typedef struct {
    u32  import_calls;
    char last_raw[128];
    char last_resolved[256];
} ImportCap;

static void cap_import_cb(void *user, const char *raw, const char *resolved, PbrtFileLoc loc) {
    (void)loc;
    ImportCap *ic = (ImportCap *)user;
    ++ic->import_calls;
    c_snprintf(ic->last_raw, sizeof(ic->last_raw), "%s", raw);
    c_snprintf(ic->last_resolved, sizeof(ic->last_resolved), "%s", resolved);
}

static void test_include_depth_boundary(void) {
    // Only the starting file differs. The 64th live frame may read the shape,
    // but it cannot open a 65th frame. Every path is distinct.
    char path[96], text[64];
    for (i32 i = 0; i <= 64; ++i) {
        c_snprintf(path, sizeof(path), "build/test_tmp/depth-%d.pbrt", i);
        if (i == 64)
            c_snprintf(text, sizeof(text), "Shape \"sphere\"\n");
        else
            c_snprintf(text, sizeof(text), "Identity\nInclude \"depth-%d.pbrt\"\n", i + 1);
        EXPECT_TRUE(sys_write_entire_file(path, text, strlen(text)));
    }

    CountStats stats;
    PbrtParserTarget target;
    PbrtParseError err = {};
    init_counting_target(&target, &stats);
    EXPECT_TRUE(!pbrt_parse_file("build/test_tmp/depth-0.pbrt", &target, &err));
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "maximum Include depth (64)") != nullptr);
    EXPECT_TRUE(err.loc.filename && c_strstr(err.loc.filename, "depth-63.pbrt") != nullptr);
    EXPECT_EQ_I64(err.loc.line, 2);
    EXPECT_EQ_I64(err.loc.column, 1);
    EXPECT_EQ_I64(stats.shapes, 0);

    init_counting_target(&target, &stats);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_file("build/test_tmp/depth-1.pbrt", &target, &err));
    EXPECT_TRUE(!err.has_error);
    EXPECT_EQ_I64(stats.shapes, 1);
    for (i32 i = 0; i <= 64; ++i) {
        c_snprintf(path, sizeof(path), "build/test_tmp/depth-%d.pbrt", i);
        (void)sys_unlink(path);
    }
}

static void test_issue556_include_cycles_and_import(void) {
    const char *dir     = "build/test_tmp/c23_pbrt_inc_test";
    const char *sub     = "build/test_tmp/c23_pbrt_inc_test/sub";
    const char *a_path  = "build/test_tmp/c23_pbrt_inc_test/a.pbrt";
    const char *x_path  = "build/test_tmp/c23_pbrt_inc_test/x.pbrt";
    const char *y_path  = "build/test_tmp/c23_pbrt_inc_test/sub/y.pbrt";
    const char *ok_main = "build/test_tmp/c23_pbrt_inc_test/ok_main.pbrt";
    const char *ok_leaf = "build/test_tmp/c23_pbrt_inc_test/sub/leaf.pbrt";

    (void)sys_mkdir(dir);
    (void)sys_mkdir(sub);

    // Case 1: self-include with ./sub/../a.pbrt
    const char *a_txt = "WorldBegin\nInclude \"./sub/../a.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(a_path, a_txt, strlen(a_txt)));

    CountStats stats;
    PbrtParserTarget target;
    init_counting_target(&target, &stats);
    PbrtParseError err = {};
    EXPECT_TRUE(!pbrt_parse_file(a_path, &target, &err));
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "recursive Include") != nullptr);

    // Case 2: mutual cycle x.pbrt -> sub/y.pbrt -> ../x.pbrt
    const char *x_txt = "WorldBegin\nInclude \"sub/y.pbrt\"\n";
    const char *y_txt = "Identity\nInclude \"../x.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(x_path, x_txt, strlen(x_txt)));
    EXPECT_TRUE(sys_write_entire_file(y_path, y_txt, strlen(y_txt)));

    init_counting_target(&target, &stats);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(!pbrt_parse_file(x_path, &target, &err));
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "recursive Include") != nullptr);

    // Case 3: valid sequential re-include + Import inline expansion
    const char *leaf_txt = "Shape \"sphere\" \"float radius\" 1.5\n";
    const char *main_txt = "WorldBegin\nInclude \"sub/leaf.pbrt\"\nInclude \"./sub/leaf.pbrt\"\nImport \"sub/leaf.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(ok_leaf, leaf_txt, strlen(leaf_txt)));
    EXPECT_TRUE(sys_write_entire_file(ok_main, main_txt, strlen(main_txt)));

    init_counting_target(&target, &stats);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_file(ok_main, &target, &err));
    EXPECT_EQ_I64(stats.shapes, 3);
    EXPECT_EQ_I64(stats.world_begins, 1);

    // Case 4: custom on_import hook (used by Phase 4-B for parallel Import)
    ImportCap ic = {};
    PbrtParserTarget itarget = {};
    itarget.user      = &ic;
    itarget.on_import = cap_import_cb;
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_file(ok_main, &itarget, &err));
    EXPECT_EQ_I64(ic.import_calls, 1);
    EXPECT_TRUE(c_streq(ic.last_raw, "sub/leaf.pbrt"));
    EXPECT_TRUE(c_streq(ic.last_resolved, ok_leaf));

    // Cleanup temp files
    (void)sys_unlink(a_path);
    (void)sys_unlink(x_path);
    (void)sys_unlink(y_path);
    (void)sys_unlink(ok_main);
    (void)sys_unlink(ok_leaf);
}

// ============================================================================
// 5. All Parameter Types, Accessors, Spectrum Kinds & All Directives
// ============================================================================

typedef struct {
    bool checked_material;
    bool checked_shape;
    bool checked_med1;
    bool checked_med2;
    u32  active_xforms[3];
    u32  n_active;
} AllParamCheck;

static void check_material_cb(void *u, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    AllParamCheck *c = (AllParamCheck *)u;
    EXPECT_TRUE(c_streq(name, "coatedconductor"));

    // Later declaration shadows earlier!
    EXPECT_NEAR_F32(pbrt_param_get_one_float(pl, "roughness", -PBRT_F(1.0)), PBRT_F(0.25), PBRT_F(1e-6));
    EXPECT_EQ_I64(pbrt_param_get_one_int(pl, "maxdepth", -1), 12);
    EXPECT_TRUE(pbrt_param_get_one_bool(pl, "remaproughness", false) == true);
    EXPECT_TRUE(c_streq(pbrt_param_get_one_string(pl, "label", ""), "car"));

    Vec2f p2 = pbrt_param_get_one_point2(pl, "p2", vec2(0, 0));
    EXPECT_NEAR_F32(p2.x, PBRT_F(1.0), PBRT_F(1e-6)); EXPECT_NEAR_F32(p2.y, PBRT_F(2.0), PBRT_F(1e-6));
    Vec2f v2 = pbrt_param_get_one_vector2(pl, "v2", vec2(0, 0));
    EXPECT_NEAR_F32(v2.x, PBRT_F(3.0), PBRT_F(1e-6)); EXPECT_NEAR_F32(v2.y, PBRT_F(4.0), PBRT_F(1e-6));
    Vec3f p3 = pbrt_param_get_one_point3(pl, "p3", vec3(0, 0, 0));
    EXPECT_NEAR_F32(p3.z, PBRT_F(7.0), PBRT_F(1e-6));
    Vec3f v3 = pbrt_param_get_one_vector3(pl, "v3", vec3(0, 0, 0));
    EXPECT_NEAR_F32(v3.y, PBRT_F(9.0), PBRT_F(1e-6));
    Vec3f n3 = pbrt_param_get_one_normal3(pl, "n3", vec3(0, 0, 0));
    EXPECT_NEAR_F32(n3.x, PBRT_F(0.0), PBRT_F(1e-6)); EXPECT_NEAR_F32(n3.z, PBRT_F(1.0), PBRT_F(1e-6));

    bool found_rgb = false;
    Vec3f rgb = pbrt_param_get_one_rgb(pl, "albedo", vec3(0, 0, 0), &found_rgb);
    EXPECT_TRUE(found_rgb);
    EXPECT_NEAR_F32(rgb.x, PBRT_F(0.8), PBRT_F(1e-6)); EXPECT_NEAR_F32(rgb.y, PBRT_F(0.2), PBRT_F(1e-6));

    // Spectrum discriminator: ALL 6 kinds!
    PbrtSpectrumKind sk = PBRT_SPEC_NONE;
    PbrtParsedParam *sp;
    sp = pbrt_param_find_spectrum(pl, "albedo", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_RGB);

    sp = pbrt_param_find_spectrum(pl, "bb", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_BLACKBODY);
    EXPECT_NEAR_F32(sp->values.floats[0], PBRT_F(6500.0), PBRT_F(1e-4));

    sp = pbrt_param_find_spectrum(pl, "pairs", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_INLINE_PAIRS && sp->count == 4);

    sp = pbrt_param_find_spectrum(pl, "eta", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_NAMED && c_streq(sp->values.strings[0], "metal-Cu-eta"));

    sp = pbrt_param_find_spectrum(pl, "spdfile", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_FILENAME && c_streq(sp->values.strings[0], "spds/gold.spd"));

    sp = pbrt_param_find_spectrum(pl, "texcol", &sk);
    EXPECT_TRUE(sp != nullptr && sk == PBRT_SPEC_TEXTURE && c_streq(sp->values.strings[0], "wood_tex"));
    EXPECT_TRUE(c_streq(pbrt_param_get_texture(pl, "texcol"), "wood_tex"));

    // Unused parameter detection (extra_unused not queried)
    const PbrtParsedParam *unused = nullptr;
    EXPECT_TRUE(pbrt_param_has_unused(pl, &unused));
    EXPECT_TRUE(unused != nullptr && c_streq(unused->name, "extra_unused"));

    c->checked_material = true;
}

static void check_shape_cb(void *u, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)loc;
    AllParamCheck *c = (AllParamCheck *)u;
    EXPECT_TRUE(c_streq(name, "trianglemesh"));
    u32 np = 0, nn = 0, nuv = 0, ni = 0, nb = 0, ns = 0, nv3 = 0;
    const Vec3f *P = pbrt_param_get_point3s(pl, "P", &np);
    const Vec3f *N = pbrt_param_get_normal3s(pl, "N", &nn);
    const Vec2f *uv = pbrt_param_get_point2s(pl, "uv", &nuv);
    const Vec3f *S = pbrt_param_get_vector3s(pl, "S", &nv3);
    const i32   *idx = pbrt_param_get_ints(pl, "indices", &ni);
    const u8    *flags = pbrt_param_get_bools(pl, "flags", &nb);
    const char *const *tags = pbrt_param_get_strings(pl, "tags", &ns);

    EXPECT_TRUE(P != nullptr && np == 3);
    EXPECT_TRUE(N != nullptr && nn == 3);
    EXPECT_TRUE(uv != nullptr && nuv == 3);
    EXPECT_TRUE(S != nullptr && nv3 == 3);
    EXPECT_TRUE(idx != nullptr && ni == 3);
    EXPECT_TRUE(flags != nullptr && nb == 2 && flags[0] == 1 && flags[1] == 0);
    EXPECT_TRUE(tags != nullptr && ns == 2 && c_streq(tags[0], "a") && c_streq(tags[1], "b"));
    EXPECT_NEAR_F32(P[2].y, PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(uv[1].x, PBRT_F(1.0), PBRT_F(1e-6));
    c->checked_shape = true;
}

static void check_medif_cb(void *u, const char *in_m, const char *out_m, PbrtFileLoc loc) {
    (void)loc;
    AllParamCheck *c = (AllParamCheck *)u;
    if (c_streq(in_m, "fog") && c_streq(out_m, "fog"))
        c->checked_med1 = true;
    if (c_streq(in_m, "water") && c_streq(out_m, "air"))
        c->checked_med2 = true;
}

static void check_axf_cb(void *u, PbrtActiveTransform m, PbrtFileLoc loc) {
    (void)loc;
    AllParamCheck *c = (AllParamCheck *)u;
    if (c->n_active < 3)
        c->active_xforms[c->n_active++] = (u32)m;
}

static void test_all_directives_and_accessors(void) {
    const char *scene =
        "Option \"disablepixeljitter\" true\n"
        "ColorSpace \"srgb\"\n"
        "PixelFilter \"gaussian\" \"float xradius\" 1.5\n"
        "Film \"rgb\" \"integer xresolution\" 640 \"integer yresolution\" 480\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 16\n"
        "Integrator \"volpath\" \"integer maxdepth\" 8\n"
        "Accelerator \"bvh\"\n"
        "TransformTimes 0 1\n"
        "ActiveTransform StartTime\n"
        "Identity\n"
        "Translate 1 2 3\n"
        "ActiveTransform EndTime\n"
        "Scale 2 2 2\n"
        "Rotate 45 0 1 0\n"
        "ActiveTransform All\n"
        "LookAt 0 1 5  0 0 0  0 1 0\n"
        "CoordinateSystem \"cam\"\n"
        "CoordSysTransform \"cam\"\n"
        "Transform [ 1 0 0 0  0 1 0 0  0 0 1 0  0 0 0 1 ]\n"
        "ConcatTransform [ 1 0 0 0  0 1 0 0  0 0 1 0  0 0 0 1 ]\n"
        "Camera \"perspective\" \"float fov\" 45\n"
        "WorldBegin\n"
        "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [ 0.1 0.1 0.1 ]\n"
        "AttributeBegin\n"
        "  Attribute \"shape\" \"float alpha\" 0.5\n"
        "  ReverseOrientation\n"
        "  MediumInterface \"fog\"\n"
        "  MediumInterface \"water\" \"air\"\n"
        "  Texture \"wood_tex\" \"spectrum\" \"constant\" \"rgb value\" [ 0.5 0.3 0.1 ]\n"
        "  MakeNamedMaterial \"m1\" \"string type\" \"diffuse\"\n"
        "  NamedMaterial \"m1\"\n"
        "  Material \"coatedconductor\"\n"
        "    \"float roughness\" 0.9\n"
        "    \"float roughness\" 0.25\n"
        "    \"integer maxdepth\" 12\n"
        "    \"bool remaproughness\" true\n"
        "    \"string label\" \"car\"\n"
        "    \"point2 p2\" [ 1 2 ]\n"
        "    \"vector2 v2\" [ 3 4 ]\n"
        "    \"point3 p3\" [ 5 6 7 ]\n"
        "    \"vector3 v3\" [ 8 9 10 ]\n"
        "    \"normal n3\" [ 0 0 1 ]\n"
        "    \"rgb albedo\" [ 0.8 0.2 0.1 ]\n"
        "    \"blackbody bb\" [ 6500 ]\n"
        "    \"spectrum pairs\" [ 400 0.5 700 0.9 ]\n"
        "    \"spectrum eta\" [ \"metal-Cu-eta\" ]\n"
        "    \"spectrum spdfile\" \"spds/gold.spd\"\n"
        "    \"texture texcol\" \"wood_tex\"\n"
        "    \"float extra_unused\" 1.0\n"
        "  LightSource \"distant\" \"point3 from\" [ 0 10 0 ] \"point3 to\" [ 0 0 0 ]\n"
        "  AreaLightSource \"diffuse\" \"rgb L\" [ 10 10 10 ]\n"
        "  ObjectBegin \"tri\"\n"
        "    Shape \"trianglemesh\"\n"
        "      \"point3 P\" [ 0 0 0  1 0 0  0 1 0 ]\n"
        "      \"normal N\" [ 0 0 1  0 0 1  0 0 1 ]\n"
        "      \"point2 uv\" [ 0 0  1 0  0 1 ]\n"
        "      \"vector3 S\" [ 1 0 0  1 0 0  1 0 0 ]\n"
        "      \"integer indices\" [ 0 1 2 ]\n"
        "      \"bool flags\" [ true false ]\n"
        "      \"string tags\" [ \"a\" \"b\" ]\n"
        "  ObjectEnd\n"
        "  ObjectInstance \"tri\"\n"
        "AttributeEnd\n";

    AllParamCheck chk = {};
    PbrtParserTarget t = {};
    t.user                = &chk;
    t.on_material         = check_material_cb;
    t.on_shape            = check_shape_cb;
    t.on_medium_interface = check_medif_cb;
    t.on_active_transform = check_axf_cb;

    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(scene, strlen(scene), "all.pbrt", &t, &err));
    if (err.has_error)
        c_eprintf("    Unexpected error: %s\n", err.message);
    EXPECT_TRUE(chk.checked_material);
    EXPECT_TRUE(chk.checked_shape);
    EXPECT_TRUE(chk.checked_med1);
    EXPECT_TRUE(chk.checked_med2);
    EXPECT_EQ_I64(chk.n_active, 3);
    EXPECT_EQ_I64(chk.active_xforms[0], PBRT_ACTIVE_XFORM_START_TIME);
    EXPECT_EQ_I64(chk.active_xforms[1], PBRT_ACTIVE_XFORM_END_TIME);
    EXPECT_EQ_I64(chk.active_xforms[2], PBRT_ACTIVE_XFORM_ALL);
}

// ============================================================================
// 6. .pbrt.gz Compressed Scene Parsing
// ============================================================================

static void test_gzip_pbrt_parse(void) {
    const char *plain =
        "WorldBegin\n"
        "AttributeBegin\n"
        "  Material \"diffuse\" \"rgb reflectance\" [ 0.4 0.5 0.6 ]\n"
        "  Shape \"sphere\" \"float radius\" 2.5\n"
        "  Shape \"disk\" \"float radius\" 1.0\n"
        "AttributeEnd\n";
    usize gz_len = 0;
    u8 *gz = c_gzip_compress((const u8 *)plain, strlen(plain), &gz_len, 6);
    EXPECT_TRUE(gz != nullptr && gz_len > 18);

    const char *gz_path = "build/test_tmp/c23_test_scene.pbrt.gz";
    EXPECT_TRUE(sys_write_entire_file(gz_path, gz, gz_len));
    sys_free(gz);

    CountStats stats;
    PbrtParserTarget t;
    init_counting_target(&t, &stats);
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_file(gz_path, &t, &err));
    EXPECT_EQ_I64(stats.world_begins, 1);
    EXPECT_EQ_I64(stats.shapes, 2);
    EXPECT_EQ_I64(stats.materials, 1);
    EXPECT_EQ_I64(stats.attr_begins, 1);
    EXPECT_EQ_I64(stats.attr_ends, 1);

    (void)sys_unlink(gz_path);
}

// ============================================================================
// 7. --format, --upgrade, and --toply Roundtrip Tests
// ============================================================================

static void test_format_upgrade_toply(void) {
    // 7A: --format roundtrip
    const char *fmt_in =
        "# header comment\n"
        "LookAt 0 1 5 0 0 0 0 1 0\n"
        "Camera \"perspective\" \"float fov\" [ 45 ]\n"
        "WorldBegin\n"
        "AttributeBegin\n"
        "  Material \"diffuse\" \"rgb reflectance\" [ 0.5 0.5 0.5 ]\n"
        "  Shape \"sphere\" \"float radius\" 1.25\n"
        "AttributeEnd\n";

    PbrtParserTarget ft = {};
    PbrtFormatConfig fcfg = { .capture_to_buf = true };
    PbrtFormatState *fst = pbrt_format_target_init(&ft, &fcfg);
    EXPECT_TRUE(fst != nullptr);
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(fmt_in, strlen(fmt_in), "fmt.pbrt", &ft, &err));

    usize out_len = 0;
    const char *formatted = pbrt_format_target_output(fst, &out_len);
    EXPECT_TRUE(out_len > 0);
    EXPECT_TRUE(c_strstr(formatted, "# header comment") != nullptr);
    EXPECT_TRUE(c_strstr(formatted, "Shape \"sphere\"") != nullptr);

    // Re-parse formatted output to verify valid PBRT-v4 roundtrip
    CountStats stats1, stats2;
    PbrtParserTarget ct1, ct2;
    init_counting_target(&ct1, &stats1);
    init_counting_target(&ct2, &stats2);
    EXPECT_TRUE(pbrt_parse_string(fmt_in, strlen(fmt_in), "in.pbrt", &ct1, &err));
    EXPECT_TRUE(pbrt_parse_string(formatted, out_len, "out.pbrt", &ct2, &err));
    EXPECT_EQ_I64(stats1.directives, stats2.directives);
    EXPECT_EQ_I64(stats1.shapes, stats2.shapes);
    pbrt_format_target_destroy(fst);

    // 7B: --upgrade (v3 -> v4) and strict v4 re-parse
    const char *v3_in =
        "Film \"image\" \"float scale\" [ 2.0 ] \"float maxsampleluminance\" [ 10 ] \"integer xresolution\" [ 320 ]\n"
        "PixelFilter \"gaussian\" \"float xwidth\" [ 2 ] \"float alpha\" [ 2 ]\n"
        "Sampler \"lowdiscrepancy\" \"integer pixelsamples\" [ 64 ]\n"
        "Integrator \"directlighting\" \"float rrthreshold\" [ 1 ]\n"
        "Camera \"perspective\" \"float fov\" [ 40 ]\n"
        "WorldBegin\n"
        "TransformBegin\n"
        "  Texture \"t1\" \"color\" \"imagemap\" \"string filename\" \"a.png\" \"bool trilinear\" \"true\"\n"
        "  Material \"matte\" \"color Kd\" [ 0.5 0.5 0.5 ] \"float sigma\" [ 10 ]\n"
        "  Material \"glass\" \"float index\" [ 1.5 ]\n"
        "  AreaLightSource \"area\" \"blackbody L\" [ 6500 2.0 ] \"integer nsamples\" [ 4 ]\n"
        "  Shape \"trianglemesh\" \"point P\" [ 0 0 0 1 0 0 0 1 0 ] \"float uv\" [ 0 0 1 0 0 1 ] \"integer indices\" [ 0 1 2 ]\n"
        "TransformEnd\n"
        "WorldEnd\n";

    PbrtFormatConfig ucfg = { .upgrade = true, .capture_to_buf = true };
    PbrtFormatState *ust = pbrt_format_target_init(&ft, &ucfg);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_string(v3_in, strlen(v3_in), "v3.pbrt", &ft, &err));
    const char *upgraded = pbrt_format_target_output(ust, &out_len);
    EXPECT_TRUE(c_strstr(upgraded, "Film \"rgb\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "\"float iso\" [ 200 ]") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "Sampler \"paddedsobol\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "Integrator \"path\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "AttributeBegin") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "Material \"diffuse\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "\"rgb reflectance\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "Material \"dielectric\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "\"float eta\" [ 1.5 ]") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "AreaLightSource \"diffuse\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "\"point3 P\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "\"point2 uv\"") != nullptr);
    EXPECT_TRUE(c_strstr(upgraded, "WorldEnd") == nullptr);

    // Must parse cleanly in STRICT v4 mode (upgrade_mode == false)!
    init_counting_target(&ct1, &stats1);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_string(upgraded, out_len, "v4_upgraded.pbrt", &ct1, &err));
    if (err.has_error)
        c_eprintf("    Upgraded v4 re-parse error: %s\n", err.message);
    EXPECT_EQ_I64(stats1.shapes, 1);
    pbrt_format_target_destroy(ust);

    // 7C: --toply roundtrip (write binary PLY + verify c_ply_read + re-parse .pbrt)
    const char *ply_dir = "build/test_tmp/c23_toply_test";
    (void)sys_mkdir(ply_dir);
    const char *mesh_scene =
        "WorldBegin\n"
        "Shape \"trianglemesh\"\n"
        "  \"point3 P\" [ 0 0 0  1 0 0  1 1 0  0 1 0 ]\n"
        "  \"normal N\" [ 0 0 1  0 0 1  0 0 1  0 0 1 ]\n"
        "  \"point2 uv\" [ 0 0  1 0  1 1  0 1 ]\n"
        "  \"integer indices\" [ 0 1 2  0 2 3 ]\n"
        "  \"integer faceIndices\" [ 10 20 ]\n"
        "  \"float alpha\" [ 0.75 ]\n";

    PbrtFormatConfig pcfg = {
        .to_ply          = true,
        .ply_min_indices = 3, // force conversion even for small 2-tri mesh
        .ply_dir         = ply_dir,
        .ply_prefix      = "toply",
        .capture_to_buf  = true,
    };
    PbrtFormatState *pst = pbrt_format_target_init(&ft, &pcfg);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_string(mesh_scene, strlen(mesh_scene), "mesh.pbrt", &ft, &err));
    EXPECT_EQ_I64(pbrt_format_target_ply_count(pst), 1);

    const char *toply_out = pbrt_format_target_output(pst, &out_len);
    EXPECT_TRUE(c_strstr(toply_out, "Shape \"plymesh\" \"string filename\" \"toply_00001.ply\"") != nullptr);
    EXPECT_TRUE(c_strstr(toply_out, "\"float alpha\" [ 0.75 ]") != nullptr);
    EXPECT_TRUE(c_strstr(toply_out, "\"point3 P\"") == nullptr);

    // Verify re-parse of emitted .pbrt
    init_counting_target(&ct1, &stats1);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_parse_string(toply_out, out_len, "toply.pbrt", &ct1, &err));
    EXPECT_EQ_I64(stats1.shapes, 1);

    // Read back binary PLY and check exact geometry + #556 faceIndices!
    const char *ply_path = "build/test_tmp/c23_toply_test/toply_00001.ply";
    CTriQuadMesh m = {};
    EXPECT_TRUE(c_ply_read(ply_path, &m));
    EXPECT_EQ_I64(m.n_verts, 4);
    EXPECT_EQ_I64(m.n_tris, 2);
    EXPECT_EQ_I64(m.n_quads, 0);
    EXPECT_TRUE(m.n != nullptr && m.uv != nullptr && m.tri_face_indices != nullptr);
    EXPECT_EQ_I64(m.tri_face_indices[0], 10);
    EXPECT_EQ_I64(m.tri_face_indices[1], 20);
    EXPECT_NEAR_F32(m.p[2 * 3 + 0], PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(m.uv[3 * 2 + 1], PBRT_F(1.0), PBRT_F(1e-6));
    c_triquad_free(&m);

    (void)sys_unlink(ply_path);
    pbrt_format_target_destroy(pst);
}

// ============================================================================
// 8. Real 19-Scene Production Benchmark Parse Smoke Tests
// ============================================================================

typedef struct {
    const char *name;
    const char *rel_path;
} BenchScene;

static const BenchScene g_bench_scenes[] = {
    { "pavilion-day",         "barcelona-pavilion/pavilion-day.pbrt" },
    { "pavilion-night",       "barcelona-pavilion/pavilion-night.pbrt" },
    { "bistro-vespa",         "bistro/bistro_vespa.pbrt" },
    { "bmw-m6",               "bmw-m6/bmw-m6.pbrt" },
    { "bunny-cloud",          "bunny-cloud/bunny-cloud.pbrt" },
    { "bunny-fur",            "bunny-fur/bunny-fur.pbrt" },
    { "disney-cloud",         "disney-cloud/disney-cloud.pbrt" },
    { "explosion",            "explosion/explosion.pbrt" },
    { "ganesha",              "ganesha/ganesha.pbrt" },
    { "hair-blonde-50",       "hair/hair-blonde-50-bounces.pbrt" },
    { "head",                 "head/head.pbrt" },
    { "kroken-cam1",          "kroken/camera-1.pbrt" },
    { "landscape-view0",      "landscape/view-0.pbrt" },
    { "sanmiguel-courtyard",  "sanmiguel/sanmiguel-courtyard-second.pbrt" },
    { "sportscar-sky",        "sportscar/sportscar-sky.pbrt" },
    { "sssdragon-10",         "sssdragon/dragon_10.pbrt" },
    { "transparent-machines", "transparent-machines/frame675.pbrt" },
    { "villa-daylight",       "villa/villa-daylight.pbrt" },
    { "zero-day-f25",         "zero-day/frame25.pbrt" },
};

static void test_real_19_production_scenes(void) {
    const char *base = test_scenes_dir();
    if (!base) {
        c_printf("    [SKIP] PBRT_SCENES_DIR not set\n");
        return;
    }
    u64 grand_dirs   = 0;
    u64 grand_shapes = 0;
    u64 grand_verts  = 0;
    f64 grand_sec    = 0.0;
    u32 parsed_cnt   = 0;

    c_printf("    %-22s %10s %9s %7s %7s %7s %9s\n",
             "Scene", "Directives", "Shapes", "Mats", "Texs", "Insts", "Time(ms)");

    for (usize i = 0; i < ARRAY_LEN(g_bench_scenes); ++i) {
        char *path = c_path_join(base, g_bench_scenes[i].rel_path);
        if (!sys_file_exists(path)) {
            c_eprintf("    SKIP (not found): %s\n", path);
            sys_free(path);
            continue;
        }

        CountStats stats;
        PbrtParserTarget target;
        init_counting_target(&target, &stats);
        PbrtParseError err = {};

        f64 t0 = sys_time_sec();
        bool ok = pbrt_parse_file(path, &target, &err);
        f64 dt = sys_time_sec() - t0;

        if (!ok || err.has_error) {
            c_eprintf("    FAIL %s (%s:%u:%u): %s\n",
                      g_bench_scenes[i].name,
                      err.loc.filename ? err.loc.filename : "?",
                      err.loc.line, err.loc.column, err.message);
            g_cur_failed = true;
        } else {
            EXPECT_EQ_I64(stats.world_begins, 1);
            EXPECT_EQ_I64(stats.attr_begins, stats.attr_ends);
            EXPECT_EQ_I64(stats.obj_begins, stats.obj_ends);
            EXPECT_EQ_I64(stats.end_of_files, 1);
            c_printf("    %-22s %10llu %9llu %7llu %7llu %7llu %9.2f\n",
                     g_bench_scenes[i].name,
                     (unsigned long long)stats.directives,
                     (unsigned long long)stats.shapes,
                     (unsigned long long)stats.materials,
                     (unsigned long long)stats.textures,
                     (unsigned long long)stats.obj_instances,
                     dt * 1000.0);
            grand_dirs   += stats.directives;
            grand_shapes += stats.shapes;
            grand_verts  += stats.total_vertices;
            grand_sec    += dt;
            ++parsed_cnt;
        }
        sys_free(path);
    }

    if (parsed_cnt == 0) {
        c_printf("    SKIP (pbrt-v4-scenes not present)\n");
        return;
    }
    EXPECT_TRUE(parsed_cnt >= 19);
    c_printf("    TOTAL: %u scenes | %llu directives | %llu shapes | %llu inline P verts | %.3fs\n",
             parsed_cnt,
             (unsigned long long)grand_dirs,
             (unsigned long long)grand_shapes,
             (unsigned long long)grand_verts,
             grand_sec);
}

#ifdef PBRT_FLOAT_AS_DOUBLE
typedef struct {
    f64    captured;
    bool   found;
} Fp64Capture;

static void fp64_shape_cb(void *ctx, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)name; (void)loc;
    Fp64Capture *cap = (Fp64Capture *)ctx;
    u32 n = 0;
    const Float *vals = pbrt_param_get_floats(pl, "radius", &n);
    if (vals && n == 1) {
        cap->captured = vals[0];
        cap->found = true;
    }
}

static void test_fp64_parser_precision(void) {
    const char *src = "Shape \"sphere\" \"float radius\" [ 1.000000123456 ]\n";
    Fp64Capture cap = {};
    PbrtParserTarget t = {};
    t.user = &cap;
    t.on_shape = fp64_shape_cb;
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(src, strlen(src), "fp64.pbrt", &t, &err));
    EXPECT_TRUE(cap.found);
    EXPECT_TRUE(c_fabs(cap.captured - 1.000000123456) < 1e-12);
    EXPECT_TRUE(cap.captured != (f64)1.000000123456f);
}
#endif

static void test_iss33_worldend_and_include_error_loc(void) {
    CountStats stats;
    PbrtParserTarget target;
    PbrtParseError err = {};
    char fmtbuf[1024];

    const char *we_src = "WorldBegin\nWorldEnd\n";
    init_counting_target(&target, &stats);
    EXPECT_TRUE(!pbrt_parse_string(we_src, strlen(we_src), "direct_we.pbrt", &target, &err));
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(c_strstr(err.message, "Unknown directive: WorldEnd") != nullptr);
    EXPECT_TRUE(err.loc.filename != nullptr && c_strstr(err.loc.filename, "direct_we.pbrt") != nullptr);
    EXPECT_EQ_I64(err.loc.line, 2);
    EXPECT_TRUE(c_snprintf(fmtbuf, sizeof(fmtbuf), "%s:%u:%u: %s",
                           err.loc.filename, err.loc.line, err.loc.column, err.message) > 0);
    EXPECT_TRUE(c_strstr(fmtbuf, "direct_we.pbrt:2:1: Unknown directive: WorldEnd") != nullptr);

#ifdef PBRT_FLOAT_AS_DOUBLE
    const char *dir = "build/test_tmp/c23_iss33_test_f64";
    const char *sub_path = "build/test_tmp/c23_iss33_test_f64/sub_worldend.pbrt";
    const char *main_path = "build/test_tmp/c23_iss33_test_f64/main.pbrt";
    const char *utf16_path = "build/test_tmp/c23_iss33_test_f64/utf16.pbrt";
#else
    const char *dir = "build/test_tmp/c23_iss33_test_f32";
    const char *sub_path = "build/test_tmp/c23_iss33_test_f32/sub_worldend.pbrt";
    const char *main_path = "build/test_tmp/c23_iss33_test_f32/main.pbrt";
    const char *utf16_path = "build/test_tmp/c23_iss33_test_f32/utf16.pbrt";
#endif
    (void)sys_mkdir(dir);
    const char *sub_txt = "Identity\nWorldEnd\n";
    const char *main_txt = "WorldBegin\nInclude \"sub_worldend.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(sub_path, sub_txt, strlen(sub_txt)));
    EXPECT_TRUE(sys_write_entire_file(main_path, main_txt, strlen(main_txt)));

    init_counting_target(&target, &stats);
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(!pbrt_parse_file(main_path, &target, &err));
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(c_strstr(err.message, "Unknown directive: WorldEnd") != nullptr);
    EXPECT_TRUE(err.loc.filename != nullptr && c_strstr(err.loc.filename, "sub_worldend.pbrt") != nullptr);
    EXPECT_EQ_I64(err.loc.line, 2);
    EXPECT_TRUE(c_snprintf(fmtbuf, sizeof(fmtbuf), "%s:%u:%u: %s",
                           err.loc.filename, err.loc.line, err.loc.column, err.message) > 0);
    EXPECT_TRUE(c_strstr(fmtbuf, "sub_worldend.pbrt:2:1: Unknown directive: WorldEnd") != nullptr);

    /* Direct UTF-16LE BOM rejection must preserve owned filename after lex is closed/wiped */
    static const char k_utf16_le[4] = { (char)0xFF, (char)0xFE, 'W', 0 };
    EXPECT_TRUE(sys_write_entire_file(utf16_path, k_utf16_le, sizeof(k_utf16_le)));
    PbrtLexer lex;
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(!pbrt_lexer_open_file(&lex, utf16_path, &err));
    memset(&lex, 0xA5, sizeof(lex));
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(err.loc.filename == err.filename);
    EXPECT_TRUE(c_streq(err.loc.filename, utf16_path));

    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(!pbrt_lexer_init_memory(&lex, k_utf16_le, sizeof(k_utf16_le), "mem_utf16.pbrt", &err));
    memset(&lex, 0xA5, sizeof(lex));
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(err.loc.filename == err.filename);
    EXPECT_TRUE(c_streq(err.loc.filename, "mem_utf16.pbrt"));

    /* Self-alias set_loc must preserve filename without UB */
    pbrt_parse_error_set_loc(&err, err.loc);
    EXPECT_TRUE(err.loc.filename == err.filename);
    EXPECT_TRUE(c_streq(err.loc.filename, "mem_utf16.pbrt"));

    /* Overlong filename (>511 bytes) must truncate cleanly with NUL */
    char long_name[601];
    memset(long_name, 'a', 600);
    long_name[600] = '\0';
    PbrtFileLoc long_loc = { long_name, 7, 3 };
    pbrt_parse_error_set_loc(&err, long_loc);
    EXPECT_TRUE(err.loc.filename == err.filename);
    EXPECT_EQ_I64((i64)strlen(err.loc.filename), 511);

    (void)sys_unlink(utf16_path);
    (void)sys_unlink(sub_path);
    (void)sys_unlink(main_path);
    (void)sys_rmdir(dir);
}

static void test_lexer_lookahead_and_empty_input(void) {
    PbrtParseError err = {};
    PbrtLexer lex;
    EXPECT_TRUE(!pbrt_lexer_open_file(&lex, nullptr, &err));
    EXPECT_TRUE(err.has_error && c_streq(err.message, "null filename"));
    EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, "<null>"));
    EXPECT_TRUE(err.loc.line == 1 && err.loc.column == 1);
    memset(&err, 0, sizeof(err));
    const char src[] = "# ignored\n  \"a\\tb\" [ ]";
    EXPECT_TRUE(pbrt_lexer_init_memory(&lex, src, sizeof(src) - 1, "look.pbrt", &err));
    for (int i = 0; i < 2; ++i) {
        PbrtToken t = pbrt_lexer_peek(&lex);
        EXPECT_TRUE(pbrt_tok_eq(t, "a\tb"));
        EXPECT_EQ_I64(t.loc.line, 2);
        EXPECT_EQ_I64(t.loc.column, 3);
    }
    PbrtToken saved = pbrt_lexer_next(&lex);
    EXPECT_EQ_I64(saved.kind, PBRT_TOK_STRING);
    pbrt_lexer_unget(&lex, saved);
    EXPECT_TRUE(pbrt_tok_eq(pbrt_lexer_next(&lex), "a\tb"));
    EXPECT_EQ_I64(pbrt_lexer_next(&lex).kind, PBRT_TOK_LBRACK);
    EXPECT_EQ_I64(pbrt_lexer_next(&lex).kind, PBRT_TOK_RBRACK);
    EXPECT_EQ_I64(pbrt_lexer_peek(&lex).kind, PBRT_TOK_EOF);
    EXPECT_EQ_I64(pbrt_lexer_next(&lex).kind, PBRT_TOK_EOF);
    pbrt_lexer_close(&lex);

    CountStats stats;
    PbrtParserTarget target;
    init_counting_target(&target, &stats);
    EXPECT_TRUE(pbrt_parse_string("", 0, "empty.pbrt", &target, &err));
    EXPECT_EQ_I64(stats.end_of_files, 1);
    EXPECT_EQ_I64(stats.directives, 0);
}

static void test_cli_hex_float_and_range(void) {
    Float value;
    f64 decimal;
    const char *hex = "-0x1.8p+3";
    EXPECT_TRUE(pbrt_parse_cli_float(hex, strlen(hex), &value));
    EXPECT_TRUE(value == -12);
    EXPECT_TRUE(!pbrt_lex_parse_f64(hex, strlen(hex), &decimal));
    const char *bad[] = { "0x", "0x1p", "0x1.2.3", "0x1p9999", "1e9999", "NaN", "123junk" };
    for (usize i = 0; i < ARRAY_LEN(bad); ++i)
        EXPECT_TRUE(!pbrt_parse_cli_float(bad[i], strlen(bad[i]), &value));
}

static void capture_vector2s(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    (void)name;
    (void)loc;
    ++*(int *)user;
    u32 n = 0;
    const Vec2f *v = pbrt_param_get_vector2s(pl, "du", &n);
    EXPECT_EQ_I64(n, 2);
    EXPECT_TRUE(v && n == 2 && v[0].x == -1 && v[0].y == 0.5 && v[1].x == 4 && v[1].y == 2);
    EXPECT_TRUE(!pbrt_param_get_vector2s(pl, "point", &n));
    EXPECT_TRUE(!pbrt_param_get_vector2s(pl, "odd", &n));
}

static void test_vector2_typed_pairs(void) {
    const char src[] = "Shape \"sphere\" \"vector2 du\" [-1 .5 4 2] "
                       "\"point2 point\" [1 2] \"vector2 odd\" [1 2 3]";
    int calls = 0;
    PbrtParserTarget target = { .user = &calls, .on_shape = capture_vector2s };
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(src, sizeof(src) - 1, "pairs.pbrt", &target, &err));
    EXPECT_EQ_I64(calls, 1);
}

static void test_directive_diagnostics(void) {
    static const struct { const char *src, *message; } cases[] = {
        { "Identity\nShape sphere", "expected quoted string" },
        { "Identity\n\"Shape\"", "expected directive" },
        { "Identity\nActiveTransform Middle", "unknown ActiveTransform mode" },
        { "Identity\nConcatTransform 1 0 0 0", "expected '[' for 4x4 matrix" },
        { "Identity\nTransform [1 0 0 0 0 1 0 0 0 0 1 0 3 4 5 1 0]", "expected ']' after 16 matrix values" },
        { "Identity\nTranslate \"1\" 2 3", "expected floating-point value" },
        { "Identity\nTranslate 1 2", "premature end of file" },
        { "Identity\nShape \"sphere\" \"\" 1", "missing type declaration" },
        { "Identity\nShape \"sphere\" \"float \" 1", "missing name" },
        { "Identity\nShape \"sphere\" \"integer n\" \"1\"", "expected 32-bit integer value" },
        { "Identity\nShape \"sphere\" \"spectrum Kd\" true", "expected string or floating-point value for spectrum" },
        { "Identity\nShape \"sphere\" \"bool b\" [true false 0]", "expected boolean value" },
        { "Identity\nShape \"sphere\" \"string tag\" [\"a\" 1]", "expected string value" },
        { "Identity\nShape \"sphere\" \"vector2 uv\" ]", "unexpected ']'" },
        { "Identity\nShape \"sphere\" \"integer n\" [[1]]", "expected integer value" },
        { "Identity\nShape \"sphere\" \"bool a\" []", "empty parameter array" },
        { "Identity\nShape \"sphere\" \"string a\" []", "empty parameter array" },
        { "Identity\nShape \"sphere\" \"integer a\" []", "empty integer parameter array" },
        { "Identity\nShape \"sphere\" \"spectrum a\" []", "empty parameter array" },
        { "Identity\nShape \"sphere\" \"float a\" [1", "premature EOF before closing ']'" },
        { "Identity\nShape \"sphere\" \"integer n\" [1 2", "premature EOF before closing ']'" },
        { "Identity\nShape \"sphere\" \"spectrum Kd\" [400 [1]]", "unexpected '[' inside parameter array" },
        { "Identity\nShape \"sphere\" \"spectrum Kd\" [400 \"blue\"]", "expected floating-point value" },
        { "Identity\nShape \"sphere\" \"spectrum Kd\" [\"blue\" 400]", "expected string value" },
        { "Identity\nShape \"sphere\" \"string s\" [\"a\" [\"b\"]]", "unexpected '[' inside parameter array" },
        { "Identity\nShape \"sphere\" \"float a\" []", "empty floating-point parameter array" },
        { "Identity\nInclude \"pbrt-missing-include-394.pbrt\"", "pbrt-missing-include-394.pbrt: unable to open file" },
        { "Identity\nImport \"pbrt-missing-import-394.pbrt\"", "pbrt-missing-import-394.pbrt: unable to open file" },
        { "Identity\nShape \"sphere", "premature EOF" },
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        PbrtParseError err = {};
        PbrtParserTarget target = {};
        const char *src = cases[i].src;
        EXPECT_TRUE(!pbrt_parse_string(src, strlen(src), "broken.pbrt", &target, &err));
        EXPECT_TRUE(err.has_error && c_streq(err.loc.filename, "broken.pbrt"));
        EXPECT_EQ_I64(err.loc.line, 2);
        if (!c_strstr(err.message, cases[i].message)) {
            c_eprintf("    %s: expected '%s', got '%s'\n", src, cases[i].message, err.message);
            g_cur_failed = true;
        }
    }
}

static void test_format_transforms_objects_and_includes(void) {
    static const char src[] =
        "Option \"integer seed\" 17\n"
        "Option \"string rendercoordsys\" \"world\"\n"
        "ColorSpace \"rec2020\"\n"
        "Accelerator \"kdtree\"\n"
        "TransformTimes 0.25 0.75\n"
        "ActiveTransform StartTime\n"
        "Identity\n"
        "Translate -1 0.5 2\n"
        "ActiveTransform EndTime\n"
        "Scale 2 3 -4\n"
        "Rotate 60 0 1 0\n"
        "ActiveTransform All\n"
        "Transform [ 1 0 0 0 0 1 0 0 0 0 1 0 2 3 4 1 ]\n"
        "ConcatTransform [ 2 0 0 0 0 2 0 0 0 0 2 0 0 0 0 1 ]\n"
        "CoordinateSystem \"named\"\n"
        "CoordSysTransform \"named\"\n"
        "MakeNamedMedium \"mist\"\n"
        "    \"string type\" [ \"homogeneous\" ]\n"
        "\n"
        "WorldBegin\n"
        "\n"
        "MediumInterface \"mist\" \"\"\n"
        "Attribute \"shape\" \"float alpha\" [ 0.75 ]\n"
        "MakeNamedMaterial \"clay\"\n"
        "    \"string type\" [ \"diffuse\" ]\n"
        "ObjectBegin \"unit\"\n"
        "NamedMaterial \"clay\"\n"
        "ReverseOrientation\n"
        "Shape \"sphere\"\n"
        "ObjectEnd\n"
        "ObjectInstance \"unit\"\n"
        "LightSource \"point\"\n"
        "    \"rgb I\" [ 1 2 3 ]\n"
        "Include \"sub/a.pbrt\"\n"
        "Import \"../other.pbrt\"\n";
    PbrtParserTarget target = {};
    PbrtFormatConfig cfg = { .capture_to_buf = true };
    PbrtFormatState *st = pbrt_format_target_init(&target, &cfg);
    EXPECT_TRUE(st != nullptr);
    if (!st) return;
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(src, sizeof(src) - 1, "format.pbrt", &target, &err));
    usize len = 0;
    const char *out = pbrt_format_target_output(st, &len);
    EXPECT_EQ_I64(len, sizeof(src) - 1);
    EXPECT_TRUE(out && c_streq(src, out));
    pbrt_format_target_destroy(st);
}

static void test_upgrade_uber_specular(void) {
    const char src[] =
        "Material \"uber\" \"rgb Kd\" [0.25 0.5 1] \"rgb Ks\" [0 0 0] "
        "\"float roughness\" 0.5 \"rgb opacity\" [1 1 1]\n"
        "Material \"uber\" \"rgb Ks\" [0 0.125 0] \"float roughness\" 0.25\n";
    PbrtParserTarget target = {};
    PbrtFormatConfig cfg = { .capture_to_buf = true, .upgrade = true };
    PbrtFormatState *st = pbrt_format_target_init(&target, &cfg);
    EXPECT_TRUE(st != nullptr);
    if (!st) return;
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(src, sizeof(src) - 1, "upgrade.pbrt", &target, &err));
    usize len = 0;
    const char *out = pbrt_format_target_output(st, &len);
    EXPECT_TRUE(out && c_streq(out, "Material \"diffuse\"\n    \"rgb reflectance\" [ 0.25 0.5 1 ]\n"
                                  "Material \"coateddiffuse\"\n    \"float roughness\" [ 0.25 ]\n"));
    pbrt_format_target_destroy(st);
}

static void large_string_array_cb(void *user, const char *name, const PbrtParamList *pl, PbrtFileLoc loc) {
    u32 *calls = user;
    ++*calls;
    EXPECT_TRUE(c_streq(name, "sphere") && loc.line == *calls);
    u32 count = 0;
    const char *const *tags = pbrt_param_get_strings(pl, "tags", &count);
    if (*calls == 1) {
        EXPECT_TRUE(tags && count == 17);
        if (!tags || count != 17) return;
        char expected[16384];
        for (int i = 0; i < 17; ++i) {
            memset(expected, 'A' + i, sizeof(expected));
            EXPECT_TRUE(strlen(tags[i]) == sizeof(expected) && memcmp(tags[i], expected, sizeof(expected)) == 0);
        }
        EXPECT_TRUE(pbrt_param_get_one_float(pl, "radius", -1) == 2);
    } else {
        EXPECT_TRUE(tags && count == 1 && c_streq(tags[0], "after"));
        EXPECT_TRUE(pbrt_param_get_one_float(pl, "radius", -1) == 3);
    }
    EXPECT_TRUE(!pbrt_param_has_unused(pl, nullptr));
}

static void test_large_string_array_and_following_directive(void) {
    static const char prefix[] = "Shape \"sphere\" \"string tags\" [";
    static const char suffix[] = "] \"float radius\" 2\nShape \"sphere\" \"string tags\" \"after\" \"float radius\" 3\n";
    const usize len = sizeof(prefix) - 1 + 17 * (16384 + 3) + sizeof(suffix) - 1;
    char *src = sys_alloc(len + 1);
    EXPECT_TRUE(src != nullptr);
    if (!src) return;
    memcpy(src, prefix, sizeof(prefix) - 1);
    char *p = src + sizeof(prefix) - 1;
    for (int i = 0; i < 17; ++i) {
        *p++ = ' ';
        *p++ = '"';
        memset(p, 'A' + i, 16384);
        p += 16384;
        *p++ = '"';
    }
    memcpy(p, suffix, sizeof(suffix));
    u32 calls = 0;
    PbrtParserTarget target = { .user = &calls, .on_shape = large_string_array_cb };
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_parse_string(src, len, "tags.pbrt", &target, &err));
    EXPECT_TRUE(!err.has_error && calls == 2);
    sys_free(src);
}

static void test_gzip_scene_members(void) {
    /* Split a token across independent stored and compressed members. */
    u8 buf[512];
    usize n = 0;
    bool ok = append_gzip_member(buf, sizeof(buf), &n, "WorldBeg", 0) &&
              append_gzip_member(buf, sizeof(buf), &n, "", 6) &&
              append_gzip_member(buf, sizeof(buf), &n, "in\nShape \"sphere\"\n", 6);
    usize tail = n;
    ok = ok && append_gzip_member(buf, sizeof(buf), &n, "Shape \"disk\"\n", 6);
    EXPECT_TRUE(ok);
    if (!ok) return;

    char name[80], path[128];
    c_snprintf(name, sizeof(name), "members-%llu.pbrt.gz", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    CountStats stats;
    PbrtParserTarget target;
    init_counting_target(&target, &stats);
    PbrtParseError err = {};
    EXPECT_TRUE(sys_write_entire_file(path, buf, n));
    EXPECT_TRUE(pbrt_parse_file(path, &target, &err));
    EXPECT_TRUE(!err.has_error && stats.world_begins == 1 && stats.shapes == 2 && stats.end_of_files == 1);

    /* The prefix alone is valid. A bad final member must prevent all callbacks. */
    const usize offsets[] = { tail, tail + 3, n - 8, n - 4, n };
    for (usize i = 0; i < sizeof(offsets) / sizeof(offsets[0]); ++i) {
        usize off = offsets[i];
        if (off < n) buf[off] ^= 0x20;
        EXPECT_TRUE(sys_write_entire_file(path, buf, off < n ? n : n - 1));
        if (off < n) buf[off] ^= 0x20;
        init_counting_target(&target, &stats);
        EXPECT_TRUE(!pbrt_parse_file(path, &target, &err));
        EXPECT_TRUE(err.has_error && c_strstr(err.message, "gzip decompression failed"));
        EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, path) && err.loc.line == 1 && err.loc.column == 1);
        EXPECT_TRUE(stats.directives == 0 && stats.end_of_files == 0);
    }
    (void)sys_unlink(path);
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    if (argc > 1 && c_streq(argv[1], "--stdin")) {
        CountStats stats;
        PbrtParserTarget target;
        init_counting_target(&target, &stats);
        PbrtParseError err = {};
        bool ok = pbrt_parse_file("-", &target, &err);
        if (!ok || err.has_error) {
            c_eprintf("stdin parse error: %s\n", err.message);
            return 1;
        }
        c_printf("STDIN OK: directives=%llu shapes=%llu\n",
                 (unsigned long long)stats.directives,
                 (unsigned long long)stats.shapes);
        return 0;
    }
    f64 t0 = sys_time_sec();
    c_printf("=== c23 Zero-CRT PBRT-v4 Lexer & Parser Tests ===\n");
    TEST_RUN(gzip_scene_members);
    TEST_RUN(large_string_array_and_following_directive);
    TEST_RUN(lexer_lookahead_and_empty_input);
    TEST_RUN(cli_hex_float_and_range);
    TEST_RUN(vector2_typed_pairs);
    TEST_RUN(directive_diagnostics);
    TEST_RUN(format_transforms_objects_and_includes);
    TEST_RUN(upgrade_uber_specular);
    TEST_RUN(lexer_basics_and_errors);
    TEST_RUN(issue556_numbers_and_int_min);
    TEST_RUN(issue556_type_mismatches);
    TEST_RUN(issue556_include_cycles_and_import);
    TEST_RUN(include_depth_boundary);
    TEST_RUN(all_directives_and_accessors);
    TEST_RUN(gzip_pbrt_parse);
    TEST_RUN(format_upgrade_toply);
#ifdef PBRT_FLOAT_AS_DOUBLE
    TEST_RUN(fp64_parser_precision);
#endif
    TEST_RUN(iss33_worldend_and_include_error_loc);
    TEST_RUN(real_19_production_scenes);
    f64 dt = sys_time_sec() - t0;
    c_printf("Summary: %d passed, %d failed (%.3fs, Peak RSS %.2f MB)\n",
             g_test_passed, g_test_failed, dt, sys_peak_rss_mb());
    return g_test_failed == 0 ? 0 : 1;
}
