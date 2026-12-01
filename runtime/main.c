/* Program entry: map the game, set up its Windows view (command line, its folder as cwd), run its entry point.
   (A plug-in build has its own entry: plughost.c.) */
#ifndef PE2_PLUGIN
#include "pe2.h"
#include <stdio.h>
#include <stdlib.h>
extern const char *pe2_program_exe;            /* generated */
void pe2_set_cmdline(const char *exe_win, int argc, char **argv);
void pe2_set_cwd_win(const char *w);
static void start(int argc, char **argv) {
    /* opened without arguments (from the Finder): the ones the game's own launcher passes, if the build named any */
    /* %GAMEDIR% in one of them is the game folder as the program sees it (C:\data): a launcher passes full paths */
    int n = 0; while (pe2_program_args[n]) n++;
    char *def[64]; if (n > 64) n = 64;
    for (int i = 0; i < n; i++) {
        const char *s = pe2_program_args[i], *g = strstr(s, "%GAMEDIR%");
        if (!g) { def[i] = (char *)s; continue; }
        size_t k = strlen(s) + strlen(pe2_gamedir_win); def[i] = malloc(k);
        snprintf(def[i], k, "%.*s%s%s", (int)(g - s), s, pe2_gamedir_win, g + 9);
    }
    if (argc <= 1 && n) pe2_set_cmdline(pe2_program_path_win(), n, def);
    else pe2_set_cmdline(pe2_program_path_win(), argc - 1, argv + 1);
    pe2_set_cwd_win(pe2_gamedir_win);
    pe2_run(pe2_program_exe);
}
#ifdef PE2_GUI32
/* A program with a window interface runs on a thread of its own; the Mac main thread serves its windows (Cocoa
   works on the main thread only). The main thread waits until the loader has claimed the low address ranges, so
   nothing the system maps meanwhile lands where a module goes. */
#include <pthread.h>
#include <dispatch/dispatch.h>
void w64_main_loop(void);
static int g_argc; static char **g_argv; static dispatch_semaphore_t g_ready;
void pe2_prof_main(void);
static void *program(void *x) {
    (void)x; pe2_prof_main(); pe2_init(g_argc, g_argv); dispatch_semaphore_signal(g_ready);
    start(g_argc, g_argv); fflush(0); exit(0);
}
int main(int argc, char **argv) {
    g_argc = argc; g_argv = argv; g_ready = dispatch_semaphore_create(0);
    pthread_t t; pthread_attr_t at; pthread_attr_init(&at); pthread_attr_setstacksize(&at, 64 << 20);
    if (pthread_create(&t, &at, program, 0)) { fprintf(stderr, "pe2: cannot start the program thread\n"); return 1; }
    dispatch_semaphore_wait(g_ready, DISPATCH_TIME_FOREVER);
    w64_main_loop();
    return 0;
}
#else
int main(int argc, char **argv) {
    pe2_init(argc, argv);
    start(argc, argv);
    return 0;
}
#endif
#endif
