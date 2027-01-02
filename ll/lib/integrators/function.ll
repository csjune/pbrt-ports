; SPDX-License-Identifier: Apache-2.0
; Diagnostic sampler integration on [0,1)^2. All six functions integrate
; to one. Store per-pixel estimates and reduce in scanline order in f64.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
@fn_suffix = private unnamed_addr constant [9 x i8] c"-mse.txt\00"
@png = private unnamed_addr constant [5 x i8] c".png\00"
@fn_failure = private unnamed_addr constant [58 x i8] c"pbrt: failed to generate the function report or preview.\0A\00"
@fn_warning = private unnamed_addr constant [36 x i8] c"pbrt: warning: Average estimate is \00"
@fn_warning_tail = private unnamed_addr constant [37 x i8] c", which is suspiciously far from 1.\0A\00"

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
; Kind, sine, cosine, Gaussian gain and normalization.
%struct.PbrtFunction = type { i32, double, double, double, double }
; Scene, function, sums, per-pixel keys, sample count, accepted count, grid width.
%struct.FunctionPass = type { ptr, ptr, ptr, ptr, i32, i32, i32 }

declare double @pbrt_cpu_sin(double) nounwind memory(none)
declare double @pbrt_cpu_cos(double) nounwind memory(none)
declare double @pbrt_cpu_exp(double) nounwind memory(none)
declare double @pbrt_cpu_erf(double) nounwind memory(none)
declare double @llvm.sqrt.f64(double)
declare float @llvm.sqrt.f32(float)
declare void @pbrt_err(ptr)
declare i32 @pbrt_append_unit_decimal(ptr, double, i1)
declare ptr @pbrt_scene_function_strings(ptr)
declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare float @pbrt_sobol_sample_mode(i64, i32, i32, i32)
declare float @pbrt_radical_inverse_indexed(i32, i64)
declare float @pbrt_halton_scrambled_radical_inverse(i32, i64, i32)
declare float @pbrt_owen_scrambled_radical_inverse_indexed(i32, i64, i32)
declare float @pbrt_rng_uniform_f32(ptr)
declare float @pbrt_bluenoise_unorm_f32(i32, i32, i32)
declare float @pbrt_encode_srgb(float)
declare void @pbrt_image_set_channel(ptr, i32, i32, i32, float)
declare ptr @pbrt_image_write_error(ptr, ptr, ptr, ptr, ptr)
declare void @pbrt_report_image_error(ptr, ptr)
@fn_image_alloc = private unnamed_addr constant [31 x i8] c"cannot allocate function image\00", align 1
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare ptr @lml_alloc(i64)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_u32_dec(ptr, i32)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)
declare i64 @lml_mix_bits(i64) nounwind memory(none)
declare void @lml_rng_init_default(ptr)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare void @lml_rng_advance(ptr, i64)
declare i32 @lml_rng_uniform_u32(ptr)
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)

define dso_local void @pbrt_function_setup(ptr %fn, i32 %kind) nounwind {
entry:
  store i32 %kind, ptr %fn, align 4
  switch i32 %kind, label %done [
    i32 4, label %rotation
    i32 5, label %gaussian
  ]
rotation:
  %degrees = fdiv float f0x40490FDB, 180.0
  %angle = fmul float %degrees, 45.0
  %a = fpext float %angle to double
  %sin = call double @pbrt_cpu_sin(double %a)
  %cos = call double @pbrt_cpu_cos(double %a)
  %sp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 1
  %cp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 2
  store double %sin, ptr %sp, align 8
  store double %cos, ptr %cp, align 8
  br label %done
gaussian:
  ; v4 uses the double literal 1.414213562373095 for sigma * sqrt(2).
  %scale = fmul double 0.25, f0x3FF6A09E667F3BCC
  %x = fdiv double 0.5, %scale
  %integral = call double @pbrt_cpu_erf(double %x)
  %norm = fmul double %integral, %integral
  %pi = fpext float f0x40490FDB to double
  %area = fmul double %pi, 0.125
  %root = call double @llvm.sqrt.f64(double %area)
  %gain = fdiv double 1.0, %root
  %gp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 3
  %np = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 4
  store double %gain, ptr %gp, align 8
  store double %norm, ptr %np, align 8
  br label %done
done:
  ret void
}

