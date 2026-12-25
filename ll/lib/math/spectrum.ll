; lib/math/spectrum.ll -- SIMD <4 x float> SampledSpectrum, SampledWavelengths,
; Blackbody, PiecewiseLinear/DenselySampled spectra, RGBSigmoidPolynomial,
; SIMD RGBToSpectrumTable trilinear lookup, ColorEncoding, and RGBColorSpace.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.RGBSigmoidPoly = type { float, float, float }
; 0:r, 1:g, 2:b, 3:w, 4:XYZFromRGB, 5:RGBFromXYZ, 6:illuminant_471_ptr, 7:rgb2spec_bin_ptr
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}

declare float @llvm.sqrt.f32(float)
declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare <4 x float> @llvm.floor.v4f32(<4 x float>)
declare <3 x float> @llvm.fma.v3f32(<3 x float>, <3 x float>, <3 x float>)
declare <4 x float> @llvm.fma.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @lml_powf(float, float) memory(none)
declare double @llvm.fma.f64(double, double, double)
declare float @llvm.copysign.f32(float, float)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_lerpf(float, float, float) memory(none)
declare i32 @pbrt_find_interval_f32(ptr readonly captures(none), i32, float) memory(read)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare i32 @pbrt_mat3_invert(ptr readonly captures(none), ptr captures(none))
declare void @pbrt_mat3_mul(ptr readonly captures(none), ptr readonly captures(none), ptr captures(none))
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare ptr @pbrt_find_named_spectrum(ptr readonly captures(none), ptr captures(none), ptr captures(none))
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr captures(address_is_null), ptr captures(address_is_null)) nounwind memory(read)

@g_spec_CIE_X = external constant [471 x float]
@g_spec_CIE_Y = external constant [471 x float]
@g_spec_CIE_Z = external constant [471 x float]

@g_cs_srgb = internal global %struct.RGBColorSpace zeroinitializer, align 8
@g_cs_dcip3 = internal global %struct.RGBColorSpace zeroinitializer, align 8
@g_cs_rec2020 = internal global %struct.RGBColorSpace zeroinitializer, align 8
@g_cs_aces = internal global %struct.RGBColorSpace zeroinitializer, align 8

@s_d65 = private unnamed_addr constant [13 x i8] c"stdillum-D65\00", align 1
@s_d60 = private unnamed_addr constant [14 x i8] c"illum-acesD60\00", align 1
@s_cs_srgb = private unnamed_addr constant [5 x i8] c"srgb\00", align 1
@s_cs_dcip3 = private unnamed_addr constant [7 x i8] c"dci-p3\00", align 1
@s_cs_rec2020 = private unnamed_addr constant [8 x i8] c"rec2020\00", align 1
@s_cs_aces = private unnamed_addr constant [11 x i8] c"aces2065-1\00", align 1
@g_srgb_rgb_from_xyz_fb = private unnamed_addr constant [9 x float] [
  float 0x4009EC7340000000, float 0xBFF8981E80000000, float 0xBFDFE7F040000000,
  float 0xBFEF043A20000000, float 0x3FFE0423E0000000, float 0x3FA546D400000000,
  float 0x3FAC7D4AA0000000, float 0xBFCA1D8540000000, float 0x3FF0EA6500000000
], align 4

