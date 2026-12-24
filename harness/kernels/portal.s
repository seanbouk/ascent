| Portal renderer, sub-CPU stages, for whole-frame measurement. Checked bit
| for bit against harness/tools/portal.py.
|
|   fe_frame  front end: portal traversal from the camera's box; vertices
|             transformed once a frame (table adds) and projected with one
|             reciprocal (a divide) each; polygons clipped to a guard-band
|             frustum in camera space and to the portal window (convex) in
|             screen space; visible walls emitted front to back with a shade
|             and a surface id
|   be_frame  back end: polygons -> corner owners (first, nearest, polygon
|             covering each corner) and side crossings, stepping each edge
|             across the corner rows and columns with an exact integer DDA
|   t2_frame  tile emission; the split comes from a table on which corners
|             show the nearest surface
| Screen units: 1/16 pixel in the 288x192 render space.

        .equ    FP,     0x4000
        .equ    P,      0               | camera (s7.8)
        .equ    FRAME,  6
        .equ    RV,     8               | right, up, forward (s1.14)
        .equ    UV,     14
        .equ    FV,     20
        .equ    NBOX,   26
        .equ    NPOLY,  28
        .equ    VP,     32              | 4 vertex record pointers
        .equ    OCAND,  48
        .equ    OCOR,   50
        .equ    THR,    256
        .equ    F3A,    512             | 3D clip buffers: count.w, 16 x (x,y,z).l
        .equ    F3B,    768
        .equ    TR,     1024
        .equ    S2A,    2048            | 2D buffers: count.w, 16 x (X,Y).w
        .equ    S2B,    2176
        .equ    DS,     2304            | 16 longs
        .equ    XL,     2400            | 25 words
        .equ    XR,     2464
        .equ    CAND,   2560            | crossings: side.w, inside.w, slot.b, kind.b
        .equ    BEO,    4100            | back end: current polygon (word)
        .equ    BEP,    4102            | .l its record
        .equ    NCAND,  4106
        .equ    EDGEK,  4108
        .equ    YMIN,   4110
        .equ    YMAX,   4112
        .equ    TK,     4114
        .equ    TI,     4116
        .equ    TJ,     4118
        .equ    TCOR,   4120            | 4 longs
        .equ    ZNEAR,  209715

        .equ    BOXES,  0x8000          | 16 bytes: lo256[3], hi256[3], qstart, qcount
        .equ    QUADS,  0x8200          | 32 bytes, see portal_check.py
        .equ    VERTS,  0xB000          | x,y,z words
        .equ    VC,     0xC000          | vertex cache, 24 bytes
        .equ    POLYS,  0x10000         | 80 bytes: count.w, 16 verts, colour, shade, id.l, quad.w
        .equ    OWN,    0x14000         | corner owners (polygon + 1), words
        .equ    EH,     0x15000
        .equ    EV,     0x15400
        .equ    RECH,   0x15800         | recorded crossing per side, 0xff none
        .equ    RECV,   0x15C00
        .equ    NTA,    0x16000
        .equ    NTB,    0x16800
        .equ    LUT,    0x1F000
        .equ    PSIZE,  80
        .equ    PCOL,   66
        .equ    PSHADE, 67
        .equ    PID,    68
        .equ    PQUAD,  72
        .equ    MAXDEPTH, 12
        .equ    SOLID,  2040

        .text

| ===========================================================================
        .globl  fe_frame
fe_frame:                               | region: fe_setup
        lea     FP.w,%a5
        clr.w   NPOLY(%a5)
        lea     TR(%a5),%a0             | TR[vec][axis][c] = vec[axis]*(c*256 - p)
        lea     RV(%a5),%a1
        moveq   #2,%d5
2:      moveq   #0,%d2
3:      move.w  0(%a1,%d2.w),%d3
        move.w  P(%a5,%d2.w),%d0
        neg.w   %d0
        muls.w  %d3,%d0
        move.w  %d3,%d4
        ext.l   %d4
        asl.l   #8,%d4
        moveq   #24,%d7
4:      move.l  %d0,(%a0)+
        add.l   %d4,%d0
        dbra    %d7,4b
        addq.w  #2,%d2
        cmp.w   #6,%d2
        blt.s   3b
        addq.l  #6,%a1
        dbra    %d5,2b
| the camera's box
        movea.l #BOXES,%a0
        moveq   #0,%d0
5:      cmp.w   NBOX(%a5),%d0
        bge     9f                      | (outside every box: nothing to draw)
        moveq   #0,%d2
6:      move.w  P(%a5,%d2.w),%d1
        cmp.w   0(%a0,%d2.w),%d1
        blt.s   7f
        cmp.w   6(%a0,%d2.w),%d1
        bge.s   7f
        addq.w  #2,%d2
        cmp.w   #6,%d2
        blt.s   6b
        bra.s   8f
7:      lea     16(%a0),%a0
        addq.w  #1,%d0
        bra.s   5b
| no window at the root: the back end clips to the grid itself
8:      suba.l  %a0,%a0
        moveq   #0,%d1
        bsr     boxr
9:      rts

| ---------------------------------------------------------------------------
| boxr: draw box d0 inside window a0 at depth d1, then recurse through its
| portals. Stack frame: 0 box.w, 2 depth.w, 4 win.l, 8 quad.l, 12 left.w,
| 14 child window (66 bytes).
        .equ    BFR,    80
        .globl  boxr
boxr:                                   | region: fe_traverse
        lea     -BFR(%sp),%sp
        move.w  %d0,(%sp)
        move.w  %d1,2(%sp)
        move.l  %a0,4(%sp)
        lsl.w   #4,%d0
        movea.l #BOXES,%a1
        adda.w  %d0,%a1
        move.w  12(%a1),%d0             | first quad
        lsl.w   #5,%d0
        movea.l #QUADS,%a2
        adda.w  %d0,%a2
        move.l  %a2,8(%sp)
        move.w  14(%a1),12(%sp)
| walls
        bra     2f
1:      movea.l 8(%sp),%a1
        tst.b   (%a1)
        bne.s   3f                      | a portal: later
        bsr     facing
        bne.s   3f
        move.w  NPOLY(%a5),%d0
        mulu.w  #PSIZE,%d0
        movea.l #POLYS,%a2
        adda.l  %d0,%a2
        movea.l 4(%sp),%a0
        move.l  %a2,-(%sp)
        bsr     screen_poly
        movea.l (%sp)+,%a2
        cmp.w   #3,(%a2)
        blt.s   3f
        movea.l 8(%sp),%a1
        bsr     shade_id                | header into the polygon at a2
        addq.w  #1,NPOLY(%a5)
