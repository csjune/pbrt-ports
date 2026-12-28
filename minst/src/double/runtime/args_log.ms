use abi.calls as ffi
use abi.layout
use std.native as mem
use tables.storage as data

pub fn log_set_level(lvl: i32) {
    mem.store_i32(data.log_level(), lvl)
}

pub fn log_get_level() -> i32 {
    let v: i32 = mem.load_i32(data.log_level())
    return v
}

pub fn set_quiet(q: i32) {
    mem.store_i32(data.quiet(), q)
}

pub fn out(s: usize) {
    let n: i32 = ffi.lml_str_len(s)
    ffi.lml_stdout_write(s, n)
}

pub fn err_value(s: usize) {
    let n: i32 = ffi.lml_str_len(s)
    ffi.lml_stderr_write(s, n)
}

pub fn warn(msg: usize) {
    let q: i32 = mem.load_i32(data.quiet())
    let lvl: i32 = mem.load_i32(data.log_level())
    let is_q: bool = q != 0
    if is_q || (lvl >= 2) {
        return
    }
    err_value(mem.literal("Warning: "))
    err_value(msg)
    err_value(mem.literal("\n"))
}

pub fn error_exit(msg: usize) {
    err_value(mem.literal("Error: "))
    err_value(msg)
    err_value(mem.literal("\n"))
    ffi.lml_exit(1)
}

fn check_fail(file: usize, line: i32, expr: usize) {
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    ffi.lml_buf_push_cstr(buf, mem.literal("CHECK failed ("))
    ffi.lml_buf_push_cstr(buf, file)
    ffi.lml_buf_push_cstr(buf, mem.literal(":"))
    ffi.lml_fmt_i64(buf, line as i64)
    ffi.lml_buf_push_cstr(buf, mem.literal("): "))
    ffi.lml_buf_push_cstr(buf, expr)
    ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len_value: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    ffi.lml_stderr_write(data_value, len_value)
    ffi.lml_buf_free(buf)
    ffi.lml_exit(2)
}
