use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use runtime.args_log
use std.native as mem
use tables.imgtool_tables
use tables.spectrum_data
use tools.imgtool.img_ops
use tools.imgtool.skymodel

fn extra_cs_ptr(id: i32) -> usize {
    let is2: bool = id == 2
    let is3: bool = id == 3
    let nm0: usize = if id == 4 { mem.literal("aces2065-1") } else { mem.literal("srgb") }
    let nm1: usize = if is3 { mem.literal("rec2020") } else { nm0 }
    let nm: usize = if is2 { mem.literal("dci-p3") } else { nm1 }
    let cs: usize = spectrum.colorspace_get_named(nm)
    return cs
}

pub fn imgtool_cmd_average(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let out_file: usize = mem.stack(8, 8)
    let matched: usize = mem.stack(8, 8)
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let avg_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let out_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let pos_files: usize = ffi.lml_alloc_zero((if argc > 0 { argc } else { 1 }) as i64 << 3)
    if pos_files == 0 {
        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
        return 1
    }
    mem.fill(out_meta, 0, layout.IMG_META_SIZE)
    mem.store_usize(out_file, 0)
    mem.store_usize(matched, 0)
    mem.store_i32(idx, 2)
    var npos: i32 = 0
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        var npos_n: i32 = 0
        if r1 > 0 {
            npos_n = npos
        } else {
            let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
            let c0: u8 = mem.load_u8(arg)
            let isf: bool = c0 == 45
            if isf || (c0 == 0) {
                exit_aloop = 1
                break
            }
            mem.store_usize(pos_files + npos as i64 as usize * 8, arg)
            let npos1: i32 = npos + 1
            npos_n = npos1
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        npos = npos_n
    }
    if exit_aloop == 0 {
        let outf: usize = mem.load_usize(out_file)
        let no_out: bool = outf == 0
        if !(no_out || (npos <= 0)) {
            var files: usize = 0
            var nfiles: i32 = 0
            var owned: bool = false
            if npos == 1 {
                let p0: usize = mem.load_usize(pos_files)
                let mcnt: i32 = img_ops.imgtool_matching_filenames(p0, matched)
                let mlist: usize = mem.load_usize(matched)
                if !(mcnt > 0) {
                    ffi.lml_free(pos_files)
                    args_log.err_value(mem.literal("imgtool: no matching filenames found"))
                    args_log.err_value(mem.literal("\n"))
                    return 1
                }
                files = mlist
                nfiles = mcnt
                owned = true
            } else {
                files = pos_files
                nfiles = npos
                owned = false
            }
            let nf_d: f64 = nfiles as f64
            var fi: i32 = 0
            var init_done: bool = false
            var cs_id: i32 = 0
            var visit_fail_clean: bool = false
            var exit_floop: i32 = 0
            var fn_value: usize = 0
            loop {
                if fi >= nfiles {
                    exit_floop = 0
                    break
                }
                fn_value = mem.load_usize(files + fi as i64 as usize * 8)
                let rok: i32 = img_ops.imgtool_read_image_meta(fn_value, im, meta)
                if rok == 0 {
                    exit_floop = 1
                    break
                }
                let w: i32 = mem.load_i32(im + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(im + layout.PBRT_IMAGE_HEIGHT)
                let ch: i32 = mem.load_i32(im + layout.PBRT_IMAGE_CHANNELS)
                var cs_n: i32 = 0
                if init_done {
                    let aw: i32 = mem.load_i32(avg_im + layout.PBRT_IMAGE_WIDTH)
                    let ah: i32 = mem.load_i32(avg_im + layout.PBRT_IMAGE_HEIGHT)
                    let ach: i32 = mem.load_i32(avg_im + layout.PBRT_IMAGE_CHANNELS)
                    let ew: bool = w == aw
                    let eh: bool = h == ah
                    let ec: bool = ch == ach
                    if !((ew && eh) && ec) {
                        exit_floop = 3
                        break
                    }
                    let cs_cur: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
                    let cs_ok: i32 = img_ops.imgtool_cs_compat(cs_cur, cs_id)
                    if cs_ok == 0 {
                        exit_floop = 4
                        break
                    }
                    cs_n = cs_id
                } else {
                    let aok: i32 = ffi.lml_img_init(avg_im, w, h, ch, 2, 0)
                    if aok == 0 {
                        exit_floop = 2
                        break
                    }
                    let cs0: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
                    mem.store_i32(out_meta + layout.IMG_META_CS_ID, cs0)
                    mem.copy(out_meta + layout.IMG_META_CUSTOM_CHROMA, meta + layout.IMG_META_CUSTOM_CHROMA, 32 as usize)
                    cs_n = cs0
                }
                var y: i32 = 0
                var exit_ay: i32 = 0
                loop {
                    if y >= h {
                        exit_ay = 0
                        break
                    }
                    var x: i32 = 0
                    var exit_ax: i32 = 0
                    loop {
                        if x >= w {
                            exit_ax = 0
                            break
                        }
                        var c: i32 = 0
                        var exit_ac: i32 = 0
                        loop {
                            let v0: f32 = ffi.lml_img_get_channel(im, x, y, c, 1)
                            if v0 != v0 || v0 != v0 {
                                exit_ac = 0
                                break
                            }
                            let av0: f32 = ffi.fabs_f32(v0)
                            let v1: f32 = if av0 == mem.f32_from_bits(0x7f800000) { 0.0 as f32 } else { v0 }
                            let vs: f64 = v1 as f64 / nf_d
                            let cur: f32 = ffi.lml_img_get_channel(avg_im, x, y, c, 1)
                            ffi.lml_img_set_channel(avg_im, x, y, c, (cur as f64 + vs) as f32)
                            let c1: i32 = c + 1
                            if c1 < ch {
                                c = c1
                                continue
                            }
                            exit_ac = 1
                            break
                        }
                        if exit_ac == 0 {
                            exit_ax = 1
                            break
                        }
                        let x1: i32 = x + 1
                        x = x1
                    }
                    if exit_ax != 0 {
                        exit_ay = 1
                        break
                    }
                    let y1: i32 = y + 1
                    y = y1
                }
                if exit_ay != 0 {
                    exit_floop = 5
                    break
                }
                ffi.lml_img_free(im)
                let fi1: i32 = fi + 1
                fi = fi1
                init_done = true
                cs_id = cs_n
            }
            match exit_floop {
                0 => {
                    let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, avg_im, out_meta)
                    ffi.lml_img_free(avg_im)
                    if owned {
                        var mi: i32 = 0
                        loop {
                            let ms: usize = mem.load_usize(files + mi as i64 as usize * 8)
                            ffi.lml_free(ms)
                            let mi1: i32 = mi + 1
                            if !(mi1 < nfiles) {
                                break
                            }
                            mi = mi1
                        }
                        ffi.lml_free(files)
                    }
                    ffi.lml_free(pos_files)
                    if wok != 0 {
                        return 0
                    }
                    args_log.err_value(mem.literal("imgtool: failed to write "))
                    args_log.err_value(outf)
                    args_log.err_value(mem.literal("\n"))
                    return 1
                }
                1 => {
                    args_log.err_value(mem.literal("imgtool: failed to read "))
                    args_log.err_value(fn_value)
                    args_log.err_value(mem.literal("\n"))
                    visit_fail_clean = true
                }
                2 => {
                    ffi.lml_img_free(im)
                    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                    visit_fail_clean = true
                }
                3 => {
                    ffi.lml_img_free(im)
                    args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                    visit_fail_clean = true
                }
                4 => {
                    ffi.lml_img_free(im)
                    args_log.err_value(mem.literal("imgtool: image color spaces differ.\n"))
                    visit_fail_clean = true
                }
                _ => {
                    ffi.lml_img_free(im)
                    args_log.err_value(mem.literal("imgtool average: NAN pixel: "))
                    args_log.err_value(fn_value)
                    args_log.err_value(mem.literal("\n"))
                    ffi.lml_img_free(avg_im)
                }
            }
            if visit_fail_clean {
                if init_done {
                    ffi.lml_img_free(avg_im)
                }
            }
            if owned {
                var ei: i32 = 0
                loop {
                    let es: usize = mem.load_usize(files + ei as i64 as usize * 8)
                    ffi.lml_free(es)
                    let ei1: i32 = ei + 1
                    if !(ei1 < nfiles) {
                        break
                    }
                    ei = ei1
                }
                ffi.lml_free(files)
            }
            ffi.lml_free(pos_files)
            return 1
        }
    }
    ffi.lml_free(pos_files)
    args_log.err_value(imgtool_tables.s_e_avg_need())
    return 1
}

