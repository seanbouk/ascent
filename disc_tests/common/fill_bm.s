| Back end B: flat-shaded convex polygon filler for the sub CPU.
| Flight disc copy of harness/bitmap/kernels/fill.s: TUNED spans reach one pixel further
| right (clamped to 256), so neighbouring polygons whose shared edges differ by clipping
| rounding overlap by a pixel instead of leaving hairline cracks.
|
| Input at POLYS: word count, then per polygon: byte colour (0-15), byte n, n x (word x, word y)
| in 12.4 fixed point, clockwise on screen (y down), clipped to 0..256 x 0..160.
| Output: 4bpp linear bitmap at BITMAP, PITCH bytes a row, high nibble = left pixel. This is
| the layout the 1M Word RAM cell image view reads back as VDP tiles.
|
| Build with --defsym COVER=1 for front-to-back order with a coverage bitmask (one bit a
| pixel, 32 bytes a row); otherwise polygons are drawn in the order given (painter's order).
| bit-exact model: harness/bitmap/tools/bm_model.py fill_polys().

        | addresses can be overridden with --defsym (the disc test uses BITMAP=0x0C0000,
        | the sub CPU's 1M Word RAM bank). The code itself is position independent.
        .ifndef POLYS
        .equ POLYS,  0x10000
        .endif
        .ifndef COVBUF
        .equ COVBUF, 0x30000
        .endif
        .ifndef BITMAP
        .equ BITMAP, 0x40000
        .endif
        .equ PITCH,  256
        .ifndef COVER
        .equ COVER, 0
        .endif
        .ifndef TUNED
        .equ TUNED, 0
        .endif

| locals (a5 frame)
        .equ L_N,    0      | vertex count (word)
        .equ L_BOT,  2      | bottom vertex index (word)
        .equ L_IL,   4      | left chain vertex index
        .equ L_IR,   6      | right chain vertex index
        .equ L_CL,   8      | rows left on the left edge
        .equ L_CR,   10     | rows left on the right edge
        .equ L_NP,   12     | polygons left
        .equ L_SIZE, 16

        .text
        .globl bm_frame
bm_frame:
        movem.l d2-d7/a2-a6,-(sp)
        lea     -L_SIZE(sp),sp
        move.l  sp,a5
        lea     lmask(pc),a2
.if COVER
        | clear the coverage buffer: 160 rows x 32 bytes, 32 bytes a pass
        lea     COVBUF+160*32,a0
        moveq   #0,d0
        moveq   #0,d2
        moveq   #0,d3
        moveq   #0,d4
        moveq   #0,d5
        moveq   #0,d6
        moveq   #0,d7
        move.l  d0,a1
        move.w  #160-1,d1
1:      movem.l d0/d2-d7/a1,-(a0)
        dbra    d1,1b
        lea     expand(pc),a2
.endif
        lea     POLYS,a6
        move.w  (a6)+,d0
        move.w  d0,L_NP(a5)
        bra     poly_next

        .globl poly_start
poly_start:
        | a6 -> colour, n, vertices
        moveq   #0,d0
        move.b  (a6)+,d0            | colour 0-15
        move.l  d0,d1
        lsl.l   #4,d1
        or.l    d1,d0
        move.l  d0,d1
        lsl.l   #8,d1
        or.l    d1,d0
        move.l  d0,d1
        swap    d1
        or.l    d1,d0               | colour in every nibble
        move.l  d0,a3
        moveq   #0,d0
        move.b  (a6)+,d0
        move.w  d0,L_N(a5)
        | find the top (first minimum y) and bottom (first maximum y) vertices
        move.l  a6,a0
        moveq   #0,d1               | index
        moveq   #0,d2               | top index
        moveq   #0,d3               | bottom index
        move.w  2(a0),d4            | top y
        move.w  d4,d5               | bottom y
        subq.w  #2,d0               | n-2 more vertices to look at (n >= 3)
1:      addq.l  #4,a0
        addq.w  #1,d1
        move.w  2(a0),d6
        cmp.w   d4,d6
        bge     2f
        move.w  d6,d4
        move.w  d1,d2
2:      cmp.w   d5,d6
        ble     3f
        move.w  d6,d5
        move.w  d1,d3
3:      dbra    d0,1b
        move.w  d3,L_BOT(a5)
        | first row and its bitmap address
        addq.w  #7,d4
        asr.w   #4,d4
        move.w  d4,d0
        ext.l   d0
        lsl.l   #8,d0               | * PITCH (256); long, rows >= 128 pass 0x8000
        lea     BITMAP,a0
        adda.l  d0,a0
.if COVER
        move.w  d4,d0
        lsl.w   #5,d0
        lea     COVBUF,a4
        adda.w  d0,a4
.endif
        move.w  d2,L_IL(a5)
        move.w  d2,L_IR(a5)
        bsr     next_left
        bne     poly_done           | no rows
        move.l  d0,d2
        move.l  d1,d3
        bsr     next_right
        move.l  d0,d4
        move.l  d1,d5

        .globl row_loop
row_loop:
.if TUNED
        | accumulators come pre-biased by 0x7FFF (edge_setup) and clipping keeps spans
        | inside 0..256, so no rounding adds or clamps; the painter span is inlined
        move.l  d2,d0
        swap    d0                  | left pixel (inclusive)
        move.l  d4,d1
        swap    d1                  | right pixel (exclusive)
        cmp.w   #256,d1
        ble     1f
        move.w  #256,d1
1:      cmp.w   d1,d0
        bge     row_next
        moveq   #7,d6
        and.w   d0,d6               | m0
        moveq   #7,d7
        and.w   d1,d7               | m1
        lsr.w   #3,d0
        lsr.w   #3,d1
        sub.w   d0,d1               | n = L1-L0
        add.w   d0,d0
        add.w   d0,d0
        lea     0(a0,d0.w),a1
        add.w   d6,d6
        add.w   d6,d6
        add.w   d7,d7
        add.w   d7,d7
        tst.w   d1
        bne     2f
        move.l  0(a2,d6.w),d0       | inside one long
        move.l  0(a2,d7.w),d1
        not.l   d1
        and.l   d1,d0
        move.l  a3,d6
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)
        bra     row_next
2:      tst.w   d6
        beq     3f
        move.l  0(a2,d6.w),d0       | left partial long
        move.l  d1,a4
        move.l  a3,d6
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)+
        move.l  a4,d1
        subq.w  #1,d1
3:      move.l  a3,d6
        add.w   d1,d1
        neg.w   d1
        lea     tfill_end(pc),a4
        jmp     0(a4,d1.w)
        .rept 32
        move.l  d6,(a1)+
        .endr
tfill_end:
        tst.w   d7
        beq     row_next
        move.l  0(a2,d7.w),d0       | right partial long
        not.l   d0
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)
.else
        move.l  d2,d0
        add.l   #0x7FFF,d0
        swap    d0                  | left pixel (inclusive)
        move.l  d4,d1
        add.l   #0x7FFF,d1
        swap    d1                  | right pixel (exclusive)
        tst.w   d0
        bpl     1f
        moveq   #0,d0
1:      cmp.w   #256,d1
        ble     2f
        move.w  #256,d1
2:      cmp.w   d1,d0
        bge     row_next
        bsr     span
.endif
row_next:
        add.l   d3,d2
        add.l   d5,d4
        lea     PITCH(a0),a0
.if COVER
        lea     32(a4),a4
.endif
        subq.w  #1,L_CL(a5)
        bne     3f
        bsr     next_left
        bne     poly_done
        move.l  d0,d2
        move.l  d1,d3
3:      subq.w  #1,L_CR(a5)
        bne     row_loop
        bsr     next_right
        bne     poly_done
        move.l  d0,d4
        move.l  d1,d5
        bra     row_loop

poly_done:
        move.w  L_N(a5),d0
        lsl.w   #2,d0
        adda.w  d0,a6               | skip the vertices
poly_next:
        subq.w  #1,L_NP(a5)
        bcc     poly_start
        lea     L_SIZE(sp),sp
        movem.l (sp)+,d2-d7/a2-a6
        rts

| ---------------------------------------------------------------- edges
| next_left / next_right: move the chain to its next edge with rows.
| Out: Z clear (bne) when the bottom was reached; else d0 = acc, d1 = slope (16.16),
| and the chain's row count is stored.
        .globl edges
edges:
next_left:
        move.w  L_IL(a5),d0
