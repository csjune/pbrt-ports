; Named channels for GBufferFilm and SpectralFilm. OpenEXR v2 ZIP
; scanlines in channel name order. Stream one 16-line block at a time.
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
; Parallel wave context for multi-channel EXR ZIP block compression:
; 0:aux, 1:rgbw, 2:buf, 3:gb, 4:fp16, 5:channels, 6:y0, 7:nt,
; 8:nb, 9:w64, 10:h64, 11:full, 12:left, 13:row_bytes, 14:capacity,
; 15:scale, 16:denom, 17:scratch, 18:out_chunks, 19:out_lens, 20:wave_start
%struct.ExrAuxCtx = type {
  ptr, ptr, ptr, i32, i32, i32, i32, i32,
  i64, i64, i64, i64, i64, i64, i64,
  double, double, ptr, ptr, ptr, i64
}

declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parallel_num_threads()
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i64 @lml_fs_seek(i64, i64, i32)
declare i32 @lml_zlib_compress(ptr, i64, ptr, i64, ptr)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare i64 @llvm.umin.i64(i64, i64)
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
@standard = private unnamed_addr constant [152 x i8] c"compression\00compression\00\01\00\00\00\03lineOrder\00lineOrder\00\01\00\00\00\00pixelAspectRatio\00float\00\04\00\00\00\00\00\80?screenWindowCenter\00v2f\00\08\00\00\00\00\00\00\00\00\00\00\00screenWindowWidth\00float\00\04\00\00\00\00\00\80?"
@specInfo = private unnamed_addr constant [73 x i8] c"spectralLayoutVersion\00string\00\03\00\00\001.0emissiveUnits\00string\00\0C\00\00\00W.m^-2.sr^-1"
@dataWindow = private unnamed_addr constant [21 x i8] c"dataWindow\00box2i\00\10\00\00\00"
@displayWindow = private unnamed_addr constant [24 x i8] c"displayWindow\00box2i\00\10\00\00\00"
@camera_attr = private unnamed_addr constant [23 x i8] c"worldToCamera\00m44f\00@\00\00\00"
@ndc_attr = private unnamed_addr constant [20 x i8] c"worldToNDC\00m44f\00@\00\00\00"
@chromaticities = private unnamed_addr constant [34 x i8] c"chromaticities\00chromaticities\00 \00\00\00"
@samplesPerPixel = private unnamed_addr constant [24 x i8] c"samplesPerPixel\00int\00\04\00\00\00"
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

; A missing matrix has no EXR attribute.
define internal ptr @append_matrix(ptr %p, ptr %attr, i64 %size, ptr %matrix) nounwind {
entry:
  %absent = icmp eq ptr %matrix, null
  br i1 %absent, label %skip, label %write
skip:
  ret ptr %p
write:
  %data = call ptr @append(ptr %p, ptr %attr, i64 %size)
  %next = call ptr @append(ptr %data, ptr %matrix, i64 64)
  ret ptr %next
}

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
  %s1 = fmul double %s0, f0x405AB6D760000000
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

; OpenEXR ZIP stores even bytes then odd bytes, with a single biased delta
; predictor across both halves. HALF and FLOAT always give us complete pairs.
define internal void @zip_predict(ptr noalias readonly captures(none) %raw, ptr noalias writeonly captures(none) %dst, i64 %size) nounwind memory(argmem: readwrite) {
entry:
  %half = lshr i64 %size, 1
  %odds = getelementptr i8, ptr %dst, i64 %half
  %last = sub i64 %size, 2
  %p = getelementptr i8, ptr %raw, i64 %last
  %last_even = load i8, ptr %p, align 1
  br label %pairs
pairs:
  %i = phi i64 [ 0, %entry ], [ %next, %pairs ]
  ; The implicit previous even byte cancels the bias on the first byte.
  %prev_e = phi i8 [ -128, %entry ], [ %even, %pairs ]
  %prev_o = phi i8 [ %last_even, %entry ], [ %odd, %pairs ]
  %src = getelementptr [2 x i8], ptr %raw, i64 %i
  %src1 = getelementptr i8, ptr %src, i64 1
  %even = load i8, ptr %src, align 1
  %odd = load i8, ptr %src1, align 1
  %de = sub i8 %even, %prev_e
  %do = sub i8 %odd, %prev_o
  %e = add i8 %de, -128
  %o = add i8 %do, -128
  %ep = getelementptr i8, ptr %dst, i64 %i
  %op = getelementptr i8, ptr %odds, i64 %i
  store i8 %e, ptr %ep, align 1
  store i8 %o, ptr %op, align 1
  %next = add i64 %i, 1
  %done = icmp eq i64 %next, %half
  br i1 %done, label %end, label %pairs
end:
  ret void
}