pub fn imgtool_cmd_whitebalance(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let illum: usize = mem.stack(8, 8)
    let prim_s: usize = mem.stack(8, 8)
    let temp: usize = mem.stack(4, 4)
    let has_temp: usize = mem.stack(4, 4)
    let xy: usize = mem.stack(8, 4)
    let nbuf: usize = mem.stack(128, 1)
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    let wb_m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let t_m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let cc_m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let tmp_cs: usize = mem.stack(layout.RGB_COLOR_SPACE_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_usize(illum, 0)
    mem.store_usize(prim_s, 0)
    mem.store_f32(temp, 0.0 as f32)
    mem.store_i32(has_temp, 0)
    codec.write_f32_array2(xy, rec.zero_f32_array2())
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("primaries"), prim_s)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("illuminant"), illum)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("temperature"), temp)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if r4 > 0 {
                        mem.store_i32(has_temp, 1)
                    } else {
                        let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                        let c0: u8 = mem.load_u8(arg)
                        let isf: bool = c0 == 45
                        if isf || (c0 == 0) {
                            exit_aloop = 1
                            break
                        }
                        let cf: usize = mem.load_usize(in_file)
                        if cf != 0 {
                            exit_aloop = 1
                            break
                        }
                        mem.store_usize(in_file, arg)
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let outf: usize = mem.load_usize(out_file)
        let ilp: usize = mem.load_usize(illum)
        let prp: usize = mem.load_usize(prim_s)
        let tv: f32 = mem.load_f32(temp)
        let ht_i: i32 = mem.load_i32(has_temp)
        let ni: bool = inf == 0
        let no: bool = outf == 0
        let has_il: bool = ilp != 0
        let has_pr: bool = prp != 0
        let has_t_set: bool = ht_i != 0
        let t_gt0: bool = tv > 0.0 as f32
        let t_valid: bool = t_gt0 && (tv < mem.f32_from_bits(0x7f800000))
        let bad_t: bool = has_t_set && !t_valid
        let has_t: bool = has_t_set && t_valid
        let bad_cnt: bool = ((has_il as i32 + has_pr as i32) + has_t_set as i32) != 1
        if !(((ni || no) || bad_cnt) || bad_t) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, meta)
            if rok == 0 {
                args_log.err_value(mem.literal("imgtool: failed to read "))
                args_log.err_value(inf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
            let wb_ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
            if !(wb_ch >= 3) {
                ffi.lml_img_free(img)
                args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                return 1
            }
            var sx: f32 = 0.0
            var sy: f32 = 0.0
            if has_il {
                var visit_bad_il: bool = false
                mem.copy(nbuf, mem.literal("stdillum-"), 9 as usize)
                let ill_l32: i32 = ffi.lml_str_len(ilp)
                let ill_l: i64 = ill_l32 as u32 as i64
                if ill_l < 110 {
                    mem.copy(nbuf + 9, ilp, (ill_l + 1) as usize)
                    let pairs: usize = spectrum_data.find_named_spectrum(nbuf, nf, norm)
                    if pairs != 0 {
                        let nfv: i32 = mem.load_i32(nf)
                        let xyz: rec.Vec3f = skymodel.imgtool_piecewise_to_xyz(pairs, nfv)
                        let X: f32 = xyz.x
                        let Y: f32 = xyz.y
                        let s: f32 = (X + Y) + xyz.z
                        let sx_il: f32 = X / s
                        let sy_il: f32 = Y / s
                        sx = sx_il
                        sy = sy_il
                    } else {
                        visit_bad_il = true
                    }
                } else {
                    visit_bad_il = true
                }
                if visit_bad_il {
                    ffi.lml_img_free(img)
                    args_log.err_value(mem.literal("imgtool whitebalance: unknown illuminant.\n"))
                    return 1
                }
            } else {
                if has_t {
                    let dxy: rec.Vec2f = skymodel.imgtool_daylight_xy(tv)
                    let sx_t: f32 = dxy.x
                    let sy_t: f32 = dxy.y
                    sx = sx_t
                    sy = sy_t
                } else {
                    var visit_bad_prim: bool = false
                    let pok: i32 = img_ops.imgtool_parse_csv_f32s(prp, xy, 2)
                    if pok != 0 {
                        let sx_p: f32 = mem.load_f32(xy)
                        let sy_p: f32 = mem.load_f32(xy + 4)
                        let asx_p: f32 = ffi.fabs_f32(sx_p)
                        let sx_fin: bool = asx_p < mem.f32_from_bits(0x7f800000)
                        let sy_gt0: bool = sy_p > 0.0 as f32
                        if sx_fin && (sy_gt0 && (sy_p < mem.f32_from_bits(0x7f800000))) {
                            sx = sx_p
                            sy = sy_p
                        } else {
                            visit_bad_prim = true
                        }
                    } else {
                        visit_bad_prim = true
                    }
                    if visit_bad_prim {
                        ffi.lml_img_free(img)
                        args_log.err_value(mem.literal("imgtool whitebalance: need input, --outfile, and illuminant/primaries/temperature.\n"))
                        return 1
                    }
                }
            }
            let cs: usize = img_ops.imgtool_meta_to_colorspace(meta, tmp_cs)
            let tx: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_WHITE + layout.VEC2F_X)
            let ty: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_WHITE + layout.VEC2F_Y)
            img_ops.imgtool_white_balance_mat(sx, sy, tx, ty, wb_m)
            linalg_shims.mat3_mul(wb_m, cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, t_m)
            linalg_shims.mat3_mul(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, t_m, cc_m)
            let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
            let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
            var y: i32 = 0
            while !(y >= h) {
                var x: i32 = 0
                loop {
                    let r: f32 = ffi.lml_img_get_channel(img, x, y, 0, 1)
                    let g: f32 = ffi.lml_img_get_channel(img, x, y, 1, 1)
                    let b: f32 = ffi.lml_img_get_channel(img, x, y, 2, 1)
                    let vin: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
                    let vout: rec.Vec3f = linalg_shims.mat3_mul_vec3(cc_m, vin)
                    ffi.lml_img_set_channel(img, x, y, 0, vout.x)
                    ffi.lml_img_set_channel(img, x, y, 1, vout.y)
                    ffi.lml_img_set_channel(img, x, y, 2, vout.z)
                    let x1: i32 = x + 1
                    if !(x1 < w) {
                        break
                    }
                    x = x1
                }
                let y1: i32 = y + 1
                y = y1
            }
            let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, img, meta)
            ffi.lml_img_free(img)
            if wok != 0 {
                return 0
            }
            args_log.err_value(mem.literal("imgtool: failed to write "))
            args_log.err_value(outf)
            args_log.err_value(mem.literal("\n"))
            return 1
        }
    }
    args_log.err_value(mem.literal("imgtool whitebalance: need input, --outfile, and illuminant/primaries/temperature.\n"))
    return 1
}

// Sample 1D 64-bin CDF on [-1.5, 1.5]
fn sample_gauss1d_cdf(cdf65: usize, u: f32) -> f32 {
    var lo: i32 = 0
    var hi: i32 = 64
    while (hi - lo) > 1 {
        let mid: i32 = ((lo + hi) as u32 >> 1 as u32) as i32
        let mv: f32 = mem.load_f32(cdf65 + mid as u32 as i64 as usize * 4)
        let le: bool = mv <= u
        let lo_n: i32 = if le { mid } else { lo }
        let hi_n: i32 = if le { hi } else { mid }
        lo = lo_n
        hi = hi_n
    }
    let lo64: i64 = lo as u32 as i64
    let lo1: i64 = lo64 + 1
    let c0: f32 = mem.load_f32(cdf65 + lo64 as usize * 4)
    let c1: f32 = mem.load_f32(cdf65 + lo1 as usize * 4)
    let dc: f32 = c1 - c0
    let du: f32 = u - c0
    let nz: bool = dc > 0.0 as f32
    let t: f32 = if nz { du / dc } else { 0.0 as f32 }
    let res: f32 = ffi.fmuladd_f32(3.0 as f32, (lo as f32 + t) / 64.0 as f32, -1.5 as f32)
    return res
}

