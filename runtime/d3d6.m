/* Direct3D 6 (IDirect3D3 / IDirect3DDevice3 / IDirect3DViewport3 / IDirect3DTexture2) on Metal.
 *
 * Bridges DirectDraw4 + Direct3D6 games (such as Heavy Gear II's hg2sim.dll) directly onto Metal,
 * rendering into triple-buffered IOSurface-backed textures presented on DirectDraw's CALayer.
 * MRC (no ARC), matching runtime/ddraw.m and runtime/d3d9_*.m.
 */
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#include "ddraw_priv.h"
#include "w32heap.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

uint32_t com_vtable(const char *iface, const char *const *methods, uint32_t n);
void *com_new(uint32_t vtbl, uint32_t size);

#define D3D_OK                0u
#define D3DERR_GENERIC        0x80004005u
#define D3DERR_UNSUPPORTED    0x80004001u
#define D3DERR_NOINTERFACE    0x80004002u
#define D3DERR_INVALIDPARAMS  0x80070057u
#define D3DERR_OUTOFMEMORY    0x8007000Eu

static int d3d6_trace(void) {
    static int t = -1;
    if (t < 0) t = (getenv("DAISY_DD_TRACE") != 0 || getenv("PE2_TRACE_D3D") != 0);
    return t;
}
#define D6TR(...) do { if (d3d6_trace()) fprintf(stderr, "d3d6: " __VA_ARGS__); } while (0)

static inline void *D6IMPL(uint32_t obj) {
    uint64_t p;
    memcpy(&p, (uint32_t *)P(obj) + CO_RES, 8);
    return (void *)(uintptr_t)p;
}
static uint32_t d6_wrap(void *impl, uint32_t vt, uint32_t kind) {
    uint32_t *w = com_new(vt, 32);
    uint64_t p = (uint64_t)(uintptr_t)impl;
    memcpy(w + CO_RES, &p, 8);
    w[CO_KIND] = kind;
    return A32(w);
}

/* ---------------- Embedded Metal shaders for D3D6 pre-transformed vertices ---------------- */
static NSString *const D3D6_MSL = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"struct D6Vert {\n"
"    float sx, sy, sz, rhw;\n"
"    uint diffuse;\n"
"    uint specular;\n"
"    float u, v;\n"
"};\n"
"\n"
"struct D6Uniforms {\n"
"    float4 vp;           /* x, y, w, h */\n"
"    float4 fogColor;     /* r, g, b, mode (0=none, 1=vertex, 2=table_linear) */\n"
"    float4 fogParams;    /* start, end, 0, 0 */\n"
"    float4 alphaParams;  /* enable, func, ref/255, colorkey_enable */\n"
"    uint4  flags;        /* has_tex, tex_blend, specular_enable, tex_has_alpha */\n"
"};\n"
"\n"
"struct D6Out {\n"
"    float4 pos [[position]];\n"
"    float4 diff;\n"
"    float4 spec;\n"
"    float2 uv;\n"
"    float  eyeZ;\n"
"};\n"
"\n"
"static inline float4 unpack_d3d(uint c) {\n"
"    return float4(float((c >> 16) & 0xffu), float((c >> 8) & 0xffu),\n"
"                  float(c & 0xffu), float((c >> 24) & 0xffu)) * (1.0f / 255.0f);\n"
"}\n"
"\n"
"vertex D6Out d3d6_vs(const device D6Vert *verts [[buffer(0)]],\n"
"                     constant D6Uniforms &u [[buffer(1)]],\n"
"                     uint vid [[vertex_id]]) {\n"
"    D6Vert v = verts[vid];\n"
"    D6Out o;\n"
"    float vw = max(u.vp.z, 1.0f);\n"
"    float vh = max(u.vp.w, 1.0f);\n"
"    float nx = ((v.sx - u.vp.x) / vw) * 2.0f - 1.0f;\n"
"    float ny = 1.0f - ((v.sy - u.vp.y) / vh) * 2.0f;\n"
"    float nz = clamp(v.sz, 0.0f, 1.0f);\n"
"    float w = (v.rhw > 1e-6f) ? (1.0f / v.rhw) : 1.0f;\n"
"    o.pos = float4(nx * w, ny * w, nz * w, w);\n"
"    o.diff = unpack_d3d(v.diffuse);\n"
"    o.spec = unpack_d3d(v.specular);\n"
"    o.uv = float2(v.u, v.v);\n"
"    o.eyeZ = (u.fogParams.y > 1.01f) ? w : nz;\n"
"    return o;\n"
"}\n"
"\n"
"fragment float4 d3d6_fs(D6Out in [[stage_in]],\n"
"                        constant D6Uniforms &u [[buffer(1)]],\n"
"                        texture2d<float> tex0 [[texture(0)]],\n"
"                        sampler samp0 [[sampler(0)]]) {\n"
"    float4 c = in.diff;\n"
"    if (u.flags.x != 0u) {\n"
"        float4 t = tex0.sample(samp0, in.uv);\n"
"        uint tb = u.flags.y;\n"
"        if (tb == 1u || tb == 7u) {\n"
"            /* DECAL / COPY */\n"
"            c = t;\n"
"        } else if (tb == 3u) {\n"
"            /* DECALALPHA */\n"
"            c.rgb = mix(in.diff.rgb, t.rgb, t.a);\n"
"            c.a = in.diff.a;\n"
"        } else if (tb == 8u) {\n"
"            /* ADD */\n"
"            c.rgb = clamp(t.rgb + in.diff.rgb, 0.0f, 1.0f);\n"
"            c.a = t.a * in.diff.a;\n"
"        } else {\n"
"            /* MODULATE (2) / MODULATEALPHA (4) / default */\n"
"            c.rgb = t.rgb * in.diff.rgb;\n"
"            c.a = t.a * in.diff.a;\n"
"        }\n"
"        if (u.alphaParams.w > 0.5f && t.a < 0.5f) discard_fragment();\n"
"    }\n"
"    if (u.flags.z != 0u) {\n"
"        c.rgb = clamp(c.rgb + in.spec.rgb, 0.0f, 1.0f);\n"
"    }\n"
"    if (u.alphaParams.x > 0.5f) {\n"
"        int fn = int(u.alphaParams.y + 0.5f);\n"
"        float ref = u.alphaParams.z;\n"
"        bool pass = true;\n"
"        if (fn == 1) pass = false;                         /* NEVER */\n"
"        else if (fn == 2) pass = (c.a < ref);              /* LESS */\n"
"        else if (fn == 3) pass = (fabs(c.a - ref) < 0.002f); /* EQUAL */\n"
"        else if (fn == 4) pass = (c.a <= ref);             /* LESSEQUAL */\n"
"        else if (fn == 5) pass = (c.a > ref);              /* GREATER */\n"
"        else if (fn == 6) pass = (fabs(c.a - ref) >= 0.002f); /* NOTEQUAL */\n"
"        else if (fn == 7) pass = (c.a >= ref);             /* GREATEREQUAL */\n"
"        if (!pass) discard_fragment();\n"
"    }\n"
"    if (u.fogColor.a > 0.5f) {\n"
"        float f = in.spec.a;\n"
"        if (u.fogColor.a > 1.5f && u.fogParams.y > u.fogParams.x) {\n"
"            f = clamp((u.fogParams.y - in.eyeZ) / (u.fogParams.y - u.fogParams.x), 0.0f, 1.0f);\n"
"        }\n"
"        c.rgb = mix(u.fogColor.rgb, c.rgb, f);\n"
"    }\n"
"    return c;\n"
"}\n";

typedef struct {
    float sx, sy, sz, rhw;
    uint32_t diffuse, specular;
    float u, v;
} d6_vert;

typedef struct {
    float vp[4];
    float fogColor[4];
    float fogParams[4];
    float alphaParams[4];
    uint32_t flags[4];
} d6_uniforms;

/* ---------------- Vtables ---------------- */
static const char *D3D3_M[] = {
    "QueryInterface", "AddRef", "Release",
    "EnumDevices", "CreateLight", "CreateMaterial", "CreateViewport", "FindDevice",
    "CreateDevice", "CreateVertexBuffer", "EnumZBufferFormats", "EvictManagedTextures"
};
static const char *DEV3_M[] = {
    "QueryInterface", "AddRef", "Release",
    "GetCaps", "GetStats", "AddViewport", "DeleteViewport", "NextViewport",
    "EnumTextureFormats", "BeginScene", "EndScene", "GetDirect3D",
    "SetCurrentViewport", "GetCurrentViewport", "SetRenderTarget", "GetRenderTarget",
    "Begin", "BeginIndexed", "Vertex", "Index", "End",
    "GetRenderState", "SetRenderState", "GetLightState", "SetLightState",
    "SetTransform", "GetTransform", "MultiplyTransform",
    "DrawPrimitive", "DrawIndexedPrimitive", "SetClipStatus", "GetClipStatus",
    "DrawPrimitiveStrided", "DrawIndexedPrimitiveStrided",
    "DrawPrimitiveVB", "DrawIndexedPrimitiveVB", "ComputeSphereVisibility",
    "GetTexture", "SetTexture", "GetTextureStageState", "SetTextureStageState",
    "ValidateDevice"
};
static const char *VP3_M[] = {
    "QueryInterface", "AddRef", "Release",
    "Initialize", "GetViewport", "SetViewport", "TransformVertices",
    "LightElements", "SetBackground", "GetBackground", "SetBackgroundDepth",
    "GetBackgroundDepth", "Clear", "AddLight", "DeleteLight", "NextLight",
    "GetViewport2", "SetViewport2", "SetBackgroundDepth2", "GetBackgroundDepth2", "Clear2"
};
static const char *TEX2_M[] = {
    "QueryInterface", "AddRef", "Release",
    "GetHandle", "PaletteChanged", "Load"
};
static const char *MAT3_M[] = {
    "QueryInterface", "AddRef", "Release",
    "SetMaterial", "GetMaterial", "GetHandle"
};
static const char *LIGHT_M[] = {
    "QueryInterface", "AddRef", "Release",
    "Initialize", "SetLight", "GetLight"
};

