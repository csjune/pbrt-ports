; lib/core/accel_extra.ll -- Additional spatial accelerators matching pbrt-v4:
;   1. HLBVH (`Accelerator "hlbvh"`): 30-bit 3D Morton code + 3-pass radix sort +
;      LBVH radix-tree split emitting cache-aligned 32-byte LinearBVHNode array.
;   2. KdTreeAggregate (`Accelerator "kdtree"`): SAH split-plane Kd-Tree with
;      iterative 64-entry stack traversal for both closest-hit & shadow rays.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32
}
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
%struct.BVHPrimRef = type { i32, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }

; Morton-coded build primitive: 48 bytes
%struct.MortonPrim = type { i32, i32, i32, %struct.Bounds3f, %struct.Vec3f }

; KdTree node (16 bytes):
;   0: flags (bits 0..1: axis 0/1/2 for interior, 3 for leaf; bits 2..31: nPrims or aboveChild)
;   1: split (float for interior) / first_prim_idx (bitcast i32 for leaf)
%struct.KdNode = type { i32, float }
%struct.KdTree = type {
  ptr, i32, i32,       ; 0:nodes, 1:n_nodes, 2:cap_nodes
  ptr, i32, i32,       ; 3:prim_indices (i32*), 4:n_indices, 5:cap_indices
  ptr, i32,            ; 6:prims (BVHPrimRef*), 7:n_prims
  %struct.Bounds3f     ; 8:world_bounds
}
%struct.KdTodo = type { i32, float, float }

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare float @llvm.fabs.f32(float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_clampf(float, float, float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)
declare i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f)

declare %struct.Bounds3f @pbrt_tri_bounds(ptr, i32)
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_tri_intersect_p(ptr, i32, %struct.Vec3f, %struct.Vec3f, float)
declare %struct.Bounds3f @pbrt_shape_bounds(ptr)
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare ptr @pbrt_curve_resolve(ptr, i64, ptr)
declare %struct.Bounds3f @pbrt_curve_bounds(ptr)
declare i32 @pbrt_curve_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_curve_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

; ============================================================================
; Helpers: 3D Morton encoding (10 bits per axis -> 30-bit Morton code)
; ============================================================================

define internal i32 @left_shift3(i32 %x0) nounwind memory(none) alwaysinline {
entry:
  %c = icmp eq i32 %x0, 1024
  %x1 = select i1 %c, i32 1023, i32 %x0
  %a0 = shl i32 %x1, 16
  %a1 = or i32 %x1, %a0
  %a2 = and i32 %a1, 50331903 ; 0x030000FF
  %b0 = shl i32 %a2, 8
  %b1 = or i32 %a2, %b0
  %b2 = and i32 %b1, 50393103 ; 0x0300F00F
  %c0 = shl i32 %b2, 4
  %c1 = or i32 %b2, %c0
  %c2 = and i32 %c1, 51130563 ; 0x030C30C3
  %d0 = shl i32 %c2, 2
  %d1 = or i32 %c2, %d0
  %d2 = and i32 %d1, 153391689 ; 0x09249249
  ret i32 %d2
}

define internal i32 @encode_morton3(float %x, float %y, float %z) nounwind memory(none) alwaysinline {
entry:
  %gx = fcmp oge float %x, 0.0
  %cx0 = select i1 %gx, float %x, float 0.0
  %lx_c = fcmp ole float %cx0, 1.0
  %cx = select i1 %lx_c, float %cx0, float 1.0
  %gy = fcmp oge float %y, 0.0
  %cy0 = select i1 %gy, float %y, float 0.0
  %ly_c = fcmp ole float %cy0, 1.0
  %cy = select i1 %ly_c, float %cy0, float 1.0
  %gz = fcmp oge float %z, 0.0
  %cz0 = select i1 %gz, float %z, float 0.0
  %lz_c = fcmp ole float %cz0, 1.0
  %cz = select i1 %lz_c, float %cz0, float 1.0
  %sx = fmul float %cx, 1024.0
  %sy = fmul float %cy, 1024.0
  %sz = fmul float %cz, 1024.0
  %ix = fptosi float %sx to i32
  %iy = fptosi float %sy to i32
  %iz = fptosi float %sz to i32
  %lx = call i32 @left_shift3(i32 %ix)
  %ly = call i32 @left_shift3(i32 %iy)
  %lz = call i32 @left_shift3(i32 %iz)
  %lz2 = shl i32 %lz, 2
  %ly1 = shl i32 %ly, 1
  %m0 = or i32 %lz2, %ly1
  %m = or i32 %m0, %lx
  ret i32 %m
}

define internal float @v3_ax(%struct.Vec3f %v, i32 %ax) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %is0 = icmp eq i32 %ax, 0
  %is1 = icmp eq i32 %ax, 1
  %r12 = select i1 %is1, float %y, float %z
  %r = select i1 %is0, float %x, float %r12
  ret float %r
}

; ============================================================================
; 3-Pass 10-bit Radix Sort on MortonPrim array
; ============================================================================

define internal i32 @radix_sort_morton(ptr %arr, i32 %n) nounwind {
entry:
  %counts = alloca [1024 x i32], align 16
  %offsets = alloca [1024 x i32], align 16
  %le1 = icmp sle i32 %n, 1
  br i1 %le1, label %done, label %alloc

alloc:
  %n64 = sext i32 %n to i64
  %esize = ptrtoint ptr getelementptr (%struct.MortonPrim, ptr null, i64 1) to i64
  %bytes = mul i64 %n64, %esize
  %tmp = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  %tmp_n = icmp eq ptr %tmp, null
  br i1 %tmp_n, label %fail_oom, label %pass_loop

fail_oom:
  ret i32 0

pass_loop:
  %pass = phi i32 [ 0, %alloc ], [ %pass1, %pass_next ]
  %pdone = icmp sge i32 %pass, 3
  br i1 %pdone, label %fin_sort, label %zero_cnt

zero_cnt:
  %src = select i1 false, ptr %arr, ptr %arr
  %odd = and i32 %pass, 1
  %is_odd = icmp ne i32 %odd, 0
  %in_p = select i1 %is_odd, ptr %tmp, ptr %arr
  %out_p = select i1 %is_odd, ptr %arr, ptr %tmp
  %shift = mul i32 %pass, 10
  br label %z_loop

z_loop:
  %zi = phi i32 [ 0, %zero_cnt ], [ %zi1, %z_loop ]
  %zi64 = sext i32 %zi to i64
  %cp = getelementptr [1024 x i32], ptr %counts, i64 0, i64 %zi64
  store i32 0, ptr %cp, align 4
  %zi1 = add i32 %zi, 1
  %zmore = icmp slt i32 %zi1, 1024
  br i1 %zmore, label %z_loop, label %cnt_loop

cnt_loop:
  %ci = phi i32 [ 0, %z_loop ], [ %ci1, %cnt_loop ]
  %ci64 = sext i32 %ci to i64
  %mp = getelementptr %struct.MortonPrim, ptr %in_p, i64 %ci64
  %mcp = getelementptr %struct.MortonPrim, ptr %mp, i64 0, i32 0
  %mc = load i32, ptr %mcp, align 4
  %sh = lshr i32 %mc, %shift
  %bk = and i32 %sh, 1023
  %bk64 = zext i32 %bk to i64
  %bp = getelementptr [1024 x i32], ptr %counts, i64 0, i64 %bk64
  %bv = load i32, ptr %bp, align 4
  %bv1 = add i32 %bv, 1
  store i32 %bv1, ptr %bp, align 4
  %ci1 = add i32 %ci, 1
  %cmore = icmp slt i32 %ci1, %n
  br i1 %cmore, label %cnt_loop, label %pfx_loop

pfx_loop:
  %pi = phi i32 [ 0, %cnt_loop ], [ %pi1, %pfx_loop ]
  %sum = phi i32 [ 0, %cnt_loop ], [ %sum1, %pfx_loop ]
  %pi64 = sext i32 %pi to i64
  %op = getelementptr [1024 x i32], ptr %offsets, i64 0, i64 %pi64
  store i32 %sum, ptr %op, align 4
  %cp2 = getelementptr [1024 x i32], ptr %counts, i64 0, i64 %pi64
  %cv2 = load i32, ptr %cp2, align 4
  %sum1 = add i32 %sum, %cv2
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, 1024
  br i1 %pmore, label %pfx_loop, label %scat_loop

scat_loop:
  %si = phi i32 [ 0, %pfx_loop ], [ %si1, %scat_loop ]
  %si64 = sext i32 %si to i64
  %smp = getelementptr %struct.MortonPrim, ptr %in_p, i64 %si64
  %smcp = getelementptr %struct.MortonPrim, ptr %smp, i64 0, i32 0
  %smc = load i32, ptr %smcp, align 4
  %ssh = lshr i32 %smc, %shift
  %sbk = and i32 %ssh, 1023
  %sbk64 = zext i32 %sbk to i64
  %sop = getelementptr [1024 x i32], ptr %offsets, i64 0, i64 %sbk64
  %dst_i = load i32, ptr %sop, align 4
  %dst_i1 = add i32 %dst_i, 1
  store i32 %dst_i1, ptr %sop, align 4
  %dst64 = sext i32 %dst_i to i64
  %dmp = getelementptr %struct.MortonPrim, ptr %out_p, i64 %dst64
  %mv = load %struct.MortonPrim, ptr %smp, align 4
  store %struct.MortonPrim %mv, ptr %dmp, align 4
  %si1 = add i32 %si, 1
  %smore = icmp slt i32 %si1, %n
  br i1 %smore, label %scat_loop, label %pass_next

pass_next:
  %pass1 = add i32 %pass, 1
  br label %pass_loop

fin_sort:
  ; 3 passes (0->tmp, 1->arr, 2->tmp) => final sorted data is in tmp; copy to arr
  call void @llvm.memcpy.p0.p0.i64(ptr %arr, ptr %tmp, i64 %bytes, i1 false)
  call void @lml_free(ptr %tmp)
  br label %done

done:
  ret i32 1
}

