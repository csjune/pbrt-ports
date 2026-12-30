; lib/core/realistic_cam.ll -- Phase 6 RealisticCamera (spherical lens stack ray
; tracing with Snell's law + .dat lens file loader) and Camera::SampleWi / We
; (importance sampling for LightPath, BDPT, MLT).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }
%struct.CameraEvaluation = type { float, float, float, %struct.Vec2f }

; Lens element: curvatureRadius (m), thickness (m), eta, apertureRadius (m)
%struct.Bounds2f = type { float, float, float, float }
%struct.LensElement = type { float, float, float, float }
; 0 elements, 1 count, 2 rear z, 3 rear radius, 4 exit pupil bounds,
; 5 focus distance, 6 diagonal, 7 unfocused rear z, 8 aperture image,
; 9 image support radius, 10 front z, 11 aperture, 12 cap height, 13 area.
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LensStack = type {
  [32 x %struct.LensElement], i32, float, float, [64 x %struct.Bounds2f],
  float, float, float, %struct.PbrtImage, float, float, float, float, float
}
@g_lens_stacks = internal global [16 x %struct.LensStack] zeroinitializer, align 8
@g_lens_slots = internal global i32 0, align 4

declare i32 @llvm.cttz.i32(i32, i1 immarg)
declare float @llvm.floor.f32(float)
declare float @llvm.copysign.f32(float, float)
declare float @pbrt_cpu_expf(float)
declare float @pbrt_cpu_sinf(float)
declare float @pbrt_cpu_cosf(float)
declare i32 @lml_str_eq(ptr, ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @pbrt_warn(ptr)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @pbrt_image_init(ptr, i32, i32, i32, i32, i32)
declare void @pbrt_image_free(ptr)
declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32)
declare void @pbrt_image_set_channel(ptr, i32, i32, i32, float)
declare float @pbrt_add_then_next_up(float, float)
declare float @pbrt_diff_of_products(float, float, float, float)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_mat4_apply_ray_tmax(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare ptr @pbrt_read_entire_file(ptr, ptr)
declare void @lml_free(ptr)
declare i32 @lml_parse_f32(ptr, ptr, ptr)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f)
declare i32 @pbrt_refract(%struct.Vec3f, %struct.Vec3f, float, ptr, ptr)
declare float @pbrt_radical_inverse_indexed(i32, i64)

; Every camera owns a slot until scene destruction. Free the image before
; publishing the slot so independent scene loads may safely reuse it.
define dso_local void @pbrt_realistic_lens_release(i32 %id) nounwind {
entry:
  %valid = icmp ult i32 %id, 16
  br i1 %valid, label %release, label %done
release:
  %index = zext nneg i32 %id to i64
  %stk = getelementptr inbounds [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %index
  %image = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 8
  call void @pbrt_image_free(ptr %image)
  store %struct.LensStack zeroinitializer, ptr %stk, align 8
  %bit = shl i32 1, %id
  %keep = xor i32 %bit, -1
  %old = atomicrmw and ptr @g_lens_slots, i32 %keep release, align 4
  br label %done
done:
  ret void
}

@mask_gaussian = private unnamed_addr constant [9 x i8] c"gaussian\00", align 1
@mask_square = private unnamed_addr constant [7 x i8] c"square\00", align 1
@mask_pentagon = private unnamed_addr constant [9 x i8] c"pentagon\00", align 1
@mask_star = private unnamed_addr constant [5 x i8] c"star\00", align 1

define dso_local i32 @pbrt_aperture_kind(ptr %name) nounwind {
entry:
  %g = call i32 @lml_str_eq(ptr %name, ptr @mask_gaussian)
  %s = call i32 @lml_str_eq(ptr %name, ptr @mask_square)
  %p = call i32 @lml_str_eq(ptr %name, ptr @mask_pentagon)
  %r = call i32 @lml_str_eq(ptr %name, ptr @mask_star)
  %gaussian = icmp ne i32 %g, 0
  %square = icmp ne i32 %s, 0
  %pentagon = icmp ne i32 %p, 0
  %star = icmp ne i32 %r, 0
  %a = select i1 %gaussian, i32 1, i32 0
  %b = select i1 %square, i32 2, i32 %a
  %c = select i1 %pentagon, i32 5, i32 %b
  %d = select i1 %star, i32 10, i32 %c
  ret i32 %d
}

define internal void @aperture_vertices(ptr %vertices, i32 %n) nounwind {
entry:
  %star = icmp eq i32 %n, 10
  %a = call float @pbrt_cpu_cosf(float f0x3FA0D97C)
  %b = call float @pbrt_cpu_cosf(float f0x3F20D97C)
  %inner = fdiv float %a, %b
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %j = sub i32 9, %i
  %even = shl i32 %i, 1
  %index = select i1 %star, i32 %j, i32 %even
  %k = sitofp i32 %index to float
  %t = fmul float f0x40490FDB, %k
  %angle = fdiv float %t, 5.0
  %s = call float @pbrt_cpu_sinf(float %angle)
  %c = call float @pbrt_cpu_cosf(float %angle)
  %parity = and i32 %j, 1
  %outer = icmp ne i32 %parity, 0
  %rs = select i1 %outer, float 1.0, float %inner
  %r = select i1 %star, float %rs, float f0x3F4CCCCD
  %vx = select i1 %star, float %c, float %s
  %vy = select i1 %star, float %s, float %c
  %x = fmul float %r, %vx
  %y = fmul float %r, %vy
  %v0 = insertvalue %struct.Vec2f poison, float %x, 0
  %v = insertvalue %struct.Vec2f %v0, float %y, 1
  %dst = getelementptr inbounds %struct.Vec2f, ptr %vertices, i32 %i
  store %struct.Vec2f %v, ptr %dst, align 4
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  ret void
}

define internal float @aperture_shape(float %x, float %y, i32 %n, ptr %vertices) nounwind {
entry:
  switch i32 %n, label %polygon [
    i32 1, label %gaussian
    i32 2, label %square
  ]
gaussian:
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %d = fadd float %xx, %yy
  %neg = fneg float %d
  %v = call float @pbrt_cpu_expf(float %neg)
  %edge = call float @pbrt_cpu_expf(float -1.0)
  %raw = fsub float %v, %edge
  %value = call float @llvm.maxnum.f32(float 0.0, float %raw)
  ret float %value
square:
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %sx = fcmp olt float %ax, 0.5
  %sy = fcmp olt float %ay, 0.5
  %inside = and i1 %sx, %sy
  %sq = select i1 %inside, float 4.0, float 0.0
  ret float %sq
polygon:
  %last = sub i32 %n, 1
  %lp = getelementptr inbounds %struct.Vec2f, ptr %vertices, i32 %last
  %initial = load %struct.Vec2f, ptr %lp, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %polygon ], [ %next, %loop ]
  %a = phi %struct.Vec2f [ %initial, %polygon ], [ %b, %loop ]
  %winding = phi i32 [ 0, %polygon ], [ %sum, %loop ]
  %bp = getelementptr inbounds %struct.Vec2f, ptr %vertices, i32 %i
  %b = load %struct.Vec2f, ptr %bp, align 4
  %x0 = extractvalue %struct.Vec2f %a, 0
  %y0 = extractvalue %struct.Vec2f %a, 1
  %x1 = extractvalue %struct.Vec2f %b, 0
  %y1 = extractvalue %struct.Vec2f %b, 1
  %dx = fsub float %x, %x0
  %dy = fsub float %y, %y0
  %ex = fsub float %x1, %x0
  %ey = fsub float %y1, %y0
  %da = fmul float %dx, %ey
  %db = fmul float %dy, %ex
  %positive = fcmp ogt float %da, %db
  %negative = fcmp olt float %da, %db
  %below0 = fcmp ole float %y0, %y
  %below1 = fcmp ole float %y1, %y
  %crossed = xor i1 %below0, %below1
  %up = select i1 %positive, i32 1, i32 0
  %down = select i1 %negative, i32 -1, i32 0
  %delta = select i1 %below0, i32 %up, i32 %down
  %step = select i1 %crossed, i32 %delta, i32 0
  %sum = add i32 %winding, %step
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %n
  br i1 %more, label %loop, label %done
done:
  %in = icmp ne i32 %sum, 0
  %result = uitofp i1 %in to float
  ret float %result
}

