// c/src/sys/start_x86_64.S — Zero-CRT Linux x86-64 entrypoint and raw clone() trampoline.
.text

.globl _start
.type _start, @function
_start:
    xorl %ebp, %ebp
    movq (%rsp), %rdi          // argc
    leaq 8(%rsp), %rsi         // argv
    leaq 16(%rsp,%rdi,8), %rdx // envp
    movq %rdx, g_sys_envp(%rip)
    andq $-16, %rsp            // 16-byte SysV ABI stack alignment
    call c_main
    movq %rax, %rdi            // exit code
    movq $231, %rax            // SYS_exit_group
    syscall
    ud2
.size _start, . - _start

// i64 sys_clone_thread(u64 flags, void *stack_top, int *ptid, int *ctid,
//                      void (*fn)(void *), void *arg)
// SysV regs: rdi=flags, rsi=stack_top (16B aligned), rdx=ptid, rcx=ctid, r8=fn, r9=arg.
// Linux clone syscall: rax=56, rdi=flags, rsi=child_stack, rdx=ptid, r10=ctid, r8=tls(0).
.globl sys_clone_thread
.type sys_clone_thread, @function
sys_clone_thread:
    subq $16, %rsi
    movq %r8, 0(%rsi)
    movq %r9, 8(%rsi)
    movq %rcx, %r10
    xorq %r8, %r8
    movq $56, %rax             // SYS_clone
    syscall
    testq %rax, %rax
    jnz 1f
    popq %rax                  // fn
    popq %rdi                  // arg
    xorl %ebp, %ebp
    callq *%rax
    movq $60, %rax             // SYS_exit (single thread)
    xorq %rdi, %rdi
    syscall
    ud2
1:
    ret
.size sys_clone_thread, . - sys_clone_thread

.section .note.GNU-stack,"",@progbits
