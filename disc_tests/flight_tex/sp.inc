/*
  Flight spikes, sub CPU boot program (SP), shared by both discs: each disc's src/sp.s
  includes this. The real program (spx.bin: crt.s + flight.c + the harness kernels,
  linked at 0x20000) is embedded here; sp_main copies it to 0x20000 and jumps to it.
  sp_int2 (every main CPU vblank) calls the hook whose address is at INT2_VEC.
*/

#include <macros.s>
#include <sub/bios.def.h>
#include <sub/sub.macro.s>
#include <sub/memmap.def.h>
#include <sub/gate_arr.def.h>

#define INT2_VEC 0x1FFF0
#define SPX_ADDR 0x20000

.section .text

GLABEL sp_init
  lea      drv_init_tracklist, a0
  BIOSCALL #BIOS_DRV_INIT
1:BIOSCALL #BIOS_CDB_STAT
  andi.b   #0xF0, (CDSTAT).w
  bne      1b
  CLEAR_COMM_REGS
  move.l   #int2_none, INT2_VEC
  /* 2M Word RAM, ours (the tiles disc sends its tile set through it first) */
  andi.w   #~(GA_MASK_RETURN_2M | GA_MASK_WORDRAM_LAYOUT), GA_REG_MEMMODE
  rts

drv_init_tracklist:
  .byte 1, 0xFF
.align 2

GLABEL sp_main
  lea      spx, a0
  lea      SPX_ADDR, a1
  move.l   #(spx_end - spx + 3) / 4 - 1, d0
1:move.l   (a0)+, (a1)+
  subq.l   #1, d0
  bpl      1b
  move.w   #8, GA_REG_COMSTAT3
  jmp      SPX_ADDR

GLABEL sp_int2
  move.l   a0, -(sp)
  move.l   INT2_VEC, a0
  jsr      (a0)
  move.l   (sp)+, a0
  rts

int2_none:
GLABEL sp_user
  rts

.align 4
spx:
.incbin "spx.bin"
spx_end:
.align 2
