| The renderer's sub-CPU stages as one program, for whole-frame measurement.
| Checked bit for bit against harness/tools/pipeline.py.
|
|   vis_frame    face fills and rays: the reuse pass, driven by an event list
|                (the faces the prototype drew and the rays it cast, in order)
|   lines_frame  edges, by following each surface-boundary segment
|   tiles_frame  tile emission: a plane B solid tile and maybe a plane A edge
|                tile per tile (can run on either CPU)
|
| Fixed point: camera 8.8; ray at corner (i,j) D = D00 + i*RX + j*UY in s1.14
| words (exactly affine, so all edge functions are affine over the corners);
| F = D_q*pl - D_a*g as exact s9.22 longs. Depth is compared by
| cross-multiplying (pl and D_a), never by dividing per corner.

        .equ    K, 6                    | crossing precision for edges
        .equ    CW, 37
        .equ    CH, 25
        .equ    NONE, (1<<K)

        .equ    FP,     0x4000          | frame block, addressed off a5
        .equ    P,      0               | camera x,y,z (s7.8)
        .equ    FRAME,  6
        .equ    D00,    8               | ray at corner (0,0), s1.14
        .equ    RX,     14              | ray change per corner across
        .equ    UY,     20              | ray change per corner down
        .equ    RV,     26              | camera right, up, forward (s1.14)
        .equ    UV,     32
        .equ    FV,     38
        .equ    RI0,    44              | region, corner bounds
        .equ    RI1,    46
        .equ    RJ0,    48
        .equ    RJ1,    50
        .equ    NEV,    52
        .equ    NFREC,  54
| scratch
        .equ    FSX,    64              | x,y,z,f of the face or hit
        .equ    FSY,    66
        .equ    FSZ,    68
        .equ    FSF,    70
        .equ    FSTAB,  72              | .l pointer to this face's facetab row
        .equ    FSPC,   78
        .equ    FSPL,   80
        .equ    FSGB,   82
        .equ    FSGC,   84
        .equ    FSSG,   86              | 0 if pl > 0, -1 if pl < 0
        .equ    FSD2,   88
        .equ    BI0,    100
        .equ    BI1,    102
        .equ    BJ0,    104
        .equ    BJ1,    106
        .equ    PMINI,  108
        .equ    PMAXI,  110
        .equ    PMINJ,  112
        .equ    PMAXJ,  114
        .equ    NFRONT, 116
        .equ    GA,     120             | 5 longs: G at (start, row)
        .equ    GX,     140             | 5 longs: G change per corner across
        .equ    GY,     160             | 5 longs: G change per row
        .equ    START,  180
        .equ    SEEN,   182
        .equ    CURJ,   184
        .equ    ROWP,   186             | .l
        .equ    TPL,    192             | corner record template, 16 bytes
        .equ    VR,     208             | 4 vertices: front.w ix.w jy.w
        .equ    EVP,    232             | .l event pointer
        .equ    EVN,    236
        .equ    RAYI,   238
        .equ    RAYJ,   240
        .equ    THR,    256             | [face][0..8] longs
        .equ    DCOL,   512             | [37][3] words
        .equ    DROW,   768             | [25][3] words
        .equ    TR,     1024            | [vec R,U,F][axis][25] longs
        .equ    TT,     2048            | [V D00,RX,UY][comp][axis][25] longs
        .equ    ZNEAR,  209715          | 0.05 in s9.22
        .equ    CL1,    244             | clip: front vertex x,y,z
        .equ    CL2,    250             | clip: vertex behind
        .equ    RAYD,   4800            | ray: D, |D|, n, signed strides
        .equ    RAYAD,  4806
        .equ    RAYN,   4812
        .equ    RAYS,   4818
        .equ    HOLEP,  4824
        .equ    HOLEN,  4828
        .equ    VB,     4832            | current vertex x,y,z

        .equ    EVT,    0x8000          | events: type.w then 4 words
        .equ    CREC,   0x10000         | corners, 16 bytes
        .equ    FREC,   0x14000         | drawn faces, 64 bytes
        .equ    EH,     0x1C000
        .equ    EV,     0x1C400
        .equ    S1H,    0x1C800
        .equ    S2H,    0x1CC00
        .equ    S1V,    0x1D000
        .equ    S2V,    0x1D400
        .equ    NTA,    0x1E000
        .equ    NTB,    0x1E800
        .equ    MAPB,   0x20400
        .equ    VC,     0x28000         | vertex cache, 8 bytes each

        .text

| INSIDE out: branch to out unless G1..G4 >= 0 and G5 > 0. Uses d6.
        .macro  INSIDE out
        move.l  %d0,%d6
        or.l    %d1,%d6
        or.l    %d2,%d6
        or.l    %d3,%d6
        bmi     \out
        tst.l   %d4
        ble     \out
        .endm
| PUTFACE: write the face's record at the inside corner (a0) unless it
| already holds something nearer or as near. Da = s*G5 (d4). Uses d6, d7.
        .macro  PUTFACE
        move.w  %d4,%d6
        tst.b   FSSG(%a5)
        beq.s   1f
        neg.w   %d6                     | Da
1:      tst.l   (%a0)
        beq.s   3f
        move.w  12(%a0),%d7             | old Da
        eor.w   %d6,%d7
        bmi.s   2f
        move.w  14(%a0),%d7             | same signs: keep if old pl*Da <= pl*old Da
        muls.w  %d6,%d7
        move.w  FSPL(%a5),%d6
        muls.w  12(%a0),%d6
        cmp.l   %d6,%d7
        ble.s   9f
        bra.s   4f
2:      move.w  14(%a0),%d7             | opposite signs: keep if >=
        muls.w  %d6,%d7
        move.w  FSPL(%a5),%d6
        muls.w  12(%a0),%d6
        cmp.l   %d6,%d7
        bge.s   9f
4:      move.w  %d4,%d6
        tst.b   FSSG(%a5)
        beq.s   3f
        neg.w   %d6
3:      move.l  TPL(%a5),(%a0)
        move.l  TPL+4(%a5),4(%a0)
        move.l  TPL+8(%a5),8(%a0)
        move.w  %d6,12(%a0)
        move.w  FSPL(%a5),14(%a0)
9:
        .endm
        .macro  GADD
        add.l   %a1,%d0
        add.l   %a2,%d1
        add.l   %a3,%d2
        add.l   %a4,%d3
        add.l   %a6,%d4
        .endm
        .macro  GSUB
        sub.l   %a1,%d0
        sub.l   %a2,%d1
        sub.l   %a3,%d2
        sub.l   %a4,%d3
        sub.l   %a6,%d4
        .endm

| ===========================================================================
| vis_frame
        .globl  vis_frame
vis_frame:                              | region: vis_tables
        lea     FP.w,%a5
| clear the corner grid
        movea.l #CREC,%a0
        move.w  #CW*CH-1,%d7
1:      clr.l   (%a0)
        lea     16(%a0),%a0
        dbra    %d7,1b
        clr.w   NFREC(%a5)
| DCOL[i] = D00 + i*RX, DROW[j] = j*UY
        lea     DCOL(%a5),%a0
        movem.w D00(%a5),%d0-%d2
        moveq   #36,%d7
1:      move.w  %d0,(%a0)+
        move.w  %d1,(%a0)+
        move.w  %d2,(%a0)+
        add.w   RX(%a5),%d0
        add.w   RX+2(%a5),%d1
        add.w   RX+4(%a5),%d2
        dbra    %d7,1b
        lea     DROW(%a5),%a0
        moveq   #0,%d0
        moveq   #0,%d1
        moveq   #0,%d2
        moveq   #24,%d7
1:      move.w  %d0,(%a0)+
        move.w  %d1,(%a0)+
        move.w  %d2,(%a0)+
        add.w   UY(%a5),%d0
        add.w   UY+2(%a5),%d1
        add.w   UY+4(%a5),%d2
        dbra    %d7,1b
| TR[vec][axis][c] = vec[axis]*(c*256 - p[axis]): vec = R, U, F
        lea     TR(%a5),%a0
        lea     RV(%a5),%a1
        moveq   #2,%d5
2:      moveq   #0,%d2                  | axis*2
3:      move.w  0(%a1,%d2.w),%d3
        bsr     series
        addq.w  #2,%d2
        cmp.w   #6,%d2
        blt.s   3b
        addq.l  #6,%a1
        dbra    %d5,2b
| TT[V][comp][axis][c] = V[comp]*(c*256 - p[axis]): V = D00, RX, UY
        lea     TT(%a5),%a0
        lea     D00(%a5),%a1
        moveq   #8,%d5                  | 9 (V,comp) pairs
2:      moveq   #0,%d2
3:      move.w  (%a1),%d3
        bsr     series
        addq.w  #2,%d2
        cmp.w   #6,%d2
        blt.s   3b
        addq.l  #2,%a1
        dbra    %d5,2b

        .globl  vis_events
vis_events:                             | region: vis_events
        move.l  #EVT,EVP(%a5)
        move.w  NEV(%a5),EVN(%a5)
        bra     9f
1:      movea.l EVP(%a5),%a4
        addi.l  #10,EVP(%a5)
        tst.w   (%a4)
        bne.s   2f
        move.l  2(%a4),FSX(%a5)         | x, y
        move.l  6(%a4),FSZ(%a5)         | z, f
        bsr     draw_face
        bra.s   9f
2:      move.w  2(%a4),RAYI(%a5)
        move.w  4(%a4),RAYJ(%a5)
        bsr     probe
9:      subq.w  #1,EVN(%a5)
        bpl.s   1b
| hole pass: corners nothing covered get a ray (rare: state kept in memory)
        .globl  vis_holes
vis_holes:                              | region: vis_holes
        move.w  RJ0(%a5),RAYJ(%a5)
4:      move.w  RAYJ(%a5),%d0
        mulu.w  #CW,%d0
        add.w   RI0(%a5),%d0
        lsl.l   #4,%d0
        movea.l #CREC,%a0
        adda.l  %d0,%a0
        move.w  RI0(%a5),%d1
        move.w  RI1(%a5),%d7
        sub.w   %d1,%d7
5:      tst.l   (%a0)
        beq.s   7f
6:      lea     16(%a0),%a0
        dbra    %d7,5b
        addq.w  #1,RAYJ(%a5)
        move.w  RAYJ(%a5),%d0
        cmp.w   RJ1(%a5),%d0
        ble.s   4b
        rts
7:      move.l  %a0,HOLEP(%a5)
        move.w  %d7,HOLEN(%a5)
        move.w  RI1(%a5),%d0
        sub.w   %d7,%d0
        move.w  %d0,RAYI(%a5)
        bsr     cast
        movea.l HOLEP(%a5),%a0
        bsr     put_ray0
        movea.l HOLEP(%a5),%a0
        move.w  HOLEN(%a5),%d7
        bra.s   6b

| 25 longs at (a0)+: d3.w * (c*256 - P[axis d2]) for c = 0..24
series:
        move.w  P(%a5,%d2.w),%d0
        neg.w   %d0
        muls.w  %d3,%d0
        move.w  %d3,%d4
        ext.l   %d4
        asl.l   #8,%d4
        moveq   #24,%d7
