; SPDX-License-Identifier: Apache-2.0
; Keep byte transfer functions in binary32 even for the FP64 renderer.
declare float @llvm.fma.f32(float, float, float)

define internal float @srgb_gain(float %x) nounwind memory(none) {
entry:
  %p0 = call float @llvm.fma.f32(float %x, float f0xBC84BA3B, float f0x3F4151CE)
  %p1 = call float @llvm.fma.f32(float %x, float %p0, float f0x40004374)
  %p2 = call float @llvm.fma.f32(float %x, float %p1, float f0x3F43A69E)
  %p3 = call float @llvm.fma.f32(float %x, float %p2, float f0x3D0D7870)
  %p4 = call float @llvm.fma.f32(float %x, float %p3, float f0xBADC94FF)
  %q0 = call float @llvm.fma.f32(float %x, float f0x3F800000, float f0x3FF2D1AD)
  %q1 = call float @llvm.fma.f32(float %x, float %q0, float f0x3F1BC8E0)
  %q2 = call float @llvm.fma.f32(float %x, float %q1, float f0x3D0E042E)
  %q3 = call float @llvm.fma.f32(float %x, float %q2, float f0xB8378411)
  %q4 = call float @llvm.fma.f32(float %x, float %q3, float f0x34E05A44)
  %gain = fdiv float %p4, %q4
  ret float %gain
}

; Renderer precision
declare float @llvm.sqrt.f32(float)

define dso_local float @pbrt_encode_srgb(float %v) nounwind memory(none) {
entry:
  %positive = fcmp ogt float %v, 0.0
  br i1 %positive, label %high, label %zero
zero:
  ret float 0.0
high:
  %at.white = fcmp oge float %v, 1.0
  br i1 %at.white, label %one, label %curve
one:
  ret float 1.0
curve:
  %linear = fcmp ole float %v, f0x3B4D2E1C
  br i1 %linear, label %toe, label %poly
toe:
  %lo = fmul float %v, f0x414EB852
  ret float %lo
poly:
  %root = call float @llvm.sqrt.f32(float %v)
  %gain = call float @srgb_gain(float %root)
  %encoded = fmul float %gain, %v
  ret float %encoded
}
