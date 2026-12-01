/* IDirect3DDevice9 objects, state and resources on Metal (draws are in d3d9_draw.m).
 *
 * Objects handed to the game live in low memory ({vtbl, ref, native pointer}); their Metal state lives in a native
 * struct. Texture locks return low-memory shadows that are uploaded by a blit on unlock; vertex and index buffers are
 * Metal buffers made directly over low pages. One command buffer per frame; a render pass opens lazily on the first
 * draw or clear for the bound targets and closes when targets change, an upload needs a blit, or the frame ends.
 */
#include "d3d9_priv.h"
#include <math.h>
#import <AppKit/AppKit.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

static int g_tr = -1;
#define TR(...) do { if (g_tr < 0) g_tr = getenv("PE2_TRACE_D3D") != 0; if (g_tr) fprintf(stderr, __VA_ARGS__); } while (0)
CAMetalLayer *pe2_window_layer(gp h);
__attribute__((weak)) void pe2_layer_trace(CAMetalLayer *ly);
__attribute__((weak)) int pe2_present_surface(CAMetalLayer *ly, id<MTLTexture> src, id<MTLCommandBuffer> cb, void (*draw)(id<MTLTexture>, id<MTLTexture>));
void pe2_window_size(gp h, int *cw, int *ch);
void pe2_d3d_caps(uint32_t *c);
device *g_dev;
/* the mode of an exclusive-fullscreen device, if there is one (the adapter's display mode: d3d9_api.m) */
int pe2_d3d_fullscreen_mode(uint32_t *w, uint32_t *h) {
    if (!g_dev || g_dev->pp[8] || !g_dev->pp[0] || !g_dev->pp[1]) return 0;
    *w = g_dev->pp[0]; *h = g_dev->pp[1]; return 1;
}

/* ---------------- formats (unsupported packed 16-bit formats are widened to BGRA8 on upload) ---------------- */
#define SWZ(r, g, b, a) {MTLTextureSwizzle##r, MTLTextureSwizzle##g, MTLTextureSwizzle##b, MTLTextureSwizzle##a}
static const fmtinfo FMTS[] = {
    {21, MTLPixelFormatBGRA8Unorm, 4, 1, 0, 0, 0, {0}, 0},
    {22, MTLPixelFormatBGRA8Unorm, 4, 1, 0, 0, 0, SWZ(Red, Green, Blue, One), 1},
    {23, MTLPixelFormatBGRA8Unorm, 2, 1, CV_565, 0, 0, {0}, 0},
    {24, MTLPixelFormatBGRA8Unorm, 2, 1, CV_X1555, 0, 0, {0}, 0},
    {25, MTLPixelFormatBGRA8Unorm, 2, 1, CV_1555, 0, 0, {0}, 0},
    {26, MTLPixelFormatBGRA8Unorm, 2, 1, CV_4444, 0, 0, {0}, 0},
    {28, MTLPixelFormatA8Unorm, 1, 1, 0, 0, 0, {0}, 0},
    {31, MTLPixelFormatRGB10A2Unorm, 4, 1, 0, 0, 0, {0}, 0},
    {32, MTLPixelFormatRGBA8Unorm, 4, 1, 0, 0, 0, {0}, 0},
    {34, MTLPixelFormatRG16Unorm, 4, 1, 0, 0, 0, SWZ(Red, Green, One, One), 1},
    {36, MTLPixelFormatRGBA16Unorm, 8, 1, 0, 0, 0, {0}, 0},
    {50, MTLPixelFormatR8Unorm, 1, 1, 0, 0, 0, SWZ(Red, Red, Red, One), 1},
    {51, MTLPixelFormatRG8Unorm, 2, 1, 0, 0, 0, SWZ(Red, Red, Red, Green), 1},
    {60, MTLPixelFormatRG8Snorm, 2, 1, 0, 0, 0, SWZ(Red, Green, One, One), 1},
    {63, MTLPixelFormatRGBA8Snorm, 4, 1, 0, 0, 0, {0}, 0},
    {111, MTLPixelFormatR16Float, 2, 1, 0, 0, 0, SWZ(Red, One, One, One), 1},
    {112, MTLPixelFormatRG16Float, 4, 1, 0, 0, 0, SWZ(Red, Green, One, One), 1},
    {113, MTLPixelFormatRGBA16Float, 8, 1, 0, 0, 0, {0}, 0},
    {114, MTLPixelFormatR32Float, 4, 1, 0, 0, 0, SWZ(Red, One, One, One), 1},
    {115, MTLPixelFormatRG32Float, 8, 1, 0, 0, 0, SWZ(Red, Green, One, One), 1},
    {116, MTLPixelFormatRGBA32Float, 16, 1, 0, 0, 0, {0}, 0},
    {0x31545844, MTLPixelFormatBC1_RGBA, 8, 4, 0, 0, 0, {0}, 0},
    {0x32545844, MTLPixelFormatBC2_RGBA, 16, 4, 0, 0, 0, {0}, 0},
    {0x33545844, MTLPixelFormatBC2_RGBA, 16, 4, 0, 0, 0, {0}, 0},
    {0x34545844, MTLPixelFormatBC3_RGBA, 16, 4, 0, 0, 0, {0}, 0},
    {0x35545844, MTLPixelFormatBC3_RGBA, 16, 4, 0, 0, 0, {0}, 0},
    {75, MTLPixelFormatDepth32Float_Stencil8, 4, 1, 0, 1, 1, {0}, 0},
    {77, MTLPixelFormatDepth32Float_Stencil8, 4, 1, 0, 1, 1, {0}, 0},
    {71, MTLPixelFormatDepth32Float, 4, 1, 0, 1, 0, {0}, 0},
    {80, MTLPixelFormatDepth16Unorm, 2, 1, 0, 1, 0, {0}, 0},
    {70, MTLPixelFormatDepth16Unorm, 2, 1, 0, 1, 0, {0}, 0},
    {0x5A544E49, MTLPixelFormatDepth32Float_Stencil8, 4, 1, 0, 1, 1, {0}, 0},
};
static const fmtinfo *fmt_of(uint32_t f) { for (size_t i = 0; i < sizeof FMTS / sizeof *FMTS; i++) if (FMTS[i].d3d == f) return &FMTS[i]; return 0; }

/* ---------------- objects ---------------- */
static const char *RES_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "SetPrivateData", "GetPrivateData",
                              "FreePrivateData", "SetPriority", "GetPriority", "PreLoad", "GetType"};
static const char *SURF_M[] = {"GetContainer", "GetDesc", "LockRect", "UnlockRect", "GetDC", "ReleaseDC"};
static const char *BASETEX_M[] = {"SetLOD", "GetLOD", "GetLevelCount", "SetAutoGenFilterType", "GetAutoGenFilterType", "GenerateMipSubLevels"};
static const char *TEX_M[] = {"GetLevelDesc", "GetSurfaceLevel", "LockRect", "UnlockRect", "AddDirtyRect"};
static const char *CUBE_M[] = {"GetLevelDesc", "GetCubeMapSurface", "LockRect", "UnlockRect", "AddDirtyRect"};
static const char *VOLTEX_M[] = {"GetLevelDesc", "GetVolumeLevel", "LockBox", "UnlockBox", "AddDirtyBox"};
static const char *VOLUME_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "SetPrivateData", "GetPrivateData", "FreePrivateData", "GetContainer", "GetDesc", "LockBox", "UnlockBox"};
static const char *BUF_M[] = {"Lock", "Unlock", "GetDesc"};
static const char *DECL_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "GetDeclaration"};
static const char *SHADER_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "GetFunction"};
static const char *QUERY_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "GetType", "GetDataSize", "Issue", "GetData"};
static const char *SB_M[] = {"QueryInterface", "AddRef", "Release", "GetDevice", "Capture", "Apply"};
static const char *SWAP_M[] = {"QueryInterface", "AddRef", "Release", "Present", "GetFrontBufferData", "GetBackBuffer", "GetRasterStatus", "GetDisplayMode", "GetDevice", "GetPresentParameters"};
static uint32_t vt_make(const char *iface, const char **a, int na, const char **b, int nb, const char **c, int nc) {
    const char *all[64]; int n = 0;
    for (int i = 0; i < na; i++) all[n++] = a[i];
    for (int i = 0; i < nb; i++) all[n++] = b[i];
    for (int i = 0; i < nc; i++) all[n++] = c[i];
    return com_vtable(iface, all, n);
}
static uint32_t g_vt[16];
static void vtables(void) {
    if (g_vt[1]) return;
    g_vt[K_SURF] = vt_make("D3DSurface", RES_M, 11, SURF_M, 6, 0, 0);
    g_vt[K_TEX] = vt_make("D3DTexture", RES_M, 11, BASETEX_M, 6, TEX_M, 5);
    g_vt[K_CUBE] = vt_make("D3DCube", RES_M, 11, BASETEX_M, 6, CUBE_M, 5);
    g_vt[K_VOL] = vt_make("D3DVolTex", RES_M, 11, BASETEX_M, 6, VOLTEX_M, 5);
    g_vt[K_VOLUME] = vt_make("D3DVolume", VOLUME_M, 11, 0, 0, 0, 0);
    g_vt[K_VB] = vt_make("D3DVB", RES_M, 11, BUF_M, 3, 0, 0);
    g_vt[K_IB] = vt_make("D3DIB", RES_M, 11, BUF_M, 3, 0, 0);
    g_vt[K_DECL] = vt_make("D3DDecl", DECL_M, 5, 0, 0, 0, 0);
    g_vt[K_VS] = vt_make("D3DShader", SHADER_M, 5, 0, 0, 0, 0);
    g_vt[K_PS] = g_vt[K_VS];
    g_vt[K_QUERY] = vt_make("D3DQuery", QUERY_M, 8, 0, 0, 0, 0);
    g_vt[K_SB] = vt_make("D3DStateBlock", SB_M, 6, 0, 0, 0, 0);
    g_vt[K_SWAP] = vt_make("D3DSwap", SWAP_M, 10, 0, 0, 0, 0);
}
res *res_new(int kind) {
    vtables();
    res *r = calloc(1, sizeof *r); r->kind = kind; r->ref = 1;
    uint32_t *o = lo_alloc(32, 1);
    o[0] = g_vt[kind]; o[CO_REF] = 1; uint64_t p = (uint64_t)(uintptr_t)r; memcpy(o + CO_RES, &p, 8); o[CO_KIND] = kind;
    r->obj = LO32(o);
    return r;
}
float f_of(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
uint32_t u_of(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

/* ---------------- command stream ---------------- */
void cmd_begin(device *d) {
    if (d->cmd) return;
    d->cmd = [[d->q commandBuffer] retain];
    d->submit++;
    uint64_t id_ = d->submit; device *dd = d;
    [d->cmd addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        if (cb.status == MTLCommandBufferStatusError) fprintf(stderr, "d3d: command buffer failed: %s\n", cb.error.localizedDescription.UTF8String);
        atomic_store(&dd->done, id_);
    }];
}
void enc_end(device *d) {
    if (d->enc) { [d->enc endEncoding]; [d->enc release]; d->enc = nil; }
    if (d->blit) { [d->blit endEncoding]; [d->blit release]; d->blit = nil; }
}
/* texture uploads share one blit pass until the next draw or other GPU work: a game that fills thousands of textures
   in a row (loading, or recreating its resources after Reset) made one pass and one command-buffer break each */
static id<MTLBlitCommandEncoder> blit_enc(device *d) {
    if (d->blit) return d->blit;
    enc_end(d); cmd_begin(d);
    d->blit = [[d->cmd blitCommandEncoder] retain];
    return d->blit;
}
void cmd_commit(device *d, int wait) {
    enc_end(d);
    if (d->upcmd) { [d->upblit endEncoding]; [d->upblit release]; d->upblit = nil; [d->upcmd commit]; [d->upcmd release]; d->upcmd = nil; }
    if (!d->cmd) return;
    [d->cmd commit];
    if (wait) [d->cmd waitUntilCompleted];
    [d->cmd release]; d->cmd = nil;
}
static void wait_for(device *d, uint64_t id_) {
    if (id_ == 0 || atomic_load(&d->done) >= id_) return;
    double t0 = CACurrentMediaTime(); d->n_wait++;
    if (d->cmd && id_ >= d->submit) { cmd_commit(d, 0); }
    while (atomic_load(&d->done) < id_) usleep(100);
    d->t_wait += CACurrentMediaTime() - t0;
}

/* ---------------- textures ---------------- */
static uint32_t mipcount(uint32_t w, uint32_t h, uint32_t dd) { uint32_t m = w > h ? w : h; if (dd > m) m = dd; uint32_t n = 1; while (m > 1) { m >>= 1; n++; } return n; }
static void level_dims(res *t, uint32_t l, uint32_t *w, uint32_t *h, uint32_t *dd) {
    *w = t->w >> l; *h = t->h >> l; *dd = t->kind == K_VOL ? t->d >> l : 1; if (!*w) *w = 1; if (!*h) *h = 1; if (!*dd) *dd = 1;
}
static void level_pitch(res *t, uint32_t l, uint32_t *pitch, uint32_t *rows) {
    uint32_t w, h, dd; level_dims(t, l, &w, &h, &dd);
    if (t->fi->block == 4) { *pitch = ((w + 3) / 4) * t->fi->bpp; *rows = (h + 3) / 4; }
    else { *pitch = w * t->fi->bpp; *rows = h; }
}
static res *tex_create(device *d, int kind, uint32_t w, uint32_t h, uint32_t dep, uint32_t levels, uint32_t usage, uint32_t fmt, uint32_t pool) {
    const fmtinfo *fi = fmt_of(fmt);
    if (!fi) { fprintf(stderr, "d3d: texture format %#x not supported\n", fmt); return 0; }
    if (!w) w = 1; if (!h) h = 1; if (!dep) dep = 1;
    res *t = res_new(kind);
    t->fmt = fmt; t->usage = usage; t->pool = pool; t->w = w; t->h = h; t->d = dep; t->fi = fi;
    uint32_t maxl = mipcount(w, h, kind == K_VOL ? dep : 1);
    t->levels = levels == 0 || levels > maxl ? maxl : levels;
    if (usage & 0x400) t->levels = maxl;           /* D3DUSAGE_AUTOGENMIPMAP */
    t->faces = kind == K_CUBE ? 6 : 1;
    MTLTextureDescriptor *td = [MTLTextureDescriptor new];
    td.textureType = kind == K_CUBE ? MTLTextureTypeCube : kind == K_VOL ? MTLTextureType3D : MTLTextureType2D;
    td.pixelFormat = fi->mtl; td.width = w; td.height = h; td.depth = kind == K_VOL ? dep : 1; td.mipmapLevelCount = t->levels;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    if ((usage & 3) || fi->depth) td.usage |= MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModePrivate;
    t->tex = [d->dev newTextureWithDescriptor:td];
    [td release];
    if (!t->tex) { fprintf(stderr, "d3d: newTexture %ux%u fmt %#x failed\n", w, h, fmt); return 0; }
    if (fi->has_sw) t->view = [t->tex newTextureViewWithPixelFormat:fi->mtl textureType:t->tex.textureType levels:NSMakeRange(0, t->levels) slices:NSMakeRange(0, t->faces) swizzle:fi->sw];
    else t->view = [t->tex retain];
    uint32_t nsub = t->levels * t->faces;
    t->sub_obj = calloc(nsub, 4); t->shadow = calloc(nsub, sizeof(uint8_t *)); t->pitch = calloc(nsub, 4); t->slice = calloc(nsub, 4);
    if (fi->depth || (usage & 1)) {          /* targets start defined: clear them once */
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        if (fi->depth) {
            rp.depthAttachment.texture = t->tex; rp.depthAttachment.loadAction = MTLLoadActionClear; rp.depthAttachment.clearDepth = 1.0; rp.depthAttachment.storeAction = MTLStoreActionStore;
            if (fi->stencil) { rp.stencilAttachment.texture = t->tex; rp.stencilAttachment.loadAction = MTLLoadActionClear; rp.stencilAttachment.storeAction = MTLStoreActionStore; }
        } else { rp.colorAttachments[0].texture = t->tex; rp.colorAttachments[0].loadAction = MTLLoadActionClear; rp.colorAttachments[0].storeAction = MTLStoreActionStore; rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1); }
        if (kind == K_TEX) { enc_end(d); cmd_begin(d); id<MTLRenderCommandEncoder> e = [d->cmd renderCommandEncoderWithDescriptor:rp]; [e endEncoding]; }
    }
    return t;
}
static res *surface_for(res *t, uint32_t level, uint32_t face) {
    uint32_t i = face * t->levels + level;
    if (!t->sub_obj[i]) {
        res *s = res_new(t->kind == K_VOL ? K_VOLUME : K_SURF);
        s->parent = t; s->level = level; s->face = face; s->fmt = t->fmt; s->fi = t->fi; s->usage = t->usage; s->pool = t->pool;
        uint32_t dd; level_dims(t, level, &s->w, &s->h, &dd); s->d = dd;
        s->ref = 0;
        t->sub_obj[i] = s->obj;
    }
    return R(t->sub_obj[i]);
}
static res *surf_create(device *d, uint32_t w, uint32_t h, uint32_t fmt, uint32_t usage) {
    res *t = tex_create(d, K_TEX, w, h, 1, 1, usage, fmt, 0);
    if (!t) return 0;
    /* a standalone surface (CreateOffscreenPlainSurface, CreateRenderTarget, CreateDepthStencilSurface) is a one-level
       texture the program never sees: only the surface holds a reference, so releasing it frees both. The hidden
       texture kept the reference it was made with, and no surface of this kind was ever freed: C&C 3's LAN lobby makes
       and drops hundreds a second and ran the low memory out in two minutes */
    t->ref = 0;
    res *s = surface_for(t, 0, 0); s->ref = 1;
    return s;
}
static void readback(device *d, res *t, uint32_t l, uint32_t face) {
    uint32_t i = face * t->levels + l, pitch, rows; level_pitch(t, l, &pitch, &rows);
    uint32_t w, h, dd; level_dims(t, l, &w, &h, &dd);
    if (t->fi->cv || t->fi->depth) return;
    id<MTLBuffer> b = [d->dev newBufferWithLength:pitch * rows * dd options:MTLResourceStorageModeShared];
    enc_end(d); cmd_begin(d);
    id<MTLBlitCommandEncoder> be = [d->cmd blitCommandEncoder];
    [be copyFromTexture:t->tex sourceSlice:face sourceLevel:l sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, dd)
               toBuffer:b destinationOffset:0 destinationBytesPerRow:pitch destinationBytesPerImage:pitch * rows];
    [be endEncoding];
    cmd_commit(d, 1); cmd_begin(d);
    memcpy(t->shadow[i], b.contents, pitch * rows * dd);
    [b release];
    t->gpu_dirty = 0;
}
static uint8_t *lock_sub(device *d, res *t, uint32_t l, uint32_t face, uint32_t *pitch_out, uint32_t *slice_out) {
    uint32_t i = face * t->levels + l, pitch, rows; level_pitch(t, l, &pitch, &rows);
    uint32_t w, h, dd; level_dims(t, l, &w, &h, &dd);
    if (!t->shadow[i]) { t->shadow[i] = SH_ALLOC(pitch * rows * dd); t->pitch[i] = pitch; t->slice[i] = pitch * rows; }
    if (t->gpu_dirty) { @autoreleasepool { readback(d, t, l, face); } }
    *pitch_out = pitch; if (slice_out) *slice_out = pitch * rows;
    return t->shadow[i];
}
static void convert_row(const fmtinfo *fi, const uint8_t *src, uint8_t *dst, uint32_t w) {
    const uint16_t *s = (const uint16_t *)src;
    for (uint32_t x = 0; x < w; x++) {
        uint16_t v = s[x]; uint8_t r, g, b, a;
        switch (fi->cv) {
        case CV_565: r = (v >> 11) * 255 / 31; g = ((v >> 5) & 63) * 255 / 63; b = (v & 31) * 255 / 31; a = 255; break;
        case CV_1555: a = v & 0x8000 ? 255 : 0; r = ((v >> 10) & 31) * 255 / 31; g = ((v >> 5) & 31) * 255 / 31; b = (v & 31) * 255 / 31; break;
        case CV_X1555: a = 255; r = ((v >> 10) & 31) * 255 / 31; g = ((v >> 5) & 31) * 255 / 31; b = (v & 31) * 255 / 31; break;
        default: a = (v >> 12) * 17; r = ((v >> 8) & 15) * 17; g = ((v >> 4) & 15) * 17; b = (v & 15) * 17;
        }
        dst[4 * x] = b; dst[4 * x + 1] = g; dst[4 * x + 2] = r; dst[4 * x + 3] = a;
    }
}
/* copy level l (face) from its CPU copy to the GPU texture; rc (left, top, right, bottom in pixels), when given, limits
   it to that rectangle. A game that redraws a large texture in small pieces (C&C 3 rebuilds its map textures cell by
   cell after a Reset) locks a small rectangle each time; uploading the whole level for each made thousands of uploads of
   megabytes, and coming back to the game took minutes */
