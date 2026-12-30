; SPDX-License-Identifier: Apache-2.0
; Keep byte transfer functions in binary32 even for the FP64 renderer.
declare float @llvm.fma.f32(float, float, float)

define internal float @srgb_gain(float %x) nounwind memory(none) {
entry:
  %p0 = call float @llvm.fma.f32(float %x, float f0xBC84BA3B, float f0x3F4151CE)
  %p1 = call float @llvm.fma.f32(float %x, float %p0, float f0x40004374)
  %p2 = call float @llvm.fma.f32(float %x, float %p1, float f0x3F43A69E)
  %p3 = call float @llvm.fma.f32(float %x, float %p2, float f0x3D0D7870)
  %p4 = call float @llvm.fma.f32(float %x, float %p3, float f0xBADC94FF)
  %q0 = call float @llvm.fma.f32(float %x, float f0x3F800000, float f0x3FF2D1AD)
  %q1 = call float @llvm.fma.f32(float %x, float %q0, float f0x3F1BC8E0)
  %q2 = call float @llvm.fma.f32(float %x, float %q1, float f0x3D0E042E)
  %q3 = call float @llvm.fma.f32(float %x, float %q2, float f0xB8378411)
  %q4 = call float @llvm.fma.f32(float %x, float %q3, float f0x34E05A44)
  %gain = fdiv float %p4, %q4
  ret float %gain
}

declare float @lml_half_to_f32(i16) nounwind memory(none)
declare i16 @lml_f32_to_half(float) nounwind memory(none)
declare i32 @llvm.umax.i32(i32, i32)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)

define internal float @read_linear(ptr captures(none) %pixels, i64 %i, i32 %fmt) nounwind memory(read) {
entry:
  %is.half = icmp eq i32 %fmt, 1
  br i1 %is.half, label %half.in, label %float.in
half.in:
  %hp = getelementptr i16, ptr %pixels, i64 %i
  %bits = load i16, ptr %hp, align 2
  %v = call float @lml_half_to_f32(i16 %bits)
  ret float %v
float.in:
  %fp = getelementptr float, ptr %pixels, i64 %i
  %value = load float, ptr %fp, align 4
  ret float %value
}

define internal void @write_work(ptr captures(none) %pixels, i64 %i, float %v) nounwind memory(argmem: write) {
entry:
  %fp = getelementptr float, ptr %pixels, i64 %i
  store float %v, ptr %fp, align 4
  ret void
}

define internal void @write_half(ptr captures(none) %pixels, i64 %i, float %v) nounwind memory(argmem: write) {
entry:
  %p = getelementptr i16, ptr %pixels, i64 %i
  %h = call i16 @lml_f32_to_half(float %v)
  store i16 %h, ptr %p, align 2
  ret void
}

; Image::FloatResizeUp uses binary32 for pixel centers and stores the
; filtered result of each axis in an f32 buffer.
define internal float @resize_center(i32 %i, i32 %old, i32 %new) nounwind memory(none) {
entry:
  %f = sitofp i32 %i to float
  %o = sitofp i32 %old to float
  %n = sitofp i32 %new to float
  %half = fadd float %f, 0.5
  %scaled = fmul float %half, %o
  %center = fdiv float %scaled, %n
  ret float %center
}

; The published levels never feed a later reduction.
define internal void @reduce_work(ptr captures(none) %work, i32 %w, i32 %h, i32 %nc) nounwind memory(argmem: readwrite) {
entry:
  %cols = lshr i32 %w, 1
  %rows = lshr i32 %h, 1
  %nw = call i32 @llvm.umax.i32(i32 %cols, i32 1)
  %nh = call i32 @llvm.umax.i32(i32 %rows, i32 1)
  %x.new = zext i32 %nw to i64
  %y.new = zext i32 %nh to i64
  %width = zext i32 %w to i64
  %channels = zext i32 %nc to i64
  %stride = mul i64 %width, %channels
  %x.single = icmp eq i32 %w, 1
  %y.single = icmp eq i32 %h, 1
  %dx = select i1 %x.single, i64 0, i64 %channels
  %dy = select i1 %y.single, i64 0, i64 %stride
  br label %row
row:
  %y = phi i64 [ 0, %entry ], [ %yn, %endrow ]
  %row.in = mul i64 %y, %dy
  %row.out = mul i64 %y, %x.new
  br label %pixel
pixel:
  %x = phi i64 [ 0, %row ], [ %xn, %endpixel ]
  %col.in = mul i64 %x, %dx
  %src0 = add i64 %row.in, %col.in
  %src = shl i64 %src0, 1
  %dst0 = add i64 %row.out, %x
  %dst = mul i64 %dst0, %channels
  br label %channel
channel:
  %c = phi i64 [ 0, %pixel ], [ %cn, %channel ]
  %ai = add i64 %src, %c
  %bi = add i64 %ai, %dx
  %ci = add i64 %ai, %dy
  %di = add i64 %bi, %dy
  %ap = getelementptr float, ptr %work, i64 %ai
  %bp = getelementptr float, ptr %work, i64 %bi
  %cp = getelementptr float, ptr %work, i64 %ci
  %dp = getelementptr float, ptr %work, i64 %di
  %a = load float, ptr %ap, align 4
  %b = load float, ptr %bp, align 4
  %v = load float, ptr %cp, align 4
  %d = load float, ptr %dp, align 4
  %ab = fadd float %a, %b
  %abc = fadd float %ab, %v
  %sum = fadd float %abc, %d
  %average = fmul float %sum, 0.25
  %out = add i64 %dst, %c
  call void @write_work(ptr %work, i64 %out, float %average)
  %cn = add i64 %c, 1
  %cmore = icmp ult i64 %cn, %channels
  br i1 %cmore, label %channel, label %endpixel
endpixel:
  %xn = add i64 %x, 1
  %xmore = icmp ult i64 %xn, %x.new
  br i1 %xmore, label %pixel, label %endrow
endrow:
  %yn = add i64 %y, 1
  %ymore = icmp ult i64 %yn, %y.new
  br i1 %ymore, label %row, label %done
done:
  ret void
}

define internal void @publish_half(ptr captures(none) %dst, ptr captures(none) %work, i64 %size) nounwind memory(argmem: readwrite) {
entry:
  br label %channel
channel:
  %i = phi i64 [ 0, %entry ], [ %next, %channel ]
  %src = getelementptr float, ptr %work, i64 %i
  %v = load float, ptr %src, align 4
  %bits = call i16 @lml_f32_to_half(float %v)
  %out = getelementptr i16, ptr %dst, i64 %i
  store i16 %bits, ptr %out, align 2
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %size
  br i1 %more, label %channel, label %done
done:
  ret void
}

; Renderer precision
declare float @llvm.sqrt.f32(float)

define dso_local float @pbrt_encode_srgb(float %v) nounwind memory(none) {
entry:
  %positive = fcmp ogt float %v, 0.0
  br i1 %positive, label %high, label %zero
zero:
  ret float 0.0
high:
  %at.white = fcmp oge float %v, 1.0
  br i1 %at.white, label %one, label %curve
one:
  ret float 1.0
curve:
  %linear = fcmp ole float %v, f0x3B4D2E1C
  br i1 %linear, label %toe, label %poly
toe:
  %lo = fmul float %v, f0x414EB852
  ret float %lo
poly:
  %root = call float @llvm.sqrt.f32(float %v)
  %gain = call float @srgb_gain(float %root)
  %encoded = fmul float %gain, %v
  ret float %encoded
}

