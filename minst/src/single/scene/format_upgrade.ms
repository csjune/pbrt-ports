use abi.calls as ffi
use abi.layout
use formats.image
use formats.image_io
use runtime.args_log
use scene.lexer
use scene.scene
use std.native as mem

// Classify known PBRT directives (0 = not a directive, e.g. Inf/NaN/true/false/numbers).
// 1=Material, 2=Film, 3=AreaLightSource, 4=MakeNamedMaterial, 5=1-str-arg directive,
// 6=Texture (3 str args), 7=MediumInterface (2 str args), 8=0-str-arg directive.
fn classify_directive(s: usize) -> i32 {
    let e1: i32 = ffi.lml_str_eq(s, mem.literal("Material"))
    if e1 != 0 {
        return 1
    }
    let e2: i32 = ffi.lml_str_eq(s, mem.literal("Film"))
    if e2 != 0 {
        return 2
    }
    let e3: i32 = ffi.lml_str_eq(s, mem.literal("AreaLightSource"))
    if e3 != 0 {
        return 3
    }
    let e4: i32 = ffi.lml_str_eq(s, mem.literal("MakeNamedMaterial"))
    if e4 != 0 {
        return 4
    }
    let e6: i32 = ffi.lml_str_eq(s, mem.literal("Texture"))
    if e6 != 0 {
        return 6
    }
    let e7: i32 = ffi.lml_str_eq(s, mem.literal("MediumInterface"))
    if e7 != 0 {
        return 7
    }
    let s0: i32 = ffi.lml_str_eq(s, mem.literal("Shape"))
    let s1: i32 = ffi.lml_str_eq(s, mem.literal("LightSource"))
    let s2: i32 = ffi.lml_str_eq(s, mem.literal("Camera"))
    let s3: i32 = ffi.lml_str_eq(s, mem.literal("Sampler"))
    let s4: i32 = ffi.lml_str_eq(s, mem.literal("Integrator"))
    let s5: i32 = ffi.lml_str_eq(s, mem.literal("PixelFilter"))
    let s6: i32 = ffi.lml_str_eq(s, mem.literal("Accelerator"))
    let s7: i32 = ffi.lml_str_eq(s, mem.literal("ColorSpace"))
    let s8: i32 = ffi.lml_str_eq(s, mem.literal("Include"))
    let s9: i32 = ffi.lml_str_eq(s, mem.literal("Import"))
    let s10: i32 = ffi.lml_str_eq(s, mem.literal("NamedMaterial"))
    let s11: i32 = ffi.lml_str_eq(s, mem.literal("MakeNamedMedium"))
    let s12: i32 = ffi.lml_str_eq(s, mem.literal("ObjectBegin"))
    let s13: i32 = ffi.lml_str_eq(s, mem.literal("ObjectInstance"))
    let s14: i32 = ffi.lml_str_eq(s, mem.literal("Attribute"))
    let s15: i32 = ffi.lml_str_eq(s, mem.literal("Option"))
    let s16: i32 = ffi.lml_str_eq(s, mem.literal("CoordinateSystem"))
    let s17: i32 = ffi.lml_str_eq(s, mem.literal("CoordSysTransform"))
    let s18: i32 = ffi.lml_str_eq(s, mem.literal("SurfaceIntegrator"))
    let s19: i32 = ffi.lml_str_eq(s, mem.literal("VolumeIntegrator"))
    let s20: i32 = ffi.lml_str_eq(s, mem.literal("Renderer"))
    let s21: i32 = ffi.lml_str_eq(s, mem.literal("Exterior"))
    let s22: i32 = ffi.lml_str_eq(s, mem.literal("Interior"))
    let o0: i32 = s0 | s1
    let o1: i32 = s2 | s3
    let o2: i32 = s4 | s5
    let o3: i32 = s6 | s7
    let o4: i32 = s8 | s9
    let o5: i32 = s10 | s11
    let o6: i32 = s12 | s13
    let o7: i32 = s14 | s15
    let o8: i32 = s16 | s17
    let o9: i32 = s18 | s19
    let o10: i32 = s20 | s21
    let p0: i32 = o0 | o1
    let p1: i32 = o2 | o3
    let p2: i32 = o4 | o5
    let p3: i32 = o6 | o7
    let p4: i32 = o8 | o9
    let p5: i32 = o10 | s22
    let q0: i32 = p0 | p1
    let q1: i32 = p2 | p3
    let q2: i32 = p4 | p5
    if ((q0 | q1) | q2) != 0 {
        return 5
    }
    let z0: i32 = ffi.lml_str_eq(s, mem.literal("AttributeBegin"))
    let z1: i32 = ffi.lml_str_eq(s, mem.literal("AttributeEnd"))
    let z2: i32 = ffi.lml_str_eq(s, mem.literal("TransformBegin"))
    let z3: i32 = ffi.lml_str_eq(s, mem.literal("TransformEnd"))
    let z4: i32 = ffi.lml_str_eq(s, mem.literal("ObjectEnd"))
    let z5: i32 = ffi.lml_str_eq(s, mem.literal("WorldBegin"))
    let z6: i32 = ffi.lml_str_eq(s, mem.literal("WorldEnd"))
    let z7: i32 = ffi.lml_str_eq(s, mem.literal("Identity"))
    let z8: i32 = ffi.lml_str_eq(s, mem.literal("Translate"))
    let z9: i32 = ffi.lml_str_eq(s, mem.literal("Scale"))
    let z10: i32 = ffi.lml_str_eq(s, mem.literal("Rotate"))
    let z11: i32 = ffi.lml_str_eq(s, mem.literal("LookAt"))
    let z12: i32 = ffi.lml_str_eq(s, mem.literal("Transform"))
    let z13: i32 = ffi.lml_str_eq(s, mem.literal("ConcatTransform"))
    let z14: i32 = ffi.lml_str_eq(s, mem.literal("ReverseOrientation"))
    let z15: i32 = ffi.lml_str_eq(s, mem.literal("ActiveTransform"))
    let z16: i32 = ffi.lml_str_eq(s, mem.literal("TransformTimes"))
    let u0: i32 = z0 | z1
    let u1: i32 = z2 | z3
    let u2: i32 = z4 | z5
    let u3: i32 = z6 | z7
    let u4: i32 = z8 | z9
    let u5: i32 = z10 | z11
    let u6: i32 = z12 | z13
    let u7: i32 = z14 | z15
    let v0: i32 = u0 | u1
    let v1: i32 = u2 | u3
    let v2: i32 = u4 | u5
    let v3: i32 = u6 | u7
    let w0: i32 = v0 | v1
    return if ((w0 | (v2 | v3)) | z16) != 0 { 8 } else { 0 }
}

