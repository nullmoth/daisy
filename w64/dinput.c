/* DirectInput 8 for 64-bit programs: the system keyboard and mouse, read from the window layer's key state. No game
   controllers are listed. The method tables follow the IDirectInput8 / IDirectInputDevice8 layouts (W and A are the same). */
#include "w64.h"
#include "d9/keynames.h"
#include <stdlib.h>
#include <string.h>
#define H WINAPI64
void *w64_native_fn(const char *, const char *);

typedef struct { void **vt; uint32_t ref; int kind; } dobj;   /* kind: 0 = the DirectInput object, 1 = keyboard, 2 = mouse */
static H uint32_t ok(void) { return 0; }
static H uint32_t notimpl(void) { return 0x80004001u; }
static H uint32_t qi(dobj *o, const void *iid, void **out) { o->ref++; *out = o; return 0; }
static H uint32_t addref(dobj *o) { return ++o->ref; }
static H uint32_t release(dobj *o) { uint32_t r = --o->ref; if (!r) free(o); return r; }

static int16_t key(int vk) { static H int16_t (*f)(int); if (!f) f = w64_native_fn("USER32.dll", "GetAsyncKeyState"); return f ? f(vk) : 0; }
static uint32_t vsc(uint32_t vk) { static H uint32_t (*f)(uint32_t, uint32_t); if (!f) f = w64_native_fn("USER32.dll", "MapVirtualKeyW"); return f ? f(vk, 0) : 0; }

/* IDirectInputDevice8 */
static H uint32_t caps(dobj *d, uint32_t *c) { if (!c) return 0x80070057u; uint32_t n = c[0]; memset(c + 1, 0, n > 4 ? n - 4 : 0);
    c[1] = 5; c[2] = d->kind == 1 ? 0x13 : 0x12; c[3] = d->kind == 2 ? 3 : 0; c[4] = d->kind == 1 ? 128 : 4; return 0; }
static H uint32_t state(dobj *d, uint32_t n, uint8_t *o) {
    memset(o, 0, n);
    if (d->kind == 1) { for (int vk = 1; vk < 256; vk++) if (key(vk) & 0x8000) { uint32_t s = vsc(vk); if (s && s < n) o[s] = 0x80; } return 0; }
    if (d->kind == 2 && n >= 16) { o[12] = key(1) & 0x8000 ? 0x80 : 0; o[13] = key(2) & 0x8000 ? 0x80 : 0; o[14] = key(4) & 0x8000 ? 0x80 : 0; return 0; }   /* DIMOUSESTATE: no motion yet */
    return 0; }
static H uint32_t data(dobj *d, uint32_t sz, void *o, uint32_t *n, uint32_t f) { if (n) *n = 0; return 0; }   /* nothing buffered */
static H uint32_t info(dobj *d, uint32_t *i) { if (i && i[0] > 4) memset(i + 1, 0, i[0] - 4); return 0; }
static H uint32_t poll(dobj *d) { return 1; }   /* DI_NOEFFECT */
/* key names (C&C-style tooltips "Repair (R)"): GetObjectInfo fills DIDEVICEOBJECTINSTANCE A or W by its size,
   DIPROP_KEYNAME (MAKEDIPROP(20)) a DIPROPSTRING; the object is a scan code (DIPH_BYOFFSET) or an instance (DIPH_BYID) */
static int dik_of(dobj *d, uint32_t obj, uint32_t how, uint8_t *dik) {
    uint32_t k = how == 1 ? obj : how == 2 ? (obj >> 8) & 0xffff : 0x100;
    if (d->kind != 1 || k > 0xff) return 0;
    *dik = (uint8_t)k; return 1; }
static H uint32_t objinfo(dobj *d, uint8_t *o, uint32_t obj, uint32_t how) { uint8_t k; return o && dik_of(d, obj, how, &k) ? pe2_di_objinfo(o, k, 1) : 0x80070057u; }
static H uint32_t getprop(dobj *d, const void *guid, uint8_t *h) {
    if ((uintptr_t)guid != 20 || !h) return 0;
    uint32_t obj, how; uint8_t k; memcpy(&obj, h + 8, 4); memcpy(&how, h + 12, 4);
    return dik_of(d, obj, how, &k) ? pe2_di_keyname(h, k, 1) : 0x80070002u; }
static void *dev_vt[32];

/* IDirectInput8 */
static H uint32_t create_device(dobj *o, const uint32_t *guid, dobj **out, void *u) {
    int k = guid && guid[0] == 0x6F1D2B61 ? 1 : guid && guid[0] == 0x6F1D2B60 ? 2 : 0;   /* GUID_SysKeyboard / GUID_SysMouse */
    if (!k) { *out = 0; return 0x80040154u; }   /* DIERR_DEVICENOTREG: no other devices */
    dobj *d = calloc(1, sizeof *d); d->vt = dev_vt; d->ref = 1; d->kind = k; *out = d; return 0; }
static H uint32_t enum_devices(dobj *o, uint32_t type, void *cb, void *ref, uint32_t fl) { return 0; }   /* no controllers to list */
static H uint32_t device_status(dobj *o, const uint32_t *guid) { return guid && (guid[0] == 0x6F1D2B61 || guid[0] == 0x6F1D2B60) ? 0 : 1; }
static void *di_vt[11];

W64(DINPUT8, DirectInput8Create, uint32_t, void *h, uint32_t v, const void *iid, void **o, void *u) {
    if (!di_vt[0]) {
        void *d[11] = {qi, addref, release, create_device, enum_devices, device_status, notimpl, ok, notimpl, notimpl, notimpl}; memcpy(di_vt, d, sizeof d);
        void *e[32] = {qi, addref, release, caps, ok, ok, ok, ok, ok, state, data, ok, ok, ok, notimpl, info};
        for (int i = 16; i < 32; i++) e[i] = notimpl; e[17] = ok; e[25] = poll; e[5] = getprop; e[14] = objinfo; memcpy(dev_vt, e, sizeof e);
    }
    if (!o) return 0x80070057u; dobj *d = calloc(1, sizeof *d); d->vt = di_vt; d->ref = 1; *o = d; return 0; }