; Decode one or three channels, flip vertically and normalize the stop's
; integral to the area pi of the unit disk. The mask remains FP32 in FP64.
define internal i1 @load_aperture(ptr %stk, ptr %name) nounwind {
entry:
  %vertices = alloca [10 x %struct.Vec2f], align 8
  %src = alloca %struct.PbrtImage, align 8
  store %struct.PbrtImage zeroinitializer, ptr %src, align 8
  %dst = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 8
  %kind = call i32 @pbrt_aperture_kind(ptr %name)
  %input = icmp eq i32 %kind, 0
  br i1 %input, label %decode, label %builtin
decode:
  %loaded = call i32 @pbrt_image_read(ptr %name, ptr %src)
  %read = icmp ne i32 %loaded, 0
  br i1 %read, label %dimensions, label %fail
dimensions:
  %data = load %struct.PbrtImage, ptr %src, align 8
  %width = extractvalue %struct.PbrtImage %data, 0
  %height = extractvalue %struct.PbrtImage %data, 1
  %channels = extractvalue %struct.PbrtImage %data, 2
  %wok = icmp sgt i32 %width, 0
  %hok = icmp sgt i32 %height, 0
  %sizeok = and i1 %wok, %hok
  %mono = icmp eq i32 %channels, 1
  %rgb = icmp sge i32 %channels, 3
  %chok = or i1 %mono, %rgb
  %valid = and i1 %sizeok, %chok
  br i1 %valid, label %init, label %fail
builtin:
  %poly = icmp sge i32 %kind, 5
  br i1 %poly, label %polygon, label %init
polygon:
  call void @aperture_vertices(ptr %vertices, i32 %kind)
  br label %init
init:
  %w = phi i32 [ 256, %builtin ], [ 256, %polygon ], [ %width, %dimensions ]
  %h = phi i32 [ 256, %builtin ], [ 256, %polygon ], [ %height, %dimensions ]
  %color = phi i1 [ false, %builtin ], [ false, %polygon ], [ %rgb, %dimensions ]
  %init_result = call i32 @pbrt_image_init(ptr %dst, i32 %w, i32 %h, i32 1, i32 2, i32 0)
  %allocated = icmp ne i32 %init_result, 0
  br i1 %allocated, label %setup, label %fail
setup:
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %last = sub i32 %h, 1
  br label %loop
loop:
  %x = phi i32 [ 0, %setup ], [ %xn, %advance ]
  %y = phi i32 [ 0, %setup ], [ %yn, %advance ]
  %sum = phi float [ 0.0, %setup ], [ %total, %advance ]
  %limit = phi float [ 0.0, %setup ], [ %max2, %advance ]
  %sy = sub i32 %last, %y
  %xf = sitofp i32 %x to float
  %yf = sitofp i32 %y to float
  %tx = fmul float %xf, 2.0
  %ty = fmul float %yf, 2.0
  %cx = fadd float %tx, 1.0
  %cy = fadd float %ty, 1.0
  br i1 %input, label %pixel, label %shape
pixel:
  %red = call float @pbrt_image_get_channel(ptr %src, i32 %x, i32 %sy, i32 0, i32 0)
  br i1 %color, label %average, label %write
average:
  %green = call float @pbrt_image_get_channel(ptr %src, i32 %x, i32 %sy, i32 1, i32 0)
  %blue = call float @pbrt_image_get_channel(ptr %src, i32 %x, i32 %sy, i32 2, i32 0)
  %rg = fadd float %red, %green
  %all = fadd float %rg, %blue
  %gray = fdiv float %all, 3.0
  br label %write
shape:
  %fx = fdiv float %cx, %wf
  %fy = fdiv float %cy, %hf
  %u = fsub float %fx, 1.0
  %v = fsub float 1.0, %fy
  %sh = call float @aperture_shape(float %u, float %v, i32 %kind, ptr %vertices)
  br label %write
write:
  %value = phi float [ %red, %pixel ], [ %gray, %average ], [ %sh, %shape ]
  call void @pbrt_image_set_channel(ptr %dst, i32 %x, i32 %y, i32 0, float %value)
  %stored = call float @pbrt_image_get_channel(ptr %dst, i32 %x, i32 %y, i32 0, i32 0)
  %total = fadd float %sum, %stored
  %active = fcmp one float %value, 0.0
  br i1 %active, label %footprint, label %advance
footprint:
  %ox = fsub float %cx, %wf
  %oy = fsub float %cy, %hf
  %ax = call float @llvm.fabs.f32(float %ox)
  %ay = call float @llvm.fabs.f32(float %oy)
  %ex = fadd float %ax, 2.0
  %ey = fadd float %ay, 2.0
  %dx = fdiv float %ex, %wf
  %dy = fdiv float %ey, %hf
  %dx2 = fmul float %dx, %dx
  %dy2 = fmul float %dy, %dy
  %d2 = fadd float %dx2, %dy2
  %larger = call float @llvm.maxnum.f32(float %limit, float %d2)
  br label %advance
advance:
  %max2 = phi float [ %limit, %write ], [ %larger, %footprint ]
  %x1 = add i32 %x, 1
  %end = icmp eq i32 %x1, %w
  %inc = zext i1 %end to i32
  %xn = select i1 %end, i32 0, i32 %x1
  %yn = add i32 %y, %inc
  %more = icmp slt i32 %yn, %h
  br i1 %more, label %loop, label %finish
finish:
  %pos = fcmp ogt float %total, 0.0
  %finite = fcmp olt float %total, f0x7F800000
  %ok = and i1 %pos, %finite
  br i1 %ok, label %normalize, label %fail
normalize:
  call void @pbrt_image_free(ptr %src)
  %w64 = zext nneg i32 %w to i64
  %h64 = zext nneg i32 %h to i64
  %n = mul i64 %w64, %h64
  %nf = sitofp i64 %n to float
  %mean = fdiv float %total, %nf
  %scale = fdiv float f0x3F490FDB, %mean
  %radius = call float @llvm.sqrt.f32(float %max2)
  %expanded = call float @pbrt_add_then_next_up(float %radius, float 0.0)
  %rp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  store float %expanded, ptr %rp, align 4
  br label %scale_loop
scale_loop:
  %ix = phi i32 [ 0, %normalize ], [ %ixn, %scale_loop ]
  %iy = phi i32 [ 0, %normalize ], [ %iyn, %scale_loop ]
  %old = call float @pbrt_image_get_channel(ptr %dst, i32 %ix, i32 %iy, i32 0, i32 0)
  %new = fmul float %old, %scale
  call void @pbrt_image_set_channel(ptr %dst, i32 %ix, i32 %iy, i32 0, float %new)
  %ix1 = add i32 %ix, 1
  %row_end = icmp eq i32 %ix1, %w
  %increment = zext i1 %row_end to i32
  %ixn = select i1 %row_end, i32 0, i32 %ix1
  %iyn = add i32 %iy, %increment
  %again = icmp slt i32 %iyn, %h
  br i1 %again, label %scale_loop, label %done
done:
  ret i1 true
fail:
  call void @pbrt_image_free(ptr %src)
  call void @pbrt_image_free(ptr %dst)
  store %struct.PbrtImage zeroinitializer, ptr %dst, align 8
  ret i1 false
}

define internal float @stop_texel(ptr %image, i32 %w, i32 %h, i32 %x, i32 %y) nounwind {
entry:
  %xok = icmp ult i32 %x, %w
  %yok = icmp ult i32 %y, %h
  %inside = and i1 %xok, %yok
  br i1 %inside, label %read, label %black
read:
  %v = call float @pbrt_image_get_channel(ptr %image, i32 %x, i32 %y, i32 0, i32 0)
  ret float %v
black:
  ret float 0.0
}

define internal float @stop_transmission(ptr %stk, %struct.Vec3f %p, float %radius) nounwind {
entry:
  %rp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  %support = load float, ptr %rp, align 4
  %limit = fmul float %support, %radius
  %max2 = fmul float %limit, %limit
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %xx = fmul float %px, %px
  %yy = fmul float %py, %py
  %d2 = fadd float %xx, %yy
  %inside = fcmp ole float %d2, %max2
  %positive = fcmp ogt float %radius, 0.0
  %valid = and i1 %inside, %positive
  br i1 %valid, label %project, label %black
project:
  %image = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 8
  %hp = getelementptr inbounds %struct.PbrtImage, ptr %image, i64 0, i32 1
  %w = load i32, ptr %image, align 4
  %h = load i32, ptr %hp, align 4
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %x0 = fdiv float %px, %radius
  %y0 = fdiv float %py, %radius
  %x1 = fadd float %x0, 1.0
  %y1 = fadd float %y0, 1.0
  %u = fmul float %x1, 0.5
  %v = fmul float %y1, 0.5
  %tx = fmul float %u, %wf
  %ty = fmul float %v, %hf
  %x = fsub float %tx, 0.5
  %y = fsub float %ty, 0.5
  %xlo = fcmp ogt float %x, -1.0
  %ylo = fcmp ogt float %y, -1.0
  %xhi = fcmp olt float %x, %wf
  %yhi = fcmp olt float %y, %hf
  %xok = and i1 %xlo, %xhi
  %yok = and i1 %ylo, %yhi
  %ok = and i1 %xok, %yok
  br i1 %ok, label %sample, label %black
sample:
  %fx = call float @llvm.floor.f32(float %x)
  %fy = call float @llvm.floor.f32(float %y)
  %ix = fptosi float %fx to i32
  %iy = fptosi float %fy to i32
  %jx = add i32 %ix, 1
  %jy = add i32 %iy, 1
  %dx = fsub float %x, %fx
  %dy = fsub float %y, %fy
  %cx = fsub float 1.0, %dx
  %cy = fsub float 1.0, %dy
  %a = call float @stop_texel(ptr %image, i32 %w, i32 %h, i32 %ix, i32 %iy)
  %b = call float @stop_texel(ptr %image, i32 %w, i32 %h, i32 %jx, i32 %iy)
  %c = call float @stop_texel(ptr %image, i32 %w, i32 %h, i32 %ix, i32 %jy)
  %d = call float @stop_texel(ptr %image, i32 %w, i32 %h, i32 %jx, i32 %jy)
  %wa = fmul float %cx, %cy
  %wb = fmul float %dx, %cy
  %wc = fmul float %cx, %dy
  %wd = fmul float %dx, %dy
  %va = fmul float %wa, %a
  %vb = fmul float %wb, %b
  %vc = fmul float %wc, %c
  %vd = fmul float %wd, %d
  %ab = fadd float %va, %vb
  %abc = fadd float %ab, %vc
  %result = fadd float %abc, %vd
  ret float %result
black:
  ret float 0.0
}

@mask_error = private unnamed_addr constant [53 x i8] c"Could not load aperture image, using circular stops.\00", align 1

; ============================================================================
; Parse .dat Lens File into @g_lens_stacks
; ============================================================================

define dso_local i32 @pbrt_realistic_lens_load(ptr %path, float %aperture_diam, float %focus_dist) nounwind {
entry:
  %id = call i32 @pbrt_realistic_lens_load_mask(ptr %path, float %aperture_diam, float %focus_dist, float 35.0, ptr null)
  ret i32 %id
}

