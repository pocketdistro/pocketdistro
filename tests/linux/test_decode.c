/* Cold and cached interpreter paths, including width and fault handling. */
#include "cpu_impl.h"
#include <assert.h>
#include <stdio.h>

static void step(struct aoi_cpu *c, uint32_t insn)
{
    c->pc = 0x10000;
    c->steps = 0;
    assert(aoi_vm_write(c->mem->vm, c->pc, &insn, 4, AOI_PROT_W));
    aoi_cpu_run(c, 1);
    assert(c->steps == 1);
}

static void decoded(struct aoi_cpu *c, uint64_t data)
{
    c->x[1] = 0x7e21234587abcdefULL;
    c->x[2] = 0xdcba021485553333ULL;
    for (int sf = 0; sf <= 1; sf++) {
        unsigned width = sf ? 64 : 32;
        uint64_t mask = sf ? UINT64_MAX : UINT32_MAX;
        uint32_t top = (uint32_t)sf << 31;
        step(c, top | 0x2a0103e0u);                 /* mov r0, r1 */
        assert(c->x[0] == (c->x[1] & mask));
        step(c, top | 0x2a1f03e0u);
        assert(c->x[0] == 0);
        for (unsigned shift = 0; shift < width; shift++) {
            for (unsigned right = 0; right <= 1; right++) {
                uint64_t b = c->x[2] & mask;
                uint64_t result = c->x[1] ^ (right ? b >> shift : b << shift);
                step(c, top | 0x4a020020u | (right << 22) | (shift << 10));
                assert(c->stop == AOI_RUN && c->x[0] == (result & mask));
            }
        }
    }
    for (int z = 0; z < 2; z++) for (int ne = 0; ne < 2; ne++) {
        c->z = z;
        step(c, 0x54000040u | (unsigned)ne);        /* b.eq/ne .+8 */
        assert(c->pc == (z != ne ? 0x10008 : 0x10004));
    }
    c->sp = data;
    wr(c, data + 8, c->x[1], 8);
    step(c, 0xf94007e0u);                         /* ldr x0, [sp, #8] */
    assert(c->stop == AOI_RUN && c->x[0] == c->x[1]);
    c->sp = 0;
    step(c, 0xf94007e0u);
    assert(c->stop == AOI_STOP_FAULT && c->fault_addr == 8 && c->x[0] == c->x[1]);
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
    for (int i = 0; i < 2; i++) decoded(&c, b - 2 * p);
    aoi_vm_free(&vm);
    puts("PASS decoded MOV, EOR, LDR and EQ/NE branches");
    return 0;
}
