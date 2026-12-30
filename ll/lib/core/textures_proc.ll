; lib/core/textures_proc.ll -- Phase 6 Procedural Textures matching pbrt-v4:
;   kind=2: Bilerp, 3: Checkerboard, 4: Scale, 5: Mix, 6: Fbm,
;   7: Wrinkled, 8: Windy, 9: Marble, 10: Dots, 11: DirectionMix.

%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.ImageCoordinates = type { float, float, float, float, float, float }
%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }

; Stored in PbrtTexture.extra_ptr when kind >= 2
%struct.PbrtProcTexData = type {
  i32, i32, i32, i32,                             ; 0:tex_a, 1:tex_b, 2:tex_c (amt), 3:octaves_or_dim
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 4:c0/v00, 5:c1/v01, 6:v10/dir, 7:v11
  float, float, float, float,                      ; 8:p0(rough/amt), 9:p1(scale), 10:p2(variation), 11:p3
  %struct.SquareMatrix4                            ; 12: textureFromRender for 3D mappings
}

declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare float @pbrt_safe_acosf(float) memory(none)
declare float @pbrt_cpu_atan2f(float, float) memory(none)
declare float @llvm.sqrt.f32(float)

declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f) memory(read)
declare float @llvm.maxnum.f32(float, float)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f) memory(argmem: read)
declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare float @pbrt_cpu_sinf(float)
declare float @pbrt_cpu_logf(float) nounwind memory(none)
declare float @pbrt_clampf(float, float, float)
declare float @pbrt_lerp(float, float, float)
declare float @pbrt_perlin_noise3(float, float, float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr captures(none), float, float, float, float, float, float) nounwind memory(read)
declare float @pbrt_mipmap_lookup_scalar(ptr captures(none), float, float, float, float, float, float) nounwind
declare i32 @pbrt_ptex_num_faces(ptr captures(address_is_null)) nounwind memory(read)
declare %struct.Vec3f @pbrt_ptex_eval_rgb(ptr captures(address_is_null), i32, float, float, float, float, float, float) nounwind
declare float @pbrt_ptex_eval_scalar(ptr captures(address_is_null), i32, float, float, float, float, float, float) nounwind

define internal float @v3_avg(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %r = extractvalue %struct.Vec3f %v, 0
  %g = extractvalue %struct.Vec3f %v, 1
  %b = extractvalue %struct.Vec3f %v, 2
  %eq0 = fcmp oeq float %r, %g
  %eq1 = fcmp oeq float %g, %b
  %eq_all = and i1 %eq0, %eq1
  br i1 %eq_all, label %same, label %calc
same:
  ret float %r
calc:
  %s0 = fadd float %r, %g
  %s1 = fadd float %s0, %b
  %avg = fdiv float %s1, 3.0
  ret float %avg
}

define internal %struct.Vec3f @v3_mul(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx = fmul float %ax, %bx
  %ry = fmul float %ay, %by
  %rz = fmul float %az, %bz
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define internal %struct.Vec3f @v3_lerp_t(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx = call float @pbrt_lerp(float %t, float %ax, float %bx)
  %ry = call float @pbrt_lerp(float %t, float %ay, float %by)
  %rz = call float @pbrt_lerp(float %t, float %az, float %bz)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define internal float @clamp_nan(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %ge_lo = fcmp oge float %v, %lo
  %v1 = select i1 %ge_lo, float %v, float %lo
  %le_hi = fcmp ole float %v1, %hi
  %v2 = select i1 %le_hi, float %v1, float %hi
  ret float %v2
}

; Exact parity of floor(x) without fptosi UB: for |floor(x)| >= 2^24 every finite float is even
define internal i32 @safe_floor_parity(float %x) nounwind memory(none) alwaysinline {
entry:
  %fx = call float @llvm.floor.f32(float %x)
  %afx = call float @llvm.fabs.f32(float %fx)
  %ok = fcmp olt float %afx, 16777216.0
  %cl = select i1 %ok, float %fx, float 0.0
  %iv = fptosi float %cl to i32
  %par = and i32 %iv, 1
  ret i32 %par
}

define internal %struct.Vec2f @eval_scaled_uv(ptr captures(none) %tp, %struct.Vec2f %uv) nounwind memory(read) alwaysinline {
entry:
  %usp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %vsp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %udp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 5
  %vdp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 6
  %us = load float, ptr %usp, align 4
  %vs = load float, ptr %vsp, align 4
  %ud = load float, ptr %udp, align 4
  %vd = load float, ptr %vdp, align 4
  %u0 = extractvalue %struct.Vec2f %uv, 0
  %v0 = extractvalue %struct.Vec2f %uv, 1
  %su.mul = fmul float %u0, %us
  %su = fadd float %ud, %su.mul
  %sv.mul = fmul float %v0, %vs
  %sv = fadd float %vd, %sv.mul
  %r0 = insertvalue %struct.Vec2f poison, float %su, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %sv, 1
  ret %struct.Vec2f %r1
}

; The same image footprint is used for direct, nested and displaced lookups.
; v4 reflects the coordinate with respect to the image origin after mapping.
define dso_local %struct.ImageCoordinates @pbrt_image_coordinates(ptr captures(none) %tp, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint) nounwind memory(read) {
entry:
  %slot = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 8
  %mapping = load ptr, ptr %slot, align 8
  %use_uv = icmp eq ptr %mapping, null
  br i1 %use_uv, label %local, label %transform
local:
  %st = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %u = extractvalue %struct.Vec2f %st, 0
  %v = extractvalue %struct.Vec2f %st, 1
  %usp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %vsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %us = load float, ptr %usp, align 4
  %vs = load float, ptr %vsp, align 4
  %diffs = extractvalue %struct.TextureDiffs %footprint, 0
  %dudx = extractelement <4 x float> %diffs, i32 0
  %dvdx = extractelement <4 x float> %diffs, i32 1
  %dudy = extractelement <4 x float> %diffs, i32 2
  %dvdy = extractelement <4 x float> %diffs, i32 3
  %ux = fmul float %us, %dudx
  %vx = fmul float %vs, %dvdx
  %uy = fmul float %us, %dudy
  %vy = fmul float %vs, %dvdy
  br label %pack
transform:
  %dx = extractvalue %struct.TextureDiffs %footprint, 1
  %dy = extractvalue %struct.TextureDiffs %footprint, 2
  %pt = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mapping, %struct.Vec3f %p)
  %dpdx = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mapping, %struct.Vec3f %dx)
  %dpdy = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mapping, %struct.Vec3f %dy)
  %tag = getelementptr %struct.ImageMapping, ptr %mapping, i64 0, i32 3
  %kind = load i32, ptr %tag, align 4
  %planar = icmp eq i32 %kind, 3
  br i1 %planar, label %plane, label %polar
