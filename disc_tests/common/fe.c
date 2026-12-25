/*
  Flight spikes: front end for the bitmap disc, in C. Same integer algorithm as
  harness/tools/portal.py FrontEnd (portal traversal from the camera's box, vertices
  transformed by table adds and projected with one reciprocal, polygons clipped in camera
  space against near and the 4z guard band, then to the portal window in screen space),
  without the general harness code's per-point overhead. Output goes straight into the
  filler's polygon list (12.4 fixed point in the 256x160 view).

  WCLIP selects how polygons are clipped to the portal window they are seen through:
    0 exact (convex window, Sutherland-Hodgman): polygons tile the screen, no overlap
    1 bounding rectangle of the window only: polygons may overlap, painter's order needed
    2 none (only the screen): polygons overlap, painter's order needed
  With 1 and 2 the list is written back to front (reverse of the traversal), which is only
  correct if sibling portals' subtrees never overlap on screen; check_flight.py tells.
*/
#include "gen.h"
#include "fe.h"

#ifndef WCLIP
#define WCLIP 0
#endif

#define MAXDEPTH 12
#define ZNEAR    209715L          /* 0.05 in s9.22 */
#define MAXV     24
#ifndef GUARD
#define GUARD    2                /* guard band |x|,|y| <= z << GUARD (4z, as the model) */
#endif

typedef struct { s16 x, y; } pt;
typedef struct { s16 n; pt v[MAXV]; } poly2;
typedef struct { s32 x, y, z; } p3;
typedef struct { u16 stamp, out; s16 X, Y; s32 x, y, z; } vrec;

extern const u8 lvl_boxes[], lvl_quads[], lvl_verts[], lvl_thr[];

s32 fe_TR[3][3][25];              /* fe_TR[vec][axis][c] = vec[axis] * (c*256 - P[axis]); vtxa.s */
static vrec VC[NVERT];
u16 fe_stamp;                     /* vtxa.s */
static s16 CP[3];
static const u8 shade5[8] = {0, 1, 1, 2, 2, 3, 3, 4};
static u8 *outp;
static u16 outn;
fe_stats fe_st;

#if WCLIP
/* painter's order: polygons are collected here, then written back to front */
#define MAXP 160
static struct { u8 col; u8 n; pt v[MAXV]; } plist[MAXP];
static u16 np;
#endif

void vtx_compute(vrec *r, unsigned i);           /* vtxa.s */
void project3(const p3 *p, pt *o);               /* vtxa.s */
static inline vrec *vtx(u16 i) {
  vrec *r = &VC[i];
  if (r->stamp != fe_stamp) vtx_compute(r, i);
  return r;
}

/* t = |dp| / |dp - dq| as 15 bits (both shifted down until the denominator fits) */
static u16 frac15(s32 dp, s32 dq) {
  u32 num = (u32)(dp < 0 ? -dp : dp), den = (u32)(dp - dq < 0 ? dq - dp : dp - dq);
  while (den >= 32768) { num >>= 1; den >>= 1; }
  if (!den) den = 1;
  u32 q = num << 15;
  __asm__("divu.w %1,%0" : "+d"(q) : "d"((u16)den));
  u16 t = (u16)q;                          /* low word = quotient (high word = remainder); num <= den */
  return t > 32767 ? 32767 : t;
}

/* (v * t) >> 15, v signed 32 bits, t 0..32767, floored */
static s32 mul15(s32 v, u16 t) {
  int neg = v < 0;
  u32 a = (u32)(neg ? -v : v);
  u32 hi = mulu16((u16)(a >> 16), t) << 1;
  u32 lo = mulu16((u16)a, t);
  u32 r = (lo >> 15) + hi;
  if (neg) return (lo & 0x7FFF) ? -(s32)r - 1 : -(s32)r;
  return (s32)r;
}

/* ---------------------------------------------------------------- camera-space clip */
int frustum_asm(p3 *a, int n, unsigned planes);   /* frusta.s */

