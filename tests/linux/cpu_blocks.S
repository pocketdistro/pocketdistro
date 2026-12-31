/* The second page branches into the middle of the first one's straight-line
 * code. x2 points at the pair, x30 is the caller's return address. */
.text
.p2align 12
.global _start
_start:
    stp x0, x1, [x2]
    ldp x3, x4, [x2]
    add x5, x3, x4
target:
    mov x6, x5
    ret
    bl second
    add x7, x7, #1
    br x8
    .word 0
    mov x9, x6
    ret
.p2align 12
second:
    b target