static uint64_t g_up_n, g_up_bytes;   /* uploads since the last frame-rate line */
static void upload_sub_rect_(device *d, res *t, uint32_t l, uint32_t face, const int32_t *rc);
static void upload_sub_rect(device *d, res *t, uint32_t l, uint32_t face, const int32_t *rc) {
    double t0 = CACurrentMediaTime(); upload_sub_rect_(d, t, l, face, rc); d->t_up += CACurrentMediaTime() - t0;
}
static void upload_sub_rect_(device *d, res *t, uint32_t l, uint32_t face, const int32_t *rc) {
    uint32_t i = face * t->levels + l, pitch, rows; level_pitch(t, l, &pitch, &rows);
    uint32_t w, h, dd; level_dims(t, l, &w, &h, &dd);
    if (!t->shadow[i] || t->fi->depth || !t->tex) return;
    uint32_t blk = t->fi->block == 4 ? 4 : 1, x0 = 0, y0 = 0, x1 = w, y1 = h;
    if (rc && dd == 1) {
        int32_t a = rc[0], b = rc[1], c = rc[2], e = rc[3];
        if (a < 0) a = 0; if (b < 0) b = 0; if (c > (int32_t)w) c = w; if (e > (int32_t)h) e = h;
        if (a >= c || b >= e) return;
        x0 = a / blk * blk; y0 = b / blk * blk; x1 = c; y1 = e;
    }
    uint32_t bx0 = x0 / blk, by0 = y0 / blk, bx1 = (x1 + blk - 1) / blk, by1 = (y1 + blk - 1) / blk;   /* in blocks (pixels when blk is 1) */
    uint32_t nrow = by1 - by0, spitch = t->fi->cv ? (x1 - x0) * 4 : (bx1 - bx0) * t->fi->bpp, size = spitch * nrow * dd;
    /* staged in this frame's transient ring (reused once the GPU is done with the frame); only an upload too big for
       it gets a buffer of its own */
    id<MTLBuffer> b, own = nil; uint8_t *dst; uint32_t off = 0;
    if (size <= (8u << 20)) { void *p; off = ring_alloc(d, size, 256, &p, &b); dst = p; }
    else { own = b = [d->dev newBufferWithLength:size options:MTLResourceStorageModeShared]; dst = b.contents; }
    for (uint32_t z = 0; z < dd; z++) for (uint32_t y = 0; y < nrow; y++) {
        const uint8_t *src = t->shadow[i] + z * pitch * rows + (by0 + y) * pitch + bx0 * t->fi->bpp;
        uint8_t *o = dst + z * spitch * nrow + y * spitch;
        if (t->fi->cv) convert_row(t->fi, src, o, x1 - x0); else memcpy(o, src, spitch);
    }
    g_up_n++; g_up_bytes += size;
    /* A texture the open command buffer has not used is filled ahead of it, in a command buffer committed just before
       (the GPU runs them in that order), so the render pass goes on. C&C 3 updates thousands of small textures between
       draws in some scenes; each ended the pass, and the next one reloaded the whole 3456x2234 colour and depth
       targets: the game stalled for seconds (4.7 fps, sound breaking up). A texture already used by this command buffer
       is updated in order inside it, as before. */
    id<MTLBlitCommandEncoder> be;
    cmd_begin(d);
    if (t->use_seq != d->submit) {
        if (!d->upcmd) { d->upcmd = [[d->q commandBuffer] retain]; d->upblit = [[d->upcmd blitCommandEncoder] retain]; }
        be = d->upblit; d->n_preup++;
    } else { if (d->enc) d->n_break++; be = blit_enc(d); }
    [be copyFromBuffer:b sourceOffset:off sourceBytesPerRow:spitch sourceBytesPerImage:t->kind == K_VOL ? spitch * nrow : 0 sourceSize:MTLSizeMake(x1 - x0, y1 - y0, dd)
             toTexture:t->tex destinationSlice:face destinationLevel:l destinationOrigin:MTLOriginMake(x0, y0, 0)];
    if ((t->usage & 0x400) && l == 0 && t->levels > 1) [be generateMipmapsForTexture:t->tex];
    [own release];
}
static void upload_sub(device *d, res *t, uint32_t l, uint32_t face) { upload_sub_rect(d, t, l, face, 0); }
/* UnlockRect: the rectangle LockRect named, or the whole level */
static void unlock_upload(device *d, res *t, uint32_t l, uint32_t face) {
    upload_sub_rect(d, t, l, face, t->lk_part && t->lk_sub == face * t->levels + l ? t->lk_rect : 0); t->lk_part = 0;
}

/* ---------------- buffers ---------------- */
static backing *bk_new(device *d, uint32_t size) {
    for (backing **pp = &d->free_bk; *pp; pp = &(*pp)->next) {
        backing *b = *pp;
        if (b->size >= size && b->size <= size * 2 + 4096 && b->last_use <= atomic_load(&d->done)) { *pp = b->next; b->next = 0; return b; }
    }
    backing *b = calloc(1, sizeof *b);
    /* Metal wraps memory without copying only at the GPU's page size (16 KB on Apple silicon, whatever page size this
       process sees), start and length; the low heap hands out 4 KB pages, so take a little more and give back the ends.
       A buffer that could not be wrapped had no Metal buffer, and its draws were dropped */
    b->size = (size + 0x3fff) & ~0x3fffu;
    uint32_t raw = pages_alloc(b->size + 0x3000), at = (raw + 0x3fff) & ~0x3fffu;
    if (!raw) { fprintf(stderr, "d3d: out of low memory for a %u byte buffer\n", size); free(b); return 0; }
    if (at > raw) pages_free(raw, at - raw);
    if (raw + 0x3000 > at) pages_free(at + b->size, raw + 0x3000 - at);
    b->mem = P(at);
    b->buf = [d->dev newBufferWithBytesNoCopy:b->mem length:b->size options:MTLResourceStorageModeShared deallocator:nil];
    if (!b->buf) fprintf(stderr, "d3d: Metal refused a %u byte buffer at %#x\n", b->size, at);
    return b;
}
static void bk_retire(device *d, backing *b) { b->next = d->free_bk; d->free_bk = b; }