1:      move.l  %d0,(%a0)+
        add.l   %d4,%d0
        dbra    %d7,1b
        rts

| ---------------------------------------------------------------------------
| surfrec: the surface record for (FSX,FSY,FSZ) face FSF, as surf() does:
| plane, distances, shade, near flag, colour, id. Fills TPL (all but Da),
| FSTAB, FSPC, FSPL, FSGB, FSGC, FSSG, FSD2. Returns d0 = map byte.
        .globl  surfrec
surfrec:                                | region: surface
        move.w  FSF(%a5),%d0
        lsl.w   #4,%d0
        lea     facetab(%pc),%a0
        adda.w  %d0,%a0
        move.l  %a0,FSTAB(%a5)
        move.w  (%a0),%d1               | a*2
        move.w  FSX(%a5,%d1.w),%d2      | q[a]
        move.w  FSF(%a5),%d3
        andi.w  #1,%d3
        add.w   %d3,%d2                 | pc
        move.w  %d2,FSPC(%a5)
        lsl.w   #8,%d2
        sub.w   P(%a5,%d1.w),%d2        | pl
        move.w  %d2,FSPL(%a5)
        smi     FSSG(%a5)
        move.w  2(%a0),%d1              | b*2
        move.w  FSX(%a5,%d1.w),%d3
        lsl.w   #8,%d3
        sub.w   P(%a5,%d1.w),%d3        | gb
        move.w  %d3,FSGB(%a5)
        move.w  4(%a0),%d1              | c*2
        move.w  FSX(%a5,%d1.w),%d4
        lsl.w   #8,%d4
        sub.w   P(%a5,%d1.w),%d4        | gc
        move.w  %d4,FSGC(%a5)
        muls.w  %d2,%d2                 | pl^2
        add.w   #128,%d3
        muls.w  %d3,%d3
        add.l   %d3,%d2
        add.w   #128,%d4
        muls.w  %d4,%d4
        add.l   %d4,%d2                 | distance^2 to the face centre
        move.l  %d2,FSD2(%a5)
| shade = how many of THR[f][1..7] the distance^2 is within (they fall as
| k rises), by binary search: 3 compares
        move.w  14(%a0),%d0             | face*36
        lea     THR(%a5),%a1
        adda.w  %d0,%a1
        moveq   #0,%d5
        cmp.l   16(%a1),%d2             | T4
        bgt.s   1f
        moveq   #4,%d5
        cmp.l   24(%a1),%d2             | T6
        bgt.s   2f
        moveq   #6,%d5
        cmp.l   28(%a1),%d2             | T7
        bgt.s   3f
        moveq   #7,%d5
        bra.s   3f
2:      cmp.l   20(%a1),%d2             | T5
        bgt.s   3f
        moveq   #5,%d5
        bra.s   3f
1:      cmp.l   8(%a1),%d2              | T2
        bgt.s   4f
        moveq   #2,%d5
        cmp.l   12(%a1),%d2             | T3
        bgt.s   3f
        moveq   #3,%d5
        bra.s   3f
4:      cmp.l   4(%a1),%d2              | T1
        bgt.s   3f
        moveq   #1,%d5
3:      move.b  %d5,TPL+9(%a5)
        cmp.l   #25<<16,%d2
        slt     %d6                     | near
        andi.b  #1,%d6
        move.b  %d6,TPL+10(%a5)
| map byte, record fields
        move.w  FSZ(%a5),%d0
        lsl.w   #5,%d0
        add.w   FSY(%a5),%d0
        lsl.w   #5,%d0
        add.w   FSX(%a5),%d0
        movea.l #MAPB,%a1
        moveq   #0,%d1
        move.b  0(%a1,%d0.w),%d1        | colour (or 0xFF outside)
        move.b  FSF+1(%a5),TPL+4(%a5)
        move.b  %d1,TPL+5(%a5)
        move.b  FSX+1(%a5),TPL+6(%a5)
        move.b  FSY+1(%a5),TPL+7(%a5)
        move.b  FSZ+1(%a5),TPL+8(%a5)
        move.b  FSPC+1(%a5),TPL+11(%a5)
        move.w  FSPL(%a5),TPL+14(%a5)
        tst.b   %d6
        beq.s   3f
        ext.l   %d0                     | near: unique per block side
        lsl.l   #3,%d0
        or.w    FSF(%a5),%d0
        bra.s   4f
3:      move.w  FSF(%a5),%d0            | far: face, plane, shade, colour
        swap    %d0
        clr.w   %d0
        move.w  FSPC(%a5),%d2
        lsl.w   #8,%d2
        or.w    %d2,%d0
        lsl.w   #2,%d5
        or.w    %d5,%d0
        move.w  %d1,%d2
        subq.w  #1,%d2
        andi.w  #3,%d2
        or.w    %d2,%d0
        bset    #31,%d0
4:      move.l  %d0,TPL(%a5)
        move.l  %d1,%d0
        rts

| ---------------------------------------------------------------------------
| vertex: grid vertex (d0,d1,d2) -> d3 = front (0/1), d4 = ix, d5 = jy
| (corner coordinates in 1/16 corner). Cached per frame. Uses d6,d7,a0,a1.
        .globl  vertex
vertex:                                 | region: vertex
        move.w  %d2,%d6
        lsl.w   #5,%d6
        add.w   %d1,%d6
        lsl.w   #5,%d6
        add.w   %d0,%d6
        ext.l   %d6
        lsl.l   #3,%d6
        movea.l #VC,%a0
        adda.l  %d6,%a0
        move.w  FRAME(%a5),%d6
        cmp.w   (%a0),%d6
        bne.s   1f
        movem.w 2(%a0),%d3-%d5
        rts
1:      move.w  %d6,(%a0)
        bsr     camcoords               | d0..d2 -> d3 xc, d4 yc, d5 zc
        cmp.l   #ZNEAR,%d5
        bge.s   2f
        moveq   #0,%d3
        moveq   #0,%d4
        moveq   #0,%d5
        movem.w %d3-%d5,2(%a0)
        rts
2:      bsr     project                 | d3 xc, d4 yc, d5 z -> d4 ix, d5 jy
        moveq   #1,%d3
        movem.w %d3-%d5,2(%a0)
        rts

| camcoords: grid vertex (d0,d1,d2) -> d3 xc, d4 yc, d5 zc (s9.22). Uses a1, d6.
camcoords:
        lea     TR(%a5),%a1
        move.w  %d0,%d6
        lsl.w   #2,%d6
        adda.w  %d6,%a1
        move.l  (%a1),%d3
        move.l  300(%a1),%d4
        move.l  600(%a1),%d5
        lea     TR+100(%a5),%a1
        move.w  %d1,%d6
        lsl.w   #2,%d6
        adda.w  %d6,%a1
        add.l   (%a1),%d3
        add.l   300(%a1),%d4
        add.l   600(%a1),%d5
        lea     TR+200(%a5),%a1
        move.w  %d2,%d6
        lsl.w   #2,%d6
        adda.w  %d6,%a1
        add.l   (%a1),%d3
        add.l   300(%a1),%d4
        add.l   600(%a1),%d5
        rts

| project: d3 = x, d4 = y, d5 = z (s9.22, z >= ZNEAR) -> d4 ix, d5 jy.
| One divide per coordinate; overflow clamps to +-3200. Uses d6, d7.
project:
        asr.l   #8,%d5
        asr.l   #5,%d5                  | zz = z >> 13
        move.l  %d3,%d6
        asr.l   #8,%d6
        asr.l   #5,%d6
        muls.w  #304,%d6
        divs.w  %d5,%d6
        bvc.s   1f
        move.w  #3200,%d6
        tst.l   %d3
        bgt.s   1f
        move.w  #-3200,%d6
1:      add.w   #18*16,%d6
        move.l  %d4,%d7
        asr.l   #8,%d7
        asr.l   #5,%d7
        muls.w  #304,%d7
        neg.l   %d7
        divs.w  %d5,%d7
        bvc.s   2f
        move.w  #3200,%d7
        tst.l   %d4
        blt.s   2f
        move.w  #-3200,%d7
2:      add.w   #12*16,%d7
        move.w  %d6,%d4
        move.w  %d7,%d5
        rts

| clip: where the edge from vertex CL1 (in front) to CL2 (behind) meets the
| near plane, projected -> d4 ix, d5 jy. One divide for the edge fraction.
clip:
        movem.w CL2(%a5),%d0-%d2
        bsr     camcoords
        movem.l %d3-%d5,-(%sp)          | x2, y2, z2
        movem.w CL1(%a5),%d0-%d2
        bsr     camcoords               | x1, y1, z1
        move.l  %d5,%d6
        sub.l   #ZNEAR,%d6
        asr.l   #8,%d6
        asr.l   #5,%d6
        moveq   #14,%d7
        lsl.l   %d7,%d6                 | ((z1 - ZNEAR) >> 13) << 14
        move.l  %d5,%d7
        sub.l   8(%sp),%d7              | z1 - z2
        asr.l   #8,%d7
        asr.l   #5,%d7
        bgt.s   1f
        moveq   #1,%d7
1:      divu.w  %d7,%d6
        andi.l  #0xffff,%d6
        cmp.l   #16384,%d6
        ble.s   2f
        move.l  #16384,%d6              | t (s.14)
2:      move.l  (%sp),%d0               | x2
        sub.l   %d3,%d0
        moveq   #14,%d7
        asr.l   %d7,%d0
        muls.w  %d6,%d0
        add.l   %d0,%d3                 | x
        move.l  4(%sp),%d0              | y2
        sub.l   %d4,%d0
        asr.l   %d7,%d0
        muls.w  %d6,%d0
        add.l   %d0,%d4                 | y
        lea     12(%sp),%sp
        move.l  #ZNEAR,%d5
        bra     project

| ---------------------------------------------------------------------------
| draw_face: the reuse pass's drawFace for face (FSX,FSY,FSZ,FSF).
        .globl  draw_face
draw_face:                              | region: face_setup
| facing the camera?
        move.w  FSF(%a5),%d0
        move.w  %d0,%d1
        lsr.w   #1,%d1
        add.w   %d1,%d1                 | a*2
        move.w  FSX(%a5,%d1.w),%d2
        lsl.w   #8,%d2
        move.w  P(%a5,%d1.w),%d3
        btst    #0,%d0
        beq.s   1f
        add.w   #256,%d2
        cmp.w   %d2,%d3
        bgt.s   2f                      | p[a] > c+1
        rts
1:      cmp.w   %d2,%d3
        blt.s   2f                      | p[a] < c
        rts
2:      bsr     surfrec
| the four vertices (plane a at pc; b, c at cell and cell+1)
        movea.l FSTAB(%a5),%a2
        clr.w   NFRONT(%a5)
        move.w  #0x7fff,PMINI(%a5)
        move.w  #-0x8000,PMAXI(%a5)
        move.w  #0x7fff,PMINJ(%a5)
        move.w  #-0x8000,PMAXJ(%a5)
        lea     VR(%a5),%a3
        move.l  FSX(%a5),VB(%a5)        | vertex 0: the cell, with pc on axis a
        move.w  FSZ(%a5),VB+4(%a5)
        move.w  (%a2),%d0
        lea     VB(%a5),%a4
        move.w  FSPC(%a5),0(%a4,%d0.w)
        move.w  2(%a2),%d6              | b*2
        move.w  4(%a2),%d7              | c*2
        bsr     vtx                     | vertex 0
        addq.w  #1,0(%a4,%d6.w)
        bsr     vtx                     | vertex 1: b+1
        subq.w  #1,0(%a4,%d6.w)
        addq.w  #1,0(%a4,%d7.w)
        bsr     vtx                     | vertex 2: c+1
        addq.w  #1,0(%a4,%d6.w)
        bsr     vtx                     | vertex 3: b+1, c+1
        move.w  NFRONT(%a5),%d0
        bne.s   5f
        rts                             | wholly behind: culled
