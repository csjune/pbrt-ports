; SPDX-License-Identifier: Apache-2.0
declare float @pbrt_encode_srgb(float) nounwind memory(none)
declare void @lml_test_record(ptr, i32)

@srgb_label = private unnamed_addr constant [18 x i8] c"texture/srgb_gain\00"

%struct.Vec3f = type { float, float, float }
%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }

declare i32 @pbrt_mipmap_init_ex(ptr, ptr, i32, i32, float, float, i1)
declare void @pbrt_mipmap_free(ptr)
declare float @pbrt_mipmap_lookup_scalar(ptr, float, float, float, float, float, float)
declare %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr, float, float, float, float, float, float)
declare %struct.Vec3f @pbrt_mipmap_lookup_ewa(ptr, float, float, float, float, float, float)
declare void @pbrt_set_disable_image_textures(i32)
declare float @pbrt_texture_gamma(ptr)
declare float @pbrt_texture_channel(ptr, i32, i32, i32, i32)
declare i32 @pbrt_texture_decode(ptr, i64, ptr, i32, ptr, ptr)
declare void @lml_img_free(ptr)

; CPU MIPMap::Filter on these exact pixel grids supplies the reference bits.
; 0.25, 0.75, 0.5, 1, 0, 0.125 in row-major binary32 storage.
@grid = private constant [6 x i32] [i32 1048576000, i32 1061158912, i32 1056964608, i32 1065353216, i32 0, i32 1040187392], align 8
@horizontal = private constant %struct.LmlImage { i32 3, i32 2, i32 1, i32 2, i32 0, i32 1, ptr @grid, i64 24 }, align 8
@vertical = private constant %struct.LmlImage { i32 2, i32 3, i32 1, i32 2, i32 0, i32 1, ptr @grid, i64 24 }, align 8
@source = private unnamed_addr constant [16 x i8] c"\15\8D\CA\44\6A\0F\EE\FF\FF\80\00\7B\23\38\4C\C5", align 8
@opaque = private unnamed_addr constant [16 x i8] c"\15\8D\CA\FF\6A\0F\EE\FF\FF\80\00\FF\23\38\4C\FF", align 8
@rgba = private constant %struct.LmlImage { i32 2, i32 2, i32 4, i32 0, i32 1, i32 1, ptr @source, i64 16 }, align 8
@rgb = private constant %struct.LmlImage { i32 2, i32 2, i32 4, i32 0, i32 0, i32 1, ptr @opaque, i64 16 }, align 8
; A 16-bit gray pixel at an sRGB half-rounding boundary and alpha 65534.
@png = private unnamed_addr constant [70 x i8] c"\89\50\4E\47\0D\0A\1A\0A\00\00\00\0D\49\48\44\52\00\00\00\01\00\00\00\01\10\04\00\00\00\E5\8C\D0\41\00\00\00\0D\49\44\41\54\78\9C\63\E0\DF\FB\FF\1F\00\05\74\02\CA\11\A9\D6\DE\00\00\00\00\49\45\4E\44\AE\42\60\82", align 8
; Top-right RLE origin. Two repeated red pixels followed by one blue.
@tga = private unnamed_addr constant [26 x i8] c"\00\00\0A\00\00\00\00\00\00\00\00\00\03\00\01\00\18\30\81\00\00\FF\00\FF\00\00", align 8
@png_path = private unnamed_addr constant [9 x i8] c"near.png\00"
@tga_path = private unnamed_addr constant [8 x i8] c"rle.tga\00"
@gamma_name = private unnamed_addr constant [10 x i8] c"gamma 2.2\00"
@resize_label = private unnamed_addr constant [24 x i8] c"texture/one_axis_resize\00"
@rgba_label = private unnamed_addr constant [23 x i8] c"texture/rgba_ewa_gamma\00"
@png_label = private unnamed_addr constant [20 x i8] c"texture/png16_alpha\00"
@tga_label = private unnamed_addr constant [16 x i8] c"texture/tga_rle\00"

define internal i1 @resize(ptr %image, float %expected) nounwind {
entry:
  %mm = alloca %struct.LmlMIPMap, align 8
  %built = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr %image, i32 2, i32 0, float 8.0, float 0.0, i1 false)
  %made = icmp ne i32 %built, 0
  br i1 %made, label %sample, label %fail
sample:
  %v = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.125, float 0.125, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_mipmap_free(ptr %mm)
  %ok = fcmp oeq float %v, %expected
  ret i1 %ok
fail:
  ret i1 false
}

define internal i1 @check_rgba() nounwind {
entry:
  %mm = alloca %struct.LmlMIPMap, align 8
  %first = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @rgba, i32 0, i32 3, float 8.0, float 0.0, i1 false)
  %ready = icmp ne i32 %first, 0
  br i1 %ready, label %sample, label %fail
