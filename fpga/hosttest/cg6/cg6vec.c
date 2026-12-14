/*
 * cg6vec.c - the same GX tests on a real GX, on the CG4-HDMI board built as a CG6, and in
 * simulation (fpga/sim/cg6/tb_cg6vec.v). A real GX's answers are the reference.
 *
 *   cg6vec [-d DEV] info                      what the card reports about itself (reads only)
 *   cg6vec [-d DEV] run SUITE [SEED [N [FIRST]]]
 *                                             run tests FIRST..FIRST+N-1, one checksum line each
 *   cg6vec [-d DEV] raw SUITE SEED IDX...     run single tests (IDX is N or N-M), printing every
 *                                             value read and every pixel dumped
 *   cg6vec [-d DEV] io OPS...                 w OFF VAL, r OFF, i (idle), g/l (draw/blit status):
 *                                             by hand, offsets as in the vector files (hex);
 *                                             f X Y W H V fills a box with byte V, d X Y W H V
 *                                             lists its runs of pixels unlike V as p Y X0 X1 VAL
 *                                             (X..H decimal), @FILE
 *                                             reads more OPS from FILE (# to end of line: comment)
 *   cg6vec gen SUITE SEED [N [FIRST]]         write the tests as a vector file (tb_cg6vec.v)
 *   cg6vec list                               the suites and their default sizes
 *   cg6vec -f run|raw ...                     run against plain memory: checks the program
 *   cg6vec -s raw ...                         dumps list only the pixels unlike the box's fill
 *
 * SUITE is a suite name or "all"; SEED defaults to 1; N to the suite's default size.
 *
 * Every test is generated from (suite, seed, index) alone, and begins by putting the FBC into
 * a known state, so any test can be rerun by itself. Tests draw only inside a 96x80 box at
 * (512,256) and read back only that box, so whatever else is on the screen does not matter.
 * A test's checksum is a CRC-32 over every value it reads (masked as the test says) and every
 * pixel of its dumps; cg6cmp.py computes the same checksums from raw or simulation output.
 *
 * What the tests stay away from on a real card: the THC timing and HCMISC, the FHC, the DAC,
 * the TEC COMMAND registers, and illegal MISC encodings. Draws are started the way libpixrect
 * starts them (cg6_draw_done), and registers are written while busy only where libpixrect
 * writes them while busy (FONT rows). Registers the tests change are saved first and restored
 * at the end, also on ^C.
 *
 * Run it from a serial login, with no window system running, so nothing else uses the FBC.
 *
 * Build (SunOS 4.1, K&R cc, no -O):  cc -o cg6vec cg6vec.c
 * Build (Mac, for gen):               cc -std=gnu89 -w -o cg6vec cg6vec.c
 */
#include <stdio.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/mman.h>

#ifndef __STDC__
#define volatile
#endif

typedef unsigned int u32;                  /* 32 bits on the Sun and on a 64-bit Mac */
typedef volatile unsigned int *rp;

#define VERSION 1                          /* change it when any test changes */

/* ------------------------------------------------------------------ the card */
/* /dev/cgsix0 mmap offsets (sys/sundev/cg6reg.h, CG6_VADDR_*), the same on sun3 and sun4c */
#define VBASE    0x70000000
#define V_FBC    0x0000                    /* FBC, TEC at +0x1000 */
#define V_FHC    0x4000                    /* FHC, THC at +0x1000 */
#define V_COLOR  0x16000                   /* colour memory */
#define FBSIZE   0x100000

/* register offsets in the vector files: mmap offset - VBASE */
#define MISC     0x004
#define CLIPCHK  0x008
#define STATUS   0x010
#define DRAW     0x014
#define BLIT     0x018
#define FONT     0x01C
#define XR(i)    (0x080 + 16 * (i))
#define YR(i)    (0x084 + 16 * (i))
#define ZR(i)    (0x088 + 16 * (i))
#define CR(i)    (0x08C + 16 * (i))
#define OFFX     0x0C0
#define OFFY     0x0C4
#define INCX     0x0D0
#define INCY     0x0D4
#define CMINX    0x0E0
#define CMINY    0x0E4
#define CMAXX    0x0F0
#define CMAXY    0x0F4
#define FCOL     0x100
#define BCOL     0x104
#define ROP      0x108
#define PMASK    0x10C
#define PIXM     0x110
#define PALIGN   0x11C
#define PAT(i)   (0x120 + 4 * (i))
/* indexed vertex registers: t 0 point, 1 line, 2 triangle, 3 quadrilateral, 4 rectangle;
   rel 0 absolute, 1 relative; c 0 x, 1 y, 2 z */
#define IDX(t, rel, c)  (0x800 + 0x40 * (t) + 0x10 * (rel) + 4 * (c))
#define T_POINT  0
#define T_LINE   1
#define T_TRI    2
#define T_QUAD   3
#define T_RECT   4
#define TMV      0x1000
#define TCLIP    0x1004
#define TVDC     0x1008
#define TDATA(i) (0x1100 + 4 * (i))
#define FHC      0x4000
#define HCMISC   0x5818
#define CURXY    0x58FC
#define CURA(i)  (0x5900 + 4 * (i))
#define CURB(i)  (0x5980 + 4 * (i))

#define S_EXC    0x80000000
#define S_FULL   0x20000000
#define S_BUSY   0x10000000
#define SM       0xCFFFFFFF                /* status masks: FULL and BUSY depend on timing */
#define MISCM    0xFFF7FFFF                /* MISC bit 19 follows the vertical blank */
#define MISC0    0x14AAC0                  /* the PROM's MISC: no source, colour1, render,
                                              buffer 0, index 0 loaded */
#define MISC8    0x12AAC0                  /* the same with colour8 */
#define LIMIT    4000000                   /* polls before a timeout */

/* the test box */
#define BX 512
#define BY 256
#define BW 96
#define BH 80
#define CX (BX + BW / 2)
#define CY (BY + BH / 2)

/* ------------------------------------------------------------------ random numbers */
u32 rs;

u32 mix(h)
	u32 h;
{
	h ^= h >> 15;
	h *= (u32) 0x2C1B3C6D;
	h ^= h >> 12;
	h *= (u32) 0x297A2D39;
	h ^= h >> 15;
	return h;
}

u32 rnd()
{
	rs ^= rs << 13;
	rs ^= rs >> 17;
	rs ^= rs << 5;
	return rs;
}

int rn(n)                                  /* 0 .. n-1 */
	int n;
{
	return (int) (rnd() % (u32) n);
}

int ri(a, b)                               /* a .. b */
	int a, b;
{
	return a + rn(b - a + 1);
}

int pct(p)
	int p;
{
	return rn(100) < p;
}