define dso_local i32 @pbrt_realistic_lens_load_mask(ptr %path, float %aperture_diam, float %focus_dist, float %diagonal, ptr %mask) nounwind {
entry:
  %flen = alloca i64, align 8
  %val = alloca float, align 4
  %endp = alloca ptr, align 8
  %row = alloca [4 x float], align 4

  %cnt0 = load atomic i32, ptr @g_lens_slots acquire, align 4
  br label %cas_slot
cas_slot:
  %cnt = phi i32 [ %cnt0, %entry ], [ %cnt_cur, %try_claim ]
  %available = xor i32 %cnt, 65535
  %full = icmp eq i32 %available, 0
  br i1 %full, label %ret_neg, label %try_claim
try_claim:
  %lid = call i32 @llvm.cttz.i32(i32 %available, i1 true)
  %bit = shl i32 1, %lid
  %cnt1 = or i32 %cnt, %bit
  %cas = cmpxchg ptr @g_lens_slots, i32 %cnt, i32 %cnt1 acq_rel acquire, align 4
  %cnt_cur = extractvalue { i32, i1 } %cas, 0
  %claimed = extractvalue { i32, i1 } %cas, 1
  br i1 %claimed, label %alloc_slot, label %cas_slot
ret_neg:
  ret i32 -1

alloc_slot:
  %lid64 = sext i32 %lid to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %lid64
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rr_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 3
  %fd_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 5
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %orz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 7

  ; Default single biconvex thin lens fallback if file missing
  store i32 0, ptr %cnt_p, align 4
  store float f0x3D4CCCCD, ptr %rz_p, align 4 ; 0.05m
  store float f0x3C75C28F, ptr %rr_p, align 4 ; 0.015m
  store float %focus_dist, ptr %fd_p, align 4
  %diag_m = fmul float %diagonal, f0x3A83126F
  store float %diag_m, ptr %diag_p, align 4
  %support_p = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  store float 1.0, ptr %support_p, align 4
  store float f0x3D4CCCCD, ptr %orz_p, align 4

  %no_p = icmp eq ptr %path, null
  br i1 %no_p, label %init_fallback, label %read_f

read_f:
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %no_b = icmp eq ptr %buf, null
  br i1 %no_b, label %init_fallback, label %parse_init

parse_init:
  %len = load i64, ptr %flen, align 8
  %end_buf = getelementptr i8, ptr %buf, i64 %len
  br label %line_loop

line_loop:
  %p = phi ptr [ %buf, %parse_init ], [ %p_next, %line_next ]
  %ne = phi i32 [ 0, %parse_init ], [ %ne_next, %line_next ]
  %eof = icmp uge ptr %p, %end_buf
  %maxed = icmp sge i32 %ne, 32
  %stop = or i1 %eof, %maxed
  br i1 %stop, label %parse_done, label %skip_ws

skip_ws:
  %pw = phi ptr [ %p, %line_loop ], [ %pw1, %ws_adv ]
  %ew = icmp uge ptr %pw, %end_buf
  br i1 %ew, label %parse_done, label %chk_ch
chk_ch:
  %ch = load i8, ptr %pw, align 1
  %is_sp = icmp eq i8 %ch, 32
  %is_tb = icmp eq i8 %ch, 9
  %is_cr = icmp eq i8 %ch, 13
  %is_nl = icmp eq i8 %ch, 10
  %w0 = or i1 %is_sp, %is_tb
  %w1 = or i1 %is_cr, %is_nl
  %ws = or i1 %w0, %w1
  br i1 %ws, label %ws_adv, label %chk_comment
ws_adv:
  %pw1 = getelementptr i8, ptr %pw, i64 1
  br label %skip_ws

chk_comment:
  %is_hash = icmp eq i8 %ch, 35 ; '#'
  br i1 %is_hash, label %skip_line, label %read_row

skip_line:
  %ps = phi ptr [ %pw, %chk_comment ], [ %ps1, %sl_adv ]
  %es = icmp uge ptr %ps, %end_buf
  br i1 %es, label %parse_done, label %sl_chk
sl_chk:
  %sc = load i8, ptr %ps, align 1
  %snl = icmp eq i8 %sc, 10
  %ps1 = getelementptr i8, ptr %ps, i64 1
  br i1 %snl, label %line_next_s, label %sl_adv
sl_adv:
  br label %skip_line
line_next_s:
  br label %line_next

read_row:
  br label %f_loop
f_loop:
  %fi = phi i32 [ 0, %read_row ], [ %fi1, %f_next ]
  %fp = phi ptr [ %pw, %read_row ], [ %fp_n, %f_next ]
  %fdone = icmp sge i32 %fi, 4
  br i1 %fdone, label %store_elem, label %f_ws
f_ws:
  %fw = phi ptr [ %fp, %f_loop ], [ %fw1, %f_ws_a ]
  %few = icmp uge ptr %fw, %end_buf
  br i1 %few, label %parse_done, label %f_ws_c
f_ws_c:
  %fc = load i8, ptr %fw, align 1
  %fsp = icmp eq i8 %fc, 32
  %ftb = icmp eq i8 %fc, 9
  %fws = or i1 %fsp, %ftb
  br i1 %fws, label %f_ws_a, label %f_parse
f_ws_a:
  %fw1 = getelementptr i8, ptr %fw, i64 1
  br label %f_ws
f_parse:
  %ok_f = call i32 @lml_parse_f32(ptr %fw, ptr %endp, ptr %val)
  %ok_b = icmp ne i32 %ok_f, 0
  br i1 %ok_b, label %f_next, label %skip_bad_line
f_next:
  %v = load float, ptr %val, align 4
  %fi64 = sext i32 %fi to i64
  %rp = getelementptr [4 x float], ptr %row, i64 0, i64 %fi64
  store float %v, ptr %rp, align 4
  %fp_n = load ptr, ptr %endp, align 8
  %fi1 = add i32 %fi, 1
  br label %f_loop

skip_bad_line:
  %pbl = phi ptr [ %fw, %f_parse ], [ %pbl1, %sbl_a ]
  %ebl = icmp uge ptr %pbl, %end_buf
  br i1 %ebl, label %parse_done, label %sbl_c
sbl_c:
  %blc = load i8, ptr %pbl, align 1
  %blnl = icmp eq i8 %blc, 10
  %pbl1 = getelementptr i8, ptr %pbl, i64 1
  br i1 %blnl, label %line_next_b, label %sbl_a
sbl_a:
  br label %skip_bad_line
line_next_b:
  br label %line_next

store_elem:
  %r0p = getelementptr [4 x float], ptr %row, i64 0, i64 0
  %r1p = getelementptr [4 x float], ptr %row, i64 0, i64 1
  %r2p = getelementptr [4 x float], ptr %row, i64 0, i64 2
  %r3p = getelementptr [4 x float], ptr %row, i64 0, i64 3
  %rad_mm = load float, ptr %r0p, align 4
  %thk_mm = load float, ptr %r1p, align 4
  %eta_v = load float, ptr %r2p, align 4
  %ap_mm = load float, ptr %r3p, align 4
  ; Lens dimensions are in mm, with diameter rather than radius.
  %rad_m = fdiv float %rad_mm, 1000.0
  %thk_m = fdiv float %thk_mm, 1000.0
  %apr_m0 = fdiv float %ap_mm, 2000.0
  %is_stop = fcmp oeq float %rad_mm, 0.0
  %has_ap = fcmp ogt float %aperture_diam, 0.0
  %use_ap = and i1 %is_stop, %has_ap
  %req_r = fdiv float %aperture_diam, 2000.0
  %ap_cl = call float @llvm.minnum.f32(float %apr_m0, float %req_r)
  %apr_m = select i1 %use_ap, float %ap_cl, float %apr_m0

  %ne64 = sext i32 %ne to i64
  %ep = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %ne64
  %ef0 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 0
  %ef1 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 1
  %ef2 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 2
  %ef3 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 3
  store float %rad_m, ptr %ef0, align 4
  store float %thk_m, ptr %ef1, align 4
  store float %eta_v, ptr %ef2, align 4
  store float %apr_m, ptr %ef3, align 4
  %ne1 = add i32 %ne, 1
  br label %line_next

line_next:
  %p_next = phi ptr [ %ps1, %line_next_s ], [ %pbl1, %line_next_b ], [ %fp, %store_elem ]
  %ne_next = phi i32 [ %ne, %line_next_s ], [ %ne, %line_next_b ], [ %ne1, %store_elem ]
  br label %line_loop

parse_done:
  %ne_fin = phi i32 [ %ne, %line_loop ], [ %ne, %skip_ws ], [ %ne, %skip_line ], [ %ne, %f_ws ], [ %ne, %skip_bad_line ]
  call void @lml_free(ptr %buf)
  %has_el = icmp sgt i32 %ne_fin, 0
  br i1 %has_el, label %finalize_stack, label %init_fallback

init_fallback:
  ; Simple 50mm f/2.8 doublet fallback
  %e0 = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 0
  %e1 = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 1
  %e0_0 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 0
  %e0_1 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 1
  %e0_2 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 2
  %e0_3 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 3
  store float f0x3D4CCCCD, ptr %e0_0, align 4 ; +50mm
  store float f0x3BA3D70A, ptr %e0_1, align 4 ; 5mm
  store float 1.5, ptr %e0_2, align 4
  store float f0x3C75C28F, ptr %e0_3, align 4 ; 15mm
  %e1_0 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 0
  %e1_1 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 1
  %e1_2 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 2
  %e1_3 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 3
  store float f0xBD4CCCCD, ptr %e1_0, align 4 ; -50mm
  store float f0x3D4CCCCD, ptr %e1_1, align 4 ; 50mm back focus
  store float 1.0, ptr %e1_2, align 4
  store float f0x3C75C28F, ptr %e1_3, align 4
  store i32 2, ptr %cnt_p, align 4
  store float f0x3D4CCCCD, ptr %rz_p, align 4
  store float f0x3C75C28F, ptr %rr_p, align 4
  store float f0x3D4CCCCD, ptr %orz_p, align 4
  br label %configure

finalize_stack:
  store i32 %ne_fin, ptr %cnt_p, align 4
  %last_i = sub i32 %ne_fin, 1
  %last64 = sext i32 %last_i to i64
  %le = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %last64
  %lth_p = getelementptr %struct.LensElement, ptr %le, i64 0, i32 1
  %lap_p = getelementptr %struct.LensElement, ptr %le, i64 0, i32 3
  %lth = load float, ptr %lth_p, align 4
  %lap = load float, ptr %lap_p, align 4
  store float %lth, ptr %rz_p, align 4
  store float %lap, ptr %rr_p, align 4
  store float %lth, ptr %orz_p, align 4
  br label %configure
configure:
  %have_mask = icmp ne ptr %mask, null
  br i1 %have_mask, label %load, label %focus
load:
  %loaded = call i1 @load_aperture(ptr %stk, ptr %mask)
  br i1 %loaded, label %focus, label %warn
warn:
  call void @pbrt_warn(ptr @mask_error)
  br label %focus
focus:
  call void @focus_thick_lens(ptr %stk, float %focus_dist)
  call void @compute_exit_pupil_bounds(ptr %stk)
  ret i32 %lid
}

define dso_local void @pbrt_realistic_lens_set_diagonal(i32 %lens_id, float %diag_mm) nounwind {
entry:
  %ok0 = icmp sge i32 %lens_id, 0
  %ok1 = icmp slt i32 %lens_id, 16
  %ok_d = fcmp ogt float %diag_mm, 0.0
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok_d
  br i1 %ok, label %chk_chg, label %ret
chk_chg:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %old_diag = load float, ptr %diag_p, align 4
  %diag_m = fmul float %diag_mm, f0x3A83126F
  %chg = fcmp one float %diag_m, %old_diag
  br i1 %chg, label %update, label %ret
update:
  store float %diag_m, ptr %diag_p, align 4
  %orz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 7
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %fd_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 5
  %orz = load float, ptr %orz_p, align 4
  store float %orz, ptr %rz_p, align 4
  %cnt = load i32, ptr %cnt_p, align 4
  %has_el = icmp sgt i32 %cnt, 0
  br i1 %has_el, label %rest_last, label %refocus
rest_last:
  %li = sub i32 %cnt, 1
  %li64 = sext i32 %li to i64
  %lth_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %li64, i32 1
  store float %orz, ptr %lth_p, align 4
  br label %refocus
refocus:
  %fdist = load float, ptr %fd_p, align 4
  call void @focus_thick_lens(ptr %stk, float %fdist)
  call void @compute_exit_pupil_bounds(ptr %stk)
  br label %ret
ret:
  ret void
}

define dso_local float @pbrt_realistic_lens_rear_z(i32 %lens_id) nounwind memory(read) {
entry:
  %ok0 = icmp sge i32 %lens_id, 0
  %ok1 = icmp slt i32 %lens_id, 16
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %ld, label %ret0
ld:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rz = load float, ptr %rz_p, align 4
  ret float %rz
ret0:
  ret float 0.0
}

