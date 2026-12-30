; lib/core/curves.ll -- Cubic Bezier Curve shape (Flat, Cylinder, Ribbon)
; The BVH stores segment IDs; the parent owns the original object-space
; control points. Project a blossomed interval, subdivide in ray space, and
; evaluate the final tangent on the parent. Shadow rays share this kernel.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}

; %struct.PbrtCurve (object-space cubic Bezier curve segment):
;  0: cp0, 1: cp1, 2: cp2, 3: cp3 (object-space parent)
;  4: w0, 5: w1, 6: uMin, 7: uMax
;  8: n0, 9: n1 (ribbon normals), 10: norm_angle, 11: inv_sin_norm_angle
; 12: curve_type (low 2 bits: 0=Flat, 1=Cylinder, 2=Ribbon)
; 13: mat_id, 14: area_light_id, 15: reverse_orient
; 16: inside_med_id, 17: outside_med_id, 18: borrowed transform (null = identity)
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
}

%struct.CurveXf = type { [32 x float], ptr }
@curve_identity = private constant [32 x float] [float 1.0, float 0.0, float 0.0, float 0.0,
  float 0.0, float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 1.0, float 0.0,
  float 0.0, float 0.0, float 0.0, float 1.0,
  float 1.0, float 0.0, float 0.0, float 0.0,
  float 0.0, float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 1.0, float 0.0,
  float 0.0, float 0.0, float 0.0, float 1.0], align 32
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_restore_ray_parameter(float, float) nounwind memory(none)
declare float @pbrt_mat4_apply_ray_offset(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr)
declare void @pbrt_xform_look_at(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare { float, float } @pbrt_hair_sincos(float) nounwind memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_xform_apply_bounds(ptr, %struct.Bounds3f)
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: read)
%struct.V4Pair = type { <4 x float>, <4 x float> }

declare float @llvm.fabs.f32(float)
declare float @pbrt_sum_of_products(float, float, float, float) nounwind memory(none)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.sqrt.f32(float)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare i1 @llvm.expect.i1(i1, i1)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @pbrt_cpu_sinf(float) memory(none)
declare { float, float } @pbrt_fast_sincosf(float) memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_geometry_scale(float) memory(none)
declare %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f, ptr captures(none), ptr captures(none)) memory(argmem: write)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)

; ============================================================================
; <4 x float> SIMD Vector Helpers
; ============================================================================

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal <4 x float> @vmin4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp olt <4 x float> %a, %b
  %r = select <4 x i1> %c, <4 x float> %a, <4 x float> %b
  ret <4 x float> %r
}

define internal float @fmax_s(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp ogt float %a, %b
  %r = select i1 %c, float %a, float %b
  ret float %r
}

define internal <4 x float> @vmax4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp ogt <4 x float> %a, %b
  %r = select <4 x i1> %c, <4 x float> %a, <4 x float> %b
  ret <4 x float> %r
}

define internal float @hmax4(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %s1 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %m1 = call <4 x float> @vmax4(<4 x float> %v, <4 x float> %s1)
  %s2 = shufflevector <4 x float> %m1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %m2 = call <4 x float> @vmax4(<4 x float> %m1, <4 x float> %s2)
  %r = extractelement <4 x float> %m2, i32 0
  ret float %r
}

define internal float @hsum4(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %s1 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %a1 = fadd <4 x float> %v, %s1
  %s2 = shufflevector <4 x float> %a1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %a2 = fadd <4 x float> %a1, %s2
  %r = extractelement <4 x float> %a2, i32 0
  ret float %r
}

; Vectorized 1-axis cubic Bezier midpoint subdivision: returns { L=[p0,q1,q2,q3], R=[q3,q4,q5,p3] }
define internal %struct.V4Pair @subdiv_v4(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %half = call <4 x float> @splat4(float 0.5)
  %v1 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> <i32 1, i32 2, i32 3, i32 3>
  %v2 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 3, i32 3>
  %pair = fadd <4 x float> %v, %v1
  %m1 = fmul <4 x float> %pair, %half
  %twice = fadd <4 x float> %v1, %v1
  %q0 = fadd <4 x float> %v, %twice
  %q1 = fadd <4 x float> %q0, %v2
  %quarter = call <4 x float> @splat4(float 0.25)
  %m2 = fmul <4 x float> %q1, %quarter
  %a = extractelement <4 x float> %v, i32 0
  %b = extractelement <4 x float> %v, i32 1
  %c = extractelement <4 x float> %v, i32 2
  %d = extractelement <4 x float> %v, i32 3
  %b3 = fmul float %b, 3.0
  %c3 = fmul float %c, 3.0
  %ab = fadd float %a, %b3
  %abc = fadd float %ab, %c3
  %abcd = fadd float %abc, %d
  %mid = fmul float %abcd, 0.125
  %r12 = shufflevector <4 x float> %m2, <4 x float> %m1, <4 x i32> <i32 0, i32 1, i32 6, i32 3>
  %r123 = insertelement <4 x float> %r12, float %d, i32 3
  %r = insertelement <4 x float> %r123, float %mid, i32 0
  %l01 = shufflevector <4 x float> %v, <4 x float> %m1, <4 x i32> <i32 0, i32 4, i32 0, i32 4>
  %l23 = shufflevector <4 x float> %m2, <4 x float> %r, <4 x i32> <i32 0, i32 4, i32 0, i32 4>
  %l = shufflevector <4 x float> %l01, <4 x float> %l23, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %p0 = insertvalue %struct.V4Pair poison, <4 x float> %l, 0
  %p1 = insertvalue %struct.V4Pair %p0, <4 x float> %r, 1
  ret %struct.V4Pair %p1
}

; Fast <4 x float> SoA ray-space box overlap check (Y-first, then X, then Z)
define internal i1 @cp4_overlaps_ray_v4(<4 x float> %vx, <4 x float> %vy, <4 x float> %vz, float %hw, float %ray_len, float %scale, float %tmax) nounwind memory(none) alwaysinline {
entry:
  %nhw = fneg float %hw
  %ys1 = shufflevector <4 x float> %vy, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %ymn1 = call <4 x float> @vmin4(<4 x float> %vy, <4 x float> %ys1)
  %ymx1 = call <4 x float> @vmax4(<4 x float> %vy, <4 x float> %ys1)
  %ymn1s = shufflevector <4 x float> %ymn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %ymx1s = shufflevector <4 x float> %ymx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %ymn2 = call <4 x float> @vmin4(<4 x float> %ymn1, <4 x float> %ymn1s)
  %ymx2 = call <4 x float> @vmax4(<4 x float> %ymx1, <4 x float> %ymx1s)
  %mny = extractelement <4 x float> %ymn2, i32 0
  %mxy = extractelement <4 x float> %ymx2, i32 0
  %oy0 = fcmp oge float %mxy, %nhw
  %oy1 = fcmp ole float %mny, %hw
  %oy = and i1 %oy0, %oy1
  br i1 %oy, label %chk_x, label %ret_f

chk_x:
  %xs1 = shufflevector <4 x float> %vx, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %xmn1 = call <4 x float> @vmin4(<4 x float> %vx, <4 x float> %xs1)
  %xmx1 = call <4 x float> @vmax4(<4 x float> %vx, <4 x float> %xs1)
  %xmn1s = shufflevector <4 x float> %xmn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %xmx1s = shufflevector <4 x float> %xmx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %xmn2 = call <4 x float> @vmin4(<4 x float> %xmn1, <4 x float> %xmn1s)
  %xmx2 = call <4 x float> @vmax4(<4 x float> %xmx1, <4 x float> %xmx1s)
  %mnx = extractelement <4 x float> %xmn2, i32 0
  %mxx = extractelement <4 x float> %xmx2, i32 0
  %ox0 = fcmp oge float %mxx, %nhw
  %ox1 = fcmp ole float %mnx, %hw
  %ox = and i1 %ox0, %ox1
  br i1 %ox, label %chk_z, label %ret_f

chk_z:
  %zs1 = shufflevector <4 x float> %vz, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %zmn1 = call <4 x float> @vmin4(<4 x float> %vz, <4 x float> %zs1)
  %zmx1 = call <4 x float> @vmax4(<4 x float> %vz, <4 x float> %zs1)
  %zmn1s = shufflevector <4 x float> %zmn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %zmx1s = shufflevector <4 x float> %zmx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %zmn2 = call <4 x float> @vmin4(<4 x float> %zmn1, <4 x float> %zmn1s)
  %zmx2 = call <4 x float> @vmax4(<4 x float> %zmx1, <4 x float> %zmx1s)
  %mnz = extractelement <4 x float> %zmn2, i32 0
  %mxz = extractelement <4 x float> %zmx2, i32 0
  %oz0 = fcmp oge float %mxz, %nhw
  ; Compare the bound in the same units as the returned parameter.
  %zmin = fsub float %mnz, %hw
  %local = fdiv float %zmin, %ray_len
  %near = fdiv float %local, %scale
  %oz1 = fcmp ole float %near, %tmax
  %oz = and i1 %oz0, %oz1
  ret i1 %oz

ret_f:
  ret i1 false
}

; ============================================================================
; Cubic Bezier Blossom, Evaluation, and Pre-Blossoming Helper
; ============================================================================

