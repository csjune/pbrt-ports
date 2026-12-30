; First visible surface (path/volpath): the reflectance quadrature uses the
; fixed samples from v4 cpu/integrators.cpp, never the transport sampler.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}

%struct.Bucket = type { double, double, double }
; Weight, albedo sums, position/dz/n/ns/uv, sample count, variance mean and S.
%struct.GPixel = type { double, [3 x double], [13 x float], i64, [3 x float], [3 x float] }
%struct.Visible = type { i32, [13 x float], <4 x float> }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3, ptr, ptr
}

@ucRho = private unnamed_addr constant [16 x float] [
  float f0x3F41E60A, float f0x3EC1E60A, float f0x3F355657, float f0x3E41E60A,
  float f0x3F6A3944, float f0x3EB55657, float f0x3F195DB0, float f0x3DC1E608,
  float f0x3F5B9D88, float f0x3EEA3943, float f0x3F2FCF70, float f0x3E355656,
  float f0x3F77AAEC, float f0x3E995DB0, float f0x3F022144, float f0x3D41E608
]
@uRho = private unnamed_addr constant [16 x %struct.Vec2f] [
  %struct.Vec2f { float f0x3F5B21D5, float f0x3F120392 },
  %struct.Vec2f { float f0x3EC37E4E, float f0x3F5A1273 },
  %struct.Vec2f { float f0x3E921683, float f0x3F43A6AD },
  %struct.Vec2f { float f0x3F3BBECB, float f0x3DE99F1B },
  %struct.Vec2f { float f0x3F0AEBF6, float f0x3EB05DB7 },
  %struct.Vec2f { float f0x3E02541E, float f0x3ED466F5 },
  %struct.Vec2f { float f0x3F76F694, float f0x3F727935 },
  %struct.Vec2f { float f0x3F181637, float f0x3F24B9FE },
  %struct.Vec2f { float f0x3DC2C882, float f0x3E2E7536 },
  %struct.Vec2f { float f0x3F53504C, float f0x3E86D6FE },
  %struct.Vec2f { float f0x3EDBE319, float f0x3EE8B029 },
  %struct.Vec2f { float f0x3E7A53B9, float f0x3F510375 },
  %struct.Vec2f { float f0x3F419210, float f0x3F3B33B9 },
  %struct.Vec2f { float f0x3F042364, float f0x3E1C853C },
  %struct.Vec2f { float f0x3E393AB4, float f0x3E5B506E },
  %struct.Vec2f { float f0x3F660946, float f0x3F00FF65 }
]

declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare ptr @pbrt_camera_transform_at(ptr, float, ptr)
declare ptr @pbrt_camera_world_frame(ptr) memory(read)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr, %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f) memory(read)
declare void @pbrt_mat4_transpose(ptr, ptr)
declare float @llvm.fabs.f32(float)
declare ptr @pbrt_colorspace_srgb() memory(none)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>) memory(read)
declare %struct.Vec3f @pbrt_swl_to_xyz(<4 x float>, %struct.SampledWavelengths) memory(read)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f) memory(read)
declare <4 x double> @pbrt_film_accum_sample(<4 x double>, ptr, <4 x float>, %struct.SampledWavelengths, float, float, float) memory(read)

define internal <4 x float> @rho(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %derivs, %struct.Vec3f %wo, <4 x float> %lams) nounwind {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %step ]
  %sum = phi <4 x float> [ zeroinitializer, %entry ], [ %total, %step ]
  %uc_p = getelementptr [16 x float], ptr @ucRho, i64 0, i64 %i
  %u_p = getelementptr [16 x %struct.Vec2f], ptr @uRho, i64 0, i64 %i
  %uc = load float, ptr %uc_p, align 4
  %u = load %struct.Vec2f, ptr %u_p, align 4
  %sample = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %derivs, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 0, i32 0)
  %pdf = extractvalue %struct.BSDFSample %sample, 2
  %flags = extractvalue %struct.BSDFSample %sample, 3
  %valid = icmp ne i32 %flags, 0
  %pos = fcmp ogt float %pdf, 0.0
  %add = and i1 %valid, %pos
  br i1 %add, label %contribute, label %step
contribute:
  %f = extractvalue %struct.BSDFSample %sample, 0
  %wi = extractvalue %struct.BSDFSample %sample, 1
  %cos0 = call float @pbrt_vec3_dot(%struct.Vec3f %ns, %struct.Vec3f %wi)
  %cos = call float @llvm.fabs.f32(float %cos0)
  %c1 = insertelement <4 x float> poison, float %cos, i32 0
  %cs = shufflevector <4 x float> %c1, <4 x float> poison, <4 x i32> zeroinitializer
  %p1 = insertelement <4 x float> poison, float %pdf, i32 0
  %ps = shufflevector <4 x float> %p1, <4 x float> poison, <4 x i32> zeroinitializer
  %fc = fmul <4 x float> %f, %cs
  %term = fdiv <4 x float> %fc, %ps
  %more = fadd <4 x float> %sum, %term
  br label %step