/* a background pixel: tb_cg6vec.v has the same function */
int hpix(x, y, s)
	int x, y;
	u32 s;
{
	u32 h;

	h = (u32) x * (u32) 0x9E3779B1;
	h ^= (u32) y * (u32) 0x85EBCA77;
	h ^= s * (u32) 0xC2B2AE3D;
	h ^= h >> 15;
	h *= (u32) 0x2C1B3C6D;
	h ^= h >> 13;
	return (int) ((h >> 24) & 0xFF);
}

/* ------------------------------------------------------------------ the ops of one test */
#define MAXOPS 600
struct op {
	int c;                                 /* W R G L I C F D */
	int a, b, w, h;                        /* W/R: a = offset; C/F/D: box */
	u32 v, m;                              /* W: value; R/G/L: mask (G/L 0: not recorded);
	                                          C: colour; F: seed */
} ops[MAXOPS];
int nops;

void emit(c, a, b, w, h, v, m)
	int c, a, b, w, h;
	u32 v, m;
{
	struct op *o;

	if (nops >= MAXOPS) { fprintf(stderr, "cg6vec: test too long\n"); exit(2); }
	o = &ops[nops++];
	o->c = c; o->a = a; o->b = b; o->w = w; o->h = h; o->v = v; o->m = m;
}

/*
 * Reads of anything but the status registers wait until the FBC is idle, as libpixrect's do.
 * A read while a long draw runs can hold the SBus past its timeout, and on a SPARCstation 1+
 * that ended in a watchdog reset. Waits record nothing, so they do not change any checksum.
 */
int maybusy;                               /* a draw, blit or font row may still be running */

void I() { emit('I', STATUS, 0, 0, 0, (u32) 0, (u32) 0); maybusy = 0; }
void W(off, v) int off; u32 v; { emit('W', off, 0, 0, 0, v, (u32) 0); if (off == FONT) maybusy = 1; }
void R(off, m)
	int off;
	u32 m;
{
	if (maybusy && off != STATUS && off != DRAW && off != BLIT) I();
	emit('R', off, 0, 0, 0, (u32) 0, m);
}
void G(m) u32 m; { emit('G', DRAW, 0, 0, 0, (u32) 0, m); maybusy = 1; }
void L(m) u32 m; { emit('L', BLIT, 0, 0, 0, (u32) 0, m); maybusy = 1; }
void D() { emit('D', BX, BY, BW, BH, (u32) 0, (u32) 0); }

void vtx(t, rel, x, y, yfirst)             /* one vertex through the indexed registers */
	int t, rel, x, y, yfirst;
{
	if (yfirst) { W(IDX(t, rel, 1), (u32) y); W(IDX(t, rel, 0), (u32) x); }
	else        { W(IDX(t, rel, 0), (u32) x); W(IDX(t, rel, 1), (u32) y); }
}

/* ------------------------------------------------------------------ attributes */
struct at {
	u32 misc, rop, fc, bc, pm, pix, align, pat[8];
	int incx, incy, offx, offy, cx0, cy0, cx1, cy1;
	int bgc;                               /* background: -1 hashed (bgs), else a colour */
	u32 bgs;
};

u32 ropword(plane, pixel, patt, polyg, attr, rop)
	int plane, pixel, patt, polyg, attr;
	u32 rop;
{
	return (u32) plane << 30 | (u32) pixel << 28 | (u32) patt << 26 | (u32) polyg << 24 |
	       (u32) attr << 22 | (rop & 0xFFFF);
}

void clipbox(a)
	struct at *a;
{
	a->cx0 = BX; a->cy0 = BY; a->cx1 = BX + BW - 1; a->cy1 = BY + BH - 1;
}

void randclip(a, inv)                      /* the box, a window around its centre, any window */
	struct at *a;
	int inv;
{
	int t, r;

	clipbox(a);
	r = rn(100);
	if (r < 60) return;
	if (r < 90) {                          /* the centre stays visible: edges get clipped */
		a->cx0 = ri(BX, CX - 4); a->cx1 = ri(CX + 4, BX + BW - 1);
		a->cy0 = ri(BY, CY - 4); a->cy1 = ri(CY + 4, BY + BH - 1);
		return;
	}
	a->cx0 = ri(BX, BX + BW - 1); a->cx1 = ri(BX, BX + BW - 1);
	a->cy0 = ri(BY, BY + BH - 1); a->cy1 = ri(BY, BY + BH - 1);
	if (!(inv && pct(15))) {               /* else maybe inverted: min > max */
		if (a->cx0 > a->cx1) { t = a->cx0; a->cx0 = a->cx1; a->cx1 = t; }
		if (a->cy0 > a->cy1) { t = a->cy0; a->cy0 = a->cy1; a->cy1 = t; }
	}
}

void randat(a)
	struct at *a;
{
	int i, plane, pixel, patt, polyg, attr;
	u32 rop;

	i = rn(100);
	rop = i < 35 ? 0x6666 : i < 50 ? 0xCCCC : i < 60 ? 0x6C60 : (rnd() & 0xFFFF);
	i = rn(100); plane = i < 78 ? 2 : i < 98 ? 3 : 1;   /* 1 (zeroes) draws nothing */
	i = rn(100); pixel = i < 78 ? 2 : i < 98 ? 3 : 1;
	i = rn(100); patt  = i < 60 ? 2 : i < 96 ? 3 : 1;
	polyg = pct(50) ? 1 : 2;
	attr  = pct(90) ? 2 : 1;
	a->rop = ropword(plane, pixel, patt, polyg, attr, rop);
	a->misc = MISC0;
	a->fc = rnd() & 0xFF; a->bc = rnd() & 0xFF; a->pm = rnd() & 0xFF; a->pix = rnd();
	i = rn(16); a->align = (u32) i << 16;  /* one random draw a statement: C does not */
	i = rn(16); a->align |= (u32) i;       /* fix the order within an expression */
	for (i = 0; i < 8; i++) a->pat[i] = rnd();
	a->incx = 0; a->incy = 1;
	if (pct(15)) { a->offx = ri(-12, 12); a->offy = ri(-12, 12); }
	else a->offx = a->offy = 0;
	randclip(a, 1);
	if (pct(85)) { a->bgc = -1; a->bgs = rnd(); }
	else a->bgc = rn(256);
}

/*
 * A known state. The hidden point and the index load reset the vertex queue (a point that is
 * drawn ends the queue, and MISC bit 6 loads the index), and x0..y3 are cleared, so nothing
 * of the previous test is left.
 */