define internal float @checker(float %x, float %y) nounwind memory(none) alwaysinline {
entry:
  %u = fmul float %x, 10.0
  %v = fmul float %y, 10.0
  %ix = fptosi float %u to i32
  %iy = fptosi float %v to i32
  %parity = xor i32 %ix, %iy
  %odd = trunc i32 %parity to i1
  %result = select i1 %odd, float 2.0, float 0.0
  ret float %result
}

define dso_local float @pbrt_function_eval(ptr %fn, float %x, float %y) nounwind memory(read) {
entry:
  %kind = load i32, ptr %fn, align 4
  switch i32 %kind, label %step [
    i32 1, label %diagonal
    i32 2, label %disk
    i32 3, label %checkerboard
    i32 4, label %rotated
    i32 5, label %gaussian
  ]
step:
  %left = fcmp olt float %x, 0.5
  %sval = select i1 %left, float 2.0, float 0.0
  ret float %sval
diagonal:
  %sum = fadd float %x, %y
  %lower = fcmp olt float %sum, 1.0
  %dval = select i1 %lower, float 2.0, float 0.0
  ret float %dval
disk:
  %u = fsub float %x, 0.5
  %v = fsub float %y, 0.5
  %uu = fmul float %u, %u
  %vv = fmul float %v, %v
  %d2 = fadd float %uu, %vv
  %d = call float @llvm.sqrt.f32(float %d2)
  %inside = fcmp olt float %d, 0.5
  %pi = fpext float f0x40490FDB to double
  %amp = fdiv double 4.0, %pi
  %value = fptrunc double %amp to float
  %diskval = select i1 %inside, float %value, float 0.0
  ret float %diskval
checkerboard:
  %cv = call float @checker(float %x, float %y)
  ret float %cv
rotated:
  %sp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 1
  %cp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 2
  %sin = load double, ptr %sp, align 8
  %cos = load double, ptr %cp, align 8
  %xd = fpext float %x to double
  %yd = fpext float %y to double
  %xc = fmul double %xd, %cos
  %ys = fmul double %yd, %sin
  %xs = fmul double %xd, %sin
  %yc = fmul double %yd, %cos
  %tx = fadd double 10.0, %xc
  %ty = fadd double 10.0, %xs
  %xx = fsub double %tx, %ys
  %yy = fadd double %ty, %yc
  %rx = fptrunc double %xx to float
  %ry = fptrunc double %yy to float
  %check = call float @checker(float %rx, float %ry)
  %cd = fpext float %check to double
  %ratio = fdiv double %cd, 1.00006866455078125
  %rot = fptrunc double %ratio to float
  ret float %rot
gaussian:
  %gp = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 3
  %np = getelementptr %struct.PbrtFunction, ptr %fn, i64 0, i32 4
  %gain = load double, ptr %gp, align 8
  %norm = load double, ptr %np, align 8
  %xg = fpext float %x to double
  %yg = fpext float %y to double
  %dx = fsub double %xg, 0.5
  %dy = fsub double %yg, 0.5
  %dx2 = fmul double %dx, %dx
  %dy2 = fmul double %dy, %dy
  %ex = fmul double %dx2, -8.0
  %ey = fmul double %dy2, -8.0
  %fx = call double @pbrt_cpu_exp(double %ex)
  %fy = call double @pbrt_cpu_exp(double %ey)
  %gx = fmul double %gain, %fx
  %gy = fmul double %gain, %fy
  %product = fmul double %gx, %gy
  %density = fdiv double %product, %norm
  %gauss = fptrunc double %density to float
  ret float %gauss
}

