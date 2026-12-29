/* Regression checks for the entry points and memory accesses on real generated pages. */
#include "aot.h"
#include "aot_mem.h"

#include <assert.h>
#include <stdio.h>

extern const struct aoi_aot_lib aot_blocks;
const struct aoi_aot_lib *const aoi_aot_libs[] = { &aot_blocks, NULL };

static void generated(struct aoi_cpu *c, uint64_t boundary)
{
    const uint64_t base = aot_blocks.text_lo;
    const uint64_t tag = 0xab00000000000000ULL;
    aoi_aot_fn first = aot_blocks.pages[0], second = aot_blocks.pages[1];
    c->stop = AOI_RUN;
    c->x[0] = 0x100000003ULL;
    c->x[1] = 0x200000005ULL;
    c->x[30] = 0x1234;
    for (int offset = -32; offset <= 0; offset++) {
        c->x[2] = tag + boundary + offset;
        c->pc = base;
        assert(first(c) == 5 && c->stop == AOI_RUN && c->pc == 0x1234);
        assert(c->x[3] == c->x[0] && c->x[4] == c->x[1] && c->x[6] == 0x300000008ULL);
    }
    c->pc = base + 4;                              /* unlisted indirect entry */
    assert(first(c) == 0 && c->pc == base + 4);
    c->pc = base + 20;
    assert(first(c) == 1 && c->pc == base + 4096);
    assert(second(c) == 1 && c->pc == base + 12); /* backward cross-page target */
    assert(first(c) == 2 && c->pc == base + 24);  /* return after bl */
    c->x[8] = base + 36;
    assert(first(c) == 2 && c->pc == base + 36 && c->x[7] == 1);
    assert(first(c) == 2 && c->x[9] == c->x[6]);  /* after an unsupported word */

    c->x[2] = tag + boundary - 8;
    assert(!aoi_vm_protect(c->mem->vm, boundary, AOI_VM_PAGE, AOI_PROT_R));
    c->pc = base;
    assert(first(c) == 0 && c->stop == AOI_STOP_FAULT);
    assert(c->fault_addr == tag + boundary && c->pc == base);
    c->stop = AOI_RUN;
    assert(aot_rd8(c, boundary - 8) == c->x[0]);   /* first store reached memory */
    aoi_vm_set_missing(c->mem->vm, boundary, AOI_VM_PAGE, 1);
    (void)aot_ldp(c, tag + boundary - 8);
    assert(c->stop == AOI_STOP_FAULT && c->fault_addr == tag + boundary);
    c->stop = AOI_RUN;
    aoi_vm_set_missing(c->mem->vm, boundary, AOI_VM_PAGE, 0);
    assert(!aoi_vm_protect(c->mem->vm, boundary, AOI_VM_PAGE, AOI_PROT_R | AOI_PROT_W));
}

/* Land inside a translated block with no switch entry. The engine must
 * execute the guest instruction at that exact PC, not skip to a label. */
static void fallback(struct aoi_cpu *c)
{
    const uint64_t base = 0x10000;
    uint32_t mov = 0xaa0103e0;                    /* mov x0, x1 */
    assert(aoi_vm_write(c->mem->vm, base + 4, &mov, 4, AOI_PROT_W));
    c->naot = 1;
    c->aot_lib[0] = &aot_blocks;
    c->aot_lo[0] = base;
    c->aot_hi[0] = base + 2 * AOI_VM_PAGE;
    c->aot_biases[0] = base - aot_blocks.text_lo;
    c->pc = base + 4;
    c->steps = 0;
    c->x[0] = 0;
    c->x[1] = 42;
    assert(aoi_cpu_run(c, 1) == AOI_RUN);
    assert(c->steps == 1 && c->pc == base + 8 && c->x[0] == 42);
}

int main(void)
{
    struct aoi_vm vm;
    struct aoi_mem mem = { .vm = &vm };
    struct aoi_cpu c = { .mem = &mem };
    uint64_t p = AOI_VM_PAGE, b = AOI_VM_CHUNK;
    int rw = AOI_PROT_R | AOI_PROT_W;
    assert(!aoi_vm_init(&vm, 2 * b));
    assert(aoi_vm_map(&vm, 0x10000, p, rw | AOI_PROT_X, 1) == 0x10000);
    assert(aoi_vm_map(&vm, b - 2 * p, 3 * p, rw, 1) == b - 2 * p);
    generated(&c, b - p);
    c.x[7] = 0;
    generated(&c, b);
    fallback(&c);
    aoi_vm_free(&vm);
    puts("PASS AOT entries, tagged pairs, page and chunk faults");
    return 0;
}
