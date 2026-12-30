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
declare float @llvm.floor.f32(float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare <4 x float> @llvm.floor.v4f32(<4 x float>)
declare <4 x float> @llvm.fma.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @pbrt_cpu_powf(float, float) memory(none)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @pbrt_lerp(float, float, float) memory(none)
declare i32 @pbrt_find_interval_f32(ptr readonly captures(none), i32, float) memory(read)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare ptr @pbrt_find_named_spectrum(ptr readonly captures(none), ptr captures(none), ptr captures(none))
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr captures(address_is_null), ptr captures(address_is_null)) nounwind memory(read)

declare void @pbrt_mat3_mul(ptr, ptr, ptr) nounwind
@g_spec_CIE_S_lambda = external constant [107 x float]
@g_spec_CIE_S0 = external constant [107 x float]
@g_spec_CIE_S1 = external constant [107 x float]
@g_spec_CIE_S2 = external constant [107 x float]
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
  float f0x404F639A, float f0xBFC4C0F4, float f0xBEFF3F82,
  float f0xBF7821D1, float f0x3FF0211F, float f0x3D2A36A0,
  float f0x3D63EA55, float f0xBE50EC2A, float f0x3F875328
], align 4

; Aligned interleaved CIE 1931 XYZ table (<X, Y, Z, 0.0>, entry 471 = zero sentinel for branchless OOB clamp)
@g_spec_CIE_XYZ = private unnamed_addr constant [472 x <4 x float>] [
  <4 x float> <float f0x390835C4, float f0x36836EC6, float f0x3A1EE2AF, float 0.0>,
  <4 x float> <float f0x3918EE82, float f0x36936C93, float f0x3A327D08, float 0.0>,
  <4 x float> <float f0x392BC24B, float f0x36A568FA, float f0x3A48940D, float 0.0>,
  <4 x float> <float f0x3940F11E, float f0x36B9A0B0, float f0x3A617275, float 0.0>,
  <4 x float> <float f0x3958BAFA, float f0x36D0506B, float f0x3A7D62F2, float 0.0>,
  <4 x float> <float f0x39735FDF, float f0x36E9B4E5, float f0x3A8E581D, float 0.0>,
  <4 x float> <float f0x3988B252, float f0x37031585, float f0x3A9FFC12, float 0.0>,
  <4 x float> <float f0x3999A7DC, float f0x3713176C, float f0x3AB3ED24, float 0.0>,
  <4 x float> <float f0x39ACB1B6, float f0x372515CF, float f0x3ACA51EB, float 0.0>,
  <4 x float> <float f0x39C1F104, float f0x37394650, float f0x3AE350FB, float 0.0>,
  <4 x float> <float f0x39D986EF, float f0x374FDEA5, float f0x3AFF10ED, float 0.0>,
  <4 x float> <float f0x39F35A53, float f0x3768F9AD, float f0x3B0EB909, float 0.0>,
  <4 x float> <float f0x3A080C90, float f0x37828101, float f0x3B1FA218, float 0.0>,
  <4 x float> <float f0x3A188790, float f0x37925279, float f0x3B330A91, float 0.0>,
  <4 x float> <float f0x3A2BC40E, float f0x37A447C8, float f0x3B49B958, float 0.0>,
  <4 x float> <float f0x3A4267EF, float f0x37B8B797, float f0x3B647560, float 0.0>,
  <4 x float> <float f0x3A5D84FA, float f0x37D05EBE, float f0x3B82429F, float 0.0>,
  <4 x float> <float f0x3A7CD84C, float f0x37EB3A26, float f0x3B94CBAA, float 0.0>,
  <4 x float> <float f0x3A8F8464, float f0x38044032, float f0x3BA90720, float 0.0>,
  <4 x float> <float f0x3AA15EAC, float f0x3813B40B, float f0x3BBE2650, float 0.0>,
  <4 x float> <float f0x3AB34E77, float f0x382393EE, float f0x3BD35A88, float 0.0>,
  <4 x float> <float f0x3AC4E06F, float f0x3833A07F, float f0x3BE81A53, float 0.0>,
  <4 x float> <float f0x3AD74362, float f0x3844C62B, float f0x3BFDCDDD, float 0.0>,
  <4 x float> <float f0x3AEC3DE7, float f0x385861E9, float f0x3C0B486A, float 0.0>,
  <4 x float> <float f0x3B02CB3F, float f0x386FD0B1, float f0x3C1A3F76, float 0.0>,
  <4 x float> <float f0x3B1289DB, float f0x388637BD, float f0x3C2CD9DE, float 0.0>,
  <4 x float> <float f0x3B2628B4, float f0x3897B781, float f0x3C440C34, float 0.0>,
  <4 x float> <float f0x3B3D91D3, float f0x38AC695C, float f0x3C5FBCDF, float 0.0>,
  <4 x float> <float f0x3B5852B9, float f0x38C419D0, float f0x3C7F6505, float 0.0>,
  <4 x float> <float f0x3B75F8DA, float f0x38DE9563, float f0x3C913ED2, float 0.0>,
  <4 x float> <float f0x3B8B08DD, float f0x38FBA882, float f0x3CA43FEB, float 0.0>,
  <4 x float> <float f0x3B9C0DD1, float f0x390D8A7E, float f0x3CB869BE, float 0.0>,
  <4 x float> <float f0x3BAEA7AF, float f0x391ED9D3, float f0x3CCE7645, float 0.0>,
  <4 x float> <float f0x3BC3E912, float f0x393279DD, float f0x3CE7AADF, float 0.0>,
  <4 x float> <float f0x3BDCE497, float f0x39492237, float f0x3D02A678, float 0.0>,
  <4 x float> <float f0x3BFAACDA, float f0x39638A7E, float f0x3D1450F0, float 0.0>,
  <4 x float> <float f0x3C0F61EB, float f0x39817342, float f0x3D29BA97, float 0.0>,
  <4 x float> <float f0x3C24502C, float f0x39937365, float f0x3D429343, float 0.0>,
  <4 x float> <float f0x3C3B2215, float f0x39A6FF08, float f0x3D5DACCF, float 0.0>,
  <4 x float> <float f0x3C52D88A, float f0x39BB4F86, float f0x3D79D912, float 0.0>,
  <4 x float> <float f0x3C6A747E, float f0x39CF9E38, float f0x3D8AF4F2, float 0.0>,
  <4 x float> <float f0x3C80A694, float f0x39E36434, float f0x3D988C49, float 0.0>,
  <4 x float> <float f0x3C8C78CA, float f0x39F80035, float f0x3DA6A0E4, float 0.0>,
  <4 x float> <float f0x3C99DB13, float f0x3A07C212, float f0x3DB6962F, float 0.0>,
  <4 x float> <float f0x3CA9F7BB, float f0x3A1600F2, float f0x3DC9CF97, float 0.0>,
  <4 x float> <float f0x3CBDF8F4, float f0x3A27C5AC, float f0x3DE1B08A, float 0.0>,
  <4 x float> <float f0x3CD6B0D1, float f0x3A3DF066, float f0x3DFF3542, float 0.0>,
  <4 x float> <float f0x3CF3FA63, float f0x3A58665E, float f0x3E111A40, float 0.0>,
  <4 x float> <float f0x3D0AC6B8, float f0x3A76B82E, float f0x3E252CBF, float 0.0>,
  <4 x float> <float f0x3D1D90E0, float f0x3A8C3B37, float f0x3E3BA7AC, float 0.0>,
  <4 x float> <float f0x3D32378B, float f0x3A9E98DD, float f0x3E5460AA, float 0.0>,
  <4 x float> <float f0x3D48AF9C, float f0x3AB28831, float f0x3E6F4CFB, float 0.0>,
  <4 x float> <float f0x3D615F61, float f0x3AC8A384, float f0x3E867500, float 0.0>,
  <4 x float> <float f0x3D7CCCDA, float f0x3AE17DF9, float f0x3E96ECB2, float 0.0>,
  <4 x float> <float f0x3D8DBF05, float f0x3AFDAAAA, float f0x3EA95E6C, float 0.0>,
  <4 x float> <float f0x3D9EFC7A, float f0x3B0EDE55, float f0x3EBE1B09, float 0.0>,
  <4 x float> <float f0x3DB21718, float f0x3B20E0B6, float f0x3ED5195C, float 0.0>,
  <4 x float> <float f0x3DC70497, float f0x3B35243A, float f0x3EEE5153, float 0.0>,
  <4 x float> <float f0x3DDE041F, float f0x3B4C5401, float f0x3F050AB8, float 0.0>,
  <4 x float> <float f0x3DF754CB, float f0x3B671B2D, float f0x3F145C19, float 0.0>,
  <4 x float> <float f0x3E099AE9, float f0x3B83126F, float f0x3F25460B, float 0.0>,
  <4 x float> <float f0x3E18F15B, float f0x3B94F8A0, float f0x3F37EE8E, float 0.0>,
  <4 x float> <float f0x3E295D7E, float f0x3BA90F83, float f0x3F4BF567, float 0.0>,
  <4 x float> <float f0x3E3A59C7, float f0x3BBF038B, float f0x3F60BA82, float 0.0>,
  <4 x float> <float f0x3E4B60AF, float f0x3BD6812C, float f0x3F759DCB, float 0.0>,
  <4 x float> <float f0x3E5BECAB, float f0x3BEF34D7, float f0x3F84FF98, float 0.0>,
  <4 x float> <float f0x3E6BB617, float f0x3C047D45, float f0x3F8EC45B, float 0.0>,
  <4 x float> <float f0x3E7AC1BE, float f0x3C11F5E1, float f0x3F9820AC, float 0.0>,
  <4 x float> <float f0x3E847E75, float f0x3C20089F, float f0x3FA10A2F, float 0.0>,
  <4 x float> <float f0x3E8B2A68, float f0x3C2EB9DD, float f0x3FA97686, float 0.0>,
  <4 x float> <float f0x3E915B57, float f0x3C3E0DED, float f0x3FB15B57, float 0.0>,
  <4 x float> <float f0x3E9702E0, float f0x3C4DFFB2, float f0x3FB8A845, float 0.0>,
  <4 x float> <float f0x3E9C1B65, float f0x3C5E8A0F, float f0x3FBF55B9, float 0.0>,
  <4 x float> <float f0x3EA0A8BB, float f0x3C6FB153, float f0x3FC5667E, float 0.0>,
  <4 x float> <float f0x3EA4AEB5, float f0x3C80BCEF, float f0x3FCADD5F, float 0.0>,
  <4 x float> <float f0x3EA83127, float f0x3C89F40A, float f0x3FCFBD27, float 0.0>,
  <4 x float> <float f0x3EAB3018, float f0x3C93842C, float f0x3FD40513, float 0.0>,
  <4 x float> <float f0x3EADACF2, float f0x3C9D67AF, float f0x3FD7B7C7, float 0.0>,
  <4 x float> <float f0x3EAFAD98, float f0x3CA78EFB, float f0x3FDADD2B, float 0.0>,
  <4 x float> <float f0x3EB137E6, float f0x3CB1EA73, float f0x3FDD7D29, float 0.0>,
  <4 x float> <float f0x3EB251C2, float f0x3CBC6A7F, float f0x3FDF9FA9, float 0.0>,
  <4 x float> <float f0x3EB2FEC2, float f0x3CC7057D, float f0x3FE14924, float 0.0>,
  <4 x float> <float f0x3EB34685, float f0x3CD1CC91, float f0x3FE28304, float 0.0>,
  <4 x float> <float f0x3EB334E7, float f0x3CDCD838, float f0x3FE35C9C, float 0.0>,
  <4 x float> <float f0x3EB2D5BF, float f0x3CE840E1, float f0x3FE3E53E, float 0.0>,
  <4 x float> <float f0x3EB234EC, float f0x3CF41F21, float f0x3FE42C3D, float 0.0>,
  <4 x float> <float f0x3EB157D7, float f0x3D003FC9, float f0x3FE4384D, float 0.0>,
  <4 x float> <float f0x3EB04329, float f0x3D06B10A, float f0x3FE40EBD, float 0.0>,
  <4 x float> <float f0x3EAF0190, float f0x3D0D6605, float f0x3FE3BCC4, float 0.0>,
  <4 x float> <float f0x3EAD9DBE, float f0x3D146169, float f0x3FE34F9D, float 0.0>,
  <4 x float> <float f0x3EAC2268, float f0x3D1BA5E3, float f0x3FE2D480, float 0.0>,
  <4 x float> <float f0x3EAA98E4, float f0x3D233643, float f0x3FE2564F, float 0.0>,
  <4 x float> <float f0x3EA8FB26, float f0x3D2B14EC, float f0x3FE1CC08, float 0.0>,
  <4 x float> <float f0x3EA73CCB, float f0x3D3343FA, float f0x3FE12512, float 0.0>,
  <4 x float> <float f0x3EA5516B, float f0x3D3BC586, float f0x3FE050D1, float 0.0>,
  <4 x float> <float f0x3EA32CA5, float f0x3D449BA6, float f0x3FDF3EAB, float 0.0>,
  <4 x float> <float f0x3EA0C7E6, float f0x3D4DCC51, float f0x3FDDE547, float 0.0>,
  <4 x float> <float f0x3E9E260B, float f0x3D5756D4, float f0x3FDC4514, float 0.0>,
  <4 x float> <float f0x3E9B48E1, float f0x3D61334C, float f0x3FDA5C24, float 0.0>,
  <4 x float> <float f0x3E983230, float f0x3D6B59D6, float f0x3FD8288A, float 0.0>,
  <4 x float> <float f0x3E94E3BD, float f0x3D75C28F, float f0x3FD5A858, float 0.0>,
  <4 x float> <float f0x3E916487, float f0x3D803576, float f0x3FD2E238, float 0.0>,
  <4 x float> <float f0x3E8DAE6D, float f0x3D85B038, float f0x3FCFCBFD, float 0.0>,
  <4 x float> <float f0x3E89AF98, float f0x3D8B59A5, float f0x3FCC4A75, float 0.0>,
  <4 x float> <float f0x3E855620, float f0x3D9139D5, float f0x3FC84274, float 0.0>,
  <4 x float> <float f0x3E80902E, float f0x3D9758E2, float f0x3FC398C8, float 0.0>,
  <4 x float> <float f0x3E76A0BA, float f0x3D9DBA91, float f0x3FBE38E6, float 0.0>,
  <4 x float> <float f0x3E6B5E1D, float f0x3DA462B6, float f0x3FB8423E, float 0.0>,
  <4 x float> <float f0x3E5FA623, float f0x3DAB5980, float f0x3FB1E796, float 0.0>,
  <4 x float> <float f0x3E53C665, float f0x3DB2A71C, float f0x3FAB5BB5, float 0.0>,
  <4 x float> <float f0x3E480C74, float f0x3DBA53B9, float f0x3FA4D163, float 0.0>,
  <4 x float> <float f0x3E3CA27D, float f0x3DC26422, float f0x3F9E63DB, float 0.0>,
  <4 x float> <float f0x3E317CB6, float f0x3DCAD88C, float f0x3F980AA0, float 0.0>,
  <4 x float> <float f0x3E2697B6, float f0x3DD3B24A, float f0x3F91C2EC, float 0.0>,
  <4 x float> <float f0x3E1BF027, float f0x3DDCF29A, float f0x3F8B89F8, float 0.0>,
  <4 x float> <float f0x3E1182AA, float f0x3DE69AD4, float f0x3F855CFB, float 0.0>,
  <4 x float> <float f0x3E0759D4, float f0x3DF0B49E, float f0x3F7E83BC, float 0.0>,
  <4 x float> <float f0x3DFB05C5, float f0x3DFB3CB7, float f0x3F72855A, float 0.0>,
  <4 x float> <float f0x3DE7FCD4, float f0x3E03108B, float f0x3F66C5A1, float 0.0>,
  <4 x float> <float f0x3DD59A23, float f0x3E08A7DA, float f0x3F5B4B67, float 0.0>,
  <4 x float> <float f0x3DC3DEE8, float f0x3E0E5B42, float f0x3F501D7F, float 0.0>,
  <4 x float> <float f0x3DB2CA1B, float f0x3E14260D, float f0x3F45409F, float 0.0>,
  <4 x float> <float f0x3DA26C41, float f0x3E1A14A0, float f0x3F3ABCE5, float 0.0>,
  <4 x float> <float f0x3D92E0C3, float f0x3E20378C, float f0x3F309E2D, float 0.0>,
  <4 x float> <float f0x3D84430A, float f0x3E269F78, float f0x3F26F059, float 0.0>,
  <4 x float> <float f0x3D6D5CFD, float f0x3E2D5CFB, float f0x3F1DBF48, float 0.0>,
  <4 x float> <float f0x3D546D5D, float f0x3E347912, float f0x3F15137D, float 0.0>,
  <4 x float> <float f0x3D3D91B1, float f0x3E3BF6A8, float f0x3F0CE813, float 0.0>,
  <4 x float> <float f0x3D288DD3, float f0x3E43DD33, float f0x3F0534D8, float 0.0>,
  <4 x float> <float f0x3D15259F, float f0x3E4C343B, float f0x3EFBE323, float 0.0>,
  <4 x float> <float f0x3D031CEB, float f0x3E550332, float f0x3EEE2C13, float 0.0>,
  <4 x float> <float f0x3CE4B29D, float f0x3E5E54AE, float f0x3EE13DCC, float 0.0>,
  <4 x float> <float f0x3CC5CA7A, float f0x3E682D17, float f0x3ED51604, float 0.0>,
  <4 x float> <float f0x3CA977C9, float f0x3E728AAB, float f0x3EC9AAED, float 0.0>,
  <4 x float> <float f0x3C8FB0E3, float f0x3E7D6BB6, float f0x3EBEF2C4, float 0.0>,
  <4 x float> <float f0x3C70D845, float f0x3E846738, float f0x3EB4E3BD, float 0.0>,
  <4 x float> <float f0x3C47423F, float f0x3E8A55AD, float f0x3EAB727B, float 0.0>,
  <4 x float> <float f0x3C228754, float f0x3E9088D3, float f0x3EA29630, float 0.0>,
  <4 x float> <float f0x3C028907, float f0x3E9710DC, float f0x3E9A48E9, float 0.0>,
  <4 x float> <float f0x3BCE5194, float f0x3E9DFDF0, float f0x3E9284B1, float 0.0>,
  <4 x float> <float f0x3BA0902E, float f0x3EA56042, float f0x3E8B4396, float 0.0>,
  <4 x float> <float f0x3B778A73, float f0x3EAD430A, float f0x3E8483AD, float 0.0>,
  <4 x float> <float f0x3B410645, float f0x3EB59961, float f0x3E7C6640, float 0.0>,
  <4 x float> <float f0x3B1EEABC, float f0x3EBE4F47, float f0x3E706805, float 0.0>,
  <4 x float> <float f0x3B128EC5, float f0x3EC750B1, float f0x3E64D0F1, float 0.0>,
  <4 x float> <float f0x3B1D4952, float f0x3ED089A0, float f0x3E59652C, float 0.0>,
  <4 x float> <float f0x3B3FBA15, float f0x3ED9EC2A, float f0x3E4DFF4C, float 0.0>,
  <4 x float> <float f0x3B7B6ECC, float f0x3EE37C8C, float f0x3E42AEB6, float 0.0>,
  <4 x float> <float f0x3BA991B4, float f0x3EED4208, float f0x3E3786DD, float 0.0>,
  <4 x float> <float f0x3BE4C9EF, float f0x3EF743D9, float f0x3E2C9B34, float 0.0>,
  <4 x float> <float f0x3C185F07, float f0x3F00C49C, float f0x3E21FF2E, float 0.0>,
  <4 x float> <float f0x3C470EA8, float f0x3F0608A3, float f0x3E17B191, float 0.0>,
  <4 x float> <float f0x3C7E8A34, float f0x3F0B6523, float f0x3E0DB263, float 0.0>,
  <4 x float> <float f0x3C9F8F52, float f0x3F10D10F, float f0x3E04170E, float 0.0>,
  <4 x float> <float f0x3CC48C7C, float f0x3F16435C, float f0x3DF5E9EF, float 0.0>,
  <4 x float> <float f0x3CEE6320, float f0x3F1BB2FF, float f0x3DE4C2F8, float 0.0>,
  <4 x float> <float f0x3D0E9A04, float f0x3F211CCB, float f0x3DD4CC0A, float 0.0>,
  <4 x float> <float f0x3D286D9D, float f0x3F267A82, float f0x3DC5F99A, float 0.0>,
  <4 x float> <float f0x3D448BF6, float f0x3F2BBE7A, float f0x3DB848DC, float 0.0>,
  <4 x float> <float f0x3D62D4AE, float f0x3F30DB0C, float f0x3DABB717, float 0.0>,
  <4 x float> <float f0x3D8193B4, float f0x3F35C28F, float f0x3DA04188, float 0.0>,
  <4 x float> <float f0x3D92B560, float f0x3F3A6A58, float f0x3D95EE98, float 0.0>,
  <4 x float> <float f0x3DA4C963, float f0x3F3ED6B4, float f0x3D8CA723, float 0.0>,
  <4 x float> <float f0x3DB7C996, float f0x3F43106D, float f0x3D843C25, float 0.0>,
  <4 x float> <float f0x3DCBAFD3, float f0x3F472050, float f0x3D78FD34, float 0.0>,
  <4 x float> <float f0x3DE075F7, float f0x3F4B0F28, float f0x3D6A7EFD, float 0.0>,
  <4 x float> <float f0x3DF61A53, float f0x3F4EE053, float f0x3D5CCACF, float 0.0>,
  <4 x float> <float f0x3E0642E1, float f0x3F528F1C, float f0x3D4FDBB5, float 0.0>,
  <4 x float> <float f0x3E11C8E4, float f0x3F561834, float f0x3D439866, float 0.0>,
  <4 x float> <float f0x3E1D8BF5, float f0x3F597848, float f0x3D37E795, float 0.0>,
  <4 x float> <float f0x3E2978D5, float f0x3F5CAC08, float f0x3D2CAFF7, float 0.0>,
  <4 x float> <float f0x3E3582E3, float f0x3F5FB211, float f0x3D21D263, float 0.0>,
  <4 x float> <float f0x3E41ADEB, float f0x3F628CE5, float f0x3D1749D3, float 0.0>,
  <4 x float> <float f0x3E4DFF5A, float f0x3F653F12, float f0x3D0D2436, float 0.0>,
  <4 x float> <float f0x3E5A7C90, float f0x3F67CB20, float f0x3D036F76, float 0.0>,
  <4 x float> <float f0x3E672AFB, float f0x3F6A339E, float f0x3CF47304, float 0.0>,
  <4 x float> <float f0x3E740A65, float f0x3F6C79E2, float f0x3CE303E1, float 0.0>,
  <4 x float> <float f0x3E808BD4, float f0x3F6E9D9C, float f0x3CD27D25, float 0.0>,
  <4 x float> <float f0x3E8729FC, float f0x3F709EC4, float f0x3CC2DD4A, float 0.0>,
  <4 x float> <float f0x3E8DE046, float f0x3F727D5A, float f0x3CB422CD, float 0.0>,
  <4 x float> <float f0x3E94AF4F, float f0x3F743958, float f0x3CA64C30, float 0.0>,
  <4 x float> <float f0x3E9B97A1, float f0x3F75D358, float f0x3C995699, float 0.0>,
  <4 x float> <float f0x3EA298E0, float f0x3F774C43, float f0x3C8D3BA8, float 0.0>,
  <4 x float> <float f0x3EA9B24B, float f0x3F78A489, float f0x3C81F477, float 0.0>,
  <4 x float> <float f0x3EB0E31F, float f0x3F79DC9C, float f0x3C6EF44A, float 0.0>,
  <4 x float> <float f0x3EB82A99, float f0x3F7AF4F1, float f0x3C5B8BAC, float 0.0>,
  <4 x float> <float f0x3EBF87ED, float f0x3F7BED7B, float f0x3C49A444, float 0.0>,
  <4 x float> <float f0x3EC6FBC5, float f0x3F7CC770, float f0x3C392B85, float 0.0>,
  <4 x float> <float f0x3ECE879D, float f0x3F7D8524, float f0x3C2A0827, float 0.0>,
  <4 x float> <float f0x3ED62CED, float f0x3F7E28E7, float f0x3C1C20CE, float 0.0>,
  <4 x float> <float f0x3EDDED25, float f0x3F7EB50D, float f0x3C0F5C28, float 0.0>,
  <4 x float> <float f0x3EE5C87F, float f0x3F7F2870, float f0x3C03A612, float 0.0>,
  <4 x float> <float f0x3EEDBD73, float f0x3F7F835F, float f0x3BF1E159, float 0.0>,
  <4 x float> <float f0x3EF5CAF3, float f0x3F7FC5CE, float f0x3BDE5810, float 0.0>,
  <4 x float> <float f0x3EFDEFF3, float f0x3F7FEF7F, float f0x3BCC9067, float 0.0>,
  <4 x float> <float f0x3F0315B7, float f0x3F800000, float f0x3BBC6A7D, float 0.0>,
  <4 x float> <float f0x3F073E66, float f0x3F7FF69C, float f0x3BADC9D2, float 0.0>,
  <4 x float> <float f0x3F0B70E9, float f0x3F7FD26D, float f0x3BA08E80, float 0.0>,
  <4 x float> <float f0x3F0FAB6B, float f0x3F7F9243, float f0x3B9493A0, float 0.0>,
  <4 x float> <float f0x3F13EC1C, float f0x3F7F34C1, float f0x3B89B449, float 0.0>,
  <4 x float> <float f0x3F183127, float f0x3F7EB852, float f0x3B7F9724, float 0.0>,
  <4 x float> <float f0x3F1C78F9, float f0x3F7E1B11, float f0x3B6D7336, float 0.0>,
  <4 x float> <float f0x3F20C306, float f0x3F7D5FC5, float f0x3B5CE549, float 0.0>,
  <4 x float> <float f0x3F250F01, float f0x3F7C879F, float f0x3B4DDFF2, float 0.0>,
  <4 x float> <float f0x3F295CA2, float f0x3F7B93CE, float f0x3B4055C6, float 0.0>,
  <4 x float> <float f0x3F2DAB9F, float f0x3F7A8588, float f0x3B343954, float 0.0>,
  <4 x float> <float f0x3F31FB32, float f0x3F795D8D, float f0x3B296C75, float 0.0>,
  <4 x float> <float f0x3F364979, float f0x3F781B9B, float f0x3B1FD0EB, float 0.0>,
  <4 x float> <float f0x3F3A947F, float f0x3F76BF52, float f0x3B17594D, float 0.0>,
  <4 x float> <float f0x3F3EDA52, float f0x3F754854, float f0x3B0FF830, float 0.0>,
  <4 x float> <float f0x3F4318FC, float f0x3F73B646, float f0x3B09A027, float 0.0>,
  <4 x float> <float f0x3F474E9B, float f0x3F72090A, float f0x3B043BF1, float 0.0>,
  <4 x float> <float f0x3F4B79B1, float f0x3F70417C, float f0x3AFF5ABF, float 0.0>,
  <4 x float> <float f0x3F4F98DF, float f0x3F6E60AF, float f0x3AF7B32A, float 0.0>,
  <4 x float> <float f0x3F53AACA, float f0x3F6C67B8, float f0x3AF14B76, float 0.0>,
  <4 x float> <float f0x3F57AE14, float f0x3F6A57A8, float f0x3AEBEDFA, float 0.0>,
  <4 x float> <float f0x3F5BA177, float f0x3F683192, float f0x3AE78216, float 0.0>,
  <4 x float> <float f0x3F5F8247, float f0x3F65F57F, float f0x3AE3C6E4, float 0.0>,
  <4 x float> <float f0x3F634D0C, float f0x3F63A2ED, float f0x3AE04A58, float 0.0>,
  <4 x float> <float f0x3F66FE52, float f0x3F61395E, float f0x3ADC9A5B, float 0.0>,
  <4 x float> <float f0x3F6A92A3, float f0x3F5EB852, float f0x3AD844D9, float 0.0>,
  <4 x float> <float f0x3F6E0757, float f0x3F5C1FDF, float f0x3AD30B19, float 0.0>,
  <4 x float> <float f0x3F715B3C, float f0x3F5971C1, float f0x3ACD0C8E, float 0.0>,
  <4 x float> <float f0x3F748D13, float f0x3F56AFEE, float f0x3AC663FD, float 0.0>,
  <4 x float> <float f0x3F779B98, float f0x3F53DC5E, float f0x3ABF2C3F, float 0.0>,
  <4 x float> <float f0x3F7A8588, float f0x3F50F909, float f0x3AB78034, float 0.0>,
  <4 x float> <float f0x3F7D4860, float f0x3F4E0707, float f0x3AAF331A, float 0.0>,
  <4 x float> <float f0x3F7FE26E, float f0x3F4B076C, float f0x3AA67621, float 0.0>,
  <4 x float> <float f0x3F8129D6, float f0x3F47FC33, float f0x3A9DF117, float 0.0>,
  <4 x float> <float f0x3F824E09, float f0x3F44E753, float f0x3A964BC3, float 0.0>,
  <4 x float> <float f0x3F835DCC, float f0x3F41CAC1, float f0x3A902DE0, float 0.0>,
  <4 x float> <float f0x3F84598C, float f0x3F3EA834, float f0x3A8C16FA, float 0.0>,
  <4 x float> <float f0x3F853F07, float f0x3F3B8009, float f0x3A898C05, float 0.0>,
  <4 x float> <float f0x3F860A42, float f0x3F385228, float f0x3A87BCF8, float 0.0>,
  <4 x float> <float f0x3F86B73B, float f0x3F351E7E, float f0x3A85D9C9, float 0.0>,
  <4 x float> <float f0x3F8741F2, float f0x3F31E4F7, float f0x3A83126F, float 0.0>,
  <4 x float> <float f0x3F87A758, float f0x3F2EA5EB, float f0x3A7DEC54, float 0.0>,
  <4 x float> <float f0x3F87E909, float f0x3F2B627E, float f0x3A73C5E0, float 0.0>,
  <4 x float> <float f0x3F880A0E, float f0x3F281BD0, float f0x3A687D82, float 0.0>,
  <4 x float> <float f0x3F880D6C, float f0x3F24D303, float f0x3A5CDF3F, float 0.0>,
  <4 x float> <float f0x3F87F62B, float f0x3F218937, float f0x3A51B717, float 0.0>,
  <4 x float> <float f0x3F87C62C, float f0x3F1E3F70, float f0x3A477B29, float 0.0>,
  <4 x float> <float f0x3F877B14, float f0x3F1AF5E2, float f0x3A3DB558, float 0.0>,
  <4 x float> <float f0x3F871198, float f0x3F17AC7B, float f0x3A33CF50, float 0.0>,
  <4 x float> <float f0x3F868668, float f0x3F146326, float f0x3A2932BF, float 0.0>,
  <4 x float> <float f0x3F85D639, float f0x3F1119CE, float f0x3A1D4952, float 0.0>,
  <4 x float> <float f0x3F84FF29, float f0x3F0DD065, float f0x3A0F9EB6, float 0.0>,
  <4 x float> <float f0x3F8403A1, float f0x3F0A87F8, float f0x3A00DEB8, float 0.0>,
  <4 x float> <float f0x3F82E6BA, float f0x3F074221, float f0x39E44666, float 0.0>,
  <4 x float> <float f0x3F81AB8C, float f0x3F04007A, float f0x39C90C07, float 0.0>,
  <4 x float> <float f0x3F805532, float f0x3F00C49C, float f0x39B24207, float 0.0>,
  <4 x float> <float f0x3F7DCA43, float f0x3EFB1EBA, float f0x39A116D7, float 0.0>,
  <4 x float> <float f0x3F7AB576, float f0x3EF4C067, float f0x39947518, float 0.0>,
  <4 x float> <float f0x3F776BFE, float f0x3EEE6D4B, float f0x398B2AC1, float 0.0>,
  <4 x float> <float f0x3F73EDD7, float f0x3EE82477, float f0x398405CF, float 0.0>,
  <4 x float> <float f0x3F703AFB, float f0x3EE1E4F7, float f0x397BA882, float 0.0>,
  <4 x float> <float f0x3F6C5671, float f0x3EDBB060, float f0x3970B279, float 0.0>,
  <4 x float> <float f0x3F684125, float f0x3ED585BE, float f0x39675B99, float 0.0>,
  <4 x float> <float f0x3F63F7F0, float f0x3ECF605B, float f0x395E4194, float 0.0>,
  <4 x float> <float f0x3F5F77AF, float f0x3EC93B7E, float f0x39540214, float 0.0>,
  <4 x float> <float f0x3F5ABD3B, float f0x3EC3126F, float f0x39473ABD, float 0.0>,
  <4 x float> <float f0x3F55C811, float f0x3EBCE2DF, float f0x3936AD07, float 0.0>,
  <4 x float> <float f0x3F50A04D, float f0x3EB6B20E, float f0x3923334B, float 0.0>,
  <4 x float> <float f0x3F4B4FC6, float f0x3EB08696, float f0x390E907C, float 0.0>,
  <4 x float> <float f0x3F45E050, float f0x3EAA6712, float f0x38F50F23, float 0.0>,
  <4 x float> <float f0x3F405BC0, float f0x3EA45A1D, float f0x38D1B717, float 0.0>,
  <4 x float> <float f0x3F3AC5FE, float f0x3E9E6190, float f0x38B4A27B, float 0.0>,
  <4 x float> <float f0x3F35248A, float f0x3E987FD9, float f0x389C7292, float 0.0>,
  <4 x float> <float f0x3F2F83A0, float f0x3E92BC65, float f0x3888509C, float 0.0>,
  <4 x float> <float f0x3F29EF7A, float f0x3E8D1EA8, float f0x386ECBB3, float 0.0>,
  <4 x float> <float f0x3F247454, float f0x3E87AE14, float f0x3851B715, float 0.0>,
  <4 x float> <float f0x3F1F1B9A, float f0x3E827052, float f0x38393870, float 0.0>,
  <4 x float> <float f0x3F19E298, float f0x3E7AC457, float f0x38259754, float 0.0>,
  <4 x float> <float f0x3F14C34F, float f0x3E70FB80, float f0x3815D20F, float 0.0>,
  <4 x float> <float f0x3F0FB7C2, float f0x3E677A63, float f0x3808E6EF, float 0.0>,
  <4 x float> <float f0x3F0AB9F5, float f0x3E5E353F, float f0x37FBA882, float 0.0>,
  <4 x float> <float f0x3F05C915, float f0x3E552851, float f0x37E7F913, float 0.0>,
  <4 x float> <float f0x3F00E86B, float f0x3E4C5685, float f0x37D669AF, float 0.0>,
  <4 x float> <float f0x3EF83050, float f0x3E43BE30, float f0x37C64E83, float 0.0>,
  <4 x float> <float f0x3EEEB0F8, float f0x3E3B5DA4, float f0x37B6FBC5, float 0.0>,
  <4 x float> <float f0x3EE55326, float f0x3E333333, float f0x37A7C5AC, float 0.0>,
  <4 x float> <float f0x3EDC16C8, float f0x3E2B3CA3, float f0x37981D08, float 0.0>,
  <4 x float> <float f0x3ED2FE82, float f0x3E237A59, float f0x3787E53C, float 0.0>,
  <4 x float> <float f0x3ECA0EC7, float f0x3E1BEEA9, float f0x376E3C89, float 0.0>,
  <4 x float> <float f0x3EC14C0B, float f0x3E149BE2, float f0x374B9041, float 0.0>,
  <4 x float> <float f0x3EB8BAC7, float f0x3E0D844D, float f0x3727C5AC, float 0.0>,
  <4 x float> <float f0x3EB05C93, float f0x3E06A804, float f0x3701BE6A, float 0.0>,
  <4 x float> <float f0x3EA8335B, float f0x3E000680, float f0x36B531A6, float 0.0>,
  <4 x float> <float f0x3EA0440D, float f0x3DF34282, float f0x3656BF95, float 0.0>,
  <4 x float> <float f0x3E98939A, float f0x3DE6F37C, float f0x35B2F4F9, float 0.0>,
  <4 x float> <float f0x3E9126E9, float f0x3DDB22D1, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E8A01C7, float f0x3DCFD2C1, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E8321F3, float f0x3DC4FE8D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E7906B2, float f0x3DBA9EAD, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E6C43C0, float f0x3DB0ABA0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E5FF2E5, float f0x3DA71DE7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E541143, float f0x3D9DF16D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E48A017, float f0x3D95258C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E3D9D6A, float f0x3D8CB7DF, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E33073D, float f0x3D84A602, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E28DB8C, float f0x3D79DB23, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E1F1873, float f0x3D6B184A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E15BD51, float f0x3D5CFFF6, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E0CCA2E, float f0x3D4F8F4A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3E043F08, float f0x3D42C36C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DF837B5, float f0x3D369985, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DE8BBEE, float f0x3D2B0B31, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DDA0A52, float f0x3D20178D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DCC2A80, float f0x3D15C3F7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DBF241E, float f0x3D0C15CD, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DB2FEC5, float f0x3D03126F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3DA7BBB1, float f0x3CF57426, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D9D4B90, float f0x3CE600FB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D939D2B, float f0x3CD7B0AC, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D8A9F4B, float f0x3CCA6889, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D8240B8, float f0x3CBE0DED, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D74F807, float f0x3CB29787, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D66881F, float f0x3CA7F1F7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D58F829, float f0x3C9DF35B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D4C0E99, float f0x3C9471D7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D3F91E6, float f0x3C8B4396, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D3356E7, float f0x3C8248AA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D276CEC, float f0x3C7317A5, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D1BF20E, float f0x3C624631, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D11046D, float f0x3C5248F8, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3D06C227, float f0x3C434C1B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CFA61C1, float f0x3C3557DB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CE87E59, float f0x3C2851B9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CD7D122, float f0x3C1C319B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CC85122, float f0x3C10EF79, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CB9F55A, float f0x3C06833C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CACB8F6, float f0x3BF9D0E9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3CA08FED, float f0x3BE82CD8, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C95666F, float f0x3BD7FD4F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C8B28AD, float f0x3BC92558, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C81C2E3, float f0x3BBB8801, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C725471, float f0x3BAF14D4, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C629CC3, float f0x3BA3B3C6, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C5426B3, float f0x3B993C85, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C46B98D, float f0x3B8F86BB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C3A1BC5, float f0x3B866A12, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C2E26BA, float f0x3B7B8E8E, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C22D68B, float f0x3B6B3717, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C182E77, float f0x3B5BD275, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C0E31C1, float f0x3B4D655B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3C04E3A6, float f0x3B3FF477, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BF875AE, float f0x3B337259, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BE848B6, float f0x3B27C398, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BD929EE, float f0x3B1CD7F9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BCB02D9, float f0x3B129F3F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BBDBCF1, float f0x3B090929, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BB144E9, float f0x3B0007C0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3BA59023, float f0x3AEF26BF, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B9A955C, float f0x3ADF4AA9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B904B4B, float f0x3AD06DD2, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B86A8A0, float f0x3AC282C7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B7B4263, float f0x3AB577FA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B6A5719, float f0x3AA93FC4, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B5A84FA, float f0x3A9DD2A0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B4BC19F, float f0x3A93290A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B3E02A3, float f0x3A893B7E, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B313B6E, float f0x3A8000E9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B255940, float f0x3A6ED77A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B1A4863, float f0x3A5EDB79, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B0FF51A, float f0x3A4FF154, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3B064BB4, float f0x3A41FC8F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3AFA792D, float f0x3A34E6AB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3AE97F24, float f0x3A28A3CE, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3AD9980C, float f0x3A1D277F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3ACAB28E, float f0x3A126543, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3ABCBD69, float f0x3A08509C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3AAFA459, float f0x39FDB5C9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3AA35A0D, float f0x39EBF510, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A97D7D6, float f0x39DB5558, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A8D16FF, float f0x39CBCCE7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A8310BB, float f0x39BD5206, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A737668, float f0x39AFD669, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A6214EA, float f0x39A348D3, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A51E971, float f0x39979B26, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A42E076, float f0x398CBF46, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A34E664, float f0x3982A70F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A27E846, float f0x397289A2, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A1BD85C, float f0x39611D3A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A10AB02, float f0x3950F813, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3A065487, float f0x3942094F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39F9927F, float f0x3934400E, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39E7F91E, float f0x39278A1B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39D7C02A, float f0x391BD2B1, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39C8CAE5, float f0x3911050E, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39BAFCA2, float f0x39070C79, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39AE38B3, float f0x38FBA882, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39A26718, float f0x38EA961D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x399775C5, float f0x38DAC7A9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x398D50F7, float f0x38CC20A7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3983E4EA, float f0x38BE8481, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39763BA7, float f0x38B1D6A7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3965D144, float f0x38A5FB8B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x395675FA, float f0x389AE436, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39481C5B, float f0x389086FF, float f0x00000000, float 0.0>,
  <4 x float> <float f0x393AB711, float f0x3886DA3C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x392E38AF, float f0x387BA882, float f0x00000000, float 0.0>,
  <4 x float> <float f0x39228DD5, float f0x386ACE13, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3917A5A5, float f0x385B0CD0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x390D7693, float f0x384C56FC, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3903F724, float f0x383E9ED9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38F63BA0, float f0x3831D6A7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38E5BF04, float f0x3825EE58, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38D6615C, float f0x381AD54F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38C80E81, float f0x38107CFD, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38BAB258, float f0x3806D6D3, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38AE38B2, float f0x37FBA882, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38A28E4F, float f0x37EACEC0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3897A6C5, float f0x37DB0E71, float f0x00000000, float 0.0>,
  <4 x float> <float f0x388D781F, float f0x37CC5938, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3883F873, float f0x37BEA0BA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38763BA5, float f0x37B1D6A7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3865B924, float f0x37A5EA1D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38565354, float f0x379ACB32, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3847F84C, float f0x37906CF2, float f0x00000000, float 0.0>,
  <4 x float> <float f0x383A9620, float f0x3786C272, float f0x00000000, float 0.0>,
  <4 x float> <float f0x382E1AF5, float f0x377B7D8F, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38227580, float f0x376AAAE9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x38179736, float f0x375AF7FB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x380D725B, float f0x374C50E3, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3803F926, float f0x373EA1BD, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37F63BA5, float f0x3731D6A7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37E5A4EF, float f0x3725DB85, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37D61D15, float f0x371AA405, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37C798B6, float f0x371027EA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37BA0C65, float f0x37065EF7, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37AD6CB6, float f0x36FA81E0, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37A1AADD, float f0x36E9863A, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3796B68D, float f0x36D9B374, float f0x00000000, float 0.0>,
  <4 x float> <float f0x378C8228, float f0x36CAF5EE, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37830023, float f0x36BD3A0B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x377445BC, float f0x36B06C28, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3763BB54, float f0x36A479E4, float f0x00000000, float 0.0>,
  <4 x float> <float f0x37544E10, float f0x36995599, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3745ECB8, float f0x368EF2CA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x373885F1, float f0x368544FA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x372C0882, float f0x36787F56, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3720625E, float f0x3667ABB5, float f0x00000000, float 0.0>,
  <4 x float> <float f0x371584F0, float f0x3657FA02, float f0x00000000, float 0.0>,
  <4 x float> <float f0x370B6420, float f0x364958C3, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3701F3D3, float f0x363BB67B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36F24FD6, float f0x362F01AA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36E1E785, float f0x3623280B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36D29A10, float f0x36181AB5, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36C45652, float f0x360DCD49, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36B70B1B, float f0x3604335D, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36AAA746, float f0x35F68118, float f0x00000000, float 0.0>,
  <4 x float> <float f0x369F18E2, float f0x35E5CFC6, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3694518A, float f0x35D63DFA, float f0x00000000, float 0.0>,
  <4 x float> <float f0x368A4542, float f0x35C7BA62, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3680E817, float f0x35BA33BF, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36705C50, float f0x35AD98E3, float f0x00000000, float 0.0>,
  <4 x float> <float f0x366015C4, float f0x35A1D7A9, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3650E80E, float f0x3596E142, float f0x00000000, float 0.0>,
  <4 x float> <float f0x3642C20F, float f0x358CA951, float f0x00000000, float 0.0>,
  <4 x float> <float f0x363592A1, float f0x35832373, float f0x00000000, float 0.0>,
  <4 x float> <float f0x362948A6, float f0x357486A2, float f0x00000000, float 0.0>,
  <4 x float> <float f0x361DD258, float f0x3563F81B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x36132167, float f0x355486AB, float f0x00000000, float 0.0>,
  <4 x float> <float f0x360929F8, float f0x35462130, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35FFC061, float f0x3538B68C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35EE7062, float f0x352C359B, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35DE4B1D, float f0x35208C66, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35CF3C31, float f0x3515AC3C, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35C132C8, float f0x350B88EF, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35B41DFB, float f0x3502164E, float f0x00000000, float 0.0>,
  <4 x float> <float f0x35A7ECE1, float f0x34F2904B, float f0x00000000, float 0.0>,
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

declare float @pbrt_cpu_expf(float) nounwind memory(none)
declare <4 x float> @pbrt_cpu_exp4f(<4 x float>) nounwind memory(none)

; v4 util/math.h keeps FastExp in the active renderer precision.
define dso_local float @pbrt_fast_exp(float %x) nounwind memory(none) alwaysinline {
entry:
  %r = call float @pbrt_cpu_expf(float %x)
  ret float %r
}

define dso_local <4 x float> @pbrt_fast_exp4(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %r = call <4 x float> @pbrt_cpu_exp4f(<4 x float> %x)
  ret <4 x float> %r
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
  %l = fmul float %lambda_nm, f0x3089705F
  %l2 = fmul float %l, %l
  %l4 = fmul float %l2, %l2
  %l5 = fmul float %l4, %l
  %hc = fmul float f0x085C305E, f0x4D8EF3C2
  %lkb = fmul float %l, f0x19858735
  %lkbT = fmul float %lkb, %T
  %arg = fdiv float %hc, %lkbT
  %ex = call float @pbrt_fast_exp(float %arg)
  %exm1 = fsub float %ex, 1.0
  %den = fmul float %l5, %exm1
  %bad_d = fcmp ule float %den, 0.0
  br i1 %bad_d, label %ret0, label %div_ok
div_ok:
  %num = fmul float 2.0, %hc
  %num2 = fmul float %num, f0x4D8EF3C2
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
  %lmax_m = fdiv float f0x3B3DE88C, %T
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
  %lmax_m = fdiv float f0x3B3DE88C, %T
  %lmax_nm = fmul float %lmax_m, 1000000000.0
  %peak = call float @pbrt_blackbody(float %lmax_nm, float %T)
  %bad_p = fcmp ule float %peak, 0.0
  br i1 %bad_p, label %ret0, label %eval4
eval4:
  %scale = fdiv float 1.0, %peak
  %l = fmul <4 x float> %lams, <float f0x3089705F, float f0x3089705F, float f0x3089705F, float f0x3089705F>
  %l2 = fmul <4 x float> %l, %l
  %l4 = fmul <4 x float> %l2, %l2
  %l5 = fmul <4 x float> %l4, %l
  %hc = fmul float f0x085C305E, f0x4D8EF3C2
  %hc0 = insertelement <4 x float> poison, float %hc, i32 0
  %vhc = shufflevector <4 x float> %hc0, <4 x float> poison, <4 x i32> zeroinitializer
  %t0 = insertelement <4 x float> poison, float %T, i32 0
  %vt = shufflevector <4 x float> %t0, <4 x float> poison, <4 x i32> zeroinitializer
  %lkb = fmul <4 x float> %l, <float f0x19858735, float f0x19858735, float f0x19858735, float f0x19858735>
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
  %num2 = fmul float %num, f0x4D8EF3C2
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

%struct.PbrtSpectrumCurve = type { ptr, i32, i32, [0 x float] }
declare float @pbrt_named_spectrum_eval(i32, float) nounwind memory(read)

define dso_local float @pbrt_curve_eval(ptr captures(none) %curve, float %lambda) nounwind memory(read) {
entry:
  %missing = icmp eq ptr %curve, null
  br i1 %missing, label %zero, label %check
check:
  %np = getelementptr %struct.PbrtSpectrumCurve, ptr %curve, i64 0, i32 2
  %n = load i32, ptr %np, align 4
  %named = icmp slt i32 %n, 0
  br i1 %named, label %builtin, label %user
builtin:
  %id = sub i32 -1, %n
  %v = call float @pbrt_named_spectrum_eval(i32 %id, float %lambda)
  ret float %v
user:
  %pairs = getelementptr %struct.PbrtSpectrumCurve, ptr %curve, i64 0, i32 3
  %u = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %n, float %lambda)
  ret float %u
zero:
  ret float 0.0
}

define dso_local <4 x float> @pbrt_curve_sample(ptr captures(none) %curve, <4 x float> %lams) nounwind memory(read) {
entry:
  %l0 = extractelement <4 x float> %lams, i32 0
  %l1 = extractelement <4 x float> %lams, i32 1
  %l2 = extractelement <4 x float> %lams, i32 2
  %l3 = extractelement <4 x float> %lams, i32 3
  %v0 = call float @pbrt_curve_eval(ptr %curve, float %l0)
  %v1 = call float @pbrt_curve_eval(ptr %curve, float %l1)
  %v2 = call float @pbrt_curve_eval(ptr %curve, float %l2)
  %v3 = call float @pbrt_curve_eval(ptr %curve, float %l3)
  %a = insertelement <4 x float> poison, float %v0, i32 0
  %b = insertelement <4 x float> %a, float %v1, i32 1
  %c = insertelement <4 x float> %b, float %v2, i32 2
  %r = insertelement <4 x float> %c, float %v3, i32 3
  ret <4 x float> %r
}

; Evaluate interleaved (lambda, value) pairs with linear interpolation matching pbrt-v4
define dso_local float @pbrt_piecewise_linear_eval(ptr readonly captures(none) %pairs, i32 %nfloats, float %lambda) nounwind memory(read) {
entry:
  %result = call float @scaled_piecewise_eval(ptr %pairs, i32 %nfloats, float %lambda, float 1.0)
  ret float %result
}

; PiecewiseLinearSpectrum::Scale rounds each knot before interpolation.
define internal float @scaled_piecewise_eval(ptr captures(none) %pairs, i32 %nfloats, float %lambda, float %scale) nounwind memory(read) {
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
  %single = fmul float %v_only, %scale
  ret float %single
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
  %knot0 = load float, ptr %p_v0, align 4
  %val0 = fmul float %knot0, %scale
  %lam1 = load float, ptr %p_l1, align 4
  %knot1 = load float, ptr %p_v1, align 4
  %val1 = fmul float %knot1, %scale
  %num = fsub float %lambda, %lam0
  %den = fsub float %lam1, %lam0
  %den_z = fcmp ueq float %den, 0.0
  br i1 %den_z, label %ret_v0, label %do_lerp
ret_v0:
  ret float %val0
do_lerp:
  %t = fdiv float %num, %den
  %res = call float @pbrt_lerp(float %t, float %val0, float %val1)
  ret float %res
}

; ============================================================================
; SampledWavelengths (Visible importance sampling + CIE XYZ / Y conversion)
; ============================================================================

declare float @pbrt_cpu_atanhf(float) nounwind memory(none)
declare float @pbrt_cpu_coshf(float) nounwind memory(none)

define dso_local float @pbrt_sample_visible_wavelength(float %u) nounwind memory(none) {
entry:
  ; Round both products separately. The FP32 endpoint then has a positive PDF.
  %scaled = fmul float f0x3FE9EB96, %u
  %x = fsub float f0x3F5B5E7F, %scaled
  %ath = call float @pbrt_cpu_atanhf(float %x)
  %offset = fmul float f0x430AE38E, %ath
  %lambda = fsub float 538.0, %offset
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
  %arg = fmul float f0x3BEBEDFA, %d
  %ch = call float @pbrt_cpu_coshf(float %arg)
  %ch2 = fmul float %ch, %ch
  %res = fdiv float f0x3B811979, %ch2 ; 0.0039398042 / cosh^2(...)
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

; PixelSensor divides L by PDF first. SampledSpectrum::ToXYZ divides
; after multiplying by the matching curve. The call-site flag is constant.
; Accumulate in wavelength order with separate product rounding (CPU v4).
define internal <4 x float> @swl_to_lut_sum4(ptr noalias captures(none) %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl, i1 %sensor) alwaysinline nounwind memory(read) {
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

  br i1 %sensor, label %sensor_rgb, label %to_xyz
sensor_rgb:
  %wv = call <4 x float> @pbrt_spec_safe_div(<4 x float> %spec, <4 x float> %pdfs)
  %w0 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> splat (i32 0)
  %a0 = fmul <4 x float> %xyz0, %w0
  %w1 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> splat (i32 1)
  %a1 = fmul <4 x float> %xyz1, %w1
  %w2 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> splat (i32 2)
  %a2 = fmul <4 x float> %xyz2, %w2
  %w3 = shufflevector <4 x float> %wv, <4 x float> poison, <4 x i32> splat (i32 3)
  %a3 = fmul <4 x float> %xyz3, %w3
  br label %accumulate
to_xyz:
  %l0 = shufflevector <4 x float> %spec, <4 x float> poison, <4 x i32> splat (i32 0)
  %pdf0 = shufflevector <4 x float> %pdfs, <4 x float> poison, <4 x i32> splat (i32 0)
  %m0 = fmul <4 x float> %xyz0, %l0
  %b0 = call <4 x float> @pbrt_spec_safe_div(<4 x float> %m0, <4 x float> %pdf0)
  %l1 = shufflevector <4 x float> %spec, <4 x float> poison, <4 x i32> splat (i32 1)
  %pdf1 = shufflevector <4 x float> %pdfs, <4 x float> poison, <4 x i32> splat (i32 1)
  %m1 = fmul <4 x float> %xyz1, %l1
  %b1 = call <4 x float> @pbrt_spec_safe_div(<4 x float> %m1, <4 x float> %pdf1)
  %l2 = shufflevector <4 x float> %spec, <4 x float> poison, <4 x i32> splat (i32 2)
  %pdf2 = shufflevector <4 x float> %pdfs, <4 x float> poison, <4 x i32> splat (i32 2)
  %m2 = fmul <4 x float> %xyz2, %l2
  %b2 = call <4 x float> @pbrt_spec_safe_div(<4 x float> %m2, <4 x float> %pdf2)
  %l3 = shufflevector <4 x float> %spec, <4 x float> poison, <4 x i32> splat (i32 3)
  %pdf3 = shufflevector <4 x float> %pdfs, <4 x float> poison, <4 x i32> splat (i32 3)
  %m3 = fmul <4 x float> %xyz3, %l3
  %b3 = call <4 x float> @pbrt_spec_safe_div(<4 x float> %m3, <4 x float> %pdf3)
  br label %accumulate
accumulate:
  %v0 = phi <4 x float> [ %a0, %sensor_rgb ], [ %b0, %to_xyz ]
  %v1 = phi <4 x float> [ %a1, %sensor_rgb ], [ %b1, %to_xyz ]
  %v2 = phi <4 x float> [ %a2, %sensor_rgb ], [ %b2, %to_xyz ]
  %v3 = phi <4 x float> [ %a3, %sensor_rgb ], [ %b3, %to_xyz ]
  %s1 = fadd <4 x float> %v0, %v1
  %s2 = fadd <4 x float> %s1, %v2
  %s3 = fadd <4 x float> %s2, %v3
  ret <4 x float> %s3
}

define dso_local ptr @pbrt_spectrum_cie_xyz_lut() nounwind memory(none) {
entry:
  ret ptr @g_spec_CIE_XYZ
}

; SampledSpectrum -> unscaled Sensor RGB using arbitrary [472 x <4 x float>] LUT (r_bar, g_bar, b_bar, 0)
define dso_local %struct.Vec3f @pbrt_swl_to_lut4(ptr noalias captures(none) %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl) nounwind memory(read) {
entry:
  %sum = call <4 x float> @swl_to_lut_sum4(ptr %lut472, <4 x float> %spec, %struct.SampledWavelengths %swl, i1 true)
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
  %sum = call <4 x float> @swl_to_lut_sum4(ptr @g_spec_CIE_XYZ, <4 x float> %spec, %struct.SampledWavelengths %swl, i1 true)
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
  %sum = call <4 x float> @swl_to_lut_sum4(ptr @g_spec_CIE_XYZ, <4 x float> %spec, %struct.SampledWavelengths %swl, i1 false)
  %avg = fmul <4 x float> %sum, splat (float 0.25)
  %scaled = fdiv <4 x float> %avg, splat (float f0x42D5B6BB)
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
  %v0a = insertelement <4 x float> poison, float %c0, i32 0
  %vc0 = shufflevector <4 x float> %v0a, <4 x float> poison, <4 x i32> zeroinitializer
  %v1a = insertelement <4 x float> poison, float %c1, i32 0
  %vc1 = shufflevector <4 x float> %v1a, <4 x float> poison, <4 x i32> zeroinitializer
  %v2a = insertelement <4 x float> poison, float %c2, i32 0
  %vc2 = shufflevector <4 x float> %v2a, <4 x float> poison, <4 x i32> zeroinitializer
  ; x = (c0 * lam + c1) * lam + c2
  %t0 = call <4 x float> @llvm.fma.v4f32(<4 x float> %vc0, <4 x float> %lams, <4 x float> %vc1)
  %x = call <4 x float> @llvm.fma.v4f32(<4 x float> %t0, <4 x float> %lams, <4 x float> %vc2)
  ; s(x) = 0.5 + x / (2 * sqrt(1 + x*x))
  %x2 = fmul <4 x float> %x, %x
  %opx2 = fadd <4 x float> %x2, <float 1.0, float 1.0, float 1.0, float 1.0>
  %den_sig = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %opx2)
  %twice = fmul <4 x float> %den_sig, <float 2.0, float 2.0, float 2.0, float 2.0>
  %ratio = fdiv <4 x float> %x, %twice
  %s0 = fadd <4 x float> %ratio, <float 0.5, float 0.5, float 0.5, float 0.5>
  %phi = fcmp oge <4 x float> %x, <float f0x7F800000, float f0x7F800000, float f0x7F800000, float f0x7F800000>
  %plo = fcmp ole <4 x float> %x, <float f0xFF800000, float f0xFF800000, float f0xFF800000, float f0xFF800000>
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
  %r = call float @pbrt_clampf(float %r0, float 0.0, float f0x7149F2CA)
  %g = call float @pbrt_clampf(float %g0, float 0.0, float f0x7149F2CA)
  %b = call float @pbrt_clampf(float %b0, float 0.0, float f0x7149F2CA)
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
  %t0 = call <4 x float> @llvm.fma.v4f32(<4 x float> %vc0, <4 x float> %lams, <4 x float> %vc1)
  %x = call <4 x float> @llvm.fma.v4f32(<4 x float> %t0, <4 x float> %lams, <4 x float> %vc2)
  %x2 = fmul <4 x float> %x, %x
  %opx2 = fadd <4 x float> %x2, <float 1.0, float 1.0, float 1.0, float 1.0>
  %den_sig = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %opx2)
  %twice = fmul <4 x float> %den_sig, <float 2.0, float 2.0, float 2.0, float 2.0>
  %ratio = fdiv <4 x float> %x, %twice
  %s0 = fadd <4 x float> %ratio, <float 0.5, float 0.5, float 0.5, float 0.5>
  %phi = fcmp oge <4 x float> %x, <float f0x7F800000, float f0x7F800000, float f0x7F800000, float f0x7F800000>
  %plo = fcmp ole <4 x float> %x, <float f0xFF800000, float f0xFF800000, float f0xFF800000, float f0xFF800000>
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
  %c2_ext = select i1 %is_r0, float f0xFF800000, float f0x7F800000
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
  %bk2 = insertvalue %struct.RGBSigmoidPoly %bk1, float f0xFF800000, 2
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
  ; As in the CPU table, round both Lerp products before adding.
  %c00_hi = fmul <3 x float> %vdx, %v100
  %c00_lo = fmul <3 x float> %vomx, %v000
  %c00 = fadd <3 x float> %c00_lo, %c00_hi
  %c10_hi = fmul <3 x float> %vdx, %v110
  %c10_lo = fmul <3 x float> %vomx, %v010
  %c10 = fadd <3 x float> %c10_lo, %c10_hi
  %c01_hi = fmul <3 x float> %vdx, %v101
  %c01_lo = fmul <3 x float> %vomx, %v001
  %c01 = fadd <3 x float> %c01_lo, %c01_hi
  %c11_hi = fmul <3 x float> %vdx, %v111
  %c11_lo = fmul <3 x float> %vomx, %v011
  %c11 = fadd <3 x float> %c11_lo, %c11_hi
  %c0y_hi = fmul <3 x float> %vdy, %c10
  %c0y_lo = fmul <3 x float> %vomy, %c00
  %c0y = fadd <3 x float> %c0y_lo, %c0y_hi
  %c1y_hi = fmul <3 x float> %vdy, %c11
  %c1y_lo = fmul <3 x float> %vomy, %c01
  %c1y = fadd <3 x float> %c1y_lo, %c1y_hi
  %cv_v_hi = fmul <3 x float> %vdz, %c1y
  %cv_v_lo = fmul <3 x float> %vomz, %c0y
  %cv_v = fadd <3 x float> %cv_v_lo, %cv_v_hi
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
  %s = fsub float 1.0, %x
  %z0 = fsub float %s, %y
  %Z = fdiv float %z0, %y
  %r = call %struct.Vec3f @pbrt_vec3_make(float %X, float 1.0, float %Z)
  ret %struct.Vec3f %r
}

declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) memory(none)
declare float @llvm.fma.f32(float, float, float)

define internal void @store_columns(ptr %m, %struct.Vec3f %u, %struct.Vec3f %v, %struct.Vec3f %w) nounwind {
entry:
  %u0 = extractvalue %struct.Vec3f %u, 0
  %v0 = extractvalue %struct.Vec3f %v, 0
  %w0 = extractvalue %struct.Vec3f %w, 0
  %r0 = call %struct.Vec3f @pbrt_vec3_make(float %u0, float %v0, float %w0)
  %p0 = getelementptr %struct.Vec3f, ptr %m, i64 0
  store %struct.Vec3f %r0, ptr %p0, align 4
  %u1 = extractvalue %struct.Vec3f %u, 1
  %v1 = extractvalue %struct.Vec3f %v, 1
  %w1 = extractvalue %struct.Vec3f %w, 1
  %r1 = call %struct.Vec3f @pbrt_vec3_make(float %u1, float %v1, float %w1)
  %p1 = getelementptr %struct.Vec3f, ptr %m, i64 1
  store %struct.Vec3f %r1, ptr %p1, align 4
  %u2 = extractvalue %struct.Vec3f %u, 2
  %v2 = extractvalue %struct.Vec3f %v, 2
  %w2 = extractvalue %struct.Vec3f %w, 2
  %r2 = call %struct.Vec3f @pbrt_vec3_make(float %u2, float %v2, float %w2)
  %p2 = getelementptr %struct.Vec3f, ptr %m, i64 2
  store %struct.Vec3f %r2, ptr %p2, align 4
  ret void
}

