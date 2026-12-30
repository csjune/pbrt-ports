; PBRT chooses ellipse axes and LOD in normalized UV space. Convert to
; texels only at the selected level, including the final 1x1 level.
; The fourth lane carries the weight while accumulating.

%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }

declare <4 x float> @pbrt_texture_texel(ptr, ptr, i32, i32, i32, i1) nounwind memory(read)
declare <4 x float> @pbrt_texture_bilerp(ptr, ptr, i32, i1, float, float) nounwind memory(read)
declare <4 x float> @pbrt_texture_blend(<4 x float>, <4 x float>, float) nounwind memory(none)
declare float @pbrt_cpu_logf(float) nounwind memory(none)
declare float @llvm.sqrt.f32(float)
declare float @llvm.floor.f32(float)
declare float @llvm.ceil.f32(float)
declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)

; exp(-2 * (i / 127)) - exp(-2) at renderer precision.
@ewa_weights = private unnamed_addr constant [128 x float] [
    float f0x3F5D5AAB, float f0x3F595AB0, float f0x3F556AB6, float f0x3F518A7B, float f0x3F4DB9C1, float f0x3F49F849, float f0x3F4645D8, float f0x3F42A230, float f0x3F3F0D17,
    float f0x3F3B8652, float f0x3F380DA8, float f0x3F34A2E0, float f0x3F3145C4, float f0x3F2DF61C, float f0x3F2AB3B3, float f0x3F277E53, float f0x3F2455C9, float f0x3F2139E0,
    float f0x3F1E2A67, float f0x3F1B272D, float f0x3F182FFF, float f0x3F1544AD, float f0x3F126509, float f0x3F0F90E3, float f0x3F0CC80E, float f0x3F0A0A5C, float f0x3F0757A1,
    float f0x3F04AFB1, float f0x3F021260, float f0x3EFEFF0A, float f0x3EF9EDEA, float f0x3EF4F10E, float f0x3EF00826, float f0x3EEB32E2, float f0x3EE670F2, float f0x3EE1C20A,
    float f0x3EDD25DC, float f0x3ED89C20, float f0x3ED4248C, float f0x3ECFBED4, float f0x3ECB6AB4, float f0x3EC727E4, float f0x3EC2F620, float f0x3EBED524, float f0x3EBAC4A8,
    float f0x3EB6C470, float f0x3EB2D43A, float f0x3EAEF3C2, float f0x3EAB22CE, float f0x3EA7611E, float f0x3EA3AE74, float f0x3EA00A94, float f0x3E9C7544, float f0x3E98EE48,
    float f0x3E95756A, float f0x3E920A6E, float f0x3E8EAD1E, float f0x3E8B5D44, float f0x3E881AA8, float f0x3E84E518, float f0x3E81BC5C, float f0x3E7D4089, float f0x3E772139,
    float f0x3E711A67, float f0x3E6B2BB1, float f0x3E6554B5, float f0x3E5F9515, float f0x3E59EC73, float f0x3E545A73, float f0x3E4EDEBB, float f0x3E4978F3, float f0x3E4428C1,
    float f0x3E3EEDCD, float f0x3E39C7C7, float f0x3E34B659, float f0x3E2FB931, float f0x3E2ACFFF, float f0x3E25FA6F, float f0x3E213837, float f0x3E1C8907, float f0x3E17EC95,
    float f0x3E136293, float f0x3E0EEAB9, float f0x3E0A84BF, float f0x3E06305D, float f0x3E01ED4D, float f0x3DFB768E, float f0x3DF33416, float f0x3DEB12A2, float f0x3DE311B8,
    float f0x3DDB30D0, float f0x3DD36F6E, float f0x3DCBCD10, float f0x3DC4493A, float f0x3DBCE376, float f0x3DB59B48, float f0x3DAE703A, float f0x3DA761D8, float f0x3DA06FAE,
    float f0x3D99994E, float f0x3D92DE48, float f0x3D8C3E2E, float f0x3D85B894, float f0x3D7E9A20, float f0x3D71F66C, float f0x3D65854C, float f0x3D5945F4, float f0x3D4D3798,
    float f0x3D415974, float f0x3D35AAC8, float f0x3D2A2AD8, float f0x3D1ED8E8, float f0x3D13B43C, float f0x3D08BC28, float f0x3CFBDFE0, float f0x3CE69DD0, float f0x3CD1B0D0,
    float f0x3CBD1778, float f0x3CA8D090, float f0x3C94DAC0, float f0x3C8134B8, float f0x3C5BBAB0, float f0x3C35A6A0, float f0x3C102AE0, float f0x3BD68A20, float f0x3B8DE5C0,
    float f0x3B0CC7C0, float f0x00000000
], align 16

