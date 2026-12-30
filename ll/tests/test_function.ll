; SPDX-License-Identifier: Apache-2.0
; Unit checks for the diagnostic integrator. No image rendering is needed.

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

define dso_local void @test_function_all() nounwind {
entry:
  call void @six_functions()
  call void @schedule()
  call void @decimal()
  %config = call i1 @parse_case(ptr @valid, i1 true)
  %unknown = call i1 @parse_case(ptr @bad_name, i1 false)
  %sobol = call i1 @parse_case(ptr @bad_sampler, i1 false)
  %a = zext i1 %config to i32
  %b = zext i1 %unknown to i32
  %c = zext i1 %sobol to i32
  call void @lml_test_record(ptr @case_options, i32 %a)
  call void @lml_test_record(ptr @case_unknown, i32 %b)
  call void @lml_test_record(ptr @case_sobol, i32 %c)
  ret void
}
