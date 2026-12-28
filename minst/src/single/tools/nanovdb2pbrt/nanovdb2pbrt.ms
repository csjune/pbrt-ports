use abi.calls as ffi
use abi.layout
use runtime.args_log
use std.native as mem

fn usage_exit(msg: usize) {
    let has_m: bool = msg != 0
    if has_m {
        args_log.err_value(mem.literal("nanovdb2pbrt: "))
        args_log.err_value(msg)
        args_log.err_value(mem.literal("\n\n"))
    }
    args_log.err_value(mem.literal("usage: nanovdb2pbrt [<options>] <filename.nvdb>\n\nOptions:\n  --grid <name>        Name of grid to extract. Default: \"density\"\n  --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0\n"))
    ffi.lml_exit(has_m as i32)
}

fn die_nvdb(fname: usize, msg: usize) {
    args_log.err_value(mem.literal("nanovdb: "))
    args_log.err_value(fname)
    args_log.err_value(msg)
    ffi.lml_exit(1)
}

fn flush_stdout(buf: usize) -> i32 {
    let len32: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    if len32 <= 0 {
        return 1
    }
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len64: i64 = len32 as i64
    var off: i64 = 0
    var exit_wr_loop: i32 = 0
    loop {
        if off >= len64 {
            exit_wr_loop = 0
            break
        }
        let rem: i64 = len64 - off
        let chunk: i64 = if rem > 1073741824 { 1073741824 } else { rem }
        let r: i64 = ffi.lml_fs_write(1, data_value + off as usize, chunk)
        let bad_lo: bool = r <= 0
        if bad_lo || (r > chunk) {
            exit_wr_loop = 1
            break
        }
        let off_n: i64 = off + r
        off = off_n
    }
    if exit_wr_loop == 0 {
        ffi.lml_buf_clear(buf)
        return 1
    }
    ffi.lml_buf_clear(buf)
    return 0
}

fn fmt_f64_fixed6(buf: usize, v: f64) {
    let ftmp: usize = mem.stack(6, 1)
    let av: f64 = ffi.fabs_f64(v)
    if av < 1000000000000.0 {
        ffi.lml_fmt_f64(buf, v, 6)
        return
    }
    if v != v || v != v {
        ffi.lml_buf_push_cstr(buf, mem.literal("NaN"))
        return
    }
    if mem.f64_bits(v) as i64 < 0 {
        ffi.lml_buf_push_u8(buf, 45)
    }
    if av == mem.f64_from_bits(0x7ff0000000000000) {
        ffi.lml_buf_push_cstr(buf, mem.literal("Inf"))
        return
    }
    if !(av < 4503599627370496.0) {
        if av < 1e+19 {
            ffi.lml_fmt_u64(buf, av as u64 as i64)
            ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
            return
        }
        var sv: f64 = av
        var nz: i32 = 0
        while sv >= 1e+18 {
            let sv1: f64 = sv / 10.0
            let nz1: i32 = nz + 1
            sv = sv1
            nz = nz1
        }
        ffi.lml_fmt_u64(buf, sv as u64 as i64)
        var zi: i32 = 0
        while zi < nz {
            ffi.lml_buf_push_u8(buf, 48)
            let zi1: i32 = zi + 1
            zi = zi1
        }
        ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
        return
    }
    let fl: f64 = ffi.floor_f64(av)
    let fint: i64 = (((av - fl) * 1000000.0) + 0.5) as u64 as i64
    let carry: bool = fint as u64 >= 1000000 as u64
    let ip0: i64 = fl as u64 as i64
    let ip: i64 = if carry { ip0 + 1 } else { ip0 }
    let fr: i64 = if carry { 0 } else { fint }
    ffi.lml_fmt_u64(buf, ip)
    ffi.lml_buf_push_u8(buf, 46)
    var fi: i32 = 6
    var fcur: i64 = fr
    loop {
        let fi1: i32 = fi - 1
        let fq: i64 = (fcur as u64 / 10 as u64) as i64
        let fch: u8 = (fcur as u64 % 10 as u64) as i64 as u8 + 48
        mem.store_u8(ftmp + fi1 as u32 as i64 as usize, fch)
        if !(fi1 > 0) {
            break
        }
        fi = fi1
        fcur = fq
    }
    ffi.lml_buf_push_bytes(buf, ftmp, 6)
}

