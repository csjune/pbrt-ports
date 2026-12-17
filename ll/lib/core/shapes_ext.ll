; lib/core/shapes_ext.ll -- Phase 6 extended shapes:
;   1. BilinearPatch (PbrtShape kind=3): exact Ramsey et al. quadratic intersection,
;      world bounds, surface area, shading normal & UV interpolation.
;   2. LoopSubdiv (@pbrt_loopsubdiv_build): Loop subdivision surface tessellator
;      with Warren interior vertex weights & boundary rules, emitting PbrtTriMesh buffers.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}

; Stored in PbrtShape.extra_ptr when kind == 3 (world-space control points)
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 0..3: p00, p01, p10, p11
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ; 4..7: n00, n01, n10, n11
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, ; 8..11: uv00, uv01, uv10, uv11
  i32, i32                                                    ; 12: has_n, 13: has_uv
}

; 64-byte 1-cache-line hot bilinear patch record for CWBVH8 leaf-order cache locality:
;  0: p00, 1: p10, 2: p01, 3: p11 (48B)
;  4: shape_id (index in PbrtBVH.shapes[]), 5: alpha_tex_id (-1=opaque, >=0=tex id),
;  6: face_index, 7: flags (bit 0=has_uv, bit 1=flip_n, bit 2=has_n) (16B)
%struct.HotBLP = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  i32, i32, i32, i32
}

; LoopSubdiv edge table entry
%struct.SubdivEdge = type { i32, i32, i32, i32, i32 } ; 0:v0, 1:v1, 2:opp0, 3:opp1 (-1 if boundary), 4:mid_idx

; Must match lib/scene/scene.ll & parser.ll
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }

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
%struct.DispXformCtx = type { ptr, ptr, ptr }
%struct.DispAccumCtx = type { ptr, ptr, ptr, i32, i32 }
; Parallel BFS displacement refinement structs (modeled on v4o/c level-synchronous BFS)
%struct.BfsSplitTri = type { i32, i32, i32 }
%struct.BfsNewEdge = type { i32, i32, i32 }
%struct.BfsNewEdgeVec = type { ptr, i64, i64 }
%struct.BfsRehashCtx = type { ptr, ptr, i64 }
; 0:chunk_start(i64*), 1:cur_tris(i32*), 2:pts(Vec3f*), 3:splits(BfsSplitTri*),
; 4:chunk_done(i64*), 5:chunk_split(i64*), 6:has_ctm(i32), 7:force_stop(i32),
; 8:m00..16:m22(float), 17:max_d2(float),
; 18:out_tris(i32*), 19:done_off(i64*),
; 20:ht(DispEdgeSlot*), 21:ht_mask(i64), 22:split_slots(i32*), 23:chunk_new_edges(BfsNewEdgeVec*), 24:oom_flag(i32),
; 25:p_data(Vec3f*), 26:n_data(Vec3f*), 27:uv_data(Vec2f*), 28:base_vert(i64), 29:new_vert_off(i64*),
; 30:next_tris(i32*), 31:split_off(i64*)
%struct.BfsLevelCtx = type {
  ptr, ptr, ptr, ptr,
  ptr, ptr, i32, i32,
  float, float, float, float, float, float, float, float, float, float,
  ptr, ptr,
  ptr, i64, ptr, ptr, i32,
  ptr, ptr, ptr, i64, ptr,
  ptr, ptr
}

declare ptr @lml_alloc(i64)
declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare double @llvm.sqrt.f64(double)
declare double @llvm.fabs.f64(double)
declare i1 @llvm.expect.i1(i1, i1)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Frame @pbrt_frame_from_z(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f) memory(none)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)
declare float @pbrt_gamma(i32) memory(none)
declare float @pbrt_proc_tex_eval_float_face(ptr readonly captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32) memory(read)

; ============================================================================
; BilinearPatch: Bounds, Area, Exact Intersection
; ============================================================================

define internal float @ext_lerpf(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %d = fsub contract nsz float %b, %a
  %r = call contract nsz float @llvm.fmuladd.f32(float %t, float %d, float %a)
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

define dso_local float @pbrt_bilinear_area(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %d = load ptr, ptr %ep, align 8
  %bad = icmp eq ptr %d, null
  br i1 %bad, label %ret0, label %comp
ret0:
  ret float 0.0
comp:
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %p00 = load %struct.Vec3f, ptr %f0, align 4
  %p01 = load %struct.Vec3f, ptr %f1, align 4
  %p10 = load %struct.Vec3f, ptr %f2, align 4
  %p11 = load %struct.Vec3f, ptr %f3, align 4
  ; pbrt-v4 sums half the lengths of the crossed diagonals on a 3x3
  ; grid. For a bilinear surface that is exactly the midpoint Jacobian
  ; of each cell times 1/9. Only used for power / light selection.
  %B = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %C = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %E = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %D = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %E, %struct.Vec3f %B)
  br label %cells
cells:
  %i = phi i32 [ 0, %comp ], [ %next, %cells ]
  %sum = phi float [ 0.0, %comp ], [ %acc, %cells ]
  %x = udiv i32 %i, 3
  %y = urem i32 %i, 3
  %xf = uitofp i32 %x to float
  %yf = uitofp i32 %y to float
  %xc = fadd float %xf, 0.5
  %yc = fadd float %yf, 0.5
  %u = fdiv float %xc, 3.0
  %v = fdiv float %yc, 3.0
  %ud = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %D, float %u)
  %vd = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %D, float %v)
  %dpdu = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %B, %struct.Vec3f %vd)
  %dpdv = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %C, %struct.Vec3f %ud)
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %cross)
  %acc = fadd float %sum, %len
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 9
  br i1 %more, label %cells, label %done
done:
  %area = fdiv float %acc, 9.0
  ret float %area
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

  %p0_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %rv_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %sw_p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %face_f = load float, ptr %p0_p, align 4
  %face_idx = bitcast float %face_f to i32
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

; Core analytic ray-bilinear-patch intersection using prebuilt ray-aligned Frame:
; Returns 0, 1, or 2 valid hits sorted in ascending t into out_t2[0..1], out_u2[0..1], out_v2[0..1].
define internal i32 @bilinear_solve_pts_frame(%struct.Vec3f %p00w, %struct.Vec3f %p10w, %struct.Vec3f %p01w, %struct.Vec3f %p11w, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Frame %fr, float %rd_len, float %tmax, ptr writeonly captures(none) %out_t2, ptr writeonly captures(none) %out_u2, ptr writeonly captures(none) %out_v2) nounwind memory(argmem: write) {
entry:
  ; Project (p - ro) into ray-aligned local frame (ray is +z axis from origin)
  %d00 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p00w, %struct.Vec3f %ro)
  %d01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01w, %struct.Vec3f %ro)
  %d10 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10w, %struct.Vec3f %ro)
  %d11 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11w, %struct.Vec3f %ro)
  %q00 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %d00)
  %q01 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %d01)
  %q10 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %d10)
  %q11 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %d11)

  ; 2D projected coordinates (x, y) and depth z in double precision
  %x00f = extractvalue %struct.Vec3f %q00, 0
  %y00f = extractvalue %struct.Vec3f %q00, 1
  %z00f = extractvalue %struct.Vec3f %q00, 2
  %x01f = extractvalue %struct.Vec3f %q01, 0
  %y01f = extractvalue %struct.Vec3f %q01, 1
  %z01f = extractvalue %struct.Vec3f %q01, 2
  %x10f = extractvalue %struct.Vec3f %q10, 0
  %y10f = extractvalue %struct.Vec3f %q10, 1
  %z10f = extractvalue %struct.Vec3f %q10, 2
  %x11f = extractvalue %struct.Vec3f %q11, 0
  %y11f = extractvalue %struct.Vec3f %q11, 1
  %z11f = extractvalue %struct.Vec3f %q11, 2

  %ax00 = fpext float %x00f to double
  %ay00 = fpext float %y00f to double
  %az00 = fpext float %z00f to double
  %ax01 = fpext float %x01f to double
  %ay01 = fpext float %y01f to double
  %az01 = fpext float %z01f to double
  %ax10 = fpext float %x10f to double
  %ay10 = fpext float %y10f to double
  %az10 = fpext float %z10f to double
  %ax11 = fpext float %x11f to double
  %ay11 = fpext float %y11f to double
  %az11 = fpext float %z11f to double

  ; Edge vectors at v=0: e0(u) = q00 + u*(q10 - q00); at v=1: e1(u) = q01 + u*(q11 - q01)
  ; Ray passes through origin (0,0) in XY iff det(e0(u), e1(u)) = 0
  %Bx = fsub double %ax10, %ax00
  %By = fsub double %ay10, %ay00
  %Dx = fsub double %ax11, %ax01
  %Dy = fsub double %ay11, %ay01

  %qa0 = fmul double %Bx, %Dy
  %qa1 = fmul double %By, %Dx
  %qa = fsub double %qa0, %qa1

  %qb0 = fmul double %ax00, %Dy
  %qb1 = fmul double %ay00, %Dx
  %qb2 = fsub double %qb0, %qb1
  %qb3 = fmul double %Bx, %ay01
  %qb4 = fmul double %By, %ax01
  %qb5 = fsub double %qb3, %qb4
  %qb = fadd double %qb2, %qb5

  %qc0 = fmul double %ax00, %ay01
  %qc1 = fmul double %ay00, %ax01
  %qc = fsub double %qc0, %qc1

  %disc0 = fmul double %qb, %qb
  %ac4 = fmul double 4.0, %qa
  %ac4c = fmul double %ac4, %qc
  %disc = fsub double %disc0, %ac4c
  %neg_d = fcmp ult double %disc, 0.0
  br i1 %neg_d, label %miss, label %solve_u

solve_u:
  %abs_qa = call double @llvm.sqrt.f64(double %disc) ; rdisc
  %aqa = call double @llvm.fabs.f64(double %qa)
  %aqb = call double @llvm.fabs.f64(double %qb)
  %aqc = call double @llvm.fabs.f64(double %qc)
  %sbc = fadd double %aqb, %aqc
  %qa_eps = fmul double 1.0e-12, %sbc
  %qa_lin = fcmp ule double %aqa, %qa_eps
  br i1 %qa_lin, label %lin_u, label %quad_u

lin_u:
  %qb_eps = fmul double 1.0e-15, %aqc
  %qb_z = fcmp ule double %aqb, %qb_eps
  br i1 %qb_z, label %miss, label %lin_u_ok
lin_u_ok:
  %nqc = fneg double %qc
  %ul = fdiv double %nqc, %qb
  br label %test_roots

quad_u:
  %qb_neg = fcmp olt double %qb, 0.0
  %bmr = fsub double %qb, %abs_qa
  %bpr = fadd double %qb, %abs_qa
  %bsel = select i1 %qb_neg, double %bmr, double %bpr
  %qq = fmul double -0.5, %bsel
  %u0_q = fdiv double %qq, %qa
  %qqz = fcmp oeq double %qq, 0.0
  %u1_div = fdiv double %qc, %qq
  %u1_q = select i1 %qqz, double -1.0, double %u1_div
  %same_u = fcmp oeq double %u0_q, %u1_q
  %nr_q = select i1 %same_u, i32 1, i32 2
  br label %test_roots

test_roots:
  %u_c0 = phi double [ %ul, %lin_u_ok ], [ %u0_q, %quad_u ]
  %u_c1 = phi double [ -1.0, %lin_u_ok ], [ %u1_q, %quad_u ]
  %n_roots = phi i32 [ 1, %lin_u_ok ], [ %nr_q, %quad_u ]
  %tmax_d = fpext float %tmax to double
  %rdl_d = fpext float %rd_len to double
  %tmax_w = fmul double %tmax_d, %rdl_d
  ; v4 IntersectBilinearPatch: a depth-only bound vanishes near the
  ; surface. Use the original ray and corners, before frame projection.
  %mo = call float @blp_max_abs(%struct.Vec3f %ro)
  %md = call float @blp_max_abs(%struct.Vec3f %rd)
  %m00 = call float @blp_max_abs(%struct.Vec3f %p00w)
  %m10 = call float @blp_max_abs(%struct.Vec3f %p10w)
  %m01 = call float @blp_max_abs(%struct.Vec3f %p01w)
  %m11 = call float @blp_max_abs(%struct.Vec3f %p11w)
  %mray = fadd float %mo, %md
  %e0 = fadd float %mray, %m00
  %e1 = fadd float %e0, %m10
  %e2 = fadd float %e1, %m01
  %e3 = fadd float %e2, %m11
  %g30 = call float @pbrt_gamma(i32 30)
  %eps = fmul float %g30, %e3
  ; As with tMax, compare both roots in projected distance (t * |rd|).
  %eps_d = fpext float %eps to double
  %tmin_w = fmul double %eps_d, %rdl_d
  br label %r_loop

r_loop:
  %ri = phi i32 [ 0, %test_roots ], [ %ri1, %r_next ]
  %nh = phi i32 [ 0, %test_roots ], [ %nh1, %r_next ]
  %h0_t = phi double [ 0.0, %test_roots ], [ %h0_t1, %r_next ]
  %h0_u = phi double [ 0.0, %test_roots ], [ %h0_u1, %r_next ]
  %h0_v = phi double [ 0.0, %test_roots ], [ %h0_v1, %r_next ]
  %h1_t = phi double [ 0.0, %test_roots ], [ %h1_t1, %r_next ]
  %h1_u = phi double [ 0.0, %test_roots ], [ %h1_u1, %r_next ]
  %h1_v = phi double [ 0.0, %test_roots ], [ %h1_v1, %r_next ]
  %rdone = icmp sge i32 %ri, %n_roots
  br i1 %rdone, label %fin, label %r_step

r_step:
  %is0 = icmp eq i32 %ri, 0
  %u = select i1 %is0, double %u_c0, double %u_c1
  %u_ge = fcmp oge double %u, -1.0e-6
  %u_le = fcmp ole double %u, 1.000001
  %u_ok = and i1 %u_ge, %u_le
  br i1 %u_ok, label %eval_v, label %r_next

