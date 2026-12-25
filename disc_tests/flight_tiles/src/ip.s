/*
  Flight spike B (tiles), main CPU side (IP).

  Boot: the sub CPU builds the tile set (76 edge/seam shapes x 8 colours, then 8 solids)
  in 2M Word RAM and returns it to us; we copy it to VRAM (shapes at tile 0, solids at
  tile 2040 = 0xFF00), hand Word RAM back and say so in COMCMD4. The sub CPU then puts
  Word RAM in 1M mode.
  Loop: each image the sub CPU leaves the visible 32x20 of the plane A and plane B
  nametables in its bank (A then B, 1280 bytes each) and swaps banks. We copy both into
  the plane tables that are off screen, acknowledge in COMCMD0, and flip planes A and B
  at the next vblank. The vblank handler posts the pad (pad.inc).

  VRAM: tiles 0-607 (0x0000-0x4BFF), font at tile 768 (0x6000), blank tile 800 (0x6400),
  sprites 0x7800, hscroll 0x7C00, plane A 0x8000 / 0xA000, plane B 0xC000 / 0xE000,
  solids 0xFF00. Image on plane rows 4-23 (lines 32-191), text on rows 1 and 26.
    row 1:  F = images shown per second, S = sub CPU ms per image, E = of which front end,
            C = vblanks per sub CPU loop
    row 26: V = 50/60, M = image number, A = autopilot (1/0), B = camera box,
            D = sub CPU ms on movement and collision (E is the front end alone)
*/

.section .text

#include <macros.s>
#include <system.macros.s>
#include <main/memmap.def.h>
#include <main/gate_arr.def.h>
#include <main/gate_arr.macros.s>

#define VDP_DATA  0xC00000
#define VDP_CTRL  0xC00004
#define VRAM_W(a) (0x40000000 | (((a) & 0x3FFF) << 16) | ((a) >> 14))
#define WRAM      0x200000
#define PLANE_A0  0x8000
#define PLANE_A1  0xA000
#define PLANE_B0  0xC000
#define PLANE_B1  0xE000
#define T_FONT    768
#define T_BLANK   800
#define TXT       0x6000      /* palette line 3 */
#define ROW_T     1
#define ROW_B     26
#define IMG_ROW0  4
#define TILESET_BYTES (76 * 8 * 32)

  DISABLE_INTERRUPTS
  lea      0xFFFD00, sp

  lea      vars_start, a0
  moveq    #(vars_end - vars_start) / 2 - 1, d0
1:clr.w    (a0)+
  dbra     d0, 1b

  lea      VDP_CTRL, a0
  lea      VDP_DATA, a2
  lea      vdp_regs, a1
  moveq    #(vdp_regs_end - vdp_regs) / 2 - 1, d1
1:move.w   (a1)+, (a0)
  dbra     d1, 1b

  /* clear VRAM and VSRAM */
  move.l   #VRAM_W(0), (a0)
  moveq    #0, d0
  move.w   #0x4000 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b
  move.l   #0x40000010, (a0)
  moveq    #20 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b

  /* palettes: lines 0-2 walls, line 3 text */
  move.l   #0xC0000000, (a0)
  lea      tile_palette, a1
  moveq    #64 - 1, d1
1:move.w   (a1)+, (a2)
  dbra     d1, 1b

  /* font tiles, colour 15 */
  move.l   #VRAM_W(T_FONT * 32), (a0)
  lea      boot_font, a1
  move.w   #(boot_font_end - boot_font) - 1, d3
2:move.b   (a1)+, d2
  moveq    #0, d0
  moveq    #8 - 1, d1
1:lsl.l    #4, d0
  add.b    d2, d2
  bcc      3f
  or.b     #0x0F, d0
3:dbra     d1, 1b
  move.l   d0, (a2)
  dbra     d3, 2b

  /* all four plane tables blank (tile 800 is all zero) */
  move.l   #VRAM_W(PLANE_A0), (a0)
  move.w   #16 * 1024 - 1, d1   /* 0x8000-0xFFFF: A0, A1, B0, B1 ... */
  move.w   #T_BLANK, d0
1:move.w   d0, (a2)
  dbra     d1, 1b
  /* ... and that overwrote the solids area, which the tile set copy rewrites below */

  /* labels, in both plane A tables */
  lea      labels, a1
