/* The C library a 32-bit Mac program imports from libSystem, on the 64-bit one. Pointers the program holds are low
   addresses, so strings and buffers pass straight through; what differs is handled here: FILE objects (a small
   low-memory record stands for each), variable arguments (read from the 32-bit stack), and 4-byte long/time_t. */
#include "m32.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <math.h>
#include <runetype.h>
#include <stdio.h>
#include <stdlib.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef struct { FILE *f; } fproxy;
static uint32_t g_errno;                                   /* address of the program's errno */
#define FP(x) (((fproxy *)P(x))->f)
#define ERR(r) (*(int *)P(g_errno) = errno, (r))
static uint32_t wrap(FILE *f) { if (!f) return 0; fproxy *p = lo_alloc(sizeof *p, 1); p->f = f; return A32(p); }

void m32_libc_init(void) {
    g_errno = m32_data("_errno", 4);
    *(uint32_t *)P(m32_data("___stdoutp", 4)) = wrap(stdout);
    *(uint32_t *)P(m32_data("___stderrp", 4)) = wrap(stderr);
    *(uint32_t *)P(m32_data("___stdinp", 4)) = wrap(stdin);
    /* __sF: the three standard FILEs themselves (88 bytes each in the 32-bit view); &__sF[1] is stdout */
    uint8_t *sf = P(m32_data("___sF", 3 * 88));
    FILE *std[3] = {stdin, stdout, stderr};
    for (int i = 0; i < 3; i++) memcpy(sf + 88 * i, &std[i], sizeof(FILE *));
    /* the character tables the ctype macros read directly: 32-bit layout = magic 8, encoding 32, three 4-byte
       fields, then runetype, maplower, mapupper (256 words each) */
    uint8_t *r = P(m32_data("__DefaultRuneLocale", 4096));
    memcpy(r, "RuneMagA", 8); memcpy(r + 8, "NONE", 5);
    memcpy(r + 52, _DefaultRuneLocale.__runetype, 1024); memcpy(r + 1076, _DefaultRuneLocale.__maplower, 1024); memcpy(r + 2100, _DefaultRuneLocale.__mapupper, 1024);
}

