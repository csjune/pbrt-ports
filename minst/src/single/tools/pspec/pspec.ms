use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use runtime.args_log
use std.native as mem
use tables.pspec_tables
use tools.pspec.samplers

// Write 1-channel Float32 OpenEXR power spectrum via lml-ext/img + lml-ext/exr + lml/fs
fn write_pspec_exr(path: usize, pixels: usize, res: i32) -> i32 {
    let img: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let exr_buf: usize = mem.stack(8, 8)
    let exr_len: usize = mem.stack(8, 8)
    let ok_i: i32 = ffi.lml_img_init(img, res, res, 1, 2, 0)
    if ok_i == 0 {
        return 0
    }
    let dpix: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    let blen: i64 = mem.load_i64(img + layout.LML_IMAGE_BYTES)
    mem.copy(dpix, pixels, blen as usize)
    mem.store_usize(exr_buf, 0)
    mem.store_i64(exr_len, 0)
    let ok_e: i32 = ffi.lml_exr_encode(img, exr_buf, exr_len)
    ffi.lml_img_free(img)
    if ok_e == 0 {
        return 0
    }
    let ebuf: usize = mem.load_usize(exr_buf)
    let elen: i64 = mem.load_i64(exr_len)
    let wrc: i32 = ffi.lml_fs_write_file_direct_status(path, ebuf, elen)
    ffi.lml_free(ebuf)
    return (wrc == 0) as i32
}

fn pspec_write_all_fd(fd: i64, buf: usize, len_value: i64) -> i32 {
    var off: i64 = 0
    var exit_loop: i32 = 0
    loop {
        if off >= len_value {
            exit_loop = 0
            break
        }
        let rem: i64 = len_value - off
        let chunk: i64 = if rem > 1073741824 { 1073741824 } else { rem }
        let w: i64 = ffi.lml_fs_write(fd, buf + off as usize, chunk)
        let bad_lo: bool = w <= 0
        if bad_lo || (w > chunk) {
            exit_loop = 1
            break
        }
        let off_n: i64 = off + w
        off = off_n
    }
    return (exit_loop == 0) as i32
}

fn print_usage(msg0: usize, msg1: usize) {
    args_log.err_value(mem.literal("\n"))
    if msg0 != 0 {
        args_log.err_value(mem.literal("pspec: "))
        args_log.err_value(msg0)
        if msg1 != 0 {
            args_log.err_value(msg1)
        }
        args_log.err_value(mem.literal("\n\n"))
    }
    args_log.err_value(pspec_tables.s_usage_3())
}

// Safe fixed-6 double formatter (handles NaN, Inf, and |v| >= 1e12 without UB)
fn fmt_u64(buf: usize, v: i64) {
    let tmp: usize = mem.stack(24, 1)
    if v == 0 {
        ffi.lml_buf_push_u8(buf, 48)
        return
    }
    var cur: i64 = v
    var n: i64 = 0
    var i: i64 = 0
    loop {
        let q: i64 = (cur as u64 / 10 as u64) as i64
        mem.store_u8(tmp + n as usize, ((cur as u64 % 10 as u64) as i64 + 48) as u8)
        let n1: i64 = n + 1
        if q == 0 {
            i = n1
            break
        }
        cur = q
        n = n1
    }
    loop {
        let im1: i64 = i - 1
        let rc: u8 = mem.load_u8(tmp + im1 as usize)
        ffi.lml_buf_push_u8(buf, rc)
        if im1 == 0 {
            break
        }
        i = im1
    }
}

