; SPDX-License-Identifier: Apache-2.0
; Geometry arithmetic shared by scalar primitives and wide traversal.
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
%struct.Tri8Verts = type { [3 x <8 x float>], [3 x <8 x float>], [3 x <8 x float>] }

declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare i32 @llvm.smax.i32(i32, i32)
declare i8 @llvm.cttz.i8(i8, i1)
declare i64 @llvm.ctlz.i64(i64, i1)
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_gamma(i32) nounwind memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)

; Ordinary geometry retains its original arithmetic. Outside the safe product
; range, divide only by a power of two, clamped to the smallest normal.
define dso_local float @pbrt_geometry_scale(float %m) nounwind memory(none) {
entry:
  %small = fcmp olt float %m, f0x30800000
  %large = fcmp ogt float %m, f0x4E800000
  %outside = or i1 %small, %large
  %nz = fcmp one float %m, 0.0
  %rescale = and i1 %outside, %nz
  %bits = bitcast float %m to i32
  %exp = and i32 %bits, 2139095040
  %power = bitcast i32 %exp to float
  %safe = call float @llvm.maxnum.f32(float %power, float f0x00800000)
  %result = select i1 %rescale, float %safe, float 1.0
  ret float %result
}

; Exact decomposition of a finite number, including subnormal coordinates.
define internal { float, i32 } @fraction(float %x) nounwind memory(none) alwaysinline {
entry:
  %mag = call float @llvm.fabs.f32(float %x)
  %tiny = fcmp olt float %mag, f0x00800000
  %up = fmul float %x, f0x5F800000
  %v = select i1 %tiny, float %up, float %x
  %raw = bitcast float %v to i32
  %fraction = and i32 %raw, -2139095041
  %biased = or i32 %fraction, 1056964608
  %mantissa = bitcast i32 %biased to float
  %exp_bits = and i32 %raw, 2139095040
  %shifted = lshr i32 %exp_bits, 23
  %bias = select i1 %tiny, i32 190, i32 126
  %e = sub i32 %shifted, %bias
  %zero = fcmp oeq float %x, 0.0
  %m = select i1 %zero, float %x, float %mantissa
  %final = select i1 %zero, i32 0, i32 %e
  %a = insertvalue { float, i32 } poison, float %m, 0
  %b = insertvalue { float, i32 } %a, i32 %final, 1
  ret { float, i32 } %b
}

; Align the two products separately so a small coordinate contributing to
; cancellation never disappears when the longer edge is scaled.
define internal { float, i32 } @scaled_det(float %a, float %b, float %c, float %d) nounwind memory(none) {
entry:
  %fa = call { float, i32 } @fraction(float %a)
  %fb = call { float, i32 } @fraction(float %b)
  %fc = call { float, i32 } @fraction(float %c)
  %fd = call { float, i32 } @fraction(float %d)
  %ma = extractvalue { float, i32 } %fa, 0
  %mb = extractvalue { float, i32 } %fb, 0
  %mc = extractvalue { float, i32 } %fc, 0
  %md = extractvalue { float, i32 } %fd, 0
  %ea = extractvalue { float, i32 } %fa, 1
  %eb = extractvalue { float, i32 } %fb, 1
  %ec = extractvalue { float, i32 } %fc, 1
  %ed = extractvalue { float, i32 } %fd, 1
  %za = fcmp oeq float %ma, 0.0
  %zb = fcmp oeq float %mb, 0.0
  %zc = fcmp oeq float %mc, 0.0
  %zd = fcmp oeq float %md, 0.0
  %lab = or i1 %za, %zb
  %rcd = or i1 %zc, %zd
  %ab = add i32 %ea, %eb
  %cd = add i32 %ec, %ed
  %left = select i1 %lab, i32 -8192, i32 %ab
  %right = select i1 %rcd, i32 -8192, i32 %cd
  %common = call i32 @llvm.smax.i32(i32 %left, i32 %right)
  %l = sub i32 %left, %common
  %r = sub i32 %right, %common
  %lhs = call float @pbrt_cpu_ldexpf(float %ma, i32 %l)
  %rhs = call float @pbrt_cpu_ldexpf(float %mc, i32 %r)
  %diff = call float @pbrt_diff_of_products(float %lhs, float %mb, float %rhs, float %md)
  %f = call { float, i32 } @fraction(float %diff)
  %e = extractvalue { float, i32 } %f, 1
  %zero = fcmp oeq float %diff, 0.0
  %exponent = add i32 %e, %common
  %result = select i1 %zero, i32 -8192, i32 %exponent
  %pair = insertvalue { float, i32 } %f, i32 %result, 1
  ret { float, i32 } %pair
}