; The built-in primaries are well scaled. Keep v4's determinant and
; cofactor order, including the signs of the compensated products.
define internal i32 @invert_color_matrix(ptr %m, ptr %out) nounwind {
entry:
  %p1 = getelementptr %struct.Vec3f, ptr %m, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %m, i64 2
  %a = load %struct.Vec3f, ptr %m, align 4
  %b = load %struct.Vec3f, ptr %p1, align 4
  %c = load %struct.Vec3f, ptr %p2, align 4
  %u = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %b, %struct.Vec3f %c)
  %v = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %c, %struct.Vec3f %a)
  %w = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b)
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %bz = extractvalue %struct.Vec3f %b, 2
  %cx = extractvalue %struct.Vec3f %c, 0
  %cz = extractvalue %struct.Vec3f %c, 2
  %minor0 = extractvalue %struct.Vec3f %u, 0
  %minor1 = call float @pbrt_diff_of_products(float %bx, float %cz, float %bz, float %cx)
  %minor2 = extractvalue %struct.Vec3f %u, 2
  %part = call float @pbrt_diff_of_products(float %ax, float %minor0, float %ay, float %minor1)
  %det = call float @llvm.fma.f32(float %az, float %minor2, float %part)
  %ok = fcmp one float %det, 0.0
  br i1 %ok, label %invert, label %singular
invert:
  %scale = fdiv float 1.0, %det
  %x = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %u, float %scale)
  %y = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v, float %scale)
  %z = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %w, float %scale)
  call void @store_columns(ptr %out, %struct.Vec3f %x, %struct.Vec3f %y, %struct.Vec3f %z)
  ret i32 1
singular:
  ret i32 0
}

; Scale each primary by the white point in the primary basis.
define internal i32 @primary_matrices(%struct.Vec3f %r, %struct.Vec3f %g, %struct.Vec3f %b, %struct.Vec3f %white, ptr %to_xyz, ptr %to_rgb) nounwind {
entry:
  %raw = alloca %struct.SquareMatrix3, align 8
  %inv = alloca %struct.SquareMatrix3, align 8
  call void @store_columns(ptr %raw, %struct.Vec3f %r, %struct.Vec3f %g, %struct.Vec3f %b)
  %result = call i32 @invert_color_matrix(ptr %raw, ptr %inv)
  %ok = icmp ne i32 %result, 0
  br i1 %ok, label %solve, label %singular
solve:
  %c = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %inv, %struct.Vec3f %white)
  %x = extractvalue %struct.Vec3f %c, 0
  %y = extractvalue %struct.Vec3f %c, 1
  %z = extractvalue %struct.Vec3f %c, 2
  %u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %r, float %x)
  %v = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %g, float %y)
  %w = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %b, float %z)
  call void @store_columns(ptr %to_xyz, %struct.Vec3f %u, %struct.Vec3f %v, %struct.Vec3f %w)
  %out = call i32 @invert_color_matrix(ptr %to_xyz, ptr %to_rgb)
  ret i32 %out