sample:
  %scalar = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.3125, float 0.75, float 0.5, float 0.125, float 0.03125, float 0.0625)
  %color = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.3125, float 0.75, float 0.5, float 0.125, float 0.03125, float 0.0625)
  %last = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.0625, float 0.9375, float 1.25, float 0.0, float 0.0, float 1.25)
  %red = extractvalue %struct.Vec3f %color, 0
  call void @pbrt_mipmap_free(ptr %mm)
  %alpha = fcmp oeq float %scalar, f0x3F000D80
  %srgb = fcmp oeq float %red, f0x3F25755A
  %edge = fcmp oeq float %last, f0x3EA28E0E
  %both = and i1 %alpha, %srgb
  %configured = and i1 %both, %edge
  ; Explicit EWA overrides the nearest filter on the same image.
  %point_map = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @rgba, i32 0, i32 0, float 8.0, float 0.0, i1 false)
  %point_ready = icmp ne i32 %point_map, 0
  br i1 %point_ready, label %explicit, label %fail
explicit:
  %nearest = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.3125, float 0.75, float 0.5, float 0.125, float 0.03125, float 0.0625)
  %forced = call %struct.Vec3f @pbrt_mipmap_lookup_ewa(ptr %mm, float 0.3125, float 0.75, float 0.5, float 0.125, float 0.03125, float 0.0625)
  %point_r = extractvalue %struct.Vec3f %nearest, 0
  %ewa_r = extractvalue %struct.Vec3f %forced, 0
  call void @pbrt_mipmap_free(ptr %mm)
  %diff = fcmp one float %point_r, %red
  %same = fcmp oeq float %ewa_r, %red
  %filtered = and i1 %diff, %same
  %ewa = and i1 %configured, %filtered
  %power = call float @pbrt_texture_gamma(ptr @gamma_name)
  %second = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @rgba, i32 1, i32 0, float 8.0, float %power, i1 false)
  %made = icmp ne i32 %second, 0
  br i1 %made, label %custom, label %fail
custom:
  %opacity = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  %decoded = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  %channel = extractvalue %struct.Vec3f %decoded, 0
  call void @pbrt_mipmap_free(ptr %mm)
  %plain = fcmp oeq float %opacity, f0x3E888889
  %transferred = fcmp oeq float %channel, f0x3B86E0FF
  %gamma = and i1 %plain, %transferred
  %source.ok = and i1 %gamma, %ewa
  %third = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @rgb, i32 1, i32 0, float 8.0, float 0.0, i1 false)
  %built = icmp ne i32 %third, 0
  br i1 %built, label %mean, label %fail
mean:
  %average = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_mipmap_free(ptr %mm)
  %opaque = fcmp oeq float %average, f0x3EF39E49
  %ok = and i1 %opaque, %source.ok
  ret i1 %ok
fail:
  ret i1 false
}

define internal i1 @check_png() nounwind {
entry:
  %img = alloca %struct.LmlImage, align 8
  %mm = alloca %struct.LmlMIPMap, align 8
  %options = alloca [2 x i64], align 8
  store [2 x i64] zeroinitializer, ptr %options, align 8
  %code = call i32 @pbrt_texture_decode(ptr @png, i64 70, ptr %img, i32 0, ptr %options, ptr @png_path)
  %read = icmp ne i32 %code, 0
  br i1 %read, label %build, label %fail
build:
  %ap = getelementptr i8, ptr %options, i64 8
  %a = load i32, ptr %ap, align 4
  %keep = icmp ne i32 %a, 0
  %built = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr %img, i32 1, i32 0, float 8.0, float 0.0, i1 %keep)
  call void @lml_img_free(ptr %img)
  %made = icmp ne i32 %built, 0
  br i1 %made, label %sample, label %fail
sample:
  %v = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  %color = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  %r = extractvalue %struct.Vec3f %color, 0
  call void @pbrt_mipmap_free(ptr %mm)
  %alpha = fcmp oeq float %v, 1.0
  %gray = fcmp oeq float %r, f0x3BA56000
  %both = and i1 %alpha, %gray
  %ok = and i1 %both, %keep
  ret i1 %ok
fail:
  ret i1 false
}

