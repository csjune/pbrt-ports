; Image portal: project the environment once into a rectilinear angular map.
; Texels carry RGB and the Jacobian-weighted sampling density. Field 12 of
; the light owns one allocation: Portal, n*n texels, padded (n+1)^2 SAT.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.Portal = type { i32, %struct.Frame, ptr, ptr }
%struct.PortalSample = type { %struct.Vec3f, float, %struct.Vec3f }
%struct.PortalMap = type { %struct.Vec2f, float }
%struct.PortalDir = type { %struct.Vec3f, float }
%struct.PortalDraw = type { %struct.Vec2f, %struct.PortalDir }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }

declare ptr @lml_alloc_zero(i64)
declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32) memory(read)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare float @pbrt_gamma(i32) nounwind memory(none)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @pbrt_cpu_tanf(float) memory(none)
declare float @pbrt_cpu_atan2f(float, float) memory(none)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.floor.f32(float)
declare i32 @llvm.smin.i32(i32, i32)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f) memory(read)
declare %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f) memory(none)

define internal float @jacobian(%struct.Vec3f %w) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %w, 0
  %y = extractvalue %struct.Vec3f %w, 1
  %z = extractvalue %struct.Vec3f %w, 2
  ; For a unit vector (1-x*x)(1-y*y) = z*z + (x*y)^2.
  ; Preserve the grazing term even when x or y rounds to one.
  %xy = fmul float %x, %y
  %xy2 = fmul float %xy, %xy
  %offset = fdiv float %xy2, %z
  %sum = fadd float %z, %offset
  %pi2 = fmul float f0x40490FDB, f0x40490FDB
  %j = fmul float %pi2, %sum
  ret float %j
}

define internal float @angle(float %u) nounwind memory(none) {
entry:
  ; Match RenderFromImage's separately rounded product and subtraction.
  ; Layered reflection hashes the resulting direction, including low bits.
  %scaled = fmul float %u, f0x40490FDB
  %b = fsub float %scaled, f0x3FC90FDB
  ; Rounded pi/2 can fall on the wrong side of the tangent pole.
  %limit = call float @lml_next_float_down(float f0x3FC90FDB)
  %negative = fneg float %limit
  %low = call float @llvm.maxnum.f32(float %b, float %negative)
  %open = call float @llvm.minnum.f32(float %low, float %limit)
  %t = call float @pbrt_cpu_tanf(float %open)
  ret float %t
}

define internal %struct.PortalDir @direction(%struct.Frame %fr, float %u, float %v) nounwind memory(none) {
entry:
  %x = call float @angle(float %u)
  %y = call float @angle(float %v)
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %xy = fadd float %xx, %yy
  %sq = fadd float %xy, 1.0
  %len = call float @llvm.sqrt.f32(float %sq)
  %nx = fdiv float %x, %len
  %ny = fdiv float %y, %len
  %nz = fdiv float 1.0, %len
  %a = insertvalue %struct.Vec3f poison, float %nx, 0
  %b = insertvalue %struct.Vec3f %a, float %ny, 1
  %w = insertvalue %struct.Vec3f %b, float %nz, 2
  %j = call float @jacobian(%struct.Vec3f %w)
  %r = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %w)
  %d0 = insertvalue %struct.PortalDir poison, %struct.Vec3f %r, 0
  %d = insertvalue %struct.PortalDir %d0, float %j, 1
  ret %struct.PortalDir %d
}

define internal float @axis(float %x, float %z) nounwind memory(none) {
entry:
  %a = call float @pbrt_cpu_atan2f(float %x, float %z)
  %b = fadd float %a, f0x3FC90FDB
  %s = fdiv float %b, f0x40490FDB
  %lo = call float @llvm.maxnum.f32(float %s, float 0.0)
  %u = call float @llvm.minnum.f32(float %lo, float 1.0)
  ret float %u
}

define internal %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %d) nounwind memory(none) {
entry:
  %w = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %d)
  %z = extractvalue %struct.Vec3f %w, 2
  %front = fcmp ogt float %z, 0.0
  br i1 %front, label %go, label %back
back:
  ret %struct.PortalMap zeroinitializer
go:
  %x = extractvalue %struct.Vec3f %w, 0
  %y = extractvalue %struct.Vec3f %w, 1
  %u = call float @axis(float %x, float %z)
  %v = call float @axis(float %y, float %z)
  %j = call float @jacobian(%struct.Vec3f %w)
  %a = insertvalue %struct.PortalMap poison, float %u, 0, 0
  %b = insertvalue %struct.PortalMap %a, float %v, 0, 1
  %c = insertvalue %struct.PortalMap %b, float %j, 1
  ret %struct.PortalMap %c
}

; v4 RemapPixelCoords mirrors -1 to 1, not 0, on the negative edges.
; Bilerp only visits [-1, n] and the source image is square.
define internal float @portal_tap(ptr %img, i32 %x, i32 %y, i32 %ch) nounwind memory(read) {
entry:
  %n = load i32, ptr %img, align 4
  %m = sub i32 %n, 1
  %xl = icmp slt i32 %x, 0
  %xh = icmp sge i32 %x, %n
  %xo = or i1 %xl, %xh
  %xb = select i1 %xl, i32 1, i32 %x
  %xa = select i1 %xh, i32 %m, i32 %xb
  %yf = sub i32 %m, %y
  %ya = select i1 %xo, i32 %yf, i32 %y
  %yl = icmp slt i32 %ya, 0
  %yh = icmp sge i32 %ya, %n
  %yo = or i1 %yl, %yh
  %yb = select i1 %yl, i32 1, i32 %ya
  %yr = select i1 %yh, i32 %m, i32 %yb
  %xf = sub i32 %m, %xa
  %xr = select i1 %yo, i32 %xf, i32 %xa
  ; Clamp also covers 1 x 1 maps.
  %v = call float @pbrt_image_get_channel(ptr %img, i32 %xr, i32 %yr, i32 %ch, i32 1)
  ret float %v
}

; Image::BilerpChannel at texel centers with octahedral seam wrapping.
define internal float @bilerp(ptr %img, i32 %ch, float %x, float %y) nounwind memory(read) {
entry:
  %xf = call float @llvm.floor.f32(float %x)
  %yf = call float @llvm.floor.f32(float %y)
  %ix = fptosi float %xf to i32
  %iy = fptosi float %yf to i32
  %jx = add i32 %ix, 1
  %jy = add i32 %iy, 1
  %dx = fsub float %x, %xf
  %dy = fsub float %y, %yf
  %ax = fsub float 1.0, %dx
  %ay = fsub float 1.0, %dy
  %a = call float @portal_tap(ptr %img, i32 %ix, i32 %iy, i32 %ch)
  %b = call float @portal_tap(ptr %img, i32 %jx, i32 %iy, i32 %ch)
  %c = call float @portal_tap(ptr %img, i32 %ix, i32 %jy, i32 %ch)
  %d = call float @portal_tap(ptr %img, i32 %jx, i32 %jy, i32 %ch)
  %aa = fmul float %ax, %ay
  %ba = fmul float %dx, %ay
  %ab = fmul float %ax, %dy
  %bb = fmul float %dx, %dy
  %p = fmul float %aa, %a
  %q = fmul float %ba, %b
  %r = fmul float %ab, %c
  %s = fmul float %bb, %d
  %pq = fadd float %p, %q
  %pqr = fadd float %pq, %r
  %value = fadd float %pqr, %s
  ret float %value
}

define internal <4 x float> @resample(ptr %image, ptr %inv, %struct.Frame %fr, float %n, i64 %x, i64 %y) nounwind memory(read) {
entry:
  %xf = uitofp i64 %x to float
  %yf = uitofp i64 %y to float
  %cx = fadd float %xf, 0.5
  %cy = fadd float %yf, 0.5
  %u = fdiv float %cx, %n
  %v = fdiv float %cy, %n
  %rd = call %struct.PortalDir @direction(%struct.Frame %fr, float %u, float %v)
  %w = extractvalue %struct.PortalDir %rd, 0
  %j = extractvalue %struct.PortalDir %rd, 1
  %local = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inv, %struct.Vec3f %w)
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %local)
  %uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %unit)
  %eu = extractvalue %struct.Vec2f %uv, 0
  %ev = extractvalue %struct.Vec2f %uv, 1
  %sx = fmul float %eu, %n
  %sy = fmul float %ev, %n
  %px = fsub float %sx, 0.5
  %py = fsub float %sy, 0.5
  %r = call float @bilerp(ptr %image, i32 0, float %px, float %py)
  %g = call float @bilerp(ptr %image, i32 1, float %px, float %py)
  %b = call float @bilerp(ptr %image, i32 2, float %px, float %py)
  %rg = fadd float %r, %g
  %sum = fadd float %rg, %b
  %avg = fdiv float %sum, 3.0
  %wt = fmul float %avg, %j
  %weight = call float @llvm.maxnum.f32(float %wt, float 0.0)
  %p = insertelement <4 x float> poison, float %r, i32 0
  %q = insertelement <4 x float> %p, float %g, i32 1
  %s = insertelement <4 x float> %q, float %b, i32 2
  %t = insertelement <4 x float> %s, float %weight, i32 3
  ret <4 x float> %t
}

