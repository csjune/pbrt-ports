; lib/scene/format_upgrade.ll -- Scene pretty-printer (`--format`),
; pbrt-v3 -> pbrt-v4 scene upgrader (`--upgrade`), and trianglemesh -> PLY
; converter (`--toply`).

%struct.PbrtLex = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }
%struct.PbrtParam = type { i32, ptr, i32, ptr, ptr, ptr, ptr }
%struct.PbrtParamList = type { ptr, i32, i32 }
%struct.PbrtTriMeshData = type { i32, i32, ptr, ptr, ptr, ptr }
%struct.LmlByteBuf = type { ptr, i32, i32 }

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare ptr @pbrt_path_dirname_alloc(ptr)
declare ptr @pbrt_path_join_alloc(ptr, ptr)
declare i32 @pbrt_ply_write_binary(ptr, ptr)
declare void @lml_free(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_stdout_write(ptr, i32)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f32(ptr, float, i32)
declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare i32 @pbrt_lex_peek(ptr)
declare ptr @pbrt_lex_str(ptr)
declare void @pbrt_lex_consume(ptr)
declare void @pbrt_pl_parse(ptr, ptr)
declare void @pbrt_pl_free(ptr)
declare ptr @pbrt_pl_get_floats(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_ints(ptr, ptr, ptr)

; Directive/keyword strings for formatting, v3->v4 upgrade, and --toply
@d_abeg = private unnamed_addr constant [15 x i8] c"AttributeBegin\00", align 1
@d_aend = private unnamed_addr constant [13 x i8] c"AttributeEnd\00", align 1
@d_tbeg = private unnamed_addr constant [15 x i8] c"TransformBegin\00", align 1
@d_tend = private unnamed_addr constant [13 x i8] c"TransformEnd\00", align 1
@d_obeg = private unnamed_addr constant [12 x i8] c"ObjectBegin\00", align 1
@d_oend = private unnamed_addr constant [10 x i8] c"ObjectEnd\00", align 1
@d_wbeg = private unnamed_addr constant [11 x i8] c"WorldBegin\00", align 1
@d_wend = private unnamed_addr constant [9 x i8] c"WorldEnd\00", align 1
@d_shape = private unnamed_addr constant [6 x i8] c"Shape\00", align 1
@d_mat = private unnamed_addr constant [9 x i8] c"Material\00", align 1
@d_film = private unnamed_addr constant [5 x i8] c"Film\00", align 1
@d_area = private unnamed_addr constant [16 x i8] c"AreaLightSource\00", align 1
@d_mnm = private unnamed_addr constant [18 x i8] c"MakeNamedMaterial\00", align 1
@d_nm = private unnamed_addr constant [14 x i8] c"NamedMaterial\00", align 1
@d_tex = private unnamed_addr constant [8 x i8] c"Texture\00", align 1
@d_miface = private unnamed_addr constant [16 x i8] c"MediumInterface\00", align 1
@d_cam = private unnamed_addr constant [7 x i8] c"Camera\00", align 1
@d_samp = private unnamed_addr constant [8 x i8] c"Sampler\00", align 1
@d_int = private unnamed_addr constant [11 x i8] c"Integrator\00", align 1
@d_pf = private unnamed_addr constant [12 x i8] c"PixelFilter\00", align 1
@d_acc = private unnamed_addr constant [12 x i8] c"Accelerator\00", align 1
@d_cs = private unnamed_addr constant [11 x i8] c"ColorSpace\00", align 1
@d_inc = private unnamed_addr constant [8 x i8] c"Include\00", align 1
@d_imp = private unnamed_addr constant [7 x i8] c"Import\00", align 1
@d_light = private unnamed_addr constant [12 x i8] c"LightSource\00", align 1
@d_mmed = private unnamed_addr constant [16 x i8] c"MakeNamedMedium\00", align 1
@d_oinst = private unnamed_addr constant [15 x i8] c"ObjectInstance\00", align 1
@d_attr = private unnamed_addr constant [10 x i8] c"Attribute\00", align 1
@d_opt = private unnamed_addr constant [7 x i8] c"Option\00", align 1
@d_csys = private unnamed_addr constant [17 x i8] c"CoordinateSystem\00", align 1
@d_csxf = private unnamed_addr constant [18 x i8] c"CoordSysTransform\00", align 1
@d_id = private unnamed_addr constant [9 x i8] c"Identity\00", align 1
@d_tr = private unnamed_addr constant [10 x i8] c"Translate\00", align 1
@d_sc = private unnamed_addr constant [6 x i8] c"Scale\00", align 1
@d_rot = private unnamed_addr constant [7 x i8] c"Rotate\00", align 1
@d_la = private unnamed_addr constant [7 x i8] c"LookAt\00", align 1
@d_xf = private unnamed_addr constant [10 x i8] c"Transform\00", align 1
@d_cxf = private unnamed_addr constant [16 x i8] c"ConcatTransform\00", align 1
@d_rev = private unnamed_addr constant [19 x i8] c"ReverseOrientation\00", align 1
@d_axf = private unnamed_addr constant [16 x i8] c"ActiveTransform\00", align 1
@d_xft = private unnamed_addr constant [15 x i8] c"TransformTimes\00", align 1
@d_sint = private unnamed_addr constant [18 x i8] c"SurfaceIntegrator\00", align 1
@d_vint = private unnamed_addr constant [17 x i8] c"VolumeIntegrator\00", align 1
@d_rend = private unnamed_addr constant [9 x i8] c"Renderer\00", align 1
@d_ext = private unnamed_addr constant [9 x i8] c"Exterior\00", align 1
@d_intr = private unnamed_addr constant [9 x i8] c"Interior\00", align 1

@s_trimesh = private unnamed_addr constant [13 x i8] c"trianglemesh\00", align 1
@s_ply_emit = private unnamed_addr constant [30 x i8] c" \22plymesh\22 \22string filename\22 \00", align 1
@s_mesh_pfx = private unnamed_addr constant [6 x i8] c"mesh_\00", align 1
@s_ply_ext = private unnamed_addr constant [5 x i8] c".ply\00", align 1
@s_str_type = private unnamed_addr constant [12 x i8] c"string type\00", align 1
@k_P_f = private unnamed_addr constant [2 x i8] c"P\00", align 1
@k_N_f = private unnamed_addr constant [2 x i8] c"N\00", align 1
@k_uv_f = private unnamed_addr constant [3 x i8] c"uv\00", align 1
@k_st_f = private unnamed_addr constant [3 x i8] c"st\00", align 1
@k_idx_f = private unnamed_addr constant [8 x i8] c"indices\00", align 1

; Type names for re-emitting extra parameters in --toply
@tn_float = private unnamed_addr constant [7 x i8] c"float \00", align 1
@tn_int = private unnamed_addr constant [9 x i8] c"integer \00", align 1
@tn_bool = private unnamed_addr constant [6 x i8] c"bool \00", align 1
@tn_string = private unnamed_addr constant [8 x i8] c"string \00", align 1
@tn_rgb = private unnamed_addr constant [5 x i8] c"rgb \00", align 1
@tn_point3 = private unnamed_addr constant [8 x i8] c"point3 \00", align 1
@tn_point2 = private unnamed_addr constant [8 x i8] c"point2 \00", align 1
@tn_tex = private unnamed_addr constant [9 x i8] c"texture \00", align 1
@tn_spec = private unnamed_addr constant [10 x i8] c"spectrum \00", align 1
@tn_bb = private unnamed_addr constant [11 x i8] c"blackbody \00", align 1
@s_true_lit = private unnamed_addr constant [5 x i8] c"true\00", align 1
@s_false_lit = private unnamed_addr constant [6 x i8] c"false\00", align 1

; v3 -> v4 string replacements
@v3_matte = private unnamed_addr constant [6 x i8] c"matte\00", align 1
@v4_diffuse = private unnamed_addr constant [8 x i8] c"diffuse\00", align 1
@v3_glass = private unnamed_addr constant [6 x i8] c"glass\00", align 1
@v4_dielectric = private unnamed_addr constant [11 x i8] c"dielectric\00", align 1
@v3_mirror = private unnamed_addr constant [7 x i8] c"mirror\00", align 1
@v3_metal = private unnamed_addr constant [6 x i8] c"metal\00", align 1
@v4_conductor = private unnamed_addr constant [10 x i8] c"conductor\00", align 1
@v3_plastic = private unnamed_addr constant [8 x i8] c"plastic\00", align 1
@v3_uber = private unnamed_addr constant [5 x i8] c"uber\00", align 1
@v3_substrate = private unnamed_addr constant [10 x i8] c"substrate\00", align 1
@v4_cdiff = private unnamed_addr constant [14 x i8] c"coateddiffuse\00", align 1
@v3_translucent = private unnamed_addr constant [12 x i8] c"translucent\00", align 1
@v4_dtrans = private unnamed_addr constant [20 x i8] c"diffusetransmission\00", align 1
@v3_image = private unnamed_addr constant [6 x i8] c"image\00", align 1
@v4_rgb = private unnamed_addr constant [4 x i8] c"rgb\00", align 1
@v3_area = private unnamed_addr constant [5 x i8] c"area\00", align 1
@v3_rgb_kd = private unnamed_addr constant [7 x i8] c"rgb Kd\00", align 1
@v3_col_kd = private unnamed_addr constant [9 x i8] c"color Kd\00", align 1
@v4_rgb_ref = private unnamed_addr constant [16 x i8] c"rgb reflectance\00", align 1
@v3_pt_p = private unnamed_addr constant [8 x i8] c"point P\00", align 1
@v4_pt3_p = private unnamed_addr constant [9 x i8] c"point3 P\00", align 1
@v3_norm_n = private unnamed_addr constant [9 x i8] c"normal N\00", align 1
@v4_norm3_n = private unnamed_addr constant [10 x i8] c"normal3 N\00", align 1
@v3_pt_from = private unnamed_addr constant [11 x i8] c"point from\00", align 1
@v4_pt3_from = private unnamed_addr constant [12 x i8] c"point3 from\00", align 1
@v3_pt_to = private unnamed_addr constant [9 x i8] c"point to\00", align 1
@v4_pt3_to = private unnamed_addr constant [10 x i8] c"point3 to\00", align 1
@v3_flt_uv = private unnamed_addr constant [9 x i8] c"float uv\00", align 1
@v4_pt2_uv = private unnamed_addr constant [10 x i8] c"point2 uv\00", align 1
@v3_f_index = private unnamed_addr constant [12 x i8] c"float index\00", align 1
@v4_f_eta = private unnamed_addr constant [10 x i8] c"float eta\00", align 1
@s_hdr_upg = private unnamed_addr constant [35 x i8] c"# Upgraded to pbrt-v4 by pbrt-ll\0A\0A\00", align 1
@s_hdr_fmt = private unnamed_addr constant [25 x i8] c"# Formatted by pbrt-ll\0A\0A\00", align 1
@s_sp2 = private unnamed_addr constant [3 x i8] c"  \00", align 1

; Classify known PBRT directives (0 = not a directive, e.g. Inf/NaN/true/false/numbers).
; 1=Material, 2=Film, 3=AreaLightSource, 4=MakeNamedMaterial, 5=1-str-arg directive,
; 6=Texture (3 str args), 7=MediumInterface (2 str args), 8=0-str-arg directive.
define internal i32 @classify_directive(ptr %s) nounwind memory(read) {
entry:
  %e1 = call i32 @lml_str_eq(ptr %s, ptr @d_mat)
  %b1 = icmp ne i32 %e1, 0
  br i1 %b1, label %ret1, label %c2
ret1:
  ret i32 1
c2:
  %e2 = call i32 @lml_str_eq(ptr %s, ptr @d_film)
  %b2 = icmp ne i32 %e2, 0
  br i1 %b2, label %ret2, label %c3
ret2:
  ret i32 2
c3:
  %e3 = call i32 @lml_str_eq(ptr %s, ptr @d_area)
  %b3 = icmp ne i32 %e3, 0
  br i1 %b3, label %ret3, label %c4
ret3:
  ret i32 3
c4:
  %e4 = call i32 @lml_str_eq(ptr %s, ptr @d_mnm)
  %b4 = icmp ne i32 %e4, 0
  br i1 %b4, label %ret4, label %c6
ret4:
  ret i32 4
c6:
  %e6 = call i32 @lml_str_eq(ptr %s, ptr @d_tex)
  %b6 = icmp ne i32 %e6, 0
  br i1 %b6, label %ret6, label %c7
ret6:
  ret i32 6
c7:
  %e7 = call i32 @lml_str_eq(ptr %s, ptr @d_miface)
  %b7 = icmp ne i32 %e7, 0
  br i1 %b7, label %ret7, label %c5a
ret7:
  ret i32 7
c5a:
  %s0 = call i32 @lml_str_eq(ptr %s, ptr @d_shape)
  %s1 = call i32 @lml_str_eq(ptr %s, ptr @d_light)
  %s2 = call i32 @lml_str_eq(ptr %s, ptr @d_cam)
  %s3 = call i32 @lml_str_eq(ptr %s, ptr @d_samp)
  %s4 = call i32 @lml_str_eq(ptr %s, ptr @d_int)
  %s5 = call i32 @lml_str_eq(ptr %s, ptr @d_pf)
  %s6 = call i32 @lml_str_eq(ptr %s, ptr @d_acc)
  %s7 = call i32 @lml_str_eq(ptr %s, ptr @d_cs)
  %s8 = call i32 @lml_str_eq(ptr %s, ptr @d_inc)
  %s9 = call i32 @lml_str_eq(ptr %s, ptr @d_imp)
  %s10 = call i32 @lml_str_eq(ptr %s, ptr @d_nm)
  %s11 = call i32 @lml_str_eq(ptr %s, ptr @d_mmed)
  %s12 = call i32 @lml_str_eq(ptr %s, ptr @d_obeg)
  %s13 = call i32 @lml_str_eq(ptr %s, ptr @d_oinst)
  %s14 = call i32 @lml_str_eq(ptr %s, ptr @d_attr)
  %s15 = call i32 @lml_str_eq(ptr %s, ptr @d_opt)
  %s16 = call i32 @lml_str_eq(ptr %s, ptr @d_csys)
  %s17 = call i32 @lml_str_eq(ptr %s, ptr @d_csxf)
  %s18 = call i32 @lml_str_eq(ptr %s, ptr @d_sint)
  %s19 = call i32 @lml_str_eq(ptr %s, ptr @d_vint)
  %s20 = call i32 @lml_str_eq(ptr %s, ptr @d_rend)
  %s21 = call i32 @lml_str_eq(ptr %s, ptr @d_ext)
  %s22 = call i32 @lml_str_eq(ptr %s, ptr @d_intr)
  %o0 = or i32 %s0, %s1
  %o1 = or i32 %s2, %s3
  %o2 = or i32 %s4, %s5
  %o3 = or i32 %s6, %s7
  %o4 = or i32 %s8, %s9
  %o5 = or i32 %s10, %s11
  %o6 = or i32 %s12, %s13
  %o7 = or i32 %s14, %s15
  %o8 = or i32 %s16, %s17
  %o9 = or i32 %s18, %s19
  %o10 = or i32 %s20, %s21
  %p0 = or i32 %o0, %o1
  %p1 = or i32 %o2, %o3
  %p2 = or i32 %o4, %o5
  %p3 = or i32 %o6, %o7
  %p4 = or i32 %o8, %o9
  %p5 = or i32 %o10, %s22
  %q0 = or i32 %p0, %p1
  %q1 = or i32 %p2, %p3
  %q2 = or i32 %p4, %p5
  %r01 = or i32 %q0, %q1
  %r5 = or i32 %r01, %q2
  %b5 = icmp ne i32 %r5, 0
  br i1 %b5, label %ret5, label %c8
ret5:
  ret i32 5
c8:
  %z0 = call i32 @lml_str_eq(ptr %s, ptr @d_abeg)
  %z1 = call i32 @lml_str_eq(ptr %s, ptr @d_aend)
  %z2 = call i32 @lml_str_eq(ptr %s, ptr @d_tbeg)
  %z3 = call i32 @lml_str_eq(ptr %s, ptr @d_tend)
  %z4 = call i32 @lml_str_eq(ptr %s, ptr @d_oend)
  %z5 = call i32 @lml_str_eq(ptr %s, ptr @d_wbeg)
  %z6 = call i32 @lml_str_eq(ptr %s, ptr @d_wend)
  %z7 = call i32 @lml_str_eq(ptr %s, ptr @d_id)
  %z8 = call i32 @lml_str_eq(ptr %s, ptr @d_tr)
  %z9 = call i32 @lml_str_eq(ptr %s, ptr @d_sc)
  %z10 = call i32 @lml_str_eq(ptr %s, ptr @d_rot)
  %z11 = call i32 @lml_str_eq(ptr %s, ptr @d_la)
  %z12 = call i32 @lml_str_eq(ptr %s, ptr @d_xf)
  %z13 = call i32 @lml_str_eq(ptr %s, ptr @d_cxf)
  %z14 = call i32 @lml_str_eq(ptr %s, ptr @d_rev)
  %z15 = call i32 @lml_str_eq(ptr %s, ptr @d_axf)
  %z16 = call i32 @lml_str_eq(ptr %s, ptr @d_xft)
  %u0 = or i32 %z0, %z1
  %u1 = or i32 %z2, %z3
  %u2 = or i32 %z4, %z5
  %u3 = or i32 %z6, %z7
  %u4 = or i32 %z8, %z9
  %u5 = or i32 %z10, %z11
  %u6 = or i32 %z12, %z13
  %u7 = or i32 %z14, %z15
  %v0 = or i32 %u0, %u1
  %v1 = or i32 %u2, %u3
  %v2 = or i32 %u4, %u5
  %v3 = or i32 %u6, %u7
  %w0 = or i32 %v0, %v1
  %w1 = or i32 %v2, %v3
  %w2 = or i32 %w0, %w1
  %r8 = or i32 %w2, %z16
  %b8 = icmp ne i32 %r8, 0
  %res = select i1 %b8, i32 8, i32 0
  ret i32 %res
}

; Contextual v3 -> v4 rewriters
define internal ptr @map_v3_mat_type(ptr %s) nounwind memory(read) {
entry:
  %e1 = call i32 @lml_str_eq(ptr %s, ptr @v3_matte)
  %b1 = icmp ne i32 %e1, 0
  br i1 %b1, label %r_diff, label %c2
r_diff:
  ret ptr @v4_diffuse
c2:
  %e2 = call i32 @lml_str_eq(ptr %s, ptr @v3_glass)
  %b2 = icmp ne i32 %e2, 0
  br i1 %b2, label %r_diel, label %c3
r_diel:
  ret ptr @v4_dielectric
c3:
  %e3a = call i32 @lml_str_eq(ptr %s, ptr @v3_mirror)
  %e3b = call i32 @lml_str_eq(ptr %s, ptr @v3_metal)
  %o3 = or i32 %e3a, %e3b
  %b3 = icmp ne i32 %o3, 0
  br i1 %b3, label %r_cond, label %c4
r_cond:
  ret ptr @v4_conductor
c4:
  %e4a = call i32 @lml_str_eq(ptr %s, ptr @v3_plastic)
  %e4b = call i32 @lml_str_eq(ptr %s, ptr @v3_uber)
  %e4c = call i32 @lml_str_eq(ptr %s, ptr @v3_substrate)
  %o4a = or i32 %e4a, %e4b
  %o4 = or i32 %o4a, %e4c
  %b4 = icmp ne i32 %o4, 0
  br i1 %b4, label %r_cdiff, label %c5
r_cdiff:
  ret ptr @v4_cdiff
c5:
  %e5 = call i32 @lml_str_eq(ptr %s, ptr @v3_translucent)
  %b5 = icmp ne i32 %e5, 0
  br i1 %b5, label %r_dtr, label %ret_orig
r_dtr:
  ret ptr @v4_dtrans
ret_orig:
  ret ptr %s
}

define internal ptr @map_v3_film_type(ptr %s) nounwind memory(read) {
entry:
  %e = call i32 @lml_str_eq(ptr %s, ptr @v3_image)
  %b = icmp ne i32 %e, 0
  %res = select i1 %b, ptr @v4_rgb, ptr %s
  ret ptr %res
}

define internal ptr @map_v3_area_type(ptr %s) nounwind memory(read) {
entry:
  %e = call i32 @lml_str_eq(ptr %s, ptr @v3_area)
  %b = icmp ne i32 %e, 0
  %res = select i1 %b, ptr @v4_diffuse, ptr %s
  ret ptr %res
}

define internal ptr @map_v3_param_key(ptr %s) nounwind memory(read) {
entry:
  %e8a = call i32 @lml_str_eq(ptr %s, ptr @v3_rgb_kd)
  %e8b = call i32 @lml_str_eq(ptr %s, ptr @v3_col_kd)
  %o8 = or i32 %e8a, %e8b
  %b8 = icmp ne i32 %o8, 0
  br i1 %b8, label %r_ref, label %c9
r_ref:
  ret ptr @v4_rgb_ref
c9:
  %e9 = call i32 @lml_str_eq(ptr %s, ptr @v3_pt_p)
  %b9 = icmp ne i32 %e9, 0
  br i1 %b9, label %r_p3, label %c10
r_p3:
  ret ptr @v4_pt3_p
c10:
  %e10 = call i32 @lml_str_eq(ptr %s, ptr @v3_norm_n)
  %b10 = icmp ne i32 %e10, 0
  br i1 %b10, label %r_n3, label %c11
r_n3:
  ret ptr @v4_norm3_n
c11:
  %e11 = call i32 @lml_str_eq(ptr %s, ptr @v3_pt_from)
  %b11 = icmp ne i32 %e11, 0
  br i1 %b11, label %r_fr, label %c12
r_fr:
  ret ptr @v4_pt3_from
c12:
  %e12 = call i32 @lml_str_eq(ptr %s, ptr @v3_pt_to)
  %b12 = icmp ne i32 %e12, 0
  br i1 %b12, label %r_to, label %c13
r_to:
  ret ptr @v4_pt3_to
c13:
  %e13 = call i32 @lml_str_eq(ptr %s, ptr @v3_flt_uv)
  %b13 = icmp ne i32 %e13, 0
  br i1 %b13, label %r_uv, label %c14
r_uv:
  ret ptr @v4_pt2_uv
c14:
  %e14 = call i32 @lml_str_eq(ptr %s, ptr @v3_f_index)
  %b14 = icmp ne i32 %e14, 0
  br i1 %b14, label %r_eta, label %ret_orig
r_eta:
  ret ptr @v4_f_eta
ret_orig:
  ret ptr %s
}

; Emit quoted string escaping `"` and `\`. Returns 1 on success, 0 on buffer error.
define internal i32 @push_quoted_escaped(ptr %buf, ptr %s) nounwind {
entry:
  %q0 = call i32 @lml_buf_push_u8(ptr %buf, i8 34)
  %ok0 = icmp ne i32 %q0, 0
  br i1 %ok0, label %chk_s, label %fail
chk_s:
  %is_n = icmp eq ptr %s, null
  br i1 %is_n, label %close_q, label %loop
loop:
  %i = phi i64 [ 0, %chk_s ], [ %i1, %next ]
  %p = getelementptr i8, ptr %s, i64 %i
  %ch = load i8, ptr %p, align 1
  %end = icmp eq i8 %ch, 0
  br i1 %end, label %close_q, label %chk_esc
chk_esc:
  %is_q = icmp eq i8 %ch, 34 ; '"'
  %is_bs = icmp eq i8 %ch, 92 ; '\\'
  %need_esc = or i1 %is_q, %is_bs
  br i1 %need_esc, label %emit_bs, label %emit_ch
emit_bs:
  %rb = call i32 @lml_buf_push_u8(ptr %buf, i8 92)
  %okb = icmp ne i32 %rb, 0
  br i1 %okb, label %emit_ch, label %fail
emit_ch:
  %rc = call i32 @lml_buf_push_u8(ptr %buf, i8 %ch)
  %okc = icmp ne i32 %rc, 0
  br i1 %okc, label %next, label %fail
next:
  %i1 = add i64 %i, 1
  br label %loop
close_q:
  %q1 = call i32 @lml_buf_push_u8(ptr %buf, i8 34)
  %ok1 = icmp ne i32 %q1, 0
  %res = zext i1 %ok1 to i32
  ret i32 %res
fail:
  ret i32 0
}

define internal i32 @push_indent(ptr %buf, i32 %lvl) nounwind {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step ]
  %done = icmp sge i32 %i, %lvl
  br i1 %done, label %ret_ok, label %step
step:
  %r = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp2)
  %ok = icmp ne i32 %r, 0
  %i1 = add i32 %i, 1
  br i1 %ok, label %loop, label %ret_fail
ret_ok:
  ret i32 1
ret_fail:
  ret i32 0
}

define internal ptr @type_prefix_for_kind(i32 %k) nounwind memory(none) {
entry:
  switch i32 %k, label %k_def [
    i32 0, label %k0
    i32 1, label %k1
    i32 2, label %k2
    i32 3, label %k3
    i32 4, label %k4
    i32 5, label %k5
    i32 6, label %k6
    i32 7, label %k7
    i32 8, label %k8
    i32 9, label %k9
  ]
k0:
  ret ptr @tn_float
k1:
  ret ptr @tn_int
k2:
  ret ptr @tn_bool
k3:
  ret ptr @tn_string
k4:
  ret ptr @tn_rgb
k5:
  ret ptr @tn_point3
k6:
  ret ptr @tn_point2
k7:
  ret ptr @tn_tex
k8:
  ret ptr @tn_spec
k9:
  ret ptr @tn_bb
k_def:
  ret ptr @tn_float
}

; Re-emit extra parameters from a trianglemesh param list (skipping P, N, uv, st, indices).
define internal i32 @emit_extra_params(ptr %pl, ptr %out_buf) nounwind {
entry:
  %pl0 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 0
  %pl1 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %arr = load ptr, ptr %pl0, align 8
  %cnt = load i32, ptr %pl1, align 4
  %no_a = icmp eq ptr %arr, null
  br i1 %no_a, label %ret_ok, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %cnt
  br i1 %done, label %ret_ok, label %step
step:
  %i64 = sext i32 %i to i64
  %p = getelementptr %struct.PbrtParam, ptr %arr, i64 %i64
  %f0 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 6
  %nm = load ptr, ptr %f1, align 8
  %nm_null = icmp eq ptr %nm, null
  br i1 %nm_null, label %next, label %chk_skip
chk_skip:
  %eP = call i32 @lml_str_eq(ptr %nm, ptr @k_P_f)
  %eN = call i32 @lml_str_eq(ptr %nm, ptr @k_N_f)
  %eU = call i32 @lml_str_eq(ptr %nm, ptr @k_uv_f)
  %eS = call i32 @lml_str_eq(ptr %nm, ptr @k_st_f)
  %eI = call i32 @lml_str_eq(ptr %nm, ptr @k_idx_f)
  %o0 = or i32 %eP, %eN
  %o1 = or i32 %eU, %eS
  %o2 = or i32 %o0, %o1
  %o3 = or i32 %o2, %eI
  %skip = icmp ne i32 %o3, 0
  br i1 %skip, label %next, label %emit_key
emit_key:
  %tk = load i32, ptr %f0, align 4
  %vc = load i32, ptr %f2, align 4
  %fv = load ptr, ptr %f3, align 8
  %iv = load ptr, ptr %f4, align 8
  %sv = load ptr, ptr %f5, align 8
  %s2 = load ptr, ptr %f6, align 8
  %pfx = call ptr @type_prefix_for_kind(i32 %tk)
  %r0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %r1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 34)
  %r2 = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %pfx)
  %r3 = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %nm)
  %r4 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 34)
  %a0 = and i32 %r0, %r1
  %a1 = and i32 %r2, %r3
  %a2 = and i32 %a0, %a1
  %a3 = and i32 %a2, %r4
  %ok_k = icmp ne i32 %a3, 0
  br i1 %ok_k, label %emit_val, label %ret_fail
emit_val:
  %has_sv = icmp ne ptr %sv, null
  br i1 %has_sv, label %val_str, label %chk_iv
val_str:
  %has_s2 = icmp ne ptr %s2, null
  br i1 %has_s2, label %val_str2, label %val_str1
val_str1:
  %sp1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %qs1 = call i32 @push_quoted_escaped(ptr %out_buf, ptr %sv)
  %ok_s1 = and i32 %sp1, %qs1
  %bs1 = icmp ne i32 %ok_s1, 0
  br i1 %bs1, label %next, label %ret_fail
val_str2:
  %lb_s = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr @s_sp2)
  %lb_s2 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 91)
  %sp_s1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %q_s1 = call i32 @push_quoted_escaped(ptr %out_buf, ptr %sv)
  %sp_s2 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %q_s2 = call i32 @push_quoted_escaped(ptr %out_buf, ptr %s2)
  %sp_s3 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %rb_s = call i32 @lml_buf_push_u8(ptr %out_buf, i8 93)
  %sa0 = and i32 %lb_s, %lb_s2
  %sa1 = and i32 %sp_s1, %q_s1
  %sa2 = and i32 %sp_s2, %q_s2
  %sa3 = and i32 %sp_s3, %rb_s
  %sb0 = and i32 %sa0, %sa1
  %sb1 = and i32 %sa2, %sa3
  %sc = and i32 %sb0, %sb1
  %bs2 = icmp ne i32 %sc, 0
  br i1 %bs2, label %next, label %ret_fail
chk_iv:
  %has_iv0 = icmp ne ptr %iv, null
  %has_vc = icmp sgt i32 %vc, 0
  %has_iv = and i1 %has_iv0, %has_vc
  br i1 %has_iv, label %val_i_start, label %chk_fv
val_i_start:
  %ilb0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %ilb1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 91)
  %iok0 = and i32 %ilb0, %ilb1
  %ib0 = icmp ne i32 %iok0, 0
  br i1 %ib0, label %val_i_loop, label %ret_fail
val_i_loop:
  %ji = phi i32 [ 0, %val_i_start ], [ %ji1, %val_i_next ]
  %idone = icmp sge i32 %ji, %vc
  br i1 %idone, label %val_i_end, label %val_i_step
val_i_step:
  %isp = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %isp_b = icmp ne i32 %isp, 0
  br i1 %isp_b, label %val_i_elem, label %ret_fail
val_i_elem:
  %ji64 = sext i32 %ji to i64
  %iep = getelementptr i32, ptr %iv, i64 %ji64
  %iev = load i32, ptr %iep, align 4
  %is_b = icmp eq i32 %tk, 2
  br i1 %is_b, label %val_b_emit, label %val_i_emit
val_b_emit:
  %bt = icmp ne i32 %iev, 0
  %bstr = select i1 %bt, ptr @s_true_lit, ptr @s_false_lit
  %br1 = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %bstr)
  %br_b = icmp ne i32 %br1, 0
  br i1 %br_b, label %val_i_next, label %ret_fail
val_i_emit:
  %iev64 = sext i32 %iev to i64
  call void @lml_fmt_i64(ptr %out_buf, i64 %iev64)
  br label %val_i_next
val_i_next:
  %ji1 = add i32 %ji, 1
  br label %val_i_loop
val_i_end:
  %irb0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %irb1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 93)
  %iok1 = and i32 %irb0, %irb1
  %ib1 = icmp ne i32 %iok1, 0
  br i1 %ib1, label %next, label %ret_fail
chk_fv:
  %has_fv0 = icmp ne ptr %fv, null
  %has_fv = and i1 %has_fv0, %has_vc
  br i1 %has_fv, label %val_f_start, label %val_empty
val_f_start:
  %flb0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %flb1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 91)
  %fok0 = and i32 %flb0, %flb1
  %fb0 = icmp ne i32 %fok0, 0
  br i1 %fb0, label %val_f_loop, label %ret_fail
val_f_loop:
  %jf = phi i32 [ 0, %val_f_start ], [ %jf1, %val_f_elem ]
  %fdone = icmp sge i32 %jf, %vc
  br i1 %fdone, label %val_f_end, label %val_f_step
val_f_step:
  %fsp = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %fsp_b = icmp ne i32 %fsp, 0
  br i1 %fsp_b, label %val_f_elem, label %ret_fail
val_f_elem:
  %jf64 = sext i32 %jf to i64
  %fep = getelementptr float, ptr %fv, i64 %jf64
  %fev = load float, ptr %fep, align 4
  call void @lml_fmt_f32(ptr %out_buf, float %fev, i32 6)
  %jf1 = add i32 %jf, 1
  br label %val_f_loop
val_f_end:
  %frb0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %frb1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 93)
  %fok1 = and i32 %frb0, %frb1
  %fb1 = icmp ne i32 %fok1, 0
  br i1 %fb1, label %next, label %ret_fail
val_empty:
  %eb0 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %eb1 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 91)
  %eb2 = call i32 @lml_buf_push_u8(ptr %out_buf, i8 93)
  %eok0 = and i32 %eb0, %eb1
  %eok = and i32 %eok0, %eb2
  %eb_ok = icmp ne i32 %eok, 0
  br i1 %eb_ok, label %next, label %ret_fail
next:
  %i1 = add i32 %i, 1
  br label %loop
ret_ok:
  ret i32 1
ret_fail:
  ret i32 0
}

; Convert a parsed trianglemesh parameter list into <dir>/mesh_<idx>.ply and emit
; ` "plymesh" "string filename" "mesh_<idx>.ply"` plus any extra parameters.
define internal i32 @emit_toply_mesh(ptr %dir, i32 %mesh_idx, ptr %pl, ptr %out_buf) nounwind {
entry:
  %mdata = alloca %struct.PbrtTriMeshData, align 8
  %name_bb = alloca %struct.LmlByteBuf, align 8
  %pcnt_a = alloca i32, align 4
  %icnt_a = alloca i32, align 4
  %ncnt_a = alloca i32, align 4
  %ucnt_a = alloca i32, align 4

  %pf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P_f, ptr %pcnt_a)
  %ii = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_idx_f, ptr %icnt_a)
  %pcnt = load i32, ptr %pcnt_a, align 4
  %icnt = load i32, ptr %icnt_a, align 4
  %nv = sdiv i32 %pcnt, 3
  %nt = sdiv i32 %icnt, 3
  %ok_v = icmp sgt i32 %nv, 0
  %ok_t = icmp sgt i32 %nt, 0
  %ok_pf = icmp ne ptr %pf, null
  %ok_ii = icmp ne ptr %ii, null
  %ok0 = and i1 %ok_v, %ok_t
  %ok1 = and i1 %ok_pf, %ok_ii
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %val_idx_prep, label %ret0

val_idx_prep:
  %nt3 = mul i32 %nt, 3
  br label %val_idx_loop
val_idx_loop:
  %vi = phi i32 [ 0, %val_idx_prep ], [ %vi1, %val_idx_ok ]
  %vdone = icmp sge i32 %vi, %nt3
  br i1 %vdone, label %opt_attrs, label %val_idx_chk
val_idx_chk:
  %vi64 = sext i32 %vi to i64
  %ip = getelementptr i32, ptr %ii, i64 %vi64
  %iv = load i32, ptr %ip, align 4
  %ge0 = icmp sge i32 %iv, 0
  %ltnv = icmp slt i32 %iv, %nv
  %vok = and i1 %ge0, %ltnv
  br i1 %vok, label %val_idx_ok, label %ret0
val_idx_ok:
  %vi1 = add i32 %vi, 1
  br label %val_idx_loop

opt_attrs:
  %nv3 = mul i32 %nv, 3
  %nv2 = shl i32 %nv, 1
  %nf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_N_f, ptr %ncnt_a)
  %ncnt = load i32, ptr %ncnt_a, align 4
  %n_has = icmp ne ptr %nf, null
  %n_cnt_ok = icmp sge i32 %ncnt, %nv3
  %n_ok = and i1 %n_has, %n_cnt_ok
  %n_fin = select i1 %n_ok, ptr %nf, ptr null

  %uf0 = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_uv_f, ptr %ucnt_a)
  %has_u0 = icmp ne ptr %uf0, null
  br i1 %has_u0, label %chk_u, label %try_st
try_st:
  %uf_st = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_st_f, ptr %ucnt_a)
  br label %chk_u
chk_u:
  %uf = phi ptr [ %uf0, %opt_attrs ], [ %uf_st, %try_st ]
  %ucnt = load i32, ptr %ucnt_a, align 4
  %u_has = icmp ne ptr %uf, null
  %u_cnt_ok = icmp sge i32 %ucnt, %nv2
  %u_ok = and i1 %u_has, %u_cnt_ok
  %u_fin = select i1 %u_ok, ptr %uf, ptr null

  %m0 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 0
  %m1 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 4
  %m5 = getelementptr %struct.PbrtTriMeshData, ptr %mdata, i64 0, i32 5
  store i32 %nv, ptr %m0, align 4
  store i32 %nt, ptr %m1, align 4
  store ptr %pf, ptr %m2, align 8
  store ptr %n_fin, ptr %m3, align 8
  store ptr %u_fin, ptr %m4, align 8
  store ptr %ii, ptr %m5, align 8

  ; Format filename "mesh_<idx>.ply"
  call void @lml_buf_init(ptr %name_bb)
  %e1 = call i32 @lml_buf_push_cstr(ptr %name_bb, ptr @s_mesh_pfx)
  %idx64 = sext i32 %mesh_idx to i64
  call void @lml_fmt_i64(ptr %name_bb, i64 %idx64)
  %e2 = call i32 @lml_buf_push_cstr(ptr %name_bb, ptr @s_ply_ext)
  %e3 = call i32 @lml_buf_push_u8(ptr %name_bb, i8 0)
  %ea0 = and i32 %e1, %e2
  %ea1 = and i32 %ea0, %e3
  %eok = icmp ne i32 %ea1, 0
  br i1 %eok, label %do_write_ply, label %free_fail

do_write_ply:
  %ndp = getelementptr %struct.LmlByteBuf, ptr %name_bb, i64 0, i32 0
  %rel_name = load ptr, ptr %ndp, align 8
  %full_ply = call ptr @pbrt_path_join_alloc(ptr %dir, ptr %rel_name)
  %fp_null = icmp eq ptr %full_ply, null
  br i1 %fp_null, label %free_fail, label %call_ply_w
call_ply_w:
  %wok = call i32 @pbrt_ply_write_binary(ptr %full_ply, ptr %mdata)
  call void @lml_free(ptr %full_ply)
  %wb = icmp ne i32 %wok, 0
  br i1 %wb, label %emit_str, label %free_fail

emit_str:
  %p0 = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr @s_ply_emit)
  %p1 = call i32 @push_quoted_escaped(ptr %out_buf, ptr %rel_name)
  %p2 = call i32 @emit_extra_params(ptr %pl, ptr %out_buf)
  %pa0 = and i32 %p0, %p1
  %pa1 = and i32 %pa0, %p2
  call void @lml_buf_free(ptr %name_bb)
  %ok_em = icmp ne i32 %pa1, 0
  %ret_v = zext i1 %ok_em to i32
  ret i32 %ret_v

free_fail:
  call void @lml_buf_free(ptr %name_bb)
  ret i32 0
ret0:
  ret i32 0
}

; Format, upgrade, or convert trianglemesh->PLY a .pbrt scene file into LmlByteBuf (caller frees buf)
; mode: 1 = --format, 2 = --upgrade (v3 -> v4), 3 = --toply (trianglemesh -> binary .ply)
define dso_local i32 @pbrt_scene_format_to_buf(ptr %path, i32 %mode, ptr %out_buf) nounwind {
entry:
  %flen = alloca i64, align 8
  %lex = alloca %struct.PbrtLex, align 8
  %pl = alloca %struct.PbrtParamList, align 8

  %src = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %bad = icmp eq ptr %src, null
  br i1 %bad, label %ret0, label %init

init:
  %len = load i64, ptr %flen, align 8
  call void @pbrt_lex_init(ptr %lex, ptr %src, i64 %len)
  call void @lml_buf_init(ptr %out_buf)
  %scene_dir = call ptr @pbrt_path_dirname_alloc(ptr %path)
  %do_upg = icmp eq i32 %mode, 2
  %do_toply = icmp eq i32 %mode, 3
  %hdr = select i1 %do_upg, ptr @s_hdr_upg, ptr @s_hdr_fmt
  %h0 = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %hdr)
  %hok = icmp ne i32 %h0, 0
  br i1 %hok, label %tok_loop, label %fail_buf

tok_loop:
  %indent = phi i32 [ 0, %init ], [ %indent_n, %tok_next ]
  %first_tok = phi i32 [ 1, %init ], [ %first_n, %tok_next ]
  %in_brack = phi i32 [ 0, %init ], [ %brack_n, %tok_next ]
  %ply_cnt = phi i32 [ 0, %init ], [ %ply_n, %tok_next ]
  %dir_ctx = phi i32 [ 0, %init ], [ %dctx_n, %tok_next ]
  %pos_rem = phi i32 [ 0, %init ], [ %prem_n, %tok_next ]
  %exp_val = phi i32 [ 0, %init ], [ %eval_n, %tok_next ]
  %val_mat = phi i32 [ 0, %init ], [ %vmat_n, %tok_next ]

  %k = call i32 @pbrt_lex_peek(ptr %lex)
  %eof = icmp eq i32 %k, 0
  br i1 %eof, label %finish, label %dispatch

dispatch:
  ; Lexer token kinds: 0=EOF, 1=IDENT/NUM, 2=STRING, 3=LBRACK, 4=RBRACK
  %s = call ptr @pbrt_lex_str(ptr %lex)
  switch i32 %k, label %t_other [
    i32 1, label %t_id_or_num
    i32 2, label %t_string
    i32 3, label %t_lbrack
    i32 4, label %t_rbrack
  ]

t_id_or_num:
  ; Match against known PBRT directives (only outside [...]) so Inf/NaN/true/false stay inline
  %out_br = icmp sle i32 %in_brack, 0
  br i1 %out_br, label %chk_dir_kw, label %t_num
chk_dir_kw:
  %dcls = call i32 @classify_directive(ptr %s)
  %is_dir = icmp ne i32 %dcls, 0
  br i1 %is_dir, label %t_ident, label %t_num

t_ident:
  ; Skip WorldEnd in --upgrade mode (removed in pbrt-v4)
  %is_we = call i32 @lml_str_eq(ptr %s, ptr @d_wend)
  %b_we = icmp ne i32 %is_we, 0
  %skip_we = and i1 %do_upg, %b_we
  br i1 %skip_we, label %skip_id, label %emit_id
skip_id:
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next
emit_id:
  ; Dedent before *End directives
  %e_ae = call i32 @lml_str_eq(ptr %s, ptr @d_aend)
  %e_te = call i32 @lml_str_eq(ptr %s, ptr @d_tend)
  %e_oe = call i32 @lml_str_eq(ptr %s, ptr @d_oend)
  %oe0 = or i32 %e_ae, %e_te
  %oe1 = or i32 %oe0, %e_oe
  %is_end = icmp ne i32 %oe1, 0
  %ind_m1 = sub i32 %indent, 1
  %gt0 = icmp sgt i32 %indent, 0
  %dec = and i1 %is_end, %gt0
  %ind_cur = select i1 %dec, i32 %ind_m1, i32 %indent

  ; Determine positional string count for this directive
  %is_d6 = icmp eq i32 %dcls, 6
  %is_d7 = icmp eq i32 %dcls, 7
  %is_d8 = icmp eq i32 %dcls, 8
  %pr0 = select i1 %is_d8, i32 0, i32 1
  %pr1 = select i1 %is_d7, i32 2, i32 %pr0
  %d_prem = select i1 %is_d6, i32 3, i32 %pr1

  %not_f = icmp eq i32 %first_tok, 0
  br i1 %not_f, label %emit_nl, label %after_nl
emit_nl:
  %nl_r = call i32 @lml_buf_push_u8(ptr %out_buf, i8 10)
  %nl_ok = icmp ne i32 %nl_r, 0
  br i1 %nl_ok, label %after_nl, label %fail_buf
after_nl:
  %pi_ok = call i32 @push_indent(ptr %out_buf, i32 %ind_cur)
  %id_r = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %s)
  %id_a = and i32 %pi_ok, %id_r
  %id_ok = icmp ne i32 %id_a, 0
  br i1 %id_ok, label %after_id_ok, label %fail_buf
after_id_ok:
  ; Indent after *Begin directives (compute before consume invalidates %s!)
  %e_ab = call i32 @lml_str_eq(ptr %s, ptr @d_abeg)
  %e_tb = call i32 @lml_str_eq(ptr %s, ptr @d_tbeg)
  %e_ob = call i32 @lml_str_eq(ptr %s, ptr @d_obeg)
  %e_sh = call i32 @lml_str_eq(ptr %s, ptr @d_shape)
  %ob0 = or i32 %e_ab, %e_tb
  %ob1 = or i32 %ob0, %e_ob
  %is_beg = icmp ne i32 %ob1, 0
  %ind_p1 = add i32 %ind_cur, 1
  %ind_after = select i1 %is_beg, i32 %ind_p1, i32 %ind_cur
  %is_sh = icmp ne i32 %e_sh, 0
  %try_toply = and i1 %do_toply, %is_sh
  call void @pbrt_lex_consume(ptr %lex)
  br i1 %try_toply, label %chk_toply_sh, label %tok_next

chk_toply_sh:
  %nk = call i32 @pbrt_lex_peek(ptr %lex)
  %nk_str = icmp eq i32 %nk, 2
  br i1 %nk_str, label %chk_toply_tm, label %tok_next
chk_toply_tm:
  %ns = call ptr @pbrt_lex_str(ptr %lex)
  %is_tm = call i32 @lml_str_eq(ptr %ns, ptr @s_trimesh)
  %btm = icmp ne i32 %is_tm, 0
  br i1 %btm, label %do_toply_tm, label %tok_next
do_toply_tm:
  call void @pbrt_lex_consume(ptr %lex)
  call void @pbrt_pl_parse(ptr %lex, ptr %pl)
  %ply_idx1 = add i32 %ply_cnt, 1
  %em_ok = call i32 @emit_toply_mesh(ptr %scene_dir, i32 %ply_idx1, ptr %pl, ptr %out_buf)
  call void @pbrt_pl_free(ptr %pl)
  %em_b = icmp ne i32 %em_ok, 0
  br i1 %em_b, label %tok_next, label %fail_buf

t_num:
  %sp_n = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %nm_r = call i32 @lml_buf_push_cstr(ptr %out_buf, ptr %s)
  %nm_a = and i32 %sp_n, %nm_r
  %nm_ok = icmp ne i32 %nm_a, 0
  br i1 %nm_ok, label %t_num_ok, label %fail_buf
t_num_ok:
  %n_inb = icmp sgt i32 %in_brack, 0
  %eval_num = select i1 %n_inb, i32 %exp_val, i32 0
  %vmat_num = select i1 %n_inb, i32 %val_mat, i32 0
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next

t_string:
  %has_pos = icmp sgt i32 %pos_rem, 0
  br i1 %has_pos, label %ts_pos, label %ts_chk_key
ts_pos:
  %prem_dec = sub i32 %pos_rem, 1
  br i1 %do_upg, label %ts_pos_upg, label %ts_emit
ts_pos_upg:
  %is_c1 = icmp eq i32 %dir_ctx, 1
  %is_c2 = icmp eq i32 %dir_ctx, 2
  %is_c3 = icmp eq i32 %dir_ctx, 3
  br i1 %is_c1, label %ts_u_mat, label %ts_p_c2
ts_u_mat:
  %um = call ptr @map_v3_mat_type(ptr %s)
  br label %ts_emit
ts_p_c2:
  br i1 %is_c2, label %ts_u_film, label %ts_p_c3
ts_u_film:
  %uf = call ptr @map_v3_film_type(ptr %s)
  br label %ts_emit
ts_p_c3:
  br i1 %is_c3, label %ts_u_area, label %ts_emit
ts_u_area:
  %ua = call ptr @map_v3_area_type(ptr %s)
  br label %ts_emit

ts_chk_key:
  %in_b0 = icmp sle i32 %in_brack, 0
  %no_ev = icmp eq i32 %exp_val, 0
  %is_key = and i1 %in_b0, %no_ev
  br i1 %is_key, label %ts_key, label %ts_val
ts_key:
  %is_mnm = icmp eq i32 %dir_ctx, 4
  %is_st = call i32 @lml_str_eq(ptr %s, ptr @s_str_type)
  %b_st = icmp ne i32 %is_st, 0
  %set_vm = and i1 %is_mnm, %b_st
  %vmat_k = zext i1 %set_vm to i32
  br i1 %do_upg, label %ts_key_upg, label %ts_emit
ts_key_upg:
  %uk = call ptr @map_v3_param_key(ptr %s)
  br label %ts_emit

ts_val:
  %s_inb = icmp sgt i32 %in_brack, 0
  %eval_v = select i1 %s_inb, i32 %exp_val, i32 0
  %vmat_v = select i1 %s_inb, i32 %val_mat, i32 0
  %is_vm = icmp ne i32 %val_mat, 0
  %upg_vm = and i1 %do_upg, %is_vm
  br i1 %upg_vm, label %ts_val_upg, label %ts_emit
ts_val_upg:
  %uv = call ptr @map_v3_mat_type(ptr %s)
  br label %ts_emit

ts_emit:
  %mapped = phi ptr [ %s, %ts_pos ], [ %um, %ts_u_mat ], [ %uf, %ts_u_film ], [ %ua, %ts_u_area ], [ %s, %ts_p_c3 ], [ %s, %ts_key ], [ %uk, %ts_key_upg ], [ %s, %ts_val ], [ %uv, %ts_val_upg ]
  %prem_s = phi i32 [ %prem_dec, %ts_pos ], [ %prem_dec, %ts_u_mat ], [ %prem_dec, %ts_u_film ], [ %prem_dec, %ts_u_area ], [ %prem_dec, %ts_p_c3 ], [ 0, %ts_key ], [ 0, %ts_key_upg ], [ 0, %ts_val ], [ 0, %ts_val_upg ]
  %eval_s = phi i32 [ 0, %ts_pos ], [ 0, %ts_u_mat ], [ 0, %ts_u_film ], [ 0, %ts_u_area ], [ 0, %ts_p_c3 ], [ 1, %ts_key ], [ 1, %ts_key_upg ], [ %eval_v, %ts_val ], [ %eval_v, %ts_val_upg ]
  %vmat_s = phi i32 [ 0, %ts_pos ], [ 0, %ts_u_mat ], [ 0, %ts_u_film ], [ 0, %ts_u_area ], [ 0, %ts_p_c3 ], [ %vmat_k, %ts_key ], [ %vmat_k, %ts_key_upg ], [ %vmat_v, %ts_val ], [ %vmat_v, %ts_val_upg ]
  %sp_s = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %st_r = call i32 @push_quoted_escaped(ptr %out_buf, ptr %mapped)
  %st_a = and i32 %sp_s, %st_r
  %st_ok = icmp ne i32 %st_a, 0
  br i1 %st_ok, label %ts_done, label %fail_buf
ts_done:
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next

t_lbrack:
  %sp_l = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %lb_r = call i32 @lml_buf_push_u8(ptr %out_buf, i8 91) ; '['
  %lb_a = and i32 %sp_l, %lb_r
  %lb_ok = icmp ne i32 %lb_a, 0
  br i1 %lb_ok, label %t_lb_ok, label %fail_buf
t_lb_ok:
  %br_p1 = add i32 %in_brack, 1
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next

t_rbrack:
  %sp_r = call i32 @lml_buf_push_u8(ptr %out_buf, i8 32)
  %rb_r = call i32 @lml_buf_push_u8(ptr %out_buf, i8 93) ; ']'
  %rb_a = and i32 %sp_r, %rb_r
  %rb_ok = icmp ne i32 %rb_a, 0
  br i1 %rb_ok, label %t_rb_ok, label %fail_buf
t_rb_ok:
  %br_gt0 = icmp sgt i32 %in_brack, 0
  %br_m1 = sub i32 %in_brack, 1
  %br_dec = select i1 %br_gt0, i32 %br_m1, i32 0
  %closed = icmp eq i32 %br_dec, 0
  %eval_rb = select i1 %closed, i32 0, i32 %exp_val
  %vmat_rb = select i1 %closed, i32 0, i32 %val_mat
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next

t_other:
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_next

tok_next:
  %indent_n = phi i32 [ %indent, %skip_id ], [ %ind_after, %after_id_ok ], [ %ind_after, %chk_toply_sh ], [ %ind_after, %chk_toply_tm ], [ %ind_after, %do_toply_tm ], [ %indent, %t_num_ok ], [ %indent, %ts_done ], [ %indent, %t_lb_ok ], [ %indent, %t_rb_ok ], [ %indent, %t_other ]
  %first_n = phi i32 [ %first_tok, %skip_id ], [ 0, %after_id_ok ], [ 0, %chk_toply_sh ], [ 0, %chk_toply_tm ], [ 0, %do_toply_tm ], [ 0, %t_num_ok ], [ 0, %ts_done ], [ 0, %t_lb_ok ], [ 0, %t_rb_ok ], [ %first_tok, %t_other ]
  %brack_n = phi i32 [ %in_brack, %skip_id ], [ %in_brack, %after_id_ok ], [ %in_brack, %chk_toply_sh ], [ %in_brack, %chk_toply_tm ], [ %in_brack, %do_toply_tm ], [ %in_brack, %t_num_ok ], [ %in_brack, %ts_done ], [ %br_p1, %t_lb_ok ], [ %br_dec, %t_rb_ok ], [ %in_brack, %t_other ]
  %ply_n = phi i32 [ %ply_cnt, %skip_id ], [ %ply_cnt, %after_id_ok ], [ %ply_cnt, %chk_toply_sh ], [ %ply_cnt, %chk_toply_tm ], [ %ply_idx1, %do_toply_tm ], [ %ply_cnt, %t_num_ok ], [ %ply_cnt, %ts_done ], [ %ply_cnt, %t_lb_ok ], [ %ply_cnt, %t_rb_ok ], [ %ply_cnt, %t_other ]
  %dctx_n = phi i32 [ 0, %skip_id ], [ %dcls, %after_id_ok ], [ %dcls, %chk_toply_sh ], [ %dcls, %chk_toply_tm ], [ 0, %do_toply_tm ], [ %dir_ctx, %t_num_ok ], [ %dir_ctx, %ts_done ], [ %dir_ctx, %t_lb_ok ], [ %dir_ctx, %t_rb_ok ], [ %dir_ctx, %t_other ]
  %prem_n = phi i32 [ 0, %skip_id ], [ %d_prem, %after_id_ok ], [ %d_prem, %chk_toply_sh ], [ %d_prem, %chk_toply_tm ], [ 0, %do_toply_tm ], [ %pos_rem, %t_num_ok ], [ %prem_s, %ts_done ], [ %pos_rem, %t_lb_ok ], [ %pos_rem, %t_rb_ok ], [ %pos_rem, %t_other ]
  %eval_n = phi i32 [ 0, %skip_id ], [ 0, %after_id_ok ], [ 0, %chk_toply_sh ], [ 0, %chk_toply_tm ], [ 0, %do_toply_tm ], [ %eval_num, %t_num_ok ], [ %eval_s, %ts_done ], [ %exp_val, %t_lb_ok ], [ %eval_rb, %t_rb_ok ], [ %exp_val, %t_other ]
  %vmat_n = phi i32 [ 0, %skip_id ], [ 0, %after_id_ok ], [ 0, %chk_toply_sh ], [ 0, %chk_toply_tm ], [ 0, %do_toply_tm ], [ %vmat_num, %t_num_ok ], [ %vmat_s, %ts_done ], [ %val_mat, %t_lb_ok ], [ %vmat_rb, %t_rb_ok ], [ %val_mat, %t_other ]
  br label %tok_loop

fail_buf:
  call void @lml_buf_free(ptr %out_buf)
  call void @lml_free(ptr %scene_dir)
  call void @pbrt_lex_free(ptr %lex)
  call void @lml_free(ptr %src)
  ret i32 0

finish:
  %fnl = call i32 @lml_buf_push_u8(ptr %out_buf, i8 10)
  %fnl_ok = icmp ne i32 %fnl, 0
  br i1 %fnl_ok, label %fin_ok, label %fail_buf
fin_ok:
  call void @lml_free(ptr %scene_dir)
  call void @pbrt_lex_free(ptr %lex)
  call void @lml_free(ptr %src)
  ret i32 1

ret0:
  ret i32 0
}

define dso_local i32 @pbrt_scene_format_stdout(ptr %path, i32 %mode) nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  %ok = call i32 @pbrt_scene_format_to_buf(ptr %path, i32 %mode, ptr %buf)
  %okb = icmp ne i32 %ok, 0
  br i1 %okb, label %emit, label %fail
emit:
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %dp, align 8
  %len = load i32, ptr %lp, align 4
  call void @lml_stdout_write(ptr %data, i32 %len)
  call void @lml_buf_free(ptr %buf)
  ret i32 1
fail:
  ret i32 0
}