4:move.w   (a1)+, d4             /* plane offset (bytes) */
  bmi      5f
  move.w   (a1)+, d5             /* glyph */
  add.w    #(TXT | T_FONT), d5
  moveq    #0, d6
  move.w   d4, d6
  add.l    #PLANE_A0, d6
  bsr      set_vram_w
  move.w   d5, (a2)
  move.w   d4, d6
  add.l    #PLANE_A1, d6
  bsr      set_vram_w
  move.w   d5, (a2)
  bra      4b
5:
  /* V: 50 or 60 */
  move.w   (a0), d0
  moveq    #60, d1
  btst     #0, d0
  beq      1f
  moveq    #50, d1
1:move.w   d1, d0
  move.w   #(ROW_B * 32 + 3) * 2, d4
  moveq    #2, d2
  bsr      print_dec

  /* vblank interrupts on now: the sub CPU needs INT2 every vblank (its BIOS starts our
     program only after that) */
  move.b   #0x40, 0xA10009      /* pad 1: TH is an output */
  move.b   #0x40, 0xA10003
  move.l   #vblank, EXVEC_LEVEL6
  ENABLE_INTERRUPTS
  /* tile set from the sub CPU through 2M Word RAM */
  GRANT_2M                       /* Word RAM to the sub CPU (we own it after boot) */
1:cmp.w    #1, GA_REG_COMSTAT4
  bne      1b
  WAIT_2M
  move.l   #VRAM_W(0), (a0)
  lea      WRAM, a1
  move.w   #TILESET_BYTES / 4 - 1, d1
1:move.l   (a1)+, (a2)
  dbra     d1, 1b
  move.l   #VRAM_W(0xFF00), (a0)
  moveq    #256 / 4 - 1, d1
1:move.l   (a1)+, (a2)
  dbra     d1, 1b
  GRANT_2M
  move.w   #1, GA_REG_COMCMD4

  move.w   #0x8174, (a0)        /* display on, vblank interrupt, V28 */

main_loop:
  move.w   vblank_count, d7
1:cmp.w    vblank_count, d7
  beq      1b

  lea      VDP_CTRL, a0
  lea      VDP_DATA, a2
  tst.w    pending_flip
  beq      2f
  /* flip to the tables just written */
  clr.w    pending_flip
  eori.w   #1, front
  move.w   #0x8220, d0           /* plane A at 0x8000 */
  move.w   #0x8406, d1           /* plane B at 0xC000 */
  tst.w    front
  beq      3f
  move.w   #0x8228, d0           /* plane A at 0xA000 */
  move.w   #0x8407, d1           /* plane B at 0xE000 */
3:move.w   d0, (a0)
  move.w   d1, (a0)
  addq.w   #1, images
  /* the camera of the image now on screen -> 0xFFF040 (for checks against the model) */
  lea      0xFFF000, a1
  lea      0xFFF040, a3
  moveq    #15 - 1, d2
9:move.w   (a1)+, (a3)+
  dbra     d2, 9b
  bra      6f
2:
  /* a new image from the sub CPU: copy it into the tables that are off screen */
  move.w   GA_REG_COMSTAT0, d1
  cmp.w    shown, d1
  beq      6f
  move.w   d1, xfer_frame
  lea      0x210000, a1          /* the image's camera (bank + 0x10000) -> 0xFFF000 */
  lea      0xFFF000, a3
  moveq    #15 - 1, d2
9:move.w   (a1)+, (a3)+
  dbra     d2, 9b
  move.l   #PLANE_A1 + IMG_ROW0 * 64, d6
  move.l   #PLANE_B1 + IMG_ROW0 * 64, d3
  tst.w    front
  beq      3f
  move.l   #PLANE_A0 + IMG_ROW0 * 64, d6
  move.l   #PLANE_B0 + IMG_ROW0 * 64, d3
3:lea      WRAM, a1
  bsr      set_vram_w
  move.w   #640 / 2 - 1, d1
1:move.l   (a1)+, (a2)
  dbra     d1, 1b
  move.l   d3, d6
  bsr      set_vram_w
  move.w   #640 / 2 - 1, d1
1:move.l   (a1)+, (a2)
  dbra     d1, 1b
  move.w   xfer_frame, d0
  move.w   d0, shown
  move.w   d0, GA_REG_COMCMD0    /* done with this bank: the sub CPU may swap */
  move.w   #1, pending_flip
6:
  /* once a second: images shown in the last 50 vblanks */
  addq.w   #1, tick
  cmp.w    #50, tick
  bne      7f
  clr.w    tick
  move.w   images, img_rate
  clr.w    images