; -1 skips a stratified grid, 0 accumulates a QMC sample, 1 emits a row.
define dso_local i32 @pbrt_function_action(i32 %kind, i32 %n, i1 %skip) nounwind memory(none) {
entry:
  br i1 %skip, label %which, label %report
which:
  switch i32 %kind, label %report [
    i32 2, label %halton
    i32 4, label %padded
    i32 6, label %stratified
  ]
stratified:
  %f = uitofp i32 %n to double
  %root = call double @llvm.sqrt.f64(double %f)
  %r = fptoui double %root to i32
  %square = mul i32 %r, %r
  %perfect = icmp eq i32 %square, %n
  %s = select i1 %perfect, i32 1, i32 -1
  ret i32 %s
padded:
  %prev = sub i32 %n, 1
  %rest = and i32 %n, %prev
  %power = icmp eq i32 %rest, 0
  %p = zext i1 %power to i32
  ret i32 %p
halton:
  %v = phi i32 [ %n, %which ], [ %next, %halton ]
  %rem = urem i32 %v, 6
  %next = udiv i32 %v, 6
  %exact = icmp eq i32 %rem, 0
  %nonzero = icmp ne i32 %v, 0
  %more = and i1 %exact, %nonzero
  br i1 %more, label %halton, label %halton_done
halton_done:
  %one = icmp eq i32 %v, 1
  %h = zext i1 %one to i32
  ret i32 %h
report:
  ret i32 1
}

; Draw all Halton permutation seeds before the Owen hashes. Each
; randomizer consumes only the low (second) word of the 64-bit hash.
define internal void @initialize_keys(ptr %keys, i64 %count, i32 %kind, i32 %mode) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  call void @lml_rng_init_default(ptr %rng)
  %halton = icmp eq i32 %kind, 2
  %digits = icmp eq i32 %mode, 1
  %permute = and i1 %halton, %digits
  %hash = xor i1 %permute, true
  %skip_perms = and i1 %halton, %hash
  br i1 %skip_perms, label %advance, label %dimension
advance:
  %distance = shl i64 %count, 1
  call void @lml_rng_advance(ptr %rng, i64 %distance)
  br label %dimension
dimension:
  %d = phi i64 [ 0, %entry ], [ 0, %advance ], [ 1, %end ]
  br label %loop
loop:
  %i = phi i64 [ 0, %dimension ], [ %next, %save ]
  br i1 %hash, label %high, label %save
high:
  %unused = call i32 @lml_rng_uniform_u32(ptr %rng)
  br label %save
save:
  %seed = call i32 @lml_rng_uniform_u32(ptr %rng)
  %slot = getelementptr [2 x i32], ptr %keys, i64 %i, i64 %d
  store i32 %seed, ptr %slot, align 4
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %loop, label %end
end:
  %first = icmp eq i64 %d, 0
  br i1 %first, label %dimension, label %done
done:
  ret void
}

define internal float @qmc(i32 %kind, i32 %mode, i64 %index, i32 %dim, i32 %seed) nounwind {
entry:
  %padded = icmp eq i32 %kind, 4
  br i1 %padded, label %sobol, label %halton
sobol:
  %sob = call float @pbrt_sobol_sample_mode(i64 %index, i32 %dim, i32 %seed, i32 %mode)
  ret float %sob
halton:
  switch i32 %mode, label %owen [
    i32 0, label %plain
    i32 1, label %permute
  ]
plain:
  %base = call float @pbrt_radical_inverse_indexed(i32 %dim, i64 %index)
  ret float %base
permute:
  %digit = call float @pbrt_halton_scrambled_radical_inverse(i32 %dim, i64 %index, i32 %seed)
  ret float %digit
owen:
  %scrambled = call float @pbrt_owen_scrambled_radical_inverse_indexed(i32 %dim, i64 %index, i32 %seed)
  ret float %scrambled
}

define internal double @stratified(ptr %fn, i64 %pixel, i32 %n, i32 %taken, i32 %nx) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %n64 = zext i32 %n to i64
  %seed = call i64 @lml_mix_bits(i64 %n64)
  call void @lml_rng_set_sequence(ptr %rng, i64 %pixel, i64 %seed)
  %ny = udiv i32 %n, %nx
  %w = uitofp i32 %nx to float
  %h = uitofp i32 %ny to float
  br label %xloop
xloop:
  %x = phi i32 [ 0, %entry ], [ %xnext, %xend ]
  %acc = phi float [ 0.0, %entry ], [ %sum, %xend ]
  %xf = uitofp i32 %x to float
  br label %yloop
