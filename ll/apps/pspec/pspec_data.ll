; apps/pspec/pspec_data.ll -- PMJ02BN & BlueNoise tables.

module asm ".section .rodata"
module asm ".balign 16"
module asm ".globl g_pmj02_samples"
module asm "g_pmj02_samples:"
module asm ".incbin \22../../lib/data/bin/pmj02.bin\22"
@g_pmj02_samples = external constant [2621440 x i8], align 16

module asm ".section .rodata"
module asm ".balign 16"
module asm ".globl g_bluenoise_textures"
module asm "g_bluenoise_textures:"
module asm ".incbin \22../../lib/data/bin/bluenoise.bin\22"
@g_bluenoise_textures = external constant [1572864 x i8], align 16