1:      cmp.w   L_BOT(a5),d0
        beq     edge_end
        move.w  d0,d6               | v0
        subq.w  #1,d0
        bpl     2f
        add.w   L_N(a5),d0
2:      move.w  d0,L_IL(a5)
        move.w  d0,d7               | v1
        bsr     edge_setup
        ble     3f
        move.w  d6,L_CL(a5)
        moveq   #0,d6               | set Z
        rts
3:      move.w  L_IL(a5),d0
        bra     1b

next_right:
        move.w  L_IR(a5),d0
1:      cmp.w   L_BOT(a5),d0
        beq     edge_end
        move.w  d0,d6
        addq.w  #1,d0
        cmp.w   L_N(a5),d0
        bne     2f
        moveq   #0,d0
2:      move.w  d0,L_IR(a5)
        move.w  d0,d7
        bsr     edge_setup
        ble     3f
        move.w  d6,L_CR(a5)
.if TUNED
        add.l   #0x10000,d0         | one pixel further right (closes cracks)
.endif
        moveq   #0,d6
        rts
3:      move.w  L_IR(a5),d0
        bra     1b

edge_end:
        moveq   #1,d6               | clear Z
        rts

| edge_setup: d6 = v0 index, d7 = v1 index (a6 = vertex array).
| Out: d6.w = row count (flags set from it: ble means no rows), d0 = acc, d1 = slope.
| Uses d0, d1, d6, d7, a1.
edge_setup:
        lsl.w   #2,d6
        lsl.w   #2,d7
        lea     0(a6,d6.w),a1       | v0
        move.w  2(a1),d0            | y0
        move.w  2(a6,d7.w),d1       | y1
        addq.w  #7,d1
        asr.w   #4,d1               | re
        move.w  d0,d6
        addq.w  #7,d6
        asr.w   #4,d6               | rs
        sub.w   d6,d1               | count
        ble     9f
        movem.l d2-d5,-(sp)
        move.w  d1,-(sp)            | keep count
        lsl.w   #4,d6
        addq.w  #8,d6
        sub.w   d0,d6               | yfrac = rs*16+8-y0
        move.w  2(a6,d7.w),d2
        sub.w   d0,d2               | dy
        move.w  (a6,d7.w),d3
        move.w  (a1),d4             | x0
        sub.w   d4,d3               | dx
        move.w  d3,d0
        ext.l   d0
        asl.l   #8,d0
        divs    d2,d0               | s88 = (dx<<8)/dy
        bvs     5f
        move.w  d0,d1
        muls    d6,d1               | s88*yfrac
        asl.l   #4,d1
        ext.l   d0
        asl.l   #8,d0               | slope 16.16
        ext.l   d4
        lsl.l   #8,d4
        lsl.l   #4,d4               | x0 << 12
        add.l   d4,d1               | acc
        exg     d0,d1               | d0 = acc, d1 = slope
        bra     6f
5:      move.w  d3,d0
        muls    d6,d0               | dx*yfrac
        divs    d2,d0               | q (cannot overflow: yfrac < dy)
        add.w   d0,d4
        ext.l   d4
        lsl.l   #8,d4
        lsl.l   #4,d4               | acc = (x0+q) << 12
        move.w  d3,d1
        ext.l   d1
        asl.l   #4,d1
        divs    d2,d1               | s124 = (dx<<4)/dy
        bvc     7f
        moveq   #0,d1
7:      ext.l   d1
        lsl.l   #8,d1
        lsl.l   #4,d1
        move.l  d4,d0
6:
.if TUNED
        add.l   #0x7FFF,d0          | pre-bias for rounding (see row_loop)
.endif
        move.w  (sp)+,d6
        movem.l (sp)+,d2-d5
        tst.w   d6
        rts
9:      move.w  d1,d6               | no rows: count (<= 0) in d6, flags set
        rts

| ---------------------------------------------------------------- spans
| span: d0 = first pixel, d1 = end pixel (exclusive), 0 <= d0 < d1 <= 256.
| a0 = row address, a3 = colour long, a2 = mask table. Uses d0, d1, d6, d7, a1.
        .globl span
