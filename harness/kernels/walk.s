| The whole extent() walk: from one corner, how far along a tile side does the
| corner's surface reach? (Rough first version.)
|
| The walk steps from grid cell to grid cell across the surface's plane, in the
| order the side's sight line crosses grid lines, until the surface changes.
| Each grid line's F value only depends on which line it is, and stepping one
| cell moves to the next line, so F changes by a constant: F1 -= D1a*dir and
| F2 -= D2a*dir. After setup the loop needs no multiplies or divides.
|
| Picking which grid line comes first needs the order of two crossings
| s = F1/(F1-F2). Without a divide, each crossing is found to K bits by
| restoring division (compare and subtract), and the smaller wins. Equal K-bit
| values go to axis b, which can differ from the exact order; the harness
| counts how often that changes the slot.
|
| Surface test: one word read from a per-frame table of surface ids, indexed by
| cell (stride 2 bytes in x, 64 in y, 2048 in z, 64KB per face). The prototype's
| surf() is more involved, so this check is optimistic. See harness/README.md.
|
| Inputs, at INP in RAM (words unless noted):
|   0 D1a  2 D2a  4 pl          ray components on the plane's axis a (s1.14),
|                               camera-to-plane distance (s7.8)
|   6 D1b  8 D2b 10 pb 12 cellb 14 strideb    axis b: rays, camera pos (s7.8),
|  16 D1e 18 D2e 20 pe 22 celle 24 stridee    start cell, table stride; axis e
|  26 target id   28.l table address of the start cell
| Returns d0 = the crossing where the surface ends, as K-bit fraction of the
| side (0 .. 2^K-1), or 2^K if the surface reaches the far corner.

        .equ    INP, 0x7000
        .equ    D1A, INP+0
        .equ    D2A, INP+2
        .equ    PL,  INP+4
        .equ    TGT, INP+26
        .equ    TPTR, INP+28
        .equ    PRE, 0x7040

        .text

| Set up one in-plane axis: step direction, F1/F2 at the first grid line,
| their per-step changes, and the signed table stride.
        .macro  AXIS o, rF1, rF2, rdF1, rdF2, rS
        move.w  (INP+\o+2).w,%d6    | D2q
        sub.w   (INP+\o).w,%d6      | D2q-D1q
        muls.w  (D1A).w,%d6
        move.w  (D2A).w,%d7
        sub.w   (D1A).w,%d7         | D2a-D1a
        muls.w  (INP+\o).w,%d7
        sub.l   %d7,%d6             | its sign times sign(pl) is the step direction
        tst.w   (PL).w
        bpl.s   1f
        neg.l   %d6
1:      tst.l   %d6
        beq     6f                  | the side runs along this axis: never crosses
        move.w  (INP+\o+6).w,%d7    | cell
        tst.l   %d6
        bmi.s   2f
        addq.w  #1,%d7              | stepping up: the next line is cell+1
2:      lsl.w   #8,%d7
        sub.w   (INP+\o+4).w,%d7    | g = line - camera (s7.8)
        move.w  (INP+\o).w,\rF1
        muls.w  (PL).w,\rF1
        move.w  (D1A).w,%d5
        muls.w  %d7,%d5
        sub.l   %d5,\rF1            | F1 = D1q*pl - D1a*g
        move.w  (INP+\o+2).w,\rF2
        muls.w  (PL).w,\rF2
        move.w  (D2A).w,%d5
        muls.w  %d7,%d5
        sub.l   %d5,\rF2            | F2 = D2q*pl - D2a*g
        move.w  (D1A).w,%d5
        ext.l   %d5
        asl.l   #8,%d5              | D1a per whole cell
        move.w  (D2A).w,%d7
        ext.l   %d7
        asl.l   #8,%d7
        move.w  (INP+\o+8).w,%d4
        ext.l   %d4
        tst.l   %d6
        bmi.s   3f
        neg.l   %d5                 | dir +1: F -= D*256
        neg.l   %d7
        bra.s   4f
3:      neg.l   %d4                 | dir -1: F += D*256, stride negative
4:      move.l  %d5,\rdF1
        move.l  %d7,\rdF2
        move.l  %d4,\rS
        bra.s   7f
6:      moveq   #0,\rF1             | F1 == F2: never a crossing
        moveq   #0,\rF2
        suba.l  \rdF1,\rdF1
        suba.l  \rdF2,\rdF2
        suba.l  \rS,\rS
7:
        .endm

| K-bit crossing position of s = F1/(F1-F2) into dest.w, or NONE.
        .macro  FSLOT rF1, rF2, dest, k
        move.l  \rF1,%d6
        move.l  \rF1,%d7
        sub.l   \rF2,%d7
        bgt.s   1f
        beq     8f
        neg.l   %d6
        neg.l   %d7
1:      tst.l   %d6
        bmi     8f
        cmp.l   %d7,%d6
        bge     8f
        moveq   #0,\dest
        .rept   \k
        add.l   %d6,%d6
        add.w   \dest,\dest
        cmp.l   %d7,%d6
        blt.s   5f
        sub.l   %d7,%d6
        addq.w  #1,\dest
5:
        .endr
        bra     9f
8:      moveq   #(1<<\k),\dest
9:
        .endm

        .macro  WALK k, pre=0
        .if     \pre
| walk_pre_kK: the same walk with the setup already done (as if F values were
| cached per corner). At PRE: F1b F2b F1e F2e dF1b dF2b dF1e dF2e strideb
| stridee (longs). Measures the loop on its own.
        .globl  walk_pre_k\k
walk_pre_k\k:
        movea.l (TPTR).w,%a0
        movem.l (PRE).w,%d0-%d3/%a1-%a6
        .else
        .globl  walk_k\k
walk_k\k:
        movea.l (TPTR).w,%a0
        AXIS    6,  %d0, %d1, %a1, %a2, %a5
        AXIS    16, %d2, %d3, %a3, %a4, %a6
        .endif
        FSLOT   %d0, %d1, %d4, \k
        FSLOT   %d2, %d3, %d5, \k
loop\@:
        cmp.w   %d5,%d4
        bhi     pe\@                | axis e crosses first
        cmp.w   #(1<<\k),%d4
        beq     reach\@             | neither crosses before the far corner
        adda.l  %a5,%a0
        add.l   %a1,%d0
        add.l   %a2,%d1
        move.w  (%a0),%d6
        cmp.w   (TGT).w,%d6
        bne     retb\@
        FSLOT   %d0, %d1, %d4, \k
        bra     loop\@
pe\@:
        adda.l  %a6,%a0
        add.l   %a3,%d2
        add.l   %a4,%d3
        move.w  (%a0),%d6
        cmp.w   (TGT).w,%d6
        bne     rete\@
        FSLOT   %d2, %d3, %d5, \k
        bra     loop\@
retb\@:
        moveq   #0,%d0
        move.w  %d4,%d0
        rts
rete\@:
        moveq   #0,%d0
        move.w  %d5,%d0
        rts
reach\@:
        moveq   #(1<<\k),%d0
        rts
        .endm

        WALK    2
        WALK    3
        WALK    4
        WALK    6
        WALK    4, 1