define internal i1 @check_tga() nounwind {
entry:
  %img = alloca %struct.LmlImage, align 8
  %short = call i32 @pbrt_texture_decode(ptr @tga, i64 25, ptr %img, i32 0, ptr null, ptr @tga_path)
  %rejected = icmp eq i32 %short, 0
  br i1 %rejected, label %read, label %unexpected
unexpected:
  call void @lml_img_free(ptr %img)
  ret i1 false
read:
  %code = call i32 @pbrt_texture_decode(ptr @tga, i64 26, ptr %img, i32 0, ptr null, ptr @tga_path)
  %made = icmp ne i32 %code, 0
  br i1 %made, label %sample, label %fail
sample:
  %blue = call float @pbrt_texture_channel(ptr %img, i32 0, i32 0, i32 2, i32 1)
  %red = call float @pbrt_texture_channel(ptr %img, i32 2, i32 0, i32 0, i32 1)
  call void @lml_img_free(ptr %img)
  %left = fcmp oeq float %blue, 1.0
  %right = fcmp oeq float %red, 1.0
  %ok = and i1 %left, %right
  ret i1 %ok
fail:
  ret i1 false
}

@filter_label = private unnamed_addr constant [29 x i8] c"texture/disabled_filter_mode\00"
declare void @pbrt_set_disable_texture_filtering(i32)
@ramp = private constant [4 x i32] [i32 0, i32 1065353216, i32 0, i32 1065353216], align 8
@ramp_image = private constant %struct.LmlImage { i32 2, i32 2, i32 1, i32 2, i32 0, i32 1, ptr @ramp, i64 16 }, align 8

; At zero footprint the requested bilinear filter still interpolates the
; first two texels. Forcing nearest would give zero at this location.
define internal i1 @check_disabled_filter_mode() nounwind {
entry:
  %mm = alloca %struct.LmlMIPMap, align 8
  call void @pbrt_set_disable_texture_filtering(i32 1)
  %built = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @ramp_image, i32 1, i32 1, float 8.0, float 0.0, i1 false)
  call void @pbrt_set_disable_texture_filtering(i32 0)
  %ok = icmp ne i32 %built, 0
  br i1 %ok, label %lookup, label %fail
lookup:
  %v = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.375, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_mipmap_free(ptr %mm)
  %same = fcmp oeq float %v, 0.25
  ret i1 %same
fail:
  ret i1 false
}

@disabled_label = private unnamed_addr constant [24 x i8] c"texture/disabled_images\00"

; Disabling image textures retains just the average level of this 2x2 ramp.
define internal i1 @check_disabled_images() nounwind {
entry:
  %mm = alloca %struct.LmlMIPMap, align 8
  call void @pbrt_set_disable_image_textures(i32 1)
  %built = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr @ramp_image, i32 1, i32 0, float 8.0, float 0.0, i1 false)
  call void @pbrt_set_disable_image_textures(i32 0)
  %ok = icmp ne i32 %built, 0
  br i1 %ok, label %lookup, label %fail
lookup:
  %levels = load i32, ptr %mm, align 8
  %single = icmp eq i32 %levels, 1
  %left = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.25, float 0.25, float 0.0, float 0.0, float 0.0, float 0.0)
  %right = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.75, float 0.75, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @pbrt_mipmap_free(ptr %mm)
  %a = fcmp oeq float %left, 0.5
  %b = fcmp oeq float %right, 0.5
  %both = and i1 %a, %b
  %valid = and i1 %single, %both
  ret i1 %valid
fail:
  ret i1 false
}

define dso_local void @test_texture() nounwind {
entry:
  %quarter = call float @pbrt_encode_srgb(float 0.25)
  %scaled = fmul float %quarter, 255.0
  %rounded = fadd float %scaled, 0.5
  %byte = fptoui float %rounded to i32
  %ok = icmp eq i32 %byte, 137
  %result = zext i1 %ok to i32
  call void @lml_test_record(ptr @srgb_label, i32 %result)
  %x = call i1 @resize(ptr @horizontal, float f0x3E787BB3)
  %y = call i1 @resize(ptr @vertical, float f0x3E563749)
  %both = and i1 %x, %y
  %axes = zext i1 %both to i32
  call void @lml_test_record(ptr @resize_label, i32 %axes)
  %c = call i1 @check_rgba()
  %channels = zext i1 %c to i32
  call void @lml_test_record(ptr @rgba_label, i32 %channels)
  %png = call i1 @check_png()
  %p = zext i1 %png to i32
  call void @lml_test_record(ptr @png_label, i32 %p)
  %tga = call i1 @check_tga()
  %t = zext i1 %tga to i32
  call void @lml_test_record(ptr @tga_label, i32 %t)
  %collapsed = call i1 @check_disabled_images()
  %mean_ok = zext i1 %collapsed to i32
  call void @lml_test_record(ptr @disabled_label, i32 %mean_ok)
  %filtered = call i1 @check_disabled_filter_mode()
  %good = zext i1 %filtered to i32
  call void @lml_test_record(ptr @filter_label, i32 %good)
  ret void
}
