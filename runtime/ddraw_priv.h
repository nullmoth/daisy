/* Shared internal definitions between runtime/ddraw.m and runtime/d3d6.m. */
#pragma once
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#include "pe2.h"
#include <pthread.h>
#include <stdint.h>

typedef struct ddobj { int ref; uint32_t ifc[5]; } ddobj;
typedef struct ddpal { ddobj o; uint32_t bgra[256]; uint8_t raw[256 * 4]; uint32_t caps; } ddpal;
typedef struct ddclip { ddobj o; uint32_t hwnd; } ddclip;
struct dddev;
typedef struct ddsurf {
    ddobj o; struct dddev *dd;
    int w, h, bpp, pitch; uint32_t caps; uint8_t *px;
    uint32_t rmask, gmask, bmask, amask;
    int has_srckey, has_dstkey; uint32_t srckey_lo, srckey_hi, dstkey_lo, dstkey_hi;
    ddpal *pal; ddclip *clip;
    struct ddsurf *back;
    struct ddsurf *zbuf;
    int primary, chain_n; struct ddsurf **chain;
    uint32_t dc, dcbmp; uint8_t *dcbits;
    uint32_t uniq;
    /* Direct3D 6 texture backing (runtime/d3d6.m) */
    void *d3d6_mtl_tex;
    uint32_t d3d6_tex_uniq;
    uint32_t d3d6_tex_ifc;
} ddsurf;

typedef struct dddev {
    ddobj o; uint32_t hwnd, coop; int mw, mh, mbpp, mode_set;
    ddsurf *primary;
    CALayer *ly; NSView *view; IOSurfaceRef ring[3]; int rw, rh, rcur; uint64_t last_show; int dirty;
    dispatch_source_t timer; pthread_mutex_t mu;
    /* Direct3D 6 bridge (runtime/d3d6.m) */
    void *d3d6_dev;
    uint32_t d3d6_d3d_ifc;
} dddev;

/* Helpers exposed by runtime/ddraw.m */
void     dd_attach_layer(dddev *d);
uint32_t dd_surface_to_bgra(const ddsurf *s, int x, int y, int with_alpha);
void     dd_copy_surface_px(ddsurf *dst, ddsurf *src);
uint32_t dd_surf_query_ifc(ddsurf *s, uint32_t d1, int cur_slot);

/* Hooks implemented by runtime/d3d6.m */
uint32_t d3d6_query_d3d(dddev *d);
uint32_t d3d6_query_texture(ddsurf *s);
void     d3d6_on_colorfill(ddsurf *s, uint32_t bgra);
int      d3d6_present(dddev *d);
void     d3d6_free_surface(ddsurf *s);