; Immutable after preprocessing. A zero border represents an empty prefix.
define dso_local ptr @pbrt_portal_init(ptr %points, ptr %image, ptr %inv) nounwind {
entry:
  %noimg = icmp eq ptr %image, null
  %nopts = icmp eq ptr %points, null
  %missing = or i1 %noimg, %nopts
  br i1 %missing, label %fail, label %validate
validate:
  %n = load i32, ptr %image, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %image, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %square = icmp eq i32 %n, %h
  %nz = icmp sgt i32 %n, 0
  %dim = and i1 %square, %nz
  %p1 = getelementptr %struct.Vec3f, ptr %points, i64 1
  %p3 = getelementptr %struct.Vec3f, ptr %points, i64 3
  %a = load %struct.Vec3f, ptr %points, align 4
  %b = load %struct.Vec3f, ptr %p1, align 4
  %d = load %struct.Vec3f, ptr %p3, align 4
  %ab = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b, %struct.Vec3f %a)
  %ad = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %d, %struct.Vec3f %a)
  %vx = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ad)
  %vy = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ab)
  %vz = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %vx, %struct.Vec3f %vy)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %vz)
  %valid = fcmp ogt float %len, f0x3F7FBE77
  %ok = and i1 %dim, %valid
  br i1 %ok, label %size, label %fail
size:
  %n64 = zext i32 %n to i64
  %n2 = mul i64 %n64, %n64
  %fits = icmp ult i64 %n2, 384307167000000000
  br i1 %fits, label %alloc, label %fail
alloc:
  %stride = add i64 %n64, 1
  %count = mul i64 %stride, %stride
  %head = getelementptr %struct.Portal, ptr null, i64 1
  %end = getelementptr <4 x float>, ptr %head, i64 %n2
  %total = getelementptr double, ptr %end, i64 %count
  %bytes = ptrtoint ptr %total to i64
  %ctx = call ptr @lml_alloc_zero(i64 %bytes)
  %oom = icmp eq ptr %ctx, null
  br i1 %oom, label %fail, label %init
fail:
  ret ptr null
init:
  %f0 = insertvalue %struct.Frame poison, %struct.Vec3f %vx, 0
  %f1 = insertvalue %struct.Frame %f0, %struct.Vec3f %vy, 1
  %frame = insertvalue %struct.Frame %f1, %struct.Vec3f %vz, 2
  %rgb = getelementptr %struct.Portal, ptr %ctx, i64 1
  %sat = getelementptr <4 x float>, ptr %rgb, i64 %n2
  %r0 = insertvalue %struct.Portal poison, i32 %n, 0
  %r1 = insertvalue %struct.Portal %r0, %struct.Frame %frame, 1
  %r2 = insertvalue %struct.Portal %r1, ptr %rgb, 2
  %rec = insertvalue %struct.Portal %r2, ptr %sat, 3
  store %struct.Portal %rec, ptr %ctx, align 8
  %nf = sitofp i32 %n to float
  br label %rows
rows:
  %y = phi i64 [ 0, %init ], [ %yn, %next ]
  %base = mul i64 %y, %n64
  %row = mul i64 %y, %stride
  br label %cols
cols:
  %x = phi i64 [ 0, %rows ], [ %xn, %cols ]
  %v = call <4 x float> @resample(ptr %image, ptr %inv, %struct.Frame %frame, float %nf, i64 %x, i64 %y)
  %wi = extractelement <4 x float> %v, i32 3
  %weight = fpext float %wi to double
  %idx = add i64 %base, %x
  %pix = getelementptr <4 x float>, ptr %rgb, i64 %idx
  store <4 x float> %v, ptr %pix, align 4
  %k = add i64 %row, %x
  %p00 = getelementptr double, ptr %sat, i64 %k
  %p10 = getelementptr double, ptr %p00, i64 1
  %p01 = getelementptr double, ptr %p00, i64 %stride
  %p11 = getelementptr double, ptr %p01, i64 1
  %above = load double, ptr %p10, align 8
  %left = load double, ptr %p01, align 8
  %corner = load double, ptr %p00, align 8
  %s0 = fadd double %weight, %left
  %s1 = fadd double %s0, %above
  %sum = fsub double %s1, %corner
  store double %sum, ptr %p11, align 8
  %xn = add i64 %x, 1
  %more = icmp ult i64 %xn, %n64
  br i1 %more, label %cols, label %next
next:
  %yn = add i64 %y, 1
  %more_y = icmp ult i64 %yn, %n64
  br i1 %more_y, label %rows, label %done
done:
  ret ptr %ctx
}

; PortalImageInfiniteLight::Phi integrates the *rectified* map, not the
; source environment. Its measure is aperture area / duv_dw at each center.
declare <4 x float> @pbrt_image_illuminant(ptr captures(none), %struct.Vec3f, <4 x float>) nounwind memory(read)

define dso_local <4 x float> @pbrt_portal_phi(ptr captures(none) %data, ptr captures(none) %points, ptr captures(none) %image, float %scale, <4 x float> %lambda) nounwind memory(read) {
entry:
  %missing = icmp eq ptr %data, null
  br i1 %missing, label %black, label %start
black:
  ret <4 x float> zeroinitializer
start:
  %portal = load %struct.Portal, ptr %data, align 8
  %n = extractvalue %struct.Portal %portal, 0
  %fr = extractvalue %struct.Portal %portal, 1
  %rgb = extractvalue %struct.Portal %portal, 2
  %nf = uitofp i32 %n to float
  %n64 = zext i32 %n to i64
  %count = mul nuw i64 %n64, %n64
  br label %pixel
pixel:
  %i = phi i64 [ 0, %start ], [ %next, %add ]
  %sum = phi <4 x float> [ zeroinitializer, %start ], [ %sum1, %add ]
  %x = urem i64 %i, %n64
  %y = udiv i64 %i, %n64
  %xf = uitofp i64 %x to float
  %yf = uitofp i64 %y to float
  %xc = fadd float %xf, 0.5
  %yc = fadd float %yf, 0.5
  %u = fdiv float %xc, %nf
  %v = fdiv float %yc, %nf
  %rd = call %struct.PortalDir @direction(%struct.Frame %fr, float %u, float %v)
  %j = extractvalue %struct.PortalDir %rd, 1
  %valid = fcmp ogt float %j, 0.0
  br i1 %valid, label %eval, label %add
eval:
  %address = getelementptr <4 x float>, ptr %rgb, i64 %i
  %texel = load <4 x float>, ptr %address, align 4
  %r0 = extractelement <4 x float> %texel, i32 0
  %g0 = extractelement <4 x float> %texel, i32 1
  %b0 = extractelement <4 x float> %texel, i32 2
  %r = call float @llvm.maxnum.f32(float %r0, float 0.0)
  %g = call float @llvm.maxnum.f32(float %g0, float 0.0)
  %b = call float @llvm.maxnum.f32(float %b0, float 0.0)
  %rr = insertvalue %struct.Vec3f poison, float %r, 0
  %rg = insertvalue %struct.Vec3f %rr, float %g, 1
  %color = insertvalue %struct.Vec3f %rg, float %b, 2
  %spec = call <4 x float> @pbrt_image_illuminant(ptr %image, %struct.Vec3f %color, <4 x float> %lambda)
  %j0 = insertelement <4 x float> poison, float %j, i32 0
  %j4 = shufflevector <4 x float> %j0, <4 x float> poison, <4 x i32> zeroinitializer
  %term = fdiv <4 x float> %spec, %j4
  %plus = fadd <4 x float> %sum, %term
  br label %add
add:
  %sum1 = phi <4 x float> [ %plus, %eval ], [ %sum, %pixel ]
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %pixel, label %finish
finish:
  %p1 = getelementptr %struct.Vec3f, ptr %points, i64 1
  %p3 = getelementptr %struct.Vec3f, ptr %points, i64 3
  %a = load %struct.Vec3f, ptr %points, align 4
  %b1 = load %struct.Vec3f, ptr %p1, align 4
  %d = load %struct.Vec3f, ptr %p3, align 4
  %ab = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %b1, %struct.Vec3f %a)
  %ad = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %d, %struct.Vec3f %a)
  %width = call float @pbrt_vec3_len(%struct.Vec3f %ab)
  %height = call float @pbrt_vec3_len(%struct.Vec3f %ad)
  %area = fmul float %width, %height
  %k = fmul float %scale, %area
  %k0 = insertelement <4 x float> poison, float %k, i32 0
  %k4 = shufflevector <4 x float> %k0, <4 x float> poison, <4 x i32> zeroinitializer
  %scaled = fmul <4 x float> %k4, %sum1
  %c = uitofp i64 %count to float
  %c0 = insertelement <4 x float> poison, float %c, i32 0
  %c4 = shufflevector <4 x float> %c0, <4 x float> poison, <4 x i32> zeroinitializer
  %phi = fdiv <4 x float> %scaled, %c4
  ret <4 x float> %phi
}

