| Whole-frame edge pass, with the per-walk setup shared.
|
| In:  the corner grid from the visibility stage (37x25 corners: surface id,
|      face, colour, block, shade, near flag, face-list slot), the camera, and
|      the level map. Out: EH/EV, the crossing pixel (1,3,5,7) on every
|      horizontal and vertical tile side, 0 where the two corners agree.
| Same results as the prototype's cross()/crossAt()/extent(), in fixed point.
|
| How the work is shared:
| - Rays: D at corner (i,j) = Dcol[i] + Drow[j], two tables built per frame by
|   adds. D is s1.14; the tables are s1.30 so the sum rounds once.
| - Per corner, once a frame, for its own surface: F at its cell's lower grid
|   line on both in-plane axes (4 MULS), and the step constants.
| - Per face (block side), once a frame: distance-squared terms for shading
|   (3 MULS), shared by every corner on that face.
| - Per side: how F changes from one corner to the next is
|   side[q]*pl - side[a]*g, read from a per-frame table built by adds
|   (no multiplies): T[sd][comp][axis][c] = side[sd][comp]*(c*256 - p[axis]).
| - The step direction along each axis is found by testing the cell's two
|   grid lines (the hit point lies between them), so no multiplies.
| - Stepping a cell changes F and d = F1-F2 by constants. Crossings are
|   compared at K bits by restoring division (see walk.s).
| Surface test after each step, as the prototype's surfAt(): the new block is
| solid and the same colour, the neighbour on the face side is open, and the
| distance shade matches (squared distance kept up to date with adds, checked
| against two thresholds) and neither cell is close enough for seam lines.
|
| Build with --defsym K=4 (or 6).

        .ifndef K
        .equ    K, 4
        .endif
        .equ    NONE, (1<<K)

        .equ    FP,     0x6000          | frame block, addressed off a5
        .equ    P,      0               | camera x,y,z (s7.8 words)
        .equ    FRAME,  6               | frame stamp
        .equ    D00L,   8               | ray at corner (0,0), s1.30, rounding added
        .equ    RXL,    20              | ray change per corner across, s1.30
        .equ    UYL,    32              | ray change per corner down, s1.30
        .equ    SW,     44              | side vectors, s1.14 words: [sd][comp]
        .equ    S1,     56
        .equ    SIGN,   58
        .equ    SDOFF,  60              | sd*900, into T
        .equ    SDS256, 62              | sd*12, into S256
        .equ    K2CIN,  64              | from corner 1 to corner 2 in CIN
        .equ    K2C,    66              | ... in CACHE
        .equ    DCO,    68              | ... in DCOL
        .equ    DRO,    70              | ... in DROW
        .equ    ICNT,   72
        .equ    JCNT,   74
        .equ    OUTP,   76
        .equ    DROWP,  80
        .equ    SDW,    84              | sd*6, into SW
        .equ    WSB,    96              | walk state, axis b
        .equ    WSE,    128             | walk state, axis e
        .equ    SQA,    160
        .equ    LO,     164
        .equ    HI,     168
        .equ    COL,    172
        .equ    NEAR,   173
        .equ    NBR,    174
        .equ    S256,   256             | side vectors * 256, longs: [sd][comp]
        .equ    THR,    512             | shade thresholds: [face][0..8] longs
        .equ    DCOL,   1024            | [37][3] longs
        .equ    DROW,   1536            | [25][3] longs
        .equ    TT,     2048            | [2][3][3][25] longs

        .equ    MAPB,   0x20400         | map byte (x,y,z) at MAPB + x + 32y + 1024z
        .equ    CIN,    0x30000         | corner inputs, 16 bytes each
        .equ    CACHE,  0x40000         | corner cache, 64 bytes each
        .equ    FCACHE, 0x58000         | face cache, 32 bytes each
        .equ    EH,     0x60000
        .equ    EV,     0x60400

| walk state fields (per axis)
        .equ    WF, 0
        .equ    WD, 4
        .equ    WDF, 8
        .equ    WDD, 12
        .equ    WSTR, 16
        .equ    WW, 18
        .equ    WSQ, 20

        .text

| K-bit crossing of s = F/d into dest.w (d = F1-F2), or NONE. Uses d6/d7.
        .macro  FSLOT2 rF, rd, dest
        move.l  \rF,%d6
        move.l  \rd,%d7
        bgt.s   1f
        beq     8f
        neg.l   %d6
        neg.l   %d7
