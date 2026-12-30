; Extra builders consume the same primitive list as the main BVH.
; HLBVH connects Morton-ordered treelets with an upper SAH hierarchy.
; Kd nodes refer to the ordered primitive array through split-plane ranges.
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.BVHBuildPrim = type { <4 x float>, <4 x float> }
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
%struct.BVHPrimRef = type { i32, i32 }

; Morton-coded build primitive: 48 bytes
%struct.MortonPrim = type { i32, i32, i32, %struct.Bounds3f, %struct.Vec3f }

; KdTree node:
;   0: flags (bits 0..1: axis 0/1/2 for interior, 3 for leaf; bits 2..31: nPrims or aboveChild)
;   1: split (float for interior) / first_prim_idx (bitcast i32 for leaf)
%struct.KdNode = type { i32, float }
%struct.KdTree = type {
  ptr, i32, i32,       ; 0:nodes, 1:n_nodes, 2:cap_nodes
  ptr, i32, i32,       ; 3:prim_indices (i32*), 4:n_indices, 5:cap_indices
  ptr, i32,            ; 6:borrowed prims (BVHPrimRef*), 7:n_prims
  %struct.Bounds3f     ; 8:world_bounds
}

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)

declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)

declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) nounwind memory(none)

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
; Below a treelet, split on the highest remaining Morton bit. Equal codes
; stay in one leaf regardless of the primitive cap.
; ============================================================================

define internal i32 @hlbvh_build_rec(ptr readonly captures(none) %mprims, i32 %start, i32 %end, i32 %bit, ptr captures(none) %nodes, ptr captures(none) %node_cnt_p, ptr captures(none) %ordered, ptr captures(none) %ord_cnt_p, i32 %cap) nounwind {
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
  %one = icmp eq i32 %cnt, 1
  %under = icmp slt i32 %cnt, %cap
  %is_small = or i1 %one, %under
  br i1 %is_small, label %make_leaf, label %chk_bits

chk_bits:
  %no_bits = icmp slt i32 %bit, 0
  br i1 %no_bits, label %make_leaf, label %find_split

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
  store i32 %first_o, ptr %nf1, align 4
  ; Use the common 31-bit leaf count without truncating a large tie.
  %extended = icmp ugt i32 %cnt, 32767
  %lower = and i32 %cnt, 32767
  %mark = or i32 %lower, 32768
  %upper = and i32 %cnt, -32768
  %shifted = shl i32 %upper, 1
  %large = or i32 %shifted, %mark
  %packed = select i1 %extended, i32 %large, i32 %cnt
  store i32 %packed, ptr %nf2, align 4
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
  br i1 %bdone, label %make_leaf, label %bit_chk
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
  %split = add i32 %lo_n, 1
  %next_bit = sub i32 %bcur, 1
  %ax = srem i32 %bcur, 3
  %left = call i32 @hlbvh_build_rec(ptr %mprims, i32 %start, i32 %split, i32 %next_bit, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p, i32 %cap)
  %right = call i32 @hlbvh_build_rec(ptr %mprims, i32 %split, i32 %end, i32 %next_bit, ptr %nodes, ptr %node_cnt_p, ptr %ordered, ptr %ord_cnt_p, i32 %cap)
  %if1 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  %if2 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 2
  %if3 = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 3
  store i32 %right, ptr %if1, align 4
  store i16 0, ptr %if2, align 2
  %ax8 = trunc i32 %ax to i8
  store i8 %ax8, ptr %if3, align 1
  ret i32 %nidx
}

; The fourth lanes hold the identifiers packed by the common primitive pass.
; The high 12 Morton bits name at most 4096 treelets. Each descriptor holds
; the root bounds followed by a half-open range in the stable radix order.
%struct.HLBVHTreelet = type { %struct.Bounds3f, i32, i32 }

