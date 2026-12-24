; Incident directions for a known emitter face. Based on pbrt-v4
; Triangle::{Sample,PDF} and util/sampling.cpp (Arvo's spherical triangle).
; All inputs are in render space. The caller handles face selection, alpha,
; geometric orientation and the area-to-solid-angle conversion on fallback.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }

declare [3 x %struct.Vec3f] @pbrt_tri_vertices(ptr captures(none), i32) nounwind memory(read)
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
declare float @pbrt_sum_of_products(float, float, float, float) nounwind memory(none)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @llvm.minnum.f32(float, float)
declare float @pbrt_clampf(float, float, float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare float @lml_atan2f(float, float) nounwind memory(none)
declare { float, float } @lml_sampling_sincosf(float) nounwind memory(none)
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)

; SampleLinear with strictly positive weights. The CPU reference contracts
; the left term in the radicand and the right term between rows.
define internal float @tri_linear(float %u, float %a, float %b) nounwind memory(none) {
entry:
  %v = fsub float 1.0, %u
  %aa = fmul float %a, %a
  %bb = fmul float %b, %b
  %right = fmul float %u, %bb
  %sq = call float @llvm.fma.f32(float %v, float %aa, float %right)
  %root = call float @llvm.sqrt.f32(float %sq)
  %den = fadd float %a, %root
  %sum = fadd float %a, %b
  %num = fmul float %u, %sum
  %x = fdiv float %num, %den
  %result = call float @llvm.minnum.f32(float %x, float 0x3FEFFFFFE0000000)
  ret float %result
}

; BilinearPDF for the specific corner weights {b,b,a,c}. Both sampled and
; inverted coordinates must use the same density and rounding order.
define internal float @tri_warp_pdf(%struct.Vec2f %uv, float %a, float %b, float %c) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec2f %uv, 0
  %y = extractvalue %struct.Vec2f %uv, 1
  %ix = fsub float 1.0, %x
  %iy = fsub float 1.0, %y
  %x0 = fcmp oge float %x, 0.0
  %x1 = fcmp ole float %x, 1.0
  %y0 = fcmp oge float %y, 0.0
  %y1 = fcmp ole float %y, 1.0
  %in_x = and i1 %x0, %x1
  %in_y = and i1 %y0, %y1
  %inside = and i1 %in_x, %in_y
  %p00 = fmul float %ix, %iy
  %p10 = fmul float %x, %iy
  %p01 = fmul float %ix, %y
  %p11 = fmul float %x, %y
  %lower_right = fmul float %p10, %b
  %lower = call float @llvm.fma.f32(float %p00, float %b, float %lower_right)
  %partial = call float @llvm.fma.f32(float %p01, float %a, float %lower)
  %val = call float @llvm.fma.f32(float %p11, float %c, float %partial)
  %num = fmul float 4.0, %val
  %bb = fadd float %b, %b
  %bba = fadd float %bb, %a
  %den = fadd float %bba, %c
  %density = fdiv float %num, %den
  %pdf = select i1 %inside, float %density, float 0.0
  ret float %pdf
}

; The CPU reference rounds y first. Do not change the global dot product:
; this particular order controls both the excess and the hashed shadow ray.
define internal float @tri_dot(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %y = fmul float %ay, %by
  %xy = call float @llvm.fma.f32(float %ax, float %bx, float %y)
  %dot = call float @llvm.fma.f32(float %az, float %bz, float %xy)
  ret float %dot
}

define internal %struct.Vec3f @tri_unit(%struct.Vec3f %v) nounwind memory(none) {
entry:
  %len2 = call float @tri_dot(%struct.Vec3f %v, %struct.Vec3f %v)
  %len = call float @llvm.sqrt.f32(float %len2)
  %zero = fcmp oeq float %len, 0.0
  %den = select i1 %zero, float 1.0, float %len
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %x = fdiv float %vx, %den
  %y = fdiv float %vy, %den
  %z = fdiv float %vz, %den
  %r0 = insertvalue %struct.Vec3f poison, float %x, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %y, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %z, 2
  ret %struct.Vec3f %r2
}

