/* Windows functions older 32-bit games import that the rest of the runtime does not have (found with
   tools/missing32.py on C&C 3 and its d3dx9/msvcr80). Most are thin forms of functions implemented elsewhere: they
   call those natives (pe2_native_fn) with their arguments converted. Where Windows itself may fail and programs handle
   it (no process snapshots, no NetBIOS, no IME candidate lists, no overlapped socket receive), they fail the same way. */
#include "pe2.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/statvfs.h>

static uint64_t call(const char *dll, const char *name, uint32_t *args) {
    pe2_fn f = pe2_native_fn(dll, name);
    if (!f) { fprintf(stderr, "pe2: %s!%s is needed by another function and missing\n", dll, name); return 0; }
    return f(args);
}
static uint16_t *lo_w(const char *s) {              /* a low-memory wide copy a native can take */
    if (!s) return 0;
    size_t n = strlen(s) + 1; uint16_t *w = lo_alloc((uint32_t)(n * 2), 1); u2w(s, w, (uint32_t)n); return w;
}

/* ---------------- kernel32 ---------------- */
extern uint32_t pe2_exe_base;
NATIVE(kernel32, GetModuleHandleExA, 3) {
    /* GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS (4): the module holding an address; the program's code is rewritten
       into one Mac binary, so an address in it answers with the program */
    uint32_t h;
    if (a[0] & 4) h = pe2_exe_base;
    else { uint32_t p[1] = {a[1]}; h = (uint32_t)call("kernel32.dll", "GetModuleHandleA", p); }
    if (a[2]) *(uint32_t *)P(a[2]) = h;
    if (!h) set_last_error(126);
    return h != 0;
}
NATIVE(kernel32, CopyFileA, 3) {
    uint16_t *x = lo_w(P(a[0])), *y = lo_w(P(a[1])); uint32_t p[3] = {A32(x), A32(y), a[2]};
    uint32_t r = (uint32_t)call("kernel32.dll", "CopyFileW", p); lo_free(x); lo_free(y); return r;
}
NATIVE(kernel32, CreateToolhelp32Snapshot, 2) { set_last_error(50); return 0xffffffff; }   /* ERROR_NOT_SUPPORTED */
NATIVE(kernel32, Thread32First, 2) { set_last_error(18); return 0; }
NATIVE(kernel32, Thread32Next, 2) { set_last_error(18); return 0; }
NATIVE(kernel32, DebugBreak, 0) { return 0; }
NATIVE(kernel32, ExpandEnvironmentStringsA, 3) {
    const char *s = P(a[0]); char out[8192]; size_t o = 0;
    pe2_fn get = pe2_native_fn("kernel32.dll", "GetEnvironmentVariableA");
    while (*s && o < sizeof out - 1) {
        const char *e = *s == '%' ? strchr(s + 1, '%') : 0;
        if (e && e > s + 1 && get) {
            char *name = lo_alloc((uint32_t)(e - s), 1), *val = lo_alloc(4096, 1); memcpy(name, s + 1, e - s - 1);
            uint32_t p[3] = {A32(name), A32(val), 4096}; uint32_t n = (uint32_t)get(p);
            if (n && n < 4096) { size_t k = strlen(val); if (o + k >= sizeof out) k = sizeof out - 1 - o; memcpy(out + o, val, k); o += k; s = e + 1; }
            else { size_t k = e - s + 1; if (o + k >= sizeof out) k = sizeof out - 1 - o; memcpy(out + o, s, k); o += k; s = e + 1; }   /* unknown: kept as written */
            lo_free(name); lo_free(val);
        } else out[o++] = *s++;
    }
    out[o] = 0;
    if (a[1] && a[2] > o) memcpy(P(a[1]), out, o + 1);
    return (uint32_t)o + 1;                          /* characters needed, with the NUL */
}
NATIVE(kernel32, GetConsoleTitleA, 2) { return 0; }
NATIVE(kernel32, SetConsoleCursorInfo, 2) { return 1; }
NATIVE(kernel32, WriteConsoleOutputA, 5) { return 1; }
NATIVE(kernel32, SetNamedPipeHandleState, 4) { set_last_error(6); return 0; }
NATIVE(kernel32, GetDiskFreeSpaceExW, 4) {
    struct statvfs v; if (statvfs(pe2_root, &v)) { host_errno_to_win(); return 0; }
    uint64_t avail = (uint64_t)v.f_bavail * v.f_frsize, total = (uint64_t)v.f_blocks * v.f_frsize, free_ = (uint64_t)v.f_bfree * v.f_frsize;
    if (a[1]) memcpy(P(a[1]), &avail, 8);
    if (a[2]) memcpy(P(a[2]), &total, 8);
    if (a[3]) memcpy(P(a[3]), &free_, 8);
    return 1;
}
NATIVE(kernel32, GetLongPathNameW, 3) {              /* no short (8.3) names here: the long name is the name given */
    uint32_t n = wlen(P(a[0]));
    if (!a[1] || a[2] <= n) return n + 1;
    memmove(P(a[1]), P(a[0]), 2 * (n + 1)); return n;
}
NATIVE(kernel32, GetTempFileNameA, 4) {
    uint16_t *d = lo_w(P(a[0])), *pre = a[1] ? lo_w(P(a[1])) : 0, *out = lo_alloc(2 * 600, 1);
    uint32_t p[4] = {A32(d), A32(pre), a[2], A32(out)};
    uint32_t r = (uint32_t)call("kernel32.dll", "GetTempFileNameW", p);
    if (r) { char *u = w2u(out); snprintf(P(a[3]), 260, "%s", u); free(u); }
    lo_free(d); if (pre) lo_free(pre); lo_free(out); return r;
}
NATIVE(kernel32, GetTimeFormatW, 6) {
    char t[64]; uint32_t p[6] = {a[0], a[1], a[2], 0, A32(t), sizeof t};
    char *tl = lo_alloc(sizeof t, 1); p[4] = A32(tl);
    uint32_t k = (uint32_t)call("kernel32.dll", "GetTimeFormatA", p);
    if (k && a[5]) u2w(tl, P(a[4]), a[5]);
    lo_free(tl); return k;
}
NATIVE(kernel32, GlobalReAlloc, 3) {
    if (!a[0]) { uint32_t p[2] = {a[2], a[1]}; return call("kernel32.dll", "GlobalAlloc", p); }
    void *n = lo_realloc(P(a[0]), a[1] ? a[1] : 1, (a[2] & 0x40) != 0);   /* GMEM_ZEROINIT */
    if (!n) set_last_error(8);
    return A32(n);
}
NATIVE(kernel32, OpenEventA, 3) { set_last_error(2); return 0; }   /* events here have no names: none is open */
NATIVE(kernel32, QueueUserAPC, 3) { set_last_error(50); return 0; }
NATIVE(kernel32, ReadProcessMemory, 5) {             /* only this process exists: a copy within it */
    if (a[3]) memmove(P(a[2]), P(a[1]), a[3]);
    if (a[4]) *(uint32_t *)P(a[4]) = a[3];
    return 1;
}
NATIVE(kernel32, lstrcpyW, 2) { memmove(P(a[0]), P(a[1]), 2 * (wlen(P(a[1])) + 1)); return a[0]; }