void prologue(a, fill)
	struct at *a;
	int fill;
{
	int i;

	I();
	W(TMV, (u32) 0); W(TCLIP, (u32) 0); W(TVDC, (u32) 0);
	W(CMINX, (u32) BX); W(CMINY, (u32) BY); W(CMAXX, (u32) (BX + BW - 1)); W(CMAXY, (u32) (BY + BH - 1));
	W(OFFX, (u32) 0); W(OFFY, (u32) 0);
	W(MISC, (u32) MISC0);
	W(ROP, ropword(2, 2, 2, 1, 2, (u32) 0x6666));
	vtx(T_POINT, 0, BX - 16, BY - 16, 1);
	G((u32) 0);
	I();
	for (i = 0; i < 4; i++) { W(XR(i), (u32) 0); W(YR(i), (u32) 0); }
	W(MISC, a->misc);
	W(STATUS, (u32) 0);                    /* as cg6_setregs */
	W(CLIPCHK, (u32) 0);
	W(ROP, a->rop); W(FCOL, a->fc); W(BCOL, a->bc); W(PMASK, a->pm); W(PIXM, a->pix);
	W(PALIGN, a->align);
	for (i = 0; i < 8; i++) W(PAT(i), a->pat[i]);
	W(INCX, (u32) a->incx); W(INCY, (u32) a->incy);
	W(OFFX, (u32) a->offx); W(OFFY, (u32) a->offy);
	W(CMINX, (u32) a->cx0); W(CMINY, (u32) a->cy0); W(CMAXX, (u32) a->cx1); W(CMAXY, (u32) a->cy1);
	if (fill) {
		if (a->bgc < 0) emit('F', BX, BY, BW, BH, a->bgs, (u32) 0);
		else emit('C', BX, BY, BW, BH, (u32) a->bgc, (u32) 0);
	}
}

void epilogue()
{
	I();
	D();
}

int inwin(lo, hi, blo, bhi)                /* in the clip window lo..hi and the box blo..bhi */
	int lo, hi, blo, bhi;
{
	int t;

	if (lo > hi) { t = lo; lo = hi; hi = t; }
	if (lo < blo) lo = blo;
	if (hi > bhi) hi = bhi;
	if (lo > hi) return ri(blo, bhi);
	return ri(lo, hi);
}

int near(c, r)                             /* c +- r */
	int c, r;
{
	return c + ri(-r, r);
}

int farc(c)                                /* far from the box, up to any 32-bit value */
	int c;
{
	switch (rn(5)) {
	case 0:  return c + ri(-300, 300);
	case 1:  return c + ri(-3000, 3000);
	case 2:  return ri(-40000, 40000);
	case 3:  return pct(50) ? 32767 + ri(-2, 2) : -32768 + ri(-2, 2);
	default: return (int) rnd();
	}
}

/* ------------------------------------------------------------------ suites */
void s_regs(), s_point(), s_line(), s_linex(), s_poly(), s_rect(), s_blit(), s_font(),
	s_clip(), s_queue();

struct suite {
	char *name;
	int id, n;
	void (*gen)();
} suites[] = {
	{ "regs",   1,  0,    s_regs },        /* n: set from the register list */
	{ "point",  2,  300,  s_point },
	{ "line",   3,  2000, s_line },
	{ "linex",  4,  4356, s_linex },
	{ "poly",   5,  2000, s_poly },
	{ "rect",   6,  1000, s_rect },
	{ "blit",   7,  1000, s_blit },
	{ "font",   8,  800,  s_font },
	{ "clip",   9,  1000, s_clip },
	{ "queue",  10, 2000, s_queue },
	{ 0 }
};

/* regs: what each register keeps of what is written. K: 0 plain, 1 2-bit fields (MISC,
   RASTEROP: no illegal encodings), 2 STATUS, 3 cursor (put back off the screen) */
static int regl[] = {
	MISC, 1,  ROP, 1,  STATUS, 2,  CLIPCHK, 0,
	XR(0), 0, YR(0), 0, ZR(0), 0, CR(0), 0,  XR(1), 0, YR(1), 0, ZR(1), 0, CR(1), 0,
	XR(2), 0, YR(2), 0, ZR(2), 0, CR(2), 0,  XR(3), 0, YR(3), 0, ZR(3), 0, CR(3), 0,
	OFFX, 0, OFFY, 0, INCX, 0, INCY, 0, CMINX, 0, CMINY, 0, CMAXX, 0, CMAXY, 0,
	FCOL, 0, BCOL, 0, PMASK, 0, PIXM, 0, PALIGN, 0,
	PAT(0), 0, PAT(1), 0, PAT(2), 0, PAT(3), 0, PAT(4), 0, PAT(5), 0, PAT(6), 0, PAT(7), 0,
	TMV, 0, TCLIP, 0, TVDC, 0,
	CURXY, 3, CURA(0), 3, CURA(31), 3, CURB(0), 3, CURB(31), 3,
	-1
};
#define NTDATA 64                          /* then one test per TEC data register */

int nregs()
{
	int n;

	for (n = 0; regl[2 * n] >= 0; n++) ;
	return n + NTDATA;
}

/* the 2-bit fields of MISC (blit, data, draw, bwrite0, bwrite1, bread, bdisp) and of
   RASTEROP (plane, pixel, patt, polyg, attr): random values get 1 or 2 in each, never 3 */
static int miscf[] = { 20, 17, 15, 13, 11, 9, 7, -1 };
static int ropf[]  = { 30, 28, 26, 24, 22, -1 };

u32 fields(v, f)
	u32 v;
	int *f;
{
	int k;

	for (; *f >= 0; f++) {
		k = rn(2) + 1;
		v &= ~((u32) 3 << *f);
		v |= (u32) k << *f;
	}
	return v;
}

void s_regs(idx)
	int idx;
{
	struct at a;
	int n, off, k, i;
	u32 m, v[7];
	int nv;

	randat(&a);
	clipbox(&a); a.offx = a.offy = 0;
	prologue(&a, 0);
	for (n = 0; regl[2 * n] >= 0; n++) ;
	if (idx >= n) {                        /* TEC data, both banks (the kernel's save) */
		i = (idx - n) % NTDATA;
		W(TVDC, (u32) 0x8000); W(TDATA(i), rnd());
		W(TVDC, (u32) 0xA000); W(TDATA(i), rnd());
		W(TVDC, (u32) 0x8000); R(TDATA(i), (u32) 0xFFFFFFFF);
		W(TVDC, (u32) 0xA000); R(TDATA(i), (u32) 0xFFFFFFFF);
		W(TVDC, (u32) 0);      R(TDATA(i), (u32) 0xFFFFFFFF);
		R(TVDC, (u32) 0xFFFFFFFF);
		return;
	}
	off = regl[2 * idx]; k = regl[2 * idx + 1];
	m = off == MISC ? (u32) MISCM : off == STATUS ? (u32) SM : (u32) 0xFFFFFFFF;
	nv = 0;
	switch (k) {
	case 1:
		v[nv++] = 0x55555555; v[nv++] = 0; v[nv++] = 0xAAAAAAAA; v[nv++] = 0;
		for (i = 0; i < 2; i++) {
			v[nv] = rnd();
			v[nv] = fields(v[nv], off == MISC ? miscf : ropf);
			nv++;
		}
		break;
	case 2:
		v[nv++] = 0; v[nv++] = 0x80000000; v[nv++] = 0;
		break;
	default:
		v[nv++] = 0; v[nv++] = 0xFFFFFFFF; v[nv++] = 0xAAAAAAAA; v[nv++] = 0x55555555;
		v[nv++] = rnd(); v[nv++] = rnd();
		break;
	}
	if (k == 3) W(off, off == CURXY ? (u32) 0xFFE0FFE0 : (u32) 0);   /* not left to history */
	R(off, m);
	for (i = 0; i < nv; i++) { W(off, v[i]); R(off, m); }
	if (k == 3) W(off, off == CURXY ? (u32) 0xFFE0FFE0 : (u32) 0);
}

void s_point(idx)
	int idx;
{
	struct at a;
	int n, i, x, y, px, py, rel, r;

	randat(&a);
	prologue(&a, 1);
	n = ri(1, 4);
	px = py = 0;
	for (i = 0; i < n; i++) {
		r = rn(100);
		if (r < 70) {                      /* in the clip window */
			x = inwin(a.cx0, a.cx1, BX, BX + BW - 1) - a.offx;
			y = inwin(a.cy0, a.cy1, BY, BY + BH - 1) - a.offy;
		} else if (r < 92) { x = near(CX, 46) - a.offx; y = near(CY, 42) - a.offy; }
		else { x = farc(CX); y = farc(CY); }
		rel = i > 0 && pct(30);
		if (rel) vtx(T_POINT, 1, x - px, y - py, rn(2));
		else vtx(T_POINT, 0, x, y, rn(2));
		G((u32) SM);
		px = x; py = y;
	}
	epilogue();
}

void s_line(idx)
	int idx;
{
	struct at a;
	int n, i, x, y, nx, ny;

	randat(&a);
	prologue(&a, 1);
	n = ri(1, 4);
	x = near(CX, 40) - a.offx; y = near(CY, 36) - a.offy;
	vtx(T_LINE, 0, x, y, rn(2));
	for (i = 0; i < n; i++) {
		if (pct(90)) { nx = near(CX, 44) - a.offx; ny = near(CY, 40) - a.offy; }
		else { nx = farc(CX); ny = farc(CY); }
		if (pct(25)) vtx(T_LINE, 1, nx - x, ny - y, rn(2));
		else vtx(T_LINE, 0, nx, ny, rn(2));
		G((u32) SM);
		x = nx; y = ny;
	}
	epilogue();
}

void s_linex(idx)                          /* every short line, both ways, both polygon modes */
	int idx;
{
	struct at a;
	int k, dir, polyg, dx, dy;

	k = idx % 1089; dir = (idx / 1089) & 1; polyg = (idx / 2178) & 1;
	dx = k % 33 - 16; dy = k / 33 - 16;
	randat(&a);
	a.rop = ropword(2, 2, 2, polyg ? 2 : 1, 2, (u32) 0x6666);
	a.offx = a.offy = 0;
	clipbox(&a);
	/* a hashed background; when randat chose a colour, bgs was never set (before 2026-12-13
	 * it was left unset: those tests' backgrounds depended on the stack). Not from rnd(),
	 * so that nothing else in the test changes */
	if (a.bgc >= 0) a.bgs = mix((u32) a.bgc * 0x9E3779B1 ^ (u32) idx);
	a.bgc = -1;
	prologue(&a, 1);
	if (!dir) { vtx(T_LINE, 0, CX, CY, 1); vtx(T_LINE, 0, CX + dx, CY + dy, 1); }
	else      { vtx(T_LINE, 0, CX + dx, CY + dy, 1); vtx(T_LINE, 0, CX, CY, 1); }
	G((u32) SM);
	epilogue();
}

void s_poly(idx)
	int idx;
{
	struct at a;
	int t, nv, style, i, x[4], y[4], r;

	randat(&a);
	prologue(&a, 1);
	t = pct(50) ? T_TRI : T_QUAD;
	nv = t == T_TRI ? 3 : 4;
	for (i = 0; i < nv; i++) {
		r = rn(100);
		if (r < 85)      { x[i] = near(CX, 36) - a.offx; y[i] = near(CY, 34) - a.offy; }
		else if (r < 95) { x[i] = near(CX, 64); y[i] = near(CY, 56); }
		else             { x[i] = farc(CX); y[i] = farc(CY); }
	}
	style = rn(3);
	for (i = 0; i < nv; i++) {
		if (style == 1 && i == 0) vtx(T_POINT, 0, x[0], y[0], rn(2));   /* libpixrect */
		else if (style == 2 && i > 0 && pct(50))
			vtx(t, 1, x[i] - x[i - 1], y[i] - y[i - 1], rn(2));
		else vtx(t, 0, x[i], y[i], rn(2));
	}
	G((u32) SM);
	if (pct(20)) {                         /* draw it again on another clip window */
		I();
		randclip(&a, 0);
		W(CMINX, (u32) a.cx0); W(CMINY, (u32) a.cy0); W(CMAXX, (u32) a.cx1); W(CMAXY, (u32) a.cy1);
		G((u32) SM);
	}
	epilogue();
}

void s_rect(idx)
	int idx;
{
	struct at a;
	int x0, y0, x1, y1, k;

	randat(&a);
	prologue(&a, 1);
	if (pct(90)) {
		x0 = near(CX, 44) - a.offx; y0 = near(CY, 40) - a.offy;
		x1 = near(CX, 44) - a.offx; y1 = near(CY, 40) - a.offy;
	} else { x0 = farc(CX); y0 = farc(CY); x1 = farc(CX); y1 = farc(CY); }
	vtx(T_RECT, 0, x0, y0, rn(2));
	if (pct(25)) vtx(T_RECT, 1, x1 - x0, y1 - y0, rn(2));
	else vtx(T_RECT, 0, x1, y1, rn(2));
	G((u32) SM);
	if (pct(30)) {                         /* xnews: the same rows, new x's */
		for (k = ri(1, 3); k > 0; k--) {
			I();
			W(IDX(T_POINT, 0, 0), (u32) (near(CX, 44) - a.offx));
			W(IDX(T_TRI, 0, 0), (u32) (near(CX, 44) - a.offx));
			G((u32) SM);
		}
	}
	epilogue();
}

