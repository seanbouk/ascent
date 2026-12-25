/* Harness entry for fe.c (run in harness/m68kcall, linked at 0x20000 by fe_check.sh):
   camera at 0x70000 (P[3], R[3], U[3], F[3] words) -> filler list at 0x30000. */
#include "fe.h"
void *memcpy(void *d, const void *s, unsigned long n) { u8 *a = d; const u8 *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int c, unsigned long n) { u8 *a = d; while (n--) *a++ = (u8)c; return d; }
void fe_test(void) {
  const s16 *c = (const s16 *)0x70000;
  fe_bitmap(c, c + 3, c + 6, c + 9, (u8 *)0x30000);
  *(fe_stats *)0x70040 = fe_st;
}
void bm_frame2(void);
void fill_test(void) { bm_frame2(); }