5:      cmp.w   #4,%d0
        beq.s   6f
| some vertices behind: add where the outline's edges cross the near plane
        lea     cliptab(%pc),%a4
        moveq   #3,%d7
7:      move.w  %d7,-(%sp)
        move.w  (%a4)+,%d0              | VR offset of vertex a
        move.w  (%a4)+,%d1              | VR offset of vertex b
        lea     VR(%a5),%a3
        move.w  0(%a3,%d0.w),%d2
        cmp.w   0(%a3,%d1.w),%d2
        beq.s   8f                      | both front or both behind
        tst.w   %d2
        bne.s   10f
        exg     %d0,%d1                 | d0 = the front one
10:     divu.w  #6,%d0                  | vertex numbers
        divu.w  #6,%d1
        move.w  %d1,-(%sp)
        move.w  %d0,%d7
        movem.w FSX(%a5),%d0-%d2
        bsr     vcoords
        movem.w %d0-%d2,CL1(%a5)
        move.w  (%sp)+,%d7
        movem.w FSX(%a5),%d0-%d2
        bsr     vcoords
        movem.w %d0-%d2,CL2(%a5)
        bsr     clip
        bsr     minmax
8:      move.w  (%sp)+,%d7
        dbra    %d7,7b
| inner box: ceil(min - 1/16) .. floor(max + 1/16), clipped to the region
6:      move.w  PMINI(%a5),%d0
        add.w   #14,%d0
        asr.w   #4,%d0
        cmp.w   RI0(%a5),%d0
        bge.s   1f
        move.w  RI0(%a5),%d0
1:      move.w  %d0,BI0(%a5)
        move.w  PMAXI(%a5),%d0
        addq.w  #1,%d0
        asr.w   #4,%d0
        cmp.w   RI1(%a5),%d0
        ble.s   1f
        move.w  RI1(%a5),%d0
1:      move.w  %d0,BI1(%a5)
        cmp.w   BI0(%a5),%d0
        blt     99f
        move.w  PMINJ(%a5),%d0
        add.w   #14,%d0
        asr.w   #4,%d0
        cmp.w   RJ0(%a5),%d0
        bge.s   1f
        move.w  RJ0(%a5),%d0
1:      move.w  %d0,BJ0(%a5)
        move.w  PMAXJ(%a5),%d0
        addq.w  #1,%d0
        asr.w   #4,%d0
        cmp.w   RJ1(%a5),%d0
        ble.s   1f
        move.w  RJ1(%a5),%d0
1:      move.w  %d0,BJ1(%a5)
        cmp.w   BJ0(%a5),%d0
        blt     99f
| keep the face for the edge stage
        movea.l #FREC,%a0
        move.w  NFREC(%a5),%d0
        addq.w  #1,NFREC(%a5)
        lsl.w   #6,%d0
        adda.w  %d0,%a0
        movem.l VR(%a5),%d1-%d6         | the 4 projected vertices (24 bytes)
        movem.l %d1-%d6,24(%a0)
        move.l  TPL(%a5),(%a0)
        move.l  TPL+4(%a5),4(%a0)
        move.l  TPL+8(%a5),8(%a0)
        move.w  FSPL(%a5),12(%a0)
        move.w  FSGB(%a5),14(%a0)
        move.w  FSGC(%a5),16(%a0)
        move.w  FSF(%a5),18(%a0)
        move.l  FSD2(%a5),20(%a0)
        bra     fill
99:     rts

| vtx: one face vertex from VB (a4); records it in VR (a3)+ and the box.
| Keeps d6, d7, a2, a3, a4.
vtx:
        movem.w %d6-%d7,-(%sp)
        movem.w (%a4),%d0-%d2
        bsr     vertex
        move.w  %d3,(%a3)+
        move.w  %d4,(%a3)+
        move.w  %d5,(%a3)+
        tst.w   %d3
        beq.s   1f
        addq.w  #1,NFRONT(%a5)
        bsr     minmax
1:      movem.w (%sp)+,%d6-%d7
        rts

| minmax: fold (d4 ix, d5 jy) into PMIN/PMAX
minmax:
        cmp.w   PMINI(%a5),%d4
        bge.s   1f
        move.w  %d4,PMINI(%a5)
1:      cmp.w   PMAXI(%a5),%d4
        ble.s   1f
        move.w  %d4,PMAXI(%a5)
1:      cmp.w   PMINJ(%a5),%d5
        bge.s   1f
        move.w  %d5,PMINJ(%a5)
1:      cmp.w   PMAXJ(%a5),%d5
        ble.s   1f
        move.w  %d5,PMAXJ(%a5)
1:      rts

| vcoords: vertex number d7 (0..3) of the face -> d0,d1,d2 grid coords
| (plane a at pc; +1 on b for bit 0, +1 on c for bit 1). Uses d6, a1.
vcoords:
        movem.w %d0-%d2,-(%sp)          | the base cell, on the stack as x,y,z
        movea.l FSTAB(%a5),%a1
        move.w  (%a1),%d6               | a*2
        move.w  FSPC(%a5),0(%sp,%d6.w)
        btst    #0,%d7
        beq.s   1f
        move.w  2(%a1),%d6
        addq.w  #1,0(%sp,%d6.w)
1:      btst    #1,%d7
        beq.s   2f
        move.w  4(%a1),%d6
        addq.w  #1,0(%sp,%d6.w)
2:      movem.w (%sp)+,%d0-%d2
        rts

| ---------------------------------------------------------------------------
| fill: walk the face's inside corners row by row (the outline is convex, so
| each row's inside corners are one run). Five affine values per corner:
| G1 = s*Fb0, G2 = -s*Fb1, G3 = s*Fc0, G4 = -s*Fc1 (inside: all >= 0) and
| G5 = s*Da (in front: > 0), s = sign(pl). Stepping is adds only.
        .globl  fill
fill:                                   | region: fill_setup
        movea.l FSTAB(%a5),%a2
| D at (BI0, BJ0)
        move.w  BI0(%a5),%d0
        mulu.w  #6,%d0
        lea     DCOL(%a5),%a0
        adda.w  %d0,%a0
        move.w  BJ0(%a5),%d0
        mulu.w  #6,%d0
        lea     DROW(%a5),%a1
        adda.w  %d0,%a1
        move.w  (%a2),%d0               | a*2
        move.w  0(%a0,%d0.w),%d5
        add.w   0(%a1,%d0.w),%d5        | Da
        move.w  2(%a2),%d0
        move.w  0(%a0,%d0.w),%d1
        add.w   0(%a1,%d0.w),%d1        | Db
        move.w  4(%a2),%d0
        move.w  0(%a0,%d0.w),%d3
        add.w   0(%a1,%d0.w),%d3        | Dc
        muls.w  FSPL(%a5),%d1
        move.w  %d5,%d0
        muls.w  FSGB(%a5),%d0
        sub.l   %d0,%d1                 | Fb0
        muls.w  FSPL(%a5),%d3
        move.w  %d5,%d0
        muls.w  FSGC(%a5),%d0
        sub.l   %d0,%d3                 | Fc0
        ext.l   %d5
        lea     GA(%a5),%a0
        bsr     gset                    | (d1 Fb0, d3 Fc0, d5 Da) -> 5 Gs at (a0)
| per-corner steps across (from TT with V = RX) and down (V = UY)
        lea     GX(%a5),%a0
        move.w  #900,%d6
        bsr     gstepv
        lea     GY(%a5),%a0
        move.w  #1800,%d6
        bsr     gstepv
        movem.l GX(%a5),%d0-%d4
        movea.l %d0,%a1
        movea.l %d1,%a2
        movea.l %d2,%a3
        movea.l %d3,%a4
        movea.l %d4,%a6
| row pointer for BJ0
        move.w  BJ0(%a5),%d0
        move.w  %d0,CURJ(%a5)
        mulu.w  #CW*16,%d0
        add.l   #CREC,%d0
        move.l  %d0,ROWP(%a5)
        move.w  BI0(%a5),START(%a5)
        clr.w   SEEN(%a5)

        .globl  fill_walk
fill_walk:                              | region: fill_walk
        movem.l GA(%a5),%d0-%d4
frow:   move.w  START(%a5),%d5
        INSIDE  fright
fleft:  cmp.w   BI0(%a5),%d5
        ble     fanch
        GSUB
        INSIDE  1f
        subq.w  #1,%d5
        bra     fleft
1:      GADD
        bra     fanch
fright: cmp.w   BI1(%a5),%d5
        bge     fempty
        addq.w  #1,%d5
        GADD
        INSIDE  fright
fanch:  movem.l %d0-%d4,GA(%a5)
        move.w  %d5,START(%a5)
        st      SEEN(%a5)
        move.w  %d5,%d6
        lsl.w   #4,%d6
        movea.l ROWP(%a5),%a0
        adda.w  %d6,%a0
frun:   PUTFACE
        addq.w  #1,%d5
        cmp.w   BI1(%a5),%d5
        bgt     fnext
        lea     16(%a0),%a0
        GADD
        INSIDE  fnext
        bra     frun
fempty: tst.b   SEEN(%a5)
        bne     fdone
fnext:  movem.l GA(%a5),%d0-%d4         | the anchor moves down a row
        add.l   GY(%a5),%d0
        add.l   GY+4(%a5),%d1
        add.l   GY+8(%a5),%d2
        add.l   GY+12(%a5),%d3
        add.l   GY+16(%a5),%d4
        movem.l %d0-%d4,GA(%a5)
        addi.l  #CW*16,ROWP(%a5)
        addq.w  #1,CURJ(%a5)
        move.w  CURJ(%a5),%d6
        cmp.w   BJ1(%a5),%d6
        ble     frow
fdone:  rts

| gset: from u1 = Fb0 (d1), u3 = Fc0 (d3), u5 = Da (d5): five Gs at (a0),
| with u2 = u1 - 256*u5 and u4 = u3 - 256*u5, signs set by FSSG.
gset:
        move.l  %d5,%d0
        asl.l   #8,%d0
        move.l  %d1,%d2
        sub.l   %d0,%d2                 | u2
        move.l  %d3,%d4
        sub.l   %d0,%d4                 | u4
        tst.b   FSSG(%a5)
        bne.s   1f
        neg.l   %d2
        neg.l   %d4
        bra.s   2f
1:      neg.l   %d1
        neg.l   %d3
        neg.l   %d5
2:      move.l  %d1,(%a0)+
        move.l  %d2,(%a0)+
        move.l  %d3,(%a0)+
        move.l  %d4,(%a0)+
        move.l  %d5,(%a0)+
        rts

