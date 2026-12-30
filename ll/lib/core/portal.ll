; Image portal: project the environment once into a rectilinear angular map.
; Texels carry RGB and the Jacobian-weighted sampling density. Field 12 of
; the light owns one allocation: Portal, n*n texels, padded (n+1)^2 SAT.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Portal = type { i32, %struct.Frame, ptr, ptr }
%struct.PortalSample = type { %struct.Vec3f, float, %struct.Vec3f }
%struct.PortalMap = type { %struct.Vec2f, float }
%struct.PortalDir = type { %struct.Vec3f, float }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }

declare ptr @lml_alloc_zero(i64)
declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32) memory(read)
declare float @pbrt_sum_of_products(float, float, float, float) memory(none)
declare float @llvm.sqrt.f32(float)
declare float @pbrt_cpu_tanf(float) memory(none)
declare float @pbrt_cpu_atan2f(float, float) memory(none)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.floor.f32(float)
declare float @llvm.fabs.f32(float)
declare i32 @llvm.smin.i32(i32, i32)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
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
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %a = fsub float 1.0, %xx
  %b = fsub float 1.0, %yy
  %pi2 = fmul float f0x40490FDB, f0x40490FDB
  %t = fmul float %a, %pi2
  %s = fmul float %t, %b
  %j = fdiv float %s, %z
  ret float %j
}

define internal float @angle(float %u) nounwind memory(none) {
entry:
  ; Match RenderFromImage's separately rounded product and subtraction.
  ; Layered reflection hashes the resulting direction, including low bits.
  %scaled = fmul float %u, f0x40490FDB
  %b = fsub float %scaled, f0x3FC90FDB
  %t = call float @pbrt_cpu_tanf(float %b)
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
  %length = call float @llvm.sqrt.f32(float %sq)
  ; If rounding loses the transverse terms, the Jacobian would vanish.
  ; Keep the compensated sum for this grazing case.
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %dominant = call float @llvm.maxnum.f32(float %ax, float %ay)
  %grazing = fcmp ole float %length, %dominant
  br i1 %grazing, label %compensate, label %normalize
compensate:
  %accurate = call float @pbrt_sum_of_products(float %x, float %x, float %yy, float 1.0)
  %full = fadd float %accurate, 1.0
  %refined = call float @llvm.sqrt.f32(float %full)
  br label %normalize
normalize:
  %len = phi float [ %length, %entry ], [ %refined, %compensate ]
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
  %wn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d)
  %w = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wn)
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
  %ab = fsub double %b, %a
  %cd = fsub double %d, %c
  %t = fmul double %fx, %ab
  %u = fmul double %fx, %cd
  %lo = fadd double %a, %t
  %hi = fadd double %c, %u
  %delta = fsub double %hi, %lo
  %v = fmul double %fy, %delta
  %value = fadd double %lo, %v
  ret double %value
}

; Bounds are in grid units, in the order x0,y0,x1,y1.
define internal double @mass(ptr %sat, i64 %n, <4 x double> %b) nounwind memory(read) {
entry:
  %x0 = extractelement <4 x double> %b, i32 0
  %y0 = extractelement <4 x double> %b, i32 1
  %x1 = extractelement <4 x double> %b, i32 2
  %y1 = extractelement <4 x double> %b, i32 3
  %a = call double @prefix(ptr %sat, i64 %n, double %x0, double %y0)
  %c = call double @prefix(ptr %sat, i64 %n, double %x0, double %y1)
  %d = call double @prefix(ptr %sat, i64 %n, double %x1, double %y1)
  %e = call double @prefix(ptr %sat, i64 %n, double %x1, double %y0)
  %hi = fsub double %d, %c
  %lo = fsub double %e, %a
  %value = fsub double %hi, %lo
  ret double %value
}