// Contextual v3 -> v4 rewriters
fn map_v3_mat_type(s: usize) -> usize {
    let e1: i32 = ffi.lml_str_eq(s, mem.literal("matte"))
    if e1 != 0 {
        return mem.literal("diffuse")
    }
    let e2: i32 = ffi.lml_str_eq(s, mem.literal("glass"))
    if e2 != 0 {
        return mem.literal("dielectric")
    }
    let e3a: i32 = ffi.lml_str_eq(s, mem.literal("mirror"))
    let e3b: i32 = ffi.lml_str_eq(s, mem.literal("metal"))
    if (e3a | e3b) != 0 {
        return mem.literal("conductor")
    }
    let e4a: i32 = ffi.lml_str_eq(s, mem.literal("plastic"))
    let e4b: i32 = ffi.lml_str_eq(s, mem.literal("uber"))
    let e4c: i32 = ffi.lml_str_eq(s, mem.literal("substrate"))
    if ((e4a | e4b) | e4c) != 0 {
        return mem.literal("coateddiffuse")
    }
    let e5: i32 = ffi.lml_str_eq(s, mem.literal("translucent"))
    return if e5 != 0 { mem.literal("diffusetransmission") } else { s }
}

fn map_v3_film_type(s: usize) -> usize {
    let e: i32 = ffi.lml_str_eq(s, mem.literal("image"))
    let res: usize = if e != 0 { mem.literal("rgb") } else { s }
    return res
}

fn map_v3_area_type(s: usize) -> usize {
    let e: i32 = ffi.lml_str_eq(s, mem.literal("area"))
    let res: usize = if e != 0 { mem.literal("diffuse") } else { s }
    return res
}

fn map_v3_param_key(s: usize) -> usize {
    let e8a: i32 = ffi.lml_str_eq(s, mem.literal("rgb Kd"))
    let e8b: i32 = ffi.lml_str_eq(s, mem.literal("color Kd"))
    if (e8a | e8b) != 0 {
        return mem.literal("rgb reflectance")
    }
    let e9: i32 = ffi.lml_str_eq(s, mem.literal("point P"))
    if e9 != 0 {
        return mem.literal("point3 P")
    }
    let e10: i32 = ffi.lml_str_eq(s, mem.literal("normal N"))
    if e10 != 0 {
        return mem.literal("normal3 N")
    }
    let e11: i32 = ffi.lml_str_eq(s, mem.literal("point from"))
    if e11 != 0 {
        return mem.literal("point3 from")
    }
    let e12: i32 = ffi.lml_str_eq(s, mem.literal("point to"))
    if e12 != 0 {
        return mem.literal("point3 to")
    }
    let e13: i32 = ffi.lml_str_eq(s, mem.literal("float uv"))
    if e13 != 0 {
        return mem.literal("point2 uv")
    }
    let e14: i32 = ffi.lml_str_eq(s, mem.literal("float index"))
    return if e14 != 0 { mem.literal("float eta") } else { s }
}

