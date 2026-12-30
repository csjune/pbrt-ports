; lib/core/bvh.ll -- 12-bucket SAH BVH + 128B Quantized CWBVH8 + 288B Tri8Verts/AlphaLane + HotCurve + HotBLP
;   - 32-byte 16B-aligned BVHBuildPrim (pmin.w=mid, pmax.w=tid, lane-3 zeroed before FP ops!) & SoA SAH buckets
;   - SAH leaf cost cap of 4 before triangle packing + 256-task parallel SAH + 2048-frontier parallel MBVH8 collapse
;   - 128-byte (2-CL) 64B-aligned origin+scale CWBVH8 MBVH8Node (zero exp decode, zero per-node err4!)
;   - 288-byte hot SoA Tri8Verts + compact per-tri BVHPrimRef/AlphaLane + unified inline opaque/alpha Tri8 traversal

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
}

; Segment ID resolved via the parent store in lib/core/curves.ll
%struct.HotCurve = type { i32 }
; Stored in PbrtShape.extra_ptr when kind == 3 (matches lib/core/shapes_ext.ll)
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  i32, i32
}
; 64-byte 1-cache-line hot bilinear patch record (defined & packed by lib/core/shapes_ext.ll)
;  0: p00, 1: p10, 2: p01, 3: p11 (48B)
;  4: shape_id, 5: alpha_tex_id (-1=opaque, >=0=tex id), 6: face_index, 7: flags (bit0=has_uv, bit1=flip_n, bit2=has_n)
%struct.HotBLP = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  i32, i32, i32, i32
}
; Texture header layout (matches textures_proc.ll / bxdf.ll; field 0 is kind: 0=Const, 1=ImageMap, >=2=Proc)
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }

; Instanced BLAS reference: 0:proto_bvh (PbrtBVH*), 1:worldFromObj (Transform), 2:swaps_handedness
%struct.PbrtInstance = type { ptr, %struct.Transform, i32, ptr }
; 32 bytes exact: Bounds3f (24B) + i32 offset (firstPrim or secondChild) + i16 nPrims + i8 axis + i8 pad
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
; 128-byte (2-CL) 64B-aligned conservatively quantized origin+scale CWBVH8 node:
; CL0 (64B, bytes 0..63):
;   0: origin       [3 x float]          (bytes  0..11)
;   1: valid_mask_f i32                  (bytes 12..15: 0x3F800000 | valid_mask -> normal float, low byte = mask)
;   2: scale        [3 x float]          (bytes 16..27)
;   3: pad0         i32                  (bytes 28..31: pre-order split code)
;   4: qx           [2 x <8 x i8>]       (bytes 32..47: [0]=qmin_x @32, [1]=qmax_x @40)
;   5: qy           [2 x <8 x i8>]       (bytes 48..63: [0]=qmin_y @48, [1]=qmax_y @56)
; CL1 (64B, bytes 64..127):
;   6: qz           [2 x <8 x i8>]       (bytes 64..79: [0]=qmin_z @64, [1]=qmax_z @72)
;   7: child_idx    [8 x i32]            (bytes 80..111)
;   8: child_meta   [8 x i16]            (bytes 112..127, unsigned u16)
; child_meta (zext i16 to i32):
;   0=empty, 1=interior MBVH8Node[child_idx],
;   2..9=single opaque packet (meta-1 triangles),
;   16384..16391=single alpha packet (meta-16383 triangles),
;   16383/32767=multi-packet opaque/alpha leaf,
;   32768/40960/49152=generic/HotBLP/HotCurve leaf.
; The last two classes index the compact LinearBVHNode tail for exact
; binary bounds and a full count. Inline nonzero counts remain readable.
%struct.MBVH8Node = type {
  [3 x float],
  i32,
  [3 x float],
  i32,
  [2 x <8 x i8>],
  [2 x <8 x i8>],
  [2 x <8 x i8>],
  [8 x i32],
  [8 x i16]
}
; 288-byte (9 x 32B AVX2) 32B-aligned hot SoA 8-triangle vertex block (ZERO cold metadata/padding!)
; 0:v0[3], 1:v1[3], 2:v2[3]
%struct.Tri8Verts = type {
  [3 x <8 x float>],
  [3 x <8 x float>],
  [3 x <8 x float>]
}
; 36-byte compact per-triangle alpha record (allocated ONLY for ACTUAL triangles in alpha leaves!)
; 0:mesh_id, 1:tri_idx, 2:alpha_tid (-1=opaque, >=0=tex id), 3:u0, 4:v0, 5:u1, 6:v1, 7:u2, 8:v2
%struct.AlphaLane = type { i32, i32, i32, float, float, float, float, float, float }
; Heap-allocated MBVH8 container stored in PbrtBVH.nodes when PbrtBVH.n_nodes < 0
;  0:raw_mbvh, 1:mbvh_nodes, 2:n_mbvh, 3:n_tri8,
;  4:raw_tri8, 5:tri8_verts, 6:tri8_meta_base ({i32 base, i32 tree}*), 7:tri8_prims (BVHPrimRef*),
;  8:instances (PbrtInstance* or null), 9:n_instances, 10:textures (PbrtTexture* or null),
; 11:raw_hot_curves, 12:hot_curves (64B-aligned HotCurve* or null), 13:n_hot_curves,
; 14:raw_alpha_verts, 15:alpha_verts (Tri8Verts*), 16:alpha_meta_base ({i32 base, i32 tree}*), 17:alpha_lanes (AlphaLane*), 18:n_alpha_blks,
; 19:raw_hot_blps, 20:hot_blps (64B-aligned HotBLP* or null), 21:n_hot_blps,
; 22:cap_flags (bit0=has_tris, bit1=has_curves, bit2=leaf_only_root, bit3=all mesh triangles packed)
%struct.MBVH8Pack = type {
  ptr, ptr, i32, i32,
  ptr, ptr, ptr, ptr,
  ptr, i32, ptr,
  ptr, ptr, i32,
  ptr, ptr, ptr, ptr, i32,
  ptr, ptr, i32, i32
}
; 12-byte AoS traversal stack entry (128 entries = 1.5 KiB)
%struct.MBVH8StackEntry = type { i32, i32, float }
; 8-byte AoS shadow traversal stack entry (128 entries = 1.0 KiB)
%struct.MBVH8StackEntryP = type { i32, i32 }
; Return value of mbvh8_slab_test (keeps t0 in YMM register so 0/1-hit nodes skip stack store!)
%struct.SlabRes = type { i8, <8 x float> }
; Deferred winning hit state + lazy curve/BLP ray prep + ray copy passed by pointer to cold leaf dispatcher
; 0:tmax, 1:win_kind (0=none/si_done, 1=tri, 2=curve, 3=blp), 2:hit,
; 3:win_mid, 4:win_tid, 5:win_b0 (or local t for a curve), 6:win_b1, 7:win_b2,
; 8:win_cid (or win_shape_id for blp), 9:win_s (or win_u for blp), 10:win_v, 11:win_hw, 12:win_nhit,
; 13:c_rl (0.0 until lazily computed), 14:c_irl, 15:cdir, 16:ro, 17:rd,
; 18:winning Tri8 block (~block for alpha), 19:lane. Only read for a compact mesh.
%struct.MBVH8HitState = type {
  float, i32, i32,
  i32, i32, float, float, float,
  i32, float, float, float, %struct.Vec3f,
  float, float, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, i32
}
; Lazy curve ray prep + ray copy for shadow traversal
%struct.CurveRayPrep = type { float, float, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
; Primitive reference stored in BVH leaf order: 8 bytes (mesh_id>=0 tri, -1 shape, -2 curve, -3 instance)
%struct.BVHPrimRef = type { i32, i32 }
%struct.KdNode = type { i32, float }
%struct.KdTree = type {
  ptr, i32, i32,       ; 0:nodes, 1:n_nodes, 2:cap_nodes
  ptr, i32, i32,       ; 3:prim_indices (i32*), 4:n_indices, 5:cap_indices
  ptr, i32,            ; 6:prims (BVHPrimRef*), 7:n_prims
  %struct.Bounds3f     ; 8:world_bounds
}
%struct.KdTodo = type { i32, float, float }

; Build-time primitive info: 32 bytes exact (16B/32B aligned, 2 per cache line!)
;   0: pmin_mid (<4 x float>: x=min.x, y=min.y, z=min.z, w=bitcast i32 mesh_id)
;   1: pmax_tid (<4 x float>: x=max.x, y=max.y, z=max.z, w=bitcast i32 tri_idx)
%struct.BVHBuildPrim = type { <4 x float>, <4 x float> }

; Parallel BVH build & parallel MBVH8 upgrade context structs
%struct.FillTriCtx = type { ptr, ptr, i32, i32 }
%struct.FillCurveCtx = type { ptr, ptr, i32 }
; 64-byte exact per-slice SIMD bounds reduction output (zero false sharing: bmin, bmax, c2min, c2max)
%struct.TopBoundsOut = type { <4 x float>, <4 x float>, <4 x float>, <4 x float> }
%struct.TopBoundsCtx = type { ptr, i32, i32, i32, ptr }
; 448-byte (7 cache lines) 16B-aligned SoA per-slice 12-bucket reduction output (zero false sharing, zero vmaskmovps!)
%struct.TopBucketSlice = type { [12 x <4 x float>], [12 x <4 x float>], [12 x i32], [4 x i32] }
%struct.TopBucketCtx = type { ptr, i32, i32, i32, i32, float, float, ptr }
; Flat parallel split of medium top-frontier nodes (1 node per worker, in-place, zero inner barriers!)
; 0:bprims, 1:top_nodes, 2:med_ids (i32*), 3:med_ok (i32*), 4:base_id
%struct.TopMedCtx = type { ptr, ptr, ptr, ptr, i32 }
; Top-tree node for largest-subtree-first parallel task frontier (carries SIMD box + c2box down!)
; 0:bmin, 1:bmax, 2:c2min, 3:c2max, 4:left (-1=leaf, -2=unsplit leaf, >=0=interior),
; 5:right, 6:axis, 7:start, 8:end, 9:depth, 10:dst_off, 11:in_scratch (0=bprims, 1=scratch_aligned)
%struct.TopNode = type { <4 x float>, <4 x float>, <4 x float>, <4 x float>, i32, i32, i32, i32, i32, i32, i32, i32 }
; 0:bprims, 1:tmp_nodes, 2:ordered, 3:top_nodes, 4:task_top_ids, 5:task_src, 6:task_cnt, 7:leaf_stop, 8:task_order
%struct.BVHBuildTaskCtx = type { ptr, ptr, ptr, ptr, ptr, ptr, ptr, i32, ptr }
%struct.BVHRelocCtx = type { ptr, ptr, ptr, ptr, ptr }
%struct.SubInfoTask = type { i32, i32 }
%struct.SubInfoCtx = type { ptr, ptr, ptr, ptr, ptr, i32, ptr }
%struct.MBVH8Frontier = type { i32, i32, i32 }
; 0:bin_nodes, 1:sub_info, 2:ftasks, 3:cnt_m, 4:cnt_t8, 5:cnt_t8t, 6:cnt_hc, 7:cnt_a, 8:cnt_at, 9:cnt_blp
%struct.MBVH8CountCtx = type { ptr, ptr, ptr, ptr, ptr, ptr, ptr, ptr, ptr, ptr }
; 0:bin_nodes, 1:sub_info, 2:prims, 3:meshes, 4:curves,
; 5:fin_mbvh, 6:fin_tri_verts, 7:fin_tri_base, 8:fin_tri_prims, 9:fin_hc,
; 10:ftasks, 11:base_m, 12:base_t8, 13:base_t8t, 14:base_hc, 15:res_idx, 16:res_meta,
; 17:fin_alpha_verts, 18:fin_alpha_base, 19:fin_alpha_lanes, 20:base_a, 21:base_at, 22:ft_order,
; 23:shapes, 24:has_tex, 25:fin_blp, 26:base_blp
%struct.MBVH8CollapseCtx = type {
  ptr, ptr, ptr, ptr, ptr,
  ptr, ptr, ptr, ptr, ptr,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  ptr, ptr, ptr, ptr, ptr, ptr,
  ptr, i32, ptr, ptr
}
; Temporary heap-allocated scratch for 256-top-node / 2048-frontier parallel MBVH8 collapse (~185 KiB, freed before finish_pack)
; 18:ft_order, 19:ft_weight, 20:cnt_blp, 21:base_blp
%struct.MBVH8ParScratch = type {
  [256 x [8 x i32]],
  [256 x i32],
  [256 x [8 x i32]],
  [2048 x %struct.MBVH8Frontier],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32],
  [2048 x i32]
}

; %struct.PbrtBVH: 0:nodes, 1:n_nodes, 2:prims, 3:n_prims, 4:meshes, 5:n_meshes, 6:world_bounds,
;                  7:shapes, 8:n_shapes, 9:curves, 10:n_curves, 11:kdtree
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare void @pbrt_error_exit(ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare float @llvm.fabs.f32(float)
declare float @llvm.minnum.f32(float, float)
declare i32 @pbrt_tree_code(ptr, i32, ptr, i32) nounwind memory(read)
declare i32 @pbrt_ray_octant(%struct.Vec3f) nounwind memory(none)
declare i64 @pbrt_tree_groups(i32, i32) nounwind memory(none)
declare %struct.Bounds3f @pbrt_tri8_bounds(ptr, i8) nounwind memory(read)
declare i32 @pbrt_tri_intersect_core(%struct.Vec3f, %struct.Vec3f, float, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr, ptr, ptr, ptr) nounwind memory(argmem: write)
declare i32 @pbrt_tri8_intersect_lane(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr, ptr) nounwind
declare i1 @pbrt_leaf_hit(%struct.Bounds3f, %struct.Vec3f, %struct.Vec3f, float, i1) nounwind memory(none)
declare <4 x float> @llvm.minimumnum.v4f32(<4 x float>, <4 x float>)
declare <4 x float> @llvm.maximumnum.v4f32(<4 x float>, <4 x float>)
declare double @llvm.floor.f64(double)
declare double @llvm.ceil.f64(double)
declare float @llvm.sqrt.f32(float)
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare float @llvm.fma.f32(float, float, float)
declare <8 x float> @llvm.fma.v8f32(<8 x float>, <8 x float>, <8 x float>)
declare float @llvm.fmuladd.f32(float, float, float)
declare <8 x float> @llvm.fmuladd.v8f32(<8 x float>, <8 x float>, <8 x float>)
declare i8 @llvm.cttz.i8(i8, i1)
declare i8 @llvm.ctpop.i8(i8)
declare i64 @llvm.umin.i64(i64, i64)
declare i64 @llvm.umax.i64(i64, i64)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.prefetch.p0(ptr, i32 immarg, i32 immarg, i32 immarg)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare void @pbrt_mat4_apply_ray_tmax(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr) nounwind
declare float @pbrt_mat4_apply_ray_offset(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr) nounwind
declare float @pbrt_restore_ray_parameter(float, float) nounwind memory(none)
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: read)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_rotation_bounds(ptr, %struct.Bounds3f, %struct.Bounds3f)
declare ptr @pbrt_instance_transform_at(ptr, ptr, float, ptr)
declare %struct.Bounds3f @pbrt_xform_apply_bounds(ptr, %struct.Bounds3f)
declare float @pbrt_eval_texture_float_full(ptr, i32, float, %struct.Vec3f, i32, %struct.Vec2f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)
declare i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f)
declare %struct.Bounds3f @pbrt_tri_bounds(ptr, i32)
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_tri_intersect_p(ptr, i32, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_tri_face_index(ptr readonly captures(none), i32) nounwind memory(read)
declare void @pbrt_tri_fill_si_lane(ptr, i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr)
declare %struct.Bounds3f @pbrt_shape_bounds(ptr)
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare void @pbrt_blp_pack_hot(ptr, i32, i32, ptr)
declare i32 @pbrt_blp_intersect_hot(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr)
declare void @pbrt_bilinear_fill_si(ptr, i32, %struct.Vec3f, float, float, float, ptr)
declare ptr @pbrt_curve_resolve(ptr, i64, ptr)
declare %struct.Bounds3f @pbrt_curve_bounds(ptr)
declare i32 @pbrt_curve_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_curve_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_curve_intersect_hot(ptr, ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr, ptr, ptr, ptr)
declare i32 @pbrt_curve_intersect_raw(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr, ptr, ptr, ptr)
declare void @pbrt_curve_fill_si(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, float, float, float, float, %struct.Vec3f, ptr)
declare i32 @pbrt_build_hlbvh(ptr, i32, ptr, ptr, ptr)
declare ptr @pbrt_build_kdtree(ptr, i32, ptr, ptr, ptr)
declare { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f, %struct.Vec3f, %struct.Vec3f, float, i1) nounwind memory(none)
declare void @pbrt_kdtree_free(ptr)

; ============================================================================
; Inlined Fast Bounds, SIMD & Constant Gamma Helpers (zero external calls!)
; ============================================================================

; Exact inline pbrt_gamma(n) = (n * 2^-24) / (1 - n * 2^-24) -> constant-folds at O3!
define internal float @gamma_const(i32 %n) nounwind memory(none) alwaysinline {
entry:
  %nf = sitofp i32 %n to float
  %ne = fmul float %nf, f0x33800000
  %den = fsub float 1.0, %ne
  %res = fdiv float %ne, %den
  ret float %res
}

define internal float @fmin_s(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp olt float %a, %b
  %r = select i1 %c, float %a, float %b
  ret float %r
}

define internal float @fmax_s(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp ogt float %a, %b
  %r = select i1 %c, float %a, float %b
  ret float %r
}

define internal <4 x float> @vmin4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %r = call <4 x float> @llvm.minimumnum.v4f32(<4 x float> %a, <4 x float> %b)
  ret <4 x float> %r
}

define internal <4 x float> @vmax4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %r = call <4 x float> @llvm.maximumnum.v4f32(<4 x float> %a, <4 x float> %b)
  ret <4 x float> %r
}

define internal <4 x float> @v4_inf_pos() nounwind memory(none) alwaysinline {
entry:
  ret <4 x float> <float f0x7F800000, float f0x7F800000, float f0x7F800000, float 0.0>
}

define internal <4 x float> @v4_inf_neg() nounwind memory(none) alwaysinline {
entry:
  ret <4 x float> <float f0xFF800000, float f0xFF800000, float f0xFF800000, float 0.0>
}

define internal %struct.Bounds3f @v4_to_bounds3(<4 x float> %mn, <4 x float> %mx) nounwind memory(none) alwaysinline {
entry:
  %nx = extractelement <4 x float> %mn, i32 0
  %ny = extractelement <4 x float> %mn, i32 1
  %nz = extractelement <4 x float> %mn, i32 2
  %xx = extractelement <4 x float> %mx, i32 0
  %xy = extractelement <4 x float> %mx, i32 1
  %xz = extractelement <4 x float> %mx, i32 2
  %v0 = insertvalue %struct.Vec3f undef, float %nx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ny, 1
  %vn = insertvalue %struct.Vec3f %v1, float %nz, 2
  %w0 = insertvalue %struct.Vec3f undef, float %xx, 0
  %w1 = insertvalue %struct.Vec3f %w0, float %xy, 1
  %vx = insertvalue %struct.Vec3f %w1, float %xz, 2
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %vn, 0
  %b1 = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %vx, 1
  ret %struct.Bounds3f %b1
}

define internal float @box_sa_v4(<4 x float> %mn, <4 x float> %mx) nounwind memory(none) alwaysinline {
entry:
  %mn_z = insertelement <4 x float> %mn, float 0.0, i32 3
  %mx_z = insertelement <4 x float> %mx, float 0.0, i32 3
  %d = fsub <4 x float> %mx_z, %mn_z
  %dx = extractelement <4 x float> %d, i32 0
  %dy = extractelement <4 x float> %d, i32 1
  %dz = extractelement <4 x float> %d, i32 2
  %bx = fcmp ult float %dx, 0.0
  %by = fcmp ult float %dy, 0.0
  %bz = fcmp ult float %dz, 0.0
  %b01 = or i1 %bx, %by
  %bad = or i1 %b01, %bz
  %xy = fmul float %dx, %dy
  %xz.mul = fmul float %dx, %dz
  %xz = fadd float %xy, %xz.mul
  %s.mul = fmul float %dy, %dz
  %s = fadd float %xz, %s.mul
  %sa = fmul float 2.0, %s
  %res = select i1 %bad, float 0.0, float %sa
  ret float %res
}

define internal i32 @v4_max_dim(<4 x float> %mn, <4 x float> %mx) nounwind memory(none) alwaysinline {
entry:
  %d = fsub <4 x float> %mx, %mn
  %dx = extractelement <4 x float> %d, i32 0
  %dy = extractelement <4 x float> %d, i32 1
  %dz = extractelement <4 x float> %d, i32 2
  %x_gt_y = fcmp ogt float %dx, %dy
  %x_gt_z = fcmp ogt float %dx, %dz
  %y_gt_z = fcmp ogt float %dy, %dz
  %rx = select i1 %x_gt_z, i32 0, i32 2
  %ry = select i1 %y_gt_z, i32 1, i32 2
  %r = select i1 %x_gt_y, i32 %rx, i32 %ry
  ret i32 %r
}

define internal float @v4_axis(<4 x float> %v, i32 %ax) nounwind memory(none) alwaysinline {
entry:
  %x = extractelement <4 x float> %v, i32 0
  %y = extractelement <4 x float> %v, i32 1
  %z = extractelement <4 x float> %v, i32 2
  %is0 = icmp eq i32 %ax, 0
  %is1 = icmp eq i32 %ax, 1
  %r0 = select i1 %is1, float %y, float %z
  %r = select i1 %is0, float %x, float %r0
  ret float %r
}

define internal void @pack_build_prim(ptr %dst, i32 %mid, i32 %tid, %struct.Bounds3f %box) nounwind alwaysinline {
entry:
  %mn = extractvalue %struct.Bounds3f %box, 0
  %mx = extractvalue %struct.Bounds3f %box, 1
  %mnx = extractvalue %struct.Vec3f %mn, 0
  %mny = extractvalue %struct.Vec3f %mn, 1
  %mnz = extractvalue %struct.Vec3f %mn, 2
  %mxx = extractvalue %struct.Vec3f %mx, 0
  %mxy = extractvalue %struct.Vec3f %mx, 1
  %mxz = extractvalue %struct.Vec3f %mx, 2
  %mf = bitcast i32 %mid to float
  %tf = bitcast i32 %tid to float
  %v0 = insertelement <4 x float> undef, float %mnx, i32 0
  %v1 = insertelement <4 x float> %v0, float %mny, i32 1
  %v2 = insertelement <4 x float> %v1, float %mnz, i32 2
  %pmin = insertelement <4 x float> %v2, float %mf, i32 3
  %w0 = insertelement <4 x float> undef, float %mxx, i32 0
  %w1 = insertelement <4 x float> %w0, float %mxy, i32 1
  %w2 = insertelement <4 x float> %w1, float %mxz, i32 2
  %pmax = insertelement <4 x float> %w2, float %tf, i32 3
  %d0 = getelementptr %struct.BVHBuildPrim, ptr %dst, i64 0, i32 0
  %d1 = getelementptr %struct.BVHBuildPrim, ptr %dst, i64 0, i32 1
  store <4 x float> %pmin, ptr %d0, align 16
  store <4 x float> %pmax, ptr %d1, align 16
  ret void
}

; Vectorized <4 x float> bounds & 2*centroid bounds reduction over bprims[start..end)
define internal void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %end, ptr %out_bmin, ptr %out_bmax, ptr %out_c2min, ptr %out_c2max) nounwind alwaysinline {
entry:
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %s64 = sext i32 %start to i64
  %e64 = sext i32 %end to i64
  %empty = icmp sge i64 %s64, %e64
  br i1 %empty, label %done_empty, label %loop

done_empty:
  store <4 x float> %inf_p, ptr %out_bmin, align 16
  store <4 x float> %inf_n, ptr %out_bmax, align 16
  store <4 x float> %inf_p, ptr %out_c2min, align 16
  store <4 x float> %inf_n, ptr %out_c2max, align 16
  ret void

loop:
  %i = phi i64 [ %s64, %entry ], [ %i1, %loop ]
  %bmn = phi <4 x float> [ %inf_p, %entry ], [ %bmn1, %loop ]
  %bmx = phi <4 x float> [ %inf_n, %entry ], [ %bmx1, %loop ]
  %cmn = phi <4 x float> [ %inf_p, %entry ], [ %cmn1, %loop ]
  %cmx = phi <4 x float> [ %inf_n, %entry ], [ %cmx1, %loop ]
  %bp = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %i
  %p0 = getelementptr %struct.BVHBuildPrim, ptr %bp, i64 0, i32 0
  %p1 = getelementptr %struct.BVHBuildPrim, ptr %bp, i64 0, i32 1
  %vmn = load <4 x float>, ptr %p0, align 16
  %vmx = load <4 x float>, ptr %p1, align 16
  %vmn_z = insertelement <4 x float> %vmn, float 0.0, i32 3
  %vmx_z = insertelement <4 x float> %vmx, float 0.0, i32 3
  %bmn1 = call <4 x float> @vmin4(<4 x float> %bmn, <4 x float> %vmn_z)
  %bmx1 = call <4 x float> @vmax4(<4 x float> %bmx, <4 x float> %vmx_z)
  %c2v = fadd <4 x float> %vmn_z, %vmx_z
  %cmn1 = call <4 x float> @vmin4(<4 x float> %cmn, <4 x float> %c2v)
  %cmx1 = call <4 x float> @vmax4(<4 x float> %cmx, <4 x float> %c2v)
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, %e64
  br i1 %more, label %loop, label %done

done:
  store <4 x float> %bmn1, ptr %out_bmin, align 16
  store <4 x float> %bmx1, ptr %out_bmax, align 16
  store <4 x float> %cmn1, ptr %out_c2min, align 16
  store <4 x float> %cmx1, ptr %out_c2max, align 16
  ret void
}

define internal %struct.Bounds3f @box_empty() nounwind memory(none) alwaysinline {
entry:
  %mn0 = insertvalue %struct.Vec3f undef, float f0x7F800000, 0
  %mn1 = insertvalue %struct.Vec3f %mn0, float f0x7F800000, 1
  %mn = insertvalue %struct.Vec3f %mn1, float f0x7F800000, 2
  %mx0 = insertvalue %struct.Vec3f undef, float f0xFF800000, 0
  %mx1 = insertvalue %struct.Vec3f %mx0, float f0xFF800000, 1
  %mx = insertvalue %struct.Vec3f %mx1, float f0xFF800000, 2
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %mn, 0
  %b1 = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %mx, 1
  ret %struct.Bounds3f %b1
}

define internal %struct.Bounds3f @box_union_box(%struct.Bounds3f %a, %struct.Bounds3f %b) nounwind memory(none) alwaysinline {
entry:
  %amn = extractvalue %struct.Bounds3f %a, 0
  %amx = extractvalue %struct.Bounds3f %a, 1
  %bmn = extractvalue %struct.Bounds3f %b, 0
  %bmx = extractvalue %struct.Bounds3f %b, 1
  %anx = extractvalue %struct.Vec3f %amn, 0
  %any = extractvalue %struct.Vec3f %amn, 1
  %anz = extractvalue %struct.Vec3f %amn, 2
  %axx = extractvalue %struct.Vec3f %amx, 0
  %axy = extractvalue %struct.Vec3f %amx, 1
  %axz = extractvalue %struct.Vec3f %amx, 2
  %bnx = extractvalue %struct.Vec3f %bmn, 0
  %bny = extractvalue %struct.Vec3f %bmn, 1
  %bnz = extractvalue %struct.Vec3f %bmn, 2
  %bxx = extractvalue %struct.Vec3f %bmx, 0
  %bxy = extractvalue %struct.Vec3f %bmx, 1
  %bxz = extractvalue %struct.Vec3f %bmx, 2
  %nx = call float @fmin_s(float %anx, float %bnx)
  %ny = call float @fmin_s(float %any, float %bny)
  %nz = call float @fmin_s(float %anz, float %bnz)
  %xx = call float @fmax_s(float %axx, float %bxx)
  %xy = call float @fmax_s(float %axy, float %bxy)
  %xz = call float @fmax_s(float %axz, float %bxz)
  %mn0 = insertvalue %struct.Vec3f undef, float %nx, 0
  %mn1 = insertvalue %struct.Vec3f %mn0, float %ny, 1
  %mn = insertvalue %struct.Vec3f %mn1, float %nz, 2
  %mx0 = insertvalue %struct.Vec3f undef, float %xx, 0
  %mx1 = insertvalue %struct.Vec3f %mx0, float %xy, 1
  %mx = insertvalue %struct.Vec3f %mx1, float %xz, 2
  %r0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %mn, 0
  %r1 = insertvalue %struct.Bounds3f %r0, %struct.Vec3f %mx, 1
  ret %struct.Bounds3f %r1
}

define internal float @box_sa(%struct.Bounds3f %b) nounwind memory(none) alwaysinline {
entry:
  %mn = extractvalue %struct.Bounds3f %b, 0
  %mx = extractvalue %struct.Bounds3f %b, 1
  %mnx = extractvalue %struct.Vec3f %mn, 0
  %mny = extractvalue %struct.Vec3f %mn, 1
  %mnz = extractvalue %struct.Vec3f %mn, 2
  %mxx = extractvalue %struct.Vec3f %mx, 0
  %mxy = extractvalue %struct.Vec3f %mx, 1
  %mxz = extractvalue %struct.Vec3f %mx, 2
  %dx = fsub float %mxx, %mnx
  %dy = fsub float %mxy, %mny
  %dz = fsub float %mxz, %mnz
  %bx = fcmp ult float %dx, 0.0
  %by = fcmp ult float %dy, 0.0
  %bz = fcmp ult float %dz, 0.0
  %b01 = or i1 %bx, %by
  %bad = or i1 %b01, %bz
  %xy = fmul float %dx, %dy
  %xz.mul = fmul float %dx, %dz
  %xz = fadd float %xy, %xz.mul
  %s.mul = fmul float %dy, %dz
  %s = fadd float %xz, %s.mul
  %sa = fmul float 2.0, %s
  %res = select i1 %bad, float 0.0, float %sa
  ret float %res
}

define internal i32 @box_max_dim(%struct.Bounds3f %b) nounwind memory(none) alwaysinline {
entry:
  %mn = extractvalue %struct.Bounds3f %b, 0
  %mx = extractvalue %struct.Bounds3f %b, 1
  %mnx = extractvalue %struct.Vec3f %mn, 0
  %mny = extractvalue %struct.Vec3f %mn, 1
  %mnz = extractvalue %struct.Vec3f %mn, 2
  %mxx = extractvalue %struct.Vec3f %mx, 0
  %mxy = extractvalue %struct.Vec3f %mx, 1
  %mxz = extractvalue %struct.Vec3f %mx, 2
  %dx = fsub float %mxx, %mnx
  %dy = fsub float %mxy, %mny
  %dz = fsub float %mxz, %mnz
  %x_gt_y = fcmp ogt float %dx, %dy
  %x_gt_z = fcmp ogt float %dx, %dz
  %y_gt_z = fcmp ogt float %dy, %dz
  %rx = select i1 %x_gt_z, i32 0, i32 2
  %ry = select i1 %y_gt_z, i32 1, i32 2
  %r = select i1 %x_gt_y, i32 %rx, i32 %ry
  ret i32 %r
}

define internal float @v3_axis(%struct.Vec3f %v, i32 %ax) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %is0 = icmp eq i32 %ax, 0
  %is1 = icmp eq i32 %ax, 1
  %r0 = select i1 %is1, float %y, float %z
  %r = select i1 %is0, float %x, float %r0
  ret float %r
}

declare i32 @pbrt_non_sah_split(ptr, i32, i32, i32, i1, float, float) nounwind

; Use the same normalized coordinate for both binning and partitioning.
; The reciprocal of a small extent can overflow.
define internal float @bucket(float %x, float %low, float %extent) nounwind alwaysinline memory(none) {
entry:
  %d = fsub float %x, %low
  %unit = fdiv float %d, %extent
  %b = fmul float 12.0, %unit
  %a = call float @llvm.fabs.f32(float %b)
  %finite = fcmp olt float %a, f0x7F800000
  %greater = fcmp ogt float %x, %low
  %fallback = select i1 %greater, float 12.0, float 0.0
  %v = select i1 %finite, float %b, float %fallback
  ret float %v
}

define internal i32 @hoare_partition_bprims_bounds(ptr %bprims, i32 %start, i32 %end, i32 %dim, float %c2min, float %c2ext, float %thresh, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx) nounwind alwaysinline {
entry:
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %dim64 = zext i32 %dim to i64
  %hi_init = sub i32 %end, 1
  br label %outer

outer:
  %lo = phi i32 [ %start, %entry ], [ %lo_next, %do_swap ]
  %hi = phi i32 [ %hi_init, %entry ], [ %hi_next, %do_swap ]
  %lbmn_o = phi <4 x float> [ %inf_p, %entry ], [ %lbmn_sw, %do_swap ]
  %lbmx_o = phi <4 x float> [ %inf_n, %entry ], [ %lbmx_sw, %do_swap ]
  %lc2mn_o = phi <4 x float> [ %inf_p, %entry ], [ %lc2mn_sw, %do_swap ]
  %lc2mx_o = phi <4 x float> [ %inf_n, %entry ], [ %lc2mx_sw, %do_swap ]
  %rbmn_o = phi <4 x float> [ %inf_p, %entry ], [ %rbmn_sw, %do_swap ]
  %rbmx_o = phi <4 x float> [ %inf_n, %entry ], [ %rbmx_sw, %do_swap ]
  %rc2mn_o = phi <4 x float> [ %inf_p, %entry ], [ %rc2mn_sw, %do_swap ]
  %rc2mx_o = phi <4 x float> [ %inf_n, %entry ], [ %rc2mx_sw, %do_swap ]
  br label %scan_lo

scan_lo:
  %li = phi i32 [ %lo, %outer ], [ %li1, %lo_adv ]
  %lbmn_l = phi <4 x float> [ %lbmn_o, %outer ], [ %lbmn_la, %lo_adv ]
  %lbmx_l = phi <4 x float> [ %lbmx_o, %outer ], [ %lbmx_la, %lo_adv ]
  %lc2mn_l = phi <4 x float> [ %lc2mn_o, %outer ], [ %lc2mn_la, %lo_adv ]
  %lc2mx_l = phi <4 x float> [ %lc2mx_o, %outer ], [ %lc2mx_la, %lo_adv ]
  %lo_ok = icmp sle i32 %li, %hi
  br i1 %lo_ok, label %lo_chk, label %done_store

lo_chk:
  %li64 = sext i32 %li to i64
  %lp = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %li64
  %lp0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %lp, i64 0, i32 0
  %lp1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %lp, i64 0, i32 1
  %la0p = getelementptr inbounds float, ptr %lp0, i64 %dim64
  %la1p = getelementptr inbounds float, ptr %lp1, i64 %dim64
  %la0 = load float, ptr %la0p, align 4
  %la1 = load float, ptr %la1p, align 4
  %lca = fadd float %la0, %la1
  %l_mn = load <4 x float>, ptr %lp0, align 16
  %l_mx = load <4 x float>, ptr %lp1, align 16
  %l_mn_z = insertelement <4 x float> %l_mn, float 0.0, i32 3
  %l_mx_z = insertelement <4 x float> %l_mx, float 0.0, i32 3
  %l_c2 = fadd <4 x float> %l_mn_z, %l_mx_z
  %l_pos = call float @bucket(float %lca, float %c2min, float %c2ext)
  %l_left = fcmp olt float %l_pos, %thresh
  br i1 %l_left, label %lo_adv, label %chk_cross

lo_adv:
  %lbmn_la = call <4 x float> @vmin4(<4 x float> %lbmn_l, <4 x float> %l_mn_z)
  %lbmx_la = call <4 x float> @vmax4(<4 x float> %lbmx_l, <4 x float> %l_mx_z)
  %lc2mn_la = call <4 x float> @vmin4(<4 x float> %lc2mn_l, <4 x float> %l_c2)
  %lc2mx_la = call <4 x float> @vmax4(<4 x float> %lc2mx_l, <4 x float> %l_c2)
  %li1 = add nsw i32 %li, 1
  br label %scan_lo

chk_cross:
  %crossed0 = icmp sge i32 %li, %hi
  br i1 %crossed0, label %done_add_l_to_r, label %scan_hi

scan_hi:
  %ri = phi i32 [ %hi, %chk_cross ], [ %ri1, %hi_adv ]
  %rbmn_h = phi <4 x float> [ %rbmn_o, %chk_cross ], [ %rbmn_ha, %hi_adv ]
  %rbmx_h = phi <4 x float> [ %rbmx_o, %chk_cross ], [ %rbmx_ha, %hi_adv ]
  %rc2mn_h = phi <4 x float> [ %rc2mn_o, %chk_cross ], [ %rc2mn_ha, %hi_adv ]
  %rc2mx_h = phi <4 x float> [ %rc2mx_o, %chk_cross ], [ %rc2mx_ha, %hi_adv ]
  %hi_ok = icmp sgt i32 %ri, %li
  br i1 %hi_ok, label %hi_chk, label %done_add_l_to_r

hi_chk:
  %ri64 = sext i32 %ri to i64
  %rp = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %ri64
  %rp0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %rp, i64 0, i32 0
  %rp1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %rp, i64 0, i32 1
  %ra0p = getelementptr inbounds float, ptr %rp0, i64 %dim64
  %ra1p = getelementptr inbounds float, ptr %rp1, i64 %dim64
  %ra0 = load float, ptr %ra0p, align 4
  %ra1 = load float, ptr %ra1p, align 4
  %rca = fadd float %ra0, %ra1
  %r_mn = load <4 x float>, ptr %rp0, align 16
  %r_mx = load <4 x float>, ptr %rp1, align 16
  %r_mn_z = insertelement <4 x float> %r_mn, float 0.0, i32 3
  %r_mx_z = insertelement <4 x float> %r_mx, float 0.0, i32 3
  %r_c2 = fadd <4 x float> %r_mn_z, %r_mx_z
  %r_pos = call float @bucket(float %rca, float %c2min, float %c2ext)
  %r_left = fcmp olt float %r_pos, %thresh
  br i1 %r_left, label %do_swap, label %hi_adv

hi_adv:
  %rbmn_ha = call <4 x float> @vmin4(<4 x float> %rbmn_h, <4 x float> %r_mn_z)
  %rbmx_ha = call <4 x float> @vmax4(<4 x float> %rbmx_h, <4 x float> %r_mx_z)
  %rc2mn_ha = call <4 x float> @vmin4(<4 x float> %rc2mn_h, <4 x float> %r_c2)
  %rc2mx_ha = call <4 x float> @vmax4(<4 x float> %rc2mx_h, <4 x float> %r_c2)
  %ri1 = sub nsw i32 %ri, 1
  br label %scan_hi

do_swap:
  store <4 x float> %r_mn, ptr %lp0, align 16
  store <4 x float> %r_mx, ptr %lp1, align 16
  store <4 x float> %l_mn, ptr %rp0, align 16
  store <4 x float> %l_mx, ptr %rp1, align 16
  %lbmn_sw = call <4 x float> @vmin4(<4 x float> %lbmn_l, <4 x float> %r_mn_z)
  %lbmx_sw = call <4 x float> @vmax4(<4 x float> %lbmx_l, <4 x float> %r_mx_z)
  %lc2mn_sw = call <4 x float> @vmin4(<4 x float> %lc2mn_l, <4 x float> %r_c2)
  %lc2mx_sw = call <4 x float> @vmax4(<4 x float> %lc2mx_l, <4 x float> %r_c2)
  %rbmn_sw = call <4 x float> @vmin4(<4 x float> %rbmn_h, <4 x float> %l_mn_z)
  %rbmx_sw = call <4 x float> @vmax4(<4 x float> %rbmx_h, <4 x float> %l_mx_z)
  %rc2mn_sw = call <4 x float> @vmin4(<4 x float> %rc2mn_h, <4 x float> %l_c2)
  %rc2mx_sw = call <4 x float> @vmax4(<4 x float> %rc2mx_h, <4 x float> %l_c2)
  %lo_next = add i32 %li, 1
  %hi_next = sub i32 %ri, 1
  br label %outer

done_add_l_to_r:
  %rbmn_c = phi <4 x float> [ %rbmn_o, %chk_cross ], [ %rbmn_h, %scan_hi ]
  %rbmx_c = phi <4 x float> [ %rbmx_o, %chk_cross ], [ %rbmx_h, %scan_hi ]
  %rc2mn_c = phi <4 x float> [ %rc2mn_o, %chk_cross ], [ %rc2mn_h, %scan_hi ]
  %rc2mx_c = phi <4 x float> [ %rc2mx_o, %chk_cross ], [ %rc2mx_h, %scan_hi ]
  %rbmn_f = call <4 x float> @vmin4(<4 x float> %rbmn_c, <4 x float> %l_mn_z)
  %rbmx_f = call <4 x float> @vmax4(<4 x float> %rbmx_c, <4 x float> %l_mx_z)
  %rc2mn_f = call <4 x float> @vmin4(<4 x float> %rc2mn_c, <4 x float> %l_c2)
  %rc2mx_f = call <4 x float> @vmax4(<4 x float> %rc2mx_c, <4 x float> %l_c2)
  br label %done_store

done_store:
  %rbmn_fin = phi <4 x float> [ %rbmn_o, %scan_lo ], [ %rbmn_f, %done_add_l_to_r ]
  %rbmx_fin = phi <4 x float> [ %rbmx_o, %scan_lo ], [ %rbmx_f, %done_add_l_to_r ]
  %rc2mn_fin = phi <4 x float> [ %rc2mn_o, %scan_lo ], [ %rc2mn_f, %done_add_l_to_r ]
  %rc2mx_fin = phi <4 x float> [ %rc2mx_o, %scan_lo ], [ %rc2mx_f, %done_add_l_to_r ]
  store <4 x float> %lbmn_l, ptr %out_lbmn, align 16
  store <4 x float> %lbmx_l, ptr %out_lbmx, align 16
  store <4 x float> %lc2mn_l, ptr %out_lc2mn, align 16
  store <4 x float> %lc2mx_l, ptr %out_lc2mx, align 16
  store <4 x float> %rbmn_fin, ptr %out_rbmn, align 16
  store <4 x float> %rbmx_fin, ptr %out_rbmx, align 16
  store <4 x float> %rc2mn_fin, ptr %out_rc2mn, align 16
  store <4 x float> %rc2mx_fin, ptr %out_rc2mx, align 16
  ret i32 %li
}

; Recursive 12-bucket SAH builder directly emitting DFS pre-order LinearBVHNode array!
; Receives exact (bmin, bmax, c2min, c2max) from parent partition (zero bounds_loop!),
; zeroes lane 3 before all FP ops (zero denormal vsubps assists!), and applies the leaf cost after SAH partition selection.
; Interior nodes keep a zero count and a split axis. Leaves use that
; otherwise spare axis and pad for the upper bits of a 31-bit count.
define internal i32 @leaf_count(ptr readonly captures(none) %address) nounwind alwaysinline memory(argmem: read) {
entry:
  %small = load i16, ptr %address, align 2
  %lo = zext i16 %small to i32
  %extended = icmp slt i16 %small, 0
  br i1 %extended, label %large, label %compact, !prof !0
compact:
  ret i32 %lo
large:
  %p = getelementptr i16, ptr %address, i64 1
  %word = load i16, ptr %p, align 2
  %hi = zext i16 %word to i32
  %upper = shl i32 %hi, 15
  %lower = and i32 %lo, 32767
  %full = or i32 %lower, %upper
  ret i32 %full
}

define internal i32 @bvh_build_rec(ptr %bprims, i32 %start, i32 %end, i32 %depth, i32 %policy, <4 x float> %bmin_in, <4 x float> %bmax_in, <4 x float> %c2min_in, <4 x float> %c2max_in, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p) nounwind {
entry:
  %bk_min = alloca [12 x <4 x float>], align 16
  %bk_max = alloca [12 x <4 x float>], align 16
  %bk_cnt = alloca [12 x i32], align 16
  %costs = alloca [11 x float], align 4
  %lbmn_a = alloca <4 x float>, align 16
  %lbmx_a = alloca <4 x float>, align 16
  %lc2mn_a = alloca <4 x float>, align 16
  %lc2mx_a = alloca <4 x float>, align 16
  %rbmn_a = alloca <4 x float>, align 16
  %rbmx_a = alloca <4 x float>, align 16
  %rc2mn_a = alloca <4 x float>, align 16
  %rc2mx_a = alloca <4 x float>, align 16

  %my_idx = load i32, ptr %node_cnt_p, align 4
  %my_next = add i32 %my_idx, 1
  store i32 %my_next, ptr %node_cnt_p, align 4
  %my64 = sext i32 %my_idx to i64
  %node_p = getelementptr %struct.LinearBVHNode, ptr %nodes, i64 %my64

  %box_n = call %struct.Bounds3f @v4_to_bounds3(<4 x float> %bmin_in, <4 x float> %bmax_in)
  %n_prims = sub i32 %end, %start
  %np_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 0
  store %struct.Bounds3f %box_n, ptr %np_p, align 4

  %one = icmp sle i32 %n_prims, 1
  %surface = call float @box_sa_v4(<4 x float> %bmin_in, <4 x float> %bmax_in)
  %flat_box = fcmp oeq float %surface, 0.0
  %le_leaf = or i1 %one, %flat_box
  %deep_cap = icmp sge i32 %depth, 126
  %mk_leaf0 = or i1 %le_leaf, %deep_cap
  br i1 %mk_leaf0, label %make_leaf, label %chk_axis

chk_axis:
  %dim = call i32 @v4_max_dim(<4 x float> %c2min_in, <4 x float> %c2max_in)
  %c2min = call float @v4_axis(<4 x float> %c2min_in, i32 %dim)
  %c2max = call float @v4_axis(<4 x float> %c2max_in, i32 %dim)
  %c2ext = fsub float %c2max, %c2min
  %degen = fcmp ule float %c2ext, 0.0
  br i1 %degen, label %make_leaf, label %chk_depth_bal

chk_depth_bal:
  %special = icmp slt i32 %policy, 0
  br i1 %special, label %non_sah, label %sah_depth

non_sah:
  %middle = icmp eq i32 %policy, -2
  %custom = call i32 @pbrt_non_sah_split(ptr %bprims, i32 %start, i32 %end, i32 %dim, i1 %middle, float %c2min, float %c2max)
  call void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %custom, ptr %lbmn_a, ptr %lbmx_a, ptr %lc2mn_a, ptr %lc2mx_a)
  call void @compute_bounds_v4(ptr %bprims, i32 %custom, i32 %end, ptr %rbmn_a, ptr %rbmx_a, ptr %rc2mn_a, ptr %rc2mx_a)
  br label %build_children

sah_depth:
  ; D3-C1: Switch to balanced equal-counts splits at depth >= 64 so tree depth never exceeds 96 (< 128 stack)!
  %need_bal = icmp sge i32 %depth, 64
  br i1 %need_bal, label %equal_split, label %chk_two

equal_split:
  %half_cnt = ashr i32 %n_prims, 1
  %eq_mid = add i32 %start, %half_cnt
  call void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %eq_mid, ptr %lbmn_a, ptr %lbmx_a, ptr %lc2mn_a, ptr %lc2mx_a)
  call void @compute_bounds_v4(ptr %bprims, i32 %eq_mid, i32 %end, ptr %rbmn_a, ptr %rbmx_a, ptr %rc2mn_a, ptr %rc2mx_a)
  br label %build_children

chk_two:
  %is_two = icmp eq i32 %n_prims, 2
  br i1 %is_two, label %split_two, label %sah_init

split_two:
  %s0_64 = sext i32 %start to i64
  %s1_32 = add i32 %start, 1
  %s1_64 = sext i32 %s1_32 to i64
  %bp0 = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %s0_64
  %bp1 = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %s1_64
  %bp0_0 = getelementptr %struct.BVHBuildPrim, ptr %bp0, i64 0, i32 0
  %bp0_1 = getelementptr %struct.BVHBuildPrim, ptr %bp0, i64 0, i32 1
  %bp1_0 = getelementptr %struct.BVHBuildPrim, ptr %bp1, i64 0, i32 0
  %bp1_1 = getelementptr %struct.BVHBuildPrim, ptr %bp1, i64 0, i32 1
  %p0_mn = load <4 x float>, ptr %bp0_0, align 16
  %p0_mx = load <4 x float>, ptr %bp0_1, align 16
  %p1_mn = load <4 x float>, ptr %bp1_0, align 16
  %p1_mx = load <4 x float>, ptr %bp1_1, align 16
  %p0_mn_z = insertelement <4 x float> %p0_mn, float 0.0, i32 3
  %p0_mx_z = insertelement <4 x float> %p0_mx, float 0.0, i32 3
  %p1_mn_z = insertelement <4 x float> %p1_mn, float 0.0, i32 3
  %p1_mx_z = insertelement <4 x float> %p1_mx, float 0.0, i32 3
  ; CPU v4 partitions a distinct-centroid pair by equal counts.
  %c2_0 = fadd <4 x float> %p0_mn_z, %p0_mx_z
  %c2_1 = fadd <4 x float> %p1_mn_z, %p1_mx_z
  %ca0 = call float @v4_axis(<4 x float> %c2_0, i32 %dim)
  %ca1 = call float @v4_axis(<4 x float> %c2_1, i32 %dim)
  %sw2 = fcmp ogt float %ca0, %ca1
  br i1 %sw2, label %do_sw2, label %no_sw2

do_sw2:
  store <4 x float> %p1_mn, ptr %bp0_0, align 16
  store <4 x float> %p1_mx, ptr %bp0_1, align 16
  store <4 x float> %p0_mn, ptr %bp1_0, align 16
  store <4 x float> %p0_mx, ptr %bp1_1, align 16
  store <4 x float> %p1_mn_z, ptr %lbmn_a, align 16
  store <4 x float> %p1_mx_z, ptr %lbmx_a, align 16
  store <4 x float> %c2_1, ptr %lc2mn_a, align 16
  store <4 x float> %c2_1, ptr %lc2mx_a, align 16
  store <4 x float> %p0_mn_z, ptr %rbmn_a, align 16
  store <4 x float> %p0_mx_z, ptr %rbmx_a, align 16
  store <4 x float> %c2_0, ptr %rc2mn_a, align 16
  store <4 x float> %c2_0, ptr %rc2mx_a, align 16
  br label %build_children

no_sw2:
  store <4 x float> %p0_mn_z, ptr %lbmn_a, align 16
  store <4 x float> %p0_mx_z, ptr %lbmx_a, align 16
  store <4 x float> %c2_0, ptr %lc2mn_a, align 16
  store <4 x float> %c2_0, ptr %lc2mx_a, align 16
  store <4 x float> %p1_mn_z, ptr %rbmn_a, align 16
  store <4 x float> %p1_mx_z, ptr %rbmx_a, align 16
  store <4 x float> %c2_1, ptr %rc2mn_a, align 16
  store <4 x float> %c2_1, ptr %rc2mx_a, align 16
  br label %build_children

sah_init:
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  br label %init_b
init_b:
  %bk = phi i64 [ 0, %sah_init ], [ %bk1, %init_b ]
  %bmn_p = getelementptr [12 x <4 x float>], ptr %bk_min, i64 0, i64 %bk
  %bmx_p = getelementptr [12 x <4 x float>], ptr %bk_max, i64 0, i64 %bk
  %bcn_p = getelementptr [12 x i32], ptr %bk_cnt, i64 0, i64 %bk
  store <4 x float> %inf_p, ptr %bmn_p, align 16
  store <4 x float> %inf_n, ptr %bmx_p, align 16
  store i32 0, ptr %bcn_p, align 4
  %bk1 = add i64 %bk, 1
  %bk_m = icmp slt i64 %bk1, 12
  br i1 %bk_m, label %init_b, label %fill_b

fill_b:
  %dim64 = zext i32 %dim to i64
  br label %fb_loop
fb_loop:
  %fi = phi i32 [ %start, %fill_b ], [ %fi1, %fb_loop ]
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %fi64
  %fp0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 0
  %fp1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 1
  %fa0p = getelementptr inbounds float, ptr %fp0, i64 %dim64
  %fa1p = getelementptr inbounds float, ptr %fp1, i64 %dim64
  %fa0 = load float, ptr %fa0p, align 4
  %fa1 = load float, ptr %fa1p, align 4
  %fca = fadd float %fa0, %fa1
  %fmn = load <4 x float>, ptr %fp0, align 16
  %fmx = load <4 x float>, ptr %fp1, align 16
  %fmn_z = insertelement <4 x float> %fmn, float 0.0, i32 3
  %fmx_z = insertelement <4 x float> %fmx, float 0.0, i32 3
  %fpos = call float @bucket(float %fca, float %c2min, float %c2ext)
  %fp_ge0 = fcmp oge float %fpos, 0.0
  %fp0_c = select i1 %fp_ge0, float %fpos, float 0.0
  %fp_le11 = fcmp ole float %fp0_c, 11.0
  %fp1_c = select i1 %fp_le11, float %fp0_c, float 11.0
  %bid = fptosi float %fp1_c to i32
  %bid64 = zext nneg i32 %bid to i64
  %smn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %bid64
  %smx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %bid64
  %sc_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %bid64
  %smn = load <4 x float>, ptr %smn_p, align 16
  %smx = load <4 x float>, ptr %smx_p, align 16
  %sc = load i32, ptr %sc_p, align 4
  %smn1 = call <4 x float> @vmin4(<4 x float> %smn, <4 x float> %fmn_z)
  %smx1 = call <4 x float> @vmax4(<4 x float> %smx, <4 x float> %fmx_z)
  %sc1 = add nuw nsw i32 %sc, 1
  store <4 x float> %smn1, ptr %smn_p, align 16
  store <4 x float> %smx1, ptr %smx_p, align 16
  store i32 %sc1, ptr %sc_p, align 4
  %fi1 = add nsw i32 %fi, 1
  %fmore = icmp slt i32 %fi1, %end
  br i1 %fmore, label %fb_loop, label %eval_sah

eval_sah:
  %sa_total = call float @box_sa_v4(<4 x float> %bmin_in, <4 x float> %bmax_in)
  br label %fwd_loop
fwd_loop:
  %si = phi i64 [ 0, %eval_sah ], [ %si1, %fwd_loop ]
  %lcnt = phi i32 [ 0, %eval_sah ], [ %lcnt_n, %fwd_loop ]
  %lmn = phi <4 x float> [ %inf_p, %eval_sah ], [ %lmn_n, %fwd_loop ]
  %lmx = phi <4 x float> [ %inf_n, %eval_sah ], [ %lmx_n, %fwd_loop ]
  %slc_p = getelementptr [12 x i32], ptr %bk_cnt, i64 0, i64 %si
  %slmn_p = getelementptr [12 x <4 x float>], ptr %bk_min, i64 0, i64 %si
  %slmx_p = getelementptr [12 x <4 x float>], ptr %bk_max, i64 0, i64 %si
  %slc = load i32, ptr %slc_p, align 4
  %slmn = load <4 x float>, ptr %slmn_p, align 16
  %slmx = load <4 x float>, ptr %slmx_p, align 16
  %lcnt_n = add i32 %lcnt, %slc
  %lmn_n = call <4 x float> @vmin4(<4 x float> %lmn, <4 x float> %slmn)
  %lmx_n = call <4 x float> @vmax4(<4 x float> %lmx, <4 x float> %slmx)
  %lhas = icmp ne i32 %lcnt_n, 0
  %lmn_s = select i1 %lhas, <4 x float> %lmn_n, <4 x float> zeroinitializer
  %lmx_s = select i1 %lhas, <4 x float> %lmx_n, <4 x float> zeroinitializer
  %lsa = call float @box_sa_v4(<4 x float> %lmn_s, <4 x float> %lmx_s)
  %lcf = sitofp i32 %lcnt_n to float
  %lcost = fmul float %lcf, %lsa
  %cp_f = getelementptr [11 x float], ptr %costs, i64 0, i64 %si
  store float %lcost, ptr %cp_f, align 4
  %si1 = add i64 %si, 1
  %smore = icmp slt i64 %si1, 11
  br i1 %smore, label %fwd_loop, label %bwd_loop

bwd_loop:
  %ri = phi i64 [ 10, %fwd_loop ], [ %ri1, %bwd_loop ]
  %rcnt = phi i32 [ 0, %fwd_loop ], [ %rcnt_n, %bwd_loop ]
  %rmn = phi <4 x float> [ %inf_p, %fwd_loop ], [ %rmn_n, %bwd_loop ]
  %rmx = phi <4 x float> [ %inf_n, %fwd_loop ], [ %rmx_n, %bwd_loop ]
  %best_lr = phi float [ f0x7F800000, %fwd_loop ], [ %best_lr_n, %bwd_loop ]
  %best_split = phi i32 [ 0, %fwd_loop ], [ %best_s_loop, %bwd_loop ]

  %ri_p1 = add nuw nsw i64 %ri, 1
  %src_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %ri_p1
  %srmn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %ri_p1
  %srmx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %ri_p1
  %src = load i32, ptr %src_p, align 4
  %srmn = load <4 x float>, ptr %srmn_p, align 16
  %srmx = load <4 x float>, ptr %srmx_p, align 16
  %rcnt_n = add nuw nsw i32 %rcnt, %src
  %rmn_n = call <4 x float> @vmin4(<4 x float> %rmn, <4 x float> %srmn)
  %rmx_n = call <4 x float> @vmax4(<4 x float> %rmx, <4 x float> %srmx)
  %rhas = icmp ne i32 %rcnt_n, 0
  %rmn_s = select i1 %rhas, <4 x float> %rmn_n, <4 x float> zeroinitializer
  %rmx_s = select i1 %rhas, <4 x float> %rmx_n, <4 x float> zeroinitializer
  %rsa = call float @box_sa_v4(<4 x float> %rmn_s, <4 x float> %rmx_s)
  %rcf = sitofp i32 %rcnt_n to float
  %rcost = fmul float %rcf, %rsa
  %cp_b = getelementptr inbounds [11 x float], ptr %costs, i64 0, i64 %ri
  %lc = load float, ptr %cp_b, align 4
  %tot_lr = fadd float %lc, %rcost
  %better = fcmp ole float %tot_lr, %best_lr
  %ri32 = trunc i64 %ri to i32
  %best_lr_n = select i1 %better, float %tot_lr, float %best_lr
  %best_s_loop = select i1 %better, i32 %ri32, i32 %best_split
  %ri1 = sub nsw i64 %ri, 1
  %rmore = icmp sge i64 %ri1, 0
  br i1 %rmore, label %bwd_loop, label %chk_split

chk_split:
  ; Hoisted single fdiv outside 11-iteration bwd_loop (sa_total > 0 is loop-invariant!)
  %sa_pos = fcmp ogt float %sa_total, 0.0
  %q_raw = fdiv float %best_lr_n, %sa_total
  %q = select i1 %sa_pos, float %q_raw, float 0.0
  %best_c_n = fadd float 0.5, %q
  %best_s_n = select i1 %sa_pos, i32 %best_s_loop, i32 10
  %leaf_cost = sitofp i32 %n_prims to float
  %do_split0 = fcmp olt float %best_c_n, %leaf_cost
  %must_split = icmp sgt i32 %n_prims, %policy
  %do_split = or i1 %do_split0, %must_split
  br i1 %do_split, label %partition, label %make_leaf

partition:
  %split_p1 = add i32 %best_s_n, 1
  %thresh = sitofp i32 %split_p1 to float
  %mid = call i32 @hoare_partition_bprims_bounds(ptr %bprims, i32 %start, i32 %end, i32 %dim, float %c2min, float %c2ext, float %thresh, ptr %lbmn_a, ptr %lbmx_a, ptr %lc2mn_a, ptr %lc2mx_a, ptr %rbmn_a, ptr %rbmx_a, ptr %rc2mn_a, ptr %rc2mx_a)
  ; Guard degenerate partition where all prims fall on one side -> split halfway & compute bounds
  %bad_l = icmp eq i32 %mid, %start
  %bad_r = icmp eq i32 %mid, %end
  %bad_m = or i1 %bad_l, %bad_r
  br i1 %bad_m, label %part_degen, label %build_children

part_degen:
  %half_d = ashr i32 %n_prims, 1
  %half_m = add i32 %start, %half_d
  call void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %half_m, ptr %lbmn_a, ptr %lbmx_a, ptr %lc2mn_a, ptr %lc2mx_a)
  call void @compute_bounds_v4(ptr %bprims, i32 %half_m, i32 %end, ptr %rbmn_a, ptr %rbmx_a, ptr %rc2mn_a, ptr %rc2mx_a)
  br label %build_children

build_children:
  %mid_f = phi i32 [ %mid, %partition ], [ %half_m, %part_degen ], [ %s1_32, %do_sw2 ], [ %s1_32, %no_sw2 ], [ %eq_mid, %equal_split ], [ %custom, %non_sah ]
  %lbmn = load <4 x float>, ptr %lbmn_a, align 16
  %lbmx = load <4 x float>, ptr %lbmx_a, align 16
  %lc2mn = load <4 x float>, ptr %lc2mn_a, align 16
  %lc2mx = load <4 x float>, ptr %lc2mx_a, align 16
  %rbmn = load <4 x float>, ptr %rbmn_a, align 16
  %rbmx = load <4 x float>, ptr %rbmx_a, align 16
  %rc2mn = load <4 x float>, ptr %rc2mn_a, align 16
  %rc2mx = load <4 x float>, ptr %rc2mx_a, align 16
  %depth1 = add i32 %depth, 1
  ; Build left child immediately at my_idx + 1, then right child at secondChildOffset!
  %c_left = call i32 @bvh_build_rec(ptr %bprims, i32 %start, i32 %mid_f, i32 %depth1, i32 %policy, <4 x float> %lbmn, <4 x float> %lbmx, <4 x float> %lc2mn, <4 x float> %lc2mx, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p)
  %c_right = call i32 @bvh_build_rec(ptr %bprims, i32 %mid_f, i32 %end, i32 %depth1, i32 %policy, <4 x float> %rbmn, <4 x float> %rbmx, <4 x float> %rc2mn, <4 x float> %rc2mx, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p)

  %off_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %cnt_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 2
  %ax_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 3
  store i32 %c_right, ptr %off_p, align 4
  store i16 0, ptr %cnt_p, align 2
  %ax8 = trunc i32 %dim to i8
  store i8 %ax8, ptr %ax_p, align 1
  ret i32 %my_idx

make_leaf:
  %first_ord = load i32, ptr %ord_cnt_p, align 4
  br label %leaf_copy
leaf_copy:
  %li = phi i32 [ %start, %make_leaf ], [ %li1, %leaf_copy ]
  %oi = phi i32 [ %first_ord, %make_leaf ], [ %oi1, %leaf_copy ]
  %li64 = sext i32 %li to i64
  %oi64 = sext i32 %oi to i64
  %lsrc_p = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %li64
  %m_p = getelementptr float, ptr %lsrc_p, i64 3
  %t_p = getelementptr float, ptr %lsrc_p, i64 7
  %mid_v = load i32, ptr %m_p, align 4
  %tid_v = load i32, ptr %t_p, align 4
  %dst_p = getelementptr %struct.BVHPrimRef, ptr %ordered, i64 %oi64
  %dm_p = getelementptr %struct.BVHPrimRef, ptr %dst_p, i64 0, i32 0
  %dt_p = getelementptr %struct.BVHPrimRef, ptr %dst_p, i64 0, i32 1
  store i32 %mid_v, ptr %dm_p, align 4
  store i32 %tid_v, ptr %dt_p, align 4
  %li1 = add i32 %li, 1
  %oi1 = add i32 %oi, 1
  %lmore = icmp slt i32 %li1, %end
  br i1 %lmore, label %leaf_copy, label %leaf_done
leaf_done:
  store i32 %oi1, ptr %ord_cnt_p, align 4
  %lo_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %lc_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 2
  store i32 %first_ord, ptr %lo_p, align 4
  %extended = icmp ugt i32 %n_prims, 32767
  %lower = and i32 %n_prims, 32767
  %mark = or i32 %lower, 32768
  %upper = and i32 %n_prims, -32768
  %shifted = shl i32 %upper, 1
  %large = or i32 %shifted, %mark
  %count = select i1 %extended, i32 %large, i32 %n_prims
  store i32 %count, ptr %lc_p, align 4
  ret i32 %my_idx
}

; ============================================================================
; Parallel Primitive Bounds Fill & Task-Parallel Top-Down BVH Build Workers
; ============================================================================

define internal void @fill_tri_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.FillTriCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.FillTriCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.FillTriCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.FillTriCtx, ptr %ctx, i64 0, i32 3
  %bprims = load ptr, ptr %c0, align 8
  %fmp = load ptr, ptr %c1, align 8
  %fm = load i32, ptr %c2, align 4
  %base = load i32, ptr %c3, align 4
  %base64 = sext i32 %base to i64
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %hoist

hoist:
  ; Hoist mesh P/I/nv ONCE outside the loop (eliminates 288M cross-TU calls on kroken!)
  %nvp = getelementptr inbounds %struct.PbrtTriMesh, ptr %fmp, i64 0, i32 0
  %Pp = getelementptr inbounds %struct.PbrtTriMesh, ptr %fmp, i64 0, i32 2
  %Ip = getelementptr inbounds %struct.PbrtTriMesh, ptr %fmp, i64 0, i32 5
  %nv = load i32, ptr %nvp, align 4
  %P = load ptr, ptr %Pp, align 8
  %I = load ptr, ptr %Ip, align 8
  %m_ok0 = icmp ne ptr %P, null
  %m_ok1 = icmp ne ptr %I, null
  %m_ok2 = icmp sgt i32 %nv, 0
  %m_ok01 = and i1 %m_ok0, %m_ok1
  %m_ok = and i1 %m_ok01, %m_ok2
  %fm_f = bitcast i32 %fm to float
  br i1 %m_ok, label %loop_fast, label %loop_fb

loop_fast:
  %ft64 = phi i64 [ %lo, %hoist ], [ %ft1, %fast_next ]
  %ft = trunc i64 %ft64 to i32
  %o0 = mul nuw nsw i64 %ft64, 3
  %o1 = add nuw nsw i64 %o0, 1
  %o2 = add nuw nsw i64 %o0, 2
  %ip0 = getelementptr inbounds i32, ptr %I, i64 %o0
  %ip1 = getelementptr inbounds i32, ptr %I, i64 %o1
  %ip2 = getelementptr inbounds i32, ptr %I, i64 %o2
  %i0 = load i32, ptr %ip0, align 4
  %i1 = load i32, ptr %ip1, align 4
  %i2 = load i32, ptr %ip2, align 4
  %ok0 = icmp ult i32 %i0, %nv
  %ok1 = icmp ult i32 %i1, %nv
  %ok2 = icmp ult i32 %i2, %nv
  %ok01 = and i1 %ok0, %ok1
  %vok = and i1 %ok01, %ok2
  %pi64 = add i64 %base64, %ft64
  %dst = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %pi64
  br i1 %vok, label %fast_pack, label %fast_empty

fast_pack:
  %i0_64 = zext i32 %i0 to i64
  %i1_64 = zext i32 %i1 to i64
  %i2_64 = zext i32 %i2 to i64
  %vp0 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i0_64
  %vp1 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i1_64
  %vp2 = getelementptr inbounds %struct.Vec3f, ptr %P, i64 %i2_64
  %p0 = load %struct.Vec3f, ptr %vp0, align 4
  %p1 = load %struct.Vec3f, ptr %vp1, align 4
  %p2 = load %struct.Vec3f, ptr %vp2, align 4
  %p0x = extractvalue %struct.Vec3f %p0, 0
  %p0y = extractvalue %struct.Vec3f %p0, 1
  %p0z = extractvalue %struct.Vec3f %p0, 2
  %p1x = extractvalue %struct.Vec3f %p1, 0
  %p1y = extractvalue %struct.Vec3f %p1, 1
  %p1z = extractvalue %struct.Vec3f %p1, 2
  %p2x = extractvalue %struct.Vec3f %p2, 0
  %p2y = extractvalue %struct.Vec3f %p2, 1
  %p2z = extractvalue %struct.Vec3f %p2, 2
  %a0 = insertelement <4 x float> zeroinitializer, float %p0x, i32 0
  %a1 = insertelement <4 x float> %a0, float %p0y, i32 1
  %va = insertelement <4 x float> %a1, float %p0z, i32 2
  %b0 = insertelement <4 x float> zeroinitializer, float %p1x, i32 0
  %b1 = insertelement <4 x float> %b0, float %p1y, i32 1
  %vb = insertelement <4 x float> %b1, float %p1z, i32 2
  %c0v = insertelement <4 x float> zeroinitializer, float %p2x, i32 0
  %c1v = insertelement <4 x float> %c0v, float %p2y, i32 1
  %vc = insertelement <4 x float> %c1v, float %p2z, i32 2
  %mn01 = call <4 x float> @vmin4(<4 x float> %va, <4 x float> %vb)
  %mn012 = call <4 x float> @vmin4(<4 x float> %mn01, <4 x float> %vc)
  %mx01 = call <4 x float> @vmax4(<4 x float> %va, <4 x float> %vb)
  %mx012 = call <4 x float> @vmax4(<4 x float> %mx01, <4 x float> %vc)
  %ft_f = bitcast i32 %ft to float
  %pmin = insertelement <4 x float> %mn012, float %fm_f, i32 3
  %pmax = insertelement <4 x float> %mx012, float %ft_f, i32 3
  %d0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %dst, i64 0, i32 0
  %d1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %dst, i64 0, i32 1
  store <4 x float> %pmin, ptr %d0, align 16
  store <4 x float> %pmax, ptr %d1, align 16
  br label %fast_next

fast_empty:
  %eb = call %struct.Bounds3f @pbrt_bounds3_empty()
  call void @pack_build_prim(ptr %dst, i32 %fm, i32 %ft, %struct.Bounds3f %eb)
  br label %fast_next

fast_next:
  %ft1 = add i64 %ft64, 1
  %more = icmp slt i64 %ft1, %hi
  br i1 %more, label %loop_fast, label %done

loop_fb:
  %ft64_b = phi i64 [ %lo, %hoist ], [ %ft1_b, %loop_fb ]
  %ft_b = trunc i64 %ft64_b to i32
  %tb = call %struct.Bounds3f @pbrt_tri_bounds(ptr %fmp, i32 %ft_b)
  %pi64_b = add i64 %base64, %ft64_b
  %dst_b = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pi64_b
  call void @pack_build_prim(ptr %dst_b, i32 %fm, i32 %ft_b, %struct.Bounds3f %tb)
  %ft1_b = add i64 %ft64_b, 1
  %more_b = icmp slt i64 %ft1_b, %hi
  br i1 %more_b, label %loop_fb, label %done

done:
  ret void
}

define internal void @fill_curve_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %c0 = getelementptr %struct.FillCurveCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.FillCurveCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.FillCurveCtx, ptr %ctx, i64 0, i32 2
  %bprims = load ptr, ptr %c0, align 8
  %curves = load ptr, ptr %c1, align 8
  %base = load i32, ptr %c2, align 4
  %base64 = sext i32 %base to i64
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %fc64 = phi i64 [ %lo, %entry ], [ %fc1, %loop ]
  %fc = trunc i64 %fc64 to i32
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %fc64, ptr %resolved_curve)
  %cb = call %struct.Bounds3f @pbrt_curve_bounds(ptr %cvp)
  %pi64 = add i64 %base64, %fc64
  %dst = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pi64
  call void @pack_build_prim(ptr %dst, i32 -2, i32 %fc, %struct.Bounds3f %cb)
  %fc1 = add i64 %fc64, 1
  %more = icmp slt i64 %fc1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

define internal void @top_bounds_worker(i64 %s_lo, i64 %s_hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.TopBoundsCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.TopBoundsCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.TopBoundsCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.TopBoundsCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.TopBoundsCtx, ptr %ctx, i64 0, i32 4
  %bprims = load ptr, ptr %c0, align 8
  %start = load i32, ptr %c1, align 4
  %end = load i32, ptr %c2, align 4
  %nsl = load i32, ptr %c3, align 4
  %out_arr = load ptr, ptr %c4, align 8
  %n_tot = sub i32 %end, %start
  %n64 = sext i32 %n_tot to i64
  %ns64 = sext i32 %nsl to i64
  %st64 = sext i32 %start to i64
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %empty = icmp sge i64 %s_lo, %s_hi
  br i1 %empty, label %done, label %slice_loop

slice_loop:
  %sl = phi i64 [ %s_lo, %entry ], [ %sl1, %slice_store ]
  %p0 = mul i64 %n64, %sl
  %o0 = sdiv i64 %p0, %ns64
  %i0 = add i64 %st64, %o0
  %sl1 = add i64 %sl, 1
  %p1 = mul i64 %n64, %sl1
  %o1 = sdiv i64 %p1, %ns64
  %i1 = add i64 %st64, %o1
  %has_el = icmp slt i64 %i0, %i1
  br i1 %has_el, label %inner_loop, label %slice_store

inner_loop:
  %i = phi i64 [ %i0, %slice_loop ], [ %i_n, %inner_loop ]
  %bmn = phi <4 x float> [ %inf_p, %slice_loop ], [ %bmn1, %inner_loop ]
  %bmx = phi <4 x float> [ %inf_n, %slice_loop ], [ %bmx1, %inner_loop ]
  %cmn = phi <4 x float> [ %inf_p, %slice_loop ], [ %cmn1, %inner_loop ]
  %cmx = phi <4 x float> [ %inf_n, %slice_loop ], [ %cmx1, %inner_loop ]

  %bp = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %i
  %bp0 = getelementptr %struct.BVHBuildPrim, ptr %bp, i64 0, i32 0
  %bp1 = getelementptr %struct.BVHBuildPrim, ptr %bp, i64 0, i32 1
  %vmn = load <4 x float>, ptr %bp0, align 16
  %vmx = load <4 x float>, ptr %bp1, align 16
  %vmn_z = insertelement <4 x float> %vmn, float 0.0, i32 3
  %vmx_z = insertelement <4 x float> %vmx, float 0.0, i32 3
  %bmn1 = call <4 x float> @vmin4(<4 x float> %bmn, <4 x float> %vmn_z)
  %bmx1 = call <4 x float> @vmax4(<4 x float> %bmx, <4 x float> %vmx_z)
  %c2v = fadd <4 x float> %vmn_z, %vmx_z
  %cmn1 = call <4 x float> @vmin4(<4 x float> %cmn, <4 x float> %c2v)
  %cmx1 = call <4 x float> @vmax4(<4 x float> %cmx, <4 x float> %c2v)
  %i_n = add i64 %i, 1
  %imore = icmp slt i64 %i_n, %i1
  br i1 %imore, label %inner_loop, label %slice_store

slice_store:
  %obmn = phi <4 x float> [ %inf_p, %slice_loop ], [ %bmn1, %inner_loop ]
  %obmx = phi <4 x float> [ %inf_n, %slice_loop ], [ %bmx1, %inner_loop ]
  %ocmn = phi <4 x float> [ %inf_p, %slice_loop ], [ %cmn1, %inner_loop ]
  %ocmx = phi <4 x float> [ %inf_n, %slice_loop ], [ %cmx1, %inner_loop ]
  %op = getelementptr %struct.TopBoundsOut, ptr %out_arr, i64 %sl
  %op0 = getelementptr %struct.TopBoundsOut, ptr %op, i64 0, i32 0
  %op1 = getelementptr %struct.TopBoundsOut, ptr %op, i64 0, i32 1
  %op2 = getelementptr %struct.TopBoundsOut, ptr %op, i64 0, i32 2
  %op3 = getelementptr %struct.TopBoundsOut, ptr %op, i64 0, i32 3
  store <4 x float> %obmn, ptr %op0, align 16
  store <4 x float> %obmx, ptr %op1, align 16
  store <4 x float> %ocmn, ptr %op2, align 16
  store <4 x float> %ocmx, ptr %op3, align 16
  %smore = icmp slt i64 %sl1, %s_hi
  br i1 %smore, label %slice_loop, label %done

done:
  ret void
}

define internal void @top_bucket_worker(i64 %s_lo, i64 %s_hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.TopBucketCtx, ptr %ctx, i64 0, i32 7
  %bprims = load ptr, ptr %c0, align 8
  %start = load i32, ptr %c1, align 4
  %end = load i32, ptr %c2, align 4
  %nsl = load i32, ptr %c3, align 4
  %dim = load i32, ptr %c4, align 4
  %c2min = load float, ptr %c5, align 4
  %c2ext = load float, ptr %c6, align 4
  %slices = load ptr, ptr %c7, align 8
  %dim64 = zext i32 %dim to i64
  %n_tot = sub nsw i32 %end, %start
  %n64 = sext i32 %n_tot to i64
  %ns64 = sext i32 %nsl to i64
  %st64 = sext i32 %start to i64
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %empty = icmp sge i64 %s_lo, %s_hi
  br i1 %empty, label %done, label %slice_loop

slice_loop:
  %sl = phi i64 [ %s_lo, %entry ], [ %sl1, %slice_next ]
  %sl_mn = getelementptr %struct.TopBucketSlice, ptr %slices, i64 %sl, i32 0
  %sl_mx = getelementptr %struct.TopBucketSlice, ptr %slices, i64 %sl, i32 1
  %sl_cn = getelementptr %struct.TopBucketSlice, ptr %slices, i64 %sl, i32 2
  br label %init_b

init_b:
  %bk = phi i64 [ 0, %slice_loop ], [ %bk1, %init_b ]
  %bmn_p = getelementptr [12 x <4 x float>], ptr %sl_mn, i64 0, i64 %bk
  %bmx_p = getelementptr [12 x <4 x float>], ptr %sl_mx, i64 0, i64 %bk
  %bcp = getelementptr [12 x i32], ptr %sl_cn, i64 0, i64 %bk
  store <4 x float> %inf_p, ptr %bmn_p, align 16
  store <4 x float> %inf_n, ptr %bmx_p, align 16
  store i32 0, ptr %bcp, align 4
  %bk1 = add i64 %bk, 1
  %bkm = icmp slt i64 %bk1, 12
  br i1 %bkm, label %init_b, label %range_setup

range_setup:
  %p0 = mul i64 %n64, %sl
  %o0 = sdiv i64 %p0, %ns64
  %i0 = add i64 %st64, %o0
  %sl1 = add i64 %sl, 1
  %p1 = mul i64 %n64, %sl1
  %o1 = sdiv i64 %p1, %ns64
  %i1 = add i64 %st64, %o1
  %has_el = icmp slt i64 %i0, %i1
  br i1 %has_el, label %fb_loop, label %slice_next

fb_loop:
  %fi = phi i64 [ %i0, %range_setup ], [ %fi1, %fb_loop ]
  %fp = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %fi
  %fp0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 0
  %fp1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 1
  %fa0p = getelementptr inbounds float, ptr %fp0, i64 %dim64
  %fa1p = getelementptr inbounds float, ptr %fp1, i64 %dim64
  %fa0 = load float, ptr %fa0p, align 4
  %fa1 = load float, ptr %fa1p, align 4
  %fca = fadd float %fa0, %fa1
  %fmn = load <4 x float>, ptr %fp0, align 16
  %fmx = load <4 x float>, ptr %fp1, align 16
  %fmn_z = insertelement <4 x float> %fmn, float 0.0, i32 3
  %fmx_z = insertelement <4 x float> %fmx, float 0.0, i32 3
  %fpos = call float @bucket(float %fca, float %c2min, float %c2ext)
  %fp_ge0 = fcmp oge float %fpos, 0.0
  %fp0_c = select i1 %fp_ge0, float %fpos, float 0.0
  %fp_le11 = fcmp ole float %fp0_c, 11.0
  %fp1_c = select i1 %fp_le11, float %fp0_c, float 11.0
  %bid = fptosi float %fp1_c to i32
  %bid64 = zext nneg i32 %bid to i64
  %smn_p = getelementptr inbounds [12 x <4 x float>], ptr %sl_mn, i64 0, i64 %bid64
  %smx_p = getelementptr inbounds [12 x <4 x float>], ptr %sl_mx, i64 0, i64 %bid64
  %sc_p = getelementptr inbounds [12 x i32], ptr %sl_cn, i64 0, i64 %bid64
  %smn = load <4 x float>, ptr %smn_p, align 16
  %smx = load <4 x float>, ptr %smx_p, align 16
  %sc = load i32, ptr %sc_p, align 4
  %smn1 = call <4 x float> @vmin4(<4 x float> %smn, <4 x float> %fmn_z)
  %smx1 = call <4 x float> @vmax4(<4 x float> %smx, <4 x float> %fmx_z)
  %sc1 = add nuw nsw i32 %sc, 1
  store <4 x float> %smn1, ptr %smn_p, align 16
  store <4 x float> %smx1, ptr %smx_p, align 16
  store i32 %sc1, ptr %sc_p, align 4
  %fi1 = add nsw i64 %fi, 1
  %fmore = icmp slt i64 %fi1, %i1
  br i1 %fmore, label %fb_loop, label %slice_next

slice_next:
  %smore = icmp slt i64 %sl1, %s_hi
  br i1 %smore, label %slice_loop, label %done

done:
  ret void
}

define internal i32 @bvh_top_split_ser(ptr %bprims, i32 %start, i32 %end, <4 x float> %bmin_in, <4 x float> %bmax_in, <4 x float> %c2min_in, <4 x float> %c2max_in, ptr %out_dim, ptr %out_mid, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx) nounwind {
entry:
  %bk_min = alloca [12 x <4 x float>], align 16
  %bk_max = alloca [12 x <4 x float>], align 16
  %bk_cnt = alloca [12 x i32], align 16
  %costs = alloca [11 x float], align 4

  %n_prims = sub i32 %end, %start
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %dim = call i32 @v4_max_dim(<4 x float> %c2min_in, <4 x float> %c2max_in)
  %c2min = call float @v4_axis(<4 x float> %c2min_in, i32 %dim)
  %c2max = call float @v4_axis(<4 x float> %c2max_in, i32 %dim)
  %c2ext = fsub float %c2max, %c2min
  %degen = fcmp ule float %c2ext, 0.0
  br i1 %degen, label %ret_nosplit, label %init_b_pre

ret_nosplit:
  ret i32 0

ret_eq:
  %half_e = ashr i32 %n_prims, 1
  %eq_m = add i32 %start, %half_e
  call void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %eq_m, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx)
  call void @compute_bounds_v4(ptr %bprims, i32 %eq_m, i32 %end, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx)
  store i32 %dim, ptr %out_dim, align 4
  store i32 %eq_m, ptr %out_mid, align 4
  ret i32 1

init_b_pre:
  %dim64 = zext i32 %dim to i64
  br label %init_b

init_b:
  %bk = phi i64 [ 0, %init_b_pre ], [ %bk1, %init_b ]
  %bmn_p = getelementptr [12 x <4 x float>], ptr %bk_min, i64 0, i64 %bk
  %bmx_p = getelementptr [12 x <4 x float>], ptr %bk_max, i64 0, i64 %bk
  %bc_p = getelementptr [12 x i32], ptr %bk_cnt, i64 0, i64 %bk
  store <4 x float> %inf_p, ptr %bmn_p, align 16
  store <4 x float> %inf_n, ptr %bmx_p, align 16
  store i32 0, ptr %bc_p, align 4
  %bk1 = add i64 %bk, 1
  %bk_m = icmp slt i64 %bk1, 12
  br i1 %bk_m, label %init_b, label %sfb_loop

sfb_loop:
  %fi = phi i32 [ %start, %init_b ], [ %fi1, %sfb_loop ]
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr inbounds %struct.BVHBuildPrim, ptr %bprims, i64 %fi64
  %fp0 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 0
  %fp1 = getelementptr inbounds %struct.BVHBuildPrim, ptr %fp, i64 0, i32 1
  %fa0p = getelementptr inbounds float, ptr %fp0, i64 %dim64
  %fa1p = getelementptr inbounds float, ptr %fp1, i64 %dim64
  %fa0 = load float, ptr %fa0p, align 4
  %fa1 = load float, ptr %fa1p, align 4
  %fca = fadd float %fa0, %fa1
  %fmn = load <4 x float>, ptr %fp0, align 16
  %fmx = load <4 x float>, ptr %fp1, align 16
  %fmn_z = insertelement <4 x float> %fmn, float 0.0, i32 3
  %fmx_z = insertelement <4 x float> %fmx, float 0.0, i32 3
  %fpos = call float @bucket(float %fca, float %c2min, float %c2ext)
  %fp_ge0 = fcmp oge float %fpos, 0.0
  %fp0_c = select i1 %fp_ge0, float %fpos, float 0.0
  %fp_le11 = fcmp ole float %fp0_c, 11.0
  %fp1_c = select i1 %fp_le11, float %fp0_c, float 11.0
  %bid = fptosi float %fp1_c to i32
  %bid64 = zext nneg i32 %bid to i64
  %smn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %bid64
  %smx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %bid64
  %sc_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %bid64
  %smn = load <4 x float>, ptr %smn_p, align 16
  %smx = load <4 x float>, ptr %smx_p, align 16
  %sc = load i32, ptr %sc_p, align 4
  %smn1 = call <4 x float> @vmin4(<4 x float> %smn, <4 x float> %fmn_z)
  %smx1 = call <4 x float> @vmax4(<4 x float> %smx, <4 x float> %fmx_z)
  %sc1 = add nuw nsw i32 %sc, 1
  store <4 x float> %smn1, ptr %smn_p, align 16
  store <4 x float> %smx1, ptr %smx_p, align 16
  store i32 %sc1, ptr %sc_p, align 4
  %fi1 = add nsw i32 %fi, 1
  %fmore = icmp slt i32 %fi1, %end
  br i1 %fmore, label %sfb_loop, label %eval_sah

eval_sah:
  %sa_total = call float @box_sa_v4(<4 x float> %bmin_in, <4 x float> %bmax_in)
  br label %fwd_loop

fwd_loop:
  %si = phi i64 [ 0, %eval_sah ], [ %si1, %fwd_loop ]
  %lcnt = phi i32 [ 0, %eval_sah ], [ %lcnt_n, %fwd_loop ]
  %lmn = phi <4 x float> [ %inf_p, %eval_sah ], [ %lmn_n, %fwd_loop ]
  %lmx = phi <4 x float> [ %inf_n, %eval_sah ], [ %lmx_n, %fwd_loop ]
  %slc_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %si
  %slmn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %si
  %slmx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %si
  %slc = load i32, ptr %slc_p, align 4
  %slmn = load <4 x float>, ptr %slmn_p, align 16
  %slmx = load <4 x float>, ptr %slmx_p, align 16
  %lcnt_n = add nuw nsw i32 %lcnt, %slc
  %lmn_n = call <4 x float> @vmin4(<4 x float> %lmn, <4 x float> %slmn)
  %lmx_n = call <4 x float> @vmax4(<4 x float> %lmx, <4 x float> %slmx)
  %lhas = icmp ne i32 %lcnt_n, 0
  %lmn_s = select i1 %lhas, <4 x float> %lmn_n, <4 x float> zeroinitializer
  %lmx_s = select i1 %lhas, <4 x float> %lmx_n, <4 x float> zeroinitializer
  %lsa = call float @box_sa_v4(<4 x float> %lmn_s, <4 x float> %lmx_s)
  %lcf = sitofp i32 %lcnt_n to float
  %lcost = fmul float %lcf, %lsa
  %cp_f = getelementptr inbounds [11 x float], ptr %costs, i64 0, i64 %si
  store float %lcost, ptr %cp_f, align 4
  %si1 = add nuw nsw i64 %si, 1
  %smore = icmp slt i64 %si1, 11
  br i1 %smore, label %fwd_loop, label %bwd_loop

bwd_loop:
  %ri = phi i64 [ 10, %fwd_loop ], [ %ri1, %bwd_loop ]
  %rcnt = phi i32 [ 0, %fwd_loop ], [ %rcnt_n, %bwd_loop ]
  %rmn = phi <4 x float> [ %inf_p, %fwd_loop ], [ %rmn_n, %bwd_loop ]
  %rmx = phi <4 x float> [ %inf_n, %fwd_loop ], [ %rmx_n, %bwd_loop ]
  %best_lr = phi float [ f0x7F800000, %fwd_loop ], [ %best_lr_n, %bwd_loop ]
  %best_split = phi i32 [ 0, %fwd_loop ], [ %best_s_loop, %bwd_loop ]
  %ri_p1 = add nuw nsw i64 %ri, 1
  %src_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %ri_p1
  %srmn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %ri_p1
  %srmx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %ri_p1
  %src = load i32, ptr %src_p, align 4
  %srmn = load <4 x float>, ptr %srmn_p, align 16
  %srmx = load <4 x float>, ptr %srmx_p, align 16
  %rcnt_n = add nuw nsw i32 %rcnt, %src
  %rmn_n = call <4 x float> @vmin4(<4 x float> %rmn, <4 x float> %srmn)
  %rmx_n = call <4 x float> @vmax4(<4 x float> %rmx, <4 x float> %srmx)
  %rhas = icmp ne i32 %rcnt_n, 0
  %rmn_s = select i1 %rhas, <4 x float> %rmn_n, <4 x float> zeroinitializer
  %rmx_s = select i1 %rhas, <4 x float> %rmx_n, <4 x float> zeroinitializer
  %rsa = call float @box_sa_v4(<4 x float> %rmn_s, <4 x float> %rmx_s)
  %rcf = sitofp i32 %rcnt_n to float
  %rcost = fmul float %rcf, %rsa
  %cp_b = getelementptr inbounds [11 x float], ptr %costs, i64 0, i64 %ri
  %lc = load float, ptr %cp_b, align 4
  %tot_lr = fadd float %lc, %rcost
  %better = fcmp ole float %tot_lr, %best_lr
  %ri32 = trunc i64 %ri to i32
  %best_lr_n = select i1 %better, float %tot_lr, float %best_lr
  %best_s_loop = select i1 %better, i32 %ri32, i32 %best_split
  %ri1 = sub nsw i64 %ri, 1
  %rmore = icmp sge i64 %ri1, 0
  br i1 %rmore, label %bwd_loop, label %do_part

do_part:
  %sa_pos_t = fcmp ogt float %sa_total, 0.0
  %best_s_n = select i1 %sa_pos_t, i32 %best_s_loop, i32 10
  %split_p1 = add i32 %best_s_n, 1
  %thresh = sitofp i32 %split_p1 to float
  %mid = call i32 @hoare_partition_bprims_bounds(ptr %bprims, i32 %start, i32 %end, i32 %dim, float %c2min, float %c2ext, float %thresh, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx)
  %bad_l = icmp eq i32 %mid, %start
  %bad_r = icmp eq i32 %mid, %end
  %bad_m = or i1 %bad_l, %bad_r
  br i1 %bad_m, label %ret_eq, label %part_ok

part_ok:
  store i32 %dim, ptr %out_dim, align 4
  store i32 %mid, ptr %out_mid, align 4
  ret i32 1
}

; Flat parallel worker splitting medium frontier nodes (1 node per worker, in-place, zero inner barriers!)
define internal void @top_med_split_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %tmp_dim = alloca i32, align 4
  %tmp_mid = alloca i32, align 4
  %p0 = getelementptr %struct.TopMedCtx, ptr %ctx, i64 0, i32 0
  %p1 = getelementptr %struct.TopMedCtx, ptr %ctx, i64 0, i32 1
  %p2 = getelementptr %struct.TopMedCtx, ptr %ctx, i64 0, i32 2
  %p3 = getelementptr %struct.TopMedCtx, ptr %ctx, i64 0, i32 3
  %p4 = getelementptr %struct.TopMedCtx, ptr %ctx, i64 0, i32 4
  %bprims = load ptr, ptr %p0, align 8
  %top_nodes = load ptr, ptr %p1, align 8
  %med_ids = load ptr, ptr %p2, align 8
  %med_ok = load ptr, ptr %p3, align 8
  %base_id = load i32, ptr %p4, align 4
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %idx = phi i64 [ %lo, %entry ], [ %idx1, %next ]
  %up = getelementptr i32, ptr %med_ids, i64 %idx
  %u = load i32, ptr %up, align 4
  %u64 = sext i32 %u to i64
  %tn = getelementptr %struct.TopNode, ptr %top_nodes, i64 %u64
  %b0p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 0
  %b1p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 1
  %b2p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 2
  %b3p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 3
  %sp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 7
  %ep = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 8
  %dp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 9
  %bmn = load <4 x float>, ptr %b0p, align 16
  %bmx = load <4 x float>, ptr %b1p, align 16
  %cmn = load <4 x float>, ptr %b2p, align 16
  %cmx = load <4 x float>, ptr %b3p, align 16
  %s = load i32, ptr %sp, align 4
  %e = load i32, ptr %ep, align 4
  %d = load i32, ptr %dp, align 4
  %idx32 = trunc i64 %idx to i32
  %off2 = shl i32 %idx32, 1
  %L_id = add i32 %base_id, %off2
  %R_id = add i32 %L_id, 1
  %L64 = sext i32 %L_id to i64
  %R64 = sext i32 %R_id to i64
  %L_tn = getelementptr %struct.TopNode, ptr %top_nodes, i64 %L64
  %R_tn = getelementptr %struct.TopNode, ptr %top_nodes, i64 %R64
  %L0 = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 0
  %L1 = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 1
  %L2 = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 2
  %L3 = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 3
  %R0 = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 0
  %R1 = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 1
  %R2 = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 2
  %R3 = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 3
  %okp = getelementptr i32, ptr %med_ok, i64 %idx
  %did = call i32 @bvh_top_split_ser(ptr %bprims, i32 %s, i32 %e, <4 x float> %bmn, <4 x float> %bmx, <4 x float> %cmn, <4 x float> %cmx, ptr %tmp_dim, ptr %tmp_mid, ptr %L0, ptr %L1, ptr %L2, ptr %L3, ptr %R0, ptr %R1, ptr %R2, ptr %R3)
  %sp_ok = icmp ne i32 %did, 0
  br i1 %sp_ok, label %apply, label %unsplit

apply:
  %dim = load i32, ptr %tmp_dim, align 4
  %mid = load i32, ptr %tmp_mid, align 4
  %d1 = add i32 %d, 1
  %ulp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 4
  %urp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 5
  %uap = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 6
  store i32 %L_id, ptr %ulp, align 4
  store i32 %R_id, ptr %urp, align 4
  store i32 %dim, ptr %uap, align 4
  %Ll = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 4
  %Lr = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 5
  %Ls = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 7
  %Le = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 8
  %Ld = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 9
  store i32 -1, ptr %Ll, align 4
  store i32 -1, ptr %Lr, align 4
  store i32 %s, ptr %Ls, align 4
  store i32 %mid, ptr %Le, align 4
  store i32 %d1, ptr %Ld, align 4
  %Rl = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 4
  %Rr = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 5
  %Rs = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 7
  %Re = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 8
  %Rd = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 9
  store i32 -1, ptr %Rl, align 4
  store i32 -1, ptr %Rr, align 4
  store i32 %mid, ptr %Rs, align 4
  store i32 %e, ptr %Re, align 4
  store i32 %d1, ptr %Rd, align 4
  store i32 1, ptr %okp, align 4
  br label %next

unsplit:
  %ulp_u = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 4
  %Ll_u = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 4
  %Rl_u = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 4
  store i32 -2, ptr %ulp_u, align 4
  store i32 -2, ptr %Ll_u, align 4
  store i32 -2, ptr %Rl_u, align 4
  store i32 0, ptr %okp, align 4
  br label %next

next:
  %idx1 = add i64 %idx, 1
  %more = icmp slt i64 %idx1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

; Bin in parallel, then partition the complete range in Hoare order.
; Independent chunk swaps can change the last face in a coincident leaf.
define internal i32 @bvh_top_split_par(ptr %bprims, i32 %start, i32 %end, <4 x float> %bmin_in, <4 x float> %bmax_in, <4 x float> %c2min_in, <4 x float> %c2max_in, ptr %out_dim, ptr %out_mid, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx) nounwind {
entry:
  %bk_min = alloca [12 x <4 x float>], align 16
  %bk_max = alloca [12 x <4 x float>], align 16
  %bk_cnt = alloca [12 x i32], align 16
  %costs = alloca [11 x float], align 4
  %k_outs = alloca [64 x %struct.TopBucketSlice], align 64
  %k_ctx = alloca %struct.TopBucketCtx, align 8

  %n_prims = sub i32 %end, %start
  %inf_p = call <4 x float> @v4_inf_pos()
  %inf_n = call <4 x float> @v4_inf_neg()
  %dim = call i32 @v4_max_dim(<4 x float> %c2min_in, <4 x float> %c2max_in)
  %c2min = call float @v4_axis(<4 x float> %c2min_in, i32 %dim)
  %c2max = call float @v4_axis(<4 x float> %c2max_in, i32 %dim)
  %c2ext = fsub float %c2max, %c2min
  %degen = fcmp ule float %c2ext, 0.0
  br i1 %degen, label %ret_nosplit, label %par_bk

ret_nosplit:
  ret i32 0

ret_eq:
  %half_e = ashr i32 %n_prims, 1
  %eq_m = add i32 %start, %half_e
  call void @compute_bounds_v4(ptr %bprims, i32 %start, i32 %eq_m, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx)
  call void @compute_bounds_v4(ptr %bprims, i32 %eq_m, i32 %end, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx)
  store i32 %dim, ptr %out_dim, align 4
  store i32 %eq_m, ptr %out_mid, align 4
  ret i32 1

par_bk:
  ; nsl_bk = clamp(n_prims / 16384, 16, 64) for smooth P+E core work-stealing
  %nsl_raw = ashr i32 %n_prims, 14
  %nsl_lo = icmp slt i32 %nsl_raw, 16
  %nsl_a = select i1 %nsl_lo, i32 16, i32 %nsl_raw
  %nsl_hi = icmp sgt i32 %nsl_a, 64
  %nsl = select i1 %nsl_hi, i32 64, i32 %nsl_a
  %nsl64 = sext i32 %nsl to i64
  %kc0 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 0
  %kc1 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 1
  %kc2 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 2
  %kc3 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 3
  %kc4 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 4
  %kc5 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 5
  %kc6 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 6
  %kc7 = getelementptr %struct.TopBucketCtx, ptr %k_ctx, i64 0, i32 7
  store ptr %bprims, ptr %kc0, align 8
  store i32 %start, ptr %kc1, align 4
  store i32 %end, ptr %kc2, align 4
  store i32 %nsl, ptr %kc3, align 4
  store i32 %dim, ptr %kc4, align 4
  store float %c2min, ptr %kc5, align 4
  store float %c2ext, ptr %kc6, align 4
  store ptr %k_outs, ptr %kc7, align 8
  call void @lml_parallel_for(i64 0, i64 %nsl64, i64 1, ptr @top_bucket_worker, ptr %k_ctx)
  br label %red_bk_outer

red_bk_outer:
  %rbk = phi i64 [ 0, %par_bk ], [ %rbk1, %red_bk_store ]
  br label %red_bk_inner
red_bk_inner:
  %rsl = phi i64 [ 0, %red_bk_outer ], [ %rsl1, %red_bk_inner ]
  %rc_acc = phi i32 [ 0, %red_bk_outer ], [ %rc_acc1, %red_bk_inner ]
  %rmn_acc = phi <4 x float> [ %inf_p, %red_bk_outer ], [ %rmn_acc1, %red_bk_inner ]
  %rmx_acc = phi <4 x float> [ %inf_n, %red_bk_outer ], [ %rmx_acc1, %red_bk_inner ]
  %sp_mn = getelementptr [64 x %struct.TopBucketSlice], ptr %k_outs, i64 0, i64 %rsl, i32 0, i64 %rbk
  %sp_mx = getelementptr [64 x %struct.TopBucketSlice], ptr %k_outs, i64 0, i64 %rsl, i32 1, i64 %rbk
  %sp_cn = getelementptr [64 x %struct.TopBucketSlice], ptr %k_outs, i64 0, i64 %rsl, i32 2, i64 %rbk
  %spc = load i32, ptr %sp_cn, align 4
  %smnv = load <4 x float>, ptr %sp_mn, align 16
  %smxv = load <4 x float>, ptr %sp_mx, align 16
  %rc_acc1 = add i32 %rc_acc, %spc
  %rmn_acc1 = call <4 x float> @vmin4(<4 x float> %rmn_acc, <4 x float> %smnv)
  %rmx_acc1 = call <4 x float> @vmax4(<4 x float> %rmx_acc, <4 x float> %smxv)
  %rsl1 = add i64 %rsl, 1
  %rsl_m = icmp slt i64 %rsl1, %nsl64
  br i1 %rsl_m, label %red_bk_inner, label %red_bk_store
red_bk_store:
  %dbk_mn = getelementptr [12 x <4 x float>], ptr %bk_min, i64 0, i64 %rbk
  %dbk_mx = getelementptr [12 x <4 x float>], ptr %bk_max, i64 0, i64 %rbk
  %dbk_c = getelementptr [12 x i32], ptr %bk_cnt, i64 0, i64 %rbk
  store <4 x float> %rmn_acc1, ptr %dbk_mn, align 16
  store <4 x float> %rmx_acc1, ptr %dbk_mx, align 16
  store i32 %rc_acc1, ptr %dbk_c, align 4
  %rbk1 = add i64 %rbk, 1
  %rbk_m = icmp slt i64 %rbk1, 12
  br i1 %rbk_m, label %red_bk_outer, label %eval_sah

eval_sah:
  %sa_total = call float @box_sa_v4(<4 x float> %bmin_in, <4 x float> %bmax_in)
  br label %fwd_loop
fwd_loop:
  %si = phi i64 [ 0, %eval_sah ], [ %si1, %fwd_loop ]
  %lcnt = phi i32 [ 0, %eval_sah ], [ %lcnt_n, %fwd_loop ]
  %lmn = phi <4 x float> [ %inf_p, %eval_sah ], [ %lmn_n, %fwd_loop ]
  %lmx = phi <4 x float> [ %inf_n, %eval_sah ], [ %lmx_n, %fwd_loop ]
  %slc_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %si
  %slmn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %si
  %slmx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %si
  %slc = load i32, ptr %slc_p, align 4
  %slmn = load <4 x float>, ptr %slmn_p, align 16
  %slmx = load <4 x float>, ptr %slmx_p, align 16
  %lcnt_n = add nuw nsw i32 %lcnt, %slc
  %lmn_n = call <4 x float> @vmin4(<4 x float> %lmn, <4 x float> %slmn)
  %lmx_n = call <4 x float> @vmax4(<4 x float> %lmx, <4 x float> %slmx)
  %lhas = icmp ne i32 %lcnt_n, 0
  %lmn_s = select i1 %lhas, <4 x float> %lmn_n, <4 x float> zeroinitializer
  %lmx_s = select i1 %lhas, <4 x float> %lmx_n, <4 x float> zeroinitializer
  %lsa = call float @box_sa_v4(<4 x float> %lmn_s, <4 x float> %lmx_s)
  %lcf = sitofp i32 %lcnt_n to float
  %lcost = fmul float %lcf, %lsa
  %cp_f = getelementptr inbounds [11 x float], ptr %costs, i64 0, i64 %si
  store float %lcost, ptr %cp_f, align 4
  %si1 = add nuw nsw i64 %si, 1
  %smore = icmp slt i64 %si1, 11
  br i1 %smore, label %fwd_loop, label %bwd_loop

bwd_loop:
  %ri = phi i64 [ 10, %fwd_loop ], [ %ri1, %bwd_loop ]
  %rcnt = phi i32 [ 0, %fwd_loop ], [ %rcnt_n, %bwd_loop ]
  %rmn = phi <4 x float> [ %inf_p, %fwd_loop ], [ %rmn_n, %bwd_loop ]
  %rmx = phi <4 x float> [ %inf_n, %fwd_loop ], [ %rmx_n, %bwd_loop ]
  %best_lr = phi float [ f0x7F800000, %fwd_loop ], [ %best_lr_n, %bwd_loop ]
  %best_split = phi i32 [ 0, %fwd_loop ], [ %best_s_loop, %bwd_loop ]
  %ri_p1 = add nuw nsw i64 %ri, 1
  %src_p = getelementptr inbounds [12 x i32], ptr %bk_cnt, i64 0, i64 %ri_p1
  %srmn_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_min, i64 0, i64 %ri_p1
  %srmx_p = getelementptr inbounds [12 x <4 x float>], ptr %bk_max, i64 0, i64 %ri_p1
  %src = load i32, ptr %src_p, align 4
  %srmn = load <4 x float>, ptr %srmn_p, align 16
  %srmx = load <4 x float>, ptr %srmx_p, align 16
  %rcnt_n = add nuw nsw i32 %rcnt, %src
  %rmn_n = call <4 x float> @vmin4(<4 x float> %rmn, <4 x float> %srmn)
  %rmx_n = call <4 x float> @vmax4(<4 x float> %rmx, <4 x float> %srmx)
  %rhas = icmp ne i32 %rcnt_n, 0
  %rmn_s = select i1 %rhas, <4 x float> %rmn_n, <4 x float> zeroinitializer
  %rmx_s = select i1 %rhas, <4 x float> %rmx_n, <4 x float> zeroinitializer
  %rsa = call float @box_sa_v4(<4 x float> %rmn_s, <4 x float> %rmx_s)
  %rcf = sitofp i32 %rcnt_n to float
  %rcost = fmul float %rcf, %rsa
  %cp_b = getelementptr inbounds [11 x float], ptr %costs, i64 0, i64 %ri
  %lc = load float, ptr %cp_b, align 4
  %tot_lr = fadd float %lc, %rcost
  %better = fcmp ole float %tot_lr, %best_lr
  %ri32 = trunc i64 %ri to i32
  %best_lr_n = select i1 %better, float %tot_lr, float %best_lr
  %best_s_loop = select i1 %better, i32 %ri32, i32 %best_split
  %ri1 = sub nsw i64 %ri, 1
  %rmore = icmp sge i64 %ri1, 0
  br i1 %rmore, label %bwd_loop, label %par_part_setup

par_part_setup:
  %sa_pos_t = fcmp ogt float %sa_total, 0.0
  %best_s_n = select i1 %sa_pos_t, i32 %best_s_loop, i32 10
  %split_p1 = add i32 %best_s_n, 1
  %thresh = sitofp i32 %split_p1 to float

  %mid = call i32 @hoare_partition_bprims_bounds(ptr %bprims, i32 %start, i32 %end, i32 %dim, float %c2min, float %c2ext, float %thresh, ptr %out_lbmn, ptr %out_lbmx, ptr %out_lc2mn, ptr %out_lc2mx, ptr %out_rbmn, ptr %out_rbmx, ptr %out_rc2mn, ptr %out_rc2mx)
  %bad_l = icmp eq i32 %mid, %start
  %bad_r = icmp eq i32 %mid, %end
  %bad_m = or i1 %bad_l, %bad_r
  br i1 %bad_m, label %ret_eq, label %part_ok

part_ok:
  store i32 %dim, ptr %out_dim, align 4
  store i32 %mid, ptr %out_mid, align 4
  ret i32 1
}

; Parallel subtree build worker: each task k owns disjoint bprims[s..e), ordered[s..e), and tmp_nodes[512 + 2*s .. 512 + 2*e)
; Processes tasks in descending size order via task_order[idx] (LPT scheduling) while writing results by original DFS index k!
define internal void @bvh_build_task_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %local_nc = alloca i32, align 4
  %local_oc = alloca i32, align 4
  %c0 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr %struct.BVHBuildTaskCtx, ptr %ctx, i64 0, i32 8
  %bprims = load ptr, ptr %c0, align 8
  %tmp_nodes = load ptr, ptr %c1, align 8
  %ordered = load ptr, ptr %c2, align 8
  %top_nodes = load ptr, ptr %c3, align 8
  %task_top_ids = load ptr, ptr %c4, align 8
  %task_src = load ptr, ptr %c5, align 8
  %task_cnt = load ptr, ptr %c6, align 8
  %policy = load i32, ptr %c7, align 4
  %task_order = load ptr, ptr %c8, align 8
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %idx = phi i64 [ %lo, %entry ], [ %idx1, %loop ]
  %ord_p = getelementptr i32, ptr %task_order, i64 %idx
  %k32 = load i32, ptr %ord_p, align 4
  %k = sext i32 %k32 to i64
  %up_id = getelementptr i32, ptr %task_top_ids, i64 %k
  %u = load i32, ptr %up_id, align 4
  %u64 = sext i32 %u to i64
  %tn = getelementptr %struct.TopNode, ptr %top_nodes, i64 %u64
  %bmn_p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 0
  %bmx_p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 1
  %cmn_p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 2
  %cmx_p = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 3
  %sp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 7
  %ep = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 8
  %dp = getelementptr %struct.TopNode, ptr %tn, i64 0, i32 9
  %bmn = load <4 x float>, ptr %bmn_p, align 16
  %bmx = load <4 x float>, ptr %bmx_p, align 16
  %cmn = load <4 x float>, ptr %cmn_p, align 16
  %cmx = load <4 x float>, ptr %cmx_p, align 16
  %s = load i32, ptr %sp, align 4
  %e = load i32, ptr %ep, align 4
  %d = load i32, ptr %dp, align 4
  %s2 = shl i32 %s, 1
  %base_node = add i32 512, %s2
  store i32 %base_node, ptr %local_nc, align 4
  store i32 %s, ptr %local_oc, align 4
  %root_k = call i32 @bvh_build_rec(ptr %bprims, i32 %s, i32 %e, i32 %d, i32 %policy, <4 x float> %bmn, <4 x float> %bmx, <4 x float> %cmn, <4 x float> %cmx, ptr %tmp_nodes, ptr %local_nc, ptr %ordered, ptr %local_oc)
  %end_node = load i32, ptr %local_nc, align 4
  %cnt_k = sub i32 %end_node, %base_node
  %ts_p = getelementptr i32, ptr %task_src, i64 %k
  %tc_p = getelementptr i32, ptr %task_cnt, i64 %k
  store i32 %base_node, ptr %ts_p, align 4
  store i32 %cnt_k, ptr %tc_p, align 4
  %idx1 = add i64 %idx, 1
  %more = icmp slt i64 %idx1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

; Assign exact final DFS pre-order LinearBVHNode offsets across the <=255-node top tree
define internal void @bvh_top_assign_dfs(i32 %u, ptr %top_nodes, ptr %task_cnt, ptr %task_dst, ptr %task_cur_p, ptr %node_cur_p) nounwind {
entry:
  %u64 = sext i32 %u to i64
  %up = getelementptr %struct.TopNode, ptr %top_nodes, i64 %u64
  %my_dst = load i32, ptr %node_cur_p, align 4
  %dp = getelementptr %struct.TopNode, ptr %up, i64 0, i32 10
  store i32 %my_dst, ptr %dp, align 4
  %lp = getelementptr %struct.TopNode, ptr %up, i64 0, i32 4
  %left = load i32, ptr %lp, align 4
  %is_leaf = icmp slt i32 %left, 0
  br i1 %is_leaf, label %do_leaf, label %do_int

do_leaf:
  %k = load i32, ptr %task_cur_p, align 4
  %k1 = add i32 %k, 1
  store i32 %k1, ptr %task_cur_p, align 4
  %k64 = sext i32 %k to i64
  %tdp = getelementptr i32, ptr %task_dst, i64 %k64
  store i32 %my_dst, ptr %tdp, align 4
  %tcp = getelementptr i32, ptr %task_cnt, i64 %k64
  %cnt = load i32, ptr %tcp, align 4
  %nc_next = add i32 %my_dst, %cnt
  store i32 %nc_next, ptr %node_cur_p, align 4
  ret void

do_int:
  %nc1 = add i32 %my_dst, 1
  store i32 %nc1, ptr %node_cur_p, align 4
  %rp = getelementptr %struct.TopNode, ptr %up, i64 0, i32 5
  %right = load i32, ptr %rp, align 4
  call void @bvh_top_assign_dfs(i32 %left, ptr %top_nodes, ptr %task_cnt, ptr %task_dst, ptr %task_cur_p, ptr %node_cur_p)
  call void @bvh_top_assign_dfs(i32 %right, ptr %top_nodes, ptr %task_cnt, ptr %task_dst, ptr %task_cur_p, ptr %node_cur_p)
  ret void
}

; Parallel compaction worker: copies task k's nodes into exact final DFS positions & adjusts secondChild offsets
define internal void @bvh_reloc_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.BVHRelocCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.BVHRelocCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.BVHRelocCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.BVHRelocCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.BVHRelocCtx, ptr %ctx, i64 0, i32 4
  %src_nodes = load ptr, ptr %c0, align 8
  %dst_nodes = load ptr, ptr %c1, align 8
  %task_src = load ptr, ptr %c2, align 8
  %task_dst = load ptr, ptr %c3, align 8
  %task_cnt = load ptr, ptr %c4, align 8
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %task_loop

task_loop:
  %k = phi i64 [ %lo, %entry ], [ %k1, %task_next ]
  %sp_k = getelementptr i32, ptr %task_src, i64 %k
  %dp_k = getelementptr i32, ptr %task_dst, i64 %k
  %cp_k = getelementptr i32, ptr %task_cnt, i64 %k
  %src0 = load i32, ptr %sp_k, align 4
  %dst0 = load i32, ptr %dp_k, align 4
  %cnt = load i32, ptr %cp_k, align 4
  %delta = sub i32 %dst0, %src0
  %src0_64 = sext i32 %src0 to i64
  %dst0_64 = sext i32 %dst0 to i64
  %cnt64 = sext i32 %cnt to i64
  %has_n = icmp sgt i64 %cnt64, 0
  br i1 %has_n, label %node_loop, label %task_next

node_loop:
  %i = phi i64 [ 0, %task_loop ], [ %i1, %node_loop ]
  %si = add i64 %src0_64, %i
  %di = add i64 %dst0_64, %i
  %sn_p = getelementptr %struct.LinearBVHNode, ptr %src_nodes, i64 %si
  %dn_p = getelementptr %struct.LinearBVHNode, ptr %dst_nodes, i64 %di
  %nv = load %struct.LinearBVHNode, ptr %sn_p, align 4
  %np16 = extractvalue %struct.LinearBVHNode %nv, 2
  %is_int = icmp eq i16 %np16, 0
  %old_off = extractvalue %struct.LinearBVHNode %nv, 1
  %new_off = add i32 %old_off, %delta
  %fin_off = select i1 %is_int, i32 %new_off, i32 %old_off
  %nv_fix = insertvalue %struct.LinearBVHNode %nv, i32 %fin_off, 1
  store %struct.LinearBVHNode %nv_fix, ptr %dn_p, align 4
  %i1 = add i64 %i, 1
  %nmore = icmp slt i64 %i1, %cnt64
  br i1 %nmore, label %node_loop, label %task_next

task_next:
  %k1 = add i64 %k, 1
  %tmore = icmp slt i64 %k1, %hi
  br i1 %tmore, label %task_loop, label %done

done:
  ret void
}

define internal %struct.Bounds3f @instance_bounds(ptr %fixed, ptr %motion, %struct.Bounds3f %box) nounwind {
entry:
  %start = call %struct.Bounds3f @pbrt_xform_apply_bounds(ptr %fixed, %struct.Bounds3f %box)
  %has_motion = icmp ne ptr %motion, null
  br i1 %has_motion, label %animated, label %stationary
stationary:
  ret %struct.Bounds3f %start
animated:
  %last = getelementptr %struct.Transform, ptr %motion, i64 1
  %end = call %struct.Bounds3f @pbrt_xform_apply_bounds(ptr %last, %struct.Bounds3f %box)
  %combined = call %struct.Bounds3f @box_union_box(%struct.Bounds3f %start, %struct.Bounds3f %end)
  %result = call %struct.Bounds3f @pbrt_rotation_bounds(ptr %motion, %struct.Bounds3f %box, %struct.Bounds3f %combined)
  ret %struct.Bounds3f %result
}

define dso_local i32 @pbrt_bvh_build(ptr %bvh, ptr %meshes, i32 %n_meshes) nounwind {
entry:
  %r = call i32 @pbrt_bvh_build_ex(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr null)
  ret i32 %r
}

define dso_local i32 @pbrt_bvh_build_all(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  %r = call i32 @pbrt_bvh_build_ex(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr null, i32 0, ptr null)
  ret i32 %r
}

define dso_local i32 @pbrt_bvh_build_ex(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %instances, i32 %n_instances, ptr %textures) nounwind {
entry:
  %r = call i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %instances, i32 %n_instances, ptr %textures, i32 4, ptr null)
  ret i32 %r
}

define dso_local void @pbrt_hlbvh_build(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  %ok = call i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr null, i32 0, ptr null, i32 -3, ptr null)
  ret void
}

define dso_local void @pbrt_kdtree_build(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  %ok = call i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr null, i32 0, ptr null, i32 -4, ptr null)
  ret void
}

; Positive values set the SAH primitive limit. -1 selects equal counts
; and -2 selects midpoint splitting, both with a single-primitive stop.
; -3 builds an HLBVH and -4 builds a kd-tree using the same inputs.
; Mesh, shape and curve workers fill contiguous ranges by type. Recover the
; declaration order before a split or an equal hit depends on it. The output
; reference buffer is still unused and holds the source -> destination map.
define internal void @restore_shape_order(ptr captures(none) %prims, ptr captures(none) %dest, ptr readonly captures(none) %meshes, i32 %nm, ptr readonly captures(none) %shapes, i32 %ns, i32 %nc, i32 %nt) nounwind memory(argmem: readwrite) {
entry:
  %has_m = icmp ne i32 %nm, 0
  %has_s = icmp ne i32 %ns, 0
  %has_c = icmp ne i32 %nc, 0
  %non_mesh = or i1 %has_s, %has_c
  %mx = and i1 %has_m, %non_mesh
  %sx = and i1 %has_s, %has_c
  %mixed = or i1 %mx, %sx
  %groups = add i32 %nm, %ns
  %curves_begin = add i32 %nt, %ns
  %total = add i32 %curves_begin, %nc
  br i1 %mixed, label %test_mesh, label %done
test_mesh:
  br i1 %has_m, label %last_mesh, label %test_shape
last_mesh:
  %last_m = sub i32 %nm, 1
  %lm = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %last_m
  %lmp = getelementptr %struct.PbrtTriMesh, ptr %lm, i64 0, i32 11
  %lm_raw = load i32, ptr %lmp, align 4
  %lm_order = and i32 %lm_raw, 2147483647
  %sorted_m = icmp eq i32 %lm_order, %nm
  br i1 %sorted_m, label %test_shape, label %map
test_shape:
  br i1 %has_s, label %last_shape, label %done
last_shape:
  %last_s = sub i32 %ns, 1
  %ls = getelementptr %struct.PbrtShape, ptr %shapes, i32 %last_s
  %lsp = getelementptr i32, ptr %ls, i32 1
  %ls_order = load i32, ptr %lsp, align 4
  %sorted_s = icmp eq i32 %ls_order, %groups
  br i1 %sorted_s, label %done, label %map

map:
  %mi = phi i32 [ 0, %last_mesh ], [ 0, %last_shape ], [ %mi1, %mesh_done ], [ %mi, %shape_set ], [ %mi, %curve_set ]
  %si = phi i32 [ 0, %last_mesh ], [ 0, %last_shape ], [ %si, %mesh_done ], [ %si1, %shape_set ], [ %si, %curve_set ]
  %ci = phi i32 [ 0, %last_mesh ], [ 0, %last_shape ], [ %ci, %mesh_done ], [ %ci, %shape_set ], [ %ci1, %curve_set ]
  %tri = phi i32 [ 0, %last_mesh ], [ 0, %last_shape ], [ %end, %mesh_done ], [ %tri, %shape_set ], [ %tri, %curve_set ]
  %used = add i32 %si, %ci
  %ord0 = add i32 %used, %mi
  %ordinal = add i32 %ord0, 1
  %next = add i32 %used, %tri
  %more = icmp ult i32 %next, %total
  br i1 %more, label %try_mesh, label %permute
try_mesh:
  %maybe_m = icmp ult i32 %mi, %nm
  br i1 %maybe_m, label %mesh_order, label %try_shape
mesh_order:
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %mi
  %mp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 11
  %raw = load i32, ptr %mp, align 4
  %order = and i32 %raw, 2147483647
  %is_mesh = icmp eq i32 %order, %ordinal
  br i1 %is_mesh, label %mesh_span, label %try_shape
mesh_span:
  %np = getelementptr %struct.PbrtTriMesh, ptr %mesh, i32 0, i32 1
  %n = load i32, ptr %np, align 4
  %positive = icmp sgt i32 %n, 0
  %length = select i1 %positive, i32 %n, i32 0
  %end = add i32 %tri, %length
  br i1 %positive, label %mesh_set, label %mesh_done
mesh_set:
  %i = phi i32 [ %tri, %mesh_span ], [ %inc, %mesh_set ]
  %to = add i32 %i, %used
  %tp = getelementptr i32, ptr %dest, i32 %i
  store i32 %to, ptr %tp, align 4
  %inc = add i32 %i, 1
  %remain = icmp ult i32 %inc, %end
  br i1 %remain, label %mesh_set, label %mesh_done
mesh_done:
  %mi1 = add i32 %mi, 1
  br label %map
try_shape:
  %maybe_s = icmp ult i32 %si, %ns
  br i1 %maybe_s, label %shape_order, label %try_curve
shape_order:
  %shape = getelementptr %struct.PbrtShape, ptr %shapes, i32 %si
  %sp = getelementptr i32, ptr %shape, i32 1
  %so = load i32, ptr %sp, align 4
  %is_shape = icmp eq i32 %so, %ordinal
  br i1 %is_shape, label %shape_set, label %try_curve
shape_set:
  %src_s = add i32 %nt, %si
  %to_s = getelementptr i32, ptr %dest, i32 %src_s
  store i32 %next, ptr %to_s, align 4
  %si1 = add i32 %si, 1
  br label %map
try_curve:
  ; Direct builder inputs have no scene order. Keep their original layout.
  %maybe_c = icmp ult i32 %ci, %nc
  br i1 %maybe_c, label %curve_set, label %done
curve_set:
  %src_c = add i32 %curves_begin, %ci
  %to_c = getelementptr i32, ptr %dest, i32 %src_c
  store i32 %next, ptr %to_c, align 4
  %ci1 = add i32 %ci, 1
  br label %map

permute:
  %k = phi i32 [ 0, %map ], [ %k1, %advance ], [ %k, %swap ]
  %walk = icmp ult i32 %k, %total
  br i1 %walk, label %step, label %done
step:
  %dp = getelementptr i32, ptr %dest, i32 %k
  %target = load i32, ptr %dp, align 4
  %fixed = icmp eq i32 %target, %k
  br i1 %fixed, label %advance, label %swap
swap:
  %a = getelementptr %struct.BVHBuildPrim, ptr %prims, i32 %k
  %b = getelementptr %struct.BVHBuildPrim, ptr %prims, i32 %target
  %va = load %struct.BVHBuildPrim, ptr %a, align 16
  %vb = load %struct.BVHBuildPrim, ptr %b, align 16
  store %struct.BVHBuildPrim %vb, ptr %a, align 16
  store %struct.BVHBuildPrim %va, ptr %b, align 16
  %dq = getelementptr i32, ptr %dest, i32 %target
  %moved = load i32, ptr %dq, align 4
  store i32 %moved, ptr %dp, align 4
  store i32 %target, ptr %dq, align 4
  br label %permute
advance:
  %k1 = add i32 %k, 1
  br label %permute
done:
  ret void
}

define dso_local i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %instances, i32 %n_instances, ptr %textures, i32 %policy, ptr %settings) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %raw_bprims = alloca ptr, align 8
  %node_cnt = alloca i32, align 4
  %ord_cnt = alloca i32, align 4
  %ft_ctx = alloca %struct.FillTriCtx, align 8
  %fc_ctx = alloca %struct.FillCurveCtx, align 8
  %top_nodes = alloca [512 x %struct.TopNode], align 16
  %dfs_stk = alloca [512 x i32], align 4
  %task_top_ids = alloca [256 x i32], align 4
  %task_src = alloca [256 x i32], align 4
  %task_cnt = alloca [256 x i32], align 4
  %task_dst = alloca [256 x i32], align 4
  %task_order = alloca [256 x i32], align 4
  %task_sz = alloca [256 x i32], align 4
  %b_outs = alloca [64 x %struct.TopBoundsOut], align 64
  %b_ctx = alloca %struct.TopBoundsCtx, align 8
  %root_bmn_a = alloca <4 x float>, align 16
  %root_bmx_a = alloca <4 x float>, align 16
  %root_c2mn_a = alloca <4 x float>, align 16
  %root_c2mx_a = alloca <4 x float>, align 16
  %tmp_dim = alloca i32, align 4
  %tmp_mid = alloca i32, align 4
  %cur_lvl = alloca [256 x i32], align 16
  %nxt_lvl = alloca [256 x i32], align 16
  %big_lvl = alloca [256 x i32], align 16
  %med_lvl = alloca [256 x i32], align 16
  %med_ok = alloca [256 x i32], align 16
  %med_ctx = alloca %struct.TopMedCtx, align 8
  %task_ctx = alloca %struct.BVHBuildTaskCtx, align 8
  %reloc_ctx = alloca %struct.BVHRelocCtx, align 8
  %t_cur = alloca i32, align 4
  %n_cur = alloca i32, align 4

  %m_ok0 = icmp ne ptr %meshes, null
  %m_ok1 = icmp sgt i32 %n_meshes, 0
  %m_ok = and i1 %m_ok0, %m_ok1
  %nm_c = select i1 %m_ok, i32 %n_meshes, i32 0
  %s_ok0 = icmp ne ptr %shapes, null
  %s_ok1 = icmp sgt i32 %n_shapes, 0
  %s_ok = and i1 %s_ok0, %s_ok1
  %ns_c = select i1 %s_ok, i32 %n_shapes, i32 0
  %c_ok0 = icmp ne ptr %curves, null
  %c_ok1 = icmp sgt i32 %n_curves, 0
  %c_ok = and i1 %c_ok0, %c_ok1
  %nc_c = select i1 %c_ok, i32 %n_curves, i32 0
  %i_ok0 = icmp ne ptr %instances, null
  %i_ok1 = icmp sgt i32 %n_instances, 0
  %i_ok = and i1 %i_ok0, %i_ok1
  %ni_c = select i1 %i_ok, i32 %n_instances, i32 0
  ; Count total triangles across all meshes
  br label %cnt_loop
cnt_loop:
  %mi = phi i32 [ 0, %entry ], [ %mi1, %cnt_step ]
  %tot_t64 = phi i64 [ 0, %entry ], [ %tot1_64, %cnt_step ]
  %mdone = icmp sge i32 %mi, %nm_c
  br i1 %mdone, label %alloc_prims, label %cnt_step
cnt_step:
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mi64
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 1
  %nt = load i32, ptr %ntp, align 4
  %nt_pos = icmp sgt i32 %nt, 0
  %nt_c = select i1 %nt_pos, i32 %nt, i32 0
  %nt64 = sext i32 %nt_c to i64
  %tot1_64 = add i64 %tot_t64, %nt64
  %mi1 = add i32 %mi, 1
  br label %cnt_loop

alloc_prims:
  %ns64 = sext i32 %ns_c to i64
  %nc64 = sext i32 %nc_c to i64
  %ni64 = sext i32 %ni_c to i64
  %tot_s64 = add i64 %tot_t64, %ns64
  %tot_c64 = add i64 %tot_s64, %nc64
  %tot64 = add i64 %tot_c64, %ni64
  %empty = icmp sle i64 %tot64, 0
  br i1 %empty, label %ret_empty, label %chk_tot_lim

chk_tot_lim:
  %too_big = icmp sgt i64 %tot64, 536870912
  br i1 %too_big, label %ret_oom, label %do_build

ret_oom:
  %eb_o = call %struct.Bounds3f @pbrt_bounds3_empty()
  %f0o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %f2o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f3o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 3
  %f4o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f5o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 5
  %f6o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 6
  %f7o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f8o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 8
  %f9o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %f10o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 10
  %f11o = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  store ptr null, ptr %f0o, align 8
  store i32 0, ptr %f1o, align 4
  store ptr null, ptr %f2o, align 8
  store i32 0, ptr %f3o, align 4
  store ptr %meshes, ptr %f4o, align 8
  store i32 %n_meshes, ptr %f5o, align 4
  store %struct.Bounds3f %eb_o, ptr %f6o, align 4
  store ptr %shapes, ptr %f7o, align 8
  store i32 %n_shapes, ptr %f8o, align 4
  store ptr %curves, ptr %f9o, align 8
  store i32 %n_curves, ptr %f10o, align 4
  store ptr null, ptr %f11o, align 8
  ret i32 0

ret_empty:
  %eb = call %struct.Bounds3f @pbrt_bounds3_empty()
  %f0e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %f2e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f3e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 3
  %f4e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f5e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 5
  %f6e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 6
  %f7e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f8e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 8
  %f9e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %f10e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 10
  %f11e = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  store ptr null, ptr %f0e, align 8
  store i32 0, ptr %f1e, align 4
  store ptr null, ptr %f2e, align 8
  store i32 0, ptr %f3e, align 4
  store ptr %meshes, ptr %f4e, align 8
  store i32 %n_meshes, ptr %f5e, align 4
  store %struct.Bounds3f %eb, ptr %f6e, align 4
  store ptr %shapes, ptr %f7e, align 8
  store i32 %n_shapes, ptr %f8e, align 4
  store ptr %curves, ptr %f9e, align 8
  store i32 %n_curves, ptr %f10e, align 4
  store ptr null, ptr %f11e, align 8
  ret i32 1

do_build:
  %n_threads = call i32 @lml_parallel_num_threads()
  %has_mt = icmp sgt i32 %n_threads, 1
  ; 32-byte 64B-aligned BVHBuildPrim (exact 64-bit byte size for 250M+ tris!)
  %bp_bytes = mul i64 %tot64, ptrtoint (ptr getelementptr (%struct.BVHBuildPrim, ptr null, i32 1) to i64)
  %bprims = call ptr @alloc_aligned64(i64 %bp_bytes, ptr %raw_bprims)
  %ord_bytes = shl i64 %tot64, 3
  %ordered = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %ord_bytes)
  ; Max nodes in binary tree = 2 * tot - 1; +512 headroom enables lock-free parallel task slices (up to 256 tasks)
  %max_nodes0 = shl i64 %tot64, 1
  %max_nodes = add i64 %max_nodes0, 512
  %binary_bytes = mul i64 %max_nodes, ptrtoint (ptr getelementptr (%struct.LinearBVHNode, ptr null, i32 1) to i64)
  ; A kd-tree keeps a primitive dispatcher context in place of binary nodes.
  %is_kd = icmp eq i32 %policy, -4
  %node_bytes = select i1 %is_kd, i64 ptrtoint (ptr getelementptr (%struct.MBVH8Pack, ptr null, i32 1) to i64), i64 %binary_bytes
  %nodes = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %node_bytes)
  %bp_n = icmp eq ptr %bprims, null
  %ord_n = icmp eq ptr %ordered, null
  %nd_n = icmp eq ptr %nodes, null
  %al0 = or i1 %bp_n, %ord_n
  %al_oom = or i1 %al0, %nd_n
  br i1 %al_oom, label %fail_alloc, label %fill_m

fail_alloc:
  %raw_bp_f = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %raw_bp_f)
  call void @lml_free(ptr %ordered)
  call void @lml_free(ptr %nodes)
  br label %ret_oom

fill_m:
  %fm = phi i32 [ 0, %do_build ], [ %fm1, %fill_m_next ]
  %pidx = phi i32 [ 0, %do_build ], [ %pidx_after, %fill_m_next ]
  %fm_done = icmp sge i32 %fm, %nm_c
  br i1 %fm_done, label %fill_sh, label %fill_t_init
fill_t_init:
  %fm64 = sext i32 %fm to i64
  %fmp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %fm64
  %fntp = getelementptr %struct.PbrtTriMesh, ptr %fmp, i64 0, i32 1
  %fnt = load i32, ptr %fntp, align 4
  %ft_big = icmp sge i32 %fnt, 32768
  %ft_par = and i1 %ft_big, %has_mt
  br i1 %ft_par, label %fill_t_par, label %fill_t

fill_t_par:
  %ftc0 = getelementptr %struct.FillTriCtx, ptr %ft_ctx, i64 0, i32 0
  %ftc1 = getelementptr %struct.FillTriCtx, ptr %ft_ctx, i64 0, i32 1
  %ftc2 = getelementptr %struct.FillTriCtx, ptr %ft_ctx, i64 0, i32 2
  %ftc3 = getelementptr %struct.FillTriCtx, ptr %ft_ctx, i64 0, i32 3
  store ptr %bprims, ptr %ftc0, align 8
  store ptr %fmp, ptr %ftc1, align 8
  store i32 %fm, ptr %ftc2, align 4
  store i32 %pidx, ptr %ftc3, align 4
  %fnt64 = sext i32 %fnt to i64
  call void @lml_parallel_for(i64 0, i64 %fnt64, i64 4096, ptr @fill_tri_worker, ptr %ft_ctx)
  %pidx_tpar = add i32 %pidx, %fnt
  br label %fill_m_next

fill_t:
  %ft = phi i32 [ 0, %fill_t_init ], [ %ft1, %fill_t_step ]
  %pi = phi i32 [ %pidx, %fill_t_init ], [ %pi1, %fill_t_step ]
  %ft_done = icmp sge i32 %ft, %fnt
  br i1 %ft_done, label %fill_m_next, label %fill_t_step
fill_t_step:
  %tb = call %struct.Bounds3f @pbrt_tri_bounds(ptr %fmp, i32 %ft)
  %pi64 = sext i32 %pi to i64
  %dst = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pi64
  call void @pack_build_prim(ptr %dst, i32 %fm, i32 %ft, %struct.Bounds3f %tb)
  %ft1 = add i32 %ft, 1
  %pi1 = add i32 %pi, 1
  br label %fill_t
fill_m_next:
  %pidx_after = phi i32 [ %pi, %fill_t ], [ %pidx_tpar, %fill_t_par ]
  %fm1 = add i32 %fm, 1
  br label %fill_m

; Fill analytic shapes (mesh_id = -1)
fill_sh:
  %fs = phi i32 [ 0, %fill_m ], [ %fs1, %fill_sh_step ]
  %pis = phi i32 [ %pidx, %fill_m ], [ %pis1, %fill_sh_step ]
  %fs_done = icmp sge i32 %fs, %ns_c
  br i1 %fs_done, label %fill_cv_init, label %fill_sh_step
fill_sh_step:
  %fs64 = sext i32 %fs to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %fs64
  %sb = call %struct.Bounds3f @pbrt_shape_bounds(ptr %shp)
  %pis64 = sext i32 %pis to i64
  %sdst = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pis64
  call void @pack_build_prim(ptr %sdst, i32 -1, i32 %fs, %struct.Bounds3f %sb)
  %fs1 = add i32 %fs, 1
  %pis1 = add i32 %pis, 1
  br label %fill_sh

; Fill curves (mesh_id = -2) — parallelized for large curve sets (e.g., 12M bunny-fur)!
fill_cv_init:
  %cv_big = icmp sge i32 %nc_c, 32768
  %cv_par = and i1 %cv_big, %has_mt
  br i1 %cv_par, label %fill_cv_par, label %fill_cv

fill_cv_par:
  %fcc0 = getelementptr %struct.FillCurveCtx, ptr %fc_ctx, i64 0, i32 0
  %fcc1 = getelementptr %struct.FillCurveCtx, ptr %fc_ctx, i64 0, i32 1
  %fcc2 = getelementptr %struct.FillCurveCtx, ptr %fc_ctx, i64 0, i32 2
  store ptr %bprims, ptr %fcc0, align 8
  store ptr %curves, ptr %fcc1, align 8
  store i32 %pis, ptr %fcc2, align 4
  call void @lml_parallel_for(i64 0, i64 %nc64, i64 4096, ptr @fill_curve_worker, ptr %fc_ctx)
  %pic_par = add i32 %pis, %nc_c
  br label %fill_inst

fill_cv:
  %fc = phi i32 [ 0, %fill_cv_init ], [ %fc1, %fill_cv_step ]
  %pic_s = phi i32 [ %pis, %fill_cv_init ], [ %pic1, %fill_cv_step ]
  %fc_done = icmp sge i32 %fc, %nc_c
  br i1 %fc_done, label %fill_inst, label %fill_cv_step
fill_cv_step:
  %fc64 = sext i32 %fc to i64
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %fc64, ptr %resolved_curve)
  %cb = call %struct.Bounds3f @pbrt_curve_bounds(ptr %cvp)
  %pic64 = sext i32 %pic_s to i64
  %cdst = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pic64
  call void @pack_build_prim(ptr %cdst, i32 -2, i32 %fc, %struct.Bounds3f %cb)
  %fc1 = add i32 %fc, 1
  %pic1 = add i32 %pic_s, 1
  br label %fill_cv

; Fill instances (mesh_id = -3)
fill_inst:
  %fi = phi i32 [ 0, %fill_cv ], [ 0, %fill_cv_par ], [ %fi1, %fill_inst_next ]
  %pii = phi i32 [ %pic_s, %fill_cv ], [ %pic_par, %fill_cv_par ], [ %pii_n, %fill_inst_next ]
  %fi_done = icmp sge i32 %fi, %ni_c
  br i1 %fi_done, label %chk_actual, label %fill_inst_step
fill_inst_step:
  %fi64 = sext i32 %fi to i64
  %instp = getelementptr %struct.PbrtInstance, ptr %instances, i64 %fi64
  %iproto_p = getelementptr %struct.PbrtInstance, ptr %instp, i64 0, i32 0
  %iproto = load ptr, ptr %iproto_p, align 8
  %iproto_null = icmp eq ptr %iproto, null
  br i1 %iproto_null, label %fill_inst_next, label %fill_inst_chk_b
fill_inst_chk_b:
  %iwb_p = getelementptr %struct.PbrtBVH, ptr %iproto, i64 0, i32 6
  %ipb = load %struct.Bounds3f, ptr %iwb_p, align 4
  %ipmin = extractvalue %struct.Bounds3f %ipb, 0
  %ipmax = extractvalue %struct.Bounds3f %ipb, 1
  %ipminx = extractvalue %struct.Vec3f %ipmin, 0
  %ipmaxx = extractvalue %struct.Vec3f %ipmax, 0
  %ipminy = extractvalue %struct.Vec3f %ipmin, 1
  %ipmaxy = extractvalue %struct.Vec3f %ipmax, 1
  %ipminz = extractvalue %struct.Vec3f %ipmin, 2
  %ipmaxz = extractvalue %struct.Vec3f %ipmax, 2
  %iex = fcmp ugt float %ipminx, %ipmaxx
  %iey = fcmp ugt float %ipminy, %ipmaxy
  %iez = fcmp ugt float %ipminz, %ipmaxz
  %ie0 = or i1 %iex, %iey
  %i_empty = or i1 %ie0, %iez
  br i1 %i_empty, label %fill_inst_next, label %fill_inst_emit
fill_inst_emit:
  %im_p = getelementptr %struct.PbrtInstance, ptr %instp, i64 0, i32 1, i32 0
  %anim_p = getelementptr %struct.PbrtInstance, ptr %instp, i64 0, i32 3
  %anim = load ptr, ptr %anim_p, align 8
  %ib = call %struct.Bounds3f @instance_bounds(ptr %im_p, ptr %anim, %struct.Bounds3f %ipb)
  %pii64 = sext i32 %pii to i64
  %idst = getelementptr %struct.BVHBuildPrim, ptr %bprims, i64 %pii64
  call void @pack_build_prim(ptr %idst, i32 -3, i32 %fi, %struct.Bounds3f %ib)
  %pii1 = add i32 %pii, 1
  br label %fill_inst_next
fill_inst_next:
  %pii_n = phi i32 [ %pii, %fill_inst_step ], [ %pii, %fill_inst_chk_b ], [ %pii1, %fill_inst_emit ]
  %fi1 = add i32 %fi, 1
  br label %fill_inst

chk_actual:
  %act_empty = icmp sle i32 %pii, 0
  br i1 %act_empty, label %free_empty, label %choose_build
free_empty:
  %raw_bp_e = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %raw_bp_e)
  call void @lml_free(ptr %ordered)
  call void @lml_free(ptr %nodes)
  br label %ret_empty

choose_build:
  %tri_count = trunc i64 %tot_t64 to i32
  call void @restore_shape_order(ptr %bprims, ptr %ordered, ptr %meshes, i32 %nm_c, ptr %shapes, i32 %ns_c, i32 %nc_c, i32 %tri_count)
  switch i32 %policy, label %choose_binary [
    i32 -4, label %kd_build
    i32 -3, label %hl_build
  ]

kd_build:
  %kd_wb = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 6
  %kd_tree = call ptr @pbrt_build_kdtree(ptr %bprims, i32 %pii, ptr %ordered, ptr %settings, ptr %kd_wb)
  %failed_kd = icmp eq ptr %kd_tree, null
  br i1 %failed_kd, label %fail_alloc, label %kd_ready
kd_ready:
  %kd_raw = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %kd_raw)
  %kd_insts = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 8
  %kd_ni = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 9
  %kd_tex = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 10
  store ptr %instances, ptr %kd_insts, align 8
  store i32 %ni_c, ptr %kd_ni, align 4
  store ptr %textures, ptr %kd_tex, align 8
  br label %install_bvh

hl_build:
  %hl_nc = call i32 @pbrt_build_hlbvh(ptr %bprims, i32 %pii, ptr %nodes, ptr %ordered, ptr %settings)
  %failed_hl = icmp eq i32 %hl_nc, 0
  br i1 %failed_hl, label %fail_alloc, label %hl_ready
hl_ready:
  %hl_raw = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %hl_raw)
  br label %install_bvh

choose_binary:
  ; Do not stop early for pure triangles: SAH orders coincident hits
  ; before the final Tri8 collapse. Preserve the worker context layout.
  %big_bvh = icmp sge i32 %pii, 32768
  %sah = icmp sgt i32 %policy, 0
  %multi = and i1 %big_bvh, %has_mt
  %parallel = and i1 %multi, %sah
  br i1 %parallel, label %run_par, label %run_ser

run_ser:
  call void @compute_bounds_v4(ptr %bprims, i32 0, i32 %pii, ptr %root_bmn_a, ptr %root_bmx_a, ptr %root_c2mn_a, ptr %root_c2mx_a)
  %r_bmn_s = load <4 x float>, ptr %root_bmn_a, align 16
  %r_bmx_s = load <4 x float>, ptr %root_bmx_a, align 16
  %r_cmn_s = load <4 x float>, ptr %root_c2mn_a, align 16
  %r_cmx_s = load <4 x float>, ptr %root_c2mx_a, align 16
  store i32 0, ptr %node_cnt, align 4
  store i32 0, ptr %ord_cnt, align 4
  %root_s = call i32 @bvh_build_rec(ptr %bprims, i32 0, i32 %pii, i32 0, i32 %policy, <4 x float> %r_bmn_s, <4 x float> %r_bmx_s, <4 x float> %r_cmn_s, <4 x float> %r_cmx_s, ptr %nodes, ptr %node_cnt, ptr %ordered, ptr %ord_cnt)
  %raw_bp_s = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %raw_bp_s)
  %nc_ser = load i32, ptr %node_cnt, align 4
  br label %install_bvh

; --- Level-Synchronous In-Place Parallel Top-Down BVH Build (O(1) scratch, zero nodes page faults!) ---
run_par:
  ; Compute root (bmin, bmax, c2min, c2max) ONCE in parallel with 16..64 slices (smooth hybrid P+E load balance!)
  %nsl_r_raw = ashr i32 %pii, 14
  %nsl_r_lo = icmp slt i32 %nsl_r_raw, 16
  %nsl_r_a = select i1 %nsl_r_lo, i32 16, i32 %nsl_r_raw
  %nsl_r_hi = icmp sgt i32 %nsl_r_a, 64
  %nsl_r = select i1 %nsl_r_hi, i32 64, i32 %nsl_r_a
  %nsl_r64 = sext i32 %nsl_r to i64
  %bc0 = getelementptr %struct.TopBoundsCtx, ptr %b_ctx, i64 0, i32 0
  %bc1 = getelementptr %struct.TopBoundsCtx, ptr %b_ctx, i64 0, i32 1
  %bc2 = getelementptr %struct.TopBoundsCtx, ptr %b_ctx, i64 0, i32 2
  %bc3 = getelementptr %struct.TopBoundsCtx, ptr %b_ctx, i64 0, i32 3
  %bc4 = getelementptr %struct.TopBoundsCtx, ptr %b_ctx, i64 0, i32 4
  store ptr %bprims, ptr %bc0, align 8
  store i32 0, ptr %bc1, align 4
  store i32 %pii, ptr %bc2, align 4
  store i32 %nsl_r, ptr %bc3, align 4
  store ptr %b_outs, ptr %bc4, align 8
  call void @lml_parallel_for(i64 0, i64 %nsl_r64, i64 1, ptr @top_bounds_worker, ptr %b_ctx)
  %inf_pr = call <4 x float> @v4_inf_pos()
  %inf_nr = call <4 x float> @v4_inf_neg()
  br label %red_root

red_root:
  %rr_i = phi i64 [ 0, %run_par ], [ %rr_i1, %red_root ]
  %rr_bmn = phi <4 x float> [ %inf_pr, %run_par ], [ %rr_bmn1, %red_root ]
  %rr_bmx = phi <4 x float> [ %inf_nr, %run_par ], [ %rr_bmx1, %red_root ]
  %rr_cmn = phi <4 x float> [ %inf_pr, %run_par ], [ %rr_cmn1, %red_root ]
  %rr_cmx = phi <4 x float> [ %inf_nr, %run_par ], [ %rr_cmx1, %red_root ]
  %rr_p = getelementptr [64 x %struct.TopBoundsOut], ptr %b_outs, i64 0, i64 %rr_i
  %rr_p0 = getelementptr %struct.TopBoundsOut, ptr %rr_p, i64 0, i32 0
  %rr_p1 = getelementptr %struct.TopBoundsOut, ptr %rr_p, i64 0, i32 1
  %rr_p2 = getelementptr %struct.TopBoundsOut, ptr %rr_p, i64 0, i32 2
  %rr_p3 = getelementptr %struct.TopBoundsOut, ptr %rr_p, i64 0, i32 3
  %rr_v0 = load <4 x float>, ptr %rr_p0, align 16
  %rr_v1 = load <4 x float>, ptr %rr_p1, align 16
  %rr_v2 = load <4 x float>, ptr %rr_p2, align 16
  %rr_v3 = load <4 x float>, ptr %rr_p3, align 16
  %rr_bmn1 = call <4 x float> @vmin4(<4 x float> %rr_bmn, <4 x float> %rr_v0)
  %rr_bmx1 = call <4 x float> @vmax4(<4 x float> %rr_bmx, <4 x float> %rr_v1)
  %rr_cmn1 = call <4 x float> @vmin4(<4 x float> %rr_cmn, <4 x float> %rr_v2)
  %rr_cmx1 = call <4 x float> @vmax4(<4 x float> %rr_cmx, <4 x float> %rr_v3)
  %rr_i1 = add i64 %rr_i, 1
  %rr_m = icmp slt i64 %rr_i1, %nsl_r64
  br i1 %rr_m, label %red_root, label %init_top0

init_top0:
  ; Init top_nodes[0] = leaf task [0, pii) at depth 0 with exact root bounds
  %tn0_0 = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 0
  %tn0_1 = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 1
  %tn0_2 = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 2
  %tn0_3 = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 3
  %tn0_l = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 4
  %tn0_r = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 5
  %tn0_a = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 6
  %tn0_s = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 7
  %tn0_e = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 8
  %tn0_d = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 9
  %tn0_is = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 0, i32 11
  store <4 x float> %rr_bmn1, ptr %tn0_0, align 16
  store <4 x float> %rr_bmx1, ptr %tn0_1, align 16
  store <4 x float> %rr_cmn1, ptr %tn0_2, align 16
  store <4 x float> %rr_cmx1, ptr %tn0_3, align 16
  store i32 -1, ptr %tn0_l, align 4
  store i32 -1, ptr %tn0_r, align 4
  store i32 0, ptr %tn0_a, align 4
  store i32 0, ptr %tn0_s, align 4
  store i32 %pii, ptr %tn0_e, align 4
  store i32 0, ptr %tn0_d, align 4
  store i32 0, ptr %tn0_is, align 4
  store i32 0, ptr %cur_lvl, align 4

  ; Geometry, not worker count, determines the top-level task frontier.
  ; Target 64 subtrees (minimum 4096 primitives per task). For the largest
  ; nodes use chunked partitioning above max(65536, pii / 32).
  %pth0 = sdiv i32 %pii, 64
  %pth_lo = icmp slt i32 %pth0, 4096
  %par_thresh = select i1 %pth_lo, i32 4096, i32 %pth0
  %ipt0 = ashr i32 %pii, 5
  %ipt_lo = icmp slt i32 %ipt0, 65536
  %inner_par_thresh = select i1 %ipt_lo, i32 65536, i32 %ipt0
  br label %lvl_loop

lvl_loop:
  %n_top = phi i32 [ 1, %init_top0 ], [ %n_top_after_lvl, %lvl_copy_nxt ]
  %n_leaves = phi i32 [ 1, %init_top0 ], [ %n_leaves_after_lvl, %lvl_copy_nxt ]
  %n_cur_lvl = phi i32 [ 1, %init_top0 ], [ %n_nxt_after_med, %lvl_copy_nxt ]
  %room_top = icmp sle i32 %n_top, 509
  br i1 %room_top, label %cls_init, label %collect_tasks

cls_init:
  %rem_nodes = sub i32 511, %n_top
  %rem_slots = ashr i32 %rem_nodes, 1
  br label %cls_loop

cls_loop:
  %cli = phi i32 [ 0, %cls_init ], [ %cli1, %cls_next ]
  %n_big = phi i32 [ 0, %cls_init ], [ %n_big_n, %cls_next ]
  %n_med = phi i32 [ 0, %cls_init ], [ %n_med_n, %cls_next ]
  %cl_done = icmp sge i32 %cli, %n_cur_lvl
  br i1 %cl_done, label %run_big_init, label %cls_step

cls_step:
  %cli64 = sext i32 %cli to i64
  %cl_up = getelementptr [256 x i32], ptr %cur_lvl, i64 0, i64 %cli64
  %cl_u = load i32, ptr %cl_up, align 4
  %cl_u64 = sext i32 %cl_u to i64
  %cl_tn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %cl_u64
  %cl_sp = getelementptr %struct.TopNode, ptr %cl_tn, i64 0, i32 7
  %cl_ep = getelementptr %struct.TopNode, ptr %cl_tn, i64 0, i32 8
  %cl_dp = getelementptr %struct.TopNode, ptr %cl_tn, i64 0, i32 9
  %cl_s = load i32, ptr %cl_sp, align 4
  %cl_e = load i32, ptr %cl_ep, align 4
  %cl_d = load i32, ptr %cl_dp, align 4
  %cl_sz = sub i32 %cl_e, %cl_s
  %used_sl = add i32 %n_big, %n_med
  %has_sl = icmp slt i32 %used_sl, %rem_slots
  %d_ok = icmp slt i32 %cl_d, 60
  %sz_ok = icmp sgt i32 %cl_sz, %par_thresh
  %ok0 = and i1 %has_sl, %d_ok
  %can_sp = and i1 %ok0, %sz_ok
  br i1 %can_sp, label %cls_big_or_med, label %cls_next

cls_big_or_med:
  %is_big = icmp sge i32 %cl_sz, %inner_par_thresh
  br i1 %is_big, label %cls_add_big, label %cls_add_med

cls_add_big:
  %nb64 = sext i32 %n_big to i64
  %bp_w = getelementptr [256 x i32], ptr %big_lvl, i64 0, i64 %nb64
  store i32 %cl_u, ptr %bp_w, align 4
  %n_big1 = add i32 %n_big, 1
  br label %cls_next

cls_add_med:
  %nm64 = sext i32 %n_med to i64
  %mp_w = getelementptr [256 x i32], ptr %med_lvl, i64 0, i64 %nm64
  store i32 %cl_u, ptr %mp_w, align 4
  %n_med1 = add i32 %n_med, 1
  br label %cls_next

cls_next:
  %n_big_n = phi i32 [ %n_big, %cls_step ], [ %n_big1, %cls_add_big ], [ %n_big, %cls_add_med ]
  %n_med_n = phi i32 [ %n_med, %cls_step ], [ %n_med, %cls_add_big ], [ %n_med1, %cls_add_med ]
  %cli1 = add i32 %cli, 1
  br label %cls_loop

run_big_init:
  br label %big_loop

big_loop:
  %bi = phi i32 [ 0, %run_big_init ], [ %bi1, %big_next ]
  %n_top_b = phi i32 [ %n_top, %run_big_init ], [ %n_top_bn, %big_next ]
  %n_lvs_b = phi i32 [ %n_leaves, %run_big_init ], [ %n_lvs_bn, %big_next ]
  %n_nxt_b = phi i32 [ 0, %run_big_init ], [ %n_nxt_bn, %big_next ]
  %b_done = icmp sge i32 %bi, %n_big
  br i1 %b_done, label %run_med_chk, label %big_step

big_step:
  %bi64 = sext i32 %bi to i64
  %bu_p = getelementptr [256 x i32], ptr %big_lvl, i64 0, i64 %bi64
  %bu = load i32, ptr %bu_p, align 4
  %bu64 = sext i32 %bu to i64
  %bu_tn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %bu64
  %bu_0p = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 0
  %bu_1p = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 1
  %bu_2p = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 2
  %bu_3p = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 3
  %bu_sp = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 7
  %bu_ep = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 8
  %bu_dp = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 9
  %bu_bmn = load <4 x float>, ptr %bu_0p, align 16
  %bu_bmx = load <4 x float>, ptr %bu_1p, align 16
  %bu_cmn = load <4 x float>, ptr %bu_2p, align 16
  %bu_cmx = load <4 x float>, ptr %bu_3p, align 16
  %bu_s = load i32, ptr %bu_sp, align 4
  %bu_e = load i32, ptr %bu_ep, align 4
  %bu_d = load i32, ptr %bu_dp, align 4
  %L_id = add i32 %n_top_b, 0
  %R_id = add i32 %n_top_b, 1
  %L64 = sext i32 %L_id to i64
  %R64 = sext i32 %R_id to i64
  %L_tn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %L64
  %R_tn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %R64
  %L0_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 0
  %L1_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 1
  %L2_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 2
  %L3_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 3
  %R0_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 0
  %R1_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 1
  %R2_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 2
  %R3_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 3
  %did_sp = call i32 @bvh_top_split_par(ptr %bprims, i32 %bu_s, i32 %bu_e, <4 x float> %bu_bmn, <4 x float> %bu_bmx, <4 x float> %bu_cmn, <4 x float> %bu_cmx, ptr %tmp_dim, ptr %tmp_mid, ptr %L0_p, ptr %L1_p, ptr %L2_p, ptr %L3_p, ptr %R0_p, ptr %R1_p, ptr %R2_p, ptr %R3_p)
  %sp_ok = icmp ne i32 %did_sp, 0
  br i1 %sp_ok, label %big_apply, label %big_unsplit

big_unsplit:
  %bu_lp_u = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 4
  store i32 -2, ptr %bu_lp_u, align 4
  br label %big_next

big_apply:
  %sp_dim = load i32, ptr %tmp_dim, align 4
  %sp_mid = load i32, ptr %tmp_mid, align 4
  %d_next = add i32 %bu_d, 1
  %bu_lp = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 4
  %bu_rp = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 5
  %bu_ap = getelementptr %struct.TopNode, ptr %bu_tn, i64 0, i32 6
  store i32 %L_id, ptr %bu_lp, align 4
  store i32 %R_id, ptr %bu_rp, align 4
  store i32 %sp_dim, ptr %bu_ap, align 4
  %Ll_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 4
  %Lr_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 5
  %Ls_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 7
  %Le_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 8
  %Ld_p = getelementptr %struct.TopNode, ptr %L_tn, i64 0, i32 9
  store i32 -1, ptr %Ll_p, align 4
  store i32 -1, ptr %Lr_p, align 4
  store i32 %bu_s, ptr %Ls_p, align 4
  store i32 %sp_mid, ptr %Le_p, align 4
  store i32 %d_next, ptr %Ld_p, align 4
  %Rl_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 4
  %Rr_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 5
  %Rs_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 7
  %Re_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 8
  %Rd_p = getelementptr %struct.TopNode, ptr %R_tn, i64 0, i32 9
  store i32 -1, ptr %Rl_p, align 4
  store i32 -1, ptr %Rr_p, align 4
  store i32 %sp_mid, ptr %Rs_p, align 4
  store i32 %bu_e, ptr %Re_p, align 4
  store i32 %d_next, ptr %Rd_p, align 4
  %nx0_64 = sext i32 %n_nxt_b to i64
  %nx1 = add i32 %n_nxt_b, 1
  %nx1_64 = sext i32 %nx1 to i64
  %nx0_p = getelementptr [256 x i32], ptr %nxt_lvl, i64 0, i64 %nx0_64
  %nx1_p = getelementptr [256 x i32], ptr %nxt_lvl, i64 0, i64 %nx1_64
  store i32 %L_id, ptr %nx0_p, align 4
  store i32 %R_id, ptr %nx1_p, align 4
  %n_top_ba = add i32 %n_top_b, 2
  %n_lvs_ba = add i32 %n_lvs_b, 1
  %n_nxt_ba = add i32 %n_nxt_b, 2
  br label %big_next

big_next:
  %n_top_bn = phi i32 [ %n_top_b, %big_unsplit ], [ %n_top_ba, %big_apply ]
  %n_lvs_bn = phi i32 [ %n_lvs_b, %big_unsplit ], [ %n_lvs_ba, %big_apply ]
  %n_nxt_bn = phi i32 [ %n_nxt_b, %big_unsplit ], [ %n_nxt_ba, %big_apply ]
  %bi1 = add i32 %bi, 1
  br label %big_loop

run_med_chk:
  %has_med = icmp sgt i32 %n_med, 0
  br i1 %has_med, label %run_med_go, label %lvl_swap

run_med_go:
  %mc0 = getelementptr %struct.TopMedCtx, ptr %med_ctx, i64 0, i32 0
  %mc1 = getelementptr %struct.TopMedCtx, ptr %med_ctx, i64 0, i32 1
  %mc2 = getelementptr %struct.TopMedCtx, ptr %med_ctx, i64 0, i32 2
  %mc3 = getelementptr %struct.TopMedCtx, ptr %med_ctx, i64 0, i32 3
  %mc4 = getelementptr %struct.TopMedCtx, ptr %med_ctx, i64 0, i32 4
  store ptr %bprims, ptr %mc0, align 8
  store ptr %top_nodes, ptr %mc1, align 8
  store ptr %med_lvl, ptr %mc2, align 8
  store ptr %med_ok, ptr %mc3, align 8
  store i32 %n_top_b, ptr %mc4, align 4
  %n_med64 = sext i32 %n_med to i64
  %med_par = icmp sgt i32 %n_med, 1
  br i1 %med_par, label %med_run_par, label %med_run_ser

med_run_par:
  call void @lml_parallel_for(i64 0, i64 %n_med64, i64 1, ptr @top_med_split_worker, ptr %med_ctx)
  br label %med_collect

med_run_ser:
  call void @top_med_split_worker(i64 0, i64 1, i32 0, ptr %med_ctx)
  br label %med_collect

med_collect:
  %n_med2 = shl i32 %n_med, 1
  %n_top_m = add i32 %n_top_b, %n_med2
  br label %mc_loop

mc_loop:
  %mi_c = phi i32 [ 0, %med_collect ], [ %mi_c1, %mc_next ]
  %n_lvs_m = phi i32 [ %n_lvs_b, %med_collect ], [ %n_lvs_mn, %mc_next ]
  %n_nxt_m = phi i32 [ %n_nxt_b, %med_collect ], [ %n_nxt_mn, %mc_next ]
  %mc_done = icmp sge i32 %mi_c, %n_med
  br i1 %mc_done, label %lvl_swap, label %mc_step

mc_step:
  %mi_c64 = sext i32 %mi_c to i64
  %mok_p = getelementptr [256 x i32], ptr %med_ok, i64 0, i64 %mi_c64
  %mok = load i32, ptr %mok_p, align 4
  %mok_b = icmp ne i32 %mok, 0
  br i1 %mok_b, label %mc_push, label %mc_next

mc_push:
  %moff2 = shl i32 %mi_c, 1
  %mL = add i32 %n_top_b, %moff2
  %mR = add i32 %mL, 1
  %mn0_64 = sext i32 %n_nxt_m to i64
  %mn1 = add i32 %n_nxt_m, 1
  %mn1_64 = sext i32 %mn1 to i64
  %mn0_p = getelementptr [256 x i32], ptr %nxt_lvl, i64 0, i64 %mn0_64
  %mn1_p = getelementptr [256 x i32], ptr %nxt_lvl, i64 0, i64 %mn1_64
  store i32 %mL, ptr %mn0_p, align 4
  store i32 %mR, ptr %mn1_p, align 4
  %n_lvs_ma = add i32 %n_lvs_m, 1
  %n_nxt_ma = add i32 %n_nxt_m, 2
  br label %mc_next

mc_next:
  %n_lvs_mn = phi i32 [ %n_lvs_m, %mc_step ], [ %n_lvs_ma, %mc_push ]
  %n_nxt_mn = phi i32 [ %n_nxt_m, %mc_step ], [ %n_nxt_ma, %mc_push ]
  %mi_c1 = add i32 %mi_c, 1
  br label %mc_loop

lvl_swap:
  %n_top_after_lvl = phi i32 [ %n_top_b, %run_med_chk ], [ %n_top_m, %mc_loop ]
  %n_leaves_after_lvl = phi i32 [ %n_lvs_b, %run_med_chk ], [ %n_lvs_m, %mc_loop ]
  %n_nxt_after_med = phi i32 [ %n_nxt_b, %run_med_chk ], [ %n_nxt_m, %mc_loop ]
  %has_nxt = icmp sgt i32 %n_nxt_after_med, 0
  br i1 %has_nxt, label %lvl_copy_nxt, label %collect_tasks

lvl_copy_nxt:
  %nxt64 = sext i32 %n_nxt_after_med to i64
  %nxt_bytes = shl i64 %nxt64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %cur_lvl, ptr %nxt_lvl, i64 %nxt_bytes, i1 false)
  br label %lvl_loop

collect_tasks:
  %n_top_fin = phi i32 [ %n_top, %lvl_loop ], [ %n_top_after_lvl, %lvl_swap ]
  %n_leaves_fin = phi i32 [ %n_leaves, %lvl_loop ], [ %n_leaves_after_lvl, %lvl_swap ]
  ; If top tree didn't split at all (1 leaf), run serial builder directly
  %only_one = icmp sle i32 %n_leaves_fin, 1
  br i1 %only_one, label %run_ser, label %dfs_collect_init

dfs_collect_init:
  store i32 0, ptr %dfs_stk, align 4
  br label %dfs_collect

dfs_collect:
  %dsp = phi i32 [ 1, %dfs_collect_init ], [ %dsp_n, %dfs_c_next ]
  %ntsk = phi i32 [ 0, %dfs_collect_init ], [ %ntsk_n, %dfs_c_next ]
  %d_empty = icmp sle i32 %dsp, 0
  br i1 %d_empty, label %launch_tasks, label %dfs_pop

dfs_pop:
  %dsp1 = sub i32 %dsp, 1
  %dsp1_64 = sext i32 %dsp1 to i64
  %dp_u = getelementptr [512 x i32], ptr %dfs_stk, i64 0, i64 %dsp1_64
  %du = load i32, ptr %dp_u, align 4
  %du64 = sext i32 %du to i64
  %dtn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %du64
  %dlp = getelementptr %struct.TopNode, ptr %dtn, i64 0, i32 4
  %dl = load i32, ptr %dlp, align 4
  %dis_leaf = icmp slt i32 %dl, 0
  br i1 %dis_leaf, label %dfs_add_task, label %dfs_push_lr

dfs_add_task:
  %ntsk_idx64 = sext i32 %ntsk to i64
  %ttp = getelementptr [256 x i32], ptr %task_top_ids, i64 0, i64 %ntsk_idx64
  store i32 %du, ptr %ttp, align 4
  %ntsk1 = add i32 %ntsk, 1
  br label %dfs_c_next

dfs_push_lr:
  %drp = getelementptr %struct.TopNode, ptr %dtn, i64 0, i32 5
  %dr = load i32, ptr %drp, align 4
  %p0_p = getelementptr [512 x i32], ptr %dfs_stk, i64 0, i64 %dsp1_64
  store i32 %dr, ptr %p0_p, align 4
  %dsp_r = add i32 %dsp1, 1
  %dsp_r64 = sext i32 %dsp_r to i64
  %p1_p = getelementptr [512 x i32], ptr %dfs_stk, i64 0, i64 %dsp_r64
  store i32 %dl, ptr %p1_p, align 4
  %dsp_both = add i32 %dsp1, 2
  br label %dfs_c_next

dfs_c_next:
  %dsp_n = phi i32 [ %dsp1, %dfs_add_task ], [ %dsp_both, %dfs_push_lr ]
  %ntsk_n = phi i32 [ %ntsk1, %dfs_add_task ], [ %ntsk, %dfs_push_lr ]
  br label %dfs_collect

launch_tasks:
  ; Sort task_order[0..ntsk-1] descending by primitive count (LPT scheduling) to eliminate tail stragglers!
  br label %to_init

to_init:
  %to_i = phi i32 [ 0, %launch_tasks ], [ %to_i1, %to_init_step ]
  %to_idone = icmp sge i32 %to_i, %ntsk
  br i1 %to_idone, label %to_sort_outer, label %to_init_step

to_init_step:
  %to_i64 = sext i32 %to_i to i64
  %to_op = getelementptr [256 x i32], ptr %task_order, i64 0, i64 %to_i64
  store i32 %to_i, ptr %to_op, align 4
  %to_up = getelementptr [256 x i32], ptr %task_top_ids, i64 0, i64 %to_i64
  %to_u = load i32, ptr %to_up, align 4
  %to_u64 = sext i32 %to_u to i64
  %to_sp = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %to_u64, i32 7
  %to_ep = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %to_u64, i32 8
  %to_s = load i32, ptr %to_sp, align 4
  %to_e = load i32, ptr %to_ep, align 4
  %to_sz = sub i32 %to_e, %to_s
  %to_szp = getelementptr [256 x i32], ptr %task_sz, i64 0, i64 %to_i64
  store i32 %to_sz, ptr %to_szp, align 4
  %to_i1 = add i32 %to_i, 1
  br label %to_init

to_sort_outer:
  %to_si = phi i32 [ 1, %to_init ], [ %to_si1, %to_sort_put ]
  %to_sdone = icmp sge i32 %to_si, %ntsk
  br i1 %to_sdone, label %launch_tasks_go, label %to_sort_key

to_sort_key:
  %to_si64 = sext i32 %to_si to i64
  %to_kp = getelementptr [256 x i32], ptr %task_order, i64 0, i64 %to_si64
  %to_kid = load i32, ptr %to_kp, align 4
  %to_kid64 = sext i32 %to_kid to i64
  %to_kszp = getelementptr [256 x i32], ptr %task_sz, i64 0, i64 %to_kid64
  %to_ksz = load i32, ptr %to_kszp, align 4
  %to_j0 = sub i32 %to_si, 1
  br label %to_sort_inner

to_sort_inner:
  %to_j = phi i32 [ %to_j0, %to_sort_key ], [ %to_j1, %to_sort_shift ]
  %to_jok = icmp sge i32 %to_j, 0
  br i1 %to_jok, label %to_sort_cmp, label %to_sort_put

to_sort_cmp:
  %to_j64 = sext i32 %to_j to i64
  %to_pp = getelementptr [256 x i32], ptr %task_order, i64 0, i64 %to_j64
  %to_pid = load i32, ptr %to_pp, align 4
  %to_pid64 = sext i32 %to_pid to i64
  %to_pszp = getelementptr [256 x i32], ptr %task_sz, i64 0, i64 %to_pid64
  %to_psz = load i32, ptr %to_pszp, align 4
  %to_lt = icmp slt i32 %to_psz, %to_ksz
  br i1 %to_lt, label %to_sort_shift, label %to_sort_put

to_sort_shift:
  %to_jp1 = add i32 %to_j, 1
  %to_jp1_64 = sext i32 %to_jp1 to i64
  %to_dp = getelementptr [256 x i32], ptr %task_order, i64 0, i64 %to_jp1_64
  store i32 %to_pid, ptr %to_dp, align 4
  %to_j1 = sub i32 %to_j, 1
  br label %to_sort_inner

to_sort_put:
  %to_put_i = add i32 %to_j, 1
  %to_put_64 = sext i32 %to_put_i to i64
  %to_put_p = getelementptr [256 x i32], ptr %task_order, i64 0, i64 %to_put_64
  store i32 %to_kid, ptr %to_put_p, align 4
  %to_si1 = add i32 %to_si, 1
  br label %to_sort_outer

launch_tasks_go:
  %tc0 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 0
  %tc1 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 1
  %tc2 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 2
  %tc3 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 3
  %tc4 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 4
  %tc5 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 5
  %tc6 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 6
  %tc7 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 7
  %tc8 = getelementptr %struct.BVHBuildTaskCtx, ptr %task_ctx, i64 0, i32 8
  store ptr %bprims, ptr %tc0, align 8
  store ptr %nodes, ptr %tc1, align 8
  store ptr %ordered, ptr %tc2, align 8
  store ptr %top_nodes, ptr %tc3, align 8
  store ptr %task_top_ids, ptr %tc4, align 8
  store ptr %task_src, ptr %tc5, align 8
  store ptr %task_cnt, ptr %tc6, align 8
  store i32 %policy, ptr %tc7, align 4
  store ptr %task_order, ptr %tc8, align 8
  %ntsk64 = sext i32 %ntsk to i64
  call void @lml_parallel_for(i64 0, i64 %ntsk64, i64 1, ptr @bvh_build_task_worker, ptr %task_ctx)
  ; Free bprims IMMEDIATELY (frees ~9.2 GB on 288M tris!) before allocating exact final_nodes
  %raw_bp_p = load ptr, ptr %raw_bprims, align 8
  call void @lml_free(ptr %raw_bp_p)

  ; Assign exact final DFS pre-order LinearBVHNode offsets across top tree + all task subtrees
  store i32 0, ptr %t_cur, align 4
  store i32 0, ptr %n_cur, align 4
  call void @bvh_top_assign_dfs(i32 0, ptr %top_nodes, ptr %task_cnt, ptr %task_dst, ptr %t_cur, ptr %n_cur)
  %tot_nc = load i32, ptr %n_cur, align 4

  ; Allocate exact-sized final_nodes (tot_nc * 32B) and compact in parallel!
  %tot_nc64 = sext i32 %tot_nc to i64
  %fin_bytes = mul i64 %tot_nc64, ptrtoint (ptr getelementptr (%struct.LinearBVHNode, ptr null, i32 1) to i64)
  %final_nodes = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %fin_bytes)
  %fin_ok = icmp ne ptr %final_nodes, null
  br i1 %fin_ok, label %par_reloc, label %inplace_reloc

par_reloc:
  %rc0 = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 0
  %rc1 = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 1
  %rc2 = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 2
  %rc3 = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 3
  %rc4 = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 4
  store ptr %nodes, ptr %rc0, align 8
  store ptr %final_nodes, ptr %rc1, align 8
  store ptr %task_src, ptr %rc2, align 8
  store ptr %task_dst, ptr %rc3, align 8
  store ptr %task_cnt, ptr %rc4, align 8
  call void @lml_parallel_for(i64 0, i64 %ntsk64, i64 1, ptr @bvh_reloc_worker, ptr %reloc_ctx)
  call void @lml_free(ptr %nodes)
  br label %emit_top_nodes

inplace_reloc:
  ; OOM fallback: dst_k < src_k and dst_k + cnt_k < src_{k+1} holds strictly for every task k!
  %rc0_i = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 0
  %rc1_i = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 1
  %rc2_i = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 2
  %rc3_i = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 3
  %rc4_i = getelementptr %struct.BVHRelocCtx, ptr %reloc_ctx, i64 0, i32 4
  store ptr %nodes, ptr %rc0_i, align 8
  store ptr %nodes, ptr %rc1_i, align 8
  store ptr %task_src, ptr %rc2_i, align 8
  store ptr %task_dst, ptr %rc3_i, align 8
  store ptr %task_cnt, ptr %rc4_i, align 8
  call void @bvh_reloc_worker(i64 0, i64 %ntsk64, i32 0, ptr %reloc_ctx)
  br label %emit_top_nodes

emit_top_nodes:
  %par_nodes = phi ptr [ %final_nodes, %par_reloc ], [ %nodes, %inplace_reloc ]
  br label %et_loop

et_loop:
  %eti = phi i32 [ 0, %emit_top_nodes ], [ %eti1, %et_next ]
  %et_done = icmp sge i32 %eti, %n_top_fin
  br i1 %et_done, label %install_bvh, label %et_step

et_step:
  %et64 = sext i32 %eti to i64
  %et_tn = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %et64
  %et_lp = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 4
  %et_l = load i32, ptr %et_lp, align 4
  %et_is_int = icmp sge i32 %et_l, 0
  br i1 %et_is_int, label %et_write, label %et_next

et_write:
  %et_0p = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 0
  %et_1p = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 1
  %et_rp = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 5
  %et_ap = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 6
  %et_dp = getelementptr %struct.TopNode, ptr %et_tn, i64 0, i32 10
  %et_bmn = load <4 x float>, ptr %et_0p, align 16
  %et_bmx = load <4 x float>, ptr %et_1p, align 16
  %et_box = call %struct.Bounds3f @v4_to_bounds3(<4 x float> %et_bmn, <4 x float> %et_bmx)
  %et_r = load i32, ptr %et_rp, align 4
  %et_ax = load i32, ptr %et_ap, align 4
  %et_dst = load i32, ptr %et_dp, align 4
  %et_r64 = sext i32 %et_r to i64
  %et_rdp = getelementptr [512 x %struct.TopNode], ptr %top_nodes, i64 0, i64 %et_r64, i32 10
  %et_sec = load i32, ptr %et_rdp, align 4

  %et_dst64 = sext i32 %et_dst to i64
  %dn = getelementptr %struct.LinearBVHNode, ptr %par_nodes, i64 %et_dst64
  %dn0 = getelementptr %struct.LinearBVHNode, ptr %dn, i64 0, i32 0
  %dn1 = getelementptr %struct.LinearBVHNode, ptr %dn, i64 0, i32 1
  %dn2 = getelementptr %struct.LinearBVHNode, ptr %dn, i64 0, i32 2
  %dn3 = getelementptr %struct.LinearBVHNode, ptr %dn, i64 0, i32 3
  store %struct.Bounds3f %et_box, ptr %dn0, align 4
  store i32 %et_sec, ptr %dn1, align 4
  store i16 0, ptr %dn2, align 2
  %et_ax8 = trunc i32 %et_ax to i8
  store i8 %et_ax8, ptr %dn3, align 1
  br label %et_next

et_next:
  %eti1 = add i32 %eti, 1
  br label %et_loop

install_bvh:
  %nodes_fin = phi ptr [ %nodes, %run_ser ], [ %par_nodes, %et_loop ], [ %nodes, %kd_ready ], [ %nodes, %hl_ready ]
  %nc = phi i32 [ %nc_ser, %run_ser ], [ %tot_nc, %et_loop ], [ 0, %kd_ready ], [ %hl_nc, %hl_ready ]
  %kd = phi ptr [ null, %run_ser ], [ null, %et_loop ], [ %kd_tree, %kd_ready ], [ null, %hl_ready ]
  %bounds_addr = phi ptr [ %nodes, %run_ser ], [ %par_nodes, %et_loop ], [ %kd_wb, %kd_ready ], [ %nodes, %hl_ready ]
  %wb = load %struct.Bounds3f, ptr %bounds_addr, align 4
  %f0 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  store ptr %nodes_fin, ptr %f0, align 8
  store i32 %nc, ptr %f1, align 4
  store ptr %ordered, ptr %f2, align 8
  store i32 %pii, ptr %f3, align 4
  store ptr %meshes, ptr %f4, align 8
  store i32 %n_meshes, ptr %f5, align 4
  store %struct.Bounds3f %wb, ptr %f6, align 4
  store ptr %shapes, ptr %f7, align 8
  store i32 %n_shapes, ptr %f8, align 4
  store ptr %curves, ptr %f9, align 8
  store i32 %n_curves, ptr %f10, align 4
  store ptr %kd, ptr %f11, align 8
  br i1 %is_kd, label %success, label %upgrade

upgrade:
  ; Collapse binary SAH BVH into 128B CWBVH8 + 288B Tri8Verts + 36B AlphaLane + HotCurve
  call void @mbvh8_upgrade(ptr %bvh, ptr %instances, i32 %ni_c, ptr %textures, i64 %tot_t64)
  ; The plain binary fallback has no instance or alpha context.
  %up_count = load i32, ptr %f1, align 4
  %plain = icmp sge i32 %up_count, 0
  %need_i = icmp sgt i32 %ni_c, 0
  %need_t = icmp ne ptr %textures, null
  %need_pack = or i1 %need_i, %need_t
  %unsafe_plain = and i1 %plain, %need_pack
  br i1 %unsafe_plain, label %release_plain, label %success
release_plain:
  call void @pbrt_bvh_free(ptr %bvh)
  ret i32 0
success:
  ret i32 1
}

; ============================================================================
; 64B-Aligned 8-Wide AVX2 MBVH8 + 288B Tri8Verts / 36B AlphaLane Builder
; ============================================================================

define internal ptr @alloc_aligned64(i64 %bytes, ptr %out_raw) nounwind {
entry:
  %pad = add i64 %bytes, 64
  %raw = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pad)
  store ptr %raw, ptr %out_raw, align 8
  %is_null = icmp eq ptr %raw, null
  br i1 %is_null, label %ret_null, label %align
ret_null:
  ret ptr null
align:
  %ip = ptrtoint ptr %raw to i64
  %ip1 = add i64 %ip, 63
  %ip2 = and i64 %ip1, -64
  %ap = inttoptr i64 %ip2 to ptr
  ret ptr %ap
}

define internal <8 x float> @splat8(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <8 x float> undef, float %v, i32 0
  %b = shufflevector <8 x float> %a, <8 x float> poison, <8 x i32> zeroinitializer
  ret <8 x float> %b
}

; Pack all triangles inside binary subtree %bin_root into contiguous 288B Tri8Verts + compact per-tri metadata
; (8B BVHPrimRef if opaque, 36B AlphaLane if alpha). All GEP offsets use 64-bit arithmetic (safe for 250M+ tris!).
; Stores starting block index into *out_first_blk and returns exact triangle count n_tris (>= 1).
define internal i32 @pack_subtree_tris(i32 %bin_root, i1 %is_alpha_leaf, ptr %bin_nodes, ptr %prims, ptr %meshes, ptr %verts_arr, ptr %meta_base_arr, ptr %meta_arr, ptr %blk_cnt_p, ptr %tri_cnt_p, ptr %out_first_blk) nounwind {
entry:
  %stk = alloca [128 x i32], align 4
  %first_blk = load i32, ptr %blk_cnt_p, align 4
  %first_tri = load i32, ptr %tri_cnt_p, align 4
  store i32 %first_blk, ptr %out_first_blk, align 4
  store i32 %bin_root, ptr %stk, align 4
  br label %walk

walk:
  %sp = phi i32 [ 1, %entry ], [ %sp_n, %walk_next ]
  %lane = phi i32 [ 0, %entry ], [ %lane_n, %walk_next ]
  %empty = icmp sle i32 %sp, 0
  br i1 %empty, label %flush_tail, label %pop_node

pop_node:
  %spm1 = sub i32 %sp, 1
  %sp64 = sext i32 %spm1 to i64
  %stp = getelementptr [128 x i32], ptr %stk, i64 0, i64 %sp64
  %bn_idx = load i32, ptr %stp, align 4
  %bn64 = sext i32 %bn_idx to i64
  %bnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %bn64
  %np_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %is_leaf = icmp sgt i32 %np, 0
  br i1 %is_leaf, label %do_leaf, label %push_children

push_children:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %sec = load i32, ptr %sec_p, align 4
  %left = add i32 %bn_idx, 1
  %p0_64 = sext i32 %spm1 to i64
  %p0p = getelementptr [128 x i32], ptr %stk, i64 0, i64 %p0_64
  store i32 %sec, ptr %p0p, align 4
  %sp_r = add i32 %spm1, 1
  %p1_64 = sext i32 %sp_r to i64
  %p1p = getelementptr [128 x i32], ptr %stk, i64 0, i64 %p1_64
  store i32 %left, ptr %p1p, align 4
  %sp_both = add i32 %spm1, 2
  br label %walk_next

do_leaf:
  %fp_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %first_p = load i32, ptr %fp_p, align 4
  %end_p = add i32 %first_p, %np
  br label %tri_loop

tri_loop:
  %pi = phi i32 [ %first_p, %do_leaf ], [ %pi1, %tri_next ]
  %cur_lane = phi i32 [ %lane, %do_leaf ], [ %next_lane, %tri_next ]
  %tdone = icmp sge i32 %pi, %end_p
  br i1 %tdone, label %walk_next, label %tri_pack

tri_pack:
  %pi64 = sext i32 %pi to i64
  %pref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %mid_p = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 0
  %tid_p = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 1
  %mid = load i32, ptr %mid_p, align 4
  %tid = load i32, ptr %tid_p, align 4
  %mid64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %Pp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 2
  %Ip = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 5
  %P = load ptr, ptr %Pp, align 8
  %Idx = load ptr, ptr %Ip, align 8
  %tid64 = sext i32 %tid to i64
  %o0 = mul i64 %tid64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %Idx, i64 %o0
  %i1p = getelementptr i32, ptr %Idx, i64 %o1
  %i2p = getelementptr i32, ptr %Idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %i0_64 = sext i32 %i0 to i64
  %i1_64 = sext i32 %i1 to i64
  %i2_64 = sext i32 %i2 to i64
  %v0_off = mul i64 %i0_64, 3
  %v1_off = mul i64 %i1_64, 3
  %v2_off = mul i64 %i2_64, 3
  %v0xp = getelementptr float, ptr %P, i64 %v0_off
  %v0y_o = add i64 %v0_off, 1
  %v0z_o = add i64 %v0_off, 2
  %v0yp = getelementptr float, ptr %P, i64 %v0y_o
  %v0zp = getelementptr float, ptr %P, i64 %v0z_o
  %v1xp = getelementptr float, ptr %P, i64 %v1_off
  %v1y_o = add i64 %v1_off, 1
  %v1z_o = add i64 %v1_off, 2
  %v1yp = getelementptr float, ptr %P, i64 %v1y_o
  %v1zp = getelementptr float, ptr %P, i64 %v1z_o
  %v2xp = getelementptr float, ptr %P, i64 %v2_off
  %v2y_o = add i64 %v2_off, 1
  %v2z_o = add i64 %v2_off, 2
  %v2yp = getelementptr float, ptr %P, i64 %v2y_o
  %v2zp = getelementptr float, ptr %P, i64 %v2z_o
  %v0x = load float, ptr %v0xp, align 4
  %v0y = load float, ptr %v0yp, align 4
  %v0z = load float, ptr %v0zp, align 4
  %v1x = load float, ptr %v1xp, align 4
  %v1y = load float, ptr %v1yp, align 4
  %v1z = load float, ptr %v1zp, align 4
  %v2x = load float, ptr %v2xp, align 4
  %v2y = load float, ptr %v2yp, align 4
  %v2z = load float, ptr %v2zp, align 4

  %blk_i = load i32, ptr %blk_cnt_p, align 4
  %tri_i = load i32, ptr %tri_cnt_p, align 4
  %blk64 = sext i32 %blk_i to i64
  %tri64 = sext i32 %tri_i to i64
  %is_l0 = icmp eq i32 %cur_lane, 0
  br i1 %is_l0, label %set_base, label %store_verts

set_base:
  %mb_p = getelementptr [2 x i32], ptr %meta_base_arr, i64 %blk64, i32 0
  %order_p = getelementptr i32, ptr %mb_p, i32 1
  %tree = call i32 @pbrt_tree_code(ptr %bin_nodes, i32 %bin_root, ptr null, i32 0)
  store i32 %tri_i, ptr %mb_p, align 4
  store i32 %tree, ptr %order_p, align 4
  br label %store_verts

store_verts:
  %blk = getelementptr %struct.Tri8Verts, ptr %verts_arr, i64 %blk64
  %l64 = sext i32 %cur_lane to i64
  %b_v0x = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 0, i64 %l64
  %b_v0y = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 1, i64 %l64
  %b_v0z = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 2, i64 %l64
  %b_v1x = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 0, i64 %l64
  %b_v1y = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 1, i64 %l64
  %b_v1z = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 2, i64 %l64
  %b_v2x = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 0, i64 %l64
  %b_v2y = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 1, i64 %l64
  %b_v2z = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 2, i64 %l64
  store float %v0x, ptr %b_v0x, align 4
  store float %v0y, ptr %b_v0y, align 4
  store float %v0z, ptr %b_v0z, align 4
  store float %v1x, ptr %b_v1x, align 4
  store float %v1y, ptr %b_v1y, align 4
  store float %v1z, ptr %b_v1z, align 4
  store float %v2x, ptr %b_v2x, align 4
  store float %v2y, ptr %b_v2y, align 4
  store float %v2z, ptr %b_v2z, align 4
  %tri_i1 = add i32 %tri_i, 1
  store i32 %tri_i1, ptr %tri_cnt_p, align 4
  br i1 %is_alpha_leaf, label %pack_alpha_lane, label %pack_opaque_meta

pack_opaque_meta:
  %om_p = getelementptr %struct.BVHPrimRef, ptr %meta_arr, i64 %tri64
  %om_0 = getelementptr %struct.BVHPrimRef, ptr %om_p, i64 0, i32 0
  %om_1 = getelementptr %struct.BVHPrimRef, ptr %om_p, i64 0, i32 1
  store i32 %mid, ptr %om_0, align 4
  store i32 %tid, ptr %om_1, align 4
  br label %chk_full

pack_alpha_lane:
  %alane = getelementptr %struct.AlphaLane, ptr %meta_arr, i64 %tri64
  %al_midp = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 0
  %al_trp = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 1
  %al_tidp = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 2
  store i32 %mid, ptr %al_midp, align 4
  store i32 %tid, ptr %al_trp, align 4
  %af8_p = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 8
  %af8 = load i32, ptr %af8_p, align 4
  %aabits = lshr i32 %af8, 1
  %aatid = sub i32 %aabits, 1
  store i32 %aatid, ptr %al_tidp, align 4
  %has_at_l = icmp sge i32 %aatid, 0
  br i1 %has_at_l, label %pack_uv_chk, label %chk_full

pack_uv_chk:
  %uvp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 4
  %UV = load ptr, ptr %uvp, align 8
  %has_uv = icmp ne ptr %UV, null
  br i1 %has_uv, label %pack_uv_load, label %pack_uv_def

pack_uv_load:
  %u0o = shl i64 %i0_64, 1
  %v0o = or i64 %u0o, 1
  %u1o = shl i64 %i1_64, 1
  %v1o = or i64 %u1o, 1
  %u2o = shl i64 %i2_64, 1
  %v2o = or i64 %u2o, 1
  %u0p = getelementptr float, ptr %UV, i64 %u0o
  %v0p = getelementptr float, ptr %UV, i64 %v0o
  %u1p = getelementptr float, ptr %UV, i64 %u1o
  %v1p = getelementptr float, ptr %UV, i64 %v1o
  %u2p = getelementptr float, ptr %UV, i64 %u2o
  %v2p = getelementptr float, ptr %UV, i64 %v2o
  %u0_l = load float, ptr %u0p, align 4
  %v0_l = load float, ptr %v0p, align 4
  %u1_l = load float, ptr %u1p, align 4
  %v1_l = load float, ptr %v1p, align 4
  %u2_l = load float, ptr %u2p, align 4
  %v2_l = load float, ptr %v2p, align 4
  br label %pack_uv_store

pack_uv_def:
  ; Default barycentric UV: u = b1 + b2, v = b2 <=> (0,0), (1,0), (1,1)
  br label %pack_uv_store

pack_uv_store:
  %su0 = phi float [ %u0_l, %pack_uv_load ], [ 0.0, %pack_uv_def ]
  %sv0 = phi float [ %v0_l, %pack_uv_load ], [ 0.0, %pack_uv_def ]
  %su1 = phi float [ %u1_l, %pack_uv_load ], [ 1.0, %pack_uv_def ]
  %sv1 = phi float [ %v1_l, %pack_uv_load ], [ 0.0, %pack_uv_def ]
  %su2 = phi float [ %u2_l, %pack_uv_load ], [ 1.0, %pack_uv_def ]
  %sv2 = phi float [ %v2_l, %pack_uv_load ], [ 1.0, %pack_uv_def ]
  %al3 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 3
  %al4 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 4
  %al5 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 5
  %al6 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 6
  %al7 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 7
  %al8 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 8
  store float %su0, ptr %al3, align 4
  store float %sv0, ptr %al4, align 4
  store float %su1, ptr %al5, align 4
  store float %sv1, ptr %al6, align 4
  store float %su2, ptr %al7, align 4
  store float %sv2, ptr %al8, align 4
  br label %chk_full

chk_full:
  %lane1 = add i32 %cur_lane, 1
  %full = icmp eq i32 %lane1, 8
  br i1 %full, label %flush_full, label %tri_next

flush_full:
  %blk_i1 = add i32 %blk_i, 1
  store i32 %blk_i1, ptr %blk_cnt_p, align 4
  br label %tri_next

tri_next:
  %next_lane = phi i32 [ %lane1, %chk_full ], [ 0, %flush_full ]
  %pi1 = add i32 %pi, 1
  br label %tri_loop

walk_next:
  %sp_n = phi i32 [ %sp_both, %push_children ], [ %spm1, %tri_loop ]
  %lane_n = phi i32 [ %lane, %push_children ], [ %cur_lane, %tri_loop ]
  br label %walk

flush_tail:
  %has_tail = icmp sgt i32 %lane, 0
  br i1 %has_tail, label %do_tail, label %ret_cnt
do_tail:
  %tblk_i = load i32, ptr %blk_cnt_p, align 4
  %tblk_i1 = add i32 %tblk_i, 1
  store i32 %tblk_i1, ptr %blk_cnt_p, align 4
  br label %ret_cnt

ret_cnt:
  %end_tri = load i32, ptr %tri_cnt_p, align 4
  %n_tris = sub i32 %end_tri, %first_tri
  ret i32 %n_tris
}

; Pack all curves in a pure-curve binary leaf into contiguous segment IDs
define internal i32 @pack_leaf_curves(i32 %bin_idx, ptr %bin_nodes, ptr %prims, ptr %curves, ptr %hot_curves, ptr %hc_cnt_p, ptr %out_first_hc) nounwind {
entry:
  %b64 = sext i32 %bin_idx to i64
  %bnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %b64
  %fp_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %np_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 2
  %fp = load i32, ptr %fp_p, align 4
  %np = call i32 @leaf_count(ptr %np_p)
  %first_hc = load i32, ptr %hc_cnt_p, align 4
  store i32 %first_hc, ptr %out_first_hc, align 4
  %next_hc = add i32 %first_hc, %np
  store i32 %next_hc, ptr %hc_cnt_p, align 4
  %has_any = icmp sgt i32 %np, 0
  br i1 %has_any, label %loop, label %done

loop:
  %k = phi i32 [ 0, %entry ], [ %k1, %loop ]
  %pi = add i32 %fp, %k
  %pi64 = sext i32 %pi to i64
  %pref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %tid_p = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 1
  %cid = load i32, ptr %tid_p, align 4
  %hi = add i32 %first_hc, %k
  %hi64 = sext i32 %hi to i64
  %dst = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %hi64
  store i32 %cid, ptr %dst, align 4
  %k1 = add i32 %k, 1
  %more = icmp slt i32 %k1, %np
  br i1 %more, label %loop, label %done

done:
  ret i32 %np
}

; Pack all BilinearPatch shapes in a pure-BLP leaf or collapsed (<=4 patch) subtree into 64B %struct.HotBLP records
define internal i32 @pack_subtree_blps(i32 %bin_root, ptr %bin_nodes, ptr %prims, ptr %shapes, i32 %has_tex, ptr %hot_blps, ptr %blp_cnt_p, ptr %out_first_blp) nounwind {
entry:
  %stk = alloca [128 x i32], align 4
  %first_blp = load i32, ptr %blp_cnt_p, align 4
  store i32 %first_blp, ptr %out_first_blp, align 4
  store i32 %bin_root, ptr %stk, align 4
  br label %walk

walk:
  %sp = phi i32 [ 1, %entry ], [ %sp_n, %walk_next ]
  %cur_b = phi i32 [ %first_blp, %entry ], [ %cur_b_n, %walk_next ]
  %empty = icmp sle i32 %sp, 0
  br i1 %empty, label %done, label %pop_node

pop_node:
  %spm1 = sub i32 %sp, 1
  %sp64 = sext i32 %spm1 to i64
  %stp = getelementptr [128 x i32], ptr %stk, i64 0, i64 %sp64
  %bn_idx = load i32, ptr %stp, align 4
  %bn64 = sext i32 %bn_idx to i64
  %bnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %bn64
  %np_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %is_leaf = icmp sgt i32 %np, 0
  br i1 %is_leaf, label %do_leaf, label %push_children

push_children:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %sec = load i32, ptr %sec_p, align 4
  %left = add i32 %bn_idx, 1
  %p0p = getelementptr [128 x i32], ptr %stk, i64 0, i64 %sp64
  store i32 %sec, ptr %p0p, align 4
  %sp_r = add i32 %spm1, 1
  %p1_64 = sext i32 %sp_r to i64
  %p1p = getelementptr [128 x i32], ptr %stk, i64 0, i64 %p1_64
  store i32 %left, ptr %p1p, align 4
  %sp_both = add i32 %spm1, 2
  br label %walk_next

do_leaf:
  %fp_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %first_p = load i32, ptr %fp_p, align 4
  %end_p = add i32 %first_p, %np
  br label %blp_loop

blp_loop:
  %pi = phi i32 [ %first_p, %do_leaf ], [ %pi1, %blp_pack ]
  %bi = phi i32 [ %cur_b, %do_leaf ], [ %bi1, %blp_pack ]
  %bdone = icmp sge i32 %pi, %end_p
  br i1 %bdone, label %walk_next, label %blp_pack

blp_pack:
  %pi64 = sext i32 %pi to i64
  %pref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %sid_p = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 1
  %sid = load i32, ptr %sid_p, align 4
  %sid64 = sext i32 %sid to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %sid64
  %bi64 = sext i32 %bi to i64
  %dst = getelementptr %struct.HotBLP, ptr %hot_blps, i64 %bi64
  call void @pbrt_blp_pack_hot(ptr %shp, i32 %sid, i32 %has_tex, ptr %dst)
  %bi1 = add i32 %bi, 1
  %pi1 = add i32 %pi, 1
  br label %blp_loop

walk_next:
  %sp_n = phi i32 [ %sp_both, %push_children ], [ %spm1, %blp_loop ]
  %cur_b_n = phi i32 [ %cur_b, %push_children ], [ %bi, %blp_loop ]
  br label %walk

done:
  store i32 %cur_b, ptr %blp_cnt_p, align 4
  %n_blps = sub i32 %cur_b, %first_blp
  ret i32 %n_blps
}

; Evaluate expandability + surface area of binary node %cb: returns >= 0.0 if expandable, -1.0 if leaf/collapsible
define internal float @eval_slot_sa(i32 %cb, ptr %bin_nodes, ptr %sub_info) nounwind alwaysinline {
entry:
  %cb64 = sext i32 %cb to i64
  %cnode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %cb64
  %cnp_p = getelementptr %struct.LinearBVHNode, ptr %cnode, i64 0, i32 2
  %cnp16 = load i16, ptr %cnp_p, align 2
  %is_c_int = icmp eq i16 %cnp16, 0
  br i1 %is_c_int, label %chk_coll, label %ret_no

chk_coll:
  %csip = getelementptr i32, ptr %sub_info, i64 %cb64
  %csi = load i32, ptr %csip, align 4
  %cat = and i32 %csi, 1073741824
  %cbc = and i32 %csi, 134217728
  %cpc = and i32 %csi, 134217727
  %c_is_t = icmp ne i32 %cat, 0
  %c_le8 = icmp sle i32 %cpc, 8
  %keep_t8 = and i1 %c_is_t, %c_le8
  %keep_blp = icmp ne i32 %cbc, 0
  %keep_leaf = or i1 %keep_t8, %keep_blp
  br i1 %keep_leaf, label %ret_no, label %eval_a

eval_a:
  %cbox = load %struct.Bounds3f, ptr %cnode, align 4
  %area = call float @box_sa(%struct.Bounds3f %cbox)
  ret float %area

ret_no:
  ret float -1.0
}

; Restore depth-first physical lane numbering after greedy expansion.
define internal void @sort_frontier(ptr captures(none) %slots, i32 %count) nounwind {
entry:
  br label %outer
outer:
  %i = phi i32 [ 1, %entry ], [ %inc, %insert ]
  %done = icmp sge i32 %i, %count
  br i1 %done, label %finish, label %start
start:
  %p = getelementptr i32, ptr %slots, i32 %i
  %x = load i32, ptr %p, align 4
  br label %inner
inner:
  %j = phi i32 [ %i, %start ], [ %prev, %move ]
  %dest = getelementptr i32, ptr %slots, i32 %j
  %first = icmp eq i32 %j, 0
  br i1 %first, label %insert, label %compare
compare:
  %prev = sub i32 %j, 1
  %src = getelementptr i32, ptr %slots, i32 %prev
  %v = load i32, ptr %src, align 4
  %over = icmp sgt i32 %v, %x
  br i1 %over, label %move, label %insert
move:
  store i32 %v, ptr %dest, align 4
  br label %inner
insert:
  store i32 %x, ptr %dest, align 4
  %inc = add i32 %i, 1
  br label %outer
finish:
  ret void
}

; One child per byte, least significant byte first. Complement the three
; signs for reverse order when pushing a LIFO stack.
define internal i64 @active_children(ptr readonly captures(none) %node, i8 %mask, i32 %signs) nounwind memory(read) {
entry:
  %minus = sub i8 %mask, 1
  %rest = and i8 %mask, %minus
  %single = icmp eq i8 %rest, 0
  br i1 %single, label %one, label %many
one:
  %single_mask = zext i8 %mask to i64
  ret i64 %single_mask
many:
  %tree_p = getelementptr %struct.MBVH8Node, ptr %node, i64 0, i32 3
  %tree = load i32, ptr %tree_p, align 4
  %fallback = icmp eq i32 %tree, 0
  br i1 %fallback, label %loop, label %decode
decode:
  %groups = call i64 @pbrt_tree_groups(i32 %tree, i32 %signs)
  br label %loop
loop:
  %order = phi i64 [ -9205322385119247871, %many ], [ %groups, %decode ], [ %next, %loop ]
  %acc = phi i64 [ 0, %many ], [ 0, %decode ], [ %result, %loop ]
  %shift = phi i64 [ 0, %many ], [ 0, %decode ], [ %advance, %loop ]
  %low = trunc i64 %order to i8
  %byte = and i8 %low, %mask
  %present = icmp ne i8 %byte, 0
  %w = zext i8 %byte to i64
  %high = shl i64 %w, %shift
  %result = or i64 %acc, %high
  %add = select i1 %present, i64 8, i64 0
  %advance = add i64 %shift, %add
  %next = lshr i64 %order, 8
  %done = icmp eq i64 %next, 0
  br i1 %done, label %finish, label %loop
finish:
  ret i64 %result
}

define internal i32 @mbvh8_select_children(i32 %bin_idx, ptr %bin_nodes, ptr %sub_info, ptr %c_bin) nounwind {
entry:
  %c_sa = alloca [8 x float], align 16
  %b64 = sext i32 %bin_idx to i64
  %bnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %b64
  %np_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %sip = getelementptr i32, ptr %sub_info, i64 %b64
  %si_v = load i32, ptr %sip, align 4
  %all_tri_r = and i32 %si_v, 1073741824
  %blp_coll_r = and i32 %si_v, 134217728
  %pcnt_r = and i32 %si_v, 134217727
  %is_tri_r = icmp ne i32 %all_tri_r, 0
  %le8_r = icmp sle i32 %pcnt_r, 8
  %tri_leaf_r = and i1 %is_tri_r, %le8_r
  %blp_leaf_r = icmp ne i32 %blp_coll_r, 0
  %is_leaf_r = icmp sgt i32 %np, 0
  %single0 = or i1 %is_leaf_r, %tri_leaf_r
  %single_child = or i1 %single0, %blp_leaf_r
  br i1 %single_child, label %init_one, label %init_two

init_one:
  store i32 %bin_idx, ptr %c_bin, align 4
  ret i32 1

init_two:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %sec = load i32, ptr %sec_p, align 4
  %left = add i32 %bin_idx, 1
  %c0p = getelementptr i32, ptr %c_bin, i64 0
  %c1p = getelementptr i32, ptr %c_bin, i64 1
  store i32 %left, ptr %c0p, align 4
  store i32 %sec, ptr %c1p, align 4
  %sa0 = call float @eval_slot_sa(i32 %left, ptr %bin_nodes, ptr %sub_info)
  %sa1 = call float @eval_slot_sa(i32 %sec, ptr %bin_nodes, ptr %sub_info)
  %s0p = getelementptr [8 x float], ptr %c_sa, i64 0, i64 0
  %s1p = getelementptr [8 x float], ptr %c_sa, i64 0, i64 1
  store float %sa0, ptr %s0p, align 4
  store float %sa1, ptr %s1p, align 4
  br label %expand_loop

expand_loop:
  %nc = phi i32 [ 2, %init_two ], [ %nc1, %do_expand ]
  %full_c = icmp sge i32 %nc, 8
  br i1 %full_c, label %ret_nc, label %scan_slots

scan_slots:
  %si = phi i32 [ 0, %expand_loop ], [ %si1, %scan_slots ]
  %best_s = phi i32 [ -1, %expand_loop ], [ %bs_u, %scan_slots ]
  %best_a = phi float [ -1.0, %expand_loop ], [ %ba_u, %scan_slots ]
  %si64 = sext i32 %si to i64
  %sap = getelementptr [8 x float], ptr %c_sa, i64 0, i64 %si64
  %area = load float, ptr %sap, align 4
  %better = fcmp ogt float %area, %best_a
  %bs_u = select i1 %better, i32 %si, i32 %best_s
  %ba_u = select i1 %better, float %area, float %best_a
  %si1 = add i32 %si, 1
  %smore = icmp slt i32 %si1, %nc
  br i1 %smore, label %scan_slots, label %chk_best

chk_best:
  %found = icmp sge i32 %bs_u, 0
  br i1 %found, label %do_expand, label %ret_nc

do_expand:
  %bs64 = sext i32 %bs_u to i64
  %bs_p = getelementptr i32, ptr %c_bin, i64 %bs64
  %old_cb = load i32, ptr %bs_p, align 4
  %old64 = sext i32 %old_cb to i64
  %old_np = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %old64
  %old_sec_p = getelementptr %struct.LinearBVHNode, ptr %old_np, i64 0, i32 1
  %old_sec = load i32, ptr %old_sec_p, align 4
  %old_left = add i32 %old_cb, 1
  store i32 %old_left, ptr %bs_p, align 4
  %nc64 = sext i32 %nc to i64
  %app_p = getelementptr i32, ptr %c_bin, i64 %nc64
  store i32 %old_sec, ptr %app_p, align 4
  %sa_l = call float @eval_slot_sa(i32 %old_left, ptr %bin_nodes, ptr %sub_info)
  %sa_r = call float @eval_slot_sa(i32 %old_sec, ptr %bin_nodes, ptr %sub_info)
  %sal_p = getelementptr [8 x float], ptr %c_sa, i64 0, i64 %bs64
  %sar_p = getelementptr [8 x float], ptr %c_sa, i64 0, i64 %nc64
  store float %sa_l, ptr %sal_p, align 4
  store float %sa_r, ptr %sar_p, align 4
  %nc1 = add i32 %nc, 1
  br label %expand_loop

ret_nc:
  call void @sort_frontier(ptr %c_bin, i32 %nc)
  ret i32 %nc
}

; Conservatively quantize 1 axis of an 8-child origin+scale MBVH8 node into (origin, scale, qmin[8], qmax[8])
; Guarantees origin + qmin[i]*scale <= vmin[i] and origin + qmax[i]*scale >= vmax[i] in f32, fma, and f64!
define internal void @quantize_axis(i32 %n_c, <8 x float> %vmin, <8 x float> %vmax, ptr %out_orig, ptr %out_scale, ptr %out_qmin, ptr %out_qmax) nounwind alwaysinline {
entry:
  br label %mm_loop

mm_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %mm_loop ]
  %pmin = phi float [ f0x7F800000, %entry ], [ %pmin1, %mm_loop ]
  %pmax = phi float [ f0xFF800000, %entry ], [ %pmax1, %mm_loop ]
  %vn = extractelement <8 x float> %vmin, i32 %i
  %vx = extractelement <8 x float> %vmax, i32 %i
  %pmin1 = call float @fmin_s(float %pmin, float %vn)
  %pmax1 = call float @fmax_s(float %pmax, float %vx)
  %i1 = add i32 %i, 1
  %mm_more = icmp slt i32 %i1, %n_c
  br i1 %mm_more, label %mm_loop, label %chk_ext

chk_ext:
  store float %pmin1, ptr %out_orig, align 4
  %pmin_d = fpext float %pmin1 to double
  %pmax_d = fpext float %pmax1 to double
  %ext_d = fsub double %pmax_d, %pmin_d
  %ext_le0 = fcmp ule double %ext_d, 0.0
  %ext_inf = fcmp oeq double %ext_d, f0x7FF0000000000000
  %is_flat = or i1 %ext_le0, %ext_inf
  br i1 %is_flat, label %flat_axis, label %comp_scale

flat_axis:
  store float 0.0, ptr %out_scale, align 4
  br label %flat_loop

flat_loop:
  %fi = phi i32 [ 0, %flat_axis ], [ %fi1, %flat_loop ]
  %fqn = phi <8 x i8> [ zeroinitializer, %flat_axis ], [ %fqn1, %flat_loop ]
  %act_f = icmp slt i32 %fi, %n_c
  %qv_f = select i1 %act_f, i8 0, i8 -1
  %fqn1 = insertelement <8 x i8> %fqn, i8 %qv_f, i32 %fi
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, 8
  br i1 %fmore, label %flat_loop, label %flat_store

flat_store:
  store <8 x i8> %fqn1, ptr %out_qmin, align 8
  store <8 x i8> zeroinitializer, ptr %out_qmax, align 8
  ret void

comp_scale:
  %s_raw_d = fdiv double %ext_d, 255.0
  %s_raw = fptrunc double %s_raw_d to float
  %s_pos = fcmp ogt float %s_raw, 0.0
  %s_init = select i1 %s_pos, float %s_raw, float f0x00800000
  br label %s_chk_loop

s_chk_loop:
  %scale = phi float [ %s_init, %comp_scale ], [ %s_up, %s_bump ]
  %s_fin = fcmp olt float %scale, f0x7F800000
  %s_m255 = fmul float 255.0, %scale
  %s_top_a = fadd float %pmin1, %s_m255
  %s_top_f = call float @llvm.fma.f32(float 255.0, float %scale, float %pmin1)
  %sc_d = fpext float %scale to double
  %s_m255_d = fmul double 255.0, %sc_d
  %s_top_d = fadd double %pmin_d, %s_m255_d
  %sb0 = fcmp olt float %s_top_a, %pmax1
  %sb1 = fcmp olt float %s_top_f, %pmax1
  %sb2 = fcmp olt double %s_top_d, %pmax_d
  %sb01 = or i1 %sb0, %sb1
  %sb_any = or i1 %sb01, %sb2
  %do_bump = and i1 %s_fin, %sb_any
  br i1 %do_bump, label %s_bump, label %s_done

s_bump:
  %sb_i = bitcast float %scale to i32
  %sb_i1 = add i32 %sb_i, 1
  %s_up = bitcast i32 %sb_i1 to float
  br label %s_chk_loop

s_done:
  store float %scale, ptr %out_scale, align 4
  %inv_s_d = fdiv double 1.0, %sc_d
  br label %q_loop

q_loop:
  %qi = phi i32 [ 0, %s_done ], [ %qi1, %q_next ]
  %qmin_v = phi <8 x i8> [ zeroinitializer, %s_done ], [ %qmin_v1, %q_next ]
  %qmax_v = phi <8 x i8> [ zeroinitializer, %s_done ], [ %qmax_v1, %q_next ]
  %is_act = icmp slt i32 %qi, %n_c
  br i1 %is_act, label %q_act, label %q_empty

q_act:
  %cn = extractelement <8 x float> %vmin, i32 %qi
  %cx = extractelement <8 x float> %vmax, i32 %qi
  %cn_d = fpext float %cn to double
  %cx_d = fpext float %cx to double
  %dn_d = fsub double %cn_d, %pmin_d
  %sn_d = fmul double %dn_d, %inv_s_d
  %fn_d = call double @llvm.floor.f64(double %sn_d)
  %fn_ge0 = fcmp oge double %fn_d, 0.0
  %fn0 = select i1 %fn_ge0, double %fn_d, double 0.0
  %fn_le255 = fcmp ole double %fn0, 255.0
  %fn1 = select i1 %fn_le255, double %fn0, double 255.0
  %q0_init = fptosi double %fn1 to i32
  br label %qn_chk

qn_chk:
  %q0 = phi i32 [ %q0_init, %q_act ], [ %q0_dec, %qn_bump ]
  %q0_gt0 = icmp sgt i32 %q0, 0
  br i1 %q0_gt0, label %qn_test, label %qn_done

qn_test:
  %q0f = sitofp i32 %q0 to float
  %q0_m = fmul float %q0f, %scale
  %q0_a = fadd float %pmin1, %q0_m
  %q0_fma = call float @llvm.fma.f32(float %q0f, float %scale, float %pmin1)
  %q0d = sitofp i32 %q0 to double
  %q0_md = fmul double %q0d, %sc_d
  %q0_ad = fadd double %pmin_d, %q0_md
  %qn_b0 = fcmp ogt float %q0_a, %cn
  %qn_b1 = fcmp ogt float %q0_fma, %cn
  %qn_b2 = fcmp ogt double %q0_ad, %cn_d
  %qn_b01 = or i1 %qn_b0, %qn_b1
  %qn_bad = or i1 %qn_b01, %qn_b2
  br i1 %qn_bad, label %qn_bump, label %qn_done

qn_bump:
  %q0_dec = sub i32 %q0, 1
  br label %qn_chk

qn_done:
  %qmin_b = trunc i32 %q0 to i8
  %dx_d = fsub double %cx_d, %pmin_d
  %sx_d = fmul double %dx_d, %inv_s_d
  %fx_d = call double @llvm.ceil.f64(double %sx_d)
  %fx_ge0 = fcmp oge double %fx_d, 0.0
  %fx0 = select i1 %fx_ge0, double %fx_d, double 0.0
  %fx_le255 = fcmp ole double %fx0, 255.0
  %fx1 = select i1 %fx_le255, double %fx0, double 255.0
  %q1_init = fptosi double %fx1 to i32
  br label %qx_chk

qx_chk:
  %q1 = phi i32 [ %q1_init, %qn_done ], [ %q1_inc, %qx_bump ]
  %q1_lt255 = icmp slt i32 %q1, 255
  br i1 %q1_lt255, label %qx_test, label %qx_done

qx_test:
  %q1f = sitofp i32 %q1 to float
  %q1_m = fmul float %q1f, %scale
  %q1_a = fadd float %pmin1, %q1_m
  %q1_fma = call float @llvm.fma.f32(float %q1f, float %scale, float %pmin1)
  %q1d = sitofp i32 %q1 to double
  %q1_md = fmul double %q1d, %sc_d
  %q1_ad = fadd double %pmin_d, %q1_md
  %qx_b0 = fcmp olt float %q1_a, %cx
  %qx_b1 = fcmp olt float %q1_fma, %cx
  %qx_b2 = fcmp olt double %q1_ad, %cx_d
  %qx_b01 = or i1 %qx_b0, %qx_b1
  %qx_bad = or i1 %qx_b01, %qx_b2
  br i1 %qx_bad, label %qx_bump, label %qx_done

qx_bump:
  %q1_inc = add i32 %q1, 1
  br label %qx_chk

qx_done:
  %qmax_b = trunc i32 %q1 to i8
  br label %q_next

q_empty:
  br label %q_next

q_next:
  %qb_min = phi i8 [ %qmin_b, %qx_done ], [ -1, %q_empty ]
  %qb_max = phi i8 [ %qmax_b, %qx_done ], [ 0, %q_empty ]
  %qmin_v1 = insertelement <8 x i8> %qmin_v, i8 %qb_min, i32 %qi
  %qmax_v1 = insertelement <8 x i8> %qmax_v, i8 %qb_max, i32 %qi
  %qi1 = add i32 %qi, 1
  %qmore = icmp slt i32 %qi1, 8
  br i1 %qmore, label %q_loop, label %q_store

q_store:
  store <8 x i8> %qmin_v1, ptr %out_qmin, align 8
  store <8 x i8> %qmax_v1, ptr %out_qmax, align 8
  ret void
}

; Quantize and write origin, scale, valid_mask_f (normal float 1.0+eps!), and qx/qy/qz of a 128B %struct.MBVH8Node
define internal void @mbvh8_quantize_store(ptr %mnode, i32 %n_c, i32 %tree, <8 x float> %vminX, <8 x float> %vmaxX, <8 x float> %vminY, <8 x float> %vmaxY, <8 x float> %vminZ, <8 x float> %vmaxZ) nounwind alwaysinline {
entry:
  %ox_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 0, i64 0
  %oy_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 0, i64 1
  %oz_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 0, i64 2
  %vm_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 1
  %sx_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 2, i64 0
  %sy_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 2, i64 1
  %sz_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 2, i64 2
  %p0_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 3
  %qxn_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 4, i64 0
  %qxx_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 4, i64 1
  %qyn_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 5, i64 0
  %qyx_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 5, i64 1
  %qzn_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 6, i64 0
  %qzx_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 6, i64 1
  call void @quantize_axis(i32 %n_c, <8 x float> %vminX, <8 x float> %vmaxX, ptr %ox_p, ptr %sx_p, ptr %qxn_p, ptr %qxx_p)
  call void @quantize_axis(i32 %n_c, <8 x float> %vminY, <8 x float> %vmaxY, ptr %oy_p, ptr %sy_p, ptr %qyn_p, ptr %qyx_p)
  call void @quantize_axis(i32 %n_c, <8 x float> %vminZ, <8 x float> %vmaxZ, ptr %oz_p, ptr %sz_p, ptr %qzn_p, ptr %qzx_p)
  %vm_sh = shl i32 1, %n_c
  %vm_32 = sub i32 %vm_sh, 1
  ; OR with 0x3F800000 (1.0f exponent) so lane 3 of <4 x float> load is a normal float (ZERO denormal assists!)
  %vm_norm = or i32 %vm_32, 1065353216
  store i32 %vm_norm, ptr %vm_p, align 4
  store i32 %tree, ptr %p0_p, align 4
  ret void
}

; Recursive greedy surface-area 8-way collapse of binary SAH BVH into 128B CWBVH8 + 288B Tri8Verts + AlphaLane + HotCurve + HotBLP
; A packet of up to eight triangles rebuilds its exact bounds directly.
; Multi-packet and non-triangle leaves retain one LinearBVHNode each in
; a compact tail after the fixed MBVH8Pack header.
%struct.LeafRange = type { i32, i32 }

define internal i64 @record_bytes(ptr readonly captures(none) %nodes, ptr readonly captures(none) %info, i64 %size) nounwind memory(argmem: read) {
entry:
  br label %scan
scan:
  %i = phi i64 [ 0, %entry ], [ %next, %scan ]
  %total = phi i64 [ 0, %entry ], [ %updated, %scan ]
  %p = getelementptr i32, ptr %info, i64 %i
  %tag = load i32, ptr %p, align 4
  %tri = and i32 %tag, 1073741824
  %other = icmp eq i32 %tri, 0
  %n = and i32 %tag, 134217727
  %multi = icmp ugt i32 %n, 8
  %needs_box = or i1 %other, %multi
  %cp = getelementptr %struct.LinearBVHNode, ptr %nodes, i64 %i, i32 2
  %count = load i16, ptr %cp, align 2
  %leaf = icmp ne i16 %count, 0
  %retain = and i1 %needs_box, %leaf
  %one = zext i1 %retain to i64
  %updated = add i64 %total, %one
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %size
  br i1 %more, label %scan, label %done
done:
  %bytes = ptrtoint ptr getelementptr (%struct.LinearBVHNode, ptr null, i64 1) to i64
  %result = mul i64 %updated, %bytes
  ret i64 %result
}

; Each binary frontier leaf belongs to just one worker. Reuse its offset
; for the packed index until the records are gathered.
define internal %struct.LeafRange @mark_record(ptr captures(none) %node, i32 %id, i32 %first, i32 %meta, i32 %n, i1 %tri, i1 %alpha) nounwind alwaysinline memory(argmem: write) {
entry:
  %other = xor i1 %tri, true
  %multi = icmp ugt i32 %n, 8
  %needs_box = or i1 %other, %multi
  %leaf = icmp ne i32 %n, 0
  %mark = and i1 %needs_box, %leaf
  br i1 %mark, label %retain, label %inline
inline:
  %a = insertvalue %struct.LeafRange poison, i32 %first, 0
  %b = insertvalue %struct.LeafRange %a, i32 %meta, 1
  ret %struct.LeafRange %b
retain:
  %offset = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  store i32 %first, ptr %offset, align 4
  %packet = select i1 %alpha, i32 32767, i32 16383
  %kind = select i1 %tri, i32 %packet, i32 %meta
  %c = insertvalue %struct.LeafRange poison, i32 %id, 0
  %d = insertvalue %struct.LeafRange %c, i32 %kind, 1
  ret %struct.LeafRange %d
}

define internal void @gather_records(ptr noalias captures(none) %pack, ptr noalias readonly captures(none) %nodes, ptr noalias captures(none) %wide, i32 %count) nounwind memory(argmem: readwrite) {
entry:
  %tail = getelementptr %struct.MBVH8Pack, ptr %pack, i64 1
  br label %node
node:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %start = phi i32 [ 0, %entry ], [ %end, %advance ]
  %base = getelementptr %struct.MBVH8Node, ptr %wide, i32 %i
  %maskp = getelementptr %struct.MBVH8Node, ptr %base, i64 0, i32 1
  %valid = load i8, ptr %maskp, align 1
  br label %lane
lane:
  %j = phi i32 [ 0, %node ], [ %j1, %update ]
  %cursor = phi i32 [ %start, %node ], [ %end, %update ]
  %mask = phi i8 [ %valid, %node ], [ %rest, %update ]
  %meta = getelementptr %struct.MBVH8Node, ptr %base, i64 0, i32 8, i32 %j
  %tag = load i16, ptr %meta, align 2
  %opaque = icmp eq i16 %tag, 16383
  %other = icmp uge i16 %tag, 32767
  %keep = or i1 %opaque, %other
  br i1 %keep, label %copy, label %update
copy:
  %slot = getelementptr %struct.MBVH8Node, ptr %base, i64 0, i32 7, i32 %j
  %id = load i32, ptr %slot, align 4
  %from = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 %id
  %to = getelementptr %struct.LinearBVHNode, ptr %tail, i32 %cursor
  %item = load %struct.LinearBVHNode, ptr %from, align 4
  store %struct.LinearBVHNode %item, ptr %to, align 4
  store i32 %cursor, ptr %slot, align 4
  %cursor1 = add i32 %cursor, 1
  br label %update
update:
  %end = phi i32 [ %cursor, %lane ], [ %cursor1, %copy ]
  %j1 = add i32 %j, 1
  %rest = lshr i8 %mask, 1
  %again = icmp ne i8 %rest, 0
  br i1 %again, label %lane, label %advance
advance:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %count
  br i1 %more, label %node, label %done
done:
  ret void
}

; The two packet classes use reserved end tags. For other classes, the
; base tag without an inline count points to the exact binary record.
define internal %struct.LeafRange @leaf_range(ptr readonly captures(none) %pack, i32 %index, i32 %tag, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, i1 %initial) nounwind alwaysinline memory(argmem: read) {
entry:
  %opaque = icmp eq i32 %tag, 16383
  %alpha = icmp eq i32 %tag, 32767
  %multi = or i1 %opaque, %alpha
  %other = icmp uge i32 %tag, 32768
  %inline_n = and i32 %tag, 8191
  %zero = icmp eq i32 %inline_n, 0
  %exact = and i1 %zero, %other
  %lookup = or i1 %exact, %multi
  br i1 %lookup, label %bounds, label %inline
inline:
  %has_alpha = icmp uge i32 %tag, 16384
  %base = select i1 %has_alpha, i32 16383, i32 1
  %lanes = sub i32 %tag, %base
  %size = select i1 %other, i32 %inline_n, i32 %lanes
  %a = insertvalue %struct.LeafRange poison, i32 %index, 0
  %b = insertvalue %struct.LeafRange %a, i32 %size, 1
  ret %struct.LeafRange %b
bounds:
  %tail = getelementptr %struct.MBVH8Pack, ptr %pack, i64 1
  %node = getelementptr %struct.LinearBVHNode, ptr %tail, i32 %index
  %box = load %struct.Bounds3f, ptr %node, align 4
  %hit = call i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, i1 %initial)
  %fp = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  %cp = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 2
  %first = load i32, ptr %fp, align 4
  %n = call i32 @leaf_count(ptr %cp)
  %accepted = select i1 %hit, i32 %n, i32 0
  %c = insertvalue %struct.LeafRange poison, i32 %first, 0
  %d = insertvalue %struct.LeafRange %c, i32 %accepted, 1
  ret %struct.LeafRange %d
}

define internal i32 @mbvh8_collapse_rec(i32 %bin_idx, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %curves, ptr %shapes, i32 %has_tex, ptr %mbvh_nodes, ptr %mbvh_cnt_p, ptr %tri8_verts, ptr %tri8_base, ptr %tri8_prims, ptr %tri8_cnt_p, ptr %tri8_tri_cnt_p, ptr %alpha_verts, ptr %alpha_base, ptr %alpha_lanes, ptr %alpha_cnt_p, ptr %alpha_tri_cnt_p, ptr %hot_curves, ptr %hc_cnt_p, ptr %hot_blps, ptr %blp_cnt_p) nounwind {
entry:
  %c_bin = alloca [8 x i32], align 4
  %first_blk_a = alloca i32, align 4
  %first_hc_a = alloca i32, align 4
  %first_blp_a = alloca i32, align 4

  %my_id = load i32, ptr %mbvh_cnt_p, align 4
  %my_next = add i32 %my_id, 1
  store i32 %my_next, ptr %mbvh_cnt_p, align 4

  %n_c = call i32 @mbvh8_select_children(i32 %bin_idx, ptr %bin_nodes, ptr %sub_info, ptr %c_bin)
  %my64 = sext i32 %my_id to i64
  %mnode = getelementptr %struct.MBVH8Node, ptr %mbvh_nodes, i64 %my64
  %has_hc_buf = icmp ne ptr %hot_curves, null
  %has_blp_buf = icmp ne ptr %hot_blps, null
  br label %fill_loop

fill_loop:
  %fi = phi i32 [ 0, %entry ], [ %fi1, %fill_next ]
  %vminX = phi <8 x float> [ zeroinitializer, %entry ], [ %vminX1, %fill_next ]
  %vmaxX = phi <8 x float> [ zeroinitializer, %entry ], [ %vmaxX1, %fill_next ]
  %vminY = phi <8 x float> [ zeroinitializer, %entry ], [ %vminY1, %fill_next ]
  %vmaxY = phi <8 x float> [ zeroinitializer, %entry ], [ %vmaxY1, %fill_next ]
  %vminZ = phi <8 x float> [ zeroinitializer, %entry ], [ %vminZ1, %fill_next ]
  %vmaxZ = phi <8 x float> [ zeroinitializer, %entry ], [ %vmaxZ1, %fill_next ]
  %fdone = icmp sge i32 %fi, %n_c
  br i1 %fdone, label %store_bounds, label %fill_slot

fill_slot:
  %fi64 = sext i32 %fi to i64
  %fcbp = getelementptr [8 x i32], ptr %c_bin, i64 0, i64 %fi64
  %fcb = load i32, ptr %fcbp, align 4
  %fcb64 = sext i32 %fcb to i64
  %fnode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %fcb64
  %fbox = load %struct.Bounds3f, ptr %fnode, align 4
  %fbmin = extractvalue %struct.Bounds3f %fbox, 0
  %fbmax = extractvalue %struct.Bounds3f %fbox, 1
  %bx0 = extractvalue %struct.Vec3f %fbmin, 0
  %by0 = extractvalue %struct.Vec3f %fbmin, 1
  %bz0 = extractvalue %struct.Vec3f %fbmin, 2
  %bx1 = extractvalue %struct.Vec3f %fbmax, 0
  %by1 = extractvalue %struct.Vec3f %fbmax, 1
  %bz1 = extractvalue %struct.Vec3f %fbmax, 2
  %vminX1 = insertelement <8 x float> %vminX, float %bx0, i32 %fi
  %vmaxX1 = insertelement <8 x float> %vmaxX, float %bx1, i32 %fi
  %vminY1 = insertelement <8 x float> %vminY, float %by0, i32 %fi
  %vmaxY1 = insertelement <8 x float> %vmaxY, float %by1, i32 %fi
  %vminZ1 = insertelement <8 x float> %vminZ, float %bz0, i32 %fi
  %vmaxZ1 = insertelement <8 x float> %vmaxZ, float %bz1, i32 %fi

  %fnp_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 2
  %fnp = call i32 @leaf_count(ptr %fnp_p)
  %fsip = getelementptr i32, ptr %sub_info, i64 %fcb64
  %fsi = load i32, ptr %fsip, align 4
  %fat = and i32 %fsi, 1073741824
  %fac = and i32 %fsi, -2147483648
  %fha = and i32 %fsi, 536870912
  %fbc = and i32 %fsi, 134217728
  %fpc = and i32 %fsi, 134217727
  %f_all_tri = icmp ne i32 %fat, 0
  %f_all_cv = icmp ne i32 %fac, 0
  %f_has_alpha = icmp ne i32 %fha, 0
  %f_blp_coll = icmp ne i32 %fbc, 0
  %f_is_leaf = icmp sgt i32 %fnp, 0
  %f_le8 = icmp sle i32 %fpc, 8
  %f_leaf_or_le8 = or i1 %f_is_leaf, %f_le8
  %make_tri8 = and i1 %f_all_tri, %f_leaf_or_le8
  br i1 %make_tri8, label %slot_tri8_disp, label %chk_blp_slot

slot_tri8_disp:
  br i1 %f_has_alpha, label %slot_tri8_alpha, label %slot_tri8_opaque

slot_tri8_opaque:
  %n_tris_o = call i32 @pack_subtree_tris(i32 %fcb, i1 false, ptr %bin_nodes, ptr %prims, ptr %meshes, ptr %tri8_verts, ptr %tri8_base, ptr %tri8_prims, ptr %tri8_cnt_p, ptr %tri8_tri_cnt_p, ptr %first_blk_a)
  %fblk_o = load i32, ptr %first_blk_a, align 4
  %tmeta_o = add i32 1, %n_tris_o
  br label %slot_store

slot_tri8_alpha:
  %n_tris_a = call i32 @pack_subtree_tris(i32 %fcb, i1 true, ptr %bin_nodes, ptr %prims, ptr %meshes, ptr %alpha_verts, ptr %alpha_base, ptr %alpha_lanes, ptr %alpha_cnt_p, ptr %alpha_tri_cnt_p, ptr %first_blk_a)
  %fblk_a = load i32, ptr %first_blk_a, align 4
  %tmeta_a = add i32 16383, %n_tris_a
  br label %slot_store

chk_blp_slot:
  %make_blp = and i1 %f_blp_coll, %has_blp_buf
  br i1 %make_blp, label %slot_blp, label %chk_leaf_type

slot_blp:
  %n_blp_p = call i32 @pack_subtree_blps(i32 %fcb, ptr %bin_nodes, ptr %prims, ptr %shapes, i32 %has_tex, ptr %hot_blps, ptr %blp_cnt_p, ptr %first_blp_a)
  %fblp = load i32, ptr %first_blp_a, align 4
  br label %slot_store

chk_leaf_type:
  br i1 %f_is_leaf, label %chk_hc_leaf, label %slot_int

chk_hc_leaf:
  %make_hc = and i1 %f_all_cv, %has_hc_buf
  br i1 %make_hc, label %slot_hc, label %slot_gen

slot_hc:
  %n_hc_p = call i32 @pack_leaf_curves(i32 %fcb, ptr %bin_nodes, ptr %prims, ptr %curves, ptr %hot_curves, ptr %hc_cnt_p, ptr %first_hc_a)
  %fhc = load i32, ptr %first_hc_a, align 4
  br label %slot_store

slot_gen:
  %fg_off_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 1
  %fg_off = load i32, ptr %fg_off_p, align 4
  br label %slot_store

slot_int:
  %cid = call i32 @mbvh8_collapse_rec(i32 %fcb, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %curves, ptr %shapes, i32 %has_tex, ptr %mbvh_nodes, ptr %mbvh_cnt_p, ptr %tri8_verts, ptr %tri8_base, ptr %tri8_prims, ptr %tri8_cnt_p, ptr %tri8_tri_cnt_p, ptr %alpha_verts, ptr %alpha_base, ptr %alpha_lanes, ptr %alpha_cnt_p, ptr %alpha_tri_cnt_p, ptr %hot_curves, ptr %hc_cnt_p, ptr %hot_blps, ptr %blp_cnt_p)
  br label %slot_store

slot_store:
  %slot_id = phi i32 [ %fblk_o, %slot_tri8_opaque ], [ %fblk_a, %slot_tri8_alpha ], [ %fblp, %slot_blp ], [ %fhc, %slot_hc ], [ %fg_off, %slot_gen ], [ %cid, %slot_int ]
  %slot_tag = phi i32 [ %tmeta_o, %slot_tri8_opaque ], [ %tmeta_a, %slot_tri8_alpha ], [ 40960, %slot_blp ], [ 49152, %slot_hc ], [ 32768, %slot_gen ], [ 1, %slot_int ]
  %marked = call %struct.LeafRange @mark_record(ptr %fnode, i32 %fcb, i32 %slot_id, i32 %slot_tag, i32 %fnp, i1 %f_all_tri, i1 %f_has_alpha)
  %c_idx = extractvalue %struct.LeafRange %marked, 0
  %c_meta = extractvalue %struct.LeafRange %marked, 1
  %cidx_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %fi64
  %cmeta_p = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %fi64
  store i32 %c_idx, ptr %cidx_p, align 4
  %c_meta16 = trunc i32 %c_meta to i16
  store i16 %c_meta16, ptr %cmeta_p, align 2
  br label %fill_next

fill_next:
  %fi1 = add i32 %fi, 1
  br label %fill_loop

store_bounds:
  %order_code = call i32 @pbrt_tree_code(ptr %bin_nodes, i32 %bin_idx, ptr %c_bin, i32 %n_c)
  call void @mbvh8_quantize_store(ptr %mnode, i32 %n_c, i32 %order_code, <8 x float> %vminX, <8 x float> %vmaxX, <8 x float> %vminY, <8 x float> %vmaxY, <8 x float> %vminZ, <8 x float> %vmaxZ)
  ret i32 %my_id
}

; Exact dry-run count of MBVH8Node, opaque Tri8Verts/tris, alpha Tri8Verts/tris, HotCurves, and HotBLPs
define internal void @mbvh8_count_rec(i32 %bin_idx, ptr %bin_nodes, ptr %sub_info, ptr %mbvh_cnt_p, ptr %tri8_cnt_p, ptr %tri8_tri_cnt_p, ptr %hc_cnt_p, ptr %alpha_cnt_p, ptr %alpha_tri_cnt_p, ptr %blp_cnt_p) nounwind {
entry:
  %c_bin = alloca [8 x i32], align 4

  %my_id = load i32, ptr %mbvh_cnt_p, align 4
  %my_next = add i32 %my_id, 1
  store i32 %my_next, ptr %mbvh_cnt_p, align 4

  %n_c = call i32 @mbvh8_select_children(i32 %bin_idx, ptr %bin_nodes, ptr %sub_info, ptr %c_bin)
  br label %c_loop

c_loop:
  %fi = phi i32 [ 0, %entry ], [ %fi1, %c_next ]
  %fdone = icmp sge i32 %fi, %n_c
  br i1 %fdone, label %ret_void, label %c_slot

c_slot:
  %fi64 = sext i32 %fi to i64
  %fcbp = getelementptr [8 x i32], ptr %c_bin, i64 0, i64 %fi64
  %fcb = load i32, ptr %fcbp, align 4
  %fcb64 = sext i32 %fcb to i64
  %fnode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %fcb64
  %fnp_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 2
  %fnp = call i32 @leaf_count(ptr %fnp_p)
  %fsip = getelementptr i32, ptr %sub_info, i64 %fcb64
  %fsi = load i32, ptr %fsip, align 4
  %fat = and i32 %fsi, 1073741824
  %fac = and i32 %fsi, -2147483648
  %fha = and i32 %fsi, 536870912
  %fbc = and i32 %fsi, 134217728
  %fpc = and i32 %fsi, 134217727
  %f_all_tri = icmp ne i32 %fat, 0
  %f_all_cv = icmp ne i32 %fac, 0
  %f_has_alpha = icmp ne i32 %fha, 0
  %f_blp_coll = icmp ne i32 %fbc, 0
  %f_is_leaf = icmp sgt i32 %fnp, 0
  %f_le8 = icmp sle i32 %fpc, 8
  %f_leaf_or_le8 = or i1 %f_is_leaf, %f_le8
  %make_tri8 = and i1 %f_all_tri, %f_leaf_or_le8
  br i1 %make_tri8, label %c_tri8, label %c_chk_blp

c_tri8:
  %fpc_p7 = add i32 %fpc, 7
  %n_blks = lshr i32 %fpc_p7, 3
  br i1 %f_has_alpha, label %c_alpha, label %c_opaque

c_opaque:
  %tc_old = load i32, ptr %tri8_cnt_p, align 4
  %tc_new = add i32 %tc_old, %n_blks
  store i32 %tc_new, ptr %tri8_cnt_p, align 4
  %tt_old = load i32, ptr %tri8_tri_cnt_p, align 4
  %tt_new = add i32 %tt_old, %fpc
  store i32 %tt_new, ptr %tri8_tri_cnt_p, align 4
  br label %c_next

c_alpha:
  %ac_old = load i32, ptr %alpha_cnt_p, align 4
  %ac_new = add i32 %ac_old, %n_blks
  store i32 %ac_new, ptr %alpha_cnt_p, align 4
  %at_old = load i32, ptr %alpha_tri_cnt_p, align 4
  %at_new = add i32 %at_old, %fpc
  store i32 %at_new, ptr %alpha_tri_cnt_p, align 4
  br label %c_next

c_chk_blp:
  br i1 %f_blp_coll, label %c_blp, label %c_chk_leaf

c_blp:
  %bc_old = load i32, ptr %blp_cnt_p, align 4
  %bc_new = add i32 %bc_old, %fpc
  store i32 %bc_new, ptr %blp_cnt_p, align 4
  br label %c_next

c_chk_leaf:
  br i1 %f_is_leaf, label %c_chk_hc, label %c_int

c_chk_hc:
  br i1 %f_all_cv, label %c_hc, label %c_next

c_hc:
  %hc_old = load i32, ptr %hc_cnt_p, align 4
  %hc_new = add i32 %hc_old, %fnp
  store i32 %hc_new, ptr %hc_cnt_p, align 4
  br label %c_next

c_int:
  call void @mbvh8_count_rec(i32 %fcb, ptr %bin_nodes, ptr %sub_info, ptr %mbvh_cnt_p, ptr %tri8_cnt_p, ptr %tri8_tri_cnt_p, ptr %hc_cnt_p, ptr %alpha_cnt_p, ptr %alpha_tri_cnt_p, ptr %blp_cnt_p)
  br label %c_next

c_next:
  %fi1 = add i32 %fi, 1
  br label %c_loop

ret_void:
  ret void
}

; Keep the original binary boundary between adjacent patch leaves.
define internal i32 @combine_sub_info(i32 %lv, i32 %rv) nounwind alwaysinline memory(none) {
entry:
  %both = and i32 %lv, %rv
  %flags_all = and i32 %both, -805306368 ; bits 31 (all_curve), 30 (all_tri), 28 (all_blp) (AND)
  %either = or i32 %lv, %rv
  %flag_alpha = and i32 %either, 536870912 ; bit 29 (has_alpha) (OR)
  %lc = and i32 %lv, 134217727
  %rc = and i32 %rv, 134217727
  %sc0 = add i32 %lc, %rc
  %sc_cap = icmp sgt i32 %sc0, 134217727
  %sc = select i1 %sc_cap, i32 134217727, i32 %sc0
  %f0 = or i32 %flags_all, %flag_alpha
  %res = or i32 %f0, %sc
  ret i32 %res
}

; Bottom-up sub_info pass over contiguous DFS subtree range [start, end)
; Encodes: bit 31 = all_curve (AND), bit 30 = all_tri (AND, includes alpha!),
;          bit 29 = has_alpha (OR, when has_tex != 0), bit 28 = all_blp (AND),
;          bit 27 = blp_collapse (a single pure-BLP leaf),
;          bits 0..26 = prim_count (clamped to 134217727)
define internal void @sub_info_range(i32 %start, i32 %end, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %shapes, i32 %has_tex) nounwind {
entry:
  %ht_b = icmp ne i32 %has_tex, 0
  %has_sh = icmp ne ptr %shapes, null
  %i_init = sub i32 %end, 1
  br label %sub_loop

sub_loop:
  %i = phi i32 [ %i_init, %entry ], [ %i_prev, %sub_next ]
  %sdone = icmp slt i32 %i, %start
  br i1 %sdone, label %done, label %sub_step

sub_step:
  %i64 = sext i32 %i to i64
  %bnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %i64
  %np_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %is_leaf = icmp sgt i32 %np, 0
  br i1 %is_leaf, label %sub_leaf, label %sub_int

sub_leaf:
  %fp_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %fp = load i32, ptr %fp_p, align 4
  %ep = add i32 %fp, %np
  br label %chk_loop

chk_loop:
  %pi = phi i32 [ %fp, %sub_leaf ], [ %pi1, %chk_next ]
  %at = phi i32 [ 1073741824, %sub_leaf ], [ %at1, %chk_next ]
  %ac = phi i32 [ -2147483648, %sub_leaf ], [ %ac1, %chk_next ]
  %ab = phi i32 [ 268435456, %sub_leaf ], [ %ab1, %chk_next ]
  %ha = phi i32 [ 0, %sub_leaf ], [ %ha1, %chk_next ]
  %pdone = icmp sge i32 %pi, %ep
  br i1 %pdone, label %sub_leaf_done, label %chk_step

chk_step:
  %pi64 = sext i32 %pi to i64
  %prp = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %mid = load i32, ptr %prp, align 4
  %is_t = icmp sge i32 %mid, 0
  br i1 %is_t, label %chk_tri_alpha, label %chk_non_tri

chk_tri_alpha:
  %mid64 = sext i32 %mid to i64
  %mp_a = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %f8_p = getelementptr %struct.PbrtTriMesh, ptr %mp_a, i64 0, i32 8
  %f8_v = load i32, ptr %f8_p, align 4
  %abits = lshr i32 %f8_v, 1
  %has_a0 = icmp ne i32 %abits, 0
  %has_a = and i1 %has_a0, %ht_b
  %ha_bit = select i1 %has_a, i32 536870912, i32 0
  %ha_t = or i32 %ha, %ha_bit
  br label %chk_next

chk_non_tri:
  %is_sh = icmp eq i32 %mid, -1
  %chk_blp0 = and i1 %is_sh, %has_sh
  br i1 %chk_blp0, label %chk_blp_sh, label %chk_cv_other

chk_blp_sh:
  %tid_p = getelementptr %struct.BVHPrimRef, ptr %prp, i64 0, i32 1
  %sid = load i32, ptr %tid_p, align 4
  %sid64 = sext i32 %sid to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %sid64
  %skp = getelementptr %struct.PbrtShape, ptr %shp, i64 0, i32 0
  %sep = getelementptr %struct.PbrtShape, ptr %shp, i64 0, i32 8
  %sk = load i32, ptr %skp, align 4
  %sex = load ptr, ptr %sep, align 8
  %is_k3 = icmp eq i32 %sk, 3
  %has_ex = icmp ne ptr %sex, null
  %is_blp = and i1 %is_k3, %has_ex
  %ab_sh = select i1 %is_blp, i32 %ab, i32 0
  br label %chk_next

chk_cv_other:
  %is_cv = icmp eq i32 %mid, -2
  %ac_nt = select i1 %is_cv, i32 %ac, i32 0
  br label %chk_next

chk_next:
  %at1 = phi i32 [ %at, %chk_tri_alpha ], [ 0, %chk_blp_sh ], [ 0, %chk_cv_other ]
  %ac1 = phi i32 [ 0, %chk_tri_alpha ], [ 0, %chk_blp_sh ], [ %ac_nt, %chk_cv_other ]
  %ab1 = phi i32 [ 0, %chk_tri_alpha ], [ %ab_sh, %chk_blp_sh ], [ 0, %chk_cv_other ]
  %ha1 = phi i32 [ %ha_t, %chk_tri_alpha ], [ %ha, %chk_blp_sh ], [ %ha, %chk_cv_other ]
  %pi1 = add i32 %pi, 1
  br label %chk_loop

sub_leaf_done:
  %np_ok_blp = icmp sle i32 %np, 8191
  %ab_fin = select i1 %np_ok_blp, i32 %ab, i32 0
  %is_blp_l = icmp ne i32 %ab_fin, 0
  %blp_coll_l = select i1 %is_blp_l, i32 134217728, i32 0
  %l0 = or i32 %at, %ac
  %l1 = or i32 %l0, %ab_fin
  %l2 = or i32 %l1, %blp_coll_l
  %l3 = or i32 %l2, %ha
  %ordinary = or i32 %l3, %np
  %too_large = icmp ugt i32 %np, 134217727
  %linfo = select i1 %too_large, i32 134217727, i32 %ordinary
  br label %sub_next

sub_int:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %bnp, i64 0, i32 1
  %sec = load i32, ptr %sec_p, align 4
  %lidx = add i32 %i, 1
  %l64 = sext i32 %lidx to i64
  %r64 = sext i32 %sec to i64
  %lp = getelementptr i32, ptr %sub_info, i64 %l64
  %rp = getelementptr i32, ptr %sub_info, i64 %r64
  %lv = load i32, ptr %lp, align 4
  %rv = load i32, ptr %rp, align 4
  %iinfo = call i32 @combine_sub_info(i32 %lv, i32 %rv)
  br label %sub_next

sub_next:
  %val = phi i32 [ %linfo, %sub_leaf_done ], [ %iinfo, %sub_int ]
  %dstp = getelementptr i32, ptr %sub_info, i64 %i64
  store i32 %val, ptr %dstp, align 4
  %i_prev = sub i32 %i, 1
  br label %sub_loop

done:
  ret void
}

define internal void @sub_info_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.SubInfoCtx, ptr %ctx, i64 0, i32 6
  %bin_nodes = load ptr, ptr %c0, align 8
  %sub_info = load ptr, ptr %c1, align 8
  %prims = load ptr, ptr %c2, align 8
  %meshes = load ptr, ptr %c3, align 8
  %tasks = load ptr, ptr %c4, align 8
  %has_tex = load i32, ptr %c5, align 4
  %shapes = load ptr, ptr %c6, align 8
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %k = phi i64 [ %lo, %entry ], [ %k1, %loop ]
  %tp = getelementptr %struct.SubInfoTask, ptr %tasks, i64 %k
  %sp = getelementptr %struct.SubInfoTask, ptr %tp, i64 0, i32 0
  %ep = getelementptr %struct.SubInfoTask, ptr %tp, i64 0, i32 1
  %s = load i32, ptr %sp, align 4
  %e = load i32, ptr %ep, align 4
  call void @sub_info_range(i32 %s, i32 %e, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %shapes, i32 %has_tex)
  %k1 = add i64 %k, 1
  %more = icmp slt i64 %k1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

define internal void @mbvh8_count_task_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %cm = alloca i32, align 4
  %ct = alloca i32, align 4
  %ctt = alloca i32, align 4
  %ch = alloca i32, align 4
  %ca = alloca i32, align 4
  %cat = alloca i32, align 4
  %cb = alloca i32, align 4
  %c0 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr %struct.MBVH8CountCtx, ptr %ctx, i64 0, i32 9
  %bin_nodes = load ptr, ptr %c0, align 8
  %sub_info = load ptr, ptr %c1, align 8
  %ftasks = load ptr, ptr %c2, align 8
  %cnt_m = load ptr, ptr %c3, align 8
  %cnt_t8 = load ptr, ptr %c4, align 8
  %cnt_t8t = load ptr, ptr %c5, align 8
  %cnt_hc = load ptr, ptr %c6, align 8
  %cnt_a = load ptr, ptr %c7, align 8
  %cnt_at = load ptr, ptr %c8, align 8
  %cnt_blp = load ptr, ptr %c9, align 8
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %f = phi i64 [ %lo, %entry ], [ %f1, %store_res ]
  %fp = getelementptr %struct.MBVH8Frontier, ptr %ftasks, i64 %f, i32 2
  %fcb = load i32, ptr %fp, align 4
  %fcb64 = sext i32 %fcb to i64
  %fnode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %fcb64
  %fnp_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 2
  %fnp = call i32 @leaf_count(ptr %fnp_p)
  %fsip = getelementptr i32, ptr %sub_info, i64 %fcb64
  %fsi = load i32, ptr %fsip, align 4
  %fat = and i32 %fsi, 1073741824
  %fac = and i32 %fsi, -2147483648
  %fha = and i32 %fsi, 536870912
  %fbc = and i32 %fsi, 134217728
  %fpc = and i32 %fsi, 134217727
  %f_all_tri = icmp ne i32 %fat, 0
  %f_all_cv = icmp ne i32 %fac, 0
  %f_has_alpha = icmp ne i32 %fha, 0
  %f_blp_coll = icmp ne i32 %fbc, 0
  %f_is_leaf = icmp sgt i32 %fnp, 0
  %f_le8 = icmp sle i32 %fpc, 8
  %f_lor = or i1 %f_is_leaf, %f_le8
  %make_tri8 = and i1 %f_all_tri, %f_lor
  br i1 %make_tri8, label %f_tri8, label %f_chk_blp

f_tri8:
  %fpc7 = add i32 %fpc, 7
  %nb = lshr i32 %fpc7, 3
  %nt_t8 = select i1 %f_has_alpha, i32 0, i32 %nb
  %ntt_t8 = select i1 %f_has_alpha, i32 0, i32 %fpc
  %na_t8 = select i1 %f_has_alpha, i32 %nb, i32 0
  %nat_t8 = select i1 %f_has_alpha, i32 %fpc, i32 0
  br label %store_res

f_chk_blp:
  br i1 %f_blp_coll, label %f_blp, label %f_chk_leaf

f_blp:
  br label %store_res

f_chk_leaf:
  br i1 %f_is_leaf, label %f_leaf, label %f_int

f_leaf:
  %nhc_l = select i1 %f_all_cv, i32 %fnp, i32 0
  br label %store_res

f_int:
  store i32 0, ptr %cm, align 4
  store i32 0, ptr %ct, align 4
  store i32 0, ptr %ctt, align 4
  store i32 0, ptr %ch, align 4
  store i32 0, ptr %ca, align 4
  store i32 0, ptr %cat, align 4
  store i32 0, ptr %cb, align 4
  call void @mbvh8_count_rec(i32 %fcb, ptr %bin_nodes, ptr %sub_info, ptr %cm, ptr %ct, ptr %ctt, ptr %ch, ptr %ca, ptr %cat, ptr %cb)
  %rm_i = load i32, ptr %cm, align 4
  %rt_i = load i32, ptr %ct, align 4
  %rtt_i = load i32, ptr %ctt, align 4
  %rh_i = load i32, ptr %ch, align 4
  %ra_i = load i32, ptr %ca, align 4
  %rat_i = load i32, ptr %cat, align 4
  %rb_i = load i32, ptr %cb, align 4
  br label %store_res

store_res:
  %om = phi i32 [ 0, %f_tri8 ], [ 0, %f_blp ], [ 0, %f_leaf ], [ %rm_i, %f_int ]
  %ot = phi i32 [ %nt_t8, %f_tri8 ], [ 0, %f_blp ], [ 0, %f_leaf ], [ %rt_i, %f_int ]
  %ott = phi i32 [ %ntt_t8, %f_tri8 ], [ 0, %f_blp ], [ 0, %f_leaf ], [ %rtt_i, %f_int ]
  %oh = phi i32 [ 0, %f_tri8 ], [ 0, %f_blp ], [ %nhc_l, %f_leaf ], [ %rh_i, %f_int ]
  %oa = phi i32 [ %na_t8, %f_tri8 ], [ 0, %f_blp ], [ 0, %f_leaf ], [ %ra_i, %f_int ]
  %oat = phi i32 [ %nat_t8, %f_tri8 ], [ 0, %f_blp ], [ 0, %f_leaf ], [ %rat_i, %f_int ]
  %ob = phi i32 [ 0, %f_tri8 ], [ %fpc, %f_blp ], [ 0, %f_leaf ], [ %rb_i, %f_int ]
  %mp = getelementptr i32, ptr %cnt_m, i64 %f
  %tp = getelementptr i32, ptr %cnt_t8, i64 %f
  %ttp = getelementptr i32, ptr %cnt_t8t, i64 %f
  %hp = getelementptr i32, ptr %cnt_hc, i64 %f
  %ap = getelementptr i32, ptr %cnt_a, i64 %f
  %atp = getelementptr i32, ptr %cnt_at, i64 %f
  %bp = getelementptr i32, ptr %cnt_blp, i64 %f
  store i32 %om, ptr %mp, align 4
  store i32 %ot, ptr %tp, align 4
  store i32 %ott, ptr %ttp, align 4
  store i32 %oh, ptr %hp, align 4
  store i32 %oa, ptr %ap, align 4
  store i32 %oat, ptr %atp, align 4
  store i32 %ob, ptr %bp, align 4
  %f1 = add i64 %f, 1
  %more = icmp slt i64 %f1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

define internal void @mbvh8_collapse_task_worker(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %cur_m = alloca i32, align 4
  %cur_t = alloca i32, align 4
  %cur_tt = alloca i32, align 4
  %cur_h = alloca i32, align 4
  %cur_a = alloca i32, align 4
  %cur_at = alloca i32, align 4
  %cur_b = alloca i32, align 4
  %first_b = alloca i32, align 4
  %first_h = alloca i32, align 4
  %first_blp = alloca i32, align 4

  %c0 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 11
  %c12 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 12
  %c13 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 13
  %c14 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 14
  %c15 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 15
  %c16 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 16
  %c17 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 17
  %c18 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 18
  %c19 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 19
  %c20 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 20
  %c21 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 21
  %c22 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 22
  %c23 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 23
  %c24 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 24
  %c25 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 25
  %c26 = getelementptr %struct.MBVH8CollapseCtx, ptr %ctx, i64 0, i32 26
  %bin_nodes = load ptr, ptr %c0, align 8
  %sub_info = load ptr, ptr %c1, align 8
  %prims = load ptr, ptr %c2, align 8
  %meshes = load ptr, ptr %c3, align 8
  %curves = load ptr, ptr %c4, align 8
  %fin_mbvh = load ptr, ptr %c5, align 8
  %fin_tri_verts = load ptr, ptr %c6, align 8
  %fin_tri_base = load ptr, ptr %c7, align 8
  %fin_tri_prims = load ptr, ptr %c8, align 8
  %fin_hc = load ptr, ptr %c9, align 8
  %ftasks = load ptr, ptr %c10, align 8
  %base_m = load ptr, ptr %c11, align 8
  %base_t8 = load ptr, ptr %c12, align 8
  %base_t8t = load ptr, ptr %c13, align 8
  %base_hc = load ptr, ptr %c14, align 8
  %res_idx = load ptr, ptr %c15, align 8
  %res_meta = load ptr, ptr %c16, align 8
  %fin_alpha_verts = load ptr, ptr %c17, align 8
  %fin_alpha_base = load ptr, ptr %c18, align 8
  %fin_alpha_lanes = load ptr, ptr %c19, align 8
  %base_a = load ptr, ptr %c20, align 8
  %base_at = load ptr, ptr %c21, align 8
  %ft_order = load ptr, ptr %c22, align 8
  %shapes = load ptr, ptr %c23, align 8
  %has_tex = load i32, ptr %c24, align 4
  %fin_blp = load ptr, ptr %c25, align 8
  %base_blp = load ptr, ptr %c26, align 8
  %has_hc_buf = icmp ne ptr %fin_hc, null
  %has_blp_buf = icmp ne ptr %fin_blp, null
  %empty = icmp sge i64 %lo, %hi
  br i1 %empty, label %done, label %loop

loop:
  %idx = phi i64 [ %lo, %entry ], [ %idx1, %store_res ]
  %fop = getelementptr i32, ptr %ft_order, i64 %idx
  %f32 = load i32, ptr %fop, align 4
  %f = sext i32 %f32 to i64
  %fp = getelementptr %struct.MBVH8Frontier, ptr %ftasks, i64 %f, i32 2
  %fcb = load i32, ptr %fp, align 4
  %bm_p = getelementptr i32, ptr %base_m, i64 %f
  %bt_p = getelementptr i32, ptr %base_t8, i64 %f
  %btt_p = getelementptr i32, ptr %base_t8t, i64 %f
  %bh_p = getelementptr i32, ptr %base_hc, i64 %f
  %ba_p = getelementptr i32, ptr %base_a, i64 %f
  %bat_p = getelementptr i32, ptr %base_at, i64 %f
  %bb_p = getelementptr i32, ptr %base_blp, i64 %f
  %bm = load i32, ptr %bm_p, align 4
  %bt = load i32, ptr %bt_p, align 4
  %btt = load i32, ptr %btt_p, align 4
  %bh = load i32, ptr %bh_p, align 4
  %ba = load i32, ptr %ba_p, align 4
  %bat = load i32, ptr %bat_p, align 4
  %bb = load i32, ptr %bb_p, align 4
  store i32 %bm, ptr %cur_m, align 4
  store i32 %bt, ptr %cur_t, align 4
  store i32 %btt, ptr %cur_tt, align 4
  store i32 %bh, ptr %cur_h, align 4
  store i32 %ba, ptr %cur_a, align 4
  store i32 %bat, ptr %cur_at, align 4
  store i32 %bb, ptr %cur_b, align 4

  %fcb64 = sext i32 %fcb to i64
  %fnode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %fcb64
  %fnp_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 2
  %fnp = call i32 @leaf_count(ptr %fnp_p)
  %fsip = getelementptr i32, ptr %sub_info, i64 %fcb64
  %fsi = load i32, ptr %fsip, align 4
  %fat = and i32 %fsi, 1073741824
  %fac = and i32 %fsi, -2147483648
  %fha = and i32 %fsi, 536870912
  %fbc = and i32 %fsi, 134217728
  %fpc = and i32 %fsi, 134217727
  %f_all_tri = icmp ne i32 %fat, 0
  %f_all_cv = icmp ne i32 %fac, 0
  %f_has_alpha = icmp ne i32 %fha, 0
  %f_blp_coll = icmp ne i32 %fbc, 0
  %f_is_leaf = icmp sgt i32 %fnp, 0
  %f_le8 = icmp sle i32 %fpc, 8
  %f_lor = or i1 %f_is_leaf, %f_le8
  %make_tri8 = and i1 %f_all_tri, %f_lor
  br i1 %make_tri8, label %w_tri8_disp, label %w_chk_blp

w_tri8_disp:
  br i1 %f_has_alpha, label %w_tri8_alpha, label %w_tri8_opaque

w_tri8_opaque:
  %n_tris_o = call i32 @pack_subtree_tris(i32 %fcb, i1 false, ptr %bin_nodes, ptr %prims, ptr %meshes, ptr %fin_tri_verts, ptr %fin_tri_base, ptr %fin_tri_prims, ptr %cur_t, ptr %cur_tt, ptr %first_b)
  %fb_o = load i32, ptr %first_b, align 4
  %tmeta_o = add i32 1, %n_tris_o
  br label %store_res

w_tri8_alpha:
  %n_tris_a = call i32 @pack_subtree_tris(i32 %fcb, i1 true, ptr %bin_nodes, ptr %prims, ptr %meshes, ptr %fin_alpha_verts, ptr %fin_alpha_base, ptr %fin_alpha_lanes, ptr %cur_a, ptr %cur_at, ptr %first_b)
  %fb_a = load i32, ptr %first_b, align 4
  %tmeta_a = add i32 16383, %n_tris_a
  br label %store_res

w_chk_blp:
  %make_blp = and i1 %f_blp_coll, %has_blp_buf
  br i1 %make_blp, label %w_blp, label %w_chk_leaf

w_blp:
  %nblp = call i32 @pack_subtree_blps(i32 %fcb, ptr %bin_nodes, ptr %prims, ptr %shapes, i32 %has_tex, ptr %fin_blp, ptr %cur_b, ptr %first_blp)
  %fblp_i = load i32, ptr %first_blp, align 4
  br label %store_res

w_chk_leaf:
  br i1 %f_is_leaf, label %w_chk_hc, label %w_int

w_chk_hc:
  %make_hc = and i1 %f_all_cv, %has_hc_buf
  br i1 %make_hc, label %w_hc, label %w_gen

w_hc:
  %nhc = call i32 @pack_leaf_curves(i32 %fcb, ptr %bin_nodes, ptr %prims, ptr %curves, ptr %fin_hc, ptr %cur_h, ptr %first_h)
  %fh_i = load i32, ptr %first_h, align 4
  br label %store_res

w_gen:
  %fg_off_p = getelementptr %struct.LinearBVHNode, ptr %fnode, i64 0, i32 1
  %fg_off = load i32, ptr %fg_off_p, align 4
  br label %store_res

w_int:
  %cid = call i32 @mbvh8_collapse_rec(i32 %fcb, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %curves, ptr %shapes, i32 %has_tex, ptr %fin_mbvh, ptr %cur_m, ptr %fin_tri_verts, ptr %fin_tri_base, ptr %fin_tri_prims, ptr %cur_t, ptr %cur_tt, ptr %fin_alpha_verts, ptr %fin_alpha_base, ptr %fin_alpha_lanes, ptr %cur_a, ptr %cur_at, ptr %fin_hc, ptr %cur_h, ptr %fin_blp, ptr %cur_b)
  br label %store_res

store_res:
  %slot_id = phi i32 [ %fb_o, %w_tri8_opaque ], [ %fb_a, %w_tri8_alpha ], [ %fblp_i, %w_blp ], [ %fh_i, %w_hc ], [ %fg_off, %w_gen ], [ %cid, %w_int ]
  %slot_tag = phi i32 [ %tmeta_o, %w_tri8_opaque ], [ %tmeta_a, %w_tri8_alpha ], [ 40960, %w_blp ], [ 49152, %w_hc ], [ 32768, %w_gen ], [ 1, %w_int ]
  %marked = call %struct.LeafRange @mark_record(ptr %fnode, i32 %fcb, i32 %slot_id, i32 %slot_tag, i32 %fnp, i1 %f_all_tri, i1 %f_has_alpha)
  %ri = extractvalue %struct.LeafRange %marked, 0
  %rm = extractvalue %struct.LeafRange %marked, 1
  %rip = getelementptr i32, ptr %res_idx, i64 %f
  %rmp = getelementptr i32, ptr %res_meta, i64 %f
  store i32 %ri, ptr %rip, align 4
  store i32 %rm, ptr %rmp, align 4
  %idx1 = add i64 %idx, 1
  %more = icmp slt i64 %idx1, %hi
  br i1 %more, label %loop, label %done

done:
  ret void
}

; Upgrade binary SAH PbrtBVH in-place to 128B CWBVH8Pack (sets n_nodes = -n_mbvh8)
; Parallelizes sub_info (256 tasks), count_rec, and collapse_rec + Tri8Verts/AlphaLane/HotCurve/HotBLP packing (up to 2048 frontiers) for nc >= 16384!
define internal void @mbvh8_upgrade(ptr %bvh, ptr %instances, i32 %n_instances, ptr %textures, i64 %n_mesh_tris) nounwind {
entry:
  %raw_m_fin = alloca ptr, align 8
  %raw_t_fin = alloca ptr, align 8
  %raw_h_fin = alloca ptr, align 8
  %raw_a_fin = alloca ptr, align 8
  %raw_b_fin = alloca ptr, align 8
  %mbvh_cnt = alloca i32, align 4
  %tri8_cnt = alloca i32, align 4
  %tri8_tri_cnt = alloca i32, align 4
  %hc_cnt = alloca i32, align 4
  %alpha_cnt = alloca i32, align 4
  %alpha_tri_cnt = alloca i32, align 4
  %blp_cnt = alloca i32, align 4

  ; Compact stack scratch for parallel sub_info (256 intervals = 3 KiB) & small context structs
  %si_tasks = alloca [256 x %struct.SubInfoTask], align 4
  %top_roots = alloca [256 x i32], align 4
  %si_top_int = alloca [256 x i32], align 4
  %si_ctx = alloca %struct.SubInfoCtx, align 8
  %c_ctx = alloca %struct.MBVH8CountCtx, align 8
  %w_ctx = alloca %struct.MBVH8CollapseCtx, align 8

  %f0 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %bin_nodes = load ptr, ptr %f0, align 8
  %nc = load i32, ptr %f1, align 4
  %prims = load ptr, ptr %f2, align 8
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %has_tex_b = icmp ne ptr %textures, null
  %has_tex = zext i1 %has_tex_b to i32

  %skip0 = icmp eq ptr %bin_nodes, null
  %skip1 = icmp sle i32 %nc, 0
  %skip = or i1 %skip0, %skip1
  br i1 %skip, label %done, label %alloc_sub

alloc_sub:
  %nc64 = sext i32 %nc to i64
  %sub_bytes = shl i64 %nc64, 2
  %sub_info = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sub_bytes)
  %sub_null = icmp eq ptr %sub_info, null
  br i1 %sub_null, label %done, label %sub_choose

sub_choose:
  %n_threads = call i32 @lml_parallel_num_threads()
  %big_nc = icmp sge i32 %nc, 16384
  %has_mt = icmp sgt i32 %n_threads, 1
  %use_par = and i1 %big_nc, %has_mt
  br i1 %use_par, label %sub_par_init, label %sub_ser

sub_ser:
  call void @sub_info_range(i32 0, i32 %nc, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %shapes, i32 %has_tex)
  br label %choose_collapse

; --- Parallel bottom-up sub_info across up to 256 largest binary subtrees ---
sub_par_init:
  %st0_s = getelementptr [256 x %struct.SubInfoTask], ptr %si_tasks, i64 0, i64 0, i32 0
  %st0_e = getelementptr [256 x %struct.SubInfoTask], ptr %si_tasks, i64 0, i64 0, i32 1
  store i32 0, ptr %st0_s, align 4
  store i32 %nc, ptr %st0_e, align 4
  br label %si_exp_loop

si_exp_loop:
  %n_st = phi i32 [ 1, %sub_par_init ], [ %n_st1, %si_do_split ]
  %n_ti = phi i32 [ 0, %sub_par_init ], [ %n_ti1, %si_do_split ]
  %si_can = icmp slt i32 %n_st, 256
  br i1 %si_can, label %si_find_max, label %si_launch

si_find_max:
  br label %si_scan

si_scan:
  %sk = phi i32 [ 0, %si_find_max ], [ %sk1, %si_scan_next ]
  %bsk = phi i32 [ -1, %si_find_max ], [ %bsk_n, %si_scan_next ]
  %bsz = phi i32 [ 512, %si_find_max ], [ %bsz_n, %si_scan_next ]
  %sk_done = icmp sge i32 %sk, %n_st
  br i1 %sk_done, label %si_chk_best, label %si_scan_step

si_scan_step:
  %sk64 = sext i32 %sk to i64
  %stp = getelementptr [256 x %struct.SubInfoTask], ptr %si_tasks, i64 0, i64 %sk64
  %ss_p = getelementptr %struct.SubInfoTask, ptr %stp, i64 0, i32 0
  %se_p = getelementptr %struct.SubInfoTask, ptr %stp, i64 0, i32 1
  %ss = load i32, ptr %ss_p, align 4
  %se = load i32, ptr %se_p, align 4
  %sz = sub i32 %se, %ss
  %ss64 = sext i32 %ss to i64
  %snp_p = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %ss64, i32 2
  %snp16 = load i16, ptr %snp_p, align 2
  %s_int = icmp eq i16 %snp16, 0
  %s_big = icmp sgt i32 %sz, %bsz
  %s_ok = and i1 %s_int, %s_big
  %bsk_u = select i1 %s_ok, i32 %sk, i32 %bsk
  %bsz_u = select i1 %s_ok, i32 %sz, i32 %bsz
  br label %si_scan_next

si_scan_next:
  %bsk_n = phi i32 [ %bsk_u, %si_scan_step ]
  %bsz_n = phi i32 [ %bsz_u, %si_scan_step ]
  %sk1 = add i32 %sk, 1
  br label %si_scan

si_chk_best:
  %got_sk = icmp sge i32 %bsk, 0
  br i1 %got_sk, label %si_do_split, label %si_launch

si_do_split:
  %bsk64 = sext i32 %bsk to i64
  %btp = getelementptr [256 x %struct.SubInfoTask], ptr %si_tasks, i64 0, i64 %bsk64
  %bs_p = getelementptr %struct.SubInfoTask, ptr %btp, i64 0, i32 0
  %be_p = getelementptr %struct.SubInfoTask, ptr %btp, i64 0, i32 1
  %bs_v = load i32, ptr %bs_p, align 4
  %be_v = load i32, ptr %be_p, align 4
  %bs_v64 = sext i32 %bs_v to i64
  %bsec_p = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %bs_v64, i32 1
  %bsec = load i32, ptr %bsec_p, align 4
  %bleft = add i32 %bs_v, 1
  ; Record parent interior node bs_v (parent always recorded before children!)
  %nti64 = sext i32 %n_ti to i64
  %tip = getelementptr [256 x i32], ptr %si_top_int, i64 0, i64 %nti64
  store i32 %bs_v, ptr %tip, align 4
  %n_ti1 = add i32 %n_ti, 1
  ; Replace slot bsk with left child [bleft, bsec), append right child [bsec, be_v)
  store i32 %bleft, ptr %bs_p, align 4
  store i32 %bsec, ptr %be_p, align 4
  %nst64 = sext i32 %n_st to i64
  %atp = getelementptr [256 x %struct.SubInfoTask], ptr %si_tasks, i64 0, i64 %nst64
  %as_p = getelementptr %struct.SubInfoTask, ptr %atp, i64 0, i32 0
  %ae_p = getelementptr %struct.SubInfoTask, ptr %atp, i64 0, i32 1
  store i32 %bsec, ptr %as_p, align 4
  store i32 %be_v, ptr %ae_p, align 4
  %n_st1 = add i32 %n_st, 1
  br label %si_exp_loop

si_launch:
  %sic0 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 0
  %sic1 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 1
  %sic2 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 2
  %sic3 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 3
  %sic4 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 4
  %sic5 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 5
  %sic6 = getelementptr %struct.SubInfoCtx, ptr %si_ctx, i64 0, i32 6
  store ptr %bin_nodes, ptr %sic0, align 8
  store ptr %sub_info, ptr %sic1, align 8
  store ptr %prims, ptr %sic2, align 8
  store ptr %meshes, ptr %sic3, align 8
  store ptr %si_tasks, ptr %sic4, align 8
  store i32 %has_tex, ptr %sic5, align 4
  store ptr %shapes, ptr %sic6, align 8
  %nst_l64 = sext i32 %n_st to i64
  call void @lml_parallel_for(i64 0, i64 %nst_l64, i64 1, ptr @sub_info_worker, ptr %si_ctx)
  ; Combine the <= 255 top interior binary nodes in strict reverse split order (children before parents!)
  %ti_init = sub i32 %n_ti, 1
  br label %si_top_loop

si_top_loop:
  %tii = phi i32 [ %ti_init, %si_launch ], [ %tii_prev, %si_top_step ]
  %ti_done = icmp slt i32 %tii, 0
  br i1 %ti_done, label %choose_collapse, label %si_top_step

si_top_step:
  %tii64 = sext i32 %tii to i64
  %tidx_p = getelementptr [256 x i32], ptr %si_top_int, i64 0, i64 %tii64
  %tidx = load i32, ptr %tidx_p, align 4
  %tidx64 = sext i32 %tidx to i64
  %tbnp = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %tidx64
  %tsec_p = getelementptr %struct.LinearBVHNode, ptr %tbnp, i64 0, i32 1
  %tsec = load i32, ptr %tsec_p, align 4
  %tlidx = add i32 %tidx, 1
  %tl64 = sext i32 %tlidx to i64
  %tr64 = sext i32 %tsec to i64
  %tlp = getelementptr i32, ptr %sub_info, i64 %tl64
  %trp = getelementptr i32, ptr %sub_info, i64 %tr64
  %tlv = load i32, ptr %tlp, align 4
  %trv = load i32, ptr %trp, align 4
  %tinfo = call i32 @combine_sub_info(i32 %tlv, i32 %trv)
  %tdstp = getelementptr i32, ptr %sub_info, i64 %tidx64
  store i32 %tinfo, ptr %tdstp, align 4
  %tii_prev = sub i32 %tii, 1
  br label %si_top_loop

choose_collapse:
  br i1 %use_par, label %alloc_par_scr, label %ser_count

alloc_par_scr:
  %scr_szp = getelementptr %struct.MBVH8ParScratch, ptr null, i64 1
  %scr_sz = ptrtoint ptr %scr_szp to i64
  %scr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %scr_sz)
  %scr_null = icmp eq ptr %scr, null
  br i1 %scr_null, label %ser_count, label %par_m_init

; --- Serial MBVH8 count & collapse path (zero dispatch overhead for small BVHs) ---
ser_count:
  store i32 0, ptr %mbvh_cnt, align 4
  store i32 0, ptr %tri8_cnt, align 4
  store i32 0, ptr %tri8_tri_cnt, align 4
  store i32 0, ptr %hc_cnt, align 4
  store i32 0, ptr %alpha_cnt, align 4
  store i32 0, ptr %alpha_tri_cnt, align 4
  store i32 0, ptr %blp_cnt, align 4
  call void @mbvh8_count_rec(i32 0, ptr %bin_nodes, ptr %sub_info, ptr %mbvh_cnt, ptr %tri8_cnt, ptr %tri8_tri_cnt, ptr %hc_cnt, ptr %alpha_cnt, ptr %alpha_tri_cnt, ptr %blp_cnt)
  %n_mbvh_s = load i32, ptr %mbvh_cnt, align 4
  %n_tri8_s = load i32, ptr %tri8_cnt, align 4
  %n_tri8t_s = load i32, ptr %tri8_tri_cnt, align 4
  %n_hc_s = load i32, ptr %hc_cnt, align 4
  %n_a_s = load i32, ptr %alpha_cnt, align 4
  %n_at_s = load i32, ptr %alpha_tri_cnt, align 4
  %n_blp_s = load i32, ptr %blp_cnt, align 4
  br label %alloc_pack

; --- Parallel MBVH8 frontier collection (up to 256 top nodes / 2048 frontiers) + parallel count + prefix sum ---
par_m_init:
  %top_c_bin = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 0
  %top_n_c = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 1
  %top_child_top = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 2
  %ftasks = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 3
  %cnt_m = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 4
  %cnt_t8 = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 5
  %cnt_t8t = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 6
  %cnt_hc = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 7
  %cnt_a = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 8
  %cnt_at = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 9
  %base_m = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 10
  %base_t8 = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 11
  %base_t8t = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 12
  %base_hc = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 13
  %base_a = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 14
  %base_at = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 15
  %res_idx = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 16
  %res_meta = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 17
  %cnt_blp = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 20
  %base_blp = getelementptr %struct.MBVH8ParScratch, ptr %scr, i64 0, i32 21

  ; Scale top-node frontier count smoothly from 32 (medium BVH) up to 256 (~1793 frontiers on kroken!)
  %mtm_raw = ashr i32 %nc, 12
  %mtm_lo = icmp slt i32 %mtm_raw, 32
  %mtm_c0 = select i1 %mtm_lo, i32 32, i32 %mtm_raw
  %mtm_hi = icmp sgt i32 %mtm_c0, 256
  %max_top_m = select i1 %mtm_hi, i32 256, i32 %mtm_c0

  ; Init top MBVH8 node 0
  %tc0_ptr = getelementptr [256 x [8 x i32]], ptr %top_c_bin, i64 0, i64 0, i64 0
  store i32 0, ptr %top_roots, align 4
  %nc0_m = call i32 @mbvh8_select_children(i32 0, ptr %bin_nodes, ptr %sub_info, ptr %tc0_ptr)
  %tn0_p = getelementptr [256 x i32], ptr %top_n_c, i64 0, i64 0
  store i32 %nc0_m, ptr %tn0_p, align 4
  br label %init_ct0
init_ct0:
  %ic0 = phi i64 [ 0, %par_m_init ], [ %ic0_1, %init_ct0 ]
  %ct0p = getelementptr [256 x [8 x i32]], ptr %top_child_top, i64 0, i64 0, i64 %ic0
  store i32 -1, ptr %ct0p, align 4
  %ic0_1 = add i64 %ic0, 1
  %ic0_m = icmp slt i64 %ic0_1, 8
  br i1 %ic0_m, label %init_ct0, label %par_m_exp

par_m_exp:
  %n_top_m = phi i32 [ 1, %init_ct0 ], [ %n_top_m1, %init_ctn ]
  %m_can = icmp slt i32 %n_top_m, %max_top_m
  br i1 %m_can, label %pm_find_outer, label %pm_collect

pm_find_outer:
  br label %pm_ft_loop
pm_ft_loop:
  %pt = phi i32 [ 0, %pm_find_outer ], [ %pt1, %pm_ft_next ]
  %bt_m = phi i32 [ -1, %pm_find_outer ], [ %bt_m_o, %pm_ft_next ]
  %bs_m = phi i32 [ -1, %pm_find_outer ], [ %bs_m_o, %pm_ft_next ]
  %bp_m = phi i32 [ 256, %pm_find_outer ], [ %bp_m_o, %pm_ft_next ]
  %pt_done = icmp sge i32 %pt, %n_top_m
  br i1 %pt_done, label %pm_chk_best, label %pm_fs_init

pm_fs_init:
  %pt64 = sext i32 %pt to i64
  %ptnc_p = getelementptr [256 x i32], ptr %top_n_c, i64 0, i64 %pt64
  %ptnc = load i32, ptr %ptnc_p, align 4
  br label %pm_fs_loop

pm_fs_loop:
  %ps = phi i32 [ 0, %pm_fs_init ], [ %ps1, %pm_fs_next ]
  %bt_i = phi i32 [ %bt_m, %pm_fs_init ], [ %bt_i_n, %pm_fs_next ]
  %bs_i = phi i32 [ %bs_m, %pm_fs_init ], [ %bs_i_n, %pm_fs_next ]
  %bp_i = phi i32 [ %bp_m, %pm_fs_init ], [ %bp_i_n, %pm_fs_next ]
  %ps_done = icmp sge i32 %ps, %ptnc
  br i1 %ps_done, label %pm_ft_next, label %pm_fs_step

pm_fs_step:
  %ps64 = sext i32 %ps to i64
  %ct_p = getelementptr [256 x [8 x i32]], ptr %top_child_top, i64 0, i64 %pt64, i64 %ps64
  %ct_v = load i32, ptr %ct_p, align 4
  %unexp = icmp eq i32 %ct_v, -1
  br i1 %unexp, label %pm_fs_chk, label %pm_fs_next

pm_fs_chk:
  %cb_p = getelementptr [256 x [8 x i32]], ptr %top_c_bin, i64 0, i64 %pt64, i64 %ps64
  %cb_v = load i32, ptr %cb_p, align 4
  %cb64 = sext i32 %cb_v to i64
  %cnp16_p = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %cb64, i32 2
  %cnp16 = load i16, ptr %cnp16_p, align 2
  %cis_int = icmp eq i16 %cnp16, 0
  %csi_p = getelementptr i32, ptr %sub_info, i64 %cb64
  %csi_v = load i32, ptr %csi_p, align 4
  %cat_v = and i32 %csi_v, 1073741824
  %cbc_v = and i32 %csi_v, 134217728
  %cpc_v = and i32 %csi_v, 134217727
  %ctri = icmp ne i32 %cat_v, 0
  %cle8 = icmp sle i32 %cpc_v, 8
  %c_is_t8 = and i1 %ctri, %cle8
  %c_is_blp_c = icmp ne i32 %cbc_v, 0
  %c_is_coll = or i1 %c_is_t8, %c_is_blp_c
  %not_coll = xor i1 %c_is_coll, true
  %cand0 = and i1 %cis_int, %not_coll
  %c_big = icmp sgt i32 %cpc_v, %bp_i
  %cand = and i1 %cand0, %c_big
  %bt_u = select i1 %cand, i32 %pt, i32 %bt_i
  %bs_u = select i1 %cand, i32 %ps, i32 %bs_i
  %bp_u = select i1 %cand, i32 %cpc_v, i32 %bp_i
  br label %pm_fs_next

pm_fs_next:
  %bt_i_n = phi i32 [ %bt_i, %pm_fs_step ], [ %bt_u, %pm_fs_chk ]
  %bs_i_n = phi i32 [ %bs_i, %pm_fs_step ], [ %bs_u, %pm_fs_chk ]
  %bp_i_n = phi i32 [ %bp_i, %pm_fs_step ], [ %bp_u, %pm_fs_chk ]
  %ps1 = add i32 %ps, 1
  br label %pm_fs_loop

pm_ft_next:
  %bt_m_o = phi i32 [ %bt_i, %pm_fs_loop ]
  %bs_m_o = phi i32 [ %bs_i, %pm_fs_loop ]
  %bp_m_o = phi i32 [ %bp_i, %pm_fs_loop ]
  %pt1 = add i32 %pt, 1
  br label %pm_ft_loop

pm_chk_best:
  %got_pm = icmp sge i32 %bt_m, 0
  br i1 %got_pm, label %pm_do_exp, label %pm_collect

pm_do_exp:
  %btm64 = sext i32 %bt_m to i64
  %bsm64 = sext i32 %bs_m to i64
  %exp_cbp = getelementptr [256 x [8 x i32]], ptr %top_c_bin, i64 0, i64 %btm64, i64 %bsm64
  %exp_cb = load i32, ptr %exp_cbp, align 4
  %ntm64 = sext i32 %n_top_m to i64
  %new_cbin = getelementptr [256 x [8 x i32]], ptr %top_c_bin, i64 0, i64 %ntm64, i64 0
  %root_p = getelementptr [256 x i32], ptr %top_roots, i64 0, i64 %ntm64
  store i32 %exp_cb, ptr %root_p, align 4
  %new_nc = call i32 @mbvh8_select_children(i32 %exp_cb, ptr %bin_nodes, ptr %sub_info, ptr %new_cbin)
  %new_ncp = getelementptr [256 x i32], ptr %top_n_c, i64 0, i64 %ntm64
  store i32 %new_nc, ptr %new_ncp, align 4
  %par_ctp = getelementptr [256 x [8 x i32]], ptr %top_child_top, i64 0, i64 %btm64, i64 %bsm64
  store i32 %n_top_m, ptr %par_ctp, align 4
  %n_top_m1 = add i32 %n_top_m, 1
  br label %init_ctn

init_ctn:
  %icn = phi i64 [ 0, %pm_do_exp ], [ %icn1, %init_ctn ]
  %ctnp = getelementptr [256 x [8 x i32]], ptr %top_child_top, i64 0, i64 %ntm64, i64 %icn
  store i32 -1, ptr %ctnp, align 4
  %icn1 = add i64 %icn, 1
  %icn_m = icmp slt i64 %icn1, 8
  br i1 %icn_m, label %init_ctn, label %par_m_exp

pm_collect:
  br label %pmc_t_loop

pmc_t_loop:
  %ct_i = phi i32 [ 0, %pm_collect ], [ %ct_i1, %pmc_t_next ]
  %n_ft = phi i32 [ 0, %pm_collect ], [ %n_ft_o, %pmc_t_next ]
  %ct_done = icmp sge i32 %ct_i, %n_top_m
  br i1 %ct_done, label %par_count_run, label %pmc_s_init

pmc_s_init:
  %cti64 = sext i32 %ct_i to i64
  %ctnc_p = getelementptr [256 x i32], ptr %top_n_c, i64 0, i64 %cti64
  %ctnc = load i32, ptr %ctnc_p, align 4
  br label %pmc_s_loop

pmc_s_loop:
  %cs_i = phi i32 [ 0, %pmc_s_init ], [ %cs_i1, %pmc_s_next ]
  %nft_i = phi i32 [ %n_ft, %pmc_s_init ], [ %nft_n, %pmc_s_next ]
  %cs_done = icmp sge i32 %cs_i, %ctnc
  br i1 %cs_done, label %pmc_t_next, label %pmc_s_step

pmc_s_step:
  %csi64 = sext i32 %cs_i to i64
  %c_ctp = getelementptr [256 x [8 x i32]], ptr %top_child_top, i64 0, i64 %cti64, i64 %csi64
  %c_ctv = load i32, ptr %c_ctp, align 4
  %is_front = icmp eq i32 %c_ctv, -1
  br i1 %is_front, label %pmc_add, label %pmc_s_next

pmc_add:
  %c_cbp = getelementptr [256 x [8 x i32]], ptr %top_c_bin, i64 0, i64 %cti64, i64 %csi64
  %c_cbv = load i32, ptr %c_cbp, align 4
  %nft64 = sext i32 %nft_i to i64
  %ft_e = getelementptr [2048 x %struct.MBVH8Frontier], ptr %ftasks, i64 0, i64 %nft64
  %ft0 = getelementptr %struct.MBVH8Frontier, ptr %ft_e, i64 0, i32 0
  %ft1 = getelementptr %struct.MBVH8Frontier, ptr %ft_e, i64 0, i32 1
  %ft2 = getelementptr %struct.MBVH8Frontier, ptr %ft_e, i64 0, i32 2
  store i32 %ct_i, ptr %ft0, align 4
  store i32 %cs_i, ptr %ft1, align 4
  store i32 %c_cbv, ptr %ft2, align 4
  ; Encode frontier index f as (-2 - f) in top_child_top for O(1) lookup when emitting top nodes!
  %neg_f = sub i32 -2, %nft_i
  store i32 %neg_f, ptr %c_ctp, align 4
  %nft1 = add i32 %nft_i, 1
  br label %pmc_s_next

pmc_s_next:
  %nft_n = phi i32 [ %nft_i, %pmc_s_step ], [ %nft1, %pmc_add ]
  %cs_i1 = add i32 %cs_i, 1
  br label %pmc_s_loop

pmc_t_next:
  %n_ft_o = phi i32 [ %nft_i, %pmc_s_loop ]
  %ct_i1 = add i32 %ct_i, 1
  br label %pmc_t_loop

par_count_run:
  %cc0 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 0
  %cc1 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 1
  %cc2 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 2
  %cc3 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 3
  %cc4 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 4
  %cc5 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 5
  %cc6 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 6
  %cc7 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 7
  %cc8 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 8
  %cc9 = getelementptr %struct.MBVH8CountCtx, ptr %c_ctx, i64 0, i32 9
  store ptr %bin_nodes, ptr %cc0, align 8
  store ptr %sub_info, ptr %cc1, align 8
  store ptr %ftasks, ptr %cc2, align 8
  store ptr %cnt_m, ptr %cc3, align 8
  store ptr %cnt_t8, ptr %cc4, align 8
  store ptr %cnt_t8t, ptr %cc5, align 8
  store ptr %cnt_hc, ptr %cc6, align 8
  store ptr %cnt_a, ptr %cc7, align 8
  store ptr %cnt_at, ptr %cc8, align 8
  store ptr %cnt_blp, ptr %cc9, align 8
  %nft_tot64 = sext i32 %n_ft to i64
  call void @lml_parallel_for(i64 0, i64 %nft_tot64, i64 1, ptr @mbvh8_count_task_worker, ptr %c_ctx)

  ; Exact prefix sums over the <= 2048 frontier tasks (< 5 us!)
  br label %pfx_loop

pfx_loop:
  %pf = phi i32 [ 0, %par_count_run ], [ %pf1, %pfx_step ]
  %off_m = phi i32 [ %n_top_m, %par_count_run ], [ %off_m1, %pfx_step ]
  %off_t8 = phi i32 [ 0, %par_count_run ], [ %off_t8_1, %pfx_step ]
  %off_t8t = phi i32 [ 0, %par_count_run ], [ %off_t8t_1, %pfx_step ]
  %off_hc = phi i32 [ 0, %par_count_run ], [ %off_hc1, %pfx_step ]
  %off_a = phi i32 [ 0, %par_count_run ], [ %off_a1, %pfx_step ]
  %off_at = phi i32 [ 0, %par_count_run ], [ %off_at1, %pfx_step ]
  %off_blp = phi i32 [ 0, %par_count_run ], [ %off_blp1, %pfx_step ]
  %pf_done = icmp sge i32 %pf, %n_ft
  br i1 %pf_done, label %alloc_pack, label %pfx_step

pfx_step:
  %pf64 = sext i32 %pf to i64
  %bmp = getelementptr [2048 x i32], ptr %base_m, i64 0, i64 %pf64
  %btp_p = getelementptr [2048 x i32], ptr %base_t8, i64 0, i64 %pf64
  %bttp_p = getelementptr [2048 x i32], ptr %base_t8t, i64 0, i64 %pf64
  %bhp = getelementptr [2048 x i32], ptr %base_hc, i64 0, i64 %pf64
  %bap = getelementptr [2048 x i32], ptr %base_a, i64 0, i64 %pf64
  %batp_p = getelementptr [2048 x i32], ptr %base_at, i64 0, i64 %pf64
  %bblp_p = getelementptr [2048 x i32], ptr %base_blp, i64 0, i64 %pf64
  store i32 %off_m, ptr %bmp, align 4
  store i32 %off_t8, ptr %btp_p, align 4
  store i32 %off_t8t, ptr %bttp_p, align 4
  store i32 %off_hc, ptr %bhp, align 4
  store i32 %off_a, ptr %bap, align 4
  store i32 %off_at, ptr %batp_p, align 4
  store i32 %off_blp, ptr %bblp_p, align 4
  %cmp = getelementptr [2048 x i32], ptr %cnt_m, i64 0, i64 %pf64
  %ctp = getelementptr [2048 x i32], ptr %cnt_t8, i64 0, i64 %pf64
  %cttp = getelementptr [2048 x i32], ptr %cnt_t8t, i64 0, i64 %pf64
  %chp = getelementptr [2048 x i32], ptr %cnt_hc, i64 0, i64 %pf64
  %cap = getelementptr [2048 x i32], ptr %cnt_a, i64 0, i64 %pf64
  %catp = getelementptr [2048 x i32], ptr %cnt_at, i64 0, i64 %pf64
  %cblpp = getelementptr [2048 x i32], ptr %cnt_blp, i64 0, i64 %pf64
  %cmv = load i32, ptr %cmp, align 4
  %ctv = load i32, ptr %ctp, align 4
  %cttv = load i32, ptr %cttp, align 4
  %chv = load i32, ptr %chp, align 4
  %cav = load i32, ptr %cap, align 4
  %catv = load i32, ptr %catp, align 4
  %cblpv = load i32, ptr %cblpp, align 4
  %off_m1 = add i32 %off_m, %cmv
  %off_t8_1 = add i32 %off_t8, %ctv
  %off_t8t_1 = add i32 %off_t8t, %cttv
  %off_hc1 = add i32 %off_hc, %chv
  %off_a1 = add i32 %off_a, %cav
  %off_at1 = add i32 %off_at, %catv
  %off_blp1 = add i32 %off_blp, %cblpv
  %pf1 = add i32 %pf, 1
  br label %pfx_loop

alloc_pack:
  %did_par = phi i1 [ false, %ser_count ], [ true, %pfx_loop ]
  %par_scr = phi ptr [ null, %ser_count ], [ %scr, %pfx_loop ]
  %n_mbvh = phi i32 [ %n_mbvh_s, %ser_count ], [ %off_m, %pfx_loop ]
  %n_tri8 = phi i32 [ %n_tri8_s, %ser_count ], [ %off_t8, %pfx_loop ]
  %n_tri8t = phi i32 [ %n_tri8t_s, %ser_count ], [ %off_t8t, %pfx_loop ]
  %n_hc_raw = phi i32 [ %n_hc_s, %ser_count ], [ %off_hc, %pfx_loop ]
  %n_alpha = phi i32 [ %n_a_s, %ser_count ], [ %off_a, %pfx_loop ]
  %n_alphat = phi i32 [ %n_at_s, %ser_count ], [ %off_at, %pfx_loop ]
  %n_blp_raw = phi i32 [ %n_blp_s, %ser_count ], [ %off_blp, %pfx_loop ]
  %n_ft_fin = phi i32 [ 0, %ser_count ], [ %n_ft, %pfx_loop ]
  %n_top_m_fin = phi i32 [ 0, %ser_count ], [ %n_top_m, %pfx_loop ]

  %pack_sz_p = getelementptr %struct.MBVH8Pack, ptr null, i64 1
  %header = ptrtoint ptr %pack_sz_p to i64
  %extra = call i64 @record_bytes(ptr %bin_nodes, ptr %sub_info, i64 %nc64)
  %pack_sz = add i64 %header, %extra
  %pack = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pack_sz)
  %pk_null = icmp eq ptr %pack, null
  br i1 %pk_null, label %fail_sub, label %alloc_fin_mbvh

alloc_fin_mbvh:
  ; 128-byte (2-CL) CWBVH8 nodes
  %nm64 = sext i32 %n_mbvh to i64
  %fin_m_bytes = mul i64 %nm64, ptrtoint (ptr getelementptr (%struct.MBVH8Node, ptr null, i32 1) to i64)
  %fin_mbvh = call ptr @alloc_aligned64(i64 %fin_m_bytes, ptr %raw_m_fin)
  %fm_null = icmp eq ptr %fin_mbvh, null
  br i1 %fm_null, label %fail_pk, label %chk_fin_tri

chk_fin_tri:
  %has_t8 = icmp sgt i32 %n_tri8, 0
  br i1 %has_t8, label %alloc_fin_tri, label %no_fin_tri

alloc_fin_tri:
  %nt8_64 = sext i32 %n_tri8 to i64
  %fin_t_bytes = mul i64 %nt8_64, ptrtoint (ptr getelementptr (%struct.Tri8Verts, ptr null, i32 1) to i64) ; hot SoA Tri8Verts
  %fin_tv_a = call ptr @alloc_aligned64(i64 %fin_t_bytes, ptr %raw_t_fin)
  %ftv_null = icmp eq ptr %fin_tv_a, null
  br i1 %ftv_null, label %fail_fin_m, label %alloc_fin_tb

alloc_fin_tb:
  %fin_tb_bytes = shl i64 %nt8_64, 3 ; base and binary packet tree
  %fin_tb_a = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %fin_tb_bytes)
  %ftb_null = icmp eq ptr %fin_tb_a, null
  br i1 %ftb_null, label %fail_fin_tv, label %alloc_fin_tp

alloc_fin_tp:
  %nt8t_64 = sext i32 %n_tri8t to i64
  %fin_tp_bytes = shl i64 %nt8t_64, 3 ; 8B BVHPrimRef per actual opaque tri
  %fin_tp_a = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %fin_tp_bytes)
  %ftp_null = icmp eq ptr %fin_tp_a, null
  br i1 %ftp_null, label %fail_fin_tb, label %chk_fin_alpha

no_fin_tri:
  store ptr null, ptr %raw_t_fin, align 8
  br label %chk_fin_alpha

chk_fin_alpha:
  %fin_tri_verts = phi ptr [ %fin_tv_a, %alloc_fin_tp ], [ null, %no_fin_tri ]
  %fin_tri_base = phi ptr [ %fin_tb_a, %alloc_fin_tp ], [ null, %no_fin_tri ]
  %fin_tri_prims = phi ptr [ %fin_tp_a, %alloc_fin_tp ], [ null, %no_fin_tri ]
  %has_alp = icmp sgt i32 %n_alpha, 0
  br i1 %has_alp, label %alloc_fin_alpha, label %no_fin_alpha

alloc_fin_alpha:
  %na64 = sext i32 %n_alpha to i64
  %fin_a_bytes = mul i64 %na64, ptrtoint (ptr getelementptr (%struct.Tri8Verts, ptr null, i32 1) to i64) ; hot SoA Tri8Verts for alpha leaves
  %fin_av_a = call ptr @alloc_aligned64(i64 %fin_a_bytes, ptr %raw_a_fin)
  %fav_null = icmp eq ptr %fin_av_a, null
  br i1 %fav_null, label %fail_fin_tp, label %alloc_fin_ab

alloc_fin_ab:
  %fin_ab_bytes = shl i64 %na64, 3 ; alpha base and binary packet tree
  %fin_ab_a = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %fin_ab_bytes)
  %fab_null = icmp eq ptr %fin_ab_a, null
  br i1 %fab_null, label %fail_fin_av, label %alloc_fin_al

alloc_fin_al:
  %nat64 = sext i32 %n_alphat to i64
  %fin_al_bytes = mul i64 %nat64, ptrtoint (ptr getelementptr (%struct.AlphaLane, ptr null, i32 1) to i64)
  %fin_al_a = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %fin_al_bytes)
  %fal_null = icmp eq ptr %fin_al_a, null
  br i1 %fal_null, label %fail_fin_ab, label %chk_fin_hc

no_fin_alpha:
  store ptr null, ptr %raw_a_fin, align 8
  br label %chk_fin_hc

chk_fin_hc:
  %fin_alpha_verts = phi ptr [ %fin_av_a, %alloc_fin_al ], [ null, %no_fin_alpha ]
  %fin_alpha_base = phi ptr [ %fin_ab_a, %alloc_fin_al ], [ null, %no_fin_alpha ]
  %fin_alpha_lanes = phi ptr [ %fin_al_a, %alloc_fin_al ], [ null, %no_fin_alpha ]
  %has_hc0 = icmp sgt i32 %n_hc_raw, 0
  %has_cvp = icmp ne ptr %curves, null
  %has_hc = and i1 %has_hc0, %has_cvp
  br i1 %has_hc, label %alloc_fin_hc, label %no_fin_hc

alloc_fin_hc:
  %nhc64 = sext i32 %n_hc_raw to i64
  %fin_h_bytes = mul i64 %nhc64, ptrtoint (ptr getelementptr (%struct.HotCurve, ptr null, i32 1) to i64) ; HotCurve
  %fin_hc_a = call ptr @alloc_aligned64(i64 %fin_h_bytes, ptr %raw_h_fin)
  ; Graceful OOM fallback: if hot_curves alloc fails, keep null -> falls back to generic curve leaves!
  %fh_ok = icmp ne ptr %fin_hc_a, null
  %n_hc_a = select i1 %fh_ok, i32 %n_hc_raw, i32 0
  br label %chk_fin_blp

no_fin_hc:
  store ptr null, ptr %raw_h_fin, align 8
  br label %chk_fin_blp

chk_fin_blp:
  %fin_hc = phi ptr [ %fin_hc_a, %alloc_fin_hc ], [ null, %no_fin_hc ]
  %n_hc_fin = phi i32 [ %n_hc_a, %alloc_fin_hc ], [ 0, %no_fin_hc ]
  %has_blp0 = icmp sgt i32 %n_blp_raw, 0
  %has_shp = icmp ne ptr %shapes, null
  %has_blp = and i1 %has_blp0, %has_shp
  br i1 %has_blp, label %alloc_fin_blp, label %no_fin_blp

alloc_fin_blp:
  %nblp64 = sext i32 %n_blp_raw to i64
  %fin_b_bytes = mul i64 %nblp64, ptrtoint (ptr getelementptr (%struct.HotBLP, ptr null, i32 1) to i64) ; HotBLP
  %fin_blp_a = call ptr @alloc_aligned64(i64 %fin_b_bytes, ptr %raw_b_fin)
  %fb_null = icmp eq ptr %fin_blp_a, null
  br i1 %fb_null, label %fail_fin_hc, label %dispatch_collapse

no_fin_blp:
  store ptr null, ptr %raw_b_fin, align 8
  br label %dispatch_collapse

dispatch_collapse:
  %fin_blp = phi ptr [ %fin_blp_a, %alloc_fin_blp ], [ null, %no_fin_blp ]
  %n_blp_fin = phi i32 [ %n_blp_raw, %alloc_fin_blp ], [ 0, %no_fin_blp ]
  br i1 %did_par, label %run_par_collapse, label %run_ser_collapse

run_ser_collapse:
  store i32 0, ptr %mbvh_cnt, align 4
  store i32 0, ptr %tri8_cnt, align 4
  store i32 0, ptr %tri8_tri_cnt, align 4
  store i32 0, ptr %hc_cnt, align 4
  store i32 0, ptr %alpha_cnt, align 4
  store i32 0, ptr %alpha_tri_cnt, align 4
  store i32 0, ptr %blp_cnt, align 4
  %r_id = call i32 @mbvh8_collapse_rec(i32 0, ptr %bin_nodes, ptr %sub_info, ptr %prims, ptr %meshes, ptr %curves, ptr %shapes, i32 %has_tex, ptr %fin_mbvh, ptr %mbvh_cnt, ptr %fin_tri_verts, ptr %fin_tri_base, ptr %fin_tri_prims, ptr %tri8_cnt, ptr %tri8_tri_cnt, ptr %fin_alpha_verts, ptr %fin_alpha_base, ptr %fin_alpha_lanes, ptr %alpha_cnt, ptr %alpha_tri_cnt, ptr %fin_hc, ptr %hc_cnt, ptr %fin_blp, ptr %blp_cnt)
  br label %finish_pack

run_par_collapse:
  %p_tcb = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 0
  %p_tnc = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 1
  %p_tct = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 2
  %p_ft = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 3
  %p_cm = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 4
  %p_ct8 = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 5
  %p_chc = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 7
  %p_ca = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 8
  %p_bm = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 10
  %p_bt8 = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 11
  %p_bt8t = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 12
  %p_bhc = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 13
  %p_ba = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 14
  %p_bat = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 15
  %p_ri = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 16
  %p_rm = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 17
  %p_fo = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 18
  %p_fw = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 19
  %p_cblp = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 20
  %p_bblp = getelementptr %struct.MBVH8ParScratch, ptr %par_scr, i64 0, i32 21
  ; Shell-sort ft_order[0..n_ft_fin-1] descending by work (cnt_m + cnt_t8 + cnt_hc + cnt_a + cnt_blp) to eliminate tail stragglers!
  br label %fto_init

fto_init:
  %fto_i = phi i32 [ 0, %run_par_collapse ], [ %fto_i1, %fto_init_step ]
  %fto_idone = icmp sge i32 %fto_i, %n_ft_fin
  br i1 %fto_idone, label %fto_shell_init, label %fto_init_step

fto_init_step:
  %fto_i64 = sext i32 %fto_i to i64
  %fto_op = getelementptr [2048 x i32], ptr %p_fo, i64 0, i64 %fto_i64
  store i32 %fto_i, ptr %fto_op, align 4
  %fto_cmp = getelementptr [2048 x i32], ptr %p_cm, i64 0, i64 %fto_i64
  %fto_ctp = getelementptr [2048 x i32], ptr %p_ct8, i64 0, i64 %fto_i64
  %fto_chp = getelementptr [2048 x i32], ptr %p_chc, i64 0, i64 %fto_i64
  %fto_cap = getelementptr [2048 x i32], ptr %p_ca, i64 0, i64 %fto_i64
  %fto_cbp = getelementptr [2048 x i32], ptr %p_cblp, i64 0, i64 %fto_i64
  %fto_cmv = load i32, ptr %fto_cmp, align 4
  %fto_ctv = load i32, ptr %fto_ctp, align 4
  %fto_chv = load i32, ptr %fto_chp, align 4
  %fto_cav = load i32, ptr %fto_cap, align 4
  %fto_cbv = load i32, ptr %fto_cbp, align 4
  %fto_w0 = add i32 %fto_cmv, %fto_ctv
  %fto_w1 = add i32 %fto_w0, %fto_chv
  %fto_w2 = add i32 %fto_w1, %fto_cav
  %fto_w = add i32 %fto_w2, %fto_cbv
  %fto_wp = getelementptr [2048 x i32], ptr %p_fw, i64 0, i64 %fto_i64
  store i32 %fto_w, ptr %fto_wp, align 4
  %fto_i1 = add i32 %fto_i, 1
  br label %fto_init

fto_shell_init:
  %fto_gap0 = ashr i32 %n_ft_fin, 1
  br label %fto_gap_loop

fto_gap_loop:
  %fto_gap = phi i32 [ %fto_gap0, %fto_shell_init ], [ %fto_gap_n, %fto_gap_next ]
  %fto_gok = icmp sgt i32 %fto_gap, 0
  br i1 %fto_gok, label %fto_si_loop, label %run_par_collapse_go

fto_si_loop:
  %fto_si = phi i32 [ %fto_gap, %fto_gap_loop ], [ %fto_si1, %fto_put ]
  %fto_sidone = icmp sge i32 %fto_si, %n_ft_fin
  br i1 %fto_sidone, label %fto_gap_next, label %fto_key

fto_key:
  %fto_si64 = sext i32 %fto_si to i64
  %fto_kp = getelementptr [2048 x i32], ptr %p_fo, i64 0, i64 %fto_si64
  %fto_kid = load i32, ptr %fto_kp, align 4
  %fto_kid64 = sext i32 %fto_kid to i64
  %fto_kwp = getelementptr [2048 x i32], ptr %p_fw, i64 0, i64 %fto_kid64
  %fto_kw = load i32, ptr %fto_kwp, align 4
  br label %fto_inner

fto_inner:
  %fto_j = phi i32 [ %fto_si, %fto_key ], [ %fto_prev, %fto_shift ]
  %fto_jok = icmp sge i32 %fto_j, %fto_gap
  br i1 %fto_jok, label %fto_chk, label %fto_put

fto_chk:
  %fto_prev = sub i32 %fto_j, %fto_gap
  %fto_prev64 = sext i32 %fto_prev to i64
  %fto_pp = getelementptr [2048 x i32], ptr %p_fo, i64 0, i64 %fto_prev64
  %fto_pid = load i32, ptr %fto_pp, align 4
  %fto_pid64 = sext i32 %fto_pid to i64
  %fto_pwp = getelementptr [2048 x i32], ptr %p_fw, i64 0, i64 %fto_pid64
  %fto_pw = load i32, ptr %fto_pwp, align 4
  %fto_lt = icmp slt i32 %fto_pw, %fto_kw
  br i1 %fto_lt, label %fto_shift, label %fto_put

fto_shift:
  %fto_j64 = sext i32 %fto_j to i64
  %fto_dp = getelementptr [2048 x i32], ptr %p_fo, i64 0, i64 %fto_j64
  store i32 %fto_pid, ptr %fto_dp, align 4
  br label %fto_inner

fto_put:
  %fto_put64 = sext i32 %fto_j to i64
  %fto_putp = getelementptr [2048 x i32], ptr %p_fo, i64 0, i64 %fto_put64
  store i32 %fto_kid, ptr %fto_putp, align 4
  %fto_si1 = add i32 %fto_si, 1
  br label %fto_si_loop

fto_gap_next:
  %fto_is2 = icmp eq i32 %fto_gap, 2
  %fto_g5 = mul i32 %fto_gap, 5
  %fto_gd = sdiv i32 %fto_g5, 11
  %fto_gap_n = select i1 %fto_is2, i32 1, i32 %fto_gd
  br label %fto_gap_loop

run_par_collapse_go:
  %wc0 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 0
  %wc1 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 1
  %wc2 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 2
  %wc3 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 3
  %wc4 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 4
  %wc5 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 5
  %wc6 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 6
  %wc7 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 7
  %wc8 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 8
  %wc9 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 9
  %wc10 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 10
  %wc11 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 11
  %wc12 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 12
  %wc13 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 13
  %wc14 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 14
  %wc15 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 15
  %wc16 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 16
  %wc17 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 17
  %wc18 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 18
  %wc19 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 19
  %wc20 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 20
  %wc21 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 21
  %wc22 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 22
  %wc23 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 23
  %wc24 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 24
  %wc25 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 25
  %wc26 = getelementptr %struct.MBVH8CollapseCtx, ptr %w_ctx, i64 0, i32 26
  store ptr %bin_nodes, ptr %wc0, align 8
  store ptr %sub_info, ptr %wc1, align 8
  store ptr %prims, ptr %wc2, align 8
  store ptr %meshes, ptr %wc3, align 8
  store ptr %curves, ptr %wc4, align 8
  store ptr %fin_mbvh, ptr %wc5, align 8
  store ptr %fin_tri_verts, ptr %wc6, align 8
  store ptr %fin_tri_base, ptr %wc7, align 8
  store ptr %fin_tri_prims, ptr %wc8, align 8
  store ptr %fin_hc, ptr %wc9, align 8
  store ptr %p_ft, ptr %wc10, align 8
  store ptr %p_bm, ptr %wc11, align 8
  store ptr %p_bt8, ptr %wc12, align 8
  store ptr %p_bt8t, ptr %wc13, align 8
  store ptr %p_bhc, ptr %wc14, align 8
  store ptr %p_ri, ptr %wc15, align 8
  store ptr %p_rm, ptr %wc16, align 8
  store ptr %fin_alpha_verts, ptr %wc17, align 8
  store ptr %fin_alpha_base, ptr %wc18, align 8
  store ptr %fin_alpha_lanes, ptr %wc19, align 8
  store ptr %p_ba, ptr %wc20, align 8
  store ptr %p_bat, ptr %wc21, align 8
  store ptr %p_fo, ptr %wc22, align 8
  store ptr %shapes, ptr %wc23, align 8
  store i32 %has_tex, ptr %wc24, align 4
  store ptr %fin_blp, ptr %wc25, align 8
  store ptr %p_bblp, ptr %wc26, align 8
  %nft_c64 = sext i32 %n_ft_fin to i64
  call void @lml_parallel_for(i64 0, i64 %nft_c64, i64 1, ptr @mbvh8_collapse_task_worker, ptr %w_ctx)

  ; Emit & quantize the <= 256 top CWBVH8 roots (0 .. n_top_m_fin - 1)
  br label %emit_top_m

emit_top_m:
  %et = phi i32 [ 0, %run_par_collapse_go ], [ %et1, %etm_store ]
  %et_done = icmp sge i32 %et, %n_top_m_fin
  br i1 %et_done, label %finish_pack, label %etm_init

etm_init:
  %et64 = sext i32 %et to i64
  %etnc_p = getelementptr [256 x i32], ptr %p_tnc, i64 0, i64 %et64
  %etnc = load i32, ptr %etnc_p, align 4
  %et_mnode = getelementptr %struct.MBVH8Node, ptr %fin_mbvh, i64 %et64
  br label %etm_slot

etm_slot:
  %es = phi i32 [ 0, %etm_init ], [ %es1, %etm_slot_store ]
  %tvnX = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvnX1, %etm_slot_store ]
  %tvxX = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvxX1, %etm_slot_store ]
  %tvnY = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvnY1, %etm_slot_store ]
  %tvxY = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvxY1, %etm_slot_store ]
  %tvnZ = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvnZ1, %etm_slot_store ]
  %tvxZ = phi <8 x float> [ zeroinitializer, %etm_init ], [ %tvxZ1, %etm_slot_store ]
  %es_done = icmp sge i32 %es, %etnc
  br i1 %es_done, label %etm_store, label %etm_slot_body

etm_slot_body:
  %es64 = sext i32 %es to i64
  %ecbp = getelementptr [256 x [8 x i32]], ptr %p_tcb, i64 0, i64 %et64, i64 %es64
  %ecb = load i32, ptr %ecbp, align 4
  %ecb64 = sext i32 %ecb to i64
  %enode = getelementptr %struct.LinearBVHNode, ptr %bin_nodes, i64 %ecb64
  %ebox = load %struct.Bounds3f, ptr %enode, align 4
  %ebmn = extractvalue %struct.Bounds3f %ebox, 0
  %ebmx = extractvalue %struct.Bounds3f %ebox, 1
  %ebx0 = extractvalue %struct.Vec3f %ebmn, 0
  %eby0 = extractvalue %struct.Vec3f %ebmn, 1
  %ebz0 = extractvalue %struct.Vec3f %ebmn, 2
  %ebx1 = extractvalue %struct.Vec3f %ebmx, 0
  %eby1 = extractvalue %struct.Vec3f %ebmx, 1
  %ebz1 = extractvalue %struct.Vec3f %ebmx, 2
  %tvnX1 = insertelement <8 x float> %tvnX, float %ebx0, i32 %es
  %tvxX1 = insertelement <8 x float> %tvxX, float %ebx1, i32 %es
  %tvnY1 = insertelement <8 x float> %tvnY, float %eby0, i32 %es
  %tvxY1 = insertelement <8 x float> %tvxY, float %eby1, i32 %es
  %tvnZ1 = insertelement <8 x float> %tvnZ, float %ebz0, i32 %es
  %tvxZ1 = insertelement <8 x float> %tvxZ, float %ebz1, i32 %es

  %ectp = getelementptr [256 x [8 x i32]], ptr %p_tct, i64 0, i64 %et64, i64 %es64
  %ect = load i32, ptr %ectp, align 4
  %is_top_ch = icmp sge i32 %ect, 0
  br i1 %is_top_ch, label %etm_slot_store, label %etm_from_ft

etm_from_ft:
  %f_idx = sub i32 -2, %ect
  %f_idx64 = sext i32 %f_idx to i64
  %frip = getelementptr [2048 x i32], ptr %p_ri, i64 0, i64 %f_idx64
  %frmp = getelementptr [2048 x i32], ptr %p_rm, i64 0, i64 %f_idx64
  %f_ri = load i32, ptr %frip, align 4
  %f_rm = load i32, ptr %frmp, align 4
  br label %etm_slot_store

etm_slot_store:
  %sc_idx = phi i32 [ %ect, %etm_slot_body ], [ %f_ri, %etm_from_ft ]
  %sc_meta = phi i32 [ 1, %etm_slot_body ], [ %f_rm, %etm_from_ft ]
  %ecidx_p = getelementptr %struct.MBVH8Node, ptr %et_mnode, i64 0, i32 7, i64 %es64
  %ecmeta_p = getelementptr %struct.MBVH8Node, ptr %et_mnode, i64 0, i32 8, i64 %es64
  store i32 %sc_idx, ptr %ecidx_p, align 4
  %sc_meta16 = trunc i32 %sc_meta to i16
  store i16 %sc_meta16, ptr %ecmeta_p, align 2
  %es1 = add i32 %es, 1
  br label %etm_slot

etm_store:
  %et_root_p = getelementptr [256 x i32], ptr %top_roots, i64 0, i64 %et64
  %et_root = load i32, ptr %et_root_p, align 4
  %et_front = getelementptr [256 x [8 x i32]], ptr %p_tcb, i64 0, i64 %et64, i64 0
  %et_tree = call i32 @pbrt_tree_code(ptr %bin_nodes, i32 %et_root, ptr %et_front, i32 %etnc)
  call void @mbvh8_quantize_store(ptr %et_mnode, i32 %etnc, i32 %et_tree, <8 x float> %tvnX, <8 x float> %tvxX, <8 x float> %tvnY, <8 x float> %tvxY, <8 x float> %tvnZ, <8 x float> %tvxZ)
  %et1 = add i32 %et, 1
  br label %emit_top_m

finish_pack:
  call void @lml_free(ptr %par_scr)
  ; Check if ALL primitives were packed into Tri8Verts, HotCurve, or HotBLP -> zero generic leaves -> free ordered prims!
  %root_si = load i32, ptr %sub_info, align 4
  call void @lml_free(ptr %sub_info)
  %r_at = and i32 %root_si, 1073741824
  %r_ac = and i32 %root_si, -2147483648
  %r_ab = and i32 %root_si, 268435456
  %r_all_tri = icmp ne i32 %r_at, 0
  %r_all_cv0 = icmp ne i32 %r_ac, 0
  %r_hc_ok = icmp ne ptr %fin_hc, null
  %r_all_cv = and i1 %r_all_cv0, %r_hc_ok
  %r_all_blp0 = icmp ne i32 %r_ab, 0
  %r_blp_ok = icmp ne ptr %fin_blp, null
  %r_all_blp = and i1 %r_all_blp0, %r_blp_ok
  %no_gen0 = or i1 %r_all_tri, %r_all_cv
  %no_gen_leaves = or i1 %no_gen0, %r_all_blp
  br i1 %no_gen_leaves, label %free_prims_now, label %store_pack

free_prims_now:
  call void @lml_free(ptr %prims)
  store ptr null, ptr %f2, align 8
  br label %store_pack

store_pack:
  %rmf = load ptr, ptr %raw_m_fin, align 8
  %rtf = load ptr, ptr %raw_t_fin, align 8
  %rhf = load ptr, ptr %raw_h_fin, align 8
  %raf = load ptr, ptr %raw_a_fin, align 8
  %rbf = load ptr, ptr %raw_b_fin, align 8
  %pk0 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 0
  %pk1 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %pk2 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 2
  %pk3 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 3
  %pk4 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 4
  %pk5 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %pk6 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 6
  %pk7 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 7
  %pk8 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 8
  %pk9 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 9
  %pk10 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %pk11 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 11
  %pk12 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 12
  %pk13 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 13
  %pk14 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 14
  %pk15 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %pk16 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 16
  %pk17 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 17
  %pk18 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 18
  %pk19 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 19
  %pk20 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 20
  %pk21 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 21
  %pk22 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 22
  store ptr %rmf, ptr %pk0, align 8
  store ptr %fin_mbvh, ptr %pk1, align 8
  store i32 %n_mbvh, ptr %pk2, align 4
  store i32 %n_tri8, ptr %pk3, align 4
  store ptr %rtf, ptr %pk4, align 8
  store ptr %fin_tri_verts, ptr %pk5, align 8
  store ptr %fin_tri_base, ptr %pk6, align 8
  store ptr %fin_tri_prims, ptr %pk7, align 8
  store ptr %instances, ptr %pk8, align 8
  store i32 %n_instances, ptr %pk9, align 4
  store ptr %textures, ptr %pk10, align 8
  store ptr %rhf, ptr %pk11, align 8
  store ptr %fin_hc, ptr %pk12, align 8
  store i32 %n_hc_fin, ptr %pk13, align 4
  store ptr %raf, ptr %pk14, align 8
  store ptr %fin_alpha_verts, ptr %pk15, align 8
  store ptr %fin_alpha_base, ptr %pk16, align 8
  store ptr %fin_alpha_lanes, ptr %pk17, align 8
  store i32 %n_alpha, ptr %pk18, align 4
  store ptr %rbf, ptr %pk19, align 8
  store ptr %fin_blp, ptr %pk20, align 8
  store i32 %n_blp_fin, ptr %pk21, align 4

  ; Compute immutable aggregate capability flags (bit0=has_tris, bit1=has_curves, bit2=leaf_only_root, bit3=all mesh triangles packed)
  %cap_has_gen = xor i1 %no_gen_leaves, true
  %cap_f5 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 5
  %cap_f10 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 10
  %cap_nm = load i32, ptr %cap_f5, align 4
  %cap_nc = load i32, ptr %cap_f10, align 4
  %cap_t0 = icmp sgt i32 %n_tri8, 0
  %cap_t1 = icmp sgt i32 %n_alpha, 0
  %cap_nm_pos = icmp sgt i32 %cap_nm, 0
  %cap_t2 = and i1 %cap_has_gen, %cap_nm_pos
  %cap_t01 = or i1 %cap_t0, %cap_t1
  %cap_has_tris = or i1 %cap_t01, %cap_t2
  %cap_c0 = icmp sgt i32 %n_hc_fin, 0
  %cap_nc_pos = icmp sgt i32 %cap_nc, 0
  %cap_c1 = and i1 %cap_has_gen, %cap_nc_pos
  %cap_has_curves = or i1 %cap_c0, %cap_c1
  %cap_r_mp = getelementptr inbounds %struct.MBVH8Node, ptr %fin_mbvh, i64 0, i32 8
  %cap_r_mv = load <8 x i16>, ptr %cap_r_mp, align 16
  %cap_r_iv = icmp eq <8 x i16> %cap_r_mv, <i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1>
  %cap_r_ib = bitcast <8 x i1> %cap_r_iv to i8
  %cap_r_noint = icmp eq i8 %cap_r_ib, 0
  %cap_r_one = icmp eq i32 %n_mbvh, 1
  %cap_leaf_root = and i1 %cap_r_one, %cap_r_noint
  %cap_b0 = select i1 %cap_has_tris, i32 1, i32 0
  %cap_b1 = select i1 %cap_has_curves, i32 2, i32 0
  %cap_b2 = select i1 %cap_leaf_root, i32 4, i32 0
  %cap_01 = or i32 %cap_b0, %cap_b1
  %cap_012 = or i32 %cap_01, %cap_b2
  ; Each SAH primitive occurs once. Count actual lanes, not padded blocks:
  ; a single triangle in a mixed generic leaf must keep indexed positions.
  %packed_tris = add i32 %n_tri8t, %n_alphat
  %packed64 = zext i32 %packed_tris to i64
  %complete = icmp eq i64 %packed64, %n_mesh_tris
  %cap_b3 = select i1 %complete, i32 8, i32 0
  %cap_all = or i32 %cap_012, %cap_b3
  store i32 %cap_all, ptr %pk22, align 4

  %gather = icmp ne i64 %extra, 0
  br i1 %gather, label %capture, label %install
capture:
  call void @gather_records(ptr %pack, ptr %bin_nodes, ptr %fin_mbvh, i32 %n_mbvh)
  br label %install

install:
  ; Free temporary binary SAH nodes and install MBVH8Pack (tagged by negative n_nodes)
  call void @lml_free(ptr %bin_nodes)
  %neg_nm = sub i32 0, %n_mbvh
  store ptr %pack, ptr %f0, align 8
  store i32 %neg_nm, ptr %f1, align 4
  ret void

fail_fin_hc:
  %rhf_e = load ptr, ptr %raw_h_fin, align 8
  call void @lml_free(ptr %rhf_e)
  call void @lml_free(ptr %fin_alpha_lanes)
  call void @lml_free(ptr %fin_alpha_base)
  br label %fail_fin_av
fail_fin_ab:
  call void @lml_free(ptr %fin_ab_a)
  br label %fail_fin_av
fail_fin_av:
  %raf_e = load ptr, ptr %raw_a_fin, align 8
  call void @lml_free(ptr %raf_e)
  br label %fail_fin_tp
fail_fin_tp:
  call void @lml_free(ptr %fin_tri_prims)
  br label %fail_fin_tb
fail_fin_tb:
  %tb_free = phi ptr [ %fin_tb_a, %alloc_fin_tp ], [ %fin_tri_base, %fail_fin_tp ]
  call void @lml_free(ptr %tb_free)
  br label %fail_fin_tv
fail_fin_tv:
  %rtf_e = load ptr, ptr %raw_t_fin, align 8
  call void @lml_free(ptr %rtf_e)
  br label %fail_fin_m
fail_fin_m:
  %rmf_e = load ptr, ptr %raw_m_fin, align 8
  call void @lml_free(ptr %rmf_e)
  br label %fail_pk
fail_pk:
  call void @lml_free(ptr %pack)
  br label %fail_sub
fail_sub:
  call void @lml_free(ptr %par_scr)
  call void @lml_free(ptr %sub_info)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_bvh_free(ptr %bvh) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f11 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %nodes = load ptr, ptr %f0, align 8
  %n_nodes = load i32, ptr %f1, align 4
  %prims = load ptr, ptr %f2, align 8
  %kd = load ptr, ptr %f11, align 8
  %is_mbvh8 = icmp slt i32 %n_nodes, 0
  %not_null = icmp ne ptr %nodes, null
  %free_pk = and i1 %is_mbvh8, %not_null
  br i1 %free_pk, label %do_free_pk, label %do_free_bin

do_free_pk:
  %pk0 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 0
  %pk4 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 4
  %pk6 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 6
  %pk7 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 7
  %pk11 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 11
  %pk14 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 14
  %pk16 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 16
  %pk17 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 17
  %pk19 = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 19
  %raw_m = load ptr, ptr %pk0, align 8
  %raw_t = load ptr, ptr %pk4, align 8
  %tri_base = load ptr, ptr %pk6, align 8
  %tri_prims = load ptr, ptr %pk7, align 8
  %raw_h = load ptr, ptr %pk11, align 8
  %raw_a = load ptr, ptr %pk14, align 8
  %alp_base = load ptr, ptr %pk16, align 8
  %alp_lanes = load ptr, ptr %pk17, align 8
  %raw_b = load ptr, ptr %pk19, align 8
  call void @lml_free(ptr %raw_m)
  call void @lml_free(ptr %raw_t)
  call void @lml_free(ptr %tri_base)
  call void @lml_free(ptr %tri_prims)
  call void @lml_free(ptr %raw_h)
  call void @lml_free(ptr %raw_a)
  call void @lml_free(ptr %alp_base)
  call void @lml_free(ptr %alp_lanes)
  call void @lml_free(ptr %raw_b)
  call void @lml_free(ptr %nodes)
  br label %free_rest

do_free_bin:
  call void @lml_free(ptr %nodes)
  br label %free_rest

free_rest:
  call void @lml_free(ptr %prims)
  call void @pbrt_kdtree_free(ptr %kd)
  store ptr null, ptr %f0, align 8
  store i32 0, ptr %f1, align 4
  store ptr null, ptr %f2, align 8
  store ptr null, ptr %f11, align 8
  ret void
}

; ============================================================================
; 8-Wide AVX2 CWBVH8 Slab & Watertight 288B Tri8Verts Intersection Helpers
; ============================================================================

define internal <8 x float> @vmin8(<8 x float> %a, <8 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp olt <8 x float> %a, %b
  %r = select <8 x i1> %c, <8 x float> %a, <8 x float> %b
  ret <8 x float> %r
}

define internal <8 x float> @vmax8(<8 x float> %a, <8 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %c = fcmp ogt <8 x float> %a, %b
  %r = select <8 x i1> %c, <8 x float> %a, <8 x float> %b
  ret <8 x float> %r
}

; Cold exact axis-aligned / huge-inv_d 128B CWBVH8 slab test (invoked ONLY when any |inv_d| >= 1e18 or NaN)
define internal %struct.SlabRes @mbvh8_slab_test_aa_cold(ptr noalias readonly captures(none) %node, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax) nounwind memory(argmem: read) noinline cold {
entry:
  %nan_ro = fcmp uno <4 x float> %ro4, %ro4
  %nan_id = fcmp uno <4 x float> %inv_d4, %inv_d4
  %nan_tm = fcmp uno float %tmax, %tmax
  %nan_v = or <4 x i1> %nan_ro, %nan_id
  %nan_x = extractelement <4 x i1> %nan_v, i32 0
  %nan_y = extractelement <4 x i1> %nan_v, i32 1
  %nan_z = extractelement <4 x i1> %nan_v, i32 2
  %nan_xy = or i1 %nan_x, %nan_y
  %nan_xyz = or i1 %nan_xy, %nan_z
  %nan_any = or i1 %nan_xyz, %nan_tm
  br i1 %nan_any, label %aa_nan, label %aa_ok

aa_nan:
  ret %struct.SlabRes zeroinitializer

aa_ok:
  %orig4 = load <4 x float>, ptr %node, align 64
  %scl_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 2
  %scl4 = load <4 x float>, ptr %scl_p, align 16
  %vm_p = getelementptr %struct.MBVH8Node, ptr %node, i64 0, i32 1
  %valid_mask = load i8, ptr %vm_p, align 4

  %pinf = call <8 x float> @splat8(float f0x7F800000)
  %ninf = call <8 x float> @splat8(float f0xFF800000)
  %v_tmax = call <8 x float> @splat8(float %tmax)
  %g2 = call float @gamma_const(i32 2)
  %g3 = call float @gamma_const(i32 3)
  %g3_2 = fmul float 2.0, %g3
  %pad_s = fadd float 1.0, %g3_2
  %v_pad = call <8 x float> @splat8(float %pad_s)

  ; --- X axis ---
  %idx = extractelement <4 x float> %inv_d4, i32 0
  %nx_b = fcmp olt float %idx, 0.0
  %nx_idx = zext i1 %nx_b to i64
  %aidx = call float @llvm.fabs.f32(float %idx)
  %rox = extractelement <4 x float> %ro4, i32 0
  %orx = extractelement <4 x float> %orig4, i32 0
  %scx = extractelement <4 x float> %scl4, i32 0
  %x_inf = fcmp oge float %aidx, f0x7F800000
  br i1 %x_inf, label %aa_x0, label %aa_xnz

aa_x0:
  %qxn0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 0
  %qxx0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 1
  %qxn0_b = load <8 x i8>, ptr %qxn0_p, align 8
  %qxx0_b = load <8 x i8>, ptr %qxx0_p, align 8
  %qxn0_f = uitofp <8 x i8> %qxn0_b to <8 x float>
  %qxx0_f = uitofp <8 x i8> %qxx0_b to <8 x float>
  %aorx = call float @llvm.fabs.f32(float %orx)
  %m_bx = call float @llvm.fmuladd.f32(float 255.0, float %scx, float %aorx)
  %e_bx = fmul float %g2, %m_bx
  %vorx_n = call <8 x float> @splat8(float %orx)
  %vebx = call <8 x float> @splat8(float %e_bx)
  %vscx = call <8 x float> @splat8(float %scx)
  %bx_mn0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxn0_f, <8 x float> %vscx, <8 x float> %vorx_n)
  %bx_mx0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxx0_f, <8 x float> %vscx, <8 x float> %vorx_n)
  %bx_mn = fsub <8 x float> %bx_mn0, %vebx
  %bx_mx = fadd <8 x float> %bx_mx0, %vebx
  %vrox = call <8 x float> @splat8(float %rox)
  ; A nonzero subnormal can cross the slab even when its reciprocal overflows.
  %rdx = extractvalue %struct.Vec3f %rd, 0
  %zero_x = fcmp oeq float %rdx, 0.0
  br i1 %zero_x, label %aa_x_parallel, label %aa_x_tiny

aa_x_tiny:
  %vxd = call <8 x float> @splat8(float %rdx)
  %dx_mn = fsub <8 x float> %bx_mn, %vrox
  %dx_mx = fsub <8 x float> %bx_mx, %vrox
  %ax_q = fdiv <8 x float> %dx_mn, %vxd
  %bx_q = fdiv <8 x float> %dx_mx, %vxd
  %tx0_q = call <8 x float> @vmin8(<8 x float> %ax_q, <8 x float> %bx_q)
  %tx1_q = call <8 x float> @vmax8(<8 x float> %ax_q, <8 x float> %bx_q)
  br label %aa_y

aa_x_parallel:
  %xg0 = fcmp oge <8 x float> %vrox, %bx_mn
  %xl0 = fcmp ole <8 x float> %vrox, %bx_mx
  %xin = and <8 x i1> %xg0, %xl0
  %tx0_z = select <8 x i1> %xin, <8 x float> %ninf, <8 x float> %pinf
  %tx1_z = select <8 x i1> %xin, <8 x float> %pinf, <8 x float> %ninf
  br label %aa_y

aa_xnz:
  %fx_idx = xor i64 %nx_idx, 1
  %qxn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 %nx_idx
  %qxf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 %fx_idx
  %qxn_b = load <8 x i8>, ptr %qxn_p, align 8
  %qxf_b = load <8 x i8>, ptr %qxf_p, align 8
  %qxn_f = uitofp <8 x i8> %qxn_b to <8 x float>
  %qxf_f = uitofp <8 x i8> %qxf_b to <8 x float>
  %vorx_f = call <8 x float> @splat8(float %orx)
  %vscx_f = call <8 x float> @splat8(float %scx)
  %vrox_f = call <8 x float> @splat8(float %rox)
  %vidx_f = call <8 x float> @splat8(float %idx)
  %bnx = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxn_f, <8 x float> %vscx_f, <8 x float> %vorx_f)
  %bfx = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxf_f, <8 x float> %vscx_f, <8 x float> %vorx_f)
  %dnx = fsub <8 x float> %bnx, %vrox_f
  %dfx = fsub <8 x float> %bfx, %vrox_f
  %tx0_n = fmul <8 x float> %dnx, %vidx_f
  %tx1_n = fmul <8 x float> %dfx, %vidx_f
  br label %aa_y

aa_y:
  %tx0 = phi <8 x float> [ %tx0_q, %aa_x_tiny ], [ %tx0_z, %aa_x_parallel ], [ %tx0_n, %aa_xnz ]
  %tx1 = phi <8 x float> [ %tx1_q, %aa_x_tiny ], [ %tx1_z, %aa_x_parallel ], [ %tx1_n, %aa_xnz ]
  %t0_x = call <8 x float> @vmax8(<8 x float> %tx0, <8 x float> zeroinitializer)

  ; --- Y axis ---
  %idy = extractelement <4 x float> %inv_d4, i32 1
  %ny_b = fcmp olt float %idy, 0.0
  %ny_idx = zext i1 %ny_b to i64
  %aidy = call float @llvm.fabs.f32(float %idy)
  %roy = extractelement <4 x float> %ro4, i32 1
  %ory = extractelement <4 x float> %orig4, i32 1
  %scy = extractelement <4 x float> %scl4, i32 1
  %y_inf = fcmp oge float %aidy, f0x7F800000
  br i1 %y_inf, label %aa_y0, label %aa_ynz

aa_y0:
  %qyn0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 0
  %qyx0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 1
  %qyn0_b = load <8 x i8>, ptr %qyn0_p, align 8
  %qyx0_b = load <8 x i8>, ptr %qyx0_p, align 8
  %qyn0_f = uitofp <8 x i8> %qyn0_b to <8 x float>
  %qyx0_f = uitofp <8 x i8> %qyx0_b to <8 x float>
  %aory = call float @llvm.fabs.f32(float %ory)
  %m_by = call float @llvm.fmuladd.f32(float 255.0, float %scy, float %aory)
  %e_by = fmul float %g2, %m_by
  %vory_n = call <8 x float> @splat8(float %ory)
  %veby = call <8 x float> @splat8(float %e_by)
  %vscy = call <8 x float> @splat8(float %scy)
  %by_mn0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyn0_f, <8 x float> %vscy, <8 x float> %vory_n)
  %by_mx0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyx0_f, <8 x float> %vscy, <8 x float> %vory_n)
  %by_mn = fsub <8 x float> %by_mn0, %veby
  %by_mx = fadd <8 x float> %by_mx0, %veby
  %vroy = call <8 x float> @splat8(float %roy)
  ; A nonzero subnormal can cross the slab even when its reciprocal overflows.
  %rdy = extractvalue %struct.Vec3f %rd, 1
  %zero_y = fcmp oeq float %rdy, 0.0
  br i1 %zero_y, label %aa_y_parallel, label %aa_y_tiny

aa_y_tiny:
  %vyd = call <8 x float> @splat8(float %rdy)
  %dy_mn = fsub <8 x float> %by_mn, %vroy
  %dy_mx = fsub <8 x float> %by_mx, %vroy
  %ay_q = fdiv <8 x float> %dy_mn, %vyd
  %by_q = fdiv <8 x float> %dy_mx, %vyd
  %ty0_q = call <8 x float> @vmin8(<8 x float> %ay_q, <8 x float> %by_q)
  %ty1_q = call <8 x float> @vmax8(<8 x float> %ay_q, <8 x float> %by_q)
  br label %aa_z

aa_y_parallel:
  %yg0 = fcmp oge <8 x float> %vroy, %by_mn
  %yl0 = fcmp ole <8 x float> %vroy, %by_mx
  %yin = and <8 x i1> %yg0, %yl0
  %ty0_z = select <8 x i1> %yin, <8 x float> %ninf, <8 x float> %pinf
  %ty1_z = select <8 x i1> %yin, <8 x float> %pinf, <8 x float> %ninf
  br label %aa_z

aa_ynz:
  %fy_idx = xor i64 %ny_idx, 1
  %qyn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 %ny_idx
  %qyf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 %fy_idx
  %qyn_b = load <8 x i8>, ptr %qyn_p, align 8
  %qyf_b = load <8 x i8>, ptr %qyf_p, align 8
  %qyn_f = uitofp <8 x i8> %qyn_b to <8 x float>
  %qyf_f = uitofp <8 x i8> %qyf_b to <8 x float>
  %vory_f = call <8 x float> @splat8(float %ory)
  %vscy_f = call <8 x float> @splat8(float %scy)
  %vroy_f = call <8 x float> @splat8(float %roy)
  %vidy_f = call <8 x float> @splat8(float %idy)
  %bny = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyn_f, <8 x float> %vscy_f, <8 x float> %vory_f)
  %bfy = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyf_f, <8 x float> %vscy_f, <8 x float> %vory_f)
  %dny = fsub <8 x float> %bny, %vroy_f
  %dfy = fsub <8 x float> %bfy, %vroy_f
  %ty0_n = fmul <8 x float> %dny, %vidy_f
  %ty1_n = fmul <8 x float> %dfy, %vidy_f
  br label %aa_z

aa_z:
  %ty0 = phi <8 x float> [ %ty0_q, %aa_y_tiny ], [ %ty0_z, %aa_y_parallel ], [ %ty0_n, %aa_ynz ]
  %ty1 = phi <8 x float> [ %ty1_q, %aa_y_tiny ], [ %ty1_z, %aa_y_parallel ], [ %ty1_n, %aa_ynz ]
  %t0_xy = call <8 x float> @vmax8(<8 x float> %ty0, <8 x float> %t0_x)
  %t1_xy = call <8 x float> @vmin8(<8 x float> %ty1, <8 x float> %tx1)

  ; --- Z axis ---
  %idz = extractelement <4 x float> %inv_d4, i32 2
  %nz_b = fcmp olt float %idz, 0.0
  %nz_idx = zext i1 %nz_b to i64
  %aidz = call float @llvm.fabs.f32(float %idz)
  %roz = extractelement <4 x float> %ro4, i32 2
  %orz = extractelement <4 x float> %orig4, i32 2
  %scz = extractelement <4 x float> %scl4, i32 2
  %z_inf = fcmp oge float %aidz, f0x7F800000
  br i1 %z_inf, label %aa_z0, label %aa_znz

aa_z0:
  %qzn0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 0
  %qzx0_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 1
  %qzn0_b = load <8 x i8>, ptr %qzn0_p, align 8
  %qzx0_b = load <8 x i8>, ptr %qzx0_p, align 8
  %qzn0_f = uitofp <8 x i8> %qzn0_b to <8 x float>
  %qzx0_f = uitofp <8 x i8> %qzx0_b to <8 x float>
  %aorz = call float @llvm.fabs.f32(float %orz)
  %m_bz = call float @llvm.fmuladd.f32(float 255.0, float %scz, float %aorz)
  %e_bz = fmul float %g2, %m_bz
  %vorz_n = call <8 x float> @splat8(float %orz)
  %vebz = call <8 x float> @splat8(float %e_bz)
  %vscz = call <8 x float> @splat8(float %scz)
  %bz_mn0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzn0_f, <8 x float> %vscz, <8 x float> %vorz_n)
  %bz_mx0 = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzx0_f, <8 x float> %vscz, <8 x float> %vorz_n)
  %bz_mn = fsub <8 x float> %bz_mn0, %vebz
  %bz_mx = fadd <8 x float> %bz_mx0, %vebz
  %vroz = call <8 x float> @splat8(float %roz)
  ; A nonzero subnormal can cross the slab even when its reciprocal overflows.
  %rdz = extractvalue %struct.Vec3f %rd, 2
  %zero_z = fcmp oeq float %rdz, 0.0
  br i1 %zero_z, label %aa_z_parallel, label %aa_z_tiny

aa_z_tiny:
  %vzd = call <8 x float> @splat8(float %rdz)
  %dz_mn = fsub <8 x float> %bz_mn, %vroz
  %dz_mx = fsub <8 x float> %bz_mx, %vroz
  %az_q = fdiv <8 x float> %dz_mn, %vzd
  %bz_q = fdiv <8 x float> %dz_mx, %vzd
  %tz0_q = call <8 x float> @vmin8(<8 x float> %az_q, <8 x float> %bz_q)
  %tz1_q = call <8 x float> @vmax8(<8 x float> %az_q, <8 x float> %bz_q)
  br label %aa_done

aa_z_parallel:
  %zg0 = fcmp oge <8 x float> %vroz, %bz_mn
  %zl0 = fcmp ole <8 x float> %vroz, %bz_mx
  %zin = and <8 x i1> %zg0, %zl0
  %tz0_z = select <8 x i1> %zin, <8 x float> %ninf, <8 x float> %pinf
  %tz1_z = select <8 x i1> %zin, <8 x float> %pinf, <8 x float> %ninf
  br label %aa_done

aa_znz:
  %fz_idx = xor i64 %nz_idx, 1
  %qzn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 %nz_idx
  %qzf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 %fz_idx
  %qzn_b = load <8 x i8>, ptr %qzn_p, align 8
  %qzf_b = load <8 x i8>, ptr %qzf_p, align 8
  %qzn_f = uitofp <8 x i8> %qzn_b to <8 x float>
  %qzf_f = uitofp <8 x i8> %qzf_b to <8 x float>
  %vorz_f = call <8 x float> @splat8(float %orz)
  %vscz_f = call <8 x float> @splat8(float %scz)
  %vroz_f = call <8 x float> @splat8(float %roz)
  %vidz_f = call <8 x float> @splat8(float %idz)
  %bnz = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzn_f, <8 x float> %vscz_f, <8 x float> %vorz_f)
  %bfz = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzf_f, <8 x float> %vscz_f, <8 x float> %vorz_f)
  %dnz = fsub <8 x float> %bnz, %vroz_f
  %dfz = fsub <8 x float> %bfz, %vroz_f
  %tz0_n = fmul <8 x float> %dnz, %vidz_f
  %tz1_n = fmul <8 x float> %dfz, %vidz_f
  br label %aa_done

aa_done:
  %tz0 = phi <8 x float> [ %tz0_q, %aa_z_tiny ], [ %tz0_z, %aa_z_parallel ], [ %tz0_n, %aa_znz ]
  %tz1 = phi <8 x float> [ %tz1_q, %aa_z_tiny ], [ %tz1_z, %aa_z_parallel ], [ %tz1_n, %aa_znz ]
  %t0_f = call <8 x float> @vmax8(<8 x float> %tz0, <8 x float> %t0_xy)
  %t1_raw = call <8 x float> @vmin8(<8 x float> %tz1, <8 x float> %t1_xy)
  %t1_pad = fmul <8 x float> %t1_raw, %v_pad
  %t1_f = call <8 x float> @vmin8(<8 x float> %t1_pad, <8 x float> %v_tmax)
  %hit_v = fcmp ole <8 x float> %t0_f, %t1_f
  %raw_m = bitcast <8 x i1> %hit_v to i8
  %mask = and i8 %raw_m, %valid_mask
  %r0 = insertvalue %struct.SlabRes undef, i8 %mask, 0
  %r1 = insertvalue %struct.SlabRes %r0, <8 x float> %t0_f, 1
  ret %struct.SlabRes %r1
}

; Fast 128B origin+scale CWBVH8 AVX2 slab test (ZERO exp decode, ZERO offset GPRs, direct [node+imm8] loads!)
define internal %struct.SlabRes @mbvh8_slab_test(ptr noalias readonly captures(none) %node, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax) nounwind memory(argmem: read) alwaysinline {
entry:
  br i1 %is_aa, label %aa_path, label %fma_path, !prof !0

aa_path:
  %aa_r = call %struct.SlabRes @mbvh8_slab_test_aa_cold(ptr %node, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  ret %struct.SlabRes %aa_r

fma_path:
  ; origin[0..2] + valid_mask_f (normal float ~1.0 -> ZERO denormals!); scale[0..2] + 0.0f
  ; Reconstruct child bounds (fma(q, scale, origin)) before subtracting ray origin so t1 stays sign-exact.
  %orig4 = load <4 x float>, ptr %node, align 64
  %scl_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 2
  %scl4 = load <4 x float>, ptr %scl_p, align 16
  %vm_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 1
  %valid_mask = load i8, ptr %vm_p, align 4

  ; X axis (direct constant disp8 loads + vminps/vmaxps -> ZERO persistent sign-offset GPRs!)
  %qxn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 0
  %qxf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 4, i64 1
  %qxn_b = load <8 x i8>, ptr %qxn_p, align 8
  %qxf_b = load <8 x i8>, ptr %qxf_p, align 8
  %qxn_f = uitofp <8 x i8> %qxn_b to <8 x float>
  %qxf_f = uitofp <8 x i8> %qxf_b to <8 x float>
  %origx_s = extractelement <4 x float> %orig4, i32 0
  %sclx_s = extractelement <4 x float> %scl4, i32 0
  %rox_s = extractelement <4 x float> %ro4, i32 0
  %invx_s = extractelement <4 x float> %inv_d4, i32 0
  %vorigx = call <8 x float> @splat8(float %origx_s)
  %vsclx = call <8 x float> @splat8(float %sclx_s)
  %vrox = call <8 x float> @splat8(float %rox_s)
  %vinvx = call <8 x float> @splat8(float %invx_s)
  %bx_a = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxn_f, <8 x float> %vsclx, <8 x float> %vorigx)
  %bx_b = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qxf_f, <8 x float> %vsclx, <8 x float> %vorigx)
  %dx_a = fsub <8 x float> %bx_a, %vrox
  %dx_b = fsub <8 x float> %bx_b, %vrox
  %tx_a = fmul <8 x float> %dx_a, %vinvx
  %tx_b = fmul <8 x float> %dx_b, %vinvx
  %tx0 = call <8 x float> @vmin8(<8 x float> %tx_a, <8 x float> %tx_b)
  %tx1 = call <8 x float> @vmax8(<8 x float> %tx_a, <8 x float> %tx_b)
  %t0_x = call <8 x float> @vmax8(<8 x float> %tx0, <8 x float> zeroinitializer)

  ; Y axis
  %qyn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 0
  %qyf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 5, i64 1
  %qyn_b = load <8 x i8>, ptr %qyn_p, align 8
  %qyf_b = load <8 x i8>, ptr %qyf_p, align 8
  %qyn_f = uitofp <8 x i8> %qyn_b to <8 x float>
  %qyf_f = uitofp <8 x i8> %qyf_b to <8 x float>
  %origy_s = extractelement <4 x float> %orig4, i32 1
  %scly_s = extractelement <4 x float> %scl4, i32 1
  %roy_s = extractelement <4 x float> %ro4, i32 1
  %invy_s = extractelement <4 x float> %inv_d4, i32 1
  %vorigy = call <8 x float> @splat8(float %origy_s)
  %vscly = call <8 x float> @splat8(float %scly_s)
  %vroy = call <8 x float> @splat8(float %roy_s)
  %vinvy = call <8 x float> @splat8(float %invy_s)
  %by_a = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyn_f, <8 x float> %vscly, <8 x float> %vorigy)
  %by_b = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qyf_f, <8 x float> %vscly, <8 x float> %vorigy)
  %dy_a = fsub <8 x float> %by_a, %vroy
  %dy_b = fsub <8 x float> %by_b, %vroy
  %ty_a = fmul <8 x float> %dy_a, %vinvy
  %ty_b = fmul <8 x float> %dy_b, %vinvy
  %ty0 = call <8 x float> @vmin8(<8 x float> %ty_a, <8 x float> %ty_b)
  %ty1 = call <8 x float> @vmax8(<8 x float> %ty_a, <8 x float> %ty_b)
  %t0_xy = call <8 x float> @vmax8(<8 x float> %ty0, <8 x float> %t0_x)
  %t1_xy = call <8 x float> @vmin8(<8 x float> %ty1, <8 x float> %tx1)

  ; Z axis
  %qzn_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 0
  %qzf_p = getelementptr inbounds %struct.MBVH8Node, ptr %node, i64 0, i32 6, i64 1
  %qzn_b = load <8 x i8>, ptr %qzn_p, align 8
  %qzf_b = load <8 x i8>, ptr %qzf_p, align 8
  %qzn_f = uitofp <8 x i8> %qzn_b to <8 x float>
  %qzf_f = uitofp <8 x i8> %qzf_b to <8 x float>
  %origz_s = extractelement <4 x float> %orig4, i32 2
  %sclz_s = extractelement <4 x float> %scl4, i32 2
  %roz_s = extractelement <4 x float> %ro4, i32 2
  %invz_s = extractelement <4 x float> %inv_d4, i32 2
  %vorigz = call <8 x float> @splat8(float %origz_s)
  %vsclz = call <8 x float> @splat8(float %sclz_s)
  %vroz = call <8 x float> @splat8(float %roz_s)
  %vinvz = call <8 x float> @splat8(float %invz_s)
  %bz_a = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzn_f, <8 x float> %vsclz, <8 x float> %vorigz)
  %bz_b = call <8 x float> @llvm.fmuladd.v8f32(<8 x float> %qzf_f, <8 x float> %vsclz, <8 x float> %vorigz)
  %dz_a = fsub <8 x float> %bz_a, %vroz
  %dz_b = fsub <8 x float> %bz_b, %vroz
  %tz_a = fmul <8 x float> %dz_a, %vinvz
  %tz_b = fmul <8 x float> %dz_b, %vinvz
  %tz0 = call <8 x float> @vmin8(<8 x float> %tz_a, <8 x float> %tz_b)
  %tz1 = call <8 x float> @vmax8(<8 x float> %tz_a, <8 x float> %tz_b)
  %t0_f = call <8 x float> @vmax8(<8 x float> %tz0, <8 x float> %t0_xy)
  %t1_raw = call <8 x float> @vmin8(<8 x float> %tz1, <8 x float> %t1_xy)

  ; Constant conservative pbrt-v4 slab margin: t1 *= (1 + 2*gamma(3))
  %g3 = call float @gamma_const(i32 3)
  %g3_2 = fmul float 2.0, %g3
  %pad_s = fadd float 1.0, %g3_2
  %v_pad = call <8 x float> @splat8(float %pad_s)
  %t1_pad = fmul <8 x float> %t1_raw, %v_pad
  %v_tmax = call <8 x float> @splat8(float %tmax)
  %t1_f = call <8 x float> @vmin8(<8 x float> %t1_pad, <8 x float> %v_tmax)

  %hit_v = fcmp ole <8 x float> %t0_f, %t1_f
  %raw_m = bitcast <8 x i1> %hit_v to i8
  %mask = and i8 %raw_m, %valid_mask
  %r0 = insertvalue %struct.SlabRes poison, i8 %mask, 0
  %r1 = insertvalue %struct.SlabRes %r0, <8 x float> %t0_f, 1
  ret %struct.SlabRes %r1
}

; Specialized shadow 128B CWBVH8 slab test (returns ONLY i8 mask, zero t0_arr stack traffic!)
define internal i8 @mbvh8_slab_test_p(ptr noalias readonly captures(none) %node, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax) nounwind memory(argmem: read) alwaysinline {
entry:
  %sr = call %struct.SlabRes @mbvh8_slab_test(ptr %node, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  %mask = extractvalue %struct.SlabRes %sr, 0
  ret i8 %mask
}

; v4 DifferenceOfProducts per lane. Round cd once and restore its error;
; the zero-edge FP64 fallback runs after compensation, as in the scalar test.
define internal <8 x float> @tri8_edge(<8 x float> %a, <8 x float> %b, <8 x float> %c, <8 x float> %d) nounwind memory(none) alwaysinline {
entry:
  %cd = fmul <8 x float> %c, %d
  %ncd = fneg <8 x float> %cd
  %nc = fneg <8 x float> %c
  %diff = call <8 x float> @llvm.fma.v8f32(<8 x float> %a, <8 x float> %b, <8 x float> %ncd)
  %err = call <8 x float> @llvm.fma.v8f32(<8 x float> %nc, <8 x float> %d, <8 x float> %cd)
  %edge = fadd <8 x float> %diff, %err
  ret <8 x float> %edge
}

; Retest edge and extreme-scale candidates with the scalar intersection kernel.
define internal float @tri8_tchk_closest(ptr noalias readonly captures(none) %blk, i32 %bi, i32 %flags, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias captures(none) %hit_state, float %cur_tm0) nounwind noinline {
entry:
  %kind = and i32 %flags, 64
  %alpha = icmp ne i32 %kind, 0
  %opaque_p = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 6
  %alpha_p = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 16
  %base_p = select i1 %alpha, ptr %alpha_p, ptr %opaque_p
  %base = load ptr, ptr %base_p, align 8
  %code_p = getelementptr [2 x i32], ptr %base, i32 %bi, i32 1
  %tree = load i32, ptr %code_p, align 4
  %rop = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %rdp = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  %ro = load %struct.Vec3f, ptr %rop, align 4
  %rd = load %struct.Vec3f, ptr %rdp, align 4
  %em = lshr i32 %flags, 8
  %mask = trunc i32 %em to i8
  %multi = icmp slt i32 %tree, 0
  br i1 %multi, label %large, label %single
large:
  %all = zext i8 %mask to i64
  br label %loop
single:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @pbrt_tree_groups(i32 %tree, i32 %signs)
  br label %loop
loop:
  %groups = phi i64 [ %all, %large ], [ %order, %single ], [ %rest, %advance ]
  %remaining = phi i8 [ %mask, %large ], [ %mask, %single ], [ %next, %advance ]
  %best = phi float [ %cur_tm0, %large ], [ %cur_tm0, %single ], [ %new_t, %advance ]
  %group = trunc i64 %groups to i8
  %rest = lshr i64 %groups, 8
  %candidates = and i8 %group, %remaining
  %empty = icmp eq i8 %candidates, 0
  br i1 %empty, label %advance, label %group_hit
group_hit:
  br i1 %multi, label %visit, label %bounds
bounds:
  %hp = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %found = load i32, ptr %hp, align 4
  %first = icmp eq i32 %found, 0
  %box = call %struct.Bounds3f @pbrt_tri8_bounds(ptr %blk, i8 %group)
  %admit = call i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %best, i1 %first)
  br i1 %admit, label %visit, label %advance
visit:
  %low = and i32 %flags, 255
  %bits = zext i8 %candidates to i32
  %high = shl i32 %bits, 8
  %leaf_flags = or i32 %low, %high
  %hit = call float @tri8_leaf_closest(ptr %blk, i32 %bi, i32 %leaf_flags, ptr %pack, ptr %bvh, ptr %hit_state, %struct.Vec3f %ro, %struct.Vec3f %rd, float %best)
  br label %advance
advance:
  %new_t = phi float [ %best, %loop ], [ %best, %bounds ], [ %hit, %visit ]
  %next = xor i8 %remaining, %candidates
  %none = icmp eq i8 %next, 0
  %finished = icmp eq i64 %rest, 0
  %done = or i1 %none, %finished
  br i1 %done, label %exit, label %loop
exit:
  ret float %new_t
}

define internal float @tri8_leaf_closest(ptr noalias readonly captures(none) %blk, i32 %bi, i32 %flags, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias captures(none) %hit_state, %struct.Vec3f %ro, %struct.Vec3f %rd, float %cur_tm0) nounwind noinline {
entry:
  %t_p = alloca float, align 8
  %p0 = alloca float, align 8
  %p1 = alloca float, align 8
  %p2 = alloca float, align 8
  %ia_bit = and i32 %flags, 64
  %is_alpha = icmp ne i32 %ia_bit, 0
  %em_s = lshr i32 %flags, 8
  %emask = trunc i32 %em_s to i8
  %bi64 = sext i32 %bi to i64
  br label %hit_loop

hit_loop:
  %hm = phi i8 [ %emask, %entry ], [ %hm_n, %hit_next ]
  %best_t = phi float [ %cur_tm0, %entry ], [ %best_t_n, %hit_next ]
  %hl8 = call i8 @llvm.cttz.i8(i8 %hm, i1 true)
  %hl = zext i8 %hl8 to i32
  %result = call i32 @pbrt_tri8_intersect_lane(ptr %blk, i32 %hl, %struct.Vec3f %ro, %struct.Vec3f %rd, float %best_t, ptr %t_p, ptr %p0, ptr %p1, ptr %p2)
  %found = icmp ne i32 %result, 0
  br i1 %found, label %dt_pass, label %hit_next
dt_pass:
  %t_val = load float, ptr %t_p, align 8
  %b0 = load float, ptr %p0, align 8
  %b1 = load float, ptr %p1, align 8
  %b2 = load float, ptr %p2, align 8
  br i1 %is_alpha, label %chk_alpha_lane, label %load_opaque_meta, !prof !0

load_opaque_meta:
  %pk6 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 6
  %pk7 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 7
  %tbase_arr = load ptr, ptr %pk6, align 8
  %tprims_arr = load ptr, ptr %pk7, align 8
  %tbp = getelementptr inbounds [2 x i32], ptr %tbase_arr, i64 %bi64, i32 0
  %tbase = load i32, ptr %tbp, align 4
  %tp_idx = add nsw i32 %tbase, %hl
  %tp_idx64 = sext i32 %tp_idx to i64
  %tpref = getelementptr inbounds %struct.BVHPrimRef, ptr %tprims_arr, i64 %tp_idx64
  %omid_p = getelementptr inbounds %struct.BVHPrimRef, ptr %tpref, i64 0, i32 0
  %otid_p = getelementptr inbounds %struct.BVHPrimRef, ptr %tpref, i64 0, i32 1
  %omid = load i32, ptr %omid_p, align 4
  %otid = load i32, ptr %otid_p, align 4
  br label %accept_hit

chk_alpha_lane:
  %pk16 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 16
  %pk17 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 17
  %pk10 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %abase_arr = load ptr, ptr %pk16, align 8
  %alanes_arr = load ptr, ptr %pk17, align 8
  %textures_a = load ptr, ptr %pk10, align 8
  %abp = getelementptr inbounds [2 x i32], ptr %abase_arr, i64 %bi64, i32 0
  %abase = load i32, ptr %abp, align 4
  %al_idx = add nsw i32 %abase, %hl
  %al_idx64 = sext i32 %al_idx to i64
  %alane = getelementptr inbounds %struct.AlphaLane, ptr %alanes_arr, i64 %al_idx64
  %al_mp = getelementptr inbounds %struct.AlphaLane, ptr %alane, i64 0, i32 0
  %al_tp = getelementptr inbounds %struct.AlphaLane, ptr %alane, i64 0, i32 1
  %al_ap = getelementptr inbounds %struct.AlphaLane, ptr %alane, i64 0, i32 2
  %amid = load i32, ptr %al_mp, align 4
  %atrid = load i32, ptr %al_tp, align 4
  %atid = load i32, ptr %al_ap, align 4
  %has_at0 = icmp sge i32 %atid, 0
  %has_tx0 = icmp ne ptr %textures_a, null
  %need_eval = and i1 %has_at0, %has_tx0
  br i1 %need_eval, label %do_eval_alpha, label %accept_hit, !prof !0

do_eval_alpha:
  %f4_a = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %meshes_a = load ptr, ptr %f4_a, align 8
  %hs_ro_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rd_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  %a_ok = call i1 @eval_alpha_lane(ptr %alane, ptr %blk, i32 %hl, ptr %meshes_a, ptr %textures_a, ptr %hs_ro_p, ptr %hs_rd_p, float %t_val, float %b0, float %b1, float %b2)
  br i1 %a_ok, label %accept_hit, label %hit_next

accept_hit:
  %hmid = phi i32 [ %omid, %load_opaque_meta ], [ %amid, %chk_alpha_lane ], [ %amid, %do_eval_alpha ]
  %htid = phi i32 [ %otid, %load_opaque_meta ], [ %atrid, %chk_alpha_lane ], [ %atrid, %do_eval_alpha ]
  %hs_wk = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_hit = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_mid = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 3
  %hs_tid = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 4
  %hs_b0 = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %hs_b1 = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 6
  %hs_b2 = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 7
  store i32 1, ptr %hs_wk, align 4
  store i32 1, ptr %hs_hit, align 4
  %block_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 18
  %lane_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 19
  %alpha_block = xor i32 %bi, -1
  %block_id = select i1 %is_alpha, i32 %alpha_block, i32 %bi
  store i32 %block_id, ptr %block_p, align 4
  store i32 %hl, ptr %lane_p, align 4
  store i32 %hmid, ptr %hs_mid, align 4
  store i32 %htid, ptr %hs_tid, align 4
  store float %b0, ptr %hs_b0, align 4
  store float %b1, ptr %hs_b1, align 4
  store float %b2, ptr %hs_b2, align 4
  br label %hit_next

hit_next:
  %best_t_n = phi float [ %best_t, %hit_loop ], [ %best_t, %do_eval_alpha ], [ %t_val, %accept_hit ]
  %hm_m1 = sub i8 %hm, 1
  %hm_n = and i8 %hm, %hm_m1
  %hm_more = icmp ne i8 %hm_n, 0
  br i1 %hm_more, label %hit_loop, label %ret_done

ret_done:
  ret float %best_t_n
}

; Shadow queries use the same candidate and alpha checks as closest hits.
define internal i32 @tri8_tchk_any(ptr noalias readonly captures(none) %blk, i32 %bi, i32 %flags, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias readonly captures(none) %cv_prep, float %tmax) nounwind noinline {
entry:
  %kind = and i32 %flags, 64
  %alpha = icmp ne i32 %kind, 0
  %opaque_p = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 6
  %alpha_p = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 16
  %base_p = select i1 %alpha, ptr %alpha_p, ptr %opaque_p
  %base = load ptr, ptr %base_p, align 8
  %code_p = getelementptr [2 x i32], ptr %base, i32 %bi, i32 1
  %tree = load i32, ptr %code_p, align 4
  %rop = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %rdp = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  %ro = load %struct.Vec3f, ptr %rop, align 4
  %rd = load %struct.Vec3f, ptr %rdp, align 4
  %em = lshr i32 %flags, 8
  %mask = trunc i32 %em to i8
  %multi = icmp slt i32 %tree, 0
  br i1 %multi, label %large, label %single
large:
  %all = zext i8 %mask to i64
  br label %loop
single:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @pbrt_tree_groups(i32 %tree, i32 %signs)
  br label %loop
loop:
  %groups = phi i64 [ %all, %large ], [ %order, %single ], [ %rest, %advance ]
  %remaining = phi i8 [ %mask, %large ], [ %mask, %single ], [ %next, %advance ]
  %group = trunc i64 %groups to i8
  %rest = lshr i64 %groups, 8
  %candidates = and i8 %group, %remaining
  %empty = icmp eq i8 %candidates, 0
  br i1 %empty, label %advance, label %group_hit
group_hit:
  br i1 %multi, label %visit, label %bounds
bounds:
  %box = call %struct.Bounds3f @pbrt_tri8_bounds(ptr %blk, i8 %group)
  %admit = call i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  br i1 %admit, label %visit, label %advance
visit:
  %low = and i32 %flags, 255
  %bits = zext i8 %candidates to i32
  %high = shl i32 %bits, 8
  %leaf_flags = or i32 %low, %high
  %hit = call i32 @tri8_leaf_any(ptr %blk, i32 %bi, i32 %leaf_flags, ptr %pack, ptr %bvh, ptr %cv_prep, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  %success = icmp ne i32 %hit, 0
  br i1 %success, label %hit_one, label %advance
hit_one:
  ret i32 1
advance:
  %next = xor i8 %remaining, %candidates
  %none = icmp eq i8 %next, 0
  %finished = icmp eq i64 %rest, 0
  %done = or i1 %none, %finished
  br i1 %done, label %exit, label %loop
exit:
  ret i32 0
}

define internal i32 @tri8_leaf_any(ptr noalias readonly captures(none) %blk, i32 %bi, i32 %flags, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias readonly captures(none) %cv_prep, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind noinline {
entry:
  %t_p = alloca float, align 8
  %p0 = alloca float, align 8
  %p1 = alloca float, align 8
  %p2 = alloca float, align 8
  %ia_bit = and i32 %flags, 64
  %is_alpha = icmp ne i32 %ia_bit, 0
  %em_s = lshr i32 %flags, 8
  %emask = trunc i32 %em_s to i8
  %bi64 = sext i32 %bi to i64
  br label %hit_loop

hit_loop:
  %hm = phi i8 [ %emask, %entry ], [ %hm_n, %hit_next ]
  %hl8 = call i8 @llvm.cttz.i8(i8 %hm, i1 true)
  %hl = zext i8 %hl8 to i32
  %result = call i32 @pbrt_tri8_intersect_lane(ptr %blk, i32 %hl, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_p, ptr %p0, ptr %p1, ptr %p2)
  %found = icmp ne i32 %result, 0
  br i1 %found, label %dt_pass, label %hit_next
dt_pass:
  %t_val = load float, ptr %t_p, align 8
  %b0 = load float, ptr %p0, align 8
  %b1 = load float, ptr %p1, align 8
  %b2 = load float, ptr %p2, align 8
  br i1 %is_alpha, label %chk_alpha_lane, label %ret1, !prof !0

chk_alpha_lane:
  %pk16 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 16
  %pk17 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 17
  %pk10 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %abase_arr = load ptr, ptr %pk16, align 8
  %alanes_arr = load ptr, ptr %pk17, align 8
  %textures_a = load ptr, ptr %pk10, align 8
  %abp = getelementptr inbounds [2 x i32], ptr %abase_arr, i64 %bi64, i32 0
  %abase = load i32, ptr %abp, align 4
  %al_idx = add nsw i32 %abase, %hl
  %al_idx64 = sext i32 %al_idx to i64
  %alane = getelementptr inbounds %struct.AlphaLane, ptr %alanes_arr, i64 %al_idx64
  %al_ap = getelementptr inbounds %struct.AlphaLane, ptr %alane, i64 0, i32 2
  %atid = load i32, ptr %al_ap, align 4
  %has_at0 = icmp sge i32 %atid, 0
  %has_tx0 = icmp ne ptr %textures_a, null
  %need_eval = and i1 %has_at0, %has_tx0
  br i1 %need_eval, label %do_eval_alpha, label %ret1, !prof !0

do_eval_alpha:
  %f4_a = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %meshes_a = load ptr, ptr %f4_a, align 8
  %cp_ro_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cp_rd_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  %a_ok = call i1 @eval_alpha_lane(ptr %alane, ptr %blk, i32 %hl, ptr %meshes_a, ptr %textures_a, ptr %cp_ro_p, ptr %cp_rd_p, float %t_val, float %b0, float %b1, float %b2)
  br i1 %a_ok, label %ret1, label %hit_next

ret1:
  ret i32 1

hit_next:
  %hm_m1 = sub i8 %hm, 1
  %hm_n = and i8 %hm, %hm_m1
  %hm_more = icmp ne i8 %hm_n, 0
  br i1 %hm_more, label %hit_loop, label %ret0

ret0:
  ret i32 0
}

; Only regular, strictly mixed edge signs can reject a triangle here.
; Collapsed axes, boundaries and extreme widths take the scalar path.
define internal <8 x i1> @regular_axis(<8 x float> %a, <8 x float> %b, <8 x float> %c) nounwind memory(none) alwaysinline {
entry:
  %mx = call <8 x float> @vmax8(<8 x float> %a, <8 x float> %b)
  %upper = call <8 x float> @vmax8(<8 x float> %mx, <8 x float> %c)
  %mn = call <8 x float> @vmin8(<8 x float> %a, <8 x float> %b)
  %lower = call <8 x float> @vmin8(<8 x float> %mn, <8 x float> %c)
  %negative = fneg <8 x float> %lower
  %m = call <8 x float> @vmax8(<8 x float> %upper, <8 x float> %negative)
  %lo = call <8 x float> @splat8(float f0x30800000)
  %hi = call <8 x float> @splat8(float f0x4E800000)
  %ge = fcmp oge <8 x float> %m, %lo
  %le = fcmp ole <8 x float> %m, %hi
  %regular = and <8 x i1> %ge, %le
  ret <8 x i1> %regular
}

define internal i8 @tri8_candidates(ptr readonly captures(none) %blk, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy) nounwind memory(read) alwaysinline {
entry:
  %v1zp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 %kz
  %v1z = load <8 x float>, ptr %v1zp, align 32
  %p1z0 = fsub <8 x float> %v1z, %voz
  %v1xp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 %kx
  %v1x = load <8 x float>, ptr %v1xp, align 32
  %p1x0 = fsub <8 x float> %v1x, %vox
  %p1x.shear = fmul <8 x float> %vnsx, %p1z0
  %p1x = fadd <8 x float> %p1x0, %p1x.shear
  %v1yp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 %ky
  %v1y = load <8 x float>, ptr %v1yp, align 32
  %p1y0 = fsub <8 x float> %v1y, %voy
  %p1y.shear = fmul <8 x float> %vnsy, %p1z0
  %p1y = fadd <8 x float> %p1y0, %p1y.shear

  %v2zp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 %kz
  %v2z = load <8 x float>, ptr %v2zp, align 32
  %p2z0 = fsub <8 x float> %v2z, %voz
  %v2xp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 %kx
  %v2x = load <8 x float>, ptr %v2xp, align 32
  %p2x0 = fsub <8 x float> %v2x, %vox
  %p2x.shear = fmul <8 x float> %vnsx, %p2z0
  %p2x = fadd <8 x float> %p2x0, %p2x.shear
  %v2yp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 %ky
  %v2y = load <8 x float>, ptr %v2yp, align 32
  %p2y0 = fsub <8 x float> %v2y, %voy
  %p2y.shear = fmul <8 x float> %vnsy, %p2z0
  %p2y = fadd <8 x float> %p2y0, %p2y.shear

  %e0_f = call <8 x float> @tri8_edge(<8 x float> %p1x, <8 x float> %p2y, <8 x float> %p1y, <8 x float> %p2x)

  %v0zp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 %kz
  %v0z = load <8 x float>, ptr %v0zp, align 32
  %p0z0 = fsub <8 x float> %v0z, %voz
  %v0xp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 %kx
  %v0x = load <8 x float>, ptr %v0xp, align 32
  %p0x0 = fsub <8 x float> %v0x, %vox
  %p0x.shear = fmul <8 x float> %vnsx, %p0z0
  %p0x = fadd <8 x float> %p0x0, %p0x.shear
  %v0yp = getelementptr inbounds %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 %ky
  %v0y = load <8 x float>, ptr %v0yp, align 32
  %p0y0 = fsub <8 x float> %v0y, %voy
  %p0y.shear = fmul <8 x float> %vnsy, %p0z0
  %p0y = fadd <8 x float> %p0y0, %p0y.shear

  %e1_f = call <8 x float> @tri8_edge(<8 x float> %p2x, <8 x float> %p0y, <8 x float> %p2y, <8 x float> %p0x)
  %e2_f = call <8 x float> @tri8_edge(<8 x float> %p0x, <8 x float> %p1y, <8 x float> %p0y, <8 x float> %p1x)
  %p0 = fcmp ogt <8 x float> %e0_f, zeroinitializer
  %p1 = fcmp ogt <8 x float> %e1_f, zeroinitializer
  %p2 = fcmp ogt <8 x float> %e2_f, zeroinitializer
  %n0 = fcmp olt <8 x float> %e0_f, zeroinitializer
  %n1 = fcmp olt <8 x float> %e1_f, zeroinitializer
  %n2 = fcmp olt <8 x float> %e2_f, zeroinitializer
  %p01 = or <8 x i1> %p0, %p1
  %n01 = or <8 x i1> %n0, %n1
  %pos = or <8 x i1> %p01, %p2
  %neg = or <8 x i1> %n01, %n2
  %mixed = and <8 x i1> %pos, %neg
  %z0 = or <8 x i1> %p0, %n0
  %z1 = or <8 x i1> %p1, %n1
  %z2 = or <8 x i1> %p2, %n2
  %z01 = and <8 x i1> %z0, %z1
  %nonzero = and <8 x i1> %z01, %z2
  %xok = call <8 x i1> @regular_axis(<8 x float> %p0x, <8 x float> %p1x, <8 x float> %p2x)
  %yok = call <8 x i1> @regular_axis(<8 x float> %p0y, <8 x float> %p1y, <8 x float> %p2y)
  %range = and <8 x i1> %xok, %yok
  %ordinary = and <8 x i1> %nonzero, %range
  %reject = and <8 x i1> %mixed, %ordinary
  %miss = bitcast <8 x i1> %reject to i8
  %keep = xor i8 %miss, -1
  %mask = and i8 %keep, %vm8
  ret i8 %mask
}

define internal float @tri8_test_closest(ptr noalias readonly captures(none) %blk, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %cur_tm, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias captures(none) %hit_state) nounwind alwaysinline {
entry:
  %mask = call i8 @tri8_candidates(ptr %blk, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy)
  %empty = icmp eq i8 %mask, 0
  br i1 %empty, label %miss, label %query
miss:
  ret float %cur_tm
query:
  %low = select i1 %is_alpha, i32 64, i32 0
  %bits = zext i8 %mask to i32
  %high = shl i32 %bits, 8
  %flags = or i32 %low, %high
  %hit = call float @tri8_tchk_closest(ptr %blk, i32 %bi, i32 %flags, ptr %pack, ptr %bvh, ptr %hit_state, float %cur_tm)
  ret float %hit
}

define internal i32 @tri8_test_any(ptr noalias readonly captures(none) %blk, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %tmax, ptr readonly captures(none) %pack, ptr readonly captures(none) %bvh, ptr noalias readonly captures(none) %cv_prep) nounwind alwaysinline {
entry:
  %mask = call i8 @tri8_candidates(ptr %blk, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy)
  %empty = icmp eq i8 %mask, 0
  br i1 %empty, label %miss, label %query
miss:
  ret i32 0
query:
  %low = select i1 %is_alpha, i32 64, i32 0
  %bits = zext i8 %mask to i32
  %high = shl i32 %bits, 8
  %flags = or i32 %low, %high
  %hit = call i32 @tri8_tchk_any(ptr %blk, i32 %bi, i32 %flags, ptr %pack, ptr %bvh, ptr %cv_prep, float %tmax)
  ret i32 %hit
}

; Stochastic Alpha-Cutout & BLAS/TLAS Instance Helpers
; ============================================================================

declare i64 @lml_murmur_hash64a(ptr captures(none), i64, i64) nounwind memory(read)

; v4 HashFloat hashes the seven native components, including signed zeros.
define internal float @alpha_hash_u(%struct.Vec3f %ro, %struct.Vec3f %rd, float %t) nounwind {
entry:
  %key = alloca [7 x float], align 8
  %direction = getelementptr float, ptr %key, i64 3
  %distance = getelementptr float, ptr %key, i64 6
  store %struct.Vec3f %ro, ptr %key, align 8
  store %struct.Vec3f %rd, ptr %direction, align 4
  store float %t, ptr %distance, align 4
  %h = call i64 @lml_murmur_hash64a(ptr %key, i64 ptrtoint (ptr getelementptr ([7 x float], ptr null, i64 1) to i64), i64 0)
  %low = trunc i64 %h to i32
  %uf = uitofp i32 %low to float
  %u = fmul float %uf, f0x2F800000
  ret float %u
}

; Load Vec3f from flat float* array at vertex index %idx
define internal %struct.Vec3f @bvh_load_v3(ptr %arr, i32 %idx) nounwind memory(read) alwaysinline {
entry:
  %i64 = sext i32 %idx to i64
  %off = mul i64 %i64, 3
  %o1 = add i64 %off, 1
  %o2 = add i64 %off, 2
  %px = getelementptr float, ptr %arr, i64 %off
  %py = getelementptr float, ptr %arr, i64 %o1
  %pz = getelementptr float, ptr %arr, i64 %o2
  %x = load float, ptr %px, align 4
  %y = load float, ptr %py, align 4
  %z = load float, ptr %pz, align 4
  %v0 = insertvalue %struct.Vec3f undef, float %x, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %y, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %z, 2
  ret %struct.Vec3f %v2
}

; Use the shared projected triangle test for unpacked geometry.
; When %out_t == null (shadow ray), skips writing out_t/b0/b1/b2 and returns 1 on hit.
define internal i32 @bvh_tri_intersect_mesh(ptr %mesh, i32 %tri_idx, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_t, ptr %out_b0, ptr %out_b1, ptr %out_b2) nounwind {
entry:
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %Idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %Idx, i64 %o0
  %i1p = getelementptr i32, ptr %Idx, i64 %o1
  %i2p = getelementptr i32, ptr %Idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i2)
  %ok = call i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, ptr %out_t, ptr %out_b0, ptr %out_b1, ptr %out_b2)
  ret i32 %ok
}

; Evaluate the triangle alpha before constructing its full interaction.
define internal i32 @tri_alpha_intersect_raw(ptr %mesh, i32 %tri_idx, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %textures, i32 %alpha_tid, ptr %out_t, ptr %out_b0, ptr %out_b1, ptr %out_b2) nounwind {
entry:
  %t_a = alloca float, align 4
  %b0_a = alloca float, align 4
  %b1_a = alloca float, align 4
  %b2_a = alloca float, align 4

  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %Idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %Idx, i64 %o0
  %i1p = getelementptr i32, ptr %Idx, i64 %o1
  %i2p = getelementptr i32, ptr %Idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @bvh_load_v3(ptr %P, i32 %i2)

  %hit = call i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, ptr %t_a, ptr %b0_a, ptr %b1_a, ptr %b2_a)
  %ok = icmp ne i32 %hit, 0
  br i1 %ok, label %comp_uv, label %reject

comp_uv:
  %t = load float, ptr %t_a, align 4
  %b0 = load float, ptr %b0_a, align 4
  %b1 = load float, ptr %b1_a, align 4
  %b2 = load float, ptr %b2_a, align 4
  %uvp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %UV = load ptr, ptr %uvp, align 8
  %has_uv = icmp ne ptr %UV, null
  br i1 %has_uv, label %interp_uv, label %def_uv

interp_uv:
  %i0_64 = sext i32 %i0 to i64
  %i1_64 = sext i32 %i1 to i64
  %i2_64 = sext i32 %i2 to i64
  %u0o = shl i64 %i0_64, 1
  %v0o = or i64 %u0o, 1
  %u1o = shl i64 %i1_64, 1
  %v1o = or i64 %u1o, 1
  %u2o = shl i64 %i2_64, 1
  %v2o = or i64 %u2o, 1
  %u0p = getelementptr float, ptr %UV, i64 %u0o
  %v0p = getelementptr float, ptr %UV, i64 %v0o
  %u1p = getelementptr float, ptr %UV, i64 %u1o
  %v1p = getelementptr float, ptr %UV, i64 %v1o
  %u2p = getelementptr float, ptr %UV, i64 %u2o
  %v2p = getelementptr float, ptr %UV, i64 %v2o
  %u0 = load float, ptr %u0p, align 4
  %v0u = load float, ptr %v0p, align 4
  %u1 = load float, ptr %u1p, align 4
  %v1u = load float, ptr %v1p, align 4
  %u2 = load float, ptr %u2p, align 4
  %v2u = load float, ptr %v2p, align 4
  %uu0 = fmul float %b0, %u0
  %uu1.mul = fmul float %b1, %u1
  %uu1 = fadd float %uu0, %uu1.mul
  %uu.mul = fmul float %b2, %u2
  %uu = fadd float %uu1, %uu.mul
  %vv0 = fmul float %b0, %v0u
  %vv1.mul = fmul float %b1, %v1u
  %vv1 = fadd float %vv0, %vv1.mul
  %vv.mul = fmul float %b2, %v2u
  %vv = fadd float %vv1, %vv.mul
  %uva = insertvalue %struct.Vec2f undef, float %uu, 0
  %uv_i = insertvalue %struct.Vec2f %uva, float %vv, 1
  br label %chk_tex_kind

def_uv:
  %du = fadd float %b1, %b2
  %duva = insertvalue %struct.Vec2f undef, float %du, 0
  %uv_d = insertvalue %struct.Vec2f %duva, float %b2, 1
  br label %chk_tex_kind

chk_tex_kind:
  %uv = phi %struct.Vec2f [ %uv_i, %interp_uv ], [ %uv_d, %def_uv ]
  %at64 = sext i32 %alpha_tid to i64
  %tk_p = getelementptr %struct.PbrtTexture, ptr %textures, i64 %at64, i32 0
  %face_idx = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %tri_idx)
  %tkind = load i32, ptr %tk_p, align 4
  %is_proc = icmp sge i32 %tkind, 2
  br i1 %is_proc, label %proc_geom, label %eval_fast

eval_fast:
  %a_fast = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f zeroinitializer, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f zeroinitializer)
  br label %chk_alpha

proc_geom:
  %v0x = extractvalue %struct.Vec3f %v0, 0
  %v0y = extractvalue %struct.Vec3f %v0, 1
  %v0z = extractvalue %struct.Vec3f %v0, 2
  %v1x = extractvalue %struct.Vec3f %v1, 0
  %v1y = extractvalue %struct.Vec3f %v1, 1
  %v1z = extractvalue %struct.Vec3f %v1, 2
  %v2x = extractvalue %struct.Vec3f %v2, 0
  %v2y = extractvalue %struct.Vec3f %v2, 1
  %v2z = extractvalue %struct.Vec3f %v2, 2
  %px0 = fmul float %b0, %v0x
  %px1.mul = fmul float %b1, %v1x
  %px1 = fadd float %px0, %px1.mul
  %px.mul = fmul float %b2, %v2x
  %px = fadd float %px1, %px.mul
  %py0 = fmul float %b0, %v0y
  %py1.mul = fmul float %b1, %v1y
  %py1 = fadd float %py0, %py1.mul
  %py.mul = fmul float %b2, %v2y
  %py = fadd float %py1, %py.mul
  %pz0 = fmul float %b0, %v0z
  %pz1.mul = fmul float %b1, %v1z
  %pz1 = fadd float %pz0, %pz1.mul
  %pz.mul = fmul float %b2, %v2z
  %pz = fadd float %pz1, %pz.mul
  %ph0 = insertvalue %struct.Vec3f undef, float %px, 0
  %ph1 = insertvalue %struct.Vec3f %ph0, float %py, 1
  %pHit = insertvalue %struct.Vec3f %ph1, float %pz, 2

  %e1x = fsub float %v1x, %v0x
  %e1y = fsub float %v1y, %v0y
  %e1z = fsub float %v1z, %v0z
  %e2x = fsub float %v2x, %v0x
  %e2y = fsub float %v2y, %v0y
  %e2z = fsub float %v2z, %v0z
  %crxa = fmul float %e1y, %e2z
  %crxb = fmul float %e1z, %e2y
  %crx = fsub float %crxa, %crxb
  %crya = fmul float %e1z, %e2x
  %cryb = fmul float %e1x, %e2z
  %cry = fsub float %crya, %cryb
  %crza = fmul float %e1x, %e2y
  %crzb = fmul float %e1y, %e2x
  %crz = fsub float %crza, %crzb
  %cr0 = insertvalue %struct.Vec3f undef, float %crx, 0
  %cr1 = insertvalue %struct.Vec3f %cr0, float %cry, 1
  %cr = insertvalue %struct.Vec3f %cr1, float %crz, 2
  %gn0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr)
  %gn_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %gn0)
  %rp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %rev = load i32, ptr %rp, align 4
  %rev_b = and i32 %rev, 1
  %is_rev = icmp ne i32 %rev_b, 0
  %gn = select i1 %is_rev, %struct.Vec3f %gn_neg, %struct.Vec3f %gn0

  %np_m = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %N = load ptr, ptr %np_m, align 8
  %has_n = icmp ne ptr %N, null
  br i1 %has_n, label %proc_interp_n, label %eval_proc

proc_interp_n:
  %n0 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i0)
  %n1 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i1)
  %n2 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i2)
  %n0x = extractvalue %struct.Vec3f %n0, 0
  %n0y = extractvalue %struct.Vec3f %n0, 1
  %n0z = extractvalue %struct.Vec3f %n0, 2
  %n1x = extractvalue %struct.Vec3f %n1, 0
  %n1y = extractvalue %struct.Vec3f %n1, 1
  %n1z = extractvalue %struct.Vec3f %n1, 2
  %n2x = extractvalue %struct.Vec3f %n2, 0
  %n2y = extractvalue %struct.Vec3f %n2, 1
  %n2z = extractvalue %struct.Vec3f %n2, 2
  %nx0 = fmul float %b0, %n0x
  %nx1.mul = fmul float %b1, %n1x
  %nx1 = fadd float %nx0, %nx1.mul
  %nx.mul = fmul float %b2, %n2x
  %nx = fadd float %nx1, %nx.mul
  %ny0 = fmul float %b0, %n0y
  %ny1.mul = fmul float %b1, %n1y
  %ny1 = fadd float %ny0, %ny1.mul
  %ny.mul = fmul float %b2, %n2y
  %ny = fadd float %ny1, %ny.mul
  %nz0 = fmul float %b0, %n0z
  %nz1.mul = fmul float %b1, %n1z
  %nz1 = fadd float %nz0, %nz1.mul
  %nz.mul = fmul float %b2, %n2z
  %nz = fadd float %nz1, %nz.mul
  %nl0 = fmul float %nx, %nx
  %nl1.mul = fmul float %ny, %ny
  %nl1 = fadd float %nl0, %nl1.mul
  %nl2.mul = fmul float %nz, %nz
  %nl2 = fadd float %nl1, %nl2.mul
  %nl_ok = fcmp ogt float %nl2, 0.0
  %nv0 = insertvalue %struct.Vec3f undef, float %nx, 0
  %nv1 = insertvalue %struct.Vec3f %nv0, float %ny, 1
  %nv = insertvalue %struct.Vec3f %nv1, float %nz, 2
  %nn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nv)
  %ns_c = select i1 %nl_ok, %struct.Vec3f %nn, %struct.Vec3f %gn
  br label %eval_proc

eval_proc:
  %ns_fin = phi %struct.Vec3f [ %gn, %proc_geom ], [ %ns_c, %proc_interp_n ]
  %a_proc = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f %pHit, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns_fin)
  br label %chk_alpha

chk_alpha:
  %a = phi float [ %a_fast, %eval_fast ], [ %a_proc, %eval_proc ]
  %lt1 = fcmp olt float %a, 1.0
  br i1 %lt1, label %chk_zero, label %accept

chk_zero:
  %le0 = fcmp ole float %a, 0.0
  br i1 %le0, label %reject, label %stoch

stoch:
  %u = call float @alpha_hash_u(%struct.Vec3f %ro, %struct.Vec3f %rd, float %t)
  %rej = fcmp ogt float %u, %a
  br i1 %rej, label %reject, label %accept

accept:
  %has_out = icmp ne ptr %out_t, null
  br i1 %has_out, label %write_out, label %ret1

write_out:
  store float %t, ptr %out_t, align 4
  store float %b0, ptr %out_b0, align 4
  store float %b1, ptr %out_b1, align 4
  store float %b2, ptr %out_b2, align 4
  br label %ret1

ret1:
  ret i32 1

reject:
  ret i32 0
}

; Evaluate compact 36B AlphaLane record for a confirmed Tri8Verts hit lane (loads ro/rd ONLY if 0 < a < 1!)
define internal i1 @eval_alpha_lane(ptr %alane, ptr %blk, i32 %hl, ptr %meshes, ptr %textures, ptr %ro_p, ptr %rd_p, float %t_val, float %b0, float %b1, float %b2) nounwind noinline {
entry:
  %al1 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 1
  %al2 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 2
  %al3 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 3
  %al4 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 4
  %al5 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 5
  %al6 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 6
  %al7 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 7
  %al8 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 8
  %tri_idx = load i32, ptr %al1, align 4
  %alpha_tid = load i32, ptr %al2, align 4
  %u0 = load float, ptr %al3, align 4
  %v0u = load float, ptr %al4, align 4
  %u1 = load float, ptr %al5, align 4
  %v1u = load float, ptr %al6, align 4
  %u2 = load float, ptr %al7, align 4
  %v2u = load float, ptr %al8, align 4

  %uu0 = fmul float %b0, %u0
  %uu1.mul = fmul float %b1, %u1
  %uu1 = fadd float %uu0, %uu1.mul
  %uu.mul = fmul float %b2, %u2
  %uu = fadd float %uu1, %uu.mul
  %vv0 = fmul float %b0, %v0u
  %vv1.mul = fmul float %b1, %v1u
  %vv1 = fadd float %vv0, %vv1.mul
  %vv.mul = fmul float %b2, %v2u
  %vv = fadd float %vv1, %vv.mul
  %uva = insertvalue %struct.Vec2f undef, float %uu, 0
  %uv = insertvalue %struct.Vec2f %uva, float %vv, 1

  %at64 = sext i32 %alpha_tid to i64
  %tk_p = getelementptr %struct.PbrtTexture, ptr %textures, i64 %at64, i32 0
  %al0 = getelementptr %struct.AlphaLane, ptr %alane, i64 0, i32 0
  %mid = load i32, ptr %al0, align 4
  %mid64 = sext i32 %mid to i64
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %face_idx = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %tri_idx)
  %tkind = load i32, ptr %tk_p, align 4
  %is_proc = icmp sge i32 %tkind, 2
  br i1 %is_proc, label %proc_geom, label %eval_fast, !prof !0

eval_fast:
  %a_fast = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f zeroinitializer, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f zeroinitializer)
  br label %chk_alpha

proc_geom:
  ; Procedural / Ptex alpha: read v0, v1, v2 directly from L1-hot Tri8Verts
  %hl64 = zext i32 %hl to i64
  %b0xp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 0, i64 %hl64
  %b0yp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 1, i64 %hl64
  %b0zp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 0, i64 2, i64 %hl64
  %b1xp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 0, i64 %hl64
  %b1yp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 1, i64 %hl64
  %b1zp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 1, i64 2, i64 %hl64
  %b2xp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 0, i64 %hl64
  %b2yp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 1, i64 %hl64
  %b2zp = getelementptr %struct.Tri8Verts, ptr %blk, i64 0, i32 2, i64 2, i64 %hl64
  %v0x = load float, ptr %b0xp, align 4
  %v0y = load float, ptr %b0yp, align 4
  %v0z = load float, ptr %b0zp, align 4
  %v1x = load float, ptr %b1xp, align 4
  %v1y = load float, ptr %b1yp, align 4
  %v1z = load float, ptr %b1zp, align 4
  %v2x = load float, ptr %b2xp, align 4
  %v2y = load float, ptr %b2yp, align 4
  %v2z = load float, ptr %b2zp, align 4

  %px0 = fmul float %b0, %v0x
  %px1.mul = fmul float %b1, %v1x
  %px1 = fadd float %px0, %px1.mul
  %px.mul = fmul float %b2, %v2x
  %px = fadd float %px1, %px.mul
  %py0 = fmul float %b0, %v0y
  %py1.mul = fmul float %b1, %v1y
  %py1 = fadd float %py0, %py1.mul
  %py.mul = fmul float %b2, %v2y
  %py = fadd float %py1, %py.mul
  %pz0 = fmul float %b0, %v0z
  %pz1.mul = fmul float %b1, %v1z
  %pz1 = fadd float %pz0, %pz1.mul
  %pz.mul = fmul float %b2, %v2z
  %pz = fadd float %pz1, %pz.mul
  %ph0 = insertvalue %struct.Vec3f undef, float %px, 0
  %ph1 = insertvalue %struct.Vec3f %ph0, float %py, 1
  %pHit = insertvalue %struct.Vec3f %ph1, float %pz, 2

  %e1x = fsub float %v1x, %v0x
  %e1y = fsub float %v1y, %v0y
  %e1z = fsub float %v1z, %v0z
  %e2x = fsub float %v2x, %v0x
  %e2y = fsub float %v2y, %v0y
  %e2z = fsub float %v2z, %v0z
  %crxa = fmul float %e1y, %e2z
  %crxb = fmul float %e1z, %e2y
  %crx = fsub float %crxa, %crxb
  %crya = fmul float %e1z, %e2x
  %cryb = fmul float %e1x, %e2z
  %cry = fsub float %crya, %cryb
  %crza = fmul float %e1x, %e2y
  %crzb = fmul float %e1y, %e2x
  %crz = fsub float %crza, %crzb
  %cr0 = insertvalue %struct.Vec3f undef, float %crx, 0
  %cr1 = insertvalue %struct.Vec3f %cr0, float %cry, 1
  %cr = insertvalue %struct.Vec3f %cr1, float %crz, 2
  %gn0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr)
  %gn_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %gn0)

  %rp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %rev = load i32, ptr %rp, align 4
  %rev_b = and i32 %rev, 1
  %is_rev = icmp ne i32 %rev_b, 0
  %gn = select i1 %is_rev, %struct.Vec3f %gn_neg, %struct.Vec3f %gn0

  %np_m = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %N = load ptr, ptr %np_m, align 8
  %has_n = icmp ne ptr %N, null
  br i1 %has_n, label %proc_interp_n, label %eval_proc

proc_interp_n:
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %Idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %Idx, i64 %o0
  %i1p = getelementptr i32, ptr %Idx, i64 %o1
  %i2p = getelementptr i32, ptr %Idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %n0 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i0)
  %n1 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i1)
  %n2 = call %struct.Vec3f @bvh_load_v3(ptr %N, i32 %i2)
  %n0x = extractvalue %struct.Vec3f %n0, 0
  %n0y = extractvalue %struct.Vec3f %n0, 1
  %n0z = extractvalue %struct.Vec3f %n0, 2
  %n1x = extractvalue %struct.Vec3f %n1, 0
  %n1y = extractvalue %struct.Vec3f %n1, 1
  %n1z = extractvalue %struct.Vec3f %n1, 2
  %n2x = extractvalue %struct.Vec3f %n2, 0
  %n2y = extractvalue %struct.Vec3f %n2, 1
  %n2z = extractvalue %struct.Vec3f %n2, 2
  %nx0 = fmul float %b0, %n0x
  %nx1.mul = fmul float %b1, %n1x
  %nx1 = fadd float %nx0, %nx1.mul
  %nx.mul = fmul float %b2, %n2x
  %nx = fadd float %nx1, %nx.mul
  %ny0 = fmul float %b0, %n0y
  %ny1.mul = fmul float %b1, %n1y
  %ny1 = fadd float %ny0, %ny1.mul
  %ny.mul = fmul float %b2, %n2y
  %ny = fadd float %ny1, %ny.mul
  %nz0 = fmul float %b0, %n0z
  %nz1.mul = fmul float %b1, %n1z
  %nz1 = fadd float %nz0, %nz1.mul
  %nz.mul = fmul float %b2, %n2z
  %nz = fadd float %nz1, %nz.mul
  %nl0 = fmul float %nx, %nx
  %nl1.mul = fmul float %ny, %ny
  %nl1 = fadd float %nl0, %nl1.mul
  %nl2.mul = fmul float %nz, %nz
  %nl2 = fadd float %nl1, %nl2.mul
  %nl_ok = fcmp ogt float %nl2, 0.0
  %nv0 = insertvalue %struct.Vec3f undef, float %nx, 0
  %nv1 = insertvalue %struct.Vec3f %nv0, float %ny, 1
  %nv = insertvalue %struct.Vec3f %nv1, float %nz, 2
  %nn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nv)
  %ns_c = select i1 %nl_ok, %struct.Vec3f %nn, %struct.Vec3f %gn
  br label %eval_proc

eval_proc:
  %ns_fin = phi %struct.Vec3f [ %gn, %proc_geom ], [ %ns_c, %proc_interp_n ]
  %a_proc = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f %pHit, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns_fin)
  br label %chk_alpha

chk_alpha:
  %a = phi float [ %a_fast, %eval_fast ], [ %a_proc, %eval_proc ]
  %lt1 = fcmp olt float %a, 1.0
  br i1 %lt1, label %chk_zero, label %ret_true

chk_zero:
  %le0 = fcmp ole float %a, 0.0
  br i1 %le0, label %ret_false, label %stoch

stoch:
  %ro = load %struct.Vec3f, ptr %ro_p, align 4
  %rd = load %struct.Vec3f, ptr %rd_p, align 4
  %u = call float @alpha_hash_u(%struct.Vec3f %ro, %struct.Vec3f %rd, float %t_val)
  %rej = fcmp ogt float %u, %a
  br i1 %rej, label %ret_false, label %ret_true

ret_true:
  ret i1 true

ret_false:
  ret i1 false
}

; Closest-hit traversal into an instanced prototype BLAS
define internal i32 @inst_intersect(ptr captures(none) %inst, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias captures(none) %out_si, float %ray_time) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %inst_o = alloca %struct.Vec3f, align 16
  %inst_d = alloca %struct.Vec3f, align 16
  %inst_max = alloca float, align 4
  %tmp_si = alloca %struct.SurfaceInteraction, align 4
  %proto_p = getelementptr inbounds %struct.PbrtInstance, ptr %inst, i64 0, i32 0
  %proto = load ptr, ptr %proto_p, align 8
  %is_null = icmp eq ptr %proto, null
  br i1 %is_null, label %miss, label %do_ray

do_ray:
  %xf_static = getelementptr inbounds %struct.PbrtInstance, ptr %inst, i64 0, i32 1
  %motion_ptr = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 3
  %motion = load ptr, ptr %motion_ptr, align 8
  %xf_p = call ptr @pbrt_instance_transform_at(ptr %xf_static, ptr %motion, float %ray_time, ptr %scratch)
  %m_p = getelementptr inbounds %struct.Transform, ptr %xf_p, i64 0, i32 0
  %minv_p = getelementptr inbounds %struct.Transform, ptr %xf_p, i64 0, i32 1
  %offset = call float @pbrt_mat4_apply_ray_offset(ptr %minv_p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %inst_o, ptr %inst_d, ptr %inst_max)
  %ro_obj = load %struct.Vec3f, ptr %inst_o, align 16
  %rd_obj = load %struct.Vec3f, ptr %inst_d, align 16
  %tmax_obj = load float, ptr %inst_max, align 4
  ; Fast direct dispatch into CWBVH8 BLAS (CL0 only, skips redundant ray validation & CL1 kd load!)
  %pf0 = getelementptr inbounds %struct.PbrtBVH, ptr %proto, i64 0, i32 0
  %pf1 = getelementptr inbounds %struct.PbrtBVH, ptr %proto, i64 0, i32 1
  %pnodes = load ptr, ptr %pf0, align 8
  %pn_nodes = load i32, ptr %pf1, align 4
  %p_is_m8 = icmp slt i32 %pn_nodes, 0
  %p_nonnull = icmp ne ptr %pnodes, null
  %p_fast = and i1 %p_is_m8, %p_nonnull
  br i1 %p_fast, label %do_fast, label %do_gen

do_fast:
  %hit_f = call i32 @mbvh8_intersect(ptr %proto, ptr %pnodes, %struct.Vec3f %ro_obj, %struct.Vec3f %rd_obj, float %tmax_obj, ptr %tmp_si, float %ray_time)
  br label %chk_hit

do_gen:
  %hit_g = call i32 @pbrt_bvh_intersect_at(ptr %proto, %struct.Vec3f %ro_obj, %struct.Vec3f %rd_obj, float %tmax_obj, ptr %tmp_si, float %ray_time)
  br label %chk_hit

chk_hit:
  %hit = phi i32 [ %hit_f, %do_fast ], [ %hit_g, %do_gen ]
  %ok = icmp ne i32 %hit, 0
  br i1 %ok, label %xform_hit, label %miss

xform_hit:
  %si_szp = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %si_sz = ptrtoint ptr %si_szp to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %out_si, ptr %tmp_si, i64 %si_sz, i1 false)

  %tp8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %local_t = load float, ptr %tp8, align 4
  %parent_t = call float @pbrt_restore_ray_parameter(float %local_t, float %offset)
  store float %parent_t, ptr %tp8, align 4
  %tp0 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 0
  %tp1 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 1
  %tp3 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 3
  %tp4 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 4
  %tp5 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 5
  %tp6 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 6
  %p_obj = load %struct.Vec3f, ptr %tp0, align 4
  %pe_obj = load %struct.Vec3f, ptr %tp1, align 4
  %n_obj = load %struct.Vec3f, ptr %tp3, align 4
  %ns_obj = load %struct.Vec3f, ptr %tp4, align 4
  %dpdu_obj = load %struct.Vec3f, ptr %tp5, align 4
  %dpdv_obj = load %struct.Vec3f, ptr %tp6, align 4

  %bounds = call { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr %m_p, %struct.Vec3f %p_obj, %struct.Vec3f %pe_obj)
  %p_w = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 0
  %pe_w = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 1
  %tp2 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 2
  %wo_obj = load %struct.Vec3f, ptr %tp2, align 4
  %wo_raw = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %wo_obj)
  %wo_w = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %wo_raw)
  %nw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf_p, %struct.Vec3f %n_obj)
  %n_w = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %nw0)
  %nsw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf_p, %struct.Vec3f %ns_obj)
  %ns_w0 = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %nsw0)

  ; A mirrored instance transforms the existing normals by the inverse
  ; transpose. Only the original shape decides orientation from winding.
  %ndot = call float @pbrt_vec3_dot(%struct.Vec3f %ns_w0, %struct.Vec3f %n_w)
  %ns_bad = fcmp olt float %ndot, 0.0
  %ns_w0_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ns_w0)
  %ns_w = select i1 %ns_bad, %struct.Vec3f %ns_w0_neg, %struct.Vec3f %ns_w0

  %dpdu_w = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %dpdu_obj)
  %dpdv_w = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %dpdv_obj)

  %op0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %op1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %op2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %op3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %op4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %op5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %op6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  store %struct.Vec3f %p_w, ptr %op0, align 4
  store %struct.Vec3f %pe_w, ptr %op1, align 4
  store %struct.Vec3f %wo_w, ptr %op2, align 4
  store %struct.Vec3f %n_w, ptr %op3, align 4
  store %struct.Vec3f %ns_w, ptr %op4, align 4
  store %struct.Vec3f %dpdu_w, ptr %op5, align 4
  store %struct.Vec3f %dpdv_w, ptr %op6, align 4
  ; Transform the object-space shading basis separately. Rebuilding it
  ; from the transformed normal and geometric partials changes instances.
  %sp17 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 17
  %sp18 = getelementptr %struct.SurfaceInteraction, ptr %tmp_si, i64 0, i32 18
  %ss_obj = load %struct.Vec3f, ptr %sp17, align 4
  %ts_obj = load %struct.Vec3f, ptr %sp18, align 4
  %ss_world = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %ss_obj)
  %ts_world = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %ts_obj)
  %op17 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %op18 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %ss_world, ptr %op17, align 4
  store %struct.Vec3f %ts_world, ptr %op18, align 4
  ; Normal partials transform as normals, without unit normalization.
  %op15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  %op16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  %du_obj = load %struct.Vec3f, ptr %op15, align 4
  %dv_obj = load %struct.Vec3f, ptr %op16, align 4
  %du_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf_p, %struct.Vec3f %du_obj)
  %dv_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf_p, %struct.Vec3f %dv_obj)
  store %struct.Vec3f %du_w, ptr %op15, align 4
  store %struct.Vec3f %dv_w, ptr %op16, align 4
  ret i32 1

miss:
  ret i32 0
}

; Shadow any-hit traversal into an instanced prototype BLAS
define internal i32 @inst_intersect_p(ptr captures(none) %inst, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %inst_o = alloca %struct.Vec3f, align 16
  %inst_d = alloca %struct.Vec3f, align 16
  %inst_max = alloca float, align 4
  %proto_p = getelementptr inbounds %struct.PbrtInstance, ptr %inst, i64 0, i32 0
  %proto = load ptr, ptr %proto_p, align 8
  %is_null = icmp eq ptr %proto, null
  br i1 %is_null, label %miss, label %do_ray

do_ray:
  %xf_static = getelementptr inbounds %struct.PbrtInstance, ptr %inst, i64 0, i32 1
  %motion_ptr = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 3
  %motion = load ptr, ptr %motion_ptr, align 8
  %xf_p = call ptr @pbrt_instance_transform_at(ptr %xf_static, ptr %motion, float %ray_time, ptr %scratch)
  %minv_p = getelementptr inbounds %struct.Transform, ptr %xf_p, i64 0, i32 1
  call void @pbrt_mat4_apply_ray_tmax(ptr %minv_p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %inst_o, ptr %inst_d, ptr %inst_max)
  %ro_obj = load %struct.Vec3f, ptr %inst_o, align 16
  %rd_obj = load %struct.Vec3f, ptr %inst_d, align 16
  %tmax_obj = load float, ptr %inst_max, align 4
  %pf0 = getelementptr inbounds %struct.PbrtBVH, ptr %proto, i64 0, i32 0
  %pf1 = getelementptr inbounds %struct.PbrtBVH, ptr %proto, i64 0, i32 1
  %pnodes = load ptr, ptr %pf0, align 8
  %pn_nodes = load i32, ptr %pf1, align 4
  %p_is_m8 = icmp slt i32 %pn_nodes, 0
  %p_nonnull = icmp ne ptr %pnodes, null
  %p_fast = and i1 %p_is_m8, %p_nonnull
  br i1 %p_fast, label %do_fast, label %do_gen

do_fast:
  %hit_f = tail call i32 @mbvh8_intersect_p(ptr %proto, ptr %pnodes, %struct.Vec3f %ro_obj, %struct.Vec3f %rd_obj, float %tmax_obj, float %ray_time)
  ret i32 %hit_f

do_gen:
  %hit_g = tail call i32 @pbrt_bvh_intersect_p_at(ptr %proto, %struct.Vec3f %ro_obj, %struct.Vec3f %rd_obj, float %tmax_obj, float %ray_time)
  ret i32 %hit_g

miss:
  ret i32 0
}

; ============================================================================
; Outlined Cold Leaf Dispatchers (HotCurve+Prefetch, HotBLP+Prefetch, Generic Leaves)
; Alpha-Tri8 is now handled inline in do_t8 using compact 288B Tri8Verts + 36B AlphaLane!
; ============================================================================

define internal float @bvh_lerpf(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %r.om = fsub float 1.0, %t
  %r.a = fmul float %r.om, %a
  %r.b = fmul float %t, %b
  %r = fadd float %r.a, %r.b
  ret float %r
}

define internal %struct.Vec3f @bvh_v3_lerp(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %rx = call float @bvh_lerpf(float %t, float %ax, float %bx)
  %ry = call float @bvh_lerpf(float %t, float %ay, float %by)
  %rz = call float @bvh_lerpf(float %t, float %az, float %bz)
  %v0 = insertvalue %struct.Vec3f undef, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

; Evaluate alpha texture for a candidate %struct.HotBLP hit (t_val, u_hit, v_hit)
define internal i1 @eval_blp_alpha(ptr readonly captures(none) %hbp, ptr readonly captures(none) %shapes, ptr readonly captures(none) %textures, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t_val, float %u_hit, float %v_hit) nounwind noinline {
entry:
  %h4 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 4
  %h5 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 5
  %h6 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 6
  %h7 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 7
  %sid = load i32, ptr %h4, align 4
  %alpha_tid = load i32, ptr %h5, align 4
  %face_idx = load i32, ptr %h6, align 4
  %flags = load i32, ptr %h7, align 4

  %has_uv_b = and i32 %flags, 1
  %do_uv = icmp ne i32 %has_uv_b, 0
  br i1 %do_uv, label %interp_uv, label %def_uv

interp_uv:
  %sid64_u = sext i32 %sid to i64
  %sh_ep_u = getelementptr %struct.PbrtShape, ptr %shapes, i64 %sid64_u, i32 8
  %bpd_u = load ptr, ptr %sh_ep_u, align 8
  %f8 = getelementptr %struct.BilinearPatchData, ptr %bpd_u, i64 0, i32 8
  %f9 = getelementptr %struct.BilinearPatchData, ptr %bpd_u, i64 0, i32 9
  %f10 = getelementptr %struct.BilinearPatchData, ptr %bpd_u, i64 0, i32 10
  %f11 = getelementptr %struct.BilinearPatchData, ptr %bpd_u, i64 0, i32 11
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
  %uu0 = call float @bvh_lerpf(float %u_hit, float %u00, float %u10)
  %uu1 = call float @bvh_lerpf(float %u_hit, float %u01, float %u11)
  %uf_i = call float @bvh_lerpf(float %v_hit, float %uu0, float %uu1)
  %vv0 = call float @bvh_lerpf(float %u_hit, float %v00, float %v10)
  %vv1 = call float @bvh_lerpf(float %u_hit, float %v01, float %v11)
  %vf_i = call float @bvh_lerpf(float %v_hit, float %vv0, float %vv1)
  %uvi0 = insertvalue %struct.Vec2f undef, float %uf_i, 0
  %uvi = insertvalue %struct.Vec2f %uvi0, float %vf_i, 1
  br label %chk_tex_kind

def_uv:
  %uvd0 = insertvalue %struct.Vec2f undef, float %u_hit, 0
  %uvd = insertvalue %struct.Vec2f %uvd0, float %v_hit, 1
  br label %chk_tex_kind

chk_tex_kind:
  %st = phi %struct.Vec2f [ %uvi, %interp_uv ], [ %uvd, %def_uv ]
  %bpd_cached = phi ptr [ %bpd_u, %interp_uv ], [ null, %def_uv ]
  %at64 = sext i32 %alpha_tid to i64
  %tk_p = getelementptr %struct.PbrtTexture, ptr %textures, i64 %at64, i32 0
  %tkind = load i32, ptr %tk_p, align 4
  %is_proc = icmp sge i32 %tkind, 2
  br i1 %is_proc, label %proc_geom, label %eval_fast, !prof !0

eval_fast:
  %a_fast = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f zeroinitializer, i32 %face_idx, %struct.Vec2f %st, %struct.Vec3f zeroinitializer)
  br label %chk_alpha

proc_geom:
  %h0 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 0
  %h1 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 1
  %h2 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 2
  %h3 = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 3
  %p00 = load %struct.Vec3f, ptr %h0, align 4
  %p10 = load %struct.Vec3f, ptr %h1, align 4
  %p01 = load %struct.Vec3f, ptr %h2, align 4
  %p11 = load %struct.Vec3f, ptr %h3, align 4
  %pu0 = call %struct.Vec3f @bvh_v3_lerp(float %u_hit, %struct.Vec3f %p00, %struct.Vec3f %p10)
  %pu1 = call %struct.Vec3f @bvh_v3_lerp(float %u_hit, %struct.Vec3f %p01, %struct.Vec3f %p11)
  %pHit = call %struct.Vec3f @bvh_v3_lerp(float %v_hit, %struct.Vec3f %pu0, %struct.Vec3f %pu1)
  %e10 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p10, %struct.Vec3f %p00)
  %e11 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p01)
  %dpdu = call %struct.Vec3f @bvh_v3_lerp(float %v_hit, %struct.Vec3f %e10, %struct.Vec3f %e11)
  %e01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p01, %struct.Vec3f %p00)
  %e11b = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p11, %struct.Vec3f %p10)
  %dpdv = call %struct.Vec3f @bvh_v3_lerp(float %u_hit, %struct.Vec3f %e01, %struct.Vec3f %e11b)
  %nc = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %ng0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nc)
  %ng_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ng0)
  %flip_b = and i32 %flags, 2
  %do_flip = icmp ne i32 %flip_b, 0
  %ng = select i1 %do_flip, %struct.Vec3f %ng_neg, %struct.Vec3f %ng0
  %has_n_b = and i32 %flags, 4
  %do_n = icmp ne i32 %has_n_b, 0
  br i1 %do_n, label %proc_interp_n, label %eval_proc

proc_interp_n:
  %need_bpd = icmp eq ptr %bpd_cached, null
  br i1 %need_bpd, label %load_bpd_n, label %have_bpd_n
load_bpd_n:
  %sid64_n = sext i32 %sid to i64
  %sh_ep_n = getelementptr %struct.PbrtShape, ptr %shapes, i64 %sid64_n, i32 8
  %bpd_nl = load ptr, ptr %sh_ep_n, align 8
  br label %have_bpd_n
have_bpd_n:
  %bpd_n = phi ptr [ %bpd_cached, %proc_interp_n ], [ %bpd_nl, %load_bpd_n ]
  %fn4 = getelementptr %struct.BilinearPatchData, ptr %bpd_n, i64 0, i32 4
  %fn5 = getelementptr %struct.BilinearPatchData, ptr %bpd_n, i64 0, i32 5
  %fn6 = getelementptr %struct.BilinearPatchData, ptr %bpd_n, i64 0, i32 6
  %fn7 = getelementptr %struct.BilinearPatchData, ptr %bpd_n, i64 0, i32 7
  %n00 = load %struct.Vec3f, ptr %fn4, align 4
  %n01 = load %struct.Vec3f, ptr %fn5, align 4
  %n10 = load %struct.Vec3f, ptr %fn6, align 4
  %n11 = load %struct.Vec3f, ptr %fn7, align 4
  %nu0 = call %struct.Vec3f @bvh_v3_lerp(float %u_hit, %struct.Vec3f %n00, %struct.Vec3f %n10)
  %nu1 = call %struct.Vec3f @bvh_v3_lerp(float %u_hit, %struct.Vec3f %n01, %struct.Vec3f %n11)
  %ns0 = call %struct.Vec3f @bvh_v3_lerp(float %v_hit, %struct.Vec3f %nu0, %struct.Vec3f %nu1)
  %ns1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns0)
  %ns_ff = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ns1, %struct.Vec3f %ng)
  br label %eval_proc

eval_proc:
  %ns_fin = phi %struct.Vec3f [ %ng, %proc_geom ], [ %ns_ff, %have_bpd_n ]
  %a_proc = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %alpha_tid, float 1.0, %struct.Vec3f %pHit, i32 %face_idx, %struct.Vec2f %st, %struct.Vec3f %ns_fin)
  br label %chk_alpha

chk_alpha:
  %a = phi float [ %a_fast, %eval_fast ], [ %a_proc, %eval_proc ]
  %lt1 = fcmp olt float %a, 1.0
  br i1 %lt1, label %chk_zero, label %ret_true

chk_zero:
  %le0 = fcmp ole float %a, 0.0
  br i1 %le0, label %ret_false, label %stoch

stoch:
  %u_h = call float @alpha_hash_u(%struct.Vec3f %ro, %struct.Vec3f %rd, float %t_val)
  %rej = fcmp ogt float %u_h, %a
  br i1 %rej, label %ret_false, label %ret_true

ret_true:
  ret i1 true

ret_false:
  ret i1 false
}

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)

; Keep a rejected candidate separate from the previous closest hit. As in
; GeometricPrimitive, the far side is a new ray with its own hash and tMax.
define internal i32 @masked_shape_hit(ptr %shape, i32 %id, ptr %textures, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr %out) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %fp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %flags = load i32, ptr %fp, align 4
  %bits = lshr i32 %flags, 1
  %mask = icmp ne i32 %bits, 0
  %bound = icmp ne ptr %textures, null
  %masked = and i1 %mask, %bound
  %predicate = icmp eq ptr %out, null
  br i1 %masked, label %setup, label %opaque
opaque:
  br i1 %predicate, label %pred, label %full
pred:
  %p = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit)
  ret i32 %p
full:
  %f = call i32 @pbrt_shape_intersect(ptr %shape, i32 %id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr %out)
  ret i32 %f
setup:
  %tid = sub i32 %bits, 1
  %ep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %uvp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  br label %test
test:
  %origin = phi %struct.Vec3f [ %ro, %setup ], [ %next, %offset ]
  %prior = phi float [ 0.0, %setup ], [ %t, %offset ]
  %first = phi i1 [ true, %setup ], [ false, %offset ]
  %remaining = fsub float %limit, %prior
  %hit = call i32 @pbrt_shape_intersect(ptr %shape, i32 %id, %struct.Vec3f %origin, %struct.Vec3f %rd, float %remaining, ptr %si)
  %found = icmp ne i32 %hit, 0
  br i1 %found, label %evaluate, label %miss
evaluate:
  %pos = load %struct.Vec3f, ptr %si, align 4
  %n = load %struct.Vec3f, ptr %np, align 4
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %t = load float, ptr %tp, align 4
  %a = call float @pbrt_eval_texture_float_full(ptr %textures, i32 %tid, float 1.0, %struct.Vec3f %pos, i32 0, %struct.Vec2f %uv, %struct.Vec3f %n)
  %solid = fcmp oge float %a, 1.0
  br i1 %solid, label %accept, label %cutout
cutout:
  %positive = fcmp ogt float %a, 0.0
  br i1 %positive, label %stochastic, label %reject
stochastic:
  %u = call float @alpha_hash_u(%struct.Vec3f %origin, %struct.Vec3f %rd, float %t)
  %pass = fcmp ole float %u, %a
  br i1 %pass, label %accept, label %reject
reject:
  br i1 %first, label %offset, label %miss
offset:
  %err = load %struct.Vec3f, ptr %ep, align 4
  %next = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %pos, %struct.Vec3f %err, %struct.Vec3f %n, %struct.Vec3f %rd)
  br label %test
accept:
  br i1 %predicate, label %done, label %copy
copy:
  %total = fadd float %prior, %t
  store float %total, ptr %tp, align 4
  call void @llvm.memcpy.p0.p0.i64(ptr %out, ptr %si, i64 ptrtoint (ptr getelementptr (%struct.SurfaceInteraction, ptr null, i64 1) to i64), i1 false)
  br label %done
done:
  ret i32 1
miss:
  ret i32 0
}

define internal void @mbvh8_leaf_ext_cold(i32 %leaf_index, i32 %cur_meta, ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, ptr noalias captures(none) %hit_state, ptr noalias captures(none) %out_si, float %ray_time) nounwind noinline cold {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %tmp_local = alloca float, align 4
  %tmp_t = alloca float, align 4
  %tmp_b0 = alloca float, align 4
  %tmp_b1 = alloca float, align 4
  %tmp_b2 = alloca float, align 4
  %tmp_s = alloca float, align 4
  %tmp_v = alloca float, align 4
  %tmp_hw = alloca float, align 4
  %tmp_nh = alloca %struct.Vec3f, align 4
  %tmp_t2 = alloca [2 x float], align 4
  %tmp_u2 = alloca [2 x float], align 4
  %tmp_v2 = alloca [2 x float], align 4
  %tmp_hbp = alloca %struct.HotBLP, align 4
  %hs_rop = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rdp = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  %ro = load %struct.Vec3f, ptr %hs_rop, align 4
  %rd = load %struct.Vec3f, ptr %hs_rdp, align 4

  %leaf_tmp = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %leaf_hitp = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %leaf_tm = load float, ptr %leaf_tmp, align 4
  %leaf_hit = load i32, ptr %leaf_hitp, align 4
  %leaf_first = icmp eq i32 %leaf_hit, 0
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %leaf_index, i32 %cur_meta, %struct.Vec3f %ro, %struct.Vec3f %rd, float %leaf_tm, i1 %leaf_first)
  %cur_idx = extractvalue %struct.LeafRange %range, 0
  %leaf_n = extractvalue %struct.LeafRange %range, 1
  %empty = icmp eq i32 %leaf_n, 0
  br i1 %empty, label %outside, label %inside
outside:
  ret void
inside:
  %is_hc = icmp sge i32 %cur_meta, 49152
  br i1 %is_hc, label %do_hc_leaf, label %chk_blp_leaf

chk_blp_leaf:
  %is_blp = icmp sge i32 %cur_meta, 40960
  br i1 %is_blp, label %do_blp_leaf, label %do_gen_leaf

; --- Contiguous 64B HotBLP leaf (meta in 40960..49151) with bi+1 prefetch & deferred SI ---
do_blp_leaf:
  %pk20 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 20
  %pk10_b = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %hot_blps = load ptr, ptr %pk20, align 8
  %textures_b = load ptr, ptr %pk10_b, align 8
  %f7_b = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_b = load ptr, ptr %f7_b, align 8
  %has_tex_b = icmp ne ptr %textures_b, null
  %blp_end = add i32 %cur_idx, %leaf_n
  %blp_last = sub i32 %blp_end, 1
  %hs_tmp_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_hit_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_sid_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_b = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  br label %blp_loop

blp_loop:
  %bi = phi i32 [ %cur_idx, %do_blp_leaf ], [ %bi1, %blp_next ]
  %bi1 = add i32 %bi, 1
  %bpf_lt = icmp slt i32 %bi1, %blp_last
  %bpf_i = select i1 %bpf_lt, i32 %bi1, i32 %blp_last
  %bpf_64 = sext i32 %bpf_i to i64
  %bpf_p = getelementptr %struct.HotBLP, ptr %hot_blps, i64 %bpf_64
  call void @llvm.prefetch.p0(ptr %bpf_p, i32 0, i32 3, i32 1)

  %bi64 = sext i32 %bi to i64
  %hbp = getelementptr %struct.HotBLP, ptr %hot_blps, i64 %bi64
  %btm = load float, ptr %hs_tmp_b, align 4
  %nh_b = call i32 @pbrt_blp_intersect_hot(ptr %hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %btm, ptr %tmp_t2, ptr %tmp_u2, ptr %tmp_v2)
  %got_bh = icmp sgt i32 %nh_b, 0
  br i1 %got_bh, label %blp_chk_alpha, label %blp_next

blp_chk_alpha:
  %bat_p = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 5
  %bat_id = load i32, ptr %bat_p, align 4
  %bat_ge0 = icmp sge i32 %bat_id, 0
  %do_ba = and i1 %bat_ge0, %has_tex_b
  br i1 %do_ba, label %blp_alpha_loop, label %blp_opaque_hit

blp_opaque_hit:
  %bt0 = load float, ptr %tmp_t2, align 4
  %bu0 = load float, ptr %tmp_u2, align 4
  %bv0 = load float, ptr %tmp_v2, align 4
  br label %blp_accept

blp_alpha_loop:
  %bk = phi i32 [ 0, %blp_chk_alpha ], [ %bk1, %blp_alpha_next ]
  %bk64 = sext i32 %bk to i64
  %btkp = getelementptr [2 x float], ptr %tmp_t2, i64 0, i64 %bk64
  %bukp = getelementptr [2 x float], ptr %tmp_u2, i64 0, i64 %bk64
  %bvkp = getelementptr [2 x float], ptr %tmp_v2, i64 0, i64 %bk64
  %btk = load float, ptr %btkp, align 4
  %buk = load float, ptr %bukp, align 4
  %bvk = load float, ptr %bvkp, align 4
  %ba_pass = call i1 @eval_blp_alpha(ptr %hbp, ptr %shapes_b, ptr %textures_b, %struct.Vec3f %ro, %struct.Vec3f %rd, float %btk, float %buk, float %bvk)
  br i1 %ba_pass, label %blp_accept, label %blp_alpha_next

blp_alpha_next:
  %bk1 = add i32 %bk, 1
  %bk_more = icmp slt i32 %bk1, %nh_b
  br i1 %bk_more, label %blp_alpha_loop, label %blp_next

blp_accept:
  %acc_bt = phi float [ %bt0, %blp_opaque_hit ], [ %btk, %blp_alpha_loop ]
  %acc_bu = phi float [ %bu0, %blp_opaque_hit ], [ %buk, %blp_alpha_loop ]
  %acc_bv = phi float [ %bv0, %blp_opaque_hit ], [ %bvk, %blp_alpha_loop ]
  %bsid_p = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 4
  %bsid = load i32, ptr %bsid_p, align 4
  store float %acc_bt, ptr %hs_tmp_b, align 4
  store i32 3, ptr %hs_wk_b, align 4
  store i32 1, ptr %hs_hit_b, align 4
  store i32 %bsid, ptr %hs_sid_b, align 4
  store float %acc_bu, ptr %hs_bu_b, align 4
  store float %acc_bv, ptr %hs_bv_b, align 4
  br label %blp_next

blp_next:
  %blp_more = icmp slt i32 %bi1, %blp_end
  br i1 %blp_more, label %blp_loop, label %done

; --- Contiguous curve ID leaf (meta >= 49152) with hi+1 & hi+2 prefetch ---
do_hc_leaf:
  %pk12 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 12
  %hot_curves = load ptr, ptr %pk12, align 8
  %f9_h = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_h = load ptr, ptr %f9_h, align 8
  br label %hc_start

hc_start:
  %hc_end = add i32 %cur_idx, %leaf_n
  %hc_last = sub i32 %hc_end, 1
  %hs_tmp_h = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  br label %hc_loop

hc_loop:
  %hi = phi i32 [ %cur_idx, %hc_start ], [ %hi1, %hc_next ]
  ; Prefetch hot_curves[hi+1] and hot_curves[hi+2] (branchless clamped in-bounds!)
  %hi1 = add i32 %hi, 1
  %pf1_lt = icmp slt i32 %hi1, %hc_last
  %pf1_i = select i1 %pf1_lt, i32 %hi1, i32 %hc_last
  %pf1_64 = sext i32 %pf1_i to i64
  %pf1_p = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %pf1_64
  call void @llvm.prefetch.p0(ptr %pf1_p, i32 0, i32 3, i32 1)
  %hi2 = add i32 %hi, 2
  %pf2_lt = icmp slt i32 %hi2, %hc_last
  %pf2_i = select i1 %pf2_lt, i32 %hi2, i32 %hc_last
  %pf2_64 = sext i32 %pf2_i to i64
  %pf2_p = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %pf2_64
  call void @llvm.prefetch.p0(ptr %pf2_p, i32 0, i32 3, i32 1)

  %hi64 = sext i32 %hi to i64
  %hcp = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %hi64
  %hctm = load float, ptr %hs_tmp_h, align 4
  %hch = call i32 @pbrt_curve_intersect_hot(ptr %hcp, ptr %curves_h, %struct.Vec3f %ro, %struct.Vec3f %rd, float %hctm, ptr %tmp_t, ptr %tmp_local, ptr %tmp_s, ptr %tmp_v, ptr %tmp_hw, ptr %tmp_nh)
  %hch_b = icmp ne i32 %hch, 0
  br i1 %hch_b, label %hc_accept, label %hc_next

hc_accept:
  %ht_local = load float, ptr %tmp_local, align 4
  %ht_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  store float %ht_local, ptr %ht_local_p, align 4
  %ht = load float, ptr %tmp_t, align 4
  %hs = load float, ptr %tmp_s, align 4
  %hv = load float, ptr %tmp_v, align 4
  %hhw = load float, ptr %tmp_hw, align 4
  %hnh = load %struct.Vec3f, ptr %tmp_nh, align 4
  %hcid = load i32, ptr %hcp, align 4
  %hs_wk_h = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_hit_h = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_cid = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  store float %ht, ptr %hs_tmp_h, align 4
  store i32 2, ptr %hs_wk_h, align 4
  store i32 1, ptr %hs_hit_h, align 4
  store i32 %hcid, ptr %hs_cid, align 4
  store float %hs, ptr %hs_s, align 4
  store float %hv, ptr %hs_v, align 4
  store float %hhw, ptr %hs_hw, align 4
  store %struct.Vec3f %hnh, ptr %hs_nh, align 4
  br label %hc_next

hc_next:
  %hc_more = icmp slt i32 %hi1, %hc_end
  br i1 %hc_more, label %hc_loop, label %done

; --- Generic leaf (meta in 32768..40959: shapes, instances, mixed tris/curves/BLPs) ---
do_gen_leaf:
  %pk8 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 8
  %pk9 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 9
  %pk10_g = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %instances = load ptr, ptr %pk8, align 8
  %n_instances = load i32, ptr %pk9, align 4
  %textures_g = load ptr, ptr %pk10_g, align 8
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %prims = load ptr, ptr %f2, align 8
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %gend = add i32 %cur_idx, %leaf_n
  %hs_tmp_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_hit_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  br label %gen_loop

gen_loop:
  %gi = phi i32 [ %cur_idx, %do_gen_leaf ], [ %gi1, %gen_next ]
  %gi64 = sext i32 %gi to i64
  %gpref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %gi64
  %gmid_p = getelementptr %struct.BVHPrimRef, ptr %gpref, i64 0, i32 0
  %gtid_p = getelementptr %struct.BVHPrimRef, ptr %gpref, i64 0, i32 1
  %gmid = load i32, ptr %gmid_p, align 4
  %gtid = load i32, ptr %gtid_p, align 4
  %gtm = load float, ptr %hs_tmp_g, align 4
  %gis_tri = icmp sge i32 %gmid, 0
  br i1 %gis_tri, label %g_tri, label %g_chk_sh

g_tri:
  %gmid64 = sext i32 %gmid to i64
  %gmesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %gmid64
  %gf8_p = getelementptr %struct.PbrtTriMesh, ptr %gmesh, i64 0, i32 8
  %gf8 = load i32, ptr %gf8_p, align 4
  %gabits = lshr i32 %gf8, 1
  %g_atid = sub i32 %gabits, 1
  %g_has_at = icmp sge i32 %g_atid, 0
  %g_has_tx = icmp ne ptr %textures_g, null
  %g_do_alpha = and i1 %g_has_at, %g_has_tx
  br i1 %g_do_alpha, label %g_tri_alpha, label %g_tri_std

g_tri_alpha:
  %gta_ok = call i32 @tri_alpha_intersect_raw(ptr %gmesh, i32 %gtid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %textures_g, i32 %g_atid, ptr %tmp_t, ptr %tmp_b0, ptr %tmp_b1, ptr %tmp_b2)
  %gta_b = icmp ne i32 %gta_ok, 0
  br i1 %gta_b, label %g_hit_tri, label %gen_next

g_tri_std:
  %gt_ok = call i32 @bvh_tri_intersect_mesh(ptr %gmesh, i32 %gtid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %tmp_t, ptr %tmp_b0, ptr %tmp_b1, ptr %tmp_b2)
  %gt_b = icmp ne i32 %gt_ok, 0
  br i1 %gt_b, label %g_hit_tri, label %gen_next

g_hit_tri:
  %gtt = load float, ptr %tmp_t, align 4
  %gtb0 = load float, ptr %tmp_b0, align 4
  %gtb1 = load float, ptr %tmp_b1, align 4
  %gtb2 = load float, ptr %tmp_b2, align 4
  %hs_mid_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 3
  %hs_tid_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 4
  %hs_b0_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %hs_b1_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 6
  %hs_b2_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 7
  store float %gtt, ptr %hs_tmp_g, align 4
  store i32 1, ptr %hs_wk_g, align 4
  store i32 1, ptr %hs_hit_g, align 4
  store i32 %gmid, ptr %hs_mid_g, align 4
  store i32 %gtid, ptr %hs_tid_g, align 4
  store float %gtb0, ptr %hs_b0_g, align 4
  store float %gtb1, ptr %hs_b1_g, align 4
  store float %gtb2, ptr %hs_b2_g, align 4
  br label %gen_next

g_chk_sh:
  %gis_sh = icmp eq i32 %gmid, -1
  %gtid64 = sext i32 %gtid to i64
  br i1 %gis_sh, label %g_sh, label %g_chk_cv

g_sh:
  %gshp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %gtid64
  %gsh_kp = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 0
  %gsh_k = load i32, ptr %gsh_kp, align 4
  %gsh_is_blp = icmp eq i32 %gsh_k, 3
  br i1 %gsh_is_blp, label %g_sh_blp_chk, label %g_sh_std

g_sh_blp_chk:
  %gsh_11p = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 11
  %gsh_ep = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 8
  %gsh_11 = load i32, ptr %gsh_11p, align 4
  %gsh_ex = load ptr, ptr %gsh_ep, align 8
  %gsh_ab = lshr i32 %gsh_11, 1
  %gsh_ha0 = icmp ne i32 %gsh_ab, 0
  %gsh_ha1 = icmp ne ptr %textures_g, null
  %gsh_ha2 = icmp ne ptr %gsh_ex, null
  %gsh_ha01 = and i1 %gsh_ha0, %gsh_ha1
  %gsh_blp_a = and i1 %gsh_ha01, %gsh_ha2
  br i1 %gsh_blp_a, label %g_sh_blp_alpha, label %g_sh_std

g_sh_blp_alpha:
  call void @pbrt_blp_pack_hot(ptr %gshp, i32 %gtid, i32 1, ptr %tmp_hbp)
  %gb_nh = call i32 @pbrt_blp_intersect_hot(ptr %tmp_hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %tmp_t2, ptr %tmp_u2, ptr %tmp_v2)
  %gb_got = icmp sgt i32 %gb_nh, 0
  br i1 %gb_got, label %gb_aloop, label %gen_next

gb_aloop:
  %gbk = phi i32 [ 0, %g_sh_blp_alpha ], [ %gbk1, %gb_anext ]
  %gbk64 = sext i32 %gbk to i64
  %gbtp = getelementptr [2 x float], ptr %tmp_t2, i64 0, i64 %gbk64
  %gbup = getelementptr [2 x float], ptr %tmp_u2, i64 0, i64 %gbk64
  %gbvp = getelementptr [2 x float], ptr %tmp_v2, i64 0, i64 %gbk64
  %gbt = load float, ptr %gbtp, align 4
  %gbu = load float, ptr %gbup, align 4
  %gbv = load float, ptr %gbvp, align 4
  %gba_ok = call i1 @eval_blp_alpha(ptr %tmp_hbp, ptr %shapes, ptr %textures_g, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gbt, float %gbu, float %gbv)
  br i1 %gba_ok, label %gb_accept, label %gb_anext

gb_anext:
  %gbk1 = add i32 %gbk, 1
  %gbk_m = icmp slt i32 %gbk1, %gb_nh
  br i1 %gbk_m, label %gb_aloop, label %gen_next

gb_accept:
  %hs_sid_gb = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_gb = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_gb = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  store float %gbt, ptr %hs_tmp_g, align 4
  store i32 3, ptr %hs_wk_g, align 4
  store i32 1, ptr %hs_hit_g, align 4
  store i32 %gtid, ptr %hs_sid_gb, align 4
  store float %gbu, ptr %hs_bu_gb, align 4
  store float %gbv, ptr %hs_bv_gb, align 4
  br label %gen_next

g_sh_std:
  %gs_ok = call i32 @masked_shape_hit(ptr %gshp, i32 %gtid, ptr %textures_g, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %out_si)
  %gs_b = icmp ne i32 %gs_ok, 0
  br i1 %gs_b, label %g_hit_si, label %gen_next

g_chk_cv:
  %gis_cv = icmp eq i32 %gmid, -2
  br i1 %gis_cv, label %g_cv, label %g_chk_inst

g_cv:
  br label %g_cv_run

g_cv_run:
  %gcvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %gtid64, ptr %resolved_curve)
  %gc_ok = call i32 @pbrt_curve_intersect_raw(ptr %gcvp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %tmp_t, ptr %tmp_local, ptr %tmp_s, ptr %tmp_v, ptr %tmp_hw, ptr %tmp_nh)
  %gc_b = icmp ne i32 %gc_ok, 0
  br i1 %gc_b, label %g_hit_cv, label %gen_next

g_hit_cv:
  %gct_local = load float, ptr %tmp_local, align 4
  %gct_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  store float %gct_local, ptr %gct_local_p, align 4
  %gct = load float, ptr %tmp_t, align 4
  %gcs = load float, ptr %tmp_s, align 4
  %gcv = load float, ptr %tmp_v, align 4
  %gchw = load float, ptr %tmp_hw, align 4
  %gcnh = load %struct.Vec3f, ptr %tmp_nh, align 4
  %hs_cid_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh_g = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  store float %gct, ptr %hs_tmp_g, align 4
  store i32 2, ptr %hs_wk_g, align 4
  store i32 1, ptr %hs_hit_g, align 4
  store i32 %gtid, ptr %hs_cid_g, align 4
  store float %gcs, ptr %hs_s_g, align 4
  store float %gcv, ptr %hs_v_g, align 4
  store float %gchw, ptr %hs_hw_g, align 4
  store %struct.Vec3f %gcnh, ptr %hs_nh_g, align 4
  br label %gen_next

g_chk_inst:
  %gis_in0 = icmp eq i32 %gmid, -3
  %gis_in1 = icmp ne ptr %instances, null
  %gis_in2 = icmp sge i32 %gtid, 0
  %gis_in3 = icmp slt i32 %gtid, %n_instances
  %gis_ia = and i1 %gis_in0, %gis_in1
  %gis_ib = and i1 %gis_in2, %gis_in3
  %gis_inst = and i1 %gis_ia, %gis_ib
  br i1 %gis_inst, label %g_inst, label %gen_next

g_inst:
  %ginstp = getelementptr %struct.PbrtInstance, ptr %instances, i64 %gtid64
  %gi_ok = call i32 @inst_intersect(ptr %ginstp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gtm, ptr %out_si, float %ray_time)
  %gi_b = icmp ne i32 %gi_ok, 0
  br i1 %gi_b, label %g_hit_si, label %gen_next

g_hit_si:
  %gt_f = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %gnew_t = load float, ptr %gt_f, align 4
  store float %gnew_t, ptr %hs_tmp_g, align 4
  store i32 0, ptr %hs_wk_g, align 4
  store i32 1, ptr %hs_hit_g, align 4
  br label %gen_next

gen_next:
  %gi1 = add i32 %gi, 1
  %gmore = icmp slt i32 %gi1, %gend
  br i1 %gmore, label %gen_loop, label %done

done:
  ret void
}

; Outlined cold shadow leaf dispatcher (HotCurve+Prefetch, HotBLP+Prefetch, Generic Leaves)
define internal i32 @mbvh8_leaf_ext_p_cold(i32 %leaf_index, i32 %cur_meta, ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, float %tmax, ptr noalias captures(none) %cv_prep, float %ray_time) nounwind noinline cold {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %tmp_t2 = alloca [2 x float], align 4
  %tmp_u2 = alloca [2 x float], align 4
  %tmp_v2 = alloca [2 x float], align 4
  %tmp_hbp = alloca %struct.HotBLP, align 4
  %cp_rop = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cp_rdp = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  %ro = load %struct.Vec3f, ptr %cp_rop, align 4
  %rd = load %struct.Vec3f, ptr %cp_rdp, align 4
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %leaf_index, i32 %cur_meta, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  %cur_idx = extractvalue %struct.LeafRange %range, 0
  %leaf_n = extractvalue %struct.LeafRange %range, 1
  %empty = icmp eq i32 %leaf_n, 0
  br i1 %empty, label %outside, label %inside
outside:
  ret i32 0
inside:
  %is_hc = icmp sge i32 %cur_meta, 49152
  br i1 %is_hc, label %do_hc_leaf, label %chk_blp_leaf

chk_blp_leaf:
  %is_blp = icmp sge i32 %cur_meta, 40960
  br i1 %is_blp, label %do_blp_leaf, label %do_gen_leaf

do_blp_leaf:
  %pk20 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 20
  %pk10_b = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %hot_blps = load ptr, ptr %pk20, align 8
  %textures_b = load ptr, ptr %pk10_b, align 8
  %f7_b = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_b = load ptr, ptr %f7_b, align 8
  %has_tex_b = icmp ne ptr %textures_b, null
  %blp_end = add i32 %cur_idx, %leaf_n
  %blp_last = sub i32 %blp_end, 1
  br label %blp_loop

blp_loop:
  %bi = phi i32 [ %cur_idx, %do_blp_leaf ], [ %bi1, %blp_cont ]
  %bi1 = add i32 %bi, 1
  %bpf_lt = icmp slt i32 %bi1, %blp_last
  %bpf_i = select i1 %bpf_lt, i32 %bi1, i32 %blp_last
  %bpf_64 = sext i32 %bpf_i to i64
  %bpf_p = getelementptr %struct.HotBLP, ptr %hot_blps, i64 %bpf_64
  call void @llvm.prefetch.p0(ptr %bpf_p, i32 0, i32 3, i32 1)

  %bi64 = sext i32 %bi to i64
  %hbp = getelementptr %struct.HotBLP, ptr %hot_blps, i64 %bi64
  %nh_b = call i32 @pbrt_blp_intersect_hot(ptr %hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %tmp_t2, ptr %tmp_u2, ptr %tmp_v2)
  %got_bh = icmp sgt i32 %nh_b, 0
  br i1 %got_bh, label %blp_chk_alpha, label %blp_cont

blp_chk_alpha:
  %bat_p = getelementptr %struct.HotBLP, ptr %hbp, i64 0, i32 5
  %bat_id = load i32, ptr %bat_p, align 4
  %bat_ge0 = icmp sge i32 %bat_id, 0
  %do_ba = and i1 %bat_ge0, %has_tex_b
  br i1 %do_ba, label %blp_alpha_loop, label %ret1

blp_alpha_loop:
  %bk = phi i32 [ 0, %blp_chk_alpha ], [ %bk1, %blp_alpha_next ]
  %bk64 = sext i32 %bk to i64
  %btkp = getelementptr [2 x float], ptr %tmp_t2, i64 0, i64 %bk64
  %bukp = getelementptr [2 x float], ptr %tmp_u2, i64 0, i64 %bk64
  %bvkp = getelementptr [2 x float], ptr %tmp_v2, i64 0, i64 %bk64
  %btk = load float, ptr %btkp, align 4
  %buk = load float, ptr %bukp, align 4
  %bvk = load float, ptr %bvkp, align 4
  %ba_pass = call i1 @eval_blp_alpha(ptr %hbp, ptr %shapes_b, ptr %textures_b, %struct.Vec3f %ro, %struct.Vec3f %rd, float %btk, float %buk, float %bvk)
  br i1 %ba_pass, label %ret1, label %blp_alpha_next

blp_alpha_next:
  %bk1 = add i32 %bk, 1
  %bk_more = icmp slt i32 %bk1, %nh_b
  br i1 %bk_more, label %blp_alpha_loop, label %blp_cont

blp_cont:
  %blp_more = icmp slt i32 %bi1, %blp_end
  br i1 %blp_more, label %blp_loop, label %ret0

do_hc_leaf:
  %pk12 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 12
  %hot_curves = load ptr, ptr %pk12, align 8
  %f9_h = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_h = load ptr, ptr %f9_h, align 8
  br label %hc_start

hc_start:
  %hc_end = add i32 %cur_idx, %leaf_n
  %hc_last = sub i32 %hc_end, 1
  br label %hc_loop

hc_loop:
  %hi = phi i32 [ %cur_idx, %hc_start ], [ %hi1, %hc_cont ]
  %hi1 = add i32 %hi, 1
  %pf1_lt = icmp slt i32 %hi1, %hc_last
  %pf1_i = select i1 %pf1_lt, i32 %hi1, i32 %hc_last
  %pf1_64 = sext i32 %pf1_i to i64
  %pf1_p = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %pf1_64
  call void @llvm.prefetch.p0(ptr %pf1_p, i32 0, i32 3, i32 1)
  %hi2 = add i32 %hi, 2
  %pf2_lt = icmp slt i32 %hi2, %hc_last
  %pf2_i = select i1 %pf2_lt, i32 %hi2, i32 %hc_last
  %pf2_64 = sext i32 %pf2_i to i64
  %pf2_p = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %pf2_64
  call void @llvm.prefetch.p0(ptr %pf2_p, i32 0, i32 3, i32 1)

  %hi64 = sext i32 %hi to i64
  %hcp = getelementptr %struct.HotCurve, ptr %hot_curves, i64 %hi64
  %hch = call i32 @pbrt_curve_intersect_hot(ptr %hcp, ptr %curves_h, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null, ptr null)
  %hch_b = icmp ne i32 %hch, 0
  br i1 %hch_b, label %ret1, label %hc_cont

hc_cont:
  %hc_more = icmp slt i32 %hi1, %hc_end
  br i1 %hc_more, label %hc_loop, label %ret0

do_gen_leaf:
  %pk8 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 8
  %pk9 = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 9
  %pk10_g = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 10
  %instances = load ptr, ptr %pk8, align 8
  %n_instances = load i32, ptr %pk9, align 4
  %textures_g = load ptr, ptr %pk10_g, align 8
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %prims = load ptr, ptr %f2, align 8
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %gend = add i32 %cur_idx, %leaf_n
  br label %gen_loop

gen_loop:
  %gi = phi i32 [ %cur_idx, %do_gen_leaf ], [ %gi1, %gen_cont ]
  %gi64 = sext i32 %gi to i64
  %gpref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %gi64
  %gmid_p = getelementptr %struct.BVHPrimRef, ptr %gpref, i64 0, i32 0
  %gtid_p = getelementptr %struct.BVHPrimRef, ptr %gpref, i64 0, i32 1
  %gmid = load i32, ptr %gmid_p, align 4
  %gtid = load i32, ptr %gtid_p, align 4
  %gis_tri = icmp sge i32 %gmid, 0
  br i1 %gis_tri, label %g_tri, label %g_chk_sh

g_tri:
  %gmid64 = sext i32 %gmid to i64
  %gmesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %gmid64
  %gf8_p = getelementptr %struct.PbrtTriMesh, ptr %gmesh, i64 0, i32 8
  %gf8 = load i32, ptr %gf8_p, align 4
  %gabits = lshr i32 %gf8, 1
  %g_atid = sub i32 %gabits, 1
  %g_has_at = icmp sge i32 %g_atid, 0
  %g_has_tx = icmp ne ptr %textures_g, null
  %g_do_alpha = and i1 %g_has_at, %g_has_tx
  br i1 %g_do_alpha, label %g_tri_alpha, label %g_tri_std

g_tri_alpha:
  %gta_ok = call i32 @tri_alpha_intersect_raw(ptr %gmesh, i32 %gtid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %textures_g, i32 %g_atid, ptr null, ptr null, ptr null, ptr null)
  br label %g_chk

g_tri_std:
  %gt_ok = call i32 @bvh_tri_intersect_mesh(ptr %gmesh, i32 %gtid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null, ptr null)
  br label %g_chk

g_chk_sh:
  %gis_sh = icmp eq i32 %gmid, -1
  %gtid64 = sext i32 %gtid to i64
  br i1 %gis_sh, label %g_sh, label %g_chk_cv

g_sh:
  %gshp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %gtid64
  %gsh_kp = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 0
  %gsh_k = load i32, ptr %gsh_kp, align 4
  %gsh_is_blp = icmp eq i32 %gsh_k, 3
  br i1 %gsh_is_blp, label %g_sh_blp_chk, label %g_sh_std

g_sh_blp_chk:
  %gsh_11p = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 11
  %gsh_ep = getelementptr %struct.PbrtShape, ptr %gshp, i64 0, i32 8
  %gsh_11 = load i32, ptr %gsh_11p, align 4
  %gsh_ex = load ptr, ptr %gsh_ep, align 8
  %gsh_ab = lshr i32 %gsh_11, 1
  %gsh_ha0 = icmp ne i32 %gsh_ab, 0
  %gsh_ha1 = icmp ne ptr %textures_g, null
  %gsh_ha2 = icmp ne ptr %gsh_ex, null
  %gsh_ha01 = and i1 %gsh_ha0, %gsh_ha1
  %gsh_blp_a = and i1 %gsh_ha01, %gsh_ha2
  br i1 %gsh_blp_a, label %g_sh_blp_alpha, label %g_sh_std

g_sh_blp_alpha:
  call void @pbrt_blp_pack_hot(ptr %gshp, i32 %gtid, i32 1, ptr %tmp_hbp)
  %gb_nh = call i32 @pbrt_blp_intersect_hot(ptr %tmp_hbp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %tmp_t2, ptr %tmp_u2, ptr %tmp_v2)
  %gb_got = icmp sgt i32 %gb_nh, 0
  br i1 %gb_got, label %gb_aloop, label %gen_cont

gb_aloop:
  %gbk = phi i32 [ 0, %g_sh_blp_alpha ], [ %gbk1, %gb_anext ]
  %gbk64 = sext i32 %gbk to i64
  %gbtp = getelementptr [2 x float], ptr %tmp_t2, i64 0, i64 %gbk64
  %gbup = getelementptr [2 x float], ptr %tmp_u2, i64 0, i64 %gbk64
  %gbvp = getelementptr [2 x float], ptr %tmp_v2, i64 0, i64 %gbk64
  %gbt = load float, ptr %gbtp, align 4
  %gbu = load float, ptr %gbup, align 4
  %gbv = load float, ptr %gbvp, align 4
  %gba_ok = call i1 @eval_blp_alpha(ptr %tmp_hbp, ptr %shapes, ptr %textures_g, %struct.Vec3f %ro, %struct.Vec3f %rd, float %gbt, float %gbu, float %gbv)
  br i1 %gba_ok, label %ret1, label %gb_anext

gb_anext:
  %gbk1 = add i32 %gbk, 1
  %gbk_m = icmp slt i32 %gbk1, %gb_nh
  br i1 %gbk_m, label %gb_aloop, label %gen_cont

g_sh_std:
  %gs_ok = call i32 @masked_shape_hit(ptr %gshp, i32 %gtid, ptr %textures_g, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null)
  br label %g_chk

g_chk_cv:
  %gis_cv = icmp eq i32 %gmid, -2
  br i1 %gis_cv, label %g_cv, label %g_chk_inst

g_cv:
  br label %g_cv_run

g_cv_run:
  %gcvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %gtid64, ptr %resolved_curve)
  %gc_ok = call i32 @pbrt_curve_intersect_raw(ptr %gcvp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null, ptr null, ptr null, ptr null)
  br label %g_chk

g_chk_inst:
  %gis_in0 = icmp eq i32 %gmid, -3
  %gis_in1 = icmp ne ptr %instances, null
  %gis_in2 = icmp sge i32 %gtid, 0
  %gis_in3 = icmp slt i32 %gtid, %n_instances
  %gis_ia = and i1 %gis_in0, %gis_in1
  %gis_ib = and i1 %gis_in2, %gis_in3
  %gis_inst = and i1 %gis_ia, %gis_ib
  br i1 %gis_inst, label %g_inst, label %g_chk

g_inst:
  %ginstp = getelementptr %struct.PbrtInstance, ptr %instances, i64 %gtid64
  %gi_ok = call i32 @inst_intersect_p(ptr %ginstp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  br label %g_chk

g_chk:
  %gok = phi i32 [ %gta_ok, %g_tri_alpha ], [ %gt_ok, %g_tri_std ], [ %gs_ok, %g_sh_std ], [ %gc_ok, %g_cv_run ], [ %gi_ok, %g_inst ], [ 0, %g_chk_inst ]
  %gok_b = icmp ne i32 %gok, 0
  br i1 %gok_b, label %ret1, label %gen_cont

gen_cont:
  %gi1 = add i32 %gi, 1
  %gmore = icmp slt i32 %gi1, %gend
  br i1 %gmore, label %gen_loop, label %ret0

ret1:
  ret i32 1
ret0:
  ret i32 0
}

; ============================================================================
; Eight-wide traversal with a shared opaque and alpha triangle path.
; ============================================================================

@mbvh8_oom = private unnamed_addr constant [44 x i8] c"Out of memory growing MBVH8 traversal stack\00"

; Only the inline array has capacity 128. Each doubling owns an lml buffer.
define internal void @mbvh8_stack_release(ptr %base, i64 %cap) nounwind alwaysinline {
entry:
  %heap = icmp ne i64 %cap, 128
  br i1 %heap, label %release, label %done, !prof !0
release:
  call void @lml_free(ptr %base)
  br label %done
done:
  ret void
}

define internal ptr @mbvh8_stack_grow(ptr %old, i64 %cap, i64 %sp, i64 %stride) nounwind cold noinline {
entry:
  ; Even seven pending siblings per i32 node fit in i64 byte counts.
  %next = shl nuw i64 %cap, 1
  %bytes = mul nuw i64 %next, %stride
  %new = call ptr @lml_alloc(i64 %bytes)
  %failed = icmp eq ptr %new, null
  br i1 %failed, label %oom, label %copy
oom:
  ; A partial traversal would silently bias the image.
  call void @mbvh8_stack_release(ptr %old, i64 %cap)
  call void @pbrt_error_exit(ptr @mbvh8_oom)
  unreachable
copy:
  %live = mul nuw i64 %sp, %stride
  call void @llvm.memcpy.p0.p0.i64(ptr %new, ptr %old, i64 %live, i1 false)
  call void @mbvh8_stack_release(ptr %old, i64 %cap)
  ret ptr %new
}

; Reserve once per multi-hit node before any specialized push sequence.
; The pointer and capacity slots stay local to the inlined traversal.
define internal ptr @mbvh8_stack_reserve(ptr %base_p, ptr %cap_p, i64 %sp, i64 %stride) nounwind alwaysinline {
entry:
  %base = load ptr, ptr %base_p, align 8
  %cap = load i64, ptr %cap_p, align 8
  %need = add nuw i64 %sp, 8
  %overflow = icmp ugt i64 %need, %cap
  br i1 %overflow, label %grow, label %ready, !prof !0
grow:
  %new = call ptr @mbvh8_stack_grow(ptr %base, i64 %cap, i64 %sp, i64 %stride)
  %next = shl nuw i64 %cap, 1
  store ptr %new, ptr %base_p, align 8
  store i64 %next, ptr %cap_p, align 8
  ret ptr %new
ready:
  ret ptr %base
}

define internal void @materialize_tri(ptr captures(none) %bvh, ptr captures(none) %pack, ptr captures(none) %hit_state, %struct.Vec3f %rd, float %t, ptr captures(none) %out_si) nounwind {
entry:
  %f4_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %meshes_fin = load ptr, ptr %f4_fin, align 8
  %hs_mid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 3
  %hs_tid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 4
  %hs_b0_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %hs_b1_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 6
  %hs_b2_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 7
  %wmid = load i32, ptr %hs_mid_f, align 4
  %wtid = load i32, ptr %hs_tid_f, align 4
  %wb0 = load float, ptr %hs_b0_f, align 4
  %wb1 = load float, ptr %hs_b1_f, align 4
  %wb2 = load float, ptr %hs_b2_f, align 4
  %wmid64 = sext i32 %wmid to i64
  %wmesh = getelementptr inbounds %struct.PbrtTriMesh, ptr %meshes_fin, i64 %wmid64
  %pp = getelementptr inbounds %struct.PbrtTriMesh, ptr %wmesh, i64 0, i32 2
  %positions = load ptr, ptr %pp, align 8
  %compact = icmp eq ptr %positions, null
  br i1 %compact, label %packed, label %fill

packed:
  %block_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 18
  %lane_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 19
  %id = load i32, ptr %block_p, align 4
  %lane = load i32, ptr %lane_p, align 4
  %alpha = icmp slt i32 %id, 0
  %inv_id = xor i32 %id, -1
  %bi = select i1 %alpha, i32 %inv_id, i32 %id
  %opaque_p = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %alpha_p = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %blocks_p = select i1 %alpha, ptr %alpha_p, ptr %opaque_p
  %blocks = load ptr, ptr %blocks_p, align 8
  %p0x = getelementptr inbounds %struct.Tri8Verts, ptr %blocks, i32 %bi, i32 0, i32 0, i32 %lane
  br label %fill

fill:
  %lane_p0x = phi ptr [ null, %entry ], [ %p0x, %packed ]
  call void @pbrt_tri_fill_si_lane(ptr %wmesh, i32 %wmid, i32 %wtid, %struct.Vec3f %rd, float %t, float %wb0, float %wb1, float %wb2, ptr %out_si, ptr %lane_p0x)
  ret void
}

define internal i32 @finish_hit(ptr %bvh, ptr %pack, ptr %hit_state, %struct.Vec3f %ro, %struct.Vec3f %rd, float %pop_cur_tm, ptr %out_si) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %hs_wk_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_ht_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %fin_wk = load i32, ptr %hs_wk_p, align 4
  %is_wtri = icmp eq i32 %fin_wk, 1
  br i1 %is_wtri, label %build_tri_si, label %chk_wcv

build_tri_si:
  call void @materialize_tri(ptr %bvh, ptr %pack, ptr %hit_state, %struct.Vec3f %rd, float %pop_cur_tm, ptr %out_si)
  ret i32 1

chk_wcv:
  %is_wcv = icmp eq i32 %fin_wk, 2
  br i1 %is_wcv, label %build_cv_si, label %chk_wblp

build_cv_si:
  %f9_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_fin = load ptr, ptr %f9_fin, align 8
  %hs_cid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  %wcid = load i32, ptr %hs_cid_f, align 4
  %wcs = load float, ptr %hs_s_f, align 4
  %wcv = load float, ptr %hs_v_f, align 4
  %wchw = load float, ptr %hs_hw_f, align 4
  %wcnh = load %struct.Vec3f, ptr %hs_nh_f, align 4
  %wcid64 = sext i32 %wcid to i64
  %wcvp = call ptr @pbrt_curve_resolve(ptr %curves_fin, i64 %wcid64, ptr %resolved_curve)
  %wc_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %wc_local = load float, ptr %wc_local_p, align 4
  call void @pbrt_curve_fill_si(ptr %wcvp, i32 %wcid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %pop_cur_tm, float %wc_local, float %wcs, float %wcv, float %wchw, %struct.Vec3f %wcnh, ptr %out_si)
  ret i32 1

chk_wblp:
  %is_wblp = icmp eq i32 %fin_wk, 3
  br i1 %is_wblp, label %build_blp_si, label %ret_hit

build_blp_si:
  %f7_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_fin = load ptr, ptr %f7_fin, align 8
  %hs_sid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %wsid = load i32, ptr %hs_sid_f, align 4
  %wbu = load float, ptr %hs_bu_f, align 4
  %wbv = load float, ptr %hs_bv_f, align 4
  %wsid64 = sext i32 %wsid to i64
  %wshp = getelementptr inbounds %struct.PbrtShape, ptr %shapes_fin, i64 %wsid64
  call void @pbrt_bilinear_fill_si(ptr %wshp, i32 %wsid, %struct.Vec3f %rd, float %pop_cur_tm, float %wbu, float %wbv, ptr %out_si)
  ret i32 1

ret_hit:
  %fin_hit = load i32, ptr %hs_ht_p, align 4
  ret i32 %fin_hit
}

; Kd leaf entries index the common primitive table. The generic one-entry
; leaf path applies the same alpha and instance rules as an ordinary BVH.
define internal i32 @kd_query(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time) nounwind {
entry:
  %todo = alloca [64 x %struct.KdTodo], align 8
  %hit_state = alloca %struct.MBVH8HitState, align 16
  %cv_prep = alloca %struct.CurveRayPrep, align 16
  %shadow = icmp eq ptr %out_si, null
  %pack = load ptr, ptr %bvh, align 8
  %f11 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %kd = load ptr, ptr %f11, align 8
  %kf0 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %kf3 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %kf8 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 8
  %nodes = load ptr, ptr %kf0, align 8
  %pidxs = load ptr, ptr %kf3, align 8
  %wb = load %struct.Bounds3f, ptr %kf8, align 4
  %range = call { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f %wb, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, i1 true)
  %accept = extractvalue { float, float, i1 } %range, 2
  br i1 %accept, label %init_trav, label %ret0

init_trav:
  %rt0 = extractvalue { float, float, i1 } %range, 0
  %rt1 = extractvalue { float, float, i1 } %range, 1
  %kind_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hit_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %origin_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %dir_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  %cv_origin_p = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cv_dir_p = getelementptr %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  store float %tmax_in, ptr %hit_state, align 4
  store i32 0, ptr %kind_p, align 4
  store i32 0, ptr %hit_p, align 4
  %orig = select i1 %shadow, ptr %cv_origin_p, ptr %origin_p
  %dir = select i1 %shadow, ptr %cv_dir_p, ptr %dir_p
  store %struct.Vec3f %ro, ptr %orig, align 4
  store %struct.Vec3f %rd, ptr %dir, align 4
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2
  %ix = fdiv float 1.0, %dx
  %iy = fdiv float 1.0, %dy
  %iz = fdiv float 1.0, %dz
  %inv_d = call %struct.Vec3f @pbrt_vec3_make(float %ix, float %iy, float %iz)
  br label %trav_loop

trav_loop:
  %node_i = phi i32 [ 0, %init_trav ], [ %next_n, %descend ], [ %pop_n, %pop_ok ]
  %tmin = phi float [ %rt0, %init_trav ], [ %next_tmin, %descend ], [ %pop_t0, %pop_ok ]
  %tmax = phi float [ %rt1, %init_trav ], [ %next_tmax, %descend ], [ %pop_t1, %pop_ok ]
  %sp = phi i32 [ 0, %init_trav ], [ %sp_desc, %descend ], [ %sp_pop, %pop_ok ]

  %best_t = load float, ptr %hit_state, align 4
  %past = fcmp ugt float %tmin, %best_t
  ; On a split plane the stack can hold overlapping intervals. A far
  ; child can precede a closer coplanar sibling.
  br i1 %past, label %pop_stack, label %load_node

load_node:
  %ni64 = sext i32 %node_i to i64
  %nd = getelementptr %struct.KdNode, ptr %nodes, i64 %ni64
  %f_fl = getelementptr %struct.KdNode, ptr %nd, i64 0, i32 0
  %f_sp = getelementptr %struct.KdNode, ptr %nd, i64 0, i32 1
  %fl = load i32, ptr %f_fl, align 4
  %sp_f = load float, ptr %f_sp, align 4
  %ax = and i32 %fl, 3
  %is_leaf = icmp eq i32 %ax, 3
  br i1 %is_leaf, label %do_leaf, label %do_int

do_int:
  %above = lshr i32 %fl, 2
  %below = add i32 %node_i, 1
  %o_ax = call float @v3_axis(%struct.Vec3f %ro, i32 %ax)
  %d_ax = call float @v3_axis(%struct.Vec3f %rd, i32 %ax)
  %id_ax = call float @v3_axis(%struct.Vec3f %inv_d, i32 %ax)
  %dif_s = fsub float %sp_f, %o_ax
  %parallel = fcmp oeq float %d_ax, 0.0
  %mag = call float @llvm.fabs.f32(float %id_ax)
  %inf = fcmp oeq float %mag, f0x7F800000
  br i1 %inf, label %slow, label %fast
slow:
  %denom = select i1 %parallel, float 1.0, float %d_ax
  %div = fdiv float %dif_s, %denom
  %safe = select i1 %parallel, float 0.0, float %div
  br label %classify
fast:
  %mul = fmul float %dif_s, %id_ax
  br label %classify
classify:
  %tplane = phi float [ %safe, %slow ], [ %mul, %fast ]

  %o_lt = fcmp olt float %o_ax, %sp_f
  %o_eq = fcmp oeq float %o_ax, %sp_f
  %d_le0 = fcmp ole float %d_ax, 0.0
  %eq_bl = and i1 %o_eq, %d_le0
  %bfirst = or i1 %o_lt, %eq_bl
  %c_first = select i1 %bfirst, i32 %below, i32 %above
  %c_second = select i1 %bfirst, i32 %above, i32 %below

  ; A parallel ray lying on the plane keeps the full interval on both sides.
  %on_split = and i1 %parallel, %o_eq
  %not_split = xor i1 %on_split, true
  %second_min = select i1 %on_split, float %tmin, float %tplane
  %first_max = select i1 %on_split, float %tmax, float %tplane
  %tp_gt = fcmp ogt float %tplane, %tmax
  %tp_le0 = fcmp ule float %tplane, 0.0
  %outside = or i1 %tp_gt, %tp_le0
  %only_first = and i1 %outside, %not_split
  br i1 %only_first, label %go_first, label %chk_second
go_first:
  br label %descend

chk_second:
  %past_split = fcmp olt float %tplane, %tmin
  %only_second = and i1 %past_split, %not_split
  br i1 %only_second, label %go_second, label %push_second
go_second:
  br label %descend

push_second:
  %can_push = icmp slt i32 %sp, 64
  br i1 %can_push, label %do_push, label %descend
do_push:
  %sp64 = sext i32 %sp to i64
  %td_p = getelementptr [64 x %struct.KdTodo], ptr %todo, i64 0, i64 %sp64
  %td0 = getelementptr %struct.KdTodo, ptr %td_p, i64 0, i32 0
  %td1 = getelementptr %struct.KdTodo, ptr %td_p, i64 0, i32 1
  %td2 = getelementptr %struct.KdTodo, ptr %td_p, i64 0, i32 2
  store i32 %c_second, ptr %td0, align 4
  store float %second_min, ptr %td1, align 4
  store float %tmax, ptr %td2, align 4
  %sp1 = add i32 %sp, 1
  br label %descend

descend:
  %next_n = phi i32 [ %c_first, %go_first ], [ %c_second, %go_second ], [ %c_first, %push_second ], [ %c_first, %do_push ]
  %next_tmin = phi float [ %tmin, %go_first ], [ %tmin, %go_second ], [ %tmin, %push_second ], [ %tmin, %do_push ]
  %next_tmax = phi float [ %tmax, %go_first ], [ %tmax, %go_second ], [ %first_max, %push_second ], [ %first_max, %do_push ]
  %sp_desc = phi i32 [ %sp, %go_first ], [ %sp, %go_second ], [ %sp, %push_second ], [ %sp1, %do_push ]
  br label %trav_loop

do_leaf:
  %np_l = lshr i32 %fl, 2
  %first_i = bitcast float %sp_f to i32
  br label %leaf_loop

leaf_loop:
  %li = phi i32 [ 0, %do_leaf ], [ %li1, %leaf_next ]
  %ldone = icmp sge i32 %li, %np_l
  br i1 %ldone, label %pop_stack, label %leaf_step

leaf_step:
  %idx_l = add i32 %first_i, %li
  %il64 = sext i32 %idx_l to i64
  %pid_ptr = getelementptr i32, ptr %pidxs, i64 %il64
  %pid = load i32, ptr %pid_ptr, align 4
  br i1 %shadow, label %query_p, label %query
query_p:
  %any = call i32 @mbvh8_leaf_ext_p_cold(i32 %pid, i32 32769, ptr %bvh, ptr %pack, float %tmax_in, ptr %cv_prep, float %ray_time)
  %found = icmp ne i32 %any, 0
  br i1 %found, label %ret1, label %leaf_next
query:
  call void @mbvh8_leaf_ext_cold(i32 %pid, i32 32769, ptr %bvh, ptr %pack, ptr %hit_state, ptr %out_si, float %ray_time)
  br label %leaf_next
leaf_next:
  %li1 = add i32 %li, 1
  br label %leaf_loop

pop_stack:
  %empty_s = icmp sle i32 %sp, 0
  br i1 %empty_s, label %done_leaf, label %pop_ok
pop_ok:
  %sp_pop = sub i32 %sp, 1
  %spp64 = sext i32 %sp_pop to i64
  %ptd = getelementptr [64 x %struct.KdTodo], ptr %todo, i64 0, i64 %spp64
  %pt0 = getelementptr %struct.KdTodo, ptr %ptd, i64 0, i32 0
  %pt1 = getelementptr %struct.KdTodo, ptr %ptd, i64 0, i32 1
  %pt2 = getelementptr %struct.KdTodo, ptr %ptd, i64 0, i32 2
  %pop_n = load i32, ptr %pt0, align 4
  %pop_t0 = load float, ptr %pt1, align 4
  %pop_t1 = load float, ptr %pt2, align 4
  br label %trav_loop

done_leaf:
  br i1 %shadow, label %ret0, label %finish
finish:
  %limit = load float, ptr %hit_state, align 4
  %result = call i32 @finish_hit(ptr %bvh, ptr %pack, ptr %hit_state, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr %out_si)
  ret i32 %result
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define internal i32 @mbvh8_intersect_tri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind noinline {
entry:
  %stack_p = alloca ptr, align 8
  %cap_p = alloca i64, align 8
  %inline_stk = alloca [128 x %struct.MBVH8StackEntry], align 16
  %hit_state = alloca %struct.MBVH8HitState, align 16
  store ptr %inline_stk, ptr %stack_p, align 8
  store i64 128, ptr %cap_p, align 8

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %pk5 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %pk15 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %mbvh_nodes = load ptr, ptr %pk1, align 8
  %tri8_verts = load ptr, ptr %pk5, align 8
  %alpha_verts = load ptr, ptr %pk15, align 8


  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %az = call float @llvm.fabs.f32(float %dz)
  %x_gt_y = fcmp ogt float %ax, %ay
  %x_gt_z = fcmp ogt float %ax, %az
  %y_gt_z = fcmp ogt float %ay, %az
  %kz_x = select i1 %x_gt_z, i32 0, i32 2
  %kz_y = select i1 %y_gt_z, i32 1, i32 2
  %kz32 = select i1 %x_gt_y, i32 %kz_x, i32 %kz_y
  %kx0 = add nuw nsw i32 %kz32, 1
  %kx_eq3 = icmp eq i32 %kx0, 3
  %kx_f = select i1 %kx_eq3, i32 0, i32 %kx0
  %ky0 = add nuw nsw i32 %kx_f, 1
  %ky_eq3 = icmp eq i32 %ky0, 3
  %ky_f = select i1 %ky_eq3, i32 0, i32 %ky0
  %ky_sh = shl nuw nsw i32 %ky_f, 2
  %kz_sh = shl nuw nsw i32 %kz32, 4
  %kxy_p = or disjoint i32 %kx_f, %ky_sh
  %kxyz = or disjoint i32 %kxy_p, %kz_sh
  %rdx_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kx_f)
  %rdy_t = call float @v3_axis(%struct.Vec3f %rd, i32 %ky_f)
  %rdz_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kz32)
  %ox_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kx_f)
  %oy_t = call float @v3_axis(%struct.Vec3f %ro, i32 %ky_f)
  %oz_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kz32)
  ; Single 4-wide vdivps for (1/dx, 1/dy, 1/dz, 1/rdz_t) instead of 4 scalar vdivss!
  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float %rdz_t, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  ; IntersectTriangle divides the two shears directly; only z uses 1/dz.
  %sx_t = fdiv float %rdx_t, %rdz_t
  %sy_t = fdiv float %rdy_t, %rdz_t
  %nsx_t = fneg float %sx_t
  %nsy_t = fneg float %sy_t
  %vox = call <8 x float> @splat8(float %ox_t)
  %voy = call <8 x float> @splat8(float %oy_t)
  %voz = call <8 x float> @splat8(float %oz_t)
  %vnsx = call <8 x float> @splat8(float %nsx_t)
  %vnsy = call <8 x float> @splat8(float %nsy_t)
  br label %prep_slab

prep_slab:
  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  ; Fall back to exact AA/huge-inv_d path if |inv_d| >= 2^59 (~5.76e17) or NaN
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %hs_tm_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_ht_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_rl_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 13
  %hs_ro_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rd_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  ; Defer hs_rl/hs_ro/hs_rd/hs_tm stores until alpha or cold ext leaf; keep cur_tm in SSA register!
  store i32 0, ptr %hs_wk_p, align 4
  store i32 0, ptr %hs_ht_p, align 4
  br label %dispatch

dispatch:
  %cur_idx = phi i32 [ 0, %prep_slab ], [ %next_idx, %visit_next ], [ %pop_idx, %pop_ok ]
  %cur_meta = phi i32 [ 1, %prep_slab ], [ %next_meta, %visit_next ], [ %pop_meta, %pop_ok ]
  %sp = phi i64 [ 0, %prep_slab ], [ %sp_after, %visit_next ], [ %sp_popped, %pop_ok ]
  %cur_tm = phi float [ %tmax_in, %prep_slab ], [ %cur_tm, %visit_next ], [ %pop_cur_tm, %pop_ok ]
  %hs_ray_init = phi i1 [ false, %prep_slab ], [ %hs_ray_init, %visit_next ], [ %pop_ray_init, %pop_ok ]

  %is_int = icmp eq i32 %cur_meta, 1
  br i1 %is_int, label %do_int, label %chk_t8_leaf

do_int:
  %cur64 = sext i32 %cur_idx to i64
  %mnode = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 %cur64
  %sr = call %struct.SlabRes @mbvh8_slab_test(ptr %mnode, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %cur_tm)
  %mask = extractvalue %struct.SlabRes %sr, 0
  %slab_t0 = extractvalue %struct.SlabRes %sr, 1
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %pop_loop, label %has_hits

has_hits:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %opposite = xor i32 %signs, 7
  %order = call i64 @active_children(ptr %mnode, i8 %mask, i32 %opposite)
  %single = icmp ule i64 %order, 255
  br i1 %single, label %visit_next, label %reserve
reserve:
  %stk = call ptr @mbvh8_stack_reserve(ptr %stack_p, ptr %cap_p, i64 %sp, i64 ptrtoint (ptr getelementptr (%struct.MBVH8StackEntry, ptr null, i64 1) to i64))
  br label %push
push:
  %queue = phi i64 [ %order, %reserve ], [ %rest, %push ]
  %position = phi i64 [ %sp, %reserve ], [ %inc, %push ]
  %bit = trunc i64 %queue to i8
  %id8 = call i8 @llvm.cttz.i8(i8 %bit, i1 true)
  %lane = zext i8 %id8 to i64
  %ip = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %lane
  %mp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %lane
  %index = load i32, ptr %ip, align 4
  %meta16 = load i16, ptr %mp, align 2
  %meta = zext i16 %meta16 to i32
  %dest = getelementptr %struct.MBVH8StackEntry, ptr %stk, i64 %position
  %md = getelementptr %struct.MBVH8StackEntry, ptr %dest, i64 0, i32 1
  store i32 %index, ptr %dest, align 4
  store i32 %meta, ptr %md, align 4
  %near = extractelement <8 x float> %slab_t0, i64 %lane
  %td = getelementptr %struct.MBVH8StackEntry, ptr %dest, i64 0, i32 2
  store float %near, ptr %td, align 4
  %rest = lshr i64 %queue, 8
  %inc = add i64 %position, 1
  %last = icmp ule i64 %rest, 255
  br i1 %last, label %visit_next, label %push
visit_next:
  %first = phi i64 [ %order, %has_hits ], [ %rest, %push ]
  %sp_after = phi i64 [ %sp, %has_hits ], [ %inc, %push ]
  %one = trunc i64 %first to i8
  %first8 = call i8 @llvm.cttz.i8(i8 %one, i1 true)
  %first_i = zext i8 %first8 to i64
  %fp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %first_i
  %fm = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %first_i
  %next_idx = load i32, ptr %fp, align 4
  %first_meta = load i16, ptr %fm, align 2
  %next_meta = zext i16 %first_meta to i32
  br label %dispatch

; --- Leaf dispatch: opaque (2..16383) & alpha (16384..32767) Tri8Verts BOTH hot inline; >=32768 outlined cold ---
chk_t8_leaf:
  %is_cold_leaf = icmp sge i32 %cur_meta, 32768
  br i1 %is_cold_leaf, label %do_ext_leaf, label %do_t8, !prof !0

do_t8:
  %kx_t8 = and i32 %kxyz, 3
  %ky_t8s = lshr i32 %kxyz, 2
  %ky_t8 = and i32 %ky_t8s, 3
  %kz_t8s = lshr i32 %kxyz, 4
  %kz_t8 = and i32 %kz_t8s, 3
  %kx_u = zext nneg i32 %kx_t8 to i64
  %ky_u = zext nneg i32 %ky_t8 to i64
  %kz_u = zext nneg i32 %kz_t8 to i64
  %is_alpha = icmp sge i32 %cur_meta, 16384
  %already = load i32, ptr %hs_ht_p, align 4
  %initial_leaf = icmp eq i32 %already, 0
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %cur_idx, i32 %cur_meta, %struct.Vec3f %ro, %struct.Vec3f %rd, float %cur_tm, i1 %initial_leaf)
  %first_packet = extractvalue %struct.LeafRange %range, 0
  %n_tris = extractvalue %struct.LeafRange %range, 1
  %verts_arr = select i1 %is_alpha, ptr %alpha_verts, ptr %tri8_verts
  %t8_ray_init_f = or i1 %hs_ray_init, %is_alpha
  %not_ri_t8 = xor i1 %hs_ray_init, true
  %need_ri_t8 = and i1 %is_alpha, %not_ri_t8
  br i1 %need_ri_t8, label %init_hs_t8, label %t8_loop, !prof !0

init_hs_t8:
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  br label %t8_loop

t8_loop:
  %bi = phi i32 [ %first_packet, %do_t8 ], [ %first_packet, %init_hs_t8 ], [ %bi1, %run_t8 ]
  %rem = phi i32 [ %n_tris, %do_t8 ], [ %n_tris, %init_hs_t8 ], [ %rem_n, %run_t8 ]
  %t8_tm = phi float [ %cur_tm, %do_t8 ], [ %cur_tm, %init_hs_t8 ], [ %t8_tm_n, %run_t8 ]
  %has_next = icmp sgt i32 %rem, 8
  %sh_cnt = select i1 %has_next, i32 8, i32 %rem
  %vm_hi = shl nuw nsw i32 1, %sh_cnt
  %vm_32 = sub nsw i32 %vm_hi, 1
  %vm8 = trunc i32 %vm_32 to i8
  %bi1 = add nsw i32 %bi, 1
  br i1 %has_next, label %pf_next_t8, label %run_t8, !prof !0

pf_next_t8:
  %bi1_64 = sext i32 %bi1 to i64
  %pf_t8p = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi1_64
  call void @llvm.prefetch.p0(ptr %pf_t8p, i32 0, i32 3, i32 1)
  %pf_t8p1 = getelementptr inbounds i8, ptr %pf_t8p, i64 64
  call void @llvm.prefetch.p0(ptr %pf_t8p1, i32 0, i32 3, i32 1)
  br label %run_t8

run_t8:
  %bi64 = sext i32 %bi to i64
  %blkp = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi64
  %t8_tm_n = call float @tri8_test_closest(ptr %blkp, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx_u, i64 %ky_u, i64 %kz_u, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %t8_tm, ptr %pack, ptr %bvh, ptr %hit_state)
  %rem_n = sub nsw i32 %rem, 8
  br i1 %has_next, label %t8_loop, label %pop_loop

do_ext_leaf:
  br i1 %hs_ray_init, label %call_ext_leaf, label %init_hs_ext

init_hs_ext:
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  store float %cur_tm, ptr %hs_tm_p, align 4
  call void @mbvh8_leaf_ext_cold(i32 %cur_idx, i32 %cur_meta, ptr %bvh, ptr %pack, ptr %hit_state, ptr %out_si, float %ray_time)
  %ext_tm = load float, ptr %hs_tm_p, align 4
  br label %pop_loop

; --- Pop with tMin occlusion pruning (12B AoS entry = 1 cache line, cur_tm in XMM register!) ---
pop_loop:
  %psp = phi i64 [ %sp, %do_int ], [ %sp, %run_t8 ], [ %sp, %call_ext_leaf ], [ %sp_popped, %pop_try ]
  %pop_cur_tm = phi float [ %cur_tm, %do_int ], [ %t8_tm_n, %run_t8 ], [ %ext_tm, %call_ext_leaf ], [ %pop_cur_tm, %pop_try ]
  %pop_ray_init = phi i1 [ %hs_ray_init, %do_int ], [ %t8_ray_init_f, %run_t8 ], [ true, %call_ext_leaf ], [ %pop_ray_init, %pop_try ]
  %s_empty = icmp sle i64 %psp, 0
  br i1 %s_empty, label %finish, label %pop_try

pop_try:
  %sp_popped = sub nsw i64 %psp, 1
  %pop_base = load ptr, ptr %stack_p, align 8
  %pop_ent = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_base, i64 %sp_popped
  %pop_tp = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 2
  %pop_t = load float, ptr %pop_tp, align 4
  %pruned = fcmp ogt float %pop_t, %pop_cur_tm
  br i1 %pruned, label %pop_loop, label %pop_ok

pop_ok:
  %pop_ip = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 0
  %pop_mp = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 1
  %pop_idx = load i32, ptr %pop_ip, align 4
  %pop_meta = load i32, ptr %pop_mp, align 4
  br label %dispatch

finish:
  %final_stk = load ptr, ptr %stack_p, align 8
  %final_cap = load i64, ptr %cap_p, align 8
  call void @mbvh8_stack_release(ptr %final_stk, i64 %final_cap)
  %result = call i32 @finish_hit(ptr %bvh, ptr %pack, ptr %hit_state, %struct.Vec3f %ro, %struct.Vec3f %rd, float %pop_cur_tm, ptr %out_si)
  ret i32 %result
}

; Shadow traversal follows the binary child order and stops at the first accepted hit.
define internal i32 @mbvh8_intersect_p_tri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind noinline {
entry:
  %stack_p = alloca ptr, align 8
  %cap_p = alloca i64, align 8
  %inline_stk = alloca [128 x %struct.MBVH8StackEntryP], align 16
  %cv_prep = alloca %struct.CurveRayPrep, align 16
  store ptr %inline_stk, ptr %stack_p, align 8
  store i64 128, ptr %cap_p, align 8

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %pk5 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %pk15 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %mbvh_nodes = load ptr, ptr %pk1, align 8
  %tri8_verts = load ptr, ptr %pk5, align 8
  %alpha_verts = load ptr, ptr %pk15, align 8


  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %az = call float @llvm.fabs.f32(float %dz)
  %x_gt_y = fcmp ogt float %ax, %ay
  %x_gt_z = fcmp ogt float %ax, %az
  %y_gt_z = fcmp ogt float %ay, %az
  %kz_x = select i1 %x_gt_z, i32 0, i32 2
  %kz_y = select i1 %y_gt_z, i32 1, i32 2
  %kz32 = select i1 %x_gt_y, i32 %kz_x, i32 %kz_y
  %kx0 = add nuw nsw i32 %kz32, 1
  %kx_eq3 = icmp eq i32 %kx0, 3
  %kx_f = select i1 %kx_eq3, i32 0, i32 %kx0
  %ky0 = add nuw nsw i32 %kx_f, 1
  %ky_eq3 = icmp eq i32 %ky0, 3
  %ky_f = select i1 %ky_eq3, i32 0, i32 %ky0
  %ky_sh = shl nuw nsw i32 %ky_f, 2
  %kz_sh = shl nuw nsw i32 %kz32, 4
  %kxy_p = or disjoint i32 %kx_f, %ky_sh
  %kxyz = or disjoint i32 %kxy_p, %kz_sh
  %rdx_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kx_f)
  %rdy_t = call float @v3_axis(%struct.Vec3f %rd, i32 %ky_f)
  %rdz_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kz32)
  %ox_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kx_f)
  %oy_t = call float @v3_axis(%struct.Vec3f %ro, i32 %ky_f)
  %oz_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kz32)
  ; Single 4-wide vdivps for (1/dx, 1/dy, 1/dz, 1/rdz_t) instead of 4 scalar vdivss!
  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float %rdz_t, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  ; IntersectTriangle divides the two shears directly; only z uses 1/dz.
  %sx_t = fdiv float %rdx_t, %rdz_t
  %sy_t = fdiv float %rdy_t, %rdz_t
  %nsx_t = fneg float %sx_t
  %nsy_t = fneg float %sy_t
  %vox = call <8 x float> @splat8(float %ox_t)
  %voy = call <8 x float> @splat8(float %oy_t)
  %voz = call <8 x float> @splat8(float %oz_t)
  %vnsx = call <8 x float> @splat8(float %nsx_t)
  %vnsy = call <8 x float> @splat8(float %nsy_t)
  br label %prep_slab

prep_slab:
  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  ; Defer cv_prep stores until alpha or cold ext leaf (0 stack writes on opaque shadow rays!)
  %cv_rl_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 0
  %cv_ro_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cv_rd_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %dispatch

dispatch:
  %cur_idx = phi i32 [ 0, %prep_slab ], [ %next_idx, %visit_next ], [ %pop_idx, %do_pop ]
  %cur_meta = phi i32 [ 1, %prep_slab ], [ %next_meta, %visit_next ], [ %pop_meta, %do_pop ]
  %sp = phi i64 [ 0, %prep_slab ], [ %sp_after, %visit_next ], [ %sp_popped, %do_pop ]
  %cv_init = phi i1 [ false, %prep_slab ], [ %cv_init, %visit_next ], [ %pop_cv_init, %do_pop ]

  %is_int = icmp eq i32 %cur_meta, 1
  br i1 %is_int, label %do_int, label %chk_t8_leaf

do_int:
  %cur64 = sext i32 %cur_idx to i64
  %mnode = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 %cur64
  %mask = call i8 @mbvh8_slab_test_p(ptr %mnode, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %pop, label %has_hits

has_hits:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %opposite = xor i32 %signs, 7
  %order = call i64 @active_children(ptr %mnode, i8 %mask, i32 %opposite)
  %single = icmp ule i64 %order, 255
  br i1 %single, label %visit_next, label %reserve
reserve:
  %stk = call ptr @mbvh8_stack_reserve(ptr %stack_p, ptr %cap_p, i64 %sp, i64 ptrtoint (ptr getelementptr (%struct.MBVH8StackEntryP, ptr null, i64 1) to i64))
  br label %push
push:
  %queue = phi i64 [ %order, %reserve ], [ %rest, %push ]
  %position = phi i64 [ %sp, %reserve ], [ %inc, %push ]
  %bit = trunc i64 %queue to i8
  %id8 = call i8 @llvm.cttz.i8(i8 %bit, i1 true)
  %lane = zext i8 %id8 to i64
  %ip = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %lane
  %mp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %lane
  %index = load i32, ptr %ip, align 4
  %meta16 = load i16, ptr %mp, align 2
  %meta = zext i16 %meta16 to i32
  %dest = getelementptr %struct.MBVH8StackEntryP, ptr %stk, i64 %position
  %md = getelementptr %struct.MBVH8StackEntryP, ptr %dest, i64 0, i32 1
  store i32 %index, ptr %dest, align 4
  store i32 %meta, ptr %md, align 4
  %rest = lshr i64 %queue, 8
  %inc = add i64 %position, 1
  %last = icmp ule i64 %rest, 255
  br i1 %last, label %visit_next, label %push
visit_next:
  %first = phi i64 [ %order, %has_hits ], [ %rest, %push ]
  %sp_after = phi i64 [ %sp, %has_hits ], [ %inc, %push ]
  %one = trunc i64 %first to i8
  %first8 = call i8 @llvm.cttz.i8(i8 %one, i1 true)
  %first_i = zext i8 %first8 to i64
  %fp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %first_i
  %fm = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %first_i
  %next_idx = load i32, ptr %fp, align 4
  %first_meta = load i16, ptr %fm, align 2
  %next_meta = zext i16 %first_meta to i32
  br label %dispatch

chk_t8_leaf:
  %is_cold_leaf = icmp sge i32 %cur_meta, 32768
  br i1 %is_cold_leaf, label %do_ext_leaf, label %do_t8, !prof !0

do_t8:
  %kx_t8 = and i32 %kxyz, 3
  %ky_t8s = lshr i32 %kxyz, 2
  %ky_t8 = and i32 %ky_t8s, 3
  %kz_t8s = lshr i32 %kxyz, 4
  %kz_t8 = and i32 %kz_t8s, 3
  %kx_u = zext nneg i32 %kx_t8 to i64
  %ky_u = zext nneg i32 %ky_t8 to i64
  %kz_u = zext nneg i32 %kz_t8 to i64
  %is_alpha = icmp sge i32 %cur_meta, 16384
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %cur_idx, i32 %cur_meta, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  %first_packet = extractvalue %struct.LeafRange %range, 0
  %n_tris = extractvalue %struct.LeafRange %range, 1
  %verts_arr = select i1 %is_alpha, ptr %alpha_verts, ptr %tri8_verts
  %t8_cv_init_f = or i1 %cv_init, %is_alpha
  %not_ci_t8 = xor i1 %cv_init, true
  %need_ci_t8 = and i1 %is_alpha, %not_ci_t8
  br i1 %need_ci_t8, label %init_cv_t8, label %t8_loop, !prof !0

init_cv_t8:
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %t8_loop

t8_loop:
  %bi = phi i32 [ %first_packet, %do_t8 ], [ %first_packet, %init_cv_t8 ], [ %bi1, %t8_cont ]
  %rem = phi i32 [ %n_tris, %do_t8 ], [ %n_tris, %init_cv_t8 ], [ %rem_n, %t8_cont ]
  %has_next = icmp sgt i32 %rem, 8
  %sh_cnt = select i1 %has_next, i32 8, i32 %rem
  %vm_hi = shl nuw nsw i32 1, %sh_cnt
  %vm_32 = sub nsw i32 %vm_hi, 1
  %vm8 = trunc i32 %vm_32 to i8
  %bi1 = add nsw i32 %bi, 1
  br i1 %has_next, label %pf_next_t8, label %run_t8, !prof !0

pf_next_t8:
  %bi1_64 = sext i32 %bi1 to i64
  %pf_t8p = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi1_64
  call void @llvm.prefetch.p0(ptr %pf_t8p, i32 0, i32 3, i32 1)
  %pf_t8p1 = getelementptr inbounds i8, ptr %pf_t8p, i64 64
  call void @llvm.prefetch.p0(ptr %pf_t8p1, i32 0, i32 3, i32 1)
  br label %run_t8

run_t8:
  %bi64 = sext i32 %bi to i64
  %blkp = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi64
  %gh = call i32 @tri8_test_any(ptr %blkp, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx_u, i64 %ky_u, i64 %kz_u, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %tmax, ptr %pack, ptr %bvh, ptr %cv_prep)
  %gh_b = icmp ne i32 %gh, 0
  br i1 %gh_b, label %ret1, label %t8_cont

t8_cont:
  %rem_n = sub nsw i32 %rem, 8
  br i1 %has_next, label %t8_loop, label %pop

do_ext_leaf:
  br i1 %cv_init, label %call_ext_leaf, label %init_cv_ext

init_cv_ext:
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  %eh = call i32 @mbvh8_leaf_ext_p_cold(i32 %cur_idx, i32 %cur_meta, ptr %bvh, ptr %pack, float %tmax, ptr %cv_prep, float %ray_time)
  %eh_b = icmp ne i32 %eh, 0
  br i1 %eh_b, label %ret1, label %pop

pop:
  %pop_cv_init = phi i1 [ %cv_init, %do_int ], [ %t8_cv_init_f, %t8_cont ], [ true, %call_ext_leaf ]
  %s_empty = icmp sle i64 %sp, 0
  br i1 %s_empty, label %ret0, label %do_pop

do_pop:
  %sp_popped = sub nsw i64 %sp, 1
  %pop_base = load ptr, ptr %stack_p, align 8
  %pop_ent = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_base, i64 %sp_popped
  %pi_p = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_ent, i64 0, i32 0
  %pm_p = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_ent, i64 0, i32 1
  %pop_idx = load i32, ptr %pi_p, align 4
  %pop_meta = load i32, ptr %pm_p, align 4
  br label %dispatch

ret1:
  br label %finish
ret0:
  br label %finish
finish:
  %result = phi i32 [ 1, %ret1 ], [ 0, %ret0 ]
  %final_stk = load ptr, ptr %stack_p, align 8
  %final_cap = load i64, ptr %cap_p, align 8
  call void @mbvh8_stack_release(ptr %final_stk, i64 %final_cap)
  ret i32 %result
}

; ============================================================================
; Specialized Capability-Flag Traversals (LL4 + Section 3.3):
;   1. Stackless leaf-only wide root (triangle-free & triangle-enabled)
;   2. Triangle-free multi-level CWBVH8 (e.g. Hair / Curves / BLPs — 0 tri prep, 5 more free YMMs)
;   3. Thin cap_flags dispatchers for closest-hit & shadow rays
; ============================================================================

; Stackless closest-hit traversal for leaf-only triangle-free wide root (e.g. Disney Cloud)
define internal i32 @mbvh8_intersect_leaf_root_notri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind noinline {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %hit_state = alloca %struct.MBVH8HitState, align 16

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %sr = call %struct.SlabRes @mbvh8_slab_test(ptr %mbvh_nodes, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax_in)
  %mask = extractvalue %struct.SlabRes %sr, 0
  %slab_t0 = extractvalue %struct.SlabRes %sr, 1
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %ret_miss, label %init_hs

ret_miss:
  ret i32 0

init_hs:
  %hs_tm_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_ht_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_rl_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 13
  %hs_ro_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rd_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  store i32 0, ptr %hs_wk_p, align 4
  store i32 0, ptr %hs_ht_p, align 4
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4

  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @active_children(ptr %mbvh_nodes, i8 %mask, i32 %signs)
  br label %visit_loop

visit_loop:
  %queue = phi i64 [ %order, %init_hs ], [ %rest, %visit_body ], [ %rest, %visit_chk ]
  %cur_tm = phi float [ %tmax_in, %init_hs ], [ %next_tm, %visit_body ], [ %cur_tm, %visit_chk ]
  %done = icmp eq i64 %queue, 0
  br i1 %done, label %finish, label %visit_chk
visit_chk:
  %first = trunc i64 %queue to i8
  %rest = lshr i64 %queue, 8
  %id = call i8 @llvm.cttz.i8(i8 %first, i1 true)
  %vl = zext i8 %id to i64
  %vt = extractelement <8 x float> %slab_t0, i64 %vl
  %pruned = fcmp ogt float %vt, %cur_tm
  br i1 %pruned, label %visit_loop, label %visit_body
visit_body:
  %ci_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 7, i64 %vl
  %cm_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 8, i64 %vl
  %ci = load i32, ptr %ci_p, align 4
  %cm16 = load i16, ptr %cm_p, align 2
  %cm = zext i16 %cm16 to i32
  store float %cur_tm, ptr %hs_tm_p, align 4
  call void @mbvh8_leaf_ext_cold(i32 %ci, i32 %cm, ptr %bvh, ptr %pack, ptr %hit_state, ptr %out_si, float %ray_time)
  %next_tm = load float, ptr %hs_tm_p, align 4
  br label %visit_loop

finish:
  %fin_tm = phi float [ %cur_tm, %visit_loop ]
  %fin_wk = load i32, ptr %hs_wk_p, align 4
  %is_wcv = icmp eq i32 %fin_wk, 2
  br i1 %is_wcv, label %build_cv_si, label %chk_wblp

build_cv_si:
  %f9_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_fin = load ptr, ptr %f9_fin, align 8
  %hs_cid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  %hs_cd_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 15
  %wcid = load i32, ptr %hs_cid_f, align 4
  %wcs = load float, ptr %hs_s_f, align 4
  %wcv = load float, ptr %hs_v_f, align 4
  %wchw = load float, ptr %hs_hw_f, align 4
  %wcnh = load %struct.Vec3f, ptr %hs_nh_f, align 4
  %wcdir = load %struct.Vec3f, ptr %hs_cd_f, align 4
  %wcid64 = sext i32 %wcid to i64
  %wcvp = call ptr @pbrt_curve_resolve(ptr %curves_fin, i64 %wcid64, ptr %resolved_curve)
  %wc_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %wc_local = load float, ptr %wc_local_p, align 4
  call void @pbrt_curve_fill_si(ptr %wcvp, i32 %wcid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %fin_tm, float %wc_local, float %wcs, float %wcv, float %wchw, %struct.Vec3f %wcnh, ptr %out_si)
  ret i32 1

chk_wblp:
  %is_wblp = icmp eq i32 %fin_wk, 3
  br i1 %is_wblp, label %build_blp_si, label %ret_hit

build_blp_si:
  %f7_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_fin = load ptr, ptr %f7_fin, align 8
  %hs_sid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %wsid = load i32, ptr %hs_sid_f, align 4
  %wbu = load float, ptr %hs_bu_f, align 4
  %wbv = load float, ptr %hs_bv_f, align 4
  %wsid64 = sext i32 %wsid to i64
  %wshp = getelementptr inbounds %struct.PbrtShape, ptr %shapes_fin, i64 %wsid64
  call void @pbrt_bilinear_fill_si(ptr %wshp, i32 %wsid, %struct.Vec3f %rd, float %fin_tm, float %wbu, float %wbv, ptr %out_si)
  ret i32 1

ret_hit:
  %fin_hit = load i32, ptr %hs_ht_p, align 4
  ret i32 %fin_hit
}

; Stackless shadow traversal for leaf-only triangle-free wide root (zero stack, zero tri prep!)
define internal i32 @mbvh8_intersect_p_leaf_root_notri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind noinline {
entry:
  %cv_prep = alloca %struct.CurveRayPrep, align 16
  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %mask = call i8 @mbvh8_slab_test_p(ptr %mbvh_nodes, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %ret0, label %prep_cv

prep_cv:
  %cv_rl_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 0
  %cv_ro_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cv_rd_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @active_children(ptr %mbvh_nodes, i8 %mask, i32 %signs)
  br label %loop

loop:
  %queue = phi i64 [ %order, %prep_cv ], [ %m_n, %next ]
  %m = trunc i64 %queue to i8
  %l8 = call i8 @llvm.cttz.i8(i8 %m, i1 true)
  %l64 = zext i8 %l8 to i64
  %ci_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 7, i64 %l64
  %cm_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 8, i64 %l64
  %ci = load i32, ptr %ci_p, align 4
  %cm16 = load i16, ptr %cm_p, align 2
  %cm = zext i16 %cm16 to i32
  %eh = call i32 @mbvh8_leaf_ext_p_cold(i32 %ci, i32 %cm, ptr %bvh, ptr %pack, float %tmax, ptr %cv_prep, float %ray_time)
  %hit = icmp ne i32 %eh, 0
  br i1 %hit, label %ret1, label %next

next:
  %m_n = lshr i64 %queue, 8
  %more = icmp ne i64 %m_n, 0
  br i1 %more, label %loop, label %ret0

ret1:
  ret i32 1
ret0:
  ret i32 0
}

; Stackless closest-hit traversal for leaf-only wide root containing triangles (e.g. small instanced BLAS)
define internal i32 @mbvh8_intersect_leaf_root_tri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind noinline {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %hit_state = alloca %struct.MBVH8HitState, align 16

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %sr = call %struct.SlabRes @mbvh8_slab_test(ptr %mbvh_nodes, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax_in)
  %mask = extractvalue %struct.SlabRes %sr, 0
  %slab_t0 = extractvalue %struct.SlabRes %sr, 1
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %ret_miss, label %prep_tri

ret_miss:
  ret i32 0

prep_tri:
  %pk5 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %pk15 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %tri8_verts = load ptr, ptr %pk5, align 8
  %alpha_verts = load ptr, ptr %pk15, align 8

  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %az = call float @llvm.fabs.f32(float %dz)
  %x_gt_y = fcmp ogt float %ax, %ay
  %x_gt_z = fcmp ogt float %ax, %az
  %y_gt_z = fcmp ogt float %ay, %az
  %kz_x = select i1 %x_gt_z, i32 0, i32 2
  %kz_y = select i1 %y_gt_z, i32 1, i32 2
  %kz32 = select i1 %x_gt_y, i32 %kz_x, i32 %kz_y
  %kx0 = add nuw nsw i32 %kz32, 1
  %kx_eq3 = icmp eq i32 %kx0, 3
  %kx_f = select i1 %kx_eq3, i32 0, i32 %kx0
  %ky0 = add nuw nsw i32 %kx_f, 1
  %ky_eq3 = icmp eq i32 %ky0, 3
  %ky_f = select i1 %ky_eq3, i32 0, i32 %ky0
  %ky_sh = shl nuw nsw i32 %ky_f, 2
  %kxy_p = or disjoint i32 %kx_f, %ky_sh
  %rdx_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kx_f)
  %rdy_t = call float @v3_axis(%struct.Vec3f %rd, i32 %ky_f)
  %ox_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kx_f)
  %oy_t = call float @v3_axis(%struct.Vec3f %ro, i32 %ky_f)
  %oz_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kz32)
  %rdz_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kz32)
  ; IntersectTriangle divides the two shears directly; only z uses 1/dz.
  %sx_t = fdiv float %rdx_t, %rdz_t
  %sy_t = fdiv float %rdy_t, %rdz_t
  %nsx_t = fneg float %sx_t
  %nsy_t = fneg float %sy_t
  %kx = zext nneg i32 %kx_f to i64
  %ky = zext nneg i32 %ky_f to i64
  %kz = zext nneg i32 %kz32 to i64
  %vox = call <8 x float> @splat8(float %ox_t)
  %voy = call <8 x float> @splat8(float %oy_t)
  %voz = call <8 x float> @splat8(float %oz_t)
  %vnsx = call <8 x float> @splat8(float %nsx_t)
  %vnsy = call <8 x float> @splat8(float %nsy_t)
  br label %init_hs

init_hs:
  %hs_tm_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_ht_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_rl_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 13
  %hs_ro_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rd_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  store i32 0, ptr %hs_wk_p, align 4
  store i32 0, ptr %hs_ht_p, align 4

  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @active_children(ptr %mbvh_nodes, i8 %mask, i32 %signs)
  br label %visit_loop

visit_loop:
  %queue = phi i64 [ %order, %init_hs ], [ %rest, %visit_next ], [ %rest, %visit_chk ]
  %cur_tm = phi float [ %tmax_in, %init_hs ], [ %next_tm, %visit_next ], [ %cur_tm, %visit_chk ]
  %hs_ray_init = phi i1 [ false, %init_hs ], [ %next_ri, %visit_next ], [ %hs_ray_init, %visit_chk ]
  %done = icmp eq i64 %queue, 0
  br i1 %done, label %finish, label %visit_chk
visit_chk:
  %first = trunc i64 %queue to i8
  %rest = lshr i64 %queue, 8
  %id = call i8 @llvm.cttz.i8(i8 %first, i1 true)
  %vl = zext i8 %id to i64
  %vt = extractelement <8 x float> %slab_t0, i64 %vl
  %pruned = fcmp ogt float %vt, %cur_tm
  br i1 %pruned, label %visit_loop, label %visit_leaf
visit_leaf:
  %ci_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 7, i64 %vl
  %cm_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 8, i64 %vl
  %ci = load i32, ptr %ci_p, align 4
  %cm16 = load i16, ptr %cm_p, align 2
  %cm = zext i16 %cm16 to i32
  %is_cold_leaf = icmp sge i32 %cm, 32768
  br i1 %is_cold_leaf, label %do_ext_leaf, label %do_t8, !prof !0

do_t8:
  %is_alpha = icmp sge i32 %cm, 16384
  %already = load i32, ptr %hs_ht_p, align 4
  %initial_leaf = icmp eq i32 %already, 0
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %ci, i32 %cm, %struct.Vec3f %ro, %struct.Vec3f %rd, float %cur_tm, i1 %initial_leaf)
  %first_packet = extractvalue %struct.LeafRange %range, 0
  %n_tris = extractvalue %struct.LeafRange %range, 1
  %verts_arr = select i1 %is_alpha, ptr %alpha_verts, ptr %tri8_verts
  %t8_ri_f = or i1 %hs_ray_init, %is_alpha
  %not_ri = xor i1 %hs_ray_init, true
  %need_ri = and i1 %is_alpha, %not_ri
  br i1 %need_ri, label %init_hs_t8, label %t8_loop, !prof !0

init_hs_t8:
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  br label %t8_loop

t8_loop:
  %bi = phi i32 [ %first_packet, %do_t8 ], [ %first_packet, %init_hs_t8 ], [ %bi1, %t8_loop ]
  %rem = phi i32 [ %n_tris, %do_t8 ], [ %n_tris, %init_hs_t8 ], [ %rem_n, %t8_loop ]
  %t8_tm = phi float [ %cur_tm, %do_t8 ], [ %cur_tm, %init_hs_t8 ], [ %t8_tm_n, %t8_loop ]
  %has_next = icmp sgt i32 %rem, 8
  %sh_cnt = select i1 %has_next, i32 8, i32 %rem
  %vm_hi = shl nuw nsw i32 1, %sh_cnt
  %vm_32 = sub nsw i32 %vm_hi, 1
  %vm8 = trunc i32 %vm_32 to i8
  %bi64 = sext i32 %bi to i64
  %blkp = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi64
  %t8_tm_n = call float @tri8_test_closest(ptr %blkp, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %t8_tm, ptr %pack, ptr %bvh, ptr %hit_state)
  %bi1 = add nsw i32 %bi, 1
  %rem_n = sub nsw i32 %rem, 8
  br i1 %has_next, label %t8_loop, label %visit_next

do_ext_leaf:
  br i1 %hs_ray_init, label %call_ext_leaf, label %init_hs_ext

init_hs_ext:
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  store float %cur_tm, ptr %hs_tm_p, align 4
  call void @mbvh8_leaf_ext_cold(i32 %ci, i32 %cm, ptr %bvh, ptr %pack, ptr %hit_state, ptr %out_si, float %ray_time)
  %ext_tm = load float, ptr %hs_tm_p, align 4
  br label %visit_next

visit_next:
  %next_tm = phi float [ %t8_tm_n, %t8_loop ], [ %ext_tm, %call_ext_leaf ]
  %next_ri = phi i1 [ %t8_ri_f, %t8_loop ], [ true, %call_ext_leaf ]
  br label %visit_loop

finish:
  %fin_wk = load i32, ptr %hs_wk_p, align 4
  %is_wtri = icmp eq i32 %fin_wk, 1
  br i1 %is_wtri, label %build_tri_si, label %chk_wcv

build_tri_si:
  call void @materialize_tri(ptr %bvh, ptr %pack, ptr %hit_state, %struct.Vec3f %rd, float %cur_tm, ptr %out_si)
  ret i32 1

chk_wcv:
  %is_wcv = icmp eq i32 %fin_wk, 2
  br i1 %is_wcv, label %build_cv_si, label %chk_wblp

build_cv_si:
  %f9_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_fin = load ptr, ptr %f9_fin, align 8
  %hs_cid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  %hs_cd_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 15
  %wcid = load i32, ptr %hs_cid_f, align 4
  %wcs = load float, ptr %hs_s_f, align 4
  %wcv = load float, ptr %hs_v_f, align 4
  %wchw = load float, ptr %hs_hw_f, align 4
  %wcnh = load %struct.Vec3f, ptr %hs_nh_f, align 4
  %wcdir = load %struct.Vec3f, ptr %hs_cd_f, align 4
  %wcid64 = sext i32 %wcid to i64
  %wcvp = call ptr @pbrt_curve_resolve(ptr %curves_fin, i64 %wcid64, ptr %resolved_curve)
  %wc_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %wc_local = load float, ptr %wc_local_p, align 4
  call void @pbrt_curve_fill_si(ptr %wcvp, i32 %wcid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %cur_tm, float %wc_local, float %wcs, float %wcv, float %wchw, %struct.Vec3f %wcnh, ptr %out_si)
  ret i32 1

chk_wblp:
  %is_wblp = icmp eq i32 %fin_wk, 3
  br i1 %is_wblp, label %build_blp_si, label %ret_hit

build_blp_si:
  %f7_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_fin = load ptr, ptr %f7_fin, align 8
  %hs_sid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %wsid = load i32, ptr %hs_sid_f, align 4
  %wbu = load float, ptr %hs_bu_f, align 4
  %wbv = load float, ptr %hs_bv_f, align 4
  %wsid64 = sext i32 %wsid to i64
  %wshp = getelementptr inbounds %struct.PbrtShape, ptr %shapes_fin, i64 %wsid64
  call void @pbrt_bilinear_fill_si(ptr %wshp, i32 %wsid, %struct.Vec3f %rd, float %cur_tm, float %wbu, float %wbv, ptr %out_si)
  ret i32 1

ret_hit:
  %fin_hit = load i32, ptr %hs_ht_p, align 4
  ret i32 %fin_hit
}

; Stackless shadow traversal for leaf-only wide root containing triangles
define internal i32 @mbvh8_intersect_p_leaf_root_tri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind noinline {
entry:
  %cv_prep = alloca %struct.CurveRayPrep, align 16

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %mask = call i8 @mbvh8_slab_test_p(ptr %mbvh_nodes, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %ret0, label %prep_tri

prep_tri:
  %pk5 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 5
  %pk15 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 15
  %tri8_verts = load ptr, ptr %pk5, align 8
  %alpha_verts = load ptr, ptr %pk15, align 8

  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %az = call float @llvm.fabs.f32(float %dz)
  %x_gt_y = fcmp ogt float %ax, %ay
  %x_gt_z = fcmp ogt float %ax, %az
  %y_gt_z = fcmp ogt float %ay, %az
  %kz_x = select i1 %x_gt_z, i32 0, i32 2
  %kz_y = select i1 %y_gt_z, i32 1, i32 2
  %kz32 = select i1 %x_gt_y, i32 %kz_x, i32 %kz_y
  %kx0 = add nuw nsw i32 %kz32, 1
  %kx_eq3 = icmp eq i32 %kx0, 3
  %kx_f = select i1 %kx_eq3, i32 0, i32 %kx0
  %ky0 = add nuw nsw i32 %kx_f, 1
  %ky_eq3 = icmp eq i32 %ky0, 3
  %ky_f = select i1 %ky_eq3, i32 0, i32 %ky0
  %ky_sh = shl nuw nsw i32 %ky_f, 2
  %kxy_p = or disjoint i32 %kx_f, %ky_sh
  %rdx_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kx_f)
  %rdy_t = call float @v3_axis(%struct.Vec3f %rd, i32 %ky_f)
  %ox_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kx_f)
  %oy_t = call float @v3_axis(%struct.Vec3f %ro, i32 %ky_f)
  %oz_t = call float @v3_axis(%struct.Vec3f %ro, i32 %kz32)
  %rdz_t = call float @v3_axis(%struct.Vec3f %rd, i32 %kz32)
  ; IntersectTriangle divides the two shears directly; only z uses 1/dz.
  %sx_t = fdiv float %rdx_t, %rdz_t
  %sy_t = fdiv float %rdy_t, %rdz_t
  %nsx_t = fneg float %sx_t
  %nsy_t = fneg float %sy_t
  %kx = zext nneg i32 %kx_f to i64
  %ky = zext nneg i32 %ky_f to i64
  %kz = zext nneg i32 %kz32 to i64
  %vox = call <8 x float> @splat8(float %ox_t)
  %voy = call <8 x float> @splat8(float %oy_t)
  %voz = call <8 x float> @splat8(float %oz_t)
  %vnsx = call <8 x float> @splat8(float %nsx_t)
  %vnsy = call <8 x float> @splat8(float %nsy_t)
  br label %loop_init

loop_init:
  %cv_rl_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 0
  %cv_ro_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cv_rd_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %order = call i64 @active_children(ptr %mbvh_nodes, i8 %mask, i32 %signs)
  br label %loop

loop:
  %queue = phi i64 [ %order, %loop_init ], [ %m_n, %next ]
  %cv_init = phi i1 [ false, %loop_init ], [ %cv_init_n, %next ]
  %m = trunc i64 %queue to i8
  %l8 = call i8 @llvm.cttz.i8(i8 %m, i1 true)
  %l64 = zext i8 %l8 to i64
  %ci_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 7, i64 %l64
  %cm_p = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 0, i32 8, i64 %l64
  %ci = load i32, ptr %ci_p, align 4
  %cm16 = load i16, ptr %cm_p, align 2
  %cm = zext i16 %cm16 to i32
  %is_cold_leaf = icmp sge i32 %cm, 32768
  br i1 %is_cold_leaf, label %do_ext_leaf, label %do_t8, !prof !0

do_t8:
  %is_alpha = icmp sge i32 %cm, 16384
  %range = call %struct.LeafRange @leaf_range(ptr %pack, i32 %ci, i32 %cm, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  %first_packet = extractvalue %struct.LeafRange %range, 0
  %n_tris = extractvalue %struct.LeafRange %range, 1
  %verts_arr = select i1 %is_alpha, ptr %alpha_verts, ptr %tri8_verts
  %t8_ci_f = or i1 %cv_init, %is_alpha
  %not_ci = xor i1 %cv_init, true
  %need_ci = and i1 %is_alpha, %not_ci
  br i1 %need_ci, label %init_cv_t8, label %t8_loop, !prof !0

init_cv_t8:
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %t8_loop

t8_loop:
  %bi = phi i32 [ %first_packet, %do_t8 ], [ %first_packet, %init_cv_t8 ], [ %bi1, %t8_cont ]
  %rem = phi i32 [ %n_tris, %do_t8 ], [ %n_tris, %init_cv_t8 ], [ %rem_n, %t8_cont ]
  %has_next = icmp sgt i32 %rem, 8
  %sh_cnt = select i1 %has_next, i32 8, i32 %rem
  %vm_hi = shl nuw nsw i32 1, %sh_cnt
  %vm_32 = sub nsw i32 %vm_hi, 1
  %vm8 = trunc i32 %vm_32 to i8
  %bi64 = sext i32 %bi to i64
  %blkp = getelementptr inbounds %struct.Tri8Verts, ptr %verts_arr, i64 %bi64
  %gh = call i32 @tri8_test_any(ptr %blkp, i32 %bi, i1 %is_alpha, i8 %vm8, i64 %kx, i64 %ky, i64 %kz, <8 x float> %vox, <8 x float> %voy, <8 x float> %voz, <8 x float> %vnsx, <8 x float> %vnsy, float %tmax, ptr %pack, ptr %bvh, ptr %cv_prep)
  %gh_b = icmp ne i32 %gh, 0
  br i1 %gh_b, label %ret1, label %t8_cont

t8_cont:
  %bi1 = add nsw i32 %bi, 1
  %rem_n = sub nsw i32 %rem, 8
  br i1 %has_next, label %t8_loop, label %next

do_ext_leaf:
  br i1 %cv_init, label %call_ext_leaf, label %init_cv_ext

init_cv_ext:
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  %eh = call i32 @mbvh8_leaf_ext_p_cold(i32 %ci, i32 %cm, ptr %bvh, ptr %pack, float %tmax, ptr %cv_prep, float %ray_time)
  %eh_b = icmp ne i32 %eh, 0
  br i1 %eh_b, label %ret1, label %next

next:
  %cv_init_n = phi i1 [ %t8_ci_f, %t8_cont ], [ true, %call_ext_leaf ]
  %m_n = lshr i64 %queue, 8
  %more = icmp ne i64 %m_n, 0
  br i1 %more, label %loop, label %ret0

ret1:
  ret i32 1
ret0:
  ret i32 0
}

; Triangle-free multi-level CWBVH8 closest-hit traversal (e.g. Hair / Curves / BLPs):
; ZERO triangle permutation/shear, ZERO 5x live YMMs, ZERO tri_prep/dbl_scratch, direct HotCurve/HotBLP prefetch!
define internal i32 @mbvh8_intersect_notri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind noinline {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %stack_p = alloca ptr, align 8
  %cap_p = alloca i64, align 8
  %inline_stk = alloca [128 x %struct.MBVH8StackEntry], align 16
  %hit_state = alloca %struct.MBVH8HitState, align 16
  store ptr %inline_stk, ptr %stack_p, align 8
  store i64 128, ptr %cap_p, align 8

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %hs_tm_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 0
  %hs_wk_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 1
  %hs_ht_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 2
  %hs_rl_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 13
  %hs_ro_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 16
  %hs_rd_p = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 17
  store i32 0, ptr %hs_wk_p, align 4
  store i32 0, ptr %hs_ht_p, align 4
  br label %dispatch

dispatch:
  %cur_idx = phi i32 [ 0, %entry ], [ %next_idx, %visit_next ], [ %pop_idx, %pop_ok ]
  %cur_meta = phi i32 [ 1, %entry ], [ %next_meta, %visit_next ], [ %pop_meta, %pop_ok ]
  %sp = phi i64 [ 0, %entry ], [ %sp_after, %visit_next ], [ %sp_popped, %pop_ok ]
  %cur_tm = phi float [ %tmax_in, %entry ], [ %cur_tm, %visit_next ], [ %pop_cur_tm, %pop_ok ]
  %hs_ray_init = phi i1 [ false, %entry ], [ %hs_ray_init, %visit_next ], [ %pop_ray_init, %pop_ok ]

  %is_int = icmp eq i32 %cur_meta, 1
  br i1 %is_int, label %do_int, label %do_ext_leaf

do_int:
  %cur64 = sext i32 %cur_idx to i64
  %mnode = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 %cur64
  %sr = call %struct.SlabRes @mbvh8_slab_test(ptr %mnode, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %cur_tm)
  %mask = extractvalue %struct.SlabRes %sr, 0
  %slab_t0 = extractvalue %struct.SlabRes %sr, 1
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %pop_loop, label %has_hits

has_hits:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %opposite = xor i32 %signs, 7
  %order = call i64 @active_children(ptr %mnode, i8 %mask, i32 %opposite)
  %single = icmp ule i64 %order, 255
  br i1 %single, label %visit_next, label %reserve
reserve:
  %stk = call ptr @mbvh8_stack_reserve(ptr %stack_p, ptr %cap_p, i64 %sp, i64 ptrtoint (ptr getelementptr (%struct.MBVH8StackEntry, ptr null, i64 1) to i64))
  br label %push
push:
  %queue = phi i64 [ %order, %reserve ], [ %rest, %push ]
  %position = phi i64 [ %sp, %reserve ], [ %inc, %push ]
  %bit = trunc i64 %queue to i8
  %id8 = call i8 @llvm.cttz.i8(i8 %bit, i1 true)
  %lane = zext i8 %id8 to i64
  %ip = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %lane
  %mp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %lane
  %index = load i32, ptr %ip, align 4
  %meta16 = load i16, ptr %mp, align 2
  %meta = zext i16 %meta16 to i32
  %dest = getelementptr %struct.MBVH8StackEntry, ptr %stk, i64 %position
  %md = getelementptr %struct.MBVH8StackEntry, ptr %dest, i64 0, i32 1
  store i32 %index, ptr %dest, align 4
  store i32 %meta, ptr %md, align 4
  %near = extractelement <8 x float> %slab_t0, i64 %lane
  %td = getelementptr %struct.MBVH8StackEntry, ptr %dest, i64 0, i32 2
  store float %near, ptr %td, align 4
  %rest = lshr i64 %queue, 8
  %inc = add i64 %position, 1
  %last = icmp ule i64 %rest, 255
  br i1 %last, label %visit_next, label %push
visit_next:
  %first = phi i64 [ %order, %has_hits ], [ %rest, %push ]
  %sp_after = phi i64 [ %sp, %has_hits ], [ %inc, %push ]
  %one = trunc i64 %first to i8
  %first8 = call i8 @llvm.cttz.i8(i8 %one, i1 true)
  %first_i = zext i8 %first8 to i64
  %fp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %first_i
  %fm = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %first_i
  %next_idx = load i32, ptr %fp, align 4
  %first_meta = load i16, ptr %fm, align 2
  %next_meta = zext i16 %first_meta to i32
  br label %dispatch

do_ext_leaf:
  br i1 %hs_ray_init, label %call_ext_leaf, label %init_hs_ext

init_hs_ext:
  store float 0.0, ptr %hs_rl_p, align 4
  store %struct.Vec3f %ro, ptr %hs_ro_p, align 4
  store %struct.Vec3f %rd, ptr %hs_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  store float %cur_tm, ptr %hs_tm_p, align 4
  call void @mbvh8_leaf_ext_cold(i32 %cur_idx, i32 %cur_meta, ptr %bvh, ptr %pack, ptr %hit_state, ptr %out_si, float %ray_time)
  %ext_tm = load float, ptr %hs_tm_p, align 4
  br label %pop_loop

pop_loop:
  %psp = phi i64 [ %sp, %do_int ], [ %sp, %call_ext_leaf ], [ %sp_popped, %pop_try ]
  %pop_cur_tm = phi float [ %cur_tm, %do_int ], [ %ext_tm, %call_ext_leaf ], [ %pop_cur_tm, %pop_try ]
  %pop_ray_init = phi i1 [ %hs_ray_init, %do_int ], [ true, %call_ext_leaf ], [ %pop_ray_init, %pop_try ]
  %s_empty = icmp sle i64 %psp, 0
  br i1 %s_empty, label %finish, label %pop_try

pop_try:
  %sp_popped = sub nsw i64 %psp, 1
  %pop_base = load ptr, ptr %stack_p, align 8
  %pop_ent = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_base, i64 %sp_popped
  %pop_tp = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 2
  %pop_t = load float, ptr %pop_tp, align 4
  %pruned = fcmp ogt float %pop_t, %pop_cur_tm
  br i1 %pruned, label %pop_loop, label %pop_ok

pop_ok:
  %pop_ip = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 0
  %pop_mp = getelementptr inbounds %struct.MBVH8StackEntry, ptr %pop_ent, i64 0, i32 1
  %pop_idx = load i32, ptr %pop_ip, align 4
  %pop_meta = load i32, ptr %pop_mp, align 4
  br label %dispatch

finish:
  %final_stk = load ptr, ptr %stack_p, align 8
  %final_cap = load i64, ptr %cap_p, align 8
  call void @mbvh8_stack_release(ptr %final_stk, i64 %final_cap)
  %fin_wk = load i32, ptr %hs_wk_p, align 4
  %is_wcv = icmp eq i32 %fin_wk, 2
  br i1 %is_wcv, label %build_cv_si, label %chk_wblp

build_cv_si:
  %f9_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %curves_fin = load ptr, ptr %f9_fin, align 8
  %hs_cid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_s_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_v_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %hs_hw_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 11
  %hs_nh_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 12
  %hs_cd_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 15
  %wcid = load i32, ptr %hs_cid_f, align 4
  %wcs = load float, ptr %hs_s_f, align 4
  %wcv = load float, ptr %hs_v_f, align 4
  %wchw = load float, ptr %hs_hw_f, align 4
  %wcnh = load %struct.Vec3f, ptr %hs_nh_f, align 4
  %wcdir = load %struct.Vec3f, ptr %hs_cd_f, align 4
  %wcid64 = sext i32 %wcid to i64
  %wcvp = call ptr @pbrt_curve_resolve(ptr %curves_fin, i64 %wcid64, ptr %resolved_curve)
  %wc_local_p = getelementptr %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 5
  %wc_local = load float, ptr %wc_local_p, align 4
  call void @pbrt_curve_fill_si(ptr %wcvp, i32 %wcid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %pop_cur_tm, float %wc_local, float %wcs, float %wcv, float %wchw, %struct.Vec3f %wcnh, ptr %out_si)
  ret i32 1

chk_wblp:
  %is_wblp = icmp eq i32 %fin_wk, 3
  br i1 %is_wblp, label %build_blp_si, label %ret_hit

build_blp_si:
  %f7_fin = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %shapes_fin = load ptr, ptr %f7_fin, align 8
  %hs_sid_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 8
  %hs_bu_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 9
  %hs_bv_f = getelementptr inbounds %struct.MBVH8HitState, ptr %hit_state, i64 0, i32 10
  %wsid = load i32, ptr %hs_sid_f, align 4
  %wbu = load float, ptr %hs_bu_f, align 4
  %wbv = load float, ptr %hs_bv_f, align 4
  %wsid64 = sext i32 %wsid to i64
  %wshp = getelementptr inbounds %struct.PbrtShape, ptr %shapes_fin, i64 %wsid64
  call void @pbrt_bilinear_fill_si(ptr %wshp, i32 %wsid, %struct.Vec3f %rd, float %pop_cur_tm, float %wbu, float %wbv, ptr %out_si)
  ret i32 1

ret_hit:
  %fin_hit = load i32, ptr %hs_ht_p, align 4
  ret i32 %fin_hit
}

; Triangle-free multi-level CWBVH8 shadow traversal (e.g. Hair / Curves / BLPs)
define internal i32 @mbvh8_intersect_p_notri(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind noinline {
entry:
  %stack_p = alloca ptr, align 8
  %cap_p = alloca i64, align 8
  %inline_stk = alloca [128 x %struct.MBVH8StackEntryP], align 16
  %cv_prep = alloca %struct.CurveRayPrep, align 16
  store ptr %inline_stk, ptr %stack_p, align 8
  store i64 128, ptr %cap_p, align 8

  %pk1 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %mbvh_nodes = load ptr, ptr %pk1, align 8

  %rox = extractvalue %struct.Vec3f %ro, 0
  %roy = extractvalue %struct.Vec3f %ro, 1
  %roz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %dv0 = insertelement <4 x float> poison, float %dx, i32 0
  %dv1 = insertelement <4 x float> %dv0, float %dy, i32 1
  %dv2 = insertelement <4 x float> %dv1, float %dz, i32 2
  %dv3 = insertelement <4 x float> %dv2, float 1.0, i32 3
  %inv_raw = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %dv3
  %idx = extractelement <4 x float> %inv_raw, i32 0
  %idy = extractelement <4 x float> %inv_raw, i32 1
  %idz = extractelement <4 x float> %inv_raw, i32 2
  %inv_d4 = insertelement <4 x float> %inv_raw, float 0.0, i32 3

  %aidx = call float @llvm.fabs.f32(float %idx)
  %aidy = call float @llvm.fabs.f32(float %idy)
  %aidz = call float @llvm.fabs.f32(float %idz)
  %ix_aa = fcmp uge float %aidx, f0x5D000000
  %iy_aa = fcmp uge float %aidy, f0x5D000000
  %iz_aa = fcmp uge float %aidz, f0x5D000000
  %aa0 = or i1 %ix_aa, %iy_aa
  %is_aa = or i1 %aa0, %iz_aa

  %ro4_0 = insertelement <4 x float> poison, float %rox, i32 0
  %ro4_1 = insertelement <4 x float> %ro4_0, float %roy, i32 1
  %ro4_2 = insertelement <4 x float> %ro4_1, float %roz, i32 2
  %ro4 = insertelement <4 x float> %ro4_2, float 0.0, i32 3

  %cv_rl_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 0
  %cv_ro_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 3
  %cv_rd_p = getelementptr inbounds %struct.CurveRayPrep, ptr %cv_prep, i64 0, i32 4
  br label %dispatch

dispatch:
  %cur_idx = phi i32 [ 0, %entry ], [ %next_idx, %visit_next ], [ %pop_idx, %do_pop ]
  %cur_meta = phi i32 [ 1, %entry ], [ %next_meta, %visit_next ], [ %pop_meta, %do_pop ]
  %sp = phi i64 [ 0, %entry ], [ %sp_after, %visit_next ], [ %sp_popped, %do_pop ]
  %cv_init = phi i1 [ false, %entry ], [ %cv_init, %visit_next ], [ %pop_cv_init, %do_pop ]

  %is_int = icmp eq i32 %cur_meta, 1
  br i1 %is_int, label %do_int, label %do_ext_leaf

do_int:
  %cur64 = sext i32 %cur_idx to i64
  %mnode = getelementptr inbounds %struct.MBVH8Node, ptr %mbvh_nodes, i64 %cur64
  %mask = call i8 @mbvh8_slab_test_p(ptr %mnode, i1 %is_aa, <4 x float> %ro4, <4 x float> %inv_d4, %struct.Vec3f %rd, float %tmax)
  %no_hits = icmp eq i8 %mask, 0
  br i1 %no_hits, label %pop, label %has_hits

has_hits:
  %signs = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  %opposite = xor i32 %signs, 7
  %order = call i64 @active_children(ptr %mnode, i8 %mask, i32 %opposite)
  %single = icmp ule i64 %order, 255
  br i1 %single, label %visit_next, label %reserve
reserve:
  %stk = call ptr @mbvh8_stack_reserve(ptr %stack_p, ptr %cap_p, i64 %sp, i64 ptrtoint (ptr getelementptr (%struct.MBVH8StackEntryP, ptr null, i64 1) to i64))
  br label %push
push:
  %queue = phi i64 [ %order, %reserve ], [ %rest, %push ]
  %position = phi i64 [ %sp, %reserve ], [ %inc, %push ]
  %bit = trunc i64 %queue to i8
  %id8 = call i8 @llvm.cttz.i8(i8 %bit, i1 true)
  %lane = zext i8 %id8 to i64
  %ip = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %lane
  %mp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %lane
  %index = load i32, ptr %ip, align 4
  %meta16 = load i16, ptr %mp, align 2
  %meta = zext i16 %meta16 to i32
  %dest = getelementptr %struct.MBVH8StackEntryP, ptr %stk, i64 %position
  %md = getelementptr %struct.MBVH8StackEntryP, ptr %dest, i64 0, i32 1
  store i32 %index, ptr %dest, align 4
  store i32 %meta, ptr %md, align 4
  %rest = lshr i64 %queue, 8
  %inc = add i64 %position, 1
  %last = icmp ule i64 %rest, 255
  br i1 %last, label %visit_next, label %push
visit_next:
  %first = phi i64 [ %order, %has_hits ], [ %rest, %push ]
  %sp_after = phi i64 [ %sp, %has_hits ], [ %inc, %push ]
  %one = trunc i64 %first to i8
  %first8 = call i8 @llvm.cttz.i8(i8 %one, i1 true)
  %first_i = zext i8 %first8 to i64
  %fp = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 7, i64 %first_i
  %fm = getelementptr %struct.MBVH8Node, ptr %mnode, i64 0, i32 8, i64 %first_i
  %next_idx = load i32, ptr %fp, align 4
  %first_meta = load i16, ptr %fm, align 2
  %next_meta = zext i16 %first_meta to i32
  br label %dispatch

do_ext_leaf:
  br i1 %cv_init, label %call_ext_leaf, label %init_cv_ext

init_cv_ext:
  store float 0.0, ptr %cv_rl_p, align 4
  store %struct.Vec3f %ro, ptr %cv_ro_p, align 4
  store %struct.Vec3f %rd, ptr %cv_rd_p, align 4
  br label %call_ext_leaf

call_ext_leaf:
  %eh = call i32 @mbvh8_leaf_ext_p_cold(i32 %cur_idx, i32 %cur_meta, ptr %bvh, ptr %pack, float %tmax, ptr %cv_prep, float %ray_time)
  %eh_b = icmp ne i32 %eh, 0
  br i1 %eh_b, label %ret1, label %pop

pop:
  %pop_cv_init = phi i1 [ %cv_init, %do_int ], [ true, %call_ext_leaf ]
  %s_empty = icmp sle i64 %sp, 0
  br i1 %s_empty, label %ret0, label %do_pop

do_pop:
  %sp_popped = sub nsw i64 %sp, 1
  %pop_base = load ptr, ptr %stack_p, align 8
  %pop_ent = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_base, i64 %sp_popped
  %pi_p = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_ent, i64 0, i32 0
  %pm_p = getelementptr inbounds %struct.MBVH8StackEntryP, ptr %pop_ent, i64 0, i32 1
  %pop_idx = load i32, ptr %pi_p, align 4
  %pop_meta = load i32, ptr %pm_p, align 4
  br label %dispatch

ret1:
  br label %finish
ret0:
  br label %finish
finish:
  %result = phi i32 [ 1, %ret1 ], [ 0, %ret0 ]
  %final_stk = load ptr, ptr %stack_p, align 8
  %final_cap = load i64, ptr %cap_p, align 8
  call void @mbvh8_stack_release(ptr %final_stk, i64 %final_cap)
  ret i32 %result
}

; Thin immutable cap_flags dispatchers (used by both top-level BVH and instanced BLASes!)
define internal i32 @mbvh8_intersect(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind alwaysinline {
entry:
  %pk22 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 22
  %cap = load i32, ptr %pk22, align 4
  %lr_bit = and i32 %cap, 4
  %is_lr = icmp ne i32 %lr_bit, 0
  %tri_bit = and i32 %cap, 1
  %has_tris = icmp ne i32 %tri_bit, 0
  br i1 %is_lr, label %do_lr, label %do_tree, !prof !0

do_lr:
  br i1 %has_tris, label %lr_tri, label %lr_notri

lr_tri:
  %r_lt = tail call i32 @mbvh8_intersect_leaf_root_tri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %r_lt

lr_notri:
  %r_ln = tail call i32 @mbvh8_intersect_leaf_root_notri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %r_ln

do_tree:
  br i1 %has_tris, label %tree_tri, label %tree_notri

tree_tri:
  %r_tt = tail call i32 @mbvh8_intersect_tri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %r_tt

tree_notri:
  %r_tn = tail call i32 @mbvh8_intersect_notri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %r_tn
}

define internal i32 @mbvh8_intersect_p(ptr readonly captures(none) %bvh, ptr readonly captures(none) %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind alwaysinline {
entry:
  %pk22 = getelementptr inbounds %struct.MBVH8Pack, ptr %pack, i64 0, i32 22
  %cap = load i32, ptr %pk22, align 4
  %lr_bit = and i32 %cap, 4
  %is_lr = icmp ne i32 %lr_bit, 0
  %tri_bit = and i32 %cap, 1
  %has_tris = icmp ne i32 %tri_bit, 0
  br i1 %is_lr, label %do_lr, label %do_tree, !prof !0

do_lr:
  br i1 %has_tris, label %lr_tri, label %lr_notri

lr_tri:
  %r_lt = tail call i32 @mbvh8_intersect_p_leaf_root_tri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  ret i32 %r_lt

lr_notri:
  %r_ln = tail call i32 @mbvh8_intersect_p_leaf_root_notri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  ret i32 %r_ln

do_tree:
  br i1 %has_tris, label %tree_tri, label %tree_notri

tree_tri:
  %r_tt = tail call i32 @mbvh8_intersect_p_tri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  ret i32 %r_tt

tree_notri:
  %r_tn = tail call i32 @mbvh8_intersect_p_notri(ptr %bvh, ptr %pack, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  ret i32 %r_tn
}

; ============================================================================
; Outlined Cold Legacy Binary BVH Fallback (keeps 512B binary stack out of MBVH8!)
; ============================================================================

define internal i32 @bvh_bin_intersect_cold(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si) nounwind noinline cold {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %stack = alloca [128 x i32], align 4
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %prims = load ptr, ptr %f2, align 8
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %neg_mask = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  br label %trav_loop

trav_loop:
  %cur = phi i32 [ 0, %entry ], [ %cur_n, %next_node ]
  %sp = phi i32 [ 0, %entry ], [ %sp_n, %next_node ]
  %tmax = phi float [ %tmax_in, %entry ], [ %tmax_n, %next_node ]
  %hit = phi i32 [ 0, %entry ], [ %hit_n, %next_node ]

  %cur64 = sext i32 %cur to i64
  %node_p = getelementptr %struct.LinearBVHNode, ptr %nodes, i64 %cur64
  %initial = icmp eq i32 %hit, 0
  %box = load %struct.Bounds3f, ptr %node_p, align 4
  %bh = call i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 %initial)
  br i1 %bh, label %chk_node, label %pop

chk_node:
  %np_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %is_leaf = icmp sgt i32 %np, 0
  br i1 %is_leaf, label %do_leaf, label %do_interior

do_leaf:
  %off_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %first_p = load i32, ptr %off_p, align 4
  %end_p = add i32 %first_p, %np
  br label %leaf_loop

leaf_loop:
  %pi = phi i32 [ %first_p, %do_leaf ], [ %pi1, %leaf_next ]
  %lt = phi float [ %tmax, %do_leaf ], [ %lt_n, %leaf_next ]
  %lh = phi i32 [ %hit, %do_leaf ], [ %lh_n, %leaf_next ]
  %pi64 = sext i32 %pi to i64
  %pref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %mp_i = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 0
  %tp_i = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 1
  %mid = load i32, ptr %mp_i, align 4
  %tid = load i32, ptr %tp_i, align 4
  %is_tri = icmp sge i32 %mid, 0
  br i1 %is_tri, label %hit_tri, label %chk_sh_cv
hit_tri:
  %mid64 = sext i32 %mid to i64
  %mesh_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %th_t = call i32 @pbrt_tri_intersect(ptr %mesh_p, i32 %mid, i32 %tid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %lt, ptr %out_si)
  br label %leaf_chk
chk_sh_cv:
  %is_sh = icmp eq i32 %mid, -1
  %tid64 = sext i32 %tid to i64
  br i1 %is_sh, label %hit_sh, label %hit_cv
hit_sh:
  %sh_p = getelementptr %struct.PbrtShape, ptr %shapes, i64 %tid64
  %th_s = call i32 @pbrt_shape_intersect(ptr %sh_p, i32 %tid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %lt, ptr %out_si)
  br label %leaf_chk
hit_cv:
  %cv_p = call ptr @pbrt_curve_resolve(ptr %curves, i64 %tid64, ptr %resolved_curve)
  %th_c = call i32 @pbrt_curve_intersect(ptr %cv_p, i32 %tid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %lt, ptr %out_si)
  br label %leaf_chk
leaf_chk:
  %th = phi i32 [ %th_t, %hit_tri ], [ %th_s, %hit_sh ], [ %th_c, %hit_cv ]
  %th_b = icmp ne i32 %th, 0
  br i1 %th_b, label %leaf_hit, label %leaf_next
leaf_hit:
  %t_field = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %new_t = load float, ptr %t_field, align 4
  br label %leaf_next
leaf_next:
  %lt_n = phi float [ %lt, %leaf_chk ], [ %new_t, %leaf_hit ]
  %lh_n = phi i32 [ %lh, %leaf_chk ], [ 1, %leaf_hit ]
  %pi1 = add i32 %pi, 1
  %lmore = icmp slt i32 %pi1, %end_p
  br i1 %lmore, label %leaf_loop, label %pop

do_interior:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %ax_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 3
  %sec = load i32, ptr %sec_p, align 4
  %ax8 = load i8, ptr %ax_p, align 1
  %ax = zext i8 %ax8 to i32
  %sh_m = lshr i32 %neg_mask, %ax
  %neg_ax = and i32 %sh_m, 1
  %go_right_first = icmp ne i32 %neg_ax, 0
  %left_c = add i32 %cur, 1
  %push_c = select i1 %go_right_first, i32 %left_c, i32 %sec
  %next_c = select i1 %go_right_first, i32 %sec, i32 %left_c
  %can_push = icmp slt i32 %sp, 128
  br i1 %can_push, label %do_push, label %next_node
do_push:
  %sp64 = sext i32 %sp to i64
  %stp = getelementptr [128 x i32], ptr %stack, i64 0, i64 %sp64
  store i32 %push_c, ptr %stp, align 4
  %sp1 = add i32 %sp, 1
  br label %next_node

pop:
  %ptmax = phi float [ %tmax, %trav_loop ], [ %lt_n, %leaf_next ]
  %phit = phi i32 [ %hit, %trav_loop ], [ %lh_n, %leaf_next ]
  %done_s = icmp eq i32 %sp, 0
  br i1 %done_s, label %finish, label %do_pop
do_pop:
  %spm1 = sub i32 %sp, 1
  %spm1_64 = sext i32 %spm1 to i64
  %pop_p = getelementptr [128 x i32], ptr %stack, i64 0, i64 %spm1_64
  %pop_c = load i32, ptr %pop_p, align 4
  br label %next_node

next_node:
  %cur_n = phi i32 [ %next_c, %do_interior ], [ %next_c, %do_push ], [ %pop_c, %do_pop ]
  %sp_n = phi i32 [ %sp, %do_interior ], [ %sp1, %do_push ], [ %spm1, %do_pop ]
  %tmax_n = phi float [ %tmax, %do_interior ], [ %tmax, %do_push ], [ %ptmax, %do_pop ]
  %hit_n = phi i32 [ %hit, %do_interior ], [ %hit, %do_push ], [ %phit, %do_pop ]
  br label %trav_loop

finish:
  ret i32 %phit
}

define internal i32 @bvh_bin_intersect_p_cold(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind noinline cold {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %stack = alloca [128 x i32], align 4
  %f2 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %prims = load ptr, ptr %f2, align 8
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %neg_mask = call i32 @pbrt_ray_octant(%struct.Vec3f %rd)
  br label %trav_loop

trav_loop:
  %cur = phi i32 [ 0, %entry ], [ %cur_n, %next_node ]
  %sp = phi i32 [ 0, %entry ], [ %sp_n, %next_node ]
  %cur64 = sext i32 %cur to i64
  %node_p = getelementptr %struct.LinearBVHNode, ptr %nodes, i64 %cur64
  %box = load %struct.Bounds3f, ptr %node_p, align 4
  %bh = call i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  br i1 %bh, label %chk_node, label %pop

chk_node:
  %np_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 2
  %np = call i32 @leaf_count(ptr %np_p)
  %is_leaf = icmp sgt i32 %np, 0
  br i1 %is_leaf, label %do_leaf, label %do_interior

do_leaf:
  %off_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %first_p = load i32, ptr %off_p, align 4
  %end_p = add i32 %first_p, %np
  br label %leaf_loop
leaf_loop:
  %pi = phi i32 [ %first_p, %do_leaf ], [ %pi1, %leaf_next ]
  %pi64 = sext i32 %pi to i64
  %pref = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pi64
  %mp_i = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 0
  %tp_i = getelementptr %struct.BVHPrimRef, ptr %pref, i64 0, i32 1
  %mid = load i32, ptr %mp_i, align 4
  %tid = load i32, ptr %tp_i, align 4
  %is_tri = icmp sge i32 %mid, 0
  br i1 %is_tri, label %hit_tri_p, label %chk_sh_cv_p
hit_tri_p:
  %mid64 = sext i32 %mid to i64
  %mesh_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %th_t = call i32 @pbrt_tri_intersect_p(ptr %mesh_p, i32 %tid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  br label %leaf_chk_p
chk_sh_cv_p:
  %is_sh = icmp eq i32 %mid, -1
  %tid64 = sext i32 %tid to i64
  br i1 %is_sh, label %hit_sh_p, label %hit_cv_p
hit_sh_p:
  %sh_p = getelementptr %struct.PbrtShape, ptr %shapes, i64 %tid64
  %th_s = call i32 @pbrt_shape_intersect_p(ptr %sh_p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  br label %leaf_chk_p
hit_cv_p:
  %cv_p = call ptr @pbrt_curve_resolve(ptr %curves, i64 %tid64, ptr %resolved_curve)
  %th_c = call i32 @pbrt_curve_intersect_p(ptr %cv_p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  br label %leaf_chk_p
leaf_chk_p:
  %th = phi i32 [ %th_t, %hit_tri_p ], [ %th_s, %hit_sh_p ], [ %th_c, %hit_cv_p ]
  %th_b = icmp ne i32 %th, 0
  br i1 %th_b, label %ret1, label %leaf_next
ret1:
  ret i32 1
leaf_next:
  %pi1 = add i32 %pi, 1
  %lmore = icmp slt i32 %pi1, %end_p
  br i1 %lmore, label %leaf_loop, label %pop

do_interior:
  %sec_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 1
  %ax_p = getelementptr %struct.LinearBVHNode, ptr %node_p, i64 0, i32 3
  %sec = load i32, ptr %sec_p, align 4
  %ax8 = load i8, ptr %ax_p, align 1
  %ax = zext i8 %ax8 to i32
  %sh_m = lshr i32 %neg_mask, %ax
  %neg_ax = and i32 %sh_m, 1
  %go_right_first = icmp ne i32 %neg_ax, 0
  %left_c = add i32 %cur, 1
  %push_c = select i1 %go_right_first, i32 %left_c, i32 %sec
  %next_c = select i1 %go_right_first, i32 %sec, i32 %left_c
  %can_push = icmp slt i32 %sp, 128
  br i1 %can_push, label %do_push, label %next_node
do_push:
  %sp64 = sext i32 %sp to i64
  %stp = getelementptr [128 x i32], ptr %stack, i64 0, i64 %sp64
  store i32 %push_c, ptr %stp, align 4
  %sp1 = add i32 %sp, 1
  br label %next_node

pop:
  %done_s = icmp eq i32 %sp, 0
  br i1 %done_s, label %ret0, label %do_pop
do_pop:
  %spm1 = sub i32 %sp, 1
  %spm1_64 = sext i32 %spm1 to i64
  %pop_p = getelementptr [128 x i32], ptr %stack, i64 0, i64 %spm1_64
  %pop_c = load i32, ptr %pop_p, align 4
  br label %next_node

next_node:
  %cur_n = phi i32 [ %next_c, %do_interior ], [ %next_c, %do_push ], [ %pop_c, %do_pop ]
  %sp_n = phi i32 [ %sp, %do_interior ], [ %sp1, %do_push ], [ %spm1, %do_pop ]
  br label %trav_loop

ret0:
  ret i32 0
}

; ============================================================================
; Public BVH Traversal Entrypoints (CWBVH8 fast path + outlined binary / KdTree)
; ============================================================================

; Squaring a nonzero direction can underflow. Check the components directly.
define internal i1 @bad_ray(%struct.Vec3f %ro, %struct.Vec3f %rd, float %limit) nounwind alwaysinline memory(none) {
entry:
  %bad_limit = fcmp ule float %limit, 0.0
  %rox = extractvalue %struct.Vec3f %ro, 0
  %arox = call float @llvm.fabs.f32(float %rox)
  %bad_rox = fcmp uge float %arox, f0x7F800000
  %any_rox = or i1 %bad_rox, %bad_limit
  %roy = extractvalue %struct.Vec3f %ro, 1
  %aroy = call float @llvm.fabs.f32(float %roy)
  %bad_roy = fcmp uge float %aroy, f0x7F800000
  %any_roy = or i1 %bad_roy, %any_rox
  %roz = extractvalue %struct.Vec3f %ro, 2
  %aroz = call float @llvm.fabs.f32(float %roz)
  %bad_roz = fcmp uge float %aroz, f0x7F800000
  %any_roz = or i1 %bad_roz, %any_roy
  %rdx = extractvalue %struct.Vec3f %rd, 0
  %ardx = call float @llvm.fabs.f32(float %rdx)
  %bad_rdx = fcmp uge float %ardx, f0x7F800000
  %any_rdx = or i1 %bad_rdx, %any_roz
  %rdy = extractvalue %struct.Vec3f %rd, 1
  %ardy = call float @llvm.fabs.f32(float %rdy)
  %bad_rdy = fcmp uge float %ardy, f0x7F800000
  %any_rdy = or i1 %bad_rdy, %any_rdx
  %rdz = extractvalue %struct.Vec3f %rd, 2
  %ardz = call float @llvm.fabs.f32(float %rdz)
  %bad_rdz = fcmp uge float %ardz, f0x7F800000
  %any_rdz = or i1 %bad_rdz, %any_rdy
  %zx = fcmp oeq float %rdx, 0.0
  %zy = fcmp oeq float %rdy, 0.0
  %zz = fcmp oeq float %rdz, 0.0
  %zxy = and i1 %zx, %zy
  %zero = and i1 %zxy, %zz
  %bad = or i1 %zero, %any_rdz
  ret i1 %bad
}

define dso_local i32 @pbrt_bvh_intersect(ptr readonly captures(none) %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr noalias captures(none) %out_si) nounwind {
entry:
  %hit = tail call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr %out_si, float 0.0)
  ret i32 %hit
}

define dso_local i32 @pbrt_bvh_intersect_p(ptr readonly captures(none) %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit) nounwind {
entry:
  %hit = tail call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, float 0.0)
  ret i32 %hit
}

define dso_local i32 @pbrt_bvh_intersect_at(ptr readonly captures(none) %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr noalias captures(none) %out_si, float %ray_time) nounwind {
entry:
  %ray_bad = call i1 @bad_ray(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in)
  br i1 %ray_bad, label %ret_miss, label %bvh_start, !prof !0

bvh_start:
  ; Check CWBVH8 (CL0: nodes & n_nodes < 0) BEFORE loading kdtree (CL1 offset 104)!
  %f0 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %nodes = load ptr, ptr %f0, align 8
  %n_nodes = load i32, ptr %f1, align 4
  %is_mbvh8 = icmp slt i32 %n_nodes, 0
  %nonnull_n = icmp ne ptr %nodes, null
  %go_m8 = and i1 %is_mbvh8, %nonnull_n
  br i1 %go_m8, label %do_mbvh8, label %chk_kd

do_mbvh8:
  %mr = tail call i32 @mbvh8_intersect(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %mr

chk_kd:
  %f11 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %kd = load ptr, ptr %f11, align 8
  %use_kd = icmp ne ptr %kd, null
  br i1 %use_kd, label %do_kd, label %chk_bin_empty, !prof !0

do_kd:
  %kdr = tail call i32 @kd_query(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si, float %ray_time)
  ret i32 %kdr

chk_bin_empty:
  %pos_n = icmp sgt i32 %n_nodes, 0
  %do_b = and i1 %pos_n, %nonnull_n
  br i1 %do_b, label %do_bin, label %ret_miss

do_bin:
  %br_v = tail call i32 @bvh_bin_intersect_cold(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si)
  ret i32 %br_v

ret_miss:
  ret i32 0
}

define dso_local i32 @pbrt_bvh_intersect_p_at(ptr readonly captures(none) %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time) nounwind {
entry:
  %ray_badp = call i1 @bad_ray(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  br i1 %ray_badp, label %ret0, label %bvh_start_p, !prof !0

bvh_start_p:
  ; Check CWBVH8 (CL0: nodes & n_nodes < 0) BEFORE loading kdtree (CL1 offset 104)!
  %f0 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %nodes = load ptr, ptr %f0, align 8
  %n_nodes = load i32, ptr %f1, align 4
  %is_mbvh8_p = icmp slt i32 %n_nodes, 0
  %nonnull_np = icmp ne ptr %nodes, null
  %go_m8_p = and i1 %is_mbvh8_p, %nonnull_np
  br i1 %go_m8_p, label %do_mbvh8_p, label %chk_kd_p

do_mbvh8_p:
  %mrp = tail call i32 @mbvh8_intersect_p(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, float %ray_time)
  ret i32 %mrp

chk_kd_p:
  %f11 = getelementptr inbounds %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %kd = load ptr, ptr %f11, align 8
  %use_kd = icmp ne ptr %kd, null
  br i1 %use_kd, label %do_kd_p, label %chk_bin_empty_p, !prof !0

do_kd_p:
  %kdr = tail call i32 @kd_query(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, float %ray_time)
  ret i32 %kdr

chk_bin_empty_p:
  %pos_np = icmp sgt i32 %n_nodes, 0
  %do_bp = and i1 %pos_np, %nonnull_np
  br i1 %do_bp, label %do_bin_p, label %ret0

do_bin_p:
  %br_p = tail call i32 @bvh_bin_intersect_p_cold(ptr %bvh, ptr %nodes, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  ret i32 %br_p

ret0:
  ret i32 0
}

!0 = !{!"branch_weights", i32 1, i32 10000}
!1 = !{!"branch_weights", i32 1, i32 20}
