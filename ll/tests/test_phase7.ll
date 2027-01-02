; tests/test_phase7.ll -- Phase 7 Integrator Unit, Convergence, Parity & Caustic Tests
; Covers all 7 remaining integrators:
;   AO, SimplePath, RandomWalk, LightPath, BDPT, MLT, SPPM

%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.VertexDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTVertex = type {
  i32, i32, float, float, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f,
  i32, i32, i32, i32, i32, i32, %struct.VertexDiffs,
  i32, i32, float
}

declare i1 @pbrt_bdpt_vertex_is_connectible(ptr, ptr, <4 x float>)
declare %struct.Vec3f @pbrt_bdpt_light_origin(ptr, ptr, <4 x float>)
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.Bucket = type { double, double, double }
%struct.GPixel = type { double, [3 x double], [13 x float], i64, [3 x float], [3 x float] }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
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
%struct.PbrtShape = type {
  i32, %struct.Transform, float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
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
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
%struct.MLTSampler = type {
  %struct.PbrtRNG, float, float, i32,
  ptr, i32, i32,
  i64, i32, i64,
  i32, i32
}

declare void @lml_test_record(ptr, i32)
declare i32 @lml_fs_remove(ptr)
declare i32 @lml_fs_mkdir_p(ptr, i32)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)

declare void @pbrt_colorspace_init_builtins()
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare void @pbrt_xform_identity(ptr)
declare i1 @pbrt_transforms_differ(ptr, ptr) nounwind memory(argmem: read)
declare void @pbrt_xform_look_at(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>)

declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)
declare %struct.Ray @pbrt_camera_generate_ray_pdf(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr, ptr)
declare i32 @pbrt_realistic_lens_load_mask(ptr, float, float, float, ptr)
declare void @pbrt_realistic_lens_release(i32)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)

declare i32 @test_write_scene(ptr, ptr)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_free(ptr)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_image_write(ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

; Reference PathIntegrator + Phase 7 Integrators
declare float @pbrt_render_path_film(ptr)
declare float @pbrt_wavefront_escaped_density(<4 x float>, <4 x float>, float, float)
declare float @pbrt_wavefront_area_pdf(ptr, ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare <4 x float> @pbrt_random_walk_unwind(ptr, i32, <4 x float>)
declare i32 @pbrt_wavefront_dimensions_per_bounce(ptr)
declare <4 x float> @pbrt_volume_survive_roulette(<4 x float>, <4 x float>, float, i1, float)
declare void @pbrt_wavefront_prepare_surface(ptr, %struct.Vec3f, i32)
declare %struct.Ray @pbrt_wavefront_shadow_continue(ptr, %struct.Vec3f, i32)
declare <4 x float> @pbrt_wavefront_shadow_weight(<4 x float>, <4 x float>, float, i1)
declare void @pbrt_render_wavefront_film(ptr)
declare float @pbrt_render_ao_film(ptr)
declare float @pbrt_render_simplepath_film(ptr)
declare float @pbrt_render_randomwalk_film(ptr)
declare float @pbrt_render_lightpath_film(ptr)
declare float @pbrt_render_bdpt_film(ptr)
declare float @pbrt_render_mlt_film(ptr)
declare float @pbrt_render_sppm_film(ptr)

declare i32 @pbrt_render_ao(ptr, ptr)
declare i32 @pbrt_render_simplepath(ptr, ptr)
declare i32 @pbrt_render_randomwalk(ptr, ptr)
declare i32 @pbrt_render_lightpath(ptr, ptr)
declare i32 @pbrt_render_bdpt(ptr, ptr)
declare i32 @pbrt_render_mlt(ptr, ptr)
declare i32 @pbrt_render_sppm(ptr, ptr)

; Phase 7 unit APIs
declare i32 @pbrt_mat_is_delta(ptr, i32)
declare float @pbrt_bdpt_camera_we(ptr, ptr, %struct.Vec3f, %struct.Vec3f, ptr)
declare void @pbrt_bdpt_camera_pdf_we(ptr, ptr, %struct.Vec3f, %struct.Vec3f, ptr, ptr)
declare i32 @pbrt_bdpt_camera_sample_wi(ptr, ptr, %struct.Vec3f, %struct.Vec2f, ptr)
declare i1 @pbrt_bdpt_direct_sample_valid(ptr, ptr, %struct.LightLiSample, %struct.Vec3f)
declare %struct.LightLiSample @pbrt_path_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>)
declare float @pbrt_path_area_pdf(ptr, ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr, %struct.Vec2f)
declare float @pbrt_mlt_erf_inv(float) nounwind memory(none)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
%struct.SimpleVolEvent = type { i32, %struct.Vec3f, %struct.Vec3f, <4 x float> }
declare %struct.SimpleVolEvent @pbrt_simplevol_track(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, i1, ptr, ptr, ptr)
declare void @pbrt_seed_medium_rng(ptr, float, float)
declare float @pbrt_rng_uniform_f32(ptr)
declare float @pbrt_sample_exponential(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
declare <4 x float> @pbrt_bdpt_transmittance(ptr, ptr, ptr, <4 x float>, ptr, ptr, i32)
declare i32 @pbrt_bdpt_gen_camera_subpath(ptr, %struct.Ray, ptr, ptr, ptr, ptr, i32, ptr, ptr, float, ptr, float)
declare void @pbrt_mlt_sampler_init(ptr, i64, i32, float, float, i32)
declare void @pbrt_mlt_sampler_free(ptr)
declare void @pbrt_mlt_sampler_start_iteration(ptr)
declare void @pbrt_mlt_sampler_accept(ptr)
declare void @pbrt_mlt_sampler_reject(ptr)
declare void @pbrt_mlt_sampler_start_stream(ptr, i32)
declare float @pbrt_mlt_sampler_get_1d(ptr)

@g_p7_name = internal global ptr null, align 8
@g_p7_ok = internal global i32 1, align 4

@n_p7_1 = private unnamed_addr constant [32 x i8] c"phase7/cam_we_light_le_mlt_unit\00", align 1
@n_p7_2 = private unnamed_addr constant [29 x i8] c"phase7/ao_unoccluded_and_box\00", align 1
@n_p7_3 = private unnamed_addr constant [32 x i8] c"phase7/cornell_simple_rw_lp_par\00", align 1
@n_p7_4 = private unnamed_addr constant [33 x i8] c"phase7/cornell_bdpt_mlt_sppm_par\00", align 1
@n_p7_5 = private unnamed_addr constant [33 x i8] c"phase7/specular_caustic_all4_par\00", align 1
@n_p7_6 = private unnamed_addr constant [30 x i8] c"phase7/infsky_and_empty_edges\00", align 1
@n_p7_7 = private unnamed_addr constant [32 x i8] c"phase7/crop_spot_distant_parity\00", align 1
@n_p7_8 = private unnamed_addr constant [32 x i8] c"phase7/mix_iface_mitchell_sppm4\00", align 1
@n_p7_9 = private unnamed_addr constant [29 x i8] c"phase7/proj_gonio_portal_dof\00", align 1
@n_p7_10 = private unnamed_addr constant [32 x i8] c"phase7/reg_path_wf_iface_shadow\00", align 1
@n_p7_11 = private unnamed_addr constant [34 x i8] c"phase7/reg_simplepath_iface_nodbl\00", align 1
@n_p7_wavefront = private unnamed_addr constant [30 x i8] c"phase7/wavefront_path_weights\00", align 1
@n_p7_masked = private unnamed_addr constant [34 x i8] c"phase7/realistic_masked_transport\00", align 1
@p7_lens_path = private unnamed_addr constant [20 x i8] c"build/p7_masked.dat\00", align 1
@p7_lens_text = private unnamed_addr constant [34 x i8] c"50 5 1.5 20\0A-50 2 1 20\0A0 45 0 16\0A\00", align 1
@p7_lens_mask = private unnamed_addr constant [7 x i8] c"square\00", align 1
@n_p7_reverse = private unnamed_addr constant [32 x i8] c"phase7/reverse_camera_densities\00", align 1
@n_p7_bounds = private unnamed_addr constant [33 x i8] c"phase7/perspective_sample_bounds\00", align 1
@n_p7_12 = private unnamed_addr constant [22 x i8] c"phase7/reg_ortho_bdpt\00", align 1
@n_p7_sppm_iso = private unnamed_addr constant [24 x i8] c"phase7/sppm_iso_scaling\00", align 1

@p_ao_plane = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_ll_p7_aoplane.pbrt\00", align 1
@p_ao_mix = private unnamed_addr constant [23 x i8] c"tests/data/ao-mix.pbrt\00"
@n_sppm_batches = private unnamed_addr constant [27 x i8] c"phase7/sppm_photon_batches\00"
@p_cornell = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_ll_p7_cornell.pbrt\00", align 1
@p_caustic = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_ll_p7_caustic.pbrt\00", align 1
@p_infsky = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_ll_p7_infsky.pbrt\00", align 1
@p_empty = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_ll_p7_empty.pbrt\00", align 1
@p_crop = private unnamed_addr constant [36 x i8] c"build/test_tmp/pbrt_ll_p7_crop.pbrt\00", align 1
@p_spot = private unnamed_addr constant [36 x i8] c"build/test_tmp/pbrt_ll_p7_spot.pbrt\00", align 1
@p_dist = private unnamed_addr constant [36 x i8] c"build/test_tmp/pbrt_ll_p7_dist.pbrt\00", align 1
@p_mixd = private unnamed_addr constant [36 x i8] c"build/test_tmp/pbrt_ll_p7_mixd.pbrt\00", align 1
@p_iface = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_ll_p7_iface.pbrt\00", align 1
@p_mitch = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_ll_p7_mitch.pbrt\00", align 1
@p_proj = private unnamed_addr constant [36 x i8] c"build/test_tmp/pbrt_ll_p7_proj.pbrt\00", align 1
@p_gonio = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_ll_p7_gonio.pbrt\00", align 1
@p_portal = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_ll_p7_portal.pbrt\00", align 1
@p_dof = private unnamed_addr constant [35 x i8] c"build/test_tmp/pbrt_ll_p7_dof.pbrt\00", align 1
@p_sp_iface = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_ll_p7_sp_iface.pbrt\00", align 1
@p_ortho = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_ll_p7_ortho.pbrt\00", align 1
@p_sppm_iso100 = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_ll_p7_iso100.pbrt\00", align 1
@p_sppm_iso500 = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_ll_p7_iso500.pbrt\00", align 1
@p_map_rg = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt_ll_p7_rg.pfm\00", align 1
@p_map_as = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt_ll_p7_as.pfm\00", align 1
@p_out_pfm = private unnamed_addr constant [34 x i8] c"build/test_tmp/pbrt_ll_p7_out.pfm\00", align 1

@s_ao_plane = private unnamed_addr constant [393 x i8] c"LookAt 0 0 3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22zsobol\22 \22integer pixelsamples\22 16\0AIntegrator \22ambientocclusion\22\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -4 -4 0  4 -4 0  4 4 0  -4 4 0 ]\0AAttributeEnd\0A\00", align 1
@s_cornell = private unnamed_addr constant [1439 x i8] c"LookAt 0 0 3.2  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 32\0AIntegrator \22path\22 \22integer maxdepth\22 5\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0AWorldBegin\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22rgb L\22 [ 12 12 12 ]\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0 0 0 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -0.5 0.99 -0.5  0.5 0.99 -0.5  0.5 0.99 0.5  -0.5 0.99 0.5 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.72 0.72 0.72 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.72 0.72 0.72 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 2 1 0 3 2 ] \22point3 P\22 [ -1 1 -1  1 1 -1  1 1 1  -1 1 1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.72 0.72 0.72 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.75 0.12 0.12 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 1  -1 -1 -1  -1 1 -1  -1 1 1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.12 0.75 0.12 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\0AAttributeEnd\0A\00", align 1
@s_caustic = private unnamed_addr constant [640 x i8] c"LookAt 0 1.4 2.4  0 -0.5 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 32\0AIntegrator \22bdpt\22 \22integer maxdepth\22 5\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 1.8 0 ] \22rgb I\22 [ 25 25 25 ]\0AAttributeBegin\0A  Material \22dielectric\22 \22float eta\22 1.5 \22float roughness\22 0\0A  Translate 0 0.1 0\0A  Shape \22sphere\22 \22float radius\22 0.55\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -0.6 -2  2 -0.6 -2  2 -0.6 2  -2 -0.6 2 ]\0AAttributeEnd\0A\00", align 1
@s_infsky = private unnamed_addr constant [466 x i8] c"LookAt 0 1.0 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 32\0AIntegrator \22path\22 \22integer maxdepth\22 3\0AFilm \22rgb\22 \22integer xresolution\22 12 \22integer yresolution\22 12\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [ 1 1 1 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.6 0.6 0.6 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\0AAttributeEnd\0A\00", align 1
@s_empty = private unnamed_addr constant [220 x i8] c"LookAt 0 0 3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22path\22 \22integer maxdepth\22 3\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0A\00", align 1
@s_crop = private unnamed_addr constant [524 x i8] c"LookAt 0 0 3.2  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16 \22float cropwindow\22 [ 0.25 0.75 0.25 0.75 ]\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 0.8 0.5 ] \22rgb I\22 [ 4 4 4 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\0AAttributeEnd\0A\00", align 1
@s_spot = private unnamed_addr constant [563 x i8] c"LookAt 0 1.2 2.8  0 -0.2 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 12 \22integer yresolution\22 12\0AWorldBegin\0ALightSource \22spot\22 \22point3 from\22 [ 0 2.0 0 ] \22point3 to\22 [ 0 -0.5 0 ] \22float coneangle\22 45 \22float conedeltaangle\22 10 \22rgb I\22 [ 8 8 8 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\0AAttributeEnd\0A\00", align 1
@s_dist = private unnamed_addr constant [520 x i8] c"LookAt 0 1.2 2.8  0 -0.2 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 12 \22integer yresolution\22 12\0AWorldBegin\0ALightSource \22distant\22 \22point3 from\22 [ 0.5 2.0 0.5 ] \22point3 to\22 [ 0 0 0 ] \22rgb L\22 [ 3 3 3 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\0AAttributeEnd\0A\00", align 1
@s_mixd = private unnamed_addr constant [980 x i8] c"LookAt 0 0 2.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 5\0AFilm \22rgb\22 \22integer xresolution\22 10 \22integer yresolution\22 10\0APixelFilter \22box\22 \22float xradius\22 0.5 \22float yradius\22 0.5\0AWorldBegin\0AMakeNamedMaterial \22md\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [ 0.5 0.2 0.2 ]\0AMakeNamedMaterial \22me\22 \22string type\22 \22dielectric\22 \22float eta\22 1.5 \22float roughness\22 0.3 \22bool remaproughness\22 false\0AAttributeBegin\0A  Material \22mix\22 \22string materials\22 [ \22md\22 \22me\22 ] \22float amount\22 0.5\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -5 -5 0  5 -5 0  5 5 0  -5 5 0 ]\0AAttributeEnd\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22rgb L\22 [ 10 10 10 ]\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0 0 0 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -4 -4 -2  4 -4 -2  4 4 -2  -4 4 -2 ]\0AAttributeEnd\0ALightSource \22point\22 \22point3 from\22 [ 0 1 1.5 ] \22rgb I\22 [ 12 12 12 ]\0A\00", align 1
@s_iface = private unnamed_addr constant [647 x i8] c"LookAt 0 0 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22independent\22 \22integer pixelsamples\22 32\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 0 1.8 ] \22rgb I\22 [ 6 6 6 ]\0AAttributeBegin\0A  Material \22interface\22\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 -3 0.8  3 -3 0.8  3 3 0.8  -3 3 0.8 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -4 -4 -0.5  4 -4 -0.5  4 4 -0.5  -4 4 -0.5 ]\0AAttributeEnd\0A\00", align 1
@s_mitch = private unnamed_addr constant [1367 x i8] c"LookAt 0 0 3.2  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 5\0AFilm \22rgb\22 \22integer xresolution\22 10 \22integer yresolution\22 10\0APixelFilter \22mitchell\22 \22float xradius\22 2.0 \22float yradius\22 2.0 \22float B\22 0.333333 \22float C\22 0.333333\0AWorldBegin\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 1 1  1 1 1  1 1 -1  -1 1 -1 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.1 0.1 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1 -1 1  -1 -1 -1  -1 1 -1  -1 1 1 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.1 0.7 0.1 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\0AAttributeEnd\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22rgb L\22 [ 15 15 15 ]\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0 0 0 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -0.35 0.99 -0.35  0.35 0.99 -0.35  0.35 0.99 0.35  -0.35 0.99 0.35 ]\0AAttributeEnd\0A\00", align 1
@s_proj = private unnamed_addr constant [588 x i8] c"LookAt 0 0 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 3\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0AWorldBegin\0AAttributeBegin\0A  Translate 0 0 1.5\0A  Rotate 180 0 1 0\0A  LightSource \22projection\22 \22string filename\22 \22pbrt_ll_p7_rg.pfm\22 \22float fov\22 60 \22float scale\22 2.0\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\0AAttributeEnd\0A\00", align 1
@s_gonio = private unnamed_addr constant [555 x i8] c"LookAt 0 0 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 3\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0AWorldBegin\0AAttributeBegin\0A  Translate 0 0 1.5\0A  LightSource \22goniometric\22 \22string filename\22 \22pbrt_ll_p7_as.pfm\22 \22rgb I\22 [ 2 2 2 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\0AAttributeEnd\0A\00", align 1
@s_portal = private unnamed_addr constant [565 x i8] c"LookAt 0 0.5 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 10 \22integer yresolution\22 10\0AWorldBegin\0ALightSource \22infinite\22 \22string filename\22 \22pbrt_ll_p7_rg.pfm\22 \22point3 portal\22 [ -1.0 -0.5 -2.0  1.0 -0.5 -2.0  1.0 1.5 -2.0  -1.0 1.5 -2.0 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\0AAttributeEnd\0A\00", align 1
@s_dof = private unnamed_addr constant [544 x i8] c"LookAt 0 0 3.0  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50 \22float lensradius\22 0.12 \22float focaldistance\22 2.5\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 10 \22integer yresolution\22 10\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0.5 1.0 1.5 ] \22rgb I\22 [ 8 8 8 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.75 0.75 0.75 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\0AAttributeEnd\0A\00", align 1
@s_sp_iface = private unnamed_addr constant [841 x i8] c"LookAt 0 0.5 3.0  0 -0.5 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22rgb L\22 [ 10 10 10 ]\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0 0 0 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -1.5 2.0 -1.5  1.5 2.0 -1.5  1.5 2.0 1.5  -1.5 2.0 1.5 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22interface\22\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 1.0 -3  3 1.0 -3  3 1.0 3  -3 1.0 3 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 2 1 0 3 2 ] \22point3 P\22 [ -3 -0.5 -3  3 -0.5 -3  3 -0.5 3  -3 -0.5 3 ]\0AAttributeEnd\0A\00", align 1
@s_ortho = private unnamed_addr constant [521 x i8] c"LookAt 0 0 3.0  0 0 0  0 1 0\0ACamera \22orthographic\22 \22float screenwindow\22 [ -1.5 1.5 -1.5 1.5 ]\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22path\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 10 \22integer yresolution\22 10\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 0.5 1.5 ] \22rgb I\22 [ 10 10 10 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.8 0.8 0.8 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\0AAttributeEnd\0A\00", align 1
@s_sppm_iso100 = private unnamed_addr constant [494 x i8] c"LookAt 0 0 3.2  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22sppm\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8 \22float iso\22 100\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 0.8 0.5 ] \22rgb I\22 [ 4 4 4 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\0AAttributeEnd\0A\00", align 1
@s_sppm_iso500 = private unnamed_addr constant [494 x i8] c"LookAt 0 0 3.2  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 50\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22sppm\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8 \22float iso\22 500\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 0.8 0.5 ] \22rgb I\22 [ 4 4 4 ]\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Shape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\0AAttributeEnd\0A\00", align 1

define internal void @p7_begin(ptr %name) nounwind {
entry:
  store ptr %name, ptr @g_p7_name, align 8
  store i32 1, ptr @g_p7_ok, align 4
  ret void
}

define internal void @p7_chk(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %bad
bad:
  store i32 0, ptr @g_p7_ok, align 4
  br label %ok
ok:
  ret void
}

define internal void @p7_end() nounwind {
entry:
  %n = load ptr, ptr @g_p7_name, align 8
  %ok = load i32, ptr @g_p7_ok, align 4
  call void @lml_test_record(ptr %n, i32 %ok)
  ret void
}

; Helper: compute mean RGB over rectangular region [x0, x1) x [y0, y1) and verify all finite
define internal %struct.Vec3f @img_region_mean(ptr %img, i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr %out_all_finite) nounwind {
entry:
  br label %yl
yl:
  %y = phi i32 [ %y0, %entry ], [ %y1_n, %yn ]
  %sr_y = phi float [ 0.0, %entry ], [ %sr_x, %yn ]
  %sg_y = phi float [ 0.0, %entry ], [ %sg_x, %yn ]
  %sb_y = phi float [ 0.0, %entry ], [ %sb_x, %yn ]
  %ok_y = phi i32 [ 1, %entry ], [ %ok_x, %yn ]
  %yd = icmp sge i32 %y, %y1
  br i1 %yd, label %done, label %xl
xl:
  %x = phi i32 [ %x0, %yl ], [ %x1_n, %xs ]
  %sr_x = phi float [ %sr_y, %yl ], [ %sr1, %xs ]
  %sg_x = phi float [ %sg_y, %yl ], [ %sg1, %xs ]
  %sb_x = phi float [ %sb_y, %yl ], [ %sb1, %xs ]
  %ok_x = phi i32 [ %ok_y, %yl ], [ %ok1, %xs ]
  %xd = icmp sge i32 %x, %x1
  br i1 %xd, label %yn, label %xs
xs:
  %r = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %g = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %b = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %fr = fsub float %r, %r
  %fg = fsub float %g, %g
  %fb = fsub float %b, %b
  %o0 = fcmp oeq float %fr, 0.0
  %o1 = fcmp oeq float %fg, 0.0
  %o2 = fcmp oeq float %fb, 0.0
  %o3 = fcmp oge float %r, f0xBD4CCCCD ; >= -0.05 (allows tiny out-of-gamut sRGB splat overshoot)
  %o4 = fcmp oge float %g, f0xBD4CCCCD
  %o5 = fcmp oge float %b, f0xBD4CCCCD
  %oa = and i1 %o0, %o1
  %ob = and i1 %o2, %o3
  %oc = and i1 %o4, %o5
  %oab = and i1 %oa, %ob
  %oall = and i1 %oab, %oc
  %oi = zext i1 %oall to i32
  %ok1 = and i32 %ok_x, %oi
  %sr1 = fadd float %sr_x, %r
  %sg1 = fadd float %sg_x, %g
  %sb1 = fadd float %sb_x, %b
  %x1_n = add i32 %x, 1
  br label %xl
yn:
  %y1_n = add i32 %y, 1
  br label %yl
done:
  store i32 %ok_y, ptr %out_all_finite, align 4
  %dx = sub i32 %x1, %x0
  %dy = sub i32 %y1, %y0
  %cnt = mul i32 %dx, %dy
  %cntf = sitofp i32 %cnt to float
  %mr = fdiv float %sr_y, %cntf
  %mg = fdiv float %sg_y, %cntf
  %mb = fdiv float %sb_y, %cntf
  %res = call %struct.Vec3f @pbrt_vec3_make(float %mr, float %mg, float %mb)
  ret %struct.Vec3f %res
}

define internal i1 @rel_close(float %val, float %ref, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %val, %ref
  %ad = call float @llvm.fabs.f32(float %d)
  %thr = fmul float %ref, %tol
  %ok = fcmp olt float %ad, %thr
  ret i1 %ok
}

; These fixtures dispatch directly after parsing a different integrator.
; Camera splats for MLT use the continuous sample bounds, selected by
; scene kind 8. Test switch indices are not scene kind values.
define internal i32 @p7_render_mlt(ptr %sc, ptr %output) nounwind {
entry:
  %kind = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %saved = load i32, ptr %kind, align 4
  store i32 8, ptr %kind, align 4
  %write = icmp ne ptr %output, null
  br i1 %write, label %file, label %film
file:
  %ok = call i32 @pbrt_render_mlt(ptr %sc, ptr %output)
  br label %restore
film:
  call float @pbrt_render_mlt_film(ptr %sc)
  br label %restore
restore:
  %status = phi i32 [ %ok, %file ], [ 1, %film ]
  store i32 %saved, ptr %kind, align 4
  ret i32 %status
}

; Render a scene file with integrator id (0=path,1=ao,2=simplepath,3=randomwalk,4=lightpath,5=bdpt,6=mlt,7=sppm)
; Overrides spp, extra_int, extra_float, and returns region mean RGB + left/right wall color check.
define internal %struct.Vec3f @run_scene_int(ptr %path, i32 %int_id, i32 %spp_ov, i32 %ei_ov, float %ef_ov, i32 %w, i32 %h, ptr %out_fin, ptr %out_left, ptr %out_right) nounwind {
entry:
  %rgb = call %struct.Vec3f @run_scene_seeded(ptr %path, i32 %int_id, i32 %spp_ov, i32 %ei_ov, float %ef_ov, i32 %w, i32 %h, ptr %out_fin, ptr %out_left, ptr %out_right, i32 -1)
  ret %struct.Vec3f %rgb
}

define internal %struct.Vec3f @run_scene_seeded(ptr %path, i32 %int_id, i32 %spp_ov, i32 %ei_ov, float %ef_ov, i32 %w, i32 %h, ptr %out_fin, ptr %out_left, ptr %out_right, i32 %seed_ov) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  %fin_l = alloca i32, align 4
  %fin_r = alloca i32, align 4

  call void @pbrt_scene_init(ptr %sc)
  %p_ok = call i32 @pbrt_parse_scene_file(ptr %path, ptr %sc)
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %scene_seed = load i32, ptr %sp, align 4
  %use_seed = icmp sge i32 %seed_ov, 0
  %seed = select i1 %use_seed, i32 %seed_ov, i32 %scene_seed
  store i32 %seed, ptr %sp, align 4
  %op = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 50
  %global = load i32, ptr %op, align 4
  %effective = select i1 %use_seed, i32 %seed_ov, i32 %global
  store i32 %effective, ptr %op, align 4
  %has_spp = icmp sgt i32 %spp_ov, 0
  br i1 %has_spp, label %set_spp, label %set_ex
set_spp:
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  store i32 %spp_ov, ptr %spp_p, align 4
  br label %set_ex
set_ex:
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  store i32 %ei_ov, ptr %ei_p, align 4
  store float %ef_ov, ptr %ef_p, align 4
  %f_ok = call i32 @pbrt_scene_finalize(ptr %sc)

  switch i32 %int_id, label %r_path [
    i32 0, label %r_path
    i32 1, label %r_ao
    i32 2, label %r_sp
    i32 3, label %r_rw
    i32 4, label %r_lp
    i32 5, label %r_bd
    i32 6, label %r_mlt
    i32 7, label %r_sppm
    i32 8, label %r_wf
  ]
r_path:
  %t0 = call float @pbrt_render_path_film(ptr %sc)
  br label %extract
r_ao:
  %t1 = call float @pbrt_render_ao_film(ptr %sc)
  br label %extract
r_sp:
  %t2 = call float @pbrt_render_simplepath_film(ptr %sc)
  br label %extract
r_rw:
  %t3 = call float @pbrt_render_randomwalk_film(ptr %sc)
  br label %extract
r_lp:
  %t4 = call float @pbrt_render_lightpath_film(ptr %sc)
  br label %extract
r_bd:
  %t5 = call float @pbrt_render_bdpt_film(ptr %sc)
  br label %extract
r_mlt:
  %t6 = call i32 @p7_render_mlt(ptr %sc, ptr null)
  br label %extract
r_sppm:
  %t7 = call float @pbrt_render_sppm_film(ptr %sc)
  br label %extract
r_wf:
  call void @pbrt_render_wavefront_film(ptr %sc)
  br label %extract

extract:
  %flm = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %iok = call i32 @pbrt_film_to_image(ptr %flm, float 1.0, ptr %img)
  %mean = call %struct.Vec3f @img_region_mean(ptr %img, i32 0, i32 0, i32 %w, i32 %h, ptr %out_fin)

  %want_lr = icmp ne ptr %out_left, null
  br i1 %want_lr, label %do_lr, label %cleanup
do_lr:
  ; Left strip [1, 4) x [5, 11) (world +X = green wall in left-handed LookAt)
  ; Right strip [12, 15) x [5, 11) (world -X = red wall in left-handed LookAt)
  %ml = call %struct.Vec3f @img_region_mean(ptr %img, i32 1, i32 5, i32 4, i32 11, ptr %fin_l)
  %mr = call %struct.Vec3f @img_region_mean(ptr %img, i32 12, i32 5, i32 15, i32 11, ptr %fin_r)
  store %struct.Vec3f %ml, ptr %out_left, align 4
  store %struct.Vec3f %mr, ptr %out_right, align 4
  br label %cleanup

cleanup:
  call void @lml_img_free(ptr %img)
  call void @pbrt_scene_free(ptr %sc)
  ret %struct.Vec3f %mean
}

; ============================================================================
; Test 1: Camera We/PDF_We/SampleWi, Light SampleLe/PDF_Le, MLTSampler Unit
; ============================================================================

@n_budget = private unnamed_addr constant [29 x i8] c"phase7/mlt_continuous_budget\00", align 1
@n_hero = private unnamed_addr constant [34 x i8] c"phase7/terminated_spectral_splats\00", align 1

declare i64 @pbrt_mlt_mutation_budget(float, i32, ptr)
declare i64 @pbrt_mlt_chain_mutations(i64, i64, i64)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_spectral_splat(ptr, i64, <4 x float>, %struct.SampledWavelengths, float)

@n_bootstrap_sum = private unnamed_addr constant [25 x i8] c"phase7/mlt_bootstrap_sum\00"
declare double @pbrt_mlt_bootstrap_sum(ptr, i64)

define internal void @test_p7_bootstrap_sum() nounwind {
entry:
  %weights = alloca [3 x float], align 8
  call void @p7_begin(ptr @n_bootstrap_sum)
  store [3 x float] [float 0.0, float -0.0, float 0.0], ptr %weights, align 8
  %zero = call double @pbrt_mlt_bootstrap_sum(ptr %weights, i64 3)
  %dark = fcmp oeq double %zero, 0.0
  call void @p7_chk(i1 %dark)
  store [3 x float] [float 0.0, float f0x0D800000, float 0.0], ptr %weights, align 8
  %tiny = call double @pbrt_mlt_bootstrap_sum(ptr %weights, i64 3)
  %nonzero = fcmp oeq double %tiny, f0x39B0000000000000
  call void @p7_chk(i1 %nonzero)
  store [3 x float] [float 16777216.0, float 0.0, float 1.0], ptr %weights, align 8
  %sum = call double @pbrt_mlt_bootstrap_sum(ptr %weights, i64 3)
  %exact = fcmp oeq double %sum, 16777217.0
  call void @p7_chk(i1 %exact)
  call void @p7_end()
  ret void
}

@n_path_capacity = private unnamed_addr constant [26 x i8] c"phase7/bdpt_path_capacity\00", align 1

declare { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr, i32)
declare void @lml_free(ptr)

; Each path reserves two endpoints in addition to maxDepth vertices.
define internal void @test_p7_path_capacity() nounwind {
entry:
  %local = alloca [128 x %struct.BDPTVertex], align 32
  call void @p7_begin(ptr @n_path_capacity)
  %min = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local, i32 -1)
  %min.cam = extractvalue { ptr, ptr, ptr } %min, 0
  %min.light = extractvalue { ptr, ptr, ptr } %min, 1
  %min.heap = extractvalue { ptr, ptr, ptr } %min, 2
  %min.expected = getelementptr %struct.BDPTVertex, ptr %min.cam, i64 2
  %min.a = icmp eq ptr %min.cam, %local
  %min.b = icmp eq ptr %min.light, %min.expected
  %min.c = icmp eq ptr %min.heap, null
  call void @p7_chk(i1 %min.a)
  call void @p7_chk(i1 %min.b)
  call void @p7_chk(i1 %min.c)
  call void @lml_free(ptr %min.heap)
  %full = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local, i32 62)
  %full.cam = extractvalue { ptr, ptr, ptr } %full, 0
  %full.light = extractvalue { ptr, ptr, ptr } %full, 1
  %full.heap = extractvalue { ptr, ptr, ptr } %full, 2
  %full.expected = getelementptr %struct.BDPTVertex, ptr %full.cam, i64 64
  %full.a = icmp eq ptr %full.cam, %local
  %full.b = icmp eq ptr %full.light, %full.expected
  %full.c = icmp eq ptr %full.heap, null
  call void @p7_chk(i1 %full.a)
  call void @p7_chk(i1 %full.b)
  call void @p7_chk(i1 %full.c)
  call void @lml_free(ptr %full.heap)
  %large = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local, i32 63)
  %large.cam = extractvalue { ptr, ptr, ptr } %large, 0
  %large.light = extractvalue { ptr, ptr, ptr } %large, 1
  %large.heap = extractvalue { ptr, ptr, ptr } %large, 2
  %large.expected = getelementptr %struct.BDPTVertex, ptr %large.cam, i64 65
  %large.a = icmp eq ptr %large.cam, %large.heap
  %large.b = icmp eq ptr %large.light, %large.expected
  %large.c = icmp ne ptr %large.heap, null
  call void @p7_chk(i1 %large.a)
  call void @p7_chk(i1 %large.b)
  call void @p7_chk(i1 %large.c)
  call void @lml_free(ptr %large.heap)
  call void @p7_end()
  ret void
}

define internal void @test_p7_budget() nounwind {
entry:
  %density = alloca float, align 4
  call void @p7_begin(ptr @n_budget)
  %total0 = call i64 @pbrt_mlt_mutation_budget(float 0.375, i32 1, ptr %density)
  %valid0 = icmp eq i64 %total0, 1
  call void @p7_chk(i1 %valid0)
  %ratio0 = load float, ptr %density, align 4
  %expected0 = fdiv float 1.0, 0.375
  %ok0 = fcmp oeq float %ratio0, %expected0
  call void @p7_chk(i1 %ok0)
  %total1 = call i64 @pbrt_mlt_mutation_budget(float 1.875, i32 1, ptr %density)
  %valid1 = icmp eq i64 %total1, 2
  call void @p7_chk(i1 %valid1)
  %ratio1 = load float, ptr %density, align 4
  %expected1 = fdiv float 2.0, 1.875
  %ok1 = fcmp oeq float %ratio1, %expected1
  call void @p7_chk(i1 %ok1)
  %total2 = call i64 @pbrt_mlt_mutation_budget(float 1.875, i32 8, ptr %density)
  %valid2 = icmp eq i64 %total2, 15
  call void @p7_chk(i1 %valid2)
  %ratio2 = load float, ptr %density, align 4
  %expected2 = fdiv float 15.0, 1.875
  %ok2 = fcmp oeq float %ratio2, %expected2
  call void @p7_chk(i1 %ok2)
  %total3 = call i64 @pbrt_mlt_mutation_budget(float 0.0, i32 1, ptr %density)
  %valid3 = icmp eq i64 %total3, 0
  call void @p7_chk(i1 %valid3)
  %total4 = call i64 @pbrt_mlt_mutation_budget(float f0x7F800000, i32 1, ptr %density)
  %valid4 = icmp eq i64 %total4, 0
  call void @p7_chk(i1 %valid4)
  %total5 = call i64 @pbrt_mlt_mutation_budget(float f0x7FC00000, i32 1, ptr %density)
  %valid5 = icmp eq i64 %total5, 0
  call void @p7_chk(i1 %valid5)
  %total6 = call i64 @pbrt_mlt_mutation_budget(float f0x5F000000, i32 1, ptr %density)
  %valid6 = icmp eq i64 %total6, 0
  call void @p7_chk(i1 %valid6)
  ; The full product of chain index and total would overflow i64.
  %count0 = call i64 @pbrt_mlt_chain_mutations(i64 9223372036854771712, i64 2147483647, i64 0)
  %split0 = icmp eq i64 %count0, 4294967297
  call void @p7_chk(i1 %split0)
  %count1 = call i64 @pbrt_mlt_chain_mutations(i64 9223372036854771712, i64 2147483647, i64 1073741823)
  %split1 = icmp eq i64 %count1, 4294967297
  call void @p7_chk(i1 %split1)
  %count2 = call i64 @pbrt_mlt_chain_mutations(i64 9223372036854771712, i64 2147483647, i64 2147483646)
  %split2 = icmp eq i64 %count2, 4294967298
  call void @p7_chk(i1 %split2)
  %count3 = call i64 @pbrt_mlt_chain_mutations(i64 2, i64 7, i64 3)
  %split3 = icmp eq i64 %count3, 1
  call void @p7_chk(i1 %split3)
  %count4 = call i64 @pbrt_mlt_chain_mutations(i64 2, i64 7, i64 4)
  %split4 = icmp eq i64 %count4, 0
  call void @p7_chk(i1 %split4)
  call void @p7_end()
  ret void
}

