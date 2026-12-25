/*
  Texture spike, sub CPU program: portal level, textured walls drawn by the Mega CD graphics
  ASIC (stamp / trace rendering) into a 256x160 4bpp image in 2M Word RAM.

  Per image:
    prep (while the main CPU copies the last image out of Word RAM):
      read the pad, move the camera, front end: portal traversal with screen rectangles only
      (no portal-window polygon clipping), project each visible wall, clip only to the near
      plane and a guard band, and make a draw item: outline, job rectangle (outline bounds
      within its box's window rectangle), the wall's projective texture constants and stamp map
    render (once the main CPU hands Word RAM back):
      clear the image to 0, set the ASIC to underwrite (only writes where the image is 0), then
      front to back for each item: build its trace table (exact texture coordinates where the
      outline crosses every Nth line, linear in between, affine across each line) and start an
      ASIC job over the item's rectangle. The texture sits in a stamp map surrounded by stamp 0
      (transparent) with repeat off, so pixels in the rectangle but outside the wall read 0 and
      write nothing; nearer walls (drawn first) mask farther ones.
    then return Word RAM to the main CPU and post timings.

  Camera: position 8.8 grid units, orientation s1.14 (as the harness). Screen coordinates
  in 1/16 pixel of the 256x160 view. No libgcc: 16-bit multiplies/divides via inline asm.
*/
#include "gen.h"

typedef signed char s8;
typedef unsigned char u8;
typedef signed short s16;
typedef unsigned short u16;
typedef signed long s32;
typedef unsigned long u32;

#define R8(a)  (*(volatile u8 *)(a))
#define R16(a) (*(volatile u16 *)(a))
#define MEMMODE_LO 0xFF8003
#define COMCMD(n)  R16(0xFF8010 + 2 * (n))
#define COMSTAT(n) R16(0xFF8020 + 2 * (n))
#define GA_STAMPSIZE R16(0xFF8058)
#define GA_MAPBASE   R16(0xFF805A)
#define GA_VCELL     R16(0xFF805C)
#define GA_IMGSTART  R16(0xFF805E)
#define GA_IMGOFF    R16(0xFF8060)
#define GA_HDOT      R16(0xFF8062)
#define GA_VDOT      R16(0xFF8064)
#define GA_TRACE     R16(0xFF8066)

/* 2M Word RAM layout (sub CPU sees it at 0x080000; offsets below are from its start) */
#define WR        0x080000
#define O_STAMPS  0x00000        /* 32x32 stamp k at k*512, k = 1..80 */
#define O_MAPS    0x0C000        /* 320 stamp maps of 8x8 entries (128 bytes) */
#define O_IMG     0x20000        /* image: 32 columns x 20 cells, column-major, 20480 bytes */
#define O_CAM     0x25000        /* camera of the image, for the check tools (main copies it) */
#define O_TRACE   0x26000        /* trace tables, 8 bytes a line */
#define TRACE_END 0x40000

#ifndef SAMPLE_N
#define SAMPLE_N  0              /* exact texture coordinates every N lines (power of 2); 0 = per wall */
#endif
#ifndef STRIP_SH
#define STRIP_SH 4                 /* narrowest strips: 16 pixels */
#endif
#ifndef STRIP_MAX_SH
#define STRIP_MAX_SH 8             /* widest: 256 (per wall, from its perspective across x) */
#endif
#define MAXB  (256 / (1 << STRIP_SH) + 2)    /* strip boundaries */
#define NMAT 5
#define M_PANEL 0
#define M_PLATE 1
#define M_PIPES 2
#define M_GRATE 3
#define M_LIGHT 4
#ifndef ADAPT
#define ADAPT 6                  /* per-wall spacing: under 1/2^(ADAPT-4) change in N.d a segment */
#endif
#ifndef SAMPLE_SH_MIN
#define SAMPLE_SH_MIN 2              /* adaptive: never fewer than 4 lines a sample */
#endif
#define SAMPLE_SH (SAMPLE_N == 1 ? 0 : SAMPLE_N == 2 ? 1 : SAMPLE_N == 4 ? 2 : SAMPLE_N == 8 ? 3 : SAMPLE_N == 16 ? 4 : SAMPLE_N == 32 ? 5 : 6)

#define P_UP 1
#define P_DOWN 2
#define P_LEFT 4
#define P_RIGHT 8
#define P_B 16
#define P_C 32
#define P_A 64

extern const s16 lvl_boxes[], lvl_quads[], lvl_verts[], lvl_path[];
u32 ticks(void);
void bench_fe(void);
void bench_tr(void);
void clear_image(void *p);   /* 20480 bytes */
u16 *emit_lines(u16 *t, const s32 *vals, const s32 *steps, int n);  /* n >= 1 */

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
void *memcpy(void *d, const void *s, unsigned long n) { u8 *a = d; const u8 *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int c, unsigned long n) { u8 *a = d; while (n--) *a++ = (u8)c; return d; }

/* ------------------------------------------------------------------ camera and movement
   (same as disc_tests/common/flight.c) */
static s16 P[3];
static s16 R[3], U[3], F[3];
static s16 vel[3];
static s16 spin[3];
static u16 wp = 1;
static u8 autopilot = 1;

static s16 dot14(const s16 *a, const s16 *b) { return (s16)((mul16(a[0], b[0]) + mul16(a[1], b[1]) + mul16(a[2], b[2])) >> 14); }