; Intersect ray with spherical lens element centered at (0, 0, zCenter) of radius R
define internal i32 @lens_intersect_sphere(float %R, float %zCenter, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_t, ptr %out_n) nounwind {
entry:
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz0 = extractvalue %struct.Vec3f %ro, 2
  %oz = fsub float %oz0, %zCenter
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %a0 = fmul float %dx, %dx
  %a1.mul = fmul float %dy, %dy
  %a1 = fadd float %a0, %a1.mul
  %a.mul = fmul float %dz, %dz
  %a = fadd float %a1, %a.mul
  %a_bad = fcmp ule float %a, 0.0
  br i1 %a_bad, label %miss, label %solve
solve:
  %b0 = fmul float %dx, %ox
  %b1.mul = fmul float %dy, %oy
  %b1 = fadd float %b0, %b1.mul
  %b2.mul = fmul float %dz, %oz
  %b2 = fadd float %b1, %b2.mul
  %b = fmul float 2.0, %b2
  %c0 = fmul float %ox, %ox
  %c1.mul = fmul float %oy, %oy
  %c1 = fadd float %c0, %c1.mul
  %c2.mul = fmul float %oz, %oz
  %c2 = fadd float %c1, %c2.mul
  %R2 = fmul float %R, %R
  %c = fsub float %c2, %R2

  %ac4 = fmul float 4.0, %a
  %disc = call float @pbrt_diff_of_products(float %b, float %b, float %ac4, float %c)
  %bad = fcmp ult float %disc, 0.0
  br i1 %bad, label %miss, label %roots

roots:
  %rdisc = call float @llvm.sqrt.f32(float %disc)
  %root = call float @llvm.copysign.f32(float %rdisc, float %b)
  %bs = fadd float %b, %root
  %q = fmul float -0.5, %bs
  %t0a = fdiv float %q, %a
  %qz = fcmp oeq float %q, 0.0
  %t1d = fdiv float %c, %q
  %t1a = select i1 %qz, float %t0a, float %t1d
  %sw = fcmp ogt float %t0a, %t1a
  %t0 = select i1 %sw, float %t1a, float %t0a
  %t1 = select i1 %sw, float %t0a, float %t1a

  ; Pick closer/further root depending on sign of ray.d.z and R (matching pbrt-v4)
  %dz_pos = fcmp ogt float %dz, 0.0
  %r_pos = fcmp ogt float %R, 0.0
  %use_closer = xor i1 %dz_pos, %r_pos
  %t = select i1 %use_closer, float %t0, float %t1
  %t_bad = fcmp ult float %t, 0.0
  br i1 %t_bad, label %miss, label %hit

hit:
  %hx.mul = fmul float %t, %dx
  %hx = fadd float %ox, %hx.mul
  %hy.mul = fmul float %t, %dy
  %hy = fadd float %oy, %hy.mul
  %hz.mul = fmul float %t, %dz
  %hz = fadd float %oz, %hz.mul
  %n0 = call %struct.Vec3f @pbrt_vec3_make(float %hx, float %hy, float %hz)
  %n1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %n0)
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %n1, %struct.Vec3f %rd)
  %flip = fcmp ogt float %dot, 0.0
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n1)
  %nf = select i1 %flip, %struct.Vec3f %nn, %struct.Vec3f %n1
  store float %t, ptr %out_t, align 4
  store %struct.Vec3f %nf, ptr %out_n, align 4
  ret i32 1

miss:
  ret i32 0
}

; Trace in camera space (+z towards the scene). For sampled connections
; the first hit and normal are known, avoiding a second intersection.
define internal float @trace_lenses(ptr %stk, %struct.Vec3f %ro_in, %struct.Vec3f %rd_in, i1 %from_film, float %front_z, ptr %front_normal, i1 %bound, ptr %out_ro, ptr %out_rd) nounwind {
entry:
  %t_hit = alloca float, align 4
  %normal = alloca %struct.Vec3f, align 4
  %wt = alloca %struct.Vec3f, align 4
  %etap = alloca float, align 4
  %count_p = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 1
  %count = load i32, ptr %count_p, align 4
  %last = sub i32 %count, 1
  %image = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 8
  %width = load i32, ptr %image, align 4
  %has_mask = icmp sgt i32 %width, 0
  %support_p = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  %support = load float, ptr %support_p, align 4
  %known = icmp ne ptr %front_normal, null
  %apply = or i1 %from_film, %known
  %do_mask = and i1 %apply, %has_mask
  %masked = select i1 %bound, i1 false, i1 %do_mask
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %ro = phi %struct.Vec3f [ %ro_in, %entry ], [ %p, %advance ]
  %rd = phi %struct.Vec3f [ %rd_in, %entry ], [ %new_dir, %advance ]
  %z0 = phi float [ %front_z, %entry ], [ %z_next, %advance ]
  %weight = phi float [ 1.0, %entry ], [ %throughput, %advance ]
  %rev = sub i32 %last, %i
  %index = select i1 %from_film, i32 %rev, i32 %i
  %el = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 0, i32 %index
  %element = load %struct.LensElement, ptr %el, align 4
  %radius = extractvalue %struct.LensElement %element, 0
  %thick = extractvalue %struct.LensElement %element, 1
  %eta = extractvalue %struct.LensElement %element, 2
  %aperture = extractvalue %struct.LensElement %element, 3
  %z_plus = fadd float %z0, %thick
  %z = select i1 %from_film, float %z_plus, float %z0
  %stop = fcmp oeq float %radius, 0.0
  %first = icmp eq i32 %i, 0
  %sampled = and i1 %first, %known
  br i1 %sampled, label %reuse, label %intersect
reuse:
  %front_n = load %struct.Vec3f, ptr %front_normal, align 4
  store %struct.Vec3f %front_n, ptr %normal, align 4
  br label %clip
intersect:
  br i1 %stop, label %plane, label %sphere
plane:
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dz = extractvalue %struct.Vec3f %rd, 2
  %distance = fsub float %z, %oz
  %tp = fdiv float %distance, %dz
  %nonzero = fcmp one float %dz, 0.0
  %positive = fcmp oge float %tp, 0.0
  %plane_ok = and i1 %nonzero, %positive
  br i1 %plane_ok, label %hit, label %miss
sphere:
  %center = fsub float %z, %radius
  %has_hit = call i32 @lens_intersect_sphere(float %radius, float %center, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %t_hit, ptr %normal)
  %sphere_ok = icmp ne i32 %has_hit, 0
  br i1 %sphere_ok, label %sphere_hit, label %miss
sphere_hit:
  %ts = load float, ptr %t_hit, align 4
  br label %hit
hit:
  %t = phi float [ %tp, %plane ], [ %ts, %sphere_hit ]
  %offset = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t)
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %offset)
  br label %clip
clip:
  %p = phi %struct.Vec3f [ %ro, %reuse ], [ %point, %hit ]
  %use_mask = and i1 %stop, %masked
  br i1 %use_mask, label %mask, label %disk
mask:
  %transmission = call float @stop_transmission(ptr %stk, %struct.Vec3f %p, float %aperture)
  %value = fmul float %weight, %transmission
  %transmits = fcmp one float %value, 0.0
  br i1 %transmits, label %advance, label %miss
disk:
  %expand = and i1 %stop, %bound
  %expanded = fmul float %aperture, %support
  %a = select i1 %expand, float %expanded, float %aperture
  %a2 = fmul float %a, %a
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %rr = fadd float %xx, %yy
  %inside = fcmp ole float %rr, %a2
  br i1 %inside, label %material, label %miss
material:
  br i1 %stop, label %advance, label %interface
interface:
  %has_prev = icmp sgt i32 %index, 0
  br i1 %has_prev, label %previous, label %refract
previous:
  %prev = sub i32 %index, 1
  %ep = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 0, i32 %prev, i32 2
  %e = load float, ptr %ep, align 4
  %air = fcmp oeq float %e, 0.0
  %external = select i1 %air, float 1.0, float %e
  br label %refract
refract:
  %before = phi float [ 1.0, %interface ], [ %external, %previous ]
  %is_air = fcmp oeq float %eta, 0.0
  %after = select i1 %is_air, float 1.0, float %eta
  %eta_i = select i1 %from_film, float %after, float %before
  %eta_t = select i1 %from_film, float %before, float %after
  %ratio = fdiv float %eta_t, %eta_i
  %n = load %struct.Vec3f, ptr %normal, align 4
  %opposite = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %opposite)
  %result = call i32 @pbrt_refract(%struct.Vec3f %wi, %struct.Vec3f %n, float %ratio, ptr %etap, ptr %wt)
  %ok = icmp ne i32 %result, 0
  br i1 %ok, label %transmit, label %miss
transmit:
  %outgoing = load %struct.Vec3f, ptr %wt, align 4
  br label %advance
advance:
  %throughput = phi float [ %value, %mask ], [ %weight, %material ], [ %weight, %transmit ]
  %new_dir = phi %struct.Vec3f [ %rd, %mask ], [ %rd, %material ], [ %outgoing, %transmit ]
  %z_minus = fsub float %z, %thick
  %z_next = select i1 %from_film, float %z, float %z_minus
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %count
  br i1 %more, label %loop, label %finish
finish:
  %write = icmp ne ptr %out_ro, null
  br i1 %write, label %store, label %done
store:
  store %struct.Vec3f %p, ptr %out_ro, align 4
  store %struct.Vec3f %new_dir, ptr %out_rd, align 4
  br label %done
done:
  ret float %throughput
miss:
  ret float 0.0
}

define internal void @prepare_front(ptr %stk) nounwind {
entry:
  %cp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 1
  %count = load i32, ptr %cp, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi float [ 0.0, %entry ], [ %z, %loop ]
  %tp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 0, i32 %i, i32 1
  %thickness = load float, ptr %tp, align 4
  %z = fadd float %sum, %thickness
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %count
  br i1 %more, label %loop, label %front
front:
  %radius = load float, ptr %stk, align 4
  %ap = getelementptr inbounds %struct.LensElement, ptr %stk, i64 0, i32 3
  %raw = load float, ptr %ap, align 4
  %flat = fcmp oeq float %radius, 0.0
  br i1 %flat, label %plane, label %cap
plane:
  %sp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  %support = load float, ptr %sp, align 4
  %disk = fmul float %raw, %support
  %r2 = fmul float %disk, %disk
  %circle = fmul float f0x40490FDB, %r2
  br label %finish
cap:
  %r = call float @llvm.fabs.f32(float %radius)
  %a = call float @llvm.minnum.f32(float %r, float %raw)
  %minus = fsub float %r, %a
  %plus = fadd float %r, %a
  %product = fmul float %minus, %plus
  %limit = call float @llvm.maxnum.f32(float 0.0, float %product)
  %s = call float @llvm.sqrt.f32(float %limit)
  %denom = fadd float %r, %s
  %a2 = fmul float %a, %a
  %height = fdiv float %a2, %denom
  %circumference = fmul float f0x40C90FDB, %r
  %surface = fmul float %circumference, %height
  br label %finish
finish:
  %aperture = phi float [ %disk, %plane ], [ %a, %cap ]
  %h = phi float [ 0.0, %plane ], [ %height, %cap ]
  %area = phi float [ %circle, %plane ], [ %surface, %cap ]
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 10
  %rp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 11
  %hp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 12
  %area_p = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 13
  store float %z, ptr %zp, align 4
  store float %aperture, ptr %rp, align 4
  store float %h, ptr %hp, align 4
  store float %area, ptr %area_p, align 4
  ret void
}