@n_final_surface = private unnamed_addr constant [32 x i8] c"phase7/final_surface_dispersion\00", align 1
declare i1 @pbrt_path_prepare_surface(ptr, ptr, i1, i1)

define internal void @test_p7_final_surface() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 8
  %swl = alloca %struct.SampledWavelengths, align 32
  call void @p7_begin(ptr @n_final_surface)
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 8
  store i32 2, ptr %mat, align 4
  %flags = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %pdf = getelementptr %struct.SampledWavelengths, ptr %swl, i64 0, i32 1
  %all = freeze <4 x float> <float 0.5, float 0.25, float 0.125, float 0.0625>
  %hero = freeze <4 x float> <float 0.125, float 0.0, float 0.0, float 0.0>
  ; A depth-limited dielectric still selects a single wavelength. Neither
  ; another hit nor a GBuffer capture may divide its probability twice.
  store i32 257, ptr %flags, align 4
  store <4 x float> %all, ptr %pdf, align 16
  %last = call i1 @pbrt_path_prepare_surface(ptr %mat, ptr %swl, i1 true, i1 false)
  %stopped = xor i1 %last, true
  call void @p7_chk(i1 %stopped)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  %capture = call i1 @pbrt_path_prepare_surface(ptr %mat, ptr %swl, i1 true, i1 true)
  call void @p7_chk(i1 %capture)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  store <4 x float> %all, ptr %pdf, align 16
  %next = call i1 @pbrt_path_prepare_surface(ptr %mat, ptr %swl, i1 false, i1 false)
  call void @p7_chk(i1 %next)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  ; Roughness remapping alone does not indicate dispersion.
  store i32 1, ptr %flags, align 4
  store <4 x float> %all, ptr %pdf, align 16
  %plain = call i1 @pbrt_path_prepare_surface(ptr %mat, ptr %swl, i1 true, i1 false)
  %plain_stop = xor i1 %plain, true
  call void @p7_chk(i1 %plain_stop)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %all)
  call void @p7_end()
  ret void
}

define internal void @check_wavelength_lanes(ptr %lanes, <4 x float> %expected) nounwind {
entry:
  %actual = load <4 x float>, ptr %lanes, align 16
  %equal = fcmp oeq <4 x float> %actual, %expected
  %mask = bitcast <4 x i1> %equal to i4
  %ok = icmp eq i4 %mask, -1
  call void @p7_chk(i1 %ok)
  ret void
}

define internal void @test_p7_hero() nounwind {
entry:
  %film = alloca %struct.PbrtFilm, align 8
  %bucket = alloca [3 x double], align 8
  call void @p7_begin(ptr @n_hero)
  store %struct.PbrtFilm zeroinitializer, ptr %film, align 8
  store [3 x double] zeroinitializer, ptr %bucket, align 8
  store i32 1, ptr %film, align 4
  %height = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %limit = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %flags = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %opts = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %aux = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  store i32 1, ptr %height, align 4
  store float 4.0, ptr %limit, align 4
  store i32 2, ptr %flags, align 4
  store %struct.FilmOptions { float 0.0, ptr null, i32 1, float 400.0, float 700.0 }, ptr %opts, align 8
  store ptr %bucket, ptr %aux, align 8
  %sw = insertvalue %struct.SampledWavelengths { <4 x float> <float 500.0, float 525.0, float 550.0, float 575.0>, <4 x float> zeroinitializer }, <4 x float> <float 0.25, float 0.0, float 0.0, float 0.0>, 1
  %L = insertelement <4 x float> splat (float 1024.0), float 2.0, i32 0
  call void @pbrt_spectral_sample(ptr %film, i32 0, i32 0, <4 x float> %L, %struct.SampledWavelengths %sw, float 1.0)
  call void @pbrt_spectral_splat(ptr %film, i64 0, <4 x float> %L, %struct.SampledWavelengths %sw, float 1.0)
  %sum = load double, ptr %bucket, align 8
  %active = fcmp ogt double %sum, 854.0
  call void @p7_chk(i1 %active)
  %sp = getelementptr [3 x double], ptr %bucket, i64 0, i64 2
  %splat = load double, ptr %sp, align 8
  %ok = fcmp oeq double %splat, 2.0
  call void @p7_chk(i1 %ok)
  %big = insertelement <4 x float> %L, float 8.0, i32 0
  call void @pbrt_spectral_splat(ptr %film, i64 0, <4 x float> %big, %struct.SampledWavelengths %sw, float 1.0)
  %after = load double, ptr %sp, align 8
  %clamped = fcmp oeq double %after, 6.0
  call void @p7_chk(i1 %clamped)
  ; With all four wavelengths active, 1024 still sets the clamp scale.
  store [3 x double] zeroinitializer, ptr %bucket, align 8
  %full = insertvalue %struct.SampledWavelengths %sw, <4 x float> splat (float 0.25), 1
  call void @pbrt_spectral_sample(ptr %film, i32 0, i32 0, <4 x float> %L, %struct.SampledWavelengths %full, float 1.0)
  call void @pbrt_spectral_splat(ptr %film, i64 0, <4 x float> %L, %struct.SampledWavelengths %full, float 1.0)
  %full_splat = load double, ptr %sp, align 8
  %expected = fcmp oeq double %full_splat, 12.0078125
  call void @p7_chk(i1 %expected)
  %full_sum = load double, ptr %bucket, align 8
  %lo = fcmp ogt double %full_sum, 1283.0
  %hi = fcmp olt double %full_sum, 1284.0
  %full_clamp = and i1 %lo, %hi
  call void @p7_chk(i1 %full_clamp)
  call void @p7_end()
  ret void
}

; BDPT can query directions on either side of the emitter, including grazing rays.
define internal void @check_area_emission_pdf(ptr %lt, i32 %flags, %struct.Vec3f %w, float %expected) nounwind {
entry:
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %flags_p = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 9
  store i32 %flags, ptr %flags_p, align 4
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %w, i32 1, ptr %pp, ptr %pd, %struct.Vec2f zeroinitializer)
  %pos = load float, ptr %pp, align 4
  %dir = load float, ptr %pd, align 4
  %pos_ok = fcmp oeq float %pos, 0.25
  %dir_ok = fcmp oeq float %dir, %expected
  call void @p7_chk(i1 %pos_ok)
  call void @p7_chk(i1 %dir_ok)
  ret void
}

define internal void @check_light_radius(ptr %lt, i32 %exponent) nounwind {
entry:
  %d = call float @pbrt_cpu_ldexpf(float 1.0, i32 %exponent)
  %x = fmul float 3.0, %d
  %y = fmul float 4.0, %d
  %lo_x = fneg float %x
  %lo_y = fneg float %y
  %lo = call %struct.Vec3f @pbrt_vec3_make(float %lo_x, float %lo_y, float 0.0)
  %hi = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 0.0)
  %b0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %lo, 0
  %b = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %hi, 1
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f %b)
  %p = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 6
  %r = load float, ptr %p, align 4
  %expected = fmul float 5.0, %d
  %same = fcmp oeq float %r, %expected
  call void @p7_chk(i1 %same)
  ret void
}

; Single segments without connecting to film. Both absorbing intervals
; have length five, one starting beyond an interface.
@p7_medium_name = private unnamed_addr constant [28 x i8] c"phase7/bdpt_medium_tracking\00", align 1
@p7_medium_file = private unnamed_addr constant [28 x i8] c"tests/data/bdpt-medium.pbrt\00", align 1
; Check delta tracking without rendering. Only the first four random draws belong
; to the path sampler. Phase sampling continues on the medium RNG after its first
; distance update, even if the underlying medium is homogeneous.
define internal void @check_simplevol_tracking(ptr %sc, ptr %samp, <4 x float> %lams) nounwind {
entry:
  %last = alloca i32, align 4
  %rng = alloca %struct.PbrtRNG, align 8
  %wi = alloca %struct.Vec3f, align 8
  store i32 -1, ptr %last, align 4
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %wo = call %struct.Vec3f @pbrt_vec3_make(float -0.0, float -0.0, float -1.0)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  %a = call float @pbrt_sampler_get_1d(ptr %samp)
  %b = call float @pbrt_sampler_get_1d(ptr %samp)
  %u = call float @pbrt_sampler_get_1d(ptr %samp)
  %mode = call float @pbrt_sampler_get_1d(ptr %samp)
  %next = call float @pbrt_sampler_get_1d(ptr %samp)
  %t = call float @pbrt_sample_exponential(float %u, float 0.25)
  call void @pbrt_seed_medium_rng(ptr %rng, float %a, float %b)
  %skip = call float @pbrt_rng_uniform_f32(ptr %rng)
  %x = call float @pbrt_rng_uniform_f32(ptr %rng)
  %y = call float @pbrt_rng_uniform_f32(ptr %rng)
  %uv0 = insertvalue %struct.Vec2f poison, float %x, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %y, 1
  %pdf = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 0.25, %struct.Vec2f %uv, ptr %wi)
  %ref = load %struct.Vec3f, ptr %wi, align 4
  %ref_x = extractvalue %struct.Vec3f %ref, 0
  %ref_z = extractvalue %struct.Vec3f %ref, 2
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  %hit = call %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 1, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float f0x7F800000, <4 x float> %lams, ptr %samp, i1 true, ptr null, ptr null, ptr %last)
  %status = extractvalue %struct.SimpleVolEvent %hit, 0
  %scattered = icmp eq i32 %status, 1
  call void @p7_chk(i1 %scattered)
  %z = extractvalue %struct.SimpleVolEvent %hit, 1, 2
  %at_t = fcmp oeq float %z, %t
  call void @p7_chk(i1 %at_t)
  %wi_x = extractvalue %struct.SimpleVolEvent %hit, 2, 0
  %wi_z = extractvalue %struct.SimpleVolEvent %hit, 2, 2
  %x_ok = fcmp oeq float %wi_x, %ref_x
  %z_ok = fcmp oeq float %wi_z, %ref_z
  %phase = and i1 %x_ok, %z_ok
  call void @p7_chk(i1 %phase)
  %after = call float @pbrt_sampler_get_1d(ptr %samp)
  %consumed = fcmp oeq float %after, %next
  call void @p7_chk(i1 %consumed)
  ; The surface wins a tie with the sampled distance.
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  %tie = call %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 1, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float %t, <4 x float> %lams, ptr %samp, i1 true, ptr null, ptr null, ptr %last)
  %tie_mode = extractvalue %struct.SimpleVolEvent %tie, 0
  %passed = icmp eq i32 %tie_mode, 0
  call void @p7_chk(i1 %passed)
  %stop = call %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 1, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float f0x7F800000, <4 x float> %lams, ptr %samp, i1 false, ptr null, ptr null, ptr %last)
  %stop_mode = extractvalue %struct.SimpleVolEvent %stop, 0
  %limited = icmp eq i32 %stop_mode, 2
  call void @p7_chk(i1 %limited)
  %abs = call %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float f0x7F800000, <4 x float> %lams, ptr %samp, i1 true, ptr null, ptr null, ptr %last)
  %abs_mode = extractvalue %struct.SimpleVolEvent %abs, 0
  %absorbed = icmp eq i32 %abs_mode, 2
  call void @p7_chk(i1 %absorbed)
  ret void
}

@n_portal_scatter = private unnamed_addr constant [28 x i8] c"phase7/portal_first_scatter\00"
@scatter_case_0 = private unnamed_addr constant [299 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [1 1 1] \22point3 portal\22 [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\0AAttributeBegin\0AMaterial \22diffuse\22\0AShape \22disk\22 \22float height\22 2 \22float radius\22 4\0AAttributeEnd\0AMaterial \22diffuse\22\0AShape \22disk\22 \22float radius\22 4\0A\00"
@scatter_case_1 = private unnamed_addr constant [301 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [1 1 1] \22point3 portal\22 [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\0AAttributeBegin\0AMaterial \22interface\22\0AShape \22disk\22 \22float height\22 2 \22float radius\22 4\0AAttributeEnd\0AMaterial \22diffuse\22\0AShape \22disk\22 \22float radius\22 4\0A\00"
@scatter_case_2 = private unnamed_addr constant [442 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22spectrum sigma_a\22 [360 0 830 0] \22spectrum sigma_s\22 [360 4 830 4]\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [1 1 1] \22point3 portal\22 [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\0AAttributeBegin\0AMaterial \22interface\22\0AMediumInterface \22fog\22 \22\22\0AShape \22disk\22 \22float height\22 2 \22float radius\22 4\0AAttributeEnd\0AMaterial \22diffuse\22\0AShape \22disk\22 \22float radius\22 4\0A\00"
@scatter_case_3 = private unnamed_addr constant [442 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22spectrum sigma_a\22 [360 0 830 0] \22spectrum sigma_s\22 [360 4 830 4]\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [1 1 1] \22point3 portal\22 [-1 -1 3 -1 1 3 1 1 3 1 -1 3]\0AAttributeBegin\0AMaterial \22interface\22\0AMediumInterface \22fog\22 \22\22\0AShape \22disk\22 \22float height\22 2 \22float radius\22 4\0AAttributeEnd\0AMaterial \22diffuse\22\0AShape \22disk\22 \22float radius\22 4\0A\00"

declare i32 @pbrt_bdpt_gen_light_subpath(ptr, ptr, ptr, ptr, ptr, ptr, i32, ptr, ptr, float, float)
define internal float @portal_center_1d(ptr %ctx) nounwind {
entry:
  %old = load i32, ptr %ctx, align 4
  %new = add i32 %old, 1
  store i32 %new, ptr %ctx, align 4
  ret float 0.5
}

define internal %struct.Vec2f @portal_center_2d(ptr %ctx) nounwind {
entry:
  %old = load i32, ptr %ctx, align 4
  %new = add i32 %old, 2
  store i32 %new, ptr %ctx, align 4
  ret %struct.Vec2f { float 0.5, float 0.5 }
}

; Trace just one axial light subpath, stopping after the first scatter.
define internal void @check_portal_scatter(ptr %text, float %plane, i32 %expected, i32 %kind, i1 %surface) nounwind {
entry:
  %packet = alloca %struct.SampledWavelengths, align 16
  %dims = alloca i32, align 4
  %sc = alloca %struct.PbrtScene, align 32
  %path = alloca [2 x %struct.BDPTVertex], align 32
  %loaded = call i1 @p7_parse_scene(ptr %sc, ptr %text, i32 0)
  br i1 %loaded, label %finish, label %done
finish:
  %status = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %status, 0
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %trace, label %done
trace:
  %ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  store [2 x %struct.BDPTVertex] zeroinitializer, ptr %path, align 32
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  store %struct.SampledWavelengths %swl, ptr %packet, align 16
  store i32 0, ptr %dims, align 4
  %n = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %ls, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr null, float 1.0, float 0.0)
  %count_ok = icmp eq i32 %n, %expected
  call void @p7_chk(i1 %count_ok)
  %index = sub i32 %expected, 1
  %last = getelementptr %struct.BDPTVertex, ptr %path, i32 %index
  %actual = load i32, ptr %last, align 4
  %matches = icmp eq i32 %kind, %actual
  call void @p7_chk(i1 %matches)
  br i1 %surface, label %force, label %check_point
force:
  ; GetBSDF consumes three dimensions before any portal rejection, so
  ; the independent s=1 draw must start at the same dimension.
  %normal_dims = load i32, ptr %dims, align 4
  %five = icmp eq i32 %normal_dims, 5
  call void @p7_chk(i1 %five)
  %flags = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %old = load i32, ptr %flags, align 4
  %enabled = or i32 %old, 8
  store i32 %enabled, ptr %flags, align 4
  store i32 0, ptr %dims, align 4
  %forced = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %ls, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr null, float 1.0, float 0.0)
  %same = icmp eq i32 %forced, %expected
  %forced_dims = load i32, ptr %dims, align 4
  %eight = icmp eq i32 %forced_dims, 8
  call void @p7_chk(i1 %same)
  call void @p7_chk(i1 %eight)
  br label %check_point
check_point:
  %has_point = icmp eq i32 %expected, 2
  br i1 %has_point, label %point, label %done
point:
  %pz = getelementptr %struct.BDPTVertex, ptr %last, i64 0, i32 7, i32 2
  %z = load float, ptr %pz, align 4
  %behind = fcmp olt float %z, %plane
  call void @p7_chk(i1 %behind)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_portal_scatter() nounwind {
entry:
  call void @p7_begin(ptr @n_portal_scatter)
  call void @pbrt_colorspace_init_builtins()
  ; The top disk is at z=2. A null boundary passes through, but a
  ; diffuse surface or an actual fog scatter must be behind the portal.
  call void @check_portal_scatter(ptr @scatter_case_0, float 1.0, i32 1, i32 1, i1 true)
  call void @check_portal_scatter(ptr @scatter_case_1, float 1.0, i32 2, i32 2, i1 true)
  call void @check_portal_scatter(ptr @scatter_case_2, float 1.0, i32 1, i32 1, i1 false)
  call void @check_portal_scatter(ptr @scatter_case_3, float 3.0, i32 2, i32 3, i1 false)
  call void @p7_end()
  ret void
}

declare <4 x float> @pbrt_bdpt_li(ptr, ptr, %struct.Ray, ptr, ptr)
@p7_dispersion_name = private unnamed_addr constant [23 x i8] c"phase7/bdpt_dispersion\00", align 1
@p7_dispersion_file = private unnamed_addr constant [32 x i8] c"tests/data/bdpt-dispersion.pbrt\00", align 1

define internal void @test_p7_bdpt_dispersion() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %samp = alloca %struct.PbrtSampler, align 32
  %path = alloca [2 x %struct.BDPTVertex], align 32
  %packet = alloca %struct.SampledWavelengths, align 32
  %dims = alloca i32, align 4
  call void @p7_begin(ptr @p7_dispersion_name)
  call void @pbrt_colorspace_init_builtins()
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p7_dispersion_file, ptr %sc)
  %loaded = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %finalize, label %done
finalize:
  %status = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %status, 0
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %trace, label %done
trace:
  %ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %pdf = getelementptr %struct.SampledWavelengths, ptr %packet, i64 0, i32 1
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %all = extractvalue %struct.SampledWavelengths %swl, 1
  %first = extractelement <4 x float> %all, i32 0
  %quarter = fmul float %first, 0.25
  %hero = insertelement <4 x float> zeroinitializer, float %quarter, i32 0
  %dir = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %r = insertvalue %struct.Ray zeroinitializer, %struct.Vec3f %dir, 1
  %ray = insertvalue %struct.Ray %r, i32 -1, 3
  store [2 x %struct.BDPTVertex] zeroinitializer, ptr %path, align 32
  store i32 0, ptr %dims, align 4
  ; Generic callbacks follow the same walk as MLT. Sampling only the
  ; endpoint leaves the PDF alone. A terminal glass vertex selects it.
  store %struct.SampledWavelengths %swl, ptr %packet, align 32
  %one = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %ls, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 1, ptr %path, ptr null, float 1.0, float 0.0)
  %one_ok = icmp eq i32 %one, 1
  call void @p7_chk(i1 %one_ok)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %all)
  %two = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %ls, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr null, float 1.0, float 0.0)
  %two_ok = icmp eq i32 %two, 2
  call void @p7_chk(i1 %two_ok)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  ; A fresh sample starts with all wavelengths. Hitting the glass from
  ; both sides may divide the first density by four only once.
  store %struct.SampledWavelengths %swl, ptr %packet, align 32
  %eye = call i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr null, float 1.0, ptr null, float 1.0)
  %eye_ok = icmp eq i32 %eye, 2
  call void @p7_chk(i1 %eye_ok)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  %light = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %ls, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr null, float 1.0, float 0.0)
  %both_ok = icmp eq i32 %light, 2
  call void @p7_chk(i1 %both_ok)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  ; Exercise the direct BDPT sampler at maxdepth zero.
  call void @pbrt_sampler_init(ptr %samp, i32 1, i32 1, i32 11)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  store %struct.SampledWavelengths %swl, ptr %packet, align 32
  call <4 x float> @pbrt_bdpt_li(ptr %sc, ptr %ls, %struct.Ray %ray, ptr %packet, ptr %samp)
  call void @check_wavelength_lanes(ptr %pdf, <4 x float> %hero)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  call void @check_wavelength_lanes(ptr %packet, <4 x float> %lams)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @test_p7_medium() nounwind {
entry:
  %packet = alloca %struct.SampledWavelengths, align 16
  %sc = alloca %struct.PbrtScene, align 32
  %samp = alloca %struct.PbrtSampler, align 32
  %ms = alloca %struct.MLTSampler, align 8
  %path = alloca [2 x %struct.BDPTVertex], align 32
  %next = getelementptr %struct.BDPTVertex, ptr %path, i64 1
  call void @p7_begin(ptr @p7_medium_name)
  call void @pbrt_colorspace_init_builtins()
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p7_medium_file, ptr %sc)
  %loaded = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %finalize, label %exit
finalize:
  %status = call i32 @pbrt_scene_finalize(ptr %sc)
  %ok = icmp ne i32 %status, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %n = load i32, ptr %np, align 4
  %two = icmp eq i32 %n, 2
  %ready = and i1 %ok, %two
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %setup, label %exit
setup:
  %endp = getelementptr %struct.BDPTVertex, ptr null, i64 2
  %size = ptrtoint ptr %endp to i64
  call void @llvm.memset.p0.i64(ptr %path, i8 0, i64 %size, i1 false)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  store %struct.SampledWavelengths %swl, ptr %packet, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  call void @pbrt_sampler_init(ptr %samp, i32 1, i32 4096, i32 11)
  call void @check_simplevol_tracking(ptr %sc, ptr %samp, <4 x float> %lams)
  call void @check_simplevol_surface(<4 x float> %lams)
  %above = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 7.0)
  %below = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float -4.0)
  %inside = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 21
  %outside = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 22
  %target = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  store i32 -1, ptr %inside, align 4
  store i32 -1, ptr %outside, align 4
  store %struct.Vec3f %below, ptr %target, align 4
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 42, i32 11, float f0x3C23D70A, float f0x3E99999A, i32 3)
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 2)
  %ms_idx = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 11
  %clear = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %path, ptr %next, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, i32 0)
  %clear_x = extractelement <4 x float> %clear, i32 0
  %vis = fcmp oeq float %clear_x, 1.0
  call void @p7_chk(i1 %vis)
  %d0 = load i32, ptr %ms_idx, align 4
  %unchanged = icmp eq i32 %d0, 0
  call void @p7_chk(i1 %unchanged)
  store %struct.Vec3f %above, ptr %target, align 4
  %shadow = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %path, ptr %next, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, i32 1)
  %d1 = load i32, ptr %ms_idx, align 4
  %one_rng = icmp eq i32 %d1, 2
  call void @p7_chk(i1 %one_rng)
  call void @pbrt_mlt_sampler_free(ptr %ms)
  br label %loop
loop:
  %i = phi i32 [ 0, %setup ], [ %i1, %loop ]
  %whole = phi i32 [ 0, %setup ], [ %whole1, %loop ]
  %split = phi i32 [ 0, %setup ], [ %split1, %loop ]
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 %i, i32 0)
  store i32 0, ptr %inside, align 4
  store %struct.Vec3f %below, ptr %target, align 4
  %direct = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %path, ptr %next, <4 x float> %lams, ptr %samp, ptr @pbrt_sampler_get_1d, i32 0)
  %direct_x = extractelement <4 x float> %direct, i32 0
  %dpass = fcmp oeq float %direct_x, 1.0
  %dcount = zext i1 %dpass to i32
  %whole1 = add i32 %whole, %dcount
  store i32 -1, ptr %inside, align 4
  store %struct.Vec3f %above, ptr %target, align 4
  %boundary = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %path, ptr %next, <4 x float> %lams, ptr %samp, ptr @pbrt_sampler_get_1d, i32 1)
  %boundary_x = extractelement <4 x float> %boundary, i32 0
  %bpass = fcmp oeq float %boundary_x, 1.0
  %bcount = zext i1 %bpass to i32
  %split1 = add i32 %split, %bcount
  %i1 = add i32 %i, 1
  %again = icmp slt i32 %i1, 4096
  br i1 %again, label %loop, label %check
check:
  ; v4 independent sampler with seed 11. The second connection takes
  ; dimensions 2 and 3. Both estimates approach exp(-1).
  %whole_ok = icmp eq i32 %whole1, 1528
  call void @p7_chk(i1 %whole_ok)
  %split_ok = icmp eq i32 %split1, 1499
  call void @p7_chk(i1 %split_ok)

  ; A purely scattering medium always creates a phase vertex. Stopping
  ; at this vertex must not consume a phase sample.
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  %dir = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %r0 = insertvalue %struct.Ray zeroinitializer, %struct.Vec3f %dir, 1
  %r1 = insertvalue %struct.Ray %r0, float 0.375, 2
  %ray = insertvalue %struct.Ray %r1, i32 1, 3
  %count = call i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %samp, ptr @pbrt_sampler_get_1d, ptr @pbrt_sampler_get_2d, i32 2, ptr %path, ptr null, float 1.0, ptr null, float 1.0)
  %count_ok = icmp eq i32 %count, 2
  call void @p7_chk(i1 %count_ok)
  %dim_p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 5
  %dim = load i32, ptr %dim_p, align 4
  %dim_ok = icmp eq i32 %dim, 4
  call void @p7_chk(i1 %dim_ok)
  %kind = load i32, ptr %next, align 4
  %is_medium = icmp eq i32 %kind, 3
  call void @p7_chk(i1 %is_medium)
  %connectible = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %next, <4 x float> %lams)
  call void @p7_chk(i1 %connectible)
  %g_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 23
  %g = load float, ptr %g_p, align 4
  %g_ok = fcmp oeq float %g, 0.25
  call void @p7_chk(i1 %g_ok)
  %time_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 2
  %time = load float, ptr %time_p, align 4
  %time_ok = fcmp oeq float %time, 0.375
  call void @p7_chk(i1 %time_ok)
  %medium_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 22
  %medium = load i32, ptr %medium_p, align 4
  %medium_ok = icmp eq i32 %medium, 1
  call void @p7_chk(i1 %medium_ok)
  %point = load %struct.Vec3f, ptr %target, align 4
  %z = extractvalue %struct.Vec3f %point, 2
  %z_ok = fcmp oeq float %z, f0xBED2AA58
  call void @p7_chk(i1 %z_ok)
  %pdf_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 5
  %pdf = load float, ptr %pdf_p, align 4
  %pdf_ok = fcmp ogt float %pdf, 0.0
  call void @p7_chk(i1 %pdf_ok)
  %beta_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 4
  %beta = load float, ptr %beta_p, align 4
  %beta_ok = fcmp oeq float %beta, 1.0
  call void @p7_chk(i1 %beta_ok)
  br label %exit
exit:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @test_p7_unit() nounwind {
entry:
  %xf = alloca %struct.Transform, align 16
  %cam = alloca %struct.PbrtCamera, align 16
  %film = alloca %struct.PbrtFilm, align 8
  %pr_out = alloca %struct.Vec2f, align 4
  %pdf_pos = alloca float, align 4
  %pdf_dir = alloca float, align 4
  %cws = alloca %struct.BDPTCameraWiSample, align 8
  %lt = alloca %struct.PbrtLight, align 16
  %les = alloca %struct.LightLeSample, align 16
  %ms = alloca %struct.MLTSampler, align 8
  %scene = alloca %struct.PbrtScene, align 16
  %vertex = alloca %struct.BDPTVertex, align 32
  %mats = alloca [5 x %struct.PbrtMaterial], align 16

  call void @p7_begin(ptr @n_p7_1)
  call void @pbrt_colorspace_init_builtins()

  ; Camera at (0,0,3) looking at (0,0,0), fov 60, 100x100
  %pos = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 3.0)
  %look = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  call void @pbrt_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %xf)
  ; Note: world_from_cam is inverse of cam_from_world! pbrt_xform_look_at stores m=cam_from_world, mInv=world_from_cam
  %xf_w = alloca %struct.Transform, align 16
  %m_src = getelementptr %struct.Transform, ptr %xf, i64 0, i32 0
  %mi_src = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %m_dst = getelementptr %struct.Transform, ptr %xf_w, i64 0, i32 0
  %mi_dst = getelementptr %struct.Transform, ptr %xf_w, i64 0, i32 1
  %m_val = load %struct.SquareMatrix4, ptr %m_src, align 16
  %mi_val = load %struct.SquareMatrix4, ptr %mi_src, align 16
  store %struct.SquareMatrix4 %mi_val, ptr %m_dst, align 16
  store %struct.SquareMatrix4 %m_val, ptr %mi_dst, align 16

  %film_init = call i32 @pbrt_film_init(ptr %film, i32 100, i32 100, i32 0, i32 0, i32 100, i32 100, float f0x7F800000, ptr null)
  %film_ok = icmp ne i32 %film_init, 0
  call void @p7_chk(i1 %film_ok)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf_w, float 60.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)

  ; GenerateRay at (32.5, 67.25) -> We should project back to (32.5, 67.25)!
  %pf0 = insertvalue %struct.Vec2f undef, float 32.5, 0
  %pf = insertvalue %struct.Vec2f %pf0, float 67.25, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %we = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pr_out)
  %pr = load %struct.Vec2f, ptr %pr_out, align 4
  %rx = extractvalue %struct.Vec2f %pr, 0
  %ry = extractvalue %struct.Vec2f %pr, 1
  %dx = fsub float %rx, 32.5
  %dy = fsub float %ry, 67.25
  %adx = call float @llvm.fabs.f32(float %dx)
  %ady = call float @llvm.fabs.f32(float %dy)
  %c1 = fcmp ogt float %we, 0.0
  %c2 = fcmp olt float %adx, f0x3A83126F ; 1e-3
  %c3 = fcmp olt float %ady, f0x3A83126F
  call void @p7_chk(i1 %c1)
  call void @p7_chk(i1 %c2)
  call void @p7_chk(i1 %c3)

  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pdf_pos, ptr %pdf_dir)
  %pp_c = load float, ptr %pdf_pos, align 4
  %pd_c = load float, ptr %pdf_dir, align 4
  %c4 = fcmp oeq float %pp_c, 1.0
  %c5 = fcmp ogt float %pd_c, 0.0
  call void @p7_chk(i1 %c4)
  call void @p7_chk(i1 %c5)

  ; SampleWi on point along ray (t = 2.5) -> must hit same raster pixel!
  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float 2.5)
  %pt_in = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step)
  %ok_sw = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %pt_in, %struct.Vec2f zeroinitializer, ptr %cws)
  %c6 = icmp eq i32 %ok_sw, 1
  call void @p7_chk(i1 %c6)
  %sw_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cws, i64 0, i32 3
  %sw_pr = load %struct.Vec2f, ptr %sw_pr_p, align 4
  %sx = extractvalue %struct.Vec2f %sw_pr, 0
  %sy = extractvalue %struct.Vec2f %sw_pr, 1
  %dsx = fsub float %sx, 32.5
  %dsy = fsub float %sy, 67.25
  %adsx = call float @llvm.fabs.f32(float %dsx)
  %adsy = call float @llvm.fabs.f32(float %dsy)
  %c7 = fcmp olt float %adsx, f0x3A83126F
  %c8 = fcmp olt float %adsy, f0x3A83126F
  call void @p7_chk(i1 %c7)
  call void @p7_chk(i1 %c8)

  ; Point behind camera -> SampleWi must fail (return 0)
  %pt_beh = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 6.0)
  %ok_beh = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %pt_beh, %struct.Vec2f zeroinitializer, ptr %cws)
  call void @pbrt_film_free(ptr %film)
  %c9 = icmp eq i32 %ok_beh, 0
  call void @p7_chk(i1 %c9)

  ; Light SampleLe + PDF_Le for PointLight
  %lsz_p = getelementptr %struct.PbrtLight, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %lt, i8 0, i64 %lsz, i1 false)
  %lf0 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 0
  %lf2 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 2
  %lf3 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %lf4 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 4
  store i32 0, ptr %lf0, align 4
  %w1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  store %struct.Vec3f %w1, ptr %lf2, align 4
  store float 1.0, ptr %lf3, align 4
  store %struct.Vec3f %up, ptr %lf4, align 4
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %u0 = insertvalue %struct.Vec2f undef, float 0.25, 0
  %u = insertvalue %struct.Vec2f %u0, float 0.75, 1
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr null, %struct.Vec2f %u, %struct.Vec2f %u, float 0.5, <4 x float> %lams, ptr %les)
  %c10 = icmp eq i32 %ok_le, 1
  call void @p7_chk(i1 %c10)
  %le_L = load <4 x float>, ptr %les, align 16
  %avg_le = call float @pbrt_spec_avg(<4 x float> %le_L)
  %c11 = fcmp ogt float %avg_le, 0.0
  call void @p7_chk(i1 %c11)
  %le_pd_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_pd = load float, ptr %le_pd_p, align 4
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %up, %struct.Vec3f zeroinitializer, %struct.Vec3f %up, i32 0, ptr %pdf_pos, ptr %pdf_dir, %struct.Vec2f zeroinitializer)
  %pd_l = load float, ptr %pdf_dir, align 4
  %dpl = fsub float %le_pd, %pd_l
  %adpl = call float @llvm.fabs.f32(float %dpl)
  %c12 = fcmp olt float %adpl, f0x3727C5AC ; 1e-5
  call void @p7_chk(i1 %c12)

  ; Radius 65 * 2^-21 is below 1e-4 and distinguishes the two products.
  %lr = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 6
  %r_small = fdiv float 65.0, 2097152.0
  store float %r_small, ptr %lr, align 4
  %r_sq = fmul float %r_small, %r_small
  %light_area = fmul float f0x40490FDB, %r_sq
  %disk_density = fdiv float 1.0, %light_area
  %le_pp_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  store i32 4, ptr %lf0, align 4
  %sky_ok = call i32 @pbrt_light_sample_le(ptr %lt, ptr null, %struct.Vec2f %u, %struct.Vec2f %u, float 0.5, <4 x float> %lams, ptr %les)
  %sky_sampled = icmp eq i32 %sky_ok, 1
  call void @p7_chk(i1 %sky_sampled)
  %sky_pp = load float, ptr %le_pp_p, align 4
  %sky_pos_ok = fcmp oeq float %sky_pp, %disk_density
  call void @p7_chk(i1 %sky_pos_ok)
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %up, %struct.Vec3f zeroinitializer, %struct.Vec3f %up, i32 0, ptr %pdf_pos, ptr %pdf_dir, %struct.Vec2f zeroinitializer)
  %sky_pdf = load float, ptr %pdf_pos, align 4
  %sky_eval_ok = fcmp oeq float %sky_pdf, %disk_density
  call void @p7_chk(i1 %sky_eval_ok)
  store i32 2, ptr %lf0, align 4
  %dist_ok = call i32 @pbrt_light_sample_le(ptr %lt, ptr null, %struct.Vec2f %u, %struct.Vec2f %u, float 0.5, <4 x float> %lams, ptr %les)
  %dist_sampled = icmp eq i32 %dist_ok, 1
  call void @p7_chk(i1 %dist_sampled)
  %dist_pp = load float, ptr %le_pp_p, align 4
  %dist_pos_ok = fcmp oeq float %dist_pp, %disk_density
  call void @p7_chk(i1 %dist_pos_ok)
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %up, %struct.Vec3f zeroinitializer, %struct.Vec3f %up, i32 0, ptr %pdf_pos, ptr %pdf_dir, %struct.Vec2f zeroinitializer)
  %dist_pdf = load float, ptr %pdf_pos, align 4
  %sky_pr = fmul float f0x40490FDB, %r_small
  %sky_prr = fmul float %sky_pr, %r_small
  %dist_ref = fdiv float 1.0, %sky_prr
  %dist_eval_ok = fcmp oeq float %dist_pdf, %dist_ref
  call void @p7_chk(i1 %dist_eval_ok)

  call void @check_light_radius(ptr %lt, i32 -80)
  call void @check_light_radius(ptr %lt, i32 80)

  ; A triangle of area four has the same position PDF on both sides.
  store i32 3, ptr %lf0, align 4
  store float 4.0, ptr %lr, align 4
  %back = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %tangent = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %near_raw = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -0.0009765625, float 0.0)
  %near_back = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %near_raw)
  %half_pdf = fmul float f0x3EA2F983, 0.5
  %back_y = extractvalue %struct.Vec3f %near_back, 1
  %near_pdf = fmul float %back_y, %half_pdf
  %near_pos = fneg float %near_pdf
  call void @check_area_emission_pdf(ptr %lt, i32 0, %struct.Vec3f %up, float f0x3EA2F983)
  call void @check_area_emission_pdf(ptr %lt, i32 0, %struct.Vec3f %tangent, float 0.0)
  call void @check_area_emission_pdf(ptr %lt, i32 0, %struct.Vec3f %near_back, float 0.0)
  call void @check_area_emission_pdf(ptr %lt, i32 0, %struct.Vec3f %back, float 0.0)
  call void @check_area_emission_pdf(ptr %lt, i32 1, %struct.Vec3f %up, float %half_pdf)
  call void @check_area_emission_pdf(ptr %lt, i32 1, %struct.Vec3f %tangent, float 0.0)
  call void @check_area_emission_pdf(ptr %lt, i32 1, %struct.Vec3f %near_back, float %near_pos)
  call void @check_area_emission_pdf(ptr %lt, i32 1, %struct.Vec3f %back, float %half_pdf)

  ; CPU v4 ErfInv(2u-1): seed 1, chain 1, proposal 1555, primary dimension 5.
  ; Check mutation rounding independently of the BDPT light origin.
  %inv = call float @pbrt_mlt_erf_inv(float f0xBF416198)
  %inv_ok = fcmp oeq float %inv, f0xBF52A038
  call void @p7_chk(i1 %inv_ok)

  ; MLTSampler: StartIteration, small/large step, Reject exact rollback!
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 42, i32 1, float f0x3C23D70A, float 0.0, i32 3)
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 0)
  %v0_a = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %v0_b = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %b0 = fcmp oge float %v0_a, 0.0
  %b1 = fcmp olt float %v0_a, 1.0
  call void @p7_chk(i1 %b0)
  call void @p7_chk(i1 %b1)

  ; Small-step proposal -> reject -> next proposal must mutate from ORIGINAL v0_a
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 0)
  %v1_a = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %b2 = fcmp oge float %v1_a, 0.0
  %b3 = fcmp olt float %v1_a, 1.0
  call void @p7_chk(i1 %b2)
  call void @p7_chk(i1 %b3)
  call void @pbrt_mlt_sampler_reject(ptr %ms)
  ; Check internal restored value in X[0] == v0_a
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %xarr = load ptr, ptr %xp, align 8
  %x0_rest = load float, ptr %xarr, align 4
  %c13 = fcmp oeq float %x0_rest, %v0_a
  call void @p7_chk(i1 %c13)
  call void @pbrt_mlt_sampler_free(ptr %ms)

  ; pbrt_mat_is_delta unit checks: remap=0 smooth conductor, eta=1.0 rough dielectric, Mix(smooth, diffuse), Mix(smooth, thin)
  %msz_p = getelementptr [5 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %msz_p to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)
  ; mat[0] = Diffuse (kind=0)
  ; ConnectBDPT(s=1): offset the light context only, never the vertex.
  store %struct.PbrtScene zeroinitializer, ptr %scene, align 16
  %sp_m = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 15
  %sp_n = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 16
  store ptr %mats, ptr %sp_m, align 8
  store i32 5, ptr %sp_n, align 4
  store %struct.BDPTVertex zeroinitializer, ptr %vertex, align 32
  %verr = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 8
  %vwo = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 9
  %vng = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 10
  store %struct.Vec3f { float 0.0, float 0.0, float 0.125 }, ptr %verr, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %vwo, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %vng, align 4
  store i32 2, ptr %vertex, align 4
  ; A terminal force-diffuse vertex uses cached rho for connectibility.
  %vflags = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 48
  %vrho = getelementptr %struct.BDPTVertex, ptr %vertex, i64 0, i32 20, i32 0
  store i32 8, ptr %vflags, align 4
  %vblack = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %scene, ptr %vertex, <4 x float> zeroinitializer)
  %vblocked = xor i1 %vblack, true
  call void @p7_chk(i1 %vblocked)
  store <4 x float> <float 0.0, float 0.5, float 0.0, float 0.0>, ptr %vrho, align 16
  %vscatter = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %scene, ptr %vertex, <4 x float> zeroinitializer)
  call void @p7_chk(i1 %vscatter)
  store i32 0, ptr %vflags, align 4
  store <4 x float> zeroinitializer, ptr %vrho, align 16
  %vctx = call %struct.Vec3f @pbrt_bdpt_light_origin(ptr %scene, ptr %vertex, <4 x float> zeroinitializer)
  %vcz = extractvalue %struct.Vec3f %vctx, 2
  %vshift = fcmp ogt float %vcz, 0.125
  store i32 0, ptr %vertex, align 4
  %vcam = call %struct.Vec3f @pbrt_bdpt_light_origin(ptr %scene, ptr %vertex, <4 x float> zeroinitializer)
  %vcamz = extractvalue %struct.Vec3f %vcam, 2
  %vstill = fcmp oeq float %vcamz, 0.0
  %vvalid = and i1 %vshift, %vstill
  call void @p7_chk(i1 %vvalid)
  ; The offset above lies above z=1/16 but the connection ends at z=0.
  ; A valid sample toward -Z therefore sees the emitter's back face.
  store i32 2, ptr %vertex, align 4
  %side_flags = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 9
  store i32 3, ptr %lf0, align 4
  store i32 0, ptr %side_flags, align 4
  %fwd_n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rev_n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %li0 = insertvalue %struct.LightLiSample zeroinitializer, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, 0
  %li1 = insertvalue %struct.LightLiSample %li0, %struct.Vec3f %rev_n, 1
  %li2 = insertvalue %struct.LightLiSample %li1, float 0.5, 2
  %li3 = insertvalue %struct.LightLiSample %li2, %struct.Vec3f { float 0.0, float 0.0, float 0.0625 }, 3
  %li = insertvalue %struct.LightLiSample %li3, i32 1, 5
  %wrong_side = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li, %struct.Vec3f %fwd_n)
  %reject_back = xor i1 %wrong_side, true
  call void @p7_chk(i1 %reject_back)
  %front_side = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li, %struct.Vec3f %rev_n)
  call void @p7_chk(i1 %front_side)
  %grazing_side = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li, %struct.Vec3f %up)
  call void @p7_chk(i1 %grazing_side)
  store i32 1, ptr %side_flags, align 4
  %two_sides = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li, %struct.Vec3f %fwd_n)
  call void @p7_chk(i1 %two_sides)
  store i32 0, ptr %side_flags, align 4
  store i32 0, ptr %lf0, align 4
  %point_ok = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li, %struct.Vec3f %fwd_n)
  call void @p7_chk(i1 %point_ok)
  %invalid = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt, ptr %vertex, %struct.LightLiSample %li3, %struct.Vec3f %fwd_n)
  %reject_invalid = xor i1 %invalid, true
  call void @p7_chk(i1 %reject_invalid)
  ; mat[1] = Conductor(ru=0.0005, remap=0) -> delta=1
  %m1 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1
  %m1_k = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 0
  %m1_ru = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 7
  store i32 1, ptr %m1_k, align 4
  store float f0x3A03126F, ptr %m1_ru, align 4 ; 0.0005
  ; mat[2] = Dielectric(ru=0.3, eta=1.0, remap=0) -> delta=1
  %m2 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2
  %m2_k = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 0
  %m2_ru = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 7
  %m2_e = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 9
  store i32 2, ptr %m2_k, align 4
  store float f0x3E99999A, ptr %m2_ru, align 4 ; 0.3
  store float 1.0, ptr %m2_e, align 4
  ; mat[3] = Mix(mat[1], mat[0]) -> delta=0
  %m3 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 3
  %m3_k = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 0
  %m3_a = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 1
  %m3_b = getelementptr %struct.PbrtMaterial, ptr %m3, i64 0, i32 2
  store i32 9, ptr %m3_k, align 4
  store i32 1, ptr %m3_a, align 4
  store i32 0, ptr %m3_b, align 4
  ; mat[4] = Mix(mat[1], mat[2]) -> delta=1
  %m4 = getelementptr [5 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 4
  %m4_k = getelementptr %struct.PbrtMaterial, ptr %m4, i64 0, i32 0
  %m4_a = getelementptr %struct.PbrtMaterial, ptr %m4, i64 0, i32 1
  %m4_b = getelementptr %struct.PbrtMaterial, ptr %m4, i64 0, i32 2
  store i32 9, ptr %m4_k, align 4
  store i32 1, ptr %m4_a, align 4
  store i32 2, ptr %m4_b, align 4

  %dm1 = call i32 @pbrt_mat_is_delta(ptr %mats, i32 1)
  %dm2 = call i32 @pbrt_mat_is_delta(ptr %mats, i32 2)
  %dm3 = call i32 @pbrt_mat_is_delta(ptr %mats, i32 3)
  %dm4 = call i32 @pbrt_mat_is_delta(ptr %mats, i32 4)
  %cm1 = icmp eq i32 %dm1, 1
  %cm2 = icmp eq i32 %dm2, 1
  %cm3 = icmp eq i32 %dm3, 0
  %cm4 = icmp eq i32 %dm4, 1
  call void @p7_chk(i1 %cm1)
  call void @p7_chk(i1 %cm2)
  call void @p7_chk(i1 %cm3)
  call void @p7_chk(i1 %cm4)

  call void @p7_end()
  ret void
}

