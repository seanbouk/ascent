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
#define O_STAMPS  0x00000        /* stamp n at n*128, n = 1..192 */
#define O_MAPS    0x08000        /* 192 stamp maps of 16x16 entries (512 bytes) */
#define O_IMG     0x20000        /* image: 32 columns x 20 cells, column-major, 20480 bytes */
#define O_CAM     0x25000        /* camera of the image, for the check tools (main copies it) */
#define O_TRACE   0x26000        /* trace tables, 8 bytes a line */
#define TRACE_END 0x40000

#ifndef SAMPLE_N
#define SAMPLE_N  0              /* exact texture coordinates every N lines (power of 2); 0 = per wall */
#endif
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

static s16 last_box;
static int in_box(const s16 *p, const s16 *b) {
  return p[0] >= (b[0] << 8) && p[0] < (b[3] << 8) && p[1] >= (b[1] << 8) && p[1] < (b[4] << 8) &&
         p[2] >= (b[2] << 8) && p[2] < (b[5] << 8);
}
static __attribute__((noinline)) s16 box_at(const s16 *p) {
  if (in_box(p, lvl_boxes + 8 * last_box)) return last_box;
  const s16 *b = lvl_boxes;
  for (s16 k = 0; k < NBOX; k++, b += 8)
    if (p[0] >= (b[0] << 8) && p[0] < (b[3] << 8) && p[1] >= (b[1] << 8) && p[1] < (b[4] << 8) &&
        p[2] >= (b[2] << 8) && p[2] < (b[5] << 8)) { last_box = k; return k; }
  return -1;
}

