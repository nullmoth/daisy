/* Key names for DirectInput (see keynames.h). MRC, no ARC. */
#import "keynames.h"
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <string.h>
#include <wctype.h>
#include "keymap.h"

static const char *const NAMES[256] = {
    [0x01] = "Esc", [0x02] = "1", [0x03] = "2", [0x04] = "3", [0x05] = "4", [0x06] = "5", [0x07] = "6", [0x08] = "7",
    [0x09] = "8", [0x0A] = "9", [0x0B] = "0", [0x0C] = "-", [0x0D] = "=", [0x0E] = "Backspace", [0x0F] = "Tab",
    [0x10] = "Q", [0x11] = "W", [0x12] = "E", [0x13] = "R", [0x14] = "T", [0x15] = "Y", [0x16] = "U", [0x17] = "I",
    [0x18] = "O", [0x19] = "P", [0x1A] = "[", [0x1B] = "]", [0x1C] = "Enter", [0x1D] = "Ctrl", [0x1E] = "A",
    [0x1F] = "S", [0x20] = "D", [0x21] = "F", [0x22] = "G", [0x23] = "H", [0x24] = "J", [0x25] = "K", [0x26] = "L",
    [0x27] = ";", [0x28] = "'", [0x29] = "`", [0x2A] = "Shift", [0x2B] = "\\", [0x2C] = "Z", [0x2D] = "X",
    [0x2E] = "C", [0x2F] = "V", [0x30] = "B", [0x31] = "N", [0x32] = "M", [0x33] = ",", [0x34] = ".", [0x35] = "/",
    [0x36] = "Right Shift", [0x37] = "Num *", [0x38] = "Alt", [0x39] = "Space", [0x3A] = "Caps Lock",
    [0x3B] = "F1", [0x3C] = "F2", [0x3D] = "F3", [0x3E] = "F4", [0x3F] = "F5", [0x40] = "F6", [0x41] = "F7",
    [0x42] = "F8", [0x43] = "F9", [0x44] = "F10", [0x45] = "Num Lock", [0x46] = "Scroll Lock", [0x47] = "Num 7",
    [0x48] = "Num 8", [0x49] = "Num 9", [0x4A] = "Num -", [0x4B] = "Num 4", [0x4C] = "Num 5", [0x4D] = "Num 6",
    [0x4E] = "Num +", [0x4F] = "Num 1", [0x50] = "Num 2", [0x51] = "Num 3", [0x52] = "Num 0", [0x53] = "Num Del",
    [0x56] = "\\", [0x57] = "F11", [0x58] = "F12", [0x64] = "F13", [0x65] = "F14", [0x66] = "F15",
    [0x9C] = "Num Enter", [0x9D] = "Right Ctrl", [0xB5] = "Num /", [0xB7] = "Prnt Scrn", [0xB8] = "Right Alt",
    [0xC5] = "Pause", [0xC7] = "Home", [0xC8] = "Up", [0xC9] = "Page Up", [0xCB] = "Left", [0xCD] = "Right",
    [0xCF] = "End", [0xD0] = "Down", [0xD1] = "Page Down", [0xD2] = "Insert", [0xD3] = "Delete",
    [0xDB] = "Left Windows", [0xDC] = "Right Windows", [0xDD] = "Application",
};

/* letters, digits and punctuation: the keys whose name depends on the keyboard layout */
static int printable(uint8_t dik) {
    return (dik >= 0x02 && dik <= 0x0D) || (dik >= 0x10 && dik <= 0x1B) || (dik >= 0x1E && dik <= 0x29) ||
           (dik >= 0x2B && dik <= 0x35) || dik == 0x56;
}

int pe2_dik_name_layout(uint8_t dik, char *out, size_t n, const UCKeyboardLayout *layout) {
    if (!n || !NAMES[dik]) return 0;
    if (layout && printable(dik)) {
        for (size_t i = 0; i < sizeof pe2_keymap / sizeof *pe2_keymap; i++) {
            if (pe2_keymap[i].scan != dik) continue;
            UniChar c[4]; UniCharCount len = 0; UInt32 dead = 0;
            if (UCKeyTranslate(layout, pe2_keymap[i].mac, kUCKeyActionDisplay, 0, LMGetKbdType(),
                               kUCKeyTranslateNoDeadKeysBit, &dead, 4, &len, c) == noErr && len == 1) {
                wint_t u = towupper(c[0]);
                if (u > 0x20 && u <= 0xFF && u != 0x7F) { snprintf(out, n, "%c", (char)u); return 1; }   /* Latin-1 = the game's code page here */
            }
            break;
        }
    }
    snprintf(out, n, "%s", NAMES[dik]);
    return 1;
}

/* the current layout, read once on the main thread (the input-source calls belong there); US if it cannot be read */
static CFDataRef g_layout; static int g_layout_done;
static void read_layout(void) {
    TISInputSourceRef s = TISCopyCurrentKeyboardLayoutInputSource();
    if (s) { CFDataRef d = TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData); if (d) g_layout = CFRetain(d); CFRelease(s); }
    g_layout_done = 1;
}
int pe2_dik_name(uint8_t dik, char *out, size_t n) {
    if (!g_layout_done) {
        if ([NSThread isMainThread]) read_layout();
        else {   /* never block on a busy main thread: after 200 ms the US names are used */
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_main_queue(), ^{ if (!g_layout_done) read_layout(); dispatch_semaphore_signal(sem); });
            if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC))) g_layout_done = 1;
        }
    }
    return pe2_dik_name_layout(dik, out, n, g_layout ? (const UCKeyboardLayout *)CFDataGetBytePtr(g_layout) : NULL);
}

