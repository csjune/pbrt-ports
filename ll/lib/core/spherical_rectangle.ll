; Bilinear emitters. Based on pbrt-v4 BilinearPatch::{IsRectangle,Sample,PDF}
; and util/sampling.cpp. Corner storage is 00,01,10,11; the bilinear density
; takes weights in the distinct order 00,10,01,11.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }

%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 0..3: p00, p01, p10, p11
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 4..7: n00, n01, n10, n11
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, ; 8..11: uv00, uv01, uv10, uv11
  i32, i32, ptr                                               ; 12: has_n, 13: has_uv, 14: borrowed sampling distribution
}

declare i32 @pbrt_quadratic(float, float, float, ptr captures(none), ptr captures(none))
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) nounwind memory(none)
declare float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f, ptr captures(none)) nounwind memory(read)
declare %struct.Vec2f @pbrt_pc2d_sample(ptr, %struct.Vec2f, ptr) nounwind
declare float @pbrt_pc2d_pdf(ptr, %struct.Vec2f) nounwind memory(read)
declare float @pbrt_bilinear_pdf(%struct.Vec2f, ptr captures(none)) nounwind memory(read)
declare float @pbrt_clampf(float, float, float) nounwind memory(none)
declare { float, float } @pbrt_sincos(float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare float @pbrt_cpu_atan2f(float, float) nounwind memory(none)
declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)

declare float @llvm.copysign.f32(float, float)
declare float @llvm.sqrt.f32(float)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) nounwind memory(none)

define internal float @dist2(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b)
  %q = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  ret float %q
}

define dso_local i1 @pbrt_patch_rectangular(%struct.Vec3f %p00, %struct.Vec3f %p01, %struct.Vec3f %p10, %struct.Vec3f %p11) nounwind memory(none) {
entry:
  %d0 = call float @dist2(%struct.Vec3f %p00, %struct.Vec3f %p01)
  %side0 = fcmp ogt float %d0, 0.0
  %d1 = call float @dist2(%struct.Vec3f %p01, %struct.Vec3f %p11)
  %side1 = fcmp ogt float %d1, 0.0
  %sides1 = and i1 %side0, %side1
  %d2 = call float @dist2(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %side2 = fcmp ogt float %d2, 0.0
  %sides2 = and i1 %sides1, %side2
  %d3 = call float @dist2(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %side3 = fcmp ogt float %d3, 0.0
  %sides3 = and i1 %sides2, %side3
  br i1 %sides3, label %plane, label %no
plane:
  %du = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %du, %struct.Vec3f %dv)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cross)
  %edge = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p00)
  %diag = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %edge)
  %deviation = call float @pbrt_abs_dot_normal(%struct.Vec3f %diag, %struct.Vec3f %n)
  %flat = fcmp ole float %deviation, f0x3727C5AC
  br i1 %flat, label %circle, label %no
circle:
  %s0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p00, %struct.Vec3f %p01)
  %s1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %s0, %struct.Vec3f %p10)
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %s1, %struct.Vec3f %p11)
  %center = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum, float 2.5e-1)
  %r0 = call float @dist2(%struct.Vec3f %p00, %struct.Vec3f %center)
  %r1 = call float @dist2(%struct.Vec3f %p01, %struct.Vec3f %center)
  %delta1 = fsub float %r1, %r0
  %abs1 = call float @llvm.fabs.f32(float %delta1)
  %rel1 = fdiv float %abs1, %r0
  %same1 = fcmp ole float %rel1, f0x38D1B717
  %r2 = call float @dist2(%struct.Vec3f %p10, %struct.Vec3f %center)
  %delta2 = fsub float %r2, %r0
  %abs2 = call float @llvm.fabs.f32(float %delta2)
  %rel2 = fdiv float %abs2, %r0
  %same2 = fcmp ole float %rel2, f0x38D1B717
  %pair2 = and i1 %same1, %same2
  %r3 = call float @dist2(%struct.Vec3f %p11, %struct.Vec3f %center)
  %delta3 = fsub float %r3, %r0
  %abs3 = call float @llvm.fabs.f32(float %delta3)
  %rel3 = fdiv float %abs3, %r0
  %same3 = fcmp ole float %rel3, f0x38D1B717
  %pair3 = and i1 %pair2, %same3
  ret i1 %pair3
no:
  ret i1 false
}

