; Named channels for GBufferFilm and SpectralFilm. OpenEXR v2 uncompressed
; scanlines, sorted by channel name. Only one row is resident at a time.
; The ordinary RGB codec remains in lml-ext/exr.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}

%struct.Bucket = type { double, double, double }
; Weight, albedo sums, position/dz/n/ns/uv, sample count, variance mean and S.
%struct.GPixel = type { double, [3 x double], [13 x float], i64, [3 x float], [3 x float] }

declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias captures(none) writeonly, ptr noalias captures(none), i64, i1 immarg)
declare double @llvm.roundeven.f64(double)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fabs.f32(float)
declare i32 @llvm.smax.i32(i32, i32)
declare float @pbrt_filter_integral(ptr) memory(read)
declare ptr @pbrt_colorspace_srgb() memory(none)
declare float @pbrt_film_render_time()

@magic = private unnamed_addr constant [24 x i8] c"v/1\01\02\00\00\00channels\00chlist\00"
@standard = private unnamed_addr constant [152 x i8] c"compression\00compression\00\01\00\00\00\00lineOrder\00lineOrder\00\01\00\00\00\00pixelAspectRatio\00float\00\04\00\00\00\00\00\80?screenWindowCenter\00v2f\00\08\00\00\00\00\00\00\00\00\00\00\00screenWindowWidth\00float\00\04\00\00\00\00\00\80?"
@specInfo = private unnamed_addr constant [73 x i8] c"spectralLayoutVersion\00string\00\03\00\00\001.0emissiveUnits\00string\00\0C\00\00\00W.m^-2.sr^-1"
@dataWindow = private unnamed_addr constant [21 x i8] c"dataWindow\00box2i\00\10\00\00\00"
@displayWindow = private unnamed_addr constant [24 x i8] c"displayWindow\00box2i\00\10\00\00\00"
@chromaticities = private unnamed_addr constant [34 x i8] c"chromaticities\00chromaticities\00 \00\00\00"
@renderTimeSeconds = private unnamed_addr constant [28 x i8] c"renderTimeSeconds\00float\00\04\00\00\00"
@c0 = private unnamed_addr constant [2 x i8] c"R\00"
@c1 = private unnamed_addr constant [2 x i8] c"G\00"
@c2 = private unnamed_addr constant [2 x i8] c"B\00"
@c3 = private unnamed_addr constant [9 x i8] c"Albedo.R\00"
@c4 = private unnamed_addr constant [9 x i8] c"Albedo.G\00"
@c5 = private unnamed_addr constant [9 x i8] c"Albedo.B\00"
@c6 = private unnamed_addr constant [4 x i8] c"P.X\00"
@c7 = private unnamed_addr constant [4 x i8] c"P.Y\00"
@c8 = private unnamed_addr constant [4 x i8] c"P.Z\00"
@c9 = private unnamed_addr constant [5 x i8] c"dzdx\00"
@c10 = private unnamed_addr constant [5 x i8] c"dzdy\00"
@c11 = private unnamed_addr constant [4 x i8] c"N.X\00"
@c12 = private unnamed_addr constant [4 x i8] c"N.Y\00"
@c13 = private unnamed_addr constant [4 x i8] c"N.Z\00"
@c14 = private unnamed_addr constant [5 x i8] c"Ns.X\00"
@c15 = private unnamed_addr constant [5 x i8] c"Ns.Y\00"
@c16 = private unnamed_addr constant [5 x i8] c"Ns.Z\00"
@c17 = private unnamed_addr constant [2 x i8] c"u\00"
@c18 = private unnamed_addr constant [2 x i8] c"v\00"
@c19 = private unnamed_addr constant [11 x i8] c"Variance.R\00"
@c20 = private unnamed_addr constant [11 x i8] c"Variance.G\00"
@c21 = private unnamed_addr constant [11 x i8] c"Variance.B\00"
@c22 = private unnamed_addr constant [19 x i8] c"RelativeVariance.R\00"
@c23 = private unnamed_addr constant [19 x i8] c"RelativeVariance.G\00"
@c24 = private unnamed_addr constant [19 x i8] c"RelativeVariance.B\00"

