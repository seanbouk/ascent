/*
  Bitmap transfer test, sub CPU side (SP).

  Word RAM in 1M mode. Loop: copy one frame's polygon list (the portal stand-in's, from
  harness/bitmap) to POLYBUF, run the harness's filler (fill.bin: fill.s built TUNED with
  BITMAP = 0x0C0000, our 1M bank) and time it with the stopwatch (30.72us ticks), wait
  until the main CPU has finished with the other bank, swap banks, post the image number.
*/

#include <macros.s>
#include <sub/bios.def.h>
#include <sub/sub.macro.s>
#include <sub/memmap.def.h>
#include <sub/gate_arr.def.h>

#define POLYBUF 0x20000

.section .text

GLABEL sp_init
  lea      drv_init_tracklist, a0
  BIOSCALL #BIOS_DRV_INIT
1:BIOSCALL #BIOS_CDB_STAT
  andi.b   #0xF0, (CDSTAT).w
  bne      1b
  CLEAR_COMM_REGS
  move.b   #0x04, GA_REG_MEMMODE+1     /* 1M mode, RET=0 */
  rts

drv_init_tracklist:
  .byte 1, 0xFF
.align 2

GLABEL sp_main
  moveq    #0, d7                      /* last image posted */
frame_loop:
  /* frame index = d7 mod count; copy its list to POLYBUF */
  lea      polys, a2
  moveq    #0, d0
  move.w   d7, d0
  divu     (a2), d0
  swap     d0                          /* remainder */
  move.w   d0, d5
  lsl.w    #2, d0
  move.l   2(a2,d0.w), d1              /* start offset */
  move.l   6(a2,d0.w), d2              /* end offset */
  sub.l    d1, d2
  lsr.l    #1, d2
  subq.w   #1, d2
  lea      0(a2,d1.l), a0
  lea      POLYBUF, a1
1:move.w   (a0)+, (a1)+
  dbra     d2, 1b

  move.w   #0, GA_REG_STOPWATCH
#ifndef NORENDER
  movem.l  d7, -(sp)
  jsr      fill
  movem.l  (sp)+, d7
#endif
  move.w   GA_REG_STOPWATCH, d6
  and.w    #0x0FFF, d6

  /* wait until the main CPU has taken the previous image */
1:cmp.w    GA_REG_COMCMD0, d7
  bne      1b
  /* swap banks: toggle RET (MODE stays 1M) and wait until it reads back */
  move.b   GA_REG_MEMMODE+1, d0
  and.b    #0x01, d0
  eor.b    #0x05, d0
2:move.b   d0, GA_REG_MEMMODE+1
  move.b   GA_REG_MEMMODE+1, d1
  eor.b    d0, d1
  and.b    #0x01, d1
  bne      2b
  addq.w   #1, d7
  move.w   d6, GA_REG_COMSTAT1
  move.w   d5, GA_REG_COMSTAT2         /* polygon list index of this image */
  move.w   d7, GA_REG_COMSTAT0
  bra      frame_loop

GLABEL sp_int2
GLABEL sp_user
  rts

.align 2
fill:
.incbin "fill.bin"
.align 2
polys:
.incbin "polys.bin"