fn fmt_f64_fixed6(buf: usize, v: f64) {
    if v != v || v != v {
        ffi.lml_buf_push_cstr(buf, mem.literal("NaN"))
        return
    }
    let bits: i64 = mem.f64_bits(v) as i64
    let is_neg: bool = bits < 0
    let abs_bits: i64 = bits & 9223372036854775807
    let av: f64 = mem.f64_from_bits(abs_bits as u64)
    if abs_bits == 9218868437227405312 {
        if is_neg {
            ffi.lml_buf_push_u8(buf, 45)
        }
        ffi.lml_buf_push_cstr(buf, mem.literal("Inf"))
        return
    }
    if av < 1000000000000.0 {
        ffi.lml_fmt_f64(buf, v, 6)
        return
    }
    if is_neg {
        ffi.lml_buf_push_u8(buf, 45)
    }
    if !(av < 4503599627370496.0) {
        if av < 1e+19 {
            fmt_u64(buf, av as u64 as i64)
            ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
            return
        }
        var hv: f64 = av
        var zcnt: i32 = 0
        while hv >= 1e+18 {
            let hv_n: f64 = hv / 10.0
            let zcnt1: i32 = zcnt + 1
            hv = hv_n
            zcnt = zcnt1
        }
        fmt_u64(buf, hv as u64 as i64)
        var zi: i32 = 0
        while zi < zcnt {
            ffi.lml_buf_push_u8(buf, 48)
            let zi1: i32 = zi + 1
            zi = zi1
        }
        ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
        return
    }
    let fl: f64 = ffi.floor_f64(av)
    let frac_i0: i64 = (((av - fl) * 1000000.0) + 0.5) as u64 as i64
    let ip_i0: i64 = fl as u64 as i64
    let carry: bool = frac_i0 as u64 >= 1000000 as u64
    let ip_i1: i64 = ip_i0 + 1
    let frac_i1: i64 = frac_i0 - 1000000
    let ip_f: i64 = if carry { ip_i1 } else { ip_i0 }
    let frac_f: i64 = if carry { frac_i1 } else { frac_i0 }
    fmt_u64(buf, ip_f)
    ffi.lml_buf_push_u8(buf, 46)
    var fd: i64 = 100000
    var frem: i64 = frac_f
    loop {
        let fdig: i64 = (frem as u64 / fd as u64) as i64
        let frem_next: i64 = (frem as u64 % fd as u64) as i64
        ffi.lml_buf_push_u8(buf, (fdig + 48) as u8)
        let fd_next: i64 = (fd as u64 / 10 as u64) as i64
        if fd_next == 0 {
            break
        }
        fd = fd_next
        frem = frem_next
    }
}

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

fn lookup_sampler(name: usize) -> i32 {
    let c0: i32 = ffi.lml_str_eq(name, mem.literal("grid"))
    if c0 != 0 {
        return 0
    }
    let c1: i32 = ffi.lml_str_eq(name, mem.literal("lhs"))
    if c1 != 0 {
        return 1
    }
    let c2: i32 = ffi.lml_str_eq(name, mem.literal("halton"))
    if c2 != 0 {
        return 2
    }
    let c3: i32 = ffi.lml_str_eq(name, mem.literal("halton.permutedigits"))
    if c3 != 0 {
        return 3
    }
    let c4: i32 = ffi.lml_str_eq(name, mem.literal("halton.owen"))
    if c4 != 0 {
        return 4
    }
    let c5: i32 = ffi.lml_str_eq(name, mem.literal("independent"))
    if c5 != 0 {
        return 5
    }
    let c6: i32 = ffi.lml_str_eq(name, mem.literal("stratified"))
    if c6 != 0 {
        return 6
    }
    let c7: i32 = ffi.lml_str_eq(name, mem.literal("pmj02bn"))
    if c7 != 0 {
        return 7
    }
    let c8: i32 = ffi.lml_str_eq(name, mem.literal("sobol"))
    if c8 != 0 {
        return 8
    }
    let c9: i32 = ffi.lml_str_eq(name, mem.literal("sobol.permutedigits"))
    if c9 != 0 {
        return 9
    }
    let c10: i32 = ffi.lml_str_eq(name, mem.literal("sobol.fastowen"))
    if c10 != 0 {
        return 10
    }
    let c11: i32 = ffi.lml_str_eq(name, mem.literal("sobol.owen"))
    if c11 != 0 {
        return 11
    }
    let c12: i32 = ffi.lml_str_eq(name, mem.literal("sobol.z"))
    if c12 != 0 {
        return 12
    }
    let c13: i32 = ffi.lml_str_eq(name, mem.literal("stdin.binary"))
    if c13 != 0 {
        return 13
    }
    let c14: i32 = ffi.lml_str_eq(name, mem.literal("stdin.dat"))
    if c14 != 0 {
        return 14
    }
    let c15: i32 = ffi.lml_str_eq(name, mem.literal("cwd.pts"))
    return if c15 != 0 { 15 } else { -1 }
}