// Normalized option match (case-insensitive, ignores '-' and '_' in option name).
// Returns: 0 = no match, 1 = matched (*out_val set), -1 = missing value, -2 = empty value after '='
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
    var pa: usize = body
    var pb: usize = name
    var ca: u8 = 0
    var exit_cmp_loop: i32 = 0
    loop {
        ca = mem.load_u8(pa)
        let a_skip0: bool = ca == 45
        if a_skip0 || (ca == 95) {
            let pa_s: usize = pa + 1
            pa = pa_s
            continue
        }
        let cb: u8 = mem.load_u8(pb)
        let b_skip0: bool = cb == 45
        if b_skip0 || (cb == 95) {
            let pb_s: usize = pb + 1
            pb = pb_s
            continue
        }
        if cb == 0 {
            exit_cmp_loop = 0
            break
        }
        let a_end: bool = ca == 0
        if a_end || (ca == 61) {
            exit_cmp_loop = 1
            break
        }
        let a_up0: bool = ca >= 65
        let a_up: bool = a_up0 && (ca <= 90)
        let la: u8 = if a_up { ca + 32 } else { ca }
        let b_up0: bool = cb >= 65
        let b_up: bool = b_up0 && (cb <= 90)
        let lb: u8 = if b_up { cb + 32 } else { cb }
        if la != lb {
            exit_cmp_loop = 1
            break
        }
        let pa_n: usize = pa + 1
        let pb_n: usize = pb + 1
        pa = pa_n
        pb = pb_n
    }
    if exit_cmp_loop != 0 {
        return 0
    }
    if ca == 61 {
        let vp: usize = pa + 1
        let vc0: u8 = mem.load_u8(vp)
        if vc0 == 0 {
            return -2
        }
        mem.store_usize(out_val, vp)
        return 1
    }
    if ca != 0 {
        return 0
    }
    let next_i: i32 = idx + 1
    if !(next_i < argc) {
        return -1
    }
    mem.store_i32(idx_ptr, next_i)
    let nv: usize = mem.load_usize(argv + next_i as i64 as usize * 8)
    let nv0: u8 = mem.load_u8(nv)
    if nv0 == 0 {
        return -2
    }
    mem.store_usize(out_val, nv)
    return 1
}