; The window may cover a fraction of a texel. Interpolate on the padded
; prefix grid in double so a thin sliver near the far edge is not lost.
define internal double @prefix(ptr %sat, i64 %n, double %x, double %y) nounwind memory(read) {
entry:
  %ix = fptoui double %x to i64
  %iy = fptoui double %y to i64
  %next_x = icmp ult i64 %ix, %n
  %next_y = icmp ult i64 %iy, %n
  %dx = zext i1 %next_x to i64
  %stride = add i64 %n, 1
  %dy = select i1 %next_y, i64 %stride, i64 0
  %row = mul i64 %iy, %stride
  %k = add i64 %row, %ix
  %p = getelementptr double, ptr %sat, i64 %k
  %q = getelementptr double, ptr %p, i64 %dx
  %r = getelementptr double, ptr %p, i64 %dy
  %s = getelementptr double, ptr %r, i64 %dx
  %a = load double, ptr %p, align 8
  %b = load double, ptr %q, align 8
  %c = load double, ptr %r, align 8
  %d = load double, ptr %s, align 8
  %xf = uitofp i64 %ix to double
  %yf = uitofp i64 %iy to double
  %fx = fsub double %x, %xf
  %fy = fsub double %y, %yf
  %lx = fsub double 1.0, %fx
  %ly = fsub double 1.0, %fy
  %w00 = fmul double %lx, %ly
  %w01 = fmul double %lx, %fy
  %w10 = fmul double %fx, %ly
  %w11 = fmul double %fx, %fy
  %v00 = fmul double %w00, %a
  %v01 = fmul double %w01, %c
  %v10 = fmul double %w10, %b
  %v11 = fmul double %w11, %d
  %left = fadd double %v00, %v01
  %sum = fadd double %left, %v10
  %value = fadd double %sum, %v11
  ret double %value
}

; Interpret an exact Float(k)/n as the grid boundary k. Neighboring values
; still cover their sub-texel slivers. Powers of two scale exactly.
define internal double @grid_coordinate(float %p, i64 %n) nounwind memory(none) {
entry:
  %pd = fpext float %p to double
  %nd = uitofp i64 %n to double
  %q = fmul double %pd, %nd
  %prev = sub i64 %n, 1
  %bits = and i64 %n, %prev
  %exact = icmp eq i64 %bits, 0
  br i1 %exact, label %done, label %check
check:
  %nearest = fadd double %q, 0.5
  %k = fptoui double %nearest to i64
  %kf = uitofp i64 %k to float
  %nf = uitofp i64 %n to float
  %boundary = fdiv float %kf, %nf
  %match = fcmp oeq float %p, %boundary
  %kd = uitofp i64 %k to double
  %value = select i1 %match, double %kd, double %q
  ret double %value
done:
  ret double %q
}

; Inclusive first and last cells and their fractional widths.
%struct.PortalSpan = type { i64, i64, double, double }

define internal float @boundary(i64 %i, i64 %n) nounwind memory(none) {
entry:
  %index = uitofp i64 %i to float
  %nf = uitofp i64 %n to float
  %edge = fdiv float %index, %nf
  ret float %edge
}

define internal i1 @thin(float %lo, float %hi, i64 %n, double %a, double %b) nounwind memory(none) {
entry:
  %width = fsub double %b, %a
  %wide = fcmp ogt double %width, 2.0
  br i1 %wide, label %full, label %test
full:
  ret i1 false
test:
  ; k is the first grid boundary at or above the clipped low end.
  %i = fptoui double %a to i64
  %edge = call float @boundary(i64 %i, i64 %n)
  %past = fcmp ogt float %lo, %edge
  %add = zext i1 %past to i64
  %k = add i64 %i, %add
  %last = icmp uge i64 %k, %n
  %j = add i64 %k, 1
  %end = call float @boundary(i64 %j, i64 %n)
  %before = fcmp olt float %hi, %end
  %partial = or i1 %last, %before
  ret i1 %partial
}

; A rounded k/n is the start of k and the end of k-1. Compare the
; original coordinate so that p*n rounding cannot change the overlap.
define internal i64 @span_cell(float %p, double %grid, i64 %n, i1 %upper) nounwind memory(none) {
entry:
  %index = fptoui double %grid to i64
  %inside = icmp ult i64 %index, %n
  %last = sub i64 %n, 1
  %i = select i1 %inside, i64 %index, i64 %last
  %prev = sub i64 %i, 1
  %next = add i64 %i, 1
  %start = call float @boundary(i64 %i, i64 %n)
  %end = call float @boundary(i64 %next, i64 %n)
  %le = fcmp ole float %p, %start
  %lt = fcmp olt float %p, %start
  %gt = fcmp ogt float %p, %end
  %ge = fcmp oge float %p, %end
  %under = select i1 %upper, i1 %le, i1 %lt
  %over = select i1 %upper, i1 %gt, i1 %ge
  %has_prev = icmp ugt i64 %i, 0
  %has_next = icmp ult i64 %i, %last
  %left = and i1 %has_prev, %under
  %right = and i1 %has_next, %over
  %hi = select i1 %right, i64 %next, i64 %i
  %cell = select i1 %left, i64 %prev, i64 %hi
  ret i64 %cell
}

define internal %struct.PortalSpan @cells(float %lo, float %hi, i64 %n, double %a, double %b) nounwind memory(none) {
entry:
  %i = call i64 @span_cell(float %lo, double %a, i64 %n, i1 false)
  %j = call i64 @span_cell(float %hi, double %b, i64 %n, i1 true)
  %i1 = add i64 %i, 1
  %j1 = add i64 %j, 1
  %left = call float @boundary(i64 %i, i64 %n)
  %right = call float @boundary(i64 %j1, i64 %n)
  %cut_left = fcmp ogt float %lo, %left
  %cut_right = fcmp olt float %hi, %right
  %nf = uitofp i64 %n to double
  %low = fpext float %lo to double
  %high = fpext float %hi to double
  %single = icmp eq i64 %i, %j
  br i1 %single, label %one, label %many
one:
  ; Distinct endpoints can have identical grid coordinates. Subtract
  ; before scaling and give completely covered cells exactly unit width.
  %cut = or i1 %cut_left, %cut_right
  %gap = fsub double %high, %low
  %length = fmul double %gap, %nf
  %width = select i1 %cut, double %length, double 1.0
  br label %done
many:
  %start = call float @boundary(i64 %i1, i64 %n)
  %end = call float @boundary(i64 %j, i64 %n)
  %sd = fpext float %start to double
  %ed = fpext float %end to double
  %w0 = fsub double %sd, %low
  %w1 = fsub double %high, %ed
  %l0 = fmul double %w0, %nf
  %l1 = fmul double %w1, %nf
  %left_width = select i1 %cut_left, double %l0, double 1.0
  %right_width = select i1 %cut_right, double %l1, double 1.0
  br label %done
done:
  %first = phi double [ %width, %one ], [ %left_width, %many ]
  %last = phi double [ 0.0, %one ], [ %right_width, %many ]
  %s0 = insertvalue %struct.PortalSpan poison, i64 %i, 0
  %s1 = insertvalue %struct.PortalSpan %s0, i64 %j, 1
  %s2 = insertvalue %struct.PortalSpan %s1, double %first, 2
  %s = insertvalue %struct.PortalSpan %s2, double %last, 3
  ret %struct.PortalSpan %s
}