static uint32_t vt_d3d3, vt_dev3, vt_vp3, vt_tex2, vt_mat3, vt_light;
static void d6_tables(void) {
    if (vt_d3d3) return;
    vt_d3d3  = com_vtable("d3d6_d3d",   D3D3_M,  12);
    vt_dev3  = com_vtable("d3d6_dev",   DEV3_M,  42);
    vt_vp3   = com_vtable("d3d6_vp",    VP3_M,   21);
    vt_tex2  = com_vtable("d3d6_tex",   TEX2_M,   6);
    vt_mat3  = com_vtable("d3d6_mat",   MAT3_M,   6);
    vt_light = com_vtable("d3d6_light", LIGHT_M,  6);
}

/* ---------------- Runtime objects ---------------- */
typedef struct d3d6_d3d {
    int ref;
    dddev *dd;
    uint32_t ifc;
} d3d6_d3d;

typedef struct d3d6_dev d3d6_dev;

typedef struct d3d6_vp {
    int ref;
    d3d6_d3d *d3d;
    d3d6_dev *dev;
    uint32_t ifc;
    uint32_t x, y, w, h;
    float minz, maxz;
    uint32_t bg_mat;
} d3d6_vp;

typedef struct d3d6_tex {
    int ref;
    ddsurf *surf;
    uint32_t ifc;
} d3d6_tex;

typedef struct d3d6_dummy {
    int ref;
    uint32_t data[32];
} d3d6_dummy;

#define D6_RING_N   3
#define D6_VB_BYTES (4 * 1024 * 1024)
#define D6_IB_BYTES (1 * 1024 * 1024)

struct d3d6_dev {
    int ref;
    d3d6_d3d *d3d;
    dddev *dd;
    ddsurf *rt_surf;
    uint32_t rt_surf_ifc;
    uint32_t ifc;
    d3d6_vp *cur_vp;

    /* Render state */
    uint32_t rs[160];
    uint32_t tss[8][32];
    ddsurf *tex[8];

    /* Clear state */
    int clear_flags;         /* bit 0 = color, bit 1 = depth */
    float clear_color[4];
    float clear_z;
    int frame_started;       /* 1 once any pass opened in current frame */
    uint64_t frame_num;
    uint64_t draw_calls;
    uint64_t hud_scaled_draws;

    /* Metal objects */
    id<MTLDevice> mtl;
    id<MTLCommandQueue> q;
    id<MTLFunction> vs_fn, fs_fn;
    id<MTLTexture> white_tex;
    NSMutableDictionary *pipes;
    NSMutableDictionary *dss;
    NSMutableDictionary *samplers;

    /* Triple-buffered render targets + dynamic vertex/index rings */
    int rw, rh, cur;
    IOSurfaceRef io_ring[D6_RING_N];
    id<MTLTexture> rt_ring[D6_RING_N];
    id<MTLTexture> depth_tex;
    id<MTLBuffer> vb_ring[D6_RING_N];
    id<MTLBuffer> ib_ring[D6_RING_N];
    uint32_t vb_off, ib_off;
    dispatch_semaphore_t inflight;

    id<MTLCommandBuffer> cmd;
    id<MTLRenderCommandEncoder> enc;
    CAMetalLayer *mtl_ly;
    CALayer *mtl_parent;
    int mtl_w, mtl_h;
    pthread_mutex_t mu;
};

static inline float u2f(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static void fill_d3d6_desc(uint8_t *p, int is_hal) {
    uint32_t sz = *(uint32_t *)p;
    if (sz < 204 || sz > 256) sz = 252;
    memset(p, 0, sz);
    uint32_t *u = (uint32_t *)p;
    u[0] = sz;
    u[1] = 0x3ff;                                /* dwFlags: all valid */
    u[2] = is_hal ? 2u : 2u;                     /* dcmColorModel = D3DCOLOR_RGB (2) */
    u[3] = 0x1 | 0x4 | 0x10 | 0x20 | 0x40 | 0x200 | 0x400 | 0x1000 | 0x2000 | 0x10000 | 0x20000; /* dwDevCaps */
    u[4] = 8; u[5] = 1;                          /* dtcTransformCaps */
    u[6] = 1;                                    /* bClipping */
    u[7] = 16; u[8] = 1; u[9] = 7; u[10] = 8;    /* dlcLightingCaps */

    /* dpcLineCaps (+0x2c, 14 dwords) and dpcTriCaps (+0x64, 14 dwords) */
    for (int k = 0; k < 2; k++) {
        uint32_t *c = (uint32_t *)(p + (k == 0 ? 0x2c : 0x64));
        c[0]  = 56;
        c[1]  = 0x3f;                            /* dwMiscCaps */
        c[2]  = 0x1 | 0x2 | 0x8 | 0x10 | 0x20 | 0x80 | 0x100 | 0x400 | 0x1000 | 0x20000; /* dwRasterCaps */
        c[3]  = 0xff;                            /* dwZCmpCaps */
        c[4]  = 0x1fff;                          /* dwSrcBlendCaps */
        c[5]  = 0x1fff;                          /* dwDestBlendCaps */
        c[6]  = 0xff;                            /* dwAlphaCmpCaps */
        c[7]  = 0x000fffff;                      /* dwShadeCaps */
        c[8]  = 0x1 | 0x2 | 0x4 | 0x8 | 0x20;    /* dwTextureCaps: PERSPECTIVE|POW2|ALPHA|TRANSPARENCY|BORDER */
        c[9]  = 0x070007ff;                      /* dwTextureFilterCaps */
        c[10] = 0xff;                            /* dwTextureBlendCaps */
        c[11] = 0x1f;                            /* dwTextureAddressCaps */
        c[12] = 0; c[13] = 0;
    }
    u[0x9c / 4] = 0x400 | 0x200 | 0x100;         /* dwDeviceRenderBitDepth: 16/24/32 */
    u[0xa0 / 4] = 0x400 | 0x200 | 0x100;         /* dwDeviceZBufferBitDepth: 16/24/32 */
    u[0xa4 / 4] = 0;                             /* dwMaxBufferSize */
    u[0xa8 / 4] = 65535;                         /* dwMaxVertexCount */
    if (sz >= 252) {
        u[0xac / 4] = 1;                         /* dwMinTextureWidth */
        u[0xb0 / 4] = 1;                         /* dwMinTextureHeight */
        u[0xb4 / 4] = 4096;                      /* dwMaxTextureWidth */
        u[0xb8 / 4] = 4096;                      /* dwMaxTextureHeight */
        u[0xcc / 4] = 8192;                      /* dwMaxTextureRepeat */
        u[0xd0 / 4] = 8192;                      /* dwMaxTextureAspectRatio */
        u[0xd4 / 4] = 1;                         /* dwMaxAnisotropy */
        float gb_lo = -1e6f, gb_hi = 1e6f;
        memcpy(p + 0xd8, &gb_lo, 4); memcpy(p + 0xdc, &gb_lo, 4);
        memcpy(p + 0xe0, &gb_hi, 4); memcpy(p + 0xe4, &gb_hi, 4);
        u[0xf0 / 4] = 4;                         /* dwFVFCaps: up to 4 texcoord sets */
        u[0xf4 / 4] = 0x00ffffff;                /* dwTextureOpCaps */
        uint16_t *w = (uint16_t *)(p + 0xf8);
        w[0] = 1;                                /* wMaxTextureBlendStages = 1 */
        w[1] = 1;                                /* wMaxSimultaneousTextures = 1 */
    }
}

/* ---------------- Metal resource & pipeline management ---------------- */
static void d6_ensure_targets(d3d6_dev *dev, int w, int h) {
    if (w <= 0) w = 640;
    if (h <= 0) h = 480;
    if (dev->rw == w && dev->rh == h && dev->rt_ring[0]) return;
    if (dev->enc) { [dev->enc endEncoding]; [dev->enc release]; dev->enc = nil; }
    if (dev->cmd) { [dev->cmd commit]; [dev->cmd waitUntilCompleted]; [dev->cmd release]; dev->cmd = nil; }
    for (int i = 0; i < D6_RING_N; i++) {
        if (dev->rt_ring[i]) { [dev->rt_ring[i] release]; dev->rt_ring[i] = nil; }
        if (dev->io_ring[i]) { CFRelease(dev->io_ring[i]); dev->io_ring[i] = nil; }
        NSDictionary *props = @{
            (id)kIOSurfaceWidth: @(w),
            (id)kIOSurfaceHeight: @(h),
            (id)kIOSurfaceBytesPerElement: @4,
            (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')
        };
        dev->io_ring[i] = IOSurfaceCreate((CFDictionaryRef)props);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:(NSUInteger)w
                                                                                     height:(NSUInteger)h
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        dev->rt_ring[i] = [dev->mtl newTextureWithDescriptor:td iosurface:dev->io_ring[i] plane:0];
    }
    if (dev->depth_tex) { [dev->depth_tex release]; dev->depth_tex = nil; }
    MTLTextureDescriptor *dd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                  width:(NSUInteger)w
                                                                                 height:(NSUInteger)h
                                                                              mipmapped:NO];
    dd.usage = MTLTextureUsageRenderTarget;
    dd.storageMode = MTLStorageModePrivate;
    dev->depth_tex = [dev->mtl newTextureWithDescriptor:dd];
    if (!dev->vb_ring[0]) {
        for (int i = 0; i < D6_RING_N; i++) {
            dev->vb_ring[i] = [dev->mtl newBufferWithLength:D6_VB_BYTES options:MTLResourceStorageModeShared];
            dev->ib_ring[i] = [dev->mtl newBufferWithLength:D6_IB_BYTES options:MTLResourceStorageModeShared];
        }
    }
    dev->rw = w; dev->rh = h;
    D6TR("allocated Metal render targets %dx%d\n", w, h);
}

static MTLBlendFactor d6_bf(uint32_t b) {
    switch (b) {
    case 1:  return MTLBlendFactorZero;
    case 2:  return MTLBlendFactorOne;
    case 3:  return MTLBlendFactorSourceColor;
    case 4:  return MTLBlendFactorOneMinusSourceColor;
    case 5:  return MTLBlendFactorSourceAlpha;
    case 6:  return MTLBlendFactorOneMinusSourceAlpha;
    case 7:  return MTLBlendFactorDestinationAlpha;
    case 8:  return MTLBlendFactorOneMinusDestinationAlpha;
    case 9:  return MTLBlendFactorDestinationColor;
    case 10: return MTLBlendFactorOneMinusDestinationColor;
    case 11: return MTLBlendFactorSourceAlphaSaturated;
    default: return MTLBlendFactorOne;
    }
}

static MTLCompareFunction d6_cmp(uint32_t f) {
    switch (f) {
    case 1: return MTLCompareFunctionNever;
    case 2: return MTLCompareFunctionLess;
    case 3: return MTLCompareFunctionEqual;
    case 4: return MTLCompareFunctionLessEqual;
    case 5: return MTLCompareFunctionGreater;
    case 6: return MTLCompareFunctionNotEqual;
    case 7: return MTLCompareFunctionGreaterEqual;
    default: return MTLCompareFunctionAlways;
    }
}

static MTLSamplerAddressMode d6_addr(uint32_t a) {
    switch (a) {
    case 2: return MTLSamplerAddressModeMirrorRepeat;
    case 3: return MTLSamplerAddressModeClampToEdge;
    case 4: return MTLSamplerAddressModeClampToZero;
    default: return MTLSamplerAddressModeRepeat;
    }
}

static id<MTLRenderPipelineState> d6_pipeline(d3d6_dev *dev, int blend_on, uint32_t src_b, uint32_t dst_b) {
    uint32_t key = (uint32_t)((blend_on ? 1u : 0u) | ((src_b & 0xfu) << 4) | ((dst_b & 0xfu) << 8));
    NSNumber *k = @(key);
    id<MTLRenderPipelineState> p = dev->pipes[k];
    if (p) return p;
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = dev->vs_fn;
    pd.fragmentFunction = dev->fs_fn;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    if (blend_on) {
        pd.colorAttachments[0].blendingEnabled = YES;
        pd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        pd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        pd.colorAttachments[0].sourceRGBBlendFactor = d6_bf(src_b);
        pd.colorAttachments[0].destinationRGBBlendFactor = d6_bf(dst_b);
        pd.colorAttachments[0].sourceAlphaBlendFactor = d6_bf(src_b);
        pd.colorAttachments[0].destinationAlphaBlendFactor = d6_bf(dst_b);
    }
    NSError *err = nil;
    p = [dev->mtl newRenderPipelineStateWithDescriptor:pd error:&err];
    [pd release];
    if (!p) { fprintf(stderr, "d3d6: pipeline error: %s\n", err.localizedDescription.UTF8String); return nil; }
    dev->pipes[k] = p;
    [p release];
    return p;
}

static id<MTLDepthStencilState> d6_dss(d3d6_dev *dev, int z_en, int z_wr, uint32_t z_fn) {
    uint32_t key = (uint32_t)((z_en ? 1u : 0u) | (z_wr ? 2u : 0u) | ((z_fn & 0xfu) << 4));
    NSNumber *k = @(key);
    id<MTLDepthStencilState> s = dev->dss[k];
    if (s) return s;
    MTLDepthStencilDescriptor *dsd = [MTLDepthStencilDescriptor new];
    dsd.depthCompareFunction = z_en ? d6_cmp(z_fn) : MTLCompareFunctionAlways;
    dsd.depthWriteEnabled = (z_en && z_wr) ? YES : NO;
    s = [dev->mtl newDepthStencilStateWithDescriptor:dsd];
    [dsd release];
    dev->dss[k] = s;
    [s release];
    return s;
}

static id<MTLSamplerState> d6_sampler(d3d6_dev *dev, uint32_t au, uint32_t av, uint32_t mag, uint32_t minf) {
    uint32_t key = (au & 7u) | ((av & 7u) << 3) | ((mag & 3u) << 6) | ((minf & 3u) << 8);
    NSNumber *k = @(key);
    id<MTLSamplerState> s = dev->samplers[k];
    if (s) return s;
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.sAddressMode = d6_addr(au);
    sd.tAddressMode = d6_addr(av);
    sd.magFilter = (mag == 1) ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
    sd.minFilter = (minf == 1) ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterNotMipmapped;
    s = [dev->mtl newSamplerStateWithDescriptor:sd];
    [sd release];
    dev->samplers[k] = s;
    [s release];
    return s;
}

static id<MTLTexture> d6_upload_texture(d3d6_dev *dev, ddsurf *s) {
    if (!s || !s->px || s->w <= 0 || s->h <= 0) return dev->white_tex;
    id<MTLTexture> t = (id<MTLTexture>)s->d3d6_mtl_tex;
    if (t && (int)t.width == s->w && (int)t.height == s->h && s->d3d6_tex_uniq == s->uniq) return t;
    if (!t || (int)t.width != s->w || (int)t.height != s->h) {
        if (t) [t release];
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:(NSUInteger)s->w
                                                                                     height:(NSUInteger)s->h
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        t = [dev->mtl newTextureWithDescriptor:td];
        s->d3d6_mtl_tex = (void *)t;
    }
    uint32_t *tmp = malloc((size_t)s->w * (size_t)s->h * 4);
    if (tmp) {
        for (int y = 0; y < s->h; y++) {
            uint32_t *row = tmp + (size_t)y * (size_t)s->w;
            for (int x = 0; x < s->w; x++) row[x] = dd_surface_to_bgra(s, x, y, 1);
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)s->w, (NSUInteger)s->h)
             mipmapLevel:0
               withBytes:tmp
             bytesPerRow:(NSUInteger)s->w * 4];
        free(tmp);
    }
    s->d3d6_tex_uniq = s->uniq;
    return t;
}