; Exercise both directions of camera sampling at the same raster location.
define internal void @check_camera_support(ptr %cam, ptr %film, float %x, float %y, i1 %expected) nounwind {
entry:
  %pos = alloca float, align 4
  %dir = alloca float, align 4
  %sample = alloca %struct.BDPTCameraWiSample, align 8
  %p0 = insertvalue %struct.Vec2f poison, float %x, 0
  %p = insertvalue %struct.Vec2f %p0, float %y, 1
  %r = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p, %struct.Vec2f zeroinitializer, float 0.0)
  %o = extractvalue %struct.Ray %r, 0
  %d = extractvalue %struct.Ray %r, 1
  %w = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %o, %struct.Vec3f %d, ptr null)
  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %o, %struct.Vec3f %d, ptr %pos, ptr %dir)
  %pp = load float, ptr %pos, align 4
  %pd = load float, ptr %dir, align 4
  %ref = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %o, %struct.Vec3f %d)
  %valid = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %ref, %struct.Vec2f zeroinitializer, ptr %sample)
  %want = zext i1 %expected to i32
  %sw_ok = icmp eq i32 %valid, %want
  %pos_expected = uitofp i1 %expected to float
  %pp_ok = fcmp oeq float %pp, %pos_expected
  %w_pos = fcmp ogt float %w, 0.0
  %w_zero = fcmp oeq float %w, 0.0
  %w_ok = select i1 %expected, i1 %w_pos, i1 %w_zero
  %pd_pos = fcmp ogt float %pd, 0.0
  %pd_zero = fcmp oeq float %pd, 0.0
  %pd_ok = select i1 %expected, i1 %pd_pos, i1 %pd_zero
  call void @p7_chk(i1 %sw_ok)
  call void @p7_chk(i1 %pp_ok)
  call void @p7_chk(i1 %w_ok)
  call void @p7_chk(i1 %pd_ok)
  ret void
}

declare i1 @pbrt_alias_build(ptr, ptr, i32, double, ptr)
declare i32 @pbrt_alias_sample(ptr, ptr, i32, float, ptr)

; MLTSampler in v4: seed=1, sequence=42, sigma=.01, three streams.
; The two columns are consecutive values from one stream. Small steps
; involve a logarithm; allow two ULPs, but require exact uniform samples.
define internal void @p7_mlt_pair(ptr %ms, i32 %stream, i32 %a, i32 %b, i32 %tol) nounwind {
entry:
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 %stream)
  %x = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %y = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %i = bitcast float %x to i32
  %j = bitcast float %y to i32
  %ia = sub i32 %i, %a
  %jb = sub i32 %j, %b
  %dx = add i32 %ia, %tol
  %dy = add i32 %jb, %tol
  %range = shl i32 %tol, 1
  %okx = icmp ule i32 %dx, %range
  %oky = icmp ule i32 %dy, %range
  call void @p7_chk(i1 %okx)
  call void @p7_chk(i1 %oky)
  ret void
}

@n_p7_mlt = private unnamed_addr constant [40 x i8] c"phase7/mlt_streams_alias_and_parameters\00"
@p_mlt_opts = private unnamed_addr constant [30 x i8] c"pbrt_ll_test_mlt_options.pbrt\00"
@s_mlt_defaults = private unnamed_addr constant [88 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22mlt\22\0AWorldBegin\0A\00"
@s_mlt_opts = private unnamed_addr constant [266 x i8] c"Integrator \22mlt\22 \22float sigma\22 0.01 \22integer chains\22 7 \22integer bootstrapsamples\22 91 \22float largestepprobability\22 0.125 \22integer mutationsperpixel\22 17\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0ALightSource \22infinite\22\0A\00"
@p7_alias_expected = private constant [24 x i8] [i8 5, i8 5, i8 5, i8 5, i8 1, i8 5, i8 5, i8 5, i8 2, i8 2, i8 2, i8 2, i8 3, i8 3, i8 3, i8 5, i8 5, i8 5, i8 5, i8 5, i8 2, i8 2, i8 2, i8 2]

define internal void @test_p7_mlt_streams() nounwind {
entry:
  %ms = alloca %struct.MLTSampler, align 8
  %sc = alloca %struct.PbrtScene, align 16
  %weights = alloca [6 x float], align 4
  %hdr_pmf = alloca [3 x float], align 4
  %aliases = alloca [6 x i32], align 4
  call void @p7_begin(ptr @n_p7_mlt)
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 42, i32 1, float f0x3C23D70A, float 0.0, i32 3)
  call void @p7_mlt_pair(ptr %ms, i32 0, i32 1058559456, i32 1054483288, i32 0)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1060408320, i32 1021087749, i32 0)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 0, i32 1058580654, i32 1054544909, i32 2)
  call void @pbrt_mlt_sampler_accept(ptr %ms)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1060660766, i32 1021580083, i32 2)
  call void @pbrt_mlt_sampler_reject(ptr %ms)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1060235070, i32 1024388825, i32 2)
  call void @pbrt_mlt_sampler_free(ptr %ms)
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 42, i32 1, float f0x3C23D70A, float 1.0, i32 3)
  call void @p7_mlt_pair(ptr %ms, i32 0, i32 1058559456, i32 1054483288, i32 0)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1060408320, i32 1021087749, i32 0)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 0, i32 1057808025, i32 1058186889, i32 0)
  call void @pbrt_mlt_sampler_accept(ptr %ms)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1057398319, i32 1047410688, i32 0)
  call void @pbrt_mlt_sampler_reject(ptr %ms)
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  call void @p7_mlt_pair(ptr %ms, i32 1, i32 1060896784, i32 1063199902, i32 0)
  call void @pbrt_mlt_sampler_free(ptr %ms)

  ; Jump to dimension 3*349526. A fresh sampler still consumes its first
  ; PCG draw, even when the requested index is larger than one million.
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 42, i32 1, float f0x3C23D70A, float 1.0, i32 3)
  %sample_ptr = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 11
  store i32 349526, ptr %sample_ptr, align 4
  %deep = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %deep_bits = bitcast float %deep to i32
  %deep_ok = icmp eq i32 %deep_bits, 1058559456
  call void @p7_chk(i1 %deep_ok)
  call void @pbrt_mlt_sampler_free(ptr %ms)

  ; CPU v4: 2^127 + 2^126 + 2^126 is finite as double but rounds to
  ; Float infinity. PMF returns zero while each bin still selects itself.
  store [3 x float] [float f0x7F000000, float f0x7E800000, float f0x7E800000], ptr %weights, align 4
  %hdr_ok = call i1 @pbrt_alias_build(ptr %weights, ptr %aliases, i32 3, double f0x47F0000000000000, ptr %hdr_pmf)
  call void @p7_chk(i1 %hdr_ok)
  br i1 %hdr_ok, label %check_hdr, label %normal_weights
check_hdr:
  %hdr_i = phi i32 [ 0, %entry ], [ %hdr_next, %check_hdr ]
  %hdr_ptr = getelementptr float, ptr %hdr_pmf, i32 %hdr_i
  %hdr_p = load float, ptr %hdr_ptr, align 4
  %hdr_zero = fcmp oeq float %hdr_p, 0.0
  call void @p7_chk(i1 %hdr_zero)
  %hdr_f = uitofp i32 %hdr_i to float
  %hdr_c = fadd float %hdr_f, 0.5
  %hdr_u = fdiv float %hdr_c, 3.0
  %hdr_sel = call i32 @pbrt_alias_sample(ptr %weights, ptr %aliases, i32 3, float %hdr_u, ptr null)
  %hdr_same = icmp eq i32 %hdr_sel, %hdr_i
  call void @p7_chk(i1 %hdr_same)
  %hdr_next = add i32 %hdr_i, 1
  %hdr_more = icmp ult i32 %hdr_next, 3
  br i1 %hdr_more, label %check_hdr, label %normal_weights
normal_weights:
  ; Non-monotone v4 alias indices, including two zero-mass bins.
  store [6 x float] [float 0.0, float 1.0, float 5.0, float 2.0, float 0.0, float 8.0], ptr %weights, align 4
  %init = call i1 @pbrt_alias_build(ptr %weights, ptr %aliases, i32 6, double 16.0, ptr null)
  call void @p7_chk(i1 %init)
  br i1 %init, label %sample, label %parse
sample:
  %i = phi i32 [ 0, %normal_weights ], [ %next, %sample ]
  %f = uitofp i32 %i to float
  %mid = fadd float %f, 0.5
  %u = fdiv float %mid, 24.0
  %sel = call i32 @pbrt_alias_sample(ptr %weights, ptr %aliases, i32 6, float %u, ptr null)
  %p = getelementptr [24 x i8], ptr @p7_alias_expected, i64 0, i32 %i
  %b = load i8, ptr %p, align 1
  %k = zext i8 %b to i32
  %match = icmp eq i32 %sel, %k
  call void @p7_chk(i1 %match)
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 24
  br i1 %more, label %sample, label %parse
parse:
  call void @pbrt_scene_init(ptr %sc)
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 44
  %n0 = load i32, ptr %np, align 4
  %l0 = load float, ptr %lp, align 4
  %default_n = icmp eq i32 %n0, 1000
  %default_l = fcmp oeq float %l0, f0x3E99999A
  call void @p7_chk(i1 %default_n)
  call void @p7_chk(i1 %default_l)
  ; v4 promotes .01f and .3f. Explicit scene parameters keep full precision.
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  %default_written = call i32 @test_write_scene(ptr @p_mlt_opts, ptr @s_mlt_defaults)
  %default_parsed = call i32 @pbrt_parse_scene_file(ptr @p_mlt_opts, ptr %sc)
  %default_valid = icmp ne i32 %default_parsed, 0
  call void @p7_chk(i1 %default_valid)
  %s0 = load float, ptr %sp, align 4
  %large0 = load float, ptr %lp, align 4
  %default_sigma = fcmp oeq float %s0, f0x3C23D70A
  %default_large = fcmp oeq float %large0, f0x3E99999A
  call void @p7_chk(i1 %default_sigma)
  call void @p7_chk(i1 %default_large)
  call void @pbrt_scene_free(ptr %sc)
  call void @pbrt_scene_init(ptr %sc)
  %written = call i32 @test_write_scene(ptr @p_mlt_opts, ptr @s_mlt_opts)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_mlt_opts, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_mlt_opts)
  %ok = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %ok)
  %n = load i32, ptr %np, align 4
  %l = load float, ptr %lp, align 4
  %sigma = load float, ptr %sp, align 4
  %explicit_sigma = fcmp oeq float %sigma, f0x3C23D70A
  call void @p7_chk(i1 %explicit_sigma)
  %n_ok = icmp eq i32 %n, 7
  %l_ok = fcmp oeq float %l, 0.125
  call void @p7_chk(i1 %n_ok)
  call void @p7_chk(i1 %l_ok)
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f %ref, float %position, float %direction, float %weight, float %pdf, float %x, float %y) nounwind {
entry:
  %sample = alloca %struct.BDPTCameraWiSample, align 8
  %pos = alloca float, align 4
  %dir = alloca float, align 4
  %ok = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %ref, %struct.Vec2f { float 0.75, float 0.5 }, ptr %sample)
  %got = icmp ne i32 %ok, 0
  %expected = fcmp ogt float %weight, 0.0
  %matches = icmp eq i1 %got, %expected
  call void @p7_chk(i1 %matches)
  br i1 %got, label %check, label %done
check:
  %s = load %struct.BDPTCameraWiSample, ptr %sample, align 8
  %lens = extractvalue %struct.BDPTCameraWiSample %s, 4
  %wi = extractvalue %struct.BDPTCameraWiSample %s, 1
  %d = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float -1.0)
  %we = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %lens, %struct.Vec3f %d, ptr null)
  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %lens, %struct.Vec3f %d, ptr %pos, ptr %dir)
  %pp = load float, ptr %pos, align 4
  %pd = load float, ptr %dir, align 4
  %sw = extractvalue %struct.BDPTCameraWiSample %s, 0
  %sp = extractvalue %struct.BDPTCameraWiSample %s, 2
  %sd = extractvalue %struct.BDPTCameraWiSample %s, 6
  %ok_we = call i1 @rel_close(float %we, float %weight, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_we)
  %ok_pp = call i1 @rel_close(float %pp, float %position, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_pp)
  %ok_pd = call i1 @rel_close(float %pd, float %direction, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_pd)
  %ok_sw = call i1 @rel_close(float %sw, float %weight, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_sw)
  %ok_sp = call i1 @rel_close(float %sp, float %pdf, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_sp)
  %ok_sd = call i1 @rel_close(float %sd, float %direction, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_sd)
  %unique = fcmp oge float %x, 0.0
  br i1 %unique, label %raster, label %done
raster:
  %rx = extractvalue %struct.BDPTCameraWiSample %s, 3, 0
  %ry = extractvalue %struct.BDPTCameraWiSample %s, 3, 1
  %ok_rx = call i1 @rel_close(float %rx, float %x, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_rx)
  %ok_ry = call i1 @rel_close(float %ry, float %y, float f0x3727C5AC)
  call void @p7_chk(i1 %ok_ry)
  br label %done
done:
  ret void
}

%struct.Visible = type { i32, [13 x float], <4 x float> }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}

@p_source = private unnamed_addr constant [21 x i8] c"build/p7_source.pbrt\00"
@n_motion = private unnamed_addr constant [32 x i8] c"phase7/camera_motion_and_spaces\00"
@s_motion = private unnamed_addr constant [401 x i8] c"Film \22rgb\22 \22integer xresolution\22 32 \22integer yresolution\22 24\0ATransformTimes 2 6\0AActiveTransform EndTime\0ATranslate -4 0 0\0AActiveTransform All\0ACoordinateSystem \22scan\22\0AIdentity\0ACoordSysTransform \22scan\22\0ACamera \22perspective\22 \22float fov\22 45 \22float shutteropen\22 1 \22float shutterclose\22 7\0AIdentity\0ACoordinateSystem \22scan\22\0ATransformTimes 20 30\0AOption \22rendercoordsys\22 \22world\22\0AWorldBegin\0ALightSource \22infinite\22\0A\00"
@s_named_motion = private unnamed_addr constant [212 x i8] c"Film \22rgb\22 \22integer xresolution\22 32 \22integer yresolution\22 24\0AActiveTransform EndTime\0ATranslate -4 0 0\0AActiveTransform All\0ACamera \22perspective\22\0AIdentity\0ACoordSysTransform \22camera\22\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_static_motion = private unnamed_addr constant [185 x i8] c"Film \22rgb\22 \22integer xresolution\22 32 \22integer yresolution\22 24\0AActiveTransform EndTime\0ATranslate -4 0 0\0AActiveTransform All\0ACamera \22perspective\22\0AIdentity\0ACamera \22perspective\22\0AWorldBegin\0A\00"

declare i32 @pbrt_parse_scene_in_space(ptr, ptr, i32)
declare i32 @pbrt_bdpt_camera_sample_wi_time(ptr, ptr, float, %struct.Vec3f, %struct.Vec2f, ptr)
declare void @pbrt_bdpt_camera_pdf_we_time(ptr, ptr, float, %struct.Vec3f, %struct.Vec3f, ptr, ptr)
declare float @pbrt_bdpt_camera_we_time(ptr, ptr, float, %struct.Vec3f, %struct.Vec3f, ptr)

define internal i1 @p7_parse_scene(ptr %sc, ptr %text, i32 %mode) nounwind {
entry:
  call void @pbrt_scene_init(ptr %sc)
  %saved = call i32 @test_write_scene(ptr @p_source, ptr %text)
  %parsed = call i32 @pbrt_parse_scene_in_space(ptr @p_source, ptr %sc, i32 %mode)
  %removed = call i32 @lml_fs_remove(ptr @p_source)
  %read = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %read)
  ret i1 %read
}

@n_camera_errors = private unnamed_addr constant [31 x i8] c"phase7/final_camera_validation\00"
@p_bad_lens = private unnamed_addr constant [22 x i8] c"build/p7_bad_lens.dat\00"
@s_bad_lens = private unnamed_addr constant [21 x i8] c"50 5 1.5 30\0A0 2 1.0\0A\00"
@s_bad_token = private unnamed_addr constant [18 x i8] c"50 5 junk 1.5 30\0A\00"
@s_correct_lens = private unnamed_addr constant [42 x i8] c"50 5 1.5 20 # front\0A-50 2 1 20\0A0 45 0 16\0A\00"
@s_cam_closed = private unnamed_addr constant [137 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22perspective\22 \22float shutteropen\22 1 \22float shutterclose\22 1\0AWorldBegin\0A\00"
@s_cam_reversed = private unnamed_addr constant [119 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22orthographic\22 \22float shutterclose\22 -0.5\0AWorldBegin\0A\00"
@s_cam_missing = private unnamed_addr constant [90 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22realistic\22\0AWorldBegin\0A\00"
@s_cam_empty = private unnamed_addr constant [111 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22realistic\22 \22string lensfile\22 \22\22\0AWorldBegin\0A\00"
@s_cam_absent = private unnamed_addr constant [134 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22realistic\22 \22string lensfile\22 \22no-such-camera-lens.dat\22\0AWorldBegin\0A\00"
@s_cam_broken = private unnamed_addr constant [126 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22realistic\22 \22string lensfile\22 \22p7_bad_lens.dat\22\0AWorldBegin\0A\00"
@s_cam_scale = private unnamed_addr constant [148 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AActiveTransform EndTime Scale 1 0 1 ActiveTransform All\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_raw = private unnamed_addr constant [183 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AActiveTransform EndTime Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1] ActiveTransform All\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_singular = private unnamed_addr constant [186 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AActiveTransform StartTime Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All\0ACamera \22orthographic\22\0AWorldBegin\0A\00"
@s_cam_linear = private unnamed_addr constant [124 x i8] c"ActiveTransform EndTime Transform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_static_scale = private unnamed_addr constant [45 x i8] c"Scale 1 0 1\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_static_matrix = private unnamed_addr constant [80 x i8] c"Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_static_origin = private unnamed_addr constant [80 x i8] c"Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_start = private unnamed_addr constant [91 x i8] c"ActiveTransform StartTime Scale 0 1 1 ActiveTransform All\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_chain = private unnamed_addr constant [77 x i8] c"Rotate 17 1 2 3 Scale 0 1 1 Rotate 43 2 3 4\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_saved = private unnamed_addr constant [142 x i8] c"ConcatTransform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1] CoordinateSystem \22bad\22 Identity CoordSysTransform \22bad\22\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_axis = private unnamed_addr constant [49 x i8] c"Rotate 32 0 0 0\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_direction = private unnamed_addr constant [58 x i8] c"LookAt 2 3 4 2 3 4 0 1 0\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_up = private unnamed_addr constant [58 x i8] c"LookAt 0 0 0 0 0 1 0 0 0\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_parallel = private unnamed_addr constant [59 x i8] c"LookAt 0 0 0 0 0 1 0 0 -2\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_tripled = private unnamed_addr constant [58 x i8] c"LookAt 0 0 0 1 2 3 3 6 9\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_opposite = private unnamed_addr constant [63 x i8] c"LookAt 0 0 0 1 2 3 -7 -14 -21\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_close = private unnamed_addr constant [140 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ALookAt 0 0 0 1 2 3 1 2 3.0000002384185791015625\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_tiny = private unnamed_addr constant [129 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ALookAt 0 0 0 1e-18 0 0 1e-18 1e-28 0\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_huge = private unnamed_addr constant [126 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ALookAt 0 0 0 1e18 0 0 1e18 1e17 0\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_overflow = private unnamed_addr constant [183 x i8] c"Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_inverse_overflow = private unnamed_addr constant [193 x i8] c"Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_static_only = private unnamed_addr constant [139 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ATransform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_recover = private unnamed_addr constant [315 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AActiveTransform EndTime Translate 1 0 0 ActiveTransform All\0ACamera \22perspective\22\0AIdentity\0AActiveTransform StartTime Transform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All\0ACamera \22realistic\22\0AIdentity\0ACamera \22perspective\22\0AWorldBegin\0AScale 1 0 1\0A\00"
@s_cam_projective = private unnamed_addr constant [141 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ATransform [1 0 0 0.5  0 1 0 0  0 0 1 0  0 0 0 1]\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_extreme = private unnamed_addr constant [112 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AScale 1e-30 1e30 -1\0ACamera \22perspective\22\0AWorldBegin\0A\00"
@s_cam_replaced = private unnamed_addr constant [308 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0ACamera \22realistic\22 \22string lensfile\22 \22no-such-camera-lens.dat\22\0ACamera \22perspective\22 \22float shutteropen\22 1 \22float shutterclose\22 1\0AActiveTransform EndTime Scale 1 0 1 ActiveTransform All\0ACamera \22perspective\22\0AIdentity\0ACamera \22orthographic\22\0AWorldBegin\0A\00"

define internal void @camera_rejected(ptr %sc, ptr %text) nounwind {
entry:
  call void @pbrt_scene_init(ptr %sc)
  %written = call i32 @test_write_scene(ptr @p_source, ptr %text)
  %saved = icmp ne i32 %written, 0
  call void @p7_chk(i1 %saved)
  %parsed = call i32 @pbrt_parse_scene_in_space(ptr @p_source, ptr %sc, i32 0)
  %removed = call i32 @lml_fs_remove(ptr @p_source)
  %rejected = icmp eq i32 %parsed, 0
  call void @p7_chk(i1 %rejected)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_camera_validation() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %identity = alloca %struct.Transform, align 32
  call void @p7_begin(ptr @n_camera_errors)
  %saved = call i32 @test_write_scene(ptr @p_bad_lens, ptr @s_bad_lens)
  %written = icmp ne i32 %saved, 0
  call void @p7_chk(i1 %written)
  call void @camera_rejected(ptr %sc, ptr @s_cam_closed)
  call void @camera_rejected(ptr %sc, ptr @s_cam_reversed)
  call void @camera_rejected(ptr %sc, ptr @s_cam_missing)
  call void @camera_rejected(ptr %sc, ptr @s_cam_empty)
  call void @camera_rejected(ptr %sc, ptr @s_cam_absent)
  call void @camera_rejected(ptr %sc, ptr @s_cam_broken)
  call void @camera_rejected(ptr %sc, ptr @s_cam_scale)
  call void @camera_rejected(ptr %sc, ptr @s_cam_raw)
  call void @camera_rejected(ptr %sc, ptr @s_cam_singular)
  call void @camera_rejected(ptr %sc, ptr @s_cam_linear)
  call void @camera_rejected(ptr %sc, ptr @s_cam_static_scale)
  call void @camera_rejected(ptr %sc, ptr @s_cam_static_matrix)
  call void @camera_rejected(ptr %sc, ptr @s_cam_static_origin)
  call void @camera_rejected(ptr %sc, ptr @s_cam_start)
  call void @camera_rejected(ptr %sc, ptr @s_cam_chain)
  call void @camera_rejected(ptr %sc, ptr @s_cam_saved)
  call void @camera_rejected(ptr %sc, ptr @s_cam_axis)
  call void @camera_rejected(ptr %sc, ptr @s_cam_direction)
  call void @camera_rejected(ptr %sc, ptr @s_cam_up)
  call void @camera_rejected(ptr %sc, ptr @s_cam_parallel)
  call void @camera_rejected(ptr %sc, ptr @s_cam_tripled)
  call void @camera_rejected(ptr %sc, ptr @s_cam_opposite)
  call void @camera_rejected(ptr %sc, ptr @s_cam_overflow)
  call void @camera_rejected(ptr %sc, ptr @s_cam_inverse_overflow)
  %invalid = call i32 @test_write_scene(ptr @p_bad_lens, ptr @s_bad_token)
  call void @camera_rejected(ptr %sc, ptr @s_cam_broken)
  ; Keep near-parallel and differently scaled inputs with a real cross product.
  %view_close = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_close, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %view_tiny = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_tiny, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %view_huge = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_huge, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %static_only = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_static_only, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %recover = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_recover, i32 0)
  br i1 %recover, label %check_recovery, label %release
check_recovery:
  ; A valid replacement must have neither stale motion nor a failed inverse.
  call void @pbrt_xform_identity(ptr %identity)
  %motion_slot = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 0, i32 2
  %motion = load ptr, ptr %motion_slot, align 8
  %stationary = icmp eq ptr %motion, null
  %xf = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 1
  %inv = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %m = call i1 @pbrt_transforms_differ(ptr %xf, ptr %identity)
  %mi = call i1 @pbrt_transforms_differ(ptr %inv, ptr %identity)
  %stale = or i1 %m, %mi
  %reset = xor i1 %stale, true
  %cleared = and i1 %stationary, %reset
  call void @p7_chk(i1 %cleared)
  br label %release
release:
  call void @pbrt_scene_free(ptr %sc)
  %projective = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_projective, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %extreme = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_extreme, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %replaced = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_replaced, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  ; More failed loads than available lens slots must not block a valid one.
  br label %retry
retry:
  %i = phi i32 [ 0, %release ], [ %i1, %retry ]
  %id = call i32 @pbrt_realistic_lens_load_mask(ptr @p_bad_lens, float 16.0, float 2.0, float 35.0, ptr null)
  %rejected = icmp slt i32 %id, 0
  call void @p7_chk(i1 %rejected)
  %i1 = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %i1, 17
  br i1 %done, label %valid, label %retry
valid:
  %good = call i32 @test_write_scene(ptr @p_bad_lens, ptr @s_correct_lens)
  %ready = call i1 @p7_parse_scene(ptr %sc, ptr @s_cam_broken, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_bad_lens)
  call void @p7_end()
  ret void
}

define internal void @motion_close(float %actual, float %expect) nounwind {
entry:
  %d = fsub float %actual, %expect
  %err = call float @llvm.fabs.f32(float %d)
  %near = fcmp olt float %err, f0x3727C5AC
  call void @p7_chk(i1 %near)
  ret void
}

; Each reverse query must use the same transformed camera as its primary ray.
define internal void @motion_sample(ptr %cam, ptr %film, float %u, float %t, float %x) nounwind {
entry:
  %sample = alloca %struct.BDPTCameraWiSample, align 32
  %pos = alloca float, align 8
  %dir = alloca float, align 8
  %raster = alloca %struct.Vec2f, align 8
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float 16.0, float 12.0 }, %struct.Vec2f zeroinitializer, float %u)
  %time = extractvalue %struct.Ray %ray, 2
  %o = extractvalue %struct.Ray %ray, 0
  %d = extractvalue %struct.Ray %ray, 1
  %ox = extractvalue %struct.Vec3f %o, 0
  call void @motion_close(float %time, float %t)
  call void @motion_close(float %ox, float %x)
  %target = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float %x, 0
  %sampled = call i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float %t, %struct.Vec3f %target, %struct.Vec2f zeroinitializer, ptr %sample)
  %got = icmp ne i32 %sampled, 0
  call void @p7_chk(i1 %got)
  br i1 %got, label %check, label %done
check:
  %s = load %struct.BDPTCameraWiSample, ptr %sample, align 8
  %lx = extractvalue %struct.BDPTCameraWiSample %s, 4, 0
  %sx = extractvalue %struct.BDPTCameraWiSample %s, 3, 0
  %sd = extractvalue %struct.BDPTCameraWiSample %s, 6
  call void @motion_close(float %lx, float %x)
  call void @motion_close(float %sx, float 16.0)
  %we = call float @pbrt_bdpt_camera_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %o, %struct.Vec3f %d, ptr %raster)
  %accepted = fcmp ogt float %we, 0.0
  call void @p7_chk(i1 %accepted)
  %rx = load float, ptr %raster, align 4
  call void @motion_close(float %rx, float 16.0)
  call void @pbrt_bdpt_camera_pdf_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %o, %struct.Vec3f %d, ptr %pos, ptr %dir)
  %pd = load float, ptr %dir, align 4
  %positive = fcmp ogt float %pd, 0.0
  call void @p7_chk(i1 %positive)
  call void @motion_close(float %pd, float %sd)
  br label %done
done:
  ret void
}

@n_camera_metadata = private unnamed_addr constant [31 x i8] c"phase7/shutter_camera_metadata\00"
declare i1 @pbrt_camera_metadata(ptr, ptr, ptr)

; Check the binary32 payload directly, including its size in double builds.
; At a quarter of the exposure transform, world x=1 maps to camera x=0.
define internal void @test_p7_camera_metadata() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %view = alloca [64 x i8], align 16
  %ndc = alloca [64 x i8], align 16
  call void @p7_begin(ptr @n_camera_metadata)
  %loaded = call i1 @p7_parse_scene(ptr %sc, ptr @s_motion, i32 0)
  br i1 %loaded, label %moving, label %release
moving:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %shutter = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 10
  store float 3.0, ptr %shutter, align 4
  store i32 1, ptr %cam, align 4
  %projective = call i1 @pbrt_camera_metadata(ptr %cam, ptr %view, ptr %ndc)
  call void @p7_chk(i1 %projective)
  ; First rows: (1,0,0,-1) for the view, (0.5,0,0,0) for NDC.
  %v = load <4 x i32>, ptr %view, align 16
  %n = load <4 x i32>, ptr %ndc, align 16
  %v_ok = icmp eq <4 x i32> %v, <i32 1065353216, i32 0, i32 0, i32 -1082130432>
  %n_ok = icmp eq <4 x i32> %n, <i32 1056964608, i32 0, i32 0, i32 0>
  %both = and <4 x i1> %v_ok, %n_ok
  %mask = bitcast <4 x i1> %both to i4
  %matched = icmp eq i4 %mask, -1
  call void @p7_chk(i1 %matched)
  %last = getelementptr i32, ptr %ndc, i64 15
  %w = load i32, ptr %last, align 4
  %last_one = icmp eq i32 %w, 1065353216
  call void @p7_chk(i1 %last_one)
  ; Spherical cameras do not have a projection. The output stays untouched.
  store i32 2, ptr %cam, align 4
  store i32 42, ptr %ndc, align 4
  %spherical = call i1 @pbrt_camera_metadata(ptr %cam, ptr %view, ptr %ndc)
  %absent = xor i1 %spherical, true
  %sentinel = load i32, ptr %ndc, align 4
  %untouched = icmp eq i32 %sentinel, 42
  %ok = and i1 %absent, %untouched
  call void @p7_chk(i1 %ok)
  br label %release
release:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @test_p7_motion() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  %visible = alloca %struct.Visible, align 32
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %slot = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 0, i32 2
  %origin = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 15
  %flags = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %vx = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 0
  call void @p7_begin(ptr @n_motion)
  %loaded = call i1 @p7_parse_scene(ptr %sc, ptr @s_motion, i32 0)
  br i1 %loaded, label %moving, label %release
moving:
  %motion = load ptr, ptr %slot, align 8
  %exists = icmp ne ptr %motion, null
  call void @p7_chk(i1 %exists)
  %world_x = load float, ptr %origin, align 4
  call void @motion_close(float %world_x, float 2.0)
  call void @motion_sample(ptr %sc, ptr %film, float 0.0, float 1.0, float -2.0)
  call void @motion_sample(ptr %sc, ptr %film, float 0.5, float 4.0, float 0.0)
  call void @motion_sample(ptr %sc, ptr %film, float 0.75, float 5.5, float 1.5)
  call void @motion_sample(ptr %sc, ptr %film, float 1.0, float 7.0, float 2.0)
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 32
  store %struct.Vec3f { float 1.5, float 0.0, float 1.0 }, ptr %si, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %sc, ptr %si, ptr null, i1 false, ptr null, i32 -1, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 5.5)
  %camera_x = load float, ptr %vx, align 4
  call void @motion_close(float %camera_x, float 0.0)
  store i32 512, ptr %flags, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %sc, ptr %si, ptr null, i1 false, ptr null, i32 -1, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 5.5)
  %fixed_x = load float, ptr %vx, align 4
  call void @motion_close(float %fixed_x, float 3.5)
  ; Scene finalization must preserve the motion even on reallocation.
  call void @pbrt_film_free(ptr %film)
  %status = call i32 @pbrt_scene_finalize(ptr %sc)
  %complete = icmp ne i32 %status, 0
  call void @p7_chk(i1 %complete)
  %after = load ptr, ptr %slot, align 8
  %retained = icmp eq ptr %motion, %after
  call void @p7_chk(i1 %retained)
  br label %release
release:
  call void @pbrt_scene_free(ptr %sc)
  %world = call i1 @p7_parse_scene(ptr %sc, ptr @s_motion, i32 1)
  br i1 %world, label %world_mode, label %next
world_mode:
  call void @motion_sample(ptr %sc, ptr %film, float 0.5, float 4.0, float 2.0)
  br label %next
next:
  call void @pbrt_scene_free(ptr %sc)
  %named = call i1 @p7_parse_scene(ptr %sc, ptr @s_named_motion, i32 0)
  br i1 %named, label %inverted, label %replacement
inverted:
  call void @motion_sample(ptr %sc, ptr %film, float 1.0, float 1.0, float -2.0)
  br label %replacement
replacement:
  call void @pbrt_scene_free(ptr %sc)
  %static = call i1 @p7_parse_scene(ptr %sc, ptr @s_static_motion, i32 0)
  %replaced = load ptr, ptr %slot, align 8
  %released = icmp eq ptr %replaced, null
  call void @p7_chk(i1 %released)
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

@n_rotation = private unnamed_addr constant [35 x i8] c"phase7/animated_rotation_and_shear\00"
declare i1 @pbrt_camera_frame(ptr, ptr, float, float, i32, ptr, ptr)
declare ptr @pbrt_camera_transform_at(ptr, float, ptr)
declare void @pbrt_xform_scale(float, float, float, ptr)
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr, %struct.Vec3f)

define internal void @motion_point(%struct.Vec3f %v, float %x, float %y, float %z) nounwind {
entry:
  %a = extractvalue %struct.Vec3f %v, 0
  %b = extractvalue %struct.Vec3f %v, 1
  %c = extractvalue %struct.Vec3f %v, 2
  call void @motion_close(float %a, float %x)
  call void @motion_close(float %b, float %y)
  call void @motion_close(float %c, float %z)
  ret void
}

define internal void @test_p7_rotation() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %a = alloca %struct.Transform, align 32
  %b = alloca %struct.Transform, align 32
  %frame = alloca %struct.Transform, align 32
  %scratch = alloca %struct.Transform, align 32
  call void @p7_begin(ptr @n_rotation)
  call void @pbrt_scene_init(ptr %sc)
  %slot = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 0, i32 2
  ; Choose the 20 degree arc across the 180 degree boundary.
  call void @pbrt_xform_rotate_deg(float 170.0, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %a)
  call void @pbrt_xform_rotate_deg(float -170.0, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %b)
  %short = call i1 @pbrt_camera_frame(ptr %a, ptr %b, float -1.0, float 1.0, i32 1, ptr %frame, ptr %slot)
  call void @p7_chk(i1 %short)
  %mid = call ptr @pbrt_camera_transform_at(ptr %sc, float 0.0, ptr %scratch)
  %back = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mid, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  call void @motion_point(%struct.Vec3f %back, float 0.0, float 0.0, float -1.0)
  ; Exact half turn exercises the largest-diagonal quaternion branch.
  call void @pbrt_xform_identity(ptr %a)
  call void @pbrt_xform_scale(float -1.0, float 1.0, float -1.0, ptr %b)
  %half = call i1 @pbrt_camera_frame(ptr %a, ptr %b, float 0.0, float 1.0, i32 1, ptr %frame, ptr %slot)
  call void @p7_chk(i1 %half)
  %rot = call ptr @pbrt_camera_transform_at(ptr %sc, float 0.5, ptr %scratch)
  %rot_inv = getelementptr %struct.Transform, ptr %rot, i64 0, i32 1
  %right = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %rot, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %original = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %rot_inv, %struct.Vec3f %right)
  call void @motion_point(%struct.Vec3f %right, float 1.0, float 0.0, float 0.0)
  call void @motion_point(%struct.Vec3f %original, float 0.0, float 0.0, float 1.0)
  ; Symmetric positive definite scale/shear has identity polar rotation.
  call void @pbrt_xform_scale(float 1.5, float 2.0, float 0.5, ptr %b)
  %r1 = getelementptr %struct.SquareMatrix4, ptr %b, i64 0, i32 0, i32 1
  store <4 x float> <float 1.5, float 0.25, float 0.0, float 8.0>, ptr %b, align 16
  store <4 x float> <float 0.25, float 2.0, float 0.0, float 0.0>, ptr %r1, align 16
  %b_inv = getelementptr %struct.Transform, ptr %b, i64 0, i32 1
  %invert = call i32 @pbrt_mat4_invert(ptr %b, ptr %b_inv)
  %valid = icmp ne i32 %invert, 0
  call void @p7_chk(i1 %valid)
  %shear = call i1 @pbrt_camera_frame(ptr %a, ptr %b, float 1.0, float 5.0, i32 1, ptr %frame, ptr %slot)
  call void @p7_chk(i1 %shear)
  %xf = call ptr @pbrt_camera_transform_at(ptr %sc, float 2.0, ptr %scratch)
  %inv = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %mapped = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf, %struct.Vec3f { float 2.0, float 1.0, float -1.0 })
  %restored = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %inv, %struct.Vec3f %mapped)
  call void @motion_point(%struct.Vec3f %mapped, float 4.3125, float 1.375, float -0.875)
  call void @motion_point(%struct.Vec3f %restored, float 2.0, float 1.0, float -1.0)
  ; A failed decomposition must not discard the previous owned motion.
  %old = load ptr, ptr %slot, align 8
  %r2 = getelementptr %struct.SquareMatrix4, ptr %b, i64 0, i32 0, i32 2
  store <4 x float> zeroinitializer, ptr %r2, align 16
  %bad = call i1 @pbrt_camera_frame(ptr %a, ptr %b, float 1.0, float 5.0, i32 1, ptr %frame, ptr %slot)
  %rejected = xor i1 %bad, true
  call void @p7_chk(i1 %rejected)
  %after = load ptr, ptr %slot, align 8
  %unchanged = icmp eq ptr %after, %old
  call void @p7_chk(i1 %unchanged)
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

