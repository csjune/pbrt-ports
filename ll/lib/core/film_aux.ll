; Optional film channels. Only spectral films change wavelength sampling.
; Camera sums are tile-owned. Light subpaths can update any pixel.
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

declare ptr @lml_alloc_zero(i64)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float) memory(none)
declare float @llvm.maxnum.f32(float, float)
declare i32 @llvm.fptosi.sat.i32.f32(float)
declare i32 @llvm.smin.i32(i32, i32)
declare i32 @llvm.smax.i32(i32, i32)

define internal i32 @kind(ptr %film) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %f = load i32, ptr %p, align 4
  %k = and i32 %f, 7
  ret i32 %k
}

define dso_local i1 @pbrt_film_init_aux(ptr %film) nounwind {
entry:
  %k = call i32 @kind(ptr %film)
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %fp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %flags = load i32, ptr %fp, align 4
  %bad_coords = and i32 %flags, 1024
  %invalid = icmp ne i32 %bad_coords, 0
  br i1 %invalid, label %fail, label %check_slot
check_slot:
  %old = load ptr, ptr %slot, align 8
  %exists = icmp ne ptr %old, null
  %rgb = icmp eq i32 %k, 0
  %skip = or i1 %exists, %rgb
  br i1 %skip, label %ok, label %size
size:
  %wp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %hp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %pixels = mul i64 %w64, %h64
  %gb = icmp eq i32 %k, 1
  br i1 %gb, label %gbuffer, label %spectral
gbuffer:
  %ge = getelementptr %struct.GPixel, ptr null, i64 %pixels
  br label %allocate
spectral:
  %op = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %opts = load %struct.FilmOptions, ptr %op, align 8
  %n = extractvalue %struct.FilmOptions %opts, 2
  %min = extractvalue %struct.FilmOptions %opts, 3
  %max = extractvalue %struct.FilmOptions %opts, 4
  %width = fsub float %max, %min
  %lo = fcmp oge float %min, 360.0
  %hi = fcmp ole float %max, 830.0
  %bounds = and i1 %lo, %hi
  %nb = icmp sgt i32 %n, 0
  %nf = sitofp i32 %n to float
  ; Spectral EXR names have three decimal places; reject unrepresentable layouts.
  %millis = fmul float %width, 1000.0
  %fits = fcmp oge float %millis, %nf
  %count = and i1 %nb, %fits
  %valid = and i1 %bounds, %count
  br i1 %valid, label %buckets, label %fail
buckets:
  %n64 = zext i32 %n to i64
  %num = mul i64 %pixels, %n64
  %se = getelementptr %struct.Bucket, ptr null, i64 %num
  br label %allocate
allocate:
  %end = phi ptr [ %ge, %gbuffer ], [ %se, %buckets ]
  %bytes = ptrtoint ptr %end to i64
  %mem = call ptr @lml_alloc_zero(i64 %bytes)
  store ptr %mem, ptr %slot, align 8
  %success = icmp ne ptr %mem, null
  ret i1 %success
ok:
  ret i1 true
fail:
  ret i1 false
}

define dso_local %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u) nounwind memory(read) alwaysinline {
entry:
  %k = call i32 @kind(ptr %film)
  %spec = icmp eq i32 %k, 2
  br i1 %spec, label %uniform, label %visible
visible:
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u)
  ret %struct.SampledWavelengths %sw
uniform:
  %lo_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 3
  %hi_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 4
  %lo = load float, ptr %lo_p, align 4
  %hi = load float, ptr %hi_p, align 4
  %width = fsub float %hi, %lo
  %p = fdiv float 1.0, %width
  %du = fmul float %width, 0.25
  %v = fsub float 1.0, %u
  %a = fmul float %v, %lo
  %b = fmul float %u, %hi
  %first = fadd float %a, %b
  br label %loop
loop:
  %i = phi i32 [ 0, %uniform ], [ %next, %loop ]
  %l = phi float [ %first, %uniform ], [ %lam, %loop ]
  %vals = phi <4 x float> [ poison, %uniform ], [ %w, %loop ]
  %w = insertelement <4 x float> %vals, float %l, i32 %i
  %nl = fadd float %l, %du
  %overflow = fcmp ogt float %nl, %hi
  %excess = fsub float %nl, %hi
  %wrapped = fadd float %lo, %excess
  %lam = select i1 %overflow, float %wrapped, float %nl
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 4
  br i1 %done, label %out, label %loop
out:
  %pt = insertelement <4 x float> poison, float %p, i32 0
  %pdfs = shufflevector <4 x float> %pt, <4 x float> poison, <4 x i32> zeroinitializer
  %s0 = insertvalue %struct.SampledWavelengths poison, <4 x float> %w, 0
  %s1 = insertvalue %struct.SampledWavelengths %s0, <4 x float> %pdfs, 1
  ret %struct.SampledWavelengths %s1
}