/* ---------------- gdi32: text-layout queries are refused (programs then measure with GetTextExtentPoint) ---------------- */
NATIVE(gdi32, GetCharacterPlacementA, 6) { return 0; }
NATIVE(gdi32, GetCharacterPlacementW, 6) { return 0; }
NATIVE(gdi32, GetFontLanguageInfo, 1) { return 0; }
NATIVE(gdi32, GetGlyphOutlineA, 7) { return 0xffffffff; }        /* GDI_ERROR, as GetGlyphOutlineW */
NATIVE(gdi32, GetOutlineTextMetricsA, 3) { return 0; }
NATIVE(gdi32, GetTextExtentPointI, 4) { return 0; }
NATIVE(gdi32, SetDeviceGammaRamp, 2) { return 1; }               /* accepted; the Mac display keeps its own */
NATIVE(gdi32, SetMapMode, 2) { return 1; }                       /* MM_TEXT, the only mode here */
NATIVE(gdi32, TranslateCharsetInfo, 3) { return 0; }

/* ---------------- imm32: no input method window ---------------- */
NATIVE(imm32, ImmCreateContext, 0) { return 0; }
NATIVE(imm32, ImmDestroyContext, 1) { return 1; }
NATIVE(imm32, ImmGetCandidateListCountW, 2) { if (a[1]) *(uint32_t *)P(a[1]) = 0; return 0; }
NATIVE(imm32, ImmGetCandidateListW, 4) { return 0; }
NATIVE(imm32, ImmGetIMEFileNameA, 3) { return 0; }
NATIVE(imm32, ImmGetProperty, 2) { return 0; }

/* ---------------- others ---------------- */
NATIVE(netapi32, Netbios, 1) { uint8_t *ncb = P(a[0]); ncb[1] = 0x40; return 0x40; }   /* NRC_SYSTEM: no NetBIOS */
NATIVE(ole32, CoGetObject, 4) { if (a[3]) *(uint32_t *)P(a[3]) = 0; return 0x800401e4u; }   /* MK_E_SYNTAX */
NATIVE(ole32, OleRun, 1) { return 0; }
NATIVE(wininet, InternetCrackUrlA, 4) { set_last_error(12006); return 0; }   /* ERROR_INTERNET_UNRECOGNIZED_SCHEME */
NATIVE_ORD(dsound, DirectSoundCaptureEnumerateW, 8, 2) { return 0; }        /* no capture devices: the callback never runs */

NATIVE(shlwapi, PathFindFileNameA, 1) {
    char *s = P(a[0]), *f = s;
    for (char *c = s; *c; c++) if ((*c == '\\' || *c == '/' || *c == ':') && c[1]) f = c + 1;
    return A32(f);
}
NATIVE(shlwapi, PathRemoveExtensionA, 1) {
    char *s = P(a[0]), *dot = 0;
    for (char *c = s; *c; c++) { if (*c == '.') dot = c; else if (*c == '\\' || *c == '/' || *c == ' ') dot = 0; }
    if (dot) *dot = 0;
    return 0;
}

/* ws2_32 event objects are kernel events */
NATIVE(ws2_32, WSACreateEvent, 0) { uint32_t p[4] = {0, 1, 0, 0}; return call("kernel32.dll", "CreateEventA", p); }   /* manual reset */
NATIVE(ws2_32, WSACloseEvent, 1) { uint32_t p[1] = {a[0]}; return call("kernel32.dll", "CloseHandle", p); }
NATIVE(ws2_32, WSASetEvent, 1) { uint32_t p[1] = {a[0]}; return call("kernel32.dll", "SetEvent", p); }
NATIVE(ws2_32, WSAResetEvent, 1) { uint32_t p[1] = {a[0]}; return call("kernel32.dll", "ResetEvent", p); }
NATIVE(ws2_32, WSAWaitForMultipleEvents, 5) {         /* WSA_WAIT_EVENT_0 / WSA_WAIT_TIMEOUT match WaitForMultipleObjects */
    uint32_t p[4] = {a[0], a[1], a[2], a[3]}; return call("kernel32.dll", "WaitForMultipleObjects", p);
}
NATIVE(ws2_32, WSARecv, 7) { set_last_error(10045); return 0xffffffff; }          /* WSAEOPNOTSUPP: overlapped I/O */
NATIVE(ws2_32, WSARecvFrom, 9) { set_last_error(10045); return 0xffffffff; }
NATIVE(ws2_32, WSAGetOverlappedResult, 5) { set_last_error(10045); return 0; }