// Emit quoted string escaping `"` and `\`. Returns 1 on success, 0 on buffer error.
fn push_quoted_escaped(buf: usize, s: usize) -> i32 {
    let q0: i32 = ffi.lml_buf_push_u8(buf, 34)
    if q0 == 0 {
        return 0
    }
    if s != 0 {
        var i: i64 = 0
        var exit_loop: i32 = 0
        loop {
            let ch: u8 = mem.load_u8(s + i as usize)
            if ch == 0 {
                exit_loop = 0
                break
            }
            let is_q: bool = ch == 34
            if is_q || (ch == 92) {
                let rb: i32 = ffi.lml_buf_push_u8(buf, 92)
                if rb == 0 {
                    exit_loop = 1
                    break
                }
            }
            let rc: i32 = ffi.lml_buf_push_u8(buf, ch)
            if rc == 0 {
                exit_loop = 1
                break
            }
            let i1: i64 = i + 1
            i = i1
        }
        if exit_loop != 0 {
            return 0
        }
    }
    let q1: i32 = ffi.lml_buf_push_u8(buf, 34)
    return (q1 != 0) as i32
}

fn push_indent(buf: usize, lvl: i32) -> i32 {
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= lvl {
            exit_loop = 0
            break
        }
        let r: i32 = ffi.lml_buf_push_cstr(buf, mem.literal("  "))
        let ok_value: bool = r != 0
        let i1: i32 = i + 1
        if ok_value {
            i = i1
            continue
        }
        exit_loop = 1
        break
    }
    return (exit_loop == 0) as i32
}

fn type_prefix_for_kind(k: i32) -> usize {
    match k {
        0 => {
            return mem.literal("float ")
        }
        1 => {
            return mem.literal("integer ")
        }
        2 => {
            return mem.literal("bool ")
        }
        3 => {
            return mem.literal("string ")
        }
        4 => {
            return mem.literal("rgb ")
        }
        5 => {
            return mem.literal("point3 ")
        }
        6 => {
            return mem.literal("point2 ")
        }
        7 => {
            return mem.literal("texture ")
        }
        8 => {
            return mem.literal("spectrum ")
        }
        9 => {
            return mem.literal("blackbody ")
        }
        _ => {
            return mem.literal("float ")
        }
    }
}

