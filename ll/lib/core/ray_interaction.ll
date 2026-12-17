; lib/core/ray_interaction.ll -- Ray, SurfaceInteraction, robust floating-point
; OffsetRayOrigin, SpawnRay, and SpawnRayTo matching pbrt-v4.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
; 0:p, 1:pError, 2:wo, 3:n, 4:ns, 5:dpdu, 6:dpdv, 7:uv, 8:t_hit, 9:mat_id, 10:area_light_id, 11:mesh_id, 12:tri_idx, 13:inside_med_id, 14:outside_med_id
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}

declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @lml_next_float_up(float)
declare float @lml_next_float_down(float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)

; Exact pbrt-v4 OffsetRayOrigin(p, pError, n, w)
define dso_local %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %pErr, %struct.Vec3f %n, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %ex = extractvalue %struct.Vec3f %pErr, 0
  %ey = extractvalue %struct.Vec3f %pErr, 1
  %ez = extractvalue %struct.Vec3f %pErr, 2
  %anx = call float @llvm.fabs.f32(float %nx)
  %any = call float @llvm.fabs.f32(float %ny)
  %anz = call float @llvm.fabs.f32(float %nz)
  %d0 = fmul float %anx, %ex
  %d1 = call float @llvm.fmuladd.f32(float %any, float %ey, float %d0)
  %d = call float @llvm.fmuladd.f32(float %anz, float %ez, float %d1)

  %wn = call float @pbrt_vec3_dot(%struct.Vec3f %w, %struct.Vec3f %n)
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
  %dn = call float @pbrt_vec3_dot(%struct.Vec3f %d, %struct.Vec3f %n)
  %going_out = fcmp ogt float %dn, 0.0
  %med = select i1 %going_out, i32 %out_m, i32 %in_m
  %r0 = insertvalue %struct.Ray undef, %struct.Vec3f %o, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %d, 1
  %r2 = insertvalue %struct.Ray %r1, float 0.0, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med, 3
  ret %struct.Ray %r3
}

; Spawn shadow ray from si to target point p2; writes tMax = 1 - ShadowEpsilon (0.9999) into *out_tmax
define dso_local %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %p2, ptr %out_tmax) nounwind {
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
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p2, %struct.Vec3f %o)
  %dn = call float @pbrt_vec3_dot(%struct.Vec3f %d, %struct.Vec3f %n)
  %going_out = fcmp ogt float %dn, 0.0
  %med = select i1 %going_out, i32 %out_m, i32 %in_m
  store float 0x3FEFFF2E40000000, ptr %out_tmax, align 4 ; 1 - 1e-4
  %r0 = insertvalue %struct.Ray undef, %struct.Vec3f %o, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %d, 1
  %r2 = insertvalue %struct.Ray %r1, float 0.0, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med, 3
  ret %struct.Ray %r3
}