| gstepv: the Gs' change per corner for V at TT offset d6 (900 = RX, 1800 =
| UY): dFb = V_b*pl - V_a*gb = TT[V][b][a][pc] - TT[V][a][b][qb], etc.
gstepv:
        movea.l FSTAB(%a5),%a1
        lea     TT(%a5),%a3
        adda.w  %d6,%a3
        move.w  FSPC(%a5),%d2
        lsl.w   #2,%d2
        move.w  6(%a1),%d0              | b*300 + a*100
        add.w   %d2,%d0
        move.l  0(%a3,%d0.w),%d1
        move.w  2(%a1),%d7              | b*2
        move.w  FSX(%a5,%d7.w),%d7
        lsl.w   #2,%d7
        add.w   8(%a1),%d7              | a*300 + b*100
        sub.l   0(%a3,%d7.w),%d1        | dFb
        move.w  10(%a1),%d0             | c*300 + a*100
        add.w   %d2,%d0
        move.l  0(%a3,%d0.w),%d3
        move.w  4(%a1),%d7
        move.w  FSX(%a5,%d7.w),%d7
        lsl.w   #2,%d7
        add.w   12(%a1),%d7             | a*300 + c*100
        sub.l   0(%a3,%d7.w),%d3        | dFc
        move.w  (%a1),%d7               | a*2
        lea     RX(%a5),%a3
        cmp.w   #900,%d6
        beq.s   1f
        lea     UY(%a5),%a3
1:      move.w  0(%a3,%d7.w),%d5
        ext.l   %d5                     | dDa
        bra     gset

| put_face: write the face's record at an inside corner (a0) unless the
| corner already holds something nearer or as near. Da = s*G5 (d4).
put_face:
        move.w  %d4,%d6
        tst.b   FSSG(%a5)
        beq.s   1f
        neg.w   %d6                     | Da
1:      tst.l   (%a0)
        beq.s   3f
        move.w  12(%a0),%d7             | old Da
        eor.w   %d6,%d7
        bmi.s   2f
        move.w  14(%a0),%d7             | same signs: keep if old pl*Da <= pl*old Da
        muls.w  %d6,%d7
        move.w  FSPL(%a5),%d6
        muls.w  12(%a0),%d6
        cmp.l   %d6,%d7
        ble.s   9f
        bra.s   4f
2:      move.w  14(%a0),%d7             | opposite signs: keep if >=
        muls.w  %d6,%d7
        move.w  FSPL(%a5),%d6
        muls.w  12(%a0),%d6
        cmp.l   %d6,%d7
        bge.s   9f
4:      move.w  %d4,%d6
        tst.b   FSSG(%a5)
        beq.s   3f
        neg.w   %d6
3:      move.l  TPL(%a5),(%a0)
        move.l  TPL+4(%a5),4(%a0)
        move.l  TPL+8(%a5),8(%a0)
        move.w  %d6,12(%a0)
        move.w  FSPL(%a5),14(%a0)
9:      rts

| ---------------------------------------------------------------------------
| cast: divide-free DDA from the camera along the ray at corner (RAYI,RAYJ).
| T[k] = n_k * W_k, W0 = |Dy||Dz|>>14 etc., so comparing T compares the
| distances along the ray. Leaves the hit in FSX..FSF and TPL, Da in d6.
        .globl  cast
cast:                                   | region: ray_setup
        move.w  RAYI(%a5),%d0
        mulu.w  #6,%d0
        lea     DCOL(%a5),%a0
        adda.w  %d0,%a0
        move.w  RAYJ(%a5),%d0
        mulu.w  #6,%d0
        lea     DROW(%a5),%a1
        adda.w  %d0,%a1
        lea     RAYD(%a5),%a2
        moveq   #2,%d7
1:      move.w  (%a0)+,%d0
        add.w   (%a1)+,%d0
        move.w  %d0,(%a2)+              | D[k]
        dbra    %d7,1b
| |D| (at least 1), n_k, strides
        lea     RAYD(%a5),%a2
        lea     RAYAD(%a5),%a3
        lea     RAYN(%a5),%a4
        lea     RAYS(%a5),%a0
        lea     stride3(%pc),%a1
        moveq   #0,%d7                  | axis*2
2:      move.w  0(%a2,%d7.w),%d0
        move.w  P(%a5,%d7.w),%d1
        andi.w  #255,%d1                | p & 255
        move.w  0(%a1,%d7.w),%d2        | 1, 32, 1024
        tst.w   %d0
        bmi.s   3f
        bne.s   4f
        moveq   #1,%d0
4:      neg.w   %d1
        add.w   #256,%d1                | n = 256 - (p&255)
        bra.s   5f
3:      neg.w   %d0
        neg.w   %d2
5:      move.w  %d0,0(%a3,%d7.w)
        move.w  %d1,0(%a4,%d7.w)
        move.w  %d2,0(%a0,%d7.w)
        addq.w  #2,%d7
        cmp.w   #6,%d7
        blt.s   2b
        movem.w RAYAD(%a5),%d3-%d5      | |Dx|, |Dy|, |Dz|
        move.w  %d4,%d0
        mulu.w  %d5,%d0
        moveq   #14,%d7
        lsr.l   %d7,%d0                 | W0
        move.w  %d3,%d1
        mulu.w  %d5,%d1
        lsr.l   %d7,%d1                 | W1
        move.w  %d3,%d2
        mulu.w  %d4,%d2
        lsr.l   %d7,%d2                 | W2
        move.l  %d0,%d3
        lsl.l   #8,%d3
        movea.l %d3,%a1                 | step 0
        move.l  %d1,%d3
        lsl.l   #8,%d3
        movea.l %d3,%a2
        move.l  %d2,%d3
        lsl.l   #8,%d3
        movea.l %d3,%a3
        mulu.w  RAYN(%a5),%d0           | T0
        mulu.w  RAYN+2(%a5),%d1
        mulu.w  RAYN+4(%a5),%d2
| start cell
        move.w  P+4(%a5),%d3
        asr.w   #8,%d3
        lsl.w   #5,%d3
        move.w  P+2(%a5),%d4
        asr.w   #8,%d4
        add.w   %d4,%d3
        lsl.w   #5,%d3
        move.w  P(%a5),%d4
        asr.w   #8,%d4
        add.w   %d4,%d3
        movea.l #MAPB,%a0
        adda.w  %d3,%a0
        movem.w RAYS(%a5),%d3-%d5       | signed strides
        moveq   #79,%d7
        .globl  ray_step
ray_step:                               | region: ray_steps
1:      cmp.l   %d1,%d0
        bge.s   2f
        cmp.l   %d2,%d0
        bge.s   2f
        add.l   %a1,%d0
        adda.w  %d3,%a0
        moveq   #0,%d6
        tst.b   (%a0)
        dbne    %d7,1b
        bra.s   9f
2:      cmp.l   %d2,%d1
        bge.s   3f
        add.l   %a2,%d1
        adda.w  %d4,%a0
        moveq   #2,%d6
        tst.b   (%a0)
        dbne    %d7,1b
        bra.s   9f
3:      add.l   %a3,%d2
        adda.w  %d5,%a0
        moveq   #4,%d6
        tst.b   (%a0)
        dbne    %d7,1b
        .globl  ray_hit
ray_hit:                                | region: ray_hit
9:      lea     RAYS(%a5),%a1
        tst.w   0(%a1,%d6.w)            | stride sign -> face = 2*axis + negative
        bpl.s   4f
        addq.w  #1,%d6
4:      move.w  %d6,FSF(%a5)
        move.l  %a0,%d0
        sub.l   #MAPB,%d0               | cell index (z may be -1)
        move.w  %d0,%d1
        andi.w  #31,%d1
        move.w  %d1,FSX(%a5)
        move.w  %d0,%d1
        asr.w   #5,%d1
        andi.w  #31,%d1
        move.w  %d1,FSY(%a5)
        asr.w   #8,%d0
        asr.w   #2,%d0
        move.w  %d0,FSZ(%a5)
        bsr     surfrec                 | d0 = map byte
        cmp.b   #0xff,%d0
        bne.s   5f
        move.b  #1,TPL+5(%a5)
5:      movea.l FSTAB(%a5),%a0
        move.w  (%a0),%d0
        lea     RAYD(%a5),%a1
        move.w  0(%a1,%d0.w),%d6        | Da
        rts

| probe: cast at (RAYI,RAYJ) if inside the region; keep the old record if it
| is the same block side.
        .globl  probe
probe:                                  | region: probe
        move.w  RAYI(%a5),%d0
        cmp.w   RI0(%a5),%d0
        blt.s   9f
        cmp.w   RI1(%a5),%d0
        bgt.s   9f
        move.w  RAYJ(%a5),%d0
        cmp.w   RJ0(%a5),%d0
        blt.s   9f
        cmp.w   RJ1(%a5),%d0
        bgt.s   9f
        bsr     cast
        move.w  RAYJ(%a5),%d0
        mulu.w  #CW,%d0
        add.w   RAYI(%a5),%d0
        lsl.l   #4,%d0
        movea.l #CREC,%a0
        adda.l  %d0,%a0
        tst.l   (%a0)
        beq.s   put_ray0
        move.b  4(%a0),%d0
        cmp.b   TPL+4(%a5),%d0
        bne.s   put_ray0
        move.w  6(%a0),%d0
        cmp.w   TPL+6(%a5),%d0
        bne.s   put_ray0
        move.b  8(%a0),%d0
        cmp.b   TPL+8(%a5),%d0
        bne.s   put_ray0
9:      rts
| put_ray: write the cast's record at (RAYI,RAYJ)
put_ray:
        move.w  RAYJ(%a5),%d0
        mulu.w  #CW,%d0
        add.w   RAYI(%a5),%d0
        lsl.l   #4,%d0
        movea.l #CREC,%a0
        adda.l  %d0,%a0
put_ray0:
        move.l  TPL(%a5),(%a0)
        move.l  TPL+4(%a5),4(%a0)
        move.l  TPL+8(%a5),8(%a0)
        move.w  %d6,12(%a0)
        move.w  FSPL(%a5),14(%a0)
        rts


stride3: .word  1, 32, 1024
| outline edges of a face's 4 vertices, as VR offsets (index*6)
cliptab: .word  0, 6, 6, 18, 18, 12, 12, 0

| per face (16 bytes): a*2, b*2, c*2, b*300+a*100, a*300+b*100,
| c*300+a*100, a*300+c*100, face*36
        .macro  FACE f
        .equ    fa, (\f>>1)
        .equ    fb, ((fa+1)%3)
        .equ    fc, ((fa+2)%3)
        .word   fa*2, fb*2, fc*2, fb*300+fa*100, fa*300+fb*100, fc*300+fa*100, fa*300+fc*100, \f*36
        .endm
        .even
facetab:
        FACE    0
        FACE    1
        FACE    2
        FACE    3
        FACE    4
        FACE    5

