#pragma once
#include <stddef.h>
#include <stdint.h>
typedef intptr_t ssize_t;
#define F_OK 0
#define R_OK 4
#define W_OK 2
#define X_OK 1
#if defined(__APPLE__)
#define _SC_NPROCESSORS_ONLN 58
#else
#define _SC_NPROCESSORS_ONLN 84
#endif
#ifdef __cplusplus
extern "C" {
#endif
int getpid(void);
int access(const char *, int);
int unlink(const char *);
int rmdir(const char *);
int chdir(const char *);
char *getcwd(char *, size_t);
int isatty(int);
long sysconf(int);
#ifdef __cplusplus
}
#endif