; File order -> logical channel. 0..2 RGB, 3..5 albedo, 6..18 geometry,
; 19..21 sample variance, 22..24 relative variance.
@gbOrder = private unnamed_addr constant [25 x i8] [i8 5, i8 4, i8 3, i8 2, i8 1, i8 11, i8 12, i8 13, i8 14, i8 15, i8 16, i8 6, i8 7, i8 8, i8 0, i8 24, i8 23, i8 22, i8 21, i8 20, i8 19, i8 9, i8 10, i8 17, i8 18]
@names = private unnamed_addr constant [25 x ptr] [ptr @c0, ptr @c1, ptr @c2, ptr @c3, ptr @c4, ptr @c5, ptr @c6, ptr @c7, ptr @c8, ptr @c9, ptr @c10, ptr @c11, ptr @c12, ptr @c13, ptr @c14, ptr @c15, ptr @c16, ptr @c17, ptr @c18, ptr @c19, ptr @c20, ptr @c21, ptr @c22, ptr @c23, ptr @c24]
@lengths = private unnamed_addr constant [25 x i8] [i8 2, i8 2, i8 2, i8 9, i8 9, i8 9, i8 4, i8 4, i8 4, i8 5, i8 5, i8 4, i8 4, i8 4, i8 5, i8 5, i8 5, i8 2, i8 2, i8 11, i8 11, i8 11, i8 19, i8 19, i8 19]

; Append an EXR attribute prefix or a complete constant attribute.
define internal ptr @append(ptr %dst, ptr %src, i64 %len) nounwind alwaysinline {
entry:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %len, i1 false)
  %next = getelementptr i8, ptr %dst, i64 %len
  ret ptr %next
}

define internal ptr @window(ptr %dst, i32 %x, i32 %y, i32 %w, i32 %h) nounwind {
entry:
  %right = add i32 %x, %w
  %bottom = add i32 %y, %h
  %x1 = sub i32 %right, 1
  %y1 = sub i32 %bottom, 1
  %v0 = insertelement <4 x i32> poison, i32 %x, i32 0
  %v1 = insertelement <4 x i32> %v0, i32 %y, i32 1
  %v2 = insertelement <4 x i32> %v1, i32 %x1, i32 2
  %v3 = insertelement <4 x i32> %v2, i32 %y1, i32 3
  store <4 x i32> %v3, ptr %dst, align 1
  %next = getelementptr i8, ptr %dst, i64 16
  ret ptr %next
}

; 360..830 nm: fixed-width S0.xxx,yyynm sorts in wavelength order.
define internal i32 @wavelength(ptr %dst, i32 %i, i32 %n, float %lo, float %hi) nounwind {
entry:
  %idx = uitofp i32 %i to float
  %nf = uitofp i32 %n to float
  %center = fadd float %idx, 0.5
  %t = fdiv float %center, %nf
  %s = fsub float 1.0, %t
  %l0 = fmul float %s, %lo
  %l1 = fmul float %t, %hi
  %lambda = fadd float %l0, %l1
  %d = fpext float %lambda to double
  %mm = fmul double %d, 1000.0
  %rounded = call double @llvm.roundeven.f64(double %mm)
  %value = fptoui double %rounded to i32
  store [13 x i8] c"S0.000,000nm\00", ptr %dst, align 1
  br label %loop
loop:
  %x = phi i32 [ %value, %entry ], [ %next, %loop ]
  %place = phi i64 [ 9, %entry ], [ %prev, %loop ]
  %digit = urem i32 %x, 10
  %ascii = add i32 %digit, 48
  %b = trunc i32 %ascii to i8
  %p = getelementptr i8, ptr %dst, i64 %place
  store i8 %b, ptr %p, align 1
  %next = udiv i32 %x, 10
  %comma = icmp eq i64 %place, 7
  %advance = select i1 %comma, i64 2, i64 1
  %prev = sub i64 %place, %advance
  %done = icmp eq i64 %place, 3
  br i1 %done, label %out, label %loop
out:
  ret i32 %value
}

define internal i32 @logical(i1 %gb, i32 %index) nounwind memory(none) alwaysinline {
entry:
  br i1 %gb, label %table, label %spectrum
table:
  %p = getelementptr [25 x i8], ptr @gbOrder, i64 0, i32 %index
  %v = load i8, ptr %p, align 1
  %ch = zext i8 %v to i32
  ret i32 %ch
spectrum:
  %rgb = icmp ult i32 %index, 3
  %rev = sub i32 2, %index
  %k = select i1 %rgb, i32 %rev, i32 %index
  ret i32 %k
}