define dso_local %struct.Vec3f @pbrt_scaled_cross(%struct.Vec3f %a, %struct.Vec3f %b, ptr captures(none) %exponent) nounwind memory(argmem: write) {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %mx = call float @axis_extent(float %ax, float %bx)
  %my = call float @axis_extent(float %ay, float %by)
  %mz = call float @axis_extent(float %az, float %bz)
  %sx = call float @pbrt_geometry_scale(float %mx)
  %sy = call float @pbrt_geometry_scale(float %my)
  %sz = call float @pbrt_geometry_scale(float %mz)
  %xok = fcmp oeq float %sx, 1.0
  %yok = fcmp oeq float %sy, 1.0
  %zok = fcmp oeq float %sz, 1.0
  %xyok = and i1 %xok, %yok
  %range = and i1 %xyok, %zok
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b)
  %length2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %cross)
  %valid = fcmp oge float %length2, f0x00800000
  %ordinary = and i1 %range, %valid
  %fx = fcmp olt float %mx, f0x7F800000
  %fy = fcmp olt float %my, f0x7F800000
  %fz = fcmp olt float %mz, f0x7F800000
  %fxy = and i1 %fx, %fy
  %finite = and i1 %fxy, %fz
  %invalid = xor i1 %finite, true
  %fast = or i1 %ordinary, %invalid
  br i1 %fast, label %standard, label %scaled
standard:
  store i32 0, ptr %exponent, align 4
  ret %struct.Vec3f %cross
scaled:
  %x = call { float, i32 } @scaled_det(float %ay, float %bz, float %az, float %by)
  %y = call { float, i32 } @scaled_det(float %az, float %bx, float %ax, float %bz)
  %z = call { float, i32 } @scaled_det(float %ax, float %by, float %ay, float %bx)
  %ex = extractvalue { float, i32 } %x, 1
  %ey = extractvalue { float, i32 } %y, 1
  %ez = extractvalue { float, i32 } %z, 1
  %exy = call i32 @llvm.smax.i32(i32 %ex, i32 %ey)
  %common = call i32 @llvm.smax.i32(i32 %exy, i32 %ez)
  store i32 %common, ptr %exponent, align 4
  %dx = sub i32 %ex, %common
  %dy = sub i32 %ey, %common
  %dz = sub i32 %ez, %common
  %vx = extractvalue { float, i32 } %x, 0
  %vy = extractvalue { float, i32 } %y, 0
  %vz = extractvalue { float, i32 } %z, 0
  %xx = call float @pbrt_cpu_ldexpf(float %vx, i32 %dx)
  %yy = call float @pbrt_cpu_ldexpf(float %vy, i32 %dy)
  %zz = call float @pbrt_cpu_ldexpf(float %vz, i32 %dz)
  %v0 = insertvalue %struct.Vec3f poison, float %xx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %yy, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %zz, 2
  ret %struct.Vec3f %v2
}

define internal float @axis_extent(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %x = call float @llvm.fabs.f32(float %a)
  %y = call float @llvm.fabs.f32(float %b)
  %m = call float @llvm.maxnum.f32(float %x, float %y)
  ret float %m
}

define dso_local %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %exponent = alloca i32, align 4
  %result = call %struct.Vec3f @pbrt_scaled_cross(%struct.Vec3f %a, %struct.Vec3f %b, ptr %exponent)
  ret %struct.Vec3f %result
}

declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) nounwind memory(none)

define dso_local %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %v) nounwind memory(none) {
entry:
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %tiny = fcmp olt float %l2, f0x00800000
  %huge = fcmp oeq float %l2, f0x7F800000
  %extreme = or i1 %tiny, %huge
  br i1 %extreme, label %check, label %normal
check:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %a = call float @axis_extent(float %x, float %y)
  %m = call float @axis_extent(float %a, float %z)
  %zero = fcmp oeq float %m, 0.0
  br i1 %zero, label %absent, label %scale
absent:
  ret %struct.Vec3f %v
scale:
  %xx = fdiv float %x, %m
  %yy = fdiv float %y, %m
  %zz = fdiv float %z, %m
  %v0 = insertvalue %struct.Vec3f poison, float %xx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %yy, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %zz, 2
  br label %normal
normal:
  %value = phi %struct.Vec3f [ %v, %entry ], [ %v2, %scale ]
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %value)
  ret %struct.Vec3f %n
}