; ============================================================================
; HLBVH Recursive LBVH Builder (binary search split on Morton bit, fallback median)
; Directly emits DFS pre-order LinearBVHNode array!
; ============================================================================

define internal i32 @hlbvh_build_rec(ptr %mprims, i32 %start, i32 %end, i32 %bit, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p) nounwind {
entry:
  %nidx = load i32, ptr %node_cnt_p, align 4
  %nidx1 = add i32 %nidx, 1
  store i32 %nidx1, ptr %node_cnt_p, align 4
  %nidx64 = sext i32 %nidx to i64
  %node = getelementptr %struct.LinearBVHNode, ptr %nodes, i64 %nidx64

  %cnt = sub i32 %end, %start
  %empty_b = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %bnd_loop

bnd_loop:
  %bi = phi i32 [ %start, %entry ], [ %bi1, %bnd_loop ]
  %b_acc = phi %struct.Bounds3f [ %empty_b, %entry ], [ %b_acc1, %bnd_loop ]
  %bi64 = sext i32 %bi to i64
  %mp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %bi64
  %bp = getelementptr %struct.MortonPrim, ptr %mp, i64 0, i32 3
  %pb = load %struct.Bounds3f, ptr %bp, align 4
  %b_acc1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %b_acc, %struct.Bounds3f %pb)
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, %end
  br i1 %bmore, label %bnd_loop, label %chk_leaf

chk_leaf:
  %nf0 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 0
  store %struct.Bounds3f %b_acc1, ptr %nf0, align 4
  %is_small = icmp sle i32 %cnt, 4
  br i1 %is_small, label %make_leaf, label %chk_bits

chk_bits:
  %no_bits = icmp slt i32 %bit, 0
  br i1 %no_bits, label %median_split, label %find_split

make_leaf:
  %first_o = load i32, ptr %ord_cnt_p, align 4
  br label %cp_leaf
cp_leaf:
  %li = phi i32 [ %start, %make_leaf ], [ %li1, %cp_leaf ]
  %oi = phi i32 [ %first_o, %make_leaf ], [ %oi1, %cp_leaf ]
  %li64 = sext i32 %li to i64
  %lmp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %li64
  %lmid_p = getelementptr %struct.MortonPrim, ptr %lmp, i64 0, i32 1
  %lpid_p = getelementptr %struct.MortonPrim, ptr %lmp, i64 0, i32 2
  %lmid = load i32, ptr %lmid_p, align 4
  %lpid = load i32, ptr %lpid_p, align 4
  %oi64 = sext i32 %oi to i64
  %op = getelementptr %struct.BVHPrimRef, ptr %ordered, i64 %oi64
  %o0 = getelementptr %struct.BVHPrimRef, ptr %op, i64 0, i32 0
  %o1 = getelementptr %struct.BVHPrimRef, ptr %op, i64 0, i32 1
  store i32 %lmid, ptr %o0, align 4
  store i32 %lpid, ptr %o1, align 4
  %li1 = add i32 %li, 1
  %oi1 = add i32 %oi, 1
  %lmore = icmp slt i32 %li1, %end
  br i1 %lmore, label %cp_leaf, label %fin_leaf

fin_leaf:
  store i32 %oi1, ptr %ord_cnt_p, align 4
  %nf1 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  %nf2 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 2
  %nf3 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 3
  store i32 %first_o, ptr %nf1, align 4
  %cnt16 = trunc i32 %cnt to i16
  store i16 %cnt16, ptr %nf2, align 2
  store i8 0, ptr %nf3, align 1
  ret i32 %nidx

find_split:
  ; Find highest bit <= %bit where first and last Morton codes differ
  %s64 = sext i32 %start to i64
  %em1 = sub i32 %end, 1
  %e64 = sext i32 %em1 to i64
  %mp_s = getelementptr %struct.MortonPrim, ptr %mprims, i64 %s64
  %mp_e = getelementptr %struct.MortonPrim, ptr %mprims, i64 %e64
  %mc_s = load i32, ptr %mp_s, align 4
  %mc_e = load i32, ptr %mp_e, align 4
  br label %bit_scan

bit_scan:
  %bcur = phi i32 [ %bit, %find_split ], [ %bnext, %bit_step ]
  %bdone = icmp slt i32 %bcur, 0
  br i1 %bdone, label %median_split, label %bit_chk
bit_chk:
  %mask = shl i32 1, %bcur
  %ms = and i32 %mc_s, %mask
  %me = and i32 %mc_e, %mask
  %diff = icmp ne i32 %ms, %me
  br i1 %diff, label %bsearch_init, label %bit_step
bit_step:
  %bnext = sub i32 %bcur, 1
  br label %bit_scan

bsearch_init:
  br label %bsearch
bsearch:
  %lo = phi i32 [ %start, %bsearch_init ], [ %lo_n, %bsearch ]
  %hi = phi i32 [ %em1, %bsearch_init ], [ %hi_n, %bsearch ]
  %dif = sub i32 %hi, %lo
  %mid_off = ashr i32 %dif, 1
  %mid = add i32 %lo, %mid_off
  %m64 = sext i32 %mid to i64
  %mpm = getelementptr %struct.MortonPrim, ptr %mprims, i64 %m64
  %mcm = load i32, ptr %mpm, align 4
  %mm = and i32 %mcm, %mask
  %same = icmp eq i32 %mm, %ms
  %lo_n = select i1 %same, i32 %mid, i32 %lo
  %hi_n = select i1 %same, i32 %hi, i32 %mid
  %gap = sub i32 %hi_n, %lo_n
  %more_bs = icmp sgt i32 %gap, 1
  br i1 %more_bs, label %bsearch, label %bsearch_done
bsearch_done:
  %split_bs = add i32 %lo_n, 1
  %nb_bs = sub i32 %bcur, 1
  %ax_bs = srem i32 %bcur, 3
  br label %recurse

median_split:
  %half = ashr i32 %cnt, 1
  %split_m = add i32 %start, %half
  %ax_m = call i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f %b_acc1)
  br label %recurse

recurse:
  %split = phi i32 [ %split_bs, %bsearch_done ], [ %split_m, %median_split ]
  %next_bit = phi i32 [ %nb_bs, %bsearch_done ], [ -1, %median_split ]
  %ax = phi i32 [ %ax_bs, %bsearch_done ], [ %ax_m, %median_split ]
  %left = call i32 @hlbvh_build_rec(ptr %mprims, i32 %start, i32 %split, i32 %next_bit, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p)
  %right = call i32 @hlbvh_build_rec(ptr %mprims, i32 %split, i32 %end, i32 %next_bit, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p)
  %if1 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  %if2 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 2
  %if3 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 3
  store i32 %right, ptr %if1, align 4
  store i16 0, ptr %if2, align 2
  %ax8 = trunc i32 %ax to i8
  store i8 %ax8, ptr %if3, align 1
  ret i32 %nidx
}

; Public entry: @pbrt_hlbvh_build (same signature as @pbrt_bvh_build_all)
define dso_local void @pbrt_hlbvh_build(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %node_cnt = alloca i32, align 4
  %ord_cnt = alloca i32, align 4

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
  store ptr null, ptr %f0, align 8
  store i32 0, ptr %f1, align 4
  store ptr null, ptr %f2, align 8
  store i32 0, ptr %f3, align 4
  store ptr %meshes, ptr %f4, align 8
  store i32 %n_meshes, ptr %f5, align 4
  %eb = call %struct.Bounds3f @pbrt_bounds3_empty()
  store %struct.Bounds3f %eb, ptr %f6, align 4
  store ptr %shapes, ptr %f7, align 8
  store i32 %n_shapes, ptr %f8, align 4
  store ptr %curves, ptr %f9, align 8
  store i32 %n_curves, ptr %f10, align 4
  store ptr null, ptr %f11, align 8

  ; Count total primitives
  br label %cnt_m
cnt_m:
  %mi = phi i32 [ 0, %entry ], [ %mi1, %cnt_m_step ]
  %ntot0_64 = phi i64 [ 0, %entry ], [ %ntot_m64, %cnt_m_step ]
  %md = icmp sge i32 %mi, %n_meshes
  br i1 %md, label %cnt_done, label %cnt_m_step
cnt_m_step:
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mi64
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 1
  %nt = load i32, ptr %ntp, align 4
  %nt_p = icmp sgt i32 %nt, 0
  %nt_c = select i1 %nt_p, i32 %nt, i32 0
  %nt64 = sext i32 %nt_c to i64
  %ntot_m64 = add i64 %ntot0_64, %nt64
  %mi1 = add i32 %mi, 1
  br label %cnt_m

cnt_done:
  %ns_p = icmp sgt i32 %n_shapes, 0
  %ns_c = select i1 %ns_p, i32 %n_shapes, i32 0
  %nc_p = icmp sgt i32 %n_curves, 0
  %nc_c = select i1 %nc_p, i32 %n_curves, i32 0
  %ns64 = sext i32 %ns_c to i64
  %nc64 = sext i32 %nc_c to i64
  %ntot1_64 = add i64 %ntot0_64, %ns64
  %ntot64 = add i64 %ntot1_64, %nc64
  %empty0 = icmp sle i64 %ntot64, 0
  %too_big = icmp sgt i64 %ntot64, 536870912
  %empty = or i1 %empty0, %too_big
  br i1 %empty, label %ret, label %alloc_p

alloc_p:
  %ntot = trunc i64 %ntot64 to i32
  %msz = ptrtoint ptr getelementptr (%struct.MortonPrim, ptr null, i64 1) to i64
  %mbytes = mul i64 %ntot64, %msz
  %mprims = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %mbytes)
  %mp_n = icmp eq ptr %mprims, null
  br i1 %mp_n, label %ret, label %pop_m