// Re-emit extra parameters from a trianglemesh param list (skipping P, N, uv, st, indices).
fn emit_extra_params(pl: usize, out_buf: usize) -> i32 {
    let arr: usize = mem.load_usize(pl + layout.PBRT_PARAM_LIST_PARAMS)
    let cnt: i32 = mem.load_i32(pl + layout.PBRT_PARAM_LIST_COUNT)
    if arr == 0 {
        return 1
    }
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= cnt {
            exit_loop = 0
            break
        }
        let p: usize = arr + i as i64 as usize * layout.PBRT_PARAM_SIZE
        let f0: usize = p + layout.PBRT_PARAM_TYPE_KIND
        let f2: usize = p + layout.PBRT_PARAM_COUNT
        let f3: usize = p + layout.PBRT_PARAM_FVALS
        let f4: usize = p + layout.PBRT_PARAM_IVALS
        let f5: usize = p + layout.PBRT_PARAM_SVAL
        let f6: usize = p + layout.PBRT_PARAM_STR2
        let nm: usize = mem.load_usize(p + layout.PBRT_PARAM_NAME)
        if nm != 0 {
            let eP: i32 = ffi.lml_str_eq(nm, mem.literal("P"))
            let eN: i32 = ffi.lml_str_eq(nm, mem.literal("N"))
            let eU: i32 = ffi.lml_str_eq(nm, mem.literal("uv"))
            let eS: i32 = ffi.lml_str_eq(nm, mem.literal("st"))
            let eI: i32 = ffi.lml_str_eq(nm, mem.literal("indices"))
            let o0: i32 = eP | eN
            if !(((o0 | (eU | eS)) | eI) != 0) {
                let tk: i32 = mem.load_i32(f0)
                let vc: i32 = mem.load_i32(f2)
                let fv: usize = mem.load_usize(f3)
                let iv: usize = mem.load_usize(f4)
                let sv: usize = mem.load_usize(f5)
                let s2: usize = mem.load_usize(f6)
                let pfx: usize = type_prefix_for_kind(tk)
                let r0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                let r1: i32 = ffi.lml_buf_push_u8(out_buf, 34)
                let r2: i32 = ffi.lml_buf_push_cstr(out_buf, pfx)
                let r3: i32 = ffi.lml_buf_push_cstr(out_buf, nm)
                let r4: i32 = ffi.lml_buf_push_u8(out_buf, 34)
                let a0: i32 = r0 & r1
                if !(((a0 & (r2 & r3)) & r4) != 0) {
                    exit_loop = 1
                    break
                }
                if sv != 0 {
                    if s2 != 0 {
                        let lb_s: i32 = ffi.lml_buf_push_cstr(out_buf, mem.literal("  "))
                        let lb_s2: i32 = ffi.lml_buf_push_u8(out_buf, 91)
                        let sp_s1: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let q_s1: i32 = push_quoted_escaped(out_buf, sv)
                        let sp_s2: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let q_s2: i32 = push_quoted_escaped(out_buf, s2)
                        let sp_s3: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let rb_s: i32 = ffi.lml_buf_push_u8(out_buf, 93)
                        let sa0: i32 = lb_s & lb_s2
                        let sa1: i32 = sp_s1 & q_s1
                        let sa2: i32 = sp_s2 & q_s2
                        let sa3: i32 = sp_s3 & rb_s
                        let sb0: i32 = sa0 & sa1
                        if !((sb0 & (sa2 & sa3)) != 0) {
                            exit_loop = 1
                            break
                        }
                    } else {
                        let sp1: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let qs1: i32 = push_quoted_escaped(out_buf, sv)
                        if !((sp1 & qs1) != 0) {
                            exit_loop = 1
                            break
                        }
                    }
                } else {
                    let has_iv0: bool = iv != 0
                    let has_vc: bool = vc > 0
                    if has_iv0 && has_vc {
                        let ilb0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let ilb1: i32 = ffi.lml_buf_push_u8(out_buf, 91)
                        if !((ilb0 & ilb1) != 0) {
                            exit_loop = 1
                            break
                        }
                        var ji: i32 = 0
                        var exit_val_i_loop: i32 = 0
                        loop {
                            if ji >= vc {
                                exit_val_i_loop = 0
                                break
                            }
                            let isp: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                            if isp == 0 {
                                exit_val_i_loop = 1
                                break
                            }
                            let iev: i32 = mem.load_i32(iv + ji as i64 as usize * 4)
                            if tk == 2 {
                                let bstr: usize = if iev != 0 { mem.literal("true") } else { mem.literal("false") }
                                let br1: i32 = ffi.lml_buf_push_cstr(out_buf, bstr)
                                if br1 == 0 {
                                    exit_val_i_loop = 1
                                    break
                                }
                            } else {
                                ffi.lml_fmt_i64(out_buf, iev as i64)
                            }
                            let ji1: i32 = ji + 1
                            ji = ji1
                        }
                        if exit_val_i_loop != 0 {
                            exit_loop = 1
                            break
                        }
                        let irb0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let irb1: i32 = ffi.lml_buf_push_u8(out_buf, 93)
                        if !((irb0 & irb1) != 0) {
                            exit_loop = 1
                            break
                        }
                    } else {
                        if (fv != 0) && has_vc {
                            let flb0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                            let flb1: i32 = ffi.lml_buf_push_u8(out_buf, 91)
                            if !((flb0 & flb1) != 0) {
                                exit_loop = 1
                                break
                            }
                            var jf: i32 = 0
                            var exit_val_f_loop: i32 = 0
                            loop {
                                if jf >= vc {
                                    exit_val_f_loop = 0
                                    break
                                }
                                let fsp: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                                if fsp == 0 {
                                    exit_val_f_loop = 1
                                    break
                                }
                                let fev: f32 = mem.load_f32(fv + jf as i64 as usize * 4)
                                ffi.lml_fmt_f32(out_buf, fev, 6)
                                let jf1: i32 = jf + 1
                                jf = jf1
                            }
                            if exit_val_f_loop != 0 {
                                exit_loop = 1
                                break
                            }
                            let frb0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                            let frb1: i32 = ffi.lml_buf_push_u8(out_buf, 93)
                            if !((frb0 & frb1) != 0) {
                                exit_loop = 1
                                break
                            }
                        } else {
                            let eb0: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                            let eb1: i32 = ffi.lml_buf_push_u8(out_buf, 91)
                            let eb2: i32 = ffi.lml_buf_push_u8(out_buf, 93)
                            if !(((eb0 & eb1) & eb2) != 0) {
                                exit_loop = 1
                                break
                            }
                        }
                    }
                }
            }
        }
        let i1: i32 = i + 1
        i = i1
    }
    return (exit_loop == 0) as i32
}