plane:
  %sp = getelementptr %struct.ImageMapping, ptr %mapping, i64 0, i32 1
  %tp0 = getelementptr %struct.ImageMapping, ptr %mapping, i64 0, i32 2
  %v1 = load %struct.Vec3f, ptr %sp, align 4
  %v2 = load %struct.Vec3f, ptr %tp0, align 4
  %udp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 5
  %vdp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 6
  %ud = load float, ptr %udp, align 4
  %vd = load float, ptr %vdp, align 4
  %u0 = call float @pbrt_vec3_dot(%struct.Vec3f %pt, %struct.Vec3f %v1)
  %v0 = call float @pbrt_vec3_dot(%struct.Vec3f %pt, %struct.Vec3f %v2)
  %pu = fadd float %ud, %u0
  %pv = fadd float %vd, %v0
  br label %gradients
polar:
  %x = extractvalue %struct.Vec3f %pt, 0
  %y = extractvalue %struct.Vec3f %pt, 1
  %z = extractvalue %struct.Vec3f %pt, 2
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %xy = fadd float %xx, %yy
  ; The azimuth has no derivative on the axis. Keep the footprint finite.
  %off_axis = fcmp ogt float %xy, 0.0
  %r2 = select i1 %off_axis, float %xy, float 1.0
  %den = fmul float f0x40C90FDB, %r2
  %ny = fneg float %y
  %gx = fdiv float %ny, %den
  %gy = fdiv float %x, %den
  %az = call %struct.Vec3f @pbrt_vec3_make(float %gx, float %gy, float 0.0)
  %cyl = icmp eq i32 %kind, 2
  br i1 %cyl, label %cylinder, label %sphere
cylinder:
  %angle = call float @pbrt_cpu_atan2f(float %y, float %x)
  %offset = fadd float f0x40490FDB, %angle
  %cu = fmul float %offset, f0x3E22F983
  br label %gradients
sphere:
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pt)
  %nx = extractvalue %struct.Vec3f %unit, 0
  %nu_y = extractvalue %struct.Vec3f %unit, 1
  %nz = extractvalue %struct.Vec3f %unit, 2
  %theta = call float @pbrt_safe_acosf(float %nz)
  %phi0 = call float @pbrt_cpu_atan2f(float %nu_y, float %nx)
  %neg = fcmp olt float %phi0, 0.0
  %phi1 = fadd float %phi0, f0x40C90FDB
  %phi = select i1 %neg, float %phi1, float %phi0
  %su = fmul float %theta, f0x3EA2F983
  %sv = fmul float %phi, f0x3E22F983
  %r = call float @llvm.sqrt.f32(float %r2)
  %zz = fmul float %z, %z
  %len2 = fadd float %r2, %zz
  %den_t = fmul float f0x40490FDB, %len2
  %scale = fdiv float 1.0, %den_t
  %xz = fmul float %x, %z
  %yz = fmul float %y, %z
  %tx = fdiv float %xz, %r
  %ty = fdiv float %yz, %r
  %tz0 = fneg float %r
  %tz = select i1 %off_axis, float %tz0, float 0.0
  %dir = call %struct.Vec3f @pbrt_vec3_make(float %tx, float %ty, float %tz)
  %elevation = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dir, float %scale)
  br label %gradients
gradients:
  ; v4 returns (theta, phi) for sphere coordinates but projects its
  ; differentials onto the azimuth and elevation gradients in this order.
  %a = phi float [ %pu, %plane ], [ %cu, %cylinder ], [ %su, %sphere ]
  %b = phi float [ %pv, %plane ], [ %z, %cylinder ], [ %sv, %sphere ]
  %ds = phi %struct.Vec3f [ %v1, %plane ], [ %az, %cylinder ], [ %az, %sphere ]
  %dt = phi %struct.Vec3f [ %v2, %plane ], [ { float 0.0, float 0.0, float 1.0 }, %cylinder ], [ %elevation, %sphere ]
  %ax = call float @pbrt_vec3_dot(%struct.Vec3f %ds, %struct.Vec3f %dpdx)
  %bx = call float @pbrt_vec3_dot(%struct.Vec3f %dt, %struct.Vec3f %dpdx)
  %ay = call float @pbrt_vec3_dot(%struct.Vec3f %ds, %struct.Vec3f %dpdy)
  %by = call float @pbrt_vec3_dot(%struct.Vec3f %dt, %struct.Vec3f %dpdy)
  br label %pack
pack:
  %s = phi float [ %u, %local ], [ %a, %gradients ]
  %t0 = phi float [ %v, %local ], [ %b, %gradients ]
  %dsdx = phi float [ %ux, %local ], [ %ax, %gradients ]
  %dtdx = phi float [ %vx, %local ], [ %bx, %gradients ]
  %dsdy = phi float [ %uy, %local ], [ %ay, %gradients ]
  %dtdy = phi float [ %vy, %local ], [ %by, %gradients ]
  %t = fsub float 1.0, %t0
  %c0 = insertvalue %struct.ImageCoordinates poison, float %s, 0
  %c1 = insertvalue %struct.ImageCoordinates %c0, float %t, 1
  %c2 = insertvalue %struct.ImageCoordinates %c1, float %dsdx, 2
  %c3 = insertvalue %struct.ImageCoordinates %c2, float %dtdx, 3
  %c4 = insertvalue %struct.ImageCoordinates %c3, float %dsdy, 4
  %c5 = insertvalue %struct.ImageCoordinates %c4, float %dtdy, 5
  ret %struct.ImageCoordinates %c5
}

define internal i32 @safe_fptosi_nonneg(float %x) nounwind memory(none) alwaysinline {
entry:
  %ge0 = fcmp oge float %x, 0.0
  %x1 = select i1 %ge0, float %x, float 0.0
  %le_max = fcmp ole float %x1, f0x4EFFFFFE ; 2147483520.0
  %x2 = select i1 %le_max, float %x1, float f0x4EFFFFFE
  %iv = fptosi float %x2 to i32
  ret i32 %iv
}

; v4 FBm and Turbulence use the two screen differentials in the leaf's
; texture space. Only the last visible octave is partially weighted.
define internal float @proc_fractal(ptr captures(none) %data, %struct.TextureDiffs %footprint, float %scale, %struct.Vec3f %p, i32 %octaves, float %omega, i1 %turbulence) nounwind memory(argmem: read) {
entry:
  %m = getelementptr %struct.PbrtProcTexData, ptr %data, i64 0, i32 12
  %dx = extractvalue %struct.TextureDiffs %footprint, 1
  %dy = extractvalue %struct.TextureDiffs %footprint, 2
  %dx0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %dx)
  %dy0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %dy)
  %tx = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dx0, float %scale)
  %ty = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dy0, float %scale)
  %lx = call float @pbrt_vec3_dot(%struct.Vec3f %tx, %struct.Vec3f %tx)
  %ly = call float @pbrt_vec3_dot(%struct.Vec3f %ty, %struct.Vec3f %ty)
  %len2 = call float @llvm.maxnum.f32(float %lx, float %ly)
  %has_size = fcmp ogt float %len2, 0.0
  %safe_len = select i1 %has_size, float %len2, float 1.0
  %ln = call float @pbrt_cpu_logf(float %safe_len)
  %log2 = fmul float %ln, f0x3FB8AA3B
  %half = fmul float %log2, 0.5
  %n0 = fsub float -1.0, %half
  %nonnegative = icmp sgt i32 %octaves, 0
  %count = select i1 %nonnegative, i32 %octaves, i32 0
  %too_many = icmp sgt i32 %count, 32
  %limit = select i1 %too_many, i32 32, i32 %count
  %max = sitofp i32 %limit to float
  %wanted = select i1 %has_size, float %n0, float %max
  %n = call float @clamp_nan(float %wanted, float 0.0, float %max)
  %nint = fptosi float %n to i32
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %full ]
  %sum = phi float [ 0.0, %entry ], [ %sum1, %full ]
  %amp = phi float [ 1.0, %entry ], [ %amp1, %full ]
  %freq = phi float [ 1.0, %entry ], [ %freq1, %full ]
  %qx = fmul float %px, %freq
  %qy = fmul float %py, %freq
  %qz = fmul float %pz, %freq
  %nv = call float @pbrt_perlin_noise3(float %qx, float %qy, float %qz)
  %abs = call float @llvm.fabs.f32(float %nv)
  %v = select i1 %turbulence, float %abs, float %nv
  %more = icmp slt i32 %i, %nint
  br i1 %more, label %full, label %partial