define internal double @strip_prefix(ptr %sat, i64 %n, i64 %x0, i64 %x1, i64 %y) nounwind memory(read) {
entry:
  %stride = add i64 %n, 1
  %index = mul i64 %y, %stride
  %row = getelementptr double, ptr %sat, i64 %index
  %p0 = getelementptr double, ptr %row, i64 %x0
  %p1 = getelementptr double, ptr %row, i64 %x1
  %a = load double, ptr %p0, align 8
  %b = load double, ptr %p1, align 8
  %v = fsub double %b, %a
  ret double %v
}

define internal double @strip(ptr %sat, i64 %n, i64 %x0, i64 %x1, %struct.PortalSpan %y) nounwind memory(read) {
entry:
  %i = extractvalue %struct.PortalSpan %y, 0
  %j = extractvalue %struct.PortalSpan %y, 1
  %first = extractvalue %struct.PortalSpan %y, 2
  %last = extractvalue %struct.PortalSpan %y, 3
  %i1 = add i64 %i, 1
  %a = call double @strip_prefix(ptr %sat, i64 %n, i64 %x0, i64 %x1, i64 %i)
  %b = call double @strip_prefix(ptr %sat, i64 %n, i64 %x0, i64 %x1, i64 %i1)
  %delta = fsub double %b, %a
  %lo = fmul double %first, %delta
  %more = icmp ugt i64 %j, %i
  br i1 %more, label %many, label %one
one:
  ret double %lo
many:
  %middle = icmp ugt i64 %j, %i1
  br i1 %middle, label %body, label %tail
body:
  %mid = call double @strip_prefix(ptr %sat, i64 %n, i64 %x0, i64 %x1, i64 %j)
  %diff = fsub double %mid, %b
  %add = fadd double %lo, %diff
  br label %tail
tail:
  %c = phi double [ %mid, %body ], [ %b, %many ]
  %sum = phi double [ %add, %body ], [ %lo, %many ]
  %j1 = add i64 %j, 1
  %d = call double @strip_prefix(ptr %sat, i64 %n, i64 %x0, i64 %x1, i64 %j1)
  %gap = fsub double %d, %c
  %hi = fmul double %last, %gap
  %total = fadd double %sum, %hi
  ret double %total
}

; An interpolated prefix can lose a one-ULP overlap. When either axis
; contains no whole cell, take integer differences before weighting.
define internal float @mass(ptr %sat, i64 %n, <4 x float> %b) nounwind memory(read) {
entry:
  %nf = uitofp i64 %n to double
  %u0 = extractelement <4 x float> %b, i32 0
  %v0 = extractelement <4 x float> %b, i32 1
  %u1 = extractelement <4 x float> %b, i32 2
  %v1 = extractelement <4 x float> %b, i32 3
  %width = fcmp olt float %u0, %u1
  %height = fcmp olt float %v0, %v1
  %sized = icmp sgt i64 %n, 0
  %nonempty = and i1 %width, %height
  %valid = and i1 %sized, %nonempty
  br i1 %valid, label %scale, label %empty
empty:
  ret float 0.0
scale:
  %x0 = call double @grid_coordinate(float %u0, i64 %n)
  %y0 = call double @grid_coordinate(float %v0, i64 %n)
  %x1 = call double @grid_coordinate(float %u1, i64 %n)
  %y1 = call double @grid_coordinate(float %v1, i64 %n)
  %thin_x = call i1 @thin(float %u0, float %u1, i64 %n, double %x0, double %x1)
  br i1 %thin_x, label %narrow, label %test_y
test_y:
  %thin_y = call i1 @thin(float %v0, float %v1, i64 %n, double %y0, double %y1)
  br i1 %thin_y, label %narrow, label %normal
narrow:
  %x = call %struct.PortalSpan @cells(float %u0, float %u1, i64 %n, double %x0, double %x1)
  %y = call %struct.PortalSpan @cells(float %v0, float %v1, i64 %n, double %y0, double %y1)
  %i = extractvalue %struct.PortalSpan %x, 0
  %j = extractvalue %struct.PortalSpan %x, 1
  %first = extractvalue %struct.PortalSpan %x, 2
  %last = extractvalue %struct.PortalSpan %x, 3
  %i1 = add i64 %i, 1
  %initial = call double @strip(ptr %sat, i64 %n, i64 %i, i64 %i1, %struct.PortalSpan %y)
  %left = fmul double %first, %initial
  %middle = icmp ugt i64 %j, %i1
  br i1 %middle, label %body, label %tail
body:
  %mid = call double @strip(ptr %sat, i64 %n, i64 %i1, i64 %j, %struct.PortalSpan %y)
  %add = fadd double %left, %mid
  br label %tail
tail:
  %partial = phi double [ %add, %body ], [ %left, %narrow ]
  %more = icmp ugt i64 %j, %i
  br i1 %more, label %right, label %finish
right:
  %j1 = add i64 %j, 1
  %final = call double @strip(ptr %sat, i64 %n, i64 %j, i64 %j1, %struct.PortalSpan %y)
  %weighted = fmul double %last, %final
  %total = fadd double %partial, %weighted
  br label %finish
normal:
  %a = call double @prefix(ptr %sat, i64 %n, double %x0, double %y0)
  %c = call double @prefix(ptr %sat, i64 %n, double %x0, double %y1)
  %d = call double @prefix(ptr %sat, i64 %n, double %x1, double %y1)
  %e = call double @prefix(ptr %sat, i64 %n, double %x1, double %y0)
  %hi = fsub double %d, %c
  %lo = fsub double %a, %e
  %diff = fadd double %hi, %lo
  br label %finish
finish:
  %sum = phi double [ %diff, %normal ], [ %total, %right ], [ %partial, %tail ]
  %area = fmul double %nf, %nf
  %integral = fdiv double %sum, %area
  %value = fptrunc double %integral to float
  %mass = call float @llvm.maxnum.f32(float %value, float 0.0)
  ret float %mass
}

; Subtract the two integer boundaries before interpolating in y. Rounded
; k/n coordinates would let a bright neighboring column affect this CDF.
define internal double @column_prefix(ptr %sat, i64 %n, i64 %column, double %row) nounwind memory(read) {
entry:
  %j = fptoui double %row to i64
  %jf = uitofp i64 %j to double
  %dy = fsub double %row, %jf
  %stride = add i64 %n, 1
  %base = mul i64 %j, %stride
  %index = add i64 %base, %column
  %more = icmp ult i64 %j, %n
  %step = select i1 %more, i64 %stride, i64 0
  %p = getelementptr double, ptr %sat, i64 %index
  %q = getelementptr double, ptr %p, i64 %step
  %p1 = getelementptr double, ptr %p, i64 1
  %q1 = getelementptr double, ptr %q, i64 1
  %p0v = load double, ptr %p, align 8
  %p1v = load double, ptr %p1, align 8
  %q0v = load double, ptr %q, align 8
  %q1v = load double, ptr %q1, align 8
  %a = fsub double %p1v, %p0v
  %b = fsub double %q1v, %q0v
  %inv = fsub double 1.0, %dy
  %lo = fmul double %inv, %a
  %hi = fmul double %dy, %b
  %sum = fadd double %lo, %hi
  ret double %sum
}

define internal float @column_mass(ptr %sat, i64 %n, i64 %column, float %lo, float %hi, double %base, double %bottom) nounwind memory(read) {
entry:
  %valid = fcmp olt float %lo, %hi
  br i1 %valid, label %scale, label %empty
empty:
  ret float 0.0
scale:
  %row = call double @grid_coordinate(float %hi, i64 %n)
  %thin = call i1 @thin(float %lo, float %hi, i64 %n, double %base, double %row)
  br i1 %thin, label %narrow, label %normal
narrow:
  %y = call %struct.PortalSpan @cells(float %lo, float %hi, i64 %n, double %base, double %row)
  %end = add i64 %column, 1
  %sliver = call double @strip(ptr %sat, i64 %n, i64 %column, i64 %end, %struct.PortalSpan %y)
  br label %finish
normal:
  %top = call double @column_prefix(ptr %sat, i64 %n, i64 %column, double %row)
  %diff = fsub double %top, %bottom
  br label %finish
finish:
  %sum = phi double [ %sliver, %narrow ], [ %diff, %normal ]
  %nf = uitofp i64 %n to double
  %area = fmul double %nf, %nf
  %integral = fdiv double %sum, %area
  %value = fptrunc double %integral to float
  %mass = call float @llvm.maxnum.f32(float %value, float 0.0)
  ret float %mass
}