define internal %struct.Vec3f @v3_lerp(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx0 = fmul float %ax, %omt
  %ry0 = fmul float %ay, %omt
  %rz0 = fmul float %az, %omt
  %rx.mul = fmul float %bx, %t
  %rx = fadd float %rx0, %rx.mul
  %ry.mul = fmul float %by, %t
  %ry = fadd float %ry0, %ry.mul
  %rz.mul = fmul float %bz, %t
  %rz = fadd float %rz0, %rz.mul
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

define internal %struct.Vec3f @blossom_cubic(ptr noalias readonly captures(none) %cp4, float %u0, float %u1, float %u2) nounwind memory(argmem: read) {
entry:
  %p0 = load %struct.Vec3f, ptr %cp4, align 4
  %q1 = getelementptr %struct.Vec3f, ptr %cp4, i64 1
  %q2 = getelementptr %struct.Vec3f, ptr %cp4, i64 2
  %q3 = getelementptr %struct.Vec3f, ptr %cp4, i64 3
  %p1 = load %struct.Vec3f, ptr %q1, align 4
  %p2 = load %struct.Vec3f, ptr %q2, align 4
  %p3 = load %struct.Vec3f, ptr %q3, align 4
  %a0 = call %struct.Vec3f @v3_lerp(float %u0, %struct.Vec3f %p0, %struct.Vec3f %p1)
  %a1 = call %struct.Vec3f @v3_lerp(float %u0, %struct.Vec3f %p1, %struct.Vec3f %p2)
  %a2 = call %struct.Vec3f @v3_lerp(float %u0, %struct.Vec3f %p2, %struct.Vec3f %p3)
  %b0 = call %struct.Vec3f @v3_lerp(float %u1, %struct.Vec3f %a0, %struct.Vec3f %a1)
  %b1 = call %struct.Vec3f @v3_lerp(float %u1, %struct.Vec3f %a1, %struct.Vec3f %a2)
  %r = call %struct.Vec3f @v3_lerp(float %u2, %struct.Vec3f %b0, %struct.Vec3f %b1)
  ret %struct.Vec3f %r
}

define internal void @cubic_subseg(ptr noalias readonly captures(none) %cp4, float %uMin, float %uMax, ptr noalias writeonly captures(none) %out4) nounwind memory(argmem: readwrite) {
entry:
  %c0 = call %struct.Vec3f @blossom_cubic(ptr %cp4, float %uMin, float %uMin, float %uMin)
  %c1 = call %struct.Vec3f @blossom_cubic(ptr %cp4, float %uMin, float %uMin, float %uMax)
  %c2 = call %struct.Vec3f @blossom_cubic(ptr %cp4, float %uMin, float %uMax, float %uMax)
  %c3 = call %struct.Vec3f @blossom_cubic(ptr %cp4, float %uMax, float %uMax, float %uMax)
  store %struct.Vec3f %c0, ptr %out4, align 4
  %o1 = getelementptr %struct.Vec3f, ptr %out4, i64 1
  %o2 = getelementptr %struct.Vec3f, ptr %out4, i64 2
  %o3 = getelementptr %struct.Vec3f, ptr %out4, i64 3
  store %struct.Vec3f %c1, ptr %o1, align 4
  store %struct.Vec3f %c2, ptr %o2, align 4
  store %struct.Vec3f %c3, ptr %o3, align 4
  ret void
}

; Segmented curve store. The three directories index parents, segment->parent
; IDs and optional ribbon data. Only the pointer directories ever move.
; The low bit distinguishes a store handle from an aligned PbrtCurve array
; supplied by the standalone intersection and accelerator APIs.
%struct.CurvePages = type { ptr, i32, i32 }
%struct.CurveStore = type { [3 x %struct.CurvePages], i32, ptr }
; Parent prefix = cp[4], widths and u range. Suffix = type and material IDs.
; The path is segment ID - first ID, read high bit first at the stored depth.
%struct.CurveHead = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, float, float }
%struct.CurveRibbon = type { %struct.Vec3f, %struct.Vec3f, float, float }
%struct.CurveParent = type { %struct.CurveHead, [6 x i32], i32, i32, i32, ptr }

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)

; A short first page avoids large reservations for small instance prototypes.
define internal { i32, i32 } @curve_page_index(i32 %i, i32 %shift) nounwind memory(none) alwaysinline {
entry:
  %small = icmp ult i32 %i, 256
  %j = sub i32 %i, 256
  %block = lshr i32 %j, %shift
  %b1 = add i32 %block, 1
  %b = select i1 %small, i32 0, i32 %b1
  %size = shl i32 1, %shift
  %mask = sub i32 %size, 1
  %local = and i32 %j, %mask
  %k = select i1 %small, i32 %i, i32 %local
  %r0 = insertvalue { i32, i32 } poison, i32 %b, 0
  %r1 = insertvalue { i32, i32 } %r0, i32 %k, 1
  ret { i32, i32 } %r1
}

define internal ptr @curve_slot(ptr %pages, i32 %i, i32 %shift, i64 %stride) nounwind memory(argmem: read) alwaysinline {
entry:
  %idx = call { i32, i32 } @curve_page_index(i32 %i, i32 %shift)
  %b = extractvalue { i32, i32 } %idx, 0
  %k = extractvalue { i32, i32 } %idx, 1
  %dir = load ptr, ptr %pages, align 8
  %bp = getelementptr ptr, ptr %dir, i32 %b
  %base = load ptr, ptr %bp, align 8
  %k64 = zext i32 %k to i64
  %off = mul i64 %k64, %stride
  %slot = getelementptr i8, ptr %base, i64 %off
  ret ptr %slot
}

define internal i1 @curve_reserve(ptr %pages, i32 %last, i32 %shift, i64 %stride) nounwind {
entry:
  %idx = call { i32, i32 } @curve_page_index(i32 %last, i32 %shift)
  %b = extractvalue { i32, i32 } %idx, 0
  %np = getelementptr %struct.CurvePages, ptr %pages, i64 0, i32 1
  %cp = getelementptr %struct.CurvePages, ptr %pages, i64 0, i32 2
  %n0 = load i32, ptr %np, align 4
  %ok = icmp ult i32 %b, %n0
  br i1 %ok, label %done, label %add
add:
  %n = phi i32 [ %n0, %entry ], [ %next, %commit ]
  %cap = load i32, ptr %cp, align 4
  %old = load ptr, ptr %pages, align 8
  %full = icmp eq i32 %n, %cap
  br i1 %full, label %grow, label %allocate
grow:
  %double = shl i32 %cap, 1
  %empty = icmp eq i32 %cap, 0
  %newcap = select i1 %empty, i32 4, i32 %double
  %cap64 = zext i32 %newcap to i64
  %bytes = shl i64 %cap64, 3
  %new = call ptr @lml_realloc(ptr %old, i64 %bytes)
  %bad = icmp eq ptr %new, null
  br i1 %bad, label %fail, label %publish
publish:
  store ptr %new, ptr %pages, align 8
  store i32 %newcap, ptr %cp, align 4
  br label %allocate
allocate:
  %dir = phi ptr [ %old, %add ], [ %new, %publish ]
  %first = icmp eq i32 %n, 0
  %bits = select i1 %first, i32 8, i32 %shift
  %bits64 = zext i32 %bits to i64
  %size = shl i64 %stride, %bits64
  %page = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %oom = icmp eq ptr %page, null
  br i1 %oom, label %fail, label %commit
commit:
  %slot = getelementptr ptr, ptr %dir, i32 %n
  store ptr %page, ptr %slot, align 8
  %next = add i32 %n, 1
  store i32 %next, ptr %np, align 4
  %more = icmp ult i32 %n, %b
  br i1 %more, label %add, label %done
fail:
  ret i1 false
done:
  ret i1 true
}

define dso_local void @pbrt_curve_store_free(ptr %handle) nounwind {
entry:
  %empty = icmp eq ptr %handle, null
  br i1 %empty, label %done, label %start
start:
  %store = getelementptr i8, ptr %handle, i64 -1
  br label %stream
stream:
  %s = phi i32 [ 0, %start ], [ %s1, %end ]
  %pages = getelementptr %struct.CurvePages, ptr %store, i32 %s
  %dir = load ptr, ptr %pages, align 8
  %np = getelementptr %struct.CurvePages, ptr %pages, i64 0, i32 1
  %n = load i32, ptr %np, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %stream ], [ %i1, %free ]
  %stop = icmp eq i32 %i, %n
  br i1 %stop, label %end, label %free
free:
  %p = getelementptr ptr, ptr %dir, i32 %i
  %page = load ptr, ptr %p, align 8
  call void @lml_free(ptr %page)
  %i1 = add i32 %i, 1
  br label %loop
end:
  call void @lml_free(ptr %dir)
  %s1 = add i32 %s, 1
  %last = icmp eq i32 %s1, 3
  br i1 %last, label %release, label %stream
release:
  %head = getelementptr %struct.CurveStore, ptr %store, i64 0, i32 2
  %xf = load ptr, ptr %head, align 8
  br label %xf_loop
xf_loop:
  %cur = phi ptr [ %xf, %release ], [ %next, %xf_free ]
  %null = icmp eq ptr %cur, null
  br i1 %null, label %finish, label %xf_free
xf_free:
  %link = getelementptr %struct.CurveXf, ptr %cur, i64 0, i32 1
  %next = load ptr, ptr %link, align 8
  call void @lml_free(ptr %cur)
  br label %xf_loop
finish:
  call void @lml_free(ptr %store)
  br label %done
done:
  ret void
}

; Reserve the full run before publishing any IDs. The parser limits depth
; to seven. The same representation also handles deeper paths across pages,
; up to the 30-bit ID limit in HotCurve. Never shift an unchecked depth.
define dso_local i32 @pbrt_curve_append(ptr %ap, ptr %np, ptr %parent_count, ptr %curve, i32 %depth) nounwind {
entry:
  %invalid = icmp ugt i32 %depth, 30
  br i1 %invalid, label %fail, label %check
check:
  %first = load i32, ptr %np, align 4
  %count = shl i32 1, %depth
  %limit = sub i32 1073741824, %count
  %overflow = icmp ugt i32 %first, %limit
  br i1 %overflow, label %fail, label %lookup
lookup:
  %handle = load ptr, ptr %ap, align 8
  %empty = icmp eq ptr %handle, null
  %old = getelementptr i8, ptr %handle, i64 -1
  br i1 %empty, label %init, label %reserve
init:
  %new = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 ptrtoint (ptr getelementptr (%struct.CurveStore, ptr null, i64 1) to i64))
  %oom = icmp eq ptr %new, null
  br i1 %oom, label %fail, label %publish
publish:
  %tag = getelementptr i8, ptr %new, i64 1
  store ptr %tag, ptr %ap, align 8
  br label %reserve