full:
  %term = fmul float %amp, %v
  %sum1 = fadd float %sum, %term
  %amp1 = fmul float %amp, %omega
  %freq1 = fmul float %freq, f0x3FFEB852
  %i1 = add i32 %i, 1
  br label %loop
partial:
  ; SmoothStep(n - floor(n), .3f, .7f)
  %floor = sitofp i32 %nint to float
  %frac = fsub float %n, %floor
  %num = fsub float %frac, f0x3E99999A
  %den = fsub float f0x3F333333, f0x3E99999A
  %t0 = fdiv float %num, %den
  %t = call float @clamp_nan(float %t0, float 0.0, float 1.0)
  %t2 = fmul float %t, %t
  %twot = fmul float 2.0, %t
  %fac = fsub float 3.0, %twot
  %w = fmul float %t2, %fac
  br i1 %turbulence, label %smooth_abs, label %smooth
smooth:
  %a = fmul float %amp, %w
  %tail = fmul float %a, %v
  %fbm = fadd float %sum, %tail
  ret float %fbm
smooth_abs:
  ; Turbulence accounts for the mean of the removed high frequencies.
  %mix = call float @pbrt_lerp(float %w, float f0x3E4CCCCD, float %abs)
  %weighted = fmul float %amp, %mix
  %start = fadd float %sum, %weighted
  br label %rest
rest:
  %j = phi i32 [ %nint, %smooth_abs ], [ %j1, %add_mean ]
  %acc = phi float [ %start, %smooth_abs ], [ %acc1, %add_mean ]
  %o = phi float [ %amp, %smooth_abs ], [ %o1, %add_mean ]
  %remains = icmp slt i32 %j, %limit
  br i1 %remains, label %add_mean, label %done
add_mean:
  %mean = fmul float %o, f0x3E4CCCCD
  %acc1 = fadd float %acc, %mean
  %o1 = fmul float %o, %omega
  %j1 = add i32 %j, 1
  br label %rest
done:
  ret float %acc
}

; The parser appends the parent after resolving its children. Requiring
; strictly decreasing IDs rejects cycles without truncating valid DAGs.
define internal %struct.Vec3f @eval_child_rgb(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %fallback, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %parent) nounwind {
entry:
  %bad0 = icmp eq ptr %texs, null
  %bad1 = icmp slt i32 %tid, 0
  %bad2 = icmp sge i32 %tid, %parent
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %ret_fb, label %go
ret_fb:
  ret %struct.Vec3f %fallback
go:
  %r = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  ret %struct.Vec3f %r
}

@g_marble_c = private unnamed_addr constant [27 x float] [
  float f0x3F147AE1, float f0x3F147AE1, float f0x3F19999A,
  float f0x3F147AE1, float f0x3F147AE1, float f0x3F19999A,
  float f0x3F147AE1, float f0x3F147AE1, float f0x3F19999A,
  float f0x3F000000, float f0x3F000000, float f0x3F000000,
  float f0x3F19999A, float f0x3F147AE1, float f0x3F147AE1,
  float f0x3F147AE1, float f0x3F147AE1, float f0x3F19999A,
  float f0x3F147AE1, float f0x3F147AE1, float f0x3F19999A,
  float f0x3E4CCCCD, float f0x3E4CCCCD, float f0x3E3851EC,
  float f0x3F000000, float f0x3F000000, float f0x3F000000
], align 4

; Map only the leaf's own 3D evaluation. Children may have been declared
; in a different coordinate system, so they still receive the render point.
define internal %struct.Vec3f @map_texture_point(ptr captures(none) %data, %struct.Vec3f %p) nounwind alwaysinline memory(argmem: read) {
entry:
  %m = getelementptr %struct.PbrtProcTexData, ptr %data, i64 0, i32 12
  %pt = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m, %struct.Vec3f %p)
  ret %struct.Vec3f %pt
}

; Triangle-filtered checker, v4 textures.cpp::Checkerboard. The two
; derivatives are screen directions, not axes of the mapped texture.
define internal float @checker_integral(float %x) nounwind memory(none) {
entry:
  %half = fmul float %x, 0.5
  %cell = call float @llvm.floor.f32(float %half)
  %frac = fsub float %half, %cell
  %y = fsub float %frac, 0.5
  %a = call float @llvm.fabs.f32(float %y)
  %two = fmul float %a, 2.0
  %width = fsub float 1.0, %two
  %d.mul = fmul float %y, %width
  %d = fadd float %half, %d.mul
  ret float %d
}

define internal float @checker_axis(float %x, float %dx, float %dy) nounwind memory(none) {
entry:
  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %bound = call float @llvm.maxnum.f32(float %ax, float %ay)
  %r = fmul float %bound, 1.5
  %lo = fsub float %x, %r
  %hi = fadd float %x, %r
  %a = call float @llvm.floor.f32(float %lo)
  %b = call float @llvm.floor.f32(float %hi)
  %same = fcmp oeq float %a, %b
  br i1 %same, label %single, label %integrate
single:
  %parity = call i32 @safe_floor_parity(float %x)
  %even = icmp eq i32 %parity, 0
  %sign = select i1 %even, float 1.0, float -1.0
  ret float %sign
integrate:
  %dhi = call float @checker_integral(float %hi)
  %dc = call float @checker_integral(float %x)
  %dlo = call float @checker_integral(float %lo)
  %twice = fmul float %dc, 2.0
  %diff = fsub float %dhi, %twice
  %sum = fadd float %diff, %dlo
  %area = fmul float %r, %r
  %bf = fdiv float %sum, %area
  ret float %bf
}