; A packed binary subtree has up to seven three-bit branches and eight
; one-bit leaves. Axis 3 joins primitives in one original binary leaf.
define internal i32 @encode_tree(ptr readonly captures(none) %nodes, i32 %index, ptr readonly captures(none) %frontier, i32 %count, ptr captures(none) %cursor) nounwind {
entry:
  %shift = load i32, ptr %cursor, align 4
  br label %scan
scan:
  %i = phi i32 [ 0, %entry ], [ %j, %lookup ]
  %end = icmp eq i32 %i, %count
  br i1 %end, label %inspect, label %lookup
lookup:
  %slot = getelementptr i32, ptr %frontier, i32 %i
  %child = load i32, ptr %slot, align 4
  %reached = icmp eq i32 %child, %index
  %j = add i32 %i, 1
  br i1 %reached, label %stop, label %scan
stop:
  %next = add i32 %shift, 1
  store i32 %next, ptr %cursor, align 4
  ret i32 0
inspect:
  %node = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 %index
  %np = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 2
  %n16 = load i16, ptr %np, align 2
  %n = zext i16 %n16 to i32
  %split = icmp eq i32 %n, 0
  br i1 %split, label %branch, label %leaf
leaf:
  %multi = icmp ugt i32 %n, 8
  br i1 %multi, label %large, label %packet
large:
  ret i32 -2147483648
packet:
  %n4 = shl i32 %n, 2
  %size = sub i32 %n4, 3
  %last = add i32 %shift, %size
  store i32 %last, ptr %cursor, align 4
  %nm1 = sub i32 %n, 1
  %width = mul i32 %nm1, 3
  %bit = shl i32 1, %width
  %bits = sub i32 %bit, 1
  %joined = shl i32 %bits, %shift
  ret i32 %joined
branch:
  %ap = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 3
  %axis8 = load i8, ptr %ap, align 1
  %axis = zext i8 %axis8 to i32
  %kp = getelementptr %struct.LinearBVHNode, ptr %node, i64 0, i32 1
  %right = load i32, ptr %kp, align 4
  %left = add i32 %index, 1
  %next3 = add i32 %shift, 3
  store i32 %next3, ptr %cursor, align 4
  %a = call i32 @encode_tree(ptr %nodes, i32 %left, ptr %frontier, i32 %count, ptr %cursor)
  %b = call i32 @encode_tree(ptr %nodes, i32 %right, ptr %frontier, i32 %count, ptr %cursor)
  %twice = shl i32 %axis, 1
  %tag = or i32 %twice, 1
  %header = shl i32 %tag, %shift
  %ab = or i32 %a, %b
  %code = or i32 %ab, %header
  ret i32 %code
}

define dso_local i32 @pbrt_tree_code(ptr readonly captures(none) %nodes, i32 %root, ptr readonly captures(none) %frontier, i32 %count) nounwind memory(read) {
entry:
  %cursor = alloca i32, align 4
  store i32 0, ptr %cursor, align 4
  %bits = call i32 @encode_tree(ptr %nodes, i32 %root, ptr %frontier, i32 %count, ptr %cursor)
  ret i32 %bits
}

define dso_local i32 @pbrt_ray_octant(%struct.Vec3f %d) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %d, 0
  %y = extractvalue %struct.Vec3f %d, 1
  %z = extractvalue %struct.Vec3f %d, 2
  %a = call float @llvm.copysign.f32(float 1.0, float %x)
  %b = call float @llvm.copysign.f32(float 1.0, float %y)
  %c = call float @llvm.copysign.f32(float 1.0, float %z)
  %nx = fcmp olt float %a, 0.0
  %ny = fcmp olt float %b, 0.0
  %nz = fcmp olt float %c, 0.0
  %sx = zext i1 %nx to i32
  %sy = select i1 %ny, i32 2, i32 0
  %sz = select i1 %nz, i32 4, i32 0
  %xy = or i32 %sx, %sy
  %xyz = or i32 %xy, %sz
  ret i32 %xyz
}