; Invert the clipped marginal (axis=0) or conditional (axis=1) CDF.
; Bisect at integer texel edges, then invert the final linear segment.
; Residual mass is carried with the bracket; zero-mass cells are skipped.
define internal double @invert(ptr %sat, i64 %n, <4 x double> %bounds, double %total, float %u, i32 %axis) nounwind memory(read) {
entry:
  %end = add i32 %axis, 2
  %low = extractelement <4 x double> %bounds, i32 %axis
  %high = extractelement <4 x double> %bounds, i32 %end
  ; A constant environment creates a one-texel portal. Its normalized
  ; marginal and conditional CDFs are linear over the clipped window.
  ; The bounds came from Float coordinates multiplied by exactly one.
  %one = icmp eq i64 %n, 1
  br i1 %one, label %uniform, label %grid
uniform:
  %lo = fptrunc double %low to float
  %hi = fptrunc double %high to float
  %om = fsub float 1.0, %u
  %left_term = fmul float %om, %lo
  %right_term = fmul float %u, %hi
  %mix = fadd float %left_term, %right_term
  %clo = call float @llvm.maxnum.f32(float %mix, float %lo)
  %clamped = call float @llvm.minnum.f32(float %clo, float %hi)
  %coord = fpext float %clamped to double
  ; Retain the subpixel coordinate for indexing if Float rounds up to 1.
  %at_end = fcmp oge double %coord, 1.0
  br i1 %at_end, label %grid, label %complete
complete:
  ret double %coord
grid:
  %random = fpext float %u to double
  %target = fmul double %random, %total
  br label %loop
loop:
  %a = phi double [ %low, %grid ], [ %a1, %step ]
  %b = phi double [ %high, %grid ], [ %b1, %step ]
  %ma = phi double [ 0.0, %grid ], [ %ma1, %step ]
  %mb = phi double [ %total, %grid ], [ %mb1, %step ]
  %ia = fptoui double %a to i64
  %ib = fptoui double %b to i64
  %s0 = add i64 %ia, %ib
  %s = add i64 %s0, 1
  %mid = lshr i64 %s, 1
  %midf = uitofp i64 %mid to double
  %above = fcmp ogt double %midf, %a
  %below = fcmp olt double %midf, %b
  %more = and i1 %above, %below
  br i1 %more, label %step, label %finish
step:
  %region = insertelement <4 x double> %bounds, double %midf, i32 %end
  %m = call double @mass(ptr %sat, i64 %n, <4 x double> %region)
  %left = fcmp ogt double %m, %target
  %a1 = select i1 %left, double %a, double %midf
  %b1 = select i1 %left, double %midf, double %b
  %ma1 = select i1 %left, double %ma, double %m
  %mb1 = select i1 %left, double %m, double %mb
  br label %loop
finish:
  %offset = fsub double %target, %ma
  %range = fsub double %mb, %ma
  %width = fsub double %b, %a
  %q = fdiv double %offset, %range
  %delta = fmul double %width, %q
  %pos = fadd double %a, %delta
  ret double %pos
}

define internal <4 x double> @window(%struct.Frame %fr, ptr %points, %struct.Vec3f %p, double %n, i1 %full) nounwind memory(read) {
entry:
  br i1 %full, label %all, label %clip
all:
  %r0 = insertelement <4 x double> zeroinitializer, double %n, i32 2
  %r = insertelement <4 x double> %r0, double %n, i32 3
  ret <4 x double> %r
clip:
  %cp = getelementptr %struct.Vec3f, ptr %points, i64 2
  %a = load %struct.Vec3f, ptr %points, align 4
  %c = load %struct.Vec3f, ptr %cp, align 4
  %pa = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %p)
  %pc = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c, %struct.Vec3f %p)
  %qa = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %pa)
  %qc = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %pc)
  %ja = extractvalue %struct.PortalMap %qa, 1
  %jc = extractvalue %struct.PortalMap %qc, 1
  %front0 = fcmp ogt float %ja, 0.0
  %front1 = fcmp ogt float %jc, 0.0
  %front = and i1 %front0, %front1
  %x0 = extractvalue %struct.PortalMap %qa, 0, 0
  %y0 = extractvalue %struct.PortalMap %qa, 0, 1
  %x1 = extractvalue %struct.PortalMap %qc, 0, 0
  %y1 = extractvalue %struct.PortalMap %qc, 0, 1
  %b0 = insertelement <4 x float> poison, float %x0, i32 0
  %b1 = insertelement <4 x float> %b0, float %y0, i32 1
  %b2 = insertelement <4 x float> %b1, float %x1, i32 2
  %b3 = insertelement <4 x float> %b2, float %y1, i32 3
  %bd = fpext <4 x float> %b3 to <4 x double>
  %nd = insertelement <4 x double> poison, double %n, i32 0
  %nv = shufflevector <4 x double> %nd, <4 x double> poison, <4 x i32> zeroinitializer
  %bounds = fmul <4 x double> %bd, %nv
  %out = select i1 %front, <4 x double> %bounds, <4 x double> zeroinitializer
  ret <4 x double> %out
}

