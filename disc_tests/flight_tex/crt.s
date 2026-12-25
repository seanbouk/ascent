| Texture spike, sub CPU program start-up and glue (from disc_tests/common/crt.s).
| Linked at 0x20000 (spx.ld), copied there by the SP and entered at spx_start.

        .equ    STOPWATCH, 0xFF800C
        .equ    INT2_VEC,  0x1FFF0

        .text
        .globl  spx_start
spx_start:
        lea     0x7FFF0,%sp
        lea     __bss_start,%a0
        lea     __bss_end,%a1
1:      cmpa.l  %a1,%a0
        bcc.s   2f
        clr.b   (%a0)+
        bra.s   1b
2:      move.w  STOPWATCH,%d0
        and.w   #0x0FFF,%d0
        move.w  %d0,sw_last
        move.l  #int2_hook,INT2_VEC
        jsr     main
3:      bra.s   3b

        .globl  int2_hook
int2_hook:
        movem.l %d0-%d1,-(%sp)
        move.w  STOPWATCH,%d0
        and.w   #0x0FFF,%d0
        move.w  %d0,%d1
        sub.w   sw_last,%d1
        and.w   #0x0FFF,%d1
        move.w  %d0,sw_last
        ext.l   %d1
        add.l   %d1,sw_ticks
        movem.l (%sp)+,%d0-%d1
        rts

| unsigned long ticks(void): 30.72us ticks since start
        .globl  ticks
ticks:
        move.w  %sr,-(%sp)
        ori.w   #0x0700,%sr
        move.w  STOPWATCH,%d0
        and.w   #0x0FFF,%d0
        sub.w   sw_last,%d0
        and.l   #0x0FFF,%d0
        add.l   sw_ticks,%d0
        move.w  (%sp)+,%sr
        rts

| void clear_image(void *p): zero 20480 bytes (640 x 32), writing downwards with movem
        .globl  clear_image
clear_image:
        movem.l %d2-%d7,-(%sp)
        move.l  6*4+4(%sp),%a0
        lea     20480(%a0),%a0
        moveq   #0,%d1
        moveq   #0,%d2
        moveq   #0,%d3
        moveq   #0,%d4
        moveq   #0,%d5
        moveq   #0,%d6
        moveq   #0,%d7
        move.l  %d1,%a1
        move.w  #640-1,%d0
1:      movem.l %d1-%d7/%a1,-(%a0)
        dbra    %d0,1b
        movem.l (%sp)+,%d2-%d7
        rts

| u16 *emit_lines(u16 *t, const s32 *vals, const s32 *steps, int n): n trace lines, each the
| high words of vals[0..3], then vals += steps. Returns t past the last line.
        .globl  emit_lines
emit_lines:
        movem.l %d2-%d7/%a2,-(%sp)
        move.l  7*4+4(%sp),%a0
        move.l  7*4+8(%sp),%a1
        move.l  7*4+12(%sp),%a2
        move.l  7*4+16(%sp),%d0
        movem.l (%a1),%d1-%d4
        movem.l (%a2),%d5-%d7/%a1
        subq.w  #1,%d0
1:      swap    %d1
        move.w  %d1,(%a0)+
        swap    %d1
        swap    %d2
        move.w  %d2,(%a0)+
        swap    %d2
        swap    %d3
        move.w  %d3,(%a0)+
        swap    %d3
        swap    %d4
        move.w  %d4,(%a0)+
        swap    %d4
        add.l   %d5,%d1
        add.l   %d6,%d2
        add.l   %d7,%d3
        add.l   %a1,%d4
        dbra    %d0,1b
        move.l  %a0,%d0
        move.l  %d0,%a0
        movem.l (%sp)+,%d2-%d7/%a2
        rts

        .bss
        .even
sw_last:  .space 2
        .even
        .globl  sw_ticks
sw_ticks: .space 4