; Bisect the cell indices, then interpolate within the selected overlap.
; Returning -1 means no representable point maps back to that same cell.
define internal float @invert(ptr %sat, i64 %n, <4 x float> %bounds, float %total, float %u, i32 %axis, i64 %selected, double %base, double %bottom) nounwind memory(read) {
entry:
  %upper = add i32 %axis, 2
  %vertical = icmp eq i32 %axis, 1
  %nf = uitofp i64 %n to float
  %low = extractelement <4 x float> %bounds, i32 %axis
  %high = extractelement <4 x float> %bounds, i32 %upper
  %terminal = fcmp oeq float %u, 1.0
  br label %search
search:
  %first = phi i64 [ 0, %entry ], [ %next_first, %step ]
  %end = phi i64 [ %n, %entry ], [ %next_end, %step ]
  %a = phi float [ %low, %entry ], [ %next_a, %step ]
  %b = phi float [ %high, %entry ], [ %next_b, %step ]
  %pa = phi float [ 0.0, %entry ], [ %next_pa, %step ]
  %pb = phi float [ 1.0, %entry ], [ %next_pb, %step ]
  %count = sub i64 %end, %first
  %more = icmp ugt i64 %count, 1
  br i1 %more, label %split, label %finish
split:
  %half = lshr i64 %count, 1
  %mid = add i64 %first, %half
  %mf = uitofp i64 %mid to float
  %edge = fdiv float %mf, %nf
  %before = fcmp ole float %edge, %a
  br i1 %before, label %step, label %upper_bound
upper_bound:
  %past = fcmp oge float %edge, %b
  br i1 %past, label %step, label %choose
choose:
  br i1 %vertical, label %conditional, label %marginal
conditional:
  %cy = call float @column_mass(ptr %sat, i64 %n, i64 %selected, float %low, float %edge, double %base, double %bottom)
  br label %cdf
marginal:
  %region = insertelement <4 x float> %bounds, float %edge, i32 2
  %cx = call float @mass(ptr %sat, i64 %n, <4 x float> %region)
  br label %cdf
cdf:
  %integral = phi float [ %cy, %conditional ], [ %cx, %marginal ]
  ; Select the last supported cell for the inclusive endpoint.
  %f = fdiv float %integral, %total
  %lt = fcmp olt float %f, 1.0
  %le = fcmp ole float %f, %u
  %right = select i1 %terminal, i1 %lt, i1 %le
  %left_bound = select i1 %right, float %edge, float %a
  %right_bound = select i1 %right, float %b, float %edge
  %left_mass = select i1 %right, float %f, float %pa
  %right_mass = select i1 %right, float %pb, float %f
  br label %step
step:
  %advance = phi i1 [ true, %split ], [ false, %upper_bound ], [ %right, %cdf ]
  %next_a = phi float [ %a, %split ], [ %a, %upper_bound ], [ %left_bound, %cdf ]
  %next_b = phi float [ %b, %split ], [ %b, %upper_bound ], [ %right_bound, %cdf ]
  %next_pa = phi float [ %pa, %split ], [ %pa, %upper_bound ], [ %left_mass, %cdf ]
  %next_pb = phi float [ %pb, %split ], [ %pb, %upper_bound ], [ %right_mass, %cdf ]
  %next_first = select i1 %advance, i64 %mid, i64 %first
  %next_end = select i1 %advance, i64 %end, i64 %mid
  br label %search
finish:
  %positive = fcmp ogt float %pb, %pa
  %num = fsub float %u, %pa
  %den = fsub float %pb, %pa
  %frac = fdiv float %num, %den
  %t = select i1 %positive, float %frac, float 0.5
  %inv = fsub float 1.0, %t
  %p0 = fmul float %inv, %a
  %p1 = fmul float %t, %b
  %point = fadd float %p0, %p1
  %clo = call float @llvm.maxnum.f32(float %point, float %a)
  %initial = call float @llvm.minnum.f32(float %clo, float %b)
  %last = sub i64 %n, 1
  %interior = icmp ult i64 %first, %last
  br label %check_high
check_high:
  ; Multiplication by n can round a valid endpoint into the next cell.
  %top = phi float [ %initial, %finish ], [ %down, %previous ]
  %above = fcmp ogt float %top, %a
  %scaled_top = fmul float %top, %nf
  %column = fptoui float %scaled_top to i64
  %overshoot = icmp ugt i64 %column, %first
  %inside = and i1 %above, %interior
  %too_high = and i1 %inside, %overshoot
  br i1 %too_high, label %previous, label %check_low
previous:
  %down = call float @lml_next_float_down(float %top)
  br label %check_high
check_low:
  %value = phi float [ %top, %check_high ], [ %up, %next ]
  %below = fcmp olt float %value, %b
  %scaled = fmul float %value, %nf
  %index = fptoui float %scaled to i64
  %undershoot = icmp ult i64 %index, %first
  %too_low = and i1 %below, %undershoot
  br i1 %too_low, label %next, label %done
next:
  %up = call float @lml_next_float_up(float %value)
  br label %check_low
done:
  %in_map = icmp ult i64 %index, %n
  %cell = select i1 %in_map, i64 %index, i64 %last
  %ok = icmp eq i64 %cell, %first
  %result = select i1 %ok, float %value, float -1.0
  ret float %result
}

define internal float @corner_extent(float %x, float %y, float %z) nounwind memory(none) alwaysinline {
entry:
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %yz = call float @llvm.maxnum.f32(float %ay, float %az)
  %m = call float @llvm.maxnum.f32(float %ax, float %yz)
  ret float %m
}

; TwoSum(corner, -origin) recovers what was lost in the rounded offset.
; Keep it through the cross product so distinct edges can still be resolved.
define internal %struct.Vec3f @offset_cross(%struct.Vec3f %toward, %struct.Vec3f %corner, %struct.Vec3f %origin, %struct.Vec3f %offset) nounwind memory(none) {
entry:
  %split = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %offset, %struct.Vec3f %corner)
  %kept = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %offset, %struct.Vec3f %split)
  %lo_a = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %corner, %struct.Vec3f %kept)
  %neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %origin)
  %lo_b = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %neg, %struct.Vec3f %split)
  %residual = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %lo_a, %struct.Vec3f %lo_b)
  %hi = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %toward, %struct.Vec3f %offset)
  %lo = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %toward, %struct.Vec3f %residual)
  %result = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %hi, %struct.Vec3f %lo)
  ret %struct.Vec3f %result
}

define internal i1 @brackets(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %a_lo = fcmp ole float %a, 0.0
  %a_hi = fcmp oge float %a, 0.0
  %b_lo = fcmp ole float %b, 0.0
  %b_hi = fcmp oge float %b, 0.0
  %forward = and i1 %a_lo, %b_hi
  %reverse = and i1 %a_hi, %b_lo
  %ok = or i1 %forward, %reverse
  ret i1 %ok
}

; Test the complete line. The scene disk can lie between the aperture
; and a valid first scatter, so the crossing may have negative t.
define dso_local i1 @pbrt_portal_contains_emission_line(ptr %light, %struct.Vec3f %p, %struct.Vec3f %toward) nounwind memory(read) {
entry:
  %data_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %points_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %data = load ptr, ptr %data_ptr, align 8
  %points = load ptr, ptr %points_ptr, align 8
  %fr_ptr = getelementptr %struct.Portal, ptr %data, i64 0, i32 1
  %fr = load %struct.Frame, ptr %fr_ptr, align 4
  %p2 = getelementptr %struct.Vec3f, ptr %points, i64 2
  %v0 = load %struct.Vec3f, ptr %points, align 4
  %v2 = load %struct.Vec3f, ptr %p2, align 4
  %pa = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v0, %struct.Vec3f %p)
  %pb = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %p)
  %d = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %toward)
  %dz = extractvalue %struct.Vec3f %d, 2
  %forward = fcmp ogt float %dz, 0.0
  br i1 %forward, label %test, label %miss