fn dft_worker(y_start: i64, y_end: i64, tid: i32, vctx: usize) {
    let sv: usize = mem.stack(4, 4)
    let cv: usize = mem.stack(4, 4)
    let pspec: usize = mem.load_usize(vctx + layout.DFT_CTX_POWER_SPECTRUM)
    let pts: usize = mem.load_usize(vctx + layout.DFT_CTX_POINTS)
    let res: i32 = mem.load_i32(vctx + layout.DFT_CTX_RESOLUTION)
    let npts: i32 = mem.load_i32(vctx + layout.DFT_CTX_COUNT)
    let half: i32 = res / 2
    let res64: i64 = res as i64
    let npts64: i64 = npts as i64
    var y: i64 = y_start
    while y < y_end {
        let wy: f32 = (y as i32 - half) as f32
        let row_base: i64 = y * res64
        var x: i32 = 0
        while x < res {
            let wx: f32 = (x - half) as f32
            var k: i64 = 0
            var usum: f32 = 0.0 as f32
            var vsum: f32 = 0.0 as f32
            while k < npts64 {
                let kb: i64 = k << 1
                let kb1: i64 = kb + 1
                let u0: f32 = mem.load_f32(pts + kb as usize * 4)
                let u1: f32 = mem.load_f32(pts + kb1 as usize * 4)
                let m0: f32 = wx * u0
                ffi.lml_sincosf(-6.2831855 as f32 * (m0 + (wy * u1)), sv, cv)
                let s_val: f32 = mem.load_f32(sv)
                let c_val: f32 = mem.load_f32(cv)
                let usum1: f32 = usum + c_val
                let vsum1: f32 = vsum + s_val
                let k1: i64 = k + 1
                k = k1
                usum = usum1
                vsum = vsum1
            }
            let u2: f32 = usum * usum
            let pwr: f32 = u2 + (vsum * vsum)
            let pix_p: usize = pspec + (row_base + x as i64) as usize * 4
            let old: f32 = mem.load_f32(pix_p)
            mem.store_f32(pix_p, old + pwr)
            let x1: i32 = x + 1
            x = x1
        }
        let y1: i64 = y + 1
        y = y1
    }
}

fn norm_worker(y_start: i64, y_end: i64, tid: i32, vctx: usize) {
    let pspec: usize = mem.load_usize(vctx + layout.NORM_CTX_POWER_SPECTRUM)
    let denom: f32 = mem.load_f32(vctx + layout.NORM_CTX_DENOMINATOR)
    let res: i32 = mem.load_i32(vctx + layout.NORM_CTX_RESOLUTION)
    let res64: i64 = res as i64
    var y: i64 = y_start
    while y < y_end {
        let rb: i64 = y * res64
        var x: i64 = 0
        while x < res64 {
            let pp: usize = pspec + (rb + x) as usize * 4
            let v: f32 = mem.load_f32(pp)
            mem.store_f32(pp, v / denom)
            let x1: i64 = x + 1
            x = x1
        }
        let y1: i64 = y + 1
        y = y1
    }
}