fn equi_worker(v0: i64, v1: i64, tid: i32, vctx: usize) {
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let wu: usize = mem.stack(4, 4)
    let wv: usize = mem.stack(4, 4)
    let sums: usize = mem.stack(256, 4)
    let src: usize = mem.load_usize(vctx + layout.EQUI_CTX_SOURCE)
    let dst: usize = mem.load_usize(vctx + layout.EQUI_CTX_DESTINATION)
    let cdf: usize = mem.load_usize(vctx + layout.EQUI_CTX_CDF)
    let res: i32 = mem.load_i32(vctx + layout.EQUI_CTX_RESOLUTION)
    let resf: f32 = res as f32
    let ch: i32 = mem.load_i32(src + layout.PBRT_IMAGE_CHANNELS)
    let ch_lo: bool = ch <= 0
    if ch_lo || (ch > 64) {
        return
    }
    ffi.lml_rng_set_sequence(rng, v0, 0)
    var v64: i64 = v0
    while !(v64 >= v1) {
        var u: i32 = 0
        while !(u >= res) {
            mem.fill(sums, 0, 256 as usize)
            let vi: i32 = v64 as i32
            let uf5: f32 = u as f32 + 0.5 as f32
            let vf5: f32 = vi as f32 + 0.5 as f32
            var dv: i32 = 0
            var wc: i32 = 0
            loop {
                if dv >= 6 {
                    wc = 0
                    break
                }
                var du: i32 = 0
                while !(du >= 6) {
                    let r1: f32 = ffi.lml_rng_uniform_f32(rng)
                    let r2: f32 = ffi.lml_rng_uniform_f32(rng)
                    let sx0: f32 = du as f32 + r1
                    let sy0: f32 = dv as f32 + r2
                    let sx: f32 = sx0 / 6.0 as f32
                    let sy: f32 = sy0 / 6.0 as f32
                    let fx: f32 = sample_gauss1d_cdf(cdf, sx)
                    let fy: f32 = sample_gauss1d_cdf(cdf, sy)
                    let pu0: f32 = uf5 + fx
                    let pv0: f32 = vf5 + fy
                    let pu: f32 = pu0 / resf
                    skymodel.imgtool_wrap_equal_area_square(pu, pv0 / resf, wu, wv)
                    let qu: f32 = mem.load_f32(wu)
                    let qv: f32 = mem.load_f32(wv)
                    let dir: rec.Vec3f = skymodel.imgtool_equal_area_square_to_sphere(qu, qv)
                    let theta: f32 = skymodel.imgtool_spherical_theta(dir)
                    let phi: f32 = skymodel.imgtool_spherical_phi(dir)
                    let lu: f32 = phi / 6.2831855 as f32
                    let lv: f32 = theta / 3.1415927 as f32
                    var c: i32 = 0
                    loop {
                        let val: f32 = img_ops.imgtool_bilerp_repeat_clamp(src, lu, lv, c)
                        let sp: usize = sums + c as i64 as usize * 4
                        let cur: f32 = mem.load_f32(sp)
                        mem.store_f32(sp, cur + val)
                        let c1: i32 = c + 1
                        if !(c1 < ch) {
                            break
                        }
                        c = c1
                    }
                    let du1: i32 = du + 1
                    du = du1
                }
                let dv1: i32 = dv + 1
                dv = dv1
            }
            loop {
                let ws: f32 = mem.load_f32(sums + wc as i64 as usize * 4)
                let wavg: f32 = ws / 36.0 as f32
                let wcl: f32 = if wavg > 0.0 as f32 { wavg } else { 0.0 as f32 }
                ffi.lml_img_set_channel(dst, u, vi, wc, wcl)
                let wc1: i32 = wc + 1
                if !(wc1 < ch) {
                    break
                }
                wc = wc1
            }
            let u1: i32 = u + 1
            u = u1
        }
        let v64_n: i64 = v64 + 1
        v64 = v64_n
    }
}

pub fn imgtool_cmd_makeequiarea(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let res: usize = mem.stack(4, 4)
    let has_res: usize = mem.stack(4, 4)
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let dst: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let out_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let cdf: usize = mem.stack(260, 4)
    let ectx: usize = mem.stack(layout.EQUI_CTX_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_i32(res, 0)
    mem.store_i32(has_res, 0)
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("resolution"), res)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if r2 > 0 {
                mem.store_i32(has_res, 1)
            } else {
                let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                let c0: u8 = mem.load_u8(arg)
                let isf: bool = c0 == 45
                if isf || (c0 == 0) {
                    exit_aloop = 1
                    break
                }
                let cf: usize = mem.load_usize(in_file)
                if cf != 0 {
                    exit_aloop = 1
                    break
                }
                mem.store_usize(in_file, arg)
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let outf: usize = mem.load_usize(out_file)
        let hr_v: i32 = mem.load_i32(has_res)
        let rv_chk: i32 = mem.load_i32(res)
        let ni: bool = inf == 0
        let no: bool = outf == 0
        let hr_b: bool = hr_v != 0
        let bad_r: bool = hr_b && (rv_chk <= 0)
        if !((ni || no) || bad_r) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, src, meta)
            if rok == 0 {
                args_log.err_value(mem.literal("imgtool: failed to read "))
                args_log.err_value(inf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
            let sw: i32 = mem.load_i32(src + layout.PBRT_IMAGE_WIDTH)
            let sh: i32 = mem.load_i32(src + layout.PBRT_IMAGE_HEIGHT)
            let ch: i32 = mem.load_i32(src + layout.PBRT_IMAGE_CHANNELS)
            let fmt: i32 = mem.load_i32(src + layout.PBRT_IMAGE_FORMAT)
            let enc: i32 = mem.load_i32(src + layout.PBRT_IMAGE_ENCODING)
            let eq_ch_lo: bool = ch <= 0
            if eq_ch_lo || (ch > 64) {
                ffi.lml_img_free(src)
                args_log.err_value(mem.literal("imgtool: channel count exceeds 64-channel limit.\n"))
                return 1
            }
            if (sh << 1) != sw {
                args_log.warn(mem.literal("makeequiarea: input image does not have 2:1 aspect ratio\n"))
            }
            let r0: i32 = mem.load_i32(res)
            let out_res: i32 = if r0 <= 0 { sw } else { r0 }
            let dok: i32 = ffi.lml_img_init(dst, out_res, out_res, ch, fmt, enc)
            if dok == 0 {
                ffi.lml_img_free(src)
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                return 1
            }
            let expR: f32 = ffi.lml_expf(-0.28125 as f32)
            mem.store_f32(cdf, 0.0 as f32)
            var bi: i32 = 0
            var acc: f32 = 0.0 as f32
            var acc1: f32 = 0.0
            var ni_c: i64 = 0
            loop {
                let bx: f32 = ffi.fmuladd_f32(3.0 as f32, (bi as f32 + 0.5 as f32) / 64.0 as f32, -1.5 as f32)
                let be: f32 = ffi.lml_expf((bx * bx) / -8.0 as f32)
                let bv0: f32 = be - expR
                let bv: f32 = if bv0 > 0.0 as f32 { bv0 } else { 0.0 as f32 }
                acc1 = acc + bv
                let bi1: i32 = bi + 1
                mem.store_f32(cdf + bi1 as i64 as usize * 4, acc1)
                if !(bi1 < 64) {
                    ni_c = 1
                    break
                }
                bi = bi1
                acc = acc1
            }
            loop {
                let ncp: usize = cdf + ni_c as usize * 4
                let ncv: f32 = mem.load_f32(ncp)
                mem.store_f32(ncp, ncv / acc1)
                let ni_c1: i64 = ni_c + 1
                if !(ni_c1 <= 64) {
                    break
                }
                ni_c = ni_c1
            }
            ffi.lml_parallel_init(0)
            mem.store_usize(ectx + layout.EQUI_CTX_SOURCE, src)
            mem.store_usize(ectx + layout.EQUI_CTX_DESTINATION, dst)
            mem.store_usize(ectx + layout.EQUI_CTX_CDF, cdf)
            mem.store_i32(ectx + layout.EQUI_CTX_RESOLUTION, out_res)
            ffi.lml_parallel_for(0, out_res as i64, 4, mem.function(equi_worker), ectx)
            mem.fill(out_meta, 0, layout.IMG_META_SIZE)
            let cs_id: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
            mem.store_i32(out_meta + layout.IMG_META_CS_ID, cs_id)
            mem.copy(out_meta + layout.IMG_META_CUSTOM_CHROMA, meta + layout.IMG_META_CUSTOM_CHROMA, 32 as usize)
            // The new projection retains the camera frame, but changes the NDC mapping.
            if (mem.load_i32(meta + layout.IMG_META_TRANSFORMS) & 1) != 0 {
                mem.store_i32(out_meta + layout.IMG_META_TRANSFORMS, 1)
                mem.copy(out_meta + layout.IMG_META_WORLD_TO_CAMERA, meta + layout.IMG_META_WORLD_TO_CAMERA, 64)
            }
            let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, dst, out_meta)
            ffi.lml_img_free(src)
            ffi.lml_img_free(dst)
            if wok != 0 {
                return 0
            }
            args_log.err_value(mem.literal("imgtool: failed to write "))
            args_log.err_value(outf)
            args_log.err_value(mem.literal("\n"))
            return 1
        }
    }
    args_log.err_value(imgtool_tables.s_e_eq_need())
    return 1
}