define internal i32 @gather_treelets(ptr readonly captures(none) %mprims, i32 %count, ptr writeonly captures(none) %roots) nounwind {
entry:
  br label %begin
begin:
  %first = phi i32 [ 0, %entry ], [ %last, %emit ]
  %size = phi i32 [ 0, %entry ], [ %size1, %emit ]
  %p = getelementptr %struct.MortonPrim, ptr %mprims, i32 %first
  %code = load i32, ptr %p, align 4
  %prefix = lshr i32 %code, 18
  %bp = getelementptr %struct.MortonPrim, ptr %p, i32 0, i32 3
  %initial = load %struct.Bounds3f, ptr %bp, align 4
  %second = add i32 %first, 1
  br label %scan
scan:
  %last = phi i32 [ %second, %begin ], [ %next, %extend ]
  %box = phi %struct.Bounds3f [ %initial, %begin ], [ %union, %extend ]
  %more = icmp slt i32 %last, %count
  br i1 %more, label %compare, label %emit
compare:
  %q = getelementptr %struct.MortonPrim, ptr %mprims, i32 %last
  %other = load i32, ptr %q, align 4
  %head = lshr i32 %other, 18
  %same = icmp eq i32 %head, %prefix
  br i1 %same, label %extend, label %emit
extend:
  %otherp = getelementptr %struct.MortonPrim, ptr %q, i32 0, i32 3
  %nb = load %struct.Bounds3f, ptr %otherp, align 4
  %union = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %box, %struct.Bounds3f %nb)
  %next = add i32 %last, 1
  br label %scan
emit:
  %dest = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %size
  %x = insertvalue %struct.HLBVHTreelet poison, %struct.Bounds3f %box, 0
  %y = insertvalue %struct.HLBVHTreelet %x, i32 %first, 1
  %z = insertvalue %struct.HLBVHTreelet %y, i32 %last, 2
  store %struct.HLBVHTreelet %z, ptr %dest, align 4
  %size1 = add i32 %size, 1
  br i1 %more, label %begin, label %done
done:
  ret i32 %size1
}

define internal %struct.Vec3f @treelet_center(%struct.Bounds3f %bounds) nounwind alwaysinline memory(none) {
entry:
  %lo = extractvalue %struct.Bounds3f %bounds, 0
  %hi = extractvalue %struct.Bounds3f %bounds, 1
  ; Halve before adding so a finite centroid stays finite.
  %a = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lo, float 0.5)
  %b = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %hi, float 0.5)
  %center = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b)
  ret %struct.Vec3f %center
}

define internal i32 @treelet_bucket(%struct.Bounds3f %box, i32 %axis, float %low, float %extent) nounwind alwaysinline memory(none) {
entry:
  %center = call %struct.Vec3f @treelet_center(%struct.Bounds3f %box)
  %x = call float @v3_ax(%struct.Vec3f %center, i32 %axis)
  %delta = fsub float %x, %low
  %offset = fdiv float %delta, %extent
  %pos = fmul float %offset, 12.0
  %positive = fcmp ogt float %pos, 0.0
  %p = select i1 %positive, float %pos, float 0.0
  %high = fcmp oge float %p, 12.0
  %clamped = select i1 %high, float 11.0, float %p
  %slot = fptosi float %clamped to i32
  ret i32 %slot
}

; Partition from both ends. Reordering an equal-cost group changes which
; coincident face wins when the ray enters multiple children at the same t.
define internal i32 @partition_treelets(ptr captures(none) %roots, i32 %start, i32 %end, i32 %axis, float %low, float %extent, i32 %cut) nounwind {
entry:
  br label %scan
scan:
  %left = phi i32 [ %start, %entry ], [ %next, %step ]
  %right = phi i32 [ %end, %entry ], [ %right1, %step ]
  %more = icmp slt i32 %left, %right
  br i1 %more, label %front, label %done
front:
  %a = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %left
  %box = load %struct.Bounds3f, ptr %a, align 4
  %slot = call i32 @treelet_bucket(%struct.Bounds3f %box, i32 %axis, float %low, float %extent)
  %keep = icmp sle i32 %slot, %cut
  br i1 %keep, label %step, label %back
back:
  %j = phi i32 [ %right, %front ], [ %prev, %check ]
  %prev = sub i32 %j, 1
  %met = icmp eq i32 %prev, %left
  br i1 %met, label %done, label %check
check:
  %b = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %prev
  %other = load %struct.Bounds3f, ptr %b, align 4
  %bucket = call i32 @treelet_bucket(%struct.Bounds3f %other, i32 %axis, float %low, float %extent)
  %move = icmp sle i32 %bucket, %cut
  br i1 %move, label %swap, label %back
swap:
  %va = load %struct.HLBVHTreelet, ptr %a, align 4
  %vb = load %struct.HLBVHTreelet, ptr %b, align 4
  store %struct.HLBVHTreelet %vb, ptr %a, align 4
  store %struct.HLBVHTreelet %va, ptr %b, align 4
  br label %step
step:
  %right1 = phi i32 [ %right, %front ], [ %prev, %swap ]
  %next = add i32 %left, 1
  br label %scan
done:
  ret i32 %left
}

