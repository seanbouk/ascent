/*
  Flight spikes, sub CPU main loop (shared by both discs; build with -DBITMAP or -DTILES).

  Each image: read the pad and vblank count the main CPU posts, move the camera (autopilot
  or manual), run the harness's portal front end (fe_frame), then
    BITMAP: convert its polygons to the filler's list (back to front, clipped to 256x160)
            and fill our 1M Word RAM bank (bm_frame, harness/bitmap/kernels/fill.s)
    TILES:  be_frame + t2_frame (harness/kernels/portal.s) and copy the visible 32x20 of
            the plane A and plane B nametables into our bank
  then wait for the main CPU to finish with the other bank, swap banks and post timings.

  Formats are the harness's: camera position 8.8 grid units, orientation s1.14.
  No 32-bit multiplies or divides in C (libgcc is not linked): mul16() and divs() only.
*/
#include "gen.h"

#include "fe.h"

#define R8(a)  (*(volatile u8 *)(a))
#define R16(a) (*(volatile u16 *)(a))
#define MEMMODE_LO 0xFF8003
#define COMCMD(n)  R16(0xFF8010 + 2 * (n))
#define COMSTAT(n) R16(0xFF8020 + 2 * (n))
#define WORDRAM_2M ((u8 *)0x080000)
#define BANK       ((u8 *)0x0C0000)       /* our 1M bank */

/* harness kernel memory (relocated copy of portal.s: see build_flight.sh) */
#define FP     0x10000
#define BOXES  0x12000
#define QUADS  0x12200
#define VERTS  0x15000
#define VC     0x16000
#define POLYS  0x18000
#define NTA    0x1C800
#define NTB    0x1D000
#define LUT    0x1E000
#define FILLIN 0x30000                    /* bm_frame's polygon list */
#define PSIZE  80

/* pad bits as the main CPU posts them (active high) */
#define P_UP 1
#define P_DOWN 2
#define P_LEFT 4
#define P_RIGHT 8
#define P_B 16
#define P_C 32
#define P_A 64

extern const u8 lvl_boxes[], lvl_quads[], lvl_verts[], lvl_thr[], lvl_path[];
#ifdef TILES
extern const u8 lvl_lut[], lvl_masks[];
void call_be(void);
void call_t2(void);
#else
void call_fill(void);
#endif
void call_fe(void);
u32 ticks(void);

void *memcpy(void *d, const void *s, unsigned long n) { u8 *a = d; const u8 *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int c, unsigned long n) { u8 *a = d; while (n--) *a++ = (u8)c; return d; }

/* ------------------------------------------------------------------ camera */
static s16 P[3];                 /* 8.8 */
static s16 R[3], U[3], F[3];     /* s1.14 */
static s16 vel[3];               /* world, 8.8 units per vblank << 4 (12.4 of 8.8) */
static s16 spin[3];              /* yaw, pitch, roll: s1.14 radians per vblank << 4 */
static s16 cur_box;
static u16 wp = 1;
static u8 autopilot = 1;

static s16 dot14(const s16 *a, const s16 *b) { return (s16)((mul16(a[0], b[0]) + mul16(a[1], b[1]) + mul16(a[2], b[2])) >> 14); }

static void normalise(s16 *v) {
  s32 n = (mul16(v[0], v[0]) + mul16(v[1], v[1]) + mul16(v[2], v[2])) >> 14;   /* ~16384 */
  s16 s = (s16)(24576 - (n >> 1));                                               /* one Newton step */
  for (int i = 0; i < 3; i++) v[i] = (s16)(mul16(v[i], s) >> 14);
}

static void orthonormalise(void) {
  normalise(F);
  s16 d = dot14(U, F);
  for (int i = 0; i < 3; i++) U[i] = (s16)(U[i] - (mul16(F[i], d) >> 14));
  normalise(U);
  R[0] = (s16)((mul16(U[1], F[2]) - mul16(U[2], F[1])) >> 14);
  R[1] = (s16)((mul16(U[2], F[0]) - mul16(U[0], F[2])) >> 14);
  R[2] = (s16)((mul16(U[0], F[1]) - mul16(U[1], F[0])) >> 14);
}