define internal ptr @channel_list(ptr %start, i1 %gb, i32 %channels, i32 %format, float %lo, float %hi) nounwind {
entry:
  %n = sub i32 %channels, 3
  %names = getelementptr i8, ptr %start, i64 4
  %fields = insertelement <4 x i32> <i32 0, i32 0, i32 1, i32 1>, i32 %format, i32 0
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %j, %descriptor ]
  %ptr = phi ptr [ %names, %entry ], [ %next, %descriptor ]
  %prev = phi i32 [ 0, %entry ], [ %current, %descriptor ]
  %ch = call i32 @logical(i1 %gb, i32 %i)
  %is_rgb = icmp ult i32 %ch, 3
  %literal = or i1 %gb, %is_rgb
  br i1 %literal, label %lookup, label %spectral
lookup:
  %np = getelementptr [25 x ptr], ptr @names, i64 0, i32 %ch
  %lp = getelementptr [25 x i8], ptr @lengths, i64 0, i32 %ch
  %name = load ptr, ptr %np, align 8
  %len8 = load i8, ptr %lp, align 1
  %len = zext i8 %len8 to i64
  %after = call ptr @append(ptr %ptr, ptr %name, i64 %len)
  br label %descriptor
spectral:
  %bucket = sub i32 %ch, 3
  %lambda = call i32 @wavelength(ptr %ptr, i32 %bucket, i32 %n, float %lo, float %hi)
  %unique = icmp ugt i32 %lambda, %prev
  %after_nm = getelementptr i8, ptr %ptr, i64 13
  br i1 %unique, label %descriptor, label %invalid
descriptor:
  %current = phi i32 [ 0, %lookup ], [ %lambda, %spectral ]
  %d = phi ptr [ %after, %lookup ], [ %after_nm, %spectral ]
  store <4 x i32> %fields, ptr %d, align 1
  %next = getelementptr i8, ptr %d, i64 16
  %j = add i32 %i, 1
  %done = icmp eq i32 %j, %channels
  br i1 %done, label %finish, label %loop
finish:
  store i8 0, ptr %next, align 1
  %end = getelementptr i8, ptr %next, i64 1
  %begin = ptrtoint ptr %names to i64
  %offset = ptrtoint ptr %end to i64
  %bytes = sub i64 %offset, %begin
  %length = trunc i64 %bytes to i32
  store i32 %length, ptr %start, align 1
  ret ptr %end
invalid:
  ret ptr null
}

; The camera and splat terms have different units. Preserve pure splats.
define internal float @spectral_value(ptr %aux, i64 %pixel, i64 %buckets, i32 %ch, double %scale, double %denom) nounwind memory(argmem: read) {
entry:
  %base = mul i64 %pixel, %buckets
  %id = sub i32 %ch, 3
  %b = zext i32 %id to i64
  %i = add i64 %base, %b
  %p = getelementptr %struct.Bucket, ptr %aux, i64 %i
  %v = load %struct.Bucket, ptr %p, align 8
  %sum = extractvalue %struct.Bucket %v, 0
  %w = extractvalue %struct.Bucket %v, 1
  %splat = extractvalue %struct.Bucket %v, 2
  %s0 = fmul double %splat, %scale
  %s1 = fmul double %s0, 0x405AB6D760000000
  %nd = uitofp i64 %buckets to double
  %s2 = fmul double %s1, %nd
  %s3 = fdiv double %s2, %denom
  %c = fptrunc double %s3 to float
  %sampled = fcmp ogt double %w, 0.0
  br i1 %sampled, label %add, label %end
add:
  %mean = fdiv double %sum, %w
  %contrib = fpext float %c to double
  %total = fadd double %mean, %contrib
  %f = fptrunc double %total to float
  ret float %f
end:
  ret float %c
}

