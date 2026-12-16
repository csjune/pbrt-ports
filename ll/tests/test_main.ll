; tests/test_main.ll -- Master unit test runner for `lml test`.

declare void @lml_test_reset()
declare i32 @lml_test_finish()
declare void @test_runtime_all()
declare void @test_math_all()
declare void @test_io_all()
declare void @test_io_ext_all()
declare void @test_core_all()
declare void @test_phase5_all()
declare void @test_phase6_all()
declare void @test_phase7_all()
declare void @test_parity_fixes_all()

define dso_local i32 @pbrt_entry() nounwind {
entry:
  call void @lml_test_reset()
  call void @test_runtime_all()
  call void @test_math_all()
  call void @test_io_all()
  call void @test_io_ext_all()
  call void @test_core_all()
  call void @test_phase5_all()
  call void @test_phase6_all()
  call void @test_phase7_all()
  call void @test_parity_fixes_all()
  %rc = call i32 @lml_test_finish()
  ret i32 %rc
}
