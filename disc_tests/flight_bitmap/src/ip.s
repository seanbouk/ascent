/*
  Flight spike A (bitmap), main CPU side (IP). Adapted from disc_tests/bitmap's proven
  display path (always built with border blanking). Adds the pad: each vblank the
  handler reads pad 1 and posts it to the sub CPU (COMCMD1 = buttons, COMCMD2 = vblank
  count, COMCMD3 = Start presses), which does all the flying and rendering.

  The sub CPU renders a 256x160 4bpp image into its 1M Word RAM bank, swaps banks and
  posts the image number in COMSTAT0. We DMA the image from the cell image view
  (0x220000, which reads the bank as VDP tiles, 32 tiles to a column) into the VRAM buffer
  that isn't on screen, one 20-tile column (640 bytes) at a time, for as long as each
  vblank lasts. When all 32 columns are in, we flip plane A to that buffer at the next
  vblank and acknowledge in COMCMD0 so the sub CPU may swap again.

  Word RAM DMA quirk (Genesis Plus GX vdp_ctrl.c, from hardware tests): the first word
  the VDP writes is stale bus data and the last source word is dropped. So each column's
  DMA starts its source 2 bytes in, and the CPU writes the first word itself.

  Screen rows (plane B, palette line 1, on top of the image):
    row 4:  F = images shown per second, S = sub CPU ms per image (all of it),
            E = of which front end ms
    row 23: V = 50/60, M = image number, A = autopilot (1/0), B = camera box,
            D = sub CPU ms on movement and collision (E is the front end alone)
*/

.section .text

#include <macros.s>
#include <system.macros.s>
#include <main/memmap.def.h>
#include <main/gate_arr.def.h>
#define BORDER 1

#define VDP_DATA  0xC00000
#define VDP_CTRL  0xC00004
#define VRAM_W(a) (0x40000000 | (((a) & 0x3FFF) << 16) | ((a) >> 14))
#define CELL_IMG  0x220000
#define BUF1      0x5000      /* VRAM buffer 1 (buffer 0 at 0) */
#define PLANE_B   0xA000
#define PLANE_A0  0xC000      /* plane A table showing buffer 0 */
#define PLANE_A1  0xE000      /* plane A table showing buffer 1 */
#define T_BLANK   1344        /* 0xA800 */
#define T_FONT    1345        /* 0-9 A-F S M V */
#define PAL1      0x2000
#define IMG_ROW0  4           /* image occupies plane rows 4..23 */
#ifdef BORDER
/* display is blanked outside the image (lines 0-31, 192-223) to turn those lines into DMA
   time, so the text sits on the image rows with plane B priority set */
#define ROW_T     4
#define ROW_B     22
#define TXT       (0x8000 | PAL1)
#else
#define ROW_T     1
#define ROW_B     26
#define TXT       PAL1
#endif

  DISABLE_INTERRUPTS
  lea      0xFFFD00, sp

  lea      vars_start, a0
  moveq    #(vars_end - vars_start) / 2 - 1, d0
1:clr.w    (a0)+
  dbra     d0, 1b
  move.w   #-1, xfer_col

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

  /* palettes: line 0 = bitmap colours, line 1 colour 15 = white */
  move.l   #0xC0000000, (a0)
  lea      bm_palette, a1
  moveq    #16 - 1, d1
1:move.w   (a1)+, (a2)
  dbra     d1, 1b
  move.l   #0xC03E0000, (a0)
  move.w   #0x0EEE, (a2)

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

  /* plane B: blank, palette 1 */
  move.l   #VRAM_W(PLANE_B), (a0)
  move.w   #1024 - 1, d1
