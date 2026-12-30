; Animated camera and instance transforms. Both endpoints survive unchanged
; for exact shutter clamping. Decompose each pair only once at scene setup.
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.MotionRange = type { float, float }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.AnimatedTransform = type {
  %struct.Transform, %struct.Transform, %struct.SquareMatrix4, %struct.SquareMatrix4,
  <4 x float>, <4 x float>, float, float, float, float
}
%struct.CameraMotion = type { %struct.AnimatedTransform, %struct.Transform }

declare void @pbrt_mat4_identity(ptr)
declare void @pbrt_mat4_transpose(ptr, ptr)
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f) memory(read)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_cpu_cosf(float) memory(none)
declare float @pbrt_cpu_acosf(float) memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @pbrt_cpu_sinf(float) memory(none)
declare double @pbrt_cpu_asin(double) memory(none)
declare <4 x float> @llvm.fma.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.sqrt.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)

; v4 accumulates each scene matrix product with FMA in column order.
; The rounded matrix determines both the vertices and the next CTM.
define internal void @scene_matrix_product(ptr %a, ptr %b, ptr %out) nounwind {
entry:
  br label %row
row:
  %i = phi i64 [ 0, %entry ], [ %inext, %store ]
  %ap = getelementptr <4 x float>, ptr %a, i64 %i
  %arow = load <4 x float>, ptr %ap, align 16
  br label %column
column:
  %k = phi i64 [ 0, %row ], [ %knext, %column ]
  %acc = phi <4 x float> [ zeroinitializer, %row ], [ %sum, %column ]
  %aik = extractelement <4 x float> %arow, i64 %k
  %v = insertelement <4 x float> poison, float %aik, i32 0
  %scale = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> zeroinitializer
  %bp = getelementptr <4 x float>, ptr %b, i64 %k
  %brow = load <4 x float>, ptr %bp, align 16
  %sum = call <4 x float> @llvm.fma.v4f32(<4 x float> %scale, <4 x float> %brow, <4 x float> %acc)
  %knext = add nuw i64 %k, 1
  %done = icmp eq i64 %knext, 4
  br i1 %done, label %store, label %column
store:
  %dst = getelementptr <4 x float>, ptr %out, i64 %i
  store <4 x float> %sum, ptr %dst, align 16
  %inext = add nuw i64 %i, 1
  %last = icmp eq i64 %inext, 4
  br i1 %last, label %exit, label %row
exit:
  ret void
}

define dso_local void @pbrt_scene_compose(ptr %a, ptr %b, ptr %out) nounwind {
entry:
  %ai = getelementptr %struct.Transform, ptr %a, i64 0, i32 1
  %bi = getelementptr %struct.Transform, ptr %b, i64 0, i32 1
  %oi = getelementptr %struct.Transform, ptr %out, i64 0, i32 1
  call void @scene_matrix_product(ptr %a, ptr %b, ptr %out)
  call void @scene_matrix_product(ptr %bi, ptr %ai, ptr %oi)
  ret void
}

define internal float @element(ptr captures(none) %m, i32 %row, i32 %column) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i32 %row, i32 %column
  %x = load float, ptr %p, align 4
  ret float %x
}

define internal <4 x float> @quaternion(ptr captures(none) %m) nounwind memory(argmem: read) {
entry:
  %m00 = call float @element(ptr %m, i32 0, i32 0)
  %m11 = call float @element(ptr %m, i32 1, i32 1)
  %m22 = call float @element(ptr %m, i32 2, i32 2)
  %sum = fadd float %m00, %m11
  %trace = fadd float %sum, %m22
  %positive = fcmp ogt float %trace, 0.0
  br i1 %positive, label %scalar, label %vector
scalar:
  %tr1 = fadd float %trace, 1.0
  %r = call float @llvm.sqrt.f32(float %tr1)
  %s = fdiv float 0.5, %r
  %m21 = call float @element(ptr %m, i32 2, i32 1)
  %m12 = call float @element(ptr %m, i32 1, i32 2)
  %m02 = call float @element(ptr %m, i32 0, i32 2)
  %m20 = call float @element(ptr %m, i32 2, i32 0)
  %m10 = call float @element(ptr %m, i32 1, i32 0)
  %m01 = call float @element(ptr %m, i32 0, i32 1)
  %dx = fsub float %m21, %m12
  %dy = fsub float %m02, %m20
  %dz = fsub float %m10, %m01
  %x = fmul float %dx, %s
  %y = fmul float %dy, %s
  %z = fmul float %dz, %s
  %w = fmul float %r, 0.5
  %q0 = insertelement <4 x float> poison, float %x, i32 0
  %q1 = insertelement <4 x float> %q0, float %y, i32 1
  %q2 = insertelement <4 x float> %q1, float %z, i32 2
  %q3 = insertelement <4 x float> %q2, float %w, i32 3
  ret <4 x float> %q3
vector:
  ; Near a half turn, start with the largest vector component.
  %bigger_y = fcmp ogt float %m11, %m00
  %xy = select i1 %bigger_y, i32 1, i32 0
  %max_xy = select i1 %bigger_y, float %m11, float %m00
  %bigger_z = fcmp ogt float %m22, %max_xy
  %i = select i1 %bigger_z, i32 2, i32 %xy
  %ii = select i1 %bigger_z, float %m22, float %max_xy
  %ip = add i32 %i, 1
  %jp = add i32 %i, 2
  %j = urem i32 %ip, 3
  %k = urem i32 %jp, 3
  %jj = call float @element(ptr %m, i32 %j, i32 %j)
  %kk = call float @element(ptr %m, i32 %k, i32 %k)
  %t = fadd float %jj, %kk
  %d0 = fsub float %ii, %t
  %d = fadd float %d0, 1.0
  %clamped = call float @llvm.maxnum.f32(float %d, float 0.0)
  %root = call float @llvm.sqrt.f32(float %clamped)
  %zero = fcmp oeq float %root, 0.0
  %recip = fdiv float 0.5, %root
  %factor = select i1 %zero, float %root, float %recip
  %kj = call float @element(ptr %m, i32 %k, i32 %j)
  %jk = call float @element(ptr %m, i32 %j, i32 %k)
  %ji = call float @element(ptr %m, i32 %j, i32 %i)
  %ij = call float @element(ptr %m, i32 %i, i32 %j)
  %ki = call float @element(ptr %m, i32 %k, i32 %i)
  %ik = call float @element(ptr %m, i32 %i, i32 %k)
  %dw = fsub float %kj, %jk
  %dj = fadd float %ji, %ij
  %dk = fadd float %ki, %ik
  %qw = fmul float %dw, %factor
  %qi = fmul float %root, 0.5
  %qj = fmul float %dj, %factor
  %qk = fmul float %dk, %factor
  %a = insertelement <4 x float> poison, float %qw, i32 3
  %b = insertelement <4 x float> %a, float %qi, i32 %i
  %c = insertelement <4 x float> %b, float %qj, i32 %j
  %q = insertelement <4 x float> %c, float %qk, i32 %k
  ret <4 x float> %q
}

define internal i1 @decompose(ptr %transform, ptr %rotation, ptr %scale) nounwind {
entry:
  %linear = alloca %struct.SquareMatrix4, align 32
  %r = alloca %struct.SquareMatrix4, align 32
  %transpose = alloca %struct.SquareMatrix4, align 32
  %inverse = alloca %struct.SquareMatrix4, align 32
  %m = load %struct.SquareMatrix4, ptr %transform, align 16
  %m0 = insertvalue %struct.SquareMatrix4 %m, <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, 0, 3
  store %struct.SquareMatrix4 %m0, ptr %linear, align 16
  %x = getelementptr %struct.SquareMatrix4, ptr %linear, i64 0, i32 0, i32 0, i32 3
  %y = getelementptr %struct.SquareMatrix4, ptr %linear, i64 0, i32 0, i32 1, i32 3
  %z = getelementptr %struct.SquareMatrix4, ptr %linear, i64 0, i32 0, i32 2, i32 3
  store float 0.0, ptr %x, align 4
  store float 0.0, ptr %y, align 4
  store float 0.0, ptr %z, align 4
  %initial = load %struct.SquareMatrix4, ptr %linear, align 16
  store %struct.SquareMatrix4 %initial, ptr %r, align 16
  br label %iterate
iterate:
  %iteration = phi i32 [ 0, %entry ], [ %iteration1, %test ]
  call void @pbrt_mat4_transpose(ptr %r, ptr %transpose)
  %inverted = call i32 @pbrt_mat4_invert(ptr %transpose, ptr %inverse)
  %ok = icmp ne i32 %inverted, 0
  br i1 %ok, label %row, label %fail
row:
  %i = phi i32 [ 0, %iterate ], [ %i1, %row ]
  %norm = phi float [ 0.0, %iterate ], [ %norm1, %row ]
  %p = getelementptr <4 x float>, ptr %r, i32 %i
  %q = getelementptr <4 x float>, ptr %inverse, i32 %i
  %old = load <4 x float>, ptr %p, align 16
  %inv = load <4 x float>, ptr %q, align 16
  %sum = fadd <4 x float> %old, %inv
  %next = fmul <4 x float> %sum, splat (float 0.5)
  store <4 x float> %next, ptr %p, align 16
  %delta = fsub <4 x float> %old, %next
  %absolute = call <4 x float> @llvm.fabs.v4f32(<4 x float> %delta)
  %dx = extractelement <4 x float> %absolute, i32 0
  %dy = extractelement <4 x float> %absolute, i32 1
  %dz = extractelement <4 x float> %absolute, i32 2
  %xy = fadd float %dx, %dy
  %change = fadd float %xy, %dz
  %norm1 = call float @llvm.maxnum.f32(float %norm, float %change)
  %i1 = add i32 %i, 1
  %last = icmp eq i32 %i, 3
  br i1 %last, label %test, label %row
test:
  ; Stop on the upper 3x3 matrix's largest absolute row sum.
  %wide = fpext float %norm to double
  %converged = fcmp ole double %wide, f0x3F1A36E2EB1C432D
  %iteration1 = add i32 %iteration, 1
  %limit = icmp eq i32 %iteration1, 100
  %done = or i1 %converged, %limit
  br i1 %done, label %factor, label %iterate
factor:
  %status = call i32 @pbrt_mat4_invert(ptr %r, ptr %inverse)
  %success = icmp ne i32 %status, 0
  br i1 %success, label %store, label %fail
store:
  call void @scene_matrix_product(ptr %inverse, ptr %linear, ptr %scale)
  %quat = call <4 x float> @quaternion(ptr %r)
  store <4 x float> %quat, ptr %rotation, align 16
  ret i1 true
fail:
  ret i1 false
}

define internal float @dot4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %p = fmul <4 x float> %a, %b
  %x = extractelement <4 x float> %p, i32 0
  %y = extractelement <4 x float> %p, i32 1
  %z = extractelement <4 x float> %p, i32 2
  %w = extractelement <4 x float> %p, i32 3
  %xy = fadd float %x, %y
  %xyz = fadd float %xy, %z
  %result = fadd float %xyz, %w
  ret float %result
}

define internal float @sinc(float %x) nounwind memory(none) {
entry:
  %sq = fmul float %x, %x
  %v = fsub float 1.0, %sq
  %tiny = fcmp oeq float %v, 1.0
  br i1 %tiny, label %one, label %eval
one:
  ret float 1.0
eval:
  %sin = call float @pbrt_cpu_sinf(float %x)
  %result = fdiv float %sin, %x
  ret float %result
}