; Canonical renderer byte-transfer table, rounded to the selected precision.
@byte_srgb = private unnamed_addr constant [256 x float] [
    float f0x00000000, float f0x399F22B4, float f0x3A1F22B4, float f0x3A6EB40E, float f0x3A9F22B4, float f0x3AC6EB61, float f0x3AEEB40E, float f0x3B0B3E5D, float f0x3B1F22B4,
    float f0x3B33070B, float f0x3B46EB61, float f0x3B5B518D, float f0x3B70F18D, float f0x3B83E1C6, float f0x3B8FE616, float f0x3B9C87FD, float f0x3BA9C9B7, float f0x3BB7AD6F,
    float f0x3BC63549, float f0x3BD56361, float f0x3BE539C1, float f0x3BF5BA70, float f0x3C0373B5, float f0x3C0C6152, float f0x3C15A703, float f0x3C1F45BE, float f0x3C293E6B,
    float f0x3C3391F7, float f0x3C3E4149, float f0x3C494D43, float f0x3C54B6C7, float f0x3C607EB1, float f0x3C6CA5DF, float f0x3C792D22, float f0x3C830AA8, float f0x3C89AF9F,
    float f0x3C9085DB, float f0x3C978DC5, float f0x3C9EC7C2, float f0x3CA63433, float f0x3CADD37D, float f0x3CB5A601, float f0x3CBDAC20, float f0x3CC5E639, float f0x3CCE54AB,
    float f0x3CD6F7D5, float f0x3CDFD010, float f0x3CE8DDB9, float f0x3CF2212C, float f0x3CFB9AC1, float f0x3D02A569, float f0x3D0798DC, float f0x3D0CA7E6, float f0x3D11D2AF,
    float f0x3D171963, float f0x3D1C7C2E, float f0x3D21FB3C, float f0x3D2796B2, float f0x3D2D4EBB, float f0x3D332380, float f0x3D39152B, float f0x3D3F23E3, float f0x3D454FD1,
    float f0x3D4B991C, float f0x3D51FFEF, float f0x3D58846A, float f0x3D5F26B7, float f0x3D65E6FE, float f0x3D6CC564, float f0x3D73C20F, float f0x3D7ADD29, float f0x3D810B67,
    float f0x3D84B795, float f0x3D887330, float f0x3D8C3E4A, float f0x3D9018F6, float f0x3D940345, float f0x3D97FD4A, float f0x3D9C0716, float f0x3DA020BB, float f0x3DA44A4B,
    float f0x3DA883D7, float f0x3DACCD70, float f0x3DB12728, float f0x3DB59112, float f0x3DBA0B3B, float f0x3DBE95B5, float f0x3DC33092, float f0x3DC7DBE2, float f0x3DCC97B6,
    float f0x3DD1641F, float f0x3DD6412C, float f0x3DDB2EEF, float f0x3DE02D77, float f0x3DE53CD5, float f0x3DEA5D19, float f0x3DEF8E52, float f0x3DF4D091, float f0x3DFA23E8,
    float f0x3DFF8861, float f0x3E027F07, float f0x3E054280, float f0x3E080EA3, float f0x3E0AE378, float f0x3E0DC105, float f0x3E10A754, float f0x3E13966B, float f0x3E168E52,
    float f0x3E198F10, float f0x3E1C98AD, float f0x3E1FAB30, float f0x3E22C6A3, float f0x3E25EB09, float f0x3E29186C, float f0x3E2C4ED0, float f0x3E2F8E41, float f0x3E32D6C4,
    float f0x3E362861, float f0x3E39831E, float f0x3E3CE703, float f0x3E405416, float f0x3E43CA5F, float f0x3E4749E4, float f0x3E4AD2AE, float f0x3E4E64C2, float f0x3E520027,
    float f0x3E55A4E6, float f0x3E595303, float f0x3E5D0A8B, float f0x3E60CB7C, float f0x3E6495E0, float f0x3E6869BF, float f0x3E6C4720, float f0x3E702E0C, float f0x3E741E84,
    float f0x3E781890, float f0x3E7C1C38, float f0x3E8014C2, float f0x3E82203C, float f0x3E84308D, float f0x3E8645BA, float f0x3E885FC5, float f0x3E8A7EB2, float f0x3E8CA283,
    float f0x3E8ECB3D, float f0x3E90F8E1, float f0x3E932B74, float f0x3E9562F8, float f0x3E979F71, float f0x3E99E0E2, float f0x3E9C274E, float f0x3E9E72B7, float f0x3EA0C322,
    float f0x3EA31892, float f0x3EA57308, float f0x3EA7D289, float f0x3EAA3718, float f0x3EACA0B7, float f0x3EAF0F69, float f0x3EB18333, float f0x3EB3FC18, float f0x3EB67A18,
    float f0x3EB8FD37, float f0x3EBB8579, float f0x3EBE12E1, float f0x3EC0A571, float f0x3EC33D2D, float f0x3EC5DA17, float f0x3EC87C33, float f0x3ECB2383, float f0x3ECDD00B,
    float f0x3ED081CD, float f0x3ED338CC, float f0x3ED5F50B, float f0x3ED8B68D, float f0x3EDB7D54, float f0x3EDE4965, float f0x3EE11AC1, float f0x3EE3F16B, float f0x3EE6CD67,
    float f0x3EE9AEB6, float f0x3EEC955D, float f0x3EEF815D, float f0x3EF272BA, float f0x3EF56976, float f0x3EF86594, float f0x3EFB6717, float f0x3EFE6E02, float f0x3F00BD2D,
    float f0x3F02460E, float f0x3F03D1A7, float f0x3F055FF9, float f0x3F06F106, float f0x3F0884CF, float f0x3F0A1B56, float f0x3F0BB49B, float f0x3F0D50A0, float f0x3F0EEF67,
    float f0x3F1090F1, float f0x3F12353E, float f0x3F13DC51, float f0x3F15862B, float f0x3F1732CD, float f0x3F18E239, float f0x3F1A946F, float f0x3F1C4971, float f0x3F1E0141,
    float f0x3F1FBBDF, float f0x3F21794E, float f0x3F23398E, float f0x3F24FCA0, float f0x3F26C286, float f0x3F288B41, float f0x3F2A56D3, float f0x3F2C253D, float f0x3F2DF680,
    float f0x3F2FCA9E, float f0x3F31A197, float f0x3F337B6C, float f0x3F355820, float f0x3F3737B3, float f0x3F391A26, float f0x3F3AFF7C, float f0x3F3CE7B5, float f0x3F3ED2D2,
    float f0x3F40C0D4, float f0x3F42B1BE, float f0x3F44A590, float f0x3F469C4B, float f0x3F4895F1, float f0x3F4A9282, float f0x3F4C9201, float f0x3F4E946E, float f0x3F5099CB,
    float f0x3F52A218, float f0x3F54AD57, float f0x3F56BB8A, float f0x3F58CCB0, float f0x3F5AE0CD, float f0x3F5CF7E0, float f0x3F5F11EC, float f0x3F612EEE, float f0x3F634EEF,
    float f0x3F6571E9, float f0x3F6797E3, float f0x3F69C0D6, float f0x3F6BECCD, float f0x3F6E1BBF, float f0x3F704DB8, float f0x3F7282AF, float f0x3F74BAAE, float f0x3F76F5AE,
    float f0x3F7933B9, float f0x3F7B74C6, float f0x3F7DB8E0, float f0x3F800000
], align 16