reserve:
  %store = phi ptr [ %old, %lookup ], [ %new, %publish ]
  %refs = getelementptr %struct.CurvePages, ptr %store, i64 1
  %pid = load i32, ptr %parent_count, align 4
  %end = add i32 %first, %count
  %last = sub i32 %end, 1
  %pok = call i1 @curve_reserve(ptr %store, i32 %pid, i32 15, i64 ptrtoint (ptr getelementptr (%struct.CurveParent, ptr null, i64 1) to i64))
  %sok = call i1 @curve_reserve(ptr %refs, i32 %last, i32 19, i64 4)
  %ok = and i1 %pok, %sok
  br i1 %ok, label %transform, label %fail
transform:
  ; Share a stable transform across consecutive parents. Compare raw bytes
  ; so that signed zero and the separately rounded inverse are preserved.
  %xp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 18
  %src = load ptr, ptr %xp, align 4
  %head = getelementptr %struct.CurveStore, ptr %store, i64 0, i32 2
  %prev = load ptr, ptr %head, align 8
  %no_xf = icmp eq ptr %src, null
  br i1 %no_xf, label %type, label %check_prev
check_prev:
  %initial = icmp eq ptr %prev, null
  br i1 %initial, label %create, label %compare
compare:
  %k = phi i64 [ 0, %check_prev ], [ %k1, %advance ]
  %a = getelementptr i64, ptr %prev, i64 %k
  %b = getelementptr i64, ptr %src, i64 %k
  %av = load i64, ptr %a, align 4
  %bv = load i64, ptr %b, align 4
  %same = icmp eq i64 %av, %bv
  br i1 %same, label %advance, label %create
advance:
  %k1 = add i64 %k, 1
  %bytes = shl i64 %k1, 3
  %equal = icmp eq i64 %bytes, ptrtoint (ptr getelementptr ([32 x float], ptr null, i64 1) to i64)
  br i1 %equal, label %type, label %compare
create:
  %xf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 ptrtoint (ptr getelementptr (%struct.CurveXf, ptr null, i64 1) to i64))
  %bad = icmp eq ptr %xf, null
  br i1 %bad, label %fail, label %copy_xf
copy_xf:
  call void @llvm.memcpy.p0.p0.i64(ptr %xf, ptr %src, i64 ptrtoint (ptr getelementptr ([32 x float], ptr null, i64 1) to i64), i1 false)
  %next = getelementptr %struct.CurveXf, ptr %xf, i64 0, i32 1
  store ptr %prev, ptr %next, align 8
  store ptr %xf, ptr %head, align 8
  br label %type
type:
  %owned = phi ptr [ null, %transform ], [ %prev, %advance ], [ %xf, %copy_xf ]
  %tp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %ct = load i32, ptr %tp, align 4
  %kind = and i32 %ct, 3
  %ribbon = icmp eq i32 %kind, 2
  br i1 %ribbon, label %normals, label %parent
normals:
  %ribs = getelementptr %struct.CurvePages, ptr %store, i64 2
  %nrp = getelementptr %struct.CurveStore, ptr %store, i64 0, i32 1
  %nr = load i32, ptr %nrp, align 4
  %rok = call i1 @curve_reserve(ptr %ribs, i32 %nr, i32 16, i64 ptrtoint (ptr getelementptr (%struct.CurveRibbon, ptr null, i64 1) to i64))
  br i1 %rok, label %copy_normals, label %fail
copy_normals:
  %r = call ptr @curve_slot(ptr %ribs, i32 %nr, i32 16, i64 ptrtoint (ptr getelementptr (%struct.CurveRibbon, ptr null, i64 1) to i64))
  %norm = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 8
  call void @llvm.memcpy.p0.p0.i64(ptr %r, ptr %norm, i64 ptrtoint (ptr getelementptr (%struct.CurveRibbon, ptr null, i64 1) to i64), i1 false)
  %nr1 = add i32 %nr, 1
  store i32 %nr1, ptr %nrp, align 4
  br label %parent
parent:
  %rid = phi i32 [ -1, %type ], [ %nr, %copy_normals ]
  %p = call ptr @curve_slot(ptr %store, i32 %pid, i32 15, i64 ptrtoint (ptr getelementptr (%struct.CurveParent, ptr null, i64 1) to i64))
  %meta = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 1
  %ip = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 2
  %dp = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 3
  %rp = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 4
  call void @llvm.memcpy.p0.p0.i64(ptr %p, ptr %curve, i64 ptrtoint (ptr getelementptr (%struct.CurveHead, ptr null, i64 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %meta, ptr %tp, i64 24, i1 false)
  %parent_xf = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 5
  store ptr %owned, ptr %parent_xf, align 4
  store i32 %first, ptr %ip, align 4
  store i32 %depth, ptr %dp, align 4
  store i32 %rid, ptr %rp, align 4
  br label %segments
segments:
  %i = phi i32 [ %first, %parent ], [ %i1, %segments ]
  %ref = call ptr @curve_slot(ptr %refs, i32 %i, i32 19, i64 4)
  store i32 %pid, ptr %ref, align 4
  %i1 = add i32 %i, 1
  %more = icmp ult i32 %i1, %end
  br i1 %more, label %segments, label %done
done:
  %pid1 = add i32 %pid, 1
  store i32 %pid1, ptr %parent_count, align 4
  store i32 %end, ptr %np, align 4
  ret i32 %first
fail:
  ret i32 -1
}

; Resolve the original parent with its dyadic parameter interval.
define dso_local ptr @pbrt_curve_resolve(ptr %base, i64 %index, ptr %dst) nounwind memory(argmem: readwrite) {
entry:
  %addr = ptrtoint ptr %base to i64
  %tag = trunc i64 %addr to i1
  br i1 %tag, label %lookup, label %raw
raw:
  %direct = getelementptr %struct.PbrtCurve, ptr %base, i64 %index
  ret ptr %direct
lookup:
  %store = getelementptr i8, ptr %base, i64 -1
  %refs = getelementptr %struct.CurvePages, ptr %store, i64 1
  %id = trunc i64 %index to i32
  %ref = call ptr @curve_slot(ptr %refs, i32 %id, i32 19, i64 4)
  %pid = load i32, ptr %ref, align 4
  %parent = call ptr @curve_slot(ptr %store, i32 %pid, i32 15, i64 ptrtoint (ptr getelementptr (%struct.CurveParent, ptr null, i64 1) to i64))
  %meta = getelementptr %struct.CurveParent, ptr %parent, i64 0, i32 1
  %ip = getelementptr %struct.CurveParent, ptr %parent, i64 0, i32 2
  %dp = getelementptr %struct.CurveParent, ptr %parent, i64 0, i32 3
  %rp = getelementptr %struct.CurveParent, ptr %parent, i64 0, i32 4
  %first = load i32, ptr %ip, align 4
  %depth = load i32, ptr %dp, align 4
  %rid = load i32, ptr %rp, align 4
  %path = sub i32 %id, %first
  %tp = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 12
  call void @llvm.memcpy.p0.p0.i64(ptr %tp, ptr %meta, i64 24, i1 false)
  %ribbon = icmp sge i32 %rid, 0
  br i1 %ribbon, label %normals, label %init
normals:
  %ribs = getelementptr %struct.CurvePages, ptr %store, i64 2
  %r = call ptr @curve_slot(ptr %ribs, i32 %rid, i32 16, i64 ptrtoint (ptr getelementptr (%struct.CurveRibbon, ptr null, i64 1) to i64))
  %norm = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 8
  call void @llvm.memcpy.p0.p0.i64(ptr %norm, ptr %r, i64 ptrtoint (ptr getelementptr (%struct.CurveRibbon, ptr null, i64 1) to i64), i1 false)
  br label %init
init:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %parent, i64 ptrtoint (ptr getelementptr (%struct.CurveHead, ptr null, i64 1) to i64), i1 false)
  %xfp = getelementptr %struct.CurveParent, ptr %parent, i64 0, i32 5
  %xf = load ptr, ptr %xfp, align 4
  %out_xf = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 18
  store ptr %xf, ptr %out_xf, align 4
  %n = shl i32 1, %depth
  %count = uitofp i32 %n to float
  %path1 = add i32 %path, 1
  %a = uitofp i32 %path to float
  %b = uitofp i32 %path1 to float
  %u0 = fdiv float %a, %count
  %u1 = fdiv float %b, %count
  %f6 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 7
  store float %u0, ptr %f6, align 4
  store float %u1, ptr %f7, align 4
  ret ptr %dst
}

define internal %struct.Vec3f @eval_cubic_deriv_vals(%struct.Vec3f %p0, %struct.Vec3f %p1, %struct.Vec3f %p2, %struct.Vec3f %p3, float %u, ptr noalias writeonly captures(none) %out_d) nounwind memory(argmem: write) alwaysinline {
entry:
  %a0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p0, %struct.Vec3f %p1)
  %a1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p1, %struct.Vec3f %p2)
  %a2 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p2, %struct.Vec3f %p3)
  %b0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %a0, %struct.Vec3f %a1)
  %b1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %a1, %struct.Vec3f %a2)
  %has_d = icmp ne ptr %out_d, null
  br i1 %has_d, label %comp_d, label %fin
comp_d:
  %df = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b1, %struct.Vec3f %b0)
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %df)
  %gt0 = fcmp ogt float %l2, 0.0
  %d3 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %df, float 3.0)
  %fb = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p3, %struct.Vec3f %p0)
  %dv = select i1 %gt0, %struct.Vec3f %d3, %struct.Vec3f %fb
  store %struct.Vec3f %dv, ptr %out_d, align 4
  br label %fin
fin:
  %pt = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %b0, %struct.Vec3f %b1)
  ret %struct.Vec3f %pt
}

; ============================================================================
; Curve Bounds
; ============================================================================