@s_trajectory = private unnamed_addr constant [319 x i8] c"Film \22rgb\22 \22integer xresolution\22 32 \22integer yresolution\22 24\0ATransformTimes 1 3\0AActiveTransform StartTime\0ALookAt 0 1.6 -5 0 0.95 0.5 0 1 0\0AActiveTransform EndTime\0ALookAt -1 2.1 -4.3 0.1 0.95 0.6 0 1 0\0AActiveTransform All\0ACamera \22perspective\22 \22float fov\22 36 \22float shutteropen\22 1.2 \22float shutterclose\22 2.75\0AWorldBegin\0A\00"
@n_trajectory = private unnamed_addr constant [25 x i8] c"phase7/camera_trajectory\00"

; Direct CPU v4 samples of the moving LookAt pair in the camera parity scenes.
define internal void @check_trajectory(i32 %mode, float %time, float %direction, float %translation) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %scratch = alloca %struct.Transform, align 32
  %parsed = call i1 @p7_parse_scene(ptr %sc, ptr @s_trajectory, i32 %mode)
  br i1 %parsed, label %check, label %done
check:
  %frame = call ptr @pbrt_camera_transform_at(ptr %sc, float %time, ptr %scratch)
  %dx = getelementptr %struct.Transform, ptr %frame, i64 0, i32 0, i32 0, i32 0, i32 2
  %tx = getelementptr %struct.Transform, ptr %frame, i64 0, i32 1, i32 0, i32 0, i32 3
  %d = load float, ptr %dx, align 4
  %t = load float, ptr %tx, align 4
  %same_d = fcmp oeq float %d, %direction
  %same_t = fcmp oeq float %t, %translation
  call void @p7_chk(i1 %same_d)
  call void @p7_chk(i1 %same_t)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_trajectory() nounwind {
entry:
  call void @p7_begin(ptr @n_trajectory)
  call void @check_trajectory(i32 0, float 2.0, float f0x3DDD5521, float f0x2F42AC78)
  call void @check_trajectory(i32 1, float 2.0, float f0x3DDD5521, float f0xBC22C083)
  call void @check_trajectory(i32 2, float 2.75, float f0x3DA6603C, float f0x3ED65C76)
  call void @p7_end()
  ret void
}

declare <4 x float> @pbrt_mis_direct(float, <4 x float>, <4 x float>, float) nounwind memory(none)
declare float @pbrt_volpath_mis_density(<4 x float>, <4 x float>, <4 x float>, float, float, i1) nounwind
declare <4 x float> @pbrt_mis_emission(<4 x float>, float, <4 x float>) nounwind memory(none)

@n_mis_order = private unnamed_addr constant [22 x i8] c"phase7/path_mis_order\00"

define internal void @test_p7_mis_order() nounwind {
entry:
  call void @p7_begin(ptr @n_mis_order)
  %third = fdiv float 1.0, 3.0
  %seven = insertelement <4 x float> zeroinitializer, float 7.0, i32 0
  %nine = insertelement <4 x float> zeroinitializer, float 9.0, i32 0
  %f = insertelement <4 x float> zeroinitializer, float 0.375, i32 0
  %one = insertelement <4 x float> zeroinitializer, float 1.0, i32 0
  %beta = insertelement <4 x float> zeroinitializer, float %third, i32 0
  %beta2 = insertelement <4 x float> zeroinitializer, float 0.75, i32 0
  %area = call <4 x float> @pbrt_mis_direct(float 0.875, <4 x float> %nine, <4 x float> %f, float 3.0)
  %delta = call <4 x float> @pbrt_mis_direct(float 1.0, <4 x float> %seven, <4 x float> %one, float 3.0)
  %em = call <4 x float> @pbrt_mis_emission(<4 x float> %beta, float 0.75, <4 x float> %seven)
  %em2 = call <4 x float> @pbrt_mis_emission(<4 x float> %beta2, float %third, <4 x float> %seven)
  %v0 = extractelement <4 x float> %area, i32 0
  %v1 = extractelement <4 x float> %delta, i32 0
  %v2 = extractelement <4 x float> %em, i32 0
  %v3 = extractelement <4 x float> %em2, i32 0
  %ref = fdiv float 7.0, 3.0
  %a = fcmp oeq float %v0, 0.984375
  %b = fcmp oeq float %v1, %ref
  %c = fcmp oeq float %v2, 1.75
  %d = fcmp oeq float %v3, 1.75
  call void @p7_chk(i1 %a)
  call void @p7_chk(i1 %b)
  call void @p7_chk(i1 %c)
  call void @p7_chk(i1 %d)
  ; Forward throughput gives the float below 11.5 in both precisions.
  %steps = alloca [4 x <4 x float>], align 32
  %w0p = getelementptr <4 x float>, ptr %steps, i64 1
  %e1p = getelementptr <4 x float>, ptr %steps, i64 2
  %w1p = getelementptr <4 x float>, ptr %steps, i64 3
  %w0 = fmul float 13.0, f0x3DA2F983
  %w1 = fmul float 0.5, f0x3DA2F983
  %e0v = insertelement <4 x float> zeroinitializer, float 0.125, i32 0
  %w0v = insertelement <4 x float> zeroinitializer, float %w0, i32 0
  %w1v = insertelement <4 x float> zeroinitializer, float %w1, i32 0
  store <4 x float> %e0v, ptr %steps, align 16
  store <4 x float> %w0v, ptr %w0p, align 16
  store <4 x float> %f, ptr %e1p, align 16
  store <4 x float> %w1v, ptr %w1p, align 16
  %empty = call <4 x float> @pbrt_random_walk_unwind(ptr %steps, i32 0, <4 x float> %one)
  %walk = call <4 x float> @pbrt_random_walk_unwind(ptr %steps, i32 2, <4 x float> %one)
  %start = extractelement <4 x float> %empty, i32 0
  %end = extractelement <4 x float> %walk, i32 0
  %start_ok = fcmp oeq float %start, 1.0
  %end_ok = fcmp oeq float %end, 11.5
  call void @p7_chk(i1 %start_ok)
  call void @p7_chk(i1 %end_ok)
  ; Only lane zero is nonzero. Its weighted contribution is 7 * ((1/3) * 0.75).
  %light = call float @pbrt_volpath_mis_density(<4 x float> %seven, <4 x float> %seven, <4 x float> %beta, float 0.75, float 1.0, i1 true)
  %scatter = call float @pbrt_volpath_mis_density(<4 x float> zeroinitializer, <4 x float> %seven, <4 x float> %beta, float 1.0, float 0.75, i1 false)
  %both = call float @pbrt_volpath_mis_density(<4 x float> %seven, <4 x float> %seven, <4 x float> %beta, float 0.75, float 0.75, i1 false)
  %e = fcmp oeq float %light, 0.4375
  %fok = fcmp oeq float %scatter, 0.4375
  %g = fcmp oeq float %both, 0.875
  call void @p7_chk(i1 %e)
  call void @p7_chk(i1 %fok)
  call void @p7_chk(i1 %g)
  call void @p7_end()
  ret void
}

@n_balance = private unnamed_addr constant [30 x i8] c"phase7/extreme_affine_inverse\00"
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)

; Dividing each column separately would erase the second row.
define internal void @test_p7_balance() nounwind {
entry:
  %matrix = alloca %struct.SquareMatrix4, align 32
  call void @p7_begin(ptr @n_balance)
  %large = call float @pbrt_cpu_ldexpf(float 1.0, i32 100)
  %small = fdiv float 1.0, %large
  %neg = fneg float %small
  %r00 = insertelement <4 x float> zeroinitializer, float %large, i32 0
  %r01 = insertelement <4 x float> %r00, float %large, i32 1
  %r0 = insertelement <4 x float> %r01, float %large, i32 3
  %r10 = insertelement <4 x float> zeroinitializer, float %small, i32 0
  %r11 = insertelement <4 x float> %r10, float %neg, i32 1
  %r1 = insertelement <4 x float> %r11, float %small, i32 3
  %r2 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 2.0>, float %large, i32 2
  %row1 = getelementptr <4 x float>, ptr %matrix, i32 1
  %row2 = getelementptr <4 x float>, ptr %matrix, i32 2
  %row3 = getelementptr <4 x float>, ptr %matrix, i32 3
  store <4 x float> %r0, ptr %matrix, align 16
  store <4 x float> %r1, ptr %row1, align 16
  store <4 x float> %r2, ptr %row2, align 16
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %row3, align 16
  %success = call i32 @pbrt_mat4_invert(ptr %matrix, ptr %matrix)
  %solved = icmp ne i32 %success, 0
  call void @p7_chk(i1 %solved)
  %half_s = fmul float %small, 0.5
  %half_l = fmul float %large, 0.5
  %neg_l = fneg float %half_l
  %tz = fmul float %small, -2.0
  %p0 = getelementptr float, ptr %matrix, i32 0
  %v0 = load float, ptr %p0, align 4
  %ok0 = fcmp oeq float %v0, %half_s
  call void @p7_chk(i1 %ok0)
  %p1 = getelementptr float, ptr %matrix, i32 1
  %v1 = load float, ptr %p1, align 4
  %ok1 = fcmp oeq float %v1, %half_l
  call void @p7_chk(i1 %ok1)
  %p2 = getelementptr float, ptr %matrix, i32 3
  %v2 = load float, ptr %p2, align 4
  %ok2 = fcmp oeq float %v2, -1.0
  call void @p7_chk(i1 %ok2)
  %p3 = getelementptr float, ptr %matrix, i32 4
  %v3 = load float, ptr %p3, align 4
  %ok3 = fcmp oeq float %v3, %half_s
  call void @p7_chk(i1 %ok3)
  %p4 = getelementptr float, ptr %matrix, i32 5
  %v4 = load float, ptr %p4, align 4
  %ok4 = fcmp oeq float %v4, %neg_l
  call void @p7_chk(i1 %ok4)
  %p5 = getelementptr float, ptr %matrix, i32 7
  %v5 = load float, ptr %p5, align 4
  %ok5 = fcmp oeq float %v5, 0.0
  call void @p7_chk(i1 %ok5)
  %p6 = getelementptr float, ptr %matrix, i32 10
  %v6 = load float, ptr %p6, align 4
  %ok6 = fcmp oeq float %v6, %small
  call void @p7_chk(i1 %ok6)
  %p7 = getelementptr float, ptr %matrix, i32 11
  %v7 = load float, ptr %p7, align 4
  %ok7 = fcmp oeq float %v7, %tz
  call void @p7_chk(i1 %ok7)
  store <4 x float> zeroinitializer, ptr %row2, align 16
  %singular = call i32 @pbrt_mat4_invert(ptr %matrix, ptr %matrix)
  %rejected = icmp eq i32 %singular, 0
  call void @p7_chk(i1 %rejected)
  call void @p7_end()
  ret void
}

@n_ply_input = private unnamed_addr constant [24 x i8] c"phase7/ply_input_errors\00"
@p_ply_input = private unnamed_addr constant [19 x i8] c"build/p7_input.ply\00"
@p_ply_child = private unnamed_addr constant [20 x i8] c"build/p7_child.pbrt\00"
@s_ply_child = private unnamed_addr constant [72 x i8] c"# Included geometry\0A  Shape \22plymesh\22 \22string filename\22 \22p7_input.ply\22\0A\00"
@s_ply_quad = private unnamed_addr constant [189 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 4\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 2\0A1 0 2\0A0 1 2\0A1 1 2\0A4 0 1 3 2\0A\00"
@s_ply_short = private unnamed_addr constant [185 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 4\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 2\0A1 0 2\0A0 1 2\0A1 1 2\0A4 0 1\0A\00"
@n_ply_filter = private unnamed_addr constant [27 x i8] c"phase7/ply_supported_faces\00"
@p_ply_mixed = private unnamed_addr constant [32 x i8] c"tests/data/ply-face-filter.pbrt\00"
@s_ply_empty = private unnamed_addr constant [173 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 3\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 0\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 2\0A1 0 2\0A0 1 2\0A\00"
@s_ply_pentagon = private unnamed_addr constant [343 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 5\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aproperty float nx\0Aproperty float ny\0Aproperty float nz\0Aproperty float u\0Aproperty float v\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 2 0 0 1 0 0\0A1 0 2 0 0 1 1 0\0A1 1 2 0 0 1 1 1\0A0 1 2 0 0 1 0 1\0A0.5 1.5 2 0 0 1 0.5 1.5\0A5 0 1 2 4 3\0A\00"
@s_ply_pair = private unnamed_addr constant [85 x i8] c"WorldBegin\0AInclude \22p7_child.pbrt\22\0AShape \22plymesh\22 \22string filename\22 \22p7_input.ply\22\0A\00"
@s_ply_area = private unnamed_addr constant [62 x i8] c"WorldBegin\0AAreaLightSource \22diffuse\22\0AInclude \22p7_child.pbrt\22\0A\00"
@s_ply_unnamed = private unnamed_addr constant [28 x i8] c"WorldBegin\0AShape \22plymesh\22\0A\00"
@s_ply_absent = private unnamed_addr constant [62 x i8] c"WorldBegin\0AShape \22plymesh\22 \22string filename\22 \22p7_absent.ply\22\0A\00"
@s_ply_disp = private unnamed_addr constant [125 x i8] c"WorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22\0AShape \22plymesh\22 \22string filename\22 \22p7_input.ply\22 \22texture displacement\22 \22flat\22\0A\00"
@s_ply_area_disp = private unnamed_addr constant [151 x i8] c"WorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22\0AAreaLightSource \22diffuse\22\0AShape \22plymesh\22 \22string filename\22 \22p7_input.ply\22 \22texture displacement\22 \22flat\22\0A\00"

define internal void @check_ply_input(ptr %text, i1 %expected) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %w = call i32 @test_write_scene(ptr @p_source, ptr %text)
  %written = icmp ne i32 %w, 0
  call void @p7_chk(i1 %written)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_source, ptr %sc)
  %loaded = icmp ne i32 %parsed, 0
  %same = icmp eq i1 %loaded, %expected
  call void @p7_chk(i1 %same)
  call void @pbrt_scene_free(ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_source)
  ret void
}

define internal void @test_p7_ply_input_errors() nounwind {
entry:
  call void @p7_begin(ptr @n_ply_input)
  %child = call i32 @test_write_scene(ptr @p_ply_child, ptr @s_ply_child)
  %saved = icmp ne i32 %child, 0
  call void @p7_chk(i1 %saved)
  call void @check_ply_input(ptr @s_ply_unnamed, i1 false)
  call void @check_ply_input(ptr @s_ply_absent, i1 false)
  ; No input faces and no supported faces must both fail, including on retry.
  %empty = call i32 @test_write_scene(ptr @p_ply_input, ptr @s_ply_empty)
  %empty_saved = icmp ne i32 %empty, 0
  call void @p7_chk(i1 %empty_saved)
  call void @check_ply_input(ptr @s_ply_pair, i1 false)
  call void @check_ply_input(ptr @s_ply_area, i1 false)
  %pentagon = call i32 @test_write_scene(ptr @p_ply_input, ptr @s_ply_pentagon)
  %pentagon_saved = icmp ne i32 %pentagon, 0
  call void @p7_chk(i1 %pentagon_saved)
  call void @check_ply_input(ptr @s_ply_pair, i1 false)
  call void @check_ply_input(ptr @s_ply_area, i1 false)
  call void @check_ply_input(ptr @s_ply_disp, i1 false)
  call void @check_ply_input(ptr @s_ply_area_disp, i1 false)
  ; A quad-only mesh succeeds without producing any triangle buffers.
  %good = call i32 @test_write_scene(ptr @p_ply_input, ptr @s_ply_quad)
  %ready = icmp ne i32 %good, 0
  call void @p7_chk(i1 %ready)
  call void @check_ply_input(ptr @s_ply_pair, i1 true)
  call void @check_ply_input(ptr @s_ply_area, i1 true)
  ; Truncate just the face. Both deferred and immediate reads must fail.
  %bad = call i32 @test_write_scene(ptr @p_ply_input, ptr @s_ply_short)
  %replaced = icmp ne i32 %bad, 0
  call void @p7_chk(i1 %replaced)
  call void @check_ply_input(ptr @s_ply_pair, i1 false)
  call void @check_ply_input(ptr @s_ply_area, i1 false)
  call void @check_ply_input(ptr @s_ply_disp, i1 false)
  call void @check_ply_input(ptr @s_ply_area_disp, i1 false)
  %remove_input = call i32 @lml_fs_remove(ptr @p_ply_input)
  %remove_child = call i32 @lml_fs_remove(ptr @p_ply_child)
  call void @p7_end()
  ret void
}

@n_edge = private unnamed_addr constant [25 x i8] c"phase7/ply_extreme_edges\00"
@p_edge = private unnamed_addr constant [18 x i8] c"build/p7_edge.ply\00"
@s_edge = private unnamed_addr constant [328 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 3\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aproperty float nx\0Aproperty float ny\0Aproperty float nz\0Aproperty float u\0Aproperty float v\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aproperty int face_indices\0Aend_header\0A0 0 0 0 0 1 0 0\0A1 0 0 0 0 1 1 0\0A0 1 0 0 0 1 0 1\0A3 0 1 2 17\0A\00"
@s_edge_normal = private unnamed_addr constant [265 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AScale 1 1 1\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1\0A\00"
@s_edge_large = private unnamed_addr constant [285 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AScale 1e+024 1e+024 1e+024\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1e+024\0A\00"
@s_edge_small = private unnamed_addr constant [285 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AScale 1e-024 1e-024 1e-024\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1e-024\0A\00"
@s_edge_limit = private unnamed_addr constant [285 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AScale 1e+024 1e+024 1e+024\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 2e+024\0A\00"
@s_edge_stalled = private unnamed_addr constant [299 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0ATranslate 8388608.00000000 0 0\0AScale 1 1e-9 1\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1\0A\00"
@s_edge_rounding = private unnamed_addr constant [294 x i8] c"Option \22displacementedgescale\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AScale 1.01e18 2e16 1\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1.0101979546543718e18\0A\00"

declare i32 @pbrt_tri_face_index(ptr, i32) nounwind

; The pentagon (77) must never displace either retained face ID. Untagged
; mixed meshes use the triangle-only fallback during displacement.
define internal void @test_p7_ply_supported_faces() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p7_begin(ptr @n_ply_filter)
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_ply_mixed, ptr %sc)
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %nsp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nm = load i32, ptr %nmp, align 4
  %ns = load i32, ptr %nsp, align 4
  %nl = load i32, ptr %nlp, align 4
  %read = icmp ne i32 %parsed, 0
  %meshes_ok = icmp eq i32 %nm, 4
  %patches_ok = icmp eq i32 %ns, 2
  %lights_ok = icmp eq i32 %nl, 5
  %a = and i1 %read, %meshes_ok
  %b = and i1 %patches_ok, %lights_ok
  %ready = and i1 %a, %b
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %check, label %done
check:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %meshes = load ptr, ptr %mp, align 8
  %shapes = load ptr, ptr %sp, align 8
  %p0 = getelementptr %struct.PbrtShape, ptr %shapes, i64 0, i32 2
  %p1 = getelementptr %struct.PbrtShape, ptr %shapes, i64 1, i32 2
  %q0 = load i32, ptr %p0, align 4
  %q1 = load i32, ptr %p1, align 4
  %id0 = icmp eq i32 %q0, 42
  %id1 = icmp eq i32 %q1, 42
  call void @p7_chk(i1 %id0)
  call void @p7_chk(i1 %id1)
  br label %loop
loop:
  %i = phi i64 [ 0, %check ], [ %inc, %next ]
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %i
  %tp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %nt = load i32, ptr %tp, align 4
  %displaced = trunc i64 %i to i1
  %expected = select i1 %displaced, i32 3, i32 1
  %count_ok = icmp eq i32 %nt, %expected
  call void @p7_chk(i1 %count_ok)
  br i1 %count_ok, label %ids, label %next
ids:
  %untagged = icmp eq i64 %i, 1
  %want = select i1 %untagged, i32 0, i32 9
  %face = call i32 @pbrt_tri_face_index(ptr %mesh, i32 0)
  %same = icmp eq i32 %face, %want
  call void @p7_chk(i1 %same)
  br i1 %displaced, label %split, label %next
split:
  %quad = select i1 %untagged, i32 0, i32 42
  %left = call i32 @pbrt_tri_face_index(ptr %mesh, i32 1)
  %right = call i32 @pbrt_tri_face_index(ptr %mesh, i32 2)
  %first = icmp eq i32 %left, %quad
  %second = icmp eq i32 %right, %quad
  call void @p7_chk(i1 %first)
  call void @p7_chk(i1 %second)
  br label %next
next:
  %inc = add i64 %i, 1
  %more = icmp ult i64 %inc, 4
  br i1 %more, label %loop, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @edge_counts(ptr %text, i32 %triangles, i32 %vertices) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %loaded = call i1 @p7_parse_scene(ptr %sc, ptr %text, i32 0)
  br i1 %loaded, label %check, label %done
check:
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %n = load i32, ptr %np, align 4
  %one = icmp eq i32 %n, 1
  call void @p7_chk(i1 %one)
  br i1 %one, label %counts, label %done
counts:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %mesh = load ptr, ptr %mp, align 8
  %tp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %nt = load i32, ptr %tp, align 4
  %nv = load i32, ptr %mesh, align 4
  %t = icmp eq i32 %nt, %triangles
  %v = icmp eq i32 %nv, %vertices
  call void @p7_chk(i1 %t)
  call void @p7_chk(i1 %v)
  %any = icmp sgt i32 %nt, 0
  br i1 %any, label %faces, label %done
faces:
  ; Every descendant of the displaced PLY triangle inherits face 17.
  %i = phi i32 [ 0, %counts ], [ %next, %faces ]
  %id = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %i)
  %same = icmp eq i32 %id, 17
  call void @p7_chk(i1 %same)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %nt
  br i1 %more, label %faces, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

@n_disp_scale = private unnamed_addr constant [31 x i8] c"integrators/displacement_scale\00"
@s_edge_cli = private unnamed_addr constant [220 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1\0A\00"
@s_edge_override = private unnamed_addr constant [288 x i8] c"Option \22displacementedgescale\22 0.5\0AOption \22displacementedgescale\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ATexture \22flat\22 \22float\22 \22constant\22 \22float value\22 0\0AShape \22plymesh\22 \22string filename\22 \22p7_edge.ply\22 \22texture displacement\22 \22flat\22 \22float edgelength\22 1\0A\00"

declare void @pbrt_set_displacement_edge_scale(float)

; Parse several independent scenes under each CLI default. A scene setting
; replaces the CLI value, and the following parse starts at the CLI default.
define internal void @test_p7_displacement_scale() nounwind {
entry:
  call void @p7_begin(ptr @n_disp_scale)
  %saved = call i32 @test_write_scene(ptr @p_edge, ptr @s_edge)
  %written = icmp ne i32 %saved, 0
  call void @p7_chk(i1 %written)
  call void @pbrt_set_displacement_edge_scale(float 0.25)
  call void @edge_counts(ptr @s_edge_override, i32 1, i32 3)
  call void @edge_counts(ptr @s_edge_normal, i32 4, i32 6)
  call void @edge_counts(ptr @s_edge_cli, i32 64, i32 45)
  call void @pbrt_set_displacement_edge_scale(float 4.0)
  call void @edge_counts(ptr @s_edge_override, i32 1, i32 3)
  call void @edge_counts(ptr @s_edge_normal, i32 4, i32 6)
  call void @edge_counts(ptr @s_edge_cli, i32 1, i32 3)
  call void @pbrt_set_displacement_edge_scale(float 1.0)
  %removed = call i32 @lml_fs_remove(ptr @p_edge)
  call void @p7_end()
  ret void
}

define internal void @test_p7_ply_edges() nounwind {
entry:
  call void @p7_begin(ptr @n_edge)
  %saved = call i32 @test_write_scene(ptr @p_edge, ptr @s_edge)
  %written = icmp ne i32 %saved, 0
  call void @p7_chk(i1 %written)
  call void @edge_counts(ptr @s_edge_normal, i32 4, i32 6)
  call void @edge_counts(ptr @s_edge_large, i32 4, i32 6)
  call void @edge_counts(ptr @s_edge_small, i32 4, i32 6)
  call void @edge_counts(ptr @s_edge_limit, i32 1, i32 3)
  call void @edge_counts(ptr @s_edge_stalled, i32 1, i32 3)
  call void @edge_counts(ptr @s_edge_rounding, i32 1, i32 3)
  %removed = call i32 @lml_fs_remove(ptr @p_edge)
  call void @p7_end()
  ret void
}

@n_emitter = private unnamed_addr constant [28 x i8] c"phase7/emitter_extreme_area\00"
@p_emitter = private unnamed_addr constant [22 x i8] c"build/p7_emitter.pbrt\00"
@s_tiny_emitter = private unnamed_addr constant [437 x i8] c"Film \22rgb\22 \22integer xresolution\22 3 \22integer yresolution\22 1\0APixelFilter \22box\22\0ACamera \22orthographic\22 \22float screenwindow\22 [-3 3 -1 1]\0AIntegrator \22path\22 \22integer maxdepth\22 0\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22bool twosided\22 true \22rgb L\22 [1 1 1]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-9.09494701772928238e-13 -9.09494701772928238e-13 2 9.09494701772928238e-13 -9.09494701772928238e-13 2 0 9.09494701772928238e-13 2]\0A\00"
@s_large_emitter = private unnamed_addr constant [437 x i8] c"Film \22rgb\22 \22integer xresolution\22 3 \22integer yresolution\22 1\0APixelFilter \22box\22\0ACamera \22orthographic\22 \22float screenwindow\22 [-3 3 -1 1]\0AIntegrator \22path\22 \22integer maxdepth\22 0\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22bool twosided\22 true \22rgb L\22 [1 1 1]\0AShape \22trianglemesh\22 \22integer indices\22 [2 1 0] \22point3 P\22 [-1.09951162777600000e+12 -1.09951162777600000e+12 2 1.09951162777600000e+12 -1.09951162777600000e+12 2 0 1.09951162777600000e+12 2]\0A\00"

declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)

; A center ray must see the same emitter even when squaring the cross
; product would underflow or overflow. Both the area and its inverse fit.
define internal void @check_emitter(ptr %text, i32 %exponent) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %les = alloca %struct.LightLeSample, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  call void @pbrt_scene_init(ptr %sc)
  %saved = call i32 @test_write_scene(ptr @p_emitter, ptr %text)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_emitter, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_emitter)
  %read = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %read)
  br i1 %read, label %setup, label %done
setup:
  %result = call i32 @pbrt_scene_finalize(ptr %sc)
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %count_p, align 4
  %valid = icmp ne i32 %result, 0
  %exists = icmp eq i32 %count, 1
  %ok = and i1 %valid, %exists
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %check, label %done
check:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lt = load ptr, ptr %lights_p, align 8
  %meshes = load ptr, ptr %meshes_p, align 8
  %expected = call float @pbrt_cpu_ldexpf(float 2.0, i32 %exponent)
  %area_p = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 6
  %area = load float, ptr %area_p, align 4
  %area_ok = fcmp oeq float %area, %expected
  call void @p7_chk(i1 %area_ok)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f { float 0.25, float 0.75 }, %struct.Vec2f { float 0.125, float 0.75 }, float 0.5, <4 x float> %lams, ptr %les)
  %sampled = icmp ne i32 %le, 0
  call void @p7_chk(i1 %sampled)
  br i1 %sampled, label %density, label %trace
density:
  %pp = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %pdf = load float, ptr %pp, align 4
  %inverse = fdiv float 1.0, %expected
  %pdf_ok = fcmp oeq float %pdf, %inverse
  call void @p7_chk(i1 %pdf_ok)
  %tiny = icmp slt i32 %exponent, 0
  br i1 %tiny, label %fallback, label %trace
fallback:
  ; The Jacobian for this tiny triangle rounds differently from d^2 / area.
  %receiver = insertvalue %struct.Vec3f zeroinitializer, float -221.0, 2
  %position = insertvalue %struct.Vec3f zeroinitializer, float 2.0, 2
  %normal = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %jacobian = fdiv float 1.0, 49729.0
  %reference = fdiv float %inverse, %jacobian
  %li = call %struct.LightLiSample @pbrt_path_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %receiver, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, <4 x float> %lams)
  %li_pdf = extractvalue %struct.LightLiSample %li, 2
  %forward = fcmp oeq float %li_pdf, %reference
  call void @p7_chk(i1 %forward)
  %area_pdf = call float @pbrt_path_area_pdf(ptr %lt, ptr %meshes, i32 0, %struct.Vec3f %receiver, %struct.Vec3f zeroinitializer, %struct.Vec3f %position, %struct.Vec3f %normal, %struct.Vec3f %normal, %struct.Vec2f zeroinitializer)
  %reverse = fcmp oeq float %area_pdf, %reference
  call void @p7_chk(i1 %reverse)
  br label %trace
trace:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float 1.5, float 0.5 }, %struct.Vec2f zeroinitializer, float 0.5)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 8.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  call void @p7_chk(i1 %found)
  br i1 %found, label %evaluate, label %done
