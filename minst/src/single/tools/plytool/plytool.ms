use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use runtime.args_log
use std.native as mem
use tables.plytool_tables

fn flush_fd(fd: i64, buf: usize) {
    let len32: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    if len32 <= 0 {
        return
    }
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len64: i64 = len32 as i64
    var off: i64 = 0
    while !(off >= len64) {
        let rem: i64 = len64 - off
        let chunk: i64 = if rem > 1073741824 { 1073741824 } else { rem }
        let r: i64 = ffi.lml_fs_write(fd, data_value + off as usize, chunk)
        let bad_lo: bool = r <= 0
        if bad_lo || (r > chunk) {
            break
        }
        let off_n: i64 = off + r
        off = off_n
    }
    ffi.lml_buf_clear(buf)
}

fn usage_msg2(a: usize, b: usize) {
    args_log.err_value(mem.literal("plytool: "))
    if a != 0 {
        args_log.err_value(a)
    }
    if b != 0 {
        args_log.err_value(b)
    }
    args_log.err_value(mem.literal("\n\n"))
    args_log.out(mem.literal("plytool provides a number of operations on PLY meshes.\n\nusage: plytool <command> [options]\n\nwhere <command> is:\n\ncat: Print a text representation of the mesh.\n\ndisplace: Apply displacement mapping to a mesh.\n\ninfo: Print general information about the mesh.\n\nsplit: Split the mesh into multiple PLY files.\n\n\"plytool help <command>\" provides detailed information about <command>.\n"))
    ffi.lml_exit(1)
}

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
fn fmt_f32_compact(buf: usize, v: f32) {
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

// Normalize ASCII char to lowercase for pbrt-v4 ParseArg option matching
fn norm_opt_char(c: u8) -> u8 {
    let geA: bool = c >= 65
    let isU: bool = geA && (c <= 90)
    let r: u8 = if isU { c + 32 } else { c }
    return r
}

// Match option matching pbrt-v4 ParseArg (case-insensitive, ignores '-' and '_').
// Returns: 1=matched, 0=not matched, -1=missing value, -2=empty value.
fn match_opt(argv: usize, argc: i32, idx_ptr: usize, name: usize, out_val: usize) -> i32 {
    let idx: i32 = mem.load_i32(idx_ptr)
    let arg: usize = mem.load_usize(argv + idx as i64 as usize * 8)
    let c0: u8 = mem.load_u8(arg)
    if c0 != 45 {
        return 0
    }
    let p1: usize = arg + 1
    let c1: u8 = mem.load_u8(p1)
    let is_d1: bool = c1 == 45
    let body: usize = if is_d1 { arg + 2 } else { p1 }
    var ai: i64 = 0
    var ni: i64 = 0
    var ai_s: i64 = 0
    var ac: u8 = 0
    var exit_cmp_loop: i32 = 0
    loop {
        ai_s = ai
        var ni_s: i64 = 0
        loop {
            ac = mem.load_u8(body + ai_s as usize)
            let a_dash: bool = ac == 45
            if !(a_dash || (ac == 95)) {
                ni_s = ni
                break
            }
            let ai_s1: i64 = ai_s + 1
            ai_s = ai_s1
        }
        var nc: u8 = 0
        loop {
            nc = mem.load_u8(name + ni_s as usize)
            let n_dash: bool = nc == 45
            if !(n_dash || (nc == 95)) {
                break
            }
            let ni_s1: i64 = ni_s + 1
            ni_s = ni_s1
        }
        if nc == 0 {
            exit_cmp_loop = 0
            break
        }
        let a_z: bool = ac == 0
        if a_z || (ac == 61) {
            exit_cmp_loop = 1
            break
        }
        let an: u8 = norm_opt_char(ac)
        let nn: u8 = norm_opt_char(nc)
        if an != nn {
            exit_cmp_loop = 1
            break
        }
        let ai_n: i64 = ai_s + 1
        let ni_n: i64 = ni_s + 1
        ai = ai_n
        ni = ni_n
    }
    if exit_cmp_loop != 0 {
        return 0
    }
    if ac == 61 {
        let vp: usize = body + (ai_s + 1) as usize
        let vc0: u8 = mem.load_u8(vp)
        if vc0 == 0 {
            return -2
        }
        mem.store_usize(out_val, vp)
        return 1
    }
    if ac != 0 {
        return 0
    }
    let next_i: i32 = idx + 1
    if !(next_i < argc) {
        return -1
    }
    mem.store_i32(idx_ptr, next_i)
    let nv: usize = mem.load_usize(argv + next_i as i64 as usize * 8)
    let nvc0: u8 = mem.load_u8(nv)
    if nvc0 == 0 {
        return -2
    }
    mem.store_usize(out_val, nv)
    return 1
}

fn cmd_help(argc: i32, argv: usize) -> i32 {
    if argc <= 2 {
        args_log.out(mem.literal("plytool provides a number of operations on PLY meshes.\n\nusage: plytool <command> [options]\n\nwhere <command> is:\n\ncat: Print a text representation of the mesh.\n\ndisplace: Apply displacement mapping to a mesh.\n\ninfo: Print general information about the mesh.\n\nsplit: Split the mesh into multiple PLY files.\n\n\"plytool help <command>\" provides detailed information about <command>.\n"))
        return 0
    }
    var i: i32 = 2
    var exit_loop: i32 = 0
    var cmd: usize = 0
    loop {
        if !(i < argc) {
            exit_loop = 0
            break
        }
        cmd = mem.load_usize(argv + i as i64 as usize * 8)
        let c_cat: i32 = ffi.lml_str_eq(cmd, mem.literal("cat"))
        if c_cat != 0 {
            args_log.out(mem.literal("usage: plytool cat <filename>\n"))
        } else {
            let c_inf: i32 = ffi.lml_str_eq(cmd, mem.literal("info"))
            if c_inf != 0 {
                args_log.out(mem.literal("usage: plytool info <filename...>\n"))
            } else {
                let c_disp: i32 = ffi.lml_str_eq(cmd, mem.literal("displace"))
                if c_disp != 0 {
                    args_log.out(mem.literal("usage: plytool displace [options] <filename>\n\noptions:\n  --scale <s>       Scale to apply to displacement value in image.\n                    (Default: 1)\n  --uvscale <s>     Scale to apply to uv texture coordinates in image.\n                    (Default: 1)\n  --edge-length <s> Maximum length of an edge in the undisplaced mesh.\n                    (Default: 1)\n  --image <name>    Filename for image used to define displacements.\n  --outfile <name>  Filename name for emitted PLY file.\n"))
                } else {
                    let c_spl: i32 = ffi.lml_str_eq(cmd, mem.literal("split"))
                    if c_spl == 0 {
                        exit_loop = 1
                        break
                    }
                    args_log.out(mem.literal("usage: plytool split [options] <filename>\n\noptions:\n  --maxfaces <n>    Maximum number of faces in an output PLY file.\n                    (Default: 1000000)\n  --outbase <name>  Base name for emitted PLY files.  Consecutive numbers\n                    and a \".ply\" suffix will be appended to <name>.\n                    (Default: based on <source.ply>.)\n"))
                }
            }
        }
        let i1: i32 = i + 1
        i = i1
    }
    if exit_loop == 0 {
        return 0
    }
    usage_msg2(cmd, mem.literal(": command unknown"))
    return 0
}

fn cmd_cat(argc: i32, argv: usize) -> i32 {
    let mesh: usize = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    let obuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    if argc <= 2 {
        usage_msg2(mem.literal("must specify PLY filename."), 0)
        return 0
    }
    if argc > 3 {
        let a3: usize = mem.load_usize(argv + 24)
        usage_msg2(a3, mem.literal(": unexpected argument"))
        return 0
    }
    let fname: usize = mem.load_usize(argv + 16)
    let ok_value: i32 = ffi.lml_ply_triquad_read_file(fname, mesh)
    if ok_value == 0 {
        args_log.err_value(fname)
        args_log.err_value(mem.literal(": unable to read PLY file\n"))
        return 1
    }
    ffi.lml_buf_init(obuf)
    let olp: usize = obuf + layout.LML_BYTE_BUF_LENGTH
    let nv: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_VERTICES)
    let p_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_POSITIONS)
    let n_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_NORMALS)
    let uv_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_UV)
    let nti: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_TRIANGLES)
    let ti_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_TRIANGLES)
    let nqi: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_QUADS)
    let qi_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_QUADS)
    var ti: i32 = 0
    var qi: i32 = 0
    loop {
        if !(ti < nti) {
            qi = 0
            break
        }
        ffi.lml_buf_push_cstr(obuf, mem.literal("Triangle: "))
        let ti64: i64 = ti as i64
        let ti1: i64 = ti64 + 1
        let ti2: i64 = ti64 + 2
        let v0: i32 = mem.load_i32(ti_arr + ti64 as usize * 4)
        let v1: i32 = mem.load_i32(ti_arr + ti1 as usize * 4)
        let v2: i32 = mem.load_i32(ti_arr + ti2 as usize * 4)
        ffi.lml_fmt_i64(obuf, v0 as i64)
        ffi.lml_buf_push_u8(obuf, 32)
        ffi.lml_fmt_i64(obuf, v1 as i64)
        ffi.lml_buf_push_u8(obuf, 32)
        ffi.lml_fmt_i64(obuf, v2 as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        let tlen: i32 = mem.load_i32(olp)
        if tlen >= 65536 {
            flush_fd(1, obuf)
        }
        let ti3: i32 = ti + 3
        ti = ti3
    }
    var vi: i32 = 0
    loop {
        if !(qi < nqi) {
            vi = 0
            break
        }
        ffi.lml_buf_push_cstr(obuf, mem.literal("Quad: "))
        let qi64: i64 = qi as i64
        let qi1: i64 = qi64 + 1
        let qi2: i64 = qi64 + 2
        let qi3: i64 = qi64 + 3
        let qv0: i32 = mem.load_i32(qi_arr + qi64 as usize * 4)
        let qv1: i32 = mem.load_i32(qi_arr + qi1 as usize * 4)
        let qv2: i32 = mem.load_i32(qi_arr + qi2 as usize * 4)
        let qv3: i32 = mem.load_i32(qi_arr + qi3 as usize * 4)
        ffi.lml_fmt_i64(obuf, qv0 as i64)
        ffi.lml_buf_push_u8(obuf, 32)
        ffi.lml_fmt_i64(obuf, qv1 as i64)
        ffi.lml_buf_push_u8(obuf, 32)
        ffi.lml_fmt_i64(obuf, qv2 as i64)
        ffi.lml_buf_push_u8(obuf, 32)
        ffi.lml_fmt_i64(obuf, qv3 as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        let qlen: i32 = mem.load_i32(olp)
        if qlen >= 65536 {
            flush_fd(1, obuf)
        }
        let qi4: i32 = qi + 4
        qi = qi4
    }
    while vi < nv {
        ffi.lml_buf_push_cstr(obuf, mem.literal("Vertex position "))
        let vi64: i64 = vi as i64
        ffi.lml_fmt_i64(obuf, vi64)
        ffi.lml_buf_push_cstr(obuf, mem.literal(": [ "))
        let b3: i64 = vi64 * 3
        let b3_1: i64 = b3 + 1
        let b3_2: i64 = b3 + 2
        let px: f32 = mem.load_f32(p_arr + b3 as usize * 4)
        let py: f32 = mem.load_f32(p_arr + b3_1 as usize * 4)
        let pz: f32 = mem.load_f32(p_arr + b3_2 as usize * 4)
        fmt_f32_compact(obuf, px)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, py)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, pz)
        ffi.lml_buf_push_cstr(obuf, mem.literal(" ]\n"))
        let vlen: i32 = mem.load_i32(olp)
        if vlen >= 65536 {
            flush_fd(1, obuf)
        }
        let vi1: i32 = vi + 1
        vi = vi1
    }
    if n_arr != 0 {
        var ni: i32 = 0
        while ni < nv {
            ffi.lml_buf_push_cstr(obuf, mem.literal("Vertex normal "))
            let ni64: i64 = ni as i64
            ffi.lml_fmt_i64(obuf, ni64)
            ffi.lml_buf_push_cstr(obuf, mem.literal(": [ "))
            let nb3: i64 = ni64 * 3
            let nb3_1: i64 = nb3 + 1
            let nb3_2: i64 = nb3 + 2
            let nx: f32 = mem.load_f32(n_arr + nb3 as usize * 4)
            let ny: f32 = mem.load_f32(n_arr + nb3_1 as usize * 4)
            let nz: f32 = mem.load_f32(n_arr + nb3_2 as usize * 4)
            fmt_f32_compact(obuf, nx)
            ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
            fmt_f32_compact(obuf, ny)
            ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
            fmt_f32_compact(obuf, nz)
            ffi.lml_buf_push_cstr(obuf, mem.literal(" ]\n"))
            let nlen: i32 = mem.load_i32(olp)
            if nlen >= 65536 {
                flush_fd(1, obuf)
            }
            let ni1: i32 = ni + 1
            ni = ni1
        }
    }
    if uv_arr != 0 {
        var ui: i32 = 0
        while ui < nv {
            ffi.lml_buf_push_cstr(obuf, mem.literal("Vertex uv "))
            let ui64: i64 = ui as i64
            ffi.lml_fmt_i64(obuf, ui64)
            ffi.lml_buf_push_cstr(obuf, mem.literal(": [ "))
            let ub2: i64 = ui64 << 1
            let ub2_1: i64 = ub2 + 1
            let ux: f32 = mem.load_f32(uv_arr + ub2 as usize * 4)
            let uy: f32 = mem.load_f32(uv_arr + ub2_1 as usize * 4)
            fmt_f32_compact(obuf, ux)
            ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
            fmt_f32_compact(obuf, uy)
            ffi.lml_buf_push_cstr(obuf, mem.literal(" ]\n"))
            let ulen: i32 = mem.load_i32(olp)
            if ulen >= 65536 {
                flush_fd(1, obuf)
            }
            let ui1: i32 = ui + 1
            ui = ui1
        }
    }
    flush_fd(1, obuf)
    ffi.lml_buf_free(obuf)
    ffi.lml_ply_triquad_free(mesh)
    return 0
}

