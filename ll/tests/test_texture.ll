; SPDX-License-Identifier: Apache-2.0
declare float @pbrt_encode_srgb(float) nounwind memory(none)
declare void @lml_test_record(ptr, i32)

@srgb_label = private unnamed_addr constant [18 x i8] c"texture/srgb_gain\00"

define dso_local void @test_texture() nounwind {
entry:
  %quarter = call float @pbrt_encode_srgb(float 0.25)
  %scaled = fmul float %quarter, 255.0
  %rounded = fadd float %scaled, 0.5
  %byte = fptoui float %rounded to i32
  %ok = icmp eq i32 %byte, 137
  %result = zext i1 %ok to i32
  call void @lml_test_record(ptr @srgb_label, i32 %result)
  ret void
}