yloop:
  %y = phi i32 [ 0, %xloop ], [ %ynext, %yloop ]
  %total = phi float [ %acc, %xloop ], [ %sum, %yloop ]
  %yf = uitofp i32 %y to float
  %jx = call float @pbrt_rng_uniform_f32(ptr %rng)
  %jy = call float @pbrt_rng_uniform_f32(ptr %rng)
  %px = fadd float %xf, %jx
  %py = fadd float %yf, %jy
  %u = fdiv float %px, %w
  %v = fdiv float %py, %h
  %value = call float @pbrt_function_eval(ptr %fn, float %u, float %v)
  %sum = fadd float %total, %value
  %ynext = add i32 %y, 1
  %ymore = icmp ult i32 %ynext, %ny
  br i1 %ymore, label %yloop, label %xend
xend:
  %xnext = add i32 %x, 1
  %xmore = icmp ult i32 %xnext, %nx
  br i1 %xmore, label %xloop, label %finish
finish:
  ; Each fresh grid replaces the old value. Cancel the common MSE divisor.
  %accepted = uitofp i32 %taken to float
  %spp = uitofp i32 %n to float
  %weighted = fmul float %sum, %accepted
  %average = fdiv float %weighted, %spp
  %wide = fpext float %average to double
  ret double %wide
}

define internal void @sample_tile(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr %pass) nounwind {
entry:
  %sampler = alloca %struct.PbrtSampler, align 8
  %sc = load ptr, ptr %pass, align 8
  %fn_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 1
  %sum_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 2
  %keys_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 3
  %n_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 4
  %taken_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 5
  %nx_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 6
  %fn = load ptr, ptr %fn_p, align 8
  %sums = load ptr, ptr %sum_p, align 8
  %keys = load ptr, ptr %keys_p, align 8
  %n = load i32, ptr %n_p, align 4
  %taken = load i32, ptr %taken_p, align 4
  %nx = load i32, ptr %nx_p, align 4
  %index = sub i32 %n, 1
  %index64 = zext i32 %index to i64
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %mode_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 45
  %kind = load i32, ptr %kind_p, align 4
  %mode = load i32, ptr %mode_p, align 4
  %lp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %tp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %rp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %left = load i32, ptr %lp, align 4
  %top = load i32, ptr %tp, align 4
  %right = load i32, ptr %rp, align 4
  %width = sub i32 %right, %left
  %has_keys = icmp ne ptr %keys, null
  switch i32 %kind, label %initialize [
    i32 2, label %yloop
    i32 4, label %yloop
    i32 6, label %yloop
  ]
initialize:
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %fhp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %fw = load i32, ptr %film, align 4
  %fh = load i32, ptr %fhp, align 4
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %sampler, i32 %kind, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %sampler, i32 %fw, i32 %fh)
  br label %yloop
yloop:
  %y = phi i32 [ %y0, %entry ], [ %y0, %entry ], [ %y0, %entry ], [ %y0, %initialize ], [ %ynext, %yend ]
  %more_y = icmp slt i32 %y, %y1
  br i1 %more_y, label %row, label %done
row:
  %dy = sub i32 %y, %top
  %off = mul i32 %dy, %width
  br label %xloop
xloop:
  %x = phi i32 [ %x0, %row ], [ %xnext, %xend ]
  %more_x = icmp slt i32 %x, %x1
  br i1 %more_x, label %sample, label %yend
sample:
  %dx = sub i32 %x, %left
  %pixel = add i32 %off, %dx
  %i = zext i32 %pixel to i64
  %dst = getelementptr double, ptr %sums, i64 %i
  switch i32 %kind, label %regular [
    i32 2, label %sequence
    i32 4, label %sequence
    i32 6, label %grid
  ]
grid:
  %grid_sum = call double @stratified(ptr %fn, i64 %i, i32 %n, i32 %taken, i32 %nx)
  store double %grid_sum, ptr %dst, align 8
  br label %xend
sequence:
  br i1 %has_keys, label %get_key, label %qmc
get_key:
  %kx = getelementptr [2 x i32], ptr %keys, i64 %i, i64 0
  %ky = getelementptr [2 x i32], ptr %keys, i64 %i, i64 1
  %sx = load i32, ptr %kx, align 4
  %sy = load i32, ptr %ky, align 4
  br label %qmc
