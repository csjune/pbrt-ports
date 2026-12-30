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
  i32, i32, i32, i32, i32, i32, ptr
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
  %ex = call float @llvm.maxnum.f32(float %ex0, float f0x33D6BF95)
  %ey = call float @llvm.maxnum.f32(float %ey0, float f0x33D6BF95)
  %ez = call float @llvm.maxnum.f32(float %ez0, float f0x33D6BF95)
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

%struct.BoundEdge = type { float, i32 }
%struct.AccelSettings = type { i32, i32, i32, i32, float }
%struct.KdSettings = type { i32, float, float, float }

declare void @pbrt_sort_edges(ptr, i32) nounwind
declare i32 @llvm.ctlz.i32(i32, i1 immarg) nounwind memory(none)
declare ptr @lml_alloc(i64)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f, %struct.Vec3f, %struct.Vec3f, float, i1) nounwind memory(none)

define internal %struct.Vec3f @kd_with_axis(%struct.Vec3f %v, i32 %axis, float %t) nounwind alwaysinline memory(none) {
entry:
  %a = insertvalue %struct.Vec3f %v, float %t, 0
  %b = insertvalue %struct.Vec3f %v, float %t, 1
  %c = insertvalue %struct.Vec3f %v, float %t, 2
  %x = icmp eq i32 %axis, 0
  %y = icmp eq i32 %axis, 1
  %yz = select i1 %y, %struct.Vec3f %b, %struct.Vec3f %c
  %r = select i1 %x, %struct.Vec3f %a, %struct.Vec3f %yz
  ret %struct.Vec3f %r
}

; Each event carries (primitive << 1) | end. Sorting starts before ends
; lets the sweep subtract endings before evaluating and add starts after.
define internal { i32, float } @kd_cut(%struct.Bounds3f %box, i32 %axis, ptr readonly captures(none) %bounds, ptr readonly captures(none) %ids, i32 %n, ptr captures(none) %edges, %struct.KdSettings %options) nounwind {
entry:
  %events = shl i32 %n, 1
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %i1, %fill ]
  %idp = getelementptr i32, ptr %ids, i32 %i
  %id = load i32, ptr %idp, align 4
  %bp = getelementptr %struct.Bounds3f, ptr %bounds, i32 %id
  %b = load %struct.Bounds3f, ptr %bp, align 4
  %bmin = extractvalue %struct.Bounds3f %b, 0
  %bmax = extractvalue %struct.Bounds3f %b, 1
  %low = call float @v3_ax(%struct.Vec3f %bmin, i32 %axis)
  %high = call float @v3_ax(%struct.Vec3f %bmax, i32 %axis)
  %tag = shl i32 %id, 1
  %finish = or i32 %tag, 1
  %j = shl i32 %i, 1
  %a = getelementptr %struct.BoundEdge, ptr %edges, i32 %j
  %e = getelementptr %struct.BoundEdge, ptr %a, i32 1
  %at = getelementptr %struct.BoundEdge, ptr %a, i32 0, i32 1
  %et = getelementptr %struct.BoundEdge, ptr %e, i32 0, i32 1
  store float %low, ptr %a, align 4
  store i32 %tag, ptr %at, align 4
  store float %high, ptr %e, align 4
  store i32 %finish, ptr %et, align 4
  %i1 = add i32 %i, 1
  %more = icmp ult i32 %i1, %n
  br i1 %more, label %fill, label %sort
sort:
  call void @pbrt_sort_edges(ptr %edges, i32 %events)
  %mn = extractvalue %struct.Bounds3f %box, 0
  %mx = extractvalue %struct.Bounds3f %box, 1
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %mn)
  %dx = extractvalue %struct.Vec3f %d, 0
  %dy = extractvalue %struct.Vec3f %d, 1
  %dz = extractvalue %struct.Vec3f %d, 2
  %xy = fmul float %dx, %dy
  %xz = fmul float %dx, %dz
  %yz = fmul float %dy, %dz
  %sum0 = fadd float %xy, %xz
  %sum = fadd float %sum0, %yz
  %area = fmul float 2.0, %sum
  %inv = fdiv float 1.0, %area
  %ia = add i32 %axis, 1
  %ib = add i32 %axis, 2
  %aa = urem i32 %ia, 3
  %ab = urem i32 %ib, 3
  %da = call float @v3_ax(%struct.Vec3f %d, i32 %aa)
  %db = call float @v3_ax(%struct.Vec3f %d, i32 %ab)
  %prod = fmul float %da, %db
  %side = fadd float %da, %db
  %lo = call float @v3_ax(%struct.Vec3f %mn, i32 %axis)
  %hi = call float @v3_ax(%struct.Vec3f %mx, i32 %axis)
  %isect = extractvalue %struct.KdSettings %options, 1
  %traversal = extractvalue %struct.KdSettings %options, 2
  %bonus = extractvalue %struct.KdSettings %options, 3
  br label %sweep
