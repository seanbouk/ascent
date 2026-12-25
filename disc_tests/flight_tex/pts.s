| Texture spike: exact texture coordinates at the strip edges along one sample row.
|
| void row_points(s32 *in, s16 *su, s16 *sv, int n)
|   in[0..2] = nu, nv, den at the first point; in[3..5] = their steps to the next point;
|   in[6] = shift k carried between calls (den changes slowly, so k rarely moves).
|   For each of n points: u = nu * 32768 / den, v = nv * 32768 / den (1/8 texel), clamped to
|   +-32000 when |num| >= |den| (outside the texture, so it reads transparent).
|   One reciprocal per point instead of two divides: den normalised to [16384, 32767] by
|   shifting right k, r = (2^30 - 1) / den', u = (|nu| >> k) * r >> 15.
|   |den| < 16384 (grazing, rare): plain divides.

        .macro  COORD src, dst, slow
        move.l  \src,%d0
        tst.w   %d5
        beq   .LA\@
        neg.l   %d0                             | fold den's sign into the numerator
.LA\@:    tst.l   %d0
        bmi   .LB\@
        cmp.l   %d4,%d0
        bcc   .LC\@
        .if \slow
        asl.l   #8,%d0
        asl.l   #7,%d0
        divs    %d4,%d0
        .else
        asr.l   %d7,%d0
        mulu    %d6,%d0
        lsr.l   #8,%d0
        lsr.l   #7,%d0
        .endif
        bra   .LE\@
.LB\@:    neg.l   %d0
        cmp.l   %d4,%d0
        bcc   .LD\@
        .if \slow
        asl.l   #8,%d0
        asl.l   #7,%d0
        divs    %d4,%d0
        .else
        asr.l   %d7,%d0
        mulu    %d6,%d0
        lsr.l   #8,%d0
        lsr.l   #7,%d0
        .endif
        neg.w   %d0
        bra   .LE\@
.LC\@:    move.w  #32000,%d0
        bra   .LE\@
.LD\@:    move.w  #-32000,%d0
.LE\@:    move.w  %d0,\dst
        .endm

        .text
        .globl  row_points
row_points:
        movem.l %d2-%d7/%a2-%a5,-(%sp)
        move.l  44(%sp),%a0                     | in
        move.l  48(%sp),%a1                     | su
        move.l  52(%sp),%a2                     | sv
        move.l  56(%sp),%d0                     | n
        movem.l (%a0),%d1-%d3                   | nu nv den
        move.l  12(%a0),%a3                     | steps
        move.l  16(%a0),%a4
        move.l  20(%a0),%a5
        move.l  24(%a0),%d7                     | k
        move.l  %a0,-(%sp)
        move.l  %d0,%a0                         | point counter
pt_loop:
        move.l  %d3,%d4                         | d4 = |den|, d5 = -1 if den < 0
        moveq   #0,%d5
        tst.l   %d4
        bpl   1f
        neg.l   %d4
        moveq   #-1,%d5
1:      cmp.l   #16384,%d4
        blt   pt_slow
2:      move.l  %d4,%d6                         | normalise: d6 = |den| >> k in [16384, 32767]
        asr.l   %d7,%d6
        cmp.l   #32767,%d6
        ble   3f
        addq.w  #1,%d7
        bra   2b
3:      cmp.l   #16384,%d6
        bge   4f
        subq.w  #1,%d7
        bra   2b
4:      move.l  #0x3FFFFFFF,%d0
        divu    %d6,%d0
        move.w  %d0,%d6                         | r
        COORD   %d1, (%a1)+, 0
        COORD   %d2, (%a2)+, 0
        bra   pt_next
pt_slow:
        COORD   %d1, (%a1)+, 1
        COORD   %d2, (%a2)+, 1
pt_next:
        add.l   %a3,%d1
        add.l   %a4,%d2
        add.l   %a5,%d3
        subq.l  #1,%a0
        cmpa.w  #0,%a0
        bne     pt_loop
        move.l  (%sp)+,%a0
        move.l  %d7,24(%a0)
        movem.l (%sp)+,%d2-%d7/%a2-%a5
        rts

| void row_steps(const s16 *su, const s16 *sv, s16 *du, s16 *dv, int n, int sh)
|   du[j] = clamp((su[j+1] - su[j]) << sh, +-32000), dv likewise, for j = 0..n-1.
        .globl  row_steps
row_steps:
        movem.l %d2-%d4/%a2-%a3,-(%sp)
        movem.l 24(%sp),%a0-%a3                 | su sv du dv
        move.l  40(%sp),%d0                     | n
        move.l  44(%sp),%d1                     | sh
        subq.w  #1,%d0
        bmi     9f
1:      move.w  2(%a0),%d2
        sub.w   (%a0)+,%d2
        ext.l   %d2
        asl.l   %d1,%d2
        cmp.l   #32000,%d2
        ble     2f
        move.w  #32000,%d2
2:      cmp.l   #-32000,%d2
        bge     3f
        move.w  #-32000,%d2
3:      move.w  %d2,(%a2)+
        move.w  2(%a1),%d2
        sub.w   (%a1)+,%d2
        ext.l   %d2
        asl.l   %d1,%d2
        cmp.l   #32000,%d2
        ble     4f
        move.w  #32000,%d2
4:      cmp.l   #-32000,%d2
        bge     5f
        move.w  #-32000,%d2
5:      move.w  %d2,(%a3)+
        dbra    %d0,1b
9:      movem.l (%sp)+,%d2-%d4/%a2-%a3
        rts