step:
  %total = phi <4 x float> [ %sum, %loop ], [ %more, %contribute ]
  %next = add i64 %i, 1
  %end = icmp eq i64 %next, 16
  br i1 %end, label %finish, label %loop
finish:
  %value = fmul <4 x float> %total, <float 0.0625, float 0.0625, float 0.0625, float 0.0625>
  ret <4 x float> %value
}

; Ray differential origins already lie in the tangent plane after projection.
define dso_local void @pbrt_visible_capture(ptr %visible, ptr %film, ptr %cam, ptr %si, ptr %diff, i1 %projected, ptr %mats, i32 %id, ptr %textures, %struct.TextureDiffs %uvd, <4 x float> %lams, float %time) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %normal_mat = alloca %struct.SquareMatrix4, align 16
  %s = load %struct.SurfaceInteraction, ptr %si, align 4
  %p = extractvalue %struct.SurfaceInteraction %s, 0
  %wo = extractvalue %struct.SurfaceInteraction %s, 2
  %n = extractvalue %struct.SurfaceInteraction %s, 3
  %ns = extractvalue %struct.SurfaceInteraction %s, 4
  %dpdu = extractvalue %struct.SurfaceInteraction %s, 17
  %uv = extractvalue %struct.SurfaceInteraction %s, 7
  %tri = extractvalue %struct.SurfaceInteraction %s, 12
  %albedo = call <4 x float> @rho(ptr %mats, i32 %id, ptr %textures, %struct.Vec3f %p, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %uvd, %struct.Vec3f %wo, <4 x float> %lams)
  %n0 = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %n, %struct.Vec3f %wo)
  %ns0 = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ns, %struct.Vec3f %wo)
  br i1 %projected, label %derivatives, label %frame
derivatives:
  %rx = load %struct.Vec3f, ptr %diff, align 4
  %yp = getelementptr %struct.PbrtRayDiff, ptr %diff, i64 0, i32 1
  %ry = load %struct.Vec3f, ptr %yp, align 4
  %dx0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %rx, %struct.Vec3f %p)
  %dy0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ry, %struct.Vec3f %p)
  br label %frame
frame:
  %dx = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %dx0, %derivatives ]
  %dy = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %dy0, %derivatives ]
  %fp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %flags = load i32, ptr %fp, align 4
  %world_flag = and i32 %flags, 512
  %world = icmp ne i32 %world_flag, 0
  br i1 %world, label %to_world, label %camera
to_world:
  %wfr = call ptr @pbrt_camera_world_frame(ptr %cam)
  %known = icmp ne ptr %wfr, null
  br i1 %known, label %full_world, label %translated
full_world:
  %world_inv = getelementptr %struct.Transform, ptr %wfr, i64 0, i32 1
  call void @pbrt_mat4_transpose(ptr %world_inv, ptr %normal_mat)
  %full_p = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %wfr, %struct.Vec3f %p)
  %full_n = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %normal_mat, %struct.Vec3f %n0)
  %full_ns = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %normal_mat, %struct.Vec3f %ns0)
  %full_x = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %wfr, %struct.Vec3f %dx)
  %full_y = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %wfr, %struct.Vec3f %dy)
  br label %save
translated:
  ; CameraWorld is a translation: only the position changes.
  %op = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 15
  %origin = load %struct.Vec3f, ptr %op, align 4
  %wp = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %origin)
  br label %save
camera:
  %forward = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %inv = getelementptr %struct.Transform, ptr %forward, i64 0, i32 1
  call void @pbrt_mat4_transpose(ptr %forward, ptr %normal_mat)
  %cp = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %inv, %struct.Vec3f %p)
  %cn = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %normal_mat, %struct.Vec3f %n0)
  %cns = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %normal_mat, %struct.Vec3f %ns0)
  %cx = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inv, %struct.Vec3f %dx)
  %cy = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inv, %struct.Vec3f %dy)
  br label %save
save:
  %pos = phi %struct.Vec3f [ %wp, %translated ], [ %full_p, %full_world ], [ %cp, %camera ]
  %normal = phi %struct.Vec3f [ %n0, %translated ], [ %full_n, %full_world ], [ %cn, %camera ]
  %shading = phi %struct.Vec3f [ %ns0, %translated ], [ %full_ns, %full_world ], [ %cns, %camera ]
  %x = phi %struct.Vec3f [ %dx, %translated ], [ %full_x, %full_world ], [ %cx, %camera ]
  %y = phi %struct.Vec3f [ %dy, %translated ], [ %full_y, %full_world ], [ %cy, %camera ]
  %dzdx = extractvalue %struct.Vec3f %x, 2
  %dzdy = extractvalue %struct.Vec3f %y, 2
  store i32 1, ptr %visible, align 4
  %dst_pos = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 0
  store %struct.Vec3f %pos, ptr %dst_pos, align 4
  %dst_dzdx = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 3
  store float %dzdx, ptr %dst_dzdx, align 4
  %dst_dzdy = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 4
  store float %dzdy, ptr %dst_dzdy, align 4
  %dst_normal = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 5
  store %struct.Vec3f %normal, ptr %dst_normal, align 4
  %dst_shading = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 8
  store %struct.Vec3f %shading, ptr %dst_shading, align 4
  %dst_uv = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 11
  store %struct.Vec2f %uv, ptr %dst_uv, align 4
  %ap = getelementptr %struct.Visible, ptr %visible, i64 0, i32 2
  store <4 x float> %albedo, ptr %ap, align 16
  ret void
}