| ===========================================================================
| lines_frame: edges by following each surface-boundary segment.
|
| For every drawn face, each of its four sides is a boundary unless the
| neighbouring block side in the same plane is the same surface (same id).
| Each boundary segment is a straight line on screen. Its edge function
| F = D_q*pl - D_a*g is affine over the corners, so sweeping the segment's
| screen box column by column (and row by row) with adds finds the one tile
| side per column (row) the line crosses. On each such side, if one of its
| corners shows this face's surface, the crossing (and whether it lies
| within the segment's ends) is recorded for that corner's walk: S1 = the
| first boundary from corner 1, S2 = the last from corner 2's side. A final
| pass combines S1/S2 per side as the prototype's crossAt() does.

| K-bit crossing of s = F/d into dest.w (d = F1-F2), or NONE. Uses d6/d7.
        .macro  FSLOT2 rF, rd, dest
        move.l  \rF,%d6
        move.l  \rd,%d7
        bgt.s   fsa\@
        beq     fsn\@
        neg.l   %d6
        neg.l   %d7
fsa\@:  tst.l   %d6
        bmi     fsn\@
        cmp.l   %d7,%d6
        bge     fsn\@
        moveq   #0,\dest
        .rept   K
        add.l   %d6,%d6
        add.w   \dest,\dest
        cmp.l   %d7,%d6
        blt.s   0f
        sub.l   %d7,%d6
        addq.w  #1,\dest
0:
        .endr
        bra     fse\@
fsn\@:  moveq   #NONE,\dest
fse\@:
        .endm

| FSLOTDD dest: as FSLOT2 with d6 = F and d7 = d already loaded.
        .macro  FSLOTDD dest
        tst.l   %d7
        bgt.s   fda\@
        beq     fdn\@
        neg.l   %d6
        neg.l   %d7
fda\@:  tst.l   %d6
        bmi     fdn\@
        cmp.l   %d7,%d6
        bge     fdn\@
        moveq   #0,\dest
        .rept   K
        add.l   %d6,%d6
        add.w   \dest,\dest
        cmp.l   %d7,%d6
        blt.s   0f
        sub.l   %d7,%d6
        addq.w  #1,\dest
0:
        .endr
        bra     fde\@
fdn\@:  moveq   #NONE,\dest
fde\@:
        .endm

        .equ    LFP,    5120            | lines scratch (off a5)
        .equ    LFACE,  LFP+0           | .l FREC pointer
        .equ    LNF,    LFP+4           | faces left
        .equ    LA,     LFP+6           | .l this face's id
        .equ    LQ2,    LFP+10          | q*2
        .equ    LR2,    LFP+12          | r*2
        .equ    LWH,    LFP+14          | which (0 lower side, 1 upper)
        .equ    LL,     LFP+16          | line coordinate on q
        .equ    LR0,    LFP+18          | segment start on r
        .equ    LF0,    LFP+20          | .l F at (I0,J0)
        .equ    LE0,    LFP+24          | .l E0 at (I0,J0)
        .equ    LD0,    LFP+28          | Da at (I0,J0)
        .equ    LFX,    LFP+30          | .l F per corner across
        .equ    LFY,    LFP+34
        .equ    LEX,    LFP+38          | .l E0 per corner across
        .equ    LEY,    LFP+42
        .equ    LDX,    LFP+46          | Da per corner across
        .equ    LDY,    LFP+48
        .equ    CI,     LFP+50          | sweep cursor
        .equ    CJ,     LFP+52
        .equ    CF,     LFP+54          | .l values at the cursor
        .equ    CE,     LFP+58
        .equ    CD,     LFP+62
        .equ    SKIND,  LFP+64          | side to check: 0 across, 1 down
        .equ    SI,     LFP+66
        .equ    SJ,     LFP+68
        .equ    SF1,    LFP+70
        .equ    SF2,    LFP+74
        .equ    SE1,    LFP+78
        .equ    SE2,    LFP+82
        .equ    SD1,    LFP+86
        .equ    SD2,    LFP+88
        .equ    SS,     LFP+90          | the crossing
        .equ    LIDX,   LFP+92          | map index of the face's block
        .equ    LSTEP,  LFP+94          | -1 / +1 towards the neighbour
        .equ    LQA,    LFP+96          | TT offset [q][a]; LAQ = +2: [a][q]
        .equ    LAQ,    LFP+98
        .equ    LRA,    LFP+100         | [r][a]; LAR = +2: [a][r]
        .equ    LAR,    LFP+102
        .equ    DSIN,   LFP+104         | Da step along the sweep
        .equ    DSOUT,  LFP+106         | Da step between sweep lines
        .equ    SMAX,   LFP+108         | last cursor position
        .equ    SN1,    LFP+110         | the side's first corner number
        .equ    C12,    LFP+112         | which corners show this face (bits 0, 1)
        .equ    ROWN,   LFP+128         | j*37 for j = 0..24 (words)

        .globl  lines_frame
lines_frame:                            | region: lines_setup
        lea     FP.w,%a5
| S1 = NONE, S2 = -1 everywhere
        movea.l #S1H,%a0
        move.l  #NONE*0x01010101,%d0
        moveq   #-1,%d1
        move.w  #(CW*CH+3)/4-1,%d7
1:      move.l  %d0,S1H-S1H(%a0)
        move.l  %d1,S2H-S1H(%a0)
        move.l  %d0,S1V-S1H(%a0)
        move.l  %d1,S2V-S1H(%a0)
        addq.l  #4,%a0
        dbra    %d7,1b
        lea     ROWN(%a5),%a0
        moveq   #0,%d0
        moveq   #24,%d7
1:      move.w  %d0,(%a0)+
        add.w   #CW,%d0
        dbra    %d7,1b
        move.l  #FREC,LFACE(%a5)
        move.w  NFREC(%a5),LNF(%a5)
        bra     lnext
lface:  movea.l LFACE(%a5),%a2
        move.l  (%a2),LA(%a5)
        move.b  6(%a2),FSX+1(%a5)       | load the face into the shared scratch
        move.b  7(%a2),FSY+1(%a5)
        move.b  8(%a2),FSZ+1(%a5)
        clr.b   FSX(%a5)
        clr.b   FSY(%a5)
        clr.b   FSZ(%a5)
        move.w  18(%a2),FSF(%a5)
        move.w  12(%a2),FSPL(%a5)
        smi     FSSG(%a5)
        move.b  11(%a2),FSPC+1(%a5)
        clr.b   FSPC(%a5)
        move.w  FSF(%a5),%d0
        lsl.w   #4,%d0
        lea     facetab(%pc),%a0
        adda.w  %d0,%a0
        move.l  %a0,FSTAB(%a5)
        move.w  FSZ(%a5),%d0
        lsl.w   #5,%d0
        add.w   FSY(%a5),%d0
        lsl.w   #5,%d0
        add.w   FSX(%a5),%d0
        move.w  %d0,LIDX(%a5)
| four sides: (q,r) = (b,c), (c,b); lower and upper
        move.w  2(%a0),LQ2(%a5)
        move.w  4(%a0),LR2(%a5)
        move.l  6(%a0),LQA(%a5)         | TT offsets [q][a], [a][q]
        move.l  10(%a0),LRA(%a5)        | [r][a], [a][r]
        bsr     lpair
        movea.l FSTAB(%a5),%a0
        move.w  4(%a0),LQ2(%a5)
        move.w  2(%a0),LR2(%a5)
        move.l  10(%a0),LQA(%a5)
        move.l  6(%a0),LRA(%a5)
        bsr     lpair
        addi.l  #64,LFACE(%a5)
lnext:  subq.w  #1,LNF(%a5)
        bpl     lface
        bra     lcombine

lpair:  clr.w   LWH(%a5)
        bsr     lside
        move.w  #1,LWH(%a5)
        bra     lside

| lside: one side of the face: neighbour test, then the segment if it is a
| boundary.
        .globl  lside
lside:                                  | region: lines_neighbour
        movea.l LFACE(%a5),%a2
        move.w  LQ2(%a5),%d1
        lea     stride3(%pc),%a0
        move.w  0(%a0,%d1.w),%d2        | stride along q
        move.w  #-1,LSTEP(%a5)
        tst.w   LWH(%a5)
        beq     1f
        move.w  #1,LSTEP(%a5)
        bra     2f
1:      neg.w   %d2
2:      tst.b   10(%a2)
        bne     lseg                    | near: its own surface, always a boundary
        movea.l #MAPB,%a1
        move.w  LIDX(%a5),%d0
        add.w   %d2,%d0                 | neighbour block
        move.b  0(%a1,%d0.w),%d3
        beq     lseg                    | empty
        cmp.b   #0xff,%d3
        beq     lseg                    | outside
        movea.l FSTAB(%a5),%a0
        move.w  (%a0),%d4
        lea     stride3(%pc),%a3
        move.w  0(%a3,%d4.w),%d4        | stride along a
        btst    #0,FSF+1(%a5)
        bne     3f
        neg.w   %d4
3:      add.w   %d0,%d4
        tst.b   0(%a1,%d4.w)
        bne     lseg                    | its face is covered
        cmp.b   5(%a2),%d3
        bne     lseg                    | another colour
| distance^2 to the neighbour: (u +- 1)^2 = u^2 +- 2u + 1 on axis q
        move.w  14(%a2),%d4             | gb
        cmp.w   2(%a0),%d1
        beq     4f
        move.w  16(%a2),%d4             | gc
4:      add.w   #128,%d4
        ext.l   %d4
        moveq   #9,%d5
        asl.l   %d5,%d4                 | 512u
        tst.w   LSTEP(%a5)
        bpl     5f
        neg.l   %d4
5:      add.l   #0x10000,%d4
        add.l   20(%a2),%d4             | d2 of the neighbour
        cmp.l   #25<<16,%d4
        blt     lseg                    | close: seam lines, its own surface
        moveq   #0,%d5
        move.b  9(%a2),%d5              | shade
        lsl.w   #2,%d5
        add.w   14(%a0),%d5             | face*36
        lea     THR(%a5),%a3
        adda.w  %d5,%a3
        cmp.l   (%a3),%d4
        bgt     lseg                    | brighter neighbour... (darker)
        cmp.l   4(%a3),%d4
        ble     lseg
        rts                             | the same surface: not a boundary

| lseg: a boundary segment on line q = L (cell + which), r from r0 to r0+1.
        .globl  lseg
lseg:                                   | region: lines_segment
        move.w  LQ2(%a5),%d1
        move.w  FSX(%a5,%d1.w),%d0
        add.w   LWH(%a5),%d0
        move.w  %d0,LL(%a5)
        move.w  LR2(%a5),%d1
        move.w  FSX(%a5,%d1.w),LR0(%a5)
| its two ends: vertices of the face, from the projections vis kept.
| q = b: vertex numbers (which, which+2); q = c: (2*which, 2*which+1).
        movea.l FSTAB(%a5),%a2
        movea.l LFACE(%a5),%a0
        lea     24(%a0),%a0
        move.w  LWH(%a5),%d0
        move.w  LQ2(%a5),%d1
        cmp.w   2(%a2),%d1
        bne.s   1f
        mulu.w  #6,%d0                  | q = b
        lea     0(%a0,%d0.w),%a1
        lea     12(%a1),%a3
        bra.s   2f
1:      mulu.w  #12,%d0                 | q = c
        lea     0(%a0,%d0.w),%a1
        lea     6(%a1),%a3
2:      move.w  (%a1),%d0
        add.w   (%a3),%d0               | ends in front
        bne.s   3f
        rts                             | wholly behind: no corner ray reaches it