eval_v:
  %ug0 = fcmp olt double %u, 0.0
  %u_cl1 = select i1 %ug0, double 0.0, double %u
  %ug1 = fcmp ogt double %u_cl1, 1.0
  %uc = select i1 %ug1, double 1.0, double %u_cl1

  %omu = fsub double 1.0, %uc
  %px0a = fmul double %omu, %ax00
  %px0b = fmul double %uc, %ax10
  %px0 = fadd double %px0a, %px0b
  %py0a = fmul double %omu, %ay00
  %py0b = fmul double %uc, %ay10
  %py0 = fadd double %py0a, %py0b
  %pz0a = fmul double %omu, %az00
  %pz0b = fmul double %uc, %az10
  %pz0 = fadd double %pz0a, %pz0b

  %px1a = fmul double %omu, %ax01
  %px1b = fmul double %uc, %ax11
  %px1 = fadd double %px1a, %px1b
  %py1a = fmul double %omu, %ay01
  %py1b = fmul double %uc, %ay11
  %py1 = fadd double %py1a, %py1b
  %pz1a = fmul double %omu, %az01
  %pz1b = fmul double %uc, %az11
  %pz1 = fadd double %pz1a, %pz1b

  %vx = fsub double %px1, %px0
  %vy = fsub double %py1, %py0
  %vx2 = fmul double %vx, %vx
  %vy2 = fmul double %vy, %vy
  %vden = fadd double %vx2, %vy2
  %v_small = fcmp ule double %vden, 0.0
  br i1 %v_small, label %r_next, label %comp_v

comp_v:
  %n0 = fmul double %px0, %vx
  %n1 = fmul double %py0, %vy
  %nsum = fadd double %n0, %n1
  %nneg = fneg double %nsum
  %v = fdiv double %nneg, %vden
  %v_ge = fcmp oge double %v, -1.0e-6
  %v_le = fcmp ole double %v, 1.000001
  %v_ok = and i1 %v_ge, %v_le
  br i1 %v_ok, label %comp_t, label %r_next

comp_t:
  %vg0 = fcmp olt double %v, 0.0
  %vc0 = select i1 %vg0, double 0.0, double %v
  %vg1 = fcmp ogt double %vc0, 1.0
  %vc = select i1 %vg1, double 1.0, double %vc0
  %omv = fsub double 1.0, %vc
  %tz0 = fmul double %omv, %pz0
  %tz1 = fmul double %vc, %pz1
  %tw = fadd double %tz0, %tz1
  %t_pos = fcmp ogt double %tw, %tmin_w
  %t_lt = fcmp olt double %tw, %tmax_w
  %t_ok = and i1 %t_pos, %t_lt
  br i1 %t_ok, label %upd_hit, label %r_next

upd_hit:
  %is_first = icmp eq i32 %nh, 0
  %nh_inc = add i32 %nh, 1
  %nt0 = select i1 %is_first, double %tw, double %h0_t
  %nu0 = select i1 %is_first, double %uc, double %h0_u
  %nv0 = select i1 %is_first, double %vc, double %h0_v
  %nt1 = select i1 %is_first, double %h1_t, double %tw
  %nu1 = select i1 %is_first, double %h1_u, double %uc
  %nv1 = select i1 %is_first, double %h1_v, double %vc
  br label %r_next

r_next:
  %nh1 = phi i32 [ %nh, %r_step ], [ %nh, %eval_v ], [ %nh, %comp_v ], [ %nh, %comp_t ], [ %nh_inc, %upd_hit ]
  %h0_t1 = phi double [ %h0_t, %r_step ], [ %h0_t, %eval_v ], [ %h0_t, %comp_v ], [ %h0_t, %comp_t ], [ %nt0, %upd_hit ]
  %h0_u1 = phi double [ %h0_u, %r_step ], [ %h0_u, %eval_v ], [ %h0_u, %comp_v ], [ %h0_u, %comp_t ], [ %nu0, %upd_hit ]
  %h0_v1 = phi double [ %h0_v, %r_step ], [ %h0_v, %eval_v ], [ %h0_v, %comp_v ], [ %h0_v, %comp_t ], [ %nv0, %upd_hit ]
  %h1_t1 = phi double [ %h1_t, %r_step ], [ %h1_t, %eval_v ], [ %h1_t, %comp_v ], [ %h1_t, %comp_t ], [ %nt1, %upd_hit ]
  %h1_u1 = phi double [ %h1_u, %r_step ], [ %h1_u, %eval_v ], [ %h1_u, %comp_v ], [ %h1_u, %comp_t ], [ %nu1, %upd_hit ]
  %h1_v1 = phi double [ %h1_v, %r_step ], [ %h1_v, %eval_v ], [ %h1_v, %comp_v ], [ %h1_v, %comp_t ], [ %nv1, %upd_hit ]
  %ri1 = add i32 %ri, 1
  br label %r_loop

fin:
  %ok_h = icmp sgt i32 %nh, 0
  br i1 %ok_h, label %ret_hits, label %miss

ret_hits:
  %has2 = icmp eq i32 %nh, 2
  br i1 %has2, label %ret_two, label %ret_one

ret_one:
  %t0_ray = fdiv double %h0_t, %rdl_d
  %t0f = fptrunc double %t0_ray to float
  %u0f = fptrunc double %h0_u to float
  %v0f = fptrunc double %h0_v to float
  store float %t0f, ptr %out_t2, align 4
  store float %u0f, ptr %out_u2, align 4
  store float %v0f, ptr %out_v2, align 4
  ret i32 1

ret_two:
  %sw_t = fcmp olt double %h1_t, %h0_t
  %s0_t = select i1 %sw_t, double %h1_t, double %h0_t
  %s0_u = select i1 %sw_t, double %h1_u, double %h0_u
  %s0_v = select i1 %sw_t, double %h1_v, double %h0_v
  %s1_t = select i1 %sw_t, double %h0_t, double %h1_t
  %s1_u = select i1 %sw_t, double %h0_u, double %h1_u
  %s1_v = select i1 %sw_t, double %h0_v, double %h1_v
  %tr0 = fdiv double %s0_t, %rdl_d
  %tr1 = fdiv double %s1_t, %rdl_d
  %tf0 = fptrunc double %tr0 to float
  %uf0 = fptrunc double %s0_u to float
  %vf0 = fptrunc double %s0_v to float
  %tf1 = fptrunc double %tr1 to float
  %uf1 = fptrunc double %s1_u to float
  %vf1 = fptrunc double %s1_v to float
  store float %tf0, ptr %out_t2, align 4
  store float %uf0, ptr %out_u2, align 4
  store float %vf0, ptr %out_v2, align 4
  %ot1 = getelementptr float, ptr %out_t2, i64 1
  %ou1 = getelementptr float, ptr %out_u2, i64 1
  %ov1 = getelementptr float, ptr %out_v2, i64 1
  store float %tf1, ptr %ot1, align 4
  store float %uf1, ptr %ou1, align 4
  store float %vf1, ptr %ov1, align 4
  ret i32 2

miss:
  ret i32 0
}

; Direct 1-cache-line %struct.HotBLP intersection using prebuilt ray-aligned Frame:
; Returns 0, 1, or 2 sorted hits into out_t2[0..1], out_u2[0..1], out_v2[0..1].
define dso_local i32 @pbrt_blp_intersect_hot(ptr captures(none) %hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Frame %fr, float %rd_len, float %tmax, ptr writeonly captures(none) %out_t2, ptr writeonly captures(none) %out_u2, ptr writeonly captures(none) %out_v2) nounwind memory(argmem: readwrite) {
entry:
  %h0 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 0
  %h1 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 1
  %h2 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 2
  %h3 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 3
  %p00 = load %struct.Vec3f, ptr %h0, align 4
  %p10 = load %struct.Vec3f, ptr %h1, align 4
  %p01 = load %struct.Vec3f, ptr %h2, align 4
  %p11 = load %struct.Vec3f, ptr %h3, align 4
  %nh = call i32 @bilinear_solve_pts_frame(%struct.Vec3f %p00, %struct.Vec3f %p10, %struct.Vec3f %p01, %struct.Vec3f %p11, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Frame %fr, float %rd_len, float %tmax, ptr %out_t2, ptr %out_u2, ptr %out_v2)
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
  %inv_rl = fdiv float 1.0, %rd_len
  %rd_n = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %inv_rl)
  %fr = call %struct.Frame @pbrt_frame_from_z(%struct.Vec3f %rd_n)
  %f0 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 0
  %f1 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 1
  %f2 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 2
  %f3 = getelementptr %struct.BilinearPatchData, ptr %d, i64 0, i32 3
  %p00w = load %struct.Vec3f, ptr %f0, align 4
  %p01w = load %struct.Vec3f, ptr %f1, align 4
  %p10w = load %struct.Vec3f, ptr %f2, align 4
  %p11w = load %struct.Vec3f, ptr %f3, align 4
  %nh = call i32 @bilinear_solve_pts_frame(%struct.Vec3f %p00w, %struct.Vec3f %p10w, %struct.Vec3f %p01w, %struct.Vec3f %p11w, %struct.Vec3f %ro, %struct.Vec3f %rd, %struct.Frame %fr, float %rd_len, float %tmax, ptr %t2, ptr %u2, ptr %v2)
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

; Deferred SurfaceInteraction materialization for a winning BilinearPatch hit (runs AT MOST ONCE per ray!)
define dso_local void @pbrt_bilinear_fill_si(ptr readonly captures(none) %shape, i32 %shape_id, %struct.Vec3f %rd, float %t, float %u, float %v, ptr noalias writeonly captures(none) %out_si) nounwind {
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
  %pu0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %pu1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %p_hit = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %pu0, %struct.Vec3f %pu1)

  ; dpdu = lerp(v, p10 - p00, p11 - p01), dpdv = lerp(u, p01 - p00, p11 - p10)
  %e10 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %e11 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %dpdu = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %e10, %struct.Vec3f %e11)
  %e01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %e11b = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %dpdv = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %e01, %struct.Vec3f %e11b)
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
  br i1 %bn, label %interp_n, label %after_n
interp_n:
  %n00 = load %struct.Vec3f, ptr %f4, align 4
  %n01 = load %struct.Vec3f, ptr %f5, align 4
  %n10 = load %struct.Vec3f, ptr %f6, align 4
  %n11 = load %struct.Vec3f, ptr %f7, align 4
  %nu0 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %n00, %struct.Vec3f %n10)
  %nu1 = call %struct.Vec3f @v3_lerp(float %u, %struct.Vec3f %n01, %struct.Vec3f %n11)
  %ns0 = call %struct.Vec3f @v3_lerp(float %v, %struct.Vec3f %nu0, %struct.Vec3f %nu1)
  %ns1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns0)
  %ns_ff = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ns1, %struct.Vec3f %ng)
  br label %after_n
after_n:
  %ns = phi %struct.Vec3f [ %ng, %entry ], [ %ns_ff, %interp_n ]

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
  %uu0 = call float @ext_lerpf(float %u, float %u00, float %u10)
  %uu1 = call float @ext_lerpf(float %u, float %u01, float %u11)
  %uf_i = call float @ext_lerpf(float %v, float %uu0, float %uu1)
  %vv0 = call float @ext_lerpf(float %u, float %v00, float %v10)
  %vv1 = call float @ext_lerpf(float %u, float %v01, float %v11)
  %vf_i = call float @ext_lerpf(float %v, float %vv0, float %vv1)
  %uvi0 = insertvalue %struct.Vec2f undef, float %uf_i, 0
  %uvi = insertvalue %struct.Vec2f %uvi0, float %vf_i, 1
  br label %store_si
def_uv:
  %uvd0 = insertvalue %struct.Vec2f undef, float %u, 0
  %uvd = insertvalue %struct.Vec2f %uvd0, float %v, 1
  br label %store_si

store_si:
  %uv_fin = phi %struct.Vec2f [ %uvi, %interp_uv ], [ %uvd, %def_uv ]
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
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)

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
  store %struct.Vec3f %p_hit, ptr %s0, align 4
  store %struct.Vec3f %pe, ptr %s1, align 4
  store %struct.Vec3f %wo, ptr %s2, align 4
  store %struct.Vec3f %ng, ptr %s3, align 4
  store %struct.Vec3f %ns, ptr %s4, align 4
  store %struct.Vec3f %dpdu, ptr %s5, align 4
  store %struct.Vec3f %dpdv, ptr %s6, align 4
  store %struct.Vec2f %uv_fin, ptr %s7, align 4
  store float %t, ptr %s8, align 4
  store i32 %mat_id, ptr %s9, align 4
  store i32 %al_id, ptr %s10, align 4
  store i32 -1, ptr %s11, align 4
  store i32 %shape_id, ptr %s12, align 4
  store i32 %in_med, ptr %s13, align 4
  store i32 %out_med, ptr %s14, align 4
  %s15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  store %struct.Vec3f zeroinitializer, ptr %s15, align 4
  %s16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  store %struct.Vec3f zeroinitializer, ptr %s16, align 4
  ret void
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

; ============================================================================
; LoopSubdiv: Loop Subdivision Surface Refinement
; ============================================================================

; Next power-of-2 >= n (min 16, max 1<<30) for LoopSubdiv edge hash table
define internal i64 @subdiv_ht_cap(i64 %max_e) nounwind memory(none) {
entry:
  %need = shl i64 %max_e, 1
  br label %loop
loop:
  %c = phi i64 [ 16, %entry ], [ %c2, %step ]
  %ok = icmp sge i64 %c, %need
  %hi = icmp sge i64 %c, 1073741824
  %done = or i1 %ok, %hi
  br i1 %done, label %ret, label %step
step:
  %c2 = shl i64 %c, 1
  br label %loop
ret:
  ret i64 %c
}