define dso_local i1 @pbrt_transforms_differ(ptr %start, ptr %finish) nounwind memory(argmem: read) {
entry:
  br label %compare
compare:
  %i = phi i32 [ 0, %entry ], [ %i1, %same ]
  %pa = getelementptr <4 x float>, ptr %start, i32 %i
  %pb = getelementptr <4 x float>, ptr %finish, i32 %i
  %row_a = load <4 x float>, ptr %pa, align 16
  %row_b = load <4 x float>, ptr %pb, align 16
  %different = fcmp une <4 x float> %row_a, %row_b
  %mask = bitcast <4 x i1> %different to i4
  %moving = icmp ne i4 %mask, 0
  br i1 %moving, label %yes, label %same
same:
  %i1 = add i32 %i, 1
  %last = icmp eq i32 %i1, 4
  br i1 %last, label %no, label %compare
yes:
  ret i1 true
no:
  ret i1 false
}

define internal i1 @animation_init(ptr %anim, ptr %start, ptr %finish, float %t0, float %t1) nounwind {
entry:
  %end = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 1
  %s0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 2
  %s1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 3
  %q0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 4
  %q1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 5
  %time0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 6
  %time1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 7
  %angle = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 8
  %den = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 9
  %a = load %struct.Transform, ptr %start, align 16
  %b = load %struct.Transform, ptr %finish, align 16
  store %struct.Transform %a, ptr %anim, align 16
  store %struct.Transform %b, ptr %end, align 16
  store float %t0, ptr %time0, align 4
  store float %t1, ptr %time1, align 4
  %motion = call i1 @pbrt_transforms_differ(ptr %start, ptr %finish)
  br i1 %motion, label %decompose_start, label %stationary
stationary:
  ; Zero distinguishes static transforms from a positive shortest-arc sinc.
  store float 0.0, ptr %den, align 4
  ret i1 true
decompose_start:
  %start_ok = call i1 @decompose(ptr %start, ptr %q0, ptr %s0)
  br i1 %start_ok, label %decompose_end, label %fail
decompose_end:
  %end_ok = call i1 @decompose(ptr %finish, ptr %q1, ptr %s1)
  br i1 %end_ok, label %shortest, label %fail
shortest:
  %first = load <4 x float>, ptr %q0, align 16
  %raw = load <4 x float>, ptr %q1, align 16
  %dot = call float @dot4(<4 x float> %first, <4 x float> %raw)
  %flip = fcmp olt float %dot, 0.0
  %neg = fneg <4 x float> %raw
  %second = select i1 %flip, <4 x float> %neg, <4 x float> %raw
  store <4 x float> %second, ptr %q1, align 16
  %delta = fsub <4 x float> %second, %first
  %sq = call float @dot4(<4 x float> %delta, <4 x float> %delta)
  %chord = call float @llvm.sqrt.f32(float %sq)
  %half = fmul float %chord, 0.5
  %clamped = call float @llvm.minnum.f32(float %half, float 1.0)
  %wide = fpext float %clamped to double
  %arc = call double @pbrt_cpu_asin(double %wide)
  %rounded = fptrunc double %arc to float
  %theta = fmul float %rounded, 2.0
  %value = call float @sinc(float %theta)
  store float %theta, ptr %angle, align 4
  store float %value, ptr %den, align 4
  ret i1 true
fail:
  ret i1 false
}

define dso_local ptr @pbrt_instance_motion_new(ptr %start, ptr %end, float %t0, float %t1) nounwind {
entry:
  %motion = call ptr @lml_alloc(i64 ptrtoint (ptr getelementptr (%struct.AnimatedTransform, ptr null, i64 1) to i64))
  %allocated = icmp ne ptr %motion, null
  br i1 %allocated, label %init, label %fail
init:
  %ok = call i1 @animation_init(ptr %motion, ptr %start, ptr %end, float %t0, float %t1)
  br i1 %ok, label %done, label %release
release:
  call void @lml_free(ptr %motion)
  br label %fail
fail:
  ret ptr null
done:
  ret ptr %motion
}

define dso_local ptr @pbrt_instance_transform_at(ptr %fixed, ptr %motion, float %time, ptr %scratch) nounwind {
entry:
  %moving = icmp ne ptr %motion, null
  br i1 %moving, label %sample, label %static
sample:
  call void @interpolate(ptr %motion, float %time, ptr %scratch)
  ret ptr %scratch
static:
  ret ptr %fixed
}

define internal <4 x float> @broadcast(float %x) nounwind memory(none) alwaysinline {
entry:
  %lane = insertelement <4 x float> poison, float %x, i32 0
  %all = shufflevector <4 x float> %lane, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %all
}

; Keep Slerp's order even for nearly coincident rotations.
define internal <4 x float> @slerp_part(<4 x float> %q, float %t, float %theta, float %den) nounwind memory(none) {
entry:
  %arc = fmul float %t, %theta
  %scale = call float @sinc(float %arc)
  %tv = call <4 x float> @broadcast(float %t)
  %sv = call <4 x float> @broadcast(float %scale)
  %dv = call <4 x float> @broadcast(float %den)
  %a = fmul <4 x float> %q, %tv
  %b = fmul <4 x float> %a, %sv
  %result = fdiv <4 x float> %b, %dv
  ret <4 x float> %result
}

define internal void @rotation(<4 x float> %q, ptr %out) nounwind {
entry:
  %x = extractelement <4 x float> %q, i32 0
  %y = extractelement <4 x float> %q, i32 1
  %z = extractelement <4 x float> %q, i32 2
  %w = extractelement <4 x float> %q, i32 3
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %zz = fmul float %z, %z
  %xy = fmul float %x, %y
  %xz = fmul float %x, %z
  %yz = fmul float %y, %z
  %wx = fmul float %x, %w
  %wy = fmul float %y, %w
  %wz = fmul float %z, %w
  %inverse = getelementptr %struct.Transform, ptr %out, i64 0, i32 1
  call void @pbrt_mat4_identity(ptr %inverse)
  %t00 = fadd float %yy, %zz
  %d00 = fmul float 2.0, %t00
  %r00 = fsub float 1.0, %d00
  %p00 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 0, i32 0
  store float %r00, ptr %p00, align 4
  %t01 = fadd float %xy, %wz
  %d01 = fmul float 2.0, %t01
  %p01 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 0, i32 1
  store float %d01, ptr %p01, align 4
  %t02 = fsub float %xz, %wy
  %d02 = fmul float 2.0, %t02
  %p02 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 0, i32 2
  store float %d02, ptr %p02, align 4
  %t10 = fsub float %xy, %wz
  %d10 = fmul float 2.0, %t10
  %p10 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 1, i32 0
  store float %d10, ptr %p10, align 4
  %t11 = fadd float %xx, %zz
  %d11 = fmul float 2.0, %t11
  %r11 = fsub float 1.0, %d11
  %p11 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 1, i32 1
  store float %r11, ptr %p11, align 4
  %t12 = fadd float %yz, %wx
  %d12 = fmul float 2.0, %t12
  %p12 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 1, i32 2
  store float %d12, ptr %p12, align 4
  %t20 = fadd float %xz, %wy
  %d20 = fmul float 2.0, %t20
  %p20 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 2, i32 0
  store float %d20, ptr %p20, align 4
  %t21 = fsub float %yz, %wx
  %d21 = fmul float 2.0, %t21
  %p21 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 2, i32 1
  store float %d21, ptr %p21, align 4
  %t22 = fadd float %xx, %yy
  %d22 = fmul float 2.0, %t22
  %r22 = fsub float 1.0, %d22
  %p22 = getelementptr %struct.SquareMatrix4, ptr %inverse, i64 0, i32 0, i32 2, i32 2
  store float %r22, ptr %p22, align 4
  ; PBRT's left-handed coordinates use the transpose for the forward map.
  call void @pbrt_mat4_transpose(ptr %inverse, ptr %out)
  ret void
}

define internal float @blend_translation(ptr %anim, ptr %end, i32 %row, float %u, float %v) nounwind memory(argmem: read) alwaysinline {
entry:
  %a = call float @element(ptr %anim, i32 %row, i32 3)
  %b = call float @element(ptr %end, i32 %row, i32 3)
  %x = fmul float %u, %a
  %y = fmul float %v, %b
  %r = fadd float %x, %y
  ret float %r
}

define internal void @interpolate(ptr %anim, float %time, ptr %out) nounwind {
entry:
  %trans = alloca %struct.Transform, align 32
  %rot = alloca %struct.Transform, align 32
  %scale = alloca %struct.Transform, align 32
  %tr = alloca %struct.Transform, align 32
  %end = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 1
  %time0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 6
  %time1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 7
  %den_p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 9
  %t0 = load float, ptr %time0, align 4
  %t1 = load float, ptr %time1, align 4
  %den = load float, ptr %den_p, align 4
  %static = fcmp oeq float %den, 0.0
  %before = fcmp ole float %time, %t0
  %after = fcmp oge float %time, %t1
  %first = or i1 %static, %before
  %clamp = or i1 %first, %after
  br i1 %clamp, label %endpoint, label %evaluate
endpoint:
  %selected = select i1 %first, ptr %anim, ptr %end
  %exact = load %struct.Transform, ptr %selected, align 16
  store %struct.Transform %exact, ptr %out, align 16
  ret void
evaluate:
  %dt = fsub float %time, %t0
  %duration = fsub float %t1, %t0
  %v = fdiv float %dt, %duration
  %u = fsub float 1.0, %v
  %tx = call float @blend_translation(ptr %anim, ptr %end, i32 0, float %u, float %v)
  %ty = call float @blend_translation(ptr %anim, ptr %end, i32 1, float %u, float %v)
  %tz = call float @blend_translation(ptr %anim, ptr %end, i32 2, float %u, float %v)
  %d0 = insertvalue %struct.Vec3f poison, float %tx, 0
  %d1 = insertvalue %struct.Vec3f %d0, float %ty, 1
  %offset = insertvalue %struct.Vec3f %d1, float %tz, 2
  call void @pbrt_xform_translate(%struct.Vec3f %offset, ptr %trans)
  %q0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 4
  %q1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 5
  %angle = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 8
  %a = load <4 x float>, ptr %q0, align 16
  %b = load <4 x float>, ptr %q1, align 16
  %theta = load float, ptr %angle, align 4
  %left = call <4 x float> @slerp_part(<4 x float> %a, float %u, float %theta, float %den)
  %right = call <4 x float> @slerp_part(<4 x float> %b, float %v, float %theta, float %den)
  %q = fadd <4 x float> %left, %right
  call void @rotation(<4 x float> %q, ptr %rot)
  %u4 = call <4 x float> @broadcast(float %u)
  %v4 = call <4 x float> @broadcast(float %v)
  br label %row
row:
  %i = phi i32 [ 0, %evaluate ], [ %next, %row ]
  %s0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 2, i32 0, i32 %i
  %s1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 3, i32 0, i32 %i
  %s2 = getelementptr <4 x float>, ptr %scale, i32 %i
  %first_row = load <4 x float>, ptr %s0, align 16
  %last_row = load <4 x float>, ptr %s1, align 16
  %a4 = fmul <4 x float> %u4, %first_row
  %b4 = fmul <4 x float> %v4, %last_row
  %result = fadd <4 x float> %a4, %b4
  store <4 x float> %result, ptr %s2, align 16
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 4
  br i1 %done, label %invert, label %row
invert:
  %inverse = getelementptr %struct.Transform, ptr %scale, i64 0, i32 1
  %status = call i32 @pbrt_mat4_invert(ptr %scale, ptr %inverse)
  %ok = icmp ne i32 %status, 0
  br i1 %ok, label %compose, label %singular
singular:
  ; A singular intermediate scale keeps its forward transform but has no
  ; inverse. Mark the inverse elements as NaNs as Transform(matrix) does.
  %one = getelementptr %struct.SquareMatrix4, ptr null, i64 1
  %bytes = ptrtoint ptr %one to i64
  call void @llvm.memset.p0.i64(ptr %inverse, i8 -1, i64 %bytes, i1 false)
  br label %compose
compose:
  call void @pbrt_scene_compose(ptr %trans, ptr %rot, ptr %tr)
  call void @pbrt_scene_compose(ptr %tr, ptr %scale, ptr %out)
  ret void
}

