use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.linalg_shims
use numeric.spectrum
use std.native as mem
use tables.fixtures
use tables.spectrum_data
use tools.imgtool.cmd_core
use tools.imgtool.cmd_extra
use tools.imgtool.cmd_more
use tools.imgtool.img_ops
use tools.imgtool.skymodel

fn test_unlink(path: usize) {
    ffi.lml_fs_remove(path)
}

fn chk_fmt_f32(v: f32, exp: usize) -> bool {
    let b: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(b)
    cmd_more.imgtool_fmt_f32_fixed6(b, v)
    ffi.lml_buf_push_u8(b, 0)
    let d: usize = mem.load_usize(b + layout.LML_BYTE_BUF_DATA)
    let eq: i32 = ffi.lml_str_eq(d, exp)
    ffi.lml_buf_free(b)
    return eq != 0
}

fn t_begin(n: usize) {
    mem.store_usize(fixtures.t_name(), n)
    mem.store_i32(fixtures.t_ok(), 1)
}

fn t_check(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.t_ok(), 0)
}

fn t_end() {
    let nm: usize = mem.load_usize(fixtures.t_name())
    let ok_value: i32 = mem.load_i32(fixtures.t_ok())
    ffi.lml_test_record(nm, ok_value)
}

fn near_f(a: f32, b: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= tol
}

fn t_flip() {
    let im_a: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im_b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let err_value: usize = mem.stack(64, 4)
    let same4: usize = mem.stack(192, 4)
    let mean_f: usize = mem.stack(4, 4)
    t_begin(mem.literal("imgtool/flip_parity_and_edges"))
    let fl0: i32 = ffi.lml_flip_compute(same4, same4, 0, 0, 0.0 as f32, err_value, 0)
    t_check(fl0 == 0)
    var fi: i64 = 0
    loop {
        mem.store_f32(same4 + fi as usize * 4, 0.5 as f32)
        let fi1: i64 = fi + 1
        if !(fi1 < 48) {
            break
        }
        fi = fi1
    }
    let fl4: i32 = ffi.lml_flip_compute(same4, same4, 4, 4, 0.0 as f32, err_value, 0)
    t_check(fl4 == 1)
    let e0: f32 = mem.load_f32(err_value)
    let e0_ok: bool = near_f(e0, 0.0 as f32, 1e-7 as f32)
    t_check(e0_ok)
    let ra: i32 = image_io.image_read(mem.literal("tests/data/flip_a.exr"), im_a)
    let rb: i32 = image_io.image_read(mem.literal("tests/data/flip_b.exr"), im_b)
    let b_ab: bool = (ra & rb) != 0
    t_check(b_ab)
    if b_ab {
        let pixa: usize = mem.load_usize(im_a + layout.PBRT_IMAGE_PIXELS)
        let pixb: usize = mem.load_usize(im_b + layout.PBRT_IMAGE_PIXELS)
        let out_f: usize = ffi.lml_alloc_zero(1048576)
        let flr: i32 = ffi.lml_flip_compute(pixa, pixb, 512, 512, 0.0 as f32, out_f, mean_f)
        t_check(flr == 1)
        var si: i64 = 0
        var sum: f64 = 0.0
        var sum1: f64 = 0.0
        loop {
            let ev: f32 = mem.load_f32(out_f + si as usize * 4)
            sum1 = sum + ev as f64
            let si1: i64 = si + 1
            if !(si1 < 262144) {
                break
            }
            si = si1
            sum = sum1
        }
        let avgf: f32 = (sum1 / 262144.0) as f32
        let mv: f32 = mem.load_f32(mean_f)
        let ok_fl: bool = near_f(avgf, 0.14557742 as f32, 0.0001 as f32)
        let ok_flm: bool = near_f(mv, avgf, 1e-7 as f32)
        t_check(ok_fl)
        t_check(ok_flm)
        ffi.lml_free(out_f)
        ffi.lml_img_free(im_a)
        ffi.lml_img_free(im_b)
    }
    t_end()
}

fn t_metrics() {
    let im_a: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im_b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mx: usize = mem.stack(4, 4)
    t_begin(mem.literal("imgtool/metrics_mae_mse_mrse"))
    let ra: i32 = image_io.image_read(mem.literal("tests/data/flip_a.exr"), im_a)
    let rb: i32 = image_io.image_read(mem.literal("tests/data/flip_b.exr"), im_b)
    let bok: bool = (ra & rb) != 0
    t_check(bok)
    if bok {
        let mae: f32 = img_ops.imgtool_image_diff_metric(im_b, im_a, 0, 0, mx)
        let mse: f32 = img_ops.imgtool_image_diff_metric(im_b, im_a, 1, 0, mx)
        let mrse: f32 = img_ops.imgtool_image_diff_metric(im_b, im_a, 2, 0, mx)
        let same: f32 = img_ops.imgtool_image_diff_metric(im_a, im_a, 1, 0, mx)
        let ok1: bool = near_f(mae, 0.015915312 as f32, 1e-5 as f32)
        let ok2: bool = near_f(mse, 0.0003375149 as f32, 1e-7 as f32)
        let ok3: bool = near_f(mrse, 0.0051118564 as f32, 1e-5 as f32)
        let ok4: bool = same == 0.0 as f32
        t_check(ok1)
        t_check(ok2)
        t_check(ok3)
        t_check(ok4)
        ffi.lml_img_free(im_a)
        ffi.lml_img_free(im_b)
    }
    t_end()
}

fn t_sky_ea() {
    let st: usize = mem.stack(layout.AR_HOSEK_SKY_MODEL_STATE_SIZE, 8)
    let wu: usize = mem.stack(4, 4)
    let wv: usize = mem.stack(4, 4)
    t_begin(mem.literal("imgtool/skymodel_and_equal_area"))
    let z: rec.Vec3f = skymodel.imgtool_equal_area_square_to_sphere(0.5 as f32, 0.5 as f32)
    let z_ok0: bool = near_f(z.x, 0.0 as f32, 1e-5 as f32)
    let z_ok1: bool = near_f(z.y, 0.0 as f32, 1e-5 as f32)
    let z_ok2: bool = near_f(z.z, 1.0 as f32, 1e-5 as f32)
    t_check(z_ok0)
    t_check(z_ok1)
    t_check(z_ok2)
    skymodel.imgtool_wrap_equal_area_square(-0.125 as f32, 0.25 as f32, wu, wv)
    let u1: f32 = mem.load_f32(wu)
    let v1: f32 = mem.load_f32(wv)
    let w_ok0: bool = near_f(u1, 0.125 as f32, 1e-5 as f32)
    let w_ok1: bool = near_f(v1, 0.75 as f32, 1e-5 as f32)
    t_check(w_ok0)
    t_check(w_ok1)
    skymodel.imgtool_hosek_init(st, 0.5235987755982988, 3.0, 0.5)
    let r_sky: f64 = skymodel.imgtool_hosek_solar_radiance(st, 0.5, 1.0, 550.0)
    let r_sun: f64 = skymodel.imgtool_hosek_solar_radiance(st, 1.0, 0.0, 550.0)
    let s_pos: bool = r_sky > 0.0
    let sun_hi: bool = r_sun > r_sky
    t_check(s_pos)
    t_check(sun_hi)
    let d65: rec.Vec2f = spectrum.daylight_xy(6500.0 as f32)
    let k_d65x: bool = near_f(d65.x, 0.3127 as f32, 0.002 as f32)
    let k_d65y: bool = near_f(d65.y, 0.329 as f32, 0.002 as f32)
    t_check(k_d65x)
    t_check(k_d65y)
    let d30: rec.Vec2f = spectrum.daylight_xy(3000.0 as f32)
    let k_d30: bool = near_f(d30.x, 0.4369 as f32, 0.005 as f32)
    t_check(k_d30)
    t_end()
}

