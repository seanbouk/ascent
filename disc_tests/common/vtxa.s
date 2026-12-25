| Vertex transform and projection for fe.c (same integer maths as harness/tools/portal.py).
|
| void vtx_compute(vrec *r, unsigned i): camera coordinates of vertex i by table adds
|   (TR[vec][axis][c], 3x3x25 longs), outcode, and if it is inside every plane, its projection.
|   vrec: stamp.w out.w X.w Y.w x.l y.l z.l (20 bytes)
| void project3(const p3 *p, pt *o): projection of camera point p (x.l y.l z.l), z >= ZNEAR.

        .equ    ZNEAR,  209715
        .ifndef GUARD
        .equ    GUARD,  2
        .endif

        .text
        .globl  vtx_compute
vtx_compute:
        movem.l d2-d7/a2-a3,-(sp)
        move.l  36(sp),a0                       | r
        move.w  42(sp),d0                       | i
        move.w  fe_stamp,(a0)
        addq.w  #1,fe_st+2                      | verts
        mulu    #6,d0
        lea     lvl_verts,a1
        adda.l  d0,a1
        lea     fe_TR,a2
        move.w  (a1)+,d0
        lsl.w   #2,d0
        lea     0(a2,d0.w),a3
        move.l  (a3),d3                         | x
        move.l  300(a3),d4                      | y
        move.l  600(a3),d5                      | z
        move.w  (a1)+,d0
        lsl.w   #2,d0
        lea     0(a2,d0.w),a3
        add.l   100(a3),d3
        add.l   400(a3),d4
        add.l   700(a3),d5
        move.w  (a1)+,d0
        lsl.w   #2,d0
        lea     0(a2,d0.w),a3
        add.l   200(a3),d3
        add.l   500(a3),d4
        add.l   800(a3),d5
        movem.l d3-d5,8(a0)
| outcode: 1 near, 2 x > gz, 4 -x > gz, 8 y > gz, 16 -y > gz
        moveq   #0,d6
        cmp.l   #ZNEAR,d5
        bge.s   1f
        moveq   #1,d6
1:      move.l  d5,d7
        asl.l   #GUARD,d7
        cmp.l   d7,d3
        ble.s   2f
        addq.w  #2,d6
2:      move.l  d3,d0
        neg.l   d0
        cmp.l   d7,d0
        ble.s   3f
        addq.w  #4,d6
3:      cmp.l   d7,d4
        ble.s   4f
        addq.w  #8,d6
4:      move.l  d4,d0
        neg.l   d0
        cmp.l   d7,d0
        ble.s   5f
        add.w   #16,d6
5:      move.w  d6,2(a0)
        bne.s   6f
        bsr     proj                            | d3 x, d4 y, d5 z -> d0 X, d1 Y
        move.w  d0,4(a0)
        move.w  d1,6(a0)
6:      movem.l (sp)+,d2-d7/a2-a3
        rts

        .globl  project3
project3:
        movem.l d2-d7,-(sp)
        move.l  28(sp),a0
        movem.l (a0),d3-d5
        bsr     proj
        move.l  32(sp),a0
        move.w  d0,(a0)+
        move.w  d1,(a0)
        movem.l (sp)+,d2-d7
        rts

| proj: d3 = x, d4 = y, d5 = z (> 0) -> d0 = X, d1 = Y (1/16 px in the 288x192 space).
| One reciprocal: z normalised to 15 bits, 2^30-1 divided by it. Uses d0-d2, d5-d7.
proj:
        asr.l   #8,d5                           | m = z >> 8
        bgt.s   0f
        moveq   #1,d5                           | (never: callers clip to z >= ZNEAR)
0:      moveq   #0,d6                           | n
1:      cmp.l   #32768,d5
        blt.s   2f
        asr.l   #1,d5
        addq.w  #1,d6
        bra.s   1b
2:      cmp.l   #16384,d5
        bge.s   3f
        add.l   d5,d5
        subq.w  #1,d6
        bra.s   2b
3:      move.l  #0x3FFFFFFF,d7
        divu    d5,d7                           | recip
        add.w   #14,d6                          | shift
        move.l  d3,d0
        bsr.s   roff
        add.w   #2304,d0
        move.w  d0,d5
        move.l  d4,d0
        bsr.s   roff
        move.w  #1536,d1
        sub.w   d0,d1
        move.w  d5,d0
        rts
| roff: d0 = camera coordinate -> d0.w = screen offset; d7 = recip, d6 = shift. Uses d1, d2.
roff:   move.l  d0,d1
        bpl.s   1f
        neg.l   d0
1:      moveq   #14,d2
        lsr.l   d2,d0                           | t = |c| >> 14
        mulu    #2432,d0
        moveq   #10,d2
        lsr.l   d2,d0                           | u
        mulu    d7,d0
        lsr.l   d6,d0
        tst.l   d1
        bpl.s   2f
        neg.w   d0
2:      rts