/* rotate a towards b by angle t (s1.14 radians, small): a' = a c + b s, b' = b c - a s */
static void rot(s16 *a, s16 *b, s16 t) {
  if (!t) return;
  s16 c = (s16)(16384 - (mul16(t, t) >> 15));
  for (int i = 0; i < 3; i++) {
    s16 x = a[i], y = b[i];
    a[i] = (s16)((mul16(x, c) + mul16(y, t)) >> 14);
    b[i] = (s16)((mul16(y, c) - mul16(x, t)) >> 14);
  }
}

/* is point p (8.8) inside the union of boxes? returns the box or -1 (tries box `hint` first) */
static s16 box_at_hint(const s16 *p, s16 hint) {
  const s16 *b = (const s16 *)lvl_boxes;
  if (hint >= 0) {
    const s16 *h = b + (hint << 3);
    if (p[0] >= h[0] && p[0] < h[3] && p[1] >= h[1] && p[1] < h[4] && p[2] >= h[2] && p[2] < h[5]) return hint;
  }
  for (s16 k = 0; k < NBOX; k++, b += 8)
    if (p[0] >= b[0] && p[0] < b[3] && p[1] >= b[1] && p[1] < b[4] && p[2] >= b[2] && p[2] < b[5]) return k;
  return -1;
}
static s16 box_at(const s16 *p) { return box_at_hint(p, -1); }

#define MARGIN 77   /* 0.3 units */
/* is the cube of half-size MARGIN around p inside open space? */
static int clear_at(const s16 *p) {
  if (cur_box >= 0) {                                 /* usual case: well inside the current box */
    const s16 *h = (const s16 *)lvl_boxes + (cur_box << 3);
    if (p[0] - MARGIN >= h[0] && p[0] + MARGIN < h[3] && p[1] - MARGIN >= h[1] && p[1] + MARGIN < h[4] &&
        p[2] - MARGIN >= h[2] && p[2] + MARGIN < h[5]) return 1;
  }
  s16 q[3], hint = cur_box;
  for (int k = 0; k < 8; k++) {
    q[0] = p[0] + ((k & 1) ? MARGIN : -MARGIN);
    q[1] = p[1] + ((k & 2) ? MARGIN : -MARGIN);
    q[2] = p[2] + ((k & 4) ? MARGIN : -MARGIN);
    if ((hint = box_at_hint(q, hint)) < 0) return 0;
  }
  return 1;
}

static u16 isqrt32(u32 v) {
  u32 r = 0, bit = 1UL << 30;
  while (bit > v) bit >>= 2;
  while (bit) {
    if (v >= r + bit) { v -= r + bit; r = (r >> 1) + bit; } else r >>= 1;
    bit >>= 2;
  }
  return (u16)r;
}

static s16 clamp(s16 v, s16 lo, s16 hi) { return v < lo ? lo : v > hi ? hi : v; }

#define TURN   491      /* 0.03 rad a vblank (1.5 rad/s at 50Hz), s1.14 */
#define SPEED  16       /* 8.8 units a vblank: 3.2 units/s */

/* k vblanks of movement: the wanted spin and velocity are worked out once, smoothed over the
   k vblanks with adds, then applied as one rotation per axis and one collision-checked move */
