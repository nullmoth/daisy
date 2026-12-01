/* IDirect3D9: the adapter object. Reports a Shader Model 3 class card (shaped like a 2005 GeForce 7800) backed by
   the Mac's Metal device. Device creation lives in d3d9_device.m. */
#import <Metal/Metal.h>
#import <CoreGraphics/CoreGraphics.h>
#include "pe2.h"
#include <stdio.h>
#include <stdlib.h>

#define D3D_OK 0
#define D3DERR_NOTAVAILABLE 0x8876086Au
#define D3DERR_INVALIDCALL 0x8876086Cu
static int tr(void) { static int t = -1; if (t < 0) t = getenv("PE2_TRACE_D3D") != 0; return t; }

static const char *D3D9_M[] = {"QueryInterface", "AddRef", "Release", "RegisterSoftwareDevice", "GetAdapterCount",
    "GetAdapterIdentifier", "GetAdapterModeCount", "EnumAdapterModes", "GetAdapterDisplayMode", "CheckDeviceType",
    "CheckDeviceFormat", "CheckDeviceMultiSampleType", "CheckDepthStencilMatch", "CheckDeviceFormatConversion",
    "GetDeviceCaps", "GetAdapterMonitor", "CreateDevice"};
static uint32_t g_d3d_vt;
uint32_t pe2_d3d9_obj;
NATIVE(d3d9, Direct3DCreate9, 1) {
    if (!g_d3d_vt) g_d3d_vt = com_vtable("IDirect3D9", D3D9_M, 17);
    if (!MTLCreateSystemDefaultDevice()) { fprintf(stderr, "pe2: no Metal device\n"); return 0; }
    pe2_d3d9_obj = LO32(com_new(g_d3d_vt, 16));
    return pe2_d3d9_obj;
}
COM(IDirect3D9, QueryInterface, 3) { return 0x80004002; }
COM(IDirect3D9, AddRef, 1) { return ++((uint32_t *)P(a[0]))[CO_REF]; }
COM(IDirect3D9, Release, 1) { return --((uint32_t *)P(a[0]))[CO_REF]; }
COM(IDirect3D9, GetAdapterCount, 1) { return 1; }
COM(IDirect3D9, GetAdapterIdentifier, 4) {
    uint8_t *id = P(a[3]); memset(id, 0, 1100);
    /* The fastest card of the Direct3D 9 era, so a game's own hardware table (which knows nothing newer: an unknown
       card gets its lowest settings) offers its highest detail on a Mac GPU that outruns it many times over. */
    strcpy((char *)id, "nv4_disp.dll"); strcpy((char *)id + 512, "NVIDIA GeForce 8800 GTX"); strcpy((char *)id + 1024, "\\\\.\\DISPLAY1");
    /* DriverVersion 6.14.11.6921 (ForceWare 169.21): LowPart = 11 << 16 | 6921, HighPart = 6 << 16 | 14.
       A demo asks for at least the 77.30 driver it shipped with and shows an "update your driver" box below that. */
    uint32_t *v = (uint32_t *)(id + 1056); v[0] = (11u << 16) | 6921; v[1] = (6u << 16) | 14;
    v[2] = 0x10de; v[3] = 0x0191; v[4] = 0; v[5] = 0xa2;
    return D3D_OK;
}
#include "modes.h"
static const uint32_t MODES[][2] = {{640,480},{800,600},{1024,768},{1152,864},{1280,720},{1280,768},{1280,800},{1280,960},
                                    {1280,1024},{1360,768},{1440,900},{1600,900},{1600,1200},{1680,1050},{1920,1080}};
/* PE2_ALL_MODES=1: the long list. Modes offered to the program: the list above, every resolution the Mac's main display has (its own mode list, in
   pixels and in points), its current size, and common large resolutions up to its pixel size. C&C 3 checks the
   resolution in its settings against this list and, for one it does not find, falls back to a degraded rendering path
   in which units and buildings are not drawn: with only the sizes up to 1920x1080 and the display's current one listed,
   2560x1600 on a MacBook Air (whose display runs at 2880x1800 pixels) or 3840x2160 on a MacBook Pro showed the map
   with no units. A larger mode than the display is scaled down, so modes stop at its pixel size. */
static uint32_t g_modes[128][2]; static uint32_t g_nmodes;
static const uint32_t BIG[][2] = {{1920,1200},{2048,1152},{2048,1280},{2304,1440},{2560,1080},{2560,1440},{2560,1600},{2880,1800},
                                   {3008,1692},{3024,1964},{3200,1800},{3200,2000},{3440,1440},{3456,2234},{3840,1600},{3840,2160},
                                   {3840,2400},{4096,2304},{4480,2520},{5120,2160},{5120,2880},{6016,3384}};
static void modes_init(void) {
    if (g_nmodes) return;
    if (!getenv("PE2_ALL_MODES")) {     /* full, half and third of the screen's real pixels (modes.h) */
        CGDisplayModeRef cm = CGDisplayCopyDisplayMode(CGMainDisplayID());
        uint32_t pw = cm ? (uint32_t)CGDisplayModeGetPixelWidth(cm) : 0, ph = cm ? (uint32_t)CGDisplayModeGetPixelHeight(cm) : 0;
        if (cm) CGDisplayModeRelease(cm);
        if (!pw || !ph) { CGRect b = CGDisplayBounds(CGMainDisplayID()); pw = (uint32_t)b.size.width; ph = (uint32_t)b.size.height; }
        uint32_t m[3][2]; g_nmodes = pe2_screen_modes(pw, ph, m);
        for (uint32_t i = 0; i < g_nmodes; i++) { g_modes[i][0] = m[i][0]; g_modes[i][1] = m[i][1]; }
        if (g_nmodes) {
            if (getenv("PE2_TRACE")) { fprintf(stderr, "d3d: %u display modes offered:", g_nmodes); for (uint32_t i = 0; i < g_nmodes; i++) fprintf(stderr, " %ux%u", g_modes[i][0], g_modes[i][1]); fprintf(stderr, "\n"); }
            return;
        }
    }
    CGDirectDisplayID dpy = CGMainDisplayID(); CGRect b = CGDisplayBounds(dpy);
    uint32_t pw = (uint32_t)b.size.width, ph = (uint32_t)b.size.height;
    uint32_t all[1024][2], n = 0;
    #define ADD(w, h) do { uint32_t w_ = (w), h_ = (h); if (w_ && h_ && n < 1024) { all[n][0] = w_; all[n][1] = h_; n++; } } while (0)
    for (size_t i = 0; i < sizeof MODES / sizeof *MODES; i++) ADD(MODES[i][0], MODES[i][1]);
    CGDisplayModeRef dm = CGDisplayCopyDisplayMode(dpy);
    if (dm) { uint32_t w = (uint32_t)CGDisplayModeGetPixelWidth(dm), h = (uint32_t)CGDisplayModeGetPixelHeight(dm); ADD(w, h); if (w > pw) pw = w; if (h > ph) ph = h; CGDisplayModeRelease(dm); }
    ADD((uint32_t)b.size.width, (uint32_t)b.size.height);
    NSDictionary *opt = @{(id)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    CFArrayRef ms = CGDisplayCopyAllDisplayModes(dpy, (__bridge CFDictionaryRef)opt);
    if (ms) { for (CFIndex i = 0; i < CFArrayGetCount(ms); i++) { CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(ms, i);
        uint32_t w = (uint32_t)CGDisplayModeGetPixelWidth(m), h = (uint32_t)CGDisplayModeGetPixelHeight(m); ADD(w, h); ADD((uint32_t)CGDisplayModeGetWidth(m), (uint32_t)CGDisplayModeGetHeight(m));
        if (w > pw) pw = w; if (h > ph) ph = h; } CFRelease(ms); }
    for (size_t i = 0; i < sizeof BIG / sizeof *BIG; i++) if (BIG[i][0] <= pw && BIG[i][1] <= ph) ADD(BIG[i][0], BIG[i][1]);
    #undef ADD
    for (uint32_t i = 0; i < n; i++) for (uint32_t j = i + 1; j < n; j++)
        if (all[j][0] < all[i][0] || (all[j][0] == all[i][0] && all[j][1] < all[i][1])) { uint32_t t0 = all[i][0], t1 = all[i][1]; all[i][0] = all[j][0]; all[i][1] = all[j][1]; all[j][0] = t0; all[j][1] = t1; }
    for (uint32_t i = 0; i < n && g_nmodes < 128; i++)
        if (all[i][0] >= 640 && all[i][1] >= 480 && (!g_nmodes || all[i][0] != g_modes[g_nmodes - 1][0] || all[i][1] != g_modes[g_nmodes - 1][1])) { g_modes[g_nmodes][0] = all[i][0]; g_modes[g_nmodes][1] = all[i][1]; g_nmodes++; }
    if (getenv("PE2_TRACE")) { fprintf(stderr, "d3d: %u display modes offered:", g_nmodes); for (uint32_t i = 0; i < g_nmodes; i++) fprintf(stderr, " %ux%u", g_modes[i][0], g_modes[i][1]); fprintf(stderr, "\n"); }
}
COM(IDirect3D9, GetAdapterModeCount, 3) { modes_init(); return a[2] == 22 || a[2] == 23 ? g_nmodes : 0; }
COM(IDirect3D9, EnumAdapterModes, 5) {
    modes_init(); if (a[3] >= g_nmodes) return D3DERR_INVALIDCALL;
    uint32_t *m = P(a[4]); m[0] = g_modes[a[3]][0]; m[1] = g_modes[a[3]][1]; m[2] = 60; m[3] = a[2]; return D3D_OK;
}
/* The display's current mode, as Windows reports it: an exclusive-fullscreen device's mode while there is one (the
   display was switched to it), otherwise the display's own pixels (a Retina screen's native size; its size in points
   is what the system draws at, not a mode). A game offers resolutions up to this one and may size full-screen
   effect textures from it: the size in points made it drop native resolution and place such effects off. */
COM(IDirect3D9, GetAdapterDisplayMode, 3) {
    uint32_t *m = P(a[2]); m[2] = 60; m[3] = 22;
    extern int pe2_d3d_fullscreen_mode(uint32_t *w, uint32_t *h);
    if (pe2_d3d_fullscreen_mode(&m[0], &m[1])) return D3D_OK;
    CGDirectDisplayID dpy = CGMainDisplayID(); CGDisplayModeRef dm = CGDisplayCopyDisplayMode(dpy);
    if (dm) { m[0] = (uint32_t)CGDisplayModeGetPixelWidth(dm); m[1] = (uint32_t)CGDisplayModeGetPixelHeight(dm); CGDisplayModeRelease(dm); }
    else { CGRect b = CGDisplayBounds(dpy); m[0] = b.size.width; m[1] = b.size.height; }
    return D3D_OK;
}
COM(IDirect3D9, CheckDeviceType, 6) { return D3D_OK; }
static int fmt_ok(uint32_t f) {
    switch (f) {
    case 20: case 21: case 22: case 23: case 24: case 25: case 26: case 28: case 31: case 32: case 34: case 36:
    case 50: case 51: case 60: case 63: case 70: case 71: case 75: case 77: case 80: case 101: case 102:
    case 111: case 112: case 113: case 114: case 115: case 116:
    case 0x31545844: case 0x32545844: case 0x33545844: case 0x34545844: case 0x35545844:   /* DXT1-5 */
        return 1;
    default: return 0;
    }
}
COM(IDirect3D9, CheckDeviceFormat, 7) {
    uint32_t r = fmt_ok(a[6]) ? D3D_OK : D3DERR_NOTAVAILABLE;
    if (tr()) fprintf(stderr, "d3d: CheckDeviceFormat usage %#x rtype %u fmt %#x -> %s\n", a[4], a[5], a[6], r ? "no" : "ok");
    return r;
}
/* (this, adapter, devtype, format, windowed, type, pQualityLevels) */
/* NONMASKABLE (quality 0-3), 2x and 4x are offered and served with FXAA at present (d3d9_post.m): surfaces stay single-sample, so a game's
   anti-aliasing option smooths edges without multisampled targets (d3d9_device.m aa_wanted) */
int pe2_d3d_ms_queried;   /* the game checked for multisampling: its own anti-aliasing option decides (d3d_aa_choice) */
COM(IDirect3D9, CheckDeviceMultiSampleType, 7) {
    if (a[5]) pe2_d3d_ms_queried = 1;
    /* type 1 (NONMASKABLE) is what C&C 3 asks for, with a quality level it chooses from the count given here */
    if (a[6]) *(uint32_t *)P(a[6]) = a[5] == 1 ? 4 : 1;
    uint32_t r = a[5] <= 2 || a[5] == 4 ? D3D_OK : D3DERR_NOTAVAILABLE;
    if (getenv("PE2_TRACE")) fprintf(stderr, "d3d: CheckDeviceMultiSampleType format %#x windowed %u type %u -> %s\n", a[3], a[4], a[5], r ? "no" : "ok");
    return r;
}
COM(IDirect3D9, CheckDepthStencilMatch, 6) { return D3D_OK; }
COM(IDirect3D9, CheckDeviceFormatConversion, 5) { return D3D_OK; }
void pe2_d3d_caps(uint32_t *c) {
    memset(c, 0, 304);
    float f;
    c[0] = 1; c[2] = 0x20000; c[3] = 0x60020000; c[4] = 0x320; c[5] = 0x80000001; c[6] = 1;
    c[7] = 0x1BBFF0; c[8] = 0x1FCFF2; c[9] = 0xF732191; c[10] = 0xFF; c[11] = 0x3FFF; c[12] = 0x3FFF; c[13] = 0xFF;
    c[14] = 0x84208; c[15] = 0x1EC05; c[16] = 0x7030700; c[17] = 0x7030700; c[18] = 0x3030300; c[19] = 0x3F; c[20] = 0x3F;
    c[21] = 0x1F; c[22] = 4096; c[23] = 4096; c[24] = 512; c[25] = 8192; c[26] = 4096; c[27] = 16;
    f = 1e10f; memcpy(&c[28], &f, 4); f = -1e8f; memcpy(&c[29], &f, 4); memcpy(&c[30], &f, 4); f = 1e8f; memcpy(&c[31], &f, 4); memcpy(&c[32], &f, 4);
    c[34] = 0x1FF; c[35] = 0x100008; c[36] = 0x3FFFFFF; c[37] = 8; c[38] = 8; c[39] = 0x17B; c[40] = 8; c[41] = 6; c[42] = 4;
    f = 8192.0f; memcpy(&c[44], &f, 4); c[45] = 0xFFFFF; c[46] = 0xFFFFF; c[47] = 16; c[48] = 255;
    c[49] = 0xFFFE0300; c[50] = 256; c[51] = 0xFFFF0300; f = 65504.0f; memcpy(&c[52], &f, 4); c[53] = 0x51;
    c[58] = 1; c[59] = 0x30F; c[60] = 4; c[61] = 0x03000300;
    c[62] = 1; c[63] = 24; c[64] = 32; c[65] = 4;                 /* VS20Caps */
    c[66] = 0x1F; c[67] = 24; c[68] = 32; c[69] = 4; c[70] = 512; /* PS20Caps */
    c[71] = 0x01000100; c[72] = 65535; c[73] = 65535; c[74] = 512; c[75] = 512;
}
COM(IDirect3D9, GetDeviceCaps, 4) { pe2_d3d_caps(P(a[3])); ((uint32_t *)P(a[3]))[0] = a[2]; return D3D_OK; }
COM(IDirect3D9, GetAdapterMonitor, 2) { return 0x00050000; }
