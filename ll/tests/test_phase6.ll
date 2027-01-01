; tests/test_phase6.ll -- Comprehensive Phase 6 unit, edge-case & E2E integration tests:
;   1. Half-float overflow fix (65504.0 -> 0x7BFF, 65519.996 -> 0x7BFF, 65520.0 -> +Inf)
;   2. Extended EXR decode via canonical @pbrt_image_read (PIZ/DWAA/Tiled/Multipart + malformed)
;      + PFM |scale| + QOI/HDR/PNG malformed OOB rejection
;   3. HLBVH & KdTree build/intersect/intersect_p parity with SAH BVH (incl. split-plane axis ray)
;   4. BilinearPatch (bounds, area, analytic hit/miss/UV/normal) & LoopSubdiv (4^levels + empty edge)
;   5. Subsurface (Burley s/R/sample, presets, BSDF), MeasuredBSDF, MixMaterial (incl. amt=0/1)
;   6. All 10 procedural textures (Bilerp..DirectionMix) + real Ptex texture (test.ptx)
;   7. RealisticCamera (.dat lens loader + stop clamping + ray gen + SampleWi/PDF_We)
;      + Projection / Goniometric / PortalImageInfinite lights
;   8. NanoVDBMedium (synthetic .nvdb grid + majorant + sample_point + DDA iter)
;   9. DisplayServer host:port parser (valid + edge rejections) & format_upgrade (--format/--upgrade/--toply)
;  10. E2E scene parse & render exercising Phase 6 directives + gbuffer film + KdTree + HLBVH

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  i32, i32, ptr
}
%struct.HotBLP = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  i32, i32, i32, i32
}
%struct.MBVH8Pack = type {
  ptr, ptr, i32, i32,
  ptr, ptr, ptr, ptr,
  ptr, i32, ptr,
  ptr, ptr, i32,
  ptr, ptr, ptr, ptr, i32,
  ptr, ptr, i32
}
%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.PbrtProcTexData = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.ImageMapping                             ; 12: textureFromRender, planar axes and mapping kind
}
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}
%struct.MediumProps = type { <4 x float>, <4 x float>, <4 x float>, float }
%struct.MajorantSeg = type { float, float, <4 x float>, i32 }
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.VertexDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTVertex = type {
  i32, i32, float, float, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f,
  i32, i32, i32, i32, i32, i32, %struct.VertexDiffs,
  i32, i32, float
}

%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(read, argmem: readwrite)
declare <4 x float> @pbrt_bsdf_f_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.PbrtPtex = type { ptr, i64, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, ptr, ptr, ptr, ptr, ptr, ptr, ptr }
%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }

declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f) nounwind memory(read)
declare void @lml_test_record(ptr, i32)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_str_len(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)

declare void @pbrt_colorspace_init_builtins()
declare i16 @lml_f32_to_half(float)
declare float @lml_half_to_f32(i16)
declare float @pbrt_gamma(i32) memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare void @pbrt_mat4_identity(ptr)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @test_write_scene(ptr, ptr)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @lml_img_clone(ptr, ptr)
declare void @pbrt_goniometric_map(ptr)
declare void @lml_img_free(ptr)
declare i32 @lml_pfm_decode(ptr, i64, ptr)
declare i32 @lml_qoi_decode(ptr, i64, ptr)
declare i32 @lml_hdr_decode(ptr, i64, ptr)
declare i32 @lml_png_decode(ptr, i64, ptr)
declare i32 @pbrt_ply_read(ptr, ptr)

declare i32 @pbrt_bvh_build(ptr, ptr, i32)
declare i32 @pbrt_bvh_build_ex(ptr, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr)
declare void @pbrt_hlbvh_build(ptr, ptr, i32, ptr, i32, ptr, i32)
declare void @pbrt_kdtree_build(ptr, ptr, i32, ptr, i32, ptr, i32)
declare void @pbrt_bvh_free(ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

declare %struct.Bounds3f @pbrt_shape_bounds(ptr)
declare float @pbrt_shape_area(ptr)
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare void @pbrt_loopsubdiv_build(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr)
declare ptr @pbrt_compute_smooth_normals(ptr, i32, ptr, i32)
declare float @pbrt_vec3_len(%struct.Vec3f)

declare i32 @pbrt_measured_sss_preset(ptr, ptr, ptr)
declare float @pbrt_burley_s(float)
declare float @pbrt_burley_eval_sr(float, float, float)
declare float @pbrt_burley_sample_sr(float, float)
declare i32 @pbrt_measured_bsdf_load(ptr)
declare <4 x float> @pbrt_bsdf_f_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_bsdf_pdf_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>)

declare %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, i32)
declare %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f)
declare i32 @pbrt_ptex_open(ptr, ptr)
declare void @pbrt_ptex_free(ptr)

declare i32 @pbrt_realistic_lens_load(ptr, float, float)
declare void @pbrt_realistic_lens_set_diagonal(i32, float)
declare float @pbrt_realistic_lens_rear_z(i32)
declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.Ray @pbrt_camera_generate_ray_weighted(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr)
declare i32 @pbrt_bdpt_camera_sample_wi(ptr, ptr, %struct.Vec3f, %struct.Vec2f, ptr)
declare void @pbrt_bdpt_camera_pdf_we(ptr, ptr, %struct.Vec3f, %struct.Vec3f, ptr, ptr)
declare void @pbrt_realistic_lens_release(i32)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_free(ptr)

declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare void @pbrt_light_free(ptr)
declare <4 x float> @pbrt_light_le(ptr, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_infinite_origin_pdf(ptr, %struct.Vec3f, %struct.Vec3f) memory(read)
declare float @pbrt_portal_emission_pdf(ptr, %struct.Vec3f) memory(read)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)

declare i64 @pbrt_nanovdb_string_hash(ptr)
declare i32 @pbrt_nanovdb_read_file(ptr, ptr, ptr)
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr)
declare void @pbrt_medium_build_majorant(ptr)
declare void @pbrt_medium_free(ptr)
declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x float>)
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)

declare i32 @pbrt_display_parse_hostport(ptr, ptr, ptr)
declare i32 @pbrt_scene_format_to_buf(ptr, i32, ptr)

declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare float @pbrt_render_path_film(ptr)
declare void @pbrt_render_wavefront_film(ptr)

@g_p6_name = internal global ptr null, align 8
@g_p6_ok = internal global i32 1, align 4

@t_half = private unnamed_addr constant [31 x i8] c"phase6/half_float_overflow_fix\00", align 1
@t_io = private unnamed_addr constant [30 x i8] c"phase6/io_exr_ext_png_pfm_oob\00", align 1
@t_accel = private unnamed_addr constant [33 x i8] c"phase6/accel_hlbvh_kdtree_parity\00", align 1
@t_shapes = private unnamed_addr constant [31 x i8] c"phase6/bilinear_and_loopsubdiv\00", align 1
@t_mats = private unnamed_addr constant [34 x i8] c"phase6/materials_mix_sss_measured\00", align 1
@t_tex = private unnamed_addr constant [30 x i8] c"phase6/textures_proc_and_ptex\00", align 1
@t_camlt = private unnamed_addr constant [32 x i8] c"phase6/realistic_cam_and_lights\00", align 1
@t_nvdb = private unnamed_addr constant [26 x i8] c"phase6/nanovdb_medium_dda\00", align 1
@t_disp = private unnamed_addr constant [34 x i8] c"phase6/display_and_format_upgrade\00", align 1
@t_e2e = private unnamed_addr constant [34 x i8] c"phase6/e2e_scene_parse_and_render\00", align 1
@t_blp_error = private unnamed_addr constant [24 x i8] c"phase6/blp_error_bounds\00", align 1
@t_hot_blp = private unnamed_addr constant [32 x i8] c"phase6/hot_blp_cwbvh8_alpha_mix\00", align 1

@s_skin1 = private unnamed_addr constant [6 x i8] c"Skin1\00", align 1
@s_unk = private unnamed_addr constant [13 x i8] c"NoSuchPreset\00", align 1
@s_lh_ok = private unnamed_addr constant [16 x i8] c"localhost:14158\00", align 1
@s_ip_ok = private unnamed_addr constant [15 x i8] c"127.0.0.1:8080\00", align 1
@s_lh_bad = private unnamed_addr constant [13 x i8] c"l23456789:80\00", align 1
@s_ip_bad1 = private unnamed_addr constant [13 x i8] c"999.0.0.1:80\00", align 1
@s_ip_bad2 = private unnamed_addr constant [16 x i8] c"127.0.0.1:70000\00", align 1
@s_ip_bad3 = private unnamed_addr constant [12 x i8] c"127.0.0.1:0\00", align 1
@s_ip_bad4 = private unnamed_addr constant [10 x i8] c"127.0.0.1\00", align 1
@s_ip_bad5 = private unnamed_addr constant [14 x i8] c"127.0.0.1:80x\00", align 1

@s_pfm_sc = private unnamed_addr constant [13 x i8] c"PF\0A2 1\0A-2.0\0A\00", align 1
@s_lens_path = private unnamed_addr constant [23 x i8] c"build/test_p6_lens.dat\00", align 1
@s_lens_txt = private unnamed_addr constant [63 x i8] c"# test doublet with stop\0A50 5 1.5 30\0A0 2 1.0 20\0A-50 50 1.0 30\0A\00", align 1
@s_rc_wf_path = private unnamed_addr constant [25 x i8] c"build/test_p6_rc_wf.pbrt\00", align 1
@s_rc_wf_src = private unnamed_addr constant [419 x i8] c"Camera \22realistic\22 \22string lensfile\22 \22test_p6_lens.dat\22 \22float aperturediameter\22 10 \22float focusdistance\22 10\0ASampler \22independent\22 \22integer pixelsamples\22 16\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [ 1.0 1.0 1.0 ]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.5 0.3 ]\0ATranslate 0 0 4\0AShape \22sphere\22 \22float radius\22 1.0\0A\00", align 1
@s_fmt_path = private unnamed_addr constant [23 x i8] c"build/test_p6_fmt.pbrt\00", align 1
@s_fmt_ply = private unnamed_addr constant [17 x i8] c"build/mesh_1.ply\00", align 1
@s_fmt_src = private unnamed_addr constant [337 x i8] c"Film \22image\22 \22integer xresolution\22 [ 320 ] \22string filename\22 \22area\22\0AWorldBegin\0AAttributeBegin\0AMaterial \22matte\22 \22rgb reflectance\22 [ 0.5 0.5 0.5 ]\0AMaterial \22glass\22\0AAreaLightSource \22area\22 \22rgb L\22 [ 1 1 1 ]\0AShape \22trianglemesh\22 \22point3 P\22 [ 0 0 0 1 0 0 0 1 0 ] \22integer indices\22 [ 0 1 2 ] \22integer faceIndices\22 [ 17 ]\0AAttributeEnd\0AWorldEnd\0A\00"
@s_fmt_other = private unnamed_addr constant [64 x i8] c"Film \22image-preview\22\0AWorldBegin\0AAreaLightSource \22area-preview\22\0A\00"
@s_v3_film = private unnamed_addr constant [13 x i8] c"Film \22image\22\00"
@s_v3_area = private unnamed_addr constant [23 x i8] c"AreaLightSource \22area\22\00"
@s_rgb_film = private unnamed_addr constant [11 x i8] c"Film \22rgb\22\00"
@s_diffuse_area = private unnamed_addr constant [26 x i8] c"AreaLightSource \22diffuse\22\00"
@s_filename = private unnamed_addr constant [25 x i8] c"\22string filename\22 \22area\22\00"
@s_face_indices = private unnamed_addr constant [29 x i8] c"\22integer faceIndices\22 [ 17 ]\00"
@s_other_film = private unnamed_addr constant [21 x i8] c"Film \22image-preview\22\00"
@s_other_area = private unnamed_addr constant [31 x i8] c"AreaLightSource \22area-preview\22\00"
@s_diffuse = private unnamed_addr constant [19 x i8] c"Material \22diffuse\22\00"
@s_dielectric = private unnamed_addr constant [22 x i8] c"Material \22dielectric\22\00"
@s_worldend = private unnamed_addr constant [9 x i8] c"WorldEnd\00", align 1
@s_plymesh = private unnamed_addr constant [8 x i8] c"plymesh\00", align 1
@s_nvdb_path = private unnamed_addr constant [19 x i8] c"build/test_p6.nvdb\00", align 1
@s_density = private unnamed_addr constant [8 x i8] c"density\00", align 1

@p_ptx = private unnamed_addr constant [20 x i8] c"tests/data/test.ptx\00", align 1
@p_piz = private unnamed_addr constant [24 x i8] c"tests/data/comp_piz.exr\00", align 1
@p_dwaa = private unnamed_addr constant [42 x i8] c"../cs/tests/Pbrt.Tests/Data/dwaa-rgba.exr\00", align 1
@p_tiled = private unnamed_addr constant [50 x i8] c"../cs/tests/Pbrt.Tests/Data/dwaa-tiled-layers.exr\00", align 1
@p_mp = private unnamed_addr constant [42 x i8] c"../cs/tests/Pbrt.Tests/Data/multipart.exr\00", align 1
@p_bad_piz = private unnamed_addr constant [35 x i8] c"tests/data/comp_bad_bounds_piz.exr\00", align 1
@p_bad_inv = private unnamed_addr constant [23 x i8] c"tests/data/invalid.exr\00", align 1

@s_e2e_path = private unnamed_addr constant [25 x i8] c"build/test_p6_scene.pbrt\00", align 1
@s_e2e_src = private unnamed_addr constant [2008 x i8] c"Accelerator \22kdtree\22\0AFilm \22gbuffer\22 \22integer xresolution\22 8 \22integer yresolution\22 8 \22string filename\22 \22build/test_p6_out.exr\22\0ASampler \22halton\22 \22integer pixelsamples\22 4\0ALookAt 0 0 5  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0AWorldBegin\0AAttributeBegin\0ATranslate 0 0 3\0ALightSource \22goniometric\22 \22rgb I\22 [ 20 20 20 ]\0AAttributeEnd\0ALightSource \22infinite\22 \22string filename\22 \22../tests/data/env.exr\22 \22point3 portal\22 [ -2 -2 3  2 -2 3  2 2 3  -2 2 3 ]\0ATexture \22t_chk\22 \22spectrum\22 \22checkerboard\22 \22rgb tex1\22 [ 0.9 0.2 0.2 ] \22rgb tex2\22 [ 0.2 0.2 0.9 ]\0ATexture \22t_bil\22 \22spectrum\22 \22bilerp\22 \22rgb v00\22 [ 0 0 0 ] \22rgb v10\22 [ 1 0 0 ] \22rgb v01\22 [ 0 1 0 ] \22rgb v11\22 [ 1 1 1 ]\0ATexture \22t_scl\22 \22spectrum\22 \22scale\22 \22texture tex\22 \22t_chk\22 \22float scale\22 0.8\0ATexture \22t_mix\22 \22spectrum\22 \22mix\22 \22texture tex1\22 \22t_chk\22 \22texture tex2\22 \22t_bil\22 \22float amount\22 0.5\0ATexture \22t_fbm\22 \22spectrum\22 \22fbm\22 \22integer octaves\22 4 \22float roughness\22 0.5\0ATexture \22t_wrk\22 \22spectrum\22 \22wrinkled\22 \22integer octaves\22 4\0ATexture \22t_wnd\22 \22spectrum\22 \22windy\22\0ATexture \22t_mrb\22 \22spectrum\22 \22marble\22 \22integer octaves\22 4 \22float scale\22 1.0\0ATexture \22t_dot\22 \22spectrum\22 \22dots\22 \22rgb inside\22 [ 1 1 1 ] \22rgb outside\22 [ 0.1 0.1 0.1 ]\0ATexture \22t_dmx\22 \22spectrum\22 \22directionmix\22 \22rgb tex1\22 [ 1 0 0 ] \22rgb tex2\22 [ 0 0 1 ] \22vector3 dir\22 [ 0 1 0 ]\0ATexture \22t_ptx\22 \22spectrum\22 \22ptex\22 \22string filename\22 \22../tests/data/test.ptx\22\0AMakeNamedMaterial \22m1\22 \22string type\22 \22diffuse\22 \22texture reflectance\22 \22t_scl\22\0AMakeNamedMaterial \22m2\22 \22string type\22 \22subsurface\22 \22string name\22 \22Skin1\22 \22float roughness\22 0.1\0AMakeNamedMaterial \22m3\22 \22string type\22 \22measured\22\0AMakeNamedMedium \22nv\22 \22string type\22 \22nanovdb\22 \22string filename\22 \22test_p6.nvdb\22 \22rgb sigma_a\22 [ 0.1 0.1 0.1 ] \22rgb sigma_s\22 [ 0.5 0.5 0.5 ]\0AMaterial \22mix\22 \22string materials\22 [ \22m1\22 \22m2\22 ] \22float amount\22 0.5\0AShape \22bilinearmesh\22 \22point3 P\22 [ -1.5 -1.5 0  1.5 -1.5 0  -1.5 1.5 0  1.5 1.5 0 ]\0ANamedMaterial \22m3\22\0AShape \22loopsubdiv\22 \22integer levels\22 1 \22point3 P\22 [ 0 0 -1  1 0 -1  0 1 -1  0 0 -2 ] \22integer indices\22 [ 0 1 2  0 3 1  1 3 2  2 3 0 ]\0A\00", align 1

define internal void @p6_begin(ptr %name) nounwind {
entry:
  store ptr %name, ptr @g_p6_name, align 8
  store i32 1, ptr @g_p6_ok, align 4
  ret void
}

define internal void @p6_check(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %fail
ok:
  ret void
fail:
  store i32 0, ptr @g_p6_ok, align 4
  ret void
}

define internal void @p6_end() nounwind {
entry:
  %nm = load ptr, ptr @g_p6_name, align 8
  %ok = load i32, ptr @g_p6_ok, align 4
  call void @lml_test_record(ptr %nm, i32 %ok)
  ret void
}

define internal i1 @p6_near(float %a, float %b, float %eps) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %eps
  ret i1 %ok
}

define internal i1 @p6_is_finite(float %v) nounwind memory(none) {
entry:
  %d = fsub float %v, %v
  %ok = fcmp oeq float %d, 0.0
  ret i1 %ok
}

define internal i1 @p6_buf_contains(ptr %hay, i32 %hlen, ptr %needle) nounwind memory(read) {
entry:
  %nlen = call i32 @lml_str_len(ptr %needle)
  %bad = icmp sle i32 %nlen, 0
  %gt = icmp sgt i32 %nlen, %hlen
  %skip = or i1 %bad, %gt
  br i1 %skip, label %ret0, label %outer
outer:
  %lim = sub i32 %hlen, %nlen
  br label %oloop
oloop:
  %i = phi i32 [ 0, %outer ], [ %i1, %onext ]
  %odone = icmp sgt i32 %i, %lim
  br i1 %odone, label %ret0, label %iloop
iloop:
  %j = phi i32 [ 0, %oloop ], [ %j1, %istep ]
  %idone = icmp sge i32 %j, %nlen
  br i1 %idone, label %ret1, label %ichk
ichk:
  %ij = add i32 %i, %j
  %ij64 = sext i32 %ij to i64
  %j64 = sext i32 %j to i64
  %hp = getelementptr i8, ptr %hay, i64 %ij64
  %np = getelementptr i8, ptr %needle, i64 %j64
  %hc = load i8, ptr %hp, align 1
  %nc = load i8, ptr %np, align 1
  %eq = icmp eq i8 %hc, %nc
  br i1 %eq, label %istep, label %onext
istep:
  %j1 = add i32 %j, 1
  br label %iloop
onext:
  %i1 = add i32 %i, 1
  br label %oloop
ret1:
  ret i1 true
ret0:
  ret i1 false
}

; ============================================================================
; Test 1: Half-float overflow boundary fix
; ============================================================================

define internal void @t_p6_half() nounwind {
entry:
  call void @p6_begin(ptr @t_half)
  ; 65504.0 (0x477FE000) -> 0x7BFF (31743), NOT +Inf (0x7C00)
  %h_max = call i16 @lml_f32_to_half(float 65504.0)
  %k0 = icmp eq i16 %h_max, 31743
  call void @p6_check(i1 %k0)
  %rt_max = call float @lml_half_to_f32(i16 %h_max)
  %k1 = fcmp oeq float %rt_max, 65504.0
  call void @p6_check(i1 %k1)

  ; 0x477FEFFF (65519.996) -> 0x7BFF (still finite max half)
  %f_hi = bitcast i32 1199566847 to float
  %h_hi = call i16 @lml_f32_to_half(float %f_hi)
  %k2 = icmp eq i16 %h_hi, 31743
  call void @p6_check(i1 %k2)

  ; 0x477FF000 (65520.0) -> 0x7C00 (+Inf = 31744)
  %f_ov = bitcast i32 1199566848 to float
  %h_ov = call i16 @lml_f32_to_half(float %f_ov)
  %k3 = icmp eq i16 %h_ov, 31744
  call void @p6_check(i1 %k3)

  ; -65504.0 -> 0xFBFF (-1025 signed i16)
  %h_nmax = call i16 @lml_f32_to_half(float -65504.0)
  %k4 = icmp eq i16 %h_nmax, -1025
  call void @p6_check(i1 %k4)

  ; 1.0 -> 0x3C00 (15360)
  %h_one = call i16 @lml_f32_to_half(float 1.0)
  %k5 = icmp eq i16 %h_one, 15360
  call void @p6_check(i1 %k5)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 2: Canonical lib/io/exr.ll + exr_dwa.ll + PFM |scale| + malformed OOB
; ============================================================================

define internal void @t_p6_io() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %pfm_buf = alloca [64 x i8], align 4
  %bad_buf = alloca [32 x i8], align 4
  call void @p6_begin(ptr @t_io)

  ; 1. Canonical @pbrt_image_read on real PIZ, DWAA, Tiled, and Multipart EXRs
  %r_piz = call i32 @pbrt_image_read(ptr @p_piz, ptr %img)
  %kp0 = icmp ne i32 %r_piz, 0
  call void @p6_check(i1 %kp0)
  %w_piz = load i32, ptr %img, align 4
  %kp1 = icmp sgt i32 %w_piz, 0
  call void @p6_check(i1 %kp1)
  call void @lml_img_free(ptr %img)

  %r_dwa = call i32 @pbrt_image_read(ptr @p_dwaa, ptr %img)
  %kd0 = icmp ne i32 %r_dwa, 0
  call void @p6_check(i1 %kd0)
  %c_dwa_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %c_dwa = load i32, ptr %c_dwa_p, align 4
  %kd1 = icmp eq i32 %c_dwa, 5
  call void @p6_check(i1 %kd1)
  call void @lml_img_free(ptr %img)

  %r_til = call i32 @pbrt_image_read(ptr @p_tiled, ptr %img)
  %kt0 = icmp ne i32 %r_til, 0
  call void @p6_check(i1 %kt0)
  %w_til = load i32, ptr %img, align 4
  %c_til_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %c_til = load i32, ptr %c_til_p, align 4
  %kt1 = icmp sgt i32 %w_til, 0
  %kt2 = icmp eq i32 %c_til, 6
  call void @p6_check(i1 %kt1)
  call void @p6_check(i1 %kt2)
  call void @lml_img_free(ptr %img)

  %r_mp = call i32 @pbrt_image_read(ptr @p_mp, ptr %img)
  %km0 = icmp ne i32 %r_mp, 0
  call void @p6_check(i1 %km0)
  %w_mp = load i32, ptr %img, align 4
  %c_mp_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %c_mp = load i32, ptr %c_mp_p, align 4
  %km1 = icmp sgt i32 %w_mp, 0
  %km2 = icmp eq i32 %c_mp, 3
  call void @p6_check(i1 %km1)
  call void @p6_check(i1 %km2)
  call void @lml_img_free(ptr %img)

  ; Malformed EXRs must fail cleanly (return 0)
  %r_bp = call i32 @pbrt_image_read(ptr @p_bad_piz, ptr %img)
  %kbp = icmp eq i32 %r_bp, 0
  call void @p6_check(i1 %kbp)
  %r_bi = call i32 @pbrt_image_read(ptr @p_bad_inv, ptr %img)
  %kbi = icmp eq i32 %r_bi, 0
  call void @p6_check(i1 %kbi)

  ; 2. PFM |scale| = 2.0 (header "PF\n2 1\n-2.0\n" = 12 bytes + 6 floats = 24 bytes -> 36 bytes)
  call void @llvm.memcpy.p0.p0.i64(ptr %pfm_buf, ptr @s_pfm_sc, i64 12, i1 false)
  %pf0 = getelementptr i8, ptr %pfm_buf, i64 12
  %pf1 = getelementptr i8, ptr %pfm_buf, i64 16
  %pf2 = getelementptr i8, ptr %pfm_buf, i64 20
  %pf3 = getelementptr i8, ptr %pfm_buf, i64 24
  %pf4 = getelementptr i8, ptr %pfm_buf, i64 28
  %pf5 = getelementptr i8, ptr %pfm_buf, i64 32
  store float 0.25, ptr %pf0, align 1
  store float 0.5, ptr %pf1, align 1
  store float 0.75, ptr %pf2, align 1
  store float 1.0, ptr %pf3, align 1
  store float 0.0, ptr %pf4, align 1
  store float 0.5, ptr %pf5, align 1
  %r_pfm = call i32 @lml_pfm_decode(ptr %pfm_buf, i64 36, ptr %img)
  %kpf0 = icmp ne i32 %r_pfm, 0
  call void @p6_check(i1 %kpf0)
  %v_pfm0 = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 0, i32 1)
  %v_pfm1 = call float @lml_img_get_channel(ptr %img, i32 1, i32 0, i32 0, i32 1)
  %kpf1 = call i1 @p6_near(float %v_pfm0, float 0.5, float f0x3A83126F)
  %kpf2 = call i1 @p6_near(float %v_pfm1, float 2.0, float f0x3A83126F)
  call void @p6_check(i1 %kpf1)
  call void @p6_check(i1 %kpf2)
  call void @lml_img_free(ptr %img)

  ; 3. Malformed QOI / HDR / PNG truncated inputs must fail cleanly (return 0)
  call void @llvm.memset.p0.i64(ptr %bad_buf, i8 0, i64 32, i1 false)
  store i8 113, ptr %bad_buf, align 1 ; 'q'
  %q1 = getelementptr i8, ptr %bad_buf, i64 1
  %q2 = getelementptr i8, ptr %bad_buf, i64 2
  %q3 = getelementptr i8, ptr %bad_buf, i64 3
  store i8 111, ptr %q1, align 1
  store i8 105, ptr %q2, align 1
  store i8 102, ptr %q3, align 1
  %rq = call i32 @lml_qoi_decode(ptr %bad_buf, i64 16, ptr %img)
  %kq = icmp eq i32 %rq, 0
  call void @p6_check(i1 %kq)
  %rh = call i32 @lml_hdr_decode(ptr %bad_buf, i64 8, ptr %img)
  %kh = icmp eq i32 %rh, 0
  call void @p6_check(i1 %kh)
  %rp = call i32 @lml_png_decode(ptr %bad_buf, i64 16, ptr %img)
  %kp = icmp eq i32 %rp, 0
  call void @p6_check(i1 %kp)

  call void @p6_end()
  ret void
}

; ============================================================================
; Test 3: HLBVH & KdTree parity against SAH BVH (incl. split-plane axis ray)
; ============================================================================

define internal void @t_p6_accel() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %verts = alloca [8 x %struct.Vec3f], align 4
  %idxs = alloca [12 x i32], align 4
  %bvh_sah = alloca %struct.PbrtBVH, align 8
  %bvh_hl = alloca %struct.PbrtBVH, align 8
  %bvh_kd = alloca %struct.PbrtBVH, align 8
  %si0 = alloca %struct.SurfaceInteraction, align 4
  %si1 = alloca %struct.SurfaceInteraction, align 4
  %si2 = alloca %struct.SurfaceInteraction, align 4
  call void @p6_begin(ptr @t_accel)

  ; 2 quads: left [-2,0]x[-1,1] at z=0, right [0,2]x[-1,1] at z=-1
  %v0 = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float -1.0, float 0.0)
  %v1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %v2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %v3 = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float 1.0, float 0.0)
  %v4 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float -1.0)
  %v5 = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float -1.0, float -1.0)
  %v6 = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 1.0, float -1.0)
  %v7 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float -1.0)
  %vp0 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 0
  %vp1 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 1
  %vp2 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 2
  %vp3 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 3
  %vp4 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 4
  %vp5 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 5
  %vp6 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 6
  %vp7 = getelementptr [8 x %struct.Vec3f], ptr %verts, i64 0, i64 7
  store %struct.Vec3f %v0, ptr %vp0, align 4
  store %struct.Vec3f %v1, ptr %vp1, align 4
  store %struct.Vec3f %v2, ptr %vp2, align 4
  store %struct.Vec3f %v3, ptr %vp3, align 4
  store %struct.Vec3f %v4, ptr %vp4, align 4
  store %struct.Vec3f %v5, ptr %vp5, align 4
  store %struct.Vec3f %v6, ptr %vp6, align 4
  store %struct.Vec3f %v7, ptr %vp7, align 4

  %ip0 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 0
  %ip1 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 1
  %ip2 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 2
  %ip3 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 3
  %ip4 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 4
  %ip5 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 5
  %ip6 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 6
  %ip7 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 7
  %ip8 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 8
  %ip9 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 9
  %ip10 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 10
  %ip11 = getelementptr [12 x i32], ptr %idxs, i64 0, i64 11
  store i32 0, ptr %ip0, align 4
  store i32 1, ptr %ip1, align 4
  store i32 2, ptr %ip2, align 4
  store i32 0, ptr %ip3, align 4
  store i32 2, ptr %ip4, align 4
  store i32 3, ptr %ip5, align 4
  store i32 4, ptr %ip6, align 4
  store i32 5, ptr %ip7, align 4
  store i32 6, ptr %ip8, align 4
  store i32 4, ptr %ip9, align 4
  store i32 6, ptr %ip10, align 4
  store i32 7, ptr %ip11, align 4

  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 %msz, i1 false)
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  store i32 8, ptr %mf0, align 4
  store i32 4, ptr %mf1, align 4
  store ptr %verts, ptr %mf2, align 8
  store ptr %idxs, ptr %mf5, align 8

  %bszp = getelementptr %struct.PbrtBVH, ptr null, i64 1
  %bsz = ptrtoint ptr %bszp to i64
  call void @llvm.memset.p0.i64(ptr %bvh_sah, i8 0, i64 %bsz, i1 false)
  call void @llvm.memset.p0.i64(ptr %bvh_hl, i8 0, i64 %bsz, i1 false)
  call void @llvm.memset.p0.i64(ptr %bvh_kd, i8 0, i64 %bsz, i1 false)

  %ok_sah = call i32 @pbrt_bvh_build(ptr %bvh_sah, ptr %mesh, i32 1)
  call void @pbrt_hlbvh_build(ptr %bvh_hl, ptr %mesh, i32 1, ptr null, i32 0, ptr null, i32 0)
  call void @pbrt_kdtree_build(ptr %bvh_kd, ptr %mesh, i32 1, ptr null, i32 0, ptr null, i32 0)

  ; Ray 1: hits left quad at z=0 (t=5.0)
  %ro1 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 5.0)
  %rd1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %h0_1 = call i32 @pbrt_bvh_intersect(ptr %bvh_sah, %struct.Vec3f %ro1, %struct.Vec3f %rd1, float 100.0, ptr %si0)
  %h1_1 = call i32 @pbrt_bvh_intersect(ptr %bvh_hl, %struct.Vec3f %ro1, %struct.Vec3f %rd1, float 100.0, ptr %si1)
  %h2_1 = call i32 @pbrt_bvh_intersect(ptr %bvh_kd, %struct.Vec3f %ro1, %struct.Vec3f %rd1, float 100.0, ptr %si2)
  %ka0 = icmp eq i32 %h0_1, 1
  %ka1 = icmp eq i32 %h1_1, 1
  %ka2 = icmp eq i32 %h2_1, 1
  call void @p6_check(i1 %ka0)
  call void @p6_check(i1 %ka1)
  call void @p6_check(i1 %ka2)
  %t0_p = getelementptr %struct.SurfaceInteraction, ptr %si0, i64 0, i32 8
  %t1_p = getelementptr %struct.SurfaceInteraction, ptr %si1, i64 0, i32 8
  %t2_p = getelementptr %struct.SurfaceInteraction, ptr %si2, i64 0, i32 8
  %t0_1 = load float, ptr %t0_p, align 4
  %t1_1 = load float, ptr %t1_p, align 4
  %t2_1 = load float, ptr %t2_p, align 4
  %kt1a = call i1 @p6_near(float %t1_1, float %t0_1, float f0x3A83126F)
  %kt1b = call i1 @p6_near(float %t2_1, float %t0_1, float f0x3A83126F)
  call void @p6_check(i1 %kt1a)
  call void @p6_check(i1 %kt1b)

  ; Ray 2: right quad at z=-1 (t=6.0)
  %ro2 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 5.0)
  %h0_2 = call i32 @pbrt_bvh_intersect(ptr %bvh_sah, %struct.Vec3f %ro2, %struct.Vec3f %rd1, float 100.0, ptr %si0)
  %h1_2 = call i32 @pbrt_bvh_intersect(ptr %bvh_hl, %struct.Vec3f %ro2, %struct.Vec3f %rd1, float 100.0, ptr %si1)
  %h2_2 = call i32 @pbrt_bvh_intersect(ptr %bvh_kd, %struct.Vec3f %ro2, %struct.Vec3f %rd1, float 100.0, ptr %si2)
  %kb0 = icmp eq i32 %h0_2, 1
  %kb1 = icmp eq i32 %h1_2, 1
  %kb2 = icmp eq i32 %h2_2, 1
  call void @p6_check(i1 %kb0)
  call void @p6_check(i1 %kb1)
  call void @p6_check(i1 %kb2)
  %t2_2 = load float, ptr %t2_p, align 4
  %kt2 = call i1 @p6_near(float %t2_2, float 6.0, float f0x3A83126F)
  call void @p6_check(i1 %kt2)

  ; Ray 3: axis-aligned ray right ON the x=0 split plane (0.0 * Inf NaN hazard test!)
  %ro3 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %p0_3 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_sah, %struct.Vec3f %ro3, %struct.Vec3f %rd1, float 100.0)
  %p1_3 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_hl, %struct.Vec3f %ro3, %struct.Vec3f %rd1, float 100.0)
  %p2_3 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_kd, %struct.Vec3f %ro3, %struct.Vec3f %rd1, float 100.0)
  %kc0 = icmp eq i32 %p1_3, %p0_3
  %kc1 = icmp eq i32 %p2_3, %p0_3
  call void @p6_check(i1 %kc0)
  call void @p6_check(i1 %kc1)

  ; Ray 4: miss
  %ro4 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 10.0, float 5.0)
  %m1 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_hl, %struct.Vec3f %ro4, %struct.Vec3f %rd1, float 100.0)
  %m2 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_kd, %struct.Vec3f %ro4, %struct.Vec3f %rd1, float 100.0)
  %km_1 = icmp eq i32 %m1, 0
  %km_2 = icmp eq i32 %m2, 0
  call void @p6_check(i1 %km_1)
  call void @p6_check(i1 %km_2)

  ; Ray 5: AABB-grazing axis-aligned ray at x=-2.0 (left quad boundary: tests kd_ray_box 0*Inf NaN fix!)
  %ro5 = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float 0.0, float 5.0)
  %g1 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_kd, %struct.Vec3f %ro5, %struct.Vec3f %rd1, float 100.0)
  %kg0 = icmp eq i32 %g1, 1
  call void @p6_check(i1 %kg0)

  ; Ray 6: Zero-direction vignetted ray must cleanly miss on SAH, HLBVH, and KdTree
  %rd0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %z0 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_sah, %struct.Vec3f %ro1, %struct.Vec3f %rd0, float 100.0)
  %z1 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_hl, %struct.Vec3f %ro1, %struct.Vec3f %rd0, float 100.0)
  %z2 = call i32 @pbrt_bvh_intersect_p(ptr %bvh_kd, %struct.Vec3f %ro1, %struct.Vec3f %rd0, float 100.0)
  %kz0 = icmp eq i32 %z0, 0
  %kz1 = icmp eq i32 %z1, 0
  %kz2 = icmp eq i32 %z2, 0
  call void @p6_check(i1 %kz0)
  call void @p6_check(i1 %kz1)
  call void @p6_check(i1 %kz2)

  call void @pbrt_bvh_free(ptr %bvh_sah)
  call void @pbrt_bvh_free(ptr %bvh_hl)
  call void @pbrt_bvh_free(ptr %bvh_kd)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 4: BilinearPatch & LoopSubdiv
; ============================================================================

define internal void @t_p6_shapes() nounwind {
entry:
  %sh = alloca %struct.PbrtShape, align 16
  %bpd = alloca %struct.BilinearPatchData, align 8
  %si = alloca %struct.SurfaceInteraction, align 4
  %tet_v = alloca [4 x %struct.Vec3f], align 4
  %tet_i = alloca [12 x i32], align 4
  %ov = alloca ptr, align 8
  %onv = alloca i32, align 4
  %oi = alloca ptr, align 8
  %oni = alloca i32, align 4
  call void @p6_begin(ptr @t_shapes)

  ; Warped bilinear patch: p00=(-1,-1,0), p10=(1,-1,0), p01=(-1,1,0), p11=(1,1,0.5)
  %bpdszp = getelementptr %struct.BilinearPatchData, ptr null, i64 1
  %bpdsz = ptrtoint ptr %bpdszp to i64
  call void @llvm.memset.p0.i64(ptr %bpd, i8 0, i64 %bpdsz, i1 false)
  %p00 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 0.0)
  %p01 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float 0.0)
  %p10 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 0.0)
  %p11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.5)
  %bd0 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 0
  %bd1 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 1
  %bd2 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 2
  %bd3 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 3
  store %struct.Vec3f %p00, ptr %bd0, align 4
  store %struct.Vec3f %p01, ptr %bd1, align 4
  store %struct.Vec3f %p10, ptr %bd2, align 4
  store %struct.Vec3f %p11, ptr %bd3, align 4

  %shszp = getelementptr %struct.PbrtShape, ptr null, i64 1
  %shsz = ptrtoint ptr %shszp to i64
  call void @llvm.memset.p0.i64(ptr %sh, i8 0, i64 %shsz, i1 false)
  %sf0 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 0
  %sf8 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 8
  store i32 3, ptr %sf0, align 4
  store ptr %bpd, ptr %sf8, align 8

  %bnd = call %struct.Bounds3f @pbrt_shape_bounds(ptr %sh)
  %bmaxz = extractvalue %struct.Bounds3f %bnd, 1, 2
  %kb0 = call i1 @p6_near(float %bmaxz, float 0.5, float f0x3A83126F)
  call void @p6_check(i1 %kb0)
  %area = call float @pbrt_shape_area(ptr %sh)
  %kb1 = fcmp ogt float %area, 3.5
  call void @p6_check(i1 %kb1)

  ; Center ray (0,0,5) -> (0,0,-1) hits at u=0.5, v=0.5, z = 0.25*0.5 = 0.125 -> t = 4.875
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %kb2 = icmp eq i32 %hit, 1
  call void @p6_check(i1 %kb2)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %th = load float, ptr %tp, align 4
  %kb3 = call i1 @p6_near(float %th, float 4.875, float f0x3A83126F)
  call void @p6_check(i1 %kb3)
  %uvp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %uh = extractvalue %struct.Vec2f %uv, 0
  %vh = extractvalue %struct.Vec2f %uv, 1
  %kb4 = call i1 @p6_near(float %uh, float 0.5, float f0x3A83126F)
  %kb5 = call i1 @p6_near(float %vh, float 0.5, float f0x3A83126F)
  call void @p6_check(i1 %kb4)
  call void @p6_check(i1 %kb5)

  ; Miss ray
  %rom = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float 5.0)
  %miss = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %rom, %struct.Vec3f %rd, float 100.0)
  %kb6 = icmp eq i32 %miss, 0
  call void @p6_check(i1 %kb6)

  ; LoopSubdiv on tetrahedron (4 verts, 4 tris) -> levels=2 => 64 tris (192 indices)
  %tv0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %tv1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %tv2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %tv3 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %tvp0 = getelementptr [4 x %struct.Vec3f], ptr %tet_v, i64 0, i64 0
  %tvp1 = getelementptr [4 x %struct.Vec3f], ptr %tet_v, i64 0, i64 1
  %tvp2 = getelementptr [4 x %struct.Vec3f], ptr %tet_v, i64 0, i64 2
  %tvp3 = getelementptr [4 x %struct.Vec3f], ptr %tet_v, i64 0, i64 3
  store %struct.Vec3f %tv0, ptr %tvp0, align 4
  store %struct.Vec3f %tv1, ptr %tvp1, align 4
  store %struct.Vec3f %tv2, ptr %tvp2, align 4
  store %struct.Vec3f %tv3, ptr %tvp3, align 4
  %tip0 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 0
  %tip1 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 1
  %tip2 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 2
  %tip3 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 3
  %tip4 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 4
  %tip5 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 5
  %tip6 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 6
  %tip7 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 7
  %tip8 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 8
  %tip9 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 9
  %tip10 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 10
  %tip11 = getelementptr [12 x i32], ptr %tet_i, i64 0, i64 11
  store i32 0, ptr %tip0, align 4
  store i32 2, ptr %tip1, align 4
  store i32 1, ptr %tip2, align 4
  store i32 0, ptr %tip3, align 4
  store i32 1, ptr %tip4, align 4
  store i32 3, ptr %tip5, align 4
  store i32 1, ptr %tip6, align 4
  store i32 2, ptr %tip7, align 4
  store i32 3, ptr %tip8, align 4
  store i32 2, ptr %tip9, align 4
  store i32 0, ptr %tip10, align 4
  store i32 3, ptr %tip11, align 4

  call void @pbrt_loopsubdiv_build(ptr %tet_v, i32 4, ptr %tet_i, i32 12, i32 2, ptr %ov, ptr %onv, ptr %oi, ptr %oni)
  %lv_nv = load i32, ptr %onv, align 4
  %lv_ni = load i32, ptr %oni, align 4
  %ov_p = load ptr, ptr %ov, align 8
  %oi_p = load ptr, ptr %oi, align 8
  %kl0 = icmp eq i32 %lv_ni, 192
  %kl1 = icmp sgt i32 %lv_nv, 10
  call void @p6_check(i1 %kl0)
  call void @p6_check(i1 %kl1)
  ; Smooth normals must be unit length
  %on_p = call ptr @pbrt_compute_smooth_normals(ptr %ov_p, i32 %lv_nv, ptr %oi_p, i32 %lv_ni)
  %kn_ok = icmp ne ptr %on_p, null
  call void @p6_check(i1 %kn_ok)
  %n0_v = load %struct.Vec3f, ptr %on_p, align 4
  %n0_len = call float @pbrt_vec3_len(%struct.Vec3f %n0_v)
  %kn_u = call i1 @p6_near(float %n0_len, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %kn_u)
  call void @lml_free(ptr %on_p)
  call void @lml_free(ptr %ov_p)
  call void @lml_free(ptr %oi_p)

  ; Empty mesh edge case (0 indices) and OOB vertex index must not crash
  call void @pbrt_loopsubdiv_build(ptr %tet_v, i32 4, ptr %tet_i, i32 0, i32 2, ptr %ov, ptr %onv, ptr %oi, ptr %oni)
  %e_ni = load i32, ptr %oni, align 4
  %e_ov = load ptr, ptr %ov, align 8
  %e_oi = load ptr, ptr %oi, align 8
  %kl2 = icmp eq i32 %e_ni, 0
  call void @p6_check(i1 %kl2)
  call void @lml_free(ptr %e_ov)
  call void @lml_free(ptr %e_oi)

  store i32 99, ptr %tip2, align 4
  call void @pbrt_loopsubdiv_build(ptr %tet_v, i32 4, ptr %tet_i, i32 12, i32 1, ptr %ov, ptr %onv, ptr %oi, ptr %oni)
  %oob_ni = load i32, ptr %oni, align 4
  %kl3 = icmp eq i32 %oob_ni, 0
  call void @p6_check(i1 %kl3)

  call void @p6_end()
  ret void
}

; ============================================================================
; Test 5: Subsurface (Burley + Presets), MeasuredBSDF, MixMaterial (amt=0/0.5/1)
; ============================================================================

define internal void @t_p6_mats() nounwind {
entry:
  %sss_prep = alloca %struct.PbrtPreparedBSDF, align 32
  %sa = alloca %struct.Vec3f, align 4
  %ss = alloca %struct.Vec3f, align 4
  %mats = alloca [5 x %struct.PbrtMaterial], align 8
  %mtex = alloca %struct.PbrtTexture, align 8
  call void @p6_begin(ptr @t_mats)

  ; Measured SSS presets
  %ok_sk = call i32 @pbrt_measured_sss_preset(ptr @s_skin1, ptr %sa, ptr %ss)
  %no_uk = call i32 @pbrt_measured_sss_preset(ptr @s_unk, ptr %sa, ptr %ss)
  %km0 = icmp eq i32 %ok_sk, 1
  %km1 = icmp eq i32 %no_uk, 0
  call void @p6_check(i1 %km0)
  call void @p6_check(i1 %km1)
  ; Construct the original decimal coefficients at the active precision.
  ; A binary32 table widened for FP64 loses bits in all six Skin1 channels.
  %sa_v = load %struct.Vec3f, ptr %sa, align 4
  %ss_v = load %struct.Vec3f, ptr %ss, align 4
  %sa_r = extractvalue %struct.Vec3f %sa_v, 0
  %sa_r_ref = fdiv float 32.0, 1000.0
  %sa_r_exact = fcmp oeq float %sa_r, %sa_r_ref
  call void @p6_check(i1 %sa_r_exact)
  %sa_g = extractvalue %struct.Vec3f %sa_v, 1
  %sa_g_ref = fdiv float 17.0, 100.0
  %sa_g_exact = fcmp oeq float %sa_g, %sa_g_ref
  call void @p6_check(i1 %sa_g_exact)
  %sa_b = extractvalue %struct.Vec3f %sa_v, 2
  %sa_b_ref = fdiv float 48.0, 100.0
  %sa_b_exact = fcmp oeq float %sa_b, %sa_b_ref
  call void @p6_check(i1 %sa_b_exact)
  %ss_r = extractvalue %struct.Vec3f %ss_v, 0
  %ss_r_ref = fdiv float 74.0, 100.0
  %ss_r_exact = fcmp oeq float %ss_r, %ss_r_ref
  call void @p6_check(i1 %ss_r_exact)
  %ss_g = extractvalue %struct.Vec3f %ss_v, 1
  %ss_g_ref = fdiv float 88.0, 100.0
  %ss_g_exact = fcmp oeq float %ss_g, %ss_g_ref
  call void @p6_check(i1 %ss_g_exact)
  %ss_b = extractvalue %struct.Vec3f %ss_v, 2
  %ss_b_ref = fdiv float 101.0, 100.0
  %ss_b_exact = fcmp oeq float %ss_b, %ss_b_ref
  call void @p6_check(i1 %ss_b_exact)

  ; Burley s(0.8) = 1.05, R(r) > 0, sample_sr > 0
  %bs08 = call float @pbrt_burley_s(float f0x3F4CCCCD)
  %kb0 = call i1 @p6_near(float %bs08, float f0x3F866666, float f0x3A83126F)
  call void @p6_check(i1 %kb0)
  %br = call float @pbrt_burley_eval_sr(float f0x3F4CCCCD, float f0x3C23D70A, float f0x3BA3D70A)
  %bsr = call float @pbrt_burley_sample_sr(float f0x3C23D70A, float 0.5)
  %kb1 = fcmp ogt float %br, 0.0
  %kb2 = fcmp ogt float %bsr, 0.0
  call void @p6_check(i1 %kb1)
  call void @p6_check(i1 %kb2)

  ; Setup materials[0..4]: 0=DiffRed, 1=DiffBlue, 2=Mix(0,1), 3=Subsurface, 4=Measured
  %mszp = getelementptr [5 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)

  %m0 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 0
  %m1 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1
  %m2 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2
  %m3 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 3
  %m4 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 4

  ; m0: diffuse red (0.8, 0.1, 0.1)
  %m0_t0 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 1
  %m0_c0 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 4
  store i32 -1, ptr %m0_t0, align 4
  %red = call %struct.Vec3f @pbrt_vec3_make(float f0x3F4CCCCD, float f0x3DCCCCCD, float f0x3DCCCCCD)
  store %struct.Vec3f %red, ptr %m0_c0, align 4

  ; m1: diffuse blue (0.1, 0.1, 0.8)
  %m1_t0 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 1
  %m1_c0 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 4
  store i32 -1, ptr %m1_t0, align 4
  %blu = call %struct.Vec3f @pbrt_vec3_make(float f0x3DCCCCCD, float f0x3DCCCCCD, float f0x3F4CCCCD)
  store %struct.Vec3f %blu, ptr %m1_c0, align 4

  ; m2: mix(m0, m1)
  %m2_k = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 0
  %m2_a = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 1
  %m2_b = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 2
  %m2_t = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 3
  %m2_amt = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 7
  store i32 9, ptr %m2_k, align 4
  store i32 0, ptr %m2_a, align 4
  store i32 1, ptr %m2_b, align 4
  store i32 -1, ptr %m2_t, align 4
  store float 0.5, ptr %m2_amt, align 4

  ; m3: subsurface Skin1
  %m3_k = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 0
  %m3_c0 = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 4
  %m3_c1 = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 5
  %m3_r0 = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 7
  %m3_r1 = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 8
  %m3_et = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 9
  %m3_scale = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 10
  store float 1.0, ptr %m3_scale, align 4
  store i32 10, ptr %m3_k, align 4
  store %struct.Vec3f %sa_v, ptr %m3_c0, align 4
  store %struct.Vec3f %ss_v, ptr %m3_c1, align 4
  store float f0x3DCCCCCD, ptr %m3_r0, align 4
  store float f0x3DCCCCCD, ptr %m3_r1, align 4
  store float f0x3FAA3D71, ptr %m3_et, align 4

  ; m4: measured
  %mid_meas = call i32 @pbrt_measured_bsdf_load(ptr null)
  %km_ld = icmp sge i32 %mid_meas, 0
  call void @p6_check(i1 %km_ld)
  %m4_k = getelementptr %struct.PbrtMaterial, ptr %m4, i64 0, i32 0
  %m4_id = getelementptr %struct.PbrtMaterial, ptr %m4, i64 0, i32 1
  store i32 11, ptr %m4_k, align 4
  store i32 %mid_meas, ptr %m4_id, align 4

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dpdu = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %uv0 = insertvalue %struct.Vec2f undef, float 0.5, 0
  %uv = insertvalue %struct.Vec2f %uv0, float 0.5, 1
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.5, float 1.0)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -0.5, float 1.0)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)

  ; MixMaterial f/pdf/sample at amt=0.5 (verify MIS mixture consistency!) + amt=0.0/1.0
  %fm_half = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %avg_mh = call float @pbrt_spec_avg(<4 x float> %fm_half)
  %km3 = fcmp ogt float %avg_mh, 0.0
  call void @p6_check(i1 %km3)
  %smh = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.25, %struct.Vec2f %uv, <4 x float> %lams)
  %smh_f = extractvalue %struct.BSDFSample %smh, 0
  %smh_wi = extractvalue %struct.BSDFSample %smh, 1
  %smh_p = extractvalue %struct.BSDFSample %smh, 2
  %chk_f = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %smh_wi, <4 x float> %lams)
  %chk_p = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %smh_wi, <4 x float> %lams)
  %smh_fa = call float @pbrt_spec_avg(<4 x float> %smh_f)
  %chk_fa = call float @pbrt_spec_avg(<4 x float> %chk_f)
  %km_mis0 = call i1 @p6_near(float %smh_fa, float %chk_fa, float f0x3A83126F)
  %km_mis1 = call i1 @p6_near(float %smh_p, float %chk_p, float f0x3A83126F)
  call void @p6_check(i1 %km_mis0)
  call void @p6_check(i1 %km_mis1)

  store float 0.0, ptr %m2_amt, align 4
  %sm0 = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.0, %struct.Vec2f %uv, <4 x float> %lams)
  %sm0_p = extractvalue %struct.BSDFSample %sm0, 2
  %km4a = call i1 @p6_is_finite(float %sm0_p)
  %km4b = fcmp ogt float %sm0_p, 0.0
  call void @p6_check(i1 %km4a)
  call void @p6_check(i1 %km4b)

  store float 1.0, ptr %m2_amt, align 4
  %sm1 = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float f0x3F7FFFFF, %struct.Vec2f %uv, <4 x float> %lams)
  %sm1_p = extractvalue %struct.BSDFSample %sm1, 2
  %km5a = call i1 @p6_is_finite(float %sm1_p)
  %km5b = fcmp ogt float %sm1_p, 0.0
  call void @p6_check(i1 %km5a)
  call void @p6_check(i1 %km5b)

  ; Subsurface BSDF f/pdf/sample
  %fs_v = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %ps_v = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %ss_s = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.5, %struct.Vec2f %uv, <4 x float> %lams)
  %avg_fs = call float @pbrt_spec_avg(<4 x float> %fs_v)
  %sp_ss = extractvalue %struct.BSDFSample %ss_s, 2
  %ks0 = fcmp ogt float %avg_fs, 0.0
  %ks1 = fcmp ogt float %ps_v, 0.0
  %ks2 = fcmp ogt float %sp_ss, 0.0
  call void @p6_check(i1 %ks0)
  call void @p6_check(i1 %ks1)
  call void @p6_check(i1 %ks2)
  ; A transmissive surface sample must reach the separate BSSRDF probe.
  %ss_direction = extractvalue %struct.BSDFSample %ss_s, 1, 2
  %ss_trans = fcmp olt float %ss_direction, 0.0
  call void @p6_check(i1 %ss_trans)
  %ss_prepared = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 3, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %sss_prep)
  %ss_ready = icmp eq i32 %ss_prepared, 1
  call void @p6_check(i1 %ss_ready)
  %ss_cached = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %sss_prep, %struct.Vec3f %ns, %struct.Vec3f %dpdu, float 0.5, %struct.Vec2f %uv, <4 x float> %lams, i32 0)
  %ss_cached_pdf = extractvalue %struct.BSDFSample %ss_cached, 2
  %ss_same = fcmp oeq float %ss_cached_pdf, %sp_ss
  call void @p6_check(i1 %ss_same)
  ; Smooth Subsurface at grazing wo=(1,0,0) must not produce Inf/NaN
  store float 0.0, ptr %m3_r0, align 4
  store float 0.0, ptr %m3_r1, align 4
  %ss_f_smooth = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %ss_pdf_smooth = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %ss_avg_smooth = call float @pbrt_spec_avg(<4 x float> %ss_f_smooth)
  %ss_black = fcmp oeq float %ss_avg_smooth, 0.0
  %ss_delta = fcmp oeq float %ss_pdf_smooth, 0.0
  call void @p6_check(i1 %ss_black)
  call void @p6_check(i1 %ss_delta)
  %wo_gz = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %ss_gz = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 3, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_gz, float 0.0, %struct.Vec2f %uv, <4 x float> %lams)
  %ss_gz_f = extractvalue %struct.BSDFSample %ss_gz, 0
  %ss_gz_a = call float @pbrt_spec_avg(<4 x float> %ss_gz_f)
  %ks_gz = call i1 @p6_is_finite(float %ss_gz_a)
  call void @p6_check(i1 %ks_gz)

  ; Measured BSDF f/pdf/sample
  %fms_v = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 4, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %pms_v = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 4, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %sms_s = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 4, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.5, %struct.Vec2f %uv, <4 x float> %lams)
  %avg_fms = call float @pbrt_spec_avg(<4 x float> %fms_v)
  %sp_ms = extractvalue %struct.BSDFSample %sms_s, 2
  %kms0 = fcmp ogt float %avg_fms, 0.0
  %kms1 = fcmp ogt float %pms_v, 0.0
  %kms2 = fcmp ogt float %sp_ms, 0.0
  call void @p6_check(i1 %kms0)
  call void @p6_check(i1 %kms1)
  call void @p6_check(i1 %kms2)

  ; Regression (D3-H10 & D3-C8): Textured MixMaterial MIS PDF consistency + cyclic MixMaterial depth guard
  %tszp_m = getelementptr %struct.PbrtTexture, ptr null, i64 1
  %tsz_m = ptrtoint ptr %tszp_m to i64
  call void @llvm.memset.p0.i64(ptr %mtex, i8 0, i64 %tsz_m, i1 false)
  %mt_c = getelementptr %struct.PbrtTexture, ptr %mtex, i64 0, i32 2
  %v_amt = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 0.25)
  store %struct.Vec3f %v_amt, ptr %mt_c, align 4 ; Constant texture = 0.25
  store float f0x3DCCCCCD, ptr %m3_r0, align 4 ; restore glossy roughness on m3
  store float f0x3DCCCCCD, ptr %m3_r1, align 4
  store i32 0, ptr %m2_a, align 4 ; diffuse
  store i32 3, ptr %m2_b, align 4 ; glossy subsurface (different PDF!)
  store i32 0, ptr %m2_t, align 4 ; amount texture = tex 0 (0.25)
  store float 0.875, ptr %m2_amt, align 4 ; scalar amt intentionally disagrees (0.875)
  %smt = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 2, ptr %mtex, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.5, %struct.Vec2f %uv, <4 x float> %lams)
  %smt_wi = extractvalue %struct.BSDFSample %smt, 1
  %smt_p = extractvalue %struct.BSDFSample %smt, 2
  %chk_tp = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 2, ptr %mtex, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %smt_wi, <4 x float> %lams)
  %ktm_ok = call i1 @p6_near(float %smt_p, float %chk_tp, float f0x3A83126F)
  call void @p6_check(i1 %ktm_ok)

  ; Cyclic MixMaterial (m2 -> mix(m2, m2)): must terminate cleanly with 0 (no stack overflow!)
  store i32 2, ptr %m2_a, align 4
  store i32 2, ptr %m2_b, align 4
  store i32 -1, ptr %m2_t, align 4
  store float 0.5, ptr %m2_amt, align 4
  %fcyc = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %pcyc = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %scyc = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.5, %struct.Vec2f %uv, <4 x float> %lams)
  %fcyc_a = call float @pbrt_spec_avg(<4 x float> %fcyc)
  %scyc_p = extractvalue %struct.BSDFSample %scyc, 2
  %kcy0 = fcmp oeq float %fcyc_a, 0.0
  %kcy1 = fcmp oeq float %pcyc, 0.0
  %kcy2 = fcmp oeq float %scyc_p, 0.0
  call void @p6_check(i1 %kcy0)
  call void @p6_check(i1 %kcy1)
  call void @p6_check(i1 %kcy2)

  call void @p6_end()
  ret void
}

; ============================================================================
; Test 6: All 10 Procedural Textures (kinds 2..11) + Ptex (kind 12)
; ============================================================================

%struct.PbrtMIPMap = type { i32, i32, i32, float, ptr }
declare i32 @pbrt_mipmap_init(ptr, ptr, i32, i32, float)
declare void @pbrt_mipmap_free(ptr)
declare <4 x float> @pbrt_texture_albedo(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, i32, <4 x float>)
declare <4 x float> @pbrt_albedo_in_space(ptr, %struct.Vec3f, <4 x float>)
@t_image_scale = private unnamed_addr constant [26 x i8] c"phase6/image_albedo_scale\00"
@red_pixel = private constant [3 x i8] [i8 -1, i8 0, i8 0]
@red_image = private constant %struct.PbrtImage { i32 1, i32 1, i32 3, i32 0, i32 1, i32 0, ptr @red_pixel, i64 3 }

define internal void @t_p6_image_scale() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 16
  %tex = alloca [3 x %struct.PbrtTexture], align 16
  %data = alloca %struct.PbrtProcTexData, align 32
  call void @p6_begin(ptr @t_image_scale)
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr @red_image, i32 2, i32 1, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @p6_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  ; An external product can exceed one, even for a saturated red input.
  %factor = getelementptr %struct.PbrtTexture, ptr %tex, i64 1
  %scale = getelementptr %struct.PbrtTexture, ptr %tex, i64 2
  store %struct.PbrtTexture {i32 1, i32 0, %struct.Vec3f zeroinitializer, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null}, ptr %tex, align 8
  store %struct.PbrtTexture {i32 0, i32 0, %struct.Vec3f {float 2.0, float 2.0, float 2.0}, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null}, ptr %factor, align 8
  store %struct.PbrtTexture {i32 4, i32 0, %struct.Vec3f zeroinitializer, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null}, ptr %scale, align 8
  %img_slot = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 7
  %data_slot = getelementptr %struct.PbrtTexture, ptr %scale, i64 0, i32 8
  store ptr %mm, ptr %img_slot, align 8
  store ptr %data, ptr %data_slot, align 8
  store %struct.PbrtProcTexData zeroinitializer, ptr %data, align 32
  %b = getelementptr %struct.PbrtProcTexData, ptr %data, i64 0, i32 1
  %b0 = getelementptr %struct.PbrtProcTexData, ptr %data, i64 0, i32 5
  store i32 -1, ptr %b, align 4
  store %struct.Vec3f {float 2.0, float 2.0, float 2.0}, ptr %b0, align 4
  %cs = call ptr @pbrt_colorspace_for_image(i32 1)
  %wl = fadd <4 x float> zeroinitializer, <float 420.0, float 510.0, float 610.0, float 700.0>
  %red = call <4 x float> @pbrt_albedo_in_space(ptr %cs, %struct.Vec3f {float 1.0, float 0.0, float 0.0}, <4 x float> %wl)
  %img = call <4 x float> @pbrt_texture_albedo(ptr %tex, i32 2, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.5, float 0.5}, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %twice = fadd <4 x float> %red, %red
  %same = fcmp oeq <4 x float> %img, %twice
  %bits = bitcast <4 x i1> %same to i4
  %match = icmp eq i4 %bits, -1
  call void @p6_check(i1 %match)

  ; A constant spectrum (not an image) keeps its spectral multiplier.
  store %struct.PbrtTexture {i32 0, i32 0, %struct.Vec3f {float 1.0, float 0.0, float 0.0}, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null}, ptr %tex, align 8
  store i32 1, ptr %b, align 4
  %dyn = call <4 x float> @pbrt_texture_albedo(ptr %tex, i32 2, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.5, float 0.5}, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %dyn_eq = fcmp oeq <4 x float> %dyn, %twice
  %dyn_bits = bitcast <4 x i1> %dyn_eq to i4
  %dyn_ok = icmp eq i4 %dyn_bits, -1
  call void @p6_check(i1 %dyn_ok)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @p6_end()
  ret void
}

@t_patterns = private unnamed_addr constant [28 x i8] c"phase6/transformed_patterns\00"
@s_patterns = private unnamed_addr constant [29 x i8] c"tests/data/pattern-grid.pbrt\00"
; v4 CPU Evaluate at the same point, normal, UV and screen footprint.
@pattern_values = private unnamed_addr constant [17 x float] [
  float f0x3EDCE427, ; direction-float
  float f0xC136F230, ; bilerp-uv-float
  float f0xC0DA6B33, ; bilerp-planar-float
  float f0x3F5A70C1, ; bilerp-spherical-float
  float f0xBFC2554B, ; bilerp-cylindrical-float
  float f0x3D8F5C29, ; dots-planar-float
  float f0x3D8F5C29, ; dots-uv-float
  float f0x3ED63B16, ; checkerboard-planar-float
  float f0x3E11A260, ; checkerboard-cylindrical-float
  float f0x3D8F5C29, ; checkerboard-spherical-float
  float f0x3E11A260, ; checker3-float
  float f0x3EFAFA07, ; wrinkled
  float f0xBE90BAB8, ; fbm
  float f0x3FC00000, ; mix
  float f0x3F56BFCA, ; marble
  float f0x3EF69C27, ; direction-spectrum
  float f0x4096D050 ; bilerp-planar-spectrum
]

declare float @pbrt_proc_tex_eval_float_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, i32)

@t_image_invert = private unnamed_addr constant [20 x i8] c"phase6/image_invert\00"
@s_image_invert = private unnamed_addr constant [29 x i8] c"tests/data/image-invert.pbrt\00"

; CPU v4 FloatImageTexture and SpectrumImageTexture at the center of
; tex8.png. This is a bilinear average across four distinct texels.
define internal void @check_image_product(ptr %texs, i32 %id, ptr %cs, <4 x float> %wl, <4 x float> %expected) nounwind {
entry:
  %uv = insertvalue %struct.Vec2f {float 0.5, float 0.0}, float 0.5, 1
  %s = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 %id, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %eq = fcmp oeq <4 x float> %s, %expected
  %bits = bitcast <4 x i1> %eq to i4
  %ok = icmp eq i4 %bits, -1
  call void @p6_check(i1 %ok)
  ret void
}

define internal void @t_p6_image_invert() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_image_invert)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_image_invert, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %count = load i32, ptr %np, align 4
  %enough = icmp eq i32 %count, 32
  %parsed = and i1 %ok, %enough
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %probe, label %done
probe:
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %tp, align 8
  %m0 = getelementptr %struct.PbrtTexture, ptr %texs, i64 0, i32 7
  %m1 = getelementptr %struct.PbrtTexture, ptr %texs, i64 1, i32 7
  %first = load ptr, ptr %m0, align 8
  %second = load ptr, ptr %m1, align 8
  %loaded = icmp ne ptr %first, null
  %shared = icmp eq ptr %first, %second
  %cached = and i1 %loaded, %shared
  call void @p6_check(i1 %cached)
  %uv = insertvalue %struct.Vec2f {float 0.5, float 0.0}, float 0.5, 1
  %plain = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %plain_ok = fcmp oeq float %plain, f0x3F345F09
  call void @p6_check(i1 %plain_ok)
  %opposite = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 2, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %opposite_ok = fcmp oeq float %opposite, f0x3E9741EE
  call void @p6_check(i1 %opposite_ok)
  %half = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 4, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %half_ok = fcmp oeq float %half, f0x3F25D07C
  call void @p6_check(i1 %half_ok)
  %clipped = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 6, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %clipped_ok = fcmp oeq float %clipped, 0.0
  call void @p6_check(i1 %clipped_ok)
  %negative = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 8, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %negative_ok = fcmp oeq float %negative, f0x3FDA2F84
  call void @p6_check(i1 %negative_ok)
  %blend = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 13, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %blend_ok = fcmp oeq float %blend, f0x3EF17173
  call void @p6_check(i1 %blend_ok)
  ; Spectrum color is inverted and clamped per channel before upsampling.
  %rgb = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 10, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv)
  %red = extractvalue %struct.Vec3f %rgb, 0
  %green = extractvalue %struct.Vec3f %rgb, 1
  %blue = extractvalue %struct.Vec3f %rgb, 2
  %red_ok = fcmp oeq float %red, f0x3DC3C3C0
  %green_ok = fcmp oeq float %green, 0.0
  %blue_ok = fcmp oeq float %blue, 0.0
  call void @p6_check(i1 %red_ok)
  call void @p6_check(i1 %green_ok)
  call void @p6_check(i1 %blue_ok)
  %cs = call ptr @pbrt_colorspace_for_image(i32 1)
  %wl = fadd <4 x float> zeroinitializer, <float 420.0, float 510.0, float 610.0, float 700.0>
  %color = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 10, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %color_eq = fcmp oeq <4 x float> %color, <float f0x3A8A0500, float f0x3B5AC200, float f0x3D04CB50, float f0x3F666CEC>
  %color_bits = bitcast <4 x i1> %color_eq to i4
  %color_ok = icmp eq i4 %color_bits, -1
  call void @p6_check(i1 %color_ok)
  %white = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 12, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %white_eq = fcmp oeq <4 x float> %white, <float 1.0, float 1.0, float 1.0, float 1.0>
  %white_bits = bitcast <4 x i1> %white_eq to i4
  %white_ok = icmp eq i4 %white_bits, -1
  call void @p6_check(i1 %white_ok)
  ; The image's own multiplier produces white. Every separate product
  ; multiplies the original spectrum after conversion.
  %base = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 14, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> %wl)
  %double_base = fadd <4 x float> %base, %base
  %double_color = fadd <4 x float> %color, %color
  call void @check_image_product(ptr %texs, i32 16, ptr %cs, <4 x float> %wl, <4 x float> %white)
  call void @check_image_product(ptr %texs, i32 19, ptr %cs, <4 x float> %wl, <4 x float> %double_base)
  call void @check_image_product(ptr %texs, i32 20, ptr %cs, <4 x float> %wl, <4 x float> %double_base)
  call void @check_image_product(ptr %texs, i32 21, ptr %cs, <4 x float> %wl, <4 x float> %double_base)
  call void @check_image_product(ptr %texs, i32 22, ptr %cs, <4 x float> %wl, <4 x float> zeroinitializer)
  call void @check_image_product(ptr %texs, i32 23, ptr %cs, <4 x float> %wl, <4 x float> %double_color)
  call void @check_image_product(ptr %texs, i32 30, ptr %cs, <4 x float> %wl, <4 x float> zeroinitializer)
  %double_half = fadd float %half, %half
  br label %scales
scales:
  ; Scalar products 24 through 27 use both operand orders.
  %idx = phi i32 [ 24, %probe ], [ %next, %scales ]
  %value = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 %idx, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %same = fcmp oeq float %value, %double_half
  call void @p6_check(i1 %same)
  %next = add nuw nsw i32 %idx, 1
  %more = icmp ult i32 %next, 28
  br i1 %more, label %scales, label %zeros
zeros:
  %fixed0 = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 28, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %dynamic0 = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 31, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0)
  %fixed_ok = fcmp oeq float %fixed0, 0.0
  %dynamic_ok = fcmp oeq float %dynamic0, 0.0
  call void @p6_check(i1 %fixed_ok)
  call void @p6_check(i1 %dynamic_ok)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

define internal void @t_p6_patterns() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_patterns)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_patterns, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %count = load i32, ptr %np, align 4
  %enough = icmp eq i32 %count, 17
  %parsed = and i1 %ok, %enough
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %setup, label %done
setup:
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %tp, align 8
  %cs = call ptr @pbrt_colorspace_for_image(i32 1)
  %p = call %struct.Vec3f @pbrt_vec3_make(float -1.5, float -0.875, float -1.75)
  %nx = fdiv float 3.0, 5.0
  %nz = fdiv float 4.0, 5.0
  %n = call %struct.Vec3f @pbrt_vec3_make(float %nx, float 0.0, float %nz)
  %uv = insertvalue %struct.Vec2f { float 0.4375, float 0.0 }, float -0.4375, 1
  %d0 = insertvalue %struct.TextureDiffs zeroinitializer, <4 x float> <float 0.015625, float -0.0078125, float 0.03125, float 0.015625>, 0
  %d1 = insertvalue %struct.TextureDiffs %d0, %struct.Vec3f {float 0.015625, float 0.015625, float -0.0078125}, 1
  %d = insertvalue %struct.TextureDiffs %d1, %struct.Vec3f {float 0.015625, float -0.03125, float 0.015625}, 2
  br label %loop
loop:
  %i = phi i32 [ 0, %setup ], [ %next, %check ]
  %is_float = icmp ult i32 %i, 14
  br i1 %is_float, label %scalar, label %spectrum
scalar:
  %f = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 %i, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %d, i32 0)
  br label %check
spectrum:
  %v = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 %i, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %d, i32 0, <4 x float> <float 420.0, float 510.0, float 610.0, float 700.0>)
  %blue = extractelement <4 x float> %v, i32 0
  br label %check
check:
  %value = phi float [ %f, %scalar ], [ %blue, %spectrum ]
  %ep = getelementptr [17 x float], ptr @pattern_values, i64 0, i32 %i
  %expected = load float, ptr %ep, align 4
  %equal = fcmp oeq float %value, %expected
  call void @p6_check(i1 %equal)
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, 17
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

define internal void @t_p6_tex() nounwind {
entry:
  %texs = alloca [12 x %struct.PbrtTexture], align 8
  %pdata = alloca [10 x %struct.PbrtProcTexData], align 16
  %ptex = alloca %struct.PbrtPtex, align 8
  %dm_mat = alloca %struct.PbrtMaterial, align 8
  %dm_si = alloca %struct.SurfaceInteraction, align 16
  %dm_ray = alloca %struct.PbrtRayDiff, align 16
  call void @p6_begin(ptr @t_tex)

  %tszp = getelementptr [12 x %struct.PbrtTexture], ptr null, i64 1
  %tsz = ptrtoint ptr %tszp to i64
  call void @llvm.memset.p0.i64(ptr %texs, i8 0, i64 %tsz, i1 false)
  %pdszp = getelementptr [10 x %struct.PbrtProcTexData], ptr null, i64 1
  %pdsz = ptrtoint ptr %pdszp to i64
  call void @llvm.memset.p0.i64(ptr %pdata, i8 0, i64 %pdsz, i1 false)

  %c00 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %c11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %cred = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %cblu = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)

  ; Init texs[0..9] as kinds 2..11 with uscale=1, vscale=1 and pdata[0..9]
  br label %init_t
init_t:
  %ti = phi i32 [ 0, %entry ], [ %ti1, %init_t ]
  %ti64 = sext i32 %ti to i64
  %tp = getelementptr [12 x %struct.PbrtTexture], ptr %texs, i64 0, i64 %ti64
  %dp = getelementptr [10 x %struct.PbrtProcTexData], ptr %pdata, i64 0, i64 %ti64
  %tk = add i32 %ti, 2
  %tkp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %tusp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %tvsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %texp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 8
  store i32 %tk, ptr %tkp, align 4
  store float 1.0, ptr %tusp, align 4
  store float 1.0, ptr %tvsp, align 4
  store ptr %dp, ptr %texp, align 8
  %d0 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 0
  %d1 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 1
  %d2 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 2
  %d3 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 3
  %d4 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 4
  %d5 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 5
  %d6 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 6
  %d7 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 7
  %d8 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 8
  %d9 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 9
  %mapping = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 12
  call void @pbrt_mat4_identity(ptr %mapping)
  %d10 = getelementptr %struct.PbrtProcTexData, ptr %dp, i64 0, i32 10
  store i32 -1, ptr %d0, align 4
  store i32 -1, ptr %d1, align 4
  store i32 -1, ptr %d2, align 4
  store i32 4, ptr %d3, align 4
  store %struct.Vec3f %cred, ptr %d4, align 4
  store %struct.Vec3f %cblu, ptr %d5, align 4
  store %struct.Vec3f %up, ptr %d6, align 4
  store %struct.Vec3f %c11, ptr %d7, align 4
  store float 0.5, ptr %d8, align 4
  store float 1.0, ptr %d9, align 4
  store float f0x3E4CCCCD, ptr %d10, align 4
  %ti1 = add i32 %ti, 1
  %tmore = icmp slt i32 %ti1, 10
  br i1 %tmore, label %init_t, label %setup_spec

setup_spec:
  ; texs[0]=Bilerp: v00=0, v01=0, v10=1, v11=1 -> at uv=(0.5,0.5) expect (0.5,0.5,0.5)
  %b_d = getelementptr [10 x %struct.PbrtProcTexData], ptr %pdata, i64 0, i64 0
  %b_4 = getelementptr %struct.PbrtProcTexData, ptr %b_d, i64 0, i32 4
  %b_5 = getelementptr %struct.PbrtProcTexData, ptr %b_d, i64 0, i32 5
  %b_6 = getelementptr %struct.PbrtProcTexData, ptr %b_d, i64 0, i32 6
  %b_7 = getelementptr %struct.PbrtProcTexData, ptr %b_d, i64 0, i32 7
  store %struct.Vec3f %c00, ptr %b_4, align 4
  store %struct.Vec3f %c00, ptr %b_5, align 4
  store %struct.Vec3f %c11, ptr %b_6, align 4
  store %struct.Vec3f %c11, ptr %b_7, align 4
  ; texs[1]=Checkerboard 2D (dim=2)
  %c_d3 = getelementptr [10 x %struct.PbrtProcTexData], ptr %pdata, i64 0, i64 1, i32 3
  store i32 2, ptr %c_d3, align 4
  ; texs[2]=Scale: c0=(0.5,0.5,0.5), c1=(0.5,1,0.5) -> (0.25,0.5,0.25)
  %s_c0 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %s_c1 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 1.0, float 0.5)
  %s_4 = getelementptr [10 x %struct.PbrtProcTexData], ptr %pdata, i64 0, i64 2, i32 4
  %s_5 = getelementptr [10 x %struct.PbrtProcTexData], ptr %pdata, i64 0, i64 2, i32 5
  store %struct.Vec3f %s_c0, ptr %s_4, align 4
  store %struct.Vec3f %s_c1, ptr %s_5, align 4

  %p3 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 0.75)
  %uv_a0 = insertvalue %struct.Vec2f undef, float 0.5, 0
  %uv_a = insertvalue %struct.Vec2f %uv_a0, float 0.5, 1
  %uv_b0 = insertvalue %struct.Vec2f undef, float 1.25, 0
  %uv_b = insertvalue %struct.Vec2f %uv_b0, float 0.25, 1

  ; Check Bilerp
  call void @check_bilerp_reflectance(ptr %texs, float -1.0, float 0.0)
  call void @check_bilerp_reflectance(ptr %texs, float 0.25, float 0.25)
  call void @check_bilerp_reflectance(ptr %texs, float 2.0, float 1.0)
  %rbil = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 0, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rbil_x = extractvalue %struct.Vec3f %rbil, 0
  %kt0 = call i1 @p6_near(float %rbil_x, float 0.5, float f0x3A83126F)
  call void @p6_check(i1 %kt0)

  ; Check Checkerboard 2D parity: (0.5,0.5) -> even -> red; (1.25,0.25) -> odd -> blue
  %rck0 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 1, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rck1 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 1, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_b)
  %rck0_r = extractvalue %struct.Vec3f %rck0, 0
  %rck1_b = extractvalue %struct.Vec3f %rck1, 2
  %kt1 = call i1 @p6_near(float %rck0_r, float 1.0, float f0x3A83126F)
  %kt2 = call i1 @p6_near(float %rck1_b, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %kt1)
  call void @p6_check(i1 %kt2)

  ; A symmetric triangle filter centered on a cell edge integrates each
  ; color over one half of the footprint. Only the relevant derivatives
  ; (UV in 2D, position in 3D) may affect the weight.
  %edge2 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 1, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f {float 1.0, float 0.25}, %struct.TextureDiffs {<4 x float> <float 0.25, float 0.0, float 0.0, float 0.0>, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer}, i32 -1)
  %edge2_r = extractvalue %struct.Vec3f %edge2, 0
  %half2 = fcmp oeq float %edge2_r, 0.5
  call void @p6_check(i1 %half2)
  store i32 3, ptr %c_d3, align 4
  %edge3 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 1, %struct.Vec3f {float 0.25, float 0.25, float -1.0}, %struct.Vec3f %up, %struct.Vec2f %uv_b, %struct.TextureDiffs {<4 x float> zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f {float 0.0, float 0.0, float -0.25}, %struct.Vec3f zeroinitializer}, i32 -1)
  %edge3_b = extractvalue %struct.Vec3f %edge3, 2
  %half3 = fcmp oeq float %edge3_b, 0.5
  call void @p6_check(i1 %half3)
  store i32 2, ptr %c_d3, align 4

  ; Check Scale
  %rscl = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 2, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rscl_x = extractvalue %struct.Vec3f %rscl, 0
  %rscl_y = extractvalue %struct.Vec3f %rscl, 1
  %kt3a = call i1 @p6_near(float %rscl_x, float 0.25, float f0x3A83126F)
  %kt3b = call i1 @p6_near(float %rscl_y, float 0.5, float f0x3A83126F)
  call void @p6_check(i1 %kt3a)
  call void @p6_check(i1 %kt3b)

  ; Check Mix (red/blue @ 0.5 -> (0.5, 0, 0.5))
  %rmix = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 3, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rmix_x = extractvalue %struct.Vec3f %rmix, 0
  %rmix_z = extractvalue %struct.Vec3f %rmix, 2
  %kt4a = call i1 @p6_near(float %rmix_x, float 0.5, float f0x3A83126F)
  %kt4b = call i1 @p6_near(float %rmix_z, float 0.5, float f0x3A83126F)
  call void @p6_check(i1 %kt4a)
  call void @p6_check(i1 %kt4b)

  ; A footprint at least one texture unit wide filters out FBm and both
  ; Windy fields. Wrinkled retains the unresolved mean, including Lerp.
  %wide = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f {float 16.0, float 0.0, float 0.0}, 1
  %filtered4 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 4, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %wide, i32 -1)
  %fv4 = extractvalue %struct.Vec3f %filtered4, 0
  %filtered_ok4 = call i1 @p6_near(float %fv4, float 0.0, float f0x358637BD)
  call void @p6_check(i1 %filtered_ok4)
  %filtered5 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 5, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %wide, i32 -1)
  %fv5 = extractvalue %struct.Vec3f %filtered5, 0
  %filtered_ok5 = call i1 @p6_near(float %fv5, float f0x3F133333, float f0x358637BD)
  call void @p6_check(i1 %filtered_ok5)
  %filtered6 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 6, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %wide, i32 -1)
  %fv6 = extractvalue %struct.Vec3f %filtered6, 0
  %filtered_ok6 = call i1 @p6_near(float %fv6, float 0.0, float f0x358637BD)
  call void @p6_check(i1 %filtered_ok6)

  ; Check Fbm(4), Wrinkled(5), Windy(6), Marble(7), Dots(8), DirectionMix(9) all finite
  br label %chk_rest
chk_rest:
  %ri = phi i32 [ 4, %setup_spec ], [ %ri1, %chk_rest ]
  %rv = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 %ri, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rvx = extractvalue %struct.Vec3f %rv, 0
  %rvy = extractvalue %struct.Vec3f %rv, 1
  %rvz = extractvalue %struct.Vec3f %rv, 2
  %kf0 = call i1 @p6_is_finite(float %rvx)
  %kf1 = call i1 @p6_is_finite(float %rvy)
  %kf2 = call i1 @p6_is_finite(float %rvz)
  call void @p6_check(i1 %kf0)
  call void @p6_check(i1 %kf1)
  call void @p6_check(i1 %kf2)
  %ri1 = add i32 %ri, 1
  %rmore = icmp slt i32 %ri1, 10
  br i1 %rmore, label %chk_rest, label %chk_dirmix

chk_dirmix:
  ; DirectionMix: n=(0,1,0) aligns with dir=(0,1,0) -> tex1 (red); n=(1,0,0) perp -> tex2 (blue)
  %side = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %rdm0 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 9, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %rdm1 = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 9, %struct.Vec3f %p3, %struct.Vec3f %side, %struct.Vec2f %uv_a)
  %dm0_r = extractvalue %struct.Vec3f %rdm0, 0
  %dm1_b = extractvalue %struct.Vec3f %rdm1, 2
  %kdm0 = call i1 @p6_near(float %dm0_r, float 1.0, float f0x3A83126F)
  %kdm1 = call i1 @p6_near(float %dm1_b, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %kdm0)
  call void @p6_check(i1 %kdm1)

  ; Queries without a SurfaceInteraction use their explicit normal.
  %dmszp = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %dmsz = ptrtoint ptr %dmszp to i64
  call void @llvm.memset.p0.i64(ptr %dm_mat, i8 0, i64 %dmsz, i1 false)
  %dm_t0 = getelementptr %struct.PbrtMaterial, ptr %dm_mat, i64 0, i32 1
  store i32 9, ptr %dm_t0, align 4
  %dp_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %lams_r = insertelement <4 x float> <float 650.0, float 650.0, float 650.0, float 650.0>, float 650.0, i32 0
  %f_dm_up = call <4 x float> @pbrt_bsdf_f_ex(ptr %dm_mat, i32 0, ptr %texs, %struct.Vec3f %up, %struct.Vec3f %dp_z, %struct.Vec2f %uv_a, %struct.Vec3f %up, %struct.Vec3f %up, <4 x float> %lams_r)
  %f_dm_sd = call <4 x float> @pbrt_bsdf_f_ex(ptr %dm_mat, i32 0, ptr %texs, %struct.Vec3f %side, %struct.Vec3f %dp_z, %struct.Vec2f %uv_a, %struct.Vec3f %side, %struct.Vec3f %side, <4 x float> %lams_r)
  %a_dm_up = call float @pbrt_spec_avg(<4 x float> %f_dm_up)
  %a_dm_sd = call float @pbrt_spec_avg(<4 x float> %f_dm_sd)
  %kdm_bsdf = fcmp ogt float %a_dm_up, %a_dm_sd
  call void @p6_check(i1 %kdm_bsdf)

  ; Project two parallel rays onto the same facet. Even at zero width the
  ; facet normal selects blue, while the BSDF frame still faces up.
  %dm_s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f %side, 3
  %dm_s1 = insertvalue %struct.SurfaceInteraction %dm_s0, %struct.Vec3f %up, 4
  %dm_s2 = insertvalue %struct.SurfaceInteraction %dm_s1, %struct.Vec3f %up, 5
  %dm_s3 = insertvalue %struct.SurfaceInteraction %dm_s2, %struct.Vec3f %dp_z, 6
  store %struct.SurfaceInteraction %dm_s3, ptr %dm_si, align 16
  %dm_r0 = insertvalue %struct.PbrtRayDiff zeroinitializer, %struct.Vec3f %side, 2
  %dm_r1 = insertvalue %struct.PbrtRayDiff %dm_r0, %struct.Vec3f %side, 3
  store %struct.PbrtRayDiff %dm_r1, ptr %dm_ray, align 16
  %pair_dm = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %dm_si, ptr %dm_ray)
  %facet = extractvalue { %struct.TextureDiffs, i1 } %pair_dm, 0
  %valid_dm = extractvalue { %struct.TextureDiffs, i1 } %pair_dm, 1
  call void @p6_check(i1 %valid_dm)
  %f_smooth = call <4 x float> @pbrt_bsdf_f_diff(ptr %dm_mat, i32 0, ptr %texs, %struct.Vec3f %p3, i32 -1, %struct.Vec3f %up, %struct.Vec3f %dp_z, %struct.Vec2f %uv_a, %struct.TextureDiffs %facet, %struct.Vec3f %up, %struct.Vec3f %up, <4 x float> %lams_r, i32 0)
  %a_smooth = call float @pbrt_spec_avg(<4 x float> %f_smooth)
  %ksmooth = fcmp oeq float %a_smooth, %a_dm_sd
  call void @p6_check(i1 %ksmooth)
  %r_smooth = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %texs, i32 9, %struct.Vec3f %p3, %struct.Vec3f %up, %struct.Vec2f %uv_a, %struct.TextureDiffs %facet, i32 -1)
  %blue = extractvalue %struct.Vec3f %r_smooth, 2
  %red = extractvalue %struct.Vec3f %r_smooth, 0
  %blue_ok = fcmp oeq float %blue, %dm1_b
  %red_ok = fcmp oeq float %red, 0.0
  %color_ok = and i1 %blue_ok, %red_ok
  call void @p6_check(i1 %color_ok)

  ; Ptex (kind=12) on real test.ptx
  %pt_ok = call i32 @pbrt_ptex_open(ptr @p_ptx, ptr %ptex)
  %kpt0 = icmp ne i32 %pt_ok, 0
  call void @p6_check(i1 %kpt0)
  %t10 = getelementptr [12 x %struct.PbrtTexture], ptr %texs, i64 0, i64 10
  %t10_k = getelementptr %struct.PbrtTexture, ptr %t10, i64 0, i32 0
  %t10_us = getelementptr %struct.PbrtTexture, ptr %t10, i64 0, i32 3
  %t10_vs = getelementptr %struct.PbrtTexture, ptr %t10, i64 0, i32 4
  %t10_ex = getelementptr %struct.PbrtTexture, ptr %t10, i64 0, i32 8
  store i32 12, ptr %t10_k, align 4
  store float 1.0, ptr %t10_us, align 4
  store float 1.0, ptr %t10_vs, align 4
  store ptr %ptex, ptr %t10_ex, align 8
  %p_f0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %rpt = call %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr %texs, i32 10, %struct.Vec3f %p_f0, %struct.Vec3f %up, %struct.Vec2f %uv_a)
  %ptr_x = extractvalue %struct.Vec3f %rpt, 0
  %ptr_y = extractvalue %struct.Vec3f %rpt, 1
  %ptr_z = extractvalue %struct.Vec3f %rpt, 2
  %ps0 = fadd float %ptr_x, %ptr_y
  %psum = fadd float %ps0, %ptr_z
  %kpt1 = fcmp ogt float %psum, 0.0
  call void @p6_check(i1 %kpt1)
  call void @pbrt_ptex_free(ptr %ptex)

  call void @p6_end()
  ret void
}

; ============================================================================
; Test 7: RealisticCamera & Projection / Goniometric / PortalImageInfinite
; ============================================================================

; v4 GenerateRayDifferential at one sample per pixel with an identity transform.
define internal %struct.PbrtRayDiff @p6_camera_diffs(ptr %cam, %struct.Vec2f %film, %struct.Vec2f %lens) nounwind {
entry:
  %aux = alloca %struct.PbrtRayDiff, align 16
  %r = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %film, %struct.Vec2f %lens, float 0.0)
  %o = extractvalue %struct.Ray %r, 0
  %d = extractvalue %struct.Ray %r, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %film, %struct.Vec2f %lens, float 0.0, float 1.0, %struct.Vec3f %o, %struct.Vec3f %d, ptr %aux)
  %diff = load %struct.PbrtRayDiff, ptr %aux, align 16
  ret %struct.PbrtRayDiff %diff
}

define internal void @t_p6_cam_lights() nounwind {
entry:
  %lens_film = alloca %struct.PbrtFilm, align 8
  %lens_sample = alloca %struct.BDPTCameraWiSample, align 8
  %cam = alloca %struct.PbrtCamera, align 16
  %xf = alloca %struct.Transform, align 16
  %pdf_p = alloca float, align 4
  %pdf_d = alloca float, align 4
  %w_a = alloca float, align 4
  %sc_p = alloca %struct.PbrtScene, align 16
  %sc_w = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  %gonio_img = alloca %struct.PbrtImage, align 8
  %lt = alloca %struct.PbrtLight, align 16
  call void @p6_begin(ptr @t_camlt)

  ; Write synthetic .dat lens file & load RealisticCamera
  %wl_ok = call i32 @pbrt_write_entire_file(ptr @s_lens_path, ptr @s_lens_txt, i64 62)
  %kwl = icmp ne i32 %wl_ok, 0
  call void @p6_check(i1 %kwl)
  %lid = call i32 @pbrt_realistic_lens_load(ptr @s_lens_path, float 10.0, float 10.0)
  %klid = icmp sge i32 %lid, 0
  call void @p6_check(i1 %klid)
  ; FocusThickLens must shift rear_z farther when focusing closer (1.0m vs 10.0m; f=0.15m -> 4f=0.6m)
  %lid_near = call i32 @pbrt_realistic_lens_load(ptr @s_lens_path, float 10.0, float 1.0)
  %rz_far = call float @pbrt_realistic_lens_rear_z(i32 %lid)
  %rz_near = call float @pbrt_realistic_lens_rear_z(i32 %lid_near)
  %krz = fcmp ogt float %rz_near, %rz_far
  call void @p6_check(i1 %krz)

  call void @pbrt_xform_identity(ptr %xf)
  %ck_real = add i32 %lid, 3
  call void @pbrt_camera_init(ptr %cam, i32 %ck_real, ptr %xf, float 45.0, i32 64, i32 64, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %pf0 = insertvalue %struct.Vec2f undef, float 32.0, 0
  %pf = insertvalue %struct.Vec2f %pf0, float 32.0, 1
  %ul0 = insertvalue %struct.Vec2f undef, float 0.5, 0
  %ul = insertvalue %struct.Vec2f %ul0, float 0.5, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ul, float 0.0)
  %rdz = extractvalue %struct.Ray %ray, 1, 2
  %kr0 = fcmp ogt float %rdz, 0.5
  call void @p6_check(i1 %kr0)

  ; v4 offsets by .05f even in double builds and divides each component.
  ; A reciprocal multiply shifts this lens direction by one float ulp.
  %off_film = insertvalue %struct.Vec2f %pf, float 32.25, 0
  %lr = call %struct.PbrtRayDiff @p6_camera_diffs(ptr %cam, %struct.Vec2f %off_film, %struct.Vec2f %ul)
  %lr_o = extractvalue %struct.PbrtRayDiff %lr, 1, 1
  %lr_d = extractvalue %struct.PbrtRayDiff %lr, 3, 1
  %lr_o_ok = fcmp oeq float %lr_o, f0xB705A301
  %lr_d_ok = fcmp oeq float %lr_d, f0xBB7979CE
  call void @p6_check(i1 %lr_o_ok)
  call void @p6_check(i1 %lr_d_ok)

  ; RealisticCamera radiometric weight: center > corner > 0
  %ray_ctr = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ul, float 0.0, ptr %w_a)
  %w_ctr = load float, ptr %w_a, align 4
  %pf_cor0 = insertvalue %struct.Vec2f undef, float 4.0, 0
  %pf_cor = insertvalue %struct.Vec2f %pf_cor0, float 4.0, 1
  %ray_cor = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf_cor, %struct.Vec2f %ul, float 0.0, ptr %w_a)
  %w_cor = load float, ptr %w_a, align 4
  %kw0 = fcmp ogt float %w_ctr, 0.0
  %kw1 = fcmp ogt float %w_cor, 0.0
  %kw2 = fcmp olt float %w_cor, %w_ctr
  call void @p6_check(i1 %kw0)
  call void @p6_check(i1 %kw1)
  call void @p6_check(i1 %kw2)

  ; Film diagonal override: 70mm widens off-axis ray angle; restoring 35mm restores rear_z
  %pf_off0 = insertvalue %struct.Vec2f undef, float 24.0, 0
  %pf_off = insertvalue %struct.Vec2f %pf_off0, float 32.0, 1
  %ray_off35 = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf_off, %struct.Vec2f %ul, float 0.0, ptr %w_a)
  %w_off35 = load float, ptr %w_a, align 4
  %kw_off35 = fcmp ogt float %w_off35, 0.0
  call void @p6_check(i1 %kw_off35)
  %rdx_35_raw = extractvalue %struct.Ray %ray_off35, 1, 0
  %rdx_35 = call float @llvm.fabs.f32(float %rdx_35_raw)
  call void @pbrt_realistic_lens_set_diagonal(i32 %lid, float 70.0)
  %ray_off70 = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf_off, %struct.Vec2f %ul, float 0.0, ptr %w_a)
  %w_off70 = load float, ptr %w_a, align 4
  %kw_off70 = fcmp ogt float %w_off70, 0.0
  call void @p6_check(i1 %kw_off70)
  %rdx_70_raw = extractvalue %struct.Ray %ray_off70, 1, 0
  %rdx_70 = call float @llvm.fabs.f32(float %rdx_70_raw)
  %kd_wide = fcmp ogt float %rdx_70, %rdx_35
  call void @p6_check(i1 %kd_wide)
  call void @pbrt_realistic_lens_set_diagonal(i32 %lid, float 35.0)
  %rz_rest = call float @pbrt_realistic_lens_rear_z(i32 %lid)
  %kd_rest = call i1 @p6_near(float %rz_rest, float %rz_far, float f0x38D1B717)
  call void @p6_check(i1 %kd_rest)

  ; End-to-end RealisticCamera multi-bounce path vs wavefront parity (catches RR collapse & weightSum bugs)
  call void @pbrt_colorspace_init_builtins()
  %rwf_ok = call i32 @test_write_scene(ptr @s_rc_wf_path, ptr @s_rc_wf_src)
  %krwf = icmp ne i32 %rwf_ok, 0
  call void @p6_check(i1 %krwf)
  call void @pbrt_scene_init(ptr %sc_p)
  %pp_ok = call i32 @pbrt_parse_scene_file(ptr @s_rc_wf_path, ptr %sc_p)
  %pf_ok = call i32 @pbrt_scene_finalize(ptr %sc_p)
  call void @pbrt_scene_init(ptr %sc_w)
  %pw_ok = call i32 @pbrt_parse_scene_file(ptr @s_rc_wf_path, ptr %sc_w)
  %wf_ok = call i32 @pbrt_scene_finalize(ptr %sc_w)
  %kpwf0 = icmp ne i32 %pp_ok, 0
  %kpwf1 = icmp ne i32 %pf_ok, 0
  %kpwf2 = icmp ne i32 %pw_ok, 0
  %kpwf3 = icmp ne i32 %wf_ok, 0
  call void @p6_check(i1 %kpwf0)
  call void @p6_check(i1 %kpwf1)
  call void @p6_check(i1 %kpwf2)
  call void @p6_check(i1 %kpwf3)
  %rc_pt = call float @pbrt_render_path_film(ptr %sc_p)
  call void @pbrt_render_wavefront_film(ptr %sc_w)
  %pix_pp = getelementptr %struct.PbrtScene, ptr %sc_p, i64 0, i32 1, i32 9
  %pix_wp = getelementptr %struct.PbrtScene, ptr %sc_w, i64 0, i32 1, i32 9
  %pix_p = load ptr, ptr %pix_pp, align 8
  %pix_w = load ptr, ptr %pix_wp, align 8
  br label %rc_sum_loop
rc_sum_loop:
  %rc_i = phi i64 [ 0, %entry ], [ %rc_i1, %rc_sum_next ]
  %rc_sp = phi double [ 0.0, %entry ], [ %rc_sp1, %rc_sum_next ]
  %rc_sw = phi double [ 0.0, %entry ], [ %rc_sw1, %rc_sum_next ]
  %rc_wp_acc = phi double [ 0.0, %entry ], [ %rc_wp_acc1, %rc_sum_next ]
  %rc_done = icmp sge i64 %rc_i, 256
  br i1 %rc_done, label %rc_sum_done, label %rc_sum_body
rc_sum_body:
  %cp_i = getelementptr <4 x double>, ptr %pix_p, i64 %rc_i
  %cw_i = getelementptr <4 x double>, ptr %pix_w, i64 %rc_i
  %vp_i = load <4 x double>, ptr %cp_i, align 8
  %vw_i = load <4 x double>, ptr %cw_i, align 8
  %pr_i = extractelement <4 x double> %vp_i, i32 0
  %pg_i = extractelement <4 x double> %vp_i, i32 1
  %pb_i = extractelement <4 x double> %vp_i, i32 2
  %pw_i = extractelement <4 x double> %vp_i, i32 3
  %wr_i = extractelement <4 x double> %vw_i, i32 0
  %wg_i = extractelement <4 x double> %vw_i, i32 1
  %wb_i = extractelement <4 x double> %vw_i, i32 2
  %ww_i = extractelement <4 x double> %vw_i, i32 3
  %pw_pos = fcmp ogt double %pw_i, 0.0
  %ww_pos = fcmp ogt double %ww_i, 0.0
  %p_rg = fadd double %pr_i, %pg_i
  %p_rgb = fadd double %p_rg, %pb_i
  %p_lum = fdiv double %p_rgb, %pw_i
  %p_add = select i1 %pw_pos, double %p_lum, double 0.0
  %w_rg = fadd double %wr_i, %wg_i
  %w_rgb = fadd double %w_rg, %wb_i
  %w_lum = fdiv double %w_rgb, %ww_i
  %w_add = select i1 %ww_pos, double %w_lum, double 0.0
  %rc_sp1 = fadd double %rc_sp, %p_add
  %rc_sw1 = fadd double %rc_sw, %w_add
  %rc_wp_acc1 = fadd double %rc_wp_acc, %pw_i
  br label %rc_sum_next
rc_sum_next:
  %rc_i1 = add i64 %rc_i, 1
  br label %rc_sum_loop
rc_sum_done:
  %rc_mp = fdiv double %rc_sp, 256.0
  %rc_mw = fdiv double %rc_sw, 256.0
  %rc_mp_ok = fcmp ogt double %rc_mp, 0.0
  %rc_mw_ok = fcmp ogt double %rc_mw, 0.0
  %rc_diff = fsub double %rc_mw, %rc_mp
  %rc_neg = fcmp olt double %rc_diff, 0.0
  %rc_ndiff = fneg double %rc_diff
  %rc_adiff = select i1 %rc_neg, double %rc_ndiff, double %rc_diff
  %rc_lim = fmul double %rc_mp, 0.05
  %rc_rel_ok = fcmp olt double %rc_adiff, %rc_lim
  %rc_wsum_ok = fcmp ogt double %rc_wp_acc, 0.0
  call void @p6_check(i1 %rc_mp_ok)
  call void @p6_check(i1 %rc_mw_ok)
  call void @p6_check(i1 %rc_rel_ok)
  call void @p6_check(i1 %rc_wsum_ok)
  call void @pbrt_scene_free(ptr %sc_p)
  call void @pbrt_scene_free(ptr %sc_w)

  ; SphericalCamera: EqualArea (fov=0) and EquiRectangular (fov=-1) with pbrt-v4 Y/Z swap
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float 0.0, i32 64, i32 64, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  ; The equal-area camera shares the fallback. Reciprocal multiplication
  ; changes the y differential in FP32 and the x differential in FP64.
  %sr = call %struct.PbrtRayDiff @p6_camera_diffs(ptr %cam, %struct.Vec2f %off_film, %struct.Vec2f %ul)
  %sr_x = extractvalue %struct.PbrtRayDiff %sr, 2, 0
  %sr_z = extractvalue %struct.PbrtRayDiff %sr, 3, 2
  %sr_x_ok = fcmp oeq float %sr_x, f0x3D6242BC
  %sr_z_ok = fcmp oeq float %sr_z, f0x3D8C8C6E
  call void @p6_check(i1 %sr_x_ok)
  call void @p6_check(i1 %sr_z_ok)
  %ray_eqa = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ul, float 0.0)
  %eqa_d = extractvalue %struct.Ray %ray_eqa, 1
  %eqa_l = call float @pbrt_vec3_len(%struct.Vec3f %eqa_d)
  %ksph0 = call i1 @p6_near(float %eqa_l, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %ksph0)
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float -1.0, i32 64, i32 64, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %pf_top0 = insertvalue %struct.Vec2f undef, float 16.0, 0
  %pf_top = insertvalue %struct.Vec2f %pf_top0, float 0.0, 1
  %ray_eqr = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf_top, %struct.Vec2f %ul, float 0.0)
  %eqr_dy = extractvalue %struct.Ray %ray_eqr, 1, 1
  %ksph1 = call i1 @p6_near(float %eqr_dy, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %ksph1)

  ; A perspective camera with a finite aperture still uses a full-pixel step.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 45.0, i32 64, i32 64, float 0.5, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %persp = call %struct.PbrtRayDiff @p6_camera_diffs(ptr %cam, %struct.Vec2f %off_film, %struct.Vec2f %ul)
  %persp_x = extractvalue %struct.PbrtRayDiff %persp, 2, 0
  %persp_ok = fcmp oeq float %persp_x, f0x3C8487DC
  call void @p6_check(i1 %persp_ok)

  ; Check the perspective weight before returning to the real lens.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 45.0, i32 64, i32 64, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %ray_persp = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ul, float 0.0, ptr %w_a)
  %w_persp = load float, ptr %w_a, align 4
  %kwp = fcmp oeq float %w_persp, 1.0
  call void @p6_check(i1 %kwp)
  %pt_in = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 3.0)
  %film_ok = call i32 @pbrt_film_init(ptr %lens_film, i32 64, i32 64, i32 0, i32 0, i32 64, i32 64, float f0x7F800000, ptr null)
  %film_ready = icmp ne i32 %film_ok, 0
  call void @p6_check(i1 %film_ready)
  call void @pbrt_camera_init(ptr %cam, i32 %ck_real, ptr %xf, float 45.0, i32 64, i32 64, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  store %struct.BDPTCameraWiSample zeroinitializer, ptr %lens_sample, align 8
  %c_val = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %lens_film, %struct.Vec3f %pt_in, %struct.Vec2f %ul, ptr %lens_sample)
  %cwi = load %struct.BDPTCameraWiSample, ptr %lens_sample, align 8
  %c_we = extractvalue %struct.BDPTCameraWiSample %cwi, 0
  %c_pdf = extractvalue %struct.BDPTCameraWiSample %cwi, 2
  %c_lens = extractvalue %struct.BDPTCameraWiSample %cwi, 4
  %kc0 = icmp eq i32 %c_val, 1
  %kc1 = fcmp ogt float %c_we, 0.0
  %kc2 = fcmp ogt float %c_pdf, 0.0
  call void @p6_check(i1 %kc0)
  call void @p6_check(i1 %kc1)
  call void @p6_check(i1 %kc2)
  %fwd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %lens_film, %struct.Vec3f %c_lens, %struct.Vec3f %fwd, ptr %pdf_p, ptr %pdf_d)
  %pd_v = load float, ptr %pdf_d, align 4
  %kc3 = fcmp ogt float %pd_v, 0.0
  call void @p6_check(i1 %kc3)

  %positive_pos = load float, ptr %pdf_p, align 4
  %kc4 = fcmp ogt float %positive_pos, 0.0
  call void @p6_check(i1 %kc4)
  call void @pbrt_film_free(ptr %lens_film)
  call void @pbrt_realistic_lens_release(i32 %lid)
  call void @pbrt_realistic_lens_release(i32 %lid_near)

  ; Build constant 4x4 bright image for Projection / Goniometric / Portal lights
  %im_ok = call i32 @lml_img_init(ptr %img, i32 4, i32 4, i32 3, i32 2, i32 0)
  br label %im_y
im_y:
  %iy = phi i32 [ 0, %rc_sum_done ], [ %iy1, %im_yn ]
  %iyd = icmp sge i32 %iy, 4
  br i1 %iyd, label %test_lights, label %im_x
im_x:
  %ix = phi i32 [ 0, %im_y ], [ %ix1, %im_x ]
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iy, i32 0, float 2.0)
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iy, i32 1, float 1.5)
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iy, i32 2, float 1.0)
  %ix1 = add i32 %ix, 1
  %ixm = icmp slt i32 %ix1, 4
  br i1 %ixm, label %im_x, label %im_yn
im_yn:
  %iy1 = add i32 %iy, 1
  br label %im_y

test_lights:
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %lszp = getelementptr %struct.PbrtLight, ptr null, i64 1
  %lsz = ptrtoint ptr %lszp to i64
  %bmin = call %struct.Vec3f @pbrt_vec3_make(float -10.0, float -10.0, float -10.0)
  %bmax = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 10.0, float 10.0)
  %wb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bmin, 0
  %wb = insertvalue %struct.Bounds3f %wb0, %struct.Vec3f %bmax, 1
  %zero = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %n_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)

  ; 1. Projection light (kind=6) at origin pointing +z
  call void @llvm.memset.p0.i64(ptr %lt, i8 0, i64 %lsz, i1 false)
  %lf0 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 0
  %lf1 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %lf2 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 2
  %lf3 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %lf4 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 4
  %lf6 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 6
  %lf7 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 7
  %lf11 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11
  %lf13 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 13
  store i32 6, ptr %lf0, align 4
  call void @pbrt_xform_identity(ptr %lf1)
  store %struct.Vec3f %one, ptr %lf2, align 4
  store float 1.0, ptr %lf3, align 4
  store %struct.Vec3f %zero, ptr %lf4, align 4
  store float 1.0, ptr %lf6, align 4
  store float 1.0, ptr %lf7, align 4
  store ptr %img, ptr %lf11, align 8
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f %wb)
  %ref_in = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 2.0)
  %sp_in = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref_in, %struct.Vec3f %n_z, %struct.Vec2f %ul, float 0.5, <4 x float> %lams, i32 0)
  %v_pin = extractvalue %struct.LightLiSample %sp_in, 5
  %L_pin = extractvalue %struct.LightLiSample %sp_in, 0
  %avg_pin = call float @pbrt_spec_avg(<4 x float> %L_pin)
  %kpr0 = icmp eq i32 %v_pin, 1
  %kpr1 = fcmp ogt float %avg_pin, 0.0
  call void @p6_check(i1 %kpr0)
  call void @p6_check(i1 %kpr1)
  ; Behind projection light (z = -2) must fail
  %ref_bk = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -2.0)
  %sp_bk = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref_bk, %struct.Vec3f %fwd, %struct.Vec2f %ul, float 0.5, <4 x float> %lams, i32 0)
  %v_pbk = extractvalue %struct.LightLiSample %sp_bk, 5
  %kpr2 = icmp eq i32 %v_pbk, 0
  call void @p6_check(i1 %kpr2)

  ; Apply the scene loader's RGB-to-scalar conversion before sampling.
  store %struct.PbrtImage zeroinitializer, ptr %gonio_img, align 8
  %cloned = call i32 @lml_img_clone(ptr %img, ptr %gonio_img)
  %has_clone = icmp ne i32 %cloned, 0
  call void @p6_check(i1 %has_clone)
  call void @pbrt_goniometric_map(ptr %gonio_img)
  store ptr %gonio_img, ptr %lf11, align 8
  store i32 7, ptr %lf0, align 4
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f %wb)
  %ref_g = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  %sg = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref_g, %struct.Vec3f %n_z, %struct.Vec2f %ul, float 0.5, <4 x float> %lams, i32 0)
  %v_gn = extractvalue %struct.LightLiSample %sg, 5
  %L_gn = extractvalue %struct.LightLiSample %sg, 0
  %avg_gn = call float @pbrt_spec_avg(<4 x float> %L_gn)
  store ptr null, ptr %lf11, align 8
  %sg0 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref_g, %struct.Vec3f %n_z, %struct.Vec2f %ul, float 0.5, <4 x float> %lams, i32 0)
  store ptr %img, ptr %lf11, align 8
  %L_gn0 = extractvalue %struct.LightLiSample %sg0, 0
  %avg_gn0 = call float @pbrt_spec_avg(<4 x float> %L_gn0)
  %gn_rat = fdiv float %avg_gn, %avg_gn0
  %kgn0 = icmp eq i32 %v_gn, 1
  %kgn1 = call i1 @p6_near(float %gn_rat, float 1.5, float f0x3A83126F)
  call void @p6_check(i1 %kgn0)
  call void @p6_check(i1 %kgn1)
  call void @pbrt_light_free(ptr %lt)
  call void @lml_img_free(ptr %gonio_img)

  ; 3. PortalImageInfinite (kind=8): portal quad at z=4, x,y in [-1,1], portalFrame.z = Cross(p3-p0, p1-p0) = (0,0,+1)
  %ptl = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([4 x %struct.Vec3f], ptr null, i32 1) to i64))
  %pq0 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 4.0)
  %pq1 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float 4.0)
  %pq2 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 4.0)
  %pq3 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 4.0)
  %pp1 = getelementptr %struct.Vec3f, ptr %ptl, i64 1
  %pp2 = getelementptr %struct.Vec3f, ptr %ptl, i64 2
  %pp3 = getelementptr %struct.Vec3f, ptr %ptl, i64 3
  store %struct.Vec3f %pq0, ptr %ptl, align 4
  store %struct.Vec3f %pq1, ptr %pp1, align 4
  store %struct.Vec3f %pq2, ptr %pp2, align 4
  store %struct.Vec3f %pq3, ptr %pp3, align 4
  store i32 8, ptr %lf0, align 4
  store ptr %ptl, ptr %lf13, align 8
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f %wb)
  %spt = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec2f %ul, float 0.5, <4 x float> %lams, i32 0)
  %v_pt = extractvalue %struct.LightLiSample %spt, 5
  %wi_pt = extractvalue %struct.LightLiSample %spt, 1
  %pdf_pt = extractvalue %struct.LightLiSample %spt, 2
  %pdf_chk = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec3f %wi_pt, i32 0, %struct.Vec2f zeroinitializer)
  %le_pt = call <4 x float> @pbrt_light_le_ray(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %wi_pt, <4 x float> %lams)
  %avg_le = call float @pbrt_spec_avg(<4 x float> %le_pt)
  ; Ray missing portal quad must return 0 Le, and ray from behind portal (z=8) must return 0 Le
  ; PDF_Li uses the supplied unit direction without renormalizing.
  %miss_ray = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.125)
  %miss_d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %miss_ray)
  %le_miss = call <4 x float> @pbrt_light_le_ray(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %miss_d, <4 x float> %lams)
  %avg_lem = call float @pbrt_spec_avg(<4 x float> %le_miss)
  %bk_o = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 8.0)
  %bk_d = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %le_bk = call <4 x float> @pbrt_light_le_ray(ptr %lt, %struct.Vec3f %bk_o, %struct.Vec3f %bk_d, <4 x float> %lams)
  %avg_lebk = call float @pbrt_spec_avg(<4 x float> %le_bk)
  ; Zero-direction ray must return 0 Le (vignetted RealisticCamera guard)
  %le_z = call <4 x float> @pbrt_light_le(ptr %lt, %struct.Vec3f %zero, <4 x float> %lams)
  %avg_lez = call float @pbrt_spec_avg(<4 x float> %le_z)
  %kpt0 = icmp eq i32 %v_pt, 1
  %kpt1 = fcmp ogt float %pdf_pt, 0.0
  %kpt2 = call i1 @p6_near(float %pdf_chk, float %pdf_pt, float f0x3A83126F)
  %kpt3 = fcmp ogt float %avg_le, 0.0
  %kpt4 = fcmp oeq float %avg_lez, 0.0
  %kpt5 = fcmp oeq float %avg_lem, 0.0
  %kpt6 = fcmp oeq float %avg_lebk, 0.0
  call void @p6_check(i1 %kpt0)
  call void @p6_check(i1 %kpt1)
  call void @p6_check(i1 %kpt2)
  call void @p6_check(i1 %kpt3)
  call void @p6_check(i1 %kpt4)
  call void @p6_check(i1 %kpt5)
  call void @p6_check(i1 %kpt6)

  call void @check_grazing_portal()
  call void @check_portal_edges()
  call void @check_portal_neighbors()
  call void @check_portal_grid_edges()
  call void @check_portal_cell_support()
  call void @check_portal_strips()
  call void @check_dim_portal()
  call void @check_clipped_portal()
  call void @check_portal_emission()

  ; Check the same clipped distribution away from the center of the portal.
  %outpdf = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec3f %miss_d, i32 0, %struct.Vec2f zeroinitializer)
  %outside = fcmp oeq float %outpdf, 0.0
  call void @p6_check(i1 %outside)

  ; BDPT uses the full-map emission proposal for both sampled directions.
  %origin_in = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %wi_pt)
  %origin_out = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %miss_d)
  %origin_back = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %n_z)
  %full_in = call float @pbrt_portal_emission_pdf(ptr %lt, %struct.Vec3f %wi_pt)
  %full_out = call float @pbrt_portal_emission_pdf(ptr %lt, %struct.Vec3f %miss_d)
  %same_in = fcmp oeq float %origin_in, %full_in
  %same_out = fcmp oeq float %origin_out, %full_out
  %zero_back = fcmp oeq float %origin_back, 0.0
  %nonzero = fcmp ogt float %full_out, 0.0
  call void @p6_check(i1 %same_in)
  call void @p6_check(i1 %same_out)
  call void @p6_check(i1 %zero_back)
  call void @p6_check(i1 %nonzero)
  %backpdf = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %bk_o, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec3f %fwd, i32 0, %struct.Vec2f zeroinitializer)
  %noclip = fcmp oeq float %backpdf, 0.0
  call void @p6_check(i1 %noclip)
  br label %portal_loop
portal_loop:
  %pt_i = phi i32 [ 0, %test_lights ], [ %pt_next, %portal_loop ]
  %pt_x = and i32 %pt_i, 7
  %pt_y = lshr i32 %pt_i, 3
  %pt_f = uitofp i32 %pt_x to float
  %pt_g = uitofp i32 %pt_y to float
  %pt_u0 = fmul float %pt_f, 0.125
  %pt_v0 = fmul float %pt_g, 0.125
  %pt_u = fadd float %pt_u0, 0.0625
  %pt_v = fadd float %pt_v0, 0.0625
  %pt_uv0 = insertvalue %struct.Vec2f poison, float %pt_u, 0
  %pt_uv = insertvalue %struct.Vec2f %pt_uv0, float %pt_v, 1
  %pt_li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec2f %pt_uv, float 0.5, <4 x float> %lams, i32 1)
  %pt_w = extractvalue %struct.LightLiSample %pt_li, 1
  %pt_sampled = extractvalue %struct.LightLiSample %pt_li, 2
  %pt_pdf = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %zero, %struct.Vec3f %zero, %struct.Vec3f %fwd, %struct.Vec3f %pt_w, i32 1, %struct.Vec2f zeroinitializer)
  %pt_nonzero = fcmp ogt float %pt_sampled, 0.0
  %pt_match = call i1 @p6_near(float %pt_pdf, float %pt_sampled, float 0.00006103515625)
  %pt_pass = and i1 %pt_nonzero, %pt_match
  call void @p6_check(i1 %pt_pass)
  %pt_next = add i32 %pt_i, 1
  %pt_more = icmp ult i32 %pt_next, 64
  br i1 %pt_more, label %portal_loop, label %portal_done
portal_done:
  call void @pbrt_light_free(ptr %lt)
  call void @lml_img_free(ptr %img)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 8: NanoVDBMedium (synthetic .nvdb grid + majorant + sample_point + DDA)
; ============================================================================

define internal void @p6_write_test_nvdb(ptr %path) nounwind {
entry:
  ; Build minimal valid 307296-byte FogVolume Float NanoVDB grid with 8x8x8 leaf (density = 2.0)
  ; wrapped in single-grid uncompressed NanoVDB file (16 + 184 + 307296 = 307496 bytes)
  %fbuf = call ptr @lml_alloc_zero(i64 307496)
  ; Segment header
  store i64 3477417000310825294, ptr %fbuf, align 1 ; "NanoVDB0"
  %pver = getelementptr i8, ptr %fbuf, i64 8
  %pgc = getelementptr i8, ptr %fbuf, i64 12
  %pcd = getelementptr i8, ptr %fbuf, i64 14
  store i32 67111939, ptr %pver, align 1
  store i16 1, ptr %pgc, align 1
  store i16 0, ptr %pcd, align 1

  ; GridMeta ("density", len 8 with NUL) at offset 16 (184 bytes -> ends at 200)
  %m1 = getelementptr i8, ptr %fbuf, i64 16
  %m1_fs = getelementptr i8, ptr %fbuf, i64 24
  %m1_nk = getelementptr i8, ptr %fbuf, i64 32
  %m1_ns = getelementptr i8, ptr %fbuf, i64 152
  %m1_nm = getelementptr i8, ptr %fbuf, i64 192
  %kh = call i64 @pbrt_nanovdb_string_hash(ptr @s_density)
  store i64 307296, ptr %m1, align 1
  store i64 307296, ptr %m1_fs, align 1
  store i64 %kh, ptr %m1_nk, align 1
  store i32 8, ptr %m1_ns, align 1
  call void @llvm.memcpy.p0.p0.i64(ptr %m1_nm, ptr @s_density, i64 8, i1 false)

  ; Grid payload starts at offset 200
  %b = getelementptr i8, ptr %fbuf, i64 200
  store i64 3477417000310825294, ptr %b, align 1
  %p28 = getelementptr i8, ptr %b, i64 28
  %p32 = getelementptr i8, ptr %b, i64 32
  store i32 1, ptr %p28, align 1
  store i64 307296, ptr %p32, align 1

  ; Map: invMat = diag(8,8,8), vecF = (0,0,0) -> world [0,1]^3 maps to index [0,8]^3
  %im0 = getelementptr i8, ptr %b, i64 332
  %im4 = getelementptr i8, ptr %b, i64 348
  %im8 = getelementptr i8, ptr %b, i64 364
  store float 8.0, ptr %im0, align 1
  store float 8.0, ptr %im4, align 1
  store float 8.0, ptr %im8, align 1

  ; WorldBBox: min=(0,0,0), max=(1,1,1)
  %wb3 = getelementptr i8, ptr %b, i64 584
  %wb4 = getelementptr i8, ptr %b, i64 592
  %wb5 = getelementptr i8, ptr %b, i64 600
  store double 1.0, ptr %wb3, align 1
  store double 1.0, ptr %wb4, align 1
  store double 1.0, ptr %wb5, align 1

  %pgc2 = getelementptr i8, ptr %b, i64 632
  %pgt2 = getelementptr i8, ptr %b, i64 636
  store i32 2, ptr %pgc2, align 1 ; FogVolume
  store i32 1, ptr %pgt2, align 1 ; Float

  ; TreeData at 672
  %prr = getelementptr i8, ptr %b, i64 696
  %pav = getelementptr i8, ptr %b, i64 728
  store i64 64, ptr %prr, align 1
  store i64 512, ptr %pav, align 1

  ; RootData at 736: indexBBox=(0,0,0)..(7,7,7), tableSize=1, bg=0.0, min=0.0, max=2.0
  %rb3 = getelementptr i8, ptr %b, i64 748
  %rb4 = getelementptr i8, ptr %b, i64 752
  %rb5 = getelementptr i8, ptr %b, i64 756
  %rts = getelementptr i8, ptr %b, i64 760
  %rmx = getelementptr i8, ptr %b, i64 772
  store i32 7, ptr %rb3, align 1
  store i32 7, ptr %rb4, align 1
  store i32 7, ptr %rb5, align 1
  store i32 1, ptr %rts, align 1
  store float 2.0, ptr %rmx, align 1

  ; Root tile 0 at 800 -> Upper at 896 (child = 160)
  %t0_ch = getelementptr i8, ptr %b, i64 808
  store i64 160, ptr %t0_ch, align 1

  ; Upper at 896 -> Lower at 271296
  %um0 = getelementptr i8, ptr %b, i64 5024
  %ut0 = getelementptr i8, ptr %b, i64 9152
  store i64 1, ptr %um0, align 1
  store i64 270400, ptr %ut0, align 1

  ; Lower at 271296 -> Leaf at 305152
  %lm0 = getelementptr i8, ptr %b, i64 271840
  %lt0 = getelementptr i8, ptr %b, i64 272384
  store i64 1, ptr %lm0, align 1
  store i64 33856, ptr %lt0, align 1

  ; Fill all 512 leaf voxels at 305248 with density = 2.0
  br label %l_loop
l_loop:
  %vi = phi i64 [ 0, %entry ], [ %vi1, %l_loop ]
  %bo = shl i64 %vi, 2
  %off = add i64 305248, %bo
  %vp = getelementptr i8, ptr %b, i64 %off
  store float 2.0, ptr %vp, align 1
  %vi1 = add i64 %vi, 1
  %more = icmp slt i64 %vi1, 512
  br i1 %more, label %l_loop, label %wr

wr:
  %ok = call i32 @pbrt_write_entire_file(ptr %path, ptr %fbuf, i64 307496)
  call void @lml_free(ptr %fbuf)
  ret void
}

define internal void @t_p6_nvdb_med() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 16
  %iter = alloca %struct.MajorantIter, align 16
  call void @p6_begin(ptr @t_nvdb)

  call void @p6_write_test_nvdb(ptr @s_nvdb_path)
  %dg = call ptr @lml_alloc_zero(i64 112)
  %rok = call i32 @pbrt_nanovdb_read_file(ptr @s_nvdb_path, ptr @s_density, ptr %dg)
  %k0 = icmp ne i32 %rok, 0
  call void @p6_check(i1 %k0)

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  store i32 4, ptr %f0, align 4
  call void @pbrt_xform_identity(ptr %f1)
  %wb = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %dg)
  store %struct.Bounds3f %wb, ptr %f2, align 4
  %sa = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 0.25)
  %ss = call %struct.Vec3f @pbrt_vec3_make(float 0.75, float 0.75, float 0.75)
  store %struct.Vec3f %sa, ptr %f3, align 4
  store %struct.Vec3f %ss, ptr %f4, align 4
  store float 1.0, ptr %f6, align 4
  store ptr %dg, ptr %f14, align 8
  call void @pbrt_medium_build_majorant(ptr %med)

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  ; Inside [0,1]^3 -> density=2.0 -> sigma_a + sigma_s > 0
  %p_in = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %mp_in = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p_in, <4 x float> %lams)
  %sa_in = extractvalue %struct.MediumProps %mp_in, 0
  %ss_in = extractvalue %struct.MediumProps %mp_in, 1
  %st_in = fadd <4 x float> %sa_in, %ss_in
  %avg_in = call float @pbrt_spec_avg(<4 x float> %st_in)
  %k1 = fcmp ogt float %avg_in, 1.0
  call void @p6_check(i1 %k1)

  ; Outside bounds -> 0
  %p_out = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 5.0, float 5.0)
  %mp_out = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p_out, <4 x float> %lams)
  %ss_out = extractvalue %struct.MediumProps %mp_out, 1
  %avg_out = call float @pbrt_spec_avg(<4 x float> %ss_out)
  %k2 = fcmp oeq float %avg_out, 0.0
  call void @p6_check(i1 %k2)

  ; DDA Majorant iterator across [0,1]^3 must return >=1 valid segment with maj >= sigma_t
  %ro = call %struct.Vec3f @pbrt_vec3_make(float -0.5, float 0.5, float 0.5)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 5.0, <4 x float> %lams, ptr %iter)
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sm = extractvalue %struct.MajorantSeg %seg, 2
  %avg_m = call float @pbrt_spec_avg(<4 x float> %sm)
  %k3 = icmp eq i32 %sv, 1
  %k4 = fcmp oge float %avg_m, %avg_in
  call void @p6_check(i1 %k3)
  call void @p6_check(i1 %k4)

  call void @pbrt_medium_free(ptr %med)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 9: DisplayServer host:port parser & format_upgrade (--format/--upgrade/--toply)
; ============================================================================

define internal void @t_p6_disp_fmt() nounwind {
entry:
  %ip = alloca i32, align 4
  %port = alloca i32, align 4
  %buf = alloca %struct.LmlByteBuf, align 8
  %ply_m = alloca %struct.PbrtTriMesh, align 8
  call void @p6_begin(ptr @t_disp)

  ; Valid host:port
  %ok1 = call i32 @pbrt_display_parse_hostport(ptr @s_lh_ok, ptr %ip, ptr %port)
  %ip1 = load i32, ptr %ip, align 4
  %pt1 = load i32, ptr %port, align 4
  %kd0 = icmp eq i32 %ok1, 1
  %kd1 = icmp eq i32 %ip1, 16777343 ; 0x0100007F (127.0.0.1 network order)
  %kd2 = icmp eq i32 %pt1, 14158
  call void @p6_check(i1 %kd0)
  call void @p6_check(i1 %kd1)
  call void @p6_check(i1 %kd2)

  %ok2 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_ok, ptr %ip, ptr %port)
  %pt2 = load i32, ptr %port, align 4
  %kd3 = icmp eq i32 %ok2, 1
  %kd4 = icmp eq i32 %pt2, 8080
  call void @p6_check(i1 %kd3)
  call void @p6_check(i1 %kd4)

  ; Invalid host:port edge cases must all return 0
  %b0 = call i32 @pbrt_display_parse_hostport(ptr @s_lh_bad, ptr %ip, ptr %port)
  %b1 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_bad1, ptr %ip, ptr %port)
  %b2 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_bad2, ptr %ip, ptr %port)
  %b3 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_bad3, ptr %ip, ptr %port)
  %b4 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_bad4, ptr %ip, ptr %port)
  %b5 = call i32 @pbrt_display_parse_hostport(ptr @s_ip_bad5, ptr %ip, ptr %port)
  %kb0 = icmp eq i32 %b0, 0
  %kb1 = icmp eq i32 %b1, 0
  %kb2 = icmp eq i32 %b2, 0
  %kb3 = icmp eq i32 %b3, 0
  %kb4 = icmp eq i32 %b4, 0
  %kb5 = icmp eq i32 %b5, 0
  call void @p6_check(i1 %kb0)
  call void @p6_check(i1 %kb1)
  call void @p6_check(i1 %kb2)
  call void @p6_check(i1 %kb3)
  call void @p6_check(i1 %kb4)
  call void @p6_check(i1 %kb5)

  ; format_upgrade: write v3 test scene -> test modes 1 (--format), 2 (--upgrade), 3 (--toply)
  %wf = call i32 @test_write_scene(ptr @s_fmt_path, ptr @s_fmt_src)
  %kwf = icmp ne i32 %wf, 0
  call void @p6_check(i1 %kwf)

  %r1 = call i32 @pbrt_scene_format_to_buf(ptr @s_fmt_path, i32 1, ptr %buf)
  %kf1 = icmp ne i32 %r1, 0
  call void @p6_check(i1 %kf1)
  %b1_d = load ptr, ptr %buf, align 8
  %b1_lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %b1_l = load i32, ptr %b1_lp, align 4
  %b1_v3_film = call i1 @p6_buf_contains(ptr %b1_d, i32 %b1_l, ptr @s_v3_film)
  call void @p6_check(i1 %b1_v3_film)
  %b1_v3_area = call i1 @p6_buf_contains(ptr %b1_d, i32 %b1_l, ptr @s_v3_area)
  call void @p6_check(i1 %b1_v3_area)
  call void @lml_buf_free(ptr %buf)

  %r2 = call i32 @pbrt_scene_format_to_buf(ptr @s_fmt_path, i32 2, ptr %buf)
  %kf2 = icmp ne i32 %r2, 0
  call void @p6_check(i1 %kf2)
  %b2_d = load ptr, ptr %buf, align 8
  %b2_lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %b2_l = load i32, ptr %b2_lp, align 4
  %has_dif = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_diffuse)
  %has_die = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_dielectric)
  %has_we = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_worldend)
  %no_we = xor i1 %has_we, true
  call void @p6_check(i1 %has_dif)
  call void @p6_check(i1 %has_die)
  call void @p6_check(i1 %no_we)
  %b2_rgb_film = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_rgb_film)
  call void @p6_check(i1 %b2_rgb_film)
  %b2_diffuse_area = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_diffuse_area)
  call void @p6_check(i1 %b2_diffuse_area)
  %b2_filename = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_filename)
  call void @p6_check(i1 %b2_filename)
  %b2_v3_film = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_v3_film)
  %b2_v3_film_absent = xor i1 %b2_v3_film, true
  call void @p6_check(i1 %b2_v3_film_absent)
  %b2_v3_area = call i1 @p6_buf_contains(ptr %b2_d, i32 %b2_l, ptr @s_v3_area)
  %b2_v3_area_absent = xor i1 %b2_v3_area, true
  call void @p6_check(i1 %b2_v3_area_absent)
  call void @lml_buf_free(ptr %buf)

  %r3 = call i32 @pbrt_scene_format_to_buf(ptr @s_fmt_path, i32 3, ptr %buf)
  %kf3 = icmp ne i32 %r3, 0
  call void @p6_check(i1 %kf3)
  %b3_d = load ptr, ptr %buf, align 8
  %b3_lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %b3_l = load i32, ptr %b3_lp, align 4
  %has_ply = call i1 @p6_buf_contains(ptr %b3_d, i32 %b3_l, ptr @s_plymesh)
  call void @p6_check(i1 %has_ply)
  %b3_face_indices = call i1 @p6_buf_contains(ptr %b3_d, i32 %b3_l, ptr @s_face_indices)
  call void @p6_check(i1 %b3_face_indices)
  call void @lml_buf_free(ptr %buf)

  ; Verify --toply actually wrote valid readable build/mesh_0.ply with 1 triangle
  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %ply_m, i8 0, i64 %msz, i1 false)
  %pr = call i32 @pbrt_ply_read(ptr @s_fmt_ply, ptr %ply_m)
  %kpr0 = icmp ne i32 %pr, 0
  call void @p6_check(i1 %kpr0)
  %nt_p = getelementptr %struct.PbrtTriMesh, ptr %ply_m, i64 0, i32 1
  %nt = load i32, ptr %nt_p, align 4
  %kpr1 = icmp eq i32 %nt, 1
  call void @p6_check(i1 %kpr1)
  %pP_p = getelementptr %struct.PbrtTriMesh, ptr %ply_m, i64 0, i32 2
  %pN_p = getelementptr %struct.PbrtTriMesh, ptr %ply_m, i64 0, i32 3
  %pUV_p = getelementptr %struct.PbrtTriMesh, ptr %ply_m, i64 0, i32 4
  %pI_p = getelementptr %struct.PbrtTriMesh, ptr %ply_m, i64 0, i32 5
  %fP = load ptr, ptr %pP_p, align 8
  %fN = load ptr, ptr %pN_p, align 8
  %fUV = load ptr, ptr %pUV_p, align 8
  %fI = load ptr, ptr %pI_p, align 8
  call void @lml_free(ptr %fP)
  call void @lml_free(ptr %fN)
  call void @lml_free(ptr %fUV)
  call void @lml_free(ptr %fI)

  ; Upgrade exact v3 names, preserving unrelated types with the same prefix.
  %other = call i32 @test_write_scene(ptr @s_fmt_path, ptr @s_fmt_other)
  %other_ok = icmp ne i32 %other, 0
  call void @p6_check(i1 %other_ok)
  %r4 = call i32 @pbrt_scene_format_to_buf(ptr @s_fmt_path, i32 2, ptr %buf)
  %kf4 = icmp ne i32 %r4, 0
  call void @p6_check(i1 %kf4)
  %b4_d = load ptr, ptr %buf, align 8
  %b4_lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %b4_l = load i32, ptr %b4_lp, align 4
  %b4_other_film = call i1 @p6_buf_contains(ptr %b4_d, i32 %b4_l, ptr @s_other_film)
  call void @p6_check(i1 %b4_other_film)
  %b4_other_area = call i1 @p6_buf_contains(ptr %b4_d, i32 %b4_l, ptr @s_other_area)
  call void @p6_check(i1 %b4_other_area)
  call void @lml_buf_free(ptr %buf)
  call void @p6_end()
  ret void
}

; A Film, a named texture and individual spectrum parameters have separate
; lifetimes. In particular an area source can outlive its current RGB space.
declare ptr @pbrt_colorspace_for_image(i32) memory(none)
declare ptr @pbrt_rgb_source_space(ptr captures(none)) memory(argmem: read)
declare <4 x float> @pbrt_light_eval_illum4(ptr, %struct.Vec3f, <4 x float>) memory(read)
declare <4 x float> @pbrt_illuminant_in_space(ptr, %struct.Vec3f, <4 x float>) memory(read)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.TrowbridgeReitz = type { float, float }
%struct.PbrtPreparedBSDF = type {
  i32, i32, float, float, %struct.Frame, %struct.Vec3f,
  %struct.TrowbridgeReitz, %struct.TrowbridgeReitz,
  <4 x float>, <4 x float>, <4 x float>, ptr, float, %struct.Vec3f
}
declare void @pbrt_material_bake(ptr, ptr, i32)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)
declare i32 @pbrt_find_named_spectrum_id(ptr)
declare float @pbrt_named_spectrum_eval(i32, float) memory(read)
@p6_cu_eta = private unnamed_addr constant [13 x i8] c"metal-Cu-eta\00"
@p6_ag_eta = private unnamed_addr constant [13 x i8] c"metal-Ag-eta\00"
@p6_cu_k = private unnamed_addr constant [11 x i8] c"metal-Cu-k\00"

; Raw bilerp values may extrapolate. Only the resulting diffuse reflectance is bounded.
define internal void @check_bilerp_reflectance(ptr captures(none) %texs, float %u, float %expected) nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %uv = insertvalue %struct.Vec2f zeroinitializer, float %u, 0
  %cs = call ptr @pbrt_colorspace_for_image(i32 1)
  %raw = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 0, ptr %cs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 0, <4 x float> <float 420.0, float 510.0, float 610.0, float 700.0>)
  %first = extractelement <4 x float> %raw, i32 0
  %raw_ok = fcmp oeq float %first, %u
  call void @p6_check(i1 %raw_ok)
  %status = call i32 @pbrt_bsdf_prepare(ptr %mat, i32 0, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> <float 420.0, float 510.0, float 610.0, float 700.0>, i32 0, ptr %prep)
  %ready = icmp ne i32 %status, 0
  call void @p6_check(i1 %ready)
  br i1 %ready, label %check, label %done
check:
  %refl = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %r = load float, ptr %refl, align 4
  %ok = fcmp oeq float %r, %expected
  call void @p6_check(i1 %ok)
  br label %done
done:
  ret void
}

; Check mixed RGB/named, default Cu and a coating with explicit Ag eta.
@t_glass_map = private unnamed_addr constant [19 x i8] c"phase6/rough_glass\00"
@s_glass_map = private unnamed_addr constant [28 x i8] c"tests/data/rough-glass.pbrt\00"

declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

; The same UV drives direct BSDF calls, prepared samples and the delta
; classification used by direct-light sampling.
@t_dtrans = private unnamed_addr constant [37 x i8] c"phase6/spectral_diffuse_transmission\00"

declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_cosine_hemisphere_pdf(float)

; Spectrum maxima are 0.75 and 1 after scaling. With uc=1/2 RGB sums
; would choose reflection even though the blue lane favors transmission.
define internal void @check_spectral_transmission(ptr captures(none) %m, <4 x float> %wl) nounwind {
entry:
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  %pdf = alloca float, align 8
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %wi = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %cp = call float @pbrt_cosine_hemisphere_pdf(float 1.0)
  %pt = fdiv float 1.0, 1.75
  %expected = fmul float %pt, %cp
  %sample_pdf = fdiv float %cp, 1.75
  %f = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %m, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0, i32 0, ptr %pdf)
  %actual = load float, ptr %pdf, align 4
  %ok0 = fcmp oeq float %actual, %expected
  call void @p6_check(i1 %ok0)
  %blue = extractelement <4 x float> %f, i32 1
  %ok1 = fcmp oeq float %blue, %cp
  call void @p6_check(i1 %ok1)
  %standalone = call float @pbrt_bsdf_pdf_diff_reg(ptr %m, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0)
  %ok2 = fcmp oeq float %standalone, %expected
  call void @p6_check(i1 %ok2)
  %a = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %m, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, float 0.5, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> %wl, i32 0, i32 0)
  %flags = extractvalue %struct.BSDFSample %a, 3
  %ok3 = icmp eq i32 %flags, 2
  call void @p6_check(i1 %ok3)
  %apdf = extractvalue %struct.BSDFSample %a, 2
  %ok4 = fcmp oeq float %apdf, %sample_pdf
  call void @p6_check(i1 %ok4)
  %status = call i32 @pbrt_bsdf_prepare(ptr %m, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> %wl, i32 0, ptr %prep)
  %ready = icmp ne i32 %status, 0
  call void @p6_check(i1 %ready)
  br i1 %ready, label %check, label %done
check:
  %fp = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0, ptr %pdf)
  %prepared = load float, ptr %pdf, align 4
  %ok5 = fcmp oeq float %prepared, %expected
  call void @p6_check(i1 %ok5)
  %only_pdf = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl)
  %ok6 = fcmp oeq float %only_pdf, %expected
  call void @p6_check(i1 %ok6)
  %b = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %n, %struct.Vec3f %x, float 0.5, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> %wl, i32 0)
  %flags_b = extractvalue %struct.BSDFSample %b, 3
  %ok7 = icmp eq i32 %flags_b, 2
  call void @p6_check(i1 %ok7)
  %bpdf = extractvalue %struct.BSDFSample %b, 2
  %ok8 = fcmp oeq float %bpdf, %sample_pdf
  call void @p6_check(i1 %ok8)
  br label %done
done:
  ret void
}

define internal void @t_p6_transmission() nounwind {
entry:
  %m = alloca %struct.PbrtMaterial, align 32
  call void @p6_begin(ptr @t_dtrans)
  store %struct.PbrtMaterial zeroinitializer, ptr %m, align 32
  store i32 3, ptr %m, align 4
  %r = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 1
  %t = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 2
  %scale_flag = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 3
  %rgb_r = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 4
  %rgb_t = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 5
  %scale = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 10
  store i32 -1, ptr %r, align 4
  store i32 -1, ptr %t, align 4
  store i32 1, ptr %scale_flag, align 4
  store %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, ptr %rgb_r, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %rgb_t, align 4
  store float 1.5, ptr %scale, align 4
  call void @check_spectral_transmission(ptr %m, <4 x float> <float 610.0, float 420.0, float 510.0, float 700.0>)
  call void @pbrt_material_bake(ptr %m, ptr null, i32 0)
  call void @check_spectral_transmission(ptr %m, <4 x float> <float 610.0, float 420.0, float 510.0, float 700.0>)
  call void @p6_end()
  ret void
}

@t_padding = private unnamed_addr constant [30 x i8] c"phase6/named_spectrum_padding\00"
@s_padding = private unnamed_addr constant [31 x i8] c"tests/data/named-spectrum.pbrt\00"
@p6_f11 = private unnamed_addr constant [10 x i8] c"glass-F11\00"
@p6_f2 = private unnamed_addr constant [12 x i8] c"stdillum-F2\00"

; Reference v4 glass at the padded short end and a normalized F2 illuminant
; at the long end. Exercise both direct lookups and the parsed material/light.
define internal void @t_p6_named_padding() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_padding)
  %id = call i32 @pbrt_find_named_spectrum_id(ptr @p6_f11)
  %eta = call float @pbrt_named_spectrum_eval(i32 %id, float 360.0625)
  %glass = fcmp oeq float %eta, f0x3FEF5CDF
  call void @p6_check(i1 %glass)
  %lo = call float @pbrt_named_spectrum_eval(i32 %id, float 358.0)
  %below = fcmp oeq float %lo, 0.0
  call void @p6_check(i1 %below)
  %ill = call i32 @pbrt_find_named_spectrum_id(ptr @p6_f2)
  %value = call float @pbrt_named_spectrum_eval(i32 %ill, float 782.6875)
  %f2 = fcmp oeq float %value, f0x3CA179BE
  call void @p6_check(i1 %f2)
  %hi = call float @pbrt_named_spectrum_eval(i32 %ill, float 832.0)
  %above = fcmp oeq float %hi, 0.0
  call void @p6_check(i1 %above)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_padding, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nm = load i32, ptr %nmp, align 4
  %nl = load i32, ptr %nlp, align 4
  %m_ok = icmp eq i32 %nm, 2
  %l_ok = icmp eq i32 %nl, 1
  %counts = and i1 %m_ok, %l_ok
  %parsed = and i1 %ok, %counts
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %sample, label %done
sample:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mp, align 8
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  call void @pbrt_material_bake(ptr %mat, ptr null, i32 0)
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %x = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  ; Actual hero wavelength from Kroken.
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 1, ptr null, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.Vec3f %z, float 0.75, %struct.Vec2f zeroinitializer, <4 x float> <float f0x43B55C26, float 480.0, float 530.0, float 680.0>)
  %actual = extractvalue %struct.BSDFSample %bs, 4
  %eta_ok = fcmp oeq float %actual, f0x3FEF5CDE
  call void @p6_check(i1 %eta_ok)
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %light = load ptr, ptr %lp, align 8
  %s = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f zeroinitializer, <4 x float> <float 360.0, float 475.0, float 550.0, float 782.0>)
  %last = extractelement <4 x float> %s, i32 3
  %light_ok = fcmp oeq float %last, f0x3CA179BF
  call void @p6_check(i1 %light_ok)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_rgb_grid = private unnamed_addr constant [16 x i8] c"phase6/rgb_grid\00"
@s_rgb_grid = private unnamed_addr constant [25 x i8] c"tests/data/rgb-grid.pbrt\00"

; The spectrum of a neutral RGB coefficient is constant. At the outer
; boundary the absent neighbor contributes zero, not the nearest voxel.
define internal void @check_grid_voxel(ptr %med, float %x, float %y, float %z, float %absorb, float %scatter, float %weight) nounwind {
entry:
  %p = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  %d = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %wl = extractvalue %struct.SampledWavelengths %sw, 0
  %props = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p, <4 x float> %wl)
  %a = extractvalue %struct.MediumProps %props, 0
  %s = extractvalue %struct.MediumProps %props, 1
  %le = extractvalue %struct.MediumProps %props, 2
  %a0 = insertelement <4 x float> poison, float %absorb, i32 0
  %s0 = insertelement <4 x float> poison, float %scatter, i32 0
  %want_a = shufflevector <4 x float> %a0, <4 x float> poison, <4 x i32> zeroinitializer
  %want_s = shufflevector <4 x float> %s0, <4 x float> poison, <4 x i32> zeroinitializer
  %ac = fcmp oeq <4 x float> %a, %want_a
  %sc = fcmp oeq <4 x float> %s, %want_s
  %same = and <4 x i1> %ac, %sc
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @p6_check(i1 %ok)
  %shadow = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.0, <4 x float> %wl, ptr null, ptr null)
  %expect = fadd <4 x float> %want_a, %want_s
  %tc = fcmp oeq <4 x float> %shadow, %expect
  %valid = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %tc)
  call void @p6_check(i1 %valid)
  ; Only the first voxel emits white light in the default sRGB space.
  %srgb = call ptr @pbrt_colorspace_for_image(i32 1)
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %white = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %one, <4 x float> %wl)
  %w0 = insertelement <4 x float> poison, float %weight, i32 0
  %weights = shufflevector <4 x float> %w0, <4 x float> poison, <4 x i32> zeroinitializer
  %want_le = fmul <4 x float> %white, %weights
  %lit = fcmp ogt <4 x float> %white, zeroinitializer
  %ec = fcmp oeq <4 x float> %le, %want_le
  %both = and <4 x i1> %lit, %ec
  %emission = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %both)
  call void @p6_check(i1 %emission)
  ret void
}

define internal void @check_grid_samples(ptr %med) nounwind {
entry:
  ; Two centers, their midpoint, and the lower boundary.
  call void @check_grid_voxel(ptr %med, float 0.25, float 0.25, float 0.25, float 0.5, float 0.5, float 1.0)
  call void @check_grid_voxel(ptr %med, float 0.5, float 0.25, float 0.25, float 1.0, float 0.25, float 0.5)
  call void @check_grid_voxel(ptr %med, float 0.75, float 0.25, float 0.25, float 1.5, float 0.0, float 0.0)
  call void @check_grid_voxel(ptr %med, float 0.0, float 0.25, float 0.25, float 0.25, float 0.25, float 0.5)
  ; All eight weights are positive. At fractions (1/2, 3/4, 7/8)
  ; the scaled coefficients are 83/64 and 84/64. Voxel 000 gets 1/64.
  call void @check_grid_voxel(ptr %med, float 0.5, float 0.625, float 0.6875, float 1.296875, float 1.3125, float 0.015625)
  ret void
}

define internal void @test_rgb_grid() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %raw = alloca %struct.PbrtMedium, align 32
  call void @p6_begin(ptr @t_rgb_grid)
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @s_rgb_grid, ptr %sc)
  %ok = icmp ne i32 %parsed, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %n = load i32, ptr %np, align 4
  %one = icmp eq i32 %n, 1
  %ready = and i1 %ok, %one
  call void @p6_check(i1 %ready)
  br i1 %ready, label %media, label %done
media:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %med = load ptr, ptr %mp, align 8
  ; Parsing already baked the spectra alongside the majorant grid.
  %gp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %grid = load ptr, ptr %gp, align 8
  %present = icmp ne ptr %grid, null
  call void @p6_check(i1 %present)
  call void @check_grid_samples(ptr %med)
  ; Borrow the RGB arrays without the cache. Only the scene owns them.
  %end = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %bytes = ptrtoint ptr %end to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %raw, ptr %med, i64 %bytes, i1 false)
  %rawgp = getelementptr %struct.PbrtMedium, ptr %raw, i64 0, i32 20
  store ptr null, ptr %rawgp, align 8
  call void @check_grid_samples(ptr %raw)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_custom = private unnamed_addr constant [22 x i8] c"phase6/custom_spectra\00", align 1
@s_custom = private unnamed_addr constant [31 x i8] c"tests/data/spectrum/scene.pbrt\00", align 1

%struct.MedRayCache = type {
  i32, i32, float, float,
  <4 x float>, <4 x float>, <4 x float>, <4 x float>,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float
}

declare void @pbrt_medium_bake(ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)

; Two lanes round onto the exact endpoints of sigma_a. Verify the same
; non-RGB extinction before and after baking and in the per-ray cache.
define internal void @p6_check_medium_curve(ptr %med) nounwind {
entry:
  %iter = alloca %struct.MajorantIter, align 32
  %cache = alloca %struct.MedRayCache, align 32
  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %d = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %wl = fadd <4 x float> zeroinitializer, <float 449.25, float 482.125, float 635.125, float 651.0>
  br label %sample
sample:
  %baked = phi i1 [ false, %entry ], [ true, %bake ]
  %props = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p, <4 x float> %wl)
  %a = extractvalue %struct.MediumProps %props, 0
  %s = extractvalue %struct.MediumProps %props, 1
  %sum = fadd <4 x float> %a, %s
  %ac = fcmp oeq <4 x float> %a, <float 0.0, float 0.25, float 0.75, float 0.0>
  %sc = fcmp oeq <4 x float> %s, <float 0.0, float 1.0, float 1.25, float 0.0>
  %same = and <4 x i1> %ac, %sc
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @p6_check(i1 %ok)
  %shadow = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.0, <4 x float> %wl, ptr null, ptr null)
  %shadow_c = fcmp oeq <4 x float> %shadow, %sum
  %shadow_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %shadow_c)
  call void @p6_check(i1 %shadow_ok)
  call void @pbrt_medium_iter_init_cached(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.25, <4 x float> %wl, ptr %iter, ptr %cache, i32 0)
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %maj = extractvalue %struct.MajorantSeg %seg, 2
  %maj_c = fcmp oeq <4 x float> %maj, %sum
  %maj_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %maj_c)
  call void @p6_check(i1 %maj_ok)
  %ray = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.0, <4 x float> %wl, ptr null, ptr null, ptr %cache)
  %ca = extractvalue %struct.MediumProps %ray, 0
  %cs = extractvalue %struct.MediumProps %ray, 1
  %ca_ok = fcmp oeq <4 x float> %ca, %a
  %cs_ok = fcmp oeq <4 x float> %cs, %s
  %cached = and <4 x i1> %ca_ok, %cs_ok
  %cache_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cached)
  call void @p6_check(i1 %cache_ok)

  ; At 635 nm the unscaled coefficients are 3/8 and 5/8. For scale 1/517
  ; rounding their products separately adds one ULP in both precisions.
  %scale_ptr = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %old_scale = load float, ptr %scale_ptr, align 4
  %scale = fdiv float 1.0, 517.0
  store float %scale, ptr %scale_ptr, align 4
  %scaled = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p, <4 x float> %wl)
  %scaled_a = extractvalue %struct.MediumProps %scaled, 0
  %scaled_s = extractvalue %struct.MediumProps %scaled, 1
  %scaled_t = fadd <4 x float> %scaled_a, %scaled_s
  %third = extractelement <4 x float> %scaled_t, i32 2
  %higher = fcmp ogt float %third, %scale
  call void @p6_check(i1 %higher)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.25, <4 x float> %wl, ptr %iter)
  %seg2 = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %maj2 = extractvalue %struct.MajorantSeg %seg2, 2
  %scaled_c = fcmp oeq <4 x float> %maj2, %scaled_t
  %scaled_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %scaled_c)
  call void @p6_check(i1 %scaled_ok)
  store float %old_scale, ptr %scale_ptr, align 4
  br i1 %baked, label %done, label %bake
bake:
  call void @pbrt_medium_bake(ptr %med)
  br label %sample
done:
  ret void
}

declare float @pbrt_mat_eval_eta(ptr, float) nounwind memory(read)

; Read the actual prepared spectra. The third lane is beyond the original
; six-pair limit and the outer two lie just outside the table's support.
define internal void @t_p6_custom_spectra() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  call void @p6_begin(ptr @t_custom)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_custom, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nm = load i32, ptr %nmp, align 4
  %nl = load i32, ptr %nlp, align 4
  %m_ok = icmp eq i32 %nm, 8
  %l_ok = icmp eq i32 %nl, 1
  %counts = and i1 %m_ok, %l_ok
  %parsed = and i1 %ok, %counts
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %sample, label %done
sample:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mp, align 8
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %tp, align 8
  %ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nt = load i32, ptr %ntp, align 4
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %x = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  br label %loop
loop:
  %i = phi i32 [ 1, %sample ], [ %next, %advance ]
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %i
  call void @pbrt_material_bake(ptr %mat, ptr %textures, i32 %nt)
  %glass = icmp sle i32 %i, 2
  br i1 %glass, label %dielectric, label %prepare
dielectric:
  %lo = call float @pbrt_mat_eval_eta(ptr %mat, float 449.5)
  %frac = call float @pbrt_mat_eval_eta(ptr %mat, float 465.5)
  %late = call float @pbrt_mat_eval_eta(ptr %mat, float 635.0)
  %hi = call float @pbrt_mat_eval_eta(ptr %mat, float 650.5)
  %a = fcmp oeq float %lo, 1.0
  %b = fcmp oeq float %frac, 1.375
  %c = fcmp oeq float %late, 1.625
  %d = fcmp oeq float %hi, 1.0
  call void @p6_check(i1 %a)
  call void @p6_check(i1 %b)
  call void @p6_check(i1 %c)
  call void @p6_check(i1 %d)
  br label %advance
prepare:
  %ready = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %i, ptr %textures, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> <float 449.5, float 465.5, float 635.0, float 650.5>, i32 0, ptr %prep)
  %ready_ok = icmp ne i32 %ready, 0
  call void @p6_check(i1 %ready_ok)
  br i1 %ready_ok, label %check, label %advance
check:
  %v0p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %v1p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %is_k = icmp eq i32 %i, 4
  %vp = select i1 %is_k, ptr %v1p, ptr %v0p
  %v = load <4 x float>, ptr %vp, align 16
  %cmp = fcmp oeq <4 x float> %v, <float 0.0, float 0.375, float 0.625, float 0.0>
  %match = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp)
  call void @p6_check(i1 %match)
  %coated = icmp eq i32 %i, 7
  br i1 %coated, label %coating, label %advance
coating:
  ; All three independently owned curves must survive material baking.
  %interface_eta = call float @pbrt_mat_eval_eta(ptr %mat, float 635.0)
  %interface_ok = fcmp oeq float %interface_eta, 1.625
  call void @p6_check(i1 %interface_ok)
  %k = load <4 x float>, ptr %v1p, align 16
  %k_cmp = fcmp oeq <4 x float> %k, <float 2.0, float 2.0, float 2.0, float 2.0>
  %k_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %k_cmp)
  call void @p6_check(i1 %k_ok)
  br label %advance
advance:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %nm
  br i1 %more, label %loop, label %emitter
emitter:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %light = load ptr, ptr %lp, align 8
  %s = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f zeroinitializer, <4 x float> <float 449.0, float 482.0, float 635.0, float 651.0>)
  %lcmp = fcmp oeq <4 x float> %s, <float 0.0, float 0.5, float 0.625, float 0.0>
  %lmatch = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %lcmp)
  call void @p6_check(i1 %lmatch)
  %mednp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %nmed = load i32, ptr %mednp, align 4
  %med_ok = icmp eq i32 %nmed, 2
  call void @p6_check(i1 %med_ok)
  br i1 %med_ok, label %media, label %done
media:
  %medp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %mist = load ptr, ptr %medp, align 8
  %grid = getelementptr %struct.PbrtMedium, ptr %mist, i64 1
  call void @p6_check_medium_curve(ptr %mist)
  call void @p6_check_medium_curve(ptr %grid)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_cloud = private unnamed_addr constant [21 x i8] c"phase6/cloud_density\00", align 1
@s_cloud = private unnamed_addr constant [22 x i8] c"tests/data/cloud.pbrt\00", align 1

; In medium space this is (.375, .625, .125). v4 sampled with unit absorption
; and scattering. The majorant is independent of the point density.
define internal void @p6_check_cloud(ptr %med, float %expected) nounwind {
entry:
  %iter = alloca %struct.MajorantIter, align 32
  %p = call %struct.Vec3f @pbrt_vec3_make(float -2.25, float 4.3125, float 2.5)
  %d = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %wl = fadd <4 x float> zeroinitializer, <float 449.25, float 482.125, float 635.125, float 651.0>
  %e = insertelement <4 x float> poison, float %expected, i32 0
  %ref = shufflevector <4 x float> %e, <4 x float> poison, <4 x i32> zeroinitializer
  br label %sample
sample:
  %baked = phi i1 [ false, %entry ], [ true, %bake ]
  %mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p, <4 x float> %wl)
  %a = extractvalue %struct.MediumProps %mp, 0
  %s = extractvalue %struct.MediumProps %mp, 1
  %ac = fcmp oeq <4 x float> %a, %ref
  %sc = fcmp oeq <4 x float> %s, %ref
  %sum = fadd <4 x float> %ref, %ref
  %shadow = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.0, <4 x float> %wl, ptr null, ptr null)
  %tc = fcmp oeq <4 x float> %shadow, %sum
  %as = and <4 x i1> %ac, %sc
  %same = and <4 x i1> %as, %tc
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @p6_check(i1 %ok)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %p, %struct.Vec3f %d, float 0.25, <4 x float> %wl, ptr %iter)
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %valid = extractvalue %struct.MajorantSeg %seg, 3
  %hit = icmp eq i32 %valid, 1
  call void @p6_check(i1 %hit)
  %maj = extractvalue %struct.MajorantSeg %seg, 2
  %mc = fcmp oeq <4 x float> %maj, <float 2.0, float 2.0, float 2.0, float 2.0>
  %majorant = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %mc)
  call void @p6_check(i1 %majorant)
  br i1 %baked, label %done, label %bake
bake:
  call void @pbrt_medium_bake(ptr %med)
  br label %sample
done:
  ret void
}

define internal void @t_p6_cloud_density() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_cloud)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_cloud, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %n = load i32, ptr %np, align 4
  %count = icmp eq i32 %n, 4
  %parsed = and i1 %ok, %count
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %media, label %done
media:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %m = load ptr, ptr %mp, align 8
  %m0 = getelementptr %struct.PbrtMedium, ptr %m, i64 0
  call void @p6_check_cloud(ptr %m0, float f0x3EC18DB3)
  %m1 = getelementptr %struct.PbrtMedium, ptr %m, i64 1
  call void @p6_check_cloud(ptr %m1, float f0x3EB3321D)
  %m2 = getelementptr %struct.PbrtMedium, ptr %m, i64 2
  call void @p6_check_cloud(ptr %m2, float f0x3E9E5928)
  %m3 = getelementptr %struct.PbrtMedium, ptr %m, i64 3
  call void @p6_check_cloud(ptr %m3, float 0.0)

  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_material_curves = private unnamed_addr constant [24 x i8] c"phase6/material_spectra\00", align 1
@s_material_curves = private unnamed_addr constant [35 x i8] c"tests/data/spectrum/materials.pbrt\00", align 1

define internal void @t_p6_material_spectra() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  %sigma = alloca <4 x float>, align 32
  %rho = alloca <4 x float>, align 32
  call void @p6_begin(ptr @t_material_curves)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_material_curves, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nm = load i32, ptr %nmp, align 4
  %m_ok = icmp eq i32 %nm, 17
  %parsed = and i1 %ok, %m_ok
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %sample, label %done
sample:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mp, align 8
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %tp, align 8
  %ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nt = load i32, ptr %ntp, align 4
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %x = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %wl = fadd <4 x float> zeroinitializer, <float 449.5, float 465.5, float 635.0, float 650.5>
  br label %loop
loop:
  ; The second group uses named constant textures. The fifth entry
  ; tests a conductor in that group and bilinear interpolation in the first.
  %index = phi i32 [ 1, %sample ], [ %next, %advance ]
  %shared = icmp sgt i32 %index, 8
  %local = sub i32 %index, 8
  %i = select i1 %shared, i32 %local, i32 %index
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %index
  call void @pbrt_material_bake(ptr %mat, ptr %textures, i32 %nt)
  %relative = sub i32 %i, 6
  %subsurface = icmp ult i32 %relative, 2
  br i1 %subsurface, label %sss, label %surface
surface:
  %ready = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %index, ptr %textures, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f { float 0.5, float 0.5 }, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, i32 0, ptr %prep)
  %ready_ok = icmp ne i32 %ready, 0
  call void @p6_check(i1 %ready_ok)
  br i1 %ready_ok, label %check, label %advance
check:
  %v0p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %v1p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %v2p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 10
  %cd = icmp eq i32 %i, 1
  %cc = icmp eq i32 %i, 2
  %slot0 = select i1 %cd, ptr %v1p, ptr %v0p
  %slot = select i1 %cc, ptr %v2p, ptr %slot0
  %v = load <4 x float>, ptr %slot, align 16
  %wide = icmp eq i32 %i, 4
  %narrow = icmp eq i32 %i, 8
  %color = or i1 %wide, %narrow
  br i1 %color, label %hair, label %check_spectrum
hair:
  ; HairBxDF::SigmaAFromReflectance at the four wavelengths above.
  %third = select i1 %narrow, float f0x7F800000, float f0x3BD0C393
  %hair_ref = insertelement <4 x float> <float f0x7F800000, float f0x3CE34A32, float 0.0, float f0x7F800000>, float %third, i32 2
  %hair_match = fcmp oeq <4 x float> %v, %hair_ref
  %hair_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %hair_match)
  call void @p6_check(i1 %hair_ok)
  br label %advance
check_spectrum:
  %bilerp = icmp eq i32 %index, 5
  %expected = select i1 %bilerp, <4 x float> <float 0.125, float 0.3125, float 0.4375, float 0.125>, <4 x float> <float 0.0, float 0.375, float 0.625, float 0.0>
  %cmp = fcmp oeq <4 x float> %v, %expected
  %match = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp)
  call void @p6_check(i1 %match)
  %coated = icmp eq i32 %index, 10
  %bare = icmp eq i32 %index, 13
  %metal = or i1 %coated, %bare
  br i1 %metal, label %conductor, label %advance
conductor:
  %eta = load <4 x float>, ptr %v0p, align 16
  %k = load <4 x float>, ptr %v1p, align 16
  %eta_cmp = fcmp oeq <4 x float> %eta, %expected
  %k_cmp = fcmp oeq <4 x float> %k, %expected
  %both = and <4 x i1> %eta_cmp, %k_cmp
  %metal_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %both)
  call void @p6_check(i1 %metal_ok)
  br label %advance
sss:
  %table = call ptr @pbrt_bssrdf_eval_tabulated_params(ptr %mat, ptr %textures, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, ptr %sigma, ptr %rho, ptr null)
  %table_ok = icmp ne ptr %table, null
  call void @p6_check(i1 %table_ok)
  %st = load <4 x float>, ptr %sigma, align 32
  %direct = icmp eq i32 %i, 6
  %sum = select i1 %direct, <4 x float> <float 1.0, float 1.375, float 1.625, float 1.0>, <4 x float> <float 1.0, float 1.0, float 0.5, float 0.5>
  %stcmp = fcmp oeq <4 x float> %st, %sum
  %stok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %stcmp)
  call void @p6_check(i1 %stok)
  %r = load <4 x float>, ptr %rho, align 32
  %want_rho = select i1 %direct, <4 x float> <float 1.0, float f0x3F3A2E8C, float f0x3F1D89D9, float 1.0>, <4 x float> <float 0.0, float f0x3F6FE7BB, float f0x3F7C6E1C, float 0.0>
  %rho_match = fcmp oeq <4 x float> %r, %want_rho
  %rho_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %rho_match)
  call void @p6_check(i1 %rho_ok)
  br label %advance
advance:
  %next = add i32 %index, 1
  %more = icmp slt i32 %next, %nm
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

define internal void @t_p6_rough_glass() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  %pdf = alloca float, align 8
  call void @p6_begin(ptr @t_glass_map)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_glass_map, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nt = load i32, ptr %ntp, align 4
  %nm = load i32, ptr %nmp, align 4
  %one = icmp eq i32 %nt, 1
  %four = icmp eq i32 %nm, 4
  %enough = and i1 %one, %four
  %parsed = and i1 %ok, %enough
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %setup, label %done
setup:
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %texs = load ptr, ptr %tp, align 8
  %mats = load ptr, ptr %mp, align 8
  %m1 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  %m3 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 3
  call void @pbrt_material_bake(ptr %m1, ptr %texs, i32 %nt)
  call void @pbrt_material_bake(ptr %m2, ptr %texs, i32 %nt)
  call void @pbrt_material_bake(ptr %m3, ptr %texs, i32 %nt)
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %uv = insertvalue %struct.Vec2f zeroinitializer, float 1.0, 0
  %wl = fadd <4 x float> zeroinitializer, <float 420.0, float 510.0, float 610.0, float 700.0>
  %left = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %nm, i32 1, i32 0, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, <4 x float> %wl)
  %right = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %nm, i32 1, i32 0, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, <4 x float> %wl)
  %matched = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %nm, i32 3, i32 0, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, <4 x float> %wl)
  %smooth = icmp eq i32 %left, 1
  %rough = icmp eq i32 %right, 0
  %transparent = icmp eq i32 %matched, 1
  call void @p6_check(i1 %smooth)
  call void @p6_check(i1 %rough)
  call void @p6_check(i1 %transparent)
  %slopes = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %r = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 1, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, i32 0, ptr %prep)
  %valid = icmp ne i32 %r, 0
  call void @p6_check(i1 %valid)
  br i1 %valid, label %inspect, label %next
inspect:
  %tr = load %struct.TrowbridgeReitz, ptr %slopes, align 4
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %valid_x = fcmp oeq float %ax, 0.5
  %valid_y = fcmp oeq float %ay, 0.5
  call void @p6_check(i1 %valid_x)
  call void @p6_check(i1 %valid_y)
  %f = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 1, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, %struct.Vec3f %z, <4 x float> %wl, i32 0, i32 0, ptr %pdf)
  %direct = load float, ptr %pdf, align 4
  %pre = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %z, %struct.Vec3f %z, <4 x float> %wl, i32 0, ptr %pdf)
  %cached = load float, ptr %pdf, align 4
  %fx = extractelement <4 x float> %f, i32 0
  %px = extractelement <4 x float> %pre, i32 0
  %nonzero = fcmp ogt float %fx, 0.0
  %reflectance = fcmp oeq float %fx, %px
  %positive = fcmp ogt float %direct, 0.0
  %density = fcmp oeq float %direct, %cached
  %other = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 1, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, %struct.Vec3f %z, <4 x float> %wl, i32 0)
  %independent = fcmp oeq float %direct, %other
  call void @p6_check(i1 %nonzero)
  call void @p6_check(i1 %reflectance)
  call void @p6_check(i1 %positive)
  call void @p6_check(i1 %density)
  call void @p6_check(i1 %independent)
  %sample = insertvalue %struct.Vec2f {float 0.25, float 0.0}, float 0.5, 1
  %a = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 1, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, float 0.5, %struct.Vec2f %sample, <4 x float> %wl, i32 0, i32 0)
  %b = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %z, %struct.Vec3f %x, float 0.5, %struct.Vec2f %sample, <4 x float> %wl, i32 0)
  %ap = extractvalue %struct.BSDFSample %a, 2
  %bp = extractvalue %struct.BSDFSample %b, 2
  %af = extractvalue %struct.BSDFSample %a, 3
  %bf = extractvalue %struct.BSDFSample %b, 3
  %sampled = fcmp ogt float %ap, 0.0
  %same_pdf = fcmp oeq float %ap, %bp
  %same_flags = icmp eq i32 %af, %bf
  call void @p6_check(i1 %sampled)
  call void @p6_check(i1 %same_pdf)
  call void @p6_check(i1 %same_flags)
  br label %next
next:
  %r2 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 2, ptr %texs, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, i32 0, ptr %prep)
  %anisotropic = icmp ne i32 %r2, 0
  call void @p6_check(i1 %anisotropic)
  br i1 %anisotropic, label %axes, label %done
axes:
  %tr2 = load %struct.TrowbridgeReitz, ptr %slopes, align 4
  %au = extractvalue %struct.TrowbridgeReitz %tr2, 0
  %av = extractvalue %struct.TrowbridgeReitz %tr2, 1
  %eta_p = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %eta = load float, ptr %eta_p, align 4
  %valid_u = fcmp oeq float %au, 0.25
  %valid_v = fcmp oeq float %av, 0.375
  %dispersive = fcmp ogt float %eta, 1.5
  call void @p6_check(i1 %valid_u)
  call void @p6_check(i1 %valid_v)
  call void @p6_check(i1 %dispersive)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

define internal void @p6_check_conductor(ptr %mats, i32 %index, ptr %eta_name, float %interface) nounwind {
entry:
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %index
  call void @pbrt_material_bake(ptr %mp, ptr null, i32 0)
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %x = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %status = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %index, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %z, %struct.Vec3f %x, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> <float 410.25, float 480.0, float 550.5, float 700.0>, i32 0, ptr %prep)
  %ok = icmp ne i32 %status, 0
  call void @p6_check(i1 %ok)
  br i1 %ok, label %check, label %done
check:
  %kp = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %k = load <4 x float>, ptr %kp, align 16
  %actual = extractelement <4 x float> %k, i32 2
  %kid = call i32 @pbrt_find_named_spectrum_id(ptr @p6_cu_k)
  %raw = call float @pbrt_named_spectrum_eval(i32 %kid, float 550.5)
  %want = fdiv float %raw, %interface
  %k_ok = fcmp oeq float %actual, %want
  call void @p6_check(i1 %k_ok)
  %has_eta = icmp ne ptr %eta_name, null
  br i1 %has_eta, label %eta, label %done
eta:
  %ep = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %e = load <4 x float>, ptr %ep, align 16
  %measured = extractelement <4 x float> %e, i32 0
  %eid = call i32 @pbrt_find_named_spectrum_id(ptr %eta_name)
  %base = call float @pbrt_named_spectrum_eval(i32 %eid, float 410.25)
  %target = fdiv float %base, %interface
  %e_ok = fcmp oeq float %measured, %target
  call void @p6_check(i1 %e_ok)
  br label %done
done:
  ret void
}

@t_camera_motion = private unnamed_addr constant [30 x i8] c"phase6/identity_camera_motion\00"
declare float @pbrt_wavefront_area_pdf(ptr, ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.Ray @pbrt_wavefront_transform_camera_ray(ptr, %struct.Ray)

define internal void @t_p6_camera_motion() nounwind {
entry:
  %motion = alloca %struct.SquareMatrix4, align 32
  call void @p6_begin(ptr @t_camera_motion)
  call void @pbrt_mat4_identity(ptr %motion)
  %ray = call %struct.Ray @pbrt_wavefront_transform_camera_ray(ptr %motion, %struct.Ray {
      %struct.Vec3f {float 0.125, float -0.25, float 0.0},
      %struct.Vec3f {float 0.5, float -0.5, float 1.0}, float 0.375, i32 7 })
  %z = extractvalue %struct.Ray %ray, 0, 2
  %time = extractvalue %struct.Ray %ray, 2
  %medium = extractvalue %struct.Ray %ray, 3
  %shift = fcmp oeq float %z, f0x33200000
  %preserve_time = fcmp oeq float %time, 0.375
  %preserve_medium = icmp eq i32 %medium, 7
  call void @p6_check(i1 %shift)
  call void @p6_check(i1 %preserve_time)
  call void @p6_check(i1 %preserve_medium)
  call void @p6_end()
  ret void
}

@t_med_emit = private unnamed_addr constant [23 x i8] c"phase6/medium_emission\00"
@s_med_emit = private unnamed_addr constant [32 x i8] c"tests/data/medium-emission.pbrt\00"
declare <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr)

; Compare SamplePoint emission at 477.5 nm, including dense spectral rounding,
; and verify that the shadow path samples the same extinction in every lane.
define internal float @check_medium_point(ptr %media, i64 %i, float %x, float %expected) nounwind {
entry:
  %med = getelementptr %struct.PbrtMedium, ptr %media, i64 %i
  %p = insertvalue %struct.Vec3f { float 0.0, float 0.5, float 0.5 }, float %x, 0
  %mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p, <4 x float> <float 477.5, float 595.0, float 712.5, float 830.0>)
  %le = extractvalue %struct.MediumProps %mp, 2
  %first = extractelement <4 x float> %le, i32 0
  %same = fcmp oeq float %first, %expected
  call void @p6_check(i1 %same)
  %a = extractvalue %struct.MediumProps %mp, 0
  %b = extractvalue %struct.MediumProps %mp, 1
  %sigma = fadd <4 x float> %a, %b
  %shadow = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med, %struct.Vec3f %p, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 0.0, <4 x float> <float 477.5, float 595.0, float 712.5, float 830.0>, ptr null, ptr null)
  %eq = fcmp oeq <4 x float> %sigma, %shadow
  %bits = bitcast <4 x i1> %eq to i4
  %consistent = icmp eq i4 %bits, -1
  call void @p6_check(i1 %consistent)
  %sa = extractelement <4 x float> %a, i32 0
  ret float %sa
}

define internal void @t_p6_medium_emission() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_med_emit)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_med_emit, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %n = load i32, ptr %np, align 4
  %count_ok = icmp eq i32 %n, 7
  %parsed = and i1 %ok, %count_ok
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %media = load ptr, ptr %mp, align 8
  %a0 = call float @check_medium_point(ptr %media, i64 0, float 0.25, float f0x3CE4917E)
  %a1 = call float @check_medium_point(ptr %media, i64 1, float 0.5, float f0x3F33C032)
  %a2 = call float @check_medium_point(ptr %media, i64 2, float 0.40625, float f0x3FB4044C)
  %a3 = call float @check_medium_point(ptr %media, i64 3, float 0.5, float f0x3E175FD4)
  %a4 = call float @check_medium_point(ptr %media, i64 4, float 0.5, float f0x3D3D3A31)
  %a5 = call float @check_medium_point(ptr %media, i64 5, float 0.5, float f0x3E015E8E)
  %a6 = call float @check_medium_point(ptr %media, i64 6, float 0.40625, float f0x3C27A814)
  %sa_ok = fcmp oeq float %a6, f0x3E88CF21
  call void @p6_check(i1 %sa_ok)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_sss_scale = private unnamed_addr constant [33 x i8] c"phase6/subsurface_spectral_scale\00"
@s_sss_scale = private unnamed_addr constant [33 x i8] c"tests/data/subsurface-scale.pbrt\00"
declare ptr @pbrt_bssrdf_eval_tabulated_params(ptr, ptr, %struct.Vec3f, i32, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, ptr, ptr, ptr)

; Scaling the RGB coefficients first changes the fitted spectrum. Verify the
; inputs to both material modes and that the fitted spectrum uses the scale.
define internal void @t_p6_subsurface_scale() nounwind {
entry:
  %sigma = alloca <4 x float>, align 32
  %rho = alloca <4 x float>, align 32
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_sss_scale)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_sss_scale, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %n = load i32, ptr %np, align 4
  %count_ok = icmp eq i32 %n, 4
  %parsed = and i1 %ok, %count_ok
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mp, align 8
  %apple = fdiv float 229.0, 100.0
  br label %loop
loop:
  %i = phi i64 [ 1, %inspect ], [ %next, %loop ]
  %cp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %i, i32 5, i32 0
  %sp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %i, i32 10
  %r = load float, ptr %cp, align 4
  %scale = load float, ptr %sp, align 4
  %mfp = icmp eq i64 %i, 3
  %expected = select i1 %mfp, float 0.25, float %apple
  %raw = fcmp oeq float %r, %expected
  %three = fcmp oeq float %scale, 3.0
  call void @p6_check(i1 %raw)
  call void @p6_check(i1 %three)
  %next = add i64 %i, 1
  br i1 %mfp, label %evaluate, label %loop
evaluate:
  %preset = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  %direct = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  call void @pbrt_material_bake(ptr %preset, ptr null, i32 0)
  %z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %wl = fadd <4 x float> zeroinitializer, <float 510.0, float 560.0, float 610.0, float 660.0>
  %baked_table = call ptr @pbrt_bssrdf_eval_tabulated_params(ptr %preset, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, ptr %sigma, ptr %rho, ptr null)
  %baked = load <4 x float>, ptr %sigma, align 32
  %dynamic_table = call ptr @pbrt_bssrdf_eval_tabulated_params(ptr %direct, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, ptr %sigma, ptr %rho, ptr null)
  %dynamic = load <4 x float>, ptr %sigma, align 32
  %scale_p = getelementptr %struct.PbrtMaterial, ptr %preset, i64 0, i32 10
  store float 0.0, ptr %scale_p, align 4
  %disabled_table = call ptr @pbrt_bssrdf_eval_tabulated_params(ptr %preset, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %z, <4 x float> %wl, ptr %sigma, ptr %rho, ptr null)
  %disabled = load <4 x float>, ptr %sigma, align 32
  %positive4 = fcmp ogt <4 x float> %baked, zeroinitializer
  %same4 = fcmp oeq <4 x float> %baked, %dynamic
  %zero4 = fcmp oeq <4 x float> %disabled, zeroinitializer
  %positive = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %positive4)
  %same = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same4)
  %zero = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %zero4)
  call void @p6_check(i1 %positive)
  call void @p6_check(i1 %same)
  call void @p6_check(i1 %zero)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_portal_illuminance = private unnamed_addr constant [26 x i8] c"phase6/portal_illuminance\00"
@s_illuminance_file = private unnamed_addr constant [35 x i8] c"tests/data/portal-illuminance.pbrt\00"
; CPU v4 scales for a one-pixel portal, zero map, uniform source and env.exr with/without a portal.
@illuminance_scale_ref = private constant [5 x float] [
  float f0x3CCD72E5, float f0x3C3FA887, float f0x3DCD72DD, float f0x3DE24132, float f0x3DE24132
]

define internal void @t_p6_portal_illuminance() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_portal_illuminance)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_illuminance_file, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 19
  %n = load i32, ptr %np, align 4
  %count = icmp eq i32 %n, 5
  %parsed = and i1 %ok, %count
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 18
  %lights = load ptr, ptr %lp, align 8
  br label %loop
loop:
  %i = phi i64 [ 0, %inspect ], [ %next, %loop ]
  %sp = getelementptr %struct.PbrtLight, ptr %lights, i64 %i, i32 3
  %stored = load float, ptr %sp, align 4
  %ref = getelementptr float, ptr @illuminance_scale_ref, i64 %i
  %expected = load float, ptr %ref, align 4
  %match = fcmp oeq float %stored, %expected
  call void @p6_check(i1 %match)
  %next = add nuw nsw i64 %i, 1
  %more = icmp ult i64 %next, 5
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_portal_spectra = private unnamed_addr constant [22 x i8] c"phase6/portal_spectra\00"
@s_portal_file = private unnamed_addr constant [31 x i8] c"tests/data/portal-spectra.pbrt\00"
; CPU v4 SpectrumToXYZ and sRGB conversion before storing the image.
@portal_rgb_ref = private constant [24 x float] [
  float f0x3F6C9666, float f0x3F5F1132, float f0x3F6AC692,
  float f0x3F90016C, float f0x3F19BEF7, float f0x3EF12DDA,
  float f0x3F37784A, float f0x3ED4CFF1, float f0x3E09C89E,
  float f0x3F7FFFFF, float f0x3F800001, float f0x3F800000,
  float f0x3C365B87, float f0x3AC2087D, float f0xB9659B24,
  float f0x3C122EF0, float f0xBC72BD70, float f0x3E421A59,
  float f0x3F811BCD, float f0x3E47612C, float f0x3D977087,
  float f0x3F3327D4, float f0x3E7FACEB, float f0x3DCC9523
]

declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32)

; The spectrum stored on the light has full precision. The image always
; stores binary32 texels, so compare the two representations independently.
define internal void @check_default_portal(ptr %lights, i64 %index, i64 %named) nounwind {
entry:
  %a = getelementptr %struct.PbrtLight, ptr %lights, i64 %index
  %b = getelementptr %struct.PbrtLight, ptr %lights, i64 %named
  %sa = getelementptr %struct.PbrtLight, ptr %a, i32 0, i32 3
  %sb = getelementptr %struct.PbrtLight, ptr %b, i32 0, i32 3
  %wa = load float, ptr %sa, align 4
  %wb = load float, ptr %sb, align 4
  %same = fcmp oeq float %wa, %wb
  call void @p6_check(i1 %same)
  %pa = getelementptr %struct.PbrtLight, ptr %a, i32 0, i32 11
  %pb = getelementptr %struct.PbrtLight, ptr %b, i32 0, i32 11
  %ia = load ptr, ptr %pa, align 8
  %ib = load ptr, ptr %pb, align 8
  %av = icmp ne ptr %ia, null
  %bv = icmp ne ptr %ib, null
  %both = and i1 %av, %bv
  call void @p6_check(i1 %both)
  br i1 %both, label %channels, label %done
channels:
  %c = phi i32 [ 0, %entry ], [ %next, %channels ]
  %ra = getelementptr %struct.PbrtLight, ptr %a, i32 0, i32 2
  %rb = getelementptr %struct.PbrtLight, ptr %b, i32 0, i32 2
  %ca = getelementptr float, ptr %ra, i32 %c
  %cb = getelementptr float, ptr %rb, i32 %c
  %xa = load float, ptr %ca, align 4
  %xb = load float, ptr %cb, align 4
  %rgb = fcmp oeq float %xa, %xb
  call void @p6_check(i1 %rgb)
  %ta = call float @pbrt_image_get_channel(ptr %ia, i32 0, i32 0, i32 %c, i32 0)
  %tb = call float @pbrt_image_get_channel(ptr %ib, i32 0, i32 0, i32 %c, i32 0)
  %texel = fcmp oeq float %ta, %tb
  call void @p6_check(i1 %texel)
  %next = add nuw nsw i32 %c, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %channels, label %done
done:
  ret void
}

define internal void @t_p6_portal_spectra() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_portal_spectra)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_portal_file, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 19
  %n = load i32, ptr %np, align 4
  %count = icmp eq i32 %n, 11
  %parsed = and i1 %ok, %count
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 18
  %lights = load ptr, ptr %lp, align 8
  %first = getelementptr %struct.PbrtLight, ptr %lights, i32 0, i32 3
  %scale = load float, ptr %first, align 4
  ; The D60 white point appears warmer than sRGB D65.
  %d60r = getelementptr %struct.PbrtLight, ptr %lights, i64 8, i32 2, i32 0
  %d60b = getelementptr %struct.PbrtLight, ptr %lights, i64 8, i32 2, i32 2
  %red = load float, ptr %d60r, align 4
  %blue = load float, ptr %d60b, align 4
  %warm = fcmp ogt float %red, 1.03125
  %cool = fcmp olt float %blue, 0.9375
  call void @p6_check(i1 %warm)
  call void @p6_check(i1 %cool)
  call void @check_default_portal(ptr %lights, i64 9, i64 8)
  call void @check_default_portal(ptr %lights, i64 10, i64 3)
  br label %loop
loop:
  %i = phi i64 [ 0, %inspect ], [ %next, %advance ]
  %rgb = getelementptr %struct.PbrtLight, ptr %lights, i64 %i, i32 2
  %sp = getelementptr %struct.PbrtLight, ptr %lights, i64 %i, i32 3
  %stored = load float, ptr %sp, align 4
  %same_scale = fcmp oeq float %stored, %scale
  call void @p6_check(i1 %same_scale)
  %base = mul nuw nsw i64 %i, 3
  br label %channel
channel:
  %j = phi i64 [ 0, %loop ], [ %inc, %channel ]
  %index = add nuw nsw i64 %base, %j
  %a = getelementptr float, ptr %rgb, i64 %j
  %r = getelementptr float, ptr @portal_rgb_ref, i64 %index
  %actual = load float, ptr %a, align 4
  %reference = load float, ptr %r, align 4
  %same = fcmp oeq float %actual, %reference
  call void @p6_check(i1 %same)
  %inc = add nuw nsw i64 %j, 1
  %another = icmp ult i64 %inc, 3
  br i1 %another, label %channel, label %advance
advance:
  %next = add nuw nsw i64 %i, 1
  %more = icmp ult i64 %next, 8
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_light_scale = private unnamed_addr constant [31 x i8] c"phase6/photometric_light_scale\00"
@s_scale_file = private unnamed_addr constant [28 x i8] c"tests/data/light-scale.pbrt\00"
@scale_ref = private constant [6 x float] [
  float f0x3D86292B,
  float f0x3C19539F,
  float f0x3EF58D56,
  float f0x3DF58D56,
  float f0x3FC0DB2E,
  float f0x4006D1E1 ]

; Match v4's illuminant-specific photometric normalization before applying
; power or illuminance. Includes default white, explicit RGB and an area light.
define internal void @t_p6_light_scale() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_light_scale)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_scale_file, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n = load i32, ptr %np, align 4
  %count_ok = icmp eq i32 %n, 6
  %parsed = and i1 %ok, %count_ok
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lights = load ptr, ptr %lp, align 8
  br label %loop
loop:
  %i = phi i64 [ 0, %inspect ], [ %next, %loop ]
  %sp = getelementptr %struct.PbrtLight, ptr %lights, i64 %i, i32 3
  %rp = getelementptr float, ptr @scale_ref, i64 %i
  %scale = load float, ptr %sp, align 4
  %ref = load float, ptr %rp, align 4
  %same = fcmp oeq float %scale, %ref
  call void @p6_check(i1 %same)
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 6
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_bb_emission = private unnamed_addr constant [31 x i8] c"phase6/blackbody_light_spectra\00"
@s_bb_file = private unnamed_addr constant [33 x i8] c"tests/data/blackbody-lights.pbrt\00"

; Integer-nm BlackbodySpectrum and SpectrumToPhotometric from the reference.
define internal void @t_p6_blackbody_emission() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_bb_emission)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_bb_file, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n = load i32, ptr %np, align 4
  %count_ok = icmp eq i32 %n, 5
  %parsed = and i1 %ok, %count_ok
  call void @p6_check(i1 %parsed)
  br i1 %parsed, label %inspect, label %done
inspect:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lights = load ptr, ptr %lp, align 8
  %modep = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 17
  %mode = load i32, ptr %modep, align 4
  %is_rgb = icmp ne i32 %mode, 2
  call void @p6_check(i1 %is_rgb)
  %ap = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 18
  %bp = getelementptr %struct.PbrtLight, ptr %lights, i64 2, i32 18
  %pp = getelementptr %struct.PbrtLight, ptr %lights, i64 3, i32 18
  %a = load ptr, ptr %ap, align 8
  %b = load ptr, ptr %bp, align 8
  %p = load ptr, ptr %pp, align 8
  %shared = icmp eq ptr %a, %b
  %point_shared = icmp eq ptr %a, %p
  call void @p6_check(i1 %shared)
  call void @p6_check(i1 %point_shared)
  %sp = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 3
  %scale = load float, ptr %sp, align 4
  %ref = fdiv float 100.0, f0x41A4B0FB
  %scaled = fcmp oeq float %scale, %ref
  call void @p6_check(i1 %scaled)
  %point_sp = getelementptr %struct.PbrtLight, ptr %lights, i64 3, i32 3
  %point_s = load float, ptr %point_sp, align 4
  %half = fmul float %scale, 0.5
  %half_ok = fcmp oeq float %point_s, %half
  call void @p6_check(i1 %half_ok)
  %l2500 = getelementptr %struct.PbrtLight, ptr %lights, i64 1
  %v2500 = call <4 x float> @pbrt_light_eval_illum4(ptr %l2500, %struct.Vec3f zeroinitializer, <4 x float> <float 359.5, float 449.25, float 600.5, float 830.0>)
  %cmp2500 = fcmp oeq <4 x float> %v2500, <float f0x3BB816F7, float f0x3D354E72, float f0x3E86EB6D, float f0x3F3CBA47>
  %ok2500 = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp2500)
  call void @p6_check(i1 %ok2500)
  %l6500 = getelementptr %struct.PbrtLight, ptr %lights, i64 4
  %v6500 = call <4 x float> @pbrt_light_eval_illum4(ptr %l6500, %struct.Vec3f zeroinitializer, <4 x float> <float 359.5, float 449.25, float 600.5, float 830.0>)
  %cmp6500 = fcmp oeq <4 x float> %v6500, <float f0x3F632F64, float f0x3F7FF805, float f0x3F5313EB, float f0x3EF33516>
  %ok6500 = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp6500)
  call void @p6_check(i1 %ok6500)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_color_space_recovery = private unnamed_addr constant [27 x i8] c"phase6/unknown_color_space\00"
@s_color_space_recovery = private unnamed_addr constant [37 x i8] c"tests/data/color-space-recovery.pbrt\00"
@s_color_space_bad_path = private unnamed_addr constant [33 x i8] c"build/test_tmp/unterminated.pbrt\00"
@s_color_space_escape = private unnamed_addr constant [30 x i8] c"WorldBegin ColorSpace \22bad\5Cx\22\00"
@s_color_space_line = private unnamed_addr constant [33 x i8] c"WorldBegin ColorSpace \22bad\0Aname\22\00"
@s_color_space_bad = private unnamed_addr constant [34 x i8] c"WorldBegin ColorSpace \22unfinished\00"
@s_color_space_escaped = private unnamed_addr constant [36 x i8] c"WorldBegin ColorSpace \22unfinished\5C\22\00"

define internal void @t_p6_color_space_recovery() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_color_space_recovery)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_color_space_recovery, ptr %sc)
  %ok = icmp ne i32 %status, 0
  %countp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %countp, align 4
  %two = icmp eq i32 %count, 2
  %ready = and i1 %ok, %two
  call void @p6_check(i1 %ready)
  br i1 %ready, label %inspect, label %done
inspect:
  %srgb = call ptr @pbrt_colorspace_for_image(i32 1)
  %rec = call ptr @pbrt_colorspace_for_image(i32 3)
  %p3 = call ptr @pbrt_colorspace_for_image(i32 2)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 12, i32 1
  %film_cs = call ptr @pbrt_rgb_source_space(ptr %film)
  %default = icmp eq ptr %film_cs, %srgb
  call void @p6_check(i1 %default)
  %lights = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lt = load ptr, ptr %lights, align 8
  %first = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 18
  %first_cs = call ptr @pbrt_rgb_source_space(ptr %first)
  %kept = icmp eq ptr %first_cs, %rec
  call void @p6_check(i1 %kept)
  %second = getelementptr %struct.PbrtLight, ptr %lt, i64 1, i32 18
  %second_cs = call ptr @pbrt_rgb_source_space(ptr %second)
  %changed = icmp eq ptr %second_cs, %p3
  call void @p6_check(i1 %changed)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @check_malformed_space(ptr %sc, ptr @s_color_space_escape)
  call void @check_malformed_space(ptr %sc, ptr @s_color_space_line)
  call void @check_malformed_space(ptr %sc, ptr @s_color_space_bad)
  call void @check_malformed_space(ptr %sc, ptr @s_color_space_escaped)
  call void @p6_end()
  ret void
}

define internal void @check_malformed_space(ptr %sc, ptr %text) nounwind {
entry:
  %written = call i32 @test_write_scene(ptr @s_color_space_bad_path, ptr %text)
  %ok = icmp ne i32 %written, 0
  call void @p6_check(i1 %ok)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_color_space_bad_path, ptr %sc)
  %rejected = icmp eq i32 %status, 0
  call void @p6_check(i1 %rejected)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

@t_rgb_spaces = private unnamed_addr constant [25 x i8] c"phase6/rgb_source_spaces\00"
@s_rgb_path = private unnamed_addr constant [27 x i8] c"tests/data/rgb-spaces.pbrt\00"

define internal void @t_p6_rgb_spaces() nounwind {
entry:
  %maj_iter = alloca %struct.MajorantIter, align 16
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_rgb_spaces)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_rgb_path, ptr %sc)
  %ok = icmp ne i32 %status, 0
  br i1 %ok, label %counts, label %fail
counts:
  %texnp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %texn = load i32, ptr %texnp, align 4
  %texcount = icmp eq i32 %texn, 1
  %texok = and i1 %ok, %texcount
  %matnp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %matn = load i32, ptr %matnp, align 4
  %matcount = icmp eq i32 %matn, 5
  %matok = and i1 %texok, %matcount
  %ltnp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %ltn = load i32, ptr %ltnp, align 4
  %ltcount = icmp eq i32 %ltn, 3
  %ltok = and i1 %matok, %ltcount
  %mednp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %medn = load i32, ptr %mednp, align 4
  %medcount = icmp eq i32 %medn, 1
  %medok = and i1 %ltok, %medcount
  br i1 %medok, label %inspect, label %fail
inspect:
  %srgb = call ptr @pbrt_colorspace_for_image(i32 1)
  %rec = call ptr @pbrt_colorspace_for_image(i32 3)
  %texp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %tex = load ptr, ptr %texp, align 8
  %matp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mat = load ptr, ptr %matp, align 8
  %ltp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lt = load ptr, ptr %ltp, align 8
  %medp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %med = load ptr, ptr %medp, align 8
  %film_slot = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 12, i32 1
  %film_cs = call ptr @pbrt_rgb_source_space(ptr %film_slot)
  %film_ok = icmp eq ptr %film_cs, %rec
  call void @p6_check(i1 %film_ok)
  %constant_slot = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 9
  %constant_cs = call ptr @pbrt_rgb_source_space(ptr %constant_slot)
  %constant_ok = icmp eq ptr %constant_cs, %rec
  call void @p6_check(i1 %constant_ok)
  %area_slot = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 18
  %area_cs = call ptr @pbrt_rgb_source_space(ptr %area_slot)
  %area_ok = icmp eq ptr %area_cs, %rec
  call void @p6_check(i1 %area_ok)
  %point_slot = getelementptr %struct.PbrtLight, ptr %lt, i64 1, i32 18
  %point_cs = call ptr @pbrt_rgb_source_space(ptr %point_slot)
  %point_ok = icmp eq ptr %point_cs, %srgb
  call void @p6_check(i1 %point_ok)
  ; A fixed red point source is a dense spectrum, not a continuously
  ; reconstructed RGB texel. Half-nanometre ties round up, not to even.
  %point = getelementptr %struct.PbrtLight, ptr %lt, i64 1
  %red = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %fractional = call <4 x float> @pbrt_light_eval_illum4(ptr %point, %struct.Vec3f %red, <4 x float> <float 449.25, float 600.5, float 359.5, float 830.5>)
  %knots = call <4 x float> @pbrt_light_eval_illum4(ptr %point, %struct.Vec3f %red, <4 x float> <float 449.0, float 601.0, float 360.0, float 831.0>)
  %same = fcmp oeq <4 x float> %fractional, %knots
  %same_all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @p6_check(i1 %same_all)
  %oob = extractelement <4 x float> %fractional, i32 3
  %black = fcmp oeq float %oob, 0.0
  call void @p6_check(i1 %black)
  %texel = call <4 x float> @pbrt_illuminant_in_space(ptr %point_cs, %struct.Vec3f %red, <4 x float> <float 449.25, float 600.5, float 359.5, float 830.5>)
  %tex_green = extractelement <4 x float> %texel, i32 1
  %fixed_green = extractelement <4 x float> %fractional, i32 1
  %differs = fcmp one float %tex_green, %fixed_green
  call void @p6_check(i1 %differs)
  %sky_slot = getelementptr %struct.PbrtLight, ptr %lt, i64 2, i32 18
  %sky_cs = call ptr @pbrt_rgb_source_space(ptr %sky_slot)
  %sky_ok = icmp eq ptr %sky_cs, %rec
  call void @p6_check(i1 %sky_ok)
  call void @p6_check_conductor(ptr %mat, i32 1, ptr null, float 1.0)
  call void @p6_check_conductor(ptr %mat, i32 3, ptr @p6_cu_eta, float 1.0)
  call void @p6_check_conductor(ptr %mat, i32 4, ptr @p6_ag_eta, float 2.0)
  %eta_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 1, i32 18, i32 0
  %eta_cs = call ptr @pbrt_rgb_source_space(ptr %eta_slot)
  %eta_ok = icmp eq ptr %eta_cs, %rec
  call void @p6_check(i1 %eta_ok)
  %copper_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 1, i32 18, i32 1
  %copper_cs = call ptr @pbrt_rgb_source_space(ptr %copper_slot)
  %copper_ok = icmp eq ptr %copper_cs, %srgb
  call void @p6_check(i1 %copper_ok)
  %absorption_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %absorption_cs = call ptr @pbrt_rgb_source_space(ptr %absorption_slot)
  %absorption_ok = icmp eq ptr %absorption_cs, %rec
  call void @p6_check(i1 %absorption_ok)
  %scatter_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %scatter_cs = call ptr @pbrt_rgb_source_space(ptr %scatter_slot)
  %scatter_ok = icmp eq ptr %scatter_cs, %srgb
  call void @p6_check(i1 %scatter_ok)
  %emission_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %emission_cs = call ptr @pbrt_rgb_source_space(ptr %emission_slot)
  %emission_ok = icmp eq ptr %emission_cs, %rec
  call void @p6_check(i1 %emission_ok)
  ; Non-grey medium: a half-nm tie must choose 601 in the point sampler
  ; and in the extinction majorant. The neighbouring lane stays in bin 600.
  %wl = fadd <4 x float> zeroinitializer, <float 600.25, float 600.5, float 600.0, float 601.0>
  %props = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f zeroinitializer, <4 x float> %wl)
  %a = extractvalue %struct.MediumProps %props, 0
  %scat = extractvalue %struct.MediumProps %props, 1
  %refpair = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 2, i32 3>
  %pairs = fcmp oeq <4 x float> %a, %refpair
  %bins_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %pairs)
  call void @p6_check(i1 %bins_ok)
  %a0 = extractelement <4 x float> %a, i32 0
  %a1 = extractelement <4 x float> %a, i32 1
  %colored = fcmp one float %a0, %a1
  call void @p6_check(i1 %colored)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f zeroinitializer, %struct.Vec3f {float 1.0, float 0.0, float 0.0}, float 1.0, <4 x float> %wl, ptr %maj_iter)
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %maj_iter)
  %maj = extractvalue %struct.MajorantSeg %seg, 2
  %st = fadd <4 x float> %a, %scat
  %consistent = fcmp oeq <4 x float> %maj, %st
  %maj_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %consistent)
  call void @p6_check(i1 %maj_ok)
  br label %done
fail:
  call void @p6_check(i1 false)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 10: End-to-end Phase 6 scene parse + KdTree/HLBVH finalize + 8x8 render
; ============================================================================

define internal void @t_p6_e2e() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @p6_begin(ptr @t_e2e)
  call void @pbrt_colorspace_init_builtins()

  %wok = call i32 @test_write_scene(ptr @s_e2e_path, ptr @s_e2e_src)
  %kw = icmp ne i32 %wok, 0
  call void @p6_check(i1 %kw)

  call void @pbrt_scene_init(ptr %sc)
  %pok = call i32 @pbrt_parse_scene_file(ptr @s_e2e_path, ptr %sc)
  %kp = icmp ne i32 %pok, 0
  call void @p6_check(i1 %kp)

  ; LookAt has world origin (0, 0, 5); the ray must start at (0, 0, 0)
  ; in CameraWorld coordinates, not at the world-space camera location.
  %renderCam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0, i32 1
  %rayBase = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %renderCam, %struct.Vec3f zeroinitializer)
  %rz = extractvalue %struct.Vec3f %rayBase, 2
  %zeroBase = fcmp oeq float %rz, 0.0
  call void @p6_check(i1 %zeroBase)
  %originZ = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0, i32 15, i32 2
  %worldZ = load float, ptr %originZ, align 4
  %stored = fcmp oeq float %worldZ, 5.0
  call void @p6_check(i1 %stored)

  ; Verify parsed Phase 6 structures:
  ; film_kind == 1 (gbuffer), accel_kind == 1 (kdtree), n_meshes >= 1 (loopsubdiv),
  ; n_shapes >= 1 (bilinearmesh), n_textures >= 11, n_materials >= 5, n_media >= 1, n_lights >= 2
  %fk_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 8
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %nt_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nmt_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nmd_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %nsh_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %ak_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 41
  %fk = load i32, ptr %fk_p, align 4
  %nm = load i32, ptr %nm_p, align 4
  %nt = load i32, ptr %nt_p, align 4
  %nmt = load i32, ptr %nmt_p, align 4
  %nl = load i32, ptr %nl_p, align 4
  %nmd = load i32, ptr %nmd_p, align 4
  %nsh = load i32, ptr %nsh_p, align 4
  %ak = load i32, ptr %ak_p, align 4
  %c0 = icmp eq i32 %fk, 1
  %c1 = icmp eq i32 %ak, 1
  %c2 = icmp sge i32 %nm, 1
  %c3 = icmp sge i32 %nsh, 1
  %c4 = icmp sge i32 %nt, 11
  %c5 = icmp sge i32 %nmt, 5
  %c6 = icmp sge i32 %nmd, 1
  %c7 = icmp sge i32 %nl, 2
  call void @p6_check(i1 %c0)
  call void @p6_check(i1 %c1)
  call void @p6_check(i1 %c2)
  call void @p6_check(i1 %c3)
  call void @p6_check(i1 %c4)
  call void @p6_check(i1 %c5)
  call void @p6_check(i1 %c6)
  call void @p6_check(i1 %c7)

  %fok = call i32 @pbrt_scene_finalize(ptr %sc)
  %kf = icmp ne i32 %fok, 0
  call void @p6_check(i1 %kf)

  %rt = call float @pbrt_render_path_film(ptr %sc)
  ; Check film has positive finite center pixel luminance
  %pix_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 9
  %pix = load ptr, ptr %pix_p, align 8
  ; Pixel (4, 4) in 8x8 film: index = 4*8 + 4 = 36, offset = 36*4 = 144
  %cell = getelementptr <4 x double>, ptr %pix, i64 36
  %rgbw = load <4 x double>, ptr %cell, align 8
  %values = fptrunc <4 x double> %rgbw to <4 x float>
  %pr = extractelement <4 x float> %values, i32 0
  %pg = extractelement <4 x float> %values, i32 1
  %pb = extractelement <4 x float> %values, i32 2
  %pw = extractelement <4 x float> %values, i32 3
  %s0 = fadd float %pr, %pg
  %sum = fadd float %s0, %pb
  %kr0 = fcmp ogt float %pw, 0.0
  %kr1 = fcmp ogt float %sum, 0.0
  %kr2 = call i1 @p6_is_finite(float %sum)
  call void @p6_check(i1 %kr0)
  call void @p6_check(i1 %kr1)
  call void @p6_check(i1 %kr2)

  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

; ============================================================================
; Test 11: 64B HotBLP CWBVH8 Leaf Path (Opaque, Alpha-Masked, Multi-Root Saddle, Mixed Generic Fallback)
; ============================================================================

; Use the warped patch and saddle from the hot-leaf fixture below.
define internal void @check_blp_error_bounds(ptr %bvh, ptr %warped, ptr %saddle) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  ; The center is at z=1/8. The distance bound gamma(30) * (z + 4)
  ; lies between 6/2^20 and 10/2^20, regardless of the direction length.
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -2.0)
  %near = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float f0x3E000180)
  %far = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float f0x3E000280)
  %self = call i32 @pbrt_shape_intersect_p(ptr %warped, %struct.Vec3f %near, %struct.Vec3f %rd, float 1.0)
  %shadow = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %near, %struct.Vec3f %rd, float 1.0)
  %closest = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %near, %struct.Vec3f %rd, float 1.0, ptr %si)
  %any = or i32 %shadow, %closest
  %all = or i32 %any, %self
  %miss = icmp eq i32 %all, 0
  %blocker = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %far, %struct.Vec3f %rd, float 1.0)
  %visible = icmp eq i32 %blocker, 1
  %bounds = and i1 %miss, %visible

  ; The position error is independent of the interpolation weights, even
  ; where the positive and negative corner coordinates cancel at the center.
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 16
  %hit = call i32 @pbrt_shape_intersect(ptr %warped, i32 0, %struct.Vec3f %far, %struct.Vec3f %rd, float 1.0, ptr %si)
  %found = icmp eq i32 %hit, 1
  %pep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %pe = load %struct.Vec3f, ptr %pep, align 4
  %x = extractvalue %struct.Vec3f %pe, 0
  %z = extractvalue %struct.Vec3f %pe, 2
  %g6 = call float @pbrt_gamma(i32 6)
  ; The center is (0, 0, 1/8). Point3fi::Error returns half the width
  ; after rounding both endpoints outwards, including the zero coordinate.
  %rx = fmul float %g6, 4.0
  %rz = fmul float %g6, 0.5
  %ex = call float @lml_next_float_up(float %rx)
  %zlo = fsub float 0.125, %rz
  %zhi = fadd float 0.125, %rz
  %lo = call float @lml_next_float_down(float %zlo)
  %hi = call float @lml_next_float_up(float %zhi)
  %span = fsub float %hi, %lo
  %ez = fmul float %span, 0.5
  %xok = fcmp oeq float %x, %ex
  %zok = fcmp oeq float %z, %ez
  %xyz = and i1 %xok, %zok
  %offset = and i1 %found, %xyz

  ; At x=10+u, y=v the saddle z=u+v-2uv has roots at t=2^-14 and
  ; 0.5+2^-14. Only the second clears the translated patch's error bound.
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 10.24993896484375, float 0.24993896484375, float 0.375)
  %diag = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.0)
  %root = call i32 @pbrt_shape_intersect(ptr %saddle, i32 4, %struct.Vec3f %ro, %struct.Vec3f %diag, float 1.0, ptr %si)
  %kept = icmp eq i32 %root, 1
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp, align 4
  %second = call i1 @p6_near(float %t, float 0.50006103515625, float 0.0000019073486328125)
  %roots = and i1 %kept, %second
  %warped_ok = and i1 %bounds, %offset
  %ok = and i1 %warped_ok, %roots
  %result = zext i1 %ok to i32
  call void @lml_test_record(ptr @t_blp_error, i32 %result)
  ret void
}

define internal void @t_p6_hot_blp() nounwind {
entry:
  %bvh1 = alloca %struct.PbrtBVH, align 8
  %bvh2 = alloca %struct.PbrtBVH, align 8
  %sh1 = alloca [5 x %struct.PbrtShape], align 16
  %bp1 = alloca [5 x %struct.BilinearPatchData], align 8
  %sh2 = alloca [3 x %struct.PbrtShape], align 16
  %bp2 = alloca [2 x %struct.BilinearPatchData], align 8
  %texs = alloca [3 x %struct.PbrtTexture], align 8
  %pd1 = alloca %struct.PbrtProcTexData, align 16
  %pd2 = alloca %struct.PbrtProcTexData, align 16
  %si = alloca %struct.SurfaceInteraction, align 4
  call void @p6_begin(ptr @t_hot_blp)

  ; 1. Assert exact 64-byte %struct.HotBLP layout
  %hszp = getelementptr %struct.HotBLP, ptr null, i64 1
  %hsz = ptrtoint ptr %hszp to i64
  %k_sz64 = icmp eq i64 %hsz, 64
  call void @p6_check(i1 %k_sz64)

  ; Zero-init arrays
  %sh1_szp = getelementptr [5 x %struct.PbrtShape], ptr null, i64 1
  %sh1_sz = ptrtoint ptr %sh1_szp to i64
  call void @llvm.memset.p0.i64(ptr %sh1, i8 0, i64 %sh1_sz, i1 false)
  %bp1_szp = getelementptr [5 x %struct.BilinearPatchData], ptr null, i64 1
  %bp1_sz = ptrtoint ptr %bp1_szp to i64
  call void @llvm.memset.p0.i64(ptr %bp1, i8 0, i64 %bp1_sz, i1 false)
  %sh2_szp = getelementptr [3 x %struct.PbrtShape], ptr null, i64 1
  %sh2_sz = ptrtoint ptr %sh2_szp to i64
  call void @llvm.memset.p0.i64(ptr %sh2, i8 0, i64 %sh2_sz, i1 false)
  %bp2_szp = getelementptr [2 x %struct.BilinearPatchData], ptr null, i64 1
  %bp2_sz = ptrtoint ptr %bp2_szp to i64
  call void @llvm.memset.p0.i64(ptr %bp2, i8 0, i64 %bp2_sz, i1 false)
  %tx_szp = getelementptr [3 x %struct.PbrtTexture], ptr null, i64 1
  %tx_sz = ptrtoint ptr %tx_szp to i64
  call void @llvm.memset.p0.i64(ptr %texs, i8 0, i64 %tx_sz, i1 false)
  %pd_szp = getelementptr %struct.PbrtProcTexData, ptr null, i64 1
  %pd_sz = ptrtoint ptr %pd_szp to i64
  call void @llvm.memset.p0.i64(ptr %pd1, i8 0, i64 %pd_sz, i1 false)
  call void @llvm.memset.p0.i64(ptr %pd2, i8 0, i64 %pd_sz, i1 false)

  ; Setup textures:
  ;   tex 0: Constant 0.0 (fully transparent)
  ;   tex 1: 2D Checkerboard (uscale=2, vscale=2): even=(0,0,0), odd=(1,1,1)
  ;   tex 2: 2D Checkerboard (uscale=2, vscale=1): u<0.5 => 0.0, u>=0.5 => 1.0 (for saddle double-root test!)
  %v000 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %v111 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %t0_us = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 0, i32 3
  %t0_vs = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 0, i32 4
  store float 1.0, ptr %t0_us, align 4
  store float 1.0, ptr %t0_vs, align 4

  %t1_k = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 1, i32 0
  %t1_us = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 1, i32 3
  %t1_vs = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 1, i32 4
  %t1_ex = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 1, i32 8
  store i32 3, ptr %t1_k, align 4
  store float 2.0, ptr %t1_us, align 4
  store float 2.0, ptr %t1_vs, align 4
  store ptr %pd1, ptr %t1_ex, align 8
  %p1_0 = getelementptr %struct.PbrtProcTexData, ptr %pd1, i64 0, i32 0
  %p1_1 = getelementptr %struct.PbrtProcTexData, ptr %pd1, i64 0, i32 1
  %p1_3 = getelementptr %struct.PbrtProcTexData, ptr %pd1, i64 0, i32 3
  %p1_4 = getelementptr %struct.PbrtProcTexData, ptr %pd1, i64 0, i32 4
  %p1_5 = getelementptr %struct.PbrtProcTexData, ptr %pd1, i64 0, i32 5
  store i32 -1, ptr %p1_0, align 4
  store i32 -1, ptr %p1_1, align 4
  store i32 2, ptr %p1_3, align 4
  store %struct.Vec3f %v000, ptr %p1_4, align 4
  store %struct.Vec3f %v111, ptr %p1_5, align 4

  %t2_k = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 2, i32 0
  %t2_us = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 2, i32 3
  %t2_vs = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 2, i32 4
  %t2_ex = getelementptr [3 x %struct.PbrtTexture], ptr %texs, i64 0, i64 2, i32 8
  store i32 3, ptr %t2_k, align 4
  store float 2.0, ptr %t2_us, align 4
  store float 1.0, ptr %t2_vs, align 4
  store ptr %pd2, ptr %t2_ex, align 8
  %p2_0 = getelementptr %struct.PbrtProcTexData, ptr %pd2, i64 0, i32 0
  %p2_1 = getelementptr %struct.PbrtProcTexData, ptr %pd2, i64 0, i32 1
  %p2_3 = getelementptr %struct.PbrtProcTexData, ptr %pd2, i64 0, i32 3
  %p2_4 = getelementptr %struct.PbrtProcTexData, ptr %pd2, i64 0, i32 4
  %p2_5 = getelementptr %struct.PbrtProcTexData, ptr %pd2, i64 0, i32 5
  store i32 -1, ptr %p2_0, align 4
  store i32 -1, ptr %p2_1, align 4
  store i32 2, ptr %p2_3, align 4
  store %struct.Vec3f %v000, ptr %p2_4, align 4
  store %struct.Vec3f %v111, ptr %p2_5, align 4

  ; --- Pure-BLP BVH (5 patches: exercises HotBLP leaf emission, subtree collapse, alpha mask & double-root saddle) ---
  ; Patch 0: opaque warped (-1,-1,0), (1,-1,0), (-1,1,0), (1,1,0.5), mat=11, custom UV [0..2]^2
  %b0 = getelementptr [5 x %struct.BilinearPatchData], ptr %bp1, i64 0, i64 0
  %q0_00 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 0.0)
  %q0_01 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float 0.0)
  %q0_10 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 0.0)
  %q0_11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.5)
  store %struct.Vec3f %q0_00, ptr %b0, align 4
  %b0_1 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 1
  %b0_2 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 2
  %b0_3 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 3
  %b0_8 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 8
  %b0_9 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 9
  %b0_10 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 10
  %b0_11 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 11
  %b0_13 = getelementptr %struct.BilinearPatchData, ptr %b0, i64 0, i32 13
  store %struct.Vec3f %q0_01, ptr %b0_1, align 4
  store %struct.Vec3f %q0_10, ptr %b0_2, align 4
  store %struct.Vec3f %q0_11, ptr %b0_3, align 4
  store %struct.Vec2f { float 0.0, float 0.0 }, ptr %b0_8, align 4
  store %struct.Vec2f { float 0.0, float 2.0 }, ptr %b0_9, align 4
  store %struct.Vec2f { float 2.0, float 0.0 }, ptr %b0_10, align 4
  store %struct.Vec2f { float 2.0, float 2.0 }, ptr %b0_11, align 4
  store i32 1, ptr %b0_13, align 4
  %s0_k = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 0, i32 0
  %s0_e = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 0, i32 8
  %s0_m = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 0, i32 9
  %s0_al = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 0, i32 10
  store i32 3, ptr %s0_k, align 4
  store ptr %b0, ptr %s0_e, align 8
  store i32 11, ptr %s0_m, align 4
  store i32 -1, ptr %s0_al, align 4

  ; Patch 1: alpha=0 transparent planar patch IN FRONT of Patch 0 at z=2, mat=22, alpha_tex=0 -> f11=((0+1)<<1)=2
  %b1 = getelementptr [5 x %struct.BilinearPatchData], ptr %bp1, i64 0, i64 1
  %q1_00 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 2.0)
  %q1_01 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float 2.0)
  %q1_10 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 2.0)
  %q1_11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 2.0)
  store %struct.Vec3f %q1_00, ptr %b1, align 4
  %b1_1 = getelementptr %struct.BilinearPatchData, ptr %b1, i64 0, i32 1
  %b1_2 = getelementptr %struct.BilinearPatchData, ptr %b1, i64 0, i32 2
  %b1_3 = getelementptr %struct.BilinearPatchData, ptr %b1, i64 0, i32 3
  store %struct.Vec3f %q1_01, ptr %b1_1, align 4
  store %struct.Vec3f %q1_10, ptr %b1_2, align 4
  store %struct.Vec3f %q1_11, ptr %b1_3, align 4
  %s1_k = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 1, i32 0
  %s1_e = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 1, i32 8
  %s1_m = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 1, i32 9
  %s1_al = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 1, i32 10
  %s1_rv = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 1, i32 11
  store i32 3, ptr %s1_k, align 4
  store ptr %b1, ptr %s1_e, align 8
  store i32 22, ptr %s1_m, align 4
  store i32 -1, ptr %s1_al, align 4
  store i32 2, ptr %s1_rv, align 4

  ; Patch 2: checkerboard alpha patch at x in [3,5], y in [-1,1], z=1, mat=33, alpha_tex=1 -> f11=((1+1)<<1)=4
  %b2 = getelementptr [5 x %struct.BilinearPatchData], ptr %bp1, i64 0, i64 2
  %q2_00 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float -1.0, float 1.0)
  %q2_01 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 1.0, float 1.0)
  %q2_10 = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float -1.0, float 1.0)
  %q2_11 = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 1.0, float 1.0)
  store %struct.Vec3f %q2_00, ptr %b2, align 4
  %b2_1 = getelementptr %struct.BilinearPatchData, ptr %b2, i64 0, i32 1
  %b2_2 = getelementptr %struct.BilinearPatchData, ptr %b2, i64 0, i32 2
  %b2_3 = getelementptr %struct.BilinearPatchData, ptr %b2, i64 0, i32 3
  store %struct.Vec3f %q2_01, ptr %b2_1, align 4
  store %struct.Vec3f %q2_10, ptr %b2_2, align 4
  store %struct.Vec3f %q2_11, ptr %b2_3, align 4
  %s2_k = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 2, i32 0
  %s2_e = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 2, i32 8
  %s2_m = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 2, i32 9
  %s2_al = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 2, i32 10
  %s2_rv = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 2, i32 11
  store i32 3, ptr %s2_k, align 4
  store ptr %b2, ptr %s2_e, align 8
  store i32 33, ptr %s2_m, align 4
  store i32 -1, ptr %s2_al, align 4
  store i32 4, ptr %s2_rv, align 4

  ; Patch 3: opaque backing patch behind Patch 2 at x in [3,5], y in [-1,1], z=-1, mat=44
  %b3 = getelementptr [5 x %struct.BilinearPatchData], ptr %bp1, i64 0, i64 3
  %q3_00 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float -1.0, float -1.0)
  %q3_01 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 1.0, float -1.0)
  %q3_10 = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float -1.0, float -1.0)
  %q3_11 = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 1.0, float -1.0)
  store %struct.Vec3f %q3_00, ptr %b3, align 4
  %b3_1 = getelementptr %struct.BilinearPatchData, ptr %b3, i64 0, i32 1
  %b3_2 = getelementptr %struct.BilinearPatchData, ptr %b3, i64 0, i32 2
  %b3_3 = getelementptr %struct.BilinearPatchData, ptr %b3, i64 0, i32 3
  store %struct.Vec3f %q3_01, ptr %b3_1, align 4
  store %struct.Vec3f %q3_10, ptr %b3_2, align 4
  store %struct.Vec3f %q3_11, ptr %b3_3, align 4
  %s3_k = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 3, i32 0
  %s3_e = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 3, i32 8
  %s3_m = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 3, i32 9
  %s3_al = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 3, i32 10
  store i32 3, ptr %s3_k, align 4
  store ptr %b3, ptr %s3_e, align 8
  store i32 44, ptr %s3_m, align 4
  store i32 -1, ptr %s3_al, align 4

  ; Patch 4: alpha-masked saddle patch at x in [10,11], y in [0,1], z = u+v-2uv, alpha_tex=2 -> f11=((2+1)<<1)=6
  ; Ray o=(10, 0, 0.375), d=(1, 1, 0) hits at u=v=0.25 (t=0.25, alpha=0 REJECTED) & u=v=0.75 (t=0.75, alpha=1 ACCEPTED)!
  %b4 = getelementptr [5 x %struct.BilinearPatchData], ptr %bp1, i64 0, i64 4
  %q4_00 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 0.0, float 0.0)
  %q4_01 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 1.0, float 1.0)
  %q4_10 = call %struct.Vec3f @pbrt_vec3_make(float 11.0, float 0.0, float 1.0)
  %q4_11 = call %struct.Vec3f @pbrt_vec3_make(float 11.0, float 1.0, float 0.0)
  store %struct.Vec3f %q4_00, ptr %b4, align 4
  %b4_1 = getelementptr %struct.BilinearPatchData, ptr %b4, i64 0, i32 1
  %b4_2 = getelementptr %struct.BilinearPatchData, ptr %b4, i64 0, i32 2
  %b4_3 = getelementptr %struct.BilinearPatchData, ptr %b4, i64 0, i32 3
  store %struct.Vec3f %q4_01, ptr %b4_1, align 4
  store %struct.Vec3f %q4_10, ptr %b4_2, align 4
  store %struct.Vec3f %q4_11, ptr %b4_3, align 4
  %s4_k = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 4, i32 0
  %s4_e = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 4, i32 8
  %s4_m = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 4, i32 9
  %s4_al = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 4, i32 10
  %s4_rv = getelementptr [5 x %struct.PbrtShape], ptr %sh1, i64 0, i64 4, i32 11
  store i32 3, ptr %s4_k, align 4
  store ptr %b4, ptr %s4_e, align 8
  store i32 55, ptr %s4_m, align 4
  store i32 -1, ptr %s4_al, align 4
  store i32 6, ptr %s4_rv, align 4

  %ok1 = call i32 @pbrt_bvh_build_ex(ptr %bvh1, ptr null, i32 0, ptr %sh1, i32 5, ptr null, i32 0, ptr null, i32 0, ptr %texs)
  %kb1_ok = icmp eq i32 %ok1, 1
  call void @p6_check(i1 %kb1_ok)

  ; Verify CWBVH8 pack has 64B-aligned hot_blps[5], n_nodes < 0, and prims == null (zero generic leaves!)
  %b1_ndp = getelementptr %struct.PbrtBVH, ptr %bvh1, i64 0, i32 0
  %b1_nnp = getelementptr %struct.PbrtBVH, ptr %bvh1, i64 0, i32 1
  %b1_prp = getelementptr %struct.PbrtBVH, ptr %bvh1, i64 0, i32 2
  %pack1 = load ptr, ptr %b1_ndp, align 8
  %nn1 = load i32, ptr %b1_nnp, align 4
  %pr1 = load ptr, ptr %b1_prp, align 8
  %k_m8 = icmp slt i32 %nn1, 0
  %k_pr0 = icmp eq ptr %pr1, null
  call void @p6_check(i1 %k_m8)
  call void @p6_check(i1 %k_pr0)
  %pk_hbp = getelementptr %struct.MBVH8Pack, ptr %pack1, i64 0, i32 20
  %pk_nbp = getelementptr %struct.MBVH8Pack, ptr %pack1, i64 0, i32 21
  %hblp_ptr = load ptr, ptr %pk_hbp, align 8
  %n_hblp = load i32, ptr %pk_nbp, align 4
  %hblp_i = ptrtoint ptr %hblp_ptr to i64
  %hblp_a64 = and i64 %hblp_i, 63
  %k_hb0 = icmp ne ptr %hblp_ptr, null
  %k_hb1 = icmp eq i32 %n_hblp, 5
  %k_hb2 = icmp eq i64 %hblp_a64, 0
  call void @p6_check(i1 %k_hb0)
  call void @p6_check(i1 %k_hb1)
  call void @p6_check(i1 %k_hb2)

  ; Ray 1: (0,0,5)->(0,0,-1): passes through alpha=0 Patch 1 (z=2), hits warped Patch 0 at t=4.875, mat=11, uv=(1,1)
  %rd_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %ro1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %h1 = call i32 @pbrt_bvh_intersect(ptr %bvh1, %struct.Vec3f %ro1, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %k_r1_h = icmp eq i32 %h1, 1
  %si_tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %si_mp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_uvp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %r1_t = load float, ptr %si_tp, align 4
  %r1_m = load i32, ptr %si_mp, align 4
  %r1_uv = load %struct.Vec2f, ptr %si_uvp, align 4
  %r1_u = extractvalue %struct.Vec2f %r1_uv, 0
  %r1_v = extractvalue %struct.Vec2f %r1_uv, 1
  %k_r1_t = call i1 @p6_near(float %r1_t, float 4.875, float f0x3A83126F)
  %k_r1_m = icmp eq i32 %r1_m, 11
  %k_r1_u = call i1 @p6_near(float %r1_u, float 1.0, float f0x3A83126F)
  %k_r1_v = call i1 @p6_near(float %r1_v, float 1.0, float f0x3A83126F)
  call void @p6_check(i1 %k_r1_h)
  call void @p6_check(i1 %k_r1_t)
  call void @p6_check(i1 %k_r1_m)
  call void @p6_check(i1 %k_r1_u)
  call void @p6_check(i1 %k_r1_v)

  ; Shadow rays on Ray 1: tmax=4.0 must MISS (Patch 1 is transparent!), tmax=10.0 must HIT Patch 0!
  %sp1a = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro1, %struct.Vec3f %rd_z, float 4.0)
  %sp1b = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro1, %struct.Vec3f %rd_z, float 10.0)
  %k_sp1a = icmp eq i32 %sp1a, 0
  %k_sp1b = icmp eq i32 %sp1b, 1
  call void @p6_check(i1 %k_sp1a)
  call void @p6_check(i1 %k_sp1b)

  ; Ray 2a: opaque checkerboard cell on Patch 2 (x=4.5, y=-0.5, z=5) -> u=0.75, v=0.25 -> hits Patch 2 at t=4.0, mat=33
  %ro2a = call %struct.Vec3f @pbrt_vec3_make(float 4.5, float -0.5, float 5.0)
  %h2a = call i32 @pbrt_bvh_intersect(ptr %bvh1, %struct.Vec3f %ro2a, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %r2a_t = load float, ptr %si_tp, align 4
  %r2a_m = load i32, ptr %si_mp, align 4
  %k_2ah = icmp eq i32 %h2a, 1
  %k_2at = call i1 @p6_near(float %r2a_t, float 4.0, float f0x3A83126F)
  %k_2am = icmp eq i32 %r2a_m, 33
  %sp2a = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro2a, %struct.Vec3f %rd_z, float 5.0)
  %k_sp2a = icmp eq i32 %sp2a, 1
  call void @p6_check(i1 %k_2ah)
  call void @p6_check(i1 %k_2at)
  call void @p6_check(i1 %k_2am)
  call void @p6_check(i1 %k_sp2a)

  ; Ray 2b: transparent checkerboard cell on Patch 2 (x=3.5, y=-0.5, z=5) -> u=0.25, v=0.25 -> hits Patch 3 behind at t=6.0, mat=44
  %ro2b = call %struct.Vec3f @pbrt_vec3_make(float 3.5, float -0.5, float 5.0)
  %h2b = call i32 @pbrt_bvh_intersect(ptr %bvh1, %struct.Vec3f %ro2b, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %r2b_t = load float, ptr %si_tp, align 4
  %r2b_m = load i32, ptr %si_mp, align 4
  %k_2bh = icmp eq i32 %h2b, 1
  %k_2bt = call i1 @p6_near(float %r2b_t, float 6.0, float f0x3A83126F)
  %k_2bm = icmp eq i32 %r2b_m, 44
  %sp2b = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro2b, %struct.Vec3f %rd_z, float 5.0)
  %k_sp2b = icmp eq i32 %sp2b, 0
  call void @p6_check(i1 %k_2bh)
  call void @p6_check(i1 %k_2bt)
  call void @p6_check(i1 %k_2bm)
  call void @p6_check(i1 %k_sp2b)

  ; Ray 3: Multi-root saddle Patch 4: o=(10,0,0.375), d=(1,1,0) -> Root 0 (t=0.25) alpha=0 REJECTED, Root 1 (t=0.75) alpha=1 ACCEPTED!
  %ro3 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 0.0, float 0.375)
  %rd3 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.0)
  %h3 = call i32 @pbrt_bvh_intersect(ptr %bvh1, %struct.Vec3f %ro3, %struct.Vec3f %rd3, float 10.0, ptr %si)
  %r3_t = load float, ptr %si_tp, align 4
  %r3_m = load i32, ptr %si_mp, align 4
  %r3_uv = load %struct.Vec2f, ptr %si_uvp, align 4
  %r3_u = extractvalue %struct.Vec2f %r3_uv, 0
  %k_3h = icmp eq i32 %h3, 1
  %k_3t = call i1 @p6_near(float %r3_t, float 0.75, float f0x3A83126F)
  %k_3m = icmp eq i32 %r3_m, 55
  %k_3u = call i1 @p6_near(float %r3_u, float 0.75, float f0x3A83126F)
  %sp3a = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro3, %struct.Vec3f %rd3, float 0.5)
  %sp3b = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro3, %struct.Vec3f %rd3, float 1.0)
  %k_sp3a = icmp eq i32 %sp3a, 0
  %k_sp3b = icmp eq i32 %sp3b, 1
  call void @p6_check(i1 %k_3h)
  call void @p6_check(i1 %k_3t)
  call void @p6_check(i1 %k_3m)
  call void @p6_check(i1 %k_3u)
  call void @p6_check(i1 %k_sp3a)
  call void @p6_check(i1 %k_sp3b)

  ; Miss ray
  %ro_miss = call %struct.Vec3f @pbrt_vec3_make(float -10.0, float 0.0, float 5.0)
  %hm1 = call i32 @pbrt_bvh_intersect(ptr %bvh1, %struct.Vec3f %ro_miss, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %hm2 = call i32 @pbrt_bvh_intersect_p(ptr %bvh1, %struct.Vec3f %ro_miss, %struct.Vec3f %rd_z, float 100.0)
  %k_m1 = icmp eq i32 %hm1, 0
  %k_m2 = icmp eq i32 %hm2, 0
  call void @p6_check(i1 %k_m1)
  call void @p6_check(i1 %k_m2)

  call void @check_blp_error_bounds(ptr %bvh1, ptr %sh1, ptr %s4_k)
  call void @pbrt_bvh_free(ptr %bvh1)

  ; --- Mixed-kind generic leaf fallback (coincident centroid (0,0,0): Sphere + Opaque BLP + Alpha=0 BLP) ---
  ; Shape 0: Sphere r=0.25 at origin, mat=77
  %m0_k = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 0
  %m0_xf = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 1
  %m0_p0 = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 2
  %m0_p1 = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 3
  %m0_p2 = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 4
  %m0_p3 = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 5
  %m0_m = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 9
  %m0_al = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 0, i32 10
  store i32 0, ptr %m0_k, align 4
  call void @pbrt_xform_identity(ptr %m0_xf)
  store float 0.25, ptr %m0_p0, align 4
  store float -0.25, ptr %m0_p1, align 4
  store float 0.25, ptr %m0_p2, align 4
  store float f0x40C90FDB, ptr %m0_p3, align 4
  store i32 77, ptr %m0_m, align 4
  store i32 -1, ptr %m0_al, align 4

  ; Shape 1: Opaque BLP at z=0 [-1,1]^2 (centroid=(0,0,0)), mat=88
  %mb0 = getelementptr [2 x %struct.BilinearPatchData], ptr %bp2, i64 0, i64 0
  %mq0_11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.0)
  store %struct.Vec3f %q0_00, ptr %mb0, align 4
  %mb0_1 = getelementptr %struct.BilinearPatchData, ptr %mb0, i64 0, i32 1
  %mb0_2 = getelementptr %struct.BilinearPatchData, ptr %mb0, i64 0, i32 2
  %mb0_3 = getelementptr %struct.BilinearPatchData, ptr %mb0, i64 0, i32 3
  store %struct.Vec3f %q0_01, ptr %mb0_1, align 4
  store %struct.Vec3f %q0_10, ptr %mb0_2, align 4
  store %struct.Vec3f %mq0_11, ptr %mb0_3, align 4
  %m1_k = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 1, i32 0
  %m1_e = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 1, i32 8
  %m1_m = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 1, i32 9
  %m1_al = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 1, i32 10
  store i32 3, ptr %m1_k, align 4
  store ptr %mb0, ptr %m1_e, align 8
  store i32 88, ptr %m1_m, align 4
  store i32 -1, ptr %m1_al, align 4

  ; Shape 2: Alpha=0 BLP tilted through origin (centroid=(0,0,0), z=+0.5 at y=+1, z=-0.5 at y=-1), mat=99, alpha_tex=0
  %mb1 = getelementptr [2 x %struct.BilinearPatchData], ptr %bp2, i64 0, i64 1
  %mq1_00 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float -0.5)
  %mq1_01 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float 0.5)
  %mq1_10 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float -0.5)
  %mq1_11 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 0.5)
  store %struct.Vec3f %mq1_00, ptr %mb1, align 4
  %mb1_1 = getelementptr %struct.BilinearPatchData, ptr %mb1, i64 0, i32 1
  %mb1_2 = getelementptr %struct.BilinearPatchData, ptr %mb1, i64 0, i32 2
  %mb1_3 = getelementptr %struct.BilinearPatchData, ptr %mb1, i64 0, i32 3
  store %struct.Vec3f %mq1_01, ptr %mb1_1, align 4
  store %struct.Vec3f %mq1_10, ptr %mb1_2, align 4
  store %struct.Vec3f %mq1_11, ptr %mb1_3, align 4
  %m2_k = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 2, i32 0
  %m2_e = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 2, i32 8
  %m2_m = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 2, i32 9
  %m2_al = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 2, i32 10
  %m2_rv = getelementptr [3 x %struct.PbrtShape], ptr %sh2, i64 0, i64 2, i32 11
  store i32 3, ptr %m2_k, align 4
  store ptr %mb1, ptr %m2_e, align 8
  store i32 99, ptr %m2_m, align 4
  store i32 -1, ptr %m2_al, align 4
  store i32 2, ptr %m2_rv, align 4

  %ok2 = call i32 @pbrt_bvh_build_ex(ptr %bvh2, ptr null, i32 0, ptr %sh2, i32 3, ptr null, i32 0, ptr null, i32 0, ptr %texs)
  %kb2_ok = icmp eq i32 %ok2, 1
  call void @p6_check(i1 %kb2_ok)
  ; Mixed leaf must retain prims != null
  %b2_prp = getelementptr %struct.PbrtBVH, ptr %bvh2, i64 0, i32 2
  %pr2 = load ptr, ptr %b2_prp, align 8
  %k_pr2 = icmp ne ptr %pr2, null
  call void @p6_check(i1 %k_pr2)

  ; Ray at (0.5, 0.5, 5)->(0,0,-1): misses Sphere, passes through alpha=0 BLP (z=0.25), hits opaque BLP at t=5.0, mat=88
  %romx1 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 5.0)
  %hmx1 = call i32 @pbrt_bvh_intersect(ptr %bvh2, %struct.Vec3f %romx1, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %mx1_t = load float, ptr %si_tp, align 4
  %mx1_m = load i32, ptr %si_mp, align 4
  %k_mx1h = icmp eq i32 %hmx1, 1
  %k_mx1t = call i1 @p6_near(float %mx1_t, float 5.0, float f0x3A83126F)
  %k_mx1m = icmp eq i32 %mx1_m, 88
  %spmx1a = call i32 @pbrt_bvh_intersect_p(ptr %bvh2, %struct.Vec3f %romx1, %struct.Vec3f %rd_z, float 4.875)
  %spmx1b = call i32 @pbrt_bvh_intersect_p(ptr %bvh2, %struct.Vec3f %romx1, %struct.Vec3f %rd_z, float 5.5)
  %k_spmx1a = icmp eq i32 %spmx1a, 0
  %k_spmx1b = icmp eq i32 %spmx1b, 1
  call void @p6_check(i1 %k_mx1h)
  call void @p6_check(i1 %k_mx1t)
  call void @p6_check(i1 %k_mx1m)
  call void @p6_check(i1 %k_spmx1a)
  call void @p6_check(i1 %k_spmx1b)

  ; Ray at (0, 0, 5)->(0,0,-1): hits Sphere at t=4.75, mat=77
  %hmx2 = call i32 @pbrt_bvh_intersect(ptr %bvh2, %struct.Vec3f %ro1, %struct.Vec3f %rd_z, float 100.0, ptr %si)
  %mx2_t = load float, ptr %si_tp, align 4
  %mx2_m = load i32, ptr %si_mp, align 4
  %k_mx2h = icmp eq i32 %hmx2, 1
  %k_mx2t = call i1 @p6_near(float %mx2_t, float 4.75, float f0x3A83126F)
  %k_mx2m = icmp eq i32 %mx2_m, 77
  call void @p6_check(i1 %k_mx2h)
  call void @p6_check(i1 %k_mx2t)
  call void @p6_check(i1 %k_mx2m)

  call void @pbrt_bvh_free(ptr %bvh2)
  call void @p6_end()
  ret void
}

; ============================================================================
; Suite Entrypoint
; ============================================================================

define dso_local void @test_phase6_all() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @test_rgb_grid()
  call void @t_p6_half()
  call void @t_p6_io()
  call void @t_p6_accel()
  call void @t_p6_shapes()
  call void @t_p6_loop_order()
  call void @t_p6_patch_map()
  call void @t_p6_mats()
  call void @t_p6_subsurface_scale()
  call void @t_p6_image_scale()
  call void @t_p6_image_invert()
  call void @t_p6_tex()
  call void @t_p6_patterns()
  call void @t_p6_named_padding()
  call void @t_p6_custom_spectra()
  call void @t_p6_cloud_density()
  call void @t_p6_material_spectra()
  call void @t_p6_rough_glass()
  call void @t_p6_transmission()
  call void @t_p6_cam_lights()
  call void @t_p6_nvdb_med()
  call void @t_p6_disp_fmt()
  call void @t_p6_color_space_recovery()
  call void @t_p6_rgb_spaces()
  call void @t_p6_camera_motion()
  call void @t_p6_medium_emission()
  call void @t_p6_light_scale()
  call void @t_p6_portal_spectra()
  call void @t_p6_portal_illuminance()
  call void @t_p6_portal_lines()
  call void @t_p6_blackbody_emission()
  call void @t_p6_e2e()
  call void @t_p6_hot_blp()
  ret void
}

; A one-cell distribution makes u == uv. This fixed full-map MLT draw
; yields w.x = 1 - 2^-24 in the reference; w.x = 1 rejects the proposal.
%struct.Portal = type { i32, %struct.Frame, ptr, ptr }
%struct.PortalSample = type { %struct.Vec3f, float, %struct.Vec3f }
@uniform_texel = private constant <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
@uniform_sat = private constant [4 x double] [double 0.0, double 0.0, double 0.0, double 1.0]
@unit_portal = private constant %struct.Portal { i32 1, %struct.Frame {
    %struct.Vec3f {float 1.0, float 0.0, float 0.0},
    %struct.Vec3f {float 0.0, float 1.0, float 0.0},
    %struct.Vec3f {float 0.0, float 0.0, float 1.0} }, ptr @uniform_texel, ptr @uniform_sat }
declare %struct.PortalSample @pbrt_portal_query(ptr, ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, i1, i1) nounwind memory(read)

; A one-texel portal viewed through the exact [1/4, 3/4] angular window.
; v4 samples each axis with (1-u)*lo + u*hi before converting to radians.
@clipped_quad = private constant [4 x %struct.Vec3f] [
  %struct.Vec3f { float -1.0, float -1.0, float 1.0 },
  %struct.Vec3f { float -1.0, float 1.0, float 1.0 },
  %struct.Vec3f { float 1.0, float 1.0, float 1.0 },
  %struct.Vec3f { float 1.0, float -1.0, float 1.0 } ]

; The left column is 2^26 times brighter than the right one. The visible
; region [1/2,3/4] x [1/4,3/4] contains only the dim column, with density 8.
@dim_texels = private constant [4 x <4 x float>] [
  <4 x float> <float 1.0, float 1.0, float 1.0, float 67108864.0>,
  <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>,
  <4 x float> <float 1.0, float 1.0, float 1.0, float 67108864.0>,
  <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0> ]
@dim_sat = private constant [9 x double] [
  double 0.0, double 0.0, double 0.0,
  double 0.0, double 67108864.0, double 67108865.0,
  double 0.0, double 134217728.0, double 134217730.0 ]
@dim_portal = private constant %struct.Portal { i32 2, %struct.Frame {
    %struct.Vec3f {float 1.0, float 0.0, float 0.0},
    %struct.Vec3f {float 0.0, float 1.0, float 0.0},
    %struct.Vec3f {float 0.0, float 0.0, float 1.0} }, ptr @dim_texels, ptr @dim_sat }
@dim_quad = private constant [4 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float -1.0, float 1.0 },
  %struct.Vec3f { float 1.0, float -1.0, float 1.0 },
  %struct.Vec3f { float 1.0, float 1.0, float 1.0 },
  %struct.Vec3f { float 0.0, float 1.0, float 1.0 } ]

define internal void @check_dim_portal() nounwind {
entry:
  %s = call %struct.PortalSample @pbrt_portal_query(ptr @dim_portal, ptr @dim_quad, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.5, float 0.5}, %struct.Vec3f zeroinitializer, i1 true, i1 false)
  %x = extractvalue %struct.PortalSample %s, 0, 0
  %pdf = extractvalue %struct.PortalSample %s, 1
  %x_ok = call i1 @p6_near(float %x, float f0x3EC3EF15, float f0x360637BD)
  %pdf_ok = call i1 @p6_near(float %pdf, float f0x3F609A47, float f0x360637BD)
  call void @p6_check(i1 %x_ok)
  call void @p6_check(i1 %pdf_ok)
  ; Preserve the supplied incident direction, including its rounding.
  %q = call %struct.PortalSample @pbrt_portal_query(ptr @dim_portal, ptr @dim_quad, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f {float 0.0, float 0.0, float 0.9999997615814208984375}, i1 false, i1 false)
  %eval = extractvalue %struct.PortalSample %q, 1
  %pi = fadd float f0x40490FDB, 0.0
  %pi2 = fmul float %pi, %pi
  %jac = fmul float %pi2, 0.9999997615814208984375
  %expected = fdiv float 8.0, %jac
  %agree = fcmp oeq float %eval, %expected
  call void @p6_check(i1 %agree)
  ret void
}

declare hidden float @pbrt_bdpt_mis_weight(ptr, ptr, ptr, ptr, ptr, i32, i32, <4 x float>, float, float, float)

declare %struct.LightLiSample @pbrt_portal_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x float>, i1)
declare <4 x float> @pbrt_bdpt_connect_ex(ptr, ptr, <4 x float>, ptr, ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, i32)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)

define internal float @mis_unit_sample(ptr %ctx) nounwind memory(none) {
entry:
  ret float 0.5
}

define internal %struct.Vec2f @mis_edge_sample(ptr %ctx) nounwind memory(none) {
entry:
  ret %struct.Vec2f { float 0.0, float 0.3125 }
}

; The selected proposal must retain its direct sampling probability even
; when a direction-to-UV round trip loses a sample on the edge.
define internal void @check_sampled_portal(ptr %sc, ptr %ls, ptr %light, ptr %cam, ptr %le, float %h, float %b, float %eps) nounwind {
entry:
  %image = alloca %struct.PbrtImage, align 16
  %raster = alloca %struct.Vec2f, align 8
  %has_raster = alloca i32, align 4
  store %struct.PbrtImage zeroinitializer, ptr %image, align 16
  %aux = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %scale = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %radius = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  store ptr %image, ptr %aux, align 8
  store float 1.0, ptr %scale, align 4
  store float 1.0, ptr %radius, align 4
  %ref = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 0.0 }, float -0.5, 2
  %p = getelementptr %struct.BDPTVertex, ptr %cam, i64 1, i32 7
  %beta = getelementptr %struct.BDPTVertex, ptr %cam, i64 1, i32 4
  store %struct.Vec3f %ref, ptr %p, align 4
  store <4 x float> splat (float 1.0), ptr %beta, align 16
  %u = call %struct.Vec2f @mis_edge_sample(ptr null)
  %draw = call %struct.LightLiSample @pbrt_portal_sample(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u, <4 x float> splat (float 500.0), i1 false)
  %radiance = extractvalue %struct.LightLiSample %draw, 0
  %L = extractelement <4 x float> %radiance, i32 0
  %d = extractvalue %struct.LightLiSample %draw, 2
  %point = extractvalue %struct.LightLiSample %draw, 3
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %point, %struct.Vec3f %ref)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %delta)
  %e = call float @pbrt_light_infinite_origin_pdf(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi)
  %actual = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %ls, <4 x float> splat (float 500.0), ptr %le, ptr %cam, i32 1, i32 2, ptr null, ptr @mis_unit_sample, ptr @mis_edge_sample, ptr %raster, ptr %has_raster, i32 0)
  %value = extractelement <4 x float> %actual, i32 0
  %n = fmul float %L, %b
  %d01 = fadd float %d, %b
  %d2 = fmul float %e, %h
  %den = fadd float %d01, %d2
  %expected = fdiv float %n, %den
  %ok_d = fcmp ogt float %d, 0.0
  %ok_e = fcmp ogt float %e, 0.0
  %ok_expected = fcmp ogt float %expected, 0.0
  %agree = call i1 @p6_near(float %value, float %expected, float %eps)
  call void @p6_check(i1 %ok_d)
  call void @p6_check(i1 %ok_e)
  call void @p6_check(i1 %ok_expected)
  call void @p6_check(i1 %agree)
  ret void
}

; Camera, two isotropic medium vertices Y and X, then an escaped ray.
; All squared distances are one except |camera - Y|^2 = 1/4. Compare all
; four MIS strategies to their independent path densities, including the
; endpoint outside the window (D=0) and a second, uniform environment light.
define internal void @check_portal_mis(ptr %portal_light, i1 %centered, i1 %mixed) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %ls = alloca %struct.PbrtLightSampler, align 16
  %lights = alloca [2 x %struct.PbrtLight], align 32
  %ids = alloca [2 x i32], align 4
  %cam = alloca [7 x %struct.BDPTVertex], align 32
  store %struct.PbrtScene zeroinitializer, ptr %sc, align 32
  store %struct.PbrtLightSampler zeroinitializer, ptr %ls, align 16
  store [2 x i32] [i32 0, i32 1], ptr %ids, align 4
  %portal = load %struct.PbrtLight, ptr %portal_light, align 16
  store %struct.PbrtLight %portal, ptr %lights, align 32
  %uniform = getelementptr %struct.PbrtLight, ptr %lights, i64 1
  store %struct.PbrtLight zeroinitializer, ptr %uniform, align 16
  store i32 4, ptr %uniform, align 4
  %count = select i1 %mixed, i32 2, i32 1
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %ninf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %nls_p = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 1
  store ptr %lights, ptr %lights_p, align 8
  store i32 %count, ptr %count_p, align 4
  store ptr %ids, ptr %ids_p, align 8
  store i32 %count, ptr %ninf_p, align 4
  store i32 %count, ptr %nls_p, align 4
  %pi = fadd float f0x40490FDB, 0.0
  %pi2 = fmul float %pi, %pi
  %h = fdiv float 1.0, %pi
  %b = fdiv float 0.25, %pi
  %emission = fdiv float 1.0, %pi2
  %front = fdiv float 4.0, %pi2
  %direct = select i1 %centered, float %front, float 0.0
  %both_e = fadd float %emission, %b
  %both_d = fadd float %direct, %b
  %avg_e = fmul float 0.5, %both_e
  %avg_d = fmul float 0.5, %both_d
  %e = select i1 %mixed, float %avg_e, float %emission
  %d = select i1 %mixed, float %avg_d, float %direct
  %k = fadd float 2.0, 0.0
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %nz = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 2
  %cp = insertvalue %struct.Vec3f zeroinitializer, float 0.5, 2
  %lid = sub i32 %count, 1
  %cy = getelementptr %struct.BDPTVertex, ptr %cam, i64 1
  %cx = getelementptr %struct.BDPTVertex, ptr %cam, i64 2
  %ce = getelementptr %struct.BDPTVertex, ptr %cam, i64 3
  %le = getelementptr %struct.BDPTVertex, ptr %cam, i64 4
  %lx = getelementptr %struct.BDPTVertex, ptr %cam, i64 5
  %ly = getelementptr %struct.BDPTVertex, ptr %cam, i64 6
  %camera = insertvalue %struct.BDPTVertex zeroinitializer, %struct.Vec3f %cp, 7
  store %struct.BDPTVertex %camera, ptr %cam, align 32
  %medium = insertvalue %struct.BDPTVertex zeroinitializer, i32 3, 0
  %y0 = insertvalue %struct.BDPTVertex %medium, %struct.Vec3f %z, 7
  %y1 = insertvalue %struct.BDPTVertex %y0, float %b, 6
  %y_camera = insertvalue %struct.BDPTVertex %y1, float 1.0, 5
  %y_light = insertvalue %struct.BDPTVertex %y1, float %b, 5
  store %struct.BDPTVertex %y_camera, ptr %cy, align 16
  store %struct.BDPTVertex %y_light, ptr %ly, align 16
  %x0 = insertvalue %struct.BDPTVertex %medium, %struct.Vec3f %z, 9
  %x_camera = insertvalue %struct.BDPTVertex %x0, float %b, 5
  %x_light = insertvalue %struct.BDPTVertex %x0, float %h, 5
  store %struct.BDPTVertex %x_camera, ptr %cx, align 16
  store %struct.BDPTVertex %x_light, ptr %lx, align 16
  %endpoint = insertvalue %struct.BDPTVertex zeroinitializer, i32 1, 0
  %e0 = insertvalue %struct.BDPTVertex %endpoint, %struct.Vec3f %z, 7
  %e1 = insertvalue %struct.BDPTVertex %e0, %struct.Vec3f %nz, 10
  %e2 = insertvalue %struct.BDPTVertex %e1, i32 1, 17
  %escape = insertvalue %struct.BDPTVertex %e2, i32 -2, 15
  %e_camera = insertvalue %struct.BDPTVertex %escape, float %b, 5
  store %struct.BDPTVertex %e_camera, ptr %ce, align 16
  %sample = insertvalue %struct.BDPTVertex %e2, i32 %lid, 15
  %forward = insertvalue %struct.BDPTVertex %sample, float %e, 5
  %e_light = insertvalue %struct.BDPTVertex %forward, float %b, 6
  store %struct.BDPTVertex %e_light, ptr %le, align 16

  %w0 = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr null, i32 0, i32 4, <4 x float> zeroinitializer, float 0.0, float %k, float -1.0)
  %w1 = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr %le, i32 1, i32 3, <4 x float> zeroinitializer, float 0.0, float %k, float %d)
  %w2 = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr null, i32 2, i32 2, <4 x float> zeroinitializer, float 0.0, float %k, float -1.0)
  %w3 = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr %cam, i32 3, i32 1, <4 x float> zeroinitializer, float 0.25, float %k, float -1.0)
  %p0 = fmul float %b, %b
  %p1 = fmul float %d, %b
  %p2 = fmul float %e, %h
  %p3_raw = fmul float %p2, %b
  %p3 = fdiv float %p3_raw, %k
  %p01 = fadd float %p0, %p1
  %p012 = fadd float %p01, %p2
  %total = fadd float %p012, %p3
  %next = call float @lml_next_float_up(float 1.0)
  %ulp = fsub float %next, 1.0
  %eps = fmul float 8.0, %ulp
  %a0 = fdiv float %p0, %total
  %ok0 = call i1 @p6_near(float %w0, float %a0, float %eps)
  call void @p6_check(i1 %ok0)
  %a1 = fdiv float %p1, %total
  %ok1 = call i1 @p6_near(float %w1, float %a1, float %eps)
  call void @p6_check(i1 %ok1)
  %a2 = fdiv float %p2, %total
  %ok2 = call i1 @p6_near(float %w2, float %a2, float %eps)
  call void @p6_check(i1 %ok2)
  %a3 = fdiv float %p3, %total
  %ok3 = call i1 @p6_near(float %w3, float %a3, float %eps)
  call void @p6_check(i1 %ok3)
  %w01 = fadd float %w0, %w1
  %w012 = fadd float %w01, %w2
  %sum = fadd float %w012, %w3
  %sum_ok = call i1 @p6_near(float %sum, float 1.0, float %eps)
  call void @p6_check(i1 %sum_ok)
  %le_rev = getelementptr %struct.BDPTVertex, ptr %le, i64 0, i32 6
  %ce_rev = getelementptr %struct.BDPTVertex, ptr %ce, i64 0, i32 6
  %lr = load float, ptr %le_rev, align 4
  %cr = load float, ptr %ce_rev, align 4
  %lr_ok = fcmp oeq float %lr, %b
  %cr_ok = fcmp oeq float %cr, 0.0
  call void @p6_check(i1 %lr_ok)
  call void @p6_check(i1 %cr_ok)
  ; D > 0 remains possible even when E/D underflows. Choose 1/max
  ; for E so b/E is finite, isolating the vanishing correction.
  %large = call float @lml_next_float_down(float f0x7F800000)
  %small = fdiv float 1.0, %large
  %le_pdf = getelementptr %struct.BDPTVertex, ptr %le, i64 0, i32 5
  store float %small, ptr %le_pdf, align 4
  %bright = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr %le, i32 1, i32 3, <4 x float> zeroinitializer, float 0.0, float %k, float %large)
  %bright_ok = fcmp oeq float %bright, 1.0
  call void @p6_check(i1 %bright_ok)
  store float %e, ptr %le_pdf, align 4
  %single = xor i1 %mixed, true
  %shifted = xor i1 %centered, true
  %excluded = and i1 %single, %shifted
  br i1 %excluded, label %overflow, label %consider_sample
overflow:
  ; Here D=0. A delta neighbor excludes both other alternatives. The
  ; first ri overflows, so adding ri * 0 would incorrectly produce NaN.
  %min = call float @lml_next_float_up(float 0.0)
  %ce_pdf = getelementptr %struct.BDPTVertex, ptr %ce, i64 0, i32 5
  %delta = getelementptr %struct.BDPTVertex, ptr %cy, i64 0, i32 1
  store float %min, ptr %ce_pdf, align 4
  store i32 1, ptr %delta, align 4
  %only = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %ls, ptr %le, ptr %cam, ptr null, i32 0, i32 4, <4 x float> zeroinitializer, float 0.0, float %k, float -1.0)
  %only_ok = fcmp oeq float %only, 1.0
  call void @p6_check(i1 %only_ok)
  br label %done
consider_sample:
  %draw = and i1 %centered, %single
  br i1 %draw, label %sample_edge, label %done
sample_edge:
  call void @check_sampled_portal(ptr %sc, ptr %ls, ptr %lights, ptr %cam, ptr %le, float %h, float %b, float %eps)
  br label %done
done:
  ret void
}

%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
@t_portal_lines = private unnamed_addr constant [29 x i8] c"phase6/portal_emission_lines\00"
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr, %struct.Vec2f)
declare i32 @pbrt_spec_is_black(<4 x float>)
declare i1 @pbrt_portal_accepts_first_scatter(ptr, %struct.Vec3f) nounwind memory(read)

declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)

; A centered disk sample with a power-of-two radius passes through the
; origin exactly. Test both edges and misses by one width, tilted and axial.
define internal void @check_distant_portal(ptr %light, ptr %les, <4 x float> %lams) nounwind {
entry:
  %data = alloca %struct.Portal, align 16
  %quad = alloca [4 x %struct.Vec3f], align 16
  %unit = load %struct.Portal, ptr @unit_portal, align 8
  %ax = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 3.0, float 4.0, float 0.0 })
  %ay = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %az = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ax, %struct.Vec3f %ay)
  %f0 = insertvalue %struct.Frame poison, %struct.Vec3f %ax, 0
  %f1 = insertvalue %struct.Frame %f0, %struct.Vec3f %ay, 1
  %fr = insertvalue %struct.Frame %f1, %struct.Vec3f %az, 2
  %tilt = insertvalue %struct.Portal %unit, %struct.Frame %fr, 1
  %up = call float @lml_next_float_up(float 1.0)
  %spacing = fsub float %up, 1.0
  %large = fdiv float 128.0, %spacing
  %rad = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 6
  %info = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 12
  %pts = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 13
  %ctr = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 14
  store ptr %data, ptr %info, align 8
  store ptr %quad, ptr %pts, align 8
  store %struct.Vec3f zeroinitializer, ptr %ctr, align 4
  br label %cases
cases:
  %i = phi i32 [ 0, %entry ], [ %next, %draw ]
  %tiny = icmp slt i32 %i, 8
  %radius = select i1 %tiny, float 1.0, float %large
  %bit = and i32 %i, 4
  %rotated = icmp ne i32 %bit, 0
  %portal = select i1 %rotated, %struct.Portal %tilt, %struct.Portal %unit
  store %struct.Portal %portal, ptr %data, align 16
  store float %radius, ptr %rad, align 4
  %h = fdiv float %radius, %large
  %nh = fneg float %h
  %side = and i32 %i, 3
  %offset = sub i32 %side, 2
  %s = sitofp i32 %offset to float
  %lo = fmul float %s, %h
  %hi = fadd float %lo, %h
  br label %corners
corners:
  %j = phi i32 [ 0, %cases ], [ %j1, %corners ]
  %left = icmp slt i32 %j, 2
  %x = select i1 %left, float %lo, float %hi
  %jm = sub i32 %j, 1
  %top = icmp ult i32 %jm, 2
  %y = select i1 %top, float %h, float %nh
  %x3 = fmul float %x, 3.0
  %x4 = fmul float %x, 4.0
  %aligned = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 0.0)
  %turned = call %struct.Vec3f @pbrt_vec3_make(float %x3, float %x4, float %y)
  %p = select i1 %rotated, %struct.Vec3f %turned, %struct.Vec3f %aligned
  %corner = getelementptr %struct.Vec3f, ptr %quad, i32 %j
  store %struct.Vec3f %p, ptr %corner, align 4
  %j1 = add i32 %j, 1
  %more = icmp slt i32 %j1, 4
  br i1 %more, label %corners, label %draw
draw:
  %drawn = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f { float 0.625, float 0.5 }, %struct.Vec2f { float 0.5, float 0.5 }, float 0.0, <4 x float> %lams, ptr %les)
  %valid = icmp ne i32 %drawn, 0
  call void @p6_check(i1 %valid)
  %po = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 1
  %pd = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 2
  %ps = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 4
  %ds = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 5
  %o = load %struct.Vec3f, ptr %po, align 4
  %d = load %struct.Vec3f, ptr %pd, align 4
  %dr = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d, float %radius)
  %hit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %o, %struct.Vec3f %dr)
  %hx = extractvalue %struct.Vec3f %hit, 0
  %hy = extractvalue %struct.Vec3f %hit, 1
  %hz = extractvalue %struct.Vec3f %hit, 2
  %x0 = fcmp oeq float %hx, 0.0
  %y0 = fcmp oeq float %hy, 0.0
  %z0 = fcmp oeq float %hz, 0.0
  call void @p6_check(i1 %x0)
  call void @p6_check(i1 %y0)
  call void @p6_check(i1 %z0)
  %pdf_p = load float, ptr %ps, align 4
  %pdf_d = load float, ptr %ds, align 4
  %pos_ok = fcmp ogt float %pdf_p, 0.0
  %dir_ok = fcmp ogt float %pdf_d, 0.0
  call void @p6_check(i1 %pos_ok)
  call void @p6_check(i1 %dir_ok)
  %L = load <4 x float>, ptr %les, align 16
  %black = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %lit = icmp eq i32 %black, 0
  %a = fcmp ole float %lo, 0.0
  %b = fcmp oge float %hi, 0.0
  %inside = and i1 %a, %b
  %match = icmp eq i1 %lit, %inside
  call void @p6_check(i1 %match)
  %next = add i32 %i, 1
  %again = icmp slt i32 %next, 16
  br i1 %again, label %cases, label %done
done:
  ret void
}

define internal void @t_p6_portal_lines() nounwind {
entry:
  %light = alloca %struct.PbrtLight, align 32
  %img = alloca %struct.PbrtImage, align 8
  %les = alloca %struct.LightLeSample, align 32
  %pp = alloca float, align 8
  %pd = alloca float, align 8
  call void @p6_begin(ptr @t_portal_lines)
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  store %struct.PbrtImage zeroinitializer, ptr %img, align 8
  store i32 8, ptr %light, align 4
  %scale = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 3
  %radius = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 6
  %aux = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 11
  %data = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 12
  %pts = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 13
  %ctr = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 14
  store float 1.0, ptr %scale, align 4
  store float 0.5, ptr %radius, align 4
  store ptr %img, ptr %aux, align 8
  store ptr @unit_portal, ptr %data, align 8
  store ptr @clipped_quad, ptr %pts, align 8
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %outside = call float @lml_next_float_up(float 1.0)
  %negative = fneg float %outside
  %inside = call float @lml_next_float_down(float 1.0)
  br label %draw

; A ray starting at z=0.5 crosses the z=1 aperture at negative t.
; Test its corner, then move just one axis one ULP beyond the edge.
draw:
  %i = phi i32 [ 0, %entry ], [ %next, %draw ]
  %hit = icmp eq i32 %i, 0
  %miss_x = icmp eq i32 %i, 1
  %miss_y = icmp eq i32 %i, 2
  %x = select i1 %miss_x, float %outside, float 1.0
  %y = select i1 %miss_y, float %negative, float -1.0
  %center = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 0.0)
  store %struct.Vec3f %center, ptr %ctr, align 4
  %drawn = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec2f { float 0.5, float 0.5 }, float 0.0, <4 x float> %lams, ptr %les)
  %valid = icmp ne i32 %drawn, 0
  call void @p6_check(i1 %valid)
  %L = load <4 x float>, ptr %les, align 16
  %blk = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %lit = icmp eq i32 %blk, 0
  %correct = icmp eq i1 %lit, %hit
  call void @p6_check(i1 %correct)
  %po = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 1
  %dir = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 2
  %p = load %struct.Vec3f, ptr %po, align 4
  %d = load %struct.Vec3f, ptr %dir, align 4
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %dz = extractvalue %struct.Vec3f %d, 2
  %x_ok = fcmp oeq float %px, %x
  %y_ok = fcmp oeq float %py, %y
  %z_ok = fcmp oeq float %pz, 0.5
  %dir_ok = fcmp oeq float %dz, -1.0
  call void @p6_check(i1 %x_ok)
  call void @p6_check(i1 %y_ok)
  call void @p6_check(i1 %z_ok)
  call void @p6_check(i1 %dir_ok)
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, %struct.Vec3f %d, i32 0, ptr %pp, ptr %pd, %struct.Vec2f zeroinitializer)
  %pp_s = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 4
  %pd_s = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 5
  %sp = load float, ptr %pp_s, align 4
  %sd = load float, ptr %pd_s, align 4
  %vp = load float, ptr %pp, align 4
  %vd = load float, ptr %pd, align 4
  %pos_gt = fcmp ogt float %vp, 0.0
  %dir_gt = fcmp ogt float %vd, 0.0
  %pos_eq = fcmp oeq float %vp, %sp
  %dir_eq = fcmp oeq float %vd, %sd
  call void @p6_check(i1 %pos_gt)
  call void @p6_check(i1 %dir_gt)
  call void @p6_check(i1 %pos_eq)
  call void @p6_check(i1 %dir_eq)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, 3
  br i1 %more, label %draw, label %scatter
scatter:
  %on = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %below = insertvalue %struct.Vec3f zeroinitializer, float %inside, 2
  %at_plane = call i1 @pbrt_portal_accepts_first_scatter(ptr %light, %struct.Vec3f %on)
  %reject = xor i1 %at_plane, true
  %behind = call i1 @pbrt_portal_accepts_first_scatter(ptr %light, %struct.Vec3f %below)
  call void @p6_check(i1 %reject)
  call void @p6_check(i1 %behind)
  call void @check_distant_portal(ptr %light, ptr %les, <4 x float> %lams)
  call void @p6_end()
  ret void
}

define internal void @check_portal_emission() nounwind {
entry:
  %light = alloca %struct.PbrtLight, align 16
  %quad = alloca [4 x %struct.Vec3f], align 16
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  store i32 8, ptr %light, align 4
  %data = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 12
  %pts = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 13
  store ptr @unit_portal, ptr %data, align 8
  store ptr %quad, ptr %pts, align 8
  %center = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %miss = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 2.0, float 0.0, float 1.0 })
  %pi = fadd float f0x40490FDB, 0.0
  %pi2 = fmul float %pi, %pi
  %one = fdiv float 1.0, %pi2
  %four = fdiv float 4.0, %pi2
  br label %shift
shift:
  %x = phi float [ 0.0, %entry ], [ 8.0, %check ]
  %pos = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  br label %corner
corner:
  %i = phi i64 [ 0, %shift ], [ %next, %corner ]
  %a = getelementptr %struct.Vec3f, ptr @clipped_quad, i64 %i
  %b = getelementptr %struct.Vec3f, ptr %quad, i64 %i
  %v = load %struct.Vec3f, ptr %a, align 4
  %vx = extractvalue %struct.Vec3f %v, 0
  %dx = fadd float %vx, %x
  %moved = insertvalue %struct.Vec3f %v, float %dx, 0
  store %struct.Vec3f %moved, ptr %b, align 4
  %next = add nuw nsw i64 %i, 1
  %more = icmp ult i64 %next, 4
  br i1 %more, label %corner, label %check
check:
  ; The frontal window covers 1/4 of the map. Translation hides the portal
  ; from the origin without changing the distribution of emitted directions.
  %direct = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %pos, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %center, i32 0, %struct.Vec2f zeroinitializer)
  %outside = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %pos, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %miss, i32 0, %struct.Vec2f zeroinitializer)
  %front = call float @pbrt_light_infinite_origin_pdf(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec3f %center)
  %off = call float @pbrt_light_infinite_origin_pdf(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec3f %miss)
  %pdf = call float @pbrt_portal_emission_pdf(ptr %light, %struct.Vec3f %miss)
  %direct_ok = fcmp oeq float %direct, %four
  %outside_ok = fcmp oeq float %outside, 0.0
  %front_ok = fcmp oeq float %front, %one
  %off_ok = fcmp oeq float %off, %pdf
  %positive = fcmp ogt float %pdf, 0.0
  call void @p6_check(i1 %direct_ok)
  call void @p6_check(i1 %outside_ok)
  call void @p6_check(i1 %front_ok)
  call void @p6_check(i1 %off_ok)
  call void @p6_check(i1 %positive)
  %first = fcmp oeq float %x, 0.0
  call void @check_portal_mis(ptr %light, i1 %first, i1 false)
  call void @check_portal_mis(ptr %light, i1 %first, i1 true)
  br i1 %first, label %shift, label %done
done:
  ret void
}

define internal void @check_clipped_portal() nounwind {
entry:
  %s = call %struct.PortalSample @pbrt_portal_query(ptr @unit_portal, ptr @clipped_quad, %struct.Vec3f zeroinitializer, %struct.Vec2f { float f0x3F4F5E97, float f0x3F4A9993 }, %struct.Vec3f zeroinitializer, i1 true, i1 false)
  %w = extractvalue %struct.PortalSample %s, 0
  %x = extractvalue %struct.Vec3f %w, 0
  %y = extractvalue %struct.Vec3f %w, 1
  %z = extractvalue %struct.Vec3f %w, 2
  %pdf = extractvalue %struct.PortalSample %s, 1
  %q = call %struct.PortalSample @pbrt_portal_query(ptr @unit_portal, ptr @clipped_quad, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %w, i1 false, i1 false)
  %eval = extractvalue %struct.PortalSample %q, 1
  %x_ok = call i1 @p6_near(float %x, float f0x3EDBB079, float f0x33800000)
  %y_ok = call i1 @p6_near(float %y, float f0x3ECC6056, float f0x33800000)
  %z_ok = call i1 @p6_near(float %z, float f0x3F4F6E68, float f0x33800000)
  %pdf_ok = call i1 @p6_near(float %pdf, float f0x3EF52380, float f0x35800000)
  %agree = call i1 @p6_near(float %eval, float %pdf, float f0x35800000)
  call void @p6_check(i1 %x_ok)
  call void @p6_check(i1 %y_ok)
  call void @p6_check(i1 %z_ok)
  call void @p6_check(i1 %pdf_ok)
  call void @p6_check(i1 %agree)
  ret void
}

declare float @pbrt_cpu_tanf(float) memory(none)

; Include the extra normalization used by Le when checking the projection.
define internal %struct.PortalSample @portal_round_trip(ptr %data, ptr %quad, %struct.Vec3f %p, %struct.Vec2f %u, i1 %emitted) nounwind {
entry:
  %s = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %quad, %struct.Vec3f %p, %struct.Vec2f %u, %struct.Vec3f zeroinitializer, i1 true, i1 %emitted)
  %wi = extractvalue %struct.PortalSample %s, 0
  %pdf = extractvalue %struct.PortalSample %s, 1
  %red = extractvalue %struct.PortalSample %s, 2, 0
  %q = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %quad, %struct.Vec3f %p, %struct.Vec2f zeroinitializer, %struct.Vec3f %wi, i1 false, i1 %emitted)
  %eval = extractvalue %struct.PortalSample %q, 1
  %qr = extractvalue %struct.PortalSample %q, 2, 0
  %sp = fcmp ogt float %pdf, 0.0
  %qp = fcmp ogt float %eval, 0.0
  %positive = and i1 %sp, %qp
  %gamma = call float @pbrt_gamma(i32 16)
  %eps = fmul float %gamma, %pdf
  %agree = call i1 @p6_near(float %pdf, float %eval, float %eps)
  %color = fcmp oeq float %red, %qr
  call void @p6_check(i1 %positive)
  call void @p6_check(i1 %agree)
  call void @p6_check(i1 %color)
  br i1 %emitted, label %done, label %radiance
radiance:
  %normal = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi)
  %le = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %quad, %struct.Vec3f %p, %struct.Vec2f zeroinitializer, %struct.Vec3f %normal, i1 false, i1 false)
  %lr = extractvalue %struct.PortalSample %le, 2, 0
  %match = fcmp oeq float %red, %lr
  call void @p6_check(i1 %match)
  br label %done
done:
  ret %struct.PortalSample %s
}

declare float @pbrt_cpu_atan2f(float, float) memory(none)

; The only nonzero texel in the selected column is in row zero. A bright
; neighbor in row one must never contribute to its conditional CDF.
define internal void @check_portal_neighbor(i32 %n, i32 %column, float %bright, float %ux) nounwind {
entry:
  %data = alloca %struct.Portal, align 8
  %texels = alloca [625 x <4 x float>], align 16
  %sat = alloca [676 x double], align 8
  %end = getelementptr <4 x float>, ptr null, i64 625
  %size = ptrtoint ptr %end to i64
  call void @llvm.memset.p0.i64(ptr %texels, i8 0, i64 %size, i1 false)
  %adjacent = add nuw nsw i32 %column, 1
  %row1 = add nuw nsw i32 %adjacent, %n
  %a = getelementptr <4 x float>, ptr %texels, i32 %column
  %b = getelementptr <4 x float>, ptr %texels, i32 %row1
  %green = insertelement <4 x float> zeroinitializer, float %bright, i32 1
  %neighbor = insertelement <4 x float> %green, float %bright, i32 3
  store <4 x float> <float 1.0, float 0.0, float 0.0, float 1.0>, ptr %a, align 16
  store <4 x float> %neighbor, ptr %b, align 16
  %intensity = fpext float %bright to double
  %stride = add nuw nsw i32 %n, 1
  %entries = mul nuw nsw i32 %stride, %stride
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %x = urem i32 %i, %stride
  %y = udiv i32 %i, %stride
  %x0 = icmp ugt i32 %x, %column
  %y0 = icmp ugt i32 %y, 0
  %x1 = icmp ugt i32 %x, %adjacent
  %y1 = icmp ugt i32 %y, 1
  %red = and i1 %x0, %y0
  %other = and i1 %x1, %y1
  %first = uitofp i1 %red to double
  %second = select i1 %other, double %intensity, double 0.0
  %value = fadd double %first, %second
  %prefix = getelementptr double, ptr %sat, i32 %i
  store double %value, ptr %prefix, align 8
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, %entries
  br i1 %more, label %fill, label %draw
draw:
  %unit = load %struct.Portal, ptr @unit_portal, align 8
  %p0 = insertvalue %struct.Portal %unit, i32 %n, 0
  %p1 = insertvalue %struct.Portal %p0, ptr %texels, 2
  %portal = insertvalue %struct.Portal %p1, ptr %sat, 3
  store %struct.Portal %portal, ptr %data, align 8
  %u = insertvalue %struct.Vec2f { float 0.0, float 0.5 }, float %ux, 0
  %s = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, i1 true)
  %r = extractvalue %struct.PortalSample %s, 2, 0
  %g = extractvalue %struct.PortalSample %s, 2, 1
  %lit = fcmp oeq float %r, 1.0
  %dark = fcmp oeq float %g, 0.0
  %color = and i1 %lit, %dark
  call void @p6_check(i1 %color)
  %wy = extractvalue %struct.PortalSample %s, 0, 1
  %wz = extractvalue %struct.PortalSample %s, 0, 2
  %angle = call float @pbrt_cpu_atan2f(float %wy, float %wz)
  %pi = fadd float f0x40490FDB, 0.0
  %half = fmul float %pi, 0.5
  %offset = fadd float %angle, %half
  %v = fdiv float %offset, %pi
  %nf = uitofp i32 %n to float
  %expected = fdiv float 0.5, %nf
  %eps = call float @pbrt_gamma(i32 16)
  %center = call i1 @p6_near(float %v, float %expected, float %eps)
  call void @p6_check(i1 %center)
  ret void
}

define internal void @check_portal_neighbors() nounwind {
entry:
  ; In FP32 1/3 rounds up. In FP64 (7/25)*25 rounds above seven.
  call void @check_portal_neighbor(i32 3, i32 0, float 67108864.0, float 0.0)
  call void @check_portal_neighbor(i32 25, i32 6, float 2251799813685248.0, float f0x25800000)
  ret void
}

; The high edge of one axis is a rounded k/n. Its next representable
; coordinate, however, really does include part of the bright neighbor.
define internal void @portal_grid_quad(ptr captures(none) %quad, float %high, i1 %vertical) nounwind {
entry:
  %pi = fadd float f0x40490FDB, 0.0
  %half = fmul float %pi, 0.5
  %scaled = fmul float %high, %pi
  %angle = fsub float %scaled, %half
  %slope = call float @pbrt_cpu_tanf(float %angle)
  %x = select i1 %vertical, float 1.0, float %slope
  %y = select i1 %vertical, float %slope, float 1.0
  %c1 = insertvalue %struct.Vec3f { float -1.0, float 0.0, float 1.0 }, float %y, 1
  %c2 = insertvalue %struct.Vec3f %c1, float %x, 0
  %c3 = insertvalue %struct.Vec3f %c2, float -1.0, 1
  %q1 = getelementptr %struct.Vec3f, ptr %quad, i32 1
  %q2 = getelementptr %struct.Vec3f, ptr %quad, i32 2
  %q3 = getelementptr %struct.Vec3f, ptr %quad, i32 3
  store %struct.Vec3f { float -1.0, float -1.0, float 1.0 }, ptr %quad, align 4
  store %struct.Vec3f %c1, ptr %q1, align 4
  store %struct.Vec3f %c2, ptr %q2, align 4
  store %struct.Vec3f %c3, ptr %q3, align 4
  ret void
}

define internal void @init_portal_grid(ptr %data, ptr %texels, ptr %sat, i32 %n, i32 %k, double %bright, i1 %vertical) nounwind {
entry:
  %stride = add nuw nsw i32 %n, 1
  %entries = mul nuw nsw i32 %stride, %stride
  %delta = fsub double %bright, 1.0
  %intensity = fptrunc double %bright to float
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %x = urem i32 %i, %stride
  %y = udiv i32 %i, %stride
  %axis = select i1 %vertical, i32 %y, i32 %x
  %other = select i1 %vertical, i32 %x, i32 %y
  %crossed = icmp ugt i32 %axis, %k
  %count = uitofp i32 %other to double
  %addition = fmul double %delta, %count
  %extra = select i1 %crossed, double %addition, double 0.0
  %base = mul nuw nsw i32 %x, %y
  %normal = uitofp i32 %base to double
  %value = fadd double %normal, %extra
  %prefix = getelementptr double, ptr %sat, i32 %i
  store double %value, ptr %prefix, align 8
  %has_x = icmp ult i32 %x, %n
  %has_y = icmp ult i32 %y, %n
  %inside = and i1 %has_x, %has_y
  br i1 %inside, label %texel, label %advance
texel:
  %row = mul nuw nsw i32 %y, %n
  %offset = add nuw nsw i32 %row, %x
  %dst = getelementptr <4 x float>, ptr %texels, i32 %offset
  %lit = icmp eq i32 %axis, %k
  %weight = select i1 %lit, float %intensity, float 1.0
  %v0 = insertelement <4 x float> zeroinitializer, float %weight, i32 0
  %v = insertelement <4 x float> %v0, float %weight, i32 3
  store <4 x float> %v, ptr %dst, align 16
  br label %advance
advance:
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, %entries
  br i1 %more, label %fill, label %setup
setup:
  %unit = load %struct.Portal, ptr @unit_portal, align 8
  %p0 = insertvalue %struct.Portal %unit, i32 %n, 0
  %p1 = insertvalue %struct.Portal %p0, ptr %texels, 2
  %portal = insertvalue %struct.Portal %p1, ptr %sat, 3
  store %struct.Portal %portal, ptr %data, align 8
  ret void
}

; Slivers adjacent to an intense neighbor and a narrow window straddling
; two cells of weights 2 and 1. Test both marginal and conditional CDFs.
define internal void @check_portal_strip(i32 %n, i1 %vertical, i1 %square) nounwind {
entry:
  %data = alloca %struct.Portal, align 8
  %quad = alloca [4 x %struct.Vec3f], align 16
  %texels = alloca [100 x <4 x float>], align 16
  %sat = alloca [121 x double], align 8
  %split = icmp eq i32 %n, 10
  %k = select i1 %split, i32 8, i32 0
  %bright = select i1 %split, double 2.0, double 1099511627776.0
  call void @init_portal_grid(ptr %data, ptr %texels, ptr %sat, i32 %n, i32 %k, double %bright, i1 %vertical)
  %pi = fadd float f0x40490FDB, 0.0
  %half = fmul float %pi, 0.5
  %n1 = add nuw nsw i32 %k, 1
  %kf = uitofp i32 %n1 to float
  %nf = uitofp i32 %n to float
  %edge = fdiv float %kf, %nf
  %down = call float @lml_next_float_down(float %edge)
  %low = select i1 %split, float %down, float %edge
  %next = call float @lml_next_float_up(float %edge)
  ; The first FP32 step above 1/3 projects back to 1/3. In FP64 use
  ; exactly one step, so multiplying both ends by three gives 1.
  %thirds = icmp eq i32 %n, 3
  %scaled = fmul float %next, 3.0
  %same = fcmp ogt float %scaled, 1.0
  %extra = and i1 %thirds, %same
  %second = or i1 %split, %extra
  %next2 = call float @lml_next_float_up(float %next)
  %high = select i1 %second, float %next2, float %next
  %ra = fmul float %low, %pi
  %rb = fmul float %high, %pi
  %aa = fsub float %ra, %half
  %ab = fsub float %rb, %half
  %a = call float @pbrt_cpu_tanf(float %aa)
  %b = call float @pbrt_cpu_tanf(float %ab)
  %horizontal = xor i1 %vertical, true
  %usex = or i1 %horizontal, %square
  %usey = or i1 %vertical, %square
  %x0 = select i1 %usex, float %a, float -1.0
  %x1 = select i1 %usex, float %b, float 1.0
  %y0 = select i1 %usey, float %a, float -1.0
  %y1 = select i1 %usey, float %b, float 1.0
  %start = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float %x0, 0
  %c0 = insertvalue %struct.Vec3f %start, float %y0, 1
  %c1 = insertvalue %struct.Vec3f %c0, float %y1, 1
  %c2 = insertvalue %struct.Vec3f %c1, float %x1, 0
  %c3 = insertvalue %struct.Vec3f %c2, float %y0, 1
  %q1 = getelementptr %struct.Vec3f, ptr %quad, i32 1
  %q2 = getelementptr %struct.Vec3f, ptr %quad, i32 2
  %q3 = getelementptr %struct.Vec3f, ptr %quad, i32 3
  store %struct.Vec3f %c0, ptr %quad, align 4
  store %struct.Vec3f %c1, ptr %q1, align 4
  store %struct.Vec3f %c2, ptr %q2, align 4
  store %struct.Vec3f %c3, ptr %q3, align 4
  %uv = select i1 %vertical, %struct.Vec2f { float 0.5, float 0.875 }, %struct.Vec2f { float 0.875, float 0.5 }
  %s = call %struct.PortalSample @portal_round_trip(ptr %data, ptr %quad, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, i1 false)
  %r = extractvalue %struct.PortalSample %s, 2, 0
  %unit = fcmp oeq float %r, 1.0
  call void @p6_check(i1 %unit)
  %v = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 1.0 }, float %a, 0
  %corner = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
  %cx = extractvalue %struct.Vec3f %corner, 0
  %cz = extractvalue %struct.Vec3f %corner, 2
  %angle = call float @pbrt_cpu_atan2f(float %cx, float %cz)
  %shift = fadd float %angle, %half
  %left = fdiv float %shift, %pi
  %width = fsub float %high, %edge
  %u = fsub float %edge, %left
  %weighted = fmul float %u, 2.0
  %overlap = select i1 %split, float %weighted, float 0.0
  %other = select i1 %square, float %width, float 0.5
  %sum = fadd float %width, %overlap
  %expected = fmul float %sum, %other
  %wz = extractvalue %struct.PortalSample %s, 0, 2
  %pdf = extractvalue %struct.PortalSample %s, 1
  %pi2 = fmul float %pi, %pi
  %prod = fmul float %pdf, %expected
  %scale = fmul float %prod, %pi2
  %density = fmul float %scale, %wz
  %eps = call float @pbrt_gamma(i32 32)
  %correct = call i1 @p6_near(float %density, float 1.0, float %eps)
  call void @p6_check(i1 %correct)
  ; Identical corners make an empty window even at a cell boundary.
  store %struct.Vec3f %c0, ptr %q2, align 4
  %empty = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %quad, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.Vec3f zeroinitializer, i1 true, i1 false)
  %empty_pdf = extractvalue %struct.PortalSample %empty, 1
  %zero = fcmp oeq float %empty_pdf, 0.0
  call void @p6_check(i1 %zero)
  ret void
}

define internal void @check_portal_strips() nounwind {
entry:
  call void @check_portal_strip(i32 2, i1 false, i1 false)
  call void @check_portal_strip(i32 2, i1 true, i1 false)
  call void @check_portal_strip(i32 2, i1 false, i1 true)
  call void @check_portal_strip(i32 3, i1 false, i1 false)
  call void @check_portal_strip(i32 3, i1 true, i1 false)
  call void @check_portal_strip(i32 10, i1 false, i1 false)
  call void @check_portal_strip(i32 10, i1 true, i1 false)
  ret void
}

define internal void @check_portal_grid(i32 %n, i32 %k, double %bright, i1 %vertical) nounwind {
entry:
  %data = alloca %struct.Portal, align 8
  %quad = alloca [4 x %struct.Vec3f], align 16
  %texels = alloca [625 x <4 x float>], align 16
  %sat = alloca [676 x double], align 8
  call void @init_portal_grid(ptr %data, ptr %texels, ptr %sat, i32 %n, i32 %k, double %bright, i1 %vertical)
  %pi = fadd float f0x40490FDB, 0.0
  %pi2 = fmul float %pi, %pi
  %half = fmul float %pi, 0.5
  %nf = uitofp i32 %n to float
  %kf = uitofp i32 %k to float
  %high = fdiv float %kf, %nf
  call void @portal_grid_quad(ptr %quad, float %high, i1 %vertical)
  ; [1/4,k/n] by [1/4,3/4] contains only unit-valued texels.
  %four = mul nuw nsw i32 %k, 4
  %num = sub nuw nsw i32 %four, %n
  %den = mul nuw nsw i32 %n, 8
  %numf = uitofp i32 %num to float
  %denf = uitofp i32 %den to float
  %area = fdiv float %numf, %denf
  %width = fsub float %high, 0.25
  %eps = call float @pbrt_gamma(i32 32)
  br label %draw
draw:
  %u = phi float [ 0.125, %entry ], [ %updated, %draw ]
  %ux = select i1 %vertical, float 0.5, float %u
  %uy = select i1 %vertical, float %u, float 0.5
  %uv0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %uy, 1
  %s = call %struct.PortalSample @portal_round_trip(ptr %data, ptr %quad, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, i1 false)
  %wx = extractvalue %struct.PortalSample %s, 0, 0
  %wy = extractvalue %struct.PortalSample %s, 0, 1
  %wz = extractvalue %struct.PortalSample %s, 0, 2
  %pdf = extractvalue %struct.PortalSample %s, 1
  %component = select i1 %vertical, float %wy, float %wx
  %angle = call float @pbrt_cpu_atan2f(float %component, float %wz)
  %shift = fadd float %angle, %half
  %t = fdiv float %shift, %pi
  %distance = fmul float %u, %width
  %expected = fadd float 0.25, %distance
  %coordinate = call i1 @p6_near(float %t, float %expected, float %eps)
  %normalized = fmul float %pdf, %area
  %scaled = fmul float %normalized, %pi2
  %density = fmul float %scaled, %wz
  %correct = call i1 @p6_near(float %density, float 1.0, float %eps)
  call void @p6_check(i1 %coordinate)
  call void @p6_check(i1 %correct)
  %updated = fadd float %u, 0.375
  %again = fcmp olt float %updated, 1.0
  br i1 %again, label %draw, label %end
end:
  %check_next = icmp eq i32 %n, 25
  br i1 %check_next, label %wider, label %done
wider:
  %next_edge = call float @lml_next_float_up(float %high)
  call void @portal_grid_quad(ptr %quad, float %next_edge, i1 %vertical)
  %q = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %quad, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, i1 false, i1 false)
  %p = extractvalue %struct.PortalSample %q, 1
  %pos = fcmp ogt float %p, 0.0
  %mass = fmul float %p, %area
  %ratio = fmul float %mass, %pi2
  %dimmer = fcmp olt float %ratio, f0x3F666666
  %ok = and i1 %pos, %dimmer
  call void @p6_check(i1 %ok)
  br label %done
done:
  ret void
}

define internal void @check_portal_grid_edges() nounwind {
entry:
  call void @check_portal_grid(i32 3, i32 2, double 67108864.0, i1 false)
  call void @check_portal_grid(i32 3, i32 2, double 67108864.0, i1 true)
  call void @check_portal_grid(i32 25, i32 14, double 2251799813685248.0, i1 false)
  call void @check_portal_grid(i32 25, i32 14, double 2251799813685248.0, i1 true)
  ret void
}

; One occupied texel tests both the marginal and conditional plateau.
; A dense 4x4 map also catches a rounded sample crossing into another
; nonzero column, where checking only pdf > 0 would miss the error.
define internal void @check_portal_cells(i32 %n, i32 %k, i1 %dense) nounwind {
entry:
  %data = alloca %struct.Portal, align 8
  %texels = alloca [484 x <4 x float>], align 16
  %sat = alloca [529 x double], align 8
  %stride = add nuw nsw i32 %n, 1
  %entries = mul nuw nsw i32 %stride, %stride
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %x = urem i32 %i, %stride
  %y = udiv i32 %i, %stride
  %after_x = icmp ugt i32 %x, %k
  %after_y = icmp ugt i32 %y, %k
  %occupied = and i1 %after_x, %after_y
  %single = zext i1 %occupied to i32
  %one = add nuw nsw i32 %x, 1
  %pairs = lshr i32 %one, 1
  %width = add nuw nsw i32 %x, %pairs
  %all = mul nuw nsw i32 %width, %y
  %sum = select i1 %dense, i32 %all, i32 %single
  %value = uitofp i32 %sum to double
  %prefix = getelementptr double, ptr %sat, i32 %i
  store double %value, ptr %prefix, align 8
  %has_x = icmp ult i32 %x, %n
  %has_y = icmp ult i32 %y, %n
  %inside = and i1 %has_x, %has_y
  br i1 %inside, label %texel, label %advance
texel:
  %row = mul nuw nsw i32 %y, %n
  %offset = add nuw nsw i32 %row, %x
  %dst = getelementptr <4 x float>, ptr %texels, i32 %offset
  %at_x = icmp eq i32 %x, %k
  %at_y = icmp eq i32 %y, %k
  %lit = and i1 %at_x, %at_y
  %only = zext i1 %lit to i32
  %odd = and i32 %x, 1
  %alternating = sub nuw nsw i32 2, %odd
  %intensity = select i1 %dense, i32 %alternating, i32 %only
  %weight = uitofp i32 %intensity to float
  %v0 = insertelement <4 x float> zeroinitializer, float %weight, i32 0
  %v = insertelement <4 x float> %v0, float %weight, i32 3
  store <4 x float> %v, ptr %dst, align 16
  br label %advance
advance:
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, %entries
  br i1 %more, label %fill, label %setup
setup:
  %unit = load %struct.Portal, ptr @unit_portal, align 8
  %p0 = insertvalue %struct.Portal %unit, i32 %n, 0
  %p1 = insertvalue %struct.Portal %p0, ptr %texels, 2
  %portal = insertvalue %struct.Portal %p1, ptr %sat, 3
  store %struct.Portal %portal, ptr %data, align 8
  br i1 %dense, label %transition, label %plateau
transition:
  ; Transition from weight two to weight one at CDF = 5/6.
  %edge = fdiv float 5.0, 6.0
  %prev = call float @lml_next_float_down(float %edge)
  %left = insertvalue %struct.Vec2f { float 0.0, float 0.5 }, float %prev, 0
  %right = insertvalue %struct.Vec2f { float 0.0, float 0.5 }, float %edge, 0
  %a = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f %left, i1 true)
  %b = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f %right, i1 true)
  %ar = extractvalue %struct.PortalSample %a, 2, 0
  %br = extractvalue %struct.PortalSample %b, 2, 0
  %a_ok = fcmp oeq float %ar, 2.0
  %b_ok = fcmp oeq float %br, 1.0
  call void @p6_check(i1 %a_ok)
  call void @p6_check(i1 %b_ok)
  ret void
plateau:
  %almost = call float @lml_next_float_down(float 1.0)
  %u0 = insertvalue %struct.Vec2f poison, float %almost, 0
  %u = insertvalue %struct.Vec2f %u0, float %almost, 1
  %lo = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, i1 true)
  %hi = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, i1 true)
  %end = call %struct.PortalSample @portal_round_trip(ptr %data, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 1.0, float 1.0 }, i1 true)
  %lr = extractvalue %struct.PortalSample %lo, 2, 0
  %hr = extractvalue %struct.PortalSample %hi, 2, 0
  %er = extractvalue %struct.PortalSample %end, 2, 0
  %lo_ok = fcmp oeq float %lr, 1.0
  %hi_ok = fcmp oeq float %hr, 1.0
  %end_ok = fcmp oeq float %er, 1.0
  call void @p6_check(i1 %lo_ok)
  call void @p6_check(i1 %hi_ok)
  call void @p6_check(i1 %end_ok)
  ret void
}

define internal void @check_portal_cell_support() nounwind {
entry:
  call void @check_portal_cells(i32 3, i32 0, i1 false)
  call void @check_portal_cells(i32 3, i32 1, i1 false)
  call void @check_portal_cells(i32 6, i32 5, i1 false)
  call void @check_portal_cells(i32 22, i32 15, i1 false)
  call void @check_portal_cells(i32 4, i32 0, i1 true)
  ret void
}

define internal void @check_portal_corner(%struct.Vec2f %u) nounwind {
entry:
  %s = call %struct.PortalSample @portal_round_trip(ptr @unit_portal, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, i1 true)
  %x = extractvalue %struct.PortalSample %s, 0, 0
  %y = extractvalue %struct.PortalSample %s, 0, 1
  %z = extractvalue %struct.PortalSample %s, 0, 2
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %front = fcmp ogt float %z, 0.0
  %left = fcmp oeq float %ux, 0.0
  %neg = fcmp olt float %x, 0.0
  %sign = icmp eq i1 %left, %neg
  %valid = and i1 %sign, %front
  call void @p6_check(i1 %valid)
  %edge = fcmp oeq float %uy, 0.5
  br i1 %edge, label %done, label %corner
corner:
  %bottom = fcmp oeq float %uy, 0.0
  %down = fcmp olt float %y, 0.0
  %same = icmp eq i1 %bottom, %down
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %diagonal = fcmp oeq float %ax, %ay
  call void @p6_check(i1 %same)
  call void @p6_check(i1 %diagonal)
  br label %done
done:
  ret void
}

; Clip a quarter-texel sliver next to a dark column. In the unbounded
; emission case use uniform weights and encode the column in red.
define internal void @check_portal_columns(i32 %n, i32 %k, i1 %left, i1 %emitted) nounwind {
entry:
  %data = alloca %struct.Portal, align 8
  %quad = alloca [4 x %struct.Vec3f], align 16
  %texels = alloca [529 x <4 x float>], align 16
  %sat = alloca [576 x double], align 8
  %stride = add nuw nsw i32 %n, 1
  %entries = mul nuw nsw i32 %stride, %stride
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %x = urem i32 %i, %stride
  %y = udiv i32 %i, %stride
  %before = icmp ult i32 %x, %k
  %lower = select i1 %before, i32 %x, i32 %k
  %upper = sub nuw nsw i32 %x, %lower
  %num = select i1 %left, i32 %lower, i32 %upper
  %count = select i1 %emitted, i32 %x, i32 %num
  %sum = mul nuw nsw i32 %count, %y
  %value = uitofp i32 %sum to double
  %prefix = getelementptr double, ptr %sat, i32 %i
  store double %value, ptr %prefix, align 8
  %has_x = icmp ult i32 %x, %n
  %has_y = icmp ult i32 %y, %n
  %inside = and i1 %has_x, %has_y
  br i1 %inside, label %texel, label %advance
texel:
  %row = mul nuw nsw i32 %y, %n
  %offset = add nuw nsw i32 %row, %x
  %dst = getelementptr <4 x float>, ptr %texels, i32 %offset
  %lit = icmp eq i1 %before, %left
  %bright = or i1 %emitted, %lit
  %weight = uitofp i1 %bright to float
  %one_based = add nuw nsw i32 %x, 1
  %index = uitofp i32 %one_based to float
  %red = fmul float %index, %weight
  %v0 = insertelement <4 x float> zeroinitializer, float %red, i32 0
  %v = insertelement <4 x float> %v0, float %weight, i32 3
  store <4 x float> %v, ptr %dst, align 16
  br label %advance
advance:
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, %entries
  br i1 %more, label %fill, label %draw
draw:
  %unit = load %struct.Portal, ptr @unit_portal, align 8
  %p0 = insertvalue %struct.Portal %unit, i32 %n, 0
  %p1 = insertvalue %struct.Portal %p0, ptr %texels, 2
  %portal = insertvalue %struct.Portal %p1, ptr %sat, 3
  store %struct.Portal %portal, ptr %data, align 8
  %nf = uitofp i32 %n to float
  %end = uitofp i32 %k to float
  %l = fsub float %end, 0.25
  %h = fadd float %end, 0.25
  %lo = select i1 %left, float %l, float %end
  %hi = select i1 %left, float %end, float %h
  %lt = fdiv float %lo, %nf
  %ht = fdiv float %hi, %nf
  %pi = fadd float f0x40490FDB, 0.0
  %half = fmul float %pi, 0.5
  %la = fmul float %lt, %pi
  %ha = fmul float %ht, %pi
  %lx = fsub float %la, %half
  %hx = fsub float %ha, %half
  %a = call float @pbrt_cpu_tanf(float %lx)
  %b = call float @pbrt_cpu_tanf(float %hx)
  %c0 = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 1.0 }, float %a, 0
  %c1 = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 1.0 }, float %a, 0
  %c2 = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 1.0 }, float %b, 0
  %c3 = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 1.0 }, float %b, 0
  %q1 = getelementptr %struct.Vec3f, ptr %quad, i32 1
  %q2 = getelementptr %struct.Vec3f, ptr %quad, i32 2
  %q3 = getelementptr %struct.Vec3f, ptr %quad, i32 3
  store %struct.Vec3f %c0, ptr %quad, align 4
  store %struct.Vec3f %c1, ptr %q1, align 4
  store %struct.Vec3f %c2, ptr %q2, align 4
  store %struct.Vec3f %c3, ptr %q3, align 4
  %one = call float @lml_next_float_down(float 1.0)
  %edge = select i1 %left, float %one, float 0.0
  %gridline = fdiv float %end, %nf
  %ux = select i1 %emitted, float %gridline, float %edge
  %uy = select i1 %emitted, float 0.0078125, float 0.5
  %u0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %u = insertvalue %struct.Vec2f %u0, float %uy, 1
  %s = call %struct.PortalSample @portal_round_trip(ptr %data, ptr %quad, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, i1 %emitted)
  %expected_right = fadd float %end, 1.0
  %expected = select i1 %left, float %end, float %expected_right
  %radiance = extractvalue %struct.PortalSample %s, 2, 0
  %correct = fcmp oeq float %radiance, %expected
  call void @p6_check(i1 %correct)
  ret void
}

define internal void @check_portal_edges() nounwind {
entry:
  %s = call %struct.PortalSample @portal_round_trip(ptr @unit_portal, ptr @clipped_quad, %struct.Vec3f { float 0.0, float -1.0, float -0.5 }, %struct.Vec2f { float 0.0, float 0.3125 }, i1 false)
  %red = extractvalue %struct.PortalSample %s, 2, 0
  %lit = fcmp oeq float %red, 1.0
  call void @p6_check(i1 %lit)
  ; Unit x may round to one. Neither its density nor the window vanishes.
  %grazing_z = fadd float 0.000030517578125, 0.0
  %w = insertvalue %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float %grazing_z, 2
  %q = call %struct.PortalSample @pbrt_portal_query(ptr @unit_portal, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %w, i1 false, i1 true)
  %pdf = extractvalue %struct.PortalSample %q, 1
  %pi = fadd float f0x40490FDB, 0.0
  %pi2 = fmul float %pi, %pi
  %scaled = fmul float %pdf, %pi2
  %unit = fmul float %scaled, %grazing_z
  %eps = call float @pbrt_gamma(i32 8)
  %density = call i1 @p6_near(float %unit, float 1.0, float %eps)
  call void @p6_check(i1 %density)
  %near_z = fsub float 1.0, %grazing_z
  %close = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 0.0 }, float %near_z, 2
  %r = call %struct.PortalSample @portal_round_trip(ptr @unit_portal, ptr @clipped_quad, %struct.Vec3f %close, %struct.Vec2f { float 0.5, float 0.5 }, i1 false)
  %lr = extractvalue %struct.PortalSample %r, 2, 0
  %visible = fcmp oeq float %lr, 1.0
  call void @p6_check(i1 %visible)
  %almost = call float @lml_next_float_down(float 1.0)
  %upper = insertvalue %struct.Vec2f { float 0.0, float 0.5 }, float %almost, 0
  call void @check_portal_corner(%struct.Vec2f zeroinitializer)
  call void @check_portal_corner(%struct.Vec2f { float 0.0, float 1.0 })
  call void @check_portal_corner(%struct.Vec2f { float 1.0, float 0.0 })
  call void @check_portal_corner(%struct.Vec2f { float 0.0, float 0.5 })
  call void @check_portal_corner(%struct.Vec2f %upper)
  call void @check_portal_columns(i32 11, i32 5, i1 true, i1 false)
  call void @check_portal_columns(i32 11, i32 9, i1 true, i1 false)
  call void @check_portal_columns(i32 23, i32 15, i1 true, i1 false)
  call void @check_portal_columns(i32 22, i32 13, i1 false, i1 false)
  call void @check_portal_columns(i32 23, i32 13, i1 false, i1 false)
  call void @check_portal_columns(i32 16, i32 1, i1 false, i1 true)
  call void @check_portal_columns(i32 16, i32 11, i1 false, i1 true)
  ret void
}

define internal void @check_grazing_portal() nounwind {
entry:
  %s = call %struct.PortalSample @pbrt_portal_query(ptr @unit_portal, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f {float f0x3F7FF980, float f0x3F31BD6E}, %struct.Vec3f zeroinitializer, i1 true, i1 true)
  %w = extractvalue %struct.PortalSample %s, 0
  %x = extractvalue %struct.Vec3f %w, 0
  %pdf = extractvalue %struct.PortalSample %s, 1
  %q = call %struct.PortalSample @pbrt_portal_query(ptr @unit_portal, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %w, i1 false, i1 true)
  %eval = extractvalue %struct.PortalSample %q, 1
  ; A component can round to one while the Jacobian is still positive.
  %dir_ok = fcmp oeq float %x, 1.0
  %ref_ok = fcmp oeq float %pdf, 218.3516845703125
  %consistent = fcmp oeq float %pdf, %eval
  call void @p6_check(i1 %dir_ok)
  call void @p6_check(i1 %ref_ok)
  call void @p6_check(i1 %consistent)
  ret void
}

declare float @pbrt_area_pdf(ptr, %struct.Vec2f) nounwind memory(read)
declare %struct.LightLiSample @pbrt_path_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>) nounwind
declare float @pbrt_path_area_pdf(ptr, ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f) nounwind memory(read)

; PFM stores the bottom row first. Averaging signed channels gives weights
; [1, 1], then [0, 2]. The independent light image is a single white texel.
; An asymmetric five-spoke fan with a noncyclic face order. Compare v4
; bits for the center, boundary and edge vertices from both refinements.
@t_loop_order = private unnamed_addr constant [24 x i8] c"phase6/loopsubdiv_order\00", align 1
@s_loop_order_file = private unnamed_addr constant [30 x i8] c"build/test_p6_loop_order.pbrt\00", align 1
@s_loop_order_scene = private unnamed_addr constant [223 x i8] c"WorldBegin\0AShape \22loopsubdiv\22 \22integer levels\22 2\0A    \22point3 P\22 [0.125 0 0.25  1.25 0 -0.375  0.5 1 0.625  -0.875 0.75 0.125  -0.5 -0.625 0.25  0.375 -0.875 0.375]\0A    \22integer indices\22 [3 4 0  0 2 3  1 2 0  4 5 0  0 5 1]\0A\00", align 1

define internal void @check_loop_component(ptr %data, i32 %vertex, i32 %axis, i32 %expected32, i64 %expected64) nounwind {
entry:
  %v = getelementptr %struct.Vec3f, ptr %data, i32 %vertex
  %component = getelementptr float, ptr %v, i32 %axis
  %end = getelementptr %struct.Vec3f, ptr null, i32 1
  %size = ptrtoint ptr %end to i64
  %single = icmp eq i64 %size, 12
  br i1 %single, label %fp32, label %fp64
fp32:
  %lo = load i32, ptr %component, align 4
  %ok32 = icmp eq i32 %lo, %expected32
  call void @p6_check(i1 %ok32)
  ret void
fp64:
  %hi = load i64, ptr %component, align 4
  %ok64 = icmp eq i64 %hi, %expected64
  call void @p6_check(i1 %ok64)
  ret void
}

define internal void @t_p6_loop_order() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_loop_order)
  %file = call i32 @test_write_scene(ptr @s_loop_order_file, ptr @s_loop_order_scene)
  %written = icmp ne i32 %file, 0
  call void @p6_check(i1 %written)
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @s_loop_order_file, ptr %sc)
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 10
  %count = load i32, ptr %count_p, align 4
  %one = icmp eq i32 %count, 1
  %parsed = icmp ne i32 %status, 0
  %ready = and i1 %one, %parsed
  call void @p6_check(i1 %ready)
  br i1 %ready, label %mesh, label %done
mesh:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 9
  %m = load ptr, ptr %mp, align 8
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %m, i32 0, i32 1
  %pp = getelementptr %struct.PbrtTriMesh, ptr %m, i32 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %m, i32 0, i32 3
  %nv = load i32, ptr %m, align 4
  %nt = load i32, ptr %ntp, align 4
  %p = load ptr, ptr %pp, align 8
  %n = load ptr, ptr %np, align 8
  %vertices = icmp eq i32 %nv, 51
  %faces = icmp eq i32 %nt, 80
  %has_p = icmp ne ptr %p, null
  %has_n = icmp ne ptr %n, null
  %sizes = and i1 %vertices, %faces
  %data = and i1 %has_p, %has_n
  %valid = and i1 %sizes, %data
  call void @p6_check(i1 %valid)
  br i1 %valid, label %verify, label %done
verify:
  call void @check_loop_component(ptr %p, i32 0, i32 1, i32 1020054732, i64 4582862980812216727)
  call void @check_loop_component(ptr %p, i32 1, i32 1, i32 1017957582, i64 4581737080905374108)
  call void @check_loop_component(ptr %p, i32 7, i32 1, i32 3194556689, i64 13820740361466815011)
  call void @check_loop_component(ptr %p, i32 17, i32 2, i32 1046765021, i64 4597202958063221692)
  call void @check_loop_component(ptr %n, i32 0, i32 0, i32 1041017575, i64 4594117321981512232)
  call void @check_loop_component(ptr %n, i32 6, i32 1, i32 1015455901, i64 4580394010875484597)
  call void @check_loop_component(ptr %n, i32 7, i32 0, i32 3145643385, i64 13794480004365859708)
  call void @check_loop_component(ptr %n, i32 17, i32 1, i32 3171534892, i64 13808380605168392077)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}

@t_patch_map = private unnamed_addr constant [26 x i8] c"phase6/patch_emission_map\00", align 1
@s_patch_file = private unnamed_addr constant [25 x i8] c"build/test_p6_patch.pbrt\00", align 1
@s_patch_image = private unnamed_addr constant [24 x i8] c"build/test_p6_patch.pfm\00", align 1
@s_patch_bytes = private unnamed_addr constant [60 x i8] c"PF\0A2 2\0A-1.0\0A\00\00@\C0\00\00@@\00\00@@\00\00\00\00\00\00\00\00\00\00@@\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\C0@\00\00\00\00", align 1
@s_patch_lamp = private unnamed_addr constant [29 x i8] c"build/test_p6_patch_lamp.pfm\00", align 1
@s_patch_white = private unnamed_addr constant [24 x i8] c"PF\0A1 1\0A-1.0\0A\00\00\80?\00\00\80?\00\00\80?", align 1
@s_patch_scene = private unnamed_addr constant [572 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22test_p6_patch_lamp.pfm\22\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 2 0 0 0 2 0 2 2 0 4 0 0 6 2 0] \22integer indices\22 [0 1 2 3 1 4 3 5] \22string emissionfilename\22 \22test_p6_patch.pfm\22\0ATranslate 10 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 2 0 0 0 2 0 2 2 0] \22point2 uv\22 [0 0 2 0 0 2 2 2] \22string emissionfilename\22 \22never_open.pfm\22\0ATranslate 10 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 2 0 0 0 2 0 2 2 0] \22string emissionfilename\22 \22\22\0AAttributeEnd\0A\00", align 1
@s_patch_missing = private unnamed_addr constant [181 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 2 0 0 0 2 0 2 2 0] \22string emissionfilename\22 \22test_p6_missing_map.pfm\22\0A\00", align 1
@s_patch_bad = private unnamed_addr constant [199 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0A  Shape \22bilinearmesh\22 \22point3 P\22 [0 0 0 2 0 0 0 2 0 2 2 0] \22point2 uv\22 [0 0 1 0] \22string emissionfilename\22 \22test_p6_patch.pfm\22\0A\00", align 1
@s_patch_corrupt = private unnamed_addr constant [10 x i8] c"not a PFM\00", align 1

; The square and trapezoid share a proposal but have different Jacobians.
define internal void @check_patch_light(ptr %light, float %x, float %jac) nounwind {
entry:
  %les = alloca %struct.LightLeSample, align 32
  %pp = alloca float, align 8
  %pd = alloca float, align 8
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %drawn = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f { float 0.5, float 0.75 }, %struct.Vec2f { float 0.5, float 0.5 }, float 0.0, <4 x float> %lams, ptr %les)
  %valid = icmp ne i32 %drawn, 0
  call void @p6_check(i1 %valid)
  br i1 %valid, label %check, label %done
check:
  %pointp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 1
  %dirp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 2
  %normalp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 3
  %pospdfp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 4
  %dirpdfp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 5
  %uvp = getelementptr %struct.LightLeSample, ptr %les, i32 0, i32 9
  %point = load %struct.Vec3f, ptr %pointp, align 4
  %dir = load %struct.Vec3f, ptr %dirp, align 4
  %normal = load %struct.Vec3f, ptr %normalp, align 4
  %pospdf = load float, ptr %pospdfp, align 4
  %dirpdf = load float, ptr %dirpdfp, align 4
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %px = extractvalue %struct.Vec3f %point, 0
  %py = extractvalue %struct.Vec3f %point, 1
  %right = fcmp oeq float %u, 0.75
  %top = fcmp oeq float %v, 0.75
  %x_ok = fcmp oeq float %px, %x
  %y_ok = fcmp oeq float %py, 1.5
  call void @p6_check(i1 %right)
  call void @p6_check(i1 %top)
  call void @p6_check(i1 %x_ok)
  call void @p6_check(i1 %y_ok)
  %expected = fdiv float 2.0, %jac
  %sample_ok = fcmp oeq float %pospdf, %expected
  call void @p6_check(i1 %sample_ok)
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %point, %struct.Vec3f %normal, %struct.Vec3f %dir, i32 1, ptr %pp, ptr %pd, %struct.Vec2f %uv)
  %reverse_pos = load float, ptr %pp, align 4
  %reverse_dir = load float, ptr %pd, align 4
  %pos_ok = fcmp oeq float %reverse_pos, %expected
  %dir_ok = fcmp oeq float %reverse_dir, %dirpdf
  %positive = fcmp ogt float %reverse_dir, 0.0
  call void @p6_check(i1 %pos_ok)
  call void @p6_check(i1 %dir_ok)
  call void @p6_check(i1 %positive)
  %eye = call %struct.Vec3f @pbrt_vec3_make(float %x, float 1.5, float 2.0)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %incident = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr null, %struct.Vec3f %eye, %struct.Vec3f %ns, %struct.Vec2f { float 0.5, float 0.75 }, float 0.0, <4 x float> %lams)
  %ix = extractvalue %struct.LightLiSample %incident, 3, 0
  %iy = extractvalue %struct.LightLiSample %incident, 3, 1
  %ipdf = extractvalue %struct.LightLiSample %incident, 2
  %ix_ok = fcmp oeq float %ix, %x
  %iy_ok = fcmp oeq float %iy, 1.5
  %solid_angle = fmul float %expected, 4.0
  %incident_ok = fcmp oeq float %ipdf, %solid_angle
  %reverse = call float @pbrt_path_area_pdf(ptr %light, ptr null, i32 0, %struct.Vec3f %eye, %struct.Vec3f %ns, %struct.Vec3f %point, %struct.Vec3f %normal, %struct.Vec3f %ns, %struct.Vec2f %uv)
  %reverse_ok = fcmp oeq float %reverse, %ipdf
  call void @p6_check(i1 %ix_ok)
  call void @p6_check(i1 %iy_ok)
  call void @p6_check(i1 %incident_ok)
  call void @p6_check(i1 %reverse_ok)
  br label %done
done:
  ret void
}

define internal %struct.Vec2f @patch_map_sample(ptr %ctx) nounwind memory(none) {
entry:
  ret %struct.Vec2f { float 0.5, float 0.75 }
}

; Connect an isotropic medium vertex to the first square at (0.75, 0.75).
; With a delta camera and one candidate, the only competing density is the
; phase function. The sampled cell gives 2 per steradian, not 1 at (0, 0).
define internal void @check_patch_connection(ptr %sc, ptr %light) nounwind {
entry:
  %cam = alloca [2 x %struct.BDPTVertex], align 32
  %le = alloca %struct.BDPTVertex, align 32
  %ls = alloca %struct.PbrtLightSampler, align 16
  %raster = alloca %struct.Vec2f, align 8
  %has_raster = alloca i32, align 4
  store [2 x %struct.BDPTVertex] zeroinitializer, ptr %cam, align 32
  store %struct.BDPTVertex zeroinitializer, ptr %le, align 32
  store %struct.PbrtLightSampler zeroinitializer, ptr %ls, align 16
  %count = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 1
  store i32 1, ptr %count, align 4
  %delta = getelementptr %struct.BDPTVertex, ptr %cam, i64 0, i32 1
  %camera_p = getelementptr %struct.BDPTVertex, ptr %cam, i64 0, i32 7
  %vertex = getelementptr %struct.BDPTVertex, ptr %cam, i64 1
  %beta = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 4
  %fwd = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 5
  %p = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 7
  %wo = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 9
  store i32 1, ptr %delta, align 4
  store %struct.Vec3f { float 1.5, float 1.5, float 3.0 }, ptr %camera_p, align 4
  store i32 3, ptr %vertex, align 4
  store <4 x float> splat (float 1.0), ptr %beta, align 16
  store float 1.0, ptr %fwd, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %wo, align 4
  %ref = call %struct.Vec3f @pbrt_vec3_make(float 1.5, float 1.5, float 2.0)
  store %struct.Vec3f %ref, ptr %p, align 4

  ; The cached hit lies in an empty cell. Wavefront must intersect the
  ; query ray again and use its UV, or return zero if it missed the patch.
  %si = alloca %struct.SurfaceInteraction, align 32
  %shape_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %shape = load ptr, ptr %shape_p, align 8
  %wi = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_shape_intersect(ptr %shape, i32 -1, %struct.Vec3f { float 0.5, float 1.5, float 2.0 }, %struct.Vec3f %wi, float 4.0, ptr %si)
  %cached = icmp ne i32 %hit, 0
  call void @p6_check(i1 %cached)
  %pdf = call float @pbrt_wavefront_area_pdf(ptr %light, ptr null, ptr %si, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec3f %ref, %struct.Vec3f %wi)
  %outside = call %struct.Vec3f @pbrt_vec3_make(float 2.5, float 1.5, float 2.0)
  %miss = call float @pbrt_wavefront_area_pdf(ptr %light, ptr null, ptr %si, %struct.Vec3f %outside, %struct.Vec3f zeroinitializer, %struct.Vec3f %outside, %struct.Vec3f %wi)
  %pdf_ok = fcmp oeq float %pdf, 2.0
  %miss_ok = fcmp oeq float %miss, 0.0
  call void @p6_check(i1 %pdf_ok)
  call void @p6_check(i1 %miss_ok)

  %u = call %struct.Vec2f @patch_map_sample(ptr null)
  %draw = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr null, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, float 0.5, <4 x float> splat (float 500.0))
  %radiance = extractvalue %struct.LightLiSample %draw, 0
  %L = extractelement <4 x float> %radiance, i32 0
  %actual = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %ls, <4 x float> splat (float 500.0), ptr %le, ptr %cam, i32 1, i32 2, ptr null, ptr @mis_unit_sample, ptr @patch_map_sample, ptr %raster, ptr %has_raster, i32 0)
  %value = extractelement <4 x float> %actual, i32 0
  %b = fdiv float 0.25, f0x40490FDB
  %numerator = fmul float %L, %b
  %denominator = fadd float %b, 2.0
  %expected = fdiv float %numerator, %denominator
  %positive = fcmp ogt float %expected, 0.0
  %eps = fmul float %expected, f0x36800000
  %equal = call i1 @p6_near(float %value, float %expected, float %eps)
  call void @p6_check(i1 %positive)
  call void @p6_check(i1 %equal)
  ret void
}

define internal void @t_p6_patch_map() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p6_begin(ptr @t_patch_map)
  %img = call i32 @pbrt_write_entire_file(ptr @s_patch_image, ptr @s_patch_bytes, i64 60)
  %white = call i32 @pbrt_write_entire_file(ptr @s_patch_lamp, ptr @s_patch_white, i64 24)
  %lamp_ok = icmp ne i32 %white, 0
  call void @p6_check(i1 %lamp_ok)
  %src = call i32 @test_write_scene(ptr @s_patch_file, ptr @s_patch_scene)
  %written = icmp ne i32 %img, 0
  %created = icmp ne i32 %src, 0
  call void @p6_check(i1 %written)
  call void @p6_check(i1 %created)
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @s_patch_file, ptr %sc)
  %np = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 30
  %nl = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 19
  %patches = load i32, ptr %np, align 4
  %lights = load i32, ptr %nl, align 4
  %n_ok = icmp eq i32 %patches, 4
  %l_ok = icmp eq i32 %lights, 4
  %status = icmp ne i32 %parsed, 0
  %counts = and i1 %n_ok, %l_ok
  %valid = and i1 %status, %counts
  call void @p6_check(i1 %valid)
  br i1 %valid, label %finalize, label %free
finalize:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %built, 0
  call void @p6_check(i1 %ready)
  br i1 %ready, label %check, label %free
check:
  %shapesp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 29
  %shapes = load ptr, ptr %shapesp, align 8
  %facep = getelementptr %struct.PbrtShape, ptr %shapes, i32 0, i32 2
  %face = load i32, ptr %facep, align 4
  %default_face = icmp eq i32 %face, 0
  call void @p6_check(i1 %default_face)
  %bp0 = getelementptr %struct.PbrtShape, ptr %shapes, i32 0, i32 8
  %data0 = load ptr, ptr %bp0, align 8
  %dp0 = getelementptr %struct.BilinearPatchData, ptr %data0, i32 0, i32 14
  %dist0 = load ptr, ptr %dp0, align 8
  %bp1 = getelementptr %struct.PbrtShape, ptr %shapes, i32 1, i32 8
  %data1 = load ptr, ptr %bp1, align 8
  %dp1 = getelementptr %struct.BilinearPatchData, ptr %data1, i32 0, i32 14
  %dist1 = load ptr, ptr %dp1, align 8
  %bp2 = getelementptr %struct.PbrtShape, ptr %shapes, i32 2, i32 8
  %data2 = load ptr, ptr %bp2, align 8
  %dp2 = getelementptr %struct.BilinearPatchData, ptr %data2, i32 0, i32 14
  %dist2 = load ptr, ptr %dp2, align 8
  %bp3 = getelementptr %struct.PbrtShape, ptr %shapes, i32 3, i32 8
  %data3 = load ptr, ptr %bp3, align 8
  %dp3 = getelementptr %struct.BilinearPatchData, ptr %data3, i32 0, i32 14
  %dist3 = load ptr, ptr %dp3, align 8
  %mapped = icmp ne ptr %dist0, null
  %shared = icmp eq ptr %dist0, %dist1
  %uvp = getelementptr %struct.BilinearPatchData, ptr %data2, i32 0, i32 13
  %uv = load i32, ptr %uvp, align 4
  %custom = icmp eq i32 %uv, 1
  %ignored = icmp eq ptr %dist2, null
  %empty = icmp eq ptr %dist3, null
  call void @p6_check(i1 %mapped)
  call void @p6_check(i1 %shared)
  call void @p6_check(i1 %custom)
  call void @p6_check(i1 %ignored)
  call void @p6_check(i1 %empty)
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 18
  %first = load ptr, ptr %lp, align 8
  %second = getelementptr %struct.PbrtLight, ptr %first, i32 1
  %auxp = getelementptr %struct.PbrtLight, ptr %first, i32 0, i32 11
  %aux = load ptr, ptr %auxp, align 8
  %textured = icmp ne ptr %aux, null
  call void @p6_check(i1 %textured)
  br i1 %textured, label %lamp, label %free
lamp:
  %width = load i32, ptr %aux, align 4
  %white_ok = icmp eq i32 %width, 1
  call void @p6_check(i1 %white_ok)
  %plain = getelementptr %struct.PbrtLight, ptr %first, i32 3
  %ordinary = call float @pbrt_area_pdf(ptr %plain, %struct.Vec2f { float 0.25, float 0.75 })
  %uniform = fcmp oeq float %ordinary, 0.25
  call void @p6_check(i1 %uniform)
  %dark = call float @pbrt_area_pdf(ptr %first, %struct.Vec2f { float 0.25, float 0.75 })
  %lower = call float @pbrt_area_pdf(ptr %first, %struct.Vec2f { float 0.25, float 0.25 })
  %dark_ok = fcmp oeq float %dark, 0.0
  %lower_ok = fcmp oeq float %lower, 0.25
  call void @p6_check(i1 %dark_ok)
  call void @p6_check(i1 %lower_ok)
  call void @check_patch_connection(ptr %sc, ptr %first)
  call void @check_patch_light(ptr %first, float 1.5, float 4.0)
  call void @check_patch_light(ptr %second, float 4.625, float 7.0)
  br label %free
free:
  call void @pbrt_scene_free(ptr %sc)
  ; Missing files and corrupt maps with discarded short UV arrays must fail.
  %absent = call i32 @test_write_scene(ptr @s_patch_file, ptr @s_patch_missing)
  %absent_ok = icmp ne i32 %absent, 0
  call void @p6_check(i1 %absent_ok)
  call void @pbrt_scene_init(ptr %sc)
  %read = call i32 @pbrt_parse_scene_file(ptr @s_patch_file, ptr %sc)
  %missing = icmp eq i32 %read, 0
  call void @p6_check(i1 %missing)
  call void @pbrt_scene_free(ptr %sc)
  %corrupt = call i32 @test_write_scene(ptr @s_patch_image, ptr @s_patch_corrupt)
  %invalid = call i32 @test_write_scene(ptr @s_patch_file, ptr @s_patch_bad)
  %corrupt_ok = icmp ne i32 %corrupt, 0
  %invalid_ok = icmp ne i32 %invalid, 0
  call void @p6_check(i1 %corrupt_ok)
  call void @p6_check(i1 %invalid_ok)
  call void @pbrt_scene_init(ptr %sc)
  %failed = call i32 @pbrt_parse_scene_file(ptr @s_patch_file, ptr %sc)
  %rejected = icmp eq i32 %failed, 0
  call void @p6_check(i1 %rejected)
  call void @pbrt_scene_free(ptr %sc)
  call void @p6_end()
  ret void
}