3:      cmp.w   #2,%d0
        bne     lclip
        movem.w 2(%a1),%d4-%d5          | both in front: box of the two
        movem.w 2(%a3),%d6-%d7
        move.w  %d4,PMINI(%a5)
        move.w  %d4,PMAXI(%a5)
        move.w  %d5,PMINJ(%a5)
        move.w  %d5,PMAXJ(%a5)
        move.w  %d6,%d4
        move.w  %d7,%d5
        bsr     minmax
        bra     lbox
| one end behind: clip it at the near plane (rare)
lclip:  move.w  #0x7fff,PMINI(%a5)
        move.w  #-0x8000,PMAXI(%a5)
        move.w  #0x7fff,PMINJ(%a5)
        move.w  #-0x8000,PMAXJ(%a5)
        movea.l %a1,%a4                 | (front flags of the two ends)
        lea     VB(%a5),%a0
        move.w  (%a2),%d0
        move.w  FSPC(%a5),0(%a0,%d0.w)
        move.w  LQ2(%a5),%d0
        move.w  LL(%a5),0(%a0,%d0.w)
        move.w  LR2(%a5),%d0
        move.w  LR0(%a5),0(%a0,%d0.w)
        movem.w VB(%a5),%d0-%d2         | end 0 (r0)
        tst.w   (%a4)
        beq.s   4f
        movem.w %d0-%d2,CL1(%a5)        | end 0 in front, end 1 behind
        movem.w 2(%a4),%d4-%d5
        bsr     minmax
        lea     CL2(%a5),%a1
        movem.w %d0-%d2,(%a1)
        move.w  LR2(%a5),%d3
        addq.w  #1,0(%a1,%d3.w)
        bra.s   5f
4:      movem.w %d0-%d2,CL2(%a5)        | end 0 behind, end 1 in front
        movem.w 2(%a3),%d4-%d5
        bsr     minmax
        lea     CL1(%a5),%a1
        movem.w %d0-%d2,(%a1)
        move.w  LR2(%a5),%d3
        addq.w  #1,0(%a1,%d3.w)
5:      bsr     clip
        bsr     minmax
        movea.l FSTAB(%a5),%a2
lbox:
| outer box: floor(min - 1/16) .. ceil(max + 1/16), clipped to the region
        move.w  PMINI(%a5),%d0
        subq.w  #1,%d0
        asr.w   #4,%d0
        cmp.w   RI0(%a5),%d0
        bge     5f
        move.w  RI0(%a5),%d0
5:      move.w  %d0,BI0(%a5)
        move.w  PMAXI(%a5),%d0
        add.w   #16,%d0
        asr.w   #4,%d0
        cmp.w   RI1(%a5),%d0
        ble     5f
        move.w  RI1(%a5),%d0
5:      move.w  %d0,BI1(%a5)
        move.w  PMINJ(%a5),%d0
        subq.w  #1,%d0
        asr.w   #4,%d0
        cmp.w   RJ0(%a5),%d0
        bge     5f
        move.w  RJ0(%a5),%d0
5:      move.w  %d0,BJ0(%a5)
        move.w  PMAXJ(%a5),%d0
        add.w   #16,%d0
        asr.w   #4,%d0
        cmp.w   RJ1(%a5),%d0
        ble     5f
        move.w  RJ1(%a5),%d0
5:      move.w  %d0,BJ1(%a5)
| affine values at (BI0,BJ0): F (line q = L), E0 (line r = r0), Da
        move.w  BI0(%a5),%d0
        mulu.w  #6,%d0
        lea     DCOL(%a5),%a0
        adda.w  %d0,%a0
        move.w  BJ0(%a5),%d0
        mulu.w  #6,%d0
        lea     DROW(%a5),%a1
        adda.w  %d0,%a1
        move.w  (%a2),%d0               | a*2
        move.w  0(%a0,%d0.w),%d5
        add.w   0(%a1,%d0.w),%d5        | Da
        move.w  %d5,LD0(%a5)
        move.w  LQ2(%a5),%d0
        move.w  0(%a0,%d0.w),%d1
        add.w   0(%a1,%d0.w),%d1        | Dq
        move.w  LR2(%a5),%d0
        move.w  0(%a0,%d0.w),%d3
        add.w   0(%a1,%d0.w),%d3        | Dr
        muls.w  FSPL(%a5),%d1
        move.w  LL(%a5),%d2
        lsl.w   #8,%d2
        move.w  LQ2(%a5),%d0
        sub.w   P(%a5,%d0.w),%d2        | gL
        move.w  %d5,%d4
        muls.w  %d2,%d4
        sub.l   %d4,%d1
        move.l  %d1,LF0(%a5)
        muls.w  FSPL(%a5),%d3
        move.w  LR0(%a5),%d2
        lsl.w   #8,%d2
        move.w  LR2(%a5),%d0
        sub.w   P(%a5,%d0.w),%d2        | g at r0
        move.w  %d5,%d4
        muls.w  %d2,%d4
        sub.l   %d4,%d3
        move.l  %d3,LE0(%a5)
| steps per corner across (V = RX, TT+900) and down (V = UY, TT+1800):
| dF = TT[V][q][a][pc] - TT[V][a][q][L], dE = TT[V][r][a][pc] - TT[V][a][r][r0]
        move.w  #900,%d6
        bsr     lsteps
        move.l  %d1,LFX(%a5)
        move.l  %d3,LEX(%a5)
        move.w  (%a2),%d0
        move.w  RX(%a5,%d0.w),LDX(%a5)
        move.w  #1800,%d6
        bsr     lsteps
        move.l  %d1,LFY(%a5)
        move.l  %d3,LEY(%a5)
        move.w  (%a2),%d0
        move.w  UY(%a5,%d0.w),LDY(%a5)

        .globl  lsweep
lsweep:                                 | region: lines_sweep
| columns: each crosses the line on at most one vertical side.
| d0 F, d1 E0, d2 Da at (d4 = i, d3 = j); a1/a2 F/E0 per row (inner),
| a3/a4 per column (outer); Da steps in DSIN / DSOUT.
        move.w  BJ1(%a5),%d0
        subq.w  #1,%d0
        cmp.w   BJ0(%a5),%d0
        blt     lrows                   | one row: no vertical sides
        move.w  %d0,SMAX(%a5)
        move.w  #1,SKIND(%a5)
        movea.l LFY(%a5),%a1
        movea.l LEY(%a5),%a2
        movea.l LFX(%a5),%a3
        movea.l LEX(%a5),%a4
        move.w  LDY(%a5),DSIN(%a5)
        move.w  LDX(%a5),DSOUT(%a5)
        move.w  BI0(%a5),%d4
        move.w  BJ0(%a5),%d3
        move.w  BI1(%a5),-(%sp)
        move.w  BJ0(%a5),-(%sp)
        bsr     lsweep1
        addq.l  #4,%sp
| rows: each crosses the line on at most one horizontal side
lrows:  move.w  BI1(%a5),%d0
        subq.w  #1,%d0
        cmp.w   BI0(%a5),%d0
        blt     lsegdone
        move.w  %d0,SMAX(%a5)
        clr.w   SKIND(%a5)
        movea.l LFX(%a5),%a1
        movea.l LEX(%a5),%a2
        movea.l LFY(%a5),%a3
        movea.l LEY(%a5),%a4
        move.w  LDX(%a5),DSIN(%a5)
        move.w  LDY(%a5),DSOUT(%a5)
        move.w  BJ0(%a5),%d4
        move.w  BI0(%a5),%d3
        move.w  BJ1(%a5),-(%sp)
        move.w  BI0(%a5),-(%sp)
        bsr     lsweep1
        addq.l  #4,%sp
lsegdone:
        rts

| lsweep1: one sweep. Stack: 4(sp) = cursor minimum, 6(sp) = outer maximum.
lsweep1:
        move.l  LF0(%a5),%d0
        move.l  LE0(%a5),%d1
        move.w  LD0(%a5),%d2
lsw:    move.l  %d0,%d5
        add.l   %a1,%d5                 | F at the next corner along
        tst.l   %d0
        beq.s   2f
        bmi.s   1f
        tst.l   %d5
        bmi.s   lswhit
        bra.s   3f
1:      tst.l   %d5
        bgt.s   lswhit
        bra.s   3f
2:      tst.l   %d5
        bne.s   lswhit
        bra.s   lswnext                 | parallel
3:      move.l  %a1,%d5                 | which way is the zero?
        eor.l   %d0,%d5
        bmi.s   4f
        cmp.w   4(%sp),%d3              | same signs: back one
        ble.s   lswnext
        subq.w  #1,%d3
        sub.l   %a1,%d0
        sub.l   %a2,%d1
        sub.w   DSIN(%a5),%d2
        bra.s   lsw
4:      cmp.w   SMAX(%a5),%d3           | opposite: forward one
        bge.s   lswnext
        addq.w  #1,%d3
        add.l   %a1,%d0
        add.l   %a2,%d1
        add.w   DSIN(%a5),%d2
        bra.s   lsw
lswhit: bsr     lcheck
lswnext:
        addq.w  #1,%d4
        cmp.w   6(%sp),%d4
        bgt.s   9f
        add.l   %a3,%d0
        add.l   %a4,%d1
        add.w   DSOUT(%a5),%d2
        bra.s   lsw
9:      rts

| lsteps: d6 = V offset in TT -> d1 = dF, d3 = dE for this segment
lsteps:
        lea     TT(%a5),%a3
        adda.w  %d6,%a3
        move.w  FSPC(%a5),%d2
        lsl.w   #2,%d2
        move.w  LQA(%a5),%d5
        add.w   %d2,%d5
        move.l  0(%a3,%d5.w),%d1        | TT[V][q][a][pc]
        move.w  LL(%a5),%d5
        lsl.w   #2,%d5
        add.w   LAQ(%a5),%d5
        sub.l   0(%a3,%d5.w),%d1        | dF
        move.w  LRA(%a5),%d5
        add.w   %d2,%d5
        move.l  0(%a3,%d5.w),%d3        | TT[V][r][a][pc]
        move.w  LR0(%a5),%d5
        lsl.w   #2,%d5
        add.w   LAR(%a5),%d5
        sub.l   0(%a3,%d5.w),%d3        | dE
        rts

| lcheck: the sweep found the line crossing a side: d0 F, d1 E0, d2 Da at
| its first corner; the second corner adds a1, a2, DSIN. SKIND 1: vertical
| side, corner (d4, d3); 0: horizontal, corner (d3, d4). Records the
| crossing for whichever corner shows this face's surface, if it lies
| within the segment's ends. Keeps d0-d4, a1-a5; uses d5-d7, a0, a6.
        .globl  lcheck
lcheck:                                 | region: lines_check
        tst.w   SKIND(%a5)
        bne     1f
        move.w  %d4,%d5                 | horizontal: i = d3, j = d4
        add.w   %d5,%d5
        lea     ROWN(%a5),%a6
        move.w  0(%a6,%d5.w),%d5
        add.w   %d3,%d5
        bra     2f
1:      move.w  %d3,%d5                 | vertical: i = d4, j = d3
        add.w   %d5,%d5
        lea     ROWN(%a5),%a6
        move.w  0(%a6,%d5.w),%d5
        add.w   %d4,%d5
