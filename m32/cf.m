/* CoreFoundation, the Memory Manager, file references and AppKit C functions for rewritten 32-bit Mac programs.
   CF objects are Objective-C objects in a 64-bit process, so a CFTypeRef the program holds is a handle like any id
   (objc.m). Sizes that changed between the two views (CFIndex, long, CGFloat, ByteCount) are converted here. */
#import <Cocoa/Cocoa.h>
#include <Carbon/Carbon.h>
#include <pthread.h>
#include "m32.h"

#define O(h) ((id)m32_o(h))
#define H(o) m32_h((void *)(o))
#define CF(h) ((CFTypeRef)m32_o(h))
void *m32_callbacks(uint32_t a);
static uint64_t ret_bool(Boolean b) { return b ? 1 : 0; }
static int32_t i32(uint32_t v) { return (int32_t)v; }

/* ---- Memory Manager: a Handle is a low-memory master pointer {data, size} so the program can dereference it ---- */
typedef struct { uint32_t data, size; } mhandle;
static uint32_t g_memerr;
static uint32_t new_handle(uint32_t size, const void *src) {
    mhandle *h = lo_alloc(sizeof *h, 1); h->size = size; h->data = A32(lo_alloc(size ? size : 4, 1));
    if (src) memcpy(P(h->data), src, size);
    return A32(h);
}
MAC(NewHandle)       { g_memerr = 0; return new_handle(a[0], NULL); }
MAC(NewHandleClear)  { g_memerr = 0; return new_handle(a[0], NULL); }
MAC(DisposeHandle)   { mhandle *h = P(a[0]); if (h) { lo_free(P(h->data)); lo_free(h); } return 0; }
MAC(GetHandleSize)   { mhandle *h = P(a[0]); return h ? h->size : 0; }
MAC(SetHandleSize)   { mhandle *h = P(a[0]); if (!h) return 0; void *n = lo_alloc(a[1] ? a[1] : 4, 1); memcpy(n, P(h->data), h->size < a[1] ? h->size : a[1]); lo_free(P(h->data)); h->data = A32(n); h->size = a[1]; return 0; }
MAC(HLock)           { return 0; }
MAC(HLockHi)         { return 0; }
MAC(HUnlock)         { return 0; }
MAC(MoveHHi)         { return 0; }
MAC(PtrToHand)       { if (a[1]) *(uint32_t *)P(a[1]) = new_handle(a[2], P(a[0])); return 0; }
MAC(NewPtr)          { return A32(lo_alloc(a[0] ? a[0] : 4, 0)); }
MAC(NewPtrClear)     { return A32(lo_alloc(a[0] ? a[0] : 4, 1)); }
MAC(DisposePtr)      { lo_free(P(a[0])); return 0; }
MAC(MemError)        { return g_memerr; }
MAC(BlockMoveData)   { memmove(P(a[1]), P(a[0]), a[2]); return 0; }
MAC(BlockMove)       { memmove(P(a[1]), P(a[0]), a[2]); return 0; }

/* ---- Resource Manager, read-only, over the file's resource fork (path/..namedfork/rsrc) or, for a data-fork resource
   file, the file itself. The map is parsed as the classic format describes it (big-endian header, type list,
   reference lists, names); a resource is handed out as a low-memory Handle the program can dereference. Writing
   resources is refused with wrPermErr, which programs of the time treat as a locked file. ---- */