; Unlike the primitive SAH, this level counts treelets, uses a cost of 1/8
; for traversal and always splits. Equal costs keep the first candidate.
define internal i32 @upper_split(ptr captures(none) %roots, i32 %start, i32 %end, i32 %axis, %struct.Bounds3f %centers, %struct.Bounds3f %bounds, i32 %depth) nounwind noinline {
entry:
  %boxes = alloca [12 x %struct.Bounds3f], align 16
  %counts = alloca [12 x i32], align 16
  %costs = alloca [11 x float], align 16
  %n = sub i32 %end, %start
  %half = lshr i32 %n, 1
  %mid = add i32 %start, %half
  %lo = extractvalue %struct.Bounds3f %centers, 0
  %hi = extractvalue %struct.Bounds3f %centers, 1
  %low = call float @v3_ax(%struct.Vec3f %lo, i32 %axis)
  %high = call float @v3_ax(%struct.Vec3f %hi, i32 %axis)
  %extent = fsub float %high, %low
  ; Bound the remaining recursion by median splits on a pathological tree.
  %shallow = icmp ult i32 %depth, 64
  %positive = fcmp ogt float %extent, 0.0
  %finite = fcmp olt float %extent, f0x7F800000
  %span_ok = and i1 %positive, %finite
  %area = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %bounds)
  %nonzero = fcmp ogt float %area, 0.0
  %bounded = fcmp olt float %area, f0x7F800000
  %area_ok = and i1 %nonzero, %bounded
  %regular = and i1 %span_ok, %area_ok
  %search = and i1 %shallow, %regular
  br i1 %search, label %init, label %median
init:
  %empty = call %struct.Bounds3f @pbrt_bounds3_empty()
  store [12 x i32] zeroinitializer, ptr %counts, align 16
  br label %clear
clear:
  %i = phi i32 [ 0, %init ], [ %i1, %clear ]
  %slot = getelementptr %struct.Bounds3f, ptr %boxes, i32 %i
  store %struct.Bounds3f %empty, ptr %slot, align 4
  %i1 = add i32 %i, 1
  %again = icmp ult i32 %i1, 12
  br i1 %again, label %clear, label %bin
bin:
  %j = phi i32 [ %start, %clear ], [ %j1, %bin ]
  %item = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %j
  %box = load %struct.Bounds3f, ptr %item, align 4
  %bucket = call i32 @treelet_bucket(%struct.Bounds3f %box, i32 %axis, float %low, float %extent)
  %np = getelementptr i32, ptr %counts, i32 %bucket
  %count = load i32, ptr %np, align 4
  %count1 = add i32 %count, 1
  store i32 %count1, ptr %np, align 4
  %bp = getelementptr %struct.Bounds3f, ptr %boxes, i32 %bucket
  %old = load %struct.Bounds3f, ptr %bp, align 4
  %new = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %old, %struct.Bounds3f %box)
  store %struct.Bounds3f %new, ptr %bp, align 4
  %j1 = add i32 %j, 1
  %more = icmp slt i32 %j1, %end
  br i1 %more, label %bin, label %suffix
suffix:
  %r = phi i32 [ 11, %bin ], [ %r1, %suffix ]
  %rb = phi %struct.Bounds3f [ %empty, %bin ], [ %rb1, %suffix ]
  %rn = phi i32 [ 0, %bin ], [ %rn1, %suffix ]
  %rp = getelementptr %struct.Bounds3f, ptr %boxes, i32 %r
  %rbox = load %struct.Bounds3f, ptr %rp, align 4
  %rb1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %rb, %struct.Bounds3f %rbox)
  %rcp = getelementptr i32, ptr %counts, i32 %r
  %rc = load i32, ptr %rcp, align 4
  %rn1 = add i32 %rn, %rc
  %rf = sitofp i32 %rn1 to float
  %ra = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %rb1)
  %cost = fmul float %rf, %ra
  %r1 = sub i32 %r, 1
  %dst = getelementptr float, ptr %costs, i32 %r1
  store float %cost, ptr %dst, align 4
  %down = icmp ugt i32 %r1, 0
  br i1 %down, label %suffix, label %ready