span:
.if COVER == 0
        moveq   #7,d6
        and.w   d0,d6               | m0
        moveq   #7,d7
        and.w   d1,d7               | m1
        lsr.w   #3,d0               | L0
        lsr.w   #3,d1               | L1
        sub.w   d0,d1               | n = L1-L0
        add.w   d0,d0
        add.w   d0,d0
        lea     0(a0,d0.w),a1
        add.w   d6,d6
        add.w   d6,d6
        add.w   d7,d7
        add.w   d7,d7
        tst.w   d1
        bne     2f
        | inside one long
        move.l  0(a2,d6.w),d0
        move.l  0(a2,d7.w),d1
        not.l   d1
        and.l   d1,d0
        move.l  a3,d6
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)
        rts
2:      tst.w   d6
        beq     3f
        move.l  0(a2,d6.w),d0       | left partial long
        move.l  a3,d6
        move.l  d1,-(sp)
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)+
        move.l  (sp)+,d1
        subq.w  #1,d1
3:      move.l  a3,d6
        add.w   d1,d1
        neg.w   d1
        lea     fill_end(pc),a4
        jmp     0(a4,d1.w)
        .rept 32
        move.l  d6,(a1)+
        .endr
fill_end:
        tst.w   d7
        beq     4f
        move.l  0(a2,d7.w),d0       | right partial long
        not.l   d0
        move.l  (a1),d1
        eor.l   d6,d1
        and.l   d0,d1
        eor.l   d1,(a1)
4:      rts
.else
        | front to back: write only pixels whose coverage bit is clear
        moveq   #7,d6
        and.w   d0,d6               | m0
        moveq   #7,d7
        and.w   d1,d7               | m1
        lsr.w   #3,d0               | L0
        lsr.w   #3,d1               | L1
        movem.l d2-d3/a5,-(sp)
        lea     0(a4,d0.w),a5       | coverage byte
        move.w  d0,d2
        add.w   d2,d2
        add.w   d2,d2
        lea     0(a0,d2.w),a1       | bitmap long
        sub.w   d0,d1               | n = L1-L0
        move.b  lmask_b(pc,d6.w),d2 | wanted bits in the first long
        tst.w   d1
        bne     1f
        move.b  lmask_b(pc,d7.w),d3
        not.b   d3
        and.b   d3,d2               | single long
        bsr     cov_long
        bra     9f
1:      bsr     cov_long
        subq.w  #1,d1
        beq     3f
2:      st      d2
        bsr     cov_long
        subq.w  #1,d1
        bne     2b
3:      tst.w   d7
        beq     9f
        move.b  lmask_b(pc,d7.w),d2
        not.b   d2
        bsr     cov_long
9:      movem.l (sp)+,d2-d3/a5
        rts
lmask_b:
        .byte   0xFF,0x7F,0x3F,0x1F,0x0F,0x07,0x03,0x01
| cov_long: d2.b = wanted bits for the long at (a1), coverage byte at (a5). Advances a1, a5.
cov_long:
        move.b  (a5),d3
        not.b   d3
        and.b   d3,d2               | wanted and not yet covered
        beq     8f
        or.b    d2,(a5)+
        addq.b  #1,d2               | 0xFF -> 0 (full long)
        bne     5f
        move.l  a3,(a1)+
        rts
5:      subq.b  #1,d2
        and.w   #0xFF,d2
        add.w   d2,d2
        add.w   d2,d2
        move.l  0(a2,d2.w),d0       | nibble mask
        move.l  a3,d6
        move.l  (a1),d3
        eor.l   d6,d3
        and.l   d0,d3
        eor.l   d3,(a1)+
        rts
8:      addq.l  #1,a5
        addq.l  #4,a1
        rts
.endif

        .globl tables
tables:
        .align  2
lmask:
        .long   0xFFFFFFFF,0x0FFFFFFF,0x00FFFFFF,0x000FFFFF
        .long   0x0000FFFF,0x00000FFF,0x000000FF,0x0000000F
.if COVER
expand:
        .irp b,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
        .irp c,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
        .long   (((\b>>3)&1)*0xF0000000)+(((\b>>2)&1)*0x0F000000)+(((\b>>1)&1)*0x00F00000)+((\b&1)*0x000F0000)+(((\c>>3)&1)*0x0000F000)+(((\c>>2)&1)*0x00000F00)+(((\c>>1)&1)*0x000000F0)+((\c&1)*0x0000000F)
        .endr
        .endr
.endif
