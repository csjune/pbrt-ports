; tests/test_main.ll -- Master unit test runner for `lml test`.

declare void @lml_test_reset()
declare i32 @lml_test_finish()
declare i32 @lml_fs_mkdir_p(ptr, i32)
declare void @test_runtime_all()
declare void @test_math_all()
declare void @test_number()
declare void @test_texture()
declare void @test_function_all()
declare void @test_io_all()
declare void @test_io_ext_all()
declare void @test_core_all()
declare void @test_intersection()
declare void @test_phase5_all()
declare void @test_phase6_all()
declare void @test_phase7_all()
declare void @test_transport()
declare void @test_conformance()
declare void @test_parity_fixes_all()

@s_test_tmp_dir = private unnamed_addr constant [15 x i8] c"build/test_tmp\00", align 1

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %mk = call i32 @lml_fs_mkdir_p(ptr @s_test_tmp_dir, i32 493)
  call void @lml_test_reset()
  call void @test_runtime_all()
  call void @test_math_all()
  call void @test_number()
  call void @test_texture()
  call void @test_function_all()
  call void @test_io_all()
  call void @test_io_ext_all()
  call void @test_core_all()
  call void @test_intersection()
  call void @test_phase5_all()
  call void @test_phase6_all()
  call void @test_phase7_all()
  call void @test_transport()
  call void @test_conformance()
  call void @test_parity_fixes_all()
  %rc = call i32 @lml_test_finish()
  ret i32 %rc
}
