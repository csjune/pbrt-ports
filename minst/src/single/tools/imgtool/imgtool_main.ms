use abi.calls as ffi
use formats.image_io
use numeric.spectrum
use runtime.args_log
use std.native as mem
use tables.imgtool_tables
use tools.imgtool.cmd_core
use tools.imgtool.cmd_extra
use tools.imgtool.cmd_more

pub fn entry() -> i32 {
    spectrum.colorspace_init_std(0, 0, 0, 0)
    image_io.ensure_io_hooks()
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    if !(argc < 2) {
        var visit_finish: bool = false
        let cmd: usize = mem.load_usize(argv + 8)
        let is_info: i32 = ffi.lml_str_eq(cmd, mem.literal("info"))
        var rc: i32 = 0
        if is_info != 0 {
            let r_info: i32 = cmd_core.imgtool_cmd_info(argc, argv)
            rc = r_info
            visit_finish = true
        } else {
            let is_diff: i32 = ffi.lml_str_eq(cmd, mem.literal("diff"))
            if is_diff != 0 {
                let r_diff: i32 = cmd_core.imgtool_cmd_diff(argc, argv)
                rc = r_diff
                visit_finish = true
            } else {
                let is_cvt: i32 = ffi.lml_str_eq(cmd, mem.literal("convert"))
                if is_cvt != 0 {
                    let r_cvt: i32 = cmd_core.imgtool_cmd_convert(argc, argv, 0)
                    rc = r_cvt
                    visit_finish = true
                } else {
                    let is_a1: i32 = ffi.lml_str_eq(cmd, mem.literal("acesfilmic"))
                    let is_a2: i32 = ffi.lml_str_eq(cmd, mem.literal("aces-filmic"))
                    if (is_a1 | is_a2) != 0 {
                        let r_aces: i32 = cmd_core.imgtool_cmd_convert(argc, argv, 1)
                        rc = r_aces
                        visit_finish = true
                    } else {
                        let is_bl: i32 = ffi.lml_str_eq(cmd, mem.literal("bloom"))
                        if is_bl != 0 {
                            let r_bl: i32 = cmd_core.imgtool_cmd_bloom(argc, argv)
                            rc = r_bl
                            visit_finish = true
                        } else {
                            let is_cat: i32 = ffi.lml_str_eq(cmd, mem.literal("cat"))
                            if is_cat != 0 {
                                let r_cat: i32 = cmd_core.imgtool_cmd_cat(argc, argv)
                                rc = r_cat
                                visit_finish = true
                            } else {
                                let is_av1: i32 = ffi.lml_str_eq(cmd, mem.literal("average"))
                                let is_av2: i32 = ffi.lml_str_eq(cmd, mem.literal("avg"))
                                if (is_av1 | is_av2) != 0 {
                                    let r_avg: i32 = cmd_extra.imgtool_cmd_average(argc, argv)
                                    rc = r_avg
                                    visit_finish = true
                                } else {
                                    let is_wb: i32 = ffi.lml_str_eq(cmd, mem.literal("whitebalance"))
                                    if is_wb != 0 {
                                        let r_wb: i32 = cmd_extra.imgtool_cmd_whitebalance(argc, argv)
                                        rc = r_wb
                                        visit_finish = true
                                    } else {
                                        let is_eq: i32 = ffi.lml_str_eq(cmd, mem.literal("makeequiarea"))
                                        if is_eq != 0 {
                                            let r_eq: i32 = cmd_extra.imgtool_cmd_makeequiarea(argc, argv)
                                            rc = r_eq
                                            visit_finish = true
                                        } else {
                                            let is_sky: i32 = ffi.lml_str_eq(cmd, mem.literal("makesky"))
                                            if is_sky != 0 {
                                                let r_sky: i32 = cmd_extra.imgtool_cmd_makesky(argc, argv)
                                                rc = r_sky
                                                visit_finish = true
                                            } else {
                                                let is_er: i32 = ffi.lml_str_eq(cmd, mem.literal("error"))
                                                if is_er != 0 {
                                                    let r_er: i32 = cmd_extra.imgtool_cmd_error(argc, argv)
                                                    rc = r_er
                                                    visit_finish = true
                                                } else {
                                                    let is_fc: i32 = ffi.lml_str_eq(cmd, mem.literal("falsecolor"))
                                                    if is_fc != 0 {
                                                        let r_fc: i32 = cmd_extra.imgtool_cmd_falsecolor(argc, argv)
                                                        rc = r_fc
                                                        visit_finish = true
                                                    } else {
                                                        let is_snm: i32 = ffi.lml_str_eq(cmd, mem.literal("scalenormalmap"))
                                                        if is_snm != 0 {
                                                            let r_snm: i32 = cmd_extra.imgtool_cmd_scalenormalmap(argc, argv)
                                                            rc = r_snm
                                                            visit_finish = true
                                                        } else {
                                                            let is_em: i32 = ffi.lml_str_eq(cmd, mem.literal("makeemitters"))
                                                            if is_em != 0 {
                                                                let r_em: i32 = cmd_extra.imgtool_cmd_makeemitters(argc, argv)
                                                                rc = r_em
                                                                visit_finish = true
                                                            } else {
                                                                let is_asm: i32 = ffi.lml_str_eq(cmd, mem.literal("assemble"))
                                                                if is_asm != 0 {
                                                                    let r_asm: i32 = cmd_more.imgtool_cmd_assemble(argc, argv)
                                                                    rc = r_asm
                                                                    visit_finish = true
                                                                } else {
                                                                    let is_spn: i32 = ffi.lml_str_eq(cmd, mem.literal("splitn"))
                                                                    if is_spn != 0 {
                                                                        let r_spn: i32 = cmd_more.imgtool_cmd_splitn(argc, argv)
                                                                        rc = r_spn
                                                                        visit_finish = true
                                                                    } else {
                                                                        let is_nbt: i32 = ffi.lml_str_eq(cmd, mem.literal("noisybit"))
                                                                        if is_nbt != 0 {
                                                                            let r_nbt: i32 = cmd_more.imgtool_cmd_noisybit(argc, argv)
                                                                            rc = r_nbt
                                                                            visit_finish = true
                                                                        } else {
                                                                            let h0: i32 = ffi.lml_str_eq(cmd, mem.literal("help"))
                                                                            let h1: i32 = ffi.lml_str_eq(cmd, mem.literal("-help"))
                                                                            let h2: i32 = ffi.lml_str_eq(cmd, mem.literal("--help"))
                                                                            let h3: i32 = ffi.lml_str_eq(cmd, mem.literal("-h"))
                                                                            let ha: i32 = h0 | h1
                                                                            if !((ha | (h2 | h3)) != 0) {
                                                                                args_log.err_value(mem.literal("imgtool: unknown command \""))
                                                                                args_log.err_value(cmd)
                                                                                args_log.err_value(mem.literal("\".\n"))
                                                                                args_log.err_value(imgtool_tables.s_help_txt())
                                                                                rc = 1
                                                                                visit_finish = true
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
        if visit_finish {
            ffi.lml_parallel_cleanup()
            return rc
        }
    }
    args_log.err_value(imgtool_tables.s_help_txt())
    return 0
}