define internal float @gbuffer_value(ptr %aux, ptr %rgbw, i64 %pixel, i32 %ch) nounwind memory(argmem: read) {
entry:
  %p = getelementptr %struct.GPixel, ptr %aux, i64 %pixel
  %color = icmp ult i32 %ch, 6
  br i1 %color, label %albedo, label %other
albedo:
  %k = sub i32 %ch, 3
  %cp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 1, i32 %k
  %col = load double, ptr %cp, align 8
  %af = fptrunc double %col to float
  %wp = getelementptr [4 x double], ptr %rgbw, i64 %pixel, i32 3
  br label %mean
other:
  %geo = icmp ult i32 %ch, 19
  br i1 %geo, label %geometry, label %variance
geometry:
  %g = sub i32 %ch, 6
  %fp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 2, i32 %g
  %v = load float, ptr %fp, align 4
  %axis = sub i32 %ch, 11
  %normal = icmp ult i32 %axis, 6
  br i1 %normal, label %normalize, label %mean
mean:
  %value = phi float [ %af, %albedo ], [ %v, %geometry ]
  %weights = phi ptr [ %wp, %albedo ], [ %p, %geometry ]
  %wd = load double, ptr %weights, align 8
  %wf = fptrunc double %wd to float
  %nz = fcmp one float %wf, 0.0
  %den = select i1 %nz, float %wf, float 1.0
  %avg = fdiv float %value, %den
  ; v4 stores the magnitude of the filtered depth derivative, not the
  ; filtered magnitude of the individual samples.
  %dz_index = sub i32 %ch, 9
  %is_dz = icmp ult i32 %dz_index, 2
  %magnitude = call float @llvm.fabs.f32(float %avg)
  %out = select i1 %is_dz, float %magnitude, float %avg
  ret float %out
normalize:
  %shading = icmp uge i32 %ch, 14
  %base = select i1 %shading, i32 8, i32 5
  %np = getelementptr %struct.GPixel, ptr %p, i64 0, i32 2, i32 %base
  %n = load <3 x float>, ptr %np, align 4
  %sq = fmul <3 x float> %n, %n
  %x = extractelement <3 x float> %sq, i32 0
  %y = extractelement <3 x float> %sq, i32 1
  %z = extractelement <3 x float> %sq, i32 2
  %xy = fadd float %x, %y
  %len2 = fadd float %xy, %z
  %len = call float @llvm.sqrt.f32(float %len2)
  %valid = fcmp ogt float %len, 0.0
  %safe = select i1 %valid, float %len, float 1.0
  %unit = fdiv float %v, %safe
  ret float %unit
variance:
  %index = sub i32 %ch, 19
  %component = urem i32 %index, 3
  %sp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 5, i32 %component
  %cnt = getelementptr %struct.GPixel, ptr %p, i64 0, i32 3
  %count = load i64, ptr %cnt, align 8
  %has = icmp ugt i64 %count, 1
  br i1 %has, label %sample, label %empty
sample:
  %s = load float, ptr %sp, align 4
  %dof = sub i64 %count, 1
  %df = uitofp i64 %dof to float
  %var = fdiv float %s, %df
  %relative = icmp uge i32 %ch, 22
  br i1 %relative, label %rel, label %absolute
rel:
  %mp = getelementptr %struct.GPixel, ptr %p, i64 0, i32 4, i32 %component
  %mu = load float, ptr %mp, align 4
  %defined = fcmp one float %mu, 0.0
  br i1 %defined, label %divide, label %empty
divide:
  %rv = fdiv float %var, %mu
  ret float %rv
absolute:
  ret float %var
empty:
  ret float 0.0
}