sweep:
  %k = phi i32 [ 0, %sort ], [ %next, %advance ]
  %below = phi i32 [ 0, %sort ], [ %below1, %advance ]
  %above0 = phi i32 [ %n, %sort ], [ %above, %advance ]
  %best = phi float [ f0x7F800000, %sort ], [ %best1, %advance ]
  %offset = phi i32 [ -1, %sort ], [ %offset1, %advance ]
  %ev = getelementptr %struct.BoundEdge, ptr %edges, i32 %k
  %evp = getelementptr %struct.BoundEdge, ptr %ev, i32 0, i32 1
  %t = load float, ptr %ev, align 4
  %packed = load i32, ptr %evp, align 4
  %end = and i32 %packed, 1
  %above = sub i32 %above0, %end
  %gt = fcmp ogt float %t, %lo
  %lt = fcmp olt float %t, %hi
  %inside = and i1 %gt, %lt
  br i1 %inside, label %evaluate, label %advance
evaluate:
  %dl = fsub float %t, %lo
  %dr = fsub float %hi, %t
  %ml = fmul float %dl, %side
  %mr = fmul float %dr, %side
  %hl = fadd float %prod, %ml
  %hr = fadd float %prod, %mr
  %sal = fmul float 2.0, %hl
  %sar = fmul float 2.0, %hr
  %pl = fmul float %sal, %inv
  %pr = fmul float %sar, %inv
  %el = icmp eq i32 %below, 0
  %er = icmp eq i32 %above, 0
  %empty = or i1 %el, %er
  %eb = select i1 %empty, float %bonus, float 0.0
  %factor = fsub float 1.0, %eb
  %unit = fmul float %isect, %factor
  %nf0 = sitofp i32 %below to float
  %nf1 = sitofp i32 %above to float
  %l = fmul float %pl, %nf0
  %r = fmul float %pr, %nf1
  %avg = fadd float %l, %r
  %work = fmul float %unit, %avg
  %cost = fadd float %traversal, %work
  %better = fcmp olt float %cost, %best
  %choice = select i1 %better, i32 %k, i32 %offset
  %value = select i1 %better, float %cost, float %best
  br label %advance
advance:
  %best1 = phi float [ %best, %sweep ], [ %value, %evaluate ]
  %offset1 = phi i32 [ %offset, %sweep ], [ %choice, %evaluate ]
  %start = xor i32 %end, 1
  %below1 = add i32 %below, %start
  %next = add i32 %k, 1
  %again = icmp ult i32 %next, %events
  br i1 %again, label %sweep, label %done
done:
  %out0 = insertvalue { i32, float } poison, i32 %offset1, 0
  %out = insertvalue { i32, float } %out0, float %best1, 1
  ret { i32, float } %out
}

define internal i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %box, ptr %bounds, ptr %ids, i32 %n, i32 %depth, ptr %edges, %struct.KdSettings %options, i32 %bad) nounwind {
entry:
  %index = call i32 @kd_alloc_node(ptr %kd)
  %failed = icmp slt i32 %index, 0
  br i1 %failed, label %error, label %check
check:
  %max = extractvalue %struct.KdSettings %options, 0
  %small = icmp sle i32 %n, %max
  %last = icmp sle i32 %depth, 0
  %stop = or i1 %small, %last
  br i1 %stop, label %leaf, label %choose
choose:
  %mn = extractvalue %struct.Bounds3f %box, 0
  %mx = extractvalue %struct.Bounds3f %box, 1
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %mn)
  %x = extractvalue %struct.Vec3f %d, 0
  %y = extractvalue %struct.Vec3f %d, 1
  %z = extractvalue %struct.Vec3f %d, 2
  %xy = fcmp ogt float %x, %y
  %xz = fcmp ogt float %x, %z
  %yz = fcmp ogt float %y, %z
  %use_x = and i1 %xy, %xz
  %alt = select i1 %yz, i32 1, i32 2
  %longest = select i1 %use_x, i32 0, i32 %alt
  br label %retry
retry:
  %i = phi i32 [ 0, %choose ], [ %i1, %retry ]
  %ax = add i32 %longest, %i
  %axis = urem i32 %ax, 3
  %cut = call { i32, float } @kd_cut(%struct.Bounds3f %box, i32 %axis, ptr %bounds, ptr %ids, i32 %n, ptr %edges, %struct.KdSettings %options)
  %offset = extractvalue { i32, float } %cut, 0
  %cost = extractvalue { i32, float } %cut, 1
  %none = icmp slt i32 %offset, 0
  %i1 = add i32 %i, 1
  %more = icmp ult i32 %i1, 3
  %again = and i1 %none, %more
  br i1 %again, label %retry, label %evaluate
