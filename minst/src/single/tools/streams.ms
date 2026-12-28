use abi.calls as ffi
use abi.layout
use std.native as mem

// Resolve process streams through lml. Their handles are borrowed and may
// differ from the POSIX descriptors on other operating systems.
pub fn stdin_handle() -> i64 {
    return ffi.lml_fs_std_handle(0)
}

pub fn stdout_handle() -> i64 {
    return ffi.lml_fs_std_handle(1)
}

pub fn flush_stdout(buf: usize) -> i32 {
    return flush_file(stdout_handle(), buf)
}

pub fn flush_stderr(buf: usize) -> i32 {
    return flush_file(ffi.lml_fs_std_handle(2), buf)
}

// Keep partial writes and errors visible to callers producing scene data.
// The buffer can be reused on either path. The caller retains the handle.
pub fn flush_file(handle: i64, buf: usize) -> i32 {
    let length = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH) as i64
    if length <= 0 {
        return 1
    }
    let bytes = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    var offset: i64 = 0
    while handle >= 0 && offset < length {
        let remaining = length - offset
        let chunk: i64 = if remaining > 1073741824 { 1073741824 } else { remaining }
        let written = ffi.lml_fs_write(handle, bytes + offset as usize, chunk)
        if written <= 0 || written > chunk {
            break
        }
        offset = offset + written
    }
    ffi.lml_buf_clear(buf)
    return (offset == length) as i32
}
