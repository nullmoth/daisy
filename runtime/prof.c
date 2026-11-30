/* PE2_PROF=1: a sampling CPU profiler for the converted program. macOS's own samplers cannot read code running under
   Rosetta (they show "???"), so the program samples itself: a profiling timer interrupts whichever thread is using
   the CPU 1000 times a second and the handler counts the instruction address it interrupted. Every PE2_PROF_SECS
   (default 5) seconds the busiest addresses are written to stderr as "prof:" lines, with a name where the dynamic
   linker knows one (the runtime's own functions, system libraries). Rewritten program code has no exported names:
   its addresses resolve offline with atos against the app's binary (it loads at a fixed address), e.g.
       atos -o KW.app/Contents/MacOS/KW -arch x86_64 0xa1234567
   The handler only increments counters in a fixed table: no allocation, no locks. */
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <dlfcn.h>
#include <sys/time.h>
#include <sys/ucontext.h>

#define PROF_N (1u << 16)                        /* distinct addresses kept per interval (power of two) */
static _Atomic uint64_t g_addr[PROF_N];          /* address + 1; 0 = free slot */
static _Atomic uint32_t g_count[PROF_N];
static _Atomic uint32_t g_total, g_lost;
/* the game's main thread (pe2_prof_main, from the program thread) gets a table of its own: what makes a frame late */
static pthread_t g_main; static _Atomic uint64_t m_addr[PROF_N]; static _Atomic uint32_t m_count[PROF_N]; static _Atomic uint32_t m_total;
void pe2_prof_main(void) { g_main = pthread_self(); }
/* yields (Sleep(0), SwitchToThread) by the program address that asked, and whether the main thread asked */
#define SPIN_N 64
static _Atomic uint32_t s_ret[SPIN_N], s_cnt[SPIN_N], s_main[SPIN_N];
int pe2_prof_on;
void pe2_prof_spin(uint32_t ret) {
    uint32_t h = (ret * 2654435761u) % SPIN_N; int main = pthread_equal(pthread_self(), g_main);
    for (int i = 0; i < SPIN_N; i++, h = (h + 1) % SPIN_N) {
        uint32_t cur = atomic_load(&s_ret[h]);
        if (cur == ret || (!cur && (atomic_compare_exchange_strong(&s_ret[h], &cur, ret) || cur == ret))) { atomic_fetch_add(&s_cnt[h], 1); if (main) atomic_fetch_add(&s_main[h], 1); return; }
    }
}
static void count_in(_Atomic uint64_t *addr, _Atomic uint32_t *count, uint64_t pc) {
    uint64_t key = pc + 1; uint32_t h = (uint32_t)((pc >> 2) * 2654435761u) & (PROF_N - 1);
    for (int probe = 0; probe < 32; probe++, h = (h + 1) & (PROF_N - 1)) {
        uint64_t cur = atomic_load_explicit(&addr[h], memory_order_relaxed);
        if (cur == key) { atomic_fetch_add_explicit(&count[h], 1, memory_order_relaxed); return; }
        if (!cur) {
            uint64_t z = 0;
            if (atomic_compare_exchange_strong(&addr[h], &z, key) || z == key) { atomic_fetch_add_explicit(&count[h], 1, memory_order_relaxed); return; }
        }
    }
}

static void on_prof(int sig, siginfo_t *si, void *ctx) {
    (void)sig; (void)si;
    ucontext_t *uc = ctx; if (!uc || !uc->uc_mcontext) return;
#if defined(__x86_64__)
    uint64_t pc = uc->uc_mcontext->__ss.__rip;
#elif defined(__arm64__)
    uint64_t pc = __darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
#endif
    atomic_fetch_add_explicit(&g_total, 1, memory_order_relaxed);
    count_in(g_addr, g_count, pc);
    if (g_main && pthread_equal(pthread_self(), g_main)) { atomic_fetch_add_explicit(&m_total, 1, memory_order_relaxed); count_in(m_addr, m_count, pc); }
}

typedef struct { uint64_t pc; uint32_t n; } hit;
static int by_count(const void *a, const void *b) { const hit *x = a, *y = b; return x->n < y->n ? 1 : x->n > y->n ? -1 : 0; }

static void report(const char *tag, _Atomic uint64_t *addr, _Atomic uint32_t *count, uint32_t total, int secs, int top) {
    static hit h[PROF_N]; uint32_t n = 0;
    for (uint32_t i = 0; i < PROF_N; i++) {
        uint64_t a = atomic_exchange(&addr[i], 0); uint32_t c = atomic_exchange(&count[i], 0);
        if (a && c) { h[n].pc = a - 1; h[n].n = c; n++; }
    }
    if (!total) return;
    qsort(h, n, sizeof *h, by_count);
    fprintf(stderr, "%s: %u samples in %d s (%.0f%% of a core), %u distinct\n", tag, total, secs, total / (10.0 * secs), n);
    for (uint32_t i = 0; i < n && i < (uint32_t)top; i++) {
        Dl_info di; const char *nm = 0, *lib = 0; uint64_t off = 0;
        if (dladdr((void *)(uintptr_t)h[i].pc, &di)) { if (di.dli_sname) { nm = di.dli_sname; off = h[i].pc - (uint64_t)(uintptr_t)di.dli_saddr; } if (di.dli_fname) lib = strrchr(di.dli_fname, '/'); }
        fprintf(stderr, "%s: %5.1f%% %#llx %s+%#llx %s\n", tag, 100.0 * h[i].n / total, (unsigned long long)h[i].pc, nm ? nm : "?", (unsigned long long)off, lib ? lib + 1 : "");
    }
}
static void *dumper(void *arg) {
    int secs = (int)(intptr_t)arg; static hit h[PROF_N];
    for (;;) {
        sleep(secs);
        report("prof main", m_addr, m_count, atomic_exchange(&m_total, 0), secs, 25);
        { uint32_t tot = 0, best[6] = {0}, bi[6] = {0};
          for (int i = 0; i < SPIN_N; i++) { uint32_t c = atomic_load(&s_cnt[i]); tot += c;
              for (int j = 0; j < 6; j++) if (c > best[j]) { for (int k = 5; k > j; k--) { best[k] = best[k - 1]; bi[k] = bi[k - 1]; } best[j] = c; bi[j] = i; break; } }
          if (tot) { fprintf(stderr, "prof yields: %u Sleep(0)/SwitchToThread in %d s; by caller:", tot, secs);
              for (int j = 0; j < 6 && best[j]; j++) fprintf(stderr, " %#x x%u (main %u)", atomic_load(&s_ret[bi[j]]), best[j], atomic_load(&s_main[bi[j]]));
              fprintf(stderr, "\n"); }
          for (int i = 0; i < SPIN_N; i++) { atomic_store(&s_cnt[i], 0); atomic_store(&s_main[i], 0); atomic_store(&s_ret[i], 0); } }
        uint32_t total = atomic_exchange(&g_total, 0), lost = atomic_exchange(&g_lost, 0), n = 0;
        for (uint32_t i = 0; i < PROF_N; i++) {
            uint64_t a = atomic_exchange(&g_addr[i], 0); uint32_t c = atomic_exchange(&g_count[i], 0);
            if (a && c) { h[n].pc = a - 1; h[n].n = c; n++; }
        }
        if (!total) continue;
        qsort(h, n, sizeof *h, by_count);
        /* a rough split: the program's own image (rewritten code and runtime, below 4 GB here) against the system */
        uint64_t low = 0; for (uint32_t i = 0; i < n; i++) if (h[i].pc < 0x100000000ull) low += h[i].n;
        fprintf(stderr, "prof: %u samples in %d s (%.0f%% of a core), %u distinct, %u not counted; in the app image %.0f%%\n",
                total, secs, total / (10.0 * secs), n, lost, 100.0 * low / total);
        for (uint32_t i = 0; i < n && i < 40; i++) {
            Dl_info di; const char *nm = 0; uint64_t off = 0;
            if (dladdr((void *)(uintptr_t)h[i].pc, &di) && di.dli_sname) { nm = di.dli_sname; off = h[i].pc - (uint64_t)(uintptr_t)di.dli_saddr; }
            const char *lib = dladdr((void *)(uintptr_t)h[i].pc, &di) && di.dli_fname ? strrchr(di.dli_fname, '/') : 0;
            fprintf(stderr, "prof: %5.1f%% %#llx %s+%#llx %s\n", 100.0 * h[i].n / total, (unsigned long long)h[i].pc,
                    nm ? nm : "?", (unsigned long long)off, lib ? lib + 1 : "");
        }
    }
    return 0;
}

__attribute__((constructor)) static void prof_start(void) {
    const char *e = getenv("PE2_PROF"); if (!e || !*e || *e == '0') return;
    pe2_prof_on = 1;
    int secs = getenv("PE2_PROF_SECS") ? atoi(getenv("PE2_PROF_SECS")) : 5; if (secs < 1) secs = 5;
    struct sigaction sa; memset(&sa, 0, sizeof sa); sa.sa_sigaction = on_prof; sa.sa_flags = SA_SIGINFO | SA_RESTART; sigemptyset(&sa.sa_mask);
    sigaction(SIGPROF, &sa, 0);
    pthread_t t; pthread_create(&t, 0, dumper, (void *)(intptr_t)secs); pthread_detach(t);
    struct itimerval it = {{0, 1000}, {0, 1000}}; setitimer(ITIMER_PROF, &it, 0);
    fprintf(stderr, "prof: sampling every 1 ms of CPU, report every %d s\n", secs);
}