1:move.w   #(PAL1 | T_BLANK), (a2)
  dbra     d1, 1b

  /* plane A tables: image tiles in column-major order (cx*20 + cy), blank elsewhere */
  move.l   #VRAM_W(PLANE_A0), d4
  moveq    #0, d5
  bsr      plane_table
  move.l   #VRAM_W(PLANE_A1), d4
  move.w   #640, d5
  bsr      plane_table

  /* labels */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 1) * 2), (a0)
  move.w   #(TXT | (T_FONT + 15)), (a2)       /* F */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 7) * 2), (a0)
  move.w   #(TXT | (T_FONT + 16)), (a2)       /* S */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 14) * 2), (a0)
  move.w   #(TXT | (T_FONT + 14)), (a2)       /* E */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 21) * 2), (a0)
  move.w   #(TXT | (T_FONT + 12)), (a2)       /* C: vblanks per sub CPU loop */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 1) * 2), (a0)
  move.w   #(TXT | (T_FONT + 18)), (a2)       /* V */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 7) * 2), (a0)
  move.w   #(TXT | (T_FONT + 17)), (a2)       /* M: image number */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 15) * 2), (a0)
  move.w   #(TXT | (T_FONT + 10)), (a2)       /* A: autopilot */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 20) * 2), (a0)
  move.w   #(TXT | (T_FONT + 11)), (a2)       /* B: camera box */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 25) * 2), (a0)
  move.w   #(TXT | (T_FONT + 13)), (a2)       /* D: movement ms */
  move.w   (a0), d0
  moveq    #60, d1
  btst     #0, d0
  beq      1f
  moveq    #50, d1
1:move.w   d1, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 3) * 2), d1
  moveq    #2, d2
  bsr      print_dec

  move.b   #0x40, 0xA10009      /* pad 1: TH is an output */
  move.b   #0x40, 0xA10003
  move.l   #vblank, EXVEC_LEVEL6
#ifdef BORDER
  move.l   #hblank, EXVEC_LEVEL4
  /* the level 4 vector's low word comes from gate array register 0xA12006 (Genesis Plus
     GX mem68k.c; it resets it to 0xFFFF): point it at the jump table entry at 0xFFFD0C */
  move.w   #0xFD0C, 0xA12006
  move.w   #0x8A1F, (a0)        /* hblank interrupt every 32 lines: 31, 63, ... 191 */
  move.w   #0x8014, (a0)        /* hblank interrupt on */
  move.w   #0x8134, (a0)        /* display off until line 32, vblank interrupt, DMA on */
  move.w   #1, disp_off
#else
  move.w   #0x8174, (a0)        /* display on, vblank interrupt, DMA on, V28 */
#endif
  ENABLE_INTERRUPTS

main_loop:
#ifdef BORDER
  move.w   period, d7            /* wait for line 191: the display goes off, DMA time starts */
1:cmp.w    period, d7
  beq      1b
#else
  move.w   vblank_count, d7
1:cmp.w    vblank_count, d7
  beq      1b
#endif

  /* flip to the buffer that finished last vblank */
  tst.w    pending_flip
  beq      1f
  clr.w    pending_flip
  eori.w   #1, front
  move.w   #0x8230, d0
  tst.w    front
  beq      2f
  move.w   #0x8238, d0
2:move.w   d0, VDP_CTRL
  addq.w   #1, images
  lea      0xFFF000, a1          /* the camera of the image now on screen -> 0xFFF040 */
  lea      0xFFF040, a3
  moveq    #15 - 1, d2
9:move.w   (a1)+, (a3)+
  dbra     d2, 9b
1:
  /* start a transfer when the sub CPU has posted a new image */
  move.w   xfer_col, d0
  bpl      2f
  move.w   GA_REG_COMSTAT0, d1
  cmp.w    shown, d1
  beq      5f
  move.w   d1, xfer_frame
  /* copy the image's camera (sub CPU wrote it at bank + 0x10000) to work RAM 0xFFF000 */
  lea      0x210000, a1
  lea      0xFFF000, a3
  moveq    #15 - 1, d2
