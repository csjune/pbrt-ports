; lib/core/ray_interaction.ll -- Ray, SurfaceInteraction, robust floating-point
; OffsetRayOrigin, SpawnRay, and SpawnRayTo matching pbrt-v4.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
; 0:p, 1:pError, 2:wo, 3:n, 4:ns, 5:dpdu, 6:dpdv, 7:uv, 8:t_hit, 9:mat_id, 10:area_light_id, 11:mesh_id, 12:tri_idx, 13:inside_med_id, 14:outside_med_id
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}

declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @lml_next_float_up(float)
declare float @lml_next_float_down(float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)

; Ray::operator()(t) rounds the displacement before adding the origin.
; This point feeds both medium lookups and the shadow-ray RNG.
define dso_local %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %o, %struct.Vec3f %d, float %t) nounwind memory(none) {
entry:
  %ox = extractvalue %struct.Vec3f %o, 0
  %oy = extractvalue %struct.Vec3f %o, 1
  %oz = extractvalue %struct.Vec3f %o, 2
  %dx = extractvalue %struct.Vec3f %d, 0
  %dy = extractvalue %struct.Vec3f %d, 1
  %dz = extractvalue %struct.Vec3f %d, 2
  %mx = fmul float %dx, %t
  %x = fadd float %ox, %mx
  %my = fmul float %dy, %t
  %y = fadd float %oy, %my
  %mz = fmul float %dz, %t
  %z = fadd float %oz, %mz
  %a = insertvalue %struct.Vec3f poison, float %x, 0
  %b = insertvalue %struct.Vec3f %a, float %y, 1
  %p = insertvalue %struct.Vec3f %b, float %z, 2
  ret %struct.Vec3f %p
}

; Exact pbrt-v4 OffsetRayOrigin(p, pError, n, w)
define dso_local %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %pErr, %struct.Vec3f %n, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %anx = call float @llvm.fabs.f32(float %nx)
  %any = call float @llvm.fabs.f32(float %ny)
  %anz = call float @llvm.fabs.f32(float %nz)
  ; v4 Dot(Abs(n), pi.Error()) and Dot(w,n) use the normal overload.
  %abs_n = call %struct.Vec3f @pbrt_vec3_make(float %anx, float %any, float %anz)
  %d = call float @pbrt_dot_normal(%struct.Vec3f %pErr, %struct.Vec3f %abs_n)
  %wn = call float @pbrt_dot_normal(%struct.Vec3f %w, %struct.Vec3f %n)
  %neg = fcmp olt float %wn, 0.0
  %nd = fneg float %d
  %ds = select i1 %neg, float %nd, float %d

  %ox = fmul float %ds, %nx
  %oy = fmul float %ds, %ny
  %oz = fmul float %ds, %nz

  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2

  %qx0 = fadd float %px, %ox
  %qy0 = fadd float %py, %oy
  %qz0 = fadd float %pz, %oz

  ; Round each component away from surface by 1 ULP
  %ux = call float @lml_next_float_up(float %qx0)
  %dx = call float @lml_next_float_down(float %qx0)
  %gx = fcmp ogt float %ox, 0.0
  %lx = fcmp olt float %ox, 0.0
  %qx1 = select i1 %lx, float %dx, float %qx0
  %qx = select i1 %gx, float %ux, float %qx1

  %uy = call float @lml_next_float_up(float %qy0)
  %dy = call float @lml_next_float_down(float %qy0)
  %gy = fcmp ogt float %oy, 0.0
  %ly = fcmp olt float %oy, 0.0
  %qy1 = select i1 %ly, float %dy, float %qy0
  %qy = select i1 %gy, float %uy, float %qy1

  %uz = call float @lml_next_float_up(float %qz0)
  %dz = call float @lml_next_float_down(float %qz0)
  %gz = fcmp ogt float %oz, 0.0
  %lz = fcmp olt float %oz, 0.0
  %qz1 = select i1 %lz, float %dz, float %qz0
  %qz = select i1 %gz, float %uz, float %qz1

  %res = call %struct.Vec3f @pbrt_vec3_make(float %qx, float %qy, float %qz)
  ret %struct.Vec3f %res
}