test:
  %a = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %pa)
  %b = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %pb)
  %dx = extractvalue %struct.Vec3f %d, 0
  %dy = extractvalue %struct.Vec3f %d, 1
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  ; Form the equivalent determinant before projecting into the frame
  ; when the aperture could lose half of the available precision.
  %sx = fsub float %ax, %bx
  %sy = fsub float %ay, %by
  %wx = call float @llvm.fabs.f32(float %sx)
  %wy = call float @llvm.fabs.f32(float %sy)
  %width = call float @llvm.minnum.f32(float %wx, float %wy)
  %ea = call float @corner_extent(float %ax, float %ay, float %az)
  %eb = call float @corner_extent(float %bx, float %by, float %bz)
  %extent = fadd float %ea, %eb
  %g = call float @pbrt_gamma(i32 8)
  %cutoff = call float @llvm.sqrt.f32(float %g)
  %threshold = fmul float %cutoff, %extent
  %distant = fcmp ole float %width, %threshold
  br i1 %distant, label %world, label %local
world:
  %ca = call %struct.Vec3f @offset_cross(%struct.Vec3f %toward, %struct.Vec3f %v0, %struct.Vec3f %p, %struct.Vec3f %pa)
  %cb = call %struct.Vec3f @offset_cross(%struct.Vec3f %toward, %struct.Vec3f %v2, %struct.Vec3f %p, %struct.Vec3f %pb)
  %fx = extractvalue %struct.Frame %fr, 0
  %fy = extractvalue %struct.Frame %fr, 1
  %fz = extractvalue %struct.Frame %fr, 2
  %nx = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %fx, %struct.Vec3f %fz)
  %ny = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %fy, %struct.Vec3f %fz)
  %wxa = call float @pbrt_vec3_dot(%struct.Vec3f %ca, %struct.Vec3f %nx)
  %wxb = call float @pbrt_vec3_dot(%struct.Vec3f %cb, %struct.Vec3f %nx)
  %wya = call float @pbrt_vec3_dot(%struct.Vec3f %ca, %struct.Vec3f %ny)
  %wyb = call float @pbrt_vec3_dot(%struct.Vec3f %cb, %struct.Vec3f %ny)
  %x_ok = call i1 @brackets(float %wxa, float %wxb)
  %y_ok = call i1 @brackets(float %wya, float %wyb)
  %inside = and i1 %x_ok, %y_ok
  ret i1 %inside
local:
  %x0 = call float @pbrt_diff_of_products(float %dx, float %az, float %ax, float %dz)
  %x1 = call float @pbrt_diff_of_products(float %dx, float %bz, float %bx, float %dz)
  %y0 = call float @pbrt_diff_of_products(float %dy, float %az, float %ay, float %dz)
  %y1 = call float @pbrt_diff_of_products(float %dy, float %bz, float %by, float %dz)
  %x = call i1 @brackets(float %x0, float %x1)
  %y = call i1 @brackets(float %y0, float %y1)
  %ok = and i1 %x, %y
  ret i1 %ok
miss:
  ret i1 false
}

; Null interfaces do not count. Only the first real medium or surface
; scatter has to lie on the receiving side of the aperture.
define dso_local i1 @pbrt_portal_accepts_first_scatter(ptr %light, %struct.Vec3f %p) nounwind memory(read) {
entry:
  %kind = load i32, ptr %light, align 4
  %portal = icmp eq i32 %kind, 8
  br i1 %portal, label %test, label %accept
accept:
  ret i1 true
test:
  %data_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %points_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %data = load ptr, ptr %data_ptr, align 8
  %points = load ptr, ptr %points_ptr, align 8
  %fr_ptr = getelementptr %struct.Portal, ptr %data, i64 0, i32 1
  %fr = load %struct.Frame, ptr %fr_ptr, align 4
  %p2 = getelementptr %struct.Vec3f, ptr %points, i64 2
  %v0 = load %struct.Vec3f, ptr %points, align 4
  %v2 = load %struct.Vec3f, ptr %p2, align 4
  %pa = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v0, %struct.Vec3f %p)
  %pb = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %p)
  %z = extractvalue %struct.Frame %fr, 2
  %za = call float @pbrt_vec3_dot(%struct.Vec3f %pa, %struct.Vec3f %z)
  %zb = call float @pbrt_vec3_dot(%struct.Vec3f %pb, %struct.Vec3f %z)
  %a = fcmp ogt float %za, 0.0
  %b = fcmp ogt float %zb, 0.0
  %ok = and i1 %a, %b
  ret i1 %ok
}

define internal <4 x float> @window(%struct.Frame %fr, ptr %points, %struct.Vec3f %p, i1 %full) nounwind memory(read) {
entry:
  br i1 %full, label %all, label %clip
all:
  ret <4 x float> <float 0.0, float 0.0, float 1.0, float 1.0>
clip:
  %cp = getelementptr %struct.Vec3f, ptr %points, i64 2
  %a = load %struct.Vec3f, ptr %points, align 4
  %c = load %struct.Vec3f, ptr %cp, align 4
  %pa = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %p)
  %pc = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c, %struct.Vec3f %p)
  %wa = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pa)
  %wc = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pc)
  ; ImageBounds only requires front-facing corners, even at grazing angles.
  %la = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wa)
  %lc = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wc)
  %az = extractvalue %struct.Vec3f %la, 2
  %cz = extractvalue %struct.Vec3f %lc, 2
  %front0 = fcmp ogt float %az, 0.0
  %front1 = fcmp ogt float %cz, 0.0
  %front = and i1 %front0, %front1
  br i1 %front, label %bounds, label %back
back:
  ret <4 x float> zeroinitializer
bounds:
  %ax = extractvalue %struct.Vec3f %la, 0
  %ay = extractvalue %struct.Vec3f %la, 1
  %cx = extractvalue %struct.Vec3f %lc, 0
  %cy = extractvalue %struct.Vec3f %lc, 1
  %au = call float @axis(float %ax, float %az)
  %av = call float @axis(float %ay, float %az)
  %cu = call float @axis(float %cx, float %cz)
  %cv = call float @axis(float %cy, float %cz)
  %x0 = call float @llvm.minnum.f32(float %au, float %cu)
  %y0 = call float @llvm.minnum.f32(float %av, float %cv)
  %x1 = call float @llvm.maxnum.f32(float %au, float %cu)
  %y1 = call float @llvm.maxnum.f32(float %av, float %cv)
  %b0 = insertelement <4 x float> poison, float %x0, i32 0
  %b1 = insertelement <4 x float> %b0, float %y0, i32 1
  %b2 = insertelement <4 x float> %b1, float %x1, i32 2
  %b3 = insertelement <4 x float> %b2, float %y1, i32 3
  ret <4 x float> %b3
}

; Test both sides of the window and both sides of the current texel.
define internal i1 @near_edge(float %p, float %lo, float %hi, float %n, float %error) nounwind memory(none) {
entry:
  %t = fmul float %p, %n
  %floor = call float @llvm.floor.f32(float %t)
  %f = fsub float %t, %floor
  %g = fsub float 1.0, %f
  %left = fsub float %p, %lo
  %right = fsub float %hi, %p
  %window_gap = call float @llvm.minnum.f32(float %left, float %right)
  %cell_gap = call float @llvm.minnum.f32(float %f, float %g)
  %cell_error = fmul float %error, %n
  %a = fcmp ole float %window_gap, %error
  %b = fcmp ole float %cell_gap, %cell_error
  %near = or i1 %a, %b
  ret i1 %near
}

; A sample must project back into its original texel. PDF_Li uses the
; direction as given, while Le and PDF_Le normalize the ray.
define internal i32 @miss(float %p, float %a, float %b, float %lo, float %hi, float %n) nounwind memory(none) {
entry:
  %t = fmul float %p, %n
  %floor = call float @llvm.floor.f32(float %t)
  %last = fsub float %n, 1.0
  %cell = call float @llvm.minnum.f32(float %floor, float %last)
  %q = call float @llvm.minnum.f32(float %a, float %b)
  %r = call float @llvm.maxnum.f32(float %a, float %b)
  %qn = fmul float %q, %n
  %rn = fmul float %r, %n
  %next = fadd float %cell, 1.0
  %low = fcmp olt float %q, %lo
  %before = fcmp olt float %qn, %cell
  %left = or i1 %low, %before
  %high = fcmp ogt float %r, %hi
  %more = fcmp olt float %cell, %last
  %after = fcmp oge float %rn, %next
  %past = and i1 %more, %after
  %right = or i1 %high, %past
  %r0 = zext i1 %right to i32
  %side = select i1 %left, i32 -1, i32 %r0
  ret i32 %side
}