static uint32_t g_reserr;
typedef struct { uint8_t *b; uint32_t n, map, data; int16_t ref; char path[1024]; } resfile;
static resfile g_rf[64]; static int g_nrf; static int16_t g_cur = -1;
typedef struct { uint32_t handle; int16_t ref, id; uint32_t type; uint8_t attrs; char name[256]; } reshandle;
static reshandle g_rh[4096]; static int g_nrh;
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }
static uint16_t be16(const uint8_t *p) { return (uint16_t)(p[0] << 8 | p[1]); }
static resfile *rf_of(int16_t ref) { for (int i = 0; i < g_nrf; i++) if (g_rf[i].ref == ref && g_rf[i].b) return &g_rf[i]; return NULL; }
static int16_t open_res(const char *path, int fork) {
    char p[1100]; snprintf(p, sizeof p, fork ? "%s/..namedfork/rsrc" : "%s", path);
    FILE *f = fopen(p, "rb"); if (!f) { g_reserr = (uint32_t)fnfErr; return -1; }
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    if (n < 30 || n > (64 << 20)) { fclose(f); g_reserr = (uint32_t)(n < 30 ? eofErr : memFullErr); return -1; }
    uint8_t *b = malloc(n); if (fread(b, 1, n, f) != (size_t)n) { fclose(f); free(b); g_reserr = (uint32_t)ioErr; return -1; } fclose(f);
    uint32_t data = be32(b), map = be32(b + 4);
    if (map + 30 > (uint32_t)n || data > (uint32_t)n) { free(b); g_reserr = (uint32_t)mapReadErr; return -1; }
    if (g_nrf >= 64) { free(b); g_reserr = (uint32_t)tmfoErr; return -1; }
    resfile *r = &g_rf[g_nrf]; r->b = b; r->n = (uint32_t)n; r->map = map; r->data = data; r->ref = (int16_t)(1000 + g_nrf); snprintf(r->path, sizeof r->path, "%s", path);
    g_nrf++; g_cur = r->ref; g_reserr = 0;
    return r->ref;
}
static uint32_t res_handle(resfile *r, uint32_t type, const uint8_t *e, uint32_t tl) {   /* e: a 12-byte reference entry */
    int16_t id = (int16_t)be16(e); uint32_t off = be32(e + 4) & 0xffffff;
    for (int i = 0; i < g_nrh; i++) if (g_rh[i].ref == r->ref && g_rh[i].type == type && g_rh[i].id == id && g_rh[i].handle) return g_rh[i].handle;
    if (r->data + off + 4 > r->n) { g_reserr = (uint32_t)mapReadErr; return 0; }
    uint32_t len = be32(r->b + r->data + off); if (r->data + off + 4 + len > r->n) { g_reserr = (uint32_t)mapReadErr; return 0; }
    uint32_t *h = lo_alloc(8, 1); h[0] = A32(lo_alloc(len ? len : 4, 0)); h[1] = len; memcpy(P(h[0]), r->b + r->data + off + 4, len);
    if (g_nrh < 4096) {
        reshandle *x = &g_rh[g_nrh++]; x->handle = A32(h); x->ref = r->ref; x->id = id; x->type = type; x->attrs = e[4]; x->name[0] = 0;
        uint16_t no = be16(e + 2); uint32_t names = r->map + be16(r->b + r->map + 26);
        if (no != 0xffff && names + no < r->n) { uint8_t l = r->b[names + no]; memcpy(x->name, r->b + names + no, l + 1u < 256 ? l + 1u : 256); }
    }
    g_reserr = 0; return A32(h);
}
/* walk one file's map: the type's references, matched by id (or by name when name is given, or by index) */
static uint32_t find_res(resfile *r, uint32_t type, int id, const uint8_t *name, int index) {
    const uint8_t *m = r->b + r->map; uint32_t tl = r->map + be16(m + 24), names = r->map + be16(m + 26);
    if (tl + 2 > r->n) return 0;
    int nt = (int16_t)be16(r->b + tl) + 1;
    for (int t = 0; t < nt; t++) {
        const uint8_t *te = r->b + tl + 2 + 8 * t; if (te + 8 > r->b + r->n || be32(te) != type) continue;
        int nr = be16(te + 4) + 1; const uint8_t *rl = r->b + tl + be16(te + 6);
        for (int k = 0; k < nr; k++) {
            const uint8_t *e = rl + 12 * k; if (e + 12 > r->b + r->n) break;
            if (index > 0) { if (k + 1 == index) return res_handle(r, type, e, tl); continue; }
            if (name) { uint16_t no = be16(e + 2); if (no != 0xffff && names + no < r->n && !memcmp(r->b + names + no, name, name[0] + 1)) return res_handle(r, type, e, tl); continue; }
            if ((int16_t)be16(e) == id) return res_handle(r, type, e, tl);
        }
    }
    return 0;
}
static int count_types(resfile *r) { uint32_t tl = r->map + be16(r->b + r->map + 24); return tl + 2 <= r->n ? (int16_t)be16(r->b + tl) + 1 : 0; }
static char *ref_path(const void *fsref, char *out, size_t n) { return FSRefMakePath(fsref, (UInt8 *)out, (UInt32)n) ? NULL : out; }
MAC(FSOpenResFile)   { char p[1024]; int16_t r = ref_path(P(a[0]), p, sizeof p) ? open_res(p, 1) : (g_reserr = (uint32_t)fnfErr, -1); return (uint16_t)r; }
MAC(FSOpenResourceFile) {   /* (FSRef, fork name length, fork name, permission, ResFileRefNum *): an empty name is the data fork */
    char p[1024]; int16_t r = ref_path(P(a[0]), p, sizeof p) ? open_res(p, a[1] != 0) : -1;
    if (a[4]) *(int16_t *)P(a[4]) = r; return r < 0 ? g_reserr : 0;
}
MAC(FSCreateResFile) { g_reserr = (uint32_t)wrPermErr; return 0xffff; }
MAC(FSCreateResourceFile) { return (uint32_t)wrPermErr; }
MAC(CloseResFile)    { resfile *r = rf_of((int16_t)a[0]); if (r) { free(r->b); r->b = NULL; if (g_cur == r->ref) g_cur = -1; } return 0; }
MAC(CurResFile)      { return (uint16_t)g_cur; }
MAC(UseResFile)      { if (rf_of((int16_t)a[0])) g_cur = (int16_t)a[0]; g_reserr = 0; return 0; }
MAC(ResError)        { return g_reserr; }
MAC(Get1Resource)    { resfile *r = rf_of(g_cur); uint32_t h = r ? find_res(r, a[0], (int16_t)a[1], NULL, 0) : 0; if (!h) g_reserr = (uint32_t)resNotFound; return h; }
MAC(GetResource)     { for (int i = g_nrf - 1; i >= 0; i--) if (g_rf[i].b) { uint32_t h = find_res(&g_rf[i], a[0], (int16_t)a[1], NULL, 0); if (h) return h; } g_reserr = (uint32_t)resNotFound; return 0; }
MAC(Get1NamedResource) { resfile *r = rf_of(g_cur); uint32_t h = r && a[1] ? find_res(r, a[0], 0, P(a[1]), 0) : 0; if (!h) g_reserr = (uint32_t)resNotFound; return h; }
MAC(Get1IndResource) { resfile *r = rf_of(g_cur); uint32_t h = r ? find_res(r, a[0], 0, NULL, (int16_t)a[1]) : 0; if (!h) g_reserr = (uint32_t)resNotFound; return h; }
MAC(Count1Types)     { resfile *r = rf_of(g_cur); return r ? count_types(r) : 0; }
MAC(Count1Resources) {
    resfile *r = rf_of(g_cur); if (!r) return 0;
    uint32_t tl = r->map + be16(r->b + r->map + 24); int nt = count_types(r);
    for (int t = 0; t < nt; t++) { const uint8_t *te = r->b + tl + 2 + 8 * t; if (be32(te) == a[0]) return be16(te + 4) + 1; }
    return 0;
}
MAC(Get1IndType)     {      /* (ResType *out, index from 1) */
    resfile *r = rf_of(g_cur); uint32_t *out = P(a[0]); if (out) *out = 0;
    if (!r || (int16_t)a[1] < 1 || (int16_t)a[1] > count_types(r)) { g_reserr = (uint32_t)resNotFound; return 0; }
    uint32_t tl = r->map + be16(r->b + r->map + 24); if (out) *out = be32(r->b + tl + 2 + 8 * ((int16_t)a[1] - 1)); return 0;
}
static reshandle *rh_of(uint32_t h) { for (int i = 0; i < g_nrh; i++) if (g_rh[i].handle == h) return &g_rh[i]; return NULL; }
MAC(GetResInfo)      { reshandle *x = rh_of(a[0]); if (!x) { g_reserr = (uint32_t)resNotFound; return 0; } if (a[1]) *(int16_t *)P(a[1]) = x->id; if (a[2]) *(uint32_t *)P(a[2]) = x->type; if (a[3]) memcpy(P(a[3]), x->name, x->name[0] + 1); return 0; }
MAC(GetResAttrs)     { reshandle *x = rh_of(a[0]); return x ? x->attrs : 0; }
MAC(HomeResFile)     { reshandle *x = rh_of(a[0]); return x ? (uint16_t)x->ref : 0xffff; }
MAC(ReleaseResource) { reshandle *x = rh_of(a[0]); if (x) { uint32_t *h = P(x->handle); lo_free(P(h[0])); lo_free(h); x->handle = 0; } return 0; }
MAC(DetachResource)  { reshandle *x = rh_of(a[0]); if (x) x->handle = 0; return 0; }
MAC(Unique1ID)       { return 128; }
MAC(AddResource)     { g_reserr = (uint32_t)wrPermErr; return 0; }
MAC(ChangedResource) { g_reserr = (uint32_t)wrPermErr; return 0; }
MAC(RemoveResource)  { g_reserr = (uint32_t)wrPermErr; return 0; }
MAC(WriteResource)   { g_reserr = (uint32_t)wrPermErr; return 0; }
MAC(UpdateResFile)   { return 0; }
MAC(SetResAttrs)     { return 0; }

/* ---- FSSpec, Apple event descriptors and Navigation Services ----
   FSSpec does not exist in 64-bit. A program's FSSpec here is {vRefNum = -32000, parID = a folder number from a
   table of folder paths, name}: it round-trips through FSpMakeFSRef and the descriptors below. AEDesc data is a low
   handle; a list made by a file panel holds paths. Navigation Services dialogs are NSOpenPanel/NSSavePanel, run
   modally (a program's event callback hears kNavCBUserAction, then reads the reply as it would have). */