; Pack, predict, and zlib-compress a single 16-scanline EXR block into out_chunk.
; Writes [file_y:i32][payload_len:i32][payload] into out_chunk and total byte count into *out_total.
define internal void @exr_aux_compress_block(ptr captures(none) %ctx, i64 %blk_idx, ptr %src, ptr %tmp, ptr %out_chunk, ptr %out_total) nounwind {
entry:
  %zlen = alloca i64, align 8
  %c0 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 6
  %c8 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 11
  %c12 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 12
  %c13 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 13
  %c15 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 15
  %c16 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 16
  %aux = load ptr, ptr %c0, align 8
  %rgbw = load ptr, ptr %c1, align 8
  %buf = load ptr, ptr %c2, align 8
  %gb_i = load i32, ptr %c3, align 4
  %fp16_i = load i32, ptr %c4, align 4
  %channels = load i32, ptr %c5, align 4
  %y0 = load i32, ptr %c6, align 4
  %nb = load i64, ptr %c8, align 8
  %w64 = load i64, ptr %c9, align 8
  %h64 = load i64, ptr %c10, align 8
  %full = load i64, ptr %c11, align 8
  %left = load i64, ptr %c12, align 8
  %row_bytes = load i64, ptr %c13, align 8
  %scale = load double, ptr %c15, align 8
  %denom = load double, ptr %c16, align 8
  %gb = icmp ne i32 %gb_i, 0
  %fp16 = icmp ne i32 %fp16_i, 0
  %begin = shl i64 %blk_idx, 4
  %remain = sub i64 %h64, %begin
  %lines = call i64 @llvm.umin.i64(i64 %remain, i64 16)
  %limit = add i64 %begin, %lines
  %bytes = mul i64 %lines, %row_bytes
  br label %row
row:
  %y64 = phi i64 [ %begin, %entry ], [ %yn, %next_row ]
  %ry = sub i64 %y64, %begin
  %start_byte = mul i64 %ry, %row_bytes
  %values = getelementptr i8, ptr %src, i64 %start_byte
  %y = trunc i64 %y64 to i32
  %sy = add i32 %y0, %y
  %sy64 = zext i32 %sy to i64
  %row_start = mul i64 %sy64, %full
  %base = add i64 %row_start, %left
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
  br i1 %kend, label %next_row, label %channel
next_row:
  %yn = add i64 %y64, 1
  %last_row = icmp eq i64 %yn, %limit
  br i1 %last_row, label %compress, label %row
compress:
  ; EXR mandates original bytes (not predictor output) for a block whose
  ; compressed representation is no smaller. Limit zlib to that budget.
  call void @zip_predict(ptr %src, ptr %tmp, i64 %bytes)
  %out_payload = getelementptr i8, ptr %out_chunk, i64 8
  store i64 0, ptr %zlen, align 8
  %zr = call i32 @lml_zlib_compress(ptr %tmp, i64 %bytes, ptr %out_payload, i64 %bytes, ptr %zlen)
  %zsize = load i64, ptr %zlen, align 8
  %compressed = icmp ne i32 %zr, 0
  %smaller = icmp ult i64 %zsize, %bytes
  %zip = and i1 %compressed, %smaller
  br i1 %zip, label %store_hdr, label %fallback_raw
fallback_raw:
  call void @llvm.memcpy.p0.p0.i64(ptr %out_payload, ptr %src, i64 %bytes, i1 false)
  br label %store_hdr
store_hdr:
  %length = phi i64 [ %zsize, %compress ], [ %bytes, %fallback_raw ]
  %size32 = trunc i64 %length to i32
  %sizep = getelementptr i8, ptr %out_chunk, i64 4
  %origin = trunc i64 %begin to i32
  %file_y = add i32 %y0, %origin
  store i32 %file_y, ptr %out_chunk, align 1
  store i32 %size32, ptr %sizep, align 1
  %total = add i64 %length, 8
  store i64 %total, ptr %out_total, align 8
  ret void
}