define internal <4 x float> @ewa_level(ptr %img, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) {
entry:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %wi = load i32, ptr %img, align 4
  %hi = load i32, ptr %hp, align 4
  br label %ellipse
ellipse:
  %w = sitofp i32 %wi to float
  %h = sitofp i32 %hi to float
  %s0 = fmul float %s, %w
  %t0 = fmul float %t, %h
  %u = fsub float %s0, 0.5
  %v = fsub float %t0, 0.5
  %ux = fmul float %sx, %w
  %vx = fmul float %tx, %h
  %uy = fmul float %sy, %w
  %vy = fmul float %ty, %h
  %vx2 = fmul float %vx, %vx
  %vy2 = fmul float %vy, %vy
  %vv = fadd float %vx2, %vy2
  %a0 = fadd float %vv, 1.0
  %uvx = fmul float %ux, %vx
  %uvy = fmul float %uy, %vy
  %uv = fadd float %uvx, %uvy
  %b0 = fmul float %uv, -2.0
  %ux2 = fmul float %ux, %ux
  %uy2 = fmul float %uy, %uy
  %uu = fadd float %ux2, %uy2
  %c0 = fadd float %uu, 1.0
  %ac = fmul float %a0, %c0
  %bb = fmul float %b0, %b0
  %quarter = fmul float %bb, 0.25
  %f = fsub float %ac, %quarter
  %invf = fdiv float 1.0, %f
  %a = fmul float %a0, %invf
  %b = fmul float %b0, %invf
  %c = fmul float %c0, %invf
  %a4 = fmul float 4.0, %a
  %ac4 = fmul float %a4, %c
  %b2 = fmul float %b, %b
  %det = fsub float %ac4, %b2
  %positive = fcmp ogt float %det, 0.0
  br i1 %positive, label %bounds, label %skip
bounds:
  %inv = fdiv float 1.0, %det
  %k = fmul float 2.0, %inv
  %dc = fmul float %det, %c
  %da = fmul float %det, %a
  %us = call float @llvm.sqrt.f32(float %dc)
  %vs = call float @llvm.sqrt.f32(float %da)
  %du = fmul float %k, %us
  %dv = fmul float %k, %vs
  %xl = fsub float %u, %du
  %xr = fadd float %u, %du
  %yl = fsub float %v, %dv
  %yr = fadd float %v, %dv
  ; Bounds must be representable before integer conversion and ticking
  ; past the last texel. Very large UVs use LML's range reduction.
  %xl_ok = fcmp ogt float %xl, -2147483648.0
  %xr_ok = fcmp olt float %xr, 2147483648.0
  %yl_ok = fcmp ogt float %yl, -2147483648.0
  %yr_ok = fcmp olt float %yr, 2147483648.0
  %x_ok = and i1 %xl_ok, %xr_ok
  %y_ok = and i1 %yl_ok, %yr_ok
  %ok = and i1 %x_ok, %y_ok
  br i1 %ok, label %scan, label %skip
scan:
  %xlf = call float @llvm.ceil.f32(float %xl)
  %xrf = call float @llvm.floor.f32(float %xr)
  %ylf = call float @llvm.ceil.f32(float %yl)
  %yrf = call float @llvm.floor.f32(float %yr)
  %x0 = fptosi float %xlf to i32
  %x1 = fptosi float %xrf to i32
  %y0 = fptosi float %ylf to i32
  %y1 = fptosi float %yrf to i32
  br label %row
row:
  %iy = phi i32 [ %y0, %scan ], [ %ynext, %end_row ]
  %rows = phi <4 x float> [ zeroinitializer, %scan ], [ %updated, %end_row ]
  %fy = sitofp i32 %iy to float
  %y = fsub float %fy, %v
  %yy = fmul float %y, %y
  %cyy = fmul float %c, %yy
  br label %pixel
pixel:
  %ix = phi i32 [ %x0, %row ], [ %xnext, %step ]
  %sum = phi <4 x float> [ %rows, %row ], [ %updated, %step ]
  %fx = sitofp i32 %ix to float
  %x = fsub float %fx, %u
  %xx = fmul float %x, %x
  %axx = fmul float %a, %xx
  %bx = fmul float %b, %x
  %bxy = fmul float %bx, %y
  %ab = fadd float %axx, %bxy
  %r2 = fadd float %ab, %cyy
  %inside = fcmp olt float %r2, 1.0
  br i1 %inside, label %add, label %step
add:
  %radius = call float @llvm.maxnum.f32(float %r2, float 0.0)
  %slot = fmul float %radius, 128.0
  %index = fptoui float %slot to i64
  %wp = getelementptr [128 x float], ptr @ewa_weights, i64 0, i64 %index
  %weight = load float, ptr %wp, align 4
  %w0 = insertelement <4 x float> poison, float %weight, i32 0
  %weights = shufflevector <4 x float> %w0, <4 x float> poison, <4 x i32> zeroinitializer
  %texel = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %ix, i32 %iy, i1 %scalar)
  %term = fmul <4 x float> %weights, %texel
  %total = fadd <4 x float> %sum, %term
  br label %step