fn check_wb_rgb(name: usize, illuminant: usize, temperature: f32, index: usize, expected: f32) {
    let m = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    var xy: rec.Vec2f = rec.zero_vec2f()
    if illuminant == 0 {
        xy = spectrum.daylight_xy(temperature)
    } else {
        let nf = mem.stack(4, 4)
        let norm = mem.stack(4, 4)
        let illum471 = mem.stack(1884, 4)
        let pairs = spectrum_data.find_named_spectrum(illuminant, nf, norm)
        let xyz = spectrum.illuminant_xyz(pairs, mem.load_i32(nf), mem.load_i32(norm), illum471)
        let sum = xyz.x + xyz.y + xyz.z
        xy = rec.Vec2f { x: xyz.x / sum, y: xyz.y / sum }
    }
    img_ops.imgtool_white_balance_rgb(xy.x, xy.y, spectrum.colorspace_get_named(name), m)
    t_check(mem.load_f32(m + index * 4) == expected)
}

fn t_white_balance() {
    t_begin(mem.literal("imgtool/white_balance_rgb"))
    check_wb_rgb(mem.literal("srgb"), 0, 3997.0, 0, mem.f32_from_bits(0x3f5e878a))
    check_wb_rgb(mem.literal("aces2065-1"), 0, 3998.0, 5, mem.f32_from_bits(0x3d6e24ac))
    check_wb_rgb(mem.literal("dci-p3"), 0, 6500.0, 4, mem.f32_from_bits(0x3f7fff7c))
    check_wb_rgb(mem.literal("rec2020"), mem.literal("stdillum-A"), 0.0, 6, mem.f32_from_bits(0x3c725670))
    check_wb_rgb(mem.literal("srgb"), mem.literal("stdillum-F12"), 0.0, 1, mem.f32_from_bits(0xbed5a43b))
    t_end()
}

fn t_ops() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let dst: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    t_begin(mem.literal("imgtool/ops_crop_gauss_wb_fmt"))
    ffi.lml_img_init(src, 8, 8, 3, 2, 0)
    var y: i32 = 0
    while !(y >= 8) {
        var x: i32 = 0
        loop {
            ffi.lml_img_set_channel(src, x, y, 0, 0.75 as f32)
            ffi.lml_img_set_channel(src, x, y, 1, 0.75 as f32)
            ffi.lml_img_set_channel(src, x, y, 2, 0.75 as f32)
            let x1: i32 = x + 1
            if !(x1 < 8) {
                break
            }
            x = x1
        }
        let y1: i32 = y + 1
        y = y1
    }
    let c_oob1: i32 = img_ops.imgtool_image_crop(src, dst, -1, 0, 4, 4)
    let c_oob2: i32 = img_ops.imgtool_image_crop(src, dst, 0, 0, 9, 4)
    let c_oob3: i32 = img_ops.imgtool_image_crop(src, dst, 5, 0, 3, 4)
    let b_o1: bool = c_oob1 == 0
    let b_o2: bool = c_oob2 == 0
    let b_o3: bool = c_oob3 == 0
    t_check(b_o1)
    t_check(b_o2)
    t_check(b_o3)
    let c_ok: i32 = img_ops.imgtool_image_crop(src, dst, 2, 2, 6, 6)
    t_check(c_ok != 0)
    ffi.lml_img_free(dst)
    img_ops.imgtool_gaussian_filter(src, dst, 3, 1.5 as f32)
    let gv: f32 = ffi.lml_img_get_channel(dst, 4, 4, 1, 1)
    let gv_ok: bool = near_f(gv, 0.75 as f32, 1e-5 as f32)
    t_check(gv_ok)
    ffi.lml_img_free(dst)
    ffi.lml_img_free(src)
    spectrum.white_balance_mat(rec.Vec2f { x: 0.3127 as f32, y: 0.329 as f32 }, rec.Vec2f { x: 0.3127 as f32, y: 0.329 as f32 }, m)
    let m0: f32 = mem.load_f32(m)
    let m1: f32 = mem.load_f32(m + 4)
    let m4: f32 = mem.load_f32(m + 16)
    let m8: f32 = mem.load_f32(m + 32)
    let wb0: bool = near_f(m0, 1.0 as f32, 0.0001 as f32)
    let wb1: bool = near_f(m1, 0.0 as f32, 0.0001 as f32)
    let wb4: bool = near_f(m4, 1.0 as f32, 0.0001 as f32)
    let wb8: bool = near_f(m8, 1.0 as f32, 0.0001 as f32)
    t_check(wb0)
    t_check(wb1)
    t_check(wb4)
    t_check(wb8)
    ffi.lml_buf_init(buf)
    img_ops.imgtool_fmt_f64_general(buf, 0.0, 6)
    ffi.lml_buf_push_u8(buf, 0)
    let dp: usize = buf + layout.LML_BYTE_BUF_DATA
    let d0: usize = mem.load_usize(dp)
    let eq0: i32 = ffi.lml_str_eq(d0, mem.literal("0"))
    t_check(eq0 != 0)
    mem.store_i32(buf + layout.LML_BYTE_BUF_LENGTH, 0)
    img_ops.imgtool_fmt_f64_general(buf, 1.23e-5, 6)
    ffi.lml_buf_push_u8(buf, 0)
    let d1: usize = mem.load_usize(dp)
    let eq1: i32 = ffi.lml_str_eq(d1, mem.literal("1.23e-05"))
    t_check(eq1 != 0)
    ffi.lml_buf_free(buf)
    t_end()
}

fn t_edge_cases() {
    let a: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let dst: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mx: usize = mem.stack(4, 4)
    let m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let iv: usize = mem.stack(16, 4)
    let fv: usize = mem.stack(16, 4)
    t_begin(mem.literal("imgtool/edge_cases_and_validation"))
    ffi.lml_img_init(a, 2, 2, 3, 2, 0)
    ffi.lml_img_init(b, 2, 2, 3, 2, 0)
    let nan_v: f32 = 0.0 as f32 / 0.0 as f32
    ffi.lml_img_set_channel(a, 0, 0, 0, 0.75 as f32)
    ffi.lml_img_set_channel(b, 0, 0, 0, nan_v)
    let mse_nan: f32 = img_ops.imgtool_image_diff_metric(b, a, 1, 0, mx)
    let mx_nan: f32 = mem.load_f32(mx)
    let is_u1: bool = mse_nan != mse_nan || 0.0 as f32 != 0.0 as f32
    let is_u2: bool = mx_nan != mx_nan || 0.0 as f32 != 0.0 as f32
    t_check(is_u1)
    t_check(is_u2)
    let gok0: i32 = img_ops.imgtool_gaussian_filter(a, dst, 0, 0.0 as f32)
    t_check(gok0 != 0)
    let gv0: f32 = ffi.lml_img_get_channel(dst, 0, 0, 0, 1)
    let gv0_ok: bool = near_f(gv0, 0.75 as f32, 1e-7 as f32)
    t_check(gv0_ok)
    ffi.lml_img_free(dst)
    ffi.lml_img_free(a)
    ffi.lml_img_free(b)
    let cc01: i32 = img_ops.imgtool_cs_compat(0, 1)
    let cc51: i32 = img_ops.imgtool_cs_compat(5, 1)
    let cc44: i32 = img_ops.imgtool_cs_compat(4, 4)
    let cc14: i32 = img_ops.imgtool_cs_compat(1, 4)
    let cc04: i32 = img_ops.imgtool_cs_compat(0, 4)
    let bc01: bool = cc01 == 1
    let bc51: bool = cc51 == 0
    let bc44: bool = cc44 == 1
    let bc14: bool = cc14 == 0
    let bc04: bool = cc04 == 0
    t_check(bc01)
    t_check(bc51)
    t_check(bc44)
    t_check(bc14)
    t_check(bc04)
    let d100: rec.Vec2f = spectrum.daylight_xy(100.0 as f32)
    let dx100: f32 = d100.x
    let dy100: f32 = d100.y
    let x100_a: bool = dx100 > 0.0 as f32
    let x100_b: bool = dx100 < 1.0 as f32
    let y100_a: bool = dy100 > 0.0 as f32
    let y100_b: bool = dy100 < 1.0 as f32
    t_check(x100_a)
    t_check(x100_b)
    t_check(y100_a)
    t_check(y100_b)
    spectrum.white_balance_mat(rec.Vec2f { x: 0.3125 as f32, y: 0.0 as f32 }, rec.Vec2f { x: 0.3125 as f32, y: 0.328125 as f32 }, m)
    let wb_m0: f32 = mem.load_f32(m)
    t_check(wb_m0 == wb_m0 && 0.0 as f32 == 0.0 as f32)
    let ci_ok: i32 = img_ops.imgtool_parse_csv_i32s(mem.literal("1,2"), iv, 2)
    let ci_tr: i32 = img_ops.imgtool_parse_csv_i32s(mem.literal("1,2abc"), iv, 2)
    let ci_ex: i32 = img_ops.imgtool_parse_csv_i32s(mem.literal("1,2,3"), iv, 2)
    let cf_ok: i32 = img_ops.imgtool_parse_csv_f32s(mem.literal("0.25,0.5"), fv, 2)
    let cf_tr: i32 = img_ops.imgtool_parse_csv_f32s(mem.literal("0.25,0.5xy"), fv, 2)
    let ci_ov: i32 = img_ops.imgtool_parse_csv_i32s(mem.literal("4294967297,2"), iv, 2)
    let bi_ok: bool = ci_ok == 1
    let bi_tr: bool = ci_tr == 0
    let bi_ex: bool = ci_ex == 0
    let bi_ov: bool = ci_ov == 0
    let bf_ok: bool = cf_ok == 1
    let bf_tr: bool = cf_tr == 0
    t_check(bi_ok)
    t_check(bi_tr)
    t_check(bi_ex)
    t_check(bi_ov)
    t_check(bf_ok)
    t_check(bf_tr)
    t_end()
}