3:      addi.l  #32,8(%sp)
2:      subq.w  #1,12(%sp)
        bpl.s   1b
| portals
        cmp.w   #MAXDEPTH,2(%sp)
        bge     9f
        move.w  (%sp),%d0
        lsl.w   #4,%d0
        movea.l #BOXES,%a1
        adda.w  %d0,%a1
        move.w  12(%a1),%d0
        lsl.w   #5,%d0
        movea.l #QUADS,%a2
        adda.w  %d0,%a2
        move.l  %a2,8(%sp)
        move.w  14(%a1),12(%sp)
        bra     5f
4:      movea.l 8(%sp),%a1
        tst.b   (%a1)
        beq.s   6f                      | a wall
        bsr     facing
        bne.s   6f
        movea.l 4(%sp),%a0
        lea     14(%sp),%a2
        bsr     screen_poly
        cmp.w   #3,14(%sp)
        blt.s   6f
        movea.l 8(%sp),%a1
        move.w  24(%a1),%d0             | the box beyond
        move.w  2(%sp),%d1
        addq.w  #1,%d1
        lea     14(%sp),%a0
        bsr     boxr
6:      addi.l  #32,8(%sp)
5:      subq.w  #1,12(%sp)
        bpl.s   4b
9:      lea     BFR(%sp),%sp
        rts

| facing: quad a1 faces the camera? Z set if yes. (P[a] - plane*256)*normal > 0
facing:
        move.w  6(%a1),%d0              | a*2
        move.w  P(%a5,%d0.w),%d1
        sub.w   4(%a1),%d1
        tst.b   2(%a1)
        bmi.s   1f
        tst.w   %d1
        bgt.s   8f
        bra.s   9f
1:      tst.w   %d1
        blt.s   8f
9:      moveq   #1,%d0                  | Z = 0
        rts
8:      moveq   #0,%d0                  | Z = 1
        rts

| ---------------------------------------------------------------------------
| screen_poly: quad a1 inside window a0 -> polygon at a2 (count.w, verts)
        .globl  screen_poly
screen_poly:                            | region: fe_quad
        movem.l %a0/%a2,-(%sp)
        moveq   #0,%d4                  | OR of outcodes
        moveq   #-1,%d5                 | AND
        lea     VP(%a5),%a3
        moveq   #3,%d6
1:      move.w  16(%a1),%d0
        addq.l  #2,%a1
        movem.l %d4-%d6/%a1/%a3,-(%sp)
        bsr     vtx                     | -> a0 = vertex record
        movem.l (%sp)+,%d4-%d6/%a1/%a3
        move.l  %a0,(%a3)+
        move.w  2(%a0),%d0
        or.w    %d0,%d4
        and.w   %d0,%d5
        dbra    %d6,1b
        subq.l  #8,%a1
        tst.w   %d5
        bne     90f                     | all outside one plane: culled
        tst.w   %d4
        bne.s   2f
| all inside: the cached projections
        lea     S2A(%a5),%a2
        move.w  #4,(%a2)+
        lea     VP(%a5),%a3
        moveq   #3,%d6
3:      movea.l (%a3)+,%a0
        move.l  4(%a0),(%a2)+
        dbra    %d6,3b
        bra     5f
| some outside: clip in camera space, then project
2:      move.w  %d4,OCOR(%a5)           | planes some vertex is outside
        lea     F3A(%a5),%a2
        move.w  #4,(%a2)+
        lea     VP(%a5),%a3
        moveq   #3,%d6
4:      movea.l (%a3)+,%a0
        move.l  8(%a0),(%a2)+
        move.l  12(%a0),(%a2)+
        move.l  16(%a0),(%a2)+
        dbra    %d6,4b
        bsr     frustum                 | F3A -> F3A, count < 3 if empty
        lea     F3A(%a5),%a0
        move.w  (%a0)+,%d6
        cmp.w   #3,%d6
        blt     90f
        lea     S2A(%a5),%a2
        move.w  %d6,(%a2)+
        subq.w  #1,%d6
6:      movem.l (%a0)+,%d0-%d2
        movem.l %d6/%a0/%a2,-(%sp)
        bsr     project
        movem.l (%sp)+,%d6/%a0/%a2
        move.w  %d0,(%a2)+
        move.w  %d1,(%a2)+
        dbra    %d6,6b
5:      movem.l (%sp)+,%a0/%a2
        cmpa.w  #0,%a0
        bne     wclip                   | S2A clipped by window a0 -> a2
| the root: drop it if wholly off screen, else as it is
        lea     S2A(%a5),%a1
        move.w  (%a1)+,%d7
        subq.w  #1,%d7
        move.w  #32767,%d0              | min x, max x, min y, max y
        move.w  #-32768,%d1
        move.w  %d0,%d2
        move.w  %d1,%d3
7:      move.w  (%a1)+,%d4
        cmp.w   %d0,%d4
        bge.s   71f
        move.w  %d4,%d0
71:     cmp.w   %d1,%d4
        ble.s   72f
        move.w  %d4,%d1
72:     move.w  (%a1)+,%d4
        cmp.w   %d2,%d4
        bge.s   73f
        move.w  %d4,%d2
73:     cmp.w   %d3,%d4
        ble.s   74f
        move.w  %d4,%d3
74:     dbra    %d7,7b
        cmp.w   #-64,%d1
        blt.s   91f
        cmp.w   #4672,%d0
        bgt.s   91f
        cmp.w   #-64,%d3
        blt.s   91f
        cmp.w   #3136,%d2
        bgt.s   91f
        lea     S2A(%a5),%a1
        move.w  (%a1)+,%d0
        move.w  %d0,(%a2)+
        subq.w  #1,%d0
75:     move.l  (%a1)+,(%a2)+
        dbra    %d0,75b
        rts
91:     clr.w   (%a2)
        rts
90:     movem.l (%sp)+,%a0/%a2
        clr.w   (%a2)
        rts

| vtx: vertex d0 -> a0 = its record (stamp, outcode, X, Y, xc, yc, zc),
| computed once a frame
        .globl  vtx
