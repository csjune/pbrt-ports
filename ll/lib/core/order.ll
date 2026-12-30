; SPDX-License-Identifier: Apache-2.0
; Geometric order for BVH primitives and kd-tree edges. A nonnegative axis
; selects the doubled centroid in a pair of 4-vectors. A negative axis
; selects a kd event, ordered by (coordinate, end) without an ID tie-break.
%struct.BoundEdge = type { float, i32 }

declare i32 @llvm.ctlz.i32(i32, i1 immarg) nounwind memory(none)

define internal float @center(ptr readonly captures(none) %items, i32 %i, i32 %axis) nounwind alwaysinline memory(argmem: read) {
entry:
  %x = getelementptr [8 x float], ptr %items, i32 %i, i32 %axis
  %y = getelementptr float, ptr %x, i32 4
  %a = load float, ptr %x, align 4
  %b = load float, ptr %y, align 4
  %c = fadd float %a, %b
  ret float %c
}

define internal i1 @less(ptr readonly captures(none) %items, i32 %axis, i32 %i, i32 %j) nounwind alwaysinline memory(argmem: read) {
entry:
  %edge = icmp slt i32 %axis, 0
  br i1 %edge, label %events, label %primitives
primitives:
  %a = call float @center(ptr %items, i32 %i, i32 %axis)
  %b = call float @center(ptr %items, i32 %j, i32 %axis)
  %lt = fcmp olt float %a, %b
  ret i1 %lt
events:
  %pi = getelementptr %struct.BoundEdge, ptr %items, i32 %i
  %pj = getelementptr %struct.BoundEdge, ptr %items, i32 %j
  %u = load float, ptr %pi, align 4
  %v = load float, ptr %pj, align 4
  %before = fcmp olt float %u, %v
  %same = fcmp oeq float %u, %v
  %ki = getelementptr %struct.BoundEdge, ptr %pi, i32 0, i32 1
  %kj = getelementptr %struct.BoundEdge, ptr %pj, i32 0, i32 1
  %ti = load i32, ptr %ki, align 4
  %tj = load i32, ptr %kj, align 4
  %ei = and i32 %ti, 1
  %ej = and i32 %tj, 1
  %start = icmp ult i32 %ei, %ej
  %tie = and i1 %same, %start
  %res = or i1 %before, %tie
  ret i1 %res
}

define internal void @exchange(ptr captures(none) %items, i32 %axis, i32 %i, i32 %j) nounwind alwaysinline memory(argmem: readwrite) {
entry:
  %edge = icmp slt i32 %axis, 0
  br i1 %edge, label %events, label %primitives
primitives:
  %pa = getelementptr [8 x float], ptr %items, i32 %i
  %pb = getelementptr [8 x float], ptr %items, i32 %j
  %a = load <8 x float>, ptr %pa, align 4
  %b = load <8 x float>, ptr %pb, align 4
  store <8 x float> %a, ptr %pb, align 4
  store <8 x float> %b, ptr %pa, align 4
  ret void
events:
  %pi = getelementptr %struct.BoundEdge, ptr %items, i32 %i
  %pj = getelementptr %struct.BoundEdge, ptr %items, i32 %j
  %u = load %struct.BoundEdge, ptr %pi, align 4
  %v = load %struct.BoundEdge, ptr %pj, align 4
  store %struct.BoundEdge %u, ptr %pj, align 4
  store %struct.BoundEdge %v, ptr %pi, align 4
  ret void
}

; The two unselected samples bound both scans for ranges of four or more.
define internal i32 @partition(ptr captures(none) %items, i32 %axis, i32 %lo, i32 %hi) nounwind alwaysinline memory(argmem: readwrite) {
entry:
  %a = add i32 %lo, 1
  %n = sub i32 %hi, %lo
  %half = lshr i32 %n, 1
  %b = add i32 %lo, %half
  %c = sub i32 %hi, 1
  %ab = call i1 @less(ptr %items, i32 %axis, i32 %a, i32 %b)
  %high = select i1 %ab, i32 %b, i32 %a
  %low = select i1 %ab, i32 %a, i32 %b
  %hc = call i1 @less(ptr %items, i32 %axis, i32 %high, i32 %c)
  %lc = call i1 @less(ptr %items, i32 %axis, i32 %low, i32 %c)
  %fallback = select i1 %lc, i32 %c, i32 %low
  %pivot = select i1 %hc, i32 %high, i32 %fallback
  call void @exchange(ptr %items, i32 %axis, i32 %lo, i32 %pivot)
  br label %outer
outer:
  %i0 = phi i32 [ %a, %entry ], [ %inext, %swap ]
  %j0 = phi i32 [ %hi, %entry ], [ %j, %swap ]
  br label %left
left:
  %i = phi i32 [ %i0, %outer ], [ %inext, %left ]
  %inext = add i32 %i, 1
  %advance = call i1 @less(ptr %items, i32 %axis, i32 %i, i32 %lo)
  br i1 %advance, label %left, label %right
right:
  %prev = phi i32 [ %j0, %left ], [ %j, %right ]
  %j = sub i32 %prev, 1
  %back = call i1 @less(ptr %items, i32 %axis, i32 %lo, i32 %j)
  br i1 %back, label %right, label %check
check:
  %crossed = icmp uge i32 %i, %j
  br i1 %crossed, label %done, label %swap
swap:
  call void @exchange(ptr %items, i32 %axis, i32 %i, i32 %j)
  br label %outer
done:
  ret i32 %i
}