%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }

declare i32 @lml_img_remap_coords(i32, i32, i32, i32, i32, ptr, ptr) nounwind memory(argmem: write)
declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare float @llvm.round.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_cpu_logf(float) nounwind memory(none)
declare <4 x float> @pbrt_ewa(ptr, float, float, float, float, float, float, i1) nounwind memory(read)

; Every finished level retains the original storage format. Gamma and
; sRGB byte lookups are in renderer precision, alpha is always linear.
define internal float @tex_decode(ptr captures(none) %px, i64 %index, i32 %fmt, ptr captures(address_is_null) %lut) nounwind memory(read) {
entry:
  %u8 = icmp eq i32 %fmt, 0
  br i1 %u8, label %byte, label %floating
floating:
  %source = call float @read_linear(ptr %px, i64 %index, i32 %fmt)
  ret float %source
byte:
  %bp = getelementptr i8, ptr %px, i64 %index
  %b = load i8, ptr %bp, align 1
  %plain = icmp eq ptr %lut, null
  br i1 %plain, label %linear, label %color
linear:
  %v = uitofp i8 %b to float
  %l = fdiv float %v, 255.0
  ret float %l
color:
  %slot = zext i8 %b to i64
  %p = getelementptr float, ptr %lut, i64 %slot
  %c = load float, ptr %p, align 4
  ret float %c
}

define internal i64 @pixel_index(ptr captures(none) %img, i32 %x, i32 %y, i32 %wrap) nounwind memory(read) {
entry:
  %xp = alloca i32, align 4
  %yp = alloca i32, align 4
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %width = load i32, ptr %img, align 4
  %height = load i32, ptr %hp, align 4
  %in.x = icmp ult i32 %x, %width
  %in.y = icmp ult i32 %y, %height
  %inside = and i1 %in.x, %in.y
  br i1 %inside, label %index, label %outside
outside:
  %r = call i32 @lml_img_remap_coords(i32 %x, i32 %y, i32 %width, i32 %height, i32 %wrap, ptr %xp, ptr %yp)
  %mapped = icmp ne i32 %r, 0
  br i1 %mapped, label %wrapped, label %black
wrapped:
  %wx = load i32, ptr %xp, align 4
  %wy = load i32, ptr %yp, align 4
  br label %index
index:
  %ix = phi i32 [ %x, %entry ], [ %wx, %wrapped ]
  %iy = phi i32 [ %y, %entry ], [ %wy, %wrapped ]
  %i = zext i32 %ix to i64
  %j = zext i32 %iy to i64
  %w = zext i32 %width to i64
  %row = mul i64 %j, %w
  %pixel = add i64 %row, %i
  ret i64 %pixel
black:
  ret i64 -1
}

define internal ptr @color_table(ptr captures(none) %img, ptr %custom) nounwind memory(read) {
entry:
  %ep = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 4
  %encoding = load i32, ptr %ep, align 4
  %srgb = icmp eq i32 %encoding, 1
  %standard = select i1 %srgb, ptr @byte_srgb, ptr null
  %has.gamma = icmp ne ptr %custom, null
  %lut = select i1 %has.gamma, ptr %custom, ptr %standard
  ret ptr %lut
}

define dso_local float @pbrt_texture_channel(ptr captures(address_is_null) %img, i32 %x, i32 %y, i32 %c, i32 %wrap) nounwind memory(read) {
entry:
  %valid = icmp ne ptr %img, null
  br i1 %valid, label %source, label %black
source:
  %ncp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %nc = load i32, ptr %ncp, align 4
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %px = load ptr, ptr %pp, align 8
  %has = icmp ne ptr %px, null
  %channel = icmp ult i32 %c, %nc
  %ok = and i1 %has, %channel
  br i1 %ok, label %locate, label %black
locate:
  %index = call i64 @pixel_index(ptr %img, i32 %x, i32 %y, i32 %wrap)
  %found = icmp sge i64 %index, 0
  br i1 %found, label %read, label %black
read:
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %fmt = load i32, ptr %fp, align 4
  %lut = call ptr @color_table(ptr %img, ptr null)
  %end = add i32 %c, 1
  %last = icmp eq i32 %end, %nc
  %ya = icmp eq i32 %nc, 2
  %rgba = icmp eq i32 %nc, 4
  %with.alpha = or i1 %ya, %rgba
  %alpha = and i1 %last, %with.alpha
  %map = select i1 %alpha, ptr null, ptr %lut
  %stride = zext i32 %nc to i64
  %k = zext i32 %c to i64
  %offset = mul i64 %index, %stride
  %slot = add i64 %offset, %k
  %v = call float @tex_decode(ptr %px, i64 %slot, i32 %fmt, ptr %map)
  ret float %v
black:
  ret float 0.0
}

; The fourth lane is one for every tap, including black outside the image.
define dso_local <4 x float> @pbrt_texture_texel(ptr captures(none) %img, ptr %table, i32 %wrap, i32 %x, i32 %y, i1 %scalar) nounwind memory(read) {
entry:
  %index = call i64 @pixel_index(ptr %img, i32 %x, i32 %y, i32 %wrap)
  %found = icmp sge i64 %index, 0
  br i1 %found, label %load, label %gray
load:
  %np = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %nc = load i32, ptr %np, align 4
  %fmt = load i32, ptr %fp, align 4
  %px = load ptr, ptr %pp, align 8
  %stride = zext i32 %nc to i64
  %off = mul i64 %index, %stride
  %ya = icmp eq i32 %nc, 2
  %rgba = icmp eq i32 %nc, 4
  %has.alpha = or i1 %ya, %rgba
  %alpha = and i1 %scalar, %has.alpha
  br i1 %alpha, label %opacity, label %red
opacity:
  %next = add i64 %off, %stride
  %last = sub i64 %next, 1
  %a = call float @tex_decode(ptr %px, i64 %last, i32 %fmt, ptr null)
  br label %gray
red:
  %lut = call ptr @color_table(ptr %img, ptr %table)
  %r = call float @tex_decode(ptr %px, i64 %off, i32 %fmt, ptr %lut)
  %multi = icmp sge i32 %nc, 3
  br i1 %multi, label %rgb, label %gray
rgb:
  %gi = add i64 %off, 1
  %bi = add i64 %off, 2
  %g = call float @tex_decode(ptr %px, i64 %gi, i32 %fmt, ptr %lut)
  %b = call float @tex_decode(ptr %px, i64 %bi, i32 %fmt, ptr %lut)
  br i1 %scalar, label %mean, label %color
mean:
  %rg = fadd float %r, %g
  %sum = fadd float %rg, %b
  %avg = fdiv float %sum, 3.0
  br label %gray
gray:
  %v = phi float [ 0.0, %entry ], [ %a, %opacity ], [ %r, %red ], [ %avg, %mean ]
  %splat = insertelement <4 x float> poison, float %v, i64 0
  %all = shufflevector <4 x float> %splat, <4 x float> poison, <4 x i32> zeroinitializer
  %one = insertelement <4 x float> %all, float 1.0, i64 3
  ret <4 x float> %one
color:
  %c0 = insertelement <4 x float> poison, float %r, i64 0
  %c1 = insertelement <4 x float> %c0, float %g, i64 1
  %c2 = insertelement <4 x float> %c1, float %b, i64 2
  %c3 = insertelement <4 x float> %c2, float 1.0, i64 3
  ret <4 x float> %c3
}

define internal <4 x float> @weight4(<4 x float> %v, float %w) nounwind memory(none) {
entry:
  %one = insertelement <4 x float> poison, float %w, i64 0
  %all = shufflevector <4 x float> %one, <4 x float> poison, <4 x i32> zeroinitializer
  %result = fmul <4 x float> %all, %v
  ret <4 x float> %result
}

define dso_local <4 x float> @pbrt_texture_blend(<4 x float> %a, <4 x float> %b, float %fraction) nounwind memory(none) {
entry:
  %inverse = fsub float 1.0, %fraction
  %lo = call <4 x float> @weight4(<4 x float> %a, float %inverse)
  %hi = call <4 x float> @weight4(<4 x float> %b, float %fraction)
  %result = fadd <4 x float> %lo, %hi
  ret <4 x float> %result
}

define dso_local <4 x float> @pbrt_texture_bilerp(ptr captures(address_is_null) %img, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t) nounwind memory(read) {
entry:
  %present = icmp ne ptr %img, null
  br i1 %present, label %coords, label %black
coords:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %np = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %wi = load i32, ptr %img, align 4
  %hi = load i32, ptr %hp, align 4
  %nc = load i32, ptr %np, align 4
  %w = sitofp i32 %wi to float
  %h = sitofp i32 %hi to float
  %sv = fmul float %s, %w
  %tv = fmul float %t, %h
  %u = fsub float %sv, 0.5
  %v = fsub float %tv, 0.5
  %ax = call float @llvm.fabs.f32(float %u)
  %ay = call float @llvm.fabs.f32(float %v)
  %xok = fcmp olt float %ax, 2147483648.0
  %yok = fcmp olt float %ay, 2147483648.0
  %valid = and i1 %xok, %yok
  br i1 %valid, label %filter, label %black
black:
  ret <4 x float> zeroinitializer
filter:
  %fx = call float @llvm.floor.f32(float %u)
  %fy = call float @llvm.floor.f32(float %v)
  %x = fptosi float %fx to i32
  %y = fptosi float %fy to i32
  %xn = add i32 %x, 1
  %yn = add i32 %y, 1
  %du = fsub float %u, %fx
  %dv = fsub float %v, %fy
  %su = fsub float 1.0, %du
  %svv = fsub float 1.0, %dv
  %w0 = fmul float %su, %svv
  %w1 = fmul float %du, %svv
  %w2 = fmul float %su, %dv
  %w3 = fmul float %du, %dv
  ; RGB means are computed after bilinear interpolation, unlike EWA.
  %rgb = icmp eq i32 %nc, 3
  %mean = and i1 %rgb, %scalar
  %other = xor i1 %rgb, true
  %single = and i1 %other, %scalar
  %a = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %x, i32 %y, i1 %single)
  %b = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %xn, i32 %y, i1 %single)
  %c = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %x, i32 %yn, i1 %single)
  %d = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %xn, i32 %yn, i1 %single)
  %p0 = call <4 x float> @weight4(<4 x float> %a, float %w0)
  %p1 = call <4 x float> @weight4(<4 x float> %b, float %w1)
  %p2 = call <4 x float> @weight4(<4 x float> %c, float %w2)
  %p3 = call <4 x float> @weight4(<4 x float> %d, float %w3)
  %lo = fadd <4 x float> %p0, %p1
  %mid = fadd <4 x float> %lo, %p2
  %all = fadd <4 x float> %mid, %p3
  br i1 %mean, label %average, label %done
average:
  %red = extractelement <4 x float> %all, i64 0
  %green = extractelement <4 x float> %all, i64 1
  %blue = extractelement <4 x float> %all, i64 2
  %rg = fadd float %red, %green
  %sum = fadd float %rg, %blue
  %avg = fdiv float %sum, 3.0
  %first = insertelement <4 x float> poison, float %avg, i64 0
  %gray = shufflevector <4 x float> %first, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %gray
done:
  ret <4 x float> %all
}

define dso_local <4 x float> @pbrt_texture_filter(ptr captures(address_is_null) %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 %scalar, i1 %force) nounwind memory(read) {
entry:
  %present = icmp ne ptr %mm, null
  br i1 %present, label %validate, label %empty
validate:
  %lp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 4
  %levels = load ptr, ptr %lp, align 8
  %n = load i32, ptr %mm, align 4
  %nonnull = icmp ne ptr %levels, null
  %many = icmp sgt i32 %n, 0
  %ok = and i1 %nonnull, %many
  br i1 %ok, label %choose, label %empty
empty:
  ret <4 x float> zeroinitializer
choose:
  %mp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 2
  %mode = load i32, ptr %mp, align 4
  %anisotropic = icmp eq i32 %mode, 3
  %ewa = or i1 %force, %anisotropic
  br i1 %ewa, label %ellipse, label %isotropic
ellipse:
  %ellipse.value = call <4 x float> @pbrt_ewa(ptr %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 %scalar)
  ret <4 x float> %ellipse.value
isotropic:
  %wp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 1
  %wrap = load i32, ptr %wp, align 4
  %metadata = getelementptr %struct.LmlImage, ptr %levels, i32 %n
  %lutp = getelementptr i8, ptr %metadata, i64 8
  %lut = load ptr, ptr %lutp, align 8
  %asx = call float @llvm.fabs.f32(float %sx)
  %atx = call float @llvm.fabs.f32(float %tx)
  %asy = call float @llvm.fabs.f32(float %sy)
  %aty = call float @llvm.fabs.f32(float %ty)
  %dx = call float @llvm.maxnum.f32(float %asx, float %atx)
  %dy = call float @llvm.maxnum.f32(float %asy, float %aty)
  %span = call float @llvm.maxnum.f32(float %dx, float %dy)
  %diam = fmul float %span, 2.0
  %width = call float @llvm.maxnum.f32(float %diam, float f0x322BCC77)
  %ln = call float @pbrt_cpu_logf(float %width)
  %log = fmul float %ln, f0x3FB8AA3B
  %last = sub i32 %n, 1
  %bias = sitofp i32 %last to float
  %lod = fadd float %bias, %log
  %coarse = fcmp oge float %lod, %bias
  br i1 %coarse, label %top, label %lookup
top:
  %highest = getelementptr %struct.LmlImage, ptr %levels, i32 %last
  %result = call <4 x float> @pbrt_texture_texel(ptr %highest, ptr %lut, i32 %wrap, i32 0, i32 0, i1 %scalar)
  ret <4 x float> %result
lookup:
  %level = call float @llvm.maxnum.f32(float %lod, float 0.0)
  %idx = fptoui float %level to i32
  %img = getelementptr %struct.LmlImage, ptr %levels, i32 %idx
  %point = icmp eq i32 %mode, 0
  br i1 %point, label %nearest, label %linear
nearest:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %wi = load i32, ptr %img, align 4
  %hi = load i32, ptr %hp, align 4
  %w = sitofp i32 %wi to float
  %h = sitofp i32 %hi to float
  %ss = fmul float %s, %w
  %tt = fmul float %t, %h
  %xx = fsub float %ss, 0.5
  %yy = fsub float %tt, 0.5
  %x0 = call float @llvm.round.f32(float %xx)
  %y0 = call float @llvm.round.f32(float %yy)
  %ax = call float @llvm.fabs.f32(float %x0)
  %ay = call float @llvm.fabs.f32(float %y0)
  %xok = fcmp olt float %ax, 2147483648.0
  %yok = fcmp olt float %ay, 2147483648.0
  %finite = and i1 %xok, %yok
  br i1 %finite, label %sample, label %empty
sample:
  %x = fptosi float %x0 to i32
  %y = fptosi float %y0 to i32
  %value = call <4 x float> @pbrt_texture_texel(ptr %img, ptr %lut, i32 %wrap, i32 %x, i32 %y, i1 %scalar)
  ret <4 x float> %value
linear:
  %a = call <4 x float> @pbrt_texture_bilerp(ptr %img, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t)
  %trilinear = icmp eq i32 %mode, 2
  %positive = fcmp ogt float %lod, 0.0
  %blend = and i1 %trilinear, %positive
  br i1 %blend, label %trilin, label %single
single:
  ret <4 x float> %a
trilin:
  %next = getelementptr %struct.LmlImage, ptr %img, i64 1
  %b = call <4 x float> @pbrt_texture_bilerp(ptr %next, ptr %lut, i32 %wrap, i1 %scalar, float %s, float %t)
  %base = uitofp i32 %idx to float
  %frac = fsub float %lod, %base
  %both = call <4 x float> @pbrt_texture_blend(<4 x float> %a, <4 x float> %b, float %frac)
  ret <4 x float> %both
}