void s_blit(idx)
	int idx;
{
	struct at a;
	int w, h, dw, dh, sx, sy, dx, dy;

	randat(&a);
	if (pct(50)) a.rop = (a.rop & 0xFFFF0000) | 0xCCCC;
	a.offx = a.offy = 0;                   /* (the source must stay inside the box) */
	if (a.bgc >= 0) { a.bgc = -1; a.bgs = rnd(); }   /* a copy over one colour shows nothing */
	if (pct(70)) clipbox(&a);              /* a blit not wholly inside the window does nothing */
	prologue(&a, 1);
	w = ri(0, 40); h = ri(0, 30);
	dw = w; dh = h;
	if (pct(15)) { dw = ri(0, 40); dh = ri(0, 30); }
	sx = ri(BX, BX + BW - 1 - w); sy = ri(BY, BY + BH - 1 - h);
	if (pct(60)) {
		dx = sx + ri(-8, 8); dy = sy + ri(-6, 6);
		if (dx < BX) dx = BX;
		if (dx > BX + BW - 1 - dw) dx = BX + BW - 1 - dw;
		if (dy < BY) dy = BY;
		if (dy > BY + BH - 1 - dh) dy = BY + BH - 1 - dh;
	} else { dx = ri(BX, BX + BW - 1 - dw); dy = ri(BY, BY + BH - 1 - dh); }
	W(XR(0), (u32) sx); W(YR(0), (u32) sy); W(XR(1), (u32) (sx + w)); W(YR(1), (u32) (sy + h));
	W(XR(2), (u32) dx); W(YR(2), (u32) dy); W(XR(3), (u32) (dx + dw)); W(YR(3), (u32) (dy + dh));
	L((u32) SM);
	epilogue();
}

void s_font(idx)
	int idx;
{
	struct at a;
	int c8, x0, x1, y0, rows, i;

	randat(&a);
	c8 = pct(40);
	a.misc = c8 ? MISC8 : MISC0;
	if (c8) a.incx = pct(70) ? 4 : ri(-4, 8);
	else a.incx = pct(80) ? 0 : ri(-4, 40);
	a.incy = pct(80) ? 1 : ri(-1, 2);
	prologue(&a, 1);
	x0 = inwin(a.cx0 - 12, a.cx1 - 4, BX, BX + BW - 41);
	y0 = inwin(a.cy0 - 3, a.cy1 - 2, BY, BY + BH - 17);
	/*
	 * Never x1 < x0: libpixrect never sets it, and on a real GX colour8 rows like that hold
	 * the SBus until it times out (font test 92 of the first version took a SPARCstation 1+
	 * down). The draws are kept as they were, so the other tests do not change.
	 */
	if (c8) x1 = x0 + (pct(80) ? 3 : ri(0, 6));                  /* libpixrect: 4 pixels */
	else x1 = x0 + (pct(92) ? ri(0, 36) : ri(0, 1));
	W(XR(0), (u32) x0); W(XR(1), (u32) x1); W(YR(0), (u32) y0);   /* cg6_setfontxy */
	rows = ri(1, 8);
	for (i = 0; i < rows; i++) W(FONT, rnd());
	I();
	R(XR(0), (u32) 0xFFFFFFFF); R(XR(1), (u32) 0xFFFFFFFF);
	R(YR(0), (u32) 0xFFFFFFFF); R(YR(1), (u32) 0xFFFFFFFF);
	D();
}

int clipc(lo, hi, c)                       /* a coordinate for the clip tests */
	int lo, hi, c;
{
	int r, e;

	if (lo > hi) { r = lo; lo = hi; hi = r; }
	r = rn(100);
	if (r < 40) return ri(lo, hi);
	if (r < 60) { e = pct(50) ? lo : hi; return e + ri(-1, 1); }
	if (r < 80) return c + ri(-3000, 3000);
	if (r < 90) return pct(50) ? 32767 + ri(-1, 1) : -32768 + ri(-1, 1);
	switch (rn(4)) {
	case 0:  return 0x7FFFFFFF;
	case 1:  return (int) 0x80000000;
	case 2:  return 0x10000 + ri(-1, 1);
	default: return -0x10000 + ri(-1, 1);
	}
}

void s_clip(idx)
	int idx;
{
	struct at a;
	int t, nv, i, w, h, sx, sy, dx, dy, x, y;

	randat(&a);
	if (pct(60)) a.rop = (a.rop & 0xFFFF0000) | 0x6666;
	a.offx = a.offy = 0;
	prologue(&a, 1);
	if (pct(20)) {                         /* a blit, source and destination in the box */
		w = ri(0, 40); h = ri(0, 30);
		sx = ri(BX, BX + BW - 1 - w); sy = ri(BY, BY + BH - 1 - h);
		dx = ri(BX, BX + BW - 1 - w); dy = ri(BY, BY + BH - 1 - h);
		W(XR(0), (u32) sx); W(YR(0), (u32) sy); W(XR(1), (u32) (sx + w)); W(YR(1), (u32) (sy + h));
		W(XR(2), (u32) dx); W(YR(2), (u32) dy); W(XR(3), (u32) (dx + w)); W(YR(3), (u32) (dy + h));
		R(CLIPCHK, (u32) 0xFFFFFFFF);
		L((u32) SM);
		R(STATUS, (u32) SM);
		epilogue();
		return;
	}
	t = rn(5);
	nv = t == T_POINT ? 1 : t == T_LINE ? 2 : t == T_TRI ? 3 : t == T_QUAD ? 4 : 2;
	for (i = 0; i < nv; i++) {
		x = clipc(a.cx0, a.cx1, CX);
		y = clipc(a.cy0, a.cy1, CY);
		vtx(t, 0, x, y, rn(2));
	}
	R(CLIPCHK, (u32) 0xFFFFFFFF);
	G((u32) SM);
	R(CLIPCHK, (u32) 0xFFFFFFFF);
	I();
	R(STATUS, (u32) SM);
	epilogue();
}

void s_queue(idx)                          /* the vertex queue under unusual orders of writes */
	int idx;
{
	struct at a;
	int k, r, t, t0, i, rel, vx, vy, yf;

	/* Random calls that feed one function call are made into variables first, left to
	 * right: C leaves the order of arguments open, and Sun's 68020 cc takes them right to
	 * left, so the 3/60 played other queue tests than the SPARCstation (2026-12-13). */
	randat(&a);
	if (pct(70)) a.rop = (a.rop & 0xFFFF0000) | 0x6666;
	prologue(&a, 1);
	t0 = rn(5);                            /* the test's primitive, mostly */
	for (k = ri(2, 14); k > 0; k--) {
		r = rn(100);
		i = rn(100);
		t = i < 80 ? t0 : i < 90 ? T_POINT : rn(5);
		rel = pct(20);
		if (r < 45) {                      /* a whole vertex, x or y first */
			if (rel) { vx = ri(-24, 24); vy = ri(-20, 20); yf = rn(2); vtx(t, 1, vx, vy, yf); }
			else {
				vx = near(CX, 36) - a.offx; vy = near(CY, 32) - a.offy; yf = rn(2);
				vtx(t, 0, vx, vy, yf);
			}
		} else if (r < 65) {               /* one coordinate */
			i = rn(2);
			if (rel) W(IDX(t, 1, i), (u32) ri(-20, 20));
			else W(IDX(t, 0, i), (u32) (i ? near(CY, 32) - a.offy : near(CX, 36) - a.offx));
		} else if (r < 80) {
			G((u32) SM); I();
		} else if (r < 85) {               /* an index load */
			i = rn(4);
			W(MISC, (a.misc & ~(u32) 0x30) | (u32) i << 4);
		} else if (r < 90) {               /* x0..y3 written directly */
			i = rn(4);
			if (pct(50)) W(XR(i), (u32) near(CX, 36)); else W(YR(i), (u32) near(CY, 32));
		} else if (r < 95) {
			i = rn(2); W(IDX(t, i, 2), (u32) ri(-3, 3));
		} else R(MISC, (u32) MISCM);
	}
	if (pct(50)) {                         /* then a whole primitive: what the writes left */
		k = t0 == T_POINT ? 1 : t0 == T_TRI ? 3 : t0 == T_QUAD ? 4 : 2;
		for (; k > 0; k--) {
			vx = near(CX, 36) - a.offx; vy = near(CY, 32) - a.offy; yf = rn(2);
			vtx(t0, 0, vx, vy, yf);
		}
	}
	G((u32) SM);
	I();
	for (i = 0; i < 4; i++) { R(XR(i), (u32) 0xFFFFFFFF); R(YR(i), (u32) 0xFFFFFFFF); }
	R(MISC, (u32) MISCM);
	D();
}