qmc:
  %keyx = phi i32 [ 0, %sequence ], [ %sx, %get_key ]
  %keyy = phi i32 [ 0, %sequence ], [ %sy, %get_key ]
  %qx = call float @qmc(i32 %kind, i32 %mode, i64 %index64, i32 0, i32 %keyx)
  %qy = call float @qmc(i32 %kind, i32 %mode, i64 %index64, i32 1, i32 %keyy)
  br label %accumulate
regular:
  call void @pbrt_sampler_start_pixel(ptr %sampler, i32 %x, i32 %y, i32 %index, i32 0)
  %point = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %sampler)
  %ux = extractvalue %struct.Vec2f %point, 0
  %uy = extractvalue %struct.Vec2f %point, 1
  br label %accumulate
accumulate:
  %u = phi float [ %qx, %qmc ], [ %ux, %regular ]
  %v = phi float [ %qy, %qmc ], [ %uy, %regular ]
  %value = call float @pbrt_function_eval(ptr %fn, float %u, float %v)
  %wide = fpext float %value to double
  %old = load double, ptr %dst, align 8
  %new = fadd double %old, %wide
  store double %new, ptr %dst, align 8
  br label %xend
xend:
  %xnext = add i32 %x, 1
  br label %xloop
yend:
  %ynext = add i32 %y, 1
  br label %yloop
done:
  ret void
}

define dso_local float @pbrt_function_mse(ptr %sums, i64 %count, i32 %taken) nounwind memory(read) {
entry:
  %taken_d = uitofp i32 %taken to double
  %count_d = uitofp i64 %count to double
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %sum = phi double [ 0.0, %entry ], [ %acc, %loop ]
  %p = getelementptr double, ptr %sums, i64 %i
  %value = load double, ptr %p, align 8
  %estimate = fdiv double %value, %taken_d
  %diff = fsub double %estimate, 1.0
  %error = fmul double %diff, %diff
  %acc = fadd double %sum, %error
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %loop, label %done
done:
  %mean = fdiv double %acc, %count_d
  %result = fptrunc double %mean to float
  ret float %result
}

define internal i1 @append_row(ptr %buf, ptr %sums, i64 %count, i32 %taken, i32 %n) nounwind {
entry:
  %digits = alloca [32 x i8], align 1
  %mse = call float @pbrt_function_mse(ptr %sums, i64 %count, i32 %taken)
  %value = fpext float %mse to double
  %size = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %single = icmp eq i64 %size, 4
  %len = call i32 @pbrt_append_unit_decimal(ptr %digits, double %value, i1 %single)
  %valid = icmp sgt i32 %len, 0
  %a = call i32 @lml_buf_push_u32_dec(ptr %buf, i32 %n)
  %b = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  %c = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digits, i32 %len)
  %d = call i32 @lml_buf_push_u8(ptr %buf, i8 10)
  %ab = and i32 %a, %b
  %cd = and i32 %c, %d
  %abcd = and i32 %ab, %cd
  %appended = icmp ne i32 %abcd, 0
  %ok = and i1 %valid, %appended
  ret i1 %ok
}

define internal void @check_mean(ptr %sums, i64 %count, i32 %taken) nounwind {
entry:
  %digits = alloca [32 x i8], align 1
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %sum = phi double [ 0.0, %entry ], [ %acc, %loop ]
  %p = getelementptr double, ptr %sums, i64 %i
  %v = load double, ptr %p, align 8
  %acc = fadd double %sum, %v
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %count
  br i1 %more, label %loop, label %check
check:
  %t = uitofp i32 %taken to double
  %n = uitofp i64 %count to double
  %samples = fmul double %n, %t
  %mean = fdiv double %acc, %samples
  %lo = fcmp olt double %mean, f0x3FEFF7CED916872B
  %hi = fcmp ogt double %mean, f0x3FF004189374BC6A
  %warn = or i1 %lo, %hi
  br i1 %warn, label %warning, label %done
warning:
  %len = call i32 @pbrt_append_unit_decimal(ptr %digits, double %mean, i1 false)
  %end = getelementptr i8, ptr %digits, i32 %len
  store i8 0, ptr %end, align 1
  call void @pbrt_err(ptr @fn_warning)
  call void @pbrt_err(ptr %digits)
  call void @pbrt_err(ptr @fn_warning_tail)
  br label %done
done:
  ret void
}