; O(1) open-addressing hash-table edge lookup/insert (ht stores edge_idx + 1; 0 = empty)
define internal i32 @subdiv_find_or_add_edge(ptr %edges, ptr %n_edges_p, ptr %ht, i64 %ht_mask, i32 %a, i32 %b, i32 %opp) nounwind {
entry:
  %sw = icmp sgt i32 %a, %b
  %v0 = select i1 %sw, i32 %b, i32 %a
  %v1 = select i1 %sw, i32 %a, i32 %b
  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %k0 = shl i64 %v0_64, 32
  %k1 = or i64 %k0, %v1_64
  %k2 = lshr i64 %k1, 30
  %k3 = xor i64 %k1, %k2
  %k4 = mul i64 %k3, -4658895280553007687 ; 0xbf58476d1ce4e5b9
  %k5 = lshr i64 %k4, 27
  %k6 = xor i64 %k4, %k5
  %slot0 = and i64 %k6, %ht_mask
  br label %probe

probe:
  %slot = phi i64 [ %slot0, %entry ], [ %slot_next, %probe_next ]
  %hp = getelementptr i32, ptr %ht, i64 %slot
  %hv = load i32, ptr %hp, align 4
  %is_empty = icmp eq i32 %hv, 0
  br i1 %is_empty, label %add_new, label %chk

chk:
  %idx = sub i32 %hv, 1
  %idx64 = sext i32 %idx to i64
  %ep = getelementptr %struct.SubdivEdge, ptr %edges, i64 %idx64
  %e0p = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 0
  %e1p = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 1
  %ev0 = load i32, ptr %e0p, align 4
  %ev1 = load i32, ptr %e1p, align 4
  %m0 = icmp eq i32 %ev0, %v0
  %m1 = icmp eq i32 %ev1, %v1
  %m = and i1 %m0, %m1
  br i1 %m, label %found, label %probe_next

found:
  %e3p = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 3
  store i32 %opp, ptr %e3p, align 4
  ret i32 %idx

probe_next:
  %sp1 = add i64 %slot, 1
  %slot_next = and i64 %sp1, %ht_mask
  br label %probe

add_new:
  %ne = load i32, ptr %n_edges_p, align 4
  %ne64 = sext i32 %ne to i64
  %nep = getelementptr %struct.SubdivEdge, ptr %edges, i64 %ne64
  %f0 = getelementptr %struct.SubdivEdge, ptr %nep, i64 0, i32 0
  %f1 = getelementptr %struct.SubdivEdge, ptr %nep, i64 0, i32 1
  %f2 = getelementptr %struct.SubdivEdge, ptr %nep, i64 0, i32 2
  %f3 = getelementptr %struct.SubdivEdge, ptr %nep, i64 0, i32 3
  %f4 = getelementptr %struct.SubdivEdge, ptr %nep, i64 0, i32 4
  store i32 %v0, ptr %f0, align 4
  store i32 %v1, ptr %f1, align 4
  store i32 %opp, ptr %f2, align 4
  store i32 -1, ptr %f3, align 4
  store i32 -1, ptr %f4, align 4
  %ne1 = add i32 %ne, 1
  store i32 %ne1, ptr %n_edges_p, align 4
  store i32 %ne1, ptr %hp, align 4
  ret i32 %ne
}

define dso_local void @pbrt_loopsubdiv_build(ptr %verts_in, i32 %nv_in, ptr %idx_in, i32 %ni_in, i32 %levels, ptr %out_v_p, ptr %out_nv_p, ptr %out_i_p, ptr %out_ni_p) nounwind {
entry:
  %n_edges_a = alloca i32, align 4
  %nv_bad = icmp sle i32 %nv_in, 0
  %ni_bad = icmp slt i32 %ni_in, 3
  %nv_hi = icmp sgt i32 %nv_in, 134217728
  %ni_hi = icmp sgt i32 %ni_in, 268435456
  %vp_bad = icmp eq ptr %verts_in, null
  %ip_bad = icmp eq ptr %idx_in, null
  %b01 = or i1 %nv_bad, %ni_bad
  %b23 = or i1 %vp_bad, %ip_bad
  %b45 = or i1 %nv_hi, %ni_hi
  %b03 = or i1 %b01, %b23
  %in_bad = or i1 %b03, %b45
  br i1 %in_bad, label %ret_empty, label %chk_idx

chk_idx:
  %in_ntri = sdiv i32 %ni_in, 3
  %in_n3 = mul i32 %in_ntri, 3
  br label %ci_loop
ci_loop:
  %ci = phi i32 [ 0, %chk_idx ], [ %ci1, %ci_next ]
  %ci_done = icmp sge i32 %ci, %in_n3
  br i1 %ci_done, label %copy_in, label %ci_step
ci_step:
  %ci64 = sext i32 %ci to i64
  %cip = getelementptr i32, ptr %idx_in, i64 %ci64
  %civ = load i32, ptr %cip, align 4
  %ci_lo = icmp slt i32 %civ, 0
  %ci_hi = icmp sge i32 %civ, %nv_in
  %ci_oob = or i1 %ci_lo, %ci_hi
  br i1 %ci_oob, label %ret_empty, label %ci_next
ci_next:
  %ci1 = add i32 %ci, 1
  br label %ci_loop

ret_empty:
  store ptr null, ptr %out_v_p, align 8
  store i32 0, ptr %out_nv_p, align 4
  store ptr null, ptr %out_i_p, align 8
  store i32 0, ptr %out_ni_p, align 4
  ret void

copy_in:
  ; Copy initial buffers so we own them cleanly
  %nv0_64 = sext i32 %nv_in to i64
  %ni0_64 = sext i32 %in_n3 to i64
  %vb0 = mul i64 %nv0_64, 12
  %ib0 = shl i64 %ni0_64, 2
  %v0 = call ptr @lml_alloc_zero(i64 %vb0)
  %i0 = call ptr @lml_alloc_zero(i64 %ib0)
  %v0_n = icmp eq ptr %v0, null
  %i0_n = icmp eq ptr %i0, null
  %ci_oom = or i1 %v0_n, %i0_n
  br i1 %ci_oom, label %fail_copy_in, label %copy_in_ok

fail_copy_in:
  call void @lml_free(ptr %v0)
  call void @lml_free(ptr %i0)
  br label %ret_empty

copy_in_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %v0, ptr %verts_in, i64 %vb0, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %i0, ptr %idx_in, i64 %ib0, i1 false)
  %lv_neg = icmp slt i32 %levels, 0
  %lv_lo = select i1 %lv_neg, i32 0, i32 %levels
  %lv_cl = icmp sgt i32 %lv_lo, 5
  %n_lv = select i1 %lv_cl, i32 5, i32 %lv_lo
  br label %lvl_loop

lvl_loop:
  %lv = phi i32 [ 0, %copy_in_ok ], [ %lv1, %lvl_next ]
  %cur_v = phi ptr [ %v0, %copy_in_ok ], [ %new_v, %lvl_next ]
  %cur_nv = phi i32 [ %nv_in, %copy_in_ok ], [ %new_nv, %lvl_next ]
  %cur_i = phi ptr [ %i0, %copy_in_ok ], [ %new_i, %lvl_next ]
  %cur_ni = phi i32 [ %in_n3, %copy_in_ok ], [ %new_ni, %lvl_next ]

  %ldone = icmp sge i32 %lv, %n_lv
  %ntri = sdiv i32 %cur_ni, 3
  %no_tri = icmp sle i32 %ntri, 0
  %stop_lv = or i1 %ldone, %no_tri
  br i1 %stop_lv, label %limit_check, label %subdiv_step

subdiv_step:
  %ntri64 = sext i32 %ntri to i64
  %cur_nv64 = sext i32 %cur_nv to i64
  %cur_ni64 = sext i32 %cur_ni to i64
  %next_ni64 = shl i64 %cur_ni64, 2
  %max_e = mul i64 %ntri64, 3
  %max_nv64 = add i64 %cur_nv64, %max_e
  %ov_ni = icmp sgt i64 %next_ni64, 268435456
  %ov_nv = icmp sgt i64 %max_nv64, 134217728
  %ov_sub = or i1 %ov_ni, %ov_nv
  br i1 %ov_sub, label %fail_cur, label %subdiv_alloc

subdiv_alloc:
  %ebytes = mul i64 %max_e, 20 ; 5*i32 = 20B per SubdivEdge
  %edges = call ptr @lml_alloc_zero(i64 %ebytes)
  %te_bytes = shl i64 %max_e, 2
  %tri_edges = call ptr @lml_alloc_zero(i64 %te_bytes) ; 3 edge IDs per tri
  %ht_cap = call i64 @subdiv_ht_cap(i64 %max_e)
  %ht_mask = sub i64 %ht_cap, 1
  %ht_bytes = shl i64 %ht_cap, 2
  %ht = call ptr @lml_alloc_zero(i64 %ht_bytes)
  %e_n = icmp eq ptr %edges, null
  %te_n = icmp eq ptr %tri_edges, null
  %ht_n = icmp eq ptr %ht, null
  %ea0 = or i1 %e_n, %te_n
  %ea_oom = or i1 %ea0, %ht_n
  br i1 %ea_oom, label %fail_subdiv_alloc, label %subdiv_build_e

fail_subdiv_alloc:
  call void @lml_free(ptr %edges)
  call void @lml_free(ptr %tri_edges)
  call void @lml_free(ptr %ht)
  br label %fail_cur

subdiv_build_e:
  store i32 0, ptr %n_edges_a, align 4

  ; Build edge table from triangles in O(T) via hash table
  br label %e_loop
e_loop:
  %t = phi i32 [ 0, %subdiv_build_e ], [ %t1, %e_loop ]
  %t64 = sext i32 %t to i64
  %t3_64 = mul i64 %t64, 3
  %p_a = getelementptr i32, ptr %cur_i, i64 %t3_64
  %t3p1 = add i64 %t3_64, 1
  %t3p2 = add i64 %t3_64, 2
  %p_b = getelementptr i32, ptr %cur_i, i64 %t3p1
  %p_c = getelementptr i32, ptr %cur_i, i64 %t3p2
  %ia = load i32, ptr %p_a, align 4
  %ib = load i32, ptr %p_b, align 4
  %ic = load i32, ptr %p_c, align 4
  %e01 = call i32 @subdiv_find_or_add_edge(ptr %edges, ptr %n_edges_a, ptr %ht, i64 %ht_mask, i32 %ia, i32 %ib, i32 %ic)
  %e12 = call i32 @subdiv_find_or_add_edge(ptr %edges, ptr %n_edges_a, ptr %ht, i64 %ht_mask, i32 %ib, i32 %ic, i32 %ia)
  %e20 = call i32 @subdiv_find_or_add_edge(ptr %edges, ptr %n_edges_a, ptr %ht, i64 %ht_mask, i32 %ic, i32 %ia, i32 %ib)
  %te0 = getelementptr i32, ptr %tri_edges, i64 %t3_64
  %te1 = getelementptr i32, ptr %tri_edges, i64 %t3p1
  %te2 = getelementptr i32, ptr %tri_edges, i64 %t3p2
  store i32 %e01, ptr %te0, align 4
  store i32 %e12, ptr %te1, align 4
  store i32 %e20, ptr %te2, align 4
  %t1 = add i32 %t, 1
  %tmore = icmp slt i32 %t1, %ntri
  br i1 %tmore, label %e_loop, label %alloc_next

alloc_next:
  call void @lml_free(ptr %ht)
  %n_edges = load i32, ptr %n_edges_a, align 4
  %ne64_c = sext i32 %n_edges to i64
  %nnv64 = add i64 %cur_nv64, %ne64_c
  %nni64 = shl i64 %cur_ni64, 2
  %new_nv = trunc i64 %nnv64 to i32
  %new_ni = trunc i64 %nni64 to i32
  %nvb = mul i64 %nnv64, 12
  %nib = shl i64 %nni64, 2
  %new_v = call ptr @lml_alloc_zero(i64 %nvb)
  %new_i = call ptr @lml_alloc_zero(i64 %nib)

  ; Accumulate neighbor sums & valences for even vertices
  %cnv64 = sext i32 %cur_nv to i64
  %sum_b = mul i64 %cnv64, 12
  %val_b = shl i64 %cnv64, 2
  %nb_sum = call ptr @lml_alloc_zero(i64 %sum_b)
  %nb_cnt = call ptr @lml_alloc_zero(i64 %val_b)
  %bd_sum = call ptr @lml_alloc_zero(i64 %sum_b)
  %bd_cnt = call ptr @lml_alloc_zero(i64 %val_b)

  %nv_n = icmp eq ptr %new_v, null
  %ni_n = icmp eq ptr %new_i, null
  %ns_n = icmp eq ptr %nb_sum, null
  %nc_n = icmp eq ptr %nb_cnt, null
  %bs_n = icmp eq ptr %bd_sum, null
  %bc_n = icmp eq ptr %bd_cnt, null
  %an01 = or i1 %nv_n, %ni_n
  %an23 = or i1 %ns_n, %nc_n
  %an45 = or i1 %bs_n, %bc_n
  %an03 = or i1 %an01, %an23
  %an_oom = or i1 %an03, %an45
  br i1 %an_oom, label %fail_alloc_next, label %odd_loop

fail_alloc_next:
  call void @lml_free(ptr %edges)
  call void @lml_free(ptr %tri_edges)
  call void @lml_free(ptr %new_v)
  call void @lml_free(ptr %new_i)
  call void @lml_free(ptr %nb_sum)
  call void @lml_free(ptr %nb_cnt)
  call void @lml_free(ptr %bd_sum)
  call void @lml_free(ptr %bd_cnt)
  br label %fail_cur

odd_loop:
  %ei = phi i32 [ 0, %alloc_next ], [ %ei1, %odd_next ]
  %edone = icmp sge i32 %ei, %n_edges
  br i1 %edone, label %smooth_even, label %odd_step

odd_step:
  %ei64 = sext i32 %ei to i64
  %ep = getelementptr %struct.SubdivEdge, ptr %edges, i64 %ei64
  %ef0 = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 0
  %ef1 = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 1
  %ef2 = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 2
  %ef3 = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 3
  %ef4 = getelementptr %struct.SubdivEdge, ptr %ep, i64 0, i32 4
  %ev0 = load i32, ptr %ef0, align 4
  %ev1 = load i32, ptr %ef1, align 4
  %o0 = load i32, ptr %ef2, align 4
  %o1 = load i32, ptr %ef3, align 4
  %mid_id = add i32 %cur_nv, %ei
  store i32 %mid_id, ptr %ef4, align 4

  %ev0_64 = sext i32 %ev0 to i64
  %ev1_64 = sext i32 %ev1 to i64
  %p_v0 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %ev0_64
  %p_v1 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %ev1_64
  %vv0 = load %struct.Vec3f, ptr %p_v0, align 4
  %vv1 = load %struct.Vec3f, ptr %p_v1, align 4

  ; Add to interior neighbor accumulators for ev0 and ev1
  %s0p = getelementptr %struct.Vec3f, ptr %nb_sum, i64 %ev0_64
  %c0p = getelementptr i32, ptr %nb_cnt, i64 %ev0_64
  %os0 = load %struct.Vec3f, ptr %s0p, align 4
  %ns0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %os0, %struct.Vec3f %vv1)
  store %struct.Vec3f %ns0, ptr %s0p, align 4
  %oc0 = load i32, ptr %c0p, align 4
  %nc0 = add i32 %oc0, 1
  store i32 %nc0, ptr %c0p, align 4

  %s1p = getelementptr %struct.Vec3f, ptr %nb_sum, i64 %ev1_64
  %c1p = getelementptr i32, ptr %nb_cnt, i64 %ev1_64
  %os1 = load %struct.Vec3f, ptr %s1p, align 4
  %ns1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %os1, %struct.Vec3f %vv0)
  store %struct.Vec3f %ns1, ptr %s1p, align 4
  %oc1 = load i32, ptr %c1p, align 4
  %nc1 = add i32 %oc1, 1
  store i32 %nc1, ptr %c1p, align 4

  %is_bd = icmp slt i32 %o1, 0
  br i1 %is_bd, label %odd_bd, label %odd_int