// Convert a parsed trianglemesh parameter list into <dir>/mesh_<idx>.ply and emit
// ` "plymesh" "string filename" "mesh_<idx>.ply"` plus any extra parameters.
fn emit_toply_mesh(dir: usize, previous: i32, preserve_existing: bool, pl: usize, out_buf: usize) -> i32 {
    let mdata: usize = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    let name_bb: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let pcnt_a: usize = mem.stack(4, 4)
    let icnt_a: usize = mem.stack(4, 4)
    let ncnt_a: usize = mem.stack(4, 4)
    let ucnt_a: usize = mem.stack(4, 4)
    let pf: usize = lexer.pl_get_floats(pl, mem.literal("P"), pcnt_a)
    let ii: usize = lexer.pl_get_ints(pl, mem.literal("indices"), icnt_a)
    let pcnt: i32 = mem.load_i32(pcnt_a)
    let icnt: i32 = mem.load_i32(icnt_a)
    let nv: i32 = pcnt / 3
    let nt: i32 = icnt / 3
    let ok_v: bool = nv > 0
    let ok_t: bool = nt > 0
    let ok_pf: bool = pf != 0
    let ok_ii: bool = ii != 0
    let ok0: bool = ok_v && ok_t
    if !(ok0 && (ok_pf && ok_ii)) {
        return 0
    }
    let nt3: i32 = nt * 3
    var vi: i32 = 0
    var exit_val_idx_loop: i32 = 0
    loop {
        if vi >= nt3 {
            exit_val_idx_loop = 0
            break
        }
        let iv: i32 = mem.load_i32(ii + vi as i64 as usize * 4)
        let ge0: bool = iv >= 0
        if !(ge0 && (iv < nv)) {
            exit_val_idx_loop = 1
            break
        }
        let vi1: i32 = vi + 1
        vi = vi1
    }
    if exit_val_idx_loop != 0 {
        return 0
    }
    let nv3: i32 = nv * 3
    let nv2: i32 = nv << 1
    let nf: usize = lexer.pl_get_floats(pl, mem.literal("N"), ncnt_a)
    let ncnt: i32 = mem.load_i32(ncnt_a)
    let n_has: bool = nf != 0
    let n_fin: usize = if n_has && (ncnt >= nv3) { nf } else { 0 }
    let uf0: usize = lexer.pl_get_floats(pl, mem.literal("uv"), ucnt_a)
    var uf: usize = 0
    if uf0 != 0 {
        uf = uf0
    } else {
        let uf_st: usize = lexer.pl_get_floats(pl, mem.literal("st"), ucnt_a)
        uf = uf_st
    }
    let ucnt: i32 = mem.load_i32(ucnt_a)
    let u_has: bool = uf != 0
    let u_fin: usize = if u_has && (ucnt >= nv2) { uf } else { 0 }
    mem.store_i32(mdata + layout.PBRT_TRI_MESH_DATA_N_VERTS, nv)
    mem.store_i32(mdata + layout.PBRT_TRI_MESH_DATA_N_TRIS, nt)
    mem.store_usize(mdata + layout.PBRT_TRI_MESH_DATA_POSITIONS, pf)
    mem.store_usize(mdata + layout.PBRT_TRI_MESH_DATA_NORMALS, n_fin)
    mem.store_usize(mdata + layout.PBRT_TRI_MESH_DATA_UV, u_fin)
    mem.store_usize(mdata + layout.PBRT_TRI_MESH_DATA_INDICES, ii)
    var mesh_idx = previous
    while mesh_idx < 2147483647 {
        mesh_idx = mesh_idx + 1
        ffi.lml_buf_init(name_bb)
        let prefix = ffi.lml_buf_push_cstr(name_bb, mem.literal("mesh_"))
        ffi.lml_fmt_i64(name_bb, mesh_idx as i64)
        let suffix = ffi.lml_buf_push_cstr(name_bb, mem.literal(".ply"))
        let end = ffi.lml_buf_push_u8(name_bb, 0)
        if (prefix & suffix & end) == 0 {
            ffi.lml_buf_free(name_bb)
            return 0
        }
        let name = mem.load_usize(name_bb + layout.LML_BYTE_BUF_DATA)
        let path = scene.path_join_alloc(dir, name)
        if path == 0 {
            ffi.lml_buf_free(name_bb)
            return 0
        }
        if preserve_existing && ffi.lml_fs_exists(path) != 0 {
            ffi.lml_free(path)
            ffi.lml_buf_free(name_bb)
            continue
        }
        let wrote = image.ply_write_binary(path, mdata)
        ffi.lml_free(path)
        let emitted = wrote != 0 && ffi.lml_buf_push_cstr(out_buf, mem.literal(" \"plymesh\" \"string filename\" ")) != 0 && push_quoted_escaped(out_buf, name) != 0 && emit_extra_params(pl, out_buf) != 0
        ffi.lml_buf_free(name_bb)
        return if emitted { mesh_idx } else { 0 }
    }
    return 0
}