2:      move.w  %d5,SN1(%a5)
        ext.l   %d5
        lsl.l   #4,%d5
        movea.l #CREC,%a0
        adda.l  %d5,%a0                 | corner 1
        lea     16(%a0),%a6
        tst.w   SKIND(%a5)
        beq     3f
        lea     16*CW-16(%a6),%a6       | corner 2
3:      move.l  (%a0),%d5
        cmp.l   (%a6),%d5
        beq     99f                     | same surface: no edge here
        moveq   #0,%d6
        cmp.l   LA(%a5),%d5
        bne     4f
        moveq   #1,%d6
4:      move.l  (%a6),%d5
        cmp.l   LA(%a5),%d5
        bne     5f
        addq.w  #2,%d6
5:      tst.w   %d6
        beq     99f                     | neither corner shows this face
        move.w  %d6,C12(%a5)
        move.l  %d0,%d6                 | s = F1 / (F1 - F2), F2 = F1 + step
        move.l  %a1,%d7
        neg.l   %d7
        FSLOTDD %d5
        cmp.w   #NONE,%d5
        beq     99f
        move.w  %d5,SS(%a5)
| within the ends? v = s*E0 (e = 0) and -s*(E0 - 256*Da) (e = 1), >= 0
        move.l  %d1,%d6                 | e = 0
        move.l  %d1,%d5
        add.l   %a2,%d5
        tst.b   FSSG(%a5)
        beq     6f
        neg.l   %d6
        neg.l   %d5
6:      bsr     lend
        bne     99f
        move.w  %d2,%d7                 | e = 1
        ext.l   %d7
        asl.l   #8,%d7
        move.l  %d1,%d6
        sub.l   %d7,%d6                 | E1 at corner 1
        move.w  %d2,%d7
        add.w   DSIN(%a5),%d7
        ext.l   %d7
        asl.l   #8,%d7
        move.l  %d1,%d5
        add.l   %a2,%d5
        sub.l   %d7,%d5                 | E1 at corner 2
        tst.b   FSSG(%a5)
        bne     7f
        neg.l   %d6
        neg.l   %d5
7:      bsr     lend
        bne     99f
| record it
        move.w  SN1(%a5),%d6
        movea.l #S1H,%a0
        tst.w   SKIND(%a5)
        beq     8f
        movea.l #S1V,%a0
8:      adda.w  %d6,%a0
        move.w  SS(%a5),%d5
        btst    #0,C12+1(%a5)
        beq     10f
        cmp.b   (%a0),%d5               | corner 1 shows it: first crossing
        bge     10f
        move.b  %d5,(%a0)
10:     btst    #1,C12+1(%a5)
        beq     99f
        cmp.b   0x400(%a0),%d5          | corner 2 shows it: last crossing
        ble     99f
        move.b  %d5,0x400(%a0)
99:     rts

| lend: v1 (d6), v2 (d5) for one end. Z set if the crossing SS is within.
lend:
        tst.l   %d6
        bmi     2f
        tst.l   %d5
        bpl     8f                      | both inside
        move.l  %d6,%d7                 | inside up to se
        sub.l   %d5,%d7
        FSLOTDD %d5
        cmp.w   #NONE,%d5
        beq     8f
        cmp.w   SS(%a5),%d5
        blt     9f                      | s > se
        bra     8f
2:      tst.l   %d5
        bmi     9f                      | both outside
        move.l  %d6,%d7                 | inside from se on
        sub.l   %d5,%d7
        FSLOTDD %d5
        cmp.w   #NONE,%d5
        beq     9f
        cmp.w   SS(%a5),%d5
        bgt     9f                      | s < se
8:      moveq   #0,%d7                  | Z = 1: within
        rts
9:      moveq   #1,%d7
        rts

| lcombine: every side of the view whose corners differ gets its crossing,
| combined from S1/S2 as crossAt() does.
        .globl  lcombine
lcombine:                               | region: lines_combine
        clr.w   SKIND(%a5)
        bsr     lpass
        move.w  #1,SKIND(%a5)
        bra     lpass

lpass:  move.w  RJ0(%a5),SJ(%a5)
1:      move.w  RI0(%a5),SI(%a5)
        move.w  SJ(%a5),%d0
        mulu.w  #CW,%d0
        add.w   RI0(%a5),%d0
        move.w  %d0,%d4                 | n1
        lsl.l   #4,%d0
        movea.l #CREC,%a0
        adda.l  %d0,%a0
        move.w  RI1(%a5),%d7
        sub.w   RI0(%a5),%d7            | sides in the row - 1 (across: one fewer)
        movea.l %a0,%a1
        lea     16(%a1),%a1
        movea.l #EH,%a2
        movea.l #S1H,%a3
        tst.w   SKIND(%a5)
        bne     2f
        subq.w  #1,%d7
        bra     3f
2:      move.w  SJ(%a5),%d0
        cmp.w   RJ1(%a5),%d0
        bge     8f                      | no vertical sides below the last row
        lea     16*CW-16(%a1),%a1
        movea.l #EV,%a2
        movea.l #S1V,%a3
3:      adda.w  %d4,%a2
        adda.w  %d4,%a3
4:      move.l  (%a0),%d0
        cmp.l   (%a1),%d0
        bne     5f
        clr.b   (%a2)+                  | corners agree: no edge
6:      addq.l  #1,%a3
        lea     16(%a0),%a0
        lea     16(%a1),%a1
        addq.w  #1,%d4
        dbra    %d7,4b
        bra     7f
5:      movem.l %d4/%d7/%a0-%a3,-(%sp)
        bsr     lcomb1
        movem.l (%sp)+,%d4/%d7/%a0-%a3
        add.b   %d0,%d0
        addq.b  #1,%d0
        move.b  %d0,(%a2)+
        bra     6b
7:      addq.w  #1,SJ(%a5)
        move.w  SJ(%a5),%d0
        cmp.w   RJ1(%a5),%d0
        ble     1b
8:      rts

| lcomb1: one side: a0/a1 = its corners, a3 = its S1 byte (S2 at +0x400),
| d4 = n1. Returns d0 = slot 0..3.
lcomb1:
        moveq   #0,%d0
        move.b  (%a3),%d0               | s1 (NONE if no crossing)
        move.b  0x400(%a3),%d1
        ext.w   %d1
        bpl     1f
        moveq   #0,%d1                  | no crossing from corner 2: s2 = 0
1:      move.b  4(%a0),%d2
        cmp.b   4(%a1),%d2
        bne     2f
        move.b  11(%a0),%d2
        cmp.b   11(%a1),%d2
        bne     2f
        lsr.w   #K-2,%d0                | same flat wall: corner 1's crossing
        bra     9f
2:      cmp.w   %d1,%d0
        bgt     3f
        add.w   %d1,%d0                 | s1 <= s2: the middle
        lsr.w   #K-1,%d0
        bra     9f
3:      move.w  %d0,%d2                 | both reach past: nearer at the middle
        add.w   %d1,%d2                 | m2 = s1 + s2
        move.w  %d4,%d3
        ext.l   %d3
        divu.w  #CW,%d3                 | j (low), i (high)
        move.l  %d3,%d5
        swap    %d5                     | i
        mulu.w  #6,%d5
        lea     DCOL(%a5),%a2
        adda.w  %d5,%a2
        mulu.w  #6,%d3
        lea     DROW(%a5),%a3
        adda.w  %d3,%a3
        lea     RX(%a5),%a4
        tst.w   SKIND(%a5)
        beq     4f
        lea     UY(%a5),%a4
4:      moveq   #0,%d3
        move.b  4(%a0),%d3
        lsr.w   #1,%d3
        add.w   %d3,%d3                 | a1*2
        move.w  0(%a4,%d3.w),%d5
        muls.w  %d2,%d5
        asr.l   #K+1,%d5
        add.w   0(%a2,%d3.w),%d5
        add.w   0(%a3,%d3.w),%d5        | Da1(m)
        moveq   #0,%d3
        move.b  4(%a1),%d3
        lsr.w   #1,%d3
        add.w   %d3,%d3                 | a2*2
        move.w  0(%a4,%d3.w),%d6
        muls.w  %d2,%d6
        asr.l   #K+1,%d6
        add.w   0(%a2,%d3.w),%d6
        add.w   0(%a3,%d3.w),%d6        | Da2(m)
        muls.w  14(%a1),%d5             | X1 = Da1(m) * pl2
        muls.w  14(%a0),%d6             | X2 = Da2(m) * pl1
        move.w  14(%a0),%d7
        move.w  14(%a1),%d3
        eor.w   %d3,%d7
        bmi     5f
        cmp.l   %d6,%d5
        bge     6f
        move.w  %d1,%d0
        bra     6f
5:      cmp.l   %d6,%d5
        ble     6f
        move.w  %d1,%d0
6:      lsr.w   #K-2,%d0
9:      moveq   #3,%d1
        cmp.w   %d1,%d0
        bls     10f
        move.w  %d1,%d0
10:     rts

| ===========================================================================
| tiles_frame: per tile, a plane B solid tile and maybe a plane A edge tile,
| as the prototype's tile(). Reads CREC and EH/EV; writes NTB/NTA (words,
| VDP-style: palette in bits 13-14, flips in 11-12, tile index in 0-10, and
| bit 15 marks a plane A tile as present). Edge tiles come from a 2048-entry
| shape table (LUT) giving each shape's tile index (*8, plus the colour
| level) and flips. Can run on either CPU.
        .equ    LUT,    0x1F000
        .equ    TFP,    5376            | tiles scratch (off a5)
        .equ    TK,     TFP+0           | tile's corner number
        .equ    TQ,     TFP+2           | 4 side crossings (bytes)
        .equ    TDIF,   TFP+6           | 6 pair differences (longs)
        .equ    TJ,     TFP+30
        .equ    TI,     TFP+32
        .equ    SOLID,  2040
        .equ    TBEST,  TFP+34
        .equ    TCOR,   TFP+36

        .globl  tiles_frame
tiles_frame:                            | region: tiles
        lea     FP.w,%a5
        move.w  RJ0(%a5),TJ(%a5)
trow:   move.w  TJ(%a5),%d0
        cmp.w   RJ1(%a5),%d0
        bge     tdone
        mulu.w  #CW,%d0
        add.w   RI0(%a5),%d0
        move.w  %d0,TK(%a5)
        move.w  RI0(%a5),TI(%a5)
ttile:  move.w  TI(%a5),%d0
        cmp.w   RI1(%a5),%d0
        bge     tnextrow
        move.w  TK(%a5),%d4             | k
        movea.l #EH,%a0
        movea.l #EV,%a1
        adda.w  %d4,%a0
        adda.w  %d4,%a1