pop_m:
  %pmi = phi i32 [ 0, %alloc_p ], [ %pmi1, %pop_m_next ]
  %pidx_m = phi i32 [ 0, %alloc_p ], [ %pidx_t, %pop_m_next ]
  %wb_m = phi %struct.Bounds3f [ %eb, %alloc_p ], [ %wb_t, %pop_m_next ]
  %cb_m = phi %struct.Bounds3f [ %eb, %alloc_p ], [ %cb_t, %pop_m_next ]
  %pmd = icmp sge i32 %pmi, %n_meshes
  br i1 %pmd, label %pop_sh, label %pop_t_init
pop_t_init:
  %pmi64 = sext i32 %pmi to i64
  %pmp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %pmi64
  %pntp = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 1
  %pnt = load i32, ptr %pntp, align 4
  br label %pop_t
pop_t:
  %ti = phi i32 [ 0, %pop_t_init ], [ %ti1, %pop_t_step ]
  %pidx_t = phi i32 [ %pidx_m, %pop_t_init ], [ %pidx_t1, %pop_t_step ]
  %wb_t = phi %struct.Bounds3f [ %wb_m, %pop_t_init ], [ %wb_t1, %pop_t_step ]
  %cb_t = phi %struct.Bounds3f [ %cb_m, %pop_t_init ], [ %cb_t1, %pop_t_step ]
  %td = icmp sge i32 %ti, %pnt
  br i1 %td, label %pop_m_next, label %pop_t_step
pop_t_step:
  %tb = call %struct.Bounds3f @pbrt_tri_bounds(ptr %pmp, i32 %ti)
  %tp0 = extractvalue %struct.Bounds3f %tb, 0
  %tp1 = extractvalue %struct.Bounds3f %tb, 1
  %tcx0 = extractvalue %struct.Vec3f %tp0, 0
  %tcy0 = extractvalue %struct.Vec3f %tp0, 1
  %tcz0 = extractvalue %struct.Vec3f %tp0, 2
  %tcx1 = extractvalue %struct.Vec3f %tp1, 0
  %tcy1 = extractvalue %struct.Vec3f %tp1, 1
  %tcz1 = extractvalue %struct.Vec3f %tp1, 2
  %txs = fadd float %tcx0, %tcx1
  %tys = fadd float %tcy0, %tcy1
  %tzs = fadd float %tcz0, %tcz1
  %tcx = fmul float 0.5, %txs
  %tcy = fmul float 0.5, %tys
  %tcz = fmul float 0.5, %tzs
  %tc = call %struct.Vec3f @pbrt_vec3_make(float %tcx, float %tcy, float %tcz)
  %wb_t1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_t, %struct.Bounds3f %tb)
  %cb_t1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %cb_t, %struct.Vec3f %tc)
  %pt64 = sext i32 %pidx_t to i64
  %dest = getelementptr %struct.MortonPrim, ptr %mprims, i64 %pt64
  %df1 = getelementptr %struct.MortonPrim, ptr %dest, i64 0, i32 1
  %df2 = getelementptr %struct.MortonPrim, ptr %dest, i64 0, i32 2
  %df3 = getelementptr %struct.MortonPrim, ptr %dest, i64 0, i32 3
  %df4 = getelementptr %struct.MortonPrim, ptr %dest, i64 0, i32 4
  store i32 %pmi, ptr %df1, align 4
  store i32 %ti, ptr %df2, align 4
  store %struct.Bounds3f %tb, ptr %df3, align 4
  store %struct.Vec3f %tc, ptr %df4, align 4
  %pidx_t1 = add i32 %pidx_t, 1
  %ti1 = add i32 %ti, 1
  br label %pop_t
pop_m_next:
  %pmi1 = add i32 %pmi, 1
  br label %pop_m

pop_sh:
  %shi = phi i32 [ 0, %pop_m ], [ %shi1, %pop_sh_step ]
  %pidx_s = phi i32 [ %pidx_m, %pop_m ], [ %pidx_s1, %pop_sh_step ]
  %wb_s = phi %struct.Bounds3f [ %wb_m, %pop_m ], [ %wb_s1, %pop_sh_step ]
  %cb_s = phi %struct.Bounds3f [ %cb_m, %pop_m ], [ %cb_s1, %pop_sh_step ]
  %shd = icmp sge i32 %shi, %n_shapes
  br i1 %shd, label %pop_cv, label %pop_sh_step
pop_sh_step:
  %shi64 = sext i32 %shi to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %shi64
  %sb = call %struct.Bounds3f @pbrt_shape_bounds(ptr %shp)
  %sp0 = extractvalue %struct.Bounds3f %sb, 0
  %sp1 = extractvalue %struct.Bounds3f %sb, 1
  %sx0 = extractvalue %struct.Vec3f %sp0, 0
  %sy0 = extractvalue %struct.Vec3f %sp0, 1
  %sz0 = extractvalue %struct.Vec3f %sp0, 2
  %sx1 = extractvalue %struct.Vec3f %sp1, 0
  %sy1 = extractvalue %struct.Vec3f %sp1, 1
  %sz1 = extractvalue %struct.Vec3f %sp1, 2
  %sxs = fadd float %sx0, %sx1
  %sys = fadd float %sy0, %sy1
  %szs = fadd float %sz0, %sz1
  %scx = fmul float 0.5, %sxs
  %scy = fmul float 0.5, %sys
  %scz = fmul float 0.5, %szs
  %sc = call %struct.Vec3f @pbrt_vec3_make(float %scx, float %scy, float %scz)
  %wb_s1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_s, %struct.Bounds3f %sb)
  %cb_s1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %cb_s, %struct.Vec3f %sc)
  %ps64 = sext i32 %pidx_s to i64
  %sdest = getelementptr %struct.MortonPrim, ptr %mprims, i64 %ps64
  %sf1 = getelementptr %struct.MortonPrim, ptr %sdest, i64 0, i32 1
  %sf2 = getelementptr %struct.MortonPrim, ptr %sdest, i64 0, i32 2
  %sf3 = getelementptr %struct.MortonPrim, ptr %sdest, i64 0, i32 3
  %sf4 = getelementptr %struct.MortonPrim, ptr %sdest, i64 0, i32 4
  store i32 -1, ptr %sf1, align 4
  store i32 %shi, ptr %sf2, align 4
  store %struct.Bounds3f %sb, ptr %sf3, align 4
  store %struct.Vec3f %sc, ptr %sf4, align 4
  %pidx_s1 = add i32 %pidx_s, 1
  %shi1 = add i32 %shi, 1
  br label %pop_sh

pop_cv:
  %cvi = phi i32 [ 0, %pop_sh ], [ %cvi1, %pop_cv_step ]
  %pidx_c = phi i32 [ %pidx_s, %pop_sh ], [ %pidx_c1, %pop_cv_step ]
  %wb_c = phi %struct.Bounds3f [ %wb_s, %pop_sh ], [ %wb_c1, %pop_cv_step ]
  %cb_c = phi %struct.Bounds3f [ %cb_s, %pop_sh ], [ %cb_c1, %pop_cv_step ]
  %cvd = icmp sge i32 %cvi, %n_curves
  br i1 %cvd, label %encode_codes, label %pop_cv_step
pop_cv_step:
  %cvi64 = sext i32 %cvi to i64
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %cvi64, ptr %resolved_curve)
  %cvb = call %struct.Bounds3f @pbrt_curve_bounds(ptr %cvp)
  %cp0 = extractvalue %struct.Bounds3f %cvb, 0
  %cp1 = extractvalue %struct.Bounds3f %cvb, 1
  %cx0 = extractvalue %struct.Vec3f %cp0, 0
  %cy0 = extractvalue %struct.Vec3f %cp0, 1
  %cz0 = extractvalue %struct.Vec3f %cp0, 2
  %cx1 = extractvalue %struct.Vec3f %cp1, 0
  %cy1 = extractvalue %struct.Vec3f %cp1, 1
  %cz1 = extractvalue %struct.Vec3f %cp1, 2
  %cxs = fadd float %cx0, %cx1
  %cys = fadd float %cy0, %cy1
  %czs = fadd float %cz0, %cz1
  %ccx = fmul float 0.5, %cxs
  %ccy = fmul float 0.5, %cys
  %ccz = fmul float 0.5, %czs
  %cc = call %struct.Vec3f @pbrt_vec3_make(float %ccx, float %ccy, float %ccz)
  %wb_c1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_c, %struct.Bounds3f %cvb)
  %cb_c1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %cb_c, %struct.Vec3f %cc)
  %pc64 = sext i32 %pidx_c to i64
  %cdest = getelementptr %struct.MortonPrim, ptr %mprims, i64 %pc64
  %cf1 = getelementptr %struct.MortonPrim, ptr %cdest, i64 0, i32 1
  %cf2 = getelementptr %struct.MortonPrim, ptr %cdest, i64 0, i32 2
  %cf3 = getelementptr %struct.MortonPrim, ptr %cdest, i64 0, i32 3
  %cf4 = getelementptr %struct.MortonPrim, ptr %cdest, i64 0, i32 4
  store i32 -2, ptr %cf1, align 4
  store i32 %cvi, ptr %cf2, align 4
  store %struct.Bounds3f %cvb, ptr %cf3, align 4
  store %struct.Vec3f %cc, ptr %cf4, align 4
  %pidx_c1 = add i32 %pidx_c, 1
  %cvi1 = add i32 %cvi, 1
  br label %pop_cv

