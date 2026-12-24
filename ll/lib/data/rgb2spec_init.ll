; lib/data/rgb2spec_init.ll -- Portable initializer for the embedded 64^3 RGB2Spec tables.

declare void @pbrt_colorspace_init_std(ptr, ptr, ptr, ptr)

@g_rgb2spec_srgb = external constant [9437444 x i8]
@g_rgb2spec_dci_p3 = external constant [9437444 x i8]
@g_rgb2spec_rec2020 = external constant [9437444 x i8]
@g_rgb2spec_aces2065_1 = external constant [9437444 x i8]

define dso_local void @pbrt_colorspace_init_builtins() nounwind {
entry:
  call void @pbrt_colorspace_init_std(ptr @g_rgb2spec_srgb, ptr @g_rgb2spec_dci_p3, ptr @g_rgb2spec_rec2020, ptr @g_rgb2spec_aces2065_1)
  ret void
}