pub fn entry() -> i32 {
    let idx: usize = mem.stack(4, 4)
    let opt_val: usize = mem.stack(8, 8)
    let tmp_i64: usize = mem.stack(8, 8)
    let tmp_endp: usize = mem.stack(8, 8)
    let out_cnt: usize = mem.stack(4, 4)
    let dft_ctx: usize = mem.stack(layout.DFT_CTX_SIZE, 8)
    let norm_ctx: usize = mem.stack(layout.NORM_CTX_SIZE, 8)
    let base_buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let path_buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let txt_buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    if argc < 2 {
        print_usage(0, 0)
        return 1
    }
    mem.store_i32(idx, 1)
    var sname: usize = 0
    var npts: i32 = 1024
    var nsets: i32 = 0
    var nsets_set: i32 = 0
    var res: i32 = 1500
    var outbase: usize = 0
    var exit_arg_loop: i32 = 0
    var arg: usize = 0
    loop {
        let ci: i32 = mem.load_i32(idx)
        if !(ci < argc) {
            exit_arg_loop = 0
            break
        }
        let m0: i32 = match_opt(argv, argc, idx, mem.literal("npoints"), opt_val)
        if m0 == -2 {
            exit_arg_loop = 1
            break
        }
        if m0 < 0 {
            exit_arg_loop = 2
            break
        }
        var sname_n: usize = 0
        var npts_n: i32 = 0
        var nsets_n: i32 = 0
        var nsets_set_n: i32 = 0
        var res_n: i32 = 0
        var outbase_n: usize = 0
        if m0 > 0 {
            let s0: usize = mem.load_usize(opt_val)
            let ok0: i32 = ffi.lml_parse_i64(s0, tmp_endp, tmp_i64)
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
            let v0_64: i64 = mem.load_i64(tmp_i64)
            let v0_lo: bool = v0_64 < -2147483648
            if eb0 || (v0_lo || (v0_64 > 2147483647)) {
                exit_arg_loop = 5
                break
            }
            let v0: i32 = v0_64 as i32
            sname_n = sname
            npts_n = v0
            nsets_n = nsets
            nsets_set_n = nsets_set
            res_n = res
            outbase_n = outbase
        } else {
            let m1: i32 = match_opt(argv, argc, idx, mem.literal("resolution"), opt_val)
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
                let ok1: i32 = ffi.lml_parse_i64(s1, tmp_endp, tmp_i64)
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
                let v1_64: i64 = mem.load_i64(tmp_i64)
                let v1_lo: bool = v1_64 < -2147483648
                if eb1 || (v1_lo || (v1_64 > 2147483647)) {
                    exit_arg_loop = 5
                    break
                }
                let v1: i32 = v1_64 as i32
                sname_n = sname
                npts_n = npts
                nsets_n = nsets
                nsets_set_n = nsets_set
                res_n = v1
                outbase_n = outbase
            } else {
                let m2: i32 = match_opt(argv, argc, idx, mem.literal("outbase"), opt_val)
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
                    sname_n = sname
                    npts_n = npts
                    nsets_n = nsets
                    nsets_set_n = nsets_set
                    res_n = res
                    outbase_n = s2
                } else {
                    let m3: i32 = match_opt(argv, argc, idx, mem.literal("nsets"), opt_val)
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
                        let ok3: i32 = ffi.lml_parse_i64(s3, tmp_endp, tmp_i64)
                        if ok3 == 0 {
                            exit_arg_loop = 5
                            break
                        }
                        let ep3: usize = mem.load_usize(tmp_endp)
                        if ep3 == 0 {
                            exit_arg_loop = 5
                            break
                        }
                        let ec3: u8 = mem.load_u8(ep3)
                        let eb3: bool = ec3 != 0
                        let v3_64: i64 = mem.load_i64(tmp_i64)
                        let v3_lo: bool = v3_64 < -2147483648
                        if eb3 || (v3_lo || (v3_64 > 2147483647)) {
                            exit_arg_loop = 5
                            break
                        }
                        let v3: i32 = v3_64 as i32
                        sname_n = sname
                        npts_n = npts
                        nsets_n = v3
                        nsets_set_n = 1
                        res_n = res
                        outbase_n = outbase
                    } else {
                        arg = mem.load_usize(argv + ci as i64 as usize * 8)
                        if sname != 0 {
                            exit_arg_loop = 3
                            break
                        }
                        let c0: u8 = mem.load_u8(arg)
                        if c0 == 45 {
                            exit_arg_loop = 4
                            break
                        }
                        sname_n = arg
                        npts_n = npts
                        nsets_n = nsets
                        nsets_set_n = nsets_set
                        res_n = res
                        outbase_n = outbase
                    }
                }
            }
        }
        let ci_c: i32 = mem.load_i32(idx)
        mem.store_i32(idx, ci_c + 1)
        sname = sname_n
        npts = npts_n
        nsets = nsets_n
        nsets_set = nsets_set_n
        res = res_n
        outbase = outbase_n
    }
    match exit_arg_loop {
        0 => {
            if sname == 0 {
                print_usage(mem.literal("Must specify name of sampler.\n"), 0)
                return 1
            }
            let bad_res0: bool = res <= 0
            if bad_res0 || (res > 2147483646) {
                print_usage(mem.literal("resolution must be positive"), 0)
                return 1
            }
            if npts <= 0 {
                print_usage(mem.literal("npoints must be positive"), 0)
                return 1
            }
            let ns_explicit: bool = nsets_set != 0
            if ns_explicit && (nsets < 0) {
                print_usage(mem.literal("nsets must be non-negative"), 0)
                return 1
            }
            let sid: i32 = lookup_sampler(sname)
            if sid < 0 {
                print_usage(sname, mem.literal(": sampler unknown"))
                return 1
            }
            let is_io_sm: bool = sid >= 13
            let is_proc_sm: bool = !is_io_sm
            let ns_le0: bool = nsets <= 0
            if (ns_explicit && is_proc_sm) && ns_le0 {
                print_usage(mem.literal("nsets must be positive"), 0)
                return 1
            }
            let is_ev: bool = (res & 1) == 0
            let res_odd: i32 = if is_ev { res + 1 } else { res }
            let ns_unset: bool = nsets_set == 0
            let nsets_use: i32 = if ns_unset { if is_io_sm { 0 } else { 4 } } else { nsets }
            let res64: i64 = res_odd as i64
            let m_npix: rec.I64FlagResult = vec.umul_with_overflow_i64(res64, res64)
            let m_pb: rec.I64FlagResult = vec.umul_with_overflow_i64(m_npix.value, 4)
            let pbytes: i64 = m_pb.value
            let pb_neg: bool = pbytes < 0
            if (m_npix.flag || m_pb.flag) || pb_neg {
                args_log.err_value(mem.literal("pspec: out of memory\n"))
                return 1
            }
            let pspec: usize = ffi.lml_alloc_zero(pbytes)
            let npts64: i64 = npts as i64
            let pts: usize = ffi.lml_alloc_zero(npts64 << 3)
            let ps_null: bool = pspec == 0
            if ps_null || (pts == 0) {
                ffi.lml_free(pspec)
                ffi.lml_free(pts)
                args_log.err_value(mem.literal("pspec: out of memory\n"))
                return 1
            }
            ffi.lml_parallel_init(0)
            var act_ns: i32 = 0
            var tot_pts: i64 = 0
            var final_ns: i32 = 0
            var final_pts: i64 = 0
            loop {
                let mb: i64 = ffi.lml_mix_bits(act_ns as i64)
                let got: i32 = samplers.pspec_generate_samples(sid, npts, act_ns, mb as i32, pts, out_cnt)
                if got == 0 {
                    final_ns = act_ns
                    final_pts = tot_pts
                    break
                }
                let act_ns1: i32 = act_ns + 1
                let gen_n: i32 = mem.load_i32(out_cnt)
                let tot_pts1: i64 = tot_pts + gen_n as i64
                mem.store_usize(dft_ctx + layout.DFT_CTX_POWER_SPECTRUM, pspec)
                mem.store_usize(dft_ctx + layout.DFT_CTX_POINTS, pts)
                mem.store_i32(dft_ctx + layout.DFT_CTX_RESOLUTION, res_odd)
                mem.store_i32(dft_ctx + layout.DFT_CTX_COUNT, gen_n)
                ffi.lml_parallel_for(0, res64, 1, mem.function(dft_worker), dft_ctx)
                let has_lim: bool = nsets_use != 0
                if has_lim && (act_ns1 == nsets_use) {
                    final_ns = act_ns1
                    final_pts = tot_pts1
                    break
                }
                act_ns = act_ns1
                tot_pts = tot_pts1
            }
            if final_pts > 0 {
                mem.store_usize(norm_ctx + layout.NORM_CTX_POWER_SPECTRUM, pspec)
                mem.store_f32(norm_ctx + layout.NORM_CTX_DENOMINATOR, final_pts as f32)
                mem.store_i32(norm_ctx + layout.NORM_CTX_RESOLUTION, res_odd)
                ffi.lml_parallel_for(0, res64, 16, mem.function(norm_worker), norm_ctx)
            }
            ffi.lml_buf_init(base_buf)
            if outbase != 0 {
                ffi.lml_buf_push_cstr(base_buf, outbase)
            } else {
                ffi.lml_buf_push_cstr(base_buf, sname)
                ffi.lml_buf_push_u8(base_buf, 45)
                ffi.lml_fmt_i64(base_buf, npts64)
                ffi.lml_buf_push_cstr(base_buf, mem.literal("pts-"))
                ffi.lml_fmt_i64(base_buf, final_ns as i64)
                ffi.lml_buf_push_cstr(base_buf, mem.literal("sets"))
            }
            ffi.lml_buf_push_u8(base_buf, 0)
            let base_str: usize = mem.load_usize(base_buf + layout.LML_BYTE_BUF_DATA)
            ffi.lml_buf_init(path_buf)
            ffi.lml_buf_push_cstr(path_buf, base_str)
            ffi.lml_buf_push_cstr(path_buf, mem.literal(".exr"))
            ffi.lml_buf_push_u8(path_buf, 0)
            let pdp: usize = path_buf + layout.LML_BYTE_BUF_DATA
            let exr_path: usize = mem.load_usize(pdp)
            let exr_ok: i32 = write_pspec_exr(exr_path, pspec, res_odd)
            if exr_ok == 0 {
                args_log.err_value(mem.literal("pspec: could not write EXR output\n"))
                ffi.lml_buf_free(path_buf)
                ffi.lml_buf_free(base_buf)
                ffi.lml_free(pts)
                ffi.lml_free(pspec)
                ffi.lml_parallel_cleanup()
                return 1
            }
            let half: i32 = res_odd / 2
            let hbytes0: i64 = half as i64 << 2
            let hbytes: i64 = if hbytes0 <= 0 { 4 } else { hbytes0 }
            let sum_p: usize = ffi.lml_alloc_zero(hbytes)
            let cnt_p: usize = ffi.lml_alloc_zero(hbytes)
            let sp_null: bool = sum_p == 0
            if sp_null || (cnt_p == 0) {
                ffi.lml_free(sum_p)
                ffi.lml_free(cnt_p)
                ffi.lml_buf_free(path_buf)
                ffi.lml_buf_free(base_buf)
                ffi.lml_free(pts)
                ffi.lml_free(pspec)
                ffi.lml_parallel_cleanup()
                args_log.err_value(mem.literal("pspec: out of memory\n"))
                return 1
            }
            var ry: i32 = 0
            while ry < res_odd {
                var rx: i32 = 0
                while rx < res_odd {
                    let dx0: i32 = rx - half
                    let dy0: i32 = ry - half
                    let dxn: bool = dx0 < 0
                    let dyn: bool = dy0 < 0
                    let ndx: i32 = 0 - dx0
                    let ndy: i32 = 0 - dy0
                    let dx: i32 = if dxn { ndx } else { dx0 }
                    let dy: i32 = if dyn { ndy } else { dy0 }
                    let dz0: bool = dx == 0
                    if !(dz0 && (dy == 0)) {
                        let dx64: i64 = dx as i64
                        let dy64: i64 = dy as i64
                        let dx2: i64 = dx64 * dx64
                        let sq_d: f64 = ffi.sqrt_f64((dx2 + (dy64 * dy64)) as f64)
                        let bkt: i32 = sq_d as i32
                        if !(bkt >= half) {
                            let pv: f32 = mem.load_f32(pspec + ((ry as i64 * res64) + rx as i64) as usize * 4)
                            let b64: i64 = bkt as i64
                            let sp: usize = sum_p + b64 as usize * 4
                            let cp: usize = cnt_p + b64 as usize * 4
                            let old_s: f32 = mem.load_f32(sp)
                            let old_c: i32 = mem.load_i32(cp)
                            let new_s: f32 = old_s + pv
                            let new_c: i32 = old_c + 1
                            mem.store_f32(sp, new_s)
                            mem.store_i32(cp, new_c)
                        }
                    }
                    let rx1: i32 = rx + 1
                    rx = rx1
                }
                let ry1: i32 = ry + 1
                ry = ry1
            }
            ffi.lml_buf_clear(path_buf)
            ffi.lml_buf_push_cstr(path_buf, base_str)
            ffi.lml_buf_push_cstr(path_buf, mem.literal(".txt"))
            ffi.lml_buf_push_u8(path_buf, 0)
            let txt_path: usize = mem.load_usize(pdp)
            let tfd: i64 = ffi.lml_fs_open(txt_path, 1, 420)
            if tfd < 0 {
                args_log.err_value(txt_path)
                args_log.err_value(mem.literal("could not open .txt output\n"))
                ffi.lml_buf_free(path_buf)
                ffi.lml_buf_free(base_buf)
                ffi.lml_free(sum_p)
                ffi.lml_free(cnt_p)
                ffi.lml_free(pts)
                ffi.lml_free(pspec)
                ffi.lml_parallel_cleanup()
                return 1
            }
            ffi.lml_buf_init(txt_buf)
            var ti: i32 = 1
            while ti < half {
                let ti64: i64 = ti as i64
                let sv_t: f32 = mem.load_f32(sum_p + ti64 as usize * 4)
                let cv_t: i32 = mem.load_i32(cnt_p + ti64 as usize * 4)
                ffi.lml_fmt_i64(txt_buf, ti64)
                ffi.lml_buf_push_u8(txt_buf, 32)
                fmt_f64_fixed6(txt_buf, (sv_t / cv_t as f32) as f64)
                ffi.lml_buf_push_u8(txt_buf, 10)
                let ti1: i32 = ti + 1
                ti = ti1
            }
            let tdata: usize = mem.load_usize(txt_buf + layout.LML_BYTE_BUF_DATA)
            let tlen32: i32 = mem.load_i32(txt_buf + layout.LML_BYTE_BUF_LENGTH)
            let twr: i32 = pspec_write_all_fd(tfd, tdata, tlen32 as i64)
            let cl_t: i32 = ffi.lml_fs_close(tfd)
            ffi.lml_buf_free(txt_buf)
            ffi.lml_buf_free(path_buf)
            ffi.lml_buf_free(base_buf)
            ffi.lml_free(sum_p)
            ffi.lml_free(cnt_p)
            ffi.lml_free(pts)
            ffi.lml_free(pspec)
            ffi.lml_parallel_cleanup()
            let twr_ok: bool = twr != 0
            if twr_ok && (cl_t >= 0) {
                return 0
            }
            args_log.err_value(mem.literal("could not write .txt output\n"))
            return 1
        }
        1 => {
            print_usage(mem.literal("invalid value for option"), 0)
            return 1
        }
        2 => {
            print_usage(mem.literal("missing value for option"), 0)
            return 1
        }
        3 => {
            print_usage(mem.literal("unknown argument "), arg)
            return 1
        }
        4 => {
            print_usage(0, 0)
            return 0
        }
        _ => {
            print_usage(mem.literal("invalid integer parameter"), 0)
            return 1
        }
    }
}
