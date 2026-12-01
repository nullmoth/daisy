/* Key names DirectInput gives a game (runtime/keynames.m): bash tests/keys/run.sh */
#import <Carbon/Carbon.h>
#include <stdio.h>
#include <string.h>
#include "../../runtime/keynames.h"

static int fails;
static void eq(const char *what, const char *got, const char *want) {
    int ok = !strcmp(got, want); printf("%s %s: \"%s\"%s%s%s\n", ok ? "PASS" : "FAIL", what, got, ok ? "" : " (want \"", ok ? "" : want, ok ? "" : "\")");
    if (!ok) fails++;
}
static const UCKeyboardLayout *layout(NSString *ident) {
    NSArray *l = (__bridge_transfer NSArray *)TISCreateInputSourceList((__bridge CFDictionaryRef)@{(__bridge id)kTISPropertyInputSourceID: ident}, true);
    if (!l.count) return NULL;
    CFDataRef d = TISGetInputSourceProperty((__bridge TISInputSourceRef)l[0], kTISPropertyUnicodeKeyLayoutData);
    return d ? (const UCKeyboardLayout *)CFDataGetBytePtr(d) : NULL;
}
static const char *nm(uint8_t dik, const UCKeyboardLayout *lay) { static char b[64]; if (!pe2_dik_name_layout(dik, b, sizeof b, lay)) strcpy(b, "<none>"); return b; }

int main(void) {
    @autoreleasepool {
        /* no layout: Windows' US names */
        eq("Z (0x2C)", nm(0x2C, NULL), "Z"); eq("F1", nm(0x3B, NULL), "F1"); eq("Esc", nm(0x01, NULL), "Esc");
        eq("Space", nm(0x39, NULL), "Space"); eq("Up", nm(0xC8, NULL), "Up"); eq("1", nm(0x02, NULL), "1");
        eq("Num 7", nm(0x47, NULL), "Num 7"); eq("F12", nm(0x58, NULL), "F12"); eq("Delete", nm(0xD3, NULL), "Delete");
        eq("unknown 0x00", nm(0x00, NULL), "<none>");
        /* the Mac's layout names what is printed on the key */
        const UCKeyboardLayout *us = layout(@"com.apple.keylayout.US"), *fr = layout(@"com.apple.keylayout.French");
        eq("US layout: Z", nm(0x2C, us), "Z"); eq("US layout: F1 stays", nm(0x3B, us), "F1");
        eq("French layout: Windows Q position is A", nm(0x10, fr), "A");
        eq("French layout: Windows W position is Z", nm(0x11, fr), "Z");
        /* GetKeyNameText: lParam bits 16-23 scan code, bit 24 extended */
        char b[64];
        pe2_keyname_lparam(0x2C << 16, b, sizeof b, 0); eq("lParam Z", b, "Z");
        pe2_keyname_lparam(0x1D << 16 | 1 << 24, b, sizeof b, 0); eq("lParam extended Ctrl", b, "Right Ctrl");
        pe2_keyname_lparam(0x48 << 16 | 1 << 24, b, sizeof b, 0); eq("lParam extended 0x48 = Up", b, "Up");
        /* VkKeyScan: character -> VK in the low byte, shift in bit 8 */
        int ok = pe2_vkscan('a') == 'A' && pe2_vkscan('A') == ('A' | 0x100) && pe2_vkscan('7') == '7' && pe2_vkscan('&') == ('7' | 0x100) &&
                 pe2_vkscan(' ') == 0x20 && pe2_vkscan(';') == 0xBA && pe2_vkscan(':') == (0xBA | 0x100) && pe2_vkscan('?') == (0xBF | 0x100) &&
                 pe2_vkscan(0x1234) == -1;
        printf("%s VkKeyScan\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
        /* ToAscii/ToUnicode: VK + shift -> character */
        ok = pe2_vkchar('A', 0) == 'a' && pe2_vkchar('A', 1) == 'A' && pe2_vkchar('1', 1) == '!' && pe2_vkchar(0xBF, 0) == '/' &&
             pe2_vkchar(0xBF, 1) == '?' && pe2_vkchar(0x20, 0) == ' ' && pe2_vkchar(0x70, 0) == 0;
        printf("%s ToAscii characters\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
        /* DIDEVICEOBJECTINSTANCE: 8-bit (A: 292 or 316 bytes) or wide (W: 552 or 576 bytes) name, chosen by dwSize;
           C&C 3's build grid reads the wide one ("F1" written as bytes showed as a Hangul letter) */
        uint8_t o[600]; uint32_t sz;
        sz = 316; memset(o, 0xEE, sizeof o); memcpy(o, &sz, 4); ok = pe2_di_objinfo(o, 0x3B, 0) == 0 && !strcmp((char *)o + 32, "F1") && o[24] == 0x04 && o[25] == 0x3B && o[20] == 0x3B && o[316] == 0xEE;
        printf("%s object info A\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
        sz = 576; memset(o, 0xEE, sizeof o); memcpy(o, &sz, 4); uint16_t *w = (uint16_t *)(o + 32);
        ok = pe2_di_objinfo(o, 0x3B, 0) == 0 && w[0] == 'F' && w[1] == '1' && w[2] == 0 && o[576] == 0xEE;
        printf("%s object info W\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
        sz = 552; memset(o, 0xEE, sizeof o); memcpy(o, &sz, 4); ok = pe2_di_objinfo(o, 0x44, 0) == 0 && w[0] == 'F' && w[1] == '1' && w[2] == '0' && w[3] == 0;
        printf("%s object info W (DirectX 3 size)\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
        sz = 100; memcpy(o, &sz, 4); ok = pe2_di_objinfo(o, 0x3B, 0) != 0;
        printf("%s object info too small is refused\n", ok ? "PASS" : "FAIL"); if (!ok) fails++;
    }
    printf(fails ? "FAIL\n" : "PASS\n");
    return fails != 0;
}