/* ---------------- device ---------------- */
static const char *DEV_M[] = {"QueryInterface","AddRef","Release","TestCooperativeLevel","GetAvailableTextureMem",
 "EvictManagedResources","GetDirect3D","GetDeviceCaps","GetDisplayMode","GetCreationParameters","SetCursorProperties",
 "SetCursorPosition","ShowCursor","CreateAdditionalSwapChain","GetSwapChain","GetNumberOfSwapChains","Reset","Present",
 "GetBackBuffer","GetRasterStatus","SetDialogBoxMode","SetGammaRamp","GetGammaRamp","CreateTexture","CreateVolumeTexture",
 "CreateCubeTexture","CreateVertexBuffer","CreateIndexBuffer","CreateRenderTarget","CreateDepthStencilSurface",
 "UpdateSurface","UpdateTexture","GetRenderTargetData","GetFrontBufferData","StretchRect","ColorFill",
 "CreateOffscreenPlainSurface","SetRenderTarget","GetRenderTarget","SetDepthStencilSurface","GetDepthStencilSurface",
 "BeginScene","EndScene","Clear","SetTransform","GetTransform","MultiplyTransform","SetViewport","GetViewport",
 "SetMaterial","GetMaterial","SetLight","GetLight","LightEnable","GetLightEnable","SetClipPlane","GetClipPlane",
 "SetRenderState","GetRenderState","CreateStateBlock","BeginStateBlock","EndStateBlock","SetClipStatus","GetClipStatus",
 "GetTexture","SetTexture","GetTextureStageState","SetTextureStageState","GetSamplerState","SetSamplerState",
 "ValidateDevice","SetPaletteEntries","GetPaletteEntries","SetCurrentTexturePalette","GetCurrentTexturePalette",
 "SetScissorRect","GetScissorRect","SetSoftwareVertexProcessing","GetSoftwareVertexProcessing","SetNPatchMode",
 "GetNPatchMode","DrawPrimitive","DrawIndexedPrimitive","DrawPrimitiveUP","DrawIndexedPrimitiveUP","ProcessVertices",
 "CreateVertexDeclaration","SetVertexDeclaration","GetVertexDeclaration","SetFVF","GetFVF","CreateVertexShader",
 "SetVertexShader","GetVertexShader","SetVertexShaderConstantF","GetVertexShaderConstantF","SetVertexShaderConstantI",
 "GetVertexShaderConstantI","SetVertexShaderConstantB","GetVertexShaderConstantB","SetStreamSource","GetStreamSource",
 "SetStreamSourceFreq","GetStreamSourceFreq","SetIndices","GetIndices","CreatePixelShader","SetPixelShader",
 "GetPixelShader","SetPixelShaderConstantF","GetPixelShaderConstantF","SetPixelShaderConstantI","GetPixelShaderConstantI",
 "SetPixelShaderConstantB","GetPixelShaderConstantB","DrawRectPatch","DrawTriPatch","DeletePatch","CreateQuery"};
static uint32_t g_dev_vt;

static void state_defaults(device *d) {
    dstate *s = &d->s; memset(s, 0, sizeof *s); d->cgen++;
    uint32_t *rs = s->rs;
    rs[7] = d->pp[9] ? 1 : 0; rs[8] = 3; rs[9] = 2; rs[14] = 1; rs[16] = 1; rs[19] = 2; rs[20] = 1; rs[22] = 3; rs[23] = 4;
    rs[25] = 8; rs[37] = u_of(1.0f); rs[38] = u_of(1.0f); rs[53] = rs[54] = rs[55] = 1; rs[56] = 8;
    rs[58] = rs[59] = 0xffffffff; rs[60] = 0xffffffff; rs[136] = 1; rs[137] = 1; rs[141] = 1; rs[142] = 1; rs[145] = 1; rs[146] = 2;
    rs[154] = u_of(1.0f); rs[155] = u_of(1.0f); rs[158] = u_of(1.0f); rs[161] = 1; rs[162] = 0xffffffff; rs[166] = u_of(64.0f);
    rs[168] = 0xf; rs[171] = 1; rs[172] = 3; rs[173] = 1; rs[178] = u_of(1.0f); rs[179] = u_of(1.0f); rs[182] = u_of(1.0f);
    rs[186] = rs[187] = rs[188] = 1; rs[189] = 8; rs[190] = rs[191] = rs[192] = 0xf; rs[193] = 0xffffffff; rs[207] = 2; rs[208] = 1; rs[209] = 1;
    for (int i = 0; i < 8; i++) {
        uint32_t *t = s->tss[i];
        t[1] = i == 0 ? 4 : 1; t[2] = 2; t[3] = 1; t[4] = i == 0 ? 2 : 1; t[5] = 2; t[6] = 1; t[11] = i; t[26] = t[27] = t[28] = 1;
    }
    for (int i = 0; i < 20; i++) { uint32_t *m = s->samp[i]; m[1] = m[2] = m[3] = 1; m[5] = m[6] = 1; m[10] = 1; }
    for (int i = 0; i < 512; i++) for (int k = 0; k < 4; k++) s->xf[i][k * 5] = 1.0f;
    for (int i = 0; i < 16; i++) s->stream_freq[i] = 1;
}
static void set_default_viewport(device *d) {
    res *t = d->rt[0];
    d->s.vp[0] = d->s.vp[1] = 0; d->s.vp[2] = t ? t->w : 640; d->s.vp[3] = t ? t->h : 480; d->s.vpz[0] = 0; d->s.vpz[1] = 1;
    d->s.scissor[0] = d->s.scissor[1] = 0; d->s.scissor[2] = d->s.vp[2]; d->s.scissor[3] = d->s.vp[3];
}
static void make_backbuffer(device *d) {
    uint32_t w = d->pp[0], h = d->pp[1];
    if (!w || !h) { int cw, ch; pe2_window_size(d->hwnd, &cw, &ch); w = cw; h = ch; d->pp[0] = w; d->pp[1] = h; }
    uint32_t f = d->pp[2] == 22 || d->pp[2] == 0 ? 21 : d->pp[2];
    d->bb = surf_create(d, w, h, f, 1);
    d->ds_auto = d->pp[9] ? surf_create(d, w, h, d->pp[10], 2) : 0;
    d->rt[0] = d->bb; d->ds = d->ds_auto;
    d->layer.drawableSize = CGSizeMake(w, h); [CATransaction flush];   /* this thread never sleeps in a run loop: send the change now;
                                                                        present() enlarges it to the screen's pixels for MetalFX */
    extern void pe2_set_mode(gp, int, int);
    if (!d->pp[8]) pe2_set_mode(d->hwnd, w, h);      /* exclusive fullscreen: the display is now this mode */
    else pe2_set_mode(d->hwnd, 0, 0);               /* windowed (again, after a Reset)  */
    set_default_viewport(d);
}
/* FXAA at present: on by default; off when the game checked for multisampling and chose none (d3d_aa_choice) */
static int aa_wanted(device *d) {
    extern int pe2_d3d_ms_queried;   /* the game asked CheckDeviceMultiSampleType (d3d9_api.m) */
    return d3d_aa_choice(getenv("PE2_AA"), d->pp[4], pe2_d3d_ms_queried);
}
COM(IDirect3D9, CreateDevice, 7) {
    @autoreleasepool {
        uint32_t ppv[14]; gp ph = pp_in(ppv, P(a[5])); uint32_t *pp = ppv;
        fprintf(stderr, "d3d: CreateDevice %ux%u fmt %u windowed %u depth %u/%u ms %u/%u\n", pp[0], pp[1], pp[2], pp[8], pp[9], pp[10], pp[4], pp[5]);
        device *d = calloc(1, sizeof *d); g_dev = d;
        d->dev = MTLCreateSystemDefaultDevice(); d->q = [d->dev newCommandQueue];
        memcpy(d->pp, pp, 56); d->hwnd = ph ? ph : a[3];
        d->layer = [pe2_window_layer(d->hwnd) retain];
        if (!d->layer) { fprintf(stderr, "d3d: no window layer\n"); return D3DERR_INVALIDCALL; }
        d->layer.device = d->dev; d->layer.pixelFormat = MTLPixelFormatBGRA8Unorm; d->layer.framebufferOnly = NO;
        d->layer.displaySyncEnabled = pp[13] != 0x80000000u && !getenv("PE2_NO_VSYNC");
        [CATransaction flush];   /* the layer's device and format reach the compositor; without it every frame was dropped (presentedTime 0) */
        d->inflight = dispatch_semaphore_create(2);
        d->libs = [NSMutableDictionary new]; d->pipes = [NSMutableDictionary new]; d->dss = [NSMutableDictionary new];
        d->samplers = [NSMutableDictionary new]; d->fvfdecls = [NSMutableDictionary new];
        for (int i = 0; i < 3; i++) d->ring[i] = [d->dev newBufferWithLength:32u << 20 options:MTLResourceStorageModeShared];
        d3d_warm_pipelines(d);
        d->post = d3d_post_new(d->dev);
        d->aa = aa_wanted(d);
        cmd_begin(d);
        make_backbuffer(d);
        state_defaults(d);
        set_default_viewport(d);   /* state_defaults clears the state, and the default viewport is the whole back buffer */
        if (!g_dev_vt) g_dev_vt = com_vtable("IDirect3DDevice9", DEV_M, 119);
        uint32_t *o = com_new(g_dev_vt, 16); d->obj = LO32(o);
        PUTOBJ(a[6], d->obj);
        fprintf(stderr, "d3d: Metal device %s\n", d->dev.name.UTF8String);
        return D3D_OK;
    }
}

#define DEV device *d = g_dev; (void)d
COM(IDirect3DDevice9, QueryInterface, 3) { PUTOBJ(a[2], a[0]); return 0; }
COM(IDirect3DDevice9, AddRef, 1) { return ++((uint32_t *)P(a[0]))[CO_REF]; }
COM(IDirect3DDevice9, Release, 1) { uint32_t *o = P(a[0]); return o[CO_REF] ? --o[CO_REF] : 0; }
/* A lost device, as Windows makes one: an exclusive-fullscreen device (Windowed = FALSE) is lost while its program is
   not the active one (Command-Tab, another Space). TestCooperativeLevel and Present then say D3DERR_DEVICELOST and Reset
   fails the same way; once the program is active again they say D3DERR_DEVICENOTRESET until it calls Reset. A game
   releases its D3DPOOL_DEFAULT resources on the first and creates them again after the Reset: without these answers it
   went on drawing with what it had just released. A windowed device is never lost. */
#define D3DERR_DEVICELOST     0x88760868u
#define D3DERR_DEVICENOTRESET 0x88760869u
static int g_lost;
static uint32_t dev_state(device *d) {
    if (!d || d->pp[8]) return D3D_OK;
    /* lost while the program is not active, as on Windows: a game releases its resources on its own deactivation and
       makes them again only through this cycle (answering "not lost" while it was merely covered crashed it). Coming
       back to the fullscreen window's Space activates the program again (w64/win.h), as switching to a fullscreen
       game does on Windows; without that it stayed lost and drew nothing. */
    if (!NSApp.isActive) { if (!g_lost && getenv("PE2_TRACE")) fprintf(stderr, "d3d: device lost (program inactive)\n"); g_lost = 1; return D3DERR_DEVICELOST; }
    return g_lost ? D3DERR_DEVICENOTRESET : D3D_OK;
}
COM(IDirect3DDevice9, TestCooperativeLevel, 1) { return dev_state(g_dev); }
COM(IDirect3DDevice9, GetAvailableTextureMem, 1) { return 768u << 20; }   /* the GeForce 8800 GTX the adapter reports */
COM(IDirect3DDevice9, EvictManagedResources, 1) { return D3D_OK; }
extern uint32_t pe2_d3d9_obj;
COM(IDirect3DDevice9, GetDirect3D, 2) { PUTOBJ(a[1], pe2_d3d9_obj); if (pe2_d3d9_obj) ((uint32_t *)P(pe2_d3d9_obj))[CO_REF]++; return pe2_d3d9_obj ? D3D_OK : D3DERR_INVALIDCALL; }
COM(IDirect3DDevice9, GetDeviceCaps, 2) { pe2_d3d_caps(P(a[1])); return D3D_OK; }
COM(IDirect3DDevice9, GetDisplayMode, 3) { DEV; uint32_t *m = P(a[2]); m[0] = d->pp[0]; m[1] = d->pp[1]; m[2] = 60; m[3] = 22; return D3D_OK; }
COM(IDirect3DDevice9, GetCreationParameters, 2) { DEV; uint32_t *c = P(a[1]); c[0] = 0; c[1] = 1; PUTPTR(A32(c + 2), d->hwnd); c[2 + sizeof(gp) / 4] = 0x40; return D3D_OK; }
COM(IDirect3DDevice9, SetCursorProperties, 4) { return D3D_OK; }
COM(IDirect3DDevice9, SetCursorPosition, 4) { return 0; }
COM(IDirect3DDevice9, ShowCursor, 2) { return 0; }
COM(IDirect3DDevice9, GetNumberOfSwapChains, 1) { return 1; }
COM(IDirect3DDevice9, SetDialogBoxMode, 2) { return D3D_OK; }
COM(IDirect3DDevice9, SetGammaRamp, 4) { return 0; }
COM(IDirect3DDevice9, GetGammaRamp, 3) { uint16_t *r = P(a[2]); for (int i = 0; i < 256; i++) r[i] = r[256 + i] = r[512 + i] = i * 257; return 0; }
COM(IDirect3DDevice9, GetRasterStatus, 3) { memset(P(a[2]), 0, 8); return D3D_OK; }
COM(IDirect3DDevice9, SetSoftwareVertexProcessing, 2) { return D3D_OK; }
COM(IDirect3DDevice9, GetSoftwareVertexProcessing, 1) { return 0; }
COM(IDirect3DDevice9, SetNPatchMode, 2) { return D3D_OK; }
COM(IDirect3DDevice9, GetNPatchMode, 1) { return 0; }
COM(IDirect3DDevice9, ValidateDevice, 2) { if (a[1]) *(uint32_t *)P(a[1]) = 1; return D3D_OK; }
COM(IDirect3DDevice9, SetPaletteEntries, 3) { return D3D_OK; }
COM(IDirect3DDevice9, GetPaletteEntries, 3) { return D3DERR_INVALIDCALL; }
COM(IDirect3DDevice9, SetCurrentTexturePalette, 2) { return D3D_OK; }
COM(IDirect3DDevice9, GetCurrentTexturePalette, 2) { *(uint32_t *)P(a[1]) = 0; return D3D_OK; }
COM(IDirect3DDevice9, SetClipStatus, 2) { return D3D_OK; }
COM(IDirect3DDevice9, GetClipStatus, 2) { memset(P(a[1]), 0, 8); return D3D_OK; }
COM(IDirect3DDevice9, BeginScene, 1) { DEV; d->in_scene = 1; return D3D_OK; }
COM(IDirect3DDevice9, EndScene, 1) { DEV; d->in_scene = 0; return D3D_OK; }
COM(IDirect3DDevice9, CreateAdditionalSwapChain, 3) { return D3DERR_NOTAVAILABLE; }
COM(IDirect3DDevice9, ProcessVertices, 7) { return D3DERR_INVALIDCALL; }
COM(IDirect3DDevice9, DrawRectPatch, 4) { return D3DERR_INVALIDCALL; }
COM(IDirect3DDevice9, DrawTriPatch, 4) { return D3DERR_INVALIDCALL; }
COM(IDirect3DDevice9, DeletePatch, 2) { return D3D_OK; }

