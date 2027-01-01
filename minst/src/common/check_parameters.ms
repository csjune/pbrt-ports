// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.linalg_shims as lin
use scene.lexer
use std.native as mem

fn check_block_copies(arena: usize) -> bool {
    // Strings above 16 KiB use overflow storage. The seventeenth copy
    // grows its pointer table without moving any previous string.
    let source = mem.stack(16385, 8)
    mem.fill(source, 120, 16384)
    mem.store_u8(source + 16384, 0)
    let copies = mem.stack(17 * 8, 8)
    for i in 0..17 {
        mem.store_u8(source, (65 + i) as u8)
        let owned = lexer.pl_arena_dup(arena, source)
        if owned == 0 || owned == source {
            return false
        }
        mem.store_usize(copies + i as usize * 8, owned)
    }
    let table = mem.load_usize(arena + layout.PBRT_PL_ARENA_OVF)
    if table == 0 || mem.load_i32(arena + layout.PBRT_PL_ARENA_N_OVF) != 17 {
        return false
    }
    for i in 0..17 {
        let owned = mem.load_usize(copies + i as usize * 8)
        mem.store_u8(source, (65 + i) as u8)
        if mem.load_usize(table + i as usize * 8) != owned || ffi.lml_str_eq(owned, source) == 0 {
            return false
        }
    }
    return true
}

fn arena_growth() -> bool {
    let arena = mem.stack(layout.PBRT_PL_ARENA_SIZE, 8)
    lexer.pl_arena_init(arena)
    let first = lexer.pl_arena_dup(arena, mem.literal("wavelength"))
    let valid = first != 0 && check_block_copies(arena)
    lexer.pl_arena_reset(arena)
    let empty = mem.load_i64(arena + layout.PBRT_PL_ARENA_USED) == 0 && mem.load_i32(arena + layout.PBRT_PL_ARENA_N_OVF) == 0
    let reused = lexer.pl_arena_dup(arena, mem.literal("rgb"))
    let ready = reused != 0 && reused == first && ffi.lml_str_eq(reused, mem.literal("rgb")) != 0
    lexer.pl_arena_free(arena)
    return valid && empty && ready && mem.load_usize(arena + layout.PBRT_PL_ARENA_BUF) == 0 &&
    mem.load_usize(arena + layout.PBRT_PL_ARENA_OVF) == 0
}

fn close_rgb(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    return lin.vec3_len_sq(lin.vec3_sub(a, b)) < 1e-10
}

fn emission_parameters() -> bool {
    let lex = mem.stack(layout.PBRT_LEX_SIZE, 8)
    let params = mem.stack(layout.PBRT_PARAM_LIST_SIZE, 8)
    let arena = mem.stack(layout.PBRT_PL_ARENA_SIZE, 8)
    let input = mem.literal("\"blackbody lamp\" 6500 \"blackbody twice\" [6500 2] \"spectrum band\" [450 1 460 1] \"spectrum day\" \"stdillum-D65\" \"rgb paint\" [0.25 0.5 1]")
    lexer.pl_arena_init(arena)
    lexer.lex_init(lex, input, ffi.lml_str_len(input) as i64)
    lexer.pl_parse_arena(lex, params, arena)
    let fallback = rec.Vec3f { x: -1.0, y: -2.0, z: -3.0 }
    let lamp = lexer.pl_get_vec3_unnorm(params, mem.literal("lamp"), fallback)
    let twice = lexer.pl_get_vec3_unnorm(params, mem.literal("twice"), fallback)
    let band = lexer.pl_get_vec3_unnorm(params, mem.literal("band"), fallback)
    let day = lexer.pl_get_vec3_unnorm(params, mem.literal("day"), fallback)
    let paint = lexer.pl_get_vec3_unnorm(params, mem.literal("paint"), fallback)
    let missing = lexer.pl_get_vec3_unnorm(params, mem.literal("missing"), fallback)
    lexer.lex_free(lex)
    lexer.pl_arena_free(arena)
    // The parameter getter clips the negative green of the 450-460 nm
    // band. D65 retains its original intensity without normalizing Y.
    return close_rgb(lamp, rec.Vec3f { x: 0.924171, y: 0.871355, z: 0.917092 }) &&
    close_rgb(twice, lin.vec3_scale(lamp, 2.0)) &&
    close_rgb(band, rec.Vec3f { x: 0.00892233, y: 0.0, z: 0.18955358 }) && band.y == 0.0 &&
    day.x > 90.0 && day.x < 110.0 && day.y > 90.0 && day.y < 110.0 && day.z > 90.0 && day.z < 110.0 &&
    close_rgb(paint, rec.Vec3f { x: 0.25, y: 0.5, z: 1.0 }) && close_rgb(missing, fallback)
}

pub fn run() {
    ffi.lml_test_record(mem.literal("parser/arena_growth"), arena_growth() as i32)
    ffi.lml_test_record(mem.literal("parser/emission_parameters"), emission_parameters() as i32)
}
