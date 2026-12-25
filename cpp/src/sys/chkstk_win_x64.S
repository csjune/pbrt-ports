// c/src/sys/chkstk_win_x64.S — Win64 x86-64 stack probe (__chkstk) for frames >= 4 KiB.
.text
.globl __chkstk
__chkstk:
    pushq %rcx
    pushq %rax
    cmpq $0x1000, %rax
    leaq 24(%rsp), %rcx
    jb .Lc_chkstk_done
.Lc_chkstk_loop:
    subq $0x1000, %rcx
    testq %rcx, (%rcx)
    subq $0x1000, %rax
    cmpq $0x1000, %rax
    ja .Lc_chkstk_loop
.Lc_chkstk_done:
    subq %rax, %rcx
    testq %rcx, (%rcx)
    popq %rax
    popq %rcx
    retq