/* ---------------------------------------------------------------- windows */
/* layout shared with clipw.s: n, bounding box, then per edge (ex, ey, c), then the vertices */
typedef struct { s16 ex, ey; s32 c; } wedge;
typedef struct { s16 n, x0, x1, y0, y1, pad; wedge e[MAXV]; pt v[MAXV]; } window;
_Static_assert(__builtin_offsetof(window, e) == 12 && sizeof(wedge) == 8 && __builtin_offsetof(window, v) == 204,
               "window layout (clipw.s)");
_Static_assert(__builtin_offsetof(poly2, v) == 2, "poly2 layout (clipw.s)");

/* Window from a (clipped) portal polygon. Vertices within 2 units (1/8 px) of the previous one
   are dropped first: clipping rounding can leave two almost identical vertices, and the edge
   between them has no reliable direction (its half-plane would cut the window arbitrarily). */
static void window_make(window *w, const poly2 *p) {
  pt v[MAXV];
  int m = 0;
  for (int i = 0; i < p->n; i++) {
    pt a = p->v[i];
    if (m) {
      s16 dx = a.x - v[m - 1].x, dy = a.y - v[m - 1].y;
      if (dx >= -2 && dx <= 2 && dy >= -2 && dy <= 2) continue;
    }
    v[m++] = a;
  }
  while (m > 1) {
    s16 dx = v[0].x - v[m - 1].x, dy = v[0].y - v[m - 1].y;
    if (dx >= -2 && dx <= 2 && dy >= -2 && dy <= 2) m--; else break;
  }
  w->n = m < 3 ? 0 : (s16)m;
  w->x0 = w->y0 = 32767; w->x1 = w->y1 = -32768;
  for (int i = 0; i < w->n; i++) {
    pt a = v[i], b = v[i + 1 < m ? i + 1 : 0];
    w->v[i] = a;
    w->e[i].ex = b.x - a.x;
    w->e[i].ey = b.y - a.y;
    w->e[i].c = mul16(w->e[i].ex, a.y) - mul16(w->e[i].ey, a.x);
    if (a.x < w->x0) w->x0 = a.x;
    if (a.x > w->x1) w->x1 = a.x;
    if (a.y < w->y0) w->y0 = a.y;
    if (a.y > w->y1) w->y1 = a.y;
  }
}

#ifdef CLIPW_C
/* clip p (in place) by convex window w; distances d = ex*(py-ay) - ey*(px-ax) >= 0 inside.
   The polygon's bounding box is tested first: disjoint from the window's box = empty; and per
   edge, if the box corner furthest outside that edge is inside, every vertex is (no work). */
static void clip_window(poly2 *p, const window *w) {
  s16 x0 = 32767, x1 = -32768, y0 = 32767, y1 = -32768;
  for (int i = 0; i < p->n; i++) {
    s16 x = p->v[i].x, y = p->v[i].y;
    if (x < x0) x0 = x;
    if (x > x1) x1 = x;
    if (y < y0) y0 = y;
    if (y > y1) y1 = y;
  }
  if (x1 < w->x0 || x0 > w->x1 || y1 < w->y0 || y0 > w->y1) { p->n = 0; return; }
  s32 d[MAXV];
  poly2 tmp, *src = p, *dst = &tmp;
  fe_st.wcalls++;
  for (int e = 0; e < w->n; e++) {
    s16 ex = w->e[e].ex, ey = w->e[e].ey;
    s32 c = w->e[e].c;
    /* d grows with ex*y - ey*x: the corner with the least d */
    s16 cx = ey > 0 ? x1 : x0, cy = ex > 0 ? y0 : y1;
    if (mul16(ex, cy) - mul16(ey, cx) - c >= 0) continue;
    int in = 0, n = src->n;
    for (int i = 0; i < n; i++) {
      d[i] = mul16(ex, src->v[i].y) - mul16(ey, src->v[i].x) - c;
      if (d[i] >= 0) in++;
    }
    if (in == n) continue;
    if (!in) { p->n = 0; return; }
    fe_st.wclips++;
    int m = 0;
    for (int i = 0; i < n; i++) {
      int j = i + 1 < n ? i + 1 : 0;
      pt a = src->v[i];
      if (d[i] >= 0) dst->v[m++] = a;
      if ((d[i] >= 0) != (d[j] >= 0) && m < MAXV) {
        pt b = src->v[j];
        u16 t = frac15(d[i], d[j]);
        dst->v[m].x = a.x + (s16)(mul16(b.x - a.x, t) >> 15);
        dst->v[m].y = a.y + (s16)(mul16(b.y - a.y, t) >> 15);
        m++;
      }
    }
    dst->n = (s16)m;
    if (m < 3) { p->n = 0; return; }
    poly2 *t = src; src = dst; dst = t;
  }
  if (src != p) {
    p->n = src->n;
    for (int i = 0; i < src->n; i++) p->v[i] = src->v[i];
  }
}

