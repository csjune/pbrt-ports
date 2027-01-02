; lib/core/shapes_ext.ll -- Phase 6 extended shapes:
;   1. BilinearPatch (PbrtShape kind=3): exact Ramsey et al. quadratic intersection,
;      world bounds, surface area, shading normal & UV interpolation.
;   2. LoopSubdiv (@pbrt_loopsubdiv_build): Loop subdivision surface tessellator
;      with Warren interior vertex weights & boundary rules, emitting PbrtTriMesh buffers.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}

; Stored in PbrtShape.extra_ptr when kind == 3 (world-space control points)
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 0..3: p00, p01, p10, p11
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 4..7: n00, n01, n10, n11
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, ; 8..11: uv00, uv01, uv10, uv11
  i32, i32, ptr                                               ; 12: has_n, 13: has_uv, 14: borrowed sampling distribution
}

; 64-byte 1-cache-line hot bilinear patch record for CWBVH8 leaf-order cache locality:
;  0: p00, 1: p10, 2: p01, 3: p11 (48B)
;  4: shape_id (index in PbrtBVH.shapes[]), 5: alpha_tex_id (-1=opaque, >=0=tex id),
;  6: face_index, 7: flags (bit 0=has_uv, bit 1=flip_n, bit 2=has_n) (16B)
%struct.HotBLP = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  i32, i32, i32, i32
}

; Must match lib/scene/scene.ll & parser.ll
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }

; 16-byte aligned open-addressed edge-split hash table slot (4 slots/CL; val == 0 means empty)
%struct.DispEdgeSlot = type { i64, i32, i32 }

; Mutable state for pbrt-v4 TriQuadMesh::Displace / Refine:
; 0:P, 1:N, 2:UV, 3:nv, 4:vcap, 5:I, 6:nt, 7:tcap,
; 8:ht_slots (DispEdgeSlot*, val==0 empty, val>=1 vmid), 9:ht_cap (i64 pow2), 10:ht_cnt (i64),
; 11:oom_flag (i32)
%struct.DispState = type {
  ptr, ptr, ptr, i32, i32,
  ptr, i32, i32,
  ptr, i64, i64,
  i32
}
%struct.DispEvalCtx = type { ptr, ptr, ptr, ptr, i32 }
%struct.DispNormCtx = type { ptr }
%struct.DispXformCtx = type { ptr, ptr, ptr, i1 }
%struct.DispAccumCtx = type { ptr, ptr, ptr, i32, ptr }
; Parallel BFS displacement refinement structs (modeled on v4o/c level-synchronous BFS)
%struct.DispOrder = type { ptr, i64, i64 } ; split flags, next node, next leaf
%struct.BfsSplitTri = type { i32, i32, i32 }
%struct.BfsNewEdge = type { i32, i32, i32 }
%struct.BfsNewEdgeVec = type { ptr, i64, i64 }
%struct.BfsRehashCtx = type { ptr, ptr, i64 }
; 0:chunk_start(i64*), 1:cur_tris(i32*), 2:pts(Vec3f*), 3:splits(BfsSplitTri*),
; 4:chunk_done(i64*), 5:chunk_split(i64*), 6:renderFromObject, 7:force_stop(i32), 8:max_dist(float),
; 9:out_tris(i32*), 10:done_off(i64*),
; 11:ht(DispEdgeSlot*), 12:ht_mask(i64), 13:split_slots(i32*), 14:chunk_new_edges(BfsNewEdgeVec*), 15:oom_flag(i32),
; 16:p_data(Vec3f*), 17:n_data(Vec3f*), 18:uv_data(Vec2f*), 19:base_vert(i64), 20:new_vert_off(i64*),
; 21:next_tris(i32*), 22:split_off(i64*), 23:split_flags(i8*)
%struct.BfsLevelCtx = type {
  ptr, ptr, ptr, ptr,
  ptr, ptr, ptr, i32, float,
  ptr, ptr,
  ptr, i64, ptr, ptr, i32,
  ptr, ptr, ptr, i64, ptr,
  ptr, ptr, ptr
}

declare i1 @pbrt_tri_has_faces(ptr) nounwind
declare i32 @pbrt_tri_face_index(ptr, i32) nounwind
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare ptr @lml_alloc(i64)
declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare %struct.Frame @pbrt_rotate_from_to_rows(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_frame_to_local_unfused(%struct.Frame, %struct.Vec3f) nounwind memory(none)
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_shading_tangents(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) nounwind memory(none)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare <4 x float> @llvm.fma.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare i1 @llvm.expect.i1(i1, i1)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)
declare float @pbrt_gamma(i32) memory(none)
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_proc_tex_eval_float_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, i32) nounwind

; ============================================================================
; BilinearPatch: Bounds, Area, Exact Intersection
; ============================================================================

define internal float @ext_lerpf(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %one_minus = fsub float 1.0, %t
  %left = fmul float %one_minus, %a
  %right = fmul float %t, %b
  %r = fadd float %left, %right
  ret float %r
}

define internal %struct.Vec3f @v3_lerp(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx = call float @ext_lerpf(float %t, float %ax, float %bx)
  %ry = call float @ext_lerpf(float %t, float %ay, float %by)
  %rz = call float @ext_lerpf(float %t, float %az, float %bz)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define dso_local %struct.Bounds3f @pbrt_bilinear_bounds(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %bad = icmp eq ptr %d, null
  br i1 %bad, label %ret_e, label %comp
ret_e:
  %eb = call %struct.Bounds3f @pbrt_bounds3_empty()
  ret %struct.Bounds3f %eb
comp:
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %p00 = load %struct.Vec3f, ptr %f0, align 4
  %p01 = load %struct.Vec3f, ptr %f1, align 4
  %p10 = load %struct.Vec3f, ptr %f2, align 4
  %p11 = load %struct.Vec3f, ptr %f3, align 4
  %b0 = call %struct.Bounds3f @pbrt_bounds3_empty()
  %b1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b0, %struct.Vec3f %p00)
  %b2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b1, %struct.Vec3f %p01)
  %b3 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b2, %struct.Vec3f %p10)
  %b4 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b3, %struct.Vec3f %p11)
  ret %struct.Bounds3f %b4
}

declare i1 @pbrt_patch_rectangular(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)

define dso_local float @pbrt_bilinear_area(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %grid = alloca [16 x %struct.Vec3f], align 16
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %bad = icmp eq ptr %d, null
  br i1 %bad, label %ret0, label %comp
ret0:
  ret float 0.0
comp:
  %corners = load [4 x %struct.Vec3f], ptr %d, align 4
  %p00 = extractvalue [4 x %struct.Vec3f] %corners, 0
  %p01 = extractvalue [4 x %struct.Vec3f] %corners, 1
  %p10 = extractvalue [4 x %struct.Vec3f] %corners, 2
  %p11 = extractvalue [4 x %struct.Vec3f] %corners, 3
  %rect = call i1 @pbrt_patch_rectangular(%struct.Vec3f %p00, %struct.Vec3f %p01, %struct.Vec3f %p10, %struct.Vec3f %p11)
  br i1 %rect, label %rectangle, label %points
rectangle:
  %a = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %b = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %la = call float @pbrt_vec3_len(%struct.Vec3f %a)
  %lb = call float @pbrt_vec3_len(%struct.Vec3f %b)
  %area = fmul float %la, %lb
  ret float %area
points:
  ; Build the 4 by 4 grid first. A midpoint Jacobian per cell is
  ; equivalent in real arithmetic but changes the rounded light flux.
  %i = phi i64 [ 0, %comp ], [ %next, %points ]
  %x = lshr i64 %i, 2
  %y = and i64 %i, 3
  %xf = uitofp i64 %x to float
  %yf = uitofp i64 %y to float
  %u = fdiv float %xf, 3.0
  %v = fdiv float %yf, 3.0
  %lo = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %p00, %struct.Vec3f %p01)
  %hi = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %p10, %struct.Vec3f %p11)
  %pt = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %lo, %struct.Vec3f %hi)
  %dst = getelementptr %struct.Vec3f, ptr %grid, i64 %i
  store %struct.Vec3f %pt, ptr %dst, align 4
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, 16
  br i1 %more, label %points, label %cells
cells:
  %j = phi i64 [ 0, %points ], [ %j1, %cells ]
  %sum = phi float [ 0.0, %points ], [ %acc, %cells ]
  %row = udiv i64 %j, 3
  %k = add nuw i64 %row, %j
  %q00 = getelementptr %struct.Vec3f, ptr %grid, i64 %k
  %q01 = getelementptr %struct.Vec3f, ptr %q00, i64 1
  %q10 = getelementptr %struct.Vec3f, ptr %q00, i64 4
  %q11 = getelementptr %struct.Vec3f, ptr %q00, i64 5
  %v00 = load %struct.Vec3f, ptr %q00, align 4
  %v01 = load %struct.Vec3f, ptr %q01, align 4
  %v10 = load %struct.Vec3f, ptr %q10, align 4
  %v11 = load %struct.Vec3f, ptr %q11, align 4
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v11, %struct.Vec3f %v00)
  %d1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v10, %struct.Vec3f %v01)
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %d0, %struct.Vec3f %d1)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %cross)
  %cell = fmul float %len, 0.5
  %acc = fadd float %sum, %cell
  %j1 = add nuw i64 %j, 1
  %again = icmp ult i64 %j1, 9
  br i1 %again, label %cells, label %done
done:
  ret float %acc
}

%struct.DirectionCone = type { %struct.Vec3f, float }

define internal i1 @same_corner(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %a, 0
  %y = extractvalue %struct.Vec3f %a, 1
  %z = extractvalue %struct.Vec3f %a, 2
  %u = extractvalue %struct.Vec3f %b, 0
  %v = extractvalue %struct.Vec3f %b, 1
  %w = extractvalue %struct.Vec3f %b, 2
  %a0 = fcmp oeq float %x, %u
  %a1 = fcmp oeq float %y, %v
  %a2 = fcmp oeq float %z, %w
  %xy = and i1 %a0, %a1
  %xyz = and i1 %xy, %a2
  ret i1 %xyz
}

define internal %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %du, %struct.Vec3f %dv, i1 %supplied, %struct.Vec3f %shade, i1 %reverse) nounwind memory(none) alwaysinline {
entry:
  %cr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %du, %struct.Vec3f %dv)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr)
  br i1 %supplied, label %smooth, label %geometric
smooth:
  %ns = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %n, %struct.Vec3f %shade)
  ret %struct.Vec3f %ns
geometric:
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n)
  %ng = select i1 %reverse, %struct.Vec3f %nn, %struct.Vec3f %n
  ret %struct.Vec3f %ng
}

; Keep the parameter order 00, 10, 01, 11 even though the packed
; patch stores the two middle vertices in the opposite order.
define internal %struct.Vec3f @patch_normal_sum(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %d) nounwind memory(none) alwaysinline {
entry:
  %ab = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b)
  %abc = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ab, %struct.Vec3f %c)
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %abc, %struct.Vec3f %d)
  ret %struct.Vec3f %sum
}

define dso_local %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %empty = icmp eq ptr %d, null
  br i1 %empty, label %all, label %prepare
prepare:
  %rp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %sp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %r = load i32, ptr %rp, align 4
  %s = load i32, ptr %sp, align 4
  %orient = xor i32 %r, %s
  %reverse = trunc i32 %orient to i1
  %np = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 12
  %has = load i32, ptr %np, align 4
  %provided = icmp ne i32 %has, 0
  br i1 %provided, label %read_normals, label %classify
read_normals:
  %ns = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 4
  %nv = load [4 x %struct.Vec3f], ptr %ns, align 4
  br label %classify
classify:
  %normals = phi [4 x %struct.Vec3f] [ %nv, %read_normals ], [ zeroinitializer, %prepare ]
  %a = extractvalue [4 x %struct.Vec3f] %normals, 0
  %b = extractvalue [4 x %struct.Vec3f] %normals, 2
  %c = extractvalue [4 x %struct.Vec3f] %normals, 1
  %e = extractvalue [4 x %struct.Vec3f] %normals, 3
  %corners = load [4 x %struct.Vec3f], ptr %d, align 4
  %p00 = extractvalue [4 x %struct.Vec3f] %corners, 0
  %p10 = extractvalue [4 x %struct.Vec3f] %corners, 2
  %p01 = extractvalue [4 x %struct.Vec3f] %corners, 1
  %p11 = extractvalue [4 x %struct.Vec3f] %corners, 3
  %t0 = call i1 @same_corner(%struct.Vec3f %p00, %struct.Vec3f %p10)
  %t1 = call i1 @same_corner(%struct.Vec3f %p10, %struct.Vec3f %p11)
  %t2 = call i1 @same_corner(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %t3 = call i1 @same_corner(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %t01 = or i1 %t0, %t1
  %t23 = or i1 %t2, %t3
  %collapsed = or i1 %t01, %t23
  br i1 %collapsed, label %triangle, label %quad
triangle:
  %u0 = call %struct.Vec3f @v3_lerp(float 0.5, %struct.Vec3f %p00, %struct.Vec3f %p01)
  %u1 = call %struct.Vec3f @v3_lerp(float 0.5, %struct.Vec3f %p10, %struct.Vec3f %p11)
  %v0 = call %struct.Vec3f @v3_lerp(float 0.5, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %v1 = call %struct.Vec3f @v3_lerp(float 0.5, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %du = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %u1, %struct.Vec3f %u0)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %sum = call %struct.Vec3f @patch_normal_sum(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %e)
  %average = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum, float 0.25)
  %tn = call %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %du, %struct.Vec3f %dv, i1 %provided, %struct.Vec3f %average, i1 %reverse)
  br label %make
quad:
  %x0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %y0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %x1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %y1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00, %struct.Vec3f %p10)
  %x2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00, %struct.Vec3f %p01)
  %y2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %x3 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p11)
  %y3 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p11)
  %n00 = call %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %x0, %struct.Vec3f %y0, i1 %provided, %struct.Vec3f %a, i1 %reverse)
  %n10 = call %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %x1, %struct.Vec3f %y1, i1 %provided, %struct.Vec3f %b, i1 %reverse)
  %n01 = call %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %x2, %struct.Vec3f %y2, i1 %provided, %struct.Vec3f %c, i1 %reverse)
  %n11 = call %struct.Vec3f @oriented_patch_normal(%struct.Vec3f %x3, %struct.Vec3f %y3, i1 %provided, %struct.Vec3f %e, i1 %reverse)
  %nsum = call %struct.Vec3f @patch_normal_sum(%struct.Vec3f %n00, %struct.Vec3f %n10, %struct.Vec3f %n01, %struct.Vec3f %n11)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nsum)
  %len = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %valid = fcmp ogt float %len, 0.0
  br i1 %valid, label %spread, label %all
spread:
  %d00 = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %n00)
  %d10 = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %n10)
  %d01 = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %n01)
  %d11 = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %n11)
  %m0 = call float @llvm.minnum.f32(float %d00, float %d01)
  %m1 = call float @llvm.minnum.f32(float %d10, float %d11)
  %ct = call float @llvm.minnum.f32(float %m0, float %m1)
  %lo = call float @llvm.maxnum.f32(float %ct, float -1.0)
  %hi = call float @llvm.minnum.f32(float %lo, float 1.0)
  br label %make
make:
  %raw = phi %struct.Vec3f [ %tn, %triangle ], [ %n, %spread ]
  %cos = phi float [ 1.0, %triangle ], [ %hi, %spread ]
  %axis = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %raw)
  %r0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %axis, 0
  %r1 = insertvalue %struct.DirectionCone %r0, float %cos, 1
  ret %struct.DirectionCone %r1
all:
  ret %struct.DirectionCone { %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float -1.0 }
}

; P0 stores the mesh face index as bits, independent of the traversal shape ID.
define internal i32 @blp_face_index(ptr captures(none) %shape) nounwind alwaysinline memory(argmem: read) {
entry:
  %p0_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %face_f = load float, ptr %p0_p, align 4
  %face_idx = bitcast float %face_f to i32
  ret i32 %face_idx
}

; Pack a BilinearPatch PbrtShape (kind==3) into a 64-byte 1-cache-line %struct.HotBLP record
define dso_local void @pbrt_blp_pack_hot(ptr readonly captures(none) %shape, i32 %shape_id, i32 %has_tex, ptr writeonly captures(none) %out_hot) nounwind memory(argmem: readwrite) {
entry:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %f12 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 12
  %f13 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 13
  %p00 = load %struct.Vec3f, ptr %f0, align 4
  %p01 = load %struct.Vec3f, ptr %f1, align 4
  %p10 = load %struct.Vec3f, ptr %f2, align 4
  %p11 = load %struct.Vec3f, ptr %f3, align 4
  %has_n = load i32, ptr %f12, align 4
  %has_uv = load i32, ptr %f13, align 4

  %rv_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %sw_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %face_idx = call i32 @blp_face_index(ptr %shape)
  %f11 = load i32, ptr %rv_p, align 4
  %sw = load i32, ptr %sw_p, align 4

  %abits = lshr i32 %f11, 1
  %atid_raw = sub i32 %abits, 1
  %has_a0 = icmp ne i32 %abits, 0
  %ht_b = icmp ne i32 %has_tex, 0
  %has_a = and i1 %has_a0, %ht_b
  %atid = select i1 %has_a, i32 %atid_raw, i32 -1

  %buv = icmp ne i32 %has_uv, 0
  %fl_uv = zext i1 %buv to i32
  %rev1 = and i32 %f11, 1
  %sw1 = and i32 %sw, 1
  %flip1 = xor i32 %rev1, %sw1
  %fl_flip = shl i32 %flip1, 1
  %bn = icmp ne i32 %has_n, 0
  %fl_n0 = zext i1 %bn to i32
  %fl_n = shl i32 %fl_n0, 2
  %fl01 = or i32 %fl_uv, %fl_flip
  %flags = or i32 %fl01, %fl_n

  %h0 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 0
  %h1 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 1
  %h2 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 2
  %h3 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 3
  %h4 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 4
  %h5 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 5
  %h6 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 6
  %h7 = getelementptr %struct.HotBLP, ptr %out_hot, i64 0, i32 7
  store %struct.Vec3f %p00, ptr %h0, align 4
  store %struct.Vec3f %p10, ptr %h1, align 4
  store %struct.Vec3f %p01, ptr %h2, align 4
  store %struct.Vec3f %p11, ptr %h3, align 4
  store i32 %shape_id, ptr %h4, align 4
  store i32 %atid, ptr %h5, align 4
  store i32 %face_idx, ptr %h6, align 4
  store i32 %flags, ptr %h7, align 4
  ret void
}

define internal %struct.Vec3f @blp_abs(%struct.Vec3f %p) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %v = call %struct.Vec3f @pbrt_vec3_make(float %ax, float %ay, float %az)
  ret %struct.Vec3f %v
}

define internal float @blp_max_abs(%struct.Vec3f %p) nounwind memory(none) alwaysinline {
entry:
  %a = call %struct.Vec3f @blp_abs(%struct.Vec3f %p)
  %x = extractvalue %struct.Vec3f %a, 0
  %y = extractvalue %struct.Vec3f %a, 1
  %z = extractvalue %struct.Vec3f %a, 2
  %xy = call float @llvm.maxnum.f32(float %x, float %y)
  %xyz = call float @llvm.maxnum.f32(float %xy, float %z)
  ret float %xyz
}

declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) memory(none)
declare i32 @pbrt_quadratic(float, float, float, ptr captures(none), ptr captures(none))
declare float @llvm.fma.f32(float, float, float)

; Determinant of [a b c] (columns), in the order of v4's Determinant<3>.
define internal float @blp_det(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %cx = extractvalue %struct.Vec3f %c, 0
  %cy = extractvalue %struct.Vec3f %c, 1
  %cz = extractvalue %struct.Vec3f %c, 2
  %m12 = call float @pbrt_diff_of_products(float %by, float %cz, float %cy, float %bz)
  %m02 = call float @pbrt_diff_of_products(float %ay, float %cz, float %cy, float %az)
  %m01 = call float @pbrt_diff_of_products(float %ay, float %bz, float %by, float %az)
  %d = call float @pbrt_diff_of_products(float %ax, float %m12, float %bx, float %m02)
  %det = call float @llvm.fma.f32(float %cx, float %m01, float %d)
  ret float %det
}

; 4-wide compensated DifferenceOfProducts matching Cross/Dot order.
define internal <4 x float> @blp_dop4(<4 x float> %x, <4 x float> %y, <4 x float> %z, <4 x float> %w) nounwind memory(none) alwaysinline {
entry:
  %cd = fmul <4 x float> %z, %w
  %ncd = fneg <4 x float> %cd
  %p1 = call <4 x float> @llvm.fma.v4f32(<4 x float> %x, <4 x float> %y, <4 x float> %ncd)
  %nz = fneg <4 x float> %z
  %err = call <4 x float> @llvm.fma.v4f32(<4 x float> %nz, <4 x float> %w, <4 x float> %cd)
  %res = fadd <4 x float> %p1, %err
  ret <4 x float> %res
}

; IntersectBilinearPatch (v4 shapes.h). Retain *both* valid roots for alpha
; rejection, not only the closest. Use tMax as the miss sentinel.
define internal {float, float} @blp_root(float %u, %struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind memory(none) alwaysinline {
entry:
  %uo = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %other = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %ud = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %other, %struct.Vec3f %uo)
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %uo, %struct.Vec3f %ro)
  %perp = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %rd, %struct.Vec3f %ud)
  %p2 = call float @pbrt_vec3_dot(%struct.Vec3f %perp, %struct.Vec3f %perp)
  %nz = fcmp ogt float %p2, 0.0
  br i1 %nz, label %check_v, label %miss
check_v:
  %vn = call float @blp_det(%struct.Vec3f %delta, %struct.Vec3f %rd, %struct.Vec3f %perp)
  %vl = fcmp oge float %vn, 0.0
  %vh = fcmp ole float %vn, %p2
  %vok = and i1 %vl, %vh
  br i1 %vok, label %dist, label %miss
dist:
  %tn = call float @blp_det(%struct.Vec3f %delta, %struct.Vec3f %ud, %struct.Vec3f %perp)
  %t = fdiv float %tn, %p2
  %forward = fcmp ogt float %t, 0.0
  %near = fcmp olt float %t, %tmax
  %valid = and i1 %forward, %near
  br i1 %valid, label %bound, label %miss
bound:
  ; Compare in scene units. The ray speed is not part of the position error.
  %m0 = call float @blp_max_abs(%struct.Vec3f %ro)
  %m1 = call float @blp_max_abs(%struct.Vec3f %p00)
  %m2 = call float @blp_max_abs(%struct.Vec3f %p10)
  %m3 = call float @blp_max_abs(%struct.Vec3f %p01)
  %m4 = call float @blp_max_abs(%struct.Vec3f %p11)
  %s1 = fadd float %m0, %m1
  %s2 = fadd float %s1, %m2
  %s3 = fadd float %s2, %m3
  %extent = fadd float %s3, %m4
  %gamma = call float @pbrt_gamma(i32 30)
  %error = fmul float %gamma, %extent
  %speed = call float @blp_max_abs(%struct.Vec3f %rd)
  %distance = fmul float %t, %speed
  %away = fcmp ogt float %distance, %error
  br i1 %away, label %surface, label %miss
surface:
  %v = fdiv float %vn, %p2
  %distance2 = fmul float %distance, %distance
  %band = fmul float %error, %extent
  %close = fcmp ole float %distance2, %band
  br i1 %close, label %check_side, label %hit
check_side:
  ; A rounded root can lie behind the ray on a nearly folded patch.
  %e0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %du = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %e0, %struct.Vec3f %e1)
  %n = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %du, %struct.Vec3f %ud)
  %nd = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %rd)
  %offset = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ud, float %v)
  %to_hit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %delta, %struct.Vec3f %offset)
  %side = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %to_hit)
  %signed = fmul float %nd, %side
  %back = fcmp olt float %signed, 0.0
  %nd2 = fmul float %nd, %nd
  %n2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %g = fmul float %gamma, %n2
  %limit = fmul float %g, %d2
  %stable = fcmp ogt float %nd2, %limit
  %reject = and i1 %back, %stable
  br i1 %reject, label %miss, label %hit
hit:
  %h0 = insertvalue {float, float} poison, float %t, 0
  %h1 = insertvalue {float, float} %h0, float %v, 1
  ret {float, float} %h1
miss:
  %no = insertvalue {float, float} zeroinitializer, float %tmax, 0
  ret {float, float} %no
}

define internal i32 @bilinear_solve_scaled(%struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr captures(none) %out_t2, ptr captures(none) %out_u2, ptr captures(none) %out_v2) nounwind memory(argmem: write) {
entry:
  %lo = alloca float, align 4
  %hi = alloca float, align 4
  ; Three scalar triple products in parallel via 4-wide SIMD compensated Cross/Dot.
  %e = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %f = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p11)
  %o0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00, %struct.Vec3f %ro)
  %o1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %ro)
  %e0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)

  %ex = extractvalue %struct.Vec3f %e, 0
  %ey = extractvalue %struct.Vec3f %e, 1
  %ez = extractvalue %struct.Vec3f %e, 2
  %fx = extractvalue %struct.Vec3f %f, 0
  %fy = extractvalue %struct.Vec3f %f, 1
  %fz = extractvalue %struct.Vec3f %f, 2
  %o0x = extractvalue %struct.Vec3f %o0, 0
  %o0y = extractvalue %struct.Vec3f %o0, 1
  %o0z = extractvalue %struct.Vec3f %o0, 2
  %o1x = extractvalue %struct.Vec3f %o1, 0
  %o1y = extractvalue %struct.Vec3f %o1, 1
  %o1z = extractvalue %struct.Vec3f %o1, 2
  %rdx = extractvalue %struct.Vec3f %rd, 0
  %rdy = extractvalue %struct.Vec3f %rd, 1
  %rdz = extractvalue %struct.Vec3f %rd, 2
  %e0x = extractvalue %struct.Vec3f %e0, 0
  %e0y = extractvalue %struct.Vec3f %e0, 1
  %e0z = extractvalue %struct.Vec3f %e0, 2
  %e1x = extractvalue %struct.Vec3f %e1, 0
  %e1y = extractvalue %struct.Vec3f %e1, 1
  %e1z = extractvalue %struct.Vec3f %e1, 2

  %ux0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %ex, i32 0
  %ux1 = insertelement <4 x float> %ux0, float %o0x, i32 1
  %ux = insertelement <4 x float> %ux1, float %o1x, i32 2
  %uy0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %ey, i32 0
  %uy1 = insertelement <4 x float> %uy0, float %o0y, i32 1
  %uy = insertelement <4 x float> %uy1, float %o1y, i32 2
  %uz0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %ez, i32 0
  %uz1 = insertelement <4 x float> %uz0, float %o0z, i32 1
  %uz = insertelement <4 x float> %uz1, float %o1z, i32 2

  %vx0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %fx, i32 0
  %vx1 = insertelement <4 x float> %vx0, float %rdx, i32 1
  %vx = insertelement <4 x float> %vx1, float %rdx, i32 2
  %vy0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %fy, i32 0
  %vy1 = insertelement <4 x float> %vy0, float %rdy, i32 1
  %vy = insertelement <4 x float> %vy1, float %rdy, i32 2
  %vz0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %fz, i32 0
  %vz1 = insertelement <4 x float> %vz0, float %rdz, i32 1
  %vz = insertelement <4 x float> %vz1, float %rdz, i32 2

  %cx = call <4 x float> @blp_dop4(<4 x float> %uy, <4 x float> %vz, <4 x float> %uz, <4 x float> %vy)
  %cy = call <4 x float> @blp_dop4(<4 x float> %uz, <4 x float> %vx, <4 x float> %ux, <4 x float> %vz)
  %cz = call <4 x float> @blp_dop4(<4 x float> %ux, <4 x float> %vy, <4 x float> %uy, <4 x float> %vx)

  %dx0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %rdx, i32 0
  %dx1 = insertelement <4 x float> %dx0, float %e0x, i32 1
  %dx = insertelement <4 x float> %dx1, float %e1x, i32 2
  %dy0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %rdy, i32 0
  %dy1 = insertelement <4 x float> %dy0, float %e0y, i32 1
  %dy = insertelement <4 x float> %dy1, float %e1y, i32 2
  %dz0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, float %rdz, i32 0
  %dz1 = insertelement <4 x float> %dz0, float %e0z, i32 1
  %dz = insertelement <4 x float> %dz1, float %e1z, i32 2

  %px = fmul <4 x float> %cx, %dx
  %py = fmul <4 x float> %cy, %dy
  %pz = fmul <4 x float> %cz, %dz
  %pxy = fadd <4 x float> %px, %py
  %dots = fadd <4 x float> %pxy, %pz

  %a = extractelement <4 x float> %dots, i32 0
  %c = extractelement <4 x float> %dots, i32 1
  %bp = extractelement <4 x float> %dots, i32 2
  %ac = fadd float %a, %c
  %b = fsub float %bp, %ac
  %has = call i32 @pbrt_quadratic(float %a, float %b, float %c, ptr %lo, ptr %hi)
  %solved = icmp ne i32 %has, 0
  br i1 %solved, label %check_roots, label %miss

check_roots:
  %u0 = load float, ptr %lo, align 4
  %u1 = load float, ptr %hi, align 4
  %u0_lo = fcmp oge float %u0, 0.0
  %u0_hi = fcmp ole float %u0, 1.0
  %u0_ok = and i1 %u0_lo, %u0_hi
  %u1_lo = fcmp oge float %u1, 0.0
  %u1_hi = fcmp ole float %u1, 1.0
  %u1_in = and i1 %u1_lo, %u1_hi
  %distinct = fcmp one float %u0, %u1
  %u1_ok = and i1 %u1_in, %distinct
  %any_u = or i1 %u0_ok, %u1_ok
  br i1 %any_u, label %eval_roots, label %miss

eval_roots:
  br i1 %u0_ok, label %first, label %after_first

first:
  %r0 = call {float, float} @blp_root(float %u0, %struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  %t0r = extractvalue {float, float} %r0, 0
  %v0r = extractvalue {float, float} %r0, 1
  br label %after_first

after_first:
  %t0 = phi float [ %tmax, %eval_roots ], [ %t0r, %first ]
  %v0 = phi float [ 0.0, %eval_roots ], [ %v0r, %first ]
  br i1 %u1_ok, label %second, label %order

second:
  %r1 = call {float, float} @blp_root(float %u1, %struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  %t1r = extractvalue {float, float} %r1, 0
  %v1r = extractvalue {float, float} %r1, 1
  br label %order

order:
  %t1 = phi float [ %tmax, %after_first ], [ %t1r, %second ]
  %v1 = phi float [ 0.0, %after_first ], [ %v1r, %second ]
  %swap = fcmp olt float %t1, %t0
  %first_t = select i1 %swap, float %t1, float %t0
  %hit = fcmp olt float %first_t, %tmax
  br i1 %hit, label %emit, label %miss
emit:
  %first_u = select i1 %swap, float %u1, float %u0
  %first_v = select i1 %swap, float %v1, float %v0
  store float %first_t, ptr %out_t2, align 4
  store float %first_u, ptr %out_u2, align 4
  store float %first_v, ptr %out_v2, align 4
  %second_t = select i1 %swap, float %t0, float %t1
  %both = fcmp olt float %second_t, %tmax
  br i1 %both, label %two, label %one
two:
  %second_u = select i1 %swap, float %u0, float %u1
  %second_v = select i1 %swap, float %v0, float %v1
  %ot1 = getelementptr float, ptr %out_t2, i64 1
  %ou1 = getelementptr float, ptr %out_u2, i64 1
  %ov1 = getelementptr float, ptr %out_v2, i64 1
  store float %second_t, ptr %ot1, align 4
  store float %second_u, ptr %ou1, align 4
  store float %second_v, ptr %ov1, align 4
  ret i32 2
one:
  ret i32 1
miss:
  ret i32 0
}

declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
declare float @llvm.minnum.f32(float, float)

; Floor(log2(x)) for finite positive x. FP32 subnormals become normal on
; conversion to double. Renormalize FP64 subnormals before reading the exponent.
define internal i32 @blp_exponent(float %x) nounwind memory(none) {
entry:
  %d = fpext float %x to double
  %tiny = fcmp olt double %d, f0x0010000000000000
  %up = fmul double %d, f0x4350000000000000
  %val = select i1 %tiny, double %up, double %d
  %bias = select i1 %tiny, i32 1077, i32 1023
  %bits = bitcast double %val to i64
  %top = lshr i64 %bits, 52
  %raw = trunc i64 %top to i32
  %e = sub i32 %raw, %bias
  ret i32 %e
}

; Divide directly, as 1/scale can overflow for nonzero subnormal coordinates.
define internal %struct.Vec3f @blp_div(%struct.Vec3f %v, float %scale) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %dx = fdiv float %x, %scale
  %dy = fdiv float %y, %scale
  %dz = fdiv float %z, %scale
  %out = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dz)
  ret %struct.Vec3f %out
}