define internal i1 @integrate(ptr %pass, ptr %buf, i64 %count) nounwind {
entry:
  %sc = load ptr, ptr %pass, align 8
  %sum_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 2
  %n_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 4
  %taken_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 5
  %nx_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 6
  %sums = load ptr, ptr %sum_p, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %skip_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %spp = load i32, ptr %spp_p, align 4
  %kind = load i32, ptr %kind_p, align 4
  %skip = load i32, ptr %skip_p, align 4
  %skip_bad = icmp ne i32 %skip, 0
  %grid = icmp eq i32 %kind, 6
  br label %loop
loop:
  %index = phi i32 [ 0, %entry ], [ %n, %end ]
  %taken = phi i32 [ 0, %entry ], [ %accepted, %end ]
  %n = add i32 %index, 1
  %action = call i32 @pbrt_function_action(i32 %kind, i32 %n, i1 %skip_bad)
  %ignore = icmp slt i32 %action, 0
  br i1 %ignore, label %end, label %sample
sample:
  %inc = add i32 %taken, 1
  store i32 %n, ptr %n_p, align 4
  store i32 %inc, ptr %taken_p, align 4
  br i1 %grid, label %sqrt, label %run
sqrt:
  %nd = uitofp i32 %n to double
  %root = call double @llvm.sqrt.f64(double %nd)
  %start = fptoui double %root to i32
  br label %factor
factor:
  %f = phi i32 [ %start, %sqrt ], [ %prev, %factor ]
  %rem = urem i32 %n, %f
  %exact = icmp eq i32 %rem, 0
  %prev = sub i32 %f, 1
  br i1 %exact, label %run, label %factor
run:
  %nx = phi i32 [ 1, %sample ], [ %f, %factor ]
  store i32 %nx, ptr %nx_p, align 4
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @sample_tile, ptr %pass)
  %report = icmp eq i32 %action, 1
  br i1 %report, label %append, label %end
append:
  %ok = call i1 @append_row(ptr %buf, ptr %sums, i64 %count, i32 %inc, i32 %n)
  br i1 %ok, label %end, label %fail
end:
  %accepted = phi i32 [ %taken, %loop ], [ %inc, %run ], [ %inc, %append ]
  %more = icmp ult i32 %n, %spp
  br i1 %more, label %loop, label %done
done:
  call void @check_mean(ptr %sums, i64 %count, i32 %accepted)
  ret i1 true
fail:
  ret i1 false
}

; Images are stored in FP32. PNG previews use v4's sRGB curve and the
; binary32 blue-noise dither, then round once in renderer precision.
define internal i8 @quantize(float %value, i32 %x, i32 %y) nounwind {
entry:
  %black = fcmp ole float %value, 0.0
  %white = fcmp oge float %value, 1.0
  %srgb = call float @pbrt_encode_srgb(float %value)
  %noise = call float @pbrt_bluenoise_unorm_f32(i32 0, i32 %x, i32 %y)
  %dither = fsub float %noise, 0.5
  %scaled = fmul float %srgb, 255.0
  %offset = fadd float %scaled, %dither
  %wide = fpext float %offset to double
  %shifted = fadd double %wide, 0.5
  %q = fptoui double %shifted to i32
  %sat = icmp uge i32 %q, 255
  %full = or i1 %white, %sat
  %byte = trunc i32 %q to i8
  %clamped = select i1 %full, i8 -1, i8 %byte
  %out = select i1 %black, i8 0, i8 %clamped
  ret i8 %out
}

define internal i1 @preview(ptr %fn, ptr %path, i32 %width, i32 %height) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %rng = alloca %struct.PbrtRNG, align 8
  %none = icmp eq ptr %path, null
  br i1 %none, label %no_image, label %check_path
check_path:
  %len = call i32 @lml_str_len(ptr %path)
  %empty = icmp eq i32 %len, 0
  br i1 %empty, label %no_image, label %extension
