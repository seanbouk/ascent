/*
  Ascent boot test, main CPU side (IP).

  Proves both CPUs run and hand work across Word RAM:
  - the sub CPU draws a 32x20 tilemap (moving bands plus its frame counter) into
    2M Word RAM, then returns Word RAM to us
  - each vblank, if we own Word RAM, we copy the map to plane A and hand Word RAM back
  - rows 21-23 show our vblank count, frames received from the sub CPU, and the
    PAL/NTSC flag

  The VDP is set up by hand (H32, 256 pixels wide) rather than with the Boot ROM
  library, because the game will own the VDP completely.
*/

.section .text

#include <macros.s>
#include <system.macros.s>
#include <main/memmap.def.h>
#include <main/gate_arr.def.h>
#include <main/gate_arr.macros.s>

#define VDP_DATA  0xC00000
#define VDP_CTRL  0xC00004
#define PLANE_A   0xC000
#define MAP_W     32          /* plane is 32x32 tiles, 64 bytes a row */
#define VIEW_ROWS 20

/* VRAM write command for address a */
#define VRAM_W(a) (0x40000000 | (((a) & 0x3FFF) << 16) | ((a) >> 14))

/* tile numbers */
#define T_SOLID   1           /* 1..8: solid shades */
#define T_FONT    16          /* 0-9, A-F, S, M, V */
#define T_S       (T_FONT + 16)
#define T_M       (T_FONT + 17)
#define T_V       (T_FONT + 18)

  DISABLE_INTERRUPTS
  lea      0xFFFD00, sp

  /* clear our variables */
  moveq    #0, d0
  move.l   d0, vblank_count
  move.l   d0, frames_in

  /* VDP registers */
  lea      VDP_CTRL, a0
  lea      vdp_regs, a1
  moveq    #(vdp_regs_end - vdp_regs) / 2 - 1, d1
1:move.w   (a1)+, (a0)
  dbra     d1, 1b

  /* clear all 64KB of VRAM */
  move.l   #VRAM_W(0), (a0)
  lea      VDP_DATA, a2
  moveq    #0, d0
  move.w   #0x4000 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b

  /* clear vertical scroll RAM (40 words) */
  move.l   #0x40000010, (a0)
  moveq    #20 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b

  /* palette 0 */
  move.l   #0xC0000000, (a0)
  lea      boot_palette, a1
  moveq    #16 - 1, d1
1:move.w   (a1)+, (a2)
  dbra     d1, 1b

  /* solid tiles 1..8: every pixel = colour n */
  move.l   #VRAM_W(T_SOLID * 32), (a0)
  move.l   #0x11111111, d2
  move.l   d2, d0
  moveq    #8 - 1, d3
2:moveq    #8 - 1, d1
1:move.l   d0, (a2)
  dbra     d1, 1b
  add.l    d2, d0
  dbra     d3, 2b

  /* font: expand 1bpp rows to 4bpp, colour 15 */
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

  /* labels: S at row 21, M at row 22, V at row 23 */
  move.l   #VRAM_W(PLANE_A + (21 * MAP_W + 1) * 2), (a0)
  move.w   #T_M, (a2)
  move.l   #VRAM_W(PLANE_A + (22 * MAP_W + 1) * 2), (a0)
  move.w   #T_S, (a2)
  move.l   #VRAM_W(PLANE_A + (23 * MAP_W + 1) * 2), (a0)
  move.w   #T_V, (a2)
  /* V row: 50 or 60 from the VDP's PAL bit */
  move.w   (a0), d0
  moveq    #0x60, d1
  btst     #0, d0
  beq      1f
  moveq    #0x50, d1
1:move.l   #VRAM_W(PLANE_A + (23 * MAP_W + 3) * 2), (a0)
  move.w   d1, d0
  lsr.w    #4, d0
  add.w    #T_FONT, d0
  move.w   d0, (a2)
  move.w   #T_FONT, (a2)

  /* our vblank handler */
  move.l   #vblank, EXVEC_LEVEL6

  /* display on, vblank interrupt on */
  move.w   #0x8164, (a0)
  ENABLE_INTERRUPTS

main_loop:
  /* wait for the next vblank */
  move.l   vblank_count, d7
1:cmp.l    vblank_count, d7
  beq      1b

  /* if the sub CPU has returned Word RAM, show its frame and hand Word RAM back */
  btst     #GA_BIT_RETURN_2M, GA_REG_MEMMODE+1
  beq      2f
  lea      VDP_CTRL, a0
  lea      VDP_DATA, a2
  move.l   #VRAM_W(PLANE_A), (a0)
  lea      WORD_RAM, a1
  move.w   #(MAP_W * VIEW_ROWS / 2) - 1, d1
1:move.l   (a1)+, (a2)
  dbra     d1, 1b
  addq.l   #1, frames_in
  GRANT_2M
2:
  /* counters: vblanks at row 21, frames from the sub CPU at row 22 */
  move.l   vblank_count, d0
  move.l   #VRAM_W(PLANE_A + (21 * MAP_W + 3) * 2), d1
  bsr      print_hex16
  move.l   frames_in, d0
  move.l   #VRAM_W(PLANE_A + (22 * MAP_W + 3) * 2), d1
  bsr      print_hex16
  bra      main_loop

/* print the low 16 bits of d0 as 4 hex digits; d1 = VDP write command */
print_hex16:
  lea      VDP_DATA, a2
  move.l   d1, VDP_CTRL
  moveq    #4 - 1, d2
1:rol.w    #4, d0
  move.w   d0, d1
  and.w    #0x0F, d1
  add.w    #T_FONT, d1
  move.w   d1, (a2)
  dbra     d2, 1b
  rts

vblank:
  addq.l   #1, vblank_count
  /* raise INT2 on the sub CPU every vblank, as the CD BIOS expects */
  bset     #GA_BIT_RAISE_INT2, GA_REG_RESET
  rte

.section .rodata
.align 2
vdp_regs:
  .word 0x8004  /* mode 1: no hblank interrupt */
  .word 0x8124  /* mode 2: display off, vblank interrupt on, V28 */
  .word 0x8230  /* plane A at 0xC000 */
  .word 0x833C  /* window at 0xF000 */
  .word 0x8407  /* plane B at 0xE000 */
  .word 0x8578  /* sprites at 0xF000 */
  .word 0x8700  /* backdrop colour 0 */
  .word 0x8A00  /* hblank counter */
  .word 0x8B00  /* full-screen scroll */
  .word 0x8C00  /* H32, no shadow/highlight */
  .word 0x8D3F  /* hscroll at 0xFC00 */
  .word 0x8F02  /* auto-increment 2 */
  .word 0x9000  /* planes 32x32 */
  .word 0x9100  /* window off */
  .word 0x9200
vdp_regs_end:

#include "bootfont.inc"

.section .bss
.align 2
vblank_count: .long 0
frames_in:    .long 0