fn t_hdr() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let dec: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let rle_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let disk_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let aces_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let cvt_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let out_buf: usize = mem.stack(8, 8)
    let out_len: usize = mem.stack(8, 8)
    let mx: usize = mem.stack(4, 4)
    let argv_cvt: usize = mem.stack(72, 8)
    t_begin(mem.literal("imgtool/hdr_read_write_roundtrip"))
    ffi.lml_img_init(src, 4, 2, 3, 2, 0)
    ffi.lml_img_set_channel(src, 0, 0, 0, 0.0 as f32)
    ffi.lml_img_set_channel(src, 0, 0, 1, 0.0 as f32)
    ffi.lml_img_set_channel(src, 0, 0, 2, 0.0 as f32)
    ffi.lml_img_set_channel(src, 1, 0, 0, 0.5 as f32)
    ffi.lml_img_set_channel(src, 1, 0, 1, 0.25 as f32)
    ffi.lml_img_set_channel(src, 1, 0, 2, 0.125 as f32)
    ffi.lml_img_set_channel(src, 2, 0, 0, 12.5 as f32)
    ffi.lml_img_set_channel(src, 2, 0, 1, 6.25 as f32)
    ffi.lml_img_set_channel(src, 2, 0, 2, 0.0 as f32)
    ffi.lml_img_set_channel(src, 3, 0, 0, 1024.0 as f32)
    ffi.lml_img_set_channel(src, 3, 0, 1, 512.0 as f32)
    ffi.lml_img_set_channel(src, 3, 0, 2, 256.0 as f32)
    ffi.lml_img_set_channel(src, 0, 1, 0, -1.0 as f32)
    ffi.lml_img_set_channel(src, 0, 1, 1, 2.0 as f32)
    ffi.lml_img_set_channel(src, 0, 1, 2, 0.5 as f32)
    ffi.lml_img_set_channel(src, 1, 1, 0, 0.00390625 as f32)
    ffi.lml_img_set_channel(src, 1, 1, 1, 0.0078125 as f32)
    ffi.lml_img_set_channel(src, 1, 1, 2, 0.015625 as f32)
    ffi.lml_img_set_channel(src, 2, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(src, 2, 1, 1, 0.5 as f32)
    ffi.lml_img_set_channel(src, 2, 1, 2, 0.25 as f32)
    ffi.lml_img_set_channel(src, 3, 1, 0, 0.25 as f32)
    ffi.lml_img_set_channel(src, 3, 1, 1, 0.25 as f32)
    ffi.lml_img_set_channel(src, 3, 1, 2, 0.25 as f32)
    mem.store_usize(out_buf, 0)
    mem.store_i64(out_len, 0)
    let eok: i32 = ffi.lml_hdr_encode(src, out_buf, out_len)
    t_check(eok != 0)
    let hb: usize = mem.load_usize(out_buf)
    let hl: i64 = mem.load_i64(out_len)
    let dok: i32 = ffi.lml_hdr_decode(hb, hl, dec)
    ffi.lml_free(hb)
    t_check(dok != 0)
    let dw: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_WIDTH)
    let dh: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_HEIGHT)
    let dc: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_CHANNELS)
    let df: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_FORMAT)
    let hdr_dims: bool = dw == 4
    let hdr_dimh: bool = dh == 2
    let hdr_dimc: bool = dc == 3
    let hdr_dimf: bool = df == 2
    t_check(hdr_dims)
    t_check(hdr_dimh)
    t_check(hdr_dimc)
    t_check(hdr_dimf)
    let v00: f32 = ffi.lml_img_get_channel(dec, 0, 0, 0, 1)
    let v20: f32 = ffi.lml_img_get_channel(dec, 2, 0, 0, 1)
    let v30: f32 = ffi.lml_img_get_channel(dec, 3, 0, 0, 1)
    let v01r: f32 = ffi.lml_img_get_channel(dec, 0, 1, 0, 1)
    let v01g: f32 = ffi.lml_img_get_channel(dec, 0, 1, 1, 1)
    let v11b: f32 = ffi.lml_img_get_channel(dec, 1, 1, 2, 1)
    let c_v00: bool = v00 == 0.0 as f32
    let c_v20: bool = near_f(v20, 12.5 as f32, 0.001 as f32)
    let c_v30: bool = near_f(v30, 1024.0 as f32, 0.5 as f32)
    let c_v01r: bool = v01r == 0.0 as f32
    let c_v01g: bool = near_f(v01g, 2.0 as f32, 0.001 as f32)
    let c_v11b: bool = near_f(v11b, 0.015625 as f32, 1e-5 as f32)
    t_check(c_v00)
    t_check(c_v20)
    t_check(c_v30)
    t_check(c_v01r)
    t_check(c_v01g)
    t_check(c_v11b)
    let rok_rle: i32 = ffi.lml_hdr_decode(fixtures.rle_hdr(), 97, rle_im)
    t_check(rok_rle != 0)
    let r00: f32 = ffi.lml_img_get_channel(rle_im, 0, 0, 0, 1)
    let g30: f32 = ffi.lml_img_get_channel(rle_im, 3, 0, 1, 1)
    let b30: f32 = ffi.lml_img_get_channel(rle_im, 3, 0, 2, 1)
    let r01: f32 = ffi.lml_img_get_channel(rle_im, 0, 1, 0, 1)
    let r11: f32 = ffi.lml_img_get_channel(rle_im, 1, 1, 0, 1)
    let r21: f32 = ffi.lml_img_get_channel(rle_im, 2, 1, 0, 1)
    let b31: f32 = ffi.lml_img_get_channel(rle_im, 3, 1, 2, 1)
    let cr00: bool = r00 == 1.0 as f32
    let cg30: bool = g30 == 0.5 as f32
    let cb30: bool = b30 == 0.25 as f32
    let cr01: bool = r01 == 0.0 as f32
    let cr11: bool = r11 == 2.0 as f32
    let cr21: bool = r21 == 4.0 as f32
    let cb31: bool = b31 == 0.5 as f32
    t_check(cr00)
    t_check(cg30)
    t_check(cb30)
    t_check(cr01)
    t_check(cr11)
    t_check(cr21)
    t_check(cb31)
    ffi.lml_img_free(rle_im)
    let whok: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_hdr.hdr"), src, 0)
    t_check(whok != 0)
    let rdok: i32 = img_ops.imgtool_read_image_meta(mem.literal("pbrt_imgtool_t_hdr.hdr"), disk_im, meta)
    t_check(rdok != 0)
    let mcs: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
    t_check(mcs == 0)
    let mae_d: f32 = img_ops.imgtool_image_diff_metric(disk_im, dec, 0, 0, mx)
    t_check(mae_d == 0.0 as f32)
    let a1: usize = argv_cvt + 8
    let a2: usize = argv_cvt + 16
    let a3: usize = argv_cvt + 24
    let a4: usize = argv_cvt + 32
    let a6: usize = argv_cvt + 48
    mem.store_usize(argv_cvt, mem.literal("imgtool"))
    mem.store_usize(a1, mem.literal("convert"))
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    mem.store_usize(a3, mem.literal("--outfile"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt.exr"))
    let rc_c1: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_cvt.exr"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt2.hdr"))
    let rc_c2: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt.pfm"))
    let rc_c3: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_cvt.pfm"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt3.hdr"))
    let rc_c4: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    let c_ok1: bool = rc_c1 == 0
    let c_ok2: bool = rc_c2 == 0
    let c_ok3: bool = rc_c3 == 0
    let c_ok4: bool = rc_c4 == 0
    t_check(c_ok1)
    t_check(c_ok2)
    t_check(c_ok3)
    t_check(c_ok4)
    let rc_r2: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_cvt2.hdr"), cvt_im)
    t_check(rc_r2 != 0)
    let mae2: f32 = img_ops.imgtool_image_diff_metric(cvt_im, disk_im, 0, 0, mx)
    t_check(mae2 == 0.0 as f32)
    ffi.lml_img_free(cvt_im)
    let rc_r3: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_cvt3.hdr"), cvt_im)
    t_check(rc_r3 != 0)
    let mae3: f32 = img_ops.imgtool_image_diff_metric(cvt_im, disk_im, 0, 0, mx)
    t_check(mae3 == 0.0 as f32)
    ffi.lml_img_free(cvt_im)
    let wa_ok: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_aces.hdr"), src, 4)
    t_check(wa_ok != 0)
    let ra_ok: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_aces.hdr"), aces_im)
    t_check(ra_ok != 0)
    let ac_r: f32 = ffi.lml_img_get_channel(aces_im, 1, 0, 0, 1)
    t_check(ac_r > 0.75 as f32)
    ffi.lml_img_free(aces_im)
    mem.store_usize(a1, mem.literal("convert"))
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    mem.store_usize(a3, mem.literal("--outfile"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt.png"))
    let rc_cp: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_cvt.qoi"))
    let rc_cq: i32 = cmd_core.imgtool_cmd_convert(5, argv_cvt, 0)
    let cp_ok: bool = rc_cp == 0
    let cq_ok: bool = rc_cq == 0
    t_check(cp_ok)
    t_check(cq_ok)
    mem.store_usize(a1, mem.literal("info"))
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    let rc_inf: i32 = cmd_core.imgtool_cmd_info(3, argv_cvt)
    t_check(rc_inf == 0)
    mem.store_usize(a1, mem.literal("diff"))
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_cvt2.hdr"))
    mem.store_usize(a3, mem.literal("--reference"))
    mem.store_usize(a4, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    mem.store_usize(argv_cvt + 40, mem.literal("--metric"))
    mem.store_usize(a6, mem.literal("MAE"))
    let rc_d0: i32 = cmd_core.imgtool_cmd_diff(7, argv_cvt)
    t_check(rc_d0 == 0)
    mem.store_usize(a2, mem.literal("pbrt_imgtool_t_aces.hdr"))
    mem.store_usize(argv_cvt + 56, mem.literal("--outfile"))
    mem.store_usize(argv_cvt + 64, mem.literal("pbrt_imgtool_t_diff.hdr"))
    let rc_d1: i32 = cmd_core.imgtool_cmd_diff(9, argv_cvt)
    t_check(rc_d1 == 1)
    let rd_dh: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_diff.hdr"), cvt_im)
    t_check(rd_dh != 0)
    ffi.lml_img_free(cvt_im)
    mem.store_usize(a6, mem.literal("FLIP"))
    let rc_df: i32 = cmd_core.imgtool_cmd_diff(7, argv_cvt)
    t_check(rc_df == 1)
    ffi.lml_img_free(disk_im)
    ffi.lml_img_free(dec)
    ffi.lml_img_free(src)
    test_unlink(mem.literal("pbrt_imgtool_t_hdr.hdr"))
    test_unlink(mem.literal("pbrt_imgtool_t_aces.hdr"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt2.hdr"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt.pfm"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt3.hdr"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt.png"))
    test_unlink(mem.literal("pbrt_imgtool_t_cvt.qoi"))
    test_unlink(mem.literal("pbrt_imgtool_t_diff.hdr"))
    t_end()
}

fn t_more_cmds() {
    let full_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tile0: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tile1: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let asm_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sp_a: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sp_b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sp_out: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sp_cr: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let m0: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let m1: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let mx: usize = mem.stack(4, 4)
    let av: usize = mem.stack(128, 8)
    let csv_len: usize = mem.stack(8, 8)
    t_begin(mem.literal("imgtool/erfinv_assemble_splitn_noisybit"))
    let e0: f32 = cmd_more.imgtool_erfinv(0.0 as f32)
    let ep5: f32 = cmd_more.imgtool_erfinv(0.5 as f32)
    let em5: f32 = cmd_more.imgtool_erfinv(-0.5 as f32)
    let ehi: f32 = cmd_more.imgtool_erfinv(0.9999 as f32)
    let e1: f32 = cmd_more.imgtool_erfinv(1.0 as f32)
    let em1: f32 = cmd_more.imgtool_erfinv(-1.0 as f32)
    let neg_ep5: f32 = -ep5
    let ok_e0: bool = e0 == 0.0 as f32
    let ok_ep5: bool = near_f(ep5, 0.47693628 as f32, 1e-6 as f32)
    let ok_sym: bool = em5 == neg_ep5
    let ok_ehi: bool = near_f(ehi, 2.7510638 as f32, 0.0001 as f32)
    let ok_e1_ord: bool = e1 == e1 && 0.0 as f32 == 0.0 as f32
    let ok_e1_fin: bool = e1 < mem.f32_from_bits(0x7f800000)
    let ok_em1_ord: bool = em1 == em1 && 0.0 as f32 == 0.0 as f32
    t_check(ok_e0)
    t_check(ok_ep5)
    t_check(ok_sym)
    t_check(ok_ehi)
    t_check(ok_e1_ord)
    t_check(ok_e1_fin)
    t_check(ok_em1_ord)
    let sn0: f32 = cmd_more.imgtool_sample_normal(0.5 as f32, 2.5 as f32, 0.5 as f32)
    let sn1: f32 = cmd_more.imgtool_sample_normal(0.8413448 as f32, 0.0 as f32, 1.0 as f32)
    let ok_sn0: bool = near_f(sn0, 2.5 as f32, 1e-6 as f32)
    let ok_sn1: bool = near_f(sn1, 1.0 as f32, 0.0001 as f32)
    t_check(ok_sn0)
    t_check(ok_sn1)
    ffi.lml_img_init(full_im, 16, 16, 3, 2, 0)
    ffi.lml_img_init(tile0, 8, 16, 3, 2, 0)
    ffi.lml_img_init(tile1, 8, 16, 3, 2, 0)
    var y: i32 = 0
    while !(y >= 16) {
        var x: i32 = 0
        while !(x >= 16) {
            let vr: f32 = x as f32 / 16.0 as f32
            let vg: f32 = y as f32 / 16.0 as f32
            let vb: f32 = vr + vg
            ffi.lml_img_set_channel(full_im, x, y, 0, vr)
            ffi.lml_img_set_channel(full_im, x, y, 1, vg)
            ffi.lml_img_set_channel(full_im, x, y, 2, vb)
            if x < 8 {
                ffi.lml_img_set_channel(tile0, x, y, 0, vr)
                ffi.lml_img_set_channel(tile0, x, y, 1, vg)
                ffi.lml_img_set_channel(tile0, x, y, 2, vb)
            } else {
                let xm8: i32 = x - 8
                ffi.lml_img_set_channel(tile1, xm8, y, 0, vr)
                ffi.lml_img_set_channel(tile1, xm8, y, 1, vg)
                ffi.lml_img_set_channel(tile1, xm8, y, 2, vb)
            }
            let x1: i32 = x + 1
            x = x1
        }
        let y1: i32 = y + 1
        y = y1
    }
    mem.fill(m0, 0, layout.IMG_META_SIZE)
    mem.fill(m1, 0, layout.IMG_META_SIZE)
    mem.store_i32(m0 + layout.IMG_META_HAS_FULL_RES, 1)
    mem.store_i32(m0 + layout.IMG_META_FULL_W, 16)
    mem.store_i32(m0 + layout.IMG_META_FULL_H, 16)
    mem.store_i32(m0 + layout.IMG_META_HAS_PIXEL_BOUNDS, 1)
    mem.store_i32(m0 + layout.IMG_META_XMIN, 0)
    mem.store_i32(m0 + layout.IMG_META_YMIN, 0)
    mem.store_i32(m0 + layout.IMG_META_XMAX_EXCL, 8)
    mem.store_i32(m0 + layout.IMG_META_YMAX_EXCL, 16)
    mem.store_i32(m1 + layout.IMG_META_HAS_FULL_RES, 1)
    mem.store_i32(m1 + layout.IMG_META_FULL_W, 16)
    mem.store_i32(m1 + layout.IMG_META_FULL_H, 16)
    mem.store_i32(m1 + layout.IMG_META_HAS_PIXEL_BOUNDS, 1)
    mem.store_i32(m1 + layout.IMG_META_XMIN, 8)
    mem.store_i32(m1 + layout.IMG_META_YMIN, 0)
    mem.store_i32(m1 + layout.IMG_META_XMAX_EXCL, 16)
    mem.store_i32(m1 + layout.IMG_META_YMAX_EXCL, 16)
    let wt0: i32 = img_ops.imgtool_write_image_exr_meta(mem.literal("pbrt_imgtool_t_tile0.exr"), tile0, m0)
    let wt1: i32 = img_ops.imgtool_write_image_exr_meta(mem.literal("pbrt_imgtool_t_tile1.exr"), tile1, m1)
    t_check((wt0 & wt1) != 0)
    let v1: usize = av + 8
    let v2: usize = av + 16
    let v3: usize = av + 24
    let v4: usize = av + 32
    let v5: usize = av + 40
    let v6: usize = av + 48
    let v7: usize = av + 56
    let v8: usize = av + 64
    mem.store_usize(av, mem.literal("imgtool"))
    mem.store_usize(v1, mem.literal("assemble"))
    mem.store_usize(v2, mem.literal("--outfile"))
    mem.store_usize(v3, mem.literal("pbrt_imgtool_t_asm.exr"))
    mem.store_usize(v4, mem.literal("pbrt_imgtool_t_tile0.exr"))
    mem.store_usize(v5, mem.literal("pbrt_imgtool_t_tile1.exr"))
    let rc_asm: i32 = cmd_more.imgtool_cmd_assemble(6, av)
    t_check(rc_asm == 0)
    let rd_asm: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_asm.exr"), asm_im)
    t_check(rd_asm != 0)
    let asm_mae: f32 = img_ops.imgtool_image_diff_metric(asm_im, full_im, 0, 0, mx)
    t_check(asm_mae == 0.0 as f32)
    ffi.lml_img_free(asm_im)
    let rc_ae1: i32 = cmd_more.imgtool_cmd_assemble(2, av)
    mem.store_usize(v3, fixtures.s_arg_emp())
    let rc_ae_emp: i32 = cmd_more.imgtool_cmd_assemble(5, av)
    mem.store_usize(v3, mem.literal("pbrt_imgtool_t_asm.exr"))
    mem.store_usize(v4, mem.literal("pbrt_imgtool_t_hdr.hdr"))
    let rc_ae2: i32 = cmd_more.imgtool_cmd_assemble(5, av)
    let ae1_ok: bool = rc_ae1 == 1
    let ae_emp_ok: bool = rc_ae_emp == 1
    let ae2_ok: bool = rc_ae2 == 1
    t_check(ae1_ok)
    t_check(ae_emp_ok)
    t_check(ae2_ok)
    ffi.lml_img_init(sp_a, 32, 32, 3, 2, 0)
    ffi.lml_img_init(sp_b, 32, 32, 3, 2, 0)
    ffi.lml_img_set_channel(sp_a, 5, 5, 0, 0.75 as f32)
    ffi.lml_img_set_channel(sp_b, 5, 5, 1, 0.5 as f32)
    img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_spa.exr"), sp_a, 1)
    img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_spb.exr"), sp_b, 1)
    mem.store_usize(v1, mem.literal("splitn"))
    mem.store_usize(v2, mem.literal("--crop"))
    mem.store_usize(v3, mem.literal("4,4"))
    mem.store_usize(v4, mem.literal("--cropsize"))
    mem.store_usize(v5, mem.literal("8"))
    mem.store_usize(v6, mem.literal("--outfile"))
    mem.store_usize(v7, mem.literal("pbrt_imgtool_t_spout.exr"))
    mem.store_usize(v8, mem.literal("pbrt_imgtool_t_spa.exr"))
    mem.store_usize(av + 72, mem.literal("pbrt_imgtool_t_spb.exr"))
    let rc_sp: i32 = cmd_more.imgtool_cmd_splitn(10, av)
    t_check(rc_sp == 0)
    let rd_spo: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_spout.exr"), sp_out)
    let rd_spc: i32 = image_io.image_read(mem.literal("crops-pbrt_imgtool_t_spout.exr"), sp_cr)
    let b_spo: bool = rd_spo != 0
    let b_spc: bool = rd_spc != 0
    t_check(b_spo)
    t_check(b_spc)
    let cw: i32 = mem.load_i32(sp_cr + layout.PBRT_IMAGE_WIDTH)
    let ch: i32 = mem.load_i32(sp_cr + layout.PBRT_IMAGE_HEIGHT)
    let cw_ok: bool = cw == 42
    let ch_ok: bool = ch == 18
    t_check(cw_ok)
    t_check(ch_ok)
    let cr_r: f32 = ffi.lml_img_get_channel(sp_cr, 6, 6, 0, 1)
    let cr_r_ok: bool = near_f(cr_r, 0.75 as f32, 1e-5 as f32)
    let cr_g: f32 = ffi.lml_img_get_channel(sp_cr, 30, 6, 1, 1)
    let cr_g_ok: bool = near_f(cr_g, 0.5 as f32, 1e-5 as f32)
    t_check(cr_r_ok)
    t_check(cr_g_ok)
    ffi.lml_img_free(sp_out)
    ffi.lml_img_free(sp_cr)
    mem.store_usize(v5, mem.literal("0"))
    let rc_spe: i32 = cmd_more.imgtool_cmd_splitn(10, av)
    mem.store_usize(v5, mem.literal("8"))
    mem.store_usize(v7, fixtures.s_arg_emp())
    let rc_spe_emp: i32 = cmd_more.imgtool_cmd_splitn(10, av)
    mem.store_usize(v7, mem.literal("pbrt_imgtool_t_spout.exr"))
    mem.store_usize(v5, mem.literal("715827883"))
    mem.store_usize(av + 80, mem.literal("--crop"))
    mem.store_usize(av + 88, mem.literal("4,4"))
    mem.store_usize(av + 96, mem.literal("--crop"))
    mem.store_usize(av + 104, mem.literal("4,4"))
    mem.store_usize(av + 112, mem.literal("pbrt_imgtool_t_spa.exr"))
    let rc_sp_ovf: i32 = cmd_more.imgtool_cmd_splitn(15, av)
    mem.store_usize(v3, mem.literal("2147483640,0"))
    mem.store_usize(v5, mem.literal("8"))
    let rc_sp_max: i32 = cmd_more.imgtool_cmd_splitn(10, av)
    let spe_ok: bool = rc_spe == 1
    let spe_emp_ok: bool = rc_spe_emp == 1
    let sp_ovf_ok: bool = rc_sp_ovf == 1
    let sp_max_ok: bool = rc_sp_max == 0
    t_check(spe_ok)
    t_check(spe_emp_ok)
    t_check(sp_ovf_ok)
    t_check(sp_max_ok)
    let ft1: bool = chk_fmt_f32(0.0078125 as f32, mem.literal("0.007812"))
    let ft3: bool = chk_fmt_f32(0.0234375 as f32, mem.literal("0.023438"))
    let ft_nz: bool = chk_fmt_f32(-0.0 as f32, mem.literal("-0.000000"))
    let ft_e20: bool = chk_fmt_f32(1e20 as f32, mem.literal("100000002004087734272.000000"))
    let ft_nan: bool = chk_fmt_f32(mem.f32_from_bits(0x7fc00000), mem.literal("nan"))
    let ft_ninf: bool = chk_fmt_f32(mem.f32_from_bits(0xff800000), mem.literal("-inf"))
    t_check(ft1)
    t_check(ft3)
    t_check(ft_nz)
    t_check(ft_e20)
    t_check(ft_nan)
    t_check(ft_ninf)
    mem.store_usize(v1, mem.literal("noisybit"))
    mem.store_usize(v2, mem.literal("--pixel"))
    mem.store_usize(v3, mem.literal("10,1"))
    mem.store_usize(v4, mem.literal("--width"))
    mem.store_usize(v5, mem.literal("3"))
    mem.store_usize(v6, mem.literal("--n"))
    mem.store_usize(v7, mem.literal("20"))
    mem.store_usize(v8, mem.literal("pbrt_imgtool_t_asm.exr"))
    let rc_nb1: i32 = cmd_more.imgtool_cmd_noisybit(9, av)
    mem.store_usize(v3, mem.literal("8,8"))
    mem.store_usize(v5, mem.literal("4"))
    mem.store_usize(v7, mem.literal("5"))
    let rc_nb2: i32 = cmd_more.imgtool_cmd_noisybit(9, av)
    mem.store_usize(v5, mem.literal("-1"))
    let rc_nb3: i32 = cmd_more.imgtool_cmd_noisybit(9, av)
    mem.store_usize(v3, mem.literal("-2147483640,-2147483640"))
    mem.store_usize(v5, mem.literal("2147483640"))
    mem.store_usize(v7, mem.literal("1"))
    let rc_nb_ovf: i32 = cmd_more.imgtool_cmd_noisybit(9, av)
    mem.store_usize(v2, fixtures.s_arg_emp())
    let rc_nb_emp: i32 = cmd_more.imgtool_cmd_noisybit(3, av)
    mem.store_usize(v2, mem.literal("--bogus"))
    let rc_nb4: i32 = cmd_more.imgtool_cmd_noisybit(3, av)
    let nb1_ok: bool = rc_nb1 == 1
    let nb2_ok: bool = rc_nb2 == 1
    let nb3_ok: bool = rc_nb3 == 1
    let nb_ovf_ok: bool = rc_nb_ovf == 1
    let nb_emp_ok: bool = rc_nb_emp == 1
    let nb4_ok: bool = rc_nb4 == 1
    t_check(nb1_ok)
    t_check(nb2_ok)
    t_check(nb3_ok)
    t_check(nb_ovf_ok)
    t_check(nb_emp_ok)
    t_check(nb4_ok)
    mem.store_usize(v2, mem.literal("--pixel"))
    mem.store_usize(v3, mem.literal("8,8"))
    mem.store_usize(v4, mem.literal("--width"))
    mem.store_usize(v5, mem.literal("0"))
    mem.store_usize(v6, mem.literal("--n"))
    mem.store_usize(v7, mem.literal("1"))
    mem.store_usize(v8, mem.literal("pbrt_imgtool_t_asm.exr"))
    let rc_nb_ok: i32 = cmd_more.imgtool_cmd_noisybit(9, av)
    t_check(rc_nb_ok == 0)
    let mbuf: usize = image_io.read_entire_file(mem.literal("m.csv"), csv_len)
    let mlen: i64 = mem.load_i64(csv_len)
    t_check(mlen > 20)
    if mbuf != 0 {
        ffi.lml_free(mbuf)
    }
    let bbuf: usize = image_io.read_entire_file(mem.literal("b.csv"), csv_len)
    let blen: i64 = mem.load_i64(csv_len)
    t_check(blen > 20)
    if bbuf != 0 {
        ffi.lml_free(bbuf)
    }
    test_unlink(mem.literal("m.csv"))
    test_unlink(mem.literal("b.csv"))
    ffi.lml_img_free(full_im)
    ffi.lml_img_free(tile0)
    ffi.lml_img_free(tile1)
    ffi.lml_img_free(sp_a)
    ffi.lml_img_free(sp_b)
    test_unlink(mem.literal("pbrt_imgtool_t_tile0.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_tile1.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_asm.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_spa.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_spb.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_spout.exr"))
    test_unlink(mem.literal("crops-pbrt_imgtool_t_spout.exr"))
    t_end()
}

fn t_d4_regressions() {
    let im64: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im64b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im3: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let tmp_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ch_avgs: usize = mem.stack(256, 4)
    let mx: usize = mem.stack(4, 4)
    let av: usize = mem.stack(80, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let meta2: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let tmp_cs: usize = mem.stack(layout.RGB_COLOR_SPACE_SIZE, 8)
    let id_m: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let st: usize = mem.stack(layout.AR_HOSEK_SKY_MODEL_STATE_SIZE, 8)
    t_begin(mem.literal("imgtool/d4_security_and_edge_regressions"))
    let v1: usize = av + 8
    let v2: usize = av + 16
    let v3: usize = av + 24
    let v4: usize = av + 32
    let v5: usize = av + 40
    let v6: usize = av + 48
    mem.store_usize(av, mem.literal("imgtool"))
    let ok64: i32 = ffi.lml_img_init(im64, 4, 2, 64, 2, 0)
    let ok64b: i32 = ffi.lml_img_init(im64b, 4, 2, 64, 2, 0)
    let b64_ok: bool = (ok64 & ok64b) != 0
    t_check(b64_ok)
    if b64_ok {
        var y64: i32 = 0
        while !(y64 >= 2) {
            var x64: i32 = 0
            while !(x64 >= 4) {
                var c64: i32 = 0
                loop {
                    let cv: f32 = ffi.fmuladd_f32(c64 as f32, 0.015625 as f32, 0.25 as f32)
                    ffi.lml_img_set_channel(im64, x64, y64, c64, cv)
                    ffi.lml_img_set_channel(im64b, x64, y64, c64, cv)
                    let c64_1: i32 = c64 + 1
                    if !(c64_1 < 64) {
                        break
                    }
                    c64 = c64_1
                }
                let x64_1: i32 = x64 + 1
                x64 = x64_1
            }
            let y64_1: i32 = y64 + 1
            y64 = y64_1
        }
        img_ops.imgtool_image_average(im64, ch_avgs)
        let c63v: f32 = mem.load_f32(ch_avgs + 252)
        let c63_ok: bool = near_f(c63v, 1.234375 as f32, 1e-5 as f32)
        t_check(c63_ok)
        ffi.lml_img_set_channel(im64b, 0, 0, 63, 2.234375 as f32)
        img_ops.imgtool_image_diff_metric(im64b, im64, 0, 0, mx)
        let mx64: f32 = mem.load_f32(mx)
        let mx64_ok: bool = near_f(mx64, 0.125 as f32, 1e-5 as f32)
        t_check(mx64_ok)
        var sc: i32 = 0
        loop {
            ffi.lml_img_set_channel(im64, 1, 1, sc, 100.0 as f32)
            let sc1: i32 = sc + 1
            if !(sc1 < 64) {
                break
            }
            sc = sc1
        }
        let w64_ok: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_64ch.exr"), im64, 0)
        t_check(w64_ok != 0)
        mem.store_usize(v1, mem.literal("makeequiarea"))
        mem.store_usize(v2, mem.literal("--resolution"))
        mem.store_usize(v3, mem.literal("4"))
        mem.store_usize(v4, mem.literal("--outfile"))
        mem.store_usize(v5, mem.literal("pbrt_imgtool_t_64eq.exr"))
        mem.store_usize(v6, mem.literal("pbrt_imgtool_t_64ch.exr"))
        let rc_eq64: i32 = cmd_extra.imgtool_cmd_makeequiarea(7, av)
        t_check(rc_eq64 == 0)
        mem.store_usize(v1, mem.literal("convert"))
        mem.store_usize(v2, mem.literal("--despike"))
        mem.store_usize(v3, mem.literal("10"))
        mem.store_usize(v4, mem.literal("--outfile"))
        mem.store_usize(v5, mem.literal("pbrt_imgtool_t_64ds.exr"))
        mem.store_usize(v6, mem.literal("pbrt_imgtool_t_64ch.exr"))
        let rc_ds64: i32 = cmd_core.imgtool_cmd_convert(7, av, 0)
        t_check(rc_ds64 == 0)
        let rd_ds64: i32 = image_io.image_read(mem.literal("pbrt_imgtool_t_64ds.exr"), tmp_im)
        let br_ds64: bool = rd_ds64 != 0
        t_check(br_ds64)
        if br_ds64 {
            let ds_v63: f32 = ffi.lml_img_get_channel(tmp_im, 1, 1, 63, 1)
            let ds_v63_ok: bool = near_f(ds_v63, 1.234375 as f32, 1e-5 as f32)
            t_check(ds_v63_ok)
            ffi.lml_img_free(tmp_im)
        }
        mem.store_usize(v1, mem.literal("average"))
        mem.store_usize(v2, mem.literal("--outfile"))
        mem.store_usize(v3, mem.literal("pbrt_imgtool_t_64avg.exr"))
        mem.store_usize(v4, mem.literal("pbrt_imgtool_t_64ch.exr"))
        mem.store_usize(v5, mem.literal("pbrt_imgtool_t_64ch.exr"))
        let rc_avg64: i32 = cmd_extra.imgtool_cmd_average(6, av)
        t_check(rc_avg64 == 0)
        mem.store_usize(v1, mem.literal("error"))
        mem.store_usize(v2, mem.literal("--reference"))
        mem.store_usize(v3, mem.literal("pbrt_imgtool_t_64ch.exr"))
        mem.store_usize(v4, mem.literal("--metric"))
        mem.store_usize(v5, mem.literal("MAE"))
        mem.store_usize(v6, mem.literal("pbrt_imgtool_t_64ch.exr"))
        let rc_err64: i32 = cmd_extra.imgtool_cmd_error(7, av)
        t_check(rc_err64 == 0)
        ffi.lml_img_free(im64)
        ffi.lml_img_free(im64b)
        test_unlink(mem.literal("pbrt_imgtool_t_64ch.exr"))
        test_unlink(mem.literal("pbrt_imgtool_t_64eq.exr"))
        test_unlink(mem.literal("pbrt_imgtool_t_64ds.exr"))
        test_unlink(mem.literal("pbrt_imgtool_t_64avg.exr"))
    }
    mem.store_usize(v1, mem.literal("makesky"))
    mem.store_usize(v2, mem.literal("--turbidity"))
    mem.store_usize(v3, mem.literal("nan"))
    mem.store_usize(v4, mem.literal("--outfile"))
    mem.store_usize(v5, mem.literal("pbrt_imgtool_t_sky.exr"))
    let rc_skynan: i32 = cmd_extra.imgtool_cmd_makesky(6, av)
    t_check(rc_skynan == 1)
    skymodel.imgtool_hosek_init(st, mem.f64_from_bits(0x7ff8000000000000), mem.f64_from_bits(0x7ff8000000000000), mem.f64_from_bits(0x7ff8000000000000))
    let hr_nan: f64 = skymodel.imgtool_hosek_solar_radiance(st, 0.5, 1.0, 550.0)
    t_check(hr_nan == hr_nan && 0.0 == 0.0)
    ffi.lml_img_init(im3, 4, 4, 3, 2, 0)
    ffi.lml_img_set_channel(im3, 0, 0, 0, 0.5 as f32)
    ffi.lml_img_set_channel(im3, 0, 0, 1, 0.25 as f32)
    ffi.lml_img_set_channel(im3, 0, 0, 2, 0.125 as f32)
    let w3_ok: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_3ch.exr"), im3, 1)
    t_check(w3_ok != 0)
    mem.store_usize(v1, mem.literal("whitebalance"))
    mem.store_usize(v2, mem.literal("--temperature"))
    mem.store_usize(v3, mem.literal("inf"))
    mem.store_usize(v4, mem.literal("--outfile"))
    mem.store_usize(v5, mem.literal("pbrt_imgtool_t_wb.exr"))
    mem.store_usize(v6, mem.literal("pbrt_imgtool_t_3ch.exr"))
    let rc_wbinf: i32 = cmd_extra.imgtool_cmd_whitebalance(7, av)
    mem.store_usize(v3, mem.literal("nan"))
    let rc_wbnan: i32 = cmd_extra.imgtool_cmd_whitebalance(7, av)
    let wbi_ok: bool = rc_wbinf == 1
    let wbn_ok: bool = rc_wbnan == 1
    t_check(wbi_ok)
    t_check(wbn_ok)
    mem.store_usize(v1, mem.literal("makeemitters"))
    mem.store_usize(v2, mem.literal("--downsample"))
    mem.store_usize(v3, mem.literal("65536"))
    mem.store_usize(v4, mem.literal("pbrt_imgtool_t_3ch.exr"))
    let rc_me65: i32 = cmd_extra.imgtool_cmd_makeemitters(5, av)
    t_check(rc_me65 == 0)
    mem.store_usize(v1, mem.literal("convert"))
    mem.store_usize(v2, mem.literal("--repeatpix"))
    mem.store_usize(v3, mem.literal("1073741825"))
    mem.store_usize(v4, mem.literal("--outfile"))
    mem.store_usize(v5, mem.literal("pbrt_imgtool_t_rep.exr"))
    mem.store_usize(v6, mem.literal("pbrt_imgtool_t_3ch.exr"))
    let rc_rep: i32 = cmd_core.imgtool_cmd_convert(7, av, 0)
    t_check(rc_rep == 1)
    mem.store_usize(v1, mem.literal("cat"))
    mem.store_usize(v2, mem.literal("--csv"))
    let rc_cat0: i32 = cmd_core.imgtool_cmd_cat(3, av)
    t_check(rc_cat0 == 1)
    mem.store_usize(v1, mem.literal("convert"))
    mem.store_usize(v2, mem.literal("--outfile="))
    mem.store_usize(v3, mem.literal("pbrt_imgtool_t_3ch.exr"))
    let rc_outeq: i32 = cmd_core.imgtool_cmd_convert(4, av, 0)
    t_check(rc_outeq == 1)
    let cc_z0: bool = img_ops.imgtool_chroma_close(0.0 as f32, 0.0 as f32)
    let cc_z1: bool = img_ops.imgtool_chroma_close(1e-5 as f32, 0.0 as f32)
    let cc_z2: bool = img_ops.imgtool_chroma_close(0.0625 as f32, 0.0 as f32)
    let cc_z2_f: bool = !cc_z2
    t_check(cc_z0)
    t_check(cc_z1)
    t_check(cc_z2_f)
    mem.fill(meta, 0, layout.IMG_META_SIZE)
    mem.store_i32(meta + layout.IMG_META_CS_ID, 5)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA, 0.64 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 4, 0.33 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 8, 0.21 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 12, 0.71 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 16, 0.15 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 20, 0.06 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 24, 0.3127 as f32)
    mem.store_f32(meta + layout.IMG_META_CUSTOM_CHROMA + 28, 0.329 as f32)
    let c5_cs: usize = img_ops.imgtool_meta_to_colorspace(meta, tmp_cs)
    t_check(c5_cs == tmp_cs)
    linalg_shims.mat3_mul(c5_cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, c5_cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, id_m)
    let id0: f32 = mem.load_f32(id_m)
    let id1: f32 = mem.load_f32(id_m + 4)
    let id0_ok: bool = near_f(id0, 1.0 as f32, 0.0001 as f32)
    let id1_ok: bool = near_f(id1, 0.0 as f32, 0.0001 as f32)
    t_check(id0_ok)
    t_check(id1_ok)
    let wc5: i32 = img_ops.imgtool_write_image_exr_meta(mem.literal("pbrt_imgtool_t_c5.exr"), im3, meta)
    t_check(wc5 != 0)
    img_ops.imgtool_peek_metadata(mem.literal("pbrt_imgtool_t_c5.exr"), meta2)
    let m2_cs: i32 = mem.load_i32(meta2 + layout.IMG_META_CS_ID)
    t_check(m2_cs == 5)
    let wz_ok: i32 = image_io.write_entire_file(mem.literal("pbrt_imgtool_t_zattr.exr"), fixtures.zattr_exr(), 16)
    t_check(wz_ok != 0)
    img_ops.imgtool_peek_metadata(mem.literal("pbrt_imgtool_t_zattr.exr"), meta2)
    ffi.lml_img_free(im3)
    test_unlink(mem.literal("pbrt_imgtool_t_3ch.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_sky.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_wb.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_rep.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_c5.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_zattr.exr"))
    t_end()
}

fn t_iss54_regressions() {
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let av: usize = mem.stack(80, 8)
    t_begin(mem.literal("imgtool/iss54_cli_regressions"))
    let v1: usize = av + 8
    let v2: usize = av + 16
    let v3: usize = av + 24
    let v4: usize = av + 32
    let v5: usize = av + 40
    let v6: usize = av + 48
    let v7: usize = av + 56
    mem.store_usize(av, mem.literal("imgtool"))
    ffi.lml_img_init(im, 20, 12, 3, 2, 0)
    let w20: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_i54.exr"), im, 0)
    ffi.lml_img_free(im)
    t_check(w20 != 0)
    mem.store_usize(v1, mem.literal("convert"))
    mem.store_usize(v2, mem.literal("--crop"))
    mem.store_usize(v3, mem.literal("3,15,2,8"))
    mem.store_usize(v4, mem.literal("--flipy"))
    mem.store_usize(v5, mem.literal("--outfile"))
    mem.store_usize(v6, mem.literal("pbrt_imgtool_t_fcrop.exr"))
    mem.store_usize(v7, mem.literal("pbrt_imgtool_t_i54.exr"))
    let rc_fc: i32 = cmd_core.imgtool_cmd_convert(8, av, 0)
    t_check(rc_fc == 0)
    img_ops.imgtool_peek_metadata(mem.literal("pbrt_imgtool_t_fcrop.exr"), meta)
    let hpb: i32 = mem.load_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS)
    let px0: i32 = mem.load_i32(meta + layout.IMG_META_XMIN)
    let py0: i32 = mem.load_i32(meta + layout.IMG_META_YMIN)
    let px1: i32 = mem.load_i32(meta + layout.IMG_META_XMAX_EXCL)
    let py1: i32 = mem.load_i32(meta + layout.IMG_META_YMAX_EXCL)
    let b_hpb: bool = hpb != 0
    let b_x0: bool = px0 == 3
    let b_y0: bool = py0 == 4
    let b_x1: bool = px1 == 15
    let b_y1: bool = py1 == 10
    t_check(b_hpb)
    t_check(b_x0)
    t_check(b_y0)
    t_check(b_x1)
    t_check(b_y1)
    ffi.lml_img_init(im, 5, 4, 3, 2, 0)
    ffi.lml_img_set_channel(im, 0, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(im, 0, 0, 1, 2.0 as f32)
    ffi.lml_img_set_channel(im, 0, 0, 2, 3.0 as f32)
    let w54: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_me54.exr"), im, 0)
    ffi.lml_img_free(im)
    t_check(w54 != 0)
    mem.store_usize(v1, mem.literal("makeemitters"))
    mem.store_usize(v2, mem.literal("--downsample"))
    mem.store_usize(v3, mem.literal("0"))
    mem.store_usize(v4, mem.literal("pbrt_imgtool_t_me54.exr"))
    let rc_me0: i32 = cmd_extra.imgtool_cmd_makeemitters(5, av)
    t_check(rc_me0 == 1)
    mem.store_usize(v3, mem.literal("3"))
    let rc_me3: i32 = cmd_extra.imgtool_cmd_makeemitters(5, av)
    t_check(rc_me3 == 0)
    ffi.lml_img_init(im, 2, 2, 3, 2, 0)
    let wer0: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_erref.exr"), im, 0)
    ffi.lml_img_set_channel(im, 0, 0, 0, 3.0 as f32)
    let wer1: i32 = img_ops.imgtool_write_image_cs(mem.literal("pbrt_imgtool_t_er1.exr"), im, 0)
    ffi.lml_img_free(im)
    let bwer0: bool = wer0 != 0
    let bwer1: bool = wer1 != 0
    t_check(bwer0)
    t_check(bwer1)
    mem.store_usize(v1, mem.literal("error"))
    mem.store_usize(v2, mem.literal("--reference"))
    mem.store_usize(v3, mem.literal("pbrt_imgtool_t_erref.exr"))
    mem.store_usize(v4, mem.literal("--metric"))
    mem.store_usize(v5, mem.literal("MSE"))
    mem.store_usize(v6, mem.literal("pbrt_imgtool_t_er1.exr"))
    let rc_e1: i32 = cmd_extra.imgtool_cmd_error(7, av)
    mem.store_usize(v7, mem.literal("pbrt_imgtool_t_er1.exr"))
    let rc_e2: i32 = cmd_extra.imgtool_cmd_error(8, av)
    let e1_ok: bool = rc_e1 == 0
    let e2_ok: bool = rc_e2 == 0
    t_check(e1_ok)
    t_check(e2_ok)
    test_unlink(mem.literal("pbrt_imgtool_t_i54.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_fcrop.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_me54.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_erref.exr"))
    test_unlink(mem.literal("pbrt_imgtool_t_er1.exr"))
    t_end()
}

// Reuse the same output storage across all four presence masks. The
// reader must clear the previous file's matrices even on an RGB-only read.
fn check_transforms(meta: usize, expected: usize, flags: i32) {
    t_check(mem.load_i32(meta + layout.IMG_META_TRANSFORMS) == flags)
    var i: usize = 0
    while i < 16 {
        let camera = layout.IMG_META_WORLD_TO_CAMERA + i * 4
        let ndc = layout.IMG_META_WORLD_TO_NDC + i * 4
        let a: i32 = if (flags & 1) == 0 { 0 } else { mem.load_i32(expected + camera) }
        let b: i32 = if (flags & 2) == 0 { 0 } else { mem.load_i32(expected + ndc) }
        t_check(mem.load_i32(meta + camera) == a)
        t_check(mem.load_i32(meta + ndc) == b)
        i = i + 1
    }
}

fn t_camera_transforms() {
    t_begin(mem.literal("imgtool/exr_camera_transforms"))
    let path = mem.literal("pbrt_imgtool_transforms.exr")
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let loaded = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let src = mem.stack(layout.IMG_META_SIZE, 8)
    let dst = mem.stack(layout.IMG_META_SIZE, 8)
    mem.fill(src, 0, layout.IMG_META_SIZE)
    mem.fill(dst, 255, layout.IMG_META_SIZE)
    var i: usize = 0
    while i < 16 {
        mem.store_f32(src + layout.IMG_META_WORLD_TO_CAMERA + i * 4, -0.25 * (i as f32))
        mem.store_f32(src + layout.IMG_META_WORLD_TO_NDC + i * 4, 3.125 + (i as f32))
        i = i + 1
    }
    if ffi.lml_img_init(image, 2, 1, 3, 2, 0) == 0 {
        t_check(false)
        t_end()
        return
    }
    var flags: i32 = 3
    while flags >= 0 {
        mem.store_i32(src + layout.IMG_META_TRANSFORMS, flags)
        t_check(img_ops.imgtool_write_image_exr_meta(path, image, src) != 0)
        if img_ops.imgtool_read_image_meta(path, loaded, dst) != 0 {
            check_transforms(dst, src, flags)
            ffi.lml_img_free(loaded)
        } else {
            t_check(false)
        }
        mem.fill(dst, 255, layout.IMG_META_SIZE)
        img_ops.imgtool_peek_metadata(path, dst)
        check_transforms(dst, src, flags)
        flags = flags - 1
    }
    ffi.lml_img_free(image)
    test_unlink(path)
    t_end()
}

pub fn entry() -> i32 {
    ffi.lml_fs_mkdir_p(mem.literal("build/test_tmp"), 493)
    spectrum.colorspace_init_std(0, 0, 0, 0)
    ffi.lml_parallel_init(0)
    image_io.ensure_io_hooks()
    ffi.lml_test_reset()
    t_flip()
    t_metrics()
    t_sky_ea()
    t_white_balance()
    t_ops()
    t_edge_cases()
    t_hdr()
    t_camera_transforms()
    t_more_cmds()
    t_d4_regressions()
    t_iss54_regressions()
    let rc: i32 = ffi.lml_test_finish()
    ffi.lml_parallel_cleanup()
    return rc
}