encode_codes:
  store %struct.Bounds3f %wb_c, ptr %f6, align 4
  %cmin = extractvalue %struct.Bounds3f %cb_c, 0
  %cmax = extractvalue %struct.Bounds3f %cb_c, 1
  %mnx = extractvalue %struct.Vec3f %cmin, 0
  %mny = extractvalue %struct.Vec3f %cmin, 1
  %mnz = extractvalue %struct.Vec3f %cmin, 2
  %mxx = extractvalue %struct.Vec3f %cmax, 0
  %mxy = extractvalue %struct.Vec3f %cmax, 1
  %mxz = extractvalue %struct.Vec3f %cmax, 2
  %ex0 = fsub float %mxx, %mnx
  %ey0 = fsub float %mxy, %mny
  %ez0 = fsub float %mxz, %mnz
  %ex = call float @llvm.maxnum.f32(float %ex0, float 0x3E7AD7F2A0000000)
  %ey = call float @llvm.maxnum.f32(float %ey0, float 0x3E7AD7F2A0000000)
  %ez = call float @llvm.maxnum.f32(float %ez0, float 0x3E7AD7F2A0000000)
  br label %enc_loop

enc_loop:
  %ei = phi i32 [ 0, %encode_codes ], [ %ei1, %enc_loop ]
  %ei64 = sext i32 %ei to i64
  %emp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %ei64
  %ef4 = getelementptr %struct.MortonPrim, ptr %emp, i64 0, i32 4
  %ec = load %struct.Vec3f, ptr %ef4, align 4
  %vx = extractvalue %struct.Vec3f %ec, 0
  %vy = extractvalue %struct.Vec3f %ec, 1
  %vz = extractvalue %struct.Vec3f %ec, 2
  %dx = fsub float %vx, %mnx
  %dy = fsub float %vy, %mny
  %dz = fsub float %vz, %mnz
  %ox = fdiv float %dx, %ex
  %oy = fdiv float %dy, %ey
  %oz = fdiv float %dz, %ez
  %code = call i32 @encode_morton3(float %ox, float %oy, float %oz)
  store i32 %code, ptr %emp, align 4
  %ei1 = add i32 %ei, 1
  %emore = icmp slt i32 %ei1, %ntot
  br i1 %emore, label %enc_loop, label %sort_build

sort_build:
  %sort_ok = call i32 @radix_sort_morton(ptr %mprims, i32 %ntot)
  %s_fail = icmp eq i32 %sort_ok, 0
  br i1 %s_fail, label %hl_fail_m, label %hl_alloc_out

hl_fail_m:
  call void @lml_free(ptr %mprims)
  br label %ret

hl_alloc_out:
  %max_nodes = mul i64 %ntot64, 2
  %nbytes = mul i64 %max_nodes, ptrtoint (ptr getelementptr (%struct.LinearBVHNode, ptr null, i32 1) to i64) ; sizeof(LinearBVHNode)
  %pbytes = shl i64 %ntot64, 3    ; 8 bytes per BVHPrimRef
  %nodes = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  %ordered = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pbytes)
  %nd_n = icmp eq ptr %nodes, null
  %or_n = icmp eq ptr %ordered, null
  %hl_oom = or i1 %nd_n, %or_n
  br i1 %hl_oom, label %hl_fail_out, label %hl_go

hl_fail_out:
  call void @lml_free(ptr %mprims)
  call void @lml_free(ptr %nodes)
  call void @lml_free(ptr %ordered)
  br label %ret

hl_go:
  store i32 0, ptr %node_cnt, align 4
  store i32 0, ptr %ord_cnt, align 4
  %root = call i32 @hlbvh_build_rec(ptr %mprims, i32 0, i32 %ntot, i32 29, ptr %nodes, ptr %node_cnt, ptr %ordered, ptr %ord_cnt)
  call void @lml_free(ptr %mprims)
  %nc = load i32, ptr %node_cnt, align 4
  store ptr %nodes, ptr %f0, align 8
  store i32 %nc, ptr %f1, align 4
  store ptr %ordered, ptr %f2, align 8
  store i32 %ntot, ptr %f3, align 4
  br label %ret

ret:
  ret void
}

; ============================================================================
; KdTreeAggregate (`Accelerator "kdtree"`): SAH Split-Plane Kd-Tree
; ============================================================================

define internal i32 @kd_alloc_node(ptr %kd) nounwind {
entry:
  %np = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %cntp = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 1
  %capp = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 2
  %cnt = load i32, ptr %cntp, align 4
  %cap = load i32, ptr %capp, align 4
  %need = icmp sge i32 %cnt, %cap
  br i1 %need, label %grow, label %ret_n
grow:
  %ov_c = icmp sge i32 %cap, 268435456
  br i1 %ov_c, label %fail_n, label %do_grow
do_grow:
  %ncap0 = mul i32 %cap, 2
  %z = icmp sle i32 %cap, 0
  %ncap = select i1 %z, i32 1024, i32 %ncap0
  %ncap64 = sext i32 %ncap to i64
  %nbytes = mul i64 %ncap64, ptrtoint (ptr getelementptr (%struct.KdNode, ptr null, i32 1) to i64) ; sizeof(KdNode)
  %nmem = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  %nm_n = icmp eq ptr %nmem, null
  br i1 %nm_n, label %fail_n, label %alloc_ok_n
fail_n:
  ret i32 -1
alloc_ok_n:
  %old = load ptr, ptr %np, align 8
  %has = icmp ne ptr %old, null
  br i1 %has, label %cp, label %st
cp:
  %c64 = sext i32 %cnt to i64
  %ob = mul i64 %c64, ptrtoint (ptr getelementptr (%struct.KdNode, ptr null, i32 1) to i64)
  call void @llvm.memcpy.p0.p0.i64(ptr %nmem, ptr %old, i64 %ob, i1 false)
  call void @lml_free(ptr %old)
  br label %st
st:
  store ptr %nmem, ptr %np, align 8
  store i32 %ncap, ptr %capp, align 4
  br label %ret_n
ret_n:
  %cnt1 = add i32 %cnt, 1
  store i32 %cnt1, ptr %cntp, align 4
  ret i32 %cnt
}

define internal i32 @kd_push_indices(ptr %kd, ptr %ids, i32 %count) nounwind {
entry:
  %ap = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %cntp = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 4
  %capp = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 5
  %cnt = load i32, ptr %cntp, align 4
  %cap = load i32, ptr %capp, align 4
  %cnt64_chk = sext i32 %cnt to i64
  %c64_chk = sext i32 %count to i64
  %need_n64 = add i64 %cnt64_chk, %c64_chk
  %ov_i = icmp sgt i64 %need_n64, 536870912
  br i1 %ov_i, label %fail_i, label %chk_grow
fail_i:
  ret i32 -1
chk_grow:
  %need_n = trunc i64 %need_n64 to i32
  %need = icmp sgt i32 %need_n, %cap
  br i1 %need, label %grow, label %copy_in
grow:
  %cap64 = sext i32 %cap to i64
  %dbl64 = shl i64 %cap64, 1
  %z = icmp sle i32 %cap, 0
  %c0_64 = select i1 %z, i64 1024, i64 %dbl64
  %sm = icmp slt i64 %c0_64, %need_n64
  %ncap64_0 = select i1 %sm, i64 %need_n64, i64 %c0_64
  %hi_c = icmp sgt i64 %ncap64_0, 536870912
  %ncap64 = select i1 %hi_c, i64 536870912, i64 %ncap64_0
  %ncap = trunc i64 %ncap64 to i32
  %nb = shl i64 %ncap64, 2
  %nmem = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %nm_n = icmp eq ptr %nmem, null
  br i1 %nm_n, label %fail_i, label %grow_ok
grow_ok:
  %old = load ptr, ptr %ap, align 8
  %has = icmp ne ptr %old, null
  br i1 %has, label %cp_old, label %st_new
cp_old:
  %c64 = sext i32 %cnt to i64
  %ob = shl i64 %c64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %nmem, ptr %old, i64 %ob, i1 false)
  call void @lml_free(ptr %old)
  br label %st_new
st_new:
  store ptr %nmem, ptr %ap, align 8
  store i32 %ncap, ptr %capp, align 4
  br label %copy_in
copy_in:
  %arr = load ptr, ptr %ap, align 8
  %cnt64 = sext i32 %cnt to i64
  %dst = getelementptr i32, ptr %arr, i64 %cnt64
  %c_i64 = sext i32 %count to i64
  %ib = shl i64 %c_i64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %ids, i64 %ib, i1 false)
  store i32 %need_n, ptr %cntp, align 4
  ret i32 %cnt
}

define internal i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %nbnd, ptr %pbounds, ptr %pids, i32 %n, i32 %depth) nounwind {
entry:
  %nidx = call i32 @kd_alloc_node(ptr %kd)
  %nidx_bad = icmp slt i32 %nidx, 0
  br i1 %nidx_bad, label %ret_err, label %chk_base
ret_err:
  ret i32 -1
chk_base:
  %is_leaf0 = icmp sle i32 %n, 4
  %is_leaf1 = icmp sle i32 %depth, 0
  %mk_leaf = or i1 %is_leaf0, %is_leaf1
  br i1 %mk_leaf, label %make_leaf, label %eval_sah

make_leaf:
  %first = call i32 @kd_push_indices(ptr %kd, ptr %pids, i32 %n)
  %first_bad = icmp slt i32 %first, 0
  br i1 %first_bad, label %ret_err, label %store_leaf
store_leaf:
  %np = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %nodes = load ptr, ptr %np, align 8
  %n64 = sext i32 %nidx to i64
  %nd = getelementptr %struct.KdNode, ptr %nodes, i64 %n64
  %fl0 = shl i32 %n, 2
  %fl = or i32 %fl0, 3 ; axis=3 => leaf
  %f0 = getelementptr %struct.KdNode, ptr %nd, i64 0, i32 0
  %f1 = getelementptr %struct.KdNode, ptr %nd, i64 0, i32 1
  store i32 %fl, ptr %f0, align 4
  %first_f = bitcast i32 %first to float
  store float %first_f, ptr %f1, align 4
  ret i32 %nidx

eval_sah:
  ; Evaluate 8 SAH split candidates along longest axis (fallback to other axes if degenerate)
  %bmin = extractvalue %struct.Bounds3f %nbnd, 0
  %bmax = extractvalue %struct.Bounds3f %nbnd, 1
  %ax = call i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f %nbnd)
  %lo_a = call float @v3_ax(%struct.Vec3f %bmin, i32 %ax)
  %hi_a = call float @v3_ax(%struct.Vec3f %bmax, i32 %ax)
  %span = fsub float %hi_a, %lo_a
  %degen = fcmp ule float %span, 0x3EB0C6F7A0000000
  br i1 %degen, label %make_leaf, label %sah_init

