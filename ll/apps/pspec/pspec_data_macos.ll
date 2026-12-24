; apps/pspec/pspec_data_macos.ll -- PMJ02BN & BlueNoise tables (Mach-O).

module asm ".section __TEXT,__pbrt_pmj"
module asm ".p2align 4"
module asm ".globl _g_pmj02_samples"
module asm "_g_pmj02_samples:"
module asm ".incbin \22../../lib/data/bin/pmj02.bin\22"
module asm ".section __TEXT,__pbrt_bn"
module asm ".p2align 4"
module asm ".globl _g_bluenoise_textures"
module asm "_g_bluenoise_textures:"
module asm ".incbin \22../../lib/data/bin/bluenoise.bin\22"
module asm ".text"

@g_pmj02_samples = external constant [2621440 x i8], align 16
@g_bluenoise_textures = external constant [1572864 x i8], align 16