vtx:                                    | region: fe_vertex
        move.w  %d0,%d1
        mulu.w  #24,%d1
        movea.l #VC,%a0
        adda.l  %d1,%a0
        move.w  FRAME(%a5),%d1
        cmp.w   (%a0),%d1
        bne.s   1f
        rts
1:      move.w  %d1,(%a0)
        mulu.w  #6,%d0
        movea.l #VERTS,%a1
        adda.l  %d0,%a1
        lea     TR(%a5),%a2
        move.w  (%a1)+,%d0
        lsl.w   #2,%d0
        lea     0(%a2,%d0.w),%a3
        move.l  (%a3),%d3
        move.l  300(%a3),%d4
        move.l  600(%a3),%d5
        move.w  (%a1)+,%d0
        lsl.w   #2,%d0
        lea     100(%a2,%d0.w),%a3
        add.l   (%a3),%d3
        add.l   300(%a3),%d4
        add.l   600(%a3),%d5
        move.w  (%a1)+,%d0
        lsl.w   #2,%d0
        lea     TR+200(%a5),%a3
        adda.w  %d0,%a3
        add.l   (%a3),%d3
        add.l   300(%a3),%d4
        add.l   600(%a3),%d5
        movem.l %d3-%d5,8(%a0)
| outcode: 1 near, 2 x > 4z, 4 -x > 4z, 8 y > 4z, 16 -y > 4z
        moveq   #0,%d6
        cmp.l   #ZNEAR,%d5
        bge.s   2f
        moveq   #1,%d6
2:      move.l  %d5,%d7
        add.l   %d7,%d7
        add.l   %d7,%d7                 | guard band 4z
        cmp.l   %d7,%d3
        ble.s   3f
        addq.w  #2,%d6
3:      move.l  %d3,%d0
        neg.l   %d0
        cmp.l   %d7,%d0
        ble.s   4f
        addq.w  #4,%d6
4:      cmp.l   %d7,%d4
        ble.s   5f
        addq.w  #8,%d6
5:      move.l  %d4,%d0
        neg.l   %d0
        cmp.l   %d7,%d0
        ble.s   6f
        add.w   #16,%d6
6:      move.w  %d6,2(%a0)
        bne.s   7f
        move.l  %d3,%d0
        move.l  %d4,%d1
        move.l  %d5,%d2
        move.l  %a0,-(%sp)
        bsr     project
        movea.l (%sp)+,%a0
        move.w  %d0,4(%a0)
        move.w  %d1,6(%a0)
7:      rts

| project: camera point (d0 x, d1 y, d2 z) -> d0 X, d1 Y (1/16 px).
| One reciprocal: normalise z to 15 bits, 2^30-1 divided by it.
        .globl  project
project:                                | region: fe_project
        asr.l   #8,%d2                  | m = z >> 8
        moveq   #0,%d3                  | n
1:      cmp.l   #32768,%d2
        blt.s   2f
        asr.l   #1,%d2
        addq.w  #1,%d3
        bra.s   1b
2:      cmp.l   #16384,%d2
        bge.s   3f
        add.l   %d2,%d2
        subq.w  #1,%d3
        bra.s   2b
3:      move.l  #0x3fffffff,%d4
        divu.w  %d2,%d4                 | recip (16 bits)
        add.w   #14,%d3                 | shift
        bsr.s   roff
        add.w   #2304,%d0
        move.w  %d0,%d5
        move.l  %d1,%d0
        bsr.s   roff
        neg.w   %d0
        add.w   #1536,%d0
        move.w  %d0,%d1
        move.w  %d5,%d0
        rts
| roff: d0 = camera coordinate -> d0.w = offset; d4 recip, d3 shift
roff:   move.l  %d0,%d6
        bpl.s   1f
        neg.l   %d0
1:      moveq   #14,%d7
        lsr.l   %d7,%d0                 | t = |c| >> 14
        mulu.w  #2432,%d0
        moveq   #10,%d7
        lsr.l   %d7,%d0                 | u
        mulu.w  %d4,%d0
        lsr.l   %d3,%d0
        tst.l   %d6
        bpl.s   2f
        neg.w   %d0
2:      rts

| frac15: d0 = dp, d1 = dq -> d0 = |dp| / |dp - dq| as 15 bits (each
| shifted down until the denominator fits 15 bits)
frac15:
        move.l  %d0,%d2
        sub.l   %d1,%d2
        bpl.s   1f
        neg.l   %d2                     | den
1:      tst.l   %d0
        bpl.s   2f
        neg.l   %d0                     | num
2:      cmp.l   #32768,%d2
        blt.s   3f
        lsr.l   #1,%d0
        lsr.l   #1,%d2
        bra.s   2b
3:      tst.w   %d2
        bne.s   4f
        moveq   #1,%d2
4:      moveq   #15,%d3
        lsl.l   %d3,%d0
        divu.w  %d2,%d0
        bvs.s   5f
        andi.l  #0xffff,%d0
        cmp.l   #32767,%d0
        ble.s   6f
5:      move.l  #32767,%d0
6:      rts

| mul15: d0 = (d0 * d1) >> 15, d0 signed 32 bits, d1 = t (0..32767),
| floored as Python does. Uses d2-d4.
mul15:
        move.l  %d0,%d4                 | sign
        bpl.s   1f
        neg.l   %d0
1:      move.l  %d0,%d2
        swap    %d2                     | hi
        mulu.w  %d1,%d2
        add.l   %d2,%d2                 | hi*t*2
        mulu.w  %d1,%d0                 | lo*t
        move.l  %d0,%d3
        andi.l  #0x7fff,%d3             | remainder
        moveq   #15,%d1
        lsr.l   %d1,%d0
        add.l   %d2,%d0
        tst.l   %d4
        bpl.s   2f
        neg.l   %d0
        tst.l   %d3
        beq.s   2f
        subq.l  #1,%d0
2:      rts

| frustum: Sutherland-Hodgman of F3A against near and the four guard planes
        .globl  frustum
frustum:                                | region: fe_frustum
        moveq   #0,%d7                  | plane
