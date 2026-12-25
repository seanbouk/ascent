| void clip_window(poly2 *p, const window *w): clip polygon p (in place) by convex window w.
| Same algorithm as the C version in fe.c (CLIPW_C): bounding boxes disjoint = empty; per window
| edge, if the polygon box's corner furthest outside is inside, skip the edge; otherwise
| Sutherland-Hodgman with d = ex*y - ey*x - c >= 0 inside and t = |dp| / |dp - dq| to 15 bits.
| Layouts (fe.c, checked there): poly2 = n.w, v[24] (x.w, y.w);
| window = n.w x0.w x1.w y0.w y1.w pad.w, e[24] (ex.w ey.w c.l), v[24].

        .equ    LOC,    204                     | locals: tmp poly (98), D (96), box (8), edges (2)
        .equ    TMP,    0
        .equ    D,      98
        .equ    BX0,    194
        .equ    BX1,    196
        .equ    BY0,    198
        .equ    BY1,    200
        .equ    NE,     202
        .equ    ARGP,   LOC + 44 + 4
        .equ    ARGW,   LOC + 44 + 8

        .text
        .globl  clip_window
clip_window:
        movem.l d2-d7/a2-a6,-(sp)
        lea     -LOC(sp),sp
        move.l  ARGP(sp),a5
        move.l  ARGW(sp),a4
| polygon box
        move.w  (a5),d7
        lea     2(a5),a0
        move.w  #32767,d0
        move.w  #-32768,d1
        move.w  d0,d2
        move.w  d1,d3
        subq.w  #1,d7
1:      move.w  (a0)+,d4
        cmp.w   d0,d4
        bge.s   2f
        move.w  d4,d0
2:      cmp.w   d1,d4
        ble.s   3f
        move.w  d4,d1
3:      move.w  (a0)+,d4
        cmp.w   d2,d4
        bge.s   4f
        move.w  d4,d2
4:      cmp.w   d3,d4
        ble.s   5f
        move.w  d4,d3
5:      dbra    d7,1b
        cmp.w   2(a4),d1
        blt     empty
        cmp.w   4(a4),d0
        bgt     empty
        cmp.w   6(a4),d3
        blt     empty
        cmp.w   8(a4),d2
        bgt     empty
        movem.w d0-d3,BX0(sp)
        move.w  (a4),NE(sp)
        lea     12(a4),a4                       | first edge
        move.l  a5,a2                           | src
        lea     TMP(sp),a3                      | dst
| ---------------------------------------------------------------- edges
eloop:
        subq.w  #1,NE(sp)
        bmi     done
        move.w  (a4)+,d6                        | ex
        move.w  (a4)+,d4                        | ey
        move.l  (a4)+,d7                        | c
| the box corner with the least d: x = ey > 0 ? x1 : x0, y = ex > 0 ? y0 : y1
        move.w  BX0(sp),d0
        tst.w   d4
        ble.s   1f
        move.w  BX1(sp),d0
1:      move.w  BY1(sp),d1
        tst.w   d6
        ble.s   2f
        move.w  BY0(sp),d1
2:      muls    d4,d0                           | ey*x
        muls    d6,d1                           | ex*y
        sub.l   d0,d1
        sub.l   d7,d1
        bpl     eloop                           | every vertex is inside this edge
| distances of every vertex
        move.w  (a2),d5                         | n
        lea     2(a2),a0
        lea     D(sp),a1
        moveq   #0,d2                           | inside
        move.w  d5,d3
        subq.w  #1,d3
3:      move.w  (a0)+,d0
        muls    d4,d0
        move.w  (a0)+,d1
        muls    d6,d1
        sub.l   d0,d1
        sub.l   d7,d1
        move.l  d1,(a1)+
        bmi.s   4f
        addq.w  #1,d2
4:      dbra    d3,3b
        cmp.w   d5,d2
        beq     eloop                           | all inside
        tst.w   d2
        beq     empty                           | all outside
| Sutherland-Hodgman: src (a2, n = d5) -> dst (a3)
        lea     2(a2),a0                        | p
        lea     D(sp),a1                        | dp
        lea     2(a3),a6                        | output vertices
        moveq   #0,d7                           | output count
        move.w  d5,d3
        subq.w  #1,d3                           | vertices left after this one
5:      move.l  (a1)+,d0                        | dp
        tst.w   d3
        bne.s   6f
        move.l  D(sp),d1                        | dq: wrap to the first vertex
        lea     2(a2),a5                        | q
        bra.s   7f
6:      move.l  (a1),d1
        lea     4(a0),a5
7:      tst.l   d0
        bmi.s   8f
        move.l  (a0),(a6)+                      | p is inside
        addq.w  #1,d7
        tst.l   d1
        bpl.s   9f
        bra.s   10f
8:      tst.l   d1
        bmi.s   9f
10:     cmp.w   #24,d7                          | crossing: p + (q - p) * t
        bge.s   9f
        bsr     frac15                          | d0 = t (d0, d1 in; uses d1, d2)
        move.w  (a5),d1
        sub.w   (a0),d1                         | qx - px
        muls    d0,d1
        moveq   #15,d2
        asr.l   d2,d1
        add.w   (a0),d1
        move.w  d1,(a6)+
        move.w  2(a5),d1
        sub.w   2(a0),d1                        | qy - py
        muls    d0,d1
        asr.l   d2,d1
        add.w   2(a0),d1
        move.w  d1,(a6)+
        addq.w  #1,d7
9:      addq.l  #4,a0
        dbra    d3,5b
        move.w  d7,(a3)
        cmp.w   #3,d7
        blt     empty
        exg     a2,a3                           | the output is the next edge's input
        bra     eloop
| ---------------------------------------------------------------- end
done:   move.l  ARGP(sp),a5
        cmpa.l  a5,a2
        beq.s   2f
        move.w  (a2)+,d0                        | the result is in the temporary: copy it back
        move.w  d0,(a5)+
        subq.w  #1,d0
1:      move.l  (a2)+,(a5)+
        dbra    d0,1b
2:      lea     LOC(sp),sp
        movem.l (sp)+,d2-d7/a2-a6
        rts
empty:  move.l  ARGP(sp),a5
        clr.w   (a5)
        bra.s   2b

| frac15: d0 = dp, d1 = dq -> d0.w = |dp| / |dp - dq| as 15 bits (both shifted down until the
| denominator fits 15 bits; at most 32767). Uses d1, d2.
frac15:
        move.l  d0,d2
        sub.l   d1,d2
        bpl.s   1f
        neg.l   d2                              | den
1:      tst.l   d0
        bpl.s   2f
        neg.l   d0                              | num
2:      cmp.l   #32768,d2
        blt.s   3f
        lsr.l   #1,d0
        lsr.l   #1,d2
        bra.s   2b
3:      tst.w   d2
        bne.s   4f
        moveq   #1,d2
4:      moveq   #15,d1
        lsl.l   d1,d0
        divu    d2,d0
        cmp.w   #32767,d0
        bls.s   5f
        move.w  #32767,d0
5:      rts