define internal float @checker_weight(ptr captures(none) %tp, ptr captures(none) %d, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint) nounwind memory(read) {
entry:
  %dim_p = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 3
  %dim = load i32, ptr %dim_p, align 4
  %is_3d = icmp eq i32 %dim, 3
  br i1 %is_3d, label %xyz, label %st
st:
  %coord = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %usp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %vsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %us = load float, ptr %usp, align 4
  %vs = load float, ptr %vsp, align 4
  %duv = extractvalue %struct.TextureDiffs %footprint, 0
  %s = extractvalue %struct.Vec2f %coord, 0
  %t = extractvalue %struct.Vec2f %coord, 1
  %ux = extractelement <4 x float> %duv, i32 0
  %vx = extractelement <4 x float> %duv, i32 1
  %uy = extractelement <4 x float> %duv, i32 2
  %vy = extractelement <4 x float> %duv, i32 3
  %sx = fmul float %ux, %us
  %sy = fmul float %uy, %us
  %tx = fmul float %vx, %vs
  %ty = fmul float %vy, %vs
  %fs = call float @checker_axis(float %s, float %sx, float %sy)
  %ft = call float @checker_axis(float %t, float %tx, float %ty)
  %fst = fmul float %fs, %ft
  %half = fmul float %fst, 0.5
  %w2 = fsub float 0.5, %half
  ret float %w2
xyz:
  %m = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 12
  %dx = extractvalue %struct.TextureDiffs %footprint, 1
  %dy = extractvalue %struct.TextureDiffs %footprint, 2
  %pt = call %struct.Vec3f @map_texture_point(ptr %d, %struct.Vec3f %p)
  %dtx = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %dx)
  %dty = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %dy)
  %x = extractvalue %struct.Vec3f %pt, 0
  %xx = extractvalue %struct.Vec3f %dtx, 0
  %xy = extractvalue %struct.Vec3f %dty, 0
  %fx = call float @checker_axis(float %x, float %xx, float %xy)
  %y = extractvalue %struct.Vec3f %pt, 1
  %yx = extractvalue %struct.Vec3f %dtx, 1
  %yy = extractvalue %struct.Vec3f %dty, 1
  %fy = call float @checker_axis(float %y, float %yx, float %yy)
  %z = extractvalue %struct.Vec3f %pt, 2
  %zx = extractvalue %struct.Vec3f %dtx, 2
  %zy = extractvalue %struct.Vec3f %dty, 2
  %fz = call float @checker_axis(float %z, float %zx, float %zy)
  %hx = fmul float 0.5, %fx
  %hxy = fmul float %hx, %fy
  %hxyz = fmul float %hxy, %fz
  %w3 = fsub float 0.5, %hxyz
  ret float %w3
}

define internal %struct.Vec3f @proc_tex_eval_rec(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx) nounwind {
entry:
  %null_t = icmp eq ptr %texs, null
  %neg_t = icmp slt i32 %tid, 0
  %bad_t = or i1 %null_t, %neg_t
  br i1 %bad_t, label %ret_zero, label %load_entry
ret_zero:
  ret %struct.Vec3f zeroinitializer
load_entry:
  %t64 = zext nneg i32 %tid to i64
  %tp = getelementptr inbounds %struct.PbrtTexture, ptr %texs, i64 %t64
  %kp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4

  %is_c = icmp eq i32 %kind, 0
  br i1 %is_c, label %ret_const, label %chk_im
ret_const:
  %vp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %cval = load %struct.Vec3f, ptr %vp, align 4
  ret %struct.Vec3f %cval

chk_im:
  %is_im = icmp eq i32 %kind, 1
  br i1 %is_im, label %do_im, label %load_proc
do_im:
  %mmp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 7
  %mm = load ptr, ptr %mmp, align 8
  %no_mm = icmp eq ptr %mm, null
  br i1 %no_mm, label %ret_const, label %lu_mm
lu_mm:
  %coords = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %tp, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint)
  %im_su = extractvalue %struct.ImageCoordinates %coords, 0
  %sv_fl = extractvalue %struct.ImageCoordinates %coords, 1
  %im_dsdx = extractvalue %struct.ImageCoordinates %coords, 2
  %im_dtdx = extractvalue %struct.ImageCoordinates %coords, 3
  %im_dsdy = extractvalue %struct.ImageCoordinates %coords, 4
  %im_dtdy = extractvalue %struct.ImageCoordinates %coords, 5
  %im_r = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float %im_su, float %sv_fl, float %im_dsdx, float %im_dtdx, float %im_dsdy, float %im_dtdy)
  ret %struct.Vec3f %im_r

load_proc:
  %exp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 8
  %d = load ptr, ptr %exp, align 8
  %no_d = icmp eq ptr %d, null
  br i1 %no_d, label %ret_const, label %chk_ptex

chk_ptex:
  %is_ptex = icmp eq i32 %kind, 12
  br i1 %is_ptex, label %do_ptex, label %dispatch

do_ptex:
  %nf_pt = call i32 @pbrt_ptex_num_faces(ptr %d)
  %has_fpt = icmp sgt i32 %nf_pt, 0
  br i1 %has_fpt, label %eval_ptex, label %ret_const
eval_ptex:
  %has_fidx = icmp sge i32 %face_idx, 0
  br i1 %has_fidx, label %ptex_use_fidx, label %ptex_from_pz
ptex_use_fidx:
  br label %ptex_mod
ptex_from_pz:
  %pz_pt = extractvalue %struct.Vec3f %p, 2
  %pzf = call float @llvm.floor.f32(float %pz_pt)
  %fid_pz = call i32 @safe_fptosi_nonneg(float %pzf)
  br label %ptex_mod
ptex_mod:
  %fid1 = phi i32 [ %face_idx, %ptex_use_fidx ], [ %fid_pz, %ptex_from_pz ]
  %fid_oob = icmp uge i32 %fid1, %nf_pt
  %fid_oob_exp = call i1 @llvm.expect.i1(i1 %fid_oob, i1 false)
  br i1 %fid_oob_exp, label %ptex_mod_slow, label %ptex_eval_go
ptex_mod_slow:
  %fid_m = urem i32 %fid1, %nf_pt
  br label %ptex_eval_go
ptex_eval_go:
  %fid = phi i32 [ %fid1, %ptex_mod ], [ %fid_m, %ptex_mod_slow ]
  %pt_uv = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %pt_su = extractvalue %struct.Vec2f %pt_uv, 0
  %pt_sv = extractvalue %struct.Vec2f %pt_uv, 1
  %fu_pt0 = call float @llvm.floor.f32(float %pt_su)
  %fv_pt0 = call float @llvm.floor.f32(float %pt_sv)
  %u_pt0 = fsub float %pt_su, %fu_pt0
  %v_pt0 = fsub float %pt_sv, %fv_pt0
  %u_pt = call float @clamp_nan(float %u_pt0, float 0.0, float 1.0)
  %v_pt = call float @clamp_nan(float %v_pt0, float 0.0, float 1.0)
  %pt_rgb = call %struct.Vec3f @pbrt_ptex_eval_rgb(ptr %d, i32 %fid, float %u_pt, float %v_pt, float 0.0, float 0.0, float 0.0, float 0.0)
  ret %struct.Vec3f %pt_rgb