/* ---------------- swap chain / present ---------------- */
static uint32_t swapchain(device *d) { if (!d->swap) { res *r = res_new(K_SWAP); d->swap = r->obj; } return d->swap; }
COM(IDirect3DDevice9, GetSwapChain, 3) { DEV; uint32_t s = swapchain(d); ((uint32_t *)P(s))[CO_REF]++; PUTOBJ(a[2], s); return D3D_OK; }
COM(D3DSwap, QueryInterface, 3) { PUTOBJ(a[2], a[0]); return 0; }
COM(D3DSwap, AddRef, 1) { return ++((uint32_t *)P(a[0]))[CO_REF]; }
COM(D3DSwap, Release, 1) { uint32_t *o = P(a[0]); return o[CO_REF] ? --o[CO_REF] : 0; }
COM(D3DSwap, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); ((uint32_t *)P(g_dev->obj))[CO_REF]++; return D3D_OK; }
COM(D3DSwap, GetPresentParameters, 2) { pp_out(P(a[1]), g_dev->pp, g_dev->hwnd); return D3D_OK; }
COM(D3DSwap, GetDisplayMode, 2) { DEV; uint32_t *m = P(a[1]); m[0] = d->pp[0]; m[1] = d->pp[1]; m[2] = 60; m[3] = 22; return D3D_OK; }
COM(D3DSwap, GetRasterStatus, 2) { memset(P(a[1]), 0, 8); return D3D_OK; }
COM(D3DSwap, GetBackBuffer, 4) { DEV; d->bb->ref++; PUTOBJ(a[3], d->bb->obj); return D3D_OK; }
COM(D3DSwap, GetFrontBufferData, 2) { return D3D_OK; }
static int g_frames; static double g_t0;
/* Frame dump: with PE2_SHOT_DIR set, the back buffer is written as PNG every PE2_SHOT_EVERY frames (default 300).
   This is the frame the game rendered, not a photo of the screen. */
