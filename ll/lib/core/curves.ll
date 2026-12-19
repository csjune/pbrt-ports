; lib/core/curves.ll -- Cubic Bezier Curve shape (Flat, Cylinder, Ribbon)
; High-performance Zero-CRT port of pbrt-v4 Curve:
;   - 64B 1-cache-line SoA %struct.HotCurve (pre-blossomed <4 x float> CPs + precomputed widths)
;   - Vectorized <4 x float> SoA ray-frame projection, Z-first & zero-sqrt Y early reject
;   - Vectorized <4 x float> de Casteljau subdivision & Bernstein leaf evaluation
;   - Direct (wa, wb) width propagation on stack (zero per-step lml_lerpf)
;   - Deferred @pbrt_curve_fill_si (runs AT MOST ONCE per ray after BVH traversal)

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}

; %struct.PbrtCurve (120 bytes, world-space cubic Bezier curve segment):
;  0: cp0, 1: cp1, 2: cp2, 3: cp3 (full curve, or pre-blossomed sub-segment if curve_type & 256)
;  4: w0, 5: w1, 6: uMin, 7: uMax
;  8: n0, 9: n1 (ribbon normals), 10: norm_angle, 11: inv_sin_norm_angle
; 12: curve_type (low 2 bits: 0=Flat, 1=Cylinder, 2=Ribbon; bit 8 (256)=pre-blossomed cp0..3)
; 13: mat_id, 14: area_light_id, 15: reverse_orient
; 16: inside_med_id, 17: outside_med_id
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32
}

; 64-byte 1-cache-line SoA hot curve record for BVH leaf-order cache locality:
;  0: cpx (<4 x float>), 1: cpy (<4 x float>), 2: cpz (<4 x float>)  [pre-blossomed]
;  3: wa (lerp(uMin, w0, w1)), 4: wb (lerp(uMax, w0, w1))
;  5: inv_eps_l0 ((sqrt(2)*6/8) / (0.05 * max(w0, w1)))
;  6: id_type ((curve_id & 0x3FFFFFFF) | ((ctype & 3) << 30))
%struct.HotCurve = type { <4 x float>, <4 x float>, <4 x float>, float, float, float, i32 }
%struct.V4Pair = type { <4 x float>, <4 x float> }

declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare i1 @llvm.expect.i1(i1, i1)
declare float @lml_lerpf(float, float, float) memory(none)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_sinf(float) memory(none)
declare { float, float } @pbrt_fast_sincosf(float) memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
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
  %a = insertelement <4 x float> undef, float %v, i32 0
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
  %a1 = fadd contract nsz <4 x float> %v, %s1
  %s2 = shufflevector <4 x float> %a1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %a2 = fadd contract nsz <4 x float> %a1, %s2
  %r = extractelement <4 x float> %a2, i32 0
  ret float %r
}

; Vectorized 1-axis cubic Bezier midpoint subdivision: returns { L=[p0,q1,q2,q3], R=[q3,q4,q5,p3] }
define internal %struct.V4Pair @subdiv_v4(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %half = call <4 x float> @splat4(float 0.5)
  %v_r1 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> <i32 1, i32 2, i32 3, i32 3>
  %s1 = fadd contract nsz <4 x float> %v, %v_r1
  %m1 = fmul contract nsz <4 x float> %s1, %half
  %m1_r1 = shufflevector <4 x float> %m1, <4 x float> poison, <4 x i32> <i32 1, i32 2, i32 2, i32 3>
  %s2 = fadd contract nsz <4 x float> %m1, %m1_r1
  %m2 = fmul contract nsz <4 x float> %s2, %half
  %m2_r1 = shufflevector <4 x float> %m2, <4 x float> poison, <4 x i32> <i32 1, i32 1, i32 2, i32 3>
  %s3 = fadd contract nsz <4 x float> %m2, %m2_r1
  %r = fmul contract nsz <4 x float> %s3, %half
  %l01 = shufflevector <4 x float> %v, <4 x float> %m1, <4 x i32> <i32 0, i32 4, i32 0, i32 4>
  %l23 = shufflevector <4 x float> %m2, <4 x float> %r, <4 x i32> <i32 0, i32 4, i32 0, i32 4>
  %l = shufflevector <4 x float> %l01, <4 x float> %l23, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %p0 = insertvalue %struct.V4Pair undef, <4 x float> %l, 0
  %p1 = insertvalue %struct.V4Pair %p0, <4 x float> %r, 1
  ret %struct.V4Pair %p1
}