; Return true if the area sampler needs a non-uniform parameter-space PDF.
define internal i1 @patch_weights(ptr captures(none) %data, ptr captures(none) %w) nounwind memory(argmem: readwrite) {
entry:
  %p00 = load %struct.Vec3f, ptr %data, align 4
  %f01 = getelementptr %struct.Vec3f, ptr %data, i64 1
  %p01 = load %struct.Vec3f, ptr %f01, align 4
  %f10 = getelementptr %struct.Vec3f, ptr %data, i64 2
  %p10 = load %struct.Vec3f, ptr %f10, align 4
  %f11 = getelementptr %struct.Vec3f, ptr %data, i64 3
  %p11 = load %struct.Vec3f, ptr %f11, align 4
  %rect = call i1 @pbrt_patch_rectangular(%struct.Vec3f %p00, %struct.Vec3f %p01, %struct.Vec3f %p10, %struct.Vec3f %p11)
  br i1 %rect, label %uniform, label %warp
uniform:
  ret i1 false
warp:
  %a = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %b = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %c = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %n0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b)
  %jac0 = call float @pbrt_vec3_len(%struct.Vec3f %n0)
  %w0 = getelementptr float, ptr %w, i64 0
  store float %jac0, ptr %w0, align 4
  %n1 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %c)
  %jac1 = call float @pbrt_vec3_len(%struct.Vec3f %n1)
  %w1 = getelementptr float, ptr %w, i64 1
  store float %jac1, ptr %w1, align 4
  %n2 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %b, %struct.Vec3f %d)
  %jac2 = call float @pbrt_vec3_len(%struct.Vec3f %n2)
  %w2 = getelementptr float, ptr %w, i64 2
  store float %jac2, ptr %w2, align 4
  %n3 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %c, %struct.Vec3f %d)
  %jac3 = call float @pbrt_vec3_len(%struct.Vec3f %n3)
  %w3 = getelementptr float, ptr %w, i64 3
  store float %jac3, ptr %w3, align 4
  ret i1 true
}

define dso_local { %struct.Vec2f, float } @pbrt_patch_area_uv(ptr captures(none) %data, %struct.Vec2f %u) nounwind memory(read) {
entry:
  %weights = alloca [4 x float], align 4
  %dist_addr = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 14
  %dist = load ptr, ptr %dist_addr, align 8
  %mapped = icmp ne ptr %dist, null
  br i1 %mapped, label %image, label %corners
image:
  %image_uv = call %struct.Vec2f @pbrt_pc2d_sample(ptr %dist, %struct.Vec2f %u, ptr %weights)
  %image_pdf = load float, ptr %weights, align 4
  br label %done
corners:
  %warp = call i1 @patch_weights(ptr %data, ptr %weights)
  br i1 %warp, label %sample, label %uniform
sample:
  %uv = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u, ptr %weights)
  %pdf = call float @pbrt_bilinear_pdf(%struct.Vec2f %uv, ptr %weights)
  br label %done
uniform:
  br label %done
done:
  %coords = phi %struct.Vec2f [ %u, %uniform ], [ %uv, %sample ], [ %image_uv, %image ]
  %density = phi float [ 1.0, %uniform ], [ %pdf, %sample ], [ %image_pdf, %image ]
  %r0 = insertvalue { %struct.Vec2f, float } poison, %struct.Vec2f %coords, 0
  %r = insertvalue { %struct.Vec2f, float } %r0, float %density, 1
  ret { %struct.Vec2f, float } %r
}

; Convert texture coordinates back to the patch parameters. In the linear
; case use the second axis when the first denominator nearly vanishes.
define internal %struct.Vec2f @patch_parameters(ptr captures(none) %data, %struct.Vec2f %st) nounwind memory(read) {
entry:
  %lo = alloca float, align 4
  %hi = alloca float, align 4
  %flag = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 13
  %set = load i32, ptr %flag, align 4
  %custom = icmp ne i32 %set, 0
  br i1 %custom, label %invert, label %identity
identity:
  ret %struct.Vec2f %st
invert:
  %a_p = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 8
  %a = load %struct.Vec2f, ptr %a_p, align 4
  %b_p = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 10
  %b = load %struct.Vec2f, ptr %b_p, align 4
  %c_p = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 11
  %c = load %struct.Vec2f, ptr %c_p, align 4
  %d_p = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 9
  %d = load %struct.Vec2f, ptr %d_p, align 4
  %ax = extractvalue %struct.Vec2f %a, 0
  %bx = extractvalue %struct.Vec2f %b, 0
  %cx = extractvalue %struct.Vec2f %c, 0
  %dx = extractvalue %struct.Vec2f %d, 0
  %stx = extractvalue %struct.Vec2f %st, 0
  %ex = fsub float %bx, %ax
  %fx = fsub float %dx, %ax
  %abx = fsub float %ax, %bx
  %cdx = fsub float %cx, %dx
  %gx = fadd float %abx, %cdx
  %hx = fsub float %stx, %ax
  %ay = extractvalue %struct.Vec2f %a, 1
  %by = extractvalue %struct.Vec2f %b, 1
  %cy = extractvalue %struct.Vec2f %c, 1
  %dy = extractvalue %struct.Vec2f %d, 1
  %sty = extractvalue %struct.Vec2f %st, 1
  %ey = fsub float %by, %ay
  %fy = fsub float %dy, %ay
  %aby = fsub float %ay, %by
  %cdy = fsub float %cy, %dy
  %gy = fadd float %aby, %cdy
  %hy = fsub float %sty, %ay
  %k2 = call float @pbrt_diff_of_products(float %gx, float %fy, float %gy, float %fx)
  %ef = call float @pbrt_diff_of_products(float %ex, float %fy, float %ey, float %fx)
  %hg = call float @pbrt_diff_of_products(float %hx, float %gy, float %hy, float %gx)
  %k1 = fadd float %ef, %hg
  %k0 = call float @pbrt_diff_of_products(float %hx, float %ey, float %hy, float %ex)
  %abs2 = call float @llvm.fabs.f32(float %k2)
  %flat = fcmp olt float %abs2, f0x3A83126F
  br i1 %flat, label %linear, label %quadratic
linear:
  %ex1 = fmul float %ex, %k1
  %gx0 = fmul float %gx, %k0
  %xden = fsub float %ex1, %gx0
  %adx = call float @llvm.fabs.f32(float %xden)
  %vertical = fcmp olt float %adx, f0x3727C5AC
  %e = select i1 %vertical, float %ey, float %ex
  %f = select i1 %vertical, float %fy, float %fx
  %g = select i1 %vertical, float %gy, float %gx
  %h = select i1 %vertical, float %hy, float %hx
  %e1 = fmul float %e, %k1
  %g0 = fmul float %g, %k0
  %den = fsub float %e1, %g0
  %nz = fcmp one float %den, 0.0
  %k1nz = fcmp one float %k1, 0.0
  %ok = and i1 %nz, %k1nz
  br i1 %ok, label %solve, label %invalid
solve:
  %h1 = fmul float %h, %k1
  %f0 = fmul float %f, %k0
  %num = fadd float %h1, %f0
  %ul = fdiv float %num, %den
  %mk0 = fneg float %k0
  %vl = fdiv float %mk0, %k1
  br label %done
quadratic:
  %count = call i32 @pbrt_quadratic(float %k2, float %k1, float %k0, ptr %lo, ptr %hi)
  %roots = icmp ne i32 %count, 0
  br i1 %roots, label %first, label %invalid
first:
  %v0 = load float, ptr %lo, align 4
  %fx0 = fmul float %fx, %v0
  %nx0 = fsub float %hx, %fx0
  %gv0 = fmul float %gx, %v0
  %dx0 = fadd float %ex, %gv0
  %u0 = fdiv float %nx0, %dx0
  %umin = fcmp oge float %u0, 0.0
  %umax = fcmp ole float %u0, 1.0
  %vmin = fcmp oge float %v0, 0.0
  %vmax = fcmp ole float %v0, 1.0
  %uok = and i1 %umin, %umax
  %vok = and i1 %vmin, %vmax
  %inside = and i1 %uok, %vok
  br i1 %inside, label %done, label %second
second:
  %v1 = load float, ptr %hi, align 4
  %fx1 = fmul float %fx, %v1
  %nx1 = fsub float %hx, %fx1
  %gv1 = fmul float %gx, %v1
  %dx1 = fadd float %ex, %gv1
  %u1 = fdiv float %nx1, %dx1
  br label %done
invalid:
  ret %struct.Vec2f zeroinitializer
done:
  %u = phi float [ %ul, %solve ], [ %u0, %first ], [ %u1, %second ]
  %v = phi float [ %vl, %solve ], [ %v0, %first ], [ %v1, %second ]
  %s = insertvalue %struct.Vec2f poison, float %u, 0
  %uv = insertvalue %struct.Vec2f %s, float %v, 1
  ret %struct.Vec2f %uv
}

define internal %struct.Vec3f @patch_lerp(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %left = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %a, float %omt)
  %right = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %b, float %t)
  %p = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %left, %struct.Vec3f %right)
  ret %struct.Vec3f %p
}

; Evaluate the same density as Sample at the interaction's stored UV.
define dso_local float @pbrt_patch_area_pdf(ptr captures(none) %data, %struct.Vec2f %st) nounwind memory(read) {
entry:
  %weights = alloca [4 x float], align 4
  %uv = call %struct.Vec2f @patch_parameters(ptr %data, %struct.Vec2f %st)
  %dist_addr = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 14
  %dist = load ptr, ptr %dist_addr, align 8
  %mapped = icmp ne ptr %dist, null
  br i1 %mapped, label %image, label %corners
image:
  %image_pdf = call float @pbrt_pc2d_pdf(ptr %dist, %struct.Vec2f %uv)
  br label %geometry
corners:
  %warp = call i1 @patch_weights(ptr %data, ptr %weights)
  br i1 %warp, label %nonuniform, label %geometry
nonuniform:
  %weighted = call float @pbrt_bilinear_pdf(%struct.Vec2f %uv, ptr %weights)
  br label %geometry
geometry:
  %pdf = phi float [ 1.0, %corners ], [ %weighted, %nonuniform ], [ %image_pdf, %image ]
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %q00 = getelementptr %struct.Vec3f, ptr %data, i64 0
  %p00 = load %struct.Vec3f, ptr %q00, align 4
  %q01 = getelementptr %struct.Vec3f, ptr %data, i64 1
  %p01 = load %struct.Vec3f, ptr %q01, align 4
  %q10 = getelementptr %struct.Vec3f, ptr %data, i64 2
  %p10 = load %struct.Vec3f, ptr %q10, align 4
  %q11 = getelementptr %struct.Vec3f, ptr %data, i64 3
  %p11 = load %struct.Vec3f, ptr %q11, align 4
  %pu0 = call %struct.Vec3f @patch_lerp(float %v, %struct.Vec3f %p00, %struct.Vec3f %p01)
  %pu1 = call %struct.Vec3f @patch_lerp(float %v, %struct.Vec3f %p10, %struct.Vec3f %p11)
  %pv0 = call %struct.Vec3f @patch_lerp(float %u, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %pv1 = call %struct.Vec3f @patch_lerp(float %u, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %du = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pu1, %struct.Vec3f %pu0)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pv1, %struct.Vec3f %pv0)
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %du, %struct.Vec3f %dv)
  %jac = call float @pbrt_vec3_len(%struct.Vec3f %cross)
  %positive = fcmp ogt float %jac, 0.0
  %density = fdiv float %pdf, %jac
  %result = select i1 %positive, float %density, float 0.0
  ret float %result
}

