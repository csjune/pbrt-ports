; Animated camera transforms. Both endpoints survive unchanged for exact
; shutter clamping. Polar decomposition and angle setup run once per camera.
%struct.Vec3f = type { float, float, float }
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