1:      tst.l   %d6
        bmi     8f
        cmp.l   %d7,%d6
        bge     8f
        moveq   #0,\dest
        .rept   K
        add.l   %d6,%d6
        add.w   \dest,\dest
        cmp.l   %d7,%d6
        blt.s   5f
        sub.l   %d7,%d6
        addq.w  #1,\dest
5:
        .endr
        bra     9f
8:      moveq   #NONE,\dest
9:
        .endm

| ===========================================================================
        .globl  edges_frame
edges_frame:                            | region: tables
        lea     FP.w,%a5
| Dcol[i] = D00 + i*Rx, Drow[j] = j*Uy (s1.30 longs, by adds)
        lea     DCOL(%a5),%a0
        move.l  D00L(%a5),%d0
        move.l  D00L+4(%a5),%d1
        move.l  D00L+8(%a5),%d2
        moveq   #36,%d7
1:      move.l  %d0,(%a0)+
        move.l  %d1,(%a0)+
        move.l  %d2,(%a0)+
        add.l   RXL(%a5),%d0
        add.l   RXL+4(%a5),%d1
        add.l   RXL+8(%a5),%d2
        dbra    %d7,1b
        lea     DROW(%a5),%a0
        moveq   #0,%d0
        moveq   #0,%d1
        moveq   #0,%d2
        moveq   #24,%d7
1:      move.l  %d0,(%a0)+
        move.l  %d1,(%a0)+
        move.l  %d2,(%a0)+
        add.l   UYL(%a5),%d0
        add.l   UYL+4(%a5),%d1
        add.l   UYL+8(%a5),%d2
        dbra    %d7,1b
| S256[sd][comp] = side*256; T[sd][comp][axis][c] = side*(c*256 - p[axis])
        lea     SW(%a5),%a1
        lea     S256(%a5),%a2
        lea     TT(%a5),%a0
        moveq   #5,%d5                  | 6 (sd,comp) pairs
2:      move.w  (%a1)+,%d3              | side component
        move.w  %d3,%d4
        ext.l   %d4
        asl.l   #8,%d4                  | side*256
        move.l  %d4,(%a2)+
        moveq   #0,%d2                  | axis offset
3:      move.w  P(%a5,%d2.w),%d0
        neg.w   %d0
        muls.w  %d3,%d0                 | side*(0 - p)
        moveq   #24,%d7
4:      move.l  %d0,(%a0)+
        add.l   %d4,%d0
        dbra    %d7,4b
        addq.w  #2,%d2
        cmp.w   #6,%d2
        blt.s   3b
        dbra    %d5,2b

| ---------------------------------------------------------------------------
.ifdef TUNED
        .globl  scan
scan:                                   | region: scan
| tuned scan: clear the outputs in one sweep, then walk every side with the
| corner pointer (a2) and ray-table pointer (a4) in registers cross()
| keeps; the cache and output pointers are worked out only for edges.
        movea.l #EH,%a0
        moveq   #0,%d0
        move.w  #(0x800/4)-1,%d7        | EH and EV
1:      move.l  %d0,(%a0)+
        dbra    %d7,1b
        clr.w   SDOFF(%a5)
        clr.w   SDS256(%a5)
        clr.w   SDW(%a5)
        move.w  #16,K2CIN(%a5)
        move.w  #64,K2C(%a5)
        move.w  #12,DCO(%a5)
        clr.w   DRO(%a5)
        move.l  #EH-CIN/16,EDGEP(%a5)   | (output base, less CIN/16)
        moveq   #16,%d0
        move.w  %d0,EDGEND(%a5)         | (second corner offset)
        movea.l #CIN,%a2
        lea     DROW(%a5),%a0
        move.l  %a0,DROWP(%a5)
        move.w  #24,JCNT(%a5)
2:      lea     DCOL(%a5),%a4
3:      move.w  (%a2),%d0
        cmp.w   16(%a2),%d0
        bne.s   5f
4:      lea     16(%a2),%a2
        lea     12(%a4),%a4
        cmpa.l  #FP+DCOL+36*12,%a4      | row end
        blt.s   3b
        lea     16(%a2),%a2             | column 36
        addi.l  #12,DROWP(%a5)
        subq.w  #1,JCNT(%a5)
        bpl.s   2b
        bra.s   6f
5:      bsr     sedge
        bra.s   4b