sah_init:
  %sa_tot = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %nbnd)
  %sa_bad = fcmp ule float %sa_tot, 0.0
  br i1 %sa_bad, label %make_leaf, label %sah_init_ok
sah_init_ok:
  %inv_sa = fdiv float 1.0, %sa_tot
  %nf = sitofp i32 %n to float
  %leaf_cost = fmul float 80.0, %nf
  %ax1 = add i32 %ax, 1
  %o1 = srem i32 %ax1, 3
  %ax2 = add i32 %ax, 2
  %o2 = srem i32 %ax2, 3
  %d1_hi = call float @v3_ax(%struct.Vec3f %bmax, i32 %o1)
  %d1_lo = call float @v3_ax(%struct.Vec3f %bmin, i32 %o1)
  %d2_hi = call float @v3_ax(%struct.Vec3f %bmax, i32 %o2)
  %d2_lo = call float @v3_ax(%struct.Vec3f %bmin, i32 %o2)
  %d1 = fsub float %d1_hi, %d1_lo
  %d2 = fsub float %d2_hi, %d2_lo
  %d1d2 = fmul float %d1, %d2
  %d1p2 = fadd float %d1, %d2
  br label %cand_loop

cand_loop:
  %ci = phi i32 [ 1, %sah_init_ok ], [ %ci1, %cand_next ]
  %best_c = phi float [ %leaf_cost, %sah_init_ok ], [ %best_c1, %cand_next ]
  %best_t = phi float [ 0.0, %sah_init_ok ], [ %best_t1, %cand_next ]
  %best_ok = phi i32 [ 0, %sah_init_ok ], [ %best_ok1, %cand_next ]
  %cdone = icmp sge i32 %ci, 8
  br i1 %cdone, label %sah_done, label %cand_eval

cand_eval:
  %cif = sitofp i32 %ci to float
  %frac = fmul float %cif, 0.125
  %off = fmul float %frac, %span
  %t_sp = fadd float %lo_a, %off
  br label %cnt_p

cnt_p:
  %pi = phi i32 [ 0, %cand_eval ], [ %pi1, %cnt_p ]
  %nl = phi i32 [ 0, %cand_eval ], [ %nl1, %cnt_p ]
  %nr = phi i32 [ 0, %cand_eval ], [ %nr1, %cnt_p ]
  %pi64 = sext i32 %pi to i64
  %pid_p = getelementptr i32, ptr %pids, i64 %pi64
  %pid = load i32, ptr %pid_p, align 4
  %pid64 = sext i32 %pid to i64
  %pbp = getelementptr %struct.Bounds3f, ptr %pbounds, i64 %pid64
  %pb = load %struct.Bounds3f, ptr %pbp, align 4
  %pmin = extractvalue %struct.Bounds3f %pb, 0
  %pmax = extractvalue %struct.Bounds3f %pb, 1
  %plo = call float @v3_ax(%struct.Vec3f %pmin, i32 %ax)
  %phi_v = call float @v3_ax(%struct.Vec3f %pmax, i32 %ax)
  %in_l = fcmp ole float %plo, %t_sp
  %in_r = fcmp oge float %phi_v, %t_sp
  %il_i = zext i1 %in_l to i32
  %ir_i = zext i1 %in_r to i32
  %nl1 = add i32 %nl, %il_i
  %nr1 = add i32 %nr, %ir_i
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, %n
  br i1 %pmore, label %cnt_p, label %cand_cost

cand_cost:
  %dl = fsub float %t_sp, %lo_a
  %dr = fsub float %hi_a, %t_sp
  %sl0 = fmul float %dl, %d1p2
  %sl1 = fadd float %d1d2, %sl0
  %sl = fmul float 2.0, %sl1
  %sr0 = fmul float %dr, %d1p2
  %sr1 = fadd float %d1d2, %sr0
  %sr = fmul float 2.0, %sr1
  %pl = fmul float %sl, %inv_sa
  %pr = fmul float %sr, %inv_sa
  %nlf = sitofp i32 %nl1 to float
  %nrf = sitofp i32 %nr1 to float
  %cl = fmul float %pl, %nlf
  %cr = fmul float %pr, %nrf
  %csum = fadd float %cl, %cr
  %ez0 = icmp eq i32 %nl1, 0
  %ez1 = icmp eq i32 %nr1, 0
  %has_e = or i1 %ez0, %ez1
  %ebon = select i1 %has_e, float 0.5, float 1.0
  %c_ic = fmul float 80.0, %csum
  %c_eb = fmul float %ebon, %c_ic
  %cost = fadd float 15.0, %c_eb
  ; Reject splits that fail to reduce either side
  %red_l = icmp slt i32 %nl1, %n
  %red_r = icmp slt i32 %nr1, %n
  %reduces = or i1 %red_l, %red_r
  %better0 = fcmp olt float %cost, %best_c
  %better = and i1 %better0, %reduces
  %best_c1 = select i1 %better, float %cost, float %best_c
  %best_t1 = select i1 %better, float %t_sp, float %best_t
  %best_ok1 = select i1 %better, i32 1, i32 %best_ok
  br label %cand_next

cand_next:
  %ci1 = add i32 %ci, 1
  br label %cand_loop

sah_done:
  %found = icmp ne i32 %best_ok, 0
  br i1 %found, label %do_split, label %make_leaf

do_split:
  %n64_s = sext i32 %n to i64
  %sbytes = shl i64 %n64_s, 2
  %l_ids = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sbytes)
  %r_ids = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sbytes)
  %ln = icmp eq ptr %l_ids, null
  %rn = icmp eq ptr %r_ids, null
  %lr_oom = or i1 %ln, %rn
  br i1 %lr_oom, label %fail_split, label %part_loop

fail_split:
  call void @lml_free(ptr %l_ids)
  call void @lml_free(ptr %r_ids)
  ret i32 -1

part_loop:
  %qi = phi i32 [ 0, %do_split ], [ %qi1, %part_next ]
  %ql = phi i32 [ 0, %do_split ], [ %ql1, %part_next ]
  %qr = phi i32 [ 0, %do_split ], [ %qr1, %part_next ]
  %qi64 = sext i32 %qi to i64
  %qpid_p = getelementptr i32, ptr %pids, i64 %qi64
  %qpid = load i32, ptr %qpid_p, align 4
  %qpid64 = sext i32 %qpid to i64
  %qpbp = getelementptr %struct.Bounds3f, ptr %pbounds, i64 %qpid64
  %qpb = load %struct.Bounds3f, ptr %qpbp, align 4
  %qpmin = extractvalue %struct.Bounds3f %qpb, 0
  %qpmax = extractvalue %struct.Bounds3f %qpb, 1
  %qlo = call float @v3_ax(%struct.Vec3f %qpmin, i32 %ax)
  %qhi = call float @v3_ax(%struct.Vec3f %qpmax, i32 %ax)
  %go_l = fcmp ole float %qlo, %best_t
  br i1 %go_l, label %add_l, label %chk_r
add_l:
  %ql64 = sext i32 %ql to i64
  %lp = getelementptr i32, ptr %l_ids, i64 %ql64
  store i32 %qpid, ptr %lp, align 4
  %ql_a = add i32 %ql, 1
  br label %chk_r
chk_r:
  %ql1 = phi i32 [ %ql, %part_loop ], [ %ql_a, %add_l ]
  %go_r = fcmp oge float %qhi, %best_t
  br i1 %go_r, label %add_r, label %part_next
add_r:
  %qr64 = sext i32 %qr to i64
  %rp = getelementptr i32, ptr %r_ids, i64 %qr64
  store i32 %qpid, ptr %rp, align 4
  %qr_a = add i32 %qr, 1
  br label %part_next
part_next:
  %qr1 = phi i32 [ %qr, %chk_r ], [ %qr_a, %add_r ]
  %qi1 = add i32 %qi, 1
  %qmore = icmp slt i32 %qi1, %n
  br i1 %qmore, label %part_loop, label %part_done

part_done:
  ; Construct left & right child bounds
  %is_ax0 = icmp eq i32 %ax, 0
  %is_ax1 = icmp eq i32 %ax, 1
  %lx = extractvalue %struct.Vec3f %bmax, 0
  %ly = extractvalue %struct.Vec3f %bmax, 1
  %lz = extractvalue %struct.Vec3f %bmax, 2
  %lmx = select i1 %is_ax0, float %best_t, float %lx
  %lmy = select i1 %is_ax1, float %best_t, float %ly
  %is_ax2 = icmp eq i32 %ax, 2
  %lmz = select i1 %is_ax2, float %best_t, float %lz
  %lmax = call %struct.Vec3f @pbrt_vec3_make(float %lmx, float %lmy, float %lmz)
  %lb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bmin, 0
  %lbnd = insertvalue %struct.Bounds3f %lb0, %struct.Vec3f %lmax, 1

  %rx = extractvalue %struct.Vec3f %bmin, 0
  %ry = extractvalue %struct.Vec3f %bmin, 1
  %rz = extractvalue %struct.Vec3f %bmin, 2
  %rmx = select i1 %is_ax0, float %best_t, float %rx
  %rmy = select i1 %is_ax1, float %best_t, float %ry
  %rmz = select i1 %is_ax2, float %best_t, float %rz
  %rmin = call %struct.Vec3f @pbrt_vec3_make(float %rmx, float %rmy, float %rmz)
  %rb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %rmin, 0
  %rbnd = insertvalue %struct.Bounds3f %rb0, %struct.Vec3f %bmax, 1

  %d1_rec = sub i32 %depth, 1
  %lchild = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %lbnd, ptr %pbounds, ptr %l_ids, i32 %ql1, i32 %d1_rec)
  call void @lml_free(ptr %l_ids)
  %lc_bad = icmp slt i32 %lchild, 0
  br i1 %lc_bad, label %fail_rc, label %build_rc