#define FSS_VREF (-32000)
#ifndef typeFSS
#define typeFSS 'fss '                /* gone from the 64-bit headers with FSSpec itself */
#endif
static char *g_dirs[1024]; static int g_ndirs;
static int dir_index(const char *d) { for (int i = 0; i < g_ndirs; i++) if (!strcmp(g_dirs[i], d)) return i + 1; if (g_ndirs >= 1024) return 0; g_dirs[g_ndirs] = strdup(d); return ++g_ndirs; }
static void path_to_fss(const char *path, uint8_t *fss) {          /* {SInt16 vRefNum, SInt32 parID, Str63 name}: 70 bytes, packed */
    char d[1024]; snprintf(d, sizeof d, "%s", path); char *sl = strrchr(d, '/'); const char *leaf = sl ? sl + 1 : d; if (sl) *sl = 0;
    memset(fss, 0, 70); *(int16_t *)fss = FSS_VREF; int32_t par = dir_index(sl ? (d[0] ? d : "/") : "."); memcpy(fss + 2, &par, 4);
    size_t l = strlen(leaf); if (l > 63) l = 63; fss[6] = (uint8_t)l; memcpy(fss + 7, leaf, l);
}
static int fss_to_path(const uint8_t *fss, char *out, size_t n) {
    int32_t par; memcpy(&par, fss + 2, 4);
    if (*(const int16_t *)fss != FSS_VREF || par < 1 || par > g_ndirs) return -1;
    snprintf(out, n, "%s/%.*s", g_dirs[par - 1], fss[6], (const char *)fss + 7); return 0;
}
MAC(FSpMakeFSRef)  { char p[1100]; if (fss_to_path(P(a[0]), p, sizeof p)) return (uint32_t)nsvErr; return FSPathMakeRef((const UInt8 *)p, P(a[1]), NULL) ? (uint32_t)fnfErr : 0; }
MAC(FSMakeFSSpec)  { /* (vRefNum, dirID, Str255 name, FSSpec *): only names that are paths, or relative to one of ours */
    const uint8_t *nm = P(a[2]); char p[1100] = "", leaf[256] = ""; if (nm) { memcpy(leaf, nm + 1, nm[0]); leaf[nm[0]] = 0; }
    if (leaf[0] == '/') snprintf(p, sizeof p, "%s", leaf);
    else if ((int16_t)a[0] == FSS_VREF && (int32_t)a[1] >= 1 && (int32_t)a[1] <= g_ndirs) snprintf(p, sizeof p, "%s/%s", g_dirs[a[1] - 1], leaf);
    else return (uint32_t)nsvErr;
    path_to_fss(p, P(a[3])); return access(p, F_OK) ? (uint32_t)fnfErr : 0;
}
MAC(FSpGetFInfo)   { char p[1100]; if (fss_to_path(P(a[0]), p, sizeof p)) return (uint32_t)nsvErr; if (access(p, F_OK)) return (uint32_t)fnfErr; if (a[1]) memset(P(a[1]), 0, 16); return 0; }
MAC(FSpSetFInfo)   { return 0; }      /* file type and creator codes are not kept */
static uint32_t ae_data(const void *d, uint32_t n) { uint32_t *h = lo_alloc(8, 1); h[0] = A32(lo_alloc(n ? n : 4, 1)); h[1] = n; memcpy(P(h[0]), d, n); return A32(h); }
static uint32_t path_list(NSArray<NSURL *> *urls) {                 /* 'M32L', count, then NUL-ended paths */
    NSMutableData *d = [NSMutableData dataWithBytes:"M32L" length:4]; uint32_t n = (uint32_t)urls.count; [d appendBytes:&n length:4];
    for (NSURL *u in urls) { const char *s = u.path.fileSystemRepresentation; [d appendBytes:s length:strlen(s) + 1]; }
    return ae_data(d.bytes, (uint32_t)d.length);
}
static const char *list_item(uint32_t desc, int index) {           /* the index-th (from 1) path of a list descriptor */
    uint32_t *ad = P(desc); if (!ad || !ad[1]) return NULL; uint32_t *h = P(ad[1]); const char *b = P(h[0]);
    if (h[1] < 8 || memcmp(b, "M32L", 4)) return NULL; uint32_t n; memcpy(&n, b + 4, 4); if (index < 1 || (uint32_t)index > n) return NULL;
    const char *p = b + 8; for (int i = 1; i < index; i++) p += strlen(p) + 1; return p;
}
MAC(AECreateDesc)   { uint32_t *d = P(a[3]); d[0] = a[0]; d[1] = ae_data(P(a[1]), a[2]); return 0; }    /* (type, data, size, AEDesc *) */
MAC(AEDisposeDesc)  { uint32_t *d = P(a[0]); if (d && d[1]) { uint32_t *h = P(d[1]); lo_free(P(h[0])); lo_free(h); } if (d) d[0] = d[1] = 0; return 0; }
MAC(AECountItems)   { uint32_t *ad = P(a[0]), n = 0; if (ad && ad[1]) { uint32_t *h = P(ad[1]); if (h[1] >= 8 && !memcmp(P(h[0]), "M32L", 4)) memcpy(&n, (char *)P(h[0]) + 4, 4); } if (a[1]) *(int32_t *)P(a[1]) = (int32_t)n; return 0; }
MAC(AEGetNthPtr) {          /* (list, index, desiredType, AEKeyword *, DescType *, dataPtr, maxSize, Size *actualSize) */
    const char *p = list_item(a[0], (int32_t)a[1]); if (!p) return (uint32_t)errAEDescNotFound;
    uint8_t buf[2048]; uint32_t n = 0, type = a[2];
    if (type == typeFSS) { path_to_fss(p, buf); n = 70; }
    else if (type == typeFSRef || type == typeWildCard) { if (FSPathMakeRef((const UInt8 *)p, (FSRef *)buf, NULL)) return (uint32_t)fnfErr; n = 80; type = typeFSRef; }
    else if (type == typeFileURL || type == typeUTF8Text || type == typeChar) { NSString *s = type == typeFileURL ? [NSURL fileURLWithPath:@(p)].absoluteString : @(p); n = (uint32_t)strlcpy((char *)buf, s.UTF8String, sizeof buf); }
    else return (uint32_t)errAECoercionFail;
    if (a[3]) *(uint32_t *)P(a[3]) = keyDirectObject; if (a[4]) *(uint32_t *)P(a[4]) = type;
    if (a[5]) memcpy(P(a[5]), buf, n < a[6] ? n : a[6]); if (a[7]) *(int32_t *)P(a[7]) = (int32_t)n;
    return 0;
}
MAC(AEGetParamDesc) { return (uint32_t)errAEDescNotFound; }     /* Apple events are not delivered to the program */
static NSString *dir_of_desc(uint32_t desc) {       /* a default location descriptor (typeFSS or typeFSRef) as a folder path */
    uint32_t *d = P(desc); if (!d || !d[1]) return nil; uint32_t *h = P(d[1]); char p[1100];
    if (d[0] == typeFSS && !fss_to_path(P(h[0]), p, sizeof p)) return @(p);
    if (d[0] == typeFSRef && !FSRefMakePath(P(h[0]), (UInt8 *)p, sizeof p)) return @(p);
    return nil;
}
/* NavReplyRecord, packed: version 0, validRecord 2, replacing 3, isStationery 4, translationNeeded 5, selection
   (AEDesc) 6, keyScript 14, fileTranslation 16, reserved1 20, saveFileName 24, extensionHidden 28 ... 256 bytes */
static void fill_reply(uint8_t *r, NSArray<NSURL *> *urls, NSString *saveName) {
    memset(r, 0, 256); if (!urls.count) return;
    r[2] = 1; *(uint32_t *)(r + 6) = typeAEList; *(uint32_t *)(r + 10) = path_list(urls);
    if (saveName) *(uint32_t *)(r + 24) = m32_h((void *)CFRetain((CFStringRef)saveName));
}
MAC(NavGetDefaultDialogOptions) {   /* NavDialogOptions: version, flags (UInt32 at 2), location, title strings... */
    uint8_t *o = P(a[0]); if (o) { memset(o, 0, 1306); *(uint32_t *)(o + 2) = 0x2 | 0x40 | 0x100; *(int16_t *)(o + 6) = -1; *(int16_t *)(o + 8) = -1; } return 0;
}
MAC(NavChooseFile) {        /* (defaultLocation, NavReplyRecord *, options, event, preview, filter, typeList, data) */
    @autoreleasepool {
        NSOpenPanel *p = [NSOpenPanel openPanel]; p.canChooseFiles = YES; p.canChooseDirectories = NO; p.allowsMultipleSelection = NO;
        NSString *d = dir_of_desc(a[0]); if (d) p.directoryURL = [NSURL fileURLWithPath:d];
        BOOL ok = [p runModal] == NSModalResponseOK;
        fill_reply(P(a[1]), ok ? p.URLs : @[], nil);
        return ok ? 0 : (uint32_t)userCanceledErr;
    }
}
MAC(NavGetFile)    { /* (default, reply, options, event, preview, filter, typeList, data) */ return n_mac_NavChooseFile(a); }
MAC(NavChooseFolder) {
    @autoreleasepool {
        NSOpenPanel *p = [NSOpenPanel openPanel]; p.canChooseFiles = NO; p.canChooseDirectories = YES;
        BOOL ok = [p runModal] == NSModalResponseOK; fill_reply(P(a[1]), ok ? p.URLs : @[], nil); return ok ? 0 : (uint32_t)userCanceledErr;
    }
}
MAC(NavPutFile) {           /* (default, reply, options, event, fileType, fileCreator, data): options carry the default name (Str255 at 0x10a) */
    @autoreleasepool {
        NSSavePanel *p = [NSSavePanel savePanel]; const uint8_t *o = P(a[2]);
        if (o && o[0x10a]) p.nameFieldStringValue = [[[NSString alloc] initWithBytes:o + 0x10b length:o[0x10a] encoding:NSMacOSRomanStringEncoding] autorelease];
        NSString *d = dir_of_desc(a[0]); if (d) p.directoryURL = [NSURL fileURLWithPath:d];
        BOOL ok = [p runModal] == NSModalResponseOK;
        /* a save reply names the folder in the selection and the file name apart */
        fill_reply(P(a[1]), ok ? @[p.URL.URLByDeletingLastPathComponent] : @[], ok ? p.URL.lastPathComponent : nil);
        if (ok) ((uint8_t *)P(a[1]))[3] = [[NSFileManager defaultManager] fileExistsAtPath:p.URL.path];
        return ok ? 0 : (uint32_t)userCanceledErr;
    }
}
MAC(NavDisposeReply) { uint8_t *r = P(a[0]); if (r) { uint32_t d[2] = {*(uint32_t *)(r + 6), *(uint32_t *)(r + 10)}; uint32_t ad = A32(lo_alloc(8, 1)); memcpy(P(ad), d, 8); n_mac_AEDisposeDesc(&ad); lo_free(P(ad)); memset(r, 0, 32); } return 0; }
MAC(NavCompleteSave) { return 0; }

/* Navigation Services 3: a dialog record {kind, user action, panel, event proc, data, reply}; Run shows it modally */
typedef struct { uint32_t magic, kind, action, proc, user, ok; NSSavePanel *panel; NSString *name; } navdlg;
enum { NAV_GET = 1, NAV_PUT = 2, NAV_FOLDER = 3 };
/* NavDialogCreationOptions, packed: version 0, optionFlags 2, location 6, clientName 10, windowTitle 14,
   actionButtonLabel 18, cancelButtonLabel 22, saveFileName 26, message 30, preferenceKey 34, popupExtension 38 ... */
MAC(NavGetDefaultDialogCreationOptions) { uint8_t *o = P(a[0]); if (o) { memset(o, 0, 66); *(uint32_t *)(o + 2) = 0x2 | 0x40 | 0x100; *(int16_t *)(o + 6) = -1; *(int16_t *)(o + 8) = -1; } return 0; }
static uint32_t nav_create(int kind, const uint32_t *a, int opt_arg, int proc_arg, int user_arg, int out_arg) {
    navdlg *d = lo_alloc(sizeof *d, 1); d->magic = 0x4e415644; d->kind = kind; d->proc = a[proc_arg]; d->user = a[user_arg];
    NSSavePanel *p = kind == NAV_PUT ? [NSSavePanel savePanel] : [NSOpenPanel openPanel];
    if (kind != NAV_PUT) { ((NSOpenPanel *)p).canChooseFiles = kind == NAV_GET; ((NSOpenPanel *)p).canChooseDirectories = kind == NAV_FOLDER; }
    const uint8_t *o = P(a[opt_arg]);
    if (o) {
        uint32_t flags = *(const uint32_t *)(o + 2), title = *(const uint32_t *)(o + 14), action = *(const uint32_t *)(o + 18), name = *(const uint32_t *)(o + 26), msg = *(const uint32_t *)(o + 30);
        if (kind != NAV_PUT) ((NSOpenPanel *)p).allowsMultipleSelection = (flags & 0x40) != 0;   /* kNavAllowMultipleFiles */
        if (title) p.title = (NSString *)m32_o(title); if (action) p.prompt = (NSString *)m32_o(action);
        if (name && kind == NAV_PUT) p.nameFieldStringValue = (NSString *)m32_o(name); if (msg) p.message = (NSString *)m32_o(msg);
    }
    d->panel = [p retain];
    if (a[out_arg]) *(uint32_t *)P(a[out_arg]) = A32(d);
    return 0;
}
/* (options, typeList, event, preview, filter, data, NavDialogRef *) */
MAC(NavCreateGetFileDialog)      { return nav_create(NAV_GET, a, 0, 2, 5, 6); }
/* (options, fileType, fileCreator, event, data, NavDialogRef *) */
MAC(NavCreatePutFileDialog)      { return nav_create(NAV_PUT, a, 0, 3, 4, 5); }
/* (options, event, filter, data, NavDialogRef *) */
MAC(NavCreateChooseFolderDialog) { return nav_create(NAV_FOLDER, a, 0, 1, 3, 4); }
MAC(NavCreateChooseFileDialog)   { return nav_create(NAV_GET, a, 0, 2, 5, 6); }
static navdlg *nav_of(uint32_t h) { navdlg *d = P(h); return h && d->magic == 0x4e415644 ? d : NULL; }
MAC(NavDialogRun) {
    navdlg *d = nav_of(a[0]); if (!d) return (uint32_t)paramErr;
    d->ok = [d->panel runModal] == NSModalResponseOK;
    d->action = !d->ok ? 1 : d->kind == NAV_PUT ? 3 : d->kind == NAV_FOLDER ? 4 : 2;     /* Cancel, SaveAs, Choose, Open */
    if (d->proc) {          /* the program's event callback: kNavCBUserAction with a NavCBRec, then kNavCBTerminate */
        uint8_t *cb = lo_alloc(256, 1); *(uint32_t *)(cb + 2) = A32(d); *(uint32_t *)(cb + 32) = d->action;
        uint32_t w[3] = {12, A32(cb), d->user}; m32_call(d->proc, w, 3);
        w[0] = 3; m32_call(d->proc, w, 3);
        lo_free(cb);
    }
    return 0;
}
MAC(NavDialogGetUserAction) { navdlg *d = nav_of(a[0]); return d ? d->action : 0; }
MAC(NavDialogGetReply) {
    navdlg *d = nav_of(a[0]); if (!d || !d->ok) return (uint32_t)userCanceledErr;
    if (d->kind == NAV_PUT) { fill_reply(P(a[1]), @[d->panel.URL.URLByDeletingLastPathComponent], d->panel.URL.lastPathComponent); ((uint8_t *)P(a[1]))[3] = [[NSFileManager defaultManager] fileExistsAtPath:d->panel.URL.path]; }
    else fill_reply(P(a[1]), ((NSOpenPanel *)d->panel).URLs, nil);
    return 0;
}
MAC(NavDialogGetSaveFileName) { navdlg *d = nav_of(a[0]); return d && d->kind == NAV_PUT ? m32_h((void *)d->panel.nameFieldStringValue) : 0; }
MAC(NavDialogSetSaveFileName) { navdlg *d = nav_of(a[0]); if (d && d->kind == NAV_PUT && a[1]) d->panel.nameFieldStringValue = (NSString *)m32_o(a[1]); return 0; }
MAC(NavDialogGetWindow)       { return 0; }
MAC(NavDialogDispose)         { navdlg *d = nav_of(a[0]); if (d) { [d->panel release]; d->magic = 0; lo_free(d); } return 0; }

/* ---- file references (FSRef is 80 opaque bytes in both views; FSCatalogInfo is packed the same way) ---- */
MAC(FSPathMakeRef)   { Boolean d = 0; OSStatus r = FSPathMakeRef((const UInt8 *)S(0), P(a[1]), a[2] ? &d : NULL); if (a[2]) *(uint8_t *)P(a[2]) = d; return (uint32_t)r; }
MAC(FSRefMakePath)   { return (uint32_t)FSRefMakePath(P(a[0]), P(a[1]), a[2]); }
/* the File Manager on an FSRef the program holds: an opaque 80-byte record, the same in both views */
static void put_bool(uint32_t p, Boolean b) { if (p) *(uint8_t *)P(p) = b; }
MAC(FSIsAliasFile)    { Boolean al = 0, fo = 0; OSStatus r = FSIsAliasFile(P(a[0]), &al, &fo); put_bool(a[1], al); put_bool(a[2], fo); return (uint32_t)r; }
MAC(FSCompareFSRefs)  { return (uint32_t)FSCompareFSRefs(P(a[0]), P(a[1])); }
MAC(FSResolveAliasFileWithMountFlags) {   /* (FSRef *, Boolean resolveChains, Boolean *targetIsFolder, Boolean *wasAliased, mountFlags) */
    Boolean fo = 0, al = 0; OSErr r = FSResolveAliasFileWithMountFlags(P(a[0]), a[1] & 0xff, &fo, &al, a[4]);
    put_bool(a[2], fo); put_bool(a[3], al); return (uint32_t)(int32_t)r;
}
MAC(DetermineIfPathIsEnclosedByFolder) {  /* (short vRefNum, OSType folderType, const UInt8 *path, Boolean isRelative, Boolean *result) */
    Boolean in = 0; OSErr r = DetermineIfPathIsEnclosedByFolder((FSVolumeRefNum)(int16_t)a[0], a[1], P(a[2]), a[3] & 0xff, &in);
    put_bool(a[4], in); return (uint32_t)(int32_t)r;
}
MAC(GetDateTime)      { time_t n = time(NULL); struct tm lt; localtime_r(&n, &lt); if (a[0]) *(uint32_t *)P(a[0]) = (uint32_t)(n + lt.tm_gmtoff + 2082844800LL); return 0; }   /* local seconds since 1904 */
MAC(FSCreateStringFromHFSUniStr) { CFStringRef s = FSCreateStringFromHFSUniStr(NULL, P(a[1])); return s ? H(s) : 0; }
MAC(FSGetCatalogInfo) {
    /* FSGetCatalogInfo(ref, whichInfo, catalogInfo, outName, fsSpec, parentRef): no FSSpec in 64-bit */
    OSErr r = FSGetCatalogInfo(P(a[0]), a[1], P(a[2]), P(a[3]), NULL, P(a[5]));
    char p[1100]; if (!r && a[4] && !FSRefMakePath(P(a[0]), (UInt8 *)p, sizeof p)) path_to_fss(p, P(a[4]));   /* the program's FSSpec */
    return (uint32_t)r;
}
MAC(FSResolveAliasFile) {
    Boolean f = 0, al = 0; OSErr r = FSResolveAliasFile(P(a[0]), a[1] & 0xff, &f, &al);
    if (a[2]) *(uint8_t *)P(a[2]) = f; if (a[3]) *(uint8_t *)P(a[3]) = al; return (uint32_t)(int32_t)r;
}
MAC(FSGetForkSize)   { SInt64 s = 0; OSErr r = FSGetForkSize((FSIORefNum)a[0], &s); if (a[1]) memcpy(P(a[1]), &s, 8); return (uint32_t)(int32_t)r; }
MAC(FSReadFork) {    /* (refnum, posMode, SInt64 offset, ByteCount count, buffer, ByteCount *actual) */
    ByteCount got = 0; SInt64 off; memcpy(&off, a + 2, 8);
    OSErr r = FSReadFork((FSIORefNum)a[0], (UInt16)a[1], off, a[4], P(a[5]), &got); if (a[6]) *(uint32_t *)P(a[6]) = (uint32_t)got; return (uint32_t)(int32_t)r;
}
MAC(FSWriteFork) {
    ByteCount put = 0; SInt64 off; memcpy(&off, a + 2, 8);
    OSErr r = FSWriteFork((FSIORefNum)a[0], (UInt16)a[1], off, a[4], P(a[5]), &put); if (a[6]) *(uint32_t *)P(a[6]) = (uint32_t)put; return (uint32_t)(int32_t)r;
}
MAC(FSFindFolder)    { return (uint32_t)FSFindFolder((FSVolumeRefNum)a[0], a[1], a[2] & 0xff, P(a[3])); }
MAC(Gestalt)         { SInt32 v = 0; OSErr r = Gestalt(a[0], &v); if (a[1]) *(int32_t *)P(a[1]) = v; return (uint32_t)(int32_t)r; }
MAC(GetCurrentProcess) { ProcessSerialNumber p = {0, kCurrentProcess}; if (a[0]) memcpy(P(a[0]), &p, 8); return 0; }
MAC(TickCount)       { return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 16666667ull); }
MAC(SysBeep)         { NSBeep(); return 0; }

/* ---- CoreFoundation ---- */
int m32_view_release(uint32_t h), m32_view_retain(uint32_t h);   /* a plug-in editor's views are released like CF objects (plugview.h) */
MAC(CFRelease)       { if (a[0] && !m32_view_release(a[0])) CFRelease(CF(a[0])); return 0; }
MAC(CFRetain)        { if (a[0] && !m32_view_retain(a[0])) CFRetain(CF(a[0])); return a[0]; }
MAC(CFGetTypeID)     { return (uint32_t)CFGetTypeID(CF(a[0])); }
MAC(CFStringGetTypeID) { return (uint32_t)CFStringGetTypeID(); }
MAC(CFDataGetTypeID) { return (uint32_t)CFDataGetTypeID(); }
MAC(CFEqual)         { return ret_bool(CFEqual(CF(a[0]), CF(a[1]))); }
MAC(CFShow)          { CFShow(CF(a[0])); return 0; }
MAC(CFBundleGetMainBundle) { return H(CFBundleGetMainBundle()); }
MAC(CFBundleCopyBundleURL) { return H(CFBundleCopyBundleURL((CFBundleRef)CF(a[0]))); }
MAC(CFBundleCopyResourcesDirectoryURL) { return H(CFBundleCopyResourcesDirectoryURL((CFBundleRef)CF(a[0]))); }
MAC(CFBundleGetInfoDictionary) { return H(CFBundleGetInfoDictionary((CFBundleRef)CF(a[0]))); }
MAC(CFBundleGetValueForInfoDictionaryKey) { return H(CFBundleGetValueForInfoDictionaryKey((CFBundleRef)CF(a[0]), CF(a[1]))); }
MAC(CFBundleGetIdentifier) { return H(CFBundleGetIdentifier((CFBundleRef)CF(a[0]))); }
MAC(CFURLGetFileSystemRepresentation) { return ret_bool(CFURLGetFileSystemRepresentation(CF(a[0]), a[1] & 0xff, P(a[2]), i32(a[3]))); }
MAC(CFURLGetFSRef)   { return ret_bool(CFURLGetFSRef(CF(a[0]), P(a[1]))); }
MAC(CFURLCreateCopyDeletingLastPathComponent) { return H(CFURLCreateCopyDeletingLastPathComponent(NULL, CF(a[1]))); }
MAC(CFURLCreateFromFSRef) { return H(CFURLCreateFromFSRef(NULL, P(a[1]))); }
MAC(CFStringCreateWithCString) { return H(CFStringCreateWithCString(NULL, S(1), a[2])); }
MAC(CFStringCreateWithBytes) { return H(CFStringCreateWithBytes(NULL, P(a[1]), i32(a[2]), a[3], a[4] & 0xff)); }
MAC(CFStringCreateWithCharacters) { return H(CFStringCreateWithCharacters(NULL, P(a[1]), i32(a[2]))); }
MAC(CFStringCreateWithPascalString) { return H(CFStringCreateWithPascalString(NULL, P(a[1]), a[2])); }
MAC(CFStringCreateMutableCopy) { return H(CFStringCreateMutableCopy(NULL, i32(a[1]), CF(a[2]))); }
MAC(CFStringCreateCopy) { return H(CFStringCreateCopy(NULL, CF(a[1]))); }
MAC(CFStringGetPascalString) { return ret_bool(CFStringGetPascalString(CF(a[0]), P(a[1]), i32(a[2]), a[3])); }
MAC(CFStringGetCString) { return ret_bool(CFStringGetCString(CF(a[0]), P(a[1]), i32(a[2]), a[3])); }
/* A range past the end of the string was cut short by the CoreFoundation of the time; today's raises an exception
   that would end the program, so the range is cut here (measured: Angband 3.0.9b asks for 200 of 6 characters). */
static CFRange clamp(CFStringRef s, int32_t loc, int32_t len) {
    CFIndex n = s ? CFStringGetLength(s) : 0; if (loc < 0) loc = 0; if (loc > n) loc = (int32_t)n; if (len < 0 || loc + len > n) len = (int32_t)(n - loc);
    return CFRangeMake(loc, len);
}
MAC(CFStringGetLength) { return (uint32_t)CFStringGetLength(CF(a[0])); }
MAC(CFStringGetCharacters) { CFStringGetCharacters(CF(a[0]), clamp(CF(a[0]), i32(a[1]), i32(a[2])), P(a[3])); return 0; }
MAC(CFStringGetMaximumSizeForEncoding) { return (uint32_t)CFStringGetMaximumSizeForEncoding(i32(a[0]), a[1]); }
MAC(CFStringGetBytes) {   /* (str, CFRange{loc,len}, enc, lossByte, isExternal, buffer, maxBufLen, CFIndex *usedBufLen) */
    CFIndex used = 0, n = CFStringGetBytes(CF(a[0]), clamp(CF(a[0]), i32(a[1]), i32(a[2])), a[3], a[4] & 0xff, a[5] & 0xff, P(a[6]), i32(a[7]), &used);
    if (a[8]) *(int32_t *)P(a[8]) = (int32_t)used; return (uint32_t)n;
}
MAC(CFStringTrimWhitespace) { CFStringTrimWhitespace((CFMutableStringRef)CF(a[0])); return 0; }
MAC(CFStringCompare) { return (uint32_t)CFStringCompare(CF(a[0]), CF(a[1]), a[2]); }
static int num_type32(uint32_t t) { return t == kCFNumberLongType || t == kCFNumberCFIndexType || t == kCFNumberNSIntegerType ? kCFNumberSInt32Type : t == kCFNumberCGFloatType ? kCFNumberFloat32Type : (int)t; }
MAC(CFNumberCreate)  { return H(CFNumberCreate(NULL, num_type32(a[1]), P(a[2]))); }
MAC(CFNumberGetValue) { return ret_bool(CFNumberGetValue(CF(a[0]), num_type32(a[1]), P(a[2]))); }
MAC(CFDataCreate)    { return H(CFDataCreate(NULL, P(a[1]), i32(a[2]))); }
MAC(CFDataGetLength) { return (uint32_t)CFDataGetLength(CF(a[0])); }
MAC(CFDataGetBytes)  { CFDataGetBytes(CF(a[0]), CFRangeMake(i32(a[1]), i32(a[2])), P(a[3])); return 0; }
MAC(CFDataGetBytePtr) {   /* the bytes of a native object are above 4 GB: the program reads a low copy */
    CFDataRef d = CF(a[0]); if (!d) return 0; CFIndex n = CFDataGetLength(d);
    void *c = lo_alloc(n ? (uint32_t)n : 4, 0); memcpy(c, CFDataGetBytePtr(d), n); return A32(c);
}
static const CFArrayCallBacks *arr_cb(uint32_t a) { return a ? (m32_callbacks(a) ?: &kCFTypeArrayCallBacks) : NULL; }
MAC(CFArrayCreateMutable) { return H(CFArrayCreateMutable(NULL, i32(a[1]), arr_cb(a[2]))); }
MAC(CFArrayCreateMutableCopy) { return H(CFArrayCreateMutableCopy(NULL, i32(a[1]), CF(a[2]))); }
MAC(CFArrayGetCount) { return (uint32_t)CFArrayGetCount(CF(a[0])); }
MAC(CFArrayGetValueAtIndex) { return H(CFArrayGetValueAtIndex(CF(a[0]), i32(a[1]))); }
MAC(CFArrayAppendValue) { CFArrayAppendValue((CFMutableArrayRef)CF(a[0]), CF(a[1])); return 0; }
MAC(CFArrayInsertValueAtIndex) { CFArrayInsertValueAtIndex((CFMutableArrayRef)CF(a[0]), i32(a[1]), CF(a[2])); return 0; }
MAC(CFArraySetValueAtIndex) { CFArraySetValueAtIndex((CFMutableArrayRef)CF(a[0]), i32(a[1]), CF(a[2])); return 0; }
MAC(CFArrayRemoveValueAtIndex) { CFArrayRemoveValueAtIndex((CFMutableArrayRef)CF(a[0]), i32(a[1])); return 0; }
MAC(CFArrayRemoveAllValues) { CFArrayRemoveAllValues((CFMutableArrayRef)CF(a[0])); return 0; }
MAC(CFDictionaryCreate) {  /* (alloc, keys[], values[], count, keyCallBacks, valueCallBacks): arrays of handles */
    int32_t n = i32(a[3]); if (n < 0 || n > 65536) return 0;
    const void **k = calloc(n + 1, sizeof *k), **v = calloc(n + 1, sizeof *v);
    for (int i = 0; i < n; i++) { k[i] = CF(((uint32_t *)P(a[1]))[i]); v[i] = CF(((uint32_t *)P(a[2]))[i]); }
    CFDictionaryRef d = CFDictionaryCreate(NULL, k, v, n, a[4] ? &kCFTypeDictionaryKeyCallBacks : NULL, a[5] ? &kCFTypeDictionaryValueCallBacks : NULL);
    free(k); free(v); return H(d);
}
MAC(CFDictionaryCreateMutable) {   /* (alloc, capacity, keyCallBacks, valueCallBacks) */
    return H(CFDictionaryCreateMutable(NULL, i32(a[1]), a[2] ? &kCFTypeDictionaryKeyCallBacks : NULL, a[3] ? &kCFTypeDictionaryValueCallBacks : NULL));
}
MAC(CFDictionarySetValue) { CFDictionarySetValue((CFMutableDictionaryRef)CF(a[0]), CF(a[1]), CF(a[2])); return 0; }
MAC(CFSetCreateMutable) { return H(CFSetCreateMutable(NULL, i32(a[1]), a[2] ? &kCFTypeSetCallBacks : NULL)); }
MAC(CFSetAddValue)      { CFSetAddValue((CFMutableSetRef)CF(a[0]), CF(a[1])); return 0; }
MAC(CFSetRemoveValue)   { CFSetRemoveValue((CFMutableSetRef)CF(a[0]), CF(a[1])); return 0; }
MAC(CFSetContainsValue) { return ret_bool(CFSetContainsValue(CF(a[0]), CF(a[1]))); }
MAC(CFSetGetCount)      { return (uint32_t)CFSetGetCount(CF(a[0])); }
MAC(CFRunLoopGetMain)    { return H(CFRunLoopGetMain()); }
MAC(CFRunLoopGetCurrent) { return H(CFRunLoopGetCurrent()); }
MAC(CFLocaleCopyCurrent) { return H(CFLocaleCopyCurrent()); }
MAC(CFMakeCollectable)   { return a[0]; }       /* no garbage collector: the object as it is */
MAC(CFUUIDCreate)        { return H(CFUUIDCreate(NULL)); }
MAC(CFUUIDCreateString)  { return H(CFUUIDCreateString(NULL, CF(a[1]))); }
MAC(CFStringAppendCharacters) { CFStringAppendCharacters((CFMutableStringRef)CF(a[0]), P(a[1]), i32(a[2])); return 0; }
MAC(CFStringCapitalize)  { CFStringCapitalize((CFMutableStringRef)CF(a[0]), a[1] ? CF(a[1]) : NULL); return 0; }
MAC(CFStringConvertNSStringEncodingToEncoding) { return (uint32_t)CFStringConvertNSStringEncodingToEncoding(a[0]); }
MAC(CFURLCreateStringByAddingPercentEscapes) {   /* (alloc, string, leaveUnescaped, toEscape, encoding) */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return H(CFURLCreateStringByAddingPercentEscapes(NULL, CF(a[1]), a[2] ? CF(a[2]) : NULL, a[3] ? CF(a[3]) : NULL, a[4]));
#pragma clang diagnostic pop
}
MAC(CFDictionaryGetValue) { return H(CFDictionaryGetValue(CF(a[0]), CF(a[1]))); }
MAC(CFPropertyListCreateXMLData) { return H(CFPropertyListCreateData(NULL, CF(a[1]), kCFPropertyListXMLFormat_v1_0, 0, NULL)); }
MAC(CFPreferencesCopyAppValue) { return H(CFPreferencesCopyAppValue(CF(a[0]), CF(a[1]))); }
MAC(CFPreferencesSetAppValue) { CFPreferencesSetAppValue(CF(a[0]), CF(a[1]), CF(a[2])); return 0; }
MAC(CFPreferencesAppSynchronize) { return ret_bool(CFPreferencesAppSynchronize(CF(a[0]))); }
MAC(CSCopyUserName)  { return H(CSCopyUserName(a[0] & 0xff)); }

/* ---- AppKit C functions ---- */
/* The event loop runs on the thread's own stack (m32_native_stack), like every Objective-C message: what it fires
   itself (timers, WebKit loading a page and running its scripts) would otherwise run on the program's stack, and
   JavaScriptCore stops the process when the stack is not the thread's (sanitizeStackForVM). */
typedef struct { int argc; const char **argv; uint32_t r; } appmain;
static void app_main(void *p) {
    appmain *m = p;
    /* An exception nobody catches must not unwind into the program's 32-bit frames (the unwinder cannot read them and
       the process dies with a bad access): it is caught here, reported, and the event loop goes on, as AppKit of the
       time did for exceptions raised while handling an event. */
    @try { m->r = (uint32_t)NSApplicationMain(m->argc, m->argv); return; }
    @catch (NSException *e) { fprintf(stderr, "m32: exception in the event loop: %s: %s (the app goes on)\n", e.name.UTF8String, e.reason.UTF8String); }
    for (;;) {
        @try { [NSApp run]; m->r = 0; return; }
        @catch (NSException *e) { fprintf(stderr, "m32: exception in the event loop: %s: %s (the app goes on)\n", e.name.UTF8String, e.reason.UTF8String); }
    }
}
MAC(NSApplicationMain) {
    appmain m = {(int)a[0], calloc(a[0] + 1, sizeof(char *)), 0};
    for (int i = 0; i < m.argc; i++) m.argv[i] = (const char *)P(((uint32_t *)P(a[1]))[i]);
    m32_native_stack(app_main, &m);
    return m.r;
}
MAC(NSApplicationLoad) { return ret_bool(NSApplicationLoad()); }
MAC(NSBeep)          { NSBeep(); return 0; }
MAC(NSRunAlertPanel) {   /* (title, msgFormat, default, alternate, other, ...) */
    NSAlert *al = [NSAlert new]; al.messageText = O(a[0]) ?: @"";
    if (a[1]) al.informativeText = O(m32_fmt_string(a[1], a + 5));
    if (a[2]) [al addButtonWithTitle:O(a[2])]; if (a[3]) [al addButtonWithTitle:O(a[3])]; if (a[4]) [al addButtonWithTitle:O(a[4])];
    NSModalResponse r = [al runModal]; [al release];
    return r == NSAlertFirstButtonReturn ? 1 : r == NSAlertSecondButtonReturn ? 0 : (uint32_t)-1;
}
MAC(AHRegisterHelpBook) { return 0; }      /* Help Viewer books are not registered: the program's help menu opens nothing */
MAC(SetSystemUIMode) { return (uint32_t)SetSystemUIMode(a[0], a[1]); }
MAC(GetSystemUIMode) { SystemUIMode m; SystemUIOptions o; GetSystemUIMode(&m, &o); if (a[0]) *(uint32_t *)P(a[0]) = m; if (a[1]) *(uint32_t *)P(a[1]) = o; return 0; }