; Current ray medium takes precedence on a non-transition surface.
define dso_local void @pbrt_si_inherit_medium(ptr %si, i32 %medium) nounwind alwaysinline {
entry:
  %in = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %out = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %inside = load i32, ptr %in, align 4
  %outside = load i32, ptr %out, align 4
  %same = icmp eq i32 %inside, %outside
  br i1 %same, label %inherit, label %done
inherit:
  store i32 %medium, ptr %in, align 4
  store i32 %medium, ptr %out, align 4
  br label %done
done:
  ret void
}

define dso_local %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %d) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %p1 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %p3 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %p13 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %p14 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %p = load %struct.Vec3f, ptr %p0, align 4
  %pe = load %struct.Vec3f, ptr %p1, align 4
  %n = load %struct.Vec3f, ptr %p3, align 4
  %in_m = load i32, ptr %p13, align 4
  %out_m = load i32, ptr %p14, align 4
  %o = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %pe, %struct.Vec3f %n, %struct.Vec3f %d)
  %dn = call float @pbrt_dot_normal(%struct.Vec3f %d, %struct.Vec3f %n)
  %going_out = fcmp ogt float %dn, 0.0
  %med = select i1 %going_out, i32 %out_m, i32 %in_m
  %r0 = insertvalue %struct.Ray poison, %struct.Vec3f %o, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %d, 1
  %r2 = insertvalue %struct.Ray %r1, float 0.0, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med, 3
  ret %struct.Ray %r3
}

; Exact pbrt-v4 SpawnRayTo(Point3fi pFrom, Normal3f n, Float time, Point3f pTo):
; d = pTo - Point3f(pFrom), o = OffsetRayOrigin(pFrom, n, d).
; Keeps d unreversed when pTo lies on or within pError of the hit plane.
define dso_local %struct.Ray @pbrt_spawn_ray_to_point(ptr %si, %struct.Vec3f %p2) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %p = load %struct.Vec3f, ptr %p0, align 4
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p2, %struct.Vec3f %p)
  %ray = tail call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %d)
  ret %struct.Ray %ray
}

; SpawnRayTo(Point3fi, Normal3f, ..., Point3fi, Normal3f) offsets the
; destination towards the *already offset* source. Keep d unnormalized:
; the VolPath transmittance RNG hashes the actual ray, not the sampled wi.
define dso_local %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f %o, %struct.Vec3f %p, %struct.Vec3f %err, %struct.Vec3f %n) nounwind memory(none) {
entry:
  %back = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %o, %struct.Vec3f %p)
  %target = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %err, %struct.Vec3f %n, %struct.Vec3f %back)
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %target, %struct.Vec3f %o)
  ret %struct.Vec3f %d
}

; Point-only callers have no endpoint interval or normal.
define dso_local %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %p2, ptr %out_tmax) nounwind {
entry:
  %ray = tail call %struct.Ray @spawn_to(ptr %si, %struct.Vec3f %p2, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i1 false, ptr %out_tmax)
  ret %struct.Ray %ray
}

define dso_local %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %p2, %struct.Vec3f %err2, %struct.Vec3f %n2, ptr %out_tmax) nounwind {
entry:
  %ray = tail call %struct.Ray @spawn_to(ptr %si, %struct.Vec3f %p2, %struct.Vec3f %err2, %struct.Vec3f %n2, i1 true, ptr %out_tmax)
  ret %struct.Ray %ray
}

define internal %struct.Ray @spawn_to(ptr %si, %struct.Vec3f %p2, %struct.Vec3f %err2, %struct.Vec3f %n2, i1 %interaction, ptr %out_tmax) nounwind alwaysinline {
entry:
  %p0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %p1 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %p3 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %p13 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %p14 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %p = load %struct.Vec3f, ptr %p0, align 4
  %pe = load %struct.Vec3f, ptr %p1, align 4
  %n = load %struct.Vec3f, ptr %p3, align 4
  %in_m = load i32, ptr %p13, align 4
  %out_m = load i32, ptr %p14, align 4
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p2, %struct.Vec3f %p)
  %o = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %pe, %struct.Vec3f %n, %struct.Vec3f %d0)
  br i1 %interaction, label %toward_interaction, label %toward_point
toward_interaction:
  %offset_d = call %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f %o, %struct.Vec3f %p2, %struct.Vec3f %err2, %struct.Vec3f %n2)
  br label %finish