struct suite *findsuite(name)
	char *name;
{
	struct suite *s;

	for (s = suites; s->name; s++) if (strcmp(s->name, name) == 0) return s;
	return 0;
}

void gentest(s, seed, idx)
	struct suite *s;
	u32 seed;
	int idx;
{
	rs = mix((u32) s->id * (u32) 0x9E3779B1 + seed * (u32) 0x85EBCA77 +
	         (u32) idx * (u32) 0xC2B2AE3D + (u32) 0x27D4EB2F);
	if (rs == 0) rs = 1;
	nops = 0;
	maybusy = 1;
	(*s->gen)(idx);
}

/* ------------------------------------------------------------------ checksums, output */
u32 crctab[256], crc;
int rawmode, timeouts;
int sparse;                                /* raw -s: dumps list only pixels unlike the fill */
int bgop;                                  /* the last fill: 'C' or 'F', and its colour/seed */
u32 bgv;

void crcinit()
{
	int i, k;
	u32 c;

	for (i = 0; i < 256; i++) {
		c = (u32) i;
		for (k = 0; k < 8; k++) c = (c & 1) ? ((u32) 0xEDB88320 ^ (c >> 1)) : (c >> 1);
		crctab[i] = c;
	}
}

void cbyte(b)
	int b;
{
	crc = crctab[(crc ^ (u32) b) & 0xFF] ^ (crc >> 8);
}

void recv(off, v)                          /* a value read */
	int off;
	u32 v;
{
	cbyte('V');
	cbyte((int) (v >> 24) & 0xFF); cbyte((int) (v >> 16) & 0xFF);
	cbyte((int) (v >> 8) & 0xFF);  cbyte((int) v & 0xFF);
	if (rawmode) printf("V %04x %08x\n", off, v);
}

void recq(off)                             /* a timeout */
	int off;
{
	cbyte('Q');
	timeouts++;
	if (rawmode) printf("Q %04x\n", off);
}

/* ------------------------------------------------------------------ the card, or memory */
char *fbcb, *fhcb, *colb;
int fake, stride = 1152;
static u32 fakereg[0x4000 / 4];
static u32 fakecol[FBSIZE / 4];

rp reg(off)
	int off;
{
	if (off >= V_FHC) return (rp) (fhcb + (off - V_FHC));
	return (rp) (fbcb + off);
}

u32 rd(off) int off; { return *reg(off); }
void wr(off, v) int off; u32 v; { *reg(off) = v; }

rp pixw(x, y)                              /* the word holding pixels x..x+3 of row y */
	int x, y;
{
	return (rp) (colb + y * stride + x);
}

void opencard(dev)
	char *dev;
{
	int fd;
	u32 cfg;

	if (fake) {
		fbcb = (char *) fakereg; fhcb = (char *) fakereg + 0x2000; colb = (char *) fakecol;
		return;
	}
	if ((fd = open(dev, O_RDWR)) < 0) { perror(dev); exit(1); }
	fbcb = (char *) mmap((caddr_t) 0, 0x2000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) (VBASE + V_FBC));
	fhcb = (char *) mmap((caddr_t) 0, 0x2000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) (VBASE + V_FHC));
	colb = (char *) mmap((caddr_t) 0, FBSIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) (VBASE + V_COLOR));
	if (fbcb == (char *) -1 || fhcb == (char *) -1 || colb == (char *) -1) { perror("mmap"); exit(1); }
	cfg = rd(FHC);
	switch ((int) (cfg >> 11) & 3) {
	case 0: stride = 1024; break;
	case 1: stride = 1152; break;
	case 2: stride = 1280; break;
	case 3: stride = 1600; break;
	}
}

/* registers the tests change: saved before, restored after (and on ^C) */
static int savel[] = {
	MISC, OFFX, OFFY, INCX, INCY, CMINX, CMINY, CMAXX, CMAXY, FCOL, BCOL, ROP, PMASK, PIXM,
	PALIGN, PAT(0), PAT(1), PAT(2), PAT(3), PAT(4), PAT(5), PAT(6), PAT(7),
	TMV, TCLIP, TVDC, -1
};
u32 savev[32];
int saved;

void idle()
{
	int n;

	for (n = 0; (rd(STATUS) & S_BUSY) && n < LIMIT; n++) ;
}

void save()
{
	int i;

	idle();
	for (i = 0; savel[i] >= 0; i++) savev[i] = rd(savel[i]);
	saved = 1;
}

void restore()
{
	int i;

	if (!saved) return;
	idle();
	for (i = 0; savel[i] >= 0; i++) wr(savel[i], savev[i]);
	idle();
}

void onint()
{
	restore();
	exit(1);
}

/* ------------------------------------------------------------------ playing a test */
void play()
{
	struct op *o;
	int i, x, y, n, k;
	u32 v, w;

	for (i = 0; i < nops; i++) {
		o = &ops[i];
		switch (o->c) {
		case 'W':
			wr(o->a, o->v);
			break;
		case 'R':
			recv(o->a, rd(o->a) & o->m);
			break;
		case 'G':
		case 'L':
			n = 0;
			do { v = rd(o->a); n++; } while ((int) v < 0 && (v & S_FULL) && n < LIMIT);
			if (n >= LIMIT) recq(o->a);
			else if (o->m) recv(o->a, v & o->m);
			break;
		case 'I':
			for (n = 0; (rd(STATUS) & S_BUSY) && n < LIMIT; n++) ;
			if (n >= LIMIT) recq(STATUS);
			break;
		case 'C':
			bgop = 'C'; bgv = o->v;
			if (rawmode) printf("C %d %d %d %d %08x\n", o->a, o->b, o->w, o->h, o->v);
			w = o->v & 0xFF; w |= w << 8; w |= w << 16;
			for (y = o->b; y < o->b + o->h; y++)
				for (x = o->a; x < o->a + o->w; x += 4) *pixw(x, y) = w;
			break;
		case 'F':
			bgop = 'F'; bgv = o->v;
			if (rawmode) printf("F %d %d %d %d %08x\n", o->a, o->b, o->w, o->h, o->v);
			for (y = o->b; y < o->b + o->h; y++)
				for (x = o->a; x < o->a + o->w; x += 4)
					*pixw(x, y) = (u32) hpix(x, y, o->v) << 24 | (u32) hpix(x + 1, y, o->v) << 16 |
					              (u32) hpix(x + 2, y, o->v) << 8 | (u32) hpix(x + 3, y, o->v);
			break;
		case 'D':
			cbyte('D');
			if (rawmode) printf(sparse ? "D %d %d %d %d s\n" : "D %d %d %d %d\n", o->a, o->b, o->w, o->h);
			for (y = o->b; y < o->b + o->h; y++) {
				for (x = o->a; x < o->a + o->w; x += 4) {
					v = *pixw(x, y);
					for (k = 24; k >= 0; k -= 8) {
						n = (int) (v >> k) & 0xFF;
						cbyte(n);
						if (rawmode && !sparse) printf("%02x", n);
						else if (rawmode && n != (bgop == 'C' ? (int) (bgv & 0xFF) :
						                          hpix(x + 3 - k / 8, y, bgv)))
							printf("P %d %d %02x\n", x + 3 - k / 8, y, n);
					}
				}
				if (rawmode && !sparse) printf("\n");
			}
			if (rawmode && sparse) printf(".\n");
			break;
		}
	}
}

void runtest(s, seed, idx)
	struct suite *s;
	u32 seed;
	int idx;
{
	gentest(s, seed, idx);
	crc = 0xFFFFFFFF;
	if (rawmode) printf("T %d\n", idx);
	play();
	crc = ~crc;
	if (rawmode) printf("E %08x\n", crc);
	else printf("%d %08x\n", idx, crc);
	fflush(stdout);
}

void gentext(s, seed, idx)                 /* one test as text, for tb_cg6vec.v */
	struct suite *s;
	u32 seed;
	int idx;
{
	struct op *o;
	int i;

	gentest(s, seed, idx);
	printf("T %d\n", idx);
	for (i = 0; i < nops; i++) {
		o = &ops[i];
		switch (o->c) {
		case 'W': printf("W %04x %08x\n", o->a, o->v); break;
		case 'R': printf("R %04x %08x\n", o->a, o->m); break;
		case 'G':
		case 'L': printf("%c %08x\n", o->c, o->m); break;
		case 'I': printf("I\n"); break;
		case 'C':
		case 'F':
		case 'D': printf("%c %d %d %d %d %08x\n", o->c, o->a, o->b, o->w, o->h, o->v); break;
		}
	}
	printf("E\n");
}

/* ------------------------------------------------------------------ info */
void info()
{
	u32 c;
	static char *res[] = { "1024", "1152", "1280", "1600" };
	static char *cpu[] = { "SPARC", "68020", "386", "?" };

	c = rd(FHC);
	printf("FHC     %08x  id %02x  rev %d  %s wide  cpu %s  test %d (%d,%d)%s%s%s%s%s%s\n",
		c, (int) (c >> 24), (int) (c >> 20) & 15, res[(c >> 11) & 3], cpu[(c >> 9) & 3],
		(int) (c >> 8) & 1, (int) (c >> 4) & 15, (int) c & 15,
		c & 0x80000 ? "  frop-off" : "", c & 0x40000 ? "  row-off" : "",
		c & 0x20000 ? "  src-off" : "", c & 0x10000 ? "  dst-off" : "",
		c & 0x8000 ? "  reset" : "", c & 0x2000 ? "  little-endian" : "");
	printf("FBC+0   %08x\n", rd(0));
	printf("HCMISC  %08x\n", rd(HCMISC));
	printf("MISC    %08x  STATUS %08x  RASTEROP %08x\n", rd(MISC), rd(STATUS), rd(ROP));
	printf("TEC     MV %08x  CLIP %08x  VDC %08x\n", rd(TMV), rd(TCLIP), rd(TVDC));
	printf("cg6vec version %d, box %dx%d at (%d,%d), stride %d\n", VERSION, BW, BH, BX, BY, stride);
}

/* ------------------------------------------------------------------ io */
u32 hexv(p)                                /* a hex number, with or without 0x */
	char *p;
{
	u32 v;
	int c;

	v = 0;
	if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) p += 2;
	for (; (c = *p) != 0; p++) {
		if (c >= '0' && c <= '9') c -= '0';
		else if (c >= 'a' && c <= 'f') c -= 'a' - 10;
		else if (c >= 'A' && c <= 'F') c -= 'A' - 10;
		else { fprintf(stderr, "cg6vec: not hex: %s\n", p); exit(2); }
		v = v << 4 | (u32) c;
	}
	return v;
}

int iobox(argv, i, argc, b)                 /* X Y W H after argv[i], checked against the frame */
	char **argv;
	int i, argc, *b;
{
	int k;

	if (i + 5 >= argc) { fprintf(stderr, "cg6vec: %s X Y W H V\n", argv[i]); exit(2); }
	for (k = 0; k < 4; k++) b[k] = atoi(argv[i + 1 + k]);
	if (b[0] < 0 || b[1] < 0 || b[2] <= 0 || b[3] <= 0 || (b[0] & 3) || (b[2] & 3) ||
	    b[0] + b[2] > 1152 || b[1] + b[3] > 900) {
		fprintf(stderr, "cg6vec: box %d %d %d %d: X and W multiples of 4, inside 1152x900\n",
		        b[0], b[1], b[2], b[3]);
		exit(2);
	}
	return i + 5;
}

void io();
extern char *strtok();
extern int atoi();

void iofile(name)                          /* @FILE: more OPS, whitespace separated */
	char *name;
{
	FILE *f;
	static char buf[65536];
	char *tok[8192], *p;
	int n, c, len;

	if ((f = fopen(name, "r")) == NULL) { perror(name); exit(2); }
	len = 0;
	while ((c = getc(f)) != EOF && len < (int) sizeof buf - 1) {
		if (c == '#') { while ((c = getc(f)) != EOF && c != '\n') ; }
		buf[len++] = (char) c;
	}
	fclose(f);
	buf[len] = 0;
	n = 0;
	for (p = strtok(buf, " \t\n\r"); p != NULL && n < 8192; p = strtok(NULL, " \t\n\r"))
		tok[n++] = p;
	io(n, tok);
}