define internal %struct.Vec3f @front_normal(ptr %stk, %struct.Vec3f %p) nounwind {
entry:
  %r = load float, ptr %stk, align 4
  %flat = fcmp oeq float %r, 0.0
  br i1 %flat, label %plane, label %cap
plane:
  ret %struct.Vec3f { float 0.0, float 0.0, float 1.0 }
cap:
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 10
  %z = load float, ptr %zp, align 4
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %x = fdiv float %px, %r
  %y = fdiv float %py, %r
  %dz = fsub float %pz, %z
  %d = fdiv float %dz, %r
  %nz = fadd float 1.0, %d
  %v = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %nz)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
  ret %struct.Vec3f %n
}

define internal float @direction_pdf(ptr %stk, float %sensor_area, float %cos_scene, float %cos_film, float %pupil_pdf) nounwind {
entry:
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 2
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 13
  %z = load float, ptr %zp, align 4
  %a = load float, ptr %ap, align 4
  %z2 = fmul float %z, %z
  %c2 = fmul float %cos_film, %cos_film
  %c4 = fmul float %c2, %c2
  %projected = fmul float %z2, %cos_scene
  %numerator = fmul float %projected, %pupil_pdf
  %denom = fmul float %sensor_area, %c4
  %joint = fdiv float %numerator, %denom
  %pdf = fmul float %joint, %a
  ret float %pdf
}

; Blend the outer sixteenth of each interval towards the union, keeping
; support when a reverse trace rounds to the other side of a bin edge.
define internal %struct.Bounds2f @pupil_bounds(ptr %stk, float %radius) nounwind {
entry:
  %dp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 6
  %diag = load float, ptr %dp, align 4
  %half = fmul float %diag, 0.5
  %ratio = fdiv float %radius, %half
  %index0 = fmul float %ratio, 64.0
  %index = call float @llvm.minnum.f32(float 64.0, float %index0)
  %clamped = call float @llvm.minnum.f32(float 63.0, float %index)
  %i = fptoui float %clamped to i32
  %bp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 4, i32 %i
  %b = load %struct.Bounds2f, ptr %bp, align 4
  %if = uitofp i32 %i to float
  %f = fsub float %index, %if
  %left = fcmp olt float %f, 0.0625
  %right = fcmp ogt float %f, 0.9375
  %edge = or i1 %left, %right
  %delta = select i1 %left, i32 -1, i32 1
  %j = add i32 %i, %delta
  %near = icmp ult i32 %j, 64
  %test = and i1 %edge, %near
  br i1 %test, label %neighbor, label %done
neighbor:
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 4, i32 %j
  %a = load %struct.Bounds2f, ptr %ap, align 4
  %a0 = extractvalue %struct.Bounds2f %a, 0
  %a1 = extractvalue %struct.Bounds2f %a, 1
  %a2 = extractvalue %struct.Bounds2f %a, 2
  %a3 = extractvalue %struct.Bounds2f %a, 3
  %b0 = extractvalue %struct.Bounds2f %b, 0
  %b1 = extractvalue %struct.Bounds2f %b, 1
  %b2 = extractvalue %struct.Bounds2f %b, 2
  %b3 = extractvalue %struct.Bounds2f %b, 3
  %ax = fcmp ogt float %a2, %a0
  %ay = fcmp ogt float %a3, %a1
  %bx = fcmp ogt float %b2, %b0
  %by = fcmp ogt float %b3, %b1
  %va = and i1 %ax, %ay
  %vb = and i1 %bx, %by
  %both = and i1 %va, %vb
  br i1 %both, label %blend, label %done
blend:
  %one_minus = fsub float 1.0, %f
  %distance = call float @llvm.minnum.f32(float %f, float %one_minus)
  %u = fmul float %distance, 16.0
  %u2 = fmul float %u, %u
  %twice = fmul float 2.0, %u
  %slope = fsub float 3.0, %twice
  %t = fmul float %u2, %slope
  %inv = fsub float 1.0, %t
  %union0 = call float @llvm.minnum.f32(float %a0, float %b0)
  %lo0 = fmul float %inv, %union0
  %hi0 = fmul float %t, %b0
  %v0 = fadd float %lo0, %hi0
  %q0 = call float @llvm.minnum.f32(float %b0, float %v0)
  %out0 = insertvalue %struct.Bounds2f poison, float %q0, 0
  %union1 = call float @llvm.minnum.f32(float %a1, float %b1)
  %lo1 = fmul float %inv, %union1
  %hi1 = fmul float %t, %b1
  %v1 = fadd float %lo1, %hi1
  %q1 = call float @llvm.minnum.f32(float %b1, float %v1)
  %out1 = insertvalue %struct.Bounds2f %out0, float %q1, 1
  %union2 = call float @llvm.maxnum.f32(float %a2, float %b2)
  %lo2 = fmul float %inv, %union2
  %hi2 = fmul float %t, %b2
  %v2 = fadd float %lo2, %hi2
  %q2 = call float @llvm.maxnum.f32(float %b2, float %v2)
  %out2 = insertvalue %struct.Bounds2f %out1, float %q2, 2
  %union3 = call float @llvm.maxnum.f32(float %a3, float %b3)
  %lo3 = fmul float %inv, %union3
  %hi3 = fmul float %t, %b3
  %v3 = fadd float %lo3, %hi3
  %q3 = call float @llvm.maxnum.f32(float %b3, float %v3)
  %out3 = insertvalue %struct.Bounds2f %out2, float %q3, 3
  ret %struct.Bounds2f %out3
done:
  ret %struct.Bounds2f %b
}

define internal void @focus_thick_lens(ptr %stk, float %focus_dist) nounwind {
entry:
  %identity = alloca %struct.Transform, align 32
  %limit = alloca float, align 4
  %ro1 = alloca %struct.Vec3f, align 4
  %rd1 = alloca %struct.Vec3f, align 4
  %ro2 = alloca %struct.Vec3f, align 4
  %rd2 = alloca %struct.Vec3f, align 4

  %fd_ok = fcmp ogt float %focus_dist, 0.0
  br i1 %fd_ok, label %chk_ne, label %ret
chk_ne:
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %ne = load i32, ptr %cnt_p, align 4
  %has_el = icmp sgt i32 %ne, 0
  br i1 %has_el, label %sum_z, label %ret

sum_z:
  br label %z_loop
z_loop:
  %zi = phi i32 [ 0, %sum_z ], [ %zi1, %z_loop ]
  %fz_acc = phi float [ 0.0, %sum_z ], [ %fz_acc1, %z_loop ]
  %zi64 = sext i32 %zi to i64
  %zp = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %zi64, i32 1
  %zth = load float, ptr %zp, align 4
  %fz_acc1 = fadd float %fz_acc, %zth
  %zi1 = add i32 %zi, 1
  %zmore = icmp slt i32 %zi1, %ne
  br i1 %zmore, label %z_loop, label %trace_parax

trace_parax:
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rear_z = load float, ptr %rz_p, align 4
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %film_diag = load float, ptr %diag_p, align 4
  ; Paraxial height x = 0.001 * film_diag
  %parax_x = fmul float %film_diag, f0x3A83126F
  %z_sc = fadd float %fz_acc1, 1.0
  %ro_sc = call %struct.Vec3f @pbrt_vec3_make(float %parax_x, float 0.0, float %z_sc)
  %rd_sc = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  ; The v4 z reflection also advances the ray origin by its error bound.
  call void @pbrt_xform_identity(ptr %identity)
  call void @pbrt_mat4_apply_ray_tmax(ptr %identity, %struct.Vec3f %ro_sc, %struct.Vec3f %rd_sc, float 0.0, ptr %ro1, ptr %rd1, ptr %limit)
  %shifted = load %struct.Vec3f, ptr %ro1, align 4
  %ok1 = call float @trace_lenses(ptr %stk, %struct.Vec3f %shifted, %struct.Vec3f %rd_sc, i1 false, float %fz_acc1, ptr null, i1 false, ptr %ro1, ptr %rd1)
  %b1 = fcmp one float %ok1, 0.0
  br i1 %b1, label %trace_2, label %ret

trace_2:
  %z_fl = fsub float %rear_z, 1.0
  %ro_fl = call %struct.Vec3f @pbrt_vec3_make(float %parax_x, float 0.0, float %z_fl)
  %rd_fl = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %ok2 = call float @trace_lenses(ptr %stk, %struct.Vec3f %ro_fl, %struct.Vec3f %rd_fl, i1 true, float 0.0, ptr null, i1 false, ptr %ro2, ptr %rd2)
  %b2 = fcmp one float %ok2, 0.0
  br i1 %b2, label %cardinal, label %ret

cardinal:
  %o1 = load %struct.Vec3f, ptr %ro1, align 4
  %d1 = load %struct.Vec3f, ptr %rd1, align 4
  %o2 = load %struct.Vec3f, ptr %ro2, align 4
  %d2 = load %struct.Vec3f, ptr %rd2, align 4
  %d1x = extractvalue %struct.Vec3f %d1, 0
  %d2x = extractvalue %struct.Vec3f %d2, 0
  %ad1x = call float @llvm.fabs.f32(float %d1x)
  %ad2x = call float @llvm.fabs.f32(float %d2x)
  %g1 = fcmp ogt float %ad1x, f0x2B8CBCCC ; 1e-12
  %g2 = fcmp ogt float %ad2x, f0x2B8CBCCC
  %gd = and i1 %g1, %g2
  br i1 %gd, label %solve_focus, label %ret

solve_focus:
  %o1x = extractvalue %struct.Vec3f %o1, 0
  %o1z = extractvalue %struct.Vec3f %o1, 2
  %d1z = extractvalue %struct.Vec3f %d1, 2
  %no1x = fneg float %o1x
  %tf0 = fdiv float %no1x, %d1x
  %fz0_p.mul = fmul float %tf0, %d1z
  %fz0_p = fadd float %o1z, %fz0_p.mul
  %fz0 = fneg float %fz0_p
  %dx0 = fsub float %parax_x, %o1x
  %tp0 = fdiv float %dx0, %d1x
  %pz0_p.mul = fmul float %tp0, %d1z
  %pz0_p = fadd float %o1z, %pz0_p.mul
  %pz0 = fneg float %pz0_p

  %o2x = extractvalue %struct.Vec3f %o2, 0
  %o2z = extractvalue %struct.Vec3f %o2, 2
  %d2z = extractvalue %struct.Vec3f %d2, 2
  %dx1 = fsub float %parax_x, %o2x
  %tp1 = fdiv float %dx1, %d2x
  %pz1_p.mul = fmul float %tp1, %d2z
  %pz1_p = fadd float %o2z, %pz1_p.mul
  %pz1 = fneg float %pz1_p

  ; f = fz0 - pz0; z = -focus_dist; c = (pz1 - z - pz0)*(pz1 - z - 4*f - pz0)
  %f_len = fsub float %fz0, %pz0
  %z_tgt = fneg float %focus_dist
  %t_a0 = fsub float %pz1, %z_tgt
  %t_a = fsub float %t_a0, %pz0
  %f4 = fmul float 4.0, %f_len
  %t_b0 = fsub float %t_a0, %f4
  %t_b = fsub float %t_b0, %pz0
  %c_val = fmul float %t_a, %t_b
  %c_pos = fcmp ogt float %c_val, 0.0
  br i1 %c_pos, label %apply_delta, label %ret

apply_delta:
  %rc = call float @llvm.sqrt.f32(float %c_val)
  %num0 = fadd float %t_a0, %pz0
  %num1 = fsub float %num0, %rc
  %delta = fmul float 0.5, %num1
  %new_rz = fadd float %rear_z, %delta
  %rz_pos = fcmp ogt float %new_rz, f0x3A83126F ; > 1mm
  br i1 %rz_pos, label %store_rz, label %ret

store_rz:
  %last_i = sub i32 %ne, 1
  %last64 = sext i32 %last_i to i64
  %last_th_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %last64, i32 1
  store float %new_rz, ptr %last_th_p, align 4
  store float %new_rz, ptr %rz_p, align 4
  br label %ret

ret:
  ret void
}

