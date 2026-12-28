use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.display
use formats.image
use formats.image_io
use integrators.ao_simple
use integrators.bdpt
use integrators.mlt
use integrators.path
use integrators.sppm
use integrators.volpath
use integrators.wavefront
use numeric.float_bits
use numeric.lanes as vec
use render.film_camera
use runtime.args_log
use runtime.stats
use scene.format_upgrade
use scene.parser
use scene.scene
use std.native as mem
use tables.rgb2spec_init

fn parse_i64_strict(s: usize, out: usize) -> i32 {
    let endp: usize = mem.stack(8, 8)
    if s == 0 {
        return 0
    }
    let c0: u8 = mem.load_u8(s)
    if c0 == 0 {
        return 0
    }
    mem.store_usize(endp, 0)
    let ok_value: i32 = ffi.lml_parse_i64(s, endp, out)
    if ok_value == 0 {
        return 0
    }
    let ep: usize = mem.load_usize(endp)
    if ep == 0 {
        return 0
    }
    let ec: u8 = mem.load_u8(ep)
    return (ec == 0) as i32
}

fn parse_f32_strict(s: usize, out: usize) -> i32 {
    let endp: usize = mem.stack(8, 8)
    if s == 0 {
        return 0
    }
    let c0: u8 = mem.load_u8(s)
    if c0 == 0 {
        return 0
    }
    mem.store_usize(endp, 0)
    let ok_value: i32 = ffi.lml_parse_f32(s, endp, out)
    if ok_value == 0 {
        return 0
    }
    let ep: usize = mem.load_usize(endp)
    if ep == 0 {
        return 0
    }
    let ec: u8 = mem.load_u8(ep)
    if ec != 0 {
        return 0
    }
    let v: f32 = mem.load_f32(out)
    let av: f32 = ffi.fabs_f32(v)
    return (av < mem.f32_from_bits(0x7f800000)) as i32
}

fn has_comma(s: usize) -> i32 {
    if s == 0 {
        return 0
    }
    var p: usize = s
    var exit_loop: i32 = 0
    loop {
        let ch: u8 = mem.load_u8(p)
        if ch == 0 {
            exit_loop = 0
            break
        }
        if ch == 44 {
            exit_loop = 1
            break
        }
        let p1: usize = p + 1
        p = p1
    }
    return (exit_loop != 0) as i32
}

fn parse_csv_i64_n(s: usize, out: usize, n: i32) -> i32 {
    let tok: usize = mem.stack(64, 1)
    if s == 0 {
        return 0
    }
    var idx: i32 = 0
    var cur: usize = s
    var is_nul: bool = false
    var exit_item_loop: i32 = 0
    loop {
        var cp: usize = cur
        var len_value: i32 = 0
        var is_c: bool = false
        var exit_copy_loop: i32 = 0
        loop {
            let ch: u8 = mem.load_u8(cp)
            is_nul = ch == 0
            is_c = ch == 44
            if is_nul || is_c {
                exit_copy_loop = 0
                break
            }
            if len_value >= 63 {
                exit_copy_loop = 1
                break
            }
            mem.store_u8(tok + len_value as i64 as usize, ch)
            let cp1: usize = cp + 1
            let len1: i32 = len_value + 1
            cp = cp1
            len_value = len1
        }
        if exit_copy_loop != 0 {
            exit_item_loop = 0
            break
        }
        mem.store_u8(tok + len_value as i64 as usize, 0)
        let ok_value: i32 = parse_i64_strict(tok, out + idx as i64 as usize * 8)
        if ok_value == 0 {
            exit_item_loop = 0
            break
        }
        let idx1: i32 = idx + 1
        if idx1 >= n {
            exit_item_loop = 1
            break
        }
        if !is_c {
            exit_item_loop = 0
            break
        }
        let cur_next: usize = cp + 1
        idx = idx1
        cur = cur_next
    }
    return if exit_item_loop == 0 { 0 } else { is_nul as i32 }
}

fn parse_csv_f32_n(s: usize, out: usize, n: i32) -> i32 {
    let tok: usize = mem.stack(64, 1)
    if s == 0 {
        return 0
    }
    var idx: i32 = 0
    var cur: usize = s
    var is_nul: bool = false
    var exit_item_loop: i32 = 0
    loop {
        var cp: usize = cur
        var len_value: i32 = 0
        var is_c: bool = false
        var exit_copy_loop: i32 = 0
        loop {
            let ch: u8 = mem.load_u8(cp)
            is_nul = ch == 0
            is_c = ch == 44
            if is_nul || is_c {
                exit_copy_loop = 0
                break
            }
            if len_value >= 63 {
                exit_copy_loop = 1
                break
            }
            mem.store_u8(tok + len_value as i64 as usize, ch)
            let cp1: usize = cp + 1
            let len1: i32 = len_value + 1
            cp = cp1
            len_value = len1
        }
        if exit_copy_loop != 0 {
            exit_item_loop = 0
            break
        }
        mem.store_u8(tok + len_value as i64 as usize, 0)
        let ok_value: i32 = parse_f32_strict(tok, out + idx as i64 as usize * 4)
        if ok_value == 0 {
            exit_item_loop = 0
            break
        }
        let idx1: i32 = idx + 1
        if idx1 >= n {
            exit_item_loop = 1
            break
        }
        if !is_c {
            exit_item_loop = 0
            break
        }
        let cur_next: usize = cp + 1
        idx = idx1
        cur = cur_next
    }
    return if exit_item_loop == 0 { 0 } else { is_nul as i32 }
}

