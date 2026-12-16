; lib/os/os_linux.ll -- Minimal Linux startup and raw mmap/munmap helpers for pbrt-ll.
; Threading, futex, clocks, CPU count, and streaming file I/O come from lml/thread and lml/fs.

declare void @lml_linux_save_startup(i64, ptr, ptr)
declare ptr @lml_alloc_zero(i64)
declare void @lml_exit(i32)
declare i64 @lml_sys2(i32, i64, i64)
declare i64 @lml_sys6(i32, i64, i64, i64, i64, i64, i64)

; Entrypoint provided by executable or test runner
declare i32 @pbrt_entry()

define dso_local void @pbrt_linux_start(i64 %argc, ptr %argv, ptr %envp) nounwind {
entry:
  call void @lml_linux_save_startup(i64 %argc, ptr %argv, ptr %envp)
  %rc = call i32 @pbrt_entry()
  call void @lml_exit(i32 %rc)
  unreachable
}

define dso_local void @pbrt_os_madvise_hugepage(ptr %p, i64 %len) nounwind {
entry:
  %is_null = icmp eq ptr %p, null
  %small = icmp ult i64 %len, 2097152
  %skip = or i1 %is_null, %small
  br i1 %skip, label %done, label %do_madvise
do_madvise:
  %addr = ptrtoint ptr %p to i64
  ; Include the allocator header and any alignment gap in the first page.
  ; Linux rounds the far end up, so keep the original end address.
  %base = and i64 %addr, -4096
  %delta = sub i64 %addr, %base
  %span = add i64 %len, %delta
  ; Linux x86-64 SYS_madvise = 28, MADV_HUGEPAGE = 14 (hint only; ignore return value)
  %madv_r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 28, i64 %base, i64 %span, i64 14)
  br label %done
done:
  ret void
}

define dso_local noalias ptr @pbrt_os_mmap(i64 %bytes) nounwind {
entry:
  ; sys id 3 = mmap(0, bytes, PROT_READ|PROT_WRITE=3, MAP_PRIVATE|MAP_ANONYMOUS=34, -1, 0)
  %r = call i64 @lml_sys6(i32 3, i64 0, i64 %bytes, i64 3, i64 34, i64 -1, i64 0)
  %bad = icmp ugt i64 %r, -4096
  br i1 %bad, label %fail, label %ok
ok:
  %p = inttoptr i64 %r to ptr
  call void @pbrt_os_madvise_hugepage(ptr %p, i64 %bytes)
  ret ptr %p
fail:
  ret ptr null
}

define dso_local void @pbrt_os_munmap(ptr %addr, i64 %bytes) nounwind {
entry:
  %is_null = icmp eq ptr %addr, null
  br i1 %is_null, label %done, label %do_unmap
do_unmap:
  %ai = ptrtoint ptr %addr to i64
  %r = call i64 @lml_sys2(i32 4, i64 %ai, i64 %bytes)
  br label %done
done:
  ret void
}

; Large lml allocations have untouched, OS-zeroed anonymous payloads.
; Advise immediately, before filling or aligning the payload. Ownership
; (including the header in front of it) stays with lml_free.
define dso_local ptr @pbrt_alloc_dense(i64 %bytes) nounwind {
entry:
  %p = call ptr @lml_alloc_zero(i64 %bytes)
  call void @pbrt_os_madvise_hugepage(ptr %p, i64 %bytes)
  ret ptr %p
}