evaluate:
  %isect = extractvalue %struct.KdSettings %options, 1
  %nf = sitofp i32 %n to float
  %leaf_cost = fmul float %isect, %nf
  %poor = fcmp ogt float %cost, %leaf_cost
  %inc = zext i1 %poor to i32
  %refines = add i32 %bad, %inc
  %too_many = icmp sge i32 %refines, 3
  %limit = fmul float 4.0, %leaf_cost
  %expensive = fcmp ogt float %cost, %limit
  %few = icmp ult i32 %n, 16
  %avoid = and i1 %few, %expensive
  %reject0 = or i1 %too_many, %avoid
  %reject = or i1 %none, %reject0
  br i1 %reject, label %leaf, label %split
split:
  ; Reuse the input IDs for the lower child. Only the upper child's
  ; temporary list must survive across the recursive call.
  %n64 = zext i32 %n to i64
  %bytes = shl i64 %n64, 2
  %right = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %right, null
  br i1 %oom, label %error, label %prepare
prepare:
  %events = shl i32 %n, 1
  %point = getelementptr %struct.BoundEdge, ptr %edges, i32 %offset
  %value = load float, ptr %point, align 4
  br label %distribute
distribute:
  %k = phi i32 [ 0, %prepare ], [ %k1, %advance ]
  %nl = phi i32 [ 0, %prepare ], [ %nl1, %advance ]
  %nr = phi i32 [ 0, %prepare ], [ %nr1, %advance ]
  %tagp = getelementptr %struct.BoundEdge, ptr %edges, i32 %k, i32 1
  %tag = load i32, ptr %tagp, align 4
  %id = lshr i32 %tag, 1
  %end = trunc i32 %tag to i1
  %start = xor i1 %end, true
  %before = icmp ult i32 %k, %offset
  %after = icmp ugt i32 %k, %offset
  %below = and i1 %start, %before
  %above = and i1 %end, %after
  br i1 %below, label %append_left, label %check_right
append_left:
  %leftp = getelementptr i32, ptr %ids, i32 %nl
  store i32 %id, ptr %leftp, align 4
  br label %advance
check_right:
  br i1 %above, label %append_right, label %advance
append_right:
  %rightp = getelementptr i32, ptr %right, i32 %nr
  store i32 %id, ptr %rightp, align 4
  br label %advance
advance:
  %dl = zext i1 %below to i32
  %dr = zext i1 %above to i32
  %nl1 = add i32 %nl, %dl
  %nr1 = add i32 %nr, %dr
  %k1 = add i32 %k, 1
  %remaining = icmp ult i32 %k1, %events
  br i1 %remaining, label %distribute, label %children
children:
  %lower = call %struct.Vec3f @kd_with_axis(%struct.Vec3f %mx, i32 %axis, float %value)
  %upper = call %struct.Vec3f @kd_with_axis(%struct.Vec3f %mn, i32 %axis, float %value)
  %left_box = insertvalue %struct.Bounds3f %box, %struct.Vec3f %lower, 1
  %right_box = insertvalue %struct.Bounds3f %box, %struct.Vec3f %upper, 0
  %d1 = sub i32 %depth, 1
  %l = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %left_box, ptr %bounds, ptr %ids, i32 %nl1, i32 %d1, ptr %edges, %struct.KdSettings %options, i32 %refines)
  %bad_l = icmp slt i32 %l, 0
  br i1 %bad_l, label %free_right, label %build_right
free_right:
  call void @lml_free(ptr %right)
  br label %error
build_right:
  %r = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %right_box, ptr %bounds, ptr %right, i32 %nr1, i32 %d1, ptr %edges, %struct.KdSettings %options, i32 %refines)
  call void @lml_free(ptr %right)
  %bad_r = icmp slt i32 %r, 0
  br i1 %bad_r, label %error, label %internal
internal:
  %store = load ptr, ptr %kd, align 8
  %node = getelementptr %struct.KdNode, ptr %store, i32 %index
  %sp = getelementptr %struct.KdNode, ptr %node, i32 0, i32 1
  %fl0 = shl i32 %r, 2
  %flags = or i32 %fl0, %axis
  store i32 %flags, ptr %node, align 4
  store float %value, ptr %sp, align 4
  ret i32 %index
leaf:
  %empty = icmp eq i32 %n, 0
  br i1 %empty, label %store_leaf, label %push
push:
  %base = call i32 @kd_push_indices(ptr %kd, ptr %ids, i32 %n)
  %fail = icmp slt i32 %base, 0
  br i1 %fail, label %error, label %store_leaf