/* ---- printf with the arguments on a 32-bit stack ---- */
int m32_format(char *out, size_t cap, const char *fmt, const uint32_t *a) {
    size_t n = 0; char tmp[512], spec[80];   /* spec: at most 30 flag/width/precision characters, two 11-digit '*' values, the conversion */
#define PUT(s, l) do { size_t L = (l); if (n < cap) memcpy(out + n, (s), L < cap - n ? L : cap - n); n += L; } while (0)
#define PUTTMP(l) do { int T = (l); if (T < 0) T = 0; if (T >= (int)sizeof tmp) T = (int)sizeof tmp - 1; PUT(tmp, T); } while (0)   /* a field wider than tmp is cut, never read past it */
    while (*fmt) {
        if (*fmt != '%') { const char *e = strchr(fmt, '%'); size_t l = e ? (size_t)(e - fmt) : strlen(fmt); PUT(fmt, l); fmt += l; continue; }
        const char *p = fmt + 1; size_t k = 0; spec[k++] = '%'; int ll = 0;
        while (*p && strchr("-+ #0", *p) && k < 30) spec[k++] = *p++;
        for (int part = 0; part < 2; part++) {                    /* width, then .precision; * takes an argument */
            if (part && *p == '.') spec[k++] = *p++; else if (part) break;
            if (*p == '*') { k += snprintf(spec + k, 12, "%d", (int)*a++); p++; }
            else while (*p >= '0' && *p <= '9' && k < 30) spec[k++] = *p++;
        }
        while (*p == 'h' || *p == 'l' || *p == 'L' || *p == 'q' || *p == 'z' || *p == 'j' || *p == 't') { if (*p == 'l' && p[1] == 'l') ll = 1; if (*p == 'q' || *p == 'j') ll = 1; p++; }
        char c = *p ? *p++ : 0; int l;
        switch (c) {
        case 'd': case 'i': spec[k++] = 'l'; spec[k++] = 'l'; spec[k++] = 'd'; spec[k] = 0;
            l = snprintf(tmp, sizeof tmp, spec, ll ? (long long)arg_u64(a, 0) : (long long)(int32_t)a[0]); a += ll ? 2 : 1; PUTTMP(l); break;
        case 'u': case 'x': case 'X': case 'o': spec[k++] = 'l'; spec[k++] = 'l'; spec[k++] = c; spec[k] = 0;
            l = snprintf(tmp, sizeof tmp, spec, ll ? (unsigned long long)arg_u64(a, 0) : (unsigned long long)a[0]); a += ll ? 2 : 1; PUTTMP(l); break;
        case 'c': spec[k++] = 'c'; spec[k] = 0; l = snprintf(tmp, sizeof tmp, spec, (int)*a++); PUTTMP(l); break;
        case 'p': l = snprintf(tmp, sizeof tmp, "0x%x", *a++); PUTTMP(l); break;
        case 'f': case 'F': case 'e': case 'E': case 'g': case 'G': case 'a': case 'A': spec[k++] = c; spec[k] = 0;
            l = snprintf(tmp, sizeof tmp, spec, arg_double(a, 0)); a += 2; PUTTMP(l); break;
        case 's': { spec[k++] = 's'; spec[k] = 0; const char *s = *a ? P(*a) : "(null)"; a++;
            if (k == 2) PUT(s, strlen(s)); else { l = snprintf(0, 0, spec, s); if (l > 0) { char *big = malloc((size_t)l + 1); if (big) { snprintf(big, (size_t)l + 1, spec, s); PUT(big, l); free(big); } } } break; }
        case 'n': *(int *)P(*a++) = (int)n; break;
        case '%': PUT("%", 1); break;
        default: PUT(fmt, p - fmt); break;
        }
        fmt = p;
    }
    if (cap) out[n < cap ? n : cap - 1] = 0;
    return (int)n;
#undef PUT
#undef PUTTMP
}
static char *fmt_alloc(const char *fmt, const uint32_t *a, int *len) { int n = m32_format(0, 0, fmt, a); char *b = malloc(n + 1); m32_format(b, n + 1, fmt, a); *len = n; return b; }
static int fmt_file(FILE *f, const char *fmt, const uint32_t *a) { int n; char *b = fmt_alloc(fmt, a, &n); fwrite(b, 1, n, f); free(b); return n; }
MAC(printf)    { return (uint32_t)fmt_file(stdout, S(0), a + 1); }
MAC(fprintf)   { return (uint32_t)fmt_file(FP(a[0]), S(1), a + 2); }
MAC(vprintf)   { return (uint32_t)fmt_file(stdout, S(0), P(a[1])); }
MAC(vfprintf)  { return (uint32_t)fmt_file(FP(a[0]), S(1), P(a[2])); }
MAC(sprintf)   { return (uint32_t)m32_format(P(a[0]), 1u << 30, S(1), a + 2); }
MAC(vsprintf)  { return (uint32_t)m32_format(P(a[0]), 1u << 30, S(1), P(a[2])); }
MAC(snprintf)  { return (uint32_t)m32_format(P(a[0]), a[1], S(2), a + 3); }
MAC(vsnprintf) { return (uint32_t)m32_format(P(a[0]), a[1], S(2), P(a[3])); }