fn makesky_worker(y0: i64, y1: i64, tid: i32, vctx: usize) {
    let img: usize = mem.load_usize(vctx + layout.SKY_CTX_IMAGE)
    let st: usize = mem.load_usize(vctx + layout.SKY_CTX_MODEL)
    let lams: usize = mem.load_usize(vctx + layout.SKY_CTX_WAVELENGTHS)
    let wx: usize = mem.load_usize(vctx + layout.SKY_CTX_WEIGHT_X)
    let wy: usize = mem.load_usize(vctx + layout.SKY_CTX_WEIGHT_Y)
    let wz: usize = mem.load_usize(vctx + layout.SKY_CTX_WEIGHT_Z)
    let sunDir: rec.Vec3f = codec.read_vec3f(vctx + layout.SKY_CTX_SUN_DIRECTION)
    let res: i32 = mem.load_i32(vctx + layout.SKY_CTX_RESOLUTION)
    let resf: f32 = res as f32
    let aces: usize = spectrum.colorspace_get_named(mem.literal("aces2065-1"))
    let rfx: usize = aces + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ
    var iy: i64 = y0
    while !(iy >= y1) {
        let iyi: i32 = iy as i32
        let fy: f32 = (iyi as f32 + 0.5 as f32) / resf
        var ix: i32 = 0
        while !(ix >= res) {
            let v: rec.Vec3f = skymodel.imgtool_equal_area_square_to_sphere((ix as f32 + 0.5 as f32) / resf, fy)
            if v.z > 0.0 as f32 {
                let theta_f: f32 = skymodel.imgtool_spherical_theta(v)
                let dot: f32 = linalg_shims.vec3_dot(v, sunDir)
                let gamma_f: f32 = float_bits.safe_acosf(dot)
                let theta: f64 = theta_f as f64
                let gamma: f64 = gamma_f as f64
                var li: i64 = 0
                var X: f32 = 0.0 as f32
                var Y: f32 = 0.0 as f32
                var Z: f32 = 0.0 as f32
                var X1: f32 = 0.0
                var Y1: f32 = 0.0
                var Z1: f32 = 0.0
                loop {
                    let lam_f: f32 = mem.load_f32(lams + li as usize * 4)
                    let rad_d: f64 = skymodel.imgtool_hosek_solar_radiance(st, theta, gamma, lam_f as f64)
                    let rad_f: f32 = rad_d as f32
                    let kx: f32 = mem.load_f32(wx + li as usize * 4)
                    let ky: f32 = mem.load_f32(wy + li as usize * 4)
                    let kz: f32 = mem.load_f32(wz + li as usize * 4)
                    X1 = ffi.fmuladd_f32(rad_f, kx, X)
                    Y1 = ffi.fmuladd_f32(rad_f, ky, Y)
                    Z1 = ffi.fmuladd_f32(rad_f, kz, Z)
                    let li1: i64 = li + 1
                    if !(li1 < 13) {
                        break
                    }
                    li = li1
                    X = X1
                    Y = Y1
                    Z = Z1
                }
                let xyz: rec.Vec3f = linalg_shims.vec3_make(X1, Y1, Z1)
                let rgb: rec.Vec3f = linalg_shims.mat3_mul_vec3(rfx, xyz)
                ffi.lml_img_set_channel(img, ix, iyi, 0, rgb.x)
                ffi.lml_img_set_channel(img, ix, iyi, 1, rgb.y)
                ffi.lml_img_set_channel(img, ix, iyi, 2, rgb.z)
            }
            let ix1: i32 = ix + 1
            ix = ix1
        }
        let iy1: i64 = iy + 1
        iy = iy1
    }
}

pub fn imgtool_cmd_makesky(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let out_file: usize = mem.stack(8, 8)
    let albedo: usize = mem.stack(4, 4)
    let turbidity: usize = mem.stack(4, 4)
    let elevation: usize = mem.stack(4, 4)
    let resolution: usize = mem.stack(4, 4)
    let lams: usize = mem.stack(52, 4)
    let wx: usize = mem.stack(52, 4)
    let wy: usize = mem.stack(52, 4)
    let wz: usize = mem.stack(52, 4)
    let basis: usize = mem.stack(104, 4)
    let state: usize = mem.stack(layout.AR_HOSEK_SKY_MODEL_STATE_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sctx: usize = mem.stack(layout.SKY_CTX_SIZE, 8)
    mem.store_usize(out_file, 0)
    mem.store_f32(albedo, 0.5 as f32)
    mem.store_f32(turbidity, 3.0 as f32)
    mem.store_f32(elevation, 10.0 as f32)
    mem.store_i32(resolution, 2048)
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("albedo"), albedo)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("turbidity"), turbidity)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("elevation"), elevation)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if !(r4 > 0) {
                        let r5: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("resolution"), resolution)
                        if r5 < 0 {
                            exit_aloop = 1
                            break
                        }
                        if !(r5 > 0) {
                            exit_aloop = 1
                            break
                        }
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let outf: usize = mem.load_usize(out_file)
        let alb: f32 = mem.load_f32(albedo)
        let turb: f32 = mem.load_f32(turbidity)
        let edeg: f32 = mem.load_f32(elevation)
        let res: i32 = mem.load_i32(resolution)
        let no_o: bool = outf == 0
        let a_lo: bool = !(alb >= 0.0 as f32)
        let a_hi: bool = !(alb <= 1.0 as f32)
        let t_lo: bool = !(turb >= 1.7 as f32)
        let t_hi: bool = !(turb <= 10.0 as f32)
        let e_lo: bool = !(edeg >= 0.0 as f32)
        let e_hi: bool = !(edeg <= 90.0 as f32)
        let r_lo: bool = res < 1
        let b0: bool = no_o || a_lo
        let b1: bool = a_hi || t_lo
        let b2: bool = t_hi || e_lo
        let b3: bool = e_hi || r_lo
        let ba: bool = b0 || b1
        if !(ba || (b2 || b3)) {
            let erad: f32 = edeg * 0.017453292 as f32
            let sc: f32 = ffi.lml_cosf(erad)
            let ss: f32 = ffi.lml_sinf(erad)
            let sunDir: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, sc, ss)
            var ki: i32 = 0
            var qk: i32 = 0
            loop {
                let lv: f32 = ffi.fmuladd_f32(ki as f32 / 12.0 as f32, 400.0 as f32, 320.0 as f32)
                mem.store_f32(lams + ki as i64 as usize * 4, lv)
                let ki1: i32 = ki + 1
                if ki1 < 13 {
                    ki = ki1
                    continue
                }
                qk = 0
                break
            }
            while !(qk >= 13) {
                var qj: i32 = 0
                loop {
                    let qj64: i64 = qj as i64
                    let qlv: f32 = mem.load_f32(lams + qj64 as usize * 4)
                    let qv: f32 = if qj == qk { 1.0 as f32 } else { 0.0 as f32 }
                    let o0: i64 = qj64 << 1
                    let o1: i64 = o0 + 1
                    mem.store_f32(basis + o0 as usize * 4, qlv)
                    mem.store_f32(basis + o1 as usize * 4, qv)
                    let qj1: i32 = qj + 1
                    if !(qj1 < 13) {
                        break
                    }
                    qj = qj1
                }
                let bxyz: rec.Vec3f = skymodel.imgtool_piecewise_to_xyz(basis, 26)
                let qk64: i64 = qk as i64
                mem.store_f32(wx + qk64 as usize * 4, bxyz.x)
                mem.store_f32(wy + qk64 as usize * 4, bxyz.y)
                mem.store_f32(wz + qk64 as usize * 4, bxyz.z)
                let qk1: i32 = qk + 1
                qk = qk1
            }
            skymodel.imgtool_hosek_init(state, erad as f64, turb as f64, alb as f64)
            let iok: i32 = ffi.lml_img_init(img, res, res, 3, 2, 0)
            if iok == 0 {
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                return 1
            }
            ffi.lml_parallel_init(0)
            mem.store_usize(sctx + layout.SKY_CTX_IMAGE, img)
            mem.store_usize(sctx + layout.SKY_CTX_MODEL, state)
            mem.store_usize(sctx + layout.SKY_CTX_WAVELENGTHS, lams)
            mem.store_usize(sctx + layout.SKY_CTX_WEIGHT_X, wx)
            mem.store_usize(sctx + layout.SKY_CTX_WEIGHT_Y, wy)
            mem.store_usize(sctx + layout.SKY_CTX_WEIGHT_Z, wz)
            codec.write_vec3f(sctx + layout.SKY_CTX_SUN_DIRECTION, sunDir)
            mem.store_i32(sctx + layout.SKY_CTX_RESOLUTION, res)
            ffi.lml_parallel_for(0, res as i64, 4, mem.function(makesky_worker), sctx)
            let wok: i32 = img_ops.imgtool_write_image_cs(outf, img, 4)
            ffi.lml_img_free(img)
            if wok != 0 {
                return 0
            }
            args_log.err_value(mem.literal("imgtool: failed to write "))
            args_log.err_value(outf)
            args_log.err_value(mem.literal("\n"))
            return 1
        }
    }
    args_log.err_value(imgtool_tables.s_e_sky_need())
    return 1
}