; SampleLe/PDF_Le use the full map; SampleLi/PDF_Li and ray Le are clipped.
; Only BDPT's InfiniteLightDensity evaluates a forward direction outside
; the reference window while still normalizing by the window integral.
define dso_local %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %points, %struct.Vec3f %p, %struct.Vec2f %u, %struct.Vec3f %w, i1 %sample, i1 %full, i1 %origin_pdf) nounwind memory(read) {
entry:
  %missing = icmp eq ptr %data, null
  br i1 %missing, label %fail, label %start
start:
  %rec = load %struct.Portal, ptr %data, align 8
  %size = extractvalue %struct.Portal %rec, 0
  %n = zext i32 %size to i64
  %nf = uitofp i64 %n to double
  %fr = extractvalue %struct.Portal %rec, 1
  %tex = extractvalue %struct.Portal %rec, 2
  %sat = extractvalue %struct.Portal %rec, 3
  %box = call <4 x double> @window(%struct.Frame %fr, ptr %points, %struct.Vec3f %p, double %nf, i1 %full)
  %total = call double @mass(ptr %sat, i64 %n, <4 x double> %box)
  %positive = fcmp ogt double %total, 0.0
  br i1 %positive, label %choose, label %fail
choose:
  br i1 %sample, label %draw, label %eval
draw:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %sx = call double @invert(ptr %sat, i64 %n, <4 x double> %box, double %total, float %ux, i32 0)
  %sxgood = fcmp oge double %sx, 0.0
  %sxlim = fcmp olt double %sx, %nf
  %xgood = and i1 %sxgood, %sxlim
  br i1 %xgood, label %column, label %fail
column:
  %col = fptoui double %sx to i64
  %lo = uitofp i64 %col to double
  %hi = fadd double %lo, 1.0
  %b0 = insertelement <4 x double> %box, double %lo, i32 0
  %bc = insertelement <4 x double> %b0, double %hi, i32 2
  %cm = call double @mass(ptr %sat, i64 %n, <4 x double> %bc)
  %good = fcmp ogt double %cm, 0.0
  br i1 %good, label %conditional, label %fail
conditional:
  %sy = call double @invert(ptr %sat, i64 %n, <4 x double> %bc, double %cm, float %uy, i32 1)
  %uc = fdiv double %sx, %nf
  %vc = fdiv double %sy, %nf
  %uf = fptrunc double %uc to float
  %vf = fptrunc double %vc to float
  %d = call %struct.PortalDir @direction(%struct.Frame %fr, float %uf, float %vf)
  %wi = extractvalue %struct.PortalDir %d, 0
  %js = extractvalue %struct.PortalDir %d, 1
  br label %test
eval:
  %e = call %struct.PortalMap @project(%struct.Frame %fr, %struct.Vec3f %w)
  %ex = extractvalue %struct.PortalMap %e, 0, 0
  %ey = extractvalue %struct.PortalMap %e, 0, 1
  %je = extractvalue %struct.PortalMap %e, 1
  %exd = fpext float %ex to double
  %eyd = fpext float %ey to double
  %px = fmul double %exd, %nf
  %py = fmul double %eyd, %nf
  br label %test
test:
  %dir = phi %struct.Vec3f [ %wi, %conditional ], [ %w, %eval ]
  %j = phi float [ %js, %conditional ], [ %je, %eval ]
  %x = phi double [ %sx, %conditional ], [ %px, %eval ]
  %y = phi double [ %sy, %conditional ], [ %py, %eval ]
  %x0 = extractelement <4 x double> %box, i32 0
  %y0 = extractelement <4 x double> %box, i32 1
  %x1 = extractelement <4 x double> %box, i32 2
  %y1 = extractelement <4 x double> %box, i32 3
  %a = fcmp oge double %x, %x0
  %b = fcmp oge double %y, %y0
  %c = fcmp ole double %x, %x1
  %f = fcmp ole double %y, %y1
  %ab = and i1 %a, %b
  %cf = and i1 %c, %f
  %inside = and i1 %ab, %cf
  %front = fcmp ogt float %j, 0.0
  %supported = or i1 %inside, %origin_pdf
  %accept = and i1 %supported, %front
  br i1 %accept, label %lookup, label %fail
lookup:
  %ix = fptoui double %x to i32
  %iy = fptoui double %y to i32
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
  %area = fmul double %nf, %nf
  %integral = fdiv double %total, %area
  %normal = fptrunc double %integral to float
  %density = fdiv float %wt, %normal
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
