/* x87 powf (i686/x87_powf.h) against libm, built for x86_64 and run under Rosetta on Apple silicon */
#include <math.h>
#include <stdio.h>
#include "../i686/x87_powf.h"
int main(void) {
    const float c[][2] = {{0.96f, 0.5f}, {1.05f, 0.5f}, {0.75f, 1.0f / 3.0f}, {0.7f, 0.4f}, {0.96f, 1.0f}, {0.5f, 2.0f}, {1.05f, 0.75f}, {0.9f, 0.6666667f}};
    int bad = 0;
    for (unsigned i = 0; i < sizeof c / sizeof *c; i++) {
        float a = sage_x87_powf(c[i][0], c[i][1]), b = powf(c[i][0], c[i][1]);
        if (fabsf(a - b) > 2e-7f * fabsf(b)) { printf("FAIL %g^%g = %.9g, libm %.9g\n", c[i][0], c[i][1], a, b); bad = 1; }
    }
    if (sage_x87_powf(0.0f, 0.5f) != 0.0f) { printf("FAIL 0^y\n"); bad = 1; }
    printf(bad ? "FAIL\n" : "PASS\n");
    return bad;
}