toward_point:
  %point_d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p2, %struct.Vec3f %o)
  br label %finish
finish:
  %d = phi %struct.Vec3f [ %offset_d, %toward_interaction ], [ %point_d, %toward_point ]
  %dn = call float @pbrt_dot_normal(%struct.Vec3f %d, %struct.Vec3f %n)
  %going_out = fcmp ogt float %dn, 0.0
  %med = select i1 %going_out, i32 %out_m, i32 %in_m
  store float f0x3F7FF972, ptr %out_tmax, align 4 ; 1 - ShadowEpsilon
  %r0 = insertvalue %struct.Ray poison, %struct.Vec3f %o, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %d, 1
  %r2 = insertvalue %struct.Ray %r1, float 0.0, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med, 3
  ret %struct.Ray %r3
}

declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)

; SurfaceInteraction::SkipIntersection: advance both auxiliary origins by
; the main ray's hit distance without changing their directions.
define dso_local void @pbrt_skip_ray_diffs(ptr captures(none) %si, ptr noalias captures(none) %diff) nounwind memory(argmem: readwrite) {
entry:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp, align 4
  %r = load %struct.PbrtRayDiff, ptr %diff, align 4
  %ox = extractvalue %struct.PbrtRayDiff %r, 0
  %oy = extractvalue %struct.PbrtRayDiff %r, 1
  %dx = extractvalue %struct.PbrtRayDiff %r, 2
  %dy = extractvalue %struct.PbrtRayDiff %r, 3
  %tx = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dx, float %t)
  %ty = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dy, float %t)
  %x = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ox, %struct.Vec3f %tx)
  %y = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %oy, %struct.Vec3f %ty)
  %yp = getelementptr %struct.PbrtRayDiff, ptr %diff, i64 0, i32 1
  store %struct.Vec3f %x, ptr %diff, align 4
  store %struct.Vec3f %y, ptr %yp, align 4
  ret void
}

; One screen axis of v4 SurfaceInteraction::SpawnRay. eta is the actual
; relative IOR of the sample, including when the ray leaves a dielectric.
define internal %struct.Vec3f @specular_direction(%struct.Vec3f %rd, %struct.Vec3f %wo, %struct.Vec3f %wi, %struct.Vec3f %n, %struct.Vec3f %dndu, %struct.Vec3f %dndv, float %du, float %dv, i1 %transmit, float %eta) nounwind memory(none) alwaysinline {
entry:
  %nu = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dndu, float %du)
  %nv = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dndv, float %dv)
  %dn = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %nu, %struct.Vec3f %nv)
  %neg_rd = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %dwo = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %neg_rd, %struct.Vec3f %wo)
  %cos_o = call float @pbrt_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %n)
  %a = call float @pbrt_dot_normal(%struct.Vec3f %dwo, %struct.Vec3f %n)
  %b = call float @pbrt_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %dn)
  %dcos = fadd float %a, %b
  br i1 %transmit, label %refract, label %reflect
reflect:
  %base_r = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %wi, %struct.Vec3f %dwo)
  %r1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dn, float %cos_o)
  %r2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %dcos)
  %r3 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %r1, %struct.Vec3f %r2)
  %r4 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %r3, float 2.0)
  %r = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %base_r, %struct.Vec3f %r4)
  ret %struct.Vec3f %r
refract:
  ; Orient both n and dn toward wo. The sign cancels in dmu*n and
  ; cos_o/cos_i, but not in mu*dn. Keep the oriented values explicit.
  %back = fcmp olt float %cos_o, 0.0
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n)
  %ndn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dn)
  %nt = select i1 %back, %struct.Vec3f %nn, %struct.Vec3f %n
  %dnt = select i1 %back, %struct.Vec3f %ndn, %struct.Vec3f %dn
  %ndcos = fneg float %dcos
  %dcos_t = select i1 %back, float %ndcos, float %dcos
  %co = call float @llvm.fabs.f32(float %cos_o)
  %ci = call float @pbrt_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %nt)
  %abs_ci = call float @llvm.fabs.f32(float %ci)
  %co_eta = fdiv float %co, %eta
  %mu = fsub float %co_eta, %abs_ci
  %inv_eta = fdiv float 1.0, %eta
  %eta2 = fmul float %eta, %eta
  %inv_eta2 = fdiv float 1.0, %eta2
  %c1 = fmul float %inv_eta2, %co
  %c2 = fdiv float %c1, %ci
  %c3 = fadd float %inv_eta, %c2
  %dmu = fmul float %dcos_t, %c3
  %eta_dwo = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dwo, float %eta)
  %base_t = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %wi, %struct.Vec3f %eta_dwo)
  %t1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dnt, float %mu)
  %t2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %nt, float %dmu)
  %t3 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %t1, %struct.Vec3f %t2)
  %t = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %base_t, %struct.Vec3f %t3)
  ret %struct.Vec3f %t
}