define internal void @accumulate(ptr %film, ptr %aux, i64 %index, <4 x float> %L, %struct.SampledWavelengths %sw, float %wt, i1 %splat) nounwind alwaysinline {
entry:
  %mc_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %mc = load float, ptr %mc_p, align 4
  %op = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %opts = load %struct.FilmOptions, ptr %op, align 8
  %n = extractvalue %struct.FilmOptions %opts, 2
  %lo = extractvalue %struct.FilmOptions %opts, 3
  %hi = extractvalue %struct.FilmOptions %opts, 4
  %width = fsub float %hi, %lo
  %n64 = zext i32 %n to i64
  %nf = uitofp i32 %n to float
  %top = sub i32 %n, 1
  %base = mul i64 %index, %n64
  %w = extractvalue %struct.SampledWavelengths %sw, 0
  %pdf = extractvalue %struct.SampledWavelengths %sw, 1
  %live = fcmp ogt <4 x float> %pdf, zeroinitializer
  %mask = bitcast <4 x i1> %live to i4
  %term = icmp eq i4 %mask, 1
  %l0 = extractelement <4 x float> %L, i32 0
  %l1 = extractelement <4 x float> %L, i32 1
  %l2 = extractelement <4 x float> %L, i32 2
  %l3 = extractelement <4 x float> %L, i32 3
  %m1 = call float @llvm.maxnum.f32(float %l0, float %l1)
  %m2 = call float @llvm.maxnum.f32(float %l2, float %l3)
  %mp = call float @llvm.maxnum.f32(float %m1, float %m2)
  ; #315 The same wavelengths participate in sample and splat clamping.
  %m = select i1 %term, float %l0, float %mp
  %large = fcmp ogt float %m, %mc
  %den = select i1 %large, float %m, float 1.0
  %cl = fdiv float %mc, %den
  %scale = select i1 %large, float %cl, float 1.0
  %wc = fmul float %wt, f0x42D5B6BB
  %mult = select i1 %term, float 4.0, float 1.0
  %ww = fmul float %mult, %wt
  %wd = fpext float %ww to double
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %j, %step ]
  %ok = extractelement <4 x i1> %live, i32 %i
  br i1 %ok, label %lane, label %step
lane:
  %lambda = extractelement <4 x float> %w, i32 %i
  %d = fsub float %lambda, %lo
  %dn = fmul float %nf, %d
  %bf = fdiv float %dn, %width
  %bi = call i32 @llvm.fptosi.sat.i32.f32(float %bf)
  %bt = call i32 @llvm.smax.i32(i32 %bi, i32 0)
  %b = call i32 @llvm.smin.i32(i32 %bt, i32 %top)
  %b64 = zext i32 %b to i64
  %off = add i64 %base, %b64
  %t = getelementptr %struct.Bucket, ptr %aux, i64 %off
  %li = extractelement <4 x float> %L, i32 %i
  %l = fmul float %li, %scale
  br i1 %splat, label %atomic, label %camera
atomic:
  %p = extractelement <4 x float> %pdf, i32 %i
  %div = fdiv float %l, %p
  %mean = fmul float %div, 0.25
  %f = fmul float %wt, %mean
  %delta = fpext float %f to double
  %sp = getelementptr %struct.Bucket, ptr %t, i64 0, i32 2
  %old = atomicrmw fadd ptr %sp, double %delta monotonic, align 8
  br label %step
camera:
  %c = fmul float %l, %wc
  %contrib = fmul float %c, %mult
  %cd = fpext float %contrib to double
  %sum = load double, ptr %t, align 8
  %sum1 = fadd double %sum, %cd
  store double %sum1, ptr %t, align 8
  %wp = getelementptr %struct.Bucket, ptr %t, i64 0, i32 1
  %weight = load double, ptr %wp, align 8
  %weight1 = fadd double %weight, %wd
  store double %weight1, ptr %wp, align 8
  br label %step
step:
  %j = add i32 %i, 1
  %end = icmp eq i32 %j, 4
  br i1 %end, label %done, label %loop
done:
  ret void
}

define dso_local void @pbrt_spectral_sample(ptr %film, i32 %x, i32 %y, <4 x float> %L, %struct.SampledWavelengths %sw, float %wt) nounwind alwaysinline {
entry:
  %k = call i32 @kind(ptr %film)
  %spec = icmp eq i32 %k, 2
  br i1 %spec, label %check, label %done
check:
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %slot, align 8
  %active = icmp ne ptr %aux, null
  %hp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %w = load i32, ptr %film, align 4
  %h = load i32, ptr %hp, align 4
  %in_x = icmp ult i32 %x, %w
  %in_y = icmp ult i32 %y, %h
  %both = and i1 %in_x, %in_y
  %valid = and i1 %both, %active
  br i1 %valid, label %add, label %done
add:
  %row = mul i32 %y, %w
  %pixel = add i32 %row, %x
  %idx = zext i32 %pixel to i64
  call void @accumulate(ptr %film, ptr %aux, i64 %idx, <4 x float> %L, %struct.SampledWavelengths %sw, float %wt, i1 false)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_spectral_splat(ptr %film, i64 %idx, <4 x float> %L, %struct.SampledWavelengths %sw, float %wt) nounwind alwaysinline {
entry:
  %k = call i32 @kind(ptr %film)
  %spec = icmp eq i32 %k, 2
  br i1 %spec, label %check, label %done
check:
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %slot, align 8
  %active = icmp ne ptr %aux, null
  br i1 %active, label %add, label %done
add:
  call void @accumulate(ptr %film, ptr %aux, i64 %idx, <4 x float> %L, %struct.SampledWavelengths %sw, float %wt, i1 true)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_spectral_scale(ptr %film, i64 %pixels, double %scale) nounwind {
entry:
  %k = call i32 @kind(ptr %film)
  %spec = icmp eq i32 %k, 2
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %slot, align 8
  %active = icmp ne ptr %aux, null
  %ok = and i1 %spec, %active
  br i1 %ok, label %size, label %done
size:
  %np = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 2
  %n = load i32, ptr %np, align 4
  %n64 = zext i32 %n to i64
  %total = mul i64 %n64, %pixels
  br label %loop
loop:
  %i = phi i64 [ 0, %size ], [ %j, %step ]
  %end = icmp uge i64 %i, %total
  br i1 %end, label %done, label %step
step:
  %sp = getelementptr %struct.Bucket, ptr %aux, i64 %i, i32 2
  %v = load double, ptr %sp, align 8
  %scaled = fmul double %v, %scale
  store double %scaled, ptr %sp, align 8
  %j = add i64 %i, 1
  br label %loop
done:
  ret void
}
