/* gdi32, dinput8, dsound, winmm, ole32/oleaut32, crypt32, psapi, avifil32 and advapi32 token calls for the client. */
#include "pe2.h"
#include "input.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <AudioToolbox/AudioToolbox.h>
#include <CoreGraphics/CoreGraphics.h>

#ifndef PE2_GUI32   /* a program with a window interface gets the full gdi32 of the window layer (gui32_font.m) */
/* ---------------- gdi32 (fonts/DIBs are rasterized by D3DX through these; minimal for now) ---------------- */
static uint32_t g_gdi = 0x00060000;
NATIVE(gdi32, GetDeviceCaps, 2) {
    CGRect b = CGDisplayBounds(CGMainDisplayID());
    switch (a[1]) { case 8: return b.size.width; case 10: return b.size.height; case 12: return 32; case 14: return 1;
                    case 88: case 90: return 96; case 116: return 60; case 24: return 0xffffffff; default: return 0; }
}
NATIVE(gdi32, CreateCompatibleDC, 1) { return ++g_gdi; }
/* stock pens, brushes and fonts: games ask for BLACK_BRUSH for a window class; a fixed handle per kind is enough */
NATIVE(gdi32, GetStockObject, 1) { return a[0] <= 19 ? 0x80000100u + a[0] : 0; }
NATIVE(gdi32, CreateCompatibleBitmap, 3) { return ++g_gdi; }
NATIVE(gdi32, CreateDIBSection, 6) {
    uint32_t *bi = P(a[1]); int32_t w = bi[1], h = bi[2]; uint32_t bpp = ((uint16_t *)bi)[7];
    if (h < 0) h = -h;
    uint32_t sz = ((w * bpp / 8 + 3) & ~3u) * h;
    void *bits = lo_alloc(sz ? sz : 4, 1);
    if (a[3]) *(uint32_t *)P(a[3]) = A32(bits);
    return ++g_gdi;
}
NATIVE(gdi32, CreateFontIndirectA, 1) { return ++g_gdi; }
NATIVE(gdi32, CreateFontIndirectW, 1) { return ++g_gdi; }
NATIVE(gdi32, CreateSolidBrush, 1) { return ++g_gdi; }
NATIVE(gdi32, DeleteDC, 1) { return 1; }
NATIVE(gdi32, DeleteObject, 1) { return 1; }
NATIVE(gdi32, SelectObject, 2) { return 0x00060000; }
NATIVE(gdi32, GetCurrentObject, 2) { return 0x00060000; }
NATIVE(gdi32, SetBkColor, 2) { return 0; }
NATIVE(gdi32, SetBkMode, 2) { return 1; }
NATIVE(gdi32, SetTextColor, 2) { return 0; }
NATIVE(gdi32, SetTextAlign, 2) { return 0; }
NATIVE(gdi32, SetMapMode, 2) { return 1; }
NATIVE(gdi32, SetStretchBltMode, 2) { return 1; }
NATIVE(gdi32, MoveToEx, 4) { return 1; }
NATIVE(gdi32, ExtTextOutA, 8) { return 1; }
NATIVE(gdi32, ExtTextOutW, 8) { return 1; }
NATIVE(gdi32, StretchBlt, 11) { return 1; }
NATIVE(gdi32, SetPixel, 4) { return 0; }
NATIVE(gdi32, GetPixel, 3) { return 0; }
NATIVE(gdi32, SetBitmapBits, 3) { return a[1]; }
NATIVE(gdi32, GetDIBits, 7) { return 0; }
NATIVE(gdi32, GetObjectA, 3) { if (a[2]) memset(P(a[2]), 0, a[1]); return a[1]; }
NATIVE(gdi32, GetObjectW, 3) { if (a[2]) memset(P(a[2]), 0, a[1]); return a[1]; }
static void tm_fill(uint32_t *t) { memset(t, 0, 56); t[0] = 16; t[1] = 13; t[2] = 3; t[5] = 8; t[6] = 16; t[7] = 400; }
NATIVE(gdi32, GetTextMetricsA, 2) { tm_fill(P(a[1])); return 1; }
NATIVE(gdi32, GetTextMetricsW, 2) { tm_fill(P(a[1])); return 1; }
NATIVE(gdi32, GetOutlineTextMetricsA, 3) { return 0; }
NATIVE(gdi32, GetGlyphOutlineA, 7) { return 0xffffffff; }
NATIVE(gdi32, GetGlyphOutlineW, 7) { return 0xffffffff; }
NATIVE(gdi32, GetCharacterPlacementA, 6) { return 0; }
NATIVE(gdi32, GetCharacterPlacementW, 6) { return 0; }
NATIVE(gdi32, GetFontLanguageInfo, 1) { return 0; }

#endif
/* ---------------- dinput8 ---------------- */
static const char *DI_M[] = {"QueryInterface", "AddRef", "Release", "CreateDevice", "EnumDevices", "GetDeviceStatus", "RunControlPanel",
                             "Initialize", "FindDevice", "EnumDevicesBySemantics", "ConfigureDevices"};
static const char *DID_M[] = {"QueryInterface", "AddRef", "Release", "GetCapabilities", "EnumObjects", "GetProperty", "SetProperty",
    "Acquire", "Unacquire", "GetDeviceState", "GetDeviceData", "SetDataFormat", "SetEventNotification", "SetCooperativeLevel",
    "GetObjectInfo", "GetDeviceInfo", "RunControlPanel", "Initialize", "CreateEffect", "EnumEffects", "GetEffectInfo",
    "GetForceFeedbackState", "SendForceFeedbackCommand", "EnumCreatedEffectObjects", "Escape", "Poll", "SendDeviceData",
    "EnumEffectsInFile", "WriteEffectToFile", "BuildActionMap", "SetActionMap", "GetImageInfo"};
typedef struct { uint32_t vtbl, ref, kind, exclusive, acquired; int32_t lx, ly, lz; uint8_t lastbtn[8]; uint32_t seq; } didev;
static uint32_t g_di_vt, g_did_vt;
NATIVE(dinput8, DirectInput8Create, 5) {
    if (!g_di_vt) g_di_vt = com_vtable("IDirectInput8A", DI_M, 11);
    *(uint32_t *)P(a[3]) = A32(com_new(g_di_vt, 16));
    return 0;
}
/* DirectInput 7 (Cave Story asks it for joysticks): IDirectInputA's eight methods are IDirectInput8A's first eight */
NATIVE(dinput, DirectInputCreateA, 4) {
    if (!g_di_vt) g_di_vt = com_vtable("IDirectInput8A", DI_M, 11);
    *(uint32_t *)P(a[2]) = A32(com_new(g_di_vt, 16));
    return 0;
}
COM(IDirectInput8A, QueryInterface, 3) { return 0x80004002; }
COM(IDirectInput8A, AddRef, 1) { return ++((uint32_t *)P(a[0]))[1]; }
COM(IDirectInput8A, Release, 1) { return --((uint32_t *)P(a[0]))[1]; }
COM(IDirectInput8A, CreateDevice, 4) {
    if (!g_did_vt) g_did_vt = com_vtable("IDirectInputDevice8A", DID_M, 32);
    uint32_t *g = P(a[1]);
    didev *d = com_new(g_did_vt, sizeof(didev));
    d->kind = g[0] == 0x6F1D2B61 ? 1 : g[0] == 0x6F1D2B60 ? 2 : 0;    /* GUID_SysKeyboard / GUID_SysMouse */
    if (!d->kind) { fprintf(stderr, "pe2: dinput CreateDevice unknown guid %08x\n", g[0]); return 0x80040154; }
    *(uint32_t *)P(a[2]) = A32(d);
    return 0;
}
COM(IDirectInput8A, EnumDevices, 5) { return 0; }
COM(IDirectInput8A, GetDeviceStatus, 2) { return 0; }
COM(IDirectInput8A, RunControlPanel, 3) { return 0; }
COM(IDirectInput8A, Initialize, 3) { return 0; }
COM(IDirectInput8A, FindDevice, 4) { return 0x80040154; }                     /* DIERR_DEVICENOTREG */
COM(IDirectInput8A, EnumDevicesBySemantics, 6) { return 0; }                  /* no devices */
COM(IDirectInput8A, ConfigureDevices, 5) { return 0x80004001; }
COM(IDirectInputDevice8A, QueryInterface, 3) { return 0x80004002; }
COM(IDirectInputDevice8A, AddRef, 1) { return ++((uint32_t *)P(a[0]))[1]; }
COM(IDirectInputDevice8A, Release, 1) { didev *d = P(a[0]); uint32_t r = --d->ref;
    if (!r && d->acquired) { d->acquired = 0; if (d->kind == 2) pe2_set_mouse_capture(0); }   /* only the last reference lets go of the mouse */
    return r; }
COM(IDirectInputDevice8A, GetCapabilities, 2) {
    uint32_t *c = P(a[1]); didev *d = P(a[0]); uint32_t sz = c[0]; memset(c + 1, 0, sz - 4);
    c[1] = 5; c[2] = d->kind == 1 ? 0x13 : 0x12; c[3] = d->kind == 2 ? 3 : 0; c[4] = d->kind == 1 ? 128 : 8; return 0;
}
COM(IDirectInputDevice8A, EnumObjects, 4) {
    didev *d = P(a[0]);
    if (!a[1]) return 0;
    typedef struct { uint32_t ofs; uint32_t type; const char *name; } di_obj_t;
    static const di_obj_t mouse_objs[] = {
        { 0,  0x0001, "X-Axis" },
        { 4,  0x0101, "Y-Axis" },
        { 8,  0x0201, "Z-Axis" },
        { 12, 0x0004, "Button 0" },
        { 13, 0x0104, "Button 1" },
        { 14, 0x0204, "Button 2" },
        { 15, 0x0304, "Button 3" },
    };
    static const di_obj_t kbd_objs[] = {
        {0x01, 0x0004|(0x01u<<8), "Escape"},      {0x02, 0x0004|(0x02u<<8), "1"},
        {0x03, 0x0004|(0x03u<<8), "2"},           {0x04, 0x0004|(0x04u<<8), "3"},
        {0x05, 0x0004|(0x05u<<8), "4"},           {0x06, 0x0004|(0x06u<<8), "5"},
        {0x07, 0x0004|(0x07u<<8), "6"},           {0x08, 0x0004|(0x08u<<8), "7"},
        {0x09, 0x0004|(0x09u<<8), "8"},           {0x0a, 0x0004|(0x0au<<8), "9"},
        {0x0b, 0x0004|(0x0bu<<8), "0"},           {0x0c, 0x0004|(0x0cu<<8), "-"},
        {0x0d, 0x0004|(0x0du<<8), "="},           {0x0e, 0x0004|(0x0eu<<8), "Backspace"},
        {0x0f, 0x0004|(0x0fu<<8), "Tab"},         {0x10, 0x0004|(0x10u<<8), "Q"},
        {0x11, 0x0004|(0x11u<<8), "W"},           {0x12, 0x0004|(0x12u<<8), "E"},
        {0x13, 0x0004|(0x13u<<8), "R"},           {0x14, 0x0004|(0x14u<<8), "T"},
        {0x15, 0x0004|(0x15u<<8), "Y"},           {0x16, 0x0004|(0x16u<<8), "U"},
        {0x17, 0x0004|(0x17u<<8), "I"},           {0x18, 0x0004|(0x18u<<8), "O"},
        {0x19, 0x0004|(0x19u<<8), "P"},           {0x1a, 0x0004|(0x1au<<8), "["},
        {0x1b, 0x0004|(0x1bu<<8), "]"},           {0x1c, 0x0004|(0x1cu<<8), "Enter"},
        {0x1d, 0x0004|(0x1du<<8), "Left Ctrl"},   {0x1e, 0x0004|(0x1eu<<8), "A"},
        {0x1f, 0x0004|(0x1fu<<8), "S"},           {0x20, 0x0004|(0x20u<<8), "D"},
        {0x21, 0x0004|(0x21u<<8), "F"},           {0x22, 0x0004|(0x22u<<8), "G"},
        {0x23, 0x0004|(0x23u<<8), "H"},           {0x24, 0x0004|(0x24u<<8), "J"},
        {0x25, 0x0004|(0x25u<<8), "K"},           {0x26, 0x0004|(0x26u<<8), "L"},
        {0x27, 0x0004|(0x27u<<8), ";"},           {0x28, 0x0004|(0x28u<<8), "'"},
        {0x29, 0x0004|(0x29u<<8), "`"},           {0x2a, 0x0004|(0x2au<<8), "Left Shift"},
        {0x2b, 0x0004|(0x2bu<<8), "\\"},          {0x2c, 0x0004|(0x2cu<<8), "Z"},
        {0x2d, 0x0004|(0x2du<<8), "X"},           {0x2e, 0x0004|(0x2eu<<8), "C"},
        {0x2f, 0x0004|(0x2fu<<8), "V"},           {0x30, 0x0004|(0x30u<<8), "B"},
        {0x31, 0x0004|(0x31u<<8), "N"},           {0x32, 0x0004|(0x32u<<8), "M"},
        {0x33, 0x0004|(0x33u<<8), ","},           {0x34, 0x0004|(0x34u<<8), "."},
        {0x35, 0x0004|(0x35u<<8), "/"},           {0x36, 0x0004|(0x36u<<8), "Right Shift"},
        {0x37, 0x0004|(0x37u<<8), "Numpad *"},    {0x38, 0x0004|(0x38u<<8), "Left Alt"},
        {0x39, 0x0004|(0x39u<<8), "Space"},       {0x3a, 0x0004|(0x3au<<8), "CapsLock"},
        {0x3b, 0x0004|(0x3bu<<8), "F1"},          {0x3c, 0x0004|(0x3cu<<8), "F2"},
        {0x3d, 0x0004|(0x3du<<8), "F3"},          {0x3e, 0x0004|(0x3eu<<8), "F4"},
        {0x3f, 0x0004|(0x3fu<<8), "F5"},          {0x40, 0x0004|(0x40u<<8), "F6"},
        {0x41, 0x0004|(0x41u<<8), "F7"},          {0x42, 0x0004|(0x42u<<8), "F8"},
        {0x43, 0x0004|(0x43u<<8), "F9"},          {0x44, 0x0004|(0x44u<<8), "F10"},
        {0x45, 0x0004|(0x45u<<8), "NumLock"},     {0x46, 0x0004|(0x46u<<8), "ScrollLock"},
        {0x47, 0x0004|(0x47u<<8), "Numpad 7"},    {0x48, 0x0004|(0x48u<<8), "Numpad 8"},
        {0x49, 0x0004|(0x49u<<8), "Numpad 9"},    {0x4a, 0x0004|(0x4au<<8), "Numpad -"},
        {0x4b, 0x0004|(0x4bu<<8), "Numpad 4"},    {0x4c, 0x0004|(0x4cu<<8), "Numpad 5"},
        {0x4d, 0x0004|(0x4du<<8), "Numpad 6"},    {0x4e, 0x0004|(0x4eu<<8), "Numpad +"},
        {0x4f, 0x0004|(0x4fu<<8), "Numpad 1"},    {0x50, 0x0004|(0x50u<<8), "Numpad 2"},
        {0x51, 0x0004|(0x51u<<8), "Numpad 3"},    {0x52, 0x0004|(0x52u<<8), "Numpad 0"},
        {0x53, 0x0004|(0x53u<<8), "Numpad ."},    {0x57, 0x0004|(0x57u<<8), "F11"},
        {0x58, 0x0004|(0x58u<<8), "F12"},         {0x9c, 0x0004|(0x9cu<<8), "Numpad Enter"},
        {0x9d, 0x0004|(0x9du<<8), "Right Ctrl"},  {0xb5, 0x0004|(0xb5u<<8), "Numpad /"},
        {0xb8, 0x0004|(0xb8u<<8), "Right Alt"},   {0xc7, 0x0004|(0xc7u<<8), "Home"},
        {0xc8, 0x0004|(0xc8u<<8), "Up Arrow"},    {0xc9, 0x0004|(0xc9u<<8), "PgUp"},
        {0xcb, 0x0004|(0xcbu<<8), "Left Arrow"},  {0xcd, 0x0004|(0xcdu<<8), "Right Arrow"},
        {0xcf, 0x0004|(0xcfu<<8), "End"},         {0xd0, 0x0004|(0xd0u<<8), "Down Arrow"},
        {0xd1, 0x0004|(0xd1u<<8), "PgDn"},        {0xd2, 0x0004|(0xd2u<<8), "Insert"},
        {0xd3, 0x0004|(0xd3u<<8), "Delete"},
    };
    const di_obj_t *objs = d->kind == 2 ? mouse_objs : d->kind == 1 ? kbd_objs : 0;
    size_t n = d->kind == 2 ? sizeof(mouse_objs) / sizeof(mouse_objs[0])
             : d->kind == 1 ? sizeof(kbd_objs) / sizeof(kbd_objs[0]) : 0;
    if (!objs) return 0;
    uint8_t *obj = lo_alloc(316, 1);
    if (!obj) return 0x8007000E;
    for (size_t i = 0; i < n; i++) {
        if (a[3] && !(objs[i].type & a[3])) continue;
        memset(obj, 0, 316);
        *(uint32_t *)(obj + 0x00) = 316;
        *(uint32_t *)(obj + 0x14) = objs[i].ofs;
        *(uint32_t *)(obj + 0x18) = objs[i].type;
        *(uint32_t *)(obj + 0x1c) = 0;
        snprintf((char *)(obj + 0x20), 260, "%s", objs[i].name);
        uint32_t args[2] = { A32(obj), a[2] };
        if (!(uint32_t)pe2_callback(a[1], args, 2)) break;
    }
    lo_free(obj);
    return 0;
}
COM(IDirectInputDevice8A, GetProperty, 3) { return 0; }
COM(IDirectInputDevice8A, SetProperty, 3) { return 0; }
COM(IDirectInputDevice8A, Acquire, 1) {
    didev *d = P(a[0]); if (d->acquired) return 1;   /* S_FALSE, no effect: pending motion must survive */
    d->acquired = 1;
    if (getenv("PE2_INPUTLOG")) fprintf(stderr, "pe2: DInput acquire kind %u exclusive %u\n", d->kind, d->exclusive);
    if (d->kind == 2) { if (d->exclusive && !getenv("PE2_NO_MOUSE_CAPTURE")) pe2_set_mouse_capture(1); pe2_mouse_dx = pe2_mouse_dy = pe2_mouse_dz = 0; }
    return 0;
}
COM(IDirectInputDevice8A, Unacquire, 1) { didev *d = P(a[0]); d->acquired = 0; if (d->kind == 2) pe2_set_mouse_capture(0); return 0; }
static uint32_t g_di_ev[4];   /* SetEventNotification handle per device kind (1=kbd, 2=mouse) */
extern uint64_t pe2_set_event_native(uint32_t h);
void pe2_dinput_signal(int kind) {
    if (kind >= 1 && kind < 4) {
        uint32_t ev = __atomic_load_n(&g_di_ev[kind], __ATOMIC_ACQUIRE);
        if (ev) pe2_set_event_native(ev);
    }
}
static void pump_if_main(void) { if (pthread_main_np()) pe2_pump_events(); }
COM(IDirectInputDevice8A, GetDeviceState, 3) {
    didev *d = P(a[0]); pump_if_main();
    if (!d->acquired) return 0x8007000C;           /* DIERR_NOTACQUIRED */
    if (d->kind == 1) { memcpy(P(a[2]), pe2_dik, a[1] < 256 ? a[1] : 256); return 0; }
    int32_t *m = P(a[2]); memset(m, 0, a[1]);
    m[0] = __atomic_exchange_n(&pe2_mouse_dx, 0, __ATOMIC_ACQ_REL);
    m[1] = __atomic_exchange_n(&pe2_mouse_dy, 0, __ATOMIC_ACQ_REL);
    m[2] = __atomic_exchange_n(&pe2_mouse_dz, 0, __ATOMIC_ACQ_REL);
    for (int b = 0; b < (a[1] >= 20 ? 8 : 4); b++) { ((uint8_t *)P(a[2]))[12 + b] = pe2_mouse_btn[b] | pe2_mouse_press[b]; pe2_mouse_press[b] = 0; }
    return 0;
}
COM(IDirectInputDevice8A, GetDeviceData, 5) {
    didev *d = P(a[0]); pump_if_main();
    uint32_t cap = *(uint32_t *)P(a[3]), n = 0, osz = a[1] ? a[1] : 20;
    uint8_t *out = a[2] ? P(a[2]) : 0;
    int peek = (a[4] & 1) != 0;
    if (!d->acquired) { *(uint32_t *)P(a[3]) = 0; return 0x8007000C; }
    #define EMIT(ofs, data) do { if (out && n < cap) { uint32_t *e = (uint32_t *)(out + n * osz); memset(e, 0, osz); e[0] = (ofs); e[1] = (data); e[2] = (uint32_t)(clock() / 1000); e[3] = d->seq++; } n++; } while (0)
    if (d->kind == 1) {
        uint8_t sc; int dn; uint32_t t, s;
        while ((out ? n < cap : 1) && pe2_dik_pop(&sc, &dn, &t, &s)) { if (out) EMIT(sc, dn ? 0x80 : 0); else n++; }
    } else {
        /* Only consume deltas that fit in cap (games like Heavy Gear 2 poll with cap=1 in a loop). */
        int32_t dx = __atomic_load_n(&pe2_mouse_dx, __ATOMIC_ACQUIRE);
        if (dx && (!out || n < cap)) {
            if (out && !peek) dx = __atomic_exchange_n(&pe2_mouse_dx, 0, __ATOMIC_ACQ_REL);
            EMIT(0, (uint32_t)dx);
        }
        int32_t dy = __atomic_load_n(&pe2_mouse_dy, __ATOMIC_ACQUIRE);
        if (dy && (!out || n < cap)) {
            if (out && !peek) dy = __atomic_exchange_n(&pe2_mouse_dy, 0, __ATOMIC_ACQ_REL);
            EMIT(4, (uint32_t)dy);
        }
        int32_t dz = __atomic_load_n(&pe2_mouse_dz, __ATOMIC_ACQUIRE);
        if (dz && (!out || n < cap)) {
            if (out && !peek) dz = __atomic_exchange_n(&pe2_mouse_dz, 0, __ATOMIC_ACQ_REL);
            EMIT(8, (uint32_t)dz);
        }
        for (int b = 0; b < 8 && out && n < cap; b++) if (pe2_mouse_press[b] && !pe2_mouse_btn[b] && !d->lastbtn[b]) {
            /* pressed and released since the last read: report the press now, the release on the next read */
            EMIT(12 + b, 0x80); if (!peek) { d->lastbtn[b] = 0x80; pe2_mouse_press[b] = 0; }
        } else if (pe2_mouse_btn[b] != d->lastbtn[b]) {
            uint8_t v = pe2_mouse_btn[b];
            EMIT(12 + b, v); if (!peek) { pe2_mouse_press[b] = 0; d->lastbtn[b] = v; }
        }
    }
    *(uint32_t *)P(a[3]) = n < cap ? n : cap;
    return 0;
}
COM(IDirectInputDevice8A, SetDataFormat, 2) { return 0; }
COM(IDirectInputDevice8A, SetEventNotification, 2) {
    didev *d = P(a[0]);
    if (d->kind < 4) __atomic_store_n(&g_di_ev[d->kind], a[1], __ATOMIC_RELEASE);
    return 0;
}
COM(IDirectInputDevice8A, SetCooperativeLevel, 3) { didev *d = P(a[0]); d->exclusive = a[2] & 1; return 0; }
COM(IDirectInputDevice8A, GetDeviceInfo, 2) { uint32_t *i = P(a[1]); uint32_t sz = i[0]; memset(i + 1, 0, sz - 4); return 0; }
COM(IDirectInputDevice8A, GetObjectInfo, 4) { return 0x80070057; }
COM(IDirectInputDevice8A, Poll, 1) { pump_if_main(); return 1; }   /* DI_NOEFFECT */
/* keyboard and mouse have no force feedback: no effects to list or make (TrackMania asks EnumEffects at start-up; a
   missing method used to end the program) */
COM(IDirectInputDevice8A, RunControlPanel, 3) { return 0; }
COM(IDirectInputDevice8A, Initialize, 4) { return 0; }
COM(IDirectInputDevice8A, CreateEffect, 5) { if (a[3]) *(uint32_t *)P(a[3]) = 0; return 0x80004001; }   /* DIERR_UNSUPPORTED */
COM(IDirectInputDevice8A, EnumEffects, 4) { return 0; }
COM(IDirectInputDevice8A, GetEffectInfo, 3) { return 0x80040154; }
COM(IDirectInputDevice8A, GetForceFeedbackState, 2) { return 0x80004001; }
COM(IDirectInputDevice8A, SendForceFeedbackCommand, 2) { return 0x80004001; }
COM(IDirectInputDevice8A, EnumCreatedEffectObjects, 4) { return 0; }
COM(IDirectInputDevice8A, Escape, 2) { return 0x80004001; }
COM(IDirectInputDevice8A, SendDeviceData, 5) { return 0x80004001; }
COM(IDirectInputDevice8A, EnumEffectsInFile, 5) { return 0x80004001; }
COM(IDirectInputDevice8A, WriteEffectToFile, 5) { return 0x80004001; }
COM(IDirectInputDevice8A, BuildActionMap, 4) { return 0x80004001; }
COM(IDirectInputDevice8A, SetActionMap, 4) { return 0x80004001; }
COM(IDirectInputDevice8A, GetImageInfo, 2) { return 0x80004001; }

/* ---------------- winmm (waveOut has no device; DirectSound is in dsound.c) ---------------- */
NATIVE(winmm, timeGetTime, 0) { struct timespec t; clock_gettime(CLOCK_UPTIME_RAW, &t); return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000); }
NATIVE(winmm, timeBeginPeriod, 1) { return 0; }
NATIVE(winmm, timeEndPeriod, 1) { return 0; }
NATIVE(winmm, waveOutOpen, 6) { return 6; }
NATIVE(winmm, waveOutClose, 1) { return 6; }
NATIVE(winmm, waveOutPrepareHeader, 3) { return 6; }
NATIVE(winmm, waveOutUnprepareHeader, 3) { return 6; }
NATIVE(winmm, waveOutWrite, 3) { return 6; }
NATIVE(winmm, waveOutReset, 1) { return 6; }
NATIVE(winmm, waveOutPause, 1) { return 6; }
NATIVE(winmm, waveOutRestart, 1) { return 6; }
NATIVE(winmm, waveOutSetVolume, 2) { return 6; }
NATIVE(winmm, waveOutGetNumDevs, 0) { return 0; }
NATIVE(winmm, waveOutGetDevCapsA, 3) { return 2; }                    /* MMSYSERR_BADDEVICEID: no waveOut devices (sound goes through DirectSound/XAudio2) */
NATIVE(winmm, waveOutGetDevCapsW, 3) { return 2; }
NATIVE(winmm, waveOutGetErrorTextA, 3) { if (a[1] && a[2]) *(char *)P(a[1]) = 0; return 0; }
NATIVE(winmm, waveOutGetErrorTextW, 3) { if (a[1] && a[2]) *(uint16_t *)P(a[1]) = 0; return 0; }
NATIVE(user32, GetRawInputDeviceInfoA, 4) { return 0xffffffffu; }      /* no raw-input devices are listed, so none can be asked about */
NATIVE(user32, GetRawInputDeviceInfoW, 4) { return 0xffffffffu; }

/* Virtual CD-Audio MCI device backed by Core Audio AudioQueue + ripped Red Book WAV tracks (Music/track02.wav..track19.wav) */
#define CDA_OUT_RATE     44100u
#define CDA_BYTES_PER_S  176400u /* 44100 * 2 ch * 2 bytes */
#define CDA_BUF_BYTES    16384u
#define CDA_NUM_BUFS     4
#define CDA_DISC_END_MS  4496586u

static const uint32_t g_cda_start_ms[19] = {
          0u, 2816586u, 2953586u, 3014586u, 3121586u,
    3201586u, 3326586u, 3396586u, 3527586u, 3618586u,
    3743586u, 3834586u, 3904586u, 3982586u, 4108586u,
    4203586u, 4279586u, 4363586u, 4422586u
};
static const uint32_t g_cda_len_ms[19] = {
    2816586u, 137000u,  61000u, 107000u,  80000u,
     125000u,  70000u, 131000u,  91000u, 125000u,
      91000u,  70000u,  78000u, 126000u,  95000u,
      76000u,  84000u,  59000u,  74000u
};

static const uint32_t g_mci_track_msf[19] = {
    0x002c382eu, 0x00001102u, 0x00000101u, 0x00002f01u, 0x00001401u,
    0x00000502u, 0x00000a01u, 0x00000b02u, 0x00001f01u, 0x00000502u,
    0x00001f01u, 0x00000a01u, 0x00001201u, 0x00000602u, 0x00002301u,
    0x00001001u, 0x00001801u, 0x00003b00u, 0x004a0d01u
};

static pthread_mutex_t g_cda_mu = PTHREAD_MUTEX_INITIALIZER;
static AudioQueueRef g_cda_q = 0;
static AudioQueueBufferRef g_cda_buf[CDA_NUM_BUFS];
static FILE *g_cda_fp = 0;
static uint32_t g_cda_data_off = 44u;
static uint32_t g_cda_data_end = 44u;
static uint32_t g_cda_track_pos = 0u;    /* PCM byte offset inside current track */
static uint32_t g_cda_track = 2u;        /* active audio track 2..19 */
static uint32_t g_cda_cur_ms = 2816586u; /* current disc-wide position (ms) */
static uint32_t g_cda_end_ms = CDA_DISC_END_MS;
static uint32_t g_mci_mode = 0x020du;    /* MCI_MODE_STOP */
static uint32_t g_mci_timefmt = 0x0002u; /* MCI_FORMAT_MSF */
static int g_cda_eof = 0;
static int g_cda_muted = 0;
static float g_cda_vol = 0.7f;

static void cda_apply_vol(void) {
    pthread_mutex_lock(&g_cda_mu);
    AudioQueueRef q = g_cda_q;
    float vol = g_cda_muted ? 0.0f : g_cda_vol;
    pthread_mutex_unlock(&g_cda_mu);
    if (q) AudioQueueSetParameter(q, kAudioQueueParam_Volume, vol);
}

NATIVE(winmm, mixerOpen, 5) {
    if (a[0]) *(uint32_t *)P(a[0]) = 1u;
    if (getenv("PE2_TRACE")) fprintf(stderr, "mci: mixerOpen(id=%#x, fl=%#x) -> 0\n", a[1], a[4]);
    return 0;
}
NATIVE(winmm, mixerClose, 1) { (void)a; return 0; }
NATIVE(winmm, mixerGetDevCapsA, 3) {
    if (!a[1] || a[2] < 48u) return 11u;
    uint8_t *c = P(a[1]);
    memset(c, 0, a[2]);
    *(uint16_t *)(c + 0) = 1u;     /* wMid */
    *(uint16_t *)(c + 2) = 1u;     /* wPid */
    *(uint32_t *)(c + 4) = 0x100u; /* vDriverVersion */
    snprintf((char *)(c + 8), 32, "CD Audio Mixer");
    *(uint32_t *)(c + 44) = 1u;    /* cDestinations */
    return 0;
}
NATIVE(winmm, mixerGetLineInfoA, 3) { (void)a; return 0; }
NATIVE(winmm, mixerGetLineControlsA, 3) {
    uint32_t *p = a[1] ? (uint32_t *)P(a[1]) : 0;
    if (!p || !p[5] || p[4] < 0x94u) return 11u;
    uint8_t *ctrl = P(p[5]);
    memset(ctrl, 0, p[4]);
    uint32_t ctype = p[2];
    uint32_t cid = (ctype == 0x20010002u) ? 2u : 1u; /* 2=MUTE, 1=VOLUME */
    *(uint32_t *)(ctrl + 0x00) = 0x94u;              /* cbStruct */
    *(uint32_t *)(ctrl + 0x04) = cid;                /* dwControlID */
    *(uint32_t *)(ctrl + 0x08) = ctype;              /* dwControlType */
    *(uint32_t *)(ctrl + 0x64) = 0u;                 /* Bounds.dwMinimum */
    *(uint32_t *)(ctrl + 0x68) = (cid == 2u) ? 1u : 0xffffu; /* Bounds.dwMaximum */
    return 0;
}
NATIVE(winmm, mixerGetControlDetailsA, 3) {
    uint32_t *p = a[1] ? (uint32_t *)P(a[1]) : 0;
    if (!p || !p[5] || p[4] < 4u) return 11u;
    pthread_mutex_lock(&g_cda_mu);
    uint32_t v = (p[1] == 2u) ? (g_cda_muted ? 1u : 0u) : (uint32_t)(g_cda_vol * 65535.0f + 0.5f);
    pthread_mutex_unlock(&g_cda_mu);
    if (p[1] != 2u && v > 0xffffu) v = 0xffffu;
    *(uint32_t *)P(p[5]) = v;
    if (getenv("PE2_TRACE")) fprintf(stderr, "mci: mixerGetControlDetailsA(cid=%u) -> %#x\n", p[1], v);
    return 0;
}
NATIVE(winmm, mixerSetControlDetails, 3) {
    uint32_t *p = a[1] ? (uint32_t *)P(a[1]) : 0;
    if (!p || !p[5] || p[4] < 4u) return 11u;
    uint32_t v = *(uint32_t *)P(p[5]);
    pthread_mutex_lock(&g_cda_mu);
    if (p[1] == 2u) g_cda_muted = (v != 0u);
    else g_cda_vol = (float)(v > 0xffffu ? 0xffffu : v) / 65535.0f;
    pthread_mutex_unlock(&g_cda_mu);
    cda_apply_vol();
    if (getenv("PE2_TRACE")) fprintf(stderr, "mci: mixerSetControlDetails(cid=%u val=%#x)\n", p[1], v);
    return 0;
}