fail_rc:
  call void @lml_free(ptr %r_ids)
  ret i32 -1
build_rc:
  %rchild = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %rbnd, ptr %pbounds, ptr %r_ids, i32 %qr1, i32 %d1_rec)
  call void @lml_free(ptr %r_ids)
  %rc_bad = icmp slt i32 %rchild, 0
  br i1 %rc_bad, label %ret_err, label %store_int
store_int:
  ; Reload nodes pointer because recursive calls may have reallocated it!
  %np2 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %nodes2 = load ptr, ptr %np2, align 8
  %ni64 = sext i32 %nidx to i64
  %nd2 = getelementptr %struct.KdNode, ptr %nodes2, i64 %ni64
  %fl_i0 = shl i32 %rchild, 2
  %fl_i = or i32 %fl_i0, %ax
  %if0 = getelementptr %struct.KdNode, ptr %nd2, i64 0, i32 0
  %if1 = getelementptr %struct.KdNode, ptr %nd2, i64 0, i32 1
  store i32 %fl_i, ptr %if0, align 4
  store float %best_t, ptr %if1, align 4
  ret i32 %nidx
}

define dso_local void @pbrt_kdtree_build(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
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
  store ptr null, ptr %f0, align 8
  store i32 0, ptr %f1, align 4
  store ptr null, ptr %f2, align 8
  store i32 0, ptr %f3, align 4
  store ptr %meshes, ptr %f4, align 8
  store i32 %n_meshes, ptr %f5, align 4
  %eb = call %struct.Bounds3f @pbrt_bounds3_empty()
  store %struct.Bounds3f %eb, ptr %f6, align 4
  store ptr %shapes, ptr %f7, align 8
  store i32 %n_shapes, ptr %f8, align 4
  store ptr %curves, ptr %f9, align 8
  store i32 %n_curves, ptr %f10, align 4
  store ptr null, ptr %f11, align 8

  br label %cm
cm:
  %mi = phi i32 [ 0, %entry ], [ %mi1, %cm_s ]
  %nt0_64 = phi i64 [ 0, %entry ], [ %nt_m64, %cm_s ]
  %md = icmp sge i32 %mi, %n_meshes
  br i1 %md, label %cm_done, label %cm_s
cm_s:
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mi64
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 1
  %nt = load i32, ptr %ntp, align 4
  %nt_pos = icmp sgt i32 %nt, 0
  %nt_c = select i1 %nt_pos, i32 %nt, i32 0
  %nt64 = sext i32 %nt_c to i64
  %nt_m64 = add i64 %nt0_64, %nt64
  %mi1 = add i32 %mi, 1
  br label %cm

cm_done:
  %ns_pos = icmp sgt i32 %n_shapes, 0
  %ns_c = select i1 %ns_pos, i32 %n_shapes, i32 0
  %nc_pos = icmp sgt i32 %n_curves, 0
  %nc_c = select i1 %nc_pos, i32 %n_curves, i32 0
  %ns64 = sext i32 %ns_c to i64
  %nc64 = sext i32 %nc_c to i64
  %nt1_64 = add i64 %nt0_64, %ns64
  %ntot64 = add i64 %nt1_64, %nc64
  %empty0 = icmp sle i64 %ntot64, 0
  %too_big = icmp sgt i64 %ntot64, 536870912
  %empty = or i1 %empty0, %too_big
  br i1 %empty, label %ret, label %alloc_kd

alloc_kd:
  %ntot = trunc i64 %ntot64 to i32
  %kdsz = ptrtoint ptr getelementptr (%struct.KdTree, ptr null, i64 1) to i64
  %kd = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %kdsz)
  %pr_bytes = shl i64 %ntot64, 3 ; 8B per BVHPrimRef
  %pb_bytes = mul i64 %ntot64, ptrtoint (ptr getelementptr (%struct.Bounds3f, ptr null, i32 1) to i64)
  %id_bytes = shl i64 %ntot64, 2
  %prims = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pr_bytes)
  %pbounds = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pb_bytes)
  %init_ids = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %id_bytes)
  %kd_n = icmp eq ptr %kd, null
  %pr_n = icmp eq ptr %prims, null
  %pb_n = icmp eq ptr %pbounds, null
  %id_n = icmp eq ptr %init_ids, null
  %ko01 = or i1 %kd_n, %pr_n
  %ko23 = or i1 %pb_n, %id_n
  %kd_oom = or i1 %ko01, %ko23
  br i1 %kd_oom, label %fail_kd_alloc, label %pm

fail_kd_alloc:
  call void @lml_free(ptr %kd)
  call void @lml_free(ptr %prims)
  call void @lml_free(ptr %pbounds)
  call void @lml_free(ptr %init_ids)
  br label %ret

pm:
  %pmi = phi i32 [ 0, %alloc_kd ], [ %pmi1, %pm_n ]
  %idx_m = phi i32 [ 0, %alloc_kd ], [ %idx_t, %pm_n ]
  %wb_m = phi %struct.Bounds3f [ %eb, %alloc_kd ], [ %wb_t, %pm_n ]
  %pmd = icmp sge i32 %pmi, %n_meshes
  br i1 %pmd, label %psh, label %pt_i
pt_i:
  %pmi64 = sext i32 %pmi to i64
  %pmp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %pmi64
  %pntp = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 1
  %pnt = load i32, ptr %pntp, align 4
  br label %pt
pt:
  %ti = phi i32 [ 0, %pt_i ], [ %ti1, %pt_s ]
  %idx_t = phi i32 [ %idx_m, %pt_i ], [ %idx_t1, %pt_s ]
  %wb_t = phi %struct.Bounds3f [ %wb_m, %pt_i ], [ %wb_t1, %pt_s ]
  %td = icmp sge i32 %ti, %pnt
  br i1 %td, label %pm_n, label %pt_s
pt_s:
  %tb = call %struct.Bounds3f @pbrt_tri_bounds(ptr %pmp, i32 %ti)
  %wb_t1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_t, %struct.Bounds3f %tb)
  %i64 = sext i32 %idx_t to i64
  %prp = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %i64
  %pr0 = getelementptr %struct.BVHPrimRef, ptr %prp, i64 0, i32 0
  %pr1 = getelementptr %struct.BVHPrimRef, ptr %prp, i64 0, i32 1
  store i32 %pmi, ptr %pr0, align 4
  store i32 %ti, ptr %pr1, align 4
  %pbp = getelementptr %struct.Bounds3f, ptr %pbounds, i64 %i64
  store %struct.Bounds3f %tb, ptr %pbp, align 4
  %idp = getelementptr i32, ptr %init_ids, i64 %i64
  store i32 %idx_t, ptr %idp, align 4
  %idx_t1 = add i32 %idx_t, 1
  %ti1 = add i32 %ti, 1
  br label %pt
pm_n:
  %pmi1 = add i32 %pmi, 1
  br label %pm

psh:
  %shi = phi i32 [ 0, %pm ], [ %shi1, %psh_s ]
  %idx_s = phi i32 [ %idx_m, %pm ], [ %idx_s1, %psh_s ]
  %wb_s = phi %struct.Bounds3f [ %wb_m, %pm ], [ %wb_s1, %psh_s ]
  %shd = icmp sge i32 %shi, %n_shapes
  br i1 %shd, label %pcv, label %psh_s
psh_s:
  %shi64 = sext i32 %shi to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %shi64
  %sb = call %struct.Bounds3f @pbrt_shape_bounds(ptr %shp)
  %wb_s1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_s, %struct.Bounds3f %sb)
  %is64 = sext i32 %idx_s to i64
  %sprp = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %is64
  %spr0 = getelementptr %struct.BVHPrimRef, ptr %sprp, i64 0, i32 0
  %spr1 = getelementptr %struct.BVHPrimRef, ptr %sprp, i64 0, i32 1
  store i32 -1, ptr %spr0, align 4
  store i32 %shi, ptr %spr1, align 4
  %spbp = getelementptr %struct.Bounds3f, ptr %pbounds, i64 %is64
  store %struct.Bounds3f %sb, ptr %spbp, align 4
  %sidp = getelementptr i32, ptr %init_ids, i64 %is64
  store i32 %idx_s, ptr %sidp, align 4
  %idx_s1 = add i32 %idx_s, 1
  %shi1 = add i32 %shi, 1
  br label %psh

pcv:
  %cvi = phi i32 [ 0, %psh ], [ %cvi1, %pcv_s ]
  %idx_c = phi i32 [ %idx_s, %psh ], [ %idx_c1, %pcv_s ]
  %wb_c = phi %struct.Bounds3f [ %wb_s, %psh ], [ %wb_c1, %pcv_s ]
  %cvd = icmp sge i32 %cvi, %n_curves
  br i1 %cvd, label %build_tree, label %pcv_s
pcv_s:
  %cvi64 = sext i32 %cvi to i64
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %cvi64, ptr %resolved_curve)
  %cvb = call %struct.Bounds3f @pbrt_curve_bounds(ptr %cvp)
  %wb_c1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %wb_c, %struct.Bounds3f %cvb)
  %ic64 = sext i32 %idx_c to i64
  %cprp = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %ic64
  %cpr0 = getelementptr %struct.BVHPrimRef, ptr %cprp, i64 0, i32 0
  %cpr1 = getelementptr %struct.BVHPrimRef, ptr %cprp, i64 0, i32 1
  store i32 -2, ptr %cpr0, align 4
  store i32 %cvi, ptr %cpr1, align 4
  %cpbp = getelementptr %struct.Bounds3f, ptr %pbounds, i64 %ic64
  store %struct.Bounds3f %cvb, ptr %cpbp, align 4
  %cidp = getelementptr i32, ptr %init_ids, i64 %ic64
  store i32 %idx_c, ptr %cidp, align 4
  %idx_c1 = add i32 %idx_c, 1
  %cvi1 = add i32 %cvi, 1
  br label %pcv

build_tree:
  %kf6 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 6
  %kf7 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 7
  %kf8 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 8
  store ptr %prims, ptr %kf6, align 8
  store i32 %ntot, ptr %kf7, align 4
  store %struct.Bounds3f %wb_c, ptr %kf8, align 4
  store %struct.Bounds3f %wb_c, ptr %f6, align 4

  %root = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %wb_c, ptr %pbounds, ptr %init_ids, i32 %ntot, i32 24)
  call void @lml_free(ptr %pbounds)
  call void @lml_free(ptr %init_ids)
  %root_bad = icmp slt i32 %root, 0
  br i1 %root_bad, label %fail_kd_tree, label %kd_ok
fail_kd_tree:
  call void @pbrt_kdtree_free(ptr %kd)
  br label %ret
kd_ok:
  store ptr %kd, ptr %f11, align 8
  br label %ret

ret:
  ret void
}

define dso_local void @pbrt_kdtree_free(ptr %kd) nounwind {
entry:
  %is_n = icmp eq ptr %kd, null
  br i1 %is_n, label %ret, label %do_f
do_f:
  %f0 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %f3 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %f6 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 6
  %p0 = load ptr, ptr %f0, align 8
  %p3 = load ptr, ptr %f3, align 8
  %p6 = load ptr, ptr %f6, align 8
  call void @lml_free(ptr %p0)
  call void @lml_free(ptr %p3)
  call void @lml_free(ptr %p6)
  call void @lml_free(ptr %kd)
  br label %ret
ret:
  ret void
}

; Ray-AABB slab test returning [t0, t1]; handles d == 0 grazing faces without 0*Inf NaN
define internal i32 @kd_ray_box(%struct.Bounds3f %b, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_t0, ptr %out_t1) nounwind alwaysinline {
entry:
  %p0 = extractvalue %struct.Bounds3f %b, 0
  %p1 = extractvalue %struct.Bounds3f %b, 1
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2
  %d2x = fmul float %dx, %dx
  %d2y = fmul float %dy, %dy
  %d2z = fmul float %dz, %dz
  %d2xy = fadd float %d2x, %d2y
  %d2 = fadd float %d2xy, %d2z
  %zdir = fcmp ule float %d2, 0.0
  %tm_bad = fcmp ule float %tmax, 0.0
  %os0 = fadd float %ox, %oy
  %os = fadd float %os0, %oz
  %ro_nan = fcmp uno float %os, 0.0
  %rb0 = or i1 %zdir, %tm_bad
  %rb = or i1 %rb0, %ro_nan
  br i1 %rb, label %miss, label %slab_x

slab_x:
  %bx0 = extractvalue %struct.Vec3f %p0, 0
  %by0 = extractvalue %struct.Vec3f %p0, 1
  %bz0 = extractvalue %struct.Vec3f %p0, 2
  %bx1 = extractvalue %struct.Vec3f %p1, 0
  %by1 = extractvalue %struct.Vec3f %p1, 1
  %bz1 = extractvalue %struct.Vec3f %p1, 2
  %dx_z = fcmp oeq float %dx, 0.0
  br i1 %dx_z, label %x_zero, label %x_nz
x_zero:
  %x_lt = fcmp ult float %ox, %bx0
  %x_gt = fcmp ugt float %ox, %bx1
  %x_out = or i1 %x_lt, %x_gt
  br i1 %x_out, label %miss, label %slab_y
x_nz:
  %ix = fdiv float 1.0, %dx
  %tx0a = fsub float %bx0, %ox
  %tx1a = fsub float %bx1, %ox
  %tx0b = fmul float %tx0a, %ix
  %tx1b = fmul float %tx1a, %ix
  %txmin_nz = call float @llvm.minnum.f32(float %tx0b, float %tx1b)
  %txmax_nz = call float @llvm.maxnum.f32(float %tx0b, float %tx1b)
  br label %slab_y

slab_y:
  %txmin = phi float [ 0xFFF0000000000000, %x_zero ], [ %txmin_nz, %x_nz ]
  %txmax = phi float [ 0x7FF0000000000000, %x_zero ], [ %txmax_nz, %x_nz ]
  %dy_z = fcmp oeq float %dy, 0.0
  br i1 %dy_z, label %y_zero, label %y_nz
y_zero:
  %y_lt = fcmp ult float %oy, %by0
  %y_gt = fcmp ugt float %oy, %by1
  %y_out = or i1 %y_lt, %y_gt
  br i1 %y_out, label %miss, label %slab_z
y_nz:
  %iy = fdiv float 1.0, %dy
  %ty0a = fsub float %by0, %oy
  %ty1a = fsub float %by1, %oy
  %ty0b = fmul float %ty0a, %iy
  %ty1b = fmul float %ty1a, %iy
  %tymin_nz = call float @llvm.minnum.f32(float %ty0b, float %ty1b)
  %tymax_nz = call float @llvm.maxnum.f32(float %ty0b, float %ty1b)
  br label %slab_z

slab_z:
  %tymin = phi float [ 0xFFF0000000000000, %y_zero ], [ %tymin_nz, %y_nz ]
  %tymax = phi float [ 0x7FF0000000000000, %y_zero ], [ %tymax_nz, %y_nz ]
  %dz_z = fcmp oeq float %dz, 0.0
  br i1 %dz_z, label %z_zero, label %z_nz
z_zero:
  %z_lt = fcmp ult float %oz, %bz0
  %z_gt = fcmp ugt float %oz, %bz1
  %z_out = or i1 %z_lt, %z_gt
  br i1 %z_out, label %miss, label %slab_fin
z_nz:
  %iz = fdiv float 1.0, %dz
  %tz0a = fsub float %bz0, %oz
  %tz1a = fsub float %bz1, %oz
  %tz0b = fmul float %tz0a, %iz
  %tz1b = fmul float %tz1a, %iz
  %tzmin_nz = call float @llvm.minnum.f32(float %tz0b, float %tz1b)
  %tzmax_nz = call float @llvm.maxnum.f32(float %tz0b, float %tz1b)
  br label %slab_fin

slab_fin:
  %tzmin = phi float [ 0xFFF0000000000000, %z_zero ], [ %tzmin_nz, %z_nz ]
  %tzmax = phi float [ 0x7FF0000000000000, %z_zero ], [ %tzmax_nz, %z_nz ]
  %un0 = fcmp uno float %txmin, %txmax
  %un1 = fcmp uno float %tymin, %tymax
  %un2 = fcmp uno float %tzmin, %tzmax
  %un01 = or i1 %un0, %un1
  %any_un = or i1 %un01, %un2
  br i1 %any_un, label %miss, label %slab_cmp
slab_cmp:
  %t0a = call float @llvm.maxnum.f32(float 0.0, float %txmin)
  %t0b = call float @llvm.maxnum.f32(float %t0a, float %tymin)
  %t0 = call float @llvm.maxnum.f32(float %t0b, float %tzmin)
  %t1a = call float @llvm.minnum.f32(float %tmax, float %txmax)
  %t1b = call float @llvm.minnum.f32(float %t1a, float %tymax)
  %t1 = call float @llvm.minnum.f32(float %t1b, float %tzmax)

  %ok = fcmp ole float %t0, %t1
  br i1 %ok, label %hit, label %miss
hit:
  store float %t0, ptr %out_t0, align 4
  store float %t1, ptr %out_t1, align 4
  ret i32 1
miss:
  ret i32 0
}

define dso_local i32 @pbrt_kdtree_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %out_si) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %todo = alloca [64 x %struct.KdTodo], align 8
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4

  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %kd = load ptr, ptr %f11, align 8
  %no_kd = icmp eq ptr %kd, null
  br i1 %no_kd, label %ret0, label %start

start:
  %kf0 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %kf3 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %kf6 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 6
  %kf8 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 8
  %nodes = load ptr, ptr %kf0, align 8
  %pidxs = load ptr, ptr %kf3, align 8
  %prims = load ptr, ptr %kf6, align 8
  %wb = load %struct.Bounds3f, ptr %kf8, align 4
  %nn_null = icmp eq ptr %nodes, null
  br i1 %nn_null, label %ret0, label %chk_wb
chk_wb:
  %bhit = call i32 @kd_ray_box(%struct.Bounds3f %wb, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %t0_a, ptr %t1_a)
  %ok_b = icmp ne i32 %bhit, 0
  br i1 %ok_b, label %init_trav, label %ret0

init_trav:
  %rt0 = load float, ptr %t0_a, align 4
  %rt1 = load float, ptr %t1_a, align 4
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
  %best_t = phi float [ %tmax_in, %init_trav ], [ %best_t, %descend ], [ %best_t_l, %pop_ok ]
  %hit_any = phi i32 [ 0, %init_trav ], [ %hit_any, %descend ], [ %hit_any_l, %pop_ok ]

  %past = fcmp ugt float %tmin, %best_t
  br i1 %past, label %done_trav, label %load_node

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
  %o_ax = call float @v3_ax(%struct.Vec3f %ro, i32 %ax)
  %d_ax = call float @v3_ax(%struct.Vec3f %rd, i32 %ax)
  %id_ax = call float @v3_ax(%struct.Vec3f %inv_d, i32 %ax)
  %dif_s = fsub float %sp_f, %o_ax
  %tplane = fmul float %dif_s, %id_ax

  %o_lt = fcmp olt float %o_ax, %sp_f
  %o_eq = fcmp oeq float %o_ax, %sp_f
  %d_le0 = fcmp ole float %d_ax, 0.0
  %eq_bl = and i1 %o_eq, %d_le0
  %bfirst = or i1 %o_lt, %eq_bl
  %c_first = select i1 %bfirst, i32 %below, i32 %above
  %c_second = select i1 %bfirst, i32 %above, i32 %below

  %tp_gt = fcmp ogt float %tplane, %tmax
  %tp_le0 = fcmp ule float %tplane, 0.0
  %only_first = or i1 %tp_gt, %tp_le0
  br i1 %only_first, label %go_first, label %chk_second
