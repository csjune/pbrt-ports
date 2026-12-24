; lib/os/os_macos.ll -- Minimal macOS arm64 entry (main) and mmap/munmap helpers for pbrt-ll.

declare void @lml_macos_save_startup(i32, ptr, ptr)
declare void @lml_exit(i32)
declare ptr @mmap(ptr, i64, i32, i32, i32, i64)
declare i32 @munmap(ptr, i64)
declare i32 @chdir(ptr)
declare ptr @lml_alloc_zero_with_hugepage_hint(i64) nounwind
declare i32 @pbrt_entry()

define dso_local i32 @main(i32 %argc, ptr %argv, ptr %envp) nounwind {
entry:
  call void @lml_macos_save_startup(i32 %argc, ptr %argv, ptr %envp)
  %rc = call i32 @pbrt_entry()
  call void @lml_exit(i32 %rc)
  unreachable
}

define dso_local void @pbrt_os_madvise_hugepage(ptr captures(none) %p, i64 %len) nounwind memory(none) {
entry:
  ret void
}

define dso_local noalias ptr @pbrt_os_mmap(i64 %bytes) nounwind {
entry:
  ; Darwin: PROT_READ|PROT_WRITE = 3, MAP_PRIVATE|MAP_ANON = 0x1002 = 4098
  %p = call ptr @mmap(ptr null, i64 %bytes, i32 3, i32 4098, i32 -1, i64 0)
  %bad = icmp eq ptr %p, inttoptr (i64 -1 to ptr)
  br i1 %bad, label %fail, label %ok
ok:
  ret ptr %p
fail:
  ret ptr null
}

define dso_local void @pbrt_os_munmap(ptr %addr, i64 %bytes) nounwind {
entry:
  %is_null = icmp eq ptr %addr, null
  br i1 %is_null, label %done, label %do_unmap
do_unmap:
  %r = call i32 @munmap(ptr %addr, i64 %bytes)
  br label %done
done:
  ret void
}

define dso_local ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes) nounwind alwaysinline {
entry:
  %res = call ptr @lml_alloc_zero_with_hugepage_hint(i64 %bytes)
  ret ptr %res
}

define dso_local i32 @pbrt_os_chdir(ptr %path) nounwind {
entry:
  %r = call i32 @chdir(ptr %path)
  %ok = icmp eq i32 %r, 0
  %res = zext i1 %ok to i32
  ret i32 %res
}