declare float @llvm.copysign.f32(float, float)

define internal i64 @decode_tree(ptr captures(none) %code, ptr captures(none) %lane, i32 %signs) nounwind {
entry:
  %bits = load i32, ptr %code, align 4
  %branch = trunc i32 %bits to i1
  %rest = lshr i32 %bits, 1
  br i1 %branch, label %children, label %leaf
leaf:
  %i = load i32, ptr %lane, align 4
  %j = add i32 %i, 1
  store i32 %j, ptr %lane, align 4
  store i32 %rest, ptr %code, align 4
  %shift = zext i32 %i to i64
  %one = shl i64 1, %shift
  ret i64 %one
children:
  %axis = and i32 %rest, 3
  %tail = lshr i32 %bits, 3
  store i32 %tail, ptr %code, align 4
  %a = call i64 @decode_tree(ptr %code, ptr %lane, i32 %signs)
  %b = call i64 @decode_tree(ptr %code, ptr %lane, i32 %signs)
  %group = icmp eq i32 %axis, 3
  br i1 %group, label %join, label %order
join:
  %combined = or i64 %a, %b
  ret i64 %combined
order:
  %up = lshr i32 %signs, %axis
  %reverse = trunc i32 %up to i1
  %first = select i1 %reverse, i64 %b, i64 %a
  %second = select i1 %reverse, i64 %a, i64 %b
  %zeros = call i64 @llvm.ctlz.i64(i64 %first, i1 true)
  %rounded = and i64 %zeros, -8
  %width = sub i64 64, %rounded
  %high = shl i64 %second, %width
  %ordered = or i64 %first, %high
  ret i64 %ordered
}

; Each byte holds one binary leaf's mask. Visit the low byte first.
define dso_local i64 @pbrt_tree_groups(i32 %tree, i32 %signs) nounwind memory(none) {
entry:
  %code = alloca i32, align 4
  %lane = alloca i32, align 4
  %single = icmp eq i32 %tree, 0
  br i1 %single, label %one, label %decode
one:
  ret i64 1
decode:
  store i32 %tree, ptr %code, align 4
  store i32 0, ptr %lane, align 4
  %groups = call i64 @decode_tree(ptr %code, ptr %lane, i32 %signs)
  ret i64 %groups
}

; Reciprocal overflow is not a parallel ray. Divide by the original
; nonzero direction in that case, including for a zero plane distance.
define internal { float, float } @clip_slab(float %mn, float %mx, float %o, float %d, float %lo, float %hi, float %factor) nounwind memory(none) alwaysinline {
entry:
  %zero = fcmp oeq float %d, 0.0
  br i1 %zero, label %parallel, label %cross
parallel:
  %ge = fcmp oge float %o, %mn
  %le = fcmp ole float %o, %mx
  %inside = and i1 %ge, %le
  %upper = select i1 %inside, float %hi, float -1.0
  br label %done
cross:
  %inv = fdiv float 1.0, %d
  %x = fsub float %mn, %o
  %y = fsub float %mx, %o
  %mag = call float @llvm.fabs.f32(float %inv)
  %finite = fcmp olt float %mag, f0x7F800000
  br i1 %finite, label %multiply, label %divide
multiply:
  %m0 = fmul float %x, %inv
  %m1 = fmul float %y, %inv
  br label %combine
divide:
  %q0 = fdiv float %x, %d
  %q1 = fdiv float %y, %d
  br label %combine
combine:
  %a = phi float [ %m0, %multiply ], [ %q0, %divide ]
  %b = phi float [ %m1, %multiply ], [ %q1, %divide ]
  %near = call float @llvm.minnum.f32(float %a, float %b)
  %far = call float @llvm.maxnum.f32(float %a, float %b)
  %expanded = fmul float %far, %factor
  %tn = call float @llvm.maxnum.f32(float %lo, float %near)
  %tf = call float @llvm.minnum.f32(float %hi, float %expanded)
  br label %done
done:
  %begin = phi float [ %lo, %parallel ], [ %tn, %combine ]
  %end = phi float [ %upper, %parallel ], [ %tf, %combine ]
  %p = insertvalue { float, float } poison, float %begin, 0
  %v = insertvalue { float, float } %p, float %end, 1
  ret { float, float } %v
}