%struct.Tap = type { i32, [4 x float] }

declare ptr @lml_alloc(i64)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare float @pbrt_cpu_sinf(float) nounwind memory(none)

define internal float @texture_sinc(float %v) nounwind memory(none) {
entry:
  %x = fmul float %v, f0x40490FDB
  %xx = fmul float %x, %x
  %diff = fsub float 1.0, %xx
  %tiny = fcmp oeq float %diff, 1.0
  br i1 %tiny, label %unit, label %normal
unit:
  ret float 1.0
normal:
  %s = call float @pbrt_cpu_sinf(float %x)
  %r = fdiv float %s, %x
  ret float %r
}

define internal void @make_taps(ptr captures(none) %taps, i32 %old, i32 %new) nounwind memory(argmem: readwrite) {
entry:
  br label %item
item:
  %i = phi i32 [ 0, %entry ], [ %next, %end ]
  %tap = getelementptr %struct.Tap, ptr %taps, i32 %i
  %center = call float @resize_center(i32 %i, i32 %old, i32 %new)
  %left = fsub float %center, 2.0
  %edge = fadd float %left, 0.5
  %floor = call float @llvm.floor.f32(float %edge)
  %first = fptosi float %floor to i32
  store i32 %first, ptr %tap, align 4
  br label %weight
weight:
  %j = phi i32 [ 0, %item ], [ %jn, %weight ]
  %sum = phi float [ 0.0, %item ], [ %acc, %weight ]
  %idx = add i32 %first, %j
  %pos = call float @resize_center(i32 %idx, i32 1, i32 1)
  %x = fsub float %pos, %center
  %half.x = fmul float %x, 0.5
  %a = call float @texture_sinc(float %x)
  %b = call float @texture_sinc(float %half.x)
  %v = fmul float %a, %b
  %abs = call float @llvm.fabs.f32(float %x)
  %inside = fcmp ole float %abs, 2.0
  %w = select i1 %inside, float %v, float 0.0
  %p = getelementptr %struct.Tap, ptr %tap, i64 0, i32 1, i32 %j
  store float %w, ptr %p, align 4
  %acc = fadd float %sum, %w
  %jn = add i32 %j, 1
  %more = icmp ult i32 %jn, 4
  br i1 %more, label %weight, label %normalize
normalize:
  %inv = fdiv float 1.0, %acc
  br label %scale
scale:
  %k = phi i32 [ 0, %normalize ], [ %kn, %scale ]
  %wp = getelementptr %struct.Tap, ptr %tap, i64 0, i32 1, i32 %k
  %value = load float, ptr %wp, align 4
  %normalized = fmul float %value, %inv
  store float %normalized, ptr %wp, align 4
  %kn = add i32 %k, 1
  %again = icmp ult i32 %kn, 4
  br i1 %again, label %scale, label %end
end:
  %next = add i32 %i, 1
  %later = icmp ult i32 %next, %new
  br i1 %later, label %item, label %done
done:
  ret void
}

define internal i32 @axis_wrap(i32 %x, i32 %width, i32 %mode) nounwind memory(none) {
entry:
  %inside = icmp ult i32 %x, %width
  br i1 %inside, label %unchanged, label %outside
unchanged:
  ret i32 %x
outside:
  switch i32 %mode, label %clamp [ i32 0, label %black
                                   i32 2, label %repeat ]
black:
  ret i32 -1
repeat:
  %m = srem i32 %x, %width
  %neg = icmp slt i32 %m, 0
  %sum = add i32 %m, %width
  %r = select i1 %neg, i32 %sum, i32 %m
  ret i32 %r
clamp:
  %negative = icmp slt i32 %x, 0
  %end = sub i32 %width, 1
  %c = select i1 %negative, i32 0, i32 %end
  ret i32 %c
}