1:      btst    %d7,OCOR+1(%a5)
        beq.s   3f                      | every vertex inside this plane: nothing to do
        move.w  %d7,-(%sp)
        lea     F3A(%a5),%a0
        lea     F3B(%a5),%a1
        bsr     fplane
        lea     F3B(%a5),%a0
        lea     F3A(%a5),%a1            | copy back
        move.w  (%a0)+,%d0
        move.w  %d0,(%a1)+
        cmp.w   #3,%d0
        blt.s   9f
        mulu.w  #3,%d0
        subq.w  #1,%d0
2:      move.l  (%a0)+,(%a1)+
        dbra    %d0,2b
        move.w  (%sp)+,%d7
3:      addq.w  #1,%d7
        cmp.w   #5,%d7
        blt.s   1b
        rts
9:      move.w  (%sp)+,%d7
        rts

| fdist: plane d7 for point (a2) -> d0
fdist:  move.l  8(%a2),%d0              | z
        tst.w   %d7
        bne.s   1f
        sub.l   #ZNEAR,%d0
        rts
1:      add.l   %d0,%d0
        add.l   %d0,%d0                 | 4z
        cmp.w   #1,%d7
        bne.s   2f
        sub.l   (%a2),%d0
        rts
2:      cmp.w   #2,%d7
        bne.s   3f
        add.l   (%a2),%d0
        rts
3:      cmp.w   #3,%d7
        bne.s   4f
        sub.l   4(%a2),%d0
        rts
4:      add.l   4(%a2),%d0
        rts

| fplane: clip list a0 against plane d7 into list a1
fplane:
        move.w  (%a0)+,%d6              | count
        movea.l %a1,%a4
        clr.w   (%a1)+
        moveq   #0,%d5                  | index
1:      cmp.w   %d6,%d5
        bge     9f
        move.w  %d5,%d0
        mulu.w  #12,%d0
        lea     0(%a0,%d0.w),%a2        | p
        move.w  %d5,%d0
        addq.w  #1,%d0
        cmp.w   %d6,%d0
        blt.s   2f
        moveq   #0,%d0
2:      mulu.w  #12,%d0
        lea     0(%a0,%d0.w),%a3        | q
        bsr     fdist
        move.l  %d0,-(%sp)              | dp
        exg     %a2,%a3
        bsr     fdist
        exg     %a2,%a3
        move.l  %d0,%d1                 | dq
        move.l  (%sp)+,%d0
        tst.l   %d0
        bmi.s   3f
        move.l  (%a2),(%a1)+            | p is inside
        move.l  4(%a2),(%a1)+
        move.l  8(%a2),(%a1)+
        addq.w  #1,(%a4)
        tst.l   %d1
        bpl.s   8f
        bra.s   4f
3:      tst.l   %d1
        bmi.s   8f
4:      movem.l %d5-%d7/%a0/%a4,-(%sp)  | crossing: p + (q - p) * t
        bsr     frac15
        move.w  %d0,%d5
        moveq   #2,%d6
5:      move.l  (%a3)+,%d0
        sub.l   (%a2),%d0
        move.w  %d5,%d1
        ext.l   %d1
        bsr     mul15
        add.l   (%a2)+,%d0
        move.l  %d0,(%a1)+
        dbra    %d6,5b
        movem.l (%sp)+,%d5-%d7/%a0/%a4
        addq.w  #1,(%a4)
8:      addq.w  #1,%d5
        bra     1b
9:      rts

| ---------------------------------------------------------------------------
| wclip: S2A clipped by the convex window a0 (clockwise) -> a2
        .globl  wclip
wclip:                                  | region: fe_window
        move.l  %a2,-(%sp)
        move.w  (%a0)+,%d7              | window edges
        moveq   #0,%d6                  | edge index
1:      cmp.w   %d7,%d6
        bge     8f
        movem.l %d6-%d7/%a0,-(%sp)
        move.w  %d6,%d0
        lsl.w   #2,%d0
        move.l  0(%a0,%d0.w),%d4        | a = (ax, ay)
        addq.w  #1,%d6
        cmp.w   %d7,%d6
        blt.s   2f
        moveq   #0,%d6
2:      lsl.w   #2,%d6
        move.l  0(%a0,%d6.w),%d5        | b
| distances of every point: (bx-ax)*(py-ay) - (by-ay)*(px-ax)
        move.l  %d5,%d0
        swap    %d0
        move.l  %d4,%d1
        swap    %d1
        sub.w   %d1,%d0                 | ex = bx - ax
        move.w  %d5,%d2
        sub.w   %d4,%d2                 | ey = by - ay
        lea     S2A(%a5),%a1
        move.w  (%a1)+,%d3              | points
        lea     DS(%a5),%a3
        moveq   #0,%d6                  | count inside
        movea.w %d3,%a4
        subq.w  #1,%d3
3:      move.w  (%a1)+,%d1              | px
        swap    %d4
        sub.w   %d4,%d1                 | px - ax
        swap    %d4
        muls.w  %d2,%d1                 | ey*(px-ax)
        move.w  (%a1)+,%d5
        sub.w   %d4,%d5                 | py - ay
        muls.w  %d0,%d5                 | ex*(py-ay)
        sub.l   %d1,%d5
        move.l  %d5,(%a3)+
        bmi.s   4f
        addq.w  #1,%d6
4:      dbra    %d3,3b
        cmp.w   %a4,%d6
        beq.s   7f                      | all inside: this edge clips nothing
        tst.w   %d6
        beq     9f                      | all outside: empty
        bsr     wedge                   | S2A -> S2A against this edge
        lea     S2A(%a5),%a1
        cmp.w   #3,(%a1)
        blt     9f
7:      movem.l (%sp)+,%d6-%d7/%a0
        addq.w  #1,%d6
        bra     1b
8:      movea.l (%sp)+,%a2              | copy S2A out
        lea     S2A(%a5),%a1
        move.w  (%a1)+,%d0
        move.w  %d0,(%a2)+
        subq.w  #1,%d0
5:      move.l  (%a1)+,(%a2)+
        dbra    %d0,5b
        rts
9:      movem.l (%sp)+,%d6-%d7/%a0
        movea.l (%sp)+,%a2
        clr.w   (%a2)
        rts

| wedge: S2A against the edge whose point distances are in DS -> S2A
wedge:
        lea     S2A(%a5),%a0
        lea     S2B(%a5),%a1
        movea.l %a1,%a4
        move.w  (%a0)+,%d6
        clr.w   (%a1)+
        lea     DS(%a5),%a3
        moveq   #0,%d5