fn welford_add(w: usize, x: f64) {
    let pn: usize = w + layout.WELFORD_COUNT
    let pm: usize = w + layout.WELFORD_MEAN
    let ps: usize = w + layout.WELFORD_SQUARED_ERROR
    let n0: i64 = mem.load_i64(pn)
    let mean0: f64 = mem.load_f64(pm)
    let s0: f64 = mem.load_f64(ps)
    let n1: i64 = n0 + 1
    mem.store_i64(pn, n1)
    let d1: f64 = x - mean0
    let mean1: f64 = mean0 + (d1 / n1 as f64)
    mem.store_f64(pm, mean1)
    mem.store_f64(ps, s0 + (d1 * (x - mean1)))
}

pub fn imgtool_cmd_error(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let ref_file: usize = mem.stack(8, 8)
    let err_file: usize = mem.stack(8, 8)
    let metric_s: usize = mem.stack(8, 8)
    let crop_s: usize = mem.stack(8, 8)
    let crop_w: usize = mem.stack(16, 4)
    let matched: usize = mem.stack(8, 8)
    let ref_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let cur_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tmp_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let err_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ref_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let pos_files: usize = ffi.lml_alloc_zero((if argc > 0 { argc } else { 1 }) as i64 << 3)
    if pos_files == 0 {
        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
        return 1
    }
    mem.store_usize(ref_file, 0)
    mem.store_usize(err_file, 0)
    mem.store_usize(metric_s, mem.literal("MSE"))
    mem.store_usize(crop_s, 0)
    mem.store_usize(matched, 0)
    let cw1: usize = crop_w + 4
    let cw2: usize = crop_w + 8
    let cw3: usize = crop_w + 12
    mem.store_i32(crop_w, -1)
    mem.store_i32(cw1, 0)
    mem.store_i32(cw2, -1)
    mem.store_i32(cw3, 0)
    mem.store_i32(idx, 2)
    var npos: i32 = 0
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("reference"), ref_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        var npos_n: i32 = 0
        if r1 > 0 {
            npos_n = npos
        } else {
            let r2: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("errorfile"), err_file)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if r2 > 0 {
                npos_n = npos
            } else {
                let r3: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("metric"), metric_s)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if r3 > 0 {
                    npos_n = npos
                } else {
                    let r4: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("crop"), crop_s)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if r4 > 0 {
                        npos_n = npos
                    } else {
                        let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                        let c0: u8 = mem.load_u8(arg)
                        let isf: bool = c0 == 45
                        if isf || (c0 == 0) {
                            exit_aloop = 1
                            break
                        }
                        mem.store_usize(pos_files + npos as i64 as usize * 8, arg)
                        let npos1: i32 = npos + 1
                        npos_n = npos1
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        npos = npos_n
    }
    if exit_aloop == 0 {
        let rf: usize = mem.load_usize(ref_file)
        let nr: bool = rf == 0
        if !(nr || (npos <= 0)) {
            let ms: usize = mem.load_usize(metric_s)
            let m0: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MAE"))
            let m1: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MSE"))
            let m2: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MRSE"))
            let b0: bool = m0 != 0
            let b1: bool = m1 != 0
            let b2: bool = m2 != 0
            let mid: i32 = if b0 { 0 } else { if b1 { 1 } else { if b2 { 2 } else { -1 } } }
            if !(mid < 0) {
                var visit_res_files: bool = false
                let csp: usize = mem.load_usize(crop_s)
                let has_cr: bool = csp != 0
                if has_cr {
                    let cok: i32 = img_ops.imgtool_parse_csv_i32s(csp, crop_w, 4)
                    if cok != 0 {
                        let x0_v: i32 = mem.load_i32(crop_w)
                        let x1_v0: i32 = mem.load_i32(cw1)
                        let y0_v: i32 = mem.load_i32(cw2)
                        let y1_v0: i32 = mem.load_i32(cw3)
                        let x1n: bool = x1_v0 < 0
                        let x1_v: i32 = if x1n { x0_v - x1_v0 } else { x1_v0 }
                        let y1n: bool = y1_v0 < 0
                        let y1_v: i32 = if y1n { y0_v - y1_v0 } else { y1_v0 }
                        mem.store_i32(cw1, x1_v)
                        mem.store_i32(cw3, y1_v)
                        visit_res_files = true
                    }
                } else {
                    visit_res_files = true
                }
                if visit_res_files {
                    var files: usize = 0
                    var nfiles: i32 = 0
                    var owned: bool = false
                    if npos == 1 {
                        let p0: usize = mem.load_usize(pos_files)
                        let mcnt: i32 = img_ops.imgtool_matching_filenames(p0, matched)
                        let mlist: usize = mem.load_usize(matched)
                        if !(mcnt > 0) {
                            ffi.lml_free(pos_files)
                            args_log.err_value(mem.literal("imgtool: no matching filenames found"))
                            args_log.err_value(mem.literal("\n"))
                            return 1
                        }
                        files = mlist
                        nfiles = mcnt
                        owned = true
                    } else {
                        files = pos_files
                        nfiles = npos
                        owned = false
                    }
                    let rok: i32 = img_ops.imgtool_read_image_meta(rf, ref_img, ref_meta)
                    if rok != 0 {
                        var visit_prep_welford: bool = false
                        let ref_cs: i32 = mem.load_i32(ref_meta + layout.IMG_META_CS_ID)
                        let cx0: i32 = mem.load_i32(crop_w)
                        let cy0: i32 = mem.load_i32(cw2)
                        let cx1: i32 = mem.load_i32(cw1)
                        let cy1: i32 = mem.load_i32(cw3)
                        let do_crop: bool = has_cr != false
                        if do_crop {
                            let crk: i32 = img_ops.imgtool_image_crop(ref_img, tmp_img, cx0, cy0, cx1, cy1)
                            if crk != 0 {
                                ffi.lml_img_free(ref_img)
                                let v_cr: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                codec.write_pbrt_image(ref_img, v_cr)
                                visit_prep_welford = true
                            } else {
                                ffi.lml_img_free(ref_img)
                                args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                            }
                        } else {
                            visit_prep_welford = true
                        }
                        if visit_prep_welford {
                            let rw: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_WIDTH)
                            let rh: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_HEIGHT)
                            let rc: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_CHANNELS)
                            if rc > 64 {
                                ffi.lml_img_free(ref_img)
                                args_log.err_value(mem.literal("imgtool: channel count exceeds 64-channel limit.\n"))
                            } else {
                                var visit_fail_warr_oom: bool = false
                                let rw64: i64 = rw as i64
                                let rc64: i64 = rc as i64
                                let w0_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(rw64, rh as i64)
                                let w1_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(w0_ov.value, rc64)
                                let w2_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(w1_ov.value, 24)
                                let wbytes: i64 = w2_ov.value
                                if (w0_ov.flag || w1_ov.flag) || w2_ov.flag {
                                    visit_fail_warr_oom = true
                                } else {
                                    let warr: usize = ffi.lml_alloc_zero(wbytes)
                                    if warr == 0 {
                                        visit_fail_warr_oom = true
                                    } else {
                                        var fi: i32 = 0
                                        var sum_err: f64 = 0.0
                                        var exit_floop: i32 = 0
                                        var fn_value: usize = 0
                                        loop {
                                            if fi >= nfiles {
                                                exit_floop = 0
                                                break
                                            }
                                            fn_value = mem.load_usize(files + fi as i64 as usize * 8)
                                            let fok: i32 = img_ops.imgtool_read_image_meta(fn_value, cur_img, meta)
                                            if fok == 0 {
                                                exit_floop = 1
                                                break
                                            }
                                            if do_crop {
                                                let crk2: i32 = img_ops.imgtool_image_crop(cur_img, tmp_img, cx0, cy0, cx1, cy1)
                                                if crk2 == 0 {
                                                    exit_floop = 2
                                                    break
                                                }
                                                ffi.lml_img_free(cur_img)
                                                let v_cr2: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                                codec.write_pbrt_image(cur_img, v_cr2)
                                            }
                                            let cw: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_WIDTH)
                                            let ch_i: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_HEIGHT)
                                            let cc_i: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_CHANNELS)
                                            let ew_f: bool = cw == rw
                                            let eh_f: bool = ch_i == rh
                                            let ec_f: bool = cc_i == rc
                                            if !((ew_f && eh_f) && ec_f) {
                                                exit_floop = 2
                                                break
                                            }
                                            let fcs: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
                                            let fcs_ok: i32 = img_ops.imgtool_cs_compat(fcs, ref_cs)
                                            if fcs_ok == 0 {
                                                exit_floop = 3
                                                break
                                            }
                                            let ev: f32 = img_ops.imgtool_image_diff_metric(cur_img, ref_img, mid, 0, 0)
                                            let sum_e_n: f64 = sum_err + ev as f64
                                            var y: i32 = 0
                                            while !(y >= rh) {
                                                var x: i32 = 0
                                                while !(x >= rw) {
                                                    var c: i32 = 0
                                                    loop {
                                                        let v: f32 = ffi.lml_img_get_channel(cur_img, x, y, c, 1)
                                                        var wv_f: f32 = 0.0
                                                        if mid == 2 {
                                                            let vr: f32 = ffi.lml_img_get_channel(ref_img, x, y, c, 1)
                                                            let v_rel: f32 = v / (0.01 as f32 + vr)
                                                            wv_f = v_rel
                                                        } else {
                                                            wv_f = v
                                                        }
                                                        let wp: usize = warr + ((((y as i64 * rw64) + x as i64) * rc64) + c as i64) as usize * layout.WELFORD_SIZE
                                                        welford_add(wp, wv_f as f64)
                                                        let c1: i32 = c + 1
                                                        if !(c1 < rc) {
                                                            break
                                                        }
                                                        c = c1
                                                    }
                                                    let x1: i32 = x + 1
                                                    x = x1
                                                }
                                                let y1: i32 = y + 1
                                                y = y1
                                            }
                                            ffi.lml_img_free(cur_img)
                                            let fi1: i32 = fi + 1
                                            fi = fi1
                                            sum_err = sum_e_n
                                        }
                                        match exit_floop {
                                            0 => {
                                                var visit_clean_ok: bool = false
                                                let est: f64 = sum_err / nfiles as f64
                                                ffi.lml_buf_init(buf)
                                                let mstr0: usize = if b2 { mem.literal("MRSE") } else { mem.literal("MSE") }
                                                let mstr: usize = if b0 { mem.literal("MAE") } else { mstr0 }
                                                ffi.lml_buf_push_cstr(buf, mstr)
                                                ffi.lml_buf_push_cstr(buf, mem.literal(" estimate = "))
                                                img_ops.imgtool_fmt_f64_general(buf, est, 9)
                                                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
                                                let bdata: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
                                                let blen: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
                                                ffi.lml_stdout_write(bdata, blen)
                                                ffi.lml_buf_free(buf)
                                                let efp: usize = mem.load_usize(err_file)
                                                if efp != 0 {
                                                    let eok: i32 = ffi.lml_img_init(err_img, rw, rh, 1, 2, 0)
                                                    if eok != 0 {
                                                        let rcf: f32 = rc as f32
                                                        var y_e: i32 = 0
                                                        while !(y_e >= rh) {
                                                            var x_e: i32 = 0
                                                            while !(x_e >= rw) {
                                                                var c_e: i32 = 0
                                                                var vs_e: f64 = 0.0
                                                                var vs_e1: f64 = 0.0
                                                                loop {
                                                                    let wpe: usize = warr + ((((y_e as i64 * rw64) + x_e as i64) * rc64) + c_e as i64) as usize * layout.WELFORD_SIZE
                                                                    let ne: i64 = mem.load_i64(wpe + layout.WELFORD_COUNT)
                                                                    let se: f64 = mem.load_f64(wpe + layout.WELFORD_SQUARED_ERROR)
                                                                    let gt1_e: bool = ne > 1
                                                                    vs_e1 = vs_e + (if gt1_e { se / (ne - 1) as f64 } else { 0.0 })
                                                                    let c_e1: i32 = c_e + 1
                                                                    if !(c_e1 < rc) {
                                                                        break
                                                                    }
                                                                    c_e = c_e1
                                                                    vs_e = vs_e1
                                                                }
                                                                ffi.lml_img_set_channel(err_img, x_e, y_e, 0, vs_e1 as f32 / rcf)
                                                                let x_e1: i32 = x_e + 1
                                                                x_e = x_e1
                                                            }
                                                            let y_e1: i32 = y_e + 1
                                                            y_e = y_e1
                                                        }
                                                        let wok: i32 = img_ops.imgtool_write_image_cs(efp, err_img, 0)
                                                        ffi.lml_img_free(err_img)
                                                        if wok == 0 {
                                                            ffi.lml_free(warr)
                                                            ffi.lml_img_free(ref_img)
                                                            args_log.err_value(mem.literal("imgtool: failed to write "))
                                                            args_log.err_value(efp)
                                                            args_log.err_value(mem.literal("\n"))
                                                        } else {
                                                            visit_clean_ok = true
                                                        }
                                                    } else {
                                                        ffi.lml_free(warr)
                                                        ffi.lml_img_free(ref_img)
                                                        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                                                    }
                                                } else {
                                                    visit_clean_ok = true
                                                }
                                                if visit_clean_ok {
                                                    ffi.lml_free(warr)
                                                    ffi.lml_img_free(ref_img)
                                                    if owned {
                                                        var oi: i32 = 0
                                                        loop {
                                                            let os: usize = mem.load_usize(files + oi as i64 as usize * 8)
                                                            ffi.lml_free(os)
                                                            let oi1: i32 = oi + 1
                                                            if !(oi1 < nfiles) {
                                                                break
                                                            }
                                                            oi = oi1
                                                        }
                                                        ffi.lml_free(files)
                                                    }
                                                    ffi.lml_free(pos_files)
                                                    return 0
                                                }
                                            }
                                            1 => {
                                                ffi.lml_free(warr)
                                                ffi.lml_img_free(ref_img)
                                                args_log.err_value(mem.literal("imgtool: failed to read "))
                                                args_log.err_value(fn_value)
                                                args_log.err_value(mem.literal("\n"))
                                            }
                                            2 => {
                                                ffi.lml_img_free(cur_img)
                                                ffi.lml_free(warr)
                                                ffi.lml_img_free(ref_img)
                                                args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                                            }
                                            _ => {
                                                ffi.lml_img_free(cur_img)
                                                ffi.lml_free(warr)
                                                ffi.lml_img_free(ref_img)
                                                args_log.err_value(mem.literal("imgtool: image color spaces differ.\n"))
                                            }
                                        }
                                    }
                                }
                                if visit_fail_warr_oom {
                                    ffi.lml_img_free(ref_img)
                                    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                                }
                            }
                        }
                    } else {
                        args_log.err_value(mem.literal("imgtool: failed to read "))
                        args_log.err_value(rf)
                        args_log.err_value(mem.literal("\n"))
                    }
                    if owned {
                        var ei: i32 = 0
                        loop {
                            let es: usize = mem.load_usize(files + ei as i64 as usize * 8)
                            ffi.lml_free(es)
                            let ei1: i32 = ei + 1
                            if !(ei1 < nfiles) {
                                break
                            }
                            ei = ei1
                        }
                        ffi.lml_free(files)
                    }
                    ffi.lml_free(pos_files)
                    return 1
                }
            }
        }
    }
    ffi.lml_free(pos_files)
    args_log.err_value(mem.literal("imgtool error: must specify --reference and base filename prefix.\n"))
    return 1
}

