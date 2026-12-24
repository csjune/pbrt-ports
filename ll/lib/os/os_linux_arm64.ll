; lib/os/os_linux_arm64.ll -- Linux aarch64 ELF entrypoint (_start) for pbrt-ll.

declare void @pbrt_linux_start(i64, ptr, ptr)

; ELF entry point: pass argc, argv, envp to @pbrt_linux_start with 16-byte aligned sp.
module asm ".text"
module asm ".globl _start"
module asm ".p2align 2"
module asm "_start:"
module asm "  ldr x0, [sp]"
module asm "  add x1, sp, #8"
module asm "  add x2, x1, x0, lsl #3"
module asm "  add x2, x2, #8"
module asm "  mov x29, #0"
module asm "  mov x30, #0"
module asm "  bl pbrt_linux_start"
module asm "  brk #0"
module asm ".section .note.GNU-stack,\22\22,@progbits"