odd_bd:
  ; Boundary edge: odd = 0.5*(v0+v1), accumulate boundary neighbors
  %bs0p = getelementptr %struct.Vec3f, ptr %bd_sum, i64 %ev0_64
  %bc0p = getelementptr i32, ptr %bd_cnt, i64 %ev0_64
  %obs0 = load %struct.Vec3f, ptr %bs0p, align 4
  %nbs0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %obs0, %struct.Vec3f %vv1)
  store %struct.Vec3f %nbs0, ptr %bs0p, align 4
  %obc0 = load i32, ptr %bc0p, align 4
  %nbc0 = add i32 %obc0, 1
  store i32 %nbc0, ptr %bc0p, align 4

  %bs1p = getelementptr %struct.Vec3f, ptr %bd_sum, i64 %ev1_64
  %bc1p = getelementptr i32, ptr %bd_cnt, i64 %ev1_64
  %obs1 = load %struct.Vec3f, ptr %bs1p, align 4
  %nbs1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %obs1, %struct.Vec3f %vv0)
  store %struct.Vec3f %nbs1, ptr %bs1p, align 4
  %obc1 = load i32, ptr %bc1p, align 4
  %nbc1 = add i32 %obc1, 1
  store i32 %nbc1, ptr %bc1p, align 4

  %sum_b_e = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vv0, %struct.Vec3f %vv1)
  %mp_b = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum_b_e, float 0.5)
  br label %odd_store

odd_int:
  ; Interior edge: 3/8*(v0+v1) + 1/8*(o0+o1)
  %o0_64 = sext i32 %o0 to i64
  %o1_64 = sext i32 %o1 to i64
  %po0 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %o0_64
  %po1 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %o1_64
  %vo0 = load %struct.Vec3f, ptr %po0, align 4
  %vo1 = load %struct.Vec3f, ptr %po1, align 4
  %sv = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vv0, %struct.Vec3f %vv1)
  %so = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vo0, %struct.Vec3f %vo1)
  %wv = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sv, float 0.375)
  %wo = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %so, float 0.125)
  %mp_i = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wv, %struct.Vec3f %wo)
  br label %odd_store

odd_store:
  %mp_v = phi %struct.Vec3f [ %mp_b, %odd_bd ], [ %mp_i, %odd_int ]
  %mid64 = sext i32 %mid_id to i64
  %mdp = getelementptr %struct.Vec3f, ptr %new_v, i64 %mid64
  store %struct.Vec3f %mp_v, ptr %mdp, align 4
  br label %odd_next

odd_next:
  %ei1 = add i32 %ei, 1
  br label %odd_loop

smooth_even:
  br label %ev_loop
ev_loop:
  %vi = phi i32 [ 0, %smooth_even ], [ %vi1, %ev_next ]
  %vdone = icmp sge i32 %vi, %cur_nv
  br i1 %vdone, label %split_tris, label %ev_step
ev_step:
  %vi64 = sext i32 %vi to i64
  %vp = getelementptr %struct.Vec3f, ptr %cur_v, i64 %vi64
  %v_orig = load %struct.Vec3f, ptr %vp, align 4
  %bcp = getelementptr i32, ptr %bd_cnt, i64 %vi64
  %bc = load i32, ptr %bcp, align 4
  %is_bv = icmp sge i32 %bc, 2
  br i1 %is_bv, label %ev_bd, label %ev_int

ev_bd:
  %bsp = getelementptr %struct.Vec3f, ptr %bd_sum, i64 %vi64
  %bs = load %struct.Vec3f, ptr %bsp, align 4
  %bcf = sitofp i32 %bc to float
  %bw = fdiv float 0.25, %bcf ; 0.125 for manifold bc==2, convex for non-manifold bc>2
  %v_b0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v_orig, float 0.75)
  %v_b1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %bs, float %bw)
  %v_bf = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %v_b0, %struct.Vec3f %v_b1)
  br label %ev_store

ev_int:
  %ncp = getelementptr i32, ptr %nb_cnt, i64 %vi64
  %k = load i32, ptr %ncp, align 4
  %k_ok = icmp sgt i32 %k, 0
  br i1 %k_ok, label %ev_int_go, label %ev_keep
ev_keep:
  br label %ev_store
ev_int_go:
  %nsp = getelementptr %struct.Vec3f, ptr %nb_sum, i64 %vi64
  %ns_v = load %struct.Vec3f, ptr %nsp, align 4
  %is_k3 = icmp eq i32 %k, 3
  %kf = sitofp i32 %k to float
  %k8 = fmul float 8.0, %kf
  %beta_g = fdiv float 3.0, %k8
  %beta = select i1 %is_k3, float 0.1875, float %beta_g
  %kb = fmul float %kf, %beta
  %wself = fsub float 1.0, %kb
  %v_i0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v_orig, float %wself)
  %v_i1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns_v, float %beta)
  %v_if = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %v_i0, %struct.Vec3f %v_i1)
  br label %ev_store

ev_store:
  %v_fin = phi %struct.Vec3f [ %v_bf, %ev_bd ], [ %v_orig, %ev_keep ], [ %v_if, %ev_int_go ]
  %nvp = getelementptr %struct.Vec3f, ptr %new_v, i64 %vi64
  store %struct.Vec3f %v_fin, ptr %nvp, align 4
  br label %ev_next
ev_next:
  %vi1 = add i32 %vi, 1
  br label %ev_loop

split_tris:
  br label %st_loop
st_loop:
  %st = phi i32 [ 0, %split_tris ], [ %st1, %st_loop ]
  %st64 = sext i32 %st to i64
  %s3_64 = mul i64 %st64, 3
  %s3p1 = add i64 %s3_64, 1
  %s3p2 = add i64 %s3_64, 2
  %pa = getelementptr i32, ptr %cur_i, i64 %s3_64
  %pb = getelementptr i32, ptr %cur_i, i64 %s3p1
  %pc = getelementptr i32, ptr %cur_i, i64 %s3p2
  %a = load i32, ptr %pa, align 4
  %b = load i32, ptr %pb, align 4
  %c = load i32, ptr %pc, align 4
  %pte0 = getelementptr i32, ptr %tri_edges, i64 %s3_64
  %pte1 = getelementptr i32, ptr %tri_edges, i64 %s3p1
  %pte2 = getelementptr i32, ptr %tri_edges, i64 %s3p2
  %eid0 = load i32, ptr %pte0, align 4
  %eid1 = load i32, ptr %pte1, align 4
  %eid2 = load i32, ptr %pte2, align 4
  %m0 = add i32 %cur_nv, %eid0
  %m1 = add i32 %cur_nv, %eid1
  %m2 = add i32 %cur_nv, %eid2

  %o12_64 = mul i64 %st64, 12
  %d0 = getelementptr i32, ptr %new_i, i64 %o12_64
  %d1 = getelementptr i32, ptr %d0, i64 1
  %d2 = getelementptr i32, ptr %d0, i64 2
  %d3 = getelementptr i32, ptr %d0, i64 3
  %d4 = getelementptr i32, ptr %d0, i64 4
  %d5 = getelementptr i32, ptr %d0, i64 5
  %d6 = getelementptr i32, ptr %d0, i64 6
  %d7 = getelementptr i32, ptr %d0, i64 7
  %d8 = getelementptr i32, ptr %d0, i64 8
  %d9 = getelementptr i32, ptr %d0, i64 9
  %d10 = getelementptr i32, ptr %d0, i64 10
  %d11 = getelementptr i32, ptr %d0, i64 11
  ; 4 sub-triangles: (a,m0,m2), (m0,b,m1), (m2,m1,c), (m0,m1,m2)
  store i32 %a, ptr %d0, align 4
  store i32 %m0, ptr %d1, align 4
  store i32 %m2, ptr %d2, align 4
  store i32 %m0, ptr %d3, align 4
  store i32 %b, ptr %d4, align 4
  store i32 %m1, ptr %d5, align 4
  store i32 %m2, ptr %d6, align 4
  store i32 %m1, ptr %d7, align 4
  store i32 %c, ptr %d8, align 4
  store i32 %m0, ptr %d9, align 4
  store i32 %m1, ptr %d10, align 4
  store i32 %m2, ptr %d11, align 4

  %st1 = add i32 %st, 1
  %stmore = icmp slt i32 %st1, %ntri
  br i1 %stmore, label %st_loop, label %lvl_next

lvl_next:
  call void @lml_free(ptr %edges)
  call void @lml_free(ptr %tri_edges)
  call void @lml_free(ptr %nb_sum)
  call void @lml_free(ptr %nb_cnt)
  call void @lml_free(ptr %bd_sum)
  call void @lml_free(ptr %bd_cnt)
  call void @lml_free(ptr %cur_v)
  call void @lml_free(ptr %cur_i)
  %lv1 = add i32 %lv, 1
  br label %lvl_loop

limit_check:
  br i1 %no_tri, label %finish, label %limit_pass

limit_pass:
  ; Push final subdivided vertices onto Loop limit surface (matches pbrt-v4 LoopSubdivide):
  ;   boundary: pLimit = 0.6*v + (0.4/bc)*bd_sum  (0.2 per neighbor for manifold bc==2)
  ;   interior: k==3 -> 0.4*v + 0.2*nb_sum; k!=3 -> 0.5*v + (1/(2*k))*nb_sum
  %l_ntri64 = sext i32 %ntri to i64
  %l_max_e = mul i64 %l_ntri64, 3
  %l_ebytes = mul i64 %l_max_e, 20
  %l_edges = call ptr @lml_alloc_zero(i64 %l_ebytes)
  %l_ht_cap = call i64 @subdiv_ht_cap(i64 %l_max_e)
  %l_ht_mask = sub i64 %l_ht_cap, 1
  %l_ht_bytes = shl i64 %l_ht_cap, 2
  %l_ht = call ptr @lml_alloc_zero(i64 %l_ht_bytes)
  %l_nv64 = sext i32 %cur_nv to i64
  %l_sum_b = mul i64 %l_nv64, 12
  %l_val_b = shl i64 %l_nv64, 2
  %l_nb_sum = call ptr @lml_alloc_zero(i64 %l_sum_b)
  %l_nb_cnt = call ptr @lml_alloc_zero(i64 %l_val_b)
  %l_bd_sum = call ptr @lml_alloc_zero(i64 %l_sum_b)
  %l_bd_cnt = call ptr @lml_alloc_zero(i64 %l_val_b)
  %lim_v = call ptr @lml_alloc_zero(i64 %l_sum_b)
  %le_n = icmp eq ptr %l_edges, null
  %lht_n = icmp eq ptr %l_ht, null
  %lns_n = icmp eq ptr %l_nb_sum, null
  %lnc_n = icmp eq ptr %l_nb_cnt, null
  %lbs_n = icmp eq ptr %l_bd_sum, null
  %lbc_n = icmp eq ptr %l_bd_cnt, null
  %lv_n = icmp eq ptr %lim_v, null
  %la01 = or i1 %le_n, %lht_n
  %la23 = or i1 %lns_n, %lnc_n
  %la45 = or i1 %lbs_n, %lbc_n
  %la03 = or i1 %la01, %la23
  %la46 = or i1 %la45, %lv_n
  %la_oom = or i1 %la03, %la46
  br i1 %la_oom, label %fail_limit, label %limit_go

fail_limit:
  call void @lml_free(ptr %l_edges)
  call void @lml_free(ptr %l_ht)
  call void @lml_free(ptr %l_nb_sum)
  call void @lml_free(ptr %l_nb_cnt)
  call void @lml_free(ptr %l_bd_sum)
  call void @lml_free(ptr %l_bd_cnt)
  call void @lml_free(ptr %lim_v)
  br label %fail_cur

fail_cur:
  call void @lml_free(ptr %cur_v)
  call void @lml_free(ptr %cur_i)
  br label %ret_empty

limit_go:
  store i32 0, ptr %n_edges_a, align 4
  br label %le_loop

le_loop:
  %lt = phi i32 [ 0, %limit_go ], [ %lt1, %le_loop ]
  %lt64 = sext i32 %lt to i64
  %lt3_64 = mul i64 %lt64, 3
  %lpa = getelementptr i32, ptr %cur_i, i64 %lt3_64
  %lt3p1 = add i64 %lt3_64, 1
  %lt3p2 = add i64 %lt3_64, 2
  %lpb = getelementptr i32, ptr %cur_i, i64 %lt3p1
  %lpc = getelementptr i32, ptr %cur_i, i64 %lt3p2
  %lia = load i32, ptr %lpa, align 4
  %lib = load i32, ptr %lpb, align 4
  %lic = load i32, ptr %lpc, align 4
  %le0 = call i32 @subdiv_find_or_add_edge(ptr %l_edges, ptr %n_edges_a, ptr %l_ht, i64 %l_ht_mask, i32 %lia, i32 %lib, i32 %lic)
  %le1 = call i32 @subdiv_find_or_add_edge(ptr %l_edges, ptr %n_edges_a, ptr %l_ht, i64 %l_ht_mask, i32 %lib, i32 %lic, i32 %lia)
  %le2 = call i32 @subdiv_find_or_add_edge(ptr %l_edges, ptr %n_edges_a, ptr %l_ht, i64 %l_ht_mask, i32 %lic, i32 %lia, i32 %lib)
  %lt1 = add i32 %lt, 1
  %ltmore = icmp slt i32 %lt1, %ntri
  br i1 %ltmore, label %le_loop, label %la_init

la_init:
  call void @lml_free(ptr %l_ht)
  %l_ne = load i32, ptr %n_edges_a, align 4
  br label %la_loop
la_loop:
  %lei = phi i32 [ 0, %la_init ], [ %lei1, %la_next ]
  %ledone = icmp sge i32 %lei, %l_ne
  br i1 %ledone, label %lv_loop, label %la_step