; Capture the fixed render frame at the midpoint of TransformTimes, not
; the shutter interval. Interpolate the two endpoints in that new basis.
define dso_local i1 @pbrt_camera_frame(ptr %start, ptr %finish, float %t0, float %t1, i32 %mode, ptr %frame, ptr %slot) nounwind {
entry:
  %world = alloca %struct.AnimatedTransform, align 32
  %render_from_world = alloca %struct.Transform, align 32
  %first = alloca %struct.Transform, align 32
  %last = alloca %struct.Transform, align 32
  %ok = call i1 @animation_init(ptr %world, ptr %start, ptr %finish, float %t0, float %t1)
  br i1 %ok, label %choose, label %fail
choose:
  %is_world = icmp eq i32 %mode, 1
  %is_camera = icmp eq i32 %mode, 2
  br i1 %is_world, label %world_space, label %midpoint
world_space:
  call void @pbrt_xform_identity(ptr %frame)
  br label %check
midpoint:
  %sum = fadd float %t0, %t1
  %mid = fmul float %sum, 0.5
  call void @interpolate(ptr %world, float %mid, ptr %frame)
  br i1 %is_camera, label %check, label %camera_world
camera_world:
  %origin = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f zeroinitializer)
  call void @pbrt_xform_translate(%struct.Vec3f %origin, ptr %frame)
  br label %check
check:
  %den_p = getelementptr %struct.AnimatedTransform, ptr %world, i64 0, i32 9
  %den = load float, ptr %den_p, align 4
  %moving = fcmp une float %den, 0.0
  %needed = or i1 %is_camera, %moving
  br i1 %needed, label %allocate, label %commit
allocate:
  %one = getelementptr %struct.CameraMotion, ptr null, i64 1
  %bytes = ptrtoint ptr %one to i64
  %motion = call ptr @lml_alloc(i64 %bytes)
  %valid = icmp ne ptr %motion, null
  br i1 %valid, label %convert, label %fail
convert:
  %target = getelementptr %struct.CameraMotion, ptr %motion, i64 0, i32 1
  %transform = load %struct.Transform, ptr %frame, align 16
  store %struct.Transform %transform, ptr %target, align 16
  %forward = extractvalue %struct.Transform %transform, 0
  %inverse = extractvalue %struct.Transform %transform, 1
  %r0 = insertvalue %struct.Transform poison, %struct.SquareMatrix4 %inverse, 0
  %r1 = insertvalue %struct.Transform %r0, %struct.SquareMatrix4 %forward, 1
  store %struct.Transform %r1, ptr %render_from_world, align 16
  call void @pbrt_scene_compose(ptr %render_from_world, ptr %start, ptr %first)
  call void @pbrt_scene_compose(ptr %render_from_world, ptr %finish, ptr %last)
  %ready = call i1 @animation_init(ptr %motion, ptr %first, ptr %last, float %t0, float %t1)
  br i1 %ready, label %commit, label %release
release:
  call void @lml_free(ptr %motion)
  br label %fail
fail:
  ret i1 false
commit:
  %new = phi ptr [ null, %check ], [ %motion, %convert ]
  %previous = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %previous)
  store ptr %new, ptr %slot, align 8
  ret i1 true
}

; Return either the inline transform, or the caller's scratch transform.
define dso_local ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch) nounwind {
entry:
  %slot = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0, i32 2
  %motion = load ptr, ptr %slot, align 8
  %present = icmp ne ptr %motion, null
  br i1 %present, label %test, label %stationary
test:
  %den_p = getelementptr %struct.AnimatedTransform, ptr %motion, i64 0, i32 9
  %den = load float, ptr %den_p, align 4
  %moving = fcmp une float %den, 0.0
  br i1 %moving, label %animated, label %stationary
stationary:
  %stored = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  ret ptr %stored
animated:
  call void @interpolate(ptr %motion, float %time, ptr %scratch)
  ret ptr %scratch
}

; World-space G-buffer output always uses the same render frame.
define dso_local ptr @pbrt_camera_world_frame(ptr %cam) nounwind memory(read) {
entry:
  %slot = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0, i32 2
  %motion = load ptr, ptr %slot, align 8
  %present = icmp ne ptr %motion, null
  %frame = getelementptr %struct.CameraMotion, ptr %motion, i64 0, i32 1
  %result = select i1 %present, ptr %frame, ptr null
  ret ptr %result
}

; EXR m44f attributes store four row-major binary32 vectors in both builds.
define internal void @store_m44f(ptr %dst, ptr %matrix) nounwind {
entry:
  br label %row
row:
  %i = phi i64 [ 0, %entry ], [ %next, %row ]
  %src = getelementptr <4 x float>, ptr %matrix, i64 %i
  %values = load <4 x float>, ptr %src, align 16
  %offset = shl i64 %i, 4
  %out = getelementptr i8, ptr %dst, i64 %offset
  store <4 x float> %values, ptr %out, align 4
  %next = add nuw i64 %i, 1
  %done = icmp eq i64 %next, 4
  br i1 %done, label %exit, label %row
exit:
  ret void
}

; Reconstruct the world-to-camera transform at shutter open. A camera with
; no motion payload stores just the translation of its fixed render frame.
; Only projective cameras have a world-to-NDC matrix.
define dso_local i1 @pbrt_camera_metadata(ptr %cam, ptr %camera, ptr %ndc) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %fallback = alloca %struct.Transform, align 32
  %view = alloca %struct.SquareMatrix4, align 32
  %screen = alloca %struct.SquareMatrix4, align 32
  %bias = alloca %struct.SquareMatrix4, align 32
  %project = alloca %struct.SquareMatrix4, align 32
  %result = alloca %struct.SquareMatrix4, align 32
  %shutter = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 10
  %time = load float, ptr %shutter, align 4
  %xf = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %world = call ptr @pbrt_camera_world_frame(ptr %cam)
  %stored = icmp ne ptr %world, null
  br i1 %stored, label %compose, label %translate
translate:
  %op = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 15
  %origin = load %struct.Vec3f, ptr %op, align 4
  call void @pbrt_xform_translate(%struct.Vec3f %origin, ptr %fallback)
  br label %compose
compose:
  %frame = phi ptr [ %world, %entry ], [ %fallback, %translate ]
  %camera_from_render = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %render_from_world = getelementptr %struct.Transform, ptr %frame, i64 0, i32 1
  call void @scene_matrix_product(ptr %camera_from_render, ptr %render_from_world, ptr %view)
  call void @store_m44f(ptr %camera, ptr %view)
  %kind = load i32, ptr %cam, align 4
  switch i32 %kind, label %no_ndc [ i32 0, label %perspective i32 1, label %orthographic ]
no_ndc:
  ret i1 false
orthographic:
  call void @pbrt_mat4_identity(ptr %screen)
  br label %normalize
perspective:
  ; PBRT uses 0.01f as the near plane even when Float is double.
  %tp = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %tan = load float, ptr %tp, align 4
  %inv = fdiv float 1.0, %tan
  %depth = fsub float 1000.0, f0x3C23D70A
  %scale = fdiv float 1000.0, %depth
  %offset = fmul float -1000.0, f0x3C23D70A
  %bias_z = fdiv float %offset, %depth
  %x = insertelement <4 x float> zeroinitializer, float %inv, i32 0
  %y = insertelement <4 x float> zeroinitializer, float %inv, i32 1
  %z0 = insertelement <4 x float> zeroinitializer, float %scale, i32 2
  %z = insertelement <4 x float> %z0, float %bias_z, i32 3
  %yp = getelementptr <4 x float>, ptr %screen, i64 1
  %zp = getelementptr <4 x float>, ptr %screen, i64 2
  %wp = getelementptr <4 x float>, ptr %screen, i64 3
  store <4 x float> %x, ptr %screen, align 16
  store <4 x float> %y, ptr %yp, align 16
  store <4 x float> %z, ptr %zp, align 16
  store <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, ptr %wp, align 16
  br label %normalize
normalize:
  store %struct.SquareMatrix4 {
    [4 x <4 x float>] [
      <4 x float> <float 0.5, float 0.0, float 0.0, float 0.5>,
      <4 x float> <float 0.0, float 0.5, float 0.0, float 0.5>,
      <4 x float> <float 0.0, float 0.0, float 0.5, float 0.5>,
      <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>
    ]
  }, ptr %bias, align 32
  call void @scene_matrix_product(ptr %bias, ptr %screen, ptr %project)
  call void @scene_matrix_product(ptr %project, ptr %view, ptr %result)
  call void @store_m44f(ptr %ndc, ptr %result)
  ret i1 true
}

; Differentiate the quaternion arc times the interpolated scale and shear.
; Each of the three output axes uses five affine functions of the input
; point. Compute the x, y and z coefficients together, in PBRT order.
define internal void @motion_terms(ptr %anim, <4 x float> %q, <4 x float> %perp, float %angle, ptr %output) nounwind {
entry:
  %theta = call <4 x float> @broadcast(float %angle)
  %scale0 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 2
  %s00_p = getelementptr <4 x float>, ptr %scale0, i32 0
  %s00 = load <4 x float>, ptr %s00_p, align 16
  %s01_p = getelementptr <4 x float>, ptr %scale0, i32 1
  %s01 = load <4 x float>, ptr %s01_p, align 16
  %s02_p = getelementptr <4 x float>, ptr %scale0, i32 2
  %s02 = load <4 x float>, ptr %s02_p, align 16
  %scale1 = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 3
  %s10_p = getelementptr <4 x float>, ptr %scale1, i32 0
  %s10 = load <4 x float>, ptr %s10_p, align 16
  %s11_p = getelementptr <4 x float>, ptr %scale1, i32 1
  %s11 = load <4 x float>, ptr %s11_p, align 16
  %s12_p = getelementptr <4 x float>, ptr %scale1, i32 2
  %s12 = load <4 x float>, ptr %s12_p, align 16
  %q0x_value = extractelement <4 x float> %q, i32 0
  %q0x = call <4 x float> @broadcast(float %q0x_value)
  %q0y_value = extractelement <4 x float> %q, i32 1
  %q0y = call <4 x float> @broadcast(float %q0y_value)
  %q0z_value = extractelement <4 x float> %q, i32 2
  %q0z = call <4 x float> @broadcast(float %q0z_value)
  %q0w_value = extractelement <4 x float> %q, i32 3
  %q0w = call <4 x float> @broadcast(float %q0w_value)
  %qperpx_value = extractelement <4 x float> %perp, i32 0
  %qperpx = call <4 x float> @broadcast(float %qperpx_value)
  %qperpy_value = extractelement <4 x float> %perp, i32 1
  %qperpy = call <4 x float> @broadcast(float %qperpy_value)
  %qperpz_value = extractelement <4 x float> %perp, i32 2
  %qperpz = call <4 x float> @broadcast(float %qperpz_value)
  %qperpw_value = extractelement <4 x float> %perp, i32 3
  %qperpw = call <4 x float> @broadcast(float %qperpw_value)

  ; X derivative, term 1
  %v0 = fneg <4 x float> splat (float 1.0)
  %v1 = fmul <4 x float> %q0y, %q0y
  %v2 = fadd <4 x float> %v0, %v1
  %v3 = fmul <4 x float> %q0z, %q0z
  %v4 = fadd <4 x float> %v2, %v3
  %v5 = fmul <4 x float> %qperpy, %qperpy
  %v6 = fadd <4 x float> %v4, %v5
  %v7 = fmul <4 x float> %qperpz, %qperpz
  %v8 = fadd <4 x float> %v6, %v7
  %v9 = fmul <4 x float> %v8, %s00
  %v10 = fmul <4 x float> %q0w, %q0z
  %v11 = fmul <4 x float> %v10, %s01
  %v12 = fadd <4 x float> %v9, %v11
  %v13 = fmul <4 x float> %qperpx, %qperpy
  %v14 = fmul <4 x float> %v13, %s01
  %v15 = fsub <4 x float> %v12, %v14
  %v16 = fmul <4 x float> %qperpw, %qperpz
  %v17 = fmul <4 x float> %v16, %s01
  %v18 = fadd <4 x float> %v15, %v17
  %v19 = fmul <4 x float> %q0w, %q0y
  %v20 = fmul <4 x float> %v19, %s02
  %v21 = fsub <4 x float> %v18, %v20
  %v22 = fmul <4 x float> %qperpw, %qperpy
  %v23 = fmul <4 x float> %v22, %s02
  %v24 = fsub <4 x float> %v21, %v23
  %v25 = fmul <4 x float> %qperpx, %qperpz
  %v26 = fmul <4 x float> %v25, %s02
  %v27 = fsub <4 x float> %v24, %v26
  %v28 = fadd <4 x float> %v27, %s10
  %v29 = fmul <4 x float> %v1, %s10
  %v30 = fsub <4 x float> %v28, %v29
  %v31 = fmul <4 x float> %v3, %s10
  %v32 = fsub <4 x float> %v30, %v31
  %v33 = fmul <4 x float> %v5, %s10
  %v34 = fsub <4 x float> %v32, %v33
  %v35 = fmul <4 x float> %v7, %s10
  %v36 = fsub <4 x float> %v34, %v35
  %v37 = fmul <4 x float> %v10, %s11
  %v38 = fsub <4 x float> %v36, %v37
  %v39 = fmul <4 x float> %v13, %s11
  %v40 = fadd <4 x float> %v38, %v39
  %v41 = fmul <4 x float> %v16, %s11
  %v42 = fsub <4 x float> %v40, %v41
  %v43 = fmul <4 x float> %v19, %s12
  %v44 = fadd <4 x float> %v42, %v43
  %v45 = fmul <4 x float> %v22, %s12
  %v46 = fadd <4 x float> %v44, %v45
  %v47 = fmul <4 x float> %v25, %s12
  %v48 = fadd <4 x float> %v46, %v47
  %v49 = fmul <4 x float> %q0y, %s01
  %v50 = fneg <4 x float> %v49
  %v51 = fmul <4 x float> %q0z, %s02
  %v52 = fsub <4 x float> %v50, %v51
  %v53 = fmul <4 x float> %q0y, %s11
  %v54 = fadd <4 x float> %v52, %v53
  %v55 = fmul <4 x float> %q0z, %s12
  %v56 = fadd <4 x float> %v54, %v55
  %v57 = fmul <4 x float> %q0x, %v56
  %v58 = fadd <4 x float> %v48, %v57
  %term0_1 = getelementptr <4 x float>, ptr %output, i32 0
  store <4 x float> %v58, ptr %term0_1, align 16

  ; X derivative, term 2
  %v59 = fmul <4 x float> %v5, %s00
  %v60 = fneg <4 x float> %v59
  %v61 = fmul <4 x float> %v7, %s00
  %v62 = fsub <4 x float> %v60, %v61
  %v63 = fadd <4 x float> %v62, %v14
  %v64 = fsub <4 x float> %v63, %v17
  %v65 = fadd <4 x float> %v64, %v23
  %v66 = fadd <4 x float> %v65, %v26
  %v67 = fsub <4 x float> %s00, %s10
  %v68 = fmul <4 x float> %v1, %v67
  %v69 = fadd <4 x float> %v66, %v68
  %v70 = fmul <4 x float> %v3, %v67
  %v71 = fadd <4 x float> %v69, %v70
  %v72 = fadd <4 x float> %v71, %v33
  %v73 = fadd <4 x float> %v72, %v35
  %v74 = fsub <4 x float> %v73, %v39
  %v75 = fadd <4 x float> %v74, %v41
  %v76 = fsub <4 x float> %v75, %v45
  %v77 = fsub <4 x float> %v76, %v47
  %v78 = fmul <4 x float> splat (float 2.0), %q0x
  %v79 = fmul <4 x float> %v78, %qperpy
  %v80 = fmul <4 x float> %v79, %s01
  %v81 = fmul <4 x float> %v80, %theta
  %v82 = fadd <4 x float> %v77, %v81
  %v83 = fmul <4 x float> splat (float 2.0), %q0w
  %v84 = fmul <4 x float> %v83, %qperpz
  %v85 = fmul <4 x float> %v84, %s01
  %v86 = fmul <4 x float> %v85, %theta
  %v87 = fsub <4 x float> %v82, %v86
  %v88 = fmul <4 x float> %v83, %qperpy
  %v89 = fmul <4 x float> %v88, %s02
  %v90 = fmul <4 x float> %v89, %theta
  %v91 = fadd <4 x float> %v87, %v90
  %v92 = fmul <4 x float> %v78, %qperpz
  %v93 = fmul <4 x float> %v92, %s02
  %v94 = fmul <4 x float> %v93, %theta
  %v95 = fadd <4 x float> %v91, %v94
  %v96 = fneg <4 x float> %s01
  %v97 = fadd <4 x float> %v96, %s11
  %v98 = fmul <4 x float> %q0x, %v97
  %v99 = fneg <4 x float> %s02
  %v100 = fadd <4 x float> %v99, %s12
  %v101 = fmul <4 x float> %q0w, %v100
  %v102 = fadd <4 x float> %v98, %v101
  %v103 = fneg <4 x float> splat (float 2.0)
  %v104 = fmul <4 x float> %v103, %qperpy
  %v105 = fmul <4 x float> %v104, %s00
  %v106 = fmul <4 x float> %qperpx, %s01
  %v107 = fadd <4 x float> %v105, %v106
  %v108 = fmul <4 x float> %qperpw, %s02
  %v109 = fadd <4 x float> %v107, %v108
  %v110 = fmul <4 x float> splat (float 2.0), %v109
  %v111 = fmul <4 x float> %v110, %theta
  %v112 = fadd <4 x float> %v102, %v111
  %v113 = fmul <4 x float> %q0y, %v112
  %v114 = fadd <4 x float> %v95, %v113
  %v115 = fsub <4 x float> %s01, %s11
  %v116 = fmul <4 x float> %q0w, %v115
  %v117 = fmul <4 x float> %q0x, %v100
  %v118 = fadd <4 x float> %v116, %v117
  %v119 = fmul <4 x float> splat (float 2.0), %qperpz
  %v120 = fmul <4 x float> %v119, %s00
  %v121 = fmul <4 x float> %qperpw, %s01
  %v122 = fadd <4 x float> %v120, %v121
  %v123 = fmul <4 x float> %qperpx, %s02
  %v124 = fsub <4 x float> %v122, %v123
  %v125 = fmul <4 x float> splat (float 2.0), %v124
  %v126 = fmul <4 x float> %v125, %theta
  %v127 = fsub <4 x float> %v118, %v126
  %v128 = fmul <4 x float> %q0z, %v127
  %v129 = fadd <4 x float> %v114, %v128
  %term0_2 = getelementptr <4 x float>, ptr %output, i32 1
  store <4 x float> %v129, ptr %term0_2, align 16

  ; X derivative, term 3
  %v130 = fmul <4 x float> %q0x, %qperpy
  %v131 = fmul <4 x float> %v130, %s01
  %v132 = fmul <4 x float> %q0w, %qperpz
  %v133 = fmul <4 x float> %v132, %s01
  %v134 = fsub <4 x float> %v131, %v133
  %v135 = fmul <4 x float> %q0w, %qperpy
  %v136 = fmul <4 x float> %v135, %s02
  %v137 = fadd <4 x float> %v134, %v136
  %v138 = fmul <4 x float> %q0x, %qperpz
  %v139 = fmul <4 x float> %v138, %s02
  %v140 = fadd <4 x float> %v137, %v139
  %v141 = fmul <4 x float> %v130, %s11
  %v142 = fsub <4 x float> %v140, %v141
  %v143 = fmul <4 x float> %v132, %s11
  %v144 = fadd <4 x float> %v142, %v143
  %v145 = fmul <4 x float> %v135, %s12
  %v146 = fsub <4 x float> %v144, %v145
  %v147 = fmul <4 x float> %v138, %s12
  %v148 = fsub <4 x float> %v146, %v147
  %v149 = fmul <4 x float> splat (float 2.0), %qperpy
  %v150 = fmul <4 x float> %v149, %s10
  %v151 = fadd <4 x float> %v109, %v150
  %v152 = fmul <4 x float> %qperpx, %s11
  %v153 = fsub <4 x float> %v151, %v152
  %v154 = fmul <4 x float> %qperpw, %s12
  %v155 = fsub <4 x float> %v153, %v154
  %v156 = fmul <4 x float> %q0y, %v155
  %v157 = fadd <4 x float> %v148, %v156
  %v158 = fmul <4 x float> %v103, %qperpz
  %v159 = fmul <4 x float> %v158, %s00
  %v160 = fsub <4 x float> %v159, %v121
  %v161 = fadd <4 x float> %v160, %v123
  %v162 = fmul <4 x float> %v119, %s10
  %v163 = fadd <4 x float> %v161, %v162
  %v164 = fmul <4 x float> %qperpw, %s11
  %v165 = fadd <4 x float> %v163, %v164
  %v166 = fmul <4 x float> %qperpx, %s12
  %v167 = fsub <4 x float> %v165, %v166
  %v168 = fmul <4 x float> %q0z, %v167
  %v169 = fadd <4 x float> %v157, %v168
  %v170 = fmul <4 x float> %v103, %v169
  %v171 = fmul <4 x float> %v170, %theta
  %term0_3 = getelementptr <4 x float>, ptr %output, i32 2
  store <4 x float> %v171, ptr %term0_3, align 16

  ; X derivative, term 4
  %v172 = fneg <4 x float> %v131
  %v173 = fadd <4 x float> %v172, %v133
  %v174 = fsub <4 x float> %v173, %v136
  %v175 = fsub <4 x float> %v174, %v139
  %v176 = fadd <4 x float> %v175, %v141
  %v177 = fsub <4 x float> %v176, %v143
  %v178 = fadd <4 x float> %v177, %v145
  %v179 = fadd <4 x float> %v178, %v147
  %v180 = fmul <4 x float> splat (float 2.0), %q0y
  %v181 = fmul <4 x float> %v180, %q0y
  %v182 = fmul <4 x float> %v181, %s00
  %v183 = fmul <4 x float> %v182, %theta
  %v184 = fadd <4 x float> %v179, %v183
  %v185 = fmul <4 x float> splat (float 2.0), %q0z
  %v186 = fmul <4 x float> %v185, %q0z
  %v187 = fmul <4 x float> %v186, %s00
  %v188 = fmul <4 x float> %v187, %theta
  %v189 = fadd <4 x float> %v184, %v188
  %v190 = fmul <4 x float> %v149, %qperpy
  %v191 = fmul <4 x float> %v190, %s00
  %v192 = fmul <4 x float> %v191, %theta
  %v193 = fsub <4 x float> %v189, %v192
  %v194 = fmul <4 x float> %v119, %qperpz
  %v195 = fmul <4 x float> %v194, %s00
  %v196 = fmul <4 x float> %v195, %theta
  %v197 = fsub <4 x float> %v193, %v196
  %v198 = fmul <4 x float> splat (float 2.0), %qperpx
  %v199 = fmul <4 x float> %v198, %qperpy
  %v200 = fmul <4 x float> %v199, %s01
  %v201 = fmul <4 x float> %v200, %theta
  %v202 = fadd <4 x float> %v197, %v201
  %v203 = fmul <4 x float> splat (float 2.0), %qperpw
  %v204 = fmul <4 x float> %v203, %qperpz
  %v205 = fmul <4 x float> %v204, %s01
  %v206 = fmul <4 x float> %v205, %theta
  %v207 = fsub <4 x float> %v202, %v206
  %v208 = fmul <4 x float> %v203, %qperpy
  %v209 = fmul <4 x float> %v208, %s02
  %v210 = fmul <4 x float> %v209, %theta
  %v211 = fadd <4 x float> %v207, %v210
  %v212 = fmul <4 x float> %v198, %qperpz
  %v213 = fmul <4 x float> %v212, %s02
  %v214 = fmul <4 x float> %v213, %theta
  %v215 = fadd <4 x float> %v211, %v214
  %v216 = fneg <4 x float> %v106
  %v217 = fsub <4 x float> %v216, %v108
  %v218 = fmul <4 x float> %v149, %v67
  %v219 = fadd <4 x float> %v217, %v218
  %v220 = fadd <4 x float> %v219, %v152
  %v221 = fadd <4 x float> %v220, %v154
  %v222 = fmul <4 x float> %v78, %s01
  %v223 = fmul <4 x float> %v222, %theta
  %v224 = fsub <4 x float> %v221, %v223
  %v225 = fmul <4 x float> %v83, %s02
  %v226 = fmul <4 x float> %v225, %theta
  %v227 = fsub <4 x float> %v224, %v226
  %v228 = fmul <4 x float> %q0y, %v227
  %v229 = fadd <4 x float> %v215, %v228
  %v230 = fsub <4 x float> %v124, %v162
  %v231 = fsub <4 x float> %v230, %v164
  %v232 = fadd <4 x float> %v231, %v166
  %v233 = fmul <4 x float> %v83, %s01
  %v234 = fmul <4 x float> %v233, %theta
  %v235 = fadd <4 x float> %v232, %v234
  %v236 = fmul <4 x float> %v78, %s02
  %v237 = fmul <4 x float> %v236, %theta
  %v238 = fsub <4 x float> %v235, %v237
  %v239 = fmul <4 x float> %q0z, %v238
  %v240 = fadd <4 x float> %v229, %v239
  %term0_4 = getelementptr <4 x float>, ptr %output, i32 3
  store <4 x float> %v240, ptr %term0_4, align 16

  ; X derivative, term 5
  %v241 = fadd <4 x float> %v59, %v61
  %v242 = fsub <4 x float> %v241, %v14
  %v243 = fadd <4 x float> %v242, %v17
  %v244 = fsub <4 x float> %v243, %v23
  %v245 = fsub <4 x float> %v244, %v26
  %v246 = fsub <4 x float> %v245, %v33
  %v247 = fsub <4 x float> %v246, %v35
  %v248 = fneg <4 x float> %s00
  %v249 = fadd <4 x float> %v248, %s10
  %v250 = fmul <4 x float> %v1, %v249
  %v251 = fadd <4 x float> %v247, %v250
  %v252 = fmul <4 x float> %v3, %v249
  %v253 = fadd <4 x float> %v251, %v252
  %v254 = fadd <4 x float> %v253, %v39
  %v255 = fsub <4 x float> %v254, %v41
  %v256 = fmul <4 x float> %q0x, %v115
  %v257 = fsub <4 x float> %s02, %s12
  %v258 = fmul <4 x float> %q0w, %v257
  %v259 = fadd <4 x float> %v256, %v258
  %v260 = fmul <4 x float> %q0y, %v259
  %v261 = fadd <4 x float> %v255, %v260
  %v262 = fadd <4 x float> %v261, %v45
  %v263 = fadd <4 x float> %v262, %v47
  %v264 = fmul <4 x float> %q0w, %s01
  %v265 = fneg <4 x float> %v264
  %v266 = fmul <4 x float> %q0x, %s02
  %v267 = fadd <4 x float> %v265, %v266
  %v268 = fmul <4 x float> %q0w, %s11
  %v269 = fadd <4 x float> %v267, %v268
  %v270 = fmul <4 x float> %q0x, %s12
  %v271 = fsub <4 x float> %v269, %v270
  %v272 = fmul <4 x float> %q0z, %v271
  %v273 = fadd <4 x float> %v263, %v272
  %v274 = fmul <4 x float> splat (float 2.0), %v273
  %v275 = fmul <4 x float> %v274, %theta
  %term0_5 = getelementptr <4 x float>, ptr %output, i32 4
  store <4 x float> %v275, ptr %term0_5, align 16

  ; Y derivative, term 1
  %v276 = fmul <4 x float> %v13, %s00
  %v277 = fneg <4 x float> %v276
  %v278 = fmul <4 x float> %v16, %s00
  %v279 = fsub <4 x float> %v277, %v278
  %v280 = fsub <4 x float> %v279, %s01
  %v281 = fmul <4 x float> %v3, %s01
  %v282 = fadd <4 x float> %v280, %v281
  %v283 = fmul <4 x float> %qperpx, %qperpx
  %v284 = fmul <4 x float> %v283, %s01
  %v285 = fadd <4 x float> %v282, %v284
  %v286 = fmul <4 x float> %v7, %s01
  %v287 = fadd <4 x float> %v285, %v286
  %v288 = fmul <4 x float> %q0y, %q0z
  %v289 = fmul <4 x float> %v288, %s02
  %v290 = fsub <4 x float> %v287, %v289
  %v291 = fmul <4 x float> %qperpw, %qperpx
  %v292 = fmul <4 x float> %v291, %s02
  %v293 = fadd <4 x float> %v290, %v292
  %v294 = fmul <4 x float> %qperpy, %qperpz
  %v295 = fmul <4 x float> %v294, %s02
  %v296 = fsub <4 x float> %v293, %v295
  %v297 = fmul <4 x float> %v13, %s10
  %v298 = fadd <4 x float> %v296, %v297
  %v299 = fmul <4 x float> %v16, %s10
  %v300 = fadd <4 x float> %v298, %v299
  %v301 = fmul <4 x float> %v10, %v249
  %v302 = fadd <4 x float> %v300, %v301
  %v303 = fmul <4 x float> %q0x, %q0x
  %v304 = fmul <4 x float> %v303, %v115
  %v305 = fadd <4 x float> %v302, %v304
  %v306 = fadd <4 x float> %v305, %s11
  %v307 = fmul <4 x float> %v3, %s11
  %v308 = fsub <4 x float> %v306, %v307
  %v309 = fmul <4 x float> %v283, %s11
  %v310 = fsub <4 x float> %v308, %v309
  %v311 = fmul <4 x float> %v7, %s11
  %v312 = fsub <4 x float> %v310, %v311
  %v313 = fmul <4 x float> %q0y, %v249
  %v314 = fadd <4 x float> %v313, %v258
  %v315 = fmul <4 x float> %q0x, %v314
  %v316 = fadd <4 x float> %v312, %v315
  %v317 = fmul <4 x float> %v288, %s12
  %v318 = fadd <4 x float> %v316, %v317
  %v319 = fmul <4 x float> %v291, %s12
  %v320 = fsub <4 x float> %v318, %v319
  %v321 = fmul <4 x float> %v294, %s12
  %v322 = fadd <4 x float> %v320, %v321
  %term1_1 = getelementptr <4 x float>, ptr %output, i32 5
  store <4 x float> %v322, ptr %term1_1, align 16

  ; Y derivative, term 2
  %v323 = fadd <4 x float> %v276, %v278
  %v324 = fadd <4 x float> %v323, %v281
  %v325 = fsub <4 x float> %v324, %v284
  %v326 = fsub <4 x float> %v325, %v286
  %v327 = fsub <4 x float> %v326, %v289
  %v328 = fsub <4 x float> %v327, %v292
  %v329 = fadd <4 x float> %v328, %v295
  %v330 = fsub <4 x float> %v329, %v297
  %v331 = fsub <4 x float> %v330, %v299
  %v332 = fadd <4 x float> %v331, %v304
  %v333 = fsub <4 x float> %v332, %v307
  %v334 = fadd <4 x float> %v333, %v309
  %v335 = fadd <4 x float> %v334, %v311
  %v336 = fadd <4 x float> %v335, %v317
  %v337 = fadd <4 x float> %v336, %v319
  %v338 = fsub <4 x float> %v337, %v321
  %v339 = fmul <4 x float> %v185, %qperpw
  %v340 = fmul <4 x float> %v339, %s00
  %v341 = fmul <4 x float> %v340, %theta
  %v342 = fadd <4 x float> %v338, %v341
  %v343 = fmul <4 x float> %v180, %qperpx
  %v344 = fmul <4 x float> %v343, %s00
  %v345 = fmul <4 x float> %v344, %theta
  %v346 = fadd <4 x float> %v342, %v345
  %v347 = fmul <4 x float> splat (float 4.0), %q0z
  %v348 = fmul <4 x float> %v347, %qperpz
  %v349 = fmul <4 x float> %v348, %s01
  %v350 = fmul <4 x float> %v349, %theta
  %v351 = fsub <4 x float> %v346, %v350
  %v352 = fmul <4 x float> %v185, %qperpy
  %v353 = fmul <4 x float> %v352, %s02
  %v354 = fmul <4 x float> %v353, %theta
  %v355 = fadd <4 x float> %v351, %v354
  %v356 = fmul <4 x float> %v180, %qperpz
  %v357 = fmul <4 x float> %v356, %s02
  %v358 = fmul <4 x float> %v357, %theta
  %v359 = fadd <4 x float> %v355, %v358
  %v360 = fmul <4 x float> %q0w, %s02
  %v361 = fadd <4 x float> %v360, %v313
  %v362 = fmul <4 x float> %q0w, %s12
  %v363 = fsub <4 x float> %v361, %v362
  %v364 = fmul <4 x float> %v149, %s00
  %v365 = fmul <4 x float> %v364, %theta
  %v366 = fadd <4 x float> %v363, %v365
  %v367 = fmul <4 x float> splat (float 4.0), %qperpx
  %v368 = fmul <4 x float> %v367, %s01
  %v369 = fmul <4 x float> %v368, %theta
  %v370 = fsub <4 x float> %v366, %v369
  %v371 = fmul <4 x float> %v203, %s02
  %v372 = fmul <4 x float> %v371, %theta
  %v373 = fsub <4 x float> %v370, %v372
  %v374 = fmul <4 x float> %q0x, %v373
  %v375 = fadd <4 x float> %v359, %v374
  %v376 = fmul <4 x float> %q0z, %s00
  %v377 = fneg <4 x float> %v376
  %v378 = fmul <4 x float> %q0z, %s10
  %v379 = fadd <4 x float> %v377, %v378
  %v380 = fmul <4 x float> %v120, %theta
  %v381 = fadd <4 x float> %v379, %v380
  %v382 = fmul <4 x float> %v198, %s02
  %v383 = fmul <4 x float> %v382, %theta
  %v384 = fsub <4 x float> %v381, %v383
  %v385 = fmul <4 x float> %q0w, %v384
  %v386 = fadd <4 x float> %v375, %v385
  %term1_2 = getelementptr <4 x float>, ptr %output, i32 6
  store <4 x float> %v386, ptr %term1_2, align 16

  ; Y derivative, term 3
  %v387 = fmul <4 x float> %v130, %s00
  %v388 = fneg <4 x float> %v387
  %v389 = fmul <4 x float> %v132, %s00
  %v390 = fsub <4 x float> %v388, %v389
  %v391 = fmul <4 x float> %v78, %qperpx
  %v392 = fmul <4 x float> %v391, %s01
  %v393 = fadd <4 x float> %v390, %v392
  %v394 = fmul <4 x float> %q0x, %qperpw
  %v395 = fmul <4 x float> %v394, %s02
  %v396 = fadd <4 x float> %v393, %v395
  %v397 = fmul <4 x float> %q0w, %qperpx
  %v398 = fmul <4 x float> %v397, %s02
  %v399 = fadd <4 x float> %v396, %v398
  %v400 = fmul <4 x float> %v130, %s10
  %v401 = fadd <4 x float> %v399, %v400
  %v402 = fmul <4 x float> %v132, %s10
  %v403 = fadd <4 x float> %v401, %v402
  %v404 = fmul <4 x float> %v391, %s11
  %v405 = fsub <4 x float> %v403, %v404
  %v406 = fmul <4 x float> %v394, %s12
  %v407 = fsub <4 x float> %v405, %v406
  %v408 = fmul <4 x float> %v397, %s12
  %v409 = fsub <4 x float> %v407, %v408
  %v410 = fmul <4 x float> %v119, %s01
  %v411 = fmul <4 x float> %qperpy, %s02
  %v412 = fsub <4 x float> %v410, %v411
  %v413 = fmul <4 x float> %qperpw, %v249
  %v414 = fadd <4 x float> %v412, %v413
  %v415 = fmul <4 x float> %v119, %s11
  %v416 = fsub <4 x float> %v414, %v415
  %v417 = fmul <4 x float> %qperpy, %s12
  %v418 = fadd <4 x float> %v416, %v417
  %v419 = fmul <4 x float> %q0z, %v418
  %v420 = fadd <4 x float> %v409, %v419
  %v421 = fmul <4 x float> %qperpx, %s00
  %v422 = fneg <4 x float> %v421
  %v423 = fmul <4 x float> %qperpz, %s02
  %v424 = fsub <4 x float> %v422, %v423
  %v425 = fmul <4 x float> %qperpx, %s10
  %v426 = fadd <4 x float> %v424, %v425
  %v427 = fmul <4 x float> %qperpz, %s12
  %v428 = fadd <4 x float> %v426, %v427
  %v429 = fmul <4 x float> %q0y, %v428
  %v430 = fadd <4 x float> %v420, %v429
  %v431 = fmul <4 x float> splat (float 2.0), %v430
  %v432 = fmul <4 x float> %v431, %theta
  %term1_3 = getelementptr <4 x float>, ptr %output, i32 7
  store <4 x float> %v432, ptr %term1_3, align 16

  ; Y derivative, term 4
  %v433 = fmul <4 x float> %v199, %s00
  %v434 = fmul <4 x float> %v433, %theta
  %v435 = fadd <4 x float> %v409, %v434
  %v436 = fmul <4 x float> %v204, %s00
  %v437 = fmul <4 x float> %v436, %theta
  %v438 = fadd <4 x float> %v435, %v437
  %v439 = fmul <4 x float> %v78, %q0x
  %v440 = fmul <4 x float> %v439, %s01
  %v441 = fmul <4 x float> %v440, %theta
  %v442 = fadd <4 x float> %v438, %v441
  %v443 = fmul <4 x float> %v186, %s01
  %v444 = fmul <4 x float> %v443, %theta
  %v445 = fadd <4 x float> %v442, %v444
  %v446 = fmul <4 x float> %v198, %qperpx
  %v447 = fmul <4 x float> %v446, %s01
  %v448 = fmul <4 x float> %v447, %theta
  %v449 = fsub <4 x float> %v445, %v448
  %v450 = fmul <4 x float> %v194, %s01
  %v451 = fmul <4 x float> %v450, %theta
  %v452 = fsub <4 x float> %v449, %v451
  %v453 = fmul <4 x float> %v83, %q0x
  %v454 = fmul <4 x float> %v453, %s02
  %v455 = fmul <4 x float> %v454, %theta
  %v456 = fadd <4 x float> %v452, %v455
  %v457 = fmul <4 x float> %v203, %qperpx
  %v458 = fmul <4 x float> %v457, %s02
  %v459 = fmul <4 x float> %v458, %theta
  %v460 = fsub <4 x float> %v456, %v459
  %v461 = fmul <4 x float> %v149, %qperpz
  %v462 = fmul <4 x float> %v461, %s02
  %v463 = fmul <4 x float> %v462, %theta
  %v464 = fadd <4 x float> %v460, %v463
  %v465 = fmul <4 x float> %v78, %s00
  %v466 = fmul <4 x float> %v465, %theta
  %v467 = fsub <4 x float> %v428, %v466
  %v468 = fmul <4 x float> %q0y, %v467
  %v469 = fadd <4 x float> %v464, %v468
  %v470 = fmul <4 x float> %v83, %s00
  %v471 = fmul <4 x float> %v470, %theta
  %v472 = fsub <4 x float> %v418, %v471
  %v473 = fmul <4 x float> %v180, %s02
  %v474 = fmul <4 x float> %v473, %theta
  %v475 = fsub <4 x float> %v472, %v474
  %v476 = fmul <4 x float> %q0z, %v475
  %v477 = fadd <4 x float> %v469, %v476
  %term1_4 = getelementptr <4 x float>, ptr %output, i32 8
  store <4 x float> %v477, ptr %term1_4, align 16

  ; Y derivative, term 5
  %v478 = fadd <4 x float> %v331, %v301
  %v479 = fadd <4 x float> %v478, %v304
  %v480 = fsub <4 x float> %v479, %v307
  %v481 = fadd <4 x float> %v480, %v309
  %v482 = fadd <4 x float> %v481, %v311
  %v483 = fadd <4 x float> %v482, %v315
  %v484 = fadd <4 x float> %v483, %v317
  %v485 = fadd <4 x float> %v484, %v319
  %v486 = fsub <4 x float> %v485, %v321
  %v487 = fmul <4 x float> %v103, %v486
  %v488 = fmul <4 x float> %v487, %theta
  %term1_5 = getelementptr <4 x float>, ptr %output, i32 9
  store <4 x float> %v488, ptr %term1_5, align 16

  ; Z derivative, term 1
  %v489 = fmul <4 x float> %v22, %s00
  %v490 = fmul <4 x float> %v25, %s00
  %v491 = fsub <4 x float> %v489, %v490
  %v492 = fmul <4 x float> %v288, %s01
  %v493 = fsub <4 x float> %v491, %v492
  %v494 = fmul <4 x float> %v291, %s01
  %v495 = fsub <4 x float> %v493, %v494
  %v496 = fmul <4 x float> %v294, %s01
  %v497 = fsub <4 x float> %v495, %v496
  %v498 = fsub <4 x float> %v497, %s02
  %v499 = fmul <4 x float> %v1, %s02
  %v500 = fadd <4 x float> %v498, %v499
  %v501 = fmul <4 x float> %v283, %s02
  %v502 = fadd <4 x float> %v500, %v501
  %v503 = fmul <4 x float> %v5, %s02
  %v504 = fadd <4 x float> %v502, %v503
  %v505 = fmul <4 x float> %v22, %s10
  %v506 = fsub <4 x float> %v504, %v505
  %v507 = fmul <4 x float> %v25, %s10
  %v508 = fadd <4 x float> %v506, %v507
  %v509 = fmul <4 x float> %q0x, %q0z
  %v510 = fmul <4 x float> %v509, %v249
  %v511 = fadd <4 x float> %v508, %v510
  %v512 = fmul <4 x float> %v288, %s11
  %v513 = fadd <4 x float> %v511, %v512
  %v514 = fmul <4 x float> %v291, %s11
  %v515 = fadd <4 x float> %v513, %v514
  %v516 = fmul <4 x float> %v294, %s11
  %v517 = fadd <4 x float> %v515, %v516
  %v518 = fmul <4 x float> %q0y, %v67
  %v519 = fadd <4 x float> %v518, %v98
  %v520 = fmul <4 x float> %q0w, %v519
  %v521 = fadd <4 x float> %v517, %v520
  %v522 = fmul <4 x float> %v303, %v257
  %v523 = fadd <4 x float> %v521, %v522
  %v524 = fadd <4 x float> %v523, %s12
  %v525 = fmul <4 x float> %v1, %s12
  %v526 = fsub <4 x float> %v524, %v525
  %v527 = fmul <4 x float> %v283, %s12
  %v528 = fsub <4 x float> %v526, %v527
  %v529 = fmul <4 x float> %v5, %s12
  %v530 = fsub <4 x float> %v528, %v529
  %term2_1 = getelementptr <4 x float>, ptr %output, i32 10
  store <4 x float> %v530, ptr %term2_1, align 16

  ; Z derivative, term 2
  %v531 = fmul <4 x float> %v19, %s00
  %v532 = fmul <4 x float> %v509, %s00
  %v533 = fsub <4 x float> %v531, %v532
  %v534 = fsub <4 x float> %v533, %v489
  %v535 = fadd <4 x float> %v534, %v490
  %v536 = fmul <4 x float> %q0w, %q0x
  %v537 = fmul <4 x float> %v536, %s01
  %v538 = fsub <4 x float> %v535, %v537
  %v539 = fsub <4 x float> %v538, %v492
  %v540 = fadd <4 x float> %v539, %v494
  %v541 = fadd <4 x float> %v540, %v496
  %v542 = fmul <4 x float> %v303, %s02
  %v543 = fadd <4 x float> %v541, %v542
  %v544 = fadd <4 x float> %v543, %v499
  %v545 = fsub <4 x float> %v544, %v501
  %v546 = fsub <4 x float> %v545, %v503
  %v547 = fmul <4 x float> %v19, %s10
  %v548 = fsub <4 x float> %v546, %v547
  %v549 = fmul <4 x float> %v509, %s10
  %v550 = fadd <4 x float> %v548, %v549
  %v551 = fadd <4 x float> %v550, %v505
  %v552 = fsub <4 x float> %v551, %v507
  %v553 = fmul <4 x float> %v536, %s11
  %v554 = fadd <4 x float> %v552, %v553
  %v555 = fadd <4 x float> %v554, %v512
  %v556 = fsub <4 x float> %v555, %v514
  %v557 = fsub <4 x float> %v556, %v516
  %v558 = fmul <4 x float> %v303, %s12
  %v559 = fsub <4 x float> %v557, %v558
  %v560 = fsub <4 x float> %v559, %v525
  %v561 = fadd <4 x float> %v560, %v527
  %v562 = fadd <4 x float> %v561, %v529
  %v563 = fmul <4 x float> %v180, %qperpw
  %v564 = fmul <4 x float> %v563, %s00
  %v565 = fmul <4 x float> %v564, %theta
  %v566 = fsub <4 x float> %v562, %v565
  %v567 = fmul <4 x float> %v185, %qperpx
  %v568 = fmul <4 x float> %v567, %s00
  %v569 = fmul <4 x float> %v568, %theta
  %v570 = fadd <4 x float> %v566, %v569
  %v571 = fmul <4 x float> %v88, %s00
  %v572 = fmul <4 x float> %v571, %theta
  %v573 = fsub <4 x float> %v570, %v572
  %v574 = fmul <4 x float> %v92, %s00
  %v575 = fmul <4 x float> %v574, %theta
  %v576 = fadd <4 x float> %v573, %v575
  %v577 = fmul <4 x float> %v78, %qperpw
  %v578 = fmul <4 x float> %v577, %s01
  %v579 = fmul <4 x float> %v578, %theta
  %v580 = fadd <4 x float> %v576, %v579
  %v581 = fmul <4 x float> %v83, %qperpx
  %v582 = fmul <4 x float> %v581, %s01
  %v583 = fmul <4 x float> %v582, %theta
  %v584 = fadd <4 x float> %v580, %v583
  %v585 = fmul <4 x float> %v352, %s01
  %v586 = fmul <4 x float> %v585, %theta
  %v587 = fadd <4 x float> %v584, %v586
  %v588 = fmul <4 x float> %v356, %s01
  %v589 = fmul <4 x float> %v588, %theta
  %v590 = fadd <4 x float> %v587, %v589
  %v591 = fmul <4 x float> splat (float 4.0), %q0x
  %v592 = fmul <4 x float> %v591, %qperpx
  %v593 = fmul <4 x float> %v592, %s02
  %v594 = fmul <4 x float> %v593, %theta
  %v595 = fsub <4 x float> %v590, %v594
  %v596 = fmul <4 x float> splat (float 4.0), %q0y
  %v597 = fmul <4 x float> %v596, %qperpy
  %v598 = fmul <4 x float> %v597, %s02
  %v599 = fmul <4 x float> %v598, %theta
  %v600 = fsub <4 x float> %v595, %v599
  %term2_2 = getelementptr <4 x float>, ptr %output, i32 11
  store <4 x float> %v600, ptr %term2_2, align 16

  ; Z derivative, term 3
  %v601 = fmul <4 x float> %v135, %s00
  %v602 = fneg <4 x float> %v601
  %v603 = fmul <4 x float> %v138, %s00
  %v604 = fadd <4 x float> %v602, %v603
  %v605 = fmul <4 x float> %v394, %s01
  %v606 = fadd <4 x float> %v604, %v605
  %v607 = fmul <4 x float> %v397, %s01
  %v608 = fadd <4 x float> %v606, %v607
  %v609 = fmul <4 x float> %v391, %s02
  %v610 = fsub <4 x float> %v608, %v609
  %v611 = fmul <4 x float> %v135, %s10
  %v612 = fadd <4 x float> %v610, %v611
  %v613 = fmul <4 x float> %v138, %s10
  %v614 = fsub <4 x float> %v612, %v613
  %v615 = fmul <4 x float> %v394, %s11
  %v616 = fsub <4 x float> %v614, %v615
  %v617 = fmul <4 x float> %v397, %s11
  %v618 = fsub <4 x float> %v616, %v617
  %v619 = fmul <4 x float> %qperpy, %s01
  %v620 = fadd <4 x float> %v421, %v619
  %v621 = fsub <4 x float> %v620, %v425
  %v622 = fmul <4 x float> %qperpy, %s11
  %v623 = fsub <4 x float> %v621, %v622
  %v624 = fmul <4 x float> %q0z, %v623
  %v625 = fadd <4 x float> %v618, %v624
  %v626 = fmul <4 x float> %v391, %s12
  %v627 = fadd <4 x float> %v625, %v626
  %v628 = fmul <4 x float> %qperpz, %s01
  %v629 = fmul <4 x float> %v149, %s02
  %v630 = fsub <4 x float> %v628, %v629
  %v631 = fadd <4 x float> %v630, %v413
  %v632 = fmul <4 x float> %qperpz, %s11
  %v633 = fsub <4 x float> %v631, %v632
  %v634 = fmul <4 x float> %v149, %s12
  %v635 = fadd <4 x float> %v633, %v634
  %v636 = fmul <4 x float> %q0y, %v635
  %v637 = fadd <4 x float> %v627, %v636
  %v638 = fmul <4 x float> %v103, %v637
  %v639 = fmul <4 x float> %v638, %theta
  %term2_3 = getelementptr <4 x float>, ptr %output, i32 12
  store <4 x float> %v639, ptr %term2_3, align 16

  ; Z derivative, term 4
  %v640 = fsub <4 x float> %v601, %v603
  %v641 = fsub <4 x float> %v640, %v605
  %v642 = fsub <4 x float> %v641, %v607
  %v643 = fadd <4 x float> %v642, %v609
  %v644 = fsub <4 x float> %v643, %v611
  %v645 = fadd <4 x float> %v644, %v613
  %v646 = fadd <4 x float> %v645, %v615
  %v647 = fadd <4 x float> %v646, %v617
  %v648 = fsub <4 x float> %v647, %v626
  %v649 = fmul <4 x float> %v208, %s00
  %v650 = fmul <4 x float> %v649, %theta
  %v651 = fsub <4 x float> %v648, %v650
  %v652 = fmul <4 x float> %v212, %s00
  %v653 = fmul <4 x float> %v652, %theta
  %v654 = fadd <4 x float> %v651, %v653
  %v655 = fmul <4 x float> %v453, %s01
  %v656 = fmul <4 x float> %v655, %theta
  %v657 = fsub <4 x float> %v654, %v656
  %v658 = fmul <4 x float> %v457, %s01
  %v659 = fmul <4 x float> %v658, %theta
  %v660 = fadd <4 x float> %v657, %v659
  %v661 = fmul <4 x float> %v461, %s01
  %v662 = fmul <4 x float> %v661, %theta
  %v663 = fadd <4 x float> %v660, %v662
  %v664 = fmul <4 x float> %v439, %s02
  %v665 = fmul <4 x float> %v664, %theta
  %v666 = fadd <4 x float> %v663, %v665
  %v667 = fmul <4 x float> %v181, %s02
  %v668 = fmul <4 x float> %v667, %theta
  %v669 = fadd <4 x float> %v666, %v668
  %v670 = fmul <4 x float> %v446, %s02
  %v671 = fmul <4 x float> %v670, %theta
  %v672 = fsub <4 x float> %v669, %v671
  %v673 = fmul <4 x float> %v190, %s02
  %v674 = fmul <4 x float> %v673, %theta
  %v675 = fsub <4 x float> %v672, %v674
  %v676 = fsub <4 x float> %v422, %v619
  %v677 = fadd <4 x float> %v676, %v425
  %v678 = fadd <4 x float> %v677, %v622
  %v679 = fsub <4 x float> %v678, %v466
  %v680 = fmul <4 x float> %q0z, %v679
  %v681 = fadd <4 x float> %v675, %v680
  %v682 = fneg <4 x float> %v628
  %v683 = fadd <4 x float> %v682, %v629
  %v684 = fmul <4 x float> %qperpw, %v67
  %v685 = fadd <4 x float> %v683, %v684
  %v686 = fadd <4 x float> %v685, %v632
  %v687 = fsub <4 x float> %v686, %v634
  %v688 = fadd <4 x float> %v687, %v471
  %v689 = fmul <4 x float> %v185, %s01
  %v690 = fmul <4 x float> %v689, %theta
  %v691 = fsub <4 x float> %v688, %v690
  %v692 = fmul <4 x float> %q0y, %v691
  %v693 = fadd <4 x float> %v681, %v692
  %term2_4 = getelementptr <4 x float>, ptr %output, i32 13
  store <4 x float> %v693, ptr %term2_4, align 16

  ; Z derivative, term 5
  %v694 = fadd <4 x float> %v491, %v492
  %v695 = fsub <4 x float> %v694, %v494
  %v696 = fsub <4 x float> %v695, %v496
  %v697 = fsub <4 x float> %v696, %v499
  %v698 = fadd <4 x float> %v697, %v501
  %v699 = fadd <4 x float> %v698, %v503
  %v700 = fmul <4 x float> %v509, %v67
  %v701 = fadd <4 x float> %v699, %v700
  %v702 = fsub <4 x float> %v701, %v505
  %v703 = fadd <4 x float> %v702, %v507
  %v704 = fadd <4 x float> %v313, %v256
  %v705 = fmul <4 x float> %q0w, %v704
  %v706 = fadd <4 x float> %v703, %v705
  %v707 = fsub <4 x float> %v706, %v512
  %v708 = fadd <4 x float> %v707, %v514
  %v709 = fadd <4 x float> %v708, %v516
  %v710 = fadd <4 x float> %v709, %v525
  %v711 = fsub <4 x float> %v710, %v527
  %v712 = fsub <4 x float> %v711, %v529
  %v713 = fmul <4 x float> %v303, %v100
  %v714 = fadd <4 x float> %v712, %v713
  %v715 = fmul <4 x float> splat (float 2.0), %v714
  %v716 = fmul <4 x float> %v715, %theta
  %term2_5 = getelementptr <4 x float>, ptr %output, i32 14
  store <4 x float> %v716, ptr %term2_5, align 16
  ret void
}