define dso_local %struct.Bounds3f @pbrt_curve_bounds(ptr readonly captures(none) %curve) nounwind memory(argmem: read) {
entry:
  %seg = alloca [4 x %struct.Vec3f], align 4
  %f4 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 7
  %f12 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %w0 = load float, ptr %f4, align 4
  %w1 = load float, ptr %f5, align 4
  %u0 = load float, ptr %f6, align 4
  %u1 = load float, ptr %f7, align 4
  %ct_raw = load i32, ptr %f12, align 4
  %pre_b = and i32 %ct_raw, 256
  %is_pre = icmp ne i32 %pre_b, 0
  %u0z = fcmp oeq float %u0, 0.0
  %u1o = fcmp oeq float %u1, 1.0
  %full_u = and i1 %u0z, %u1o
  %skip_b = or i1 %is_pre, %full_u
  br i1 %skip_b, label %use_direct, label %do_blos
do_blos:
  call void @cubic_subseg(ptr %curve, float %u0, float %u1, ptr %seg)
  br label %use_direct
use_direct:
  %src = phi ptr [ %curve, %entry ], [ %seg, %do_blos ]
  %s0 = load %struct.Vec3f, ptr %src, align 4
  %p1 = getelementptr %struct.Vec3f, ptr %src, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %src, i64 2
  %p3 = getelementptr %struct.Vec3f, ptr %src, i64 3
  %s1 = load %struct.Vec3f, ptr %p1, align 4
  %s2 = load %struct.Vec3f, ptr %p2, align 4
  %s3 = load %struct.Vec3f, ptr %p3, align 4

  %x0 = extractvalue %struct.Vec3f %s0, 0
  %y0 = extractvalue %struct.Vec3f %s0, 1
  %z0 = extractvalue %struct.Vec3f %s0, 2
  %x1 = extractvalue %struct.Vec3f %s1, 0
  %y1 = extractvalue %struct.Vec3f %s1, 1
  %z1 = extractvalue %struct.Vec3f %s1, 2
  %x2 = extractvalue %struct.Vec3f %s2, 0
  %y2 = extractvalue %struct.Vec3f %s2, 1
  %z2 = extractvalue %struct.Vec3f %s2, 2
  %x3 = extractvalue %struct.Vec3f %s3, 0
  %y3 = extractvalue %struct.Vec3f %s3, 1
  %z3 = extractvalue %struct.Vec3f %s3, 2

  %mnx01 = call float @llvm.minnum.f32(float %x0, float %x1)
  %mnx23 = call float @llvm.minnum.f32(float %x2, float %x3)
  %mnx0 = call float @llvm.minnum.f32(float %mnx01, float %mnx23)
  %mny01 = call float @llvm.minnum.f32(float %y0, float %y1)
  %mny23 = call float @llvm.minnum.f32(float %y2, float %y3)
  %mny0 = call float @llvm.minnum.f32(float %mny01, float %mny23)
  %mnz01 = call float @llvm.minnum.f32(float %z0, float %z1)
  %mnz23 = call float @llvm.minnum.f32(float %z2, float %z3)
  %mnz0 = call float @llvm.minnum.f32(float %mnz01, float %mnz23)

  %mxx01 = call float @llvm.maxnum.f32(float %x0, float %x1)
  %mxx23 = call float @llvm.maxnum.f32(float %x2, float %x3)
  %mxx0 = call float @llvm.maxnum.f32(float %mxx01, float %mxx23)
  %mxy01 = call float @llvm.maxnum.f32(float %y0, float %y1)
  %mxy23 = call float @llvm.maxnum.f32(float %y2, float %y3)
  %mxy0 = call float @llvm.maxnum.f32(float %mxy01, float %mxy23)
  %mxz01 = call float @llvm.maxnum.f32(float %z0, float %z1)
  %mxz23 = call float @llvm.maxnum.f32(float %z2, float %z3)
  %mxz0 = call float @llvm.maxnum.f32(float %mxz01, float %mxz23)

  %wa.om = fsub float 1.0, %u0
  %wa.a = fmul float %wa.om, %w0
  %wa.b = fmul float %u0, %w1
  %wa = fadd float %wa.a, %wa.b
  %wb.om = fsub float 1.0, %u1
  %wb.a = fmul float %wb.om, %w0
  %wb.b = fmul float %u1, %w1
  %wb = fadd float %wb.a, %wb.b
  %wm = call float @llvm.maxnum.f32(float %wa, float %wb)
  %hw = fmul float %wm, 0.5

  %mnx = fsub float %mnx0, %hw
  %mny = fsub float %mny0, %hw
  %mnz = fsub float %mnz0, %hw
  %mxx = fadd float %mxx0, %hw
  %mxy = fadd float %mxy0, %hw
  %mxz = fadd float %mxz0, %hw

  %vn0 = insertvalue %struct.Vec3f poison, float %mnx, 0
  %vn1 = insertvalue %struct.Vec3f %vn0, float %mny, 1
  %vn = insertvalue %struct.Vec3f %vn1, float %mnz, 2
  %vx0 = insertvalue %struct.Vec3f poison, float %mxx, 0
  %vx1 = insertvalue %struct.Vec3f %vx0, float %mxy, 1
  %vx = insertvalue %struct.Vec3f %vx1, float %mxz, 2
  %r0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %vn, 0
  %r1 = insertvalue %struct.Bounds3f %r0, %struct.Vec3f %vx, 1
  %xp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 18
  %xf = load ptr, ptr %xp, align 4
  %direct = icmp eq ptr %xf, null
  br i1 %direct, label %done, label %transform
transform:
  %world = call %struct.Bounds3f @pbrt_xform_apply_bounds(ptr %xf, %struct.Bounds3f %r1)
  ret %struct.Bounds3f %world
done:
  ret %struct.Bounds3f %r1
}

; ============================================================================
; Iterative subdivision in ray space. All stack intervals use parent u.
; A null distance output requests a shadow test with identical hit criteria.
; ============================================================================
define internal float @curve_lerp(float %u, float %a, float %b) nounwind memory(none) alwaysinline {
  %om = fsub float 1.0, %u
  %x = fmul float %om, %a
  %y = fmul float %u, %b
  %v = fadd float %x, %y
  ret float %v
}

define internal i32 @curve_subdiv_hot(<4 x float> %rx, <4 x float> %ry, <4 x float> %rz, ptr readonly captures(none) %curve, %struct.Vec3f %dir, float %ray_len, float %tmax_in, float %ray_scale, float %offset, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_local, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind noinline cold memory(argmem: readwrite) {
entry:
  %leaf_d = alloca %struct.Vec3f, align 4
  %st_x = alloca [12 x <4 x float>], align 16
  %st_y = alloca [12 x <4 x float>], align 16
  %st_z = alloca [12 x <4 x float>], align 16
  %st_s0 = alloca [12 x float], align 4
  %st_s1 = alloca [12 x float], align 4
  %st_wa = alloca [12 x float], align 4
  %st_wb = alloca [12 x float], align 4
  %st_dep = alloca [12 x i32], align 4
  %pw0 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 4
  %pw1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 5
  %pu0 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 6
  %pu1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 7
  %w0 = load float, ptr %pw0, align 4
  %w1 = load float, ptr %pw1, align 4
  %u0 = load float, ptr %pu0, align 4
  %u1 = load float, ptr %pu1, align 4
  %wa = call float @curve_lerp(float %u0, float %w0, float %w1)
  %wb = call float @curve_lerp(float %u1, float %w0, float %w1)

  ; Vectorized L0 = max_{i in 0..1, c in x..z} |cp[i].c - 2*cp[i+1].c + cp[i+2].c|
  %n2_4 = call <4 x float> @splat4(float -2.0)
  %p0xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %p1xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 1, i32 2, i32 5, i32 6>
  %p2xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %dxy.mul = fmul <4 x float> %n2_4, %p1xy
  %sxy = fadd <4 x float> %p0xy, %dxy.mul
  %dxy = fadd <4 x float> %sxy, %p2xy
  %axy = call <4 x float> @llvm.fabs.v4f32(<4 x float> %dxy)

  %p0z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 0, i32 1>
  %p1z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 1, i32 2, i32 1, i32 2>
  %p2z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 2, i32 3>
  %dzv.mul = fmul <4 x float> %n2_4, %p1z
  %szv = fadd <4 x float> %p0z, %dzv.mul
  %dzv = fadd <4 x float> %szv, %p2z
  %azv = call <4 x float> @llvm.fabs.v4f32(<4 x float> %dzv)

  %mall = call <4 x float> @vmax4(<4 x float> %axy, <4 x float> %azv)
  %L0 = call float @hmax4(<4 x float> %mall)

  %width = call float @fmax_s(float %w0, float %w1)
  %eps = fmul float %width, f0x3D4CCCCD
  %den = fmul float %eps, 8.0
  %num = fmul float %L0, f0x4107C3B6
  %arg = fdiv float %num, %den
  %gt1 = fcmp ogt float %arg, 1.0
  br i1 %gt1, label %do_l2, label %init_stack

do_l2:
  %bits = bitcast float %arg to i32
  %exp_b = lshr i32 %bits, 23
  %e_raw = sub i32 %exp_b, 127
  %sig_b = and i32 %bits, 8388607
  %rnd_up = icmp sge i32 %sig_b, 3474675 ; 0x3504F3 = (sqrt(2)-1)*2^23
  %l2i = select i1 %rnd_up, i32 1, i32 0
  %l2v = add i32 %e_raw, %l2i
  %r0_d = ashr i32 %l2v, 1
  %lt0 = icmp slt i32 %r0_d, 0
  %c0_d = select i1 %lt0, i32 0, i32 %r0_d
  %gt10 = icmp sgt i32 %c0_d, 10
  %md_c = select i1 %gt10, i32 10, i32 %c0_d
  br label %init_stack

init_stack:
  %max_depth = phi i32 [ 0, %entry ], [ %md_c, %do_l2 ]
  %kindp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %kind = load i32, ptr %kindp, align 4
  %ctype = and i32 %kind, 3
  %is_rib = icmp eq i32 %ctype, 2
  %is_shadow = icmp eq ptr %out_t, null
  br label %node_eval

node_eval:
  %sp = phi i32 [ 0, %init_stack ], [ %sp_pop, %pop_next ], [ %sp_sub, %sub_go0 ], [ %sp_sub1, %sub_go1 ]
  %cx = phi <4 x float> [ %rx, %init_stack ], [ %pop_x, %pop_next ], [ %lx, %sub_go0 ], [ %rx_s, %sub_go1 ]
  %cy = phi <4 x float> [ %ry, %init_stack ], [ %pop_y, %pop_next ], [ %ly, %sub_go0 ], [ %ry_s, %sub_go1 ]
  %cz = phi <4 x float> [ %rz, %init_stack ], [ %pop_z, %pop_next ], [ %lz, %sub_go0 ], [ %rz_s, %sub_go1 ]
  %s0 = phi float [ %u0, %init_stack ], [ %pop_s0, %pop_next ], [ %s0, %sub_go0 ], [ %smid, %sub_go1 ]
  %s1 = phi float [ %u1, %init_stack ], [ %pop_s1, %pop_next ], [ %smid, %sub_go0 ], [ %s1, %sub_go1 ]
  %w_a = phi float [ %wa, %init_stack ], [ %pop_wa, %pop_next ], [ %w_a, %sub_go0 ], [ %wmid, %sub_go1 ]
  %w_b = phi float [ %wb, %init_stack ], [ %pop_wb, %pop_next ], [ %wmid, %sub_go0 ], [ %w_b, %sub_go1 ]
  %dep = phi i32 [ %max_depth, %init_stack ], [ %pop_dep, %pop_next ], [ %dm1, %sub_go0 ], [ %dm1, %sub_go1 ]
  %tmax_cur = phi float [ %tmax_in, %init_stack ], [ %tmax_pop, %pop_next ], [ %tmax_cur, %sub_go0 ], [ %tmax_cur, %sub_go1 ]
  %hit_any = phi i32 [ 0, %init_stack ], [ %hit_pop, %pop_next ], [ %hit_any, %sub_go0 ], [ %hit_any, %sub_go1 ]
  %best_s = phi float [ 0.0, %init_stack ], [ %bs_pop, %pop_next ], [ %best_s, %sub_go0 ], [ %best_s, %sub_go1 ]
  %best_v = phi float [ 0.0, %init_stack ], [ %bv_pop, %pop_next ], [ %best_v, %sub_go0 ], [ %best_v, %sub_go1 ]
  %best_hw = phi float [ 0.0, %init_stack ], [ %bhw_pop, %pop_next ], [ %best_hw, %sub_go0 ], [ %best_hw, %sub_go1 ]
  %best_nhit = phi %struct.Vec3f [ zeroinitializer, %init_stack ], [ %bnh_pop, %pop_next ], [ %best_nhit, %sub_go0 ], [ %best_nhit, %sub_go1 ]

  %do_sub = icmp sgt i32 %dep, 0
  br i1 %do_sub, label %subdivide, label %leaf

subdivide:
  %px = call %struct.V4Pair @subdiv_v4(<4 x float> %cx)
  %py = call %struct.V4Pair @subdiv_v4(<4 x float> %cy)
  %pz = call %struct.V4Pair @subdiv_v4(<4 x float> %cz)
  %lx = extractvalue %struct.V4Pair %px, 0
  %rx_s = extractvalue %struct.V4Pair %px, 1
  %ly = extractvalue %struct.V4Pair %py, 0
  %ry_s = extractvalue %struct.V4Pair %py, 1
  %lz = extractvalue %struct.V4Pair %pz, 0
  %rz_s = extractvalue %struct.V4Pair %pz, 1

  %smid0 = fadd float %s0, %s1
  %smid = fmul float %smid0, 0.5
  %wmid = call float @curve_lerp(float %smid, float %w0, float %w1)
  %dm1 = sub nuw nsw i32 %dep, 1

  %wm0 = call float @fmax_s(float %w_a, float %wmid)
  %hw0 = fmul float %wm0, 0.5
  %wm1 = call float @fmax_s(float %wmid, float %w_b)
  %hw1 = fmul float %wm1, 0.5

  %ov0 = call i1 @cp4_overlaps_ray_v4(<4 x float> %lx, <4 x float> %ly, <4 x float> %lz, float %hw0, float %ray_len, float %ray_scale, float %tmax_in)
  %ov1 = call i1 @cp4_overlaps_ray_v4(<4 x float> %rx_s, <4 x float> %ry_s, <4 x float> %rz_s, float %hw1, float %ray_len, float %ray_scale, float %tmax_in)
  br i1 %ov0, label %sub_chk_push1, label %sub_only1

sub_chk_push1:
  br i1 %ov1, label %push_seg1, label %sub_go0

push_seg1:
  %sp64 = zext nneg i32 %sp to i64
  %pxp = getelementptr inbounds [12 x <4 x float>], ptr %st_x, i64 0, i64 %sp64
  %pyp = getelementptr inbounds [12 x <4 x float>], ptr %st_y, i64 0, i64 %sp64
  %pzp = getelementptr inbounds [12 x <4 x float>], ptr %st_z, i64 0, i64 %sp64
  %ps0p = getelementptr inbounds [12 x float], ptr %st_s0, i64 0, i64 %sp64
  %ps1p = getelementptr inbounds [12 x float], ptr %st_s1, i64 0, i64 %sp64
  %pwap = getelementptr inbounds [12 x float], ptr %st_wa, i64 0, i64 %sp64
  %pwbp = getelementptr inbounds [12 x float], ptr %st_wb, i64 0, i64 %sp64
  %pdp = getelementptr inbounds [12 x i32], ptr %st_dep, i64 0, i64 %sp64
  store <4 x float> %rx_s, ptr %pxp, align 16
  store <4 x float> %ry_s, ptr %pyp, align 16
  store <4 x float> %rz_s, ptr %pzp, align 16
  store float %smid, ptr %ps0p, align 4
  store float %s1, ptr %ps1p, align 4
  store float %wmid, ptr %pwap, align 4
  store float %w_b, ptr %pwbp, align 4
  store i32 %dm1, ptr %pdp, align 4
  %sp_inc = add nuw nsw i32 %sp, 1
  br label %sub_go0

sub_go0:
  %sp_sub = phi i32 [ %sp, %sub_chk_push1 ], [ %sp_inc, %push_seg1 ]
  br label %node_eval

sub_only1:
  br i1 %ov1, label %sub_go1, label %pop_chk

sub_go1:
  %sp_sub1 = add i32 %sp, 0
  br label %node_eval

leaf:
  ; Keep axial distances in object units. Scale just the transverse
  ; coordinates and width when products would overflow or underflow.
  %abs_x = call <4 x float> @llvm.fabs.v4f32(<4 x float> %cx)
  %abs_y = call <4 x float> @llvm.fabs.v4f32(<4 x float> %cy)
  %abs_xy = call <4 x float> @vmax4(<4 x float> %abs_x, <4 x float> %abs_y)
  %span = call float @hmax4(<4 x float> %abs_xy)
  %extent = call float @fmax_s(float %span, float %width)
  %plane_scale = call float @pbrt_geometry_scale(float %extent)
  %rescale = fcmp one float %plane_scale, 1.0
  br i1 %rescale, label %scale_xy, label %endpoints

scale_xy:
  %scales = call <4 x float> @splat4(float %plane_scale)
  %xs = fdiv <4 x float> %cx, %scales
  %ys = fdiv <4 x float> %cy, %scales
  br label %endpoints

endpoints:
  %px_leaf = phi <4 x float> [ %cx, %leaf ], [ %xs, %scale_xy ]
  %py_leaf = phi <4 x float> [ %cy, %leaf ], [ %ys, %scale_xy ]
  %c0x = extractelement <4 x float> %px_leaf, i32 0
  %c1x = extractelement <4 x float> %px_leaf, i32 1
  %c2x = extractelement <4 x float> %px_leaf, i32 2
  %c3x = extractelement <4 x float> %px_leaf, i32 3
  %c0y = extractelement <4 x float> %py_leaf, i32 0
  %c1y = extractelement <4 x float> %py_leaf, i32 1
  %c2y = extractelement <4 x float> %py_leaf, i32 2
  %c3y = extractelement <4 x float> %py_leaf, i32 3

  %dy0 = fsub float %c1y, %c0y
  %nc0y = fneg float %c0y
  %dx0_e = fsub float %c0x, %c1x
  %e0a = fmul float %dy0, %nc0y
  %edge0.mul = fmul float %c0x, %dx0_e
  %edge0 = fadd float %e0a, %edge0.mul
  %lt_e0 = fcmp ult float %edge0, 0.0
  br i1 %lt_e0, label %pop_chk, label %chk_e1

chk_e1:
  %dy1 = fsub float %c2y, %c3y
  %nc3y = fneg float %c3y
  %dx1_e = fsub float %c3x, %c2x
  %e1a = fmul float %dy1, %nc3y
  %edge1.mul = fmul float %c3x, %dx1_e
  %edge1 = fadd float %e1a, %edge1.mul
  %lt_e1 = fcmp ult float %edge1, 0.0
  br i1 %lt_e1, label %pop_chk, label %proj_w

proj_w:
  %sx = fsub float %c3x, %c0x
  %sy = fsub float %c3y, %c0y
  %sx2 = fmul float %sx, %sx
  %denom.mul = fmul float %sy, %sy
  %denom = fadd float %sx2, %denom.mul
  %dz_l = fcmp ule float %denom, 0.0
  br i1 %dz_l, label %pop_chk, label %eval_hit

eval_hit:
  %nc0x = fneg float %c0x
  ; v4 Dot(Vector2f, Vector2f) compensates the two products.
  %wn = call float @pbrt_sum_of_products(float %nc0x, float %sx, float %nc0y, float %sy)
  %w = fdiv float %wn, %denom
  %w_ge0 = fcmp oge float %w, 0.0
  %wc0 = select i1 %w_ge0, float %w, float 0.0
  %w_le1 = fcmp ole float %wc0, 1.0
  %wc = select i1 %w_le1, float %wc0, float 1.0
  %s_raw = call float @curve_lerp(float %w, float %s0, float %s1)
  %s_hit = call float @pbrt_clampf(float %s_raw, float %s0, float %s1)
  %hw_raw = call float @curve_lerp(float %s_hit, float %w0, float %w1)
  br i1 %is_rib, label %rib_w, label %chk_dist

rib_w:
  %n0p = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 8
  %n1p = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 9
  %nap = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 10
  %isp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 11
  %n0 = load %struct.Vec3f, ptr %n0p, align 4
  %n1 = load %struct.Vec3f, ptr %n1p, align 4
  %na = load float, ptr %nap, align 4
  %inv_sa = load float, ptr %isp, align 4
  %na_z = fcmp oeq float %na, 0.0
  br i1 %na_z, label %rib_scale, label %rib_slerp

rib_slerp:
  %omu = fsub float 1.0, %s_hit
  %a0_s = fmul float %omu, %na
  %a1_s = fmul float %s_hit, %na
  %s0_r = call float @pbrt_cpu_sinf(float %a0_s)
  %s1_r = call float @pbrt_cpu_sinf(float %a1_s)
  %s0_sc = fmul float %s0_r, %inv_sa
  %s1_sc = fmul float %s1_r, %inv_sa
  %rn0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n0, float %s0_sc)
  %rn1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n1, float %s1_sc)
  %rns = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rn0, %struct.Vec3f %rn1)
  br label %rib_scale