| vertical sides
6:      move.w  #900,SDOFF(%a5)
        move.w  #12,SDS256(%a5)
        move.w  #6,SDW(%a5)
        move.w  #16*37,K2CIN(%a5)
        move.w  #64*37,K2C(%a5)
        clr.w   DCO(%a5)
        move.w  #12,DRO(%a5)
        move.l  #EV-CIN/16,EDGEP(%a5)
        movea.l #CIN,%a2
        lea     DROW(%a5),%a0
        move.l  %a0,DROWP(%a5)
        move.w  #23,JCNT(%a5)
7:      lea     DCOL(%a5),%a4
8:      move.w  (%a2),%d0
        cmp.w   16*37(%a2),%d0
        bne.s   10f
9:      lea     16(%a2),%a2
        lea     12(%a4),%a4
        cmpa.l  #FP+DCOL+37*12,%a4
        blt.s   8b
        addi.l  #12,DROWP(%a5)
        subq.w  #1,JCNT(%a5)
        bpl.s   7b
        rts
10:     bsr     sedge
        bra.s   9b
| sedge: run cross() for the side at a2 and store its crossing
sedge:  move.l  %a2,%d1                | k*16 + CIN
        move.l  %d1,%d0
        lsl.l   #2,%d0
        add.l   #CACHE-4*CIN,%d0
        movea.l %d0,%a3
        lsr.l   #4,%d1
        add.l   EDGEP(%a5),%d1          | (output base - CIN/16)
        move.l  %d1,-(%sp)
        bsr     cross
        movea.l (%sp)+,%a0
        add.b   %d0,%d0
        addq.b  #1,%d0
        move.b  %d0,(%a0)
        rts
        .equ    EDGEP,  88
        .equ    EDGEND, 92

.else
        .globl  scan
scan:                                   | region: scan
| horizontal sides: corner (i,j) to (i+1,j), sd = 0
        clr.w   SDOFF(%a5)
        clr.w   SDS256(%a5)
        clr.w   SDW(%a5)
        move.w  #16,K2CIN(%a5)
        move.w  #64,K2C(%a5)
        move.w  #12,DCO(%a5)
        clr.w   DRO(%a5)
        movea.l #CIN,%a2
        movea.l #CACHE,%a3
        move.l  #EH,OUTP(%a5)
        lea     DROW(%a5),%a0
        move.l  %a0,DROWP(%a5)
        move.w  #24,JCNT(%a5)
5:      lea     DCOL(%a5),%a4
        move.w  #35,ICNT(%a5)
6:      movea.l OUTP(%a5),%a0
        move.w  (%a2),%d0
        cmp.w   16(%a2),%d0
        bne.s   7f
        clr.b   (%a0)+
        bra.s   8f
7:      bsr     cross
        movea.l OUTP(%a5),%a0
        add.b   %d0,%d0
        addq.b  #1,%d0
        move.b  %d0,(%a0)+
8:      move.l  %a0,OUTP(%a5)
        lea     16(%a2),%a2
        lea     64(%a3),%a3
        lea     12(%a4),%a4
        subq.w  #1,ICNT(%a5)
        bpl.s   6b
        addq.l  #1,OUTP(%a5)            | skip column 36
        lea     16(%a2),%a2
        lea     64(%a3),%a3
        addi.l  #12,DROWP(%a5)
        subq.w  #1,JCNT(%a5)
        bpl.s   5b
| vertical sides: corner (i,j) to (i,j+1), sd = 1
        move.w  #900,SDOFF(%a5)
        move.w  #12,SDS256(%a5)
        move.w  #6,SDW(%a5)
        move.w  #16*37,K2CIN(%a5)
        move.w  #64*37,K2C(%a5)
        clr.w   DCO(%a5)
        move.w  #12,DRO(%a5)
        movea.l #CIN,%a2
        movea.l #CACHE,%a3
        move.l  #EV,OUTP(%a5)
        lea     DROW(%a5),%a0
        move.l  %a0,DROWP(%a5)
        move.w  #23,JCNT(%a5)
5:      lea     DCOL(%a5),%a4
        move.w  #36,ICNT(%a5)
6:      movea.l OUTP(%a5),%a0
        move.w  (%a2),%d0
        cmp.w   16*37(%a2),%d0
        bne.s   7f
        clr.b   (%a0)+
        bra.s   8f