; The first interval includes its far endpoint. On subsequent entries the
; near plane must lie strictly before the current hit.
define dso_local i1 @pbrt_leaf_hit(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t, i1 %initial) nounwind memory(none) {
entry:
  %range = call { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t, i1 %initial)
  %hit = extractvalue { float, float, i1 } %range, 2
  ret i1 %hit
}

define dso_local { float, float, i1 } @pbrt_ray_box(%struct.Bounds3f %box, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t, i1 %initial) nounwind memory(none) {
entry:
  %up = call float @lml_next_float_up(float %t)
  %limit = select i1 %initial, float %up, float %t
  %g = call float @pbrt_gamma(i32 3)
  %twice = fmul float %g, 2.0
  %factor = fadd float %twice, 1.0
  %mnx = extractvalue %struct.Bounds3f %box, 0, 0
  %mxx = extractvalue %struct.Bounds3f %box, 1, 0
  %ox = extractvalue %struct.Vec3f %ro, 0
  %dx = extractvalue %struct.Vec3f %rd, 0
  %rx = call { float, float } @clip_slab(float %mnx, float %mxx, float %ox, float %dx, float 0.0, float %limit, float %factor)
  %lox = extractvalue { float, float } %rx, 0
  %hix = extractvalue { float, float } %rx, 1
  %mny = extractvalue %struct.Bounds3f %box, 0, 1
  %mxy = extractvalue %struct.Bounds3f %box, 1, 1
  %oy = extractvalue %struct.Vec3f %ro, 1
  %dy = extractvalue %struct.Vec3f %rd, 1
  %ry = call { float, float } @clip_slab(float %mny, float %mxy, float %oy, float %dy, float %lox, float %hix, float %factor)
  %loy = extractvalue { float, float } %ry, 0
  %hiy = extractvalue { float, float } %ry, 1
  %mnz = extractvalue %struct.Bounds3f %box, 0, 2
  %mxz = extractvalue %struct.Bounds3f %box, 1, 2
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dz = extractvalue %struct.Vec3f %rd, 2
  %rz = call { float, float } @clip_slab(float %mnz, float %mxz, float %oz, float %dz, float %loy, float %hiy, float %factor)
  %loz = extractvalue { float, float } %rz, 0
  %hiz = extractvalue { float, float } %rz, 1
  %ordered = fcmp ole float %loz, %hiz
  %before = fcmp olt float %loz, %limit
  %after = fcmp ogt float %hiz, 0.0
  %inside = and i1 %before, %after
  %hit = and i1 %ordered, %inside
  %r0 = insertvalue { float, float, i1 } poison, float %loz, 0
  %r1 = insertvalue { float, float, i1 } %r0, float %hiz, 1
  %range = insertvalue { float, float, i1 } %r1, i1 %hit, 2
  ret { float, float, i1 } %range
}

define internal %struct.Vec3f @vertex(ptr readonly captures(none) %blk, i32 %vertex, i32 %lane) nounwind memory(read) alwaysinline {
entry:
  %index = mul i32 %vertex, 3
  %xp = getelementptr <8 x float>, ptr %blk, i32 %index, i32 %lane
  %yp = getelementptr <8 x float>, ptr %xp, i32 1
  %zp = getelementptr <8 x float>, ptr %xp, i32 2
  %x = load float, ptr %xp, align 4
  %y = load float, ptr %yp, align 4
  %z = load float, ptr %zp, align 4
  %v0 = insertvalue %struct.Vec3f poison, float %x, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %y, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %z, 2
  ret %struct.Vec3f %v2
}

define dso_local i1 @pbrt_nondegenerate(%struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c) nounwind memory(none) {
entry:
  %ac = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c, %struct.Vec3f %a)
  %ab = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b, %struct.Vec3f %a)
  %n = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %ac, %struct.Vec3f %ab)
  %length = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %valid = fcmp one float %length, 0.0
  ret i1 %valid
}

declare i32 @pbrt_tri_intersect_core(%struct.Vec3f, %struct.Vec3f, float, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr, ptr, ptr, ptr) nounwind memory(argmem: write)