define internal void @exr_aux_block_worker(i64 %s, i64 %e, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %empty = icmp sge i64 %s, %e
  br i1 %empty, label %done, label %prep
prep:
  %c7 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 7
  %c14 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 14
  %c17 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 17
  %c18 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 18
  %c19 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 19
  %c20 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 20
  %nt = load i32, ptr %c7, align 4
  %cap = load i64, ptr %c14, align 8
  %scratch = load ptr, ptr %c17, align 8
  %out_chunks = load ptr, ptr %c18, align 8
  %out_lens = load ptr, ptr %c19, align 8
  %wave_start = load i64, ptr %c20, align 8
  %tid_ge0 = icmp sge i32 %tid, 0
  %tid_lt = icmp slt i32 %tid, %nt
  %tid_ok = and i1 %tid_ge0, %tid_lt
  %slot32 = select i1 %tid_ok, i32 %tid, i32 0
  %slot64 = zext nneg i32 %slot32 to i64
  %cap2 = shl i64 %cap, 1
  %scr_off = mul i64 %slot64, %cap2
  %src = getelementptr i8, ptr %scratch, i64 %scr_off
  %tmp = getelementptr i8, ptr %src, i64 %cap
  %stride = add i64 %cap, 8
  br label %loop
loop:
  %bi = phi i64 [ %s, %prep ], [ %bi_n, %loop ]
  %blk_idx = add i64 %wave_start, %bi
  %out_off = mul i64 %bi, %stride
  %chunk = getelementptr i8, ptr %out_chunks, i64 %out_off
  %lenp = getelementptr i64, ptr %out_lens, i64 %bi
  call void @exr_aux_compress_block(ptr %ctx, i64 %blk_idx, ptr %src, ptr %tmp, ptr %chunk, ptr %lenp)
  %bi_n = add i64 %bi, 1
  %more = icmp slt i64 %bi_n, %e
  br i1 %more, label %loop, label %done
done:
  ret void
}

@aux_channels = private unnamed_addr constant [25 x i8] c"invalid EXR channel list\00", align 1
@aux_layout = private unnamed_addr constant [29 x i8] c"invalid auxiliary EXR layout\00", align 1
@aux_allocation = private unnamed_addr constant [28 x i8] c"cannot allocate EXR buffers\00", align 1
@aux_seek = private unnamed_addr constant [36 x i8] c"cannot seek to the EXR offset table\00", align 1
@aux_short = private unnamed_addr constant [22 x i8] c"incomplete file write\00", align 1

declare ptr @pbrt_file_write_error(ptr, i64)

