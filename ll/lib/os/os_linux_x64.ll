; lib/os/os_linux_x64.ll -- Linux x86_64 ELF entrypoint (_start) for pbrt-ll.

declare void @pbrt_linux_start(i64, ptr, ptr)

; ELF entry point: pass argc, argv, envp to @pbrt_linux_start with 16-byte aligned rsp.
module asm ".text"
module asm ".globl _start"
module asm "_start:"
module asm "  movq (%rsp), %rdi"
module asm "  leaq 8(%rsp), %rsi"
module asm "  leaq 16(%rsp,%rdi,8), %rdx"
module asm "  andq $-16, %rsp"
module asm "  call pbrt_linux_start"
module asm "  ud2"
module asm ".section .note.GNU-stack,\22\22,@progbits"
