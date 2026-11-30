/* DxDiag: games read the DirectX version from DxDiag_SystemInfo. Report DirectX 9.0c. */
#include "pe2.h"
#include <stdio.h>
#include <stdlib.h>

static const char *PROV_M[] = {"QueryInterface", "AddRef", "Release", "Initialize", "GetRootContainer"};
static const char *CONT_M[] = {"QueryInterface", "AddRef", "Release", "GetNumberOfChildContainers", "EnumChildContainerNames",
                               "GetChildContainer", "GetNumberOfProps", "EnumPropNames", "GetProp"};
static uint32_t g_prov_vt, g_cont_vt;
typedef struct { uint32_t vtbl, ref, level; } cont;
uint32_t dxdiag_create(void) {
    if (!g_prov_vt) { g_prov_vt = com_vtable("IDxDiagProvider", PROV_M, 5); g_cont_vt = com_vtable("IDxDiagContainer", CONT_M, 9); }
    return A32(com_new(g_prov_vt, 12));
}
COM(IDxDiagProvider, QueryInterface, 3) { *(uint32_t *)P(a[2]) = a[0]; return 0; }
COM(IDxDiagProvider, AddRef, 1) { return ++((uint32_t *)P(a[0]))[1]; }
COM(IDxDiagProvider, Release, 1) { return --((uint32_t *)P(a[0]))[1]; }
COM(IDxDiagProvider, Initialize, 2) { return 0; }
COM(IDxDiagProvider, GetRootContainer, 2) { cont *c = com_new(g_cont_vt, sizeof(cont)); c->level = 0; *(uint32_t *)P(a[1]) = A32(c); return 0; }
COM(IDxDiagContainer, QueryInterface, 3) { *(uint32_t *)P(a[2]) = a[0]; return 0; }
COM(IDxDiagContainer, AddRef, 1) { return ++((uint32_t *)P(a[0]))[1]; }
COM(IDxDiagContainer, Release, 1) { return --((uint32_t *)P(a[0]))[1]; }
COM(IDxDiagContainer, GetNumberOfChildContainers, 2) { *(uint32_t *)P(a[1]) = 0; return 0; }
COM(IDxDiagContainer, EnumChildContainerNames, 4) { return 0x80070057; }
COM(IDxDiagContainer, GetChildContainer, 3) {
    char *n = w2u(P(a[1]));
    if (getenv("PE2_TRACE")) fprintf(stderr, "pe2: DxDiag container %s\n", n);
    free(n);
    cont *c = com_new(g_cont_vt, sizeof(cont)); c->level = 1; *(uint32_t *)P(a[2]) = A32(c); return 0;
}
COM(IDxDiagContainer, GetNumberOfProps, 2) { *(uint32_t *)P(a[1]) = 0; return 0; }
COM(IDxDiagContainer, EnumPropNames, 4) { return 0x80070057; }
static uint32_t bstr(const char *s) {
    uint32_t n = strlen(s); uint8_t *b = lo_alloc(4 + 2 * n + 2, 1);
    *(uint32_t *)b = 2 * n; u2w(s, (uint16_t *)(b + 4), n + 1); return A32(b + 4);
}
COM(IDxDiagContainer, GetProp, 3) {
    char *n = w2u(P(a[1])); uint8_t *v = P(a[2]); memset(v, 0, 16);
    uint32_t r = 0;
    if (!strcmp(n, "dwDirectXVersionMajor")) { *(uint16_t *)v = 19; *(uint32_t *)(v + 8) = 9; }
    else if (!strcmp(n, "dwDirectXVersionMinor")) { *(uint16_t *)v = 19; *(uint32_t *)(v + 8) = 0; }
    else if (!strcmp(n, "szDirectXVersionLetter")) { *(uint16_t *)v = 8; *(uint32_t *)(v + 8) = bstr("c"); }
    else if (!strcmp(n, "szDirectXVersionEnglish")) { *(uint16_t *)v = 8; *(uint32_t *)(v + 8) = bstr("4.09.0000.0904"); }
    else if (!strcmp(n, "bIsD3DDebugRuntime")) { *(uint16_t *)v = 11; }
    else if (!strcmp(n, "szDisplayMemoryEnglish")) { *(uint16_t *)v = 8; *(uint32_t *)(v + 8) = bstr("768.0 MB"); }
    else if (!strcmp(n, "szDescription")) { *(uint16_t *)v = 8; *(uint32_t *)(v + 8) = bstr("NVIDIA GeForce 8800 GTX"); }
    else r = 0x80070057;
    if (getenv("PE2_TRACE")) fprintf(stderr, "pe2: DxDiag prop %s -> %s\n", n, r ? "missing" : "ok");
    free(n); return r;
}
