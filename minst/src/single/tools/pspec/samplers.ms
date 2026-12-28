use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use runtime.args_log
use std.native as mem
use tables.pspec_tables
use tables.samples
use tools.streams

fn hash_2i32(a: i32, b: i32) -> i64 {
    let buf: usize = mem.stack(8, 4)
    mem.store_i32(buf, a)
    mem.store_i32(buf + 4, b)
    let h: i64 = ffi.lml_murmur_hash64a(buf, 8, 0)
    return h
}

fn hash_3i32(a: i32, b: i32, c: i32) -> i64 {
    let buf: usize = mem.stack(12, 4)
    mem.store_i32(buf, a)
    mem.store_i32(buf + 4, b)
    mem.store_i32(buf + 8, c)
    let h: i64 = ffi.lml_murmur_hash64a(buf, 12, 0)
    return h
}

fn hash_4i32(a: i32, b: i32, c: i32, d: i32) -> i64 {
    let buf: usize = mem.stack(16, 4)
    mem.store_i32(buf, a)
    mem.store_i32(buf + 4, b)
    mem.store_i32(buf + 8, c)
    mem.store_i32(buf + 12, d)
    let h: i64 = ffi.lml_murmur_hash64a(buf, 16, 0)
    return h
}

fn sobol_sample_2d(index: i64, dim: i32, mode: i32, hash: i32) -> f32 {
    let v: f32 = ffi.lml_sobol_sample(0, index, dim, hash, mode)
    return v
}

fn bluenoise_val(tex_idx: i32, px: i32, py: i32) -> f32 {
    let v16: i16 = ffi.lml_bluenoise_texel_u16(samples.bluenoise_textures(), tex_idx, py, px)
    return v16 as u16 as i32 as u32 as f32 / 65535.0 as f32
}

fn cr_init(cr: usize, fd: i64) {
    let buf: usize = ffi.lml_alloc_zero(65536)
    if buf == 0 {
        args_log.error_exit(mem.literal("out of memory"))
        return
    }
    mem.store_i64(cr + layout.CHAR_READER_DESCRIPTOR, fd)
    mem.store_usize(cr + layout.CHAR_READER_BUFFER, buf)
    mem.store_i32(cr + layout.CHAR_READER_POSITION, 0)
    mem.store_i32(cr + layout.CHAR_READER_LENGTH, 0)
    mem.store_i32(cr + layout.CHAR_READER_PUSHBACK, -1)
}

fn cr_free(cr: usize) {
    let f1: usize = cr + layout.CHAR_READER_BUFFER
    let b: usize = mem.load_usize(f1)
    ffi.lml_free(b)
    mem.store_usize(f1, 0)
}

fn cr_get(cr: usize) -> i32 {
    let f4: usize = cr + layout.CHAR_READER_PUSHBACK
    let pb: i32 = mem.load_i32(f4)
    if pb >= 0 {
        mem.store_i32(f4, -1)
        return pb
    }
    let f2: usize = cr + layout.CHAR_READER_POSITION
    let f3: usize = cr + layout.CHAR_READER_LENGTH
    let pos: i32 = mem.load_i32(f2)
    let len_value: i32 = mem.load_i32(f3)
    var p_cur: i32 = 0
    if pos < len_value {
        p_cur = pos
    } else {
        let fd: i64 = mem.load_i64(cr + layout.CHAR_READER_DESCRIPTOR)
        let buf: usize = mem.load_usize(cr + layout.CHAR_READER_BUFFER)
        let got: i64 = ffi.lml_fs_read(fd, buf, 65536)
        if got <= 0 {
            return -1
        }
        mem.store_i32(f2, 0)
        mem.store_i32(f3, got as i32)
        p_cur = 0
    }
    let bufb: usize = mem.load_usize(cr + layout.CHAR_READER_BUFFER)
    let c8: u8 = mem.load_u8(bufb + p_cur as i64 as usize)
    mem.store_i32(f2, p_cur + 1)
    return c8 as i32
}

fn cr_unget(cr: usize, c: i32) {
    mem.store_i32(cr + layout.CHAR_READER_PUSHBACK, c)
}