/* cg6vec io  w OFF VAL | r OFF | i | g | l | f X Y W H V | d X Y W H V | @FILE ... */
void io(argc, argv)
	int argc;
	char **argv;
{
	int i, off, n, x, y, c, b[4];
	u32 v, w;

	for (i = 0; i < argc; i++) {
		switch (argv[i][0]) {
		case '@':
			iofile(argv[i] + 1);
			break;
		case 'f':
			i = iobox(argv, i, argc, b);
			v = hexv(argv[i]) & 0xFF;
			w = v | v << 8; w |= w << 16;
			for (y = b[1]; y < b[1] + b[3]; y++)
				for (x = b[0]; x < b[0] + b[2]; x += 4) *pixw(x, y) = w;
			printf("f %d %d %d %d %02x\n", b[0], b[1], b[2], b[3], (int) v);
			break;
		case 'd':                          /* runs of equal pixels unlike V: p Y X0 X1 VAL */
			i = iobox(argv, i, argc, b);
			v = hexv(argv[i]) & 0xFF;
			n = 0;
			for (y = b[1]; y < b[1] + b[3]; y++) {
				off = -1; w = 0;           /* off: start of the run, w: its value */
				for (x = b[0]; x <= b[0] + b[2]; x++) {
					c = x < b[0] + b[2] ? (int) ((*pixw(x & ~3, y) >> (24 - 8 * (x & 3))) & 0xFF) : -1;
					if (off >= 0 && c != (int) w) {
						printf("p %d %d %d %02x\n", y, off, x - 1, (int) w);
						off = -1;
					}
					if (off < 0 && c >= 0 && c != (int) v) { off = x; w = (u32) c; n++; }
				}
			}
			printf("d %d %d %d %d %02x: %d runs\n", b[0], b[1], b[2], b[3], (int) v, n);
			break;
		case 'w':
			if (i + 2 >= argc) { fprintf(stderr, "cg6vec: w OFF VAL\n"); exit(2); }
			off = (int) hexv(argv[i + 1]); v = hexv(argv[i + 2]); i += 2;
			wr(off, v);
			printf("w %04x %08x\n", off, v);
			break;
		case 'r':
			if (i + 1 >= argc) { fprintf(stderr, "cg6vec: r OFF\n"); exit(2); }
			off = (int) hexv(argv[++i]);
			printf("r %04x %08x\n", off, rd(off));
			break;
		case 'i':
			for (n = 0; (rd(STATUS) & S_BUSY) && n < LIMIT; n++) ;
			printf("i %d%s\n", n, n >= LIMIT ? " timeout" : "");
			break;
		case 'g':
		case 'l':
			off = argv[i][0] == 'g' ? DRAW : BLIT;
			n = 0;
			do { v = rd(off); n++; } while ((int) v < 0 && (v & S_FULL) && n < LIMIT);
			printf("%c %08x after %d\n", argv[i][0], v, n);
			break;
		default:
			fprintf(stderr, "cg6vec: io: w OFF VAL, r OFF, i, g, l, f X Y W H V, d X Y W H V or @FILE\n");
			exit(2);
		}
	}
}

/* ------------------------------------------------------------------ main */
int atoi();

int range(p, lo, hi)                       /* "N" or "N-M" */
	char *p;
	int *lo, *hi;
{
	char *q;

	*lo = *hi = atoi(p);
	for (q = p; *q; q++) if (*q == '-' && q != p) { *hi = atoi(q + 1); break; }
	return *hi >= *lo;
}

void usage()
{
	fprintf(stderr, "usage: cg6vec [-f] [-s] [-d dev] info | list | io OPS... | run SUITE [SEED [N [FIRST]]] |\n");
	fprintf(stderr, "              raw SUITE SEED IDX|N-M... | gen SUITE SEED [N [FIRST]]\n");
	exit(2);
}

main(argc, argv)
	int argc;
	char **argv;
{
	char *dev, *cmd;
	struct suite *s, *one;
	u32 seed;
	int n, first, i, all;

	dev = "/dev/cgsix0";
	suites[0].n = nregs();
	argv++; argc--;
	while (argc > 0 && argv[0][0] == '-') {
		if (strcmp(argv[0], "-f") == 0) fake = 1;
		else if (strcmp(argv[0], "-s") == 0) sparse = 1;
		else if (strcmp(argv[0], "-d") == 0 && argc > 1) { dev = argv[1]; argv++; argc--; }
		else usage();
		argv++; argc--;
	}
	if (argc < 1) usage();
	cmd = argv[0];
	crcinit();
	if (strcmp(cmd, "list") == 0) {
		for (s = suites; s->name; s++) printf("%-6s %5d\n", s->name, s->n);
		exit(0);
	}
	if (strcmp(cmd, "info") == 0) { opencard(dev); info(); exit(0); }
	if (strcmp(cmd, "io") == 0) { opencard(dev); io(argc - 1, argv + 1); exit(0); }
	if (argc < 2) usage();
	all = strcmp(argv[1], "all") == 0;
	one = all ? 0 : findsuite(argv[1]);
	if (!all && !one) { fprintf(stderr, "cg6vec: no suite %s\n", argv[1]); exit(2); }
	seed = argc > 2 ? (u32) atoi(argv[2]) : 1;

	if (strcmp(cmd, "gen") == 0) {
		for (s = suites; s->name; s++) {
			if (!all && s != one) continue;
			n = argc > 3 ? atoi(argv[3]) : s->n;
			first = argc > 4 ? atoi(argv[4]) : 0;
			printf("# cg6vec %d %s %u %d %d\n", VERSION, s->name, seed, first, n);
			for (i = first; i < first + n; i++) gentext(s, seed, i);
			printf("# end %s\n", s->name);
		}
		exit(0);
	}
	if (strcmp(cmd, "run") != 0 && strcmp(cmd, "raw") != 0) usage();
	rawmode = strcmp(cmd, "raw") == 0;
	if (rawmode && (all || argc < 4)) usage();
	opencard(dev);
	save();
	signal(SIGINT, onint);
	if (signal(SIGHUP, SIG_IGN) != SIG_IGN) signal(SIGHUP, onint);   /* unless under nohup */
	signal(SIGTERM, onint);
	for (s = suites; s->name; s++) {
		if (!all && s != one) continue;
		timeouts = 0;
		if (rawmode) {
			printf("# cg6vec %d %s %u raw\n", VERSION, s->name, seed);
			for (i = 3; i < argc; i++) {
				if (!range(argv[i], &first, &n)) usage();
				for (; first <= n; first++) runtest(s, seed, first);
			}
		} else {
			n = argc > 3 ? atoi(argv[3]) : s->n;
			first = argc > 4 ? atoi(argv[4]) : 0;
			printf("# cg6vec %d %s %u %d %d\n", VERSION, s->name, seed, first, n);
			for (i = first; i < first + n; i++) runtest(s, seed, i);
		}
		printf("# end %s timeouts %d\n", s->name, timeouts);
		fflush(stdout);
	}
	restore();
	exit(0);
}
