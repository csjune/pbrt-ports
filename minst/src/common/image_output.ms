// SPDX-License-Identifier: Apache-2.0
use runtime.args_log
use std.native as mem

extern fn lml_fs_is_dir(path: ptr) -> i32

// Keep the first failed operation's status across cleanup. The filesystem
// reports negative errors on every platform, including Windows.
pub fn file_error(path: usize, status: i64) -> usize {
    if status == 0 { return 0 }
    if status == -21 || lml_fs_is_dir(path) != 0 { return mem.literal("output path is a directory") }
    if status == -2 { return mem.literal("no such file or directory") }
    if status == -20 { return mem.literal("a path component is not a directory") }
    if status == -13 { return mem.literal("permission denied") }
    if status == -28 { return mem.literal("no space left on device") }
    if status == -30 { return mem.literal("read-only file system") }
    if status == -27 { return mem.literal("file too large") }
    return mem.literal("file open, write or close failed")
}

pub fn short_write(path: usize, count: i64) -> usize {
    return if count < 0 { file_error(path, count) } else { mem.literal("incomplete file write") }
}

pub fn report(path: usize, reason: usize) {
    args_log.err_value(mem.literal("pbrt: failed to write output image \""))
    if path != 0 { args_log.err_value(path) }
    args_log.err_value(mem.literal("\": "))
    args_log.err_value(reason)
    args_log.err_value(mem.literal("\n"))
}
