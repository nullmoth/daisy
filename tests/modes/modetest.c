/* The display modes DAISY offers a Direct3D 9 game: full, half and third of the screen's pixels (runtime/modes.h) */
#include <stdio.h>
#include "../../runtime/modes.h"
static int fails;
static void check(uint32_t pw, uint32_t ph, const char *want) {
    uint32_t m[3][2]; uint32_t n = pe2_screen_modes(pw, ph, m); char got[128] = ""; int k = 0;
    for (uint32_t i = 0; i < n; i++) k += snprintf(got + k, sizeof got - k, "%s%ux%u", i ? " " : "", m[i][0], m[i][1]);
    int ok = !strcmp(got, want); printf("%s %ux%u -> %s%s%s\n", ok ? "PASS" : "FAIL", pw, ph, got, ok ? "" : "   want ", ok ? "" : want); fails += !ok;
}
int main(void) {
    check(3456, 2234, "1152x744 1728x1117 3456x2234");   /* MacBook Pro 16 */
    check(2880, 1800, "960x600 1440x900 2880x1800");     /* MacBook Air, default "looks like" */
    check(5120, 2880, "1706x960 2560x1440 5120x2880");   /* 5K display */
    check(1920, 1080, "960x540 1920x1080");              /* third is below 640x480: left out */
    check(1280, 800, "1280x800");
    return fails != 0;
}