9:move.w   (a1)+, (a3)+
  dbra     d2, 9b
  moveq    #0, d0
2:
  /* DMA columns while the vblank lasts */
  moveq    #0, d7
  move.l   #BUF1, d1             /* back buffer base: the one not on screen */
  tst.w    front
  beq      3f
  moveq    #0, d1
#ifdef BORDER
3:tst.w    disp_off              /* display blanked: vblank or the border lines */
  beq      4f
  move.b   0xC00008, d2          /* V counter: stop before line 24 so a column ends by 31 */
  cmp.b    #0x18, d2
  bcs      8f
  cmp.b    #0x20, d2
  bcs      4f
8:
#else
3:move.w   VDP_CTRL, d2
  btst     #3, d2
  beq      4f
#endif
  cmp.w    #32, d0
  beq      4f
  movem.l  d0-d1/d7, -(sp)
  bsr      dma_col
  movem.l  (sp)+, d0-d1/d7
  addq.w   #1, d0
  addq.w   #1, d7
  bra      3b
4:move.w   d0, xfer_col
  tst.w    d7
  beq      6f
  move.w   d7, cols_last
  cmp.w    cols_max, d7
  bls      6f
  move.w   d7, cols_max
6:cmp.w    #32, d0
  bne      5f
  move.w   #-1, xfer_col
  move.w   #1, pending_flip
  move.w   xfer_frame, d0
  move.w   d0, shown
  move.w   d0, GA_REG_COMCMD0    /* done with this bank: the sub CPU may swap */
5:
  /* once a second: images shown in the last 50 vblanks */
  addq.w   #1, tick
  cmp.w    #50, tick
  bne      7f
  clr.w    tick
  move.w   images, img_rate
  clr.w    images
  move.w   cols_max, cols_shown
  clr.w    cols_max
7:
  lea      VDP_CTRL, a0
  move.w   img_rate, d0
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 3) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT1, d0   /* sub CPU ms per image */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 9) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT2, d0   /* of which front end */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 16) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT6, d0   /* vblanks per sub CPU loop */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 23) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  move.w   shown, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 9) * 2), d1
  moveq    #4, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT3, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 17) * 2), d1
  moveq    #1, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT5, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 22) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT4, d0   /* movement and collision ms */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 27) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  bra      main_loop

/* dma_col: d0.w = column 0-31, d1.l = VRAM buffer base */
dma_col:
  lea      VDP_CTRL, a0
  move.w   d0, d2
  mulu     #640, d2
  add.l    d1, d2                /* d2 = VRAM destination */
  moveq    #0, d3
  move.w   d0, d3
  lsl.l    #8, d3
  lsl.l    #2, d3
  add.l    #CELL_IMG, d3         /* d3 = cell image address of the column */
  move.w   #0x9340, (a0)         /* length 320 words */
  move.w   #0x9401, (a0)
  move.l   d3, d4
  addq.l   #2, d4                /* quirk: source starts one word in */
  lsr.l    #1, d4
  move.w   d4, d5
  and.w    #0xFF, d5
  or.w     #0x9500, d5
  move.w   d5, (a0)
  lsr.l    #8, d4
  move.w   d4, d5
  and.w    #0xFF, d5
  or.w     #0x9600, d5
  move.w   d5, (a0)
  lsr.l    #8, d4
  move.w   d4, d5
  and.w    #0x7F, d5
  or.w     #0x9700, d5
  move.w   d5, (a0)
  move.l   d2, d5
  and.l    #0x3FFF, d5
  swap     d5
  move.l   d2, d6
  lsr.l    #8, d6
  lsr.l    #6, d6
  or.w     d6, d5
  move.l   d5, d4
  or.l     #0x40000080, d5
  move.l   d5, (a0)              /* starts the DMA; the CPU waits until it ends */
  or.l     #0x40000000, d4       /* then the first word by hand */
  move.l   d3, a1
  move.w   (a1), d3
  move.w   sr, -(sp)
  ori.w    #0x0700, sr
  move.l   d4, (a0)
  move.w   d3, VDP_DATA
  move.w   (sp)+, sr
  rts