static void d6_begin_pass(d3d6_dev *dev) {
    if (dev->enc) return;
    int w = dev->rt_surf ? dev->rt_surf->w : (dev->dd ? dev->dd->mw : 640);
    int h = dev->rt_surf ? dev->rt_surf->h : (dev->dd ? dev->dd->mh : 480);
    d6_ensure_targets(dev, w, h);
    if (!dev->cmd) {
        dispatch_semaphore_wait(dev->inflight, DISPATCH_TIME_FOREVER);
        dev->cmd = [[dev->q commandBuffer] retain];
        dev->vb_off = 0;
        dev->ib_off = 0;
        dev->frame_started = 0;
    }
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = dev->rt_ring[dev->cur];
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (dev->clear_flags & 1) {
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(dev->clear_color[0], dev->clear_color[1], dev->clear_color[2], dev->clear_color[3]);
    } else if (!dev->frame_started) {
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
    } else {
        rpd.colorAttachments[0].loadAction = MTLLoadActionLoad;
    }
    rpd.depthAttachment.texture = dev->depth_tex;
    rpd.depthAttachment.storeAction = MTLStoreActionStore;
    if ((dev->clear_flags & 2) || !dev->frame_started) {
        rpd.depthAttachment.loadAction = MTLLoadActionClear;
        rpd.depthAttachment.clearDepth = dev->clear_z;
    } else {
        rpd.depthAttachment.loadAction = MTLLoadActionLoad;
    }
    dev->clear_flags = 0;
    dev->frame_started = 1;
    dev->enc = [[dev->cmd renderCommandEncoderWithDescriptor:rpd] retain];
    [dev->enc setFrontFacingWinding:MTLWindingClockwise];
}

static void d6_end_pass(d3d6_dev *dev) {
    if (dev->enc) {
        [dev->enc endEncoding];
        [dev->enc release];
        dev->enc = nil;
    }
}

static d3d6_dev *d6_dev_create(d3d6_d3d *d3d, ddsurf *rt, uint32_t rt_ifc) {
    id<MTLDevice> mtl = MTLCreateSystemDefaultDevice();
    if (!mtl) { fprintf(stderr, "d3d6: no Metal device\n"); return 0; }
    NSError *err = nil;
    MTLCompileOptions *opts = [MTLCompileOptions new];
    id<MTLLibrary> lib = [mtl newLibraryWithSource:D3D6_MSL options:opts error:&err];
    [opts release];
    if (!lib) {
        fprintf(stderr, "d3d6: Metal shader compile failed: %s\n", err.localizedDescription.UTF8String);
        [mtl release];
        return 0;
    }
    id<MTLFunction> vs = [lib newFunctionWithName:@"d3d6_vs"];
    id<MTLFunction> fs = [lib newFunctionWithName:@"d3d6_fs"];
    [lib release];
    if (!vs || !fs) {
        fprintf(stderr, "d3d6: missing d3d6_vs / d3d6_fs\n");
        if (vs) [vs release]; if (fs) [fs release]; [mtl release];
        return 0;
    }
    d3d6_dev *dev = calloc(1, sizeof *dev);
    dev->ref = 1;
    dev->d3d = d3d;
    dev->dd = d3d->dd;
    dev->rt_surf = rt;
    dev->rt_surf_ifc = rt_ifc;
    dev->mtl = mtl;
    dev->q = [mtl newCommandQueue];
    dev->vs_fn = vs;
    dev->fs_fn = fs;
    dev->pipes = [NSMutableDictionary new];
    dev->dss = [NSMutableDictionary new];
    dev->samplers = [NSMutableDictionary new];
    dev->inflight = dispatch_semaphore_create(D6_RING_N);
    pthread_mutex_init(&dev->mu, 0);

    /* 1x1 opaque white fallback texture */
    MTLTextureDescriptor *wt = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1 height:1 mipmapped:NO];
    dev->white_tex = [mtl newTextureWithDescriptor:wt];
    uint32_t wpx = 0xffffffffu;
    [dev->white_tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&wpx bytesPerRow:4];

    /* Default D3D6 render states */
    dev->rs[3]  = 1;           /* TEXTUREADDRESS = WRAP */
    dev->rs[7]  = 1;           /* ZENABLE */
    dev->rs[8]  = 3;           /* FILLMODE = SOLID */
    dev->rs[9]  = 2;           /* SHADEMODE = GOURAUD */
    dev->rs[14] = 1;           /* ZWRITEENABLE */
    dev->rs[19] = 5;           /* SRCBLEND = SRCALPHA */
    dev->rs[20] = 6;           /* DESTBLEND = INVSRCALPHA */
    dev->rs[21] = 2;           /* TEXTUREMAPBLEND = MODULATE */
    dev->rs[22] = 3;           /* CULLMODE = CCW */
    dev->rs[23] = 4;           /* ZFUNC = LESSEQUAL */
    dev->rs[24] = 0;           /* ALPHAREF */
    dev->rs[25] = 8;           /* ALPHAFUNC = ALWAYS */
    dev->rs[27] = 0;           /* ALPHABLENDENABLE */
    dev->rs[28] = 0;           /* FOGENABLE */
    dev->rs[29] = 0;           /* SPECULARENABLE */
    dev->clear_z = 1.0f;
    dev->clear_flags = 3;
    for (int st = 0; st < 8; st++) {
        dev->tss[st][1]  = (st == 0) ? 4 : 1; /* COLOROP = MODULATE / DISABLE */
        dev->tss[st][11] = (uint32_t)st;      /* TEXCOORDINDEX */
        dev->tss[st][13] = 1;                 /* ADDRESSU = WRAP */
        dev->tss[st][14] = 1;                 /* ADDRESSV = WRAP */
        dev->tss[st][16] = 2;                 /* MAGFILTER = LINEAR */
        dev->tss[st][17] = 2;                 /* MINFILTER = LINEAR */
    }
    dev->dd->d3d6_dev = dev;
    D6TR("Metal Direct3DDevice3 created (%dx%d)\n", rt ? rt->w : dev->dd->mw, rt ? rt->h : dev->dd->mh);
    return dev;
}