int pe2_keyname_lparam(uint32_t lparam, char *out, size_t n, int mac_layout) {
    uint8_t dik = (uint8_t)(((lparam >> 16) & 0x7f) | (lparam & (1u << 24) ? 0x80 : 0));
    int ok = mac_layout ? pe2_dik_name(dik, out, n) : pe2_dik_name_layout(dik, out, n, NULL);
    if (!ok) { if (n) out[0] = 0; return 0; }
    return (int)strlen(out);
}

/* US characters of the VKs that type one: {vk, unshifted, shifted} (letters and digits are handled in code) */
static const struct { uint8_t vk; char lo, hi; } US[] = {
    {0x20, ' ', ' '}, {0x09, '\t', '\t'}, {0x0D, '\r', '\r'}, {0x08, '\b', '\b'}, {0x1B, 0x1B, 0x1B},
    {0xBA, ';', ':'}, {0xBB, '=', '+'}, {0xBC, ',', '<'}, {0xBD, '-', '_'}, {0xBE, '.', '>'}, {0xBF, '/', '?'},
    {0xC0, '`', '~'}, {0xDB, '[', '{'}, {0xDC, '\\', '|'}, {0xDD, ']', '}'}, {0xDE, '\'', '"'},
    {0x6A, '*', '*'}, {0x6B, '+', '+'}, {0x6D, '-', '-'}, {0x6E, '.', '.'}, {0x6F, '/', '/'},
};
static const char SHIFTED_DIGIT[] = ")!@#$%^&*(";
uint16_t pe2_vkchar(uint32_t vk, int shift) {
    if (vk >= 'A' && vk <= 'Z') return (uint16_t)(shift ? vk : vk + 32);
    if (vk >= '0' && vk <= '9') return (uint16_t)(shift ? SHIFTED_DIGIT[vk - '0'] : vk);
    if (vk >= 0x60 && vk <= 0x69) return (uint16_t)('0' + vk - 0x60);                   /* numeric keypad */
    for (size_t i = 0; i < sizeof US / sizeof *US; i++) if (US[i].vk == vk) return (uint8_t)(shift ? US[i].hi : US[i].lo);
    return 0;
}
int pe2_vkscan(uint32_t ch) {
    if (ch >= 'a' && ch <= 'z') return (int)(ch - 32);
    if (ch >= 'A' && ch <= 'Z') return (int)ch | 0x100;
    if (ch >= '0' && ch <= '9') return (int)ch;
    for (int d = 0; d < 10; d++) if ((uint32_t)SHIFTED_DIGIT[d] == ch) return ('0' + d) | 0x100;
    for (size_t i = 0; i < sizeof US / sizeof *US; i++) {
        if (US[i].vk >= 0x6A && US[i].vk <= 0x6F) continue;                             /* keypad: the main keys win */
        if ((uint8_t)US[i].lo == ch) return US[i].vk;
        if ((uint8_t)US[i].hi == ch) return US[i].vk | 0x100;
    }
    return -1;
}

static int name_of(uint8_t dik, char *out, size_t n, int mac_layout) {
    return mac_layout ? pe2_dik_name(dik, out, n) : pe2_dik_name_layout(dik, out, n, NULL);
}
static void put_wide(uint8_t *at, const char *s, size_t max) {   /* Windows-1252 single bytes -> UTF-16 (Latin-1 range) */
    size_t i = 0; for (; s[i] && i + 1 < max; i++) { uint16_t c = (uint8_t)s[i]; memcpy(at + 2 * i, &c, 2); }
    uint16_t z = 0; memcpy(at + 2 * i, &z, 2);
}
uint32_t pe2_di_objinfo(uint8_t *o, uint8_t dik, int mac_layout) {
    char name[64]; uint32_t size;
    if (!o) return 0x80070057;
    memcpy(&size, o, 4);
    int wide = size >= 32 + 520;
    if (size < 32 + 260) return 0x80070057;                                       /* E_INVALIDARG */
    if (!name_of(dik, name, sizeof name, mac_layout)) return 0x80070002;          /* DIERR_OBJECTNOTFOUND */
    static const uint8_t guid_key[16] = {0x20, 0x82, 0x72, 0x55, 0x3C, 0xD3, 0xCF, 0x11, 0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0, 0};
    memset(o + 4, 0, size - 4);
    memcpy(o + 4, guid_key, 16);
    uint32_t ofs = dik, type = 0x04u | (uint32_t)dik << 8;                       /* DIDFT_PSHBUTTON, instance = scan code */
    memcpy(o + 20, &ofs, 4); memcpy(o + 24, &type, 4);
    if (wide) put_wide(o + 32, name, 260); else snprintf((char *)o + 32, 260, "%s", name);
    return 0;
}
uint32_t pe2_di_keyname(uint8_t *p, uint8_t dik, int mac_layout) {
    char name[64];
    if (!p) return 0x80070057;
    if (!name_of(dik, name, sizeof name, mac_layout)) return 0x80070002;
    put_wide(p + 16, name, 260);
    return 0;
}