7:      bsr     cross
        movea.l OUTP(%a5),%a0
        add.b   %d0,%d0
        addq.b  #1,%d0
        move.b  %d0,(%a0)+
8:      move.l  %a0,OUTP(%a5)
        lea     16(%a2),%a2
        lea     64(%a3),%a3
        lea     12(%a4),%a4
        subq.w  #1,ICNT(%a5)
        bpl.s   6b
        addi.l  #12,DROWP(%a5)
        subq.w  #1,JCNT(%a5)
        bpl.s   5b
        rts

.endif
| ---------------------------------------------------------------------------
| cross: one side whose corners disagree. a2 = CIN of corner 1, a3 = its
| cache, a4 = its DCOL entry. Returns d0 = slot 0..3. Keeps a2-a5.
        .globl  cross
cross:                                  | region: combine
        movea.l %a3,%a6
        movea.l %a2,%a1
        moveq   #0,%d6
        moveq   #0,%d7
        bsr     ensure
        clr.b   SIGN(%a5)
        bsr     extent
        move.w  %d0,S1(%a5)
        move.w  K2CIN(%a5),%d1
        move.b  2(%a2),%d2
        cmp.b   2(%a2,%d1.w),%d2
        bne.s   1f
        move.b  9(%a2),%d2
        cmp.b   9(%a2,%d1.w),%d2
        bne.s   1f
        lsr.w   #K-2,%d0                | same flat wall: one walk is enough
        bra     9f
1:      movea.l %a3,%a6
        adda.w  K2C(%a5),%a6
        movea.l %a2,%a1
        adda.w  %d1,%a1
        move.w  DCO(%a5),%d6
        move.w  DRO(%a5),%d7
        bsr     ensure
        st      SIGN(%a5)
        bsr     extent
        moveq   #NONE,%d1
        sub.w   %d0,%d1                 | s2 = 1 - extent from corner 2
        move.w  S1(%a5),%d0
        cmp.w   %d1,%d0
        bhi.s   2f
        add.w   %d1,%d0                 | s1 <= s2: the middle
        lsr.w   #K-1,%d0
        bra.s   9f
| both surfaces reach past each other: the nearer one at the midpoint wins.
| inv(k) = D_a(m)/pl_k with D(m) = D(corner 1) + side*m, m = (s1+s2)/2.
2:      move.w  %d0,%d2
        add.w   %d1,%d2                 | m2 = s1+s2 = m * 2^(K+1)
        movea.l %a3,%a6
        adda.w  K2C(%a5),%a6            | cache 2
        lea     SW(%a5),%a0
        adda.w  SDW(%a5),%a0            | side vector
        move.w  26(%a3),%d3             | a1*2
        move.w  0(%a0,%d3.w),%d4
        muls.w  %d2,%d4
        asr.l   #K+1,%d4
        add.w   50(%a3,%d3.w),%d4       | Da1(m)
        move.w  26(%a6),%d3             | a2*2
        move.w  0(%a0,%d3.w),%d5
        muls.w  %d2,%d5
        asr.l   #K+1,%d5
        add.w   50(%a3,%d3.w),%d5       | Da2(m)
        move.w  56(%a6),%d6             | pl2
        move.w  56(%a3),%d7             | pl1
        muls.w  %d6,%d4                 | X1 = Da1(m)*pl2
        muls.w  %d7,%d5                 | X2 = Da2(m)*pl1
        eor.w   %d6,%d7
        bmi.s   3f
        cmp.l   %d5,%d4                 | same signs: inv1 >= inv2 iff X1 >= X2
        bge.s   4f
        bra.s   5f
3:      cmp.l   %d5,%d4
        ble.s   4f
5:      move.w  %d1,%d0                 | corner 2's surface is nearer
4:      lsr.w   #K-2,%d0
9:      moveq   #3,%d1
        cmp.w   %d1,%d0
        bls.s   6f
        move.w  %d1,%d0
6:      rts

| ---------------------------------------------------------------------------
| ensure: fill a corner's cache once a frame. a6 = cache entry, a1 = CIN
| entry, a4 = DCOL entry of corner 1, d6/d7 = offsets to this corner's
| DCOL/DROW entries. Uses d0-d5, a0, a1.
| cache: 0 stamp, 2 Da, 4 Da*256.l, 8 Flow_b.l, 12 Flow_e.l,
|        16 offP_b, 18 offG_b, 20 offP_e, 22 offG_e, 24 a*4, 26 a*2,
|        28 map index, 30 stride_b, 32 stride_e, 34 neighbour offset,
|        36 colour.b, 37 near.b, 38 face cache.l, 42 lo.l, 46 hi.l,
|        50 D[3], 56 pl
        .globl  ensure
