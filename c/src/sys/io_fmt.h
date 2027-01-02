// c/src/sys/io_fmt.h — Zero-libc file I/O, formatting (snprintf/printf), number parsing, timers.
#pragma once

#include "types.h"

// File I/O
bool  sys_write_all(i32 fd, const void *buf, usize len);
[[nodiscard]] u8 *sys_read_entire_file(const char *path, usize *out_size);
[[nodiscard]] u8 *sys_mmap_file(const char *path, usize *out_size, bool *out_is_mmap);
void  sys_munmap_file(u8 *ptr, usize size, bool is_mmap);
// Returns nullptr on success or a static error description on failure.
const char *sys_write_entire_file_error(const char *path, const void *data, usize size);
bool  sys_write_entire_file(const char *path, const void *data, usize size);
bool  sys_file_exists(const char *path);
#if !defined(_WIN32)
// Caller owns the result. Do not remove '..' before the OS follows symlinks.
char *c_resolve_scene_path(const char *root, const char *local, const char *raw);
#endif
i64   sys_file_size(const char *path);

// Formatting (freestanding vsnprintf / snprintf / printf / eprintf)
usize c_vsnprintf(char *buf, usize cap, const char *fmt, va_list ap);
usize c_snprintf(char *buf, usize cap, const char *fmt, ...) __attribute__((format(printf, 3, 4)));
void  c_fprintf_fd(i32 fd, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void  c_printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void  c_eprintf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

// Number parsing (exact 64-bit int and IEEE-754 float/double)
i64  c_strtoll(const char *s, const char **endptr, int base);
u64  c_strtoull(const char *s, const char **endptr, int base);
f64  c_strtod(const char *s, const char **endptr);
f32  c_strtof(const char *s, const char **endptr);

// Environment variables (captured from _start envp)
extern char **g_sys_envp;
const char *sys_getenv(const char *name);

// Timing & memory stats
f64  sys_time_sec(void);
f64  sys_peak_rss_mb(void);