no_image:
  ret i1 true
extension:
  %long = icmp sge i32 %len, 4
  br i1 %long, label %match, label %init
match:
  %pos = sub i32 %len, 4
  %ext = getelementptr i8, ptr %path, i32 %pos
  %equal = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @png)
  %is_png = icmp ne i32 %equal, 0
  br label %init
init:
  %png = phi i1 [ false, %extension ], [ %is_png, %match ]
  %format = select i1 %png, i32 0, i32 2
  %encoding = zext i1 %png to i32
  %ok = call i32 @lml_img_init(ptr %img, i32 %width, i32 %height, i32 1, i32 %format, i32 %encoding)
  %allocated = icmp ne i32 %ok, 0
  br i1 %allocated, label %begin, label %fail
begin:
  %datap = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %data = load ptr, ptr %datap, align 8
  %w = uitofp i32 %width to float
  %h = uitofp i32 %height to float
  call void @lml_rng_init_default(ptr %rng)
  br label %yloop
yloop:
  %y = phi i32 [ 0, %begin ], [ %ynext, %row ]
  %yf = uitofp i32 %y to float
  br label %xloop
xloop:
  %x = phi i32 [ 0, %yloop ], [ %xnext, %pixel ]
  %xf = uitofp i32 %x to float
  br label %samples
samples:
  %i = phi i32 [ 0, %xloop ], [ %next, %samples ]
  %acc = phi float [ 0.0, %xloop ], [ %sum, %samples ]
  %jx = call float @pbrt_rng_uniform_f32(ptr %rng)
  %jy = call float @pbrt_rng_uniform_f32(ptr %rng)
  %ux = fadd float %xf, %jx
  %uy = fadd float %yf, %jy
  %u = fdiv float %ux, %w
  %v = fdiv float %uy, %h
  %sample = call float @pbrt_function_eval(ptr %fn, float %u, float %v)
  %sum = fadd float %acc, %sample
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 256
  br i1 %more, label %samples, label %store
store:
  %value = fdiv float %sum, 256.0
  br i1 %png, label %encode, label %linear
encode:
  %byte = call i8 @quantize(float %value, i32 %x, i32 %y)
  %base = mul i32 %y, %width
  %index = add i32 %base, %x
  %addr = getelementptr i8, ptr %data, i32 %index
  store i8 %byte, ptr %addr, align 1
  br label %pixel
linear:
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %value)
  br label %pixel
pixel:
  %xnext = add i32 %x, 1
  %more_x = icmp ult i32 %xnext, %width
  br i1 %more_x, label %xloop, label %row
row:
  %ynext = add i32 %y, 1
  %more_y = icmp ult i32 %ynext, %height
  br i1 %more_y, label %yloop, label %write
write:
  %res = call ptr @pbrt_image_write_error(ptr %path, ptr %img, ptr null, ptr null, ptr null)
  call void @lml_img_free(ptr %img)
  %written = icmp eq ptr %res, null
  br i1 %written, label %success, label %fail
success:
  ret i1 true
fail:
  %reason = phi ptr [ %res, %write ], [ @fn_image_alloc, %init ]
  call void @pbrt_report_image_error(ptr %path, ptr %reason)
  ret i1 false
}

define internal i1 @write_report(ptr %buf, ptr %strings, ptr %override) nounwind {
entry:
  %fallback = alloca %struct.LmlByteBuf, align 8
  %out_p = getelementptr ptr, ptr %strings, i64 1
  %out = load ptr, ptr %out_p, align 8
  %explicit = icmp ne ptr %out, null
  %selected = select i1 %explicit, ptr %out, ptr %override
  %known = icmp ne ptr %selected, null
  call void @lml_buf_init(ptr %fallback)
  br i1 %known, label %write, label %default
default:
  %name = load ptr, ptr %strings, align 8
  %a = call i32 @lml_buf_push_cstr(ptr %fallback, ptr %name)
  %b = call i32 @lml_buf_push_cstr(ptr %fallback, ptr @fn_suffix)
  %ab = and i32 %a, %b
  %ok = icmp ne i32 %ab, 0
  %def = load ptr, ptr %fallback, align 8
  br i1 %ok, label %write, label %done
write:
  %path = phi ptr [ %selected, %entry ], [ %def, %default ]
  %data = load ptr, ptr %buf, align 8
  %lenp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %len = load i32, ptr %lenp, align 4
  %size = zext i32 %len to i64
  %status = call i32 @pbrt_write_entire_file(ptr %path, ptr %data, i64 %size)
  %success = icmp ne i32 %status, 0
  br label %done
done:
  %result = phi i1 [ false, %default ], [ %success, %write ]
  call void @lml_buf_free(ptr %fallback)
  ret i1 %result
}