; Half a unit chord is in [0, sqrt(1/2)] after the obtuse-angle fold.
; fdlibm half-angle reduction (c/LICENSES/fdlibm.txt), CPU libm FP32
; polynomial. Keep the separate roundings, including the split root.
define internal float @chord_asin(float %x) nounwind memory(none) {
entry:
  %small = fcmp olt float %x, 0.5
  %sq = fmul float %x, %x
  %d = fsub float 1.0, %x
  %half = fmul float %d, 0.5
  %t = select i1 %small, float %sq, float %half
  %m0 = fmul float %t, 0x3FA596D280000000
  %p0 = fadd float %m0, 0x3F98C283C0000000
  %m1 = fmul float %t, %p0
  %p1 = fadd float %m1, 0x3FA747E4A0000000
  %m2 = fmul float %t, %p1
  %p2 = fadd float %m2, 0x3FB3301E40000000
  %m3 = fmul float %t, %p2
  %p3 = fadd float %m3, 0x3FC5555C80000000
  %r = fmul float %t, %p3
  br i1 %small, label %direct, label %reduce
direct:
  %xr = fmul float %x, %r
  %asin = fadd float %x, %xr
  ret float %asin
reduce:
  %root = call float @llvm.sqrt.f32(float %t)
  %bits = bitcast float %root to i32
  %masked = and i32 %bits, -4096
  %hi = bitcast i32 %masked to float
  %hh = fmul float %hi, %hi
  %rem = fsub float %t, %hh
  %sum = fadd float %root, %hi
  %lo = fdiv float %rem, %sum
  %twice = fadd float %root, %root
  %product = fmul float %twice, %r
  %tail = fadd float %lo, %lo
  %delta = fsub float 0xBE6777A5C0000000, %tail
  %corr = fsub float %product, %delta
  %head = fadd float %hi, %hi
  %base = fsub float 0x3FE921FB60000000, %head
  %rest = fsub float %corr, %base
  %result = fsub float 0x3FE921FB60000000, %rest
  ret float %result
}

define internal float @tri_angle(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %dot = call float @tri_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  %obtuse = fcmp olt float %dot, 0.0
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b)
  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b, %struct.Vec3f %a)
  %d = select i1 %obtuse, %struct.Vec3f %sum, %struct.Vec3f %diff
  %len2 = call float @tri_dot(%struct.Vec3f %d, %struct.Vec3f %d)
  %len = call float @llvm.sqrt.f32(float %len2)
  %x = fmul float %len, 0.5
  %half = call float @chord_asin(float %x)
  %theta = fadd float %half, %half
  %supp = fsub float 0x400921FB60000000, %theta
  %angle = select i1 %obtuse, float %supp, float %theta
  ret float %angle
}

; First arc: fuse the tangent product. On the second the reference
; contracts x/y with the axis and z with the tangent.
define internal %struct.Vec3f @arc(%struct.Vec3f %a, %struct.Vec3f %c, float %cos, i1 %second) nounwind memory(none) alwaysinline {
entry:
  %dot = call float @tri_dot(%struct.Vec3f %c, %struct.Vec3f %a)
  %neg = fneg float %dot
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %cx = extractvalue %struct.Vec3f %c, 0
  %cy = extractvalue %struct.Vec3f %c, 1
  %cz = extractvalue %struct.Vec3f %c, 2
  %ox = call float @llvm.fma.f32(float %neg, float %ax, float %cx)
  %oy = call float @llvm.fma.f32(float %neg, float %ay, float %cy)
  %oz = call float @llvm.fma.f32(float %neg, float %az, float %cz)
  %ortho0 = insertvalue %struct.Vec3f poison, float %ox, 0
  %ortho1 = insertvalue %struct.Vec3f %ortho0, float %oy, 1
  %ortho2 = insertvalue %struct.Vec3f %ortho1, float %oz, 2
  %unit = call %struct.Vec3f @tri_unit(%struct.Vec3f %ortho2)
  %nc = fneg float %cos
  %s2 = call float @llvm.fma.f32(float %nc, float %cos, float 1.0)
  %sin = call float @lml_safe_sqrtf(float %s2)
  %ux = extractvalue %struct.Vec3f %unit, 0
  %uy = extractvalue %struct.Vec3f %unit, 1
  %uz = extractvalue %struct.Vec3f %unit, 2
  %first = select i1 %second, float %sin, float %cos
  %last = select i1 %second, float %cos, float %sin
  %fx = select i1 %second, float %ux, float %ax
  %lx = select i1 %second, float %ax, float %ux
  %px = fmul float %first, %fx
  %x = call float @llvm.fma.f32(float %last, float %lx, float %px)
  %fy = select i1 %second, float %uy, float %ay
  %ly = select i1 %second, float %ay, float %uy
  %py = fmul float %first, %fy
  %y = call float @llvm.fma.f32(float %last, float %ly, float %py)
  %pz = fmul float %cos, %az
  %z = call float @llvm.fma.f32(float %sin, float %uz, float %pz)
  %r0 = insertvalue %struct.Vec3f poison, float %x, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %y, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %z, 2
  ret %struct.Vec3f %r2
}

