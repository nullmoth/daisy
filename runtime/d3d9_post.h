/* Post-processing at present: FXAA on the frame the game drew, then upscaling to the screen's pixel size (MetalFX
   spatial upscaler, or a linear draw where MetalFX is missing). Independent of the D3D9 device, so it is tested on its
   own (tests/post). MRC, no ARC. */
#pragma once
#import <Metal/Metal.h>

typedef struct d3d_post d3d_post;
d3d_post *d3d_post_new(id<MTLDevice> dev);
/* src (w x h, BGRA8Unorm) -> dst (any size, BGRA8Unorm), encoded into cb. aa: 0 none, 1 FXAA. Returns 1 when encoded,
   0 when there is nothing to do (same size, no AA) or it cannot: the caller then copies as before. */
int d3d_post_encode(d3d_post *p, id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst, int aa);
int d3d_post_metalfx_ok(d3d_post *p);
/* Anti-aliasing is on by default for every game. It is off only when the game checked for multisampling
   (CheckDeviceMultiSampleType) and then created its device without it: its own option says off. env is PE2_AA
   ("off" or "fxaa") and wins. ms_type: D3DPRESENT_PARAMETERS.MultiSampleType. */
int d3d_aa_choice(const char *env, uint32_t ms_type, int queried);
