/* UDP sockets bound to one of the Mac's own addresses receive broadcasts, as on Windows. A Windows program that binds
   its LAN socket to the machine's address (C&C 3: 192.168.x.y:8086) still gets the broadcasts other players send to
   255.255.255.255 or the subnet's broadcast address; on macOS a socket bound to a unicast address never sees them, so
   every Mac announced its game and none saw the others. Such a bind is made to INADDR_ANY on the same port instead, and
   getsockname still reports the address the program asked for. Shared by the 32-bit runtime and the 64-bit layer. */
#pragma once
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <ifaddrs.h>
#include <net/if.h>

#define PE2_UDPB_MAX 4096
static uint32_t pe2_udpb_ip[PE2_UDPB_MAX];   /* by descriptor: the address asked for (network order), 0 = none */

static int pe2_is_own_addr(uint32_t ip) {
    struct ifaddrs *ifs, *i; int r = 0; if (getifaddrs(&ifs)) return 0;
    for (i = ifs; i && !r; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && !(i->ifa_flags & IFF_LOOPBACK) && ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr == ip) r = 1;
    freeifaddrs(ifs); return r;
}
/* before bind: a UDP socket bound to one of this Mac's own addresses is bound to any address instead */
static void pe2_udp_bind_fix(int fd, struct sockaddr_storage *m) {
    if (fd < 0 || fd >= PE2_UDPB_MAX) return;
    pe2_udpb_ip[fd] = 0;
    if (((struct sockaddr *)m)->sa_family != AF_INET) return;
    struct sockaddr_in *si = (struct sockaddr_in *)m; uint32_t ip = si->sin_addr.s_addr;
    if (ip == htonl(INADDR_ANY) || (ntohl(ip) >> 24) == 127) return;
    int ty = 0; socklen_t tl = sizeof ty; if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &ty, &tl) || ty != SOCK_DGRAM) return;
    if (!pe2_is_own_addr(ip)) return;
    pe2_udpb_ip[fd] = ip; si->sin_addr.s_addr = htonl(INADDR_ANY);
}
/* after getsockname: the address the program bound to, where it was widened */
static void pe2_udp_name_fix(int fd, struct sockaddr_storage *m) {
    if (fd < 0 || fd >= PE2_UDPB_MAX || !pe2_udpb_ip[fd] || ((struct sockaddr *)m)->sa_family != AF_INET) return;
    struct sockaddr_in *si = (struct sockaddr_in *)m; if (si->sin_addr.s_addr == htonl(INADDR_ANY)) si->sin_addr.s_addr = pe2_udpb_ip[fd];
}
static void pe2_udp_closed(int fd) { if (fd >= 0 && fd < PE2_UDPB_MAX) pe2_udpb_ip[fd] = 0; }