fn cmd_info(argc: i32, argv: usize) -> i32 {
    let mesh: usize = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    let obuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(obuf)
    var fi: i32 = 2
    var exit_file_loop: i32 = 0
    var fname: usize = 0
    loop {
        if !(fi < argc) {
            exit_file_loop = 0
            break
        }
        fname = mem.load_usize(argv + fi as i64 as usize * 8)
        let ok_value: i32 = ffi.lml_ply_triquad_read_file(fname, mesh)
        if ok_value == 0 {
            exit_file_loop = 1
            break
        }
        let nv: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_VERTICES)
        let p_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_POSITIONS)
        let n_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_NORMALS)
        let uv_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_UV)
        let nti: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_TRIANGLES)
        let ti_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_TRIANGLES)
        let nqi: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_QUADS)
        let qi_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_QUADS)
        let nfi: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_FACES)
        let ntris: i32 = nti / 3
        let nquads: i32 = nqi / 4
        let has_n: bool = n_arr != 0
        let has_uv: bool = uv_arr != 0
        let n_cnt: i32 = if has_n { nv } else { 0 }
        let uv_cnt: i32 = if has_uv { nv } else { 0 }
        ffi.lml_buf_push_cstr(obuf, fname)
        ffi.lml_buf_push_cstr(obuf, mem.literal(":\n"))
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tTriangles: "))
        ffi.lml_fmt_i64(obuf, ntris as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tQuads: "))
        ffi.lml_fmt_i64(obuf, nquads as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tVertex positions: "))
        let nv64: i64 = nv as i64
        ffi.lml_fmt_i64(obuf, nv64)
        ffi.lml_buf_push_u8(obuf, 10)
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tVertex normals: "))
        ffi.lml_fmt_i64(obuf, n_cnt as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tVertex uvs: "))
        ffi.lml_fmt_i64(obuf, uv_cnt as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tFace indices: "))
        ffi.lml_fmt_i64(obuf, nfi as i64)
        ffi.lml_buf_push_u8(obuf, 10)
        let u_sz: i64 = if nv64 <= 0 { 1 } else { nv64 }
        let used: usize = ffi.lml_alloc_zero(u_sz)
        if used == 0 {
            exit_file_loop = 2
            break
        }
        var mti: i32 = 0
        var mqi: i32 = 0
        loop {
            if !(mti < nti) {
                mqi = 0
                break
            }
            let mtv: i32 = mem.load_i32(ti_arr + mti as i64 as usize * 4)
            mem.store_u8(used + mtv as i64 as usize, 1)
            let mti1: i32 = mti + 1
            mti = mti1
        }
        var ui: i32 = 0
        loop {
            if !(mqi < nqi) {
                ui = 0
                break
            }
            let mqv: i32 = mem.load_i32(qi_arr + mqi as i64 as usize * 4)
            mem.store_u8(used + mqv as i64 as usize, 1)
            let mqi1: i32 = mqi + 1
            mqi = mqi1
        }
        while ui < nv {
            let ui64: i64 = ui as i64
            let uv_b: u8 = mem.load_u8(used + ui64 as usize)
            if uv_b == 0 {
                ffi.lml_buf_push_cstr(obuf, mem.literal("Notice: vertex "))
                ffi.lml_fmt_i64(obuf, ui64)
                ffi.lml_buf_push_cstr(obuf, mem.literal(" is not used.\n"))
            }
            let ui1: i32 = ui + 1
            ui = ui1
        }
        ffi.lml_free(used)
        var bi: i32 = 0
        var mnx: f32 = mem.f32_from_bits(0x7f800000)
        var mny: f32 = mem.f32_from_bits(0x7f800000)
        var mnz: f32 = mem.f32_from_bits(0x7f800000)
        var mxx: f32 = mem.f32_from_bits(0xff800000)
        var mxy: f32 = mem.f32_from_bits(0xff800000)
        var mxz: f32 = mem.f32_from_bits(0xff800000)
        while bi < nv {
            let bb3: i64 = bi as i64 * 3
            let bb3_1: i64 = bb3 + 1
            let bb3_2: i64 = bb3 + 2
            let px: f32 = mem.load_f32(p_arr + bb3 as usize * 4)
            let py: f32 = mem.load_f32(p_arr + bb3_1 as usize * 4)
            let pz: f32 = mem.load_f32(p_arr + bb3_2 as usize * 4)
            let lx: bool = px < mnx
            let ly: bool = py < mny
            let lz: bool = pz < mnz
            let gx: bool = px > mxx
            let gy: bool = py > mxy
            let gz: bool = pz > mxz
            let mnx1: f32 = if lx { px } else { mnx }
            let mny1: f32 = if ly { py } else { mny }
            let mnz1: f32 = if lz { pz } else { mnz }
            let mxx1: f32 = if gx { px } else { mxx }
            let mxy1: f32 = if gy { py } else { mxy }
            let mxz1: f32 = if gz { pz } else { mxz }
            let bi1: i32 = bi + 1
            bi = bi1
            mnx = mnx1
            mny = mny1
            mnz = mnz1
            mxx = mxx1
            mxy = mxy1
            mxz = mxz1
        }
        ffi.lml_buf_push_cstr(obuf, mem.literal("\tBounding box: [ [ "))
        fmt_f32_compact(obuf, mnx)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, mny)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, mnz)
        ffi.lml_buf_push_cstr(obuf, mem.literal(" ] - [ "))
        fmt_f32_compact(obuf, mxx)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, mxy)
        ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
        fmt_f32_compact(obuf, mxz)
        ffi.lml_buf_push_cstr(obuf, mem.literal(" ] ]\n"))
        flush_fd(1, obuf)
        ffi.lml_ply_triquad_free(mesh)
        let fi1: i32 = fi + 1
        fi = fi1
    }
    match exit_file_loop {
        0 => {
            ffi.lml_buf_free(obuf)
            return 0
        }
        1 => {
            flush_fd(1, obuf)
            ffi.lml_buf_free(obuf)
            args_log.err_value(fname)
            args_log.err_value(mem.literal(": unable to read PLY file\n"))
            return 1
        }
        _ => {
            ffi.lml_buf_free(obuf)
            ffi.lml_ply_triquad_free(mesh)
            args_log.err_value(mem.literal("plytool: out of memory\n"))
            return 1
        }
    }
}

