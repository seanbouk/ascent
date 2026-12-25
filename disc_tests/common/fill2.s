| Row-span filler for polygons that tile the screen (the bitmap front end's exact window
| clipping makes them tile it, with no overlap). Same input as harness/bitmap/kernels/fill.s:
| at POLYS, word count, then per polygon byte colour, byte n, n x (word x, word y) in 12.4,
| clockwise (y down), inside 0..4096 x 0..2560. Output: 4bpp bitmap at BITMAP, PITCH a row.
|
| Pass 1: for each polygon only its LEFT edge chain is stepped; each row it covers gets an
| entry (x << 4 | colour). Pass 2: each row's entries are sorted by x and every span runs
| from its x to the next entry's x (the first from 0, the last to 256). Right edges are never
| needed, and a span always meets its neighbour, so there can be no cracks.
| Rounding as fill.s: rows (y + 7) >> 4, x = (acc + 0x7FFF) >> 16.

        .ifndef POLYS
        .equ POLYS,  0x30000
        .endif
        .ifndef BITMAP
        .equ BITMAP, 0x0C0000
        .endif
        .ifndef ROWBUF
        .equ ROWBUF, 0x38000
        .endif
        .equ PITCH,  256
        .equ MAXE,   48                     | entries a row (polygons crossing one row)
        .equ ROWS,   ROWBUF                 | 160 x MAXE words
        .equ PTR,    ROWBUF + 160*MAXE*2    | 160 longs: next free entry of each row

        .text
        .globl bm_frame2
bm_frame2:
        movem.l d2-d7/a2-a6,-(sp)
        lea     PTR,a0
        lea     ROWS,a1
        moveq   #0,d0
        move.w  #160-1,d1
1:      move.w  d0,(a1)                 | sentinel (sorts before every entry)
        lea     2(a1),a2
        move.l  a2,(a0)+                | first entry slot
        lea     MAXE*2(a1),a1
        dbra    d1,1b
        lea     POLYS,a6
        move.w  (a6)+,d7
        bra     pnext

| ------------------------------------------------------------ pass 1
ploop:
        moveq   #0,d6
        move.b  (a6)+,d6                | colour (low nibble of each entry)
        moveq   #0,d5
        move.b  (a6)+,d5                | n
        | top (first minimum y) and bottom (first maximum y)
        move.w  d5,d1
        add.w   d1,d1
        add.w   d1,d1
        lea     0(a6,d1.w),a4           | end of the vertices
        move.l  a6,a0
        moveq   #0,d1                   | index
        moveq   #0,d2                   | top index
        moveq   #0,d3                   | bottom index
        move.w  2(a0),d4                | top y
        move.w  d4,d0                   | bottom y
1:      addq.l  #4,a0
        addq.w  #1,d1
        cmpa.l  a4,a0
        bcc     4f
        cmp.w   2(a0),d4
        ble     2f
        move.w  2(a0),d4
        move.w  d1,d2
2:      cmp.w   2(a0),d0
        bge     1b
        move.w  2(a0),d0
        move.w  d1,d3
        bra     1b
4:
        | left chain: from top, index - 1 (wrapping) until bottom
        move.w  d3,a5                   | bottom index
        move.w  d2,d4                   | current
lchain:
        cmp.w   a5,d4
        beq     pdone
        move.w  d4,d2                   | v0
        subq.w  #1,d4
        bpl     1f
        add.w   d5,d4
1:      move.w  d4,d3                   | v1
        bsr     edge                    | -> d0 acc, d1 slope, d2 rows, d3 first row; ble: none
        ble     lchain
        add.w   d3,d3
        add.w   d3,d3
        lea     PTR,a2
        adda.w  d3,a2                   | the first row's write pointer
        subq.w  #1,d2
2:      move.l  d0,d3
        swap    d3                      | x pixel
        lsl.w   #4,d3
        or.w    d6,d3
        move.l  (a2),a3
        move.w  d3,(a3)+
        move.l  a3,(a2)+
        add.l   d1,d0
        dbra    d2,2b
        bra     lchain
pdone:
        add.w   d5,d5
        add.w   d5,d5
        adda.w  d5,a6
pnext:
        dbra    d7,ploop

| ------------------------------------------------------------ pass 2
| Per row: append a terminator (x = 256), insertion-sort the entries (a sentinel 0 sits before
| the list), force the first entry's x to 0, then write each span [x_i, x_i+1) building each
| long in a register (d4) and storing it once.
        lea     ROWS,a1
        lea     PTR,a2
        lea     BITMAP,a0
        lea     lmask(pc),a3
        lea     colours(pc),a4
        move.w  #160-1,d7
rloop:
        move.l  (a2)+,a6                | end of this row's entries
        lea     2(a1),a5                | first entry
        cmpa.l  a5,a6
        beq     rnext                   | no entries
        move.w  #256<<4,(a6)            | terminator
        | insertion sort of [a5, a6)
        .globl  p2sort
p2sort:
        lea     2(a5),a5
1:      cmpa.l  a6,a5
        bcc     5f
        move.w  (a5)+,d3                | key
        lea     -2(a5),a3
2:      move.w  -2(a3),d2
        cmp.w   d3,d2
        bls     4f
        move.w  d2,(a3)
        subq.l  #2,a3
        bra     2b