define hidden ptr @pbrt_film_write_aux_error(ptr %path, ptr %film, ptr %img, float %splat_scale, i1 %fp16, i32 %spp, ptr %camera, ptr %ndc) nounwind {
entry:
  %zlen = alloca i64, align 8
  %ctx = alloca %struct.ExrAuxCtx, align 8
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
  ; Each uncompressed block must be representable by a signed chunk size.
  %max_lines = call i64 @llvm.umin.i64(i64 %h64, i64 16)
  %capacity = mul i64 %row_bytes, %max_lines
  %nonzero = icmp ne i64 %capacity, 0
  %small = icmp ule i64 %capacity, 2147483647
  %fits = and i1 %nonzero, %small
  %ready = icmp ne ptr %aux, null
  %ok = and i1 %ready, %fits
  br i1 %ok, label %alloc, label %fail
alloc:
  ; Header and offsets, raw and compressed chunks (including two i32s
  ; each), then the predictor scratch. No second full-frame allocation.
  %list_cap = mul i64 %ch64, 40
  %rounded = add i64 %h64, 15
  %count = lshr i64 %rounded, 4
  %table_bytes = mul i64 %count, 8
  ; Reserve 87 bytes for worldToCamera and 84 for worldToNDC.
  %headroom = add i64 %list_cap, 1195
  %head_cap = add i64 %headroom, %table_bytes
  %buffers = mul i64 %capacity, 3
  %space = add i64 %buffers, 16
  %size = add i64 %head_cap, %space
  %data = call ptr @lml_alloc(i64 %size)
  %oom = icmp eq ptr %data, null
  br i1 %oom, label %oom_return, label %header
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
  %samples = getelementptr i8, ptr %tp, i64 4
  %sp = call ptr @append(ptr %samples, ptr @samplesPerPixel, i64 24)
  store i32 %spp, ptr %sp, align 1
  %tail = getelementptr i8, ptr %sp, i64 4
  %after_camera = call ptr @append_matrix(ptr %tail, ptr @camera_attr, i64 23, ptr %camera)
  %end = call ptr @append_matrix(ptr %after_camera, ptr @ndc_attr, i64 20, ptr %ndc)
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
  ; Final offsets depend on the actual packed sizes. Backpatch on success.
  call void @llvm.memset.p0.i64(ptr %offsets, i8 0, i64 %table_bytes, i1 false)
  br label %open
open:
  %fd = call i64 @lml_fs_open(ptr %path, i32 1, i32 420)
  %error = icmp slt i64 %fd, 0
  br i1 %error, label %open_error, label %write_header
open_error:
  %why = call ptr @pbrt_file_write_error(ptr %path, i64 %fd)
  br label %cleanup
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
  %raw = getelementptr i8, ptr %data, i64 %head_cap
  %src = getelementptr i8, ptr %raw, i64 8
  %packed = getelementptr i8, ptr %src, i64 %capacity
  %zbuf = getelementptr i8, ptr %packed, i64 8
  %tmp = getelementptr i8, ptr %zbuf, i64 %capacity

  ; Populate shared block-compression context.
  %c0 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 11
  %c12 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 12
  %c13 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 13
  %c14 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 14
  %c15 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 15
  %c16 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 16
  %c17 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 17
  %c18 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 18
  %c19 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 19
  %c20 = getelementptr inbounds %struct.ExrAuxCtx, ptr %ctx, i64 0, i32 20
  %gb_i = zext i1 %gb to i32
  %fp16_i = zext i1 %fp16 to i32
  %nt_raw = call i32 @lml_parallel_num_threads()
  %nt_gt64 = icmp sgt i32 %nt_raw, 64
  %nt_cap = select i1 %nt_gt64, i32 64, i32 %nt_raw
  %nt_lt1 = icmp slt i32 %nt_cap, 1
  %nt = select i1 %nt_lt1, i32 1, i32 %nt_cap
  store ptr %aux, ptr %c0, align 8
  store ptr %rgbw, ptr %c1, align 8
  store ptr %buf, ptr %c2, align 8
  store i32 %gb_i, ptr %c3, align 4
  store i32 %fp16_i, ptr %c4, align 4
  store i32 %channels, ptr %c5, align 4
  store i32 %y0, ptr %c6, align 4
  store i32 %nt, ptr %c7, align 4
  store i64 %nb, ptr %c8, align 8
  store i64 %w64, ptr %c9, align 8
  store i64 %h64, ptr %c10, align 8
  store i64 %full, ptr %c11, align 8
  store i64 %left, ptr %c12, align 8
  store i64 %row_bytes, ptr %c13, align 8
  store i64 %capacity, ptr %c14, align 8
  store double %scale, ptr %c15, align 8
  store double %denom, ptr %c16, align 8

  %has_mt = icmp sgt i32 %nt, 1
  %multi_blk = icmp ugt i64 %count, 1
  %try_par = and i1 %has_mt, %multi_blk
  br i1 %try_par, label %par_alloc, label %serial_block

par_alloc:
  %nt64 = zext nneg i32 %nt to i64
  %batch_target = shl i64 %nt64, 1
  %batch_cap = call i64 @llvm.umin.i64(i64 %count, i64 %batch_target)
  %cap2 = shl i64 %capacity, 1
  %scr_bytes = mul i64 %nt64, %cap2
  %stride = add i64 %capacity, 8
  %out_bytes = mul i64 %batch_cap, %stride
  %len_bytes = shl i64 %batch_cap, 3
  %p_scr = call ptr @lml_alloc(i64 %scr_bytes)
  %p_out = call ptr @lml_alloc(i64 %out_bytes)
  %p_len = call ptr @lml_alloc(i64 %len_bytes)
  %ok_scr = icmp ne ptr %p_scr, null
  %ok_out = icmp ne ptr %p_out, null
  %ok_len = icmp ne ptr %p_len, null
  %ok_p0 = and i1 %ok_scr, %ok_out
  %ok_par = and i1 %ok_p0, %ok_len
  br i1 %ok_par, label %par_init, label %par_oom

par_oom:
  call void @lml_free(ptr %p_scr)
  call void @lml_free(ptr %p_out)
  call void @lml_free(ptr %p_len)
  br label %serial_block

par_init:
  store ptr %p_scr, ptr %c17, align 8
  store ptr %p_out, ptr %c18, align 8
  store ptr %p_len, ptr %c19, align 8
  br label %par_wave

par_wave:
  %w0 = phi i64 [ 0, %par_init ], [ %w_next, %par_wave_done ]
  %p_off = phi i64 [ %first, %par_init ], [ %w_off_end, %par_wave_done ]
  %w_rem = sub i64 %count, %w0
  %wn = call i64 @llvm.umin.i64(i64 %w_rem, i64 %batch_cap)
  store i64 %w0, ptr %c20, align 8
  call void @lml_parallel_for(i64 0, i64 %wn, i64 1, ptr @exr_aux_block_worker, ptr %ctx)
  br label %par_write

par_write:
  %wi = phi i64 [ 0, %par_wave ], [ %wi_n, %par_write_ok ]
  %cur_off = phi i64 [ %p_off, %par_wave ], [ %cur_off_n, %par_write_ok ]
  %w_blk = add i64 %w0, %wi
  %w_pos = getelementptr i64, ptr %offsets, i64 %w_blk
  store i64 %cur_off, ptr %w_pos, align 1
  %w_lp = getelementptr i64, ptr %p_len, i64 %wi
  %w_tot = load i64, ptr %w_lp, align 8
  %w_coff = mul i64 %wi, %stride
  %w_chunk = getelementptr i8, ptr %p_out, i64 %w_coff
  %w_nr = call i64 @lml_fs_write(i64 %fd, ptr %w_chunk, i64 %w_tot)
  %w_all = icmp eq i64 %w_nr, %w_tot
  br i1 %w_all, label %par_write_ok, label %par_fail

par_write_ok:
  %cur_off_n = add i64 %cur_off, %w_tot
  %wi_n = add i64 %wi, 1
  %w_done = icmp eq i64 %wi_n, %wn
  br i1 %w_done, label %par_wave_done, label %par_write

par_wave_done:
  %w_off_end = phi i64 [ %cur_off_n, %par_write_ok ]
  %w_next = add i64 %w0, %wn
  %all_waves = icmp eq i64 %w_next, %count
  br i1 %all_waves, label %par_done, label %par_wave

par_done:
  call void @lml_free(ptr %p_scr)
  call void @lml_free(ptr %p_out)
  call void @lml_free(ptr %p_len)
  br label %seek

par_fail:
  call void @lml_free(ptr %p_scr)
  call void @lml_free(ptr %p_out)
  call void @lml_free(ptr %p_len)
  br label %close

serial_block:
  %blk = phi i64 [ 0, %rows ], [ 0, %par_oom ], [ %blk_n, %serial_next ]
  %offset = phi i64 [ %first, %rows ], [ %first, %par_oom ], [ %advanced, %serial_next ]
  call void @exr_aux_compress_block(ptr %ctx, i64 %blk, ptr %src, ptr %tmp, ptr %packed, ptr %zlen)
  %total = load i64, ptr %zlen, align 8
  %pos = getelementptr i64, ptr %offsets, i64 %blk
  store i64 %offset, ptr %pos, align 1
  %nr = call i64 @lml_fs_write(i64 %fd, ptr %packed, i64 %total)
  %all = icmp eq i64 %nr, %total
  br i1 %all, label %serial_next, label %close
serial_next:
  %advanced = add i64 %offset, %total
  %blk_n = add i64 %blk, 1
  %finished = icmp eq i64 %blk_n, %count
  br i1 %finished, label %seek, label %serial_block
seek:
  %at = call i64 @lml_fs_seek(i64 %fd, i64 %header_len, i32 0)
  %positioned = icmp eq i64 %at, %header_len
  br i1 %positioned, label %patch, label %close
patch:
  %updated = call i64 @lml_fs_write(i64 %fd, ptr %offsets, i64 %table_bytes)
  %patched = icmp eq i64 %updated, %table_bytes
  br label %close
close:
  %success = phi i1 [ false, %write_header ], [ false, %par_fail ], [ false, %serial_block ], [ false, %seek ], [ %patched, %patch ]
  %amount = phi i64 [ %nw, %write_header ], [ %w_nr, %par_fail ], [ %nr, %serial_block ], [ %at, %seek ], [ %updated, %patch ]
  %seek_error = phi i1 [ false, %write_header ], [ false, %par_fail ], [ false, %serial_block ], [ true, %seek ], [ false, %patch ]
  %rc = call i32 @lml_fs_close(i64 %fd)
  br i1 %success, label %closed, label %incomplete
closed:
  %status = sext i32 %rc to i64
  %reason = call ptr @pbrt_file_write_error(ptr %path, i64 %status)
  br label %cleanup
incomplete:
  ; A short write can report a byte count instead of an error code.
  %short = icmp sge i64 %amount, 0
  %known = or i1 %short, %seek_error
  %message = select i1 %seek_error, ptr @aux_seek, ptr @aux_short
  br i1 %known, label %cleanup, label %write_error
write_error:
  %failure = call ptr @pbrt_file_write_error(ptr %path, i64 %amount)
  br label %cleanup
cleanup:
  %result = phi ptr [ @aux_channels, %header ], [ %why, %open_error ], [ %reason, %closed ], [ %message, %incomplete ], [ %failure, %write_error ]
  call void @lml_free(ptr %data)
  ret ptr %result
oom_return:
  ret ptr @aux_allocation
fail:
  ret ptr @aux_layout
}
