/* 32-bit side of the SAGE FPS patch under DAISY: what the upstream DLL got from Windows, its CRT and its own files.
   Built with the vendored upstream sources for i686-pc-windows-msvc and placed in the exe's .sagefx/.sagefd sections.
   - Windows calls go through the game's own import table slots (addresses in baked_layout.h): timeGetTime,
     OutputDebugStringA (DAISY prints it with PE2_TRACE). powf is computed on the x87 unit (x87_powf.h).
   - The patch transaction is the "baked" one: a code site must already hold its replacement (sage_fps.py bake wrote
     it); data (vtable slots) is written at run time as upstream does, and rolled back on failure. */
#include "common.h"
#include "config.h"
#include "game_layout.h"
#include "log.h"
#include "memory_patch.h"
#include "baked_layout.h"
#include "x87_powf.h"

#define SAGE_STR2(x) #x
#define SAGE_STR(x) SAGE_STR2(x)
const GameLayout g_sage_baked_layout = SAGE_BAKED_LAYOUT;
const Config g_sage_retail_config = { TRUE, TRUE, 30u, TRUE };
int _fltused;

/* ---- C runtime pieces the compiler may call ---- */
void *memcpy(void *d, const void *s, size_t n) { u8 *a = d; const u8 *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int c, size_t n) { u8 *a = d; while (n--) *a++ = (u8)c; return d; }
int memcmp(const void *x, const void *y, size_t n) {
    const u8 *a = x, *b = y;
    for (; n; n--, a++, b++) if (*a != *b) return *a < *b ? -1 : 1;
    return 0;
}
size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
u32 load_u32(const void *address) { u32 v; memcpy(&v, address, 4); return v; }

/* ---- the game's imports ---- */
typedef DWORD(WINAPI *TimeGetTimeFn)(void);
typedef void(WINAPI *OutputDebugStringAFn)(LPCSTR);
DWORD WINAPI timeGetTime(void) { return (*(TimeGetTimeFn *)SAGE_IAT_timeGetTime)(); }
void WINAPI OutputDebugStringA(LPCSTR s) { (*(OutputDebugStringAFn *)SAGE_IAT_OutputDebugStringA)(s); }
float powf(float x, float y) { return sage_x87_powf(x, y); }

/* ---- log.h: one line at a time to OutputDebugStringA ---- */
static char g_line[256]; static u32 g_len;
static void put(const char *s) { while (*s && g_len < sizeof g_line - 2) g_line[g_len++] = *s++; }
static void flush(void) { g_line[g_len++] = '\n'; g_line[g_len] = 0; OutputDebugStringA(g_line); g_len = 0; }
BOOL log_open(const wchar_t *path, BOOL enabled) { (void)path; (void)enabled; return TRUE; }
void log_close(void) {}
void log_text(const char *text) { if (!g_len) put("sage_fps: "); put(text); }
void log_line(const char *text) { log_text(text); flush(); }
void log_u32(const char *label, u32 value) {
    char b[12]; int i = 11; b[i] = 0;
    do { b[--i] = (char)('0' + value % 10u); value /= 10u; } while (value);
    log_text(label); log_line(b + i);
}
void log_hex32(const char *label, u32 value) {
    char b[11] = "0x"; for (int i = 0; i < 8; i++) b[2 + i] = "0123456789abcdef"[(value >> (28 - 4 * i)) & 15]; b[10] = 0;
    log_text(label); log_line(b);
}

/* ---- memory_patch.h, baked ---- */
static BOOL in_code(const void *p) { u32 a = (u32)p; return a >= SAGE_CODE_START && a < SAGE_CODE_END; }
BOOL write_protected(void *destination, const void *source, size_t size) { memcpy(destination, source, size); return TRUE; }
void encode_u32(u8 *destination, u32 value) { memcpy(destination, &value, 4); }
void encode_rel32(u8 *operand, const u8 *next_instruction, const void *target) {
    encode_u32(operand, (u32)((const u8 *)target - next_instruction));
}
void patch_transaction_init(PatchTransaction *t) { t->count = 0; }
BOOL patch_transaction_write(PatchTransaction *t, void *destination, const void *replacement, size_t size) {
    if (memcmp(destination, replacement, size) == 0) return TRUE;          /* baked, or already written */
    if (in_code(destination)) {                                            /* the bake missed a code site: refuse */
        log_hex32("ERROR: code site not baked, RVA=", (u32)destination - SAGE_IMAGE_BASE);
        return FALSE;
    }
    if (t->count >= PATCH_TRANSACTION_CAPACITY || size > PATCH_MAX_BYTES) return FALSE;
    PatchRecord *r = &t->records[t->count++];
    r->destination = destination; r->size = size; memcpy(r->original, destination, size);
    memcpy(destination, replacement, size);
    return TRUE;
}
void patch_transaction_rollback(PatchTransaction *t) {
    while (t->count) { PatchRecord *r = &t->records[--t->count]; memcpy(r->destination, r->original, r->size); }
}

/* Never runs (called from sage_discovery_anchor): a direct CALL to each original function a hook calls through a
   pointer. The bake replaced their only direct call with one to the hook, and DAISY's converter finds code by its
   direct calls; without this the game stopped at "indirect branch to ..., which has no rewritten code". The CALLs are
   empty slots here; sage_fps.build_hooks fills in their targets (ORIGINAL_TARGETS) once the code's address is known. */
__attribute__((naked, noinline)) void sage_original_anchor(void) {
    __asm__ volatile(".rept " SAGE_STR(SAGE_ORIGINAL_TARGET_COUNT) "\n\t.byte 0xE8, 0, 0, 0, 0\n\t.endr\n\tret");
}