la_step:
  %lei64 = sext i32 %lei to i64
  %lep = getelementptr %struct.SubdivEdge, ptr %l_edges, i64 %lei64
  %lef0 = getelementptr %struct.SubdivEdge, ptr %lep, i64 0, i32 0
  %lef1 = getelementptr %struct.SubdivEdge, ptr %lep, i64 0, i32 1
  %lef3 = getelementptr %struct.SubdivEdge, ptr %lep, i64 0, i32 3
  %lev0 = load i32, ptr %lef0, align 4
  %lev1 = load i32, ptr %lef1, align 4
  %lo1 = load i32, ptr %lef3, align 4
  %lev0_64 = sext i32 %lev0 to i64
  %lev1_64 = sext i32 %lev1 to i64
  %lpv0 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %lev0_64
  %lpv1 = getelementptr %struct.Vec3f, ptr %cur_v, i64 %lev1_64
  %lvv0 = load %struct.Vec3f, ptr %lpv0, align 4
  %lvv1 = load %struct.Vec3f, ptr %lpv1, align 4

  %ls0p = getelementptr %struct.Vec3f, ptr %l_nb_sum, i64 %lev0_64
  %lc0p = getelementptr i32, ptr %l_nb_cnt, i64 %lev0_64
  %los0 = load %struct.Vec3f, ptr %ls0p, align 4
  %lns0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %los0, %struct.Vec3f %lvv1)
  store %struct.Vec3f %lns0, ptr %ls0p, align 4
  %loc0 = load i32, ptr %lc0p, align 4
  %lnc0 = add i32 %loc0, 1
  store i32 %lnc0, ptr %lc0p, align 4

  %ls1p = getelementptr %struct.Vec3f, ptr %l_nb_sum, i64 %lev1_64
  %lc1p = getelementptr i32, ptr %l_nb_cnt, i64 %lev1_64
  %los1 = load %struct.Vec3f, ptr %ls1p, align 4
  %lns1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %los1, %struct.Vec3f %lvv0)
  store %struct.Vec3f %lns1, ptr %ls1p, align 4
  %loc1 = load i32, ptr %lc1p, align 4
  %lnc1 = add i32 %loc1, 1
  store i32 %lnc1, ptr %lc1p, align 4

  %lis_bd = icmp slt i32 %lo1, 0
  br i1 %lis_bd, label %la_bd, label %la_next
la_bd:
  %lbs0p = getelementptr %struct.Vec3f, ptr %l_bd_sum, i64 %lev0_64
  %lbc0p = getelementptr i32, ptr %l_bd_cnt, i64 %lev0_64
  %lobs0 = load %struct.Vec3f, ptr %lbs0p, align 4
  %lnbs0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lobs0, %struct.Vec3f %lvv1)
  store %struct.Vec3f %lnbs0, ptr %lbs0p, align 4
  %lobc0 = load i32, ptr %lbc0p, align 4
  %lnbc0 = add i32 %lobc0, 1
  store i32 %lnbc0, ptr %lbc0p, align 4

  %lbs1p = getelementptr %struct.Vec3f, ptr %l_bd_sum, i64 %lev1_64
  %lbc1p = getelementptr i32, ptr %l_bd_cnt, i64 %lev1_64
  %lobs1 = load %struct.Vec3f, ptr %lbs1p, align 4
  %lnbs1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lobs1, %struct.Vec3f %lvv0)
  store %struct.Vec3f %lnbs1, ptr %lbs1p, align 4
  %lobc1 = load i32, ptr %lbc1p, align 4
  %lnbc1 = add i32 %lobc1, 1
  store i32 %lnbc1, ptr %lbc1p, align 4
  br label %la_next
la_next:
  %lei1 = add i32 %lei, 1
  br label %la_loop

lv_loop:
  %lvi = phi i32 [ 0, %la_loop ], [ %lvi1, %lv_next ]
  %lvdone = icmp sge i32 %lvi, %cur_nv
  br i1 %lvdone, label %limit_done, label %lv_step
lv_step:
  %lvi64 = sext i32 %lvi to i64
  %lvp = getelementptr %struct.Vec3f, ptr %cur_v, i64 %lvi64
  %lv_orig = load %struct.Vec3f, ptr %lvp, align 4
  %lbcp = getelementptr i32, ptr %l_bd_cnt, i64 %lvi64
  %lbc = load i32, ptr %lbcp, align 4
  %lis_bv = icmp sge i32 %lbc, 2
  br i1 %lis_bv, label %lv_bd, label %lv_int
lv_bd:
  %lbsp = getelementptr %struct.Vec3f, ptr %l_bd_sum, i64 %lvi64
  %lbs = load %struct.Vec3f, ptr %lbsp, align 4
  %lbcf = sitofp i32 %lbc to float
  %lbw = fdiv float 0x3FD99999A0000000, %lbcf ; 0.4 / bc -> 0.2 for bc==2
  %lv_b0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lv_orig, float 0x3FE3333340000000) ; 0.6
  %lv_b1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lbs, float %lbw)
  %lv_bf = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lv_b0, %struct.Vec3f %lv_b1)
  br label %lv_store
lv_int:
  %lncp = getelementptr i32, ptr %l_nb_cnt, i64 %lvi64
  %lk = load i32, ptr %lncp, align 4
  %lk_ok = icmp sgt i32 %lk, 0
  br i1 %lk_ok, label %lv_int_go, label %lv_keep
lv_keep:
  br label %lv_store
lv_int_go:
  %lnsp = getelementptr %struct.Vec3f, ptr %l_nb_sum, i64 %lvi64
  %lns = load %struct.Vec3f, ptr %lnsp, align 4
  %lis_k3 = icmp eq i32 %lk, 3
  %lkf = sitofp i32 %lk to float
  %lk2 = fmul float 2.0, %lkf
  %lgam_g = fdiv float 1.0, %lk2
  %lgam = select i1 %lis_k3, float 0x3FC99999A0000000, float %lgam_g ; 0.2 or 1/(2k)
  %lwself = select i1 %lis_k3, float 0x3FD99999A0000000, float 0.5 ; 0.4 or 0.5
  %lv_i0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lv_orig, float %lwself)
  %lv_i1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lns, float %lgam)
  %lv_if = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lv_i0, %struct.Vec3f %lv_i1)
  br label %lv_store
lv_store:
  %lv_fin = phi %struct.Vec3f [ %lv_bf, %lv_bd ], [ %lv_orig, %lv_keep ], [ %lv_if, %lv_int_go ]
  %loutp = getelementptr %struct.Vec3f, ptr %lim_v, i64 %lvi64
  store %struct.Vec3f %lv_fin, ptr %loutp, align 4
  br label %lv_next
lv_next:
  %lvi1 = add i32 %lvi, 1
  br label %lv_loop

limit_done:
  call void @lml_free(ptr %l_edges)
  call void @lml_free(ptr %l_nb_sum)
  call void @lml_free(ptr %l_nb_cnt)
  call void @lml_free(ptr %l_bd_sum)
  call void @lml_free(ptr %l_bd_cnt)
  call void @lml_free(ptr %cur_v)
  br label %finish

finish:
  %out_v = phi ptr [ %cur_v, %limit_check ], [ %lim_v, %limit_done ]
  store ptr %out_v, ptr %out_v_p, align 8
  store i32 %cur_nv, ptr %out_nv_p, align 4
  store ptr %cur_i, ptr %out_i_p, align 8
  store i32 %cur_ni, ptr %out_ni_p, align 4
  ret void
}

; Compute smooth area-weighted vertex normals for a triangle mesh (caller owns buffer)
define dso_local ptr @pbrt_compute_smooth_normals(ptr %verts, i32 %nv, ptr %idx, i32 %ni) nounwind {
entry:
  %nv_bad = icmp sle i32 %nv, 0
  %vp_bad = icmp eq ptr %verts, null
  %bad = or i1 %nv_bad, %vp_bad
  br i1 %bad, label %ret_null, label %alloc
ret_null:
  ret ptr null
alloc:
  %nv64 = sext i32 %nv to i64
  %nb = mul i64 %nv64, 12
  %norms = call ptr @lml_alloc_zero(i64 %nb)
  %norms_n = icmp eq ptr %norms, null
  br i1 %norms_n, label %ret_null, label %alloc_ok
alloc_ok:
  %ip_bad = icmp eq ptr %idx, null
  %ntri = sdiv i32 %ni, 3
  %no_t = icmp sle i32 %ntri, 0
  %skip_t = or i1 %ip_bad, %no_t
  br i1 %skip_t, label %norm_loop, label %tri_loop

tri_loop:
  %t = phi i32 [ 0, %alloc_ok ], [ %t1, %tri_next ]
  %t64_n = sext i32 %t to i64
  %t3_64 = mul i64 %t64_n, 3
  %pa = getelementptr i32, ptr %idx, i64 %t3_64
  %pb = getelementptr i32, ptr %pa, i64 1
  %pc = getelementptr i32, ptr %pa, i64 2
  %ia = load i32, ptr %pa, align 4
  %ib = load i32, ptr %pb, align 4
  %ic = load i32, ptr %pc, align 4
  %a0 = icmp sge i32 %ia, 0
  %a1 = icmp slt i32 %ia, %nv
  %b0 = icmp sge i32 %ib, 0
  %b1 = icmp slt i32 %ib, %nv
  %c0 = icmp sge i32 %ic, 0
  %c1 = icmp slt i32 %ic, %nv
  %ab0 = and i1 %a0, %a1
  %ab1 = and i1 %b0, %b1
  %ab2 = and i1 %c0, %c1
  %ab01 = and i1 %ab0, %ab1
  %ok_tri = and i1 %ab01, %ab2
  br i1 %ok_tri, label %tri_acc, label %tri_next
tri_acc:
  %ia64 = sext i32 %ia to i64
  %ib64 = sext i32 %ib to i64
  %ic64 = sext i32 %ic to i64
  %va_p = getelementptr %struct.Vec3f, ptr %verts, i64 %ia64
  %vb_p = getelementptr %struct.Vec3f, ptr %verts, i64 %ib64
  %vc_p = getelementptr %struct.Vec3f, ptr %verts, i64 %ic64
  %va = load %struct.Vec3f, ptr %va_p, align 4
  %vb = load %struct.Vec3f, ptr %vb_p, align 4
  %vc = load %struct.Vec3f, ptr %vc_p, align 4
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vb, %struct.Vec3f %va)
  %e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vc, %struct.Vec3f %va)
  %fn = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %e1, %struct.Vec3f %e2)
  %na_p = getelementptr %struct.Vec3f, ptr %norms, i64 %ia64
  %nb_p = getelementptr %struct.Vec3f, ptr %norms, i64 %ib64
  %nc_p = getelementptr %struct.Vec3f, ptr %norms, i64 %ic64
  %na0 = load %struct.Vec3f, ptr %na_p, align 4
  %nb0 = load %struct.Vec3f, ptr %nb_p, align 4
  %nc0 = load %struct.Vec3f, ptr %nc_p, align 4
  %na1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %na0, %struct.Vec3f %fn)
  %nb1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %nb0, %struct.Vec3f %fn)
  %nc1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %nc0, %struct.Vec3f %fn)
  store %struct.Vec3f %na1, ptr %na_p, align 4
  store %struct.Vec3f %nb1, ptr %nb_p, align 4
  store %struct.Vec3f %nc1, ptr %nc_p, align 4
  br label %tri_next
tri_next:
  %t1 = add i32 %t, 1
  %tmore = icmp slt i32 %t1, %ntri
  br i1 %tmore, label %tri_loop, label %norm_loop

norm_loop:
  %vi = phi i32 [ 0, %alloc_ok ], [ 0, %tri_next ], [ %vi1, %norm_next ]
  %vdone = icmp sge i32 %vi, %nv
  br i1 %vdone, label %ret_ok, label %norm_step
norm_step:
  %vi64 = sext i32 %vi to i64
  %np = getelementptr %struct.Vec3f, ptr %norms, i64 %vi64
  %n_raw = load %struct.Vec3f, ptr %np, align 4
  %nl = call float @pbrt_vec3_len(%struct.Vec3f %n_raw)
  %n_pos = fcmp ogt float %nl, 0.0
  br i1 %n_pos, label %norm_unit, label %norm_def
norm_unit:
  %inv_nl = fdiv float 1.0, %nl
  %n_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n_raw, float %inv_nl)
  store %struct.Vec3f %n_u, ptr %np, align 4
  br label %norm_next
norm_def:
  %n_fb = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  store %struct.Vec3f %n_fb, ptr %np, align 4
  br label %norm_next
norm_next:
  %vi1 = add i32 %vi, 1
  br label %norm_loop

ret_ok:
  ret ptr %norms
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

define internal float @disp_rsqrt_f32(float %x) nounwind memory(none) alwaysinline {
entry:
  %s = call float @llvm.sqrt.f32(float %x)
  %r = fdiv float 1.0, %s
  ret float %r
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
  %pbytes = mul i64 %nc64, 12
  %ubytes = shl i64 %nc64, 3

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
  %pbytes = mul i64 %nc, 12
  %ubytes = shl i64 %nc, 3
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
  %p9 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 9
  %p10 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 10
  %p11 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 11
  %p12 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 12
  %p13 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 13
  %p14 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 14
  %p15 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 15
  %p16 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 16
  %p17 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 17

  %ch_st = load ptr, ptr %p0, align 8
  %cur_t = load ptr, ptr %p1, align 8
  %pts = load ptr, ptr %p2, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_done = load ptr, ptr %p4, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %hc_i = load i32, ptr %p6, align 4
  %fs_i = load i32, ptr %p7, align 4
  %has_ctm = icmp ne i32 %hc_i, 0
  %force_stop = icmp ne i32 %fs_i, 0
  %m00 = load float, ptr %p8, align 4
  %m01 = load float, ptr %p9, align 4
  %m02 = load float, ptr %p10, align 4
  %m10 = load float, ptr %p11, align 4
  %m11 = load float, ptr %p12, align 4
  %m12 = load float, ptr %p13, align 4
  %m20 = load float, ptr %p14, align 4
  %m21 = load float, ptr %p15, align 4
  %m22 = load float, ptr %p16, align 4
  %max_d2 = load float, ptr %p17, align 4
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
  %d01 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %pt0, %struct.Vec3f %pt1)
  %d12 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %pt1, %struct.Vec3f %pt2)
  %d20 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %pt2, %struct.Vec3f %pt0)

  ; Split iff all edges finite and max(d01, d12, d20) >= max_d2 (exact pbrt-v4 match)
  %f01 = fcmp olt float %d01, 0x7FF0000000000000
  %f12 = fcmp olt float %d12, 0x7FF0000000000000
  %f20 = fcmp olt float %d20, 0x7FF0000000000000
  %f012 = and i1 %f01, %f12
  %all_fin = and i1 %f012, %f20
  %s01 = fcmp oge float %d01, %max_d2
  %s12 = fcmp oge float %d12, %max_d2
  %s20 = fcmp oge float %d20, %max_d2
  %s012 = or i1 %s01, %s12
  %any_s = or i1 %s012, %s20
  %do_sp = and i1 %all_fin, %any_s
  %ssp = getelementptr inbounds %struct.BfsSplitTri, ptr %splits, i64 %i
  br i1 %do_sp, label %mark_split, label %mark_done

