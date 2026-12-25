#pragma once
#include <stdint.h>

#if defined(__LP64__)
#define __V4Z_PRI64 "l"
#else
#define __V4Z_PRI64 "ll"
#endif

#define PRId8   "d"
#define PRId16  "d"
#define PRId32  "d"
#define PRId64  __V4Z_PRI64 "d"
#define PRIdLEAST8  "d"
#define PRIdLEAST16 "d"
#define PRIdLEAST32 "d"
#define PRIdLEAST64 __V4Z_PRI64 "d"
#define PRIdFAST8   "d"
#define PRIdFAST16  "d"
#define PRIdFAST32  "d"
#define PRIdFAST64  __V4Z_PRI64 "d"
#define PRIdMAX     __V4Z_PRI64 "d"
#define PRIdPTR     __V4Z_PRI64 "d"

#define PRIi8   "i"
#define PRIi16  "i"
#define PRIi32  "i"
#define PRIi64  __V4Z_PRI64 "i"
#define PRIiLEAST8  "i"
#define PRIiLEAST16 "i"
#define PRIiLEAST32 "i"
#define PRIiLEAST64 __V4Z_PRI64 "i"
#define PRIiFAST8   "i"
#define PRIiFAST16  "i"
#define PRIiFAST32  "i"
#define PRIiFAST64  __V4Z_PRI64 "i"
#define PRIiMAX     __V4Z_PRI64 "i"
#define PRIiPTR     __V4Z_PRI64 "i"

#define PRIo8   "o"
#define PRIo16  "o"
#define PRIo32  "o"
#define PRIo64  __V4Z_PRI64 "o"
#define PRIoLEAST8  "o"
#define PRIoLEAST16 "o"
#define PRIoLEAST32 "o"
#define PRIoLEAST64 __V4Z_PRI64 "o"
#define PRIoFAST8   "o"
#define PRIoFAST16  "o"
#define PRIoFAST32  "o"
#define PRIoFAST64  __V4Z_PRI64 "o"
#define PRIoMAX     __V4Z_PRI64 "o"
#define PRIoPTR     __V4Z_PRI64 "o"

#define PRIu8   "u"
#define PRIu16  "u"
#define PRIu32  "u"
#define PRIu64  __V4Z_PRI64 "u"
#define PRIuLEAST8  "u"
#define PRIuLEAST16 "u"
#define PRIuLEAST32 "u"
#define PRIuLEAST64 __V4Z_PRI64 "u"
#define PRIuFAST8   "u"
#define PRIuFAST16  "u"
#define PRIuFAST32  "u"
#define PRIuFAST64  __V4Z_PRI64 "u"
#define PRIuMAX     __V4Z_PRI64 "u"
#define PRIuPTR     __V4Z_PRI64 "u"

#define PRIx8   "x"
#define PRIx16  "x"
#define PRIx32  "x"
#define PRIx64  __V4Z_PRI64 "x"
#define PRIxLEAST8  "x"
#define PRIxLEAST16 "x"
#define PRIxLEAST32 "x"
#define PRIxLEAST64 __V4Z_PRI64 "x"
#define PRIxFAST8   "x"
#define PRIxFAST16  "x"
#define PRIxFAST32  "x"
#define PRIxFAST64  __V4Z_PRI64 "x"
#define PRIxMAX     __V4Z_PRI64 "x"
#define PRIxPTR     __V4Z_PRI64 "x"

#define PRIX8   "X"
#define PRIX16  "X"
#define PRIX32  "X"
#define PRIX64  __V4Z_PRI64 "X"
#define PRIXLEAST8  "X"
#define PRIXLEAST16 "X"
#define PRIXLEAST32 "X"
#define PRIXLEAST64 __V4Z_PRI64 "X"
#define PRIXFAST8   "X"
#define PRIXFAST16  "X"
#define PRIXFAST32  "X"
#define PRIXFAST64  __V4Z_PRI64 "X"
#define PRIXMAX     __V4Z_PRI64 "X"
#define PRIXPTR     __V4Z_PRI64 "X"

#define SCNd8   "hhd"
#define SCNd16  "hd"
#define SCNd32  "d"
#define SCNd64  __V4Z_PRI64 "d"
#define SCNdMAX __V4Z_PRI64 "d"
#define SCNdPTR __V4Z_PRI64 "d"

#define SCNi8   "hhi"
#define SCNi16  "hi"
#define SCNi32  "i"
#define SCNi64  __V4Z_PRI64 "i"
#define SCNiMAX __V4Z_PRI64 "i"
#define SCNiPTR __V4Z_PRI64 "i"

#define SCNo8   "hho"
#define SCNo16  "ho"
#define SCNo32  "o"
#define SCNo64  __V4Z_PRI64 "o"
#define SCNoMAX __V4Z_PRI64 "o"
#define SCNoPTR __V4Z_PRI64 "o"

#define SCNu8   "hhu"
#define SCNu16  "hu"
#define SCNu32  "u"
#define SCNu64  __V4Z_PRI64 "u"
#define SCNuMAX __V4Z_PRI64 "u"
#define SCNuPTR __V4Z_PRI64 "u"

#define SCNx8   "hhx"
#define SCNx16  "hx"
#define SCNx32  "x"
#define SCNx64  __V4Z_PRI64 "x"
#define SCNxMAX __V4Z_PRI64 "x"
#define SCNxPTR __V4Z_PRI64 "x"

typedef struct {
    intmax_t quot;
    intmax_t rem;
} imaxdiv_t;

#ifdef __cplusplus
extern "C" {
#endif
intmax_t  strtoimax(const char *nptr, char **endptr, int base);
uintmax_t strtoumax(const char *nptr, char **endptr, int base);
#ifdef __cplusplus
}
#endif

static inline intmax_t imaxabs(intmax_t j) { return j < 0 ? -j : j; }
static inline imaxdiv_t imaxdiv(intmax_t numer, intmax_t denom) {
    imaxdiv_t r = { numer / denom, numer % denom };
    return r;
}
