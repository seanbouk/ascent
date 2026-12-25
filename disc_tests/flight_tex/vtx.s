| Texture spike: camera coordinates and outcodes of one grid vertex (tex.c's cam_vert).
| void cam_vert_a(int i): vstamp[i] = frame; (x,y,z) = sums of the per-frame tables TX/TY/TZ
| (3 x 25 words each) at the vertex's grid coordinates; outcode bits: 1 z < NEAR (32),
| 2/4 x beyond +-6z, 8/16 y beyond +-6z, 32/64 x*152 beyond +-129z, 128 y*152 > 81z;
| vfr[i] = y*152 < -81z; vproj[i] = 0.

        .equ    NEAR, 32
        .text
        .globl  cam_vert_a
cam_vert_a:
        movem.l %d2-%d7/%a2,-(%sp)
        move.l  32(%sp),%d0                     | i
        move.w  %d0,%d1
        add.w   %d1,%d1                         | 2i
        lea     vstamp,%a0
        move.w  frame,0(%a0,%d1.w)
        move.w  %d0,%d2
        mulu    #6,%d2
        lea     lvl_verts,%a1
        adda.l  %d2,%a1
        move.w  (%a1)+,%d2
        add.w   %d2,%d2
        move.w  (%a1)+,%d3
        add.w   %d3,%d3
        move.w  (%a1),%d4
        add.w   %d4,%d4
        lea     TX,%a2
        move.w  0(%a2,%d2.w),%d5
        add.w   50(%a2,%d3.w),%d5
        add.w   100(%a2,%d4.w),%d5              | x
        lea     TY,%a2
        move.w  0(%a2,%d2.w),%d6
        add.w   50(%a2,%d3.w),%d6
        add.w   100(%a2,%d4.w),%d6              | y
        lea     TZ,%a2
        move.w  0(%a2,%d2.w),%d7
        add.w   50(%a2,%d3.w),%d7
        add.w   100(%a2,%d4.w),%d7              | z
        lea     vcx,%a0
        move.w  %d5,0(%a0,%d1.w)
        lea     vcy,%a0
        move.w  %d6,0(%a0,%d1.w)
        lea     vcz,%a0
        move.w  %d7,0(%a0,%d1.w)
        moveq   #0,%d0                          | outcode
        cmp.w   #NEAR,%d7
        bge     1f
        moveq   #1,%d0
1:      move.w  %d7,%d2
        ext.l   %d2
        add.l   %d2,%d2                         | 2z
        move.l  %d2,%d3
        add.l   %d3,%d3                         | 4z
        add.l   %d3,%d2                         | gz = 6z
        move.w  %d5,%d3
        ext.l   %d3                             | x
        move.w  %d6,%d4
        ext.l   %d4                             | y
        cmp.l   %d2,%d3
        ble     2f
        or.b    #2,%d0
2:      neg.l   %d3
        cmp.l   %d2,%d3
        ble     3f
        or.b    #4,%d0
3:      cmp.l   %d2,%d4
        ble     4f
        or.b    #8,%d0
4:      neg.l   %d4
        cmp.l   %d2,%d4
        ble     5f
        or.b    #16,%d0
5:      move.w  %d7,%d2
        muls    #129,%d2                        | zx
        move.w  %d5,%d3
        muls    #152,%d3                        | xx
        cmp.l   %d2,%d3
        ble     6f
        or.b    #32,%d0
6:      neg.l   %d3
        cmp.l   %d2,%d3
        ble     7f
        or.b    #64,%d0
7:      move.w  %d7,%d2
        muls    #81,%d2                         | zy
        move.w  %d6,%d3
        muls    #152,%d3                        | yy
        cmp.l   %d2,%d3
        ble     8f
        or.b    #128,%d0
8:      moveq   #0,%d4
        neg.l   %d3
        cmp.l   %d2,%d3
        ble     9f
        moveq   #1,%d4
9:      lsr.w   #1,%d1                          | i
        lea     voc,%a0
        move.b  %d0,0(%a0,%d1.w)
        lea     vfr,%a0
        move.b  %d4,0(%a0,%d1.w)
        lea     vproj,%a0
        clr.b   0(%a0,%d1.w)
        movem.l (%sp)+,%d2-%d7/%a2
        rts
