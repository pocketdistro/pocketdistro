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

/* A damaged saved shell must be disposable even if loading fails after
 * mappings and descriptors were recreated. Reuse the same process object. */
static void snapshots(const char *root, const char *path)
{
    const char *args[] = {"/bin/sh", "-c", "true", NULL};
    const char *env[] = {"PATH=/usr/bin:/bin", NULL};
    struct aoi_proc *p = calloc(1, sizeof *p);
    struct stat st;
    assert(p && !aoi_proc_exec(p, root, args[0], 3, args, env));
    aoi_proc_linux(p, "/root");
    struct aoi_epoll *ep = calloc(1, sizeof *ep);
    assert(ep);
    ep->refs = 2;
    for (int i = 3; i <= 4; i++) {
        assert(!p->fd[i].used);
        p->fd[i].used = 1;
        p->fd[i].host = open("/dev/null", O_RDWR);
        assert(p->fd[i].host >= 0);
        p->fd[i].kind = AOI_FD_EPOLL;
        p->fd[i].ep = ep;
    }
    assert(!aoi_snap_save(p, path));
    aoi_proc_free(p);
    assert(!stat(path, &st) && st.st_size > (off_t)sizeof *p);
    assert(!aoi_snap_load(p, path, root, NULL));
    assert(p->fd[3].ep && p->fd[3].ep == p->fd[4].ep);
    aoi_proc_free(p);
    off_t cuts[] = {st.st_size - 1, st.st_size - 64, sizeof *p / 2, 48};
    for (unsigned i = 0; i < sizeof cuts / sizeof cuts[0]; i++) {
        assert(!truncate(path, cuts[i]));
        for (int j = 0; j < 4; j++) {
            assert(aoi_snap_load(p, path, root, NULL));
            assert(!p->vm.prot && !p->vm.chunk && !p->fd[3].used && !p->fd[4].used);
            aoi_proc_free(p);
        }
    }
    free(p);
    puts("PASS snapshot restore, shared epoll descriptors and 16 truncated restores");
}

int main(int argc, char **argv)
{
    assert(argc == 3);
    aoi_proc_raise_nofile();
    snapshots(argv[1], argv[2]);
    return 0;
}