pub fn imgtool_cmd_falsecolor(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let pm: usize = mem.stack(4, 4)
    let ramp: usize = mem.stack(4, 4)
    let maxv: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let out_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_i32(pm, 0)
    mem.store_i32(ramp, 0)
    mem.store_f32(maxv, mem.f32_from_bits(0xff800000))
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("plusminus"), pm)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("ramp"), ramp)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("maxvalue"), maxv)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if !(r4 > 0) {
                        let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                        let c0: u8 = mem.load_u8(arg)
                        let isf: bool = c0 == 45
                        if isf || (c0 == 0) {
                            exit_aloop = 1
                            break
                        }
                        let cur_fc: usize = mem.load_usize(in_file)
                        if cur_fc != 0 {
                            exit_aloop = 1
                            break
                        }
                        mem.store_usize(in_file, arg)
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let outf: usize = mem.load_usize(out_file)
        let rv: i32 = mem.load_i32(ramp)
        let is_ramp: bool = rv != 0
        let no_o: bool = outf == 0
        let no_i: bool = inf == 0
        if !(no_o || (!is_ramp && no_i)) {
            var visit_find_max: bool = false
            if is_ramp {
                let rok0: i32 = ffi.lml_img_init(img, 10, 300, 1, 2, 0)
                if rok0 == 0 {
                    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                    return 1
                }
                var y: i32 = 0
                while !(y >= 300) {
                    var x: i32 = 0
                    loop {
                        ffi.lml_img_set_channel(img, x, y, 0, (299 - y) as f32 / 299.0 as f32)
                        let x1: i32 = x + 1
                        if !(x1 < 10) {
                            break
                        }
                        x = x1
                    }
                    let y1: i32 = y + 1
                    y = y1
                }
                visit_find_max = true
            } else {
                let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, 0)
                if rok != 0 {
                    visit_find_max = true
                }
            }
            if visit_find_max {
                let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                let chf: f32 = ch as f32
                let mv0: f32 = mem.load_f32(maxv)
                var max_val: f32 = 0.0
                if mv0 == mem.f32_from_bits(0xff800000) {
                    var y_m: i32 = 0
                    var mx: f32 = mem.f32_from_bits(0xff800000)
                    loop {
                        if y_m >= h {
                            max_val = mx
                            break
                        }
                        var x_m: i32 = 0
                        var mx_c: f32 = mx
                        var mx_x: f32 = 0.0
                        loop {
                            if x_m >= w {
                                mx_x = mx_c
                                break
                            }
                            var c_m: i32 = 0
                            var s_m: f32 = 0.0 as f32
                            var s_m1: f32 = 0.0
                            loop {
                                let v_m: f32 = ffi.lml_img_get_channel(img, x_m, y_m, c_m, 1)
                                s_m1 = s_m + v_m
                                let c_m1: i32 = c_m + 1
                                if !(c_m1 < ch) {
                                    break
                                }
                                c_m = c_m1
                                s_m = s_m1
                            }
                            let a_m: f32 = ffi.fabs_f32(s_m1 / chf)
                            let mx_n: f32 = if a_m > mx_c { a_m } else { mx_c }
                            let x_m1: i32 = x_m + 1
                            x_m = x_m1
                            mx_c = mx_n
                        }
                        let y_m1: i32 = y_m + 1
                        y_m = y_m1
                        mx = mx_x
                    }
                } else {
                    max_val = mv0
                }
                let ook: i32 = ffi.lml_img_init(out_im, w, h, 3, 1, 0)
                if ook == 0 {
                    ffi.lml_img_free(img)
                    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                    return 1
                }
                let pmv: i32 = mem.load_i32(pm)
                let is_pm: bool = pmv != 0
                var yo: i32 = 0
                while !(yo >= h) {
                    var xo: i32 = 0
                    while !(xo >= w) {
                        var co: i32 = 0
                        var so: f32 = 0.0 as f32
                        var so1: f32 = 0.0
                        loop {
                            let vo: f32 = ffi.lml_img_get_channel(img, xo, yo, co, 1)
                            so1 = so + vo
                            let co1: i32 = co + 1
                            if !(co1 < ch) {
                                break
                            }
                            co = co1
                            so = so1
                        }
                        let avgo: f32 = so1 / chf
                        let mv_ok: bool = max_val > 0.0 as f32
                        let rel1: f32 = if mv_ok { avgo / max_val } else { 0.0 as f32 }
                        let rel: f32 = if (rel1 != rel1 || rel1 != rel1) { 0.0 as f32 } else { rel1 }
                        var sr: f32 = 0.0
                        var sg: f32 = 0.0
                        var sb: f32 = 0.0
                        if is_pm {
                            let pos_r: bool = rel > 0.0 as f32
                            let arel: f32 = ffi.fabs_f32(rel)
                            let rr_pm: f32 = if pos_r { 0.0 as f32 } else { arel }
                            let rg_pm: f32 = if pos_r { rel } else { 0.0 as f32 }
                            sr = rr_pm
                            sg = rg_pm
                            sb = 0.0 as f32
                        } else {
                            let rcl: f32 = float_bits.clampf(rel, 0.0 as f32, 1.0 as f32)
                            let idx0: i32 = (rcl * 256.0 as f32) as i32
                            let idx1: i32 = if idx0 < 0 { 0 } else { idx0 }
                            let o0: i64 = (if idx1 > 255 { 255 } else { idx1 }) as i64 * 3
                            let o1: i64 = o0 + 1
                            let o2: i64 = o0 + 2
                            let rr_v: f32 = mem.load_f32(imgtool_tables.viridis_rgb() + o0 as usize * 4)
                            let rg_v: f32 = mem.load_f32(imgtool_tables.viridis_rgb() + o1 as usize * 4)
                            let rb_v: f32 = mem.load_f32(imgtool_tables.viridis_rgb() + o2 as usize * 4)
                            sr = rr_v
                            sg = rg_v
                            sb = rb_v
                        }
                        let lr: f32 = ffi.lml_srgb_to_linear(sr)
                        let lg: f32 = ffi.lml_srgb_to_linear(sg)
                        let lb: f32 = ffi.lml_srgb_to_linear(sb)
                        ffi.lml_img_set_channel(out_im, xo, yo, 0, lr)
                        ffi.lml_img_set_channel(out_im, xo, yo, 1, lg)
                        ffi.lml_img_set_channel(out_im, xo, yo, 2, lb)
                        let xo1: i32 = xo + 1
                        xo = xo1
                    }
                    let yo1: i32 = yo + 1
                    yo = yo1
                }
                let wok: i32 = img_ops.imgtool_write_image_cs(outf, out_im, 0)
                ffi.lml_img_free(img)
                ffi.lml_img_free(out_im)
                if wok != 0 {
                    return 0
                }
                args_log.err_value(mem.literal("imgtool: failed to write "))
                args_log.err_value(outf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
        }
    }
    args_log.err_value(imgtool_tables.s_e_fc_need())
    return 1
}