/* ---------------- Vertex decoding & drawing ---------------- */
static float d6_hud_scale(const d3d6_dev *dev) {
    static int init = 0;
    static float env_scale = -1.0f;
    if (!init) {
        init = 1;
        const char *e = getenv("DAISY_HUD_SCALE");
        if (e && e[0]) {
            float v = strtof(e, 0);
            if (v > 0.5f) env_scale = v;
        }
    }
    if (env_scale > 0.5f) return env_scale;
    if (dev->rw >= 2560 && dev->rh >= 1440) return (float)dev->rh / 864.0f;
    return 1.0f;
}

static int d6_pick_hud_zone(float cx, float cy, float bw, float bh, float W, float H) {
    if (bw > W * 0.35f || bh > H * 0.35f) return 0;
    const float mx = 520.0f, my = 360.0f;
    int hx = 0, hy = 0;
    if (cx < mx) hx = 1;
    else if (cx > W - mx) hx = 3;
    else if (fabsf(cx - W * 0.5f) < mx) hx = 2;
    else return 0;

    if (cy < my) hy = 1;
    else if (cy > H - my) hy = 3;
    else if (hx == 2 && fabsf(cy - H * 0.5f) < 200.0f && fabsf(cx - W * 0.5f) < 200.0f) hy = 2;
    else return 0;

    return (hy - 1) * 3 + hx; /* 1..9 */
}

static void d6_draw(d3d6_dev *dev, uint32_t ptype, uint32_t fvf, const uint8_t *vsrc, uint32_t vcount, const uint16_t *isrc, uint32_t icount) {
    if (!vsrc || !vcount) return;
    if (isrc && !icount) return;
    pthread_mutex_lock(&dev->mu);
    d6_begin_pass(dev);
    if (!dev->enc) { pthread_mutex_unlock(&dev->mu); return; }

    /* Decode FVF layout */
    int has_rhw = (fvf & 0x04) != 0;
    int pos_sz = has_rhw ? 16 : ((fvf & 0x02) ? 12 : 16);
    int off_norm = pos_sz;
    int off_diff = off_norm + ((fvf & 0x10) ? 12 : 0) + ((fvf & 0x20) ? 4 : 0);
    int has_diff = (fvf & 0x40) != 0;
    int off_spec = off_diff + (has_diff ? 4 : 0);
    int has_spec = (fvf & 0x80) != 0;
    int off_uv0  = off_spec + (has_spec ? 4 : 0);
    int ntex = (int)((fvf >> 8) & 0xf);
    int stride = off_uv0;
    int uv_off[8] = {0};
    for (int i = 0; i < ntex && i < 8; i++) {
        uv_off[i] = stride;
        int tc_fmt = (int)((fvf >> (16 + 2 * i)) & 3);
        int comps = (tc_fmt == 0) ? 2 : (tc_fmt == 1) ? 3 : (tc_fmt == 2) ? 4 : 1;
        stride += comps * 4;
    }
    int tc_idx = (int)(dev->tss[0][11] & 0x7);
    if (tc_idx >= ntex) tc_idx = 0;

    /* Handle TRIANGLEFAN by expanding to triangle list indices */
    uint16_t *fan_idx = 0;
    if (ptype == 6) {
        uint32_t n = isrc ? icount : vcount;
        if (n < 3) { pthread_mutex_unlock(&dev->mu); return; }
        uint32_t ntri = n - 2;
        fan_idx = malloc(ntri * 3 * sizeof(uint16_t));
        if (!fan_idx) { pthread_mutex_unlock(&dev->mu); return; }
        for (uint32_t t = 0; t < ntri; t++) {
            fan_idx[t * 3 + 0] = isrc ? isrc[0]     : 0;
            fan_idx[t * 3 + 1] = isrc ? isrc[t + 1] : (uint16_t)(t + 1);
            fan_idx[t * 3 + 2] = isrc ? isrc[t + 2] : (uint16_t)(t + 2);
        }
        isrc = fan_idx;
        icount = ntri * 3;
        ptype = 4;
    }

    uint32_t vbytes = vcount * (uint32_t)sizeof(d6_vert);
    uint32_t ibytes = isrc ? (icount * 2u) : 0u;
    uint32_t v_al = (dev->vb_off + 15u) & ~15u;
    uint32_t i_al = (dev->ib_off + 15u) & ~15u;
    if (v_al + vbytes > D6_VB_BYTES || (ibytes && i_al + ibytes > D6_IB_BYTES)) {
        if (fan_idx) free(fan_idx);
        pthread_mutex_unlock(&dev->mu);
        return;
    }

    d6_vert *vdst = (d6_vert *)((uint8_t *)[dev->vb_ring[dev->cur] contents] + v_al);
    for (uint32_t i = 0; i < vcount; i++) {
        const uint8_t *p = vsrc + (size_t)i * (size_t)stride;
        float sx, sy, sz, rhw = 1.0f;
        memcpy(&sx, p + 0, 4);
        memcpy(&sy, p + 4, 4);
        memcpy(&sz, p + 8, 4);
        if (has_rhw) memcpy(&rhw, p + 12, 4);
        uint32_t diff = 0xffffffffu;
        uint32_t spec = 0xff000000u;
        if (has_diff) memcpy(&diff, p + off_diff, 4);
        if (has_spec) memcpy(&spec, p + off_spec, 4);
        float u = 0.0f, v = 0.0f;
        if (ntex > 0) {
            memcpy(&u, p + uv_off[tc_idx] + 0, 4);
            memcpy(&v, p + uv_off[tc_idx] + 4, 4);
        }
        vdst[i].sx = sx; vdst[i].sy = sy; vdst[i].sz = sz; vdst[i].rhw = rhw;
        vdst[i].diffuse = diff; vdst[i].specular = spec;
        vdst[i].u = u; vdst[i].v = v;
    }
    dev->vb_off = v_al + vbytes;

    /* Viewport */
    int vpx = dev->cur_vp ? (int)dev->cur_vp->x : 0;
    int vpy = dev->cur_vp ? (int)dev->cur_vp->y : 0;
    int vpw = (dev->cur_vp && dev->cur_vp->w) ? (int)dev->cur_vp->w : dev->rw;
    int vph = (dev->cur_vp && dev->cur_vp->h) ? (int)dev->cur_vp->h : dev->rh;

    /* Scale 2D cockpit HUD primitives per-triangle/line/point at 1440p/4K (batched HUD draws) */
    float hud_scale = d6_hud_scale(dev);
    if (hud_scale > 1.01f && vcount > 0 && has_rhw) {
        int hud_rs = (dev->rs[7] == 0u || dev->rs[23] == 8u);
        float W = (float)vpw, H = (float)vph;
        uint8_t s_zone[4096];
        uint8_t *vzone = (vcount <= sizeof s_zone) ? s_zone : (uint8_t *)calloc(vcount, 1);
        if (vzone) {
            if (vcount <= sizeof s_zone) memset(vzone, 0, vcount);
            uint32_t nidx = isrc ? icount : vcount;
            uint32_t step = (ptype == 4) ? 3u : (ptype == 2) ? 2u : 1u;
            uint32_t pverts = (ptype == 4 || ptype == 5) ? 3u : (ptype == 2 || ptype == 3) ? 2u : (ptype == 1) ? 1u : 0u;
            if (pverts > 0 && nidx >= pverts) {
                for (uint32_t k = 0; k + pverts <= nidx; k += step) {
                    uint32_t idx[3];
                    for (uint32_t j = 0; j < pverts; j++) idx[j] = isrc ? (uint32_t)isrc[k + j] : (k + j);
                    int ok = 1;
                    for (uint32_t j = 0; j < pverts; j++) if (idx[j] >= vcount) { ok = 0; break; }
                    if (!ok) continue;

                    const d6_vert *v0 = &vdst[idx[0]];
                    if (!(v0->sz >= 0.0f && v0->sz <= (hud_rs ? 0.05f : 0.02f))) continue;
                    float min_x = v0->sx, max_x = v0->sx, min_y = v0->sy, max_y = v0->sy;
                    for (uint32_t j = 1; j < pverts; j++) {
                        const d6_vert *vj = &vdst[idx[j]];
                        if (fabsf(vj->sz - v0->sz) >= 1e-5f) { ok = 0; break; }
                        if (vj->sx < min_x) min_x = vj->sx;
                        if (vj->sx > max_x) max_x = vj->sx;
                        if (vj->sy < min_y) min_y = vj->sy;
                        if (vj->sy > max_y) max_y = vj->sy;
                    }
                    if (!ok) continue;
                    int z = d6_pick_hud_zone(0.5f * (min_x + max_x), 0.5f * (min_y + max_y),
                                             max_x - min_x, max_y - min_y, W, H);
                    if (!z) continue;
                    for (uint32_t j = 0; j < pverts; j++) if (!vzone[idx[j]]) vzone[idx[j]] = (uint8_t)z;
                    dev->hud_scaled_draws++;
                }
            }
            for (uint32_t i = 0; i < vcount; i++) {
                uint8_t z = vzone[i];
                if (!z) continue;
                int hx = (z - 1) % 3, hy = (z - 1) / 3;
                float ax = (hx == 0) ? 0.0f : (hx == 1) ? (W * 0.5f) : W;
                float ay = (hy == 0) ? 0.0f : (hy == 1) ? (H * 0.5f) : H;
                vdst[i].sx = ax + (vdst[i].sx - ax) * hud_scale;
                vdst[i].sy = ay + (vdst[i].sy - ay) * hud_scale;
            }
            if (vzone != s_zone) free(vzone);
        }
    }

    if (isrc) {
        memcpy((uint8_t *)[dev->ib_ring[dev->cur] contents] + i_al, isrc, ibytes);
        dev->ib_off = i_al + ibytes;
    }
    if (fan_idx) free(fan_idx);

    MTLViewport mvp = { (double)vpx, (double)vpy, (double)vpw, (double)vph, 0.0, 1.0 };
    [dev->enc setViewport:mvp];

    /* Pipeline, depth-stencil, cull, texture, sampler */
    id<MTLRenderPipelineState> pso = d6_pipeline(dev, dev->rs[27] != 0, dev->rs[19], dev->rs[20]);
    if (!pso) { pthread_mutex_unlock(&dev->mu); return; }
    [dev->enc setRenderPipelineState:pso];
    [dev->enc setDepthStencilState:d6_dss(dev, dev->rs[7] != 0, dev->rs[14] != 0, dev->rs[23])];
    MTLCullMode cm = (dev->rs[22] == 2) ? MTLCullModeFront : (dev->rs[22] == 3) ? MTLCullModeBack : MTLCullModeNone;
    [dev->enc setCullMode:cm];
    [dev->enc setTriangleFillMode:(dev->rs[8] == 2) ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];

    ddsurf *ts = dev->tex[0];
    id<MTLTexture> mtl_tex = ts ? d6_upload_texture(dev, ts) : dev->white_tex;
    [dev->enc setFragmentTexture:mtl_tex atIndex:0];
    [dev->enc setFragmentSamplerState:d6_sampler(dev, dev->tss[0][13], dev->tss[0][14], dev->tss[0][16], dev->tss[0][17]) atIndex:0];

    /* Uniforms */
    d6_uniforms u;
    memset(&u, 0, sizeof u);
    u.vp[0] = (float)vpx; u.vp[1] = (float)vpy; u.vp[2] = (float)vpw; u.vp[3] = (float)vph;
    uint32_t fc = dev->rs[34];
    u.fogColor[0] = ((fc >> 16) & 0xff) / 255.0f;
    u.fogColor[1] = ((fc >>  8) & 0xff) / 255.0f;
    u.fogColor[2] = ((fc >>  0) & 0xff) / 255.0f;
    u.fogColor[3] = dev->rs[28] ? ((dev->rs[35] == 3) ? 2.0f : 1.0f) : 0.0f;
    u.fogParams[0] = u2f(dev->rs[36]);
    u.fogParams[1] = u2f(dev->rs[37]);
    u.alphaParams[0] = dev->rs[15] ? 1.0f : 0.0f;
    u.alphaParams[1] = (float)dev->rs[25];
    u.alphaParams[2] = (dev->rs[24] & 0xff) / 255.0f;
    u.alphaParams[3] = (dev->rs[41] && ts && ts->has_srckey) ? 1.0f : 0.0f;
    u.flags[0] = ts ? 1u : 0u;
    u.flags[1] = dev->rs[21];
    u.flags[2] = dev->rs[29] ? 1u : 0u;
    u.flags[3] = (ts && (ts->amask || ts->has_srckey)) ? 1u : 0u;

    [dev->enc setVertexBuffer:dev->vb_ring[dev->cur] offset:v_al atIndex:0];
    [dev->enc setVertexBytes:&u length:sizeof u atIndex:1];
    [dev->enc setFragmentBytes:&u length:sizeof u atIndex:1];

    MTLPrimitiveType mtl_pt = MTLPrimitiveTypeTriangle;
    switch (ptype) {
    case 1: mtl_pt = MTLPrimitiveTypePoint; break;
    case 2: mtl_pt = MTLPrimitiveTypeLine; break;
    case 3: mtl_pt = MTLPrimitiveTypeLineStrip; break;
    case 4: mtl_pt = MTLPrimitiveTypeTriangle; break;
    case 5: mtl_pt = MTLPrimitiveTypeTriangleStrip; break;
    }

    if (isrc) {
        [dev->enc drawIndexedPrimitives:mtl_pt
                             indexCount:icount
                              indexType:MTLIndexTypeUInt16
                            indexBuffer:dev->ib_ring[dev->cur]
                      indexBufferOffset:i_al];
    } else {
        [dev->enc drawPrimitives:mtl_pt vertexStart:0 vertexCount:vcount];
    }
    dev->draw_calls++;
    pthread_mutex_unlock(&dev->mu);
}