ready:
  br label %prefix
prefix:
  %l = phi i32 [ 0, %ready ], [ %l1, %prefix ]
  %lb = phi %struct.Bounds3f [ %empty, %ready ], [ %lb1, %prefix ]
  %ln = phi i32 [ 0, %ready ], [ %ln1, %prefix ]
  %best = phi float [ f0x7F800000, %ready ], [ %best1, %prefix ]
  %split = phi i32 [ -1, %ready ], [ %split1, %prefix ]
  %lp = getelementptr %struct.Bounds3f, ptr %boxes, i32 %l
  %lbox = load %struct.Bounds3f, ptr %lp, align 4
  %lb1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %lb, %struct.Bounds3f %lbox)
  %lcp = getelementptr i32, ptr %counts, i32 %l
  %lc = load i32, ptr %lcp, align 4
  %ln1 = add i32 %ln, %lc
  %lf = sitofp i32 %ln1 to float
  %la = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %lb1)
  %left = fmul float %lf, %la
  %src = getelementptr float, ptr %costs, i32 %l
  %right = load float, ptr %src, align 4
  %sum = fadd float %left, %right
  %ratio = fdiv float %sum, %area
  %total = fadd float 0.125, %ratio
  %better = fcmp olt float %total, %best
  %best1 = select i1 %better, float %total, float %best
  %split1 = select i1 %better, i32 %l, i32 %split
  %l1 = add i32 %l, 1
  %up = icmp ult i32 %l1, 11
  br i1 %up, label %prefix, label %choose
choose:
  %valid = icmp sge i32 %split1, 0
  br i1 %valid, label %divide, label %median
divide:
  %cut = call i32 @partition_treelets(ptr %roots, i32 %start, i32 %end, i32 %axis, float %low, float %extent, i32 %split1)
  %left_ok = icmp sgt i32 %cut, %start
  %right_ok = icmp slt i32 %cut, %end
  %both = and i1 %left_ok, %right_ok
  %result = select i1 %both, i32 %cut, i32 %mid
  ret i32 %result
median:
  ret i32 %mid
}

; Emit in DFS order so the common binary and wide traversals see a left
; child immediately after each internal node. Only the low 18 bits remain.
define internal i32 @build_upper_sah(ptr captures(none) %roots, i32 %start, i32 %end, ptr readonly captures(none) %mprims, ptr captures(none) %nodes, ptr captures(none) %node_count, ptr captures(none) %ordered, ptr captures(none) %ordered_count, i32 %cap, i32 %depth) nounwind {
entry:
  %next = add i32 %start, 1
  %one = icmp eq i32 %next, %end
  br i1 %one, label %leaf, label %interior
leaf:
  %a = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %start, i32 1
  %b = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %start, i32 2
  %first = load i32, ptr %a, align 4
  %last = load i32, ptr %b, align 4
  %sub = call i32 @hlbvh_build_rec(ptr %mprims, i32 %first, i32 %last, i32 17, ptr %nodes, ptr %node_count, ptr %ordered, ptr %ordered_count, i32 %cap)
  ret i32 %sub
interior:
  %empty = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %scan
scan:
  %i = phi i32 [ %start, %interior ], [ %i1, %scan ]
  %bounds = phi %struct.Bounds3f [ %empty, %interior ], [ %bounds1, %scan ]
  %centers = phi %struct.Bounds3f [ %empty, %interior ], [ %centers1, %scan ]
  %p = getelementptr %struct.HLBVHTreelet, ptr %roots, i32 %i
  %box = load %struct.Bounds3f, ptr %p, align 4
  %bounds1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %bounds, %struct.Bounds3f %box)
  %center = call %struct.Vec3f @treelet_center(%struct.Bounds3f %box)
  %centers1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %centers, %struct.Vec3f %center)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, %end
  br i1 %more, label %scan, label %recurse