fn usage() -> usize {
    return mem.literal("usage: pbrt [--nthreads <n>] [--spp <n>] [--outfile <file>] [--pixel <x,y>] [--pixelbounds <...>] [--cropwindow <...>] [--quick] [--quiet] [--stats] [--render-coord-sys <camera|cameraworld|world>] [--seed <n>] [--wavefront] [--compact-meshes|--no-compact-meshes] [--disable-pixel-jitter] [--disable-wavelength-jitter] [--disable-texture-filtering] [--disable-image-textures] [--displacement-edge-scale <s>] [--force-diffuse] [--display-server <h:p>] [--format|--upgrade|--toply] <scene>\n")
}

// Return the '=' or string terminator after a complete option name.
// v4 ignores case and separators in names. For an inline value, its parser
// uses the length of the canonical name as the offset of the '='.
fn render_space_option(arg: usize) -> usize {
    if mem.load_u8(arg) != 45 {
        return 0
    }
    let start = if mem.load_u8(arg + 1) == 45 { arg + 2 } else { arg + 1 }
    let name = mem.literal("rendercoordsys")
    var cursor = start
    var expected = name
    loop {
        let ch = mem.load_u8(cursor)
        if ch == 0 || ch == 61 {
            if mem.load_u8(expected) != 0 {
                return 0
            }
            if ch == 61 && cursor - start != ffi.lml_str_len(mem.literal("render-coord-sys")) as usize {
                return 0
            }
            return cursor
        }
        cursor = cursor + 1
        if ch == 45 || ch == 95 {
            continue
        }
        let lower = if ch >= 65 && ch <= 90 { ch + 32 } else { ch }
        if lower != mem.load_u8(expected) {
            return 0
        }
        expected = expected + 1
    }
}

