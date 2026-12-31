/* Host test for the sparse page-table index. No guest image is needed. */
#include "vm.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void clone_and_compare(struct aoi_vm *to, const struct aoi_vm *from)
{
    assert(!aoi_vm_clone(to, from));
    assert(to->size == from->size && to->hint == from->hint);
    assert(!memcmp(to->prot, from->prot, from->size / AOI_VM_PAGE));
    /* The sparse encoder must produce exactly the same maximal runs as
     * a full scan, even after unmapping a previously populated run. */
    for (uint64_t i = 0, n = from->size / AOI_VM_PAGE; i < n; ) {
        uint8_t v;
        uint32_t count = aoi_vm_page_run(to, i, &v);
        uint64_t end = i + 1;
        while (end < n && from->prot[end] == from->prot[i]) end++;
        assert(v == from->prot[i] && count == end - i);
        i = end;
    }
}

int main(void)
{
    struct aoi_vm a, b, c;
    const uint64_t page = AOI_VM_PAGE, boundary = 4096 * page, size = 64 * boundary + AOI_VM_CHUNK;
    const int rw = AOI_PROT_R | AOI_PROT_W;
    char buf[4];
    assert(!aoi_vm_init(&a, size));
    /* Cross both an index boundary and a chunk boundary. Leave a reservation,
     * an untouched mapping, a stale empty run and a partial final run. */
    assert(aoi_vm_map(&a, boundary - page, 2 * page, rw, 1) == boundary - page);
    assert(aoi_vm_write(&a, boundary - 2, "abcd", 4, AOI_PROT_W));
    assert(aoi_vm_map(&a, 3 * boundary, page, 0, 1) == 3 * boundary);
    assert(aoi_vm_map(&a, 4 * boundary, page, rw, 1) == 4 * boundary);
    assert(aoi_vm_map(&a, 5 * boundary, page, rw, 1) == 5 * boundary);
    assert(!aoi_vm_unmap(&a, 5 * boundary, page));
    assert(aoi_vm_map(&a, size - page, page, rw, 1) == size - page);
    assert(!aoi_vm_protect(&a, size - page, page, AOI_PROT_R));
    /* Snapshot restore can recreate mapped entries without an mmap call. */
    aoi_vm_set_pages(&a, 30 * boundary / page - 1, 2, 0x80 | AOI_PROT_R);
    clone_and_compare(&b, &a);
    assert(!aoi_vm_write(&b, size - page, "x", 1, AOI_PROT_W));
    assert(!aoi_vm_read(&b, 3 * boundary, buf, 1, AOI_PROT_R));
    assert(!aoi_vm_protect(&b, 3 * boundary, page, rw));
    assert(aoi_vm_write(&b, 3 * boundary, "t", 1, AOI_PROT_W));
    assert(aoi_vm_read(&b, 4 * boundary, buf, 4, AOI_PROT_R) && !memcmp(buf, "\0\0\0\0", 4));
    assert(aoi_vm_map(&b, 5 * boundary, page, rw, 1) == 5 * boundary);
    assert(aoi_vm_write(&b, boundary - 2, "fork", 4, AOI_PROT_W));
    clone_and_compare(&c, &b);
    assert(aoi_vm_read(&c, boundary - 2, buf, 4, AOI_PROT_R) && !memcmp(buf, "fork", 4));
    assert(aoi_vm_read(&a, boundary - 2, buf, 4, AOI_PROT_R) && !memcmp(buf, "abcd", 4));
    assert(!aoi_vm_unmap(&c, boundary, page));
    assert(!aoi_vm_read(&c, boundary - 2, buf, 4, AOI_PROT_R));
    assert(aoi_vm_read(&b, boundary - 2, buf, 4, AOI_PROT_R) && !memcmp(buf, "fork", 4));
    aoi_vm_free(&c);
    aoi_vm_free(&b);
    aoi_vm_free(&a);
    /* Reusing a previously populated table must never resurrect a mapping. */
    for (int i = 0; i < 16; i++) {
        assert(!aoi_vm_init(&a, size));
        assert(!aoi_vm_read(&a, boundary - 2, buf, 1, AOI_PROT_R));
        assert(!aoi_vm_read(&a, size - page, buf, 1, AOI_PROT_R));
        assert(aoi_vm_map(&a, boundary - page, 2 * page, rw, 1) == boundary - page);
        assert(aoi_vm_map(&a, size - page, page, rw, 1) == size - page);
        aoi_vm_free(&a);
    }
    assert(aoi_vm_init(&a, 0));
    aoi_vm_free(&a);
    puts("PASS sparse fork, nested fork, reservations and cross-chunk copies");
    return 0;
}
