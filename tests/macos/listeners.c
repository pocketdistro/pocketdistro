#include "core/proc.h"
#include "core/tty.h"
#include "lxios/LxTerm/engine.h"

#include <arpa/inet.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

static int matches(int port)
{
    int ports[64], count = 0;
    char names[64 * 40];
    int n = lx_engine_listening(ports, names, 64);
    for (int i = 0; i < n; i++) count += ports[i] == port;
    return count;
}

static void listeners(void)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = { .sin_len = sizeof addr, .sin_family = AF_INET,
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof addr;
    assert(fd >= 0 && !bind(fd, (struct sockaddr *)&addr, size));
    assert(!getsockname(fd, (struct sockaddr *)&addr, &size));
    int port = ntohs(addr.sin_port);
    assert(port && !matches(port));
    assert(!listen(fd, 1));
    int high = fcntl(fd, F_DUPFD_CLOEXEC, 8192);
    assert(high >= 8192 && matches(port) == 1);
    close(fd);
    assert(matches(port) == 1);
    int file = open("/dev/null", O_RDONLY);
    assert(file >= 0 && dup2(file, high) == high && !matches(port));
    close(file); close(high);
    puts("PASS listen, duplicates, high descriptor and reuse");
}

int main(void)
{
    aoi_proc_raise_nofile();
    listeners();
    return 0;
}