define internal %struct.Bounds2f @bound_exit_pupil(ptr %stk, float %film_x0, float %film_x1) nounwind {
entry:
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rr_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 3
  %rear_z = load float, ptr %rz_p, align 4
  %rear_r = load float, ptr %rr_p, align 4
  %cp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 1
  %count = load i32, ptr %cp, align 4
  %last = sub i32 %count, 1
  %rear = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 0, i32 %last
  %curvature = load float, ptr %rear, align 4
  %plane = fcmp oeq float %curvature, 0.0
  %sp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 9
  %support = load float, ptr %sp, align 4
  %extent = call float @llvm.maxnum.f32(float 1.0, float %support)
  %scale = select i1 %plane, float %extent, float 1.0
  %expanded = fmul float %rear_r, %scale
  %proj_r = fmul float %expanded, 1.5
  %proj_w = fmul float %proj_r, 2.0
  %neg_proj_r = fneg float %proj_r
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %min_x = phi float [ f0x7F800000, %entry ], [ %min_x_n, %next ]
  %min_y = phi float [ f0x7F800000, %entry ], [ %min_y_n, %next ]
  %max_x = phi float [ f0xFF800000, %entry ], [ %max_x_n, %next ]
  %max_y = phi float [ f0xFF800000, %entry ], [ %max_y_n, %next ]
  %done = icmp sge i32 %i, 1048576
  br i1 %done, label %finish, label %step

step:
  %i64 = zext nneg i32 %i to i64
  %u0 = call float @pbrt_radical_inverse_indexed(i32 0, i64 %i64)
  %u1 = call float @pbrt_radical_inverse_indexed(i32 1, i64 %i64)
  %rx.om = fsub float 1.0, %u0
  %rx.a = fmul float %rx.om, %neg_proj_r
  %rx.b = fmul float %u0, %proj_r
  %rx = fadd float %rx.a, %rx.b
  %ry.om = fsub float 1.0, %u1
  %ry.a = fmul float %ry.om, %neg_proj_r
  %ry.b = fmul float %u1, %proj_r
  %ry = fadd float %ry.a, %ry.b
  %in_x0 = fcmp oge float %rx, %min_x
  %in_x1 = fcmp ole float %rx, %max_x
  %in_y0 = fcmp oge float %ry, %min_y
  %in_y1 = fcmp ole float %ry, %max_y
  %in_x = and i1 %in_x0, %in_x1
  %in_y = and i1 %in_y0, %in_y1
  %inside = and i1 %in_x, %in_y
  br i1 %inside, label %next, label %trace

trace:
  %iflt = sitofp i32 %i to float
  %ihalf = fadd float %iflt, 0.5
  %t_fx = fdiv float %ihalf, 1048576.0
  %fx.om = fsub float 1.0, %t_fx
  %fx.a = fmul float %fx.om, %film_x0
  %fx.b = fmul float %t_fx, %film_x1
  %fx = fadd float %fx.a, %fx.b
  %pf = call %struct.Vec3f @pbrt_vec3_make(float %fx, float 0.0, float 0.0)
  %pr = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rear_z)
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pr, %struct.Vec3f %pf)
  %tr = call float @trace_lenses(ptr %stk, %struct.Vec3f %pf, %struct.Vec3f %d0, i1 true, float 0.0, ptr null, i1 true, ptr null, ptr null)
  %hit = fcmp ogt float %tr, 0.0
  br i1 %hit, label %expand_b, label %next

expand_b:
  %nx0 = call float @llvm.minnum.f32(float %min_x, float %rx)
  %ny0 = call float @llvm.minnum.f32(float %min_y, float %ry)
  %nx1 = call float @llvm.maxnum.f32(float %max_x, float %rx)
  %ny1 = call float @llvm.maxnum.f32(float %max_y, float %ry)
  br label %next

next:
  %min_x_n = phi float [ %min_x, %step ], [ %min_x, %trace ], [ %nx0, %expand_b ]
  %min_y_n = phi float [ %min_y, %step ], [ %min_y, %trace ], [ %ny0, %expand_b ]
  %max_x_n = phi float [ %max_x, %step ], [ %max_x, %trace ], [ %nx1, %expand_b ]
  %max_y_n = phi float [ %max_y, %step ], [ %max_y, %trace ], [ %ny1, %expand_b ]
  %i1 = add i32 %i, 1
  br label %loop

finish:
  %vx = fcmp ole float %min_x, %max_x
  %vy = fcmp ole float %min_y, %max_y
  %valid = and i1 %vx, %vy
  br i1 %valid, label %pad_b, label %ret_empty

pad_b:
  %pw2 = fmul float %proj_w, %proj_w
  %d2 = fadd float %pw2, %pw2
  %diag = call float @llvm.sqrt.f32(float %d2)
  %exp2 = fmul float %diag, 2.0
  %exp = fdiv float %exp2, 1024.0
  %bx0 = fsub float %min_x, %exp
  %by0 = fsub float %min_y, %exp
  %bx1 = fadd float %max_x, %exp
  %by1 = fadd float %max_y, %exp
  %b0 = insertvalue %struct.Bounds2f poison, float %bx0, 0
  %b1 = insertvalue %struct.Bounds2f %b0, float %by0, 1
  %b2 = insertvalue %struct.Bounds2f %b1, float %bx1, 2
  %b3 = insertvalue %struct.Bounds2f %b2, float %by1, 3
  ret %struct.Bounds2f %b3

ret_empty:
  %e0 = insertvalue %struct.Bounds2f poison, float 1.0, 0
  %e1 = insertvalue %struct.Bounds2f %e0, float 1.0, 1
  %e2 = insertvalue %struct.Bounds2f %e1, float -1.0, 2
  %e3 = insertvalue %struct.Bounds2f %e2, float -1.0, 3
  ret %struct.Bounds2f %e3
}

define internal void @compute_exit_pupil_bounds(ptr %stk) nounwind {
entry:
  call void @prepare_front(ptr %stk)
  call void @lml_parallel_for(i64 0, i64 64, i64 1, ptr @sample_film_intervals, ptr %stk)
  ret void
}

define internal void @sample_film_intervals(i64 %first, i64 %end, i32 %tid, ptr %stk) nounwind {
entry:
  %start = trunc i64 %first to i32
  %stop = trunc i64 %end to i32
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %film_diag = load float, ptr %diag_p, align 4
  %half_diag = fmul float %film_diag, 0.5
  br label %loop
loop:
  %bi = phi i32 [ %start, %entry ], [ %bi1, %loop ]
  %bif = sitofp i32 %bi to float
  %bi1 = add i32 %bi, 1
  %bi1f = sitofp i32 %bi1 to float
  %t0 = fdiv float %bif, 64.0
  %t1 = fdiv float %bi1f, 64.0
  %r0 = fmul float %t0, %half_diag
  %r1 = fmul float %t1, %half_diag
  %pb = call %struct.Bounds2f @bound_exit_pupil(ptr %stk, float %r0, float %r1)
  %bi64 = zext nneg i32 %bi to i64
  %dst = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 4, i64 %bi64
  store %struct.Bounds2f %pb, ptr %dst, align 4
  %more = icmp slt i32 %bi1, %stop
  br i1 %more, label %loop, label %done
done:
  ret void
}

define internal %struct.Vec2f @sensor_size(ptr %stk, float %width, float %height) nounwind {
entry:
  %dp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 6
  %diag = load float, ptr %dp, align 4
  %aspect = fdiv float %height, %width
  %a2 = fmul float %aspect, %aspect
  %den = fadd float 1.0, %a2
  %d2 = fmul float %diag, %diag
  %q = fdiv float %d2, %den
  %x = call float @llvm.sqrt.f32(float %q)
  %y = fmul float %aspect, %x
  %v = insertvalue %struct.Vec2f poison, float %x, 0
  %out = insertvalue %struct.Vec2f %v, float %y, 1
  ret %struct.Vec2f %out
}

declare ptr @pbrt_camera_transform_at(ptr, float, ptr)

define dso_local %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr %out_weight) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %frame = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %r = call %struct.Ray @pbrt_realistic_generate_ray_pdf(ptr %cam, ptr %frame, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr %out_weight, ptr null)
  ret %struct.Ray %r
}