1:      cmp.w   %d6,%d5
        bge     9f
        move.w  %d5,%d0
        lsl.w   #2,%d0
        lea     0(%a0,%d0.w),%a2        | p
        move.l  0(%a3,%d0.w),%d0        | dp
        move.w  %d5,%d1
        addq.w  #1,%d1
        cmp.w   %d6,%d1
        blt.s   2f
        moveq   #0,%d1
2:      lsl.w   #2,%d1
        move.l  0(%a0,%d1.w),%d4        | q
        move.l  0(%a3,%d1.w),%d1        | dq
        tst.l   %d0
        bmi.s   3f
        move.l  (%a2),(%a1)+
        addq.w  #1,(%a4)
        tst.l   %d1
        bpl.s   8f
        bra.s   4f
3:      tst.l   %d1
        bmi.s   8f
4:      movem.l %d4-%d6/%a0/%a3-%a4,-(%sp)
        bsr     frac15                  | t
        movem.l (%sp)+,%d4-%d6/%a0/%a3-%a4
        move.l  %d4,%d1
        swap    %d1
        sub.w   (%a2),%d1               | qx - px
        muls.w  %d0,%d1
        moveq   #15,%d2
        asr.l   %d2,%d1
        add.w   (%a2),%d1
        move.w  %d1,(%a1)+
        move.w  %d4,%d1
        sub.w   2(%a2),%d1              | qy - py
        muls.w  %d0,%d1
        asr.l   %d2,%d1
        add.w   2(%a2),%d1
        move.w  %d1,(%a1)+
        addq.w  #1,(%a4)
8:      addq.w  #1,%d5
        bra     1b
9:      lea     S2B(%a5),%a0            | back into S2A
        lea     S2A(%a5),%a1
        move.w  (%a0)+,%d0
        move.w  %d0,(%a1)+
        beq.s   11f
        subq.w  #1,%d0
10:     move.l  (%a0)+,(%a1)+
        dbra    %d0,10b
11:     rts

| ---------------------------------------------------------------------------
| shade_id: polygon a2 of quad a1: colour, shade (distance to the quad's
| centre against THR) and surface id
        .globl  shade_id
shade_id:                               | region: fe_shade
        move.b  3(%a1),PCOL(%a2)
        move.w  26(%a1),PQUAD(%a2)
        move.w  6(%a1),%d0
        move.w  P(%a5,%d0.w),%d1
        neg.w   %d1
        add.w   4(%a1),%d1              | pl
        move.w  8(%a1),%d0
        move.w  12(%a1),%d2
        sub.w   P(%a5,%d0.w),%d2        | cu
        move.w  10(%a1),%d0
        move.w  14(%a1),%d3
        sub.w   P(%a5,%d0.w),%d3        | cv
        muls.w  %d1,%d1
        muls.w  %d2,%d2
        muls.w  %d3,%d3
        add.l   %d2,%d1
        add.l   %d3,%d1                 | d2
        moveq   #0,%d0
        move.b  1(%a1),%d0              | face
        mulu.w  #36,%d0
        lea     THR(%a5),%a3
        adda.w  %d0,%a3
        moveq   #0,%d5
        moveq   #1,%d6
2:      move.w  %d6,%d0
        lsl.w   #2,%d0
        cmp.l   0(%a3,%d0.w),%d1
        bgt.s   3f
        addq.w  #1,%d5
        addq.w  #1,%d6
        cmp.w   #8,%d6
        blt.s   2b
3:      move.b  %d5,PSHADE(%a2)
        cmp.l   #25<<16,%d1
        bge.s   4f
        moveq   #0,%d0                  | near: its own surface
        move.w  26(%a1),%d0
        bset    #30,%d0
        move.l  %d0,PID(%a2)
        rts
4:      moveq   #0,%d0                  | far: face, plane, shade, colour
        move.b  1(%a1),%d0
        swap    %d0
        move.b  28(%a1),%d0
        lsl.w   #8,%d0
        lsl.w   #2,%d5
        or.w    %d5,%d0
        moveq   #0,%d1
        move.b  3(%a1),%d1
        subq.w  #1,%d1
        or.w    %d1,%d0
        bset    #31,%d0
        move.l  %d0,PID(%a2)
        rts

| ===========================================================================
| be_frame: polygons (front to back) -> corner owners, side crossings
        .globl  be_frame
be_frame:                               | region: be_setup
        lea     FP.w,%a5
        movea.l #OWN,%a0
        move.w  #37*25-1,%d7
1:      clr.w   (%a0)+
        dbra    %d7,1b
        movea.l #RECH,%a0
        moveq   #-1,%d0
        move.w  #0x800/4-1,%d7          | RECH and RECV
2:      move.l  %d0,(%a0)+
        dbra    %d7,2b
        clr.w   BEO(%a5)
        bra     bnext
bpoly:  move.w  BEO(%a5),%d0
        mulu.w  #PSIZE,%d0
        add.l   #POLYS,%d0
        move.l  %d0,BEP(%a5)
        clr.w   NCAND(%a5)
        lea     XL(%a5),%a0             | no rows yet
        move.w  #0x8000,%d0
        moveq   #24,%d7
3:      move.w  %d0,(%a0)+
        move.w  %d0,XR-XL-2(%a0)
        dbra    %d7,3b
        clr.w   EDGEK(%a5)
bedge:  movea.l BEP(%a5),%a0
        move.w  EDGEK(%a5),%d0
        cmp.w   (%a0),%d0
        bge     bfill
        move.w  %d0,%d1
        addq.w  #1,%d1
        cmp.w   (%a0),%d1
        blt.s   4f
        moveq   #0,%d1
4:      lsl.w   #2,%d0
        lsl.w   #2,%d1
        movem.w 2(%a0,%d0.w),%d2-%d3    | x1, y1
        movem.w 2(%a0,%d1.w),%d4-%d5    | x2, y2
        movem.w %d2-%d5,-(%sp)
        bsr     brows
        movem.w (%sp)+,%d2-%d5
        bsr     bcols
        addq.w  #1,EDGEK(%a5)
        bra     bedge

| brows: edge (d2,d3) -> (d4,d5): x at each corner row, for the spans and
| the horizontal sides. Exact floor DDA: one divide to start, one for the
| step, then adds.
        .globl  brows
