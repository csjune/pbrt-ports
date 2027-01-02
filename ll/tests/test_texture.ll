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
declare void @pbrt_goniometric_map(ptr)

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

@gonio_label = private unnamed_addr constant [26 x i8] c"texture/png16_paeth_gonio\00"
@palette_label = private unnamed_addr constant [22 x i8] c"texture/tga_palette16\00"

; 2 x 2 linear RGBA16. At the last pixel, Paeth selects the upper left,
; above and left bytes for R, G and B respectively. Ignore alpha when
; computing the goniometric map. Its RGB means are 1/2, 5/12, 7/12, 1/4.
@paeth = private unnamed_addr constant [93 x i8] c"\89\50\4E\47\0D\0A\1A\0A\00\00\00\0D\49\48\44\52\00\00\00\02\00\00\00\02\10\06\00\00\00\22\26\D1\67\00\00\00\24\49\44\41\54\78\9C\05\C1\01\11\00\20\08\04\B0\71\67\30\6C\46\33\BF\19\6E\46\B4\DD\60\8C\13\F1\B6\0A\6E\B5\0F\B6\F4\09\05\FD\17\27\AD\00\00\00\00\49\45\4E\44\AE\42\60\82", align 8

define internal i1 @check_paeth() nounwind {
entry:
  %img = alloca %struct.LmlImage, align 8
  %short = call i32 @pbrt_texture_decode(ptr @paeth, i64 45, ptr %img, i32 1, ptr null, ptr @png_path)
  %rejected = icmp eq i32 %short, 0
  br i1 %rejected, label %decode, label %free
decode:
  %rc = call i32 @pbrt_texture_decode(ptr @paeth, i64 93, ptr %img, i32 1, ptr null, ptr @png_path)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %header, label %failed
failed:
  ret i1 false
header:
  %shape = load <4 x i32>, ptr %img, align 8
  %matches = icmp eq <4 x i32> %shape, <i32 2, i32 2, i32 4, i32 1>
  %mask = bitcast <4 x i1> %matches to i4
  %right = icmp eq i4 %mask, -1
  br i1 %right, label %convert, label %free
convert:
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %pixels = load ptr, ptr %pp, align 8
  %rgba = load <16 x i16>, ptr %pixels, align 2
  %samples = icmp eq <16 x i16> %rgba, <i16 14336, i16 14848, i16 13312, i16 15360, i16 14848, i16 0, i16 14336, i16 14336, i16 13312, i16 14336, i16 15360, i16 0, i16 14336, i16 0, i16 13312, i16 13312>
  %bits = bitcast <16 x i1> %samples to i16
  %exact = icmp eq i16 %bits, -1
  call void @pbrt_goniometric_map(ptr %img)
  %map = load %struct.LmlImage, ptr %img, align 8
  %nc = extractvalue %struct.LmlImage %map, 2
  %data = extractvalue %struct.LmlImage %map, 6
  %bytes = extractvalue %struct.LmlImage %map, 7
  %single = icmp eq i32 %nc, 1
  %compact = icmp eq i64 %bytes, 8
  %means = load <4 x i16>, ptr %data, align 2
  %correct = icmp eq <4 x i16> %means, <i16 14336, i16 13995, i16 14507, i16 13312>
  %mean.mask = bitcast <4 x i1> %correct to i4
  %average = icmp eq i4 %mean.mask, -1
  %layout = and i1 %single, %compact
  %values = and i1 %exact, %average
  %valid = and i1 %layout, %values
  br label %free
free:
  %ok = phi i1 [ false, %entry ], [ false, %header ], [ %valid, %convert ]
  call void @lml_img_free(ptr %img)
  ret i1 %ok
}

; A top-right RLE TGA with 16-bit palette indices 257 and 258. The
; 5-bit RGB triples (31,16,1) and (4,28,22) expand to (255,132,8)
; and (33,231,181). The first color is repeated twice.
@palette = private unnamed_addr constant [28 x i8] c"\00\01\09\01\01\02\00\10\00\00\00\00\03\00\01\00\10\30\01\7E\96\13\81\01\01\00\02\01", align 8

define internal i1 @check_palette() nounwind {
entry:
  %img = alloca %struct.LmlImage, align 8
  %raw = alloca [28 x i8], align 8
  %fixture = load [28 x i8], ptr @palette, align 8
  store [28 x i8] %fixture, ptr %raw, align 8
  %last = getelementptr i8, ptr %raw, i64 26
  store i8 0, ptr %last, align 1
  %low = call i32 @pbrt_texture_decode(ptr %raw, i64 28, ptr %img, i32 0, ptr null, ptr @tga_path)
  %below = icmp eq i32 %low, 0
  br i1 %below, label %high, label %free
high:
  store i8 3, ptr %last, align 1
  %above = call i32 @pbrt_texture_decode(ptr %raw, i64 28, ptr %img, i32 0, ptr null, ptr @tga_path)
  %rejected = icmp eq i32 %above, 0
  br i1 %rejected, label %decode, label %free
decode:
  %rc = call i32 @pbrt_texture_decode(ptr @palette, i64 28, ptr %img, i32 0, ptr null, ptr @tga_path)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %header, label %failed
failed:
  ret i1 false
header:
  %shape = load <4 x i32>, ptr %img, align 8
  %matches = icmp eq <4 x i32> %shape, <i32 3, i32 1, i32 3, i32 0>
  %mask = bitcast <4 x i1> %matches to i4
  %right = icmp eq i4 %mask, -1
  br i1 %right, label %values, label %free
values:
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %pixels = load ptr, ptr %pp, align 8
  %rgb = load <9 x i8>, ptr %pixels, align 1
  %colors = icmp eq <9 x i8> %rgb, <i8 33, i8 231, i8 181, i8 255, i8 132, i8 8, i8 255, i8 132, i8 8>
  %bits = bitcast <9 x i1> %colors to i9
  %exact = icmp eq i9 %bits, -1
  br label %free
free:
  %valid = phi i1 [ false, %entry ], [ false, %high ], [ false, %header ], [ %exact, %values ]
  call void @lml_img_free(ptr %img)
  ret i1 %valid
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
  %paeth = call i1 @check_paeth()
  %means = zext i1 %paeth to i32
  call void @lml_test_record(ptr @gonio_label, i32 %means)
  %palette = call i1 @check_palette()
  %colors = zext i1 %palette to i32
  call void @lml_test_record(ptr @palette_label, i32 %colors)
  %collapsed = call i1 @check_disabled_images()
  %mean_ok = zext i1 %collapsed to i32
  call void @lml_test_record(ptr @disabled_label, i32 %mean_ok)
  %filtered = call i1 @check_disabled_filter_mode()
  %good = zext i1 %filtered to i32
  call void @lml_test_record(ptr @filter_label, i32 %good)
  ret void
}