#import <ImageIO/ImageIO.h>
#import <CoreServices/CoreServices.h>
/* PE2_SHOT_FINAL=1: the picture as shown (after FXAA and upscaling, d3d9_post.m) instead of the back buffer */
static int g_shot_final_due;
static void dump_tex(device *d, id<MTLTexture> tex, uint64_t n) {
    uint32_t w = (uint32_t)tex.width, h = (uint32_t)tex.height;
    id<MTLBuffer> b = [d->dev newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> be = [d->cmd blitCommandEncoder];
    [be copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
               toBuffer:b destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
    [be endEncoding];
    cmd_commit(d, 1); cmd_begin(d);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(b.contents, w, h, 8, w * 4, cs, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    char path[1024]; snprintf(path, sizeof path, "%s/frame_%06llu.png", getenv("PE2_SHOT_DIR"), n);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(0, (const UInt8 *)path, strlen(path), false);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL(url, kUTTypePNG, 1, 0);
    CGImageDestinationAddImage(dst, img, 0); CGImageDestinationFinalize(dst);
    CFRelease(dst); CFRelease(url); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs); [b release];
    fprintf(stderr, "d3d: wrote %s\n", path);
}
static void dump_frame(device *d, uint64_t n) {
    if (getenv("PE2_SHOT_FINAL")) { g_shot_final_due = 1; return; }
    dump_tex(d, d->bb->parent->tex, n);
}
static uint64_t g_total_frames;
uint64_t pe2_drawlog_until;   /* frames below this are logged draw by draw (PE2_DRAWLOG_TRIGGER) */
uint64_t pe2_frame_no(void) { return g_total_frames; }
static uint32_t present(device *d) {
    @autoreleasepool {
        enc_end(d); cmd_begin(d);
        g_total_frames++;
        if (g_total_frames % 600 == 2 && getenv("PE2_LAYER_TRACE") && pe2_layer_trace) pe2_layer_trace(d->layer);   /* where the game's layer is */
        /* PE2_DRAWLOG_TRIGGER=<file>: when the file appears (touch it), log every draw of the next PE2_DRAWLOG_FRAMES
           frames (60) and, with PE2_SHOT_DIR, keep every 3rd frame's picture: an artifact that comes and goes is caught
           while it happens */
        { static const char *trig = (const char *)-1; if (trig == (const char *)-1) trig = getenv("PE2_DRAWLOG_TRIGGER");
          if (trig && !access(trig, F_OK)) { unlink(trig); pe2_drawlog_until = g_total_frames + (getenv("PE2_DRAWLOG_FRAMES") ? atoi(getenv("PE2_DRAWLOG_FRAMES")) : 60); fprintf(stderr, "d3d: drawlog frames %llu..%llu\n", g_total_frames, pe2_drawlog_until); }
          if (g_total_frames < pe2_drawlog_until) { fprintf(stderr, "d3d: frame %llu\n", g_total_frames); if (getenv("PE2_SHOT_DIR") && g_total_frames % 3 == 0) dump_frame(d, g_total_frames); } }
        if (getenv("PE2_SHOT_DIR")) { int every = getenv("PE2_SHOT_EVERY") ? atoi(getenv("PE2_SHOT_EVERY")) : 300; if (every > 0 && g_total_frames % every == 0) dump_frame(d, g_total_frames); }
        /* A frame smaller than the screen is upscaled to the screen's own pixels with MetalFX (d3d9_post.m), or
           smoothed by the system where MetalFX is missing. PE2_SCALE=sharp doubles the pixels as they are instead (at
           an exact multiple the game's fixed-size text stays crisp), smooth leaves it to the system. Checked about
           once a second (the window may move to another display). */
        if (g_total_frames % 60 == 1) {
            CAMetalLayer *ly = d->layer; uint32_t fw = d->bb->parent->w, fh = d->bb->parent->h;
            int mfx = d3d_post_metalfx_ok(d->post), aa = d->aa;
            dispatch_async(dispatch_get_main_queue(), ^{
                static int force = -1; if (force < 0) { const char *e = getenv("PE2_SCALE"); force = !e ? 0 : !strcmp(e, "sharp") ? 1 : !strcmp(e, "smooth") ? 2 : !strcmp(e, "metalfx") ? 3 : 0; }
                /* the screen's real pixels: the layer keeps contentsScale 1 (user32.m), so its bounds are points and the
                   window's backing scale (2 on Retina) gives the pixels */
                id dl = ly.delegate; double sc = [dl isKindOfClass:[NSView class]] && ((NSView *)dl).window ? ((NSView *)dl).window.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor;
                double px = ly.bounds.size.width * sc, py = ly.bounds.size.height * sc;
                double r = fw && fh ? fmin(px / fw, py / fh) : 1;
                int mode = force ? force : r <= 1.01 ? 0 : 3;   /* 0 none, 1 sharp, 2 smooth, 3 metalfx */
                if (mode == 3 && !mfx) mode = 2;
                if (mode == 3 && r <= 1.01) mode = 0;
                CGSize want = mode == 3 ? CGSizeMake(round(fw * r), round(fh * r)) : CGSizeMake(fw, fh);
                NSString *filt = mode == 1 ? kCAFilterNearest : kCAFilterLinear;
                static int last_mode = -1, last_aa = -1;
                if (!CGSizeEqualToSize(ly.drawableSize, want) || ![ly.magnificationFilter isEqualToString:filt]) {
                    [CATransaction begin]; [CATransaction setDisableActions:YES]; ly.drawableSize = want; ly.magnificationFilter = filt; [CATransaction commit];
                }
                if ((mode != last_mode || aa != last_aa) && getenv("PE2_TRACE")) {
                    static const char *nm[] = {"no", "sharp", "smooth", "metalfx"};
                    fprintf(stderr, "d3d: %ux%u on %.0fx%.0f pixels (x%.2f): %s scaling, fxaa %s\n", fw, fh, px, py, r, nm[mode], aa ? "on" : "off");
                }
                last_mode = mode; last_aa = aa;
            });
        }
        if (pe2_present_surface && pe2_present_surface(d->layer, d->bb->parent->tex, d->cmd, 0)) goto shown;
        id<CAMetalDrawable> dr = [d->layer nextDrawable];
        if (dr && d3d_post_encode(d->post, d->cmd, d->bb->parent->tex, dr.texture, d->aa)) {
            if (g_shot_final_due) { dump_tex(d, dr.texture, g_total_frames); g_shot_final_due = 0; }
            [d->cmd presentDrawable:dr];
        } else if (dr) {
            id<MTLBlitCommandEncoder> be = [d->cmd blitCommandEncoder];
            res *bt = d->bb->parent;
            uint32_t w = bt->w < dr.texture.width ? bt->w : (uint32_t)dr.texture.width, h = bt->h < dr.texture.height ? bt->h : (uint32_t)dr.texture.height;
            { static int said; if (!said++) fprintf(stderr, "d3d: present %ux%u format %lu -> drawable %lux%lu format %lu\n", bt->w, bt->h, (unsigned long)bt->tex.pixelFormat, (unsigned long)dr.texture.width, (unsigned long)dr.texture.height, (unsigned long)dr.texture.pixelFormat); }
            [be copyFromTexture:bt->tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                      toTexture:dr.texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            [be endEncoding];
            if (g_shot_final_due) { dump_tex(d, dr.texture, g_total_frames); g_shot_final_due = 0; }
            if (g_total_frames % 600 == 3 && getenv("PE2_LAYER_TRACE")) [dr addPresentedHandler:^(id<MTLDrawable> x) { fprintf(stderr, "d3d: drawable presented at %.3f (0 = never shown)\n", x.presentedTime); }];
            [d->cmd presentDrawable:dr];
        }
        shown:;
        dispatch_semaphore_t sem = d->inflight;
        { double t0 = CACurrentMediaTime(); dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER); d->t_sem += CACurrentMediaTime() - t0; }   /* time the GPU kept the program waiting */
        [d->cmd addCompletedHandler:^(id<MTLCommandBuffer> cb) { if (cb.status == MTLCommandBufferStatusError) { static int said; if (said++ < 3) fprintf(stderr, "d3d: frame command buffer failed: %s\n", cb.error.localizedDescription.UTF8String); } dispatch_semaphore_signal(sem); }];   /* a failed buffer drops its frame */
        d->ring_use[d->ring_idx] = d->submit;
        cmd_commit(d, 0);
        /* next frame's transient data goes to the next ring; wait if that ring is still in use */
        d->ring_idx = (d->ring_idx + 1) % 3; d->ring_off = 0;
        wait_for(d, d->ring_use[d->ring_idx]);
        cmd_begin(d);
        g_frames++;
        double now = CACurrentMediaTime();
        if (!g_t0) g_t0 = now;
        static int stats = -1; if (stats < 0) stats = getenv("PE2_TRACE") || getenv("PE2_STATS");   /* the 5 s line: traced runs only */
        if (now - g_t0 >= 5.0) { if (stats) { extern uint64_t pe2_low_used(void); fprintf(stderr, "d3d: %.1f fps, %llu draws/frame, %llu uploads (%llu MB), low memory %llu MB, passes/frame %llu, upload breaks %llu, ahead %llu, gpu waits %llu (%.0f ms), waiting for frames %.0f ms, new pipelines %llu (%.0f ms, %llu made ahead), uploads %.0f ms, draws %.0f ms\n", g_frames / (now - g_t0), d->draws / (g_frames ? g_frames : 1), g_up_n, g_up_bytes >> 20, pe2_low_used() >> 20, d->n_pass / (g_frames ? g_frames : 1), d->n_break, d->n_preup, d->n_wait, d->t_wait * 1000, d->t_sem * 1000, d->n_pipe, d->t_pipe * 1000, d->n_warm_hit, d->t_up * 1000, d->t_draw * 1000); d->n_pass = d->n_break = d->n_preup = d->n_wait = d->n_pipe = d->n_warm_hit = 0; d->t_wait = d->t_sem = d->t_pipe = d->t_up = d->t_draw = 0; } g_up_n = g_up_bytes = 0; g_frames = 0; d->draws = 0; g_t0 = now; }
        extern void pe2_pump_events(void); extern void pe2_autoclick_frame(uint64_t);
        pe2_autoclick_frame(g_total_frames);
        pe2_pump_events();
    }
    return D3D_OK;
}
static void free_pending(device *d);   /* resource lifetime, below */
COM(IDirect3DDevice9, Present, 5) { if (dev_state(g_dev)) { pe2_pump_events(); return D3DERR_DEVICELOST; } free_pending(g_dev); return present(g_dev); }
COM(D3DSwap, Present, 6) { if (dev_state(g_dev)) { pe2_pump_events(); return D3DERR_DEVICELOST; } free_pending(g_dev); return present(g_dev); }
COM(IDirect3DDevice9, GetBackBuffer, 5) { DEV; d->bb->ref++; PUTOBJ(a[4], d->bb->obj); return D3D_OK; }
COM(IDirect3DDevice9, Reset, 2) {
    @autoreleasepool { DEV; uint32_t ppv[14]; pp_in(ppv, P(a[1])); uint32_t *pp = ppv;
    if (dev_state(d) == D3DERR_DEVICELOST) return D3DERR_DEVICELOST;   /* still in the background: Windows refuses too */
    g_lost = 0;
    fprintf(stderr, "d3d: Reset %ux%u fmt %u windowed %u ms %u/%u\n", pp[0], pp[1], pp[2], pp[8], pp[4], pp[5]);
#ifndef DAISY_W64
    if (getenv("PE2_TRACE_BURST")) pe2_trace_burst = atoi(getenv("PE2_TRACE_BURST"));
#endif
    cmd_commit(d, 1);
    memcpy(d->pp, pp, 56);
    d->aa = aa_wanted(d);
    cmd_begin(d);
    for (int i = 1; i < 4; i++) d->rt[i] = 0;
    make_backbuffer(d);
    state_defaults(d);
    set_default_viewport(d);
    return D3D_OK; }
}

/* ---------------- resource creation ---------------- */
static uint32_t out_obj(gp pp, res *r) { if (!r) return D3DERR_INVALIDCALL; PUTOBJ(pp, r->obj); return D3D_OK; }
COM(IDirect3DDevice9, CreateTexture, 9) { @autoreleasepool { DEV; TR("d3d: CreateTexture %ux%u lv %u usage %#x fmt %#x pool %u\n", a[1], a[2], a[3], a[4], a[5], a[6]); return out_obj(a[7], tex_create(d, K_TEX, a[1], a[2], 1, a[3], a[4], a[5], a[6])); } }
COM(IDirect3DDevice9, CreateVolumeTexture, 10) { @autoreleasepool { DEV; return out_obj(a[8], tex_create(d, K_VOL, a[1], a[2], a[3], a[4], a[5], a[6], a[7])); } }
COM(IDirect3DDevice9, CreateCubeTexture, 8) { @autoreleasepool { DEV; return out_obj(a[6], tex_create(d, K_CUBE, a[1], a[1], 1, a[2], a[3], a[4], a[5])); } }
COM(IDirect3DDevice9, CreateRenderTarget, 9) { @autoreleasepool { DEV; if (a[4] && getenv("PE2_TRACE")) { static int n; if (n++ < 3) fprintf(stderr, "d3d: CreateRenderTarget %ux%u ms %u (made single-sample)\n", a[1], a[2], a[4]); } return out_obj(a[7], surf_create(d, a[1], a[2], a[3], 1)); } }
COM(IDirect3DDevice9, CreateDepthStencilSurface, 9) { @autoreleasepool { DEV; if (a[4] && getenv("PE2_TRACE")) { static int n; if (n++ < 3) fprintf(stderr, "d3d: CreateDepthStencilSurface %ux%u ms %u (made single-sample)\n", a[1], a[2], a[4]); } return out_obj(a[7], surf_create(d, a[1], a[2], a[3], 2)); } }
COM(IDirect3DDevice9, CreateOffscreenPlainSurface, 7) { @autoreleasepool { DEV; return out_obj(a[5], surf_create(d, a[1], a[2], a[3], 0)); } }
static res *buf_create(device *d, int kind, uint32_t len, uint32_t usage, uint32_t fmt_or_fvf, uint32_t pool) {
    res *b = res_new(kind);
    b->size = len ? len : 4; b->usage = usage; b->fvf = fmt_or_fvf; b->fmt = fmt_or_fvf; b->pool = pool;
    b->bk = bk_new(d, b->size);
    return b->bk ? b : 0;
}
COM(IDirect3DDevice9, CreateVertexBuffer, 7) { @autoreleasepool { DEV; return out_obj(a[5], buf_create(d, K_VB, a[1], a[2], a[3], a[4])); } }
COM(IDirect3DDevice9, CreateIndexBuffer, 7) { @autoreleasepool { DEV; return out_obj(a[5], buf_create(d, K_IB, a[1], a[2], a[3], a[4])); } }

/* Resource lifetime. Release freed nothing, so every texture and buffer a game ever made stayed: their CPU copies and
   buffer memory below 4 GB (where the program's own heap is too) and their GPU textures. A game that makes and drops
   them all the time (C&C 3: thousands a session) ran the low memory out and crashed on the null an allocation
   returned. A texture (with all its surfaces) or a vertex or index buffer whose last reference is released now waits on
   a list until nothing has it bound (binding takes no reference here), then gives back its CPU copies, its GPU texture
   and its buffer memory. Work already queued keeps what it uses: command buffers retain their textures, and buffer
   memory is reused only after the GPU is done with it (bk_new, last_use). The object itself stays, so a stale handle a
   state block still holds finds an empty resource rather than freed memory. */
static res **g_pend; static uint32_t g_npend, g_cpend;
static res *top_res(res *r) { return r && (r->kind == K_SURF || r->kind == K_VOLUME) && r->parent ? r->parent : r; }
static int unreferenced(res *t) {
    if (t->ref) return 0;
    if (t->sub_obj) { uint32_t n = t->levels * (t->faces ? t->faces : 1); for (uint32_t i = 0; i < n; i++) if (t->sub_obj[i] && R(t->sub_obj[i])->ref) return 0; }
    return 1;
}
static int in_use(device *d, res *t) {
    if (!d) return 1;
    if (top_res(d->bb) == t || top_res(d->ds_auto) == t || top_res(d->ds) == t) return 1;
    for (int i = 0; i < 4; i++) if (top_res(d->rt[i]) == t) return 1;
    for (int i = 0; i < 20; i++) if (d->s.tex[i] && top_res(R(d->s.tex[i])) == t) return 1;
    for (int i = 0; i < 16; i++) if (d->s.stream[i] && R(d->s.stream[i]) == t) return 1;
    return d->s.indices && R(d->s.indices) == t;
}
static void res_released(res *r) {
    res *t = top_res(r);
    if (t->dead || !unreferenced(t)) return;
    if (t->kind != K_TEX && t->kind != K_CUBE && t->kind != K_VOL && t->kind != K_VB && t->kind != K_IB) return;
    if (g_npend == g_cpend) { g_cpend = g_cpend ? 2 * g_cpend : 256; g_pend = realloc(g_pend, g_cpend * sizeof *g_pend); }
    t->dead = 1; g_pend[g_npend++] = t;
}
static void free_pending(device *d) {   /* at each Present */
    uint32_t k = 0;
    for (uint32_t i = 0; i < g_npend; i++) {
        res *t = g_pend[i];
        if (!unreferenced(t)) { t->dead = 0; continue; }          /* referenced again */
        if (in_use(d, t)) { g_pend[k++] = t; continue; }
        if (t->kind == K_VB || t->kind == K_IB) { if (t->bk) { bk_retire(d, t->bk); t->bk = 0; } continue; }
        if (t->shadow) { uint32_t n = t->levels * (t->faces ? t->faces : 1); for (uint32_t j = 0; j < n; j++) if (t->shadow[j]) { SH_FREE(t->shadow[j]); t->shadow[j] = 0; } }
        if (t->view) { [t->view release]; t->view = nil; }
        if (t->tex) { [t->tex release]; t->tex = nil; }
    }
    g_npend = k;
}
#define RESCOMMON(I) \
    COM(I, QueryInterface, 3) { PUTOBJ(a[2], a[0]); R(a[0])->ref++; return 0; } \
    COM(I, AddRef, 1) { return ++R(a[0])->ref; } \
    COM(I, Release, 1) { res *r = R(a[0]); if (r->ref && !--r->ref) res_released(r); return r->ref; } \
    COM(I, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return D3D_OK; } \
    COM(I, SetPrivateData, 5) { return D3D_OK; } \
    COM(I, GetPrivateData, 4) { return 0x88760866u; } \
    COM(I, FreePrivateData, 2) { return D3D_OK; } \
    COM(I, SetPriority, 2) { return 0; } \
    COM(I, GetPriority, 1) { return 0; } \
    COM(I, PreLoad, 1) { return 0; }
RESCOMMON(D3DSurface) RESCOMMON(D3DTexture) RESCOMMON(D3DCube) RESCOMMON(D3DVolTex) RESCOMMON(D3DVB) RESCOMMON(D3DIB)
COM(D3DSurface, GetType, 1) { return 1; }
COM(D3DTexture, GetType, 1) { return 3; }
COM(D3DCube, GetType, 1) { return 5; }
COM(D3DVolTex, GetType, 1) { return 4; }
COM(D3DVB, GetType, 1) { return 6; }
COM(D3DIB, GetType, 1) { return 7; }
#define BASETEX(I) \
    COM(I, SetLOD, 2) { return 0; } COM(I, GetLOD, 1) { return 0; } \
    COM(I, GetLevelCount, 1) { return R(a[0])->levels; } \
    COM(I, SetAutoGenFilterType, 2) { return D3D_OK; } COM(I, GetAutoGenFilterType, 1) { return 2; } \
    COM(I, GenerateMipSubLevels, 1) { @autoreleasepool { res *t = R(a[0]); device *d = g_dev; enc_end(d); cmd_begin(d); gpu_use(d, t); if (t->levels > 1) { id<MTLBlitCommandEncoder> be = [d->cmd blitCommandEncoder]; [be generateMipmapsForTexture:t->tex]; [be endEncoding]; } return 0; } }
BASETEX(D3DTexture) BASETEX(D3DCube) BASETEX(D3DVolTex)

static void level_desc(res *t, uint32_t l, uint32_t *o) {
    uint32_t w, h, dd; level_dims(t, l, &w, &h, &dd);
    o[0] = t->fmt; o[1] = 1; o[2] = t->usage; o[3] = t->pool; o[4] = 0; o[5] = 0; o[6] = w; o[7] = h;
}
COM(D3DTexture, GetLevelDesc, 3) { res *t = R(a[0]); if (a[1] >= t->levels) return D3DERR_INVALIDCALL; level_desc(t, a[1], P(a[2])); return D3D_OK; }
COM(D3DCube, GetLevelDesc, 3) { res *t = R(a[0]); if (a[1] >= t->levels) return D3DERR_INVALIDCALL; level_desc(t, a[1], P(a[2])); return D3D_OK; }
COM(D3DVolTex, GetLevelDesc, 3) { res *t = R(a[0]); uint32_t w, h, dd; level_dims(t, a[1], &w, &h, &dd); uint32_t *o = P(a[2]); o[0] = t->fmt; o[1] = 2; o[2] = t->usage; o[3] = t->pool; o[4] = w; o[5] = h; o[6] = dd; return D3D_OK; }
COM(D3DTexture, GetSurfaceLevel, 3) { res *t = R(a[0]); if (a[1] >= t->levels) return D3DERR_INVALIDCALL; res *s = surface_for(t, a[1], 0); s->ref++; PUTOBJ(a[2], s->obj); return D3D_OK; }
COM(D3DCube, GetCubeMapSurface, 4) { res *t = R(a[0]); res *s = surface_for(t, a[2], a[1]); s->ref++; PUTOBJ(a[3], s->obj); return D3D_OK; }
COM(D3DVolTex, GetVolumeLevel, 3) { res *t = R(a[0]); res *s = surface_for(t, a[1], 0); s->ref++; PUTOBJ(a[2], s->obj); return D3D_OK; }
static uint32_t lock_rect(res *t, uint32_t l, uint32_t face, gp lr, gp rect) {
    uint32_t pitch; device *d = g_dev;
    uint8_t *p = lock_sub(d, t, l, face, &pitch, 0);
    t->lk_part = 0;
    if (rect) { int32_t *rc = P(rect); memcpy(t->lk_rect, rc, 16); t->lk_part = 1; t->lk_sub = face * t->levels + l; p += t->fi->block == 4 ? (rc[1] / 4) * pitch + (rc[0] / 4) * t->fi->bpp : rc[1] * pitch + rc[0] * t->fi->bpp; }
    uint32_t *o = P(lr); o[0] = pitch; PUTPTR(lr + sizeof(gp), p);   /* D3DLOCKED_RECT: pBits follows at pointer alignment */
    return D3D_OK;
}
COM(D3DTexture, LockRect, 5) { res *t = R(a[0]); if (a[1] >= t->levels) return D3DERR_INVALIDCALL; t->locked_off = a[4]; return lock_rect(t, a[1], 0, a[2], a[3]); }
COM(D3DTexture, UnlockRect, 2) { @autoreleasepool { res *t = R(a[0]); if (!(t->locked_off & 0x10)) unlock_upload(g_dev, t, a[1], 0); else t->lk_part = 0; return D3D_OK; } }
COM(D3DTexture, AddDirtyRect, 2) { return D3D_OK; }
COM(D3DCube, LockRect, 6) { res *t = R(a[0]); t->locked_off = a[5]; return lock_rect(t, a[2], a[1], a[3], a[4]); }
COM(D3DCube, UnlockRect, 3) { @autoreleasepool { res *t = R(a[0]); if (!(t->locked_off & 0x10)) unlock_upload(g_dev, t, a[2], a[1]); else t->lk_part = 0; return D3D_OK; } }
COM(D3DCube, AddDirtyRect, 3) { return D3D_OK; }
COM(D3DVolTex, LockBox, 5) { @autoreleasepool { res *t = R(a[0]); uint32_t pitch, slice; uint8_t *p = lock_sub(g_dev, t, a[1], 0, &pitch, &slice); uint32_t *o = P(a[2]); o[0] = pitch; o[1] = slice; PUTPTR(A32(o + 2), p); return D3D_OK; } }
COM(D3DVolTex, UnlockBox, 2) { @autoreleasepool { upload_sub(g_dev, R(a[0]), a[1], 0); return D3D_OK; } }
COM(D3DVolTex, AddDirtyBox, 2) { return D3D_OK; }
COM(D3DVolume, QueryInterface, 3) { return E_NOINTERFACE; }
COM(D3DVolume, AddRef, 1) { return ++R(a[0])->ref; }
COM(D3DVolume, Release, 1) { res *r = R(a[0]); if (r->ref) r->ref--; return r->ref; }
COM(D3DVolume, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return 0; }
COM(D3DVolume, SetPrivateData, 5) { return 0; }
COM(D3DVolume, GetPrivateData, 4) { return 0x88760866u; }
COM(D3DVolume, FreePrivateData, 2) { return 0; }
COM(D3DVolume, GetContainer, 3) { res *s = R(a[0]); PUTOBJ(a[2], s->parent->obj); return 0; }
COM(D3DVolume, GetDesc, 2) { res *s = R(a[0]); uint32_t *o = P(a[1]); o[0] = s->fmt; o[1] = 3; o[2] = s->usage; o[3] = s->pool; o[4] = s->w; o[5] = s->h; o[6] = s->d; return 0; }
COM(D3DVolume, LockBox, 4) { @autoreleasepool { res *s = R(a[0]); uint32_t pitch, slice; uint8_t *p = lock_sub(g_dev, s->parent, s->level, 0, &pitch, &slice); uint32_t *o = P(a[1]); o[0] = pitch; o[1] = slice; PUTPTR(A32(o + 2), p); return 0; } }
COM(D3DVolume, UnlockBox, 1) { @autoreleasepool { res *s = R(a[0]); upload_sub(g_dev, s->parent, s->level, 0); return 0; } }
COM(D3DSurface, GetContainer, 3) {
    res *s = R(a[0]);
    if (s->parent && s->parent->sub_obj[0] != s->obj) { PUTOBJ(a[2], s->parent->obj); return 0; }
    if (s->parent && s->parent->levels > 1) { PUTOBJ(a[2], s->parent->obj); return 0; }
    PUTOBJ(a[2], g_dev->obj); return 0;
}
COM(D3DSurface, GetDesc, 2) { res *s = R(a[0]); uint32_t *o = P(a[1]); o[0] = s->fmt; o[1] = 1; o[2] = s->usage; o[3] = s->pool; o[4] = 0; o[5] = 0; o[6] = s->w; o[7] = s->h; return 0; }
COM(D3DSurface, LockRect, 4) { res *s = R(a[0]); s->locked_off = a[3]; return lock_rect(s->parent, s->level, s->face, a[1], a[2]); }
COM(D3DSurface, UnlockRect, 1) { @autoreleasepool { res *s = R(a[0]); if (!(s->locked_off & 0x10)) unlock_upload(g_dev, s->parent, s->level, s->face); else s->parent->lk_part = 0; return 0; } }
COM(D3DSurface, GetDC, 2) { *(uint32_t *)P(a[1]) = 0x00060001; return 0; }
COM(D3DSurface, ReleaseDC, 2) { return 0; }

static uint32_t buf_lock(res *b, uint32_t off, gp pp, uint32_t flags) {
    device *d = g_dev;
    if (!b->bk && !(b->bk = bk_new(d, b->size))) return 0x8876017Cu;   /* freed after a release (free_pending): memory again; D3DERR_OUTOFVIDEOMEMORY */
    if (flags & 0x2000) {
        if (b->bk->last_use > atomic_load(&d->done)) { backing *nb = bk_new(d, b->size); if (nb) { bk_retire(d, b->bk); b->bk = nb; } }
    } else if (!(flags & 0x1000) && !(flags & 0x10)) {
        if (b->bk->last_use > atomic_load(&d->done)) wait_for(d, b->bk->last_use);
    }
    PUTPTR(pp, b->bk->mem + off);
    return D3D_OK;
}
COM(D3DVB, Lock, 5) { return buf_lock(R(a[0]), a[1], a[3], a[4]); }
COM(D3DVB, Unlock, 1) { return D3D_OK; }
COM(D3DVB, GetDesc, 2) { res *b = R(a[0]); uint32_t *o = P(a[1]); o[0] = 0; o[1] = 6; o[2] = b->usage; o[3] = b->pool; o[4] = b->size; o[5] = b->fvf; return 0; }
COM(D3DIB, Lock, 5) { return buf_lock(R(a[0]), a[1], a[3], a[4]); }
COM(D3DIB, Unlock, 1) { return D3D_OK; }
COM(D3DIB, GetDesc, 2) { res *b = R(a[0]); uint32_t *o = P(a[1]); o[0] = b->fmt; o[1] = 7; o[2] = b->usage; o[3] = b->pool; o[4] = b->size; return 0; }

/* ---------------- copies ---------------- */
/* StretchRect between rectangles of different sizes scales, as on Windows: the source rectangle is drawn into the
   destination one, point or linear filtered (D3DTEXF_POINT 1, D3DTEXF_LINEAR 2). It used to copy the top-left part
   unscaled: a game that shrinks its frame into a texture for distortion effects (heat haze, smoke, C&C 3's Tiberium
   glow) sampled a magnified corner of the screen, smeared across the whole view. */
static const char *BLIT_SRC =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "struct VO { float4 pos [[position]]; float2 uv; };\n"
    "vertex VO blit_vs(uint v [[vertex_id]], constant float4 *r [[buffer(0)]]) {\n"
    "    float2 t = float2((v & 1) ? 1.0 : 0.0, (v & 2) ? 1.0 : 0.0); VO o;\n"
    "    o.pos = float4(mix(r[0].x, r[0].z, t.x), mix(r[0].y, r[0].w, t.y), 0.0, 1.0);\n"
    "    o.uv = float2(mix(r[1].x, r[1].z, t.x), mix(r[1].y, r[1].w, t.y)); return o; }\n"
    "fragment float4 blit_fs(VO i [[stage_in]], texture2d<float> s [[texture(0)]], sampler sm [[sampler(0)]]) { return s.sample(sm, i.uv); }\n";
static int blit_scaled(device *d, res *src, uint32_t sx, uint32_t sy, uint32_t sw, uint32_t sh, res *dst, const int32_t *dr, int linear) {
    res *st = src->parent, *dt = dst->parent; gpu_use(d, st); gpu_use(d, dt);
    if (!st->tex || !dt->tex || st->fi->depth || dt->fi->depth || !(dt->tex.usage & MTLTextureUsageRenderTarget) || st->tex.textureType != MTLTextureType2D && st->tex.textureType != MTLTextureTypeCube) return 0;
    static NSMutableDictionary *pipes; static id<MTLSamplerState> smp[2]; static id<MTLLibrary> lib;
    if (!lib) { NSError *e = nil; lib = [d->dev newLibraryWithSource:@(BLIT_SRC) options:nil error:&e]; if (!lib) { fprintf(stderr, "d3d: StretchRect shader: %s\n", e.localizedDescription.UTF8String); return 0; } }
    if (!pipes) pipes = [NSMutableDictionary new];
    NSNumber *key = @(dt->tex.pixelFormat); id<MTLRenderPipelineState> ps = pipes[key];
    if (!ps) {
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        id<MTLFunction> vf = [lib newFunctionWithName:@"blit_vs"], ff = [lib newFunctionWithName:@"blit_fs"];
        pd.vertexFunction = vf; pd.fragmentFunction = ff; pd.colorAttachments[0].pixelFormat = dt->tex.pixelFormat;
        NSError *e = nil; ps = [d->dev newRenderPipelineStateWithDescriptor:pd error:&e];
        [vf release]; [ff release]; [pd release];
        if (!ps) { fprintf(stderr, "d3d: StretchRect pipeline: %s\n", e.localizedDescription.UTF8String); return 0; }
        pipes[key] = ps; [ps release];
    }
    if (!smp[linear]) { MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new]; sd.minFilter = sd.magFilter = linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge; smp[linear] = [d->dev newSamplerStateWithDescriptor:sd]; [sd release]; }
    /* the source level as a 2D view (a cube face, a mip level), the destination level and face as the attachment */
    id<MTLTexture> sv = [st->tex newTextureViewWithPixelFormat:st->tex.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(src->level, 1) slices:NSMakeRange(src->face, 1)];
    if (!sv) return 0;
    uint32_t SW = src->w, SH = src->h, DW = dst->w, DH = dst->h;
    float r[8] = { (float)dr[0] / DW * 2 - 1, 1 - (float)dr[1] / DH * 2, (float)dr[2] / DW * 2 - 1, 1 - (float)dr[3] / DH * 2,
                   (float)sx / SW, (float)sy / SH, (float)(sx + sw) / SW, (float)(sy + sh) / SH };
    enc_end(d); cmd_begin(d);
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dt->tex; rp.colorAttachments[0].level = dst->level; rp.colorAttachments[0].slice = dst->face;
    rp.colorAttachments[0].loadAction = MTLLoadActionLoad; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [d->cmd renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:ps]; [e setVertexBytes:r length:sizeof r atIndex:0];
    [e setFragmentTexture:sv atIndex:0]; [e setFragmentSamplerState:smp[linear] atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e endEncoding]; [sv release];
    dt->gpu_dirty = 1; return 1;
}
static void blit_copy_f(device *d, res *src, const int32_t *sr, res *dst, const int32_t *dr, uint32_t filter);
static void blit_copy(device *d, res *src, const int32_t *sr, res *dst, const int32_t *dr) { blit_copy_f(d, src, sr, dst, dr, 2); }
static void blit_copy_f(device *d, res *src, const int32_t *sr, res *dst, const int32_t *dr, uint32_t filter) {
    res *st = src->parent, *dt = dst->parent;
    uint32_t sx = sr ? sr[0] : 0, sy = sr ? sr[1] : 0, w = sr ? sr[2] - sr[0] : src->w, h = sr ? sr[3] - sr[1] : src->h;
    uint32_t dx = dr ? dr[0] : 0, dy = dr ? dr[1] : 0;
    int32_t full[4] = {0, 0, (int32_t)dst->w, (int32_t)dst->h};
    if (!dr && sr && (w != dst->w || h != dst->h)) dr = full;                     /* no destination rectangle: all of it */
    if (!dr && !sr && (src->w != dst->w || src->h != dst->h)) dr = full;
    if (dr && ((uint32_t)(dr[2] - dr[0]) != w || (uint32_t)(dr[3] - dr[1]) != h)) {
        if (blit_scaled(d, src, sx, sy, w, h, dst, dr, filter != 1)) return;
        static int warned; if (!warned++) fprintf(stderr, "d3d: scaled StretchRect copies unscaled (first %ux%u -> %dx%d)\n", w, h, dr[2] - dr[0], dr[3] - dr[1]);
        if ((uint32_t)(dr[2] - dr[0]) < w) w = dr[2] - dr[0];
        if ((uint32_t)(dr[3] - dr[1]) < h) h = dr[3] - dr[1];
    }
    if (!sr && !dr && (src->w != dst->w || src->h != dst->h)) { w = src->w < dst->w ? src->w : dst->w; h = src->h < dst->h ? src->h : dst->h; }
    if (st->fi->mtl != dt->fi->mtl) { static int warned2; if (!warned2++) fprintf(stderr, "d3d: copy between formats %#x -> %#x skipped\n", st->fmt, dt->fmt); return; }
    if (sx + w > src->w) w = src->w - sx; if (sy + h > src->h) h = src->h - sy;
    if (dx + w > dst->w) w = dst->w - dx; if (dy + h > dst->h) h = dst->h - dy;
    enc_end(d); cmd_begin(d); gpu_use(d, st); gpu_use(d, dt);
    id<MTLBlitCommandEncoder> be = [d->cmd blitCommandEncoder];
    [be copyFromTexture:st->tex sourceSlice:src->face sourceLevel:src->level sourceOrigin:MTLOriginMake(sx, sy, 0) sourceSize:MTLSizeMake(w, h, 1)
              toTexture:dt->tex destinationSlice:dst->face destinationLevel:dst->level destinationOrigin:MTLOriginMake(dx, dy, 0)];
    [be endEncoding];
    dt->gpu_dirty = 1;
}
COM(IDirect3DDevice9, StretchRect, 6) { @autoreleasepool { DEV; blit_copy_f(d, R(a[1]), a[2] ? P(a[2]) : 0, R(a[3]), a[4] ? P(a[4]) : 0, a[5]); return 0; } }
/* (this, src surface, src RECT or 0 = all, dst surface, dst POINT or 0 = 0,0): the rectangle, clipped to both surfaces,
   in whole blocks for compressed formats */
COM(IDirect3DDevice9, UpdateSurface, 5) {
    @autoreleasepool { DEV; res *s = R(a[1]), *t = R(a[3]);
    if (!s || !t || !s->fi || !t->fi || !s->parent || !t->parent) return D3DERR_INVALIDCALL;
    int32_t r[4] = {0, 0, (int32_t)s->w, (int32_t)s->h}; if (a[2]) memcpy(r, P(a[2]), 16);
    int32_t dx = 0, dy = 0; if (a[4]) { int32_t *pt = P(a[4]); dx = pt[0]; dy = pt[1]; }
    if (r[0] < 0) r[0] = 0; if (r[1] < 0) r[1] = 0; if (r[2] > (int32_t)s->w) r[2] = s->w; if (r[3] > (int32_t)s->h) r[3] = s->h;
    if (dx < 0 || dy < 0) return D3DERR_INVALIDCALL;
    int32_t w = r[2] - r[0], h = r[3] - r[1];
    if (w > (int32_t)t->w - dx) w = (int32_t)t->w - dx; if (h > (int32_t)t->h - dy) h = (int32_t)t->h - dy;
    if (w <= 0 || h <= 0) return D3D_OK;
    uint32_t sp, dp; uint8_t *sm = lock_sub(d, s->parent, s->level, s->face, &sp, 0), *dm = lock_sub(d, t->parent, t->level, t->face, &dp, 0);
    if (!sm || !dm) return D3DERR_INVALIDCALL;
    uint32_t blk = s->fi->block ? s->fi->block : 1, unit = s->fi->bpp;
    uint32_t rows = (uint32_t)(h + blk - 1) / blk, bytes = (uint32_t)(w + blk - 1) / blk * unit;
    for (uint32_t y = 0; y < rows; y++)
        memcpy(dm + (dy / blk + y) * dp + (dx / blk) * unit, sm + (r[1] / blk + y) * sp + (r[0] / blk) * unit, bytes);
    upload_sub(d, t->parent, t->level, t->face); return 0; }
}
COM(IDirect3DDevice9, UpdateTexture, 3) {
    @autoreleasepool { DEV; res *s = R(a[1]), *t = R(a[2]);
    for (uint32_t f = 0; f < t->faces; f++) for (uint32_t l = 0; l < t->levels && l < s->levels; l++) {
        uint32_t sp, dp, sl, dl; uint8_t *sm = lock_sub(d, s, l, f, &sp, &sl), *dm = lock_sub(d, t, l, f, &dp, &dl);
        memcpy(dm, sm, sl < dl ? sl : dl); upload_sub(d, t, l, f);
    }
    return 0; }
}
COM(IDirect3DDevice9, GetRenderTargetData, 3) {
    @autoreleasepool { DEV; res *s = R(a[1]), *t = R(a[2]);
    if (!s || !t || !s->parent || !t->parent) return D3DERR_INVALIDCALL;
    uint32_t sp, dp; s->parent->gpu_dirty = 1; uint8_t *sm = lock_sub(d, s->parent, s->level, s->face, &sp, 0), *dm = lock_sub(d, t->parent, t->level, t->face, &dp, 0);
    if (!sm || !dm) return D3DERR_INVALIDCALL;
    for (uint32_t y = 0; y < s->h && y < t->h; y++) memcpy(dm + y * dp, sm + y * sp, sp < dp ? sp : dp);
    return 0; }
}
COM(IDirect3DDevice9, GetFrontBufferData, 3) { return D3D_OK; }
COM(IDirect3DDevice9, ColorFill, 4) {
    @autoreleasepool { DEV; res *s = R(a[1]); uint32_t c = a[3];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = s->parent->tex; rp.colorAttachments[0].level = s->level; rp.colorAttachments[0].slice = s->face;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0, (c >> 24) / 255.0);
    enc_end(d); cmd_begin(d); gpu_use(d, s->parent);
    id<MTLRenderCommandEncoder> e = [d->cmd renderCommandEncoderWithDescriptor:rp]; [e endEncoding];
    s->parent->gpu_dirty = 1; return 0; }
}

/* ---------------- targets and passes ---------------- */
COM(IDirect3DDevice9, SetRenderTarget, 3) {
    DEV; if (a[1] > 3) return D3DERR_INVALIDCALL;
    res *s = R(a[2]);
    if (!s && a[1] == 0) return D3DERR_INVALIDCALL;
    if (d->rt[a[1]] != s) { enc_end(d); d->rt[a[1]] = s; }
    if (a[1] == 0) set_default_viewport(d);
    { extern uint64_t pe2_frame_no(void); static long dl = -2; if (dl == -2) dl = getenv("PE2_DRAWLOG_FRAME") ? atol(getenv("PE2_DRAWLOG_FRAME")) : -1;
      if (dl >= 0 && pe2_frame_no() == (uint64_t)dl) fprintf(stderr, "setrt: %u -> %s %ux%u\n", a[1], s ? (s == d->bb ? "BB" : "offscreen") : "none", s ? s->w : 0, s ? s->h : 0); }
    return D3D_OK;
}
COM(IDirect3DDevice9, GetRenderTarget, 3) { DEV; res *s = a[1] < 4 ? d->rt[a[1]] : 0; if (!s) return 0x8876086Cu; s->ref++; PUTOBJ(a[2], s->obj); return 0; }
COM(IDirect3DDevice9, SetDepthStencilSurface, 2) { DEV; res *s = R(a[1]); if (d->ds != s) { enc_end(d); d->ds = s; } return 0; }
COM(IDirect3DDevice9, GetDepthStencilSurface, 2) { DEV; if (!d->ds) { *(uint32_t *)P(a[1]) = 0; return 0x8876086Cu; } d->ds->ref++; PUTOBJ(a[1], d->ds->obj); return 0; }
void begin_pass(device *d) {
    if (d->enc) return;
    enc_end(d); cmd_begin(d);
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    for (int i = 0; i < 4; i++) {
        res *s = d->rt[i]; if (!s) continue;
        rp.colorAttachments[i].texture = s->parent->tex; rp.colorAttachments[i].level = s->level; rp.colorAttachments[i].slice = s->face;
        rp.colorAttachments[i].storeAction = MTLStoreActionStore; gpu_use(d, s->parent);
        if (d->clear_flags & 1) { rp.colorAttachments[i].loadAction = MTLLoadActionClear; rp.colorAttachments[i].clearColor = MTLClearColorMake(d->clear_color[0], d->clear_color[1], d->clear_color[2], d->clear_color[3]); }
        else rp.colorAttachments[i].loadAction = MTLLoadActionLoad;
        s->parent->gpu_dirty = 1;
    }
    res *ds = d->ds;
    if (ds && ds->w >= d->rt[0]->w && ds->h >= d->rt[0]->h) {
        rp.depthAttachment.texture = ds->parent->tex; rp.depthAttachment.storeAction = MTLStoreActionStore; gpu_use(d, ds->parent);
        if (d->clear_flags & 2) { rp.depthAttachment.loadAction = MTLLoadActionClear; rp.depthAttachment.clearDepth = d->clear_z; }
        else rp.depthAttachment.loadAction = MTLLoadActionLoad;
        if (ds->fi->stencil) {
            rp.stencilAttachment.texture = ds->parent->tex; rp.stencilAttachment.storeAction = MTLStoreActionStore;
            if (d->clear_flags & 4) { rp.stencilAttachment.loadAction = MTLLoadActionClear; rp.stencilAttachment.clearStencil = d->clear_stencil; }
            else rp.stencilAttachment.loadAction = MTLLoadActionLoad;
        }
    }
    d->clear_flags = 0;
    d->enc = [[d->cmd renderCommandEncoderWithDescriptor:rp] retain]; d->n_pass++;
    memset(&d->ec, 0, sizeof d->ec); [d->enc setFrontFacingWinding:MTLWindingClockwise];
}
COM(IDirect3DDevice9, Clear, 7) {
    @autoreleasepool { DEV;
    uint32_t flags = a[3], c = a[4];
    if (!d->ds) flags &= 1; else if (!d->ds->fi->stencil) flags &= 3;
    enc_end(d);
    d->clear_flags |= flags & 7;
    if (flags & 1) { d->clear_color[0] = ((c >> 16) & 255) / 255.0f; d->clear_color[1] = ((c >> 8) & 255) / 255.0f; d->clear_color[2] = (c & 255) / 255.0f; d->clear_color[3] = (c >> 24) / 255.0f; }
    if (flags & 2) d->clear_z = f_of(a[5]);
    if (flags & 4) d->clear_stencil = a[6];
    if (a[1]) { static int w; if (!w++) fprintf(stderr, "d3d: Clear with %u rects treated as a full clear\n", a[1]); }
    { extern uint64_t pe2_frame_no(void); static long dl = -2; if (dl == -2) dl = getenv("PE2_DRAWLOG_FRAME") ? atol(getenv("PE2_DRAWLOG_FRAME")) : -1;
      if (dl >= 0 && pe2_frame_no() == (uint64_t)dl) fprintf(stderr, "clear: flags %u color %08x rt %s %ux%u\n", a[3], c, d->rt[0] == d->bb ? "BB" : "offscreen", d->rt[0]->w, d->rt[0]->h); }
    begin_pass(d);
    return D3D_OK; }
}

/* ---------------- state ---------------- */
static dstate *ST(device *d) { return d->rec ? &d->rec->s : &d->s; }
static smask *MK(device *d) { return d->rec ? &d->rec->m : 0; }
COM(IDirect3DDevice9, SetRenderState, 3) { DEV; if (a[1] < 256) { ST(d)->rs[a[1]] = a[2]; if (MK(d)) MK(d)->rs[a[1]] = 1; } return 0; }
COM(IDirect3DDevice9, GetRenderState, 3) { DEV; *(uint32_t *)P(a[2]) = a[1] < 256 ? d->s.rs[a[1]] : 0; return 0; }
COM(IDirect3DDevice9, SetTextureStageState, 4) { DEV; if (a[1] < 8 && a[2] < 33) { ST(d)->tss[a[1]][a[2]] = a[3]; if (MK(d)) MK(d)->tss[a[1]][a[2]] = 1; } return 0; }
COM(IDirect3DDevice9, GetTextureStageState, 4) { DEV; *(uint32_t *)P(a[3]) = a[1] < 8 && a[2] < 33 ? d->s.tss[a[1]][a[2]] : 0; return 0; }
static int samp_idx(uint32_t s) { return s < 16 ? (int)s : s >= 257 && s <= 260 ? (int)(16 + s - 257) : -1; }
COM(IDirect3DDevice9, SetSamplerState, 4) { DEV; int i = samp_idx(a[1]); if (i >= 0 && a[2] < 14) { ST(d)->samp[i][a[2]] = a[3]; if (MK(d)) MK(d)->samp[i][a[2]] = 1; } return 0; }
COM(IDirect3DDevice9, GetSamplerState, 4) { DEV; int i = samp_idx(a[1]); *(uint32_t *)P(a[3]) = i >= 0 && a[2] < 14 ? d->s.samp[i][a[2]] : 0; return 0; }
COM(IDirect3DDevice9, SetTexture, 3) { DEV; int i = samp_idx(a[1]); if (i >= 0) { ST(d)->tex[i] = a[2]; if (MK(d)) MK(d)->tex[i] = 1; } return 0; }
COM(IDirect3DDevice9, GetTexture, 3) { DEV; int i = samp_idx(a[1]); uint32_t t = i >= 0 ? d->s.tex[i] : 0; if (t) R(t)->ref++; PUTOBJ(a[2], t); return 0; }
COM(IDirect3DDevice9, SetTransform, 3) { DEV; if (a[1] < 512) { memcpy(ST(d)->xf[a[1]], P(a[2]), 64); if (MK(d)) MK(d)->xf[a[1]] = 1; } return 0; }
COM(IDirect3DDevice9, GetTransform, 3) { DEV; if (a[1] < 512) memcpy(P(a[2]), d->s.xf[a[1]], 64); return 0; }
COM(IDirect3DDevice9, MultiplyTransform, 3) {
    DEV; if (a[1] >= 512) return 0; float *m = d->s.xf[a[1]], *n = P(a[2]), r[16];
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) { r[i * 4 + j] = 0; for (int k = 0; k < 4; k++) r[i * 4 + j] += m[i * 4 + k] * n[k * 4 + j]; }
    memcpy(m, r, 64); return 0;
}
COM(IDirect3DDevice9, SetViewport, 2) { DEV; uint32_t *v = P(a[1]); memcpy(ST(d)->vp, v, 16); ST(d)->vpz[0] = f_of(v[4]); ST(d)->vpz[1] = f_of(v[5]); if (MK(d)) MK(d)->vp = 1; return 0; }
COM(IDirect3DDevice9, GetViewport, 2) { DEV; uint32_t *v = P(a[1]); memcpy(v, d->s.vp, 16); v[4] = u_of(d->s.vpz[0]); v[5] = u_of(d->s.vpz[1]); return 0; }
COM(IDirect3DDevice9, SetScissorRect, 2) { DEV; memcpy(ST(d)->scissor, P(a[1]), 16); if (MK(d)) MK(d)->scissor = 1; return 0; }
COM(IDirect3DDevice9, GetScissorRect, 2) { DEV; memcpy(P(a[1]), d->s.scissor, 16); return 0; }
COM(IDirect3DDevice9, SetMaterial, 2) { DEV; memcpy(ST(d)->material, P(a[1]), 68); if (MK(d)) MK(d)->material = 1; return 0; }
COM(IDirect3DDevice9, GetMaterial, 2) { DEV; memcpy(P(a[1]), d->s.material, 68); return 0; }
COM(IDirect3DDevice9, SetLight, 3) { return 0; }
COM(IDirect3DDevice9, GetLight, 3) { memset(P(a[2]), 0, 104); return 0; }
COM(IDirect3DDevice9, LightEnable, 3) { return 0; }
COM(IDirect3DDevice9, GetLightEnable, 3) { *(uint32_t *)P(a[2]) = 0; return 0; }
COM(IDirect3DDevice9, SetClipPlane, 3) { DEV; if (a[1] < 6) { memcpy(ST(d)->clip[a[1]], P(a[2]), 16); if (MK(d)) MK(d)->clip[a[1]] = 1; } return 0; }
COM(IDirect3DDevice9, GetClipPlane, 3) { DEV; if (a[1] < 6) memcpy(P(a[2]), d->s.clip[a[1]], 16); return 0; }
COM(IDirect3DDevice9, SetStreamSource, 5) {
    DEV; if (a[1] >= 16) return D3DERR_INVALIDCALL;
    dstate *s = ST(d); s->stream[a[1]] = a[2]; s->stream_off[a[1]] = a[3]; s->stream_stride[a[1]] = a[4]; if (MK(d)) MK(d)->stream[a[1]] = 1; return 0;
}
COM(IDirect3DDevice9, GetStreamSource, 5) { DEV; uint32_t i = a[1] & 15; PUTOBJ(a[2], d->s.stream[i]); if (d->s.stream[i]) R(d->s.stream[i])->ref++; *(uint32_t *)P(a[3]) = d->s.stream_off[i]; *(uint32_t *)P(a[4]) = d->s.stream_stride[i]; return 0; }
COM(IDirect3DDevice9, SetStreamSourceFreq, 3) { DEV; if (a[1] < 16) { ST(d)->stream_freq[a[1]] = a[2]; if (MK(d)) MK(d)->streamfreq[a[1]] = 1; } return 0; }
COM(IDirect3DDevice9, GetStreamSourceFreq, 3) { DEV; *(uint32_t *)P(a[2]) = d->s.stream_freq[a[1] & 15]; return 0; }
COM(IDirect3DDevice9, SetIndices, 2) { DEV; ST(d)->indices = a[1]; if (MK(d)) MK(d)->indices = 1; return 0; }
COM(IDirect3DDevice9, GetIndices, 2) { DEV; if (d->s.indices) R(d->s.indices)->ref++; PUTOBJ(a[1], d->s.indices); return 0; }
COM(IDirect3DDevice9, SetVertexDeclaration, 2) { DEV; ST(d)->decl = a[1]; ST(d)->fvf = 0; if (MK(d)) MK(d)->decl = 1; return 0; }
COM(IDirect3DDevice9, GetVertexDeclaration, 2) { DEV; PUTOBJ(a[1], d->s.decl); return 0; }
COM(IDirect3DDevice9, SetFVF, 2) { DEV; ST(d)->fvf = a[1]; ST(d)->decl = 0; if (MK(d)) MK(d)->fvf = 1; return 0; }
COM(IDirect3DDevice9, GetFVF, 2) { DEV; *(uint32_t *)P(a[1]) = d->s.fvf; return 0; }
COM(IDirect3DDevice9, SetVertexShader, 2) { DEV; ST(d)->vs = a[1]; if (MK(d)) MK(d)->vs = 1; return 0; }
COM(IDirect3DDevice9, GetVertexShader, 2) { DEV; PUTOBJ(a[1], d->s.vs); if (d->s.vs) R(d->s.vs)->ref++; return 0; }
COM(IDirect3DDevice9, SetPixelShader, 2) { DEV; ST(d)->ps = a[1]; if (MK(d)) MK(d)->ps = 1; return 0; }
COM(IDirect3DDevice9, GetPixelShader, 2) { DEV; PUTOBJ(a[1], d->s.ps); if (d->s.ps) R(d->s.ps)->ref++; return 0; }
#define CONSTS(NAME, field, lim, width) \
    COM(IDirect3DDevice9, Set##NAME, 4) { DEV; if (a[1] + a[3] > lim) return D3DERR_INVALIDCALL; memcpy(ST(d)->field[a[1]], P(a[2]), a[3] * width); d->cgen++; if (MK(d)) memset(MK(d)->field + a[1], 1, a[3]); return 0; } \
    COM(IDirect3DDevice9, Get##NAME, 4) { DEV; if (a[1] + a[3] > lim) return D3DERR_INVALIDCALL; memcpy(P(a[2]), d->s.field[a[1]], a[3] * width); return 0; }
CONSTS(VertexShaderConstantF, vsf, 256, 16)
CONSTS(PixelShaderConstantF, psf, 224, 16)
CONSTS(VertexShaderConstantI, vsi, 16, 16)
CONSTS(PixelShaderConstantI, psi, 16, 16)
COM(IDirect3DDevice9, SetVertexShaderConstantB, 4) { DEV; if (a[1] + a[3] > 16) return D3DERR_INVALIDCALL; memcpy(&ST(d)->vsb[a[1]], P(a[2]), a[3] * 4); d->cgen++; if (MK(d)) memset(MK(d)->vsb + a[1], 1, a[3]); return 0; }
COM(IDirect3DDevice9, GetVertexShaderConstantB, 4) { DEV; memcpy(P(a[2]), &d->s.vsb[a[1] & 15], a[3] * 4); return 0; }
COM(IDirect3DDevice9, SetPixelShaderConstantB, 4) { DEV; if (a[1] + a[3] > 16) return D3DERR_INVALIDCALL; memcpy(&ST(d)->psb[a[1]], P(a[2]), a[3] * 4); d->cgen++; if (MK(d)) memset(MK(d)->psb + a[1], 1, a[3]); return 0; }
COM(IDirect3DDevice9, GetPixelShaderConstantB, 4) { DEV; memcpy(P(a[2]), &d->s.psb[a[1] & 15], a[3] * 4); return 0; }

/* ---------------- state blocks ---------------- */
static void sb_apply(device *d, sblock *b, int capture) {
    d->cgen++;
    dstate *src = capture ? &d->s : &b->s, *dst = capture ? &b->s : &d->s; smask *m = &b->m;
    for (int i = 0; i < 256; i++) if (m->rs[i]) dst->rs[i] = src->rs[i];
    for (int i = 0; i < 8; i++) for (int k = 0; k < 33; k++) if (m->tss[i][k]) dst->tss[i][k] = src->tss[i][k];
    for (int i = 0; i < 20; i++) { for (int k = 0; k < 14; k++) if (m->samp[i][k]) dst->samp[i][k] = src->samp[i][k]; if (m->tex[i]) dst->tex[i] = src->tex[i]; }
    for (int i = 0; i < 16; i++) {
        if (m->stream[i]) { dst->stream[i] = src->stream[i]; dst->stream_off[i] = src->stream_off[i]; dst->stream_stride[i] = src->stream_stride[i]; }
        if (m->streamfreq[i]) dst->stream_freq[i] = src->stream_freq[i];
        if (m->vsi[i]) memcpy(dst->vsi[i], src->vsi[i], 16);
        if (m->psi[i]) memcpy(dst->psi[i], src->psi[i], 16);
        if (m->vsb[i]) dst->vsb[i] = src->vsb[i];
        if (m->psb[i]) dst->psb[i] = src->psb[i];
    }
    for (int i = 0; i < 256; i++) if (m->vsf[i]) memcpy(dst->vsf[i], src->vsf[i], 16);
    for (int i = 0; i < 224; i++) if (m->psf[i]) memcpy(dst->psf[i], src->psf[i], 16);
    for (int i = 0; i < 512; i++) if (m->xf[i]) memcpy(dst->xf[i], src->xf[i], 64);
    for (int i = 0; i < 6; i++) if (m->clip[i]) memcpy(dst->clip[i], src->clip[i], 16);
    if (m->indices) dst->indices = src->indices;
    if (m->decl) dst->decl = src->decl;
    if (m->fvf) dst->fvf = src->fvf;
    if (m->vs) dst->vs = src->vs;
    if (m->ps) dst->ps = src->ps;
    if (m->vp) { memcpy(dst->vp, src->vp, sizeof dst->vp); memcpy(dst->vpz, src->vpz, 8); }
    if (m->scissor) memcpy(dst->scissor, src->scissor, 16);
    if (m->material) memcpy(dst->material, src->material, 68);
}
COM(IDirect3DDevice9, CreateStateBlock, 3) {
    DEV; res *r = res_new(K_SB); sblock *b = calloc(1, sizeof *b); r->sb = b;
    memset(&b->m, 1, sizeof b->m);
    sb_apply(d, b, 1);
    PUTOBJ(a[2], r->obj); return 0;
}
/* As in D3D9: a BeginStateBlock while already recording is refused and the outer recording continues (replacing
   it lost the outer block, so its End restored nothing and an effect pass's COLORWRITEENABLE 0 stuck) */
COM(IDirect3DDevice9, BeginStateBlock, 1) { DEV; if (d->rec) return D3DERR_INVALIDCALL; sblock *b = calloc(1, sizeof *b); b->s = d->s; d->rec = b; return 0; }
COM(IDirect3DDevice9, EndStateBlock, 2) { DEV; if (!d->rec) return D3DERR_INVALIDCALL; res *r = res_new(K_SB); r->sb = d->rec; d->rec = 0; PUTOBJ(a[1], r->obj); return 0; }
COM(D3DStateBlock, QueryInterface, 3) { return E_NOINTERFACE; }
COM(D3DStateBlock, AddRef, 1) { return ++R(a[0])->ref; }
COM(D3DStateBlock, Release, 1) { res *r = R(a[0]); if (r->ref) r->ref--; return r->ref; }
COM(D3DStateBlock, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return 0; }
COM(D3DStateBlock, Capture, 1) { sb_apply(g_dev, R(a[0])->sb, 1); return 0; }
COM(D3DStateBlock, Apply, 1) { sb_apply(g_dev, R(a[0])->sb, 0); return 0; }

/* ---------------- declarations and shaders ---------------- */
COM(IDirect3DDevice9, CreateVertexDeclaration, 3) {
    DEV; uint8_t *e = P(a[1]); uint32_t n = 0;
    while (*(uint16_t *)(e + 8 * n) != 0xff && n < 64) n++;
    res *r = res_new(K_DECL); r->nelem = n; r->elems = malloc(8 * (n + 1)); memcpy(r->elems, e, 8 * (n + 1));
    r->decl_id = ++d->next_id;
    PUTOBJ(a[2], r->obj); return 0;
}
COM(D3DDecl, QueryInterface, 3) { return E_NOINTERFACE; }
COM(D3DDecl, AddRef, 1) { return ++R(a[0])->ref; }
COM(D3DDecl, Release, 1) { res *r = R(a[0]); if (r->ref) r->ref--; return r->ref; }
COM(D3DDecl, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return 0; }
COM(D3DDecl, GetDeclaration, 3) { res *r = R(a[0]); if (a[1]) memcpy(P(a[1]), r->elems, 8 * (r->nelem + 1)); *(uint32_t *)P(a[2]) = r->nelem + 1; return 0; }
static uint32_t create_shader(device *d, int kind, gp code, gp pp) {
    const uint32_t *t = P(code); uint32_t n = 1;
    while (t[n] != 0x0000FFFF && n < 1u << 20) { uint32_t op = t[n] & 0xffff; if (op == 0xFFFE) n += 1 + ((t[n] >> 16) & 0x7fff); else n++; }
    n++;
    res *r = res_new(kind); r->code = malloc(4 * n); memcpy(r->code, t, 4 * n); r->ncode = n; r->sh_id = ++d->next_id;
    char err[256];
    if (shader_info(r->code, n, &r->info, err, sizeof err)) fprintf(stderr, "d3d: shader parse: %s\n", err);
    extern void d3d_harvest_shader(res *sh); d3d_harvest_shader(r);
    TR("d3d: Create%sShader %d.%d id %u (%u tokens)\n", kind == K_VS ? "Vertex" : "Pixel", r->info.major, r->info.minor, r->sh_id, n);
    PUTOBJ(pp, r->obj); return 0;
}
COM(IDirect3DDevice9, CreateVertexShader, 3) { DEV; return create_shader(d, K_VS, a[1], a[2]); }
COM(IDirect3DDevice9, CreatePixelShader, 3) { DEV; return create_shader(d, K_PS, a[1], a[2]); }
COM(D3DShader, QueryInterface, 3) { return E_NOINTERFACE; }
COM(D3DShader, AddRef, 1) { return ++R(a[0])->ref; }
COM(D3DShader, Release, 1) { res *r = R(a[0]); if (r->ref) r->ref--; return r->ref; }
COM(D3DShader, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return 0; }
COM(D3DShader, GetFunction, 3) { res *r = R(a[0]); if (a[1]) memcpy(P(a[1]), r->code, 4 * r->ncode); *(uint32_t *)P(a[2]) = 4 * r->ncode; return 0; }

/* ---------------- queries ---------------- */
COM(IDirect3DDevice9, CreateQuery, 3) {
    if (a[1] != 8 && a[1] != 9) return D3DERR_NOTAVAILABLE;
    if (!a[2]) return D3D_OK;
    res *r = res_new(K_QUERY); r->qtype = a[1]; PUTOBJ(a[2], r->obj); return 0;
}
COM(D3DQuery, QueryInterface, 3) { return E_NOINTERFACE; }
COM(D3DQuery, AddRef, 1) { return ++R(a[0])->ref; }
COM(D3DQuery, Release, 1) { res *r = R(a[0]); if (r->ref) r->ref--; return r->ref; }
COM(D3DQuery, GetDevice, 2) { PUTOBJ(a[1], g_dev->obj); return 0; }
COM(D3DQuery, GetType, 1) { return R(a[0])->qtype; }
COM(D3DQuery, GetDataSize, 1) { return 4; }
COM(D3DQuery, Issue, 2) { res *r = R(a[0]); if (a[1] & 1) { r->qsubmit = g_dev->submit; r->qissued = 1; } return 0; }
COM(D3DQuery, GetData, 4) {
    @autoreleasepool { res *r = R(a[0]); device *d = g_dev;
    if (!r->qissued) { if (a[1] && a[2] >= 4) *(uint32_t *)P(a[1]) = r->qtype == 8 ? 1 : 0; return 0; }
    if (atomic_load(&d->done) < r->qsubmit) {
        if (d->cmd && r->qsubmit == d->submit) { cmd_commit(d, 0); cmd_begin(d); }
        return S_FALSE;
    }
    if (a[1] && a[2] >= 4) *(uint32_t *)P(a[1]) = r->qtype == 8 ? 1 : 100000;
    return D3D_OK; }
}

/* ---------------- D3DX accelerations (see accel_for in loader.c) ---------------- */
#ifndef DAISY_W64   /* the 32-bit loader replaces a rewritten D3DX export with this; the 64-bit layer has no such hook */
/* D3DXLoadSurfaceFromMemory for 32-bit ARGB/XRGB into one of this device's surfaces, without a palette, colour key or
   sRGB conversion: a copy at the same size, a point-filtered scale, or a fill from a single pixel (any filter gives that
   colour). Everything else goes to the game's D3DX. C&C 3 fills its textures from a one-pixel source after each Reset;
   D3DX's per-pixel x87 conversion of thousands of them froze the game for ten seconds on every return to it. */
NATIVE(d3dx9, D3DXLoadSurfaceFromMemory, 10) {
    @autoreleasepool {
    res *s = a[0] ? R(a[0]) : 0; uint32_t fmt = a[4], filt = a[8];
    int ok = s && s->kind == K_SURF && s->parent && s->parent->kind != K_VOL && !a[1] && !a[6] && !a[9] && a[3] &&
             (fmt == 21 || fmt == 22) && (s->fmt == 21 || s->fmt == 22) && (filt == 0xffffffff || !(filt & 0x7f0000));   /* no sRGB/mirror flags */
    if (ok) {
        int32_t dr[4] = {0, 0, (int32_t)s->w, (int32_t)s->h}, sr[4];
        if (a[2]) memcpy(dr, P(a[2]), 16);
        if (a[7]) memcpy(sr, P(a[7]), 16); else ok = 0;               /* D3DX requires the source rectangle */
        int dw = dr[2] - dr[0], dh = dr[3] - dr[1], sw = ok ? sr[2] - sr[0] : 0, sh = ok ? sr[3] - sr[1] : 0;
        uint32_t f = filt == 0xffffffff ? 5 : filt & 0xff;          /* D3DX_DEFAULT: triangle */
        if (ok && (dr[0] < 0 || dr[1] < 0 || dw <= 0 || dh <= 0 || dr[2] > (int32_t)s->w || dr[3] > (int32_t)s->h || sw <= 0 || sh <= 0)) ok = 0;
        if (ok && !((sw == 1 && sh == 1) || (sw == dw && sh == dh) || f == 2)) ok = 0;
        if (ok) {
            res *t = s->parent; device *d = g_dev; uint32_t pitch;
            uint8_t *base = lock_sub(d, t, s->level, s->face, &pitch, 0);
            const uint8_t *src = P(a[3]); uint32_t spitch = a[5];
            uint32_t amask = fmt == 22 && s->fmt == 21 ? 0xff000000u : 0;   /* X8 into A8: opaque */
            for (int y = 0; y < dh; y++) {
                uint32_t *o = (uint32_t *)(base + (dr[1] + y) * pitch) + dr[0];
                const uint32_t *row = (const uint32_t *)(src + (sr[1] + (sh == 1 ? 0 : (int)((int64_t)y * sh / dh))) * spitch) + sr[0];
                if (sw == 1) { uint32_t v = row[0] | amask; for (int x = 0; x < dw; x++) o[x] = v; }
                else if (sw == dw && !amask) memcpy(o, row, 4 * dw);
                else for (int x = 0; x < dw; x++) o[x] = row[sw == dw ? x : (int)((int64_t)x * sw / dw)] | amask;
            }
            upload_sub_rect(d, t, s->level, s->face, dr);
            return D3D_OK;
        }
    }
    }
    uint32_t orig = pe2_accel_orig("D3DXLoadSurfaceFromMemory");
    return orig ? pe2_callback(orig, a, 10) : D3DERR_INVALIDCALL;
}
#endif
