/*
  Ascent boot test, sub CPU side (SP).

  Draws a 32x20 tilemap into 2M Word RAM (diagonal bands that move each frame, and
  this CPU's frame counter in the top row), returns Word RAM to the main CPU, waits
  to get it back, and repeats. This is the shape of the real renderer: camera and map
  in, tile list out, never touching the VDP.
*/

#include <macros.s>
#include <sub/bios.def.h>
#include <sub/sub.macro.s>
#include <sub/memmap.def.h>
#include <sub/gate_arr.def.h>

#define MAP_W     32
#define VIEW_ROWS 20
#define T_SOLID   1
#define T_FONT    16
#define T_S       (T_FONT + 16)

.section .text

GLABEL sp_init
  lea      drv_init_tracklist, a0
  BIOSCALL #BIOS_DRV_INIT
1:BIOSCALL #BIOS_CDB_STAT
  andi.b   #0xF0, (CDSTAT).w
  bne      1b
  CLEAR_COMM_REGS
  /* 2M Word RAM mode, owned by us */
  andi.w   #~(GA_MASK_RETURN_2M | GA_MASK_WORDRAM_LAYOUT), GA_REG_MEMMODE
  rts

drv_init_tracklist:
  .byte 1, 0xFF
.align 2

GLABEL sp_main
  moveq    #0, d7              /* frame counter */
  bra      draw                /* we own Word RAM at the start */

frame_loop:
  WAIT_2M                      /* wait for the main CPU to hand Word RAM back */
draw:
  addq.w   #1, d7
  lea      WORD_RAM_2M, a0
  move.w   d7, d6
  lsr.w    #1, d6              /* bands move one step every two frames */
  moveq    #0, d3              /* y */
row:
  moveq    #0, d2              /* x */
col:
  move.w   d2, d0
  add.w    d3, d0
  add.w    d6, d0
  and.w    #7, d0
  addq.w   #T_SOLID, d0
  move.w   d0, (a0)+
  addq.w   #1, d2
  cmp.w    #MAP_W, d2
  bne      col
  addq.w   #1, d3
  cmp.w    #VIEW_ROWS, d3
  bne      row

  /* top row: "S" then our frame counter in hex */
  lea      WORD_RAM_2M + 2, a0
  move.w   #T_S, (a0)+
  addq.l   #2, a0
  move.w   d7, d0
  moveq    #4 - 1, d2
1:rol.w    #4, d0
  move.w   d0, d1
  and.w    #0x0F, d1
  add.w    #T_FONT, d1
  move.w   d1, (a0)+
  dbra     d2, 1b

  move.w   d7, GA_REG_COMSTAT0  /* also visible to the main CPU */
  GRANT_2M                      /* give Word RAM to the main CPU */
  bra      frame_loop

GLABEL sp_int2
GLABEL sp_user
  rts