// Scan one C scanf("f")-compatible float token from CharReader -> 1=ok, 0=fail/eof
fn cr_scan_f32(cr: usize, out_f: usize) -> i32 {
    let tok: usize = mem.stack(256, 1)
    let dv: usize = mem.stack(8, 8)
    mem.fill(tok, 0, 256 as usize)
    var c: i32 = 0
    var exit_skip_ws: i32 = 0
    loop {
        c = cr_get(cr)
        if c < 0 {
            exit_skip_ws = 0
            break
        }
        let w0: bool = c == 32
        let w1: bool = c >= 9
        if w0 || (w1 && (c <= 13)) {
            continue
        }
        exit_skip_ws = 1
        break
    }
    if exit_skip_ws == 0 {
        return 0
    }
    let is_pl: bool = c == 43
    let is_mn: bool = c == 45
    var c0: i32 = 0
    var n0: i32 = 0
    var neg: bool = false
    if is_pl || is_mn {
        mem.store_u8(tok, c as u8)
        let c_after_s: i32 = cr_get(cr)
        if c_after_s < 0 {
            return 0
        }
        c0 = c_after_s
        n0 = 1
        neg = is_mn
    } else {
        c0 = c
        n0 = 0
        neg = false
    }
    let is_i0: bool = c0 == 105
    if is_i0 || (c0 == 73) {
        let ci1: i32 = cr_get(cr)
        let in1a: bool = ci1 == 110
        if !(in1a || (ci1 == 78)) {
            if !(ci1 >= 0) {
                return 0
            }
            cr_unget(cr, ci1)
            return 0
        }
        let ci2: i32 = cr_get(cr)
        let in2a: bool = ci2 == 102
        if !(in2a || (ci2 == 70)) {
            if !(ci2 >= 0) {
                return 0
            }
            cr_unget(cr, ci2)
            return 0
        }
        let ci3: i32 = cr_get(cr)
        let in3a: bool = ci3 == 105
        if in3a || (ci3 == 73) {
            let ci4: i32 = cr_get(cr)
            let in4a: bool = ci4 == 110
            if !(in4a || (ci4 == 78)) {
                if !(ci4 >= 0) {
                    return 0
                }
                cr_unget(cr, ci4)
                return 0
            }
            let ci5: i32 = cr_get(cr)
            let in5a: bool = ci5 == 105
            if !(in5a || (ci5 == 73)) {
                if !(ci5 >= 0) {
                    return 0
                }
                cr_unget(cr, ci5)
                return 0
            }
            let ci6: i32 = cr_get(cr)
            let in6a: bool = ci6 == 116
            if !(in6a || (ci6 == 84)) {
                if !(ci6 >= 0) {
                    return 0
                }
                cr_unget(cr, ci6)
                return 0
            }
            let ci7: i32 = cr_get(cr)
            let in7a: bool = ci7 == 121
            if !(in7a || (ci7 == 89)) {
                if !(ci7 >= 0) {
                    return 0
                }
                cr_unget(cr, ci7)
                return 0
            }
        } else {
            if ci3 >= 0 {
                cr_unget(cr, ci3)
            }
        }
        mem.store_f32(out_f, mem.f32_from_bits((if neg { -8388608 } else { 2139095040 }) as u32))
        return 1
    }
    let is_n0: bool = c0 == 110
    if is_n0 || (c0 == 78) {
        let cn1: i32 = cr_get(cr)
        let na1a: bool = cn1 == 97
        if !(na1a || (cn1 == 65)) {
            if !(cn1 >= 0) {
                return 0
            }
            cr_unget(cr, cn1)
            return 0
        }
        let cn2: i32 = cr_get(cr)
        let na2a: bool = cn2 == 110
        if !(na2a || (cn2 == 78)) {
            if !(cn2 >= 0) {
                return 0
            }
            cr_unget(cr, cn2)
            return 0
        }
        let cn3: i32 = cr_get(cr)
        if cn3 == 40 {
            loop {
                let cnp: i32 = cr_get(cr)
                let np_eof: bool = cnp < 0
                if np_eof || (cnp == 41) {
                    break
                }
            }
        } else {
            if cn3 >= 0 {
                cr_unget(cr, cn3)
            }
        }
        mem.store_f32(out_f, mem.f32_from_bits((if neg { -4194304 } else { 2143289344 }) as u32))
        return 1
    }
    var ch_i: i32 = c0
    var n_i: i32 = n0
    var hdig_i: i32 = 0
    var snz_i: i32 = 0
    var hz_i: i32 = 0
    loop {
        let id0: bool = ch_i >= 48
        if !(id0 && (ch_i <= 57)) {
            break
        }
        let is_zero_d: bool = ch_i == 48
        let snz_in: i32 = snz_i | !is_zero_d as i32
        let no_nz_yet: bool = snz_i == 0
        let already_z: bool = hz_i != 0
        let skip_lz: bool = (is_zero_d && no_nz_yet) && already_z
        let hz_in: i32 = hz_i | is_zero_d as i32
        let fit_i: bool = n_i < 220
        var n_in: i32 = 0
        if fit_i && !skip_lz {
            mem.store_u8(tok + n_i as i64 as usize, ch_i as u8)
            let ni_inc: i32 = n_i + 1
            n_in = ni_inc
        } else {
            n_in = n_i
        }
        let ch_in: i32 = cr_get(cr)
        ch_i = ch_in
        n_i = n_in
        hdig_i = 1
        snz_i = snz_in
        hz_i = hz_in
    }
    var ch_e0: i32 = 0
    var n_e0: i32 = 0
    var hdig: i32 = 0
    if ch_i == 46 {
        var n_after_dot: i32 = 0
        if n_i < 220 {
            mem.store_u8(tok + n_i as i64 as usize, 46)
            let ni_p1: i32 = n_i + 1
            n_after_dot = ni_p1
        } else {
            n_after_dot = n_i
        }
        let ch_f0: i32 = cr_get(cr)
        var ch_f: i32 = ch_f0
        var n_f: i32 = n_after_dot
        var hdig_f: i32 = hdig_i
        loop {
            let fd0: bool = ch_f >= 48
            if !(fd0 && (ch_f <= 57)) {
                ch_e0 = ch_f
                n_e0 = n_f
                hdig = hdig_f
                break
            }
            var n_fn: i32 = 0
            if n_f < 220 {
                mem.store_u8(tok + n_f as i64 as usize, ch_f as u8)
                let nf_inc: i32 = n_f + 1
                n_fn = nf_inc
            } else {
                n_fn = n_f
            }
            let ch_fn: i32 = cr_get(cr)
            ch_f = ch_fn
            n_f = n_fn
            hdig_f = 1
        }
    } else {
        ch_e0 = ch_i
        n_e0 = n_i
        hdig = hdig_i
    }
    if hdig == 0 {
        if !(ch_e0 >= 0) {
            return 0
        }
        cr_unget(cr, ch_e0)
        return 0
    }
    let is_el: bool = ch_e0 == 101
    var ch_fin: i32 = 0
    var n_fin: i32 = 0
    if is_el || (ch_e0 == 69) {
        mem.store_u8(tok + n_e0 as i64 as usize, 101)
        let n_e1: i32 = n_e0 + 1
        let ce1: i32 = cr_get(cr)
        let es_pl: bool = ce1 == 43
        var ch_ed: i32 = 0
        var n_ed: i32 = 0
        var hed: i32 = 0
        if es_pl || (ce1 == 45) {
            mem.store_u8(tok + n_e1 as i64 as usize, ce1 as u8)
            let n_e2: i32 = n_e1 + 1
            let ce2: i32 = cr_get(cr)
            ch_ed = ce2
            n_ed = n_e2
            hed = 0
        } else {
            ch_ed = ce1
            n_ed = n_e1
            hed = 0
        }
        loop {
            let ed0: bool = ch_ed >= 48
            if !(ed0 && (ch_ed <= 57)) {
                break
            }
            var n_edn: i32 = 0
            if n_ed < 254 {
                mem.store_u8(tok + n_ed as i64 as usize, ch_ed as u8)
                let ned_inc: i32 = n_ed + 1
                n_edn = ned_inc
            } else {
                n_edn = n_ed
            }
            let ch_edn: i32 = cr_get(cr)
            ch_ed = ch_edn
            n_ed = n_edn
            hed = 1
        }
        if hed == 0 {
            if !(ch_ed >= 0) {
                return 0
            }
            cr_unget(cr, ch_ed)
            return 0
        }
        ch_fin = ch_ed
        n_fin = n_ed
    } else {
        ch_fin = ch_e0
        n_fin = n_e0
    }
    if ch_fin >= 0 {
        cr_unget(cr, ch_fin)
    }
    mem.store_u8(tok + n_fin as i64 as usize, 0)
    let ok_value: i32 = ffi.lml_parse_f64(tok, 0, dv)
    if ok_value == 0 {
        return 0
    }
    let d: f64 = mem.load_f64(dv)
    mem.store_f32(out_f, d as f32)
    return 1
}