; First sample the subtriangle area, then sample the arc b -> c'.
define internal %struct.Vec3f @sample_direction(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, float %alpha, float %sum, %struct.Vec2f %u) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec2f %u, 0
  %y = extractvalue %struct.Vec2f %u, 1
  %one_m_x = fsub float 1.0, %x
  %hi = fmul float %x, %sum
  %ap_pi = call float @llvm.fma.f32(float %one_m_x, float 0x400921FB60000000, float %hi)
  %sc = call { float, float } @lml_sampling_sincosf(float %alpha)
  %sa = extractvalue { float, float } %sc, 0
  %ca = extractvalue { float, float } %sc, 1
  %ap = call { float, float } @lml_sampling_sincosf(float %ap_pi)
  %sap = extractvalue { float, float } %ap, 0
  %cap = extractvalue { float, float } %ap, 1
  %nsa = fneg float %sa
  %s1 = fmul float %cap, %nsa
  %sp = call float @llvm.fma.f32(float %sap, float %ca, float %s1)
  %c1 = fmul float %sap, %sa
  %cp = call float @llvm.fma.f32(float %cap, float %ca, float %c1)
  %k1 = fadd float %cp, %ca
  %ab = call float @tri_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  %k2 = call float @llvm.fma.f32(float %nsa, float %ab, float %sp)
  %diff = call float @pbrt_diff_of_products(float %k2, float %cp, float %k1, float %sp)
  %prod = call float @pbrt_sum_of_products(float %k2, float %sp, float %k1, float %cp)
  %num = call float @llvm.fma.f32(float %diff, float %ca, float %k2)
  %den = fmul float %prod, %sa
  %raw = fdiv float %num, %den
  %cbp = call float @pbrt_clampf(float %raw, float -1.0, float 1.0)
  %prime = call %struct.Vec3f @arc(%struct.Vec3f %a, %struct.Vec3f %c, float %cbp, i1 false)
  %dot = call float @tri_dot(%struct.Vec3f %prime, %struct.Vec3f %b)
  %extent = fsub float 1.0, %dot
  %ny = fneg float %y
  %ct = call float @llvm.fma.f32(float %ny, float %extent, float 1.0)
  %w = call %struct.Vec3f @arc(%struct.Vec3f %b, %struct.Vec3f %prime, float %ct, i1 true)
  ret %struct.Vec3f %w
}

; Recover a point on the planar face for UV interpolation and alpha masking.
define internal %struct.Vec3f @barycentrics(%struct.Vec3f %w, %struct.Vec3f %p, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2) nounwind memory(none) {
entry:
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v0)
  %s1 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %w, %struct.Vec3f %e2)
  %div = call float @tri_dot(%struct.Vec3f %s1, %struct.Vec3f %e1)
  %valid = fcmp one float %div, 0.0
  br i1 %valid, label %solve, label %center
center:
  ret %struct.Vec3f { float 0x3FD5555560000000, float 0x3FD5555560000000, float 0x3FD5555560000000 }
solve:
  %rd = fdiv float 1.0, %div
  %s = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p, %struct.Vec3f %v0)
  %s2 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %s, %struct.Vec3f %e1)
  %b1n = call float @tri_dot(%struct.Vec3f %s, %struct.Vec3f %s1)
  %b2n = call float @tri_dot(%struct.Vec3f %w, %struct.Vec3f %s2)
  %b1r = fmul float %b1n, %rd
  %b2r = fmul float %b2n, %rd
  %b1 = call float @pbrt_clampf(float %b1r, float 0.0, float 1.0)
  %b2 = call float @pbrt_clampf(float %b2r, float 0.0, float 1.0)
  %sum = fadd float %b1, %b2
  %over = fcmp ogt float %sum, 1.0
  br i1 %over, label %rescale, label %finish
rescale:
  ; Keep the sequential divisions used by SampleSphericalTriangle.
  %bx = fdiv float %b1, %sum
  %sum2 = fadd float %bx, %b2
  %by = fdiv float %b2, %sum2
  br label %finish
finish:
  %x = phi float [ %bx, %rescale ], [ %b1, %solve ]
  %y = phi float [ %by, %rescale ], [ %b2, %solve ]
  %one_m_x = fsub float 1.0, %x
  %b0 = fsub float %one_m_x, %y
  %r0 = insertvalue %struct.Vec3f poison, float %b0, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %x, 1
  %r = insertvalue %struct.Vec3f %r1, float %y, 2
  ret %struct.Vec3f %r
}