define internal %struct.MotionRange @range(float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %a = insertvalue %struct.MotionRange poison, float %lo, 0
  %b = insertvalue %struct.MotionRange %a, float %hi, 1
  ret %struct.MotionRange %b
}

define internal %struct.MotionRange @range_add(%struct.MotionRange %x, %struct.MotionRange %y) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractvalue %struct.MotionRange %x, 0
  %x1 = extractvalue %struct.MotionRange %x, 1
  %y0 = extractvalue %struct.MotionRange %y, 0
  %y1 = extractvalue %struct.MotionRange %y, 1
  %a = fadd float %x0, %y0
  %b = fadd float %x1, %y1
  %lo = call float @lml_next_float_down(float %a)
  %hi = call float @lml_next_float_up(float %b)
  %result = call %struct.MotionRange @range(float %lo, float %hi)
  ret %struct.MotionRange %result
}

define internal %struct.MotionRange @range_mul(%struct.MotionRange %x, %struct.MotionRange %y) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractvalue %struct.MotionRange %x, 0
  %x1 = extractvalue %struct.MotionRange %x, 1
  %y0 = extractvalue %struct.MotionRange %y, 0
  %y1 = extractvalue %struct.MotionRange %y, 1
  %a = fmul float %x0, %y0
  %b = fmul float %x1, %y0
  %c = fmul float %x0, %y1
  %d = fmul float %x1, %y1
  %l0 = call float @llvm.minnum.f32(float %a, float %b)
  %l1 = call float @llvm.minnum.f32(float %c, float %d)
  %h0 = call float @llvm.maxnum.f32(float %a, float %b)
  %h1 = call float @llvm.maxnum.f32(float %c, float %d)
  %low = call float @llvm.minnum.f32(float %l0, float %l1)
  %high = call float @llvm.maxnum.f32(float %h0, float %h1)
  %lo = call float @lml_next_float_down(float %low)
  %hi = call float @lml_next_float_up(float %high)
  %result = call %struct.MotionRange @range(float %lo, float %hi)
  ret %struct.MotionRange %result
}