store_leaf:
  %first = phi i32 [ 0, %leaf ], [ %base, %push ]
  %nodes = load ptr, ptr %kd, align 8
  %nd = getelementptr %struct.KdNode, ptr %nodes, i32 %index
  %shift = shl i32 %n, 2
  %fl = or i32 %shift, 3
  %f1 = getelementptr %struct.KdNode, ptr %nd, i64 0, i32 1
  store i32 %fl, ptr %nd, align 4
  %first_f = bitcast i32 %first to float
  store float %first_f, ptr %f1, align 4
  ret i32 %index
error:
  ret i32 -1
}

define internal i32 @kd_build_root(ptr %kd, %struct.Bounds3f %box, ptr %bounds, ptr %ids, i32 %n, ptr readonly captures(none) %settings) nounwind {
entry:
  %has = icmp ne ptr %settings, null
  br i1 %has, label %read, label %configure
read:
  %raw = load %struct.AccelSettings, ptr %settings, align 8
  br label %configure
configure:
  %s = phi %struct.AccelSettings [ %raw, %read ], [ { i32 1, i32 -1, i32 5, i32 1, float 0.5 }, %entry ]
  %max0 = extractvalue %struct.AccelSettings %s, 0
  %depth0 = extractvalue %struct.AccelSettings %s, 1
  %isect0 = extractvalue %struct.AccelSettings %s, 2
  %trav0 = extractvalue %struct.AccelSettings %s, 3
  %bonus = extractvalue %struct.AccelSettings %s, 4
  %positive = icmp sgt i32 %max0, 0
  %max = select i1 %positive, i32 %max0, i32 1
  %isect = sitofp i32 %isect0 to float
  %trav = sitofp i32 %trav0 to float
  %o0 = insertvalue %struct.KdSettings poison, i32 %max, 0
  %o1 = insertvalue %struct.KdSettings %o0, float %isect, 1
  %o2 = insertvalue %struct.KdSettings %o1, float %trav, 2
  %opt = insertvalue %struct.KdSettings %o2, float %bonus, 3
  ; round(8 + 1.3 * floor(log2(n))). The visit stack holds 64 splits.
  %tz = call i32 @llvm.ctlz.i32(i32 %n, i1 false)
  %lg = sub i32 31, %tz
  %prod = mul i32 %lg, 13
  %round = add i32 %prod, 5
  %q = udiv i32 %round, 10
  %auto = add i32 %q, 8
  %given = icmp sgt i32 %depth0, 0
  %requested = select i1 %given, i32 %depth0, i32 %auto
  %large = icmp sgt i32 %requested, 64
  %depth = select i1 %large, i32 64, i32 %requested
  %single = icmp sle i32 %n, %max
  br i1 %single, label %build, label %scratch
scratch:
  %wide = zext i32 %n to i64
  %events = shl i64 %wide, 1
  %size = getelementptr %struct.BoundEdge, ptr null, i64 %events
  %bytes = ptrtoint ptr %size to i64
  %mem = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %mem, null
  br i1 %oom, label %error, label %build
build:
  %edges = phi ptr [ null, %configure ], [ %mem, %scratch ]
  %root = call i32 @kd_build_rec(ptr %kd, %struct.Bounds3f %box, ptr %bounds, ptr %ids, i32 %n, i32 %depth, ptr %edges, %struct.KdSettings %opt, i32 0)
  call void @lml_free(ptr %edges)
  ret i32 %root
error:
  ret i32 -1
}

define dso_local void @pbrt_kdtree_build(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves) nounwind {
entry:
  call void @pbrt_kdtree_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr null)
  ret void
}

define dso_local void @pbrt_kdtree_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %settings) nounwind {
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

  %root = call i32 @kd_build_root(ptr %kd, %struct.Bounds3f %wb_c, ptr %pbounds, ptr %init_ids, i32 %ntot, ptr %settings)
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
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2
  %x = fcmp one float %dx, 0.0
  %y = fcmp one float %dy, 0.0
  %z = fcmp one float %dz, 0.0
  %xy = or i1 %x, %y
  %valid = or i1 %xy, %z
  %range = call { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f %b, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i1 true)
  %t0 = extractvalue { float, float, i1 } %range, 0
  %t1 = extractvalue { float, float, i1 } %range, 1
  %hit = extractvalue { float, float, i1 } %range, 2
  store float %t0, ptr %out_t0, align 4
  store float %t1, ptr %out_t1, align 4
  %accept = and i1 %valid, %hit
  %ret = zext i1 %accept to i32
  ret i32 %ret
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
  %o_ax = call float @v3_ax(%struct.Vec3f %ro, i32 %ax)
  %d_ax = call float @v3_ax(%struct.Vec3f %rd, i32 %ax)
  %id_ax = call float @v3_ax(%struct.Vec3f %inv_d, i32 %ax)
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
  %best_t_l = phi float [ %bt, %leaf_loop ], [ %best_t, %trav_loop ]
  %hit_any_l = phi i32 [ %ha, %leaf_loop ], [ %hit_any, %trav_loop ]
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