/* ---------------- user32 ---------------- */
#ifndef PE2_GUI32   /* the full window layer reads the cursor file itself (w32glue.m) */
NATIVE(user32, LoadCursorFromFileA, 1) {             /* .cur/.ani files are not read: the arrow, so a pointer still shows */
    uint32_t p[2] = {0, 32512}; pe2_fn f = pe2_native_fn("user32.dll", "LoadCursorA");
    return f ? f(p) : 32512;
}
#endif

/* wsprintfA/W: Windows' own small printf (no floating point). Arguments follow the format on the stack. */
static uint32_t wfmt(char *out, uint32_t cap, const char *f, const uint32_t *arg, int wide) {
    uint32_t o = 0;
    #define PUT(ch) do { if (o + 1 < cap) out[o] = (ch); o++; } while (0)
    while (*f) {
        if (*f != '%') { PUT(*f++); continue; }
        f++;
        if (*f == '%') { PUT('%'); f++; continue; }
        char spec[16] = "%"; int k = 1;
        while (*f && strchr("-#0 +", *f) && k < 6) spec[k++] = *f++;
        int width = 0, prec = -1;
        while (*f >= '0' && *f <= '9') width = width * 10 + (*f++ - '0');
        if (*f == '.') { f++; prec = 0; while (*f >= '0' && *f <= '9') prec = prec * 10 + (*f++ - '0'); }
        int lng = 0, sht = 0, i64 = 0;
        for (;;) {
            if (*f == 'l') { lng = 1; f++; } else if (*f == 'h') { sht = 1; f++; }
            else if (f[0] == 'I' && f[1] == '6' && f[2] == '4') { i64 = 1; f += 3; } else break;
        }
        char c = *f ? *f++ : 0, buf[512]; buf[0] = 0;
        if (width) k += snprintf(spec + k, sizeof spec - k, "%d", width);
        if (prec >= 0) k += snprintf(spec + k, sizeof spec - k, ".%d", prec);
        switch (c) {
        case 'd': case 'i': case 'u': case 'x': case 'X': {
            uint64_t v = *arg++; if (i64) v |= (uint64_t)*arg++ << 32;
            snprintf(spec + k, sizeof spec - k, "ll%c", c);
            if (c == 'd' || c == 'i') snprintf(buf, sizeof buf, spec, i64 ? (long long)v : (long long)(sht ? (int16_t)v : (int32_t)v));
            else snprintf(buf, sizeof buf, spec, (unsigned long long)(sht ? (uint16_t)v : v));
            break; }
        case 'p': snprintf(buf, sizeof buf, "%08X", *arg++); break;
        case 'c': case 'C': {
            uint32_t v = *arg++; int w = c == 'C' ? !wide : wide; if (lng) w = 1; if (sht) w = 0;
            char ch[8] = {0}; if (w) { uint16_t ws[2] = {(uint16_t)v, 0}; char *u = w2u(ws); snprintf(ch, sizeof ch, "%s", u); free(u); } else ch[0] = (char)v;
            spec[k] = 's'; spec[k + 1] = 0; snprintf(buf, sizeof buf, spec, ch); break; }
        case 's': case 'S': {
            uint32_t v = *arg++; int w = c == 'S' ? !wide : wide; if (lng) w = 1; if (sht) w = 0;
            char *s = !v ? strdup("(null)") : w ? w2u(P(v)) : strdup(P(v));
            spec[k] = 's'; spec[k + 1] = 0; snprintf(buf, sizeof buf, spec, s); free(s); break; }
        default: if (c) { PUT('%'); PUT(c); } continue;
        }
        for (char *b = buf; *b; b++) PUT(*b);
    }
    if (cap) out[o < cap ? o : cap - 1] = 0;
    return o < cap ? o : cap - 1;
    #undef PUT
}
CDECL(user32, wsprintfA) { return wfmt(P(a[0]), 1025, P(a[1]), a + 2, 0); }   /* the output buffer is at most 1024 */
CDECL(user32, wsprintfW) {
    char *f = w2u(P(a[1])), tmp[4096]; wfmt(tmp, sizeof tmp, f, a + 2, 1); free(f);
    return u2w(tmp, P(a[0]), 1025);
}