#else
void clip_window(poly2 *p, const window *w);   /* clipw.s */
#endif

#if WCLIP == 1
/* clip p by an axis-aligned rectangle (x0..x1, y0..y1) */
static void clip_rect(poly2 *p, s16 x0, s16 x1, s16 y0, s16 y1) {
  window w;
  poly2 r = {4, {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}};
  window_make(&w, &r);
  clip_window(p, &w);
}
#endif

/* quad (32-byte record) -> screen polygon in p, clipped in camera space if needed */
static int screen_poly(const u8 *q, poly2 *p) {
  const s16 *vi = (const s16 *)(q + 16);
  vrec *v[4];
  u16 o_or = 0, o_and = 0xFFFF;
  for (int i = 0; i < 4; i++) {
    v[i] = vtx((u16)vi[i]);
    o_or |= v[i]->out;
    o_and &= v[i]->out;
  }
  if (o_and) return 0;
  if (!o_or) {
    p->n = 4;
    for (int i = 0; i < 4; i++) { p->v[i].x = v[i]->X; p->v[i].y = v[i]->Y; }
    return 4;
  }
  p3 a[MAXV];
  for (int i = 0; i < 4; i++) { a[i].x = v[i]->x; a[i].y = v[i]->y; a[i].z = v[i]->z; }
  fe_st.frustums++;
  int n = frustum_asm(a, 4, o_or);
  for (int i = 0; i < n; i++) project3(&a[i], &p->v[i]);
  p->n = (s16)n;
  return n;
}

static int facing(const u8 *q) {
  s16 d = CP[*(const s16 *)(q + 6) >> 1] - *(const s16 *)(q + 4);
  return (s8)q[2] < 0 ? d < 0 : d > 0;
}

static u8 shade_of(const u8 *q) {
  s16 a = *(const s16 *)(q + 6) >> 1, u = *(const s16 *)(q + 8) >> 1, v = *(const s16 *)(q + 10) >> 1;
  s16 pl = *(const s16 *)(q + 4) - CP[a];
  s16 cu = *(const s16 *)(q + 12) - CP[u];
  s16 cv = *(const s16 *)(q + 14) - CP[v];
  s32 d2 = mul16(pl, pl) + mul16(cu, cu) + mul16(cv, cv);
  const s32 *thr = (const s32 *)lvl_thr + q[1] * 9;
  u8 s = 0;
  for (int k = 1; k < 8 && d2 <= thr[k]; k++) s++;
  return s;
}

/* write polygon p (render coords) to the filler list: shift to the view, clamp, drop repeated
   points and empty polygons */
static void put(const poly2 *p, u8 col) {
  pt a[MAXV];
  int m = 0;
  for (int i = 0; i < p->n; i++) {
    s16 x = p->v[i].x - 256, y = p->v[i].y - 256;
    x = x < 0 ? 0 : x > 4096 ? 4096 : x;
    y = y < 0 ? 0 : y > 2560 ? 2560 : y;
    if (!m || x != a[m - 1].x || y != a[m - 1].y) { a[m].x = x; a[m].y = y; m++; }
  }
  while (m > 1 && a[0].x == a[m - 1].x && a[0].y == a[m - 1].y) m--;
  if (m < 3) return;
  s32 area = 0;
  for (int i = 0; i < m; i++) {
    pt u = a[i], w = a[i + 1 < m ? i + 1 : 0];
    area += mul16(u.x, w.y) - mul16(w.x, u.y);
  }
  if (area <= 0) return;
  u8 *o = outp;
  *o++ = col;
  *o++ = (u8)m;
  for (int i = 0; i < m; i++) { *(s16 *)o = a[i].x; o += 2; *(s16 *)o = a[i].y; o += 2; }
  outp = o;
  outn++;
}