// Directory listing callback for cwd.pts via lml_fs_list_dir
fn cwd_list_cb(dname: usize, is_dir: i32, vctx: usize) -> i32 {
    if is_dir != 0 {
        return 0
    }
    let sw: i32 = ffi.lml_str_starts_with(dname, mem.literal("pts-"))
    if sw == 0 {
        return 0
    }
    var visit_dup_name: bool = false
    let arr_p: usize = vctx + layout.CWD_LIST_CTX_ENTRIES
    let cnt_p: usize = vctx + layout.CWD_LIST_CTX_COUNT
    let cap_p: usize = vctx + layout.CWD_LIST_CTX_CAPACITY
    let arr_c: usize = mem.load_usize(arr_p)
    let cnt_c: i32 = mem.load_i32(cnt_p)
    let cap_c: i32 = mem.load_i32(cap_p)
    var arr_u: usize = 0
    if cnt_c >= cap_c {
        if !(cap_c >= 1073741824) {
            let c2: i32 = cap_c << 1
            let ncap_f: i32 = if c2 < 16 { 16 } else { c2 }
            let arr_g: usize = ffi.lml_realloc(arr_c, ncap_f as i64 << 3)
            if arr_g != 0 {
                mem.store_usize(arr_p, arr_g)
                mem.store_i32(cap_p, ncap_f)
                arr_u = arr_g
                visit_dup_name = true
            }
        }
    } else {
        arr_u = arr_c
        visit_dup_name = true
    }
    if visit_dup_name {
        let copy: usize = ffi.lml_strdup(dname)
        if copy != 0 {
            mem.store_usize(arr_u + cnt_c as i64 as usize * 8, copy)
            mem.store_i32(cnt_p, cnt_c + 1)
            return 0
        }
    }
    mem.store_i32(vctx + layout.CWD_LIST_CTX_OUT_OF_MEMORY, 1)
    return 1
}

fn init_cwd_files() {
    let ctx: usize = mem.stack(layout.CWD_LIST_CTX_SIZE, 8)
    let already: i32 = mem.load_i32(pspec_tables.cwd_init())
    if already != 0 {
        return
    }
    mem.store_i32(pspec_tables.cwd_init(), 1)
    codec.write_cwd_list_ctx(ctx, rec.zero_cwd_list_ctx())
    let rc: i32 = ffi.lml_fs_list_dir(mem.literal("."), mem.function(cwd_list_cb), ctx)
    let arr: usize = mem.load_usize(ctx + layout.CWD_LIST_CTX_ENTRIES)
    let cnt: i32 = mem.load_i32(ctx + layout.CWD_LIST_CTX_COUNT)
    let oom: i32 = mem.load_i32(ctx + layout.CWD_LIST_CTX_OUT_OF_MEMORY)
    if oom != 0 {
        ffi.lml_free(arr)
        args_log.error_exit(mem.literal("out of memory"))
        return
    }
    if rc < 0 {
        ffi.lml_free(arr)
        args_log.error_exit(mem.literal("unable to open directory"))
        return
    }
    mem.store_usize(pspec_tables.cwd_files(), arr)
    mem.store_i32(pspec_tables.cwd_count(), cnt)
    mem.store_i32(pspec_tables.cwd_offset(), 0)
}