go_first:
  br label %descend

chk_second:
  %only_second = fcmp olt float %tplane, %tmin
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
  store float %tplane, ptr %td1, align 4
  store float %tmax, ptr %td2, align 4
  %sp1 = add i32 %sp, 1
  br label %descend

descend:
  %next_n = phi i32 [ %c_first, %go_first ], [ %c_second, %go_second ], [ %c_first, %push_second ], [ %c_first, %do_push ]
  %next_tmin = phi float [ %tmin, %go_first ], [ %tmin, %go_second ], [ %tmin, %push_second ], [ %tmin, %do_push ]
  %next_tmax = phi float [ %tmax, %go_first ], [ %tmax, %go_second ], [ %tplane, %push_second ], [ %tplane, %do_push ]
  %sp_desc = phi i32 [ %sp, %go_first ], [ %sp, %go_second ], [ %sp, %push_second ], [ %sp1, %do_push ]
  br label %trav_loop

do_leaf:
  %np_l = lshr i32 %fl, 2
  %first_i = bitcast float %sp_f to i32
  br label %leaf_loop

leaf_loop:
  %li = phi i32 [ 0, %do_leaf ], [ %li1, %leaf_next ]
  %bt = phi float [ %best_t, %do_leaf ], [ %bt1, %leaf_next ]
  %ha = phi i32 [ %hit_any, %do_leaf ], [ %ha1, %leaf_next ]
  %ldone = icmp sge i32 %li, %np_l
  br i1 %ldone, label %pop_stack, label %leaf_step

leaf_step:
  %idx_l = add i32 %first_i, %li
  %il64 = sext i32 %idx_l to i64
  %pid_ptr = getelementptr i32, ptr %pidxs, i64 %il64
  %pid = load i32, ptr %pid_ptr, align 4
  %pid64 = sext i32 %pid to i64
  %pr = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pid64
  %pr0 = getelementptr %struct.BVHPrimRef, ptr %pr, i64 0, i32 0
  %pr1 = getelementptr %struct.BVHPrimRef, ptr %pr, i64 0, i32 1
  %mid = load i32, ptr %pr0, align 4
  %subid = load i32, ptr %pr1, align 4
  %is_tri = icmp sge i32 %mid, 0
  br i1 %is_tri, label %h_tri, label %chk_sh
h_tri:
  %m64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %m64
  %ht = call i32 @pbrt_tri_intersect(ptr %mp, i32 %mid, i32 %subid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %bt, ptr %out_si)
  br label %h_chk
chk_sh:
  %is_sh = icmp eq i32 %mid, -1
  br i1 %is_sh, label %h_sh, label %h_cv
h_sh:
  %s64 = sext i32 %subid to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %s64
  %hs = call i32 @pbrt_shape_intersect(ptr %shp, i32 %subid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %bt, ptr %out_si)
  br label %h_chk
h_cv:
  %c64 = sext i32 %subid to i64
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %c64, ptr %resolved_curve)
  %hc = call i32 @pbrt_curve_intersect(ptr %cvp, i32 %subid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %bt, ptr %out_si)
  br label %h_chk

h_chk:
  %hr = phi i32 [ %ht, %h_tri ], [ %hs, %h_sh ], [ %hc, %h_cv ]
  %is_h = icmp ne i32 %hr, 0
  br i1 %is_h, label %h_upd, label %leaf_next
h_upd:
  %sitp = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %new_t = load float, ptr %sitp, align 4
  br label %leaf_next
leaf_next:
  %bt1 = phi float [ %bt, %h_chk ], [ %new_t, %h_upd ]
  %ha1 = phi i32 [ %ha, %h_chk ], [ 1, %h_upd ]
  %li1 = add i32 %li, 1
  br label %leaf_loop

pop_stack:
  %best_t_l = phi float [ %bt, %leaf_loop ]
  %hit_any_l = phi i32 [ %ha, %leaf_loop ]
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
  ret i32 %hit_any_l
done_trav:
  ret i32 %hit_any
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_kdtree_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in) nounwind {
entry:
  %resolved_curve = alloca %struct.PbrtCurve, align 4
  %todo = alloca [64 x %struct.KdTodo], align 8
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4

  %f4 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 11
  %meshes = load ptr, ptr %f4, align 8
  %shapes = load ptr, ptr %f7, align 8
  %curves = load ptr, ptr %f9, align 8
  %kd = load ptr, ptr %f11, align 8
  %no_kd = icmp eq ptr %kd, null
  br i1 %no_kd, label %ret0, label %start

start:
  %kf0 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %kf3 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %kf6 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 6
  %kf8 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 8
  %nodes = load ptr, ptr %kf0, align 8
  %pidxs = load ptr, ptr %kf3, align 8
  %prims = load ptr, ptr %kf6, align 8
  %wb = load %struct.Bounds3f, ptr %kf8, align 4
  %nn_null = icmp eq ptr %nodes, null
  br i1 %nn_null, label %ret0, label %chk_wb
chk_wb:
  %bhit = call i32 @kd_ray_box(%struct.Bounds3f %wb, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in, ptr %t0_a, ptr %t1_a)
  %ok_b = icmp ne i32 %bhit, 0
  br i1 %ok_b, label %init_trav, label %ret0

init_trav:
  %rt0 = load float, ptr %t0_a, align 4
  %rt1 = load float, ptr %t1_a, align 4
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
  %o_ax = call float @v3_ax(%struct.Vec3f %ro, i32 %ax)
  %d_ax = call float @v3_ax(%struct.Vec3f %rd, i32 %ax)
  %id_ax = call float @v3_ax(%struct.Vec3f %inv_d, i32 %ax)
  %dif_s = fsub float %sp_f, %o_ax
  %tplane = fmul float %dif_s, %id_ax

  %o_lt = fcmp olt float %o_ax, %sp_f
  %o_eq = fcmp oeq float %o_ax, %sp_f
  %d_le0 = fcmp ole float %d_ax, 0.0
  %eq_bl = and i1 %o_eq, %d_le0
  %bfirst = or i1 %o_lt, %eq_bl
  %c_first = select i1 %bfirst, i32 %below, i32 %above
  %c_second = select i1 %bfirst, i32 %above, i32 %below

  %tp_gt = fcmp ogt float %tplane, %tmax
  %tp_le0 = fcmp ule float %tplane, 0.0
  %only_first = or i1 %tp_gt, %tp_le0
  br i1 %only_first, label %go_first, label %chk_second
go_first:
  br label %descend

chk_second:
  %only_second = fcmp olt float %tplane, %tmin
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
  store float %tplane, ptr %td1, align 4
  store float %tmax, ptr %td2, align 4
  %sp1 = add i32 %sp, 1
  br label %descend

descend:
  %next_n = phi i32 [ %c_first, %go_first ], [ %c_second, %go_second ], [ %c_first, %push_second ], [ %c_first, %do_push ]
  %next_tmin = phi float [ %tmin, %go_first ], [ %tmin, %go_second ], [ %tmin, %push_second ], [ %tmin, %do_push ]
  %next_tmax = phi float [ %tmax, %go_first ], [ %tmax, %go_second ], [ %tplane, %push_second ], [ %tplane, %do_push ]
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
  %pid64 = sext i32 %pid to i64
  %pr = getelementptr %struct.BVHPrimRef, ptr %prims, i64 %pid64
  %pr0 = getelementptr %struct.BVHPrimRef, ptr %pr, i64 0, i32 0
  %pr1 = getelementptr %struct.BVHPrimRef, ptr %pr, i64 0, i32 1
  %mid = load i32, ptr %pr0, align 4
  %subid = load i32, ptr %pr1, align 4
  %is_tri = icmp sge i32 %mid, 0
  br i1 %is_tri, label %h_tri, label %chk_sh
h_tri:
  %m64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %m64
  %ht = call i32 @pbrt_tri_intersect_p(ptr %mp, i32 %subid, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in)
  br label %h_chk
chk_sh:
  %is_sh = icmp eq i32 %mid, -1
  br i1 %is_sh, label %h_sh, label %h_cv
h_sh:
  %s64 = sext i32 %subid to i64
  %shp = getelementptr %struct.PbrtShape, ptr %shapes, i64 %s64
  %hs = call i32 @pbrt_shape_intersect_p(ptr %shp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in)
  br label %h_chk
h_cv:
  %c64 = sext i32 %subid to i64
  %cvp = call ptr @pbrt_curve_resolve(ptr %curves, i64 %c64, ptr %resolved_curve)
  %hc = call i32 @pbrt_curve_intersect_p(ptr %cvp, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax_in)
  br label %h_chk

h_chk:
  %hr = phi i32 [ %ht, %h_tri ], [ %hs, %h_sh ], [ %hc, %h_cv ]
  %is_h = icmp ne i32 %hr, 0
  br i1 %is_h, label %ret1, label %leaf_next
leaf_next:
  %li1 = add i32 %li, 1
  br label %leaf_loop

pop_stack:
  %empty_s = icmp sle i32 %sp, 0
  br i1 %empty_s, label %ret0, label %pop_ok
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

ret1:
  ret i32 1
ret0:
  ret i32 0
}