static uint32_t cda_ms_to_msf(uint32_t ms) {
    uint32_t f = (uint32_t)(((uint64_t)(ms % 1000u) * 75u + 500u) / 1000u);
    uint32_t sec = ms / 1000u;
    if (f >= 75u) { f = 0u; sec++; }
    uint32_t m = sec / 60u, s = sec % 60u;
    return (m & 0xffu) | ((s & 0xffu) << 8) | ((f & 0xffu) << 16);
}
static uint32_t cda_ms_to_tmsf(uint32_t disc_ms) {
    uint32_t t = 1u;
    for (uint32_t i = 19u; i >= 1u; i--) {
        if (disc_ms >= g_cda_start_ms[i - 1u]) { t = i; break; }
    }
    uint32_t rel = disc_ms >= g_cda_start_ms[t - 1u] ? disc_ms - g_cda_start_ms[t - 1u] : 0u;
    uint32_t msf = cda_ms_to_msf(rel);
    return (t & 0xffu) | ((msf & 0x00ffffffu) << 8);
}
static uint32_t cda_format_pos(uint32_t disc_ms, uint32_t fmt) {
    if (fmt == 0u) return disc_ms;
    if (fmt == 10u) return cda_ms_to_tmsf(disc_ms);
    return cda_ms_to_msf(disc_ms);
}
static uint32_t cda_param_to_disc_ms(uint32_t v, uint32_t fmt) {
    if (fmt == 0u) return v;
    if (fmt == 10u) {
        uint32_t t = v & 0xffu;
        if (t < 1u) t = 1u;
        if (t > 19u) t = 19u;
        uint32_t m = (v >> 8) & 0xffu, s = (v >> 16) & 0xffu, f = (v >> 24) & 0xffu;
        return g_cda_start_ms[t - 1u] + ((m * 60u + s) * 1000u) + (f * 1000u) / 75u;
    }
    uint32_t m = v & 0xffu, s = (v >> 8) & 0xffu, f = (v >> 16) & 0xffu;
    return ((m * 60u + s) * 1000u) + (f * 1000u) / 75u;
}
static uint32_t cda_find_track(uint32_t disc_ms) {
    if (disc_ms < g_cda_start_ms[1]) return 2u;
    for (uint32_t i = 19u; i >= 2u; i--) {
        if (disc_ms >= g_cda_start_ms[i - 1u]) return i;
    }
    return 2u;
}
static void cda_close_fp_locked(void) {
    if (g_cda_fp) { fclose(g_cda_fp); g_cda_fp = 0; }
}
static int cda_open_track_locked(uint32_t track, uint32_t byte_off) {
    cda_close_fp_locked();
    if (track < 2u || track > 19u) return -1;
    char path[512];
    snprintf(path, sizeof path, "Music/track%02u.wav", track);
    FILE *fp = fopen(path, "rb");
    if (!fp) {
        snprintf(path, sizeof path, "/Users/danmax/HG2_Recomp_Work/HeavyGear2_Extracted/Music/track%02u.wav", track);
        fp = fopen(path, "rb");
    }
    if (!fp) return -1;
    uint32_t data_off = 44u, data_end = 44u;
    uint8_t hdr[12];
    if (fread(hdr, 1, 12, fp) == 12 && memcmp(hdr, "RIFF", 4) == 0 && memcmp(hdr + 8, "WAVE", 4) == 0) {
        uint8_t ch[8];
        while (fread(ch, 1, 8, fp) == 8) {
            uint32_t csz = (uint32_t)ch[4] | ((uint32_t)ch[5] << 8) | ((uint32_t)ch[6] << 16) | ((uint32_t)ch[7] << 24);
            long here = ftell(fp);
            if (memcmp(ch, "data", 4) == 0) {
                data_off = (uint32_t)here;
                data_end = data_off + csz;
                break;
            }
            if (fseek(fp, (long)(csz + (csz & 1u)), SEEK_CUR) != 0) break;
        }
    }
    if (data_end <= data_off) {
        fseek(fp, 0, SEEK_END);
        long sz = ftell(fp);
        data_off = 44u;
        data_end = sz > 44 ? (uint32_t)sz : 44u;
    }
    byte_off &= ~3u;
    if (byte_off > data_end - data_off) byte_off = data_end - data_off;
    fseek(fp, (long)(data_off + byte_off), SEEK_SET);
    g_cda_fp = fp;
    g_cda_data_off = data_off;
    g_cda_data_end = data_end;
    g_cda_track = track;
    g_cda_track_pos = byte_off;
    g_cda_cur_ms = g_cda_start_ms[track - 1u] + (uint32_t)(((uint64_t)byte_off * 1000ull) / CDA_BYTES_PER_S);
    return 0;
}
static void cda_fill_locked(AudioQueueBufferRef buf) {
    uint8_t *dst = (uint8_t *)buf->mAudioData;
    uint32_t cap = buf->mAudioDataBytesCapacity;
    memset(dst, 0, cap);
    buf->mAudioDataByteSize = cap;
    if (g_mci_mode != 0x020eu || g_cda_eof) return;
    uint32_t done = 0;
    while (done < cap && g_cda_cur_ms < g_cda_end_ms) {
        if (!g_cda_fp) {
            g_cda_eof = 1;
            break;
        }
        uint32_t tr_avail = (g_cda_data_end - g_cda_data_off > g_cda_track_pos)
                          ? (g_cda_data_end - g_cda_data_off - g_cda_track_pos) : 0u;
        uint32_t rem_ms = g_cda_end_ms - g_cda_cur_ms;
        uint64_t range_bytes64 = (((uint64_t)rem_ms * CDA_BYTES_PER_S) / 1000ull) & ~3ull;
        if (range_bytes64 == 0 && rem_ms > 0) range_bytes64 = 4ull;
        uint32_t want = cap - done;
        if (want > tr_avail) want = tr_avail;
        if ((uint64_t)want > range_bytes64) want = (uint32_t)range_bytes64;
        want &= ~3u;
        if (want > 0) {
            size_t got = fread(dst + done, 1, want, g_cda_fp);
            done += (uint32_t)got;
            g_cda_track_pos += (uint32_t)got;
            g_cda_cur_ms = g_cda_start_ms[g_cda_track - 1u] +
                           (uint32_t)(((uint64_t)g_cda_track_pos * 1000ull) / CDA_BYTES_PER_S);
            if (got < want) { tr_avail = 0u; }
        }
        if (g_cda_cur_ms >= g_cda_end_ms || want == 0) {
            if (g_cda_cur_ms >= g_cda_end_ms) {
                cda_close_fp_locked();
                g_cda_eof = 1;
                break;
            }
        }
        if (g_cda_data_off + g_cda_track_pos >= g_cda_data_end || tr_avail == 0u) {
            if (g_cda_track < 19u && g_cda_cur_ms < g_cda_end_ms) {
                if (cda_open_track_locked(g_cda_track + 1u, 0u) != 0) {
                    g_cda_eof = 1;
                    break;
                }
            } else {
                cda_close_fp_locked();
                g_cda_eof = 1;
                break;
            }
        }
    }
}
static void cda_cb(void *u, AudioQueueRef q, AudioQueueBufferRef buf) {
    (void)u;
    pthread_mutex_lock(&g_cda_mu);
    if (g_cda_eof) {
        g_mci_mode = 0x020du;
        memset(buf->mAudioData, 0, buf->mAudioDataBytesCapacity);
        buf->mAudioDataByteSize = buf->mAudioDataBytesCapacity;
    } else {
        cda_fill_locked(buf);
    }
    int playing = (g_mci_mode == 0x020eu);
    pthread_mutex_unlock(&g_cda_mu);
    if (playing) AudioQueueEnqueueBuffer(q, buf, 0, 0);
}
static AudioQueueRef cda_ensure_queue(void) {
    if (g_cda_q) return g_cda_q;
    AudioStreamBasicDescription fmt = {
        .mSampleRate = CDA_OUT_RATE, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4,
        .mChannelsPerFrame = 2, .mBitsPerChannel = 16
    };
    AudioQueueRef q = 0;
    if (AudioQueueNewOutput(&fmt, cda_cb, 0, 0, 0, 0, &q) != 0 || !q) return 0;
    for (int i = 0; i < CDA_NUM_BUFS; i++) AudioQueueAllocateBuffer(q, CDA_BUF_BYTES, &g_cda_buf[i]);
    AudioQueueSetParameter(q, kAudioQueueParam_Volume, g_cda_vol);
    g_cda_q = q;
    return q;
}
static void cda_stop_Playback(void) {
    pthread_mutex_lock(&g_cda_mu);
    g_mci_mode = 0x020du;
    g_cda_eof = 0;
    AudioQueueRef q = g_cda_q;
    pthread_mutex_unlock(&g_cda_mu);
    if (q) AudioQueueStop(q, true);
    pthread_mutex_lock(&g_cda_mu);
    cda_close_fp_locked();
    pthread_mutex_unlock(&g_cda_mu);
}
static uint32_t cda_play_range(uint32_t start_ms, uint32_t end_ms) {
    if (start_ms < g_cda_start_ms[1] || start_ms >= CDA_DISC_END_MS) start_ms = g_cda_start_ms[1];
    if (end_ms <= start_ms) end_ms = CDA_DISC_END_MS;
    if (end_ms > CDA_DISC_END_MS) end_ms = CDA_DISC_END_MS;
    pthread_mutex_lock(&g_cda_mu);
    g_mci_mode = 0x020du;
    g_cda_eof = 0;
    AudioQueueRef q = cda_ensure_queue();
    pthread_mutex_unlock(&g_cda_mu);
    if (q) AudioQueueStop(q, true);

    uint32_t tr = cda_find_track(start_ms);
    uint32_t rel_ms = start_ms - g_cda_start_ms[tr - 1u];
    uint32_t byte_off = (uint32_t)(((uint64_t)rel_ms * CDA_BYTES_PER_S) / 1000ull) & ~3u;

    pthread_mutex_lock(&g_cda_mu);
    if (cda_open_track_locked(tr, byte_off) != 0) {
        g_mci_mode = 0x020du;
        g_cda_eof = 0;
        pthread_mutex_unlock(&g_cda_mu);
        return 0;
    }
    g_cda_end_ms = end_ms;
    g_cda_eof = 0;
    g_mci_mode = 0x020eu;
    if (q) {
        for (int i = 0; i < CDA_NUM_BUFS; i++) cda_fill_locked(g_cda_buf[i]);
    }
    float vol = g_cda_muted ? 0.0f : g_cda_vol;
    pthread_mutex_unlock(&g_cda_mu);
    if (q) {
        AudioQueueSetParameter(q, kAudioQueueParam_Volume, vol);
        for (int i = 0; i < CDA_NUM_BUFS; i++) AudioQueueEnqueueBuffer(q, g_cda_buf[i], 0, 0);
        AudioQueueStart(q, 0);
    }
    return 0;
}

NATIVE(winmm, auxGetNumDevs, 0) { return 1u; }
NATIVE(winmm, auxGetDevCapsA, 3) {
    if (!a[1] || a[2] < 48u) return 11u;
    uint8_t *c = P(a[1]);
    memset(c, 0, a[2]);
    *(uint16_t *)(c + 0) = 1u;     /* wMid */
    *(uint16_t *)(c + 2) = 1u;     /* wPid */
    *(uint32_t *)(c + 4) = 0x100u; /* vDriverVersion */
    snprintf((char *)(c + 8), 32, "CD Audio");
    *(uint16_t *)(c + 40) = 1u;    /* AUXCAPS_CDAUDIO */
    *(uint32_t *)(c + 44) = 1u;    /* AUXCAPS_VOLUME */
    return 0;
}
NATIVE(winmm, auxGetVolume, 2) {
    if (!a[1]) return 11u;
    pthread_mutex_lock(&g_cda_mu);
    uint32_t v = (uint32_t)(g_cda_vol * 65535.0f + 0.5f);
    pthread_mutex_unlock(&g_cda_mu);
    if (v > 0xffffu) v = 0xffffu;
    *(uint32_t *)P(a[1]) = (v << 16) | v;
    return 0;
}
NATIVE(winmm, auxSetVolume, 2) {
    uint32_t l = a[1] & 0xffffu, r = (a[1] >> 16) & 0xffffu;
    uint32_t m = (l + r) / 2u;
    float vol = (float)m / 65535.0f;
    pthread_mutex_lock(&g_cda_mu);
    g_cda_vol = vol;
    pthread_mutex_unlock(&g_cda_mu);
    cda_apply_vol();
    if (getenv("PE2_TRACE")) fprintf(stderr, "mci: auxSetVolume(%#x -> %.2f)\n", a[1], vol);
    return 0;
}

NATIVE(winmm, mciSendCommandA, 4) {
    uint32_t dev_id = a[0], msg = a[1], fl = a[2];
    uint32_t *p = a[3] ? (uint32_t *)P(a[3]) : 0;
    if (msg == 0x0803u) { /* MCI_OPEN */
        int is_cda = 1;
        char desc[64] = "cdaudio";
        if (fl & 0x1000u) { /* MCI_OPEN_TYPE_ID */
            uint32_t tid = p ? (p[2] & 0xffffu) : 0u;
            is_cda = (tid == 0x0204u); /* MCI_DEVTYPE_CD_AUDIO */
            snprintf(desc, sizeof desc, "type_id=%#x", tid);
        } else if (fl & 0x2000u) { /* MCI_OPEN_TYPE */
            const char *dev = (p && p[2]) ? (const char *)P(p[2]) : "";
            is_cda = (strcasecmp(dev, "cdaudio") == 0);
            snprintf(desc, sizeof desc, "%s", dev[0] ? dev : "?");
        }
        uint32_t id = is_cda ? 1u : 2u;
        if (p) p[1] = id;
        if (id == 1u) {
            cda_stop_Playback();
            pthread_mutex_lock(&g_cda_mu);
            g_mci_timefmt = 0x0002u;
            g_cda_track = 2u;
            g_cda_cur_ms = g_cda_start_ms[1];
            pthread_mutex_unlock(&g_cda_mu);
        }
        if (getenv("PE2_TRACE")) {
            const char *el = ((fl & 0x0200u) && p && p[3]) ? (const char *)P(p[3]) : 0;
            fprintf(stderr, "mci: OPEN(%s%s%s, fl=%#x) -> dev=%u\n",
                    desc, el ? ", el=" : "", el ? el : "", fl, id);
        }
        return 0;
    }
    if (msg == 0x0810u) { /* MCI_SYSINFO */
        if (p && p[1]) {
            if (fl & 0x0100u) *(uint32_t *)P(p[1]) = 1u;
            else if (fl & 0x0400u) snprintf((char *)P(p[1]), p[2] ? p[2] : 8u, "cdaudio");
        }
        return 0;
    }
    if (dev_id != 1u) return 0; /* non-cdaudio device (e.g. sequencer): no-op */
    switch (msg) {
    case 0x0804u: /* MCI_CLOSE */
        cda_stop_Playback();
        return 0;
    case 0x0806u: { /* MCI_PLAY */
        pthread_mutex_lock(&g_cda_mu);
        uint32_t fmt = g_mci_timefmt;
        uint32_t cur = g_cda_cur_ms;
        pthread_mutex_unlock(&g_cda_mu);
        uint32_t start_ms = (p && (fl & 0x0004u)) ? cda_param_to_disc_ms(p[1], fmt) : cur;
        uint32_t end_ms = (p && (fl & 0x0008u)) ? cda_param_to_disc_ms(p[2], fmt) : CDA_DISC_END_MS;
        if (getenv("PE2_TRACE")) {
            uint32_t tr = cda_find_track(start_ms < g_cda_start_ms[1] ? g_cda_start_ms[1] : start_ms);
            fprintf(stderr, "mci: PLAY(fl=%#x fmt=%u from=%#x to=%#x -> track=%u start=%u end=%u ms)\n",
                    fl, fmt, p ? p[1] : 0u, p ? p[2] : 0u, tr, start_ms, end_ms);
        }
        return cda_play_range(start_ms, end_ms);
    }
    case 0x0807u: { /* MCI_SEEK */
        cda_stop_Playback();
        pthread_mutex_lock(&g_cda_mu);
        if (fl & 0x0100u) g_cda_cur_ms = g_cda_start_ms[1];
        else if (fl & 0x0200u) g_cda_cur_ms = CDA_DISC_END_MS;
        else if (p && (fl & 0x0008u)) {
            uint32_t ms = cda_param_to_disc_ms(p[1], g_mci_timefmt);
            g_cda_cur_ms = ms < g_cda_start_ms[1] ? g_cda_start_ms[1] : ms;
        }
        g_cda_track = cda_find_track(g_cda_cur_ms);
        uint32_t cur_ms = g_cda_cur_ms;
        pthread_mutex_unlock(&g_cda_mu);
        if (getenv("PE2_TRACE")) fprintf(stderr, "mci: SEEK(fl=%#x -> cur=%u ms)\n", fl, cur_ms);
        return 0;
    }
    case 0x0808u: /* MCI_STOP */
        if (getenv("PE2_TRACE")) fprintf(stderr, "mci: STOP\n");
        cda_stop_Playback();
        return 0;
    case 0x0809u: { /* MCI_PAUSE */
        pthread_mutex_lock(&g_cda_mu);
        if (g_mci_mode == 0x020eu) g_mci_mode = 0x0211u; /* MCI_MODE_PAUSE */
        AudioQueueRef q = g_cda_q;
        pthread_mutex_unlock(&g_cda_mu);
        if (q) AudioQueuePause(q);
        if (getenv("PE2_TRACE")) fprintf(stderr, "mci: PAUSE\n");
        return 0;
    }
    case 0x0855u: { /* MCI_RESUME */
        pthread_mutex_lock(&g_cda_mu);
        int was_paused = (g_mci_mode == 0x0211u);
        if (was_paused) g_mci_mode = 0x020eu;
        AudioQueueRef q = g_cda_q;
        pthread_mutex_unlock(&g_cda_mu);
        if (was_paused && q) AudioQueueStart(q, 0);
        if (getenv("PE2_TRACE")) fprintf(stderr, "mci: RESUME(was_paused=%d)\n", was_paused);
        return 0;
    }
    case 0x080du: /* MCI_SET */
        if (p && (fl & 0x0400u)) {
            pthread_mutex_lock(&g_cda_mu);
            g_mci_timefmt = p[1];
            pthread_mutex_unlock(&g_cda_mu);
            if (getenv("PE2_TRACE")) fprintf(stderr, "mci: SET(timefmt=%u)\n", p[1]);
        }
        return 0;
    case 0x0814u: /* MCI_STATUS */
        if (p) {
            uint32_t item = p[2], track = p[3], ret = 0;
            pthread_mutex_lock(&g_cda_mu);
            uint32_t fmt = g_mci_timefmt, cur = g_cda_cur_ms, mode = g_mci_mode, ctrk = g_cda_track;
            pthread_mutex_unlock(&g_cda_mu);
            if (item == 1u) { /* MCI_STATUS_LENGTH */
                uint32_t len_ms = CDA_DISC_END_MS;
                if ((fl & 0x0010u) && track >= 1u && track <= 19u) {
                    ret = (fmt == 0u) ? g_cda_len_ms[track - 1u] : g_mci_track_msf[track - 1u];
                } else {
                    ret = (fmt == 0u) ? len_ms : 0x002d384au;
                }
            } else if (item == 2u) { /* MCI_STATUS_POSITION */
                uint32_t pos_ms = cur;
                if ((fl & 0x0010u) && track >= 1u && track <= 19u) pos_ms = g_cda_start_ms[track - 1u];
                ret = cda_format_pos(pos_ms, fmt);
            } else if (item == 3u) { /* MCI_STATUS_NUMBER_OF_TRACKS */
                ret = 19u;
            } else if (item == 4u) { /* MCI_STATUS_MODE */
                ret = mode;
            } else if (item == 5u || item == 7u) { /* MEDIA_PRESENT / READY */
                ret = 1u;
            } else if (item == 8u) { /* MCI_STATUS_CURRENT_TRACK */
                ret = ctrk;
            } else if (item == 0x4001u) { /* MCI_CDA_STATUS_TYPE_TRACK */
                ret = (track >= 2u && track <= 19u) ? 0x0440u : 0x0441u; /* MCI_CDA_TRACK_AUDIO / OTHER */
            }
            p[1] = ret;
            if (getenv("PE2_TRACE")) {
                static uint32_t prev_mode = ~0u;
                if (item != 4u || ret != prev_mode) {
                    if (item == 4u) prev_mode = ret;
                    fprintf(stderr, "mci: STATUS(fl=%#x item=%#x trk=%u fmt=%u) -> %#x\n",
                            fl, item, track, fmt, ret);
                }
            }
        }
        return 0;
    default:
        return 0;
    }
}
NATIVE(winmm, mciGetErrorStringA, 3) {
    if (a[1] && a[2]) *(char *)P(a[1]) = 0;
    return 1;
}