; Projection has already advanced the origins. v4 propagates differentials
; for a pure delta sample on any surface, including analytic shapes.
; Planar and constant-normal surfaces have zero normal derivatives.
define dso_local i1 @pbrt_specular_ray_diffs(ptr captures(none) %si, ptr noalias captures(none) %diff, <4 x float> %uv, %struct.Vec3f %wi, i32 %flags, float %eta) nounwind memory(argmem: readwrite) {
entry:
  ; pdfIsProportional (bit 3) is carried alongside the lobe flags here.
  ; It affects MIS, not reflection or transmission through a smooth coat.
  %lobe = and i32 %flags, -9
  %refl = icmp eq i32 %lobe, 5
  %trans = icmp eq i32 %lobe, 6
  %delta = or i1 %refl, %trans
  br i1 %delta, label %project, label %invalid
project:
  %wop = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %up = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 15
  %vp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 16
  %wo = load %struct.Vec3f, ptr %wop, align 4
  %n = load %struct.Vec3f, ptr %np, align 4
  %dndu = load %struct.Vec3f, ptr %up, align 4
  %dndv = load %struct.Vec3f, ptr %vp, align 4
  %dudx = extractelement <4 x float> %uv, i32 0
  %dvdx = extractelement <4 x float> %uv, i32 1
  %dudy = extractelement <4 x float> %uv, i32 2
  %dvdy = extractelement <4 x float> %uv, i32 3
  %r = load %struct.PbrtRayDiff, ptr %diff, align 4
  %ox = extractvalue %struct.PbrtRayDiff %r, 0
  %oy = extractvalue %struct.PbrtRayDiff %r, 1
  %dx = extractvalue %struct.PbrtRayDiff %r, 2
  %dy = extractvalue %struct.PbrtRayDiff %r, 3
  %x = call %struct.Vec3f @specular_direction(%struct.Vec3f %dx, %struct.Vec3f %wo, %struct.Vec3f %wi, %struct.Vec3f %n, %struct.Vec3f %dndu, %struct.Vec3f %dndv, float %dudx, float %dvdx, i1 %trans, float %eta)
  %y = call %struct.Vec3f @specular_direction(%struct.Vec3f %dy, %struct.Vec3f %wo, %struct.Vec3f %wi, %struct.Vec3f %n, %struct.Vec3f %dndu, %struct.Vec3f %dndv, float %dudy, float %dvdy, i1 %trans, float %eta)
  ; Ordered comparisons also reject NaN from singular refraction.
  %x2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %x)
  %y2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %y)
  %ox2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ox)
  %oy2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %oy)
  %x_ok = fcmp ole float %x2, f0x5A0E1BCA ; 1e16f
  %y_ok = fcmp ole float %y2, f0x5A0E1BCA
  %ox_ok = fcmp ole float %ox2, f0x5A0E1BCA
  %oy_ok = fcmp ole float %oy2, f0x5A0E1BCA
  %dirs_ok = and i1 %x_ok, %y_ok
  %origins_ok = and i1 %ox_ok, %oy_ok
  %ok = and i1 %dirs_ok, %origins_ok
  %xp = getelementptr %struct.PbrtRayDiff, ptr %diff, i64 0, i32 2
  %yp = getelementptr %struct.PbrtRayDiff, ptr %diff, i64 0, i32 3
  store %struct.Vec3f %x, ptr %xp, align 4
  store %struct.Vec3f %y, ptr %yp, align 4
  ret i1 %ok
invalid:
  ret i1 false
}