define internal float @retry(float %p, float %a, float %b, float %lo, float %hi, float %n, i32 %side, float %pole, i32 %k) nounwind memory(none) {
entry:
  %t = fmul float %p, %n
  %floor = call float @llvm.floor.f32(float %t)
  %last = fsub float %n, 1.0
  %cell = call float @llvm.minnum.f32(float %floor, float %last)
  %next = fadd float %cell, 1.0
  %l = fdiv float %cell, %n
  %r = fdiv float %next, %n
  %left = call float @llvm.maxnum.f32(float %lo, float %l)
  %right = call float @llvm.minnum.f32(float %hi, float %r)
  %sum = fadd float %left, %right
  %start = fmul float %sum, 0.5
  br label %upper
upper:
  ; The midpoint of a one-ULP overlap may round into another texel.
  %mid = phi float [ %start, %entry ], [ %prev, %down ]
  %above = fcmp ogt float %mid, %p
  %mn = fmul float %mid, %n
  %ix = call float @llvm.floor.f32(float %mn)
  %past = fcmp ogt float %ix, %cell
  %decrease = and i1 %above, %past
  br i1 %decrease, label %down, label %lower
down:
  %prev = call float @lml_next_float_down(float %mid)
  br label %upper
lower:
  %center = phi float [ %mid, %upper ], [ %succ, %up ]
  %below = fcmp olt float %center, %p
  %cn = fmul float %center, %n
  %iy = call float @llvm.floor.f32(float %cn)
  %before = fcmp olt float %iy, %cell
  %increase = and i1 %below, %before
  br i1 %increase, label %up, label %check
up:
  %succ = call float @lml_next_float_up(float %center)
  br label %lower
check:
  ; At a pole the rounded dominant component can erase the other coordinate.
  %low = fcmp olt float %p, %pole
  %lt = fcmp olt float %p, %center
  %adjust_low = and i1 %low, %lt
  br i1 %adjust_low, label %low_pole, label %test_high
low_pole:
  %qa = call float @llvm.minnum.f32(float %center, float %pole)
  ret float %qa
test_high:
  %end = fsub float 1.0, %pole
  %high = fcmp ogt float %p, %end
  %adjust_high = and i1 %high, %below
  br i1 %adjust_high, label %high_pole, label %check_side
high_pole:
  %qb = call float @llvm.maxnum.f32(float %center, float %end)
  ret float %qb
check_side:
  %ok = icmp eq i32 %side, 0
  br i1 %ok, label %same, label %attempt
same:
  ret float %p
attempt:
  %at_center = icmp eq i32 %k, 6
  br i1 %at_center, label %interior, label %check_edge
interior:
  %both = fadd float %lo, %hi
  %v = fmul float %both, 0.5
  %vn = fmul float %v, %n
  %iv = call float @llvm.floor.f32(float %vn)
  %within = fcmp oeq float %iv, %cell
  %middle = select i1 %within, float %v, float %center
  ret float %middle
check_edge:
  %at_edge = icmp sge i32 %k, 7
  br i1 %at_edge, label %edge, label %residual
edge:
  %first = icmp eq i32 %k, 7
  %neighbor = select i1 %first, float %lo, float %hi
  %en = fmul float %neighbor, %n
  %ie = call float @llvm.floor.f32(float %en)
  %inside = fcmp oeq float %ie, %cell
  br i1 %inside, label %use_edge, label %adjacent
use_edge:
  ret float %neighbor
adjacent:
  %minus = call float @lml_next_float_down(float %center)
  %plus = call float @lml_next_float_up(float %center)
  %near = select i1 %first, float %minus, float %plus
  %nn = fmul float %near, %n
  %in = call float @llvm.floor.f32(float %nn)
  %in_cell = fcmp oeq float %in, %cell
  %in_left = fcmp oge float %near, %lo
  %in_right = fcmp ole float %near, %hi
  %in_window = and i1 %in_left, %in_right
  %valid = and i1 %in_window, %in_cell
  %candidate = select i1 %valid, float %near, float %center
  ret float %candidate
residual:
  %min = call float @llvm.minnum.f32(float %a, float %b)
  %max = call float @llvm.maxnum.f32(float %a, float %b)
  %negative = icmp slt i32 %side, 0
  %q = select i1 %negative, float %min, float %max
  %delta = fsub float %p, %q
  %corrected = fadd float %p, %delta
  br i1 %negative, label %raise, label %reduce
raise:
  %hi1 = call float @lml_next_float_up(float %corrected)
  %clamp_hi = call float @llvm.minnum.f32(float %center, float %hi1)
  ret float %clamp_hi
reduce:
  %lo1 = call float @lml_next_float_down(float %corrected)
  %clamp_lo = call float @llvm.maxnum.f32(float %center, float %lo1)
  ret float %clamp_lo
}

define internal %struct.PortalDraw @reproject(%struct.Frame %fr, <4 x float> %box, float %n, float %sx, float %sy, i1 %emitted) nounwind memory(none) {
entry:
  %start = call %struct.PortalDir @direction(%struct.Frame %fr, float %sx, float %sy)
  %initial = extractvalue %struct.PortalDir %start, 0
  %fx = extractvalue %struct.Frame %fr, 0
  %fy = extractvalue %struct.Frame %fr, 1
  %fz = extractvalue %struct.Frame %fr, 2
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %fx, %struct.Vec3f %fy)
  %skew = call float @llvm.fabs.f32(float %dot)
  %gamma = call float @pbrt_gamma(i32 8)
  %error = fadd float %gamma, %skew
  %z = call float @pbrt_vec3_dot(%struct.Vec3f %fz, %struct.Vec3f %initial)
  %x0 = extractelement <4 x float> %box, i32 0
  %y0 = extractelement <4 x float> %box, i32 1
  %x1 = extractelement <4 x float> %box, i32 2
  %y1 = extractelement <4 x float> %box, i32 3
  %front = fcmp ogt float %z, 0.0
  br i1 %front, label %guard, label %begin
guard:
  %margin = fdiv float %error, %z
  %gx = call i1 @near_edge(float %sx, float %x0, float %x1, float %n, float %margin)
  %gy = call i1 @near_edge(float %sy, float %y0, float %y1, float %n, float %margin)
  %edge = or i1 %gx, %gy
  br i1 %edge, label %begin, label %done
begin:
  %pole = fmul float %error, %n
  br label %loop
loop:
  %k = phi i32 [ 0, %begin ], [ %next, %advance ]
  %x = phi float [ %sx, %begin ], [ %nx, %advance ]
  %y = phi float [ %sy, %begin ], [ %ny, %advance ]
  %d = phi %struct.PortalDir [ %start, %begin ], [ %new, %advance ]
  %wi = extractvalue %struct.PortalDir %d, 0
  %direct = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %wi)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %wi)
  %unit = fcmp oeq float %len, 1.0
  br i1 %unit, label %check, label %normalize
normalize:
  %normal = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi)
  %projected = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %normal)
  br label %check
check:
  %ray = phi %struct.PortalMap [ %direct, %loop ], [ %projected, %normalize ]
  %ja = extractvalue %struct.PortalMap %direct, 1
  %jb = extractvalue %struct.PortalMap %ray, 1
  %va = fcmp ogt float %ja, 0.0
  %vb = fcmp ogt float %jb, 0.0
  %valid = and i1 %va, %vb
  %au = extractvalue %struct.PortalMap %direct, 0, 0
  %av = extractvalue %struct.PortalMap %direct, 0, 1
  %bu = extractvalue %struct.PortalMap %ray, 0, 0
  %bv = extractvalue %struct.PortalMap %ray, 0, 1
  %ax = select i1 %va, float %au, float %x
  %ay = select i1 %va, float %av, float %y
  %bx = select i1 %vb, float %bu, float %x
  %by = select i1 %vb, float %bv, float %y
  %mx = call i32 @miss(float %x, float %ax, float %bx, float %x0, float %x1, float %n)
  %my = call i32 @miss(float %y, float %ay, float %by, float %y0, float %y1, float %n)
  %vx = icmp eq i32 %mx, 0
  %vy = icmp eq i32 %my, 0
  %okx = and i1 %valid, %vx
  %oky = and i1 %valid, %vy
  %ok = and i1 %okx, %vy
  br i1 %ok, label %accept, label %failed