ensure:                                 | region: corner_setup
        move.w  FRAME(%a5),%d0
        cmp.w   (%a6),%d0
        bne.s   1f
        rts
1:      move.w  %d0,(%a6)
        movea.l DROWP(%a5),%a0
        adda.w  %d7,%a0
        move.l  0(%a4,%d6.w),%d0        | D = Dcol + Drow, rounded to s1.14
        add.l   (%a0)+,%d0
        swap    %d0
        move.w  %d0,50(%a6)
        move.l  4(%a4,%d6.w),%d0
        add.l   (%a0)+,%d0
        swap    %d0
        move.w  %d0,52(%a6)
        move.l  8(%a4,%d6.w),%d0
        add.l   (%a0)+,%d0
        swap    %d0
        move.w  %d0,54(%a6)
        moveq   #0,%d0
        move.b  2(%a1),%d0              | face
        lsl.w   #5,%d0
        lea     facetab(%pc),%a0
        adda.w  %d0,%a0
        move.w  (%a0),%d1               | a*2
        move.w  %d1,26(%a6)
        move.w  6(%a0),24(%a6)          | a*4
        move.w  50(%a6,%d1.w),%d2       | Da
        move.w  %d2,2(%a6)
        move.w  %d2,%d0
        ext.l   %d0
        asl.l   #8,%d0
        move.l  %d0,4(%a6)
        moveq   #0,%d3
        move.b  9(%a1),%d3              | plane coordinate
        move.w  %d3,%d5
        lsl.w   #8,%d3
        sub.w   P(%a5,%d1.w),%d3        | pl
        move.w  %d3,56(%a6)
        lsl.w   #2,%d5
        move.w  8(%a0),%d0
        add.w   %d5,%d0
        move.w  %d0,16(%a6)             | offP_b
        move.w  12(%a0),%d0
        add.w   %d5,%d0
        move.w  %d0,20(%a6)             | offP_e
| axis b
        move.w  22(%a0),%d4
        moveq   #0,%d0
        move.b  0(%a1,%d4.w),%d0        | cell_b
        move.w  %d0,%d4
        lsl.w   #2,%d4
        add.w   10(%a0),%d4
        move.w  %d4,18(%a6)             | offG_b
        lsl.w   #8,%d0
        move.w  2(%a0),%d4              | b*2
        sub.w   P(%a5,%d4.w),%d0        | g_b
        move.w  %d0,-(%sp)              | keep for the face cache
        move.w  50(%a6,%d4.w),%d5
        muls.w  %d3,%d5                 | D_b*pl
        muls.w  %d2,%d0                 | Da*g_b
        sub.l   %d0,%d5
        move.l  %d5,8(%a6)
| axis e
        move.w  24(%a0),%d4
        moveq   #0,%d0
        move.b  0(%a1,%d4.w),%d0        | cell_e
        move.w  %d0,%d4
        lsl.w   #2,%d4
        add.w   14(%a0),%d4
        move.w  %d4,22(%a6)             | offG_e
        lsl.w   #8,%d0
        move.w  4(%a0),%d4              | e*2
        sub.w   P(%a5,%d4.w),%d0        | g_e
        move.w  %d0,-(%sp)
        move.w  50(%a6,%d4.w),%d5
        muls.w  %d3,%d5
        muls.w  %d2,%d0
        sub.l   %d0,%d5
        move.l  %d5,12(%a6)
| map index, strides, neighbour, colour, shade bounds
        moveq   #0,%d0
        move.b  6(%a1),%d0              | z
        lsl.w   #5,%d0
        or.b    5(%a1),%d0              | y
        lsl.w   #5,%d0
        or.b    4(%a1),%d0              | x
        move.w  %d0,28(%a6)
        move.l  16(%a0),30(%a6)         | stride_b, stride_e
        move.w  20(%a0),34(%a6)         | neighbour
        move.b  3(%a1),36(%a6)
        move.b  8(%a1),37(%a6)          | near
        moveq   #0,%d0
        move.b  7(%a1),%d0              | shade
        lsl.w   #2,%d0
        add.w   26(%a0),%d0             | face*36 + shade*4
        lea     THR(%a5),%a0
        adda.w  %d0,%a0
        move.l  4(%a0),42(%a6)          | lo = T[shade+1]
        move.l  (%a0),46(%a6)           | hi = T[shade]