define internal %struct.MotionRange @range_trig(%struct.MotionRange %interval, i1 %sine) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.MotionRange %interval, 0
  %y = extractvalue %struct.MotionRange %interval, 1
  %first = call float @llvm.maxnum.f32(float 0.0, float %x)
  br i1 %sine, label %sin, label %cos
sin:
  %sa = call float @pbrt_cpu_sinf(float %first)
  %sb = call float @pbrt_cpu_sinf(float %y)
  br label %check
cos:
  %ca = call float @pbrt_cpu_cosf(float %first)
  %cb = call float @pbrt_cpu_cosf(float %y)
  br label %check
check:
  %a = phi float [ %sa, %sin ], [ %ca, %cos ]
  %b = phi float [ %sb, %sin ], [ %cb, %cos ]
  %low = call float @llvm.minnum.f32(float %a, float %b)
  %high = call float @llvm.maxnum.f32(float %a, float %b)
  %out_lo = call float @lml_next_float_down(float %low)
  %out_hi = call float @lml_next_float_up(float %high)
  %lo0 = call float @llvm.maxnum.f32(float -1.0, float %out_lo)
  %hi0 = call float @llvm.minnum.f32(float 1.0, float %out_hi)
  %pi_three_halves = fmul float f0x40490FDB, 1.5
  %bottom = select i1 %sine, float %pi_three_halves, float f0x40490FDB
  %l0 = fcmp ole float %x, %bottom
  %l1 = fcmp ole float %bottom, %y
  %h0 = fcmp ole float %x, f0x3FC90FDB
  %h1 = fcmp ole float f0x3FC90FDB, %y
  %min_hit = and i1 %l0, %l1
  %h2 = and i1 %h0, %h1
  %max_hit = and i1 %sine, %h2
  %lo = select i1 %min_hit, float -1.0, float %lo0
  %hi = select i1 %max_hit, float 1.0, float %hi0
  %result = call %struct.MotionRange @range(float %lo, float %hi)
  ret %struct.MotionRange %result
}