evaluate:
  %lid_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %lid = load i32, ptr %lid_p, align 4
  %correct_light = icmp eq i32 %lid, 0
  call void @p7_chk(i1 %correct_light)
  %n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %n = load %struct.Vec3f, ptr %n_p, align 4
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %Le = call <4 x float> @pbrt_light_area_l(ptr %lt, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.Vec3f %wo, <4 x float> %lams)
  %avg = call float @pbrt_spec_avg(<4 x float> %Le)
  %positive = fcmp ogt float %avg, 0.0
  %bounded = fcmp olt float %avg, 10.0
  %lit = and i1 %positive, %bounded
  call void @p7_chk(i1 %lit)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

@n_qa = private unnamed_addr constant [21 x i8] c"phase7/quadric_alpha\00"
@p_qa = private unnamed_addr constant [20 x i8] c"build/p7_alpha.pbrt\00"
@s_qa_sphere = private unnamed_addr constant [152 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AShape \22sphere\22 \22float radius\22 1 \22float zmin\22 -1 \22float zmax\22 1 \22float alpha\22 0.5\0A\00"
@s_qa_cylinder = private unnamed_addr constant [154 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AShape \22cylinder\22 \22float radius\22 1 \22float zmin\22 -1 \22float zmax\22 1 \22float alpha\22 0.5\0A\00"

declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

; In each pair v4 rejects the near hit. Only the first ray accepts the back.
define internal void @check_alpha_ray(ptr %tree, float %y, float %expected) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %ro = insertvalue %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, float %y, 1
  %rd = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %h = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 6.0, ptr %si)
  %p = call i32 @pbrt_bvh_intersect_p(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 6.0)
  %short = call i32 @pbrt_bvh_intersect_p(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 3.0)
  %no_front = icmp eq i32 %short, 0
  call void @p7_chk(i1 %no_front)
  %got = icmp ne i32 %h, 0
  %any = icmp ne i32 %p, 0
  %want = fcmp ogt float %expected, 0.0
  %correct = icmp eq i1 %want, %got
  %agrees = icmp eq i1 %want, %any
  call void @p7_chk(i1 %correct)
  call void @p7_chk(i1 %agrees)
  br i1 %got, label %distance, label %done
distance:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp, align 4
  %close = fcmp oeq float %t, %expected
  call void @p7_chk(i1 %close)
  br label %done
done:
  ret void
}

define internal void @check_alpha_shape(ptr %source, float %ok_y, float %no_y, float %rear) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %saved = call i32 @test_write_scene(ptr @p_qa, ptr %source)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_qa, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_qa)
  %ok = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %build, label %done
build:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %built, 0
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %check, label %done
check:
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  call void @check_alpha_ray(ptr %tree, float %ok_y, float %rear)
  call void @check_alpha_ray(ptr %tree, float %no_y, float 0.0)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_alpha_quadric() nounwind {
entry:
  call void @p7_begin(ptr @n_qa)
  call void @check_alpha_shape(ptr @s_qa_sphere, float 0.10546875, float -0.1328125, float f0x407FA49C)
  call void @check_alpha_shape(ptr @s_qa_cylinder, float -0.40625, float -0.05859375, float f0x407A7B10)
  call void @p7_end()
  ret void
}

define internal void @test_p7_emitter() nounwind {
entry:
  call void @p7_begin(ptr @n_emitter)
  call void @check_emitter(ptr @s_tiny_emitter, i32 -80)
  call void @check_emitter(ptr @s_large_emitter, i32 80)
  call void @p7_end()
  ret void
}

@n_hidden = private unnamed_addr constant [28 x i8] c"phase7/invisible_area_light\00"
@p_hidden = private unnamed_addr constant [21 x i8] c"build/p7_hidden.pbrt\00"
@s_hidden = private unnamed_addr constant [322 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22orthographic\22\0AIntegrator \22lightpath\22 \22integer maxdepth\22 0\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22bool twosided\22 true \22rgb L\22 [1 1 1]\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 1.75 1 -1 1.75 1 1 1.75 -1 1 1.75] \22integer indices\22 [0 2 1 0 3 2] \22float alpha\22 0\0A\00"
declare i32 @pbrt_light_is_delta(ptr)

@n_alpha_emitters = private unnamed_addr constant [27 x i8] c"phase7/alpha_emitter_class\00"
@p_alpha_emitters = private unnamed_addr constant [30 x i8] c"tests/data/alpha-emitter.pbrt\00"

@p7_masked_hit_name = private unnamed_addr constant [23 x i8] c"phase7/bdpt_masked_hit\00"
@p7_masked_near = private unnamed_addr constant [250 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0ACamera \22orthographic\22\0AWorldBegin\0ATranslate 0.25 0.125 0\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1] \22bool twosided\22 true\0AShape \22disk\22 \22float radius\22 0.5 \22float height\22 0.875 \22float alpha\22 0.5\0A\00"
@p7_masked_far = private unnamed_addr constant [249 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0ACamera \22orthographic\22\0AWorldBegin\0ATranslate 0.25 0.125 0\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1] \22bool twosided\22 true\0AShape \22disk\22 \22float radius\22 0.5 \22float height\22 2.25 \22float alpha\22 0.5\0A\00"
@p7_masked_tri = private unnamed_addr constant [207 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0ACamera \22orthographic\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22trianglemesh\22 \22point3 P\22 [0 0 2  2 0 2  0 2 2] \22float alpha\22 0.5\0A\00"
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare <4 x float> @pbrt_bdpt_connect_ex(ptr, ptr, <4 x float>, ptr, ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, i32)

; Test the camera-only (s=0,t=2) strategy. The ray hash admits each
; intersection, but v4's position hash rejects half of these emitters.
define internal void @check_masked_hit(ptr %text, %struct.Vec3f %origin, float %dz, float %z, i1 %emits) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %path = alloca [2 x %struct.BDPTVertex], align 32
  %packet = alloca %struct.SampledWavelengths, align 32
  %dims = alloca i32, align 4
  %splat = alloca i32, align 4
  %md = alloca [4 x %struct.Vec3f], align 8
  %loaded = call i1 @p7_parse_scene(ptr %sc, ptr %text, i32 0)
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %finish, label %done
finish:
  %status = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %status, 0
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %trace, label %done
trace:
  store [2 x %struct.BDPTVertex] zeroinitializer, ptr %path, align 32
  store i32 0, ptr %dims, align 4
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  store %struct.SampledWavelengths %swl, ptr %packet, align 32
  %r0 = insertvalue %struct.Ray zeroinitializer, %struct.Vec3f %origin, 0
  %r1 = insertvalue %struct.Ray %r0, float %dz, 1, 2
  %ray = insertvalue %struct.Ray %r1, i32 -1, 3
  %camera = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  call void @pbrt_camera_find_min_diffs(ptr %camera, ptr %md)
  %count = call i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, i32 2, ptr %path, ptr %md, float 1.0, ptr null, float 1.0)
  %two = icmp eq i32 %count, 2
  call void @p7_chk(i1 %two)
  br i1 %two, label %hit, label %done
hit:
  %surface = getelementptr %struct.BDPTVertex, ptr %path, i64 1
  %kind = load i32, ptr %surface, align 4
  %kind_ok = icmp eq i32 %kind, 2
  call void @p7_chk(i1 %kind_ok)
  %id_p = getelementptr %struct.BDPTVertex, ptr %surface, i64 0, i32 15
  %id = load i32, ptr %id_p, align 4
  %light_ok = icmp eq i32 %id, 0
  call void @p7_chk(i1 %light_ok)
  %z_p = getelementptr %struct.BDPTVertex, ptr %surface, i64 0, i32 7, i32 2
  %actual_z = load float, ptr %z_p, align 4
  %z_ok = fcmp oeq float %actual_z, %z
  call void @p7_chk(i1 %z_ok)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %L = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %ls, <4 x float> %lams, ptr null, ptr %path, i32 0, i32 2, ptr %dims, ptr @portal_center_1d, ptr @portal_center_2d, ptr null, ptr %splat, i32 0)
  %avg = call float @pbrt_spec_avg(<4 x float> %L)
  %lit = fcmp ogt float %avg, 0.0
  %dark = fcmp oeq float %avg, 0.0
  %correct = select i1 %emits, i1 %lit, i1 %dark
  call void @p7_chk(i1 %correct)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_masked_hit() nounwind {
entry:
  call void @p7_begin(ptr @p7_masked_hit_name)
  call void @check_masked_hit(ptr @p7_masked_near, %struct.Vec3f zeroinitializer, float 1.0, float 0.875, i1 true)
  call void @check_masked_hit(ptr @p7_masked_far, %struct.Vec3f zeroinitializer, float 1.0, float 2.25, i1 false)
  call void @check_masked_hit(ptr @p7_masked_tri, %struct.Vec3f { float 0.375, float 1.25, float 2.34375 }, float -1.0, float 2.0, i1 true)
  call void @check_masked_hit(ptr @p7_masked_tri, %struct.Vec3f { float 1.25, float 0.25, float 2.34375 }, float -1.0, float 2.0, i1 false)
  call void @p7_end()
  ret void
}

define internal void @test_p7_alpha_emitters() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %one = alloca %struct.PbrtScene, align 32
  %les = alloca %struct.LightLeSample, align 32
  call void @p7_begin(ptr @n_alpha_emitters)
  call void @pbrt_scene_init(ptr %sc)
  %parse = call i32 @pbrt_parse_scene_file(ptr @p_alpha_emitters, ptr %sc)
  %parsed = icmp ne i32 %parse, 0
  call void @p7_chk(i1 %parsed)
  br i1 %parsed, label %build, label %done
build:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %count_p, align 4
  %valid = icmp ne i32 %built, 0
  %complete = icmp eq i32 %count, 10
  %ready = and i1 %valid, %complete
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %setup, label %done
setup:
  store %struct.PbrtScene zeroinitializer, ptr %one, align 32
  %one_count = getelementptr %struct.PbrtScene, ptr %one, i64 0, i32 19
  store i32 1, ptr %one_count, align 4
  %one_light = getelementptr %struct.PbrtScene, ptr %one, i64 0, i32 18
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %base = load ptr, ptr %lights_p, align 8
  %meshes = load ptr, ptr %meshes_p, align 8
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  br label %check
check:
  %i = phi i32 [ 0, %setup ], [ %next, %check ]
  %light = getelementptr %struct.PbrtLight, ptr %base, i32 %i
  %index = uitofp i32 %i to float
  %center = fmul float %index, 3.0
  %x = fadd float %center, 0.25
  %receiver = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  ; Exact zero constants emit without a visible surface. Negative
  ; and nonconstant zero masks hide both the light and the disk.
  %invisible = icmp ult i32 %i, 4
  %visible = icmp eq i32 %i, 9
  %emits = or i1 %invisible, %visible
  store ptr %light, ptr %one_light, align 8
  %delta = call i32 @pbrt_light_is_delta(ptr %light)
  %is_delta = icmp ne i32 %delta, 0
  %class_ok = icmp eq i1 %is_delta, %invisible
  call void @p7_chk(i1 %class_ok)
  %allowed = call i1 @pbrt_simplevol_supported_lights(ptr %one)
  %simple_ok = icmp ne i1 %allowed, %invisible
  call void @p7_chk(i1 %simple_ok)
  %hit = call i32 @pbrt_bvh_intersect_p(ptr %tree, %struct.Vec3f %receiver, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0)
  %found = icmp ne i32 %hit, 0
  %hit_ok = icmp eq i1 %found, %visible
  call void @p7_chk(i1 %hit_ok)
  %li = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %receiver, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.25, float 0.75 }, float 0.5, <4 x float> %lams)
  %sample_type = extractvalue %struct.LightLiSample %li, 4
  %sample_delta = icmp ne i32 %sample_type, 0
  %delta_ok = icmp eq i1 %sample_delta, %invisible
  call void @p7_chk(i1 %delta_ok)
  %status = extractvalue %struct.LightLiSample %li, 5
  %pdf = extractvalue %struct.LightLiSample %li, 2
  %L = extractvalue %struct.LightLiSample %li, 0
  %L0 = extractelement <4 x float> %L, i32 0
  %success = icmp ne i32 %status, 0
  %positive = fcmp ogt float %pdf, 0.0
  %bright = fcmp ogt float %L0, 0.0
  %sampled = icmp eq i1 %success, %emits
  call void @p7_chk(i1 %sampled)
  %lit = and i1 %positive, %bright
  %li_ok = icmp eq i1 %lit, %emits
  call void @p7_chk(i1 %li_ok)
  %le = call i32 @pbrt_light_sample_le(ptr %light, ptr %meshes, %struct.Vec2f { float 0.25, float 0.75 }, %struct.Vec2f { float 0.25, float 0.75 }, float 0.5, <4 x float> %lams, ptr %les)
  %emitted = icmp ne i32 %le, 0
  %le_ok = icmp eq i1 %emitted, %emits
  call void @p7_chk(i1 %le_ok)
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 10
  br i1 %more, label %check, label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define internal void @test_p7_hidden() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %les = alloca %struct.LightLeSample, align 32
  call void @p7_begin(ptr @n_hidden)
  call void @pbrt_scene_init(ptr %sc)
  %saved = call i32 @test_write_scene(ptr @p_hidden, ptr @s_hidden)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @p_hidden, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @p_hidden)
  %read = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %read)
  br i1 %read, label %setup, label %done
setup:
  %result = call i32 @pbrt_scene_finalize(ptr %sc)
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %count_p, align 4
  %valid = icmp ne i32 %result, 0
  %exists = icmp sgt i32 %count, 0
  %ok = and i1 %valid, %exists
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %check, label %done
check:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lt = load ptr, ptr %lights_p, align 8
  %meshes = load ptr, ptr %meshes_p, align 8
  ; Invisible at t=1 but still able to illuminate the next vertex.
  %delta = call i32 @pbrt_light_is_delta(ptr %lt)
  %hidden = icmp ne i32 %delta, 0
  call void @p7_chk(i1 %hidden)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f { float 0.25, float 0.75 }, %struct.Vec2f { float 0.25, float 0.75 }, float 0.5, <4 x float> %lams, ptr %les)
  %sampled = icmp ne i32 %le, 0
  call void @p7_chk(i1 %sampled)
  %pp = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %pos = load float, ptr %pp, align 4
  %positive = fcmp ogt float %pos, 0.0
  call void @p7_chk(i1 %positive)
  %flags = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 9
  store i32 1, ptr %flags, align 4
  %delta2 = call i32 @pbrt_light_is_delta(ptr %lt)
  %visible = icmp eq i32 %delta2, 0
  call void @p7_chk(i1 %visible)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

@n_p7_gbuffer = private unnamed_addr constant [36 x i8] c"phase7/gbuffer_inverse_cancellation\00"
declare void @pbrt_visible_capture(ptr, ptr, ptr, ptr, ptr, i1, ptr, i32, ptr, %struct.TextureDiffs, <4 x float>, float)

define internal void @test_p7_gbuffer() nounwind {
entry:
  %cam = alloca %struct.PbrtCamera, align 32
  %film = alloca %struct.PbrtFilm, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  %visible = alloca %struct.Visible, align 32
  call void @p7_begin(ptr @n_p7_gbuffer)
  store %struct.PbrtCamera zeroinitializer, ptr %cam, align 32
  store %struct.PbrtFilm zeroinitializer, ptr %film, align 32
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 32
  %xf = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  ; #324 Inverse application groups z with translation, losing the
  ; unit offset before cancellation. Forward application would yield 1.
  %forward = getelementptr %struct.Transform, ptr %xf, i64 0, i32 0, i32 0, i32 1
  %inverse = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1, i32 0, i32 1
  store <4 x float> <float 0.0, float 1.0, float -1.0, float -1.0>, ptr %forward, align 16
  store <4 x float> <float 0.0, float 1.0, float 1.0, float 1.0>, ptr %inverse, align 16
  store %struct.Vec3f { float 0.0, float -9007199254740992.0, float 9007199254740992.0 }, ptr %si, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %cam, ptr %si, ptr null, i1 false, ptr null, i32 -1, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 0.0)
  %y_p = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 1
  %y = load float, ptr %y_p, align 4
  %inverse_ok = fcmp oeq float %y, 0.0
  call void @p7_chk(i1 %inverse_ok)
  %flags = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  store i32 512, ptr %flags, align 4
  %origin = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 15
  store %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %origin, align 4
  store %struct.Vec3f { float 0.0, float 2.0, float 3.0 }, ptr %si, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %cam, ptr %si, ptr null, i1 false, ptr null, i32 -1, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 0.0)
  %world_y = load float, ptr %y_p, align 4
  %world_ok = fcmp oeq float %world_y, 3.0
  call void @p7_chk(i1 %world_ok)
  call void @p7_end()
  ret void
}

@n_p7_albedo = private unnamed_addr constant [28 x i8] c"phase7/gbuffer_local_albedo\00"
declare void @pbrt_bsdf_diffuse_spectrum(ptr, <4 x float>)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)

define internal void @test_p7_albedo() nounwind {
entry:
  %cam = alloca %struct.PbrtCamera, align 32
  %film = alloca %struct.PbrtFilm, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  %visible = alloca %struct.Visible, align 32
  %mat = alloca %struct.PbrtMaterial, align 32
  call void @p7_begin(ptr @n_p7_albedo)
  store %struct.PbrtCamera zeroinitializer, ptr %cam, align 32
  store %struct.PbrtFilm zeroinitializer, ptr %film, align 32
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 32
  %xf = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  call void @pbrt_bsdf_diffuse_spectrum(ptr %mat, <4 x float> <float 0.125, float 0.375, float 0.625, float 0.875>)
  %wo = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %ns = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %dpdu = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %wo, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %ns, align 4
  store %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, ptr %dpdu, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %cam, ptr %si, ptr null, i1 false, ptr %mat, i32 0, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 0.0)
  %rho = getelementptr %struct.Visible, ptr %visible, i64 0, i32 2
  %flat = load <4 x float>, ptr %rho, align 16
  %red = extractelement <4 x float> %flat, i32 0
  %lit = fcmp ogt float %red, 0.0
  call void @p7_chk(i1 %lit)
  ; Tilting a diffuse frame must not change any local cosine.
  %normal = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 0.0, float 1.0, float 1.0 })
  store %struct.Vec3f %normal, ptr %ns, align 4
  call void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %cam, ptr %si, ptr null, i1 false, ptr %mat, i32 0, ptr null, %struct.TextureDiffs zeroinitializer, <4 x float> zeroinitializer, float 0.0)
  %tilted = load <4 x float>, ptr %rho, align 16
  %same = fcmp oeq <4 x float> %flat, %tilted
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @p7_chk(i1 %ok)
  call void @p7_end()
  ret void
}

@n_p7_strategies = private unnamed_addr constant [33 x i8] c"phase7/strategy_film_and_density\00"
declare i1 @pbrt_bdpt_strategy_films(ptr, ptr)
declare i1 @pbrt_bdpt_finish_strategies(ptr, ptr, float, i1)
declare float @pbrt_bdpt_vertex_convert_density(ptr, float, ptr)

define internal void @test_p7_strategies() nounwind {
entry:
  %slot = alloca ptr, align 8
  %sc = alloca %struct.PbrtScene, align 32
  %camera = alloca %struct.BDPTVertex, align 32
  %hit = alloca %struct.BDPTVertex, align 32
  call void @p7_begin(ptr @n_p7_strategies)
  store %struct.PbrtScene zeroinitializer, ptr %sc, align 32
  store %struct.BDPTVertex zeroinitializer, ptr %camera, align 32
  store %struct.BDPTVertex zeroinitializer, ptr %hit, align 32
  %area = getelementptr %struct.BDPTVertex, ptr %camera, i64 0, i32 3
  %pos = getelementptr %struct.BDPTVertex, ptr %hit, i64 0, i32 7
  %normal = getelementptr %struct.BDPTVertex, ptr %hit, i64 0, i32 10
  %surface = getelementptr %struct.BDPTVertex, ptr %hit, i64 0, i32 16
  %infinite = getelementptr %struct.BDPTVertex, ptr %hit, i64 0, i32 17
  store float 12.0, ptr %area, align 4
  store i32 1, ptr %surface, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, ptr %normal, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, ptr %pos, align 4
  %pdf0 = call float @pbrt_bdpt_vertex_convert_density(ptr %camera, float 6.0, ptr %hit)
  %correct0 = fcmp oeq float %pdf0, 0.5
  call void @p7_chk(i1 %correct0)
  store %struct.Vec3f { float 0.0, float 0.0, float 8.0 }, ptr %pos, align 4
  %pdf1 = call float @pbrt_bdpt_vertex_convert_density(ptr %camera, float 6.0, ptr %hit)
  %correct1 = fcmp oeq float %pdf1, 0.5
  call void @p7_chk(i1 %correct1)
  store float 0.0, ptr %area, align 4
  %pdf2 = call float @pbrt_bdpt_vertex_convert_density(ptr %camera, float 6.0, ptr %hit)
  %correct2 = fcmp oeq float %pdf2, 0.09375
  call void @p7_chk(i1 %correct2)
  store i32 1, ptr %infinite, align 4
  %pdf3 = call float @pbrt_bdpt_vertex_convert_density(ptr %camera, float 6.0, ptr %hit)
  %correct3 = fcmp oeq float %pdf3, 6.0
  call void @p7_chk(i1 %correct3)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %depth = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %flags = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %init = call i32 @pbrt_film_init(ptr %film, i32 8, i32 4, i32 2, i32 1, i32 6, i32 3, float 3.0, ptr null)
  %ok = icmp ne i32 %init, 0
  call void @p7_chk(i1 %ok)
  %ir = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %options = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %wb = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 0
  store float 0.25, ptr %ir, align 4
  store i32 27, ptr %options, align 4
  store float 4200.0, ptr %wb, align 4
  store i32 2, ptr %depth, align 4
  store ptr %film, ptr %slot, align 8
  %off = call i1 @pbrt_bdpt_strategy_films(ptr %sc, ptr %slot)
  call void @p7_chk(i1 %off)
  %none = load ptr, ptr %slot, align 8
  %disabled = icmp eq ptr %none, null
  call void @p7_chk(i1 %disabled)
  ; Try an empty film before retrying with the original size. A failed
  ; setup must not publish a partial array or invalidate the original film.
  store i32 1, ptr %flags, align 4
  store ptr %film, ptr %slot, align 8
  %pixels_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %before = load ptr, ptr %pixels_p, align 8
  store i32 0, ptr %film, align 4
  %invalid_size = call i1 @pbrt_bdpt_strategy_films(ptr %sc, ptr %slot)
  %failed_init = xor i1 %invalid_size, true
  call void @p7_chk(i1 %failed_init)
  %partial = load ptr, ptr %slot, align 8
  %empty = icmp eq ptr %partial, null
  call void @p7_chk(i1 %empty)
  %after = load ptr, ptr %pixels_p, align 8
  %preserved = icmp eq ptr %before, %after
  call void @p7_chk(i1 %preserved)
  store i32 8, ptr %film, align 4
  store i32 2, ptr %flags, align 4
  %ready = call i1 @pbrt_bdpt_strategy_films(ptr %sc, ptr %slot)
  call void @p7_chk(i1 %ready)
  %films = load ptr, ptr %slot, align 8
  %enabled = icmp ne ptr %films, null
  call void @p7_chk(i1 %enabled)
  br i1 %enabled, label %verify, label %done
verify:
  %a_x0_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 2
  %a_x0 = load i32, ptr %a_x0_p, align 4
  %check_x0 = icmp eq i32 %a_x0, 2
  call void @p7_chk(i1 %check_x0)
  %a_y1_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 5
  %a_y1 = load i32, ptr %a_y1_p, align 4
  %check_y1 = icmp eq i32 %a_y1, 3
  call void @p7_chk(i1 %check_y1)
  %a_ir_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 6
  %a_ir = load float, ptr %a_ir_p, align 4
  %check_ir = fcmp oeq float %a_ir, 0.25
  call void @p7_chk(i1 %check_ir)
  %a_max_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 7
  %a_max = load float, ptr %a_max_p, align 4
  %check_max = fcmp oeq float %a_max, 3.0
  call void @p7_chk(i1 %check_max)
  %a_options_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 8
  %a_options = load i32, ptr %a_options_p, align 4
  %check_options = icmp eq i32 %a_options, 24
  call void @p7_chk(i1 %check_options)
  %a_wb_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 12, i32 0
  %a_wb = load float, ptr %a_wb_p, align 4
  %check_wb = fcmp oeq float %a_wb, 4200.0
  call void @p7_chk(i1 %check_wb)
  %orig_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %a_pixels_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 9
  %a_splat_p = getelementptr %struct.PbrtFilm, ptr %films, i64 4, i32 10
  %b_splat_p = getelementptr %struct.PbrtFilm, ptr %films, i64 5, i32 10
  %orig = load ptr, ptr %orig_p, align 8
  %a_pixels = load ptr, ptr %a_pixels_p, align 8
  %a_splat = load ptr, ptr %a_splat_p, align 8
  %b_splat = load ptr, ptr %b_splat_p, align 8
  %own = icmp ne ptr %orig, %a_pixels
  %a_ok = icmp eq ptr %a_splat, null
  %b_ok = icmp ne ptr %b_splat, null
  call void @p7_chk(i1 %own)
  call void @p7_chk(i1 %a_ok)
  call void @p7_chk(i1 %b_ok)
  %discarded = call i1 @pbrt_bdpt_finish_strategies(ptr %sc, ptr %films, float 1.0, i1 false)
  call void @p7_chk(i1 %discarded)
  br label %done
done:
  call void @pbrt_film_free(ptr %film)
  call void @p7_end()
  ret void
}

define internal void @test_p7_masked() nounwind {
entry:
  %xf = alloca %struct.Transform, align 32
  %cam = alloca %struct.PbrtCamera, align 32
  %film = alloca %struct.PbrtFilm, align 8
  %filter = alloca %struct.PbrtFilter, align 8
  %sample = alloca %struct.BDPTCameraWiSample, align 8
  %raster = alloca %struct.Vec2f, align 8
  %pos = alloca float, align 4
  %dir = alloca float, align 4
  %weight = alloca float, align 4
  %cached = alloca float, align 4
  call void @p7_begin(ptr @n_p7_masked)
  %saved = call i32 @test_write_scene(ptr @p7_lens_path, ptr @p7_lens_text)
  %written = icmp ne i32 %saved, 0
  call void @p7_chk(i1 %written)
  %id = call i32 @pbrt_realistic_lens_load_mask(ptr @p7_lens_path, float 16.0, float 2.0, float 35.0, ptr @p7_lens_mask)
  %loaded = icmp sge i32 %id, 0
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %init, label %done
init:
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %init_film = call i32 @pbrt_film_init(ptr %film, i32 80, i32 40, i32 16, i32 8, i32 64, i32 32, float f0x7F800000, ptr %filter)
  %ready = icmp ne i32 %init_film, 0
  call void @p7_chk(i1 %ready)
  call void @pbrt_xform_identity(ptr %xf)
  %kind = add i32 %id, 3
  call void @pbrt_camera_init(ptr %cam, i32 %kind, ptr %xf, float 45.0, i32 80, i32 40, float 0.0, float 2.0, float 0.125, float 0.625, i32 7, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  ; v4 retains .001f for the film diagonal and the paraxial ray height.
  %probe = call %struct.Ray @pbrt_camera_generate_ray_pdf(ptr %cam, %struct.Vec2f { float 53.0, float 13.0 }, %struct.Vec2f { float 0.5625, float 0.625 }, float 0.75, ptr %weight, ptr %cached)
  %probe_x = extractvalue %struct.Ray %probe, 1, 0
  %probe_w = load float, ptr %weight, align 4
  %probe_pdf = load float, ptr %cached, align 4
  %exact_x = fcmp oeq float %probe_x, f0x3DC5B872
  %exact_w = fcmp oeq float %probe_w, f0x3E317DBC
  %exact_pdf = fcmp oeq float %probe_pdf, f0x413A85DF
  call void @p7_chk(i1 %exact_x)
  call void @p7_chk(i1 %exact_w)
  call void @p7_chk(i1 %exact_pdf)
  %ray = call %struct.Ray @pbrt_camera_generate_ray_pdf(ptr %cam, %struct.Vec2f { float 53.0, float 13.0 }, %struct.Vec2f { float f0x3F051EB8, float f0x3F2E147B }, float 0.75, ptr %weight, ptr %cached)
  %wt = load float, ptr %weight, align 4
  %pd = load float, ptr %cached, align 4
  %positive = fcmp ogt float %wt, 0.0
  %cache_ok = fcmp ogt float %pd, 0.0
  call void @p7_chk(i1 %positive)
  call void @p7_chk(i1 %cache_ok)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %we = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %raster)
  %got = load %struct.Vec2f, ptr %raster, align 8
  %x = extractvalue %struct.Vec2f %got, 0
  %y = extractvalue %struct.Vec2f %got, 1
  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pos, ptr %dir)
  %p = load float, ptr %pos, align 4
  %d = load float, ptr %dir, align 4
  ; A normalized square stop transmits pi over one quarter of the image.
  %okw = call i1 @rel_close(float %we, float f0x45C85B4F, float f0x38D1B717)
  %okx = call i1 @rel_close(float %x, float 53.0, float f0x38D1B717)
  %oky = call i1 @rel_close(float %y, float 13.0, float f0x38D1B717)
  %okp = call i1 @rel_close(float %p, float f0x4544EF17, float f0x38D1B717)
  %okd = call i1 @rel_close(float %d, float %pd, float f0x38D1B717)
  call void @p7_chk(i1 %okw)
  call void @p7_chk(i1 %okx)
  call void @p7_chk(i1 %oky)
  call void @p7_chk(i1 %okp)
  call void @p7_chk(i1 %okd)
  %reverse = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float -1.0)
  %outside = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %rd)
  %back = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %reverse, ptr null)
  %off = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %outside, %struct.Vec3f %rd, ptr null)
  %reject_back = fcmp oeq float %back, 0.0
  %reject_off = fcmp oeq float %off, 0.0
  call void @p7_chk(i1 %reject_back)
  call void @p7_chk(i1 %reject_off)
  %target = call %struct.Vec3f @pbrt_vec3_make(float f0xBDF5C28F, float f0xBDF5C28F, float 2.0)
  %sampled = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %target, %struct.Vec2f { float 0.75, float 0.75 }, ptr %sample)
  %valid = icmp ne i32 %sampled, 0
  call void @p7_chk(i1 %valid)
  br i1 %valid, label %check, label %edge
check:
  %s = load %struct.BDPTCameraWiSample, ptr %sample, align 8
  %importance = extractvalue %struct.BDPTCameraWiSample %s, 0
  %direction_pdf = extractvalue %struct.BDPTCameraWiSample %s, 6
  %ok_i = call i1 @rel_close(float %importance, float f0x45C85B4F, float f0x38D1B717)
  %ok_dir = fcmp ogt float %direction_pdf, 0.0
  call void @p7_chk(i1 %ok_i)
  call void @p7_chk(i1 %ok_dir)
  br label %edge
edge:
  %blocked = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %target, %struct.Vec2f { float f0x3F59999A, float f0x3F59999A }, ptr %sample)
  %reject = icmp eq i32 %blocked, 0
  call void @p7_chk(i1 %reject)
  call void @pbrt_realistic_lens_release(i32 %id)
  call void @pbrt_film_free(ptr %film)
  br label %done
done:
  call void @p7_end()
  ret void
}

@n_p7_origin = private unnamed_addr constant [27 x i8] c"phase7/orthographic_origin\00", align 1

define internal void @test_p7_origin() nounwind {
entry:
  %xf = alloca %struct.Transform, align 32
  %cam = alloca %struct.PbrtCamera, align 32
  %film = alloca %struct.PbrtFilm, align 8
  %filter = alloca %struct.PbrtFilter, align 8
  %raster = alloca %struct.Vec2f, align 8
  call void @p7_begin(ptr @n_p7_origin)
  call void @pbrt_xform_identity(ptr %xf)
  ; Camera y = (world y + world z) + 0.6.
  %offset = fdiv float 3.0, 5.0
  %ty = fsub float -4.0, %offset
  %id = load %struct.Transform, ptr %xf, align 32
  %a = insertvalue %struct.Transform %id, <4 x float> <float 0.0, float 1.0, float -1.0, float 0.0>, 0, 0, 1
  %b = insertvalue %struct.Transform %a, <4 x float> <float 0.0, float 0.0, float 1.0, float 4.0>, 0, 0, 2
  %c = insertvalue %struct.Transform %b, <4 x float> <float 0.0, float 1.0, float 1.0, float 0.0>, 1, 0, 1
  %d = insertvalue %struct.Transform %c, <4 x float> <float 0.0, float 0.0, float 1.0, float -4.0>, 1, 0, 2
  store %struct.Transform %d, ptr %xf, align 32
  %ty_f = getelementptr %struct.Transform, ptr %xf, i64 0, i32 0, i32 0, i32 1, i32 3
  %ty_i = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1, i32 0, i32 1, i32 3
  store float %ty, ptr %ty_f, align 4
  store float %offset, ptr %ty_i, align 4
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %ok = call i32 @pbrt_film_init(ptr %film, i32 80, i32 40, i32 0, i32 0, i32 80, i32 40, float f0x7F800000, ptr %filter)
  %init = icmp ne i32 %ok, 0
  call void @p7_chk(i1 %init)
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf, float 90.0, i32 80, i32 40, float 0.0, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 1.0, float -1.0, float 1.0)
  %we = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f { float 0.0, float -4.0, float 4.0 }, %struct.Vec3f { float 0.0, float -1.0, float 1.0 }, ptr %raster)
  %p = load %struct.Vec2f, ptr %raster, align 8
  %x = extractvalue %struct.Vec2f %p, 0
  %y = extractvalue %struct.Vec2f %p, 1
  %wx = fcmp oeq float %x, 40.0
  %wy = fcmp oeq float %y, 8.0
  %ww = fcmp oeq float %we, 0.25
  call void @p7_chk(i1 %wx)
  call void @p7_chk(i1 %wy)
  call void @p7_chk(i1 %ww)
  call void @pbrt_film_free(ptr %film)
  call void @p7_end()
  ret void
}

define internal void @test_p7_reverse() nounwind {
entry:
  %xf = alloca %struct.Transform, align 32
  %cam = alloca %struct.PbrtCamera, align 32
  %film = alloca %struct.PbrtFilm, align 8
  %filter = alloca %struct.PbrtFilter, align 8
  call void @p7_begin(ptr @n_p7_reverse)
  call void @pbrt_xform_identity(ptr %xf)
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %ok0 = call i32 @pbrt_film_init(ptr %film, i32 80, i32 40, i32 0, i32 0, i32 80, i32 40, float f0x7F800000, ptr %filter)
  %init0 = icmp ne i32 %ok0, 0
  call void @p7_chk(i1 %init0)
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf, float 90.0, i32 80, i32 40, float 0.0, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; parallel near
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 2.0, float -0.5, float 2.0 }, float f0x3DAAAAAB, float 1.0, float f0x3DAAAAAB, float 1.0, float 60.0, float 20.0)
  ; parallel far
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 2.0, float -0.5, float 11.0 }, float f0x3DAAAAAB, float 1.0, float f0x3DAAAAAB, float 1.0, float 60.0, float 20.0)
  ; parallel behind
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 2.0, float -0.5, float -1.0 }, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf, float 90.0, i32 80, i32 40, float 0.25, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; ortho aperture
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 2.0, float -0.5, float 4.0 }, float f0x40A2F983, float f0x3FEA5567, float f0x4125CF49, float f0x42DFC5A8, float 60.0, float 20.0)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 80, i32 40, float 0.25, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; perspective aperture
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 8.0, float -2.0, float 4.0 }, float f0x40A2F983, float f0x3F7795A9, float f0x41326D78, float f0x446C6D07, float 60.0, float 20.0)
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float 90.0, i32 80, i32 40, float 0.0, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; equal area
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 1.0, float 0.0, float 1.0 }, float 1.0, float f0x3DA2F983, float f0x3DA2F983, float 2.0, float 60.0, float 30.0)
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float -90.0, i32 80, i32 40, float 0.0, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; latlong
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 1.0, float f0x3D4F817B, float f0x3D4F817B, float 1.0, float 20.0, float 20.0)
  ; pole
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_film_free(ptr %film)
  store %struct.PbrtFilter { i32 0, float 2.0, float 2.0, float 0.0, float 0.0 }, ptr %filter, align 8
  %ok8 = call i32 @pbrt_film_init(ptr %film, i32 1, i32 1, i32 0, i32 0, i32 1, i32 1, float f0x7F800000, ptr %filter)
  %init8 = icmp ne i32 %ok8, 0
  call void @p7_chk(i1 %init8)
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float 90.0, i32 1, i32 1, float 0.0, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -1.0, float 3.0, float -2.0, float 1.0)
  ; wide seam
  call void @check_reverse(ptr %cam, ptr %film, %struct.Vec3f { float 1.0, float 0.0, float 1.0 }, float 1.0, float f0x3FA2F983, float f0x3FA2F983, float 2.0, float -1.0, float -1.0)
  call void @pbrt_film_free(ptr %film)
  call void @p7_end()
  ret void
}

@s_nested = private unnamed_addr constant [752 x i8] c"Option \22rendercoordsys\22 \22world\22\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0ATransformTimes 2 4\0ACamera \22perspective\22\0AWorldBegin\0AObjectBegin \22carrier\22\0AAttributeBegin\0ATranslate -2 0 0\0AShape \22sphere\22 \22float radius\22 0.125\0AAttributeEnd\0AActiveTransform EndTime\0ATranslate 2 0 0\0AActiveTransform All\0AShape \22sphere\22 \22float radius\22 0.125\0AObjectEnd\0AAttributeBegin\0AActiveTransform EndTime\0ATranslate 0 2 0\0AScale 3 1 1\0AActiveTransform All\0AObjectInstance \22carrier\22\0AAttributeEnd\0ATranslate 0 -5 0\0AObjectInstance \22carrier\22\0AIdentity\0AObjectBegin \22swing\22\0ATranslate 2 0 0\0AShape \22sphere\22 \22float radius\22 0.125\0AObjectEnd\0ATranslate 0 8 0\0AActiveTransform StartTime\0ARotate -80 0 0 1\0AActiveTransform EndTime\0ARotate 80 0 0 1\0AActiveTransform All\0AObjectInstance \22swing\22\0A\00", align 1
@n_nested = private unnamed_addr constant [29 x i8] c"phase7/nested_animated_shape\00", align 1
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)

define internal void @p7_nested_ray(ptr %tree, float %x, float %y, float %time, i32 %expected) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %a = insertvalue %struct.Vec3f poison, float %x, 0
  %b = insertvalue %struct.Vec3f %a, float %y, 1
  %ro = insertvalue %struct.Vec3f %b, float -5.0, 2
  %rd = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si, float %time)
  %shadow = call i32 @pbrt_bvh_intersect_p_at(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, float %time)
  %short = call i32 @pbrt_bvh_intersect_p_at(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 4.0, float %time)
  %correct = icmp eq i32 %hit, %expected
  %agrees = icmp eq i32 %shadow, %expected
  %bounded = icmp eq i32 %short, 0
  call void @p7_chk(i1 %correct)
  call void @p7_chk(i1 %agrees)
  call void @p7_chk(i1 %bounded)
  ret void
}

@n_seeds = private unnamed_addr constant [19 x i8] c"phase7/scene_seeds\00", align 1
@s_seed0 = private unnamed_addr constant [146 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22independent\22 \22integer seed\22 0\0AIntegrator \22sppm\22\0AOption \22seed\22 311\0AWorldBegin\0A\00", align 1
@s_seed1 = private unnamed_addr constant [146 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22independent\22\0AIntegrator \22sppm\22 \22integer seed\22 719\0AOption \22seed\22 0\0AWorldBegin\0A\00", align 1

define internal void @check_scene_seeds(ptr %text, i32 %global, i32 %sampler, i32 %photon) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %parsed = call i1 @p7_parse_scene(ptr %sc, ptr %text, i32 1)
  %gptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 50
  %sptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %pptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %g = load i32, ptr %gptr, align 4
  %s = load i32, ptr %sptr, align 4
  %p = load i32, ptr %pptr, align 4
  %gok = icmp eq i32 %g, %global
  %sok = icmp eq i32 %s, %sampler
  %pok = icmp eq i32 %p, %photon
  call void @p7_chk(i1 %gok)
  call void @p7_chk(i1 %sok)
  call void @p7_chk(i1 %pok)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_p7_seeds() nounwind {
entry:
  call void @p7_begin(ptr @n_seeds)
  call void @check_scene_seeds(ptr @s_seed0, i32 311, i32 0, i32 311)
  call void @check_scene_seeds(ptr @s_seed1, i32 0, i32 0, i32 719)
  call void @p7_end()
  ret void
}

define internal void @test_p7_nested() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @p7_begin(ptr @n_nested)
  %parsed = call i1 @p7_parse_scene(ptr %sc, ptr @s_nested, i32 1)
  br i1 %parsed, label %build, label %done
build:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ok = icmp ne i32 %built, 0
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %check, label %done
check:
  ; At mid-shutter the sphere is at x=2*1=2. Combining the two
  ; transforms before interpolation would put the sphere at x=3.
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  call void @p7_nested_ray(ptr %tree, float 0.0, float 0.0, float 0.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float 2.0, float 1.0, float 3.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float 3.0, float 1.0, float 3.0, i32 0)
  call void @p7_nested_ray(ptr %tree, float 0.0, float 1.0, float 3.0, i32 0)
  call void @p7_nested_ray(ptr %tree, float 6.0, float 2.0, float 5.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float -4.0, float 1.0, float 3.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float 1.0, float -5.0, float 3.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float 0.0, float -5.0, float 3.0, i32 0)
  ; The swinging instance reaches x=2 only between its endpoints.
  call void @p7_nested_ray(ptr %tree, float 2.0, float 8.0, float 2.0, i32 0)
  call void @p7_nested_ray(ptr %tree, float 2.0, float 8.0, float 3.0, i32 1)
  call void @p7_nested_ray(ptr %tree, float 2.0, float 8.0, float 4.0, i32 0)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

declare i1 @pbrt_simplevol_supported_lights(ptr)
declare i32 @pbrt_simplevol_surface(ptr, ptr, ptr, <4 x float>, %struct.TextureDiffs)

; No render is needed to exercise the light preflight and BSDF decisions.
define internal void @check_simplevol_surface(<4 x float> %lams) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %samp = alloca %struct.PbrtSampler, align 32
  %mat = alloca %struct.PbrtMaterial, align 32
  %light = alloca %struct.PbrtLight, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  store %struct.PbrtScene zeroinitializer, ptr %sc, align 32
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 32
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 32
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  store ptr %light, ptr %lp, align 8
  store i32 1, ptr %nl, align 4
  %point = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  %reject_point = xor i1 %point, true
  call void @p7_chk(i1 %reject_point)
  store i32 3, ptr %light, align 4
  %area = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  call void @p7_chk(i1 %area)
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %tex = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %color = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  store ptr %mat, ptr %mp, align 8
  store i32 1, ptr %nm, align 4
  store i32 -1, ptr %tex, align 4
  %wo = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %ng = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ns = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %du = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %wo, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %ng, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %ns, align 4
  store %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, ptr %du, align 4
  call void @pbrt_sampler_init(ptr %samp, i32 1, i32 4, i32 11)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 0, i32 0, i32 0, i32 0)
  store i32 6, ptr %mat, align 4
  %pass = call i32 @pbrt_simplevol_surface(ptr %sc, ptr %si, ptr %samp, <4 x float> %lams, %struct.TextureDiffs zeroinitializer)
  %pass_ok = icmp eq i32 %pass, 0
  call void @p7_chk(i1 %pass_ok)
  store i32 0, ptr %mat, align 4
  %black = call i32 @pbrt_simplevol_surface(ptr %sc, ptr %si, ptr %samp, <4 x float> %lams, %struct.TextureDiffs zeroinitializer)
  %stop = icmp eq i32 %black, 1
  call void @p7_chk(i1 %stop)
  store %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, ptr %color, align 4
  %gray = call i32 @pbrt_simplevol_surface(ptr %sc, ptr %si, ptr %samp, <4 x float> %lams, %struct.TextureDiffs zeroinitializer)
  %reject_gray = icmp eq i32 %gray, -1
  call void @p7_chk(i1 %reject_gray)
  ret void
}

define internal void @test_p7_wavefront() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %mats = alloca [2 x %struct.PbrtMaterial], align 32
  call void @p7_begin(ptr @n_p7_wavefront)
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %second = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  store ptr %mats, ptr %mats_p, align 8
  store i32 2, ptr %count_p, align 4
  store i32 0, ptr %mats, align 4
  store i32 1, ptr %second, align 4
  %base = call i32 @pbrt_wavefront_dimensions_per_bounce(ptr %sc)
  %base_ok = icmp eq i32 %base, 7
  call void @p7_chk(i1 %base_ok)
  store i32 10, ptr %second, align 4
  %sss = call i32 @pbrt_wavefront_dimensions_per_bounce(ptr %sc)
  %sss_ok = icmp eq i32 %sss, 10
  call void @p7_chk(i1 %sss_ok)

  ; Direction precedes the ray offset, and equal IDs preserve the active medium.
  %si = alloca %struct.SurfaceInteraction, align 32
  %err = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %n = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %inside = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %outside = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  store %struct.Vec3f { float 1.0, float 2.0, float 3.0 }, ptr %si, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 0.125 }, ptr %err, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %n, align 4
  store i32 4, ptr %inside, align 4
  store i32 4, ptr %outside, align 4
  %wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %wo_p, align 4
  call void @pbrt_wavefront_prepare_surface(ptr %si, %struct.Vec3f { float 0.0, float 0.0, float -0.875 }, i32 -1)
  %vac_wo = load %struct.Vec3f, ptr %wo_p, align 4
  %vac_z = extractvalue %struct.Vec3f %vac_wo, 2
  %vac_wo_ok = fcmp oeq float %vac_z, 1.0
  call void @p7_chk(i1 %vac_wo_ok)
  call void @pbrt_wavefront_prepare_surface(ptr %si, %struct.Vec3f { float 0.0, float 0.0, float -0.875 }, i32 7)
  %med_wo = load %struct.Vec3f, ptr %wo_p, align 4
  %med_z = extractvalue %struct.Vec3f %med_wo, 2
  %restored = fcmp oeq float %med_z, 0.875
  call void @p7_chk(i1 %restored)
  %ray = call %struct.Ray @pbrt_wavefront_shadow_continue(ptr %si, %struct.Vec3f { float 2.0, float 2.0, float 3.0625 }, i32 7)
  %oz = extractvalue %struct.Ray %ray, 0, 2
  %dz = extractvalue %struct.Ray %ray, 1, 2
  %med = extractvalue %struct.Ray %ray, 3
  %origin_ok = fcmp ogt float %oz, 3.0625
  %dir_ok = fcmp oeq float %dz, 0.0625
  %med_ok = icmp eq i32 %med, 7
  call void @p7_chk(i1 %origin_ok)
  call void @p7_chk(i1 %dir_ok)
  call void @p7_chk(i1 %med_ok)
  store i32 3, ptr %inside, align 4
  %back = call %struct.Ray @pbrt_wavefront_shadow_continue(ptr %si, %struct.Vec3f zeroinitializer, i32 7)
  %inner = extractvalue %struct.Ray %back, 3
  %back_ok = icmp eq i32 %inner, 3
  call void @p7_chk(i1 %back_ok)

  ; An intervening boundary displaced the recorded hit. The inverse PDF
  ; uses the ray launched by the previous scattering event. A disk of
  ; radius 2 and azimuth span 2 has area 4, at squared distance 4.
  %disk = alloca %struct.PbrtShape, align 32
  %light = alloca %struct.PbrtLight, align 32
  store %struct.PbrtShape zeroinitializer, ptr %disk, align 32
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  %xf = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 1
  %radius = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 2
  %height = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 3
  %span = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 5
  %area = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %shape = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  store i32 1, ptr %disk, align 4
  call void @pbrt_xform_identity(ptr %xf)
  store float 2.0, ptr %radius, align 4
  store float 2.0, ptr %height, align 4
  store float 2.0, ptr %span, align 4
  store i32 3, ptr %light, align 4
  store float 4.0, ptr %area, align 4
  store ptr %disk, ptr %shape, align 8
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 32
  store %struct.Vec3f { float 1.5, float 0.0, float 2.0 }, ptr %si, align 4
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %n, align 4
  %pdf = call float @pbrt_wavefront_area_pdf(ptr %light, ptr null, ptr %si, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 1.0, float 0.0, float 0.125 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %miss_pdf = call float @pbrt_wavefront_area_pdf(ptr %light, ptr null, ptr %si, %struct.Vec3f { float 3.0, float 0.0, float 0.0 }, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 3.0, float 0.0, float 0.125 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %pdf_ok = fcmp oeq float %pdf, 1.0
  %miss_ok = fcmp oeq float %miss_pdf, 0.0
  call void @p7_chk(i1 %pdf_ok)
  call void @p7_chk(i1 %miss_ok)

  ; Dividing 7 by 3 and multiplying by its rounded reciprocal differ by
  ; one ULP in both precisions. The opaque and tracked paths use each.
  %one = shufflevector <4 x float> <float 1.0, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %num = shufflevector <4 x float> <float 7.0, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %quarter = shufflevector <4 x float> <float 0.25, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  ; Two infinite lights and one bounded branch give a choice PMF of 1/3.
  %third = fdiv float 1.0, 3.0
  %chosen = fmul float 7.0, %third
  %expected = fmul float %chosen, 0.75
  %density = call float @pbrt_wavefront_escaped_density(<4 x float> zeroinitializer, <4 x float> %num, float %third, float 0.75)
  %order_ok = fcmp oeq float %density, %expected
  %grouping = fcmp one float %density, 1.75
  call void @p7_chk(i1 %order_ok)
  call void @p7_chk(i1 %grouping)
  %vac = call <4 x float> @pbrt_wavefront_shadow_weight(<4 x float> %num, <4 x float> %one, float 3.0, i1 true)
  %trk = call <4 x float> @pbrt_wavefront_shadow_weight(<4 x float> %num, <4 x float> %one, float 3.0, i1 false)
  %vac0 = extractelement <4 x float> %vac, i32 0
  %trk0 = extractelement <4 x float> %trk, i32 0
  %div = fdiv float 7.0, 3.0
  %rcp = fdiv float 1.0, 3.0
  %mul = fmul float 7.0, %rcp
  %vac_ok = fcmp oeq float %vac0, %div
  %trk_ok = fcmp oeq float %trk0, %mul
  %diff = fcmp one float %vac0, %trk0
  call void @p7_chk(i1 %vac_ok)
  call void @p7_chk(i1 %trk_ok)
  call void @p7_chk(i1 %diff)
  %keep = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %quarter, <4 x float> %one, float 1.0, i1 false, float 0.5)
  %keep0 = extractelement <4 x float> %keep, i32 0
  %keep_ok = fcmp oeq float %keep0, 0.25
  call void @p7_chk(i1 %keep_ok)
  %kill = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %quarter, <4 x float> %one, float 1.0, i1 true, float 0.5)
  %kill0 = extractelement <4 x float> %kill, i32 0
  %kill_ok = fcmp oeq float %kill0, 0.0
  call void @p7_chk(i1 %kill_ok)
  %live = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %quarter, <4 x float> %one, float 1.0, i1 true, float 0.75)
  %live0 = extractelement <4 x float> %live, i32 0
  %live_ok = fcmp oeq float %live0, 1.0
  call void @p7_chk(i1 %live_ok)
  ; 5 / 6 differs from 5 * (1 / 6) in both precisions.
  %five = shufflevector <4 x float> <float 5.0, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %six = shufflevector <4 x float> <float 6.0, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %weighted = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %five, <4 x float> %six, float 1.0, i1 true, float 0.5)
  %survivor = extractelement <4 x float> %weighted, i32 0
  %ordered = fcmp oeq float %survivor, 6.0
  call void @p7_chk(i1 %ordered)
  call void @p7_end()
  ret void
}

define internal void @test_p7_camera_bounds() nounwind {
entry:
  %xf = alloca %struct.Transform, align 16
  %cam = alloca %struct.PbrtCamera, align 16
  %film = alloca %struct.PbrtFilm, align 8
  %filter = alloca %struct.PbrtFilter, align 4
  call void @p7_begin(ptr @n_p7_bounds)
  call void @pbrt_xform_identity(ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 60.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  ; Gaussian radii (1.5, 2.5), crop [0,100) x [10,80): samples extend
  ; beyond full resolution in x, but in y stop at the expanded crop.
  store %struct.PbrtFilter {i32 2, float 1.5, float 2.5, float 0.5, float 0.0}, ptr %filter, align 4
  %init = call i32 @pbrt_film_init(ptr %film, i32 100, i32 100, i32 0, i32 10, i32 100, i32 80, float f0x7F800000, ptr %filter)
  %ok = icmp ne i32 %init, 0
  call void @p7_chk(i1 %ok)
  call void @check_camera_support(ptr %cam, ptr %film, float -0.75, float 50.0, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float -1.25, float 50.0, i1 false)
  call void @check_camera_support(ptr %cam, ptr %film, float 100.75, float 50.0, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 101.25, float 50.0, i1 false)
  call void @check_camera_support(ptr %cam, ptr %film, float 50.0, float 8.25, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 50.0, float 7.75, i1 false)
  call void @check_camera_support(ptr %cam, ptr %film, float 50.0, float 81.75, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 50.0, float 82.25, i1 false)
  ; A cone through the upper left corner rejects valid shifted rays.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 60.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 1, float 0.0, float 3.0, float -1.0, float 1.0)
  call void @check_camera_support(ptr %cam, ptr %film, float 34.0, float 50.0, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 36.0, float 50.0, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 76.0, float 50.0, i1 true)
  call void @check_camera_support(ptr %cam, ptr %film, float 102.0, float 50.0, i1 false)
  ; A wide symmetric screen can conversely have valid rays with cos < 1e-6.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 1, float -4194304.0, float 4194304.0, float -1.0, float 1.0)
  call void @check_camera_support(ptr %cam, ptr %film, float 75.0, float 50.0, i1 true)
  call void @pbrt_film_free(ptr %film)
  call void @p7_end()
  ret void
}

; ============================================================================
; Test 2: AOIntegrator — Unoccluded Plane (exact 1.0) & Open-Front Cornell Box
; ============================================================================

define internal i1 @p7_equal_rgb(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %ar = extractvalue %struct.Vec3f %a, 0
  %ag = extractvalue %struct.Vec3f %a, 1
  %ab = extractvalue %struct.Vec3f %a, 2
  %br = extractvalue %struct.Vec3f %b, 0
  %bg = extractvalue %struct.Vec3f %b, 1
  %bb = extractvalue %struct.Vec3f %b, 2
  %r = fcmp oeq float %ar, %br
  %g = fcmp oeq float %ag, %bg
  %blue = fcmp oeq float %ab, %bb
  %rg = and i1 %r, %g
  %same = and i1 %rg, %blue
  ret i1 %same
}

define internal void @test_p7_ao() nounwind {
entry:
  %fin1 = alloca i32, align 4
  %fin2 = alloca i32, align 4
  %fin3 = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_2)

  %w1 = call i32 @test_write_scene(ptr @p_ao_plane, ptr @s_ao_plane)
  %w2 = call i32 @test_write_scene(ptr @p_cornell, ptr @s_cornell)
  %okw = and i32 %w1, %w2
  %bw = icmp ne i32 %okw, 0
  call void @p7_chk(i1 %bw)

  ; 1. Cosine-weighted AO on unoccluded plane -> exact (1.0, 1.0, 1.0)
  %m_cos = call %struct.Vec3f @run_scene_int(ptr @p_ao_plane, i32 1, i32 16, i32 0, float 0.0, i32 8, i32 8, ptr %fin1, ptr null, ptr null)
  %f1 = load i32, ptr %fin1, align 4
  %cf1 = icmp eq i32 %f1, 1
  call void @p7_chk(i1 %cf1)
  %cr = extractvalue %struct.Vec3f %m_cos, 0
  %cg = extractvalue %struct.Vec3f %m_cos, 1
  %cb = extractvalue %struct.Vec3f %m_cos, 2
  %dr = call i1 @rel_close(float %cr, float 1.0, float f0x3D4CCCCD) ; 5%
  %dg = call i1 @rel_close(float %cg, float 1.0, float f0x3D4CCCCD)
  %db = call i1 @rel_close(float %cb, float 1.0, float f0x3D4CCCCD)
  call void @p7_chk(i1 %dr)
  call void @p7_chk(i1 %dg)
  call void @p7_chk(i1 %db)

  ; Filtering the fine checker must select the same solid plane while
  ; preserving the sampler dimensions used for the AO ray.
  %mix = call %struct.Vec3f @run_scene_int(ptr @p_ao_mix, i32 1, i32 16, i32 0, float 0.0, i32 8, i32 8, ptr %fin1, ptr null, ptr null)
  %finite = load i32, ptr %fin1, align 4
  %valid = icmp eq i32 %finite, 1
  %same = call i1 @p7_equal_rgb(%struct.Vec3f %mix, %struct.Vec3f %m_cos)
  call void @p7_chk(i1 %valid)
  call void @p7_chk(i1 %same)

  ; 2. Uniform hemisphere AO (extra_int = 1, 64 spp) -> also converges to 1.0
  %m_unif = call %struct.Vec3f @run_scene_int(ptr @p_ao_plane, i32 1, i32 64, i32 1, float 0.0, i32 8, i32 8, ptr %fin2, ptr null, ptr null)
  %f2 = load i32, ptr %fin2, align 4
  %cf2 = icmp eq i32 %f2, 1
  call void @p7_chk(i1 %cf2)
  %ug = extractvalue %struct.Vec3f %m_unif, 1
  %dug = call i1 @rel_close(float %ug, float 1.0, float f0x3DCCCCCD) ; 10%
  call void @p7_chk(i1 %dug)

  ; 3. AO inside open-front Cornell box -> occluded (< 0.65) and non-black (> 0.05)
  %m_box = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 1, i32 16, i32 0, float 0.0, i32 16, i32 16, ptr %fin3, ptr null, ptr null)
  %f3 = load i32, ptr %fin3, align 4
  %cf3 = icmp eq i32 %f3, 1
  call void @p7_chk(i1 %cf3)
  %bg = extractvalue %struct.Vec3f %m_box, 1
  %b_lo = fcmp ogt float %bg, f0x3D4CCCCD ; > 0.05
  %b_hi = fcmp olt float %bg, f0x3F333333 ; < 0.7
  call void @p7_chk(i1 %b_lo)
  call void @p7_chk(i1 %b_hi)

  call void @p7_end()
  ret void
}

; ============================================================================
; Test 3: Cornell Box Parity — SimplePath, RandomWalk, LightPath vs Path
; ============================================================================

define internal void @test_p7_cornell_basic() nounwind {
entry:
  %fin_p = alloca i32, align 4
  %fin_s = alloca i32, align 4
  %fin_r = alloca i32, align 4
  %fin_l = alloca i32, align 4
  %lp_p = alloca %struct.Vec3f, align 4
  %rp_p = alloca %struct.Vec3f, align 4
  %lp_s = alloca %struct.Vec3f, align 4
  %rp_s = alloca %struct.Vec3f, align 4
  %lp_r = alloca %struct.Vec3f, align 4
  %rp_r = alloca %struct.Vec3f, align 4
  %lp_l = alloca %struct.Vec3f, align 4
  %rp_l = alloca %struct.Vec3f, align 4

  call void @p7_begin(ptr @n_p7_3)

  ; Reference: PathIntegrator (64 spp)
  %m_path = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 0, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin_p, ptr %lp_p, ptr %rp_p)
  %pr = extractvalue %struct.Vec3f %m_path, 0
  %pg = extractvalue %struct.Vec3f %m_path, 1
  %pb = extractvalue %struct.Vec3f %m_path, 2
  %p_pos = fcmp ogt float %pg, f0x3DCCCCCD ; > 0.1
  call void @p7_chk(i1 %p_pos)

  ; SimplePath (64 spp)
  %m_sp = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 2, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin_s, ptr %lp_s, ptr %rp_s)
  %fs = load i32, ptr %fin_s, align 4
  %cfs = icmp eq i32 %fs, 1
  call void @p7_chk(i1 %cfs)
  %sr = extractvalue %struct.Vec3f %m_sp, 0
  %sg = extractvalue %struct.Vec3f %m_sp, 1
  %sb = extractvalue %struct.Vec3f %m_sp, 2
  %sp_r = call i1 @rel_close(float %sr, float %pr, float f0x3E19999A) ; 15%
  %sp_g = call i1 @rel_close(float %sg, float %pg, float f0x3E19999A)
  %sp_b = call i1 @rel_close(float %sb, float %pb, float f0x3E19999A)
  call void @p7_chk(i1 %sp_r)
  call void @p7_chk(i1 %sp_g)
  call void @p7_chk(i1 %sp_b)

  ; RandomWalk (128 spp)
  %m_rw = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 3, i32 128, i32 0, float 0.0, i32 16, i32 16, ptr %fin_r, ptr %lp_r, ptr %rp_r)
  %fr = load i32, ptr %fin_r, align 4
  %cfr = icmp eq i32 %fr, 1
  call void @p7_chk(i1 %cfr)
  %rr = extractvalue %struct.Vec3f %m_rw, 0
  %rg = extractvalue %struct.Vec3f %m_rw, 1
  %rb = extractvalue %struct.Vec3f %m_rw, 2
  %rw_r = call i1 @rel_close(float %rr, float %pr, float f0x3E4CCCCD) ; 20%
  %rw_g = call i1 @rel_close(float %rg, float %pg, float f0x3E4CCCCD)
  %rw_b = call i1 @rel_close(float %rb, float %pb, float f0x3E4CCCCD)
  call void @p7_chk(i1 %rw_r)
  call void @p7_chk(i1 %rw_g)
  call void @p7_chk(i1 %rw_b)

  ; LightPath (64 spp) + verify red/green wall color separation!
  %m_lp = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 4, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin_l, ptr %lp_l, ptr %rp_l)
  %fl = load i32, ptr %fin_l, align 4
  %cfl = icmp eq i32 %fl, 1
  call void @p7_chk(i1 %cfl)
  %lr = extractvalue %struct.Vec3f %m_lp, 0
  %lg = extractvalue %struct.Vec3f %m_lp, 1
  %lb = extractvalue %struct.Vec3f %m_lp, 2
  %lp_ok_r = call i1 @rel_close(float %lr, float %pr, float f0x3E19999A) ; 15%
  %lp_ok_g = call i1 @rel_close(float %lg, float %pg, float f0x3E19999A)
  %lp_ok_b = call i1 @rel_close(float %lb, float %pb, float f0x3E19999A)
  call void @p7_chk(i1 %lp_ok_r)
  call void @p7_chk(i1 %lp_ok_g)
  call void @p7_chk(i1 %lp_ok_b)

  ; Check color bleeding on left (green) and right (red) walls for LightPath
  %lwall = load %struct.Vec3f, ptr %lp_l, align 4
  %rwall = load %struct.Vec3f, ptr %rp_l, align 4
  %lw_r = extractvalue %struct.Vec3f %lwall, 0
  %lw_g = extractvalue %struct.Vec3f %lwall, 1
  %rw_r2 = extractvalue %struct.Vec3f %rwall, 0
  %rw_g2 = extractvalue %struct.Vec3f %rwall, 1
  %l_is_green = fcmp ogt float %lw_g, %lw_r
  %r_is_red = fcmp ogt float %rw_r2, %rw_g2
  call void @p7_chk(i1 %l_is_green)
  call void @p7_chk(i1 %r_is_red)

  call void @p7_end()
  ret void
}

; ============================================================================
; Test 4: Cornell Box Parity — BDPT, MLT, SPPM vs PathIntegrator
; ============================================================================

define internal void @test_p7_cornell_advanced() nounwind {
entry:
  %fin_p = alloca i32, align 4
  %fin_b = alloca i32, align 4
  %fin_m = alloca i32, align 4
  %fin_s = alloca i32, align 4
  %lp_b = alloca %struct.Vec3f, align 4
  %rp_b = alloca %struct.Vec3f, align 4
  %lp_m = alloca %struct.Vec3f, align 4
  %rp_m = alloca %struct.Vec3f, align 4
  %lp_s = alloca %struct.Vec3f, align 4
  %rp_s = alloca %struct.Vec3f, align 4

  call void @p7_begin(ptr @n_p7_4)

  ; Reference: PathIntegrator (64 spp)
  %m_path = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 0, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin_p, ptr null, ptr null)
  %pr = extractvalue %struct.Vec3f %m_path, 0
  %pg = extractvalue %struct.Vec3f %m_path, 1
  %pb = extractvalue %struct.Vec3f %m_path, 2

  ; BDPT (32 spp) — tight 10% parity with PathIntegrator + color bleeding
  %m_bd = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 5, i32 32, i32 0, float 0.0, i32 16, i32 16, ptr %fin_b, ptr %lp_b, ptr %rp_b)
  %fb = load i32, ptr %fin_b, align 4
  %cfb = icmp eq i32 %fb, 1
  call void @p7_chk(i1 %cfb)
  %br = extractvalue %struct.Vec3f %m_bd, 0
  %bg = extractvalue %struct.Vec3f %m_bd, 1
  %bb = extractvalue %struct.Vec3f %m_bd, 2
  %bd_r = call i1 @rel_close(float %br, float %pr, float f0x3DCCCCCD) ; 10%
  %bd_g = call i1 @rel_close(float %bg, float %pg, float f0x3DCCCCCD)
  %bd_b = call i1 @rel_close(float %bb, float %pb, float f0x3DCCCCCD)
  call void @p7_chk(i1 %bd_r)
  call void @p7_chk(i1 %bd_g)
  call void @p7_chk(i1 %bd_b)
  %lbv = load %struct.Vec3f, ptr %lp_b, align 4
  %rbv = load %struct.Vec3f, ptr %rp_b, align 4
  %lb_ok = fcmp ogt float 0.0, -1.0
  %lbr = extractvalue %struct.Vec3f %lbv, 0
  %lbg = extractvalue %struct.Vec3f %lbv, 1
  %rbr = extractvalue %struct.Vec3f %rbv, 0
  %rbg = extractvalue %struct.Vec3f %rbv, 1
  %bd_grn = fcmp ogt float %lbg, %lbr
  %bd_red = fcmp ogt float %rbr, %rbg
  call void @p7_chk(i1 %bd_grn)
  call void @p7_chk(i1 %bd_red)

  ; MLT (128 mutations/pixel) — 15% parity + color bleeding
  %m_mlt = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 6, i32 128, i32 0, float 0.0, i32 16, i32 16, ptr %fin_m, ptr %lp_m, ptr %rp_m)
  %fm = load i32, ptr %fin_m, align 4
  %cfm = icmp eq i32 %fm, 1
  call void @p7_chk(i1 %cfm)
  %mr = extractvalue %struct.Vec3f %m_mlt, 0
  %mg = extractvalue %struct.Vec3f %m_mlt, 1
  %mb = extractvalue %struct.Vec3f %m_mlt, 2
  %ml_r = call i1 @rel_close(float %mr, float %pr, float f0x3E19999A) ; 15%
  %ml_g = call i1 @rel_close(float %mg, float %pg, float f0x3E19999A)
  %ml_b = call i1 @rel_close(float %mb, float %pb, float f0x3E19999A)
  call void @p7_chk(i1 %ml_r)
  call void @p7_chk(i1 %ml_g)
  call void @p7_chk(i1 %ml_b)
  %lmv = load %struct.Vec3f, ptr %lp_m, align 4
  %rmv = load %struct.Vec3f, ptr %rp_m, align 4
  %lmr = extractvalue %struct.Vec3f %lmv, 0
  %lmg = extractvalue %struct.Vec3f %lmv, 1
  %rmr = extractvalue %struct.Vec3f %rmv, 0
  %rmg = extractvalue %struct.Vec3f %rmv, 1
  %ml_grn = fcmp ogt float %lmg, %lmr
  %ml_red = fcmp ogt float %rmr, %rmg
  call void @p7_chk(i1 %ml_grn)
  call void @p7_chk(i1 %ml_red)

  ; SPPM (16 iterations, 8192 photons/iter, auto radius) — 12% parity + color bleeding
  %m_sppm = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 7, i32 16, i32 8192, float 0.0, i32 16, i32 16, ptr %fin_s, ptr %lp_s, ptr %rp_s)
  %fs = load i32, ptr %fin_s, align 4
  %cfs = icmp eq i32 %fs, 1
  call void @p7_chk(i1 %cfs)
  %sr = extractvalue %struct.Vec3f %m_sppm, 0
  %sg = extractvalue %struct.Vec3f %m_sppm, 1
  %sb = extractvalue %struct.Vec3f %m_sppm, 2
  %sp_r = call i1 @rel_close(float %sr, float %pr, float f0x3DF5C28F) ; 12%
  %sp_g = call i1 @rel_close(float %sg, float %pg, float f0x3DF5C28F)
  %sp_b = call i1 @rel_close(float %sb, float %pb, float f0x3DF5C28F)
  call void @p7_chk(i1 %sp_r)
  call void @p7_chk(i1 %sp_g)
  call void @p7_chk(i1 %sp_b)
  %lsv = load %struct.Vec3f, ptr %lp_s, align 4
  %rsv = load %struct.Vec3f, ptr %rp_s, align 4
  %lsr = extractvalue %struct.Vec3f %lsv, 0
  %lsg = extractvalue %struct.Vec3f %lsv, 1
  %rsr = extractvalue %struct.Vec3f %rsv, 0
  %rsg = extractvalue %struct.Vec3f %rsv, 1
  %sp_grn = fcmp ogt float %lsg, %lsr
  %sp_red = fcmp ogt float %rsr, %rsg
  call void @p7_chk(i1 %sp_grn)
  call void @p7_chk(i1 %sp_red)
  call void @p7_end()

  ; One full batch of 128 blocks of 64 photons and a one-photon tail.
  ; Parallel logs must replay deposits in the original photon order.
  call void @p7_begin(ptr @n_sppm_batches)
  call void @lml_parallel_init(i32 1)
  %serial = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 7, i32 2, i32 8193, float 0.0, i32 16, i32 16, ptr %fin_s, ptr %lp_s, ptr %rp_s)
  call void @lml_parallel_cleanup()
  %sf = load i32, ptr %fin_s, align 4
  %left = load %struct.Vec3f, ptr %lp_s, align 4
  %right = load %struct.Vec3f, ptr %rp_s, align 4
  call void @lml_parallel_init(i32 2)
  %parallel = call %struct.Vec3f @run_scene_int(ptr @p_cornell, i32 7, i32 2, i32 8193, float 0.0, i32 16, i32 16, ptr %fin_s, ptr %lp_s, ptr %rp_s)
  call void @lml_parallel_cleanup()
  %pf = load i32, ptr %fin_s, align 4
  %pl = load %struct.Vec3f, ptr %lp_s, align 4
  %pright = load %struct.Vec3f, ptr %rp_s, align 4
  %both = and i32 %sf, %pf
  %finite = icmp eq i32 %both, 1
  %green = extractvalue %struct.Vec3f %serial, 1
  %positive = fcmp ogt float %green, 0.0
  %same = call i1 @p7_equal_rgb(%struct.Vec3f %serial, %struct.Vec3f %parallel)
  %same.l = call i1 @p7_equal_rgb(%struct.Vec3f %left, %struct.Vec3f %pl)
  %same.r = call i1 @p7_equal_rgb(%struct.Vec3f %right, %struct.Vec3f %pright)
  call void @p7_chk(i1 %finite)
  call void @p7_chk(i1 %positive)
  call void @p7_chk(i1 %same)
  call void @p7_chk(i1 %same.l)
  call void @p7_chk(i1 %same.r)
  call void @p7_end()
  ret void
}

; ============================================================================
; Test 5: Specular Glass-Sphere Caustic — LightPath, BDPT, MLT, SPPM vs Path
; ============================================================================

define internal float @caustic_center_luma(ptr %path, i32 %int_id, i32 %spp_ov, i32 %ei_ov, float %ef_ov, ptr %out_fin) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  %fin_c = alloca i32, align 4
  call void @pbrt_scene_init(ptr %sc)
  %p_ok = call i32 @pbrt_parse_scene_file(ptr %path, ptr %sc)
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  store i32 %spp_ov, ptr %spp_p, align 4
  store i32 %ei_ov, ptr %ei_p, align 4
  store float %ef_ov, ptr %ef_p, align 4
  %f_ok = call i32 @pbrt_scene_finalize(ptr %sc)

  switch i32 %int_id, label %r_path [
    i32 0, label %r_path
    i32 4, label %r_lp
    i32 5, label %r_bd
    i32 6, label %r_mlt
    i32 7, label %r_sppm
  ]
r_path:
  %t0 = call float @pbrt_render_path_film(ptr %sc)
  br label %meas
r_lp:
  %t4 = call float @pbrt_render_lightpath_film(ptr %sc)
  br label %meas
r_bd:
  %t5 = call float @pbrt_render_bdpt_film(ptr %sc)
  br label %meas
r_mlt:
  %t6 = call i32 @p7_render_mlt(ptr %sc, ptr null)
  br label %meas
r_sppm:
  %t7 = call float @pbrt_render_sppm_film(ptr %sc)
  br label %meas

meas:
  %flm = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %iok = call i32 @pbrt_film_to_image(ptr %flm, float 1.0, ptr %img)
  ; Verify whole image finite
  %m_all = call %struct.Vec3f @img_region_mean(ptr %img, i32 0, i32 0, i32 16, i32 16, ptr %out_fin)
  ; Measure actual shadow + caustic focus patch [6, 10) x [7, 10) directly beneath glass sphere
  %m_cen = call %struct.Vec3f @img_region_mean(ptr %img, i32 6, i32 7, i32 10, i32 10, ptr %fin_c)
  %cg = extractvalue %struct.Vec3f %m_cen, 1
  call void @lml_img_free(ptr %img)
  call void @pbrt_scene_free(ptr %sc)
  ret float %cg
}

define internal void @test_p7_caustic() nounwind {
entry:
  %f0 = alloca i32, align 4
  %f4 = alloca i32, align 4
  %f5 = alloca i32, align 4
  %f6 = alloca i32, align 4
  %f7 = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_5)

  %w = call i32 @test_write_scene(ptr @p_caustic, ptr @s_caustic)
  %bw = icmp ne i32 %w, 0
  call void @p7_chk(i1 %bw)

  ; PathIntegrator cannot trace point-light -> delta glass -> diffuse caustic (dark shadow)!
  %c_path = call float @caustic_center_luma(ptr @p_caustic, i32 0, i32 64, i32 0, float 0.0, ptr %f0)
  ; LightPath, BDPT, MLT, SPPM all capture the focused caustic under the glass sphere!
  %c_lp = call float @caustic_center_luma(ptr @p_caustic, i32 4, i32 128, i32 0, float 0.0, ptr %f4)
  %c_bd = call float @caustic_center_luma(ptr @p_caustic, i32 5, i32 128, i32 0, float 0.0, ptr %f5)
  %c_mlt = call float @caustic_center_luma(ptr @p_caustic, i32 6, i32 128, i32 0, float 0.0, ptr %f6)
  %c_sppm = call float @caustic_center_luma(ptr @p_caustic, i32 7, i32 32, i32 16384, float f0x3DA3D70A, ptr %f7) ; r=0.08

  %ok0 = load i32, ptr %f0, align 4
  %ok4 = load i32, ptr %f4, align 4
  %ok5 = load i32, ptr %f5, align 4
  %ok6 = load i32, ptr %f6, align 4
  %ok7 = load i32, ptr %f7, align 4
  %a0 = icmp eq i32 %ok0, 1
  %a4 = icmp eq i32 %ok4, 1
  %a5 = icmp eq i32 %ok5, 1
  %a6 = icmp eq i32 %ok6, 1
  %a7 = icmp eq i32 %ok7, 1
  call void @p7_chk(i1 %a0)
  call void @p7_chk(i1 %a4)
  call void @p7_chk(i1 %a5)
  call void @p7_chk(i1 %a6)
  call void @p7_chk(i1 %a7)

  ; PathIntegrator sees dark shadow (< 0.15), while all 4 caustic integrators see bright caustic (> 0.8)!
  %p_dark = fcmp olt float %c_path, f0x3E19999A ; < 0.15
  %g4 = fcmp ogt float %c_lp, f0x3F4CCCCD ; > 0.8
  %g5 = fcmp ogt float %c_bd, f0x3F4CCCCD
  %g6 = fcmp ogt float %c_mlt, f0x3F4CCCCD
  %g7 = fcmp ogt float %c_sppm, f0x3F4CCCCD
  call void @p7_chk(i1 %p_dark)
  call void @p7_chk(i1 %g4)
  call void @p7_chk(i1 %g5)
  call void @p7_chk(i1 %g6)
  call void @p7_chk(i1 %g7)

  ; Cross-integrator quantitative caustic energy parity vs BDPT
  %eq_lp = call i1 @rel_close(float %c_lp, float %c_bd, float f0x3E4CCCCD) ; 20%
  %eq_sp = call i1 @rel_close(float %c_sppm, float %c_bd, float 0.25) ; 25%
  %eq_ml = call i1 @rel_close(float %c_mlt, float %c_bd, float f0x3EB33333) ; 35%
  call void @p7_chk(i1 %eq_lp)
  call void @p7_chk(i1 %eq_sp)
  call void @p7_chk(i1 %eq_ml)

  call void @p7_end()
  ret void
}

; ============================================================================
; Test 6: Edge Cases — Empty Scene (0 geometry, 0 lights) & Infinite Sky Parity
;         + Verify top-level @pbrt_render_* file-writing entrypoints
; ============================================================================

define internal void @test_p7_edges() nounwind {
entry:
  %fin = alloca i32, align 4
  %sc = alloca %struct.PbrtScene, align 16
  %img0 = alloca %struct.PbrtImage, align 8
  call void @p7_begin(ptr @n_p7_6)

  %w1 = call i32 @test_write_scene(ptr @p_empty, ptr @s_empty)
  %w2 = call i32 @test_write_scene(ptr @p_infsky, ptr @s_infsky)
  %okw = and i32 %w1, %w2
  %bw = icmp ne i32 %okw, 0
  call void @p7_chk(i1 %bw)

  ; 1. MLT (6) rejects an empty scene. The CLI test checks that exit.
  br label %emp_loop
emp_loop:
  %iid = phi i32 [ 1, %entry ], [ %iid1, %emp_step ]
  %edone = icmp sgt i32 %iid, 7
  br i1 %edone, label %inf_test, label %emp_step
emp_step:
  %me = call %struct.Vec3f @run_scene_int(ptr @p_empty, i32 %iid, i32 4, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %fe = load i32, ptr %fin, align 4
  %fe_ok = icmp eq i32 %fe, 1
  %eg = extractvalue %struct.Vec3f %me, 1
  %ez = fcmp oeq float %eg, 0.0
  call void @p7_chk(i1 %fe_ok)
  call void @p7_chk(i1 %ez)
  %next_empty = add i32 %iid, 1
  %skip_mlt = icmp eq i32 %next_empty, 6
  %iid1 = select i1 %skip_mlt, i32 7, i32 %next_empty
  br label %emp_loop

inf_test:
  ; 2. Infinite sky + diffuse floor: Path, SimplePath, RandomWalk, BDPT, MLT, SPPM agree!
  %m_p = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 0, i32 32, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %pg = extractvalue %struct.Vec3f %m_p, 1
  %p_ok = fcmp ogt float %pg, 0.5
  call void @p7_chk(i1 %p_ok)

  %m_sp = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 2, i32 32, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %m_rw = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 3, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %m_bd = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 5, i32 32, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %m_ml = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 6, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %m_pm = call %struct.Vec3f @run_scene_int(ptr @p_infsky, i32 7, i32 16, i32 4096, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)

  %spg = extractvalue %struct.Vec3f %m_sp, 1
  %rwg = extractvalue %struct.Vec3f %m_rw, 1
  %bdg = extractvalue %struct.Vec3f %m_bd, 1
  %mlg = extractvalue %struct.Vec3f %m_ml, 1
  %pmg = extractvalue %struct.Vec3f %m_pm, 1

  %ok_sp = call i1 @rel_close(float %spg, float %pg, float f0x3DCCCCCD) ; 10%
  %ok_rw = call i1 @rel_close(float %rwg, float %pg, float f0x3E19999A) ; 15%
  %ok_bd = call i1 @rel_close(float %bdg, float %pg, float f0x3DCCCCCD) ; 10%
  %ok_ml = call i1 @rel_close(float %mlg, float %pg, float f0x3E19999A) ; 15%
  %ok_pm = call i1 @rel_close(float %pmg, float %pg, float f0x3DCCCCCD) ; 10%
  call void @p7_chk(i1 %ok_sp)
  call void @p7_chk(i1 %ok_rw)
  call void @p7_chk(i1 %ok_bd)
  call void @p7_chk(i1 %ok_ml)
  call void @p7_chk(i1 %ok_pm)

  ; 3. Degenerate maxdepth = 0 edge case across SimplePath..SPPM on Cornell box
  br label %d0_loop
d0_loop:
  %d0i = phi i32 [ 2, %inf_test ], [ %d0i1, %d0_next ]
  %d0d = icmp sgt i32 %d0i, 7
  br i1 %d0d, label %w_loop, label %d0_step
d0_step:
  call void @pbrt_scene_init(ptr %sc)
  %p0 = call i32 @pbrt_parse_scene_file(ptr @p_cornell, ptr %sc)
  %spp0_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %md0_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  store i32 4, ptr %spp0_p, align 4
  store i32 0, ptr %md0_p, align 4
  %f0_ok = call i32 @pbrt_scene_finalize(ptr %sc)
  switch i32 %d0i, label %d0_2 [
    i32 2, label %d0_2
    i32 3, label %d0_3
    i32 4, label %d0_4
    i32 5, label %d0_5
    i32 6, label %d0_6
    i32 7, label %d0_7
  ]
d0_2: %dt2 = call float @pbrt_render_simplepath_film(ptr %sc)
  br label %d0_chk
d0_3: %dt3 = call float @pbrt_render_randomwalk_film(ptr %sc)
  br label %d0_chk
d0_4: %dt4 = call float @pbrt_render_lightpath_film(ptr %sc)
  br label %d0_chk
d0_5: %dt5 = call float @pbrt_render_bdpt_film(ptr %sc)
  br label %d0_chk
d0_6: %dt6 = call i32 @p7_render_mlt(ptr %sc, ptr null)
  br label %d0_chk
d0_7: %dt7 = call float @pbrt_render_sppm_film(ptr %sc)
  br label %d0_chk
d0_chk:
  %flm0 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %iok0 = call i32 @pbrt_film_to_image(ptr %flm0, float 1.0, ptr %img0)
  %m0 = call %struct.Vec3f @img_region_mean(ptr %img0, i32 0, i32 0, i32 16, i32 16, ptr %fin)
  %fin0 = load i32, ptr %fin, align 4
  %fin0_ok = icmp eq i32 %fin0, 1
  call void @p7_chk(i1 %fin0_ok)
  call void @lml_img_free(ptr %img0)
  call void @pbrt_scene_free(ptr %sc)
  br label %d0_next
d0_next:
  %d0i1 = add i32 %d0i, 1
  br label %d0_loop

  ; 4. Exercise every writer with a valid scene. MLT needs a lit sky.
w_loop:
  %wi = phi i32 [ 0, %d0_loop ], [ %wi1, %w_next ]
  %wd = icmp sge i32 %wi, 7
  br i1 %wd, label %done, label %w_step
w_step:
  call void @pbrt_scene_init(ptr %sc)
  %write_mlt = icmp eq i32 %wi, 5
  %write_scene = select i1 %write_mlt, ptr @p_infsky, ptr @p_empty
  %pe2 = call i32 @pbrt_parse_scene_file(ptr %write_scene, ptr %sc)
  %fe2 = call i32 @pbrt_scene_finalize(ptr %sc)
  switch i32 %wi, label %w0 [
    i32 0, label %w0
    i32 1, label %w1_c
    i32 2, label %w2_c
    i32 3, label %w3_c
    i32 4, label %w4_c
    i32 5, label %w5_c
    i32 6, label %w6_c
  ]
w0:
  %r0 = call i32 @pbrt_render_ao(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w1_c:
  %r1 = call i32 @pbrt_render_simplepath(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w2_c:
  %r2 = call i32 @pbrt_render_randomwalk(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w3_c:
  %r3 = call i32 @pbrt_render_lightpath(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w4_c:
  %r4 = call i32 @pbrt_render_bdpt(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w5_c:
  %r5 = call i32 @p7_render_mlt(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w6_c:
  %r6 = call i32 @pbrt_render_sppm(ptr %sc, ptr @p_out_pfm)
  br label %w_chk
w_chk:
  %rc = phi i32 [ %r0, %w0 ], [ %r1, %w1_c ], [ %r2, %w2_c ], [ %r3, %w3_c ], [ %r4, %w4_c ], [ %r5, %w5_c ], [ %r6, %w6_c ]
  %rok = icmp ne i32 %rc, 0
  call void @p7_chk(i1 %rok)
  call void @pbrt_scene_free(ptr %sc)
  br label %w_next
w_next:
  %wi1 = add i32 %wi, 1
  br label %w_loop

done:
  call void @p7_end()
  ret void
}

; ============================================================================
; Test 7: CropWindow MIS, SpotLight & DistantLight Parity (LightPath/BDPT/MLT/SPPM)
; ============================================================================

define internal void @test_p7_crop_spot_dist() nounwind {
entry:
  %fin = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_7)

  %w1 = call i32 @test_write_scene(ptr @p_crop, ptr @s_crop)
  %w2 = call i32 @test_write_scene(ptr @p_spot, ptr @s_spot)
  %w3 = call i32 @test_write_scene(ptr @p_dist, ptr @s_dist)
  %w12 = and i32 %w1, %w2
  %w123 = and i32 %w12, %w3
  %bw = icmp ne i32 %w123, 0
  call void @p7_chk(i1 %bw)

  ; 1. CropWindow [0.25 0.75 0.25 0.75] (8x8 output): LightPath, BDPT, MLT, SPPM match Path within 10%!
  %cp = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 0, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %cl = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 4, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %cb = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 5, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %cm = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 6, i32 128, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %cs = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 7, i32 16, i32 4096, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %cpg = extractvalue %struct.Vec3f %cp, 1
  %clg = extractvalue %struct.Vec3f %cl, 1
  %cbg = extractvalue %struct.Vec3f %cb, 1
  %cmg = extractvalue %struct.Vec3f %cm, 1
  %csg = extractvalue %struct.Vec3f %cs, 1
  %oc_l = call i1 @rel_close(float %clg, float %cpg, float f0x3DCCCCCD) ; 10%
  %oc_b = call i1 @rel_close(float %cbg, float %cpg, float f0x3DCCCCCD)
  %oc_m = call i1 @rel_close(float %cmg, float %cpg, float f0x3DCCCCCD)
  %oc_s = call i1 @rel_close(float %csg, float %cpg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %oc_l)
  call void @p7_chk(i1 %oc_b)
  call void @p7_chk(i1 %oc_m)
  call void @p7_chk(i1 %oc_s)

  ; 2. SpotLight parity (12x12): LightPath, BDPT, MLT, SPPM match Path within 10%
  %sp = call %struct.Vec3f @run_scene_int(ptr @p_spot, i32 0, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %sl = call %struct.Vec3f @run_scene_int(ptr @p_spot, i32 4, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %sb = call %struct.Vec3f @run_scene_int(ptr @p_spot, i32 5, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %sm = call %struct.Vec3f @run_scene_int(ptr @p_spot, i32 6, i32 128, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %ss = call %struct.Vec3f @run_scene_int(ptr @p_spot, i32 7, i32 16, i32 4096, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %spg = extractvalue %struct.Vec3f %sp, 1
  %slg = extractvalue %struct.Vec3f %sl, 1
  %sbg = extractvalue %struct.Vec3f %sb, 1
  %smg = extractvalue %struct.Vec3f %sm, 1
  %ssg = extractvalue %struct.Vec3f %ss, 1
  %os_l = call i1 @rel_close(float %slg, float %spg, float f0x3DCCCCCD)
  %os_b = call i1 @rel_close(float %sbg, float %spg, float f0x3DCCCCCD)
  ; CPU v4 MLT spot, seed 0, 128 mutations/pixel, continuous sample bounds.
  %os_m = call i1 @rel_close(float %smg, float f0x3E02F763, float 0.00048828125)
  %os_s = call i1 @rel_close(float %ssg, float %spg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %os_l)
  call void @p7_chk(i1 %os_b)
  call void @p7_chk(i1 %os_m)
  call void @p7_chk(i1 %os_s)

  ; 3. DistantLight parity (12x12): LightPath, BDPT, MLT, SPPM match Path within 10%
  %dp = call %struct.Vec3f @run_scene_int(ptr @p_dist, i32 0, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %dl = call %struct.Vec3f @run_scene_int(ptr @p_dist, i32 4, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %db = call %struct.Vec3f @run_scene_int(ptr @p_dist, i32 5, i32 64, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %dm = call %struct.Vec3f @run_scene_int(ptr @p_dist, i32 6, i32 128, i32 0, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %ds = call %struct.Vec3f @run_scene_int(ptr @p_dist, i32 7, i32 16, i32 4096, float 0.0, i32 12, i32 12, ptr %fin, ptr null, ptr null)
  %dpg = extractvalue %struct.Vec3f %dp, 1
  %dlg = extractvalue %struct.Vec3f %dl, 1
  %dbg = extractvalue %struct.Vec3f %db, 1
  %dmg = extractvalue %struct.Vec3f %dm, 1
  %dsg = extractvalue %struct.Vec3f %ds, 1
  %od_l = call i1 @rel_close(float %dlg, float %dpg, float f0x3DCCCCCD)
  %od_b = call i1 @rel_close(float %dbg, float %dpg, float f0x3DCCCCCD)
  ; CPU v4 MLT distant, seed 0, 128 mutations/pixel, continuous sample bounds.
  %od_m = call i1 @rel_close(float %dmg, float f0x3ECA984F, float 0.00048828125)
  %od_s = call i1 @rel_close(float %dsg, float %dpg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %od_l)
  call void @p7_chk(i1 %od_b)
  call void @p7_chk(i1 %od_m)
  call void @p7_chk(i1 %od_s)

  call void @p7_end()
  ret void
}

; ============================================================================
; Test 8: Mix Importance eta^2, Interface Blocker, Mitchell Filter, SPPM 4-Iter
; ============================================================================

define internal void @test_p7_mix_iface_mitchell() nounwind {
entry:
  %fin = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_8)

  %w1 = call i32 @test_write_scene(ptr @p_mixd, ptr @s_mixd)
  %w2 = call i32 @test_write_scene(ptr @p_iface, ptr @s_iface)
  %w3 = call i32 @test_write_scene(ptr @p_mitch, ptr @s_mitch)
  %w12 = and i32 %w1, %w2
  %w123 = and i32 %w12, %w3
  %bw = icmp ne i32 %w123, 0
  call void @p7_chk(i1 %bw)

  ; 1. Mix(diffuse, rough dielectric) single slab: catches 2.25x Importance-mode eta^2 bug!
  %mp = call %struct.Vec3f @run_scene_int(ptr @p_mixd, i32 0, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  ; LightPath has rare large camera splats through the rough dielectric.
  ; Retain seed 0 and the 12% bound, but test the mean of four PCG streams.
  br label %lp_seeds
lp_seeds:
  %seed = phi i32 [ 0, %entry ], [ %sn, %lp_seeds ]
  %total = phi float [ 0.0, %entry ], [ %sum, %lp_seeds ]
  %ml = call %struct.Vec3f @run_scene_seeded(ptr @p_mixd, i32 4, i32 1024, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null, i32 %seed)
  %lp_fin = load i32, ptr %fin, align 4
  %lp_ok = icmp ne i32 %lp_fin, 0
  call void @p7_chk(i1 %lp_ok)
  %g = extractvalue %struct.Vec3f %ml, 1
  %sum = fadd float %total, %g
  %sn = add i32 %seed, 1
  %more_seeds = icmp ult i32 %sn, 4
  br i1 %more_seeds, label %lp_seeds, label %lp_mean
lp_mean:
  %mlg = fmul float %sum, 0.25
  %mb = call %struct.Vec3f @run_scene_int(ptr @p_mixd, i32 5, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %mm = call %struct.Vec3f @run_scene_int(ptr @p_mixd, i32 6, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %ms = call %struct.Vec3f @run_scene_int(ptr @p_mixd, i32 7, i32 16, i32 4096, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %mpg = extractvalue %struct.Vec3f %mp, 1
  %mbg = extractvalue %struct.Vec3f %mb, 1
  %mmg = extractvalue %struct.Vec3f %mm, 1
  %msg = extractvalue %struct.Vec3f %ms, 1
  %om_l = call i1 @rel_close(float %mlg, float %mpg, float f0x3DF5C28F) ; 12%
  %om_b = call i1 @rel_close(float %mbg, float %mpg, float f0x3DCCCCCD) ; 10%
  %om_m = call i1 @rel_close(float %mmg, float %mpg, float f0x3E19999A) ; 15%
  %om_s = call i1 @rel_close(float %msg, float %mpg, float f0x3DCCCCCD) ; 10%
  call void @p7_chk(i1 %om_l)
  call void @p7_chk(i1 %om_b)
  call void @p7_chk(i1 %om_m)
  call void @p7_chk(i1 %om_s)

  ; 2. v4 IntersectP blocks surface connections; BDPT and MLT instead use Tr.
  %ia = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 1, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %iag = extractvalue %struct.Vec3f %ia, 1
  %ia_ok = call i1 @rel_close(float %iag, float f0x3E222A9E, float f0x3BA3D70A) ; AO: partial occlusion
  call void @p7_chk(i1 %ia_ok)

  %isp = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 2, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %ilp = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 4, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %ibd = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 5, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %iml = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 6, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %ism = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 7, i32 16, i32 4096, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %ispg = extractvalue %struct.Vec3f %isp, 1
  %ilpg = extractvalue %struct.Vec3f %ilp, 1
  %ibdg = extractvalue %struct.Vec3f %ibd, 1
  %imlg = extractvalue %struct.Vec3f %iml, 1
  %ismg = extractvalue %struct.Vec3f %ism, 1
  %oi_p = fcmp oeq float %ispg, 0.0
  %oi_l = fcmp oeq float %ilpg, 0.0
  %oi_b = call i1 @rel_close(float %ibdg, float f0x3E5682AF, float f0x3BA3D70A)
  %oi_m = call i1 @rel_close(float %imlg, float %ibdg, float f0x3E19999A)
  %oi_s = fcmp oeq float %ismg, 0.0
  call void @p7_chk(i1 %oi_p)
  call void @p7_chk(i1 %oi_l)
  call void @p7_chk(i1 %oi_b)
  call void @p7_chk(i1 %oi_m)
  call void @p7_chk(i1 %oi_s)

  ; 3. Mitchell negative-lobe filter on Cornell Box: BDPT & SPPM match Path within 8%!
  %fp = call %struct.Vec3f @run_scene_int(ptr @p_mitch, i32 0, i32 256, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %fb = call %struct.Vec3f @run_scene_int(ptr @p_mitch, i32 5, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %fs = call %struct.Vec3f @run_scene_int(ptr @p_mitch, i32 7, i32 128, i32 4096, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %fpg = extractvalue %struct.Vec3f %fp, 1
  %fbg = extractvalue %struct.Vec3f %fb, 1
  %fsg = extractvalue %struct.Vec3f %fs, 1
  %of_b = call i1 @rel_close(float %fbg, float %fpg, float f0x3DA3D70A) ; 8%
  %of_s = call i1 @rel_close(float %fsg, float %fpg, float f0x3DA3D70A) ; 8%
  call void @p7_chk(i1 %of_b)
  call void @p7_chk(i1 %of_s)

  ; 4. v4 and C# agree on (0.215017, 0.229777, 0.238447) after four
  ; SPPM base-3 wavelength draws. The red mean is 6.8% below Path at 32 spp
  ; even in v4; check the same estimator at 0.1%, then Path convergence below.
  %s4s = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 7, i32 4, i32 4096, float 1.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %s4sr = extractvalue %struct.Vec3f %s4s, 0
  %s4sg = extractvalue %struct.Vec3f %s4s, 1
  %s4sb = extractvalue %struct.Vec3f %s4s, 2
  %o4r = call i1 @rel_close(float %s4sr, float f0x3E5C2D6B, float f0x3A83126F)
  %o4g = call i1 @rel_close(float %s4sg, float f0x3E6B4AA9, float f0x3A83126F)
  %o4b = call i1 @rel_close(float %s4sb, float f0x3E742B73, float f0x3A83126F)
  call void @p7_chk(i1 %o4r)
  call void @p7_chk(i1 %o4g)
  call void @p7_chk(i1 %o4b)

  ; Keep the independent Path check for all three channels with enough passes.
  %s4p = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 0, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %s64 = call %struct.Vec3f @run_scene_int(ptr @p_crop, i32 7, i32 64, i32 4096, float 1.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %s4pr = extractvalue %struct.Vec3f %s4p, 0
  %s64r = extractvalue %struct.Vec3f %s64, 0
  %o64r = call i1 @rel_close(float %s64r, float %s4pr, float f0x3D75C28F)
  call void @p7_chk(i1 %o64r)
  %s4pg = extractvalue %struct.Vec3f %s4p, 1
  %s64g = extractvalue %struct.Vec3f %s64, 1
  %o64g = call i1 @rel_close(float %s64g, float %s4pg, float f0x3D75C28F)
  call void @p7_chk(i1 %o64g)
  %s4pb = extractvalue %struct.Vec3f %s4p, 2
  %s64b = extractvalue %struct.Vec3f %s64, 2
  %o64b = call i1 @rel_close(float %s64b, float %s4pb, float f0x3D75C28F)
  call void @p7_chk(i1 %o64b)

  call void @p7_end()
  ret void
}

; ============================================================================
; Test 9: Phase 6 Lights (Projection, Goniometric, PortalImageInfinite) & DOF
; ============================================================================

define internal void @test_p7_phase6_lights_dof() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %fin = alloca i32, align 4
  %ml = alloca %struct.Vec3f, align 4
  %mr = alloca %struct.Vec3f, align 4
  call void @p7_begin(ptr @n_p7_9)

  ; Write 2x2 RG map (left RED=(10,0.5,0.5), right GREEN=(0.5,10,0.5))
  %ok_rg = call i32 @lml_img_init(ptr %img, i32 2, i32 2, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 0, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 1, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 2, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 0, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 1, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 2, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 0, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 1, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 2, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 0, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 1, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 2, float 0.5)
  %w_rg = call i32 @pbrt_image_write(ptr @p_map_rg, ptr %img)
  call void @lml_img_free(ptr %img)

  ; Write 2x2 asymmetric goniometric map (x=0 -> 12.0, x=1 -> 1.0)
  %ok_as = call i32 @lml_img_init(ptr %img, i32 2, i32 2, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 0, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 1, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 2, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 0, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 1, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 2, float 12.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 2, float 1.0)
  %w_as = call i32 @pbrt_image_write(ptr @p_map_as, ptr %img)
  call void @lml_img_free(ptr %img)

  %ws1 = call i32 @test_write_scene(ptr @p_proj, ptr @s_proj)
  %ws2 = call i32 @test_write_scene(ptr @p_gonio, ptr @s_gonio)
  %ws3 = call i32 @test_write_scene(ptr @p_portal, ptr @s_portal)
  %ws4 = call i32 @test_write_scene(ptr @p_dof, ptr @s_dof)
  %wa0 = and i32 %ok_rg, %w_rg
  %wa1 = and i32 %ok_as, %w_as
  %wa2 = and i32 %ws1, %ws2
  %wa3 = and i32 %ws3, %ws4
  %wa01 = and i32 %wa0, %wa1
  %wa23 = and i32 %wa2, %wa3
  %wall = and i32 %wa01, %wa23
  %bwall = icmp ne i32 %wall, 0
  call void @p7_chk(i1 %bwall)

  ; 1. Projection light: LP/BDPT/MLT/SPPM match Path + spatial RED-left / GREEN-right check
  %pp = call %struct.Vec3f @run_scene_int(ptr @p_proj, i32 0, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %pl = call %struct.Vec3f @run_scene_int(ptr @p_proj, i32 4, i32 128, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr %ml, ptr %mr)
  %pb = call %struct.Vec3f @run_scene_int(ptr @p_proj, i32 5, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %pm = call %struct.Vec3f @run_scene_int(ptr @p_proj, i32 6, i32 128, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %ps = call %struct.Vec3f @run_scene_int(ptr @p_proj, i32 7, i32 16, i32 4096, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %ppg = extractvalue %struct.Vec3f %pp, 1
  %plg = extractvalue %struct.Vec3f %pl, 1
  %pbg = extractvalue %struct.Vec3f %pb, 1
  %pmg = extractvalue %struct.Vec3f %pm, 1
  %psg = extractvalue %struct.Vec3f %ps, 1
  %op_l = call i1 @rel_close(float %plg, float %ppg, float f0x3DCCCCCD)
  %op_b = call i1 @rel_close(float %pbg, float %ppg, float f0x3DCCCCCD)
  ; CPU v4 MLT projection, seed 0, 128 mutations/pixel, continuous sample bounds.
  %op_m = call i1 @rel_close(float %pmg, float f0x3E802B51, float 0.00048828125)
  %op_s = call i1 @rel_close(float %psg, float %ppg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %op_l)
  call void @p7_chk(i1 %op_b)
  call void @p7_chk(i1 %op_m)
  call void @p7_chk(i1 %op_s)
  %pl_lv = load %struct.Vec3f, ptr %ml, align 4
  %pl_rv = load %struct.Vec3f, ptr %mr, align 4
  %pl_lr = extractvalue %struct.Vec3f %pl_lv, 0
  %pl_lg = extractvalue %struct.Vec3f %pl_lv, 1
  %pl_rr = extractvalue %struct.Vec3f %pl_rv, 0
  %pl_rg = extractvalue %struct.Vec3f %pl_rv, 1
  %pl_lg4 = fmul float %pl_lg, 4.0
  %pl_rr4 = fmul float %pl_rr, 4.0
  %ori_l = fcmp ogt float %pl_lr, %pl_lg4
  %ori_r = fcmp ogt float %pl_rg, %pl_rr4
  call void @p7_chk(i1 %ori_l)
  call void @p7_chk(i1 %ori_r)

  ; 2. Asymmetric Goniometric light: LP/BDPT/MLT/SPPM match Path + right > 3*left
  %gp = call %struct.Vec3f @run_scene_int(ptr @p_gonio, i32 0, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %gl = call %struct.Vec3f @run_scene_int(ptr @p_gonio, i32 4, i32 256, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr %ml, ptr %mr)
  %gb = call %struct.Vec3f @run_scene_int(ptr @p_gonio, i32 5, i32 64, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %gm = call %struct.Vec3f @run_scene_int(ptr @p_gonio, i32 6, i32 128, i32 0, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %gs = call %struct.Vec3f @run_scene_int(ptr @p_gonio, i32 7, i32 16, i32 4096, float 0.0, i32 16, i32 16, ptr %fin, ptr null, ptr null)
  %gpg = extractvalue %struct.Vec3f %gp, 1
  %glg = extractvalue %struct.Vec3f %gl, 1
  %gbg = extractvalue %struct.Vec3f %gb, 1
  %gmg = extractvalue %struct.Vec3f %gm, 1
  %gsg = extractvalue %struct.Vec3f %gs, 1
  %og_l = call i1 @rel_close(float %glg, float %gpg, float f0x3DF5C28F)
  %og_b = call i1 @rel_close(float %gbg, float %gpg, float f0x3DCCCCCD)
  %og_m = call i1 @rel_close(float %gmg, float %gpg, float f0x3E19999A)
  %og_s = call i1 @rel_close(float %gsg, float %gpg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %og_l)
  call void @p7_chk(i1 %og_b)
  call void @p7_chk(i1 %og_m)
  call void @p7_chk(i1 %og_s)
  %gl_lv = load %struct.Vec3f, ptr %ml, align 4
  %gl_rv = load %struct.Vec3f, ptr %mr, align 4
  %gl_lg = extractvalue %struct.Vec3f %gl_lv, 1
  %gl_rg = extractvalue %struct.Vec3f %gl_rv, 1
  %gl_l3 = fmul float %gl_lg, 3.0
  %g_ori = fcmp ogt float %gl_rg, %gl_l3
  call void @p7_chk(i1 %g_ori)

  ; 3. Compare the green channel with each corresponding v4 estimator.
  ; At this 2x2 seam and sample budget v4 BDPT and MLT themselves exceed
  ; Path by ~20%. A cross-estimator check incorrectly rewards a uniform sky.
  ; Reference: v4 5345b61, seed 0, same scene and spp, FP32 EXR.
  %tp = call %struct.Vec3f @run_scene_int(ptr @p_portal, i32 0, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %tb = call %struct.Vec3f @run_scene_int(ptr @p_portal, i32 5, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %tm = call %struct.Vec3f @run_scene_int(ptr @p_portal, i32 6, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %ts = call %struct.Vec3f @run_scene_int(ptr @p_portal, i32 7, i32 16, i32 4096, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %tpg = extractvalue %struct.Vec3f %tp, 1
  %tbg = extractvalue %struct.Vec3f %tb, 1
  %tmg = extractvalue %struct.Vec3f %tm, 1
  %tsg = extractvalue %struct.Vec3f %ts, 1
  %tpr = extractvalue %struct.Vec3f %tp, 0
  %seam = fcmp ogt float %tpg, %tpr
  call void @p7_chk(i1 %seam)
  ; CPU v4 portal G means, seed 0, 10x10, depth 4. The first three EXRs store half channels.
  %ot_p = call i1 @rel_close(float %tpg, float f0x3F9C3716, float 0.00048828125)
  call void @p7_chk(i1 %ot_p)
  %ot_b = call i1 @rel_close(float %tbg, float f0x3F9BB434, float 0.00048828125)
  %ot_m = call i1 @rel_close(float %tmg, float f0x3F9B3DE9, float 0.00048828125)
  %ot_s = call i1 @rel_close(float %tsg, float f0x3FA3B8F0, float 0.00048828125)
  call void @p7_chk(i1 %ot_b)
  call void @p7_chk(i1 %ot_m)
  call void @p7_chk(i1 %ot_s)

  ; 4. Thin-lens DOF (lensradius=0.12): LP/BDPT/MLT/SPPM match Path within 10%
  %dp = call %struct.Vec3f @run_scene_int(ptr @p_dof, i32 0, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %dl = call %struct.Vec3f @run_scene_int(ptr @p_dof, i32 4, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %db = call %struct.Vec3f @run_scene_int(ptr @p_dof, i32 5, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %dm = call %struct.Vec3f @run_scene_int(ptr @p_dof, i32 6, i32 128, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %ds = call %struct.Vec3f @run_scene_int(ptr @p_dof, i32 7, i32 16, i32 4096, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %dpg = extractvalue %struct.Vec3f %dp, 1
  %dlg = extractvalue %struct.Vec3f %dl, 1
  %dbg = extractvalue %struct.Vec3f %db, 1
  %dmg = extractvalue %struct.Vec3f %dm, 1
  %dsg = extractvalue %struct.Vec3f %ds, 1
  %od_l = call i1 @rel_close(float %dlg, float %dpg, float f0x3DCCCCCD)
  %od_b = call i1 @rel_close(float %dbg, float %dpg, float f0x3DCCCCCD)
  %od_m = call i1 @rel_close(float %dmg, float %dpg, float f0x3E19999A)
  %od_s = call i1 @rel_close(float %dsg, float %dpg, float f0x3DCCCCCD)
  call void @p7_chk(i1 %od_l)
  call void @p7_chk(i1 %od_b)
  call void @p7_chk(i1 %od_m)
  call void @p7_chk(i1 %od_s)

  call void @p7_end()
  ret void
}

; ============================================================================
; Regression 7 (D3-H3): Only Wavefront uses transmittance across this interface
; ============================================================================

define internal void @test_p7_reg_path_wf_iface() nounwind {
entry:
  %fin = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_10)
  %w = call i32 @test_write_scene(ptr @p_iface, ptr @s_iface)
  %w_ok = icmp ne i32 %w, 0
  call void @p7_chk(i1 %w_ok)

  %vp = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 0, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %fp = load i32, ptr %fin, align 4
  %fp_ok = icmp ne i32 %fp, 0
  call void @p7_chk(i1 %fp_ok)

  %vw = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 8, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %fw = load i32, ptr %fin, align 4
  %fw_ok = icmp ne i32 %fw, 0
  call void @p7_chk(i1 %fw_ok)

  %vs = call %struct.Vec3f @run_scene_int(ptr @p_iface, i32 2, i32 32, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %vpg = extractvalue %struct.Vec3f %vp, 1
  %vwg = extractvalue %struct.Vec3f %vw, 1
  %vsg = extractvalue %struct.Vec3f %vs, 1
  %fs = load i32, ptr %fin, align 4
  %fs_ok = icmp ne i32 %fs, 0
  %ok_p = fcmp oeq float %vpg, 0.0
  %ok_s = fcmp oeq float %vsg, 0.0
  %ok_w = call i1 @rel_close(float %vwg, float f0x3E563A7E, float f0x3BA3D70A)
  call void @p7_chk(i1 %fs_ok)
  call void @p7_chk(i1 %ok_p)
  call void @p7_chk(i1 %ok_s)
  call void @p7_chk(i1 %ok_w)
  call void @p7_end()
  ret void
}

; ============================================================================
; Regression 8 (D3-H4): SimplePath sees emission after crossing an interface exactly once
; ============================================================================

define internal void @test_p7_reg_simplepath_iface() nounwind {
entry:
  %fin = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_11)
  %w = call i32 @test_write_scene(ptr @p_sp_iface, ptr @s_sp_iface)
  %w_ok = icmp ne i32 %w, 0
  call void @p7_chk(i1 %w_ok)

  %vp = call %struct.Vec3f @run_scene_int(ptr @p_sp_iface, i32 0, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %fp = load i32, ptr %fin, align 4
  %fp_ok = icmp ne i32 %fp, 0
  call void @p7_chk(i1 %fp_ok)

  %vs = call %struct.Vec3f @run_scene_int(ptr @p_sp_iface, i32 2, i32 64, i32 0, float 0.0, i32 8, i32 8, ptr %fin, ptr null, ptr null)
  %fs = load i32, ptr %fin, align 4
  %fs_ok = icmp ne i32 %fs, 0
  call void @p7_chk(i1 %fs_ok)

  %vpg = extractvalue %struct.Vec3f %vp, 1
  %vsg = extractvalue %struct.Vec3f %vs, 1
  %ok_p = fcmp ogt float %vpg, 0.25
  %ok_m = call i1 @rel_close(float %vsg, float %vpg, float f0x3DF5C28F) ; within 12% (double-count was ~2x!)
  call void @p7_chk(i1 %ok_p)
  call void @p7_chk(i1 %ok_m)
  call void @p7_end()
  ret void
}

; ============================================================================
; Regression 9 (D3-H6): Orthographic camera We/PDF_We/SampleWi + BDPT parity
; ============================================================================

define internal void @test_p7_reg_ortho_bdpt() nounwind {
entry:
  %xf = alloca %struct.Transform, align 16
  %xf_w = alloca %struct.Transform, align 16
  %cam = alloca %struct.PbrtCamera, align 16
  %film = alloca %struct.PbrtFilm, align 8
  %pr_out = alloca %struct.Vec2f, align 4
  %pdf_pos = alloca float, align 4
  %pdf_dir = alloca float, align 4
  %cws = alloca %struct.BDPTCameraWiSample, align 8
  %fin = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_12)

  ; Part A: Unit test pinhole Orthographic camera with screenwindow [-2, 2] x [-2, 2] (A = 16 -> 1/A = 0.0625)
  %pos = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 3.0)
  %look = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  call void @pbrt_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %xf)
  %m_src = getelementptr %struct.Transform, ptr %xf, i64 0, i32 0
  %mi_src = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %m_dst = getelementptr %struct.Transform, ptr %xf_w, i64 0, i32 0
  %mi_dst = getelementptr %struct.Transform, ptr %xf_w, i64 0, i32 1
  %m_val = load %struct.SquareMatrix4, ptr %m_src, align 16
  %mi_val = load %struct.SquareMatrix4, ptr %mi_src, align 16
  store %struct.SquareMatrix4 %mi_val, ptr %m_dst, align 16
  store %struct.SquareMatrix4 %m_val, ptr %mi_dst, align 16

  %film_init = call i32 @pbrt_film_init(ptr %film, i32 100, i32 100, i32 0, i32 0, i32 100, i32 100, float f0x7F800000, ptr null)
  %film_ok = icmp ne i32 %film_init, 0
  call void @p7_chk(i1 %film_ok)
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf_w, float 0.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 1, float -2.0, float 2.0, float -2.0, float 2.0)

  %pf0 = insertvalue %struct.Vec2f undef, float 25.0, 0
  %pf = insertvalue %struct.Vec2f %pf0, float 75.0, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1

  %we = call float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pr_out)
  %pr = load %struct.Vec2f, ptr %pr_out, align 4
  %rx = extractvalue %struct.Vec2f %pr, 0
  %ry = extractvalue %struct.Vec2f %pr, 1
  %dwe = fsub float %we, 0.0625
  %adwe = call float @llvm.fabs.f32(float %dwe)
  %drx = fsub float %rx, 25.0
  %adrx = call float @llvm.fabs.f32(float %drx)
  %dry = fsub float %ry, 75.0
  %adry = call float @llvm.fabs.f32(float %dry)
  %ok_we = fcmp olt float %adwe, f0x3A83126F
  %ok_rx = fcmp olt float %adrx, f0x3A83126F
  %ok_ry = fcmp olt float %adry, f0x3A83126F
  call void @p7_chk(i1 %ok_we)
  call void @p7_chk(i1 %ok_rx)
  call void @p7_chk(i1 %ok_ry)

  call void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pdf_pos, ptr %pdf_dir)
  %pp = load float, ptr %pdf_pos, align 4
  %pd = load float, ptr %pdf_dir, align 4
  %dpp = fsub float %pp, 0.0625
  %adpp = call float @llvm.fabs.f32(float %dpp)
  %ok_pp = fcmp olt float %adpp, f0x3A83126F
  %ok_pd = fcmp oeq float %pd, 1.0
  call void @p7_chk(i1 %ok_pp)
  call void @p7_chk(i1 %ok_pd)

  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float 2.0)
  %pt_in = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step)
  %ok_sw = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %pt_in, %struct.Vec2f zeroinitializer, ptr %cws)
  %ok_sw1 = icmp eq i32 %ok_sw, 1
  call void @p7_chk(i1 %ok_sw1)
  %sw_wi_p = getelementptr %struct.BDPTCameraWiSample, ptr %cws, i64 0, i32 0
  %sw_pd_p = getelementptr %struct.BDPTCameraWiSample, ptr %cws, i64 0, i32 2
  %sw_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cws, i64 0, i32 3
  %sw_wi = load float, ptr %sw_wi_p, align 4
  %sw_pd = load float, ptr %sw_pd_p, align 4
  %sw_pr = load %struct.Vec2f, ptr %sw_pr_p, align 4
  %sx = extractvalue %struct.Vec2f %sw_pr, 0
  %sy = extractvalue %struct.Vec2f %sw_pr, 1
  %dswi = fsub float %sw_wi, 0.0625
  %adswi = call float @llvm.fabs.f32(float %dswi)
  %dspd = fsub float %sw_pd, 1.0
  %adspd = call float @llvm.fabs.f32(float %dspd)
  %dsx = fsub float %sx, 25.0
  %adsx = call float @llvm.fabs.f32(float %dsx)
  %dsy = fsub float %sy, 75.0
  %adsy = call float @llvm.fabs.f32(float %dsy)
  %ok_swi = fcmp olt float %adswi, f0x3A83126F
  %ok_spd = fcmp olt float %adspd, f0x3A83126F
  %ok_sx = fcmp olt float %adsx, f0x3A83126F
  %ok_sy = fcmp olt float %adsy, f0x3A83126F
  call void @p7_chk(i1 %ok_swi)
  call void @p7_chk(i1 %ok_spd)
  call void @p7_chk(i1 %ok_sx)
  call void @p7_chk(i1 %ok_sy)

  ; Point behind camera -> must fail
  %pt_beh = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %ok_beh = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %pt_beh, %struct.Vec2f zeroinitializer, ptr %cws)
  call void @pbrt_film_free(ptr %film)
  %beh0 = icmp eq i32 %ok_beh, 0
  call void @p7_chk(i1 %beh0)

  ; Part B: E2E Orthographic Path vs BDPT parity (within 10%)
  %w = call i32 @test_write_scene(ptr @p_ortho, ptr @s_ortho)
  %w_ok = icmp ne i32 %w, 0
  call void @p7_chk(i1 %w_ok)
  %vp = call %struct.Vec3f @run_scene_int(ptr @p_ortho, i32 0, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %vb = call %struct.Vec3f @run_scene_int(ptr @p_ortho, i32 5, i32 64, i32 0, float 0.0, i32 10, i32 10, ptr %fin, ptr null, ptr null)
  %fb = load i32, ptr %fin, align 4
  %fb_ok = icmp ne i32 %fb, 0
  call void @p7_chk(i1 %fb_ok)
  %vpg = extractvalue %struct.Vec3f %vp, 1
  %vbg = extractvalue %struct.Vec3f %vb, 1
  %ok_op = fcmp ogt float %vpg, f0x3DCCCCCD ; > 0.1
  %ok_ob = call i1 @rel_close(float %vbg, float %vpg, float f0x3DCCCCCD) ; within 10%
  call void @p7_chk(i1 %ok_op)
  call void @p7_chk(i1 %ok_ob)
  call void @p7_end()
  ret void
}

@n_lp_mesh = private unnamed_addr constant [29 x i8] c"phase7/lightpath_mesh_stream\00"
@p_lp_mesh = private unnamed_addr constant [31 x i8] c"tests/data/lightpath-mesh.pbrt\00"

; v4 CPU, Sobol 8 spp, seed 0. An extra face dimension changes which
; paths reach each strip, even if the overall mean eventually converges.
define internal void @test_p7_lightpath_mesh() nounwind {
entry:
  %finite = alloca i32, align 4
  %left = alloca %struct.Vec3f, align 4
  %right = alloca %struct.Vec3f, align 4
  call void @p7_begin(ptr @n_lp_mesh)
  %img = call %struct.Vec3f @run_scene_seeded(ptr @p_lp_mesh, i32 4, i32 8, i32 0, float 0.0, i32 24, i32 16, ptr %finite, ptr %left, ptr %right, i32 0)
  %fin = load i32, ptr %finite, align 4
  %ok = icmp ne i32 %fin, 0
  call void @p7_chk(i1 %ok)
  %l = load %struct.Vec3f, ptr %left, align 4
  %r = load %struct.Vec3f, ptr %right, align 4
  %g = extractvalue %struct.Vec3f %img, 1
  %gl = extractvalue %struct.Vec3f %l, 1
  %gr = extractvalue %struct.Vec3f %r, 1
  %overall = call i1 @rel_close(float %g, float f0x3EA5F500, float f0x3A83126F)
  %lok = call i1 @rel_close(float %gl, float f0x3E753133, float f0x3A83126F)
  %rok = call i1 @rel_close(float %gr, float f0x3E8FD8D5, float f0x3A83126F)
  call void @p7_chk(i1 %overall)
  call void @p7_chk(i1 %lok)
  call void @p7_chk(i1 %rok)
  call void @p7_end()
  ret void
}

define internal void @test_p7_sppm_iso_scaling() nounwind {
entry:
  %fin1 = alloca i32, align 4
  %fin5 = alloca i32, align 4
  call void @p7_begin(ptr @n_p7_sppm_iso)
  %w1 = call i32 @test_write_scene(ptr @p_sppm_iso100, ptr @s_sppm_iso100)
  %w5 = call i32 @test_write_scene(ptr @p_sppm_iso500, ptr @s_sppm_iso500)
  %w15 = and i32 %w1, %w5
  %w_ok = icmp ne i32 %w15, 0
  call void @p7_chk(i1 %w_ok)
  %c1 = call %struct.Vec3f @run_scene_int(ptr @p_sppm_iso100, i32 7, i32 4, i32 2048, float 1.0, i32 8, i32 8, ptr %fin1, ptr null, ptr null)
  %c5 = call %struct.Vec3f @run_scene_int(ptr @p_sppm_iso500, i32 7, i32 4, i32 2048, float 1.0, i32 8, i32 8, ptr %fin5, ptr null, ptr null)
  %f1 = load i32, ptr %fin1, align 4
  %f5 = load i32, ptr %fin5, align 4
  %f1_ok = icmp ne i32 %f1, 0
  %f5_ok = icmp ne i32 %f5, 0
  call void @p7_chk(i1 %f1_ok)
  call void @p7_chk(i1 %f5_ok)
  %r1 = extractvalue %struct.Vec3f %c1, 0
  %g1 = extractvalue %struct.Vec3f %c1, 1
  %b1 = extractvalue %struct.Vec3f %c1, 2
  %r5 = extractvalue %struct.Vec3f %c5, 0
  %g5 = extractvalue %struct.Vec3f %c5, 1
  %b5 = extractvalue %struct.Vec3f %c5, 2
  %pos = fcmp ogt float %g1, 0.0625
  call void @p7_chk(i1 %pos)
  %er = fmul float %r1, 5.0
  %eg = fmul float %g1, 5.0
  %eb = fmul float %b1, 5.0
  %ok_r = call i1 @rel_close(float %r5, float %er, float f0x3A83126F)
  %ok_g = call i1 @rel_close(float %g5, float %eg, float f0x3A83126F)
  %ok_b = call i1 @rel_close(float %b5, float %eb, float f0x3A83126F)
  call void @p7_chk(i1 %ok_r)
  call void @p7_chk(i1 %ok_g)
  call void @p7_chk(i1 %ok_b)
  call void @p7_end()
  ret void
}

; Mean of the 8 x 6 full precision PFM from v4 at 4 spp. The sampler
; sequence depends on Float precision, so keep independent expectations.
@volume_file = private unnamed_addr constant [27 x i8] c"build/test_tmp/volume.pbrt\00"
@volume_output = private unnamed_addr constant [26 x i8] c"build/test_tmp/volume.pfm\00"
@volume_volume_name = private unnamed_addr constant [21 x i8] c"simplevolpath/volume\00"
@volume_volume_scene = private unnamed_addr constant [475 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0AMaterial \22interface\22\0AMediumInterface \22f\22 \22\22\0ATranslate -0.1 0.2 2\0AShape \22sphere\22 \22float radius\22 .9\0A\00"
@volume_depth_name = private unnamed_addr constant [20 x i8] c"simplevolpath/depth\00"
@volume_depth_scene = private unnamed_addr constant [475 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 0\0AMakeNamedMedium \22f\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0AMaterial \22interface\22\0AMediumInterface \22f\22 \22\22\0ATranslate -0.1 0.2 2\0AShape \22sphere\22 \22float radius\22 .9\0A\00"
@volume_emission_name = private unnamed_addr constant [23 x i8] c"simplevolpath/emission\00"
@volume_emission_scene = private unnamed_addr constant [422 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3 \22rgb Le\22 [.25 .6 .9]\0AMediumInterface \22f\22 \22f\22\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0A\00"
@volume_absorbed_name = private unnamed_addr constant [23 x i8] c"simplevolpath/absorbed\00"
@volume_absorbed_scene = private unnamed_addr constant [398 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [0 0 0] \22float g\22 .3\0AMediumInterface \22f\22 \22f\22\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0A\00"
@volume_area_name = private unnamed_addr constant [19 x i8] c"simplevolpath/area\00"
@volume_area_scene = private unnamed_addr constant [338 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0AAreaLightSource \22diffuse\22\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0ATranslate 0 0 3\0AShape \22sphere\22 \22float radius\22 1\0A\00"
@volume_grid_name = private unnamed_addr constant [19 x i8] c"simplevolpath/grid\00"
@volume_grid_scene = private unnamed_addr constant [528 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22uniformgrid\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3 \22point3 p0\22 [-1 -1 1] \22point3 p1\22 [1 1 3] \22integer nx\22 2 \22integer ny\22 2 \22integer nz\22 2 \22float density\22 [0 .2 .5 .8 .2 .1 1 .8]\0AMediumInterface \22f\22 \22f\22\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0A\00"
@volume_cloud_name = private unnamed_addr constant [20 x i8] c"simplevolpath/cloud\00"
@volume_cloud_scene = private unnamed_addr constant [454 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer seed\22 5 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22cloud\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3 \22point3 p0\22 [-1 -1 1] \22point3 p1\22 [1 1 3]\0AMediumInterface \22f\22 \22f\22\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0A\00"
@volume_cloud_scene_64 = private unnamed_addr constant [437 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 8 \22integer yresolution\22 6\0ASampler \22halton\22 \22integer pixelsamples\22 4\0AIntegrator \22simplevolpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22f\22 \22string type\22 \22cloud\22 \22rgb sigma_a\22 [.5 .3 .1] \22rgb sigma_s\22 [.1 .2 .4] \22float g\22 .3 \22point3 p0\22 [-1 -1 1] \22point3 p1\22 [1 1 3]\0AMediumInterface \22f\22 \22f\22\0ACamera \22perspective\22 \22float fov\22 32\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.45 0.63 0.8]\0A\00"
declare i32 @pbrt_render_volpath(ptr, ptr)
declare i32 @pbrt_image_has_nonfinite(ptr)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @pbrt_image_read_transforms(ptr, ptr, ptr, ptr)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()

define internal i1 @prepare_scene(ptr %sc, ptr %file, ptr %source) nounwind {
entry:
  call void @pbrt_scene_init(ptr %sc)
  %n = call i32 @test_write_scene(ptr %file, ptr %source)
  %saved = icmp ne i32 %n, 0
  br i1 %saved, label %parse, label %fail
parse:
  %parsed = call i32 @pbrt_parse_scene_file(ptr %file, ptr %sc)
  call i32 @lml_fs_remove(ptr %file)
  %valid = icmp ne i32 %parsed, 0
  br i1 %valid, label %build, label %fail
build:
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ok = icmp ne i32 %fin, 0
  ret i1 %ok
fail:
  ret i1 false
}

define internal void @check_volume(ptr %name, ptr %source, float %expected32, float %expected64) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  %finite = alloca i32, align 4
  call void @p7_begin(ptr %name)
  call i32 @lml_fs_remove(ptr @volume_output)
  %ready = call i1 @prepare_scene(ptr %sc, ptr @volume_file, ptr %source)
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %render, label %done
render:
  %kp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kp, align 4
  %simple = icmp eq i32 %kind, 3
  call void @p7_chk(i1 %simple)
  %rc = call i32 @pbrt_render_volpath(ptr %sc, ptr @volume_output)
  %ok = icmp ne i32 %rc, 0
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %read, label %done
read:
  %result = call i32 @pbrt_image_read(ptr @volume_output, ptr %img)
  %loaded = icmp ne i32 %result, 0
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %verify, label %done
verify:
  %w = load i32, ptr %img, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %width = icmp eq i32 %w, 8
  %height = icmp eq i32 %h, 6
  call void @p7_chk(i1 %width)
  call void @p7_chk(i1 %height)
  %rgb = call %struct.Vec3f @img_region_mean(ptr %img, i32 0, i32 0, i32 8, i32 6, ptr %finite)
  ; The helper also enforces an RGB gamut bound. A four-sample
  ; wavelength estimate can be negative, so only require finite values.
  %bad = call i32 @pbrt_image_has_nonfinite(ptr %img)
  %all = icmp eq i32 %bad, 0
  call void @p7_chk(i1 %all)
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  %rg = fadd float %r, %g
  %sum = fadd float %rg, %b
  %average = fdiv float %sum, 3.0
  %stride = getelementptr float, ptr null, i64 1
  %bytes = ptrtoint ptr %stride to i64
  %single = icmp eq i64 %bytes, 4
  %expected = select i1 %single, float %expected32, float %expected64
  %d = fsub float %average, %expected
  %ad = call float @llvm.fabs.f32(float %d)
  %near = fcmp olt float %ad, f0x36C9539C ; 6e-6
  call void @p7_chk(i1 %near)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  call i32 @lml_fs_remove(ptr @volume_output)
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

@n_aux_gbuffer_parallel = private unnamed_addr constant [26 x i8] c"film/aux_gbuffer_parallel\00"
@n_aux_spectral_parallel = private unnamed_addr constant [27 x i8] c"film/aux_spectral_parallel\00"
@aux_wrong_format = private unnamed_addr constant [31 x i8] c"build/test_tmp/ll-test-aux.png\00"
@n_aux_gbuffer = private unnamed_addr constant [17 x i8] c"film/aux_gbuffer\00"
@n_aux_spectral = private unnamed_addr constant [18 x i8] c"film/aux_spectral\00"
@aux_gbuffer = private unnamed_addr constant [28 x i8] c"tests/data/aux-gbuffer.pbrt\00"
@aux_spectral = private unnamed_addr constant [29 x i8] c"tests/data/aux-spectral.pbrt\00"
@aux_output = private unnamed_addr constant [31 x i8] c"build/test_tmp/ll-test-aux.exr\00"


; Isolate channel encoding from sampling. A full ZIP block and its
; one-scanline tail each have one nonempty pixel.
define internal i1 @fill_aux(ptr %film, i1 %gb) nounwind {
entry:
  %data = load %struct.PbrtFilm, ptr %film, align 8
  %width = extractvalue %struct.PbrtFilm %data, 0
  %height = extractvalue %struct.PbrtFilm %data, 1
  %flags = extractvalue %struct.PbrtFilm %data, 8
  %rgbw = extractvalue %struct.PbrtFilm %data, 9
  %buckets = extractvalue %struct.PbrtFilm %data, 12, 2
  %aux = extractvalue %struct.PbrtFilm %data, 13
  %kind = and i32 %flags, 7
  %expected = select i1 %gb, i32 1, i32 2
  %type_ok = icmp eq i32 %kind, %expected
  %width_ok = icmp eq i32 %width, 2
  %height_ok = icmp eq i32 %height, 17
  %size_ok = and i1 %width_ok, %height_ok
  %format_ok = and i1 %type_ok, %size_ok
  %pixels = icmp ne ptr %rgbw, null
  %storage = icmp ne ptr %aux, null
  %allocated = and i1 %pixels, %storage
  %four = icmp eq i32 %buckets, 4
  %count_ok = or i1 %gb, %four
  %valid = and i1 %allocated, %count_ok
  %ready = and i1 %format_ok, %valid
  br i1 %ready, label %fill, label %bad
bad:
  ret i1 false
fill:
  br i1 %gb, label %gbuffer, label %spectral
gbuffer:
  ; Albedo uses the RGB weight. Position and depth use the surface weight.
  %weight = getelementptr [4 x double], ptr %rgbw, i64 0, i32 3
  %albedo = getelementptr %struct.GPixel, ptr %aux, i64 0, i32 1
  %geo = getelementptr %struct.GPixel, ptr %aux, i64 0, i32 2
  %samples = getelementptr %struct.GPixel, ptr %aux, i64 33, i32 3
  %mu = getelementptr %struct.GPixel, ptr %aux, i64 33, i32 4
  %s = getelementptr %struct.GPixel, ptr %aux, i64 33, i32 5
  store double 4.0, ptr %weight, align 8
  store double 1.0, ptr %albedo, align 8
  store double 2.0, ptr %aux, align 8
  store [8 x float] [float 6.0, float 4.0, float -2.0, float -1.0, float 2.0, float 0.0, float -3.0, float 0.0], ptr %geo, align 4
  store i64 3, ptr %samples, align 8
  store float 2.0, ptr %mu, align 4
  store float 8.0, ptr %s, align 4
  ret i1 true
spectral:
  %first = getelementptr %struct.Bucket, ptr %aux, i64 3
  %last = getelementptr %struct.Bucket, ptr %aux, i64 132
  %splat = getelementptr %struct.Bucket, ptr %aux, i64 133
  store %struct.Bucket { double 1.0, double 4.0, double 0.0 }, ptr %first, align 8
  store %struct.Bucket { double 3.0, double 2.0, double 0.0 }, ptr %last, align 8
  store %struct.Bucket { double 0.0, double 0.0, double 1.0 }, ptr %splat, align 8
  ret i1 true
}

define internal void @check_aux_value(ptr %img, i32 %x, i32 %y, i32 %channel, float %expected) nounwind {
entry:
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %channel, i32 1)
  %exact = fcmp oeq float %v, %expected
  call void @p7_chk(i1 %exact)
  ret void
}

define internal void @check_aux(i1 %gb, i1 %parallel) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  %raw = alloca [21 x i32], align 8
  %transforms = alloca [33 x i32], align 8
  %serial.name = select i1 %gb, ptr @n_aux_gbuffer, ptr @n_aux_spectral
  %parallel.name = select i1 %gb, ptr @n_aux_gbuffer_parallel, ptr @n_aux_spectral_parallel
  %name = select i1 %parallel, ptr %parallel.name, ptr %serial.name
  %source = select i1 %gb, ptr @aux_gbuffer, ptr @aux_spectral
  call void @p7_begin(ptr %name)
  call i32 @lml_fs_remove(ptr @aux_output)
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr %source, ptr %sc)
  %loaded = icmp ne i32 %parsed, 0
  call void @p7_chk(i1 %loaded)
  br i1 %loaded, label %finalize, label %done
finalize:
  %rc = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %rc, 0
  call void @p7_chk(i1 %ready)
  br i1 %ready, label %seed, label %done
seed:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %filled = call i1 @fill_aux(ptr %film, i1 %gb)
  call void @p7_chk(i1 %filled)
  br i1 %filled, label %save, label %done
save:
  ; Non-EXR output cannot carry the extra channels. A failed attempt
  ; must leave the film available to the subsequent EXR writer.
  %bad = call i32 @pbrt_scene_write_film(ptr %sc, ptr @aux_wrong_format, float 0.5)
  %rejected = icmp eq i32 %bad, 0
  call void @p7_chk(i1 %rejected)
  call i32 @lml_fs_remove(ptr @aux_wrong_format)
  %workers = select i1 %parallel, i32 2, i32 1
  call void @lml_parallel_init(i32 %workers)
  ; Also exercise the streaming EXR writer with an actual open failure.
  %created = call i32 @lml_fs_mkdir_p(ptr @aux_output, i32 493)
  %directory = icmp eq i32 %created, 1
  call void @p7_chk(i1 %directory)
  %blocked = call i32 @pbrt_scene_write_film(ptr %sc, ptr @aux_output, float 0.5)
  %failed = icmp eq i32 %blocked, 0
  call void @p7_chk(i1 %failed)
  %removed = call i32 @lml_fs_remove(ptr @aux_output)
  %gone = icmp eq i32 %removed, 1
  call void @p7_chk(i1 %gone)
  %n = call i32 @pbrt_scene_write_film(ptr %sc, ptr @aux_output, float 0.5)
  call void @lml_parallel_cleanup()
  %saved = icmp ne i32 %n, 0
  call void @p7_chk(i1 %saved)
  br i1 %saved, label %read, label %done
read:
  store [33 x i32] zeroinitializer, ptr %transforms, align 8
  %res = call i32 @pbrt_image_read_transforms(ptr @aux_output, ptr %img, ptr %raw, ptr %transforms)
  %decoded = icmp ne i32 %res, 0
  call void @p7_chk(i1 %decoded)
  br i1 %decoded, label %header, label %done
header:
  %image = load %struct.PbrtImage, ptr %img, align 8
  %w = extractvalue %struct.PbrtImage %image, 0
  %h = extractvalue %struct.PbrtImage %image, 1
  %channels = extractvalue %struct.PbrtImage %image, 2
  %format = extractvalue %struct.PbrtImage %image, 3
  ; Both cameras have identity views. The orthographic camera has a
  ; half-scale NDC transform. The spherical camera has no projection.
  ; EXR m44f entries stay binary32 in both renderer precisions.
  %flags = load i32, ptr %transforms, align 8
  %camera.ptr = getelementptr i32, ptr %transforms, i64 1
  %ndc.ptr = getelementptr i32, ptr %transforms, i64 17
  %camera = load i32, ptr %camera.ptr, align 4
  %ndc = load i32, ptr %ndc.ptr, align 4
  %expected.flags = select i1 %gb, i32 3, i32 1
  %expected.ndc = select i1 %gb, i32 1056964608, i32 0
  %present = icmp eq i32 %flags, %expected.flags
  %view = icmp eq i32 %camera, 1065353216
  %projection = icmp eq i32 %ndc, %expected.ndc
  call void @p7_chk(i1 %present)
  call void @p7_chk(i1 %view)
  call void @p7_chk(i1 %projection)
  %nc = select i1 %gb, i32 25, i32 7
  %fmt = select i1 %gb, i32 1, i32 2
  %width = icmp eq i32 %w, 2
  %height = icmp eq i32 %h, 17
  %count = icmp eq i32 %channels, %nc
  %precision = icmp eq i32 %format, %fmt
  %shape = and i1 %width, %height
  %layout = and i1 %count, %precision
  %ok = and i1 %shape, %layout
  call void @p7_chk(i1 %ok)
  br i1 %ok, label %channels_ok, label %release
channels_ok:
  ; Non-RGB channel sets are decoded in alphabetical order.
  br i1 %gb, label %gbuffer, label %spectral
gbuffer:
  ; Albedo.R, N.Y, P.X and abs(dzdx).
  call void @check_aux_value(ptr %img, i32 0, i32 0, i32 2, float 0.25)
  call void @check_aux_value(ptr %img, i32 0, i32 0, i32 6, float -1.0)
  call void @check_aux_value(ptr %img, i32 0, i32 0, i32 11, float 3.0)
  call void @check_aux_value(ptr %img, i32 0, i32 0, i32 21, float 0.5)
  ; Sample variance = 8 / (3 - 1), relative variance = 4 / 2.
  call void @check_aux_value(ptr %img, i32 1, i32 16, i32 20, float 4.0)
  call void @check_aux_value(ptr %img, i32 1, i32 16, i32 17, float 2.0)
  call void @check_aux_value(ptr %img, i32 1, i32 16, i32 16, float 0.0)
  br label %release
spectral:
  call void @check_aux_value(ptr %img, i32 0, i32 0, i32 6, float 0.25)
  call void @check_aux_value(ptr %img, i32 1, i32 16, i32 3, float 1.5)
  call void @check_aux_value(ptr %img, i32 1, i32 16, i32 5, float 0.0)
  ; A unit splat at scale 1/2 in a 100 nm bucket = 106.856895 / 200.
  %splat = call float @lml_img_get_channel(ptr %img, i32 1, i32 16, i32 4, i32 1)
  %lower = fcmp ogt float %splat, f0x3F08C6D6
  %upper = fcmp olt float %splat, f0x3F08C6E7
  %in_range = and i1 %lower, %upper
  call void @p7_chk(i1 %in_range)
  br label %release
release:
  call void @lml_img_free(ptr %img)
  br label %done
done:
  call i32 @lml_fs_remove(ptr @aux_output)
  call void @pbrt_scene_free(ptr %sc)
  call void @p7_end()
  ret void
}

define dso_local void @test_phase7_all() nounwind {
entry:
  call void @check_aux(i1 true, i1 false)
  call void @check_aux(i1 false, i1 false)
  call void @check_aux(i1 true, i1 true)
  call void @check_aux(i1 false, i1 true)
  call void @test_p7_bootstrap_sum()
  call void @test_p7_path_capacity()
  call void @test_p7_budget()
  call void @test_p7_hero()
  call void @test_p7_final_surface()
  call void @test_p7_bdpt_dispersion()
  call void @test_p7_medium()
  call void @check_volume(ptr @volume_volume_name, ptr @volume_volume_scene, float f0x3EEE54A6, float f0x3EEEA62F)
  call void @check_volume(ptr @volume_depth_name, ptr @volume_depth_scene, float f0x3EAE7A0C, float f0x3EAE79FE)
  call void @check_volume(ptr @volume_emission_name, ptr @volume_emission_scene, float f0x3EFC4924, float f0x3EFC490F)
  call void @check_volume(ptr @volume_absorbed_name, ptr @volume_absorbed_scene, float f0x00000000, float f0x00000000)
  call void @check_volume(ptr @volume_area_name, ptr @volume_area_scene, float f0x3F558AF9, float f0x3F558AEA)
  call void @check_volume(ptr @volume_grid_name, ptr @volume_grid_scene, float f0x3F062C37, float f0x3F041DF8)
  ; The two cloud baselines use seed 5 (FP32) and the default seed (FP64).
  %stride = getelementptr float, ptr null, i64 1
  %bytes = ptrtoint ptr %stride to i64
  %single = icmp eq i64 %bytes, 4
  %cloud = select i1 %single, ptr @volume_cloud_scene, ptr @volume_cloud_scene_64
  call void @check_volume(ptr @volume_cloud_name, ptr %cloud, float f0x3ED59897, float f0x3ED970D9)
  call void @test_p7_portal_scatter()
  call void @test_p7_unit()
  call void @test_p7_rotation()
  call void @test_p7_trajectory()
  call void @test_p7_mis_order()
  call void @test_p7_balance()
  call void @test_p7_camera_validation()
  call void @test_p7_camera_metadata()
  call void @test_p7_motion()
  call void @test_p7_ply_input_errors()
  call void @test_p7_ply_supported_faces()
  call void @test_p7_ply_edges()
  call void @test_p7_displacement_scale()
  call void @test_p7_alpha_quadric()
  call void @test_p7_emitter()
  call void @test_p7_hidden()
  call void @test_p7_alpha_emitters()
  call void @test_p7_masked_hit()
  call void @test_p7_gbuffer()
  call void @test_p7_albedo()
  call void @test_p7_strategies()
  call void @test_p7_masked()
  call void @test_p7_origin()
  call void @test_p7_reverse()
  call void @test_p7_seeds()
  call void @test_p7_nested()
  call void @test_p7_wavefront()
  call void @test_p7_camera_bounds()
  call void @test_p7_mlt_streams()
  call void @test_p7_ao()
  call void @test_p7_cornell_basic()
  call void @test_p7_cornell_advanced()
  call void @test_p7_caustic()
  call void @test_p7_edges()
  call void @test_p7_crop_spot_dist()
  call void @test_p7_lightpath_mesh()
  call void @test_p7_mix_iface_mitchell()
  call void @test_p7_phase6_lights_dof()
  call void @test_p7_reg_path_wf_iface()
  call void @test_p7_reg_simplepath_iface()
  call void @test_p7_reg_ortho_bdpt()
  call void @test_p7_sppm_iso_scaling()
  %rm0 = call i32 @lml_fs_remove(ptr @p_ao_plane)
  %rm1 = call i32 @lml_fs_remove(ptr @p_cornell)
  %rm2 = call i32 @lml_fs_remove(ptr @p_caustic)
  %rm3 = call i32 @lml_fs_remove(ptr @p_infsky)
  %rm4 = call i32 @lml_fs_remove(ptr @p_empty)
  %rm5 = call i32 @lml_fs_remove(ptr @p_crop)
  %rm6 = call i32 @lml_fs_remove(ptr @p_spot)
  %rm7 = call i32 @lml_fs_remove(ptr @p_dist)
  %rm8 = call i32 @lml_fs_remove(ptr @p_mixd)
  %rm9 = call i32 @lml_fs_remove(ptr @p_iface)
  %rm10 = call i32 @lml_fs_remove(ptr @p_mitch)
  %rm11 = call i32 @lml_fs_remove(ptr @p_proj)
  %rm12 = call i32 @lml_fs_remove(ptr @p_gonio)
  %rm13 = call i32 @lml_fs_remove(ptr @p_portal)
  %rm14 = call i32 @lml_fs_remove(ptr @p_dof)
  %rm15 = call i32 @lml_fs_remove(ptr @p_map_rg)
  %rm16 = call i32 @lml_fs_remove(ptr @p_map_as)
  %rm17 = call i32 @lml_fs_remove(ptr @p_out_pfm)
  %rm18 = call i32 @lml_fs_remove(ptr @p_sp_iface)
  %rm19 = call i32 @lml_fs_remove(ptr @p_ortho)
  %rm20 = call i32 @lml_fs_remove(ptr @p_sppm_iso100)
  %rm21 = call i32 @lml_fs_remove(ptr @p_sppm_iso500)
  ret void
}
