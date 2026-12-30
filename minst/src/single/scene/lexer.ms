use abi.calls as ffi
use abi.layout
use abi.records as rec
use common.number
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use std.native as mem
use tables.spectrum_data
use tables.storage as data

pub fn pl_arena_init(arena: usize) {
    let buf: usize = ffi.lml_alloc_zero(65536)
    let cap: i64 = if buf != 0 { 65536 } else { 0 }
    mem.store_usize(arena + layout.PBRT_PL_ARENA_BUF, buf)
    mem.store_i64(arena + layout.PBRT_PL_ARENA_CAP, cap)
    mem.store_i64(arena + layout.PBRT_PL_ARENA_USED, 0)
    mem.store_usize(arena + layout.PBRT_PL_ARENA_OVF, 0)
    mem.store_i32(arena + layout.PBRT_PL_ARENA_N_OVF, 0)
    mem.store_i32(arena + layout.PBRT_PL_ARENA_CAP_OVF, 0)
}

pub fn pl_arena_reset(arena: usize) {
    let f3: usize = arena + layout.PBRT_PL_ARENA_OVF
    let f4: usize = arena + layout.PBRT_PL_ARENA_N_OVF
    mem.store_i64(arena + layout.PBRT_PL_ARENA_USED, 0)
    let n: i32 = mem.load_i32(f4)
    if !(n > 0) {
        return
    }
    let ovf: usize = mem.load_usize(f3)
    if ovf != 0 {
        var i: i32 = 0
        while !(i >= n) {
            let p: usize = mem.load_usize(ovf + i as i64 as usize * 8)
            ffi.lml_free(p)
            let i1: i32 = i + 1
            i = i1
        }
    }
    mem.store_i32(f4, 0)
}

pub fn pl_arena_free(arena: usize) {
    pl_arena_reset(arena)
    let f0: usize = arena + layout.PBRT_PL_ARENA_BUF
    let f3: usize = arena + layout.PBRT_PL_ARENA_OVF
    let buf: usize = mem.load_usize(f0)
    let ovf: usize = mem.load_usize(f3)
    ffi.lml_free(ovf)
    ffi.lml_free(buf)
    mem.store_usize(f0, 0)
    mem.store_i64(arena + layout.PBRT_PL_ARENA_CAP, 0)
    mem.store_usize(f3, 0)
    mem.store_i32(arena + layout.PBRT_PL_ARENA_CAP_OVF, 0)
}

fn arena_push_ovf(arena: usize, p: usize) -> i32 {
    let f3: usize = arena + layout.PBRT_PL_ARENA_OVF
    let f4: usize = arena + layout.PBRT_PL_ARENA_N_OVF
    let f5: usize = arena + layout.PBRT_PL_ARENA_CAP_OVF
    let arr: usize = mem.load_usize(f3)
    let cnt: i32 = mem.load_i32(f4)
    let cap: i32 = mem.load_i32(f5)
    let need0: bool = cnt >= cap
    var cur: usize = 0
    if need0 || (arr == 0) {
        if cap >= 1073741823 {
            return -1
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 16 } else { cap << 1 }
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as u32 as i64 << 3)
        if narr == 0 {
            return -1
        }
        let has_o: bool = arr != 0
        if has_o && (cnt > 0) {
            mem.copy(narr, arr, (cnt as u32 as i64 << 3) as usize)
        }
        ffi.lml_free(arr)
        mem.store_usize(f3, narr)
        mem.store_i32(f5, ncap)
        cur = narr
    } else {
        cur = arr
    }
    mem.store_usize(cur + cnt as i64 as usize * 8, p)
    mem.store_i32(f4, cnt + 1)
    return cnt
}

fn arena_alloc_once(arena: usize, nbytes: i64) -> usize {
    if arena == 0 {
        let hp: usize = ffi.lml_alloc_zero_with_hugepage_hint(nbytes)
        return hp
    }
    if nbytes as u64 <= 16384 as u64 {
        let f2: usize = arena + layout.PBRT_PL_ARENA_USED
        let buf: usize = mem.load_usize(arena + layout.PBRT_PL_ARENA_BUF)
        let cap: i64 = mem.load_i64(arena + layout.PBRT_PL_ARENA_CAP)
        let used: i64 = mem.load_i64(f2)
        let aligned: i64 = (used + 7) & - 8
        let end: i64 = aligned + nbytes
        let has_b: bool = buf != 0
        if has_b && (end as u64 <= cap as u64) {
            mem.store_i64(f2, end)
            return buf + aligned as usize
        }
    }
    let op: usize = ffi.lml_alloc_zero_with_hugepage_hint(nbytes)
    if op == 0 {
        return 0
    }
    let oidx: i32 = arena_push_ovf(arena, op)
    if oidx >= 0 {
        return op
    }
    ffi.lml_free(op)
    return 0
}

// Growing buffer helper: supports both standalone heap (arena == null) and arena + in-place overflow tracking.
// Uses uninitialized lml_alloc + memcpy (all callers only read [0, old_bytes) and write new elements before advancing count).
fn buf_grow(arena: usize, old_arr: usize, old_bytes: i64, new_bytes: i64, ovf_idx_p: usize) -> usize {
    if arena == 0 {
        let hn: usize = ffi.lml_alloc(new_bytes)
        if hn == 0 {
            return 0
        }
        let hh_a: bool = old_arr != 0
        if hh_a && (old_bytes > 0) {
            mem.copy(hn, old_arr, old_bytes as usize)
        }
        ffi.lml_free(old_arr)
        return hn
    }
    let oidx: i32 = mem.load_i32(ovf_idx_p)
    let not_ovf: bool = oidx < 0
    if not_ovf && (new_bytes as u64 <= 16384 as u64) {
        let f2: usize = arena + layout.PBRT_PL_ARENA_USED
        let buf: usize = mem.load_usize(arena + layout.PBRT_PL_ARENA_BUF)
        let cap: i64 = mem.load_i64(arena + layout.PBRT_PL_ARENA_CAP)
        let used: i64 = mem.load_i64(f2)
        let aligned: i64 = (used + 7) & - 8
        let end: i64 = aligned + new_bytes
        let has_b: bool = buf != 0
        if has_b && (end as u64 <= cap as u64) {
            mem.store_i64(f2, end)
            let bn: usize = buf + aligned as usize
            let bh_a: bool = old_arr != 0
            if !(bh_a && (old_bytes > 0)) {
                return bn
            }
            mem.copy(bn, old_arr, old_bytes as usize)
            return bn
        }
    }
    let on: usize = ffi.lml_alloc(new_bytes)
    if on == 0 {
        return 0
    }
    let oh_a: bool = old_arr != 0
    if oh_a && (old_bytes > 0) {
        mem.copy(on, old_arr, old_bytes as usize)
    }
    if oidx >= 0 {
        ffi.lml_free(old_arr)
        let oarr: usize = mem.load_usize(arena + layout.PBRT_PL_ARENA_OVF)
        mem.store_usize(oarr + oidx as i64 as usize * 8, on)
        return on
    }
    let nidx: i32 = arena_push_ovf(arena, on)
    if nidx >= 0 {
        mem.store_i32(ovf_idx_p, nidx)
        return on
    }
    ffi.lml_free(on)
    return 0
}

pub fn pl_arena_dup(arena: usize, s: usize) -> usize {
    if s == 0 {
        return 0
    }
    let l32: i32 = ffi.lml_str_len(s)
    let l: i64 = l32 as u32 as i64
    let d: usize = arena_alloc_once(arena, l + 1)
    if d == 0 {
        return 0
    }
    mem.copy(d, s, l as usize)
    mem.store_u8(d + l as usize, 0)
    return d
}

pub fn lex_init(lex: usize, buf: usize, len_value: i64) {
    mem.store_usize(lex + layout.PBRT_LEX_BUFFER, buf)
    mem.store_i64(lex + layout.PBRT_LEX_LENGTH, len_value)
    mem.store_i64(lex + layout.PBRT_LEX_POSITION, 0)
    mem.store_i32(lex + layout.PBRT_LEX_HAS_PEEK, 0)
    mem.store_i32(lex + layout.PBRT_LEX_PEEK_KIND, 0)
    let sb: usize = ffi.lml_alloc_zero(4096)
    let cap0: i32 = if sb != 0 { 4096 } else { 0 }
    mem.store_usize(lex + layout.PBRT_LEX_PEEK_BUFFER, sb)
    mem.store_i32(lex + layout.PBRT_LEX_PEEK_CAPACITY, cap0)
    mem.store_i32(lex + layout.PBRT_LEX_PEEK_LENGTH, 0)
}

pub fn lex_free(lex: usize) {
    let f5: usize = lex + layout.PBRT_LEX_PEEK_BUFFER
    let sb: usize = mem.load_usize(f5)
    ffi.lml_free(sb)
    mem.store_usize(f5, 0)
}

fn lex_push_char(lex: usize, ch: u8) {
    let f5: usize = lex + layout.PBRT_LEX_PEEK_BUFFER
    let f6: usize = lex + layout.PBRT_LEX_PEEK_CAPACITY
    let f7: usize = lex + layout.PBRT_LEX_PEEK_LENGTH
    let sb: usize = mem.load_usize(f5)
    if sb == 0 {
        return
    }
    let cap: i32 = mem.load_i32(f6)
    let len_value: i32 = mem.load_i32(f7)
    var buf: usize = 0
    if (len_value + 2) >= cap {
        if cap >= 1073741823 {
            return
        }
        let z_cap: bool = cap <= 0
        let ncap: i32 = if z_cap { 4096 } else { cap << 1 }
        let nsb: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as i64)
        if nsb == 0 {
            return
        }
        if len_value > 0 {
            mem.copy(nsb, sb, len_value as i64 as usize)
        }
        ffi.lml_free(sb)
        mem.store_usize(f5, nsb)
        mem.store_i32(f6, ncap)
        buf = nsb
    } else {
        buf = sb
    }
    mem.store_u8(buf + len_value as i64 as usize, ch)
    let len1: i32 = len_value + 1
    mem.store_u8(buf + len1 as i64 as usize, 0)
    mem.store_i32(f7, len1)
}

// Bulk-copy [src, src + slen) into lex->peek_buf with single capacity check + single memcpy.
fn lex_copy_slice(lex: usize, src: usize, slen_in: i64) {
    let f5: usize = lex + layout.PBRT_LEX_PEEK_BUFFER
    let f6: usize = lex + layout.PBRT_LEX_PEEK_CAPACITY
    let f7: usize = lex + layout.PBRT_LEX_PEEK_LENGTH
    let sb: usize = mem.load_usize(f5)
    if sb == 0 {
        return
    }
    let slen: i64 = if slen_in > 1073741822 { 1073741822 } else { slen_in }
    let need: i64 = slen + 1
    let cap: i32 = mem.load_i32(f6)
    let cap64: i64 = cap as i64
    var dst: usize = 0
    if need > cap64 {
        var gc0: i64 = cap64
        var gc_next: i64 = 0
        loop {
            let gc_z: bool = gc0 <= 0
            gc_next = if gc_z { 4096 } else { gc0 << 1 }
            let gc_ok: bool = gc_next >= need
            if gc_ok || (gc_next >= 1073741824) {
                break
            }
            gc0 = gc_next
        }
        let nsb: usize = ffi.lml_alloc_zero_with_hugepage_hint(gc_next)
        if nsb == 0 {
            return
        }
        ffi.lml_free(sb)
        mem.store_usize(f5, nsb)
        mem.store_i32(f6, gc_next as i32)
        dst = nsb
    } else {
        dst = sb
    }
    if slen > 0 {
        mem.copy(dst, src, slen as usize)
    }
    mem.store_u8(dst + slen as usize, 0)
    mem.store_i32(f7, slen as i32)
}

fn is_ws(c: u8) -> bool {
    let a: bool = c == 32
    let b: bool = c == 9
    let d: bool = c == 10
    let e: bool = c == 13
    let ab: bool = a || b
    return ab || (d || e)
}

fn is_tok_delim(c: u8) -> bool {
    let ws: bool = is_ws(c)
    let lb: bool = c == 91
    let rb: bool = c == 93
    let q: bool = c == 34
    let h: bool = c == 35
    let s0: bool = ws || lb
    return (s0 || (rb || q)) || h
}

// Round decimal scene values at the renderer precision. Leave other
// spellings to the original parser, preserving its token acceptance.
fn parse_scene_number(s: usize, end_p: usize, out: usize) -> i32 {
    let len = ffi.lml_str_len(s) as usize
    if !number.store(s, len, true, false, out) {
        return ffi.lml_parse_f32(s, end_p, out)
    }
    if end_p != 0 {
        mem.store_usize(end_p, s + len)
    }
    return 1
}

// Populate peek buffer with next token if has_peek == 0; returns peek_kind
pub fn lex_peek(lex: usize) -> i32 {
    let f0: usize = lex + layout.PBRT_LEX_BUFFER
    let f1: usize = lex + layout.PBRT_LEX_LENGTH
    let f2: usize = lex + layout.PBRT_LEX_POSITION
    let f3: usize = lex + layout.PBRT_LEX_HAS_PEEK
    let f4: usize = lex + layout.PBRT_LEX_PEEK_KIND
    let f5: usize = lex + layout.PBRT_LEX_PEEK_BUFFER
    let f7: usize = lex + layout.PBRT_LEX_PEEK_LENGTH
    let hp: i32 = mem.load_i32(f3)
    if hp != 0 {
        let ck: i32 = mem.load_i32(f4)
        return ck
    }
    let buf: usize = mem.load_usize(f0)
    let len_value: i64 = mem.load_i64(f1)
    let pos0: i64 = mem.load_i64(f2)
    let sb0: usize = mem.load_usize(f5)
    let sb_null: bool = sb0 == 0
    if sb_null || (buf == 0) {
        mem.store_i32(f3, 1)
        mem.store_i32(f4, 0)
        return 0
    }
    var pos: i64 = pos0
    var exit_skip_loop: i32 = 0
    var ch: u8 = 0
    loop {
        if pos >= len_value {
            exit_skip_loop = 0
            break
        }
        ch = mem.load_u8(buf + pos as usize)
        let ws: bool = is_ws(ch)
        if ws {
            let pos_ws: i64 = pos + 1
            pos = pos_ws
            continue
        }
        if ch != 35 {
            exit_skip_loop = 1
            break
        }
        var cpos: i64 = pos
        var pos_cm: i64 = 0
        loop {
            if cpos >= len_value {
                pos_cm = cpos
                break
            }
            let cmc: u8 = mem.load_u8(buf + cpos as usize)
            let cpos1: i64 = cpos + 1
            if cmc == 10 {
                pos_cm = cpos1
                break
            }
            cpos = cpos1
        }
        pos = pos_cm
    }
    if exit_skip_loop == 0 {
        mem.store_u8(sb0, 0)
        mem.store_i32(f7, 0)
        mem.store_i64(f2, pos)
        mem.store_i32(f3, 1)
        mem.store_i32(f4, 0)
        return 0
    }
    if ch == 91 {
        mem.store_u8(sb0, 0)
        mem.store_i32(f7, 0)
        mem.store_i64(f2, pos + 1)
        mem.store_i32(f3, 1)
        mem.store_i32(f4, 3)
        return 3
    }
    if ch == 93 {
        mem.store_u8(sb0, 0)
        mem.store_i32(f7, 0)
        mem.store_i64(f2, pos + 1)
        mem.store_i32(f3, 1)
        mem.store_i32(f4, 4)
        return 4
    }
    if ch != 34 {
        let ip0: i64 = pos + 1
        var ip: i64 = ip0
        while !(ip >= len_value) {
            let ic: u8 = mem.load_u8(buf + ip as usize)
            let stop: bool = is_tok_delim(ic)
            if stop {
                break
            }
            let ip1: i64 = ip + 1
            ip = ip1
        }
        let ilen: i64 = ip - pos
        lex_copy_slice(lex, buf + pos as usize, ilen)
        mem.store_i64(f2, ip)
        mem.store_i32(f3, 1)
        mem.store_i32(f4, 1)
        return 1
    }
    let sp0: i64 = pos + 1
    var sf: i64 = sp0
    var exit_str_fast_loop: i32 = 0
    loop {
        if sf >= len_value {
            exit_str_fast_loop = 0
            break
        }
        let sfc: u8 = mem.load_u8(buf + sf as usize)
        if sfc == 34 {
            exit_str_fast_loop = 1
            break
        }
        if sfc == 92 {
            exit_str_fast_loop = 2
            break
        }
        let sf1: i64 = sf + 1
        sf = sf1
    }
    match exit_str_fast_loop {
        0 => {
            let slen_e: i64 = sf - sp0
            lex_copy_slice(lex, buf + sp0 as usize, slen_e)
            mem.store_i64(f2, sf)
            mem.store_i32(f3, 1)
            mem.store_i32(f4, 2)
            return 2
        }
        1 => {
            let slen_c: i64 = sf - sp0
            lex_copy_slice(lex, buf + sp0 as usize, slen_c)
            mem.store_i64(f2, sf + 1)
            mem.store_i32(f3, 1)
            mem.store_i32(f4, 2)
            return 2
        }
        _ => {
            let slen_pre: i64 = sf - sp0
            lex_copy_slice(lex, buf + sp0 as usize, slen_pre)
            var sp: i64 = sf
            var sp_fin: i64 = 0
            var exit_str_loop: i32 = 0
            loop {
                if sp >= len_value {
                    sp_fin = sp
                    exit_str_loop = 0
                    break
                }
                let sc: u8 = mem.load_u8(buf + sp as usize)
                if sc == 34 {
                    exit_str_loop = 1
                    break
                }
                let is_bs: bool = sc == 92
                let sp_p1: i64 = sp + 1
                var out_c: u8 = 0
                var sp_n: i64 = 0
                if is_bs && (sp_p1 < len_value) {
                    let ec_raw: u8 = mem.load_u8(buf + sp_p1 as usize)
                    let sp_p2: i64 = sp + 2
                    match ec_raw as i8 {
                        98 => {
                            out_c = 8
                            sp_n = sp_p2
                        }
                        102 => {
                            out_c = 12
                            sp_n = sp_p2
                        }
                        110 => {
                            out_c = 10
                            sp_n = sp_p2
                        }
                        114 => {
                            out_c = 13
                            sp_n = sp_p2
                        }
                        116 => {
                            out_c = 9
                            sp_n = sp_p2
                        }
                        _ => {
                            out_c = ec_raw
                            sp_n = sp_p2
                        }
                    }
                } else {
                    out_c = sc
                    sp_n = sp_p1
                }
                lex_push_char(lex, out_c)
                sp = sp_n
            }
            if exit_str_loop != 0 {
                let sp_end: i64 = sp + 1
                sp_fin = sp_end
            }
            mem.store_i64(f2, sp_fin)
            mem.store_i32(f3, 1)
            mem.store_i32(f4, 2)
            return 2
        }
    }
}

pub fn lex_str(lex: usize) -> usize {
    let sb: usize = mem.load_usize(lex + layout.PBRT_LEX_PEEK_BUFFER)
    return sb
}

pub fn lex_consume(lex: usize) {
    mem.store_i32(lex + layout.PBRT_LEX_HAS_PEEK, 0)
}

// falls back to exact decimal conversion outside that range).
// Returns { new_pos, float_val, ok (1=parsed full token, 0=invalid) }.
fn lex_parse_f32_fast(buf: usize, len_value: i64, p0: i64, dv_a: usize, end_p: usize) -> rec.I64F32I32Result {
    let c0: u8 = mem.load_u8(buf + p0 as usize)
    let is_neg: bool = c0 == 45
    let has_sign: bool = is_neg || (c0 == 43)
    let p_int0: i64 = if has_sign { p0 + 1 } else { p0 }
    var pi: i64 = p_int0
    var mi: i64 = 0
    var si: i32 = 0
    var hi: bool = false
    var oi: bool = false
    var p1: i64 = 0
    var m1: i64 = 0
    var e1: i32 = 0
    var hd: bool = false
    var ov1: bool = false
    var exit_int_loop: i32 = 0
    var ic: u8 = 0
    loop {
        if pi >= len_value {
            p1 = pi
            m1 = mi
            e1 = 0
            hd = hi
            ov1 = oi
            exit_int_loop = 0
            break
        }
        ic = mem.load_u8(buf + pi as usize)
        let id: u8 = ic - 48
        if !(id < 10) {
            exit_int_loop = 1
            break
        }
        let mi_z: bool = mi == 0
        let si_ok: bool = si < 15
        let id_nz: bool = id != 0
        let mi_n: i64 = if si_ok { (mi * 10) + id as i64 } else { mi }
        let si_inc: i32 = si + 1
        let si_z: i32 = id_nz as i32
        let si_n: i32 = if mi_z { si_z } else { if si_ok { si_inc } else { si } }
        let oi_n: bool = oi || !si_ok
        let pi_n: i64 = pi + 1
        pi = pi_n
        mi = mi_n
        si = si_n
        hi = true
        oi = oi_n
    }
    if exit_int_loop != 0 {
        if ic == 46 {
            let pf0: i64 = pi + 1
            var pf: i64 = pf0
            var mf: i64 = mi
            var sf: i32 = si
            var ef: i32 = 0
            var hf: bool = hi
            var of: bool = oi
            loop {
                if pf >= len_value {
                    p1 = pf
                    m1 = mf
                    e1 = ef
                    hd = hf
                    ov1 = of
                    break
                }
                let fc: u8 = mem.load_u8(buf + pf as usize)
                let fd: u8 = fc - 48
                if !(fd < 10) {
                    p1 = pf
                    m1 = mf
                    e1 = ef
                    hd = hf
                    ov1 = of
                    break
                }
                let mf_z: bool = mf == 0
                let sf_ok: bool = sf < 15
                let fd_nz: bool = fd != 0
                let mf_n: i64 = if sf_ok { (mf * 10) + fd as i64 } else { mf }
                let sf_inc: i32 = sf + 1
                let sf_z: i32 = fd_nz as i32
                let sf_n: i32 = if mf_z { sf_z } else { if sf_ok { sf_inc } else { sf } }
                let ef_dec: i32 = ef - 1
                let ef_lo: bool = ef_dec < -1000000
                let ef_n: i32 = if sf_ok { if ef_lo { -1000000 } else { ef_dec } } else { ef }
                let of_n: bool = of || (!sf_ok || ef_lo)
                let pf_n: i64 = pf + 1
                pf = pf_n
                mf = mf_n
                sf = sf_n
                ef = ef_n
                hf = true
                of = of_n
            }
        } else {
            p1 = pi
            m1 = mi
            e1 = 0
            hd = hi
            ov1 = oi
        }
    }
    var visit_fb_scan: bool = false
    var p_fb: i64 = 0
    var ps_init: i64 = 0
    if hd {
        var visit_convert: bool = false
        var p_fin: i64 = 0
        var e_fin: i32 = 0
        var ov_fin: bool = false
        if p1 >= len_value {
            p_fin = p1
            e_fin = e1
            ov_fin = ov1
            visit_convert = true
        } else {
            let ec: u8 = mem.load_u8(buf + p1 as usize)
            let is_el: bool = ec == 101
            if is_el || (ec == 69) {
                let pe0: i64 = p1 + 1
                if pe0 >= len_value {
                    p_fb = pe0
                } else {
                    let esc: u8 = mem.load_u8(buf + pe0 as usize)
                    let eneg: bool = esc == 45
                    let ehas_s: bool = eneg || (esc == 43)
                    let pe_d0: i64 = if ehas_s { pe0 + 1 } else { pe0 }
                    var pe: i64 = pe_d0
                    var ev: i32 = 0
                    var ehd: bool = false
                    var eov: bool = false
                    while !(pe >= len_value) {
                        let edc: u8 = mem.load_u8(buf + pe as usize)
                        let ed: u8 = edc - 48
                        if !(ed < 10) {
                            break
                        }
                        let ev_sm: bool = ev < 1000
                        let ev_n: i32 = if ev_sm { (ev * 10) + ed as i32 } else { 1000 }
                        let eov_n: bool = eov || !ev_sm
                        let pe_n: i64 = pe + 1
                        pe = pe_n
                        ev = ev_n
                        ehd = true
                        eov = eov_n
                    }
                    if ehd {
                        let e_tot: i32 = e1 + (if eneg { 0 - ev } else { ev })
                        let ov_tot: bool = ov1 || eov
                        if pe >= len_value {
                            p_fin = pe
                            e_fin = e_tot
                            ov_fin = ov_tot
                            visit_convert = true
                        } else {
                            let edlc: u8 = mem.load_u8(buf + pe as usize)
                            let edl_ok: bool = is_tok_delim(edlc)
                            if edl_ok {
                                p_fin = pe
                                e_fin = e_tot
                                ov_fin = ov_tot
                                visit_convert = true
                            } else {
                                ps_init = pe
                                visit_fb_scan = true
                            }
                        }
                    } else {
                        ps_init = pe
                        visit_fb_scan = true
                    }
                }
            } else {
                let dl_ok: bool = is_tok_delim(ec)
                if dl_ok {
                    p_fin = p1
                    e_fin = e1
                    ov_fin = ov1
                    visit_convert = true
                } else {
                    ps_init = p1
                    visit_fb_scan = true
                }
            }
        }
        if visit_convert {
            if m1 == 0 {
                let fz: f32 = if is_neg { -0.0 as f32 } else { 0.0 as f32 }
                let rz0: rec.I64F32I32Result = rec.I64F32I32Result { a: p_fin, b: 0.0, c: 0 }
                let rz1: rec.I64F32I32Result = vec.with_i64_f32_i32_result_1(rz0, fz)
                let rz2: rec.I64F32I32Result = vec.with_i64_f32_i32_result_2(rz1, 1)
                return rz2
            }
            let not_ov: bool = !ov_fin
            let e_ge: bool = e_fin >= -22
            let cl_lik: bool = not_ov && (e_ge && (e_fin <= 22))
            if cl_lik {
                let md: f64 = m1 as u64 as f64
                var dv0: f64 = 0.0
                if e_fin >= 0 {
                    let sc_p: f64 = mem.load_f64(data.pow10_d() + e_fin as u32 as i64 as usize * 8)
                    let dv_p: f64 = md * sc_p
                    dv0 = dv_p
                } else {
                    let sc_n: f64 = mem.load_f64(data.pow10_d() + (0 - e_fin) as u32 as i64 as usize * 8)
                    let dv_n: f64 = md / sc_n
                    dv0 = dv_n
                }
                // A binary64 midpoint can still double-round in binary32.
                if (mem.f64_bits(dv0) & 0x1fffffff) != 0x10000000 {
                    let rc0: rec.I64F32I32Result = rec.I64F32I32Result { a: p_fin, b: 0.0, c: 0 }
                    let rc1: rec.I64F32I32Result = vec.with_i64_f32_i32_result_1(rc0, (if is_neg { -dv0 } else { dv0 }) as f32)
                    let rc2: rec.I64F32I32Result = vec.with_i64_f32_i32_result_2(rc1, 1)
                    return rc2
                }
            }
            p_fb = p_fin
        }
    } else {
        ps_init = p1
        visit_fb_scan = true
    }
    if visit_fb_scan {
        var ps: i64 = ps_init
        loop {
            if ps >= len_value {
                p_fb = ps
                break
            }
            let psc: u8 = mem.load_u8(buf + ps as usize)
            let pstop: bool = is_tok_delim(psc)
            if pstop {
                p_fb = ps
                break
            }
            let ps_n: i64 = ps + 1
            ps = ps_n
        }
    }
    let ft_len: i64 = p_fb - p0
    if number.store(buf + p0 as usize, ft_len as usize, true, false, dv_a) {
        return rec.I64F32I32Result { a: p_fb, b: mem.load_f32(dv_a), c: 1 }
    }
    let ft_end: usize = buf + p_fb as usize
    mem.store_f64(dv_a, 0.0)
    mem.store_usize(end_p, 0)
    let fok: i32 = ffi.lml_parse_f64_slice(buf + p0 as usize, ft_len, end_p, dv_a)
    if fok != 0 {
        let fep_out: usize = mem.load_usize(end_p)
        if fep_out == ft_end {
            let fdv: f64 = mem.load_f64(dv_a)
            let rf0: rec.I64F32I32Result = rec.I64F32I32Result { a: p_fb, b: 0.0, c: 0 }
            let rf1: rec.I64F32I32Result = vec.with_i64_f32_i32_result_1(rf0, fdv as f32)
            let rf2: rec.I64F32I32Result = vec.with_i64_f32_i32_result_2(rf1, 1)
            return rf2
        }
    }
    let rb0: rec.I64F32I32Result = rec.I64F32I32Result { a: p_fb, b: 0.0, c: 0 }
    let rb1: rec.I64F32I32Result = vec.with_i64_f32_i32_result_1(rb0, 0.0 as f32)
    let rb2: rec.I64F32I32Result = vec.with_i64_f32_i32_result_2(rb1, 0)
    return rb2
}

// Single-pass inline ASCII integer parser (falls back to lml_parse_i64_slice on > 18 digits or non-decimal tokens).
// Returns { new_pos, i32_val, ok (1=parsed full token, 0=invalid) }.
fn lex_parse_i32_fast(buf: usize, len_value: i64, p0: i64, iv_a: usize, end_p: usize) -> rec.I64I32I32Result {
    let c0: u8 = mem.load_u8(buf + p0 as usize)
    let is_neg: bool = c0 == 45
    let has_sign: bool = is_neg || (c0 == 43)
    let p_d0: i64 = if has_sign { p0 + 1 } else { p0 }
    var pi: i64 = p_d0
    var acc: i64 = 0
    var nd: i32 = 0
    var ov: bool = false
    var visit_d_end: bool = false
    var exit_d_loop: i32 = 0
    var ch: u8 = 0
    loop {
        if pi >= len_value {
            exit_d_loop = 0
            break
        }
        ch = mem.load_u8(buf + pi as usize)
        let dig: u8 = ch - 48
        if !(dig < 10) {
            exit_d_loop = 1
            break
        }
        let nd_ok: bool = nd < 18
        let acc_n: i64 = if nd_ok { (acc * 10) + dig as i64 } else { acc }
        let nd_n: i32 = nd + 1
        let ov_n: bool = ov || !nd_ok
        let pi_n: i64 = pi + 1
        pi = pi_n
        acc = acc_n
        nd = nd_n
        ov = ov_n
    }
    var p_fb: i64 = 0
    if exit_d_loop == 0 {
        visit_d_end = true
    } else {
        let is_dl: bool = is_tok_delim(ch)
        if is_dl {
            visit_d_end = true
        } else {
            var ps: i64 = pi
            loop {
                if ps >= len_value {
                    p_fb = ps
                    break
                }
                let psc: u8 = mem.load_u8(buf + ps as usize)
                let pstop: bool = is_tok_delim(psc)
                if pstop {
                    p_fb = ps
                    break
                }
                let ps_n: i64 = ps + 1
                ps = ps_n
            }
        }
    }
    if visit_d_end {
        let has_d: bool = nd > 0
        let fast_lik: bool = has_d && !ov
        if fast_lik {
            let v64: i64 = if is_neg { 0 - acc } else { acc }
            let ge_min: bool = v64 >= -2147483648
            if ge_min && (v64 <= 2147483647) {
                let r0: rec.I64I32I32Result = rec.I64I32I32Result { a: pi, b: 0, c: 0 }
                let r1: rec.I64I32I32Result = vec.with_i64_i32_i32_result_1(r0, v64 as i32)
                let r2: rec.I64I32I32Result = vec.with_i64_i32_i32_result_2(r1, 1)
                return r2
            }
            let roor0: rec.I64I32I32Result = rec.I64I32I32Result { a: pi, b: 0, c: 0 }
            let roor1: rec.I64I32I32Result = vec.with_i64_i32_i32_result_1(roor0, 0)
            let roor2: rec.I64I32I32Result = vec.with_i64_i32_i32_result_2(roor1, 0)
            return roor2
        }
        p_fb = pi
    }
    let it_len: i64 = p_fb - p0
    let it_end: usize = buf + p_fb as usize
    mem.store_i64(iv_a, 0)
    mem.store_usize(end_p, 0)
    let iok: i32 = ffi.lml_parse_i64_slice(buf + p0 as usize, it_len, end_p, iv_a)
    if iok != 0 {
        let iep_out: usize = mem.load_usize(end_p)
        if iep_out == it_end {
            let idv: i64 = mem.load_i64(iv_a)
            let fb_ge: bool = idv >= -2147483648
            if fb_ge && (idv <= 2147483647) {
                let ro0: rec.I64I32I32Result = rec.I64I32I32Result { a: p_fb, b: 0, c: 0 }
                let ro1: rec.I64I32I32Result = vec.with_i64_i32_i32_result_1(ro0, idv as i32)
                let ro2: rec.I64I32I32Result = vec.with_i64_i32_i32_result_2(ro1, 1)
                return ro2
            }
        }
    }
    let rb0: rec.I64I32I32Result = rec.I64I32I32Result { a: p_fb, b: 0, c: 0 }
    let rb1: rec.I64I32I32Result = vec.with_i64_i32_i32_result_1(rb0, 0)
    let rb2: rec.I64I32I32Result = vec.with_i64_i32_i32_result_2(rb1, 0)
    return rb2
}

// Fast zero-copy float reader (parses directly from source buffer when has_peek == 0)
pub fn lex_next_f32(lex: usize) -> f32 {
    let val: usize = mem.stack(4, 4)
    let dv: usize = mem.stack(8, 8)
    let ep_a: usize = mem.stack(8, 8)
    mem.store_f32(val, 0.0 as f32)
    mem.store_f64(dv, 0.0)
    let f0: usize = lex + layout.PBRT_LEX_BUFFER
    let f1: usize = lex + layout.PBRT_LEX_LENGTH
    let f2: usize = lex + layout.PBRT_LEX_POSITION
    let hp: i32 = mem.load_i32(lex + layout.PBRT_LEX_HAS_PEEK)
    if hp == 0 {
        let buf: usize = mem.load_usize(f0)
        let len_value: i64 = mem.load_i64(f1)
        let pos0: i64 = mem.load_i64(f2)
        if buf == 0 {
            return 0.0 as f32
        }
        var p: i64 = pos0
        var exit_f_skip: i32 = 0
        var ch: u8 = 0
        loop {
            if p >= len_value {
                exit_f_skip = 0
                break
            }
            ch = mem.load_u8(buf + p as usize)
            let ws: bool = is_ws(ch)
            if ws {
                let p_ws: i64 = p + 1
                p = p_ws
                continue
            }
            if ch != 35 {
                exit_f_skip = 1
                break
            }
            var cpos: i64 = p
            var p_cm: i64 = 0
            loop {
                if cpos >= len_value {
                    p_cm = cpos
                    break
                }
                let cmc: u8 = mem.load_u8(buf + cpos as usize)
                let cpos1: i64 = cpos + 1
                if cmc == 10 {
                    p_cm = cpos1
                    break
                }
                cpos = cpos1
            }
            p = p_cm
        }
        if exit_f_skip == 0 {
            mem.store_i64(f2, p)
            return 0.0 as f32
        }
        let is_lb: bool = ch == 91
        let is_rb: bool = ch == 93
        let is_q: bool = ch == 34
        if !((is_lb || is_rb) || is_q) {
            let fr: rec.I64F32I32Result = lex_parse_f32_fast(buf, len_value, p, dv, ep_a)
            mem.store_i64(f2, fr.a)
            let fout: f32 = if fr.c != 0 { fr.b } else { 0.0 as f32 }
            return fout
        }
        mem.store_i64(f2, p)
    }
    lex_peek(lex)
    let s: usize = lex_str(lex)
    parse_scene_number(s, 0, val)
    lex_consume(lex)
    let v: f32 = mem.load_f32(val)
    return v
}

// O(1) first-char dispatch for type classification (all 16 PBRT parameter types)
fn classify_type(tstr: usize) -> i32 {
    let c0: u8 = mem.load_u8(tstr)
    match c0 as i8 {
        102 => {
            return 0
        }
        112 => {
            let ep3: i32 = ffi.lml_str_eq(tstr, mem.literal("point3"))
            if ep3 != 0 {
                return 5
            }
            let ep0: i32 = ffi.lml_str_eq(tstr, mem.literal("point"))
            if ep0 != 0 {
                return 5
            }
            let ep2: i32 = ffi.lml_str_eq(tstr, mem.literal("point2"))
            return if ep2 != 0 { 6 } else { 0 }
        }
        105 => {
            let ei: i32 = ffi.lml_str_eq(tstr, mem.literal("integer"))
            return (ei != 0) as i32
        }
        114 => {
            let er: i32 = ffi.lml_str_eq(tstr, mem.literal("rgb"))
            return if er != 0 { 4 } else { 0 }
        }
        115 => {
            let es0: i32 = ffi.lml_str_eq(tstr, mem.literal("string"))
            if es0 != 0 {
                return 3
            }
            let es1: i32 = ffi.lml_str_eq(tstr, mem.literal("spectrum"))
            return if es1 != 0 { 8 } else { 0 }
        }
        98 => {
            let eb0: i32 = ffi.lml_str_eq(tstr, mem.literal("bool"))
            if eb0 != 0 {
                return 2
            }
            let eb1: i32 = ffi.lml_str_eq(tstr, mem.literal("blackbody"))
            return if eb1 != 0 { 9 } else { 0 }
        }
        116 => {
            let et: i32 = ffi.lml_str_eq(tstr, mem.literal("texture"))
            return if et != 0 { 7 } else { 0 }
        }
        99 => {
            let ec: i32 = ffi.lml_str_eq(tstr, mem.literal("color"))
            return if ec != 0 { 4 } else { 0 }
        }
        118 => {
            let ev3: i32 = ffi.lml_str_eq(tstr, mem.literal("vector3"))
            if ev3 != 0 {
                return 5
            }
            let ev0: i32 = ffi.lml_str_eq(tstr, mem.literal("vector"))
            if ev0 != 0 {
                return 5
            }
            let ev2: i32 = ffi.lml_str_eq(tstr, mem.literal("vector2"))
            return if ev2 != 0 { 6 } else { 0 }
        }
        110 => {
            let en3: i32 = ffi.lml_str_eq(tstr, mem.literal("normal3"))
            if en3 != 0 {
                return 5
            }
            let en0: i32 = ffi.lml_str_eq(tstr, mem.literal("normal"))
            return if en0 != 0 { 5 } else { 0 }
        }
        _ => {
            return 0
        }
    }
}

fn push_f32_buf(arena: usize, arr_p: usize, cnt_p: usize, cap_p: usize, ovf_p: usize, v: f32) {
    let arr: usize = mem.load_usize(arr_p)
    let cnt: i32 = mem.load_i32(cnt_p)
    let cap: i32 = mem.load_i32(cap_p)
    var a: usize = 0
    if cnt >= cap {
        if cap >= 1073741823 {
            return
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 16 } else { cap << 1 }
        let ob: i64 = cnt as i64 * 4 as i64
        let narr: usize = buf_grow(arena, arr, ob, ncap as i64 * 4 as i64, ovf_p)
        if narr == 0 {
            return
        }
        mem.store_usize(arr_p, narr)
        mem.store_i32(cap_p, ncap)
        a = narr
    } else {
        a = arr
    }
    if a == 0 {
        return
    }
    mem.store_f32(a + cnt as i64 as usize * 4, v)
    mem.store_i32(cnt_p, cnt + 1)
}

fn push_i32_buf(arena: usize, arr_p: usize, cnt_p: usize, cap_p: usize, ovf_p: usize, v: i32) {
    let arr: usize = mem.load_usize(arr_p)
    let cnt: i32 = mem.load_i32(cnt_p)
    let cap: i32 = mem.load_i32(cap_p)
    var a: usize = 0
    if cnt >= cap {
        if cap >= 1073741823 {
            return
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 16 } else { cap << 1 }
        let ob: i64 = cnt as i64 << 2
        let narr: usize = buf_grow(arena, arr, ob, ncap as i64 << 2, ovf_p)
        if narr == 0 {
            return
        }
        mem.store_usize(arr_p, narr)
        mem.store_i32(cap_p, ncap)
        a = narr
    } else {
        a = arr
    }
    if a == 0 {
        return
    }
    mem.store_i32(a + cnt as i64 as usize * 4, v)
    mem.store_i32(cnt_p, cnt + 1)
}

fn pl_parse_impl(lex: usize, pl: usize, arena: usize) {
    let tbuf: usize = mem.stack(64, 1)
    let farr: usize = mem.stack(8, 8)
    let iarr: usize = mem.stack(8, 8)
    let vcnt: usize = mem.stack(4, 4)
    let vcap: usize = mem.stack(4, 4)
    let val_ovf: usize = mem.stack(4, 4)
    let pl_ovf: usize = mem.stack(4, 4)
    let fv_a: usize = mem.stack(4, 4)
    let dv_a: usize = mem.stack(8, 8)
    let iv_a: usize = mem.stack(8, 8)
    let end_p: usize = mem.stack(8, 8)
    let pl0: usize = pl + layout.PBRT_PARAM_LIST_PARAMS
    let pl1: usize = pl + layout.PBRT_PARAM_LIST_COUNT
    let pl2: usize = pl + layout.PBRT_PARAM_LIST_CAP
    mem.store_usize(pl0, 0)
    mem.store_i32(pl1, 0)
    mem.store_i32(pl2, 0)
    mem.store_i32(pl_ovf, -1)
    let lf0: usize = lex + layout.PBRT_LEX_BUFFER
    let lf1: usize = lex + layout.PBRT_LEX_LENGTH
    let lf2: usize = lex + layout.PBRT_LEX_POSITION
    var exit_param_loop: i32 = 0
    var pname: usize = 0
    loop {
        let tk: i32 = lex_peek(lex)
        if tk != 2 {
            exit_param_loop = 0
            break
        }
        let raw: usize = lex_str(lex)
        var li: i64 = 0
        var si: i64 = 0
        var ti: i64 = 0
        loop {
            let lc: u8 = mem.load_u8(raw + li as usize)
            let l_ws: bool = is_ws(lc)
            if l_ws {
                let li1: i64 = li + 1
                li = li1
                continue
            }
            si = li
            ti = 0
            break
        }
        loop {
            let sc: u8 = mem.load_u8(raw + si as usize)
            let s_end: bool = sc == 0
            let s_ws: bool = is_ws(sc)
            if s_end || s_ws {
                break
            }
            var ti1: i64 = 0
            if ti < 62 {
                mem.store_u8(tbuf + ti as usize, sc)
                let ti_p1: i64 = ti + 1
                ti1 = ti_p1
            } else {
                ti1 = ti
            }
            let si1: i64 = si + 1
            si = si1
            ti = ti1
        }
        mem.store_u8(tbuf + ti as usize, 0)
        var ni: i64 = si
        var np: usize = 0
        loop {
            np = raw + ni as usize
            let nc: u8 = mem.load_u8(np)
            let n_ws: bool = is_ws(nc)
            if !n_ws {
                break
            }
            let ni1: i64 = ni + 1
            ni = ni1
        }
        pname = pl_arena_dup(arena, np)
        let tkind: i32 = classify_type(tbuf)
        lex_consume(lex)
        let cur_p: usize = mem.load_usize(pl0)
        let pcnt: i32 = mem.load_i32(pl1)
        let pcap: i32 = mem.load_i32(pl2)
        var parr: usize = 0
        if pcnt >= pcap {
            if pcap >= 1073741823 {
                exit_param_loop = 1
                break
            }
            let pz: bool = pcap <= 0
            let npcap: i32 = if pz { 8 } else { pcap << 1 }
            let psz: i64 = layout.PBRT_PARAM_SIZE as i64
            let opb: i64 = pcnt as i64 * psz
            let narr_p: usize = buf_grow(arena, cur_p, opb, npcap as i64 * psz, pl_ovf)
            if narr_p == 0 {
                exit_param_loop = 1
                break
            }
            mem.store_usize(pl0, narr_p)
            mem.store_i32(pl2, npcap)
            parr = narr_p
        } else {
            parr = cur_p
        }
        mem.store_i32(pl1, pcnt + 1)
        let slot: usize = parr + pcnt as i64 as usize * layout.PBRT_PARAM_SIZE
        let sf2: usize = slot + layout.PBRT_PARAM_COUNT
        let sf3: usize = slot + layout.PBRT_PARAM_FVALS
        let sf4: usize = slot + layout.PBRT_PARAM_IVALS
        let sf5: usize = slot + layout.PBRT_PARAM_SVAL
        let sf6: usize = slot + layout.PBRT_PARAM_STR2
        mem.store_i32(slot + layout.PBRT_PARAM_TYPE_KIND, tkind)
        mem.store_usize(slot + layout.PBRT_PARAM_NAME, pname)
        mem.store_i32(sf2, 0)
        mem.store_usize(sf3, 0)
        mem.store_usize(sf4, 0)
        mem.store_usize(sf5, 0)
        mem.store_usize(sf6, 0)
        mem.store_usize(farr, 0)
        mem.store_usize(iarr, 0)
        mem.store_i32(vcnt, 0)
        mem.store_i32(vcap, 0)
        mem.store_i32(val_ovf, -1)
        let vk0: i32 = lex_peek(lex)
        if vk0 == 3 {
            var visit_arr_loop: bool = false
            lex_consume(lex)
            var fb: usize = 0
            var fl: i64 = 0
            var fp0: i64 = 0
            var fp: i64 = 0
            var fa: usize = 0
            var fc: i32 = 0
            var fk: i32 = 0
            var exit_aff_skip: i32 = 0
            var fch: u8 = 0
            var fws: bool = false
            var fp_ws: i64 = 0
            var fcm: i64 = 0
            var fp_cm: i64 = 0
            var fcmc: u8 = 0
            var fcm1: i64 = 0
            var fis_lb: bool = false
            var aff_r: rec.I64F32I32Result = rec.zero_i64_f32_i32_result()
            var fep: i64 = 0
            var ffv: f32 = 0.0
            var fc1_f: i32 = 0
            var fa_n: usize = 0
            var fc_n: i32 = 0
            var fk_n: i32 = 0
            var fk_z: bool = false
            var nfk: i32 = 0
            var fc_o64: i64 = 0
            var f_ob: i64 = 0
            var nfa: usize = 0
            var fc1_g: i32 = 0
            match tkind {
                0 => {
                    fb = mem.load_usize(lf0)
                    fl = mem.load_i64(lf1)
                    fp0 = mem.load_i64(lf2)
                    if fb != 0 {
                        fp = fp0
                        fa = 0
                        fc = 0
                        fk = 0
                        loop {
                            if fp >= fl {
                                exit_aff_skip = 0
                                break
                            }
                            fch = mem.load_u8(fb + fp as usize)
                            fws = is_ws(fch)
                            if fws {
                                fp_ws = fp + 1
                                fp = fp_ws
                                continue
                            }
                            if fch == 35 {
                                fcm = fp
                                loop {
                                    if fcm >= fl {
                                        fp_cm = fcm
                                        break
                                    }
                                    fcmc = mem.load_u8(fb + fcm as usize)
                                    fcm1 = fcm + 1
                                    if fcmc == 10 {
                                        fp_cm = fcm1
                                        break
                                    }
                                    fcm = fcm1
                                }
                                fp = fp_cm
                                continue
                            }
                            if fch == 93 {
                                exit_aff_skip = 1
                                break
                            }
                            fis_lb = fch == 91
                            if fis_lb || (fch == 34) {
                                exit_aff_skip = 2
                                break
                            }
                            aff_r = lex_parse_f32_fast(fb, fl, fp, dv_a, end_p)
                            fep = aff_r.a
                            ffv = aff_r.b
                            if aff_r.c != 0 {
                                if fc < fk {
                                    mem.store_f32(fa + fc as i64 as usize * 4, ffv)
                                    fc1_f = fc + 1
                                    fa_n = fa
                                    fc_n = fc1_f
                                    fk_n = fk
                                } else {
                                    if fk >= 1073741823 {
                                        fa_n = fa
                                        fc_n = fc
                                        fk_n = fk
                                    } else {
                                        fk_z = fk <= 0
                                        nfk = if fk_z { 16 } else { fk << 1 }
                                        fc_o64 = fc as i64
                                        f_ob = fc_o64 * 4 as i64
                                        nfa = buf_grow(arena, fa, f_ob, nfk as i64 * 4 as i64, val_ovf)
                                        if nfa == 0 {
                                            fa_n = fa
                                            fc_n = fc
                                            fk_n = fk
                                        } else {
                                            mem.store_f32(nfa + fc_o64 as usize * 4, ffv)
                                            fc1_g = fc + 1
                                            fa_n = nfa
                                            fc_n = fc1_g
                                            fk_n = nfk
                                        }
                                    }
                                }
                            } else {
                                fa_n = fa
                                fc_n = fc
                                fk_n = fk
                            }
                            fp = fep
                            fa = fa_n
                            fc = fc_n
                            fk = fk_n
                        }
                        match exit_aff_skip {
                            0 => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            1 => {
                                mem.store_i64(lf2, fp + 1)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            _ => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                4 => {
                    fb = mem.load_usize(lf0)
                    fl = mem.load_i64(lf1)
                    fp0 = mem.load_i64(lf2)
                    if fb != 0 {
                        fp = fp0
                        fa = 0
                        fc = 0
                        fk = 0
                        loop {
                            if fp >= fl {
                                exit_aff_skip = 0
                                break
                            }
                            fch = mem.load_u8(fb + fp as usize)
                            fws = is_ws(fch)
                            if fws {
                                fp_ws = fp + 1
                                fp = fp_ws
                                continue
                            }
                            if fch == 35 {
                                fcm = fp
                                loop {
                                    if fcm >= fl {
                                        fp_cm = fcm
                                        break
                                    }
                                    fcmc = mem.load_u8(fb + fcm as usize)
                                    fcm1 = fcm + 1
                                    if fcmc == 10 {
                                        fp_cm = fcm1
                                        break
                                    }
                                    fcm = fcm1
                                }
                                fp = fp_cm
                                continue
                            }
                            if fch == 93 {
                                exit_aff_skip = 1
                                break
                            }
                            fis_lb = fch == 91
                            if fis_lb || (fch == 34) {
                                exit_aff_skip = 2
                                break
                            }
                            aff_r = lex_parse_f32_fast(fb, fl, fp, dv_a, end_p)
                            fep = aff_r.a
                            ffv = aff_r.b
                            if aff_r.c != 0 {
                                if fc < fk {
                                    mem.store_f32(fa + fc as i64 as usize * 4, ffv)
                                    fc1_f = fc + 1
                                    fa_n = fa
                                    fc_n = fc1_f
                                    fk_n = fk
                                } else {
                                    if fk >= 1073741823 {
                                        fa_n = fa
                                        fc_n = fc
                                        fk_n = fk
                                    } else {
                                        fk_z = fk <= 0
                                        nfk = if fk_z { 16 } else { fk << 1 }
                                        fc_o64 = fc as i64
                                        f_ob = fc_o64 * 4 as i64
                                        nfa = buf_grow(arena, fa, f_ob, nfk as i64 * 4 as i64, val_ovf)
                                        if nfa == 0 {
                                            fa_n = fa
                                            fc_n = fc
                                            fk_n = fk
                                        } else {
                                            mem.store_f32(nfa + fc_o64 as usize * 4, ffv)
                                            fc1_g = fc + 1
                                            fa_n = nfa
                                            fc_n = fc1_g
                                            fk_n = nfk
                                        }
                                    }
                                }
                            } else {
                                fa_n = fa
                                fc_n = fc
                                fk_n = fk
                            }
                            fp = fep
                            fa = fa_n
                            fc = fc_n
                            fk = fk_n
                        }
                        match exit_aff_skip {
                            0 => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            1 => {
                                mem.store_i64(lf2, fp + 1)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            _ => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                5 => {
                    fb = mem.load_usize(lf0)
                    fl = mem.load_i64(lf1)
                    fp0 = mem.load_i64(lf2)
                    if fb != 0 {
                        fp = fp0
                        fa = 0
                        fc = 0
                        fk = 0
                        loop {
                            if fp >= fl {
                                exit_aff_skip = 0
                                break
                            }
                            fch = mem.load_u8(fb + fp as usize)
                            fws = is_ws(fch)
                            if fws {
                                fp_ws = fp + 1
                                fp = fp_ws
                                continue
                            }
                            if fch == 35 {
                                fcm = fp
                                loop {
                                    if fcm >= fl {
                                        fp_cm = fcm
                                        break
                                    }
                                    fcmc = mem.load_u8(fb + fcm as usize)
                                    fcm1 = fcm + 1
                                    if fcmc == 10 {
                                        fp_cm = fcm1
                                        break
                                    }
                                    fcm = fcm1
                                }
                                fp = fp_cm
                                continue
                            }
                            if fch == 93 {
                                exit_aff_skip = 1
                                break
                            }
                            fis_lb = fch == 91
                            if fis_lb || (fch == 34) {
                                exit_aff_skip = 2
                                break
                            }
                            aff_r = lex_parse_f32_fast(fb, fl, fp, dv_a, end_p)
                            fep = aff_r.a
                            ffv = aff_r.b
                            if aff_r.c != 0 {
                                if fc < fk {
                                    mem.store_f32(fa + fc as i64 as usize * 4, ffv)
                                    fc1_f = fc + 1
                                    fa_n = fa
                                    fc_n = fc1_f
                                    fk_n = fk
                                } else {
                                    if fk >= 1073741823 {
                                        fa_n = fa
                                        fc_n = fc
                                        fk_n = fk
                                    } else {
                                        fk_z = fk <= 0
                                        nfk = if fk_z { 16 } else { fk << 1 }
                                        fc_o64 = fc as i64
                                        f_ob = fc_o64 * 4 as i64
                                        nfa = buf_grow(arena, fa, f_ob, nfk as i64 * 4 as i64, val_ovf)
                                        if nfa == 0 {
                                            fa_n = fa
                                            fc_n = fc
                                            fk_n = fk
                                        } else {
                                            mem.store_f32(nfa + fc_o64 as usize * 4, ffv)
                                            fc1_g = fc + 1
                                            fa_n = nfa
                                            fc_n = fc1_g
                                            fk_n = nfk
                                        }
                                    }
                                }
                            } else {
                                fa_n = fa
                                fc_n = fc
                                fk_n = fk
                            }
                            fp = fep
                            fa = fa_n
                            fc = fc_n
                            fk = fk_n
                        }
                        match exit_aff_skip {
                            0 => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            1 => {
                                mem.store_i64(lf2, fp + 1)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            _ => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                6 => {
                    fb = mem.load_usize(lf0)
                    fl = mem.load_i64(lf1)
                    fp0 = mem.load_i64(lf2)
                    if fb != 0 {
                        fp = fp0
                        fa = 0
                        fc = 0
                        fk = 0
                        loop {
                            if fp >= fl {
                                exit_aff_skip = 0
                                break
                            }
                            fch = mem.load_u8(fb + fp as usize)
                            fws = is_ws(fch)
                            if fws {
                                fp_ws = fp + 1
                                fp = fp_ws
                                continue
                            }
                            if fch == 35 {
                                fcm = fp
                                loop {
                                    if fcm >= fl {
                                        fp_cm = fcm
                                        break
                                    }
                                    fcmc = mem.load_u8(fb + fcm as usize)
                                    fcm1 = fcm + 1
                                    if fcmc == 10 {
                                        fp_cm = fcm1
                                        break
                                    }
                                    fcm = fcm1
                                }
                                fp = fp_cm
                                continue
                            }
                            if fch == 93 {
                                exit_aff_skip = 1
                                break
                            }
                            fis_lb = fch == 91
                            if fis_lb || (fch == 34) {
                                exit_aff_skip = 2
                                break
                            }
                            aff_r = lex_parse_f32_fast(fb, fl, fp, dv_a, end_p)
                            fep = aff_r.a
                            ffv = aff_r.b
                            if aff_r.c != 0 {
                                if fc < fk {
                                    mem.store_f32(fa + fc as i64 as usize * 4, ffv)
                                    fc1_f = fc + 1
                                    fa_n = fa
                                    fc_n = fc1_f
                                    fk_n = fk
                                } else {
                                    if fk >= 1073741823 {
                                        fa_n = fa
                                        fc_n = fc
                                        fk_n = fk
                                    } else {
                                        fk_z = fk <= 0
                                        nfk = if fk_z { 16 } else { fk << 1 }
                                        fc_o64 = fc as i64
                                        f_ob = fc_o64 * 4 as i64
                                        nfa = buf_grow(arena, fa, f_ob, nfk as i64 * 4 as i64, val_ovf)
                                        if nfa == 0 {
                                            fa_n = fa
                                            fc_n = fc
                                            fk_n = fk
                                        } else {
                                            mem.store_f32(nfa + fc_o64 as usize * 4, ffv)
                                            fc1_g = fc + 1
                                            fa_n = nfa
                                            fc_n = fc1_g
                                            fk_n = nfk
                                        }
                                    }
                                }
                            } else {
                                fa_n = fa
                                fc_n = fc
                                fk_n = fk
                            }
                            fp = fep
                            fa = fa_n
                            fc = fc_n
                            fk = fk_n
                        }
                        match exit_aff_skip {
                            0 => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            1 => {
                                mem.store_i64(lf2, fp + 1)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            _ => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                9 => {
                    fb = mem.load_usize(lf0)
                    fl = mem.load_i64(lf1)
                    fp0 = mem.load_i64(lf2)
                    if fb != 0 {
                        fp = fp0
                        fa = 0
                        fc = 0
                        fk = 0
                        loop {
                            if fp >= fl {
                                exit_aff_skip = 0
                                break
                            }
                            fch = mem.load_u8(fb + fp as usize)
                            fws = is_ws(fch)
                            if fws {
                                fp_ws = fp + 1
                                fp = fp_ws
                                continue
                            }
                            if fch == 35 {
                                fcm = fp
                                loop {
                                    if fcm >= fl {
                                        fp_cm = fcm
                                        break
                                    }
                                    fcmc = mem.load_u8(fb + fcm as usize)
                                    fcm1 = fcm + 1
                                    if fcmc == 10 {
                                        fp_cm = fcm1
                                        break
                                    }
                                    fcm = fcm1
                                }
                                fp = fp_cm
                                continue
                            }
                            if fch == 93 {
                                exit_aff_skip = 1
                                break
                            }
                            fis_lb = fch == 91
                            if fis_lb || (fch == 34) {
                                exit_aff_skip = 2
                                break
                            }
                            aff_r = lex_parse_f32_fast(fb, fl, fp, dv_a, end_p)
                            fep = aff_r.a
                            ffv = aff_r.b
                            if aff_r.c != 0 {
                                if fc < fk {
                                    mem.store_f32(fa + fc as i64 as usize * 4, ffv)
                                    fc1_f = fc + 1
                                    fa_n = fa
                                    fc_n = fc1_f
                                    fk_n = fk
                                } else {
                                    if fk >= 1073741823 {
                                        fa_n = fa
                                        fc_n = fc
                                        fk_n = fk
                                    } else {
                                        fk_z = fk <= 0
                                        nfk = if fk_z { 16 } else { fk << 1 }
                                        fc_o64 = fc as i64
                                        f_ob = fc_o64 * 4 as i64
                                        nfa = buf_grow(arena, fa, f_ob, nfk as i64 * 4 as i64, val_ovf)
                                        if nfa == 0 {
                                            fa_n = fa
                                            fc_n = fc
                                            fk_n = fk
                                        } else {
                                            mem.store_f32(nfa + fc_o64 as usize * 4, ffv)
                                            fc1_g = fc + 1
                                            fa_n = nfa
                                            fc_n = fc1_g
                                            fk_n = nfk
                                        }
                                    }
                                }
                            } else {
                                fa_n = fa
                                fc_n = fc
                                fk_n = fk
                            }
                            fp = fep
                            fa = fa_n
                            fc = fc_n
                            fk = fk_n
                        }
                        match exit_aff_skip {
                            0 => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            1 => {
                                mem.store_i64(lf2, fp + 1)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                            }
                            _ => {
                                mem.store_i64(lf2, fp)
                                mem.store_usize(farr, fa)
                                mem.store_i32(vcnt, fc)
                                mem.store_i32(vcap, fk)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                1 => {
                    let ib: usize = mem.load_usize(lf0)
                    let il: i64 = mem.load_i64(lf1)
                    let ip0: i64 = mem.load_i64(lf2)
                    if ib != 0 {
                        var ip: i64 = ip0
                        var ia: usize = 0
                        var ic: i32 = 0
                        var ik: i32 = 0
                        var exit_aif_skip: i32 = 0
                        loop {
                            if ip >= il {
                                exit_aif_skip = 0
                                break
                            }
                            let ich: u8 = mem.load_u8(ib + ip as usize)
                            let iws: bool = is_ws(ich)
                            if iws {
                                let ip_ws: i64 = ip + 1
                                ip = ip_ws
                                continue
                            }
                            if ich == 35 {
                                var icm: i64 = ip
                                var ip_cm: i64 = 0
                                loop {
                                    if icm >= il {
                                        ip_cm = icm
                                        break
                                    }
                                    let icmc: u8 = mem.load_u8(ib + icm as usize)
                                    let icm1: i64 = icm + 1
                                    if icmc == 10 {
                                        ip_cm = icm1
                                        break
                                    }
                                    icm = icm1
                                }
                                ip = ip_cm
                                continue
                            }
                            if ich == 93 {
                                exit_aif_skip = 1
                                break
                            }
                            let iis_lb: bool = ich == 91
                            if iis_lb || (ich == 34) {
                                exit_aif_skip = 2
                                break
                            }
                            let aif_r: rec.I64I32I32Result = lex_parse_i32_fast(ib, il, ip, iv_a, end_p)
                            let iep: i64 = aif_r.a
                            let iiv: i32 = aif_r.b
                            var ia_n: usize = 0
                            var ic_n: i32 = 0
                            var ik_n: i32 = 0
                            if aif_r.c != 0 {
                                if ic < ik {
                                    mem.store_i32(ia + ic as i64 as usize * 4, iiv)
                                    let ic1_f: i32 = ic + 1
                                    ia_n = ia
                                    ic_n = ic1_f
                                    ik_n = ik
                                } else {
                                    if ik >= 1073741823 {
                                        ia_n = ia
                                        ic_n = ic
                                        ik_n = ik
                                    } else {
                                        let ik_z: bool = ik <= 0
                                        let nik: i32 = if ik_z { 16 } else { ik << 1 }
                                        let ic_o64: i64 = ic as i64
                                        let i_ob: i64 = ic_o64 << 2
                                        let nia: usize = buf_grow(arena, ia, i_ob, nik as i64 << 2, val_ovf)
                                        if nia == 0 {
                                            ia_n = ia
                                            ic_n = ic
                                            ik_n = ik
                                        } else {
                                            mem.store_i32(nia + ic_o64 as usize * 4, iiv)
                                            let ic1_g: i32 = ic + 1
                                            ia_n = nia
                                            ic_n = ic1_g
                                            ik_n = nik
                                        }
                                    }
                                }
                            } else {
                                ia_n = ia
                                ic_n = ic
                                ik_n = ik
                            }
                            ip = iep
                            ia = ia_n
                            ic = ic_n
                            ik = ik_n
                        }
                        match exit_aif_skip {
                            0 => {
                                mem.store_i64(lf2, ip)
                                mem.store_usize(iarr, ia)
                                mem.store_i32(vcnt, ic)
                                mem.store_i32(vcap, ik)
                            }
                            1 => {
                                mem.store_i64(lf2, ip + 1)
                                mem.store_usize(iarr, ia)
                                mem.store_i32(vcnt, ic)
                                mem.store_i32(vcap, ik)
                            }
                            _ => {
                                mem.store_i64(lf2, ip)
                                mem.store_usize(iarr, ia)
                                mem.store_i32(vcnt, ic)
                                mem.store_i32(vcap, ik)
                                visit_arr_loop = true
                            }
                        }
                    }
                }
                _ => {
                    visit_arr_loop = true
                }
            }
            if visit_arr_loop {
                var a_end: bool = false
                loop {
                    let ak: i32 = lex_peek(lex)
                    let a_eof: bool = ak == 0
                    a_end = ak == 4
                    if a_eof || a_end {
                        break
                    }
                    let as_value: usize = lex_str(lex)
                    let a_is_str: bool = ak == 2
                    let a_is_num: bool = ak == 1
                    let is_bool_t: bool = tkind == 2
                    let is_str_t: bool = tkind == 3
                    let is_tex_t: bool = tkind == 7
                    let is_spec_t: bool = tkind == 8
                    let is_int_t: bool = tkind == 1
                    let is_st_kind: bool = is_str_t || is_tex_t
                    if is_bool_t {
                        if a_is_num || a_is_str {
                            var visit_ai_bool_push: bool = false
                            let bt: i32 = ffi.lml_str_eq(as_value, mem.literal("true"))
                            var bv_p: i32 = 0
                            if bt != 0 {
                                bv_p = 1
                                visit_ai_bool_push = true
                            } else {
                                let bf: i32 = ffi.lml_str_eq(as_value, mem.literal("false"))
                                if bf != 0 {
                                    bv_p = 0
                                    visit_ai_bool_push = true
                                }
                            }
                            if visit_ai_bool_push {
                                push_i32_buf(arena, iarr, vcnt, vcap, val_ovf, bv_p)
                            }
                        }
                    } else {
                        var visit_ai_str: bool = false
                        if is_st_kind {
                            if a_is_str {
                                visit_ai_str = true
                            }
                        } else {
                            var visit_ai_flt: bool = false
                            if is_spec_t {
                                if a_is_str {
                                    let cur_fa: usize = mem.load_usize(farr)
                                    if cur_fa == 0 {
                                        visit_ai_str = true
                                    }
                                } else {
                                    let cur_sp_s: usize = mem.load_usize(sf5)
                                    if a_is_num && (cur_sp_s == 0) {
                                        visit_ai_flt = true
                                    }
                                }
                            } else {
                                if is_int_t {
                                    if a_is_num {
                                        mem.store_i64(iv_a, 0)
                                        mem.store_usize(end_p, 0)
                                        let oki: i32 = ffi.lml_parse_i64(as_value, end_p, iv_a)
                                        if oki != 0 {
                                            let ep_i: usize = mem.load_usize(end_p)
                                            let ec_i: u8 = mem.load_u8(ep_i)
                                            if ec_i == 0 {
                                                let iv64: i64 = mem.load_i64(iv_a)
                                                let ai_ge: bool = iv64 >= -2147483648
                                                if ai_ge && (iv64 <= 2147483647) {
                                                    push_i32_buf(arena, iarr, vcnt, vcap, val_ovf, iv64 as i32)
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    if a_is_num {
                                        visit_ai_flt = true
                                    }
                                }
                            }
                            if visit_ai_flt {
                                mem.store_f32(fv_a, 0.0 as f32)
                                mem.store_usize(end_p, 0)
                                let okf: i32 = parse_scene_number(as_value, end_p, fv_a)
                                if okf != 0 {
                                    let ep_f: usize = mem.load_usize(end_p)
                                    let ec_f: u8 = mem.load_u8(ep_f)
                                    if ec_f == 0 {
                                        let fv: f32 = mem.load_f32(fv_a)
                                        push_f32_buf(arena, farr, vcnt, vcap, val_ovf, fv)
                                    }
                                }
                            }
                        }
                        if visit_ai_str {
                            let cur_s: usize = mem.load_usize(sf5)
                            if cur_s == 0 {
                                let ds: usize = pl_arena_dup(arena, as_value)
                                mem.store_usize(sf5, ds)
                                let vc_s: i32 = mem.load_i32(vcnt)
                                mem.store_i32(vcnt, vc_s + 1)
                            } else {
                                let cur_s2: usize = mem.load_usize(sf6)
                                if cur_s2 == 0 {
                                    let ds2: usize = pl_arena_dup(arena, as_value)
                                    mem.store_usize(sf6, ds2)
                                    let vc_s2: i32 = mem.load_i32(vcnt)
                                    mem.store_i32(vcnt, vc_s2 + 1)
                                }
                            }
                        }
                    }
                    lex_consume(lex)
                }
                if a_end {
                    lex_consume(lex)
                }
            }
        } else {
            let sk: i32 = lex_peek(lex)
            if sk != 0 {
                let ss: usize = lex_str(lex)
                let s_is_q: bool = sk == 2
                let s_is_n: bool = sk == 1
                let sv_bool: bool = tkind == 2
                let sv_int: bool = tkind == 1
                let sv_st0: bool = tkind == 3
                let sv_st: bool = sv_st0 || (tkind == 7)
                let sv_spec: bool = tkind == 8
                if sv_bool {
                    if s_is_n || s_is_q {
                        var visit_sv_do_b_push: bool = false
                        let sbt: i32 = ffi.lml_str_eq(ss, mem.literal("true"))
                        var sbv_p: i32 = 0
                        if sbt != 0 {
                            sbv_p = 1
                            visit_sv_do_b_push = true
                        } else {
                            let sbf: i32 = ffi.lml_str_eq(ss, mem.literal("false"))
                            if sbf != 0 {
                                sbv_p = 0
                                visit_sv_do_b_push = true
                            }
                        }
                        if visit_sv_do_b_push {
                            push_i32_buf(arena, iarr, vcnt, vcap, val_ovf, sbv_p)
                        }
                    }
                } else {
                    var visit_sv_do_s: bool = false
                    if sv_st {
                        if s_is_q {
                            visit_sv_do_s = true
                        }
                    } else {
                        var visit_sv_do_f_chk: bool = false
                        if sv_spec {
                            if s_is_q {
                                visit_sv_do_s = true
                            } else {
                                visit_sv_do_f_chk = true
                            }
                        } else {
                            if sv_int {
                                if s_is_n {
                                    mem.store_i64(iv_a, 0)
                                    mem.store_usize(end_p, 0)
                                    let soki: i32 = ffi.lml_parse_i64(ss, end_p, iv_a)
                                    if soki != 0 {
                                        let sep_i: usize = mem.load_usize(end_p)
                                        let sec_i: u8 = mem.load_u8(sep_i)
                                        if sec_i == 0 {
                                            let siv64: i64 = mem.load_i64(iv_a)
                                            let sv_ge: bool = siv64 >= -2147483648
                                            if sv_ge && (siv64 <= 2147483647) {
                                                push_i32_buf(arena, iarr, vcnt, vcap, val_ovf, siv64 as i32)
                                            }
                                        }
                                    }
                                }
                            } else {
                                visit_sv_do_f_chk = true
                            }
                        }
                        if visit_sv_do_f_chk {
                            if s_is_n {
                                mem.store_f32(fv_a, 0.0 as f32)
                                mem.store_usize(end_p, 0)
                                let sokf: i32 = parse_scene_number(ss, end_p, fv_a)
                                if sokf != 0 {
                                    let sep_f: usize = mem.load_usize(end_p)
                                    let sec_f: u8 = mem.load_u8(sep_f)
                                    if sec_f == 0 {
                                        let sfv: f32 = mem.load_f32(fv_a)
                                        push_f32_buf(arena, farr, vcnt, vcap, val_ovf, sfv)
                                    }
                                }
                            }
                        }
                    }
                    if visit_sv_do_s {
                        let sds: usize = pl_arena_dup(arena, ss)
                        mem.store_usize(sf5, sds)
                        mem.store_i32(vcnt, 1)
                    }
                }
                lex_consume(lex)
            }
        }
        let fcnt: i32 = mem.load_i32(vcnt)
        let ff: usize = mem.load_usize(farr)
        let fi: usize = mem.load_usize(iarr)
        mem.store_i32(sf2, fcnt)
        mem.store_usize(sf3, ff)
        mem.store_usize(sf4, fi)
    }
    if exit_param_loop == 0 {
        return
    }
    if arena != 0 {
        return
    }
    ffi.lml_free(pname)
}

pub fn pl_parse(lex: usize, pl: usize) {
    pl_parse_impl(lex, pl, 0)
}

pub fn pl_parse_arena(lex: usize, pl: usize, arena: usize) {
    pl_parse_impl(lex, pl, arena)
}

// Reuse the scene number parser and the parameter arena. Publish only
// complete, strictly increasing wavelength/value pairs.
pub fn pl_read_spectrum(param: usize, arena: usize, buf: usize, len: i64) {
    let lex = mem.stack(layout.PBRT_LEX_SIZE, 8)
    lex_init(lex, buf, len)
    read_spectrum_pairs(param, arena, lex)
    lex_free(lex)
}

fn read_spectrum_pairs(param: usize, arena: usize, lex: usize) {
    let end = mem.stack(8, 8)
    var n: i32 = 0
    while lex_peek(lex) == 1 {
        lex_consume(lex)
        n = n + 1
        if n == 2147483647 {
            return
        }
    }
    if lex_peek(lex) != 0 || n < 2 || (n & 1) != 0 {
        return
    }
    let pairs = arena_alloc_once(arena, n as i64 * 4)
    if pairs == 0 {
        return
    }
    mem.store_i64(lex + layout.PBRT_LEX_POSITION, 0)
    lex_consume(lex)
    var i: i32 = 0
    while i < n {
        let dst = pairs + i as usize * 4
        if lex_peek(lex) != 1 || parse_scene_number(lex_str(lex), end, dst) == 0 {
            return
        }
        if mem.load_u8(mem.load_usize(end)) != 0 {
            return
        }
        if i != 0 && (i & 1) == 0 && !(mem.load_f32(dst) > mem.load_f32(dst - 8)) {
            return
        }
        lex_consume(lex)
        i = i + 1
    }
    mem.store_i32(param + layout.PBRT_PARAM_COUNT, n)
    mem.store_usize(param + layout.PBRT_PARAM_FVALS, pairs)
    mem.store_usize(param + layout.PBRT_PARAM_SVAL, 0)
}

pub fn pl_free(pl: usize) {
    let pl0: usize = pl + layout.PBRT_PARAM_LIST_PARAMS
    let pl1: usize = pl + layout.PBRT_PARAM_LIST_COUNT
    let arr: usize = mem.load_usize(pl0)
    let cnt: i32 = mem.load_i32(pl1)
    if arr != 0 {
        var i: i32 = 0
        while !(i >= cnt) {
            let p: usize = arr + i as i64 as usize * layout.PBRT_PARAM_SIZE
            let v1: usize = mem.load_usize(p + layout.PBRT_PARAM_NAME)
            let v3: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
            let v4: usize = mem.load_usize(p + layout.PBRT_PARAM_IVALS)
            let v5: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
            let v6: usize = mem.load_usize(p + layout.PBRT_PARAM_STR2)
            ffi.lml_free(v1)
            ffi.lml_free(v3)
            ffi.lml_free(v4)
            ffi.lml_free(v5)
            ffi.lml_free(v6)
            let i1: i32 = i + 1
            i = i1
        }
    }
    ffi.lml_free(arr)
    mem.store_usize(pl0, 0)
    mem.store_i32(pl1, 0)
}

pub fn pl_find(pl: usize, name: usize) -> usize {
    let arr: usize = mem.load_usize(pl + layout.PBRT_PARAM_LIST_PARAMS)
    let cnt: i32 = mem.load_i32(pl + layout.PBRT_PARAM_LIST_COUNT)
    let bad_a: bool = arr == 0
    if bad_a || (name == 0) {
        return 0
    }
    let n0: u8 = mem.load_u8(name)
    let start_i: i32 = cnt - 1
    var i: i32 = start_i
    var exit_loop: i32 = 0
    var p: usize = 0
    loop {
        if i < 0 {
            exit_loop = 0
            break
        }
        p = arr + i as i64 as usize * layout.PBRT_PARAM_SIZE
        let pn: usize = mem.load_usize(p + layout.PBRT_PARAM_NAME)
        if pn != 0 {
            let p0: u8 = mem.load_u8(pn)
            if p0 == n0 {
                let eq: i32 = ffi.lml_str_eq(pn, name)
                if eq != 0 {
                    exit_loop = 1
                    break
                }
            }
        }
        let i1: i32 = i - 1
        i = i1
    }
    return if exit_loop == 0 { 0 } else { p }
}

// Validated float-array accessor: verifies float-compatible type_kind, fvals .= null, count > 0.
pub fn pl_get_floats(pl: usize, name: usize, out_count: usize) -> usize {
    let has_oc: bool = out_count != 0
    if has_oc {
        mem.store_i32(out_count, 0)
    }
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return 0
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let k0: bool = k == 0
    let k4: bool = k == 4
    let k5: bool = k == 5
    let k6: bool = k == 6
    let k8: bool = k == 8
    let k9: bool = k == 9
    let o04: bool = k0 || k4
    let o56: bool = k5 || k6
    let o89: bool = k8 || k9
    if !((o04 || o56) || o89) {
        return 0
    }
    let cnt: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let farr: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
    let ok_f: bool = farr != 0
    if !(ok_f && (cnt > 0)) {
        return 0
    }
    if !has_oc {
        return farr
    }
    mem.store_i32(out_count, cnt)
    return farr
}

// Validated int-array accessor: verifies int/bool type_kind, ivals .= null, count > 0.
pub fn pl_get_ints(pl: usize, name: usize, out_count: usize) -> usize {
    let has_oc: bool = out_count != 0
    if has_oc {
        mem.store_i32(out_count, 0)
    }
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return 0
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let k1: bool = k == 1
    if !(k1 || (k == 2)) {
        return 0
    }
    let cnt: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let iarr: usize = mem.load_usize(p + layout.PBRT_PARAM_IVALS)
    let ok_i: bool = iarr != 0
    if !(ok_i && (cnt > 0)) {
        return 0
    }
    if !has_oc {
        return iarr
    }
    mem.store_i32(out_count, cnt)
    return iarr
}

pub fn pl_get_float(pl: usize, name: usize, def: f32) -> f32 {
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return def
    }
    let kf: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let is_sf0: bool = kf == 3
    if is_sf0 || (kf == 7) {
        return def
    }
    if kf == 8 {
        let sp_s: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
        if sp_s != 0 {
            mem.store_i32(nf, 0)
            mem.store_i32(norm, 0)
            let pairs: usize = spectrum_data.find_named_spectrum(sp_s, nf, norm)
            let nf_v: i32 = mem.load_i32(nf)
            let ok_np: bool = pairs != 0
            if !(ok_np && (nf_v >= 2)) {
                return def
            }
            let y_nm: f32 = spectrum.spectrum_pairs_to_y(pairs, nf_v)
            return y_nm
        }
        let sp_c: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
        let sp_f: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
        let ok_spf: bool = sp_f != 0
        if ok_spf && (sp_c >= 2) {
            let y_pr: f32 = spectrum.spectrum_pairs_to_y(sp_f, sp_c)
            return y_pr
        }
    }
    let cnt: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let farr: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
    let iarr: usize = mem.load_usize(p + layout.PBRT_PARAM_IVALS)
    let okf: bool = farr != 0
    let has: bool = cnt > 0
    if okf && has {
        let v: f32 = mem.load_f32(farr)
        return v
    }
    if !((iarr != 0) && has) {
        return def
    }
    let iv: i32 = mem.load_i32(iarr)
    return iv as f32
}

pub fn pl_get_int(pl: usize, name: usize, def: i32) -> i32 {
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return def
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let k1: bool = k == 1
    if !(k1 || (k == 2)) {
        return def
    }
    let cnt: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let iarr: usize = mem.load_usize(p + layout.PBRT_PARAM_IVALS)
    let oki: bool = iarr != 0
    if !(oki && (cnt > 0)) {
        return def
    }
    let v: i32 = mem.load_i32(iarr)
    return v
}

pub fn pl_get_str(pl: usize, name: usize, def: usize) -> usize {
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return def
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    if k != 3 {
        return def
    }
    let s: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
    return if s != 0 { s } else { def }
}

pub fn pl_get_str2(pl: usize, name: usize) -> usize {
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return 0
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let is_s: bool = k == 3
    if !(is_s || (k == 7)) {
        return 0
    }
    let s2: usize = mem.load_usize(p + layout.PBRT_PARAM_STR2)
    return s2
}

pub fn pl_get_tex_name(pl: usize, name: usize) -> usize {
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return 0
    }
    let k: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    if k != 7 {
        return 0
    }
    let s: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
    return s
}

pub fn pl_get_vec3(pl: usize, name: usize, def: rec.Vec3f) -> rec.Vec3f {
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return def
    }
    let kv: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    let is_sv0: bool = kv == 3
    if is_sv0 || (kv == 7) {
        return def
    }
    if kv == 9 {
        let bb_c: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
        let bb_f: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
        let bb_ok0: bool = bb_f != 0
        if !(bb_ok0 && (bb_c >= 1)) {
            return def
        }
        let bb_t: f32 = mem.load_f32(bb_f)
        let bb_rgb: rec.Vec3f = spectrum.spectrum_blackbody_to_rgb(bb_t)
        if !(bb_c >= 2) {
            return bb_rgb
        }
        let bb_sc: f32 = mem.load_f32(bb_f + 4)
        let bb_scaled: rec.Vec3f = linalg_shims.vec3_scale(bb_rgb, bb_sc)
        return bb_scaled
    }
    if kv == 8 {
        let sp_s: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
        if sp_s != 0 {
            mem.store_i32(nf, 0)
            mem.store_i32(norm, 0)
            let pairs: usize = spectrum_data.find_named_spectrum(sp_s, nf, norm)
            let nf_v: i32 = mem.load_i32(nf)
            let nm_v: i32 = mem.load_i32(norm)
            let ok_np: bool = pairs != 0
            if !(ok_np && (nf_v >= 2)) {
                return def
            }
            let rgb_nm: rec.Vec3f = spectrum.spectrum_pairs_to_rgb(pairs, nf_v, nm_v)
            return rgb_nm
        }
        let sp_c: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
        let sp_f: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
        let ok_spf: bool = sp_f != 0
        if ok_spf && (sp_c >= 2) {
            let rgb_pr: rec.Vec3f = spectrum.spectrum_pairs_to_rgb(sp_f, sp_c, 0)
            return rgb_pr
        }
    }
    let cnt: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let farr: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
    let okf: bool = farr != 0
    if okf && (cnt >= 3) {
        let x: f32 = mem.load_f32(farr)
        let y: f32 = mem.load_f32(farr + 4)
        let z: f32 = mem.load_f32(farr + 8)
        let r3: rec.Vec3f = linalg_shims.vec3_make(x, y, z)
        return r3
    }
    if !(okf && (cnt >= 1)) {
        return def
    }
    let s: f32 = mem.load_f32(farr)
    let r1: rec.Vec3f = linalg_shims.vec3_make(s, s, s)
    return r1
}

// Same as pbrt_pl_get_vec3, except blackbody and spectrum parameters use SpectrumToXYZ
// (dividing by CIE_Y_integral, NOT sy1) matching pbrt-v4 PortalImageInfiniteLight without filename.
pub fn pl_get_vec3_unnorm(pl: usize, name: usize, def: rec.Vec3f) -> rec.Vec3f {
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    let p: usize = pl_find(pl, name)
    if p == 0 {
        return def
    }
    let kv: i32 = mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND)
    if kv == 9 {
        let bb_c: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
        let bb_f: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
        let bb_ok0: bool = bb_f != 0
        if !(bb_ok0 && (bb_c >= 1)) {
            return def
        }
        let bb_t: f32 = mem.load_f32(bb_f)
        let bb_rgb: rec.Vec3f = spectrum.spectrum_blackbody_to_rgb_unnorm(bb_t)
        if !(bb_c >= 2) {
            return bb_rgb
        }
        let bb_sc: f32 = mem.load_f32(bb_f + 4)
        let bb_scaled: rec.Vec3f = linalg_shims.vec3_scale(bb_rgb, bb_sc)
        return bb_scaled
    }
    if kv == 8 {
        let sp_s: usize = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
        if sp_s != 0 {
            mem.store_i32(nf, 0)
            mem.store_i32(norm, 0)
            let pairs: usize = spectrum_data.find_named_spectrum(sp_s, nf, norm)
            let nf_v: i32 = mem.load_i32(nf)
            let ok_np: bool = pairs != 0
            if !(ok_np && (nf_v >= 2)) {
                return def
            }
            let rgb_nm: rec.Vec3f = spectrum.spectrum_pairs_to_rgb_unnorm(pairs, nf_v)
            return rgb_nm
        }
        let sp_c: i32 = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
        let sp_f: usize = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
        let ok_spf: bool = sp_f != 0
        if ok_spf && (sp_c >= 2) {
            let rgb_pr: rec.Vec3f = spectrum.spectrum_pairs_to_rgb_unnorm(sp_f, sp_c)
            return rgb_pr
        }
    }
    let std_v: rec.Vec3f = pl_get_vec3(pl, name, def)
    return std_v
}