define dso_local %struct.Ray @pbrt_realistic_generate_ray_pdf(ptr %cam, ptr %m_p, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr %out_weight, ptr %out_pdf_dir) nounwind {
entry:
  %limit = alloca float, align 4
  %ro_out = alloca %struct.Vec3f, align 4
  %rd_out = alloca %struct.Vec3f, align 4

  %f12 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %rx = load i32, ptr %f12, align 4
  %ry = load i32, ptr %f13, align 4

  %lid_ok0 = icmp sge i32 %lens_id, 0
  %lid_ok1 = icmp slt i32 %lens_id, 16
  %lid_ok = and i1 %lid_ok0, %lid_ok1
  br i1 %lid_ok, label %go, label %ret_zero

go:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rear_z = load float, ptr %rz_p, align 4

  ; Map pixel onto 35mm physical film plane at z = 0 (inverted image on sensor, matching pbrt-v4)
  %px = extractvalue %struct.Vec2f %p_film, 0
  %py = extractvalue %struct.Vec2f %p_film, 1
  %rxf = sitofp i32 %rx to float
  %ryf = sitofp i32 %ry to float
  %rxok = icmp sgt i32 %rx, 0
  %ryok = icmp sgt i32 %ry, 0
  %valid = and i1 %rxok, %ryok
  br i1 %valid, label %go_diag, label %ret_zero
go_diag:
  %size = call %struct.Vec2f @sensor_size(ptr %stk, float %rxf, float %ryf)
  %width = extractvalue %struct.Vec2f %size, 0
  %height = extractvalue %struct.Vec2f %size, 1
  %u = fdiv float %px, %rxf
  %v = fdiv float %py, %ryf
  %min_x = fmul float %width, -0.5
  %max_x = fmul float %width, 0.5
  %min_y = fmul float %height, -0.5
  %max_y = fmul float %height, 0.5
  %cu = fsub float 1.0, %u
  %cv = fsub float 1.0, %v
  %hx0 = fmul float %cu, %min_x
  %hx1 = fmul float %u, %max_x
  %hy0 = fmul float %cv, %min_y
  %hy1 = fmul float %v, %max_y
  %fx0 = fadd float %hx0, %hx1
  %fx = fneg float %fx0
  %fy = fadd float %hy0, %hy1
  %p_sens = call %struct.Vec3f @pbrt_vec3_make(float %fx, float %fy, float 0.0)

  ; Sample exit pupil bound for radial bin of p_sens (matching v4 SampleExitPupil)
  %rf2_0 = fmul float %fx, %fx
  %rf2.mul = fmul float %fy, %fy
  %rf2 = fadd float %rf2_0, %rf2.mul
  %r_film = call float @llvm.sqrt.f32(float %rf2)
  %pb = call %struct.Bounds2f @pupil_bounds(ptr %stk, float %r_film)
  %bx0 = extractvalue %struct.Bounds2f %pb, 0
  %by0 = extractvalue %struct.Bounds2f %pb, 1
  %bx1 = extractvalue %struct.Bounds2f %pb, 2
  %by1 = extractvalue %struct.Bounds2f %pb, 3
  %bdx = fsub float %bx1, %bx0
  %bdy = fsub float %by1, %by0
  %area = fmul float %bdx, %bdy
  %dx_ok = fcmp ogt float %bdx, 0.0
  %dy_ok = fcmp ogt float %bdy, 0.0
  %ar_ok = fcmp ogt float %area, 0.0
  %pb_ok0 = and i1 %dx_ok, %dy_ok
  %pb_ok = and i1 %pb_ok0, %ar_ok
  br i1 %pb_ok, label %sample_pupil, label %ret_zero

sample_pupil:
  %pdf_ep = fdiv float 1.0, %area
  %ux = extractvalue %struct.Vec2f %u_lens, 0
  %uy = extractvalue %struct.Vec2f %u_lens, 1
  %plx.om = fsub float 1.0, %ux
  %plx.a = fmul float %plx.om, %bx0
  %plx.b = fmul float %ux, %bx1
  %plx = fadd float %plx.a, %plx.b
  %ply.om = fsub float 1.0, %uy
  %ply.a = fmul float %ply.om, %by0
  %ply.b = fmul float %uy, %by1
  %ply = fadd float %ply.a, %ply.b
  %rf_nz = fcmp one float %r_film, 0.0
  %sin_raw = fdiv float %fy, %r_film
  %cos_raw = fdiv float %fx, %r_film
  %sin_t = select i1 %rf_nz, float %sin_raw, float 0.0
  %cos_t = select i1 %rf_nz, float %cos_raw, float 1.0
  %nsin_t = fneg float %sin_t
  %rot_x0 = fmul float %nsin_t, %ply
  %rot_x.mul = fmul float %cos_t, %plx
  %rot_x = fadd float %rot_x0, %rot_x.mul
  %rot_y0 = fmul float %cos_t, %ply
  %rot_y.mul = fmul float %sin_t, %plx
  %rot_y = fadd float %rot_y0, %rot_y.mul
  %p_pupil = call %struct.Vec3f @pbrt_vec3_make(float %rot_x, float %rot_y, float %rear_z)
  %d_init0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p_pupil, %struct.Vec3f %p_sens)
  %d_init = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d_init0)

  %tr = call float @trace_lenses(ptr %stk, %struct.Vec3f %p_sens, %struct.Vec3f %d_init0, i1 true, float 0.0, ptr null, i1 false, ptr %ro_out, ptr %rd_out)
  %ok_tr = fcmp one float %tr, 0.0
  br i1 %ok_tr, label %to_world, label %ret_zero
to_world:
  %ro = load %struct.Vec3f, ptr %ro_out, align 4
  %rd = load %struct.Vec3f, ptr %rd_out, align 4
  %cos_th = extractvalue %struct.Vec3f %d_init, 2
  %has_ow = icmp ne ptr %out_weight, null
  br i1 %has_ow, label %store_w, label %check_pdf
store_w:
  %c2 = fmul float %cos_th, %cos_th
  %c4 = fmul float %c2, %c2
  %rear_z2 = fmul float %rear_z, %rear_z
  %w_den = fmul float %pdf_ep, %rear_z2
  %w_raw = fdiv float %c4, %w_den
  %w_val = fmul float %tr, %w_raw
  store float %w_val, ptr %out_weight, align 4
  br label %check_pdf
check_pdf:
  %cache = icmp ne ptr %out_pdf_dir, null
  br i1 %cache, label %store_pdf, label %emit_ray
store_pdf:
  %n = call %struct.Vec3f @front_normal(ptr %stk, %struct.Vec3f %ro)
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rd)
  %cos_scene = call float @pbrt_dot_normal(%struct.Vec3f %unit, %struct.Vec3f %n)
  %sensor = fmul float %width, %height
  %pdf_dir = call float @direction_pdf(ptr %stk, float %sensor, float %cos_scene, float %cos_th, float %pdf_ep)
  store float %pdf_dir, ptr %out_pdf_dir, align 4
  br label %emit_ray
emit_ray:
  call void @pbrt_mat4_apply_ray_tmax(ptr %m_p, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.0, ptr %ro_out, ptr %rd_out, ptr %limit)
  %ow = load %struct.Vec3f, ptr %ro_out, align 4
  %dw0 = load %struct.Vec3f, ptr %rd_out, align 4
  %dw = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dw0)
  %r0 = insertvalue %struct.Ray poison, %struct.Vec3f %ow, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %dw, 1
  %r2 = insertvalue %struct.Ray %r1, float %time, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med_id, 3
  ret %struct.Ray %r3

ret_zero:
  ; Vignetted ray: weight 0 and direction zero -> rejected by integrators/BVH -> pure black
  %has_owz = icmp ne ptr %out_weight, null
  br i1 %has_owz, label %store_wz, label %ret_z_ray
store_wz:
  store float 0.0, ptr %out_weight, align 4
  br label %ret_z_ray
ret_z_ray:
  %rz0 = insertvalue %struct.Ray poison, %struct.Vec3f zeroinitializer, 0
  %rz1 = insertvalue %struct.Ray %rz0, %struct.Vec3f zeroinitializer, 1
  %rz2 = insertvalue %struct.Ray %rz1, float %time, 2
  %rz3 = insertvalue %struct.Ray %rz2, i32 %med_id, 3
  ret %struct.Ray %rz3
}

define dso_local %struct.Ray @pbrt_realistic_generate_ray(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id) nounwind {
entry:
  %r = call %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr null)
  ret %struct.Ray %r
}

; Evaluate a ray already on the front cap. Keep its exact sample position
; through reverse tracing so a thin aperture edge cannot change support.
define internal %struct.CameraEvaluation @front_eval(ptr %cam, ptr %stk, <4 x float> %bounds, %struct.Vec3f %p, %struct.Vec3f %w) nounwind {
entry:
  %origin = alloca %struct.Vec3f, align 4
  %direction = alloca %struct.Vec3f, align 4
  %normal = alloca %struct.Vec3f, align 4
  %n = call %struct.Vec3f @front_normal(ptr %stk, %struct.Vec3f %p)
  %cosine = call float @pbrt_dot_normal(%struct.Vec3f %w, %struct.Vec3f %n)
  %facing = fcmp ogt float %cosine, 0.0
  br i1 %facing, label %trace, label %miss
trace:
  store %struct.Vec3f %n, ptr %normal, align 4
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 10
  %z = load float, ptr %zp, align 4
  %in = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  %transmission = call float @trace_lenses(ptr %stk, %struct.Vec3f %p, %struct.Vec3f %in, i1 false, float %z, ptr %normal, i1 false, ptr %origin, ptr %direction)
  %passes = fcmp ogt float %transmission, 0.0
  br i1 %passes, label %rear, label %miss
rear:
  %ro = load %struct.Vec3f, ptr %origin, align 4
  %rd = load %struct.Vec3f, ptr %direction, align 4
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dz = extractvalue %struct.Vec3f %rd, 2
  %neg = fneg float %oz
  %t = fdiv float %neg, %dz
  %back = fcmp olt float %dz, 0.0
  %forward = fcmp ogt float %t, 0.0
  %finite = fcmp olt float %t, f0x7F800000
  %t_ok = and i1 %forward, %finite
  %hits = and i1 %back, %t_ok
  br i1 %hits, label %film, label %miss
film:
  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t)
  %pf = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step)
  %fx = extractvalue %struct.Vec3f %pf, 0
  %fy = extractvalue %struct.Vec3f %pf, 1
  %wp = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %hp = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %width_i = load i32, ptr %wp, align 4
  %height_i = load i32, ptr %hp, align 4
  %width = sitofp i32 %width_i to float
  %height = sitofp i32 %height_i to float
  %size = call %struct.Vec2f @sensor_size(ptr %stk, float %width, float %height)
  %sx = extractvalue %struct.Vec2f %size, 0
  %sy = extractvalue %struct.Vec2f %size, 1
  %cx = fmul float %sx, 0.5
  %cy = fmul float %sy, 0.5
  %dx = fsub float %cx, %fx
  %dy = fadd float %cy, %fy
  %u = fdiv float %dx, %sx
  %v = fdiv float %dy, %sy
  %rx = fmul float %u, %width
  %ry = fmul float %v, %height
  %r0 = insertvalue %struct.Vec2f poison, float %rx, 0
  %raster = insertvalue %struct.Vec2f %r0, float %ry, 1
  %x0 = extractelement <4 x float> %bounds, i32 0
  %y0 = extractelement <4 x float> %bounds, i32 1
  %x1 = extractelement <4 x float> %bounds, i32 2
  %y1 = extractelement <4 x float> %bounds, i32 3
  %xlo = fcmp oge float %rx, %x0
  %xhi = fcmp ole float %rx, %x1
  %ylo = fcmp oge float %ry, %y0
  %yhi = fcmp ole float %ry, %y1
  %xok = and i1 %xlo, %xhi
  %yok = and i1 %ylo, %yhi
  %inside = and i1 %xok, %yok
  br i1 %inside, label %pupil, label %reject