; Recover the warped square coordinates at a known BSDF/phase-function hit.
define internal %struct.Vec2f @invert_direction(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %w, %struct.Vec3f %n_ab, %struct.Vec3f %ca, float %alpha, float %area) nounwind memory(none) {
entry:
  %bw = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %b, %struct.Vec3f %w)
  %raw = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %bw, %struct.Vec3f %ca)
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %raw)
  %ac = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %c)
  %side = call float @pbrt_vec3_dot(%struct.Vec3f %unit, %struct.Vec3f %ac)
  %flip = fcmp olt float %side, 0.0
  %neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %unit)
  %cp = select i1 %flip, %struct.Vec3f %neg, %struct.Vec3f %unit
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %cp)
  %near_a = fcmp ogt float %dot, 0x3FEFFFFCC0000000 ; cos(0.1 degrees)
  br i1 %near_a, label %invert_arc, label %subtriangle
subtriangle:
  %cpb = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %cp, %struct.Vec3f %b)
  %acp = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %cp)
  %len0 = call float @pbrt_vec3_len_sq(%struct.Vec3f %cpb)
  %len1 = call float @pbrt_vec3_len_sq(%struct.Vec3f %acp)
  %ok0 = fcmp ogt float %len0, 0.0
  %ok1 = fcmp ogt float %len1, 0.0
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %invert_area, label %singular
singular:
  ret %struct.Vec2f { float 0.5, float 0.5 }
invert_area:
  %n_cpb = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cpb)
  %n_acp = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %acp)
  %m_cpb = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_cpb)
  %beta = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %n_ab, %struct.Vec3f %n_cpb)
  %gamma = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %n_acp, %struct.Vec3f %m_cpb)
  %t = fadd float %alpha, %beta
  %sum = fadd float %t, %gamma
  %ap = fsub float %sum, 0x400921FB60000000
  %ratio = fdiv float %ap, %area
  br label %invert_arc
invert_arc:
  %x = phi float [ 0.0, %entry ], [ %ratio, %invert_area ]
  %wb = call float @pbrt_vec3_dot(%struct.Vec3f %w, %struct.Vec3f %b)
  %pb = call float @pbrt_vec3_dot(%struct.Vec3f %cp, %struct.Vec3f %b)
  %num = fsub float 1.0, %wb
  %den = fsub float 1.0, %pb
  %y = fdiv float %num, %den
  %u0 = call float @pbrt_clampf(float %x, float 0.0, float 1.0)
  %u1 = call float @pbrt_clampf(float %y, float 0.0, float 1.0)
  %r0 = insertvalue %struct.Vec2f poison, float %u0, 0
  %r = insertvalue %struct.Vec2f %r0, float %u1, 1
  ret %struct.Vec2f %r
}

; Return {barycentrics, conditional density in sr^-1}. Zero density asks
; BOTH strategies to use uniform area, never a spherical sample with an
; area PDF. Query mode consumes wi (unit, known hit) instead of u.
define dso_local { %struct.Vec3f, float } @pbrt_tri_spherical(ptr captures(none) %mesh, i32 %face, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %u, %struct.Vec3f %wi, i1 %sample) nounwind memory(read) {
entry:
  %v = call [3 x %struct.Vec3f] @pbrt_tri_vertices(ptr %mesh, i32 %face)
  %v0 = extractvalue [3 x %struct.Vec3f] %v, 0
  %v1 = extractvalue [3 x %struct.Vec3f] %v, 1
  %v2 = extractvalue [3 x %struct.Vec3f] %v, 2
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v0, %struct.Vec3f %p)
  %d1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %p)
  %d2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %p)
  %a = call %struct.Vec3f @tri_unit(%struct.Vec3f %d0)
  %b = call %struct.Vec3f @tri_unit(%struct.Vec3f %d1)
  %c = call %struct.Vec3f @tri_unit(%struct.Vec3f %d2)
  %bc = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %b, %struct.Vec3f %c)
  %det = call float @pbrt_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %bc)
  %dot0 = call float @pbrt_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  %dot1 = call float @pbrt_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %c)
  %dot2 = call float @pbrt_vec3_dot(%struct.Vec3f %b, %struct.Vec3f %c)
  %t0 = fadd float 1.0, %dot0
  %t1 = fadd float %t0, %dot1
  %den = fadd float %t1, %dot2
  %half = call float @lml_atan2f(float %det, float %den)
  %twice = fmul float 2.0, %half
  %omega = call float @llvm.fabs.f32(float %twice)
  %large = fcmp oge float %omega, 0x3F33A92A40000000 ; 0.0003 sr
  %small = fcmp ole float %omega, 0x4018E147A0000000 ; 6.22 sr
  %stable = and i1 %large, %small
  br i1 %stable, label %angles, label %fallback