; In cyclic order, the angles at the four corners followed by n0.z and n2.z.
%struct.RectAngles = type { float, float, float, float, float, float }

define internal %struct.RectAngles @rect_angles(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %d) nounwind memory(none) {
entry:
  %edge0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b)
  %length0 = call float @pbrt_vec3_len_sq(%struct.Vec3f %edge0)
  %valid0 = fcmp ogt float %length0, 0.0
  %edge1 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %b, %struct.Vec3f %c)
  %length1 = call float @pbrt_vec3_len_sq(%struct.Vec3f %edge1)
  %valid1 = fcmp ogt float %length1, 0.0
  %ok1 = and i1 %valid0, %valid1
  %edge2 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %c, %struct.Vec3f %d)
  %length2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %edge2)
  %valid2 = fcmp ogt float %length2, 0.0
  %ok2 = and i1 %ok1, %valid2
  %edge3 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %d, %struct.Vec3f %a)
  %length3 = call float @pbrt_vec3_len_sq(%struct.Vec3f %edge3)
  %valid3 = fcmp ogt float %length3, 0.0
  %ok3 = and i1 %ok2, %valid3
  br i1 %ok3, label %compute, label %degenerate
degenerate:
  ret %struct.RectAngles zeroinitializer
compute:
  %n0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %edge0)
  %n1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %edge1)
  %n2 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %edge2)
  %n3 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %edge3)
  %neg0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n0)
  %g0 = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %neg0, %struct.Vec3f %n1)
  %r0 = insertvalue %struct.RectAngles poison, float %g0, 0
  %neg1 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n1)
  %g1 = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %neg1, %struct.Vec3f %n2)
  %r1 = insertvalue %struct.RectAngles %r0, float %g1, 1
  %neg2 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n2)
  %g2 = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %neg2, %struct.Vec3f %n3)
  %r2 = insertvalue %struct.RectAngles %r1, float %g2, 2
  %neg3 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n3)
  %g3 = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %neg3, %struct.Vec3f %n0)
  %r3 = insertvalue %struct.RectAngles %r2, float %g3, 3
  %b0 = extractvalue %struct.Vec3f %n0, 2
  %r4 = insertvalue %struct.RectAngles %r3, float %b0, 4
  %b1 = extractvalue %struct.Vec3f %n2, 2
  %r5 = insertvalue %struct.RectAngles %r4, float %b1, 5
  ret %struct.RectAngles %r5
}

; SphericalQuadArea starts at the first vertex, unlike the sampling frame.
define internal float @quad_area(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %d) nounwind memory(none) {
entry:
  %angles = call %struct.RectAngles @rect_angles(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %d)
  %g0 = extractvalue %struct.RectAngles %angles, 0
  %g1 = extractvalue %struct.RectAngles %angles, 1
  %g2 = extractvalue %struct.RectAngles %angles, 2
  %g3 = extractvalue %struct.RectAngles %angles, 3
  %sum1 = fadd float %g3, %g0
  %sum2 = fadd float %sum1, %g1
  %sum = fadd float %sum2, %g2
  %excess = fsub float %sum, f0x40C90FDB
  %area = call float @llvm.fabs.f32(float %excess)
  %invalid = fcmp oeq float %sum, 0.0
  %result = select i1 %invalid, float 0.0, float %area
  ret float %result
}

; Evaluate both candidate y values for the inverse mapping, as in
; InvertSphericalRectangleSample. The sign cannot be recovered by squaring.
define internal float @y_error(float %u, float %h0, float %h1, float %dd, float %y) nounwind memory(none) {
entry:
  %left = fsub float 1.0, %u
  %a = fmul float %left, %h0
  %h.mul = fmul float %u, %h1
  %h = fadd float %a, %h.mul
  %top = fmul float %h, %dd
  %h2 = fmul float %h, %h
  %residual = fsub float 1.0, %h2
  %root = call float @llvm.sqrt.f32(float %residual)
  %yt = fdiv float %top, %root
  %dy = fsub float %yt, %y
  %error = call float @llvm.fabs.f32(float %dy)
  ret float %error
}