/* ---- scanf: results go to the program's own variables, sized as 32-bit code expects ---- */
static int scan32(const char *in0, const char *fmt, const uint32_t *a, long *used) {
    const char *in = in0; int got = 0, any = 0;
    for (; *fmt; fmt++) {
        if (isspace((unsigned char)*fmt)) { while (isspace((unsigned char)*in)) in++; continue; }
        if (*fmt != '%') { if (*in != *fmt) break; in++; continue; }
        fmt++; int skip = 0, width = 0, lng = 0, half = 0;
        if (*fmt == '*') { skip = 1; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        for (; *fmt == 'l' || *fmt == 'h' || *fmt == 'L' || *fmt == 'q'; fmt++) { if (*fmt == 'h') half++; else lng++; }
        char c = *fmt; if (!c) break;
        if (c == '%') { if (*in != '%') break; in++; continue; }
        if (c == 'n') { if (!skip) *(int *)P(*a++) = (int)(in - in0); continue; }
        if (c != 'c' && c != '[') while (isspace((unsigned char)*in)) in++;
        if (!*in) { if (!any) got = -1; break; }
        any = 1;
        if (strchr("diuxXo", c)) {
            char buf[80]; int w = width && width < 79 ? width : 79; strncpy(buf, in, w); buf[w] = 0; char *e;
            long long v = c == 'd' ? strtoll(buf, &e, 10) : c == 'i' ? strtoll(buf, &e, 0) : (long long)strtoull(buf, &e, c == 'o' ? 8 : c == 'u' ? 10 : 16);
            if (e == buf) break; in += e - buf;
            if (!skip) { void *d = P(*a++); if (lng > 1) memcpy(d, &v, 8); else if (half > 1) *(int8_t *)d = (int8_t)v; else if (half) *(int16_t *)d = (int16_t)v; else *(int32_t *)d = (int32_t)v; got++; }
        } else if (strchr("feEgG", c)) {
            char buf[80]; int w = width && width < 79 ? width : 79; strncpy(buf, in, w); buf[w] = 0; char *e; double v = strtod(buf, &e);
            if (e == buf) break; in += e - buf;
            if (!skip) { void *d = P(*a++); if (lng) memcpy(d, &v, 8); else { float f = (float)v; memcpy(d, &f, 4); } got++; }
        } else if (c == 's' || c == 'c' || c == '[') {
            char set[256]; memset(set, c == 's', 256); int w = width ? width : c == 'c' ? 1 : 1 << 30;
            if (c == 's') set[' '] = set['\t'] = set['\n'] = set['\r'] = set['\f'] = set['\v'] = 0;
            if (c == 'c') memset(set, 1, 256);
            if (c == '[') { int neg = 0; fmt++; if (*fmt == '^') { neg = 1; fmt++; } memset(set, neg, 256);
                if (*fmt == ']') { set[']'] = !neg; fmt++; }
                for (; *fmt && *fmt != ']'; fmt++) { if (fmt[1] == '-' && fmt[2] && fmt[2] != ']') { for (int x = (unsigned char)fmt[0]; x <= (unsigned char)fmt[2]; x++) set[x] = !neg; fmt += 2; } else set[(unsigned char)*fmt] = !neg; }
                if (!*fmt) break; }
            char *d = skip ? 0 : P(*a++); int k = 0;
            while (*in && k < w && set[(unsigned char)*in]) { if (d) d[k] = *in; k++; in++; }
            if (!k) break;
            if (d && c != 'c') d[k] = 0;
            if (!skip) got++;
        } else break;
    }
    if (used) *used = in - in0;
    return got;
}
MAC(sscanf) { return (uint32_t)scan32(S(0), S(1), a + 2, 0); }
MAC(fscanf) {
    FILE *f = FP(a[0]); long at = ftell(f); char *buf = malloc(65536); size_t n = fread(buf, 1, 65535, f); buf[n] = 0; long used = 0;
    int r = n ? scan32(buf, S(1), a + 2, &used) : -1; fseek(f, at + used, SEEK_SET); free(buf); return (uint32_t)r;
}

/* ---- files ---- */
MAC(fopen)   { return ERR(wrap(fopen(S(0), S(1)))); }
/* freopen(path, mode, stream): the proxy keeps its address, so the program's stdout/stderr pointers stay good. With
   M32_TRACE set, the program's stderr is left alone: the trace goes there too. */
MAC(freopen) {
    fproxy *p = P(a[2]); if (!a[2]) return 0;
    if (p->f == stderr && getenv("M32_TRACE")) { fprintf(stderr, "m32: freopen of stderr to %s skipped while tracing\n", a[0] ? S(0) : "(same)"); return a[2]; }
    FILE *f = freopen(a[0] ? S(0) : NULL, S(1), p->f);
    if (!f) return 0;
    p->f = f; return a[2];
}
MAC(fclose)  { fproxy *p = P(a[0]); int r = fclose(p->f); lo_free(p); return (uint32_t)r; }
MAC(fread)   { return (uint32_t)fread(P(a[0]), a[1], a[2], FP(a[3])); }
MAC(fwrite)  { return (uint32_t)fwrite(P(a[0]), a[1], a[2], FP(a[3])); }
MAC(fseek)   { return (uint32_t)fseek(FP(a[0]), (int32_t)a[1], (int)a[2]); }
MAC(ftell)   { return (uint32_t)ftell(FP(a[0])); }
MAC(rewind)  { rewind(FP(a[0])); return 0; }
MAC(feof)    { return (uint32_t)feof(FP(a[0])); }
MAC(ferror)  { return (uint32_t)ferror(FP(a[0])); }
MAC(fflush)  { return (uint32_t)fflush(a[0] ? FP(a[0]) : 0); }
MAC(fgetc)   { return (uint32_t)fgetc(FP(a[0])); }
MAC(getc)    { return (uint32_t)fgetc(FP(a[0])); }
MAC(ungetc)  { return (uint32_t)ungetc((int)a[0], FP(a[1])); }
MAC(fputc)   { return (uint32_t)fputc((int)a[0], FP(a[1])); }
MAC(putc)    { return (uint32_t)fputc((int)a[0], FP(a[1])); }
MAC(fputs)   { return (uint32_t)fputs(S(0), FP(a[1])); }
MAC(fgets)   { return fgets(P(a[0]), (int)a[1], FP(a[2])) ? a[0] : 0; }
MAC(fileno)  { return (uint32_t)fileno(FP(a[0])); }
MAC(puts)    { return (uint32_t)puts(S(0)); }
MAC(putchar) { return (uint32_t)putchar((int)a[0]); }
MAC(perror)  { errno = *(int *)P(g_errno); perror(S(0)); return 0; }
MAC(open)    { return ERR((uint32_t)open(S(0), (int)a[1], (int)a[2])); }
MAC(close)   { return ERR((uint32_t)close((int)a[0])); }
MAC(read)    { return ERR((uint32_t)read((int)a[0], P(a[1]), a[2])); }
MAC(write)   { return ERR((uint32_t)write((int)a[0], P(a[1]), a[2])); }
MAC(lseek)   { return ERR((uint64_t)lseek((int)a[0], (off_t)arg_u64(a, 1), (int)a[3])); }
MAC(isatty)  { return (uint32_t)isatty((int)a[0]); }
MAC(chdir)   { return ERR((uint32_t)chdir(S(0))); }
MAC(mkdir)   { return ERR((uint32_t)mkdir(S(0), (mode_t)a[1])); }
MAC(remove)  { return ERR((uint32_t)remove(S(0))); }
MAC(unlink)  { return ERR((uint32_t)unlink(S(0))); }
MAC(rename)  { return ERR((uint32_t)rename(S(0), S(1))); }
MAC(access)  { return ERR((uint32_t)access(S(0), (int)a[1])); }
MAC(mmap) {   /* (addr, len, prot, flags, fd, 64-bit offset): low pages; a file is read in */
    uint32_t len = (a[1] + 0xfff) & ~0xfffu, m = pages_alloc(len); if (!m) return 0xffffffffu;
    if (!(a[3] & 0x1000) && (int)a[4] >= 0 && pread((int)a[4], P(m), a[1], (off_t)arg_u64(a, 5)) < 0) { pages_free(m, len); return ERR(0xffffffffu); }
    return m;
}
MAC(munmap)  { pages_free(a[0], (a[1] + 0xfff) & ~0xfffu); return 0; }

/* ---- memory and strings ---- */
MAC(malloc)  { return A32(lo_alloc(a[0] ? a[0] : 1, 0)); }
MAC(calloc)  { uint64_t n = (uint64_t)a[0] * a[1]; return n > 0x7fff0000u ? 0 : A32(lo_alloc(n ? (uint32_t)n : 1, 1)); }
MAC(realloc) { return A32(lo_realloc(a[0] ? P(a[0]) : 0, a[1] ? a[1] : 1, 0)); }
MAC(free)    { if (a[0]) lo_free(P(a[0])); return 0; }
MAC(memcpy)  { memmove(P(a[0]), P(a[1]), a[2]); return a[0]; }
MAC(memmove) { memmove(P(a[0]), P(a[1]), a[2]); return a[0]; }
MAC(memset)  { memset(P(a[0]), (int)a[1], a[2]); return a[0]; }
MAC(memcmp)  { return (uint32_t)memcmp(P(a[0]), P(a[1]), a[2]); }
MAC(memchr)  { return A32(memchr(P(a[0]), (int)a[1], a[2])); }
MAC(strlen)  { return (uint32_t)strlen(S(0)); }
MAC(strcpy)  { strcpy(P(a[0]), S(1)); return a[0]; }
MAC(strncpy) { strncpy(P(a[0]), S(1), a[2]); return a[0]; }
MAC(strlcpy) { return (uint32_t)strlcpy(P(a[0]), S(1), a[2]); }
MAC(strlcat) { return (uint32_t)strlcat(P(a[0]), S(1), a[2]); }
MAC(strcat)  { strcat(P(a[0]), S(1)); return a[0]; }
MAC(strncat) { strncat(P(a[0]), S(1), a[2]); return a[0]; }
MAC(strcmp)  { return (uint32_t)strcmp(S(0), S(1)); }
MAC(strncmp) { return (uint32_t)strncmp(S(0), S(1), a[2]); }
MAC(strcasecmp)  { return (uint32_t)strcasecmp(S(0), S(1)); }
MAC(strncasecmp) { return (uint32_t)strncasecmp(S(0), S(1), a[2]); }
MAC(strchr)  { return A32(strchr(S(0), (int)a[1])); }
MAC(strrchr) { return A32(strrchr(S(0), (int)a[1])); }
MAC(strstr)  { return A32(strstr(S(0), S(1))); }
MAC(strdup)  { return A32(lo_strdup(S(0))); }
MAC(strerror){ static uint32_t b; if (!b) b = A32(lo_alloc(256, 1)); strlcpy(P(b), strerror((int)a[0]), 256); return b; }
MAC(atoi)    { return (uint32_t)atoi(S(0)); }
MAC(atol)    { return (uint32_t)atol(S(0)); }
MAC(strtol)  { char *e; long v = strtol(S(0), &e, (int)a[2]); if (a[1]) *(uint32_t *)P(a[1]) = A32(e); return (uint32_t)(v > INT32_MAX ? INT32_MAX : v < INT32_MIN ? INT32_MIN : v); }
MAC(strtoul) { char *e; unsigned long v = strtoul(S(0), &e, (int)a[2]); if (a[1]) *(uint32_t *)P(a[1]) = A32(e); return (uint32_t)(v > UINT32_MAX ? UINT32_MAX : v); }
MAC(atof)    { return ret_double(atof(S(0))); }
MAC(strtod)  { char *e; double v = strtod(S(0), &e); if (a[1]) *(uint32_t *)P(a[1]) = A32(e); return ret_double(v); }
MAC(toupper) { return (uint32_t)toupper((int)a[0]); }
MAC(tolower) { return (uint32_t)tolower((int)a[0]); }
MAC(__toupper) { return (uint32_t)toupper((int)a[0]); }
MAC(__tolower) { return (uint32_t)tolower((int)a[0]); }
MAC(__maskrune) { return (uint32_t)__maskrune((__darwin_ct_rune_t)a[0], a[1]); }
MAC(abs)     { return (uint32_t)abs((int)a[0]); }
MAC(rand)    { return (uint32_t)rand(); }
MAC(srand)   { srand(a[0]); return 0; }

/* ---- maths (results come back on the x87 stack) ---- */
#define M1(n) MAC(n) { return ret_double(n(arg_double(a, 0))); }
M1(sin) M1(cos) M1(tan) M1(asin) M1(acos) M1(atan) M1(sqrt) M1(floor) M1(ceil) M1(fabs) M1(exp) M1(exp2) M1(log) M1(log10) M1(round) M1(rint) M1(trunc)
#define F1(n) MAC(n) { float f; memcpy(&f, a, 4); return ret_double(n(f)); }      /* float arguments are 4 bytes */
F1(sinf) F1(cosf) F1(tanf) F1(sqrtf) F1(floorf) F1(ceilf) F1(fabsf) F1(roundf) F1(rintf) F1(truncf) F1(expf) F1(logf) F1(atanf)
MAC(remainder) { return ret_double(remainder(arg_double(a, 0), arg_double(a, 2))); }
MAC(powf)  { float x, y; memcpy(&x, a, 4); memcpy(&y, a + 1, 4); return ret_double(powf(x, y)); }
MAC(atan2f) { float x, y; memcpy(&x, a, 4); memcpy(&y, a + 1, 4); return ret_double(atan2f(x, y)); }
MAC(pow)   { return ret_double(pow(arg_double(a, 0), arg_double(a, 2))); }
MAC(atan2) { return ret_double(atan2(arg_double(a, 0), arg_double(a, 2))); }
MAC(fmod)  { return ret_double(fmod(arg_double(a, 0), arg_double(a, 2))); }
MAC(__divdi3)  { int64_t d = (int64_t)arg_u64(a, 2); return d ? (uint64_t)((int64_t)arg_u64(a, 0) / d) : 0; }
MAC(__moddi3)  { int64_t d = (int64_t)arg_u64(a, 2); return d ? (uint64_t)((int64_t)arg_u64(a, 0) % d) : 0; }
MAC(__udivdi3) { uint64_t d = arg_u64(a, 2); return d ? arg_u64(a, 0) / d : 0; }
MAC(__umoddi3) { uint64_t d = arg_u64(a, 2); return d ? arg_u64(a, 0) % d : 0; }

/* ---- process ---- */
MAC(__error) { return g_errno; }
MAC(getenv)  { const char *v = getenv(S(0)); return v ? A32(lo_strdup(v)) : 0; }
MAC(putenv)  { return (uint32_t)putenv(strdup(S(0))); }
MAC(time)    { time_t t = time(0); if (a[0]) *(uint32_t *)P(a[0]) = (uint32_t)t; return (uint32_t)t; }
MAC(atexit)  { return 0; }                                  /* the program's exit handlers are not run: exit ends the process */
MAC(exit)    { fflush(0); _exit((int)a[0]); }
MAC(_exit)   { _exit((int)a[0]); }
MAC(abort)   { fflush(0); fprintf(stderr, "m32: the program called abort\n"); _exit(134); }
MAC(usleep)  { usleep(a[0]); return 0; }
MAC(sleep)   { return sleep(a[0]); }
MAC(qsort) {  /* the comparison function is program code */
    uint32_t base = a[0], n = a[1], sz = a[2], cmp = a[3]; uint8_t *t = malloc(sz ? sz : 1);
    for (uint32_t i = 1; i < n; i++) {                       /* insertion sort: stable, and calls out only with low addresses */
        uint32_t j = i;
        while (j > 0) { uint32_t args[2] = {base + (j - 1) * sz, base + j * sz}; if ((int32_t)m32_call(cmp, args, 2) <= 0) break;
            memcpy(t, P(args[0]), sz); memcpy(P(args[0]), P(args[1]), sz); memcpy(P(args[1]), t, sz); j--; }
    }
    free(t); return 0;
}

/* ---- helpers compilers and newer SDKs add ---- */
MAC(__assert_rtn) { fprintf(stderr, "m32: assertion failed: %s, %s line %u: %s\n", a[0] ? S(0) : "", a[1] ? S(1) : "", a[2], a[3] ? S(3) : ""); fflush(0); _exit(134); }
MAC(__stack_chk_fail) { fprintf(stderr, "m32: the program's stack check failed\n"); fflush(0); _exit(134); }
MAC(__bzero) { memset(P(a[0]), 0, a[1]); return 0; }
MAC(bzero)   { memset(P(a[0]), 0, a[1]); return 0; }
MAC(memset_pattern16) { uint8_t *d = P(a[0]); const uint8_t *pat = P(a[1]); for (uint32_t i = 0; i < a[2]; i++) d[i] = pat[i & 15]; return 0; }
MAC(__strlcpy_chk) { return (uint32_t)strlcpy(P(a[0]), S(1), a[2]); }
MAC(__strcpy_chk)  { strcpy(P(a[0]), S(1)); return a[0]; }
MAC(__memcpy_chk)  { memmove(P(a[0]), P(a[1]), a[2]); return a[0]; }
MAC(__memset_chk)  { memset(P(a[0]), (int)a[1], a[2]); return a[0]; }
MAC(__vsnprintf_chk) { return (uint32_t)m32_format(P(a[0]), a[1], S(4), P(a[5])); }
MAC(__snprintf_chk)  { return (uint32_t)m32_format(P(a[0]), a[1], S(4), a + 5); }
MAC(__sprintf_chk)   { return (uint32_t)m32_format(P(a[0]), a[2] ? a[2] : 1u << 30, S(3), a + 4); }
MAC(__fixunssfdi) { float f; memcpy(&f, a, 4); return f <= 0 ? 0 : (uint64_t)f; }
MAC(__fixunsdfdi) { double d = arg_double(a, 0); return d <= 0 ? 0 : (uint64_t)d; }
MAC(__fixsfdi)    { float f; memcpy(&f, a, 4); return (uint64_t)(int64_t)f; }
MAC(__fixdfdi)    { return (uint64_t)(int64_t)arg_double(a, 0); }
MAC(system)  { return 0xffffffffu; }                         /* no shell commands from a converted program */
#define C1(n) MAC(n) { return (uint32_t)n((int)a[0]); }
C1(isspace) C1(isalpha) C1(isdigit) C1(isalnum) C1(isupper) C1(islower) C1(isprint) C1(ispunct) C1(isxdigit) C1(iscntrl)

/* ---- folders: one low-memory record per open folder holds the entry handed to the program (the entry layout with
   64-bit file numbers is the same for 32-bit programs) ---- */
typedef struct { DIR *d; struct dirent e; } dproxy;
MAC(opendir)  { DIR *d = opendir(S(0)); if (!d) return ERR(0); dproxy *p = lo_alloc(sizeof *p, 1); p->d = d; return A32(p); }
MAC(readdir_INODE64) { dproxy *p = P(a[0]); struct dirent *e = readdir(p->d); if (!e) return 0; memcpy(&p->e, e, sizeof p->e); return A32(&p->e); }
/* plain readdir (before 10.5): ino 4, reclen 2, type 1, namlen 1, name[256] */
MAC(readdir)  {
    dproxy *p = P(a[0]); struct dirent *e = readdir(p->d); if (!e) return 0;
    uint8_t *o = (uint8_t *)&p->e; memset(o, 0, 264);
    *(uint32_t *)o = (uint32_t)e->d_ino; *(uint16_t *)(o + 4) = 264; o[6] = e->d_type; o[7] = (uint8_t)(e->d_namlen > 255 ? 255 : e->d_namlen);
    memcpy(o + 8, e->d_name, o[7]); return A32(o);
}
MAC(closedir) { dproxy *p = P(a[0]); int r = closedir(p->d); lo_free(p); return (uint32_t)r; }

/* ---- time, users, signals, file status: structures with the 32-bit layout ---- */
#include <pwd.h>
#include <signal.h>
#include <sys/stat.h>
static void tm_to32(const struct tm *t, uint32_t *o) {    /* 9 ints, then long gmtoff, char *zone */
    if (!t) return;
    int32_t v[9] = {t->tm_sec, t->tm_min, t->tm_hour, t->tm_mday, t->tm_mon, t->tm_year, t->tm_wday, t->tm_yday, t->tm_isdst};
    memcpy(o, v, 36); o[9] = (uint32_t)t->tm_gmtoff; static uint32_t zone; if (!zone) zone = A32(lo_strdup(t->tm_zone ? t->tm_zone : "")); o[10] = zone;
}
static void tm_from32(const uint32_t *o, struct tm *t) {
    memset(t, 0, sizeof *t); int32_t v[9]; memcpy(v, o, 36);
    t->tm_sec = v[0]; t->tm_min = v[1]; t->tm_hour = v[2]; t->tm_mday = v[3]; t->tm_mon = v[4]; t->tm_year = v[5]; t->tm_wday = v[6]; t->tm_yday = v[7]; t->tm_isdst = v[8]; t->tm_gmtoff = (int32_t)o[9];
}
static uint32_t *tm_buf(void) { static uint32_t b; if (!b) b = A32(lo_alloc(48, 1)); return P(b); }
MAC(localtime) { time_t t = (int32_t)*(uint32_t *)P(a[0]); struct tm r; uint32_t *o = tm_buf(); tm_to32(localtime_r(&t, &r), o); return A32(o); }
MAC(gmtime)    { time_t t = (int32_t)*(uint32_t *)P(a[0]); struct tm r; uint32_t *o = tm_buf(); tm_to32(gmtime_r(&t, &r), o); return A32(o); }
MAC(mktime)    { struct tm t; tm_from32(P(a[0]), &t); time_t r = mktime(&t); tm_to32(&t, P(a[0])); return (uint32_t)r; }
MAC(ctime)     { static uint32_t b; if (!b) b = A32(lo_alloc(32, 1)); time_t t = (int32_t)*(uint32_t *)P(a[0]); ctime_r(&t, P(b)); return b; }
MAC(strftime)  { struct tm t; tm_from32(P(a[3]), &t); return (uint32_t)strftime(P(a[0]), a[1], S(2), &t); }
MAC(strtok)    { return A32(strtok(P(a[0]), S(1))); }      /* its saved place is inside the program's own string */
MAC(kill)      { return (uint32_t)kill((pid_t)a[0], (int)a[1]); }
MAC(getpid)    { return (uint32_t)getpid(); }
MAC(getuid)    { return (uint32_t)getuid(); }
MAC(signal)    { return 0; }   /* the program's signal handlers are not installed (default actions stay) */
static uint32_t pw_to32(const struct passwd *p) {          /* name, passwd, uid, gid, change, class, gecos, dir, shell, expire */
    if (!p) return 0;
    static uint32_t b; if (!b) b = A32(lo_alloc(40, 1));
    uint32_t *o = P(b);
    o[0] = A32(lo_strdup(p->pw_name ?: "")); o[1] = A32(lo_strdup("*")); o[2] = p->pw_uid; o[3] = p->pw_gid; o[4] = 0;
    o[5] = A32(lo_strdup(p->pw_class ?: "")); o[6] = A32(lo_strdup(p->pw_gecos ?: "")); o[7] = A32(lo_strdup(p->pw_dir ?: "")); o[8] = A32(lo_strdup(p->pw_shell ?: "")); o[9] = 0;
    return b;
}
MAC(getpwnam)  { return pw_to32(getpwnam(S(0))); }
MAC(getpwuid)  { return pw_to32(getpwuid((uid_t)a[0])); }
/* stat with 64-bit file numbers (the $INODE64 variant every 10.5+ program uses), 32-bit layout, 108 bytes:
   dev, mode, nlink, ino(8), uid, gid, rdev, 4 timespecs {sec, nsec}, size(8), blocks(8), blksize, flags, gen... */
static uint32_t stat_out(int r, const struct stat *st, uint32_t out) {
    if (r) return ERR(0xffffffffu);
    uint8_t *o = P(out); memset(o, 0, 108);
    *(uint32_t *)(o + 0) = (uint32_t)st->st_dev; *(uint16_t *)(o + 4) = st->st_mode; *(uint16_t *)(o + 6) = st->st_nlink;
    memcpy(o + 8, &st->st_ino, 8); *(uint32_t *)(o + 16) = st->st_uid; *(uint32_t *)(o + 20) = st->st_gid; *(uint32_t *)(o + 24) = (uint32_t)st->st_rdev;
    const struct timespec ts[4] = {st->st_atimespec, st->st_mtimespec, st->st_ctimespec, st->st_birthtimespec};
    for (int i = 0; i < 4; i++) { *(uint32_t *)(o + 28 + 8 * i) = (uint32_t)ts[i].tv_sec; *(uint32_t *)(o + 32 + 8 * i) = (uint32_t)ts[i].tv_nsec; }
    memcpy(o + 60, &st->st_size, 8); memcpy(o + 68, &st->st_blocks, 8);
    *(uint32_t *)(o + 76) = (uint32_t)st->st_blksize; *(uint32_t *)(o + 80) = st->st_flags; *(uint32_t *)(o + 84) = st->st_gen;
    return 0;
}
MAC(stat_INODE64)  { struct stat st; return stat_out(stat(S(0), &st), &st, a[1]); }
MAC(lstat_INODE64) { struct stat st; return stat_out(lstat(S(0), &st), &st, a[1]); }
MAC(fstat_INODE64) { struct stat st; return stat_out(fstat((int)a[0], &st), &st, a[1]); }
/* plain stat (programs built before 10.5): 32-bit file numbers, 96 bytes: dev, ino, mode, nlink, uid, gid, rdev,
   3 timespecs, size(8), blocks(8), blksize, flags, gen, spare. Writing the 108-byte layout here overran the
   program's stack (measured: Angband 3.0.9b died in fstat). */
static uint32_t stat_out_old(int r, const struct stat *st, uint32_t out) {
    if (r) return ERR(0xffffffffu);
    uint8_t *o = P(out); memset(o, 0, 96);
    *(uint32_t *)(o + 0) = (uint32_t)st->st_dev; *(uint32_t *)(o + 4) = (uint32_t)st->st_ino; *(uint16_t *)(o + 8) = st->st_mode; *(uint16_t *)(o + 10) = st->st_nlink;
    *(uint32_t *)(o + 12) = st->st_uid; *(uint32_t *)(o + 16) = st->st_gid; *(uint32_t *)(o + 20) = (uint32_t)st->st_rdev;
    const struct timespec ts[3] = {st->st_atimespec, st->st_mtimespec, st->st_ctimespec};
    for (int i = 0; i < 3; i++) { *(uint32_t *)(o + 24 + 8 * i) = (uint32_t)ts[i].tv_sec; *(uint32_t *)(o + 28 + 8 * i) = (uint32_t)ts[i].tv_nsec; }
    memcpy(o + 48, &st->st_size, 8); memcpy(o + 56, &st->st_blocks, 8);
    *(uint32_t *)(o + 64) = (uint32_t)st->st_blksize; *(uint32_t *)(o + 68) = st->st_flags; *(uint32_t *)(o + 72) = st->st_gen;
    return 0;
}
MAC(stat)      { struct stat st; return stat_out_old(stat(S(0), &st), &st, a[1]); }
MAC(lstat)     { struct stat st; return stat_out_old(lstat(S(0), &st), &st, a[1]); }
MAC(fstat)     { struct stat st; return stat_out_old(fstat((int)a[0], &st), &st, a[1]); }
/* the user this process runs as: getlogin() names the login session, which for an app started from another
   session can be root (measured: a converted game then looked for its files under /var/root) */
MAC(getlogin)  { static uint32_t b; struct passwd *p = getpwuid(getuid()); const char *n = p ? p->pw_name : getlogin(); if (!n) return 0; if (!b) b = A32(lo_strdup(n)); return b; }
MAC(fdopen)    { return wrap(fdopen((int)a[0], S(1))); }
MAC(mkstemp)   { int fd = mkstemp(P(a[0])); return fd < 0 ? ERR((uint32_t)-1) : (uint32_t)fd; }
MAC(pause)     { return (uint32_t)pause(); }

/* odds and ends Scrivener imports */
MAC(fminf)   { float x, y; memcpy(&x, a, 4); memcpy(&y, a + 1, 4); return ret_double(fminf(x, y)); }
MAC(fmodf)   { float x, y; memcpy(&x, a, 4); memcpy(&y, a + 1, 4); return ret_double(fmodf(x, y)); }
MAC(__strncpy_chk) { if (a[2] > a[3]) m32_fatal("strncpy of %u bytes into %u", a[2], a[3]); strncpy(P(a[0]), S(1), a[2]); return a[0]; }
MAC(strcspn) { return (uint32_t)strcspn(S(0), S(1)); }
MAC(random)  { return (uint32_t)random(); }
MAC(srandom) { srandom(a[0]); return 0; }
MAC(getcwd) {                /* (buf, size): a NULL buffer gets one allocated low, as libc does */
    char tmp[PATH_MAX]; if (!getcwd(tmp, sizeof tmp)) return ERR(0);
    size_t n = strlen(tmp) + 1;
    if (!a[0]) return A32(lo_strdup(tmp));
    if (a[1] < n) { errno = ERANGE; return ERR(0); }
    memcpy(P(a[0]), tmp, n); return a[0];
}
