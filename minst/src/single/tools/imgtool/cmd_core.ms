use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use runtime.args_log
use std.native as mem
use tables.imgtool_tables
use tools.float_text
use tools.imgtool.img_ops

fn flush_stdout_buf(buf: usize) {
    let lp: usize = buf + layout.LML_BYTE_BUF_LENGTH
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len_value: i32 = mem.load_i32(lp)
    if !(len_value > 0) {
        return
    }
    ffi.lml_stdout_write(data_value, len_value)
    mem.store_i32(lp, 0)
}

// Parse comma-separated channel list (e.g. "R,G,B" or "Y") into int indices.
// Strictly enforces: 1-ch images only have "Y"; >=3-ch images have R,G,B(,A).
// Rejects empty strings and trailing commas. Returns number of channels parsed, or 0 on error.
fn parse_channel_spec(spec: usize, img_ch: i32, out_idx: usize) -> i32 {
    let first_c: u8 = mem.load_u8(spec)
    if first_c == 0 {
        return 0
    }
    var p: usize = spec
    var cnt: i32 = 0
    var exit_loop: i32 = 0
    var cnt1: i32 = 0
    loop {
        let c0: u8 = mem.load_u8(p)
        if c0 == 0 {
            exit_loop = 0
            break
        }
        if cnt >= 64 {
            exit_loop = 0
            break
        }
        let is1ch: bool = img_ch == 1
        let isR: bool = c0 == 82
        let isG: bool = c0 == 71
        let isB: bool = c0 == 66
        let isA: bool = c0 == 65
        let isY: bool = c0 == 89
        let isr: bool = c0 == 114
        let isg: bool = c0 == 103
        let isb: bool = c0 == 98
        let isa: bool = c0 == 97
        let isy: bool = c0 == 121
        let mR: bool = isR || isr
        let mG: bool = isG || isg
        let mB: bool = isB || isb
        let mA: bool = isA || isa
        let idx_1ch: i32 = if isY || isy { 0 } else { -1 }
        let v3: i32 = if mG { 1 } else { if mB { 2 } else { if mA { 3 } else { -1 } } }
        let idx: i32 = if is1ch { idx_1ch } else { if mR { 0 } else { v3 } }
        let ok0: bool = idx >= 0
        if !(ok0 && (idx < img_ch)) {
            exit_loop = 0
            break
        }
        mem.store_i32(out_idx + cnt as i64 as usize * 4, idx)
        cnt1 = cnt + 1
        let c1: u8 = mem.load_u8(p + 1)
        if c1 == 0 {
            exit_loop = 1
            break
        }
        if c1 != 44 {
            exit_loop = 0
            break
        }
        let p_next: usize = p + 2
        p = p_next
        cnt = cnt1
    }
    return if exit_loop == 0 { 0 } else { cnt1 }
}

fn cs_name_to_id(name: usize) -> i32 {
    let e1: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("srgb"))
    if e1 != 0 {
        return 1
    }
    let e2: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("dci-p3"))
    if e2 != 0 {
        return 2
    }
    let e3: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("rec2020"))
    if e3 != 0 {
        return 3
    }
    let e4: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("aces2065-1"))
    return if e4 != 0 { 4 } else { 0 }
}

fn cs_id_to_ptr(id: i32) -> usize {
    let is2: bool = id == 2
    let is3: bool = id == 3
    let nm0: usize = if id == 4 { mem.literal("aces2065-1") } else { mem.literal("srgb") }
    let nm1: usize = if is3 { mem.literal("rec2020") } else { nm0 }
    let nm: usize = if is2 { mem.literal("dci-p3") } else { nm1 }
    let cs: usize = spectrum.colorspace_get_named(nm)
    return cs
}

fn append_transform(buf: usize, label: usize, matrix: usize) {
    ffi.lml_buf_push_cstr(buf, label)
    ffi.lml_buf_push_cstr(buf, mem.literal("[ "))
    var row: usize = 0
    while row < 4 {
        if row != 0 {
            ffi.lml_buf_push_cstr(buf, mem.literal(", "))
        }
        ffi.lml_buf_push_cstr(buf, mem.literal("[ "))
        var col: usize = 0
        while col < 4 {
            if col != 0 {
                ffi.lml_buf_push_cstr(buf, mem.literal(", "))
            }
            float_text.append_f32(buf, mem.load_f32(matrix + row * 16 + col * 4))
            col = col + 1
        }
        ffi.lml_buf_push_cstr(buf, mem.literal(" ]"))
        row = row + 1
    }
    ffi.lml_buf_push_cstr(buf, mem.literal(" ]\n"))
}

pub fn imgtool_cmd_info(argc: i32, argv: usize) -> i32 {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    if !(argc > 2) {
        ffi.lml_buf_free(buf)
        return 0
    }
    var ai: i32 = 2
    var err_value: i32 = 0
    while !(ai >= argc) {
        let fn_value: usize = mem.load_usize(argv + ai as i64 as usize * 8)
        let ok_value: i32 = img_ops.imgtool_read_image_meta(fn_value, img, meta)
        var err_n: i32 = 0
        if ok_value != 0 {
            let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
            let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
            let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
            let fmt: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
            ffi.lml_buf_push_cstr(buf, fn_value)
            ffi.lml_buf_push_cstr(buf, mem.literal(":\n"))
            ffi.lml_buf_push_cstr(buf, mem.literal("\tresolution ("))
            ffi.lml_fmt_i64(buf, w as i64)
            ffi.lml_buf_push_cstr(buf, mem.literal(", "))
            ffi.lml_fmt_i64(buf, h as i64)
            ffi.lml_buf_push_cstr(buf, mem.literal(")\n"))
            ffi.lml_buf_push_cstr(buf, mem.literal("\tpixel format: "))
            let is_u: bool = fmt == 0
            let fstr0: usize = if fmt == 1 { mem.literal("Half\n") } else { mem.literal("Float\n") }
            let fstr: usize = if is_u { mem.literal("U256\n") } else { fstr0 }
            ffi.lml_buf_push_cstr(buf, fstr)
            ffi.lml_buf_push_cstr(buf, mem.literal("\tcolor space : "))
            let cs_id: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
            if cs_id == 5 {
                let cc0: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA)
                let cc1: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 4)
                let cc2: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 8)
                let cc3: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 12)
                let cc4: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 16)
                let cc5: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 20)
                let cc6: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 24)
                let cc7: f32 = mem.load_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 28)
                ffi.lml_buf_push_cstr(buf, mem.literal(" r: "))
                ffi.lml_fmt_f64(buf, cc0 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" "))
                ffi.lml_fmt_f64(buf, cc1 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" g: "))
                ffi.lml_fmt_f64(buf, cc2 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" "))
                ffi.lml_fmt_f64(buf, cc3 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" b: "))
                ffi.lml_fmt_f64(buf, cc4 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" "))
                ffi.lml_fmt_f64(buf, cc5 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" w: "))
                ffi.lml_fmt_f64(buf, cc6 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal(" "))
                ffi.lml_fmt_f64(buf, cc7 as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
            } else {
                let c1: bool = cs_id == 1
                let c2: bool = cs_id == 2
                let c3: bool = cs_id == 3
                let cs0: usize = if cs_id == 4 { mem.literal("ACES\n") } else { mem.literal(" (unspecified)\n") }
                let cs1: usize = if c3 { mem.literal("rec2020\n") } else { cs0 }
                let cs2: usize = if c2 { mem.literal("DCI-P3\n") } else { cs1 }
                let cstr: usize = if c1 { mem.literal("sRGB\n") } else { cs2 }
                ffi.lml_buf_push_cstr(buf, cstr)
            }
            let hfr: i32 = mem.load_i32(meta + layout.IMG_META_HAS_FULL_RES)
            if hfr != 0 {
                let fw: i32 = mem.load_i32(meta + layout.IMG_META_FULL_W)
                let fh: i32 = mem.load_i32(meta + layout.IMG_META_FULL_H)
                ffi.lml_buf_push_cstr(buf, mem.literal("\tfull resolution ("))
                ffi.lml_fmt_i64(buf, fw as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                ffi.lml_fmt_i64(buf, fh as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(")\n"))
            }
            let hpb: i32 = mem.load_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS)
            if hpb != 0 {
                let bx0: i32 = mem.load_i32(meta + layout.IMG_META_XMIN)
                let by0: i32 = mem.load_i32(meta + layout.IMG_META_YMIN)
                let bx1: i32 = mem.load_i32(meta + layout.IMG_META_XMAX_EXCL)
                let by1: i32 = mem.load_i32(meta + layout.IMG_META_YMAX_EXCL)
                ffi.lml_buf_push_cstr(buf, mem.literal("\tpixel bounds ("))
                ffi.lml_fmt_i64(buf, bx0 as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                ffi.lml_fmt_i64(buf, by0 as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(") - ("))
                ffi.lml_fmt_i64(buf, bx1 as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                ffi.lml_fmt_i64(buf, by1 as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(")\n"))
            }
            let hrt: i32 = mem.load_i32(meta + layout.IMG_META_HAS_RENDER_TIME)
            if hrt != 0 {
                let rt_tot: f32 = mem.load_f32(meta + layout.IMG_META_RENDER_TIME)
                let rttd: f64 = rt_tot as f64
                let rt_ge0: bool = rttd >= 0.0
                if rt_ge0 && (rttd <= 9000000000000000.0) {
                    let rt_h64: i64 = rttd as i64 / 3600
                    let s1d: f64 = rttd - (rt_h64 * 3600) as f64
                    let s1_c0: f64 = if s1d >= 0.0 { s1d } else { 0.0 }
                    let rt_m64: i64 = (if s1_c0 <= 3600.0 { s1_c0 } else { 3600.0 }) as i64 / 60
                    let s2d: f64 = s1d - (rt_m64 * 60) as f64
                    ffi.lml_buf_push_cstr(buf, mem.literal("\trender time: "))
                    ffi.lml_fmt_i64(buf, rt_h64)
                    ffi.lml_buf_push_cstr(buf, mem.literal("h "))
                    ffi.lml_fmt_i64(buf, rt_m64)
                    ffi.lml_buf_push_cstr(buf, mem.literal("m "))
                    ffi.lml_fmt_f64(buf, s2d, 2)
                    ffi.lml_buf_push_cstr(buf, mem.literal("s (total "))
                    ffi.lml_fmt_f64(buf, rttd, 2)
                    ffi.lml_buf_push_cstr(buf, mem.literal("s)\n"))
                } else {
                    ffi.lml_buf_push_cstr(buf, mem.literal("\trender time: "))
                    img_ops.imgtool_fmt_f64_general(buf, rttd, 6)
                    ffi.lml_buf_push_cstr(buf, mem.literal("s\n"))
                }
            }
            let transforms = mem.load_i32(meta + layout.IMG_META_TRANSFORMS)
            if (transforms & 1) != 0 {
                append_transform(buf, mem.literal("\tcamera from world: "), meta + layout.IMG_META_WORLD_TO_CAMERA)
            }
            if (transforms & 2) != 0 {
                append_transform(buf, mem.literal("\tNDC from world: "), meta + layout.IMG_META_WORLD_TO_NDC)
            }
            let hspp: i32 = mem.load_i32(meta + layout.IMG_META_HAS_SPP)
            if hspp != 0 {
                let spp: i32 = mem.load_i32(meta + layout.IMG_META_SPP)
                ffi.lml_buf_push_cstr(buf, mem.literal("\tsamples per pixel: "))
                ffi.lml_fmt_i64(buf, spp as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
            }
            let hmse: i32 = mem.load_i32(meta + layout.IMG_META_HAS_MSE)
            if hmse != 0 {
                let mse: f32 = mem.load_f32(meta + layout.IMG_META_MSE)
                ffi.lml_buf_push_cstr(buf, mem.literal("\tMSE vs. reference image: "))
                img_ops.imgtool_fmt_f64_general(buf, mse as f64, 6)
                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
            }
            ffi.lml_buf_push_cstr(buf, mem.literal("\tChannels:\n"))
            var c: i32 = 0
            while !(c >= ch) {
                var y: i32 = 0
                var vmin: f32 = mem.f32_from_bits(0x7f800000)
                var vmax: f32 = mem.f32_from_bits(0xff800000)
                var vsum: f64 = 0.0
                var ninf: i32 = 0
                var nnan: i32 = 0
                var nval: i32 = 0
                while !(y >= h) {
                    var x: i32 = 0
                    var min_c: f32 = vmin
                    var max_c: f32 = vmax
                    var sum_c: f64 = vsum
                    var inf_c: i32 = ninf
                    var nan_c: i32 = nnan
                    var val_c: i32 = nval
                    var vmin_x: f32 = 0.0
                    var vmax_x: f32 = 0.0
                    var vsum_x: f64 = 0.0
                    var ninf_x: i32 = 0
                    var nnan_x: i32 = 0
                    var nval_x: i32 = 0
                    loop {
                        if x >= w {
                            vmin_x = min_c
                            vmax_x = max_c
                            vsum_x = sum_c
                            ninf_x = inf_c
                            nnan_x = nan_c
                            nval_x = val_c
                            break
                        }
                        let v: f32 = ffi.lml_img_get_channel(img, x, y, c, 1)
                        var min_n: f32 = 0.0
                        var max_n: f32 = 0.0
                        var sum_n: f64 = 0.0
                        var inf_n: i32 = 0
                        var nan_n: i32 = 0
                        var val_n: i32 = 0
                        if v != v || v != v {
                            let nan_inc: i32 = nan_c + 1
                            min_n = min_c
                            max_n = max_c
                            sum_n = sum_c
                            inf_n = inf_c
                            nan_n = nan_inc
                            val_n = val_c
                        } else {
                            let av: f32 = ffi.fabs_f32(v)
                            if av == mem.f32_from_bits(0x7f800000) {
                                let inf_inc: i32 = inf_c + 1
                                min_n = min_c
                                max_n = max_c
                                sum_n = sum_c
                                inf_n = inf_inc
                                nan_n = nan_c
                                val_n = val_c
                            } else {
                                let mn_v: f32 = if v < min_c { v } else { min_c }
                                let mx_v: f32 = if v > max_c { v } else { max_c }
                                let sm_v: f64 = sum_c + v as f64
                                let vl_inc: i32 = val_c + 1
                                min_n = mn_v
                                max_n = mx_v
                                sum_n = sm_v
                                inf_n = inf_c
                                nan_n = nan_c
                                val_n = vl_inc
                            }
                        }
                        let x1: i32 = x + 1
                        x = x1
                        min_c = min_n
                        max_c = max_n
                        sum_c = sum_n
                        inf_c = inf_n
                        nan_c = nan_n
                        val_c = val_n
                    }
                    let y1: i32 = y + 1
                    y = y1
                    vmin = vmin_x
                    vmax = vmax_x
                    vsum = vsum_x
                    ninf = ninf_x
                    nnan = nnan_x
                    nval = nval_x
                }
                ffi.lml_buf_push_cstr(buf, mem.literal("\t                       "))
                let is1ch: bool = ch == 1
                let isc0: bool = c == 0
                let isc1: bool = c == 1
                let ch_l0: u8 = if c == 2 { 66 } else { 65 }
                let ch_l1: u8 = if isc1 { 71 } else { ch_l0 }
                let ch_l2: u8 = if isc0 { 82 } else { ch_l1 }
                let ch_char: u8 = if is1ch { 89 } else { ch_l2 }
                ffi.lml_buf_push_u8(buf, ch_char)
                ffi.lml_buf_push_cstr(buf, mem.literal(": min "))
                img_ops.imgtool_fmt_f64_general_pad(buf, vmin as f64, 6, 12)
                ffi.lml_buf_push_cstr(buf, mem.literal(" max "))
                img_ops.imgtool_fmt_f64_general_pad(buf, vmax as f64, 6, 12)
                ffi.lml_buf_push_cstr(buf, mem.literal(" avg "))
                img_ops.imgtool_fmt_f64_general_pad(buf, vsum / nval as f64, 6, 12)
                ffi.lml_buf_push_cstr(buf, mem.literal(" ("))
                ffi.lml_fmt_i64(buf, ninf as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(" infinite, "))
                ffi.lml_fmt_i64(buf, nnan as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal(" not-a-number)\n"))
                let c_next: i32 = c + 1
                c = c_next
            }
            ffi.lml_img_free(img)
            flush_stdout_buf(buf)
            err_n = err_value
        } else {
            args_log.err_value(mem.literal("imgtool: failed to read "))
            args_log.err_value(fn_value)
            args_log.err_value(mem.literal("\n"))
            err_n = 1
        }
        let ai1: i32 = ai + 1
        ai = ai1
        err_value = err_n
    }
    ffi.lml_buf_free(buf)
    return err_value
}

pub fn imgtool_cmd_diff(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let out_file: usize = mem.stack(8, 8)
    let ref_file: usize = mem.stack(8, 8)
    let img_file: usize = mem.stack(8, 8)
    let metric_s: usize = mem.stack(8, 8)
    let chan_s: usize = mem.stack(8, 8)
    let crop_s: usize = mem.stack(8, 8)
    let difftol: usize = mem.stack(4, 4)
    let crop_w: usize = mem.stack(16, 4)
    let ch_idx: usize = mem.stack(256, 4)
    let ref_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let cur_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tmp_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let err_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ref_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let cur_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let max_err: usize = mem.stack(4, 4)
    let flip_mean: usize = mem.stack(4, 4)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    mem.store_usize(out_file, 0)
    mem.store_usize(ref_file, 0)
    mem.store_usize(img_file, 0)
    mem.store_usize(metric_s, mem.literal("MSE"))
    mem.store_usize(chan_s, 0)
    mem.store_usize(crop_s, 0)
    mem.store_f32(difftol, 0.0 as f32)
    let cw1: usize = crop_w + 4
    let cw2: usize = crop_w + 8
    let cw3: usize = crop_w + 12
    mem.store_i32(crop_w, -1)
    mem.store_i32(cw1, 0)
    mem.store_i32(cw2, -1)
    mem.store_i32(cw3, 0)
    mem.store_i32(idx, 2)
    var exit_arg_loop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_arg_loop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_arg_loop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("reference"), ref_file)
            if r2 < 0 {
                exit_arg_loop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("metric"), metric_s)
                if r3 < 0 {
                    exit_arg_loop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("channels"), chan_s)
                    if r4 < 0 {
                        exit_arg_loop = 1
                        break
                    }
                    if !(r4 > 0) {
                        let r5: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("crop"), crop_s)
                        if r5 < 0 {
                            exit_arg_loop = 1
                            break
                        }
                        if !(r5 > 0) {
                            let r6: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("difftol"), difftol)
                            if r6 < 0 {
                                exit_arg_loop = 1
                                break
                            }
                            if !(r6 > 0) {
                                let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                                let c0: u8 = mem.load_u8(arg)
                                let is_flag: bool = c0 == 45
                                if is_flag || (c0 == 0) {
                                    exit_arg_loop = 1
                                    break
                                }
                                let cur_f: usize = mem.load_usize(img_file)
                                if cur_f != 0 {
                                    exit_arg_loop = 1
                                    break
                                }
                                mem.store_usize(img_file, arg)
                            }
                        }
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_arg_loop == 0 {
        let rf: usize = mem.load_usize(ref_file)
        let imf: usize = mem.load_usize(img_file)
        let nr: bool = rf == 0
        if !(nr || (imf == 0)) {
            let ms: usize = mem.load_usize(metric_s)
            let m0: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MAE"))
            let m1: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MSE"))
            let m2: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("MRSE"))
            let m3: i32 = ffi.lml_str_eq_ascii_icase(ms, mem.literal("FLIP"))
            let b0: bool = m0 != 0
            let b1: bool = m1 != 0
            let b2: bool = m2 != 0
            let b3: bool = m3 != 0
            let mid2: i32 = if b1 { 1 } else { if b2 { 2 } else { if b3 { 3 } else { -1 } } }
            let mid: i32 = if b0 { 0 } else { mid2 }
            if mid < 0 {
                args_log.err_value(imgtool_tables.s_diff_bad_m())
                return 1
            }
            var visit_read_both: bool = false
            let cs_p: usize = mem.load_usize(crop_s)
            let has_cr: bool = cs_p != 0
            if has_cr {
                let cok: i32 = img_ops.imgtool_parse_csv_i32s(cs_p, crop_w, 4)
                if cok != 0 {
                    let x0_v: i32 = mem.load_i32(crop_w)
                    let x1_v: i32 = mem.load_i32(cw1)
                    let y0_v: i32 = mem.load_i32(cw2)
                    let y1_v: i32 = mem.load_i32(cw3)
                    let x1_neg: bool = x1_v < 0
                    let x1_f: i32 = if x1_neg { x0_v - x1_v } else { x1_v }
                    let y1_neg: bool = y1_v < 0
                    let y1_f: i32 = if y1_neg { y0_v - y1_v } else { y1_v }
                    mem.store_i32(cw1, x1_f)
                    mem.store_i32(cw3, y1_f)
                    visit_read_both = true
                }
            } else {
                visit_read_both = true
            }
            if visit_read_both {
                let ncpu_d: i32 = ffi.lml_thread_affinity_cpu_count()
                ffi.lml_parallel_init(if ncpu_d > 16 { 16 } else { ncpu_d })
                image_io.ensure_io_hooks()
                let rok: i32 = img_ops.imgtool_read_image_meta(rf, ref_img, ref_meta)
                if rok == 0 {
                    args_log.err_value(mem.literal("imgtool: failed to read "))
                    args_log.err_value(rf)
                    args_log.err_value(mem.literal("\n"))
                    return 1
                }
                let iok: i32 = img_ops.imgtool_read_image_meta(imf, cur_img, cur_meta)
                if iok == 0 {
                    ffi.lml_img_free(ref_img)
                    args_log.err_value(mem.literal("imgtool: failed to read "))
                    args_log.err_value(imf)
                    args_log.err_value(mem.literal("\n"))
                    return 1
                }
                var visit_maybe_crop: bool = false
                var visit_fail_alloc_diff: bool = false
                let chsp0: usize = mem.load_usize(chan_s)
                let has_chs0: bool = chsp0 != 0
                let rc_pre: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_CHANNELS)
                let ic_pre: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_CHANNELS)
                let r_ge3: bool = rc_pre >= 3
                let b_ge3: bool = r_ge3 && (ic_pre >= 3)
                let r_gt3: bool = rc_pre > 3
                let def_rgb: bool = b_ge3 && (r_gt3 || (ic_pre > 3))
                let use_def_rgb: bool = !has_chs0 && def_rgb
                let chsp: usize = if use_def_rgb { mem.literal("R,G,B") } else { chsp0 }
                if has_chs0 || use_def_rgb {
                    let rc0: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_CHANNELS)
                    let n_sel: i32 = parse_channel_spec(chsp, rc0, ch_idx)
                    if n_sel > 0 {
                        let s1: i32 = img_ops.imgtool_image_select_channels(ref_img, tmp_img, ch_idx, n_sel)
                        if s1 != 0 {
                            ffi.lml_img_free(ref_img)
                            let ref_val: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                            codec.write_pbrt_image(ref_img, ref_val)
                            let ic0: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_CHANNELS)
                            let n_sel2: i32 = parse_channel_spec(chsp, ic0, ch_idx)
                            if n_sel2 == n_sel {
                                let s2: i32 = img_ops.imgtool_image_select_channels(cur_img, tmp_img, ch_idx, n_sel)
                                if s2 != 0 {
                                    ffi.lml_img_free(cur_img)
                                    let cur_val: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                    codec.write_pbrt_image(cur_img, cur_val)
                                    visit_maybe_crop = true
                                } else {
                                    visit_fail_alloc_diff = true
                                }
                            }
                        } else {
                            visit_fail_alloc_diff = true
                        }
                    }
                } else {
                    visit_maybe_crop = true
                }
                if visit_maybe_crop {
                    var visit_chk_compat: bool = false
                    let cx0: i32 = mem.load_i32(crop_w)
                    let cy0: i32 = mem.load_i32(cw2)
                    if has_cr {
                        let cx1: i32 = mem.load_i32(cw1)
                        let cy1: i32 = mem.load_i32(cw3)
                        let cr1: i32 = img_ops.imgtool_image_crop(ref_img, tmp_img, cx0, cy0, cx1, cy1)
                        if cr1 != 0 {
                            ffi.lml_img_free(ref_img)
                            let rv2: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                            codec.write_pbrt_image(ref_img, rv2)
                            let cr2: i32 = img_ops.imgtool_image_crop(cur_img, tmp_img, cx0, cy0, cx1, cy1)
                            if cr2 != 0 {
                                ffi.lml_img_free(cur_img)
                                let cv2: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                codec.write_pbrt_image(cur_img, cv2)
                                mem.store_i32(cur_meta + layout.IMG_META_HAS_PIXEL_BOUNDS, 0)
                                mem.store_i32(cur_meta + layout.IMG_META_HAS_FULL_RES, 0)
                                visit_chk_compat = true
                            }
                        }
                    } else {
                        visit_chk_compat = true
                    }
                    if visit_chk_compat {
                        let w: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_WIDTH)
                        let h: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_HEIGHT)
                        let ch: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_CHANNELS)
                        let iw: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_WIDTH)
                        let ih: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_HEIGHT)
                        let ich: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_CHANNELS)
                        let ew: bool = w == iw
                        let eh: bool = h == ih
                        let ec: bool = ch == ich
                        if (ew && eh) && ec {
                            let rcs_id: i32 = mem.load_i32(ref_meta + layout.IMG_META_CS_ID)
                            let ics_id: i32 = mem.load_i32(cur_meta + layout.IMG_META_CS_ID)
                            let cs_ok: i32 = img_ops.imgtool_cs_compat(rcs_id, ics_id)
                            if cs_ok == 0 {
                                ffi.lml_img_free(ref_img)
                                ffi.lml_img_free(cur_img)
                                args_log.err_value(mem.literal("imgtool diff: image color spaces differ.\n"))
                                return 1
                            }
                            if ch > 64 {
                                ffi.lml_img_free(ref_img)
                                ffi.lml_img_free(cur_img)
                                args_log.err_value(mem.literal("imgtool: channel count exceeds 64-channel limit.\n"))
                                return 1
                            }
                            let cfmt: i32 = mem.load_i32(cur_img + layout.PBRT_IMAGE_FORMAT)
                            let rfmt: i32 = mem.load_i32(ref_img + layout.PBRT_IMAGE_FORMAT)
                            let cf_is2: bool = cfmt == 2
                            let rf_is2: bool = rfmt == 2
                            let both_f32: bool = cf_is2 && rf_is2
                            var ref_avg: f32 = 0.0
                            var img_avg: f32 = 0.0
                            if both_f32 && (ch == 3) {
                                let fc_p: usize = mem.load_usize(cur_img + layout.PBRT_IMAGE_PIXELS)
                                let fr_p: usize = mem.load_usize(ref_img + layout.PBRT_IMAGE_PIXELS)
                                let fnp: i64 = w as i64 * h as i64
                                if fnp > 0 {
                                    var fpi: i64 = 0
                                    var sc0: f64 = 0.0
                                    var sc1: f64 = 0.0
                                    var sc2: f64 = 0.0
                                    var sr0: f64 = 0.0
                                    var sr1: f64 = 0.0
                                    var sr2: f64 = 0.0
                                    var sc0_n: f64 = 0.0
                                    var sc1_n: f64 = 0.0
                                    var sc2_n: f64 = 0.0
                                    var sr0_n: f64 = 0.0
                                    var sr1_n: f64 = 0.0
                                    var sr2_n: f64 = 0.0
                                    loop {
                                        let f3: i64 = fpi * 3
                                        let f3_1: i64 = f3 + 1
                                        let f3_2: i64 = f3 + 2
                                        let pc0: usize = fc_p + f3 as usize * 4
                                        let pc1: usize = fc_p + f3_1 as usize * 4
                                        let pc2: usize = fc_p + f3_2 as usize * 4
                                        let pr0: usize = fr_p + f3 as usize * 4
                                        let pr1: usize = fr_p + f3_1 as usize * 4
                                        let pr2: usize = fr_p + f3_2 as usize * 4
                                        let vc0_0: f32 = mem.load_f32(pc0)
                                        let vc1_0: f32 = mem.load_f32(pc1)
                                        let vc2_0: f32 = mem.load_f32(pc2)
                                        let vr0_0: f32 = mem.load_f32(pr0)
                                        let vr1_0: f32 = mem.load_f32(pr1)
                                        let vr2_0: f32 = mem.load_f32(pr2)
                                        let ac0: f32 = ffi.fabs_f32(vc0_0)
                                        let ac1: f32 = ffi.fabs_f32(vc1_0)
                                        let ac2: f32 = ffi.fabs_f32(vc2_0)
                                        let ar0: f32 = ffi.fabs_f32(vr0_0)
                                        let ar1: f32 = ffi.fabs_f32(vr1_0)
                                        let ar2: f32 = ffi.fabs_f32(vr2_0)
                                        let inf_c0: bool = ac0 == mem.f32_from_bits(0x7f800000)
                                        let inf_c1: bool = ac1 == mem.f32_from_bits(0x7f800000)
                                        let inf_c2: bool = ac2 == mem.f32_from_bits(0x7f800000)
                                        let inf_r0: bool = ar0 == mem.f32_from_bits(0x7f800000)
                                        let inf_r1: bool = ar1 == mem.f32_from_bits(0x7f800000)
                                        let inf_r2: bool = ar2 == mem.f32_from_bits(0x7f800000)
                                        let vc0: f32 = if inf_c0 { 0.0 as f32 } else { vc0_0 }
                                        let vc1: f32 = if inf_c1 { 0.0 as f32 } else { vc1_0 }
                                        let vc2: f32 = if inf_c2 { 0.0 as f32 } else { vc2_0 }
                                        let vr0: f32 = if inf_r0 { 0.0 as f32 } else { vr0_0 }
                                        let vr1: f32 = if inf_r1 { 0.0 as f32 } else { vr1_0 }
                                        let vr2: f32 = if inf_r2 { 0.0 as f32 } else { vr2_0 }
                                        mem.store_f32(pc0, vc0)
                                        mem.store_f32(pc1, vc1)
                                        mem.store_f32(pc2, vc2)
                                        mem.store_f32(pr0, vr0)
                                        mem.store_f32(pr1, vr1)
                                        mem.store_f32(pr2, vr2)
                                        sc0_n = sc0 + vc0 as f64
                                        sc1_n = sc1 + vc1 as f64
                                        sc2_n = sc2 + vc2 as f64
                                        sr0_n = sr0 + vr0 as f64
                                        sr1_n = sr1 + vr1 as f64
                                        sr2_n = sr2 + vr2 as f64
                                        let fpi1: i64 = fpi + 1
                                        if !(fpi1 < fnp) {
                                            break
                                        }
                                        fpi = fpi1
                                        sc0 = sc0_n
                                        sc1 = sc1_n
                                        sc2 = sc2_n
                                        sr0 = sr0_n
                                        sr1 = sr1_n
                                        sr2 = sr2_n
                                    }
                                    let fnp_d: f64 = fnp as f64
                                    let ca0_d: f64 = sc0_n / fnp_d
                                    let ca1_d: f64 = sc1_n / fnp_d
                                    let ca2_d: f64 = sc2_n / fnp_d
                                    let img_avg_fast: f32 = ((ca0_d as f32 + ca1_d as f32) + ca2_d as f32) / 3.0 as f32
                                    let ra0_d: f64 = sr0_n / fnp_d
                                    let ra1_d: f64 = sr1_n / fnp_d
                                    let ra2_d: f64 = sr2_n / fnp_d
                                    let ref_avg_fast: f32 = ((ra0_d as f32 + ra1_d as f32) + ra2_d as f32) / 3.0 as f32
                                    ref_avg = ref_avg_fast
                                    img_avg = img_avg_fast
                                } else {
                                    ref_avg = 0.0 as f32
                                    img_avg = 0.0 as f32
                                }
                            } else {
                                var cy: i32 = 0
                                while !(cy >= h) {
                                    var cx: i32 = 0
                                    while !(cx >= w) {
                                        var cc: i32 = 0
                                        loop {
                                            let v1: f32 = ffi.lml_img_get_channel(cur_img, cx, cy, cc, 1)
                                            let av1: f32 = ffi.fabs_f32(v1)
                                            if av1 == mem.f32_from_bits(0x7f800000) {
                                                ffi.lml_img_set_channel(cur_img, cx, cy, cc, 0.0 as f32)
                                            }
                                            let v2: f32 = ffi.lml_img_get_channel(ref_img, cx, cy, cc, 1)
                                            let av2: f32 = ffi.fabs_f32(v2)
                                            if av2 == mem.f32_from_bits(0x7f800000) {
                                                ffi.lml_img_set_channel(ref_img, cx, cy, cc, 0.0 as f32)
                                            }
                                            let cc_n: i32 = cc + 1
                                            if !(cc_n < ch) {
                                                break
                                            }
                                            cc = cc_n
                                        }
                                        let cx_n: i32 = cx + 1
                                        cx = cx_n
                                    }
                                    let cy_n: i32 = cy + 1
                                    cy = cy_n
                                }
                                let ref_avg_slow: f32 = img_ops.imgtool_image_average(ref_img, 0)
                                let img_avg_slow: f32 = img_ops.imgtool_image_average(cur_img, 0)
                                ref_avg = ref_avg_slow
                                img_avg = img_avg_slow
                            }
                            var visit_report: bool = false
                            let out_p: usize = mem.load_usize(out_file)
                            let want_out: bool = out_p != 0
                            var err_val: f32 = 0.0
                            var max_v: f32 = 0.0
                            var has_eimg: bool = false
                            if mid == 3 {
                                if ch != 3 {
                                    ffi.lml_img_free(ref_img)
                                    ffi.lml_img_free(cur_img)
                                    args_log.err_value(mem.literal("imgtool diff: FLIP only supports 3-channel RGB images.\n"))
                                    return 1
                                }
                                var visit_flip_chk_r: bool = false
                                if cf_is2 {
                                    visit_flip_chk_r = true
                                } else {
                                    let fc1: i32 = img_ops.imgtool_image_convert_format(cur_img, tmp_img, 2)
                                    if fc1 != 0 {
                                        ffi.lml_img_free(cur_img)
                                        let cf_v: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                        codec.write_pbrt_image(cur_img, cf_v)
                                        visit_flip_chk_r = true
                                    } else {
                                        visit_fail_alloc_diff = true
                                    }
                                }
                                if visit_flip_chk_r {
                                    var visit_flip_c2_ok: bool = false
                                    if rf_is2 {
                                        visit_flip_c2_ok = true
                                    } else {
                                        let fc2: i32 = img_ops.imgtool_image_convert_format(ref_img, tmp_img, 2)
                                        if fc2 != 0 {
                                            ffi.lml_img_free(ref_img)
                                            let rf_v: rec.PbrtImage = codec.read_pbrt_image(tmp_img)
                                            codec.write_pbrt_image(ref_img, rf_v)
                                            visit_flip_c2_ok = true
                                        } else {
                                            visit_fail_alloc_diff = true
                                        }
                                    }
                                    if visit_flip_c2_ok {
                                        let cpix: usize = mem.load_usize(cur_img + layout.PBRT_IMAGE_PIXELS)
                                        let rpix: usize = mem.load_usize(ref_img + layout.PBRT_IMAGE_PIXELS)
                                        let nvals: i64 = (w as i64 * h as i64) * 3
                                        var ci: i64 = 0
                                        loop {
                                            let pa: usize = cpix + ci as usize * 4
                                            let pb: usize = rpix + ci as usize * 4
                                            let fa: f32 = mem.load_f32(pa)
                                            let fb: f32 = mem.load_f32(pb)
                                            let fca0: f32 = if fa < 0.0 as f32 { 0.0 as f32 } else { fa }
                                            let fca: f32 = if fca0 > 1.0 as f32 { 1.0 as f32 } else { fca0 }
                                            let fcb0: f32 = if fb < 0.0 as f32 { 0.0 as f32 } else { fb }
                                            let fcb: f32 = if fcb0 > 1.0 as f32 { 1.0 as f32 } else { fcb0 }
                                            mem.store_f32(pa, fca)
                                            mem.store_f32(pb, fcb)
                                            let ci1: i64 = ci + 1
                                            if !(ci1 < nvals) {
                                                break
                                            }
                                            ci = ci1
                                        }
                                        var visit_run_flip_do: bool = false
                                        var epix: usize = 0
                                        if want_out {
                                            let eok_f: i32 = ffi.lml_img_init(err_img, w, h, 1, 2, 0)
                                            if eok_f != 0 {
                                                let epix_v: usize = mem.load_usize(err_img + layout.PBRT_IMAGE_PIXELS)
                                                epix = epix_v
                                                visit_run_flip_do = true
                                            } else {
                                                visit_fail_alloc_diff = true
                                            }
                                        } else {
                                            epix = 0
                                            visit_run_flip_do = true
                                        }
                                        if visit_run_flip_do {
                                            let fl_ok: i32 = ffi.lml_flip_compute(rpix, cpix, w, h, 0.0 as f32, epix, flip_mean)
                                            if fl_ok != 0 {
                                                let favg: f32 = mem.load_f32(flip_mean)
                                                err_val = favg
                                                max_v = favg
                                                has_eimg = want_out
                                                visit_report = true
                                            } else {
                                                if want_out {
                                                    ffi.lml_img_free(err_img)
                                                    visit_fail_alloc_diff = true
                                                } else {
                                                    visit_fail_alloc_diff = true
                                                }
                                            }
                                        }
                                    }
                                }
                            } else {
                                let eimg_arg: usize = if want_out { err_img } else { 0 }
                                let err_std: f32 = img_ops.imgtool_image_diff_metric(cur_img, ref_img, mid, eimg_arg, max_err)
                                let me_std: f32 = mem.load_f32(max_err)
                                if want_out {
                                    let ep_chk: usize = mem.load_usize(err_img + layout.PBRT_IMAGE_PIXELS)
                                    if ep_chk == 0 {
                                        visit_fail_alloc_diff = true
                                    } else {
                                        err_val = err_std
                                        max_v = me_std
                                        has_eimg = true
                                        visit_report = true
                                    }
                                } else {
                                    err_val = err_std
                                    max_v = me_std
                                    has_eimg = false
                                    visit_report = true
                                }
                            }
                            if visit_report {
                                if max_v == 0.0 as f32 {
                                    if has_eimg {
                                        ffi.lml_img_free(err_img)
                                    }
                                    ffi.lml_img_free(ref_img)
                                    ffi.lml_img_free(cur_img)
                                    return 0
                                }
                                let ra_z: bool = ref_avg == 0.0 as f32
                                let both_z: bool = ra_z && (img_avg == 0.0 as f32)
                                let delta: f32 = if both_z { 0.0 as f32 } else { (100.0 as f32 * (img_avg - ref_avg)) / ref_avg }
                                ffi.fabs_f32(delta)
                                let tol: f32 = mem.load_f32(difftol)
                                let has_tol: bool = tol > 0.0 as f32
                                let pass_tol: bool = has_tol && (err_val <= tol)
                                ffi.lml_buf_init(buf)
                                ffi.lml_buf_push_cstr(buf, mem.literal("Images differ:\n\t"))
                                ffi.lml_buf_push_cstr(buf, imf)
                                ffi.lml_buf_push_cstr(buf, mem.literal(" "))
                                ffi.lml_buf_push_cstr(buf, rf)
                                ffi.lml_buf_push_cstr(buf, mem.literal("\n\tavg = "))
                                img_ops.imgtool_fmt_f64_general(buf, img_avg as f64, 8)
                                ffi.lml_buf_push_cstr(buf, mem.literal(" / "))
                                img_ops.imgtool_fmt_f64_general(buf, ref_avg as f64, 8)
                                ffi.lml_buf_push_cstr(buf, mem.literal(" ("))
                                img_ops.imgtool_fmt_f64_general(buf, delta as f64, 8)
                                ffi.lml_buf_push_cstr(buf, mem.literal("% delta), "))
                                let mstr0: usize = if b3 { mem.literal("FLIP") } else { mem.literal("MSE") }
                                let mstr1: usize = if b2 { mem.literal("MRSE") } else { mstr0 }
                                let mstr: usize = if b0 { mem.literal("MAE") } else { mstr1 }
                                ffi.lml_buf_push_cstr(buf, mstr)
                                ffi.lml_buf_push_cstr(buf, mem.literal(" = "))
                                img_ops.imgtool_fmt_f64_general(buf, err_val as f64, 8)
                                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
                                flush_stdout_buf(buf)
                                ffi.lml_buf_free(buf)
                                var wr_failed: bool = false
                                if want_out {
                                    let wok: i32 = img_ops.imgtool_write_image_exr_meta(out_p, err_img, cur_meta)
                                    if wok == 0 {
                                        args_log.err_value(mem.literal("imgtool: failed to write "))
                                        args_log.err_value(out_p)
                                        args_log.err_value(mem.literal("\n"))
                                        wr_failed = true
                                    } else {
                                        wr_failed = false
                                    }
                                } else {
                                    wr_failed = false
                                }
                                if has_eimg {
                                    ffi.lml_img_free(err_img)
                                }
                                ffi.lml_img_free(ref_img)
                                ffi.lml_img_free(cur_img)
                                return if pass_tol && !wr_failed { 0 } else { 1 }
                            }
                        }
                    }
                }
                if visit_fail_alloc_diff {
                    ffi.lml_img_free(ref_img)
                    ffi.lml_img_free(cur_img)
                    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                    return 1
                }
                ffi.lml_img_free(ref_img)
                ffi.lml_img_free(cur_img)
                args_log.err_value(mem.literal("imgtool diff: image dimensions/channels differ"))
                args_log.err_value(mem.literal("\n"))
                return 1
            }
        }
    }
    args_log.err_value(imgtool_tables.s_diff_need_in())
    return 1
}