; Map the supplied hit back into the square used by SampleBilinear.
define internal %struct.Vec2f @invert_rect(%struct.RectAngles %angles, float %xv, float %yv, float %x0, float %x1, float %y0, float %y1, float %z0, %struct.Vec2f %flat) nounwind memory(none) {
entry:
  ; Only the inverse's sum is double precision, as in the CPU reference.
  %g0 = extractvalue %struct.RectAngles %angles, 0
  %d0 = fpext float %g0 to double
  %g1 = extractvalue %struct.RectAngles %angles, 1
  %d1 = fpext float %g1 to double
  %sum1 = fadd double %d0, %d1
  %g2 = extractvalue %struct.RectAngles %angles, 2
  %d2 = fpext float %g2 to double
  %sum2 = fadd double %sum1, %d2
  %g3 = extractvalue %struct.RectAngles %angles, 3
  %d3 = fpext float %g3 to double
  %sum3 = fadd double %sum2, %d3
  %excess = fsub double %sum3, f0x401921FB60000000
  %solid = fptrunc double %excess to float
  %tiny = fcmp olt float %solid, f0x3A83126F
  br i1 %tiny, label %planar, label %angular
planar:
  ret %struct.Vec2f %flat
angular:
  %x = call float @pbrt_clampf(float %xv, float %x0, float %x1)
  %center = fcmp oeq float %x, 0.0
  %xu = select i1 %center, float f0x2EDBE6FF, float %x
  %z2 = fmul float %z0, %z0
  %x2 = fmul float %xu, %xu
  %b0 = extractvalue %struct.RectAngles %angles, 4
  %b1 = extractvalue %struct.RectAngles %angles, 5
  %zx = fdiv float %z2, %x2
  %invcu2 = fadd float 1.0, %zx
  %b02 = fmul float %b0, %b0
  %fu2 = fsub float %invcu2, %b02
  %absfu = call float @llvm.sqrt.f32(float %fu2)
  %fu = call float @llvm.copysign.f32(float %absfu, float %xu)
  %diff = call float @pbrt_diff_of_products(float %b0, float %b0, float %b1, float %b1)
  %term = fadd float %diff, %fu2
  %root = call float @lml_safe_sqrtf(float %term)
  %bf = fmul float %b1, %fu
  %neg = fneg float %bf
  %scaledroot = fmul float %b0, %root
  %sign = fmul float %fu, %b0
  %signedroot = call float @llvm.copysign.f32(float %scaledroot, float %sign)
  %ya = fsub float %neg, %signedroot
  %bb = fmul float %b0, %b1
  %m = call float @llvm.fabs.f32(float %fu)
  %mag = fmul float %root, %m
  %xa = fsub float %bb, %mag
  %theta = call float @pbrt_cpu_atan2f(float %ya, float %xa)
  %positive = fcmp ogt float %theta, 0.0
  %adjusted = fsub float %theta, f0x40C90FDB
  %theta2 = select i1 %positive, float %adjusted, float %theta
  %iszero = fcmp oeq float %fu, 0.0
  %au = select i1 %iszero, float f0x40490FDB, float %theta2
  %ag2 = fadd float %au, %g2
  %ag23 = fadd float %ag2, %g3
  %raw = fdiv float %ag23, %solid
  %u = call float @pbrt_clampf(float %raw, float 0.0, float 1.0)
  %dd2 = fadd float %x2, %z2
  %dd = call float @llvm.sqrt.f32(float %dd2)
  %y0sq = fmul float %y0, %y0
  %hyp0 = fadd float %dd2, %y0sq
  %dist0 = call float @llvm.sqrt.f32(float %hyp0)
  %h0 = fdiv float %y0, %dist0
  %y1sq = fmul float %y1, %y1
  %hyp1 = fadd float %dd2, %y1sq
  %dist1 = call float @llvm.sqrt.f32(float %hyp1)
  %h1 = fdiv float %y1, %dist1
  %yv2 = fmul float %yv, %yv
  %hdelta = fsub float %h0, %h1
  %den = fmul float %hdelta, %hdelta
  %diffh = call float @pbrt_diff_of_products(float %h0, float %h0, float %h0, float %h1)
  %hyp = fadd float %dd2, %yv2
  %absdh = call float @llvm.fabs.f32(float %hdelta)
  %ry = fmul float %yv2, %hyp
  %rad = call float @llvm.sqrt.f32(float %ry)
  %num = fmul float %absdh, %rad
  %part = fdiv float %num, %hyp
  %numlo = fsub float %diffh, %part
  %minus = fdiv float %numlo, %den
  %numhi = fadd float %diffh, %part
  %plus = fdiv float %numhi, %den
  %errlo = call float @y_error(float %minus, float %h0, float %h1, float %dd, float %yv)
  %errhi = call float @y_error(float %plus, float %h0, float %h1, float %dd, float %yv)
  %lo = fcmp olt float %errlo, %errhi
  %v = select i1 %lo, float %minus, float %plus
  %result0 = insertvalue %struct.Vec2f poison, float %u, 0
  %result = insertvalue %struct.Vec2f %result0, float %v, 1
  ret %struct.Vec2f %result
}

; Forward mapping in the rectangle's local frame, z pointing against it.
define internal %struct.Vec2f @sample_rect(%struct.RectAngles %angles, float %x0, float %x1, float %y0, float %y1, float %z0, %struct.Vec2f %u) nounwind memory(none) {
entry:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %g0 = extractvalue %struct.RectAngles %angles, 0
  %g1 = extractvalue %struct.RectAngles %angles, 1
  %g2 = extractvalue %struct.RectAngles %angles, 2
  %g3 = extractvalue %struct.RectAngles %angles, 3
  %b0 = extractvalue %struct.RectAngles %angles, 4
  %b1 = extractvalue %struct.RectAngles %angles, 5
  %gs = fadd float %g0, %g1
  %g01 = fsub float %gs, f0x40C90FDB
  %g23 = fadd float %g2, %g3
  %offset = fsub float %ux, 1.0
  %tail = fmul float %offset, %g23
  %au.mul = fmul float %ux, %g01
  %au = fadd float %tail, %au.mul
  %au_sc_pair = call { float, float } @pbrt_sincos(float %au)
  %cos = extractvalue { float, float } %au_sc_pair, 1
  %nb1 = fneg float %b1
  %top.mul = fmul float %cos, %b0
  %top = fadd float %nb1, %top.mul
  %sin = extractvalue { float, float } %au_sc_pair, 0
  %fu = fdiv float %top, %sin
  %b02 = fmul float %b0, %b0
  %len2.mul = fmul float %fu, %fu
  %len2 = fadd float %b02, %len2.mul
  %len = call float @llvm.sqrt.f32(float %len2)
  %inv = fdiv float 1.0, %len
  %s = call float @llvm.copysign.f32(float %inv, float %fu)
  %cu = call float @pbrt_clampf(float %s, float f0xBF7FFFFF, float f0x3F7FFFFF)
  %nc = fneg float %cu
  %cx = fmul float %nc, %z0
  %cu2 = fmul float %cu, %cu
  %sx = fsub float 1.0, %cu2
  %sinx = call float @lml_safe_sqrtf(float %sx)
  %rawx = fdiv float %cx, %sinx
  %xu = call float @pbrt_clampf(float %rawx, float %x0, float %x1)
  %z2 = fmul float %z0, %z0
  %d2.mul = fmul float %xu, %xu
  %d2 = fadd float %z2, %d2.mul
  %dd = call float @llvm.sqrt.f32(float %d2)
  %dd2 = fmul float %dd, %dd
  %y0sq = fmul float %y0, %y0
  %hyp0 = fadd float %dd2, %y0sq
  %dist0 = call float @llvm.sqrt.f32(float %hyp0)
  %h0 = fdiv float %y0, %dist0
  %y1sq = fmul float %y1, %y1
  %hyp1 = fadd float %dd2, %y1sq
  %dist1 = call float @llvm.sqrt.f32(float %hyp1)
  %h1 = fdiv float %y1, %dist1
  %hdelta = fsub float %h1, %h0
  %hv.mul = fmul float %uy, %hdelta
  %hv = fadd float %h0, %hv.mul
  %hv2 = fmul float %hv, %hv
  %stable = fcmp olt float %hv2, f0x3F7FFFEF
  br i1 %stable, label %solve, label %result
solve:
  %yh = fmul float %hv, %dd
  %ss = fsub float 1.0, %hv2
  %sy = call float @llvm.sqrt.f32(float %ss)
  %yv = fdiv float %yh, %sy
  br label %result
result:
  %v = phi float [ %yv, %solve ], [ %y1, %entry ]
  %xy0 = insertvalue %struct.Vec2f poison, float %xu, 0
  %xy = insertvalue %struct.Vec2f %xy0, float %v, 1
  ret %struct.Vec2f %xy
}

define internal %struct.Vec2f @param_uv(%struct.Vec3f %p, %struct.Vec3f %p00, %struct.Vec3f %eu, %struct.Vec3f %ev) nounwind memory(none) {
entry:
  %offset = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p, %struct.Vec3f %p00)
  %numu = call float @pbrt_vec3_dot(%struct.Vec3f %offset, %struct.Vec3f %eu)
  %denu = call float @pbrt_vec3_len_sq(%struct.Vec3f %eu)
  %u = fdiv float %numu, %denu
  %numv = call float @pbrt_vec3_dot(%struct.Vec3f %offset, %struct.Vec3f %ev)
  %denv = call float @pbrt_vec3_len_sq(%struct.Vec3f %ev)
  %v = fdiv float %numv, %denv
  %uv0 = insertvalue %struct.Vec2f poison, float %u, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %v, 1
  ret %struct.Vec2f %uv
}