// Hold only cross-file state. Each input starts with a new lexer, so the
// final comment or parameter in one file cannot swallow the next file.
type FormatState {
    indent: i32
    first_token: i32
    mesh_count: i32
}

fn append_file(path: usize, mode: i32, scene_dir: usize, out_buf: usize, state: FormatState, multiple: bool) -> FormatState? {
    let flen: usize = mem.stack(8, 8)
    let lex: usize = mem.stack(layout.PBRT_LEX_SIZE, 8)
    let pl: usize = mem.stack(layout.PBRT_PARAM_LIST_SIZE, 8)
    let src = image_io.read_entire_file(path, flen)
    if src != 0 {
        lexer.lex_init(lex, src, mem.load_i64(flen))
        let do_upg = mode == 2
        let do_toply = mode == 3
        var indent = state.indent
        var first_tok = state.first_token
        var in_brack: i32 = 0
        var ply_cnt = state.mesh_count
        var dir_ctx: i32 = 0
        var pos_rem: i32 = 0
        var exp_val: i32 = 0
        var val_mat: i32 = 0
        var exit_tok_loop: i32 = 0
        loop {
            let k: i32 = lexer.lex_peek(lex)
            if k == 0 {
                exit_tok_loop = 0
                break
            }
            let s: usize = lexer.lex_str(lex)
            var indent_n: i32 = 0
            var first_n: i32 = 0
            var brack_n: i32 = 0
            var ply_n: i32 = 0
            var dctx_n: i32 = 0
            var prem_n: i32 = 0
            var eval_n: i32 = 0
            var vmat_n: i32 = 0
            match k {
                1 => {
                    var visit_t_num: bool = false
                    if in_brack <= 0 {
                        let dcls: i32 = classify_directive(s)
                        if dcls != 0 {
                            let is_we: i32 = ffi.lml_str_eq(s, mem.literal("WorldEnd"))
                            if do_upg && (is_we != 0) {
                                lexer.lex_consume(lex)
                                indent_n = indent
                                first_n = first_tok
                                brack_n = in_brack
                                ply_n = ply_cnt
                                dctx_n = 0
                                prem_n = 0
                                eval_n = 0
                                vmat_n = 0
                            } else {
                                let e_ae: i32 = ffi.lml_str_eq(s, mem.literal("AttributeEnd"))
                                let e_te: i32 = ffi.lml_str_eq(s, mem.literal("TransformEnd"))
                                let e_oe: i32 = ffi.lml_str_eq(s, mem.literal("ObjectEnd"))
                                let is_end: bool = ((e_ae | e_te) | e_oe) != 0
                                let ind_m1: i32 = indent - 1
                                let ind_cur: i32 = if is_end && (indent > 0) { ind_m1 } else { indent }
                                let is_d6: bool = dcls == 6
                                let is_d7: bool = dcls == 7
                                let d_prem: i32 = if is_d6 { 3 } else { if is_d7 { 2 } else { if dcls == 8 { 0 } else { 1 } } }
                                if first_tok == 0 {
                                    let nl_r: i32 = ffi.lml_buf_push_u8(out_buf, 10)
                                    if nl_r == 0 {
                                        exit_tok_loop = 1
                                        break
                                    }
                                }
                                let pi_ok: i32 = push_indent(out_buf, ind_cur)
                                let id_r: i32 = ffi.lml_buf_push_cstr(out_buf, s)
                                if !((pi_ok & id_r) != 0) {
                                    exit_tok_loop = 1
                                    break
                                }
                                let e_ab: i32 = ffi.lml_str_eq(s, mem.literal("AttributeBegin"))
                                let e_tb: i32 = ffi.lml_str_eq(s, mem.literal("TransformBegin"))
                                let e_ob: i32 = ffi.lml_str_eq(s, mem.literal("ObjectBegin"))
                                let e_sh: i32 = ffi.lml_str_eq(s, mem.literal("Shape"))
                                let is_beg: bool = ((e_ab | e_tb) | e_ob) != 0
                                let ind_after: i32 = if is_beg { ind_cur + 1 } else { ind_cur }
                                let try_toply: bool = do_toply && (e_sh != 0)
                                lexer.lex_consume(lex)
                                if try_toply {
                                    let nk: i32 = lexer.lex_peek(lex)
                                    if nk == 2 {
                                        let ns: usize = lexer.lex_str(lex)
                                        let is_tm: i32 = ffi.lml_str_eq(ns, mem.literal("trianglemesh"))
                                        if is_tm != 0 {
                                            lexer.lex_consume(lex)
                                            lexer.pl_parse(lex, pl)
                                            let ply_idx1 = emit_toply_mesh(scene_dir, ply_cnt, multiple, pl, out_buf)
                                            lexer.pl_free(pl)
                                            if ply_idx1 == 0 {
                                                exit_tok_loop = 1
                                                break
                                            }
                                            indent_n = ind_after
                                            first_n = 0
                                            brack_n = in_brack
                                            ply_n = ply_idx1
                                            dctx_n = 0
                                            prem_n = 0
                                            eval_n = 0
                                            vmat_n = 0
                                        } else {
                                            indent_n = ind_after
                                            first_n = 0
                                            brack_n = in_brack
                                            ply_n = ply_cnt
                                            dctx_n = dcls
                                            prem_n = d_prem
                                            eval_n = 0
                                            vmat_n = 0
                                        }
                                    } else {
                                        indent_n = ind_after
                                        first_n = 0
                                        brack_n = in_brack
                                        ply_n = ply_cnt
                                        dctx_n = dcls
                                        prem_n = d_prem
                                        eval_n = 0
                                        vmat_n = 0
                                    }
                                } else {
                                    indent_n = ind_after
                                    first_n = 0
                                    brack_n = in_brack
                                    ply_n = ply_cnt
                                    dctx_n = dcls
                                    prem_n = d_prem
                                    eval_n = 0
                                    vmat_n = 0
                                }
                            }
                        } else {
                            visit_t_num = true
                        }
                    } else {
                        visit_t_num = true
                    }
                    if visit_t_num {
                        let sp_n: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                        let nm_r: i32 = ffi.lml_buf_push_cstr(out_buf, s)
                        if !((sp_n & nm_r) != 0) {
                            exit_tok_loop = 1
                            break
                        }
                        let n_inb: bool = in_brack > 0
                        let eval_num: i32 = if n_inb { exp_val } else { 0 }
                        let vmat_num: i32 = if n_inb { val_mat } else { 0 }
                        lexer.lex_consume(lex)
                        indent_n = indent
                        first_n = 0
                        brack_n = in_brack
                        ply_n = ply_cnt
                        dctx_n = dir_ctx
                        prem_n = pos_rem
                        eval_n = eval_num
                        vmat_n = vmat_num
                    }
                }
                2 => {
                    var mapped: usize = 0
                    var prem_s: i32 = 0
                    var eval_s: i32 = 0
                    var vmat_s: i32 = 0
                    if pos_rem > 0 {
                        let prem_dec: i32 = pos_rem - 1
                        if do_upg {
                            let is_c1: bool = dir_ctx == 1
                            let is_c2: bool = dir_ctx == 2
                            let is_c3: bool = dir_ctx == 3
                            if is_c1 {
                                let um: usize = map_v3_mat_type(s)
                                mapped = um
                                prem_s = prem_dec
                                eval_s = 0
                                vmat_s = 0
                            } else {
                                if is_c2 {
                                    let uf: usize = map_v3_film_type(s)
                                    mapped = uf
                                    prem_s = prem_dec
                                    eval_s = 0
                                    vmat_s = 0
                                } else {
                                    if is_c3 {
                                        let ua: usize = map_v3_area_type(s)
                                        mapped = ua
                                        prem_s = prem_dec
                                        eval_s = 0
                                        vmat_s = 0
                                    } else {
                                        mapped = s
                                        prem_s = prem_dec
                                        eval_s = 0
                                        vmat_s = 0
                                    }
                                }
                            }
                        } else {
                            mapped = s
                            prem_s = prem_dec
                            eval_s = 0
                            vmat_s = 0
                        }
                    } else {
                        let in_b0: bool = in_brack <= 0
                        if in_b0 && (exp_val == 0) {
                            let is_mnm: bool = dir_ctx == 4
                            let is_st: i32 = ffi.lml_str_eq(s, mem.literal("string type"))
                            let vmat_k: i32 = (is_mnm && (is_st != 0)) as i32
                            if do_upg {
                                let uk: usize = map_v3_param_key(s)
                                mapped = uk
                                prem_s = 0
                                eval_s = 1
                                vmat_s = vmat_k
                            } else {
                                mapped = s
                                prem_s = 0
                                eval_s = 1
                                vmat_s = vmat_k
                            }
                        } else {
                            let s_inb: bool = in_brack > 0
                            let eval_v: i32 = if s_inb { exp_val } else { 0 }
                            let vmat_v: i32 = if s_inb { val_mat } else { 0 }
                            if do_upg && (val_mat != 0) {
                                let uv: usize = map_v3_mat_type(s)
                                mapped = uv
                                prem_s = 0
                                eval_s = eval_v
                                vmat_s = vmat_v
                            } else {
                                mapped = s
                                prem_s = 0
                                eval_s = eval_v
                                vmat_s = vmat_v
                            }
                        }
                    }
                    let sp_s: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                    let st_r: i32 = push_quoted_escaped(out_buf, mapped)
                    if !((sp_s & st_r) != 0) {
                        exit_tok_loop = 1
                        break
                    }
                    lexer.lex_consume(lex)
                    indent_n = indent
                    first_n = 0
                    brack_n = in_brack
                    ply_n = ply_cnt
                    dctx_n = dir_ctx
                    prem_n = prem_s
                    eval_n = eval_s
                    vmat_n = vmat_s
                }
                3 => {
                    let sp_l: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                    let lb_r: i32 = ffi.lml_buf_push_u8(out_buf, 91)
                    if !((sp_l & lb_r) != 0) {
                        exit_tok_loop = 1
                        break
                    }
                    let br_p1: i32 = in_brack + 1
                    lexer.lex_consume(lex)
                    indent_n = indent
                    first_n = 0
                    brack_n = br_p1
                    ply_n = ply_cnt
                    dctx_n = dir_ctx
                    prem_n = pos_rem
                    eval_n = exp_val
                    vmat_n = val_mat
                }
                4 => {
                    let sp_r: i32 = ffi.lml_buf_push_u8(out_buf, 32)
                    let rb_r: i32 = ffi.lml_buf_push_u8(out_buf, 93)
                    if !((sp_r & rb_r) != 0) {
                        exit_tok_loop = 1
                        break
                    }
                    let br_gt0: bool = in_brack > 0
                    let br_dec: i32 = if br_gt0 { in_brack - 1 } else { 0 }
                    let closed: bool = br_dec == 0
                    let eval_rb: i32 = if closed { 0 } else { exp_val }
                    let vmat_rb: i32 = if closed { 0 } else { val_mat }
                    lexer.lex_consume(lex)
                    indent_n = indent
                    first_n = 0
                    brack_n = br_dec
                    ply_n = ply_cnt
                    dctx_n = dir_ctx
                    prem_n = pos_rem
                    eval_n = eval_rb
                    vmat_n = vmat_rb
                }
                _ => {
                    lexer.lex_consume(lex)
                    indent_n = indent
                    first_n = first_tok
                    brack_n = in_brack
                    ply_n = ply_cnt
                    dctx_n = dir_ctx
                    prem_n = pos_rem
                    eval_n = exp_val
                    vmat_n = val_mat
                }
            }
            indent = indent_n
            first_tok = first_n
            in_brack = brack_n
            ply_cnt = ply_n
            dir_ctx = dctx_n
            pos_rem = prem_n
            exp_val = eval_n
            val_mat = vmat_n
        }
        lexer.lex_free(lex)
        ffi.lml_free(src)
        if exit_tok_loop == 0 {
            return some(FormatState { indent, first_token: first_tok, mesh_count: ply_cnt })
        }
    }
    return none
}