; The discriminant squares a triple product. Restrict normalization to
; extreme inputs, with independent exact powers of two for space and speed.
define internal i32 @bilinear_solve_pts(%struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr captures(none) %out_t2, ptr captures(none) %out_u2, ptr captures(none) %out_v2) nounwind memory(argmem: write) {
entry:
  %t = alloca [2 x float], align 8
  %u = alloca [2 x float], align 8
  %v = alloca [2 x float], align 8
  %dir = call float @blp_max_abs(%struct.Vec3f %rd)
  %o = call float @blp_max_abs(%struct.Vec3f %ro)
  %m00 = call float @blp_max_abs(%struct.Vec3f %p00)
  %m10 = call float @blp_max_abs(%struct.Vec3f %p10)
  %m01 = call float @blp_max_abs(%struct.Vec3f %p01)
  %m11 = call float @blp_max_abs(%struct.Vec3f %p11)
  %m0 = call float @llvm.maxnum.f32(float %m00, float %m10)
  %m1 = call float @llvm.maxnum.f32(float %m01, float %m11)
  %m = call float @llvm.maxnum.f32(float %m0, float %m1)
  %pos = call float @llvm.maxnum.f32(float %o, float %m)
  %hi = call float @llvm.maxnum.f32(float %dir, float %pos)
  %lo = call float @llvm.minnum.f32(float %dir, float %pos)
  %width = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %width, 8
  %cap = select i1 %wide, double f0x4950000000000000, double 262144.0
  %limit = fptrunc double %cap to float
  %small = fdiv float 1.0, %limit
  %under = fcmp ole float %hi, %limit
  %over = fcmp oge float %lo, %small
  %normal = and i1 %under, %over
  br i1 %normal, label %fast, label %check
fast:
  %n = call i32 @bilinear_solve_scaled(%struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_t2, ptr %out_u2, ptr %out_v2)
  ret i32 %n
check:
  %positive = fcmp ogt float %lo, 0.0
  %finite = fcmp olt float %hi, f0x7F800000
  %valid = and i1 %positive, %finite
  br i1 %valid, label %scale, label %miss
scale:
  %pe = call i32 @blp_exponent(float %pos)
  %de = call i32 @blp_exponent(float %dir)
  %ps = call float @pbrt_cpu_ldexpf(float 1.0, i32 %pe)
  %ds = call float @pbrt_cpu_ldexpf(float 1.0, i32 %de)
  %a = call %struct.Vec3f @blp_div(%struct.Vec3f %p00, float %ps)
  %b = call %struct.Vec3f @blp_div(%struct.Vec3f %p10, float %ps)
  %c = call %struct.Vec3f @blp_div(%struct.Vec3f %p01, float %ps)
  %d = call %struct.Vec3f @blp_div(%struct.Vec3f %p11, float %ps)
  %org = call %struct.Vec3f @blp_div(%struct.Vec3f %ro, float %ps)
  %ray = call %struct.Vec3f @blp_div(%struct.Vec3f %rd, float %ds)
  %hits = call i32 @bilinear_solve_scaled(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %d, %struct.Vec3f %org, %struct.Vec3f %ray, float f0x7F800000, ptr %t, ptr %u, ptr %v)
  %e = sub i32 %pe, %de
  br label %loop
loop:
  %i = phi i32 [ 0, %scale ], [ %inc, %next ]
  %count = phi i32 [ 0, %scale ], [ %kept, %next ]
  %more = icmp slt i32 %i, %hits
  br i1 %more, label %test, label %end
test:
  %tp = getelementptr float, ptr %t, i32 %i
  %raw = load float, ptr %tp, align 4
  %th = call float @pbrt_cpu_ldexpf(float %raw, i32 %e)
  %front = fcmp ogt float %th, 0.0
  %inside = fcmp olt float %th, %tmax
  %keep = and i1 %front, %inside
  br i1 %keep, label %emit, label %next
emit:
  %up = getelementptr float, ptr %u, i32 %i
  %vp = getelementptr float, ptr %v, i32 %i
  %uh = load float, ptr %up, align 4
  %vh = load float, ptr %vp, align 4
  %to = getelementptr float, ptr %out_t2, i32 %count
  %uo = getelementptr float, ptr %out_u2, i32 %count
  %vo = getelementptr float, ptr %out_v2, i32 %count
  store float %th, ptr %to, align 4
  store float %uh, ptr %uo, align 4
  store float %vh, ptr %vo, align 4
  %added = add i32 %count, 1
  br label %next
next:
  %kept = phi i32 [ %count, %test ], [ %added, %emit ]
  %inc = add i32 %i, 1
  br label %loop
end:
  ret i32 %count
miss:
  ret i32 0
}

; Returns 0, 1, or 2 sorted hits into out_t2[0..1], out_u2[0..1], out_v2[0..1].
define dso_local i32 @pbrt_blp_intersect_hot(ptr captures(none) %hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr captures(none) %out_t2, ptr captures(none) %out_u2, ptr captures(none) %out_v2) nounwind memory(argmem: readwrite) {
entry:
  %h0 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 0
  %h1 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 1
  %h2 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 2
  %h3 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 3
  %p00 = load %struct.Vec3f, ptr %h0, align 4
  %p10 = load %struct.Vec3f, ptr %h1, align 4
  %p01 = load %struct.Vec3f, ptr %h2, align 4
  %p11 = load %struct.Vec3f, ptr %h3, align 4
  %nh = call i32 @bilinear_solve_pts(%struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_t2, ptr %out_u2, ptr %out_v2)
  ret i32 %nh
}

; Core analytic ray-bilinear-patch intersection from BilinearPatchData: writes closest t, u, v if hit and returns 1
define internal i32 @bilinear_solve(ptr readonly captures(none) %d, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_u, ptr writeonly captures(none) %out_v) nounwind memory(argmem: readwrite) {
entry:
  %t2 = alloca [2 x float], align 4
  %u2 = alloca [2 x float], align 4
  %v2 = alloca [2 x float], align 4
  %rd_len = call float @pbrt_vec3_len(%struct.Vec3f %rd)
  %z_rd = fcmp ule float %rd_len, 0.0
  %tm_bad = fcmp ule float %tmax, 0.0
  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %ros0 = fadd float %rox, %roy
  %ros = fadd float %ros0, %roz
  %ro_nan = fcmp uno float %ros, 0.0
  %rb0 = or i1 %z_rd, %tm_bad
  %rb = or i1 %rb0, %ro_nan
  br i1 %rb, label %miss, label %proj

proj:
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %p00w = load %struct.Vec3f, ptr %f0, align 4
  %p01w = load %struct.Vec3f, ptr %f1, align 4
  %p10w = load %struct.Vec3f, ptr %f2, align 4
  %p11w = load %struct.Vec3f, ptr %f3, align 4
  %nh = call i32 @bilinear_solve_pts(%struct.Vec3f %p00w, %struct.Vec3f %p10w, %struct.Vec3f %p01w, %struct.Vec3f %p11w, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t2, ptr %u2, ptr %v2)
  %hit = icmp sgt i32 %nh, 0
  br i1 %hit, label %ret_hit, label %miss

ret_hit:
  %tf = load float, ptr %t2, align 4
  %uf = load float, ptr %u2, align 4
  %vf = load float, ptr %v2, align 4
  store float %tf, ptr %out_t, align 4
  store float %uf, ptr %out_u, align 4
  store float %vf, ptr %out_v, align 4
  ret i32 1

miss:
  ret i32 0
}

; BilinearPatch::InteractionFromIntersection takes the reciprocal of
; each ST partial independently, not the inverse of the UV Jacobian.
define internal float @blp_inverse_partial(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %d = fsub float %a, %b
  %abs = call float @llvm.fabs.f32(float %d)
  %small = fcmp olt float %abs, f0x322BCC77 ; 1e-8f
  %den = select i1 %small, float 1.0, float %d
  %inv = fdiv float 1.0, %den
  %result = select i1 %small, float 0.0, float %inv
  ret float %result
}

define internal %struct.Vec3f @blp_combine(%struct.Vec3f %du, float %a, %struct.Vec3f %dv, float %b) nounwind memory(none) alwaysinline {
entry:
  %x = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %du, float %a)
  %y = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dv, float %b)
  %r = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %x, %struct.Vec3f %y)
  ret %struct.Vec3f %r
}

; Deferred SurfaceInteraction materialization for a winning BilinearPatch hit (runs AT MOST ONCE per ray!)
define dso_local void @pbrt_bilinear_fill_si(ptr readonly captures(none) %shape, i32 %shape_id, %struct.Vec3f %rd, float %t, float %u, float %v, ptr noalias writeonly captures(none) %out_si) nounwind {
entry:
  call %struct.Vec3f @pbrt_bilinear_surface(ptr %shape, i32 %shape_id, %struct.Vec3f %rd, float %t, float %u, float %v, ptr %out_si)
  ret void
}

; Return the parameter-space cross product before any texture reparameterization.
define dso_local %struct.Vec3f @pbrt_bilinear_surface(ptr readonly captures(none) %shape, i32 %shape_id, %struct.Vec3f %rd, float %t, float %u, float %v, ptr noalias writeonly captures(none) %out_si) nounwind {
entry:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %f4 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 4
  %f5 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 5
  %f6 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 6
  %f7 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 7
  %f8 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 8
  %f9 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 9
  %f10 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 10
  %f11 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 11
  %f12 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 12
  %f13 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 13

  %p00 = load %struct.Vec3f, ptr %f0, align 4
  %p01 = load %struct.Vec3f, ptr %f1, align 4
  %p10 = load %struct.Vec3f, ptr %f2, align 4
  %p11 = load %struct.Vec3f, ptr %f3, align 4
  %pv0 = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %p00, %struct.Vec3f %p01)
  %pv1 = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %p10, %struct.Vec3f %p11)
  %pu0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %pu1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %p_hit = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %pv0, %struct.Vec3f %pv1)
  %dp_u = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pv1, %struct.Vec3f %pv0)
  %dp_v = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pu1, %struct.Vec3f %pu0)
  %patch_n = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dp_u, %struct.Vec3f %dp_v)

  %has_uv = load i32, ptr %f13, align 4
  %buv = icmp ne i32 %has_uv, 0
  br i1 %buv, label %interp_uv, label %def_uv
interp_uv:
  %uv00 = load %struct.Vec2f, ptr %f8, align 4
  %uv01 = load %struct.Vec2f, ptr %f9, align 4
  %uv10 = load %struct.Vec2f, ptr %f10, align 4
  %uv11 = load %struct.Vec2f, ptr %f11, align 4
  %u00 = extractvalue %struct.Vec2f %uv00, 0
  %v00 = extractvalue %struct.Vec2f %uv00, 1
  %u01 = extractvalue %struct.Vec2f %uv01, 0
  %v01 = extractvalue %struct.Vec2f %uv01, 1
  %u10 = extractvalue %struct.Vec2f %uv10, 0
  %v10 = extractvalue %struct.Vec2f %uv10, 1
  %u11 = extractvalue %struct.Vec2f %uv11, 0
  %v11 = extractvalue %struct.Vec2f %uv11, 1
  %su0 = call float @ext_lerpf(float %u, float %u00, float %u10)
  %su1 = call float @ext_lerpf(float %u, float %u01, float %u11)
  %sv0 = call float @ext_lerpf(float %v, float %u00, float %u01)
  %sv1 = call float @ext_lerpf(float %v, float %u10, float %u11)
  %s_coord = call float @ext_lerpf(float %u, float %sv0, float %sv1)
  %du_ds = call float @blp_inverse_partial(float %sv1, float %sv0)
  %dv_ds = call float @blp_inverse_partial(float %su1, float %su0)
  %tu0 = call float @ext_lerpf(float %u, float %v00, float %v10)
  %tu1 = call float @ext_lerpf(float %u, float %v01, float %v11)
  %tv0 = call float @ext_lerpf(float %v, float %v00, float %v01)
  %tv1 = call float @ext_lerpf(float %v, float %v10, float %v11)
  %t_coord = call float @ext_lerpf(float %u, float %tv0, float %tv1)
  %du_dt = call float @blp_inverse_partial(float %tv1, float %tv0)
  %dv_dt = call float @blp_inverse_partial(float %tu1, float %tu0)
  %uvi0 = insertvalue %struct.Vec2f poison, float %s_coord, 0
  %uvi = insertvalue %struct.Vec2f %uvi0, float %t_coord, 1
  %dpds = call %struct.Vec3f @blp_combine(%struct.Vec3f %dp_u, float %du_ds, %struct.Vec3f %dp_v, float %dv_ds)
  %dpdt = call %struct.Vec3f @blp_combine(%struct.Vec3f %dp_u, float %du_dt, %struct.Vec3f %dp_v, float %dv_dt)
  %st_n = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpds, %struct.Vec3f %dpdt)
  %st_x = extractvalue %struct.Vec3f %st_n, 0
  %st_y = extractvalue %struct.Vec3f %st_n, 1
  %st_z = extractvalue %struct.Vec3f %st_n, 2
  %nz_x = fcmp one float %st_x, 0.0
  %nz_y = fcmp one float %st_y, 0.0
  %nz_z = fcmp one float %st_z, 0.0
  %nz_xy = or i1 %nz_x, %nz_y
  %valid = or i1 %nz_xy, %nz_z
  %orient = call float @pbrt_vec3_dot(%struct.Vec3f %patch_n, %struct.Vec3f %st_n)
  %flip = fcmp olt float %orient, 0.0
  %neg_dt = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dpdt)
  %dt = select i1 %flip, %struct.Vec3f %neg_dt, %struct.Vec3f %dpdt
  %part_s = select i1 %valid, %struct.Vec3f %dpds, %struct.Vec3f %dp_u
  %part_t = select i1 %valid, %struct.Vec3f %dt, %struct.Vec3f %dp_v
  br label %geometry
def_uv:
  %uvd0 = insertvalue %struct.Vec2f poison, float %u, 0
  %uvd = insertvalue %struct.Vec2f %uvd0, float %v, 1
  br label %geometry
geometry:
  %uv_fin = phi %struct.Vec2f [ %uvi, %interp_uv ], [ %uvd, %def_uv ]
  %dpdu = phi %struct.Vec3f [ %part_s, %interp_uv ], [ %dp_u, %def_uv ]
  %dpdv = phi %struct.Vec3f [ %part_t, %interp_uv ], [ %dp_v, %def_uv ]
  %duds = phi float [ %du_ds, %interp_uv ], [ 1.0, %def_uv ]
  %dvds = phi float [ %dv_ds, %interp_uv ], [ 0.0, %def_uv ]
  %dudt = phi float [ %du_dt, %interp_uv ], [ 0.0, %def_uv ]
  %dvdt = phi float [ %dv_dt, %interp_uv ], [ 1.0, %def_uv ]
  %nc = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %ng0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nc)
  %mp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 9
  %alp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 10
  %rvp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %swp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %imp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 13
  %omp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 14
  %mat_id = load i32, ptr %mp, align 4
  %al_id = load i32, ptr %alp, align 4
  %rev_raw = load i32, ptr %rvp, align 4
  %sw_raw = load i32, ptr %swp, align 4
  %in_med = load i32, ptr %imp, align 4
  %out_med = load i32, ptr %omp, align 4
  %rev = and i32 %rev_raw, 1
  %sw = and i32 %sw_raw, 1
  %flip_i = xor i32 %rev, %sw
  %do_flip = icmp ne i32 %flip_i, 0
  %ng_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ng0)
  %ng = select i1 %do_flip, %struct.Vec3f %ng_neg, %struct.Vec3f %ng0

  %has_n = load i32, ptr %f12, align 4
  %bn = icmp ne i32 %has_n, 0
  br i1 %bn, label %interp_n, label %curvature
interp_n:
  %n00 = load %struct.Vec3f, ptr %f4, align 4
  %n01 = load %struct.Vec3f, ptr %f5, align 4
  %n10 = load %struct.Vec3f, ptr %f6, align 4
  %n11 = load %struct.Vec3f, ptr %f7, align 4
  %nv0 = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %n00, %struct.Vec3f %n01)
  %nv1 = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %n10, %struct.Vec3f %n11)
  %ns0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %nv0, %struct.Vec3f %nv1)
  %ns2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns0)
  %usable_n = fcmp ogt float %ns2, 0.0
  br i1 %usable_n, label %rotate, label %curvature
rotate:
  %nu0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %n00, %struct.Vec3f %n10)
  %nu1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %n01, %struct.Vec3f %n11)
  %dnu = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %nv1, %struct.Vec3f %nv0)
  %dnv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %nu1, %struct.Vec3f %nu0)
  %ns1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns0)
  %ng_face = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ng, %struct.Vec3f %ns1)
  %unit_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ng)
  %rotation = call %struct.Frame @pbrt_rotate_from_to_rows(%struct.Vec3f %unit_n, %struct.Vec3f %ns1)
  ; Rotate both tangents using the separately rounded products of v4's Transform.
  %ss_raw = call %struct.Vec3f @pbrt_frame_to_local_unfused(%struct.Frame %rotation, %struct.Vec3f %dpdu)
  %ts_raw = call %struct.Vec3f @pbrt_frame_to_local_unfused(%struct.Frame %rotation, %struct.Vec3f %dpdv)
  %tangents = call { %struct.Vec3f, %struct.Vec3f } @pbrt_shading_tangents(%struct.Vec3f %ss_raw, %struct.Vec3f %ts_raw)
  %ss = extractvalue { %struct.Vec3f, %struct.Vec3f } %tangents, 0
  %ts = extractvalue { %struct.Vec3f, %struct.Vec3f } %tangents, 1
  br label %store_si
curvature:
  ; The only nonzero second partial of a bilinear patch is d2P/du dv.
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00, %struct.Vec3f %p01)
  %d1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %mixed = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %d0, %struct.Vec3f %d1)
  %E = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdu)
  %F = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %G = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdv)
  %f = call float @pbrt_vec3_dot(%struct.Vec3f %ng0, %struct.Vec3f %mixed)
  %det = call float @pbrt_diff_of_products(float %E, float %G, float %F, float %F)
  %is_zero = fcmp oeq float %det, 0.0
  %div = select i1 %is_zero, float 1.0, float %det
  %inv = fdiv float 1.0, %div
  %inv_det = select i1 %is_zero, float 0.0, float %inv
  %fF = fmul float %f, %F
  %neg_f = fneg float %f
  %mfE = fmul float %neg_f, %E
  %mfG = fmul float %neg_f, %G
  %ff = fmul float %fF, %inv_det
  %fe = fmul float %mfE, %inv_det
  %fg = fmul float %mfG, %inv_det
  %du_geo = call %struct.Vec3f @blp_combine(%struct.Vec3f %dpdu, float %ff, %struct.Vec3f %dpdv, float %fe)
  %dv_geo = call %struct.Vec3f @blp_combine(%struct.Vec3f %dpdu, float %fg, %struct.Vec3f %dpdv, float %ff)
  br label %store_si
store_si:
  %n = phi %struct.Vec3f [ %ng_face, %rotate ], [ %ng, %curvature ]
  %ns = phi %struct.Vec3f [ %ns1, %rotate ], [ %ng, %curvature ]
  %shdu = phi %struct.Vec3f [ %ss, %rotate ], [ %dpdu, %curvature ]
  %shdv = phi %struct.Vec3f [ %ts, %rotate ], [ %dpdv, %curvature ]
  %dn_u = phi %struct.Vec3f [ %dnu, %rotate ], [ %du_geo, %curvature ]
  %dn_v = phi %struct.Vec3f [ %dnv, %rotate ], [ %dv_geo, %curvature ]
  %dnds = call %struct.Vec3f @blp_combine(%struct.Vec3f %dn_u, float %duds, %struct.Vec3f %dn_v, float %dvds)
  %dndt = call %struct.Vec3f @blp_combine(%struct.Vec3f %dn_u, float %dudt, %struct.Vec3f %dn_v, float %dvdt)
  ; v4 InteractionFromIntersection bounds the error with all four
  ; absolute corner positions, not their weighted contributions.
  %a00 = call %struct.Vec3f @blp_abs(%struct.Vec3f %p00)
  %a01 = call %struct.Vec3f @blp_abs(%struct.Vec3f %p01)
  %a10 = call %struct.Vec3f @blp_abs(%struct.Vec3f %p10)
  %a11 = call %struct.Vec3f @blp_abs(%struct.Vec3f %p11)
  %sum0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a00, %struct.Vec3f %a01)
  %sum1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %sum0, %struct.Vec3f %a10)
  %sum2 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %sum1, %struct.Vec3f %a11)
  %g6 = call float @pbrt_gamma(i32 6)
  %pe = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum2, float %g6)
  %wo0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %wo0)

  %s0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %s1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %s2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %s3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %s4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %s5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %s6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  %s7 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 7
  %s8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %s9 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 9
  %s10 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 10
  %s11 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 11
  %s12 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 12
  %s13 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 13
  %s14 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 14
  %bounds = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %p_hit, %struct.Vec3f %pe)
  %mid = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 0
  %err = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 1
  store %struct.Vec3f %mid, ptr %s0, align 4
  store %struct.Vec3f %err, ptr %s1, align 4
  store %struct.Vec3f %wo, ptr %s2, align 4
  store %struct.Vec3f %n, ptr %s3, align 4
  store %struct.Vec3f %ns, ptr %s4, align 4
  store %struct.Vec3f %dpdu, ptr %s5, align 4
  store %struct.Vec3f %dpdv, ptr %s6, align 4
  %shdu_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %shdv_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %shdu, ptr %shdu_p, align 4
  store %struct.Vec3f %shdv, ptr %shdv_p, align 4
  store %struct.Vec2f %uv_fin, ptr %s7, align 4
  store float %t, ptr %s8, align 4
  store i32 %mat_id, ptr %s9, align 4
  store i32 %al_id, ptr %s10, align 4
  store i32 -1, ptr %s11, align 4
  %face_idx = call i32 @blp_face_index(ptr %shape)
  store i32 %face_idx, ptr %s12, align 4
  store i32 %in_med, ptr %s13, align 4
  store i32 %out_med, ptr %s14, align 4
  %s15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  store %struct.Vec3f %dnds, ptr %s15, align 4
  %s16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  store %struct.Vec3f %dndt, ptr %s16, align 4
  ret %struct.Vec3f %patch_n
}

define dso_local i32 @pbrt_bilinear_intersect_p(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind {
entry:
  %ta = alloca float, align 4
  %ua = alloca float, align 4
  %va = alloca float, align 4
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %bad = icmp eq ptr %d, null
  br i1 %bad, label %ret0, label %go
ret0:
  ret i32 0
go:
  %h = call i32 @bilinear_solve(ptr %d, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %ta, ptr %ua, ptr %va)
  ret i32 %h
}

define dso_local i32 @pbrt_bilinear_intersect(ptr %shape, i32 %shape_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_si) nounwind {
entry:
  %ta = alloca float, align 4
  %ua = alloca float, align 4
  %va = alloca float, align 4
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %bad = icmp eq ptr %d, null
  br i1 %bad, label %miss, label %go
go:
  %h = call i32 @bilinear_solve(ptr %d, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %ta, ptr %ua, ptr %va)
  %ok = icmp ne i32 %h, 0
  br i1 %ok, label %fill, label %miss

fill:
  %t = load float, ptr %ta, align 4
  %u = load float, ptr %ua, align 4
  %v = load float, ptr %va, align 4
  call void @pbrt_bilinear_fill_si(ptr %shape, i32 %shape_id, %struct.Vec3f %rd, float %t, float %u, float %v, ptr %out_si)
  ret i32 1

miss:
  ret i32 0
}

; Loop refinement and area-weighted normals use packed xyz arrays.
declare i32 @llvm.smin.i32(i32, i32)
declare i32 @llvm.smax.i32(i32, i32)
declare void @lml_mesh_loop_subdivide(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr) nounwind

define dso_local void @pbrt_loopsubdiv_build(ptr %verts_in, i32 %nv_in, ptr %idx_in, i32 %ni_in, i32 %levels, ptr %out_v_p, ptr %out_nv_p, ptr %out_i_p, ptr %out_ni_p) nounwind alwaysinline {
entry:
  %next_nv = alloca i32, align 4
  ; Preserve the renderer's level range and ignore partial trailing triples.
  %lo = call i32 @llvm.smax.i32(i32 %levels, i32 0)
  %lv = call i32 @llvm.smin.i32(i32 %lo, i32 5)
  %nt = sdiv i32 %ni_in, 3
  %ni = mul i32 %nt, 3
  call void @lml_mesh_loop_subdivide(ptr %verts_in, i32 %nv_in, ptr %idx_in, i32 %ni, i32 %lv, ptr %out_v_p, ptr %out_nv_p, ptr %out_i_p, ptr %out_ni_p)
  %idx = load ptr, ptr %out_i_p, align 8
  %fallback = load ptr, ptr %out_v_p, align 8
  %final_nv = load i32, ptr %out_nv_p, align 4
  %final_ni = load i32, ptr %out_ni_p, align 4
  %has_i = icmp ne ptr %idx, null
  %has_v = icmp ne ptr %fallback, null
  %has_mesh = and i1 %has_i, %has_v
  %shift = mul i32 %lv, 2
  %step = shl i32 1, %shift
  %ni64 = sext i32 %ni to i64
  %step64 = zext i32 %step to i64
  %required = mul i64 %ni64, %step64
  %final_ni64 = sext i32 %final_ni to i64
  %ok1 = icmp eq i64 %required, %final_ni64
  %ok2 = icmp sle i32 %nv_in, %final_nv
  %ok3 = and i1 %ok1, %ok2
  %ok = and i1 %has_mesh, %ok3
  br i1 %ok, label %refine, label %done

; LML validates the mesh and builds the same four children as v4.
; Every fourth index is a parent index. Use these coarser views to
; apply the ordered v4 stencils without building another edge table.
refine:
  %verts = phi ptr [ %verts_in, %entry ], [ %result, %advance ]
  %nv = phi i32 [ %nv_in, %entry ], [ %new_nv, %advance ]
  %count = phi i32 [ %ni, %entry ], [ %new_count, %advance ]
  %stride = phi i32 [ %step, %entry ], [ %new_stride, %advance ]
  %result = call ptr @loop_pass(ptr %verts, i32 %nv, ptr %idx, i32 %count, i32 %nv_in, i32 %stride, i32 %final_nv, ptr %next_nv)
  %borrowed = icmp eq ptr %verts, %verts_in
  br i1 %borrowed, label %check, label %release

release:
  call void @lml_free(ptr %verts)
  br label %check

check:
  ; Keep LML's original result for a non-manifold ring.
  %bad = icmp eq ptr %result, null
  br i1 %bad, label %done, label %complete

complete:
  %last = icmp eq i32 %stride, 1
  br i1 %last, label %replace, label %advance

advance:
  %new_nv = load i32, ptr %next_nv, align 4
  %new_count = mul i32 %count, 4
  %new_stride = lshr i32 %stride, 2
  br label %refine

replace:
  call void @lml_free(ptr %fallback)
  store ptr %result, ptr %out_v_p, align 8
  br label %done

done:
  ret void
}

declare ptr @lml_mesh_smooth_normals_alloc(ptr, i32, ptr, i32) nounwind

define dso_local ptr @pbrt_compute_smooth_normals(ptr %verts, i32 %nv, ptr %idx, i32 %ni) nounwind alwaysinline {
entry:
  %result = call ptr @lml_mesh_smooth_normals_alloc(ptr %verts, i32 %nv, ptr %idx, i32 %ni)
  ret ptr %result
}

declare { float, float } @pbrt_sincos(float) nounwind memory(none)
declare float @pbrt_cpu_sinf(float) nounwind memory(none)

; Center first, then one rounded product per neighbor in SDVertex::oneRing order.
define internal %struct.Vec3f @loop_weight(%struct.Vec3f %center, ptr captures(none) %ring, i32 %count, i1 %boundary, i1 %limit) nounwind memory(argmem: read) {
entry:
  %valence = select i1 %boundary, i32 2, i32 %count
  %n = sitofp i32 %valence to float
  %three = icmp eq i32 %count, 3
  %eight_n = fmul float 8.0, %n
  %general = fdiv float 3.0, %eight_n
  %beta = select i1 %three, float 0.1875, float %general
  %eight_beta = fmul float 8.0, %beta
  %ratio = fdiv float 3.0, %eight_beta
  %denom = fadd float %n, %ratio
  %gamma = fdiv float 1.0, %denom
  %fifth = fdiv float 1.0, 5.0
  %b_weight = select i1 %limit, float %fifth, float 0.125
  %i_weight = select i1 %limit, float %gamma, float %beta
  %weight = select i1 %boundary, float %b_weight, float %i_weight
  %total = fmul float %n, %weight
  %self = fsub float 1.0, %total
  %initial = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %center, float %self)
  %last = sub i32 %count, 1
  %step = select i1 %boundary, i32 %last, i32 1
  br label %accumulate

accumulate:
  %j = phi i32 [ 0, %entry ], [ %next, %accumulate ]
  %p = phi %struct.Vec3f [ %initial, %entry ], [ %sum, %accumulate ]
  %slot = getelementptr %struct.Vec3f, ptr %ring, i32 %j
  %v = load %struct.Vec3f, ptr %slot, align 4
  %term = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v, float %weight)
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %term)
  %next = add i32 %j, %step
  %more = icmp slt i32 %next, %count
  br i1 %more, label %accumulate, label %done

done:
  ret %struct.Vec3f %sum
}

; Each center child lists the three edge vertices in parent order. A
; second visit replaces the boundary midpoint with the interior stencil.
; The wedge buffer is now free to record the first opposite vertex.
define internal i32 @loop_edges(ptr captures(none) %verts, i32 %nv, ptr captures(none) %idx, i32 %ni, i32 %stride, ptr captures(none) %dest, i32 %cap, ptr captures(none) %opposite) nounwind memory(argmem: readwrite) {
entry:
  %step = lshr i32 %stride, 2
  %center = mul i32 %step, 9
  br label %face

face:
  %f = phi i32 [ 0, %entry ], [ %f1, %advance ]
  %n = phi i32 [ %nv, %entry ], [ %count, %advance ]
  %start = mul i32 %f, %stride
  %parent = getelementptr i32, ptr %idx, i32 %start
  %child = getelementptr i32, ptr %parent, i32 %center
  br label %edge

edge:
  %j = phi i32 [ 0, %face ], [ %j1, %store ]
  %cursor = phi i32 [ %n, %face ], [ %count, %store ]
  %offset = mul i32 %j, %step
  %mid_p = getelementptr i32, ptr %child, i32 %offset
  %mid = load i32, ptr %mid_p, align 4
  %in_bounds = icmp ult i32 %mid, %cap
  %fresh = icmp sge i32 %mid, %nv
  %ordered = icmp sle i32 %mid, %cursor
  %valid = and i1 %fresh, %ordered
  %ok = and i1 %in_bounds, %valid
  br i1 %ok, label %vertices, label %fail

vertices:
  %j1 = add i32 %j, 1
  %j2 = add i32 %j, 2
  %next = urem i32 %j1, 3
  %prev = urem i32 %j2, 3
  %ia = mul i32 %j, %stride
  %ib = mul i32 %next, %stride
  %ic = mul i32 %prev, %stride
  %ap = getelementptr i32, ptr %parent, i32 %ia
  %bp = getelementptr i32, ptr %parent, i32 %ib
  %cp = getelementptr i32, ptr %parent, i32 %ic
  %a = load i32, ptr %ap, align 4
  %b = load i32, ptr %bp, align 4
  %c = load i32, ptr %cp, align 4
  %pp = getelementptr %struct.Vec3f, ptr %verts, i32 %a
  %qp = getelementptr %struct.Vec3f, ptr %verts, i32 %b
  %p = load %struct.Vec3f, ptr %pp, align 4
  %q = load %struct.Vec3f, ptr %qp, align 4
  %edge_id = sub i32 %mid, %nv
  %slot = getelementptr i32, ptr %opposite, i32 %edge_id
  %new = icmp eq i32 %mid, %cursor
  br i1 %new, label %boundary, label %seen

boundary:
  store i32 %c, ptr %slot, align 4
  %half_p = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p, float 0.5)
  %half_q = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %q, float 0.5)
  %midpoint = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %half_p, %struct.Vec3f %half_q)
  %cursor1 = add i32 %cursor, 1
  br label %store

seen:
  %first = load i32, ptr %slot, align 4
  %pair = icmp sge i32 %first, 0
  br i1 %pair, label %interior, label %fail

interior:
  store i32 -1, ptr %slot, align 4
  %rp = getelementptr %struct.Vec3f, ptr %verts, i32 %first
  %sp = getelementptr %struct.Vec3f, ptr %verts, i32 %c
  %r = load %struct.Vec3f, ptr %rp, align 4
  %s = load %struct.Vec3f, ptr %sp, align 4
  %wp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p, float 0.375)
  %wq = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %q, float 0.375)
  %wr = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %r, float 0.125)
  %ws = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %s, float 0.125)
  %pq = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wp, %struct.Vec3f %wq)
  %pqr = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pq, %struct.Vec3f %wr)
  %pqrs = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pqr, %struct.Vec3f %ws)
  br label %store

store:
  %count = phi i32 [ %cursor1, %boundary ], [ %cursor, %interior ]
  %point = phi %struct.Vec3f [ %midpoint, %boundary ], [ %pqrs, %interior ]
  %out = getelementptr %struct.Vec3f, ptr %dest, i32 %mid
  store %struct.Vec3f %point, ptr %out, align 4
  %more = icmp ult i32 %j1, 3
  br i1 %more, label %edge, label %advance

advance:
  %f1 = add i32 %f, 3
  %again = icmp slt i32 %f1, %ni
  br i1 %again, label %face, label %done

done:
  ret i32 %count

fail:
  ret i32 0
}

; For a standalone mesh every vertex is a control vertex.
define dso_local ptr @pbrt_loopsubdiv_limit_normals(ptr %verts, i32 %nv, ptr %idx, i32 %ni) nounwind {
entry:
  %result = call ptr @pbrt_loopsubdiv_normals(ptr %verts, i32 %nv, ptr %idx, i32 %ni, i32 %nv)
  ret ptr %result
}

define dso_local ptr @pbrt_loopsubdiv_normals(ptr %verts, i32 %nv, ptr %idx, i32 %ni, i32 %control_nv) nounwind {
entry:
  %result = call ptr @loop_pass(ptr %verts, i32 %nv, ptr %idx, i32 %ni, i32 %control_nv, i32 1, i32 %nv, ptr null)
  ret ptr %result
}

