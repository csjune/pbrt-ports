; SPDX-License-Identifier: Apache-2.0
; Unit checks for the diagnostic integrator and its optional preview.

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
%struct.PbrtFunction = type { i32, double, double, double, double }

declare void @pbrt_function_setup(ptr, i32)
declare float @pbrt_function_eval(ptr, float, float)
declare i32 @pbrt_function_action(i32, i32, i1)
declare float @pbrt_function_mse(ptr, i64, i32)
declare i32 @pbrt_append_unit_decimal(ptr, double, i1)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare ptr @pbrt_scene_function_strings(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @lml_fs_remove(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare void @lml_test_record(ptr, i32)

@case_six_functions = private unnamed_addr constant [23 x i8] c"function/six_functions\00"
@case_schedule = private unnamed_addr constant [18 x i8] c"function/schedule\00"
@case_decimal = private unnamed_addr constant [17 x i8] c"function/decimal\00"
@case_options = private unnamed_addr constant [17 x i8] c"function/options\00"
@case_unknown = private unnamed_addr constant [17 x i8] c"function/unknown\00"
@case_sobol = private unnamed_addr constant [15 x i8] c"function/sobol\00"
@file = private unnamed_addr constant [37 x i8] c"build/test_tmp/function-options.pbrt\00"
@image = private unnamed_addr constant [12 x i8] c"preview.png\00"
@report = private unnamed_addr constant [10 x i8] c"scene.txt\00"
@rot = private unnamed_addr constant [20 x i8] c"rotatedcheckerboard\00"
@valid = private unnamed_addr constant [271 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22function\22 \22string function\22 \22unknown\22\0AIntegrator \22function\22 \22string function\22 \22rotatedcheckerboard\22 \22bool skipbad\22 false \22string filename\22 \22scene.txt\22 \22string imagefilename\22 \22preview.png\22\0AWorldBegin\0A\00"
@bad_name = private unnamed_addr constant [120 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0A  Integrator \22function\22 \22string function\22 \22oops\22\0AWorldBegin\0A\00"
@bad_sampler = private unnamed_addr constant [111 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0A  Integrator \22function\22\0ASampler \22sobol\22\0AWorldBegin\0A\00"
@tiny_s = private unnamed_addr constant [6 x i8] c"1e-45\00"
@tiny_d = private unnamed_addr constant [7 x i8] c"5e-324\00"
@third_s = private unnamed_addr constant [11 x i8] c"0.33333334\00"
@third_d = private unnamed_addr constant [19 x i8] c"0.3333333333333333\00"
@boundary = private unnamed_addr constant [9 x i8] c"0.000001\00"
@small = private unnamed_addr constant [5 x i8] c"1e-7\00"

@sums = private constant [4 x double] [double 3.0, double 2.0, double 1.0, double 2.0]

define internal void @six_functions() nounwind {
entry:
  %fn = alloca %struct.PbrtFunction, align 8
  call void @pbrt_function_setup(ptr %fn, i32 0)
  %f0 = call float @pbrt_function_eval(ptr %fn, float 0.5, float 0.0)
  %ok0 = fcmp oeq float %f0, 0.0
  call void @pbrt_function_setup(ptr %fn, i32 1)
  %f1 = call float @pbrt_function_eval(ptr %fn, float 0.25, float 0.75)
  %ok1 = fcmp oeq float %f1, 0.0
  call void @pbrt_function_setup(ptr %fn, i32 2)
  %f2 = call float @pbrt_function_eval(ptr %fn, float 0.5, float 0.5)
  %lo2 = fcmp ogt float %f2, 1.25
  %hi2 = fcmp olt float %f2, 1.28125
  %ok2 = and i1 %lo2, %hi2
  call void @pbrt_function_setup(ptr %fn, i32 3)
  %f3 = call float @pbrt_function_eval(ptr %fn, float 0.125, float 0.25)
  %ok3 = fcmp oeq float %f3, 2.0
  call void @pbrt_function_setup(ptr %fn, i32 4)
  %f4 = call float @pbrt_function_eval(ptr %fn, float 0.5, float 0.5)
  %lo4 = fcmp ogt float %f4, 1.9990234375
  %hi4 = fcmp olt float %f4, 2.0
  %ok4 = and i1 %lo4, %hi4
  call void @pbrt_function_setup(ptr %fn, i32 5)
  %f5 = call float @pbrt_function_eval(ptr %fn, float 0.5, float 0.5)
  %lo5 = fcmp ogt float %f5, 2.794921875
  %hi5 = fcmp olt float %f5, 2.7958984375
  %ok5 = and i1 %lo5, %hi5
  %all0 = and i1 %ok0, %ok1
  %all1 = and i1 %all0, %ok2
  %all2 = and i1 %all1, %ok3
  %all3 = and i1 %all2, %ok4
  %all4 = and i1 %all3, %ok5
  %status = zext i1 %all4 to i32
  call void @lml_test_record(ptr @case_six_functions, i32 %status)
  ret void
}

define internal void @schedule() nounwind {
entry:
  %act0 = call i32 @pbrt_function_action(i32 6, i32 2, i1 true)
  %ok0 = icmp eq i32 %act0, -1
  %act1 = call i32 @pbrt_function_action(i32 6, i32 9, i1 true)
  %ok1 = icmp eq i32 %act1, 1
  %act2 = call i32 @pbrt_function_action(i32 6, i32 6, i1 false)
  %ok2 = icmp eq i32 %act2, 1
  %act3 = call i32 @pbrt_function_action(i32 2, i32 6, i1 true)
  %ok3 = icmp eq i32 %act3, 1
  %act4 = call i32 @pbrt_function_action(i32 2, i32 12, i1 true)
  %ok4 = icmp eq i32 %act4, 0
  %act5 = call i32 @pbrt_function_action(i32 2, i32 36, i1 true)
  %ok5 = icmp eq i32 %act5, 1
  %act6 = call i32 @pbrt_function_action(i32 4, i32 6, i1 true)
  %ok6 = icmp eq i32 %act6, 0
  %act7 = call i32 @pbrt_function_action(i32 4, i32 8, i1 true)
  %ok7 = icmp eq i32 %act7, 1
  %act8 = call i32 @pbrt_function_action(i32 5, i32 9, i1 true)
  %ok8 = icmp eq i32 %act8, 1
  %act9 = call i32 @pbrt_function_action(i32 1, i32 6, i1 true)
  %ok9 = icmp eq i32 %act9, 1
  %all0 = and i1 %ok0, %ok1
  %all1 = and i1 %all0, %ok2
  %all2 = and i1 %all1, %ok3
  %all3 = and i1 %all2, %ok4
  %all4 = and i1 %all3, %ok5
  %all5 = and i1 %all4, %ok6
  %all6 = and i1 %all5, %ok7
  %all7 = and i1 %all6, %ok8
  %all8 = and i1 %all7, %ok9
  %status = zext i1 %all8 to i32
  call void @lml_test_record(ptr @case_schedule, i32 %status)
  ret void
}

define internal i1 @formatted(double %v, i1 %single, ptr %expected) nounwind {
entry:
  %out = alloca [32 x i8], align 1
  %n = call i32 @pbrt_append_unit_decimal(ptr %out, double %v, i1 %single)
  %end = getelementptr i8, ptr %out, i32 %n
  store i8 0, ptr %end, align 1
  %equal = call i32 @lml_str_eq(ptr %out, ptr %expected)
  %ok = icmp ne i32 %equal, 0
  ret i1 %ok
}

define internal void @decimal() nounwind {
entry:
  %mse = call float @pbrt_function_mse(ptr @sums, i64 4, i32 2)
  %ok = fcmp oeq float %mse, 0.125
  %third = fdiv double 1.0, 3.0
  %a = call i1 @formatted(double %third, i1 true, ptr @third_s)
  %b = call i1 @formatted(double %third, i1 false, ptr @third_d)
  %c = call i1 @formatted(double f0x36A0000000000000, i1 true, ptr @tiny_s)
  %d = call i1 @formatted(double f0x0000000000000001, i1 false, ptr @tiny_d)
  %e = call i1 @formatted(double f0x3EB0C6F7A0B5ED8D, i1 true, ptr @boundary)
  %f = call i1 @formatted(double f0x3E7AD7F29ABCAF48, i1 false, ptr @small)
  %all0 = and i1 %ok, %a
  %all1 = and i1 %all0, %b
  %all2 = and i1 %all1, %c
  %all3 = and i1 %all2, %d
  %all4 = and i1 %all3, %e
  %all5 = and i1 %all4, %f
  %status = zext i1 %all5 to i32
  call void @lml_test_record(ptr @case_decimal, i32 %status)
  ret void
}

@case_integrator = private unnamed_addr constant [31 x i8] c"integrators/unknown_integrator\00"
@unknown_cpu = private unnamed_addr constant [123 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22function\22\0A  Integrator \22unknown-method\22\0AWorldBegin\0A\00"
@replaced_path = private unnamed_addr constant [114 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22unsupported\22\0AIntegrator \22path\22\0AWorldBegin\0A\00"
@replaced_volpath = private unnamed_addr constant [117 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22unsupported\22\0AIntegrator \22volpath\22\0AWorldBegin\0A\00"
@unknown_wf = private unnamed_addr constant [123 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22unknown-method\22\0AOption \22wavefront\22 true\0AWorldBegin\0A\00"
@unknown_cli = private unnamed_addr constant [99 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22unknown-method\22\0AWorldBegin\0A\00"
@unknown_force_cpu = private unnamed_addr constant [149 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AIntegrator \22discarded\22\0A  Integrator \22unknown-method\22\0AOption \22wavefront\22 false\0AWorldBegin\0A\00"

; A scene Option may still change which backend consumes the Integrator.
define internal i1 @integrator_case(ptr %source, i32 %initial_wf, i32 %expected_wf, i32 %expected_kind) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %len = call i32 @lml_str_len(ptr %source)
  %size = zext i32 %len to i64
  %written = call i32 @pbrt_write_entire_file(ptr @file, ptr %source, i64 %size)
  %failed = icmp eq i32 %written, 0
  br i1 %failed, label %fail, label %parse
fail:
  ret i1 false
parse:
  call void @pbrt_scene_init(ptr %sc)
  %wf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  store i32 %initial_wf, ptr %wf_p, align 4
  %status = call i32 @pbrt_parse_scene_file(ptr @file, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @file)
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kind_p, align 4
  %wf = load i32, ptr %wf_p, align 4
  call void @pbrt_scene_free(ptr %sc)
  %backend = icmp eq i32 %wf, %expected_wf
  %match = icmp eq i32 %kind, %expected_kind
  %rejected = icmp eq i32 %status, 0
  %invalid = icmp slt i32 %expected_kind, 0
  %accepted = xor i1 %rejected, true
  %selected = and i1 %accepted, %match
  %outcome = select i1 %invalid, i1 %rejected, i1 %selected
  %ok = and i1 %backend, %outcome
  ret i1 %ok
}

define internal void @unknown_integrator() nounwind {
entry:
  %a = call i1 @integrator_case(ptr @unknown_cpu, i32 0, i32 0, i32 -1)
  %b = call i1 @integrator_case(ptr @replaced_path, i32 0, i32 0, i32 0)
  %c = call i1 @integrator_case(ptr @replaced_volpath, i32 0, i32 0, i32 1)
  %d = call i1 @integrator_case(ptr @unknown_wf, i32 0, i32 1, i32 0)
  %e = call i1 @integrator_case(ptr @unknown_cli, i32 1, i32 1, i32 0)
  %f = call i1 @integrator_case(ptr @unknown_force_cpu, i32 1, i32 0, i32 -1)
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ef = and i1 %e, %f
  %abcd = and i1 %ab, %cd
  %all = and i1 %abcd, %ef
  %result = zext i1 %all to i32
  call void @lml_test_record(ptr @case_integrator, i32 %result)
  ret void
}

define internal i1 @parse_case(ptr %source, i1 %expected) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %len = call i32 @lml_str_len(ptr %source)
  %size = zext i32 %len to i64
  %written = call i32 @pbrt_write_entire_file(ptr @file, ptr %source, i64 %size)
  %failed = icmp eq i32 %written, 0
  br i1 %failed, label %fail, label %parse
fail:
  ret i1 false
parse:
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr @file, ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @file)
  %ok = icmp ne i32 %status, 0
  %correct = icmp eq i1 %ok, %expected
  %test_fields = and i1 %ok, %expected
  br i1 %test_fields, label %fields, label %cleanup
fields:
  %kindp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %skipp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %idp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %kind = load i32, ptr %kindp, align 4
  %skip = load i32, ptr %skipp, align 4
  %id = load i32, ptr %idp, align 4
  %a = icmp eq i32 %kind, 10
  %b = icmp eq i32 %skip, 0
  %c = icmp eq i32 %id, 4
  %ab = and i1 %a, %b
  %abc = and i1 %ab, %c
  br i1 %abc, label %strings, label %cleanup
strings:
  %opts = call ptr @pbrt_scene_function_strings(ptr %sc)
  %outp = getelementptr ptr, ptr %opts, i64 1
  %imgp = getelementptr ptr, ptr %opts, i64 2
  %name = load ptr, ptr %opts, align 8
  %out = load ptr, ptr %outp, align 8
  %img = load ptr, ptr %imgp, align 8
  %d = call i32 @lml_str_eq(ptr %name, ptr @rot)
  %e = call i32 @lml_str_eq(ptr %out, ptr @report)
  %f = call i32 @lml_str_eq(ptr %img, ptr @image)
  %de = and i32 %d, %e
  %def = and i32 %de, %f
  %matches = icmp ne i32 %def, 0
  br label %cleanup
cleanup:
  %result = phi i1 [ %correct, %parse ], [ false, %fields ], [ %matches, %strings ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %result
}

; Compare every line with v4 for the same 4 by 4 film and seed. The sample
; sequence changes with precision, particularly for stratified sampling.
%struct.ExpectedRow = type { i32, double, double }

@preview = private unnamed_addr constant [36 x i8] c"build/test_tmp/function-preview.png\00"
@mse = private unnamed_addr constant [32 x i8] c"build/test_tmp/function-mse.txt\00"
@over = private unnamed_addr constant [37 x i8] c"build/test_tmp/function-override.txt\00"

@case_step = private unnamed_addr constant [21 x i8] c"function/report_step\00"
@step_scene = private unnamed_addr constant [295 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22unknown\22\0AIntegrator \22function\22 \22string filename\22 \22build/test_tmp/function-mse.txt\22 \22bool skipbad\22 false \22string imagefilename\22 \22build/test_tmp/function-preview.png\22\0AWorldBegin\0A\00"
@step_rows = private constant [4 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FF0000000000000, double f0x3FF0000000000000 },
  %struct.ExpectedRow { i32 2, double f0x3FE0000000000000, double f0x3FE0000000000000 },
  %struct.ExpectedRow { i32 3, double f0x3FD555555C7DDA4B, double f0x3FD5555555555554 },
  %struct.ExpectedRow { i32 4, double f0x3FD6000000000000, double f0x3FD6000000000000 }
]

@case_disk = private unnamed_addr constant [21 x i8] c"function/report_disk\00"
@disk_scene = private unnamed_addr constant [211 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22halton\22 \22integer pixelsamples\22 12 \22string randomization\22 \22owen\22\0AIntegrator \22function\22 \22string function\22 \22disk\22 \22bool skipbad\22 true\0AWorldBegin\0A\00"
@disk_rows = private constant [2 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FE30B949E322FA8, double f0x3FE30B94B5BD4F58 },
  %struct.ExpectedRow { i32 6, double f0x3FA3FD7058AD9626, double f0x3FA3FD706CB0BE64 }
]

@case_rotatedcheckerboard = private unnamed_addr constant [36 x i8] c"function/report_rotatedcheckerboard\00"
@rotatedcheckerboard_scene = private unnamed_addr constant [230 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22paddedsobol\22 \22integer pixelsamples\22 6 \22string randomization\22 \22owen\22\0AIntegrator \22function\22 \22string function\22 \22rotatedcheckerboard\22 \22bool skipbad\22 true\0AWorldBegin\0A\00"
@rotatedcheckerboard_rows = private constant [3 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FEFFE9800BD3F3B, double f0x3FEFFE980CA7AA93 },
  %struct.ExpectedRow { i32 2, double f0x3FE1FF04019759CE, double f0x3FE1FF0409F73A3C },
  %struct.ExpectedRow { i32 4, double f0x3FD4FEE8FEB1A14D, double f0x3FD4FEE90D355F2F }
]

@case_checkerboard = private unnamed_addr constant [29 x i8] c"function/report_checkerboard\00"
@checkerboard_scene = private unnamed_addr constant [190 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22pmj02bn\22 \22integer pixelsamples\22 5\0AIntegrator \22function\22 \22string function\22 \22checkerboard\22 \22bool skipbad\22 false\0AWorldBegin\0A\00"
@checkerboard_rows = private constant [5 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FF0000000000000, double f0x3FF0000000000000 },
  %struct.ExpectedRow { i32 2, double f0x3FE0000000000000, double f0x3FE0000000000000 },
  %struct.ExpectedRow { i32 3, double f0x3FDC71C72268E094, double f0x3FDC71C71C71C71B },
  %struct.ExpectedRow { i32 4, double f0x3FD6000000000000, double f0x3FD6000000000000 },
  %struct.ExpectedRow { i32 5, double f0x3FD5C28F5C28F5C3, double f0x3FD5C28F5C28F5C3 }
]

@case_diagonal = private unnamed_addr constant [25 x i8] c"function/report_diagonal\00"
@diagonal_scene = private unnamed_addr constant [205 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22stratified\22 \22integer xsamples\22 3 \22integer ysamples\22 3\0AIntegrator \22function\22 \22string function\22 \22diagonal\22 \22bool skipbad\22 true\0AWorldBegin\0A\00"
@diagonal_rows = private constant [3 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FF0000000000000, double f0x3FF0000000000000 },
  %struct.ExpectedRow { i32 4, double f0x3FC4000000000000, double f0x3FB4000000000000 },
  %struct.ExpectedRow { i32 9, double f0x3F9F9ADCDD07A4DC, double f0x3FA2F684BDA12F6C }
]

@case_gaussian = private unnamed_addr constant [25 x i8] c"function/report_gaussian\00"
@gaussian_scene = private unnamed_addr constant [190 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22function\22 \22string function\22 \22gaussian\22 \22bool skipbad\22 false\0AWorldBegin\0A\00"
@gaussian_rows = private constant [4 x %struct.ExpectedRow] [
  %struct.ExpectedRow { i32 1, double f0x3FD535D482F99A0A, double f0x3FD40FE634FDB26A },
  %struct.ExpectedRow { i32 2, double f0x3FC5D9BB9DA56CE1, double f0x3FC80BE18BD67B72 },
  %struct.ExpectedRow { i32 3, double f0x3FC117F81956BE28, double f0x3FBB48FD9912D239 },
  %struct.ExpectedRow { i32 4, double f0x3FB63EC11FB43F26, double f0x3FB7404E25D13BB4 }
]
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }

declare i32 @pbrt_render_function(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare ptr @pbrt_read_entire_file(ptr, ptr)
declare void @lml_free(ptr)
declare i32 @lml_fs_exists(ptr)
declare i32 @pbrt_image_read(ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare i32 @pbrt_parse_number_f64(ptr, i64, i1, ptr)
declare double @llvm.fabs.f64(double)

; All six fixtures use single digit sample counts. Check both the order
; and the number of rows, allowing for rounding the MSE to decimal.
define internal i1 @compare_rows(ptr %data, i64 %size, ptr %rows, i64 %count) nounwind {
entry:
  %value = alloca double, align 8
  %stride = getelementptr float, ptr null, i64 1
  %width = ptrtoint ptr %stride to i64
  %single = icmp eq i64 %width, 4
  %eps = select i1 %single, double f0x3E90000000000000, double f0x3D40000000000000
  br label %row
row:
  %i = phi i64 [ 0, %entry ], [ %next, %advance ]
  %pos = phi i64 [ 0, %entry ], [ %after, %advance ]
  %start = add i64 %pos, 2
  %fits = icmp ult i64 %start, %size
  br i1 %fits, label %prefix, label %bad
prefix:
  %line = getelementptr i8, ptr %data, i64 %pos
  %digit = load i8, ptr %line, align 1
  %sp = getelementptr i8, ptr %line, i64 1
  %space = load i8, ptr %sp, align 1
  %ref = getelementptr %struct.ExpectedRow, ptr %rows, i64 %i
  %spp = load i32, ptr %ref, align 4
  %wanted = add i32 %spp, 48
  %ascii = zext i8 %digit to i32
  %match = icmp eq i32 %wanted, %ascii
  %sep = icmp eq i8 %space, 32
  %header = and i1 %match, %sep
  br i1 %header, label %scan, label %bad
scan:
  %k = phi i64 [ %start, %prefix ], [ %after, %more ]
  %p = getelementptr i8, ptr %data, i64 %k
  %ch = load i8, ptr %p, align 1
  %eol = icmp eq i8 %ch, 10
  %after = add i64 %k, 1
  br i1 %eol, label %parse, label %more
more:
  %available = icmp ult i64 %after, %size
  br i1 %available, label %scan, label %bad
parse:
  %token = getelementptr i8, ptr %data, i64 %start
  %len = sub i64 %k, %start
  %rc = call i32 @pbrt_parse_number_f64(ptr %token, i64 %len, i1 false, ptr %value)
  %parsed = icmp ne i32 %rc, 0
  br i1 %parsed, label %compare, label %bad
compare:
  %a = getelementptr %struct.ExpectedRow, ptr %ref, i64 0, i32 1
  %b = getelementptr %struct.ExpectedRow, ptr %ref, i64 0, i32 2
  %want = select i1 %single, ptr %a, ptr %b
  %reference = load double, ptr %want, align 8
  %actual = load double, ptr %value, align 8
  %d = fsub double %actual, %reference
  %ad = call double @llvm.fabs.f64(double %d)
  %close = fcmp olt double %ad, %eps
  br i1 %close, label %advance, label %bad
advance:
  %next = add i64 %i, 1
  %last = icmp eq i64 %next, %count
  br i1 %last, label %end, label %row
end:
  %exact = icmp eq i64 %after, %size
  ret i1 %exact
bad:
  ret i1 false
}

define internal i1 @check_preview() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %rc = call i32 @pbrt_image_read(ptr @preview, ptr %img)
  %ok = icmp ne i32 %rc, 0
  br i1 %ok, label %verify, label %failed
verify:
  %w = load i32, ptr %img, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %left = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 0, i32 3)
  %right = call float @lml_img_get_channel(ptr %img, i32 3, i32 0, i32 0, i32 3)
  call void @lml_img_free(ptr %img)
  %width = icmp eq i32 %w, 4
  %height = icmp eq i32 %h, 4
  %dims = and i1 %width, %height
  %white = fcmp oeq float %left, 1.0
  %black = fcmp oeq float %right, 0.0
  %colors = and i1 %white, %black
  %valid = and i1 %dims, %colors
  ret i1 %valid
failed:
  ret i1 false
}

define internal void @check_report(ptr %name, ptr %source, ptr %rows, i64 %count, i1 %image) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %size = alloca i64, align 8
  call void @pbrt_scene_init(ptr %sc)
  call i32 @lml_fs_remove(ptr @mse)
  call i32 @lml_fs_remove(ptr @over)
  call i32 @lml_fs_remove(ptr @preview)
  %n = call i32 @lml_str_len(ptr %source)
  %bytes = zext i32 %n to i64
  %rc = call i32 @pbrt_write_entire_file(ptr @file, ptr %source, i64 %bytes)
  %written = icmp ne i32 %rc, 0
  br i1 %written, label %parse, label %cleanup
parse:
  %parsed = call i32 @pbrt_parse_scene_file(ptr @file, ptr %sc)
  %ok = icmp ne i32 %parsed, 0
  br i1 %ok, label %finalize, label %cleanup
finalize:
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %fin, 0
  br i1 %ready, label %render, label %cleanup
render:
  ; An explicit filename takes precedence over the command-line override.
  %target = select i1 %image, ptr @over, ptr @mse
  %result = call i32 @pbrt_render_function(ptr %sc, ptr %target)
  %done = icmp eq i32 %result, 1
  br i1 %done, label %read, label %cleanup
read:
  %data = call ptr @pbrt_read_entire_file(ptr @mse, ptr %size)
  %exists = icmp ne ptr %data, null
  br i1 %exists, label %check, label %cleanup
check:
  %len = load i64, ptr %size, align 8
  %match = call i1 @compare_rows(ptr %data, i64 %len, ptr %rows, i64 %count)
  call void @lml_free(ptr %data)
  br i1 %image, label %view, label %cleanup
view:
  %extra = call i32 @lml_fs_exists(ptr @over)
  %none = icmp eq i32 %extra, 0
  %seen = call i1 @check_preview()
  %both = and i1 %none, %seen
  %all = and i1 %both, %match
  br label %cleanup
cleanup:
  %pass = phi i1 [ false, %entry ], [ false, %parse ], [ false, %finalize ], [ false, %render ], [ false, %read ], [ %match, %check ], [ %all, %view ]
  call void @pbrt_scene_free(ptr %sc)
  call i32 @lml_fs_remove(ptr @file)
  call i32 @lml_fs_remove(ptr @mse)
  call i32 @lml_fs_remove(ptr @over)
  call i32 @lml_fs_remove(ptr @preview)
  %status = zext i1 %pass to i32
  call void @lml_test_record(ptr %name, i32 %status)
  ret void
}

define dso_local void @test_function_all() nounwind {
entry:
  call void @six_functions()
  call void @schedule()
  call void @decimal()
  call void @unknown_integrator()
  %config = call i1 @parse_case(ptr @valid, i1 true)
  %unknown = call i1 @parse_case(ptr @bad_name, i1 false)
  %sobol = call i1 @parse_case(ptr @bad_sampler, i1 false)
  %a = zext i1 %config to i32
  %b = zext i1 %unknown to i32
  %c = zext i1 %sobol to i32
  call void @lml_test_record(ptr @case_options, i32 %a)
  call void @lml_test_record(ptr @case_unknown, i32 %b)
  call void @lml_test_record(ptr @case_sobol, i32 %c)
  call void @check_report(ptr @case_step, ptr @step_scene, ptr @step_rows, i64 4, i1 true)
  call void @check_report(ptr @case_disk, ptr @disk_scene, ptr @disk_rows, i64 2, i1 false)
  call void @check_report(ptr @case_rotatedcheckerboard, ptr @rotatedcheckerboard_scene, ptr @rotatedcheckerboard_rows, i64 3, i1 false)
  call void @check_report(ptr @case_checkerboard, ptr @checkerboard_scene, ptr @checkerboard_rows, i64 5, i1 false)
  call void @check_report(ptr @case_diagonal, ptr @diagonal_scene, ptr @diagonal_rows, i64 3, i1 false)
  call void @check_report(ptr @case_gaussian, ptr @gaussian_scene, ptr @gaussian_rows, i64 4, i1 false)
  ret void
}