pub fn scene_format_to_buf(path: usize, mode: i32, out_buf: usize) -> i32 {
    return format_files_to_buf([path], mode, out_buf)
}

// Use one header, one output buffer and one mesh sequence. --toply keeps
// the generated PLY files together beside the first source scene.
pub fn format_files_to_buf(paths: [usize], mode: i32, out_buf: usize) -> i32 {
    if len(paths) == 0 {
        return 0
    }
    if mode == 3 && len(paths) > 1 {
        // Detect missing later inputs before writing any mesh files.
        for path in paths {
            let handle = ffi.lml_fs_open(path, 0, 0)
            if handle < 0 {
                args_log.err_value(path)
                args_log.err_value(mem.literal(": unable to open scene input\n"))
                return 0
            }
            ffi.lml_fs_close(handle)
        }
    }
    let directory = scene.path_dirname_alloc(paths[0])
    if directory == 0 {
        return 0
    }
    ffi.lml_buf_init(out_buf)
    let header = if mode == 2 { mem.literal("# Upgraded to pbrt-v4 by pbrt-minst\n\n") } else { mem.literal("# Formatted by pbrt-minst\n\n") }
    var state = FormatState { indent: 0, first_token: 1, mesh_count: 0 }
    var success = ffi.lml_buf_push_cstr(out_buf, header) != 0
    if success {
        for path in paths {
            match append_file(path, mode, directory, out_buf, state, len(paths) > 1) {
                some(next) => { state = next }
                none => {
                    if len(paths) > 1 {
                        args_log.err_value(path)
                        args_log.err_value(mem.literal(": unable to format scene input\n"))
                    }
                    success = false
                    break
                }
            }
        }
    }
    ffi.lml_free(directory)
    if success && ffi.lml_buf_push_u8(out_buf, 10) != 0 {
        return 1
    }
    ffi.lml_buf_free(out_buf)
    return 0
}

pub fn scene_format_stdout(paths: [usize], mode: i32) -> i32 {
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    if format_files_to_buf(paths, mode, buf) == 0 {
        return 0
    }
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len_value: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    ffi.lml_stdout_write(data_value, len_value)
    ffi.lml_buf_free(buf)
    return 1
}