define internal void @insertion(ptr captures(none) %items, i32 %axis, i32 %lo, i32 %hi) nounwind alwaysinline memory(argmem: readwrite) {
entry:
  %first = add i32 %lo, 1
  br label %outer
outer:
  %i = phi i32 [ %first, %entry ], [ %next, %advance ]
  %more = icmp ult i32 %i, %hi
  br i1 %more, label %scan, label %done
scan:
  %j = phi i32 [ %i, %outer ], [ %prev, %swap ]
  %inside = icmp ugt i32 %j, %lo
  br i1 %inside, label %compare, label %advance
compare:
  %prev = sub i32 %j, 1
  %move = call i1 @less(ptr %items, i32 %axis, i32 %j, i32 %prev)
  br i1 %move, label %swap, label %advance
swap:
  call void @exchange(ptr %items, i32 %axis, i32 %j, i32 %prev)
  br label %scan
advance:
  %next = add i32 %i, 1
  br label %outer
done:
  ret void
}

; Move the original item down to a leaf (right on ties), then up to its
; final position. This preserves the fallback's equal-key order.
define internal void @sift(ptr captures(none) %items, i32 %axis, i32 %lo, i32 %count, i32 %root) nounwind memory(argmem: readwrite) {
entry:
  %half = lshr i32 %count, 1
  br label %down
down:
  %i = phi i32 [ %root, %entry ], [ %child, %descend ]
  %interior = icmp ult i32 %i, %half
  br i1 %interior, label %choose, label %up
choose:
  %twice = shl i32 %i, 1
  %left = add i32 %twice, 1
  %right = add i32 %twice, 2
  %both = icmp ult i32 %right, %count
  br i1 %both, label %compare, label %descend
compare:
  %a = add i32 %lo, %left
  %b = add i32 %lo, %right
  %less = call i1 @less(ptr %items, i32 %axis, i32 %b, i32 %a)
  %chosen = select i1 %less, i32 %left, i32 %right
  br label %descend
descend:
  %child = phi i32 [ %left, %choose ], [ %chosen, %compare ]
  %first = add i32 %lo, %i
  %second = add i32 %lo, %child
  call void @exchange(ptr %items, i32 %axis, i32 %first, i32 %second)
  br label %down
up:
  %j = phi i32 [ %i, %down ], [ %parent, %ascend ]
  %more = icmp ugt i32 %j, %root
  br i1 %more, label %check, label %done
check:
  %prev = sub i32 %j, 1
  %parent = lshr i32 %prev, 1
  %p = add i32 %lo, %parent
  %q = add i32 %lo, %j
  %move = call i1 @less(ptr %items, i32 %axis, i32 %p, i32 %q)
  br i1 %move, label %ascend, label %done
ascend:
  call void @exchange(ptr %items, i32 %axis, i32 %p, i32 %q)
  br label %up
done:
  ret void
}

define internal void @heap(ptr captures(none) %items, i32 %axis, i32 %lo, i32 %hi, i32 %count) nounwind memory(argmem: readwrite) {
entry:
  %half = lshr i32 %count, 1
  %start = add i32 %lo, %count
  br label %build
build:
  %i = phi i32 [ %half, %entry ], [ %prev, %down ]
  %more = icmp ne i32 %i, 0
  br i1 %more, label %down, label %scan
down:
  %prev = sub i32 %i, 1
  call void @sift(ptr %items, i32 %axis, i32 %lo, i32 %count, i32 %prev)
  br label %build
scan:
  %j = phi i32 [ %start, %build ], [ %next, %advance ]
  %active = icmp ult i32 %j, %hi
  br i1 %active, label %check, label %done
check:
  %move = call i1 @less(ptr %items, i32 %axis, i32 %j, i32 %lo)
  br i1 %move, label %replace, label %advance
replace:
  call void @exchange(ptr %items, i32 %axis, i32 %j, i32 %lo)
  call void @sift(ptr %items, i32 %axis, i32 %lo, i32 %count, i32 0)
  br label %advance
advance:
  %next = add i32 %j, 1
  br label %scan
done:
  ret void
}

define internal i32 @depth_limit(i32 %n) nounwind alwaysinline memory(none) {
entry:
  %leading = call i32 @llvm.ctlz.i32(i32 %n, i1 false)
  %lg = sub i32 31, %leading
  %depth = shl i32 %lg, 1
  ret i32 %depth
}