fn cmd_split(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let opt_val: usize = mem.stack(8, 8)
    let tmp_i64: usize = mem.stack(8, 8)
    let tmp_endp: usize = mem.stack(8, 8)
    let mesh: usize = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    let sub: usize = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    let ebuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let base_buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let path_buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    mem.store_i32(idx, 2)
    var in_ply: usize = 0
    var out_base: usize = 0
    var max_faces: i32 = 1000000
    var exit_arg_loop: i32 = 0
    var arg: usize = 0
    loop {
        let ci: i32 = mem.load_i32(idx)
        if !(ci < argc) {
            exit_arg_loop = 0
            break
        }
        let m_mf: i32 = match_opt(argv, argc, idx, mem.literal("maxfaces"), opt_val)
        if m_mf == -2 {
            exit_arg_loop = 1
            break
        }
        if m_mf < 0 {
            exit_arg_loop = 2
            break
        }
        var in_ply_n: usize = 0
        var out_base_n: usize = 0
        var max_faces_n: i32 = 0
        if m_mf > 0 {
            let mf_s: usize = mem.load_usize(opt_val)
            let mf_ok: i32 = ffi.lml_parse_i64(mf_s, tmp_endp, tmp_i64)
            if mf_ok == 0 {
                exit_arg_loop = 5
                break
            }
            let mf_ep: usize = mem.load_usize(tmp_endp)
            if mf_ep == 0 {
                exit_arg_loop = 5
                break
            }
            let mf_ec: u8 = mem.load_u8(mf_ep)
            let mf_ebad: bool = mf_ec != 0
            let mf64: i64 = mem.load_i64(tmp_i64)
            let mf_lo: bool = mf64 < -2147483648
            if mf_ebad || (mf_lo || (mf64 > 2147483647)) {
                exit_arg_loop = 5
                break
            }
            let mf32: i32 = mf64 as i32
            in_ply_n = in_ply
            out_base_n = out_base
            max_faces_n = mf32
        } else {
            let m_ob: i32 = match_opt(argv, argc, idx, mem.literal("outbase"), opt_val)
            if m_ob == -2 {
                exit_arg_loop = 1
                break
            }
            if m_ob < 0 {
                exit_arg_loop = 2
                break
            }
            if m_ob > 0 {
                let ob_s: usize = mem.load_usize(opt_val)
                in_ply_n = in_ply
                out_base_n = ob_s
                max_faces_n = max_faces
            } else {
                arg = mem.load_usize(argv + ci as i64 as usize * 8)
                let ac0: u8 = mem.load_u8(arg)
                if ac0 == 45 {
                    exit_arg_loop = 3
                    break
                }
                if in_ply != 0 {
                    exit_arg_loop = 4
                    break
                }
                in_ply_n = arg
                out_base_n = out_base
                max_faces_n = max_faces
            }
        }
        let ci_c: i32 = mem.load_i32(idx)
        mem.store_i32(idx, ci_c + 1)
        in_ply = in_ply_n
        out_base = out_base_n
        max_faces = max_faces_n
    }
    match exit_arg_loop {
        0 => {
            if in_ply == 0 {
                usage_msg2(mem.literal("must specify source PLY filename."), 0)
                return 0
            }
            if max_faces <= 0 {
                usage_msg2(mem.literal("--maxfaces must be positive"), 0)
                return 0
            }
            ffi.lml_buf_init(base_buf)
            if out_base != 0 {
                ffi.lml_buf_push_cstr(base_buf, out_base)
            } else {
                let in_len: i32 = ffi.lml_str_len(in_ply)
                var si: i32 = in_len
                var exit_se_loop: i32 = 0
                var si1: i32 = 0
                loop {
                    if !(si > 0) {
                        exit_se_loop = 0
                        break
                    }
                    si1 = si - 1
                    let sc: u8 = mem.load_u8(in_ply + si1 as i64 as usize)
                    if sc == 46 {
                        exit_se_loop = 1
                        break
                    }
                    let is_sl: bool = sc == 47
                    if is_sl || (sc == 92) {
                        exit_se_loop = 0
                        break
                    }
                    si = si1
                }
                if exit_se_loop == 0 {
                    ffi.lml_buf_push_bytes(base_buf, in_ply, in_len)
                } else {
                    ffi.lml_buf_push_bytes(base_buf, in_ply, si1)
                }
            }
            ffi.lml_buf_push_u8(base_buf, 0)
            let base_str: usize = mem.load_usize(base_buf + layout.LML_BYTE_BUF_DATA)
            let ok_value: i32 = ffi.lml_ply_triquad_read_file(in_ply, mesh)
            if ok_value == 0 {
                ffi.lml_buf_free(base_buf)
                args_log.err_value(in_ply)
                args_log.err_value(mem.literal(": unable to read PLY file\n"))
                return 1
            }
            let nqi: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_QUADS)
            let nfi: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_FACES)
            if nqi > 0 {
                args_log.err_value(in_ply)
                args_log.err_value(mem.literal(": sorry, mesh has quad faces. plytool currently only supports triangle meshes.\n"))
                ffi.lml_ply_triquad_free(mesh)
                ffi.lml_buf_free(base_buf)
                return 1
            }
            if nfi > 0 {
                args_log.err_value(in_ply)
                args_log.err_value(mem.literal(": sorry, mesh has faceIndices, which are not currently supported by plytool.\n"))
                ffi.lml_ply_triquad_free(mesh)
                ffi.lml_buf_free(base_buf)
                return 1
            }
            let nv: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_VERTICES)
            let p_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_POSITIONS)
            let n_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_NORMALS)
            let uv_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_UV)
            let nti: i32 = mem.load_i32(mesh + layout.TRI_QUAD_MESH_N_TRIANGLES)
            let ti_arr: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_TRIANGLES)
            let nfaces: i32 = nti / 3
            ffi.lml_buf_init(ebuf)
            if nfaces <= max_faces {
                ffi.lml_buf_push_cstr(ebuf, in_ply)
                ffi.lml_buf_push_cstr(ebuf, mem.literal(": mesh has "))
                ffi.lml_fmt_i64(ebuf, nfaces as i64)
                ffi.lml_buf_push_cstr(ebuf, mem.literal(" faces and so has not been split up.\n"))
                flush_fd(2, ebuf)
                ffi.lml_buf_free(ebuf)
                ffi.lml_ply_triquad_free(mesh)
                ffi.lml_buf_free(base_buf)
                return 0
            }
            let nf64_2: i64 = nfaces as i64
            let mf64_2: i64 = max_faces as i64
            let nm64: i64 = ((nf64_2 + mf64_2) - 1) / mf64_2
            let nmeshes: i32 = nm64 as i32
            ffi.lml_buf_push_cstr(ebuf, in_ply)
            ffi.lml_buf_push_cstr(ebuf, mem.literal(": mesh has "))
            ffi.lml_fmt_i64(ebuf, nf64_2)
            ffi.lml_buf_push_cstr(ebuf, mem.literal(" faces and will be split into "))
            ffi.lml_fmt_i64(ebuf, nm64)
            ffi.lml_buf_push_cstr(ebuf, mem.literal(" meshes.\n"))
            flush_fd(2, ebuf)
            ffi.lml_buf_free(ebuf)
            let nfpm: i32 = nfaces / nmeshes
            let rem: i32 = nfaces % nmeshes
            let rm_bytes0: i64 = nv as i64 << 2
            let rm_bytes: i64 = if rm_bytes0 <= 0 { 4 } else { rm_bytes0 }
            let remap: usize = ffi.lml_alloc_zero(rm_bytes)
            if remap == 0 {
                args_log.err_value(mem.literal("plytool: out of memory\n"))
                ffi.lml_ply_triquad_free(mesh)
                ffi.lml_buf_free(base_buf)
                return 1
            }
            let has_n: bool = n_arr != 0
            let has_uv: bool = uv_arr != 0
            ffi.lml_buf_init(path_buf)
            var mi: i32 = 0
            var exit_mesh_loop: i32 = 0
            var sub_ti: usize = 0
            var sub_p: usize = 0
            var sub_n: usize = 0
            var sub_uv: usize = 0
            var out_path: usize = 0
            loop {
                if !(mi < nmeshes) {
                    exit_mesh_loop = 0
                    break
                }
                mem.fill(remap, 255, rm_bytes as usize)
                let mi_lt_rem: bool = mi < rem
                let extra_before: i32 = if mi_lt_rem { mi } else { rem }
                let extra_here: i32 = mi_lt_rem as i32
                let first_f: i32 = (mi * nfpm) + extra_before
                let last_f: i32 = (first_f + nfpm) + extra_here
                let sub_ni: i32 = (last_f - first_f) * 3
                let sub_ibytes0: i64 = sub_ni as i64 << 2
                let sub_ibytes: i64 = if sub_ibytes0 <= 0 { 4 } else { sub_ibytes0 }
                sub_ti = ffi.lml_alloc_zero(sub_ibytes)
                let max_sv64: i64 = (if sub_ni < nv { sub_ni } else { nv }) as i64
                let svp_b0: i64 = max_sv64 * 12
                let svp_b: i64 = if svp_b0 <= 0 { 12 } else { svp_b0 }
                sub_p = ffi.lml_alloc_zero(svp_b)
                if has_n {
                    let sn_ptr: usize = ffi.lml_alloc_zero(svp_b)
                    sub_n = sn_ptr
                } else {
                    sub_n = 0
                }
                if has_uv {
                    let suv_b0: i64 = max_sv64 << 3
                    let suv_b: i64 = if suv_b0 <= 0 { 8 } else { suv_b0 }
                    let suv_ptr: usize = ffi.lml_alloc_zero(suv_b)
                    sub_uv = suv_ptr
                } else {
                    sub_uv = 0
                }
                let sti_n: bool = sub_ti == 0
                let sp_n: bool = sub_p == 0
                let sn_n: bool = has_n && (sub_n == 0)
                let su_n: bool = has_uv && (sub_uv == 0)
                let sa0: bool = sti_n || sp_n
                if sa0 || (sn_n || su_n) {
                    exit_mesh_loop = 1
                    break
                }
                let vi_start: i32 = first_f * 3
                let vi_end: i32 = last_f * 3
                var vi: i32 = vi_start
                var sub_nv: i32 = 0
                while vi < vi_end {
                    let orig_i: i32 = mem.load_i32(ti_arr + vi as i64 as usize * 4)
                    let oi64: i64 = orig_i as i64
                    let rmp: usize = remap + oi64 as usize * 4
                    let mapped: i32 = mem.load_i32(rmp)
                    var out_idx: i32 = 0
                    var sub_nv1: i32 = 0
                    if mapped != -1 {
                        out_idx = mapped
                        sub_nv1 = sub_nv
                    } else {
                        mem.store_i32(rmp, sub_nv)
                        let snv64: i64 = sub_nv as i64
                        let sb3: i64 = snv64 * 3
                        let ob3: i64 = oi64 * 3
                        mem.copy(sub_p + sb3 as usize * 4, p_arr + ob3 as usize * 4, 12 as usize)
                        if has_n {
                            mem.copy(sub_n + sb3 as usize * 4, n_arr + ob3 as usize * 4, 12 as usize)
                        }
                        if has_uv {
                            let sb2: i64 = snv64 << 1
                            let ob2: i64 = oi64 << 1
                            mem.copy(sub_uv + sb2 as usize * 4, uv_arr + ob2 as usize * 4, 8 as usize)
                        }
                        let sub_nv_inc: i32 = sub_nv + 1
                        out_idx = sub_nv
                        sub_nv1 = sub_nv_inc
                    }
                    mem.store_i32(sub_ti + (vi - vi_start) as i64 as usize * 4, out_idx)
                    let vi1: i32 = vi + 1
                    vi = vi1
                    sub_nv = sub_nv1
                }
                codec.write_tri_quad_mesh(sub, rec.zero_tri_quad_mesh())
                mem.store_i32(sub + layout.TRI_QUAD_MESH_N_VERTICES, sub_nv)
                mem.store_i32(sub + layout.TRI_QUAD_MESH_CAP_VERTICES, sub_nv)
                mem.store_usize(sub + layout.TRI_QUAD_MESH_POSITIONS, sub_p)
                mem.store_usize(sub + layout.TRI_QUAD_MESH_NORMALS, sub_n)
                mem.store_usize(sub + layout.TRI_QUAD_MESH_UV, sub_uv)
                mem.store_i32(sub + layout.TRI_QUAD_MESH_N_TRIANGLES, sub_ni)
                mem.store_i32(sub + layout.TRI_QUAD_MESH_CAP_TRIANGLES, sub_ni)
                mem.store_usize(sub + layout.TRI_QUAD_MESH_TRIANGLES, sub_ti)
                ffi.lml_buf_clear(path_buf)
                ffi.lml_buf_push_cstr(path_buf, base_str)
                ffi.lml_buf_push_u8(path_buf, 45)
                if mi < 100 {
                    ffi.lml_buf_push_u8(path_buf, 48)
                    if mi < 10 {
                        ffi.lml_buf_push_u8(path_buf, 48)
                    }
                }
                ffi.lml_fmt_i64(path_buf, mi as i64)
                ffi.lml_buf_push_cstr(path_buf, mem.literal(".ply"))
                ffi.lml_buf_push_u8(path_buf, 0)
                out_path = mem.load_usize(path_buf + layout.LML_BYTE_BUF_DATA)
                let w_ok: i32 = ffi.lml_ply_triquad_write_file(out_path, sub)
                ffi.lml_ply_triquad_free(sub)
                if w_ok == 0 {
                    exit_mesh_loop = 2
                    break
                }
                let mi1: i32 = mi + 1
                mi = mi1
            }
            match exit_mesh_loop {
                0 => {
                    ffi.lml_buf_free(path_buf)
                    ffi.lml_free(remap)
                    ffi.lml_ply_triquad_free(mesh)
                    ffi.lml_buf_free(base_buf)
                    return 0
                }
                1 => {
                    ffi.lml_free(sub_ti)
                    ffi.lml_free(sub_p)
                    ffi.lml_free(sub_n)
                    ffi.lml_free(sub_uv)
                    args_log.err_value(mem.literal("plytool: out of memory\n"))
                    ffi.lml_buf_free(path_buf)
                    ffi.lml_free(remap)
                    ffi.lml_ply_triquad_free(mesh)
                    ffi.lml_buf_free(base_buf)
                    return 1
                }
                _ => {
                    args_log.err_value(out_path)
                    args_log.err_value(mem.literal(": unable to write PLY file\n"))
                    ffi.lml_buf_free(path_buf)
                    ffi.lml_free(remap)
                    ffi.lml_ply_triquad_free(mesh)
                    ffi.lml_buf_free(base_buf)
                    return 1
                }
            }
        }
        1 => {
            usage_msg2(mem.literal("invalid value for option"), 0)
            return 0
        }
        2 => {
            usage_msg2(mem.literal("missing value for option"), 0)
            return 0
        }
        3 => {
            usage_msg2(arg, mem.literal(": unknown option"))
            return 0
        }
        4 => {
            usage_msg2(arg, mem.literal(": unexpected argument"))
            return 0
        }
        _ => {
            usage_msg2(mem.literal("invalid numeric parameter"), 0)
            return 0
        }
    }
}