angles:
  %ab = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b)
  %ca = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %c, %struct.Vec3f %a)
  %n_ab = call %struct.Vec3f @tri_unit(%struct.Vec3f %ab)
  %n_bc = call %struct.Vec3f @tri_unit(%struct.Vec3f %bc)
  %n_ca = call %struct.Vec3f @tri_unit(%struct.Vec3f %ca)
  %m_ab = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_ab)
  %m_bc = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_bc)
  %m_ca = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_ca)
  %alpha = call float @tri_angle(%struct.Vec3f %n_ab, %struct.Vec3f %m_ca)
  %beta = call float @tri_angle(%struct.Vec3f %n_bc, %struct.Vec3f %m_ab)
  %gamma = call float @tri_angle(%struct.Vec3f %n_ca, %struct.Vec3f %m_bc)
  %t = fadd float %alpha, %beta
  %sum = fadd float %t, %gamma
  %area = fsub float %sum, 0x400921FB60000000
  %valid = fcmp ogt float %area, 0.0
  br i1 %valid, label %warp, label %fallback
fallback:
  ret { %struct.Vec3f, float } zeroinitializer
warp:
  %n2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns)
  %surface = fcmp ogt float %n2, 0.0
  br i1 %surface, label %cosine, label %dispatch
cosine:
  ; The bottom two corners both map to b. Keep the 0.01 support floor.
  %da = call float @pbrt_dot_normal(%struct.Vec3f %a, %struct.Vec3f %ns)
  %db = call float @pbrt_dot_normal(%struct.Vec3f %b, %struct.Vec3f %ns)
  %dc = call float @pbrt_dot_normal(%struct.Vec3f %c, %struct.Vec3f %ns)
  %aa = call float @llvm.fabs.f32(float %da)
  %bb = call float @llvm.fabs.f32(float %db)
  %cc = call float @llvm.fabs.f32(float %dc)
  %wa = call float @llvm.maxnum.f32(float %aa, float 0x3F847AE140000000)
  %wb = call float @llvm.maxnum.f32(float %bb, float 0x3F847AE140000000)
  %wc = call float @llvm.maxnum.f32(float %cc, float 0x3F847AE140000000)
  br i1 %sample, label %forward, label %reverse
forward:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %bottom = fadd float %wb, %wb
  %top = fadd float %wa, %wc
  %sy = call float @tri_linear(float %uy, float %bottom, float %top)
  %iy = fsub float 1.0, %sy
  %base_w = fmul float %iy, %wb
  %left = call float @llvm.fma.f32(float %sy, float %wa, float %base_w)
  %right = call float @llvm.fma.f32(float %sy, float %wc, float %base_w)
  %sx = call float @tri_linear(float %ux, float %left, float %right)
  %s0 = insertvalue %struct.Vec2f poison, float %sx, 0
  %s = insertvalue %struct.Vec2f %s0, float %sy, 1
  br label %warped
reverse:
  %q = call %struct.Vec2f @invert_direction(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %wi, %struct.Vec3f %n_ab, %struct.Vec3f %ca, float %alpha, float %area)
  br label %warped
warped:
  %uv = phi %struct.Vec2f [ %s, %forward ], [ %q, %reverse ]
  %pw = call float @tri_warp_pdf(%struct.Vec2f %uv, float %wa, float %wb, float %wc)
  br label %dispatch
dispatch:
  %square = phi %struct.Vec2f [ %uv, %warped ], [ %u, %warp ]
  %factor = phi float [ %pw, %warped ], [ 1.0, %warp ]
  ; v4 samples with spherical excess and evaluates a hit with atan2 area.
  %base = select i1 %sample, float %area, float %omega
  %inv = fdiv float 1.0, %base
  %pdf = fmul float %factor, %inv
  br i1 %sample, label %generate, label %done
generate:
  %dir = call %struct.Vec3f @sample_direction(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, float %alpha, float %sum, %struct.Vec2f %square)
  %bary = call %struct.Vec3f @barycentrics(%struct.Vec3f %dir, %struct.Vec3f %p, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2)
  br label %done
done:
  %coords = phi %struct.Vec3f [ %bary, %generate ], [ zeroinitializer, %dispatch ]
  %r0 = insertvalue { %struct.Vec3f, float } poison, %struct.Vec3f %coords, 0
  %r = insertvalue { %struct.Vec3f, float } %r0, float %pdf, 1
  ret { %struct.Vec3f, float } %r
}