mark_done:
  %md0 = getelementptr inbounds %struct.BfsSplitTri, ptr %ssp, i64 0, i32 0
  store i32 -1, ptr %md0, align 4
  %nd1 = add nuw nsw i64 %nd, 1
  br label %tri_next

mark_split:
  %gt_01_12 = fcmp ogt float %d01, %d12
  %gt_01_20 = fcmp ogt float %d01, %d20
  %gt_12_20 = fcmp ogt float %d12, %d20
  %pick01 = and i1 %gt_01_12, %gt_01_20
  %not_01_12 = xor i1 %gt_01_12, true
  %pick12 = and i1 %not_01_12, %gt_12_20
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
  %p18 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 18
  %p19 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 19
  %ch_st = load ptr, ptr %p0, align 8
  %cur_t = load ptr, ptr %p1, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_done = load ptr, ptr %p4, align 8
  %out_t = load ptr, ptr %p18, align 8
  %done_off = load ptr, ptr %p19, align 8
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
  %p20 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 20
  %p21 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 21
  %p22 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 22
  %p23 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 23
  %oom_p = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 24

  %ch_st = load ptr, ptr %p0, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %ht = load ptr, ptr %p20, align 8
  %mask = load i64, ptr %p21, align 8
  %split_slots = load ptr, ptr %p22, align 8
  %ch_new_arr = load ptr, ptr %p23, align 8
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
  %p20 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 20
  %p23 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 23
  %p25 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 25
  %p26 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 26
  %p27 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 27
  %p28 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 28
  %p29 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 29

  %ht = load ptr, ptr %p20, align 8
  %ch_new_arr = load ptr, ptr %p23, align 8
  %P = load ptr, ptr %p25, align 8
  %N = load ptr, ptr %p26, align 8
  %UV = load ptr, ptr %p27, align 8
  %base_v = load i64, ptr %p28, align 8
  %nv_off = load ptr, ptr %p29, align 8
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
  %nlxy = call float @llvm.fmuladd.f32(float %sny, float %sny, float %nlx2)
  %nl2 = call float @llvm.fmuladd.f32(float %snz, float %snz, float %nlxy)
  %nl_pos = fcmp ogt float %nl2, 0.0
  br i1 %nl_pos, label %norm_n, label %st_n
norm_n:
  %inv_nl = call float @disp_rsqrt_f32(float %nl2)
  %unx = fmul float %snx, %inv_nl
  %uny = fmul float %sny, %inv_nl
  %unz = fmul float %snz, %inv_nl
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
  %p20 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 20
  %p22 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 22
  %p30 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 30
  %p31 = getelementptr inbounds %struct.BfsLevelCtx, ptr %c, i64 0, i32 31

  %ch_st = load ptr, ptr %p0, align 8
  %splits = load ptr, ptr %p3, align 8
  %ch_split = load ptr, ptr %p5, align 8
  %ht = load ptr, ptr %p20, align 8
  %split_slots = load ptr, ptr %p22, align 8
  %next_t = load ptr, ptr %p30, align 8
  %split_off = load ptr, ptr %p31, align 8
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

; Level-synchronous parallel BFS refinement operating directly on DispState.
; Preserves old_I untouched for OOM rollback; frees all BFS scratch buffers before returning.
; Returns 1 on success (st->nt, st->I, st->nv, st->P/N/UV updated), 0 on OOM.
define internal i32 @disp_refine_bfs(ptr captures(none) %st, ptr readonly captures(none) %old_I, i32 %orig_nv, i32 %orig_nt, i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, float %max_d2) nounwind {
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
  %lc9 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 9
  %lc10 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 10
  %lc11 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 11
  %lc12 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 12
  %lc13 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 13
  %lc14 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 14
  %lc15 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 15
  %lc16 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 16
  %lc17 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 17
  %lc19 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 19
  %lc23 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 23
  %lc29 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 29
  %lc31 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 31
  store ptr %chunk_start, ptr %lc0, align 8
  store ptr %chunk_done, ptr %lc4, align 8
  store ptr %chunk_split, ptr %lc5, align 8
  %hc_i32 = zext i1 %has_ctm to i32
  store i32 %hc_i32, ptr %lc6, align 4
  store float %m00, ptr %lc8, align 4
  store float %m01, ptr %lc9, align 4
  store float %m02, ptr %lc10, align 4
  store float %m10, ptr %lc11, align 4
  store float %m11, ptr %lc12, align 4
  store float %m12, ptr %lc13, align 4
  store float %m20, ptr %lc14, align 4
  store float %m21, ptr %lc15, align 4
  store float %m22, ptr %lc16, align 4
  store float %max_d2, ptr %lc17, align 4
  store ptr %done_off, ptr %lc19, align 8
  store ptr %chunk_new_edges, ptr %lc23, align 8
  store ptr %new_vert_off, ptr %lc29, align 8
  store ptr %split_off, ptr %lc31, align 8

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
  %sd01 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %spt0, %struct.Vec3f %spt1)
  %sd12 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %spt1, %struct.Vec3f %spt2)
  %sd20 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %spt2, %struct.Vec3f %spt0)
  %sf01 = fcmp olt float %sd01, 0x7FF0000000000000
  %sf12 = fcmp olt float %sd12, 0x7FF0000000000000
  %sf20 = fcmp olt float %sd20, 0x7FF0000000000000
  %sf012 = and i1 %sf01, %sf12
  %sall_f = and i1 %sf012, %sf20
  %ss01 = fcmp oge float %sd01, %max_d2
  %ss12 = fcmp oge float %sd12, %max_d2
  %ss20 = fcmp oge float %sd20, %max_d2
  %ss012 = or i1 %ss01, %ss12
  %sany = or i1 %ss012, %ss20
  %sdo = and i1 %sall_f, %sany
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
  %sgt01_12 = fcmp ogt float %sd01, %sd12
  %sgt01_20 = fcmp ogt float %sd01, %sd20
  %sgt12_20 = fcmp ogt float %sd12, %sd20
  %spick01 = and i1 %sgt01_12, %sgt01_20
  %snot01_12 = xor i1 %sgt01_12, true
  %spick12 = and i1 %snot01_12, %sgt12_20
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
  %nnlxy = call float @llvm.fmuladd.f32(float %nsny, float %nsny, float %nnlx2)
  %nnl2 = call float @llvm.fmuladd.f32(float %nsnz, float %nsnz, float %nnlxy)
  %nnl_pos = fcmp ogt float %nnl2, 0.0
  br i1 %nnl_pos, label %ser_norm_n, label %ser_st_n
ser_norm_n:
  %ninv = call float @disp_rsqrt_f32(float %nnl2)
  %nunx = fmul float %nsnx, %ninv
  %nuny = fmul float %nsny, %ninv
  %nunz = fmul float %nsnz, %ninv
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
  %lc18 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 18
  store ptr %out_dst_p, ptr %lc18, align 8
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
  %lc20 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 20
  %lc21 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 21
  %lc22 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 22
  %lc24 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 24
  store ptr %ht_p, ptr %lc20, align 8
  store i64 %ht_mask_p, ptr %lc21, align 8
  store ptr %ss_cur, ptr %lc22, align 8
  store i32 0, ptr %lc24, align 4
  call void @lml_parallel_for(i64 0, i64 %n_chunks, i64 1, ptr @bfs_claim_worker, ptr %lctx)

  %claim_oom = load i32, ptr %lc24, align 4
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
  %lc25 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 25
  %lc26 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 26
  %lc27 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 27
  %lc28 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 28
  store ptr %P_m, ptr %lc25, align 8
  store ptr %N_m, ptr %lc26, align 8
  store ptr %U_m, ptr %lc27, align 8
  store i64 %base_v64, ptr %lc28, align 8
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
  %lc30 = getelementptr %struct.BfsLevelCtx, ptr %lctx, i64 0, i32 30
  store ptr %nxt_t_par, ptr %lc30, align 8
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
  %nlxy = call float @llvm.fmuladd.f32(float %sny, float %sny, float %nlx2)
  %nl2 = call float @llvm.fmuladd.f32(float %snz, float %snz, float %nlxy)
  %nl_pos = fcmp ogt float %nl2, 0.0
  br i1 %nl_pos, label %norm_n, label %st_n

norm_n:
  %inv_nl = call float @disp_rsqrt_f32(float %nl2)
  %unx = fmul float %snx, %inv_nl
  %uny = fmul float %sny, %inv_nl
  %unz = fmul float %snz, %inv_nl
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

; Squared edge distance in render space: |(M * (b - a))|^2 when has_ctm, else |b - a|^2
define internal float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %dx = fsub float %bx, %ax
  %dy = fsub float %by, %ay
  %dz = fsub float %bz, %az
  br i1 %has_ctm, label %xf, label %euclid
xf:
  %x0 = fmul float %m00, %dx
  %x1 = call float @llvm.fmuladd.f32(float %m01, float %dy, float %x0)
  %wx = call float @llvm.fmuladd.f32(float %m02, float %dz, float %x1)
  %y0 = fmul float %m10, %dx
  %y1 = call float @llvm.fmuladd.f32(float %m11, float %dy, float %y0)
  %wy = call float @llvm.fmuladd.f32(float %m12, float %dz, float %y1)
  %z0 = fmul float %m20, %dx
  %z1 = call float @llvm.fmuladd.f32(float %m21, float %dy, float %z0)
  %wz = call float @llvm.fmuladd.f32(float %m22, float %dz, float %z1)
  %wxx = fmul float %wx, %wx
  %wxy = call float @llvm.fmuladd.f32(float %wy, float %wy, float %wxx)
  %wd2 = call float @llvm.fmuladd.f32(float %wz, float %wz, float %wxy)
  ret float %wd2
euclid:
  %exx = fmul float %dx, %dx
  %exy = call float @llvm.fmuladd.f32(float %dy, float %dy, float %exx)
  %ed2 = call float @llvm.fmuladd.f32(float %dz, float %dz, float %exy)
  ret float %ed2
}

; Exact O(orig_nt) subdivision triangle estimator (matches pbrt-v4o TriQuadMesh::DisplaceImpl)
define internal double @disp_estimate_tris_raw(ptr noalias readonly captures(none) %P, i32 %orig_nv, ptr noalias readonly captures(none) %I, i32 %orig_nt, i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, float %max_d2) nounwind memory(argmem: read) {
entry:
  %v_ok = icmp sgt i32 %orig_nv, 0
  %t_ok = icmp sgt i32 %orig_nt, 0
  %p_ok = icmp ne ptr %P, null
  %i_ok = icmp ne ptr %I, null
  %c0 = and i1 %v_ok, %t_ok
  %c1 = and i1 %p_ok, %i_ok
  %ok = and i1 %c0, %c1
  br i1 %ok, label %chk_d2, label %ret_zero

ret_zero:
  ret double 0.0

chk_d2:
  %md2_ok = fcmp ogt float %max_d2, 0.0
  br i1 %md2_ok, label %prep, label %ret_orig

ret_orig:
  %orig_d = sitofp i32 %orig_nt to double
  ret double %orig_d

prep:
  %md2_d = fpext float %max_d2 to double
  %inv_md2 = fdiv double 1.0, %md2_d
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
  %d01 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p0, %struct.Vec3f %p1)
  %d12 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p1, %struct.Vec3f %p2)
  %d20 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p2, %struct.Vec3f %p0)
  %d012 = call float @llvm.maxnum.f32(float %d01, float %d12)
  %dmax = call float @llvm.maxnum.f32(float %d012, float %d20)
  %ge = fcmp oge float %dmax, %max_d2
  %dmax_d = fpext float %dmax to double
  %ratio = fmul double %dmax_d, %inv_md2
  %add_v = select i1 %ge, double %ratio, double 1.0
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
  %has_ctm = icmp ne ptr %ctm, null
  br i1 %has_ctm, label %ld_mat, label %call_est

ld_mat:
  %r0p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 0
  %r1p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 1
  %r2p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 2
  %row0 = load <4 x float>, ptr %r0p, align 16
  %row1 = load <4 x float>, ptr %r1p, align 16
  %row2 = load <4 x float>, ptr %r2p, align 16
  %lm00 = extractelement <4 x float> %row0, i32 0
  %lm01 = extractelement <4 x float> %row0, i32 1
  %lm02 = extractelement <4 x float> %row0, i32 2
  %lm10 = extractelement <4 x float> %row1, i32 0
  %lm11 = extractelement <4 x float> %row1, i32 1
  %lm12 = extractelement <4 x float> %row1, i32 2
  %lm20 = extractelement <4 x float> %row2, i32 0
  %lm21 = extractelement <4 x float> %row2, i32 1
  %lm22 = extractelement <4 x float> %row2, i32 2
  br label %call_est

call_est:
  %m00 = phi float [ 1.0, %chk_ctm ], [ %lm00, %ld_mat ]
  %m01 = phi float [ 0.0, %chk_ctm ], [ %lm01, %ld_mat ]
  %m02 = phi float [ 0.0, %chk_ctm ], [ %lm02, %ld_mat ]
  %m10 = phi float [ 0.0, %chk_ctm ], [ %lm10, %ld_mat ]
  %m11 = phi float [ 1.0, %chk_ctm ], [ %lm11, %ld_mat ]
  %m12 = phi float [ 0.0, %chk_ctm ], [ %lm12, %ld_mat ]
  %m20 = phi float [ 0.0, %chk_ctm ], [ %lm20, %ld_mat ]
  %m21 = phi float [ 0.0, %chk_ctm ], [ %lm21, %ld_mat ]
  %m22 = phi float [ 1.0, %chk_ctm ], [ %lm22, %ld_mat ]
  %max_d2 = fmul float %edge_length, %edge_length
  %est = call double @disp_estimate_tris_raw(ptr %P, i32 %nv, ptr %I, i32 %nt, i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, float %max_d2)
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
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %x2 = fmul float %x, %x
  %xy2 = call float @llvm.fmuladd.f32(float %y, float %y, float %x2)
  %l2 = call float @llvm.fmuladd.f32(float %z, float %z, float %xy2)
  %pos = fcmp ogt float %l2, 0.0
  br i1 %pos, label %norm, label %next