static void emit(const poly2 *p, u8 col) {
  fe_st.polys++;
#if WCLIP
  if (np >= MAXP) return;
  plist[np].col = col;
  plist[np].n = (u8)p->n;
  for (int i = 0; i < p->n; i++) plist[np].v[i] = p->v[i];
  np++;
#else
  put(p, col);
#endif
}

static void boxr(s16 b, const window *w, s16 depth) {
  const s16 *bx = (const s16 *)lvl_boxes + (b << 3);
  const u8 *q0 = lvl_quads + ((u16)bx[6] << 5);
  s16 nq = bx[7];
  poly2 p;
  fe_st.boxes++;
  const u8 *q = q0;
  for (s16 k = 0; k < nq; k++, q += 32) {
    if (q[0] || !facing(q)) continue;
    if (screen_poly(q, &p) < 3) continue;
#if WCLIP == 0
    clip_window(&p, w);
#elif WCLIP == 1
    clip_rect(&p, w->x0, w->x1, w->y0, w->y1);
#endif                                    /* WCLIP 2: screen clip only, at output */
    if (p.n < 3) continue;
    u8 col = q[3];
    emit(&p, (u8)(1 + (col - 1) * 5 + shade5[shade_of(q)]));
  }
  if (depth >= MAXDEPTH) return;
  q = q0;
  for (s16 k = 0; k < nq; k++, q += 32) {
    if (!q[0] || !facing(q)) continue;
    if (screen_poly(q, &p) < 3) continue;
    clip_window(&p, w);                   /* the window always narrows exactly (culling) */
    if (p.n < 3) continue;
    window cw;
    window_make(&cw, &p);
    if (cw.n) boxr(*(const s16 *)(q + 24), &cw, depth + 1);
  }
}

static const poly2 screen = {4, {{256, 256}, {4352, 256}, {4352, 2816}, {256, 2816}}};

/* front end: camera -> filler polygon list at out (count word, then polygons) */
u16 fe_bitmap(const s16 *P, const s16 *R, const s16 *U, const s16 *F, u8 *out) {
  const s16 *vec[3] = {R, U, F};
  for (int v = 0; v < 3; v++)
    for (int a = 0; a < 3; a++) {
      s32 x = mul16(vec[v][a], (s16)-P[a]), dx = (s32)vec[v][a] << 8;
      s32 *t = fe_TR[v][a];
      for (int c = 0; c < 25; c++) { t[c] = x; x += dx; }
    }
  CP[0] = P[0]; CP[1] = P[1]; CP[2] = P[2];
  if (!++fe_stamp) {
    for (int i = 0; i < NVERT; i++) VC[i].stamp = 0;
    fe_stamp = 1;
  }
  fe_st.polys = fe_st.verts = fe_st.boxes = fe_st.wclips = fe_st.wcalls = fe_st.frustums = 0;
  outp = out + 2;
  outn = 0;
#if WCLIP
  np = 0;
#endif
  /* the camera's box */
  const s16 *bx = (const s16 *)lvl_boxes;
  for (s16 b = 0; b < NBOX; b++, bx += 8)
    if (P[0] >= bx[0] && P[0] < bx[3] && P[1] >= bx[1] && P[1] < bx[4] && P[2] >= bx[2] && P[2] < bx[5]) {
      window w;
      window_make(&w, &screen);
      boxr(b, &w, 0);
      break;
    }
#if WCLIP
  /* painter's order: back to front, each clipped to the screen */
  window sw;
  window_make(&sw, &screen);
  for (s16 k = (s16)np - 1; k >= 0; k--) {
    poly2 p;
    p.n = plist[k].n;
    for (int i = 0; i < p.n; i++) p.v[i] = plist[k].v[i];
    clip_window(&p, &sw);
    if (p.n >= 3) put(&p, plist[k].col);
  }
#endif
  *(u16 *)out = outn;
  return outn;
}