dispatch:
  switch i32 %kind, label %ret_const [
    i32 2, label %do_bilerp
    i32 3, label %do_checker
    i32 4, label %do_scale
    i32 5, label %do_mix
    i32 6, label %do_fbm
    i32 7, label %do_wrinkled
    i32 8, label %do_windy
    i32 9, label %do_marble
    i32 10, label %do_dots
    i32 11, label %do_dirmix
  ]

do_bilerp:
  %bl_uv = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %bl_su = extractvalue %struct.Vec2f %bl_uv, 0
  %bl_sv = extractvalue %struct.Vec2f %bl_uv, 1
  %bfu = call float @llvm.floor.f32(float %bl_su)
  %bfv = call float @llvm.floor.f32(float %bl_sv)
  %fu0 = fsub float %bl_su, %bfu
  %fv0 = fsub float %bl_sv, %bfv
  %fu = call float @clamp_nan(float %fu0, float 0.0, float 1.0)
  %fv = call float @clamp_nan(float %fv0, float 0.0, float 1.0)
  %bl_p0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %bl_p1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %bl_p2 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 6
  %bl_p3 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 7
  %bl_c0 = load %struct.Vec3f, ptr %bl_p0, align 4
  %bl_c1 = load %struct.Vec3f, ptr %bl_p1, align 4
  %bl_c2 = load %struct.Vec3f, ptr %bl_p2, align 4
  %bl_c3 = load %struct.Vec3f, ptr %bl_p3, align 4
  %bl0 = call %struct.Vec3f @v3_lerp_t(float %fu, %struct.Vec3f %bl_c0, %struct.Vec3f %bl_c2)
  %bl1 = call %struct.Vec3f @v3_lerp_t(float %fu, %struct.Vec3f %bl_c1, %struct.Vec3f %bl_c3)
  %blr = call %struct.Vec3f @v3_lerp_t(float %fv, %struct.Vec3f %bl0, %struct.Vec3f %bl1)
  ret %struct.Vec3f %blr

do_checker:
  %cw = call float @checker_weight(ptr %tp, ptr %d, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint)
  %only_b = fcmp oeq float %cw, 1.0
  br i1 %only_b, label %chk_b, label %chk_a
chk_a:
  %ck_pa = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %ck_pc0 = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %ck_ta = load i32, ptr %ck_pa, align 4
  %ck_c0 = load %struct.Vec3f, ptr %ck_pc0, align 4
  %cr0 = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %ck_ta, %struct.Vec3f %ck_c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %only_a = fcmp oeq float %cw, 0.0
  br i1 %only_a, label %chk_single, label %chk_b
chk_single:
  ret %struct.Vec3f %cr0
chk_b:
  %ca = phi %struct.Vec3f [ zeroinitializer, %do_checker ], [ %cr0, %chk_a ]
  %ck_pb = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %ck_pc1 = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %ck_tb = load i32, ptr %ck_pb, align 4
  %ck_c1 = load %struct.Vec3f, ptr %ck_pc1, align 4
  %cr1 = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %ck_tb, %struct.Vec3f %ck_c1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %cc = call %struct.Vec3f @v3_lerp_t(float %cw, %struct.Vec3f %ca, %struct.Vec3f %cr1)
  ret %struct.Vec3f %cc

do_scale:
  %sc_p0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %sc_p1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %sc_p4 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %sc_p5 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %sc_ta = load i32, ptr %sc_p0, align 4
  %sc_tb = load i32, ptr %sc_p1, align 4
  %sc_c0 = load %struct.Vec3f, ptr %sc_p4, align 4
  %sc_c1 = load %struct.Vec3f, ptr %sc_p5, align 4
  %sa = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %sc_ta, %struct.Vec3f %sc_c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %sb = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %sc_tb, %struct.Vec3f %sc_c1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %sr = call %struct.Vec3f @v3_mul(%struct.Vec3f %sa, %struct.Vec3f %sb)
  ret %struct.Vec3f %sr

do_mix:
  %mx_p0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %mx_p1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %mx_p2 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 2
  %mx_p4 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %mx_p5 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %mx_p8 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %mx_ta = load i32, ptr %mx_p0, align 4
  %mx_tb = load i32, ptr %mx_p1, align 4
  %mx_tc = load i32, ptr %mx_p2, align 4
  %mx_c0 = load %struct.Vec3f, ptr %mx_p4, align 4
  %mx_c1 = load %struct.Vec3f, ptr %mx_p5, align 4
  %mx_f0 = load float, ptr %mx_p8, align 4
  %ma = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %mx_ta, %struct.Vec3f %mx_c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %mb = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %mx_tb, %struct.Vec3f %mx_c1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %amt0 = call float @eval_child_float(ptr %texs, i32 %mx_tc, float %mx_f0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid, ptr null)
  %amt = call float @clamp_nan(float %amt0, float 0.0, float 1.0)
  %mr = call %struct.Vec3f @v3_lerp_t(float %amt, %struct.Vec3f %ma, %struct.Vec3f %mb)
  ret %struct.Vec3f %mr

do_fbm:
  %mapped_do_fbm = call %struct.Vec3f @map_texture_point(ptr %d, %struct.Vec3f %p)
  %fb_p3 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 3
  %fb_p8 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %fb_i3 = load i32, ptr %fb_p3, align 4
  %fb_f0 = load float, ptr %fb_p8, align 4
  %fv_r = call float @proc_fractal(ptr %d, %struct.TextureDiffs %footprint, float 1.0, %struct.Vec3f %mapped_do_fbm, i32 %fb_i3, float %fb_f0, i1 false)
  %fr_v = call %struct.Vec3f @pbrt_vec3_make(float %fv_r, float %fv_r, float %fv_r)
  ret %struct.Vec3f %fr_v

do_wrinkled:
  %mapped_do_wrinkled = call %struct.Vec3f @map_texture_point(ptr %d, %struct.Vec3f %p)
  %wr_p3 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 3
  %wr_p8 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %wr_i3 = load i32, ptr %wr_p3, align 4
  %wr_f0 = load float, ptr %wr_p8, align 4
  %wv_r = call float @proc_fractal(ptr %d, %struct.TextureDiffs %footprint, float 1.0, %struct.Vec3f %mapped_do_wrinkled, i32 %wr_i3, float %wr_f0, i1 true)
  %wr_v = call %struct.Vec3f @pbrt_vec3_make(float %wv_r, float %wv_r, float %wv_r)
  ret %struct.Vec3f %wr_v

do_windy:
  %mapped_do_windy = call %struct.Vec3f @map_texture_point(ptr %d, %struct.Vec3f %p)
  %ps_w = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %mapped_do_windy, float f0x3DCCCCCD) ; 0.1
  %wstr0 = call float @proc_fractal(ptr %d, %struct.TextureDiffs %footprint, float f0x3DCCCCCD, %struct.Vec3f %ps_w, i32 3, float 0.5, i1 false)
  %wstr = call float @llvm.fabs.f32(float %wstr0)
  %wh = call float @proc_fractal(ptr %d, %struct.TextureDiffs %footprint, float 1.0, %struct.Vec3f %mapped_do_windy, i32 6, float 0.5, i1 false)
  %wv = fmul float %wstr, %wh
  %w_res = call %struct.Vec3f @pbrt_vec3_make(float %wv, float %wv, float %wv)
  ret %struct.Vec3f %w_res