| face cache: distance-squared terms for the shading test
        .globl  face_setup
face_setup:                             | region: face_setup
        movea.l #FCACHE,%a0
        move.w  10(%a1),%d0
        lsl.w   #5,%d0
        adda.w  %d0,%a0
        move.l  %a0,38(%a6)
        move.w  (%sp)+,%d4              | g_e
        move.w  (%sp)+,%d5              | g_b
        move.w  FRAME(%a5),%d0
        cmp.w   (%a0),%d0
        beq.s   1f
        move.w  %d0,(%a0)
        add.w   #128,%d5                | u_b = g_b + 0.5
        add.w   #128,%d4
        move.w  %d5,2(%a0)
        move.w  %d4,4(%a0)
        muls.w  %d3,%d3
        move.l  %d3,6(%a0)              | pl^2
        muls.w  %d5,%d5
        move.l  %d5,10(%a0)             | u_b^2
        muls.w  %d4,%d4
        move.l  %d4,14(%a0)             | u_e^2
1:      rts

| ---------------------------------------------------------------------------
| extent: from a corner along its side, where does its surface end?
| a6 = cache entry, SIGN = 0 walking towards +side, -1 walking back.
| Returns d0 = K-bit crossing, or NONE if the surface reaches the far corner.
        .globl  extent
extent:                                 | region: walk_setup
        lea     TT(%a5),%a1
        adda.w  SDOFF(%a5),%a1
        move.w  24(%a6),%d0
        add.w   SDS256(%a5),%d0
        lea     S256(%a5),%a0
        move.l  0(%a0,%d0.w),%d3        | side[a]*256
        tst.b   SIGN(%a5)
        beq.s   1f
        neg.l   %d3
1:      move.l  4(%a6),%d2              | Da*256
        movea.l 38(%a6),%a0             | face cache
        move.l  10(%a0),WSB+WSQ(%a5)    | distance terms of the start face
        move.l  14(%a0),WSE+WSQ(%a5)
        .irp    ax, B, E
        .ifc    \ax, B
        move.l  8(%a6),%d0              | F at the lower line
        move.w  18(%a6),%d6
        move.l  0(%a1,%d6.w),%d1
        move.w  16(%a6),%d6
        sub.l   0(%a1,%d6.w),%d1        | d = F1 - F2 at the lower line
        .else
        move.l  12(%a6),%d0
        move.w  22(%a6),%d6
        move.l  0(%a1,%d6.w),%d1
        move.w  20(%a6),%d6
        sub.l   0(%a1,%d6.w),%d1
        .endif
        tst.b   SIGN(%a5)
        beq.s   2f
        neg.l   %d1
2:
        .ifc    \ax, B
        FSLOT2  %d0, %d1, %d4
        cmp.w   #NONE,%d4
        .else
        FSLOT2  %d0, %d1, %d5
        cmp.w   #NONE,%d5
        .endif
        beq     3f
        | lower line crossed: walking down this axis
        move.l  %d0,WS\ax+WF(%a5)
        move.l  %d1,WS\ax+WD(%a5)
        move.l  %d2,WS\ax+WDF(%a5)
        move.l  %d3,%d6
        neg.l   %d6
        move.l  %d6,WS\ax+WDD(%a5)
        .ifc    \ax, B
        move.w  30(%a6),%d6
        move.w  2(%a0),%d7
        .else
        move.w  32(%a6),%d6
        move.w  4(%a0),%d7
        .endif
        neg.w   %d6
        neg.w   %d7
        bra     4f
3:      sub.l   %d2,%d0                 | try the upper line
        add.l   %d3,%d1
        .ifc    \ax, B
        FSLOT2  %d0, %d1, %d4
        cmp.w   #NONE,%d4
        .else
        FSLOT2  %d0, %d1, %d5
        cmp.w   #NONE,%d5
        .endif
        beq     5f                      | neither: no crossing on this axis
        move.l  %d0,WS\ax+WF(%a5)
        move.l  %d1,WS\ax+WD(%a5)
        move.l  %d2,%d6
        neg.l   %d6
        move.l  %d6,WS\ax+WDF(%a5)
        move.l  %d3,WS\ax+WDD(%a5)
        .ifc    \ax, B
        move.w  30(%a6),%d6
        move.w  2(%a0),%d7
        .else
        move.w  32(%a6),%d6
        move.w  4(%a0),%d7
        .endif