rib_scale:
  %nhit_r = phi %struct.Vec3f [ %n0, %rib_w ], [ %rns, %rib_slerp ]
  %cf_r = call float @pbrt_abs_dot_normal(%struct.Vec3f %dir, %struct.Vec3f %nhit_r)
  %project = fdiv float %cf_r, %ray_len
  %hw_rib = fmul float %hw_raw, %project
  br label %chk_dist

chk_dist:
  %hit_w = phi float [ %hw_raw, %eval_hit ], [ %hw_rib, %rib_scale ]
  %nhit = phi %struct.Vec3f [ zeroinitializer, %eval_hit ], [ %nhit_r, %rib_scale ]
  %plane_width = fdiv float %hit_w, %plane_scale
  %hw_bad = fcmp ule float %plane_width, 0.0
  br i1 %hw_bad, label %pop_chk, label %eval_xy

eval_xy:
  %c0z = extractelement <4 x float> %cz, i32 0
  %leaf0 = call %struct.Vec3f @pbrt_vec3_make(float %c0x, float %c0y, float %c0z)
  %c1z = extractelement <4 x float> %cz, i32 1
  %leaf1 = call %struct.Vec3f @pbrt_vec3_make(float %c1x, float %c1y, float %c1z)
  %c2z = extractelement <4 x float> %cz, i32 2
  %leaf2 = call %struct.Vec3f @pbrt_vec3_make(float %c2x, float %c2y, float %c2z)
  %c3z = extractelement <4 x float> %cz, i32 3
  %leaf3 = call %struct.Vec3f @pbrt_vec3_make(float %c3x, float %c3y, float %c3z)
  %pc = call %struct.Vec3f @eval_cubic_deriv_vals(%struct.Vec3f %leaf0, %struct.Vec3f %leaf1, %struct.Vec3f %leaf2, %struct.Vec3f %leaf3, float %wc, ptr %leaf_d)
  %pcx = extractvalue %struct.Vec3f %pc, 0
  %pcy = extractvalue %struct.Vec3f %pc, 1
  %pcx2 = fmul float %pcx, %pcx
  %dist2.mul = fmul float %pcy, %pcy
  %dist2 = fadd float %pcx2, %dist2.mul
  %hit_w2 = fmul float %plane_width, %plane_width
  %r2_lim = fmul float %hit_w2, 0.25
  %too_wide = fcmp ugt float %dist2, %r2_lim
  br i1 %too_wide, label %pop_chk, label %chk_z

chk_z:
  %pcz = extractvalue %struct.Vec3f %pc, 2
  %t_hit = fdiv float %pcz, %ray_len
  %unscaled = fdiv float %t_hit, %ray_scale
  %z_lt0 = fcmp ult float %pcz, 0.0
  %z_gt = fcmp ugt float %unscaled, %tmax_in
  %z_bad = or i1 %z_lt0, %z_gt
  br i1 %z_bad, label %pop_chk, label %got_hit

got_hit:
  br i1 %is_shadow, label %ret_one, label %record_best

record_best:
  %farther = fcmp ugt float %t_hit, %tmax_cur
  %have_hit = icmp ne i32 %hit_any, 0
  %worse = and i1 %farther, %have_hit
  br i1 %worse, label %pop_chk, label %update_best

update_best:
  %dp = load %struct.Vec3f, ptr %leaf_d, align 4
  %dpx = extractvalue %struct.Vec3f %dp, 0
  %dpy = extractvalue %struct.Vec3f %dp, 1
  %dist = call float @llvm.sqrt.f32(float %dist2)
  %npcy = fneg float %pcy
  %ef0 = fmul float %dpx, %npcy
  %ef.mul = fmul float %pcx, %dpy
  %ef = fadd float %ef0, %ef.mul
  %dw_r = fdiv float %dist, %plane_width
  %v_pos = fadd float 0.5, %dw_r
  %v_neg = fsub float 0.5, %dw_r
  %ef_pos = fcmp ogt float %ef, 0.0
  %v_hit = select i1 %ef_pos, float %v_pos, float %v_neg
  br label %pop_chk

pop_chk:
  %tmax_pop = phi float [ %tmax_cur, %sub_only1 ], [ %tmax_cur, %endpoints ], [ %tmax_cur, %chk_e1 ], [ %tmax_cur, %proj_w ], [ %tmax_cur, %chk_dist ], [ %tmax_cur, %eval_xy ], [ %tmax_cur, %chk_z ], [ %tmax_cur, %record_best ], [ %t_hit, %update_best ]
  %hit_pop = phi i32 [ %hit_any, %sub_only1 ], [ %hit_any, %endpoints ], [ %hit_any, %chk_e1 ], [ %hit_any, %proj_w ], [ %hit_any, %chk_dist ], [ %hit_any, %eval_xy ], [ %hit_any, %chk_z ], [ %hit_any, %record_best ], [ 1, %update_best ]
  %bs_pop = phi float [ %best_s, %sub_only1 ], [ %best_s, %endpoints ], [ %best_s, %chk_e1 ], [ %best_s, %proj_w ], [ %best_s, %chk_dist ], [ %best_s, %eval_xy ], [ %best_s, %chk_z ], [ %best_s, %record_best ], [ %s_hit, %update_best ]
  %bv_pop = phi float [ %best_v, %sub_only1 ], [ %best_v, %endpoints ], [ %best_v, %chk_e1 ], [ %best_v, %proj_w ], [ %best_v, %chk_dist ], [ %best_v, %eval_xy ], [ %best_v, %chk_z ], [ %best_v, %record_best ], [ %v_hit, %update_best ]
  %bhw_pop = phi float [ %best_hw, %sub_only1 ], [ %best_hw, %endpoints ], [ %best_hw, %chk_e1 ], [ %best_hw, %proj_w ], [ %best_hw, %chk_dist ], [ %best_hw, %eval_xy ], [ %best_hw, %chk_z ], [ %best_hw, %record_best ], [ %hit_w, %update_best ]
  %bnh_pop = phi %struct.Vec3f [ %best_nhit, %sub_only1 ], [ %best_nhit, %endpoints ], [ %best_nhit, %chk_e1 ], [ %best_nhit, %proj_w ], [ %best_nhit, %chk_dist ], [ %best_nhit, %eval_xy ], [ %best_nhit, %chk_z ], [ %best_nhit, %record_best ], [ %nhit, %update_best ]

  %st_empty = icmp sle i32 %sp, 0
  br i1 %st_empty, label %loop_done, label %pop_next

pop_next:
  %sp_pop = sub nuw nsw i32 %sp, 1
  %sp_p64 = zext nneg i32 %sp_pop to i64
  %qxp = getelementptr inbounds [12 x <4 x float>], ptr %st_x, i64 0, i64 %sp_p64
  %qyp = getelementptr inbounds [12 x <4 x float>], ptr %st_y, i64 0, i64 %sp_p64
  %qzp = getelementptr inbounds [12 x <4 x float>], ptr %st_z, i64 0, i64 %sp_p64
  %qs0p = getelementptr inbounds [12 x float], ptr %st_s0, i64 0, i64 %sp_p64
  %qs1p = getelementptr inbounds [12 x float], ptr %st_s1, i64 0, i64 %sp_p64
  %qwap = getelementptr inbounds [12 x float], ptr %st_wa, i64 0, i64 %sp_p64
  %qwbp = getelementptr inbounds [12 x float], ptr %st_wb, i64 0, i64 %sp_p64
  %qdp = getelementptr inbounds [12 x i32], ptr %st_dep, i64 0, i64 %sp_p64
  %pop_x = load <4 x float>, ptr %qxp, align 16
  %pop_y = load <4 x float>, ptr %qyp, align 16
  %pop_z = load <4 x float>, ptr %qzp, align 16
  %pop_s0 = load float, ptr %qs0p, align 4
  %pop_s1 = load float, ptr %qs1p, align 4
  %pop_wa = load float, ptr %qwap, align 4
  %pop_wb = load float, ptr %qwbp, align 4
  %pop_dep = load i32, ptr %qdp, align 4
  br label %node_eval

loop_done:
  %got_any = icmp ne i32 %hit_pop, 0
  br i1 %got_any, label %store_hit, label %ret0

store_hit:
  ; The interaction is evaluated with the shifted, scaled local ray.
  store float %tmax_pop, ptr %out_local, align 4
  %local_t = fdiv float %tmax_pop, %ray_scale
  %reported_t = call float @pbrt_restore_ray_parameter(float %local_t, float %offset)
  store float %reported_t, ptr %out_t, align 4
  store float %bs_pop, ptr %out_s, align 4
  store float %bv_pop, ptr %out_v, align 4
  store float %bhw_pop, ptr %out_hw, align 4
  store %struct.Vec3f %bnh_pop, ptr %out_nhit, align 4
  ret i32 1

ret_one:
  ret i32 1

ret0:
  ret i32 0
}

define internal float @curve_extent(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %extent = call float @llvm.maxnum.f32(float %xy, float %az)
  ret float %extent
}

define internal %struct.Vec3f @curve_divide(%struct.Vec3f %v, float %scale) nounwind memory(none) alwaysinline {
entry:
  %ordinary = fcmp oeq float %scale, 1.0
  br i1 %ordinary, label %same, label %divide
same:
  ret %struct.Vec3f %v
divide:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %sx = fdiv float %x, %scale
  %sy = fdiv float %y, %scale
  %sz = fdiv float %z, %scale
  %result = call %struct.Vec3f @pbrt_vec3_make(float %sx, float %sy, float %sz)
  ret %struct.Vec3f %result
}