do_marble:
  %mapped_do_marble = call %struct.Vec3f @map_texture_point(ptr %d, %struct.Vec3f %p)
  %mb_p3 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 3
  %mb_p8 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %mb_p9 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 9
  %mb_p10 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 10
  %mb_i3 = load i32, ptr %mb_p3, align 4
  %mb_f0 = load float, ptr %mb_p8, align 4
  %mb_f1 = load float, ptr %mb_p9, align 4
  %mb_f2 = load float, ptr %mb_p10, align 4
  %pm = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %mapped_do_marble, float %mb_f1)
  %fm = call float @proc_fractal(ptr %d, %struct.TextureDiffs %footprint, float %mb_f1, %struct.Vec3f %pm, i32 %mb_i3, float %mb_f0, i1 false)
  %py_m = extractvalue %struct.Vec3f %pm, 1
  %m_arg.mul = fmul float %mb_f2, %fm
  %m_arg = fadd float %py_m, %m_arg.mul
  %sm = call float @pbrt_cpu_sinf(float %m_arg)
  %t0_m = fadd float 1.0, %sm
  %t_m = fmul float 0.5, %t0_m
  ; Piecewise-linear palette lookup over 9 marble stops (indices 0..8)
  %ts0 = fmul float %t_m, 8.0
  %ts = call float @clamp_nan(float %ts0, float 0.0, float 8.0)
  %tf0 = call float @llvm.floor.f32(float %ts)
  %tf = call float @clamp_nan(float %tf0, float 0.0, float 7.0)
  %ti = fptosi float %tf to i32
  %tif = sitofp i32 %ti to float
  %frac0 = fsub float %ts, %tif
  %frac = call float @clamp_nan(float %frac0, float 0.0, float 1.0)
  %ti_n = add nuw nsw i32 %ti, 1
  %o0 = mul nuw nsw i32 %ti, 3
  %o1 = mul nuw nsw i32 %ti_n, 3
  %o0_64 = zext nneg i32 %o0 to i64
  %o1_64 = zext nneg i32 %o1 to i64
  %a0p = getelementptr inbounds [27 x float], ptr @g_marble_c, i64 0, i64 %o0_64
  %a1p = getelementptr inbounds float, ptr %a0p, i64 1
  %a2p = getelementptr inbounds float, ptr %a0p, i64 2
  %b0p = getelementptr inbounds [27 x float], ptr @g_marble_c, i64 0, i64 %o1_64
  %b1p = getelementptr inbounds float, ptr %b0p, i64 1
  %b2p = getelementptr inbounds float, ptr %b0p, i64 2
  %ar = load float, ptr %a0p, align 4
  %ag = load float, ptr %a1p, align 4
  %ab = load float, ptr %a2p, align 4
  %br_v = load float, ptr %b0p, align 4
  %bg = load float, ptr %b1p, align 4
  %bb = load float, ptr %b2p, align 4
  %mr_r = call float @pbrt_lerp(float %frac, float %ar, float %br_v)
  %mg_r = call float @pbrt_lerp(float %frac, float %ag, float %bg)
  %mb_r = call float @pbrt_lerp(float %frac, float %ab, float %bb)
  %m_res = call %struct.Vec3f @pbrt_vec3_make(float %mr_r, float %mg_r, float %mb_r)
  ret %struct.Vec3f %m_res

do_dots:
  %dt_uv = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %dt_su = extractvalue %struct.Vec2f %dt_uv, 0
  %dt_sv = extractvalue %struct.Vec2f %dt_uv, 1
  %duf = call float @llvm.floor.f32(float %dt_su)
  %dvf = call float @llvm.floor.f32(float %dt_sv)
  %cell_u = fadd float %duf, 0.5
  %cell_v = fadd float %dvf, 0.5
  %n_has = call float @pbrt_perlin_noise3(float %cell_u, float %cell_v, float 0.5)
  %has_dot = fcmp ogt float %n_has, 0.0
  br i1 %has_dot, label %dots_rad, label %dots_out
dots_rad:
  %dx_d = fsub float %dt_su, %cell_u
  %dy_d = fsub float %dt_sv, %cell_v
  %dx2 = fmul float %dx_d, %dx_d
  %r2_d.mul = fmul float %dy_d, %dy_d
  %r2_d = fadd float %dx2, %r2_d.mul
  %in_dot = fcmp olt float %r2_d, 0.125
  br i1 %in_dot, label %dots_in, label %dots_out
dots_in:
  %di_p0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %di_p4 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %di_ta = load i32, ptr %di_p0, align 4
  %di_c0 = load %struct.Vec3f, ptr %di_p4, align 4
  %di_r = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %di_ta, %struct.Vec3f %di_c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  ret %struct.Vec3f %di_r
dots_out:
  %do_p1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %do_p5 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %do_tb = load i32, ptr %do_p1, align 4
  %do_c1 = load %struct.Vec3f, ptr %do_p5, align 4
  %do_r = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %do_tb, %struct.Vec3f %do_c1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  ret %struct.Vec3f %do_r

do_dirmix:
  %dm_p0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %dm_p1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %dm_p4 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %dm_p5 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %dm_p6 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 6
  %dm_ta = load i32, ptr %dm_p0, align 4
  %dm_tb = load i32, ptr %dm_p1, align 4
  %dm_c0 = load %struct.Vec3f, ptr %dm_p4, align 4
  %dm_c1 = load %struct.Vec3f, ptr %dm_p5, align 4
  %dm_c2 = load %struct.Vec3f, ptr %dm_p6, align 4
  %d_dot = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %dm_c2)
  %d_abs = call float @llvm.fabs.f32(float %d_dot)
  %d_cl = call float @clamp_nan(float %d_abs, float 0.0, float 1.0)
  %da_r = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %dm_ta, %struct.Vec3f %dm_c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %db_r = call %struct.Vec3f @eval_child_rgb(ptr %texs, i32 %dm_tb, %struct.Vec3f %dm_c1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %dm_r = call %struct.Vec3f @v3_lerp_t(float %d_cl, %struct.Vec3f %db_r, %struct.Vec3f %da_r)
  ret %struct.Vec3f %dm_r
}

declare ptr @pbrt_rgb_source_space(ptr captures(none)) nounwind memory(argmem: read)
declare <4 x float> @pbrt_albedo_in_space(ptr captures(none), %struct.Vec3f, <4 x float>) nounwind memory(read)