static void normalise(s16 *v) {
  s32 n = (mul16(v[0], v[0]) + mul16(v[1], v[1]) + mul16(v[2], v[2])) >> 14;
  s16 s = (s16)(24576 - (n >> 1));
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

static void rot(s16 *a, s16 *b, s16 t) {
  if (!t) return;
  s16 c = (s16)(16384 - (mul16(t, t) >> 15));
  for (int i = 0; i < 3; i++) {
    s16 x = a[i], y = b[i];
    a[i] = (s16)((mul16(x, c) + mul16(y, t)) >> 14);
    b[i] = (s16)((mul16(y, c) - mul16(x, t)) >> 14);
  }
}

/* box lookup with a hint, and the movement from disc_tests/common/flight.c's speed pass:
   k vblanks of movement worked out once per image (wanted spin and velocity once, smoothing
   summed with adds, one rotation per axis, one collision-checked move) */
static s16 last_box;
static int in_box(const s16 *p, const s16 *b) {
  return p[0] >= (b[0] << 8) && p[0] < (b[3] << 8) && p[1] >= (b[1] << 8) && p[1] < (b[4] << 8) &&
         p[2] >= (b[2] << 8) && p[2] < (b[5] << 8);
}
static __attribute__((noinline)) s16 box_at(const s16 *p) {
  if (in_box(p, lvl_boxes + 8 * last_box)) return last_box;
  const s16 *b = lvl_boxes;
  for (s16 k = 0; k < NBOX; k++, b += 8)
    if (in_box(p, b)) return k;
  return -1;
}

#define MARGIN 77
static __attribute__((noinline)) int clear_at(const s16 *p) {
  const s16 *h = lvl_boxes + 8 * last_box;
  if (p[0] - MARGIN >= (h[0] << 8) && p[0] + MARGIN < (h[3] << 8) && p[1] - MARGIN >= (h[1] << 8) &&
      p[1] + MARGIN < (h[4] << 8) && p[2] - MARGIN >= (h[2] << 8) && p[2] + MARGIN < (h[5] << 8)) return 1;
  s16 q[3];
  for (int k = 0; k < 8; k++) {
    q[0] = p[0] + ((k & 1) ? MARGIN : -MARGIN);
    q[1] = p[1] + ((k & 2) ? MARGIN : -MARGIN);
    q[2] = p[2] + ((k & 4) ? MARGIN : -MARGIN);
    if (box_at(q) < 0) return 0;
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

#define TURN   491
#define SPEED  16

static __attribute__((noinline)) void move(u16 pad, u16 k) {
  s16 tn[3] = {0, 0, 0};
  s16 mv[3] = {0, 0, 0};
  if (autopilot) {
    const s16 *w = lvl_path + wp + wp + wp;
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
  s16 want[3], dis[3] = {0, 0, 0};
  s32 ang[3] = {0, 0, 0};
  for (int i = 0; i < 3; i++) want[i] = (s16)(mul16(tn[i], TURN) >> 10);
  for (u16 n = 0; n < k; n++)
    for (int i = 0; i < 3; i++) {
      spin[i] += (want[i] - spin[i]) >> 3;
      vel[i] += (mv[i] - vel[i]) >> 3;
      ang[i] += spin[i];
      dis[i] += vel[i];
    }
  rot(F, R, (s16)(ang[0] >> 4));
  rot(F, U, (s16)(ang[1] >> 4));
  rot(U, R, (s16)(ang[2] >> 4));
  for (int a = 0; a < 3; a++) {
    s16 q[3] = {P[0], P[1], P[2]};
    q[a] += dis[a] >> 4;
    if (clear_at(q)) P[a] = q[a];
    else vel[a] = 0;
  }
  s16 nb = box_at(P);
  if (nb >= 0) last_box = nb;
}

/* ------------------------------------------------------------------ front end */
#define NEAR   32      /* 0.125 grid units, 8.8 */
#define GUARD  6       /* guard band: |x|, |y| <= 6 z, so screen coordinates fit 16 bits */
#define FOC16  2432    /* 152 pixels, in 1/16 pixel */
#define MAXV   12
#define MAXITEM 96

typedef struct { s16 x, y, z; } v3;

typedef struct {
  s16 n, nsh, ssh;               /* points; log2 of lines between samples; log2 of strip width */
  s16 x[MAXV], y[MAXV];          /* outline, 1/16 pixel */
  s16 miny, maxy;                /* outline y range */
  s16 cx0, cy0, cx1, cy1;        /* job rectangle, pixels, inclusive */
  s16 Nu[3], Nv[3], N[3];        /* u = 512 (Nu.d)/(N.d) texels*8 ... see make_item */
  u16 map;                       /* stamp map register value */
} Item;

static Item items[MAXITEM];
static s16 nitems;
u16 frame;
u16 vstamp[NVERT];
s16 vcx[NVERT], vcy[NVERT], vcz[NVERT];
u8 voc[NVERT];
static s16 vsx[NVERT], vsy[NVERT];   /* screen position, once proj_vert has run */
u8 vproj[NVERT], vfr[NVERT];             /* outcode: bit k set = outside clip plane k */
static s16 win[NBOX][4];         /* per box window rectangle x0 y0 x1 y1 (pixels, inclusive) */
static u8 bstate[NBOX];          /* 0 unseen, 1 queued, 2 done */
#define QMAX (NBOX + 8)
static s16 queue[QMAX];
static u16 n_faces, n_walls_culled, n_boxes;

/* per-frame tables: camera-space contribution of grid coordinate c on world axis a:
   TX[a][c] = (c*256 - P[a]) * R[a] >> 14 etc., built by adds (grid coordinates 0..GRIDN-1) */
#define GRIDN 25
s16 TX[3][GRIDN], TY[3][GRIDN], TZ[3][GRIDN];
static void make_tables(void) {
  for (int a = 0; a < 3; a++) {
    s32 x = -mul16(P[a], R[a]), y = -mul16(P[a], U[a]), z = -mul16(P[a], F[a]);
    s32 dx = (s32)R[a] << 8, dy = (s32)U[a] << 8, dz = (s32)F[a] << 8;
    for (int c = 0; c < GRIDN; c++) {
      TX[a][c] = (s16)(x >> 14); TY[a][c] = (s16)(y >> 14); TZ[a][c] = (s16)(z >> 14);
      x += dx; y += dy; z += dz;
    }
  }
}
static void grid_cam(s16 gx, s16 gy, s16 gz, s16 *o) {
  o[0] = (s16)(TX[0][gx] + TX[1][gy] + TX[2][gz]);
  o[1] = (s16)(TY[0][gx] + TY[1][gy] + TY[2][gz]);
  o[2] = (s16)(TZ[0][gx] + TZ[1][gy] + TZ[2][gz]);
}

void cam_vert_a(int i);   /* vtx.s */
static inline void cam_vert(int i) { if (vstamp[i] != frame) cam_vert_a(i); }

static void proj_vert(int i) {
  if (vproj[i]) return;
  vproj[i] = 1;
  vsx[i] = (s16)(2048 + divs(mul16(vcx[i], FOC16), vcz[i]));
  vsy[i] = (s16)(1280 - divs(mul16(vcy[i], FOC16), vcz[i]));
}

/* clip a camera-space polygon against plane f(p) >= 0, f = a z + b x + c y + d (as s32) */
static __attribute__((noinline)) s32 plane_f(const v3 *p, int k) {
  switch (k) {
    case 0: return (s32)p->z - NEAR;
    case 1: return (s32)p->z * GUARD - p->x;
    case 2: return (s32)p->z * GUARD + p->x;
    case 3: return (s32)p->z * GUARD - p->y;
    default: return (s32)p->z * GUARD + p->y;
  }
}

static __attribute__((noinline)) int clip_plane(const v3 *in, int n, v3 *out, int k) {
  int m = 0;
  for (int i = 0; i < n; i++) {
    const v3 *a = &in[i], *b = &in[i + 1 < n ? i + 1 : 0];
    s32 fa = plane_f(a, k), fb = plane_f(b, k);
    if (fa >= 0) out[m++] = *a;
    if ((fa >= 0) != (fb >= 0)) {
      s32 den = fa - fb;
      while (den > 32767 || den < -32767) { den >>= 1; fa >>= 1; }
      s16 t = den ? divs(fa << 15, (s16)den) : 0;          /* 0..32768, 1.15 */
      if (t < 0) t = 32767;
      v3 r;
      r.x = (s16)(a->x + (mul16((s16)(b->x - a->x), t) >> 15));
      r.y = (s16)(a->y + (mul16((s16)(b->y - a->y), t) >> 15));
      r.z = (s16)(a->z + (mul16((s16)(b->z - a->z), t) >> 15));
      out[m++] = r;
    }
  }
  return m;
}

/* project a quad's 4 corners (camera space in the cache), clipping where needed.
   Returns the number of outline points written to sx/sy (0 if nothing in front). */
static __attribute__((noinline)) int outline(const s16 *q, s16 *sx, s16 *sy) {
  v3 a[MAXV], b[MAXV];
  int n = 4, need = 0, all = 255, allb = 1;
  for (int i = 0; i < 4; i++) {
    int v = q[5 + i];
    cam_vert(v);
    a[i].x = vcx[v]; a[i].y = vcy[v]; a[i].z = vcz[v];
    need |= voc[v];
    all &= voc[v];
    allb &= vfr[v];
  }
#ifdef NOTIGHT
  if ((all & 1) || (!(need & 1) && ((all & 0xE0) || allb))) return 0;
#else
  if ((all & 0xE1) || allb) return 0;               /* behind, or outside one tight side plane */
#endif
  need &= 31;                                        /* clip only to near plane and guard band */
  if (!need) {
    for (int i = 0; i < 4; i++) { int v = q[5 + i]; proj_vert(v); sx[i] = vsx[v]; sy[i] = vsy[v]; }
    return 4;
  }
  for (int k = 0; k < 5 && n >= 3; k++) {
    if (!(need & (1 << k))) continue;
    n = clip_plane(a, n, b, k);
    for (int i = 0; i < n; i++) a[i] = b[i];
  }
  if (n < 3) return 0;
  for (int i = 0; i < n; i++) {
    sx[i] = (s16)(2048 + divs(mul16(a[i].x, FOC16), a[i].z));
    sy[i] = (s16)(1280 - divs(mul16(a[i].y, FOC16), a[i].z));
  }
  return n;
}

/* pixel rectangle covered by an outline (pixel centres inside its bounds), clipped to w */
static __attribute__((noinline)) int rect_of(const s16 *sx, const s16 *sy, int n, const s16 *w, s16 *r, s16 *miny, s16 *maxy) {
  s16 x0 = 32767, x1 = -32768, y0 = 32767, y1 = -32768;
  for (int i = 0; i < n; i++) {
    if (sx[i] < x0) x0 = sx[i];
    if (sx[i] > x1) x1 = sx[i];
    if (sy[i] < y0) y0 = sy[i];
    if (sy[i] > y1) y1 = sy[i];
  }
  if (miny) { *miny = y0; *maxy = y1; }
  r[0] = (s16)((x0 - 8 + 15) >> 4);
  r[2] = (s16)((x1 - 8) >> 4);
  r[1] = (s16)((y0 - 8 + 15) >> 4);
  r[3] = (s16)((y1 - 8) >> 4);
  if (r[0] < w[0]) r[0] = w[0];
  if (r[1] < w[1]) r[1] = w[1];
  if (r[2] > w[2]) r[2] = w[2];
  if (r[3] > w[3]) r[3] = w[3];
  return r[0] <= r[2] && r[1] <= r[3];
}

static __attribute__((noinline)) int facing(const s16 *q) {
  s16 a = q[0], plane = q[1], normal = q[2];
  s16 d = (s16)(P[a] - (plane << 8));
  return normal > 0 ? d > 0 : d < 0;
}

static __attribute__((noinline)) void cam_axis(int ax, int sg, s16 *o) {   /* camera-space coordinates of world axis vector */
  o[0] = sg > 0 ? R[ax] : -R[ax];
  o[1] = sg > 0 ? U[ax] : -U[ax];
  o[2] = sg > 0 ? F[ax] : -F[ax];
}

static __attribute__((noinline)) void make_item(const s16 *q, const s16 *w) {
  if (nitems >= MAXITEM) return;
  Item *it = &items[nitems];
  int n = outline(q, it->x, it->y);
  if (!n) { n_walls_culled++; return; }
  s16 r[4];
  if (!rect_of(it->x, it->y, n, w, r, &it->miny, &it->maxy)) { n_walls_culled++; return; }
  it->n = (s16)n;
  it->cx0 = r[0]; it->cy0 = r[1]; it->cx1 = r[2]; it->cy1 = r[3];

  /* material by surface: floors grating, ceilings lit panels, walls by level colour.
     Shade band from the depth of the wall's centre, then by direction: x walls and
     ceilings a band darker (the ceiling lights themselves don't darken). */
  s32 zs = 0;
  for (int i = 0; i < 4; i++) zs += vcz[q[5 + i]];
  s16 zc = (s16)(zs >> 2);
  s16 s = zc < 640 ? 3 : zc < 1280 ? 2 : zc < 2304 ? 1 : 0;
  int mat;
  if (q[0] == 1) mat = q[2] > 0 ? M_GRATE : M_LIGHT;
  else if (q[4] == 2) mat = M_PLATE;
  else mat = (((q[9] + q[11] + q[10]) >> 1) & 1) ? M_PIPES : M_PANEL;   /* steel walls: panels or pipes */
  if (q[0] == 0 || mat == M_LIGHT) s--;
  if (s < 0) s = 0;
  s16 ww = q[16], hh = q[17];
  it->map = (u16)((O_MAPS + ((((mat * 4 + s) * 4 + (ww - 1)) * 4 + (hh - 1)) << 7)) >> 2);

  /* projective texture constants. Wall point = O + u A + v B (u, v in grid units); a screen
     point's ray d = (x', y', FOC). Then u = (Nu.d)/(N.d), v = (Nv.d)/(N.d) with
     Nu = O x B, Nv = A x O, N = B x A. O in 8.8, A and B s1.14: Nu, Nv 8.8, N s1.14. */
  s16 O[3], A[3], B[3];
  grid_cam(q[9], q[10], q[11], O);
  cam_axis(q[12], q[13], A);
  cam_axis(q[14], q[15], B);
  it->Nu[0] = (s16)((mul16(O[1], B[2]) - mul16(O[2], B[1])) >> 14);
  it->Nu[1] = (s16)((mul16(O[2], B[0]) - mul16(O[0], B[2])) >> 14);
  it->Nu[2] = (s16)((mul16(O[0], B[1]) - mul16(O[1], B[0])) >> 14);
  it->Nv[0] = (s16)((mul16(A[1], O[2]) - mul16(A[2], O[1])) >> 14);
  it->Nv[1] = (s16)((mul16(A[2], O[0]) - mul16(A[0], O[2])) >> 14);
  it->Nv[2] = (s16)((mul16(A[0], O[1]) - mul16(A[1], O[0])) >> 14);
  /* N = B x A: A, B are world axes, so it is a world axis too: e_n with n = 3 - au - bv
     and sign from the axis order (cyclic pairs give +, so B x A is - for cyclic (A,B)) */
  {
    int au = q[12], bv = q[14], n = 3 - au - bv;
    int sg = q[13] * q[15] * ((bv == (au == 2 ? 0 : au + 1)) ? -1 : 1);
    cam_axis(n, sg, it->N);
  }
  /* lines between exact samples: from how much N.d (the depth term) changes down the job,
     relative to its value at the job's centre; aim for under 1/16 change per segment */
  {
    s16 xc = (s16)(((it->cx0 + it->cx1) << 3) + 8 - 2048), yc = (s16)(1280 - (((it->cy0 + it->cy1) << 3) + 8));
    s32 dc = mul16(it->N[0], xc) + mul16(it->N[1], yc) + mul16(it->N[2], FOC16);
    if (dc < 0) dc = -dc;
    s32 ny = it->N[1] < 0 ? -it->N[1] : it->N[1];
    int sh = 6;                                      /* 64 lines */
    while (sh > SAMPLE_SH_MIN && (ny << (ADAPT + sh)) >= dc) sh--;
    it->nsh = (s16)sh;
    /* strip width likewise, from the change of N.d across the screen */
    s32 nx = it->N[0] < 0 ? -it->N[0] : it->N[0];
    int ss = STRIP_MAX_SH;
    while (ss > STRIP_SH && (nx << (ADAPT + ss)) >= dc) ss--;
    it->ssh = (s16)ss;
  }
  nitems++;
}

static __attribute__((noinline)) void front_end(void) {
  frame++;
  make_tables();
  if (!frame) { for (int i = 0; i < NVERT; i++) vstamp[i] = 0; frame = 1; }
  nitems = 0; n_faces = 0; n_walls_culled = 0; n_boxes = 0;
  for (int k = 0; k < NBOX; k++) bstate[k] = 0;
  s16 cb = box_at(P);
  if (cb < 0) return;
  int qh = 0, qt = 0, revisits = 0;
  win[cb][0] = 0; win[cb][1] = 0; win[cb][2] = 255; win[cb][3] = 159;
  bstate[cb] = 1; queue[qt++] = cb;
  while (qh < qt) {
    s16 b = queue[qh++];
    n_boxes++;
    bstate[b] = 2;
    const s16 *bx = lvl_boxes + 8 * b;
    const s16 *q = lvl_quads + 18 * bx[6];
    for (int k = 0; k < bx[7]; k++, q += 18) {
      if (!facing(q)) continue;
      n_faces++;
      if (q[3] == 0) { make_item(q, win[b]); continue; }
      /* portal: child window = the portal's screen rectangle within ours */
      s16 to = q[4];
      s16 sx[MAXV], sy[MAXV], r[4];
      int behind = 0;
      for (int i = 0; i < 4; i++) { cam_vert(q[5 + i]); if (vcz[q[5 + i]] < NEAR) behind = 1; }
      if (behind) { r[0] = win[b][0]; r[1] = win[b][1]; r[2] = win[b][2]; r[3] = win[b][3]; }
      else {
        int n = outline(q, sx, sy);
        if (!n || !rect_of(sx, sy, n, win[b], r, 0, 0)) continue;
      }
      if (bstate[to] == 0) {
        win[to][0] = r[0]; win[to][1] = r[1]; win[to][2] = r[2]; win[to][3] = r[3];
        bstate[to] = 1; if (qt < QMAX) queue[qt++] = to;
      } else if (bstate[to] == 1) {                      /* queued: grow its window */
        if (r[0] < win[to][0]) win[to][0] = r[0];
        if (r[1] < win[to][1]) win[to][1] = r[1];
        if (r[2] > win[to][2]) win[to][2] = r[2];
        if (r[3] > win[to][3]) win[to][3] = r[3];
      } else if (to != cb && (r[0] < win[to][0] || r[1] < win[to][1] || r[2] > win[to][2] || r[3] > win[to][3])) {
        /* already drawn with a smaller window: draw it again with the union (underwrite
           keeps what is already there, so only the newly uncovered pixels change) */
        if (r[0] < win[to][0]) win[to][0] = r[0];
        if (r[1] < win[to][1]) win[to][1] = r[1];
        if (r[2] > win[to][2]) win[to][2] = r[2];
        if (r[3] > win[to][3]) win[to][3] = r[3];
        if (qt < QMAX && revisits < 8) { bstate[to] = 1; queue[qt++] = to; revisits++; }
      }
    }
  }
}

/* ------------------------------------------------------------------ trace tables
   Each wall is drawn as vertical strips STRIP pixels wide (the last one narrower), one ASIC
   job each. A trace line is a straight walk through texture space, so within a strip the
   texture is affine across the line; at the strip edges it is exact. Down a strip edge (fixed
   screen x) an upright wall's texture coordinates are linear in y, so exact samples are only
   needed every 2^nsh lines, which make_item picks from how fast the wall's depth changes
   down the screen (dense on floors and ceilings). Between samples everything is linear. */

#define MAXR  44                   /* sample rows: 160 / 4 + 2 */

static s32 mul32(s32 a, s16 n) {             /* a * n, n >= 0 small: no libgcc */
  s16 hi = (s16)(a >> 16);
  u16 lo = (u16)a;
  return (mul16(hi, n) << 16) + (s32)mulu16(lo, (u16)n);
}

static s16 SU[MAXR][MAXB], SV[MAXR][MAXB], DU[MAXR][MAXB], DV[MAXR][MAXB];
static s16 SLO[MAXB], SHI[MAXB];   /* per strip: outline rows (job-relative), SLO > SHI = none */
static u16 lines_total, samples_total, jobs_total;
void row_points(s32 *in, s16 *su, s16 *sv, int n);   /* pts.s */
void row_steps(const s16 *su, const s16 *sv, s16 *du, s16 *dv, int n, int sh);

static s16 clamp32k(s32 v) { return v > 32000 ? 32000 : v < -32000 ? -32000 : (s16)v; }

/* exact samples for an item: rows r_k (job rows) x strip edges x_j (pixel centres), and the
   per-pixel steps of every strip at every sample row. Returns the job height. */
static __attribute__((noinline)) int item_samples(const Item *it, s16 *rows, int *nrows, s16 *bx, int *nb) {
  int h = it->cy1 - it->cy0 + 1, w = it->cx1 - it->cx0 + 1;
  int sn = SAMPLE_N ? SAMPLE_N : 1 << it->nsh;
  int nr = 0;
  for (int r = 0; r < h - 1; r += sn) rows[nr++] = (s16)r;
  rows[nr++] = (s16)(h - 1);
  int ssh = it->ssh, strip = 1 << ssh;
  int n = 0;
  for (int x = 0; x < w; x += strip) bx[n++] = (s16)x;
  int reg = n;                                       /* edges at multiples of the strip width */
  if (bx[n - 1] != w - 1) bx[n++] = (s16)(w - 1);
  s16 lastw = (s16)(bx[n - 1] - bx[n - 2 < 0 ? 0 : n - 2]);   /* last strip's edge-to-edge width */
  s16 x0p = (s16)(it->cx0 * 16 + 8 - 2048);
  s32 in[7];
  in[3] = mul16(it->Nu[0], (s16)(16 * strip)); in[4] = mul16(it->Nv[0], (s16)(16 * strip)); in[5] = mul16(it->N[0], (s16)(16 * strip));
  in[6] = 0;
  s32 lu = mul16(it->Nu[0], (s16)(16 * (w - 1))), lv = mul16(it->Nv[0], (s16)(16 * (w - 1))), ld = mul16(it->N[0], (s16)(16 * (w - 1)));
  s32 cu = mul16(it->Nu[2], FOC16) + mul16(it->Nu[0], x0p);
  s32 cv = mul16(it->Nv[2], FOC16) + mul16(it->Nv[0], x0p);
  s32 cd = mul16(it->N[2], FOC16) + mul16(it->N[0], x0p);
  int nreg = n - 1;                                  /* strips with the regular width */
  if (!(n == reg && lastw == strip)) nreg = n - 2;
  if (nreg < 0) nreg = 0;
  for (int i = 0; i < nr; i++) {
    s16 yp = (s16)(1280 - ((it->cy0 + rows[i]) * 16 + 8));
    s32 ru = mul16(it->Nu[1], yp) + cu;
    s32 rv = mul16(it->Nv[1], yp) + cv;
    s32 rd = mul16(it->N[1], yp) + cd;
    in[0] = ru; in[1] = rv; in[2] = rd;
    row_points(in, SU[i], SV[i], reg);
    if (n > reg) {                                   /* the right edge */
      in[0] = ru + lu; in[1] = rv + lv; in[2] = rd + ld;
      row_points(in, SU[i] + reg, SV[i] + reg, 1);
    }
    row_steps(SU[i], SV[i], DU[i], DV[i], nreg, 8 - ssh);
    if (nreg < n - 1) {                              /* the narrower last strip */
      int j = n - 2;
      s32 du = (s32)(SU[i][j + 1] - SU[i][j]), dv = (s32)(SV[i][j + 1] - SV[i][j]);
      s32 lim = (s32)lastw * 125;
      DU[i][j] = lastw ? divs(du >= lim ? lim : du <= -lim ? -lim : du << 8, lastw) : 0;
      DV[i][j] = lastw ? divs(dv >= lim ? lim : dv <= -lim ? -lim : dv << 8, lastw) : 0;
    }
    if (n == 1) { DU[i][0] = DV[i][0] = 0; }
  }
  samples_total += (u16)(nr * n);
  *nrows = nr; *nb = n;
  return h;
}

/* outline rows (job-relative, 1-row margin) per strip, from one pass over the outline:
   each edge's y at every strip edge it spans (stepped by adds), plus the vertices */
static __attribute__((noinline)) void strip_rows_all(const Item *it, const s16 *bx, int nb) {
  int ns = nb > 1 ? nb - 1 : 1;
  s16 lo[MAXB + 1], hi[MAXB + 1];
  for (int k = 0; k <= ns; k++) { lo[k] = 32767; hi[k] = -32768; }
  s16 X0 = (s16)(it->cx0 * 16);
  int n = it->n;
  for (int i = 0; i < n; i++) {                      /* vertices: into the strip they fall in */
    s16 xr = (s16)(it->x[i] - X0);
    int k = xr < 0 ? 0 : (xr >> (4 + it->ssh));
    if (k >= ns) k = ns - 1;
    if (it->y[i] < lo[k]) lo[k] = it->y[i];
    if (it->y[i] > hi[k]) hi[k] = it->y[i];
  }
  for (int i = 0; i < n; i++) {                      /* edges at the strip edges they cross */
    int k2 = i + 1 < n ? i + 1 : 0;
    s16 ax = it->x[i], ay = it->y[i], bxx = it->x[k2], by = it->y[k2];
    if (ax > bxx) { s16 t = ax; ax = bxx; bxx = t; t = ay; ay = by; by = t; }
    s16 dx = (s16)(bxx - ax);
    if (dx <= 0) continue;
    int j0 = ((ax - X0) >> (4 + it->ssh)) + 1, j1 = (bxx - X0) >> (4 + it->ssh);
    if (j0 < 1) j0 = 1;
    if (j1 > ns - 1) j1 = ns - 1;
    if (j0 > j1) continue;
    s16 xs = (s16)(X0 + (j0 << (4 + it->ssh)));
    s16 y = (s16)(ay + divs(mul16((s16)(by - ay), (s16)(xs - ax)), dx));
    s32 dyl = mul16((s16)(by - ay), (s16)(16 << it->ssh));
    s16 dy = (dyl >= (s32)dx * 32767 || dyl <= -(s32)dx * 32767) ? (dyl > 0 ? 32767 : -32767) : divs(dyl, dx);
    for (int j = j0; j <= j1; j++) {                 /* boundary j: shared by strips j-1 and j */
      if (y < lo[j - 1]) lo[j - 1] = y;
      if (y > hi[j - 1]) hi[j - 1] = y;
      if (y < lo[j]) lo[j] = y;
      if (y > hi[j]) hi[j] = y;
      y += dy;
    }
  }
  int h = it->cy1 - it->cy0;
  for (int k = 0; k < ns; k++) {
    if (lo[k] > hi[k]) { SLO[k] = 1; SHI[k] = 0; continue; }
    int a = ((lo[k] - 8 + 15) >> 4) - 1 - it->cy0, b = ((hi[k] - 8) >> 4) + 1 - it->cy0;
    if (a < 0) a = 0;
    if (b > h) b = h;
    SLO[k] = (s16)a; SHI[k] = (s16)b;
#ifdef NOTRIM
    SLO[k] = 0; SHI[k] = (s16)h;
#endif
  }
}

/* strip j's trace table for job rows r0..r1: linear between sample rows; returns lines */
static __attribute__((noinline)) int strip_trace(const s16 *rows, int nr, int j, u16 *t, int r0, int r1) {
  int lines = 0;
  for (int i = 1; i < nr; i++) {
    int ra = rows[i - 1], rb = rows[i];
    if (rb <= r0) continue;
    if (ra > r1) break;
    int seg = rb - ra;
    s32 c[4], st[4];
    c[0] = (s32)SU[i - 1][j] << 16; c[1] = (s32)SV[i - 1][j] << 16;
    c[2] = (s32)DU[i - 1][j] << 16; c[3] = (s32)DV[i - 1][j] << 16;
    s16 d0 = (s16)(SU[i][j] - SU[i - 1][j]), d1 = (s16)(SV[i][j] - SV[i - 1][j]);
    s16 d2 = (s16)(DU[i][j] - DU[i - 1][j]), d3 = (s16)(DV[i][j] - DV[i - 1][j]);
    if ((seg & (seg - 1)) == 0) {
      int sh = 16;
      while ((1 << (16 - sh)) < seg) sh--;
      st[0] = (s32)d0 << sh; st[1] = (s32)d1 << sh; st[2] = (s32)d2 << sh; st[3] = (s32)d3 << sh;
    } else {
      s16 rs = divs(32768L, (s16)seg);
      st[0] = mul16(d0, rs) << 1; st[1] = mul16(d1, rs) << 1; st[2] = mul16(d2, rs) << 1; st[3] = mul16(d3, rs) << 1;
    }
    int k = ra;
    if (k < r0) {
      s16 m = (s16)(r0 - k);
      c[0] += mul32(st[0], m); c[1] += mul32(st[1], m); c[2] += mul32(st[2], m); c[3] += mul32(st[3], m);
      k = r0;
    }
    int e = rb < r1 + 1 ? rb : r1 + 1;
    if (e > k) { t = emit_lines(t, c, st, e - k); lines += e - k; }
    if (rb > r1) return lines;
  }
  int last = rows[nr - 1];
  if (last >= r0 && last <= r1) {
    t[0] = (u16)SU[nr - 1][j]; t[1] = (u16)SV[nr - 1][j]; t[2] = (u16)DU[nr - 1][j]; t[3] = (u16)DV[nr - 1][j];
    lines++;
  }
  return lines;
}

/* ------------------------------------------------------------------ textures (built at boot)
   Five procedural materials, each a 64x64-texel tile per grid unit (2x2 stamps of 32x32),
   in 4 shade bands. Tones: 0 dark, 1 main, 2 highlight from the material's 6-step ramp at
   offset s (so dark..highlight = ramp[s..s+2]); 3 glow, 4 light, 5 red are fixed colours
   that don't darken (lit panels and indicators). */
static const u8 mat_ramp[NMAT] = {1, 7, 1, 1, 1};     /* first palette entry of the ramp */

static u16 hash2(int x, int y) { u16 h = (u16)(x * 73 + y * 151); h ^= h >> 5; h *= 9; h ^= h >> 7; return h; }

static int tone(int m, int x, int y) {
  switch (m) {
    case M_PANEL: {                                   /* bevelled panels, rivets, a vent */
      int px = x & 31, py = y & 31;
      if (px == 0 || py == 0 || px == 31 || py == 31) return 0;
      if (px == 1 || py == 1) return 2;
      if (px == 30 || py == 30) return 0;
      if ((px == 5 || px == 26) && (py == 5 || py == 26)) return 2;
      if ((px == 6 || px == 27) && (py == 6 || py == 27)) return 0;
      if (((x >> 5) ^ (y >> 5)) & 1) {                /* vent slots on alternate panels */
        if (px >= 9 && px <= 22 && py >= 10 && py <= 21) {
          static const u8 slot[12] = {0, 0, 2, 0, 0, 2, 0, 0, 2, 0, 0, 2};
          return slot[py - 10];
        }
      }
      return 1;
    }
    case M_PLATE: {                                   /* riveted rust plates, weathered */
      int row = y >> 4, py = y & 15, px = (x + ((row & 1) << 4)) & 31;
      if (py == 0 || px == 0) return 0;
      if (py == 1 || px == 1) return 2;
      if ((px == 4 || px == 27) && (py == 4 || py == 11)) return 2;
      if ((px == 5 || px == 28) && (py == 5 || py == 12)) return 0;
      u16 h = hash2(x, y);
      if ((h & 31) == 0) return 0;
      if ((h & 63) == 1) return 2;
      return 1;
    }
    case M_PIPES: {                                   /* vertical pipes with brackets, red valves */
      int px = x & 31, py = y & 31;
      if (px >= 6 && px <= 19) {
        if (py >= 13 && py <= 18) {                   /* bracket */
          if ((x & 63) < 32 && py >= 14 && py <= 17 && px >= 11 && px <= 14) return 5;
          return py == 13 ? 2 : py == 18 ? 0 : 1;
        }
        int t = px - 6;                               /* 0..13 across the pipe */
        return t < 2 ? 0 : t < 5 ? 1 : t < 8 ? 2 : t < 12 ? 1 : 0;
      }
      if ((py & 7) == 0) return 0;
      if ((py & 7) == 1) return 2;
      return px == 20 || px == 5 ? 0 : 1;
    }
    case M_GRATE: {                                   /* floor grating in a frame */
      int fx = x & 63, fy = y & 63;
      if (fx < 2 || fy < 2) return 0;
      if (fx < 4 || fy < 4) return 2;
      if (fx > 61 || fy > 61) return 1;
      int gx = x & 15, gy = y & 15;                   /* 16-texel cells: 4-texel bars */
      if (gx < 3) return gx == 0 ? 1 : 2;
      if (gy < 3) return gy == 2 ? 0 : 1;
      return (gx == 3 || gy == 3) ? 0 : (hash2(x >> 2, y >> 2) & 7) == 0 ? 1 : 0;
    }
    default: {                                        /* ceiling panel with a light strip */
      int fx = x & 63, fy = y & 63;
      if (fx >= 10 && fx <= 53 && fy >= 25 && fy <= 38) {
        if (fx == 10 || fx == 53 || fy == 25 || fy == 38) return 0;
        if (fx == 11 || fx == 52 || fy == 26 || fy == 37) return 3;
        return 4;
      }
      if (fx == 0 || fy == 0 || fx == 63 || fy == 63) return 0;
      if (fx == 1 || fy == 1) return 2;
      if ((fx == 5 || fx == 58) && (fy == 5 || fy == 58)) return 2;
      return 1;
    }
  }
}

static u8 tone_colour(int m, int s, int t) {
  if (t >= 3) return (u8)(10 + t);                    /* 13 glow, 14 light, 15 red */
  return (u8)(mat_ramp[m] + s + t);
}

static void build_textures(void) {
  u8 *wr = (u8 *)WR;
  for (int i = 0; i < 512; i++) wr[O_STAMPS + i] = 0;          /* 32x32 stamp 0 */
  for (int m = 0; m < NMAT; m++)
    for (int s = 0; s < 4; s++)
      for (int sy = 0; sy < 2; sy++)
        for (int sx = 0; sx < 2; sx++) {
          int id = 1 + (m * 4 + s) * 4 + sy * 2 + sx;          /* 32x32 stamp id: data at id*512 */
          u8 *st = wr + O_STAMPS + id * 512;
          for (int py = 0; py < 32; py++)
            for (int px = 0; px < 32; px += 2) {
              u8 c0 = tone_colour(m, s, tone(m, sx * 32 + px, sy * 32 + py));
              u8 c1 = tone_colour(m, s, tone(m, sx * 32 + px + 1, sy * 32 + py));
              int cell = (py >> 3) + ((px >> 3) << 2);         /* 4x4 cells, column-major */
              st[cell * 32 + (py & 7) * 4 + ((px & 7) >> 1)] = (u8)(c0 << 4 | c1);
            }
        }
  /* stamp maps (8x8 entries of 32x32 stamps): the tile repeated over w x h units, 0 around */
  for (int m = 0; m < NMAT; m++)
    for (int s = 0; s < 4; s++)
      for (int w = 1; w <= 4; w++)
        for (int h = 1; h <= 4; h++) {
          u16 *mp = (u16 *)(wr + O_MAPS + ((((m * 4 + s) * 4 + (w - 1)) * 4 + (h - 1)) << 7));
          for (int my = 0; my < 8; my++)
            for (int mx = 0; mx < 8; mx++)
              mp[my * 8 + mx] = (mx < 2 * w && my < 2 * h) ? (u16)((1 + (m * 4 + s) * 4 + (my & 1) * 2 + (mx & 1)) << 2) : 0;
        }
}

#ifdef BENCH
/* harness entry (bench.sh): fly the autopilot for vbl vblanks, then one front end and all
   trace tables, into a buffer. Profiled on the Moira core by function. */
static u16 tbuf[24000];
int bench(int vbl) {
  P[0] = lvl_path[0]; P[1] = lvl_path[1]; P[2] = lvl_path[2];
  R[0] = 16384; R[1] = R[2] = 0; U[1] = 16384; U[0] = U[2] = 0; F[2] = 16384; F[0] = F[1] = 0;
  vel[0] = vel[1] = vel[2] = 0; spin[0] = spin[1] = spin[2] = 0; wp = 1; autopilot = 1;
  last_box = box_at(P) < 0 ? 0 : box_at(P);
  for (int i = 0; i < vbl; i += 8) { move(0, 8); orthonormalise(); }
  orthonormalise();
  bench_fe();
  samples_total = 0; lines_total = 0;
  bench_tr();
  return ((s32)samples_total << 16) | nitems;
}
void bench_fe(void) { front_end(); }
void bench_tr(void) {
  u16 *t = tbuf;
  s16 rows[MAXR], bx[MAXB];
  int nr, nb;
  for (int i = 0; i < nitems; i++) {
    const Item *it = &items[i];
    int h = item_samples(it, rows, &nr, bx, &nb);
    strip_rows_all(it, bx, nb);
    for (int j = 0; j < nb - 1 || j == 0; j++) {
      int r0 = SLO[j], r1 = SHI[j];
      if (r0 > r1) continue;
      if ((t - tbuf) + h * 4 > 24000) t = tbuf;
      lines_total += (u16)strip_trace(rows, nr, j, t, r0, r1);
      jobs_total++;
    }
  }
}
#else
/* ------------------------------------------------------------------ main */
static u16 ms(u32 t) { return (u16)(mulu16((u16)(t > 65535 ? 65535 : t), 2013) >> 16); }

static void wait_wordram(void) { while (!(R8(MEMMODE_LO) & 2)) ; }          /* DMNA: ours */
static void give_wordram(void) { do { R8(MEMMODE_LO) = 0x09; } while (!(R8(MEMMODE_LO) & 1)); }  /* RET, PM stays underwrite */

int main(void) {
  wait_wordram();
  build_textures();
  R8(MEMMODE_LO) = 0x08;                            /* 2M, RET 0, priority mode underwrite */
  GA_VCELL = 19;                                    /* image columns are 20 cells tall */
  GA_STAMPSIZE = 2;                                 /* 32x32 stamps, 256x256 map, no repeat */

  const s16 *w0 = lvl_path;
  P[0] = w0[0]; P[1] = w0[1]; P[2] = w0[2];
  R[0] = 16384; U[1] = 16384; F[2] = 16384;

  last_box = box_at(P) < 0 ? 0 : box_at(P);
#ifdef FREEZE
  /* fixed view for comparisons: fly the autopilot FREEZE vblanks at boot, then stay */
  for (int i = 0; i < FREEZE; i += 8) { move(0, 8); orthonormalise(); }
  orthonormalise();
  autopilot = 0;
#endif
  u16 image = 0, last_vb = COMCMD(2), last_start = COMCMD(3), prev_vb = last_vb;
  u32 t_loop = ticks();
  for (;;) {
    /* ---- prep (Word RAM may be with the main CPU) */
    u32 t0 = ticks();
    u16 vb = COMCMD(2), pad = COMCMD(1), st = COMCMD(3);
    if (st != last_start) { autopilot ^= 1; last_start = st; vel[0] = vel[1] = vel[2] = 0; }
    u16 k = vb - last_vb;
    last_vb = vb;
    if (k > 24) k = 24;
#ifdef FREEZE
    k = 0;
#endif
    move(pad, k);
    orthonormalise();
    u32 tm = ticks();
    front_end();
    u32 tf = ticks();

    /* ---- render */
    wait_wordram();
    u32 tw = ticks();
    clear_image((void *)(WR + O_IMG));
    u32 tc = ticks();
    u32 t_trace = 0, t_wait = 0;
    u32 toff = O_TRACE;
    lines_total = 0; samples_total = 0;
    jobs_total = 0;
    for (int i = 0; i < nitems; i++) {
      const Item *it = &items[i];
      s16 rows[MAXR], bx[MAXB];
      int nr, nb;
      u32 a = ticks();
      int h = item_samples(it, rows, &nr, bx, &nb);
      strip_rows_all(it, bx, nb);
      t_trace += ticks() - a;
      for (int j = 0; j < nb - 1 || j == 0; j++) {
        s16 xs = (s16)(it->cx0 + bx[j]);
        s16 wd = nb > 1 ? (j == nb - 2 ? (s16)(bx[j + 1] - bx[j] + 1) : (s16)(bx[j + 1] - bx[j])) : 1;
        int r0 = SLO[j], r1 = SHI[j];
        if (r0 > r1) continue;
        a = ticks();
        if (toff + (u32)h * 8 > TRACE_END) toff = O_TRACE;   /* reuse: jobs before have finished */
        int hs = strip_trace(rows, nr, j, (u16 *)(WR + toff), r0, r1);
        u32 b = ticks();
        if (hs <= 0) { t_trace += b - a; continue; }
        while (GA_STAMPSIZE & 0x8000) ;               /* previous job still running */
        u32 c = ticks();
        t_trace += b - a; t_wait += c - b;
        lines_total += (u16)hs;
        jobs_total++;
        s16 ys = (s16)(it->cy0 + r0);
        GA_MAPBASE = it->map;
        GA_IMGSTART = (u16)((O_IMG + (xs >> 3) * 640 + (ys >> 3) * 32) >> 2);
        GA_IMGOFF = (u16)(((ys & 7) << 3) | (xs & 7));
        GA_HDOT = (u16)wd;
        GA_VDOT = (u16)hs;
        GA_TRACE = (u16)(toff >> 2);                  /* starts the job */
        toff += (u32)hs * 8;
      }
    }
    u32 c0 = ticks();
    while (GA_STAMPSIZE & 0x8000) ;
    u32 t2 = ticks();
    t_wait += t2 - c0;

    s16 *cm = (s16 *)(WR + O_CAM);
    cm[0] = 0x4341;
    cm[1] = P[0]; cm[2] = P[1]; cm[3] = P[2]; cm[4] = (s16)frame;
    for (int i = 0; i < 3; i++) { cm[5 + i] = R[i]; cm[8 + i] = U[i]; cm[11 + i] = F[i]; }
    cm[14] = nitems; cm[15] = (s16)lines_total; cm[16] = (s16)samples_total;
    cm[17] = (s16)ms(tw - tf);                      /* waited for the main CPU's copy */
    cm[18] = (s16)ms(tc - tw);                      /* clear */
    image++;
    cm[19] = (s16)image;
    cm[23] = (s16)jobs_total; cm[20] = (s16)n_boxes; cm[21] = (s16)n_faces; cm[22] = (s16)n_walls_culled;
    give_wordram();

    COMSTAT(1) = ms(t2 - t_loop);                   /* whole loop: this image's period */
    t_loop = t2;
    COMSTAT(2) = ms(tf - tm);                       /* front end */
    COMSTAT(3) = autopilot;
    COMSTAT(4) = ms(tm - t0);                       /* movement */
    COMSTAT(5) = ms(t_wait);                        /* waiting for the ASIC */
    COMSTAT(6) = vb - prev_vb;
    COMSTAT(7) = ms(t_trace);                       /* building trace tables */
    prev_vb = vb;
    COMSTAT(0) = image;
  }
}
#endif