pub fn entry() -> i32 {
    let idx: usize = mem.stack(4, 4)
    let opt_val: usize = mem.stack(8, 8)
    let endp: usize = mem.stack(8, 8)
    let tmp_i64: usize = mem.stack(8, 8)
    let grid: usize = mem.stack(112, 8)
    let acc: usize = mem.stack(72, 8)
    let world: usize = mem.stack(48, 8)
    let bounds: usize = mem.stack(24, 4)
    let obuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    mem.store_i32(idx, 1)
    var fname: usize = 0
    var gname: usize = mem.literal("density")
    var ds: i32 = 0
    var exit_arg_loop: i32 = 0
    loop {
        let ci: i32 = mem.load_i32(idx)
        if !(ci < argc) {
            exit_arg_loop = 0
            break
        }
        let arg: usize = mem.load_usize(argv + ci as i64 as usize * 8)
        let c0: u8 = mem.load_u8(arg)
        var fname_n: usize = 0
        var gname_n: usize = 0
        var ds_n: i32 = 0
        if c0 == 45 {
            let p1: usize = arg + 1
            let c1: u8 = mem.load_u8(p1)
            let is_d1: bool = c1 == 45
            let obody: usize = if is_d1 { arg + 2 } else { p1 }
            let eq_help: i32 = ffi.lml_str_eq(obody, mem.literal("help"))
            let eq_h: i32 = ffi.lml_str_eq(obody, mem.literal("h"))
            if (eq_help | eq_h) != 0 {
                exit_arg_loop = 2
                break
            }
            let mg: i32 = match_opt(argv, argc, idx, mem.literal("grid"), opt_val)
            if mg == -2 {
                exit_arg_loop = 3
                break
            }
            if mg < 0 {
                exit_arg_loop = 4
                break
            }
            if mg > 0 {
                let new_g: usize = mem.load_usize(opt_val)
                fname_n = fname
                gname_n = new_g
                ds_n = ds
            } else {
                let md: i32 = match_opt(argv, argc, idx, mem.literal("downsample"), opt_val)
                if md == -2 {
                    exit_arg_loop = 3
                    break
                }
                if md < 0 {
                    exit_arg_loop = 4
                    break
                }
                if !(md > 0) {
                    exit_arg_loop = 5
                    break
                }
                let dsv: usize = mem.load_usize(opt_val)
                let ds_ok: i32 = ffi.lml_parse_i64(dsv, endp, tmp_i64)
                if ds_ok == 0 {
                    exit_arg_loop = 6
                    break
                }
                let dsep: usize = mem.load_usize(endp)
                let dsec: u8 = mem.load_u8(dsep)
                let ds_trail: bool = dsec != 0
                let dsv64: i64 = mem.load_i64(tmp_i64)
                let ds_lo: bool = dsv64 < -2147483648
                let ds_bad: bool = ds_trail || (ds_lo || (dsv64 > 2147483647))
                let ds_val: i32 = dsv64 as i32
                if ds_bad {
                    exit_arg_loop = 6
                    break
                }
                fname_n = fname
                gname_n = gname
                ds_n = ds_val
            }
        } else {
            if fname != 0 {
                exit_arg_loop = 1
                break
            }
            fname_n = arg
            gname_n = gname
            ds_n = ds
        }
        let ci_cur: i32 = mem.load_i32(idx)
        mem.store_i32(idx, ci_cur + 1)
        fname = fname_n
        gname = gname_n
        ds = ds_n
    }
    match exit_arg_loop {
        0 => {
            if fname == 0 {
                usage_exit(mem.literal("must specify a nanovdb filename"))
                return 0
            }
            if ds < 0 {
                usage_exit(mem.literal("--downsample must be non-negative"))
                return 0
            }
            let status: i32 = ffi.lml_nanovdb_read_file_status(fname, gname, grid)
            var msg: usize = 0
            match status {
                1 => {
                    let gclass: i32 = ffi.lml_nanovdb_grid_class(grid)
                    let gtype: i32 = ffi.lml_nanovdb_grid_type(grid)
                    let is_fog: bool = gclass == 2
                    if !(is_fog || (gclass == 0)) {
                        ffi.lml_nanovdb_free(grid)
                        args_log.err_value(fname)
                        args_log.err_value(mem.literal(": \""))
                        args_log.err_value(gname)
                        args_log.err_value(mem.literal("\" isn't a FogVolume grid?\n"))
                        return 1
                    }
                    if gtype != 1 {
                        ffi.lml_nanovdb_free(grid)
                        args_log.err_value(fname)
                        args_log.err_value(mem.literal(": \""))
                        args_log.err_value(gname)
                        args_log.err_value(mem.literal("\" is not a Float grid\n"))
                        return 1
                    }
                    ffi.lml_nanovdb_accessor_init(acc, grid)
                    let wb3p: usize = world + 24
                    ffi.lml_nanovdb_world_bounds_f64(grid, world, wb3p)
                    let wb0d: f64 = mem.load_f64(world)
                    let wb1d: f64 = mem.load_f64(world + 8)
                    let wb2d: f64 = mem.load_f64(world + 16)
                    let wb3d: f64 = mem.load_f64(wb3p)
                    let wb4d: f64 = mem.load_f64(world + 32)
                    let wb5d: f64 = mem.load_f64(world + 40)
                    let p0x: f64 = wb0d as f32 as f64
                    let p0y: f64 = wb1d as f32 as f64
                    let p0z: f64 = wb2d as f32 as f64
                    let p1x: f64 = wb3d as f32 as f64
                    let p1y: f64 = wb4d as f32 as f64
                    let p1z: f64 = wb5d as f32 as f64
                    let ix1p: usize = bounds + 12
                    ffi.lml_nanovdb_index_bounds(grid, bounds, ix1p)
                    let x0_32: i32 = mem.load_i32(bounds)
                    let y0_32: i32 = mem.load_i32(bounds + 4)
                    let z0_32: i32 = mem.load_i32(bounds + 8)
                    let ix1m_32: i32 = mem.load_i32(ix1p)
                    let iy1m_32: i32 = mem.load_i32(bounds + 16)
                    let iz1m_32: i32 = mem.load_i32(bounds + 20)
                    let x0: i64 = x0_32 as i64
                    let y0: i64 = y0_32 as i64
                    let z0: i64 = z0_32 as i64
                    let ix1m: i64 = ix1m_32 as i64
                    let iy1m: i64 = iy1m_32 as i64
                    let iz1m: i64 = iz1m_32 as i64
                    let bad_bx: bool = x0 > ix1m
                    let bad_by: bool = y0 > iy1m
                    let bad_bz: bool = z0 > iz1m
                    if (bad_bx || bad_by) || bad_bz {
                        ffi.lml_nanovdb_free(grid)
                        die_nvdb(fname, mem.literal(": Failed to read Tree from file\n"))
                        return 0
                    }
                    let x1: i64 = ix1m + 1
                    let y1: i64 = iy1m + 1
                    let z1: i64 = iz1m + 1
                    let ds_pos: bool = ds > 0
                    let step: i64 = if ds_pos { 1 << (if ds > 30 { 30 } else { ds }) as u32 as i64 } else { 1 }
                    let step_m1: i64 = step - 1
                    let step_is1: bool = step == 1
                    let nx64: i64 = (((x1 - x0) + 1) + step_m1) / step
                    let ny64: i64 = (((y1 - y0) + 1) + step_m1) / step
                    let nz64: i64 = (((z1 - z0) + 1) + step_m1) / step
                    ffi.lml_buf_init(obuf)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("\"integer nx\" "))
                    ffi.lml_fmt_i64(obuf, nx64)
                    ffi.lml_buf_push_cstr(obuf, mem.literal(" \"integer ny\" "))
                    ffi.lml_fmt_i64(obuf, ny64)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("  \"integer nz\" "))
                    ffi.lml_fmt_i64(obuf, nz64)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("\n\t\"point3 p0\" [ "))
                    fmt_f64_fixed6(obuf, p0x)
                    ffi.lml_buf_push_u8(obuf, 32)
                    fmt_f64_fixed6(obuf, p0y)
                    ffi.lml_buf_push_u8(obuf, 32)
                    fmt_f64_fixed6(obuf, p0z)
                    ffi.lml_buf_push_u8(obuf, 32)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("] \"point3 p1\" [ "))
                    fmt_f64_fixed6(obuf, p1x)
                    ffi.lml_buf_push_u8(obuf, 32)
                    fmt_f64_fixed6(obuf, p1y)
                    ffi.lml_buf_push_u8(obuf, 32)
                    fmt_f64_fixed6(obuf, p1z)
                    ffi.lml_buf_push_u8(obuf, 32)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("]\n\t\"float "))
                    ffi.lml_buf_push_cstr(obuf, gname)
                    ffi.lml_buf_push_cstr(obuf, mem.literal("\" [\n"))
                    let olp: usize = obuf + layout.LML_BYTE_BUF_LENGTH
                    var z: i64 = z0
                    var cnt_z: i64 = 0
                    var exit_z_loop: i32 = 0
                    loop {
                        if !(z <= z1) {
                            exit_z_loop = 0
                            break
                        }
                        var y: i64 = y0
                        var cnt_y: i64 = cnt_z
                        var cnt_y_end: i64 = 0
                        var exit_y_loop: i32 = 0
                        loop {
                            if !(y <= y1) {
                                cnt_y_end = cnt_y
                                exit_y_loop = 0
                                break
                            }
                            var x: i64 = x0
                            var cnt: i64 = cnt_y
                            var cnt_x_end: i64 = 0
                            var exit_x_loop: i32 = 0
                            loop {
                                if !(x <= x1) {
                                    cnt_x_end = cnt
                                    exit_x_loop = 0
                                    break
                                }
                                var d: f32 = 0.0
                                if step_is1 {
                                    let d_raw: f32 = ffi.lml_nanovdb_accessor_get(acc, x as i32, y as i32, z as i32)
                                    let err_value: i32 = ffi.lml_nanovdb_accessor_error(acc)
                                    if err_value != 0 {
                                        exit_x_loop = 1
                                        break
                                    }
                                    d = d_raw
                                } else {
                                    let ze0: i64 = z + step_m1
                                    let ze: i64 = if ze0 > z1 { z1 } else { ze0 }
                                    let ye0: i64 = y + step_m1
                                    let ye: i64 = if ye0 > y1 { y1 } else { ye0 }
                                    let xe0: i64 = x + step_m1
                                    let xe: i64 = if xe0 > x1 { x1 } else { xe0 }
                                    var zz: i64 = z
                                    var acc_z: f64 = 0.0
                                    var nb_z: i64 = 0
                                    var exit_bz_loop: i32 = 0
                                    loop {
                                        if !(zz <= ze) {
                                            exit_bz_loop = 0
                                            break
                                        }
                                        var yy: i64 = y
                                        var acc_y: f64 = acc_z
                                        var nb_y: i64 = nb_z
                                        var acc_y_end: f64 = 0.0
                                        var nb_y_end: i64 = 0
                                        var exit_by_loop: i32 = 0
                                        loop {
                                            if !(yy <= ye) {
                                                acc_y_end = acc_y
                                                nb_y_end = nb_y
                                                exit_by_loop = 0
                                                break
                                            }
                                            var xx: i64 = x
                                            var acc_x: f64 = acc_y
                                            var nb_x: i64 = nb_y
                                            var acc_x_end: f64 = 0.0
                                            var nb_x_end: i64 = 0
                                            var exit_bx_loop: i32 = 0
                                            loop {
                                                if !(xx <= xe) {
                                                    acc_x_end = acc_x
                                                    nb_x_end = nb_x
                                                    exit_bx_loop = 0
                                                    break
                                                }
                                                let bv: f32 = ffi.lml_nanovdb_accessor_get(acc, xx as i32, yy as i32, zz as i32)
                                                let berr: i32 = ffi.lml_nanovdb_accessor_error(acc)
                                                if berr != 0 {
                                                    exit_bx_loop = 1
                                                    break
                                                }
                                                let acc_x1: f64 = acc_x + bv as f64
                                                let nb_x1: i64 = nb_x + 1
                                                let xx_n: i64 = xx + 1
                                                xx = xx_n
                                                acc_x = acc_x1
                                                nb_x = nb_x1
                                            }
                                            if exit_bx_loop != 0 {
                                                exit_by_loop = 1
                                                break
                                            }
                                            let yy_n: i64 = yy + 1
                                            yy = yy_n
                                            acc_y = acc_x_end
                                            nb_y = nb_x_end
                                        }
                                        if exit_by_loop != 0 {
                                            exit_bz_loop = 1
                                            break
                                        }
                                        let zz_n: i64 = zz + 1
                                        zz = zz_n
                                        acc_z = acc_y_end
                                        nb_z = nb_y_end
                                    }
                                    if exit_bz_loop != 0 {
                                        exit_x_loop = 1
                                        break
                                    }
                                    let has_box: bool = nb_z > 0
                                    let d_box: f32 = if has_box { (acc_z / nb_z as f64) as f32 } else { 0.0 as f32 }
                                    d = d_box
                                }
                                if d == 0.0 as f32 {
                                    ffi.lml_buf_push_cstr(obuf, mem.literal("0 "))
                                } else {
                                    fmt_f64_fixed6(obuf, d as f64)
                                    ffi.lml_buf_push_u8(obuf, 32)
                                }
                                if (cnt as u64 % 20 as u64) as i64 == 19 {
                                    ffi.lml_buf_push_u8(obuf, 10)
                                }
                                let olen: i32 = mem.load_i32(olp)
                                if olen >= 65536 {
                                    let fl_ok: i32 = flush_stdout(obuf)
                                    if fl_ok == 0 {
                                        exit_x_loop = 2
                                        break
                                    }
                                }
                                let cnt1: i64 = cnt + 1
                                let x_n: i64 = x + step
                                x = x_n
                                cnt = cnt1
                            }
                            match exit_x_loop {
                                0 => {
                                    let y_n: i64 = y + step
                                    y = y_n
                                    cnt_y = cnt_x_end
                                    continue
                                }
                                1 => {
                                    exit_y_loop = 1
                                    break
                                }
                                _ => {
                                    exit_y_loop = 2
                                    break
                                }
                            }
                        }
                        match exit_y_loop {
                            0 => {
                                let z_n: i64 = z + step
                                z = z_n
                                cnt_z = cnt_y_end
                                continue
                            }
                            1 => {
                                exit_z_loop = 1
                                break
                            }
                            _ => {
                                exit_z_loop = 2
                                break
                            }
                        }
                    }
                    match exit_z_loop {
                        0 => {
                            ffi.lml_buf_push_cstr(obuf, mem.literal("]\n"))
                            let fl_end: i32 = flush_stdout(obuf)
                            if fl_end != 0 {
                                ffi.lml_buf_free(obuf)
                                ffi.lml_nanovdb_free(grid)
                                return 0
                            }
                        }
                        1 => {
                            ffi.lml_buf_free(obuf)
                            ffi.lml_nanovdb_free(grid)
                            args_log.err_value(mem.literal("nanovdb: Corrupt NanoVDB tree node offset\n"))
                            return 1
                        }
                        _ => {
                        }
                    }
                    args_log.err_value(mem.literal("nanovdb2pbrt: write output failed\n"))
                    ffi.lml_buf_free(obuf)
                    ffi.lml_nanovdb_free(grid)
                    return 1
                }
                0 => {
                    args_log.err_value(fname)
                    args_log.err_value(mem.literal(": didn't find \""))
                    args_log.err_value(gname)
                    args_log.err_value(mem.literal("\" grid.\n"))
                    return 1
                }
                - 1 => {
                    msg = mem.literal(": Unable to open input file\n")
                }
                - 2 => {
                    msg = mem.literal(": This nvdb file has reversed endianness\n")
                }
                - 3 => {
                    msg = mem.literal(": Magic number error: This is not a valid nvdb file\n")
                }
                - 4 => {
                    msg = mem.literal(": Incompatible NanoVDB version (need 32)\n")
                }
                - 5 => {
                    msg = mem.literal(": Failed reading GridMetaData\n")
                }
                - 6 => {
                    msg = mem.literal(": BLOSC compression codec was disabled during build\n")
                }
                - 7 => {
                    msg = mem.literal(": Unsupported compression codec\n")
                }
                - 8 => {
                    msg = mem.literal(": UNZIP failed on byte size\n")
                }
                _ => {
                    msg = mem.literal(": Failed to read Tree from file\n")
                }
            }
            die_nvdb(fname, msg)
            return 0
        }
        1 => {
            usage_exit(mem.literal("unexpected argument"))
            return 0
        }
        2 => {
            usage_exit(0)
            return 0
        }
        3 => {
            usage_exit(mem.literal("invalid value for option"))
            return 0
        }
        4 => {
            usage_exit(mem.literal("missing value for option"))
            return 0
        }
        5 => {
            usage_exit(mem.literal("unknown option"))
            return 0
        }
        _ => {
            usage_exit(mem.literal("invalid integer parameter"))
            return 0
        }
    }
}