fn cmd_displace(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let opt_val: usize = mem.stack(8, 8)
    let tmp_f64: usize = mem.stack(8, 8)
    let tmp_endp: usize = mem.stack(8, 8)
    let mesh: usize = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.store_i32(idx, 2)
    var fname: usize = 0
    var img_fn: usize = 0
    var out_fn: usize = 0
    var scale: f32 = 1.0 as f32
    var uv_scale: f32 = 1.0 as f32
    var edge_len: f32 = 1.0 as f32
    var exit_arg_loop: i32 = 0
    var arg: usize = 0
    loop {
        let ci: i32 = mem.load_i32(idx)
        if !(ci < argc) {
            exit_arg_loop = 0
            break
        }
        let m0: i32 = match_opt(argv, argc, idx, mem.literal("scale"), opt_val)
        if m0 == -2 {
            exit_arg_loop = 1
            break
        }
        if m0 < 0 {
            exit_arg_loop = 2
            break
        }
        var fname_n: usize = 0
        var img_fn_n: usize = 0
        var out_fn_n: usize = 0
        var scale_n: f32 = 0.0
        var uv_scale_n: f32 = 0.0
        var edge_len_n: f32 = 0.0
        if m0 > 0 {
            let s0: usize = mem.load_usize(opt_val)
            let ok0: i32 = ffi.lml_parse_f64(s0, tmp_endp, tmp_f64)
            if ok0 == 0 {
                exit_arg_loop = 5
                break
            }
            let ep0: usize = mem.load_usize(tmp_endp)
            if ep0 == 0 {
                exit_arg_loop = 5
                break
            }
            let ec0: u8 = mem.load_u8(ep0)
            let eb0: bool = ec0 != 0
            let d0: f64 = mem.load_f64(tmp_f64)
            let f0: f32 = d0 as f32
            let af0: f64 = ffi.fabs_f64(d0)
            let d0_nf: bool = !(af0 < mem.f64_from_bits(0x7ff0000000000000))
            let f0_nf: bool = !(f0 < mem.f32_from_bits(0x7f800000))
            let f0_nnf: bool = !(f0 > mem.f32_from_bits(0xff800000))
            let sc_b0: bool = eb0 || d0_nf
            if sc_b0 || (f0_nf || f0_nnf) {
                exit_arg_loop = 5
                break
            }
            fname_n = fname
            img_fn_n = img_fn
            out_fn_n = out_fn
            scale_n = f0
            uv_scale_n = uv_scale
            edge_len_n = edge_len
        } else {
            let m1: i32 = match_opt(argv, argc, idx, mem.literal("uvscale"), opt_val)
            if m1 == -2 {
                exit_arg_loop = 1
                break
            }
            if m1 < 0 {
                exit_arg_loop = 2
                break
            }
            if m1 > 0 {
                let s1: usize = mem.load_usize(opt_val)
                let ok1: i32 = ffi.lml_parse_f64(s1, tmp_endp, tmp_f64)
                if ok1 == 0 {
                    exit_arg_loop = 5
                    break
                }
                let ep1: usize = mem.load_usize(tmp_endp)
                if ep1 == 0 {
                    exit_arg_loop = 5
                    break
                }
                let ec1: u8 = mem.load_u8(ep1)
                let eb1: bool = ec1 != 0
                let d1: f64 = mem.load_f64(tmp_f64)
                let f1: f32 = d1 as f32
                let af1: f64 = ffi.fabs_f64(d1)
                let d1_nf: bool = !(af1 < mem.f64_from_bits(0x7ff0000000000000))
                let f1_nf: bool = !(f1 < mem.f32_from_bits(0x7f800000))
                let f1_nnf: bool = !(f1 > mem.f32_from_bits(0xff800000))
                let uvs_b0: bool = eb1 || d1_nf
                if uvs_b0 || (f1_nf || f1_nnf) {
                    exit_arg_loop = 5
                    break
                }
                fname_n = fname
                img_fn_n = img_fn
                out_fn_n = out_fn
                scale_n = scale
                uv_scale_n = f1
                edge_len_n = edge_len
            } else {
                let m2: i32 = match_opt(argv, argc, idx, mem.literal("edge-length"), opt_val)
                if m2 == -2 {
                    exit_arg_loop = 1
                    break
                }
                if m2 < 0 {
                    exit_arg_loop = 2
                    break
                }
                if m2 > 0 {
                    let s2: usize = mem.load_usize(opt_val)
                    let ok2: i32 = ffi.lml_parse_f64(s2, tmp_endp, tmp_f64)
                    if ok2 == 0 {
                        exit_arg_loop = 5
                        break
                    }
                    let ep2: usize = mem.load_usize(tmp_endp)
                    if ep2 == 0 {
                        exit_arg_loop = 5
                        break
                    }
                    let ec2: u8 = mem.load_u8(ep2)
                    if ec2 != 0 {
                        exit_arg_loop = 5
                        break
                    }
                    let d2: f64 = mem.load_f64(tmp_f64)
                    let f2: f32 = d2 as f32
                    let el_gt0: bool = f2 > 0.0 as f32
                    if !(el_gt0 && (f2 < mem.f32_from_bits(0x7f800000))) {
                        exit_arg_loop = 6
                        break
                    }
                    fname_n = fname
                    img_fn_n = img_fn
                    out_fn_n = out_fn
                    scale_n = scale
                    uv_scale_n = uv_scale
                    edge_len_n = f2
                } else {
                    let m3: i32 = match_opt(argv, argc, idx, mem.literal("image"), opt_val)
                    if m3 == -2 {
                        exit_arg_loop = 1
                        break
                    }
                    if m3 < 0 {
                        exit_arg_loop = 2
                        break
                    }
                    if m3 > 0 {
                        let s3: usize = mem.load_usize(opt_val)
                        fname_n = fname
                        img_fn_n = s3
                        out_fn_n = out_fn
                        scale_n = scale
                        uv_scale_n = uv_scale
                        edge_len_n = edge_len
                    } else {
                        let m4: i32 = match_opt(argv, argc, idx, mem.literal("outfile"), opt_val)
                        if m4 == -2 {
                            exit_arg_loop = 1
                            break
                        }
                        if m4 < 0 {
                            exit_arg_loop = 2
                            break
                        }
                        if m4 > 0 {
                            let s4: usize = mem.load_usize(opt_val)
                            fname_n = fname
                            img_fn_n = img_fn
                            out_fn_n = s4
                            scale_n = scale
                            uv_scale_n = uv_scale
                            edge_len_n = edge_len
                        } else {
                            arg = mem.load_usize(argv + ci as i64 as usize * 8)
                            let ac0: u8 = mem.load_u8(arg)
                            if ac0 == 45 {
                                exit_arg_loop = 3
                                break
                            }
                            if fname != 0 {
                                exit_arg_loop = 4
                                break
                            }
                            fname_n = arg
                            img_fn_n = img_fn
                            out_fn_n = out_fn
                            scale_n = scale
                            uv_scale_n = uv_scale
                            edge_len_n = edge_len
                        }
                    }
                }
            }
        }
        let ci_c: i32 = mem.load_i32(idx)
        mem.store_i32(idx, ci_c + 1)
        fname = fname_n
        img_fn = img_fn_n
        out_fn = out_fn_n
        scale = scale_n
        uv_scale = uv_scale_n
        edge_len = edge_len_n
    }
    match exit_arg_loop {
        0 => {
            if fname == 0 {
                usage_msg2(mem.literal("must specify source PLY filename."), 0)
                return 0
            }
            if out_fn == 0 {
                usage_msg2(mem.literal("must specify output PLY filename."), 0)
                return 0
            }
            if img_fn == 0 {
                usage_msg2(mem.literal("must specify image displacement map."), 0)
                return 0
            }
            let m_ok: i32 = ffi.lml_ply_triquad_read_file(fname, mesh)
            if m_ok == 0 {
                args_log.err_value(fname)
                args_log.err_value(mem.literal(": unable to read PLY file\n"))
                return 1
            }
            codec.write_pbrt_image(img, rec.zero_pbrt_image())
            let i_ok: i32 = image_io.image_read(img_fn, img)
            if i_ok == 0 {
                ffi.lml_ply_triquad_free(mesh)
                args_log.err_value(img_fn)
                args_log.err_value(mem.literal(": unable to read image file\n"))
                return 1
            }
            let uv: usize = mem.load_usize(mesh + layout.TRI_QUAD_MESH_UV)
            if uv == 0 {
                args_log.err_value(mem.literal("Vertex uvs are currently required by Displace(). Sorry.\n"))
                ffi.lml_img_free(img)
            } else {
                ffi.lml_parallel_init(0)
                image_io.ensure_io_hooks()
                let d_ok: i32 = ffi.lml_mesh_displace_triquad_from_image_inplace(mesh, img, scale, uv_scale, edge_len)
                ffi.lml_parallel_cleanup()
                ffi.lml_img_free(img)
                if d_ok != 0 {
                    let w_ok: i32 = ffi.lml_ply_triquad_write_file(out_fn, mesh)
                    ffi.lml_ply_triquad_free(mesh)
                    if w_ok != 0 {
                        return 0
                    }
                    args_log.err_value(out_fn)
                    args_log.err_value(mem.literal(": unable to write PLY file\n"))
                    return 1
                }
            }
            ffi.lml_ply_triquad_free(mesh)
            return 1
        }
        1 => {
            usage_msg2(mem.literal("invalid value for option"), 0)
            return 0
        }
        2 => {
            usage_msg2(mem.literal("missing value for option"), 0)
            return 0
        }
        3 => {
            usage_msg2(arg, mem.literal(": unknown option"))
            return 0
        }
        4 => {
            usage_msg2(arg, mem.literal(": unexpected argument"))
            return 0
        }
        5 => {
            usage_msg2(mem.literal("invalid numeric parameter"), 0)
            return 0
        }
        _ => {
            usage_msg2(mem.literal("--edge-length must be positive"), 0)
            return 0
        }
    }
}