; Positions and limit tangents must use the same ordered one-ring.
; Only normals use the face-normal fallback for degenerate vertices.
define internal ptr @loop_pass(ptr %verts, i32 %nv, ptr %idx, i32 %ni, i32 %control_nv, i32 %stride, i32 %final_nv, ptr %next_nv) nounwind {
entry:
  %positions = icmp ne ptr %next_nv, null
  %limit = icmp eq i32 %stride, 1
  %mismatch = icmp ne i32 %nv, %final_nv
  %wrong_count = and i1 %limit, %mismatch
  %max_nv = add i32 %nv, %ni
  %cap = call i32 @llvm.smin.i32(i32 %max_nv, i32 %final_nv)
  %stride64 = zext i32 %stride to i64
  %s_acc = alloca %struct.Vec3f, align 8
  %t_acc = alloca %struct.Vec3f, align 8
  %fb_acc = alloca %struct.Vec3f, align 8
  %v_null = icmp eq ptr %verts, null
  %i_null = icmp eq ptr %idx, null
  %nv_bad = icmp sle i32 %nv, 0
  %nt = sdiv i32 %ni, 3
  %nt_bad = icmp sle i32 %nt, 0
  %bad0 = or i1 %v_null, %i_null
  %bad1 = or i1 %nv_bad, %nt_bad
  %invalid = or i1 %bad0, %bad1
  %bad = or i1 %invalid, %wrong_count
  br i1 %bad, label %ret_null, label %alloc_bufs

alloc_bufs:
  %nv64 = sext i32 %nv to i64
  %nt64 = sext i32 %nt to i64
  %nw64 = mul i64 %nt64, 3
  %nvp1_64 = add i64 %nv64, 1
  %v3_sz_p = getelementptr %struct.Vec3f, ptr null, i64 1
  %v3_sz = ptrtoint ptr %v3_sz_p to i64
  %cap64 = sext i32 %cap to i64
  %capacity = select i1 %limit, i64 %nv64, i64 %cap64
  %out_bytes = mul i64 %capacity, %v3_sz
  %i32_nv_b = shl i64 %nv64, 2
  %i32_nvp1_b = shl i64 %nvp1_64, 2
  %i32_nw_b = shl i64 %nw64, 2
  %out_n = call ptr @lml_alloc_zero(i64 %out_bytes)
  %deg = call ptr @lml_alloc_zero(i64 %i32_nv_b)
  %off = call ptr @lml_alloc_zero(i64 %i32_nvp1_b)
  %cur = call ptr @lml_alloc_zero(i64 %i32_nv_b)
  %wnext = call ptr @lml_alloc_zero(i64 %i32_nw_b)
  %wprev = call ptr @lml_alloc_zero(i64 %i32_nw_b)
  %o0 = icmp eq ptr %out_n, null
  %o1 = icmp eq ptr %deg, null
  %o2 = icmp eq ptr %off, null
  %o3 = icmp eq ptr %cur, null
  %o4 = icmp eq ptr %wnext, null
  %o5 = icmp eq ptr %wprev, null
  %oom0 = or i1 %o0, %o1
  %oom1 = or i1 %o2, %o3
  %oom2 = or i1 %o4, %o5
  %oom01 = or i1 %oom0, %oom1
  %oom = or i1 %oom01, %oom2
  br i1 %oom, label %fail_oom, label %deg_loop

fail_oom:
  call void @lml_free(ptr %out_n)
  call void @lml_free(ptr %deg)
  call void @lml_free(ptr %off)
  call void @lml_free(ptr %cur)
  call void @lml_free(ptr %wnext)
  call void @lml_free(ptr %wprev)
  br label %ret_null

deg_loop:
  %dt = phi i32 [ 0, %alloc_bufs ], [ %dt1, %deg_inc ]
  %dt_done = icmp sge i32 %dt, %nt
  br i1 %dt_done, label %prefix_init, label %deg_step

deg_step:
  %dt64 = sext i32 %dt to i64
  %dbase = mul i64 %dt64, 3
  %d3 = mul i64 %dbase, %stride64
  %d3p1 = add i64 %d3, %stride64
  %d3p2 = add i64 %d3p1, %stride64
  %dp0 = getelementptr i32, ptr %idx, i64 %d3
  %dp1 = getelementptr i32, ptr %idx, i64 %d3p1
  %dp2 = getelementptr i32, ptr %idx, i64 %d3p2
  %dv0 = load i32, ptr %dp0, align 4
  %dv1 = load i32, ptr %dp1, align 4
  %dv2 = load i32, ptr %dp2, align 4
  %ok0 = icmp ult i32 %dv0, %nv
  %ok1 = icmp ult i32 %dv1, %nv
  %ok2 = icmp ult i32 %dv2, %nv
  %ok01 = and i1 %ok0, %ok1
  %ok_all = and i1 %ok01, %ok2
  br i1 %ok_all, label %deg_inc, label %fail_oom

deg_inc:
  %dv0_64 = sext i32 %dv0 to i64
  %dv1_64 = sext i32 %dv1 to i64
  %dv2_64 = sext i32 %dv2 to i64
  %dg0p = getelementptr i32, ptr %deg, i64 %dv0_64
  %dg0 = load i32, ptr %dg0p, align 4
  %dg0n = add i32 %dg0, 1
  store i32 %dg0n, ptr %dg0p, align 4
  %dg1p = getelementptr i32, ptr %deg, i64 %dv1_64
  %dg1 = load i32, ptr %dg1p, align 4
  %dg1n = add i32 %dg1, 1
  store i32 %dg1n, ptr %dg1p, align 4
  %dg2p = getelementptr i32, ptr %deg, i64 %dv2_64
  %dg2 = load i32, ptr %dg2p, align 4
  %dg2n = add i32 %dg2, 1
  store i32 %dg2n, ptr %dg2p, align 4
  %dt1 = add i32 %dt, 1
  br label %deg_loop

prefix_init:
  store i32 0, ptr %off, align 4
  br label %prefix_loop

prefix_loop:
  %pu = phi i32 [ 0, %prefix_init ], [ %pu1, %prefix_step ]
  %pmax = phi i32 [ 0, %prefix_init ], [ %pmax1, %prefix_step ]
  %ps = phi i32 [ 0, %prefix_init ], [ %ps1, %prefix_step ]
  %p_done = icmp sge i32 %pu, %nv
  br i1 %p_done, label %alloc_ring, label %prefix_step

prefix_step:
  %pu64 = sext i32 %pu to i64
  %curp = getelementptr i32, ptr %cur, i64 %pu64
  store i32 %ps, ptr %curp, align 4
  %dgp = getelementptr i32, ptr %deg, i64 %pu64
  %dgu = load i32, ptr %dgp, align 4
  %ps1 = add i32 %ps, %dgu
  %pu1_64 = add i64 %pu64, 1
  %offp1 = getelementptr i32, ptr %off, i64 %pu1_64
  store i32 %ps1, ptr %offp1, align 4
  %pmax1 = call i32 @llvm.smax.i32(i32 %pmax, i32 %dgu)
  %pu1 = add i32 %pu, 1
  br label %prefix_loop

alloc_ring:
  %rcap32 = add i32 %pmax, 2
  %rcap64 = sext i32 %rcap32 to i64
  %ring_bytes = mul i64 %rcap64, %v3_sz
  %ring = call ptr @lml_alloc_zero(i64 %ring_bytes)
  %ring_null = icmp eq ptr %ring, null
  br i1 %ring_null, label %fail_oom, label %fill_loop

fill_loop:
  %ft = phi i32 [ 0, %alloc_ring ], [ %ft1, %fill_step ]
  %ft_done = icmp sge i32 %ft, %nt
  br i1 %ft_done, label %vert_loop, label %fill_step

fill_step:
  %ft64 = sext i32 %ft to i64
  %fbase = mul i64 %ft64, 3
  %f3 = mul i64 %fbase, %stride64
  %f3p1 = add i64 %f3, %stride64
  %f3p2 = add i64 %f3p1, %stride64
  %fp0 = getelementptr i32, ptr %idx, i64 %f3
  %fp1 = getelementptr i32, ptr %idx, i64 %f3p1
  %fp2 = getelementptr i32, ptr %idx, i64 %f3p2
  %fv0 = load i32, ptr %fp0, align 4
  %fv1 = load i32, ptr %fp1, align 4
  %fv2 = load i32, ptr %fp2, align 4
  %fv0_64 = sext i32 %fv0 to i64
  %fv1_64 = sext i32 %fv1 to i64
  %fv2_64 = sext i32 %fv2 to i64

  %c0p = getelementptr i32, ptr %cur, i64 %fv0_64
  %c0 = load i32, ptr %c0p, align 4
  %c0n = add i32 %c0, 1
  store i32 %c0n, ptr %c0p, align 4
  %c0_64 = sext i32 %c0 to i64
  %wn0p = getelementptr i32, ptr %wnext, i64 %c0_64
  %wp0p = getelementptr i32, ptr %wprev, i64 %c0_64
  store i32 %fv1, ptr %wn0p, align 4
  store i32 %fv2, ptr %wp0p, align 4

  %c1p = getelementptr i32, ptr %cur, i64 %fv1_64
  %c1 = load i32, ptr %c1p, align 4
  %c1n = add i32 %c1, 1
  store i32 %c1n, ptr %c1p, align 4
  %c1_64 = sext i32 %c1 to i64
  %wn1p = getelementptr i32, ptr %wnext, i64 %c1_64
  %wp1p = getelementptr i32, ptr %wprev, i64 %c1_64
  store i32 %fv2, ptr %wn1p, align 4
  store i32 %fv0, ptr %wp1p, align 4

  %c2p = getelementptr i32, ptr %cur, i64 %fv2_64
  %c2 = load i32, ptr %c2p, align 4
  %c2n = add i32 %c2, 1
  store i32 %c2n, ptr %c2p, align 4
  %c2_64 = sext i32 %c2 to i64
  %wn2p = getelementptr i32, ptr %wnext, i64 %c2_64
  %wp2p = getelementptr i32, ptr %wprev, i64 %c2_64
  store i32 %fv0, ptr %wn2p, align 4
  store i32 %fv1, ptr %wp2p, align 4

  %ft1 = add i32 %ft, 1
  br label %fill_loop

vert_loop:
  %u = phi i32 [ 0, %fill_loop ], [ %u1, %vert_next ]
  %u_done = icmp sge i32 %u, %nv
  br i1 %u_done, label %finish_vertices, label %vert_start

vert_start:
  %u64 = sext i32 %u to i64
  %off_u_p = getelementptr i32, ptr %off, i64 %u64
  %ustart = load i32, ptr %off_u_p, align 4
  %ustart64 = sext i32 %ustart to i64
  %deg_u_p = getelementptr i32, ptr %deg, i64 %u64
  %udeg = load i32, ptr %deg_u_p, align 4
  %out_up = getelementptr %struct.Vec3f, ptr %out_n, i64 %u64
  %pu_vp = getelementptr %struct.Vec3f, ptr %verts, i64 %u64
  %pu_v = load %struct.Vec3f, ptr %pu_vp, align 4
  %no_faces = icmp sle i32 %udeg, 0
  br i1 %no_faces, label %store_zero, label %find_bd_init

store_zero:
  %isolated = select i1 %positions, %struct.Vec3f %pu_v, %struct.Vec3f zeroinitializer
  store %struct.Vec3f %isolated, ptr %out_up, align 4
  br label %vert_next

; Detect whether vertex u lies on a boundary: a wedge m has no neighbor across (u, w_next[m])
find_bd_init:
  br label %bd_outer

bd_outer:
  %bm = phi i32 [ 0, %find_bd_init ], [ %bm1, %bd_outer_next ]
  %bm_done = icmp sge i32 %bm, %udeg
  br i1 %bm_done, label %walk_interior_init, label %bd_outer_step

bd_outer_step:
  %bm_idx = add i32 %ustart, %bm
  %bm_idx64 = sext i32 %bm_idx to i64
  %bm_nv_p = getelementptr i32, ptr %wnext, i64 %bm_idx64
  %bm_nv = load i32, ptr %bm_nv_p, align 4
  br label %bd_inner

bd_inner:
  %bm2 = phi i32 [ 0, %bd_outer_step ], [ %bm2_1, %bd_inner_next ]
  %bm2_done = icmp sge i32 %bm2, %udeg
  br i1 %bm2_done, label %walk_bd_init, label %bd_inner_chk

bd_inner_chk:
  %bm2_idx = add i32 %ustart, %bm2
  %bm2_idx64 = sext i32 %bm2_idx to i64
  %bm2_pv_p = getelementptr i32, ptr %wprev, i64 %bm2_idx64
  %bm2_pv = load i32, ptr %bm2_pv_p, align 4
  %bm_match = icmp eq i32 %bm2_pv, %bm_nv
  br i1 %bm_match, label %bd_outer_next, label %bd_inner_next

bd_inner_next:
  %bm2_1 = add i32 %bm2, 1
  br label %bd_inner

bd_outer_next:
  %bm1 = add i32 %bm, 1
  br label %bd_outer

; --- Boundary one-ring walk starting from wedge %bm (matches SDVertex::oneRing) ---
walk_bd_init:
  %r0_nv64 = sext i32 %bm_nv to i64
  %r0_vp = getelementptr %struct.Vec3f, ptr %verts, i64 %r0_nv64
  %r0_v = load %struct.Vec3f, ptr %r0_vp, align 4
  store %struct.Vec3f %r0_v, ptr %ring, align 4
  br label %walk_bd_loop

walk_bd_loop:
  %bw_cm = phi i32 [ %bm, %walk_bd_init ], [ %bw_m2, %walk_bd_found ]
  %bw_cnt = phi i32 [ 1, %walk_bd_init ], [ %bw_cnt1, %walk_bd_found ]
  %bw_ok_cap = icmp sle i32 %bw_cnt, %udeg
  br i1 %bw_ok_cap, label %walk_bd_push, label %walk_bd_done

walk_bd_push:
  %bw_idx = add i32 %ustart, %bw_cm
  %bw_idx64 = sext i32 %bw_idx to i64
  %bw_pv_p = getelementptr i32, ptr %wprev, i64 %bw_idx64
  %bw_pv = load i32, ptr %bw_pv_p, align 4
  %bw_pv64 = sext i32 %bw_pv to i64
  %bw_vp = getelementptr %struct.Vec3f, ptr %verts, i64 %bw_pv64
  %bw_v = load %struct.Vec3f, ptr %bw_vp, align 4
  %bw_cnt64 = sext i32 %bw_cnt to i64
  %bw_rp = getelementptr %struct.Vec3f, ptr %ring, i64 %bw_cnt64
  store %struct.Vec3f %bw_v, ptr %bw_rp, align 4
  %bw_cnt1 = add i32 %bw_cnt, 1
  br label %walk_bd_search

walk_bd_search:
  %bw_m2 = phi i32 [ 0, %walk_bd_push ], [ %bw_m2_1, %walk_bd_snext ]
  %bw_sdone = icmp sge i32 %bw_m2, %udeg
  br i1 %bw_sdone, label %walk_bd_done_push, label %walk_bd_schk

walk_bd_schk:
  %bw_same = icmp eq i32 %bw_m2, %bw_cm
  br i1 %bw_same, label %walk_bd_snext, label %walk_bd_schk2

walk_bd_schk2:
  %bw_m2_idx = add i32 %ustart, %bw_m2
  %bw_m2_idx64 = sext i32 %bw_m2_idx to i64
  %bw_m2_nv_p = getelementptr i32, ptr %wnext, i64 %bw_m2_idx64
  %bw_m2_nv = load i32, ptr %bw_m2_nv_p, align 4
  %bw_found = icmp eq i32 %bw_m2_nv, %bw_pv
  br i1 %bw_found, label %walk_bd_found, label %walk_bd_snext

walk_bd_snext:
  %bw_m2_1 = add i32 %bw_m2, 1
  br label %walk_bd_search

walk_bd_found:
  br label %walk_bd_loop

walk_bd_done_push:
  br label %walk_bd_done

walk_bd_done:
  %bw_val = phi i32 [ %bw_cnt, %walk_bd_loop ], [ %bw_cnt1, %walk_bd_done_push ]
  %bd_exp = add i32 %udeg, 1
  %bd_man0 = icmp eq i32 %bw_val, %bd_exp
  %bd_man1 = icmp sge i32 %bw_val, 2
  %bd_man = and i1 %bd_man0, %bd_man1
  br i1 %bd_man, label %boundary_ring, label %fallback_init

boundary_ring:
  br i1 %positions, label %weighted, label %bd_tangents

bd_tangents:
  %b_last = sub i32 %bw_val, 1
  %b_last64 = sext i32 %b_last to i64
  %br0 = load %struct.Vec3f, ptr %ring, align 4
  %brlast_p = getelementptr %struct.Vec3f, ptr %ring, i64 %b_last64
  %brlast = load %struct.Vec3f, ptr %brlast_p, align 4
  %bS = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %brlast, %struct.Vec3f %br0)
  store %struct.Vec3f %bS, ptr %s_acc, align 4
  %is_v2 = icmp eq i32 %bw_val, 2
  br i1 %is_v2, label %bd_v2, label %bd_chk3

bd_v2:
  %br1_2p = getelementptr %struct.Vec3f, ptr %ring, i64 1
  %br1_2 = load %struct.Vec3f, ptr %br1_2p, align 4
  %bv2_s = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %br0, %struct.Vec3f %br1_2)
  %bv2_p2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %pu_v, float 2.0)
  %bv2_T = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %bv2_s, %struct.Vec3f %bv2_p2)
  store %struct.Vec3f %bv2_T, ptr %t_acc, align 4
  br label %emit_limit_n

bd_chk3:
  %is_v3 = icmp eq i32 %bw_val, 3
  br i1 %is_v3, label %bd_v3, label %bd_chk4

bd_v3:
  %br1_3p = getelementptr %struct.Vec3f, ptr %ring, i64 1
  %br1_3 = load %struct.Vec3f, ptr %br1_3p, align 4
  %bv3_T = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %br1_3, %struct.Vec3f %pu_v)
  store %struct.Vec3f %bv3_T, ptr %t_acc, align 4
  br label %emit_limit_n

bd_chk4:
  %is_v4 = icmp eq i32 %bw_val, 4
  br i1 %is_v4, label %bd_v4, label %bd_v5

bd_v4:
  %br1_4p = getelementptr %struct.Vec3f, ptr %ring, i64 1
  %br2_4p = getelementptr %struct.Vec3f, ptr %ring, i64 2
  %br3_4p = getelementptr %struct.Vec3f, ptr %ring, i64 3
  %br1_4 = load %struct.Vec3f, ptr %br1_4p, align 4
  %br2_4 = load %struct.Vec3f, ptr %br2_4p, align 4
  %br3_4 = load %struct.Vec3f, ptr %br3_4p, align 4
  %bv4_0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %br0, float -1.0)
  %bv4_1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %br1_4, float 2.0)
  %bv4_2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %br2_4, float 2.0)
  %bv4_3 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %br3_4, float -1.0)
  %bv4_p = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %pu_v, float -2.0)
  %bv4_a = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bv4_0, %struct.Vec3f %bv4_1)
  %bv4_b = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bv4_a, %struct.Vec3f %bv4_2)
  %bv4_c = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bv4_b, %struct.Vec3f %bv4_3)
  %bv4_T = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bv4_c, %struct.Vec3f %bv4_p)
  store %struct.Vec3f %bv4_T, ptr %t_acc, align 4
  br label %emit_limit_n

bd_v5:
  %b_denom = sitofp i32 %b_last to float
  %b_theta = fdiv float f0x40490FDB, %b_denom ; Pi / (valence - 1)
  %b_theta_sc_pair = call { float, float } @pbrt_sincos(float %b_theta)
  %b_st = extractvalue { float, float } %b_theta_sc_pair, 0
  %b_ct = extractvalue { float, float } %b_theta_sc_pair, 1
  %b_2ct = fmul float 2.0, %b_ct
  %b_cf = fsub float %b_2ct, 2.0
  %bv5_end = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %br0, %struct.Vec3f %brlast)
  %bv5_t0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %bv5_end, float %b_st)
  store %struct.Vec3f %bv5_t0, ptr %t_acc, align 4
  br label %bd_v5_loop

bd_v5_loop:
  %bk = phi i32 [ 1, %bd_v5 ], [ %bk1, %bd_v5_step ]
  %bk_done = icmp sge i32 %bk, %b_last
  br i1 %bk_done, label %bd_v5_neg, label %bd_v5_step

bd_v5_step:
  %bkf = sitofp i32 %bk to float
  %bk_ang = fmul float %bkf, %b_theta
  %bk_sn = call float @pbrt_cpu_sinf(float %bk_ang)
  %bk_wt = fmul float %b_cf, %bk_sn
  %bk64 = sext i32 %bk to i64
  %bkp = getelementptr %struct.Vec3f, ptr %ring, i64 %bk64
  %bkv = load %struct.Vec3f, ptr %bkp, align 4
  %bk_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %bkv, float %bk_wt)
  %bt_old = load %struct.Vec3f, ptr %t_acc, align 4
  %bt_new = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bt_old, %struct.Vec3f %bk_sc)
  store %struct.Vec3f %bt_new, ptr %t_acc, align 4
  %bk1 = add i32 %bk, 1
  br label %bd_v5_loop

bd_v5_neg:
  %bt_fin = load %struct.Vec3f, ptr %t_acc, align 4
  %bt_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %bt_fin)
  store %struct.Vec3f %bt_neg, ptr %t_acc, align 4
  br label %emit_limit_n

; v4 starts at the last incident face of each control vertex. A new edge
; starts at the center child of its first face, the third incident wedge.
; Refinement preserves that order.
walk_interior_init:
  %control = icmp slt i32 %u, %control_nv
  %short = icmp slt i32 %udeg, 3
  %use_last = or i1 %control, %short
  %last_wedge = sub i32 %udeg, 1
  %start = select i1 %use_last, i32 %last_wedge, i32 2
  br label %walk_in_loop

walk_in_loop:
  %iw_cm = phi i32 [ %start, %walk_interior_init ], [ %iw_m2, %walk_in_found ]
  %iw_cnt = phi i32 [ 0, %walk_interior_init ], [ %iw_cnt1, %walk_in_found ]
  %iw_ok = icmp slt i32 %iw_cnt, %udeg
  br i1 %iw_ok, label %walk_in_push, label %walk_in_done

walk_in_push:
  %iw_idx = add i32 %ustart, %iw_cm
  %iw_idx64 = sext i32 %iw_idx to i64
  %iw_nv_p = getelementptr i32, ptr %wnext, i64 %iw_idx64
  %iw_nv = load i32, ptr %iw_nv_p, align 4
  %iw_nv64 = sext i32 %iw_nv to i64
  %iw_vp = getelementptr %struct.Vec3f, ptr %verts, i64 %iw_nv64
  %iw_v = load %struct.Vec3f, ptr %iw_vp, align 4
  %iw_cnt64 = sext i32 %iw_cnt to i64
  %iw_rp = getelementptr %struct.Vec3f, ptr %ring, i64 %iw_cnt64
  store %struct.Vec3f %iw_v, ptr %iw_rp, align 4
  %iw_cnt1 = add i32 %iw_cnt, 1
  br label %walk_in_search

walk_in_search:
  %iw_m2 = phi i32 [ 0, %walk_in_push ], [ %iw_m2_1, %walk_in_snext ]
  %iw_sdone = icmp sge i32 %iw_m2, %udeg
  br i1 %iw_sdone, label %walk_in_abort, label %walk_in_schk

walk_in_schk:
  %iw_m2_idx = add i32 %ustart, %iw_m2
  %iw_m2_idx64 = sext i32 %iw_m2_idx to i64
  %iw_m2_pv_p = getelementptr i32, ptr %wprev, i64 %iw_m2_idx64
  %iw_m2_pv = load i32, ptr %iw_m2_pv_p, align 4
  %iw_found = icmp eq i32 %iw_m2_pv, %iw_nv
  br i1 %iw_found, label %walk_in_found, label %walk_in_snext

walk_in_snext:
  %iw_m2_1 = add i32 %iw_m2, 1
  br label %walk_in_search

walk_in_found:
  %iw_back0 = icmp eq i32 %iw_m2, %start
  br i1 %iw_back0, label %walk_in_closed, label %walk_in_loop

walk_in_closed:
  %in_man0 = icmp eq i32 %iw_cnt1, %udeg
  %in_man1 = icmp sge i32 %udeg, 3
  %in_man = and i1 %in_man0, %in_man1
  br i1 %in_man, label %interior_ring, label %fallback_init

interior_ring:
  br i1 %positions, label %weighted, label %in_tangents_init

weighted:
  %count = phi i32 [ %udeg, %interior_ring ], [ %bw_val, %boundary_ring ]
  %boundary = phi i1 [ false, %interior_ring ], [ true, %boundary_ring ]
  %value = call %struct.Vec3f @loop_weight(%struct.Vec3f %pu_v, ptr %ring, i32 %count, i1 %boundary, i1 %limit)
  store %struct.Vec3f %value, ptr %out_up, align 4
  br label %vert_next

walk_in_abort:
  br label %fallback_init

walk_in_done:
  br label %fallback_init

in_tangents_init:
  store %struct.Vec3f zeroinitializer, ptr %s_acc, align 4
  store %struct.Vec3f zeroinitializer, ptr %t_acc, align 4
  %in_valf = sitofp i32 %udeg to float
  br label %in_tangents_loop

in_tangents_loop:
  %ij = phi i32 [ 0, %in_tangents_init ], [ %ij1, %in_tangents_step ]
  %ij_done = icmp sge i32 %ij, %udeg
  br i1 %ij_done, label %emit_limit_n, label %in_tangents_step

in_tangents_step:
  %ijf = sitofp i32 %ij to float
  %i_num = fmul float f0x40C90FDB, %ijf ; 2 * Pi * j
  %i_ang = fdiv float %i_num, %in_valf
  %i_ang_sc_pair = call { float, float } @pbrt_sincos(float %i_ang)
  %i_cs = extractvalue { float, float } %i_ang_sc_pair, 1
  %i_sn = extractvalue { float, float } %i_ang_sc_pair, 0
  %ij64 = sext i32 %ij to i64
  %ij_rp = getelementptr %struct.Vec3f, ptr %ring, i64 %ij64
  %ij_rv = load %struct.Vec3f, ptr %ij_rp, align 4
  %is_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ij_rv, float %i_cs)
  %it_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ij_rv, float %i_sn)
  %is_old = load %struct.Vec3f, ptr %s_acc, align 4
  %it_old = load %struct.Vec3f, ptr %t_acc, align 4
  %is_new = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %is_old, %struct.Vec3f %is_sc)
  %it_new = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %it_old, %struct.Vec3f %it_sc)
  store %struct.Vec3f %is_new, ptr %s_acc, align 4
  store %struct.Vec3f %it_new, ptr %t_acc, align 4
  %ij1 = add i32 %ij, 1
  br label %in_tangents_loop

; --- Compute Normalize(Cross(T, S)); fall back if zero-length ---
emit_limit_n:
  %S_fin = load %struct.Vec3f, ptr %s_acc, align 4
  %T_fin = load %struct.Vec3f, ptr %t_acc, align 4
  %n_raw = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %T_fin, %struct.Vec3f %S_fin)
  %n_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n_raw)
  %n_ok = fcmp ogt float %n_l2, 0.0
  br i1 %n_ok, label %store_limit_n, label %fallback_init

store_limit_n:
  %n_unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %n_raw)
  store %struct.Vec3f %n_unit, ptr %out_up, align 4
  br label %vert_next

; --- Area-weighted face-normal fallback for non-manifold or degenerate vertices ---
fallback_init:
  br i1 %positions, label %invalid_ring, label %face_fallback

face_fallback:
  store %struct.Vec3f zeroinitializer, ptr %fb_acc, align 4
  br label %fallback_loop

fallback_loop:
  %fm = phi i32 [ 0, %face_fallback ], [ %fm1, %fallback_step ]
  %fm_done = icmp sge i32 %fm, %udeg
  br i1 %fm_done, label %fallback_emit, label %fallback_step

fallback_step:
  %fm_idx = add i32 %ustart, %fm
  %fm_idx64 = sext i32 %fm_idx to i64
  %fm_nv_p = getelementptr i32, ptr %wnext, i64 %fm_idx64
  %fm_pv_p = getelementptr i32, ptr %wprev, i64 %fm_idx64
  %fm_nv = load i32, ptr %fm_nv_p, align 4
  %fm_pv = load i32, ptr %fm_pv_p, align 4
  %fm_nv64 = sext i32 %fm_nv to i64
  %fm_pv64 = sext i32 %fm_pv to i64
  %fm_p1p = getelementptr %struct.Vec3f, ptr %verts, i64 %fm_nv64
  %fm_p2p = getelementptr %struct.Vec3f, ptr %verts, i64 %fm_pv64
  %fm_p1 = load %struct.Vec3f, ptr %fm_p1p, align 4
  %fm_p2 = load %struct.Vec3f, ptr %fm_p2p, align 4
  %fe1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %fm_p1, %struct.Vec3f %pu_v)
  %fe2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %fm_p2, %struct.Vec3f %pu_v)
  %fn_tri = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %fe1, %struct.Vec3f %fe2)
  %fb_old = load %struct.Vec3f, ptr %fb_acc, align 4
  %fb_new = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %fb_old, %struct.Vec3f %fn_tri)
  store %struct.Vec3f %fb_new, ptr %fb_acc, align 4
  %fm1 = add i32 %fm, 1
  br label %fallback_loop

fallback_emit:
  %fb_fin = load %struct.Vec3f, ptr %fb_acc, align 4
  %fb_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %fb_fin)
  %fb_ok = fcmp ogt float %fb_l2, 0.0
  br i1 %fb_ok, label %fallback_store_norm, label %store_zero

fallback_store_norm:
  %fb_unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %fb_fin)
  store %struct.Vec3f %fb_unit, ptr %out_up, align 4
  br label %vert_next

vert_next:
  %u1 = add i32 %u, 1
  br label %vert_loop

finish_vertices:
  br i1 %limit, label %cleanup_ok, label %refine_edges

refine_edges:
  %new_count = call i32 @loop_edges(ptr %verts, i32 %nv, ptr %idx, i32 %ni, i32 %stride, ptr %out_n, i32 %cap, ptr %wnext)
  store i32 %new_count, ptr %next_nv, align 4
  %valid = icmp ne i32 %new_count, 0
  br i1 %valid, label %cleanup_ok, label %invalid_ring

invalid_ring:
  call void @lml_free(ptr %ring)
  br label %fail_oom

cleanup_ok:
  call void @lml_free(ptr %deg)
  call void @lml_free(ptr %off)
  call void @lml_free(ptr %cur)
  call void @lml_free(ptr %wnext)
  call void @lml_free(ptr %wprev)
  call void @lml_free(ptr %ring)
  ret ptr %out_n

ret_null:
  ret ptr null
}

; ============================================================================
; Geometric Displacement Subdivision (exact pbrt-v4 TriQuadMesh::Displace/Refine)
;   - Longest-edge bisection with flat open-addressed edge-split hash map
;   - 64-bit indexing throughout for 250M+ displaced triangles (>4 GiB safe)
;   - Parallel texture evaluation, normal normalization, and CTM transform
; ============================================================================

define internal i64 @disp_mix64(i64 %k) nounwind memory(none) alwaysinline {
entry:
  %h0 = lshr i64 %k, 30
  %h1 = xor i64 %k, %h0
  %h2 = mul i64 %h1, -4658895280553007687 ; 0xbf58476d1ce4e5b9
  %h3 = lshr i64 %h2, 27
  %h4 = xor i64 %h2, %h3
  %h5 = mul i64 %h4, -7723592293110705685 ; 0x94d049bb133111eb
  %h6 = lshr i64 %h5, 31
  %h7 = xor i64 %h5, %h6
  ret i64 %h7
}

define internal i64 @disp_next_pow2(i64 %n) nounwind memory(none) {
entry:
  br label %loop
loop:
  %c = phi i64 [ 64, %entry ], [ %c2, %step ]
  %ok = icmp uge i64 %c, %n
  %hi = icmp uge i64 %c, 1073741824 ; 1 << 30
  %done = or i1 %ok, %hi
  br i1 %done, label %ret, label %step
step:
  %c2 = shl i64 %c, 1
  br label %loop
ret:
  ret i64 %c
}

define internal i32 @disp_ht_rehash(ptr captures(none) %st) nounwind cold noinline {
entry:
  %hp_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 8
  %cp_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 9
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %old_ht = load ptr, ptr %hp_p, align 8
  %old_cap = load i64, ptr %cp_p, align 8
  %too_big = icmp uge i64 %old_cap, 1073741824 ; 1 << 30
  br i1 %too_big, label %fail, label %alloc
alloc:
  %new_cap = shl i64 %old_cap, 1
  %bytes = shl i64 %new_cap, 4 ; 16 bytes per DispEdgeSlot
  %new_ht = call ptr @lml_alloc_zero(i64 %bytes)
  %nh_n = icmp eq ptr %new_ht, null
  br i1 %nh_n, label %fail, label %reins_init
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
reins_init:
  %new_mask = sub i64 %new_cap, 1
  br label %loop
loop:
  %s = phi i64 [ 0, %reins_init ], [ %s1, %next ]
  %done = icmp uge i64 %s, %old_cap
  br i1 %done, label %finish, label %step
step:
  %osp = getelementptr %struct.DispEdgeSlot, ptr %old_ht, i64 %s
  %ovp = getelementptr %struct.DispEdgeSlot, ptr %osp, i64 0, i32 1
  %ov = load i32, ptr %ovp, align 4
  %occ = icmp ne i32 %ov, 0
  br i1 %occ, label %move_ent, label %next
move_ent:
  %okp = getelementptr %struct.DispEdgeSlot, ptr %osp, i64 0, i32 0
  %ok = load i64, ptr %okp, align 8
  %h = call i64 @disp_mix64(i64 %ok)
  %sl0 = and i64 %h, %new_mask
  br label %probe
probe:
  %sl = phi i64 [ %sl0, %move_ent ], [ %sl_n, %probe_next ]
  %nsp = getelementptr %struct.DispEdgeSlot, ptr %new_ht, i64 %sl
  %nvp = getelementptr %struct.DispEdgeSlot, ptr %nsp, i64 0, i32 1
  %nv_e = load i32, ptr %nvp, align 4
  %empty = icmp eq i32 %nv_e, 0
  br i1 %empty, label %place, label %probe_next
probe_next:
  %slp1 = add i64 %sl, 1
  %sl_n = and i64 %slp1, %new_mask
  br label %probe
place:
  %nkp = getelementptr %struct.DispEdgeSlot, ptr %nsp, i64 0, i32 0
  store i64 %ok, ptr %nkp, align 8
  store i32 %ov, ptr %nvp, align 4
  br label %next
next:
  %s1 = add i64 %s, 1
  br label %loop
finish:
  call void @lml_free(ptr %old_ht)
  store ptr %new_ht, ptr %hp_p, align 8
  store i64 %new_cap, ptr %cp_p, align 8
  ret i32 1
}

define internal i32 @disp_grow_verts(ptr captures(none) %st) nounwind cold noinline {
entry:
  %Pp = getelementptr %struct.DispState, ptr %st, i64 0, i32 0
  %Np = getelementptr %struct.DispState, ptr %st, i64 0, i32 1
  %Up = getelementptr %struct.DispState, ptr %st, i64 0, i32 2
  %cp = getelementptr %struct.DispState, ptr %st, i64 0, i32 4
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %cap = load i32, ptr %cp, align 4
  %at_max = icmp sge i32 %cap, 1073741824 ; 1 << 30
  br i1 %at_max, label %fail, label %calc
calc:
  %is_sm = icmp slt i32 %cap, 16
  %is_hi = icmp sgt i32 %cap, 536870912
  %dbl = shl i32 %cap, 1
  %nc0 = select i1 %is_sm, i32 32, i32 %dbl
  %ncap = select i1 %is_hi, i32 1073741824, i32 %nc0
  %nc64 = zext i32 %ncap to i64
  %pbytes = mul i64 %nc64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %ubytes = mul i64 %nc64, ptrtoint (ptr getelementptr (%struct.Vec2f, ptr null, i32 1) to i64)

  %oldP = load ptr, ptr %Pp, align 8
  %newP = call ptr @lml_realloc(ptr %oldP, i64 %pbytes)
  %p_bad = icmp eq ptr %newP, null
  br i1 %p_bad, label %fail, label %grow_N
grow_N:
  store ptr %newP, ptr %Pp, align 8
  %oldN = load ptr, ptr %Np, align 8
  %newN = call ptr @lml_realloc(ptr %oldN, i64 %pbytes)
  %n_bad = icmp eq ptr %newN, null
  br i1 %n_bad, label %fail, label %grow_U
grow_U:
  store ptr %newN, ptr %Np, align 8
  %oldU = load ptr, ptr %Up, align 8
  %newU = call ptr @lml_realloc(ptr %oldU, i64 %ubytes)
  %u_bad = icmp eq ptr %newU, null
  br i1 %u_bad, label %fail, label %ok
ok:
  store ptr %newU, ptr %Up, align 8
  store i32 %ncap, ptr %cp, align 4
  ret i32 1
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
}

define internal i32 @disp_grow_tris(ptr captures(none) %st) nounwind cold noinline {
entry:
  %Ip = getelementptr %struct.DispState, ptr %st, i64 0, i32 5
  %cp = getelementptr %struct.DispState, ptr %st, i64 0, i32 7
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %cap = load i32, ptr %cp, align 4
  %at_max = icmp sge i32 %cap, 715827882 ; INT32_MAX / 3 (matches pbrt-v4)
  br i1 %at_max, label %fail, label %calc
calc:
  %is_sm = icmp slt i32 %cap, 16
  %is_hi = icmp sgt i32 %cap, 357913941
  %dbl = shl i32 %cap, 1
  %nc0 = select i1 %is_sm, i32 32, i32 %dbl
  %ncap = select i1 %is_hi, i32 715827882, i32 %nc0
  %nc64 = zext i32 %ncap to i64
  %ibytes = mul i64 %nc64, 12
  %oldI = load ptr, ptr %Ip, align 8
  %newI = call ptr @lml_realloc(ptr %oldI, i64 %ibytes)
  %i_bad = icmp eq ptr %newI, null
  br i1 %i_bad, label %fail, label %ok
ok:
  store ptr %newI, ptr %Ip, align 8
  store i32 %ncap, ptr %cp, align 4
  ret i32 1
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
}

; ============================================================================
; Level-Synchronous Parallel BFS Displacement Refinement (v4o/c algorithm)
; Uses key == 0 as empty sentinel in demand-zeroed DispEdgeSlot table (valid
; split edges always have d^2 >= max_d2 > 0 => v0 < v1 => v1 >= 1 => key != 0).
; ============================================================================

define internal i32 @bfs_reserve_verts(ptr captures(none) %st, i64 %need) nounwind {
entry:
  %Pp = getelementptr %struct.DispState, ptr %st, i64 0, i32 0
  %Np = getelementptr %struct.DispState, ptr %st, i64 0, i32 1
  %Up = getelementptr %struct.DispState, ptr %st, i64 0, i32 2
  %cp = getelementptr %struct.DispState, ptr %st, i64 0, i32 4
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %cap32 = load i32, ptr %cp, align 4
  %cap64 = zext i32 %cap32 to i64
  %enough = icmp ule i64 %need, %cap64
  br i1 %enough, label %ret_ok, label %chk_max
chk_max:
  %too_big = icmp ugt i64 %need, 1073741824 ; 1 << 30
  br i1 %too_big, label %fail, label %calc
calc:
  %c_init = select i1 %enough, i64 %cap64, i64 %cap64
  %c_sm = icmp ult i64 %c_init, 64
  %c0 = select i1 %c_sm, i64 64, i64 %c_init
  br label %grow_loop
grow_loop:
  %nc = phi i64 [ %c0, %calc ], [ %nc2, %grow_step ]
  %ok_sz = icmp uge i64 %nc, %need
  %at_cap = icmp uge i64 %nc, 1073741824
  %done_g = or i1 %ok_sz, %at_cap
  br i1 %done_g, label %do_realloc, label %grow_step
grow_step:
  %nc2_r = shl i64 %nc, 1
  %nc2_hi = icmp ugt i64 %nc2_r, 1073741824
  %nc2 = select i1 %nc2_hi, i64 1073741824, i64 %nc2_r
  br label %grow_loop
do_realloc:
  %pbytes = mul i64 %nc, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %ubytes = mul i64 %nc, ptrtoint (ptr getelementptr (%struct.Vec2f, ptr null, i32 1) to i64)
  %oldP = load ptr, ptr %Pp, align 8
  %newP = call ptr @lml_realloc(ptr %oldP, i64 %pbytes)
  %p_bad = icmp eq ptr %newP, null
  br i1 %p_bad, label %fail, label %grow_N
grow_N:
  store ptr %newP, ptr %Pp, align 8
  %oldN = load ptr, ptr %Np, align 8
  %newN = call ptr @lml_realloc(ptr %oldN, i64 %pbytes)
  %n_bad = icmp eq ptr %newN, null
  br i1 %n_bad, label %fail, label %grow_U
grow_U:
  store ptr %newN, ptr %Np, align 8
  %oldU = load ptr, ptr %Up, align 8
  %newU = call ptr @lml_realloc(ptr %oldU, i64 %ubytes)
  %u_bad = icmp eq ptr %newU, null
  br i1 %u_bad, label %fail, label %ok_st
ok_st:
  store ptr %newU, ptr %Up, align 8
  %nc32 = trunc i64 %nc to i32
  store i32 %nc32, ptr %cp, align 4
  br label %ret_ok
ret_ok:
  ret i32 1
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
}

define internal i32 @bfs_reserve_tris(ptr captures(none) %st, i64 %need) nounwind {
entry:
  %Ip = getelementptr %struct.DispState, ptr %st, i64 0, i32 5
  %cp = getelementptr %struct.DispState, ptr %st, i64 0, i32 7
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %cap32 = load i32, ptr %cp, align 4
  %cap64 = zext i32 %cap32 to i64
  %enough = icmp ule i64 %need, %cap64
  br i1 %enough, label %ret_ok, label %chk_max
chk_max:
  %too_big = icmp ugt i64 %need, 715827882 ; INT32_MAX / 3
  br i1 %too_big, label %fail, label %calc
calc:
  %c_sm = icmp ult i64 %cap64, 64
  %c0 = select i1 %c_sm, i64 64, i64 %cap64
  br label %grow_loop
grow_loop:
  %nc = phi i64 [ %c0, %calc ], [ %nc2, %grow_step ]
  %ok_sz = icmp uge i64 %nc, %need
  %at_cap = icmp uge i64 %nc, 715827882
  %done_g = or i1 %ok_sz, %at_cap
  br i1 %done_g, label %do_realloc, label %grow_step
grow_step:
  %nc2_r = shl i64 %nc, 1
  %nc2_hi = icmp ugt i64 %nc2_r, 715827882
  %nc2 = select i1 %nc2_hi, i64 715827882, i64 %nc2_r
  br label %grow_loop
do_realloc:
  %ibytes = mul i64 %nc, 12
  %oldI = load ptr, ptr %Ip, align 8
  %newI = call ptr @lml_realloc(ptr %oldI, i64 %ibytes)
  %i_bad = icmp eq ptr %newI, null
  br i1 %i_bad, label %fail, label %ok_st
ok_st:
  store ptr %newI, ptr %Ip, align 8
  %nc32 = trunc i64 %nc to i32
  store i32 %nc32, ptr %cp, align 4
  br label %ret_ok
ret_ok:
  ret i32 1
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
}

define internal void @bfs_rehash_worker(i64 %s, i64 %e, i32 %tid, ptr readonly captures(none) %raw) nounwind {
entry:
  %p0 = getelementptr inbounds %struct.BfsRehashCtx, ptr %raw, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.BfsRehashCtx, ptr %raw, i64 0, i32 1
  %p2 = getelementptr inbounds %struct.BfsRehashCtx, ptr %raw, i64 0, i32 2
  %old_ht = load ptr, ptr %p0, align 8
  %new_ht = load ptr, ptr %p1, align 8
  %nmask = load i64, ptr %p2, align 8
  br label %loop
loop:
  %i = phi i64 [ %s, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %e
  br i1 %done, label %ret_v, label %step
step:
  %osp = getelementptr inbounds %struct.DispEdgeSlot, ptr %old_ht, i64 %i
  %okp = getelementptr inbounds %struct.DispEdgeSlot, ptr %osp, i64 0, i32 0
  %ok = load i64, ptr %okp, align 8
  %is_emp = icmp eq i64 %ok, 0
  br i1 %is_emp, label %next, label %move_ent
move_ent:
  %ovp = getelementptr inbounds %struct.DispEdgeSlot, ptr %osp, i64 0, i32 1
  %ov = load i32, ptr %ovp, align 4
  %h = call i64 @disp_mix64(i64 %ok)
  %sl0 = and i64 %h, %nmask
  br label %probe
probe:
  %sl = phi i64 [ %sl0, %move_ent ], [ %sl_n, %probe_next ]
  %nsp = getelementptr inbounds %struct.DispEdgeSlot, ptr %new_ht, i64 %sl
  %nkp = getelementptr inbounds %struct.DispEdgeSlot, ptr %nsp, i64 0, i32 0
  %cur = load atomic i64, ptr %nkp monotonic, align 8
  %c_emp = icmp eq i64 %cur, 0
  br i1 %c_emp, label %try_cas, label %probe_next
try_cas:
  %cx = cmpxchg weak ptr %nkp, i64 0, i64 %ok monotonic monotonic, align 8
  %cx_ok = extractvalue { i64, i1 } %cx, 1
  br i1 %cx_ok, label %placed, label %probe_next
placed:
  %nvp = getelementptr inbounds %struct.DispEdgeSlot, ptr %nsp, i64 0, i32 1
  store i32 %ov, ptr %nvp, align 4
  br label %next
probe_next:
  %slp1 = add i64 %sl, 1
  %sl_n = and i64 %slp1, %nmask
  br label %probe
next:
  %i1 = add nsw i64 %i, 1
  br label %loop
ret_v:
  ret void
}

define internal i32 @bfs_emap_ensure_cap(ptr captures(none) %st, i64 %extra) nounwind {
entry:
  %rctx = alloca %struct.BfsRehashCtx, align 8
  %hp_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 8
  %cp_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 9
  %cnt_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 10
  %oom_p = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  %old_cap = load i64, ptr %cp_p, align 8
  %cnt = load i64, ptr %cnt_p, align 8
  %tot0 = add i64 %cnt, %extra
  %tot1 = add i64 %tot0, 1
  %lhs = mul i64 %tot1, 10
  br label %sz_loop
sz_loop:
  %nc = phi i64 [ %old_cap, %entry ], [ %nc2, %sz_grow ]
  %rhs = mul i64 %nc, 7
  %ok_load = icmp ult i64 %lhs, %rhs
  br i1 %ok_load, label %chk_need, label %sz_chk_hi
sz_chk_hi:
  %at_max = icmp uge i64 %nc, 1073741824 ; 1 << 30 (fits in u32 slot_idx!)
  br i1 %at_max, label %fail, label %sz_grow
sz_grow:
  %nc2 = shl i64 %nc, 1
  br label %sz_loop
chk_need:
  %same = icmp eq i64 %nc, %old_cap
  br i1 %same, label %ret_ok, label %do_alloc
do_alloc:
  %bytes = shl i64 %nc, 4 ; 16 bytes per DispEdgeSlot (demand-zeroed => key==0 empty!)
  %new_ht = call ptr @lml_alloc_zero(i64 %bytes)
  %nh_n = icmp eq ptr %new_ht, null
  br i1 %nh_n, label %fail, label %do_rehash
do_rehash:
  %old_ht = load ptr, ptr %hp_p, align 8
  %nmask = sub i64 %nc, 1
  %rc0 = getelementptr %struct.BfsRehashCtx, ptr %rctx, i64 0, i32 0
  %rc1 = getelementptr %struct.BfsRehashCtx, ptr %rctx, i64 0, i32 1
  %rc2 = getelementptr %struct.BfsRehashCtx, ptr %rctx, i64 0, i32 2
  store ptr %old_ht, ptr %rc0, align 8
  store ptr %new_ht, ptr %rc1, align 8
  store i64 %nmask, ptr %rc2, align 8
  %use_par = icmp uge i64 %old_cap, 65536
  br i1 %use_par, label %rehash_par, label %rehash_seq
rehash_par:
  call void @lml_parallel_for(i64 0, i64 %old_cap, i64 16384, ptr @bfs_rehash_worker, ptr %rctx)
  br label %rehash_done
rehash_seq:
  call void @bfs_rehash_worker(i64 0, i64 %old_cap, i32 0, ptr %rctx)
  br label %rehash_done
rehash_done:
  call void @lml_free(ptr %old_ht)
  store ptr %new_ht, ptr %hp_p, align 8
  store i64 %nc, ptr %cp_p, align 8
  br label %ret_ok
ret_ok:
  ret i32 1
fail:
  store i32 1, ptr %oom_p, align 4
  ret i32 0
}

define internal i32 @bfs_new_edge_push(ptr captures(none) %vec, i32 %e0, i32 %e1, i32 %slot_idx) nounwind alwaysinline {
entry:
  %dp = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %vec, i64 0, i32 0
  %lp = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %vec, i64 0, i32 1
  %cp = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %vec, i64 0, i32 2
  %len = load i64, ptr %lp, align 8
  %cap = load i64, ptr %cp, align 8
  %need0 = icmp uge i64 %len, %cap
  %need = call i1 @llvm.expect.i1(i1 %need0, i1 false)
  br i1 %need, label %grow, label %entry_fast
grow:
  %z = icmp eq i64 %cap, 0
  %dbl = shl i64 %cap, 1
  %nc = select i1 %z, i64 256, i64 %dbl
  %nb = mul i64 %nc, 12
  %old_d = load ptr, ptr %dp, align 8
  %new_d = call ptr @lml_realloc(ptr %old_d, i64 %nb)
  %bad = icmp eq ptr %new_d, null
  br i1 %bad, label %fail, label %grow_ok
grow_ok:
  store ptr %new_d, ptr %dp, align 8
  store i64 %nc, ptr %cp, align 8
  br label %put
put:
  %data = phi ptr [ %new_d, %grow_ok ], [ %old_d_fast, %entry_fast ]
  br label %do_store
entry_fast:
  %old_d_fast = load ptr, ptr %dp, align 8
  br label %put
do_store:
  %ep = getelementptr inbounds %struct.BfsNewEdge, ptr %data, i64 %len
  %f0 = getelementptr inbounds %struct.BfsNewEdge, ptr %ep, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.BfsNewEdge, ptr %ep, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.BfsNewEdge, ptr %ep, i64 0, i32 2
  store i32 %e0, ptr %f0, align 4
  store i32 %e1, ptr %f1, align 4
  store i32 %slot_idx, ptr %f2, align 4
  %len1 = add nuw nsw i64 %len, 1
  store i64 %len1, ptr %lp, align 8
  ret i32 1
fail:
  ret i32 0
}

; Step 1: Parallel classify triangles (done vs split + longest-edge selection, squared distance)
define internal void @bfs_classify_worker(i64 %cs, i64 %ce, i32 %tid, ptr readonly captures(none) %c) nounwind {
entry:
  %p0 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 1
  %p2 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 2
  %p3 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 3
  %p4 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 4
  %p5 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 5
  %p6 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 6
  %p7 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 7
  %p8 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 8

  %ch_st = load ptr, ptr %p0, align 8
  %cur_t = load ptr, ptr %p1, align 8
  %pts = load ptr, ptr %p2, align 8
  %flagp = getelementptr %struct.BfsLevelCtx, ptr %c, i64 0, i32 23
  %flags = load ptr, ptr %flagp, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_done = load ptr, ptr %p4, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %ctm = load ptr, ptr %p6, align 8
  %fs_i = load i32, ptr %p7, align 4
  %force_stop = icmp ne i32 %fs_i, 0
  %max_dist = load float, ptr %p8, align 4
  br label %ch_loop

ch_loop:
  %ch = phi i64 [ %cs, %entry ], [ %ch1, %ch_done_blk ]
  %ch_end = icmp sge i64 %ch, %ce
  br i1 %ch_end, label %ret_v, label %ch_prep

ch_prep:
  %ch1 = add nsw i64 %ch, 1
  %sp_s = getelementptr inbounds i64, ptr %ch_st, i64 %ch
  %sp_e = getelementptr inbounds i64, ptr %ch_st, i64 %ch1
  %s = load i64, ptr %sp_s, align 8
  %e = load i64, ptr %sp_e, align 8
  br i1 %force_stop, label %force_loop, label %tri_loop

force_loop:
  %fi = phi i64 [ %s, %ch_prep ], [ %fi1, %force_step ]
  %fd = icmp sge i64 %fi, %e
  br i1 %fd, label %force_fin, label %force_step
force_step:
  %fsp = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %fi, i32 0
  store i32 -1, ptr %fsp, align 4
  %fi1 = add nsw i64 %fi, 1
  br label %force_loop
force_fin:
  %fnd = sub i64 %e, %s
  br label %ch_done_blk

tri_loop:
  %i = phi i64 [ %s, %ch_prep ], [ %i1, %tri_next ]
  %nd = phi i64 [ 0, %ch_prep ], [ %nd_n, %tri_next ]
  %ns = phi i64 [ 0, %ch_prep ], [ %ns_n, %tri_next ]
  %td = icmp sge i64 %i, %e
  br i1 %td, label %ch_done_blk, label %tri_step

tri_step:
  %t3 = mul nuw nsw i64 %i, 3
  %t3_1 = add nuw nsw i64 %t3, 1
  %t3_2 = add nuw nsw i64 %t3, 2
  %ip0 = getelementptr inbounds i32, ptr %cur_t, i64 %t3
  %ip1 = getelementptr inbounds i32, ptr %cur_t, i64 %t3_1
  %ip2 = getelementptr inbounds i32, ptr %cur_t, i64 %t3_2
  %v0 = load i32, ptr %ip0, align 4
  %v1 = load i32, ptr %ip1, align 4
  %v2 = load i32, ptr %ip2, align 4
  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %v2_64 = zext i32 %v2 to i64
  %pp0 = getelementptr inbounds %struct.Vec3f, ptr %pts, i64 %v0_64
  %pp1 = getelementptr inbounds %struct.Vec3f, ptr %pts, i64 %v1_64
  %pp2 = getelementptr inbounds %struct.Vec3f, ptr %pts, i64 %v2_64
  %pt0 = load %struct.Vec3f, ptr %pp0, align 4
  %pt1 = load %struct.Vec3f, ptr %pp1, align 4
  %pt2 = load %struct.Vec3f, ptr %pp2, align 4
  %edge_index = call i32 @disp_split_index(ptr %ctm, %struct.Vec3f %pt0, %struct.Vec3f %pt1, %struct.Vec3f %pt2, float %max_dist)
  %do_sp = icmp sge i32 %edge_index, 0
  %ssp = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %i
  br i1 %do_sp, label %mark_split, label %mark_done

mark_done:
  %md0 = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 0
  store i32 -1, ptr %md0, align 4
  %nd1 = add nuw nsw i64 %nd, 1
  br label %tri_next

mark_split:
  %flag = getelementptr i8, ptr %flags, i64 %i
  store i8 1, ptr %flag, align 1
  %pick01 = icmp eq i32 %edge_index, 0
  %pick12 = icmp eq i32 %edge_index, 1
  %va0 = select i1 %pick12, i32 %v1, i32 %v2
  %vb0 = select i1 %pick12, i32 %v2, i32 %v0
  %vc0 = select i1 %pick12, i32 %v0, i32 %v1
  %a = select i1 %pick01, i32 %v0, i32 %va0
  %b = select i1 %pick01, i32 %v1, i32 %vb0
  %cv = select i1 %pick01, i32 %v2, i32 %vc0
  %ms0 = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 0
  %ms1 = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 1
  %ms2 = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 2
  store i32 %a, ptr %ms0, align 4
  store i32 %b, ptr %ms1, align 4
  store i32 %cv, ptr %ms2, align 4
  %ns1 = add nuw nsw i64 %ns, 1
  br label %tri_next

tri_next:
  %nd_n = phi i64 [ %nd1, %mark_done ], [ %nd, %mark_split ]
  %ns_n = phi i64 [ %ns, %mark_done ], [ %ns1, %mark_split ]
  %i1 = add nsw i64 %i, 1
  br label %tri_loop

ch_done_blk:
  %nd_f = phi i64 [ %fnd, %force_fin ], [ %nd, %tri_loop ]
  %ns_f = phi i64 [ 0, %force_fin ], [ %ns, %tri_loop ]
  %dp = getelementptr inbounds i64, ptr %ch_done, i64 %ch
  %sp = getelementptr inbounds i64, ptr %ch_split, i64 %ch
  store i64 %nd_f, ptr %dp, align 8
  store i64 %ns_f, ptr %sp, align 8
  br label %ch_loop

ret_v:
  ret void
}

; Step 2: Parallel emit finished leaf triangles into out_tris
define internal void @bfs_emit_done_worker(i64 %cs, i64 %ce, i32 %tid, ptr readonly captures(none) %c) nounwind {
entry:
  %p0 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 1
  %p3 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 3
  %p4 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 4
  %p9 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 9
  %p10 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 10
  %ch_st = load ptr, ptr %p0, align 8
  %cur_t = load ptr, ptr %p1, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_done = load ptr, ptr %p4, align 8
  %out_t = load ptr, ptr %p9, align 8
  %done_off = load ptr, ptr %p10, align 8
  br label %ch_loop

ch_loop:
  %ch = phi i64 [ %cs, %entry ], [ %ch1, %ch_next ]
  %ch_end = icmp sge i64 %ch, %ce
  br i1 %ch_end, label %ret_v, label %ch_chk
ch_chk:
  %cd_p = getelementptr inbounds i64, ptr %ch_done, i64 %ch
  %cd = load i64, ptr %cd_p, align 8
  %has_d = icmp ne i64 %cd, 0
  br i1 %has_d, label %ch_prep, label %ch_next
ch_prep:
  %chp1 = add nsw i64 %ch, 1
  %sp_s = getelementptr inbounds i64, ptr %ch_st, i64 %ch
  %sp_e = getelementptr inbounds i64, ptr %ch_st, i64 %chp1
  %s = load i64, ptr %sp_s, align 8
  %e = load i64, ptr %sp_e, align 8
  %do_p = getelementptr inbounds i64, ptr %done_off, i64 %ch
  %doff = load i64, ptr %do_p, align 8
  %dst0 = mul nuw nsw i64 %doff, 3
  br label %tri_loop
tri_loop:
  %i = phi i64 [ %s, %ch_prep ], [ %i1, %tri_next ]
  %dst = phi i64 [ %dst0, %ch_prep ], [ %dst_n, %tri_next ]
  %td = icmp sge i64 %i, %e
  br i1 %td, label %ch_next, label %tri_step
tri_step:
  %e0p = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %i, i32 0
  %e0 = load i32, ptr %e0p, align 4
  %is_leaf = icmp slt i32 %e0, 0
  br i1 %is_leaf, label %emit, label %tri_next
emit:
  %t3 = mul nuw nsw i64 %i, 3
  %t3_1 = add nuw nsw i64 %t3, 1
  %t3_2 = add nuw nsw i64 %t3, 2
  %sp0 = getelementptr inbounds i32, ptr %cur_t, i64 %t3
  %sp1 = getelementptr inbounds i32, ptr %cur_t, i64 %t3_1
  %sp2 = getelementptr inbounds i32, ptr %cur_t, i64 %t3_2
  %v0 = load i32, ptr %sp0, align 4
  %v1 = load i32, ptr %sp1, align 4
  %v2 = load i32, ptr %sp2, align 4
  %d1 = add nuw nsw i64 %dst, 1
  %d2 = add nuw nsw i64 %dst, 2
  %dp0 = getelementptr inbounds i32, ptr %out_t, i64 %dst
  %dp1 = getelementptr inbounds i32, ptr %out_t, i64 %d1
  %dp2 = getelementptr inbounds i32, ptr %out_t, i64 %d2
  store i32 %v0, ptr %dp0, align 4
  store i32 %v1, ptr %dp1, align 4
  store i32 %v2, ptr %dp2, align 4
  %dst3 = add nuw nsw i64 %dst, 3
  br label %tri_next
tri_next:
  %dst_n = phi i64 [ %dst, %tri_step ], [ %dst3, %emit ]
  %i1 = add nsw i64 %i, 1
  br label %tri_loop
ch_next:
  %ch1 = add nsw i64 %ch, 1
  br label %ch_loop
ret_v:
  ret void
}

; Step 3a: Lock-free parallel edge claim in demand-zeroed DispEdgeSlot hash table
define internal void @bfs_claim_worker(i64 %cs, i64 %ce, i32 %tid, ptr captures(none) %c) nounwind {
entry:
  %p0 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 0
  %p3 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 3
  %p5 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 5
  %p11 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 11
  %p12 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 12
  %p13 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 13
  %p14 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 14
  %oom_p = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 15

  %ch_st = load ptr, ptr %p0, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %ht = load ptr, ptr %p11, align 8
  %mask = load i64, ptr %p12, align 8
  %split_slots = load ptr, ptr %p13, align 8
  %ch_new_arr = load ptr, ptr %p14, align 8
  br label %ch_loop

ch_loop:
  %ch = phi i64 [ %cs, %entry ], [ %ch1, %ch_next ]
  %ch_end = icmp sge i64 %ch, %ce
  br i1 %ch_end, label %ret_v, label %ch_chk
ch_chk:
  %cs_p = getelementptr inbounds i64, ptr %ch_split, i64 %ch
  %cs_v = load i64, ptr %cs_p, align 8
  %has_s = icmp ne i64 %cs_v, 0
  br i1 %has_s, label %ch_prep, label %ch_next
ch_prep:
  %chp1 = add nsw i64 %ch, 1
  %sp_s = getelementptr inbounds i64, ptr %ch_st, i64 %ch
  %sp_e = getelementptr inbounds i64, ptr %ch_st, i64 %chp1
  %s = load i64, ptr %sp_s, align 8
  %e = load i64, ptr %sp_e, align 8
  %local_vec = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %ch_new_arr, i64 %ch
  br label %tri_loop
tri_loop:
  %i = phi i64 [ %s, %ch_prep ], [ %i1, %tri_next ]
  %td = icmp sge i64 %i, %e
  br i1 %td, label %ch_next, label %tri_step
tri_step:
  %ssp = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %i
  %e0p = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 0
  %e0 = load i32, ptr %e0p, align 4
  %is_leaf = icmp slt i32 %e0, 0
  br i1 %is_leaf, label %tri_next, label %do_claim
do_claim:
  %e1p = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 1
  %e1 = load i32, ptr %e1p, align 4
  %sw = icmp sgt i32 %e0, %e1
  %v0 = select i1 %sw, i32 %e1, i32 %e0
  %v1 = select i1 %sw, i32 %e0, i32 %e1
  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %k_hi = shl nuw i64 %v0_64, 32
  %key = or i64 %k_hi, %v1_64
  %h = call i64 @disp_mix64(i64 %key)
  %sl0 = and i64 %h, %mask
  br label %probe
probe:
  %sl = phi i64 [ %sl0, %do_claim ], [ %sl_n, %probe_next ]
  %kp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht, i64 %sl, i32 0
  %cur = load atomic i64, ptr %kp monotonic, align 8
  %hit = icmp eq i64 %cur, %key
  br i1 %hit, label %found_existing, label %chk_emp
chk_emp:
  %is_emp = icmp eq i64 %cur, 0
  br i1 %is_emp, label %try_cas, label %probe_next
try_cas:
  %cx = cmpxchg ptr %kp, i64 0, i64 %key monotonic monotonic, align 8
  %cx_old = extractvalue { i64, i1 } %cx, 0
  %cx_ok = extractvalue { i64, i1 } %cx, 1
  br i1 %cx_ok, label %claimed_new, label %chk_cas_hit
chk_cas_hit:
  %cas_hit = icmp eq i64 %cx_old, %key
  br i1 %cas_hit, label %found_existing, label %probe_next
probe_next:
  %slp1 = add i64 %sl, 1
  %sl_n = and i64 %slp1, %mask
  br label %probe
claimed_new:
  %sl32_n = trunc i64 %sl to i32
  %pok = call i32 @bfs_new_edge_push(ptr %local_vec, i32 %v0, i32 %v1, i32 %sl32_n)
  %pbad = icmp eq i32 %pok, 0
  br i1 %pbad, label %set_oom, label %store_slot
set_oom:
  store atomic i32 1, ptr %oom_p monotonic, align 4
  ret void
found_existing:
  %sl32_e = trunc i64 %sl to i32
  br label %store_slot
store_slot:
  %sl32 = phi i32 [ %sl32_n, %claimed_new ], [ %sl32_e, %found_existing ]
  %slotp = getelementptr inbounds i32, ptr %split_slots, i64 %i
  store i32 %sl32, ptr %slotp, align 4
  br label %tri_next
tri_next:
  %i1 = add nsw i64 %i, 1
  br label %tri_loop
ch_next:
  %ch1 = add nsw i64 %ch, 1
  br label %ch_loop
ret_v:
  ret void
}

; Step 3b: Parallel midpoint P/N/UV interpolation & writing vmid into claimed hash slots
define internal void @bfs_midpoint_worker(i64 %cs, i64 %ce, i32 %tid, ptr readonly captures(none) %c) nounwind {
entry:
  %p11 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 11
  %p14 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 14
  %p16 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 16
  %p17 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 17
  %p18 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 18
  %p19 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 19
  %p20 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 20

  %ht = load ptr, ptr %p11, align 8
  %ch_new_arr = load ptr, ptr %p14, align 8
  %P = load ptr, ptr %p16, align 8
  %N = load ptr, ptr %p17, align 8
  %UV = load ptr, ptr %p18, align 8
  %base_v = load i64, ptr %p19, align 8
  %nv_off = load ptr, ptr %p20, align 8
  br label %ch_loop

ch_loop:
  %ch = phi i64 [ %cs, %entry ], [ %ch1, %ch_next ]
  %ch_end = icmp sge i64 %ch, %ce
  br i1 %ch_end, label %ret_v, label %ch_prep
ch_prep:
  %vec = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %ch_new_arr, i64 %ch
  %dp = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %vec, i64 0, i32 0
  %lp = getelementptr inbounds %struct.BfsNewEdgeVec, ptr %vec, i64 0, i32 1
  %data = load ptr, ptr %dp, align 8
  %len = load i64, ptr %lp, align 8
  %has_k = icmp sgt i64 %len, 0
  br i1 %has_k, label %ch_go, label %ch_next
ch_go:
  %nvo_p = getelementptr inbounds i64, ptr %nv_off, i64 %ch
  %nvo = load i64, ptr %nvo_p, align 8
  %vbase = add i64 %base_v, %nvo
  br label %k_loop

k_loop:
  %k = phi i64 [ 0, %ch_go ], [ %k1, %k_next ]
  %kd = icmp sge i64 %k, %len
  br i1 %kd, label %ch_next, label %k_step

k_step:
  %vmid64 = add i64 %vbase, %k
  %vmid32 = trunc i64 %vmid64 to i32
  %nep = getelementptr inbounds %struct.BfsNewEdge, ptr %data, i64 %k
  %ne0p = getelementptr inbounds %struct.BfsNewEdge, ptr %nep, i64 0, i32 0
  %ne1p = getelementptr inbounds %struct.BfsNewEdge, ptr %nep, i64 0, i32 1
  %nesp = getelementptr inbounds %struct.BfsNewEdge, ptr %nep, i64 0, i32 2
  %e0 = load i32, ptr %ne0p, align 4
  %e1 = load i32, ptr %ne1p, align 4
  %sl32 = load i32, ptr %nesp, align 4
  %sl64 = zext i32 %sl32 to i64
  %hvp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht, i64 %sl64, i32 1
  store i32 %vmid32, ptr %hvp, align 4

  %e0_64 = zext i32 %e0 to i64
  %e1_64 = zext i32 %e1 to i64

  ; P[vmid] = 0.5 * (P[e0] + P[e1])
  %p0p = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %e0_64
  %p1p = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %e1_64
  %p0 = load %struct.Vec3f, ptr %p0p, align 4
  %p1 = load %struct.Vec3f, ptr %p1p, align 4
  %p0x = extractvalue %struct.Vec3f %p0, 0
  %p0y = extractvalue %struct.Vec3f %p0, 1
  %p0z = extractvalue %struct.Vec3f %p0, 2
  %p1x = extractvalue %struct.Vec3f %p1, 0
  %p1y = extractvalue %struct.Vec3f %p1, 1
  %p1z = extractvalue %struct.Vec3f %p1, 2
  %spx = fadd float %p0x, %p1x
  %spy = fadd float %p0y, %p1y
  %spz = fadd float %p0z, %p1z
  %mpx = fmul float %spx, 0.5
  %mpy = fmul float %spy, 0.5
  %mpz = fmul float %spz, 0.5
  %mp0 = insertvalue %struct.Vec3f poison, float %mpx, 0
  %mp1 = insertvalue %struct.Vec3f %mp0, float %mpy, 1
  %mp2 = insertvalue %struct.Vec3f %mp1, float %mpz, 2
  %pmp = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %vmid64
  store %struct.Vec3f %mp2, ptr %pmp, align 4

  ; N[vmid] = Normalize(N[e0] + N[e1])
  %n0p = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %e0_64
  %n1p = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %e1_64
  %n0 = load %struct.Vec3f, ptr %n0p, align 4
  %n1 = load %struct.Vec3f, ptr %n1p, align 4
  %n0x = extractvalue %struct.Vec3f %n0, 0
  %n0y = extractvalue %struct.Vec3f %n0, 1
  %n0z = extractvalue %struct.Vec3f %n0, 2
  %n1x = extractvalue %struct.Vec3f %n1, 0
  %n1y = extractvalue %struct.Vec3f %n1, 1
  %n1z = extractvalue %struct.Vec3f %n1, 2
  %snx = fadd float %n0x, %n1x
  %sny = fadd float %n0y, %n1y
  %snz = fadd float %n0z, %n1z
  %nlx2 = fmul float %snx, %snx
  %nlxy.mul = fmul float %sny, %sny
  %nlxy = fadd float %nlx2, %nlxy.mul
  %nl2.mul = fmul float %snz, %snz
  %nl2 = fadd float %nlxy, %nl2.mul
  %nl_pos = fcmp ogt float %nl2, 0.0
  br i1 %nl_pos, label %norm_n, label %st_n
norm_n:
  %disp.nl = call float @llvm.sqrt.f32(float %nl2)
  %unx = fdiv float %snx, %disp.nl
  %uny = fdiv float %sny, %disp.nl
  %unz = fdiv float %snz, %disp.nl
  br label %st_n
st_n:
  %fnx = phi float [ %snx, %k_step ], [ %unx, %norm_n ]
  %fny = phi float [ %sny, %k_step ], [ %uny, %norm_n ]
  %fnz = phi float [ %snz, %k_step ], [ %unz, %norm_n ]
  %mn0 = insertvalue %struct.Vec3f poison, float %fnx, 0
  %mn1 = insertvalue %struct.Vec3f %mn0, float %fny, 1
  %mn2 = insertvalue %struct.Vec3f %mn1, float %fnz, 2
  %nmp = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %vmid64
  store %struct.Vec3f %mn2, ptr %nmp, align 4

  ; UV[vmid] = 0.5 * (UV[e0] + UV[e1])
  %u0p = getelementptr inbounds %struct.Vec2f, ptr %UV, i64 %e0_64
  %u1p = getelementptr inbounds %struct.Vec2f, ptr %UV, i64 %e1_64
  %u0 = load %struct.Vec2f, ptr %u0p, align 4
  %u1 = load %struct.Vec2f, ptr %u1p, align 4
  %u0x = extractvalue %struct.Vec2f %u0, 0
  %u0y = extractvalue %struct.Vec2f %u0, 1
  %u1x = extractvalue %struct.Vec2f %u1, 0
  %u1y = extractvalue %struct.Vec2f %u1, 1
  %sux = fadd float %u0x, %u1x
  %suy = fadd float %u0y, %u1y
  %mux = fmul float %sux, 0.5
  %muy = fmul float %suy, 0.5
  %mu0 = insertvalue %struct.Vec2f poison, float %mux, 0
  %mu1 = insertvalue %struct.Vec2f %mu0, float %muy, 1
  %ump = getelementptr inbounds %struct.Vec2f, ptr %UV, i64 %vmid64
  store %struct.Vec2f %mu1, ptr %ump, align 4
  br label %k_next

k_next:
  %k1 = add nuw nsw i64 %k, 1
  br label %k_loop

ch_next:
  %ch1 = add nsw i64 %ch, 1
  br label %ch_loop
ret_v:
  ret void
}

; Step 4: Parallel emit child triangles (e0, vmid, e2) and (vmid, e1, e2) into next_tris
define internal void @bfs_emit_children_worker(i64 %cs, i64 %ce, i32 %tid, ptr readonly captures(none) %c) nounwind {
entry:
  %p0 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 0
  %p3 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 3
  %p5 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 5
  %p11 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 11
  %p13 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 13
  %p21 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 21
  %p22 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 22

  %ch_st = load ptr, ptr %p0, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %ht = load ptr, ptr %p11, align 8
  %split_slots = load ptr, ptr %p13, align 8
  %next_t = load ptr, ptr %p21, align 8
  %split_off = load ptr, ptr %p22, align 8
  br label %ch_loop

ch_loop:
  %ch = phi i64 [ %cs, %entry ], [ %ch1, %ch_next ]
  %ch_end = icmp sge i64 %ch, %ce
  br i1 %ch_end, label %ret_v, label %ch_chk
ch_chk:
  %cs_p = getelementptr inbounds i64, ptr %ch_split, i64 %ch
  %cs_v = load i64, ptr %cs_p, align 8
  %has_s = icmp ne i64 %cs_v, 0
  br i1 %has_s, label %ch_prep, label %ch_next
ch_prep:
  %chp1 = add nsw i64 %ch, 1
  %sp_s = getelementptr inbounds i64, ptr %ch_st, i64 %ch
  %sp_e = getelementptr inbounds i64, ptr %ch_st, i64 %chp1
  %s = load i64, ptr %sp_s, align 8
  %e = load i64, ptr %sp_e, align 8
  %so_p = getelementptr inbounds i64, ptr %split_off, i64 %ch
  %soff = load i64, ptr %so_p, align 8
  %dst0 = mul nuw nsw i64 %soff, 6
  br label %tri_loop
tri_loop:
  %i = phi i64 [ %s, %ch_prep ], [ %i1, %tri_next ]
  %dst = phi i64 [ %dst0, %ch_prep ], [ %dst_n, %tri_next ]
  %td = icmp sge i64 %i, %e
  br i1 %td, label %ch_next, label %tri_step
tri_step:
  %ssp = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %i
  %e0p = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 0
  %e0 = load i32, ptr %e0p, align 4
  %is_leaf = icmp slt i32 %e0, 0
  br i1 %is_leaf, label %tri_next, label %emit2
emit2:
  %e1p = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 1
  %e2p = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 2
  %e1 = load i32, ptr %e1p, align 4
  %e2 = load i32, ptr %e2p, align 4
  %slp = getelementptr inbounds i32, ptr %split_slots, i64 %i
  %sl32 = load i32, ptr %slp, align 4
  %sl64 = zext i32 %sl32 to i64
  %hvp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht, i64 %sl64, i32 1
  %vmid = load i32, ptr %hvp, align 4
  %d1 = add nuw nsw i64 %dst, 1
  %d2 = add nuw nsw i64 %dst, 2
  %d3 = add nuw nsw i64 %dst, 3
  %d4 = add nuw nsw i64 %dst, 4
  %d5 = add nuw nsw i64 %dst, 5
  %dp0 = getelementptr inbounds i32, ptr %next_t, i64 %dst
  %dp1 = getelementptr inbounds i32, ptr %next_t, i64 %d1
  %dp2 = getelementptr inbounds i32, ptr %next_t, i64 %d2
  %dp3 = getelementptr inbounds i32, ptr %next_t, i64 %d3
  %dp4 = getelementptr inbounds i32, ptr %next_t, i64 %d4
  %dp5 = getelementptr inbounds i32, ptr %next_t, i64 %d5
  store i32 %e0, ptr %dp0, align 4
  store i32 %vmid, ptr %dp1, align 4
  store i32 %e2, ptr %dp2, align 4
  store i32 %vmid, ptr %dp3, align 4
  store i32 %e1, ptr %dp4, align 4
  store i32 %e2, ptr %dp5, align 4
  %dst6 = add nuw nsw i64 %dst, 6
  br label %tri_next
tri_next:
  %dst_n = phi i64 [ %dst, %tri_step ], [ %dst6, %emit2 ]
  %i1 = add nsw i64 %i, 1
  br label %tri_loop
ch_next:
  %ch1 = add nsw i64 %ch, 1
  br label %ch_loop
ret_v:
  ret void
}

; Triangles within a breadth-first level retain recursive order. Replay the
; split flags before summing normals so leaves at mixed depths do as well.
; Depth is limited to 32 in both refinement paths.
define internal i64 @disp_emit_leaves(ptr %level, ptr %src, ptr %dst, i64 %out) nounwind {
entry:
  %flags = load ptr, ptr %level, align 8
  %np = getelementptr %struct.DispOrder, ptr %level, i64 0, i32 1
  %n = load i64, ptr %np, align 8
  %n1 = add i64 %n, 1
  store i64 %n1, ptr %np, align 8
  %flagp = getelementptr i8, ptr %flags, i64 %n
  %flag = load i8, ptr %flagp, align 1
  %split = icmp ne i8 %flag, 0
  br i1 %split, label %children, label %leaf

children:
  %child = getelementptr %struct.DispOrder, ptr %level, i64 1
  %left = call i64 @disp_emit_leaves(ptr %child, ptr %src, ptr %dst, i64 %out)
  %right = tail call i64 @disp_emit_leaves(ptr %child, ptr %src, ptr %dst, i64 %left)
  ret i64 %right

leaf:
  %fp = getelementptr %struct.DispOrder, ptr %level, i64 0, i32 2
  %f = load i64, ptr %fp, align 8
  %next = add i64 %f, 1
  store i64 %next, ptr %fp, align 8
  %sp = getelementptr [3 x i32], ptr %src, i64 %f
  %dp = getelementptr [3 x i32], ptr %dst, i64 %out
  %tri = load [3 x i32], ptr %sp, align 4
  store [3 x i32] %tri, ptr %dp, align 4
  %out1 = add i64 %out, 1
  ret i64 %out1
}

define internal void @disp_free_order(ptr %levels, ptr %ends) nounwind {
entry:
  call void @lml_free(ptr %ends)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %free ]
  %level = getelementptr %struct.DispOrder, ptr %levels, i64 %i
  %flags = load ptr, ptr %level, align 8
  %empty = icmp eq ptr %flags, null
  br i1 %empty, label %done, label %free
free:
  call void @lml_free(ptr %flags)
  %next = add i64 %i, 1
  %last = icmp eq i64 %next, 33
  br i1 %last, label %done, label %loop
done:
  ret void
}

; The optional face indices follow the vertex triples in one allocation.
; A DFS records the end of each original face's descendants. A BFS obtains
; those ranges during ordered emission. Skipped invalid roots have no leaves.
define internal ptr @disp_finish_order(ptr %mesh, ptr %levels, ptr %ends, ptr %src, i32 %nt) nounwind {
entry:
  %flags = load ptr, ptr %levels, align 8
  %bfs = icmp ne ptr %flags, null
  %mapped = icmp ne ptr %ends, null
  %nonempty = icmp sgt i32 %nt, 0
  br i1 %nonempty, label %check, label %unchanged

check:
  br i1 %mapped, label %alloc, label %scan
scan:
  %i = phi i64 [ 0, %check ], [ %next, %scan_next ]
  %offset_p = getelementptr %struct.DispOrder, ptr %levels, i64 %i, i32 2
  %offset = load i64, ptr %offset_p, align 8
  %mixed = icmp ne i64 %offset, 0
  br i1 %mixed, label %alloc, label %scan_next
scan_next:
  %next = add i64 %i, 1
  %last = icmp eq i64 %next, 33
  br i1 %last, label %unchanged, label %scan
unchanged:
  ret ptr %src

alloc:
  %count = zext i32 %nt to i64
  %stride = select i1 %mapped, i64 16, i64 12
  %bytes = mul i64 %count, %stride
  %ordered = call ptr @lml_alloc(i64 %bytes)
  %failed = icmp eq ptr %ordered, null
  br i1 %failed, label %oom, label %setup
oom:
  ret ptr null
setup:
  %nvp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %nv = load i32, ptr %nvp, align 4
  %roots = load i32, ptr %ntp, align 4
  %idx = load ptr, ptr %ip, align 8
  %face_ids = getelementptr [3 x i32], ptr %ordered, i64 %count
  br i1 %bfs, label %root, label %copy
copy:
  %nbytes = mul i64 %count, 12
  call void @llvm.memcpy.p0.p0.i64(ptr %ordered, ptr %src, i64 %nbytes, i1 false)
  br label %root

root:
  %r = phi i32 [ 0, %setup ], [ 0, %copy ], [ %r1, %advance ]
  %start = phi i64 [ 0, %setup ], [ 0, %copy ], [ %end, %advance ]
  br i1 %bfs, label %validate, label %linear
validate:
  %trp = getelementptr [3 x i32], ptr %idx, i32 %r
  %tri = load [3 x i32], ptr %trp, align 4
  %a = extractvalue [3 x i32] %tri, 0
  %b = extractvalue [3 x i32] %tri, 1
  %c = extractvalue [3 x i32] %tri, 2
  %va = icmp ult i32 %a, %nv
  %vb = icmp ult i32 %b, %nv
  %vc = icmp ult i32 %c, %nv
  %vab = and i1 %va, %vb
  %valid = and i1 %vab, %vc
  br i1 %valid, label %emit, label %range
emit:
  %out = call i64 @disp_emit_leaves(ptr %levels, ptr %src, ptr %ordered, i64 %start)
  br label %range
linear:
  %ep = getelementptr i32, ptr %ends, i32 %r
  %linear_end = load i32, ptr %ep, align 4
  %linear_end64 = zext i32 %linear_end to i64
  br label %range
range:
  %end = phi i64 [ %start, %validate ], [ %out, %emit ], [ %linear_end64, %linear ]
  %has_leaves = icmp ugt i64 %end, %start
  %write = and i1 %mapped, %has_leaves
  br i1 %write, label %map, label %advance
map:
  %id = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %r)
  br label %fill
fill:
  %j = phi i64 [ %start, %map ], [ %j1, %fill ]
  %idp = getelementptr i32, ptr %face_ids, i64 %j
  store i32 %id, ptr %idp, align 4
  %j1 = add i64 %j, 1
  %more = icmp ult i64 %j1, %end
  br i1 %more, label %fill, label %advance
advance:
  %r1 = add i32 %r, 1
  %again = icmp slt i32 %r1, %roots
  br i1 %again, label %root, label %done
done:
  call void @lml_free(ptr %src)
  ret ptr %ordered
}

; Level-synchronous parallel BFS refinement operating directly on DispState.
; Preserves old_I untouched for OOM rollback; frees all BFS scratch buffers before returning.
; Returns 1 on success (st->nt, st->I, st->nv, st->P/N/UV updated), 0 on OOM.
define internal i32 @disp_refine_bfs(ptr captures(none) %st, ptr %levels, ptr readonly captures(none) %old_I, i32 %orig_nv, i32 %orig_nt, ptr %ctm, float %max_dist) nounwind {
entry:
  %lctx = alloca %struct.BfsLevelCtx, align 8
  %chunk_start = alloca [257 x i64], align 16
  %chunk_done = alloca [256 x i64], align 16
  %chunk_split = alloca [256 x i64], align 16
  %done_off = alloca [256 x i64], align 16
  %split_off = alloca [256 x i64], align 16
  %new_vert_off = alloca [256 x i64], align 16
  %chunk_new_edges = alloca [256 x %struct.BfsNewEdgeVec], align 16

  %nthreads = call i32 @lml_parallel_num_threads()
  %nt64_0 = sext i32 %orig_nt to i64
  %ct_bytes0 = mul i64 %nt64_0, 12
  %cur_t0 = call ptr @lml_alloc(i64 %ct_bytes0)
  %ct0_null = icmp eq ptr %cur_t0, null
  br i1 %ct0_null, label %ret_fail0, label %seed_loop

ret_fail0:
  ret i32 0

seed_loop:
  %si = phi i64 [ 0, %entry ], [ %si1, %seed_next ]
  %sv_cnt = phi i64 [ 0, %entry ], [ %sv_cnt_n, %seed_next ]
  %sd = icmp sge i64 %si, %nt64_0
  br i1 %sd, label %seed_done, label %seed_step
seed_step:
  %s3 = mul nuw nsw i64 %si, 3
  %s3_1 = add nuw nsw i64 %s3, 1
  %s3_2 = add nuw nsw i64 %s3, 2
  %sp0 = getelementptr inbounds i32, ptr %old_I, i64 %s3
  %sp1 = getelementptr inbounds i32, ptr %old_I, i64 %s3_1
  %sp2 = getelementptr inbounds i32, ptr %old_I, i64 %s3_2
  %v0_s = load i32, ptr %sp0, align 4
  %v1_s = load i32, ptr %sp1, align 4
  %v2_s = load i32, ptr %sp2, align 4
  %ok0 = icmp ult i32 %v0_s, %orig_nv
  %ok1 = icmp ult i32 %v1_s, %orig_nv
  %ok2 = icmp ult i32 %v2_s, %orig_nv
  %ok01 = and i1 %ok0, %ok1
  %vok = and i1 %ok01, %ok2
  br i1 %vok, label %seed_put, label %seed_next
seed_put:
  %d3 = mul nuw nsw i64 %sv_cnt, 3
  %d3_1 = add nuw nsw i64 %d3, 1
  %d3_2 = add nuw nsw i64 %d3, 2
  %dp0 = getelementptr inbounds i32, ptr %cur_t0, i64 %d3
  %dp1 = getelementptr inbounds i32, ptr %cur_t0, i64 %d3_1
  %dp2 = getelementptr inbounds i32, ptr %cur_t0, i64 %d3_2
  store i32 %v0_s, ptr %dp0, align 4
  store i32 %v1_s, ptr %dp1, align 4
  store i32 %v2_s, ptr %dp2, align 4
  %sv_cnt1 = add nuw nsw i64 %sv_cnt, 1
  br label %seed_next
seed_next:
  %sv_cnt_n = phi i64 [ %sv_cnt, %seed_step ], [ %sv_cnt1, %seed_put ]
  %si1 = add nuw nsw i64 %si, 1
  br label %seed_loop

seed_done:
  ; Pre-populate constant fields of lctx
  %lc0 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 0
  %lc4 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 4
  %lc5 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 5
  %lc6 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 6
  %lc8 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 8
  %lc10 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 10
  %lc14 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 14
  %lc20 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 20
  %lc22 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 22
  store ptr %chunk_start, ptr %lc0, align 8
  store ptr %chunk_done, ptr %lc4, align 8
  store ptr %chunk_split, ptr %lc5, align 8
  store ptr %ctm, ptr %lc6, align 8
  store float %max_dist, ptr %lc8, align 4
  store ptr %done_off, ptr %lc10, align 8
  store ptr %chunk_new_edges, ptr %lc14, align 8
  store ptr %new_vert_off, ptr %lc20, align 8
  store ptr %split_off, ptr %lc22, align 8

  %sf0 = getelementptr %struct.DispState, ptr %st, i64 0, i32 0
  %sf1 = getelementptr %struct.DispState, ptr %st, i64 0, i32 1
  %sf2 = getelementptr %struct.DispState, ptr %st, i64 0, i32 2
  %sf3 = getelementptr %struct.DispState, ptr %st, i64 0, i32 3
  %sf5 = getelementptr %struct.DispState, ptr %st, i64 0, i32 5
  %sf6 = getelementptr %struct.DispState, ptr %st, i64 0, i32 6
  %sf8 = getelementptr %struct.DispState, ptr %st, i64 0, i32 8
  %sf9 = getelementptr %struct.DispState, ptr %st, i64 0, i32 9
  %sf10 = getelementptr %struct.DispState, ptr %st, i64 0, i32 10
  br label %level_loop

level_loop:
  %level = phi i32 [ 0, %seed_done ], [ %level_ser, %ser_swap ], [ %level_par, %par_swap ]
  %cur_t = phi ptr [ %cur_t0, %seed_done ], [ %sn_t, %ser_swap ], [ %nxt_t_par, %par_swap ]
  %cur_n = phi i64 [ %sv_cnt, %seed_done ], [ %nn_s, %ser_swap ], [ %nxt_n_par, %par_swap ]
  %cur_cap = phi i64 [ %nt64_0, %seed_done ], [ %sn_c, %ser_swap ], [ %nxt_cap_par, %par_swap ]
  %nxt_t = phi ptr [ null, %seed_done ], [ %cur_t, %ser_swap ], [ %cur_t, %par_swap ]
  %nxt_cap = phi i64 [ 0, %seed_done ], [ %cur_cap, %ser_swap ], [ %cur_cap, %par_swap ]
  %splits = phi ptr [ null, %seed_done ], [ %splits, %ser_swap ], [ %splits_cur, %par_swap ]
  %splits_cap = phi i64 [ 0, %seed_done ], [ %splits_cap, %ser_swap ], [ %splits_cap_cur, %par_swap ]
  %ss_buf = phi ptr [ null, %seed_done ], [ %ss_buf, %ser_swap ], [ %ss_cur, %par_swap ]
  %ss_cap = phi i64 [ 0, %seed_done ], [ %ss_cap, %ser_swap ], [ %ss_cap_cur, %par_swap ]

  %has_cur = icmp sgt i64 %cur_n, 0
  br i1 %has_cur, label %level_go, label %bfs_ok

level_go:
  %record = getelementptr %struct.DispOrder, ptr %levels, i32 %level
  %flags = call ptr @lml_alloc_zero(i64 %cur_n)
  %no_flags = icmp eq ptr %flags, null
  br i1 %no_flags, label %bfs_fail, label %save_level
save_level:
  store ptr %flags, ptr %record, align 8
  %prior = load i32, ptr %sf6, align 4
  %prior64 = zext i32 %prior to i64
  %first = getelementptr %struct.DispOrder, ptr %record, i64 0, i32 2
  store i64 %prior64, ptr %first, align 8
  %fstop = icmp sge i32 %level, 32
  %is_small = icmp slt i64 %cur_n, 4096
  br i1 %is_small, label %ser_level, label %par_level

; --- Serial ramp-up level for small frontiers (< 4096 tris, e.g., Carpet 2080 -> 4160 -> 8320) ---
ser_level:
  ; Pre-ensure room in next_t for worst case 2*cur_n children & out_I for worst case cur_n leaves
  %ser_need_nxt = shl i64 %cur_n, 1
  %ser_nxt_ok = icmp ule i64 %ser_need_nxt, %nxt_cap
  br i1 %ser_nxt_ok, label %ser_reserve_out, label %ser_grow_nxt
ser_grow_nxt:
  %sn_cap0 = shl i64 %nxt_cap, 1
  %sn_lt = icmp ult i64 %sn_cap0, %ser_need_nxt
  %sn_cap1 = select i1 %sn_lt, i64 %ser_need_nxt, i64 %sn_cap0
  %sn_sm = icmp ult i64 %sn_cap1, 4096
  %sn_cap = select i1 %sn_sm, i64 4096, i64 %sn_cap1
  %sn_bytes = mul i64 %sn_cap, 12
  %sn_ptr = call ptr @lml_realloc(ptr %nxt_t, i64 %sn_bytes)
  %sn_bad = icmp eq ptr %sn_ptr, null
  br i1 %sn_bad, label %bfs_fail, label %ser_reserve_out
ser_reserve_out:
  %sn_t = phi ptr [ %nxt_t, %ser_level ], [ %sn_ptr, %ser_grow_nxt ]
  %sn_c = phi i64 [ %nxt_cap, %ser_level ], [ %sn_cap, %ser_grow_nxt ]
  %nt_pre_s = load i32, ptr %sf6, align 4
  %nt_pre_s64 = zext i32 %nt_pre_s to i64
  %need_out_s = add i64 %nt_pre_s64, %cur_n
  %ro_ok = call i32 @bfs_reserve_tris(ptr %st, i64 %need_out_s)
  %ro_bad = icmp eq i32 %ro_ok, 0
  br i1 %ro_bad, label %bfs_fail_sn, label %ser_prep_emap
ser_prep_emap:
  %em_ok_s = call i32 @bfs_emap_ensure_cap(ptr %st, i64 %cur_n)
  %em_bad_s = icmp eq i32 %em_ok_s, 0
  br i1 %em_bad_s, label %bfs_fail_sn, label %ser_prep_v
ser_prep_v:
  %nv_pre_s = load i32, ptr %sf3, align 4
  %nv_pre_s64 = zext i32 %nv_pre_s to i64
  %need_v_s = add i64 %nv_pre_s64, %cur_n
  %rv_ok_s = call i32 @bfs_reserve_verts(ptr %st, i64 %need_v_s)
  %rv_bad_s = icmp eq i32 %rv_ok_s, 0
  br i1 %rv_bad_s, label %bfs_fail_sn, label %ser_loop_init
ser_loop_init:
  %P_ser = load ptr, ptr %sf0, align 8
  %N_ser = load ptr, ptr %sf1, align 8
  %U_ser = load ptr, ptr %sf2, align 8
  %I_ser = load ptr, ptr %sf5, align 8
  %ht_ser = load ptr, ptr %sf8, align 8
  %htc_ser = load i64, ptr %sf9, align 8
  %hmask_ser = sub i64 %htc_ser, 1
  %hcnt_ser0 = load i64, ptr %sf10, align 8
  br label %ser_loop

ser_loop:
  %ri = phi i64 [ 0, %ser_loop_init ], [ %ri1, %ser_next ]
  %nt_s = phi i64 [ %nt_pre_s64, %ser_loop_init ], [ %nt_s_n, %ser_next ]
  %nv_s = phi i64 [ %nv_pre_s64, %ser_loop_init ], [ %nv_s_n, %ser_next ]
  %hc_s = phi i64 [ %hcnt_ser0, %ser_loop_init ], [ %hc_s_n, %ser_next ]
  %nn_s = phi i64 [ 0, %ser_loop_init ], [ %nn_s_n, %ser_next ]
  %sd_r = icmp sge i64 %ri, %cur_n
  br i1 %sd_r, label %ser_swap, label %ser_step

ser_step:
  %r3 = mul nuw nsw i64 %ri, 3
  %r3_1 = add nuw nsw i64 %r3, 1
  %r3_2 = add nuw nsw i64 %r3, 2
  %rp0 = getelementptr inbounds i32, ptr %cur_t, i64 %r3
  %rp1 = getelementptr inbounds i32, ptr %cur_t, i64 %r3_1
  %rp2 = getelementptr inbounds i32, ptr %cur_t, i64 %r3_2
  %sv0 = load i32, ptr %rp0, align 4
  %sv1 = load i32, ptr %rp1, align 4
  %sv2 = load i32, ptr %rp2, align 4
  br i1 %fstop, label %ser_emit_leaf, label %ser_check_d

ser_check_d:
  %sv0_64 = zext i32 %sv0 to i64
  %sv1_64 = zext i32 %sv1 to i64
  %sv2_64 = zext i32 %sv2 to i64
  %spp0 = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %sv0_64
  %spp1 = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %sv1_64
  %spp2 = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %sv2_64
  %spt0 = load %struct.Vec3f, ptr %spp0, align 4
  %spt1 = load %struct.Vec3f, ptr %spp1, align 4
  %spt2 = load %struct.Vec3f, ptr %spp2, align 4
  %edge_index = call i32 @disp_split_index(ptr %ctm, %struct.Vec3f %spt0, %struct.Vec3f %spt1, %struct.Vec3f %spt2, float %max_dist)
  %sdo = icmp sge i32 %edge_index, 0
  br i1 %sdo, label %ser_split, label %ser_emit_leaf

ser_emit_leaf:
  %eo0 = mul nuw nsw i64 %nt_s, 3
  %eo1 = add nuw nsw i64 %eo0, 1
  %eo2 = add nuw nsw i64 %eo0, 2
  %ep0 = getelementptr inbounds i32, ptr %I_ser, i64 %eo0
  %ep1 = getelementptr inbounds i32, ptr %I_ser, i64 %eo1
  %ep2 = getelementptr inbounds i32, ptr %I_ser, i64 %eo2
  store i32 %sv0, ptr %ep0, align 4
  store i32 %sv1, ptr %ep1, align 4
  store i32 %sv2, ptr %ep2, align 4
  %nt_s1 = add nuw nsw i64 %nt_s, 1
  br label %ser_next

ser_split:
  %spick01 = icmp eq i32 %edge_index, 0
  %spick12 = icmp eq i32 %edge_index, 1
  %sva0 = select i1 %spick12, i32 %sv1, i32 %sv2
  %svb0 = select i1 %spick12, i32 %sv2, i32 %sv0
  %svc0 = select i1 %spick12, i32 %sv0, i32 %sv1
  %sa = select i1 %spick01, i32 %sv0, i32 %sva0
  %sb = select i1 %spick01, i32 %sv1, i32 %svb0
  %sc_v = select i1 %spick01, i32 %sv2, i32 %svc0

  %ssw = icmp sgt i32 %sa, %sb
  %sk0 = select i1 %ssw, i32 %sb, i32 %sa
  %sk1 = select i1 %ssw, i32 %sa, i32 %sb
  %sk0_64 = zext i32 %sk0 to i64
  %sk1_64 = zext i32 %sk1 to i64
  %sk_hi = shl nuw i64 %sk0_64, 32
  %skey = or i64 %sk_hi, %sk1_64
  %sh = call i64 @disp_mix64(i64 %skey)
  %ssl0 = and i64 %sh, %hmask_ser
  br label %ser_probe
ser_probe:
  %ssl = phi i64 [ %ssl0, %ser_split ], [ %ssl_n, %ser_probe_next ]
  %ssp_e = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht_ser, i64 %ssl
  %skp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ssp_e, i64 0, i32 0
  %sek = load i64, ptr %skp, align 8
  %shit = icmp eq i64 %sek, %skey
  br i1 %shit, label %ser_ht_hit, label %ser_ht_chk
ser_ht_chk:
  %semp = icmp eq i64 %sek, 0
  br i1 %semp, label %ser_ht_ins, label %ser_probe_next
ser_probe_next:
  %sslp1 = add i64 %ssl, 1
  %ssl_n = and i64 %sslp1, %hmask_ser
  br label %ser_probe
ser_ht_hit:
  %svp_h = getelementptr inbounds %struct.DispEdgeSlot, ptr %ssp_e, i64 0, i32 1
  %svmid_h = load i32, ptr %svp_h, align 4
  br label %ser_emit_ch
ser_ht_ins:
  %svmid_i = trunc i64 %nv_s to i32
  store i64 %skey, ptr %skp, align 8
  %svp_i = getelementptr inbounds %struct.DispEdgeSlot, ptr %ssp_e, i64 0, i32 1
  store i32 %svmid_i, ptr %svp_i, align 4
  ; Interpolate midpoint P, N, UV into index nv_s
  %sp0p = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %sk0_64
  %sp1p = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %sk1_64
  %mp_a = load %struct.Vec3f, ptr %sp0p, align 4
  %mp_b = load %struct.Vec3f, ptr %sp1p, align 4
  %max0 = extractvalue %struct.Vec3f %mp_a, 0
  %may0 = extractvalue %struct.Vec3f %mp_a, 1
  %maz0 = extractvalue %struct.Vec3f %mp_a, 2
  %mbx0 = extractvalue %struct.Vec3f %mp_b, 0
  %mby0 = extractvalue %struct.Vec3f %mp_b, 1
  %mbz0 = extractvalue %struct.Vec3f %mp_b, 2
  %mspx = fadd float %max0, %mbx0
  %mspy = fadd float %may0, %mby0
  %mspz = fadd float %maz0, %mbz0
  %mmpx = fmul float %mspx, 0.5
  %mmpy = fmul float %mspy, 0.5
  %mmpz = fmul float %mspz, 0.5
  %mpr0 = insertvalue %struct.Vec3f poison, float %mmpx, 0
  %mpr1 = insertvalue %struct.Vec3f %mpr0, float %mmpy, 1
  %mpr2 = insertvalue %struct.Vec3f %mpr1, float %mmpz, 2
  %spmp = getelementptr inbounds %struct.Vec3f, ptr %P_ser, i64 %nv_s
  store %struct.Vec3f %mpr2, ptr %spmp, align 4

  %sn0p = getelementptr inbounds %struct.Vec3f, ptr %N_ser, i64 %sk0_64
  %sn1p = getelementptr inbounds %struct.Vec3f, ptr %N_ser, i64 %sk1_64
  %mn_a = load %struct.Vec3f, ptr %sn0p, align 4
  %mn_b = load %struct.Vec3f, ptr %sn1p, align 4
  %nax0 = extractvalue %struct.Vec3f %mn_a, 0
  %nay0 = extractvalue %struct.Vec3f %mn_a, 1
  %naz0 = extractvalue %struct.Vec3f %mn_a, 2
  %nbx0 = extractvalue %struct.Vec3f %mn_b, 0
  %nby0 = extractvalue %struct.Vec3f %mn_b, 1
  %nbz0 = extractvalue %struct.Vec3f %mn_b, 2
  %nsnx = fadd float %nax0, %nbx0
  %nsny = fadd float %nay0, %nby0
  %nsnz = fadd float %naz0, %nbz0
  %nnlx2 = fmul float %nsnx, %nsnx
  %nnlxy.mul = fmul float %nsny, %nsny
  %nnlxy = fadd float %nnlx2, %nnlxy.mul
  %nnl2.mul = fmul float %nsnz, %nsnz
  %nnl2 = fadd float %nnlxy, %nnl2.mul
  %nnl_pos = fcmp ogt float %nnl2, 0.0
  br i1 %nnl_pos, label %ser_norm_n, label %ser_st_n
ser_norm_n:
  %disp.nlen = call float @llvm.sqrt.f32(float %nnl2)
  %nunx = fdiv float %nsnx, %disp.nlen
  %nuny = fdiv float %nsny, %disp.nlen
  %nunz = fdiv float %nsnz, %disp.nlen
  br label %ser_st_n
ser_st_n:
  %nfnx = phi float [ %nsnx, %ser_ht_ins ], [ %nunx, %ser_norm_n ]
  %nfny = phi float [ %nsny, %ser_ht_ins ], [ %nuny, %ser_norm_n ]
  %nfnz = phi float [ %nsnz, %ser_ht_ins ], [ %nunz, %ser_norm_n ]
  %mnr0 = insertvalue %struct.Vec3f poison, float %nfnx, 0
  %mnr1 = insertvalue %struct.Vec3f %mnr0, float %nfny, 1
  %mnr2 = insertvalue %struct.Vec3f %mnr1, float %nfnz, 2
  %snmp = getelementptr inbounds %struct.Vec3f, ptr %N_ser, i64 %nv_s
  store %struct.Vec3f %mnr2, ptr %snmp, align 4

  %su0p = getelementptr inbounds %struct.Vec2f, ptr %U_ser, i64 %sk0_64
  %su1p = getelementptr inbounds %struct.Vec2f, ptr %U_ser, i64 %sk1_64
  %mu_a = load %struct.Vec2f, ptr %su0p, align 4
  %mu_b = load %struct.Vec2f, ptr %su1p, align 4
  %uax0 = extractvalue %struct.Vec2f %mu_a, 0
  %uay0 = extractvalue %struct.Vec2f %mu_a, 1
  %ubx0 = extractvalue %struct.Vec2f %mu_b, 0
  %uby0 = extractvalue %struct.Vec2f %mu_b, 1
  %usx = fadd float %uax0, %ubx0
  %usy = fadd float %uay0, %uby0
  %umx = fmul float %usx, 0.5
  %umy = fmul float %usy, 0.5
  %mur0 = insertvalue %struct.Vec2f poison, float %umx, 0
  %mur1 = insertvalue %struct.Vec2f %mur0, float %umy, 1
  %sump = getelementptr inbounds %struct.Vec2f, ptr %U_ser, i64 %nv_s
  store %struct.Vec2f %mur1, ptr %sump, align 4
  %nv_s1 = add nuw nsw i64 %nv_s, 1
  %hc_s1 = add nuw nsw i64 %hc_s, 1
  br label %ser_emit_ch

ser_emit_ch:
  %svmid = phi i32 [ %svmid_h, %ser_ht_hit ], [ %svmid_i, %ser_st_n ]
  %nv_sc = phi i64 [ %nv_s, %ser_ht_hit ], [ %nv_s1, %ser_st_n ]
  %hc_sc = phi i64 [ %hc_s, %ser_ht_hit ], [ %hc_s1, %ser_st_n ]
  %flag = getelementptr i8, ptr %flags, i64 %ri
  store i8 1, ptr %flag, align 1
  %nc0 = mul nuw nsw i64 %nn_s, 3
  %nc1 = add nuw nsw i64 %nc0, 1
  %nc2 = add nuw nsw i64 %nc0, 2
  %nc3 = add nuw nsw i64 %nc0, 3
  %nc4 = add nuw nsw i64 %nc0, 4
  %nc5 = add nuw nsw i64 %nc0, 5
  %cp0 = getelementptr inbounds i32, ptr %sn_t, i64 %nc0
  %cp1 = getelementptr inbounds i32, ptr %sn_t, i64 %nc1
  %cp2 = getelementptr inbounds i32, ptr %sn_t, i64 %nc2
  %cp3 = getelementptr inbounds i32, ptr %sn_t, i64 %nc3
  %cp4 = getelementptr inbounds i32, ptr %sn_t, i64 %nc4
  %cp5 = getelementptr inbounds i32, ptr %sn_t, i64 %nc5
  store i32 %sa, ptr %cp0, align 4
  store i32 %svmid, ptr %cp1, align 4
  store i32 %sc_v, ptr %cp2, align 4
  store i32 %svmid, ptr %cp3, align 4
  store i32 %sb, ptr %cp4, align 4
  store i32 %sc_v, ptr %cp5, align 4
  %nn_s2 = add nuw nsw i64 %nn_s, 2
  br label %ser_next

ser_next:
  %nt_s_n = phi i64 [ %nt_s1, %ser_emit_leaf ], [ %nt_s, %ser_emit_ch ]
  %nv_s_n = phi i64 [ %nv_s, %ser_emit_leaf ], [ %nv_sc, %ser_emit_ch ]
  %hc_s_n = phi i64 [ %hc_s, %ser_emit_leaf ], [ %hc_sc, %ser_emit_ch ]
  %nn_s_n = phi i64 [ %nn_s, %ser_emit_leaf ], [ %nn_s2, %ser_emit_ch ]
  %ri1 = add nuw nsw i64 %ri, 1
  br label %ser_loop

ser_swap:
  %nt_s32 = trunc i64 %nt_s to i32
  %nv_s32 = trunc i64 %nv_s to i32
  store i32 %nt_s32, ptr %sf6, align 4
  store i32 %nv_s32, ptr %sf3, align 4
  store i64 %hc_s, ptr %sf10, align 8
  %level_ser = add nsw i32 %level, 1
  br label %level_loop

; --- Parallel BFS level step (n_cur >= 4096) ---
par_level:
  %nt4_32 = shl i32 %nthreads, 2
  %nt4 = sext i32 %nt4_32 to i64
  %nc_sz = lshr i64 %cur_n, 12
  %use_sz = icmp ugt i64 %nc_sz, %nt4
  %nc0_p = select i1 %use_sz, i64 %nc_sz, i64 %nt4
  %nc_lo = icmp slt i64 %nc0_p, 1
  %nc1_p = select i1 %nc_lo, i64 1, i64 %nc0_p
  %nc_hi = icmp sgt i64 %nc1_p, 256
  %n_chunks = select i1 %nc_hi, i64 256, i64 %nc1_p

  ; Zero chunk_new_edges[0..n_chunks-1]
  %cne_bytes = mul nuw nsw i64 %n_chunks, 24
  call void @llvm.memset.p0.i64(ptr %chunk_new_edges, i8 0, i64 %cne_bytes, i1 false)

  ; Compute chunk_start[0..n_chunks]
  br label %cs_loop
cs_loop:
  %csi = phi i64 [ 0, %par_level ], [ %csi1, %cs_loop ]
  %num_cs = mul i64 %cur_n, %csi
  %off_cs = udiv i64 %num_cs, %n_chunks
  %csp = getelementptr inbounds [257 x i64], ptr %chunk_start, i64 0, i64 %csi
  store i64 %off_cs, ptr %csp, align 8
  %csi1 = add nuw nsw i64 %csi, 1
  %cs_more = icmp sle i64 %csi1, %n_chunks
  br i1 %cs_more, label %cs_loop, label %ensure_splits

ensure_splits:
  %sp_ok = icmp ule i64 %cur_n, %splits_cap
  br i1 %sp_ok, label %step1_classify, label %grow_splits
grow_splits:
  %sp_bytes = mul i64 %cur_n, 12
  %sp_new = call ptr @lml_realloc(ptr %splits, i64 %sp_bytes)
  %sp_bad = icmp eq ptr %sp_new, null
  br i1 %sp_bad, label %bfs_fail, label %step1_classify

step1_classify:
  %splits_cur = phi ptr [ %splits, %ensure_splits ], [ %sp_new, %grow_splits ]
  %splits_cap_cur = phi i64 [ %splits_cap, %ensure_splits ], [ %cur_n, %grow_splits ]
  %P_lvl = load ptr, ptr %sf0, align 8
  %lc1 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 1
  %lc2 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 2
  %lc23 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 23
  store ptr %flags, ptr %lc23, align 8
  %lc3 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 3
  %lc7 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 7
  store ptr %cur_t, ptr %lc1, align 8
  store ptr %P_lvl, ptr %lc2, align 8
  store ptr %splits_cur, ptr %lc3, align 8
  %fs_i32 = zext i1 %fstop to i32
  store i32 %fs_i32, ptr %lc7, align 4
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_classify_worker, ptr %lctx)

  ; Prefix sums of chunk_done and chunk_split
  br label %pfx1_loop
pfx1_loop:
  %p1i = phi i64 [ 0, %step1_classify ], [ %p1i1, %pfx1_loop ]
  %tot_done = phi i64 [ 0, %step1_classify ], [ %td_n, %pfx1_loop ]
  %tot_split = phi i64 [ 0, %step1_classify ], [ %ts_n, %pfx1_loop ]
  %do_p1 = getelementptr inbounds [256 x i64], ptr %done_off, i64 0, i64 %p1i
  %so_p1 = getelementptr inbounds [256 x i64], ptr %split_off, i64 0, i64 %p1i
  store i64 %tot_done, ptr %do_p1, align 8
  store i64 %tot_split, ptr %so_p1, align 8
  %cd_p1 = getelementptr inbounds [256 x i64], ptr %chunk_done, i64 0, i64 %p1i
  %cs_p1 = getelementptr inbounds [256 x i64], ptr %chunk_split, i64 0, i64 %p1i
  %cd_v1 = load i64, ptr %cd_p1, align 8
  %cs_v1 = load i64, ptr %cs_p1, align 8
  %td_n = add i64 %tot_done, %cd_v1
  %ts_n = add i64 %tot_split, %cs_v1
  %p1i1 = add nuw nsw i64 %p1i, 1
  %p1_more = icmp slt i64 %p1i1, %n_chunks
  br i1 %p1_more, label %pfx1_loop, label %step2_chk

step2_chk:
  %has_done_t = icmp ugt i64 %td_n, 0
  br i1 %has_done_t, label %step2_emit, label %step3_chk

step2_emit:
  %nt_pre_p = load i32, ptr %sf6, align 4
  %nt_pre_p64 = zext i32 %nt_pre_p to i64
  %nt_after_p = add i64 %nt_pre_p64, %td_n
  %rt_ok_p = call i32 @bfs_reserve_tris(ptr %st, i64 %nt_after_p)
  %rt_bad_p = icmp eq i32 %rt_ok_p, 0
  br i1 %rt_bad_p, label %bfs_fail_sp, label %step2_run
step2_run:
  %nt_after_32 = trunc i64 %nt_after_p to i32
  store i32 %nt_after_32, ptr %sf6, align 4
  %out_I_p = load ptr, ptr %sf5, align 8
  %base_out_i32 = mul i64 %nt_pre_p64, 3
  %out_dst_p = getelementptr inbounds i32, ptr %out_I_p, i64 %base_out_i32
  %lc9 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 9
  store ptr %out_dst_p, ptr %lc9, align 8
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_emit_done_worker, ptr %lctx)
  br label %step3_chk

step3_chk:
  %has_split_t = icmp ugt i64 %ts_n, 0
  br i1 %has_split_t, label %step3a_prep, label %bfs_ok_sp

step3a_prep:
  %em_ok_p = call i32 @bfs_emap_ensure_cap(ptr %st, i64 %ts_n)
  %em_bad_p = icmp eq i32 %em_ok_p, 0
  br i1 %em_bad_p, label %bfs_fail_sp, label %ensure_ss
ensure_ss:
  %ss_ok = icmp ule i64 %cur_n, %ss_cap
  br i1 %ss_ok, label %step3a_run, label %grow_ss
grow_ss:
  %ss_bytes = shl i64 %cur_n, 2 ; 4 bytes (u32 slot_idx) per triangle!
  %ss_new = call ptr @lml_realloc(ptr %ss_buf, i64 %ss_bytes)
  %ss_bad = icmp eq ptr %ss_new, null
  br i1 %ss_bad, label %bfs_fail_sp, label %step3a_run

step3a_run:
  %ss_cur = phi ptr [ %ss_buf, %ensure_ss ], [ %ss_new, %grow_ss ]
  %ss_cap_cur = phi i64 [ %ss_cap, %ensure_ss ], [ %cur_n, %grow_ss ]
  %ht_p = load ptr, ptr %sf8, align 8
  %htc_p = load i64, ptr %sf9, align 8
  %ht_mask_p = sub i64 %htc_p, 1
  %lc11 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 11
  %lc12 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 12
  %lc13 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 13
  %lc15 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 15
  store ptr %ht_p, ptr %lc11, align 8
  store i64 %ht_mask_p, ptr %lc12, align 8
  store ptr %ss_cur, ptr %lc13, align 8
  store i32 0, ptr %lc15, align 4
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_claim_worker, ptr %lctx)

  %claim_oom = load i32, ptr %lc15, align 4
  %claim_bad = icmp ne i32 %claim_oom, 0
  br i1 %claim_bad, label %free_cne_fail, label %step3b_pfx

step3b_pfx:
  br label %pfx2_loop
pfx2_loop:
  %p2i = phi i64 [ 0, %step3b_pfx ], [ %p2i1, %pfx2_loop ]
  %tot_nv = phi i64 [ 0, %step3b_pfx ], [ %tnv_n, %pfx2_loop ]
  %nvo_p2 = getelementptr inbounds [256 x i64], ptr %new_vert_off, i64 0, i64 %p2i
  store i64 %tot_nv, ptr %nvo_p2, align 8
  %cne_lp = getelementptr inbounds [256 x %struct.BfsNewEdgeVec], ptr %chunk_new_edges, i64 0, i64 %p2i, i32 1
  %cne_l = load i64, ptr %cne_lp, align 8
  %tnv_n = add i64 %tot_nv, %cne_l
  %p2i1 = add nuw nsw i64 %p2i, 1
  %p2_more = icmp slt i64 %p2i1, %n_chunks
  br i1 %p2_more, label %pfx2_loop, label %step3b_alloc

step3b_alloc:
  %old_hcnt = load i64, ptr %sf10, align 8
  %new_hcnt = add i64 %old_hcnt, %tnv_n
  store i64 %new_hcnt, ptr %sf10, align 8
  %base_v32 = load i32, ptr %sf3, align 4
  %base_v64 = zext i32 %base_v32 to i64
  %need_v_p = add i64 %base_v64, %tnv_n
  %rv_ok_p = call i32 @bfs_reserve_verts(ptr %st, i64 %need_v_p)
  %rv_bad_p = icmp eq i32 %rv_ok_p, 0
  br i1 %rv_bad_p, label %free_cne_fail, label %step3b_run

step3b_run:
  %need_v32 = trunc i64 %need_v_p to i32
  store i32 %need_v32, ptr %sf3, align 4
  %has_nv = icmp ugt i64 %tnv_n, 0
  br i1 %has_nv, label %step3b_par, label %free_cne_ok

step3b_par:
  %P_m = load ptr, ptr %sf0, align 8
  %N_m = load ptr, ptr %sf1, align 8
  %U_m = load ptr, ptr %sf2, align 8
  %lc16 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 16
  %lc17 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 17
  %lc18 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 18
  %lc19 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 19
  store ptr %P_m, ptr %lc16, align 8
  store ptr %N_m, ptr %lc17, align 8
  store ptr %U_m, ptr %lc18, align 8
  store i64 %base_v64, ptr %lc19, align 8
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_midpoint_worker, ptr %lctx)
  br label %free_cne_ok

free_cne_ok:
  br label %fco_loop
fco_loop:
  %fci = phi i64 [ 0, %free_cne_ok ], [ %fci1, %fco_loop ]
  %fcdp = getelementptr inbounds [256 x %struct.BfsNewEdgeVec], ptr %chunk_new_edges, i64 0, i64 %fci, i32 0
  %fcd = load ptr, ptr %fcdp, align 8
  call void @lml_free(ptr %fcd)
  %fci1 = add nuw nsw i64 %fci, 1
  %fc_more = icmp slt i64 %fci1, %n_chunks
  br i1 %fc_more, label %fco_loop, label %step4_prep

step4_prep:
  %nxt_n_par = shl i64 %ts_n, 1
  %nt_ok_p = icmp ule i64 %nxt_n_par, %nxt_cap
  br i1 %nt_ok_p, label %step4_run, label %grow_nxt_par
grow_nxt_par:
  %pn_bytes = mul i64 %nxt_n_par, 12
  %pn_ptr = call ptr @lml_realloc(ptr %nxt_t, i64 %pn_bytes)
  %pn_bad = icmp eq ptr %pn_ptr, null
  br i1 %pn_bad, label %bfs_fail_ss, label %step4_run

step4_run:
  %nxt_t_par = phi ptr [ %nxt_t, %step4_prep ], [ %pn_ptr, %grow_nxt_par ]
  %nxt_cap_par = phi i64 [ %nxt_cap, %step4_prep ], [ %nxt_n_par, %grow_nxt_par ]
  %lc21 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 21
  store ptr %nxt_t_par, ptr %lc21, align 8
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_emit_children_worker, ptr %lctx)
  br label %par_swap

par_swap:
  %level_par = add nsw i32 %level, 1
  br label %level_loop

free_cne_fail:
  br label %fcf_loop
fcf_loop:
  %ffi = phi i64 [ 0, %free_cne_fail ], [ %ffi1, %fcf_loop ]
  %ffdp = getelementptr inbounds [256 x %struct.BfsNewEdgeVec], ptr %chunk_new_edges, i64 0, i64 %ffi, i32 0
  %ffd = load ptr, ptr %ffdp, align 8
  call void @lml_free(ptr %ffd)
  %ffi1 = add nuw nsw i64 %ffi, 1
  %ff_more = icmp slt i64 %ffi1, %n_chunks
  br i1 %ff_more, label %fcf_loop, label %bfs_fail_ss

bfs_ok_sp:
  call void @lml_free(ptr %splits_cur)
  call void @lml_free(ptr %ss_buf)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %nxt_t)
  ret i32 1

bfs_ok:
  call void @lml_free(ptr %splits)
  call void @lml_free(ptr %ss_buf)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %nxt_t)
  ret i32 1

bfs_fail_sn:
  call void @lml_free(ptr %splits)
  call void @lml_free(ptr %ss_buf)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %sn_t)
  ret i32 0

bfs_fail_sp:
  call void @lml_free(ptr %splits_cur)
  call void @lml_free(ptr %ss_buf)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %nxt_t)
  ret i32 0

bfs_fail_ss:
  call void @lml_free(ptr %splits_cur)
  call void @lml_free(ptr %ss_cur)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %nxt_t)
  ret i32 0

bfs_fail:
  call void @lml_free(ptr %splits)
  call void @lml_free(ptr %ss_buf)
  call void @lml_free(ptr %cur_t)
  call void @lml_free(ptr %nxt_t)
  ret i32 0
}

; Look up split midpoint vertex for edge (a, b), or create and interpolate P/N/UV if new.
; Returns vmid (>= 1) on success, or -1 on OOM.
define internal i32 @disp_get_or_split_edge(ptr captures(none) %st, i32 %a, i32 %b) nounwind alwaysinline {
entry:
  %sw = icmp sgt i32 %a, %b
  %v0 = select i1 %sw, i32 %b, i32 %a
  %v1 = select i1 %sw, i32 %a, i32 %b
  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %k_hi = shl nuw i64 %v0_64, 32
  %key = or i64 %k_hi, %v1_64
  %h = call i64 @disp_mix64(i64 %key)

  %hp_p = getelementptr inbounds %struct.DispState, ptr %st, i64 0, i32 8
  %cp_p = getelementptr inbounds %struct.DispState, ptr %st, i64 0, i32 9
  %cnt_p = getelementptr inbounds %struct.DispState, ptr %st, i64 0, i32 10
  %ht = load ptr, ptr %hp_p, align 8
  %ht_cap = load i64, ptr %cp_p, align 8
  %mask = sub i64 %ht_cap, 1
  %sl0 = and i64 %h, %mask
  br label %probe

probe:
  %sl = phi i64 [ %sl0, %entry ], [ %sl_n, %probe_next ]
  %sp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht, i64 %sl
  %vp = getelementptr inbounds %struct.DispEdgeSlot, ptr %sp, i64 0, i32 1
  %val = load i32, ptr %vp, align 4
  %is_emp = icmp eq i32 %val, 0
  br i1 %is_emp, label %not_found, label %chk_key

chk_key:
  %kp = getelementptr inbounds %struct.DispEdgeSlot, ptr %sp, i64 0, i32 0
  %ek = load i64, ptr %kp, align 8
  %hit = icmp eq i64 %ek, %key
  br i1 %hit, label %ret_hit, label %probe_next

ret_hit:
  ret i32 %val

probe_next:
  %slp1 = add i64 %sl, 1
  %sl_n = and i64 %slp1, %mask
  br label %probe

not_found:
  ; Rehash if load factor >= 11/16 (0.6875)
  %ht_cnt = load i64, ptr %cnt_p, align 8
  %lhs = shl i64 %ht_cnt, 4
  %rhs = mul i64 %ht_cap, 11
  %need_rh0 = icmp uge i64 %lhs, %rhs
  %need_rh = call i1 @llvm.expect.i1(i1 %need_rh0, i1 false)
  br i1 %need_rh, label %do_rehash, label %chk_vcap

do_rehash:
  %rok = call i32 @disp_ht_rehash(ptr %st)
  %r_bad = icmp eq i32 %rok, 0
  br i1 %r_bad, label %ret_oom, label %reprobe_init

reprobe_init:
  %ht2 = load ptr, ptr %hp_p, align 8
  %ht_cap2 = load i64, ptr %cp_p, align 8
  %mask2 = sub i64 %ht_cap2, 1
  %rsl0 = and i64 %h, %mask2
  br label %reprobe

reprobe:
  %rsl = phi i64 [ %rsl0, %reprobe_init ], [ %rsl_n, %reprobe_next ]
  %rsp = getelementptr inbounds %struct.DispEdgeSlot, ptr %ht2, i64 %rsl
  %rvp = getelementptr inbounds %struct.DispEdgeSlot, ptr %rsp, i64 0, i32 1
  %rval = load i32, ptr %rvp, align 4
  %remp = icmp eq i32 %rval, 0
  br i1 %remp, label %chk_vcap, label %reprobe_next

reprobe_next:
  %rslp1 = add i64 %rsl, 1
  %rsl_n = and i64 %rslp1, %mask2
  br label %reprobe

chk_vcap:
  %ins_ht = phi ptr [ %ht, %not_found ], [ %ht2, %reprobe ]
  %ins_sl = phi i64 [ %sl, %not_found ], [ %rsl, %reprobe ]

  %nv_p = getelementptr inbounds %struct.DispState, ptr %st, i64 0, i32 3
  %vc_p = getelementptr inbounds %struct.DispState, ptr %st, i64 0, i32 4
  %nv = load i32, ptr %nv_p, align 4
  %vcap = load i32, ptr %vc_p, align 4
  %need_gv0 = icmp sge i32 %nv, %vcap
  %need_gv = call i1 @llvm.expect.i1(i1 %need_gv0, i1 false)
  br i1 %need_gv, label %do_grow_v, label %create_mid

do_grow_v:
  %gok = call i32 @disp_grow_verts(ptr %st)
  %g_bad = icmp eq i32 %gok, 0
  br i1 %g_bad, label %ret_oom, label %create_mid

create_mid:
  %Pp = getelementptr %struct.DispState, ptr %st, i64 0, i32 0
  %Np = getelementptr %struct.DispState, ptr %st, i64 0, i32 1
  %Up = getelementptr %struct.DispState, ptr %st, i64 0, i32 2
  %P = load ptr, ptr %Pp, align 8
  %N = load ptr, ptr %Np, align 8
  %UV = load ptr, ptr %Up, align 8

  %vmid64 = sext i32 %nv to i64

  ; Interpolate P = (P[v0] + P[v1]) * 0.5
  %p0p = getelementptr %struct.Vec3f, ptr %P, i64 %v0_64
  %p1p = getelementptr %struct.Vec3f, ptr %P, i64 %v1_64
  %p0 = load %struct.Vec3f, ptr %p0p, align 4
  %p1 = load %struct.Vec3f, ptr %p1p, align 4
  %p0x = extractvalue %struct.Vec3f %p0, 0
  %p0y = extractvalue %struct.Vec3f %p0, 1
  %p0z = extractvalue %struct.Vec3f %p0, 2
  %p1x = extractvalue %struct.Vec3f %p1, 0
  %p1y = extractvalue %struct.Vec3f %p1, 1
  %p1z = extractvalue %struct.Vec3f %p1, 2
  %spx = fadd float %p0x, %p1x
  %spy = fadd float %p0y, %p1y
  %spz = fadd float %p0z, %p1z
  %mpx = fmul float %spx, 0.5
  %mpy = fmul float %spy, 0.5
  %mpz = fmul float %spz, 0.5
  %mp0 = insertvalue %struct.Vec3f poison, float %mpx, 0
  %mp1 = insertvalue %struct.Vec3f %mp0, float %mpy, 1
  %mp2 = insertvalue %struct.Vec3f %mp1, float %mpz, 2
  %pmp = getelementptr %struct.Vec3f, ptr %P, i64 %vmid64
  store %struct.Vec3f %mp2, ptr %pmp, align 4

  ; Interpolate N = Normalize(N[v0] + N[v1]) when LengthSquared > 0 (exact pbrt-v4)
  %n0p = getelementptr %struct.Vec3f, ptr %N, i64 %v0_64
  %n1p = getelementptr %struct.Vec3f, ptr %N, i64 %v1_64
  %n0 = load %struct.Vec3f, ptr %n0p, align 4
  %n1 = load %struct.Vec3f, ptr %n1p, align 4
  %n0x = extractvalue %struct.Vec3f %n0, 0
  %n0y = extractvalue %struct.Vec3f %n0, 1
  %n0z = extractvalue %struct.Vec3f %n0, 2
  %n1x = extractvalue %struct.Vec3f %n1, 0
  %n1y = extractvalue %struct.Vec3f %n1, 1
  %n1z = extractvalue %struct.Vec3f %n1, 2
  %snx = fadd float %n0x, %n1x
  %sny = fadd float %n0y, %n1y
  %snz = fadd float %n0z, %n1z
  %nlx2 = fmul float %snx, %snx
  %nlxy.mul = fmul float %sny, %sny
  %nlxy = fadd float %nlx2, %nlxy.mul
  %nl2.mul = fmul float %snz, %snz
  %nl2 = fadd float %nlxy, %nl2.mul
  %nl_pos = fcmp ogt float %nl2, 0.0
  br i1 %nl_pos, label %norm_n, label %st_n

norm_n:
  %disp.nl = call float @llvm.sqrt.f32(float %nl2)
  %unx = fdiv float %snx, %disp.nl
  %uny = fdiv float %sny, %disp.nl
  %unz = fdiv float %snz, %disp.nl
  br label %st_n

st_n:
  %fnx = phi float [ %snx, %create_mid ], [ %unx, %norm_n ]
  %fny = phi float [ %sny, %create_mid ], [ %uny, %norm_n ]
  %fnz = phi float [ %snz, %create_mid ], [ %unz, %norm_n ]
  %mn0 = insertvalue %struct.Vec3f poison, float %fnx, 0
  %mn1 = insertvalue %struct.Vec3f %mn0, float %fny, 1
  %mn2 = insertvalue %struct.Vec3f %mn1, float %fnz, 2
  %nmp = getelementptr %struct.Vec3f, ptr %N, i64 %vmid64
  store %struct.Vec3f %mn2, ptr %nmp, align 4

  ; Interpolate UV = (UV[v0] + UV[v1]) * 0.5
  %u0p = getelementptr %struct.Vec2f, ptr %UV, i64 %v0_64
  %u1p = getelementptr %struct.Vec2f, ptr %UV, i64 %v1_64
  %u0 = load %struct.Vec2f, ptr %u0p, align 4
  %u1 = load %struct.Vec2f, ptr %u1p, align 4
  %u0x = extractvalue %struct.Vec2f %u0, 0
  %u0y = extractvalue %struct.Vec2f %u0, 1
  %u1x = extractvalue %struct.Vec2f %u1, 0
  %u1y = extractvalue %struct.Vec2f %u1, 1
  %sux = fadd float %u0x, %u1x
  %suy = fadd float %u0y, %u1y
  %mux = fmul float %sux, 0.5
  %muy = fmul float %suy, 0.5
  %mu0 = insertvalue %struct.Vec2f poison, float %mux, 0
  %mu1 = insertvalue %struct.Vec2f %mu0, float %muy, 1
  %ump = getelementptr %struct.Vec2f, ptr %UV, i64 %vmid64
  store %struct.Vec2f %mu1, ptr %ump, align 4

  %nv1 = add i32 %nv, 1
  store i32 %nv1, ptr %nv_p, align 4

  ; Insert into packed 16-byte edge-split hash map (single cache line!)
  %dsp = getelementptr %struct.DispEdgeSlot, ptr %ins_ht, i64 %ins_sl
  %dkp = getelementptr %struct.DispEdgeSlot, ptr %dsp, i64 0, i32 0
  %dvp = getelementptr %struct.DispEdgeSlot, ptr %dsp, i64 0, i32 1
  store i64 %key, ptr %dkp, align 8
  store i32 %nv, ptr %dvp, align 4
  %cnt1 = add i64 %ht_cnt, 1
  store i64 %cnt1, ptr %cnt_p, align 8
  ret i32 %nv

ret_oom:
  ret i32 -1
}

; v4 compares distances between transformed endpoints, including translation
; and the homogeneous divide. Transform each vertex once per triangle.
define internal %struct.Vec3f @disp_metric_point(ptr captures(none) %ctm, %struct.Vec3f %p) nounwind memory(argmem: read) alwaysinline {
entry:
  %local = icmp eq ptr %ctm, null
  br i1 %local, label %raw, label %transform
raw:
  ret %struct.Vec3f %p
transform:
  %v = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm, %struct.Vec3f %p)
  ret %struct.Vec3f %v
}

; Rescale extreme lengths to prevent underflow or overflow when squaring.
define internal float @disp_edge_dist(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b, %struct.Vec3f %a)
  %wx = extractvalue %struct.Vec3f %d, 0
  %wy = extractvalue %struct.Vec3f %d, 1
  %wz = extractvalue %struct.Vec3f %d, 2
  %abx = call float @llvm.fabs.f32(float %wx)
  %aby = call float @llvm.fabs.f32(float %wy)
  %abz = call float @llvm.fabs.f32(float %wz)
  %m0 = call float @llvm.maxnum.f32(float %abx, float %aby)
  %m = call float @llvm.maxnum.f32(float %m0, float %abz)
  %is_z = fcmp oeq float %m, 0.0
  %not_fin = fcmp uge float %m, f0x7F800000
  %ret_m = or i1 %is_z, %not_fin
  br i1 %ret_m, label %done_m, label %chk_rng

done_m:
  ret float %m

chk_rng:
  %ge_lo = fcmp oge float %m, f0x219392EF
  %le_hi = fcmp ole float %m, f0x5D5E0B6B
  %fast_ok = and i1 %ge_lo, %le_hi
  br i1 %fast_ok, label %fast, label %scaled

fast:
  %wxx = fmul float %wx, %wx
  %wxy.mul = fmul float %wy, %wy
  %wxy = fadd float %wxx, %wxy.mul
  %wd2.mul = fmul float %wz, %wz
  %wd2 = fadd float %wxy, %wd2.mul
  %wl = call float @llvm.sqrt.f32(float %wd2)
  ret float %wl

scaled:
  %sx = fdiv float %wx, %m
  %sy = fdiv float %wy, %m
  %sz = fdiv float %wz, %m
  %sxx = fmul float %sx, %sx
  %sxy.mul = fmul float %sy, %sy
  %sxy = fadd float %sxx, %sxy.mul
  %sd2.mul = fmul float %sz, %sz
  %sd2 = fadd float %sxy, %sd2.mul
  %sl = call float @llvm.sqrt.f32(float %sd2)
  %res = fmul float %m, %sl
  ret float %res
}

; Return the longest edge (01, 12, 20) or -1 for a leaf. Both DFS
; and BFS must test the object-space midpoint after transforming it. Large
; translations can round it to an endpoint and make subdivision stall.
define internal i32 @disp_split_index(ptr captures(none) %ctm, %struct.Vec3f %p0, %struct.Vec3f %p1, %struct.Vec3f %p2, float %limit) nounwind memory(argmem: read) {
entry:
  %m0 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p0)
  %m1 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p1)
  %m2 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p2)
  %d01 = call float @disp_edge_dist(%struct.Vec3f %m0, %struct.Vec3f %m1)
  %d12 = call float @disp_edge_dist(%struct.Vec3f %m1, %struct.Vec3f %m2)
  %d20 = call float @disp_edge_dist(%struct.Vec3f %m2, %struct.Vec3f %m0)
  %f01 = fcmp olt float %d01, f0x7F800000
  %f12 = fcmp olt float %d12, f0x7F800000
  %f20 = fcmp olt float %d20, f0x7F800000
  %f012 = and i1 %f01, %f12
  %finite = and i1 %f012, %f20
  %first = fcmp ogt float %d01, %d12
  %d = select i1 %first, float %d01, float %d12
  %either = fcmp ogt float %d, %d20
  %longest = select i1 %either, float %d, float %d20
  %large = fcmp oge float %longest, %limit
  %test = and i1 %finite, %large
  br i1 %test, label %midpoint, label %leaf