recurse:
  %axis = call i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f %centers1)
  %split = call i32 @upper_split(ptr %roots, i32 %start, i32 %end, i32 %axis, %struct.Bounds3f %centers1, %struct.Bounds3f %bounds1, i32 %depth)
  %depth1 = add i32 %depth, 1
  %index = load i32, ptr %node_count, align 4
  %index1 = add i32 %index, 1
  store i32 %index1, ptr %node_count, align 4
  %left = call i32 @build_upper_sah(ptr %roots, i32 %start, i32 %split, ptr %mprims, ptr %nodes, ptr %node_count, ptr %ordered, ptr %ordered_count, i32 %cap, i32 %depth1)
  %right = call i32 @build_upper_sah(ptr %roots, i32 %split, i32 %end, ptr %mprims, ptr %nodes, ptr %node_count, ptr %ordered, ptr %ordered_count, i32 %cap, i32 %depth1)
  %node = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 %index
  %offset = getelementptr %struct.LinearBVHNode, ptr %node, i32 0, i32 1
  %count = getelementptr %struct.LinearBVHNode, ptr %node, i32 0, i32 2
  %kind = getelementptr %struct.LinearBVHNode, ptr %node, i32 0, i32 3
  %axis8 = trunc i32 %axis to i8
  store %struct.Bounds3f %bounds1, ptr %node, align 4
  store i32 %right, ptr %offset, align 4
  store i16 0, ptr %count, align 2
  store i8 %axis8, ptr %kind, align 1
  ret i32 %index
}

define internal { %struct.Bounds3f, i32, i32 } @build_prim(ptr readonly captures(none) %prims, i64 %i) nounwind alwaysinline memory(argmem: read) {
entry:
  %lo = getelementptr %struct.BVHBuildPrim, ptr %prims, i64 %i, i32 0
  %hi = getelementptr %struct.BVHBuildPrim, ptr %prims, i64 %i, i32 1
  %midp = getelementptr <4 x float>, ptr %lo, i64 0, i32 3
  %tidp = getelementptr <4 x float>, ptr %hi, i64 0, i32 3
  %mn = load %struct.Vec3f, ptr %lo, align 4
  %mx = load %struct.Vec3f, ptr %hi, align 4
  %mid_bits = load float, ptr %midp, align 4
  %tid_bits = load float, ptr %tidp, align 4
  %mid = bitcast float %mid_bits to i32
  %tid = bitcast float %tid_bits to i32
  %v0 = insertvalue { %struct.Bounds3f, i32, i32 } poison, %struct.Vec3f %mn, 0, 0
  %v1 = insertvalue { %struct.Bounds3f, i32, i32 } %v0, %struct.Vec3f %mx, 0, 1
  %v2 = insertvalue { %struct.Bounds3f, i32, i32 } %v1, i32 %mid, 1
  %v3 = insertvalue { %struct.Bounds3f, i32, i32 } %v2, i32 %tid, 2
  ret { %struct.Bounds3f, i32, i32 } %v3
}

define internal float @morton_offset(float %x, float %low, float %high) nounwind alwaysinline memory(none) {
entry:
  %ok = fcmp ogt float %high, %low
  %d = fsub float %high, %low
  %wide = fcmp oeq float %d, f0x7F800000
  br i1 %wide, label %scale, label %ordinary
scale:
  ; An interval crossing zero can overflow before normalization.
  %a = fmul float %low, 0.5
  %b = fmul float %high, 0.5
  %c = fmul float %x, 0.5
  %span = fsub float %b, %a
  %delta = fsub float %c, %a
  %offset = fdiv float %delta, %span
  ret float %offset
ordinary:
  %den = select i1 %ok, float %d, float 1.0
  %dx = fsub float %x, %low
  %t = fdiv float %dx, %den
  %r = select i1 %ok, float %t, float 0.0
  ret float %r
}