brows:                                  | region: be_rows
        cmp.w   %d3,%d5
        beq     9f                      | flat
        sgt     %d7                     | going down: a right edge
        bgt.s   1f
        exg     %d2,%d4                 | top first
        exg     %d3,%d5
1:      move.w  %d4,%d6
        sub.w   %d2,%d6                 | dx
        sub.w   %d3,%d5                 | dy (> 0); bottom y = d3 + d5
        move.w  %d3,%d0
        add.w   #127,%d0
        asr.w   #7,%d0                  | j
        bpl.s   10f
        moveq   #0,%d0
10:
        move.w  %d0,%d1
        lsl.w   #7,%d1                  | Y
        move.w  %d3,%d4
        add.w   %d5,%d4                 | yb
        cmp.w   %d4,%d1
        bge     9f
        movea.w %d4,%a3                 | yb
        move.w  %d1,%d4
        sub.w   %d3,%d4                 | Y - yt
        muls.w  %d6,%d4
        divs.w  %d5,%d4
        move.l  %d4,%d3
        swap    %d3                     | remainder
        tst.w   %d3
        bpl.s   2f
        subq.w  #1,%d4                  | floor
        add.w   %d5,%d3
2:      add.w   %d2,%d4                 | x
        movea.w %d4,%a1
        movea.w %d3,%a2                 | err
        moveq   #0,%d2                  | step (only needed if dy >= 128)
        moveq   #0,%d3
        cmp.w   #128,%d5
        blt.s   3f
        move.w  %d6,%d2
        ext.l   %d2
        asl.l   #7,%d2
        divs.w  %d5,%d2
        move.l  %d2,%d3
        swap    %d3
        tst.w   %d3
        bpl.s   3f
        subq.w  #1,%d2
        add.w   %d5,%d3
3:      cmp.w   #24,%d0
        bgt     9f
| row j (d0), x (a1)
        move.w  %a1,%d4
        move.w  %d0,%d6
        add.w   %d6,%d6
        lea     XL(%a5),%a4
        tst.b   %d7
        beq.s   4f
        move.w  %d4,XR-XL(%a4,%d6.w)
        bra.s   5f
4:      move.w  %d4,0(%a4,%d6.w)
5:      cmp.w   #1,%d4
        blt.s   6f
        cmp.w   #4608,%d4
        bgt.s   6f
        move.w  %d4,%d6
        subq.w  #1,%d6
        asr.w   #7,%d6                  | i
        cmp.w   #35,%d6
        bgt.s   6f
        movem.l %d0-%d3,-(%sp)
        move.w  %d0,%d1
        mulu.w  #37,%d1
        add.w   %d6,%d1                 | side k
        move.w  %d1,%d2
        tst.b   %d7
        bne.s   7f
        addq.w  #1,%d2                  | left edge: the corner to the right is inside
7:      lsl.w   #7,%d6
        sub.w   %d6,%d4
        asr.w   #5,%d4
        cmp.w   #3,%d4
        ble.s   8f
        moveq   #3,%d4
8:      moveq   #0,%d3                  | kind 0: horizontal side
        bsr     addcand
        movem.l (%sp)+,%d0-%d3
6:      addq.w  #1,%d0                  | next row
        add.w   #128,%d1
        cmp.w   %a3,%d1
        bge.s   9f
        adda.w  %d2,%a1
        adda.w  %d3,%a2
        cmpa.w  %d5,%a2
        blt     3b
        addq.w  #1,%a1
        suba.w  %d5,%a2
        bra     3b
9:      rts

| bcols: the same across the corner columns, for the vertical sides
        .globl  bcols
bcols:                                  | region: be_cols
        cmp.w   %d2,%d4
        beq     9f
        sgt     %d7                     | going right: a top edge
        bgt.s   1f
        exg     %d2,%d4
        exg     %d3,%d5
1:      move.w  %d5,%d6
        sub.w   %d3,%d6                 | dy
        sub.w   %d2,%d4                 | dx (> 0)
        move.w  %d2,%d0
        add.w   #127,%d0
        asr.w   #7,%d0                  | i
        bpl.s   10f
        moveq   #0,%d0
10:
        move.w  %d0,%d1
        lsl.w   #7,%d1                  | X
        move.w  %d2,%d5
        add.w   %d4,%d5                 | xb
        cmp.w   %d5,%d1
        bge     9f
        movea.w %d5,%a3
        move.w  %d1,%d5
        sub.w   %d2,%d5
        muls.w  %d6,%d5
        divs.w  %d4,%d5
        move.l  %d5,%d2
        swap    %d2
        tst.w   %d2
        bpl.s   2f
        subq.w  #1,%d5
        add.w   %d4,%d2
2:      add.w   %d3,%d5                 | y
        movea.w %d5,%a1
        movea.w %d2,%a2
        moveq   #0,%d2
        moveq   #0,%d3
        cmp.w   #128,%d4
        blt.s   3f
        move.w  %d6,%d2
        ext.l   %d2
        asl.l   #7,%d2
        divs.w  %d4,%d2
        move.l  %d2,%d3
        swap    %d3
        tst.w   %d3
        bpl.s   3f
        subq.w  #1,%d2
        add.w   %d4,%d3
3:      cmp.w   #36,%d0
        bgt     9f
        move.w  %a1,%d5
        cmp.w   #1,%d5
        blt.s   6f
        cmp.w   #3072,%d5
        bgt.s   6f
        move.w  %d5,%d6
        subq.w  #1,%d6
        asr.w   #7,%d6                  | j
        cmp.w   #23,%d6
        bgt.s   6f
        movem.l %d0-%d4,-(%sp)
        move.w  %d6,%d1
        mulu.w  #37,%d1
        add.w   %d0,%d1                 | side k
        move.w  %d1,%d2
        tst.b   %d7
        beq.s   7f
        add.w   #37,%d2                 | top edge: the corner below is inside
7:      lsl.w   #7,%d6
        sub.w   %d6,%d5
        asr.w   #5,%d5
        cmp.w   #3,%d5
        ble.s   8f
        moveq   #3,%d5
8:      move.w  %d5,%d4
        moveq   #1,%d3                  | kind 1: vertical side
        bsr     addcand
        movem.l (%sp)+,%d0-%d4
