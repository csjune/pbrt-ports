// cpp/src/sys/start_x86_64.S — Zero-CRT Linux x86-64 entrypoint (argc/argv/envp/auxv)
// and raw clone() trampoline with CLONE_SETTLS support for C++ thread_local.
.text

.globl _start
.type _start, @function
_start:
    xorl %ebp, %ebp
    movq (%rsp), %rdi          // argc
    leaq 8(%rsp), %rsi         // argv
    leaq 16(%rsp,%rdi,8), %rdx // envp
    // Walk envp to find trailing NULL; auxv starts immediately after.
    movq %rdx, %rcx
.Lfind_auxv:
    cmpq $0, (%rcx)
    leaq 8(%rcx), %rcx
    jne .Lfind_auxv
    // rcx now points to auxv (Elf64_auxv_t[])
    andq $-16, %rsp            // 16-byte SysV ABI stack alignment
    call cpp_linux_start
    movq %rax, %rdi            // exit code
    movq $231, %rax            // SYS_exit_group
    syscall
    ud2
.size _start, . - _start

// i64 sys_clone_thread_tls(u64 flags, void *stack_top, int *ptid, int *ctid,
//                          void *tls, void (*fn)(void *), void *arg)
// SysV regs: rdi=flags, rsi=stack_top (16B aligned), rdx=ptid, rcx=ctid, r8=tls, r9=fn, 8(%rsp)=arg
// Linux clone syscall: rax=56, rdi=flags, rsi=child_stack, rdx=ptid, r10=ctid, r8=tls.
.globl sys_clone_thread_tls
.type sys_clone_thread_tls, @function
sys_clone_thread_tls:
    movq 8(%rsp), %rax         // arg (7th parameter on caller stack)
    subq $16, %rsi
    movq %r9, 0(%rsi)          // fn
    movq %rax, 8(%rsi)         // arg
    movq %rcx, %r10            // ctid
    // r8 already holds tls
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
.size sys_clone_thread_tls, . - sys_clone_thread_tls

.section .note.GNU-stack,"",@progbits
