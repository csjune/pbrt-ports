; SPDX-License-Identifier: Apache-2.0
; Same 8x6 scenes and seeds as the Minst integrator checks. References
; are means of all 144 full-precision PFM channels from the CPU ports.
; Reading the PFM also tests the integrator's output and splat scaling.

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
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

declare void @lml_test_record(ptr, i32)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare void @pbrt_colorspace_init_builtins()
declare i32 @test_write_scene(ptr, ptr)
declare i32 @lml_fs_remove(ptr)
declare i32 @lml_fs_exists(ptr)
declare i32 @lml_fs_mkdir_p(ptr, i32)
declare void @pbrt_scene_init(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare i1 @pbrt_force_diffuse_enabled(ptr)
declare void @pbrt_set_disable_texture_filtering(i32)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_image_read(ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare double @llvm.fabs.f64(double)
declare i1 @llvm.is.fpclass.f32(float, i32 immarg)
declare i32 @pbrt_render_path(ptr, ptr)
declare i32 @pbrt_render_volpath(ptr, ptr)
declare i32 @pbrt_render_simplepath(ptr, ptr)
declare i32 @pbrt_render_ao(ptr, ptr)
declare i32 @pbrt_render_lightpath(ptr, ptr)
declare i32 @pbrt_render_randomwalk(ptr, ptr)
declare i32 @pbrt_render_bdpt(ptr, ptr)
declare i32 @pbrt_render_mlt(ptr, ptr)
declare i32 @pbrt_render_sppm(ptr, ptr)
declare i32 @pbrt_render_wavefront(ptr, ptr)

@file = private unnamed_addr constant [30 x i8] c"build/test_tmp/transport.pbrt\00"
@output = private unnamed_addr constant [29 x i8] c"build/test_tmp/transport.pfm\00"

; In the FP64 coated random walk a single direction can select another
; layered random stream. Pin that pixel independently of the other 141
; channels, just as in the Minst reference.
define internal i1 @check_image(ptr %img, double %reference, i1 %separate) nounwind {
entry:
  %w = load i32, ptr %img, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %h = load i32, ptr %hp, align 4
  %c = load i32, ptr %cp, align 4
  %width = icmp eq i32 %w, 8
  %height = icmp eq i32 %h, 6
  %rgb = icmp eq i32 %c, 3
  %shape = and i1 %width, %height
  %valid = and i1 %shape, %rgb
  br i1 %valid, label %loop, label %failed
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %sum = phi double [ 0.0, %entry ], [ %total, %advance ]
  %x = and i32 %i, 7
  %y = lshr i32 %i, 3
  %r = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 3)
  %g = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 3)
  %b = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 3)
  %rd = fpext float %r to double
  %gd = fpext float %g to double
  %bd = fpext float %b to double
  %pixel = icmp eq i32 %i, 19
  %isolate = and i1 %pixel, %separate
  br i1 %isolate, label %layered, label %accumulate
layered:
  %red = fcmp oeq double %rd, 0.22021690011024475
  %green = fcmp oeq double %gd, 0.29244473576545715
  %blue = fcmp oeq double %bd, 0.2728542685508728
  %rg = and i1 %red, %green
  %all = and i1 %rg, %blue
  br i1 %all, label %advance, label %failed
accumulate:
  %sr = fadd double %sum, %rd
  %sg = fadd double %sr, %gd
  %sb = fadd double %sg, %bd
  br label %advance
advance:
  %total = phi double [ %sum, %layered ], [ %sb, %accumulate ]
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, 48
  br i1 %more, label %loop, label %finish
finish:
  %n = select i1 %separate, double 141.0, double 144.0
  %mean = fdiv double %total, %n
  %delta = fsub double %mean, %reference
  %error = call double @llvm.fabs.f64(double %delta)
  %near = fcmp olt double %error, 6.0e-6
  ret i1 %near
failed:
  ret i1 false
}

define internal i1 @render_image(ptr %path, ptr %sc, ptr %img, i32 %kind, i1 %force, ptr %render) nounwind {
entry:
  call i32 @lml_fs_remove(ptr @output)
  %read = call i32 @pbrt_parse_scene_file(ptr %path, ptr %sc)
  %parsed = icmp ne i32 %read, 0
  br i1 %parsed, label %options, label %failed
options:
  %kp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %actual = load i32, ptr %kp, align 4
  %selected = icmp eq i32 %actual, %kind
  %forced = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %enabled = icmp eq i1 %forced, %force
  %matched = and i1 %selected, %enabled
  br i1 %matched, label %finalize, label %failed
finalize:
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %fin, 0
  br i1 %ready, label %run, label %failed
run:
  %rc = call i32 %render(ptr %sc, ptr @output)
  %ok = icmp ne i32 %rc, 0
  br i1 %ok, label %load, label %failed
load:
  %result = call i32 @pbrt_image_read(ptr @output, ptr %img)
  %loaded = icmp ne i32 %result, 0
  ret i1 %loaded
failed:
  ret i1 false
}

define internal void @finish_transport(ptr %sc) nounwind {
entry:
  call void @pbrt_scene_free(ptr %sc)
  call void @pbrt_set_disable_texture_filtering(i32 0)
  call i32 @lml_fs_remove(ptr @output)
  ret void
}