pub fn imgtool_cmd_scalenormalmap(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let scale: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_f32(scale, 1.0 as f32)
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("scale"), scale)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                let c0: u8 = mem.load_u8(arg)
                let isf: bool = c0 == 45
                if isf || (c0 == 0) {
                    exit_aloop = 1
                    break
                }
                let cur_sn: usize = mem.load_usize(in_file)
                if cur_sn != 0 {
                    exit_aloop = 1
                    break
                }
                mem.store_usize(in_file, arg)
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let outf: usize = mem.load_usize(out_file)
        let ni: bool = inf == 0
        if !(ni || (outf == 0)) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, meta)
            if rok != 0 {
                let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                let snm_ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                if !(snm_ch >= 3) {
                    ffi.lml_img_free(img)
                    args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                    return 1
                }
                let sc: f32 = mem.load_f32(scale)
                var y: i32 = 0
                while !(y >= h) {
                    var x: i32 = 0
                    loop {
                        let r0: f32 = ffi.lml_img_get_channel(img, x, y, 0, 1)
                        let g0: f32 = ffi.lml_img_get_channel(img, x, y, 1, 1)
                        let nx0: f32 = ffi.fmuladd_f32(2.0 as f32, r0, -1.0 as f32)
                        let ny0: f32 = ffi.fmuladd_f32(2.0 as f32, g0, -1.0 as f32)
                        let nx: f32 = nx0 * sc
                        let ny: f32 = ny0 * sc
                        let nx2: f32 = nx * nx
                        let nz: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (nx2 + (ny * ny)))
                        let or: f32 = ffi.fmuladd_f32(nx, 0.5 as f32, 0.5 as f32)
                        let og: f32 = ffi.fmuladd_f32(ny, 0.5 as f32, 0.5 as f32)
                        let ob: f32 = ffi.fmuladd_f32(nz, 0.5 as f32, 0.5 as f32)
                        ffi.lml_img_set_channel(img, x, y, 0, or)
                        ffi.lml_img_set_channel(img, x, y, 1, og)
                        ffi.lml_img_set_channel(img, x, y, 2, ob)
                        let x1: i32 = x + 1
                        if !(x1 < w) {
                            break
                        }
                        x = x1
                    }
                    let y1: i32 = y + 1
                    y = y1
                }
                let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, img, meta)
                ffi.lml_img_free(img)
                if wok != 0 {
                    return 0
                }
                args_log.err_value(mem.literal("imgtool: failed to write "))
                args_log.err_value(outf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
        }
    }
    args_log.err_value(imgtool_tables.s_e_sn_need())
    return 1
}

