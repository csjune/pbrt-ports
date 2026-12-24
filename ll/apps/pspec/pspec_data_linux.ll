; apps/pspec/pspec_data_linux.ll -- PMJ02BN & BlueNoise tables (ELF).

module asm ".section .rodata,\22a\22,@progbits"
module asm ".p2align 4"
module asm ".globl g_pmj02_samples"
module asm "g_pmj02_samples:"
module asm ".incbin \22../../lib/data/bin/pmj02.bin\22"
module asm ".p2align 4"
module asm ".globl g_bluenoise_textures"
module asm "g_bluenoise_textures:"
module asm ".incbin \22../../lib/data/bin/bluenoise.bin\22"
module asm ".text"

@g_pmj02_samples = external constant [2621440 x i8], align 16
@g_bluenoise_textures = external constant [1572864 x i8], align 16