; Aligned interleaved CIE 1931 XYZ table (<X, Y, Z, 0.0>, entry 471 = zero sentinel for branchless OOB clamp)
@g_spec_CIE_XYZ = private unnamed_addr constant [472 x <4 x float>] [
  <4 x float> <float 0x3F2106B880000000, float 0x3ED06DD8C0000000, float 0x3F43DC55E0000000, float 0.0>,
  <4 x float> <float 0x3F231DD040000000, float 0x3ED26D9260000000, float 0x3F464FA100000000, float 0.0>,
  <4 x float> <float 0x3F25784960000000, float 0x3ED4AD1F40000000, float 0x3F491281A0000000, float 0.0>,
  <4 x float> <float 0x3F281E23C0000000, float 0x3ED7341600000000, float 0x3F4C2E4EA0000000, float 0.0>,
  <4 x float> <float 0x3F2B175F40000000, float 0x3EDA0A0D60000000, float 0x3F4FAC5E40000000, float 0.0>,
  <4 x float> <float 0x3F2E6BFBE0000000, float 0x3EDD369CA0000000, float 0x3F51CB03A0000000, float 0.0>,
  <4 x float> <float 0x3F31164A40000000, float 0x3EE062B0A0000000, float 0x3F53FF8240000000, float 0.0>,
  <4 x float> <float 0x3F3334FB80000000, float 0x3EE262ED80000000, float 0x3F567DA480000000, float 0.0>,
  <4 x float> <float 0x3F359636C0000000, float 0x3EE4A2B9E0000000, float 0x3F594A3D60000000, float 0.0>,
  <4 x float> <float 0x3F383E2080000000, float 0x3EE728CA00000000, float 0x3F5C6A1F60000000, float 0.0>,
  <4 x float> <float 0x3F3B30DDE0000000, float 0x3EE9FBD4A0000000, float 0x3F5FE21DA0000000, float 0.0>,
  <4 x float> <float 0x3F3E6B4A60000000, float 0x3EED1F35A0000000, float 0x3F61D72120000000, float 0.0>,
  <4 x float> <float 0x3F41019200000000, float 0x3EF0502020000000, float 0x3F63F44300000000, float 0.0>,
  <4 x float> <float 0x3F4310F200000000, float 0x3EF24A4F20000000, float 0x3F66615220000000, float 0.0>,
  <4 x float> <float 0x3F457881C0000000, float 0x3EF488F900000000, float 0x3F69372B00000000, float 0.0>,
  <4 x float> <float 0x3F484CFDE0000000, float 0x3EF716F2E0000000, float 0x3F6C8EAC00000000, float 0.0>,
  <4 x float> <float 0x3F4BB09F40000000, float 0x3EFA0BD7C0000000, float 0x3F704853E0000000, float 0.0>,
  <4 x float> <float 0x3F4F9B0980000000, float 0x3EFD6744C0000000, float 0x3F72997540000000, float 0.0>,
  <4 x float> <float 0x3F51F08C80000000, float 0x3F00880640000000, float 0x3F7520E400000000, float 0.0>,
  <4 x float> <float 0x3F542BD580000000, float 0x3F02768160000000, float 0x3F77C4CA00000000, float 0.0>,
  <4 x float> <float 0x3F5669CEE0000000, float 0x3F04727DC0000000, float 0x3F7A6B5100000000, float 0.0>,
  <4 x float> <float 0x3F589C0DE0000000, float 0x3F06740FE0000000, float 0x3F7D034A60000000, float 0.0>,
  <4 x float> <float 0x3F5AE86C40000000, float 0x3F0898C560000000, float 0x3F7FB9BBA0000000, float 0.0>,
  <4 x float> <float 0x3F5D87BCE0000000, float 0x3F0B0C3D20000000, float 0x3F81690D40000000, float 0.0>,
  <4 x float> <float 0x3F605967E0000000, float 0x3F0DFA1620000000, float 0x3F8347EEC0000000, float 0.0>,
  <4 x float> <float 0x3F62513B60000000, float 0x3F10C6F7A0000000, float 0x3F859B3BC0000000, float 0.0>,
  <4 x float> <float 0x3F64C51680000000, float 0x3F12F6F020000000, float 0x3F88818680000000, float 0.0>,
  <4 x float> <float 0x3F67B23A60000000, float 0x3F158D2B80000000, float 0x3F8BF79BE0000000, float 0.0>,
  <4 x float> <float 0x3F6B0A5720000000, float 0x3F18833A00000000, float 0x3F8FECA0A0000000, float 0.0>,
  <4 x float> <float 0x3F6EBF1B40000000, float 0x3F1BD2AC60000000, float 0x3F9227DA40000000, float 0.0>,
  <4 x float> <float 0x3F71611BA0000000, float 0x3F1F751040000000, float 0x3F9487FD60000000, float 0.0>,
  <4 x float> <float 0x3F7381BA20000000, float 0x3F21B14FC0000000, float 0x3F970D37C0000000, float 0.0>,
  <4 x float> <float 0x3F75D4F5E0000000, float 0x3F23DB3A60000000, float 0x3F99CEC8A0000000, float 0.0>,
  <4 x float> <float 0x3F787D2240000000, float 0x3F264F3BA0000000, float 0x3F9CF55BE0000000, float 0.0>,
  <4 x float> <float 0x3F7B9C92E0000000, float 0x3F292446E0000000, float 0x3FA054CF00000000, float 0.0>,
  <4 x float> <float 0x3F7F559B40000000, float 0x3F2C714FC0000000, float 0x3FA28A1E00000000, float 0.0>,
  <4 x float> <float 0x3F81EC3D60000000, float 0x3F302E6840000000, float 0x3FA53752E0000000, float 0.0>,
  <4 x float> <float 0x3F848A0580000000, float 0x3F326E6CA0000000, float 0x3FA8526860000000, float 0.0>,
  <4 x float> <float 0x3F876442A0000000, float 0x3F34DFE100000000, float 0x3FABB599E0000000, float 0.0>,
  <4 x float> <float 0x3F8A5B1140000000, float 0x3F3769F0C0000000, float 0x3FAF3B2240000000, float 0.0>,
  <4 x float> <float 0x3F8D4E8FC0000000, float 0x3F39F3C700000000, float 0x3FB15E9E40000000, float 0.0>,
  <4 x float> <float 0x3F9014D280000000, float 0x3F3C6C8680000000, float 0x3FB3118920000000, float 0.0>,
  <4 x float> <float 0x3F918F1940000000, float 0x3F3F0006A0000000, float 0x3FB4D41C80000000, float 0.0>,
  <4 x float> <float 0x3F933B6260000000, float 0x3F40F84240000000, float 0x3FB6D2C5E0000000, float 0.0>,
  <4 x float> <float 0x3F953EF760000000, float 0x3F42C01E40000000, float 0x3FB939F2E0000000, float 0.0>,
  <4 x float> <float 0x3F97BF1E80000000, float 0x3F44F8B580000000, float 0x3FBC361140000000, float 0.0>,
  <4 x float> <float 0x3F9AD61A20000000, float 0x3F47BE0CC0000000, float 0x3FBFE6A840000000, float 0.0>,
  <4 x float> <float 0x3F9E7F4C60000000, float 0x3F4B0CCBC0000000, float 0x3FC2234800000000, float 0.0>,
  <4 x float> <float 0x3FA158D700000000, float 0x3F4ED705C0000000, float 0x3FC4A597E0000000, float 0.0>,
  <4 x float> <float 0x3FA3B21C00000000, float 0x3F518766E0000000, float 0x3FC774F580000000, float 0.0>,
  <4 x float> <float 0x3FA646F160000000, float 0x3F53D31BA0000000, float 0x3FCA8C1540000000, float 0.0>,
  <4 x float> <float 0x3FA915F380000000, float 0x3F56510620000000, float 0x3FCDE99F60000000, float 0.0>,
  <4 x float> <float 0x3FAC2BEC20000000, float 0x3F59147080000000, float 0x3FD0CEA000000000, float 0.0>,
  <4 x float> <float 0x3FAF999B40000000, float 0x3F5C2FBF20000000, float 0x3FD2DD9640000000, float 0.0>,
  <4 x float> <float 0x3FB1B7E0A0000000, float 0x3F5FB55540000000, float 0x3FD52BCD80000000, float 0.0>,
  <4 x float> <float 0x3FB3DF8F40000000, float 0x3F61DBCAA0000000, float 0x3FD7C36120000000, float 0.0>,
  <4 x float> <float 0x3FB642E300000000, float 0x3F641C16C0000000, float 0x3FDAA32B80000000, float 0.0>,
  <4 x float> <float 0x3FB8E092E0000000, float 0x3F66A48740000000, float 0x3FDDCA2A60000000, float 0.0>,
  <4 x float> <float 0x3FBBC083E0000000, float 0x3F698A8020000000, float 0x3FE0A15700000000, float 0.0>,
  <4 x float> <float 0x3FBEEA9960000000, float 0x3F6CE365A0000000, float 0x3FE28B8320000000, float 0.0>,
  <4 x float> <float 0x3FC1335D20000000, float 0x3F70624DE0000000, float 0x3FE4A8C160000000, float 0.0>,
  <4 x float> <float 0x3FC31E2B60000000, float 0x3F729F1400000000, float 0x3FE6FDD1C0000000, float 0.0>,
  <4 x float> <float 0x3FC52BAFC0000000, float 0x3F7521F060000000, float 0x3FE97EACE0000000, float 0.0>,
  <4 x float> <float 0x3FC74B38E0000000, float 0x3F77E07160000000, float 0x3FEC175040000000, float 0.0>,
  <4 x float> <float 0x3FC96C15E0000000, float 0x3F7AD02580000000, float 0x3FEEB3B960000000, float 0.0>,
  <4 x float> <float 0x3FCB7D9560000000, float 0x3F7DE69AE0000000, float 0x3FF09FF300000000, float 0.0>,
  <4 x float> <float 0x3FCD76C2E0000000, float 0x3F808FA8A0000000, float 0x3FF1D88B60000000, float 0.0>,
  <4 x float> <float 0x3FCF5837C0000000, float 0x3F823EBC20000000, float 0x3FF3041580000000, float 0.0>,
  <4 x float> <float 0x3FD08FCEA0000000, float 0x3F840113E0000000, float 0x3FF42145E0000000, float 0.0>,
  <4 x float> <float 0x3FD1654D00000000, float 0x3F85D73BA0000000, float 0x3FF52ED0C0000000, float 0.0>,
  <4 x float> <float 0x3FD22B6AE0000000, float 0x3F87C1BDA0000000, float 0x3FF62B6AE0000000, float 0.0>,
  <4 x float> <float 0x3FD2E05C00000000, float 0x3F89BFF640000000, float 0x3FF71508A0000000, float 0.0>,
  <4 x float> <float 0x3FD3836CA0000000, float 0x3F8BD141E0000000, float 0x3FF7EAB720000000, float 0.0>,
  <4 x float> <float 0x3FD4151760000000, float 0x3F8DF62A60000000, float 0x3FF8ACCFC0000000, float 0.0>,
  <4 x float> <float 0x3FD495D6A0000000, float 0x3F90179DE0000000, float 0x3FF95BABE0000000, float 0.0>,
  <4 x float> <float 0x3FD50624E0000000, float 0x3F913E8140000000, float 0x3FF9F7A4E0000000, float 0.0>,
  <4 x float> <float 0x3FD5660300000000, float 0x3F92708580000000, float 0x3FFA80A260000000, float 0.0>,
  <4 x float> <float 0x3FD5B59E40000000, float 0x3F93ACF5E0000000, float 0x3FFAF6F8E0000000, float 0.0>,
  <4 x float> <float 0x3FD5F5B300000000, float 0x3F94F1DF60000000, float 0x3FFB5BA560000000, float 0.0>,
  <4 x float> <float 0x3FD626FCC0000000, float 0x3F963D4E60000000, float 0x3FFBAFA520000000, float 0.0>,
  <4 x float> <float 0x3FD64A3840000000, float 0x3F978D4FE0000000, float 0x3FFBF3F520000000, float 0.0>,
  <4 x float> <float 0x3FD65FD840000000, float 0x3F98E0AFA0000000, float 0x3FFC292480000000, float 0.0>,
  <4 x float> <float 0x3FD668D0A0000000, float 0x3F9A399220000000, float 0x3FFC506080000000, float 0.0>,
  <4 x float> <float 0x3FD6669CE0000000, float 0x3F9B9B0700000000, float 0x3FFC6B9380000000, float 0.0>,
  <4 x float> <float 0x3FD65AB7E0000000, float 0x3F9D081C20000000, float 0x3FFC7CA7C0000000, float 0.0>,
  <4 x float> <float 0x3FD6469D80000000, float 0x3F9E83E420000000, float 0x3FFC8587A0000000, float 0.0>,
  <4 x float> <float 0x3FD62AFAE0000000, float 0x3FA007F920000000, float 0x3FFC8709A0000000, float 0.0>,
  <4 x float> <float 0x3FD6086520000000, float 0x3FA0D62140000000, float 0x3FFC81D7A0000000, float 0.0>,
  <4 x float> <float 0x3FD5E03200000000, float 0x3FA1ACC0A0000000, float 0x3FFC779880000000, float 0.0>,
  <4 x float> <float 0x3FD5B3B7C0000000, float 0x3FA28C2D20000000, float 0x3FFC69F3A0000000, float 0.0>,
  <4 x float> <float 0x3FD5844D00000000, float 0x3FA374BC60000000, float 0x3FFC5A9000000000, float 0.0>,
  <4 x float> <float 0x3FD5531C80000000, float 0x3FA466C860000000, float 0x3FFC4AC9E0000000, float 0.0>,
  <4 x float> <float 0x3FD51F64C0000000, float 0x3FA5629D80000000, float 0x3FFC398100000000, float 0.0>,
  <4 x float> <float 0x3FD4E79960000000, float 0x3FA6687F40000000, float 0x3FFC24A240000000, float 0.0>,
  <4 x float> <float 0x3FD4AA2D60000000, float 0x3FA778B0C0000000, float 0x3FFC0A1A20000000, float 0.0>,
  <4 x float> <float 0x3FD46594A0000000, float 0x3FA89374C0000000, float 0x3FFBE7D560000000, float 0.0>,
  <4 x float> <float 0x3FD418FCC0000000, float 0x3FA9B98A20000000, float 0x3FFBBCA8E0000000, float 0.0>,
  <4 x float> <float 0x3FD3C4C160000000, float 0x3FAAEADA80000000, float 0x3FFB88A280000000, float 0.0>,
  <4 x float> <float 0x3FD3691C20000000, float 0x3FAC266980000000, float 0x3FFB4B8480000000, float 0.0>,
  <4 x float> <float 0x3FD3064600000000, float 0x3FAD6B3AC0000000, float 0x3FFB051140000000, float 0.0>,
  <4 x float> <float 0x3FD29C77A0000000, float 0x3FAEB851E0000000, float 0x3FFAB50B00000000, float 0.0>,
  <4 x float> <float 0x3FD22C90E0000000, float 0x3FB006AEC0000000, float 0x3FFA5C4700000000, float 0.0>,
  <4 x float> <float 0x3FD1B5CDA0000000, float 0x3FB0B60700000000, float 0x3FF9F97FA0000000, float 0.0>,
  <4 x float> <float 0x3FD135F300000000, float 0x3FB16B34A0000000, float 0x3FF9894EA0000000, float 0.0>,
  <4 x float> <float 0x3FD0AAC400000000, float 0x3FB2273AA0000000, float 0x3FF9084E80000000, float 0.0>,
  <4 x float> <float 0x3FD01205C0000000, float 0x3FB2EB1C40000000, float 0x3FF8731900000000, float 0.0>,
  <4 x float> <float 0x3FCED41740000000, float 0x3FB3B75220000000, float 0x3FF7C71CC0000000, float 0.0>,
  <4 x float> <float 0x3FCD6BC3A0000000, float 0x3FB48C56C0000000, float 0x3FF70847C0000000, float 0.0>,
  <4 x float> <float 0x3FCBF4C460000000, float 0x3FB56B3000000000, float 0x3FF63CF2C0000000, float 0.0>,
  <4 x float> <float 0x3FCA78CCA0000000, float 0x3FB654E380000000, float 0x3FF56B76A0000000, float 0.0>,
  <4 x float> <float 0x3FC9018E80000000, float 0x3FB74A7720000000, float 0x3FF49A2C60000000, float 0.0>,
  <4 x float> <float 0x3FC7944FA0000000, float 0x3FB84C8440000000, float 0x3FF3CC7B60000000, float 0.0>,
  <4 x float> <float 0x3FC62F96C0000000, float 0x3FB95B1180000000, float 0x3FF3015400000000, float 0.0>,
  <4 x float> <float 0x3FC4D2F6C0000000, float 0x3FBA764940000000, float 0x3FF2385D80000000, float 0.0>,
  <4 x float> <float 0x3FC37E04E0000000, float 0x3FBB9E5340000000, float 0x3FF1713F00000000, float 0.0>,
  <4 x float> <float 0x3FC2305540000000, float 0x3FBCD35A80000000, float 0x3FF0AB9F60000000, float 0.0>,
  <4 x float> <float 0x3FC0EB3A80000000, float 0x3FBE1693C0000000, float 0x3FEFD07780000000, float 0.0>,
  <4 x float> <float 0x3FBF60B8A0000000, float 0x3FBF6796E0000000, float 0x3FEE50AB40000000, float 0.0>,
  <4 x float> <float 0x3FBCFF9A80000000, float 0x3FC0621160000000, float 0x3FECD8B420000000, float 0.0>,
  <4 x float> <float 0x3FBAB34460000000, float 0x3FC114FB40000000, float 0x3FEB696CE0000000, float 0.0>,
  <4 x float> <float 0x3FB87BDD00000000, float 0x3FC1CB6840000000, float 0x3FEA03AFE0000000, float 0.0>,
  <4 x float> <float 0x3FB6594360000000, float 0x3FC284C1A0000000, float 0x3FE8A813E0000000, float 0.0>,
  <4 x float> <float 0x3FB44D8820000000, float 0x3FC3429400000000, float 0x3FE7579CA0000000, float 0.0>,
  <4 x float> <float 0x3FB25C1860000000, float 0x3FC406F180000000, float 0x3FE613C5A0000000, float 0.0>,
  <4 x float> <float 0x3FB0886140000000, float 0x3FC4D3EF00000000, float 0x3FE4DE0B20000000, float 0.0>,
  <4 x float> <float 0x3FADAB9FA0000000, float 0x3FC5AB9F60000000, float 0x3FE3B7E900000000, float 0.0>,
  <4 x float> <float 0x3FAA8DABA0000000, float 0x3FC68F2240000000, float 0x3FE2A26FA0000000, float 0.0>,
  <4 x float> <float 0x3FA7B23620000000, float 0x3FC77ED500000000, float 0x3FE19D0260000000, float 0.0>,
  <4 x float> <float 0x3FA511BA60000000, float 0x3FC87BA660000000, float 0x3FE0A69B00000000, float 0.0>,
  <4 x float> <float 0x3FA2A4B3E0000000, float 0x3FC9868760000000, float 0x3FDF7C6460000000, float 0.0>,
  <4 x float> <float 0x3FA0639D60000000, float 0x3FCAA06640000000, float 0x3FDDC58260000000, float 0.0>,
  <4 x float> <float 0x3F9C9653A0000000, float 0x3FCBCA95C0000000, float 0x3FDC27B980000000, float 0.0>,
  <4 x float> <float 0x3F98B94F40000000, float 0x3FCD05A2E0000000, float 0x3FDAA2C080000000, float 0.0>,
  <4 x float> <float 0x3F952EF920000000, float 0x3FCE515560000000, float 0x3FD9355DA0000000, float 0.0>,
  <4 x float> <float 0x3F91F61C60000000, float 0x3FCFAD76C0000000, float 0x3FD7DE5880000000, float 0.0>,
  <4 x float> <float 0x3F8E1B08A0000000, float 0x3FD08CE700000000, float 0x3FD69C77A0000000, float 0.0>,
  <4 x float> <float 0x3F88E847E0000000, float 0x3FD14AB5A0000000, float 0x3FD56E4F60000000, float 0.0>,
  <4 x float> <float 0x3F8450EA80000000, float 0x3FD2111A60000000, float 0x3FD452C600000000, float 0.0>,
  <4 x float> <float 0x3F805120E0000000, float 0x3FD2E21B80000000, float 0x3FD3491D20000000, float 0.0>,
  <4 x float> <float 0x3F79CA3280000000, float 0x3FD3BFBE00000000, float 0x3FD2509620000000, float 0.0>,
  <4 x float> <float 0x3F741205C0000000, float 0x3FD4AC0840000000, float 0x3FD16872C0000000, float 0.0>,
  <4 x float> <float 0x3F6EF14E60000000, float 0x3FD5A86140000000, float 0x3FD09075A0000000, float 0.0>,
  <4 x float> <float 0x3F6820C8A0000000, float 0x3FD6B32C20000000, float 0x3FCF8CC800000000, float 0.0>,
  <4 x float> <float 0x3F63DD5780000000, float 0x3FD7C9E8E0000000, float 0x3FCE0D00A0000000, float 0.0>,
  <4 x float> <float 0x3F6251D8A0000000, float 0x3FD8EA1620000000, float 0x3FCC9A1E20000000, float 0.0>,
  <4 x float> <float 0x3F63A92A40000000, float 0x3FDA113400000000, float 0x3FCB2CA580000000, float 0.0>,
  <4 x float> <float 0x3F67F742A0000000, float 0x3FDB3D8540000000, float 0x3FC9BFE980000000, float 0.0>,
  <4 x float> <float 0x3F6F6DD980000000, float 0x3FDC6F9180000000, float 0x3FC855D6C0000000, float 0.0>,
  <4 x float> <float 0x3F75323680000000, float 0x3FDDA84100000000, float 0x3FC6F0DBA0000000, float 0.0>,
  <4 x float> <float 0x3F7C993DE0000000, float 0x3FDEE87B20000000, float 0x3FC5936680000000, float 0.0>,
  <4 x float> <float 0x3F830BE0E0000000, float 0x3FE0189380000000, float 0x3FC43FE5C0000000, float 0.0>,
  <4 x float> <float 0x3F88E1D500000000, float 0x3FE0C11460000000, float 0x3FC2F63220000000, float 0.0>,
  <4 x float> <float 0x3F8FD14680000000, float 0x3FE16CA460000000, float 0x3FC1B64C60000000, float 0.0>,
  <4 x float> <float 0x3F93F1EA40000000, float 0x3FE21A21E0000000, float 0x3FC082E1C0000000, float 0.0>,
  <4 x float> <float 0x3F98918F80000000, float 0x3FE2C86B80000000, float 0x3FBEBD3DE0000000, float 0.0>,
  <4 x float> <float 0x3F9DCC6400000000, float 0x3FE3765FE0000000, float 0x3FBC985F00000000, float 0.0>,
  <4 x float> <float 0x3FA1D34080000000, float 0x3FE4239960000000, float 0x3FBA998140000000, float 0.0>,
  <4 x float> <float 0x3FA50DB3A0000000, float 0x3FE4CF5040000000, float 0x3FB8BF3340000000, float 0.0>,
  <4 x float> <float 0x3FA8917EC0000000, float 0x3FE577CF40000000, float 0x3FB7091B80000000, float 0.0>,
  <4 x float> <float 0x3FAC5A95C0000000, float 0x3FE61B6180000000, float 0x3FB576E2E0000000, float 0.0>,
  <4 x float> <float 0x3FB0327680000000, float 0x3FE6B851E0000000, float 0x3FB4083100000000, float 0.0>,
  <4 x float> <float 0x3FB256AC00000000, float 0x3FE74D4B00000000, float 0x3FB2BDD300000000, float 0.0>,
  <4 x float> <float 0x3FB4992C60000000, float 0x3FE7DAD680000000, float 0x3FB194E460000000, float 0.0>,
  <4 x float> <float 0x3FB6F932C0000000, float 0x3FE8620DA0000000, float 0x3FB08784A0000000, float 0.0>,
  <4 x float> <float 0x3FB975FA60000000, float 0x3FE8E40A00000000, float 0x3FAF1FA680000000, float 0.0>,
  <4 x float> <float 0x3FBC0EBEE0000000, float 0x3FE961E500000000, float 0x3FAD4FDFA0000000, float 0.0>,
  <4 x float> <float 0x3FBEC34A60000000, float 0x3FE9DC0A60000000, float 0x3FAB9959E0000000, float 0.0>,
  <4 x float> <float 0x3FC0C85C20000000, float 0x3FEA51E380000000, float 0x3FA9FB76A0000000, float 0.0>,
  <4 x float> <float 0x3FC2391C80000000, float 0x3FEAC30680000000, float 0x3FA8730CC0000000, float 0.0>,
  <4 x float> <float 0x3FC3B17EA0000000, float 0x3FEB2F0900000000, float 0x3FA6FCF2A0000000, float 0.0>,
  <4 x float> <float 0x3FC52F1AA0000000, float 0x3FEB958100000000, float 0x3FA595FEE0000000, float 0.0>,
  <4 x float> <float 0x3FC6B05C60000000, float 0x3FEBF64220000000, float 0x3FA43A4C60000000, float 0.0>,
  <4 x float> <float 0x3FC835BD60000000, float 0x3FEC519CA0000000, float 0x3FA2E93A60000000, float 0.0>,
  <4 x float> <float 0x3FC9BFEB40000000, float 0x3FECA7E240000000, float 0x3FA1A486C0000000, float 0.0>,
  <4 x float> <float 0x3FCB4F9200000000, float 0x3FECF96400000000, float 0x3FA06DEEC0000000, float 0.0>,
  <4 x float> <float 0x3FCCE55F60000000, float 0x3FED4673C0000000, float 0x3F9E8E6080000000, float 0.0>,
  <4 x float> <float 0x3FCE814CA0000000, float 0x3FED8F3C40000000, float 0x3F9C607C20000000, float 0.0>,
  <4 x float> <float 0x3FD0117A80000000, float 0x3FEDD3B380000000, float 0x3F9A4FA4A0000000, float 0.0>,
  <4 x float> <float 0x3FD0E53F80000000, float 0x3FEE13D880000000, float 0x3F985BA940000000, float 0.0>,
  <4 x float> <float 0x3FD1BC08C0000000, float 0x3FEE4FAB40000000, float 0x3F968459A0000000, float 0.0>,
  <4 x float> <float 0x3FD295E9E0000000, float 0x3FEE872B00000000, float 0x3F94C98600000000, float 0.0>,
  <4 x float> <float 0x3FD372F420000000, float 0x3FEEBA6B00000000, float 0x3F932AD320000000, float 0.0>,
  <4 x float> <float 0x3FD4531C00000000, float 0x3FEEE98860000000, float 0x3F91A77500000000, float 0.0>,
  <4 x float> <float 0x3FD5364960000000, float 0x3FEF149120000000, float 0x3F903E8EE0000000, float 0.0>,
  <4 x float> <float 0x3FD61C63E0000000, float 0x3FEF3B9380000000, float 0x3F8DDE8940000000, float 0.0>,
  <4 x float> <float 0x3FD7055320000000, float 0x3FEF5E9E20000000, float 0x3F8B717580000000, float 0.0>,
  <4 x float> <float 0x3FD7F0FDA0000000, float 0x3FEF7DAF60000000, float 0x3F89348880000000, float 0.0>,
  <4 x float> <float 0x3FD8DF78A0000000, float 0x3FEF98EE00000000, float 0x3F872570A0000000, float 0.0>,
  <4 x float> <float 0x3FD9D0F3A0000000, float 0x3FEFB0A480000000, float 0x3F854104E0000000, float 0.0>,
  <4 x float> <float 0x3FDAC59DA0000000, float 0x3FEFC51CE0000000, float 0x3F838419C0000000, float 0.0>,
  <4 x float> <float 0x3FDBBDA4A0000000, float 0x3FEFD6A1A0000000, float 0x3F81EB8500000000, float 0.0>,
  <4 x float> <float 0x3FDCB90FE0000000, float 0x3FEFE50E00000000, float 0x3F8074C240000000, float 0.0>,
  <4 x float> <float 0x3FDDB7AE60000000, float 0x3FEFF06BE0000000, float 0x3F7E3C2B20000000, float 0.0>,
  <4 x float> <float 0x3FDEB95E60000000, float 0x3FEFF8B9C0000000, float 0x3F7BCB0200000000, float 0.0>,
  <4 x float> <float 0x3FDFBDFE60000000, float 0x3FEFFDEFE0000000, float 0x3F79920CE0000000, float 0.0>,
  <4 x float> <float 0x3FE062B6E0000000, float 0x3FF0000000000000, float 0x3F778D4FA0000000, float 0.0>,
  <4 x float> <float 0x3FE0E7CCC0000000, float 0x3FEFFED380000000, float 0x3F75B93A40000000, float 0.0>,
  <4 x float> <float 0x3FE16E1D20000000, float 0x3FEFFA4DA0000000, float 0x3F7411D000000000, float 0.0>,
  <4 x float> <float 0x3FE1F56D60000000, float 0x3FEFF24860000000, float 0x3F72927400000000, float 0.0>,
  <4 x float> <float 0x3FE27D8380000000, float 0x3FEFE69820000000, float 0x3F71368920000000, float 0.0>,
  <4 x float> <float 0x3FE30624E0000000, float 0x3FEFD70A40000000, float 0x3F6FF2E480000000, float 0.0>,
  <4 x float> <float 0x3FE38F1F20000000, float 0x3FEFC36220000000, float 0x3F6DAE66C0000000, float 0.0>,
  <4 x float> <float 0x3FE41860C0000000, float 0x3FEFABF8A0000000, float 0x3F6B9CA920000000, float 0.0>,
  <4 x float> <float 0x3FE4A1E020000000, float 0x3FEF90F3E0000000, float 0x3F69BBFE40000000, float 0.0>,
  <4 x float> <float 0x3FE52B9440000000, float 0x3FEF7279C0000000, float 0x3F680AB8C0000000, float 0.0>,
  <4 x float> <float 0x3FE5B573E0000000, float 0x3FEF50B100000000, float 0x3F66872A80000000, float 0.0>,
  <4 x float> <float 0x3FE63F6640000000, float 0x3FEF2BB1A0000000, float 0x3F652D8EA0000000, float 0.0>,
  <4 x float> <float 0x3FE6C92F20000000, float 0x3FEF037360000000, float 0x3F63FA1D60000000, float 0.0>,
  <4 x float> <float 0x3FE7528FE0000000, float 0x3FEED7EA40000000, float 0x3F62EB29A0000000, float 0.0>,
  <4 x float> <float 0x3FE7DB4A40000000, float 0x3FEEA90A80000000, float 0x3F61FF0600000000, float 0.0>,
  <4 x float> <float 0x3FE8631F80000000, float 0x3FEE76C8C0000000, float 0x3F613404E0000000, float 0.0>,
  <4 x float> <float 0x3FE8E9D360000000, float 0x3FEE412140000000, float 0x3F60877E20000000, float 0.0>,
  <4 x float> <float 0x3FE96F3620000000, float 0x3FEE082F80000000, float 0x3F5FEB57E0000000, float 0.0>,
  <4 x float> <float 0x3FE9F31BE0000000, float 0x3FEDCC15E0000000, float 0x3F5EF66540000000, float 0.0>,
  <4 x float> <float 0x3FEA755940000000, float 0x3FED8CF700000000, float 0x3F5E296EC0000000, float 0.0>,
  <4 x float> <float 0x3FEAF5C280000000, float 0x3FED4AF500000000, float 0x3F5D7DBF40000000, float 0.0>,
  <4 x float> <float 0x3FEB742EE0000000, float 0x3FED063240000000, float 0x3F5CF042C0000000, float 0.0>,
  <4 x float> <float 0x3FEBF048E0000000, float 0x3FECBEAFE0000000, float 0x3F5C78DC80000000, float 0.0>,
  <4 x float> <float 0x3FEC69A180000000, float 0x3FEC745DA0000000, float 0x3F5C094B00000000, float 0.0>,
  <4 x float> <float 0x3FECDFCA40000000, float 0x3FEC272BC0000000, float 0x3F5B934B60000000, float 0.0>,
  <4 x float> <float 0x3FED525460000000, float 0x3FEBD70A40000000, float 0x3F5B089B20000000, float 0.0>,
  <4 x float> <float 0x3FEDC0EAE0000000, float 0x3FEB83FBE0000000, float 0x3F5A616320000000, float 0.0>,
  <4 x float> <float 0x3FEE2B6780000000, float 0x3FEB2E3820000000, float 0x3F59A191C0000000, float 0.0>,
  <4 x float> <float 0x3FEE91A260000000, float 0x3FEAD5FDC0000000, float 0x3F58CC7FA0000000, float 0.0>,
  <4 x float> <float 0x3FEEF37300000000, float 0x3FEA7B8BC0000000, float 0x3F57E587E0000000, float 0.0>,
  <4 x float> <float 0x3FEF50B100000000, float 0x3FEA1F2120000000, float 0x3F56F00680000000, float 0.0>,
  <4 x float> <float 0x3FEFA90C00000000, float 0x3FE9C0E0E0000000, float 0x3F55E66340000000, float 0.0>,
  <4 x float> <float 0x3FEFFC4DC0000000, float 0x3FE960ED80000000, float 0x3F54CEC420000000, float 0.0>,
  <4 x float> <float 0x3FF0253AC0000000, float 0x3FE8FF8660000000, float 0x3F53BE22E0000000, float 0.0>,
  <4 x float> <float 0x3FF049C120000000, float 0x3FE89CEA60000000, float 0x3F52C97860000000, float 0.0>,
  <4 x float> <float 0x3FF06BB980000000, float 0x3FE8395820000000, float 0x3F5205BC00000000, float 0.0>,
  <4 x float> <float 0x3FF08B3180000000, float 0x3FE7D50680000000, float 0x3F5182DF40000000, float 0.0>,
  <4 x float> <float 0x3FF0A7E0E0000000, float 0x3FE7700120000000, float 0x3F513180A0000000, float 0.0>,
  <4 x float> <float 0x3FF0C14840000000, float 0x3FE70A4500000000, float 0x3F50F79F00000000, float 0.0>,
  <4 x float> <float 0x3FF0D6E760000000, float 0x3FE6A3CFC0000000, float 0x3F50BB3920000000, float 0.0>,
  <4 x float> <float 0x3FF0E83E40000000, float 0x3FE63C9EE0000000, float 0x3F50624DE0000000, float 0.0>,
  <4 x float> <float 0x3FF0F4EB00000000, float 0x3FE5D4BD60000000, float 0x3F4FBD8A80000000, float 0.0>,
  <4 x float> <float 0x3FF0FD2120000000, float 0x3FE56C4FC0000000, float 0x3F4E78BC00000000, float 0.0>,
  <4 x float> <float 0x3FF10141C0000000, float 0x3FE5037A00000000, float 0x3F4D0FB040000000, float 0.0>,
  <4 x float> <float 0x3FF101AD80000000, float 0x3FE49A6060000000, float 0x3F4B9BE7E0000000, float 0.0>,
  <4 x float> <float 0x3FF0FEC560000000, float 0x3FE43126E0000000, float 0x3F4A36E2E0000000, float 0.0>,
  <4 x float> <float 0x3FF0F8C580000000, float 0x3FE3C7EE00000000, float 0x3F48EF6520000000, float 0.0>,
  <4 x float> <float 0x3FF0EF6280000000, float 0x3FE35EBC40000000, float 0x3F47B6AB00000000, float 0.0>,
  <4 x float> <float 0x3FF0E23300000000, float 0x3FE2F58F60000000, float 0x3F4679EA00000000, float 0.0>,
  <4 x float> <float 0x3FF0D0CD00000000, float 0x3FE28C64C0000000, float 0x3F452657E0000000, float 0.0>,
  <4 x float> <float 0x3FF0BAC720000000, float 0x3FE22339C0000000, float 0x3F43A92A40000000, float 0.0>,
  <4 x float> <float 0x3FF09FE520000000, float 0x3FE1BA0CA0000000, float 0x3F41F3D6C0000000, float 0.0>,
  <4 x float> <float 0x3FF0807420000000, float 0x3FE150FF00000000, float 0x3F401BD700000000, float 0.0>,
  <4 x float> <float 0x3FF05CD740000000, float 0x3FE0E84420000000, float 0x3F3C88CCC0000000, float 0.0>,
  <4 x float> <float 0x3FF0357180000000, float 0x3FE0800F40000000, float 0x3F392180E0000000, float 0.0>,
  <4 x float> <float 0x3FF00AA640000000, float 0x3FE0189380000000, float 0x3F364840E0000000, float 0.0>,
  <4 x float> <float 0x3FEFB94860000000, float 0x3FDF63D740000000, float 0x3F3422DAE0000000, float 0.0>,
  <4 x float> <float 0x3FEF56AEC0000000, float 0x3FDE980CE0000000, float 0x3F328EA300000000, float 0.0>,
  <4 x float> <float 0x3FEEED7FC0000000, float 0x3FDDCDA960000000, float 0x3F31655820000000, float 0.0>,
  <4 x float> <float 0x3FEE7DBAE0000000, float 0x3FDD048EE0000000, float 0x3F3080B9E0000000, float 0.0>,
  <4 x float> <float 0x3FEE075F60000000, float 0x3FDC3C9EE0000000, float 0x3F2F751040000000, float 0.0>,
  <4 x float> <float 0x3FED8ACE20000000, float 0x3FDB760C00000000, float 0x3F2E164F20000000, float 0.0>,
  <4 x float> <float 0x3FED0824A0000000, float 0x3FDAB0B7C0000000, float 0x3F2CEB7320000000, float 0.0>,
  <4 x float> <float 0x3FEC7EFE00000000, float 0x3FD9EC0B60000000, float 0x3F2BC83280000000, float 0.0>,
  <4 x float> <float 0x3FEBEEF5E0000000, float 0x3FD9276FC0000000, float 0x3F2A804280000000, float 0.0>,
  <4 x float> <float 0x3FEB57A760000000, float 0x3FD8624DE0000000, float 0x3F28E757A0000000, float 0.0>,
  <4 x float> <float 0x3FEAB90220000000, float 0x3FD79C5BE0000000, float 0x3F26D5A0E0000000, float 0.0>,
  <4 x float> <float 0x3FEA1409A0000000, float 0x3FD6D641C0000000, float 0x3F24666960000000, float 0.0>,
  <4 x float> <float 0x3FE969F8C0000000, float 0x3FD610D2C0000000, float 0x3F21D20F80000000, float 0.0>,
  <4 x float> <float 0x3FE8BC0A00000000, float 0x3FD54CE240000000, float 0x3F1EA1E460000000, float 0.0>,
  <4 x float> <float 0x3FE80B7800000000, float 0x3FD48B43A0000000, float 0x3F1A36E2E0000000, float 0.0>,
  <4 x float> <float 0x3FE758BFC0000000, float 0x3FD3CC3200000000, float 0x3F16944F60000000, float 0.0>,
  <4 x float> <float 0x3FE6A49140000000, float 0x3FD30FFB20000000, float 0x3F138E5240000000, float 0.0>,
  <4 x float> <float 0x3FE5F07400000000, float 0x3FD2578CA0000000, float 0x3F110A1380000000, float 0.0>,
  <4 x float> <float 0x3FE53DEF40000000, float 0x3FD1A3D500000000, float 0x3F0DD97660000000, float 0.0>,
  <4 x float> <float 0x3FE48E8A80000000, float 0x3FD0F5C280000000, float 0x3F0A36E2A0000000, float 0.0>,
  <4 x float> <float 0x3FE3E37340000000, float 0x3FD04E0A40000000, float 0x3F07270E00000000, float 0.0>,
  <4 x float> <float 0x3FE33C5300000000, float 0x3FCF588AE0000000, float 0x3F04B2EA80000000, float 0.0>,
  <4 x float> <float 0x3FE29869E0000000, float 0x3FCE1F7000000000, float 0x3F02BA41E0000000, float 0.0>,
  <4 x float> <float 0x3FE1F6F840000000, float 0x3FCCEF4C60000000, float 0x3F011CDDE0000000, float 0.0>,
  <4 x float> <float 0x3FE1573EA0000000, float 0x3FCBC6A7E0000000, float 0x3EFF751040000000, float 0.0>,
  <4 x float> <float 0x3FE0B922A0000000, float 0x3FCAA50A20000000, float 0x3EFCFF2260000000, float 0.0>,
  <4 x float> <float 0x3FE01D0D60000000, float 0x3FC98AD0A0000000, float 0x3EFACD35E0000000, float 0.0>,
  <4 x float> <float 0x3FDF060A00000000, float 0x3FC877C600000000, float 0x3EF8C9D060000000, float 0.0>,
  <4 x float> <float 0x3FDDD61F00000000, float 0x3FC76BB480000000, float 0x3EF6DF78A0000000, float 0.0>,
  <4 x float> <float 0x3FDCAA64C0000000, float 0x3FC6666660000000, float 0x3EF4F8B580000000, float 0.0>,
  <4 x float> <float 0x3FDB82D900000000, float 0x3FC5679460000000, float 0x3EF303A100000000, float 0.0>,
  <4 x float> <float 0x3FDA5FD040000000, float 0x3FC46F4B20000000, float 0x3EF0FCA780000000, float 0.0>,
  <4 x float> <float 0x3FD941D8E0000000, float 0x3FC37DD520000000, float 0x3EEDC79120000000, float 0.0>,
  <4 x float> <float 0x3FD8298160000000, float 0x3FC2937C40000000, float 0x3EE9720820000000, float 0.0>,
  <4 x float> <float 0x3FD71758E0000000, float 0x3FC1B089A0000000, float 0x3EE4F8B580000000, float 0.0>,
  <4 x float> <float 0x3FD60B9260000000, float 0x3FC0D50080000000, float 0x3EE037CD40000000, float 0.0>,
  <4 x float> <float 0x3FD5066B60000000, float 0x3FC000D000000000, float 0x3ED6A634C0000000, float 0.0>,
  <4 x float> <float 0x3FD40881A0000000, float 0x3FBE685040000000, float 0x3ECAD7F2A0000000, float 0.0>,
  <4 x float> <float 0x3FD3127340000000, float 0x3FBCDE6F80000000, float 0x3EB65E9F20000000, float 0.0>,
  <4 x float> <float 0x3FD224DD20000000, float 0x3FBB645A20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FD14038E0000000, float 0x3FB9FA5820000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FD0643E60000000, float 0x3FB89FD1A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FCF20D640000000, float 0x3FB753D5A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FCD887800000000, float 0x3FB6157400000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FCBFE5CA0000000, float 0x3FB4E3BCE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FCA822860000000, float 0x3FB3BE2DA0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC91402E0000000, float 0x3FB2A4B180000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC7B3AD40000000, float 0x3FB196FBE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC660E7A0000000, float 0x3FB094C040000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC51B7180000000, float 0x3FAF3B6460000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC3E30E60000000, float 0x3FAD630940000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC2B7AA20000000, float 0x3FAB9FFEC0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC19945C0000000, float 0x3FA9F1E940000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FC087E100000000, float 0x3FA8586D80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FBF06F6A0000000, float 0x3FA6D330A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FBD177DC0000000, float 0x3FA5616620000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FBB414A40000000, float 0x3FA402F1A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB9855000000000, float 0x3FA2B87EE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB7E483C0000000, float 0x3FA182B9A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB65FD8A0000000, float 0x3FA0624DE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB4F77620000000, float 0x3F9EAE84C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB3A97200000000, float 0x3F9CC01F60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB273A560000000, float 0x3F9AF61580000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB153E960000000, float 0x3F994D1120000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FB0481700000000, float 0x3F97C1BDA0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FAE9F00E0000000, float 0x3F9652F0E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FACD103E0000000, float 0x3F94FE3EE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FAB1F0520000000, float 0x3F93BE6B60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA981D320000000, float 0x3F928E3AE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA7F23CC0000000, float 0x3F916872C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA66ADCE0000000, float 0x3F90491540000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA4ED9D80000000, float 0x3F8E62F4A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA37E41C0000000, float 0x3F8C48C620000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA2208DA0000000, float 0x3F8A491F00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3FA0D844E0000000, float 0x3F88698360000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F9F4C3820000000, float 0x3F86AAFB60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F9D0FCB20000000, float 0x3F850A3720000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F9AFA2440000000, float 0x3F83863360000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F990A2440000000, float 0x3F821DEF20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F973EAB40000000, float 0x3F80D06780000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F95971EC0000000, float 0x3F7F3A1D20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F9411FDA0000000, float 0x3F7D059B00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F92ACCDE0000000, float 0x3F7AFFA9E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F916515A0000000, float 0x3F7924AB00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F90385C60000000, float 0x3F77710020000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F8E4A8E20000000, float 0x3F75E29A80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F8C539860000000, float 0x3F747678C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F8A84D660000000, float 0x3F732790A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F88D731A0000000, float 0x3F71F0D760000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F874378A0000000, float 0x3F70CD4240000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F85C4D740000000, float 0x3F6F71D1C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F845AD160000000, float 0x3F6D66E2E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F8305CEE0000000, float 0x3F6B7A4EA0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F81C63820000000, float 0x3F69ACAB60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F809C74C0000000, float 0x3F67FE8EE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F7F0EB5C0000000, float 0x3F666E4B20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F7D0916C0000000, float 0x3F64F87300000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F7B253DC0000000, float 0x3F639AFF20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F79605B20000000, float 0x3F6253E7E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F77B79E20000000, float 0x3F61212520000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F76289D20000000, float 0x3F6000F800000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F74B20460000000, float 0x3F5DE4D7E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F7352AB80000000, float 0x3F5BE95520000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F72096960000000, float 0x3F5A0DBA40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F70D51400000000, float 0x3F585058E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F6F684C60000000, float 0x3F56AEFF40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F6D4AE320000000, float 0x3F5527F880000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F6B509F40000000, float 0x3F53BA5400000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F697833E0000000, float 0x3F52652140000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F67C05460000000, float 0x3F51276FC0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F66276DC0000000, float 0x3F50001D20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F64AB2800000000, float 0x3F4DDAEF40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F63490C60000000, float 0x3F4BDB6F20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F61FEA340000000, float 0x3F49FE2A80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F60C97680000000, float 0x3F483F91E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F5F4F25A0000000, float 0x3F469CD560000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F5D2FE480000000, float 0x3F451479C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F5B330180000000, float 0x3F43A4EFE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F595651C0000000, float 0x3F424CA860000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F5797AD20000000, float 0x3F410A1380000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F55F48B20000000, float 0x3F3FB6B920000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F546B41A0000000, float 0x3F3D7EA200000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F52FAFAC0000000, float 0x3F3B6AAB00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F51A2DFE0000000, float 0x3F39799CE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F50621760000000, float 0x3F37AA40C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F4E6ECD00000000, float 0x3F35FACD20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F4C429D40000000, float 0x3F34691A60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F4A3D2E20000000, float 0x3F32F364C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F485C0EC0000000, float 0x3F3197E8C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F469CCC80000000, float 0x3F3054E1E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F44FD08C0000000, float 0x3F2E513440000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F437B0B80000000, float 0x3F2C23A740000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F42156040000000, float 0x3F2A1F0260000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F40CA90E0000000, float 0x3F284129E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F3F324FE0000000, float 0x3F268801C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F3CFF23C0000000, float 0x3F24F14360000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F3AF80540000000, float 0x3F237A5620000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F39195CA0000000, float 0x3F2220A1C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F375F9440000000, float 0x3F20E18F20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F35C71660000000, float 0x3F1F751040000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F344CE300000000, float 0x3F1D52C3A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F32EEB8A0000000, float 0x3F1B58F520000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F31AA1EE0000000, float 0x3F198414E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F307C9D40000000, float 0x3F17D09020000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F2EC774E0000000, float 0x3F163AD4E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F2CBA2880000000, float 0x3F14BF7160000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F2ACEBF40000000, float 0x3F135C86C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F29038B60000000, float 0x3F1210DFE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F2756E220000000, float 0x3F10DB4780000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F25C715E0000000, float 0x3F0F751040000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F2451BAA0000000, float 0x3F0D59C260000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F22F4B4A0000000, float 0x3F0B619A00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F21AED260000000, float 0x3F098ADF80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F207EE480000000, float 0x3F07D3DB20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F1EC77400000000, float 0x3F063AD4E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F1CB7E080000000, float 0x3F04BDCB00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F1ACC2B80000000, float 0x3F035AA9E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F1901D020000000, float 0x3F020F9FA0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F17564B00000000, float 0x3F00DADA60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F15C71640000000, float 0x3EFF751040000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F1451C9E0000000, float 0x3EFD59D800000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F12F4D8A0000000, float 0x3EFB61CE20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F11AF03E0000000, float 0x3EF98B2700000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F107F0E60000000, float 0x3EF7D41740000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F0EC774A0000000, float 0x3EF63AD4E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F0CB72480000000, float 0x3EF4BD43A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F0ACA6A80000000, float 0x3EF3596640000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F08FF0980000000, float 0x3EF20D9E40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F0752C400000000, float 0x3EF0D84E40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F05C35EA0000000, float 0x3EEF6FB1E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F044EB000000000, float 0x3EED555D20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F02F2E6C0000000, float 0x3EEB5EFF60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F01AE4B60000000, float 0x3EE98A1C60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3F007F24C0000000, float 0x3EE7D437A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EFEC774A0000000, float 0x3EE63AD4E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EFCB49DE0000000, float 0x3EE4BB70A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EFAC3A2A0000000, float 0x3EE35480A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF8F316C0000000, float 0x3EE204FD40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF7418CA0000000, float 0x3EE0CBDEE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF5AD96C0000000, float 0x3EDF503C00000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF4355BA0000000, float 0x3EDD30C740000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF2D6D1A0000000, float 0x3EDB366E80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF1904500000000, float 0x3ED95EBDC0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EF0600460000000, float 0x3ED7A74160000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EEE88B780000000, float 0x3ED60D8500000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EEC776A80000000, float 0x3ED48F3C80000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EEA89C200000000, float 0x3ED32AB320000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE8BD9700000000, float 0x3ED1DE5940000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE710BE20000000, float 0x3ED0A89F40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE5811040000000, float 0x3ECF0FEAC0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE40C4BC0000000, float 0x3ECCF576A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE2B09E00000000, float 0x3ECAFF4040000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE16C8400000000, float 0x3EC92B1860000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EE03E7A60000000, float 0x3EC776CF60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EDE49FAC0000000, float 0x3EC5E03540000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EDC3CF0A0000000, float 0x3EC4650160000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EDA534200000000, float 0x3EC30356A0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED88ACA40000000, float 0x3EC1B9A920000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED6E16360000000, float 0x3EC0866BA0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED554E8C0000000, float 0x3EBED02300000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED3E31C40000000, float 0x3EBCB9F8C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED28A3140000000, float 0x3EBAC7BF40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED148A840000000, float 0x3EB8F74C40000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ED01D02E0000000, float 0x3EB74677E0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ECE0B8A00000000, float 0x3EB5B31C60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ECC02B880000000, float 0x3EB43AF520000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3ECA1D01C0000000, float 0x3EB2DC2840000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC85841E0000000, float 0x3EB1952A20000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC6B25420000000, float 0x3EB0646E60000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC52914C0000000, float 0x3EAE90D440000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC3BA4B00000000, float 0x3EAC7F0360000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC2642CE0000000, float 0x3EAA90D560000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EC1253F00000000, float 0x3EA8C42600000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EBFF80C20000000, float 0x3EA716D180000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EBDCE0C40000000, float 0x3EA586B360000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EBBC963A0000000, float 0x3EA4118CC0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EB9E78620000000, float 0x3EA2B58780000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EB8265900000000, float 0x3EA1711DE0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EB683BF60000000, float 0x3EA042C9C0000000, float 0x0000000000000000, float 0.0>,
  <4 x float> <float 0x3EB4FD9C20000000, float 0x3E9E520960000000, float 0x0000000000000000, float 0.0>,
  <4 x float> zeroinitializer
], align 64

; ============================================================================
; SIMD <4 x float> SampledSpectrum Helpers
; ============================================================================

define dso_local <4 x float> @pbrt_spec_safe_div(<4 x float> %a, <4 x float> %b) nounwind memory(none) {
entry:
  %z = fcmp oeq <4 x float> %b, zeroinitializer
  %q = fdiv <4 x float> %a, %b
  %res = select <4 x i1> %z, <4 x float> zeroinitializer, <4 x float> %q
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_spec_clamp_zero(<4 x float> %s) nounwind memory(none) {
entry:
  %gt = fcmp ogt <4 x float> %s, zeroinitializer
  %res = select <4 x i1> %gt, <4 x float> %s, <4 x float> zeroinitializer
  ret <4 x float> %res
}

define dso_local float @pbrt_spec_avg(<4 x float> %s) nounwind memory(none) {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  ; SampledSpectrum::Average accumulates in wavelength order.
  %a = fadd float %s0, %s1
  %b = fadd float %a, %s2
  %tot = fadd float %b, %s3
  %res = fmul float %tot, 0.25
  ret float %res
}

define dso_local i32 @pbrt_spec_is_black(<4 x float> %s) nounwind memory(none) {
entry:
  %nz = fcmp one <4 x float> %s, zeroinitializer
  %m = bitcast <4 x i1> %nz to i4
  %any = icmp eq i4 %m, 0
  %res = zext i1 %any to i32
  ret i32 %res
}

; ============================================================================
; Blackbody & PiecewiseLinear / DenselySampled Spectra
; ============================================================================

declare float @llvm.fma.f32(float, float, float)

; pbrt-v4 util/math.h: the same cubic and binary32 exponent cutoff, not
; the differently approximated general-purpose lml_expf_approx.
define dso_local float @pbrt_fast_exp(float %x) nounwind memory(none) alwaysinline {
entry:
  %xp = fmul float %x, 0x3FF7154760000000
  %normal = fcmp oge float %xp, -127.0
  br i1 %normal, label %high, label %low
low:
  %nan = fcmp uno float %x, %x
  %zero = select i1 %nan, float %x, float 0.0
  ret float %zero
high:
  %over = fcmp oge float %xp, 128.0
  br i1 %over, label %inf, label %eval
inf:
  ret float 0x7FF0000000000000
eval:
  %floor = call float @llvm.floor.f32(float %xp)
  %i = fptosi float %floor to i32
  %f = fsub float %xp, %floor
  %q2 = call float @llvm.fma.f32(float %f, float 0x3FB4015920000000, float 0x3FCCF34160000000)
  %q1 = call float @llvm.fma.f32(float %f, float %q2, float 0x3FE6420080000000)
  %p = call float @llvm.fma.f32(float %f, float %q1, float 1.0)
  %bits = bitcast float %p to i32
  %bias = lshr i32 %bits, 23
  %e = add i32 %bias, %i
  %small = icmp sle i32 %e, 0
  %big = icmp sge i32 %e, 255
  %exp = shl i32 %e, 23
  %mantissa = and i32 %bits, 8388607
  %raw = or i32 %mantissa, %exp
  %v = bitcast i32 %raw to float
  %hi = select i1 %big, float 0x7FF0000000000000, float %v
  %res = select i1 %small, float 0.0, float %hi
  ret float %res
}

; SampleT_maj & Blackbody use the same cubic polynomial as scalar FastExp in 4-wide SIMD.
define dso_local <4 x float> @pbrt_fast_exp4(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %xp = fmul <4 x float> %x, <float 0x3FF7154760000000, float 0x3FF7154760000000, float 0x3FF7154760000000, float 0x3FF7154760000000>
  %under = fcmp ult <4 x float> %xp, <float -127.0, float -127.0, float -127.0, float -127.0>
  %over = fcmp oge <4 x float> %xp, <float 128.0, float 128.0, float 128.0, float 128.0>
  %xp_c0 = select <4 x i1> %under, <4 x float> zeroinitializer, <4 x float> %xp
  %xp_safe = select <4 x i1> %over, <4 x float> zeroinitializer, <4 x float> %xp_c0
  %floor = call <4 x float> @llvm.floor.v4f32(<4 x float> %xp_safe)
  %i = fptosi <4 x float> %floor to <4 x i32>
  %f = fsub <4 x float> %xp_safe, %floor
  %q2 = call <4 x float> @llvm.fma.v4f32(<4 x float> %f, <4 x float> <float 0x3FB4015920000000, float 0x3FB4015920000000, float 0x3FB4015920000000, float 0x3FB4015920000000>, <4 x float> <float 0x3FCCF34160000000, float 0x3FCCF34160000000, float 0x3FCCF34160000000, float 0x3FCCF34160000000>)
  %q1 = call <4 x float> @llvm.fma.v4f32(<4 x float> %f, <4 x float> %q2, <4 x float> <float 0x3FE6420080000000, float 0x3FE6420080000000, float 0x3FE6420080000000, float 0x3FE6420080000000>)
  %p = call <4 x float> @llvm.fma.v4f32(<4 x float> %f, <4 x float> %q1, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %bits = bitcast <4 x float> %p to <4 x i32>
  %bias = lshr <4 x i32> %bits, <i32 23, i32 23, i32 23, i32 23>
  %e = add <4 x i32> %bias, %i
  %small = icmp sle <4 x i32> %e, zeroinitializer
  %big = icmp sge <4 x i32> %e, <i32 255, i32 255, i32 255, i32 255>
  %exp = shl <4 x i32> %e, <i32 23, i32 23, i32 23, i32 23>
  %mantissa = and <4 x i32> %bits, <i32 8388607, i32 8388607, i32 8388607, i32 8388607>
  %raw = or <4 x i32> %mantissa, %exp
  %v = bitcast <4 x i32> %raw to <4 x float>
  %hi = select <4 x i1> %big, <4 x float> <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>, <4 x float> %v
  %eval_r = select <4 x i1> %small, <4 x float> zeroinitializer, <4 x float> %hi
  %r_over = select <4 x i1> %over, <4 x float> <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>, <4 x float> %eval_r
  %nan = fcmp uno <4 x float> %x, %x
  %low_v = select <4 x i1> %nan, <4 x float> %x, <4 x float> zeroinitializer
  %res = select <4 x i1> %under, <4 x float> %low_v, <4 x float> %r_over
  ret <4 x float> %res
}

define dso_local float @pbrt_blackbody(float %lambda_nm, float %T) nounwind memory(none) {
entry:
  %bad_t = fcmp ule float %T, 0.0
  %bad_l = fcmp ule float %lambda_nm, 0.0
  %bad = or i1 %bad_t, %bad_l
  br i1 %bad, label %ret0, label %compute
ret0:
  ret float 0.0
compute:
  %l = fmul float %lambda_nm, 0x3E112E0BE0000000
  %l2 = fmul float %l, %l
  %l4 = fmul float %l2, %l2
  %l5 = fmul float %l4, %l
  %hc = fmul float 0x390B860BC0000000, 0x41B1DE7840000000
  %lkb = fmul float %l, 0x3B30B0E6A0000000
  %lkbT = fmul float %lkb, %T
  %arg = fdiv float %hc, %lkbT
  %ex = call float @pbrt_fast_exp(float %arg)
  %exm1 = fsub float %ex, 1.0
  %den = fmul float %l5, %exm1
  %bad_d = fcmp ule float %den, 0.0
  br i1 %bad_d, label %ret0, label %div_ok
div_ok:
  %num = fmul float 2.0, %hc
  %num2 = fmul float %num, 0x41B1DE7840000000
  %Le = fdiv float %num2, %den
  ret float %Le
}

define dso_local float @pbrt_blackbody_normalized(float %lambda_nm, float %T) nounwind memory(none) {
entry:
  %bad = fcmp ule float %T, 0.0
  br i1 %bad, label %ret0, label %compute
ret0:
  ret float 0.0
compute:
  %lmax_m = fdiv float 0x3F67BD1180000000, %T
  %lmax_nm = fmul float %lmax_m, 1000000000.0
  %peak = call float @pbrt_blackbody(float %lmax_nm, float %T)
  %bad_p = fcmp ule float %peak, 0.0
  br i1 %bad_p, label %ret0, label %div_p
div_p:
  %scale = fdiv float 1.0, %peak
  %val = call float @pbrt_blackbody(float %lambda_nm, float %T)
  %res = fmul float %val, %scale
  ret float %res
}

; 4-wide normalized Blackbody evaluation: computes peak once + 1x 4-wide FastExp4 (exact match to 4x @pbrt_blackbody_normalized).
define dso_local <4 x float> @pbrt_blackbody_normalized4(<4 x float> %lams, float %T) nounwind memory(none) {
entry:
  %bad = fcmp ule float %T, 0.0
  br i1 %bad, label %ret0, label %compute
ret0:
  ret <4 x float> zeroinitializer
compute:
  %lmax_m = fdiv float 0x3F67BD1180000000, %T
  %lmax_nm = fmul float %lmax_m, 1000000000.0
  %peak = call float @pbrt_blackbody(float %lmax_nm, float %T)
  %bad_p = fcmp ule float %peak, 0.0
  br i1 %bad_p, label %ret0, label %eval4
eval4:
  %scale = fdiv float 1.0, %peak
  %l = fmul <4 x float> %lams, <float 0x3E112E0BE0000000, float 0x3E112E0BE0000000, float 0x3E112E0BE0000000, float 0x3E112E0BE0000000>
  %l2 = fmul <4 x float> %l, %l
  %l4 = fmul <4 x float> %l2, %l2
  %l5 = fmul <4 x float> %l4, %l
  %hc = fmul float 0x390B860BC0000000, 0x41B1DE7840000000
  %hc0 = insertelement <4 x float> poison, float %hc, i32 0
  %vhc = shufflevector <4 x float> %hc0, <4 x float> poison, <4 x i32> zeroinitializer
  %t0 = insertelement <4 x float> poison, float %T, i32 0
  %vt = shufflevector <4 x float> %t0, <4 x float> poison, <4 x i32> zeroinitializer
  %lkb = fmul <4 x float> %l, <float 0x3B30B0E6A0000000, float 0x3B30B0E6A0000000, float 0x3B30B0E6A0000000, float 0x3B30B0E6A0000000>
  %lkbT = fmul <4 x float> %lkb, %vt
  %good_l = fcmp ogt <4 x float> %lams, zeroinitializer
  %safe_lkbT = select <4 x i1> %good_l, <4 x float> %lkbT, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %arg = fdiv <4 x float> %vhc, %safe_lkbT
  %ex = call <4 x float> @pbrt_fast_exp4(<4 x float> %arg)
  %exm1 = fsub <4 x float> %ex, <float 1.0, float 1.0, float 1.0, float 1.0>
  %den = fmul <4 x float> %l5, %exm1
  %good_d = fcmp ogt <4 x float> %den, zeroinitializer
  %good = and <4 x i1> %good_l, %good_d
  %safe_den = select <4 x i1> %good, <4 x float> %den, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %num = fmul float 2.0, %hc
  %num2 = fmul float %num, 0x41B1DE7840000000
  %n0 = insertelement <4 x float> poison, float %num2, i32 0
  %vnum2 = shufflevector <4 x float> %n0, <4 x float> poison, <4 x i32> zeroinitializer
  %le = fdiv <4 x float> %vnum2, %safe_den
  %val = select <4 x i1> %good, <4 x float> %le, <4 x float> zeroinitializer
  %s0 = insertelement <4 x float> poison, float %scale, i32 0
  %vscale = shufflevector <4 x float> %s0, <4 x float> poison, <4 x i32> zeroinitializer
  %res = fmul <4 x float> %val, %vscale
  ret <4 x float> %res
}

define dso_local float @pbrt_densely_sampled_eval(ptr readonly captures(none) %vals471, float %lambda) nounwind memory(read) {
entry:
  %is_null = icmp eq ptr %vals471, null
  %ge_lo = fcmp oge float %lambda, 359.5
  %le_hi = fcmp ole float %lambda, 830.5
  %in_rng = and i1 %ge_lo, %le_hi
  %not_null = xor i1 %is_null, true
  %ok = and i1 %not_null, %in_rng
  br i1 %ok, label %conv, label %ret0
conv:
  %l0 = fadd float %lambda, 0.5
  %lf = call float @llvm.floor.f32(float %l0)
  %li = fptosi float %lf to i32
  %off = sub nsw i32 %li, 360
  %oob = icmp uge i32 %off, 471
  br i1 %oob, label %ret0, label %ld
ret0:
  ret float 0.0
ld:
  %o64 = zext nneg i32 %off to i64
  %p = getelementptr inbounds float, ptr %vals471, i64 %o64
  %v = load float, ptr %p, align 4
  ret float %v
}

; On-demand DenselySampledSpectrum bins for fixed lights and media. Zero is
; a safe sentinel (outside the visible range); reject it after RGB evaluation.
define dso_local <4 x float> @pbrt_tabulated_nm(<4 x float> %lams) nounwind memory(none) {
entry:
  %biased = fadd <4 x float> %lams, <float 0.5, float 0.5, float 0.5, float 0.5>
  %nm = call <4 x float> @llvm.floor.v4f32(<4 x float> %biased)
  %lo = fcmp oge <4 x float> %nm, <float 360.0, float 360.0, float 360.0, float 360.0>
  %hi = fcmp ole <4 x float> %nm, <float 830.0, float 830.0, float 830.0, float 830.0>
  %ok = and <4 x i1> %lo, %hi
  %bins = select <4 x i1> %ok, <4 x float> %nm, <4 x float> zeroinitializer
  ret <4 x float> %bins
}

define dso_local <4 x float> @pbrt_densely_sampled_eval4(ptr readonly captures(none) %vals471, <4 x float> %lams) nounwind memory(read) {
entry:
  %isnull = icmp eq ptr %vals471, null
  br i1 %isnull, label %ret0, label %eval
ret0:
  ret <4 x float> zeroinitializer
eval:
  %l5 = fadd <4 x float> %lams, <float 0.5, float 0.5, float 0.5, float 0.5>
  ; Clamp NaN/out-of-range safely to [359.0, 832.0] before floor + fptosi (maps OOB -> off < 0 or >= 471)
  %ge_lo = fcmp oge <4 x float> %l5, <float 359.0, float 359.0, float 359.0, float 359.0>
  %c0 = select <4 x i1> %ge_lo, <4 x float> %l5, <4 x float> <float 359.0, float 359.0, float 359.0, float 359.0>
  %le_hi = fcmp ole <4 x float> %c0, <float 832.0, float 832.0, float 832.0, float 832.0>
  %c1 = select <4 x i1> %le_hi, <4 x float> %c0, <4 x float> <float 832.0, float 832.0, float 832.0, float 832.0>
  %lf = call <4 x float> @llvm.floor.v4f32(<4 x float> %c1)
  %li = fptosi <4 x float> %lf to <4 x i32>
  %off = sub nsw <4 x i32> %li, <i32 360, i32 360, i32 360, i32 360>

  %o0 = extractelement <4 x i32> %off, i32 0
  %o1 = extractelement <4 x i32> %off, i32 1
  %o2 = extractelement <4 x i32> %off, i32 2
  %o3 = extractelement <4 x i32> %off, i32 3

  %ok0 = icmp ult i32 %o0, 471
  %s0 = select i1 %ok0, i32 %o0, i32 0
  %s0_64 = zext nneg i32 %s0 to i64
  %p0 = getelementptr inbounds float, ptr %vals471, i64 %s0_64
  %ld0 = load float, ptr %p0, align 4
  %v0 = select i1 %ok0, float %ld0, float 0.0

  %ok1 = icmp ult i32 %o1, 471
  %s1 = select i1 %ok1, i32 %o1, i32 0
  %s1_64 = zext nneg i32 %s1 to i64
  %p1 = getelementptr inbounds float, ptr %vals471, i64 %s1_64
  %ld1 = load float, ptr %p1, align 4
  %v1 = select i1 %ok1, float %ld1, float 0.0

  %ok2 = icmp ult i32 %o2, 471
  %s2 = select i1 %ok2, i32 %o2, i32 0
  %s2_64 = zext nneg i32 %s2 to i64
  %p2 = getelementptr inbounds float, ptr %vals471, i64 %s2_64
  %ld2 = load float, ptr %p2, align 4
  %v2 = select i1 %ok2, float %ld2, float 0.0

  %ok3 = icmp ult i32 %o3, 471
  %s3 = select i1 %ok3, i32 %o3, i32 0
  %s3_64 = zext nneg i32 %s3 to i64
  %p3 = getelementptr inbounds float, ptr %vals471, i64 %s3_64
  %ld3 = load float, ptr %p3, align 4
  %v3 = select i1 %ok3, float %ld3, float 0.0

  %r0 = insertelement <4 x float> poison, float %v0, i32 0
  %r1 = insertelement <4 x float> %r0, float %v1, i32 1
  %r2 = insertelement <4 x float> %r1, float %v2, i32 2
  %r3 = insertelement <4 x float> %r2, float %v3, i32 3
  ret <4 x float> %r3
}

; Evaluate interleaved (lambda, value) pairs with linear interpolation matching pbrt-v4
define dso_local float @pbrt_piecewise_linear_eval(ptr readonly captures(none) %pairs, i32 %nfloats, float %lambda) nounwind memory(read) {
entry:
  %bad_p = icmp eq ptr %pairs, null
  %bad_n = icmp slt i32 %nfloats, 2
  %bad_l = fcmp uno float %lambda, %lambda
  %b0 = or i1 %bad_p, %bad_n
  %bad = or i1 %b0, %bad_l
  br i1 %bad, label %ret0, label %chk_bounds
ret0:
  ret float 0.0
chk_bounds:
  %npairs = lshr i32 %nfloats, 1
  %lmin = load float, ptr %pairs, align 4
  %last_i = sub i32 %npairs, 1
  %last_off = shl i32 %last_i, 1
  %last_64 = zext i32 %last_off to i64
  %lmax_p = getelementptr float, ptr %pairs, i64 %last_64
  %lmax = load float, ptr %lmax_p, align 4
  %lt_min = fcmp ult float %lambda, %lmin
  %gt_max = fcmp ugt float %lambda, %lmax
  %oob = or i1 %lt_min, %gt_max
  br i1 %oob, label %ret0, label %chk_single
chk_single:
  %is_one = icmp eq i32 %npairs, 1
  br i1 %is_one, label %ret_single, label %bsearch
ret_single:
  %vp1 = getelementptr float, ptr %pairs, i64 1
  %v_only = load float, ptr %vp1, align 4
  ret float %v_only
bsearch:
  br label %bs_loop
bs_loop:
  %sz = phi i32 [ %npairs, %bsearch ], [ %sz_n, %bs_step ]
  %first = phi i32 [ 0, %bsearch ], [ %first_n, %bs_step ]
  %more = icmp sgt i32 %sz, 0
  br i1 %more, label %bs_step, label %interp
bs_step:
  %half = lshr i32 %sz, 1
  %mid = add i32 %first, %half
  %m2 = shl i32 %mid, 1
  %m64 = zext i32 %m2 to i64
  %mp = getelementptr float, ptr %pairs, i64 %m64
  %ml = load float, ptr %mp, align 4
  %le = fcmp ole float %ml, %lambda
  %mid1 = add i32 %mid, 1
  %rem = sub i32 %sz, %half
  %rem1 = sub i32 %rem, 1
  %first_n = select i1 %le, i32 %mid1, i32 %first
  %sz_n = select i1 %le, i32 %rem1, i32 %half
  br label %bs_loop
interp:
  %o0 = sub i32 %first, 1
  %c0 = icmp slt i32 %o0, 0
  %o1 = select i1 %c0, i32 0, i32 %o0
  %max_o = sub i32 %npairs, 2
  %c1 = icmp sgt i32 %o1, %max_o
  %o = select i1 %c1, i32 %max_o, i32 %o1
  %i0 = shl i32 %o, 1
  %i0_64 = zext i32 %i0 to i64
  %p_l0 = getelementptr float, ptr %pairs, i64 %i0_64
  %i1_64 = add i64 %i0_64, 1
  %p_v0 = getelementptr float, ptr %pairs, i64 %i1_64
  %i2_64 = add i64 %i0_64, 2
  %p_l1 = getelementptr float, ptr %pairs, i64 %i2_64
  %i3_64 = add i64 %i0_64, 3
  %p_v1 = getelementptr float, ptr %pairs, i64 %i3_64
  %lam0 = load float, ptr %p_l0, align 4
  %val0 = load float, ptr %p_v0, align 4
  %lam1 = load float, ptr %p_l1, align 4
  %val1 = load float, ptr %p_v1, align 4
  %num = fsub float %lambda, %lam0
  %den = fsub float %lam1, %lam0
  %den_z = fcmp ueq float %den, 0.0
  br i1 %den_z, label %ret_v0, label %do_lerp
ret_v0:
  ret float %val0
do_lerp:
  %t = fdiv float %num, %den
  %res = call float @lml_lerpf(float %t, float %val0, float %val1)
  ret float %res
}

; ============================================================================
; SampledWavelengths (Visible importance sampling + CIE XYZ / Y conversion)
; ============================================================================

; FP32 CPU visible sampling. As in the C port, use the fdlibm reductions
; for log1p and expm1 and the Arm expf cubic (see c/LICENSES). These kernels
; are bounded by the wavelength range, not replacements for general libm.
define internal float @visible_log1p(float %arg) nounwind memory(none) {
entry:
  %small = fcmp olt float %arg, 0x3FDA8279A0000000
  br i1 %small, label %series, label %reduce
reduce:
  ; Reduce 1 + arg = 2^k (1 + f) about sqrt(2), keeping its rounding error.
  %u = fadd float 1.0, %arg
  %big = fcmp oge float %u, 2.0
  %d0 = fsub float %u, %arg
  %e0 = fsub float 1.0, %d0
  %d1 = fsub float %u, 1.0
  %e1 = fsub float %arg, %d1
  %lost = select i1 %big, float %e0, float %e1
  %correction = fdiv float %lost, %u
  %bits = bitcast float %u to i32
  %frac = and i32 %bits, 8388607
  %upper = icmp uge i32 %frac, 3474679
  %bias = select i1 %upper, i32 126, i32 127
  %exp = lshr i32 %bits, 23
  %power = sub i32 %exp, %bias
  %kf = sitofp i32 %power to float
  %shifted = shl i32 %bias, 23
  %mb = or i32 %frac, %shifted
  %m = bitcast i32 %mb to float
  %red = fsub float %m, 1.0
  br label %series
series:
  %k = phi float [ 0.0, %entry ], [ %kf, %reduce ]
  %err = phi float [ 0.0, %entry ], [ %correction, %reduce ]
  %f = phi float [ %arg, %entry ], [ %red, %reduce ]
  %den = fadd float 2.0, %f
  %s = fdiv float %f, %den
  %q = fmul float %s, %s
  %half = fmul float 0.5, %f
  %h = fmul float %half, %f
  %m0 = fmul float %q, 0x3FC2F112E0000000
  %p0 = fadd float 0x3FC39A09E0000000, %m0
  %m1 = fmul float %q, %p0
  %p1 = fadd float 0x3FC74664A0000000, %m1
  %m2 = fmul float %q, %p1
  %p2 = fadd float 0x3FCC71C520000000, %m2
  %m3 = fmul float %q, %p2
  %p3 = fadd float 0x3FD24924A0000000, %m3
  %m4 = fmul float %q, %p3
  %p4 = fadd float 0x3FD99999A0000000, %m4
  %m5 = fmul float %q, %p4
  %p5 = fadd float 0x3FE5555560000000, %m5
  %poly = fmul float %q, %p5
  %hs = fadd float %h, %poly
  %t = fmul float %s, %hs
  %lo = fmul float %k, 0x3EE2FEFA20000000
  %high = fmul float %k, 0x3FE62E3000000000
  %c = fadd float %lo, %err
  %tail = fadd float %t, %c
  %d = fsub float %h, %tail
  %diff = fsub float %d, %f
  %l = fsub float %high, %diff
  ret float %l
}

; 2^(j/32) used only by the binary64 range reduction inside expf.
@visible_exp_scale = private unnamed_addr constant [32 x double] [
  double 0x3FF0000000000000, double 0x3FF059B0D3158574, double 0x3FF0B5586CF9890F, double 0x3FF11301D0125B51,
  double 0x3FF172B83C7D517B, double 0x3FF1D4873168B9AA, double 0x3FF2387A6E756238, double 0x3FF29E9DF51FDEE1,
  double 0x3FF306FE0A31B715, double 0x3FF371A7373AA9CB, double 0x3FF3DEA64C123422, double 0x3FF44E086061892D,
  double 0x3FF4BFDAD5362A27, double 0x3FF5342B569D4F82, double 0x3FF5AB07DD485429, double 0x3FF6247EB03A5585,
  double 0x3FF6A09E667F3BCD, double 0x3FF71F75E8EC5F74, double 0x3FF7A11473EB0187, double 0x3FF82589994CCE13,
  double 0x3FF8ACE5422AA0DB, double 0x3FF93737B0CDC5E5, double 0x3FF9C49182A3F090, double 0x3FFA5503B23E255D,
  double 0x3FFAE89F995AD3AD, double 0x3FFB7F76F2FB5E47, double 0x3FFC199BDD85529C, double 0x3FFCB720DCEF9069,
  double 0x3FFD5818DCFBA487, double 0x3FFDFC97337B9B5F, double 0x3FFEA4AFA2A490DA, double 0x3FFF50765B6E4540
], align 64

define internal float @visible_cosh(float %arg) nounwind memory(none) {
entry:
  %x = call float @llvm.fabs.f32(float %arg)
  %small = fcmp olt float %x, 0x3FD62E4300000000
  br i1 %small, label %expm1, label %exp
expm1:
  %half = fmul float %x, 0.5
  %q = fmul float %x, %half
  %m0 = fmul float %q, 0xBE8AFDB760000000
  %p0 = fadd float 0x3ED0CFCA80000000, %m0
  %m1 = fmul float %q, %p0
  %p1 = fadd float 0xBF14CE19C0000000, %m1
  %m2 = fmul float %q, %p1
  %p2 = fadd float 0x3F5A01A020000000, %m2
  %m3 = fmul float %q, %p2
  %p3 = fadd float 0xBFA1111120000000, %m3
  %poly = fmul float %q, %p3
  %r = fadd float 1.0, %poly
  %rh = fmul float %r, %half
  %t = fsub float 3.0, %rh
  %xt = fmul float %x, %t
  %den = fsub float 6.0, %xt
  %num = fsub float %r, %t
  %rat = fdiv float %num, %den
  %e = fmul float %q, %rat
  %xe = fmul float %x, %e
  %d = fsub float %xe, %q
  %m = fsub float %x, %d
  %p = fadd float 1.0, %m
  %twice = fadd float %p, %p
  %mm = fmul float %m, %m
  %quot = fdiv float %mm, %twice
  %near = fadd float 1.0, %quot
  ret float %near
exp:
  ; The PDF's support test bounds x by 2.1024, hence 16 <= i <= 97.
  %xd = fpext float %x to double
  %z = fmul double %xd, 0x40471547652B82FE
  %round = fadd double %z, 0.5
  %i = fptoui double %round to i32
  %id = uitofp i32 %i to double
  %zi = fsub double %z, %id
  %rem = fmul double %zi, 0.03125
  %rr = fmul double %rem, %rem
  %a = call double @llvm.fma.f64(double 0x3FAC6AF84B912394, double %rem, double 0x3FCEBFCE50FAC4F3)
  %b = call double @llvm.fma.f64(double 0x3FE62E42FF0C52D6, double %rem, double 1.0)
  %fit = call double @llvm.fma.f64(double %a, double %rr, double %b)
  %index = and i32 %i, 31
  %power = lshr i32 %i, 5
  %ip = shl i32 1, %power
  %pow2 = uitofp i32 %ip to double
  %ptr = getelementptr [32 x double], ptr @visible_exp_scale, i32 0, i32 %index
  %factor = load double, ptr %ptr, align 8
  %scale = fmul double %factor, %pow2
  %value = fmul double %scale, %fit
  %ef = fptrunc double %value to float
  %positive = fmul float 0.5, %ef
  %negative = fdiv float 0.5, %ef
  %far = fadd float %positive, %negative
  ret float %far
}

; v4 SampleVisibleWavelengths. Use the FP32 atanh identity
; sign(x) * log1p(2a/(1-a))/2, a=abs(x). For a < 1/2 form the
; correction 2a*a/(1-a) separately so 1+a cannot round away a small x.
define dso_local float @pbrt_sample_visible_wavelength(float %u) nounwind memory(none) {
entry:
  %x = call float @llvm.fma.f32(float 0xBFFD3D72C0000000, float %u, float 0x3FEB6BCFE0000000)
  %a = call float @llvm.fabs.f32(float %x)
  %twice = fadd float %a, %a
  %den = fsub float 1.0, %a
  %small = fcmp olt float %a, 0.5
  %corr = fmul float %twice, %a
  %num = select i1 %small, float %corr, float %twice
  %base = select i1 %small, float %twice, float 0.0
  %q = fdiv float %num, %den
  %arg = fadd float %base, %q
  %l = call float @visible_log1p(float %arg)
  %half = fmul float %l, 0.5
  %ath = call float @llvm.copysign.f32(float %half, float %x)
  %lambda = call float @llvm.fma.f32(float 0xC0615C71C0000000, float %ath, float 538.0)
  ret float %lambda
}

define dso_local float @pbrt_visible_wavelength_pdf(float %lambda) nounwind memory(none) {
entry:
  %lt = fcmp ult float %lambda, 360.0
  %gt = fcmp ogt float %lambda, 830.0
  %oob = or i1 %lt, %gt
  br i1 %oob, label %ret0, label %compute
ret0:
  ret float 0.0
compute:
  %d = fsub float %lambda, 538.0
  %arg = fmul float 0x3F7D7DBF40000000, %d
  %ch = call float @visible_cosh(float %arg)
  %ch2 = fmul float %ch, %ch
  %res = fdiv float 0x3F70232F20000000, %ch2 ; 0.0039398042 / cosh^2(...)
  ret float %res
}

; SampledWavelengths::SampleVisible wraps only up > 1. At exactly 1,
; FP32 can put the sampled wavelength just beyond 830 nm. Evaluate the
; PDF from the actual rounded wavelength, including the support test.
define dso_local %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u) nounwind memory(none) {
entry:
  br label %lane
lane:
  %i = phi i32 [ 0, %entry ], [ %next, %lane ]
  %lv = phi <4 x float> [ poison, %entry ], [ %lams, %lane ]
  %pv = phi <4 x float> [ poison, %entry ], [ %pdfs, %lane ]
  %f = uitofp i32 %i to float
  %offset = fmul float %f, 0.25
  %up = fadd float %u, %offset
  %wrap = fcmp ogt float %up, 1.0
  %reduced = fsub float %up, 1.0
  %s = select i1 %wrap, float %reduced, float %up
  %lam = call float @pbrt_sample_visible_wavelength(float %s)
  %pdf = call float @pbrt_visible_wavelength_pdf(float %lam)
  %lams = insertelement <4 x float> %lv, float %lam, i32 %i
  %pdfs = insertelement <4 x float> %pv, float %pdf, i32 %i
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, 4
  br i1 %more, label %lane, label %done
done:
  %r0 = insertvalue %struct.SampledWavelengths poison, <4 x float> %lams, 0
  %r1 = insertvalue %struct.SampledWavelengths %r0, <4 x float> %pdfs, 1
  ret %struct.SampledWavelengths %r1
}

; SampledWavelengths::TerminateSecondary() (v4/src/pbrt/util/spectrum.h:313-320)
define dso_local %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths %swl) nounwind memory(none) {
entry:
  %pdfs = extractvalue %struct.SampledWavelengths %swl, 1
  %p1 = extractelement <4 x float> %pdfs, i32 1
  %p2 = extractelement <4 x float> %pdfs, i32 2
  %p3 = extractelement <4 x float> %pdfs, i32 3
  %z1 = fcmp oeq float %p1, 0.0
  %z2 = fcmp oeq float %p2, 0.0
  %z3 = fcmp oeq float %p3, 0.0
  %z12 = and i1 %z1, %z2
  %already = and i1 %z12, %z3
  br i1 %already, label %ret_same, label %do_term
do_term:
  %p0 = extractelement <4 x float> %pdfs, i32 0
  %p0_q = fmul float %p0, 0.25
  %new_pdfs = insertelement <4 x float> zeroinitializer, float %p0_q, i32 0
  %res = insertvalue %struct.SampledWavelengths %swl, <4 x float> %new_pdfs, 1
  ret %struct.SampledWavelengths %res
ret_same:
  ret %struct.SampledWavelengths %swl
}

define dso_local void @pbrt_swl_terminate_secondary_ptr(ptr captures(none) %swl_p) nounwind {
entry:
  %pdf_p = getelementptr inbounds %struct.SampledWavelengths, ptr %swl_p, i64 0, i32 1
  %pdfs = load <4 x float>, ptr %pdf_p, align 16
  %p1 = extractelement <4 x float> %pdfs, i32 1
  %p2 = extractelement <4 x float> %pdfs, i32 2
  %p3 = extractelement <4 x float> %pdfs, i32 3
  %z1 = fcmp oeq float %p1, 0.0
  %z2 = fcmp oeq float %p2, 0.0
  %z3 = fcmp oeq float %p3, 0.0
  %z12 = and i1 %z1, %z2
  %already = and i1 %z12, %z3
  br i1 %already, label %done, label %do_term
do_term:
  %p0 = extractelement <4 x float> %pdfs, i32 0
  %p0_q = fmul float %p0, 0.25
  %new_pdfs = insertelement <4 x float> zeroinitializer, float %p0_q, i32 0
  store <4 x float> %new_pdfs, ptr %pdf_p, align 16
  br label %done
done:
  ret void
}

; Vectorized 4-lane [472 x <4 x float>] sensor/CIE LUT sum (4 vmovaps + 3 vfmadd)
define internal <4 x float> @swl_to_lut_sum4(ptr noalias captures(none) %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl) alwaysinline nounwind memory(read) {
entry:
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %pdfs = extractvalue %struct.SampledWavelengths %swl, 1

  ; SIMD 4-wide wavelength rounding -> 4 integer indices in [0, 470] (or OOB -> sentinel 471 = 0)
  %l5 = fadd <4 x float> %lams, <float 0.5, float 0.5, float 0.5, float 0.5>
  %ge_lo = fcmp oge <4 x float> %l5, <float 359.0, float 359.0, float 359.0, float 359.0>
  %c0 = select <4 x i1> %ge_lo, <4 x float> %l5, <4 x float> <float 359.0, float 359.0, float 359.0, float 359.0>
  %le_hi = fcmp ole <4 x float> %c0, <float 832.0, float 832.0, float 832.0, float 832.0>
  %c1 = select <4 x i1> %le_hi, <4 x float> %c0, <4 x float> <float 832.0, float 832.0, float 832.0, float 832.0>
  %lf = call <4 x float> @llvm.floor.v4f32(<4 x float> %c1)
  %li = fptosi <4 x float> %lf to <4 x i32>
  %off = sub nsw <4 x i32> %li, <i32 360, i32 360, i32 360, i32 360>

  ; Vector safe divide w = (pdf == 0) ? 0 : spec / pdf
  %pz = fcmp oeq <4 x float> %pdfs, zeroinitializer
  %wq = fdiv <4 x float> %spec, %pdfs
  %wv = select <4 x i1> %pz, <4 x float> zeroinitializer, <4 x float> %wq

  %ok = icmp ult <4 x i32> %off, <i32 471, i32 471, i32 471, i32 471>
  %idx = select <4 x i1> %ok, <4 x i32> %off, <4 x i32> <i32 471, i32 471, i32 471, i32 471>

  %i0 = extractelement <4 x i32> %idx, i32 0
  %i1 = extractelement <4 x i32> %idx, i32 1
  %i2 = extractelement <4 x i32> %idx, i32 2
  %i3 = extractelement <4 x i32> %idx, i32 3
  %i0_64 = zext nneg i32 %i0 to i64
  %i1_64 = zext nneg i32 %i1 to i64
  %i2_64 = zext nneg i32 %i2 to i64
  %i3_64 = zext nneg i32 %i3 to i64
  %p0 = getelementptr inbounds <4 x float>, ptr %lut472, i64 %i0_64
  %p1 = getelementptr inbounds <4 x float>, ptr %lut472, i64 %i1_64
  %p2 = getelementptr inbounds <4 x float>, ptr %lut472, i64 %i2_64
  %p3 = getelementptr inbounds <4 x float>, ptr %lut472, i64 %i3_64
  %xyz0 = load <4 x float>, ptr %p0, align 16
  %xyz1 = load <4 x float>, ptr %p1, align 16
  %xyz2 = load <4 x float>, ptr %p2, align 16
  %xyz3 = load <4 x float>, ptr %p3, align 16

  %w0 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> <i32 0, i32 0, i32 0, i32 0>
  %w1 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> <i32 1, i32 1, i32 1, i32 1>
  %w2 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> <i32 2, i32 2, i32 2, i32 2>
  %w3 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> <i32 3, i32 3, i32 3, i32 3>

  %s0 = fmul <4 x float> %xyz0, %w0
  %s1 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %xyz1, <4 x float> %w1, <4 x float> %s0)
  %s2 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %xyz2, <4 x float> %w2, <4 x float> %s1)
  %s3 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %xyz3, <4 x float> %w3, <4 x float> %s2)
  ret <4 x float> %s3
}

define dso_local ptr @pbrt_spectrum_cie_xyz_lut() nounwind memory(none) {
entry:
  ret ptr @g_spec_CIE_XYZ
}

; SampledSpectrum -> unscaled Sensor RGB using arbitrary [472 x <4 x float>] LUT (r_bar, g_bar, b_bar, 0)
define dso_local %struct.Vec3f @pbrt_swl_to_lut4(ptr noalias captures(none) %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl) nounwind memory(read) {
entry:
  %sum = call <4 x float> @swl_to_lut_sum4(ptr %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl)
  %scaled = fmul <4 x float> %sum, <float 0.25, float 0.25, float 0.25, float 0.25>
  %rx = extractelement <4 x float> %scaled, i32 0
  %ry = extractelement <4 x float> %scaled, i32 1
  %rz = extractelement <4 x float> %scaled, i32 2
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

; SampledSpectrum -> unscaled CIE XYZ = 0.25 * sum_i(CIE(lam_i) * safe_div(spec_i, pdf_i))
; Matches pbrt-v4 PixelSensor::ToSensorRGB (without / CIE_Y_integral, avoiding /106.856895 * 106.856895).
define dso_local %struct.Vec3f @pbrt_swl_to_xyz_unscaled(<4 x float> %spec, %struct.SampledWavelengths %swl) nounwind memory(read) {
entry:
  %sum = call <4 x float> @swl_to_lut_sum4(ptr @g_spec_CIE_XYZ, <4 x float> %spec, %struct.SampledWavelengths %swl)
  %scaled = fmul <4 x float> %sum, <float 0.25, float 0.25, float 0.25, float 0.25>
  %rx = extractelement <4 x float> %scaled, i32 0
  %ry = extractelement <4 x float> %scaled, i32 1
  %rz = extractelement <4 x float> %scaled, i32 2
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

define dso_local %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> %spec, %struct.SampledWavelengths %swl) nounwind memory(read) {
entry:
  %sum = call <4 x float> @swl_to_lut_sum4(ptr @g_spec_CIE_XYZ, <4 x float> %spec, %struct.SampledWavelengths %swl)
  ; Multiply by 0.25 / CIE_Y_integral (0x3F632A7320000000 = 0.0023395775351673365)
  %scaled = fmul <4 x float> %sum, <float 0x3F632A7320000000, float 0x3F632A7320000000, float 0x3F632A7320000000, float 0x3F632A7320000000>
  %rx = extractelement <4 x float> %scaled, i32 0
  %ry = extractelement <4 x float> %scaled, i32 1
  %rz = extractelement <4 x float> %scaled, i32 2
  %v0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %v2
}

; ============================================================================
; RGBSigmoidPolynomial (scalar + 4-wide SIMD) & RGBToSpectrumTable 3D LUT
; ============================================================================

define dso_local <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %poly, <4 x float> %lams) nounwind memory(none) {
entry:
  %c0 = extractvalue %struct.RGBSigmoidPoly %poly, 0
  %c1 = extractvalue %struct.RGBSigmoidPoly %poly, 1
  %c2 = extractvalue %struct.RGBSigmoidPoly %poly, 2
  %v0a = insertelement <4 x float> undef, float %c0, i32 0
  %vc0 = shufflevector <4 x float> %v0a, <4 x float> poison, <4 x i32> zeroinitializer
  %v1a = insertelement <4 x float> undef, float %c1, i32 0
  %vc1 = shufflevector <4 x float> %v1a, <4 x float> poison, <4 x i32> zeroinitializer
  %v2a = insertelement <4 x float> undef, float %c2, i32 0
  %vc2 = shufflevector <4 x float> %v2a, <4 x float> poison, <4 x i32> zeroinitializer
  ; x = (c0 * lam + c1) * lam + c2
  %t0 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vc0, <4 x float> %lams, <4 x float> %vc1)
  %x = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %t0, <4 x float> %lams, <4 x float> %vc2)
  ; s(x) = 0.5 + 0.5 * x / sqrt(1 + x*x)
  %opx2 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x, <4 x float> %x, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %den_sig = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %opx2)
  %hx = fmul <4 x float> %x, <float 0.5, float 0.5, float 0.5, float 0.5>
  %ratio = fdiv <4 x float> %hx, %den_sig
  %s0 = fadd <4 x float> %ratio, <float 0.5, float 0.5, float 0.5, float 0.5>
  ; Handle |x| >= 1e18 (incl. +-Inf) before x*x overflows float32: +huge -> 1.0, -huge -> 0.0
  %phi = fcmp oge <4 x float> %x, <float 0x43ABC16D60000000, float 0x43ABC16D60000000, float 0x43ABC16D60000000, float 0x43ABC16D60000000>
  %plo = fcmp ole <4 x float> %x, <float 0xC3ABC16D60000000, float 0xC3ABC16D60000000, float 0xC3ABC16D60000000, float 0xC3ABC16D60000000>
  %s1 = select <4 x i1> %phi, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, <4 x float> %s0
  %res = select <4 x i1> %plo, <4 x float> zeroinitializer, <4 x float> %s1
  ret <4 x float> %res
}

; Bake RGB albedo [0,1] -> <c0, c1, c2, 1.0> once at scene/material load time
define dso_local <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %rgb_in) nounwind memory(read) {
entry:
  %res = call <4 x float> @pbrt_rgb_albedo_bake_in_space(ptr @g_cs_srgb, %struct.Vec3f %rgb_in)
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_rgb_albedo_bake_in_space(ptr captures(none) %space, %struct.Vec3f %rgb_in) nounwind memory(read) {
entry:
  %tbl_p = getelementptr %struct.RGBColorSpace, ptr %space, i64 0, i32 7
  %tbl = load ptr, ptr %tbl_p, align 8
  %r0 = extractvalue %struct.Vec3f %rgb_in, 0
  %g0 = extractvalue %struct.Vec3f %rgb_in, 1
  %b0 = extractvalue %struct.Vec3f %rgb_in, 2
  %r = call float @pbrt_clampf(float %r0, float 0.0, float 1.0)
  %g = call float @pbrt_clampf(float %g0, float 0.0, float 1.0)
  %b = call float @pbrt_clampf(float %b0, float 0.0, float 1.0)
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %rgb)
  %c0 = extractvalue %struct.RGBSigmoidPoly %poly, 0
  %c1 = extractvalue %struct.RGBSigmoidPoly %poly, 1
  %c2 = extractvalue %struct.RGBSigmoidPoly %poly, 2
  %v0 = insertelement <4 x float> poison, float %c0, i32 0
  %v1 = insertelement <4 x float> %v0, float %c1, i32 1
  %v2 = insertelement <4 x float> %v1, float %c2, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.0, i32 3
  ret <4 x float> %v3
}

; Bake unbounded RGB [0, inf) -> <c0, c1, c2, scale> once at load time (scale=0 iff black)
define dso_local <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_in) nounwind memory(read) {
entry:
  %res = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr @g_cs_srgb, %struct.Vec3f %rgb_in)
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr captures(none) %space, %struct.Vec3f %rgb_in) nounwind memory(read) {
entry:
  %r0 = extractvalue %struct.Vec3f %rgb_in, 0
  %g0 = extractvalue %struct.Vec3f %rgb_in, 1
  %b0 = extractvalue %struct.Vec3f %rgb_in, 2
  %r = call float @pbrt_clampf(float %r0, float 0.0, float 0x46293E5940000000)
  %g = call float @pbrt_clampf(float %g0, float 0.0, float 0x46293E5940000000)
  %b = call float @pbrt_clampf(float %b0, float 0.0, float 0x46293E5940000000)
  %gt1 = fcmp ogt float %g, %r
  %m0 = select i1 %gt1, float %g, float %r
  %gt2 = fcmp ogt float %b, %m0
  %m = select i1 %gt2, float %b, float %m0
  %is_z = fcmp ule float %m, 0.0
  br i1 %is_z, label %ret0, label %lift
ret0:
  ret <4 x float> zeroinitializer
lift:
  %sc = fmul float 2.0, %m
  ; Normalize each RGB channel as in RGBUnboundedSpectrum, without a rounded reciprocal.
  %rs = fdiv float %r, %sc
  %gs = fdiv float %g, %sc
  %bs = fdiv float %b, %sc
  %rgb_n = call %struct.Vec3f @pbrt_vec3_make(float %rs, float %gs, float %bs)
  %tbl_p = getelementptr %struct.RGBColorSpace, ptr %space, i64 0, i32 7
  %tbl = load ptr, ptr %tbl_p, align 8
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %rgb_n)
  %c0 = extractvalue %struct.RGBSigmoidPoly %poly, 0
  %c1 = extractvalue %struct.RGBSigmoidPoly %poly, 1
  %c2 = extractvalue %struct.RGBSigmoidPoly %poly, 2
  %v0 = insertelement <4 x float> poison, float %c0, i32 0
  %v1 = insertelement <4 x float> %v0, float %c1, i32 1
  %v2 = insertelement <4 x float> %v1, float %c2, i32 2
  %v3 = insertelement <4 x float> %v2, float %sc, i32 3
  ret <4 x float> %v3
}

; Fast evaluation of baked <c0, c1, c2, scale> at 4 wavelengths (ZERO 9.4 MiB LUT access!)
define dso_local <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly4, <4 x float> %lams) nounwind memory(none) {
entry:
  %sc = extractelement <4 x float> %poly4, i32 3
  %z = fcmp ole float %sc, 0.0
  br i1 %z, label %ret0, label %chk_const
ret0:
  ret <4 x float> zeroinitializer
chk_const:
  %c0_s = extractelement <4 x float> %poly4, i32 0
  %c1_s = extractelement <4 x float> %poly4, i32 1
  %c2_s = extractelement <4 x float> %poly4, i32 2
  %z0 = fcmp oeq float %c0_s, 0.0
  %z1 = fcmp oeq float %c1_s, 0.0
  %z2 = fcmp oeq float %c2_s, 0.0
  %z01 = and i1 %z0, %z1
  %is_half = and i1 %z01, %z2
  br i1 %is_half, label %ret_half, label %eval
ret_half:
  %half_sc = fmul float %sc, 0.5
  %vh0 = insertelement <4 x float> poison, float %half_sc, i32 0
  %vh = shufflevector <4 x float> %vh0, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %vh
eval:
  %vc0 = shufflevector <4 x float> %poly4, <4 x float> poison, <4 x i32> zeroinitializer
  %vc1 = shufflevector <4 x float> %poly4, <4 x float> poison, <4 x i32> <i32 1, i32 1, i32 1, i32 1>
  %vc2 = shufflevector <4 x float> %poly4, <4 x float> poison, <4 x i32> <i32 2, i32 2, i32 2, i32 2>
  %vsc = shufflevector <4 x float> %poly4, <4 x float> poison, <4 x i32> <i32 3, i32 3, i32 3, i32 3>
  %t0 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vc0, <4 x float> %lams, <4 x float> %vc1)
  %x = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %t0, <4 x float> %lams, <4 x float> %vc2)
  %opx2 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x, <4 x float> %x, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %den_sig = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %opx2)
  %hx = fmul <4 x float> %x, <float 0.5, float 0.5, float 0.5, float 0.5>
  %ratio = fdiv <4 x float> %hx, %den_sig
  %s0 = fadd <4 x float> %ratio, <float 0.5, float 0.5, float 0.5, float 0.5>
  %phi = fcmp oge <4 x float> %x, <float 0x43ABC16D60000000, float 0x43ABC16D60000000, float 0x43ABC16D60000000, float 0x43ABC16D60000000>
  %plo = fcmp ole <4 x float> %x, <float 0xC3ABC16D60000000, float 0xC3ABC16D60000000, float 0xC3ABC16D60000000, float 0xC3ABC16D60000000>
  %s1 = select <4 x i1> %phi, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, <4 x float> %s0
  %s2 = select <4 x i1> %plo, <4 x float> zeroinitializer, <4 x float> %s1
  %res = fmul <4 x float> %s2, %vsc
  ret <4 x float> %res
}

; Fast evaluation of baked illuminant <c0, c1, c2, scale> times the source white.
define dso_local <4 x float> @pbrt_rgb_poly4_illum_eval(<4 x float> %poly4, <4 x float> %lams) nounwind memory(read) {
entry:
  %res = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr @g_cs_srgb, <4 x float> %poly4, <4 x float> %lams)
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr captures(none) %space, <4 x float> %poly4, <4 x float> %lams) nounwind memory(read) {
entry:
  %base = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly4, <4 x float> %lams)
  %il_p = getelementptr %struct.RGBColorSpace, ptr %space, i64 0, i32 6
  %il = load ptr, ptr %il_p, align 8
  %vil = call <4 x float> @pbrt_densely_sampled_eval4(ptr %il, <4 x float> %lams)
  %res = fmul <4 x float> %base, %vil
  ret <4 x float> %res
}

; Evaluate RGBToSpectrumTable binary blob ([i32 res=64, float scale[64], float data[3][64][64][64][3]])
define dso_local %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr readonly captures(none) %table_bin, %struct.Vec3f %rgb) nounwind memory(read) {
entry:
  %r0 = extractvalue %struct.Vec3f %rgb, 0
  %g0 = extractvalue %struct.Vec3f %rgb, 1
  %b0 = extractvalue %struct.Vec3f %rgb, 2
  %r = call float @pbrt_clampf(float %r0, float 0.0, float 1.0)
  %g = call float @pbrt_clampf(float %g0, float 0.0, float 1.0)
  %b = call float @pbrt_clampf(float %b0, float 0.0, float 1.0)
  %eq_rg = fcmp oeq float %r, %g
  %eq_gb = fcmp oeq float %g, %b
  %is_gray = and i1 %eq_rg, %eq_gb
  br i1 %is_gray, label %gray_fast, label %chk_tbl
gray_fast:
  ; Constant spectrum: c0 = 0, c1 = 0, c2 = (r - 0.5) / sqrt(r * (1 - r))
  %is_r0 = fcmp ole float %r, 0.0
  %is_r1 = fcmp oge float %r, 1.0
  %r_ext = or i1 %is_r0, %is_r1
  br i1 %r_ext, label %gray_ext, label %gray_mid
gray_ext:
  %c2_ext = select i1 %is_r0, float 0xFFF0000000000000, float 0x7FF0000000000000
  br label %gray_ret
gray_mid:
  %omr = fsub float 1.0, %r
  %rm = fmul float %r, %omr
  %den = call float @llvm.sqrt.f32(float %rm)
  %num = fsub float %r, 0.5
  %c2_mid = fdiv float %num, %den
  br label %gray_ret
gray_ret:
  %c2_g = phi float [ %c2_ext, %gray_ext ], [ %c2_mid, %gray_mid ]
  %g0p = insertvalue %struct.RGBSigmoidPoly poison, float 0.0, 0
  %g1p = insertvalue %struct.RGBSigmoidPoly %g0p, float 0.0, 1
  %g2p = insertvalue %struct.RGBSigmoidPoly %g1p, float %c2_g, 2
  ret %struct.RGBSigmoidPoly %g2p

chk_tbl:
  %tbl_null = icmp eq ptr %table_bin, null
  br i1 %tbl_null, label %ret_black, label %lookup
ret_black:
  %bk0 = insertvalue %struct.RGBSigmoidPoly poison, float 0.0, 0
  %bk1 = insertvalue %struct.RGBSigmoidPoly %bk0, float 0.0, 1
  %bk2 = insertvalue %struct.RGBSigmoidPoly %bk1, float 0xFFF0000000000000, 2
  ret %struct.RGBSigmoidPoly %bk2

lookup:
  %res32 = load i32, ptr %table_bin, align 4
  %bad_res = icmp slt i32 %res32, 2
  br i1 %bad_res, label %ret_black, label %lookup_ok
lookup_ok:
  %scale_p = getelementptr i8, ptr %table_bin, i64 4
  %res64 = sext i32 %res32 to i64
  %sc_bytes = shl i64 %res64, 2
  %data_off = add i64 4, %sc_bytes
  %data_p = getelementptr i8, ptr %table_bin, i64 %data_off
  ; The CPU reference selects the last maximum in a tie.
  %g_ge_r = fcmp oge float %g, %r
  %max0 = select i1 %g_ge_r, i32 1, i32 0
  %max0_v = select i1 %g_ge_r, float %g, float %r
  %b_ge_m = fcmp oge float %b, %max0_v
  %maxc = select i1 %b_ge_m, i32 2, i32 %max0
  %z = select i1 %b_ge_m, float %b, float %max0_v
  %z_bad = fcmp ule float %z, 0.0
  br i1 %z_bad, label %ret_black, label %lookup_interp
lookup_interp:
  ; Cyclic components: x = rgb[(maxc+1)%3] / z, y = rgb[(maxc+2)%3] / z
  %is_m0 = icmp eq i32 %maxc, 0
  %is_m1 = icmp eq i32 %maxc, 1
  %x_raw0 = select i1 %is_m0, float %g, float %r
  %x_raw = select i1 %is_m1, float %b, float %x_raw0
  %y_raw0 = select i1 %is_m0, float %b, float %g
  %y_raw = select i1 %is_m1, float %r, float %y_raw0
  %res_m1 = sub i32 %res32, 1
  %res_m1f = sitofp i32 %res_m1 to float
  %x_num = fmul float %x_raw, %res_m1f
  %y_num = fmul float %y_raw, %res_m1f
  %x_sc = fdiv float %x_num, %z
  %y_sc = fdiv float %y_num, %z
  %xf = call float @llvm.floor.f32(float %x_sc)
  %yf = call float @llvm.floor.f32(float %y_sc)
  %xi0 = fptosi float %xf to i32
  %yi0 = fptosi float %yf to i32
  %res_m2 = sub i32 %res32, 2
  %xi_hi = icmp sgt i32 %xi0, %res_m2
  %xi_lo = icmp slt i32 %xi0, 0
  %xi1 = select i1 %xi_hi, i32 %res_m2, i32 %xi0
  %xi = select i1 %xi_lo, i32 0, i32 %xi1
  %yi_hi = icmp sgt i32 %yi0, %res_m2
  %yi_lo = icmp slt i32 %yi0, 0
  %yi1 = select i1 %yi_hi, i32 %res_m2, i32 %yi0
  %yi = select i1 %yi_lo, i32 0, i32 %yi1
  ; lml_find_interval uses <=. RGBToSpectrumTable uses < at exact knots.
  %candidate = call i32 @pbrt_find_interval_f32(ptr %scale_p, i32 %res32, float %z)
  %knot_p = getelementptr float, ptr %scale_p, i32 %candidate
  %knot = load float, ptr %knot_p, align 4
  %equal = fcmp oeq float %knot, %z
  %has_prev = icmp sgt i32 %candidate, 0
  %use_prev = and i1 %equal, %has_prev
  %prev = sub i32 %candidate, 1
  %zi = select i1 %use_prev, i32 %prev, i32 %candidate
  %xif = sitofp i32 %xi to float
  %yif = sitofp i32 %yi to float
  %dx = fsub float %x_sc, %xif
  %dy = fsub float %y_sc, %yif
  %zi64 = sext i32 %zi to i64
  %z0p = getelementptr float, ptr %scale_p, i64 %zi64
  %z1p = getelementptr float, ptr %z0p, i64 1
  %zs0 = load float, ptr %z0p, align 4
  %zs1 = load float, ptr %z1p, align 4
  %dz_num = fsub float %z, %zs0
  %dz_den = fsub float %zs1, %zs0
  %dz = fdiv float %dz_num, %dz_den
  ; Base index in data[maxc][zi][yi][xi][0..2]
  %mc64 = sext i32 %maxc to i64
  %yi64 = sext i32 %yi to i64
  %xi64 = sext i32 %xi to i64
  %s_y = mul i64 %res64, 3
  %s_z = mul i64 %res64, %s_y
  %s_m = mul i64 %res64, %s_z
  %o_m = mul i64 %mc64, %s_m
  %o_z = mul i64 %zi64, %s_z
  %o_y = mul i64 %yi64, %s_y
  %o_x = mul i64 %xi64, 3
  %o01 = add i64 %o_m, %o_z
  %o23 = add i64 %o_y, %o_x
  %base = add i64 %o01, %o23
  %omx = fsub float 1.0, %dx
  %omy = fsub float 1.0, %dy
  %omz = fsub float 1.0, %dz
  ; SIMD <4 x float> trilinear interpolation (loads 8 contiguous 3-float entries cleanly;
  ; note last table entry [2][63][63][63] is accessed via base+s_z+s_y+3 where max idx <= res-2,
  ; so reading <3 x float> is 100% in-bounds for every cell in the table!)
  %o000 = add i64 %base, 0
  %o100 = add i64 %base, 3
  %o010 = add i64 %base, %s_y
  %o110 = add i64 %o100, %s_y
  %o001 = add i64 %base, %s_z
  %o101 = add i64 %o100, %s_z
  %o011 = add i64 %o010, %s_z
  %o111 = add i64 %o110, %s_z
  %p000 = getelementptr float, ptr %data_p, i64 %o000
  %p100 = getelementptr float, ptr %data_p, i64 %o100
  %p010 = getelementptr float, ptr %data_p, i64 %o010
  %p110 = getelementptr float, ptr %data_p, i64 %o110
  %p001 = getelementptr float, ptr %data_p, i64 %o001
  %p101 = getelementptr float, ptr %data_p, i64 %o101
  %p011 = getelementptr float, ptr %data_p, i64 %o011
  %p111 = getelementptr float, ptr %data_p, i64 %o111
  %v000 = load <3 x float>, ptr %p000, align 4
  %v100 = load <3 x float>, ptr %p100, align 4
  %v010 = load <3 x float>, ptr %p010, align 4
  %v110 = load <3 x float>, ptr %p110, align 4
  %v001 = load <3 x float>, ptr %p001, align 4
  %v101 = load <3 x float>, ptr %p101, align 4
  %v011 = load <3 x float>, ptr %p011, align 4
  %v111 = load <3 x float>, ptr %p111, align 4
  %dxa = insertelement <3 x float> poison, float %dx, i32 0
  %vdx = shufflevector <3 x float> %dxa, <3 x float> poison, <3 x i32> zeroinitializer
  %omxa = insertelement <3 x float> poison, float %omx, i32 0
  %vomx = shufflevector <3 x float> %omxa, <3 x float> poison, <3 x i32> zeroinitializer
  %dya = insertelement <3 x float> poison, float %dy, i32 0
  %vdy = shufflevector <3 x float> %dya, <3 x float> poison, <3 x i32> zeroinitializer
  %omya = insertelement <3 x float> poison, float %omy, i32 0
  %vomy = shufflevector <3 x float> %omya, <3 x float> poison, <3 x i32> zeroinitializer
  %dza = insertelement <3 x float> poison, float %dz, i32 0
  %vdz = shufflevector <3 x float> %dza, <3 x float> poison, <3 x i32> zeroinitializer
  %omza = insertelement <3 x float> poison, float %omz, i32 0
  %vomz = shufflevector <3 x float> %omza, <3 x float> poison, <3 x i32> zeroinitializer
  ; Lerp rounds t*b, then fuses (1-t)*a on the CPU reference.
  %c00_hi = fmul <3 x float> %vdx, %v100
  %c00 = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomx, <3 x float> %v000, <3 x float> %c00_hi)
  %c10_hi = fmul <3 x float> %vdx, %v110
  %c10 = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomx, <3 x float> %v010, <3 x float> %c10_hi)
  %c01_hi = fmul <3 x float> %vdx, %v101
  %c01 = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomx, <3 x float> %v001, <3 x float> %c01_hi)
  %c11_hi = fmul <3 x float> %vdx, %v111
  %c11 = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomx, <3 x float> %v011, <3 x float> %c11_hi)
  %c0y_hi = fmul <3 x float> %vdy, %c10
  %c0y = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomy, <3 x float> %c00, <3 x float> %c0y_hi)
  %c1y_hi = fmul <3 x float> %vdy, %c11
  %c1y = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomy, <3 x float> %c01, <3 x float> %c1y_hi)
  %cv_v_hi = fmul <3 x float> %vdz, %c1y
  %cv_v = call <3 x float> @llvm.fma.v3f32(<3 x float> %vomz, <3 x float> %c0y, <3 x float> %cv_v_hi)
  %rc0 = extractelement <3 x float> %cv_v, i32 0
  %rc1 = extractelement <3 x float> %cv_v, i32 1
  %rc2 = extractelement <3 x float> %cv_v, i32 2
  %rp0 = insertvalue %struct.RGBSigmoidPoly poison, float %rc0, 0
  %rp1 = insertvalue %struct.RGBSigmoidPoly %rp0, float %rc1, 1
  %rp2 = insertvalue %struct.RGBSigmoidPoly %rp1, float %rc2, 2
  ret %struct.RGBSigmoidPoly %rp2
}

; ============================================================================
; sRGB Transfer Function
; ============================================================================



; ============================================================================
; RGBColorSpace Initialization (sRGB, DCI-P3, Rec2020, ACES2065-1)
; ============================================================================

define internal %struct.Vec3f @xyz_from_xy(%struct.Vec2f %xy) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec2f %xy, 0
  %y = extractvalue %struct.Vec2f %xy, 1
  %y_z = fcmp ueq float %y, 0.0
  br i1 %y_z, label %ret_z, label %ok
ret_z:
  %rz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  ret %struct.Vec3f %rz
ok:
  %X = fdiv float %x, %y
  %s = fadd float %x, %y
  %z0 = fsub float 1.0, %s
  %Z = fdiv float %z0, %y
  %r = call %struct.Vec3f @pbrt_vec3_make(float %X, float 1.0, float %Z)
  ret %struct.Vec3f %r
}

declare i32 @lml_color_matrices(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr, ptr)

define dso_local void @pbrt_colorspace_init(ptr %cs, %struct.Vec2f %r_xy, %struct.Vec2f %g_xy, %struct.Vec2f %b_xy, ptr %illum_name, ptr %rgb2spec_bin) nounwind {
entry:
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %xyz_from_rgb = alloca %struct.SquareMatrix3, align 4
  %rgb_from_xyz = alloca %struct.SquareMatrix3, align 4
  store i32 0, ptr %nf, align 4
  store i32 0, ptr %norm, align 4
  %cs_null = icmp eq ptr %cs, null
  %in_null = icmp eq ptr %illum_name, null
  %bad_in = or i1 %cs_null, %in_null
  br i1 %bad_in, label %ret_fail, label %find_spec
find_spec:
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %illum_name, ptr %nf, ptr %norm)
  %nfloats = load i32, ptr %nf, align 4
  %do_norm = load i32, ptr %norm, align 4
  %no_pairs = icmp eq ptr %pairs, null
  %too_few = icmp slt i32 %nfloats, 2
  %bad_spec = or i1 %no_pairs, %too_few
  br i1 %bad_spec, label %ret_fail, label %alloc_illum
alloc_illum:
  ; Build 471-entry DenselySampled illuminant (360..830nm) + compute SpectrumToXYZ(illuminant)
  %illum471 = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([471 x float], ptr null, i32 1) to i64)) ; 471 * sizeof(float)
  %oom = icmp eq ptr %illum471, null
  br i1 %oom, label %ret_fail, label %y_loop
y_loop:
  %yi = phi i32 [ 0, %alloc_illum ], [ %yi1, %y_loop ]
  %ysum = phi float [ 0.0, %alloc_illum ], [ %ysum1, %y_loop ]
  %lam_i = add i32 %yi, 360
  %lam_f = sitofp i32 %lam_i to float
  %val = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lam_f)
  %yi64 = sext i32 %yi to i64
  %ip = getelementptr float, ptr %illum471, i64 %yi64
  store float %val, ptr %ip, align 4
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %yi64
  %cy = load float, ptr %cyp, align 4
  %ysum1 = call float @llvm.fmuladd.f32(float %val, float %cy, float %ysum)
  %yi1 = add i32 %yi, 1
  %ymore = icmp slt i32 %yi1, 471
  br i1 %ymore, label %y_loop, label %scale_illum
scale_illum:
  %need_n0 = icmp ne i32 %do_norm, 0
  %ysum_pos = fcmp ogt float %ysum1, 0.0
  %need_n = and i1 %need_n0, %ysum_pos
  %scale_n = fdiv float 0x405AB6D760000000, %ysum1 ; CIE_Y_integral / sum(I * CIE_Y)
  %sc = select i1 %need_n, float %scale_n, float 1.0
  br label %xyz_loop
xyz_loop:
  %xi = phi i32 [ 0, %scale_illum ], [ %xi1, %xyz_loop ]
  %wx = phi float [ 0.0, %scale_illum ], [ %wx1, %xyz_loop ]
  %wy = phi float [ 0.0, %scale_illum ], [ %wy1, %xyz_loop ]
  %wz = phi float [ 0.0, %scale_illum ], [ %wz1, %xyz_loop ]
  %xi64 = sext i32 %xi to i64
  %ip2 = getelementptr float, ptr %illum471, i64 %xi64
  %v0 = load float, ptr %ip2, align 4
  %v = fmul float %v0, %sc
  store float %v, ptr %ip2, align 4
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %xi64
  %cyp2 = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %xi64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %xi64
  %cxv = load float, ptr %cxp, align 4
  %cyv = load float, ptr %cyp2, align 4
  %czv = load float, ptr %czp, align 4
  %wx1 = call float @llvm.fmuladd.f32(float %v, float %cxv, float %wx)
  %wy1 = call float @llvm.fmuladd.f32(float %v, float %cyv, float %wy)
  %wz1 = call float @llvm.fmuladd.f32(float %v, float %czv, float %wz)
  %xi1 = add i32 %xi, 1
  %xmore = icmp slt i32 %xi1, 471
  br i1 %xmore, label %xyz_loop, label %build_mats
build_mats:
  %Wx = fdiv float %wx1, 0x405AB6D760000000
  %Wy = fdiv float %wy1, 0x405AB6D760000000
  %Wz = fdiv float %wz1, 0x405AB6D760000000
  %W = call %struct.Vec3f @pbrt_vec3_make(float %Wx, float %Wy, float %Wz)
  %wsum0 = fadd float %Wx, %Wy
  %wsum = fadd float %wsum0, %Wz
  %wsum_bad = fcmp ule float %wsum, 0.0
  br i1 %wsum_bad, label %fail_free, label %compute_mats
compute_mats:
  %w_x = fdiv float %Wx, %wsum
  %w_y = fdiv float %Wy, %wsum
  %w_xy0 = insertvalue %struct.Vec2f poison, float %w_x, 0
  %w_xy = insertvalue %struct.Vec2f %w_xy0, float %w_y, 1
  %R = call %struct.Vec3f @xyz_from_xy(%struct.Vec2f %r_xy)
  %G = call %struct.Vec3f @xyz_from_xy(%struct.Vec2f %g_xy)
  %B = call %struct.Vec3f @xyz_from_xy(%struct.Vec2f %b_xy)
  %solved = call i32 @lml_color_matrices(%struct.Vec3f %R, %struct.Vec3f %G, %struct.Vec3f %B, %struct.Vec3f %W, ptr %xyz_from_rgb, ptr %rgb_from_xyz)
  %ok = icmp ne i32 %solved, 0
  br i1 %ok, label %commit_cs, label %fail_free
