/* vblank handler fragment (both flight discs): read 3-button pad 1 and post it to the sub CPU.
   COMCMD1 = buttons, active high: 1 up, 2 down, 4 left, 8 right, 16 B, 32 C, 64 A, 128 Start
   COMCMD2 = vblank count, COMCMD3 = number of Start presses so far */
  movem.l  d0-d1/a0, -(sp)
  lea      0xA10003, a0
  move.b   #0x40, (a0)          /* TH = 1: ? 1 C B R L D U */
  nop
  nop
  move.b   (a0), d0
  move.b   #0x00, (a0)          /* TH = 0: ? 0 S A 0 0 D U */
  nop
  nop
  move.b   (a0), d1
  move.b   #0x40, (a0)
  not.b    d0
  and.w    #0x3F, d0
  not.b    d1
  and.w    #0x30, d1
  lsl.w    #2, d1
  or.w     d1, d0               /* A -> 64, Start -> 128 */
  move.w   pad_prev, d1
  move.w   d0, pad_prev
  not.w    d1
  and.w    d0, d1
  btst     #7, d1
  beq      1f
  addq.w   #1, start_count
1:move.w   d0, GA_REG_COMCMD1
  move.w   vblank_count, GA_REG_COMCMD2
  move.w   start_count, GA_REG_COMCMD3
  /* sub CPU readouts to work RAM 0xFFF0A0 for headless sampling: image, total ms, front end
     ms, autopilot, movement ms, box, vblanks per loop, bank-swap wait ms */
  move.l   GA_REG_COMSTAT0, 0xFFF0A0
  move.l   GA_REG_COMSTAT2, 0xFFF0A4
  move.l   GA_REG_COMSTAT4, 0xFFF0A8
  move.l   GA_REG_COMSTAT6, 0xFFF0AC
  movem.l  (sp)+, d0-d1/a0