; For a given corner and axis, the derivative is
; a + (b + c*t) cos(2 theta t) + (d + e*t) sin(2 theta t).
; Isolate zeros with outward-rounded intervals before Newton refinement.
define internal i32 @motion_roots(float %a, float %b, float %c, float %d, float %e, float %theta, float %lo, float %hi, i32 %depth, ptr %out, i32 %count) nounwind {
entry:
  %full = icmp sge i32 %count, 8
  br i1 %full, label %skip, label %rate
rate:
  %t = call %struct.MotionRange @range(float %lo, float %hi)
  %omega = fmul float 2.0, %theta
  %w = call %struct.MotionRange @range(float %omega, float %omega)
  %angle = call %struct.MotionRange @range_mul(%struct.MotionRange %w, %struct.MotionRange %t)
  %cos = call %struct.MotionRange @range_trig(%struct.MotionRange %angle, i1 false)
  %sin = call %struct.MotionRange @range_trig(%struct.MotionRange %angle, i1 true)
  %ra = call %struct.MotionRange @range(float %a, float %a)
  %rb = call %struct.MotionRange @range(float %b, float %b)
  %rc = call %struct.MotionRange @range(float %c, float %c)
  %rd = call %struct.MotionRange @range(float %d, float %d)
  %re = call %struct.MotionRange @range(float %e, float %e)
  %rct = call %struct.MotionRange @range_mul(%struct.MotionRange %rc, %struct.MotionRange %t)
  %ret = call %struct.MotionRange @range_mul(%struct.MotionRange %re, %struct.MotionRange %t)
  %rbc = call %struct.MotionRange @range_add(%struct.MotionRange %rb, %struct.MotionRange %rct)
  %rde = call %struct.MotionRange @range_add(%struct.MotionRange %rd, %struct.MotionRange %ret)
  %cos_term = call %struct.MotionRange @range_mul(%struct.MotionRange %rbc, %struct.MotionRange %cos)
  %sin_term = call %struct.MotionRange @range_mul(%struct.MotionRange %rde, %struct.MotionRange %sin)
  %first = call %struct.MotionRange @range_add(%struct.MotionRange %ra, %struct.MotionRange %cos_term)
  %total = call %struct.MotionRange @range_add(%struct.MotionRange %first, %struct.MotionRange %sin_term)
  %low = extractvalue %struct.MotionRange %total, 0
  %high = extractvalue %struct.MotionRange %total, 1
  %positive = fcmp ogt float %low, 0.0
  %negative = fcmp olt float %high, 0.0
  %fixed = fcmp oeq float %low, %high
  %outside = or i1 %positive, %negative
  %exclude = or i1 %outside, %fixed
  br i1 %exclude, label %skip, label %found
found:
  %sum = fadd float %lo, %hi
  %mid = fmul float %sum, 0.5
  %span = fsub float %high, %low
  %span64 = fpext float %span to double
  %large = fcmp ogt double %span64, 0.001
  %more = icmp sgt i32 %depth, 0
  %split = and i1 %more, %large
  br i1 %split, label %refine, label %newton
refine:
  %next = sub i32 %depth, 1
  %left = call i32 @motion_roots(float %a, float %b, float %c, float %d, float %e, float %theta, float %lo, float %mid, i32 %next, ptr %out, i32 %count)
  %right = tail call i32 @motion_roots(float %a, float %b, float %c, float %d, float %e, float %theta, float %mid, float %hi, i32 %next, ptr %out, i32 %left)
  ret i32 %right
newton:
  %i = phi i32 [ 0, %found ], [ %i1, %update ]
  %u = phi float [ %mid, %found ], [ %u1, %update ]
  %arg = fmul float %omega, %u
  %ct = call float @pbrt_cpu_cosf(float %arg)
  %st = call float @pbrt_cpu_sinf(float %arg)
  %cu = fmul float %c, %u
  %eu = fmul float %e, %u
  %bc = fadd float %b, %cu
  %de = fadd float %d, %eu
  %c0 = fmul float %bc, %ct
  %s0 = fmul float %de, %st
  %v0 = fadd float %a, %c0
  %value = fadd float %v0, %s0
  %de2 = fmul float 2.0, %de
  %bc2 = fmul float 2.0, %bc
  %det = fmul float %de2, %theta
  %bct = fmul float %bc2, %theta
  %cc = fadd float %c, %det
  %ss = fsub float %e, %bct
  %cv = fmul float %cc, %ct
  %sv = fmul float %ss, %st
  %slope = fadd float %cv, %sv
  %root = fcmp oeq float %value, 0.0
  %flat = fcmp oeq float %slope, 0.0
  %done = or i1 %root, %flat
  br i1 %done, label %check, label %update
update:
  %step = fdiv float %value, %slope
  %u1 = fsub float %u, %step
  %i1 = add i32 %i, 1
  %last = icmp eq i32 %i1, 4
  br i1 %last, label %check, label %newton
check:
  %tn = phi float [ %u, %newton ], [ %u1, %update ]
  %lower = fsub float %lo, f0x3A83126F
  %upper = fadd float %hi, f0x3A83126F
  %above = fcmp oge float %tn, %lower
  %below = fcmp olt float %tn, %upper
  %inside = and i1 %above, %below
  br i1 %inside, label %store, label %skip
store:
  %slot = getelementptr float, ptr %out, i32 %count
  store float %tn, ptr %slot, align 4
  %count1 = add i32 %count, 1
  ret i32 %count1
skip:
  ret i32 %count
}