/* ---------------- Hooks called by runtime/ddraw.m ---------------- */
uint32_t d3d6_query_d3d(dddev *d) {
    d6_tables();
    if (!d->d3d6_d3d_ifc) {
        d3d6_d3d *o = calloc(1, sizeof *o);
        o->ref = 1;
        o->dd = d;
        o->ifc = d6_wrap(o, vt_d3d3, 0);
        d->d3d6_d3d_ifc = o->ifc;
        D6TR("QueryInterface(IID_IDirect3D3) -> %#x\n", o->ifc);
    } else {
        ((d3d6_d3d *)D6IMPL(d->d3d6_d3d_ifc))->ref++;
    }
    return d->d3d6_d3d_ifc;
}

uint32_t d3d6_query_texture(ddsurf *s) {
    d6_tables();
    if (!s->d3d6_tex_ifc) {
        d3d6_tex *t = calloc(1, sizeof *t);
        t->ref = 1;
        t->surf = s;
        s->o.ref++;
        t->ifc = d6_wrap(t, vt_tex2, 0);
        s->d3d6_tex_ifc = t->ifc;
    } else {
        ((d3d6_tex *)D6IMPL(s->d3d6_tex_ifc))->ref++;
    }
    return s->d3d6_tex_ifc;
}

void d3d6_on_colorfill(ddsurf *s, uint32_t bgra) {
    if (!s || !s->dd || !s->dd->d3d6_dev) return;
    d3d6_dev *dev = (d3d6_dev *)s->dd->d3d6_dev;
    if (s != dev->rt_surf && !s->primary && !(s->caps & 0x4)) return;
    pthread_mutex_lock(&dev->mu);
    dev->clear_color[0] = ((bgra >> 16) & 0xff) / 255.0f;
    dev->clear_color[1] = ((bgra >>  8) & 0xff) / 255.0f;
    dev->clear_color[2] = ((bgra >>  0) & 0xff) / 255.0f;
    dev->clear_color[3] = 1.0f;
    dev->clear_flags |= 1;
    if (dev->enc) d6_end_pass(dev);
    pthread_mutex_unlock(&dev->mu);
}

static CAMetalLayer *d6_ensure_metal_layer(d3d6_dev *dev, dddev *d) {
    if (getenv("DAISY_NO_METAL_LAYER") || !d || !d->ly) return nil;
    if (dev->mtl_ly && dev->mtl_parent == d->ly && dev->mtl_w == dev->rw && dev->mtl_h == dev->rh) {
        return dev->mtl_ly;
    }
    int w = dev->rw > 0 ? dev->rw : 640;
    int h = dev->rh > 0 ? dev->rh : 480;
    void (^setup)(void) = ^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (dev->mtl_ly && dev->mtl_parent != d->ly) {
            [dev->mtl_ly removeFromSuperlayer];
            [dev->mtl_ly release];
            dev->mtl_ly = nil;
            dev->mtl_parent = nil;
        }
        if (!dev->mtl_ly) {
            CAMetalLayer *ml = [[CAMetalLayer layer] retain];
            ml.device = dev->mtl;
            ml.pixelFormat = MTLPixelFormatBGRA8Unorm;
            ml.framebufferOnly = NO;
            ml.contentsGravity = kCAGravityResizeAspect;
            ml.opaque = YES;
            ml.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
            ml.displaySyncEnabled = NO;
            ml.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
            ml.frame = d->ly.bounds;
            ml.contentsScale = (d->view && d->view.window) ? d->view.window.backingScaleFactor : 2.0;
            [d->ly addSublayer:ml];
            dev->mtl_ly = ml;
            dev->mtl_parent = d->ly;
        }
        dev->mtl_ly.frame = d->ly.bounds;
        dev->mtl_ly.drawableSize = CGSizeMake((CGFloat)w, (CGFloat)h);
        dev->mtl_w = w;
        dev->mtl_h = h;
        [CATransaction commit];
        [CATransaction flush];
    };
    if (pthread_main_np()) setup(); else dispatch_sync(dispatch_get_main_queue(), setup);
    D6TR("CAMetalLayer attached %dx%d (MTL_HUD_ENABLED=%s)\n", w, h,
         getenv("MTL_HUD_ENABLED") ? getenv("MTL_HUD_ENABLED") : "unset");
    return dev->mtl_ly;
}

int d3d6_present(dddev *d) {
    if (!d || !d->d3d6_dev) return 0;
    d3d6_dev *dev = (d3d6_dev *)d->d3d6_dev;
    pthread_mutex_lock(&dev->mu);
    if (!dev->cmd) {
        /* Nothing drawn yet this frame: still perform pending clear so screen updates */
        d6_begin_pass(dev);
    }
    d6_end_pass(dev);
    dd_attach_layer(d);
    uint32_t cur_idx = (uint32_t)dev->cur;
    IOSurfaceRef io = dev->io_ring[cur_idx];
    id<MTLTexture> src_tex = dev->rt_ring[cur_idx];
    CALayer *ly = d->ly;
    id<MTLCommandBuffer> cb = dev->cmd;
    dev->cmd = nil;
    dev->frame_started = 0;
    dev->cur = (dev->cur + 1) % D6_RING_N;
    dev->frame_num++;
    uint64_t fnum = dev->frame_num;
    if (fnum <= 5 || (fnum % 120) == 0) {
        D6TR("present frame %llu (draws=%llu, hud=%llu, %dx%d)\n",
             (unsigned long long)fnum, (unsigned long long)dev->draw_calls,
             (unsigned long long)dev->hud_scaled_draws, dev->rw, dev->rh);
    }
    dev->draw_calls = 0;
    dev->hud_scaled_draws = 0;
    if (cb) {
        @autoreleasepool {
            CAMetalLayer *ml = d6_ensure_metal_layer(dev, d);
            id<CAMetalDrawable> dr = ml ? [ml nextDrawable] : nil;
            dispatch_semaphore_t sem = dev->inflight;
            if (dr && dr.texture && src_tex) {
                NSUInteger cw = src_tex.width < dr.texture.width ? src_tex.width : dr.texture.width;
                NSUInteger ch = src_tex.height < dr.texture.height ? src_tex.height : dr.texture.height;
                id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
                if (blit) {
                    [blit copyFromTexture:src_tex
                              sourceSlice:0
                              sourceLevel:0
                             sourceOrigin:MTLOriginMake(0, 0, 0)
                               sourceSize:MTLSizeMake(cw, ch, 1)
                                toTexture:dr.texture
                         destinationSlice:0
                         destinationLevel:0
                        destinationOrigin:MTLOriginMake(0, 0, 0)];
                    [blit endEncoding];
                }
                if (fnum == 2 && d3d6_trace()) {
                    [dr addPresentedHandler:^(id<MTLDrawable> presented) {
                        D6TR("frame 2 presentedTime=%.3f\n", (double)presented.presentedTime);
                    }];
                }
                [cb presentDrawable:dr];
                [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                    (void)done;
                    dispatch_semaphore_signal(sem);
                }];
                [cb commit];
                [cb release];
            } else {
                if (io) CFRetain(io);
                if (ly) [ly retain];
                [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                    (void)done;
                    dispatch_semaphore_signal(sem);
                    if (ly && io) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [CATransaction begin];
                            [CATransaction setDisableActions:YES];
                            ly.contents = (id)io;
                            [CATransaction commit];
                            CFRelease(io);
                            [ly release];
                        });
                    } else {
                        if (io) CFRelease(io);
                        if (ly) [ly release];
                    }
                }];
                [cb commit];
                [cb release];
            }
        }
    }
    pthread_mutex_unlock(&dev->mu);
    return 1;
}

void d3d6_free_surface(ddsurf *s) {
    if (!s || !s->d3d6_mtl_tex) return;
    id<MTLTexture> t = (id<MTLTexture>)s->d3d6_mtl_tex;
    [t release];
    s->d3d6_mtl_tex = 0;
}

/* ---------------- IDirect3D3 methods ---------------- */
NATIVE(d3d6_d3d, QueryInterface, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint32_t d1 = a[1] ? *(uint32_t *)P(a[1]) : 0;
    if (d1 == 0 || d1 == 0xBB223240u || d1 == 0x6AAE1EC1u || d1 == 0x3BBA0080u) {
        ((d3d6_d3d *)D6IMPL(a[0]))->ref++;
        PUTOBJ(a[2], a[0]);
        return D3D_OK;
    }
    PUTOBJ(a[2], 0);
    return D3DERR_NOINTERFACE;
}
NATIVE(d3d6_d3d, AddRef, 1)  { return (uint32_t)++((d3d6_d3d *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_d3d, Release, 1) { return (uint32_t)--((d3d6_d3d *)D6IMPL(a[0]))->ref; }

NATIVE(d3d6_d3d, EnumDevices, 3) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t cb = a[1], ctx = a[2];
    /* Match Windows DX6 ordering: 0 = RGB software, 1 = HAL hardware (hg2sim.dll indexes HAL at slot 1) */
    static const uint8_t guid_rgb[16] = {0x60,0x5c,0x66,0xa4, 0x73,0x26, 0xcf,0x11, 0xa3,0x1a,0x00,0xaa,0x00,0xb9,0x33,0x56};
    static const uint8_t guid_hal[16] = {0xe0,0x3d,0xe6,0x84, 0xaa,0x46, 0xcf,0x11, 0x81,0x6f,0x00,0x00,0xc0,0x20,0x15,0x6e};
    uint8_t *g = lo_alloc(16, 1);
    char *desc = lo_alloc(128, 1);
    char *name = lo_alloc(64, 1);
    uint8_t *hw = lo_alloc(252, 1);
    uint8_t *hel = lo_alloc(252, 1);
    for (int i = 0; i < 2; i++) {
        memcpy(g, i == 0 ? guid_rgb : guid_hal, 16);
        strcpy(name, i == 0 ? "RGB Emulation" : "Direct3D HAL");
        strcpy(desc, i == 0 ? "Direct3D RGB Software Emulation" : "DAISY Metal Direct3D6 HAL");
        memset(hw, 0, 252); *(uint32_t *)hw = 252;
        memset(hel, 0, 252); *(uint32_t *)hel = 252;
        if (i == 0) {
            fill_d3d6_desc(hel, 0);
            ((uint32_t *)hw)[2] = 0; /* HW dcmColorModel = 0 -> callback classifies as non-HAL */
        } else {
            fill_d3d6_desc(hw, 1);
            fill_d3d6_desc(hel, 0);
        }
        uint32_t args[6] = { A32(g), A32(desc), A32(name), A32(hw), A32(hel), ctx };
        if (!(uint32_t)pe2_callback(cb, args, 6)) break;
    }
    lo_free(g); lo_free(desc); lo_free(name); lo_free(hw); lo_free(hel);
    D6TR("EnumDevices completed (2 devices: RGB + HAL)\n");
    return D3D_OK;
}

NATIVE(d3d6_d3d, CreateLight, 3) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d6_tables();
    d3d6_dummy *l = calloc(1, sizeof *l); l->ref = 1;
    PUTOBJ(a[1], d6_wrap(l, vt_light, 0));
    return D3D_OK;
}
NATIVE(d3d6_d3d, CreateMaterial, 3) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d6_tables();
    d3d6_dummy *m = calloc(1, sizeof *m); m->ref = 1;
    PUTOBJ(a[1], d6_wrap(m, vt_mat3, 0));
    return D3D_OK;
}
NATIVE(d3d6_d3d, CreateViewport, 3) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d6_tables();
    d3d6_d3d *d3d = D6IMPL(a[0]);
    d3d6_vp *vp = calloc(1, sizeof *vp);
    vp->ref = 1;
    vp->d3d = d3d;
    vp->w = (uint32_t)(d3d->dd ? d3d->dd->mw : 640);
    vp->h = (uint32_t)(d3d->dd ? d3d->dd->mh : 480);
    vp->maxz = 1.0f;
    vp->ifc = d6_wrap(vp, vt_vp3, 0);
    PUTOBJ(a[1], vp->ifc);
    D6TR("CreateViewport -> %#x (%ux%u)\n", vp->ifc, vp->w, vp->h);
    return D3D_OK;
}
NATIVE(d3d6_d3d, FindDevice, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint8_t *res = P(a[2]);
    fill_d3d6_desc(res + 20, 1);
    return D3D_OK;
}
NATIVE(d3d6_d3d, CreateDevice, 5) {
    if (!a[2] || !a[3]) return D3DERR_INVALIDPARAMS;
    d6_tables();
    d3d6_d3d *d3d = D6IMPL(a[0]);
    ddsurf *rt = (ddsurf *)D6IMPL(a[2]);
    d3d6_dev *dev = d6_dev_create(d3d, rt, a[2]);
    if (!dev) { PUTOBJ(a[3], 0); return D3DERR_GENERIC; }
    dev->ifc = d6_wrap(dev, vt_dev3, 0);
    PUTOBJ(a[3], dev->ifc);
    return D3D_OK;
}
NATIVE(d3d6_d3d, CreateVertexBuffer, 5) { if (a[2]) PUTOBJ(a[2], 0); return D3DERR_UNSUPPORTED; }
NATIVE(d3d6_d3d, EnumZBufferFormats, 4) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint32_t *pf = lo_alloc(32, 1);
    static const uint32_t zfmts[][2] = { {16, 0x0000FFFFu}, {24, 0x00FFFFFFu}, {32, 0xFFFFFFFFu} };
    for (int i = 0; i < 3; i++) {
        memset(pf, 0, 32);
        pf[0] = 32;
        pf[1] = 0x400;               /* DDPF_ZBUFFER */
        pf[3] = zfmts[i][0];         /* dwZBufferBitDepth */
        pf[5] = zfmts[i][1];         /* dwZBitMask */
        uint32_t args[2] = { A32(pf), a[3] };
        if (!(uint32_t)pe2_callback(a[2], args, 2)) break;
    }
    lo_free(pf);
    return D3D_OK;
}
NATIVE(d3d6_d3d, EvictManagedTextures, 1) { return D3D_OK; }

/* ---------------- IDirect3DDevice3 methods ---------------- */
NATIVE(d3d6_dev, QueryInterface, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint32_t d1 = a[1] ? *(uint32_t *)P(a[1]) : 0;
    if (d1 == 0 || d1 == 0xB0AB3B60u || d1 == 0x93281501u || d1 == 0x64108800u) {
        ((d3d6_dev *)D6IMPL(a[0]))->ref++;
        PUTOBJ(a[2], a[0]);
        return D3D_OK;
    }
    PUTOBJ(a[2], 0);
    return D3DERR_NOINTERFACE;
}
NATIVE(d3d6_dev, AddRef, 1)  { return (uint32_t)++((d3d6_dev *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_dev, Release, 1) {
    d3d6_dev *dev = D6IMPL(a[0]);
    uint32_t r = (uint32_t)--dev->ref;
    if (r == 0) {
        pthread_mutex_lock(&dev->mu);
        d6_end_pass(dev);
        if (dev->cmd) { [dev->cmd commit]; [dev->cmd waitUntilCompleted]; [dev->cmd release]; dev->cmd = nil; }
        for (int i = 0; i < D6_RING_N; i++) {
            if (dev->rt_ring[i]) { [dev->rt_ring[i] release]; dev->rt_ring[i] = nil; }
            if (dev->io_ring[i]) { CFRelease(dev->io_ring[i]); dev->io_ring[i] = nil; }
            if (dev->vb_ring[i]) { [dev->vb_ring[i] release]; dev->vb_ring[i] = nil; }
            if (dev->ib_ring[i]) { [dev->ib_ring[i] release]; dev->ib_ring[i] = nil; }
        }
        if (dev->depth_tex) { [dev->depth_tex release]; dev->depth_tex = nil; }
        CAMetalLayer *old_ml = dev->mtl_ly;
        dev->mtl_ly = nil;
        dev->mtl_parent = nil;
        dev->mtl_w = dev->mtl_h = 0;
        if (dev->dd && dev->dd->d3d6_dev == dev) dev->dd->d3d6_dev = 0;
        pthread_mutex_unlock(&dev->mu);
        if (old_ml) {
            void (^rm)(void) = ^{
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                [old_ml removeFromSuperlayer];
                [old_ml release];
                [CATransaction commit];
            };
            if (pthread_main_np()) rm(); else dispatch_async(dispatch_get_main_queue(), rm);
        }
        D6TR("Direct3DDevice3 released\n");
    }
    return r;
}
NATIVE(d3d6_dev, GetCaps, 3) {
    if (a[1]) fill_d3d6_desc(P(a[1]), 1);
    if (a[2]) fill_d3d6_desc(P(a[2]), 0);
    return D3D_OK;
}
NATIVE(d3d6_dev, GetStats, 2) { if (a[1]) memset(P(a[1]), 0, 28); return D3D_OK; }
NATIVE(d3d6_dev, AddViewport, 2) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (a[1]) { d3d6_vp *vp = D6IMPL(a[1]); vp->dev = dev; if (!dev->cur_vp) dev->cur_vp = vp; }
    return D3D_OK;
}
NATIVE(d3d6_dev, DeleteViewport, 2) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (a[1] && dev->cur_vp == D6IMPL(a[1])) dev->cur_vp = 0;
    return D3D_OK;
}
NATIVE(d3d6_dev, NextViewport, 4) { if (a[2]) PUTOBJ(a[2], 0); return D3DERR_UNSUPPORTED; }
NATIVE(d3d6_dev, EnumTextureFormats, 3) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t *pf = lo_alloc(32, 1);
    static const uint32_t fmts[][6] = {
        /* flags, bpp, rmask, gmask, bmask, amask */
        { 0x40, 16, 0x0000F800u, 0x000007E0u, 0x0000001Fu, 0x00000000u }, /* RGB565 */
        { 0x41, 16, 0x00007C00u, 0x000003E0u, 0x0000001Fu, 0x00008000u }, /* ARGB1555 */
        { 0x41, 16, 0x00000F00u, 0x000000F0u, 0x0000000Fu, 0x0000F000u }, /* ARGB4444 */
        { 0x40, 32, 0x00FF0000u, 0x0000FF00u, 0x000000FFu, 0x00000000u }, /* XRGB8888 */
        { 0x41, 32, 0x00FF0000u, 0x0000FF00u, 0x000000FFu, 0xFF000000u }, /* ARGB8888 */
    };
    for (int i = 0; i < 5; i++) {
        memset(pf, 0, 32);
        pf[0] = 32;
        pf[1] = fmts[i][0];
        pf[3] = fmts[i][1];
        pf[4] = fmts[i][2];
        pf[5] = fmts[i][3];
        pf[6] = fmts[i][4];
        pf[7] = fmts[i][5];
        uint32_t args[2] = { A32(pf), a[2] };
        if (!(uint32_t)pe2_callback(a[1], args, 2)) break;
    }
    lo_free(pf);
    return D3D_OK;
}
NATIVE(d3d6_dev, BeginScene, 1) { return D3D_OK; }
NATIVE(d3d6_dev, EndScene, 1)   { return D3D_OK; }
NATIVE(d3d6_dev, GetDirect3D, 2) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d3d6_dev *dev = D6IMPL(a[0]);
    dev->d3d->ref++;
    PUTOBJ(a[1], dev->d3d->ifc);
    return D3D_OK;
}
NATIVE(d3d6_dev, SetCurrentViewport, 2) {
    d3d6_dev *dev = D6IMPL(a[0]);
    dev->cur_vp = a[1] ? (d3d6_vp *)D6IMPL(a[1]) : 0;
    if (dev->cur_vp) dev->cur_vp->dev = dev;
    return D3D_OK;
}
NATIVE(d3d6_dev, GetCurrentViewport, 2) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d3d6_dev *dev = D6IMPL(a[0]);
    if (!dev->cur_vp) { PUTOBJ(a[1], 0); return D3DERR_GENERIC; }
    dev->cur_vp->ref++;
    PUTOBJ(a[1], dev->cur_vp->ifc);
    return D3D_OK;
}
NATIVE(d3d6_dev, SetRenderTarget, 3) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (a[1]) { dev->rt_surf = (ddsurf *)D6IMPL(a[1]); dev->rt_surf_ifc = a[1]; }
    return D3D_OK;
}
NATIVE(d3d6_dev, GetRenderTarget, 2) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d3d6_dev *dev = D6IMPL(a[0]);
    PUTOBJ(a[1], dev->rt_surf_ifc);
    return D3D_OK;
}
NATIVE(d3d6_dev, Begin, 4)        { return D3D_OK; }
NATIVE(d3d6_dev, BeginIndexed, 6) { return D3D_OK; }
NATIVE(d3d6_dev, Vertex, 2)       { return D3D_OK; }
NATIVE(d3d6_dev, Index, 2)        { return D3D_OK; }
NATIVE(d3d6_dev, End, 2)          { return D3D_OK; }
NATIVE(d3d6_dev, GetRenderState, 3) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (a[2] && a[1] < 160) *(uint32_t *)P(a[2]) = dev->rs[a[1]];
    return D3D_OK;
}
NATIVE(d3d6_dev, SetRenderState, 3) {
    d3d6_dev *dev = D6IMPL(a[0]);
    uint32_t st = a[1], val = a[2];
    if (st < 160) dev->rs[st] = val;
    /* Legacy D3D6 render-state aliases */
    if (st == 1 && val == 0) { dev->tex[0] = 0; }                              /* TEXTUREHANDLE = 0 */
    else if (st == 3)  { dev->tss[0][13] = val; dev->tss[0][14] = val; }       /* TEXTUREADDRESS */
    else if (st == 44) { dev->tss[0][13] = val; }                              /* TEXTUREADDRESSU */
    else if (st == 45) { dev->tss[0][14] = val; }                              /* TEXTUREADDRESSV */
    else if (st == 17) { dev->tss[0][16] = (val == 1) ? 1 : 2; }               /* TEXTUREMAG */
    else if (st == 18) { dev->tss[0][17] = (val == 1) ? 1 : 2; }               /* TEXTUREMIN */
    return D3D_OK;
}
NATIVE(d3d6_dev, GetLightState, 3)     { if (a[2]) *(uint32_t *)P(a[2]) = 0; return D3D_OK; }
NATIVE(d3d6_dev, SetLightState, 3)     { return D3D_OK; }
NATIVE(d3d6_dev, SetTransform, 3)      { return D3D_OK; }
NATIVE(d3d6_dev, GetTransform, 3)      { return D3D_OK; }
NATIVE(d3d6_dev, MultiplyTransform, 3) { return D3D_OK; }

NATIVE(d3d6_dev, DrawPrimitive, 6) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (!a[3] || !a[4]) return D3D_OK;
    d6_draw(dev, a[1], a[2], (const uint8_t *)P(a[3]), a[4], 0, 0);
    return D3D_OK;
}
NATIVE(d3d6_dev, DrawIndexedPrimitive, 8) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (!a[3] || !a[4] || !a[5] || !a[6]) return D3D_OK;
    d6_draw(dev, a[1], a[2], (const uint8_t *)P(a[3]), a[4], (const uint16_t *)P(a[5]), a[6]);
    return D3D_OK;
}
NATIVE(d3d6_dev, SetClipStatus, 2)               { return D3D_OK; }
NATIVE(d3d6_dev, GetClipStatus, 2)               { if (a[1]) memset(P(a[1]), 0, 28); return D3D_OK; }
NATIVE(d3d6_dev, DrawPrimitiveStrided, 6)        { return D3D_OK; }
NATIVE(d3d6_dev, DrawIndexedPrimitiveStrided, 8) { return D3D_OK; }
NATIVE(d3d6_dev, DrawPrimitiveVB, 6)             { return D3D_OK; }
NATIVE(d3d6_dev, DrawIndexedPrimitiveVB, 6)      { return D3D_OK; }
NATIVE(d3d6_dev, ComputeSphereVisibility, 6)     { return D3D_OK; }
NATIVE(d3d6_dev, GetTexture, 3) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint32_t st = a[1];
    PUTOBJ(a[2], (st < 8 && dev->tex[st]) ? dev->tex[st]->d3d6_tex_ifc : 0);
    return D3D_OK;
}
NATIVE(d3d6_dev, SetTexture, 3) {
    d3d6_dev *dev = D6IMPL(a[0]);
    uint32_t st = a[1];
    if (st < 8) {
        if (!a[2]) {
            dev->tex[st] = 0;
        } else {
            d3d6_tex *t = D6IMPL(a[2]);
            dev->tex[st] = t ? t->surf : 0;
        }
    }
    return D3D_OK;
}
NATIVE(d3d6_dev, GetTextureStageState, 4) {
    d3d6_dev *dev = D6IMPL(a[0]);
    if (a[3] && a[1] < 8 && a[2] < 32) *(uint32_t *)P(a[3]) = dev->tss[a[1]][a[2]];
    return D3D_OK;
}
NATIVE(d3d6_dev, SetTextureStageState, 4) {
    d3d6_dev *dev = D6IMPL(a[0]);
    uint32_t st = a[1], type = a[2], val = a[3];
    if (st < 8 && type < 32) {
        dev->tss[st][type] = val;
        if (type == 12) { dev->tss[st][13] = val; dev->tss[st][14] = val; } /* D3DTSS_ADDRESS -> U & V */
    }
    return D3D_OK;
}
NATIVE(d3d6_dev, ValidateDevice, 2) {
    if (a[1]) *(uint32_t *)P(a[1]) = 1;
    return D3D_OK;
}

/* ---------------- IDirect3DViewport3 methods ---------------- */
NATIVE(d3d6_vp, QueryInterface, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    uint32_t d1 = a[1] ? *(uint32_t *)P(a[1]) : 0;
    if (d1 == 0 || d1 == 0xB0AB3B61u || d1 == 0x93281500u || d1 == 0x4417C146u) {
        ((d3d6_vp *)D6IMPL(a[0]))->ref++;
        PUTOBJ(a[2], a[0]);
        return D3D_OK;
    }
    PUTOBJ(a[2], 0);
    return D3DERR_NOINTERFACE;
}
NATIVE(d3d6_vp, AddRef, 1)  { return (uint32_t)++((d3d6_vp *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_vp, Release, 1) { return (uint32_t)--((d3d6_vp *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_vp, Initialize, 2) { return D3D_OK; }
NATIVE(d3d6_vp, GetViewport, 2) {
    d3d6_vp *vp = D6IMPL(a[0]);
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t *u = P(a[1]);
    u[0] = 44; u[1] = vp->x; u[2] = vp->y; u[3] = vp->w; u[4] = vp->h;
    return D3D_OK;
}
NATIVE(d3d6_vp, SetViewport, 2) {
    d3d6_vp *vp = D6IMPL(a[0]);
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t *u = P(a[1]);
    vp->x = u[1]; vp->y = u[2]; vp->w = u[3]; vp->h = u[4];
    return D3D_OK;
}
NATIVE(d3d6_vp, TransformVertices, 4)    { return D3D_OK; }
NATIVE(d3d6_vp, LightElements, 3)        { return D3D_OK; }
NATIVE(d3d6_vp, SetBackground, 2)        { ((d3d6_vp *)D6IMPL(a[0]))->bg_mat = a[1]; return D3D_OK; }
NATIVE(d3d6_vp, GetBackground, 3)        { if (a[1]) *(uint32_t *)P(a[1]) = ((d3d6_vp *)D6IMPL(a[0]))->bg_mat; if (a[2]) *(uint32_t *)P(a[2]) = 0; return D3D_OK; }
NATIVE(d3d6_vp, SetBackgroundDepth, 2)   { return D3D_OK; }
NATIVE(d3d6_vp, GetBackgroundDepth, 3)   { if (a[1]) PUTOBJ(a[1], 0); if (a[2]) *(uint32_t *)P(a[2]) = 0; return D3D_OK; }
NATIVE(d3d6_vp, Clear, 4) {
    d3d6_vp *vp = D6IMPL(a[0]);
    d3d6_dev *dev = vp->dev ? vp->dev : (vp->d3d && vp->d3d->dd ? (d3d6_dev *)vp->d3d->dd->d3d6_dev : 0);
    if (!dev) return D3D_OK;
    uint32_t flags = a[3];
    pthread_mutex_lock(&dev->mu);
    if (flags & 1) { dev->clear_color[0] = dev->clear_color[1] = dev->clear_color[2] = 0.0f; dev->clear_color[3] = 1.0f; dev->clear_flags |= 1; }
    if (flags & 2) { dev->clear_z = 1.0f; dev->clear_flags |= 2; }
    if (dev->enc) d6_end_pass(dev);
    pthread_mutex_unlock(&dev->mu);
    return D3D_OK;
}
NATIVE(d3d6_vp, AddLight, 2)             { return D3D_OK; }
NATIVE(d3d6_vp, DeleteLight, 2)          { return D3D_OK; }
NATIVE(d3d6_vp, NextLight, 4)            { if (a[2]) PUTOBJ(a[2], 0); return D3DERR_UNSUPPORTED; }
NATIVE(d3d6_vp, GetViewport2, 2) {
    d3d6_vp *vp = D6IMPL(a[0]);
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t *u = P(a[1]);
    memset(u, 0, 44);
    u[0] = 44; u[1] = vp->x; u[2] = vp->y; u[3] = vp->w; u[4] = vp->h;
    memcpy(u + 9, &vp->minz, 4); memcpy(u + 10, &vp->maxz, 4);
    return D3D_OK;
}
NATIVE(d3d6_vp, SetViewport2, 2) {
    d3d6_vp *vp = D6IMPL(a[0]);
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    uint32_t *u = P(a[1]);
    vp->x = u[1]; vp->y = u[2]; vp->w = u[3]; vp->h = u[4];
    memcpy(&vp->minz, u + 9, 4); memcpy(&vp->maxz, u + 10, 4);
    D6TR("SetViewport2 (%u, %u, %ux%u, z=%.2f..%.2f)\n", vp->x, vp->y, vp->w, vp->h, vp->minz, vp->maxz);
    return D3D_OK;
}
NATIVE(d3d6_vp, SetBackgroundDepth2, 2)  { return D3D_OK; }
NATIVE(d3d6_vp, GetBackgroundDepth2, 3)  { if (a[1]) PUTOBJ(a[1], 0); if (a[2]) *(uint32_t *)P(a[2]) = 0; return D3D_OK; }
NATIVE(d3d6_vp, Clear2, 7) {
    d3d6_vp *vp = D6IMPL(a[0]);
    d3d6_dev *dev = vp->dev ? vp->dev : (vp->d3d && vp->d3d->dd ? (d3d6_dev *)vp->d3d->dd->d3d6_dev : 0);
    if (!dev) return D3D_OK;
    uint32_t flags = a[3], col = a[4];
    float zv = u2f(a[5]);
    pthread_mutex_lock(&dev->mu);
    if (flags & 1) {
        dev->clear_color[0] = ((col >> 16) & 0xff) / 255.0f;
        dev->clear_color[1] = ((col >>  8) & 0xff) / 255.0f;
        dev->clear_color[2] = ((col >>  0) & 0xff) / 255.0f;
        dev->clear_color[3] = 1.0f;
        dev->clear_flags |= 1;
    }
    if (flags & 2) { dev->clear_z = zv; dev->clear_flags |= 2; }
    if (dev->enc) d6_end_pass(dev);
    pthread_mutex_unlock(&dev->mu);
    return D3D_OK;
}

/* ---------------- IDirect3DTexture2 methods ---------------- */
NATIVE(d3d6_tex, QueryInterface, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    d3d6_tex *t = D6IMPL(a[0]);
    uint32_t d1 = a[1] ? *(uint32_t *)P(a[1]) : 0;
    if (d1 == 0 || d1 == 0x93281502u || d1 == 0x2CDCD9E0u) {
        t->ref++;
        PUTOBJ(a[2], a[0]);
        return D3D_OK;
    }
    uint32_t s_ifc = dd_surf_query_ifc(t->surf, d1, 3);
    if (s_ifc) { PUTOBJ(a[2], s_ifc); return D3D_OK; }
    PUTOBJ(a[2], 0);
    return D3DERR_NOINTERFACE;
}
NATIVE(d3d6_tex, AddRef, 1)  { return (uint32_t)++((d3d6_tex *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_tex, Release, 1) { return (uint32_t)--((d3d6_tex *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_tex, GetHandle, 3) {
    if (!a[2]) return D3DERR_INVALIDPARAMS;
    *(uint32_t *)P(a[2]) = a[0];
    return D3D_OK;
}
NATIVE(d3d6_tex, PaletteChanged, 3) {
    d3d6_tex *t = D6IMPL(a[0]);
    if (t && t->surf) t->surf->uniq++;
    return D3D_OK;
}
NATIVE(d3d6_tex, Load, 2) {
    if (!a[1]) return D3DERR_INVALIDPARAMS;
    d3d6_tex *dst = D6IMPL(a[0]);
    d3d6_tex *src = D6IMPL(a[1]);
    if (!dst || !src || !dst->surf || !src->surf) return D3DERR_INVALIDPARAMS;
    dd_copy_surface_px(dst->surf, src->surf);
    return D3D_OK;
}

/* ---------------- Dummy IDirect3DMaterial3 & IDirect3DLight ---------------- */
NATIVE(d3d6_mat, QueryInterface, 3) { if (a[2]) PUTOBJ(a[2], 0); return D3DERR_NOINTERFACE; }
NATIVE(d3d6_mat, AddRef, 1)         { return (uint32_t)++((d3d6_dummy *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_mat, Release, 1)        { return (uint32_t)--((d3d6_dummy *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_mat, SetMaterial, 2)    { return D3D_OK; }
NATIVE(d3d6_mat, GetMaterial, 2)    { return D3D_OK; }
NATIVE(d3d6_mat, GetHandle, 3)      { if (a[2]) *(uint32_t *)P(a[2]) = a[0]; return D3D_OK; }

NATIVE(d3d6_light, QueryInterface, 3) { if (a[2]) PUTOBJ(a[2], 0); return D3DERR_NOINTERFACE; }
NATIVE(d3d6_light, AddRef, 1)         { return (uint32_t)++((d3d6_dummy *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_light, Release, 1)        { return (uint32_t)--((d3d6_dummy *)D6IMPL(a[0]))->ref; }
NATIVE(d3d6_light, Initialize, 2)     { return D3D_OK; }
NATIVE(d3d6_light, SetLight, 2)       { return D3D_OK; }
NATIVE(d3d6_light, GetLight, 2)       { return D3D_OK; }