define dso_local i32 @pbrt_build_hlbvh(ptr readonly captures(none) %prims, i32 %count, ptr %nodes, ptr %ordered, ptr readonly captures(none) %settings) nounwind {
entry:
  %node_count = alloca i32, align 4
  %ordered_count = alloca i32, align 4
  %valid = icmp sgt i32 %count, 0
  br i1 %valid, label %allocate, label %no_primitives
no_primitives:
  ret i32 0
allocate:
  %n = zext i32 %count to i64
  %bytes = mul i64 %n, ptrtoint (ptr getelementptr (%struct.MortonPrim, ptr null, i32 1) to i64)
  %small = icmp ult i64 %n, 4096
  %capacity = select i1 %small, i64 %n, i64 4096
  %extra = mul i64 %capacity, ptrtoint (ptr getelementptr (%struct.HLBVHTreelet, ptr null, i32 1) to i64)
  %total = add i64 %bytes, %extra
  %mprims = call ptr @lml_alloc(i64 %total)
  %bad = icmp eq ptr %mprims, null
  %empty = call %struct.Bounds3f @pbrt_bounds3_empty()
  br i1 %bad, label %failed, label %fill

fill:
  %i = phi i64 [ 0, %allocate ], [ %next, %fill ]
  %box = phi %struct.Bounds3f [ %empty, %allocate ], [ %bounds, %fill ]
  %prim = call { %struct.Bounds3f, i32, i32 } @build_prim(ptr %prims, i64 %i)
  %b = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 0
  %mid = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 1
  %tid = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 2
  %lo = extractvalue %struct.Bounds3f %b, 0
  %hi = extractvalue %struct.Bounds3f %b, 1
  %half0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lo, float 0.5)
  %half1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %hi, float 0.5)
  %c = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %half0, %struct.Vec3f %half1)
  %bounds = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %box, %struct.Vec3f %c)
  %id0 = getelementptr %struct.MortonPrim, ptr %mprims, i64 %i, i32 1
  %id1 = getelementptr %struct.MortonPrim, ptr %mprims, i64 %i, i32 2
  %bp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %i, i32 3
  %cp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %i, i32 4
  store i32 %mid, ptr %id0, align 4
  store i32 %tid, ptr %id1, align 4
  store %struct.Bounds3f %b, ptr %bp, align 4
  store %struct.Vec3f %c, ptr %cp, align 4
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %fill, label %init

init:
  %x0 = extractvalue %struct.Bounds3f %bounds, 0, 0
  %y0 = extractvalue %struct.Bounds3f %bounds, 0, 1
  %z0 = extractvalue %struct.Bounds3f %bounds, 0, 2
  %x1 = extractvalue %struct.Bounds3f %bounds, 1, 0
  %y1 = extractvalue %struct.Bounds3f %bounds, 1, 1
  %z1 = extractvalue %struct.Bounds3f %bounds, 1, 2
  br label %encode

encode:
  %j = phi i64 [ 0, %init ], [ %j1, %encode ]
  %mp = getelementptr %struct.MortonPrim, ptr %mprims, i64 %j
  %center = getelementptr %struct.MortonPrim, ptr %mp, i64 0, i32 4
  %point = load %struct.Vec3f, ptr %center, align 4
  %cx = extractvalue %struct.Vec3f %point, 0
  %cy = extractvalue %struct.Vec3f %point, 1
  %cz = extractvalue %struct.Vec3f %point, 2
  %x = call float @morton_offset(float %cx, float %x0, float %x1)
  %y = call float @morton_offset(float %cy, float %y0, float %y1)
  %z = call float @morton_offset(float %cz, float %z0, float %z1)
  %code = call i32 @encode_morton3(float %x, float %y, float %z)
  store i32 %code, ptr %mp, align 4
  %j1 = add i64 %j, 1
  %again = icmp ult i64 %j1, %n
  br i1 %again, label %encode, label %sort

sort:
  %sorted = call i32 @radix_sort_morton(ptr %mprims, i32 %count)
  %err = icmp eq i32 %sorted, 0
  br i1 %err, label %failed, label %check_limit
check_limit:
  %opt = icmp ne ptr %settings, null
  br i1 %opt, label %read_limit, label %build
read_limit:
  %raw = load i32, ptr %settings, align 4
  %positive = icmp sgt i32 %raw, 0
  %limit = select i1 %positive, i32 %raw, i32 4
  %large = icmp sgt i32 %limit, 255
  %clamped = select i1 %large, i32 255, i32 %limit
  br label %build
build:
  %cap = phi i32 [ 4, %check_limit ], [ %clamped, %read_limit ]
  store i32 0, ptr %node_count, align 4
  store i32 0, ptr %ordered_count, align 4
  %roots = getelementptr i8, ptr %mprims, i64 %bytes
  %nroots = call i32 @gather_treelets(ptr %mprims, i32 %count, ptr %roots)
  %root = call i32 @build_upper_sah(ptr %roots, i32 0, i32 %nroots, ptr %mprims, ptr %nodes, ptr %node_count, ptr %ordered, ptr %ordered_count, i32 %cap, i32 0)
  call void @lml_free(ptr %mprims)
  %result = load i32, ptr %node_count, align 4
  ret i32 %result
