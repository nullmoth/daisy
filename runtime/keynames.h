/* The name of a keyboard key as DirectInput gives it to a game (GetObjectInfo, DIPROP_KEYNAME): C&C 3 shows it in its
   tooltips ("Repair (R)"). Letters and punctuation come from the Mac's current keyboard layout, so the name is what is
   printed on the key; other keys have Windows' names. Single-byte (Windows-1252) text. */
#pragma once
#include <stddef.h>
#include <stdint.h>
int pe2_dik_name(uint8_t dik, char *out, size_t n);                                   /* 0: no such key */
/* GetKeyNameText: the key in a key message's lParam (bits 16-23 scan code, bit 24 extended); mac_layout 0 = US names.
   Returns the length, 0 for no such key. */
int pe2_keyname_lparam(uint32_t lparam, char *out, size_t n, int mac_layout);
/* US keyboard, as Windows reports it for layout 0409: VkKeyScan (character -> VK | shift << 8, -1 none) and the
   character a VK types (ToAscii / ToUnicode; 0 none) */
int pe2_vkscan(uint32_t ch);
/* DirectInput, for 32- and 64-bit programs. pe2_di_objinfo fills the DIDEVICEOBJECTINSTANCE at o for keyboard key dik:
   8-bit name (A: dwSize 292 or 316) or 16-bit name (W: dwSize 552 or 576). pe2_di_keyname fills a DIPROPSTRING
   (always 16-bit). Both return an HRESULT: 0, E_INVALIDARG or DIERR_OBJECTNOTFOUND. */
uint32_t pe2_di_objinfo(uint8_t *o, uint8_t dik, int mac_layout);
uint32_t pe2_di_keyname(uint8_t *propstring, uint8_t dik, int mac_layout);
uint16_t pe2_vkchar(uint32_t vk, int shift);
#ifdef __OBJC__
#import <Carbon/Carbon.h>
int pe2_dik_name_layout(uint8_t dik, char *out, size_t n, const UCKeyboardLayout *layout);   /* layout NULL: US */
#endif
