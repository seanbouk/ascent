| Edge-crossing slot kernels for the tile renderer.
|
| Along one tile side, the edge line's F value moves linearly from F1 (first
| corner's ray) to F2 (second corner's ray), so the crossing sits at
| s = F1 / (F1 - F2). The renderer only needs which quarter of the side holds
| the crossing: slot = floor(4s), drawn at pixel 1, 3, 5 or 7.
|
| Formats: ray direction components are s1.14 words (|D| < 1.53 on screen),
| distances from the camera to grid planes are s7.8 words (exact when the
| camera position is 8.8), so F = D*pl - D*g is an exact s9.22 long.
|
| Every kernel returns in d0:
|   -1  s < 0   (the crossing is behind the first corner)
|   0-3 the quarter of the side that holds the crossing
|   4   s >= 1, or F1 == F2 (no crossing on this side)
| and may clobber d1-d3.

        .text

| ---------------------------------------------------------------------------
| edge_full: compute F1 and F2 from the ray and grid values, then the slot.
| in:  d0.w = D1[q]  d1.w = D1[a]  d2.w = D2[q]  d3.w = D2[a]   (s1.14)
|      d4.w = pl     d5.w = g                                    (s7.8)
| Falls through into edge_cmp.
        .globl  edge_full
edge_full:
        muls.w  %d4,%d0         | D1q*pl
        muls.w  %d5,%d1         | D1a*g
        sub.l   %d1,%d0         | F1
        muls.w  %d4,%d2         | D2q*pl
        muls.w  %d5,%d3         | D2a*g
        sub.l   %d3,%d2         | F2
        move.l  %d2,%d1

| ---------------------------------------------------------------------------
| edge_cmp: divide-free. Two steps of restoring division by compare and
| subtract give the two bits of floor(4s) exactly.
| in:  d0.l = F1  d1.l = F2   (s9.22)
        .globl  edge_cmp
edge_cmp:
        neg.l   %d1
        add.l   %d0,%d1         | d1 = d = F1 - F2
        bgt.s   1f
        beq.s   9f
        neg.l   %d0             | make d positive; s = F1/d is unchanged
        neg.l   %d1
1:      tst.l   %d0
        bmi.s   8f              | s < 0
        cmp.l   %d1,%d0
        bge.s   9f              | F1 >= d: s >= 1
        add.l   %d0,%d0         | 2F1 (< 2d, no overflow)
        moveq   #0,%d2
        cmp.l   %d1,%d0
        blt.s   2f
        sub.l   %d1,%d0
        moveq   #2,%d2
2:      add.l   %d0,%d0
        cmp.l   %d1,%d0
        blt.s   3f
        addq.l  #1,%d2
3:      move.l  %d2,%d0
        rts
8:      moveq   #-1,%d0
        rts
9:      moveq   #4,%d0
        rts

| ---------------------------------------------------------------------------
| edge_divu / edge_divs: the straightforward way. Normalise d to 15 bits with
| a coarse shift, then one 32/16 divide of 4*F1 by d. The shift truncates
| low bits, so slots can differ from the exact answer near a boundary.
| in:  d0.l = F1  d1.l = F2   (s9.22)
        .macro  EDGE_DIV name, div
        .globl  \name
\name:
        neg.l   %d1
        add.l   %d0,%d1         | d
        bgt.s   1f
        beq.s   9f
        neg.l   %d0
        neg.l   %d1
1:      tst.l   %d0
        bmi.s   8f
        cmp.l   %d1,%d0
        bge.s   9f
        cmp.l   #0x8000,%d1
        blo.s   5f              | already fits in 15 bits
        cmp.l   #0x80000,%d1
        blo.s   4f
        cmp.l   #0x800000,%d1
        blo.s   3f
        clr.w   %d0             | shift both right 16
        swap    %d0
        clr.w   %d1
        swap    %d1
        bra.s   5f
3:      lsr.l   #8,%d0
        lsr.l   #8,%d1
        bra.s   5f
4:      lsr.l   #4,%d0
        lsr.l   #4,%d1
5:      lsl.l   #2,%d0          | 4F1 (< 2^17)
        \div    %d1,%d0         | quotient 0..4 in the low word
        andi.l  #0xffff,%d0
        moveq   #3,%d2
        cmp.l   %d2,%d0
        bls.s   6f
        move.l  %d2,%d0         | truncation can give 4 when s is just under 1
6:      rts
8:      moveq   #-1,%d0
        rts
9:      moveq   #4,%d0
        rts
        .endm

        EDGE_DIV edge_divu, divu.w
        EDGE_DIV edge_divs, divs.w