static void move(u16 pad, u16 k) {
  s16 tn[3] = {0, 0, 0};          /* wanted spin, s1.14 of TURN */
  s16 mv[3] = {0, 0, 0};          /* wanted velocity, world, 8.8 a vblank << 4 */
  if (autopilot) {
    const s16 *w = (const s16 *)lvl_path + wp + wp + wp;
    s16 d[3] = {(s16)(w[0] - P[0]), (s16)(w[1] - P[1]), (s16)(w[2] - P[2])};
    u16 len = isqrt32((u32)(mul16(d[0], d[0]) + mul16(d[1], d[1]) + mul16(d[2], d[2])));
    if (len < 256) {
      if (++wp >= NPATH) wp = 0;
      len = 0;
    }
    if (len) {
      s16 dn[3];
      for (int i = 0; i < 3; i++) dn[i] = divs((s32)d[i] << 14, (s16)len);
      s16 x = dot14(dn, R), y = dot14(dn, U), z = dot14(dn, F);
      /* turn rate ~ 1.6 x the sideways component, full rate when behind */
      s16 tx = clamp((s16)((mul16(x, 26214) >> 14)), -16384, 16384);
      s16 ty = clamp((s16)((mul16(y, 26214) >> 14)), -16384, 16384);
      if (z < 0) tx = x < 0 ? -16384 : 16384;
      tn[0] = tx; tn[1] = ty;
      s16 sp = z > 13107 ? SPEED * 16 : SPEED * 16 * 35 / 100;
      for (int i = 0; i < 3; i++) mv[i] = (s16)(mul16(dn[i], sp) >> 14);
    }
  } else {
    s16 fwd = (pad & P_B) ? 1 : (pad & P_C) ? -1 : 0;
    s16 vert = 0;
    if (pad & P_A) {
      if (pad & P_LEFT) tn[2] = -16384;
      if (pad & P_RIGHT) tn[2] = 16384;
      if (pad & P_UP) vert = 1;
      if (pad & P_DOWN) vert = -1;
    } else {
      if (pad & P_LEFT) tn[0] = -16384;
      if (pad & P_RIGHT) tn[0] = 16384;
      if (pad & P_UP) tn[1] = 16384;
      if (pad & P_DOWN) tn[1] = -16384;
    }
    s16 fs = fwd > 0 ? SPEED * 16 : fwd < 0 ? -SPEED * 16 : 0, vs = vert > 0 ? SPEED * 16 : vert < 0 ? -SPEED * 16 : 0;
    for (int i = 0; i < 3; i++)
      mv[i] = (s16)((mul16(F[i], fs) + mul16(U[i], vs)) >> 14);
  }
  /* smooth towards the wanted spin and velocity (1/8 a vblank), summing what each vblank adds */
  s16 want[3], dis[3] = {0, 0, 0};
  s32 ang[3] = {0, 0, 0};
  for (int i = 0; i < 3; i++) want[i] = (s16)(mul16(tn[i], TURN) >> 10);   /* << 4 */
  for (u16 n = 0; n < k; n++)
    for (int i = 0; i < 3; i++) {
      spin[i] += (want[i] - spin[i]) >> 3;
      vel[i] += (mv[i] - vel[i]) >> 3;
      ang[i] += spin[i];
      dis[i] += vel[i];
    }
  rot(F, R, (s16)(ang[0] >> 4));                         /* yaw */
  rot(F, U, (s16)(ang[1] >> 4));                         /* pitch */
  rot(U, R, (s16)(ang[2] >> 4));                         /* roll */
  /* move axis by axis, refusing moves that would put the ship within MARGIN of a wall */
  for (int a = 0; a < 3; a++) {
    s16 q[3] = {P[0], P[1], P[2]};
    q[a] += dis[a] >> 4;
    if (clear_at(q)) P[a] = q[a];
    else vel[a] = 0;
  }
  cur_box = box_at_hint(P, cur_box);
}

/* ------------------------------------------------------------------ bitmap: front end -> fill list */
#ifndef TILES
static u8 shade5[8] = {0, 1, 1, 2, 2, 3, 3, 4};
typedef struct { s16 x, y; } pt;

/* clip polygon against x >= e (side 0), x <= e (1), y >= e (2), y <= e (3) */
static int clip_edge(const pt *in, int n, pt *out, int side, s16 e) {
  int m = 0;
  for (int i = 0; i < n; i++) {
    pt p = in[i], q = in[i + 1 < n ? i + 1 : 0];
    s16 dp, dq;
    switch (side) {
      case 0: dp = p.x - e; dq = q.x - e; break;
      case 1: dp = e - p.x; dq = e - q.x; break;
      case 2: dp = p.y - e; dq = q.y - e; break;
      default: dp = e - p.y; dq = e - q.y; break;
    }
    if (dp >= 0) out[m++] = p;
    if ((dp >= 0) != (dq >= 0)) {
      pt r;
      if (side < 2) { r.x = e; r.y = p.y + divs(mul16(q.y - p.y, e - p.x), q.x - p.x); }
      else          { r.y = e; r.x = p.x + divs(mul16(q.x - p.x, e - p.y), q.y - p.y); }
      out[m++] = r;
    }
  }
  return m;
}

