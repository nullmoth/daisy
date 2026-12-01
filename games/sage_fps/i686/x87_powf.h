/* powf for a positive base, on the x87 unit: 2^(y * log2 x). The game imports only msvcr80's _CIpow (arguments in
   x87 registers), so the patch computes it itself. Upstream uses it for 0.96, 1.05, 0.75 and 1 - CameraAdjustSpeed. */
#pragma once
static inline float sage_x87_powf(float x, float y) {
    if (!(x > 0.0f)) return 0.0f;
    long double r;
    __asm__("fyl2x\n\t"              /* st0 = y * log2(x)          (st1 = y, st0 = x)    */
            "fld %%st(0)\n\t"        /* z z                                              */
            "frndint\n\t"            /* n z                                              */
            "fxch\n\t"               /* z n                                              */
            "fsub %%st(1), %%st\n\t" /* z-n n                                            */
            "f2xm1\n\t"              /* 2^(z-n)-1 n                                      */
            "fld1\n\t"
            "faddp\n\t"              /* 2^(z-n) n                                        */
            "fscale\n\t"             /* 2^z n                                            */
            "fstp %%st(1)"           /* 2^z                                              */
            : "=t"(r) : "0"((long double)x), "u"((long double)y) : "st(1)");
    return (float)r;
}
