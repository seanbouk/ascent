| int frustum(p3 *a, int n, unsigned planes): clip camera-space polygon a (x.l y.l z.l each, in
| place, up to 24 points) against the planes whose bits are set: 0 near (z >= ZNEAR), 1 x <= gz,
| 2 -x <= gz, 3 y <= gz, 4 -y <= gz (g = 1 << GUARD). Returns the new count (< 3 = empty).
| Same integer maths as harness/tools/portal.py (t to 15 bits, then floored (q - p) * t >> 15).

        .equ    ZNEAR,  209715
        .ifndef GUARD
        .equ    GUARD,  2
        .endif
        .equ    LOC,    388                     | tmp p3[24] (288), D[24] (96), plane (2), n (2)
        .equ    TMP,    0
        .equ    D,      288
        .equ    PL,     384
        .equ    NN,     386
        .equ    ARGA,   LOC + 44 + 4
        .equ    ARGN,   LOC + 44 + 10
        .equ    ARGM,   LOC + 44 + 14

        .text
        .globl  frustum_asm
frustum_asm:
        movem.l d2-d7/a2-a6,-(sp)
        lea     -LOC(sp),sp
        move.l  ARGA(sp),a2                     | src
        lea     TMP(sp),a3                      | dst
        move.w  ARGN(sp),NN(sp)
        clr.w   PL(sp)
ploop:
        move.w  PL(sp),d0
        cmp.w   #5,d0
        bge     done
        move.w  ARGM(sp),d1
        btst    d0,d1
        beq     pnext
| distances: plane 0: z - ZNEAR; 1: gz - x; 2: gz + x; 3: gz - y; 4: gz + y
        move.w  NN(sp),d7
        move.l  a2,a0
        lea     D(sp),a1
        moveq   #0,d6                           | inside count
        move.w  d7,d5
        subq.w  #1,d5
1:      move.l  8(a0),d1                        | z
        tst.w   d0
        bne.s   2f
        sub.l   #ZNEAR,d1
        bra.s   6f
2:      asl.l   #GUARD,d1
        cmp.w   #2,d0
        bhi.s   4f
        beq.s   3f
        sub.l   (a0),d1                         | 1
        bra.s   6f
3:      add.l   (a0),d1                         | 2
        bra.s   6f
4:      cmp.w   #4,d0
        beq.s   5f
        sub.l   4(a0),d1                        | 3
        bra.s   6f
5:      add.l   4(a0),d1                        | 4
6:      move.l  d1,(a1)+
        bmi.s   7f
        addq.w  #1,d6
7:      lea     12(a0),a0
        dbra    d5,1b
        cmp.w   d7,d6
        beq     pnext                           | all inside this plane
        tst.w   d6
        beq     empty
| Sutherland-Hodgman src (a2, d7 points) -> dst (a3)
        move.l  a2,a0                           | p
        lea     D(sp),a1
        move.l  a3,a6                           | out
        moveq   #0,d6                           | out count
        move.w  d7,d5
        subq.w  #1,d5
8:      move.l  (a1)+,d0                        | dp
        tst.w   d5
        bne.s   9f
        move.l  D(sp),d1                        | wrap
        move.l  a2,a5                           | q
        bra.s   10f
9:      move.l  (a1),d1
        lea     12(a0),a5
10:     tst.l   d0
        bmi.s   11f
        move.l  (a0),(a6)+                      | p inside
        move.l  4(a0),(a6)+
        move.l  8(a0),(a6)+
        addq.w  #1,d6
        tst.l   d1
        bpl.s   13f
        bra.s   12f
11:     tst.l   d1
        bmi.s   13f
12:     cmp.w   #24,d6
        bge.s   13f
        bsr     frac15                          | d0 = t
        move.w  d0,d7
        moveq   #2,d4
        move.l  a0,a4
        move.l  a5,d3
14:     move.l  d3,a5
        move.l  (a5)+,d0
        move.l  a5,d3
        sub.l   (a4),d0                         | q - p
        move.w  d7,d1
        bsr     mul15
        add.l   (a4)+,d0
        move.l  d0,(a6)+
        dbra    d4,14b
        addq.w  #1,d6
13:     lea     12(a0),a0
        dbra    d5,8b
        move.w  d6,NN(sp)
        cmp.w   #3,d6
        blt     empty
        exg     a2,a3
pnext:  addq.w  #1,PL(sp)
        bra     ploop
done:   move.l  ARGA(sp),a0
        move.w  NN(sp),d0
        cmpa.l  a0,a2
        beq.s   2f
        move.w  d0,d1
        mulu    #3,d1
        subq.w  #1,d1
1:      move.l  (a2)+,(a0)+
        dbra    d1,1b
2:      ext.l   d0
        lea     LOC(sp),sp
        movem.l (sp)+,d2-d7/a2-a6
        rts
empty:  moveq   #0,d0
        lea     LOC(sp),sp
        movem.l (sp)+,d2-d7/a2-a6
        rts

| frac15: d0 = dp, d1 = dq -> d0.w = |dp| / |dp - dq| as 15 bits. Uses d1, d2.
frac15:
        move.l  d0,d2
        sub.l   d1,d2
        bpl.s   1f
        neg.l   d2
1:      tst.l   d0
        bpl.s   2f
        neg.l   d0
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

| mul15: d0 = (d0 * d1) >> 15, d0 signed 32 bits, d1 = t (0..32767), floored. Uses d1-d3?
| (d3 is the caller's: saved here)
mul15:
        move.l  d3,-(sp)
        move.l  d2,-(sp)
        move.l  d4,-(sp)
        move.l  d0,d4                           | sign
        bpl.s   1f
        neg.l   d0
1:      move.l  d0,d2
        swap    d2                              | hi
        mulu    d1,d2
        add.l   d2,d2
        mulu    d1,d0                           | lo * t
        move.l  d0,d3
        andi.l  #0x7FFF,d3                      | remainder
        moveq   #15,d1
        lsr.l   d1,d0
        add.l   d2,d0
        tst.l   d4
        bpl.s   2f
        neg.l   d0
        tst.l   d3
        beq.s   2f
        subq.l  #1,d0
2:      move.l  (sp)+,d4
        move.l  (sp)+,d2
        move.l  (sp)+,d3
        rts