#define MARGIN 77
static __attribute__((noinline)) int clear_at(const s16 *p) {
  s16 q[3];
  const s16 *cb = lvl_boxes + 8 * last_box;
  for (int k = 0; k < 8; k++) {
    q[0] = p[0] + ((k & 1) ? MARGIN : -MARGIN);
    q[1] = p[1] + ((k & 2) ? MARGIN : -MARGIN);
    q[2] = p[2] + ((k & 4) ? MARGIN : -MARGIN);
    if (in_box(q, cb)) continue;                     /* usual case: inside the current box */
    const s16 *b = lvl_boxes;
    int ok = 0;
    for (s16 j = 0; j < NBOX; j++, b += 8) if (in_box(q, b)) { ok = 1; break; }
    if (!ok) return 0;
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

static __attribute__((noinline)) void step(u16 pad) {
  s16 tn[3] = {0, 0, 0};
  s16 mv[3] = {0, 0, 0};
  if (autopilot) {
    const s16 *w = lvl_path + wp + wp + wp;
    s16 d[3] = {(s16)(w[0] - P[0]), (s16)(w[1] - P[1]), (s16)(w[2] - P[2])};
    u16 len = isqrt32((u32)(mul16(d[0], d[0]) + mul16(d[1], d[1]) + mul16(d[2], d[2])));
    if (len < 256) {
      if (++wp >= NPATH) wp = 0;
      return;
    }
    s16 dn[3];
    for (int i = 0; i < 3; i++) dn[i] = divs((s32)d[i] << 14, (s16)len);
    s16 x = dot14(dn, R), y = dot14(dn, U), z = dot14(dn, F);
    s16 tx = clamp((s16)((mul16(x, 26214) >> 14)), -16384, 16384);
    s16 ty = clamp((s16)((mul16(y, 26214) >> 14)), -16384, 16384);
    if (z < 0) tx = x < 0 ? -16384 : 16384;
    tn[0] = tx; tn[1] = ty;
    s16 sp = z > 13107 ? SPEED * 16 : SPEED * 16 * 35 / 100;
    for (int i = 0; i < 3; i++) mv[i] = (s16)(mul16(dn[i], sp) >> 14);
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
  for (int i = 0; i < 3; i++) {
    s16 want = (s16)(mul16(tn[i], TURN) >> 10);
    spin[i] += (want - spin[i]) >> 3;
    vel[i] += (mv[i] - vel[i]) >> 3;
  }
  rot(F, R, spin[0] >> 4);
  rot(F, U, spin[1] >> 4);
  rot(U, R, spin[2] >> 4);
  for (int a = 0; a < 3; a++) {
    s16 q[3] = {P[0], P[1], P[2]};
    q[a] += vel[a] >> 4;
    if (clear_at(q)) P[a] = q[a];
    else vel[a] = 0;
  }
  box_at(P);                                         /* keeps last_box = the camera's box */
}

/* ------------------------------------------------------------------ front end */
#define NEAR   32      /* 0.125 grid units, 8.8 */
#define GUARD  6       /* guard band: |x|, |y| <= 6 z, so screen coordinates fit 16 bits */
#define FOC16  2432    /* 152 pixels, in 1/16 pixel */
#define MAXV   12
#define MAXITEM 96

typedef struct { s16 x, y, z; } v3;

typedef struct {
  s16 n, nsh;                    /* points; log2 of lines between exact samples */
  s16 x[MAXV], y[MAXV];          /* outline, 1/16 pixel */
  s16 miny, maxy;                /* outline y range */
  s16 cx0, cy0, cx1, cy1;        /* job rectangle, pixels, inclusive */
  s16 Nu[3], Nv[3], N[3];        /* u = 512 (Nu.d)/(N.d) texels*8 ... see make_item */
  u16 map;                       /* stamp map register value */
} Item;

static Item items[MAXITEM];
static s16 nitems;
static u16 frame;
static u16 vstamp[NVERT];
static s16 vcx[NVERT], vcy[NVERT], vcz[NVERT];
static u8 voc[NVERT];
static s16 vsx[NVERT], vsy[NVERT];   /* screen position, once proj_vert has run */
static u8 vproj[NVERT], vfr[NVERT];             /* outcode: bit k set = outside clip plane k */
static s16 win[NBOX][4];         /* per box window rectangle x0 y0 x1 y1 (pixels, inclusive) */
static u8 bstate[NBOX];          /* 0 unseen, 1 queued, 2 done */
static s16 queue[NBOX];
static u16 n_faces, n_walls_culled, n_boxes;

/* per-frame tables: camera-space contribution of grid coordinate c on world axis a:
   TX[a][c] = (c*256 - P[a]) * R[a] >> 14 etc., built by adds (grid coordinates 0..GRIDN-1) */
#define GRIDN 25
static s16 TX[3][GRIDN], TY[3][GRIDN], TZ[3][GRIDN];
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

static __attribute__((noinline)) void cam_vert(int i) {
  if (vstamp[i] == frame) return;
  vstamp[i] = frame;
  const s16 *v = lvl_verts + 3 * i;
  s16 c[3];
  grid_cam(v[0], v[1], v[2], c);
  s16 x = c[0], y = c[1], z = c[2];
  vcx[i] = x; vcy[i] = y; vcz[i] = z;
  s32 gz = (s32)z * GUARD;
  u8 oc = 0;
  if (z < NEAR) oc |= 1;
  if (gz - x < 0) oc |= 2;
  if (gz + x < 0) oc |= 4;
  if (gz - y < 0) oc |= 8;
  if (gz + y < 0) oc |= 16;
  /* tight view frustum (rejection only): x*152 > 129 z etc. */
  s32 zx = mul16(z, 129), zy = mul16(z, 81), xx = mul16(x, 152), yy = mul16(y, 152);
  if (xx > zx) oc |= 32;
  if (-xx > zx) oc |= 64;
  if (yy > zy) oc |= 128;
  voc[i] = oc;
  vfr[i] = (u8)((-yy > zy) ? 1 : 0);
  vproj[i] = 0;
}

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
  if ((all & 1) || (!(need & 1) && ((all & 0xE0) || allb))) return 0;   /* outside the view */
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

  /* shade from the depth of the wall's centre, darker on ceilings and x walls */
  s32 zs = 0;
  for (int i = 0; i < 4; i++) zs += vcz[q[5 + i]];
  s16 zc = (s16)(zs >> 2);
  s16 s = zc < 512 ? 3 : zc < 1024 ? 2 : zc < 1792 ? 1 : 0;
  if (q[0] == 0 || (q[0] == 1 && q[2] < 0)) s--;
  if (s < 0) s = 0;
  s16 t = (s16)(q[4] - 1), ww = q[16], hh = q[17];
  it->map = (u16)((O_MAPS + ((((t * 4 + s) * 4 + (ww - 1)) * 4 + (hh - 1)) << 9)) >> 2);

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
  int qh = 0, qt = 0;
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
      if (bstate[to] == 2) continue;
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
        bstate[to] = 1; queue[qt++] = to;
      } else {                                           /* queued: grow its window */
        if (r[0] < win[to][0]) win[to][0] = r[0];
        if (r[1] < win[to][1]) win[to][1] = r[1];
        if (r[2] > win[to][2]) win[to][2] = r[2];
        if (r[3] > win[to][3]) win[to][3] = r[3];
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
#ifndef STRIP_SH
#define STRIP_SH 6                 /* 64-pixel strips */
#endif
#define STRIP (1 << STRIP_SH)
#define MAXB  (256 / STRIP + 2)    /* strip boundaries */
#define MAXR  44                   /* sample rows: 160 / 4 + 2 */

/* u = nu * 32768 / den and v likewise (1/8 texel), sharing den's normalisation */
static __attribute__((noinline)) void ratio2(s32 nu, s32 nv, s32 den, s16 *u, s16 *v) {
  if (den < 0) { den = -den; nu = -nu; nv = -nv; }
  if (den == 0) { *u = *v = 32000; return; }
  s32 dn = den;
  int k = 0;
  if (dn >= (1L << 23)) { dn >>= 8; k = 8; }
  if (dn >= (1L << 19)) { dn >>= 4; k += 4; }
  while (dn > 32767) { dn >>= 1; k++; }
  s32 a = nu < 0 ? -nu : nu, b = nv < 0 ? -nv : nv;
  *u = a >= den ? (nu < 0 ? -32000 : 32000) : divs(nu << (15 - k), (s16)dn);
  *v = b >= den ? (nv < 0 ? -32000 : 32000) : divs(nv << (15 - k), (s16)dn);
}

static s16 SU[MAXR][MAXB], SV[MAXR][MAXB];
static u16 lines_total, samples_total, jobs_total;

/* exact samples for an item: rows r_k (job rows), boundaries x_j (pixel centres) */
static __attribute__((noinline)) int item_samples(const Item *it, s16 *rows, int *nrows, s16 *bx, int *nb) {
  int h = it->cy1 - it->cy0 + 1, w = it->cx1 - it->cx0 + 1;
  int sn = SAMPLE_N ? SAMPLE_N : 1 << it->nsh;
  int nr = 0;
  for (int r = 0; r < h - 1; r += sn) rows[nr++] = (s16)r;
  rows[nr++] = (s16)(h - 1);
  int n = 0;
  for (int x = 0; x < w; x += STRIP) bx[n++] = (s16)x;
  bx[n++] = (s16)(w - 1);
  if (n >= 2 && bx[n - 1] == bx[n - 2]) n--;          /* last strip 1 pixel: shares the edge */
  for (int i = 0; i < nr; i++) {
    s16 yp = (s16)(1280 - ((it->cy0 + rows[i]) * 16 + 8));
    s32 ru = mul16(it->Nu[1], yp) + mul16(it->Nu[2], FOC16);
    s32 rv = mul16(it->Nv[1], yp) + mul16(it->Nv[2], FOC16);
    s32 rd = mul16(it->N[1], yp) + mul16(it->N[2], FOC16);
    for (int j = 0; j < n; j++) {
      s16 xp = (s16)((it->cx0 + bx[j]) * 16 + 8 - 2048);
      ratio2(ru + mul16(it->Nu[0], xp), rv + mul16(it->Nv[0], xp), rd + mul16(it->N[0], xp), &SU[i][j], &SV[i][j]);
    }
  }
  samples_total += (u16)(nr * n);
  *nrows = nr; *nb = n;
  return h;
}

/* trace values for strip j at sample row i: start u,v (1/8 texel) and steps (texels*2048) */
typedef struct { s32 u0, v0, du, dv; } tv;   /* 16.16: trace words in the high halves */

static s32 mul32(s32 a, s16 n) {             /* a * n, n >= 0 small: no libgcc */
  s16 hi = (s16)(a >> 16);
  u16 lo = (u16)a;
  return (mul16(hi, n) << 16) + (s32)mulu16(lo, (u16)n);
}

static s32 step11(s16 a, s16 b, s16 wpx) {   /* (b - a) / wpx in 1/8 texels -> texels*2048, 16.16 */
  s32 d = (s32)(b - a);
  if (wpx <= 0) return 0;
  s32 r;
  if (wpx == STRIP) r = d << (8 - STRIP_SH);   /* *256 / STRIP */
  else {
    s32 lim = (s32)wpx * 127;
    if (d >= lim) d = lim; else if (d <= -lim) d = -lim;
    r = divs(d << 8, wpx);
  }
  if (r > 32000) r = 32000; else if (r < -32000) r = -32000;
  return r << 16;
}

/* build strip j's trace table at t for job rows r0..r1 (within the item's rows), from the
   item's samples; returns lines written */
static __attribute__((noinline)) int strip_trace(const s16 *rows, int nr, int j, s16 wpx, u16 *t, int r0, int r1) {
  tv a, b;
  a.u0 = (s32)SU[0][j] << 16; a.v0 = (s32)SV[0][j] << 16;
  a.du = step11(SU[0][j], SU[0][j + 1], wpx); a.dv = step11(SV[0][j], SV[0][j + 1], wpx);
  int lines = 0;
  for (int i = 1; i < nr; i++) {
    int ra = rows[i - 1], rb = rows[i];
    if (rb <= r0) {                                  /* segment wholly above the window */
      a.u0 = (s32)SU[i][j] << 16; a.v0 = (s32)SV[i][j] << 16;
      a.du = step11(SU[i][j], SU[i][j + 1], wpx); a.dv = step11(SV[i][j], SV[i][j + 1], wpx);
      continue;
    }
    if (ra > r1) break;
    b.u0 = (s32)SU[i][j] << 16; b.v0 = (s32)SV[i][j] << 16;
    b.du = step11(SU[i][j], SU[i][j + 1], wpx); b.dv = step11(SV[i][j], SV[i][j + 1], wpx);
    int seg = rb - ra;
    s32 st[4];
    if ((seg & (seg - 1)) == 0) {
      int sh = 0; while ((1 << sh) < seg) sh++;
      st[0] = (b.u0 - a.u0) >> sh; st[1] = (b.v0 - a.v0) >> sh;
      st[2] = (b.du - a.du) >> sh; st[3] = (b.dv - a.dv) >> sh;
    } else {
      s16 rs = divs(32768L, (s16)seg);
      st[0] = mul16((s16)((b.u0 - a.u0) >> 16), rs) << 1;
      st[1] = mul16((s16)((b.v0 - a.v0) >> 16), rs) << 1;
      st[2] = mul16((s16)((b.du - a.du) >> 16), rs) << 1;
      st[3] = mul16((s16)((b.dv - a.dv) >> 16), rs) << 1;
    }
    tv c = a;
    int k = ra;
    if (k < r0) {
      s16 m = (s16)(r0 - k);
      c.u0 += mul32(st[0], m); c.v0 += mul32(st[1], m); c.du += mul32(st[2], m); c.dv += mul32(st[3], m);
      k = r0;
    }
    int e = rb < r1 + 1 ? rb : r1 + 1;               /* rows k..e-1 from this segment */
    if (e > k) { t = emit_lines(t, &c.u0, st, e - k); lines += e - k; }
    a = b;
    if (rb > r1) return lines;
  }
  if (rows[nr - 1] >= r0 && rows[nr - 1] <= r1) {   /* the last sample row itself */
    t[0] = (u16)(a.u0 >> 16); t[1] = (u16)(a.v0 >> 16); t[2] = (u16)(a.du >> 16); t[3] = (u16)(a.dv >> 16);
    lines++;
  }
  return lines;
}

/* job rows (relative to the item's top) the outline covers within pixel columns xa..xb */
static __attribute__((noinline)) int strip_rows(const Item *it, s16 xa, s16 xb, int *r0, int *r1) {
  s16 x0 = (s16)(xa * 16), x1 = (s16)(xb * 16 + 15);
  s16 lo = 32767, hi = -32768;
  int n = it->n;
  for (int i = 0; i < n; i++) {
    int k = i + 1 < n ? i + 1 : 0;
    s16 ax = it->x[i], ay = it->y[i], bx = it->x[k], by = it->y[k];
    if (ax > bx) { s16 tx = ax; ax = bx; bx = tx; tx = ay; ay = by; by = tx; }
    if (bx < x0 || ax > x1) continue;
    s16 ya = ay, yb = by;
    if (ax < x0 && bx != ax) ya = (s16)(ay + divs(mul16((s16)(by - ay), (s16)(x0 - ax)), (s16)(bx - ax)));
    if (bx > x1 && bx != ax) yb = (s16)(ay + divs(mul16((s16)(by - ay), (s16)(x1 - ax)), (s16)(bx - ax)));
    if (ya < lo) lo = ya;
    if (ya > hi) hi = ya;
    if (yb < lo) lo = yb;
    if (yb > hi) hi = yb;
  }
  if (lo > hi) return 0;
  int a = ((lo - 8 + 15) >> 4) - 1 - it->cy0, b = ((hi - 8) >> 4) + 1 - it->cy0;   /* 1-row margin */
  int h = it->cy1 - it->cy0;
  if (a < 0) a = 0;
  if (b > h) b = h;
  if (a > b) return 0;
  *r0 = a; *r1 = b;
  return 1;
}

/* ------------------------------------------------------------------ textures (built at boot) */
/* 3 textures (wall colours 1..3) x 4 shades; each is a 64x64-texel unit tile = 4x4 stamps */
static int texel(int t, int x, int y) {    /* 1 = detail (darker), 0 = main */
  switch (t) {
    case 0: {                              /* panels with rivets */
      int px = x & 31, py = y & 31;
      if (px == 0 || py == 0 || px == 31 || py == 31) return 1;
      if ((px == 4 || px == 27) && (py == 4 || py == 27)) return 1;
      if (py >= 12 && py <= 19 && px >= 8 && px <= 23 && ((px + py) & 3) == 0) return 1;
      return 0;
    }
    case 1: {                              /* bricks */
      int row = y >> 4, py = y & 15;
      if (py < 2) return 1;
      int px = (x + ((row & 1) << 4)) & 31;
      return px < 2;
    }
    default: {                             /* grating */
      if ((x & 63) < 2 || (y & 63) < 2) return 1;
      return ((x + y) & 15) < 3;
    }
  }
}

static void build_textures(void) {
  u8 *wr = (u8 *)WR;
  for (int i = 0; i < 128; i++) wr[O_STAMPS + i] = 0;          /* stamp 0 */
  for (int t = 0; t < 3; t++)
    for (int s = 0; s < 4; s++) {
      u8 main = (u8)(1 + t * 5 + s + 1), det = (u8)(1 + t * 5 + s);
      for (int sy = 0; sy < 4; sy++)
        for (int sx = 0; sx < 4; sx++) {
          int id = 1 + (t * 4 + s) * 16 + sy * 4 + sx;
          u8 *st = wr + O_STAMPS + id * 128;
          for (int py = 0; py < 16; py++)
            for (int px = 0; px < 16; px += 2) {
              u8 c0 = texel(t, sx * 16 + px, sy * 16 + py) ? det : main;
              u8 c1 = texel(t, sx * 16 + px + 1, sy * 16 + py) ? det : main;
              int cell = (py >> 3) + ((px >> 3) << 1);
              st[cell * 32 + (py & 7) * 4 + ((px & 7) >> 1)] = (u8)(c0 << 4 | c1);
            }
        }
    }
  /* stamp maps: (texture, shade, w, h) -> the tile repeated over w x h units, stamp 0 around */
  for (int t = 0; t < 3; t++)
    for (int s = 0; s < 4; s++)
      for (int w = 1; w <= 4; w++)
        for (int h = 1; h <= 4; h++) {
          u16 *m = (u16 *)(wr + O_MAPS + ((((t * 4 + s) * 4 + (w - 1)) * 4 + (h - 1)) << 9));
          for (int my = 0; my < 16; my++)
            for (int mx = 0; mx < 16; mx++)
              m[my * 16 + mx] = (mx < 4 * w && my < 4 * h) ? (u16)(1 + (t * 4 + s) * 16 + (my & 3) * 4 + (mx & 3)) : 0;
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
  for (int i = 0; i < vbl; i++) { step(0); if ((i & 15) == 15) orthonormalise(); }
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
    for (int j = 0; j < nb - 1 || j == 0; j++) {
      s16 wpx = nb > 1 ? (s16)(bx[j + 1] - bx[j]) : 0;
      s16 xs = (s16)(it->cx0 + bx[j]);
      s16 wd = nb > 1 ? (j == nb - 2 ? (s16)(bx[j + 1] - bx[j] + 1) : wpx) : 1;
      int r0, r1;
      if (!strip_rows(it, xs, (s16)(xs + wd - 1), &r0, &r1)) continue;
      if ((t - tbuf) + h * 4 > 24000) t = tbuf;
      lines_total += (u16)strip_trace(rows, nr, j, wpx, t, r0, r1);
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
  GA_STAMPSIZE = 0;                                 /* 16x16 stamps, 256x256 map, no repeat */

  const s16 *w0 = lvl_path;
  P[0] = w0[0]; P[1] = w0[1]; P[2] = w0[2];
  R[0] = 16384; U[1] = 16384; F[2] = 16384;

#ifdef FREEZE
  /* fixed view for comparisons: fly the autopilot FREEZE vblanks at boot, then stay */
  for (int i = 0; i < FREEZE; i++) { step(0); if ((i & 15) == 15) orthonormalise(); }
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
    while (k--) step(pad);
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
      t_trace += ticks() - a;
      for (int j = 0; j < nb - 1 || j == 0; j++) {
        s16 wpx = nb > 1 ? (s16)(bx[j + 1] - bx[j]) : 0;
        s16 xs = (s16)(it->cx0 + bx[j]);
        s16 wd = nb > 1 ? (j == nb - 2 ? (s16)(bx[j + 1] - bx[j] + 1) : wpx) : 1;
        int r0, r1;
        a = ticks();
        if (!strip_rows(it, xs, (s16)(xs + wd - 1), &r0, &r1)) { t_trace += ticks() - a; continue; }
        if (toff + (u32)h * 8 > TRACE_END) toff = O_TRACE;   /* reuse: jobs before have finished */
        int hs = strip_trace(rows, nr, j, wpx, (u16 *)(WR + toff), r0, r1);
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
