/* The display modes DAISY offers a Direct3D 9 game: the screen's real pixel size, half of it and a third of it (each
   at least 640x480), smallest first. Every size a game can pick from its own menu is then one it draws properly: C&C 3
   draws no units at a size missing from the list (they look transparent), and black at one far off it. A frame below
   the screen's size is upscaled with MetalFX (d3d9_post.m). PE2_ALL_MODES=1 offers the long list instead (d3d9_api.m). */
#pragma once
#include <stdint.h>
static inline uint32_t pe2_screen_modes(uint32_t pw, uint32_t ph, uint32_t out[3][2]) {
    uint32_t n = 0;
    for (uint32_t d = 3; d >= 1; d--) {
        uint32_t w = pw / d, h = ph / d;
        if (w < 640 || h < 480) continue;
        out[n][0] = w; out[n][1] = h; n++;
    }
    return n;
}