define internal void @sort_range(ptr captures(none) %edges, i32 %lo, i32 %hi, i32 %depth) nounwind memory(argmem: readwrite) {
entry:
  %n = sub i32 %hi, %lo
  %small = icmp ule i32 %n, 16
  br i1 %small, label %insert, label %check
insert:
  call void @insertion(ptr %edges, i32 -1, i32 %lo, i32 %hi)
  ret void
check:
  %limit = icmp eq i32 %depth, 0
  br i1 %limit, label %fallback, label %intro
fallback:
  call void @heap(ptr %edges, i32 -1, i32 %lo, i32 %hi, i32 %n)
  br label %drain
drain:
  %count = phi i32 [ %n, %fallback ], [ %prev, %drain ]
  %prev = sub i32 %count, 1
  %last = add i32 %lo, %prev
  call void @exchange(ptr %edges, i32 -1, i32 %lo, i32 %last)
  call void @sift(ptr %edges, i32 -1, i32 %lo, i32 %prev, i32 0)
  %more = icmp ugt i32 %prev, 1
  br i1 %more, label %drain, label %done
intro:
  %mid = call i32 @partition(ptr %edges, i32 -1, i32 %lo, i32 %hi)
  %d = sub i32 %depth, 1
  call void @sort_range(ptr %edges, i32 %lo, i32 %mid, i32 %d)
  call void @sort_range(ptr %edges, i32 %mid, i32 %hi, i32 %d)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_sort_edges(ptr captures(none) %edges, i32 %count) nounwind memory(argmem: readwrite) {
entry:
  %depth = call i32 @depth_limit(i32 %count)
  call void @sort_range(ptr %edges, i32 0, i32 %count, i32 %depth)
  ret void
}

define internal i32 @median(ptr captures(none) %items, i32 %start, i32 %end, i32 %axis) nounwind memory(argmem: readwrite) {
entry:
  %n = sub i32 %end, %start
  %half = lshr i32 %n, 1
  %nth = add i32 %start, %half
  %limit = call i32 @depth_limit(i32 %n)
  br label %select
select:
  %lo = phi i32 [ %start, %entry ], [ %left, %intro ]
  %hi = phi i32 [ %end, %entry ], [ %right, %intro ]
  %depth = phi i32 [ %limit, %entry ], [ %d, %intro ]
  %len = sub i32 %hi, %lo
  %small = icmp ule i32 %len, 3
  br i1 %small, label %insert, label %check
insert:
  call void @insertion(ptr %items, i32 %axis, i32 %lo, i32 %hi)
  ret i32 %nth
check:
  %last = icmp eq i32 %depth, 0
  br i1 %last, label %fallback, label %intro
fallback:
  %before = sub i32 %nth, %lo
  %count = add i32 %before, 1
  call void @heap(ptr %items, i32 %axis, i32 %lo, i32 %hi, i32 %count)
  call void @exchange(ptr %items, i32 %axis, i32 %lo, i32 %nth)
  ret i32 %nth
intro:
  %cut = call i32 @partition(ptr %items, i32 %axis, i32 %lo, i32 %hi)
  %low = icmp ult i32 %nth, %cut
  %left = select i1 %low, i32 %lo, i32 %cut
  %right = select i1 %low, i32 %cut, i32 %hi
  %d = sub i32 %depth, 1
  br label %select
}

define dso_local i32 @pbrt_non_sah_split(ptr captures(none) %items, i32 %start, i32 %end, i32 %axis, i1 %middle, float %cmin, float %cmax) nounwind memory(argmem: readwrite) {
entry:
  %sum = fadd float %cmin, %cmax
  %threshold = fmul float %sum, 0.5
  br i1 %middle, label %outer, label %fallback
outer:
  %i0 = phi i32 [ %start, %entry ], [ %next, %swap ]
  %j0 = phi i32 [ %end, %entry ], [ %j, %swap ]
  br label %left
left:
  %i = phi i32 [ %i0, %outer ], [ %next, %compare_left ]
  %next = add i32 %i, 1
  %more = icmp ult i32 %i, %j0
  br i1 %more, label %compare_left, label %finish
compare_left:
  %u = call float @center(ptr %items, i32 %i, i32 %axis)
  %lt = fcmp olt float %u, %threshold
  br i1 %lt, label %left, label %right
right:
  %prev = phi i32 [ %j0, %compare_left ], [ %j, %compare_right ]
  %j = sub i32 %prev, 1
  %uncrossed = icmp ult i32 %i, %j
  br i1 %uncrossed, label %compare_right, label %finish
compare_right:
  %v = call float @center(ptr %items, i32 %j, i32 %axis)
  %before = fcmp olt float %v, %threshold
  br i1 %before, label %swap, label %right
swap:
  call void @exchange(ptr %items, i32 %axis, i32 %i, i32 %j)
  br label %outer
finish:
  %ok0 = icmp ugt i32 %i, %start
  %ok1 = icmp ult i32 %i, %end
  %valid = and i1 %ok0, %ok1
  br i1 %valid, label %done, label %fallback
done:
  ret i32 %i
fallback:
  %m = call i32 @median(ptr %items, i32 %start, i32 %end, i32 %axis)
  ret i32 %m
}