; RGB-to-spectrum reconstruction is nonlinear. Resolve a child's own source
; color space before interpolation, including nested checker/mix/scale DAGs.
define internal <4 x float> @child_albedo(ptr %texs, i32 %parent, i32 %id, ptr %space, %struct.Vec3f %fallback, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams) nounwind {
entry:
  %valid = icmp ult i32 %id, %parent
  br i1 %valid, label %child, label %literal
literal:
  %color = call <4 x float> @pbrt_albedo_in_space(ptr %space, %struct.Vec3f %fallback, <4 x float> %lams)
  ret <4 x float> %color
child:
  %slot = getelementptr %struct.PbrtTexture, ptr %texs, i32 %id, i32 9
  %cs = call ptr @pbrt_rgb_source_space(ptr %slot)
  %r = call <4 x float> @pbrt_texture_albedo(ptr %texs, i32 %id, ptr %cs, %struct.Vec3f %fallback, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_texture_albedo(ptr %texs, i32 %tid, ptr %space, %struct.Vec3f %fallback, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams) nounwind {
entry:
  %have = icmp ne ptr %texs, null
  %valid = icmp sge i32 %tid, 0
  %lookup = and i1 %have, %valid
  br i1 %lookup, label %classify, label %convert
classify:
  %tp = getelementptr %struct.PbrtTexture, ptr %texs, i32 %tid
  %kind = load i32, ptr %tp, align 4
  %rel = sub i32 %kind, 3
  %composite = icmp ule i32 %rel, 2
  br i1 %composite, label %check, label %leaf
check:
  %slot = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 8
  %d = load ptr, ptr %slot, align 8
  %ok = icmp ne ptr %d, null
  br i1 %ok, label %inputs, label %leaf
leaf:
  %rgb = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  br label %convert
convert:
  %color = phi %struct.Vec3f [ %rgb, %leaf ], [ %fallback, %entry ]
  %spec = call <4 x float> @pbrt_albedo_in_space(ptr %space, %struct.Vec3f %color, <4 x float> %lams)
  ret <4 x float> %spec
inputs:
  %bp = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %ap0 = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %bp0 = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %a = load i32, ptr %d, align 4
  %b = load i32, ptr %bp, align 4
  %a0 = load %struct.Vec3f, ptr %ap0, align 4
  %b0 = load %struct.Vec3f, ptr %bp0, align 4
  switch i32 %kind, label %checker [ i32 4, label %scale i32 5, label %mix ]
scale:
  %factor = extractvalue %struct.Vec3f %b0, 0
  %k = call float @eval_child_float(ptr %texs, i32 %b, float %factor, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid, ptr null)
  %black = fcmp oeq float %k, 0.0
  br i1 %black, label %zero, label %check_image
check_image:
  ; The parser represents the multiplier on an imagemap as a Scale node.
  ; SpectrumScaledTexture::Create also folds a separate constant into the
  ; image. Both apply it to RGB before clamping and spectral conversion.
  %has_child = icmp ult i32 %a, %tid
  br i1 %has_child, label %check_kind, label %mul
check_kind:
  %child_ptr = getelementptr %struct.PbrtTexture, ptr %texs, i32 %a
  %child_kind = load i32, ptr %child_ptr, align 4
  %is_image = icmp eq i32 %child_kind, 1
  br i1 %is_image, label %check_factor, label %mul
check_factor:
  %has_factor = icmp ult i32 %b, %tid
  br i1 %has_factor, label %factor_kind, label %scale_rgb
factor_kind:
  %factor_ptr = getelementptr %struct.PbrtTexture, ptr %texs, i32 %b
  %factor_type = load i32, ptr %factor_ptr, align 4
  %constant = icmp eq i32 %factor_type, 0
  br i1 %constant, label %scale_rgb, label %mul
scale_rgb:
  %image_slot = getelementptr %struct.PbrtTexture, ptr %child_ptr, i64 0, i32 9
  %image_space = call ptr @pbrt_rgb_source_space(ptr %image_slot)
  %raw = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %a, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  %scaled_rgb = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %raw, float %k)
  %image_spec = call <4 x float> @pbrt_albedo_in_space(ptr %image_space, %struct.Vec3f %scaled_rgb, <4 x float> %lams)
  ret <4 x float> %image_spec
zero:
  ret <4 x float> zeroinitializer
mul:
  %base = call <4 x float> @child_albedo(ptr %texs, i32 %tid, i32 %a, ptr %space, %struct.Vec3f %a0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams)
  %k0 = insertelement <4 x float> poison, float %k, i32 0
  %k4 = shufflevector <4 x float> %k0, <4 x float> poison, <4 x i32> zeroinitializer
  %scaled = fmul <4 x float> %k4, %base
  ret <4 x float> %scaled
mix:
  %cp = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 2
  %cp0 = getelementptr %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %c = load i32, ptr %cp, align 4
  %c0 = load float, ptr %cp0, align 4
  %amount = call float @eval_child_float(ptr %texs, i32 %c, float %c0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid, ptr null)
  br label %blend
checker:
  %weight = call float @checker_weight(ptr %tp, ptr %d, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint)
  br label %blend
blend:
  %w = phi float [ %weight, %checker ], [ %amount, %mix ]
  %right = fcmp oeq float %w, 1.0
  br i1 %right, label %take_b, label %take_a
take_a:
  %ca = call <4 x float> @child_albedo(ptr %texs, i32 %tid, i32 %a, ptr %space, %struct.Vec3f %a0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams)
  %left = fcmp oeq float %w, 0.0
  br i1 %left, label %just_a, label %take_b
just_a:
  ret <4 x float> %ca
take_b:
  %first = phi <4 x float> [ zeroinitializer, %blend ], [ %ca, %take_a ]
  %cb = call <4 x float> @child_albedo(ptr %texs, i32 %tid, i32 %b, ptr %space, %struct.Vec3f %b0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, <4 x float> %lams)
  %w0 = insertelement <4 x float> poison, float %w, i32 0
  %w4 = shufflevector <4 x float> %w0, <4 x float> poison, <4 x i32> zeroinitializer
  %inv = fsub <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %w4
  %x = fmul <4 x float> %inv, %first
  %y = fmul <4 x float> %w4, %cb
  %result = fadd <4 x float> %x, %y
  ret <4 x float> %result
}

define dso_local %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx) nounwind {
entry:
  %r = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_proc_tex_eval_rgb_face(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, i32 %face_idx) nounwind {
entry:
  %r = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 %face_idx)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv) nounwind {
entry:
  %r = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 -1)
  ret %struct.Vec3f %r
}

; Scalar textures follow the same parent-ID rule as spectrum textures.
define internal float @eval_child_float(ptr captures(none) %texs, i32 %tid, float %fallback, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %parent) nounwind {
entry:
  %bad0 = icmp eq ptr %texs, null
  %bad1 = icmp slt i32 %tid, 0
  %bad2 = icmp sge i32 %tid, %parent
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %ret_fb, label %go
ret_fb:
  ret float %fallback
go:
  %r = call float @proc_tex_eval_float_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  ret float %r
}

