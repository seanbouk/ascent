/*
  Texture spike, main CPU side (IP). Built on disc_tests/flight_bitmap's IP (pad, readouts,
  border blanking, double-buffered VRAM image), with a different way to get the image:

  The graphics ASIC only works in 2M Word RAM mode, where Word RAM belongs to one CPU at a
  time. So the sub CPU renders into 2M Word RAM, then returns it to us (RET). We copy the
  20480-byte image (already in VDP tile order: 32 columns of 20 cells) and its camera into
  work RAM and hand Word RAM straight back (DMNA), then DMA the copy from work RAM to the VRAM
  buffer that isn't on screen, one 640-byte column at a time while the display is blanked.
  When all 32 columns are in, plane A flips to that buffer. DMA from work RAM has no quirk.

  Screen rows (plane B, palette line 1):
    row 4:  F = images shown per second, S = sub CPU ms per image (whole loop),
            E = of which front end, D = movement
    row 22: V = 50/60, M = image number, A = autopilot, B = ms the sub CPU waited for the
            ASIC, C = ms building trace tables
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
#define WR_IMG    0x220000    /* 2M Word RAM + 0x20000 */
#define WR_CAM    0x225000
#define WBUF      0xFF8000    /* work RAM copy of the image, 20480 bytes */
#define BUF1      0x5000      /* VRAM buffer 1 (buffer 0 at 0) */
#define PLANE_B   0xA000
#define PLANE_A0  0xC000
#define PLANE_A1  0xE000
#define T_BLANK   1344
#define T_FONT    1345        /* 0-9 A-F S M V */
#define PAL1      0x2000
#define IMG_ROW0  4
#define ROW_T     4
#define ROW_B     22
#define TXT       (0x8000 | PAL1)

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

  move.l   #VRAM_W(0), (a0)
  moveq    #0, d0
  move.w   #0x4000 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b
  move.l   #0x40000010, (a0)
  moveq    #20 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b

  move.l   #0xC0000000, (a0)
  lea      tex_palette, a1
  moveq    #16 - 1, d1
1:move.w   (a1)+, (a2)
  dbra     d1, 1b
  move.l   #0xC03E0000, (a0)
  move.w   #0x0EEE, (a2)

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

  move.l   #VRAM_W(PLANE_B), (a0)
  move.w   #1024 - 1, d1
1:move.w   #(PAL1 | T_BLANK), (a2)
  dbra     d1, 1b

  move.l   #VRAM_W(PLANE_A0), d4
  moveq    #0, d5
  bsr      plane_table
  move.l   #VRAM_W(PLANE_A1), d4
  move.w   #640, d5
  bsr      plane_table

  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 1) * 2), (a0)
  move.w   #(TXT | (T_FONT + 15)), (a2)       /* F */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 7) * 2), (a0)
  move.w   #(TXT | (T_FONT + 16)), (a2)       /* S */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 14) * 2), (a0)
  move.w   #(TXT | (T_FONT + 14)), (a2)       /* E */
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 21) * 2), (a0)
  move.w   #(TXT | (T_FONT + 13)), (a2)       /* D */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 1) * 2), (a0)
  move.w   #(TXT | (T_FONT + 18)), (a2)       /* V */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 6) * 2), (a0)
  move.w   #(TXT | (T_FONT + 17)), (a2)       /* M */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 13) * 2), (a0)
  move.w   #(TXT | (T_FONT + 10)), (a2)       /* A */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 17) * 2), (a0)
  move.w   #(TXT | (T_FONT + 11)), (a2)       /* B */
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 24) * 2), (a0)
  move.w   #(TXT | (T_FONT + 12)), (a2)       /* C */
  move.w   (a0), d0
  moveq    #60, d1
  btst     #0, d0
  beq      1f
  moveq    #50, d1
1:move.w   d1, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 3) * 2), d1
  moveq    #2, d2
  bsr      print_dec

  /* Word RAM is ours after boot: give it to the sub CPU */
  GRANT_2M

  move.b   #0x40, 0xA10009
  move.b   #0x40, 0xA10003
  move.l   #vblank, EXVEC_LEVEL6
  move.l   #hblank, EXVEC_LEVEL4
  move.w   #0xFD0C, 0xA12006    /* level 4 vector low word (see disc_tests/bitmap) */
  move.w   #0x8A1F, (a0)
  move.w   #0x8014, (a0)
  move.w   #0x8134, (a0)
  move.w   #1, disp_off
  ENABLE_INTERRUPTS

main_loop:
  /* take a new image as soon as one is ready and the last one is fully transferred */
  tst.w    xfer_col
  bpl      9f
  tst.w    pending_flip
  bne      9f
  btst     #GA_BIT_RETURN_2M, GA_REG_MEMMODE+1
  beq      9f
  move.w   GA_REG_COMSTAT0, d1
  cmp.w    shown, d1
  beq      9f
  move.w   d1, xfer_frame
  bsr      copy_image
  GRANT_2M
  clr.w    xfer_col
9:
  move.w   period, d7
  cmp.w    last_period, d7
  beq      main_loop
  move.w   d7, last_period

  /* flip to the buffer that finished last period */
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
  move.w   xfer_frame, shown