midpoint:
  %a0 = select i1 %first, %struct.Vec3f %p0, %struct.Vec3f %p1
  %b0 = select i1 %first, %struct.Vec3f %p1, %struct.Vec3f %p2
  %a = select i1 %either, %struct.Vec3f %a0, %struct.Vec3f %p2
  %b = select i1 %either, %struct.Vec3f %b0, %struct.Vec3f %p0
  %ma0 = select i1 %first, %struct.Vec3f %m0, %struct.Vec3f %m1
  %mb0 = select i1 %first, %struct.Vec3f %m1, %struct.Vec3f %m2
  %ma = select i1 %either, %struct.Vec3f %ma0, %struct.Vec3f %m2
  %mb = select i1 %either, %struct.Vec3f %mb0, %struct.Vec3f %m0
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b)
  %mid = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum, float 0.5)
  %mm = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %mid)
  %da = call float @disp_edge_dist(%struct.Vec3f %ma, %struct.Vec3f %mm)
  %db = call float @disp_edge_dist(%struct.Vec3f %mm, %struct.Vec3f %mb)
  %short_a = fcmp olt float %da, %longest
  %short_b = fcmp olt float %db, %longest
  %shorter = and i1 %short_a, %short_b
  %index01 = select i1 %first, i32 0, i32 1
  %index = select i1 %either, i32 %index01, i32 2
  %result = select i1 %shorter, i32 %index, i32 -1
  ret i32 %result

leaf:
  ret i32 -1
}

; Exact O(orig_nt) subdivision triangle estimator (matches pbrt-v4o TriQuadMesh::DisplaceImpl)
define internal double @disp_estimate_tris_raw(ptr noalias readonly captures(none) %P, i32 %orig_nv, ptr noalias readonly captures(none) %I, i32 %orig_nt, ptr %ctm, float %edge_length) nounwind memory(argmem: read) {
entry:
  %v_ok = icmp sgt i32 %orig_nv, 0
  %t_ok = icmp sgt i32 %orig_nt, 0
  %p_ok = icmp ne ptr %P, null
  %i_ok = icmp ne ptr %I, null
  %c0 = and i1 %v_ok, %t_ok
  %c1 = and i1 %p_ok, %i_ok
  %ok = and i1 %c0, %c1
  br i1 %ok, label %chk_el, label %ret_zero

ret_zero:
  ret double 0.0

chk_el:
  %el_pos = fcmp ogt float %edge_length, 0.0
  %el_fin = fcmp olt float %edge_length, f0x7F800000
  %el_ok = and i1 %el_pos, %el_fin
  br i1 %el_ok, label %prep, label %ret_orig

ret_orig:
  %orig_d = sitofp i32 %orig_nt to double
  ret double %orig_d

prep:
  %el_d = fpext float %edge_length to double
  %inv_el = fdiv double 1.0, %el_d
  %nt64 = sext i32 %orig_nt to i64
  %nidx = mul i64 %nt64, 3
  br label %loop

loop:
  %idx = phi i64 [ 0, %prep ], [ %idx3, %next ]
  %est = phi double [ 0.0, %prep ], [ %est_n, %next ]
  %done = icmp sge i64 %idx, %nidx
  br i1 %done, label %ret_est, label %step

step:
  %idx1 = add i64 %idx, 1
  %idx2 = add i64 %idx, 2
  %ip0 = getelementptr i32, ptr %I, i64 %idx
  %ip1 = getelementptr i32, ptr %I, i64 %idx1
  %ip2 = getelementptr i32, ptr %I, i64 %idx2
  %sv0 = load i32, ptr %ip0, align 4
  %sv1 = load i32, ptr %ip1, align 4
  %sv2 = load i32, ptr %ip2, align 4
  %ok0 = icmp ult i32 %sv0, %orig_nv
  %ok1 = icmp ult i32 %sv1, %orig_nv
  %ok2 = icmp ult i32 %sv2, %orig_nv
  %ok01 = and i1 %ok0, %ok1
  %vvalid = and i1 %ok01, %ok2
  br i1 %vvalid, label %calc, label %next

calc:
  %sv0_64 = zext i32 %sv0 to i64
  %sv1_64 = zext i32 %sv1 to i64
  %sv2_64 = zext i32 %sv2 to i64
  %pp0 = getelementptr %struct.Vec3f, ptr %P, i64 %sv0_64
  %pp1 = getelementptr %struct.Vec3f, ptr %P, i64 %sv1_64
  %pp2 = getelementptr %struct.Vec3f, ptr %P, i64 %sv2_64
  %p0 = load %struct.Vec3f, ptr %pp0, align 4
  %p1 = load %struct.Vec3f, ptr %pp1, align 4
  %p2 = load %struct.Vec3f, ptr %pp2, align 4
  %metric0 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p0)
  %metric1 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p1)
  %metric2 = call %struct.Vec3f @disp_metric_point(ptr %ctm, %struct.Vec3f %p2)
  %d01 = call float @disp_edge_dist(%struct.Vec3f %metric0, %struct.Vec3f %metric1)
  %d12 = call float @disp_edge_dist(%struct.Vec3f %metric1, %struct.Vec3f %metric2)
  %d20 = call float @disp_edge_dist(%struct.Vec3f %metric2, %struct.Vec3f %metric0)
  %f01 = fcmp olt float %d01, f0x7F800000
  %f12 = fcmp olt float %d12, f0x7F800000
  %f20 = fcmp olt float %d20, f0x7F800000
  %f012 = and i1 %f01, %f12
  %all_fin = and i1 %f012, %f20
  %d012 = call float @llvm.maxnum.f32(float %d01, float %d12)
  %dmax = call float @llvm.maxnum.f32(float %d012, float %d20)
  %ge0 = fcmp oge float %dmax, %edge_length
  %ge = and i1 %all_fin, %ge0
  %dmax_d = fpext float %dmax to double
  %ratio = fmul double %dmax_d, %inv_el
  %ratio2 = fmul double %ratio, %ratio
  %add_v = select i1 %ge, double %ratio2, double 1.0
  %est_c = fadd double %est, %add_v
  br label %next

next:
  %est_n = phi double [ %est, %step ], [ %est_c, %calc ]
  %idx3 = add i64 %idx, 3
  br label %loop

ret_est:
  ret double %est
}

; Public O(orig_nt) estimator for sorting deferred displacement queues largest-first
define dso_local double @pbrt_displace_estimate_tris(ptr readonly captures(none) %mesh, ptr readonly captures(none) %ctm, float %edge_length) nounwind memory(read) {
entry:
  %m_null = icmp eq ptr %mesh, null
  br i1 %m_null, label %ret0, label %ld

ret0:
  ret double 0.0

ld:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %nv = load i32, ptr %mf0, align 4
  %nt = load i32, ptr %mf1, align 4
  %P = load ptr, ptr %mf2, align 8
  %I = load ptr, ptr %mf5, align 8
  %el_ok = fcmp ogt float %edge_length, 0.0
  br i1 %el_ok, label %chk_ctm, label %ret_nt

ret_nt:
  %nt_pos = icmp sgt i32 %nt, 0
  %nt_c = select i1 %nt_pos, i32 %nt, i32 0
  %nt_d = sitofp i32 %nt_c to double
  ret double %nt_d

chk_ctm:
  %est = call double @disp_estimate_tris_raw(ptr %P, i32 %nv, ptr %I, i32 %nt, ptr %ctm, float %edge_length)
  ret double %est
}

; Parallel worker: normalize accumulated vertex normals in-place (exact pbrt-v4 ComputeNormals)
define internal void @disp_norm_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %job) nounwind {
entry:
  %np = getelementptr %struct.DispNormCtx, ptr %job, i64 0, i32 0
  %N = load ptr, ptr %np, align 8
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %p = getelementptr %struct.Vec3f, ptr %N, i64 %i
  %v = load %struct.Vec3f, ptr %p, align 4
  %unit = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %v)
  store %struct.Vec3f %unit, ptr %p, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; Independent faces can run in parallel. Store one contribution per face in
; index order and reduce in that order, never in scheduler order. With no
; scratch (small meshes or allocation failure) reduce immediately instead.
define internal void @disp_accum_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %job) nounwind {
entry:
  %Pp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 0
  %Np = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 1
  %Ip = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 2
  %nvp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 3
  %facesp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 4
  %faces = load ptr, ptr %facesp, align 8
  %stage = icmp ne ptr %faces, null
  %P = load ptr, ptr %Pp, align 8
  %N = load ptr, ptr %Np, align 8
  %I = load ptr, ptr %Ip, align 8
  %nv = load i32, ptr %nvp, align 4
  %idx_s = mul nsw i64 %start, 3
  %idx_e = mul nsw i64 %end, 3
  %has_w = icmp slt i64 %idx_s, %idx_e
  br i1 %has_w, label %seq_loop, label %done

seq_loop:
  %idx = phi i64 [ %idx_s, %entry ], [ %idx3, %seq_next ]
  %idx1 = add nuw nsw i64 %idx, 1
  %idx2 = add nuw nsw i64 %idx, 2
  %p0 = getelementptr inbounds i32, ptr %I, i64 %idx
  %p1 = getelementptr inbounds i32, ptr %I, i64 %idx1
  %p2 = getelementptr inbounds i32, ptr %I, i64 %idx2
  %i0 = load i32, ptr %p0, align 4
  %i1 = load i32, ptr %p1, align 4
  %i2 = load i32, ptr %p2, align 4
  %ok0 = icmp ult i32 %i0, %nv
  %ok1 = icmp ult i32 %i1, %nv
  %ok2 = icmp ult i32 %i2, %nv
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %seq_acc, label %seq_next

seq_acc:
  %i0_64 = zext i32 %i0 to i64
  %i1_64 = zext i32 %i1 to i64
  %i2_64 = zext i32 %i2 to i64
  %vp0 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i0_64
  %vp1 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i1_64
  %vp2 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i2_64
  %a = load %struct.Vec3f, ptr %vp0, align 4
  %b = load %struct.Vec3f, ptr %vp1, align 4
  %c = load %struct.Vec3f, ptr %vp2, align 4
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %cx = extractvalue %struct.Vec3f %c, 0
  %cy = extractvalue %struct.Vec3f %c, 1
  %cz = extractvalue %struct.Vec3f %c, 2
  %v10x = fsub float %bx, %ax
  %v10y = fsub float %by, %ay
  %v10z = fsub float %bz, %az
  %v21x = fsub float %cx, %bx
  %v21y = fsub float %cy, %by
  %v21z = fsub float %cz, %bz
  ; TriangleMesh::ComputeNormals uses the compensated Cross(v10, v21).
  %vnx0 = call float @pbrt_diff_of_products(float %v10y, float %v21z, float %v10z, float %v21y)
  %vny0 = call float @pbrt_diff_of_products(float %v10z, float %v21x, float %v10x, float %v21z)
  %vnz0 = call float @pbrt_diff_of_products(float %v10x, float %v21y, float %v10y, float %v21x)
  %l2_0 = fmul float %vnx0, %vnx0
  %l2_1.mul = fmul float %vny0, %vny0
  %l2_1 = fadd float %l2_0, %l2_1.mul
  %l2.mul = fmul float %vnz0, %vnz0
  %l2 = fadd float %l2_1, %l2.mul
  %lpos = fcmp ogt float %l2, 0.0
  br i1 %lpos, label %seq_add, label %seq_next

seq_add:
  %disp.face.len = call float @llvm.sqrt.f32(float %l2)
  %vnx = fdiv float %vnx0, %disp.face.len
  %vny = fdiv float %vny0, %disp.face.len
  %vnz = fdiv float %vnz0, %disp.face.len

  %v0 = insertvalue %struct.Vec3f poison, float %vnx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %vny, 1
  %v = insertvalue %struct.Vec3f %v1, float %vnz, 2
  br i1 %stage, label %save, label %direct
save:
  %fi = udiv exact i64 %idx, 3
  %face = getelementptr inbounds %struct.Vec3f, ptr %faces, i64 %fi
  store %struct.Vec3f %v, ptr %face, align 4
  br label %seq_next
direct:
  call void @disp_add_face(ptr %N, i64 %i0_64, i64 %i1_64, i64 %i2_64, %struct.Vec3f %v)
  br label %seq_next

seq_next:
  %idx3 = add nuw nsw i64 %idx, 3
  %tmore = icmp slt i64 %idx3, %idx_e
  br i1 %tmore, label %seq_loop, label %done

done:
  ret void
}

define internal void @disp_add_face(ptr captures(none) %N, i64 %i0_64, i64 %i1_64, i64 %i2_64, %struct.Vec3f %v) nounwind alwaysinline memory(argmem: readwrite) {
entry:
  %vnx = extractvalue %struct.Vec3f %v, 0
  %vny = extractvalue %struct.Vec3f %v, 1
  %vnz = extractvalue %struct.Vec3f %v, 2
  %na_p = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %i0_64
  %nb_p = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %i1_64
  %nc_p = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %i2_64
  %na = load %struct.Vec3f, ptr %na_p, align 4
  %nb = load %struct.Vec3f, ptr %nb_p, align 4
  %nc_v = load %struct.Vec3f, ptr %nc_p, align 4
  %nax0 = extractvalue %struct.Vec3f %na, 0
  %nay0 = extractvalue %struct.Vec3f %na, 1
  %naz0 = extractvalue %struct.Vec3f %na, 2
  %nbx0 = extractvalue %struct.Vec3f %nb, 0
  %nby0 = extractvalue %struct.Vec3f %nb, 1
  %nbz0 = extractvalue %struct.Vec3f %nb, 2
  %ncx0 = extractvalue %struct.Vec3f %nc_v, 0
  %ncy0 = extractvalue %struct.Vec3f %nc_v, 1
  %ncz0 = extractvalue %struct.Vec3f %nc_v, 2
  %nax1 = fadd float %nax0, %vnx
  %nay1 = fadd float %nay0, %vny
  %naz1 = fadd float %naz0, %vnz
  %nbx1 = fadd float %nbx0, %vnx
  %nby1 = fadd float %nby0, %vny
  %nbz1 = fadd float %nbz0, %vnz
  %ncx1 = fadd float %ncx0, %vnx
  %ncy1 = fadd float %ncy0, %vny
  %ncz1 = fadd float %ncz0, %vnz
  %na_r0 = insertvalue %struct.Vec3f poison, float %nax1, 0
  %na_r1 = insertvalue %struct.Vec3f %na_r0, float %nay1, 1
  %na_r2 = insertvalue %struct.Vec3f %na_r1, float %naz1, 2
  %nb_r0 = insertvalue %struct.Vec3f poison, float %nbx1, 0
  %nb_r1 = insertvalue %struct.Vec3f %nb_r0, float %nby1, 1
  %nb_r2 = insertvalue %struct.Vec3f %nb_r1, float %nbz1, 2
  %nc_r0 = insertvalue %struct.Vec3f poison, float %ncx1, 0
  %nc_r1 = insertvalue %struct.Vec3f %nc_r0, float %ncy1, 1
  %nc_r2 = insertvalue %struct.Vec3f %nc_r1, float %ncz1, 2
  store %struct.Vec3f %na_r2, ptr %na_p, align 4
  store %struct.Vec3f %nb_r2, ptr %nb_p, align 4
  store %struct.Vec3f %nc_r2, ptr %nc_p, align 4
  ret void
}

define dso_local void @pbrt_displacement_accum_normals(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt) nounwind {
entry:
  %ac = alloca %struct.DispAccumCtx, align 8
  %nv64 = sext i32 %nv to i64
  %nbytes = mul i64 %nv64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  call void @llvm.memset.p0.i64(ptr %N, i8 0, i64 %nbytes, i1 false)
  %nt64 = sext i32 %nt to i64
  %has_t = icmp sgt i64 %nt64, 0
  br i1 %has_t, label %prep, label %done

prep:
  %c0 = getelementptr inbounds %struct.DispAccumCtx, ptr %ac, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.DispAccumCtx, ptr %ac, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.DispAccumCtx, ptr %ac, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.DispAccumCtx, ptr %ac, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.DispAccumCtx, ptr %ac, i64 0, i32 4
  store ptr %P, ptr %c0, align 8
  store ptr %N, ptr %c1, align 8
  store ptr %I, ptr %c2, align 8
  store i32 %nv, ptr %c3, align 4
  %use_par = icmp sge i64 %nt64, 32768
  br i1 %use_par, label %scratch, label %run_seq
scratch:
  %bytes = mul nuw i64 %nt64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %faces = call ptr @lml_alloc_zero(i64 %bytes)
  %allocated = icmp ne ptr %faces, null
  br i1 %allocated, label %run_par, label %run_seq
run_par:
  store ptr %faces, ptr %c4, align 8
  call void @lml_parallel_for(i64 0, i64 %nt64, i64 4096, ptr @disp_accum_worker, ptr %ac)
  br label %reduce
reduce:
  %f = phi i64 [ 0, %run_par ], [ %f1, %next ]
  %src = getelementptr inbounds %struct.Vec3f, ptr %faces, i64 %f
  %v = load %struct.Vec3f, ptr %src, align 4
  ; Invalid and degenerate faces leave a zero slot. Check all three
  ; components at renderer precision, including axis-aligned normals.
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %nx = fcmp une float %x, 0.0
  %ny = fcmp une float %y, 0.0
  %nz = fcmp une float %z, 0.0
  %xy = or i1 %nx, %ny
  %valid = or i1 %xy, %nz
  br i1 %valid, label %add, label %next
add:
  %idx = mul nuw i64 %f, 3
  %p0 = getelementptr inbounds i32, ptr %I, i64 %idx
  %p1 = getelementptr inbounds i32, ptr %p0, i64 1
  %p2 = getelementptr inbounds i32, ptr %p0, i64 2
  %a = load i32, ptr %p0, align 4
  %b = load i32, ptr %p1, align 4
  %c = load i32, ptr %p2, align 4
  %a64 = zext i32 %a to i64
  %b64 = zext i32 %b to i64
  %c64 = zext i32 %c to i64
  call void @disp_add_face(ptr %N, i64 %a64, i64 %b64, i64 %c64, %struct.Vec3f %v)
  br label %next
next:
  %f1 = add nuw i64 %f, 1
  %more = icmp ult i64 %f1, %nt64
  br i1 %more, label %reduce, label %free
free:
  call void @lml_free(ptr %faces)
  ret void
run_seq:
  store ptr null, ptr %c4, align 8
  call void @disp_accum_worker(i64 0, i64 %nt64, i32 0, ptr %ac)
  ret void

done:
  ret void
}

; Exact pbrt-v4 TriQuadMesh::ComputeNormals() into existing N buffer (size >= nv)
define internal void @disp_compute_normals_inplace(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt) nounwind {
entry:
  %nc = alloca %struct.DispNormCtx, align 8
  call void @pbrt_displacement_accum_normals(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt)
  store ptr %N, ptr %nc, align 8
  %nv64 = sext i32 %nv to i64
  %use_par = icmp sge i64 %nv64, 4096
  br i1 %use_par, label %norm_par, label %norm_seq
norm_par:
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 4096, ptr @disp_norm_worker, ptr %nc)
  ret void
norm_seq:
  call void @disp_norm_worker(i64 0, i64 %nv64, i32 0, ptr %nc)
  ret void
}

; Parallel worker: evaluate float displacement texture at every vertex and displace P[i] += d * N[i]
define internal void @disp_eval_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %Pp = getelementptr %struct.DispEvalCtx, ptr %job, i64 0, i32 0
  %Np = getelementptr %struct.DispEvalCtx, ptr %job, i64 0, i32 1
  %Up = getelementptr %struct.DispEvalCtx, ptr %job, i64 0, i32 2
  %Tp = getelementptr %struct.DispEvalCtx, ptr %job, i64 0, i32 3
  %Idp = getelementptr %struct.DispEvalCtx, ptr %job, i64 0, i32 4
  %P = load ptr, ptr %Pp, align 8
  %N = load ptr, ptr %Np, align 8
  %UV = load ptr, ptr %Up, align 8
  %texs = load ptr, ptr %Tp, align 8
  %dtid = load i32, ptr %Idp, align 4
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %step ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %pp = getelementptr %struct.Vec3f, ptr %P, i64 %i
  %np = getelementptr %struct.Vec3f, ptr %N, i64 %i
  %up = getelementptr %struct.Vec2f, ptr %UV, i64 %i
  %pv = load %struct.Vec3f, ptr %pp, align 4
  %nv = load %struct.Vec3f, ptr %np, align 4
  %uv = load %struct.Vec2f, ptr %up, align 4
  %d0 = call float @pbrt_proc_tex_eval_float_diff(ptr %texs, i32 %dtid, %struct.Vec3f %pv, %struct.Vec3f %nv, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, i32 -1)
  %d_ord = fcmp ord float %d0, 0.0
  %d = select i1 %d_ord, float %d0, float 0.0
  %px = extractvalue %struct.Vec3f %pv, 0
  %py = extractvalue %struct.Vec3f %pv, 1
  %pz = extractvalue %struct.Vec3f %pv, 2
  %nx = extractvalue %struct.Vec3f %nv, 0
  %ny = extractvalue %struct.Vec3f %nv, 1
  %nz = extractvalue %struct.Vec3f %nv, 2
  %qx.mul = fmul float %d, %nx
  %qx = fadd float %px, %qx.mul
  %qy.mul = fmul float %d, %ny
  %qy = fadd float %py, %qy.mul
  %qz.mul = fmul float %d, %nz
  %qz = fadd float %pz, %qz.mul
  %r0 = insertvalue %struct.Vec3f poison, float %qx, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %qy, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %qz, 2
  store %struct.Vec3f %r2, ptr %pp, align 4
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; TriQuadMesh normalizes its face sums in object space. TriangleMesh
; transforms these normals without changing their relative lengths before
; interpolation. Meshes that skip displacement use the authored normals.
define internal %struct.Vec3f @disp_object_normal(%struct.Vec3f %n, i1 %accumulated) nounwind memory(none) alwaysinline {
entry:
  br i1 %accumulated, label %normalize, label %raw
normalize:
  %unit = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %n)
  ret %struct.Vec3f %unit
raw:
  ret %struct.Vec3f %n
}

; Keep the point and normal transforms in a single pass.
define internal void @disp_xform_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %job) nounwind {
entry:
  %Pp = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 0
  %Np = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 1
  %Cp = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 2
  %Ap = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 3
  %accumulated = load i1, ptr %Ap, align 1
  %P = load ptr, ptr %Pp, align 8
  %N = load ptr, ptr %Np, align 8
  %ctm = load ptr, ptr %Cp, align 8
  %ctm_m = getelementptr inbounds %struct.Transform, ptr %ctm, i64 0, i32 0
  %ctm_mi = getelementptr inbounds %struct.Transform, ptr %ctm, i64 0, i32 1
  %has_N = icmp ne ptr %N, null

  ; Hoist 4x4 matrix rows ONCE per worker chunk
  %r0p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 0
  %r1p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 1
  %r2p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 2
  %r3p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 3
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %r3 = load <4 x float>, ptr %r3p, align 16

  %ne0 = fcmp une <4 x float> %r0, <float 1.0, float 0.0, float 0.0, float 0.0>
  %ne1 = fcmp une <4 x float> %r1, <float 0.0, float 1.0, float 0.0, float 0.0>
  %ne2 = fcmp une <4 x float> %r2, <float 0.0, float 0.0, float 1.0, float 0.0>
  %ne3 = fcmp une <4 x float> %r3, <float 0.0, float 0.0, float 0.0, float 1.0>
  %o01 = or <4 x i1> %ne0, %ne1
  %o23 = or <4 x i1> %ne2, %ne3
  %oid = or <4 x i1> %o01, %o23
  %mid = bitcast <4 x i1> %oid to i4
  %is_id = icmp eq i4 %mid, 0
  br i1 %is_id, label %chk_id_n, label %chk_aff

chk_id_n:
  %need_unit = and i1 %has_N, %accumulated
  br i1 %need_unit, label %loop_id_n, label %ret_v

loop_id_n:
  %ii = phi i64 [ %start, %chk_id_n ], [ %ii1, %id_n_next ]
  %id_done = icmp sge i64 %ii, %end
  br i1 %id_done, label %ret_v, label %id_n_step
id_n_step:
  %inp = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %ii
  %in0 = load %struct.Vec3f, ptr %inp, align 4
  %in_unit = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %in0)
  store %struct.Vec3f %in_unit, ptr %inp, align 4
  br label %id_n_next
id_n_next:
  %ii1 = add nsw i64 %ii, 1
  br label %loop_id_n

chk_aff:
  %m3 = bitcast <4 x i1> %ne3 to i4
  %is_aff0 = icmp eq i4 %m3, 0
  %is_aff = call i1 @llvm.expect.i1(i1 %is_aff0, i1 true)
  br i1 %is_aff, label %prep_aff, label %loop_proj

prep_aff:
  ; Transpose 3x4 rows (r0, r1, r2) into 4 column vectors (c0, c1, c2, c3) ONCE!
  %t01_lo = shufflevector <4 x float> %r0, <4 x float> %r1, <4 x i32> <i32 0, i32 4, i32 1, i32 5>
  %t01_hi = shufflevector <4 x float> %r0, <4 x float> %r1, <4 x i32> <i32 2, i32 6, i32 3, i32 7>
  %t23_lo = shufflevector <4 x float> %r2, <4 x float> zeroinitializer, <4 x i32> <i32 0, i32 4, i32 1, i32 5>
  %t23_hi = shufflevector <4 x float> %r2, <4 x float> zeroinitializer, <4 x i32> <i32 2, i32 6, i32 3, i32 7>
  %c0 = shufflevector <4 x float> %t01_lo, <4 x float> %t23_lo, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %c1 = shufflevector <4 x float> %t01_lo, <4 x float> %t23_lo, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %c2 = shufflevector <4 x float> %t01_hi, <4 x float> %t23_hi, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %c3 = shufflevector <4 x float> %t01_hi, <4 x float> %t23_hi, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  br i1 %has_N, label %prep_aff_pn, label %loop_aff_p

loop_aff_p:
  %ap_i = phi i64 [ %start, %prep_aff ], [ %ap_i1, %aff_p_step ]
  %ap_done = icmp sge i64 %ap_i, %end
  br i1 %ap_done, label %ret_v, label %aff_p_step
aff_p_step:
  %app = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %ap_i
  %ap0 = load %struct.Vec3f, ptr %app, align 4
  %apx = extractvalue %struct.Vec3f %ap0, 0
  %apy = extractvalue %struct.Vec3f %ap0, 1
  %apz = extractvalue %struct.Vec3f %ap0, 2
  %apvx0 = insertelement <4 x float> poison, float %apx, i32 0
  %apvx = shufflevector <4 x float> %apvx0, <4 x float> poison, <4 x i32> zeroinitializer
  %apvy0 = insertelement <4 x float> poison, float %apy, i32 0
  %apvy = shufflevector <4 x float> %apvy0, <4 x float> poison, <4 x i32> zeroinitializer
  %apvz0 = insertelement <4 x float> poison, float %apz, i32 0
  %apvz = shufflevector <4 x float> %apvz0, <4 x float> poison, <4 x i32> zeroinitializer
  %apw0.mul = fmul <4 x float> %c0, %apvx
  %apw1.mul = fmul <4 x float> %c1, %apvy
  %apw1 = fadd <4 x float> %apw0.mul, %apw1.mul
  %apw2.mul = fmul <4 x float> %c2, %apvz
  %apw.xyz = fadd <4 x float> %apw1, %apw2.mul
  %apw2 = fadd <4 x float> %apw.xyz, %c3
  %aprx = extractelement <4 x float> %apw2, i32 0
  %apry = extractelement <4 x float> %apw2, i32 1
  %aprz = extractelement <4 x float> %apw2, i32 2
  %apr0 = insertvalue %struct.Vec3f poison, float %aprx, 0
  %apr1 = insertvalue %struct.Vec3f %apr0, float %apry, 1
  %apr2 = insertvalue %struct.Vec3f %apr1, float %aprz, 2
  store %struct.Vec3f %apr2, ptr %app, align 4
  %ap_i1 = add nsw i64 %ap_i, 1
  br label %loop_aff_p

prep_aff_pn:
  ; Hoist mInv rows 0..2 ONCE for M^-T * n
  %ir0p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 0
  %ir1p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 1
  %ir2p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 2
  %ir0 = load <4 x float>, ptr %ir0p, align 16
  %ir1 = load <4 x float>, ptr %ir1p, align 16
  %ir2 = load <4 x float>, ptr %ir2p, align 16
  br label %loop_aff_pn

loop_aff_pn:
  %pn_i = phi i64 [ %start, %prep_aff_pn ], [ %pn_i1, %aff_pn_next ]
  %pn_done = icmp sge i64 %pn_i, %end
  br i1 %pn_done, label %ret_v, label %aff_pn_step
aff_pn_step:
  %pn_pp = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %pn_i
  %pn_p0 = load %struct.Vec3f, ptr %pn_pp, align 4
  %pn_px = extractvalue %struct.Vec3f %pn_p0, 0
  %pn_py = extractvalue %struct.Vec3f %pn_p0, 1
  %pn_pz = extractvalue %struct.Vec3f %pn_p0, 2
  %pn_vx0 = insertelement <4 x float> poison, float %pn_px, i32 0
  %pn_vx = shufflevector <4 x float> %pn_vx0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_vy0 = insertelement <4 x float> poison, float %pn_py, i32 0
  %pn_vy = shufflevector <4 x float> %pn_vy0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_vz0 = insertelement <4 x float> poison, float %pn_pz, i32 0
  %pn_vz = shufflevector <4 x float> %pn_vz0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_w0.mul = fmul <4 x float> %c0, %pn_vx
  %pn_w1.mul = fmul <4 x float> %c1, %pn_vy
  %pn_w1 = fadd <4 x float> %pn_w0.mul, %pn_w1.mul
  %pn_w2.mul = fmul <4 x float> %c2, %pn_vz
  %pn_w.xyz = fadd <4 x float> %pn_w1, %pn_w2.mul
  %pn_w2 = fadd <4 x float> %pn_w.xyz, %c3
  %pn_rx = extractelement <4 x float> %pn_w2, i32 0
  %pn_ry = extractelement <4 x float> %pn_w2, i32 1
  %pn_rz = extractelement <4 x float> %pn_w2, i32 2
  %pn_r0 = insertvalue %struct.Vec3f poison, float %pn_rx, 0
  %pn_r1 = insertvalue %struct.Vec3f %pn_r0, float %pn_ry, 1
  %pn_r2 = insertvalue %struct.Vec3f %pn_r1, float %pn_rz, 2
  store %struct.Vec3f %pn_r2, ptr %pn_pp, align 4

  %pn_np = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pn_i
  %pn_sum = load %struct.Vec3f, ptr %pn_np, align 4
  %pn_n0 = call %struct.Vec3f @disp_object_normal(%struct.Vec3f %pn_sum, i1 %accumulated)
  %pn_nx = extractvalue %struct.Vec3f %pn_n0, 0
  %pn_ny = extractvalue %struct.Vec3f %pn_n0, 1
  %pn_nz = extractvalue %struct.Vec3f %pn_n0, 2
  %pn_nvx0 = insertelement <4 x float> poison, float %pn_nx, i32 0
  %pn_nvx = shufflevector <4 x float> %pn_nvx0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nvy0 = insertelement <4 x float> poison, float %pn_ny, i32 0
  %pn_nvy = shufflevector <4 x float> %pn_nvy0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nvz0 = insertelement <4 x float> poison, float %pn_nz, i32 0
  %pn_nvz = shufflevector <4 x float> %pn_nvz0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nw0 = fmul <4 x float> %ir0, %pn_nvx
  %pn_nw1.mul = fmul <4 x float> %ir1, %pn_nvy
  %pn_nw1 = fadd <4 x float> %pn_nw0, %pn_nw1.mul
  %pn_nw2.mul = fmul <4 x float> %ir2, %pn_nvz
  %pn_nw2 = fadd <4 x float> %pn_nw1, %pn_nw2.mul
  %pn_nx0 = extractelement <4 x float> %pn_nw2, i32 0
  %pn_ny0 = extractelement <4 x float> %pn_nw2, i32 1
  %pn_nz0 = extractelement <4 x float> %pn_nw2, i32 2
  %pn_rr0 = insertvalue %struct.Vec3f poison, float %pn_nx0, 0
  %pn_rr1 = insertvalue %struct.Vec3f %pn_rr0, float %pn_ny0, 1
  %pn_rr2 = insertvalue %struct.Vec3f %pn_rr1, float %pn_nz0, 2
  store %struct.Vec3f %pn_rr2, ptr %pn_np, align 4
  br label %aff_pn_next
aff_pn_next:
  %pn_i1 = add nsw i64 %pn_i, 1
  br label %loop_aff_pn

loop_proj:
  %i = phi i64 [ %start, %chk_aff ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %pp = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i
  %p0 = load %struct.Vec3f, ptr %pp, align 4
  %pw = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %p0)
  store %struct.Vec3f %pw, ptr %pp, align 4
  br i1 %has_N, label %do_n, label %next
do_n:
  %np = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %i
  %sum = load %struct.Vec3f, ptr %np, align 4
  %n0 = call %struct.Vec3f @disp_object_normal(%struct.Vec3f %sum, i1 %accumulated)
  %nw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n0)
  store %struct.Vec3f %nw0, ptr %np, align 4
  br label %next
next:
  %i1 = add nsw i64 %i, 1
  br label %loop_proj
ret_v:
  ret void
}

define internal void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm, i1 %accumulated) nounwind {
entry:
  %xc = alloca %struct.DispXformCtx, align 8
  %no_c = icmp eq ptr %ctm, null
  %no_p = icmp eq ptr %P, null
  %no_v = icmp sle i32 %nv, 0
  %s0 = or i1 %no_c, %no_p
  %skip = or i1 %s0, %no_v
  br i1 %skip, label %done, label %run
run:
  %x0 = getelementptr %struct.DispXformCtx, ptr %xc, i64 0, i32 0
  %x1 = getelementptr %struct.DispXformCtx, ptr %xc, i64 0, i32 1
  %x2 = getelementptr %struct.DispXformCtx, ptr %xc, i64 0, i32 2
  %x3 = getelementptr %struct.DispXformCtx, ptr %xc, i64 0, i32 3
  store i1 %accumulated, ptr %x3, align 1
  store ptr %P, ptr %x0, align 8
  store ptr %N, ptr %x1, align 8
  store ptr %ctm, ptr %x2, align 8
  %nv64 = sext i32 %nv to i64
  %use_par = icmp sge i64 %nv64, 4096
  br i1 %use_par, label %par, label %seq
par:
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 4096, ptr @disp_xform_worker, ptr %xc)
  br label %done