pub fn imgtool_cmd_convert(argc: i32, argv: usize, force_aces: i32) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let cs_name: usize = mem.stack(8, 8)
    let chan_s: usize = mem.stack(8, 8)
    let crop_s: usize = mem.stack(8, 8)
    let aces: usize = mem.stack(4, 4)
    let bw: usize = mem.stack(4, 4)
    let flipy: usize = mem.stack(4, 4)
    let fp16: usize = mem.stack(4, 4)
    let preserve: usize = mem.stack(4, 4)
    let tonemap: usize = mem.stack(4, 4)
    let repeat: usize = mem.stack(4, 4)
    let scale: usize = mem.stack(4, 4)
    let gamma: usize = mem.stack(4, 4)
    let maxy: usize = mem.stack(4, 4)
    let despike: usize = mem.stack(4, 4)
    let clamp_v: usize = mem.stack(4, 4)
    let crop_w: usize = mem.stack(16, 4)
    let ch_idx: usize = mem.stack(256, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tmp: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let cmat: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let tmp_cs: usize = mem.stack(layout.RGB_COLOR_SPACE_SIZE, 8)
    let nb_avg: usize = mem.stack(36, 4)
    let nb_vals: usize = mem.stack(2304, 4)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_usize(cs_name, 0)
    mem.store_usize(chan_s, 0)
    mem.store_usize(crop_s, 0)
    mem.store_i32(aces, force_aces)
    mem.store_i32(bw, 0)
    mem.store_i32(flipy, 0)
    mem.store_i32(fp16, 0)
    mem.store_i32(preserve, 0)
    mem.store_i32(tonemap, 0)
    mem.store_i32(repeat, 1)
    mem.store_f32(scale, 1.0 as f32)
    mem.store_f32(gamma, 1.0 as f32)
    mem.store_f32(maxy, 1.0 as f32)
    mem.store_f32(despike, mem.f32_from_bits(0x7f800000))
    mem.store_f32(clamp_v, mem.f32_from_bits(0x7f800000))
    let cw1: usize = crop_w + 4
    let cw2: usize = crop_w + 8
    let cw3: usize = crop_w + 12
    mem.store_i32(crop_w, -1)
    mem.store_i32(cw1, 0)
    mem.store_i32(cw2, -1)
    mem.store_i32(cw3, 0)
    mem.store_i32(idx, 2)
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("acesfilmic"), aces)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        if !(r1 > 0) {
            let r2: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("aces-filmic"), aces)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("bw"), bw)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("channels"), chan_s)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if !(r4 > 0) {
                        let r5: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("clamp"), clamp_v)
                        if r5 < 0 {
                            exit_aloop = 1
                            break
                        }
                        if !(r5 > 0) {
                            let r6: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("colorspace"), cs_name)
                            if r6 < 0 {
                                exit_aloop = 1
                                break
                            }
                            if !(r6 > 0) {
                                let r7: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("crop"), crop_s)
                                if r7 < 0 {
                                    exit_aloop = 1
                                    break
                                }
                                if !(r7 > 0) {
                                    let r8: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("despike"), despike)
                                    if r8 < 0 {
                                        exit_aloop = 1
                                        break
                                    }
                                    if !(r8 > 0) {
                                        let r9: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("fp16"), fp16)
                                        if r9 < 0 {
                                            exit_aloop = 1
                                            break
                                        }
                                        if !(r9 > 0) {
                                            let r10: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("flipy"), flipy)
                                            if r10 < 0 {
                                                exit_aloop = 1
                                                break
                                            }
                                            if !(r10 > 0) {
                                                let r11: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("gamma"), gamma)
                                                if r11 < 0 {
                                                    exit_aloop = 1
                                                    break
                                                }
                                                if !(r11 > 0) {
                                                    let r12: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("maxluminance"), maxy)
                                                    if r12 < 0 {
                                                        exit_aloop = 1
                                                        break
                                                    }
                                                    if !(r12 > 0) {
                                                        let r13: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
                                                        if r13 < 0 {
                                                            exit_aloop = 1
                                                            break
                                                        }
                                                        if !(r13 > 0) {
                                                            let r14: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("preservecolors"), preserve)
                                                            if r14 < 0 {
                                                                exit_aloop = 1
                                                                break
                                                            }
                                                            if !(r14 > 0) {
                                                                let r15: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("repeatpix"), repeat)
                                                                if r15 < 0 {
                                                                    exit_aloop = 1
                                                                    break
                                                                }
                                                                if !(r15 > 0) {
                                                                    let r16: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("scale"), scale)
                                                                    if r16 < 0 {
                                                                        exit_aloop = 1
                                                                        break
                                                                    }
                                                                    if !(r16 > 0) {
                                                                        let r17: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("tonemap"), tonemap)
                                                                        if r17 < 0 {
                                                                            exit_aloop = 1
                                                                            break
                                                                        }
                                                                        if !(r17 > 0) {
                                                                            let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                                                                            let c0: u8 = mem.load_u8(arg)
                                                                            let isf: bool = c0 == 45
                                                                            if isf || (c0 == 0) {
                                                                                exit_aloop = 1
                                                                                break
                                                                            }
                                                                            let cur: usize = mem.load_usize(in_file)
                                                                            if cur != 0 {
                                                                                exit_aloop = 1
                                                                                break
                                                                            }
                                                                            mem.store_usize(in_file, arg)
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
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
        let my_chk: f32 = mem.load_f32(maxy)
        let rep_chk: i32 = mem.load_i32(repeat)
        let sc_chk: f32 = mem.load_f32(scale)
        let clamp_chk: f32 = mem.load_f32(clamp_v)
        let ni: bool = inf == 0
        let no: bool = outf == 0
        let bad_my: bool = !(my_chk > 0.0 as f32)
        let bad_rep: bool = rep_chk <= 0
        let bad_sc: bool = !(sc_chk < 0.0 as f32 || sc_chk > 0.0 as f32)
        let bad_cl: bool = !(clamp_chk >= 0.0 as f32)
        let b0: bool = ni || no
        if !(((b0 || (bad_my || bad_rep)) || bad_sc) || bad_cl) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, meta)
            if rok == 0 {
                args_log.err_value(mem.literal("imgtool: failed to read "))
                args_log.err_value(inf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
            var visit_step_crop: bool = false
            var visit_fail_alloc_cvt: bool = false
            let pcs: usize = meta + layout.IMG_META_CS_ID
            let out_cs0: i32 = mem.load_i32(pcs)
            let chsp: usize = mem.load_usize(chan_s)
            if chsp != 0 {
                let ch0: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                let nsel: i32 = parse_channel_spec(chsp, ch0, ch_idx)
                if nsel > 0 {
                    let sc: i32 = img_ops.imgtool_image_select_channels(img, tmp, ch_idx, nsel)
                    if sc != 0 {
                        ffi.lml_img_free(img)
                        let v_ch: rec.PbrtImage = codec.read_pbrt_image(tmp)
                        codec.write_pbrt_image(img, v_ch)
                        visit_step_crop = true
                    } else {
                        visit_fail_alloc_cvt = true
                    }
                }
            } else {
                visit_step_crop = true
            }
            if visit_step_crop {
                var visit_step_promote: bool = false
                let crsp: usize = mem.load_usize(crop_s)
                if crsp != 0 {
                    let pcok: i32 = img_ops.imgtool_parse_csv_i32s(crsp, crop_w, 4)
                    if pcok != 0 {
                        let x0v: i32 = mem.load_i32(crop_w)
                        let x1v0: i32 = mem.load_i32(cw1)
                        let y0v: i32 = mem.load_i32(cw2)
                        let y1v0: i32 = mem.load_i32(cw3)
                        let x1n: bool = x1v0 < 0
                        let x1v: i32 = if x1n { x0v - x1v0 } else { x1v0 }
                        let y1n: bool = y1v0 < 0
                        let y1v: i32 = if y1n { y0v - y1v0 } else { y1v0 }
                        let orig_w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                        let orig_h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                        let m_hfr_p: usize = meta + layout.IMG_META_HAS_FULL_RES
                        let m_fw_p: usize = meta + layout.IMG_META_FULL_W
                        let m_fh_p: usize = meta + layout.IMG_META_FULL_H
                        let m_hpb_p: usize = meta + layout.IMG_META_HAS_PIXEL_BOUNDS
                        let m_px0_p: usize = meta + layout.IMG_META_XMIN
                        let m_py0_p: usize = meta + layout.IMG_META_YMIN
                        let m_px1_p: usize = meta + layout.IMG_META_XMAX_EXCL
                        let m_py1_p: usize = meta + layout.IMG_META_YMAX_EXCL
                        let m_hfr: i32 = mem.load_i32(m_hfr_p)
                        let m_fw: i32 = mem.load_i32(m_fw_p)
                        let m_fh: i32 = mem.load_i32(m_fh_p)
                        let m_hpb: i32 = mem.load_i32(m_hpb_p)
                        let m_px0: i32 = mem.load_i32(m_px0_p)
                        let m_py0: i32 = mem.load_i32(m_py0_p)
                        let has_mfr: bool = m_hfr != 0
                        let has_mpb: bool = m_hpb != 0
                        let full_w: i32 = if has_mfr { m_fw } else { orig_w }
                        let full_h: i32 = if has_mfr { m_fh } else { orig_h }
                        let off_x: i32 = if has_mpb { m_px0 } else { 0 }
                        let off_y: i32 = if has_mpb { m_py0 } else { 0 }
                        let lx0: i32 = x0v - off_x
                        let ly0: i32 = y0v - off_y
                        let lx1: i32 = x1v - off_x
                        let crk: i32 = img_ops.imgtool_image_crop(img, tmp, lx0, ly0, lx1, y1v - off_y)
                        if crk != 0 {
                            mem.store_i32(m_hfr_p, 1)
                            mem.store_i32(m_fw_p, full_w)
                            mem.store_i32(m_fh_p, full_h)
                            mem.store_i32(m_hpb_p, 1)
                            mem.store_i32(m_px0_p, x0v)
                            mem.store_i32(m_py0_p, y0v)
                            mem.store_i32(m_px1_p, x1v)
                            mem.store_i32(m_py1_p, y1v)
                            ffi.lml_img_free(img)
                            let v_cr: rec.PbrtImage = codec.read_pbrt_image(tmp)
                            codec.write_pbrt_image(img, v_cr)
                            visit_step_promote = true
                        }
                    }
                } else {
                    visit_step_promote = true
                }
                if visit_step_promote {
                    var visit_step_clamp: bool = false
                    let csnp: usize = mem.load_usize(cs_name)
                    let has_cs: bool = csnp != 0
                    let sc_v: f32 = mem.load_f32(scale)
                    let gm_v: f32 = mem.load_f32(gamma)
                    let tm_v: i32 = mem.load_i32(tonemap)
                    let pr_v: i32 = mem.load_i32(preserve)
                    let ac_v: i32 = mem.load_i32(aces)
                    let sc_ne: bool = sc_v < 1.0 as f32 || sc_v > 1.0 as f32
                    let gm_ne: bool = gm_v < 1.0 as f32 || gm_v > 1.0 as f32
                    let n01: i32 = has_cs as i32 + sc_ne as i32
                    let n23: i32 = gm_ne as i32 + tm_v
                    let n45: i32 = pr_v + ac_v
                    let nops: i32 = (n01 + n23) + n45
                    let fmt0: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
                    let gt1: bool = nops > 1
                    if gt1 && (fmt0 != 2) {
                        let pk: i32 = img_ops.imgtool_image_convert_format(img, tmp, 2)
                        if pk != 0 {
                            ffi.lml_img_free(img)
                            let v_pr: rec.PbrtImage = codec.read_pbrt_image(tmp)
                            codec.write_pbrt_image(img, v_pr)
                            visit_step_clamp = true
                        } else {
                            visit_fail_alloc_cvt = true
                        }
                    } else {
                        visit_step_clamp = true
                    }
                    if visit_step_clamp {
                        let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                        let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                        let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                        let cl_lim: f32 = mem.load_f32(clamp_v)
                        if cl_lim < mem.f32_from_bits(0x7f800000) {
                            var cly: i32 = 0
                            while !(cly >= h) {
                                var clx: i32 = 0
                                while !(clx >= w) {
                                    var cmc: i32 = 0
                                    var cmv: f32 = 0.0 as f32
                                    var cmv1: f32 = 0.0
                                    loop {
                                        let cv: f32 = ffi.lml_img_get_channel(img, clx, cly, cmc, 1)
                                        cmv1 = if cv > cmv { cv } else { cmv }
                                        let cmc1: i32 = cmc + 1
                                        if !(cmc1 < ch) {
                                            break
                                        }
                                        cmc = cmc1
                                        cmv = cmv1
                                    }
                                    let over0: bool = cmv1 > cl_lim
                                    if over0 && (cmv1 > 0.0 as f32) {
                                        let cs_fac: f32 = cl_lim / cmv1
                                        var csc: i32 = 0
                                        loop {
                                            let csv0: f32 = ffi.lml_img_get_channel(img, clx, cly, csc, 1)
                                            ffi.lml_img_set_channel(img, clx, cly, csc, csv0 * cs_fac)
                                            let csc1: i32 = csc + 1
                                            if !(csc1 < ch) {
                                                break
                                            }
                                            csc = csc1
                                        }
                                    }
                                    let clx1: i32 = clx + 1
                                    clx = clx1
                                }
                                let cly1: i32 = cly + 1
                                cly = cly1
                            }
                        }
                        var visit_step_bw: bool = false
                        var out_cs: i32 = 0
                        if has_cs {
                            let dst_id: i32 = cs_name_to_id(csnp)
                            let bad_cs0: bool = dst_id == 0
                            if bad_cs0 || (ch < 3) {
                                args_log.err_value(imgtool_tables.s_cvt_bad_cs())
                            } else {
                                let src_cs: usize = img_ops.imgtool_meta_to_colorspace(meta, tmp_cs)
                                let dst_cs: usize = cs_id_to_ptr(dst_id)
                                img_ops.imgtool_convert_cs_mat(src_cs, dst_cs, cmat)
                                var csy: i32 = 0
                                loop {
                                    if csy >= h {
                                        out_cs = dst_id
                                        break
                                    }
                                    var csx: i32 = 0
                                    loop {
                                        let r_i: f32 = ffi.lml_img_get_channel(img, csx, csy, 0, 1)
                                        let g_i: f32 = ffi.lml_img_get_channel(img, csx, csy, 1, 1)
                                        let b_i: f32 = ffi.lml_img_get_channel(img, csx, csy, 2, 1)
                                        let vin: rec.Vec3f = linalg_shims.vec3_make(r_i, g_i, b_i)
                                        let vout: rec.Vec3f = linalg_shims.mat3_mul_vec3(cmat, vin)
                                        ffi.lml_img_set_channel(img, csx, csy, 0, vout.x)
                                        ffi.lml_img_set_channel(img, csx, csy, 1, vout.y)
                                        ffi.lml_img_set_channel(img, csx, csy, 2, vout.z)
                                        let csx1: i32 = csx + 1
                                        if !(csx1 < w) {
                                            break
                                        }
                                        csx = csx1
                                    }
                                    let csy1: i32 = csy + 1
                                    csy = csy1
                                }
                                visit_step_bw = true
                            }
                        } else {
                            out_cs = out_cs0
                            visit_step_bw = true
                        }
                        if visit_step_bw {
                            let bw_v: i32 = mem.load_i32(bw)
                            if bw_v != 0 {
                                var bwy: i32 = 0
                                while !(bwy >= h) {
                                    var bwx: i32 = 0
                                    while !(bwx >= w) {
                                        var bwc: i32 = 0
                                        var bws: f32 = 0.0 as f32
                                        var bws1: f32 = 0.0
                                        loop {
                                            let bwv: f32 = ffi.lml_img_get_channel(img, bwx, bwy, bwc, 1)
                                            bws1 = bws + bwv
                                            let bwc1: i32 = bwc + 1
                                            if !(bwc1 < ch) {
                                                break
                                            }
                                            bwc = bwc1
                                            bws = bws1
                                        }
                                        let bw_avg: f32 = bws1 / ch as f32
                                        var bwwc: i32 = 0
                                        loop {
                                            ffi.lml_img_set_channel(img, bwx, bwy, bwwc, bw_avg)
                                            let bwwc1: i32 = bwwc + 1
                                            if !(bwwc1 < ch) {
                                                break
                                            }
                                            bwwc = bwwc1
                                        }
                                        let bwx1: i32 = bwx + 1
                                        bwx = bwx1
                                    }
                                    let bwy1: i32 = bwy + 1
                                    bwy = bwy1
                                }
                            }
                            var visit_step_scale: bool = false
                            let dl: f32 = mem.load_f32(despike)
                            if dl < mem.f32_from_bits(0x7f800000) {
                                if ch > 64 {
                                    args_log.err_value(mem.literal("imgtool: channel count exceeds 64-channel limit.\n"))
                                } else {
                                    let dcl: i32 = img_ops.imgtool_image_clone(img, tmp)
                                    if dcl != 0 {
                                        let chf_ds: f32 = ch as f32
                                        var dsy: i32 = 0
                                        var dscnt: i32 = 0
                                        while !(dsy >= h) {
                                            var dsx: i32 = 0
                                            var dsc_x: i32 = dscnt
                                            var dscnt_x: i32 = 0
                                            loop {
                                                if dsx >= w {
                                                    dscnt_x = dsc_x
                                                    break
                                                }
                                                var dac: i32 = 0
                                                var das: f32 = 0.0 as f32
                                                var das1: f32 = 0.0
                                                loop {
                                                    let dav: f32 = ffi.lml_img_get_channel(img, dsx, dsy, dac, 1)
                                                    das1 = das + dav
                                                    let dac1: i32 = dac + 1
                                                    if !(dac1 < ch) {
                                                        break
                                                    }
                                                    dac = dac1
                                                    das = das1
                                                }
                                                var dsc_n: i32 = 0
                                                if !((das1 / chf_ds) < dl) {
                                                    let dsc_inc: i32 = dsc_x + 1
                                                    var dy: i32 = -1
                                                    var nv: i32 = 0
                                                    var si: i32 = 0
                                                    loop {
                                                        if dy > 1 {
                                                            si = 0
                                                            break
                                                        }
                                                        let ny: i32 = dsy + dy
                                                        let ny0: bool = ny < 0
                                                        var nv_dx: i32 = 0
                                                        if ny0 || (ny >= h) {
                                                            nv_dx = nv
                                                        } else {
                                                            var dx: i32 = -1
                                                            var nvc: i32 = nv
                                                            loop {
                                                                if dx > 1 {
                                                                    nv_dx = nvc
                                                                    break
                                                                }
                                                                let nx: i32 = dsx + dx
                                                                let nx0: bool = nx < 0
                                                                var nvc_n: i32 = 0
                                                                if nx0 || (nx >= w) {
                                                                    nvc_n = nvc
                                                                } else {
                                                                    var nc: i32 = 0
                                                                    var ns: f32 = 0.0 as f32
                                                                    var ns1: f32 = 0.0
                                                                    loop {
                                                                        let nv_val: f32 = ffi.lml_img_get_channel(img, nx, ny, nc, 1)
                                                                        let nb_row: i64 = nvc as i64 * 64
                                                                        mem.store_f32(nb_vals + (nb_row + nc as i64) as usize * 4, nv_val)
                                                                        ns1 = ns + nv_val
                                                                        let nc1: i32 = nc + 1
                                                                        if !(nc1 < ch) {
                                                                            break
                                                                        }
                                                                        nc = nc1
                                                                        ns = ns1
                                                                    }
                                                                    let navg: f32 = ns1 / chf_ds
                                                                    mem.store_f32(nb_avg + nvc as i64 as usize * 4, navg)
                                                                    let nvc_inc: i32 = nvc + 1
                                                                    nvc_n = nvc_inc
                                                                }
                                                                let dx1: i32 = dx + 1
                                                                dx = dx1
                                                                nvc = nvc_n
                                                            }
                                                        }
                                                        let dy1: i32 = dy + 1
                                                        dy = dy1
                                                        nv = nv_dx
                                                    }
                                                    while !(si >= nv) {
                                                        var sj: i32 = si
                                                        loop {
                                                            let sj1: i32 = sj + 1
                                                            if sj1 >= nv {
                                                                break
                                                            }
                                                            let si64: i64 = si as i64
                                                            let sj64: i64 = sj1 as i64
                                                            let pa_i: usize = nb_avg + si64 as usize * 4
                                                            let pa_j: usize = nb_avg + sj64 as usize * 4
                                                            let va_i: f32 = mem.load_f32(pa_i)
                                                            let va_j: f32 = mem.load_f32(pa_j)
                                                            if va_j < va_i {
                                                                mem.store_f32(pa_i, va_j)
                                                                mem.store_f32(pa_j, va_i)
                                                                var swc: i32 = 0
                                                                loop {
                                                                    let swc64: i64 = swc as i64
                                                                    let ri0: i64 = si64 * 64
                                                                    let rj0: i64 = sj64 * 64
                                                                    let oi: i64 = ri0 + swc64
                                                                    let oj: i64 = rj0 + swc64
                                                                    let pvi: usize = nb_vals + oi as usize * 4
                                                                    let pvj: usize = nb_vals + oj as usize * 4
                                                                    let vi: f32 = mem.load_f32(pvi)
                                                                    let vj: f32 = mem.load_f32(pvj)
                                                                    mem.store_f32(pvi, vj)
                                                                    mem.store_f32(pvj, vi)
                                                                    let swc1: i32 = swc + 1
                                                                    if !(swc1 < ch) {
                                                                        break
                                                                    }
                                                                    swc = swc1
                                                                }
                                                            }
                                                            sj = sj1
                                                        }
                                                        let si1: i32 = si + 1
                                                        si = si1
                                                    }
                                                    let mbase: i64 = (nv / 2) as i64 * 64
                                                    var wc: i32 = 0
                                                    loop {
                                                        let mv: f32 = mem.load_f32(nb_vals + (mbase + wc as i64) as usize * 4)
                                                        ffi.lml_img_set_channel(tmp, dsx, dsy, wc, mv)
                                                        let wc1: i32 = wc + 1
                                                        if wc1 < ch {
                                                            wc = wc1
                                                            continue
                                                        }
                                                        dsc_n = dsc_inc
                                                        break
                                                    }
                                                } else {
                                                    dsc_n = dsc_x
                                                }
                                                let dsx1: i32 = dsx + 1
                                                dsx = dsx1
                                                dsc_x = dsc_n
                                            }
                                            let dsy1: i32 = dsy + 1
                                            dsy = dsy1
                                            dscnt = dscnt_x
                                        }
                                        ffi.lml_img_free(img)
                                        let v_ds: rec.PbrtImage = codec.read_pbrt_image(tmp)
                                        codec.write_pbrt_image(img, v_ds)
                                        ffi.lml_buf_init(buf)
                                        ffi.lml_buf_push_cstr(buf, inf)
                                        ffi.lml_buf_push_cstr(buf, mem.literal(": despiked "))
                                        ffi.lml_fmt_i64(buf, dscnt as i64)
                                        ffi.lml_buf_push_cstr(buf, mem.literal(" pixels\n"))
                                        ffi.lml_buf_push_u8(buf, 0)
                                        let dsd: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
                                        args_log.err_value(dsd)
                                        ffi.lml_buf_free(buf)
                                        visit_step_scale = true
                                    } else {
                                        visit_fail_alloc_cvt = true
                                    }
                                }
                            } else {
                                visit_step_scale = true
                            }
                            if visit_step_scale {
                                if sc_ne {
                                    var scy: i32 = 0
                                    while !(scy >= h) {
                                        var scx: i32 = 0
                                        while !(scx >= w) {
                                            var scc: i32 = 0
                                            loop {
                                                let sv0: f32 = ffi.lml_img_get_channel(img, scx, scy, scc, 1)
                                                ffi.lml_img_set_channel(img, scx, scy, scc, sv0 * sc_v)
                                                let scc1: i32 = scc + 1
                                                if !(scc1 < ch) {
                                                    break
                                                }
                                                scc = scc1
                                            }
                                            let scx1: i32 = scx + 1
                                            scx = scx1
                                        }
                                        let scy1: i32 = scy + 1
                                        scy = scy1
                                    }
                                }
                                if gm_ne {
                                    var gmy: i32 = 0
                                    while !(gmy >= h) {
                                        var gmx: i32 = 0
                                        while !(gmx >= w) {
                                            var gmc: i32 = 0
                                            loop {
                                                let gv0: f32 = ffi.lml_img_get_channel(img, gmx, gmy, gmc, 1)
                                                let gv_cl: f32 = if gv0 > 0.0 as f32 { gv0 } else { 0.0 as f32 }
                                                let gv1: f32 = ffi.lml_powf(gv_cl, gm_v)
                                                ffi.lml_img_set_channel(img, gmx, gmy, gmc, gv1)
                                                let gmc1: i32 = gmc + 1
                                                if !(gmc1 < ch) {
                                                    break
                                                }
                                                gmc = gmc1
                                            }
                                            let gmx1: i32 = gmx + 1
                                            gmx = gmx1
                                        }
                                        let gmy1: i32 = gmy + 1
                                        gmy = gmy1
                                    }
                                }
                                if tm_v != 0 {
                                    let my: f32 = mem.load_f32(maxy)
                                    let my2: f32 = my * my
                                    let chf_tm: f32 = ch as f32
                                    var tmy: i32 = 0
                                    while !(tmy >= h) {
                                        var tmx: i32 = 0
                                        while !(tmx >= w) {
                                            var tmc: i32 = 0
                                            var tms: f32 = 0.0 as f32
                                            var tms1: f32 = 0.0
                                            loop {
                                                let tmv: f32 = ffi.lml_img_get_channel(img, tmx, tmy, tmc, 1)
                                                tms1 = tms + tmv
                                                let tmc1: i32 = tmc + 1
                                                if !(tmc1 < ch) {
                                                    break
                                                }
                                                tmc = tmc1
                                                tms = tms1
                                            }
                                            let lum: f32 = tms1 / chf_tm
                                            let t_num: f32 = 1.0 as f32 + (lum / my2)
                                            let t_s: f32 = t_num / (1.0 as f32 + lum)
                                            var tac: i32 = 0
                                            loop {
                                                let tav0: f32 = ffi.lml_img_get_channel(img, tmx, tmy, tac, 1)
                                                ffi.lml_img_set_channel(img, tmx, tmy, tac, tav0 * t_s)
                                                let tac1: i32 = tac + 1
                                                if !(tac1 < ch) {
                                                    break
                                                }
                                                tac = tac1
                                            }
                                            let tmx1: i32 = tmx + 1
                                            tmx = tmx1
                                        }
                                        let tmy1: i32 = tmy + 1
                                        tmy = tmy1
                                    }
                                }
                                if pr_v != 0 {
                                    var pry: i32 = 0
                                    while !(pry >= h) {
                                        var prx: i32 = 0
                                        while !(prx >= w) {
                                            var pmc: i32 = 0
                                            var pmv: f32 = mem.f32_from_bits(0xff800000)
                                            var pmv1: f32 = 0.0
                                            loop {
                                                let pv: f32 = ffi.lml_img_get_channel(img, prx, pry, pmc, 1)
                                                pmv1 = if pv > pmv { pv } else { pmv }
                                                let pmc1: i32 = pmc + 1
                                                if !(pmc1 < ch) {
                                                    break
                                                }
                                                pmc = pmc1
                                                pmv = pmv1
                                            }
                                            if pmv1 > 1.0 as f32 {
                                                var pdc: i32 = 0
                                                loop {
                                                    let pdv0: f32 = ffi.lml_img_get_channel(img, prx, pry, pdc, 1)
                                                    ffi.lml_img_set_channel(img, prx, pry, pdc, pdv0 / pmv1)
                                                    let pdc1: i32 = pdc + 1
                                                    if !(pdc1 < ch) {
                                                        break
                                                    }
                                                    pdc = pdc1
                                                }
                                            }
                                            let prx1: i32 = prx + 1
                                            prx = prx1
                                        }
                                        let pry1: i32 = pry + 1
                                        pry = pry1
                                    }
                                }
                                if ac_v != 0 {
                                    var acy: i32 = 0
                                    while !(acy >= h) {
                                        var acx: i32 = 0
                                        while !(acx >= w) {
                                            var acc: i32 = 0
                                            loop {
                                                let av0: f32 = ffi.lml_img_get_channel(img, acx, acy, acc, 1)
                                                let av1: f32 = ffi.lml_aces_filmic_fit(av0)
                                                ffi.lml_img_set_channel(img, acx, acy, acc, av1)
                                                let acc1: i32 = acc + 1
                                                if !(acc1 < ch) {
                                                    break
                                                }
                                                acc = acc1
                                            }
                                            let acx1: i32 = acx + 1
                                            acx = acx1
                                        }
                                        let acy1: i32 = acy + 1
                                        acy = acy1
                                    }
                                }
                                var visit_step_flipy: bool = false
                                let rep: i32 = mem.load_i32(repeat)
                                if rep > 1 {
                                    let nw_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(w, rep)
                                    let nw: i32 = nw_ov.value
                                    let nh_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(h, rep)
                                    let nh: i32 = nh_ov.value
                                    if nw_ov.flag || nh_ov.flag {
                                        visit_fail_alloc_cvt = true
                                    } else {
                                        let fm_r: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
                                        let en_r: i32 = mem.load_i32(img + layout.PBRT_IMAGE_ENCODING)
                                        let rok_r: i32 = ffi.lml_img_init(tmp, nw, nh, ch, fm_r, en_r)
                                        if rok_r != 0 {
                                            var r_y: i32 = 0
                                            while !(r_y >= nh) {
                                                var r_x: i32 = 0
                                                while !(r_x >= nw) {
                                                    var r_c: i32 = 0
                                                    loop {
                                                        let sx: i32 = r_x / rep
                                                        let rv: f32 = ffi.lml_img_get_channel(img, sx, r_y / rep, r_c, 1)
                                                        ffi.lml_img_set_channel(tmp, r_x, r_y, r_c, rv)
                                                        let r_c1: i32 = r_c + 1
                                                        if !(r_c1 < ch) {
                                                            break
                                                        }
                                                        r_c = r_c1
                                                    }
                                                    let r_x1: i32 = r_x + 1
                                                    r_x = r_x1
                                                }
                                                let r_y1: i32 = r_y + 1
                                                r_y = r_y1
                                            }
                                            ffi.lml_img_free(img)
                                            let v_rep: rec.PbrtImage = codec.read_pbrt_image(tmp)
                                            codec.write_pbrt_image(img, v_rep)
                                            let rm_hfr_p: usize = meta + layout.IMG_META_HAS_FULL_RES
                                            let rm_hfr: i32 = mem.load_i32(rm_hfr_p)
                                            if rm_hfr != 0 {
                                                let rm_fw_p: usize = meta + layout.IMG_META_FULL_W
                                                let rm_fh_p: usize = meta + layout.IMG_META_FULL_H
                                                let rm_fw: i32 = mem.load_i32(rm_fw_p)
                                                let rm_fh: i32 = mem.load_i32(rm_fh_p)
                                                let rfw_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_fw, rep)
                                                let rm_fw2: i32 = rfw_ov.value
                                                let rfh_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_fh, rep)
                                                let rm_fh2: i32 = rfh_ov.value
                                                if rfw_ov.flag || rfh_ov.flag {
                                                    mem.store_i32(rm_hfr_p, 0)
                                                } else {
                                                    mem.store_i32(rm_fw_p, rm_fw2)
                                                    mem.store_i32(rm_fh_p, rm_fh2)
                                                }
                                            }
                                            let rm_hpb_p: usize = meta + layout.IMG_META_HAS_PIXEL_BOUNDS
                                            let rm_hpb: i32 = mem.load_i32(rm_hpb_p)
                                            if rm_hpb != 0 {
                                                let rm_x0_p: usize = meta + layout.IMG_META_XMIN
                                                let rm_y0_p: usize = meta + layout.IMG_META_YMIN
                                                let rm_x1_p: usize = meta + layout.IMG_META_XMAX_EXCL
                                                let rm_y1_p: usize = meta + layout.IMG_META_YMAX_EXCL
                                                let rm_x0: i32 = mem.load_i32(rm_x0_p)
                                                let rm_y0: i32 = mem.load_i32(rm_y0_p)
                                                let rm_x1: i32 = mem.load_i32(rm_x1_p)
                                                let rm_y1: i32 = mem.load_i32(rm_y1_p)
                                                let rx0_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_x0, rep)
                                                let rm_x0_2: i32 = rx0_ov.value
                                                let ry0_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_y0, rep)
                                                let rm_y0_2: i32 = ry0_ov.value
                                                let rx1_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_x1, rep)
                                                let rm_x1_2: i32 = rx1_ov.value
                                                let ry1_ov: rec.I32FlagResult = vec.smul_with_overflow_i32(rm_y1, rep)
                                                let rm_y1_2: i32 = ry1_ov.value
                                                let rp_b0: bool = rx0_ov.flag || ry0_ov.flag
                                                if rp_b0 || (rx1_ov.flag || ry1_ov.flag) {
                                                    mem.store_i32(rm_hpb_p, 0)
                                                    visit_step_flipy = true
                                                } else {
                                                    mem.store_i32(rm_x0_p, rm_x0_2)
                                                    mem.store_i32(rm_y0_p, rm_y0_2)
                                                    mem.store_i32(rm_x1_p, rm_x1_2)
                                                    mem.store_i32(rm_y1_p, rm_y1_2)
                                                    visit_step_flipy = true
                                                }
                                            } else {
                                                visit_step_flipy = true
                                            }
                                        } else {
                                            visit_fail_alloc_cvt = true
                                        }
                                    }
                                } else {
                                    visit_step_flipy = true
                                }
                                if visit_step_flipy {
                                    let fy_v: i32 = mem.load_i32(flipy)
                                    if fy_v != 0 {
                                        img_ops.imgtool_image_flip_y_inplace(img)
                                        let fm_hfr: i32 = mem.load_i32(meta + layout.IMG_META_HAS_FULL_RES)
                                        let fm_hpb: i32 = mem.load_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS)
                                        let fm_b0: bool = fm_hfr != 0
                                        if fm_b0 && (fm_hpb != 0) {
                                            let fm_y0_p: usize = meta + layout.IMG_META_YMIN
                                            let fm_y1_p: usize = meta + layout.IMG_META_YMAX_EXCL
                                            let fm_fh: i32 = mem.load_i32(meta + layout.IMG_META_FULL_H)
                                            let fm_y0: i32 = mem.load_i32(fm_y0_p)
                                            let fm_y1: i32 = mem.load_i32(fm_y1_p)
                                            let fy_ny0: i32 = fm_fh - fm_y1
                                            let fy_ny1: i32 = fm_fh - fm_y0
                                            mem.store_i32(fm_y0_p, fy_ny0)
                                            mem.store_i32(fm_y1_p, fy_ny1)
                                        }
                                    }
                                    var visit_write_out: bool = false
                                    let h16_v: i32 = mem.load_i32(fp16)
                                    if h16_v != 0 {
                                        let hk: i32 = img_ops.imgtool_image_convert_format(img, tmp, 1)
                                        if hk != 0 {
                                            ffi.lml_img_free(img)
                                            let v_h16: rec.PbrtImage = codec.read_pbrt_image(tmp)
                                            codec.write_pbrt_image(img, v_h16)
                                            visit_write_out = true
                                        } else {
                                            visit_fail_alloc_cvt = true
                                        }
                                    } else {
                                        visit_write_out = true
                                    }
                                    if visit_write_out {
                                        mem.store_i32(pcs, out_cs)
                                        mem.store_i32(meta + layout.IMG_META_HAS_RENDER_TIME, 0)
                                        mem.store_i32(meta + layout.IMG_META_HAS_SPP, 0)
                                        mem.store_i32(meta + layout.IMG_META_HAS_MSE, 0)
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
                        }
                    }
                }
            }
            if visit_fail_alloc_cvt {
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
            }
            ffi.lml_img_free(img)
            return 1
        }
    }
    args_log.err_value(imgtool_tables.s_cvt_need())
    return 1
}