; Project the actual sub-curve (not the parent chord) with v4 LookAt.
; Direct callers without a transform still need the identity ray offset.
define internal float @curve_frame(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %origin, ptr %direction, ptr %seg, ptr %frame, ptr %out_offset) nounwind memory(argmem: readwrite) {
entry:
  %unused = alloca float, align 4
  %fbx = alloca %struct.Vec3f, align 4
  %fby = alloca %struct.Vec3f, align 4
  %xp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 18
  %xf = load ptr, ptr %xp, align 4
  %identity = icmp eq ptr %xf, null
  %inv = getelementptr float, ptr %xf, i64 16
  %matrix = select i1 %identity, ptr @curve_identity, ptr %inv
  %offset = call float @pbrt_mat4_apply_ray_offset(ptr %matrix, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.0, ptr %origin, ptr %direction, ptr %unused)
  store float %offset, ptr %out_offset, align 4
  %o = load %struct.Vec3f, ptr %origin, align 4
  %raw_d = load %struct.Vec3f, ptr %direction, align 4
  ; Preserve the same ray segment when its squared length is unrepresentable.
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %raw_d)
  %tiny = fcmp olt float %l2, f0x00800000
  %huge = fcmp uge float %l2, f0x7F800000
  %extreme = or i1 %tiny, %huge
  br i1 %extreme, label %measure, label %segment
measure:
  %extent = call float @curve_extent(%struct.Vec3f %raw_d)
  %finite = fcmp olt float %extent, f0x7F800000
  %nonzero = fcmp ogt float %extent, 0.0
  %valid = and i1 %finite, %nonzero
  br i1 %valid, label %segment, label %invalid
invalid:
  ret float 0.0
segment:
  %scale = phi float [ 1.0, %entry ], [ %extent, %measure ]
  %d = call %struct.Vec3f @curve_divide(%struct.Vec3f %raw_d, float %scale)
  store %struct.Vec3f %d, ptr %direction, align 4
  %ap = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 6
  %bp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 7
  %a = load float, ptr %ap, align 4
  %b = load float, ptr %bp, align 4
  call void @cubic_subseg(ptr %curve, float %a, float %b, ptr %seg)
  %last = getelementptr %struct.Vec3f, ptr %seg, i64 3
  %p0 = load %struct.Vec3f, ptr %seg, align 4
  %p3 = load %struct.Vec3f, ptr %last, align 4
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p3, %struct.Vec3f %p0)
  %dx = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %d, %struct.Vec3f %delta)
  %len2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dx)
  %degenerate = fcmp oeq float %len2, 0.0
  br i1 %degenerate, label %fallback, label %build
fallback:
  %unit_d = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %d)
  call void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %unit_d, ptr %fbx, ptr %fby)
  %alt = load %struct.Vec3f, ptr %fbx, align 4
  br label %build
build:
  %up = phi %struct.Vec3f [ %dx, %segment ], [ %alt, %fallback ]
  %look = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %o, %struct.Vec3f %d)
  ; A unit step can disappear when added to a distant origin.
  %step = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %look, %struct.Vec3f %o)
  %stride = call float @curve_extent(%struct.Vec3f %step)
  %vanished = fcmp oeq float %stride, 0.0
  %centered = or i1 %extreme, %vanished
  br i1 %centered, label %center, label %project
center:
  %i = phi i64 [ 0, %build ], [ %inc, %center ]
  %addr = getelementptr %struct.Vec3f, ptr %seg, i64 %i
  %point = load %struct.Vec3f, ptr %addr, align 4
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %point, %struct.Vec3f %o)
  store %struct.Vec3f %rel, ptr %addr, align 4
  %inc = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %inc, 4
  br i1 %done, label %project, label %center
project:
  %from = phi %struct.Vec3f [ %o, %build ], [ zeroinitializer, %center ]
  %to = phi %struct.Vec3f [ %look, %build ], [ %d, %center ]
  call void @pbrt_xform_look_at(%struct.Vec3f %from, %struct.Vec3f %to, %struct.Vec3f %up, ptr %frame)
  ret float %scale
}

define dso_local i32 @pbrt_curve_intersect_hot(ptr readonly captures(none) %id, ptr readonly captures(none) %base, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_local, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind memory(argmem: readwrite) {
entry:
  %tmp = alloca %struct.PbrtCurve, align 8
  %idx = load i32, ptr %id, align 4
  %idx64 = zext i32 %idx to i64
  %curve = call ptr @pbrt_curve_resolve(ptr %base, i64 %idx64, ptr %tmp)
  %hit = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_t, ptr %out_local, ptr %out_s, ptr %out_v, ptr %out_hw, ptr %out_nhit)
  ret i32 %hit
}

define dso_local i32 @pbrt_curve_intersect_raw(ptr readonly captures(none) %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_local, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind memory(argmem: readwrite) {
entry:
  %offset_p = alloca float, align 4
  %origin = alloca %struct.Vec3f, align 4
  %direction = alloca %struct.Vec3f, align 4
  %seg = alloca [4 x %struct.Vec3f], align 4
  %frame = alloca [32 x float], align 32
  %ray_scale = call float @curve_frame(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %origin, ptr %direction, ptr %seg, ptr %frame, ptr %offset_p)
  %d = load %struct.Vec3f, ptr %direction, align 4
  %len = call float @pbrt_vec3_len(%struct.Vec3f %d)
  %pw0 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 4
  %pw1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 5
  %w0 = load float, ptr %pw0, align 4
  %w1 = load float, ptr %pw1, align 4
  %width = call float @fmax_s(float %w0, float %w1)
  %wide = fcmp ogt float %width, 0.0
  %valid = fcmp ogt float %len, 0.0
  %positive = fcmp ogt float %ray_scale, 0.0
  %has_width = and i1 %wide, %valid
  %ok = and i1 %positive, %has_width
  br i1 %ok, label %project, label %miss
project:
  %a0 = getelementptr %struct.Vec3f, ptr %seg, i64 0
  %b0 = load %struct.Vec3f, ptr %a0, align 4
  %p0 = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %b0)
  %x0 = extractvalue %struct.Vec3f %p0, 0
  %rx0 = insertelement <4 x float> poison, float %x0, i32 0
  %y0 = extractvalue %struct.Vec3f %p0, 1
  %ry0 = insertelement <4 x float> poison, float %y0, i32 0
  %z0 = extractvalue %struct.Vec3f %p0, 2
  %rz0 = insertelement <4 x float> poison, float %z0, i32 0
  %a1 = getelementptr %struct.Vec3f, ptr %seg, i64 1
  %b1 = load %struct.Vec3f, ptr %a1, align 4
  %p1 = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %b1)
  %x1 = extractvalue %struct.Vec3f %p1, 0
  %rx1 = insertelement <4 x float> %rx0, float %x1, i32 1
  %y1 = extractvalue %struct.Vec3f %p1, 1
  %ry1 = insertelement <4 x float> %ry0, float %y1, i32 1
  %z1 = extractvalue %struct.Vec3f %p1, 2
  %rz1 = insertelement <4 x float> %rz0, float %z1, i32 1
  %a2 = getelementptr %struct.Vec3f, ptr %seg, i64 2
  %b2 = load %struct.Vec3f, ptr %a2, align 4
  %p2 = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %b2)
  %x2 = extractvalue %struct.Vec3f %p2, 0
  %rx2 = insertelement <4 x float> %rx1, float %x2, i32 2
  %y2 = extractvalue %struct.Vec3f %p2, 1
  %ry2 = insertelement <4 x float> %ry1, float %y2, i32 2
  %z2 = extractvalue %struct.Vec3f %p2, 2
  %rz2 = insertelement <4 x float> %rz1, float %z2, i32 2
  %a3 = getelementptr %struct.Vec3f, ptr %seg, i64 3
  %b3 = load %struct.Vec3f, ptr %a3, align 4
  %p3 = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %b3)
  %x3 = extractvalue %struct.Vec3f %p3, 0
  %rx3 = insertelement <4 x float> %rx2, float %x3, i32 3
  %y3 = extractvalue %struct.Vec3f %p3, 1
  %ry3 = insertelement <4 x float> %ry2, float %y3, i32 3
  %z3 = extractvalue %struct.Vec3f %p3, 2
  %rz3 = insertelement <4 x float> %rz2, float %z3, i32 3
  %hw = fmul float %width, 0.5
  %offset = load float, ptr %offset_p, align 4
  %limit = fsub float %tmax, %offset
  %overlap = call i1 @cp4_overlaps_ray_v4(<4 x float> %rx3, <4 x float> %ry3, <4 x float> %rz3, float %hw, float %len, float %ray_scale, float %limit)
  br i1 %overlap, label %trace, label %miss
trace:
  %hit = call i32 @curve_subdiv_hot(<4 x float> %rx3, <4 x float> %ry3, <4 x float> %rz3, ptr %curve, %struct.Vec3f %d, float %len, float %limit, float %ray_scale, float %offset, ptr %out_t, ptr %out_local, ptr %out_s, ptr %out_v, ptr %out_hw, ptr %out_nhit)
  ret i32 %hit
miss:
  ret i32 0
}