pub fn pspec_generate_samples(sid: i32, npoints: i32, iter: i32, seed: i32, out_pts: usize, out_cnt: usize) -> i32 {
    var visit_psobol_go: bool = false
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let perm2: usize = mem.stack(128, 2)
    let perm3: usize = mem.stack(128, 2)
    let bin8: usize = mem.stack(8, 4)
    let f0_p: usize = mem.stack(4, 4)
    let f1_p: usize = mem.stack(4, 4)
    let file_cr: usize = mem.stack(layout.CHAR_READER_SIZE, 8)
    var rmode: i32 = 0
    match sid {
        0 => {
            let sq_d0: f64 = ffi.sqrt_f64(npoints as f64)
            let sq0: i32 = sq_d0 as i32
            let sq0_f: f32 = sq0 as f32
            var gi: i32 = 0
            var gcnt: i32 = 0
            while gi < sq0 {
                var gj: i32 = 0
                var gc: i32 = gcnt
                var gcnt_j: i32 = 0
                loop {
                    let gx: f32 = gi as f32 / sq0_f
                    let gy: f32 = gj as f32 / sq0_f
                    let gb: i64 = gc as i64 << 1
                    let gb1: i64 = gb + 1
                    mem.store_f32(out_pts + gb as usize * 4, gx)
                    mem.store_f32(out_pts + gb1 as usize * 4, gy)
                    let gc1: i32 = gc + 1
                    let gj1: i32 = gj + 1
                    if !(gj1 < sq0) {
                        gcnt_j = gc1
                        break
                    }
                    gj = gj1
                    gc = gc1
                }
                let gi1: i32 = gi + 1
                gi = gi1
                gcnt = gcnt_j
            }
            mem.store_i32(out_cnt, gcnt)
            return 1
        }
        1 => {
            ffi.lml_rng_set_sequence(rng, seed as i64, iter as i64)
            let np_fl: f32 = npoints as f32
            var li: i32 = 0
            var si: i32 = 0
            loop {
                if !(li < npoints) {
                    si = 0
                    break
                }
                let lif: f32 = li as f32
                let ux: f32 = ffi.lml_rng_uniform_f32(rng)
                let uy: f32 = ffi.lml_rng_uniform_f32(rng)
                let sx: f32 = lif + ux
                let sy: f32 = lif + uy
                let px: f32 = sx / np_fl
                let py: f32 = sy / np_fl
                let lb: i64 = li as i64 << 1
                let lb1: i64 = lb + 1
                mem.store_f32(out_pts + lb as usize * 4, px)
                mem.store_f32(out_pts + lb1 as usize * 4, py)
                let li1: i32 = li + 1
                li = li1
            }
            while si < npoints {
                let off_l: i32 = ffi.lml_rng_uniform_u32_below(rng, npoints - si)
                let oth: i32 = si + off_l
                let sb: i64 = si as i64 << 1
                let ob: i64 = oth as i64 << 1
                let pxa: usize = out_pts + sb as usize * 4
                let pxb: usize = out_pts + ob as usize * 4
                let va: f32 = mem.load_f32(pxa)
                let vb: f32 = mem.load_f32(pxb)
                mem.store_f32(pxa, vb)
                mem.store_f32(pxb, va)
                let si1: i32 = si + 1
                si = si1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        2 => {
            var hi: i32 = 0
            while hi < npoints {
                let hi64: i64 = hi as i64
                let hx: f32 = ffi.lml_radical_inverse_with_base_f32(2, 9223372036854775805, 0.5 as f32, hi64)
                let hy: f32 = ffi.lml_radical_inverse_with_base_f32(3, 6148914691236517202, 0.33333334 as f32, hi64)
                let hb: i64 = hi64 << 1
                let hb1: i64 = hb + 1
                mem.store_f32(out_pts + hb as usize * 4, hx)
                mem.store_f32(out_pts + hb1 as usize * 4, hy)
                let hi1: i32 = hi + 1
                hi = hi1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        3 => {
            ffi.lml_rng_set_sequence(rng, seed as i64, iter as i64)
            let pseed2: i32 = ffi.lml_rng_uniform_u32(rng)
            let pseed3: i32 = ffi.lml_rng_uniform_u32(rng)
            var d2: i32 = 0
            var d3: i32 = 0
            loop {
                if !(d2 < 25) {
                    d3 = 0
                    break
                }
                let ds2: i64 = hash_3i32(2, d2, pseed2)
                let ds2_32: i32 = ds2 as i32
                let p2_0: i32 = ffi.lml_permutation_element(0, 2, ds2_32)
                let p2_1: i32 = ffi.lml_permutation_element(1, 2, ds2_32)
                let d2b: i64 = d2 as i64 << 1
                let d2b1: i64 = d2b + 1
                mem.store_i16(perm2 + d2b as usize * 2, p2_0 as i16)
                mem.store_i16(perm2 + d2b1 as usize * 2, p2_1 as i16)
                let d2_1: i32 = d2 + 1
                d2 = d2_1
            }
            var hpi: i32 = 0
            loop {
                if !(d3 < 17) {
                    hpi = 0
                    break
                }
                let ds3: i64 = hash_3i32(3, d3, pseed3)
                let ds3_32: i32 = ds3 as i32
                let p3_0: i32 = ffi.lml_permutation_element(0, 3, ds3_32)
                let p3_1: i32 = ffi.lml_permutation_element(1, 3, ds3_32)
                let p3_2: i32 = ffi.lml_permutation_element(2, 3, ds3_32)
                let d3b: i64 = d3 as i64 * 3
                let d3b1: i64 = d3b + 1
                let d3b2: i64 = d3b + 2
                mem.store_i16(perm3 + d3b as usize * 2, p3_0 as i16)
                mem.store_i16(perm3 + d3b1 as usize * 2, p3_1 as i16)
                mem.store_i16(perm3 + d3b2 as usize * 2, p3_2 as i16)
                let d3_1: i32 = d3 + 1
                d3 = d3_1
            }
            while hpi < npoints {
                let hpi64: i64 = hpi as i64
                var a2: i64 = hpi64
                var r2: i64 = 0
                var im2: f32 = 1.0 as f32
                var di2: i32 = 0
                loop {
                    let c2_1: bool = (1.0 as f32 - im2) < 1.0 as f32
                    if !(c2_1 && (di2 < 25)) {
                        break
                    }
                    let a2n: i64 = (a2 as u64 >> 1 as u64) as i64
                    let dg2: i64 = a2 & 1
                    let pv2: i16 = mem.load_i16(perm2 + ((di2 as i64 << 1) + dg2) as usize * 2)
                    let r2n: i64 = (r2 << 1) + pv2 as u16 as i64
                    let im2n: f32 = im2 * 0.5 as f32
                    let di2n: i32 = di2 + 1
                    a2 = a2n
                    r2 = r2n
                    im2 = im2n
                    di2 = di2n
                }
                let vx2_0: f32 = im2 * r2 as u64 as f32
                let hpx: f32 = if vx2_0 > 0.99999994 as f32 { 0.99999994 as f32 } else { vx2_0 }
                var a3: i64 = hpi64
                var r3: i64 = 0
                var im3: f32 = 1.0 as f32
                var di3: i32 = 0
                loop {
                    let c3_1: bool = (1.0 as f32 - (2.0 as f32 * im3)) < 1.0 as f32
                    if !(c3_1 && (di3 < 17)) {
                        break
                    }
                    let a3n: i64 = (a3 as u64 / 3 as u64) as i64
                    let dg3: i64 = a3 - (a3n * 3)
                    let pv3: i16 = mem.load_i16(perm3 + ((di3 as i64 * 3) + dg3) as usize * 2)
                    let r3n: i64 = (r3 * 3) + pv3 as u16 as i64
                    let im3n: f32 = im3 * 0.33333334 as f32
                    let di3n: i32 = di3 + 1
                    a3 = a3n
                    r3 = r3n
                    im3 = im3n
                    di3 = di3n
                }
                let vy3_0: f32 = im3 * r3 as u64 as f32
                let hpy: f32 = if vy3_0 > 0.99999994 as f32 { 0.99999994 as f32 } else { vy3_0 }
                let hpb: i64 = hpi64 << 1
                let hpb1: i64 = hpb + 1
                mem.store_f32(out_pts + hpb as usize * 4, hpx)
                mem.store_f32(out_pts + hpb1 as usize * 4, hpy)
                let hpi1: i32 = hpi + 1
                hpi = hpi1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        4 => {
            ffi.lml_rng_set_sequence(rng, seed as i64, iter as i64)
            let hr0: i32 = ffi.lml_rng_uniform_u32(rng)
            let hr1: i32 = ffi.lml_rng_uniform_u32(rng)
            var hoi: i32 = 0
            while hoi < npoints {
                let hoi64: i64 = hoi as i64
                let hox: f32 = sobol_sample_2d(hoi64, 0, 3, hr0)
                let hoy: f32 = ffi.lml_owen_scrambled_radical_inverse_base3_f32(hoi64, hr1)
                let hob: i64 = hoi64 << 1
                let hob1: i64 = hob + 1
                mem.store_f32(out_pts + hob as usize * 4, hox)
                mem.store_f32(out_pts + hob1 as usize * 4, hoy)
                let hoi1: i32 = hoi + 1
                hoi = hoi1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        5 => {
            let ind_h: i64 = hash_3i32(0, 0, seed)
            let ind_m: i64 = ffi.lml_mix_bits(ind_h)
            var ii: i32 = 0
            while ii < npoints {
                ffi.lml_rng_set_sequence(rng, ind_h, ind_m)
                let ii64: i64 = ii as i64
                ffi.lml_rng_advance(rng, ii64 << 16)
                let ix: f32 = ffi.lml_rng_uniform_f32(rng)
                let iy: f32 = ffi.lml_rng_uniform_f32(rng)
                let ib: i64 = ii64 << 1
                let ib1: i64 = ib + 1
                mem.store_f32(out_pts + ib as usize * 4, ix)
                mem.store_f32(out_pts + ib1 as usize * 4, iy)
                let ii1: i32 = ii + 1
                ii = ii1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        6 => {
            let sq_ds: f64 = ffi.sqrt_f64(npoints as f64)
            let sqs: i32 = sq_ds as i32
            let spp_s: i32 = sqs * sqs
            let sqs_f: f32 = sqs as f32
            let st_h3: i64 = hash_3i32(0, 0, seed)
            let st_m3: i64 = ffi.lml_mix_bits(st_h3)
            let st_h4: i64 = hash_4i32(0, 0, 0, seed)
            let st_h4_32: i32 = st_h4 as i32
            var sti: i32 = 0
            while sti < spp_s {
                ffi.lml_rng_set_sequence(rng, st_h3, st_m3)
                let sti64: i64 = sti as i64
                ffi.lml_rng_advance(rng, sti64 << 16)
                let strat: i32 = ffi.lml_permutation_element(sti, spp_s, st_h4_32)
                let sx_i: i32 = strat % sqs
                let sy_i: i32 = strat / sqs
                let dx: f32 = ffi.lml_rng_uniform_f32(rng)
                let dy: f32 = ffi.lml_rng_uniform_f32(rng)
                let rx0: f32 = sx_i as f32 + dx
                let ry0: f32 = sy_i as f32 + dy
                let rx: f32 = rx0 / sqs_f
                let ry: f32 = ry0 / sqs_f
                let stb: i64 = sti64 << 1
                let stb1: i64 = stb + 1
                mem.store_f32(out_pts + stb as usize * 4, rx)
                mem.store_f32(out_pts + stb1 as usize * 4, ry)
                let sti1: i32 = sti + 1
                sti = sti1
            }
            mem.store_i32(out_cnt, spp_s)
            return 1
        }
        7 => {
            if npoints > 65536 {
                args_log.error_exit(mem.literal("PMJ02BNSampler only supports up to 65536 sample pts."))
                return 0
            }
            let bn_x: f32 = bluenoise_val(2, 0, 0)
            let bn_y: f32 = bluenoise_val(3, 0, 0)
            var pi: i32 = 0
            while pi < npoints {
                let pi64: i64 = pi as i64
                let uoff: i64 = (65536 + pi64) << 1
                let uoff1: i64 = uoff + 1
                let uv0: i32 = mem.load_i32(samples.pmj02_samples() + uoff as usize * 4)
                let uv1: i32 = mem.load_i32(samples.pmj02_samples() + uoff1 as usize * 4)
                let ud0: f64 = uv0 as u32 as f64
                let ud1: f64 = uv1 as u32 as f64
                let ux0d: f64 = ud0 / 4294967296.0
                let uy0d: f64 = ud1 / 4294967296.0
                let ux1: f32 = ux0d as f32 + bn_x
                let uy1: f32 = uy0d as f32 + bn_y
                let gx1: bool = ux1 >= 1.0 as f32
                let gy1: bool = uy1 >= 1.0 as f32
                let ux1m: f32 = ux1 - 1.0 as f32
                let uy1m: f32 = uy1 - 1.0 as f32
                let ux2: f32 = if gx1 { ux1m } else { ux1 }
                let uy2: f32 = if gy1 { uy1m } else { uy1 }
                let ox: bool = ux2 > 0.99999994 as f32
                let oy: bool = uy2 > 0.99999994 as f32
                let uxf: f32 = if ox { 0.99999994 as f32 } else { ux2 }
                let uyf: f32 = if oy { 0.99999994 as f32 } else { uy2 }
                let pb: i64 = pi64 << 1
                let pb1: i64 = pb + 1
                mem.store_f32(out_pts + pb as usize * 4, uxf)
                mem.store_f32(out_pts + pb1 as usize * 4, uyf)
                let pi1: i32 = pi + 1
                pi = pi1
            }
            mem.store_i32(out_cnt, npoints)
            return 1
        }
        8 => {
            rmode = 0
            visit_psobol_go = true
        }
        9 => {
            rmode = 1
            visit_psobol_go = true
        }
        10 => {
            rmode = 2
            visit_psobol_go = true
        }
        11 => {
            rmode = 3
            visit_psobol_go = true
        }
        12 => {
            let zpos: bool = npoints > 0
            if !(zpos && ((npoints & (npoints - 1)) == 0)) {
                args_log.error_exit(mem.literal("Must use power of 2 points for \"sobol.z\"."))
                return 0
            }
            let log2_np: i32 = ffi.cttz_i32(npoints, true)
            let half_l: i32 = (log2_np as u32 >> 1 as u32) as i32
            let zn: i32 = 1 << half_l
            let zspp: i32 = npoints / (zn * zn)
            let log2_spp: i32 = ffi.cttz_i32(zspp, true)
            let nb4: i32 = half_l + ((log2_spp + 1) / 2)
            let pow2s: bool = (log2_spp & 1) != 0
            let last_dig: i32 = pow2s as i32
            let zn_f: f32 = zn as f32
            let l2spp64: i64 = log2_spp as u32 as i64
            var zy: i32 = 0
            var zcnt_y: i32 = 0
            while zy < zn {
                var zx: i32 = 0
                var zcnt_x: i32 = zcnt_y
                var zcnt_x_end: i32 = 0
                loop {
                    if !(zx < zn) {
                        zcnt_x_end = zcnt_x
                        break
                    }
                    let m0: i64 = ffi.lml_encode_morton2(zx, zy)
                    let morton_base: i64 = m0 << l2spp64
                    let zxf: f32 = zx as f32
                    let zyf: f32 = zy as f32
                    var zs: i32 = 0
                    var zcnt: i32 = zcnt_x
                    var zcnt_s_end: i32 = 0
                    loop {
                        if !(zs < zspp) {
                            zcnt_s_end = zcnt
                            break
                        }
                        let morton: i64 = morton_base | zs as u32 as i64
                        let bi0: i32 = nb4 - 1
                        var bi: i32 = bi0
                        var sidx: i64 = 0
                        while bi >= last_dig {
                            let dsh64: i64 = ((bi << 1) - last_dig) as u32 as i64
                            let dig0: i64 = (morton as u64 >> dsh64 as u64) as i64 & 3
                            let hmb: i64 = ffi.lml_mix_bits((morton as u64 >> (dsh64 + 2) as u64) as i64)
                            let perm_i: i64 = ((hmb as u64 >> 24 as u64) as i64 as u64 % 24 as u64) as i64
                            let ndig8: u8 = mem.load_u8(pspec_tables.c_zperms() + ((perm_i << 2) + dig0) as usize)
                            let sidx1: i64 = sidx | (ndig8 as i64 << dsh64)
                            let bi1: i32 = bi - 1
                            bi = bi1
                            sidx = sidx1
                        }
                        var sidx_fin: i64 = 0
                        if pow2s {
                            let m_b0: i64 = morton & 1
                            let tmb: i64 = ffi.lml_mix_bits((morton as u64 >> 1 as u64) as i64)
                            let sidx_p2: i64 = sidx | (m_b0 ^ (tmb & 1))
                            sidx_fin = sidx_p2
                        } else {
                            sidx_fin = sidx
                        }
                        let zbits: i64 = hash_2i32(2, seed)
                        let zu0: f32 = sobol_sample_2d(sidx_fin, 0, 3, zbits as i32)
                        let zu1: f32 = sobol_sample_2d(sidx_fin, 1, 3, (zbits as u64 >> 32 as u64) as i64 as i32)
                        let px_0: f32 = zxf + zu0
                        let py_0: f32 = zyf + zu1
                        let zpx: f32 = px_0 / zn_f
                        let zpy: f32 = py_0 / zn_f
                        let zb: i64 = zcnt as i64 << 1
                        let zb1: i64 = zb + 1
                        mem.store_f32(out_pts + zb as usize * 4, zpx)
                        mem.store_f32(out_pts + zb1 as usize * 4, zpy)
                        let zcnt1: i32 = zcnt + 1
                        let zs1: i32 = zs + 1
                        zs = zs1
                        zcnt = zcnt1
                    }
                    let zx1: i32 = zx + 1
                    zx = zx1
                    zcnt_x = zcnt_s_end
                }
                let zy1: i32 = zy + 1
                zy = zy1
                zcnt_y = zcnt_x_end
            }
            mem.store_i32(out_cnt, zcnt_y)
            return 1
        }
        13 => {
            let input = streams.stdin_handle()
            if input < 0 {
                args_log.error_exit(mem.literal("Unable to access standard input"))
                return 0
            }
            var sbi: i32 = 0
            var exit_sb_loop: i32 = 0
            loop {
                if !(sbi < npoints) {
                    exit_sb_loop = 0
                    break
                }
                var rn: i64 = 0
                var exit_sb_rloop: i32 = 0
                loop {
                    if !(rn < 8) {
                        exit_sb_rloop = 0
                        break
                    }
                    let rrem: i64 = 8 - rn
                    let rgot: i64 = ffi.lml_fs_read(input, bin8 + rn as usize, rrem)
                    let reof: bool = rgot <= 0
                    let rn1: i64 = rn + rgot
                    if reof {
                        exit_sb_rloop = 1
                        break
                    }
                    rn = rn1
                }
                if exit_sb_rloop != 0 {
                    exit_sb_loop = 1
                    break
                }
                let bf0: f32 = mem.load_f32(bin8)
                let bf1: f32 = mem.load_f32(bin8 + 4)
                let sbb: i64 = sbi as i64 << 1
                let sbb1: i64 = sbb + 1
                mem.store_f32(out_pts + sbb as usize * 4, bf0)
                mem.store_f32(out_pts + sbb1 as usize * 4, bf1)
                let sbi1: i32 = sbi + 1
                sbi = sbi1
            }
            if exit_sb_loop == 0 {
                mem.store_i32(out_cnt, npoints)
                return 1
            }
            if sbi > 0 {
                args_log.error_exit(mem.literal("Partial point set provided in standard input at EOF"))
                return 0
            }
        }
        14 => {
            let si_in: i32 = mem.load_i32(pspec_tables.stdin_init())
            var sdi: i32 = 0
            if si_in != 0 {
                sdi = 0
            } else {
                let input = streams.stdin_handle()
                if input < 0 {
                    args_log.error_exit(mem.literal("Unable to access standard input"))
                    return 0
                }
                cr_init(pspec_tables.stdin_reader(), input)
                mem.store_i32(pspec_tables.stdin_init(), 1)
                sdi = 0
            }
            var exit_sd_loop: i32 = 0
            loop {
                if !(sdi < npoints) {
                    exit_sd_loop = 0
                    break
                }
                let ok_d0: i32 = cr_scan_f32(pspec_tables.stdin_reader(), f0_p)
                if ok_d0 == 0 {
                    exit_sd_loop = 1
                    break
                }
                let ok_d1: i32 = cr_scan_f32(pspec_tables.stdin_reader(), f1_p)
                if ok_d1 == 0 {
                    exit_sd_loop = 1
                    break
                }
                let df0: f32 = mem.load_f32(f0_p)
                let df1: f32 = mem.load_f32(f1_p)
                let sdb: i64 = sdi as i64 << 1
                let sdb1: i64 = sdb + 1
                mem.store_f32(out_pts + sdb as usize * 4, df0)
                mem.store_f32(out_pts + sdb1 as usize * 4, df1)
                let sdi1: i32 = sdi + 1
                sdi = sdi1
            }
            if exit_sd_loop == 0 {
                loop {
                    let hc: i32 = cr_get(pspec_tables.stdin_reader())
                    let is_h: bool = hc == 35
                    if is_h || (hc < 0) {
                        break
                    }
                }
                mem.store_i32(out_cnt, npoints)
                return 1
            }
            if sdi > 0 {
                args_log.error_exit(mem.literal("Partial point set provided in standard input at EOF"))
                return 0
            }
        }
        15 => {
            init_cwd_files()
            let ccnt: i32 = mem.load_i32(pspec_tables.cwd_count())
            if ccnt <= 0 {
                args_log.error_exit(mem.literal("No *.dat files found in current directory."))
                return 0
            }
            var coff: i32 = 0
            var exit_cwd_retry: i32 = 0
            var cfd: i64 = 0
            loop {
                coff = mem.load_i32(pspec_tables.cwd_offset())
                if coff >= ccnt {
                    exit_cwd_retry = 0
                    break
                }
                let carr: usize = mem.load_usize(pspec_tables.cwd_files())
                let cfname: usize = mem.load_usize(carr + coff as i64 as usize * 8)
                cfd = ffi.lml_fs_open(cfname, 0, 0)
                if cfd < 0 {
                    exit_cwd_retry = 1
                    break
                }
                cr_init(file_cr, cfd)
                var cwi: i32 = 0
                var exit_cwd_loop: i32 = 0
                loop {
                    if !(cwi < npoints) {
                        exit_cwd_loop = 0
                        break
                    }
                    let ok_c0: i32 = cr_scan_f32(file_cr, f0_p)
                    if ok_c0 == 0 {
                        exit_cwd_loop = 1
                        break
                    }
                    let ok_c1: i32 = cr_scan_f32(file_cr, f1_p)
                    if ok_c1 == 0 {
                        exit_cwd_loop = 1
                        break
                    }
                    let cf0: f32 = mem.load_f32(f0_p)
                    let cf1: f32 = mem.load_f32(f1_p)
                    let cwb: i64 = cwi as i64 << 1
                    let cwb1: i64 = cwb + 1
                    mem.store_f32(out_pts + cwb as usize * 4, cf0)
                    mem.store_f32(out_pts + cwb1 as usize * 4, cf1)
                    let cwi1: i32 = cwi + 1
                    cwi = cwi1
                }
                if exit_cwd_loop == 0 {
                    exit_cwd_retry = 2
                    break
                }
                args_log.warn(mem.literal("premature EOF in pts-* file; ignoring file"))
                cr_free(file_cr)
                ffi.lml_fs_close(cfd)
                mem.store_i32(pspec_tables.cwd_offset(), coff + 1)
            }
            match exit_cwd_retry {
                0 => {
                }
                1 => {
                    args_log.error_exit(mem.literal("unable to open pts-* file"))
                    return 0
                }
                _ => {
                    cr_free(file_cr)
                    ffi.lml_fs_close(cfd)
                    mem.store_i32(pspec_tables.cwd_offset(), coff + 1)
                    mem.store_i32(out_cnt, npoints)
                    return 1
                }
            }
        }
        _ => {
        }
    }
    if visit_psobol_go {
        let psh: i64 = hash_4i32(0, 0, 0, seed)
        let psh0: i32 = psh as i32
        let psh1: i32 = (psh as u64 >> 32 as u64) as i64 as i32
        var psi: i32 = 0
        while psi < npoints {
            let pidx: i32 = ffi.lml_permutation_element(psi, npoints, psh0)
            let pidx64: i64 = pidx as u32 as i64
            let psx: f32 = sobol_sample_2d(pidx64, 0, rmode, psh0)
            let psy: f32 = sobol_sample_2d(pidx64, 1, rmode, psh1)
            let psb: i64 = psi as i64 << 1
            let psb1: i64 = psb + 1
            mem.store_f32(out_pts + psb as usize * 4, psx)
            mem.store_f32(out_pts + psb1 as usize * 4, psy)
            let psi1: i32 = psi + 1
            psi = psi1
        }
        mem.store_i32(out_cnt, npoints)
        return 1
    }
    mem.store_i32(out_cnt, 0)
    return 0
}