step:
  %updated = phi <4 x float> [ %sum, %pixel ], [ %total, %add ]
  %xnext = add i32 %ix, 1
  %more_x = icmp slt i32 %ix, %x1
  br i1 %more_x, label %pixel, label %end_row
end_row:
  %ynext = add i32 %iy, 1
  %more_y = icmp slt i32 %iy, %y1
  br i1 %more_y, label %row, label %finish
finish:
  %wsum = extractelement <4 x float> %updated, i32 3
  %nonzero = fcmp ogt float %wsum, 0.0
  br i1 %nonzero, label %normalize, label %skip
normalize:
  %denom = shufflevector <4 x float> %updated, <4 x float> poison, <4 x i32> <i32 3, i32 3, i32 3, i32 3>
  %out = fdiv <4 x float> %updated, %denom
  ret <4 x float> %out
skip:
  ret <4 x float> zeroinitializer
}

define dso_local <4 x float> @pbrt_ewa(ptr captures(none) %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 %scalar) nounwind memory(read) {
entry:
  %lp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 4
  %levels = load ptr, ptr %lp, align 8
  %count = load i32, ptr %mm, align 4
  %valid = icmp ne ptr %levels, null
  %many = icmp sgt i32 %count, 0
  %check = and i1 %valid, %many
  br i1 %check, label %shape, label %skip
shape:
  %wp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 1
  %wrap = load i32, ptr %wp, align 4
  %ap = getelementptr %struct.LmlImage, ptr %levels, i32 %count
  %lutp = getelementptr i8, ptr %ap, i64 8
  %lut = load ptr, ptr %lutp, align 8
  %as = call float @llvm.fabs.f32(float %s)
  %at = call float @llvm.fabs.f32(float %t)
  %sf = fcmp olt float %as, f0x7F800000
  %tf = fcmp olt float %at, f0x7F800000
  %uv_ok = and i1 %sf, %tf
  br i1 %uv_ok, label %axes, label %skip
axes:
  %xx = fmul float %sx, %sx
  %xy = fmul float %tx, %tx
  %yx = fmul float %sy, %sy
  %yy = fmul float %ty, %ty
  %len0 = fadd float %xx, %xy
  %len1 = fadd float %yx, %yy
  %swap = fcmp olt float %len0, %len1
  %long = select i1 %swap, float %len1, float %len0
  %short = select i1 %swap, float %len0, float %len1
  %major = call float @llvm.sqrt.f32(float %long)
  %minor = call float @llvm.sqrt.f32(float %short)
  %nonzero = fcmp ogt float %minor, 0.0
  %finite = fcmp olt float %major, f0x7F800000
  %valid.axes = and i1 %finite, %nonzero
  br i1 %valid.axes, label %anisotropy, label %degenerate
degenerate:
  %base.value = call <4 x float> @pbrt_texture_bilerp(ptr %levels, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t)
  ret <4 x float> %base.value
anisotropy:
  %aniso = load float, ptr %ap, align 4
  %max_ratio = call float @llvm.maxnum.f32(float %aniso, float 1.0)
  %limit = fmul float %minor, %max_ratio
  %adjust = fcmp olt float %limit, %major
  %ratio = fdiv float %major, %limit
  %scale = select i1 %adjust, float %ratio, float 1.0
  %radius = fmul float %minor, %scale
  %s0 = select i1 %swap, float %sy, float %sx
  %t0 = select i1 %swap, float %ty, float %tx
  %ds = select i1 %swap, float %sx, float %sy
  %dt = select i1 %swap, float %tx, float %ty
  %s1 = fmul float %ds, %scale
  %t1 = fmul float %dt, %scale
  %log = call float @pbrt_cpu_logf(float %radius)
  %log2 = fmul float %log, f0x3FB8AA3B
  %last = sub i32 %count, 1
  %offset = sitofp i32 %last to float
  %raw = fadd float %offset, %log2
  %lod = call float @llvm.maxnum.f32(float %raw, float 0.0)
  %index = fptoui float %lod to i32
  %base = uitofp i32 %index to float
  %frac = fsub float %lod, %base
  %next = add i32 %index, 1
  %a = call <4 x float> @lookup(ptr %levels, ptr %lut, i32 %count, i32 %index, i32 %wrap, i1 %scalar, float %s, float %t, float %s0, float %t0, float %s1, float %t1)
  %between = fcmp ogt float %frac, 0.0
  br i1 %between, label %blend, label %single
single:
  ret <4 x float> %a
blend:
  %b = call <4 x float> @lookup(ptr %levels, ptr %lut, i32 %count, i32 %next, i32 %wrap, i1 %scalar, float %s, float %t, float %s0, float %t0, float %s1, float %t1)
  %result = call <4 x float> @pbrt_texture_blend(<4 x float> %a, <4 x float> %b, float %frac)
  ret <4 x float> %result
skip:
  ret <4 x float> zeroinitializer
}

define internal <4 x float> @lookup(ptr %levels, ptr %lut, i32 %count, i32 %index, i32 %wrap, i1 %scalar, float %s, float %t, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) {
entry:
  %past = icmp sge i32 %index, %count
  br i1 %past, label %coarse, label %ellipse
coarse:
  %last = sub i32 %count, 1
  %top = getelementptr %struct.LmlImage, ptr %levels, i32 %last
  %pixel = call <4 x float> @pbrt_texture_texel(ptr %top, ptr %lut, i32 %wrap, i32 0, i32 0, i1 %scalar)
  ret <4 x float> %pixel
ellipse:
  %img = getelementptr %struct.LmlImage, ptr %levels, i32 %index
  %value = call <4 x float> @ewa_level(ptr %img, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t, float %sx, float %tx, float %sy, float %ty)
  ret <4 x float> %value
}
