// c/src/sys/start_aarch64.S — Zero-CRT Linux aarch64 entrypoint and raw clone() trampoline.
.text

.globl _start
.type _start, @function
.p2align 2
_start:
    mov x29, #0
    mov x30, #0
    ldr x0, [sp]              // argc
    add x1, sp, #8            // argv
    add x2, x1, x0, lsl #3    // argv + argc * 8
    add x2, x2, #8            // envp
    adrp x9, g_sys_envp
    str x2, [x9, :lo12:g_sys_envp]
    bl c_main
    mov x8, #94               // SYS_exit_group
    svc #0
    brk #0
.size _start, . - _start

// i64 sys_clone_thread(u64 flags, void *stack_top, i32 *ptid, i32 *ctid,
//                      void (*fn)(void *), void *arg)
// AAPCS64: x0=flags, x1=stack_top (16B aligned), x2=ptid, x3=ctid, x4=fn, x5=arg.
// Linux aarch64 CONFIG_CLONE_BACKWARDS:
//   x8=220 (SYS_clone), x0=flags, x1=child_stack, x2=ptid, x3=tls(0), x4=ctid.
.globl sys_clone_thread
.type sys_clone_thread, @function
.p2align 2
sys_clone_thread:
    sub x1, x1, #16
    stp x4, x5, [x1]
    mov x4, x3                // ctid -> x4
    mov x3, #0                // tls  -> x3
    mov x8, #220              // SYS_clone
    svc #0
    cbnz x0, 1f
    ldp x9, x0, [sp], #16     // x9 = fn, x0 = arg
    mov x29, #0
    mov x30, #0
    blr x9
    mov x0, #0
    mov x8, #93               // SYS_exit (single thread)
    svc #0
    brk #0
1:
    ret
.size sys_clone_thread, . - sys_clone_thread

.section .note.GNU-stack,"",@progbits