/* plane_table: d4 = VDP write command for the table, d5 = first tile of the buffer */
plane_table:
  move.l   d4, (a0)
  moveq    #0, d3                /* row */
1:moveq    #0, d2                /* column */
2:move.w   #T_BLANK, d0
  move.w   d3, d6
  sub.w    #IMG_ROW0, d6
  bmi      3f
  cmp.w    #20, d6
  bge      3f
  move.w   d2, d0
  mulu     #20, d0
  add.w    d6, d0
  add.w    d5, d0
3:move.w   d0, (a2)
  addq.w   #1, d2
  cmp.w    #32, d2
  bne      2b
  addq.w   #1, d3
  cmp.w    #32, d3
  bne      1b
  rts

/* print_dec: d0.w = value, d1 = VDP write command, d2 = digits (writes right to left) */
print_dec:
  movem.l  d3-d4, -(sp)
  move.w   d2, d3
  add.w    d3, d3
  swap     d3
  clr.w    d3
  add.l    d3, d1                /* address of the last digit + 2 */
  moveq    #0, d4
  move.w   d0, d4
  subq.w   #1, d2
1:sub.l    #0x00020000, d1
  divu     #10, d4
  swap     d4
  move.w   d4, d3
  add.w    #(TXT | T_FONT), d3
  move.w   sr, -(sp)
  ori.w    #0x0700, sr           /* a register write in between would corrupt the address */
  move.l   d1, VDP_CTRL
  move.w   d3, VDP_DATA
  move.w   (sp)+, sr
  clr.w    d4
  swap     d4
  dbra     d2, 1b
  movem.l  (sp)+, d3-d4
  rts

vblank:
  addq.w   #1, vblank_count
#ifdef BORDER
  clr.w    hint_count
#endif
  bset     #GA_BIT_RAISE_INT2, GA_REG_RESET
#include "pad.inc"
  rte

#ifdef BORDER
/* hblank every 32 lines. Decide by the V counter, not by counting interrupts: a line-223
   interrupt held back by a masked moment can arrive after the vblank handler, which
   would shift a count by one and blank the bottom 32 lines of the image. */
hblank:
  move.w   d0, -(sp)
  move.b   0xC00008, d0          /* V counter */
  cmp.b    #24, d0
  bcs      2f
  cmp.b    #40, d0
  bcc      1f
  move.w   #0x8174, VDP_CTRL     /* line 31: display on for the image */
  clr.w    disp_off
  bra      2f
1:cmp.b    #184, d0
  bcs      2f
  cmp.b    #200, d0
  bcc      2f
  move.w   #0x8134, VDP_CTRL     /* line 191: display off, DMA time until line 32 */
  move.w   #1, disp_off
  addq.w   #1, period
2:move.w   (sp)+, d0
  rte
#endif

.section .rodata
.align 2
vdp_regs:
  .word 0x8004, 0x8124, 0x8230, 0x833C, 0x8405, 0x8578, 0x8700, 0x8A00
  .word 0x8B00, 0x8C00, 0x8D3F, 0x8F02, 0x9000, 0x9100, 0x9200
vdp_regs_end:

#include "bm_palette.inc"
#include "bootfont.inc"

.section .bss
.align 2
vars_start:
vblank_count: .word 0
pending_flip: .word 0
front:        .word 0
images:       .word 0
img_rate:          .word 0
tick:         .word 0
xfer_col:     .word 0
xfer_frame:   .word 0
shown:        .word 0
cols_last:    .word 0
disp_off:     .word 0
hint_count:   .word 0
period:       .word 0
cols_max:     .word 0
cols_shown:   .word 0
pad_prev:     .word 0
start_count:  .word 0
vars_end:
