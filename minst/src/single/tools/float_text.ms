use abi.calls as ffi
use std.native as mem
use tables.plytool_tables

// Multiply x by 10^p using exact IEEE-754 double powers 10^0..10^22
fn mul_pow10_d(x0: f64, p0: i32) -> f64 {
    if p0 == 0 {
        return x0
    }
    if p0 > 0 {
        var xp: f64 = x0
        var pp: i32 = p0
        while pp > 22 {
            let xp1: f64 = xp * 1e+22
            let pp1: i32 = pp - 22
            xp = xp1
            pp = pp1
        }
        let tv: f64 = mem.load_f64(plytool_tables.c_pow10_d() + pp as i64 as usize * 8)
        return xp * tv
    }
    let np0: i32 = 0 - p0
    var xn: f64 = x0
    var pn: i32 = np0
    while pn > 22 {
        let xn1: f64 = xn / 1e+22
        let pn1: i32 = pn - 22
        xn = xn1
        pn = pn1
    }
    let tnv: f64 = mem.load_f64(plytool_tables.c_pow10_d() + pn as i64 as usize * 8)
    return xn / tnv
}

// Exact shortest round-trip IEEE-754 float formatter matching pbrt-v4 FloatToString
// Uses decimal notation for -6 <= exp <= 8, scientific notation ('e') otherwise.
pub fn append_f32(buf: usize, v: f32) {
    let rev_digs: usize = mem.stack(16, 1)
    let digs: usize = mem.stack(16, 1)
    let b: i32 = mem.f32_bits(v) as i32
    let is_neg: bool = (b as u32 >> 31 as u32) as i32 != 0
    let abs_b: i32 = b & 2147483647
    if (abs_b as u32 >> 23 as u32) as i32 == 255 {
        if (abs_b & 8388607) != 0 {
            ffi.lml_buf_push_cstr(buf, mem.literal("NaN"))
            return
        }
        let is: usize = if is_neg { mem.literal("-Inf") } else { mem.literal("Inf") }
        ffi.lml_buf_push_cstr(buf, is)
        return
    }
    if abs_b == 0 {
        if is_neg {
            ffi.lml_buf_push_cstr(buf, mem.literal("-0"))
            return
        }
        ffi.lml_buf_push_u8(buf, 48)
        return
    }
    let d: f64 = mem.f32_from_bits(abs_b as u32) as f64
    var e_au: i32 = 0
    if d >= 10.0 {
        var ui: i64 = 0
        var eu: i32 = 0
        loop {
            let ustp: i32 = mem.load_i32(plytool_tables.c_steps() + ui as usize * 4)
            let ecand_u: i32 = eu + ustp
            let p10_u: f64 = mul_pow10_d(1.0, ecand_u)
            let eu1: i32 = if d >= p10_u { ecand_u } else { eu }
            let ui1: i64 = ui + 1
            if !(ui1 < 6) {
                e_au = eu1
                break
            }
            ui = ui1
            eu = eu1
        }
    } else {
        if d < 1.0 {
            var di: i64 = 0
            var ed: i32 = 0
            loop {
                let dstp: i32 = mem.load_i32(plytool_tables.c_steps() + di as usize * 4)
                let ec0: i32 = ed - dstp
                let p10_d: f64 = mul_pow10_d(1.0, ec0 + 1)
                let ed1: i32 = if d < p10_d { ec0 } else { ed }
                let di1: i64 = di + 1
                if !(di1 < 6) {
                    e_au = ed1
                    break
                }
                di = di1
                ed = ed1
            }
        } else {
            e_au = 0
        }
    }
    var e_ad: i32 = 0
    loop {
        let e_au1: i32 = e_au + 1
        let p_au: f64 = mul_pow10_d(1.0, e_au1)
        if d >= p_au {
            e_au = e_au1
            continue
        }
        e_ad = e_au
        break
    }
    loop {
        let p_ad: f64 = mul_pow10_d(1.0, e_ad)
        if !(d < p_ad) {
            break
        }
        let e_ad1: i32 = e_ad - 1
        e_ad = e_ad1
    }
    var k: i32 = 1
    var m0: i64 = 0
    var fin_m0: i64 = 0
    var fin_ep: i32 = 0
    var exit_k_loop: i32 = 0
    loop {
        let km1: i32 = k - 1
        let p: i32 = e_ad - km1
        let scaled: f64 = mul_pow10_d(d, 0 - p)
        let s_fl: f64 = ffi.floor_f64(scaled + 0.5)
        m0 = s_fl as i64
        let p10k: i64 = mem.load_i64(plytool_tables.c_pow10_i() + k as i64 as usize * 8)
        let p10km1: i64 = mem.load_i64(plytool_tables.c_pow10_i() + km1 as i64 as usize * 8)
        var dmi: i32 = 0
        var bfound: i32 = 0
        var berr: f64 = 1.7976931348623157e+308
        var bodd: i64 = 2
        var bm: i64 = 0
        var bep: i32 = 0
        while !(dmi >= 3) {
            var visit_dm_skip: bool = false
            let is_dm1: bool = dmi == 1
            let dm_v0: i64 = if dmi == 2 { 1 } else { 0 }
            let dm_v: i64 = if is_dm1 { -1 } else { dm_v0 }
            let m_raw: i64 = m0 + dm_v
            var bfound_n: i32 = 0
            var berr_n: f64 = 0.0
            var bodd_n: i64 = 0
            var bm_n: i64 = 0
            var bep_n: i32 = 0
            if m_raw > 0 {
                var visit_dm_eval: bool = false
                var m_cur: i64 = 0
                var ep_cur: i32 = 0
                var peff_cur: i32 = 0
                if m_raw >= p10k {
                    let m_c: i64 = m_raw / 10
                    let ep_c: i32 = e_ad + 1
                    let peff_c: i32 = p + 1
                    m_cur = m_c
                    ep_cur = ep_c
                    peff_cur = peff_c
                    visit_dm_eval = true
                } else {
                    if m_raw >= p10km1 {
                        m_cur = m_raw
                        ep_cur = e_ad
                        peff_cur = p
                        visit_dm_eval = true
                    } else {
                        visit_dm_skip = true
                    }
                }
                if visit_dm_eval {
                    let cand_d: f64 = mul_pow10_d(m_cur as f64, peff_cur)
                    if mem.f32_bits(cand_d as f32) as i32 == abs_b {
                        let err_d: f64 = ffi.fabs_f64(cand_d - d)
                        let odd_v: i64 = m_cur & 1
                        let first_hit: bool = bfound == 0
                        let lt_err: bool = err_d < berr
                        let eq_err: bool = err_d == berr
                        let tie_win: bool = eq_err && (odd_v < bodd)
                        let better: bool = (first_hit || lt_err) || tie_win
                        let bf1: i32 = if better { 1 } else { bfound }
                        let be1: f64 = if better { err_d } else { berr }
                        let bo1: i64 = if better { odd_v } else { bodd }
                        let bm1: i64 = if better { m_cur } else { bm }
                        let bep1: i32 = if better { ep_cur } else { bep }
                        bfound_n = bf1
                        berr_n = be1
                        bodd_n = bo1
                        bm_n = bm1
                        bep_n = bep1
                    } else {
                        visit_dm_skip = true
                    }
                }
            } else {
                visit_dm_skip = true
            }
            if visit_dm_skip {
                bfound_n = bfound
                berr_n = berr
                bodd_n = bodd
                bm_n = bm
                bep_n = bep
            }
            let dmi1: i32 = dmi + 1
            dmi = dmi1
            bfound = bfound_n
            berr = berr_n
            bodd = bodd_n
            bm = bm_n
            bep = bep_n
        }
        if bfound != 0 {
            fin_m0 = bm
            fin_ep = bep
            exit_k_loop = 0
            break
        }
        let k1: i32 = k + 1
        if k1 <= 9 {
            k = k1
            continue
        }
        exit_k_loop = 1
        break
    }
    if exit_k_loop != 0 {
        fin_m0 = m0
        fin_ep = e_ad
    }
    var tm: i64 = fin_m0
    while tm >= 10 {
        if !((tm % 10) == 0) {
            break
        }
        let tm_q: i64 = tm / 10
        tm = tm_q
    }
    var dm_cur: i64 = tm
    var nd: i32 = 0
    var nd1: i32 = 0
    loop {
        let rem: i64 = dm_cur % 10
        let dm_q: i64 = dm_cur / 10
        mem.store_u8(rev_digs + nd as i64 as usize, (rem + 48) as u8)
        nd1 = nd + 1
        if !(dm_q > 0) {
            break
        }
        dm_cur = dm_q
        nd = nd1
    }
    var ri: i32 = 0
    loop {
        let rv: u8 = mem.load_u8(rev_digs + ((nd1 - 1) - ri) as i64 as usize)
        mem.store_u8(digs + ri as i64 as usize, rv)
        let ri1: i32 = ri + 1
        if !(ri1 < nd1) {
            break
        }
        ri = ri1
    }
    if is_neg {
        ffi.lml_buf_push_u8(buf, 45)
    }
    let ge_m6: bool = fin_ep >= -6
    if !(ge_m6 && (fin_ep <= 8)) {
        let d0: u8 = mem.load_u8(digs)
        ffi.lml_buf_push_u8(buf, d0)
        if nd1 > 1 {
            ffi.lml_buf_push_u8(buf, 46)
            ffi.lml_buf_push_bytes(buf, digs + 1, nd1 - 1)
        }
        ffi.lml_buf_push_u8(buf, 101)
        ffi.lml_fmt_i64(buf, fin_ep as i64)
        return
    }
    let nd_m1: i32 = nd1 - 1
    if fin_ep >= nd_m1 {
        ffi.lml_buf_push_bytes(buf, digs, nd1)
        let n_tz: i32 = fin_ep - nd_m1
        var tzi: i32 = 0
        while tzi < n_tz {
            ffi.lml_buf_push_u8(buf, 48)
            let tzi1: i32 = tzi + 1
            tzi = tzi1
        }
        return
    }
    if fin_ep >= 0 {
        let n_pre: i32 = fin_ep + 1
        ffi.lml_buf_push_bytes(buf, digs, n_pre)
        ffi.lml_buf_push_u8(buf, 46)
        ffi.lml_buf_push_bytes(buf, digs + n_pre as i64 as usize, nd1 - n_pre)
        return
    }
    ffi.lml_buf_push_u8(buf, 48)
    ffi.lml_buf_push_u8(buf, 46)
    let n_lz: i32 = (0 - fin_ep) - 1
    var lzi: i32 = 0
    while lzi < n_lz {
        ffi.lml_buf_push_u8(buf, 48)
        let lzi1: i32 = lzi + 1
        lzi = lzi1
    }
    ffi.lml_buf_push_bytes(buf, digs, nd1)
}