define dso_local i32 @pbrt_tri8_intersect_lane(ptr readonly captures(none) %blk, i32 %lane, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t, ptr %b0, ptr %b1, ptr %b2) nounwind {
entry:
  %a = call %struct.Vec3f @vertex(ptr %blk, i32 0, i32 %lane)
  %b = call %struct.Vec3f @vertex(ptr %blk, i32 1, i32 %lane)
  %c = call %struct.Vec3f @vertex(ptr %blk, i32 2, i32 %lane)
  %hit = call i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, ptr %t, ptr %b0, ptr %b1, ptr %b2)
  ret i32 %hit
}

define internal %struct.Bounds3f @extend_box(%struct.Bounds3f %box, %struct.Vec3f %point) nounwind memory(none) alwaysinline {
entry:
  %p0 = extractvalue %struct.Vec3f %point, 0
  %x00 = extractvalue %struct.Bounds3f %box, 0, 0
  %r00 = call float @llvm.minnum.f32(float %x00, float %p0)
  %v00 = insertvalue %struct.Bounds3f poison, float %r00, 0, 0
  %x10 = extractvalue %struct.Bounds3f %box, 1, 0
  %r10 = call float @llvm.maxnum.f32(float %x10, float %p0)
  %v10 = insertvalue %struct.Bounds3f %v00, float %r10, 1, 0
  %p1 = extractvalue %struct.Vec3f %point, 1
  %x01 = extractvalue %struct.Bounds3f %box, 0, 1
  %r01 = call float @llvm.minnum.f32(float %x01, float %p1)
  %v01 = insertvalue %struct.Bounds3f %v10, float %r01, 0, 1
  %x11 = extractvalue %struct.Bounds3f %box, 1, 1
  %r11 = call float @llvm.maxnum.f32(float %x11, float %p1)
  %v11 = insertvalue %struct.Bounds3f %v01, float %r11, 1, 1
  %p2 = extractvalue %struct.Vec3f %point, 2
  %x02 = extractvalue %struct.Bounds3f %box, 0, 2
  %r02 = call float @llvm.minnum.f32(float %x02, float %p2)
  %v02 = insertvalue %struct.Bounds3f %v11, float %r02, 0, 2
  %x12 = extractvalue %struct.Bounds3f %box, 1, 2
  %r12 = call float @llvm.maxnum.f32(float %x12, float %p2)
  %v12 = insertvalue %struct.Bounds3f %v02, float %r12, 1, 2
  ret %struct.Bounds3f %v12
}

define dso_local %struct.Bounds3f @pbrt_tri8_bounds(ptr readonly captures(none) %blk, i8 %group) nounwind memory(read) {
entry:
  %first = call i8 @llvm.cttz.i8(i8 %group, i1 true)
  %first_i = zext i8 %first to i32
  %start = call %struct.Vec3f @vertex(ptr %blk, i32 0, i32 %first_i)
  %p = insertvalue %struct.Bounds3f poison, %struct.Vec3f %start, 0
  %initial = insertvalue %struct.Bounds3f %p, %struct.Vec3f %start, 1
  br label %loop
loop:
  %bits = phi i8 [ %group, %entry ], [ %rest, %loop ]
  %box = phi %struct.Bounds3f [ %initial, %entry ], [ %next, %loop ]
  %id = call i8 @llvm.cttz.i8(i8 %bits, i1 true)
  %lane = zext i8 %id to i32
  %a = call %struct.Vec3f @vertex(ptr %blk, i32 0, i32 %lane)
  %b = call %struct.Vec3f @vertex(ptr %blk, i32 1, i32 %lane)
  %c = call %struct.Vec3f @vertex(ptr %blk, i32 2, i32 %lane)
  %b0 = call %struct.Bounds3f @extend_box(%struct.Bounds3f %box, %struct.Vec3f %a)
  %b1 = call %struct.Bounds3f @extend_box(%struct.Bounds3f %b0, %struct.Vec3f %b)
  %next = call %struct.Bounds3f @extend_box(%struct.Bounds3f %b1, %struct.Vec3f %c)
  %minus = sub i8 %bits, 1
  %rest = and i8 %bits, %minus
  %done = icmp eq i8 %rest, 0
  br i1 %done, label %exit, label %loop
exit:
  ret %struct.Bounds3f %next
}

define internal float @axis_value(%struct.Vec3f %v, i32 %k) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %kx = icmp eq i32 %k, 0
  %ky = icmp eq i32 %k, 1
  %yz = select i1 %ky, float %y, float %z
  %out = select i1 %kx, float %x, float %yz
  ret float %out
}