static u16 build_fill_list(void) {
  s16 np = *(volatile s16 *)(FP + 28);
  u8 *o = (u8 *)FILLIN + 2;
  u16 count = 0;
  pt a[24], b[24];
  for (s16 k = np - 1; k >= 0; k--) {                    /* back to front */
    const u8 *rec = (const u8 *)POLYS + mul16(k, PSIZE);
    int n = *(const s16 *)rec;
    if (n < 3) continue;
    s16 x0 = 32767, x1 = -32768, y0 = 32767, y1 = -32768;
    for (int i = 0; i < n; i++) {
      a[i].x = ((const s16 *)(rec + 2))[2 * i] - 256;
      a[i].y = ((const s16 *)(rec + 2))[2 * i + 1] - 256;
      if (a[i].x < x0) x0 = a[i].x;
      if (a[i].x > x1) x1 = a[i].x;
      if (a[i].y < y0) y0 = a[i].y;
      if (a[i].y > y1) y1 = a[i].y;
    }
    if (x1 <= 0 || x0 >= 4096 || y1 <= 0 || y0 >= 2560) continue;
    if (x0 < 0) { n = clip_edge(a, n, b, 0, 0); for (int i = 0; i < n; i++) a[i] = b[i]; }
    if (n >= 3 && x1 > 4096) { n = clip_edge(a, n, b, 1, 4096); for (int i = 0; i < n; i++) a[i] = b[i]; }
    if (n >= 3 && y0 < 0) { n = clip_edge(a, n, b, 2, 0); for (int i = 0; i < n; i++) a[i] = b[i]; }
    if (n >= 3 && y1 > 2560) { n = clip_edge(a, n, b, 3, 2560); for (int i = 0; i < n; i++) a[i] = b[i]; }
    /* drop repeated points and degenerate polygons */
    int m = 0;
    for (int i = 0; i < n; i++)
      if (!m || a[i].x != a[m - 1].x || a[i].y != a[m - 1].y) a[m++] = a[i];
    while (m > 1 && a[0].x == a[m - 1].x && a[0].y == a[m - 1].y) m--;
    if (m < 3) continue;
    s32 area = 0;
    for (int i = 0; i < m; i++) {
      pt p = a[i], q = a[i + 1 < m ? i + 1 : 0];
      area += mul16(p.x, q.y) - mul16(q.x, p.y);
    }
    if (area <= 0) continue;
    u8 colour = rec[66], shade = rec[67];
    *o++ = (u8)(1 + (colour - 1) * 5 + shade5[shade & 7]);
    *o++ = (u8)m;
    for (int i = 0; i < m; i++) {
      *(s16 *)o = a[i].x; o += 2;
      *(s16 *)o = a[i].y; o += 2;
    }
    count++;
  }
  *(u16 *)FILLIN = count;
  return count;
}
#endif

/* ------------------------------------------------------------------ tiles: tile set at boot */
#ifdef TILES
/* 76 shapes x 8 colours (tile n*8+c: mask pixels = colour c+1, others transparent), then the
   8 solid tiles (colour 1..8). The main CPU puts the first block at VRAM 0, the solids at
   tile 2040 (0xFF00). */
static void make_tileset(u8 *dst) {
  u32 *o = (u32 *)dst;
  for (int s = 0; s < NCANON; s++)
    for (u32 c = 1; c <= 8; c++)
      for (int y = 0; y < 8; y++) {
        u8 m = lvl_masks[s * 8 + y];
        u32 row = 0;
        for (int x = 0; x < 8; x++) row = (row << 4) | ((m & (0x80 >> x)) ? c : 0);
        *o++ = row;
      }
  for (u32 c = 1; c <= 8; c++) {
    u32 row = c | c << 4; row |= row << 8; row |= row << 16;
    for (int y = 0; y < 8; y++) *o++ = row;
  }
}
#endif

/* ------------------------------------------------------------------ main */
static u16 ms(u32 t) { return (u16)(mulu16((u16)(t > 65535 ? 65535 : t), 2013) >> 16); }

static void swap_banks(void) {
  u8 v = (u8)((R8(MEMMODE_LO) & 1) ^ 0x05);
  do { R8(MEMMODE_LO) = v; } while ((R8(MEMMODE_LO) ^ v) & 1);
}

