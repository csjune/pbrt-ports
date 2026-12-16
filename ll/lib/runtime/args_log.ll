; lib/runtime/args_log.ll -- Zero-CRT logging, warnings, errors, check failure,
; and stdout/stderr output helpers.

%struct.LmlByteBuf = type { ptr, i32, i32 }

declare i32 @lml_str_len(ptr)
declare void @lml_stdout_write(ptr, i32)
declare void @lml_stderr_write(ptr, i32)
declare void @lml_exit(i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)

@g_log_level = internal global i32 1, align 4 ; 0=verbose, 1=error, 2=fatal
@g_quiet = internal global i32 0, align 4

@s_warn_pfx = private unnamed_addr constant [10 x i8] c"Warning: \00", align 1
@s_err_pfx = private unnamed_addr constant [8 x i8] c"Error: \00", align 1
@s_chk_pfx = private unnamed_addr constant [15 x i8] c"CHECK failed (\00", align 1
@s_chk_mid = private unnamed_addr constant [2 x i8] c":\00", align 1
@s_chk_end = private unnamed_addr constant [4 x i8] c"): \00", align 1
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1

define dso_local void @pbrt_log_set_level(i32 %lvl) nounwind {
entry:
  store i32 %lvl, ptr @g_log_level, align 4
  ret void
}

define dso_local i32 @pbrt_log_get_level() nounwind memory(read) {
entry:
  %v = load i32, ptr @g_log_level, align 4
  ret i32 %v
}

define dso_local void @pbrt_set_quiet(i32 %q) nounwind {
entry:
  store i32 %q, ptr @g_quiet, align 4
  ret void
}

define dso_local void @pbrt_out(ptr %s) nounwind {
entry:
  %n = call i32 @lml_str_len(ptr %s)
  call void @lml_stdout_write(ptr %s, i32 %n)
  ret void
}

define dso_local void @pbrt_err(ptr %s) nounwind {
entry:
  %n = call i32 @lml_str_len(ptr %s)
  call void @lml_stderr_write(ptr %s, i32 %n)
  ret void
}

define dso_local void @pbrt_warn(ptr %msg) nounwind {
entry:
  %q = load i32, ptr @g_quiet, align 4
  %lvl = load i32, ptr @g_log_level, align 4
  %is_q = icmp ne i32 %q, 0
  %is_fatal_only = icmp sge i32 %lvl, 2
  %suppress = or i1 %is_q, %is_fatal_only
  br i1 %suppress, label %done, label %emit
emit:
  call void @pbrt_err(ptr @s_warn_pfx)
  call void @pbrt_err(ptr %msg)
  call void @pbrt_err(ptr @s_nl)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_error_exit(ptr %msg) nounwind {
entry:
  call void @pbrt_err(ptr @s_err_pfx)
  call void @pbrt_err(ptr %msg)
  call void @pbrt_err(ptr @s_nl)
  call void @lml_exit(i32 1)
  unreachable
}

define dso_local void @pbrt_check_fail(ptr %file, i32 %line, ptr %expr) nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %buf)
  %a = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_chk_pfx)
  %b = call i32 @lml_buf_push_cstr(ptr %buf, ptr %file)
  %c = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_chk_mid)
  %l64 = sext i32 %line to i64
  call void @lml_fmt_i64(ptr %buf, i64 %l64)
  %d = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_chk_end)
  %e = call i32 @lml_buf_push_cstr(ptr %buf, ptr %expr)
  %f = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %dp, align 8
  %len = load i32, ptr %lp, align 4
  call void @lml_stderr_write(ptr %data, i32 %len)
  call void @lml_buf_free(ptr %buf)
  call void @lml_exit(i32 2)
  unreachable
}