define dso_local i32 @pbrt_film_write_aux(ptr %path, ptr %film, ptr %img, float %splat_scale, i1 %fp16) nounwind {
entry:
  %fw = load i32, ptr %film, align 4
  %hp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %xp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %yp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %fh = load i32, ptr %hp, align 4
  %xraw = load i32, ptr %xp, align 4
  %yraw = load i32, ptr %yp, align 4
  %x0 = call i32 @llvm.smax.i32(i32 %xraw, i32 0)
  %y0 = call i32 @llvm.smax.i32(i32 %yraw, i32 0)
  %fp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %flags = load i32, ptr %fp, align 4
  %kind = and i32 %flags, 7
  %gb = icmp eq i32 %kind, 1
  %pp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %rgbw = load ptr, ptr %pp, align 8
  %filter = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %op = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %ap = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %ap, align 8
  %opts = load %struct.FilmOptions, ptr %op, align 8
  %cs0 = extractvalue %struct.FilmOptions %opts, 1
  %n = extractvalue %struct.FilmOptions %opts, 2
  %lo = extractvalue %struct.FilmOptions %opts, 3
  %hi = extractvalue %struct.FilmOptions %opts, 4
  %wh = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %bufp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %buf = load ptr, ptr %bufp, align 8
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %wh, align 4
  %nch = add i32 %n, 3
  %channels = select i1 %gb, i32 25, i32 %nch
  %ch64 = zext i32 %channels to i64
  %nb = zext i32 %n to i64
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %full = zext i32 %fw to i64
  %left = zext i32 %x0 to i64
  %format = select i1 %fp16, i32 1, i32 2
  %bpc = select i1 %fp16, i64 2, i64 4
  %row_values = mul i64 %ch64, %w64
  %row_bytes = mul i64 %row_values, %bpc
  %small = icmp ule i64 %row_bytes, 2147483647
  %ready = icmp ne ptr %aux, null
  %ok = and i1 %ready, %small
  br i1 %ok, label %alloc, label %fail
alloc:
  ; At most 19 name bytes plus the 16-byte descriptor per channel.
  %list_cap = mul i64 %ch64, 40
  %table_bytes = mul i64 %h64, 8
  %headroom = add i64 %list_cap, 1024
  %head_cap = add i64 %headroom, %table_bytes
  %chunk = add i64 %row_bytes, 8
  %bigger = icmp ugt i64 %head_cap, %chunk
  %size = select i1 %bigger, i64 %head_cap, i64 %chunk
  %data = call ptr @lml_alloc(i64 %size)
  %oom = icmp eq ptr %data, null
  br i1 %oom, label %fail, label %header
header:
  %start = call ptr @append(ptr %data, ptr @magic, i64 24)
  %after = call ptr @channel_list(ptr %start, i1 %gb, i32 %channels, i32 %format, float %lo, float %hi)
  %bad = icmp eq ptr %after, null
  br i1 %bad, label %cleanup, label %attributes
attributes:
  %std = call ptr @append(ptr %after, ptr @standard, i64 152)
  %dw = call ptr @append(ptr %std, ptr @dataWindow, i64 21)
  %display = call ptr @window(ptr %dw, i32 %x0, i32 %y0, i32 %w, i32 %h)
  %display0 = call ptr @append(ptr %display, ptr @displayWindow, i64 24)
  %primaries = call ptr @window(ptr %display0, i32 0, i32 0, i32 %fw, i32 %fh)
  %chroma = call ptr @append(ptr %primaries, ptr @chromaticities, i64 34)
  %srgb = call ptr @pbrt_colorspace_srgb()
  %none = icmp eq ptr %cs0, null
  %cs = select i1 %none, ptr %srgb, ptr %cs0
  ; RGBColorSpace starts with the four xy pairs R,G,B,white.
  %render = call ptr @append(ptr %chroma, ptr %cs, i64 32)
  %tp = call ptr @append(ptr %render, ptr @renderTimeSeconds, i64 28)
  %time = call float @pbrt_film_render_time()
  store float %time, ptr %tp, align 1
  %end = getelementptr i8, ptr %tp, i64 4
  br i1 %gb, label %table, label %metadata
metadata:
  %spec_end = call ptr @append(ptr %end, ptr @specInfo, i64 73)
  br label %table
table:
  %last = phi ptr [ %end, %attributes ], [ %spec_end, %metadata ]
  store i8 0, ptr %last, align 1
  %offsets = getelementptr i8, ptr %last, i64 1
  %addr = ptrtoint ptr %offsets to i64
  %initial = ptrtoint ptr %data to i64
  %header_len = sub i64 %addr, %initial
  %first = add i64 %header_len, %table_bytes
  br label %offset_loop
offset_loop:
  %line = phi i64 [ 0, %table ], [ %ln, %offset_loop ]
  %off = phi i64 [ %first, %table ], [ %off_n, %offset_loop ]
  %ptr = getelementptr i64, ptr %offsets, i64 %line
  store i64 %off, ptr %ptr, align 1
  %off_n = add i64 %off, %chunk
  %ln = add i64 %line, 1
  %finish = icmp eq i64 %ln, %h64
  br i1 %finish, label %open, label %offset_loop
open:
  %fd = call i64 @lml_fs_open(ptr %path, i32 1, i32 420)
  %error = icmp slt i64 %fd, 0
  br i1 %error, label %cleanup, label %write_header
write_header:
  %nw = call i64 @lml_fs_write(i64 %fd, ptr %data, i64 %first)
  %written = icmp eq i64 %nw, %first
  br i1 %written, label %rows, label %close
rows:
  %integral = call float @pbrt_filter_integral(ptr %filter)
  %range = fsub float %hi, %lo
  %norm = fmul float %range, %integral
  %denom = fpext float %norm to double
  %scale = fpext float %splat_scale to double
  %row_len = trunc i64 %row_bytes to i32
  %sizep = getelementptr i8, ptr %data, i64 4
  %values = getelementptr i8, ptr %data, i64 8
  store i32 %row_len, ptr %sizep, align 4
  br label %row
row:
  %y = phi i32 [ 0, %rows ], [ %yn, %next_row ]
  %sy = add i32 %y0, %y
  store i32 %sy, ptr %data, align 4
  %sy64 = zext i32 %sy to i64
  %row_start = mul i64 %sy64, %full
  %base = add i64 %row_start, %left
  %y64 = zext i32 %y to i64
  %rgb_base = mul i64 %y64, %w64
  br label %channel
channel:
  %k = phi i32 [ 0, %row ], [ %kn, %next_ch ]
  %logical = call i32 @logical(i1 %gb, i32 %k)
  %is_rgb = icmp ult i32 %logical, 3
  %k64 = zext i32 %k to i64
  %out_base = mul i64 %k64, %w64
  %component = zext i32 %logical to i64
  br label %column
column:
  %x = phi i64 [ 0, %channel ], [ %xn, %next ]
  %idx = add i64 %base, %x
  %out_id = add i64 %out_base, %x
  br i1 %is_rgb, label %rgb, label %auxiliary
rgb:
  %ri = add i64 %rgb_base, %x
  %cp = getelementptr [3 x float], ptr %buf, i64 %ri, i64 %component
  %color = load float, ptr %cp, align 4
  br label %encode
auxiliary:
  br i1 %gb, label %geometry, label %spectrum
geometry:
  %gv = call float @gbuffer_value(ptr %aux, ptr %rgbw, i64 %idx, i32 %logical)
  br label %encode
spectrum:
  %sv = call float @spectral_value(ptr %aux, i64 %idx, i64 %nb, i32 %logical, double %scale, double %denom)
  br label %encode
encode:
  %v = phi float [ %color, %rgb ], [ %gv, %geometry ], [ %sv, %spectrum ]
  br i1 %fp16, label %half, label %single
half:
  %overflow = fcmp ogt float %v, 65504.0
  %bounded = select i1 %overflow, float 65504.0, float %v
  %hv = fptrunc float %bounded to half
  %dst_h = getelementptr half, ptr %values, i64 %out_id
  store half %hv, ptr %dst_h, align 2
  br label %next
single:
  %dst_f = getelementptr float, ptr %values, i64 %out_id
  store float %v, ptr %dst_f, align 4
  br label %next
next:
  %xn = add i64 %x, 1
  %xend = icmp eq i64 %xn, %w64
  br i1 %xend, label %next_ch, label %column
next_ch:
  %kn = add i32 %k, 1
  %kend = icmp eq i32 %kn, %channels
  br i1 %kend, label %write_row, label %channel
write_row:
  %nr = call i64 @lml_fs_write(i64 %fd, ptr %data, i64 %chunk)
  %all = icmp eq i64 %nr, %chunk
  br i1 %all, label %next_row, label %close
next_row:
  %yn = add i32 %y, 1
  %last_row = icmp eq i32 %yn, %h
  br i1 %last_row, label %close, label %row
close:
  %success = phi i1 [ false, %write_header ], [ false, %write_row ], [ true, %next_row ]
  %rc = call i32 @lml_fs_close(i64 %fd)
  %closed = icmp eq i32 %rc, 0
  %saved = and i1 %success, %closed
  br label %cleanup
cleanup:
  %result = phi i1 [ false, %header ], [ false, %open ], [ %saved, %close ]
  call void @lml_free(ptr %data)
  %ret = zext i1 %result to i32
  ret i32 %ret
fail:
  ret i32 0
}