pub fn imgtool_cmd_bloom(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let in_file: usize = mem.stack(8, 8)
    let out_file: usize = mem.stack(8, 8)
    let level: usize = mem.stack(4, 4)
    let scale: usize = mem.stack(4, 4)
    let width: usize = mem.stack(4, 4)
    let iters: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let cur: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let nxt: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let acc: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.store_usize(in_file, 0)
    mem.store_usize(out_file, 0)
    mem.store_f32(level, mem.f32_from_bits(0x7f800000))
    mem.store_f32(scale, 0.3 as f32)
    mem.store_i32(width, 15)
    mem.store_i32(iters, 5)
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
            let r2: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("level"), level)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if !(r2 > 0) {
                let r3: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("width"), width)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if !(r3 > 0) {
                    let r4: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("iterations"), iters)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if !(r4 > 0) {
                        let r5: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("scale"), scale)
                        if r5 < 0 {
                            exit_aloop = 1
                            break
                        }
                        if !(r5 > 0) {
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
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
    }
    if exit_aloop == 0 {
        let inf: usize = mem.load_usize(in_file)
        let outf: usize = mem.load_usize(out_file)
        let bw_chk: i32 = mem.load_i32(width)
        let it_chk: i32 = mem.load_i32(iters)
        let ni: bool = inf == 0
        let no: bool = outf == 0
        let bad_w: bool = bw_chk <= 0
        let bad_it: bool = it_chk <= 0
        let m0: bool = ni || no
        if !(m0 || (bad_w || bad_it)) {
            let rok: i32 = img_ops.imgtool_read_image_meta(inf, img, meta)
            if rok == 0 {
                args_log.err_value(mem.literal("imgtool: failed to read "))
                args_log.err_value(inf)
                args_log.err_value(mem.literal("\n"))
                return 1
            }
            let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
            let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
            let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
            let okc: i32 = ffi.lml_img_init(cur, w, h, ch, 2, 0)
            if okc == 0 {
                ffi.lml_img_free(img)
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                return 1
            }
            let oka: i32 = ffi.lml_img_init(acc, w, h, ch, 2, 0)
            if oka == 0 {
                ffi.lml_img_free(cur)
                ffi.lml_img_free(img)
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                return 1
            }
            let lvl: f32 = mem.load_f32(level)
            var y: i32 = 0
            var nsurv: i32 = 0
            while !(y >= h) {
                var x: i32 = 0
                var ns_x: i32 = nsurv
                var nsurv_x: i32 = 0
                loop {
                    if x >= w {
                        nsurv_x = ns_x
                        break
                    }
                    var c: i32 = 0
                    var ov: bool = false
                    var ov1: bool = false
                    loop {
                        let v: f32 = ffi.lml_img_get_channel(img, x, y, c, 1)
                        ov1 = ov || (v > lvl)
                        let c1: i32 = c + 1
                        if !(c1 < ch) {
                            break
                        }
                        c = c1
                        ov = ov1
                    }
                    var ns_n: i32 = 0
                    if ov1 {
                        let ns_inc: i32 = ns_x + 1
                        var cc: i32 = 0
                        loop {
                            let cv: f32 = ffi.lml_img_get_channel(img, x, y, cc, 1)
                            ffi.lml_img_set_channel(cur, x, y, cc, cv)
                            let cc1: i32 = cc + 1
                            if cc1 < ch {
                                cc = cc1
                                continue
                            }
                            ns_n = ns_inc
                            break
                        }
                    } else {
                        ns_n = ns_x
                    }
                    let x1: i32 = x + 1
                    x = x1
                    ns_x = ns_n
                }
                let y1: i32 = y + 1
                y = y1
                nsurv = nsurv_x
            }
            if nsurv == 0 {
                args_log.warn(imgtool_tables.s_bloom_none())
                ffi.lml_img_free(cur)
                ffi.lml_img_free(acc)
                ffi.lml_img_free(img)
                return 1
            }
            ffi.lml_parallel_init(0)
            image_io.ensure_io_hooks()
            let bw0: i32 = mem.load_i32(width)
            let is_ev: bool = (bw0 & 1) == 0
            let rad: i32 = (if is_ev { bw0 + 1 } else { bw0 }) / 2
            let sigma: f32 = rad as f32 * 0.5 as f32
            let nit: i32 = mem.load_i32(iters)
            let nvals: i64 = (w as i64 * h as i64) * ch as i64
            let apix: usize = mem.load_usize(acc + layout.PBRT_IMAGE_PIXELS)
            var it: i32 = 0
            var exit_iloop: i32 = 0
            loop {
                if it >= nit {
                    exit_iloop = 0
                    break
                }
                let gk: i32 = img_ops.imgtool_gaussian_filter(cur, nxt, rad, sigma)
                if gk == 0 {
                    exit_iloop = 1
                    break
                }
                let npix: usize = mem.load_usize(nxt + layout.PBRT_IMAGE_PIXELS)
                var ai: i64 = 0
                loop {
                    let pa: usize = apix + ai as usize * 4
                    let va: f32 = mem.load_f32(pa)
                    let vn: f32 = mem.load_f32(npix + ai as usize * 4)
                    mem.store_f32(pa, va + vn)
                    let ai1: i64 = ai + 1
                    if !(ai1 < nvals) {
                        break
                    }
                    ai = ai1
                }
                ffi.lml_img_free(cur)
                let nv_im: rec.PbrtImage = codec.read_pbrt_image(nxt)
                codec.write_pbrt_image(cur, nv_im)
                let it1: i32 = it + 1
                it = it1
            }
            if exit_iloop != 0 {
                ffi.lml_img_free(cur)
                ffi.lml_img_free(acc)
                ffi.lml_img_free(img)
                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                return 1
            }
            let sc_b: f32 = mem.load_f32(scale)
            let fac: f32 = sc_b / nit as f32
            var by: i32 = 0
            while !(by >= h) {
                var bx: i32 = 0
                while !(bx >= w) {
                    var bc: i32 = 0
                    loop {
                        let orig: f32 = ffi.lml_img_get_channel(img, bx, by, bc, 1)
                        let bsum: f32 = ffi.lml_img_get_channel(acc, bx, by, bc, 1)
                        let outv: f32 = ffi.fmuladd_f32(fac, bsum, orig)
                        ffi.lml_img_set_channel(img, bx, by, bc, outv)
                        let bc1: i32 = bc + 1
                        if !(bc1 < ch) {
                            break
                        }
                        bc = bc1
                    }
                    let bx1: i32 = bx + 1
                    bx = bx1
                }
                let by1: i32 = by + 1
                by = by1
            }
            let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, img, meta)
            ffi.lml_img_free(cur)
            ffi.lml_img_free(acc)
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
    args_log.err_value(imgtool_tables.s_bloom_need())
    return 1
}