pub fn entry() -> i32 {
    let scene_2: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let flt_copy: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let n_req: usize = mem.stack(8, 8)
    let spp_req: usize = mem.stack(8, 8)
    let seed_req: usize = mem.stack(8, 8)
    let pb_v: usize = mem.stack(32, 8)
    let cw_v: usize = mem.stack(16, 4)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let disp_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let disp_srv: usize = mem.stack(8, 8)
    let fmt_mode: usize = mem.stack(4, 4)
    let compact: usize = mem.stack(1, 1)
    let dj_pix: usize = mem.stack(4, 4)
    let dj_wav: usize = mem.stack(4, 4)
    let do_fd: usize = mem.stack(4, 4)
    let do_quick: usize = mem.stack(4, 4)
    let des_tmp: usize = mem.stack(4, 4)
    let px_tmp: usize = mem.stack(16, 8)
    mem.store_u8(compact, true as u8)
    mem.store_i32(dj_pix, 0)
    mem.store_i32(dj_wav, 0)
    mem.store_i32(do_fd, 0)
    mem.store_i32(do_quick, 0)
    mem.store_f32(des_tmp, 1.0 as f32)
    mem.fill(px_tmp, 0, 16 as usize)
    mem.store_i64(n_req, 0)
    mem.store_i64(spp_req, -1)
    mem.store_i64(seed_req, -1)
    mem.fill(pb_v, 0, 32 as usize)
    mem.fill(cw_v, 0, 16 as i64 as usize)
    mem.store_usize(disp_srv, 0)
    mem.store_i32(fmt_mode, 0)
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    var i: i32 = 1
    var scene_path: usize = 0
    var render_space_name: usize = 0
    var out_ov: usize = 0
    var use_wf: i32 = 0
    var quiet: i32 = 0
    var show_stats: i32 = 0
    var has_pb: i32 = 0
    var has_cw: i32 = 0
    var exit_arg_loop: i32 = 0
    loop {
        if i >= argc {
            exit_arg_loop = 0
            break
        }
        let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
        let eh1: i32 = ffi.lml_str_eq(arg, mem.literal("--help"))
        let eh2: i32 = ffi.lml_str_eq(arg, mem.literal("-h"))
        if (eh1 | eh2) != 0 {
            exit_arg_loop = 1
            break
        }
        let ev: i32 = ffi.lml_str_eq(arg, mem.literal("--version"))
        if ev != 0 {
            exit_arg_loop = 2
            break
        }
        let ip1: i32 = i + 1
        let has1: bool = ip1 < argc
        let space_arg = render_space_option(arg)
        if space_arg != 0 {
            if mem.load_u8(space_arg) == 61 {
                render_space_name = space_arg + 1
                i = ip1
            } else if has1 {
                render_space_name = mem.load_usize(argv + ip1 as usize * 8)
                i = ip1 + 1
            } else {
                args_log.err_value(mem.literal("pbrt: missing value after --render-coord-sys argument\n"))
                return 1
            }
            if mem.load_u8(render_space_name) == 0 {
                args_log.err_value(mem.literal("pbrt: invalid empty value for --render-coord-sys argument\n"))
                return 1
            }
            continue
        }
        let ent: i32 = ffi.lml_str_eq(arg, mem.literal("--nthreads"))
        var i_n: i32 = 0
        var sp_n: usize = 0
        var ov_n: usize = 0
        var wf_n: i32 = 0
        var qt_n: i32 = 0
        var st_n: i32 = 0
        var hpb_n: i32 = 0
        var hcw_n: i32 = 0
        if ent != 0 {
            if !has1 {
                exit_arg_loop = 3
                break
            }
            let vs_nt: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
            let ok_nt: i32 = parse_i64_strict(vs_nt, n_req)
            if ok_nt == 0 {
                exit_arg_loop = 3
                break
            }
            let nt_v: i64 = mem.load_i64(n_req)
            let nt_lo: bool = nt_v >= 0
            if !(nt_lo && (nt_v <= 1024)) {
                exit_arg_loop = 3
                break
            }
            let i_nt: i32 = i + 2
            i_n = i_nt
            sp_n = scene_path
            ov_n = out_ov
            wf_n = use_wf
            qt_n = quiet
            st_n = show_stats
            hpb_n = has_pb
            hcw_n = has_cw
        } else {
            let espp: i32 = ffi.lml_str_eq(arg, mem.literal("--spp"))
            if espp != 0 {
                if !has1 {
                    exit_arg_loop = 3
                    break
                }
                let vs_sp: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                let ok_sp: i32 = parse_i64_strict(vs_sp, spp_req)
                if ok_sp == 0 {
                    exit_arg_loop = 3
                    break
                }
                let sp_v: i64 = mem.load_i64(spp_req)
                let sp_lo: bool = sp_v >= 1
                if !(sp_lo && (sp_v <= 2147483647)) {
                    exit_arg_loop = 3
                    break
                }
                let i_sp: i32 = i + 2
                i_n = i_sp
                sp_n = scene_path
                ov_n = out_ov
                wf_n = use_wf
                qt_n = quiet
                st_n = show_stats
                hpb_n = has_pb
                hcw_n = has_cw
            } else {
                let eout: i32 = ffi.lml_str_eq(arg, mem.literal("--outfile"))
                if eout != 0 {
                    if !has1 {
                        exit_arg_loop = 3
                        break
                    }
                    let vs_o: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                    let i_o: i32 = i + 2
                    i_n = i_o
                    sp_n = scene_path
                    ov_n = vs_o
                    wf_n = use_wf
                    qt_n = quiet
                    st_n = show_stats
                    hpb_n = has_pb
                    hcw_n = has_cw
                } else {
                    let esd: i32 = ffi.lml_str_eq(arg, mem.literal("--seed"))
                    if esd != 0 {
                        if !has1 {
                            exit_arg_loop = 3
                            break
                        }
                        let vs_sd: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                        let ok_sd: i32 = parse_i64_strict(vs_sd, seed_req)
                        if ok_sd == 0 {
                            exit_arg_loop = 3
                            break
                        }
                        let sd_v: i64 = mem.load_i64(seed_req)
                        let sd_lo: bool = sd_v >= 0
                        if !(sd_lo && (sd_v <= 2147483647)) {
                            exit_arg_loop = 3
                            break
                        }
                        let i_sd: i32 = i + 2
                        i_n = i_sd
                        sp_n = scene_path
                        ov_n = out_ov
                        wf_n = use_wf
                        qt_n = quiet
                        st_n = show_stats
                        hpb_n = has_pb
                        hcw_n = has_cw
                    } else {
                        let ewf: i32 = ffi.lml_str_eq(arg, mem.literal("--wavefront"))
                        if ewf != 0 {
                            let i_wf: i32 = i + 1
                            i_n = i_wf
                            sp_n = scene_path
                            ov_n = out_ov
                            wf_n = 1
                            qt_n = quiet
                            st_n = show_stats
                            hpb_n = has_pb
                            hcw_n = has_cw
                        } else {
                            let ec: i32 = ffi.lml_str_eq(arg, mem.literal("--compact-meshes"))
                            let enc: i32 = ffi.lml_str_eq(arg, mem.literal("--no-compact-meshes"))
                            if (ec | enc) != 0 {
                                mem.store_u8(compact, (ec != 0) as u8)
                                let i_compact: i32 = i + 1
                                i_n = i_compact
                                sp_n = scene_path
                                ov_n = out_ov
                                wf_n = use_wf
                                qt_n = quiet
                                st_n = show_stats
                                hpb_n = has_pb
                                hcw_n = has_cw
                            } else {
                                let eqt: i32 = ffi.lml_str_eq(arg, mem.literal("--quiet"))
                                if eqt != 0 {
                                    let i_qt: i32 = i + 1
                                    i_n = i_qt
                                    sp_n = scene_path
                                    ov_n = out_ov
                                    wf_n = use_wf
                                    qt_n = 1
                                    st_n = show_stats
                                    hpb_n = has_pb
                                    hcw_n = has_cw
                                } else {
                                    let est: i32 = ffi.lml_str_eq(arg, mem.literal("--stats"))
                                    if est != 0 {
                                        let i_st: i32 = i + 1
                                        i_n = i_st
                                        sp_n = scene_path
                                        ov_n = out_ov
                                        wf_n = use_wf
                                        qt_n = quiet
                                        st_n = 1
                                        hpb_n = has_pb
                                        hcw_n = has_cw
                                    } else {
                                        let has4: bool = (i + 4) < argc
                                        let epb: i32 = ffi.lml_str_eq(arg, mem.literal("--pixelbounds"))
                                        if epb != 0 {
                                            if !has1 {
                                                exit_arg_loop = 3
                                                break
                                            }
                                            let vs_pb0: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                                            let pb_hc: i32 = has_comma(vs_pb0)
                                            if pb_hc != 0 {
                                                let pb_cok: i32 = parse_csv_i64_n(vs_pb0, pb_v, 4)
                                                if pb_cok == 0 {
                                                    exit_arg_loop = 3
                                                    break
                                                }
                                                var pcr: i32 = 0
                                                var exit_pb_cr_loop: i32 = 0
                                                loop {
                                                    let pcr_v: i64 = mem.load_i64(pb_v + pcr as i64 as usize * 8)
                                                    let pcr_lo: bool = pcr_v >= -2147483648
                                                    if !(pcr_lo && (pcr_v <= 2147483647)) {
                                                        exit_pb_cr_loop = 0
                                                        break
                                                    }
                                                    let pcr1: i32 = pcr + 1
                                                    if pcr1 < 4 {
                                                        pcr = pcr1
                                                        continue
                                                    }
                                                    exit_pb_cr_loop = 1
                                                    break
                                                }
                                                if exit_pb_cr_loop == 0 {
                                                    exit_arg_loop = 3
                                                    break
                                                }
                                                let i_pb_csv: i32 = i + 2
                                                i_n = i_pb_csv
                                                sp_n = scene_path
                                                ov_n = out_ov
                                                wf_n = use_wf
                                                qt_n = quiet
                                                st_n = show_stats
                                                hpb_n = 1
                                                hcw_n = has_cw
                                            } else {
                                                if !has4 {
                                                    exit_arg_loop = 3
                                                    break
                                                }
                                                var pi: i32 = 0
                                                var exit_pb_loop: i32 = 0
                                                loop {
                                                    let avs: usize = mem.load_usize(argv + (ip1 + pi) as i64 as usize * 8)
                                                    let dp: usize = pb_v + pi as i64 as usize * 8
                                                    let pok: i32 = parse_i64_strict(avs, dp)
                                                    if pok == 0 {
                                                        exit_pb_loop = 0
                                                        break
                                                    }
                                                    let pv_i: i64 = mem.load_i64(dp)
                                                    let pv_lo: bool = pv_i >= -2147483648
                                                    if !(pv_lo && (pv_i <= 2147483647)) {
                                                        exit_pb_loop = 0
                                                        break
                                                    }
                                                    let pi1: i32 = pi + 1
                                                    if pi1 < 4 {
                                                        pi = pi1
                                                        continue
                                                    }
                                                    exit_pb_loop = 1
                                                    break
                                                }
                                                if exit_pb_loop == 0 {
                                                    exit_arg_loop = 3
                                                    break
                                                }
                                                let i_pb: i32 = i + 5
                                                i_n = i_pb
                                                sp_n = scene_path
                                                ov_n = out_ov
                                                wf_n = use_wf
                                                qt_n = quiet
                                                st_n = show_stats
                                                hpb_n = 1
                                                hcw_n = has_cw
                                            }
                                        } else {
                                            let ecw: i32 = ffi.lml_str_eq(arg, mem.literal("--cropwindow"))
                                            if ecw != 0 {
                                                if !has1 {
                                                    exit_arg_loop = 3
                                                    break
                                                }
                                                let vs_cw0: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                                                let cw_hc: i32 = has_comma(vs_cw0)
                                                if cw_hc != 0 {
                                                    let cw_cok: i32 = parse_csv_f32_n(vs_cw0, cw_v, 4)
                                                    if cw_cok == 0 {
                                                        exit_arg_loop = 3
                                                        break
                                                    }
                                                    let i_cw_csv: i32 = i + 2
                                                    i_n = i_cw_csv
                                                    sp_n = scene_path
                                                    ov_n = out_ov
                                                    wf_n = use_wf
                                                    qt_n = quiet
                                                    st_n = show_stats
                                                    hpb_n = has_pb
                                                    hcw_n = 1
                                                } else {
                                                    if !has4 {
                                                        exit_arg_loop = 3
                                                        break
                                                    }
                                                    var ci: i32 = 0
                                                    var exit_cw_loop: i32 = 0
                                                    loop {
                                                        let cavs: usize = mem.load_usize(argv + (ip1 + ci) as i64 as usize * 8)
                                                        let cok: i32 = parse_f32_strict(cavs, cw_v + ci as i64 as usize * 4)
                                                        if cok == 0 {
                                                            exit_cw_loop = 0
                                                            break
                                                        }
                                                        let ci1: i32 = ci + 1
                                                        if ci1 < 4 {
                                                            ci = ci1
                                                            continue
                                                        }
                                                        exit_cw_loop = 1
                                                        break
                                                    }
                                                    if exit_cw_loop == 0 {
                                                        exit_arg_loop = 3
                                                        break
                                                    }
                                                    let i_cw: i32 = i + 5
                                                    i_n = i_cw
                                                    sp_n = scene_path
                                                    ov_n = out_ov
                                                    wf_n = use_wf
                                                    qt_n = quiet
                                                    st_n = show_stats
                                                    hpb_n = has_pb
                                                    hcw_n = 1
                                                }
                                            } else {
                                                let edisp: i32 = ffi.lml_str_eq(arg, mem.literal("--display-server"))
                                                if edisp != 0 {
                                                    if !has1 {
                                                        exit_arg_loop = 3
                                                        break
                                                    }
                                                    let vs_d: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                                                    mem.store_usize(disp_srv, vs_d)
                                                    let i_ds: i32 = i + 2
                                                    i_n = i_ds
                                                    sp_n = scene_path
                                                    ov_n = out_ov
                                                    wf_n = use_wf
                                                    qt_n = quiet
                                                    st_n = show_stats
                                                    hpb_n = has_pb
                                                    hcw_n = has_cw
                                                } else {
                                                    let edjp: i32 = ffi.lml_str_eq(arg, mem.literal("--disable-pixel-jitter"))
                                                    if edjp != 0 {
                                                        mem.store_i32(dj_pix, 1)
                                                        let i_djp: i32 = i + 1
                                                        i_n = i_djp
                                                        sp_n = scene_path
                                                        ov_n = out_ov
                                                        wf_n = use_wf
                                                        qt_n = quiet
                                                        st_n = show_stats
                                                        hpb_n = has_pb
                                                        hcw_n = has_cw
                                                    } else {
                                                        let edjw: i32 = ffi.lml_str_eq(arg, mem.literal("--disable-wavelength-jitter"))
                                                        if edjw != 0 {
                                                            mem.store_i32(dj_wav, 1)
                                                            let i_djw: i32 = i + 1
                                                            i_n = i_djw
                                                            sp_n = scene_path
                                                            ov_n = out_ov
                                                            wf_n = use_wf
                                                            qt_n = quiet
                                                            st_n = show_stats
                                                            hpb_n = has_pb
                                                            hcw_n = has_cw
                                                        } else {
                                                            let edtf: i32 = ffi.lml_str_eq(arg, mem.literal("--disable-texture-filtering"))
                                                            if edtf != 0 {
                                                                image.set_disable_texture_filtering(1)
                                                                let i_dtf: i32 = i + 1
                                                                i_n = i_dtf
                                                                sp_n = scene_path
                                                                ov_n = out_ov
                                                                wf_n = use_wf
                                                                qt_n = quiet
                                                                st_n = show_stats
                                                                hpb_n = has_pb
                                                                hcw_n = has_cw
                                                            } else {
                                                                let edit: i32 = ffi.lml_str_eq(arg, mem.literal("--disable-image-textures"))
                                                                if edit != 0 {
                                                                    image.set_disable_image_textures(1)
                                                                    let i_dit: i32 = i + 1
                                                                    i_n = i_dit
                                                                    sp_n = scene_path
                                                                    ov_n = out_ov
                                                                    wf_n = use_wf
                                                                    qt_n = quiet
                                                                    st_n = show_stats
                                                                    hpb_n = has_pb
                                                                    hcw_n = has_cw
                                                                } else {
                                                                    let efd: i32 = ffi.lml_str_eq(arg, mem.literal("--force-diffuse"))
                                                                    if efd != 0 {
                                                                        mem.store_i32(do_fd, 1)
                                                                        let i_fd: i32 = i + 1
                                                                        i_n = i_fd
                                                                        sp_n = scene_path
                                                                        ov_n = out_ov
                                                                        wf_n = use_wf
                                                                        qt_n = quiet
                                                                        st_n = show_stats
                                                                        hpb_n = has_pb
                                                                        hcw_n = has_cw
                                                                    } else {
                                                                        let eqk: i32 = ffi.lml_str_eq(arg, mem.literal("--quick"))
                                                                        if eqk != 0 {
                                                                            mem.store_i32(do_quick, 1)
                                                                            parser.set_quick_render(1)
                                                                            let i_qk: i32 = i + 1
                                                                            i_n = i_qk
                                                                            sp_n = scene_path
                                                                            ov_n = out_ov
                                                                            wf_n = use_wf
                                                                            qt_n = quiet
                                                                            st_n = show_stats
                                                                            hpb_n = has_pb
                                                                            hcw_n = has_cw
                                                                        } else {
                                                                            let edes: i32 = ffi.lml_str_eq(arg, mem.literal("--displacement-edge-scale"))
                                                                            if edes != 0 {
                                                                                if !has1 {
                                                                                    exit_arg_loop = 3
                                                                                    break
                                                                                }
                                                                                let vs_des: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                                                                                let ok_des: i32 = parse_f32_strict(vs_des, des_tmp)
                                                                                if ok_des == 0 {
                                                                                    exit_arg_loop = 3
                                                                                    break
                                                                                }
                                                                                let des_v: f32 = mem.load_f32(des_tmp)
                                                                                if !(des_v > 0.0 as f32) {
                                                                                    exit_arg_loop = 3
                                                                                    break
                                                                                }
                                                                                parser.set_displacement_edge_scale(des_v)
                                                                                let i_des: i32 = i + 2
                                                                                i_n = i_des
                                                                                sp_n = scene_path
                                                                                ov_n = out_ov
                                                                                wf_n = use_wf
                                                                                qt_n = quiet
                                                                                st_n = show_stats
                                                                                hpb_n = has_pb
                                                                                hcw_n = has_cw
                                                                            } else {
                                                                                let epx: i32 = ffi.lml_str_eq(arg, mem.literal("--pixel"))
                                                                                if epx != 0 {
                                                                                    if !has1 {
                                                                                        exit_arg_loop = 3
                                                                                        break
                                                                                    }
                                                                                    let vs_px: usize = mem.load_usize(argv + ip1 as i64 as usize * 8)
                                                                                    let ok_px: i32 = parse_csv_i64_n(vs_px, px_tmp, 2)
                                                                                    if ok_px == 0 {
                                                                                        exit_arg_loop = 3
                                                                                        break
                                                                                    }
                                                                                    let px_x: i64 = mem.load_i64(px_tmp)
                                                                                    let px_y: i64 = mem.load_i64(px_tmp + 8)
                                                                                    let px_x_lo: bool = px_x >= -2147483648
                                                                                    let px_x_hi: bool = px_x < 2147483647
                                                                                    let px_y_lo: bool = px_y >= -2147483648
                                                                                    let px_y_hi: bool = px_y < 2147483647
                                                                                    let px_ok0: bool = px_x_lo && px_x_hi
                                                                                    if !(px_ok0 && (px_y_lo && px_y_hi)) {
                                                                                        exit_arg_loop = 3
                                                                                        break
                                                                                    }
                                                                                    let px_x1: i64 = px_x + 1
                                                                                    let px_y1: i64 = px_y + 1
                                                                                    mem.store_i64(pb_v, px_x)
                                                                                    mem.store_i64(pb_v + 8, px_x1)
                                                                                    mem.store_i64(pb_v + 16, px_y)
                                                                                    mem.store_i64(pb_v + 24, px_y1)
                                                                                    let i_px: i32 = i + 2
                                                                                    i_n = i_px
                                                                                    sp_n = scene_path
                                                                                    ov_n = out_ov
                                                                                    wf_n = use_wf
                                                                                    qt_n = quiet
                                                                                    st_n = show_stats
                                                                                    hpb_n = 1
                                                                                    hcw_n = has_cw
                                                                                } else {
                                                                                    let efmt: i32 = ffi.lml_str_eq(arg, mem.literal("--format"))
                                                                                    if efmt != 0 {
                                                                                        mem.store_i32(fmt_mode, 1)
                                                                                        let i_fm: i32 = i + 1
                                                                                        i_n = i_fm
                                                                                        sp_n = scene_path
                                                                                        ov_n = out_ov
                                                                                        wf_n = use_wf
                                                                                        qt_n = quiet
                                                                                        st_n = show_stats
                                                                                        hpb_n = has_pb
                                                                                        hcw_n = has_cw
                                                                                    } else {
                                                                                        let eupg: i32 = ffi.lml_str_eq(arg, mem.literal("--upgrade"))
                                                                                        if eupg != 0 {
                                                                                            mem.store_i32(fmt_mode, 2)
                                                                                            let i_up: i32 = i + 1
                                                                                            i_n = i_up
                                                                                            sp_n = scene_path
                                                                                            ov_n = out_ov
                                                                                            wf_n = use_wf
                                                                                            qt_n = quiet
                                                                                            st_n = show_stats
                                                                                            hpb_n = has_pb
                                                                                            hcw_n = has_cw
                                                                                        } else {
                                                                                            let etpl: i32 = ffi.lml_str_eq(arg, mem.literal("--toply"))
                                                                                            if etpl != 0 {
                                                                                                mem.store_i32(fmt_mode, 3)
                                                                                                let i_tp: i32 = i + 1
                                                                                                i_n = i_tp
                                                                                                sp_n = scene_path
                                                                                                ov_n = out_ov
                                                                                                wf_n = use_wf
                                                                                                qt_n = quiet
                                                                                                st_n = show_stats
                                                                                                hpb_n = has_pb
                                                                                                hcw_n = has_cw
                                                                                            } else {
                                                                                                let c0: u8 = mem.load_u8(arg)
                                                                                                if c0 == 45 {
                                                                                                    exit_arg_loop = 3
                                                                                                    break
                                                                                                }
                                                                                                let i_pos: i32 = i + 1
                                                                                                i_n = i_pos
                                                                                                sp_n = arg
                                                                                                ov_n = out_ov
                                                                                                wf_n = use_wf
                                                                                                qt_n = quiet
                                                                                                st_n = show_stats
                                                                                                hpb_n = has_pb
                                                                                                hcw_n = has_cw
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
                        }
                    }
                }
            }
        }
        i = i_n
        scene_path = sp_n
        out_ov = ov_n
        use_wf = wf_n
        quiet = qt_n
        show_stats = st_n
        has_pb = hpb_n
        has_cw = hcw_n
    }
    match exit_arg_loop {
        0 => {
            var render_space = parser.RENDER_CAMERA_WORLD
            if render_space_name != 0 {
                render_space = parser.render_space_for_name(render_space_name)
                if render_space < 0 {
                    args_log.err_value(render_space_name)
                    args_log.err_value(mem.literal(": unknown rendering coordinate system.\n"))
                    return 1
                }
            }
            args_log.set_quiet(quiet)
            let nr64: i64 = mem.load_i64(n_req)
            ffi.lml_parallel_init(nr64 as i32)
            image_io.ensure_io_hooks()
            if scene_path == 0 {
                let actual: i32 = ffi.lml_parallel_num_threads()
                ffi.lml_buf_init(buf)
                ffi.lml_buf_push_cstr(buf, mem.literal("pbrt version 4 (pbrt-minst Zero-CRT)\n"))
                ffi.lml_buf_push_cstr(buf, mem.literal("  worker threads: "))
                ffi.lml_fmt_i64(buf, actual as i64)
                ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
                let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
                let len_value: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
                ffi.lml_stdout_write(data_value, len_value)
                ffi.lml_buf_free(buf)
                ffi.lml_parallel_cleanup()
                return 0
            }
            let fm_v: i32 = mem.load_i32(fmt_mode)
            if fm_v != 0 {
                let fmt_ok: i32 = format_upgrade.scene_format_stdout(scene_path, fm_v)
                ffi.lml_parallel_cleanup()
                if fmt_ok != 0 {
                    return 0
                }
                args_log.err_value(mem.literal("pbrt: failed to read scene file\n"))
                return 1
            }
            rgb2spec_init.colorspace_init_builtins()
            scene.scene_init(scene_2)
            let sd64: i64 = mem.load_i64(seed_req)
            let has_sd: bool = sd64 >= 0
            let default_sd: i32 = if has_sd { sd64 as i32 } else { 0 }
            mem.store_i32(scene_2 + layout.PBRT_SCENE_SEED, default_sd)
            let pok_s: i32 = parser.parse_scene_in_space(scene_path, scene_2, render_space)
            if pok_s == 0 {
                args_log.err_value(mem.literal("pbrt: failed to read scene file\n"))
                scene.scene_free(scene_2)
                ffi.lml_parallel_cleanup()
                return 1
            }
            let sr64: i64 = mem.load_i64(spp_req)
            if sr64 > 0 {
                mem.store_i32(scene_2 + layout.PBRT_SCENE_SPP, sr64 as i32)
                mem.store_i32(scene_2 + layout.PBRT_SCENE_GRID_WIDTH, 0)
            }
            mem.store_i32(scene_2 + layout.PBRT_SCENE_USE_WAVEFRONT, use_wf)
            let djp_v: i32 = mem.load_i32(dj_pix)
            let djw_v: i32 = mem.load_i32(dj_wav)
            let dj_add: i32 = djp_v | (djw_v << 1)
            let sc_djm: usize = scene_2 + layout.PBRT_SCENE_DISABLED_JITTER_MASK
            let old_djm: i32 = mem.load_i32(sc_djm)
            mem.store_i32(sc_djm, old_djm | dj_add)
            let qk_v: i32 = mem.load_i32(do_quick)
            let qk_on: bool = qk_v != 0
            let qk_chk_ik: bool = qk_on && (sr64 <= 0)
            let ik_qk: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_INTEGRATOR_KIND)
            if qk_chk_ik && (ik_qk != 8) {
                mem.store_i32(scene_2 + layout.PBRT_SCENE_SPP, 1)
                mem.store_i32(scene_2 + layout.PBRT_SCENE_GRID_WIDTH, 0)
            }
            var visit_do_fin: bool = false
            if (has_pb | has_cw) != 0 {
                let flm: usize = scene_2 + layout.PBRT_SCENE_FILM
                let fmcp: usize = flm + layout.PBRT_FILM_MAX_COMPONENT
                let ffkp: usize = flm + layout.PBRT_FILM_FLAGS
                let fflt: usize = flm + layout.PBRT_FILM_PIXEL_FILTER
                let fw: i32 = mem.load_i32(flm + layout.PBRT_FILM_WIDTH)
                let fh: i32 = mem.load_i32(flm + layout.PBRT_FILM_HEIGHT)
                let fw_pos: bool = fw > 0
                if fw_pos && (fh > 0) {
                    let fpx_ov: rec.I64FlagResult = vec.smul_with_overflow_i64(fw as i64, fh as i64)
                    if !(fpx_ov.flag || (fpx_ov.value > 268435456)) {
                        let fir_p: usize = flm + layout.PBRT_FILM_IMAGING_RATIO
                        let fir_save: f32 = mem.load_f32(fir_p)
                        let fmc: f32 = mem.load_f32(fmcp)
                        let opt_p: usize = flm + layout.PBRT_FILM_OPTIONS
                        let saved_opts: rec.FilmOptions = codec.read_film_options(opt_p)
                        let ffk_save: i32 = mem.load_i32(ffkp)
                        let flt_v: rec.PbrtFilter = codec.read_pbrt_filter(fflt)
                        codec.write_pbrt_filter(flt_copy, flt_v)
                        var rx0_r: i32 = 0
                        var rx1_r: i32 = 0
                        var ry0_r: i32 = 0
                        var ry1_r: i32 = 0
                        if has_pb != 0 {
                            let bx0_64: i64 = mem.load_i64(pb_v)
                            let bx1_64: i64 = mem.load_i64(pb_v + 8)
                            let by0_64: i64 = mem.load_i64(pb_v + 16)
                            let by1_64: i64 = mem.load_i64(pb_v + 24)
                            let bx0_p: i32 = bx0_64 as i32
                            let bx1_p: i32 = bx1_64 as i32
                            let by0_p: i32 = by0_64 as i32
                            let by1_p: i32 = by1_64 as i32
                            rx0_r = bx0_p
                            rx1_r = bx1_p
                            ry0_r = by0_p
                            ry1_r = by1_p
                        } else {
                            let c0f_r: f32 = mem.load_f32(cw_v)
                            let c1f_r: f32 = mem.load_f32(cw_v + 4)
                            let c2f_r: f32 = mem.load_f32(cw_v + 8)
                            let c3f_r: f32 = mem.load_f32(cw_v + 12)
                            let c0f: f32 = float_bits.clampf(c0f_r, 0.0 as f32, 1.0 as f32)
                            let c1f: f32 = float_bits.clampf(c1f_r, 0.0 as f32, 1.0 as f32)
                            let c2f: f32 = float_bits.clampf(c2f_r, 0.0 as f32, 1.0 as f32)
                            let c3f: f32 = float_bits.clampf(c3f_r, 0.0 as f32, 1.0 as f32)
                            let fwf: f32 = fw as f32
                            let fhf: f32 = fh as f32
                            let m0: f32 = c0f * fwf
                            let m1: f32 = c1f * fwf
                            let m2: f32 = c2f * fhf
                            let m3: f32 = c3f * fhf
                            let c0c: f32 = ffi.lml_ceilf(m0)
                            let c1c: f32 = ffi.lml_ceilf(m1)
                            let c2c: f32 = ffi.lml_ceilf(m2)
                            let c3c: f32 = ffi.lml_ceilf(m3)
                            let bx0_c: i32 = c0c as i32
                            let bx1_c: i32 = c1c as i32
                            let by0_c: i32 = c2c as i32
                            let by1_c: i32 = c3c as i32
                            rx0_r = bx0_c
                            rx1_r = bx1_c
                            ry0_r = by0_c
                            ry1_r = by1_c
                        }
                        let rx0_a: i32 = if rx0_r < 0 { 0 } else { rx0_r }
                        let rx0: i32 = if rx0_a > fw { fw } else { rx0_a }
                        let rx1_a: i32 = if rx1_r < 0 { 0 } else { rx1_r }
                        let rx1: i32 = if rx1_a > fw { fw } else { rx1_a }
                        let ry0_a: i32 = if ry0_r < 0 { 0 } else { ry0_r }
                        let ry0: i32 = if ry0_a > fh { fh } else { ry0_a }
                        let ry1_a: i32 = if ry1_r < 0 { 0 } else { ry1_r }
                        let ry1: i32 = if ry1_a > fh { fh } else { ry1_a }
                        let emp_rx: bool = rx0 >= rx1
                        if !(emp_rx || (ry0 >= ry1)) {
                            film_camera.film_free(flm)
                            let fok_r: i32 = film_camera.film_init(flm, fw, fh, rx0, ry0, rx1, ry1, fmc, flt_copy)
                            if fok_r != 0 {
                                mem.store_f32(fir_p, fir_save)
                                codec.write_film_options(opt_p, saved_opts)
                                mem.store_i32(ffkp, ffk_save)
                                visit_do_fin = true
                            }
                        }
                    }
                }
            } else {
                visit_do_fin = true
            }
            if visit_do_fin {
                let fd_v: i32 = mem.load_i32(do_fd)
                if fd_v != 0 {
                    scene.scene_force_diffuse(scene_2)
                }
                let fin_ok: i32 = scene.scene_finalize(scene_2)
                if fin_ok != 0 {
                    let drop_positions: bool = mem.load_u8(compact) != 0
                    if drop_positions {
                        scene.scene_compact_meshes(scene_2)
                    }
                    var wok: i32 = 0
                    if use_wf != 0 {
                        let wok_wf: i32 = wavefront.render_wavefront(scene_2, out_ov)
                        wok = wok_wf
                    } else {
                        let ik: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_INTEGRATOR_KIND)
                        var wok_vp: i32 = 0
                        match ik {
                            1 => {
                                wok_vp = volpath.render_volpath(scene_2, out_ov)
                                wok = wok_vp
                            }
                            3 => {
                                wok_vp = volpath.render_volpath(scene_2, out_ov)
                                wok = wok_vp
                            }
                            2 => {
                                let wok_sp: i32 = ao_simple.render_simplepath(scene_2, out_ov)
                                wok = wok_sp
                            }
                            4 => {
                                let wok_ao: i32 = ao_simple.render_ao(scene_2, out_ov)
                                wok = wok_ao
                            }
                            5 => {
                                let wok_lp: i32 = ao_simple.render_lightpath(scene_2, out_ov)
                                wok = wok_lp
                            }
                            6 => {
                                let wok_rw: i32 = ao_simple.render_randomwalk(scene_2, out_ov)
                                wok = wok_rw
                            }
                            7 => {
                                let wok_bdpt: i32 = bdpt.render_bdpt(scene_2, out_ov)
                                wok = wok_bdpt
                            }
                            8 => {
                                let wok_mlt: i32 = mlt.render_mlt(scene_2, out_ov)
                                wok = wok_mlt
                            }
                            9 => {
                                let sf_flags: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_FLAGS)
                                if (sf_flags & 7) == 2 {
                                    args_log.err_value(mem.literal("pbrt: SPPM does not support spectral film\n"))
                                    scene.scene_free(scene_2)
                                    ffi.lml_parallel_cleanup()
                                    return 1
                                }
                                let wok_sppm: i32 = sppm.render_sppm(scene_2, out_ov)
                                wok = wok_sppm
                            }
                            _ => {
                                let wok_p: i32 = path.render_path(scene_2, out_ov)
                                wok = wok_p
                            }
                        }
                    }
                    let ok_w: bool = wok != 0
                    let ds_p: usize = mem.load_usize(disp_srv)
                    if ok_w && (ds_p != 0) {
                        let dok: i32 = film_camera.film_to_image(scene_2 + layout.PBRT_SCENE_FILM, 1.0 as f32, disp_img)
                        if dok != 0 {
                            let sc_of: usize = mem.load_usize(scene_2 + layout.PBRT_SCENE_OUTPUT_FILENAME)
                            let has_ov_t: bool = out_ov != 0
                            let t0: usize = if sc_of != 0 { sc_of } else { mem.literal("pbrt") }
                            let dtitle: usize = if has_ov_t { out_ov } else { t0 }
                            display.display_send_image(ds_p, dtitle, disp_img)
                            ffi.lml_img_free(disp_img)
                        }
                    }
                    if show_stats != 0 {
                        let compact_msg: usize = if drop_positions { mem.literal("Mesh compaction option: on\n") } else { mem.literal("Mesh compaction option: off\n") }
                        args_log.out(compact_msg)
                        let nm_v: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_N_MESHES)
                        let nmat_v: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_N_MATERIALS)
                        let nlt_v: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_N_LIGHTS)
                        let nsh_v: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_N_SHAPES)
                        let s_m: i32 = stats.stat_register(mem.literal("Scene/Meshes"), 0)
                        let s_l: i32 = stats.stat_register(mem.literal("Scene/Lights"), 0)
                        let s_mt: i32 = stats.stat_register(mem.literal("Scene/Materials"), 0)
                        let s_sh: i32 = stats.stat_register(mem.literal("Scene/Shapes"), 0)
                        stats.stat_add(s_m, nm_v as i64)
                        stats.stat_add(s_l, nlt_v as i64)
                        stats.stat_add(s_mt, nmat_v as i64)
                        stats.stat_add(s_sh, nsh_v as i64)
                        stats.stat_print()
                    }
                    ffi.lml_parallel_cleanup()
                    if ok_w {
                        return 0
                    }
                    args_log.err_value(mem.literal("pbrt: failed to write output image\n"))
                    return 1
                }
            }
            args_log.err_value(mem.literal("pbrt: failed to initialize film/bvh\n"))
            scene.scene_free(scene_2)
            ffi.lml_parallel_cleanup()
            return 1
        }
        1 => {
            args_log.out(mem.literal("pbrt version 4 (pbrt-minst Zero-CRT)\n"))
            args_log.out(usage())
            return 0
        }
        2 => {
            args_log.out(mem.literal("pbrt version 4 (pbrt-minst Zero-CRT)\n"))
            return 0
        }
        _ => {
            args_log.err_value(mem.literal("pbrt: invalid or missing flags\n"))
            args_log.err_value(usage())
            return 1
        }
    }
}