pub fn imgtool_cmd_makeemitters(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let ds: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_i32(ds, 1)
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("downsample"), ds)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
            let c0: u8 = mem.load_u8(arg)
            let isf: bool = c0 == 45
            if isf || (c0 == 0) {
                exit_aloop = 1
                break
            }
            let cur_me: usize = mem.load_usize(in_file)
            if cur_me != 0 {
                exit_aloop = 1
                break
            }
            mem.store_usize(in_file, arg)
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let ds_chk: i32 = mem.load_i32(ds)
        let ni: bool = inf == 0
        if !(ni || (ds_chk <= 0)) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, 0)
            if rok != 0 {
                let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                let me_ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                if !(me_ch >= 3) {
                    ffi.lml_img_free(img)
                    args_log.err_value(mem.literal("imgtool: incompatible image dimensions/channels\n"))
                    return 1
                }
                let w64: i64 = w as i64
                let h64: i64 = h as i64
                let wf: f32 = w as f32
                let hf: f32 = h as f32
                let aspect: f32 = wf / hf
                let hasp: f32 = aspect * 0.5 as f32
                let rate: i32 = mem.load_i32(ds)
                let rate64: i64 = rate as i64
                ffi.lml_buf_init(buf)
                ffi.lml_buf_push_cstr(buf, imgtool_tables.s_e_me_hdr())
                let bdp: usize = buf + layout.LML_BYTE_BUF_DATA
                let blp: usize = buf + layout.LML_BYTE_BUF_LENGTH
                var y: i64 = 0
                while !(y >= h64) {
                    let rem_y: i64 = h64 - y
                    let dy_in: i64 = if rate64 < rem_y { rate64 } else { rem_y }
                    var x: i64 = 0
                    while !(x >= w64) {
                        let rem_x: i64 = w64 - x
                        let dx_in: i64 = if rate64 < rem_x { rate64 } else { rem_x }
                        let tile_cnt_f: f32 = (dy_in * dx_in) as f32
                        var dy: i64 = 0
                        var sr: f32 = 0.0 as f32
                        var sg: f32 = 0.0 as f32
                        var sb: f32 = 0.0 as f32
                        while !(dy >= dy_in) {
                            let py: i32 = (y + dy) as i32
                            var dx: i64 = 0
                            var sr_c: f32 = sr
                            var sg_c: f32 = sg
                            var sb_c: f32 = sb
                            var sr_dy: f32 = 0.0
                            var sg_dy: f32 = 0.0
                            var sb_dy: f32 = 0.0
                            loop {
                                let px: i32 = (x + dx) as i32
                                let pr: f32 = ffi.lml_img_get_channel(img, px, py, 0, 1)
                                let pg: f32 = ffi.lml_img_get_channel(img, px, py, 1, 1)
                                let pb: f32 = ffi.lml_img_get_channel(img, px, py, 2, 1)
                                let sr_a: f32 = sr_c + pr
                                let sg_a: f32 = sg_c + pg
                                let sb_a: f32 = sb_c + pb
                                let dx1: i64 = dx + 1
                                if !(dx1 < dx_in) {
                                    sr_dy = sr_a
                                    sg_dy = sg_a
                                    sb_dy = sb_a
                                    break
                                }
                                dx = dx1
                                sr_c = sr_a
                                sg_c = sg_a
                                sb_c = sb_a
                            }
                            let dy1: i64 = dy + 1
                            dy = dy1
                            sr = sr_dy
                            sg = sg_dy
                            sb = sb_dy
                        }
                        let ar: f32 = sr / tile_cnt_f
                        let ag: f32 = sg / tile_cnt_f
                        let ab: f32 = sb / tile_cnt_f
                        ffi.lml_buf_push_cstr(buf, mem.literal("AreaLightSource \"diffuse\" \"rgb L\" [ "))
                        ffi.lml_fmt_f64(buf, ar as f64, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, ag as f64, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, ab as f64, 6)
                        ffi.lml_buf_push_cstr(buf, mem.literal(" ]\n"))
                        let xp: i64 = x + rate64
                        let x1i: i64 = if xp > w64 { w64 } else { xp }
                        let yp: i64 = y + rate64
                        let y1i: i64 = if yp > h64 { h64 } else { yp }
                        let fx0: f32 = (aspect * (1.0 as f32 - (x as f32 / wf))) - hasp
                        let fx1: f32 = (aspect * (1.0 as f32 - (x1i as f32 / wf))) - hasp
                        let fy0: f32 = 1.0 as f32 - (y as f32 / hf)
                        let fy1: f32 = 1.0 as f32 - (y1i as f32 / hf)
                        let dx0: f64 = fx0 as f64
                        let dx1d: f64 = fx1 as f64
                        let dy0: f64 = fy0 as f64
                        let dy1d: f64 = fy1 as f64
                        ffi.lml_buf_push_cstr(buf, mem.literal("Shape \"bilinear\" \"point3 P\" [ "))
                        ffi.lml_fmt_f64(buf, dx0, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, dy0, 6)
                        ffi.lml_buf_push_cstr(buf, mem.literal(" 0 "))
                        ffi.lml_fmt_f64(buf, dx1d, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, dy0, 6)
                        ffi.lml_buf_push_cstr(buf, mem.literal(" 0 "))
                        ffi.lml_fmt_f64(buf, dx0, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, dy1d, 6)
                        ffi.lml_buf_push_cstr(buf, mem.literal(" 0 "))
                        ffi.lml_fmt_f64(buf, dx1d, 6)
                        ffi.lml_buf_push_u8(buf, 32)
                        ffi.lml_fmt_f64(buf, dy1d, 6)
                        ffi.lml_buf_push_cstr(buf, mem.literal(" 0 ]\n"))
                        let bl: i32 = mem.load_i32(blp)
                        if bl >= 65536 {
                            let bd: usize = mem.load_usize(bdp)
                            ffi.lml_stdout_write(bd, bl)
                            mem.store_i32(blp, 0)
                        }
                        let x1: i64 = x + rate64
                        x = x1
                    }
                    let y1: i64 = y + rate64
                    y = y1
                }
                ffi.lml_buf_push_cstr(buf, mem.literal("AttributeEnd\n"))
                let bd2: usize = mem.load_usize(bdp)
                let bl2: i32 = mem.load_i32(blp)
                ffi.lml_stdout_write(bd2, bl2)
                ffi.lml_buf_free(buf)
                ffi.lml_img_free(img)
                return 0
            }
        }
    }
    args_log.err_value(imgtool_tables.s_e_me_need())
    return 1
}