// In-place heapsort of (key_f32[], idx_i64[]) of length N
fn sift_down(keys: usize, idxs: usize, start: i64, end: i64) {
    var root: i64 = start
    loop {
        let child: i64 = (root << 1) + 1
        if !(child < end) {
            break
        }
        let pr: usize = keys + root as usize * 4
        let kr: f32 = mem.load_f32(pr)
        let kl: f32 = mem.load_f32(keys + child as usize * 4)
        let l_gt: bool = kl > kr
        let sw0: i64 = if l_gt { child } else { root }
        let kv0: f32 = if l_gt { kl } else { kr }
        let right: i64 = child + 1
        var swap_idx: i64 = 0
        if right < end {
            let krt: f32 = mem.load_f32(keys + right as usize * 4)
            let sw1: i64 = if krt > kv0 { right } else { sw0 }
            swap_idx = sw1
        } else {
            swap_idx = sw0
        }
        if swap_idx == root {
            break
        }
        let pk_s: usize = keys + swap_idx as usize * 4
        let ks: f32 = mem.load_f32(pk_s)
        mem.store_f32(pr, ks)
        mem.store_f32(pk_s, kr)
        let pi_r: usize = idxs + root as usize * 8
        let pi_s: usize = idxs + swap_idx as usize * 8
        let ir: i64 = mem.load_i64(pi_r)
        let is: i64 = mem.load_i64(pi_s)
        mem.store_i64(pi_r, is)
        mem.store_i64(pi_s, ir)
        root = swap_idx
    }
}