pupil:
  %xx = fmul float %fx, %fx
  %yy = fmul float %fy, %fy
  %r2 = fadd float %xx, %yy
  %r = call float @llvm.sqrt.f32(float %r2)
  %b = call %struct.Bounds2f @pupil_bounds(ptr %stk, float %r)
  %bx0 = extractvalue %struct.Bounds2f %b, 0
  %by0 = extractvalue %struct.Bounds2f %b, 1
  %bx1 = extractvalue %struct.Bounds2f %b, 2
  %by1 = extractvalue %struct.Bounds2f %b, 3
  %rzp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 2
  %rear_z = load float, ptr %rzp, align 4
  %delta = fsub float %rear_z, %oz
  %distance = fdiv float %delta, %dz
  %shift = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %distance)
  %pr = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %shift)
  %px = extractvalue %struct.Vec3f %pr, 0
  %py = extractvalue %struct.Vec3f %pr, 1
  %axis = fcmp oeq float %r, 0.0
  %c0 = fdiv float %fx, %r
  %s0 = fdiv float %fy, %r
  %c = select i1 %axis, float 1.0, float %c0
  %s = select i1 %axis, float 0.0, float %s0
  %cpx = fmul float %c, %px
  %spy = fmul float %s, %py
  %spx = fmul float %s, %px
  %cpy = fmul float %c, %py
  %x = fadd float %cpx, %spy
  %y = fsub float %cpy, %spx
  %low_x = fcmp oge float %x, %bx0
  %high_x = fcmp ole float %x, %bx1
  %low_y = fcmp oge float %y, %by0
  %high_y = fcmp ole float %y, %by1
  %valid_x = and i1 %low_x, %high_x
  %valid_y = and i1 %low_y, %high_y
  %supported = and i1 %valid_x, %valid_y
  br i1 %supported, label %density, label %reject
density:
  %bw = fsub float %bx1, %bx0
  %bh = fsub float %by1, %by0
  %area = fmul float %bw, %bh
  %pupil_pdf = fdiv float 1.0, %area
  %sensor_area = fmul float %sx, %sy
  %unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rd)
  %uz = extractvalue %struct.Vec3f %unit, 2
  %cos_film = fneg float %uz
  %pdf = call float @direction_pdf(ptr %stk, float %sensor_area, float %cosine, float %cos_film, float %pupil_pdf)
  %positive = fcmp ogt float %pdf, 0.0
  %bounded = fcmp olt float %pdf, f0x7F800000
  %valid = and i1 %positive, %bounded
  br i1 %valid, label %result, label %reject
result:
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 13
  %front_area = load float, ptr %ap, align 4
  %pos = fdiv float 1.0, %front_area
  %importance = fdiv float %transmission, %sensor_area
  %a0 = insertvalue %struct.CameraEvaluation poison, float %importance, 0
  %a1 = insertvalue %struct.CameraEvaluation %a0, float %pos, 1
  %a2 = insertvalue %struct.CameraEvaluation %a1, float %pdf, 2
  %a3 = insertvalue %struct.CameraEvaluation %a2, %struct.Vec2f %raster, 3
  ret %struct.CameraEvaluation %a3
reject:
  %empty = insertvalue %struct.CameraEvaluation zeroinitializer, %struct.Vec2f %raster, 3
  ret %struct.CameraEvaluation %empty
miss:
  ret %struct.CameraEvaluation zeroinitializer
}

define dso_local %struct.CameraEvaluation @pbrt_realistic_camera_eval(ptr %cam, <4 x float> %bounds, %struct.Vec3f %origin, %struct.Vec3f %w, float %tolerance) nounwind {
entry:
  %kind = load i32, ptr %cam, align 4
  %id = sub i32 %kind, 3
  %valid = icmp ult i32 %id, 16
  br i1 %valid, label %lookup, label %fail
lookup:
  %stk = getelementptr inbounds [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i32 %id
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 13
  %area = load float, ptr %ap, align 4
  %large = fcmp ogt float %area, 0.0
  %rp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 11
  %aperture = load float, ptr %rp, align 4
  %max = fadd float %aperture, %tolerance
  %max2 = fmul float %max, %max
  %x = extractvalue %struct.Vec3f %origin, 0
  %y = extractvalue %struct.Vec3f %origin, 1
  %z = extractvalue %struct.Vec3f %origin, 2
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %d2 = fadd float %xx, %yy
  %inside = fcmp ole float %d2, %max2
  %test = and i1 %inside, %large
  br i1 %test, label %type, label %fail
type:
  %radius = load float, ptr %stk, align 4
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 10
  %front = load float, ptr %zp, align 4
  %dz = fsub float %z, %front
  %flat = fcmp oeq float %radius, 0.0
  br i1 %flat, label %plane, label %cap
plane:
  %delta = call float @llvm.fabs.f32(float %dz)
  %on_plane = fcmp ole float %delta, %tolerance
  %proj = insertvalue %struct.Vec3f %origin, float %front, 2
  br i1 %on_plane, label %eval, label %fail
cap:
  %r = call float @llvm.fabs.f32(float %radius)
  %oz = fadd float %dz, %radius
  %op = insertvalue %struct.Vec3f %origin, float %oz, 2
  %len = call float @pbrt_vec3_len(%struct.Vec3f %op)
  %nonzero = fcmp ogt float %len, 0.0
  %diff = fsub float %r, %len
  %abs = call float @llvm.fabs.f32(float %diff)
  %on_cap = fcmp ole float %abs, %tolerance
  %sign = fmul float %oz, %radius
  %front_face = fcmp oge float %sign, 0.0
  %a = and i1 %front_face, %on_cap
  %b = and i1 %a, %nonzero
  br i1 %b, label %project, label %fail
project:
  %fraction = fdiv float %diff, %len
  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %op, float %fraction)
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %origin, %struct.Vec3f %step)
  br label %eval
eval:
  %p = phi %struct.Vec3f [ %proj, %plane ], [ %point, %project ]
  %v = call %struct.CameraEvaluation @front_eval(ptr %cam, ptr %stk, <4 x float> %bounds, %struct.Vec3f %p, %struct.Vec3f %w)
  ret %struct.CameraEvaluation %v
fail:
  ret %struct.CameraEvaluation zeroinitializer
}

; Area on a sphere is uniform in cap height, for either curvature.
define internal %struct.Vec3f @sample_front(ptr %stk, %struct.Vec2f %u) nounwind {
entry:
  %disk = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u)
  %dx = extractvalue %struct.Vec2f %disk, 0
  %dy = extractvalue %struct.Vec2f %disk, 1
  %radius = load float, ptr %stk, align 4
  %zp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 10
  %z = load float, ptr %zp, align 4
  %flat = fcmp oeq float %radius, 0.0
  br i1 %flat, label %plane, label %cap
plane:
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 11
  %aperture = load float, ptr %ap, align 4
  br label %finish
cap:
  %hp = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 12
  %height = load float, ptr %hp, align 4
  %xx = fmul float %dx, %dx
  %yy = fmul float %dy, %dy
  %d2 = fadd float %xx, %yy
  %s = fmul float %height, %d2
  %r = call float @llvm.fabs.f32(float %radius)
  %diam = fmul float 2.0, %r
  %delta = fsub float %diam, %s
  %value = fmul float %height, %delta
  %safe = call float @llvm.maxnum.f32(float 0.0, float %value)
  %k = call float @llvm.sqrt.f32(float %safe)
  %signed = call float @llvm.copysign.f32(float %s, float %radius)
  %cap_z = fsub float %z, %signed
  br label %finish
finish:
  %scale = phi float [ %aperture, %plane ], [ %k, %cap ]
  %pz = phi float [ %z, %plane ], [ %cap_z, %cap ]
  %x = fmul float %dx, %scale
  %y = fmul float %dy, %scale
  %p = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %pz)
  ret %struct.Vec3f %p
}

define dso_local i32 @pbrt_realistic_camera_sample_wi(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ref, %struct.Vec2f %u, ptr %out_sample) nounwind {
entry:
  %kind = load i32, ptr %cam, align 4
  %id = sub i32 %kind, 3
  %valid = icmp ult i32 %id, 16
  br i1 %valid, label %lookup, label %fail
lookup:
  %stk = getelementptr inbounds [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i32 %id
  %ap = getelementptr inbounds %struct.LensStack, ptr %stk, i64 0, i32 13
  %area = load float, ptr %ap, align 4
  %supported = fcmp ogt float %area, 0.0
  br i1 %supported, label %surface, label %fail
surface:
  %local = call %struct.Vec3f @sample_front(ptr %stk, %struct.Vec2f %u)
  %axis = call %struct.Vec3f @front_normal(ptr %stk, %struct.Vec3f %local)
  %n0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %frame, %struct.Vec3f %axis)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %n0)
  %lens = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %local)
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %lens, %struct.Vec3f %ref)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %delta)
  %positive = fcmp ogt float %d2, 0.0
  %finite = fcmp olt float %d2, f0x7F800000
  %nonzero = and i1 %positive, %finite
  br i1 %nonzero, label %direction, label %fail
direction:
  %d = call float @llvm.sqrt.f32(float %d2)
  %dx = extractvalue %struct.Vec3f %delta, 0
  %dy = extractvalue %struct.Vec3f %delta, 1
  %dz = extractvalue %struct.Vec3f %delta, 2
  %x = fdiv float %dx, %d
  %y = fdiv float %dy, %d
  %z = fdiv float %dz, %d
  %wi = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  %cos = call float @pbrt_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %n)
  %facing = fneg float %cos
  %projected = fmul float %area, %facing
  %pdf = fdiv float %d2, %projected
  %pos = fcmp ogt float %pdf, 0.0
  %bounded = fcmp olt float %pdf, f0x7F800000
  %ok = and i1 %pos, %bounded
  br i1 %ok, label %evaluate, label %fail
evaluate:
  %inverse = getelementptr inbounds %struct.Transform, ptr %frame, i64 0, i32 1
  %reverse = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi)
  %v = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inverse, %struct.Vec3f %reverse)
  %w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
  %eval = call %struct.CameraEvaluation @front_eval(ptr %cam, ptr %stk, <4 x float> %bounds, %struct.Vec3f %local, %struct.Vec3f %w)
  %weight = extractvalue %struct.CameraEvaluation %eval, 0
  %passes = fcmp ogt float %weight, 0.0
  br i1 %passes, label %emit, label %fail
emit:
  %pdf_dir = extractvalue %struct.CameraEvaluation %eval, 2
  %raster = extractvalue %struct.CameraEvaluation %eval, 3
  %s0 = insertvalue %struct.BDPTCameraWiSample poison, float %weight, 0
  %s1 = insertvalue %struct.BDPTCameraWiSample %s0, %struct.Vec3f %wi, 1
  %s2 = insertvalue %struct.BDPTCameraWiSample %s1, float %pdf, 2
  %s3 = insertvalue %struct.BDPTCameraWiSample %s2, %struct.Vec2f %raster, 3
  %s4 = insertvalue %struct.BDPTCameraWiSample %s3, %struct.Vec3f %lens, 4
  %s5 = insertvalue %struct.BDPTCameraWiSample %s4, %struct.Vec3f %n, 5
  %s6 = insertvalue %struct.BDPTCameraWiSample %s5, float %pdf_dir, 6
  store %struct.BDPTCameraWiSample %s6, ptr %out_sample, align 4
  ret i32 1
fail:
  ret i32 0
}
