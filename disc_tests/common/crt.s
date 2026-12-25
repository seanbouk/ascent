| Flight spikes, sub CPU program ("SPX") start-up and glue. Linked at 0x20000 (spx.ld),
| copied there by sp.s and entered at spx_start.
|
| - sets our own stack, clears .bss, installs the INT2 hook, calls main()
| - int2_hook: called from sp_int2 in the SP on every main CPU vblank; keeps the
|   free-running 30.72us stopwatch extended to 32 bits (it is only 12 bits, 126ms)
| - call_fe / call_be / call_t2 / call_fill: C-callable wrappers that save the registers
|   the harness kernels clobber

        .equ    STOPWATCH, 0xFF800C
        .equ    INT2_VEC,  0x1FFF0       | hook pointer, read by sp_int2 (sp.inc)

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

        .macro  KCALL name, target
        .globl  \name
\name:
        movem.l %d2-%d7/%a2-%a6,-(%sp)
        jsr     \target
        movem.l (%sp)+,%d2-%d7/%a2-%a6
        rts
        .endm

#if defined(TILES) || defined(OLDFE)
        KCALL   call_fe, fe_frame
#endif
#ifdef TILES
        KCALL   call_be, be_frame
        KCALL   call_t2, t2_frame
#else
        KCALL   call_fill, bm_frame
#endif

        .bss
        .even
sw_last:  .space 2
        .even
        .globl  sw_ticks
sw_ticks: .space 4