/* File- and memory-backed RIFF/WAV mmio* support (used by earpds.dll sound bank loading) */
typedef struct { int used; FILE *fp; const uint8_t *mem; uint32_t len, pos; } mmio_slot;
static mmio_slot g_mmio[64];
static pthread_mutex_t g_mmio_mu = PTHREAD_MUTEX_INITIALIZER;
static mmio_slot *mmio_get(uint32_t h) {
    if (h < 0x6D6D0001u || h >= 0x6D6D0001u + 64u) return 0;
    mmio_slot *s = &g_mmio[h - 0x6D6D0001u];
    return s->used ? s : 0;
}
static int32_t mmio_tell_s(mmio_slot *s) {
    if (s->fp) { off_t p = ftello(s->fp); return p < 0 ? -1 : (int32_t)p; }
    return (int32_t)s->pos;
}
static int32_t mmio_seek_s(mmio_slot *s, int32_t off, int orig) {
    if (s->fp) {
        int w = orig == 1 ? SEEK_CUR : orig == 2 ? SEEK_END : SEEK_SET;
        if (fseeko(s->fp, off, w) != 0) return -1;
        return (int32_t)ftello(s->fp);
    }
    int64_t np = orig == 1 ? (int64_t)s->pos + off : orig == 2 ? (int64_t)s->len + off : (int64_t)off;
    if (np < 0 || np > (int64_t)s->len) return -1;
    s->pos = (uint32_t)np;
    return (int32_t)s->pos;
}
static int32_t mmio_read_s(mmio_slot *s, uint8_t *dst, uint32_t n) {
    if (!n) return 0;
    if (s->fp) return (int32_t)fread(dst, 1, n, s->fp);
    uint32_t avail = s->pos < s->len ? s->len - s->pos : 0;
    uint32_t got = n < avail ? n : avail;
    if (got) { memcpy(dst, s->mem + s->pos, got); s->pos += got; }
    return (int32_t)got;
}
NATIVE(winmm, mmioOpenA, 3) {
    FILE *fp = 0; const uint8_t *mem = 0; uint32_t mlen = 0;
    if (a[1]) {
        uint8_t *mi = P(a[1]);
        uint32_t fcc = *(uint32_t *)(mi + 0x04);
        int32_t cch = *(int32_t *)(mi + 0x14);
        uint32_t pch = *(uint32_t *)(mi + 0x18);
        if (fcc == 0x204D454Du && pch && cch > 0) { mem = P(pch); mlen = (uint32_t)cch; }
    }
    if (!mem) {
        if (!a[0]) return 0;
        char *hp = win2host((const char *)P(a[0]));
        if (!hp) return 0;
        const char *mode = (a[2] & 2u) ? "r+b" : (a[2] & 0x1001u) ? "wb" : "rb";
        fp = fopen(hp, mode);
        if (!fp && (a[2] & 2u)) fp = fopen(hp, "rb");
        free(hp);
        if (!fp) return 0;
    }
    pthread_mutex_lock(&g_mmio_mu);
    uint32_t ret = 0;
    for (uint32_t i = 0; i < 64u; i++) {
        if (!g_mmio[i].used) {
            g_mmio[i] = (mmio_slot){ .used = 1, .fp = fp, .mem = mem, .len = mlen, .pos = 0 };
            ret = 0x6D6D0001u + i;
            break;
        }
    }
    pthread_mutex_unlock(&g_mmio_mu);
    if (!ret && fp) fclose(fp);
    if (getenv("PE2_TRACE")) {
        static int nlog;
        if (!ret || nlog < 10) {
            nlog++;
            fprintf(stderr, "mmioOpenA(mem=%d, len=%u, file=%s) -> %#x\n", mem != 0, mlen, a[0] ? (const char *)P(a[0]) : "(null)", ret);
        }
    }
    return ret;
}
NATIVE(winmm, mmioClose, 2) {
    pthread_mutex_lock(&g_mmio_mu);
    mmio_slot *s = mmio_get(a[0]);
    if (s) { if (s->fp) fclose(s->fp); memset(s, 0, sizeof *s); }
    pthread_mutex_unlock(&g_mmio_mu);
    return 0;
}
NATIVE(winmm, mmioRead, 3) {
    mmio_slot *s = mmio_get(a[0]);
    if (!s || (!a[1] && a[2])) return (uint32_t)-1;
    return (uint32_t)mmio_read_s(s, a[1] ? (uint8_t *)P(a[1]) : 0, a[2]);
}
NATIVE(winmm, mmioSeek, 3) {
    mmio_slot *s = mmio_get(a[0]);
    if (!s) return (uint32_t)-1;
    return (uint32_t)mmio_seek_s(s, (int32_t)a[1], (int)a[2]);
}
NATIVE(winmm, mmioDescend, 4) {
    mmio_slot *s = mmio_get(a[0]);
    if (!s || !a[1]) return 265u;
    uint32_t *ck = P(a[1]), fl = a[3];
    uint32_t want_id = (fl & 0x20u) ? 0x46464952u : (fl & 0x40u) ? 0x5453494Cu : ck[0];
    uint32_t want_type = ck[2];
    int find = (fl & 0x70u) != 0;
    int check_type = (fl & 0x60u) != 0;
    int64_t end_lim = INT64_MAX;
    if (a[2]) { uint32_t *par = P(a[2]); end_lim = (int64_t)par[3] + (int64_t)par[1]; }
    for (;;) {
        int32_t hpos = mmio_tell_s(s);
        if (hpos < 0 || (int64_t)hpos + 8 > end_lim) goto notfound;
        uint32_t hdr[2];
        if (mmio_read_s(s, (uint8_t *)hdr, 8) != 8) goto notfound;
        int is_list = (hdr[0] == 0x46464952u || hdr[0] == 0x5453494Cu);
        uint32_t fcc = 0;
        if (is_list) {
            if (mmio_read_s(s, (uint8_t *)&fcc, 4) != 4) goto notfound;
        }
        int match = !find || (hdr[0] == want_id && (!check_type || fcc == want_type));
        if (match) {
            ck[0] = hdr[0]; ck[1] = hdr[1]; ck[2] = is_list ? fcc : 0; ck[3] = (uint32_t)(hpos + 8); ck[4] = 0;
            return 0;
        }
        int64_t next = (int64_t)hpos + 8 + ((int64_t)(hdr[1] + 1u) & ~1ll);
        if (next > end_lim || mmio_seek_s(s, (int32_t)next, 0) < 0) goto notfound;
    }
notfound:
    if (getenv("PE2_TRACE")) fprintf(stderr, "mmioDescend(h=%#x, fl=%#x, want=%08x) -> NOTFOUND\n", a[0], fl, want_id);
    return 265u;
}
NATIVE(winmm, mmioAscend, 3) {
    mmio_slot *s = mmio_get(a[0]);
    if (!s || !a[1]) return 265u;
    uint32_t *ck = P(a[1]);
    int32_t next = (int32_t)(ck[3] + ((ck[1] + 1u) & ~1u));
    return mmio_seek_s(s, next, 0) < 0 ? 265u : 0;
}

/* ---------------- ole32 / oleaut32 / crypt32 / psapi / avifil32 / advapi32 / dbghelp ---------------- */
NATIVE(ole32, CoInitialize, 1) { return 0; }
NATIVE(ole32, CoInitializeEx, 2) { return 0; }
NATIVE(ole32, CoUninitialize, 0) { return 0; }
extern uint32_t dxdiag_create(void);
static uint32_t amms_create(void);
NATIVE(ole32, CoCreateInstance, 5) {
    uint32_t *g = P(a[0]);
    if (g[0] == 0xA65B8071) { *(uint32_t *)P(a[4]) = dxdiag_create(); return 0; }    /* CLSID_DxDiagProvider */
    extern uint32_t pe2_wic_create(void);   /* runtime/wic.m: the imaging factory (CLSID_WICImagingFactory, ...Factory2) */
    extern uint32_t pe2_xaudio2_object(const uint32_t *g);   /* runtime/xaudio32.c: XAudio2 2.0-2.7 */
    extern uint32_t pe2_dsound_create_obj(void);             /* runtime/dsound.c: CLSID_DirectSound / DirectSound8 */
    { uint32_t x = pe2_xaudio2_object(g); if (x) { *(uint32_t *)P(a[4]) = x; return 0; } }
    if (g[0] == 0x47d4d946u || g[0] == 0x3901cc3fu) { *(uint32_t *)P(a[4]) = pe2_dsound_create_obj(); return 0; }
    if (g[0] == 0xcacaf262u || g[0] == 0x317d06e8u) { *(uint32_t *)P(a[4]) = pe2_wic_create(); return 0; }
    if (g[0] == 0x49c47ce5u) { *(uint32_t *)P(a[4]) = amms_create(); return 0; }
    fprintf(stderr, "pe2: CoCreateInstance %08x not available\n", g[0]); *(uint32_t *)P(a[4]) = 0; return 0x80040154; }
NATIVE(ole32, StringFromGUID2, 3) {
    /* a null GUID reads as GUID_NULL: VLC formats one on its way out when the WASAPI device list is not there */
    static const uint8_t zero[16]; const uint8_t *g = a[0] ? P(a[0]) : zero; char t[48];
    if (!a[1] || a[2] < 39) return 0;
    snprintf(t, sizeof t, "{%08X-%04X-%04X-%02X%02X-%02X%02X%02X%02X%02X%02X}", *(uint32_t *)g, *(uint16_t *)(g + 4), *(uint16_t *)(g + 6),
             g[8], g[9], g[10], g[11], g[12], g[13], g[14], g[15]);
    return u2w(t, P(a[1]), a[2]) + 1;
}
NATIVE_ORD(oleaut32, VariantInit, 8, 1) { memset(P(a[0]), 0, 16); return 0; }
NATIVE_ORD(oleaut32, VariantClear, 9, 1) { memset(P(a[0]), 0, 16); return 0; }
NATIVE(crypt32, CryptProtectData, 7) {
    uint32_t *in = P(a[0]), *out = P(a[6]); void *b = lo_alloc(in[0] ? in[0] : 1, 0); memcpy(b, P(in[1]), in[0]);
    out[0] = in[0]; out[1] = A32(b); return 1;
}
NATIVE(crypt32, CryptUnprotectData, 7) {
    uint32_t *in = P(a[0]), *out = P(a[6]); void *b = lo_alloc(in[0] ? in[0] : 1, 0); memcpy(b, P(in[1]), in[0]);
    out[0] = in[0]; out[1] = A32(b); if (a[1]) *(uint32_t *)P(a[1]) = 0; return 1;
}
NATIVE(psapi, EmptyWorkingSet, 1) { return 1; }
NATIVE(psapi, EnumProcesses, 3) { *(uint32_t *)P(a[2]) = 4; *(uint32_t *)P(a[0]) = getpid(); return 1; }
/* ---------------- AVIFIL32 (video via ffmpeg IV50 decode pipe + audio via Core Audio AudioQueue) ---------------- */
#define AVI_MAX_SLOTS 8
typedef struct {
    int used;
    char path[1024];
    uint32_t width, height, streams, scale, rate, length, max_bps, buf_sz;
    uint32_t fcc_type, fcc_handler;
    int stream_ref, file_ref, gf_open, streaming;
    int v_fd;
    pid_t v_pid;
    int32_t cur_frame;
    uint32_t bpp, row_bytes, stride;
    uint8_t *dib;
    uint32_t dib_guest;
    uint8_t *raw_buf;
    int a_fd;
    pid_t a_pid;
    AudioQueueRef aq;
    AudioQueueBufferRef aq_buf[4];
    pthread_mutex_t aq_mu;
    int aq_playing;
} avi_slot;

static avi_slot g_avi[AVI_MAX_SLOTS];

static const char *avi_ffmpeg_bin(void) {
    static const char *const cands[] = {"/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"};
    for (int i = 0; i < 3; i++) if (access(cands[i], X_OK) == 0) return cands[i];
    return 0;
}
static int avi_resolve_path(const char *win, char *out, size_t cap) {
    if (!win || !win[0]) return -1;
    char *hp = win2host(win);
    if (!hp) return -1;
    snprintf(out, cap, "%s", hp);
    if (access(out, R_OK) == 0) { free(hp); return 0; }
    if (pe2_root && pe2_root[0]) {
        snprintf(out, cap, "%s/%s", pe2_root, hp);
        if (access(out, R_OK) == 0) { free(hp); return 0; }
    }
    free(hp);
    return -1;
}
static uint32_t avi_rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static int avi_parse_header(avi_slot *s) {
    FILE *fp = fopen(s->path, "rb");
    if (!fp) return -1;
    uint8_t buf[16384];
    size_t n = fread(buf, 1, sizeof buf, fp);
    fclose(fp);
    if (n < 64 || memcmp(buf, "RIFF", 4) != 0 || memcmp(buf + 8, "AVI ", 4) != 0) return -1;
    s->width = 320; s->height = 180; s->streams = 1; s->scale = 1; s->rate = 15;
    s->length = 1; s->max_bps = 200000; s->buf_sz = 65536;
    s->fcc_type = 0x73646976u; s->fcc_handler = 0x30355649u; /* 'vids', 'IV50' */
    for (size_t i = 12; i + 64 <= n; i++) {
        if (memcmp(buf + i, "avih", 4) == 0 && i + 8 + 40 <= n) {
            const uint8_t *a = buf + i + 8;
            uint32_t us = avi_rd32(a + 0);
            s->max_bps = avi_rd32(a + 4);
            s->length = avi_rd32(a + 16);
            s->streams = avi_rd32(a + 24);
            s->buf_sz = avi_rd32(a + 28);
            s->width = avi_rd32(a + 32);
            s->height = avi_rd32(a + 36);
            if (us > 0) { s->scale = us; s->rate = 1000000u; }
            break;
        }
    }
    for (size_t i = 12; i + 64 <= n; i++) {
        if (memcmp(buf + i, "strh", 4) == 0 && i + 8 + 48 <= n) {
            const uint8_t *sh = buf + i + 8;
            if (memcmp(sh, "vids", 4) == 0) {
                s->fcc_type = avi_rd32(sh + 0);
                s->fcc_handler = avi_rd32(sh + 4);
                uint32_t sc = avi_rd32(sh + 20), rt = avi_rd32(sh + 24), ln = avi_rd32(sh + 32);
                if (sc && rt) { s->scale = sc; s->rate = rt; }
                if (ln) s->length = ln;
                break;
            }
        }
    }
    return 0;
}
static int avi_spawn_pipe(const char *const argv[], pid_t *out_pid) {
    int pfd[2];
    if (pipe(pfd) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) { close(pfd[0]); close(pfd[1]); return -1; }
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], STDOUT_FILENO);
        if (pfd[1] > STDERR_FILENO) close(pfd[1]);
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > STDERR_FILENO) close(dn);
        }
        for (int fd = 3; fd < 64; fd++) close(fd);
        execv(argv[0], (char *const *)argv);
        _exit(127);
    }
    close(pfd[1]);
    *out_pid = pid;
    return pfd[0];
}
static void avi_reap_pid(pid_t *pid, int *fd) {
    if (*fd >= 0) { close(*fd); *fd = -1; }
    if (*pid > 0) {
        kill(*pid, SIGTERM);
        int st = 0;
        for (int i = 0; i < 20; i++) {
            pid_t r = waitpid(*pid, &st, WNOHANG);
            if (r == *pid || r < 0) { *pid = -1; return; }
            usleep(5000);
        }
        kill(*pid, SIGKILL);
        waitpid(*pid, &st, 0);
        *pid = -1;
    }
}
static int avi_read_exact(int fd, uint8_t *dst, size_t want) {
    size_t got = 0;
    while (got < want) {
        ssize_t r = read(fd, dst + got, want - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;
        got += (size_t)r;
    }
    return 0;
}
static int avi_open_vpipe(avi_slot *s) {
    avi_reap_pid(&s->v_pid, &s->v_fd);
    const char *ff = avi_ffmpeg_bin();
    if (!ff) return -1;
    const char *pfmt = (s->bpp == 32) ? "bgra" : (s->bpp == 24) ? "bgr24" : "rgb565le";
    const char *argv[] = {ff, "-v", "error", "-i", s->path, "-f", "rawvideo", "-pix_fmt", pfmt, "-", 0};
    s->v_fd = avi_spawn_pipe(argv, &s->v_pid);
    s->cur_frame = 0;
    return s->v_fd >= 0 ? 0 : -1;
}
static void avi_aq_cb(void *u, AudioQueueRef q, AudioQueueBufferRef buf) {
    avi_slot *s = (avi_slot *)u;
    uint8_t *dst = (uint8_t *)buf->mAudioData;
    uint32_t cap = buf->mAudioDataBytesCapacity;
    memset(dst, 0, cap);
    buf->mAudioDataByteSize = cap;
    pthread_mutex_lock(&s->aq_mu);
    int play = s->aq_playing;
    int fd = s->a_fd;
    pthread_mutex_unlock(&s->aq_mu);
    if (play && fd >= 0) {
        uint32_t got = 0;
        while (got < cap) {
            ssize_t r = read(fd, dst + got, cap - got);
            if (r < 0) { if (errno == EINTR) continue; break; }
            if (r == 0) break;
            got += (uint32_t)r;
        }
    }
    if (play) AudioQueueEnqueueBuffer(q, buf, 0, 0);
}
static void avi_stop_audio(avi_slot *s) {
    pthread_mutex_lock(&s->aq_mu);
    s->aq_playing = 0;
    AudioQueueRef q = s->aq;
    s->aq = 0;
    pthread_mutex_unlock(&s->aq_mu);
    if (q) {
        AudioQueueStop(q, true);
        AudioQueueDispose(q, true);
    }
    avi_reap_pid(&s->a_pid, &s->a_fd);
}
static void avi_start_audio(avi_slot *s) {
    if (s->streams < 2 || s->aq) return;
    const char *ff = avi_ffmpeg_bin();
    if (!ff) return;
    const char *argv[] = {ff, "-v", "error", "-i", s->path, "-vn", "-f", "s16le", "-ar", "44100", "-ac", "2", "-", 0};
    s->a_fd = avi_spawn_pipe(argv, &s->a_pid);
    if (s->a_fd < 0) return;
    AudioStreamBasicDescription fmt = {
        .mSampleRate = 44100, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4,
        .mChannelsPerFrame = 2, .mBitsPerChannel = 16
    };
    AudioQueueRef q = 0;
    if (AudioQueueNewOutput(&fmt, avi_aq_cb, s, 0, 0, 0, &q) != 0 || !q) {
        avi_reap_pid(&s->a_pid, &s->a_fd);
        return;
    }
    for (int i = 0; i < 4; i++) AudioQueueAllocateBuffer(q, 16384, &s->aq_buf[i]);
    pthread_mutex_lock(&s->aq_mu);
    s->aq = q;
    s->aq_playing = 1;
    pthread_mutex_unlock(&s->aq_mu);
    for (int i = 0; i < 4; i++) avi_aq_cb(s, q, s->aq_buf[i]);
    AudioQueueStart(q, 0);
}
static void avi_close_getframe(avi_slot *s) {
    avi_stop_audio(s);
    avi_reap_pid(&s->v_pid, &s->v_fd);
    if (s->dib) { lo_free(s->dib); s->dib = 0; s->dib_guest = 0; }
    if (s->raw_buf) { free(s->raw_buf); s->raw_buf = 0; }
    s->gf_open = 0;
    s->streaming = 0;
}
static avi_slot *avi_from_h(uint32_t h) {
    if (h < 0x41560001u || h >= 0x41560001u + AVI_MAX_SLOTS) return 0;
    avi_slot *s = &g_avi[h - 0x41560001u];
    return s->used ? s : 0;
}
static uint32_t avi_handle(avi_slot *s) { return 0x41560001u + (uint32_t)(s - g_avi); }

NATIVE(avifil32, AVIFileInit, 0) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIFileInit()\n");
    return 0;
}
NATIVE(avifil32, AVIFileExit, 0) {
    for (int i = 0; i < AVI_MAX_SLOTS; i++) {
        if (g_avi[i].used) { avi_close_getframe(&g_avi[i]); g_avi[i].used = 0; }
    }
    return 0;
}
NATIVE(avifil32, AVIFileOpenA, 4) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIFileOpenA(%s)\n", a[1] ? (const char *)P(a[1]) : "(null)");
    if (!a[0] || !a[1]) return 0x80070057u;
    const char *wpath = P(a[1]);
    char hpath[1024];
    if (avi_resolve_path(wpath, hpath, sizeof hpath) != 0) {
        if (getenv("PE2_TRACE")) fprintf(stderr, "avi: OPEN(%s) -> not found\n", wpath);
        return 0x8004406bu;
    }
    avi_slot *s = 0;
    for (int i = 0; i < AVI_MAX_SLOTS; i++) if (!g_avi[i].used) { s = &g_avi[i]; break; }
    if (!s) return 0x80044067u;
    memset(s, 0, sizeof *s);
    s->used = 1; s->v_fd = -1; s->v_pid = -1; s->a_fd = -1; s->a_pid = -1;
    pthread_mutex_init(&s->aq_mu, 0);
    snprintf(s->path, sizeof s->path, "%s", hpath);
    if (avi_parse_header(s) != 0) {
        s->used = 0;
        if (getenv("PE2_TRACE")) fprintf(stderr, "avi: OPEN(%s) -> bad RIFF AVI\n", hpath);
        return 0x8004406du;
    }
    s->file_ref = 1;
    *(uint32_t *)P(a[0]) = avi_handle(s);
    if (getenv("PE2_TRACE")) {
        fprintf(stderr, "avi: OPEN(%s) -> h=%#x %ux%u len=%u rate=%u/%u streams=%u\n",
                hpath, avi_handle(s), s->width, s->height, s->length, s->rate, s->scale, s->streams);
    }
    return 0;
}
NATIVE(avifil32, AVIFileInfoA, 3) {
    avi_slot *s = avi_from_h(a[0]);
    if (!s || !a[1] || a[2] < 0x6cu) return 0x80070057u;
    uint8_t *fi = P(a[1]);
    memset(fi, 0, a[2]);
    *(uint32_t *)(fi + 0x00) = s->max_bps;
    *(uint32_t *)(fi + 0x04) = 0x10u; /* AVIFILEINFO_HASINDEX */
    *(uint32_t *)(fi + 0x08) = 0x10u; /* AVIFILECAPS_CANREAD */
    *(uint32_t *)(fi + 0x0c) = s->streams;
    *(uint32_t *)(fi + 0x10) = s->buf_sz;
    *(uint32_t *)(fi + 0x14) = s->width;
    *(uint32_t *)(fi + 0x18) = s->height;
    *(uint32_t *)(fi + 0x1c) = s->scale;
    *(uint32_t *)(fi + 0x20) = s->rate;
    *(uint32_t *)(fi + 0x24) = s->length;
    snprintf((char *)(fi + 0x2c), 64, "Microsoft AVI File");
    return 0;
}
NATIVE(avifil32, AVIFileGetStream, 4) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIFileGetStream(h=%#x, type=%08x, param=%u)\n", a[0], a[2], a[3]);
    avi_slot *s = avi_from_h(a[0]);
    if (!s || !a[1]) return 0x80070057u;
    if (a[2] != 0u && a[2] != 0x73646976u) return 0x80044065u; /* vids only */
    if (a[3] != 0u) return 0x80044065u;
    s->stream_ref++;
    *(uint32_t *)P(a[1]) = avi_handle(s);
    return 0;
}
NATIVE(avifil32, AVIStreamInfoA, 3) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIStreamInfoA(h=%#x, sz=%u)\n", a[0], a[2]);
    avi_slot *s = avi_from_h(a[0]);
    if (!s || !a[1] || a[2] < 0x8cu) return 0x80070057u;
    uint8_t *si = P(a[1]);
    memset(si, 0, a[2]);
    *(uint32_t *)(si + 0x00) = s->fcc_type;
    *(uint32_t *)(si + 0x04) = s->fcc_handler;
    *(uint32_t *)(si + 0x14) = s->scale;
    *(uint32_t *)(si + 0x18) = s->rate;
    *(uint32_t *)(si + 0x1c) = 0u; /* dwStart */
    *(uint32_t *)(si + 0x20) = s->length;
    *(uint32_t *)(si + 0x28) = s->buf_sz;
    *(uint32_t *)(si + 0x3c) = s->width;  /* rcFrame.right */
    *(uint32_t *)(si + 0x40) = s->height; /* rcFrame.bottom */
    snprintf((char *)(si + 0x4c), 64, "Video");
    return 0;
}
NATIVE(avifil32, AVIStreamGetFrameOpen, 2) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIStreamGetFrameOpen(h=%#x, lpbi=%#x)\n", a[0], a[1]);
    avi_slot *s = avi_from_h(a[0]);
    if (!s) return 0;
    avi_close_getframe(s);
    uint32_t bpp = 24u;
    if (a[1] > 1u) {
        uint16_t wb = *(uint16_t *)((uint8_t *)P(a[1]) + 14);
        if (wb == 16u || wb == 24u || wb == 32u) bpp = wb;
    }
    s->bpp = bpp;
    s->row_bytes = s->width * (bpp / 8u);
    s->stride = (s->row_bytes + 3u) & ~3u;
    uint32_t img_sz = s->stride * s->height;
    s->dib = lo_alloc(40u + img_sz, 1);
    if (!s->dib) return 0;
    s->dib_guest = A32(s->dib);
    s->raw_buf = malloc(s->row_bytes * s->height);
    if (!s->raw_buf || avi_open_vpipe(s) != 0) {
        avi_close_getframe(s);
        return 0;
    }
    *(uint32_t *)(s->dib + 0x00) = 40u;
    *(int32_t  *)(s->dib + 0x04) = (int32_t)s->width;
    *(int32_t  *)(s->dib + 0x08) = -(int32_t)s->height; /* top-down DIB */
    *(uint16_t *)(s->dib + 0x0c) = 1u;
    *(uint16_t *)(s->dib + 0x0e) = (uint16_t)bpp;
    *(uint32_t *)(s->dib + 0x10) = 0u; /* BI_RGB */
    *(uint32_t *)(s->dib + 0x14) = img_sz;
    s->gf_open = 1;
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: GetFrameOpen(h=%#x, bpp=%u) -> %#x\n", avi_handle(s), bpp, avi_handle(s));
    return avi_handle(s);
}
NATIVE(avifil32, AVIStreamGetFrame, 2) {
    avi_slot *s = avi_from_h(a[0]);
    int32_t pos = (int32_t)a[1];
    if (getenv("PE2_TRACE") && (pos == 0 || (pos % 30) == 0)) fprintf(stderr, "avi: AVIStreamGetFrame(h=%#x, pos=%d)\n", a[0], pos);
    if (!s || !s->gf_open || pos < 0 || (uint32_t)pos >= s->length) return 0;
    if (s->v_fd < 0 || pos < s->cur_frame) {
        if (avi_open_vpipe(s) != 0) return 0;
    }
    size_t fbytes = (size_t)s->row_bytes * s->height;
    while (s->cur_frame <= pos) {
        if (avi_read_exact(s->v_fd, s->raw_buf, fbytes) != 0) return 0;
        s->cur_frame++;
    }
    uint8_t *dst = s->dib + 40;
    if (s->stride == s->row_bytes) {
        memcpy(dst, s->raw_buf, fbytes);
    } else {
        for (uint32_t y = 0; y < s->height; y++) {
            memcpy(dst + y * s->stride, s->raw_buf + y * s->row_bytes, s->row_bytes);
        }
    }
    return s->dib_guest;
}
NATIVE(avifil32, AVIStreamBeginStreaming, 4) {
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: AVIStreamBeginStreaming(h=%#x, %d..%d, rate=%u)\n", a[0], (int32_t)a[1], (int32_t)a[2], a[3]);
    avi_slot *s = avi_from_h(a[0]);
    if (!s) return 0x80070057u;
    s->streaming = 1;
    avi_start_audio(s);
    if (getenv("PE2_TRACE")) fprintf(stderr, "avi: BeginStreaming(h=%#x, %d..%d)\n", avi_handle(s), (int32_t)a[1], (int32_t)a[2]);
    return 0;
}
NATIVE(avifil32, AVIStreamEndStreaming, 1) {
    avi_slot *s = avi_from_h(a[0]);
    if (!s) return 0;
    s->streaming = 0;
    avi_stop_audio(s);
    return 0;
}
NATIVE(avifil32, AVIStreamGetFrameClose, 1) {
    avi_slot *s = avi_from_h(a[0]);
    if (s) avi_close_getframe(s);
    return 0;
}
NATIVE(avifil32, AVIStreamRelease, 1) {
    avi_slot *s = avi_from_h(a[0]);
    if (!s) return 0;
    if (s->stream_ref > 0) s->stream_ref--;
    if (s->stream_ref == 0) avi_close_getframe(s);
    return (uint32_t)s->stream_ref;
}
NATIVE(avifil32, AVIFileRelease, 1) {
    avi_slot *s = avi_from_h(a[0]);
    if (!s) return 0;
    if (s->file_ref > 0) s->file_ref--;
    if (s->file_ref == 0) {
        avi_close_getframe(s);
        pthread_mutex_destroy(&s->aq_mu);
        s->used = 0;
        if (getenv("PE2_TRACE")) fprintf(stderr, "avi: RELEASE(h=%#x)\n", a[0]);
        return 0;
    }
    return (uint32_t)s->file_ref;
}
NATIVE(avifil32, AVIFileCreateStreamA, 3) { return 0x80004005; }
NATIVE(avifil32, AVIMakeCompressedStream, 4) { return 0x80004005; }
NATIVE(avifil32, AVISaveOptions, 5) { return 0; }
NATIVE(avifil32, AVIStreamSetFormat, 4) { return 0x80004005; }
NATIVE(avifil32, AVIStreamWrite, 8) { return 0x80004005; }

/* ---------------- DirectShow CLSID_AMMultiMediaStream (49c47ce5) ---------------- */
extern uint32_t pe2_ddraw_create_offscreen(uint32_t dd_guest, int w, int h, int *out_bpp, uint8_t **out_px, int *out_pitch);
extern void pe2_ddraw_surf_addref(uint32_t surf_guest);

#define AMMS_MAX_SLOTS 4
typedef struct {
    int used, ref, running, eof;
    uint32_t dd_guest, ddsurf_guest;
    uint8_t *surf_px;
    int surf_pitch;
    int32_t volume_db;
    uint64_t start_ms;
    avi_slot avi;
} amms_obj;
typedef struct { uint32_t vtbl, ref, idx, pad; } amms_com;
static amms_obj g_amms[AMMS_MAX_SLOTS];

static const char *const AMMS_M[] = {
    "QueryInterface", "AddRef", "Release", "GetInformation", "GetMediaStream",
    "EnumMediaStreams", "GetState", "SetState", "GetTime", "GetDuration",
    "Seek", "GetEndOfStreamEventHandle", "Initialize", "GetFilterGraph",
    "SetFilterGraph", "AddMediaStream", "OpenFile", "OpenMoniker"
};
static const char *const IAMGB_M[] = {
    "QueryInterface", "AddRef", "Release"
};
static const char *const IAMBA_M[] = {
    "QueryInterface", "AddRef", "Release",
    "GetTypeInfoCount", "GetTypeInfo", "GetIDsOfNames", "Invoke",
    "put_Volume", "get_Volume"
};
static const char *const DDMS_M[] = {
    "QueryInterface", "AddRef", "Release",
    "GetMultiMediaStream", "GetInformation", "SetSameFormat", "AllocateSample",
    "CreateSharedSample", "SendEndOfStream", "GetFormat", "SetFormat",
    "GetDirectDraw", "SetDirectDraw", "CreateSample", "GetTimePerFrame"
};
static const char *const DDSS_M[] = {
    "QueryInterface", "AddRef", "Release",
    "GetMediaStream", "GetSampleTimes", "SetSampleTimes",
    "Update", "CompletionStatus", "GetSurface"
};
static uint32_t g_amms_vt, g_iamgb_vt, g_iamba_vt, g_ddms_vt, g_ddss_vt;

static void amms_init_vts(void) {
    if (g_amms_vt) return;
    g_amms_vt  = com_vtable("IAMMultiMediaStream", AMMS_M, 18);
    g_iamgb_vt = com_vtable("IAMGraphBuilder", IAMGB_M, 3);
    g_iamba_vt = com_vtable("IAMBasicAudio", IAMBA_M, 9);
    g_ddms_vt  = com_vtable("IDirectDrawMediaStream", DDMS_M, 15);
    g_ddss_vt  = com_vtable("IDirectDrawStreamSample", DDSS_M, 9);
}
static uint64_t amms_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}
static amms_obj *amms_of(uint32_t guest) {
    if (!guest) return 0;
    amms_com *c = P(guest);
    if (c->idx >= AMMS_MAX_SLOTS || !g_amms[c->idx].used) return 0;
    return &g_amms[c->idx];
}
static uint32_t amms_wrap(uint32_t vt, amms_obj *o) {
    amms_com *c = com_new(vt, sizeof *c);
    c->idx = (uint32_t)(o - g_amms);
    return A32(c);
}
static void amms_apply_volume(amms_obj *o) {
    pthread_mutex_lock(&o->avi.aq_mu);
    AudioQueueRef q = o->avi.aq;
    if (q) {
        float gain = (o->volume_db <= -10000) ? 0.0f : (o->volume_db >= 0) ? 1.0f : powf(10.0f, (float)o->volume_db / 2000.0f);
        AudioQueueSetParameter(q, kAudioQueueParam_Volume, gain);
    }
    pthread_mutex_unlock(&o->avi.aq_mu);
}
static void amms_copy_frame(amms_obj *o) {
    if (!o->surf_px || !o->avi.raw_buf) return;
    for (uint32_t y = 0; y < o->avi.height; y++) {
        memcpy(o->surf_px + (size_t)y * (size_t)o->surf_pitch, o->avi.raw_buf + (size_t)y * (size_t)o->avi.row_bytes, o->avi.row_bytes);
    }
}
static uint32_t amms_addref_obj(amms_obj *o) { return o ? (uint32_t)++o->ref : 0; }
static uint32_t amms_release_obj(amms_obj *o) {
    if (!o) return 0;
    if (o->ref > 0) o->ref--;
    if (o->ref == 0) {
        o->running = 0;
        avi_stop_audio(&o->avi);
        avi_reap_pid(&o->avi.v_pid, &o->avi.v_fd);
        if (o->avi.raw_buf) { free(o->avi.raw_buf); o->avi.raw_buf = 0; }
        pthread_mutex_destroy(&o->avi.aq_mu);
        if (getenv("PE2_TRACE")) fprintf(stderr, "amms: Release -> freed (%s)\n", o->avi.path);
        o->used = 0;
        return 0;
    }
    return (uint32_t)o->ref;
}
static uint32_t amms_create(void) {
    amms_init_vts();
    amms_obj *o = 0;
    for (int i = 0; i < AMMS_MAX_SLOTS; i++) if (!g_amms[i].used) { o = &g_amms[i]; break; }
    if (!o) return 0;
    memset(o, 0, sizeof *o);
    o->used = 1;
    o->ref = 1;
    o->avi.used = 1;
    o->avi.v_fd = -1; o->avi.v_pid = -1;
    o->avi.a_fd = -1; o->avi.a_pid = -1;
    pthread_mutex_init(&o->avi.aq_mu, 0);
    if (getenv("PE2_TRACE")) fprintf(stderr, "amms: CoCreateInstance(CLSID_AMMultiMediaStream) -> slot %d\n", (int)(o - g_amms));
    return amms_wrap(g_amms_vt, o);
}

/* IAMMultiMediaStream */
COM(IAMMultiMediaStream, QueryInterface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = a[0];
    return 0;
}
COM(IAMMultiMediaStream, AddRef, 1) { return amms_addref_obj(amms_of(a[0])); }
COM(IAMMultiMediaStream, Release, 1) { return amms_release_obj(amms_of(a[0])); }
COM(IAMMultiMediaStream, GetInformation, 3) {
    if (a[1]) *(uint32_t *)P(a[1]) = 0;
    if (a[2]) *(uint32_t *)P(a[2]) = 0;
    return 0;
}
COM(IAMMultiMediaStream, GetMediaStream, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = amms_wrap(g_ddms_vt, o);
    return 0;
}
COM(IAMMultiMediaStream, EnumMediaStreams, 3) { return 0x80004001u; }
COM(IAMMultiMediaStream, GetState, 2) {
    amms_obj *o = amms_of(a[0]);
    if (o && a[1]) *(uint32_t *)P(a[1]) = (uint32_t)o->running;
    return 0;
}
COM(IAMMultiMediaStream, SetState, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (getenv("PE2_TRACE")) fprintf(stderr, "amms: SetState(%u)\n", a[1]);
    if (a[1] == 1u) {
        o->running = 1;
        o->eof = 0;
        o->start_ms = amms_now_ms();
        avi_start_audio(&o->avi);
        amms_apply_volume(o);
    } else if (a[1] == 0u) {
        o->running = 0;
        avi_stop_audio(&o->avi);
    }
    return 0;
}
COM(IAMMultiMediaStream, GetTime, 2) { if (a[1]) *(uint64_t *)P(a[1]) = 0; return 0; }
COM(IAMMultiMediaStream, GetDuration, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    uint64_t dur = o->avi.rate ? ((uint64_t)o->avi.length * o->avi.scale * 10000000ULL / o->avi.rate) : 0;
    *(uint64_t *)P(a[1]) = dur;
    return 0;
}
COM(IAMMultiMediaStream, Seek, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (getenv("PE2_TRACE")) fprintf(stderr, "amms: Seek(%u, %u)\n", a[1], a[2]);
    o->eof = 0;
    o->start_ms = amms_now_ms();
    if (o->avi.path[0] && o->avi.raw_buf) avi_open_vpipe(&o->avi);
    if (o->running) {
        avi_stop_audio(&o->avi);
        avi_start_audio(&o->avi);
        amms_apply_volume(o);
    }
    return 0;
}
COM(IAMMultiMediaStream, GetEndOfStreamEventHandle, 2) { if (a[1]) *(uint32_t *)P(a[1]) = 0; return 0; }
COM(IAMMultiMediaStream, Initialize, 4) { return 0; }
COM(IAMMultiMediaStream, GetFilterGraph, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[1]) = amms_wrap(g_iamgb_vt, o);
    return 0;
}
COM(IAMMultiMediaStream, SetFilterGraph, 2) { return 0; }
COM(IAMMultiMediaStream, AddMediaStream, 5) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (a[1]) o->dd_guest = a[1];
    if (a[4]) {
        amms_addref_obj(o);
        *(uint32_t *)P(a[4]) = amms_wrap(g_ddms_vt, o);
    }
    return 0;
}
COM(IAMMultiMediaStream, OpenFile, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    char *wname = w2u(P(a[1]));
    if (!wname) return 0x8007000eu;
    if (avi_resolve_path(wname, o->avi.path, sizeof o->avi.path) != 0) {
        if (getenv("PE2_TRACE")) fprintf(stderr, "amms: OpenFile(%s) -> not found\n", wname);
        free(wname);
        return 0x80070002u;
    }
    free(wname);
    if (avi_parse_header(&o->avi) != 0) {
        if (getenv("PE2_TRACE")) fprintf(stderr, "amms: OpenFile(%s) -> invalid AVI\n", o->avi.path);
        return 0x80040218u;
    }
    if (getenv("PE2_TRACE")) {
        fprintf(stderr, "amms: OpenFile(%s) -> %ux%u len=%u rate=%u/%u\n",
                o->avi.path, o->avi.width, o->avi.height, o->avi.length, o->avi.rate, o->avi.scale);
    }
    return 0;
}
COM(IAMMultiMediaStream, OpenMoniker, 4) { return 0x80004001u; }

/* IAMGraphBuilder -> hands out IAMBasicAudio via QueryInterface */
COM(IAMGraphBuilder, QueryInterface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = amms_wrap(g_iamba_vt, o);
    return 0;
}
COM(IAMGraphBuilder, AddRef, 1) { return amms_addref_obj(amms_of(a[0])); }
COM(IAMGraphBuilder, Release, 1) { return amms_release_obj(amms_of(a[0])); }

/* IAMBasicAudio */
COM(IAMBasicAudio, QueryInterface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = a[0];
    return 0;
}
COM(IAMBasicAudio, AddRef, 1) { return amms_addref_obj(amms_of(a[0])); }
COM(IAMBasicAudio, Release, 1) { return amms_release_obj(amms_of(a[0])); }
COM(IAMBasicAudio, GetTypeInfoCount, 2) { if (a[1]) *(uint32_t *)P(a[1]) = 0; return 0x80004001u; }
COM(IAMBasicAudio, GetTypeInfo, 4) { return 0x80004001u; }
COM(IAMBasicAudio, GetIDsOfNames, 6) { return 0x80004001u; }
COM(IAMBasicAudio, Invoke, 9) { return 0x80004001u; }
COM(IAMBasicAudio, put_Volume, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    o->volume_db = (int32_t)a[1];
    amms_apply_volume(o);
    return 0;
}
COM(IAMBasicAudio, get_Volume, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    *(int32_t *)P(a[1]) = o->volume_db;
    return 0;
}

/* IDirectDrawMediaStream */
COM(IDirectDrawMediaStream, QueryInterface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = a[0];
    return 0;
}
COM(IDirectDrawMediaStream, AddRef, 1) { return amms_addref_obj(amms_of(a[0])); }
COM(IDirectDrawMediaStream, Release, 1) { return amms_release_obj(amms_of(a[0])); }
COM(IDirectDrawMediaStream, GetMultiMediaStream, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[1]) = amms_wrap(g_amms_vt, o);
    return 0;
}
COM(IDirectDrawMediaStream, GetInformation, 3) { return 0; }
COM(IDirectDrawMediaStream, SetSameFormat, 3) { return 0; }
COM(IDirectDrawMediaStream, AllocateSample, 3) { return 0x80004001u; }
COM(IDirectDrawMediaStream, CreateSharedSample, 4) { return 0x80004001u; }
COM(IDirectDrawMediaStream, SendEndOfStream, 2) { return 0; }
COM(IDirectDrawMediaStream, GetFormat, 6) { return 0; }
COM(IDirectDrawMediaStream, SetFormat, 3) { return 0; }
COM(IDirectDrawMediaStream, GetDirectDraw, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    *(uint32_t *)P(a[1]) = o->dd_guest;
    return 0;
}
COM(IDirectDrawMediaStream, SetDirectDraw, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (a[1]) o->dd_guest = a[1];
    return 0;
}
COM(IDirectDrawMediaStream, CreateSample, 5) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[4]) return 0x80070057u;
    int bpp = 16;
    o->ddsurf_guest = pe2_ddraw_create_offscreen(o->dd_guest, (int)o->avi.width, (int)o->avi.height, &bpp, &o->surf_px, &o->surf_pitch);
    if (!o->ddsurf_guest) return 0x80004005u;
    o->avi.bpp = (uint32_t)bpp;
    o->avi.row_bytes = o->avi.width * (o->avi.bpp / 8u);
    if (o->avi.raw_buf) free(o->avi.raw_buf);
    o->avi.raw_buf = malloc((size_t)o->avi.row_bytes * o->avi.height);
    if (!o->avi.raw_buf || avi_open_vpipe(&o->avi) != 0) return 0x80004005u;
    if (avi_read_exact(o->avi.v_fd, o->avi.raw_buf, (size_t)o->avi.row_bytes * o->avi.height) == 0) {
        o->avi.cur_frame = 1;
        amms_copy_frame(o);
    }
    amms_addref_obj(o);
    *(uint32_t *)P(a[4]) = amms_wrap(g_ddss_vt, o);
    if (getenv("PE2_TRACE")) {
        fprintf(stderr, "amms: CreateSample(%ux%u %dbpp pitch=%d surf=%#x)\n",
                o->avi.width, o->avi.height, bpp, o->surf_pitch, o->ddsurf_guest);
    }
    return 0;
}
COM(IDirectDrawMediaStream, GetTimePerFrame, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    uint64_t tpf = o->avi.rate ? ((uint64_t)o->avi.scale * 10000000ULL / o->avi.rate) : 666666ULL;
    *(uint64_t *)P(a[1]) = tpf;
    return 0;
}

/* IDirectDrawStreamSample */
COM(IDirectDrawStreamSample, QueryInterface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[2]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[2]) = a[0];
    return 0;
}
COM(IDirectDrawStreamSample, AddRef, 1) { return amms_addref_obj(amms_of(a[0])); }
COM(IDirectDrawStreamSample, Release, 1) { return amms_release_obj(amms_of(a[0])); }
COM(IDirectDrawStreamSample, GetMediaStream, 2) {
    amms_obj *o = amms_of(a[0]);
    if (!o || !a[1]) return 0x80070057u;
    amms_addref_obj(o);
    *(uint32_t *)P(a[1]) = amms_wrap(g_ddms_vt, o);
    return 0;
}
COM(IDirectDrawStreamSample, GetSampleTimes, 4) { return 0; }
COM(IDirectDrawStreamSample, SetSampleTimes, 3) { return 0; }
COM(IDirectDrawStreamSample, Update, 5) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (o->eof) return 0x00040003u;
    uint64_t elapsed = o->running ? (amms_now_ms() - o->start_ms) : 0;
    uint32_t target = (o->avi.scale && o->avi.rate) ? (uint32_t)((elapsed * o->avi.rate) / ((uint64_t)o->avi.scale * 1000ULL)) : 0;
    if (target >= o->avi.length) {
        o->eof = 1;
        avi_stop_audio(&o->avi);
        return 0x00040003u;
    }
    size_t fbytes = (size_t)o->avi.row_bytes * o->avi.height;
    while (o->avi.cur_frame <= (int32_t)target) {
        if (avi_read_exact(o->avi.v_fd, o->avi.raw_buf, fbytes) != 0) {
            o->eof = 1;
            avi_stop_audio(&o->avi);
            return 0x00040003u;
        }
        o->avi.cur_frame++;
        amms_copy_frame(o);
    }
    return 0;
}
COM(IDirectDrawStreamSample, CompletionStatus, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    return o->eof ? 0x00040003u : 0u;
}
COM(IDirectDrawStreamSample, GetSurface, 3) {
    amms_obj *o = amms_of(a[0]);
    if (!o) return 0x80070057u;
    if (a[1]) {
        pe2_ddraw_surf_addref(o->ddsurf_guest);
        *(uint32_t *)P(a[1]) = o->ddsurf_guest;
    }
    if (a[2]) {
        int32_t *rc = P(a[2]);
        rc[0] = 0; rc[1] = 0;
        rc[2] = (int32_t)o->avi.width;
        rc[3] = (int32_t)o->avi.height;
    }
    return 0;
}
NATIVE(advapi32, OpenProcessToken, 3) { *(uint32_t *)P(a[2]) = 0x00070000; return 1; }
NATIVE(advapi32, LookupPrivilegeValueA, 3) { memset(P(a[2]), 0, 8); return 1; }
NATIVE(advapi32, AdjustTokenPrivileges, 6) { return 1; }
NATIVE(dbghelp, EnumerateLoadedModules, 3) { return 1; }

/* dwmapi, for games too (not only the full window layer): a game that loads dwmapi.dll by name gets it */
/* desktop composition is off */
NATIVE(dwmapi, DwmIsCompositionEnabled, 1) { if (a[0]) *(uint32_t *)P(a[0]) = 0; return 0; }
NATIVE(dwmapi, DwmSetWindowAttribute, 4) { return 0x80263001; }   /* DWM_E_COMPOSITIONDISABLED */
NATIVE(dwmapi, DwmGetWindowAttribute, 4) { return 0x80263001; }
NATIVE(dwmapi, DwmGetColorizationColor, 2) { return 0x80263001; }
NATIVE(dwmapi, DwmExtendFrameIntoClientArea, 2) { return 0x80263001; }
NATIVE(dwmapi, DwmDefWindowProc, 5) { if (a[4]) *(uint32_t *)P(a[4]) = 0; return 0; }
NATIVE(dwmapi, DwmFlush, 0) { return 0; }
NATIVE(dwmapi, DwmEnableMMCSS, 1) { return 0; }   /* games ask for it by name and call it unchecked */