define internal float @proc_tex_eval_float_rec(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx) nounwind {
entry:
  %null_t = icmp eq ptr %texs, null
  %neg_t = icmp slt i32 %tid, 0
  %bad_t = or i1 %null_t, %neg_t
  br i1 %bad_t, label %ret_zero, label %load_entry
ret_zero:
  ret float 0.0
load_entry:
  %t64 = zext nneg i32 %tid to i64
  %tp = getelementptr inbounds %struct.PbrtTexture, ptr %texs, i64 %t64
  %kp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %vp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %mmp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 7
  %exp = getelementptr inbounds %struct.PbrtTexture, ptr %tp, i64 0, i32 8

  %kind = load i32, ptr %kp, align 4
  %is_c = icmp eq i32 %kind, 0
  br i1 %is_c, label %ret_const, label %chk_im
ret_const:
  %cval = load %struct.Vec3f, ptr %vp, align 4
  %cavg = call float @v3_avg(%struct.Vec3f %cval)
  ret float %cavg

chk_im:
  %is_im = icmp eq i32 %kind, 1
  br i1 %is_im, label %do_im, label %chk_ptex
do_im:
  %mm = load ptr, ptr %mmp, align 8
  %no_mm = icmp eq ptr %mm, null
  br i1 %no_mm, label %ret_const, label %lu_mm
lu_mm:
  %coords = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %tp, %struct.Vec3f %p, %struct.Vec2f %uv, %struct.TextureDiffs %footprint)
  %su = extractvalue %struct.ImageCoordinates %coords, 0
  %sv_fl = extractvalue %struct.ImageCoordinates %coords, 1
  %im_dsdx = extractvalue %struct.ImageCoordinates %coords, 2
  %im_dtdx = extractvalue %struct.ImageCoordinates %coords, 3
  %im_dsdy = extractvalue %struct.ImageCoordinates %coords, 4
  %im_dtdy = extractvalue %struct.ImageCoordinates %coords, 5
  %im_f = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float %su, float %sv_fl, float %im_dsdx, float %im_dtdx, float %im_dsdy, float %im_dtdy)
  ret float %im_f

chk_ptex:
  %is_ptex = icmp eq i32 %kind, 12
  br i1 %is_ptex, label %do_ptex_f, label %chk_sm

do_ptex_f:
  %d_pt = load ptr, ptr %exp, align 8
  %no_dpt = icmp eq ptr %d_pt, null
  br i1 %no_dpt, label %ret_const, label %ptex_f_nf
ptex_f_nf:
  %nf_pt = call i32 @pbrt_ptex_num_faces(ptr %d_pt)
  %has_fpt = icmp sgt i32 %nf_pt, 0
  br i1 %has_fpt, label %ptex_f_idx, label %ret_const
ptex_f_idx:
  %has_fidx = icmp sge i32 %face_idx, 0
  br i1 %has_fidx, label %ptex_f_use, label %ptex_f_pz
ptex_f_use:
  br label %ptex_f_mod
ptex_f_pz:
  %pz_pt = extractvalue %struct.Vec3f %p, 2
  %pzf = call float @llvm.floor.f32(float %pz_pt)
  %fid_pz = call i32 @safe_fptosi_nonneg(float %pzf)
  br label %ptex_f_mod
ptex_f_mod:
  %fid1 = phi i32 [ %face_idx, %ptex_f_use ], [ %fid_pz, %ptex_f_pz ]
  %fid_oob = icmp uge i32 %fid1, %nf_pt
  %fid_oob_exp = call i1 @llvm.expect.i1(i1 %fid_oob, i1 false)
  br i1 %fid_oob_exp, label %ptex_f_mod_slow, label %ptex_f_go
ptex_f_mod_slow:
  %fid_m = urem i32 %fid1, %nf_pt
  br label %ptex_f_go
ptex_f_go:
  %fid = phi i32 [ %fid1, %ptex_f_mod ], [ %fid_m, %ptex_f_mod_slow ]
  %pt_uv = call %struct.Vec2f @eval_scaled_uv(ptr %tp, %struct.Vec2f %uv)
  %pt_su = extractvalue %struct.Vec2f %pt_uv, 0
  %pt_sv = extractvalue %struct.Vec2f %pt_uv, 1
  %fu_pt0 = call float @llvm.floor.f32(float %pt_su)
  %fv_pt0 = call float @llvm.floor.f32(float %pt_sv)
  %u_pt0 = fsub float %pt_su, %fu_pt0
  %v_pt0 = fsub float %pt_sv, %fv_pt0
  %u_pt = call float @clamp_nan(float %u_pt0, float 0.0, float 1.0)
  %v_pt = call float @clamp_nan(float %v_pt0, float 0.0, float 1.0)
  %pt_f = call float @pbrt_ptex_eval_scalar(ptr %d_pt, i32 %fid, float %u_pt, float %v_pt, float 0.0, float 0.0, float 0.0, float 0.0)
  ret float %pt_f

chk_sm:
  %is_sc = icmp eq i32 %kind, 4
  %is_mx = icmp eq i32 %kind, 5
  %is_sm = or i1 %is_sc, %is_mx
  br i1 %is_sm, label %load_sm, label %do_other

load_sm:
  %d = load ptr, ptr %exp, align 8
  %no_d = icmp eq ptr %d, null
  br i1 %no_d, label %ret_const, label %eval_sm
eval_sm:
  %df0 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 0
  %df1 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 1
  %df4 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 4
  %df5 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 5
  %ta = load i32, ptr %df0, align 4
  %tb = load i32, ptr %df1, align 4
  %c0 = load %struct.Vec3f, ptr %df4, align 4
  %c1 = load %struct.Vec3f, ptr %df5, align 4
  %fb0 = extractvalue %struct.Vec3f %c0, 0
  %fb1 = extractvalue %struct.Vec3f %c1, 0
  %t0 = call float @eval_child_float(ptr %texs, i32 %ta, float %fb0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %t1 = call float @eval_child_float(ptr %texs, i32 %tb, float %fb1, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  br i1 %is_sc, label %do_scale, label %do_mix
do_scale:
  %sr = fmul float %t0, %t1
  ret float %sr
do_mix:
  %df2 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 2
  %df8 = getelementptr inbounds %struct.PbrtProcTexData, ptr %d, i64 0, i32 8
  %tc = load i32, ptr %df2, align 4
  %p0 = load float, ptr %df8, align 4
  %amt0 = call float @eval_child_float(ptr %texs, i32 %tc, float %p0, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx, i32 %tid)
  %amt = call float @clamp_nan(float %amt0, float 0.0, float 1.0)
  %mr = call float @pbrt_lerp(float %amt, float %t0, float %t1)
  ret float %mr

do_other:
  %rgb = call %struct.Vec3f @proc_tex_eval_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  %oavg = call float @v3_avg(%struct.Vec3f %rgb)
  ret float %oavg
}

define dso_local float @pbrt_proc_tex_eval_float_diff(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx) nounwind {
entry:
  %r = call float @proc_tex_eval_float_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, i32 %face_idx)
  ret float %r
}

define dso_local float @pbrt_proc_tex_eval_float_face(ptr captures(none) %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, i32 %face_idx) nounwind {
entry:
  %r = call float @proc_tex_eval_float_rec(ptr %texs, i32 %tid, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 %face_idx)
  ret float %r
}