fn heapsort_f32_i64(keys: usize, idxs: usize, n: i64) {
    if !(n > 1) {
        return
    }
    let s0: i64 = (n as u64 >> 1 as u64) as i64
    var bi: i64 = s0
    var end: i64 = 0
    loop {
        let bi1: i64 = bi - 1
        sift_down(keys, idxs, bi1, n)
        if bi1 > 0 {
            bi = bi1
            continue
        }
        end = n
        break
    }
    loop {
        let end1: i64 = end - 1
        let pe: usize = keys + end1 as usize * 4
        let k0: f32 = mem.load_f32(keys)
        let ke: f32 = mem.load_f32(pe)
        mem.store_f32(keys, ke)
        mem.store_f32(pe, k0)
        let iep: usize = idxs + end1 as usize * 8
        let i0: i64 = mem.load_i64(idxs)
        let ie: i64 = mem.load_i64(iep)
        mem.store_i64(idxs, ie)
        mem.store_i64(iep, i0)
        sift_down(keys, idxs, 0, end1)
        if !(end1 > 1) {
            break
        }
        end = end1
    }
}

pub fn imgtool_cmd_cat(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let sort: usize = mem.stack(4, 4)
    let csv: usize = mem.stack(4, 4)
    let list: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    if !(argc > 2) {
        args_log.err_value(imgtool_tables.s_cat_need())
        return 1
    }
    mem.store_i32(sort, 0)
    mem.store_i32(csv, 0)
    mem.store_i32(list, 0)
    mem.store_i32(idx, 2)
    ffi.lml_buf_init(buf)
    var nfiles: i32 = 0
    var exit_loop: i32 = 0
    var fn_value: usize = 0
    var keys: usize = 0
    var idxs: usize = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_loop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("sort"), sort)
        if r1 < 0 {
            exit_loop = 1
            break
        }
        var nfiles_n: i32 = 0
        if r1 > 0 {
            nfiles_n = nfiles
        } else {
            let r2: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("csv"), csv)
            if r2 < 0 {
                exit_loop = 1
                break
            }
            if r2 > 0 {
                nfiles_n = nfiles
            } else {
                let r3: i32 = img_ops.imgtool_arg_bool(argc, argv, idx, mem.literal("list"), list)
                if r3 < 0 {
                    exit_loop = 1
                    break
                }
                if r3 > 0 {
                    nfiles_n = nfiles
                } else {
                    let sv: i32 = mem.load_i32(sort)
                    let cv: i32 = mem.load_i32(csv)
                    let lv: i32 = mem.load_i32(list)
                    let cl: i32 = cv | lv
                    let sv_b: bool = sv != 0
                    if sv_b && (cl != 0) {
                        exit_loop = 2
                        break
                    }
                    fn_value = mem.load_usize(argv + i as i64 as usize * 8)
                    let fc0: u8 = mem.load_u8(fn_value)
                    let is_unk_fl: bool = fc0 == 45
                    if is_unk_fl || (fc0 == 0) {
                        exit_loop = 3
                        break
                    }
                    let rok: i32 = img_ops.imgtool_read_image_meta(fn_value, img, meta)
                    if rok == 0 {
                        exit_loop = 3
                        break
                    }
                    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                    let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                    let hpb_v: i32 = mem.load_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS)
                    let has_pb: bool = hpb_v != 0
                    let ox_r: i32 = mem.load_i32(meta + layout.IMG_META_XMIN)
                    let oy_r: i32 = mem.load_i32(meta + layout.IMG_META_YMIN)
                    let ox: i32 = if has_pb { ox_r } else { 0 }
                    let oy: i32 = if has_pb { oy_r } else { 0 }
                    let lp_buf: usize = buf + layout.LML_BYTE_BUF_LENGTH
                    if sv_b {
                        let w64: i64 = w as i64
                        let np_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(w64, h as i64)
                        let npix: i64 = np_ov.value
                        let kb_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(npix, 4)
                        let kbytes: i64 = kb_ov.value
                        let ib_ov: rec.I64FlagResult = vec.umul_with_overflow_i64(npix, 8)
                        let ibytes: i64 = ib_ov.value
                        if (np_ov.flag || kb_ov.flag) || ib_ov.flag {
                            exit_loop = 5
                            break
                        }
                        keys = ffi.lml_alloc_zero(kbytes)
                        idxs = ffi.lml_alloc_zero(ibytes)
                        let k_null: bool = keys == 0
                        if k_null || (idxs == 0) {
                            exit_loop = 6
                            break
                        }
                        let chf: f32 = ch as f32
                        let ox64: i64 = ox as i64
                        let oy64: i64 = oy as i64
                        var fi: i64 = 0
                        while !(fi >= npix) {
                            var fc: i32 = 0
                            var fs: f32 = 0.0 as f32
                            var fs1: f32 = 0.0
                            loop {
                                let fy64: i64 = fi / w64
                                let fv: f32 = ffi.lml_img_get_channel(img, (fi % w64) as i32, fy64 as i32, fc, 1)
                                fs1 = fs + fv
                                let fc1: i32 = fc + 1
                                if !(fc1 < ch) {
                                    break
                                }
                                fc = fc1
                                fs = fs1
                            }
                            let favg: f32 = fs1 / chf
                            mem.store_f32(keys + fi as usize * 4, favg)
                            mem.store_i64(idxs + fi as usize * 8, fi)
                            let fi1: i64 = fi + 1
                            fi = fi1
                        }
                        heapsort_f32_i64(keys, idxs, npix)
                        var si: i64 = 0
                        while !(si >= npix) {
                            let sidx: i64 = mem.load_i64(idxs + si as usize * 8)
                            let sy64_r: i64 = sidx / w64
                            let sx64_r: i64 = sidx % w64
                            let sx: i32 = sx64_r as i32
                            let sy: i32 = sy64_r as i32
                            let sx64: i64 = sx64_r + ox64
                            let sy64: i64 = sy64_r + oy64
                            ffi.lml_buf_push_u8(buf, 40)
                            ffi.lml_fmt_i64(buf, sx64)
                            ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                            ffi.lml_fmt_i64(buf, sy64)
                            ffi.lml_buf_push_cstr(buf, mem.literal("): "))
                            var sc: i32 = 0
                            loop {
                                let sv_val: f32 = ffi.lml_img_get_channel(img, sx, sy, sc, 1)
                                img_ops.imgtool_fmt_f64_general(buf, sv_val as f64, 8)
                                let sc1: i32 = sc + 1
                                let slast: bool = sc1 >= ch
                                let sep: u8 = if slast { 10 } else { 44 }
                                ffi.lml_buf_push_u8(buf, sep)
                                if slast {
                                    break
                                }
                                sc = sc1
                            }
                            let bl: i32 = mem.load_i32(lp_buf)
                            if bl >= 65536 {
                                flush_stdout_buf(buf)
                            }
                            let si1: i64 = si + 1
                            si = si1
                        }
                        ffi.lml_free(keys)
                        ffi.lml_free(idxs)
                    } else {
                        if lv != 0 {
                            if ch != 1 {
                                exit_loop = 4
                                break
                            }
                            var ly: i32 = 0
                            while !(ly >= h) {
                                var lx: i32 = 0
                                loop {
                                    let lv_val: f32 = ffi.lml_img_get_channel(img, lx, ly, 0, 1)
                                    ffi.lml_fmt_f64(buf, lv_val as f64, 6)
                                    ffi.lml_buf_push_u8(buf, 32)
                                    let lx1: i32 = lx + 1
                                    if !(lx1 < w) {
                                        break
                                    }
                                    lx = lx1
                                }
                                ffi.lml_buf_push_u8(buf, 10)
                                let bl2: i32 = mem.load_i32(lp_buf)
                                if bl2 >= 65536 {
                                    flush_stdout_buf(buf)
                                }
                                let ly1: i32 = ly + 1
                                ly = ly1
                            }
                        } else {
                            var py: i32 = 0
                            while !(py >= h) {
                                var px: i32 = 0
                                while !(px >= w) {
                                    var pc: i32 = 0
                                    if cv != 0 {
                                        pc = 0
                                    } else {
                                        let px_o: i32 = px + ox
                                        let py_o: i32 = py + oy
                                        ffi.lml_buf_push_u8(buf, 40)
                                        ffi.lml_fmt_i64(buf, px_o as i64)
                                        ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                                        ffi.lml_fmt_i64(buf, py_o as i64)
                                        ffi.lml_buf_push_cstr(buf, mem.literal("): "))
                                        pc = 0
                                    }
                                    loop {
                                        let pv: f32 = ffi.lml_img_get_channel(img, px, py, pc, 1)
                                        img_ops.imgtool_fmt_f64_general(buf, pv as f64, 8)
                                        let pc1: i32 = pc + 1
                                        let plast: bool = pc1 >= ch
                                        let psep2: u8 = if plast { 10 } else { 44 }
                                        ffi.lml_buf_push_u8(buf, psep2)
                                        if plast {
                                            break
                                        }
                                        pc = pc1
                                    }
                                    let bl3: i32 = mem.load_i32(lp_buf)
                                    if bl3 >= 65536 {
                                        flush_stdout_buf(buf)
                                    }
                                    let px1: i32 = px + 1
                                    px = px1
                                }
                                let py1: i32 = py + 1
                                py = py1
                            }
                        }
                    }
                    ffi.lml_img_free(img)
                    let nf_inc: i32 = nfiles + 1
                    nfiles_n = nf_inc
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        nfiles = nfiles_n
    }
    match exit_loop {
        0 => {
            flush_stdout_buf(buf)
            ffi.lml_buf_free(buf)
            if nfiles > 0 {
                return 0
            }
            args_log.err_value(imgtool_tables.s_cat_need())
            return 1
        }
        1 => {
            flush_stdout_buf(buf)
            ffi.lml_buf_free(buf)
            args_log.err_value(mem.literal("imgtool cat: invalid argument.\n"))
            return 1
        }
        2 => {
            flush_stdout_buf(buf)
            ffi.lml_buf_free(buf)
            args_log.err_value(mem.literal("imgtool: --sort cannot be used together with --csv/--list.\n"))
            return 1
        }
        3 => {
            flush_stdout_buf(buf)
            ffi.lml_buf_free(buf)
            args_log.err_value(mem.literal("imgtool: failed to read "))
            args_log.err_value(fn_value)
            args_log.err_value(mem.literal("\n"))
            return 1
        }
        4 => {
            ffi.lml_img_free(img)
            flush_stdout_buf(buf)
            ffi.lml_buf_free(buf)
            args_log.err_value(mem.literal("imgtool diff: image dimensions/channels differ"))
            args_log.err_value(mem.literal("\n"))
            return 1
        }
        5 => {
        }
        _ => {
            ffi.lml_free(keys)
            ffi.lml_free(idxs)
        }
    }
    ffi.lml_img_free(img)
    flush_stdout_buf(buf)
    ffi.lml_buf_free(buf)
    args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
    return 1
}