| fast path: no crossings on any side (most tiles)
        move.b  (%a0),%d0
        or.b    CW(%a0),%d0
        or.b    (%a1),%d0
        or.b    1(%a1),%d0
        bne.s   tslow
        move.w  %d4,%d0
        ext.l   %d0
        lsl.l   #4,%d0
        movea.l #CREC,%a2
        adda.l  %d0,%a2
        moveq   #0,%d0
        move.b  5(%a2),%d0              | colour 1..3
        lsl.w   #3,%d0
        add.b   9(%a2),%d0              | + shade
        add.w   %d0,%d0
        add.w   %d4,%d4
        movea.l #NTB,%a0
        move.w  solidw-16(%pc,%d0.w),0(%a0,%d4.w)
        movea.l #NTA,%a0
        clr.w   0(%a0,%d4.w)
        addq.w  #1,TK(%a5)
        addq.w  #1,TI(%a5)
        bra.s   ttile
| plane B words for colour 1..3, level 0..7
solidw:
        .irp    pal, 0, 1, 2
        .irp    lev, 0, 1, 2, 3, 4, 5, 6, 7
        .word   (\pal<<13)+SOLID+\lev
        .endr
        .endr
tslow:  move.w  TK(%a5),%d4
        movea.l #EH,%a0
        movea.l #EV,%a1
        move.b  0(%a0,%d4.w),%d0        | top
        move.b  1(%a1,%d4.w),%d1        | right
        move.b  CW(%a0,%d4.w),%d2       | bottom
        move.b  0(%a1,%d4.w),%d3        | left
        move.b  %d0,TQ(%a5)
        move.b  %d1,TQ+1(%a5)
        move.b  %d2,TQ+2(%a5)
        move.b  %d3,TQ+3(%a5)
        moveq   #0,%d5                  | side mask
        tst.b   %d0
        beq.s   1f
        bset    #0,%d5
1:      tst.b   %d1
        beq.s   1f
        bset    #1,%d5
1:      tst.b   %d2
        beq.s   1f
        bset    #2,%d5
1:      tst.b   %d3
        beq.s   1f
        bset    #3,%d5
1:      move.w  %d4,%d0
        ext.l   %d0
        lsl.l   #4,%d0
        movea.l #CREC,%a2
        adda.l  %d0,%a2                 | corner 0 (top left)
        move.b  sidecount(%pc,%d5.w),%d6
        cmp.b   #2,%d6
        bge.s   tedge
| fewer than two crossings: corner 0's colour, plane B only
        moveq   #0,%d0
        move.b  5(%a2),%d0
        subq.b  #1,%d0
        moveq   #0,%d1
        move.b  9(%a2),%d1
        bsr     tputb
        moveq   #0,%d0
        bra     tputa
sidecount: .byte 0,1,1,2,1,2,2,3,1,2,2,3,2,3,3,4
        .even
| two or more: split the corners, nearer group in plane A
tedge:  lea     16(%a2),%a3             | corner 1 (top right)
        lea     16*CW+16(%a2),%a4       | corner 2 (bottom right)
        lea     16*CW(%a2),%a6          | corner 3 (bottom left)
        cmp.b   #2,%d6
        bgt.s   tmulti
        lea     pairfirst(%pc),%a0      | the two sides, in order
        moveq   #0,%d6
        move.b  0(%a0,%d5.w),%d6        | A
        lea     pairsecond(%pc),%a0
        moveq   #0,%d7
        move.b  0(%a0,%d5.w),%d7        | B
        bra     tsplit
| three or four: the split that loses the least colour
tmulti: movem.l %a2-%a4/%a6,-(%sp)
        lea     TDIF(%a5),%a0
        movea.l %a2,%a1                 | pairs (0,1) (0,2) (0,3) (1,2) (1,3) (2,3)
        movea.l %a3,%a2
        bsr     tdiff
        movea.l (%sp),%a1
        movea.l 8(%sp),%a2
        bsr     tdiff
        movea.l (%sp),%a1
        movea.l 12(%sp),%a2
        bsr     tdiff
        movea.l 4(%sp),%a1
        movea.l 8(%sp),%a2
        bsr     tdiff
        movea.l 4(%sp),%a1
        movea.l 12(%sp),%a2
        bsr     tdiff
        movea.l 8(%sp),%a1
        movea.l 12(%sp),%a2
        bsr     tdiff
        movem.l (%sp)+,%a2-%a4/%a6
        lea     splits(%pc),%a0         | (A, B, same-group pair mask) per split
        moveq   #-1,%d3                 | best v (unsigned max)
        moveq   #5,%d2
2:      move.b  (%a0)+,%d0              | A
        move.b  (%a0)+,%d1              | B
        move.b  (%a0)+,%d4              | mask
        addq.l  #1,%a0
        btst    %d0,%d5                 | both sides crossed?
        beq.s   4f
        btst    %d1,%d5
        beq.s   4f
        moveq   #0,%d7                  | v = sum of same-group differences
        lea     TDIF(%a5),%a1
        moveq   #5,%d6
3:      lsr.b   #1,%d4
        bcc.s   5f
        add.l   (%a1),%d7
5:      addq.l  #4,%a1
        dbra    %d6,3b
        cmp.l   %d3,%d7
        bcc.s   4f                      | not better (first best wins)
        move.l  %d7,%d3
        move.b  %d0,TBEST(%a5)
        move.b  %d1,TBEST+1(%a5)
4:      dbra    %d2,2b
        moveq   #0,%d6
        move.b  TBEST(%a5),%d6
        moveq   #0,%d7
        move.b  TBEST+1(%a5),%d7
| tsplit: sides A (d6) < B (d7). Group 1 = corners A+1..B, group 2 has 0.
tsplit: move.w  %d6,%d0
        addq.w  #1,%d0                  | g1's first corner
        lsl.w   #2,%d0
        lea     TCOR(%a5),%a0
        move.l  %a2,(%a0)
        move.l  %a3,4(%a0)
        move.l  %a4,8(%a0)
        move.l  %a6,12(%a0)
        movea.l 0(%a0,%d0.w),%a1        | ca = c[A+1]
        move.w  %d6,%d5
        addq.w  #1,%d5                  | corner index of g1's first
| nearer_first(ca, cb = c[0]): ca farther? (ca.pl*cb.Da > cb.pl*ca.Da)
        move.w  14(%a1),%d0
        muls.w  12(%a2),%d0             | ca.pl * cb.Da
        move.w  14(%a2),%d1
        muls.w  12(%a1),%d1             | cb.pl * ca.Da
        move.w  12(%a1),%d2
        move.w  12(%a2),%d3
        eor.w   %d3,%d2
        bmi.s   6f
        cmp.l   %d1,%d0
        ble.s   7f
        bra.s   8f
6:      cmp.l   %d1,%d0
        bge.s   7f
8:      exg     %a1,%a2                 | ca is farther: groups swap
        moveq   #0,%d5
7:      moveq   #0,%d0                  | near = a1, far = a2
        move.b  5(%a1),%d0
        subq.b  #1,%d0                  | pn
        moveq   #0,%d1
        move.b  9(%a1),%d1              | n
        moveq   #0,%d2
        move.b  5(%a2),%d2
        subq.b  #1,%d2                  | pf
        moveq   #0,%d3
        move.b  9(%a2),%d3              | f
        moveq   #0,%d4                  | line: same colour and level
        cmp.w   %d0,%d2
        bne.s   1f
        cmp.w   %d1,%d3
        bne.s   1f
        moveq   #1,%d4
1:      movem.w %d0-%d1/%d4,-(%sp)
        move.w  %d2,%d0
        move.w  %d3,%d1
        bsr     tputb                   | plane B: the far colour
        movem.w (%sp)+,%d0-%d1/%d4
        tst.w   %d4
        beq.s   9f
        tst.w   %d1
        bne.s   9f
        moveq   #0,%d0                  | a seam line at the darkest level: none
        bra     tputa
9:      move.w  %d6,%d2                 | key = A<<9 | qA>>1<<7 | B<<5 | qB>>1<<3 | g1<<1 | line
        lsl.w   #2,%d2
        lea     TQ(%a5),%a0
        moveq   #0,%d3
        move.b  0(%a0,%d6.w),%d3
        lsr.w   #1,%d3
        or.w    %d3,%d2
        lsl.w   #2,%d2
        or.w    %d7,%d2
        lsl.w   #2,%d2
        move.b  0(%a0,%d7.w),%d3
        lsr.w   #1,%d3
        or.w    %d3,%d2
        lsl.w   #2,%d2
        or.w    %d5,%d2
        add.w   %d2,%d2
        or.w    %d4,%d2
        add.w   %d2,%d2
        lea     LUT,%a0
        move.w  0(%a0,%d2.w),%d2        | flips + tile index*8
        sub.w   %d4,%d1
        add.w   %d1,%d2                 | colour level
        ror.w   #3,%d0
        or.w    %d0,%d2                 | palette in bits 13-14
        bset    #15,%d2
        move.w  %d2,%d0
| tputa: plane A word d0 for tile TK; next tile
tputa:  move.w  TK(%a5),%d4
        add.w   %d4,%d4
        movea.l #NTA,%a0
        move.w  %d0,0(%a0,%d4.w)
        addq.w  #1,TK(%a5)
        addq.w  #1,TI(%a5)
        bra     ttile
tnextrow:
        addq.w  #1,TJ(%a5)
        bra     trow
tdone:  rts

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

| tdiff: difference of corners a1, a2 -> (a0)+, as the prototype's diff():
| |lum a - lum b| * 10 + 88000 if colours differ + 6600 if surfaces differ
tdiff:  moveq   #0,%d0
        move.b  5(%a1),%d0
        subq.b  #1,%d0
        lsl.w   #3,%d0
        add.b   9(%a1),%d0
        add.w   %d0,%d0
        moveq   #0,%d1
        move.b  5(%a2),%d1
        subq.b  #1,%d1
        lsl.w   #3,%d1
        add.b   9(%a2),%d1
        add.w   %d1,%d1
        lea     lumtab(%pc),%a6
        move.w  0(%a6,%d0.w),%d0
        sub.w   0(%a6,%d1.w),%d0
        bpl.s   1f
        neg.w   %d0
1:      mulu.w  #10,%d0
        move.b  5(%a1),%d1
        cmp.b   5(%a2),%d1
        beq.s   2f
        add.l   #88000,%d0
2:      move.l  (%a1),%d1
        cmp.l   (%a2),%d1
        beq.s   3f
        add.l   #6600,%d0
3:      move.l  %d0,(%a0)+
        rts

| for a 2-crossing side mask: the first and second crossed side
pairfirst:  .byte 0,0,0,0,0,0,1,0,0,0,1,0,2,0,0,0
pairsecond: .byte 0,0,0,1,0,2,2,0,0,3,3,0,3,0,0,0
| splits in the prototype's order: (A, B, same-group mask over the pairs
| (0,1) (0,2) (0,3) (1,2) (1,3) (2,3), pad). Group 1 = corners A+1..B.
splits:
        .byte   0, 1, 38, 0
        .byte   0, 2, 12, 0
        .byte   0, 3, 56, 0
        .byte   1, 2, 21, 0
        .byte   1, 3, 33, 0
        .byte   2, 3, 11, 0
| LUM100[palette][level]: brightness * 100
lumtab:
        .word   572, 5200, 6250, 9185, 11736, 12961, 15633, 21080
        .word   572, 3640, 4025, 6409, 9680, 11640, 14650, 21631
        .word   572, 2132, 3182, 7505, 8345, 11250, 14300, 19382
        .word   0, 5585, 11908, 21139, 11290, 17798, 25500, 9019