6:      addq.w  #1,%d0
        add.w   #128,%d1
        cmp.w   %a3,%d1
        bge.s   9f
        adda.w  %d2,%a1
        adda.w  %d3,%a2
        cmpa.w  %d4,%a2
        blt     3b
        addq.w  #1,%a1
        suba.w  %d4,%a2
        bra     3b
9:      rts

| addcand: side d1, inside corner d2, slot d4, kind d3
addcand:
        move.w  NCAND(%a5),%d6
        addq.w  #1,NCAND(%a5)
        mulu.w  #6,%d6
        lea     CAND(%a5),%a0
        adda.w  %d6,%a0
        move.w  %d1,(%a0)+
        move.w  %d2,(%a0)+
        move.b  %d4,(%a0)+
        move.b  %d3,(%a0)
        rts

| bfill: corners inside the polygon's row spans, if nobody owns them yet;
| then its crossings whose inside corner it owns
        .globl  bfill
bfill:                                  | region: be_fill
        move.w  BEO(%a5),%d5
        addq.w  #1,%d5                  | owner value
        moveq   #0,%d0                  | row
1:      move.w  %d0,%d1
        add.w   %d1,%d1
        lea     XL(%a5),%a4
        move.w  0(%a4,%d1.w),%d2
        cmp.w   #-32768,%d2
        beq.s   5f
        move.w  XR-XL(%a4,%d1.w),%d3
        cmp.w   #-32768,%d3
        beq.s   5f
        add.w   #127,%d2
        asr.w   #7,%d2                  | i0
        bpl.s   2f
        moveq   #0,%d2
2:      add.w   #127,%d3
        asr.w   #7,%d3
        subq.w  #1,%d3                  | i1
        cmp.w   #36,%d3
        ble.s   3f
        moveq   #36,%d3
3:      sub.w   %d2,%d3
        bmi.s   5f
        move.w  %d0,%d4
        mulu.w  #37,%d4
        add.w   %d2,%d4
        add.w   %d4,%d4
        movea.l #OWN,%a0
        adda.w  %d4,%a0
4:      tst.w   (%a0)+
        bne.s   6f
        move.w  %d5,-2(%a0)
6:      dbra    %d3,4b
5:      addq.w  #1,%d0
        cmp.w   #24,%d0
        ble.s   1b
| crossings
        lea     CAND(%a5),%a1
        move.w  NCAND(%a5),%d7
        bra.s   9f
7:      move.w  (%a1)+,%d0              | side
        move.w  (%a1)+,%d1              | inside corner
        move.b  (%a1)+,%d2              | slot
        move.b  (%a1)+,%d3              | kind
        add.w   %d1,%d1
        movea.l #OWN,%a0
        cmp.w   0(%a0,%d1.w),%d5
        bne.s   9f
        movea.l #RECH,%a0
        tst.b   %d3
        beq.s   8f
        movea.l #RECV,%a0
8:      cmp.b   #0xff,0(%a0,%d0.w)
        bne.s   9f
        move.b  %d2,0(%a0,%d0.w)
9:      dbra    %d7,7b
        addq.w  #1,BEO(%a5)
bnext:  move.w  BEO(%a5),%d0
        cmp.w   NPOLY(%a5),%d0
        blt     bpoly
| every side: owners differ -> the recorded crossing (or slot 1)
        .globl  bsides
bsides:                                 | region: be_sides
        movea.l #OWN,%a0
        movea.l #EH,%a1
        movea.l #RECH,%a2
        move.w  #37*25-1,%d7
        moveq   #0,%d6                  | corner number
        moveq   #0,%d1                  | i
1:      clr.b   (%a1)
        clr.b   EV-EH(%a1)
        move.w  (%a0),%d0
        cmp.w   #36,%d1
        bge.s   2f
        cmp.w   2(%a0),%d0
        beq.s   2f
        move.b  (%a2),%d2
        cmp.b   #0xff,%d2
        bne.s   3f
        moveq   #1,%d2
3:      add.b   %d2,%d2
        addq.b  #1,%d2
        move.b  %d2,(%a1)
2:      cmp.w   #24*37,%d6
        bge.s   4f
        cmp.w   2*37(%a0),%d0
        beq.s   4f
        move.b  RECV-RECH(%a2),%d2
        cmp.b   #0xff,%d2
        bne.s   5f
        moveq   #1,%d2
5:      add.b   %d2,%d2
        addq.b  #1,%d2
        move.b  %d2,EV-EH(%a1)
4:      addq.l  #2,%a0
        addq.l  #1,%a1
        addq.l  #1,%a2
        addq.w  #1,%d6
        addq.w  #1,%d1
        cmp.w   #37,%d1
        blt.s   6f
        moveq   #0,%d1
6:      dbra    %d7,1b
        rts

| ===========================================================================
| t2_frame: tiles from the owners. All four corners one polygon: a solid
| tile. Otherwise the corners showing the nearest polygon pick the split
| from a 16-entry table (no split search).
        .globl  t2_frame
t2_frame:                               | region: t2
        lea     FP.w,%a5
        clr.w   TJ(%a5)
trow:   clr.w   TI(%a5)
        move.w  TJ(%a5),%d0
        mulu.w  #37,%d0
        move.w  %d0,TK(%a5)
ttile:  move.w  TK(%a5),%d4
        movea.l #OWN,%a0
        add.w   %d4,%d4
        adda.w  %d4,%a0
        move.w  (%a0),%d0               | owners: TL, TR, BR, BL
        move.w  2(%a0),%d1
        move.w  2*38(%a0),%d2
        move.w  2*37(%a0),%d3
        cmp.w   %d0,%d1
        bne     tedge
        cmp.w   %d0,%d2
        bne     tedge
        cmp.w   %d0,%d3
        bne     tedge
        bsr     trec                    | a solid tile
        moveq   #0,%d0
        move.b  PCOL(%a1),%d0
        subq.b  #1,%d0
        moveq   #0,%d1
        move.b  PSHADE(%a1),%d1
        bsr     tputb
        moveq   #0,%d0
        bra     tputa
tedge:  lea     TCOR(%a5),%a2
        movem.w %d0-%d3,-(%sp)
        bsr     trec
        move.l  %a1,(%a2)+
        move.w  2(%sp),%d0
        bsr     trec
        move.l  %a1,(%a2)+
        move.w  4(%sp),%d0
        bsr     trec
        move.l  %a1,(%a2)+
        move.w  6(%sp),%d0
        bsr     trec
        move.l  %a1,(%a2)+
        movem.w (%sp)+,%d0-%d3
        moveq   #-1,%d4                 | nearest = smallest owner (holes count as far)
        moveq   #3,%d6
        movea.l %sp,%a3
        movem.w %d0-%d3,-(%sp)