int main(void) {
  /* kernel memory and level */
  memset((void *)FP, 0, 0xF000);                    /* FP..LUT end; not the INT2 hook at 0x1FFF0 */
  memcpy((void *)BOXES, lvl_boxes, NBOX * 16);
  memcpy((void *)QUADS, lvl_quads, QUADS_BYTES);
  memcpy((void *)VERTS, lvl_verts, NVERT * 6);
  memcpy((void *)(FP + 256), lvl_thr, 6 * 9 * 4);
#ifdef TILES
  memcpy((void *)LUT, lvl_lut, 4096);
  /* tile set through 2M Word RAM (ours since sp_init), then 1M mode */
  while (!(R8(MEMMODE_LO) & 2)) ;                    /* wait until main hands us Word RAM */
  make_tileset(WORDRAM_2M);
  COMSTAT(4) = 1;                                    /* tiles ready */
  do { R8(MEMMODE_LO) = 0x01; } while (!(R8(MEMMODE_LO) & 1));  /* RET: give it to main */
  while (!(R8(MEMMODE_LO) & 2)) ;                    /* DMNA: main has given it back */
  while (COMCMD(4) != 1) ;
#endif
  R8(MEMMODE_LO) = 0x04;                             /* 1M mode, RET = 0 */
  memset(BANK, 0, 0x20000);                          /* our bank */
  swap_banks();
  memset(BANK, 0, 0x20000);                          /* and the other one */
  swap_banks();

  /* start camera: the prototype's (first waypoint, looking along +z) */
  const s16 *w0 = (const s16 *)lvl_path;
  P[0] = w0[0]; P[1] = w0[1]; P[2] = w0[2];
  R[0] = 16384; U[1] = 16384; F[2] = 16384;
  cur_box = box_at(P);

  u16 image = 0, frame = 0, last_vb = COMCMD(2), last_start = COMCMD(3), prev_vb = last_vb;
  for (;;) {
    u32 t0 = ticks();
    u16 vb = COMCMD(2), pad = COMCMD(1), st = COMCMD(3);
    if (st != last_start) { autopilot ^= 1; last_start = st; vel[0] = vel[1] = vel[2] = 0; }
    u16 k = vb - last_vb;
    last_vb = vb;
    if (k > 8) k = 8;
    move(pad, k);
    orthonormalise();
    u32 tm = ticks();

    /* front end */
    frame++;
    if (!frame) { memset((void *)VC, 0, NVERT * 24); frame = 1; }
    s16 *fp = (s16 *)FP;
    fp[0] = P[0]; fp[1] = P[1]; fp[2] = P[2];
    fp[3] = (s16)frame;
    for (int i = 0; i < 3; i++) { fp[4 + i] = R[i]; fp[7 + i] = U[i]; fp[10 + i] = F[i]; }
    fp[13] = NBOX;
#if defined(TILES) || defined(OLDFE)
    call_fe();
#else
    fe_bitmap(P, R, U, F, (u8 *)FILLIN);
#endif
    u32 t1 = ticks();
#ifdef TILES
    call_be();
    call_t2();
    /* visible 32x20 of the 37-wide nametables (tiles 2..33, rows 2..21): plane A, then B */
    u16 *o = (u16 *)BANK;
    for (int j = 2; j < 22; j++) {
      const u16 *a = (const u16 *)NTA + j * 37 + 2;
      for (int i = 0; i < 32; i++) {
        u16 v = a[i];
        *o++ = v ? v : 800;                          /* 0 = no plane A tile: the blank tile */
      }
    }
    for (int j = 2; j < 22; j++) {
      const u16 *b = (const u16 *)NTB + j * 37 + 2;
      for (int i = 0; i < 32; i++) *o++ = b[i];
    }
#else
#ifdef OLDFE
    build_fill_list();
#endif
    call_fill();
#endif
    u32 t2 = ticks();
    /* camera of this image, for checking against the Python model: bank + 0x10000 */
    s16 *cm = (s16 *)(BANK + 0x10000);
    cm[0] = 0x4341;                                  /* 'CA' marker */
    for (int i = 0; i < 14; i++) cm[1 + i] = fp[i];

    while (COMCMD(0) != image) ;                     /* main has finished with the other bank */
    u32 t3 = ticks();
    swap_banks();
    image++;
    COMSTAT(1) = ms(t2 - t0);
    COMSTAT(2) = ms(t1 - tm);                        /* front end */
    COMSTAT(4) = ms(tm - t0);                        /* movement and collision */
    COMSTAT(3) = autopilot;
    COMSTAT(5) = cur_box;
    COMSTAT(6) = vb - prev_vb;                       /* vblanks per loop */
    COMSTAT(7) = ms(t3 - t2);                        /* waiting for the main CPU (bank swap) */
    prev_vb = vb;
    COMSTAT(0) = image;
  }
}