1:
  move.w   xfer_col, d0
  bmi      5f
  move.l   #BUF1, d1
  tst.w    front
  beq      3f
  moveq    #0, d1
3:tst.w    disp_off
  beq      4f
  move.b   0xC00008, d2
  cmp.b    #0x18, d2
  bcs      8f
  cmp.b    #0x20, d2
  bcs      4f
8:cmp.w    #32, d0
  beq      4f
  movem.l  d0-d1, -(sp)
  bsr      dma_col
  movem.l  (sp)+, d0-d1
  addq.w   #1, d0
  bra      3b
4:move.w   d0, xfer_col
  cmp.w    #32, d0
  bne      5f
  move.w   #-1, xfer_col
  move.w   #1, pending_flip
5:
  addq.w   #1, tick
  cmp.w    #50, tick
  bne      7f
  clr.w    tick
  move.w   images, img_rate
  clr.w    images
7:
  move.w   img_rate, d0
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 3) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT1, d0
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 9) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT2, d0
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 16) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT4, d0
  move.l   #VRAM_W(PLANE_B + (ROW_T * 32 + 23) * 2), d1
  moveq    #2, d2
  bsr      print_dec
  move.w   shown, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 8) * 2), d1
  moveq    #4, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT3, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 15) * 2), d1
  moveq    #1, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT5, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 19) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  move.w   GA_REG_COMSTAT7, d0
  move.l   #VRAM_W(PLANE_B + (ROW_B * 32 + 26) * 2), d1
  moveq    #3, d2
  bsr      print_dec
  bra      main_loop

/* copy the image (20480 bytes) and camera block from Word RAM to work RAM */
copy_image:
  movem.l  d2-d7/a2-a6, -(sp)
  lea      WR_IMG, a0
  lea      WBUF, a6
  move.w   #512 - 1, d7
1:movem.l  (a0)+, d0-d6/a1-a3
  movem.l  d0-d6/a1-a3, (a6)
  lea      40(a6), a6
  dbra     d7, 1b
  lea      WR_CAM, a0
  lea      0xFFF000, a6
  moveq    #24 - 1, d7
1:move.w   (a0)+, (a6)+
  dbra     d7, 1b
  movem.l  (sp)+, d2-d7/a2-a6
  rts

/* dma_col: d0.w = column 0-31, d1.l = VRAM buffer base. Source: work RAM copy. */
dma_col:
  lea      VDP_CTRL, a0
  move.w   d0, d2
  mulu     #640, d2
  move.l   d2, d3
  add.l    d1, d2                /* d2 = VRAM destination */
  add.l    #WBUF, d3             /* d3 = source */
  move.w   #0x9340, (a0)         /* 320 words */
  move.w   #0x9401, (a0)
  lsr.l    #1, d3
  move.w   d3, d5
  and.w    #0xFF, d5
  or.w     #0x9500, d5
  move.w   d5, (a0)
  lsr.l    #8, d3
  move.w   d3, d5
  and.w    #0xFF, d5
  or.w     #0x9600, d5
  move.w   d5, (a0)
  lsr.l    #8, d3
  move.w   d3, d5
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
  or.l     #0x40000080, d5
  move.w   sr, -(sp)
  ori.w    #0x0700, sr
  move.l   d5, (a0)              /* starts the DMA; the CPU waits until it ends */
  move.w   (sp)+, sr
  rts

plane_table:
  move.l   d4, (a0)
  moveq    #0, d3
1:moveq    #0, d2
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

print_dec:
  movem.l  d3-d4, -(sp)
  move.w   d2, d3
  add.w    d3, d3
  swap     d3
  clr.w    d3
  add.l    d3, d1
  moveq    #0, d4
  move.w   d0, d4
  subq.w   #1, d2
1:sub.l    #0x00020000, d1
  divu     #10, d4
  swap     d4
  move.w   d4, d3
  add.w    #(TXT | T_FONT), d3
  move.w   sr, -(sp)
  ori.w    #0x0700, sr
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
  bset     #GA_BIT_RAISE_INT2, GA_REG_RESET
#include "pad.inc"
  rte

hblank:
  move.w   d0, -(sp)
  move.b   0xC00008, d0
  cmp.b    #24, d0
  bcs      2f
  cmp.b    #40, d0
  bcc      1f
  move.w   #0x8174, VDP_CTRL
  clr.w    disp_off
  bra      2f
1:cmp.b    #184, d0
  bcs      2f
  cmp.b    #200, d0
  bcc      2f
  move.w   #0x8134, VDP_CTRL
  move.w   #1, disp_off
  addq.w   #1, period
2:move.w   (sp)+, d0
  rte

.section .rodata
.align 2
vdp_regs:
  .word 0x8004, 0x8124, 0x8230, 0x833C, 0x8405, 0x8578, 0x8700, 0x8A00
  .word 0x8B00, 0x8C00, 0x8D3F, 0x8F02, 0x9000, 0x9100, 0x9200
vdp_regs_end:

#include "palette.inc"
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
xfer_col:     .word 0
xfer_frame:   .word 0
shown:        .word 0
disp_off:     .word 0
period:       .word 0
last_period:  .word 0
pad_prev:     .word 0
start_count:  .word 0
vars_end:
