/* The machine as a Windows program sees it: a name and a volume serial number that are the same on every run on one
   Mac and differ between Macs, without telling anything about the Mac. Games tell players apart by them on a LAN
   (C&C 3 shows the computer name as the player's LAN name until it is changed): every converted copy reporting the
   same "MAC" made all players look alike. Both come from a hash of the Mac's hardware UUID (gethostuuid), never from
   its own name or its owner's. Shared by the 32-bit runtime and the 64-bit layer. */
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <uuid/uuid.h>
#include <time.h>

static inline uint64_t pe2_machine_hash(void) {
    static uint64_t h; if (h) return h;
    uuid_t u; struct timespec w = {0, 0}; uint64_t x = 0xcbf29ce484222325ull;
    if (gethostuuid(u, &w) == 0) for (int i = 0; i < 16; i++) x = (x ^ u[i]) * 0x100000001b3ull;
    x ^= x >> 29; x *= 0xbf58476d1ce4e5b9ull; x ^= x >> 32;   /* mixed, so nearby UUIDs do not give nearby names */
    h = x ? x : 1; return h;
}
/* "MAC-1A2B3C": a valid NetBIOS name (15 characters at most, letters, digits and '-') */
static inline void pe2_machine_name(char *o, size_t cap) { snprintf(o, cap, "MAC-%06llX", (unsigned long long)(pe2_machine_hash() & 0xffffff)); }
static inline uint32_t pe2_machine_serial(void) { uint32_t s = (uint32_t)(pe2_machine_hash() >> 32); return s ? s : 0x12345678u; }