4:      move.w  d3,(a3)
        bra     1b
5:
        .globl  p2span
p2span: lea     lmask(pc),a3
        lea     2(a1),a5
        andi.w  #15,(a5)                | the first span starts at 0
        move.l  a0,a6                   | output long pointer for the long being built
        moveq   #0,d4                   | the long being built
        moveq   #0,d6                   | its index (longs)
6:      move.w  (a5)+,d0                | entry: x0 << 4 | colour
        moveq   #15,d3
        and.w   d0,d3
        add.w   d3,d3
        add.w   d3,d3
        move.l  0(a4,d3.w),d3           | colour long
        lsr.w   #4,d0                   | x0
        move.w  (a5),d1
        lsr.w   #4,d1                   | x1
        cmp.w   #256,d0
        bcc     rnext                   | the terminator
        moveq   #7,d2
        and.w   d0,d2
        add.w   d2,d2
        add.w   d2,d2
        move.l  0(a3,d2.w),d2           | pixels x0.. of this long
        and.l   d2,d3                   | (colour part)
        not.l   d2
        and.l   d2,d4
        or.l    d3,d4                   | built long, pixels from x0 on in colour
        move.w  d1,d2
        lsr.w   #3,d2                   | long of x1
        cmp.w   d6,d2
        beq     6b                      | the span ends inside this long
        move.l  d4,(a6)+                | finish this long
        move.w  d2,d5
        sub.w   d6,d5
        subq.w  #1,d5                   | whole longs in between
        move.w  d2,d6
        moveq   #15,d3
        and.w   -2(a5),d3
        add.w   d3,d3
        add.w   d3,d3
        move.l  0(a4,d3.w),d4           | the next long starts in this colour
        add.w   d5,d5
        neg.w   d5
        jmp     8f(pc,d5.w)
        .globl  p2longs
p2longs:
        .rept 32
        move.l  d4,(a6)+
        .endr
8:      bra     6b
        .globl  p2next
rnext:
        lea     MAXE*2(a1),a1
        lea     PITCH(a0),a0
        dbra    d7,rloop
        movem.l (sp)+,d2-d7/a2-a6
        rts

| edge: d2 = v0 index, d3 = v1 index (a6 = vertices). Out: d2.w = rows (flags: ble = none),
| d3.w = first row, d0 = acc (16.16, pre-biased by 0x7FFF), d1 = slope. Keeps d4-d7, a0-a6.
edge:
        movem.l d4-d7/a1,-(sp)
        lsl.w   #2,d2
        lsl.w   #2,d3
        lea     0(a6,d2.w),a1           | v0
        move.w  2(a1),d0                | y0
        move.w  2(a6,d3.w),d1           | y1
        addq.w  #7,d1
        asr.w   #4,d1                   | re
        move.w  d0,d6
        addq.w  #7,d6
        asr.w   #4,d6                   | rs
        sub.w   d6,d1                   | rows
        ble     9f
        move.w  d1,-(sp)
        move.w  d6,-(sp)
        lsl.w   #4,d6
        addq.w  #8,d6
        sub.w   d0,d6                   | yfrac = rs*16 + 8 - y0
        move.w  2(a6,d3.w),d2
        sub.w   d0,d2                   | dy
        move.w  (a6,d3.w),d3
        move.w  (a1),d4                 | x0
        sub.w   d4,d3                   | dx
        move.w  d3,d0
        ext.l   d0
        asl.l   #8,d0
        divs    d2,d0                   | s88 = (dx << 8) / dy
        bvs     5f
        move.w  d0,d1
        muls    d6,d1                   | s88 * yfrac
        asl.l   #4,d1
        ext.l   d0
        asl.l   #8,d0                   | slope 16.16
        ext.l   d4
        lsl.l   #8,d4
        lsl.l   #4,d4                   | x0 << 12
        add.l   d4,d1                   | acc
        exg     d0,d1
        bra     6f
5:      move.w  d3,d0
        muls    d6,d0
        divs    d2,d0                   | q
        add.w   d0,d4
        ext.l   d4
        lsl.l   #8,d4
        lsl.l   #4,d4
        move.w  d3,d1
        ext.l   d1
        asl.l   #4,d1
        divs    d2,d1                   | s124
        bvc     7f
        moveq   #0,d1
7:      ext.l   d1
        lsl.l   #8,d1
        lsl.l   #4,d1
        move.l  d4,d0
6:      add.l   #0x7FFF,d0
        move.w  (sp)+,d3                | first row
        move.w  (sp)+,d2                | rows
        movem.l (sp)+,d4-d7/a1
        tst.w   d2
        rts
9:      move.w  d1,d2
        movem.l (sp)+,d4-d7/a1
        tst.w   d2
        rts

        .even
lmask:  .long 0xFFFFFFFF, 0x0FFFFFFF, 0x00FFFFFF, 0x000FFFFF
        .long 0x0000FFFF, 0x00000FFF, 0x000000FF, 0x0000000F
colours:
        .long 0x00000000, 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666, 0x77777777
        .long 0x88888888, 0x99999999, 0xAAAAAAAA, 0xBBBBBBBB, 0xCCCCCCCC, 0xDDDDDDDD, 0xEEEEEEEE, 0xFFFFFFFF