; BilinearPatch::Sample(ctx,u) / PDF(ctx,wi). Return {position,uv,pdf/sr}.
; A negative density requests area sampling. Zero is a rejected sample, not
; another proposal. The reverse caller has already intersected this emitter.
define dso_local { %struct.Vec3f, %struct.Vec2f, float } @pbrt_patch_incident(ptr captures(none) %data, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %u, %struct.Vec3f %hit, i1 %sample) nounwind memory(read) {
entry:
  %w = alloca [4 x float], align 4
  ; Mapped rectangles use the same area proposal for direct light and emission.
  %dist_addr = getelementptr %struct.BilinearPatchData, ptr %data, i64 0, i32 14
  %dist = load ptr, ptr %dist_addr, align 8
  %mapped = icmp ne ptr %dist, null
  br i1 %mapped, label %fallback, label %check_rect
check_rect:
  %p00 = load %struct.Vec3f, ptr %data, align 4
  %f01 = getelementptr %struct.Vec3f, ptr %data, i64 1
  %p01 = load %struct.Vec3f, ptr %f01, align 4
  %f10 = getelementptr %struct.Vec3f, ptr %data, i64 2
  %p10 = load %struct.Vec3f, ptr %f10, align 4
  %f11 = getelementptr %struct.Vec3f, ptr %data, i64 3
  %p11 = load %struct.Vec3f, ptr %f11, align 4
  %rect = call i1 @pbrt_patch_rectangular(%struct.Vec3f %p00, %struct.Vec3f %p01, %struct.Vec3f %p10, %struct.Vec3f %p11)
  br i1 %rect, label %directions, label %fallback
fallback:
  ret { %struct.Vec3f, %struct.Vec2f, float } { %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, float -1.0 }
directions:
  %d00 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00, %struct.Vec3f %p)
  %v00 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d00)
  %d01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p)
  %v01 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d01)
  %d10 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p)
  %v10 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d10)
  %d11 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p)
  %v11 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d11)
  %area = call float @quad_area(%struct.Vec3f %v00, %struct.Vec3f %v10, %struct.Vec3f %v11, %struct.Vec3f %v01)
  %large = fcmp ogt float %area, f0x38D1B717
  br i1 %large, label %shading, label %fallback
shading:
  %ns2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns)
  %weighted = fcmp ogt float %ns2, 0.0
  %need = or i1 %weighted, %sample
  br i1 %need, label %frame, label %medium
medium:
  ; Without a surface normal, the reverse density is simply 1 / solid angle.
  %medium_pdf = fdiv float 1.0, %area
  %medium_result = insertvalue { %struct.Vec3f, %struct.Vec2f, float } zeroinitializer, float %medium_pdf, 2
  ret { %struct.Vec3f, %struct.Vec2f, float } %medium_result
frame:
  %eu = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %ev = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %tx = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %eu)
  %ty = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ev)
  %tz = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %tx, %struct.Vec3f %ty)
  %x0 = call float @pbrt_vec3_dot(%struct.Vec3f %d00, %struct.Vec3f %tx)
  %y0 = call float @pbrt_vec3_dot(%struct.Vec3f %d00, %struct.Vec3f %ty)
  %z = call float @pbrt_vec3_dot(%struct.Vec3f %d00, %struct.Vec3f %tz)
  %absz = call float @llvm.fabs.f32(float %z)
  %z0 = fneg float %absz
  %width = call float @pbrt_vec3_len(%struct.Vec3f %eu)
  %x1 = fadd float %x0, %width
  %height = call float @pbrt_vec3_len(%struct.Vec3f %ev)
  %y1 = fadd float %y0, %height
  %local00 = call %struct.Vec3f @pbrt_vec3_make(float %x0, float %y0, float %z0)
  %local10 = call %struct.Vec3f @pbrt_vec3_make(float %x1, float %y0, float %z0)
  %local11 = call %struct.Vec3f @pbrt_vec3_make(float %x1, float %y1, float %z0)
  %local01 = call %struct.Vec3f @pbrt_vec3_make(float %x0, float %y1, float %z0)
  %angles = call %struct.RectAngles @rect_angles(%struct.Vec3f %local00, %struct.Vec3f %local10, %struct.Vec3f %local11, %struct.Vec3f %local01)
  br i1 %weighted, label %weights, label %generate