define internal void @check(ptr %name, ptr %text, i32 %kind, i1 %force, ptr %render, double %fp32, double %fp64, i1 %special) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %img = alloca %struct.PbrtImage, align 8
  call void @pbrt_scene_init(ptr %sc)
  %saved = call i32 @test_write_scene(ptr @file, ptr %text)
  %written = icmp ne i32 %saved, 0
  br i1 %written, label %run, label %done
run:
  %loaded = call i1 @render_image(ptr @file, ptr %sc, ptr %img, i32 %kind, i1 %force, ptr %render)
  br i1 %loaded, label %verify, label %done
verify:
  %stride = getelementptr float, ptr null, i64 1
  %bytes = ptrtoint ptr %stride to i64
  %wide = icmp eq i64 %bytes, 8
  %expected = select i1 %wide, double %fp64, double %fp32
  %isolate = and i1 %special, %wide
  %valid = call i1 @check_image(ptr %img, double %expected, i1 %isolate)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ false, %run ], [ %valid, %verify ]
  call void @finish_transport(ptr %sc)
  call i32 @lml_fs_remove(ptr @file)
  %status = zext i1 %pass to i32
  call void @lml_test_record(ptr %name, i32 %status)
  ret void
}

@retry_file = private unnamed_addr constant [33 x i8] c"tests/data/integrator-retry.pbrt\00"
@retry_default = private unnamed_addr constant [33 x i8] c"build/test_tmp/retry-default.pfm\00"
@case_path_retry = private unnamed_addr constant [30 x i8] c"integrators/path_output_retry\00"
@case_volpath_retry = private unnamed_addr constant [33 x i8] c"integrators/volpath_output_retry\00"
@case_wavefront_retry = private unnamed_addr constant [35 x i8] c"integrators/wavefront_output_retry\00"

; The orthographic rays see the emitter on the left and empty space on the right.
define internal i1 @retry_pixels(ptr captures(none) %img) nounwind memory(read) {
entry:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %c = load i32, ptr %cp, align 4
  %width = icmp eq i32 %w, 2
  %height = icmp eq i32 %h, 1
  %rgb = icmp eq i32 %c, 3
  %size = and i1 %width, %height
  %shape = and i1 %size, %rgb
  br i1 %shape, label %loop, label %failed
loop:
  %channel = phi i32 [ 0, %entry ], [ %next, %advance ]
  %sum = phi float [ 0.0, %entry ], [ %total, %advance ]
  %lit = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 %channel, i32 3)
  %dark = call float @lml_img_get_channel(ptr %img, i32 1, i32 0, i32 %channel, i32 3)
  %black = fcmp oeq float %dark, 0.0
  br i1 %black, label %advance, label %failed
advance:
  %total = fadd float %sum, %lit
  %next = add nuw nsw i32 %channel, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %loop, label %done
done:
  %lit_ok = fcmp ogt float %total, 0.0
  %finite = call i1 @llvm.is.fpclass.f32(float %total, i32 504)
  %ok = and i1 %lit_ok, %finite
  ret i1 %ok
failed:
  ret i1 false
}

define internal void @check_output_retry(ptr %name, ptr %render, i32 %kind, i1 %wavefront) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %img = alloca %struct.PbrtImage, align 8
  call void @pbrt_scene_init(ptr %sc)
  call i32 @lml_fs_remove(ptr @retry_default)
  ; A directory at the PFM path blocks writes even for privileged users.
  call i32 @lml_fs_remove(ptr @output)
  %dir = call i32 @lml_fs_mkdir_p(ptr @output, i32 493)
  %read = call i32 @pbrt_parse_scene_file(ptr @retry_file, ptr %sc)
  %created = icmp eq i32 %dir, 1
  %parsed = icmp ne i32 %read, 0
  %setup = and i1 %created, %parsed
  br i1 %setup, label %finalize, label %done
finalize:
  %kp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %wp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  %wf = zext i1 %wavefront to i32
  store i32 %kind, ptr %kp, align 4
  store i32 %wf, ptr %wp, align 4
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %fin, 0
  br i1 %ready, label %blocked, label %done
blocked:
  %first = call i32 %render(ptr %sc, ptr @output)
  %removed = call i32 @lml_fs_remove(ptr @output)
  %failed = icmp eq i32 %first, 0
  %cleared = icmp eq i32 %removed, 1
  %rejected = and i1 %failed, %cleared
  %pp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 9
  %pixels = load ptr, ptr %pp, align 8
  %allocated = icmp ne ptr %pixels, null
  %check = and i1 %rejected, %allocated
  br i1 %check, label %sampled, label %done
sampled:
  %weightp = getelementptr double, ptr %pixels, i64 3
  %weight = load double, ptr %weightp, align 8
  %ran = fcmp ogt double %weight, 0.0
  br i1 %ran, label %retry, label %done
retry:
  ; Clear the lit pixel so a stale film cannot pass the retry.
  store <4 x double> zeroinitializer, ptr %pixels, align 8
  %second = call i32 %render(ptr %sc, ptr @output)
  %saved = icmp eq i32 %second, 1
  %fallback = call i32 @lml_fs_exists(ptr @retry_default)
  %override = icmp eq i32 %fallback, 0
  %success = and i1 %saved, %override
  br i1 %success, label %load, label %done
load:
  %result = call i32 @pbrt_image_read(ptr @output, ptr %img)
  %loaded = icmp ne i32 %result, 0
  br i1 %loaded, label %verify, label %done
