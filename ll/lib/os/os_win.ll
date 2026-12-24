; lib/os/os_win.ll -- Zero-CRT Windows entry (mainCRTStartup), argv parsing,
; and VirtualAlloc/VirtualFree helpers for pbrt-ll (x64 & arm64).

%struct.WinArgVec = type { ptr, i32, i32 }
; 0: data (ptr to ptr[]), 1: len (i32), 2: cap (i32)

declare dllimport i32 @SetConsoleOutputCP(i32)
declare dllimport ptr @GetCommandLineW()
declare dllimport ptr @VirtualAlloc(ptr, i64, i32, i32)
declare dllimport i32 @VirtualFree(ptr, i64, i32)
declare dllimport i32 @SetCurrentDirectoryW(ptr)

declare ptr @lml_alloc(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare ptr @memcpy(ptr, ptr, i64)
declare i32 @lml_str_len(ptr)
declare ptr @lml_utf16_to_utf8_alloc(ptr, ptr)
declare ptr @lml_utf8_to_utf16_alloc(ptr, i32)
declare i32 @lml_cli_split_windows(ptr, ptr, ptr)
declare void @lml_win_save_startup(i32, ptr)
declare void @lml_exit(i32)
declare ptr @lml_alloc_zero_with_hugepage_hint(i64) nounwind
declare i32 @pbrt_entry()

define internal i32 @win_push_arg_ptr(ptr %vec, ptr %s) nounwind {
entry:
  %dp = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 0
  %lp = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 1
  %cp = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 2
  %len = load i32, ptr %lp, align 4
  %cap = load i32, ptr %cp, align 4
  %need = add i32 %len, 2
  %fits = icmp sle i32 %need, %cap
  br i1 %fits, label %store_it, label %grow
grow:
  %old_d = load ptr, ptr %dp, align 8
  %z = icmp eq i32 %cap, 0
  %cap2 = shl i32 %cap, 1
  %ncap1 = select i1 %z, i32 16, i32 %cap2
  %nbytes64 = zext i32 %ncap1 to i64
  %nbytes = mul i64 %nbytes64, 8
  %nd = call ptr @lml_realloc(ptr %old_d, i64 %nbytes)
  %ok = icmp ne ptr %nd, null
  br i1 %ok, label %save_grow, label %fail
save_grow:
  store ptr %nd, ptr %dp, align 8
  store i32 %ncap1, ptr %cp, align 4
  br label %store_it
store_it:
  %arr = load ptr, ptr %dp, align 8
  %idx = zext i32 %len to i64
  %slot = getelementptr ptr, ptr %arr, i64 %idx
  store ptr %s, ptr %slot, align 8
  %len1 = add i32 %len, 1
  store i32 %len1, ptr %lp, align 4
  %idx1 = zext i32 %len1 to i64
  %nslot = getelementptr ptr, ptr %arr, i64 %idx1
  store ptr null, ptr %nslot, align 8
  ret i32 1
fail:
  ret i32 0
}

define internal i32 @win_emit_arg(ptr %ctx, ptr %tok) nounwind {
entry:
  %len = call i32 @lml_str_len(ptr %tok)
  %bad = icmp slt i32 %len, 0
  br i1 %bad, label %fail, label %dup
dup:
  %len64 = zext i32 %len to i64
  %alloc_sz = add i64 %len64, 1
  %copy = call ptr @lml_alloc(i64 %alloc_sz)
  %ok = icmp ne ptr %copy, null
  br i1 %ok, label %do_copy, label %fail
do_copy:
  %mc = call ptr @memcpy(ptr %copy, ptr %tok, i64 %alloc_sz)
  %pr = call i32 @win_push_arg_ptr(ptr %ctx, ptr %copy)
  ret i32 %pr
fail:
  ret i32 0
}

define dso_local void @mainCRTStartup() nounwind {
entry:
  %vec = alloca %struct.WinArgVec, align 8
  %cp = call i32 @SetConsoleOutputCP(i32 65001)
  %dp = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 0
  %lp = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 1
  %cp_f = getelementptr %struct.WinArgVec, ptr %vec, i64 0, i32 2
  store ptr null, ptr %dp, align 8
  store i32 0, ptr %lp, align 4
  store i32 0, ptr %cp_f, align 4
  %wcmd = call ptr @GetCommandLineW()
  %u8 = call ptr @lml_utf16_to_utf8_alloc(ptr %wcmd, ptr null)
  %has_cmd = icmp ne ptr %u8, null
  br i1 %has_cmd, label %split, label %run
split:
  %sr = call i32 @lml_cli_split_windows(ptr %u8, ptr @win_emit_arg, ptr %vec)
  call void @lml_free(ptr %u8)
  %argc = load i32, ptr %lp, align 4
  %argv = load ptr, ptr %dp, align 8
  call void @lml_win_save_startup(i32 %argc, ptr %argv)
  br label %run
run:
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
  ; MEM_COMMIT|MEM_RESERVE = 0x3000 = 12288, PAGE_READWRITE = 4
  %p = call ptr @VirtualAlloc(ptr null, i64 %bytes, i32 12288, i32 4)
  ret ptr %p
}

define dso_local void @pbrt_os_munmap(ptr %addr, i64 %bytes) nounwind {
entry:
  %is_null = icmp eq ptr %addr, null
  br i1 %is_null, label %done, label %do_free
do_free:
  ; MEM_RELEASE = 0x8000 = 32768
  %r = call i32 @VirtualFree(ptr %addr, i64 0, i32 32768)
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
  %w = call ptr @lml_utf8_to_utf16_alloc(ptr %path, i32 -1)
  %ok = icmp ne ptr %w, null
  br i1 %ok, label %do_ch, label %fail
do_ch:
  %r = call i32 @SetCurrentDirectoryW(ptr %w)
  call void @lml_free(ptr %w)
  %good = icmp ne i32 %r, 0
  %res = zext i1 %good to i32
  ret i32 %res
fail:
  ret i32 0
}
