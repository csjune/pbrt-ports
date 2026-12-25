#pragma once
#include <stdint.h>
#include <sys/types.h>
#define S_IFMT 0170000
#define S_IFDIR 0040000
#define S_IFREG 0100000
#define S_ISDIR(m) (((m) & S_IFMT) == S_IFDIR)
#define S_ISREG(m) (((m) & S_IFMT) == S_IFREG)
struct stat {
    uint64_t st_dev, st_ino;
    uint32_t st_mode, st_nlink, st_uid, st_gid;
    int64_t st_size;
};
#ifdef __cplusplus
extern "C" {
#endif
int mkdir(const char *, mode_t);
#ifdef __cplusplus
}
#endif
