#pragma once
#include <stddef.h>
#include <stdarg.h>
#include <stdint.h>
#ifndef EOF
#define EOF (-1)
#endif
#ifndef SEEK_SET
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#endif
#ifndef BUFSIZ
#define BUFSIZ 8192
#endif
#define _IOFBF 0
#define _IOLBF 1
#define _IONBF 2
#define FILENAME_MAX 4096
#ifdef __cplusplus
extern "C" {
#endif
typedef struct CppFile FILE;
typedef int64_t off_t;
typedef int64_t fpos_t;
extern FILE *stdin;
extern FILE *stdout;
extern FILE *stderr;
FILE *fopen(const char *, const char *);
int   fclose(FILE *);
int   fflush(FILE *);
size_t fread(void *, size_t, size_t, FILE *);
size_t fwrite(const void *, size_t, size_t, FILE *);
int   fgetc(FILE *);
int   getc(FILE *);
int   getchar(void);
int   ungetc(int, FILE *);
char *fgets(char *, int, FILE *);
int   fputc(int, FILE *);
int   putc(int, FILE *);
int   putchar(int);
int   fputs(const char *, FILE *);
int   puts(const char *);
int   feof(FILE *);
int   ferror(FILE *);
void  clearerr(FILE *);
int   fileno(FILE *);
int   setvbuf(FILE *, char *, int, size_t);
int   fseek(FILE *, long, int);
int   fseeko(FILE *, int64_t, int);
long  ftell(FILE *);
int64_t ftello(FILE *);
#define _fseeki64 fseeko
#define _ftelli64 ftello
static inline int fopen_s(FILE **pFile, const char *filename, const char *mode) {
    if (!pFile || !filename || !mode) return 22;
    *pFile = fopen(filename, mode);
    return *pFile ? 0 : 2;
}
void  rewind(FILE *);
int   remove(const char *);
int   rename(const char *, const char *);
int   printf(const char *, ...);
int   vprintf(const char *, va_list);
int   fprintf(FILE *, const char *, ...);
int   vfprintf(FILE *, const char *, va_list);
int   sprintf(char *, const char *, ...);
int   vsprintf(char *, const char *, va_list);
int   snprintf(char *, size_t, const char *, ...);
int   vsnprintf(char *, size_t, const char *, va_list);
int   sscanf(const char *, const char *, ...);
int   vsscanf(const char *, const char *, va_list);
int   fscanf(FILE *, const char *, ...);
int   vfscanf(FILE *, const char *, va_list);
int   scanf(const char *, ...);
void  perror(const char *);
#ifdef __cplusplus
}
#endif