define internal void @resize_pass(ptr %src, ptr %dst, ptr %taps, i32 %width, i32 %height, i32 %nc, i32 %wrap, i32 %target, i1 %horizontal) nounwind {
entry:
  %old = select i1 %horizontal, i32 %width, i32 %height
  %out.w = select i1 %horizontal, i32 %target, i32 %width
  %out.h = select i1 %horizontal, i32 %height, i32 %target
  %ow = zext i32 %out.w to i64
  %sw = zext i32 %width to i64
  %channels = zext i32 %nc to i64
  call void @make_taps(ptr %taps, i32 %old, i32 %target)
  br label %row
row:
  %y = phi i32 [ 0, %entry ], [ %yn, %endrow ]
  %y64 = zext i32 %y to i64
  %out.row = mul i64 %y64, %ow
  br label %pixel
pixel:
  %x = phi i32 [ 0, %row ], [ %xn, %endpixel ]
  %x64 = zext i32 %x to i64
  %out.pos = add i64 %out.row, %x64
  %out = mul i64 %out.pos, %channels
  %which = select i1 %horizontal, i32 %x, i32 %y
  %tap = getelementptr %struct.Tap, ptr %taps, i32 %which
  %first = load i32, ptr %tap, align 4
  br label %channel
channel:
  %c = phi i64 [ 0, %pixel ], [ %cn, %publish ]
  br label %sample
sample:
  %j = phi i32 [ 0, %channel ], [ %jn, %next ]
  %sum = phi float [ 0.0, %channel ], [ %acc, %next ]
  %coord = add i32 %first, %j
  %mapped = call i32 @axis_wrap(i32 %coord, i32 %old, i32 %wrap)
  %valid = icmp sge i32 %mapped, 0
  br i1 %valid, label %read, label %next
read:
  %mv = zext i32 %mapped to i64
  %sx = select i1 %horizontal, i64 %mv, i64 %x64
  %sy = select i1 %horizontal, i64 %y64, i64 %mv
  %row.off = mul i64 %sy, %sw
  %src.pos = add i64 %row.off, %sx
  %off = mul i64 %src.pos, %channels
  %idx = add i64 %off, %c
  %input = call float @read_linear(ptr %src, i64 %idx, i32 2)
  %wp = getelementptr %struct.Tap, ptr %tap, i64 0, i32 1, i32 %j
  %weight = load float, ptr %wp, align 4
  %weighted = fmul float %weight, %input
  %updated = fadd float %sum, %weighted
  br label %next
next:
  %acc = phi float [ %sum, %sample ], [ %updated, %read ]
  %jn = add i32 %j, 1
  %more = icmp ult i32 %jn, 4
  br i1 %more, label %sample, label %publish
publish:
  %clamped = call float @llvm.maxnum.f32(float %acc, float 0.0)
  %v = select i1 %horizontal, float %acc, float %clamped
  %di = add i64 %out, %c
  call void @write_work(ptr %dst, i64 %di, float %v)
  %cn = add i64 %c, 1
  %cmore = icmp ult i64 %cn, %channels
  br i1 %cmore, label %channel, label %endpixel
endpixel:
  %xn = add i32 %x, 1
  %xmore = icmp ult i32 %xn, %out.w
  br i1 %xmore, label %pixel, label %endrow
endrow:
  %yn = add i32 %y, 1
  %ymore = icmp ult i32 %yn, %out.h
  br i1 %ymore, label %row, label %done
done:
  ret void
}

; Run both axes even when just one of them changes size.
define internal i1 @resize_up(ptr %work, i32 %sw, i32 %sh, i32 %nc, i32 %wrap, i32 %w, i32 %h) nounwind {
entry:
  %side = call i32 @llvm.umax.i32(i32 %w, i32 %h)
  %end = getelementptr %struct.Tap, ptr null, i32 %side
  %size = ptrtoint ptr %end to i64
  %taps = call ptr @lml_alloc(i64 %size)
  %w64 = zext i32 %w to i64
  %sh64 = zext i32 %sh to i64
  %ch = zext i32 %nc to i64
  %area = mul i64 %w64, %sh64
  %count = mul i64 %area, %ch
  %bytes = shl i64 %count, 2
  %tmp = call ptr @lml_alloc(i64 %bytes)
  %t = icmp ne ptr %taps, null
  %buf = icmp ne ptr %tmp, null
  %ok = and i1 %t, %buf
  br i1 %ok, label %filter, label %done
filter:
  call void @resize_pass(ptr %work, ptr %tmp, ptr %taps, i32 %sw, i32 %sh, i32 %nc, i32 %wrap, i32 %w, i1 true)
  call void @resize_pass(ptr %tmp, ptr %work, ptr %taps, i32 %w, i32 %sh, i32 %nc, i32 %wrap, i32 %h, i1 false)
  br label %done
done:
  call void @lml_free(ptr %tmp)
  call void @lml_free(ptr %taps)
  ret i1 %ok
}

declare float @pbrt_cpu_powf(float, float) nounwind memory(none)
declare i32 @lml_img_validate(ptr) nounwind memory(argmem: read)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_mipmap_free(ptr)
declare i32 @llvm.ctlz.i32(i32, i1 immarg)
declare i32 @llvm.umin.i32(i32, i32)

define internal i32 @pow2(i32 %x) nounwind memory(none) {
entry:
  %v = sub i32 %x, 1
  %zeros = call i32 @llvm.ctlz.i32(i32 %v, i1 false)
  %bits = sub i32 32, %zeros
  %n = shl i32 1, %bits
  ret i32 %n
}

; Scan the source, not the selected footprint. PNG16 may have a nonopaque
; source alpha that is already indistinguishable from 1 in half storage.
define internal i32 @texture_channels(ptr %src, i64 %pixels, i32 %nc, i32 %fmt, i1 %keep) nounwind memory(read) {
entry:
  %ya = icmp eq i32 %nc, 2
  %rgba = icmp eq i32 %nc, 4
  %alpha = or i1 %ya, %rgba
  %inspect = select i1 %keep, i1 false, i1 %alpha
  br i1 %inspect, label %start, label %full
start:
  %stride = zext i32 %nc to i64
  %last = sub i64 %stride, 1
  br label %check
check:
  %pixel = phi i64 [ 0, %start ], [ %next, %advance ]
  %row = mul i64 %pixel, %stride
  %slot = add i64 %row, %last
  %a = call float @tex_decode(ptr %src, i64 %slot, i32 %fmt, ptr null)
  %opaque = fcmp oeq float %a, 1.0
  br i1 %opaque, label %advance, label %full
advance:
  %next = add i64 %pixel, 1
  %more = icmp ult i64 %next, %pixels
  br i1 %more, label %check, label %drop
drop:
  %less = sub i32 %nc, 1
  ret i32 %less
full:
  ret i32 %nc
}

define internal void @gamma_tables(ptr %lut, ptr %inverse, float %gamma) nounwind memory(argmem: write) {
entry:
  %power = fdiv float 1.0, %gamma
  br label %decode
decode:
  %i = phi i32 [ 0, %entry ], [ %in, %decode ]
  %x = uitofp i32 %i to float
  %u = fdiv float %x, 255.0
  %v = call float @pbrt_cpu_powf(float %u, float %gamma)
  %p = getelementptr float, ptr %lut, i32 %i
  store float %v, ptr %p, align 4
  %in = add i32 %i, 1
  %more = icmp ult i32 %in, 256
  br i1 %more, label %decode, label %encode
encode:
  %j = phi i32 [ 0, %decode ], [ %jn, %encode ]
  %y = uitofp i32 %j to float
  %t = fdiv float %y, 1023.0
  %s = call float @pbrt_cpu_powf(float %t, float %power)
  %scaled = fmul float %s, 255.0
  %bias = fadd float %scaled, 0.5
  %b = fptoui float %bias to i8
  %q = getelementptr i8, ptr %inverse, i32 %j
  store i8 %b, ptr %q, align 1
  %jn = add i32 %j, 1
  %again = icmp ult i32 %jn, 1024
  br i1 %again, label %encode, label %done
done:
  ret void
}