define internal float @residual(float %a, float %b, float %sum) nounwind memory(none) alwaysinline {
entry:
  %part = fsub float %sum, %a
  %rem = fsub float %sum, %part
  %ea = fsub float %a, %rem
  %eb = fsub float %b, %part
  %err = fadd float %ea, %eb
  ret float %err
}

define internal float @project_one(%struct.Vec3f %p, %struct.Vec3f %o, i32 %k, i32 %kz, float %dx, float %dz) nounwind memory(none) alwaysinline {
entry:
  %px = call float @axis_value(%struct.Vec3f %p, i32 %k)
  %pz = call float @axis_value(%struct.Vec3f %p, i32 %kz)
  %rx = call float @axis_value(%struct.Vec3f %o, i32 %k)
  %rz = call float @axis_value(%struct.Vec3f %o, i32 %kz)
  %ox = fneg float %rx
  %oz = fneg float %rz
  %x = fadd float %px, %ox
  %z = fadd float %pz, %oz
  %ex = call float @residual(float %px, float %ox, float %x)
  %ez = call float @residual(float %pz, float %oz, float %z)
  %base = call float @pbrt_diff_of_products(float %x, float %dz, float %z, float %dx)
  %tail = call float @pbrt_diff_of_products(float %ex, float %dz, float %ez, float %dx)
  %sum = fadd float %base, %tail
  %projected = fdiv float %sum, %dz
  ret float %projected
}

; The shear can cancel the rounded translation on an entire transverse
; axis. Recover the missing residuals before independently scaling each axis.
define dso_local %struct.Vec3f @pbrt_project_axis(%struct.Vec3f %raw, %struct.Vec3f %a, %struct.Vec3f %b, %struct.Vec3f %c, %struct.Vec3f %origin, i32 %k, i32 %kz, float %dk, float %dz) nounwind memory(none) {
entry:
  %u = extractvalue %struct.Vec3f %raw, 0
  %v = extractvalue %struct.Vec3f %raw, 1
  %w = extractvalue %struct.Vec3f %raw, 2
  %uv = call float @axis_extent(float %u, float %v)
  %m = call float @axis_extent(float %uv, float %w)
  %zero = fcmp oeq float %m, 0.0
  %transverse = fcmp one float %dk, 0.0
  %valid = fcmp one float %dz, 0.0
  %mag = call float @llvm.fabs.f32(float %dz)
  %finite = fcmp olt float %mag, f0x7F800000
  %can = and i1 %valid, %finite
  %need = and i1 %zero, %transverse
  %redo = and i1 %can, %need
  br i1 %redo, label %restore, label %check
restore:
  %f = call { float, i32 } @fraction(float %dz)
  %exponent = extractvalue { float, i32 } %f, 1
  %inverse = sub i32 0, %exponent
  %nz = extractvalue { float, i32 } %f, 0
  %nx = call float @pbrt_cpu_ldexpf(float %dk, i32 %inverse)
  %x = call float @project_one(%struct.Vec3f %a, %struct.Vec3f %origin, i32 %k, i32 %kz, float %nx, float %nz)
  %y = call float @project_one(%struct.Vec3f %b, %struct.Vec3f %origin, i32 %k, i32 %kz, float %nx, float %nz)
  %z = call float @project_one(%struct.Vec3f %c, %struct.Vec3f %origin, i32 %k, i32 %kz, float %nx, float %nz)
  %xy = call float @axis_extent(float %x, float %y)
  %refined = call float @axis_extent(float %xy, float %z)
  br label %check
check:
  %i = phi float [ %u, %entry ], [ %x, %restore ]
  %j = phi float [ %v, %entry ], [ %y, %restore ]
  %l = phi float [ %w, %entry ], [ %z, %restore ]
  %extent = phi float [ %m, %entry ], [ %refined, %restore ]
  %scale = call float @pbrt_geometry_scale(float %extent)
  %normal = fcmp oeq float %scale, 1.0
  br i1 %normal, label %done, label %adjust
adjust:
  %ii = fdiv float %i, %scale
  %jj = fdiv float %j, %scale
  %ll = fdiv float %l, %scale
  br label %done
done:
  %rx = phi float [ %i, %check ], [ %ii, %adjust ]
  %ry = phi float [ %j, %check ], [ %jj, %adjust ]
  %rz = phi float [ %l, %check ], [ %ll, %adjust ]
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}