seq:
  call void @disp_xform_worker(i64 0, i64 %nv64, i32 0, ptr %xc)
  br label %done
done:
  ret void
}

; Stage 1: Ensure normals, pre-size buffers/HT via O(orig_nt) estimator, run longest-edge bisection
; refine, free HT & old_I, and update mesh nv/nt/P/N/UV/I.
; Returns: 1 = refined (caller runs eval + accum_normals + norm_xform),
;          2 = skipped (caller only runs apply_ctm),
;          0 = OOM (original mesh valid; caller only runs apply_ctm).
define dso_local i32 @pbrt_displace_mesh_refine(ptr %mesh, ptr %ctm, ptr %textures, i32 %n_textures, i32 %disp_tid, float %edge_length) nounwind {
entry:
  %levels = alloca [33 x %struct.DispOrder], align 8
  %st = alloca %struct.DispState, align 8
  %stk = alloca [256 x [4 x i32]], align 16

  %m_null = icmp eq ptr %mesh, null
  br i1 %m_null, label %ret_skip, label %ld_mesh

ret_skip:
  ret i32 2

ld_mesh:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %orig_nv = load i32, ptr %mf0, align 4
  %orig_nt = load i32, ptr %mf1, align 4
  %orig_P = load ptr, ptr %mf2, align 8
  %orig_N = load ptr, ptr %mf3, align 8
  %orig_UV = load ptr, ptr %mf4, align 8
  %old_I = load ptr, ptr %mf5, align 8

  %v_ok = icmp sgt i32 %orig_nv, 0
  %t_ok = icmp sgt i32 %orig_nt, 0
  %p_ok = icmp ne ptr %orig_P, null
  %i_ok = icmp ne ptr %old_I, null
  %u_ok = icmp ne ptr %orig_UV, null
  %tx_ok = icmp ne ptr %textures, null
  %id_lo = icmp sge i32 %disp_tid, 0
  %id_hi = icmp slt i32 %disp_tid, %n_textures
  %el_ok = fcmp ogt float %edge_length, 0.0
  %c0 = and i1 %v_ok, %t_ok
  %c1 = and i1 %p_ok, %i_ok
  %c2 = and i1 %u_ok, %tx_ok
  %c3 = and i1 %id_lo, %id_hi
  %c01 = and i1 %c0, %c1
  %c23 = and i1 %c2, %c3
  %c03 = and i1 %c01, %c23
  %can_disp = and i1 %c03, %el_ok
  br i1 %can_disp, label %ensure_N, label %ret_skip

ensure_N:
  %has_N = icmp ne ptr %orig_N, null
  br i1 %has_N, label %est_alloc, label %build_N

build_N:
  %onv64 = sext i32 %orig_nv to i64
  %nb0 = mul i64 %onv64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %new_N0 = call ptr @lml_alloc_zero(i64 %nb0)
  %n0_oom = icmp eq ptr %new_N0, null
  br i1 %n0_oom, label %oom_early, label %comp_N0

comp_N0:
  call void @disp_compute_normals_inplace(ptr %orig_P, ptr %new_N0, i32 %orig_nv, ptr %old_I, i32 %orig_nt)
  store ptr %new_N0, ptr %mf3, align 8
  br label %est_alloc

oom_early:
  ret i32 0

est_alloc:
  %cur_N0 = phi ptr [ %orig_N, %ensure_N ], [ %new_N0, %comp_N0 ]
  %est_tris = call double @disp_estimate_tris_raw(ptr %orig_P, i32 %orig_nv, ptr %old_I, i32 %orig_nt, ptr %ctm, float %edge_length)

  ; 1. Pre-size out_I: clamp(max(orig_nt, est_tris * 1.5), 16, 120 Mi) with fallback to max(16, orig_nt)
  %nt_sm = icmp slt i32 %orig_nt, 16
  %min_t = select i1 %nt_sm, i32 16, i32 %orig_nt
  %min_t_d = sitofp i32 %min_t to double
  %est_t_d = fmul double %est_tris, 1.5
  %t_hi = fcmp oge double %est_t_d, 125829120.0 ; 120 << 20
  %t_gt = fcmp ogt double %est_t_d, %min_t_d
  %t_cl0 = select i1 %t_gt, double %est_t_d, double %min_t_d
  %t_cl = select i1 %t_hi, double 125829120.0, double %t_cl0
  %tcap_est = fptosi double %t_cl to i32
  %tcap_e64 = zext i32 %tcap_est to i64
  %ib_est = mul i64 %tcap_e64, 12
  %out_I_e = call ptr @lml_alloc(i64 %ib_est)
  %oi_e_null = icmp eq ptr %out_I_e, null
  %oi_can_fb = icmp sgt i32 %tcap_est, %min_t
  %oi_fb = and i1 %oi_e_null, %oi_can_fb
  br i1 %oi_fb, label %alloc_I_fb, label %alloc_ht

alloc_I_fb:
  %min_t64 = zext i32 %min_t to i64
  %ib_fb = mul i64 %min_t64, 12
  %out_I_fb = call ptr @lml_alloc(i64 %ib_fb)
  br label %alloc_ht

alloc_ht:
  %out_I0 = phi ptr [ %out_I_e, %est_alloc ], [ %out_I_fb, %alloc_I_fb ]
  %tcap0 = phi i32 [ %tcap_est, %est_alloc ], [ %min_t, %alloc_I_fb ]
  %oi_bad = icmp eq ptr %out_I0, null
  br i1 %oi_bad, label %oom_early, label %do_alloc_ht

do_alloc_ht:
  ; 2. Pre-size packed 16-byte EdgeSplit HT (demand-zeroed via lml_alloc_zero):
  ;    next_pow2(clamp(est_tris * 2.0, max(64, orig_nv * 2), 128 Mi)) with fallback to orig_nv * 2
  %nv64_0 = sext i32 %orig_nv to i64
  %ht_min_raw = shl i64 %nv64_0, 1
  %ht_min_sm = icmp ult i64 %ht_min_raw, 64
  %ht_min_req = select i1 %ht_min_sm, i64 64, i64 %ht_min_raw
  %ht_min_cap = call i64 @disp_next_pow2(i64 %ht_min_req)
  %ht_min_d = uitofp i64 %ht_min_req to double
  %est_ht_d = fmul double %est_tris, 2.0
  %ht_hi = fcmp oge double %est_ht_d, 134217728.0 ; 128 << 20
  %ht_gt = fcmp ogt double %est_ht_d, %ht_min_d
  %ht_cl0 = select i1 %ht_gt, double %est_ht_d, double %ht_min_d
  %ht_cl = select i1 %ht_hi, double 134217728.0, double %ht_cl0
  %ht_req = fptoui double %ht_cl to i64
  %ht_cap_e = call i64 @disp_next_pow2(i64 %ht_req)
  %ht_b_e = shl i64 %ht_cap_e, 4 ; 16 bytes per DispEdgeSlot
  %ht_s_e = call ptr @lml_alloc_zero(i64 %ht_b_e)
  %ht_e_null = icmp eq ptr %ht_s_e, null
  %ht_can_fb = icmp ugt i64 %ht_cap_e, %ht_min_cap
  %ht_fb = and i1 %ht_e_null, %ht_can_fb
  br i1 %ht_fb, label %alloc_ht_fb, label %chk_ht

alloc_ht_fb:
  %ht_b_fb = shl i64 %ht_min_cap, 4
  %ht_s_fb = call ptr @lml_alloc_zero(i64 %ht_b_fb)
  br label %chk_ht

chk_ht:
  %ht_s0 = phi ptr [ %ht_s_e, %do_alloc_ht ], [ %ht_s_fb, %alloc_ht_fb ]
  %ht_cap0 = phi i64 [ %ht_cap_e, %do_alloc_ht ], [ %ht_min_cap, %alloc_ht_fb ]
  %ht_bad = icmp eq ptr %ht_s0, null
  br i1 %ht_bad, label %oom_alloc, label %pregrow_verts

oom_alloc:
  call void @lml_free(ptr %out_I0)
  call void @lml_free(ptr %ht_s0)
  ret i32 0

pregrow_verts:
  ; 3. Pre-grow P, N, UV ONCE before refine to orig_nv + min(est_tris * 0.875, 60 Mi)
  %est_av_d = fmul double %est_tris, 0.875
  %av_pos = fcmp ogt double %est_av_d, 0.0
  %av_hi = fcmp oge double %est_av_d, 62914560.0 ; 60 << 20
  %av_cl0 = select i1 %av_pos, double %est_av_d, double 0.0
  %av_cl = select i1 %av_hi, double 62914560.0, double %av_cl0
  %add_v = fptosi double %av_cl to i32
  %add_v64 = zext i32 %add_v to i64
  %vcap_sum = add i64 %nv64_0, %add_v64
  %vcap_hi = icmp ugt i64 %vcap_sum, 1073741824 ; 1 << 30
  %vcap_c64 = select i1 %vcap_hi, i64 1073741824, i64 %vcap_sum
  %vcap_want = trunc i64 %vcap_c64 to i32
  %do_vg = icmp sgt i32 %vcap_want, %orig_nv
  br i1 %do_vg, label %vg_P, label %init_state

vg_P:
  %vp_bytes = mul i64 %vcap_c64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %vu_bytes = mul i64 %vcap_c64, ptrtoint (ptr getelementptr (%struct.Vec2f, ptr null, i32 1) to i64)
  %pg_P = call ptr @lml_realloc(ptr %orig_P, i64 %vp_bytes)
  %pg_P_ok = icmp ne ptr %pg_P, null
  br i1 %pg_P_ok, label %vg_N, label %init_state

vg_N:
  %pg_N = call ptr @lml_realloc(ptr %cur_N0, i64 %vp_bytes)
  %pg_N_ok = icmp ne ptr %pg_N, null
  br i1 %pg_N_ok, label %vg_U, label %init_state

vg_U:
  %pg_U = call ptr @lml_realloc(ptr %orig_UV, i64 %vu_bytes)
  %pg_U_ok = icmp ne ptr %pg_U, null
  %vcap_fin = select i1 %pg_U_ok, i32 %vcap_want, i32 %orig_nv
  %u_fin = select i1 %pg_U_ok, ptr %pg_U, ptr %orig_UV
  br label %init_state

init_state:
  %init_P = phi ptr [ %orig_P, %pregrow_verts ], [ %orig_P, %vg_P ], [ %pg_P, %vg_N ], [ %pg_P, %vg_U ]
  %init_N = phi ptr [ %cur_N0, %pregrow_verts ], [ %cur_N0, %vg_P ], [ %cur_N0, %vg_N ], [ %pg_N, %vg_U ]
  %init_U = phi ptr [ %orig_UV, %pregrow_verts ], [ %orig_UV, %vg_P ], [ %orig_UV, %vg_N ], [ %u_fin, %vg_U ]
  %init_vc = phi i32 [ %orig_nv, %pregrow_verts ], [ %orig_nv, %vg_P ], [ %orig_nv, %vg_N ], [ %vcap_fin, %vg_U ]

  %sf0 = getelementptr %struct.DispState, ptr %st, i64 0, i32 0
  %sf1 = getelementptr %struct.DispState, ptr %st, i64 0, i32 1
  %sf2 = getelementptr %struct.DispState, ptr %st, i64 0, i32 2
  %sf3 = getelementptr %struct.DispState, ptr %st, i64 0, i32 3
  %sf4 = getelementptr %struct.DispState, ptr %st, i64 0, i32 4
  %sf5 = getelementptr %struct.DispState, ptr %st, i64 0, i32 5
  %sf6 = getelementptr %struct.DispState, ptr %st, i64 0, i32 6
  %sf7 = getelementptr %struct.DispState, ptr %st, i64 0, i32 7
  %sf8 = getelementptr %struct.DispState, ptr %st, i64 0, i32 8
  %sf9 = getelementptr %struct.DispState, ptr %st, i64 0, i32 9
  %sf10 = getelementptr %struct.DispState, ptr %st, i64 0, i32 10
  %sf11 = getelementptr %struct.DispState, ptr %st, i64 0, i32 11
  store ptr %init_P, ptr %sf0, align 8
  store ptr %init_N, ptr %sf1, align 8
  store ptr %init_U, ptr %sf2, align 8
  store i32 %orig_nv, ptr %sf3, align 4
  store i32 %init_vc, ptr %sf4, align 4
  store ptr %out_I0, ptr %sf5, align 8
  store i32 0, ptr %sf6, align 4
  store i32 %tcap0, ptr %sf7, align 4
  store ptr %ht_s0, ptr %sf8, align 8
  store i64 %ht_cap0, ptr %sf9, align 8
  store i64 0, ptr %sf10, align 8
  store i32 0, ptr %sf11, align 4

  store [33 x %struct.DispOrder] zeroinitializer, ptr %levels, align 8
  %mapped = call i1 @pbrt_tri_has_faces(ptr %mesh)
  br i1 %mapped, label %alloc_ends, label %unmapped
alloc_ends:
  %root_count = zext i32 %orig_nt to i64
  %ends_bytes = shl i64 %root_count, 2
  %ends_raw = call ptr @lml_alloc(i64 %ends_bytes)
  br label %choose
unmapped:
  br label %choose
choose:
  %ends = phi ptr [ %ends_raw, %alloc_ends ], [ null, %unmapped ]
  %no_ends = icmp eq ptr %ends, null
  %missing_ends = and i1 %mapped, %no_ends
  br i1 %missing_ends, label %refine_oom, label %choose_method
choose_method:
  ; Use level-synchronous parallel BFS when est_tris >= 8192 and >1 thread available
  %nth_r = call i32 @lml_parallel_num_threads()
  %mt_r = icmp sgt i32 %nth_r, 1
  %big_r = fcmp oge double %est_tris, 8192.0
  %use_bfs = and i1 %mt_r, %big_r
  br i1 %use_bfs, label %run_bfs, label %run_dfs

run_bfs:
  %bfs_ok = call i32 @disp_refine_bfs(ptr %st, ptr %levels, ptr %old_I, i32 %orig_nv, i32 %orig_nt, ptr %ctm, float %edge_length)
  %bfs_good = icmp ne i32 %bfs_ok, 0
  br i1 %bfs_good, label %bfs_done_ld, label %refine_oom

bfs_done_ld:
  %P_bfs = load ptr, ptr %sf0, align 8
  %I_bfs = load ptr, ptr %sf5, align 8
  %nt_bfs = load i32, ptr %sf6, align 4
  br label %refine_done

run_dfs:
  %old_nt64 = sext i32 %orig_nt to i64
  br label %tri_loop

tri_loop:
  %ti = phi i64 [ 0, %run_dfs ], [ %ti1, %tri_advance ]
  %P_tri = phi ptr [ %init_P, %run_dfs ], [ %P_tri_end, %tri_advance ]
  %I_tri = phi ptr [ %out_I0, %run_dfs ], [ %I_tri_end, %tri_advance ]
  %nt_tri = phi i32 [ 0, %run_dfs ], [ %nt_tri_end, %tri_advance ]
  %tc_tri = phi i32 [ %tcap0, %run_dfs ], [ %tc_tri_end, %tri_advance ]
  %ti_done = icmp sge i64 %ti, %old_nt64
  br i1 %ti_done, label %refine_done, label %tri_seed

tri_seed:
  %t3 = mul nuw nsw i64 %ti, 3
  %t3_1 = add nuw nsw i64 %t3, 1
  %t3_2 = add nuw nsw i64 %t3, 2
  %ip0 = getelementptr inbounds i32, ptr %old_I, i64 %t3
  %ip1 = getelementptr inbounds i32, ptr %old_I, i64 %t3_1
  %ip2 = getelementptr inbounds i32, ptr %old_I, i64 %t3_2
  %sv0 = load i32, ptr %ip0, align 4
  %sv1 = load i32, ptr %ip1, align 4
  %sv2 = load i32, ptr %ip2, align 4
  %ok_sv0 = icmp ult i32 %sv0, %orig_nv
  %ok_sv1 = icmp ult i32 %sv1, %orig_nv
  %ok_sv2 = icmp ult i32 %sv2, %orig_nv
  %ok_sv01 = and i1 %ok_sv0, %ok_sv1
  %ok_sv = and i1 %ok_sv01, %ok_sv2
  br i1 %ok_sv, label %push_seed, label %tri_next

push_seed:
  %s0_0 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 0, i64 0
  %s0_1 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 0, i64 1
  %s0_2 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 0, i64 2
  %s0_3 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 0, i64 3
  store i32 %sv0, ptr %s0_0, align 4
  store i32 %sv1, ptr %s0_1, align 4
  store i32 %sv2, ptr %s0_2, align 4
  store i32 0, ptr %s0_3, align 4
  br label %dfs_loop

dfs_loop:
  %sp = phi i32 [ 1, %push_seed ], [ %sp_next, %dfs_next ]
  %P_cur = phi ptr [ %P_tri, %push_seed ], [ %P_next, %dfs_next ]
  %I_cur = phi ptr [ %I_tri, %push_seed ], [ %I_next, %dfs_next ]
  %nt_cur = phi i32 [ %nt_tri, %push_seed ], [ %nt_next, %dfs_next ]
  %tc_cur = phi i32 [ %tc_tri, %push_seed ], [ %tc_next, %dfs_next ]
  %sp_empty = icmp sle i32 %sp, 0
  br i1 %sp_empty, label %tri_next, label %dfs_pop

dfs_pop:
  %sp_pop = sub nuw nsw i32 %sp, 1
  %sp64 = zext nneg i32 %sp_pop to i64
  %qp0 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sp64, i64 0
  %qp1 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sp64, i64 1
  %qp2 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sp64, i64 2
  %qp3 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sp64, i64 3
  %v0 = load i32, ptr %qp0, align 4
  %v1 = load i32, ptr %qp1, align 4
  %v2 = load i32, ptr %qp2, align 4
  %dep = load i32, ptr %qp3, align 4

  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %v2_64 = zext i32 %v2 to i64
  %pp0 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v0_64
  %pp1 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v1_64
  %pp2 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v2_64
  %p0 = load %struct.Vec3f, ptr %pp0, align 4
  %p1 = load %struct.Vec3f, ptr %pp1, align 4
  %p2 = load %struct.Vec3f, ptr %pp2, align 4

  %edge_index = call i32 @disp_split_index(ptr %ctm, %struct.Vec3f %p0, %struct.Vec3f %p1, %struct.Vec3f %p2, float %edge_length)
  %do_s0 = icmp sge i32 %edge_index, 0
  %dep_ok = icmp slt i32 %dep, 32
  %can_push = icmp slt i32 %sp_pop, 254
  %lim_ok = and i1 %dep_ok, %can_push
  %do_split = and i1 %do_s0, %lim_ok
  br i1 %do_split, label %dfs_split, label %dfs_emit

dfs_emit:
  %need_t0 = icmp sge i32 %nt_cur, %tc_cur
  %need_t = call i1 @llvm.expect.i1(i1 %need_t0, i1 false)
  br i1 %need_t, label %dfs_emit_grow, label %dfs_emit_put

dfs_emit_grow:
  store i32 %nt_cur, ptr %sf6, align 4
  %gt_ok = call i32 @disp_grow_tris(ptr %st)
  %gt_bad = icmp eq i32 %gt_ok, 0
  br i1 %gt_bad, label %refine_oom, label %dfs_emit_reload

dfs_emit_reload:
  %I_grow = load ptr, ptr %sf5, align 8
  %tc_grow = load i32, ptr %sf7, align 4
  br label %dfs_emit_put

dfs_emit_put:
  %I_em = phi ptr [ %I_cur, %dfs_emit ], [ %I_grow, %dfs_emit_reload ]
  %tc_em = phi i32 [ %tc_cur, %dfs_emit ], [ %tc_grow, %dfs_emit_reload ]
  %nt64_e = sext i32 %nt_cur to i64
  %eo0 = mul nsw i64 %nt64_e, 3
  %eo1 = add nsw i64 %eo0, 1
  %eo2 = add nsw i64 %eo0, 2
  %ep0 = getelementptr inbounds i32, ptr %I_em, i64 %eo0
  %ep1 = getelementptr inbounds i32, ptr %I_em, i64 %eo1
  %ep2 = getelementptr inbounds i32, ptr %I_em, i64 %eo2
  store i32 %v0, ptr %ep0, align 4
  store i32 %v1, ptr %ep1, align 4
  store i32 %v2, ptr %ep2, align 4
  %nt_em = add nuw nsw i32 %nt_cur, 1
  br label %dfs_next

dfs_split:
  ; Exact pbrt-v4 longest-edge ordering (v[0], v[1]) is longest edge:
  %pick01 = icmp eq i32 %edge_index, 0
  %pick12 = icmp eq i32 %edge_index, 1
  %va0 = select i1 %pick12, i32 %v1, i32 %v2
  %vb0 = select i1 %pick12, i32 %v2, i32 %v0
  %vc0 = select i1 %pick12, i32 %v0, i32 %v1
  %a = select i1 %pick01, i32 %v0, i32 %va0
  %b = select i1 %pick01, i32 %v1, i32 %vb0
  %c = select i1 %pick01, i32 %v2, i32 %vc0

  %vmid = call i32 @disp_get_or_split_edge(ptr %st, i32 %a, i32 %b)
  %vm_bad0 = icmp slt i32 %vmid, 0
  %vm_bad = call i1 @llvm.expect.i1(i1 %vm_bad0, i1 false)
  br i1 %vm_bad, label %refine_oom, label %dfs_push2

dfs_push2:
  %P_sp = load ptr, ptr %sf0, align 8
  %dep1 = add nuw nsw i32 %dep, 1
  ; Push right child (vmid, b, c) then left child (a, vmid, c) so left is popped first (exact v4 DFS order)
  store i32 %vmid, ptr %qp0, align 4
  store i32 %b, ptr %qp1, align 4
  store i32 %c, ptr %qp2, align 4
  store i32 %dep1, ptr %qp3, align 4
  %sp_hi = add nuw nsw i32 %sp_pop, 1
  %sph64 = zext nneg i32 %sp_hi to i64
  %hp0 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sph64, i64 0
  %hp1 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sph64, i64 1
  %hp2 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sph64, i64 2
  %hp3 = getelementptr inbounds [256 x [4 x i32]], ptr %stk, i64 0, i64 %sph64, i64 3
  store i32 %a, ptr %hp0, align 4
  store i32 %vmid, ptr %hp1, align 4
  store i32 %c, ptr %hp2, align 4
  store i32 %dep1, ptr %hp3, align 4
  %sp_p2 = add nuw nsw i32 %sp_pop, 2
  br label %dfs_next

dfs_next:
  %sp_next = phi i32 [ %sp_pop, %dfs_emit_put ], [ %sp_p2, %dfs_push2 ]
  %P_next = phi ptr [ %P_cur, %dfs_emit_put ], [ %P_sp, %dfs_push2 ]
  %I_next = phi ptr [ %I_em, %dfs_emit_put ], [ %I_cur, %dfs_push2 ]
  %nt_next = phi i32 [ %nt_em, %dfs_emit_put ], [ %nt_cur, %dfs_push2 ]
  %tc_next = phi i32 [ %tc_em, %dfs_emit_put ], [ %tc_cur, %dfs_push2 ]
  br label %dfs_loop

tri_next:
  %P_tri_end = phi ptr [ %P_tri, %tri_seed ], [ %P_cur, %dfs_loop ]
  %I_tri_end = phi ptr [ %I_tri, %tri_seed ], [ %I_cur, %dfs_loop ]
  %nt_tri_end = phi i32 [ %nt_tri, %tri_seed ], [ %nt_cur, %dfs_loop ]
  %tc_tri_end = phi i32 [ %tc_tri, %tri_seed ], [ %tc_cur, %dfs_loop ]
  br i1 %mapped, label %record_end, label %tri_advance
record_end:
  %endp = getelementptr i32, ptr %ends, i64 %ti
  store i32 %nt_tri_end, ptr %endp, align 4
  br label %tri_advance
tri_advance:
  %ti1 = add nuw nsw i64 %ti, 1
  br label %tri_loop

refine_oom:
  call void @disp_free_order(ptr %levels, ptr %ends)
  %ok_ht = load ptr, ptr %sf8, align 8
  %ok_oi = load ptr, ptr %sf5, align 8
  %ok_P = load ptr, ptr %sf0, align 8
  %ok_N = load ptr, ptr %sf1, align 8
  %ok_U = load ptr, ptr %sf2, align 8
  call void @lml_free(ptr %ok_ht)
  call void @lml_free(ptr %ok_oi)
  ; Keep original nv, nt, old_I, and valid reallocated vertex buffers
  store ptr %ok_P, ptr %mf2, align 8
  store ptr %ok_N, ptr %mf3, align 8
  store ptr %ok_U, ptr %mf4, align 8
  ret i32 0

refine_done:
  %P_fin = phi ptr [ %P_tri, %tri_loop ], [ %P_bfs, %bfs_done_ld ]
  %I_fin = phi ptr [ %I_tri, %tri_loop ], [ %I_bfs, %bfs_done_ld ]
  %nt_fin = phi i32 [ %nt_tri, %tri_loop ], [ %nt_bfs, %bfs_done_ld ]
  ; Free edge-split hash map & old index buffer immediately to drop peak RAM
  %fin_ht = load ptr, ptr %sf8, align 8
  call void @lml_free(ptr %fin_ht)
  store ptr null, ptr %sf8, align 8
  %ordered = call ptr @disp_finish_order(ptr %mesh, ptr %levels, ptr %ends, ptr %I_fin, i32 %nt_fin)
  %no_order = icmp eq ptr %ordered, null
  br i1 %no_order, label %refine_oom, label %ordered_done
ordered_done:
  call void @disp_free_order(ptr %levels, ptr %ends)
  call void @lml_free(ptr %old_I)

  %fin_N = load ptr, ptr %sf1, align 8
  %fin_U = load ptr, ptr %sf2, align 8
  %fin_nv = load i32, ptr %sf3, align 4

  store i32 %fin_nv, ptr %mf0, align 4
  store i32 %nt_fin, ptr %mf1, align 4
  store ptr %P_fin, ptr %mf2, align 8
  store ptr %fin_N, ptr %mf3, align 8
  store ptr %fin_U, ptr %mf4, align 8
  store ptr %ordered, ptr %mf5, align 8
  ret i32 1
}

; Stage 2: Parallel texture evaluation P[i] += d * N[i] across all vertices (call on main thread -> all cores!)
define dso_local void @pbrt_displace_mesh_eval(ptr %mesh, ptr %textures, i32 %disp_tid) nounwind {
entry:
  %ec = alloca %struct.DispEvalCtx, align 8
  %b0 = icmp eq ptr %mesh, null
  %b1 = icmp eq ptr %textures, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %done, label %ld

ld:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %nv = load i32, ptr %mf0, align 4
  %P = load ptr, ptr %mf2, align 8
  %N = load ptr, ptr %mf3, align 8
  %U = load ptr, ptr %mf4, align 8
  %ok0 = icmp sgt i32 %nv, 0
  %ok1 = icmp ne ptr %P, null
  %ok2 = icmp ne ptr %N, null
  %ok3 = icmp ne ptr %U, null
  %c0 = and i1 %ok0, %ok1
  %c1 = and i1 %ok2, %ok3
  %ok = and i1 %c0, %c1
  br i1 %ok, label %run, label %done

run:
  %e0 = getelementptr %struct.DispEvalCtx, ptr %ec, i64 0, i32 0
  %e1 = getelementptr %struct.DispEvalCtx, ptr %ec, i64 0, i32 1
  %e2 = getelementptr %struct.DispEvalCtx, ptr %ec, i64 0, i32 2
  %e3 = getelementptr %struct.DispEvalCtx, ptr %ec, i64 0, i32 3
  %e4 = getelementptr %struct.DispEvalCtx, ptr %ec, i64 0, i32 4
  store ptr %P, ptr %e0, align 8
  store ptr %N, ptr %e1, align 8
  store ptr %U, ptr %e2, align 8
  store ptr %textures, ptr %e3, align 8
  store i32 %disp_tid, ptr %e4, align 4
  %nv64 = sext i32 %nv to i64
  %use_par = icmp sge i64 %nv64, 4096
  br i1 %use_par, label %par, label %seq

par:
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 4096, ptr @disp_eval_worker, ptr %ec)
  ret void

seq:
  call void @disp_eval_worker(i64 0, i64 %nv64, i32 0, ptr %ec)
  ret void

done:
  ret void
}

; Stage 3: Zero N and accumulate unit face normals per triangle (parallelizable across distinct meshes!)
define dso_local void @pbrt_displace_mesh_accum_normals(ptr %mesh) nounwind {
entry:
  %m_null = icmp eq ptr %mesh, null
  br i1 %m_null, label %done, label %ld

ld:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %nv = load i32, ptr %mf0, align 4
  %nt = load i32, ptr %mf1, align 4
  %P = load ptr, ptr %mf2, align 8
  %N = load ptr, ptr %mf3, align 8
  %I = load ptr, ptr %mf5, align 8
  %ok0 = icmp sgt i32 %nv, 0
  %ok1 = icmp ne ptr %P, null
  %ok2 = icmp ne ptr %N, null
  %ok3 = icmp ne ptr %I, null
  %c0 = and i1 %ok0, %ok1
  %c1 = and i1 %ok2, %ok3
  %ok = and i1 %c0, %c1
  br i1 %ok, label %run, label %done

run:
  call void @pbrt_displacement_accum_normals(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt)
  ret void

done:
  ret void
}

; Stage 4: Fused parallel normalize(N) + CTM transform(P, N) in a single pass across all cores!
define dso_local void @pbrt_displace_mesh_norm_xform(ptr %mesh, ptr %ctm) nounwind {
entry:
  %nc = alloca %struct.DispNormCtx, align 8
  %m_null = icmp eq ptr %mesh, null
  br i1 %m_null, label %done, label %ld

ld:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %nv = load i32, ptr %mf0, align 4
  %P = load ptr, ptr %mf2, align 8
  %N = load ptr, ptr %mf3, align 8
  %v_ok = icmp sgt i32 %nv, 0
  br i1 %v_ok, label %chk_ctm, label %done

chk_ctm:
  %has_c = icmp ne ptr %ctm, null
  br i1 %has_c, label %do_fused, label %do_norm_only

do_fused:
  call void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm, i1 true)
  ret void

do_norm_only:
  %has_n = icmp ne ptr %N, null
  br i1 %has_n, label %run_norm, label %done

run_norm:
  store ptr %N, ptr %nc, align 8
  %nv64 = sext i32 %nv to i64
  %use_par = icmp sge i64 %nv64, 4096
  br i1 %use_par, label %norm_par, label %norm_seq

norm_par:
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 4096, ptr @disp_norm_worker, ptr %nc)
  ret void

norm_seq:
  call void @disp_norm_worker(i64 0, i64 %nv64, i32 0, ptr %nc)
  ret void

done:
  ret void
}

; Apply CTM transform to mesh P/N in parallel (for skipped or OOM meshes)
define dso_local void @pbrt_displace_mesh_apply_ctm(ptr %mesh, ptr %ctm) nounwind {
entry:
  %b0 = icmp eq ptr %mesh, null
  %b1 = icmp eq ptr %ctm, null
  %skip = or i1 %b0, %b1
  br i1 %skip, label %done, label %ld

ld:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %nv = load i32, ptr %mf0, align 4
  %P = load ptr, ptr %mf2, align 8
  %N = load ptr, ptr %mf3, align 8
  call void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm, i1 false)
  ret void

done:
  ret void
}

; Stage 2-4 convenience wrapper for single-mesh finish after pbrt_displace_mesh_refine
define dso_local void @pbrt_displace_mesh_finish(ptr %mesh, ptr %ctm, ptr %textures, i32 %n_textures, i32 %disp_tid, i32 %stage1_rc) nounwind {
entry:
  %is_ref = icmp eq i32 %stage1_rc, 1
  br i1 %is_ref, label %do_ref, label %do_ctm

do_ref:
  call void @pbrt_displace_mesh_eval(ptr %mesh, ptr %textures, i32 %disp_tid)
  call void @pbrt_displace_mesh_accum_normals(ptr %mesh)
  call void @pbrt_displace_mesh_norm_xform(ptr %mesh, ptr %ctm)
  ret void

do_ctm:
  call void @pbrt_displace_mesh_apply_ctm(ptr %mesh, ptr %ctm)
  ret void
}

; Public entrypoint: Displace a PbrtTriMesh in-place matching pbrt-v4 TriQuadMesh::Displace / Refine.
; If ctm != null, edge distances are measured in render space (ctm * edge), displacement & normal
; recomputation run in object space (matching pbrt-v4), and final P/N are transformed by ctm.
; If ctm == null, P/N are assumed already in render space.
; Returns 1 on success (or graceful skip), 0 on OOM (leaving original mesh valid and transformed).
define dso_local i32 @pbrt_displace_mesh(ptr %mesh, ptr %ctm, ptr %textures, i32 %n_textures, i32 %disp_tid, float %edge_length) nounwind {
entry:
  %rc = call i32 @pbrt_displace_mesh_refine(ptr %mesh, ptr %ctm, ptr %textures, i32 %n_textures, i32 %disp_tid, float %edge_length)
  call void @pbrt_displace_mesh_finish(ptr %mesh, ptr %ctm, ptr %textures, i32 %n_textures, i32 %disp_tid, i32 %rc)
  %ok = icmp ne i32 %rc, 0
  %res = select i1 %ok, i32 1, i32 0
  ret i32 %res
}