; Rotate dpdvPlane around dpduPlane. Match the separately rounded axis length
; and matrix products of v4 Rotate. The input lies in the xy plane.
define internal %struct.Vec3f @curve_rotate_plane(float %theta, %struct.Vec3f %axis, %struct.Vec3f %v) nounwind memory(none) {
entry:
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %axis)
  %x = extractvalue %struct.Vec3f %unit, 0
  %y = extractvalue %struct.Vec3f %unit, 1
  %z = extractvalue %struct.Vec3f %unit, 2
  %rad = fmul float %theta, f0x3C8EFA35
  %sc = call { float, float } @pbrt_hair_sincos(float %rad)
  %s = extractvalue { float, float } %sc, 0
  %c = extractvalue { float, float } %sc, 1
  %omc = fsub float 1.0, %c
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %xy = fmul float %x, %y
  %xz = fmul float %x, %z
  %yz = fmul float %y, %z
  %omxx = fsub float 1.0, %xx
  %omyy = fsub float 1.0, %yy
  %cx = fmul float %omxx, %c
  %cy = fmul float %omyy, %c
  %tx = fmul float %xz, %omc
  %ty = fmul float %yz, %omc
  %tz = fmul float %xy, %omc
  %sx = fmul float %x, %s
  %sy = fmul float %y, %s
  %sz = fmul float %z, %s
  %m00 = fadd float %xx, %cx
  %m01 = fsub float %tz, %sz
  %m10 = fadd float %tz, %sz
  %m11 = fadd float %yy, %cy
  %m20 = fsub float %tx, %sy
  %m21 = fadd float %ty, %sx
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %ax = fmul float %m00, %vx
  %ay = fmul float %m01, %vy
  %bx = fmul float %m10, %vx
  %by = fmul float %m11, %vy
  %dx = fmul float %m20, %vx
  %dy = fmul float %m21, %vy
  %rx = fadd float %ax, %ay
  %ry = fadd float %bx, %by
  %rz = fadd float %dx, %dy
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

; Deferred SurfaceInteraction construction (called AT MOST ONCE per ray on final winning curve!)
define dso_local void @pbrt_curve_fill_si(ptr readonly captures(none) %curve, i32 %curve_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t_hit, float %local_t, float %u_hit, float %v_hit, float %hw_hit, %struct.Vec3f %nhit, ptr noalias writeonly captures(none) %out_si) nounwind memory(argmem: readwrite) {
entry:
  %offset_p = alloca float, align 4
  %origin = alloca %struct.Vec3f, align 4
  %direction = alloca %struct.Vec3f, align 4
  %seg = alloca [4 x %struct.Vec3f], align 4
  %frame = alloca [32 x float], align 32
  %parent_du = alloca %struct.Vec3f, align 4
  %ray_scale = call float @curve_frame(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %origin, ptr %direction, ptr %seg, ptr %frame, ptr %offset_p)
  %o = load %struct.Vec3f, ptr %origin, align 4
  %d = load %struct.Vec3f, ptr %direction, align 4
  %xp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 18
  %xf = load ptr, ptr %xp, align 4
  %p1 = getelementptr %struct.Vec3f, ptr %curve, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %curve, i64 2
  %p3 = getelementptr %struct.Vec3f, ptr %curve, i64 3
  %q0 = load %struct.Vec3f, ptr %curve, align 4
  %q1 = load %struct.Vec3f, ptr %p1, align 4
  %q2 = load %struct.Vec3f, ptr %p2, align 4
  %q3 = load %struct.Vec3f, ptr %p3, align 4
  %unused = call %struct.Vec3f @eval_cubic_deriv_vals(%struct.Vec3f %q0, %struct.Vec3f %q1, %struct.Vec3f %q2, %struct.Vec3f %q3, float %u_hit, ptr %parent_du)
  %du = load %struct.Vec3f, ptr %parent_du, align 4
  %extent = call float @curve_extent(%struct.Vec3f %du)
  %scale = call float @pbrt_geometry_scale(float %extent)
  %tangent = call %struct.Vec3f @curve_divide(%struct.Vec3f %du, float %scale)
  %tp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %type = load i32, ptr %tp, align 4
  %kind = and i32 %type, 3
  %ribbon = icmp eq i32 %kind, 2
  br i1 %ribbon, label %rib, label %flat
rib:
  %nr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %nhit, %struct.Vec3f %tangent)
  %nr1 = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %nr)
  %vr = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %nr1, float %hw_hit)
  br label %normal
flat:
  %dx = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %frame, %struct.Vec3f %tangent)
  %x = extractvalue %struct.Vec3f %dx, 0
  %y = extractvalue %struct.Vec3f %dx, 1
  %ny = fneg float %y
  %perp = call %struct.Vec3f @pbrt_vec3_make(float %ny, float %x, float 0.0)
  %perp1 = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %perp)
  %v0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %perp1, float %hw_hit)
  %cyl = icmp eq i32 %kind, 1
  br i1 %cyl, label %rotate, label %back
rotate:
  %theta = call float @curve_lerp(float %v_hit, float -90.0, float 90.0)
  %vrot = call %struct.Vec3f @curve_rotate_plane(float %theta, %struct.Vec3f %dx, %struct.Vec3f %v0)
  br label %back
back:
  %v = phi %struct.Vec3f [ %vrot, %rotate ], [ %v0, %flat ]
  %inv = getelementptr float, ptr %frame, i64 16
  %vf = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inv, %struct.Vec3f %v)
  br label %normal
normal:
  %dv = phi %struct.Vec3f [ %vr, %rib ], [ %vf, %back ]
  %cross = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %du, %struct.Vec3f %dv)
  %n_raw = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %cross)
  %f13 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 14
  %f15 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 15
  %f16 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 16
  %f17 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 17
  %mat_id = load i32, ptr %f13, align 4
  %al_id = load i32, ptr %f14, align 4
  %rev = load i32, ptr %f15, align 4
  %in_med = load i32, ptr %f16, align 4
  %out_med = load i32, ptr %f17, align 4

  %do_rev = icmp ne i32 %rev, 0
  %n_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_raw)
  %n = select i1 %do_rev, %struct.Vec3f %n_neg, %struct.Vec3f %n_raw

  ; Point3fi rounds both the object-space hit and the transformed
  ; interval. Identity transforms still propagate the input uncertainty.
  %dt = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d, float %local_t)
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %o, %struct.Vec3f %dt)
  %radius = call %struct.Vec3f @pbrt_vec3_make(float %hw_hit, float %hw_hit, float %hw_hit)
  %obj = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %point, %struct.Vec3f %radius)
  %p = extractvalue { %struct.Vec3f, %struct.Vec3f } %obj, 0
  %err = extractvalue { %struct.Vec3f, %struct.Vec3f } %obj, 1
  %neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %d)
  %unit = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %neg)
  %direct = icmp eq ptr %xf, null
  %matrix = select i1 %direct, ptr @curve_identity, ptr %xf
  %render = call { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr %matrix, %struct.Vec3f %p, %struct.Vec3f %err)
  %p_hit = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 0
  %p_err = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 1
  %nw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %matrix, %struct.Vec3f %n)
  %n_fin = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %nw0)
  %ww0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %matrix, %struct.Vec3f %unit)
  %wo = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %ww0)
  %dpdu = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %matrix, %struct.Vec3f %du)
  %dpdv = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %matrix, %struct.Vec3f %dv)
  %uv0 = insertvalue %struct.Vec2f poison, float %u_hit, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %v_hit, 1

  %si0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %si1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %si2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %si3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %si4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %si5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %si6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  %si7 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 7
  %si8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %si9 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 9
  %si10 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 10
  %si11 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 11
  %si12 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 12
  %si13 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 13
  %si14 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 14
  store %struct.Vec3f %p_hit, ptr %si0, align 4
  store %struct.Vec3f %p_err, ptr %si1, align 4
  store %struct.Vec3f %wo, ptr %si2, align 4
  store %struct.Vec3f %n_fin, ptr %si3, align 4
  store %struct.Vec3f %n_fin, ptr %si4, align 4
  store %struct.Vec3f %dpdu, ptr %si5, align 4
  store %struct.Vec3f %dpdv, ptr %si6, align 4
  %shdu_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %shdv_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %dpdu, ptr %shdu_p, align 4
  store %struct.Vec3f %dpdv, ptr %shdv_p, align 4
  store %struct.Vec2f %uv, ptr %si7, align 4
  store float %t_hit, ptr %si8, align 4
  store i32 %mat_id, ptr %si9, align 4
  store i32 %al_id, ptr %si10, align 4
  store i32 -2, ptr %si11, align 4
  store i32 %curve_id, ptr %si12, align 4
  store i32 %in_med, ptr %si13, align 4
  store i32 %out_med, ptr %si14, align 4
  %si15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  store %struct.Vec3f zeroinitializer, ptr %si15, align 4
  %si16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  store %struct.Vec3f zeroinitializer, ptr %si16, align 4
  ret void
}

; ============================================================================
; ABI-Compatible Public Entrypoints (thin wrappers over raw + deferred fill_si)
; ============================================================================

define dso_local i32 @pbrt_curve_intersect(ptr readonly captures(none) %curve, i32 %curve_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias writeonly captures(none) %out_si) nounwind memory(argmem: readwrite) {
entry:
  %local_p = alloca float, align 4
  %t_a = alloca float, align 4
  %s_a = alloca float, align 4
  %v_a = alloca float, align 4
  %hw_a = alloca float, align 4
  %nh_a = alloca %struct.Vec3f, align 4

  %bad = fcmp ule float %tmax, 0.0
  br i1 %bad, label %ret0, label %go

go:
  %is_sh = icmp eq ptr %out_si, null
  br i1 %is_sh, label %do_sh, label %do_hit

do_sh:
  %rs = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null, ptr null)
  ret i32 %rs

do_hit:
  %rh = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_a, ptr %local_p, ptr %s_a, ptr %v_a, ptr %hw_a, ptr %nh_a)
  %ok = icmp ne i32 %rh, 0
  br i1 %ok, label %fill, label %ret0

fill:
  %local = load float, ptr %local_p, align 4
  %th = load float, ptr %t_a, align 4
  %sh = load float, ptr %s_a, align 4
  %vh = load float, ptr %v_a, align 4
  %hwh = load float, ptr %hw_a, align 4
  %nh = load %struct.Vec3f, ptr %nh_a, align 4
  call void @pbrt_curve_fill_si(ptr %curve, i32 %curve_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %th, float %local, float %sh, float %vh, float %hwh, %struct.Vec3f %nh, ptr %out_si)
  ret i32 1

ret0:
  ret i32 0
}

define dso_local i32 @pbrt_curve_intersect_p(ptr readonly captures(none) %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind memory(argmem: read) {
entry:
  %bad = fcmp ule float %tmax, 0.0
  br i1 %bad, label %ret0, label %go

go:
  %r = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null, ptr null)
  ret i32 %r

ret0:
  ret i32 0
}
