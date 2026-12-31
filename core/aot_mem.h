/* Access widths are constants in generated code. Give each width one small
 * helper shared by all the translated instructions in the compilation unit.
 * A miss uses the interpreter's full memory semantics, including lazy backing,
 * missing pages, cross-chunk accesses and faults at tagged addresses. */
#ifndef AOI_AOT_MEM_H
#define AOI_AOT_MEM_H

#include "cpu_impl.h"

#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__ && !defined(AOI_DEBUG)
static inline uint8_t *aot_resident(struct aoi_cpu *c, uint64_t addr, int len, int need)
{
    struct aoi_vm *vm = c->mem->vm;
    uint64_t a = AOI_TBI(addr);
    if (vm && a < vm->size && (a & (AOI_VM_PAGE - 1)) <= AOI_VM_PAGE - len &&
        (vm->prot[a / AOI_VM_PAGE] & (need | AOI_PROT_MISSING)) == need) {
        uint8_t *h = vm->chunk[a >> AOI_VM_CHUNK_SHIFT];
        if (h) return h + (a & (AOI_VM_CHUNK - 1));
    }
    return NULL;
}
#else
#define aot_resident(c, a, len, need) NULL
#endif

/* Trace mode never enters a translated page (core/cpu.c). */
#define AOT_ACCESS(bytes, type) \
    static __attribute__((noinline, unused)) uint64_t \
    aot_rd##bytes(struct aoi_cpu *c, uint64_t a) { \
        uint8_t *p = aot_resident(c, a, bytes, AOI_PROT_R); \
        return p ? *(const type *)p : rd(c, a, bytes); \
    } \
    static __attribute__((noinline, unused)) void \
    aot_wr##bytes(struct aoi_cpu *c, uint64_t a, uint64_t v) { \
        uint8_t *p = aot_resident(c, a, bytes, AOI_PROT_W); \
        if (p) *(type *)p = (type)v; else wr(c, a, v, bytes); \
    }

AOT_ACCESS(1, uint8_t)
AOT_ACCESS(2, aoi_u16u)
AOT_ACCESS(4, aoi_u32u)
AOT_ACCESS(8, aoi_u64u)
#undef AOT_ACCESS

/* A pair needs one permission check only when both words are resident
 * on the same page. On a miss keep the original access order and report
 * the precise faulting address, including a fault on the second word. */
struct aot_pair { uint64_t lo, hi; };

static __attribute__((noinline, unused)) struct aot_pair aot_ldp(struct aoi_cpu *c, uint64_t a)
{
    uint8_t *p = aot_resident(c, a, 16, AOI_PROT_R);
    if (p) return (struct aot_pair){ *(const aoi_u64u *)p, *(const aoi_u64u *)(p + 8) };
    uint64_t lo = aot_rd8(c, a);
    return (struct aot_pair){ lo, c->stop == AOI_RUN ? aot_rd8(c, a + 8) : 0 };
}

static __attribute__((noinline, unused)) void aot_stp(struct aoi_cpu *c, uint64_t a, uint64_t lo, uint64_t hi)
{
    uint8_t *p = aot_resident(c, a, 16, AOI_PROT_W);
    if (p) {
        *(aoi_u64u *)p = lo;
        *(aoi_u64u *)(p + 8) = hi;
    } else {
        aot_wr8(c, a, lo);
        if (c->stop == AOI_RUN) aot_wr8(c, a + 8, hi);
    }
}
#endif