1:      move.w  (%sp)+,%d5
        subq.w  #1,%d5                  | (0 -> 0xffff)
        cmp.w   %d4,%d5
        bcc.s   2f
        move.w  %d5,%d4
2:      dbra    %d6,1b
        moveq   #0,%d5                  | mask of corners showing it
        moveq   #0,%d6
        movem.w %d0-%d3,-(%sp)
3:      move.w  (%sp)+,%d7
        subq.w  #1,%d7
        cmp.w   %d4,%d7
        bne.s   4f
        bset    %d6,%d5
4:      addq.w  #1,%d6
        cmp.w   #4,%d6
        blt.s   3b
        lsl.w   #2,%d5
        lea     splitlut(%pc),%a0
        moveq   #0,%d6
        move.b  0(%a0,%d5.w),%d6        | A
        moveq   #0,%d7
        move.b  1(%a0,%d5.w),%d7        | B
        move.b  2(%a0,%d5.w),%d4        | near group is A+1..B?
| crossings on sides A and B (0 = missing: slot 3)
        move.w  TK(%a5),%d0
        movea.l #EH,%a0
        movea.l #EV,%a1
        lea     TQ(%a5),%a3
        move.b  0(%a0,%d0.w),(%a3)
        move.b  1(%a1,%d0.w),1(%a3)
        move.b  37(%a0,%d0.w),2(%a3)
        move.b  0(%a1,%d0.w),3(%a3)
        lea     TCOR(%a5),%a0
        move.w  %d6,%d5
        addq.w  #1,%d5
        lsl.w   #2,%d5
        movea.l 0(%a0,%d5.w),%a1        | c[A+1]
        movea.l (%a0),%a2               | c[0]
        moveq   #0,%d5                  | g1's first corner
        tst.b   %d4
        beq.s   5f
        move.w  %d6,%d5
        addq.w  #1,%d5
        bra.s   6f
5:      exg     %a1,%a2                 | near = c[0], far = c[A+1]
6:      moveq   #0,%d0
        move.b  PCOL(%a1),%d0
        subq.b  #1,%d0                  | pn
        moveq   #0,%d1
        move.b  PSHADE(%a1),%d1         | n
        moveq   #0,%d2
        move.b  PCOL(%a2),%d2
        subq.b  #1,%d2                  | pf
        moveq   #0,%d3
        move.b  PSHADE(%a2),%d3         | f
        moveq   #0,%d4                  | line
        cmp.w   %d0,%d2
        bne.s   7f
        cmp.w   %d1,%d3
        bne.s   7f
        moveq   #1,%d4
7:      movem.w %d0-%d1/%d4,-(%sp)
        move.w  %d2,%d0
        move.w  %d3,%d1
        bsr     tputb
        movem.w (%sp)+,%d0-%d1/%d4
        tst.w   %d4
        beq.s   8f
        tst.w   %d1
        bne.s   8f
        moveq   #0,%d0
        bra     tputa
8:      lea     TQ(%a5),%a3             | key
        moveq   #0,%d2
        move.b  0(%a3,%d6.w),%d2
        bne.s   9f
        moveq   #3,%d2
9:      lsr.w   #1,%d2                  | qa >> 1
        moveq   #0,%d3
        move.b  0(%a3,%d7.w),%d3
        bne.s   10f
        moveq   #3,%d3
10:     lsr.w   #1,%d3
        lsl.w   #2,%d6
        or.w    %d2,%d6
        lsl.w   #2,%d6
        or.w    %d7,%d6
        lsl.w   #2,%d6
        or.w    %d3,%d6
        lsl.w   #2,%d6
        or.w    %d5,%d6
        add.w   %d6,%d6
        or.w    %d4,%d6
        add.w   %d6,%d6
        lea     LUT,%a0
        move.w  0(%a0,%d6.w),%d2
        sub.w   %d4,%d1
        add.w   %d1,%d2
        ror.w   #3,%d0
        or.w    %d0,%d2
        bset    #15,%d2
        move.w  %d2,%d0
| tputa: plane A word d0; next tile
tputa:  move.w  TK(%a5),%d4
        add.w   %d4,%d4
        movea.l #NTA,%a0
        move.w  %d0,0(%a0,%d4.w)
        addq.w  #1,TK(%a5)
        addq.w  #1,TI(%a5)
        cmp.w   #36,TI(%a5)
        blt     ttile
        addq.w  #1,TJ(%a5)
        cmp.w   #24,TJ(%a5)
        blt     trow
        rts
| tputb: plane B solid tile, palette d0, level d1
tputb:  move.w  #SOLID,%d2
        add.w   %d1,%d2
        ror.w   #3,%d0
        or.w    %d0,%d2
        move.w  TK(%a5),%d4
        add.w   %d4,%d4
        movea.l #NTB,%a0
        move.w  %d2,0(%a0,%d4.w)
        rts
| trec: owner d0 -> a1 = its polygon (or the hole record)
trec:   tst.w   %d0
        bne.s   1f
        lea     hole(%pc),%a1
        rts
1:      subq.w  #1,%d0
        mulu.w  #PSIZE,%d0
        movea.l #POLYS,%a1
        adda.l  %d0,%a1
        rts
        .equ    TQ,     4140
        .even
hole:   .fill   PCOL, 1, 0
        .byte   1, 0                    | colour 1, shade 0
        .fill   12, 1, 0
splitlut:
        .byte   0, 1, 1, 0
        .byte   0, 3, 0, 0
        .byte   0, 1, 1, 0
        .byte   1, 3, 0, 0
        .byte   1, 2, 1, 0
        .byte   0, 3, 0, 0
        .byte   0, 2, 1, 0
        .byte   2, 3, 0, 0
        .byte   2, 3, 1, 0
        .byte   0, 2, 0, 0
        .byte   0, 1, 1, 0
        .byte   1, 2, 0, 0
        .byte   1, 3, 1, 0
        .byte   0, 1, 0, 0
        .byte   0, 3, 1, 0
        .byte   0, 1, 1, 0