norm:
  %inv = call float @disp_rsqrt_f32(float %l2)
  %nx = fmul float %x, %inv
  %ny = fmul float %y, %inv
  %nz = fmul float %z, %inv
  %r0 = insertvalue %struct.Vec3f poison, float %nx, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %ny, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %nz, 2
  store %struct.Vec3f %r2, ptr %p, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; Race-free parallel/sequential triangle face-normal accumulation worker.
; Uses zero-atomic loads/stores when handling the whole mesh sequentially (small mesh or nested
; lml_parallel_for across distinct meshes), and lock-free atomicrmw fadd when sharded across cores!
define internal void @disp_accum_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %job) nounwind {
entry:
  %Pp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 0
  %Np = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 1
  %Ip = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 2
  %nvp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 3
  %ntp = getelementptr inbounds %struct.DispAccumCtx, ptr %job, i64 0, i32 4
  %P = load ptr, ptr %Pp, align 8
  %N = load ptr, ptr %Np, align 8
  %I = load ptr, ptr %Ip, align 8
  %nv = load i32, ptr %nvp, align 4
  %nt = load i32, ptr %ntp, align 4
  %nt64 = sext i32 %nt to i64
  %idx_s = mul nsw i64 %start, 3
  %idx_e = mul nsw i64 %end, 3
  %has_w = icmp slt i64 %idx_s, %idx_e
  br i1 %has_w, label %dispatch, label %done

dispatch:
  %s0 = icmp eq i64 %start, 0
  %en = icmp eq i64 %end, %nt64
  %is_whole = and i1 %s0, %en
  br i1 %is_whole, label %seq_loop, label %par_loop

seq_loop:
  %idx = phi i64 [ %idx_s, %dispatch ], [ %idx3, %seq_next ]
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
  %v10x = fsub contract nsz float %bx, %ax
  %v10y = fsub contract nsz float %by, %ay
  %v10z = fsub contract nsz float %bz, %az
  %v21x = fsub contract nsz float %cx, %bx
  %v21y = fsub contract nsz float %cy, %by
  %v21z = fsub contract nsz float %cz, %bz
  %cx1 = fmul contract nsz float %v10z, %v21y
  %neg_cx1 = fneg float %cx1
  %vnx0 = call contract nsz float @llvm.fmuladd.f32(float %v10y, float %v21z, float %neg_cx1)
  %cy1 = fmul contract nsz float %v10x, %v21z
  %neg_cy1 = fneg float %cy1
  %vny0 = call contract nsz float @llvm.fmuladd.f32(float %v10z, float %v21x, float %neg_cy1)
  %cz1 = fmul contract nsz float %v10y, %v21x
  %neg_cz1 = fneg float %cz1
  %vnz0 = call contract nsz float @llvm.fmuladd.f32(float %v10x, float %v21y, float %neg_cz1)
  %l2_0 = fmul contract nsz float %vnx0, %vnx0
  %l2_1 = call contract nsz float @llvm.fmuladd.f32(float %vny0, float %vny0, float %l2_0)
  %l2 = call contract nsz float @llvm.fmuladd.f32(float %vnz0, float %vnz0, float %l2_1)
  %lpos = fcmp ogt float %l2, 0.0
  br i1 %lpos, label %seq_add, label %seq_next

seq_add:
  %inv_fl = call float @disp_rsqrt_f32(float %l2)
  %vnx = fmul contract nsz float %vnx0, %inv_fl
  %vny = fmul contract nsz float %vny0, %inv_fl
  %vnz = fmul contract nsz float %vnz0, %inv_fl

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
  %nax1 = fadd contract nsz float %nax0, %vnx
  %nay1 = fadd contract nsz float %nay0, %vny
  %naz1 = fadd contract nsz float %naz0, %vnz
  %nbx1 = fadd contract nsz float %nbx0, %vnx
  %nby1 = fadd contract nsz float %nby0, %vny
  %nbz1 = fadd contract nsz float %nbz0, %vnz
  %ncx1 = fadd contract nsz float %ncx0, %vnx
  %ncy1 = fadd contract nsz float %ncy0, %vny
  %ncz1 = fadd contract nsz float %ncz0, %vnz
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
  br label %seq_next

seq_next:
  %idx3 = add nuw nsw i64 %idx, 3
  %tmore = icmp slt i64 %idx3, %idx_e
  br i1 %tmore, label %seq_loop, label %done

par_loop:
  %pidx = phi i64 [ %idx_s, %dispatch ], [ %pidx3, %par_next ]
  %pidx1 = add nuw nsw i64 %pidx, 1
  %pidx2 = add nuw nsw i64 %pidx, 2
  %pp0 = getelementptr inbounds i32, ptr %I, i64 %pidx
  %pp1 = getelementptr inbounds i32, ptr %I, i64 %pidx1
  %pp2 = getelementptr inbounds i32, ptr %I, i64 %pidx2
  %pi0 = load i32, ptr %pp0, align 4
  %pi1 = load i32, ptr %pp1, align 4
  %pi2 = load i32, ptr %pp2, align 4
  %pok0 = icmp ult i32 %pi0, %nv
  %pok1 = icmp ult i32 %pi1, %nv
  %pok2 = icmp ult i32 %pi2, %nv
  %pok01 = and i1 %pok0, %pok1
  %pok = and i1 %pok01, %pok2
  br i1 %pok, label %par_acc, label %par_next

par_acc:
  %pi0_64 = zext i32 %pi0 to i64
  %pi1_64 = zext i32 %pi1 to i64
  %pi2_64 = zext i32 %pi2 to i64
  %pvp0 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %pi0_64
  %pvp1 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %pi1_64
  %pvp2 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %pi2_64
  %pa = load %struct.Vec3f, ptr %pvp0, align 4
  %pb = load %struct.Vec3f, ptr %pvp1, align 4
  %pc = load %struct.Vec3f, ptr %pvp2, align 4
  %pax = extractvalue %struct.Vec3f %pa, 0
  %pay = extractvalue %struct.Vec3f %pa, 1
  %paz = extractvalue %struct.Vec3f %pa, 2
  %pbx = extractvalue %struct.Vec3f %pb, 0
  %pby = extractvalue %struct.Vec3f %pb, 1
  %pbz = extractvalue %struct.Vec3f %pb, 2
  %pcx = extractvalue %struct.Vec3f %pc, 0
  %pcy = extractvalue %struct.Vec3f %pc, 1
  %pcz = extractvalue %struct.Vec3f %pc, 2
  %pv10x = fsub contract nsz float %pbx, %pax
  %pv10y = fsub contract nsz float %pby, %pay
  %pv10z = fsub contract nsz float %pbz, %paz
  %pv21x = fsub contract nsz float %pcx, %pbx
  %pv21y = fsub contract nsz float %pcy, %pby
  %pv21z = fsub contract nsz float %pcz, %pbz
  %pcx1 = fmul contract nsz float %pv10z, %pv21y
  %pneg_cx1 = fneg float %pcx1
  %pvnx0 = call contract nsz float @llvm.fmuladd.f32(float %pv10y, float %pv21z, float %pneg_cx1)
  %pcy1 = fmul contract nsz float %pv10x, %pv21z
  %pneg_cy1 = fneg float %pcy1
  %pvny0 = call contract nsz float @llvm.fmuladd.f32(float %pv10z, float %pv21x, float %pneg_cy1)
  %pcz1 = fmul contract nsz float %pv10y, %pv21x
  %pneg_cz1 = fneg float %pcz1
  %pvnz0 = call contract nsz float @llvm.fmuladd.f32(float %pv10x, float %pv21y, float %pneg_cz1)
  %pl2_0 = fmul contract nsz float %pvnx0, %pvnx0
  %pl2_1 = call contract nsz float @llvm.fmuladd.f32(float %pvny0, float %pvny0, float %pl2_0)
  %pl2 = call contract nsz float @llvm.fmuladd.f32(float %pvnz0, float %pvnz0, float %pl2_1)
  %plpos = fcmp ogt float %pl2, 0.0
  br i1 %plpos, label %par_add, label %par_next

par_add:
  %pinv_fl = call float @disp_rsqrt_f32(float %pl2)
  %pvnx = fmul contract nsz float %pvnx0, %pinv_fl
  %pvny = fmul contract nsz float %pvny0, %pinv_fl
  %pvnz = fmul contract nsz float %pvnz0, %pinv_fl

  %pna_x = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi0_64, i32 0
  %pna_y = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi0_64, i32 1
  %pna_z = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi0_64, i32 2
  %pnb_x = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi1_64, i32 0
  %pnb_y = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi1_64, i32 1
  %pnb_z = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi1_64, i32 2
  %pnc_x = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi2_64, i32 0
  %pnc_y = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi2_64, i32 1
  %pnc_z = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pi2_64, i32 2
  %a0x = atomicrmw fadd ptr %pna_x, float %pvnx monotonic, align 4
  %a0y = atomicrmw fadd ptr %pna_y, float %pvny monotonic, align 4
  %a0z = atomicrmw fadd ptr %pna_z, float %pvnz monotonic, align 4
  %a1x = atomicrmw fadd ptr %pnb_x, float %pvnx monotonic, align 4
  %a1y = atomicrmw fadd ptr %pnb_y, float %pvny monotonic, align 4
  %a1z = atomicrmw fadd ptr %pnb_z, float %pvnz monotonic, align 4
  %a2x = atomicrmw fadd ptr %pnc_x, float %pvnx monotonic, align 4
  %a2y = atomicrmw fadd ptr %pnc_y, float %pvny monotonic, align 4
  %a2z = atomicrmw fadd ptr %pnc_z, float %pvnz monotonic, align 4
  br label %par_next

par_next:
  %pidx3 = add nuw nsw i64 %pidx, 3
  %pmore = icmp slt i64 %pidx3, %idx_e
  br i1 %pmore, label %par_loop, label %done

done:
  ret void
}

; Zero N and accumulate unit face normals per triangle (parallelized via atomicrmw for large meshes)
define internal void @disp_accum_normals_inplace(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt) nounwind {
entry:
  %ac = alloca %struct.DispAccumCtx, align 8
  %nv64 = sext i32 %nv to i64
  %nbytes = mul i64 %nv64, 12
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
  store i32 %nt, ptr %c4, align 4
  %use_par = icmp sge i64 %nt64, 32768
  br i1 %use_par, label %run_par, label %run_seq

run_par:
  call void @lml_parallel_for(i64 0, i64 %nt64, i64 16384, ptr @disp_accum_worker, ptr %ac)
  ret void

run_seq:
  call void @disp_accum_worker(i64 0, i64 %nt64, i32 0, ptr %ac)
  ret void

done:
  ret void
}