failed:
  call void @lml_free(ptr %mprims)
  ret i32 0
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

; Primitive ownership stays with PbrtBVH. Kd leaves refer to that
; same table through their separate, potentially duplicated indices.
define dso_local ptr @pbrt_build_kdtree(ptr readonly captures(none) %prims, i32 %count, ptr %ordered, ptr readonly captures(none) %settings, ptr writeonly captures(none) %world) nounwind {
entry:
  %n = zext i32 %count to i64
  %size = mul i64 %n, ptrtoint (ptr getelementptr (%struct.Bounds3f, ptr null, i32 1) to i64)
  %id_size = shl i64 %n, 2
  %kd = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 ptrtoint (ptr getelementptr (%struct.KdTree, ptr null, i32 1) to i64))
  %bounds = call ptr @lml_alloc(i64 %size)
  %ids = call ptr @lml_alloc(i64 %id_size)
  %e0 = icmp eq ptr %kd, null
  %e1 = icmp eq ptr %bounds, null
  %e2 = icmp eq ptr %ids, null
  %e01 = or i1 %e0, %e1
  %bad = or i1 %e01, %e2
  %empty = call %struct.Bounds3f @pbrt_bounds3_empty()
  br i1 %bad, label %cleanup, label %fill

fill:
  %i = phi i64 [ 0, %entry ], [ %next, %fill ]
  %box = phi %struct.Bounds3f [ %empty, %entry ], [ %wb, %fill ]
  %prim = call { %struct.Bounds3f, i32, i32 } @build_prim(ptr %prims, i64 %i)
  %b = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 0
  %mid = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 1
  %tid = extractvalue { %struct.Bounds3f, i32, i32 } %prim, 2
  %id0 = getelementptr %struct.BVHPrimRef, ptr %ordered, i64 %i, i32 0
  %id1 = getelementptr %struct.BVHPrimRef, ptr %ordered, i64 %i, i32 1
  %bp = getelementptr %struct.Bounds3f, ptr %bounds, i64 %i
  %ip = getelementptr i32, ptr %ids, i64 %i
  %id = trunc i64 %i to i32
  store i32 %mid, ptr %id0, align 4
  store i32 %tid, ptr %id1, align 4
  store %struct.Bounds3f %b, ptr %bp, align 4
  store i32 %id, ptr %ip, align 4
  %wb = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %box, %struct.Bounds3f %b)
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %n
  br i1 %more, label %fill, label %build

build:
  %kp = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 6
  %kn = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 7
  %kb = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 8
  store ptr %ordered, ptr %kp, align 8
  store i32 %count, ptr %kn, align 4
  store %struct.Bounds3f %wb, ptr %kb, align 4
  store %struct.Bounds3f %wb, ptr %world, align 4
  %root = call i32 @kd_build_root(ptr %kd, %struct.Bounds3f %wb, ptr %bounds, ptr %ids, i32 %count, ptr %settings)
  %ok = icmp sge i32 %root, 0
  br label %cleanup
cleanup:
  %success = phi i1 [ false, %entry ], [ %ok, %build ]
  call void @lml_free(ptr %bounds)
  call void @lml_free(ptr %ids)
  br i1 %success, label %ready, label %failed
ready:
  ret ptr %kd
failed:
  call void @pbrt_kdtree_free(ptr %kd)
  ret ptr null
}

define dso_local void @pbrt_kdtree_free(ptr %kd) nounwind {
entry:
  %is_n = icmp eq ptr %kd, null
  br i1 %is_n, label %ret, label %do_f
do_f:
  %f0 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 0
  %f3 = getelementptr %struct.KdTree, ptr %kd, i64 0, i32 3
  %p0 = load ptr, ptr %f0, align 8
  %p3 = load ptr, ptr %f3, align 8
  call void @lml_free(ptr %p0)
  call void @lml_free(ptr %p3)
  call void @lml_free(ptr %kd)
  br label %ret
ret:
  ret void
}