; Tile-local Welford statistics use the unclipped-by-filter sensor value,
; not the final output-space RGB or a photon contribution.
define dso_local void @pbrt_gbuffer_add(ptr %film, ptr %visible, i32 %x, i32 %y, ptr %lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind {
entry:
  %flag = load i32, ptr %visible, align 4
  %hit = icmp ne i32 %flag, 0
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %slot, align 8
  %exists = icmp ne ptr %aux, null
  %active = and i1 %hit, %exists
  br i1 %active, label %eval, label %done
eval:
  %width = load i32, ptr %film, align 4
  %row = mul i32 %width, %y
  %pixel = add i32 %row, %x
  %p = getelementptr %struct.GPixel, ptr %aux, i32 %pixel
  %dw = fpext float %weight to double
  %w = load double, ptr %p, align 8
  %sum = fadd double %w, %dw
  store double %sum, ptr %p, align 8
  %address = getelementptr %struct.GPixel, ptr %p, i64 0, i32 3
  %old_n = load i64, ptr %address, align 8
  %n = add i64 %old_n, 1
  store i64 %n, ptr %address, align 8
  %nf = uitofp i64 %n to float
  %csp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  %cs0 = load ptr, ptr %csp, align 8
  %is_null = icmp eq ptr %cs0, null
  %default = call ptr @pbrt_colorspace_srgb()
  %cs = select i1 %is_null, ptr %default, ptr %cs0
  %illum = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %mat = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 5
  %lut471 = load ptr, ptr %illum, align 8
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ill = call <4 x float> @pbrt_densely_sampled_eval4(ptr %lut471, <4 x float> %lams)
  %ap = getelementptr %struct.Visible, ptr %visible, i64 0, i32 2
  %rho = load <4 x float>, ptr %ap, align 16
  %albedo = fmul <4 x float> %rho, %ill
  %xyz = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> %albedo, %struct.SampledWavelengths %swl)
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %mat, %struct.Vec3f %xyz)
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  %rgb0 = insertelement <3 x float> poison, float %r, i32 0
  %rgb1 = insertelement <3 x float> %rgb0, float %g, i32 1
  %color = insertelement <3 x float> %rgb1, float %b, i32 2
  %sensor = call <4 x double> @pbrt_film_accum_sample(<4 x double> zeroinitializer, ptr %lut, <4 x float> %L, %struct.SampledWavelengths %swl, float 1.0, float %ir, float %mc)
  br label %channel
channel:
  %c = phi i32 [ 0, %eval ], [ %cn, %channel ]
  %ad = getelementptr %struct.GPixel, ptr %p, i64 0, i32 1, i32 %c
  %mp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 4, i32 %c
  %sp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 5, i32 %c
  %al = extractelement <3 x float> %color, i32 %c
  %scaled = fmul float %al, %weight
  %delta = fpext float %scaled to double
  %prev = load double, ptr %ad, align 8
  %value = fadd double %prev, %delta
  store double %value, ptr %ad, align 8
  %vd = extractelement <4 x double> %sensor, i32 %c
  %v = fptrunc double %vd to float
  %m0 = load float, ptr %mp, align 4
  %s0 = load float, ptr %sp, align 4
  %d = fsub float %v, %m0
  %inc = fdiv float %d, %nf
  %m = fadd float %m0, %inc
  %d2 = fsub float %v, %m
  %ds = fmul float %d, %d2
  %s = fadd float %s0, %ds
  store float %m, ptr %mp, align 4
  store float %s, ptr %sp, align 4
  %cn = add i32 %c, 1
  %end = icmp eq i32 %cn, 3
  br i1 %end, label %geometry, label %channel
geometry:
  %i = phi i32 [ 0, %channel ], [ %j, %geometry ]
  %src = getelementptr %struct.Visible, ptr %visible, i64 0, i32 1, i32 %i
  %dst = getelementptr %struct.GPixel, ptr %p, i64 0, i32 2, i32 %i
  %f = load float, ptr %src, align 4
  %before = load float, ptr %dst, align 4
  %term = fmul float %weight, %f
  %after = fadd float %before, %term
  store float %after, ptr %dst, align 4
  %j = add i32 %i, 1
  %last = icmp eq i32 %j, 13
  br i1 %last, label %done, label %geometry
done:
  ret void
}
