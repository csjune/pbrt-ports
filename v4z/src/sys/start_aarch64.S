// v4z/src/sys/start_aarch64.S — Zero-CRT Linux aarch64 entrypoint (argc/argv/envp/auxv)
// and raw clone() trampoline with CLONE_SETTLS support for C++ thread_local.
.text

.globl _start
.type _start, @function
.p2align 2
_start:
    mov x29, #0
    mov x30, #0
    ldr x0, [sp]               // argc
    add x1, sp, #8             // argv
    add x2, x1, x0, lsl #3     // argv + argc * 8
    add x2, x2, #8             // envp
    // Walk envp to find trailing NULL; auxv starts immediately after.
    mov x3, x2
.Lfind_auxv:
    ldr x9, [x3], #8
    cbnz x9, .Lfind_auxv
    bl v4z_linux_start
    mov x8, #94                // SYS_exit_group
    svc #0
    brk #0
.size _start, . - _start

// i64 sys_clone_thread_tls(u64 flags, void *stack_top, i32 *ptid, i32 *ctid,
//                          void *tls, void (*fn)(void *), void *arg)
// AAPCS64: x0=flags, x1=stack_top, x2=ptid, x3=ctid, x4=tls, x5=fn, x6=arg
// Linux aarch64 CONFIG_CLONE_BACKWARDS:
//   x8=220 (SYS_clone), x0=flags, x1=child_stack, x2=ptid, x3=tls, x4=ctid.
.globl sys_clone_thread_tls
.type sys_clone_thread_tls, @function
.p2align 2
sys_clone_thread_tls:
    sub x1, x1, #16
    stp x5, x6, [x1]           // fn, arg
    mov x9, x3                 // save ctid
    mov x3, x4                 // tls  -> x3
    mov x4, x9                 // ctid -> x4
    mov x8, #220               // SYS_clone
    svc #0
    cbnz x0, 1f
    ldp x9, x0, [sp], #16      // x9 = fn, x0 = arg
    mov x29, #0
    mov x30, #0
    blr x9
    mov x0, #0
    mov x8, #93                // SYS_exit (single thread)
    svc #0
    brk #0
1:
    ret
.size sys_clone_thread_tls, . - sys_clone_thread_tls

.section .note.GNU-stack,"",@progbits