define internal void @decode_base(ptr %work, ptr %px, i32 %src.nc, i32 %nc, i32 %fmt, ptr %lut, i64 %pixels) nounwind {
entry:
  %input = zext i32 %src.nc to i64
  %channels = zext i32 %nc to i64
  %ya = icmp eq i32 %nc, 2
  %rgba = icmp eq i32 %nc, 4
  %alpha = or i1 %ya, %rgba
  br label %pixel
pixel:
  %i = phi i64 [ 0, %entry ], [ %next, %advance ]
  %si = mul i64 %i, %input
  %di = mul i64 %i, %channels
  br label %channel
channel:
  %c = phi i64 [ 0, %pixel ], [ %cn, %channel ]
  %cn = add i64 %c, 1
  %last = icmp eq i64 %cn, %channels
  %opacity = and i1 %alpha, %last
  %map = select i1 %opacity, ptr null, ptr %lut
  %index = add i64 %si, %c
  %v = call float @tex_decode(ptr %px, i64 %index, i32 %fmt, ptr %map)
  %off = add i64 %di, %c
  call void @write_work(ptr %work, i64 %off, float %v)
  br i1 %last, label %advance, label %channel
advance:
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %pixels
  br i1 %more, label %pixel, label %done
done:
  ret void
}

define internal i8 @encode_byte(float %value, i1 %srgb, ptr %inverse) nounwind memory(read) {
entry:
  %positive = fcmp ogt float %value, 0.0
  br i1 %positive, label %check, label %black
black:
  ret i8 0
check:
  %saturated = fcmp oge float %value, 1.0
  br i1 %saturated, label %white, label %curve
white:
  ret i8 -1
curve:
  %custom = icmp ne ptr %inverse, null
  br i1 %custom, label %gamma, label %standard
gamma:
  %scaled = fmul float %value, 1023.0
  %index = fptoui float %scaled to i32
  %ptr = getelementptr i8, ptr %inverse, i32 %index
  %byte = load i8, ptr %ptr, align 1
  ret i8 %byte
standard:
  br i1 %srgb, label %encode, label %linear
encode:
  %encoded = call float @pbrt_encode_srgb(float %value)
  %u = fmul float %encoded, 255.0
  %wide = fpext float %u to double
  %round = fadd double %wide, 0.5
  %result = fptoui double %round to i8
  ret i8 %result
linear:
  %v = fmul float %value, 255.0
  %biased = fadd float %v, 0.5
  %r = fptoui float %biased to i8
  ret i8 %r
}

; A goniometric source is measured in its own channels. Collapse RGB to
; the arithmetic mean, then round once into the original image format.
; Each output precedes the next unread pixel, so this is safe in place.
define dso_local void @pbrt_goniometric_map(ptr %img) nounwind {
entry:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %ep = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 4
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %bp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 7
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %nc = load i32, ptr %cp, align 4
  %pixels = load ptr, ptr %pp, align 8
  %rgb = icmp sge i32 %nc, 3
  %data = icmp ne ptr %pixels, null
  %pw = icmp sgt i32 %w, 0
  %ph = icmp sgt i32 %h, 0
  %valid = and i1 %pw, %ph
  %source = and i1 %rgb, %data
  %convert = and i1 %valid, %source
  br i1 %convert, label %init, label %done
init:
  %fmt = load i32, ptr %fp, align 4
  %enc = load i32, ptr %ep, align 4
  %srgb = icmp eq i32 %enc, 1
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %count = mul i64 %w64, %h64
  br label %loop
loop:
  %i = phi i64 [ 0, %init ], [ %next, %step ]
  %x64 = urem i64 %i, %w64
  %y64 = udiv i64 %i, %w64
  %x = trunc i64 %x64 to i32
  %y = trunc i64 %y64 to i32
  %r = call float @pbrt_texture_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %g = call float @pbrt_texture_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %b = call float @pbrt_texture_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %rg = fadd float %r, %g
  %sum = fadd float %rg, %b
  %mean = fdiv float %sum, 3.0
  switch i32 %fmt, label %byte [ i32 1, label %f16
                                  i32 2, label %f32 ]
byte:
  %value = call i8 @encode_byte(float %mean, i1 %srgb, ptr null)
  %dst = getelementptr i8, ptr %pixels, i64 %i
  store i8 %value, ptr %dst, align 1
  br label %step
f16:
  call void @write_half(ptr %pixels, i64 %i, float %mean)
  br label %step
f32:
  call void @write_work(ptr %pixels, i64 %i, float %mean)
  br label %step
step:
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %loop, label %publish
publish:
  %float = icmp eq i32 %fmt, 2
  %short = icmp eq i32 %fmt, 1
  %small = select i1 %short, i64 2, i64 1
  %width = select i1 %float, i64 4, i64 %small
  %bytes = mul i64 %count, %width
  store i64 %bytes, ptr %bp, align 8
  store i32 1, ptr %cp, align 4
  br label %done
done:
  ret void
}

define internal void @publish_level(ptr %img, ptr %work, ptr %original, i32 %src.nc, ptr %inverse) nounwind {
entry:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %np = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %ep = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 4
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %wi = load i32, ptr %img, align 4
  %hi = load i32, ptr %hp, align 4
  %nc = load i32, ptr %np, align 4
  %fmt = load i32, ptr %fp, align 4
  %enc = load i32, ptr %ep, align 4
  %px = load ptr, ptr %pp, align 8
  %w = zext i32 %wi to i64
  %h = zext i32 %hi to i64
  %channels = zext i32 %nc to i64
  %input = zext i32 %src.nc to i64
  %pixels = mul i64 %w, %h
  %size = mul i64 %pixels, %channels
  switch i32 %fmt, label %float.out [ i32 0, label %byte.out
                                       i32 1, label %half.out ]
float.out:
  %bytes = shl i64 %size, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %px, ptr %work, i64 %bytes, i1 false)
  ret void
half.out:
  call void @publish_half(ptr %px, ptr %work, i64 %size)
  ret void
byte.out:
  %raw = icmp ne ptr %original, null
  %same = icmp eq i32 %src.nc, %nc
  %verbatim = and i1 %raw, %same
  br i1 %verbatim, label %copy, label %start
copy:
  call void @llvm.memcpy.p0.p0.i64(ptr %px, ptr %original, i64 %size, i1 false)
  ret void
start:
  %srgb = icmp eq i32 %enc, 1
  %ya = icmp eq i32 %nc, 2
  %rgba = icmp eq i32 %nc, 4
  %alpha = or i1 %ya, %rgba
  br label %pixel
pixel:
  %i = phi i64 [ 0, %start ], [ %next, %advance ]
  %from = mul i64 %i, %input
  %to = mul i64 %i, %channels
  br label %channel
channel:
  %c = phi i64 [ 0, %pixel ], [ %cn, %store ]
  %cn = add i64 %c, 1
  %last = icmp eq i64 %cn, %channels
  %idx = add i64 %to, %c
  br i1 %raw, label %strip, label %encode
strip:
  %si = add i64 %from, %c
  %src = getelementptr i8, ptr %original, i64 %si
  %b = load i8, ptr %src, align 1
  br label %store
encode:
  %opacity = and i1 %alpha, %last
  %inv = select i1 %opacity, ptr null, ptr %inverse
  %color = select i1 %opacity, i1 false, i1 %srgb
  %value = call float @read_linear(ptr %work, i64 %idx, i32 2)
  %encoded = call i8 @encode_byte(float %value, i1 %color, ptr %inv)
  br label %store
store:
  %byte = phi i8 [ %b, %strip ], [ %encoded, %encode ]
  %p = getelementptr i8, ptr %px, i64 %idx
  store i8 %byte, ptr %p, align 1
  br i1 %last, label %advance, label %channel
