// c/src/sys/chkstk_win_arm64.S — Windows ARM64 stack probe (__chkstk) for frames >= 4 KiB.
// x15 = 16-byte unit count; preserves sp and x15.
.text
.globl __chkstk
.p2align 2
__chkstk:
    cbz x15, .Lc_chkstk_done
    mov x16, x15
    mov x17, sp
.Lc_chkstk_loop:
    cmp x16, #256
    b.ls .Lc_chkstk_tail
    sub x16, x16, #256
    sub x17, x17, #4096
    ldr xzr, [x17]
    b .Lc_chkstk_loop
.Lc_chkstk_tail:
    sub x17, x17, x16, lsl #4
    ldr xzr, [x17]
.Lc_chkstk_done:
    ret