define internal float @corner_term(ptr %base, i32 %term, <4 x float> %p, float %offset) nounwind memory(argmem: read) alwaysinline {
entry:
  %slot = getelementptr <4 x float>, ptr %base, i32 %term
  %coeff = load <4 x float>, ptr %slot, align 16
  %product = fmul <4 x float> %p, %coeff
  %x = extractelement <4 x float> %product, i32 0
  %y = extractelement <4 x float> %product, i32 1
  %z = extractelement <4 x float> %product, i32 2
  %a = fadd float %offset, %x
  %b = fadd float %a, %y
  %c = fadd float %b, %z
  ret float %c
}

; Endpoint bounds suffice for translation and fixed rotation. Rotating
; boxes can reach interior extrema along any of the eight corner paths.
define dso_local %struct.Bounds3f @pbrt_rotation_bounds(ptr %anim, %struct.Bounds3f %box, %struct.Bounds3f %endpoints) nounwind {
entry:
  %terms = alloca [15 x <4 x float>], align 32
  %roots = alloca [8 x float], align 8
  %scratch = alloca %struct.Transform, align 32
  %sinc_p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 9
  %sinc = load float, ptr %sinc_p, align 4
  %fixed = fcmp oeq float %sinc, 0.0
  br i1 %fixed, label %linear, label %check
check:
  %q0_p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 4
  %q1_p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 5
  %q0 = load <4 x float>, ptr %q0_p, align 16
  %q1 = load <4 x float>, ptr %q1_p, align 16
  %dot = call float @dot4(<4 x float> %q0, <4 x float> %q1)
  %rotates = fcmp olt float %dot, f0x3F7FDF3B
  br i1 %rotates, label %setup, label %linear
linear:
  ret %struct.Bounds3f %endpoints
setup:
  %cosine = call float @llvm.maxnum.f32(float -1.0, float %dot)
  %theta = call float @pbrt_cpu_acosf(float %cosine)
  %dot_v = call <4 x float> @broadcast(float %dot)
  %along = fmul <4 x float> %q0, %dot_v
  %perp = fsub <4 x float> %q1, %along
  %length2 = call float @dot4(<4 x float> %perp, <4 x float> %perp)
  %length = call float @llvm.sqrt.f32(float %length2)
  %len_v = call <4 x float> @broadcast(float %length)
  %unit = fdiv <4 x float> %perp, %len_v
  call void @motion_terms(ptr %anim, <4 x float> %q0, <4 x float> %unit, float %theta, ptr %terms)
  %finish = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 1
  %t0p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 6
  %t1p = getelementptr %struct.AnimatedTransform, ptr %anim, i64 0, i32 7
  %t0 = load float, ptr %t0p, align 4
  %t1 = load float, ptr %t1p, align 4
  %x0 = extractvalue %struct.Bounds3f %box, 0, 0
  %y0 = extractvalue %struct.Bounds3f %box, 0, 1
  %z0 = extractvalue %struct.Bounds3f %box, 0, 2
  %x1 = extractvalue %struct.Bounds3f %box, 1, 0
  %y1 = extractvalue %struct.Bounds3f %box, 1, 1
  %z1 = extractvalue %struct.Bounds3f %box, 1, 2
  br label %axes
axes:
  %axis = phi i32 [ 0, %setup ], [ %axis1, %next_axis ]
  %axis_bounds = phi %struct.Bounds3f [ %endpoints, %setup ], [ %expanded, %next_axis ]
  %offset = mul i32 %axis, 5
  %base = getelementptr <4 x float>, ptr %terms, i32 %offset
  %start_t = call float @element(ptr %anim, i32 %axis, i32 3)
  %end_t = call float @element(ptr %finish, i32 %axis, i32 3)
  %delta = fsub float %end_t, %start_t
  br label %corners
corners:
  %corner = phi i32 [ 0, %axes ], [ %corner1, %next_corner ]
  %bounds = phi %struct.Bounds3f [ %axis_bounds, %axes ], [ %expanded, %next_corner ]
  %ix = and i32 %corner, 1
  %iy = and i32 %corner, 2
  %iz = and i32 %corner, 4
  %lx = icmp eq i32 %ix, 0
  %ly = icmp eq i32 %iy, 0
  %lz = icmp eq i32 %iz, 0
  %x = select i1 %lx, float %x0, float %x1
  %y = select i1 %ly, float %y0, float %y1
  %z = select i1 %lz, float %z0, float %z1
  %p0 = insertvalue %struct.Vec3f poison, float %x, 0
  %p1 = insertvalue %struct.Vec3f %p0, float %y, 1
  %p = insertvalue %struct.Vec3f %p1, float %z, 2
  %v0 = insertelement <4 x float> zeroinitializer, float %x, i32 0
  %v1 = insertelement <4 x float> %v0, float %y, i32 1
  %v = insertelement <4 x float> %v1, float %z, i32 2
  %a = call float @corner_term(ptr %base, i32 0, <4 x float> %v, float %delta)
  %b = call float @corner_term(ptr %base, i32 1, <4 x float> %v, float 0.0)
  %c = call float @corner_term(ptr %base, i32 2, <4 x float> %v, float 0.0)
  %d = call float @corner_term(ptr %base, i32 3, <4 x float> %v, float 0.0)
  %e = call float @corner_term(ptr %base, i32 4, <4 x float> %v, float 0.0)
  %count = call i32 @motion_roots(float %a, float %b, float %c, float %d, float %e, float %theta, float 0.0, float 1.0, i32 8, ptr %roots, i32 0)
  br label %candidates
candidates:
  %index = phi i32 [ 0, %corners ], [ %next, %expand ]
  %expanded = phi %struct.Bounds3f [ %bounds, %corners ], [ %updated, %expand ]
  %more = icmp slt i32 %index, %count
  br i1 %more, label %expand, label %next_corner
expand:
  %slot = getelementptr float, ptr %roots, i32 %index
  %u = load float, ptr %slot, align 4
  %m = fsub float 1.0, %u
  %l = fmul float %m, %t0
  %r = fmul float %u, %t1
  %time = fadd float %l, %r
  call void @interpolate(ptr %anim, float %time, ptr %scratch)
  %q = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %scratch, %struct.Vec3f %p)
  %updated = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %expanded, %struct.Vec3f %q)
  %next = add i32 %index, 1
  br label %candidates
next_corner:
  %corner1 = add i32 %corner, 1
  %last_corner = icmp eq i32 %corner1, 8
  br i1 %last_corner, label %next_axis, label %corners
next_axis:
  %axis1 = add i32 %axis, 1
  %last_axis = icmp eq i32 %axis1, 3
  br i1 %last_axis, label %done, label %axes
done:
  ret %struct.Bounds3f %expanded
}