; Exact pbrt-v4 TriQuadMesh::ComputeNormals() into existing N buffer (size >= nv)
define internal void @disp_compute_normals_inplace(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt) nounwind {
entry:
  %nc = alloca %struct.DispNormCtx, align 8
  call void @disp_accum_normals_inplace(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt)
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
  %d0 = call float @pbrt_proc_tex_eval_float_face(ptr %texs, i32 %dtid, %struct.Vec3f %pv, %struct.Vec3f %nv, %struct.Vec2f %uv, i32 -1)
  %d_ord = fcmp ord float %d0, 0.0
  %d = select i1 %d_ord, float %d0, float 0.0
  %px = extractvalue %struct.Vec3f %pv, 0
  %py = extractvalue %struct.Vec3f %pv, 1
  %pz = extractvalue %struct.Vec3f %pv, 2
  %nx = extractvalue %struct.Vec3f %nv, 0
  %ny = extractvalue %struct.Vec3f %nv, 1
  %nz = extractvalue %struct.Vec3f %nv, 2
  %qx = call float @llvm.fmuladd.f32(float %d, float %nx, float %px)
  %qy = call float @llvm.fmuladd.f32(float %d, float %ny, float %py)
  %qz = call float @llvm.fmuladd.f32(float %d, float %nz, float %pz)
  %r0 = insertvalue %struct.Vec3f poison, float %qx, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %qy, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %qz, 2
  store %struct.Vec3f %r2, ptr %pp, align 4
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; Parallel worker: fused transform P by CTM + transform & normalize N by CTM in a SINGLE DRAM sweep!
; Hoists 4x4 CTM & mInv into <4 x float> registers outside the loop and skips P entirely on identity CTM!
define internal void @disp_xform_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %job) nounwind {
entry:
  %Pp = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 0
  %Np = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 1
  %Cp = getelementptr inbounds %struct.DispXformCtx, ptr %job, i64 0, i32 2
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
  br i1 %has_N, label %loop_id_n, label %ret_v

loop_id_n:
  %ii = phi i64 [ %start, %chk_id_n ], [ %ii1, %id_n_next ]
  %id_done = icmp sge i64 %ii, %end
  br i1 %id_done, label %ret_v, label %id_n_step
id_n_step:
  %inp = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %ii
  %in0 = load %struct.Vec3f, ptr %inp, align 4
  %inx = extractvalue %struct.Vec3f %in0, 0
  %iny = extractvalue %struct.Vec3f %in0, 1
  %inz = extractvalue %struct.Vec3f %in0, 2
  %inx2 = fmul contract nsz float %inx, %inx
  %inxy2 = call contract nsz float @llvm.fmuladd.f32(float %iny, float %iny, float %inx2)
  %inl2 = call contract nsz float @llvm.fmuladd.f32(float %inz, float %inz, float %inxy2)
  %inpos = fcmp ogt float %inl2, 0.0
  br i1 %inpos, label %id_n_norm, label %id_n_next
id_n_norm:
  %ininv = call float @disp_rsqrt_f32(float %inl2)
  %inx1 = fmul contract nsz float %inx, %ininv
  %iny1 = fmul contract nsz float %iny, %ininv
  %inz1 = fmul contract nsz float %inz, %ininv
  %inr0 = insertvalue %struct.Vec3f poison, float %inx1, 0
  %inr1 = insertvalue %struct.Vec3f %inr0, float %iny1, 1
  %inr2 = insertvalue %struct.Vec3f %inr1, float %inz1, 2
  store %struct.Vec3f %inr2, ptr %inp, align 4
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
  %apw0 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c0, <4 x float> %apvx, <4 x float> %c3)
  %apw1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c1, <4 x float> %apvy, <4 x float> %apw0)
  %apw2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c2, <4 x float> %apvz, <4 x float> %apw1)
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
  %pn_w0 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c0, <4 x float> %pn_vx, <4 x float> %c3)
  %pn_w1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c1, <4 x float> %pn_vy, <4 x float> %pn_w0)
  %pn_w2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %c2, <4 x float> %pn_vz, <4 x float> %pn_w1)
  %pn_rx = extractelement <4 x float> %pn_w2, i32 0
  %pn_ry = extractelement <4 x float> %pn_w2, i32 1
  %pn_rz = extractelement <4 x float> %pn_w2, i32 2
  %pn_r0 = insertvalue %struct.Vec3f poison, float %pn_rx, 0
  %pn_r1 = insertvalue %struct.Vec3f %pn_r0, float %pn_ry, 1
  %pn_r2 = insertvalue %struct.Vec3f %pn_r1, float %pn_rz, 2
  store %struct.Vec3f %pn_r2, ptr %pn_pp, align 4

  %pn_np = getelementptr inbounds %struct.Vec3f, ptr %N, i64 %pn_i
  %pn_n0 = load %struct.Vec3f, ptr %pn_np, align 4
  %pn_nx = extractvalue %struct.Vec3f %pn_n0, 0
  %pn_ny = extractvalue %struct.Vec3f %pn_n0, 1
  %pn_nz = extractvalue %struct.Vec3f %pn_n0, 2
  %pn_nvx0 = insertelement <4 x float> poison, float %pn_nx, i32 0
  %pn_nvx = shufflevector <4 x float> %pn_nvx0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nvy0 = insertelement <4 x float> poison, float %pn_ny, i32 0
  %pn_nvy = shufflevector <4 x float> %pn_nvy0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nvz0 = insertelement <4 x float> poison, float %pn_nz, i32 0
  %pn_nvz = shufflevector <4 x float> %pn_nvz0, <4 x float> poison, <4 x i32> zeroinitializer
  %pn_nw0 = fmul contract nsz <4 x float> %ir0, %pn_nvx
  %pn_nw1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %ir1, <4 x float> %pn_nvy, <4 x float> %pn_nw0)
  %pn_nw2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %ir2, <4 x float> %pn_nvz, <4 x float> %pn_nw1)
  %pn_nx0 = extractelement <4 x float> %pn_nw2, i32 0
  %pn_ny0 = extractelement <4 x float> %pn_nw2, i32 1
  %pn_nz0 = extractelement <4 x float> %pn_nw2, i32 2
  %pn_nx2 = fmul contract nsz float %pn_nx0, %pn_nx0
  %pn_nxy2 = call contract nsz float @llvm.fmuladd.f32(float %pn_ny0, float %pn_ny0, float %pn_nx2)
  %pn_nl2 = call contract nsz float @llvm.fmuladd.f32(float %pn_nz0, float %pn_nz0, float %pn_nxy2)
  %pn_npos = fcmp ogt float %pn_nl2, 0.0
  br i1 %pn_npos, label %aff_pn_norm, label %aff_pn_raw
aff_pn_norm:
  %pn_ninv = call float @disp_rsqrt_f32(float %pn_nl2)
  %pn_nx1 = fmul contract nsz float %pn_nx0, %pn_ninv
  %pn_ny1 = fmul contract nsz float %pn_ny0, %pn_ninv
  %pn_nz1 = fmul contract nsz float %pn_nz0, %pn_ninv
  %pn_nr0 = insertvalue %struct.Vec3f poison, float %pn_nx1, 0
  %pn_nr1 = insertvalue %struct.Vec3f %pn_nr0, float %pn_ny1, 1
  %pn_nr2 = insertvalue %struct.Vec3f %pn_nr1, float %pn_nz1, 2
  store %struct.Vec3f %pn_nr2, ptr %pn_np, align 4
  br label %aff_pn_next
aff_pn_raw:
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
  %n0 = load %struct.Vec3f, ptr %np, align 4
  %nw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n0)
  %nx0 = extractvalue %struct.Vec3f %nw0, 0
  %ny0 = extractvalue %struct.Vec3f %nw0, 1
  %nz0 = extractvalue %struct.Vec3f %nw0, 2
  %nx2 = fmul float %nx0, %nx0
  %nxy2 = call float @llvm.fmuladd.f32(float %ny0, float %ny0, float %nx2)
  %nl2 = call float @llvm.fmuladd.f32(float %nz0, float %nz0, float %nxy2)
  %npos = fcmp ogt float %nl2, 0.0
  br i1 %npos, label %do_n_norm, label %st_n_raw
do_n_norm:
  %ninv = call float @disp_rsqrt_f32(float %nl2)
  %nx1 = fmul float %nx0, %ninv
  %ny1 = fmul float %ny0, %ninv
  %nz1 = fmul float %nz0, %ninv
  %nr0 = insertvalue %struct.Vec3f poison, float %nx1, 0
  %nr1 = insertvalue %struct.Vec3f %nr0, float %ny1, 1
  %nr2 = insertvalue %struct.Vec3f %nr1, float %nz1, 2
  store %struct.Vec3f %nr2, ptr %np, align 4
  br label %next
st_n_raw:
  store %struct.Vec3f %nw0, ptr %np, align 4
  br label %next
next:
  %i1 = add nsw i64 %i, 1
  br label %loop_proj
ret_v:
  ret void
}

define internal void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm) nounwind {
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
  %st = alloca %struct.DispState, align 8
  %stk = alloca [256 x [3 x i32]], align 16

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
  br i1 %has_N, label %prep_mat, label %build_N

build_N:
  %onv64 = sext i32 %orig_nv to i64
  %nb0 = mul i64 %onv64, 12
  %new_N0 = call ptr @lml_alloc_zero(i64 %nb0)
  %n0_oom = icmp eq ptr %new_N0, null
  br i1 %n0_oom, label %oom_early, label %comp_N0

comp_N0:
  call void @disp_compute_normals_inplace(ptr %orig_P, ptr %new_N0, i32 %orig_nv, ptr %old_I, i32 %orig_nt)
  store ptr %new_N0, ptr %mf3, align 8
  br label %prep_mat

oom_early:
  ret i32 0

prep_mat:
  %cur_N0 = phi ptr [ %orig_N, %ensure_N ], [ %new_N0, %comp_N0 ]
  ; Preload linear 3x3 part of renderFromObject (ctm) once for both pre-sizing estimator and refine loop
  %has_ctm = icmp ne ptr %ctm, null
  br i1 %has_ctm, label %ld_mat, label %est_alloc

ld_mat:
  %r0p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 0
  %r1p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 1
  %r2p = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0, i32 0, i64 2
  %row0 = load <4 x float>, ptr %r0p, align 16
  %row1 = load <4 x float>, ptr %r1p, align 16
  %row2 = load <4 x float>, ptr %r2p, align 16
  %lm00 = extractelement <4 x float> %row0, i32 0
  %lm01 = extractelement <4 x float> %row0, i32 1
  %lm02 = extractelement <4 x float> %row0, i32 2
  %lm10 = extractelement <4 x float> %row1, i32 0
  %lm11 = extractelement <4 x float> %row1, i32 1
  %lm12 = extractelement <4 x float> %row1, i32 2
  %lm20 = extractelement <4 x float> %row2, i32 0
  %lm21 = extractelement <4 x float> %row2, i32 1
  %lm22 = extractelement <4 x float> %row2, i32 2
  br label %est_alloc

est_alloc:
  %m00 = phi float [ 1.0, %prep_mat ], [ %lm00, %ld_mat ]
  %m01 = phi float [ 0.0, %prep_mat ], [ %lm01, %ld_mat ]
  %m02 = phi float [ 0.0, %prep_mat ], [ %lm02, %ld_mat ]
  %m10 = phi float [ 0.0, %prep_mat ], [ %lm10, %ld_mat ]
  %m11 = phi float [ 1.0, %prep_mat ], [ %lm11, %ld_mat ]
  %m12 = phi float [ 0.0, %prep_mat ], [ %lm12, %ld_mat ]
  %m20 = phi float [ 0.0, %prep_mat ], [ %lm20, %ld_mat ]
  %m21 = phi float [ 0.0, %prep_mat ], [ %lm21, %ld_mat ]
  %m22 = phi float [ 1.0, %prep_mat ], [ %lm22, %ld_mat ]
  %max_d2 = fmul float %edge_length, %edge_length

  ; Exact O(orig_nt) estimator for pre-sizing output I, P/N/UV, and packed EdgeSplit HT
  %est_tris = call double @disp_estimate_tris_raw(ptr %orig_P, i32 %orig_nv, ptr %old_I, i32 %orig_nt, i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, float %max_d2)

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
  %vp_bytes = mul i64 %vcap_c64, 12
  %vu_bytes = shl i64 %vcap_c64, 3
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

  ; Use level-synchronous parallel BFS when est_tris >= 8192 and >1 thread available
  %nth_r = call i32 @lml_parallel_num_threads()
  %mt_r = icmp sgt i32 %nth_r, 1
  %big_r = fcmp oge double %est_tris, 8192.0
  %use_bfs = and i1 %mt_r, %big_r
  br i1 %use_bfs, label %run_bfs, label %run_dfs

run_bfs:
  %bfs_ok = call i32 @disp_refine_bfs(ptr %st, ptr %old_I, i32 %orig_nv, i32 %orig_nt, i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, float %max_d2)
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
  %ti = phi i64 [ 0, %run_dfs ], [ %ti1, %tri_next ]
  %P_tri = phi ptr [ %init_P, %run_dfs ], [ %P_tri_end, %tri_next ]
  %I_tri = phi ptr [ %out_I0, %run_dfs ], [ %I_tri_end, %tri_next ]
  %nt_tri = phi i32 [ 0, %run_dfs ], [ %nt_tri_end, %tri_next ]
  %tc_tri = phi i32 [ %tcap0, %run_dfs ], [ %tc_tri_end, %tri_next ]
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
  %s0_0 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 0, i64 0
  %s0_1 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 0, i64 1
  %s0_2 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 0, i64 2
  store i32 %sv0, ptr %s0_0, align 4
  store i32 %sv1, ptr %s0_1, align 4
  store i32 %sv2, ptr %s0_2, align 4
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
  %qp0 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sp64, i64 0
  %qp1 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sp64, i64 1
  %qp2 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sp64, i64 2
  %v0 = load i32, ptr %qp0, align 4
  %v1 = load i32, ptr %qp1, align 4
  %v2 = load i32, ptr %qp2, align 4

  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %v2_64 = zext i32 %v2 to i64
  %pp0 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v0_64
  %pp1 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v1_64
  %pp2 = getelementptr inbounds %struct.Vec3f, ptr %P_cur, i64 %v2_64
  %p0 = load %struct.Vec3f, ptr %pp0, align 4
  %p1 = load %struct.Vec3f, ptr %pp1, align 4
  %p2 = load %struct.Vec3f, ptr %pp2, align 4

  %d01 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p0, %struct.Vec3f %p1)
  %d12 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p1, %struct.Vec3f %p2)
  %d20 = call float @disp_edge_dist2(i1 %has_ctm, float %m00, float %m01, float %m02, float %m10, float %m11, float %m12, float %m20, float %m21, float %m22, %struct.Vec3f %p2, %struct.Vec3f %p0)

  ; Split iff any edge >= maxDist (ordered oge also safely treats NaN as leaf) and stack depth < 254
  %s01 = fcmp oge float %d01, %max_d2
  %s12 = fcmp oge float %d12, %max_d2
  %s20 = fcmp oge float %d20, %max_d2
  %s012 = or i1 %s01, %s12
  %any_s = or i1 %s012, %s20
  %can_push = icmp slt i32 %sp_pop, 254
  %do_split = and i1 %any_s, %can_push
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
  %gt_01_12 = fcmp ogt float %d01, %d12
  %gt_01_20 = fcmp ogt float %d01, %d20
  %gt_12_20 = fcmp ogt float %d12, %d20
  %pick01 = and i1 %gt_01_12, %gt_01_20
  %not_01_12 = xor i1 %gt_01_12, true
  %pick12 = and i1 %not_01_12, %gt_12_20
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
  ; Push right child (vmid, b, c) then left child (a, vmid, c) so left is popped first (exact v4 DFS order)
  store i32 %vmid, ptr %qp0, align 4
  store i32 %b, ptr %qp1, align 4
  store i32 %c, ptr %qp2, align 4
  %sp_hi = add nuw nsw i32 %sp_pop, 1
  %sph64 = zext nneg i32 %sp_hi to i64
  %hp0 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sph64, i64 0
  %hp1 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sph64, i64 1
  %hp2 = getelementptr inbounds [256 x [3 x i32]], ptr %stk, i64 0, i64 %sph64, i64 2
  store i32 %a, ptr %hp0, align 4
  store i32 %vmid, ptr %hp1, align 4
  store i32 %c, ptr %hp2, align 4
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
  %ti1 = add nuw nsw i64 %ti, 1
  br label %tri_loop

refine_oom:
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
  call void @lml_free(ptr %old_I)

  %fin_N = load ptr, ptr %sf1, align 8
  %fin_U = load ptr, ptr %sf2, align 8
  %fin_nv = load i32, ptr %sf3, align 4

  store i32 %fin_nv, ptr %mf0, align 4
  store i32 %nt_fin, ptr %mf1, align 4
  store ptr %P_fin, ptr %mf2, align 8
  store ptr %fin_N, ptr %mf3, align 8
  store ptr %fin_U, ptr %mf4, align 8
  store ptr %I_fin, ptr %mf5, align 8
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
  call void @disp_accum_normals_inplace(ptr %P, ptr %N, i32 %nv, ptr %I, i32 %nt)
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
  ; disp_xform_worker transforms P[i] and normalizes(M^-T * N[i]) in ONE pass!
  call void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm)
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
  call void @disp_apply_ctm(ptr %P, ptr %N, i32 %nv, ptr %ctm)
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
