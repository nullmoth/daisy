/* Post-processing at present (see d3d9_post.h). The FXAA shader follows FXAA 3.11 "quality" by Timothy Lottes
   (NVIDIA, 2011; free to use with its notice: "Copyright (c) 2011 NVIDIA Corporation. All rights reserved."), rewritten
   in Metal: the luma edge test, the search along the edge and the sub-pixel blend, with 8 search steps. It is DAISY's
   own shader, compiled from source when the device is made, as the StretchRect shader is. */
#import "d3d9_post.h"
#import <MetalFX/MetalFX.h>
#include <stdio.h>
#include <string.h>

static const char *POST_SRC =
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct V { float4 pos [[position]]; float2 uv; };\n"
"vertex V post_vs(uint id [[vertex_id]]) {\n"
"    float2 p = float2((id << 1) & 2, id & 2) * 2.0 - 1.0;   // one triangle covering the target\n"
"    V o; o.pos = float4(p, 0, 1); o.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5); return o;\n"
"}\n"
"fragment float4 post_copy(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    return t.sample(s, in.uv, level(0));\n"
"}\n"
"static float L(float4 c) { return dot(c.rgb, float3(0.299, 0.587, 0.114)); }\n"
"fragment float4 post_fxaa(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    float2 rcp = 1.0 / float2(t.get_width(), t.get_height());\n"
"    float2 uv = (floor(in.pos.xy) + 0.5) * rcp;\n"
"    float4 rgbM = t.sample(s, uv, level(0));\n"
"    float lM = L(rgbM);\n"
"    float lS = L(t.sample(s, uv, level(0), int2(0, 1))), lE = L(t.sample(s, uv, level(0), int2(1, 0)));\n"
"    float lN = L(t.sample(s, uv, level(0), int2(0, -1))), lW = L(t.sample(s, uv, level(0), int2(-1, 0)));\n"
"    float rMax = max(max(max(lS, lE), max(lN, lW)), lM), rMin = min(min(min(lS, lE), min(lN, lW)), lM);\n"
"    float range = rMax - rMin;\n"
"    if (range < max(0.0312, rMax * 0.125)) return rgbM;\n"
"    float lNW = L(t.sample(s, uv, level(0), int2(-1, -1))), lSE = L(t.sample(s, uv, level(0), int2(1, 1)));\n"
"    float lNE = L(t.sample(s, uv, level(0), int2(1, -1))), lSW = L(t.sample(s, uv, level(0), int2(-1, 1)));\n"
"    float lNS = lN + lS, lWE = lW + lE, subpixNSWE = lNS + lWE;\n"
"    float eH1 = -2.0 * lM + lNS, eV1 = -2.0 * lM + lWE;\n"
"    float lNESE = lNE + lSE, lNWNE = lNW + lNE;\n"
"    float eH2 = -2.0 * lE + lNESE, eV2 = -2.0 * lN + lNWNE;\n"
"    float lNWSW = lNW + lSW, lSWSE = lSW + lSE;\n"
"    float eH4 = abs(eH1) * 2.0 + abs(eH2), eV4 = abs(eV1) * 2.0 + abs(eV2);\n"
"    float eH3 = -2.0 * lW + lNWSW, eV3 = -2.0 * lS + lSWSE;\n"
"    float eH = abs(eH3) + eH4, eV = abs(eV3) + eV4;\n"
"    bool horz = eH >= eV;\n"
"    float lengthSign = horz ? rcp.y : rcp.x;\n"
"    if (!horz) { lN = lW; lS = lE; }\n"
"    float subpixB = ((subpixNSWE * 2.0 + lNWSW + lNESE) / 12.0) - lM;\n"
"    float gN = lN - lM, gS = lS - lM;\n"
"    float lNN = lN + lM, lSS = lS + lM;\n"
"    bool pairN = abs(gN) >= abs(gS);\n"
"    float gradient = max(abs(gN), abs(gS));\n"
"    if (pairN) lengthSign = -lengthSign;\n"
"    float subpixC = saturate(abs(subpixB) / range);\n"
"    float2 posB = uv; if (!horz) posB.x += lengthSign * 0.5; else posB.y += lengthSign * 0.5;\n"
"    float2 off = horz ? float2(rcp.x, 0) : float2(0, rcp.y);\n"
"    float2 posN = posB - off, posP = posB + off;\n"
"    if (!pairN) lNN = lSS;\n"
"    float gScaled = gradient * 0.25, lMM = lM - lNN * 0.5;\n"
"    float eN = L(t.sample(s, posN, level(0))) - lNN * 0.5, eP = L(t.sample(s, posP, level(0))) - lNN * 0.5;\n"
"    bool doneN = abs(eN) >= gScaled, doneP = abs(eP) >= gScaled;\n"
"    const float steps[8] = {1.5, 2.0, 2.0, 2.0, 2.0, 4.0, 8.0, 8.0};\n"
"    for (int i = 0; i < 8 && !(doneN && doneP); i++) {\n"
"        if (!doneN) { posN -= off * steps[i]; eN = L(t.sample(s, posN, level(0))) - lNN * 0.5; doneN = abs(eN) >= gScaled; }\n"
"        if (!doneP) { posP += off * steps[i]; eP = L(t.sample(s, posP, level(0))) - lNN * 0.5; doneP = abs(eP) >= gScaled; }\n"
"    }\n"
"    float dN = horz ? uv.x - posN.x : uv.y - posN.y, dP = horz ? posP.x - uv.x : posP.y - uv.y;\n"
"    bool lMLTZero = lMM < 0.0;\n"
"    bool goodN = (eN < 0.0) != lMLTZero, goodP = (eP < 0.0) != lMLTZero;\n"
"    bool dirN = dN < dP;\n"
"    float pixelOffset = -min(dN, dP) / (dP + dN) + 0.5;\n"
"    float subpixF = (-2.0 * subpixC + 3.0) * subpixC * subpixC;\n"
"    float offs = max((dirN ? goodN : goodP) ? pixelOffset : 0.0, subpixF * subpixF * 0.75);\n"
"    if (!horz) uv.x += offs * lengthSign; else uv.y += offs * lengthSign;\n"
"    return float4(t.sample(s, uv, level(0)).rgb, rgbM.a);\n"
"}\n";

struct d3d_post {
    id<MTLDevice> dev;
    id<MTLRenderPipelineState> fxaa, copy; id<MTLSamplerState> lin;
    id<MTLTexture> mid;          /* the FXAA result at the frame's size, when it is scaled afterwards */
    id<MTLTexture> up;           /* MetalFX output at the screen's size (copied to the drawable) */
    id<MTLFXSpatialScaler> scaler; uint32_t sw, sh, dw, dh;
    int mfx_ok, broken;
};

static id<MTLRenderPipelineState> post_pipe(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *frag) {
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    id<MTLFunction> v = [lib newFunctionWithName:@"post_vs"], f = [lib newFunctionWithName:frag];
    pd.vertexFunction = v; pd.fragmentFunction = f; pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    NSError *e = nil; id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:pd error:&e];
    if (!p) fprintf(stderr, "d3d: post pipeline %s: %s\n", frag.UTF8String, e.localizedDescription.UTF8String);
    [v release]; [f release]; [pd release];
    return p;
}

d3d_post *d3d_post_new(id<MTLDevice> dev) {
    d3d_post *p = calloc(1, sizeof *p);
    p->dev = [dev retain];
    NSError *e = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:@(POST_SRC) options:nil error:&e];
    if (!lib) { fprintf(stderr, "d3d: post shaders: %s\n", e.localizedDescription.UTF8String); p->broken = 1; return p; }
    p->fxaa = post_pipe(dev, lib, @"post_fxaa"); p->copy = post_pipe(dev, lib, @"post_copy");
    [lib release];
    if (!p->fxaa || !p->copy) p->broken = 1;
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    p->lin = [dev newSamplerStateWithDescriptor:sd]; [sd release];
    if (@available(macOS 13.0, *)) p->mfx_ok = [MTLFXSpatialScalerDescriptor supportsDevice:dev];
    return p;
}
int d3d_post_metalfx_ok(d3d_post *p) { return p && p->mfx_ok && !p->broken; }

static void draw(d3d_post *p, id<MTLCommandBuffer> cb, id<MTLRenderPipelineState> ps, id<MTLTexture> src, id<MTLTexture> dst) {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst; rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
    [en setRenderPipelineState:ps]; [en setFragmentTexture:src atIndex:0]; [en setFragmentSamplerState:p->lin atIndex:0];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en endEncoding];
}
static id<MTLTexture> private_tex(id<MTLDevice> dev, uint32_t w, uint32_t h, MTLTextureUsage u) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    td.usage = u; td.storageMode = MTLStorageModePrivate;
    return [dev newTextureWithDescriptor:td];
}
/* the intermediates and the scaler follow the sizes: a Reset or a window on another display changes them */
static int fit(d3d_post *p, uint32_t sw, uint32_t sh, uint32_t dw, uint32_t dh) {
    if (p->sw == sw && p->sh == sh && p->dw == dw && p->dh == dh) return 1;
    [p->mid release]; p->mid = nil; [p->up release]; p->up = nil; [p->scaler release]; p->scaler = nil;
    p->sw = sw; p->sh = sh; p->dw = dw; p->dh = dh;
    p->mid = private_tex(p->dev, sw, sh, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (p->mfx_ok && (dw != sw || dh != sh)) {
        if (@available(macOS 13.0, *)) {
            MTLFXSpatialScalerDescriptor *sd = [MTLFXSpatialScalerDescriptor new];
            sd.colorTextureFormat = MTLPixelFormatBGRA8Unorm; sd.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
            sd.inputWidth = sw; sd.inputHeight = sh; sd.outputWidth = dw; sd.outputHeight = dh;
            sd.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            p->scaler = [sd newSpatialScalerWithDevice:p->dev]; [sd release];
            if (p->scaler) p->up = private_tex(p->dev, dw, dh, p->scaler.outputTextureUsage);
            else fprintf(stderr, "d3d: MetalFX scaler %ux%u -> %ux%u not made; linear scaling\n", sw, sh, dw, dh);
        }
    }
    return p->mid != nil;
}

int d3d_post_encode(d3d_post *p, id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst, int aa) {
    if (!p || p->broken || !src || !dst) return 0;
    uint32_t sw = (uint32_t)src.width, sh = (uint32_t)src.height, dw = (uint32_t)dst.width, dh = (uint32_t)dst.height;
    int scale = sw != dw || sh != dh;
    if (!scale && !aa) return 0;
    if (!fit(p, sw, sh, dw, dh)) return 0;
    id<MTLTexture> in = src;
    if (aa) { id<MTLTexture> o = scale ? p->mid : dst; draw(p, cb, p->fxaa, src, o); in = o; }
    if (!scale) return 1;
    if (p->scaler && in.pixelFormat != MTLPixelFormatBGRA8Unorm) { draw(p, cb, p->copy, in, p->mid); in = p->mid; }   /* MetalFX takes only the format it was made for */
    if (p->scaler) {
        if (@available(macOS 13.0, *)) {
            p->scaler.colorTexture = in; p->scaler.outputTexture = p->up;
            p->scaler.inputContentWidth = sw; p->scaler.inputContentHeight = sh;
            [p->scaler encodeToCommandBuffer:cb];
            id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
            [be copyFromTexture:p->up sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(dw, dh, 1)
                      toTexture:dst destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
            [be endEncoding];
            return 1;
        }
    }
    draw(p, cb, p->copy, in, dst);
    return 1;
}

int d3d_aa_choice(const char *env, uint32_t ms_type, int queried) {
    if (env) return strcmp(env, "off") != 0;
    if (ms_type >= 1) return 1;
    return !queried;
}