; Fast <4 x float> SoA ray-space box overlap check (Y-first, then X, then Z)
define internal i1 @cp4_overlaps_ray_v4(<4 x float> %vx, <4 x float> %vy, <4 x float> %vz, float %hw, float %zmax) nounwind memory(none) alwaysinline {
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
  %zlim = fadd contract nsz float %zmax, %hw
  %oz1 = fcmp ole float %mnz, %zlim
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
  %omt = fsub contract nsz float 1.0, %t
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx0 = fmul contract nsz float %ax, %omt
  %ry0 = fmul contract nsz float %ay, %omt
  %rz0 = fmul contract nsz float %az, %omt
  %rx = call contract nsz float @llvm.fmuladd.f32(float %bx, float %t, float %rx0)
  %ry = call contract nsz float @llvm.fmuladd.f32(float %by, float %t, float %ry0)
  %rz = call contract nsz float @llvm.fmuladd.f32(float %bz, float %t, float %rz0)
  %v0 = insertvalue %struct.Vec3f undef, float %rx, 0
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
%struct.CurveStore = type { [3 x %struct.CurvePages], i32 }
; Parent prefix = cp[4], widths and u range. Suffix = type and material IDs.
; The path is segment ID - first ID, read high bit first at the stored depth.
%struct.CurveParent = type { [64 x i8], [24 x i8], i32, i32, i32 }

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
  %pok = call i1 @curve_reserve(ptr %store, i32 %pid, i32 15, i64 100)
  %sok = call i1 @curve_reserve(ptr %refs, i32 %last, i32 19, i64 4)
  %ok = and i1 %pok, %sok
  br i1 %ok, label %type, label %fail
type:
  %tp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %ct = load i32, ptr %tp, align 4
  %kind = and i32 %ct, 3
  %ribbon = icmp eq i32 %kind, 2
  br i1 %ribbon, label %normals, label %parent
normals:
  %ribs = getelementptr %struct.CurvePages, ptr %store, i64 2
  %nrp = getelementptr %struct.CurveStore, ptr %store, i64 0, i32 1
  %nr = load i32, ptr %nrp, align 4
  %rok = call i1 @curve_reserve(ptr %ribs, i32 %nr, i32 16, i64 32)
  br i1 %rok, label %copy_normals, label %fail
copy_normals:
  %r = call ptr @curve_slot(ptr %ribs, i32 %nr, i32 16, i64 32)
  %norm = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 8
  call void @llvm.memcpy.p0.p0.i64(ptr %r, ptr %norm, i64 32, i1 false)
  %nr1 = add i32 %nr, 1
  store i32 %nr1, ptr %nrp, align 4
  br label %parent
parent:
  %rid = phi i32 [ -1, %type ], [ %nr, %copy_normals ]
  %p = call ptr @curve_slot(ptr %store, i32 %pid, i32 15, i64 100)
  %meta = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 1
  %ip = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 2
  %dp = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 3
  %rp = getelementptr %struct.CurveParent, ptr %p, i64 0, i32 4
  call void @llvm.memcpy.p0.p0.i64(ptr %p, ptr %curve, i64 64, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %meta, ptr %tp, i64 24, i1 false)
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

define internal %struct.Vec3f @v3_mid(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %sx = fadd float %ax, %bx
  %sy = fadd float %ay, %by
  %sz = fadd float %az, %bz
  %rx = fmul float %sx, 0.5
  %ry = fmul float %sy, 0.5
  %rz = fmul float %sz, 0.5
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

; Replay the original midpoint tree, including the parameter midpoints.
; Arbitrary-interval blossoming is not bit-equivalent to this sequence.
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
  %parent = call ptr @curve_slot(ptr %store, i32 %pid, i32 15, i64 100)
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
  %r = call ptr @curve_slot(ptr %ribs, i32 %rid, i32 16, i64 32)
  %norm = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 8
  call void @llvm.memcpy.p0.p0.i64(ptr %norm, ptr %r, i64 32, i1 false)
  br label %init
init:
  %width = getelementptr %struct.PbrtCurve, ptr %parent, i64 0, i32 4
  %out_width = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 4
  call void @llvm.memcpy.p0.p0.i64(ptr %out_width, ptr %width, i64 8, i1 false)
  %a1 = getelementptr %struct.Vec3f, ptr %parent, i64 1
  %a2 = getelementptr %struct.Vec3f, ptr %parent, i64 2
  %a3 = getelementptr %struct.Vec3f, ptr %parent, i64 3
  %p0 = load %struct.Vec3f, ptr %parent, align 4
  %p1 = load %struct.Vec3f, ptr %a1, align 4
  %p2 = load %struct.Vec3f, ptr %a2, align 4
  %p3 = load %struct.Vec3f, ptr %a3, align 4
  %u0p = getelementptr %struct.PbrtCurve, ptr %parent, i64 0, i32 6
  %u1p = getelementptr %struct.PbrtCurve, ptr %parent, i64 0, i32 7
  %u0 = load float, ptr %u0p, align 4
  %u1 = load float, ptr %u1p, align 4
  br label %loop
loop:
  %q0 = phi %struct.Vec3f [ %p0, %init ], [ %n0, %split ]
  %q1 = phi %struct.Vec3f [ %p1, %init ], [ %n1, %split ]
  %q2 = phi %struct.Vec3f [ %p2, %init ], [ %n2, %split ]
  %q3 = phi %struct.Vec3f [ %p3, %init ], [ %n3, %split ]
  %ua = phi float [ %u0, %init ], [ %na, %split ]
  %ub = phi float [ %u1, %init ], [ %nb, %split ]
  %d = phi i32 [ %depth, %init ], [ %d1, %split ]
  %leaf = icmp eq i32 %d, 0
  br i1 %leaf, label %emit, label %split
split:
  %p01 = call %struct.Vec3f @v3_mid(%struct.Vec3f %q0, %struct.Vec3f %q1)
  %p12 = call %struct.Vec3f @v3_mid(%struct.Vec3f %q1, %struct.Vec3f %q2)
  %p23 = call %struct.Vec3f @v3_mid(%struct.Vec3f %q2, %struct.Vec3f %q3)
  %p012 = call %struct.Vec3f @v3_mid(%struct.Vec3f %p01, %struct.Vec3f %p12)
  %p123 = call %struct.Vec3f @v3_mid(%struct.Vec3f %p12, %struct.Vec3f %p23)
  %p0123 = call %struct.Vec3f @v3_mid(%struct.Vec3f %p012, %struct.Vec3f %p123)
  %usum = fadd float %ua, %ub
  %um = fmul float %usum, 0.5
  %d1 = sub i32 %d, 1
  %bits = lshr i32 %path, %d1
  %right = trunc i32 %bits to i1
  %n0 = select i1 %right, %struct.Vec3f %p0123, %struct.Vec3f %q0
  %n1 = select i1 %right, %struct.Vec3f %p123, %struct.Vec3f %p01
  %n2 = select i1 %right, %struct.Vec3f %p23, %struct.Vec3f %p012
  %n3 = select i1 %right, %struct.Vec3f %q3, %struct.Vec3f %p0123
  %na = select i1 %right, float %um, float %ua
  %nb = select i1 %right, float %ub, float %um
  br label %loop
emit:
  %f1 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 3
  %f6 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 7
  store %struct.Vec3f %q0, ptr %dst, align 4
  store %struct.Vec3f %q1, ptr %f1, align 4
  store %struct.Vec3f %q2, ptr %f2, align 4
  store %struct.Vec3f %q3, ptr %f3, align 4
  store float %ua, ptr %f6, align 4
  store float %ub, ptr %f7, align 4
  ret ptr %dst
}

; Pre-blossom a split segment once during scene parse (sets bit 8 on curve_type)
define dso_local void @pbrt_curve_prepare_subseg(ptr readonly captures(none) %src, float %uMin, float %uMax, ptr captures(none) %dst) nounwind memory(argmem: readwrite) {
entry:
  %szp = getelementptr %struct.PbrtCurve, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %sz, i1 false)
  call void @cubic_subseg(ptr %src, float %uMin, float %uMax, ptr %dst)
  %f6 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 7
  %f12 = getelementptr %struct.PbrtCurve, ptr %dst, i64 0, i32 12
  store float %uMin, ptr %f6, align 4
  store float %uMax, ptr %f7, align 4
  %ct = load i32, ptr %f12, align 4
  %ct_f = or i32 %ct, 256
  store i32 %ct_f, ptr %f12, align 4
  ret void
}

; Pack a 120B %struct.PbrtCurve into a 64B 1-cache-line SoA %struct.HotCurve
define dso_local void @pbrt_curve_pack_hot(ptr noalias readonly captures(none) %curve, i32 %curve_id, ptr noalias writeonly captures(none) %out_hot) nounwind memory(argmem: readwrite) {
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
  %ctype = and i32 %ct_raw, 3
  %pre_b = and i32 %ct_raw, 256
  %is_pre = icmp ne i32 %pre_b, 0
  %u0z = fcmp oeq float %u0, 0.0
  %u1o = fcmp oeq float %u1, 1.0
  %full_u = and i1 %u0z, %u1o
  %skip_b = or i1 %is_pre, %full_u
  br i1 %skip_b, label %pack, label %do_blos

do_blos:
  call void @cubic_subseg(ptr %curve, float %u0, float %u1, ptr %seg)
  br label %pack

pack:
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

  %vx0 = insertelement <4 x float> undef, float %x0, i32 0
  %vx1 = insertelement <4 x float> %vx0, float %x1, i32 1
  %vx2 = insertelement <4 x float> %vx1, float %x2, i32 2
  %vx = insertelement <4 x float> %vx2, float %x3, i32 3

  %vy0 = insertelement <4 x float> undef, float %y0, i32 0
  %vy1 = insertelement <4 x float> %vy0, float %y1, i32 1
  %vy2 = insertelement <4 x float> %vy1, float %y2, i32 2
  %vy = insertelement <4 x float> %vy2, float %y3, i32 3

  %vz0 = insertelement <4 x float> undef, float %z0, i32 0
  %vz1 = insertelement <4 x float> %vz0, float %z1, i32 1
  %vz2 = insertelement <4 x float> %vz1, float %z2, i32 2
  %vz = insertelement <4 x float> %vz2, float %z3, i32 3

  %dw = fsub contract nsz float %w1, %w0
  %wa = call contract nsz float @llvm.fmuladd.f32(float %u0, float %dw, float %w0)
  %wb = call contract nsz float @llvm.fmuladd.f32(float %u1, float %dw, float %w0)
  %mw = call float @fmax_s(float %w0, float %w1)
  %mw_pos = fcmp ogt float %mw, 0.0
  %eps = fmul float %mw, 0x3FA99999A0000000 ; 0.05
  %inv_raw = fdiv float 0x3FF0F876C0000000, %eps ; (sqrt(2)*6/8) / eps
  %inv_eps = select i1 %mw_pos, float %inv_raw, float 0.0

  %cid_m = and i32 %curve_id, 1073741823
  %ct_sh = shl i32 %ctype, 30
  %id_ty = or i32 %cid_m, %ct_sh

  %h0 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 0
  %h1 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 1
  %h2 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 2
  %h3 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 3
  %h4 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 4
  %h5 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 5
  %h6 = getelementptr %struct.HotCurve, ptr %out_hot, i64 0, i32 6
  store <4 x float> %vx, ptr %h0, align 16
  store <4 x float> %vy, ptr %h1, align 16
  store <4 x float> %vz, ptr %h2, align 16
  store float %wa, ptr %h3, align 4
  store float %wb, ptr %h4, align 4
  store float %inv_eps, ptr %h5, align 4
  store i32 %id_ty, ptr %h6, align 4
  ret void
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

  %dw = fsub contract nsz float %w1, %w0
  %wa = call contract nsz float @llvm.fmuladd.f32(float %u0, float %dw, float %w0)
  %wb = call contract nsz float @llvm.fmuladd.f32(float %u1, float %dw, float %w0)
  %wm = call float @llvm.maxnum.f32(float %wa, float %wb)
  %hw = fmul contract nsz float %wm, 0.5

  %mnx = fsub contract nsz float %mnx0, %hw
  %mny = fsub contract nsz float %mny0, %hw
  %mnz = fsub contract nsz float %mnz0, %hw
  %mxx = fadd contract nsz float %mxx0, %hw
  %mxy = fadd contract nsz float %mxy0, %hw
  %mxz = fadd contract nsz float %mxz0, %hw

  %vn0 = insertvalue %struct.Vec3f undef, float %mnx, 0
  %vn1 = insertvalue %struct.Vec3f %vn0, float %mny, 1
  %vn = insertvalue %struct.Vec3f %vn1, float %mnz, 2
  %vx0 = insertvalue %struct.Vec3f undef, float %mxx, 0
  %vx1 = insertvalue %struct.Vec3f %vx0, float %mxy, 1
  %vx = insertvalue %struct.Vec3f %vx1, float %mxz, 2
  %r0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %vn, 0
  %r1 = insertvalue %struct.Bounds3f %r0, %struct.Vec3f %vx, 1
  ret %struct.Bounds3f %r1
}

; ============================================================================
; Vectorized <4 x float> SoA HotCurve Raw Intersection (Deferred SI!)
;   - If %out_t == null: shadow any-hit mode (returns 1 on first hit)
;   - If %out_t != null: writes winning (t, s in [0,1], v, hw, nhit)
;   - %curves_base is ONLY dereferenced on Ribbon curves (ctype == 2)
; ============================================================================

; Cold 12-deep de Casteljau subdivision & Bernstein leaf intersection (outlined so ~80% Z+Y+X early misses never touch the ~1 KB stack frame!)
define internal i32 @curve_subdiv_hot(<4 x float> %rx, <4 x float> %ry, <4 x float> %rz, ptr readonly captures(none) %hot, ptr readonly captures(none) %curves_base, %struct.Vec3f %dir, float %ray_len, float %inv_rl, float %tmax_in, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind noinline cold memory(argmem: readwrite) {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %st_x = alloca [12 x <4 x float>], align 16
  %st_y = alloca [12 x <4 x float>], align 16
  %st_z = alloca [12 x <4 x float>], align 16
  %st_s0 = alloca [12 x float], align 4
  %st_s1 = alloca [12 x float], align 4
  %st_wa = alloca [12 x float], align 4
  %st_wb = alloca [12 x float], align 4
  %st_dep = alloca [12 x i32], align 4
  %h3_s = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 3
  %h4_s = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 4
  %wa = load float, ptr %h3_s, align 4
  %wb = load float, ptr %h4_s, align 4

  ; Vectorized L0 = max_{i in 0..1, c in x..z} |cp[i].c - 2*cp[i+1].c + cp[i+2].c|
  %n2_4 = call <4 x float> @splat4(float -2.0)
  %p0xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %p1xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 1, i32 2, i32 5, i32 6>
  %p2xy = shufflevector <4 x float> %rx, <4 x float> %ry, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %sxy = fadd contract nsz <4 x float> %p0xy, %p2xy
  %dxy = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %n2_4, <4 x float> %p1xy, <4 x float> %sxy)
  %axy = call <4 x float> @llvm.fabs.v4f32(<4 x float> %dxy)

  %p0z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 0, i32 1>
  %p1z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 1, i32 2, i32 1, i32 2>
  %p2z = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 2, i32 3>
  %szv = fadd contract nsz <4 x float> %p0z, %p2z
  %dzv = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %n2_4, <4 x float> %p1z, <4 x float> %szv)
  %azv = call <4 x float> @llvm.fabs.v4f32(<4 x float> %dzv)

  %mall = call <4 x float> @vmax4(<4 x float> %axy, <4 x float> %azv)
  %L0 = call float @hmax4(<4 x float> %mall)

  %h5 = getelementptr %struct.HotCurve, ptr %hot, i64 0, i32 5
  %inv_eps = load float, ptr %h5, align 4
  %arg = fmul contract nsz float %L0, %inv_eps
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
  %h6 = getelementptr %struct.HotCurve, ptr %hot, i64 0, i32 6
  %id_ty = load i32, ptr %h6, align 4
  %ctype = lshr i32 %id_ty, 30
  %cid_hot = and i32 %id_ty, 1073741823
  %is_rib = icmp eq i32 %ctype, 2
  %is_shadow = icmp eq ptr %out_t, null
  br label %node_eval

node_eval:
  %sp = phi i32 [ 0, %init_stack ], [ %sp_pop, %pop_next ], [ %sp_sub, %sub_go0 ], [ %sp_sub1, %sub_go1 ]
  %cx = phi <4 x float> [ %rx, %init_stack ], [ %pop_x, %pop_next ], [ %lx, %sub_go0 ], [ %rx_s, %sub_go1 ]
  %cy = phi <4 x float> [ %ry, %init_stack ], [ %pop_y, %pop_next ], [ %ly, %sub_go0 ], [ %ry_s, %sub_go1 ]
  %cz = phi <4 x float> [ %rz, %init_stack ], [ %pop_z, %pop_next ], [ %lz, %sub_go0 ], [ %rz_s, %sub_go1 ]
  %s0 = phi float [ 0.0, %init_stack ], [ %pop_s0, %pop_next ], [ %s0, %sub_go0 ], [ %smid, %sub_go1 ]
  %s1 = phi float [ 1.0, %init_stack ], [ %pop_s1, %pop_next ], [ %smid, %sub_go0 ], [ %s1, %sub_go1 ]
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

  %smid0 = fadd contract nsz float %s0, %s1
  %smid = fmul contract nsz float %smid0, 0.5
  %wmid0 = fadd contract nsz float %w_a, %w_b
  %wmid = fmul contract nsz float %wmid0, 0.5
  %dm1 = sub nuw nsw i32 %dep, 1
  %zm_sub = fmul contract nsz float %ray_len, %tmax_cur

  %wm0 = call float @fmax_s(float %w_a, float %wmid)
  %hw0 = fmul contract nsz float %wm0, 0.5
  %wm1 = call float @fmax_s(float %wmid, float %w_b)
  %hw1 = fmul contract nsz float %wm1, 0.5

  %ov0 = call i1 @cp4_overlaps_ray_v4(<4 x float> %lx, <4 x float> %ly, <4 x float> %lz, float %hw0, float %zm_sub)
  %ov1 = call i1 @cp4_overlaps_ray_v4(<4 x float> %rx_s, <4 x float> %ry_s, <4 x float> %rz_s, float %hw1, float %zm_sub)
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
  %c0x = extractelement <4 x float> %cx, i32 0
  %c1x = extractelement <4 x float> %cx, i32 1
  %c2x = extractelement <4 x float> %cx, i32 2
  %c3x = extractelement <4 x float> %cx, i32 3
  %c0y = extractelement <4 x float> %cy, i32 0
  %c1y = extractelement <4 x float> %cy, i32 1
  %c2y = extractelement <4 x float> %cy, i32 2
  %c3y = extractelement <4 x float> %cy, i32 3

  %dy0 = fsub contract nsz float %c1y, %c0y
  %nc0y = fneg float %c0y
  %dx0_e = fsub contract nsz float %c0x, %c1x
  %e0a = fmul contract nsz float %dy0, %nc0y
  %edge0 = call contract nsz float @llvm.fmuladd.f32(float %c0x, float %dx0_e, float %e0a)
  %lt_e0 = fcmp ult float %edge0, 0.0
  br i1 %lt_e0, label %pop_chk, label %chk_e1

chk_e1:
  %dy1 = fsub contract nsz float %c2y, %c3y
  %nc3y = fneg float %c3y
  %dx1_e = fsub contract nsz float %c3x, %c2x
  %e1a = fmul contract nsz float %dy1, %nc3y
  %edge1 = call contract nsz float @llvm.fmuladd.f32(float %c3x, float %dx1_e, float %e1a)
  %lt_e1 = fcmp ult float %edge1, 0.0
  br i1 %lt_e1, label %pop_chk, label %proj_w

proj_w:
  %sx = fsub contract nsz float %c3x, %c0x
  %sy = fsub contract nsz float %c3y, %c0y
  %sx2 = fmul contract nsz float %sx, %sx
  %denom = call contract nsz float @llvm.fmuladd.f32(float %sy, float %sy, float %sx2)
  %dz_l = fcmp ule float %denom, 0.0
  br i1 %dz_l, label %pop_chk, label %eval_hit

eval_hit:
  %nc0x = fneg float %c0x
  %wn0 = fmul contract nsz float %nc0x, %sx
  %wn = call contract nsz float @llvm.fmuladd.f32(float %nc0y, float %sy, float %wn0)
  %w = fdiv contract nsz float %wn, %denom
  %w_ge0 = fcmp oge float %w, 0.0
  %wc0 = select i1 %w_ge0, float %w, float 0.0
  %w_le1 = fcmp ole float %wc0, 1.0
  %wc = select i1 %w_le1, float %wc0, float 1.0
  %ds = fsub contract nsz float %s1, %s0
  %s_hit = call contract nsz float @llvm.fmuladd.f32(float %wc, float %ds, float %s0)
  %dw_l = fsub contract nsz float %w_b, %w_a
  %hw_raw = call contract nsz float @llvm.fmuladd.f32(float %wc, float %dw_l, float %w_a)
  br i1 %is_rib, label %rib_w, label %chk_dist

rib_w:
  ; Cold path: only Ribbon curves (ctype == 2) read normals from %curves_base
  %cid64 = zext i32 %cid_hot to i64
  %rcurve = call ptr @pbrt_curve_resolve(ptr %curves_base, i64 %cid64, ptr %resolved_curve)
  %ru0p = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 6
  %ru1p = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 7
  %n0p = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 8
  %n1p = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 9
  %nap = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 10
  %isp = getelementptr %struct.PbrtCurve, ptr %rcurve, i64 0, i32 11
  %ru0 = load float, ptr %ru0p, align 4
  %ru1 = load float, ptr %ru1p, align 4
  %n0 = load %struct.Vec3f, ptr %n0p, align 4
  %n1 = load %struct.Vec3f, ptr %n1p, align 4
  %na = load float, ptr %nap, align 4
  %inv_sa = load float, ptr %isp, align 4
  %na_z = fcmp oeq float %na, 0.0
  br i1 %na_z, label %rib_scale, label %rib_slerp

rib_slerp:
  %rdu = fsub contract nsz float %ru1, %ru0
  %u_rib = call contract nsz float @llvm.fmuladd.f32(float %s_hit, float %rdu, float %ru0)
  %omu = fsub contract nsz float 1.0, %u_rib
  %a0_s = fmul contract nsz float %omu, %na
  %a1_s = fmul contract nsz float %u_rib, %na
  %s0_r = call float @lml_sinf(float %a0_s)
  %s1_r = call float @lml_sinf(float %a1_s)
  %s0_sc = fmul contract nsz float %s0_r, %inv_sa
  %s1_sc = fmul contract nsz float %s1_r, %inv_sa
  %rn0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n0, float %s0_sc)
  %rn1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n1, float %s1_sc)
  %rns = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rn0, %struct.Vec3f %rn1)
  br label %rib_scale

rib_scale:
  %nhit_r = phi %struct.Vec3f [ %n0, %rib_w ], [ %rns, %rib_slerp ]
  %cf_r = call float @pbrt_vec3_abs_dot(%struct.Vec3f %nhit_r, %struct.Vec3f %dir)
  %hw_rib = fmul contract nsz float %hw_raw, %cf_r
  br label %chk_dist

chk_dist:
  %hit_w = phi float [ %hw_raw, %eval_hit ], [ %hw_rib, %rib_scale ]
  %nhit = phi %struct.Vec3f [ zeroinitializer, %eval_hit ], [ %nhit_r, %rib_scale ]
  %hw_bad = fcmp ule float %hit_w, 0.0
  br i1 %hw_bad, label %pop_chk, label %eval_xy

eval_xy:
  ; Vectorized cubic Bernstein evaluation for X and Y (Z & derivative deferred until hit!)
  %omt = fsub contract nsz float 1.0, %wc
  %omt2 = fmul contract nsz float %omt, %omt
  %wc2 = fmul contract nsz float %wc, %wc
  %b0 = fmul contract nsz float %omt, %omt2
  %b1_0 = fmul contract nsz float %wc, %omt2
  %b1 = fmul contract nsz float %b1_0, 3.0
  %b2_0 = fmul contract nsz float %wc2, %omt
  %b2 = fmul contract nsz float %b2_0, 3.0
  %b3 = fmul contract nsz float %wc, %wc2
  %bv0 = insertelement <4 x float> undef, float %b0, i32 0
  %bv1 = insertelement <4 x float> %bv0, float %b1, i32 1
  %bv2 = insertelement <4 x float> %bv1, float %b2, i32 2
  %bv = insertelement <4 x float> %bv2, float %b3, i32 3

  %px_v = fmul contract nsz <4 x float> %cx, %bv
  %py_v = fmul contract nsz <4 x float> %cy, %bv
  %pcx = call float @hsum4(<4 x float> %px_v)
  %pcy = call float @hsum4(<4 x float> %py_v)
  %pcx2 = fmul contract nsz float %pcx, %pcx
  %dist2 = call contract nsz float @llvm.fmuladd.f32(float %pcy, float %pcy, float %pcx2)
  %hit_w2 = fmul contract nsz float %hit_w, %hit_w
  %r2_lim = fmul contract nsz float %hit_w2, 0.25
  %too_wide = fcmp ugt float %dist2, %r2_lim
  br i1 %too_wide, label %pop_chk, label %chk_z

chk_z:
  %pz_v = fmul contract nsz <4 x float> %cz, %bv
  %pcz = call float @hsum4(<4 x float> %pz_v)
  %z_lim = fmul contract nsz float %ray_len, %tmax_cur
  %z_lt0 = fcmp ule float %pcz, 0.0
  %z_gt = fcmp ugt float %pcz, %z_lim
  %z_bad = or i1 %z_lt0, %z_gt
  br i1 %z_bad, label %pop_chk, label %got_hit

got_hit:
  br i1 %is_shadow, label %ret_one, label %record_best

record_best:
  %t_hit = fmul contract nsz float %pcz, %inv_rl
  %worse = fcmp ugt float %t_hit, %tmax_cur
  br i1 %worse, label %pop_chk, label %update_best

update_best:
  ; Compute derivative (up to positive factor 3) ONLY on confirmed closer hit!
  %tw = fmul contract nsz float %wc, %omt
  %tw2 = fmul contract nsz float %tw, 2.0
  %d0_b = fneg float %omt2
  %d1_b = fsub contract nsz float %omt2, %tw2
  %d2_b = fsub contract nsz float %tw2, %wc2
  %dv0 = insertelement <4 x float> undef, float %d0_b, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %d1_b, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %d2_b, i32 2
  %dv = insertelement <4 x float> %dv2, float %wc2, i32 3

  %dx_dv = fmul contract nsz <4 x float> %cx, %dv
  %dy_dv = fmul contract nsz <4 x float> %cy, %dv
  %dz_dv = fmul contract nsz <4 x float> %cz, %dv
  %dpx0 = call float @hsum4(<4 x float> %dx_dv)
  %dpy0 = call float @hsum4(<4 x float> %dy_dv)
  %dpz0 = call float @hsum4(<4 x float> %dz_dv)
  %dl2a = fmul contract nsz float %dpx0, %dpx0
  %dl2b = call contract nsz float @llvm.fmuladd.f32(float %dpy0, float %dpy0, float %dl2a)
  %dl2 = call contract nsz float @llvm.fmuladd.f32(float %dpz0, float %dpz0, float %dl2b)
  %dl_ok = fcmp ogt float %dl2, 0.0
  %dpx = select i1 %dl_ok, float %dpx0, float %sx
  %dpy = select i1 %dl_ok, float %dpy0, float %sy

  %dist = call float @llvm.sqrt.f32(float %dist2)
  %npcy = fneg float %pcy
  %ef0 = fmul contract nsz float %dpx, %npcy
  %ef = call contract nsz float @llvm.fmuladd.f32(float %pcx, float %dpy, float %ef0)
  %dw_r = fdiv contract nsz float %dist, %hit_w
  %v_pos = fadd contract nsz float 0.5, %dw_r
  %v_neg = fsub contract nsz float 0.5, %dw_r
  %ef_pos = fcmp ogt float %ef, 0.0
  %v_raw = select i1 %ef_pos, float %v_pos, float %v_neg
  %v_ge0 = fcmp oge float %v_raw, 0.0
  %v0_c = select i1 %v_ge0, float %v_raw, float 0.0
  %v_le1 = fcmp ole float %v0_c, 1.0
  %v_hit = select i1 %v_le1, float %v0_c, float 1.0
  br label %pop_chk

pop_chk:
  %tmax_pop = phi float [ %tmax_cur, %sub_only1 ], [ %tmax_cur, %leaf ], [ %tmax_cur, %chk_e1 ], [ %tmax_cur, %proj_w ], [ %tmax_cur, %chk_dist ], [ %tmax_cur, %eval_xy ], [ %tmax_cur, %chk_z ], [ %tmax_cur, %record_best ], [ %t_hit, %update_best ]
  %hit_pop = phi i32 [ %hit_any, %sub_only1 ], [ %hit_any, %leaf ], [ %hit_any, %chk_e1 ], [ %hit_any, %proj_w ], [ %hit_any, %chk_dist ], [ %hit_any, %eval_xy ], [ %hit_any, %chk_z ], [ %hit_any, %record_best ], [ 1, %update_best ]
  %bs_pop = phi float [ %best_s, %sub_only1 ], [ %best_s, %leaf ], [ %best_s, %chk_e1 ], [ %best_s, %proj_w ], [ %best_s, %chk_dist ], [ %best_s, %eval_xy ], [ %best_s, %chk_z ], [ %best_s, %record_best ], [ %s_hit, %update_best ]
  %bv_pop = phi float [ %best_v, %sub_only1 ], [ %best_v, %leaf ], [ %best_v, %chk_e1 ], [ %best_v, %proj_w ], [ %best_v, %chk_dist ], [ %best_v, %eval_xy ], [ %best_v, %chk_z ], [ %best_v, %record_best ], [ %v_hit, %update_best ]
  %bhw_pop = phi float [ %best_hw, %sub_only1 ], [ %best_hw, %leaf ], [ %best_hw, %chk_e1 ], [ %best_hw, %proj_w ], [ %best_hw, %chk_dist ], [ %best_hw, %eval_xy ], [ %best_hw, %chk_z ], [ %best_hw, %record_best ], [ %hit_w, %update_best ]
  %bnh_pop = phi %struct.Vec3f [ %best_nhit, %sub_only1 ], [ %best_nhit, %leaf ], [ %best_nhit, %chk_e1 ], [ %best_nhit, %proj_w ], [ %best_nhit, %chk_dist ], [ %best_nhit, %eval_xy ], [ %best_nhit, %chk_z ], [ %best_nhit, %record_best ], [ %nhit, %update_best ]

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
  store float %tmax_pop, ptr %out_t, align 4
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

define dso_local i32 @pbrt_curve_intersect_hot(ptr readonly captures(none) %hot, ptr readonly captures(none) %curves_base, %struct.Vec3f %ro, %struct.Vec3f %dir, float %ray_len, float %inv_rl, float %tmax_in, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind memory(argmem: readwrite) {
entry:
  %h3 = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 3
  %h4 = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 4
  %wa = load float, ptr %h3, align 4
  %wb = load float, ptr %h4, align 4
  %wmax = call float @fmax_s(float %wa, float %wb)
  %w_bad = fcmp ule float %wmax, 0.0
  %tm_bad = fcmp ule float %tmax_in, 0.0
  %pre_bad0 = or i1 %w_bad, %tm_bad
  %pre_bad = call i1 @llvm.expect.i1(i1 %pre_bad0, i1 false)
  br i1 %pre_bad, label %ret0, label %proj_z_first

proj_z_first:
  %hw = fmul contract nsz float %wmax, 0.5
  %nhw = fneg float %hw

  %h0 = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 0
  %h1 = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 1
  %h2 = getelementptr inbounds %struct.HotCurve, ptr %hot, i64 0, i32 2
  %cpx = load <4 x float>, ptr %h0, align 16
  %cpy = load <4 x float>, ptr %h1, align 16
  %cpz = load <4 x float>, ptr %h2, align 16

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %vrox = call <4 x float> @splat4(float %rox)
  %vroy = call <4 x float> @splat4(float %roy)
  %vroz = call <4 x float> @splat4(float %roz)
  %dx = fsub contract nsz <4 x float> %cpx, %vrox
  %dy = fsub contract nsz <4 x float> %cpy, %vroy
  %dz = fsub contract nsz <4 x float> %cpz, %vroz

  ; Z overlap check BEFORE cross/sqrt(dx2)/right!
  %dirx = extractvalue %struct.Vec3f %dir, 0
  %diry = extractvalue %struct.Vec3f %dir, 1
  %dirz = extractvalue %struct.Vec3f %dir, 2
  %vdirx = call <4 x float> @splat4(float %dirx)
  %vdiry = call <4 x float> @splat4(float %diry)
  %vdirz = call <4 x float> @splat4(float %dirz)
  %rz0 = fmul contract nsz <4 x float> %dx, %vdirx
  %rz1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dy, <4 x float> %vdiry, <4 x float> %rz0)
  %rz = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dz, <4 x float> %vdirz, <4 x float> %rz1)

  %zs1 = shufflevector <4 x float> %rz, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %zmn1 = call <4 x float> @vmin4(<4 x float> %rz, <4 x float> %zs1)
  %zmx1 = call <4 x float> @vmax4(<4 x float> %rz, <4 x float> %zs1)
  %zmn1s = shufflevector <4 x float> %zmn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %zmx1s = shufflevector <4 x float> %zmx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %zmn2 = call <4 x float> @vmin4(<4 x float> %zmn1, <4 x float> %zmn1s)
  %zmx2 = call <4 x float> @vmax4(<4 x float> %zmx1, <4 x float> %zmx1s)
  %mnz = extractelement <4 x float> %zmn2, i32 0
  %mxz = extractelement <4 x float> %zmx2, i32 0
  %zmax0 = fmul contract nsz float %ray_len, %tmax_in
  %zlim0 = fadd contract nsz float %zmax0, %hw
  %oz0 = fcmp oge float %mxz, %nhw
  %oz1 = fcmp ole float %mnz, %zlim0
  %oz = and i1 %oz0, %oz1
  br i1 %oz, label %build_frame_y, label %ret0

build_frame_y:
  ; chord = cp3 - cp0 == d3 - d0
  %d0x = extractelement <4 x float> %dx, i32 0
  %d3x = extractelement <4 x float> %dx, i32 3
  %d0y = extractelement <4 x float> %dy, i32 0
  %d3y = extractelement <4 x float> %dy, i32 3
  %d0z = extractelement <4 x float> %dz, i32 0
  %d3z = extractelement <4 x float> %dz, i32 3
  %chx = fsub contract nsz float %d3x, %d0x
  %chy = fsub contract nsz float %d3y, %d0y
  %chz = fsub contract nsz float %d3z, %d0z

  ; dx0 = cross(dir, chord)
  %cx0a = fmul contract nsz float %diry, %chz
  %cx0b = fmul contract nsz float %dirz, %chy
  %dx0x = fsub contract nsz float %cx0a, %cx0b
  %cy0a = fmul contract nsz float %dirz, %chx
  %cy0b = fmul contract nsz float %dirx, %chz
  %dx0y = fsub contract nsz float %cy0a, %cy0b
  %cz0a = fmul contract nsz float %dirx, %chy
  %cz0b = fmul contract nsz float %diry, %chx
  %dx0z = fsub contract nsz float %cz0a, %cz0b

  %dx2a = fmul contract nsz float %dx0x, %dx0x
  %dx2b = call contract nsz float @llvm.fmuladd.f32(float %dx0y, float %dx0y, float %dx2a)
  %dx2 = call contract nsz float @llvm.fmuladd.f32(float %dx0z, float %dx0z, float %dx2b)
  %dx_ok0 = fcmp ogt float %dx2, 0.0
  %dx_ok = call i1 @llvm.expect.i1(i1 %dx_ok0, i1 true)
  br i1 %dx_ok, label %fast_proj_y, label %make_dx

fast_proj_y:
  ; Zero-sqrt, zero-div narrow-axis Y early rejection in <4 x float>
  %vdx0x = call <4 x float> @splat4(float %dx0x)
  %vdx0y = call <4 x float> @splat4(float %dx0y)
  %vdx0z = call <4 x float> @splat4(float %dx0z)
  %uy0 = fmul contract nsz <4 x float> %dx, %vdx0x
  %uy1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dy, <4 x float> %vdx0y, <4 x float> %uy0)
  %uy = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dz, <4 x float> %vdx0z, <4 x float> %uy1)

  %uys1 = shufflevector <4 x float> %uy, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %uymn1 = call <4 x float> @vmin4(<4 x float> %uy, <4 x float> %uys1)
  %uymx1 = call <4 x float> @vmax4(<4 x float> %uy, <4 x float> %uys1)
  %uymn1s = shufflevector <4 x float> %uymn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %uymx1s = shufflevector <4 x float> %uymx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %uymn2 = call <4 x float> @vmin4(<4 x float> %uymn1, <4 x float> %uymn1s)
  %uymx2 = call <4 x float> @vmax4(<4 x float> %uymx1, <4 x float> %uymx1s)
  %umny = extractelement <4 x float> %uymn2, i32 0
  %umxy = extractelement <4 x float> %uymx2, i32 0
  %numxy = fneg float %umxy
  %dout = call float @fmax_s(float %numxy, float %umny)
  %out_pos = fcmp ogt float %dout, 0.0
  br i1 %out_pos, label %chk_dout_sq, label %norm_dx

chk_dout_sq:
  %dout2 = fmul contract nsz float %dout, %dout
  %hw2 = fmul contract nsz float %hw, %hw
  %lim2 = fmul contract nsz float %hw2, %dx2
  %miss_y = fcmp ogt float %dout2, %lim2
  br i1 %miss_y, label %ret0, label %norm_dx

norm_dx:
  %dx_len = call float @llvm.sqrt.f32(float %dx2)
  %inv_dx = fdiv contract nsz float 1.0, %dx_len
  %upx0 = fmul contract nsz float %dx0x, %inv_dx
  %upy0 = fmul contract nsz float %dx0y, %inv_dx
  %upz0 = fmul contract nsz float %dx0z, %inv_dx
  %vinv_dx = call <4 x float> @splat4(float %inv_dx)
  %ry_a = fmul contract nsz <4 x float> %uy, %vinv_dx
  br label %proj_x

make_dx:
  ; Inline orthonormal fallback vector perpendicular to unit dir (zero call -> zero spills on fast path!)
  %adx_fb = call float @llvm.fabs.f32(float %dirx)
  %ady_fb = call float @llvm.fabs.f32(float %diry)
  %use_x_fb = fcmp ogt float %adx_fb, %ady_fb
  %c_fb = select i1 %use_x_fb, float %dirx, float %diry
  %l2_fb0 = fmul contract nsz float %c_fb, %c_fb
  %l2_fb = call contract nsz float @llvm.fmuladd.f32(float %dirz, float %dirz, float %l2_fb0)
  %len_fb = call float @llvm.sqrt.f32(float %l2_fb)
  %inv_fb = fdiv contract nsz float 1.0, %len_fb
  %ndirz = fneg float %dirz
  %ndiry = fneg float %diry
  %ux_a = fmul contract nsz float %ndirz, %inv_fb
  %uz_a = fmul contract nsz float %dirx, %inv_fb
  %uy_b = fmul contract nsz float %dirz, %inv_fb
  %uz_b = fmul contract nsz float %ndiry, %inv_fb
  %upx1 = select i1 %use_x_fb, float %ux_a, float 0.0
  %upy1 = select i1 %use_x_fb, float 0.0, float %uy_b
  %upz1 = select i1 %use_x_fb, float %uz_a, float %uz_b
  %vupx1 = call <4 x float> @splat4(float %upx1)
  %vupy1 = call <4 x float> @splat4(float %upy1)
  %vupz1 = call <4 x float> @splat4(float %upz1)
  %by0 = fmul contract nsz <4 x float> %dx, %vupx1
  %by1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dy, <4 x float> %vupy1, <4 x float> %by0)
  %ry_b = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dz, <4 x float> %vupz1, <4 x float> %by1)
  %bys1 = shufflevector <4 x float> %ry_b, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %bymn1 = call <4 x float> @vmin4(<4 x float> %ry_b, <4 x float> %bys1)
  %bymx1 = call <4 x float> @vmax4(<4 x float> %ry_b, <4 x float> %bys1)
  %bymn1s = shufflevector <4 x float> %bymn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %bymx1s = shufflevector <4 x float> %bymx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %bymn2 = call <4 x float> @vmin4(<4 x float> %bymn1, <4 x float> %bymn1s)
  %bymx2 = call <4 x float> @vmax4(<4 x float> %bymx1, <4 x float> %bymx1s)
  %mny = extractelement <4 x float> %bymn2, i32 0
  %mxy = extractelement <4 x float> %bymx2, i32 0
  %oy0 = fcmp oge float %mxy, %nhw
  %oy1 = fcmp ole float %mny, %hw
  %oy = and i1 %oy0, %oy1
  br i1 %oy, label %proj_x, label %ret0

proj_x:
  %upx = phi float [ %upx0, %norm_dx ], [ %upx1, %make_dx ]
  %upy = phi float [ %upy0, %norm_dx ], [ %upy1, %make_dx ]
  %upz = phi float [ %upz0, %norm_dx ], [ %upz1, %make_dx ]
  %ry = phi <4 x float> [ %ry_a, %norm_dx ], [ %ry_b, %make_dx ]

  ; right = cross(newup, dir)
  %rxa = fmul contract nsz float %upy, %dirz
  %rxb = fmul contract nsz float %upz, %diry
  %rgx = fsub contract nsz float %rxa, %rxb
  %rya = fmul contract nsz float %upz, %dirx
  %ryb = fmul contract nsz float %upx, %dirz
  %rgy = fsub contract nsz float %rya, %ryb
  %rza = fmul contract nsz float %upx, %diry
  %rzb = fmul contract nsz float %upy, %dirx
  %rgz = fsub contract nsz float %rza, %rzb

  %vrgx = call <4 x float> @splat4(float %rgx)
  %vrgy = call <4 x float> @splat4(float %rgy)
  %vrgz = call <4 x float> @splat4(float %rgz)
  %rx0 = fmul contract nsz <4 x float> %dx, %vrgx
  %rx1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dy, <4 x float> %vrgy, <4 x float> %rx0)
  %rx = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %dz, <4 x float> %vrgz, <4 x float> %rx1)

  %xs1 = shufflevector <4 x float> %rx, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %xmn1 = call <4 x float> @vmin4(<4 x float> %rx, <4 x float> %xs1)
  %xmx1 = call <4 x float> @vmax4(<4 x float> %rx, <4 x float> %xs1)
  %xmn1s = shufflevector <4 x float> %xmn1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %xmx1s = shufflevector <4 x float> %xmx1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %xmn2 = call <4 x float> @vmin4(<4 x float> %xmn1, <4 x float> %xmn1s)
  %xmx2 = call <4 x float> @vmax4(<4 x float> %xmx1, <4 x float> %xmx1s)
  %mnx = extractelement <4 x float> %xmn2, i32 0
  %mxx = extractelement <4 x float> %xmx2, i32 0
  %ox0 = fcmp oge float %mxx, %nhw
  %ox1 = fcmp ole float %mnx, %hw
  %ox_raw = and i1 %ox0, %ox1
  %ox = call i1 @llvm.expect.i1(i1 %ox_raw, i1 false)
  br i1 %ox, label %do_subdiv, label %ret0

do_subdiv:
  %res_sub = call i32 @curve_subdiv_hot(<4 x float> %rx, <4 x float> %ry, <4 x float> %rz, ptr %hot, ptr %curves_base, %struct.Vec3f %dir, float %ray_len, float %inv_rl, float %tmax_in, ptr %out_t, ptr %out_s, ptr %out_v, ptr %out_hw, ptr %out_nhit)
  ret i32 %res_sub

ret0:
  ret i32 0
}

; Raw intersection directly on %struct.PbrtCurve* (for generic leaves / non-HotCurve callers)
define dso_local i32 @pbrt_curve_intersect_raw(ptr readonly captures(none) %curve, %struct.Vec3f %ro, %struct.Vec3f %dir, float %ray_len, float %inv_rl, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_s, ptr writeonly captures(none) %out_v, ptr writeonly captures(none) %out_hw, ptr writeonly captures(none) %out_nhit) nounwind memory(argmem: readwrite) {
entry:
  %hot = alloca %struct.HotCurve, align 16
  call void @pbrt_curve_pack_hot(ptr %curve, i32 0, ptr %hot)
  %r = call i32 @pbrt_curve_intersect_hot(ptr %hot, ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %dir, float %ray_len, float %inv_rl, float %tmax, ptr %out_t, ptr %out_s, ptr %out_v, ptr %out_hw, ptr %out_nhit)
  ret i32 %r
}

; Deferred SurfaceInteraction construction (called AT MOST ONCE per ray on final winning curve!)
define dso_local void @pbrt_curve_fill_si(ptr readonly captures(none) %curve, i32 %curve_id, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Vec3f %dir, float %t_hit, float %s_hit, float %v_hit, float %hw_hit, %struct.Vec3f %nhit, ptr noalias writeonly captures(none) %out_si) nounwind memory(argmem: readwrite) {
entry:
  %cp_seg = alloca [4 x %struct.Vec3f], align 4
  %dx_fb = alloca %struct.Vec3f, align 4
  %dy_fb = alloca %struct.Vec3f, align 4
  %dpdu_a = alloca %struct.Vec3f, align 4

  %f6 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 7
  %f12 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %uMin = load float, ptr %f6, align 4
  %uMax = load float, ptr %f7, align 4
  %ct_raw = load i32, ptr %f12, align 4
  %ctype = and i32 %ct_raw, 3
  %pre_b = and i32 %ct_raw, 256
  %is_pre = icmp ne i32 %pre_b, 0
  %is_rib = icmp eq i32 %ctype, 2
  %u0z = fcmp oeq float %uMin, 0.0
  %u1o = fcmp oeq float %uMax, 1.0
  %full_u = and i1 %u0z, %u1o
  %skip_b = or i1 %is_pre, %full_u
  br i1 %skip_b, label %load_cp, label %do_blos

do_blos:
  call void @cubic_subseg(ptr %curve, float %uMin, float %uMax, ptr %cp_seg)
  br label %load_cp

load_cp:
  %cp_src = phi ptr [ %curve, %entry ], [ %cp_seg, %do_blos ]
  %s0 = load %struct.Vec3f, ptr %cp_src, align 4
  %s1p = getelementptr %struct.Vec3f, ptr %cp_src, i64 1
  %s2p = getelementptr %struct.Vec3f, ptr %cp_src, i64 2
  %s3p = getelementptr %struct.Vec3f, ptr %cp_src, i64 3
  %s1 = load %struct.Vec3f, ptr %s1p, align 4
  %s2 = load %struct.Vec3f, ptr %s2p, align 4
  %s3 = load %struct.Vec3f, ptr %s3p, align 4

  %du_seg = fsub float %uMax, %uMin
  %u_raw = call float @llvm.fmuladd.f32(float %s_hit, float %du_seg, float %uMin)
  %u_hit = call float @pbrt_clampf(float %u_raw, float %uMin, float %uMax)
  br i1 %is_pre, label %dpdu_pre, label %dpdu_full

dpdu_pre:
  %du_ok = fcmp ogt float %du_seg, 0.0
  %inv_du = fdiv float 1.0, %du_seg
  %w_seg = call float @pbrt_clampf(float %s_hit, float 0.0, float 1.0)
  %pt_i0 = call %struct.Vec3f @eval_cubic_deriv_vals(%struct.Vec3f %s0, %struct.Vec3f %s1, %struct.Vec3f %s2, %struct.Vec3f %s3, float %w_seg, ptr %dpdu_a)
  %dpdu_loc = load %struct.Vec3f, ptr %dpdu_a, align 4
  %inv_du_s = select i1 %du_ok, float %inv_du, float 1.0
  %dpdu_p = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdu_loc, float %inv_du_s)
  br label %dpdu_ready

dpdu_full:
  %fc0 = load %struct.Vec3f, ptr %curve, align 4
  %fc1p = getelementptr %struct.Vec3f, ptr %curve, i64 1
  %fc2p = getelementptr %struct.Vec3f, ptr %curve, i64 2
  %fc3p = getelementptr %struct.Vec3f, ptr %curve, i64 3
  %fc1 = load %struct.Vec3f, ptr %fc1p, align 4
  %fc2 = load %struct.Vec3f, ptr %fc2p, align 4
  %fc3 = load %struct.Vec3f, ptr %fc3p, align 4
  %pt_i1 = call %struct.Vec3f @eval_cubic_deriv_vals(%struct.Vec3f %fc0, %struct.Vec3f %fc1, %struct.Vec3f %fc2, %struct.Vec3f %fc3, float %u_hit, ptr %dpdu_a)
  %dpdu_f = load %struct.Vec3f, ptr %dpdu_a, align 4
  br label %dpdu_ready

dpdu_ready:
  %dpdu = phi %struct.Vec3f [ %dpdu_p, %dpdu_pre ], [ %dpdu_f, %dpdu_full ]
  br i1 %is_rib, label %dpdv_rib, label %dpdv_flat_cyl

dpdv_rib:
  %cr_r = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %nhit, %struct.Vec3f %dpdu)
  %nr_r = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr_r)
  %dv_r = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %nr_r, float %hw_hit)
  br label %dpdv_done

dpdv_flat_cyl:
  ; Reconstruct orthonormal ray-curve basis (right, newup, dir) once for winning hit
  %chord = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %s3, %struct.Vec3f %s0)
  %dx0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dir, %struct.Vec3f %chord)
  %dx2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dx0)
  %dx_ok = fcmp ogt float %dx2, 0.0
  br i1 %dx_ok, label %basis_norm, label %basis_fb

basis_norm:
  %dx_len = call float @llvm.sqrt.f32(float %dx2)
  %inv_dx = fdiv float 1.0, %dx_len
  %up_a = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dx0, float %inv_dx)
  br label %basis_ready

basis_fb:
  call void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %dir, ptr %dx_fb, ptr %dy_fb)
  %up_b = load %struct.Vec3f, ptr %dx_fb, align 4
  br label %basis_ready

basis_ready:
  %newup = phi %struct.Vec3f [ %up_a, %basis_norm ], [ %up_b, %basis_fb ]
  %right = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %newup, %struct.Vec3f %dir)

  %dupx = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %right)
  %dupy = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %newup)
  %dupz = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dir)
  %du_pl = call %struct.Vec3f @pbrt_vec3_make(float %dupx, float %dupy, float %dupz)
  %ndupy = fneg float %dupy
  %dvp0 = call %struct.Vec3f @pbrt_vec3_make(float %ndupy, float %dupx, float 0.0)
  %dvp_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dvp0)
  %dvp_ok = fcmp ogt float %dvp_l2, 0.0
  %dvp_fb = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %dvp1 = select i1 %dvp_ok, %struct.Vec3f %dvp0, %struct.Vec3f %dvp_fb
  %dvp_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dvp1)
  %dvp_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dvp_n, float %hw_hit)
  %is_cyl = icmp eq i32 %ctype, 1
  br i1 %is_cyl, label %rot_cyl, label %dpdv_to_w

rot_cyl:
  %theta = call contract nsz float @llvm.fmuladd.f32(float %v_hit, float 180.0, float -90.0)
  %rad = fmul contract nsz float %theta, 0x3F91DF46A0000000 ; pi/180
  %sc_rot = call { float, float } @pbrt_fast_sincosf(float %rad)
  %s_rot = extractvalue { float, float } %sc_rot, 0
  %c_rot = extractvalue { float, float } %sc_rot, 1
  %omc = fsub float 1.0, %c_rot
  %k_ax = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %du_pl)
  %kxv = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %k_ax, %struct.Vec3f %dvp_sc)
  %kdv = call float @pbrt_vec3_dot(%struct.Vec3f %k_ax, %struct.Vec3f %dvp_sc)
  %k_fac = fmul float %kdv, %omc
  %t_v = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dvp_sc, float %c_rot)
  %t_c = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %kxv, float %s_rot)
  %t_k = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %k_ax, float %k_fac)
  %t_vc = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %t_v, %struct.Vec3f %t_c)
  %dvp_rot = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %t_vc, %struct.Vec3f %t_k)
  br label %dpdv_to_w

dpdv_to_w:
  %dvp_fin = phi %struct.Vec3f [ %dvp_sc, %basis_ready ], [ %dvp_rot, %rot_cyl ]
  %fx = extractvalue %struct.Vec3f %dvp_fin, 0
  %fy = extractvalue %struct.Vec3f %dvp_fin, 1
  %fz = extractvalue %struct.Vec3f %dvp_fin, 2
  %w_x = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %right, float %fx)
  %w_y = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %newup, float %fy)
  %w_z = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dir, float %fz)
  %w_xy = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %w_x, %struct.Vec3f %w_y)
  %dv_fc = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %w_xy, %struct.Vec3f %w_z)
  br label %dpdv_done

dpdv_done:
  %dpdv = phi %struct.Vec3f [ %dv_r, %dpdv_rib ], [ %dv_fc, %dpdv_to_w ]
  %nc0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %n_raw = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nc0)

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
  %n_fin = select i1 %do_rev, %struct.Vec3f %n_neg, %struct.Vec3f %n_raw

  %dt = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t_hit)
  %p_hit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %dt)
  %p_err = call %struct.Vec3f @pbrt_vec3_make(float %hw_hit, float %hw_hit, float %hw_hit)
  %wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dir)
  %uv0 = insertvalue %struct.Vec2f undef, float %u_hit, 0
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
  %t_a = alloca float, align 4
  %s_a = alloca float, align 4
  %v_a = alloca float, align 4
  %hw_a = alloca float, align 4
  %nh_a = alloca %struct.Vec3f, align 4

  %rd_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_l2, 0.0
  %tm_bad = fcmp ule float %tmax, 0.0
  %bad = or i1 %rd_bad, %tm_bad
  br i1 %bad, label %ret0, label %go

go:
  %rl = call float @llvm.sqrt.f32(float %rd_l2)
  %inv_rl = fdiv float 1.0, %rl
  %dir = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %inv_rl)
  %is_sh = icmp eq ptr %out_si, null
  br i1 %is_sh, label %do_sh, label %do_hit

do_sh:
  %rs = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %dir, float %rl, float %inv_rl, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null)
  ret i32 %rs

do_hit:
  %rh = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %dir, float %rl, float %inv_rl, float %tmax, ptr %t_a, ptr %s_a, ptr %v_a, ptr %hw_a, ptr %nh_a)
  %ok = icmp ne i32 %rh, 0
  br i1 %ok, label %fill, label %ret0

fill:
  %th = load float, ptr %t_a, align 4
  %sh = load float, ptr %s_a, align 4
  %vh = load float, ptr %v_a, align 4
  %hwh = load float, ptr %hw_a, align 4
  %nh = load %struct.Vec3f, ptr %nh_a, align 4
  call void @pbrt_curve_fill_si(ptr %curve, i32 %curve_id, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Vec3f %dir, float %th, float %sh, float %vh, float %hwh, %struct.Vec3f %nh, ptr %out_si)
  ret i32 1

ret0:
  ret i32 0
}

define dso_local i32 @pbrt_curve_intersect_p(ptr readonly captures(none) %curve, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind memory(argmem: read) {
entry:
  %rd_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_l2, 0.0
  %tm_bad = fcmp ule float %tmax, 0.0
  %bad = or i1 %rd_bad, %tm_bad
  br i1 %bad, label %ret0, label %go

go:
  %rl = call float @llvm.sqrt.f32(float %rd_l2)
  %inv_rl = fdiv float 1.0, %rl
  %dir = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %inv_rl)
  %r = call i32 @pbrt_curve_intersect_raw(ptr %curve, %struct.Vec3f %ro, %struct.Vec3f %dir, float %rl, float %inv_rl, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null)
  ret i32 %r

ret0:
  ret i32 0
}