singular:
  ret i32 0
}

; Bradford chromatic adaptation matrices matching pbrt-v4 util/color.h
@g_wb_lms_from_xyz = private unnamed_addr constant [9 x float] [
  float f0x3F652546, float f0x3E886595, float f0xBE25460B,
  float f0xBF400D1B, float f0x3FDB53F8, float f0x3D1652BD,
  float f0x3D1F559B, float f0xBD8C49BA, float f0x3F83C9EF
], align 4

@g_wb_xyz_from_lms = private unnamed_addr constant [9 x float] [
  float f0x3F7CAB93, float f0xBE169553, float f0x3E23CD57,
  float f0x3EDD5715, float f0x3F04B33E, float f0x3D49E592,
  float f0xBC0BBBCB, float f0x3D2403EB, float f0x3F77EEC4
], align 4

define dso_local void @pbrt_white_balance_mat(%struct.Vec2f %source, %struct.Vec2f %target, ptr %out) nounwind {
entry:
  %diag = alloca %struct.SquareMatrix3, align 4
  %tmp1 = alloca %struct.SquareMatrix3, align 4
  %sxyz = call %struct.Vec3f @xyz_from_xy(%struct.Vec2f %source)
  %txyz = call %struct.Vec3f @xyz_from_xy(%struct.Vec2f %target)
  %slms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_wb_lms_from_xyz, %struct.Vec3f %sxyz)
  %tlms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_wb_lms_from_xyz, %struct.Vec3f %txyz)
  %s0 = extractvalue %struct.Vec3f %slms, 0
  %s1 = extractvalue %struct.Vec3f %slms, 1
  %s2 = extractvalue %struct.Vec3f %slms, 2
  %t0 = extractvalue %struct.Vec3f %tlms, 0
  %t1 = extractvalue %struct.Vec3f %tlms, 1
  %t2 = extractvalue %struct.Vec3f %tlms, 2
  %z0 = fcmp oeq float %s0, 0.0
  %z1 = fcmp oeq float %s1, 0.0
  %z2 = fcmp oeq float %s2, 0.0
  %q0 = fdiv float %t0, %s0
  %q1 = fdiv float %t1, %s1
  %q2 = fdiv float %t2, %s2
  %d0 = select i1 %z0, float 1.0, float %q0
  %d1 = select i1 %z1, float 1.0, float %q1
  %d2 = select i1 %z2, float 1.0, float %q2
  store [9 x float] zeroinitializer, ptr %diag, align 4
  %dp0 = getelementptr float, ptr %diag, i64 0
  %dp4 = getelementptr float, ptr %diag, i64 4
  %dp8 = getelementptr float, ptr %diag, i64 8
  store float %d0, ptr %dp0, align 4
  store float %d1, ptr %dp4, align 4
  store float %d2, ptr %dp8, align 4
  call void @pbrt_mat3_mul(ptr @g_wb_xyz_from_lms, ptr %diag, ptr %tmp1)
  call void @pbrt_mat3_mul(ptr %tmp1, ptr @g_wb_lms_from_xyz, ptr %out)
  ret void
}