verify:
  %valid = call i1 @retry_pixels(ptr %img)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ false, %finalize ], [ false, %blocked ], [ false, %sampled ], [ false, %retry ], [ false, %load ], [ %valid, %verify ]
  call void @finish_transport(ptr %sc)
  call i32 @lml_fs_remove(ptr @retry_default)
  %status = zext i1 %pass to i32
  call void @lml_test_record(ptr %name, i32 %status)
  ret void
}

@case_bdpt_single_scatter = private unnamed_addr constant [32 x i8] c"integrators/bdpt_single_scatter\00"
@fog = private unnamed_addr constant [36 x i8] c"tests/data/bdpt-single-scatter.pbrt\00"
@absorber = private unnamed_addr constant [32 x i8] c"tests/data/bdpt-absorption.pbrt\00"

; The point source is outside the sphere. Scattering can light the center,
; but a corner ray misses the medium and a pure absorber cannot return light.
define internal i1 @medium_pixels(ptr %img, i1 %scatter) nounwind {
entry:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i32 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i32 0, i32 2
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %n = load i32, ptr %cp, align 4
  %width = icmp eq i32 %w, 16
  %height = icmp eq i32 %h, 16
  %rgb = icmp eq i32 %n, 3
  %size = and i1 %width, %height
  %valid = and i1 %size, %rgb
  %absorb = xor i1 %scatter, true
  br i1 %valid, label %loop, label %failed
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %sum = phi double [ 0.0, %entry ], [ %total, %advance ]
  %upper = phi double [ 0.0, %entry ], [ %up, %advance ]
  %lower = phi double [ 0.0, %entry ], [ %down, %advance ]
  %pixel = udiv i32 %i, 3
  %c = urem i32 %i, 3
  %x = and i32 %pixel, 15
  %y = lshr i32 %pixel, 4
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 3)
  %finite = call i1 @llvm.is.fpclass.f32(float %v, i32 504)
  %left = icmp eq i32 %x, 0
  %right = icmp eq i32 %x, 15
  %top = icmp eq i32 %y, 0
  %bottom = icmp eq i32 %y, 15
  %side = or i1 %left, %right
  %edge = or i1 %top, %bottom
  %corner = and i1 %side, %edge
  %black = or i1 %absorb, %corner
  %zero = fcmp oeq float %v, 0.0
  %allowed = select i1 %black, i1 %zero, i1 true
  %ok = and i1 %allowed, %finite
  br i1 %ok, label %advance, label %failed
advance:
  ; Include the green channel of exactly the central 4x4 pixels.
  %dx = sub i32 %x, 6
  %dy = sub i32 %y, 6
  %cx = icmp ult i32 %dx, 4
  %cy = icmp ult i32 %dy, 4
  %center = and i1 %cx, %cy
  %green = icmp eq i32 %c, 1
  %include = and i1 %center, %green
  %vd = fpext float %v to double
  %term = select i1 %include, double %vd, double 0.0
  %total = fadd double %sum, %term
  ; PFM decoding restores top-down rows. Light from +Y is attenuated
  ; more on the bottom half of the central 6x6 region.
  %u = sub i32 %x, 5
  %vrow = sub i32 %y, 5
  %inside_x = icmp ult i32 %u, 6
  %inside_y = icmp ult i32 %vrow, 6
  %square = and i1 %inside_x, %inside_y
  %sample = and i1 %green, %square
  %value = select i1 %sample, double %vd, double 0.0
  %above = icmp ult i32 %y, 8
  %a = select i1 %above, double %value, double 0.0
  %b = select i1 %above, double 0.0, double %value
  %up = fadd double %upper, %a
  %down = fadd double %lower, %b
  %next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %next, 768
  br i1 %done, label %finish, label %loop
finish:
  %mean = fdiv double %total, 16.0
  %positive = fcmp ogt double %mean, 0.0
  %lit = fcmp ogt double %down, 0.0
  %bound = fmul double %down, f0x400199999999999A ; 2.2
  %attenuated = fcmp ogt double %up, %bound
  %contrast = and i1 %lit, %attenuated
  %correct = and i1 %positive, %contrast
  %pass = or i1 %absorb, %correct
  ret i1 %pass
failed:
  ret i1 false
}

define internal i1 @bdpt_medium(ptr %path, i1 %scatter) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %img = alloca %struct.PbrtImage, align 8
  call void @pbrt_scene_init(ptr %sc)
  %loaded = call i1 @render_image(ptr %path, ptr %sc, ptr %img, i32 7, i1 false, ptr @pbrt_render_bdpt)
  br i1 %loaded, label %verify, label %done
verify:
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 3
  %dp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 5
  %spp = load i32, ptr %sp, align 4
  %depth = load i32, ptr %dp, align 4
  %samples = icmp eq i32 %spp, 128
  %single = icmp eq i32 %depth, 1
  %options = and i1 %samples, %single
  %pixels = call i1 @medium_pixels(ptr %img, i1 %scatter)
  %valid = and i1 %options, %pixels
  call void @lml_img_free(ptr %img)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ %valid, %verify ]
  call void @finish_transport(ptr %sc)
  ret i1 %pass
}