advance:
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %pixels
  br i1 %more, label %pixel, label %done
done:
  ret void
}

; Keep the LML 24-byte owner and 40-byte image ABI. The descriptor allocation
; also owns a 16-byte trailer for full-precision anisotropy and the lookup
; pointer, followed by 256 renderer floats only for custom gamma.
define dso_local i32 @pbrt_texture_build(ptr %mm, ptr %src, i32 %wrap, i32 %mode, float %aniso, float %gamma, i1 %keep, i1 %collapse) nounwind {
entry:
  %inverse = alloca [1024 x i8], align 16
  %absent = icmp eq ptr %mm, null
  %alias = icmp eq ptr %src, %mm
  %bad = or i1 %absent, %alias
  br i1 %bad, label %fail, label %validate
validate:
  store %struct.LmlMIPMap zeroinitializer, ptr %mm, align 8
  %check = call i32 @lml_img_validate(ptr %src)
  %valid = icmp ne i32 %check, 0
  br i1 %valid, label %inspect, label %fail
inspect:
  %hp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 1
  %np = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 3
  %ep = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 4
  %cp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 5
  %pp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 6
  %sw = load i32, ptr %src, align 4
  %sh = load i32, ptr %hp, align 4
  %snc = load i32, ptr %np, align 4
  %fmt = load i32, ptr %fp, align 4
  %enc = load i32, ptr %ep, align 4
  %cs = load i32, ptr %cp, align 4
  %px = load ptr, ptr %pp, align 8
  %w.ok = icmp ule i32 %sw, 1073741824
  %h.ok = icmp ule i32 %sh, 1073741824
  %c.ok = icmp ule i32 %snc, 64
  %wh = and i1 %w.ok, %h.ok
  %good = and i1 %wh, %c.ok
  br i1 %good, label %sizes, label %fail
sizes:
  %sw64 = zext i32 %sw to i64
  %sh64 = zext i32 %sh to i64
  %pixels = mul i64 %sw64, %sh64
  %nc = call i32 @texture_channels(ptr %px, i64 %pixels, i32 %snc, i32 %fmt, i1 %keep)
  %w = call i32 @pow2(i32 %sw)
  %h = call i32 @pow2(i32 %sh)
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %channels = zext i32 %nc to i64
  %area = mul i64 %w64, %h64
  %limit = udiv i64 2305843009213693951, %channels
  %fits = icmp ule i64 %area, %limit
  br i1 %fits, label %scratch, label %fail
scratch:
  %size = mul i64 %area, %channels
  %bytes = shl i64 %size, 2
  %work = call ptr @lml_alloc(i64 %bytes)
  %has.work = icmp ne ptr %work, null
  br i1 %has.work, label %owner, label %fail
owner:
  %side = call i32 @llvm.umax.i32(i32 %w, i32 %h)
  %zeros = call i32 @llvm.ctlz.i32(i32 %side, i1 false)
  %count = sub i32 32, %zeros
  %last = sub i32 %count, 1
  %stored = select i1 %collapse, i32 1, i32 %count
  %end = getelementptr %struct.LmlImage, ptr null, i32 %stored
  %descriptors = ptrtoint ptr %end to i64
  %u8 = icmp eq i32 %fmt, 0
  %positive = fcmp ogt float %gamma, 0.0
  %custom = and i1 %positive, %u8
  %array.end = getelementptr float, ptr null, i64 256
  %table.size = ptrtoint ptr %array.end to i64
  %extra = select i1 %custom, i64 %table.size, i64 0
  %base = add i64 %descriptors, 16
  %allocation = add i64 %base, %extra
  %levels = call ptr @lml_alloc_zero(i64 %allocation)
  %owns = icmp ne ptr %levels, null
  br i1 %owns, label %prepare, label %abort
prepare:
  %wp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 1
  %mp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 2
  %ap = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 3
  %lp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 4
  store i32 %stored, ptr %mm, align 4
  store i32 %wrap, ptr %wp, align 4
  store i32 %mode, ptr %mp, align 4
  call void @write_work(ptr %ap, i64 0, float %aniso)
  store ptr %levels, ptr %lp, align 8
  %meta = getelementptr i8, ptr %levels, i64 %descriptors
  %map = getelementptr i8, ptr %meta, i64 8
  store float %aniso, ptr %meta, align 4
  %normal = call ptr @color_table(ptr %src, ptr null)
  br i1 %custom, label %transfer, label %decode
transfer:
  %private = getelementptr i8, ptr %meta, i64 16
  call void @gamma_tables(ptr %private, ptr %inverse, float %gamma)
  br label %decode
decode:
  %lut = phi ptr [ %private, %transfer ], [ %normal, %prepare ]
  %inv = select i1 %custom, ptr %inverse, ptr null
  store ptr %lut, ptr %map, align 8
  call void @decode_base(ptr %work, ptr %px, i32 %snc, i32 %nc, i32 %fmt, ptr %lut, i64 %pixels)
  %same.w = icmp eq i32 %sw, %w
  %same.h = icmp eq i32 %sh, %h
  %native = and i1 %same.w, %same.h
  br i1 %native, label %loop, label %resize
resize:
  %resized = call i1 @resize_up(ptr %work, i32 %sw, i32 %sh, i32 %nc, i32 %wrap, i32 %w, i32 %h)
  br i1 %resized, label %loop, label %abort
loop:
  %i = phi i32 [ 0, %decode ], [ 0, %resize ], [ %next, %reduce ]
  %wi = phi i32 [ %w, %decode ], [ %w, %resize ], [ %nw, %reduce ]
  %hi = phi i32 [ %h, %decode ], [ %h, %resize ], [ %nh, %reduce ]
  %final = icmp eq i32 %i, %last
  %skip = select i1 %final, i1 false, i1 %collapse
  br i1 %skip, label %reduce, label %init
init:
  %idx = select i1 %collapse, i32 0, i32 %i
  %img = getelementptr %struct.LmlImage, ptr %levels, i32 %idx
  %init.code = call i32 @lml_img_init(ptr %img, i32 %wi, i32 %hi, i32 %nc, i32 %fmt, i32 %enc)
  %ready = icmp ne i32 %init.code, 0
  br i1 %ready, label %publish, label %abort
publish:
  %color = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 5
  store i32 %cs, ptr %color, align 4
  %first = icmp eq i32 %i, 0
  %original = and i1 %first, %native
  %verbatim = select i1 %original, ptr %px, ptr null
  call void @publish_level(ptr %img, ptr %work, ptr %verbatim, i32 %snc, ptr %inv)
  br i1 %final, label %success, label %reduce
reduce:
  call void @reduce_work(ptr %work, i32 %wi, i32 %hi, i32 %nc)
  %half.w = lshr i32 %wi, 1
  %half.h = lshr i32 %hi, 1
  %nw = call i32 @llvm.umax.i32(i32 %half.w, i32 1)
  %nh = call i32 @llvm.umax.i32(i32 %half.h, i32 1)
  %next = add i32 %i, 1
  br label %loop
success:
  call void @lml_free(ptr %work)
  ret i32 1
abort:
  call void @lml_free(ptr %work)
  call void @lml_mipmap_free(ptr %mm)
  br label %fail
fail:
  ret i32 0
}