weights:
  %cos00 = call float @pbrt_abs_dot_normal(%struct.Vec3f %v00, %struct.Vec3f %ns)
  %weight00 = call float @llvm.maxnum.f32(float f0x3C23D70A, float %cos00)
  %w00 = getelementptr float, ptr %w, i64 0
  store float %weight00, ptr %w00, align 4
  %cos10 = call float @pbrt_abs_dot_normal(%struct.Vec3f %v10, %struct.Vec3f %ns)
  %weight10 = call float @llvm.maxnum.f32(float f0x3C23D70A, float %cos10)
  %w10 = getelementptr float, ptr %w, i64 1
  store float %weight10, ptr %w10, align 4
  %cos01 = call float @pbrt_abs_dot_normal(%struct.Vec3f %v01, %struct.Vec3f %ns)
  %weight01 = call float @llvm.maxnum.f32(float f0x3C23D70A, float %cos01)
  %w01 = getelementptr float, ptr %w, i64 2
  store float %weight01, ptr %w01, align 4
  %cos11 = call float @pbrt_abs_dot_normal(%struct.Vec3f %v11, %struct.Vec3f %ns)
  %weight11 = call float @llvm.maxnum.f32(float f0x3C23D70A, float %cos11)
  %w11 = getelementptr float, ptr %w, i64 3
  store float %weight11, ptr %w11, align 4
  br i1 %sample, label %warp, label %inverse
inverse:
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %hit, %struct.Vec3f %p)
  %xv = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %tx)
  %yv = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %ty)
  %flat = call %struct.Vec2f @param_uv(%struct.Vec3f %hit, %struct.Vec3f %p00, %struct.Vec3f %eu, %struct.Vec3f %ev)
  %unwarped = call %struct.Vec2f @invert_rect(%struct.RectAngles %angles, float %xv, float %yv, float %x0, float %x1, float %y0, float %y1, float %z0, %struct.Vec2f %flat)
  %rev_w = call float @pbrt_bilinear_pdf(%struct.Vec2f %unwarped, ptr %w)
  %invarea = fdiv float 1.0, %area
  %rev_pdf = fmul float %rev_w, %invarea
  %reverse = insertvalue { %struct.Vec3f, %struct.Vec2f, float } zeroinitializer, float %rev_pdf, 2
  ret { %struct.Vec3f, %struct.Vec2f, float } %reverse
warp:
  %warped = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u, ptr %w)
  %factor = call float @pbrt_bilinear_pdf(%struct.Vec2f %warped, ptr %w)
  br label %generate
generate:
  %uv = phi %struct.Vec2f [ %u, %frame ], [ %warped, %warp ]
  %weight = phi float [ 1.0, %frame ], [ %factor, %warp ]
  %g0 = extractvalue %struct.RectAngles %angles, 0
  %g1 = extractvalue %struct.RectAngles %angles, 1
  %g2 = extractvalue %struct.RectAngles %angles, 2
  %g3 = extractvalue %struct.RectAngles %angles, 3
  %sum1 = fadd float %g0, %g1
  %sum2 = fadd float %sum1, %g2
  %sum = fadd float %sum2, %g3
  %solid = fsub float %sum, f0x40C90FDB
  %positive = fcmp ogt float %solid, 0.0
  br i1 %positive, label %pdf, label %invalid
invalid:
  ret { %struct.Vec3f, %struct.Vec2f, float } zeroinitializer
pdf:
  %quad_pdf = fdiv float 1.0, %solid
  %density = fmul float %weight, %quad_pdf
  %small = fcmp olt float %solid, f0x3A83126F
  br i1 %small, label %linear, label %spherical
linear:
  %ux0 = extractvalue %struct.Vec2f %uv, 0
  %ux = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %eu, float %ux0)
  %uy0 = extractvalue %struct.Vec2f %uv, 1
  %uy = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ev, float %uy0)
  %linx = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p00, %struct.Vec3f %ux)
  %base = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %linx, %struct.Vec3f %uy)
  br label %done
spherical:
  %xy = call %struct.Vec2f @sample_rect(%struct.RectAngles %angles, float %x0, float %x1, float %y0, float %y1, float %z0, %struct.Vec2f %uv)
  %xu = extractvalue %struct.Vec2f %xy, 0
  %lx = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %tx, float %xu)
  %yv2 = extractvalue %struct.Vec2f %xy, 1
  %ly = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ty, float %yv2)
  %lz = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %tz, float %z)
  %sumxy = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lx, %struct.Vec3f %ly)
  %local = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %sumxy, %struct.Vec3f %lz)
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %local)
  br label %done
done:
  %pos = phi %struct.Vec3f [ %base, %linear ], [ %point, %spherical ]
  %st = call %struct.Vec2f @param_uv(%struct.Vec3f %pos, %struct.Vec3f %p00, %struct.Vec3f %eu, %struct.Vec3f %ev)
  %r0 = insertvalue { %struct.Vec3f, %struct.Vec2f, float } poison, %struct.Vec3f %pos, 0
  %r1 = insertvalue { %struct.Vec3f, %struct.Vec2f, float } %r0, %struct.Vec2f %st, 1
  %result = insertvalue { %struct.Vec3f, %struct.Vec2f, float } %r1, float %density, 2
  ret { %struct.Vec3f, %struct.Vec2f, float } %result
}