@case_bdpt_diffuse = private unnamed_addr constant [25 x i8] c"integrators/bdpt_diffuse\00"
@scene_bdpt_diffuse = private unnamed_addr constant [490 x i8] c"Option \22disabletexturefiltering\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8 \22integer seed\22 7\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22tex\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 3 \22float vscale\22 3\0AMaterial \22diffuse\22 \22texture reflectance\22 \22tex\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_bdpt_diffusetransmission = private unnamed_addr constant [37 x i8] c"integrators/bdpt_diffusetransmission\00"
@scene_bdpt_diffusetransmission = private unnamed_addr constant [530 x i8] c"Option \22disabletexturefiltering\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8 \22integer seed\22 7\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22tex\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 3 \22float vscale\22 3\0AMaterial \22diffusetransmission\22 \22rgb transmittance\22 [0 0 0] \22texture reflectance\22 \22tex\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_path = private unnamed_addr constant [31 x i8] c"integrators/force_diffuse_path\00"
@scene_force_diffuse_path = private unnamed_addr constant [378 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_volpath = private unnamed_addr constant [34 x i8] c"integrators/force_diffuse_volpath\00"
@scene_force_diffuse_volpath = private unnamed_addr constant [382 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22dielectric\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_simplepath = private unnamed_addr constant [37 x i8] c"integrators/force_diffuse_simplepath\00"
@scene_force_diffuse_simplepath = private unnamed_addr constant [394 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22simplepath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22diffusetransmission\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_randomwalk = private unnamed_addr constant [37 x i8] c"integrators/force_diffuse_randomwalk\00"
@scene_force_diffuse_randomwalk = private unnamed_addr constant [385 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22randomwalk\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22dielectric\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_lightpath = private unnamed_addr constant [36 x i8] c"integrators/force_diffuse_lightpath\00"
@scene_force_diffuse_lightpath = private unnamed_addr constant [455 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22lightpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_force_diffuse_ambientocclusion = private unnamed_addr constant [43 x i8] c"integrators/force_diffuse_ambientocclusion\00"
@scene_force_diffuse_ambientocclusion = private unnamed_addr constant [441 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22ambientocclusion\22\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_force_diffuse_bdpt = private unnamed_addr constant [31 x i8] c"integrators/force_diffuse_bdpt\00"
@scene_force_diffuse_bdpt = private unnamed_addr constant [382 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coateddiffuse\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_force_diffuse_sppm = private unnamed_addr constant [31 x i8] c"integrators/force_diffuse_sppm\00"
@scene_force_diffuse_sppm = private unnamed_addr constant [483 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_force_diffuse_mlt = private unnamed_addr constant [30 x i8] c"integrators/force_diffuse_mlt\00"
@scene_force_diffuse_mlt = private unnamed_addr constant [457 x i8] c"Option \22forcediffuse\22 true\0AOption \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22mlt\22 \22integer maxdepth\22 3 \22integer chains\22 1 \22integer bootstrapsamples\22 256 \22integer mutationsperpixel\22 8\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_simplepath_subsurface = private unnamed_addr constant [34 x i8] c"integrators/simplepath_subsurface\00"
@scene_simplepath_subsurface = private unnamed_addr constant [380 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22simplepath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_randomwalk_subsurface = private unnamed_addr constant [34 x i8] c"integrators/randomwalk_subsurface\00"
@scene_randomwalk_subsurface = private unnamed_addr constant [380 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22randomwalk\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_lightpath_subsurface = private unnamed_addr constant [33 x i8] c"integrators/lightpath_subsurface\00"
@scene_lightpath_subsurface = private unnamed_addr constant [451 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22lightpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_bdpt_subsurface = private unnamed_addr constant [28 x i8] c"integrators/bdpt_subsurface\00"
@scene_bdpt_subsurface = private unnamed_addr constant [374 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_sppm_conductor = private unnamed_addr constant [27 x i8] c"integrators/sppm_conductor\00"
@scene_sppm_conductor = private unnamed_addr constant [385 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22conductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0A\00"
@case_randomwalk_checker = private unnamed_addr constant [31 x i8] c"integrators/randomwalk_checker\00"
@scene_randomwalk_checker = private unnamed_addr constant [453 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22randomwalk\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_randomwalk_force_checker = private unnamed_addr constant [37 x i8] c"integrators/randomwalk_force_checker\00"
@scene_randomwalk_force_checker = private unnamed_addr constant [480 x i8] c"Option \22seed\22 7\0AOption \22forcediffuse\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22randomwalk\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_lightpath_checker = private unnamed_addr constant [30 x i8] c"integrators/lightpath_checker\00"
@scene_lightpath_checker = private unnamed_addr constant [524 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22lightpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_lightpath_force_checker = private unnamed_addr constant [36 x i8] c"integrators/lightpath_force_checker\00"
@scene_lightpath_force_checker = private unnamed_addr constant [551 x i8] c"Option \22seed\22 7\0AOption \22forcediffuse\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22lightpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_sppm_checker = private unnamed_addr constant [25 x i8] c"integrators/sppm_checker\00"
@scene_sppm_checker = private unnamed_addr constant [552 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_sppm_force_checker = private unnamed_addr constant [31 x i8] c"integrators/sppm_force_checker\00"
@scene_sppm_force_checker = private unnamed_addr constant [579 x i8] c"Option \22seed\22 7\0AOption \22forcediffuse\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_sppm_black_checker = private unnamed_addr constant [31 x i8] c"integrators/sppm_black_checker\00"
@scene_sppm_black_checker = private unnamed_addr constant [609 x i8] c"Option \22seed\22 5\0AOption \22disabletexturefiltering\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22float radius\22 .4 \22integer photonsperiteration\22 256\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@scene64_sppm_black_checker = private unnamed_addr constant [610 x i8] c"Option \22seed\22 2\0AOption \22disabletexturefiltering\22 true\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 16\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22float radius\22 .4 \22integer photonsperiteration\22 256\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0ATexture \22c\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 4 \22float vscale\22 4\0AMaterial \22diffuse\22 \22texture reflectance\22 \22c\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_simplepath_coatedconductor = private unnamed_addr constant [39 x i8] c"integrators/simplepath_coatedconductor\00"
@scene_simplepath_coatedconductor = private unnamed_addr constant [363 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22simplepath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coatedconductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_randomwalk_coateddiffuse = private unnamed_addr constant [37 x i8] c"integrators/randomwalk_coateddiffuse\00"
@scene_randomwalk_coateddiffuse = private unnamed_addr constant [361 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22randomwalk\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coateddiffuse\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_sppm_dielectric = private unnamed_addr constant [28 x i8] c"integrators/sppm_dielectric\00"
@scene_sppm_dielectric = private unnamed_addr constant [457 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22dielectric\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_sppm_subsurface = private unnamed_addr constant [28 x i8] c"integrators/sppm_subsurface\00"
@scene_sppm_subsurface = private unnamed_addr constant [479 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_sppm_subsurface_explicit = private unnamed_addr constant [37 x i8] c"integrators/sppm_subsurface_explicit\00"
@scene_sppm_subsurface_explicit = private unnamed_addr constant [501 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22sppm\22 \22integer maxdepth\22 3 \22integer photonsperiteration\22 64\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22 \22float eta\22 1.3579234\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_path_coatedconductor = private unnamed_addr constant [33 x i8] c"integrators/path_coatedconductor\00"
@scene_path_coatedconductor = private unnamed_addr constant [357 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coatedconductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_volpath_coatedconductor = private unnamed_addr constant [36 x i8] c"integrators/volpath_coatedconductor\00"
@scene_volpath_coatedconductor = private unnamed_addr constant [360 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coatedconductor\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_lightpath_coateddiffuse = private unnamed_addr constant [36 x i8] c"integrators/lightpath_coateddiffuse\00"
@scene_lightpath_coateddiffuse = private unnamed_addr constant [432 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22lightpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coateddiffuse\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0AMaterial \22diffuse\22\0ATranslate 1 0 -.35\0AShape \22sphere\22 \22float radius\22 .5\0A\00"
@case_bdpt_coateddiffuse = private unnamed_addr constant [31 x i8] c"integrators/bdpt_coateddiffuse\00"
@scene_bdpt_coateddiffuse = private unnamed_addr constant [355 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coateddiffuse\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_medium_area = private unnamed_addr constant [34 x i8] c"integrators/wavefront_medium_area\00"
@scene_wavefront_medium_area = private unnamed_addr constant [646 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.15 .05 .10] \22rgb sigma_s\22 [.10 .25 .2]\0AMediumInterface \22fog\22 \22fog\22\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [12 10 8] \22bool twosided\22 true\0AShape \22trianglemesh\22 \22point3 P\22 [-2 4 -1 1 4 -1 1 4 1] \22integer indices\22 [0 1 2]\0AAttributeEnd\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.6 0.3 0.8]\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_medium_interface = private unnamed_addr constant [39 x i8] c"integrators/wavefront_medium_interface\00"
@scene_wavefront_medium_interface = private unnamed_addr constant [498 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22zsobol\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.15 .05 .10] \22rgb sigma_s\22 [.10 .25 .2]\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [-0.5 4 0] \22rgb I\22 [22 21 20]\0AMaterial \22interface\22\0AMediumInterface \22fog\22 \22\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_medium_override = private unnamed_addr constant [38 x i8] c"integrators/wavefront_medium_override\00"
@scene_wavefront_medium_override = private unnamed_addr constant [445 x i8] c"Option \22seed\22 12\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22halton\22 \22integer pixelsamples\22 8\0A \22integer seed\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [.15 .05 .10] \22rgb sigma_s\22 [.10 .25 .2]\0AMediumInterface \22fog\22 \22fog\22\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [-0.5 4 0] \22rgb I\22 [22 21 20]\0A\00"
@case_wavefront_subsurface_rough = private unnamed_addr constant [39 x i8] c"integrators/wavefront_subsurface_rough\00"
@scene_wavefront_subsurface_rough = private unnamed_addr constant [413 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22 \22float roughness\22 .17\0ATranslate -0.1 0.2 3\0AReverseOrientation\0AShape \22disk\22 \22float radius\22 60\0A\00"
@case_wavefront_subsurface_area = private unnamed_addr constant [38 x i8] c"integrators/wavefront_subsurface_area\00"
@scene_wavefront_subsurface_area = private unnamed_addr constant [520 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [12 10 8] \22bool twosided\22 true\0AShape \22trianglemesh\22 \22point3 P\22 [-2 4 -1 1 4 -1 1 4 1] \22integer indices\22 [0 1 2]\0AAttributeEnd\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AReverseOrientation\0AShape \22disk\22 \22float radius\22 60\0A\00"
@case_wavefront_subsurface_interface = private unnamed_addr constant [43 x i8] c"integrators/wavefront_subsurface_interface\00"
@scene_wavefront_subsurface_interface = private unnamed_addr constant [495 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AAttributeBegin\0AMaterial \22interface\22\0ATranslate .21 .1 1.1\0AShape \22sphere\22 \22float radius\22 .45\0AAttributeEnd\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22\0ATranslate -0.1 0.2 3\0AReverseOrientation\0AShape \22disk\22 \22float radius\22 60\0A\00"
@case_wavefront_subsurface_colored = private unnamed_addr constant [41 x i8] c"integrators/wavefront_subsurface_colored\00"
@scene_wavefront_subsurface_colored = private unnamed_addr constant [437 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22rgb reflectance\22 [.7 .3 .5] \22rgb mfp\22 [.24 .15 .3] \22float eta\22 1.4\0ATranslate -0.1 0.2 3\0AReverseOrientation\0AShape \22disk\22 \22float radius\22 60\0A\00"
@case_wavefront_subsurface_unused = private unnamed_addr constant [40 x i8] c"integrators/wavefront_subsurface_unused\00"
@scene_wavefront_subsurface_unused = private unnamed_addr constant [477 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMakeNamedMaterial \22named\22 \22string type\22 \22subsurface\22 \22string name\22 \22Skin1\22\0AMaterial \22diffuse\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\0ATranslate 1 0 -.7\0AShape \22sphere\22 \22float radius\22 .55\0A\00"
@case_wavefront_subsurface_mix0 = private unnamed_addr constant [38 x i8] c"integrators/wavefront_subsurface_mix0\00"
@scene_wavefront_subsurface_mix0 = private unnamed_addr constant [508 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMakeNamedMaterial \22a\22 \22string type\22 \22subsurface\22 \22string name\22 \22Skin1\22\0AMakeNamedMaterial \22b\22 \22string type\22 \22diffuse\22\0AMaterial \22mix\22 \22string materials\22 [\22a\22 \22b\22] \22float amount\22 0\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_subsurface_mix1 = private unnamed_addr constant [38 x i8] c"integrators/wavefront_subsurface_mix1\00"
@scene_wavefront_subsurface_mix1 = private unnamed_addr constant [508 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMakeNamedMaterial \22a\22 \22string type\22 \22subsurface\22 \22string name\22 \22Skin1\22\0AMakeNamedMaterial \22b\22 \22string type\22 \22diffuse\22\0AMaterial \22mix\22 \22string materials\22 [\22a\22 \22b\22] \22float amount\22 1\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_marble = private unnamed_addr constant [29 x i8] c"integrators/wavefront_marble\00"
@scene_wavefront_marble = private unnamed_addr constant [375 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Marble\22\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_scaled_mfp = private unnamed_addr constant [33 x i8] c"integrators/wavefront_scaled_mfp\00"
@scene_wavefront_scaled_mfp = private unnamed_addr constant [438 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22rgb reflectance\22 [.7 .3 .5] \22rgb mfp\22 [.24 .15 .3] \22float eta\22 1.4 \22float scale\22 1.7\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_volpath_scaled_skin = private unnamed_addr constant [32 x i8] c"integrators/volpath_scaled_skin\00"
@scene_volpath_scaled_skin = private unnamed_addr constant [389 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22zsobol\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22subsurface\22 \22string name\22 \22Skin1\22 \22float scale\22 17\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_fog_glass = private unnamed_addr constant [32 x i8] c"integrators/wavefront_fog_glass\00"
@scene_wavefront_fog_glass = private unnamed_addr constant [521 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22volpath\22 \22integer maxdepth\22 3\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_s\22 [.2 .15 .1] \22rgb sigma_a\22 [.05 .18 .3]\0AMediumInterface \22fog\22 \22fog\22\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [-.5 3 0] \22rgb I\22 [22 21 20]\0AMaterial \22dielectric\22 \22float eta\22 1.33\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_wavefront_mirror = private unnamed_addr constant [29 x i8] c"integrators/wavefront_mirror\00"
@scene_wavefront_mirror = private unnamed_addr constant [358 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coatedconductor\22 \0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_bdpt_rough_layer = private unnamed_addr constant [29 x i8] c"integrators/bdpt_rough_layer\00"
@scene_bdpt_rough_layer = private unnamed_addr constant [377 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coateddiffuse\22 \22float roughness\22 0.2\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"
@case_bdpt_rough_conductor = private unnamed_addr constant [33 x i8] c"integrators/bdpt_rough_conductor\00"
@scene_bdpt_rough_conductor = private unnamed_addr constant [389 x i8] c"Option \22seed\22 7\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 6 \22bool savefp16\22 false\0ASampler \22independent\22 \22integer pixelsamples\22 8\0AIntegrator \22bdpt\22 \22integer maxdepth\22 3\0ACamera \22perspective\22 \22float fov\22 43\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [0.7 0.9 0.6]\0AMaterial \22coatedconductor\22 \22float interface.roughness\22 0.2\0ATranslate -0.1 0.2 3\0AShape \22sphere\22 \22float radius\22 .7\0A\00"

define dso_local void @test_transport() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @lml_parallel_init(i32 1)
  call void @check_output_retry(ptr @case_path_retry, ptr @pbrt_render_path, i32 0, i1 false)
  call void @check_output_retry(ptr @case_volpath_retry, ptr @pbrt_render_volpath, i32 1, i1 false)
  call void @check_output_retry(ptr @case_wavefront_retry, ptr @pbrt_render_wavefront, i32 0, i1 true)
  call void @check(ptr @case_bdpt_diffuse, ptr @scene_bdpt_diffuse, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.6743102264299523, double 0.696284461611261, i1 false)
  call void @check(ptr @case_bdpt_diffusetransmission, ptr @scene_bdpt_diffusetransmission, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.6743102264299523, double 0.696284461611261, i1 false)
  call void @check(ptr @case_force_diffuse_path, ptr @scene_force_diffuse_path, i32 0, i1 true, ptr @pbrt_render_path, double 0.6901201162901189, double 0.6987237313555347, i1 false)
  call void @check(ptr @case_force_diffuse_volpath, ptr @scene_force_diffuse_volpath, i32 1, i1 true, ptr @pbrt_render_volpath, double 0.656588882414831, double 0.6638652038657002, i1 false)
  call void @check(ptr @case_force_diffuse_simplepath, ptr @scene_force_diffuse_simplepath, i32 2, i1 true, ptr @pbrt_render_simplepath, double 0.6590312394416995, double 0.6667641989058919, i1 false)
  call void @check(ptr @case_force_diffuse_randomwalk, ptr @scene_force_diffuse_randomwalk, i32 6, i1 true, ptr @pbrt_render_randomwalk, double 0.6434763838640518, double 0.6846470653803812, i1 false)
  call void @check(ptr @case_force_diffuse_lightpath, ptr @scene_force_diffuse_lightpath, i32 5, i1 true, ptr @pbrt_render_lightpath, double 0.6417309110984206, double 0.618167521018121, i1 false)
  call void @check(ptr @case_force_diffuse_ambientocclusion, ptr @scene_force_diffuse_ambientocclusion, i32 4, i1 true, ptr @pbrt_render_ao, double 0.3482751935823924, double 0.31826221209485084, i1 false)
  call void @check(ptr @case_force_diffuse_bdpt, ptr @scene_force_diffuse_bdpt, i32 7, i1 true, ptr @pbrt_render_bdpt, double 0.6346137877553701, double 0.6466056932177808, i1 false)
  call void @check(ptr @case_force_diffuse_sppm, ptr @scene_force_diffuse_sppm, i32 9, i1 true, ptr @pbrt_render_sppm, double 0.6118676259906756, double 0.6321842429331608, i1 false)
  call void @check(ptr @case_force_diffuse_mlt, ptr @scene_force_diffuse_mlt, i32 8, i1 true, ptr @pbrt_render_mlt, double 0.5808344733801883, double 0.6528391354343815, i1 false)
  call void @check(ptr @case_simplepath_subsurface, ptr @scene_simplepath_subsurface, i32 2, i1 false, ptr @pbrt_render_simplepath, double 0.7393399046527015, double 0.7393384226080444, i1 false)
  call void @check(ptr @case_randomwalk_subsurface, ptr @scene_randomwalk_subsurface, i32 6, i1 false, ptr @pbrt_render_randomwalk, double 0.5644590409679545, double 0.5978702743434243, i1 false)
  call void @check(ptr @case_lightpath_subsurface, ptr @scene_lightpath_subsurface, i32 5, i1 false, ptr @pbrt_render_lightpath, double 0.5346912141540088, double 0.527608211333346, i1 false)
  call void @check(ptr @case_bdpt_subsurface, ptr @scene_bdpt_subsurface, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.7393399013413323, double 0.7379127113769451, i1 false)
  call void @check(ptr @case_sppm_conductor, ptr @scene_sppm_conductor, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.6672850414696667, double 0.6808806777828269, i1 false)
  call void @check(ptr @case_randomwalk_checker, ptr @scene_randomwalk_checker, i32 6, i1 false, ptr @pbrt_render_randomwalk, double 0.6742157492683165, double 0.6748172088215748, i1 false)
  call void @check(ptr @case_randomwalk_force_checker, ptr @scene_randomwalk_force_checker, i32 6, i1 true, ptr @pbrt_render_randomwalk, double 0.6632598881195817, double 0.7134709508261747, i1 false)
  call void @check(ptr @case_lightpath_checker, ptr @scene_lightpath_checker, i32 5, i1 false, ptr @pbrt_render_lightpath, double 0.6037915721535683, double 0.5826943757322928, i1 false)
  call void @check(ptr @case_lightpath_force_checker, ptr @scene_lightpath_force_checker, i32 5, i1 true, ptr @pbrt_render_lightpath, double 0.6004031233282553, double 0.5821665204647515, i1 false)
  call void @check(ptr @case_sppm_checker, ptr @scene_sppm_checker, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.585162492055032, double 0.5846608641246954, i1 false)
  call void @check(ptr @case_sppm_force_checker, ptr @scene_sppm_force_checker, i32 9, i1 true, ptr @pbrt_render_sppm, double 0.588610707096652, double 0.593212615698576, i1 false)
  ; The black checker reference uses seed 5 for FP32 and 2 for FP64.
  %stride = getelementptr float, ptr null, i64 1
  %bytes = ptrtoint ptr %stride to i64
  %wide = icmp eq i64 %bytes, 8
  %scene = select i1 %wide, ptr @scene64_sppm_black_checker, ptr @scene_sppm_black_checker
  call void @check(ptr @case_sppm_black_checker, ptr %scene, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.5833946253793935, double 0.5928311805344291, i1 false)
  call void @check(ptr @case_simplepath_coatedconductor, ptr @scene_simplepath_coatedconductor, i32 2, i1 false, ptr @pbrt_render_simplepath, double 0.6804529656138685, double 0.6869564141250319, i1 false)
  call void @check(ptr @case_randomwalk_coateddiffuse, ptr @scene_randomwalk_coateddiffuse, i32 6, i1 false, ptr @pbrt_render_randomwalk, double 0.6089533756797513, double 0.6387130453759897, i1 true)
  call void @check(ptr @case_sppm_dielectric, ptr @scene_sppm_dielectric, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.6728701628744602, double 0.6730618164357212, i1 false)
  call void @check(ptr @case_sppm_subsurface, ptr @scene_sppm_subsurface, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.6733255083155301, double 0.6706871150268449, i1 false)
  call void @check(ptr @case_sppm_subsurface_explicit, ptr @scene_sppm_subsurface_explicit, i32 9, i1 false, ptr @pbrt_render_sppm, double 0.670365696772933, double 0.6710202066848675, i1 false)
  call void @check(ptr @case_path_coatedconductor, ptr @scene_path_coatedconductor, i32 0, i1 false, ptr @pbrt_render_path, double 0.6798134874552488, double 0.6872077327635553, i1 false)
  call void @check(ptr @case_volpath_coatedconductor, ptr @scene_volpath_coatedconductor, i32 1, i1 false, ptr @pbrt_render_volpath, double 0.6810926544583507, double 0.6875963622911109, i1 false)
  call void @check(ptr @case_lightpath_coateddiffuse, ptr @scene_lightpath_coateddiffuse, i32 5, i1 false, ptr @pbrt_render_lightpath, double 0.5726468821263148, double 0.554764842407571, i1 false)
  call void @check(ptr @case_bdpt_coateddiffuse, ptr @scene_bdpt_coateddiffuse, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.6368490559980273, double 0.6435106713324785, i1 false)
  call void @check(ptr @case_wavefront_medium_area, ptr @scene_wavefront_medium_area, i32 1, i1 false, ptr @pbrt_render_wavefront, double 0.0278717023449846, double 0.0413015198820277, i1 false)
  call void @check(ptr @case_wavefront_medium_interface, ptr @scene_wavefront_medium_interface, i32 1, i1 false, ptr @pbrt_render_wavefront, double 0.0032701484564718, double 0.0021476249320484, i1 false)
  call void @check(ptr @case_wavefront_medium_override, ptr @scene_wavefront_medium_override, i32 1, i1 false, ptr @pbrt_render_wavefront, double 0.0330302743885102, double 0.0284999509911156, i1 false)
  call void @check(ptr @case_wavefront_subsurface_rough, ptr @scene_wavefront_subsurface_rough, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.1830914197554294, double 0.1706936152412608, i1 false)
  call void @check(ptr @case_wavefront_subsurface_area, ptr @scene_wavefront_subsurface_area, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.0319433348001136, double 0.0318345068212188, i1 false)
  call void @check(ptr @case_wavefront_subsurface_interface, ptr @scene_wavefront_subsurface_interface, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.1862153711651141, double 0.1707494207269823, i1 false)
  call void @check(ptr @case_wavefront_subsurface_colored, ptr @scene_wavefront_subsurface_colored, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.3582216267241165, double 0.3480550983674928, i1 false)
  call void @check(ptr @case_wavefront_subsurface_unused, ptr @scene_wavefront_subsurface_unused, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.5909233503643652, double 0.5939118871465325, i1 false)
  call void @check(ptr @case_wavefront_subsurface_mix0, ptr @scene_wavefront_subsurface_mix0, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.5735566396162741, double 0.6057784026488662, i1 false)
  call void @check(ptr @case_wavefront_subsurface_mix1, ptr @scene_wavefront_subsurface_mix1, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.6518994729138083, double 0.6686043490966161, i1 false)
  call void @check(ptr @case_wavefront_marble, ptr @scene_wavefront_marble, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.6517379517770476, double 0.6779871975175209, i1 false)
  call void @check(ptr @case_wavefront_scaled_mfp, ptr @scene_wavefront_scaled_mfp, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.6488642665661044, double 0.6535240764626198, i1 false)
  call void @check(ptr @case_volpath_scaled_skin, ptr @scene_volpath_scaled_skin, i32 1, i1 false, ptr @pbrt_render_volpath, double 0.6187101299874485, double 0.6182268305112504, i1 false)
  call void @check(ptr @case_wavefront_fog_glass, ptr @scene_wavefront_fog_glass, i32 1, i1 false, ptr @pbrt_render_wavefront, double 0.0226047929967877, double 0.0275687643769642, i1 false)
  call void @check(ptr @case_wavefront_mirror, ptr @scene_wavefront_mirror, i32 0, i1 false, ptr @pbrt_render_wavefront, double 0.6798033105830351, double 0.6877371906820271, i1 false)
  call void @check(ptr @case_bdpt_rough_layer, ptr @scene_bdpt_rough_layer, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.6119503451304303, double 0.6319755954254005, i1 false)
  call void @check(ptr @case_bdpt_rough_conductor, ptr @scene_bdpt_rough_conductor, i32 7, i1 false, ptr @pbrt_render_bdpt, double 0.6405918956216838, double 0.6483621029183269, i1 false)
  %scatter = call i1 @bdpt_medium(ptr @fog, i1 true)
  %absorb = call i1 @bdpt_medium(ptr @absorber, i1 false)
  %valid = and i1 %scatter, %absorb
  %status = zext i1 %valid to i32
  call void @lml_test_record(ptr @case_bdpt_single_scatter, i32 %status)
  call void @lml_parallel_cleanup()
  ret void
}
