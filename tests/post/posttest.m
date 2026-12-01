/* Standalone test of runtime/d3d9_post.m (FXAA + MetalFX upscaling): bash tests/post/run.sh */
#import <Metal/Metal.h>
#include <stdio.h>
#include "../../runtime/d3d9_post.h"

static id<MTLDevice> dev; static id<MTLCommandQueue> q; static int fails;
static void check(const char *name, int ok) { printf("%s %s\n", ok ? "PASS" : "FAIL", name); if (!ok) fails++; }

static id<MTLTexture> tex(uint32_t w, uint32_t h, const uint8_t *px) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite; td.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    if (px) [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:w * 4];
    return t;
}
static uint8_t *readback(id<MTLTexture> t) {
    uint8_t *p = malloc(t.width * t.height * 4);
    [t getBytes:p bytesPerRow:t.width * 4 fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
    return p;
}
static int run(d3d_post *p, id<MTLTexture> s, id<MTLTexture> d, int aa) {
    id<MTLCommandBuffer> cb = [q commandBuffer];
    int r = d3d_post_encode(p, cb, s, d, aa);
    [cb commit]; [cb waitUntilCompleted];
    return r && cb.status == MTLCommandBufferStatusCompleted;
}

int main(void) {
    @autoreleasepool {
        dev = MTLCreateSystemDefaultDevice(); q = [dev newCommandQueue];
        d3d_post *p = d3d_post_new(dev);
        /* post_fxaa_softens_edge: black above y = x, white below */
        { uint8_t px[64 * 64 * 4];
          for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) { uint8_t v = y > x ? 255 : 0; uint8_t *o = px + (y * 64 + x) * 4; o[0] = o[1] = o[2] = v; o[3] = 255; }
          id<MTLTexture> s = tex(64, 64, px), d = tex(64, 64, 0);
          int ok = run(p, s, d, 1); uint8_t *r = readback(d);
          int mid = 0, far_ok = 1;
          for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
              int g = r[(y * 64 + x) * 4 + 1], dist = abs(y - x);
              if (dist <= 1 && g > 16 && g < 240) mid++;
              if (dist >= 6 && g != (y > x ? 255 : 0)) far_ok = 0;
          }
          check("post_fxaa_softens_edge", ok && mid >= 8 && far_ok); free(r); }
        /* post_flat_stays_flat: flat colour, FXAA + upscale 64 -> 96 */
        { uint8_t px[64 * 64 * 4]; for (int i = 0; i < 64 * 64; i++) { px[i * 4] = 120; px[i * 4 + 1] = 80; px[i * 4 + 2] = 40; px[i * 4 + 3] = 255; }
          id<MTLTexture> s = tex(64, 64, px), d = tex(96, 96, 0);
          int ok = run(p, s, d, 1); uint8_t *r = readback(d);
          for (int i = 0; i < 96 * 96 && ok; i++) if (abs(r[i * 4] - 120) > 2 || abs(r[i * 4 + 1] - 80) > 2 || abs(r[i * 4 + 2] - 40) > 2) ok = 0;
          check("post_flat_stays_flat", ok); free(r); }
        /* post_resize_sequence: sizes change between frames (Reset, window moved) */
        { int ok = 1; uint32_t sz[3][2] = {{64, 96}, {80, 120}, {64, 64}};
          for (int i = 0; i < 3; i++) { id<MTLTexture> s = tex(sz[i][0], sz[i][0], 0), d = tex(sz[i][1], sz[i][1], 0); ok &= run(p, s, d, 1); }
          check("post_resize_sequence", ok); }
        /* post_other_format_upscales: a 16-bit back buffer (R5G6B5) is upscaled without FXAA */
        { MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatB5G6R5Unorm width:32 height:32 mipmapped:NO];
          td.usage = MTLTextureUsageShaderRead; td.storageMode = MTLStorageModeShared;
          id<MTLTexture> s = [dev newTextureWithDescriptor:td]; uint16_t px[32 * 32]; for (int i = 0; i < 32 * 32; i++) px[i] = 0x07E0;   /* green */
          [s replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:px bytesPerRow:64];
          id<MTLTexture> d = tex(48, 48, 0); int ok = run(p, s, d, 0); uint8_t *r = readback(d);
          for (int i = 0; i < 48 * 48 && ok; i++) if (r[i * 4 + 1] < 250 || r[i * 4] > 5 || r[i * 4 + 2] > 5) ok = 0;
          check("post_other_format_upscales", ok); free(r); }
        check("post_metalfx_used", d3d_post_metalfx_ok(p) == 1);
        /* post_aa_default_on: FXAA unless the game checked for multisampling and chose none, or PE2_AA=off */
        check("post_aa_default_on",
              d3d_aa_choice(0, 0, 0) == 1 &&            /* a game that never mentions anti-aliasing */
              d3d_aa_choice(0, 1, 1) == 1 &&            /* asked for it (C&C 3: NONMASKABLE) */
              d3d_aa_choice(0, 0, 1) == 0 &&            /* checked for it, chose none: its own option is off */
              d3d_aa_choice("off", 1, 1) == 0 && d3d_aa_choice("fxaa", 0, 1) == 1);
    }
    return fails ? 1 : 0;
}