define dso_local i32 @pbrt_render_function(ptr %sc, ptr %override) nounwind {
entry:
  %fn = alloca %struct.PbrtFunction, align 8
  %pass = alloca %struct.FunctionPass, align 8
  %buf = alloca %struct.LmlByteBuf, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %width = sub i32 %x1, %x0
  %height = sub i32 %y1, %y0
  %w = zext i32 %width to i64
  %h = zext i32 %height to i64
  %count = mul i64 %w, %h
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %valid_spp = icmp sgt i32 %spp, 0
  %pos = icmp ne i64 %count, 0
  %fits = icmp ule i64 %count, 2147483647
  %area_ok = and i1 %pos, %fits
  %valid = and i1 %area_ok, %valid_spp
  br i1 %valid, label %setup, label %fail
setup:
  %strings = call ptr @pbrt_scene_function_strings(ptr %sc)
  %missing = icmp eq ptr %strings, null
  br i1 %missing, label %fail, label %image
image:
  %fid_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %fid = load i32, ptr %fid_p, align 4
  call void @pbrt_function_setup(ptr %fn, i32 %fid)
  %image_p = getelementptr ptr, ptr %strings, i64 2
  %path = load ptr, ptr %image_p, align 8
  %image_ok = call i1 @preview(ptr %fn, ptr %path, i32 %width, i32 %height)
  br i1 %image_ok, label %allocate, label %image_failed
image_failed:
  ret i32 0
allocate:
  %bytes = shl i64 %count, 3
  %sums = call ptr @lml_alloc_zero(i64 %bytes)
  %oom = icmp eq ptr %sums, null
  br i1 %oom, label %fail, label %randomization
randomization:
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %mode_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 45
  %kind = load i32, ptr %kind_p, align 4
  %mode = load i32, ptr %mode_p, align 4
  %halton = icmp eq i32 %kind, 2
  %padded = icmp eq i32 %kind, 4
  %qmc = or i1 %halton, %padded
  %random = icmp ne i32 %mode, 0
  %needs_keys = and i1 %qmc, %random
  br i1 %needs_keys, label %allocate_keys, label %begin
allocate_keys:
  %seeds = call ptr @lml_alloc(i64 %bytes)
  %failed = icmp eq ptr %seeds, null
  br i1 %failed, label %free_sums, label %init_keys
free_sums:
  call void @lml_free(ptr %sums)
  br label %fail
init_keys:
  call void @initialize_keys(ptr %seeds, i64 %count, i32 %kind, i32 %mode)
  br label %begin
begin:
  %keys = phi ptr [ null, %randomization ], [ %seeds, %init_keys ]
  %fn_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 1
  %sum_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 2
  %keys_p = getelementptr %struct.FunctionPass, ptr %pass, i64 0, i32 3
  store ptr %sc, ptr %pass, align 8
  store ptr %fn, ptr %fn_p, align 8
  store ptr %sums, ptr %sum_p, align 8
  store ptr %keys, ptr %keys_p, align 8
  call void @lml_buf_init(ptr %buf)
  %ok = call i1 @integrate(ptr %pass, ptr %buf, i64 %count)
  br i1 %ok, label %write, label %cleanup
write:
  %written = call i1 @write_report(ptr %buf, ptr %strings, ptr %override)
  br label %cleanup
cleanup:
  %success = phi i1 [ false, %begin ], [ %written, %write ]
  call void @lml_buf_free(ptr %buf)
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %sums)
  br i1 %success, label %done, label %fail
done:
  ret i32 1
fail:
  call void @pbrt_err(ptr @fn_failure)
  ret i32 0
}