/* ---- Apple events and speech recognition: not available to the program (it is told so and carries on) ---- */
MAC(NewAEEventHandlerUPP) { return a[0]; }
MAC(AEInstallEventHandler) { if (getenv("M32_TRACE")) fprintf(stderr, "m32: Apple event handler not installed\n"); return 0; }
MAC(AEGetParamPtr)   { return (uint32_t)errAEDescNotFound; }
#define SR_NONE(n) MAC(n) { return (uint32_t)-5100; }    /* kSRNotAvailable */
SR_NONE(SROpenRecognitionSystem) SR_NONE(SRNewRecognizer) SR_NONE(SRNewLanguageModel) SR_NONE(SRAddText) SR_NONE(SREmptyLanguageObject)
SR_NONE(SRGetIndexedItem) SR_NONE(SRGetProperty) SR_NONE(SRSetProperty) SR_NONE(SRSetLanguageModel) SR_NONE(SRStartListening)
SR_NONE(SRStopListening) SR_NONE(SRReleaseObject)

/* ---------------------------------------------------------------- more CoreFoundation (Scrivener)
   The NoCopy creators copy: the program's buffer may move or be freed under a native object that kept it. */
MAC(CFArrayCreate) {        /* (alloc, const void *values[] of handles, count, callbacks) */
    int32_t n = i32(a[2]); if (n < 0) n = 0;
    const void **v = calloc(n ? n : 1, sizeof *v); const uint32_t *h = P(a[1]);
    for (int32_t i = 0; i < n; i++) v[i] = CF(h[i]);
    CFArrayRef r = CFArrayCreate(NULL, v, n, arr_cb(a[3])); free(v);
    return H(r);
}
MAC(CFArrayAppendArray)    { CFArrayAppendArray((CFMutableArrayRef)CF(a[0]), CF(a[1]), CFRangeMake(i32(a[2]), i32(a[3]))); return 0; }
MAC(CFBooleanGetValue)     { return ret_bool(CFBooleanGetValue(CF(a[0]))); }
MAC(CFCopyTypeIDDescription) { return H(CFCopyTypeIDDescription(a[0])); }
MAC(CFDataCreateCopy)      { return H(CFDataCreateCopy(NULL, CF(a[1]))); }
MAC(CFDataCreateWithBytesNoCopy) { return H(CFDataCreate(NULL, P(a[1]), i32(a[2]))); }
MAC(CFStringCreateWithCStringNoCopy)     { return H(CFStringCreateWithCString(NULL, S(1), a[2])); }
MAC(CFStringCreateWithCharactersNoCopy)  { return H(CFStringCreateWithCharacters(NULL, P(a[1]), i32(a[2]))); }
MAC(CFStringCreateByCombiningStrings)    { return H(CFStringCreateByCombiningStrings(NULL, CF(a[1]), CF(a[2]))); }
MAC(CFStringGetFileSystemRepresentation) { return ret_bool(CFStringGetFileSystemRepresentation(CF(a[0]), P(a[1]), i32(a[2]))); }
MAC(CFStringGetMaximumSizeOfFileSystemRepresentation) { return (uint32_t)CFStringGetMaximumSizeOfFileSystemRepresentation(CF(a[0])); }
MAC(CFDateFormatterCreate) { return H(CFDateFormatterCreate(NULL, CF(a[1]), (CFDateFormatterStyle)i32(a[2]), (CFDateFormatterStyle)i32(a[3]))); }
MAC(CFDateFormatterCreateStringWithDate) { return H(CFDateFormatterCreateStringWithDate(NULL, CF(a[1]), CF(a[2]))); }
MAC(CFDictionaryContainsKey)   { return ret_bool(CFDictionaryContainsKey(CF(a[0]), CF(a[1]))); }
MAC(CFDictionaryCreateCopy)    { return H(CFDictionaryCreateCopy(NULL, CF(a[1]))); }
MAC(CFDictionaryCreateMutableCopy) { return H(CFDictionaryCreateMutableCopy(NULL, i32(a[1]), CF(a[2]))); }
MAC(CFDictionaryGetCount)      { return (uint32_t)CFDictionaryGetCount(CF(a[0])); }
MAC(CFDictionaryGetTypeID)     { return (uint32_t)CFDictionaryGetTypeID(); }
MAC(CFDictionaryRemoveValue)   { CFDictionaryRemoveValue((CFMutableDictionaryRef)CF(a[0]), CF(a[1])); return 0; }
MAC(CFGetAllocator)            { return 0; }          /* the default allocator, which is what 0 means */
MAC(CFURLCopyLastPathComponent) { return H(CFURLCopyLastPathComponent(CF(a[0]))); }
MAC(CFURLCopyScheme)           { return H(CFURLCopyScheme(CF(a[0]))); }
MAC(CFURLCreateCopyAppendingPathComponent) { return H(CFURLCreateCopyAppendingPathComponent(NULL, CF(a[1]), CF(a[2]), a[3] & 0xff)); }
MAC(CFBundleCreateBundlesFromDirectory) { return H(CFBundleCreateBundlesFromDirectory(NULL, CF(a[1]), CF(a[2]))); }

/* notification centers: the program's callback (center, observer, name, object, userInfo) is called through a native
   one; the observer is the program's pointer, kept as the key the program removes it by */
typedef struct cfobs { uint32_t fn, observer, center; struct cfobs *next; } cfobs;
static cfobs *g_cfobs; static pthread_mutex_t g_cfobs_lk = PTHREAD_MUTEX_INITIALIZER;
static void cfnote(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
    cfobs *o = observer;
    uint32_t w[5] = {o->center, o->observer, H(name), H(object), H(info)};
    m32_call(o->fn, w, 5);
}
MAC(CFNotificationCenterGetDistributedCenter) { return H(CFNotificationCenterGetDistributedCenter()); }
MAC(CFNotificationCenterAddObserver) {    /* (center, observer, callback, name, object, suspensionBehavior) */
    cfobs *o = calloc(1, sizeof *o); o->fn = a[2]; o->observer = a[1]; o->center = a[0];
    pthread_mutex_lock(&g_cfobs_lk); o->next = g_cfobs; g_cfobs = o; pthread_mutex_unlock(&g_cfobs_lk);
    CFNotificationCenterAddObserver(CF(a[0]), o, cfnote, CF(a[3]), CF(a[4]), (CFNotificationSuspensionBehavior)a[5]);
    return 0;
}
static void cfobs_remove(uint32_t center, uint32_t observer, CFStringRef name, const void *object, int every) {
    pthread_mutex_lock(&g_cfobs_lk);
    for (cfobs *o = g_cfobs; o; o = o->next)
        if (o->center == center && o->observer == observer) {
            if (every) CFNotificationCenterRemoveEveryObserver(CF(center), o);
            else CFNotificationCenterRemoveObserver(CF(center), o, name, object);
        }
    pthread_mutex_unlock(&g_cfobs_lk);           /* the records stay: a notification already queued may still name one */
}
MAC(CFNotificationCenterRemoveObserver)      { cfobs_remove(a[0], a[1], CF(a[2]), CF(a[3]), 0); return 0; }
MAC(CFNotificationCenterRemoveEveryObserver) { cfobs_remove(a[0], a[1], NULL, NULL, 1); return 0; }
MAC(CFNotificationCenterPostNotification)    { CFNotificationCenterPostNotification(CF(a[0]), CF(a[1]), CF(a[2]), CF(a[3]), a[4] & 0xff); return 0; }