accept:
  %unchanged = icmp eq i32 %k, 0
  %original = extractvalue %struct.PortalDir %d, 1
  %projected_jac = select i1 %emitted, float %jb, float %ja
  %jac = select i1 %unchanged, float %original, float %projected_jac
  %result = insertvalue %struct.PortalDir %d, float %jac, 1
  br label %done
failed:
  %exhausted = icmp eq i32 %k, 9
  br i1 %exhausted, label %fail, label %correct
correct:
  ; Try the projected residual first, then the center and both endpoints.
  %px = select i1 %oky, float 0.0, float %pole
  %py = select i1 %okx, float 0.0, float %pole
  %nx = call float @retry(float %x, float %ax, float %bx, float %x0, float %x1, float %n, i32 %mx, float %px, i32 %k)
  %ny = call float @retry(float %y, float %ay, float %by, float %y0, float %y1, float %n, i32 %my, float %py, i32 %k)
  %eqx = fcmp oeq float %x, %nx
  %eqy = fcmp oeq float %y, %ny
  %same = and i1 %eqx, %eqy
  br i1 %same, label %advance, label %move
move:
  %updated = call %struct.PortalDir @direction(%struct.Frame %fr, float %nx, float %ny)
  br label %advance
advance:
  %new = phi %struct.PortalDir [ %d, %correct ], [ %updated, %move ]
  %early = icmp slt i32 %k, 6
  %skip = and i1 %same, %early
  %step = add nuw nsw i32 %k, 1
  %next = select i1 %skip, i32 6, i32 %step
  br label %loop
done:
  %u = phi float [ %sx, %guard ], [ %x, %accept ]
  %v = phi float [ %sy, %guard ], [ %y, %accept ]
  %dir = phi %struct.PortalDir [ %start, %guard ], [ %result, %accept ]
  %a = insertvalue %struct.PortalDraw poison, float %u, 0, 0
  %b = insertvalue %struct.PortalDraw %a, float %v, 0, 1
  %draw = insertvalue %struct.PortalDraw %b, %struct.PortalDir %dir, 1
  ret %struct.PortalDraw %draw
fail:
  ret %struct.PortalDraw zeroinitializer
}

; SampleLe, PDF_Le and BDPT emission use the full map.
; SampleLi, PDF_Li and ray Le are clipped to the window.
define dso_local %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %points, %struct.Vec3f %p, %struct.Vec2f %u, %struct.Vec3f %w, i1 %sample, i1 %full) nounwind memory(read) {
entry:
  %missing = icmp eq ptr %data, null
  br i1 %missing, label %fail, label %start
start:
  %rec = load %struct.Portal, ptr %data, align 8
  %size = extractvalue %struct.Portal %rec, 0
  %n = zext i32 %size to i64
  %nf = uitofp i64 %n to float
  %fr = extractvalue %struct.Portal %rec, 1
  %tex = extractvalue %struct.Portal %rec, 2
  %sat = extractvalue %struct.Portal %rec, 3
  %box = call <4 x float> @window(%struct.Frame %fr, ptr %points, %struct.Vec3f %p, i1 %full)
  %total = call float @mass(ptr %sat, i64 %n, <4 x float> %box)
  %positive = fcmp ogt float %total, 0.0
  br i1 %positive, label %choose, label %fail
choose:
  br i1 %sample, label %draw, label %eval
draw:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %sx = call float @invert(ptr %sat, i64 %n, <4 x float> %box, float %total, float %ux, i32 0, i64 0, double 0.0, double 0.0)
  %ok_x = fcmp oge float %sx, 0.0
  br i1 %ok_x, label %get_column, label %fail
get_column:
  %scaled = fmul float %sx, %nf
  %column = fptoui float %scaled to i64
  %inside_map = icmp ult i64 %column, %n
  %last = sub i64 %n, 1
  %cell = select i1 %inside_map, i64 %column, i64 %last
  %min_y = extractelement <4 x float> %box, i32 1
  %max_y = extractelement <4 x float> %box, i32 3
  %base = call double @grid_coordinate(float %min_y, i64 %n)
  %bottom = call double @column_prefix(ptr %sat, i64 %n, i64 %cell, double %base)
  %cm = call float @column_mass(ptr %sat, i64 %n, i64 %cell, float %min_y, float %max_y, double %base, double %bottom)
  %good = fcmp ogt float %cm, 0.0
  br i1 %good, label %conditional, label %fail
conditional:
  %sy = call float @invert(ptr %sat, i64 %n, <4 x float> %box, float %cm, float %uy, i32 1, i64 %cell, double %base, double %bottom)
  %ok_y = fcmp oge float %sy, 0.0
  br i1 %ok_y, label %get_direction, label %fail
get_direction:
  %s = call %struct.PortalDraw @reproject(%struct.Frame %fr, <4 x float> %box, float %nf, float %sx, float %sy, i1 %full)
  %rx = extractvalue %struct.PortalDraw %s, 0, 0
  %ry = extractvalue %struct.PortalDraw %s, 0, 1
  %d = extractvalue %struct.PortalDraw %s, 1
  %wi = extractvalue %struct.PortalDir %d, 0
  %js = extractvalue %struct.PortalDir %d, 1
  br label %test
eval:
  ; PDF_Li takes the supplied direction, while PDF_Le takes a ray.
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %w)
  %incoming = select i1 %full, %struct.Vec3f %unit, %struct.Vec3f %w
  %e = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %incoming)
  %ex = extractvalue %struct.PortalMap %e, 0, 0
  %ey = extractvalue %struct.PortalMap %e, 0, 1
  %je = extractvalue %struct.PortalMap %e, 1
  br label %test
test:
  %dir = phi %struct.Vec3f [ %wi, %get_direction ], [ %w, %eval ]
  %j = phi float [ %js, %get_direction ], [ %je, %eval ]
  %x = phi float [ %rx, %get_direction ], [ %ex, %eval ]
  %y = phi float [ %ry, %get_direction ], [ %ey, %eval ]
  %x0 = extractelement <4 x float> %box, i32 0
  %y0 = extractelement <4 x float> %box, i32 1
  %x1 = extractelement <4 x float> %box, i32 2
  %y1 = extractelement <4 x float> %box, i32 3
  %a = fcmp oge float %x, %x0
  %b = fcmp oge float %y, %y0
  %c = fcmp ole float %x, %x1
  %f = fcmp ole float %y, %y1
  %ab = and i1 %a, %b
  %cf = and i1 %c, %f
  %inside = and i1 %ab, %cf
  %front = fcmp ogt float %j, 0.0
  %accept = and i1 %inside, %front
  br i1 %accept, label %lookup, label %fail
lookup:
  %txf = fmul float %x, %nf
  %tyf = fmul float %y, %nf
  %ix = fptoui float %txf to i32
  %iy = fptoui float %tyf to i32
  %end = sub i32 %size, 1
  %tx = call i32 @llvm.smin.i32(i32 %ix, i32 %end)
  %ty = call i32 @llvm.smin.i32(i32 %iy, i32 %end)
  %tx64 = zext i32 %tx to i64
  %ty64 = zext i32 %ty to i64
  %row = mul i64 %ty64, %n
  %id = add i64 %row, %tx64
  %ptex = getelementptr <4 x float>, ptr %tex, i64 %id
  %rgbw = load <4 x float>, ptr %ptex, align 4
  %r = extractelement <4 x float> %rgbw, i32 0
  %g = extractelement <4 x float> %rgbw, i32 1
  %blue = extractelement <4 x float> %rgbw, i32 2
  %wt = extractelement <4 x float> %rgbw, i32 3
  %density = fdiv float %wt, %total
  %pdf = fdiv float %density, %j
  %finite = fcmp olt float %pdf, f0x7F800000
  %pdfok = select i1 %finite, float %pdf, float 0.0
  %rc = call float @llvm.maxnum.f32(float %r, float 0.0)
  %gc = call float @llvm.maxnum.f32(float %g, float 0.0)
  %bc2 = call float @llvm.maxnum.f32(float %blue, float 0.0)
  %q0 = insertvalue %struct.PortalSample poison, %struct.Vec3f %dir, 0
  %q1 = insertvalue %struct.PortalSample %q0, float %pdfok, 1
  %q2 = insertvalue %struct.PortalSample %q1, float %rc, 2, 0
  %q3 = insertvalue %struct.PortalSample %q2, float %gc, 2, 1
  %q4 = insertvalue %struct.PortalSample %q3, float %bc2, 2, 2
  ret %struct.PortalSample %q4
fail:
  ret %struct.PortalSample zeroinitializer
}