7:
  move.w   img_rate, d0
  move.w   #(ROW_T * 32 + 3) * 2, d4
  moveq    #2, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT1, d0
  move.w   #(ROW_T * 32 + 9) * 2, d4
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT2, d0
  move.w   #(ROW_T * 32 + 16) * 2, d4
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT6, d0
  move.w   #(ROW_T * 32 + 23) * 2, d4
  moveq    #2, d2
  bsr      print_dec
  move.w   shown, d0
  move.w   #(ROW_B * 32 + 9) * 2, d4
  moveq    #4, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT3, d0
  move.w   #(ROW_B * 32 + 17) * 2, d4
  moveq    #1, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT5, d0
  move.w   #(ROW_B * 32 + 22) * 2, d4
  moveq    #2, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT4, d0   /* movement and collision ms (after boot) */
  move.w   #(ROW_B * 32 + 27) * 2, d4
  moveq    #2, d2
  bsr      print_dec
  bra      main_loop

/* set_vram_w: d6.l = VRAM address; VDP write command to VDP_CTRL (a0) */
set_vram_w:
  move.l   d6, d0
  and.l    #0x3FFF, d0
  swap     d0
  move.l   d6, d1
  lsr.l    #8, d1
  lsr.l    #6, d1
  or.w     d1, d0
  or.l     #0x40000000, d0
  move.l   d0, (a0)
  rts

/* print_dec: d0.w = value, d4.w = byte offset in the plane table, d2 = digits;
   writes to both plane A tables, right to left */
print_dec:
  movem.l  d3/d5-d6, -(sp)
  moveq    #0, d5
  move.w   d0, d5
  move.w   d2, d3
  add.w    d3, d3
  add.w    d3, d4                /* past the last digit */
  subq.w   #1, d2
1:subq.w   #2, d4
  divu     #10, d5
  swap     d5
  move.w   d5, d3
  add.w    #(TXT | T_FONT), d3
  moveq    #0, d6
  move.w   d4, d6
  add.l    #PLANE_A0, d6
  bsr      set_vram_w
  move.w   d3, (a2)
  moveq    #0, d6
  move.w   d4, d6
  add.l    #PLANE_A1, d6
  bsr      set_vram_w
  move.w   d3, (a2)
  clr.w    d5
  swap     d5
  dbra     d2, 1b
  movem.l  (sp)+, d3/d5-d6
  rts

vblank:
  addq.w   #1, vblank_count
  bset     #GA_BIT_RAISE_INT2, GA_REG_RESET
#include "pad.inc"
  rte

.section .rodata
.align 2
vdp_regs:
  .word 0x8004  /* no hblank interrupt */
  .word 0x8124  /* display off, vblank interrupt, V28 */
  .word 0x8220  /* plane A at 0x8000 */
  .word 0x8300  /* window (unused) */
  .word 0x8406  /* plane B at 0xC000 */
  .word 0x853C  /* sprites at 0x7800 */
  .word 0x8700  /* backdrop colour 0 */
  .word 0x8A00
  .word 0x8B00  /* full-screen scroll */
  .word 0x8C00  /* H32 */
  .word 0x8D1F  /* hscroll at 0x7C00 */
  .word 0x8F02  /* auto-increment 2 */
  .word 0x9000  /* planes 32x32 */
  .word 0x9100  /* window off */
  .word 0x9200
vdp_regs_end:

/* label positions (byte offset in a plane table) and glyphs (font order 0-9 A-F S M V) */
labels:
  .word (ROW_T * 32 + 1) * 2, 15     /* F */
  .word (ROW_T * 32 + 7) * 2, 16     /* S */
  .word (ROW_T * 32 + 14) * 2, 14    /* E */
  .word (ROW_T * 32 + 21) * 2, 12    /* C */
  .word (ROW_B * 32 + 1) * 2, 18     /* V */
  .word (ROW_B * 32 + 7) * 2, 17     /* M */
  .word (ROW_B * 32 + 15) * 2, 10    /* A */
  .word (ROW_B * 32 + 20) * 2, 11    /* B */
  .word (ROW_B * 32 + 25) * 2, 13    /* D */
  .word -1

#include "tile_palette.inc"
#include "bootfont.inc"

.section .bss
.align 2
vars_start:
vblank_count: .word 0
pending_flip: .word 0
front:        .word 0
images:       .word 0
img_rate:     .word 0
tick:         .word 0
xfer_frame:   .word 0
shown:        .word 0
pad_prev:     .word 0
start_count:  .word 0
vars_end:
