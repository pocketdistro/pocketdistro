/* Apple's res_9_getservers on Linux, for tools/chat-pipe.c: no servers found (the root has its own resolv.conf). */
#include <netinet/in.h>
#include <resolv.h>
union res_sockaddr_union { struct sockaddr_in sin; struct sockaddr_in6 sin6; char pad[128]; };
#ifndef res_getservers
#define res_getservers(st, a, n) ((void)(a), 0)
#endif
#define res_ndestroy(st) res_nclose(st)