pub fn entry() -> i32 {
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    if argc < 2 {
        args_log.out(mem.literal("plytool provides a number of operations on PLY meshes.\n\nusage: plytool <command> [options]\n\nwhere <command> is:\n\ncat: Print a text representation of the mesh.\n\ndisplace: Apply displacement mapping to a mesh.\n\ninfo: Print general information about the mesh.\n\nsplit: Split the mesh into multiple PLY files.\n\n\"plytool help <command>\" provides detailed information about <command>.\n"))
        return 0
    }
    let cmd: usize = mem.load_usize(argv + 8)
    let e_help: i32 = ffi.lml_str_eq(cmd, mem.literal("help"))
    if e_help != 0 {
        let rh: i32 = cmd_help(argc, argv)
        return rh
    }
    let e_cat: i32 = ffi.lml_str_eq(cmd, mem.literal("cat"))
    if e_cat != 0 {
        let rc: i32 = cmd_cat(argc, argv)
        return rc
    }
    let e_info: i32 = ffi.lml_str_eq(cmd, mem.literal("info"))
    if e_info != 0 {
        let ri: i32 = cmd_info(argc, argv)
        return ri
    }
    let e_split: i32 = ffi.lml_str_eq(cmd, mem.literal("split"))
    if e_split != 0 {
        let rs: i32 = cmd_split(argc, argv)
        return rs
    }
    let e_disp: i32 = ffi.lml_str_eq(cmd, mem.literal("displace"))
    if e_disp != 0 {
        let rd: i32 = cmd_displace(argc, argv)
        return rd
    }
    usage_msg2(cmd, mem.literal(": command unknown"))
    return 0
}
