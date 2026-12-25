/* Flight spikes: shared types, multiply helpers and the bitmap front end's interface. */
#ifndef FE_H
#define FE_H
typedef signed char s8;
typedef unsigned char u8;
typedef signed short s16;
typedef unsigned short u16;
typedef signed long s32;
typedef unsigned long u32;

/* the 68000's 16x16 multiplies (libgcc is not linked, and gcc won't pick muls.w itself) */
static inline s32 mul16(s16 a, s16 b) {
  s32 r = a;
  __asm__("muls.w %1,%0" : "+d"(r) : "dmi"(b));
  return r;
}
static inline u32 mulu16(u16 a, u16 b) {
  u32 r = a;
  __asm__("mulu.w %1,%0" : "+d"(r) : "dmi"(b));
  return r;
}
static inline s16 divs(s32 a, s16 b) {
  s32 r = a;
  __asm__("divs.w %1,%0" : "+d"(r) : "dmi"(b));
  return (s16)r;
}

typedef struct { u16 polys, verts, boxes, wclips, wcalls, frustums; } fe_stats;
extern fe_stats fe_st;
u16 fe_bitmap(const s16 *P, const s16 *R, const s16 *U, const s16 *F, u8 *out);
#endif