define internal float @daylight_interpolate(ptr %xs, ptr %ys, i32 %n, float %lam) nounwind memory(read) {
entry:
  %bad = icmp sle i32 %n, 0
  br i1 %bad, label %ret0, label %chk_rng
chk_rng:
  %l0 = load float, ptr %xs, align 4
  %nm1 = sub i32 %n, 1
  %nm1_64 = sext i32 %nm1 to i64
  %lnp = getelementptr float, ptr %xs, i64 %nm1_64
  %ln = load float, ptr %lnp, align 4
  %lt0 = fcmp olt float %lam, %l0
  %gtn = fcmp ogt float %lam, %ln
  %oob = or i1 %lt0, %gtn
  br i1 %oob, label %ret0, label %loop
loop:
  %i = phi i32 [ 0, %chk_rng ], [ %i1, %next ]
  %done = icmp sge i32 %i, %nm1
  br i1 %done, label %ret_last, label %step
step:
  %i64 = sext i32 %i to i64
  %x0p = getelementptr float, ptr %xs, i64 %i64
  %x1p = getelementptr float, ptr %x0p, i64 1
  %la = load float, ptr %x0p, align 4
  %lb = load float, ptr %x1p, align 4
  %le_b = fcmp ole float %lam, %lb
  br i1 %le_b, label %interp, label %next
interp:
  %y0p = getelementptr float, ptr %ys, i64 %i64
  %y1p = getelementptr float, ptr %y0p, i64 1
  %va = load float, ptr %y0p, align 4
  %vb = load float, ptr %y1p, align 4
  %den = fsub float %lb, %la
  %zden = fcmp ole float %den, 0.0
  %num = fsub float %lam, %la
  %t0 = fdiv float %num, %den
  %t = select i1 %zden, float 0.0, float %t0
  %res = call float @pbrt_lerp(float %t, float %va, float %vb)
  ret float %res
next:
  %i1 = add i32 %i, 1
  br label %loop
ret_last:
  %ylp = getelementptr float, ptr %ys, i64 %nm1_64
  %yl = load float, ptr %ylp, align 4
  ret float %yl
ret0:
  ret float 0.0
}

; Populate [471 x float] with Spectra::D(temp_k) over 360..830nm matching v4/src/pbrt/util/spectrum.cpp
define dso_local void @pbrt_build_daylight(float %temp_k, ptr %out471) nounwind {
entry:
  %svals = alloca [107 x float], align 4
  %scaled = fmul float %temp_k, f0x3FB82A99
  %cct = fdiv float %scaled, f0x3FB81062
  %lt4k = fcmp olt float %cct, 4000.0
  br i1 %lt4k, label %bb_loop, label %cie_d
bb_loop:
  %bi = phi i32 [ 0, %entry ], [ %bi1, %bb_loop ]
  %blam_i = add i32 %bi, 360
  %blam_f = sitofp i32 %blam_i to float
  %bv = call float @pbrt_blackbody_normalized(float %blam_f, float %cct)
  %bi64 = zext nneg i32 %bi to i64
  %bdst = getelementptr float, ptr %out471, i64 %bi64
  store float %bv, ptr %bdst, align 4
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, 471
  br i1 %bmore, label %bb_loop, label %done
cie_d:
  %t_sq = fmul float %cct, %cct
  %t_cube = fmul float %t_sq, %cct
  %le7k = fcmp ole float %cct, 7000.0
  %c3 = select i1 %le7k, float f0xCF894C9F, float f0xCEEF2E79
  %c2 = select i1 %le7k, float f0x4A3523E0, float f0x49E82740
  %c1 = select i1 %le7k, float f0x42C63852, float f0x43777AE2
  %c0 = select i1 %le7k, float f0x3E79EBA7, float f0x3E72BA9D
  %x3 = fdiv float %c3, %t_cube
  %x2 = fdiv float %c2, %t_sq
  %x1 = fdiv float %c1, %cct
  %x32 = fadd float %x3, %x2
  %x321 = fadd float %x32, %x1
  %x = fadd float %x321, %c0
  %mx = fmul float -3.0, %x
  %mx2 = fmul float %mx, %x
  %y0 = fmul float f0x4037AE14, %x
  %y1 = fadd float %mx2, %y0
  %y = fsub float %y1, f0x3E8CCCCD
  %ma.mul = fmul float f0x3E832CA5, %x
  %ma = fadd float f0x3CC56D5D, %ma.mul
  %M.mul = fmul float f0xBF3BEDFA, %y
  %M = fadd float %ma, %M.mul
  %m1a.mul = fmul float f0xBFE29931, %x
  %m1a = fadd float f0xBFACFDF4, %m1a.mul
  %m1n.mul = fmul float f0x40BD2A30, %y
  %m1n = fadd float %m1a, %m1n.mul
  %M1 = fdiv float %m1n, %M
  %m2a.mul = fmul float f0xC1FB8A09, %x
  %m2a = fadd float f0x3CF5C28F, %m2a.mul
  %m2n.mul = fmul float f0x41F092D7, %y
  %m2n = fadd float %m2a, %m2n.mul
  %M2 = fdiv float %m2n, %M
  br label %sv_loop
sv_loop:
  %si = phi i32 [ 0, %cie_d ], [ %si1, %sv_loop ]
  %si64 = zext nneg i32 %si to i64
  %s0p = getelementptr [107 x float], ptr @g_spec_CIE_S0, i64 0, i64 %si64
  %s1p = getelementptr [107 x float], ptr @g_spec_CIE_S1, i64 0, i64 %si64
  %s2p = getelementptr [107 x float], ptr @g_spec_CIE_S2, i64 0, i64 %si64
  %v0s = load float, ptr %s0p, align 4
  %v1s = load float, ptr %s1p, align 4
  %v2s = load float, ptr %s2p, align 4
  %t1.mul = fmul float %v1s, %M1
  %t1 = fadd float %v0s, %t1.mul
  %t2.mul = fmul float %v2s, %M2
  %t2 = fadd float %t1, %t2.mul
  ; Spectra::D has an unsuffixed 0.01 after the FP32 sum.
  %knot = fpext float %t2 to double
  %sv_d = fmul double %knot, 0.01
  %sv = fptrunc double %sv_d to float
  %svp = getelementptr [107 x float], ptr %svals, i64 0, i64 %si64
  store float %sv, ptr %svp, align 4
  %si1 = add i32 %si, 1
  %smore = icmp slt i32 %si1, 107
  br i1 %smore, label %sv_loop, label %d_loop
d_loop:
  %di = phi i32 [ 0, %sv_loop ], [ %di1, %d_loop ]
  %dlam_i = add i32 %di, 360
  %dlam_f = sitofp i32 %dlam_i to float
  %dv = call float @daylight_interpolate(ptr @g_spec_CIE_S_lambda, ptr %svals, i32 107, float %dlam_f)
  %di64 = zext nneg i32 %di to i64
  %ddst = getelementptr float, ptr %out471, i64 %di64
  store float %dv, ptr %ddst, align 4
  %di1 = add i32 %di, 1
  %dmore = icmp slt i32 %di1, 471
  br i1 %dmore, label %d_loop, label %done
done:
  ret void
}

; Compute CIE xy chromaticity of Spectra::D(temp_k)
define dso_local %struct.Vec2f @pbrt_daylight_xy(float %temp_k) nounwind {
entry:
  %d_ill = alloca [471 x float], align 4
  call void @pbrt_build_daylight(float %temp_k, ptr %d_ill)
  br label %sum_loop
sum_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %sum_loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %sum_loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %sum_loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %sum_loop ]
  %i64 = zext nneg i32 %i to i64
  %vp = getelementptr [471 x float], ptr %d_ill, i64 0, i64 %i64
  %v = load float, ptr %vp, align 4
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1.mul = fmul float %v, %cx
  %sx1 = fadd float %sx, %sx1.mul
  %sy1.mul = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1.mul
  %sz1.mul = fmul float %v, %cz
  %sz1 = fadd float %sz, %sz1.mul
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %sum_loop, label %norm
norm:
  %x = fdiv float %sx1, f0x42D5B6BB
  %y = fdiv float %sy1, f0x42D5B6BB
  %z = fdiv float %sz1, f0x42D5B6BB
  %s0 = fadd float %x, %y
  %sum = fadd float %s0, %z
  %pos = fcmp ogt float %sum, 0.0
  %rx = fdiv float %x, %sum
  %ry = fdiv float %y, %sum
  %fx = select i1 %pos, float %rx, float f0x3EA01DBF
  %fy = select i1 %pos, float %ry, float f0x3EA875BB
  %r0 = insertvalue %struct.Vec2f undef, float %fx, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %fy, 1
  ret %struct.Vec2f %r1
}

; FromInterleaved pads a named spectrum only where it misses the visible range.
; The padded end values are interpolated even though their values agree.
define dso_local float @pbrt_scaled_interleaved_eval(ptr %pairs, i32 %nfloats, float %lam, float %scale) nounwind memory(read) {
entry:
  %bad0 = icmp eq ptr %pairs, null
  %bad1 = icmp slt i32 %nfloats, 2
  %bad = or i1 %bad0, %bad1
  br i1 %bad, label %ret0, label %range
range:
  %first = load float, ptr %pairs, align 4
  %low = fcmp olt float %lam, %first
  br i1 %low, label %before, label %check_last
before:
  %extend_lo = fcmp ogt float %first, 360.0
  %within_lo = fcmp oge float %lam, 359.0
  %pad_lo = and i1 %extend_lo, %within_lo
  br i1 %pad_lo, label %low_pad, label %ret0
low_pad:
  %lo = getelementptr float, ptr %pairs, i64 1
  %raw0 = load float, ptr %lo, align 4
  %v0 = fmul float %raw0, %scale
  %n0 = fsub float %lam, 359.0
  %d0 = fsub float %first, 359.0
  %t0 = fdiv float %n0, %d0
  %r0 = call float @pbrt_lerp(float %t0, float %v0, float %v0)
  ret float %r0
check_last:
  %i = sub i32 %nfloats, 2
  %p = getelementptr float, ptr %pairs, i32 %i
  %last = load float, ptr %p, align 4
  %high = fcmp ogt float %lam, %last
  br i1 %high, label %after, label %interior
after:
  %extend_hi = fcmp olt float %last, 830.0
  %within_hi = fcmp ole float %lam, 831.0
  %pad_hi = and i1 %extend_hi, %within_hi
  br i1 %pad_hi, label %high_pad, label %ret0
high_pad:
  %hi = getelementptr float, ptr %p, i64 1
  %raw1 = load float, ptr %hi, align 4
  %v1 = fmul float %raw1, %scale
  %n1 = fsub float %lam, %last
  %d1 = fsub float 831.0, %last
  %t1 = fdiv float %n1, %d1
  %r1 = call float @pbrt_lerp(float %t1, float %v1, float %v1)
  ret float %r1
interior:
  %v = call float @scaled_piecewise_eval(ptr %pairs, i32 %nfloats, float %lam, float %scale)
  ret float %v
ret0:
  ret float 0.0
}

declare void @pbrt_init_named_spectrum_scales() nounwind

; Normalize the knots before interpolation, including the padded ends.
define dso_local float @pbrt_interleaved_scale(ptr %pairs, i32 %nfloats, i32 %do_norm) nounwind memory(read) {
entry:
  %need = icmp ne i32 %do_norm, 0
  br i1 %need, label %measure, label %unit
unit:
  ret float 1.0
measure:
  br label %y_loop
y_loop:
  %yi = phi i32 [ 0, %measure ], [ %yi1, %y_loop ]
  %ysum = phi float [ 0.0, %measure ], [ %ysum1, %y_loop ]
  %lam_i = add i32 %yi, 360
  %lam_f = sitofp i32 %lam_i to float
  %val = call float @pbrt_scaled_interleaved_eval(ptr %pairs, i32 %nfloats, float %lam_f, float 1.0)
  %yi64 = sext i32 %yi to i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %yi64
  %cy = load float, ptr %cyp, align 4
  %ysum1_product = fmul float %val, %cy
  %ysum1 = fadd float %ysum, %ysum1_product
  %yi1 = add i32 %yi, 1
  %ymore = icmp slt i32 %yi1, 471
  br i1 %ymore, label %y_loop, label %scale_illum
scale_illum:
  %ysum_pos = fcmp ogt float %ysum1, 0.0
  %scale_n = fdiv float f0x42D5B6BB, %ysum1 ; CIE_Y_integral / sum(I * CIE_Y)
  %result = select i1 %ysum_pos, float %scale_n, float 1.0
  ret float %result
}

; The caller supplies 471 entries for the densely sampled illuminant.
define dso_local %struct.Vec3f @pbrt_illuminant_xyz(ptr %pairs, i32 %nfloats, i32 %do_norm, ptr %illum471) nounwind {
scale_illum:
  %sc = call float @pbrt_interleaved_scale(ptr %pairs, i32 %nfloats, i32 %do_norm)
  br label %xyz_loop
xyz_loop:
  %xi = phi i32 [ 0, %scale_illum ], [ %xi1, %xyz_loop ]
  %wx = phi float [ 0.0, %scale_illum ], [ %wx1, %xyz_loop ]
  %wy = phi float [ 0.0, %scale_illum ], [ %wy1, %xyz_loop ]
  %wz = phi float [ 0.0, %scale_illum ], [ %wz1, %xyz_loop ]
  %xi64 = sext i32 %xi to i64
  %ip2 = getelementptr float, ptr %illum471, i64 %xi64
  %nm = add i32 %xi, 360
  %lambda = sitofp i32 %nm to float
  %v = call float @pbrt_scaled_interleaved_eval(ptr %pairs, i32 %nfloats, float %lambda, float %sc)
  store float %v, ptr %ip2, align 4
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %xi64
  %cyp2 = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %xi64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %xi64
  %cxv = load float, ptr %cxp, align 4
  %cyv = load float, ptr %cyp2, align 4
  %czv = load float, ptr %czp, align 4
  %wx1_product = fmul float %v, %cxv
  %wx1 = fadd float %wx, %wx1_product
  %wy1_product = fmul float %v, %cyv
  %wy1 = fadd float %wy, %wy1_product
  %wz1_product = fmul float %v, %czv
  %wz1 = fadd float %wz, %wz1_product
  %xi1 = add i32 %xi, 1
  %xmore = icmp slt i32 %xi1, 471
  br i1 %xmore, label %xyz_loop, label %build_mats
build_mats:
  %Wx = fdiv float %wx1, f0x42D5B6BB
  %Wy = fdiv float %wy1, f0x42D5B6BB
  %Wz = fdiv float %wz1, f0x42D5B6BB
  %W = call %struct.Vec3f @pbrt_vec3_make(float %Wx, float %Wy, float %Wz)
  ret %struct.Vec3f %W
}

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
  br i1 %oom, label %ret_fail, label %build_mats
build_mats:
  %W = call %struct.Vec3f @pbrt_illuminant_xyz(ptr %pairs, i32 %nfloats, i32 %do_norm, ptr %illum471)
  %Wx = extractvalue %struct.Vec3f %W, 0
  %Wy = extractvalue %struct.Vec3f %W, 1
  %Wz = extractvalue %struct.Vec3f %W, 2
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
  %solved = call i32 @primary_matrices(%struct.Vec3f %R, %struct.Vec3f %G, %struct.Vec3f %B, %struct.Vec3f %W, ptr %xyz_from_rgb, ptr %rgb_from_xyz)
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
  call void @pbrt_init_named_spectrum_scales()
  ; sRGB: r=(0.64,0.33), g=(0.30,0.60), b=(0.15,0.06), D65
  %sr_r = insertvalue %struct.Vec2f { float f0x3F23D70A, float undef }, float f0x3EA8F5C3, 1
  %sr_g = insertvalue %struct.Vec2f { float f0x3E99999A, float undef }, float f0x3F19999A, 1
  %sr_b = insertvalue %struct.Vec2f { float f0x3E19999A, float undef }, float f0x3D75C28F, 1
  call void @pbrt_colorspace_init(ptr @g_cs_srgb, %struct.Vec2f %sr_r, %struct.Vec2f %sr_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %srgb_bin)
  ; DCI-P3: r=(0.68,0.32), g=(0.265,0.69), b=(0.15,0.06), D65
  %p3_r = insertvalue %struct.Vec2f { float f0x3F2E147B, float undef }, float f0x3EA3D70A, 1
  %p3_g = insertvalue %struct.Vec2f { float f0x3E87AE14, float undef }, float f0x3F30A3D7, 1
  call void @pbrt_colorspace_init(ptr @g_cs_dcip3, %struct.Vec2f %p3_r, %struct.Vec2f %p3_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %dcip3_bin)
  ; Rec2020: r=(0.708,0.292), g=(0.170,0.797), b=(0.131,0.046), D65
  %r2_r = insertvalue %struct.Vec2f { float f0x3F353F7D, float undef }, float f0x3E958106, 1
  %r2_g = insertvalue %struct.Vec2f { float f0x3E2E147B, float undef }, float f0x3F4C0831, 1
  %r2_b = insertvalue %struct.Vec2f { float f0x3E0624DD, float undef }, float f0x3D3C6A7F, 1
  call void @pbrt_colorspace_init(ptr @g_cs_rec2020, %struct.Vec2f %r2_r, %struct.Vec2f %r2_g, %struct.Vec2f %r2_b, ptr @s_d65, ptr %rec2020_bin)
  ; ACES2065-1: r=(0.7347,0.2653), g=(0.0,1.0), b=(0.0001,-0.077), ACES D60
  %ac_r = insertvalue %struct.Vec2f { float f0x3F3C154D, float undef }, float f0x3E87D567, 1
  %ac_g = insertvalue %struct.Vec2f { float 0.0, float undef }, float 1.0, 1
  %ac_b = insertvalue %struct.Vec2f { float f0x38D1B717, float undef }, float f0xBD9DB22D, 1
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
  ret float f0x42D5B6BB
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  %sum = phi float [ 0.0, %entry ], [ %sum1, %loop ]
  %vp = getelementptr float, ptr %illum, i64 %i
  %cp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i
  %iv = load float, ptr %vp, align 4
  %cy = load float, ptr %cp, align 4
  %sum1_product = fmul float %iv, %cy
  %sum1 = fadd float %sum, %sum1_product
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
  %rc = call float @pbrt_clampf(float %r, float 0.0, float f0x7F800000)
  %gc = call float @pbrt_clampf(float %g, float 0.0, float f0x7F800000)
  %bc = call float @pbrt_clampf(float %b, float 0.0, float f0x7F800000)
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
  %sx1_product = fmul float %v, %cx
  %sx1 = fadd float %sx, %sx1_product
  %sy1_product = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1_product
  %sz1_product = fmul float %v, %cz
  %sz1 = fadd float %sz, %sz1_product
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
  %sx1_product = fmul float %v, %cx
  %sx1 = fadd float %sx, %sx1_product
  %sy1_product = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1_product
  %sz1_product = fmul float %v, %cz
  %sz1 = fadd float %sz, %sz1_product
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %X = fdiv float %sx1, f0x42D5B6BB
  %Y = fdiv float %sy1, f0x42D5B6BB
  %Z = fdiv float %sz1, f0x42D5B6BB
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
  %sx1_product = fmul float %v, %cx
  %sx1 = fadd float %sx, %sx1_product
  %sy1_product = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1_product
  %sz1_product = fmul float %v, %cz
  %sz1 = fadd float %sz, %sz1_product
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %X = fdiv float %sx1, f0x42D5B6BB
  %Y = fdiv float %sy1, f0x42D5B6BB
  %Z = fdiv float %sz1, f0x42D5B6BB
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
  %v0_fin = fcmp olt float %cv0, f0x7F800000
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
  %sx1_product = fmul float %v, %cx
  %sx1 = fadd float %sx, %sx1_product
  %sy1_product = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1_product
  %sz1_product = fmul float %v, %cz
  %sz1 = fadd float %sz, %sz1_product
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %sy_pos = fcmp ogt float %sy1, 0.0
  %do_norm = and i1 %is_il, %sy_pos
  %den = select i1 %do_norm, float %sy1, float f0x42D5B6BB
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
  %sy1_product = fmul float %v, %cy
  %sy1 = fadd float %sy, %sy1_product
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %Y = fdiv float %sy1, f0x42D5B6BB
  ret float %Y
}