4:      move.w  %d6,WS\ax+WSTR(%a5)
        move.w  %d7,WS\ax+WW(%a5)
5:
        .endr
        tst.b   37(%a6)
        beq.s   6f
        move.w  %d4,%d0                 | close enough for seam lines: every
        cmp.w   %d5,%d0                 | block is its own surface, so stop
        bls.s   7f                      | at the first crossing
        move.w  %d5,%d0
7:      rts
6:      move.l  6(%a0),SQA(%a5)
        move.l  42(%a6),LO(%a5)
        move.l  46(%a6),HI(%a5)
        move.b  36(%a6),COL(%a5)
        move.w  34(%a6),NBR(%a5)
        movea.l #MAPB,%a0
        adda.w  28(%a6),%a0

        .globl  walk_loop
walk_loop:                              | region: stepping
        cmp.w   %d5,%d4
        bhi     wl_e
        cmp.w   #NONE,%d4
        beq     wl_reach
        lea     WSB(%a5),%a1
        .irp    ax, B, E
        .ifc    \ax, E
wl_e:   lea     WSE(%a5),%a1
        .endif
        move.l  (%a1),%d0
        add.l   WDF(%a1),%d0
        move.l  %d0,(%a1)
        move.l  WD(%a1),%d1
        add.l   WDD(%a1),%d1
        move.l  %d1,WD(%a1)
        adda.w  WSTR(%a1),%a0
        .globl  surf_\ax
surf_\ax:                               | region: surface_test
        move.b  (%a0),%d6
        cmp.b   COL(%a5),%d6
        bne     wl_stop_\ax             | empty, outside, or another colour
        move.w  NBR(%a5),%d6
        tst.b   0(%a0,%d6.w)
        bne     wl_stop_\ax             | the face is covered
        move.w  WW(%a1),%d6
        ext.l   %d6
        asl.l   #8,%d6
        add.l   %d6,%d6
        add.l   #0x10000,%d6
        add.l   %d6,WSQ(%a1)            | (u+1)^2 = u^2 + 2u + 1
        addi.w  #256,WW(%a1)
        move.l  WSB+WSQ(%a5),%d6
        add.l   WSE+WSQ(%a5),%d6
        add.l   SQA(%a5),%d6            | distance squared to the new face
        cmp.l   #25<<16,%d6
        blt     wl_stop_\ax             | close: seam lines, its own surface
        cmp.l   HI(%a5),%d6
        bgt     wl_stop_\ax             | brighter shade
        cmp.l   LO(%a5),%d6
        ble     wl_stop_\ax             | darker shade
        .globl  step_\ax
step_\ax:                               | region: stepping
        .ifc    \ax, B
        FSLOT2  %d0, %d1, %d4
        .else
        FSLOT2  %d0, %d1, %d5
        .endif
        bra     walk_loop
        .endr
wl_stop_B:
        moveq   #0,%d0
        move.w  %d4,%d0
        rts
wl_stop_E:
        moveq   #0,%d0
        move.w  %d5,%d0
        rts
wl_reach:
        moveq   #NONE,%d0
        rts

| per face: a*2, b*2, e*2, a*4, (b*3+a)*100, (a*3+b)*100, (e*3+a)*100,
| (a*3+e)*100, stride_b, stride_e, neighbour offset, CIN offset of cell_b,
| of cell_e, face*36 (THR), padding to 32 bytes
        .macro  FACE f
        .equ    fa, (\f>>1)
        .equ    fb, ((fa+1)%3)
        .equ    fe, ((fa+2)%3)
        .word   fa*2, fb*2, fe*2, fa*4
        .word   (fb*3+fa)*100, (fa*3+fb)*100, (fe*3+fa)*100, (fa*3+fe)*100
        .word   (1<<(5*fb)), (1<<(5*fe))
        .if     \f & 1
        .word   (1<<(5*fa))
        .else
        .word   -(1<<(5*fa))
        .endif
        .word   4+fb, 4+fe, \f*36, 0, 0
        .endm
        .even
facetab:
        FACE    0
        FACE    1
        FACE    2
        FACE    3
        FACE    4
        FACE    5