commit_cs:
  %f0 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 0
  %f1 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 1
  %f2 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 2
  %f3 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3
  %f4 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4
  %f5 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 5
  %f6 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %f7 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 7
  %old_illum = load ptr, ptr %f6, align 8
  call void @lml_free(ptr %old_illum)
  store %struct.Vec2f %r_xy, ptr %f0, align 4
  store %struct.Vec2f %g_xy, ptr %f1, align 4
  store %struct.Vec2f %b_xy, ptr %f2, align 4
  store %struct.Vec2f %w_xy, ptr %f3, align 4
  %m_xfr = load %struct.SquareMatrix3, ptr %xyz_from_rgb, align 4
  %m_rfx = load %struct.SquareMatrix3, ptr %rgb_from_xyz, align 4
  store %struct.SquareMatrix3 %m_xfr, ptr %f4, align 4
  store %struct.SquareMatrix3 %m_rfx, ptr %f5, align 4
  store ptr %illum471, ptr %f6, align 8
  store ptr %rgb2spec_bin, ptr %f7, align 8
  ret void
fail_free:
  call void @lml_free(ptr %illum471)
  br label %ret_fail
ret_fail:
  ret void
}

define dso_local void @pbrt_colorspace_init_std(ptr %srgb_bin, ptr %dcip3_bin, ptr %rec2020_bin, ptr %aces_bin) nounwind {
entry:
  ; sRGB: r=(0.64,0.33), g=(0.30,0.60), b=(0.15,0.06), D65
  %sr_r = insertvalue %struct.Vec2f { float 0x3FE47AE140000000, float undef }, float 0x3FD51EB860000000, 1
  %sr_g = insertvalue %struct.Vec2f { float 0x3FD3333340000000, float undef }, float 0x3FE3333340000000, 1
  %sr_b = insertvalue %struct.Vec2f { float 0x3FC3333340000000, float undef }, float 0x3FAEB851E0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_srgb, %struct.Vec2f %sr_r, %struct.Vec2f %sr_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %srgb_bin)
  ; DCI-P3: r=(0.68,0.32), g=(0.265,0.69), b=(0.15,0.06), D65
  %p3_r = insertvalue %struct.Vec2f { float 0x3FE5C28F60000000, float undef }, float 0x3FD47AE140000000, 1
  %p3_g = insertvalue %struct.Vec2f { float 0x3FD0F5C280000000, float undef }, float 0x3FE6147AE0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_dcip3, %struct.Vec2f %p3_r, %struct.Vec2f %p3_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %dcip3_bin)
  ; Rec2020: r=(0.708,0.292), g=(0.170,0.797), b=(0.131,0.046), D65
  %r2_r = insertvalue %struct.Vec2f { float 0x3FE6A7EF80000000, float undef }, float 0x3FD2B020C0000000, 1
  %r2_g = insertvalue %struct.Vec2f { float 0x3FC5C28F60000000, float undef }, float 0x3FE9810620000000, 1
  %r2_b = insertvalue %struct.Vec2f { float 0x3FC0C49BA0000000, float undef }, float 0x3FA78D4FE0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_rec2020, %struct.Vec2f %r2_r, %struct.Vec2f %r2_g, %struct.Vec2f %r2_b, ptr @s_d65, ptr %rec2020_bin)
  ; ACES2065-1: r=(0.7347,0.2653), g=(0.0,1.0), b=(0.0001,-0.077), ACES D60
  %ac_r = insertvalue %struct.Vec2f { float 0x3FE782A9A0000000, float undef }, float 0x3FD0FAACE0000000, 1
  %ac_g = insertvalue %struct.Vec2f { float 0.0, float undef }, float 1.0, 1
  %ac_b = insertvalue %struct.Vec2f { float 0x3F1A36E2E0000000, float undef }, float 0xBFB3B645A0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_aces, %struct.Vec2f %ac_r, %struct.Vec2f %ac_g, %struct.Vec2f %ac_b, ptr @s_d60, ptr %aces_bin)
  ret void
}

define dso_local ptr @pbrt_colorspace_srgb() nounwind memory(none) {
entry:
  ret ptr @g_cs_srgb
}

; Scene color spaces are immutable. A zero-initialized descriptor means sRGB.
define dso_local ptr @pbrt_rgb_source_space(ptr captures(none) %slot) nounwind memory(argmem: read) alwaysinline {
entry:
  %raw = load ptr, ptr %slot, align 4
  %default = icmp eq ptr %raw, null
  %cs = select i1 %default, ptr @g_cs_srgb, ptr %raw
  ret ptr %cs
}

; Image IDs follow exr_detect_colorspace. Untagged images use sRGB.
define dso_local ptr @pbrt_colorspace_for_image(i32 %id) nounwind memory(none) {
entry:
  switch i32 %id, label %srgb [ i32 2, label %p3
                               i32 3, label %rec2020
                               i32 4, label %aces ]
p3:
  ret ptr @g_cs_dcip3
rec2020:
  ret ptr @g_cs_rec2020
aces:
  ret ptr @g_cs_aces
srgb:
  ret ptr @g_cs_srgb
}

; Exact SpectrumToPhotometric(&cs->illuminant) = InnerProduct(illum471, CIE_Y).
define dso_local float @pbrt_colorspace_illuminant_photometric(ptr readonly captures(none) %cs) nounwind memory(read) {
entry:
  %is_null = icmp eq ptr %cs, null
  %use_cs = select i1 %is_null, ptr @g_cs_srgb, ptr %cs
  %ip = getelementptr %struct.RGBColorSpace, ptr %use_cs, i64 0, i32 6
  %illum = load ptr, ptr %ip, align 8
  %no_illum = icmp eq ptr %illum, null
  br i1 %no_illum, label %fallback, label %loop
fallback:
  ret float 0x405AB6D760000000
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  %sum = phi float [ 0.0, %entry ], [ %sum1, %loop ]
  %vp = getelementptr float, ptr %illum, i64 %i
  %cp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i
  %iv = load float, ptr %vp, align 4
  %cy = load float, ptr %cp, align 4
  %sum1 = call float @llvm.fmuladd.f32(float %iv, float %cy, float %sum)
  %i1 = add nuw i64 %i, 1
  %more = icmp ult i64 %i1, 471
  br i1 %more, label %loop, label %done
done:
  ret float %sum1
}

define dso_local ptr @pbrt_colorspace_get_named(ptr readonly captures(none) %name) nounwind memory(read) {
entry:
  %e1 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_srgb)
  %b1 = icmp ne i32 %e1, 0
  br i1 %b1, label %r_srgb, label %c2
r_srgb:
  ret ptr @g_cs_srgb
c2:
  %e2 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_dcip3)
  %b2 = icmp ne i32 %e2, 0
  br i1 %b2, label %r_p3, label %c3
r_p3:
  ret ptr @g_cs_dcip3
c3:
  %e3 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_rec2020)
  %b3 = icmp ne i32 %e3, 0
  br i1 %b3, label %r_2020, label %c4
r_2020:
  ret ptr @g_cs_rec2020
c4:
  %e4 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_aces)
  %b4 = icmp ne i32 %e4, 0
  br i1 %b4, label %r_aces, label %r_null
r_aces:
  ret ptr @g_cs_aces
r_null:
  ret ptr null
}

; ============================================================================
; Spectrum -> Linear sRGB / Y Conversion Helpers (for blackbody & spectrum params)
; ============================================================================

define internal %struct.Vec3f @xyz_to_srgb_clamped(%struct.Vec3f %xyz) nounwind memory(read) {
entry:
  %f6 = getelementptr %struct.RGBColorSpace, ptr @g_cs_srgb, i64 0, i32 6
  %illum = load ptr, ptr %f6, align 8
  %has_cs = icmp ne ptr %illum, null
  %f5 = getelementptr %struct.RGBColorSpace, ptr @g_cs_srgb, i64 0, i32 5
  %mat = select i1 %has_cs, ptr %f5, ptr @g_srgb_rgb_from_xyz_fb
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %mat, %struct.Vec3f %xyz)
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  %rc = call float @pbrt_clampf(float %r, float 0.0, float 0x7FF0000000000000)
  %gc = call float @pbrt_clampf(float %g, float 0.0, float 0x7FF0000000000000)
  %bc = call float @pbrt_clampf(float %b, float 0.0, float 0x7FF0000000000000)
  %res = call %struct.Vec3f @pbrt_vec3_make(float %rc, float %gc, float %bc)
  ret %struct.Vec3f %res
}

define dso_local %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float %T_f) nounwind memory(read) {
entry:
  %bad = fcmp ule float %T_f, 0.0
  br i1 %bad, label %ret0, label %loop
ret0:
  ret %struct.Vec3f zeroinitializer
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %loop ]
  %lam_i = add i32 %i, 360
  %lam_f = sitofp i32 %lam_i to float
  %v = call float @pbrt_blackbody_normalized(float %lam_f, float %T_f)
  %i64 = zext i32 %i to i64
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  ; Photometric normalization (Y = 1.0, matching v4 SpectrumToPhotometric for BlackbodySpectrum)
  %sy_ok = fcmp ogt float %sy1, 0.0
  br i1 %sy_ok, label %norm_y, label %ret0
norm_y:
  %X = fdiv float %sx1, %sy1
  %Z = fdiv float %sz1, %sy1
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float 1.0, float %Z)
  %rgb = call %struct.Vec3f @xyz_to_srgb_clamped(%struct.Vec3f %xyz)
  ret %struct.Vec3f %rgb
}

; Unnormalized blackbody -> linear sRGB via SpectrumToXYZ (dividing by CIE_Y_integral, NOT sy1).
; Used for PortalImageInfiniteLight without filename (pbrt-v4 lights.cpp:1582-1619).
define dso_local %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb_unnorm(float %T_f) nounwind memory(read) {
entry:
  %bad = fcmp ule float %T_f, 0.0
  br i1 %bad, label %ret0, label %loop
ret0:
  ret %struct.Vec3f zeroinitializer
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %loop ]
  %lam_i = add i32 %i, 360
  %lam_f = sitofp i32 %lam_i to float
  %v = call float @pbrt_blackbody_normalized(float %lam_f, float %T_f)
  %i64 = zext i32 %i to i64
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %X = fdiv float %sx1, 0x405AB6D760000000
  %Y = fdiv float %sy1, 0x405AB6D760000000
  %Z = fdiv float %sz1, 0x405AB6D760000000
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  %rgb = call %struct.Vec3f @xyz_to_srgb_clamped(%struct.Vec3f %xyz)
  ret %struct.Vec3f %rgb
}

; Unnormalized piecewise-linear (lambda, val) -> linear sRGB via SpectrumToXYZ (no D65, / CIE_Y_integral).
define dso_local %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr readonly captures(none) %pairs, i32 %nfloats) nounwind memory(read) {
entry:
  %bad_p = icmp eq ptr %pairs, null
  %bad_n = icmp slt i32 %nfloats, 2
  %bad = or i1 %bad_p, %bad_n
  br i1 %bad, label %ret0, label %loop
ret0:
  ret %struct.Vec3f zeroinitializer
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %loop ]
  %lam_i = add i32 %i, 360
  %lam_f = sitofp i32 %lam_i to float
  %v = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lam_f)
  %i64 = zext i32 %i to i64
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %X = fdiv float %sx1, 0x405AB6D760000000
  %Y = fdiv float %sy1, 0x405AB6D760000000
  %Z = fdiv float %sz1, 0x405AB6D760000000
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  %rgb = call %struct.Vec3f @xyz_to_srgb_clamped(%struct.Vec3f %xyz)
  ret %struct.Vec3f %rgb
}

; Convert piecewise-linear (lambda, val) pairs to linear sRGB.
; is_illuminant=1: normalize Y to 1.0 (stdillum-*); is_illuminant=0: reflect/scale under D65 illuminant if initialized.
define dso_local %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr readonly captures(none) %pairs, i32 %nfloats, i32 %is_illuminant) nounwind memory(read) {
entry:
  %bad_p = icmp eq ptr %pairs, null
  %bad_n = icmp slt i32 %nfloats, 2
  %bad = or i1 %bad_p, %bad_n
  br i1 %bad, label %ret0, label %prep
ret0:
  ret %struct.Vec3f zeroinitializer
prep:
  %f6 = getelementptr %struct.RGBColorSpace, ptr @g_cs_srgb, i64 0, i32 6
  %illum = load ptr, ptr %f6, align 8
  %is_il = icmp ne i32 %is_illuminant, 0
  %use_d65_0 = icmp ne ptr %illum, null
  %not_il = xor i1 %is_il, true
  %use_d65 = and i1 %use_d65_0, %not_il
  ; Exact constant reflectance/sigma spectrum preservation:
  ; When is_illuminant == 0, >= 2 monotonic pairs covering [360, 830] with identical finite v0 >= 0,
  ; return exact (v0, v0, v0) so achromatic spectra keep strict R == G == B without D65/XYZ FP drift.
  %npairs = lshr i32 %nfloats, 1
  %ge_2p = icmp sge i32 %npairs, 2
  %try_const = and i1 %not_il, %ge_2p
  br i1 %try_const, label %const_chk_bounds, label %loop_init
const_chk_bounds:
  %lmin = load float, ptr %pairs, align 4
  %last_i = sub i32 %npairs, 1
  %last_off = shl i32 %last_i, 1
  %last_64 = zext i32 %last_off to i64
  %lmax_p = getelementptr float, ptr %pairs, i64 %last_64
  %lmax = load float, ptr %lmax_p, align 4
  %v0_p = getelementptr float, ptr %pairs, i64 1
  %cv0 = load float, ptr %v0_p, align 4
  %cov_lo = fcmp ole float %lmin, 360.0
  %cov_hi = fcmp oge float %lmax, 830.0
  %v0_ge0 = fcmp oge float %cv0, 0.0
  %v0_fin = fcmp olt float %cv0, 0x7FF0000000000000
  %cov_ok = and i1 %cov_lo, %cov_hi
  %v0_ok = and i1 %v0_ge0, %v0_fin
  %hdr_ok = and i1 %cov_ok, %v0_ok
  br i1 %hdr_ok, label %const_loop, label %loop_init
const_loop:
  %ck = phi i32 [ 1, %const_chk_bounds ], [ %ck1, %const_next ]
  %prev_lam = phi float [ %lmin, %const_chk_bounds ], [ %clam, %const_next ]
  %c_off0 = shl i32 %ck, 1
  %c_off1 = or i32 %c_off0, 1
  %c_lo64 = zext i32 %c_off0 to i64
  %c_vo64 = zext i32 %c_off1 to i64
  %clp = getelementptr float, ptr %pairs, i64 %c_lo64
  %cvp = getelementptr float, ptr %pairs, i64 %c_vo64
  %clam = load float, ptr %clp, align 4
  %cv = load float, ptr %cvp, align 4
  %lam_mono = fcmp oge float %clam, %prev_lam
  %cv_eq = fcmp oeq float %cv, %cv0
  %pair_ok = and i1 %lam_mono, %cv_eq
  br i1 %pair_ok, label %const_next, label %loop_init
const_next:
  %ck1 = add i32 %ck, 1
  %cmore = icmp slt i32 %ck1, %npairs
  br i1 %cmore, label %const_loop, label %ret_const
ret_const:
  %rgb_c = call %struct.Vec3f @pbrt_vec3_make(float %cv0, float %cv0, float %cv0)
  ret %struct.Vec3f %rgb_c
loop_init:
  br label %loop
loop:
  %i = phi i32 [ 0, %loop_init ], [ %i1, %loop_next ]
  %sx = phi float [ 0.0, %loop_init ], [ %sx1, %loop_next ]
  %sy = phi float [ 0.0, %loop_init ], [ %sy1, %loop_next ]
  %sz = phi float [ 0.0, %loop_init ], [ %sz1, %loop_next ]
  %lam_i = add i32 %i, 360
  %lam_f = sitofp i32 %lam_i to float
  %v0 = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lam_f)
  %i64 = zext i32 %i to i64
  br i1 %use_d65, label %mul_d65, label %loop_next
mul_d65:
  %ip = getelementptr float, ptr %illum, i64 %i64
  %iv = load float, ptr %ip, align 4
  %vm = fmul float %v0, %iv
  br label %loop_next
loop_next:
  %v = phi float [ %v0, %loop ], [ %vm, %mul_d65 ]
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %sy_pos = fcmp ogt float %sy1, 0.0
  %do_norm = and i1 %is_il, %sy_pos
  %den = select i1 %do_norm, float %sy1, float 0x405AB6D760000000
  %X = fdiv float %sx1, %den
  %Y = fdiv float %sy1, %den
  %Z = fdiv float %sz1, %den
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  %rgb = call %struct.Vec3f @xyz_to_srgb_clamped(%struct.Vec3f %xyz)
  ret %struct.Vec3f %rgb
}

define dso_local float @pbrt_spectrum_pairs_to_y(ptr readonly captures(none) %pairs, i32 %nfloats) nounwind memory(read) {
entry:
  %bad_p = icmp eq ptr %pairs, null
  %bad_n = icmp slt i32 %nfloats, 2
  %bad = or i1 %bad_p, %bad_n
  br i1 %bad, label %ret0, label %loop
ret0:
  ret float 0.0
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %loop ]
  %lam_i = add i32 %i, 360
  %lam_f = sitofp i32 %lam_i to float
  %v = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lam_f)
  %i64 = zext i32 %i to i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %cy = load float, ptr %cyp, align 4
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %Y = fdiv float %sy1, 0x405AB6D760000000
  ret float %Y
}
