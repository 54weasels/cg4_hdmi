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
 *   cg6vec -n raw ...                         no dumps printed: values read only (same checksums)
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
 * and illegal MISC encodings. The TEC suites (tdata .. tauto) use every TEC register, the
 * COMMANDs and the illegal VDC types included; the first ten suites leave the TEC alone. Draws are started the way libpixrect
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
	s_clip(), s_queue(), s_tdata(), s_tmul(), s_tdot(), s_tmv(), s_tclip(), s_tauto();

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
	{ "tdata",  11, 1500, s_tdata },       /* the TEC: data types, internal format */
	{ "tmul",   12, 2000, s_tmul },        /* one product */
	{ "tdot",   13, 1500, s_tdot },        /* COMMAND1..4 */
	{ "tmv",    14, 1500, s_tmv },         /* the vertex pipeline */
	{ "tclip",  15, 800,  s_tclip },       /* CLIPCHECK */
	{ "tauto",  16, 800,  s_tauto },       /* autoload into the FBC, drawn */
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

/* ------------------------------------------------------------------ TEC suites */
/*
 * A TEC data register is 36 bits: a 32-bit signed mantissa M and a 4-bit exponent E, the
 * value M x 2^-24 x 256^(E-8) (Priem and Malachowsky, US5038309). VDC type 4 (INTRNL0) reads
 * M; type 5 (INTRNL1) reads M[31:4] and E in the low nibble. The suites read every result
 * both ways, so a raw run gives each internal result exactly: what the TEC's conversions,
 * multiplies and sums do is fitted from that, not guessed.
 *
 * One random draw per statement here too (see s_queue).
 */
#define TCMD(k)  (0x1010 + 4 * (k))        /* COMMAND1..4, k = 0..3 */
#define TVX(kind, t, rel, c) (0x1800 + 0x200 * (kind) + 0x40 * (t) + 0x10 * (rel) + 4 * (c))
                                           /* kind 0 integer, 1 fixed, 2 float; c 0 x .. 3 w */
#define VT_INT   0x0000                    /* VDC data types */
#define VT_FIX   0x2000
#define VT_FLT   0x4000
#define VT_IN0   0x8000
#define VT_IN1   0xA000
#define FONE     0x3F800000                /* 1.0 */
#define ALL      0xFFFFFFFF

void tecpro()                              /* a known TEC: no matrices, no clip, no exception */
{
	I();
	W(TMV, (u32) 0); W(TCLIP, (u32) 0); W(TVDC, (u32) 0);
	W(STATUS, (u32) 0);
}

u32 sext(v, k)                             /* v's low 32-k bits, sign-extended */
	u32 v;
	int k;
{
	if (k <= 0) return v;
	return (u32) ((int) (v << k) >> k);
}

u32 tint()                                 /* an integer of any size, and the edges */
{
	u32 v;
	int r, k;

	r = rn(100);
	v = rnd();
	k = rn(32);
	if (r < 70) return sext(v, k);
	if (r < 88) {                          /* a power of two, or next to one */
		v = (u32) 1 << k;
		r = rn(5);
		if (r == 1) v = v - 1;
		else if (r == 2) v = v + 1;
		else if (r == 3) v = 0 - v;
		else if (r == 4) v = 0 - v - 1;
		return v;
	}
	r = rn(6);
	return r == 0 ? (u32) 0 : r == 1 ? (u32) 1 : r == 2 ? (u32) ALL :
	       r == 3 ? (u32) 0x7FFFFFFF : r == 4 ? (u32) 0x80000000 : (u32) 0x80000001;
}

u32 tflt()                                 /* an IEEE single of any size: zero, denormal, inf, NaN */
{
	u32 s, e, m;
	int r;

	s = rnd() & 0x80000000;
	r = rn(100);
	if (r < 55) e = (u32) ri(127 - 20, 127 + 30);
	else if (r < 80) e = (u32) ri(127 - 90, 127 + 70);
	else if (r < 90) e = (u32) rn(256);
	else if (r < 95) e = 0;
	else e = 255;
	m = rnd() & 0x7FFFFF;
	r = rn(100);
	if (r < 15) m = 0;
	else if (r < 22) m = 0x7FFFFF;
	else if (r < 40) m &= ~(((u32) 1 << rn(23)) - 1);
	return s | e << 23 | m;
}

u32 tfltm()                                /* a float of the size matrices and points have */
{
	u32 s, e, m;
	int r;

	s = rnd() & 0x80000000;
	e = (u32) ri(127 - 12, 127 + 12);
	m = rnd() & 0x7FFFFF;
	r = rn(100);
	if (r < 20) m = 0;
	else if (r < 45) m &= ~(((u32) 1 << rn(23)) - 1);
	return s | e << 23 | m;
}

void traw(lo, hi, e0, e1)                  /* an internal value, E in e0..e1 */
	u32 *lo, *hi;
	int e0, e1;
{
	u32 m;
	int e, k, r;

	e = ri(e0, e1);
	m = rnd();
	k = rn(100);
	r = k < 50 ? 0 : k < 75 ? rn(8) : rn(32);   /* leading sign bits: mostly few */
	m = sext(m, r);
	k = rn(100);
	if (k < 4) m = 0;
	else if (k < 7) m = 0x80000000;
	else if (k < 10) m = 0x7FFFFFFF;
	else if (k < 13) m = (u32) 1 << rn(32);
	else if (k < 16) m = 0 - ((u32) 1 << rn(32));
	*lo = m;
	*hi = (m & ~(u32) 15) | (u32) e;
}

void twr(r, how, a, b)                     /* DATA r: how 0..2 a typed value a; 4 raw M = a, E = b */
	int r, how;
	u32 a, b;
{
	if (how == 4) { W(TVDC, (u32) VT_IN0); W(TDATA(r), a); W(TVDC, (u32) VT_IN1); W(TDATA(r), b); }
	else { W(TVDC, (u32) how << 13); W(TDATA(r), a); }
}

void trd(r)                                /* DATA r in full */
	int r;
{
	W(TVDC, (u32) VT_IN0); R(TDATA(r), (u32) ALL);
	W(TVDC, (u32) VT_IN1); R(TDATA(r), (u32) ALL);
}

void tval(r, cls)                          /* DATA r: a value of class cls (0..99) */
	int r, cls;
{
	u32 lo, hi, v;
	int k;

	if (cls < 40) { v = tfltm(); twr(r, 2, v, (u32) 0); return; }
	if (cls < 65) { traw(&lo, &hi, 6, 11); twr(r, 4, lo, hi); return; }
	if (cls < 85) {                        /* mixed: integer, fixed, float, raw */
		k = rn(4);
		if (k == 3) { traw(&lo, &hi, 6, 11); twr(r, 4, lo, hi); return; }
		if (k == 2) v = tfltm();
		else { v = rnd(); v = sext(v, ri(8, 30)); }
		twr(r, k, v, (u32) 0);
		return;
	}
	k = rn(2);
	if (k) { v = tflt(); twr(r, 2, v, (u32) 0); }
	else { traw(&lo, &hi, 0, 15); twr(r, 4, lo, hi); }
}

int ttype()                                /* an illegal VDC type: 3, 6 or 7 */
{
	int t;

	t = rn(3);
	return t == 0 ? 3 : t + 5;
}

/* tdata: each data type written and read back, raw and as every type */
void s_tdata(idx)
	int idx;
{
	int r, k, t, c, p;
	u32 v, lo, hi;

	tecpro();
	r = rn(64);
	k = rn(100);
	if (k < 16) { v = tint(); twr(r, 0, v, (u32) 0); }
	else if (k < 32) { v = tint(); twr(r, 1, v, (u32) 0); }
	else if (k < 56) { v = tflt(); twr(r, 2, v, (u32) 0); }
	else if (k < 70) { traw(&lo, &hi, 0, 15); twr(r, 4, lo, hi); }
	else if (k < 78) {                     /* halves that disagree, in either order */
		lo = rnd();
		hi = rnd();
		if (pct(50)) { W(TVDC, (u32) VT_IN0); W(TDATA(r), lo); W(TVDC, (u32) VT_IN1); W(TDATA(r), hi); }
		else { W(TVDC, (u32) VT_IN1); W(TDATA(r), hi); W(TVDC, (u32) VT_IN0); W(TDATA(r), lo); }
	} else if (k < 84) {                   /* one half over a known value */
		traw(&lo, &hi, 0, 15); twr(r, 4, lo, hi);
		v = rnd();
		t = pct(50) ? VT_IN0 : VT_IN1;
		W(TVDC, (u32) t); W(TDATA(r), v);
	} else if (k < 90) {                   /* a write in an illegal type */
		t = ttype();
		v = rnd();
		W(TVDC, (u32) t << 13); W(TDATA(r), v);
	} else {                               /* a vertex register: y, z or w into DATA01..03 */
		t = rn(3);
		p = rn(5);
		c = ri(1, 3);
		k = rn(2);
		v = t == 2 ? tflt() : tint();
		W(TVX(t, p, k, c), v);
		r = c;
	}
	R(TCLIP, (u32) ALL);                   /* did the write raise an exception */
	R(STATUS, (u32) SM);
	trd(r);
	for (t = 0; t < 3; t++) {              /* as an integer, fixed, float */
		W(TCLIP, (u32) 0);
		W(TVDC, (u32) t << 13); R(TDATA(r), (u32) ALL);
		R(TCLIP, (u32) ALL);
	}
	R(STATUS, (u32) SM);
	if (pct(15)) {                         /* a read in an illegal type */
		t = ttype();
		W(TVDC, (u32) t << 13); R(TDATA(r), (u32) ALL);
	}
	if (pct(10)) trd(r);                   /* reads change nothing */
}

/* tmul: one product, C = A x B (COMMAND1, m = n = 1) */
void s_tmul(idx)
	int idx;
{
	int a, b, c, k, t, r, cls;
	u32 lo, hi, cmd;

	tecpro();
	a = rn(64);
	b = rn(63);
	if (b >= a) b++;
	k = rn(100);
	c = k < 80 ? rn(64) : k < 90 ? a : b;
	for (t = 0; t < 2; t++) {
		r = t ? b : a;
		cls = rn(100);
		if (cls < 40) { traw(&lo, &hi, 5, 12); twr(r, 4, lo, hi); }
		else tval(r, cls);
	}
	if (c != a && c != b) { traw(&lo, &hi, 0, 15); twr(c, 4, lo, hi); }   /* C's old value */
	k = rn(100);
	t = k < 70 ? 2 : k < 80 ? 0 : k < 90 ? 1 : 4 + rn(2);   /* the type while it runs */
	W(TVDC, (u32) t << 13);
	W(TCLIP, (u32) 0);
	k = rn(2);                             /* I11: 1 or -1 */
	cmd = (u32) k << 27 | (u32) a << 16 | (u32) b << 8 | (u32) c;
	W(TCMD(0), cmd);
	trd(c);
	R(TCLIP, (u32) ALL);
	R(STATUS, (u32) SM);
	if (pct(10)) { k = rn(4); R(TCMD(k), (u32) ALL); }
}

int tuse[64];

int tspan(p, cnt, st, mark)                /* elements p, p+st, ..: any in use? mark them */
	int p, cnt, st, mark;
{
	int i, hit;

	hit = 0;
	for (i = 0; i < cnt; i++) {
		if (tuse[p + i * st]) hit = 1;
		if (mark) tuse[p + i * st] = 1;
	}
	return hit;
}

/* tdot: C (1 x n) = A (1 x m) . I . B (m x n) through COMMAND1..4 */
void s_tdot(idx)
	int idx;
{
	int k, st, m, n, sg, ap, bp, cp, i, tries, ovl, cls, t;
	u32 lo, hi, v, cmd;

	tecpro();
	k = rn(4);
	st = k + 1;                            /* A's and C's elements are st apart */
	m = ri(1, 4);
	n = ri(1, 4);
	sg = rn(16);
	ovl = pct(15);                         /* else A, B and C apart */
	for (tries = 0; ; tries++) {
		ap = rn(64 - (m - 1) * st);
		bp = rn(64 - m * n + 1);
		cp = rn(64 - (n - 1) * st);
		for (i = 0; i < 64; i++) tuse[i] = 0;
		i = tspan(ap, m, st, 1);
		i |= tspan(bp, m * n, 1, 1);
		i |= tspan(cp, n, st, 0);
		if (ovl || !i || tries >= 40) break;
	}
	cls = rn(100);
	if (cls < 12 && m >= 2) {              /* a sum that cancels: B ones, A x and nearly -x */
		v = tfltm();
		twr(ap, 2, v, (u32) 0);
		v ^= 0x80000000;
		k = rn(100);
		if (k < 70) { t = rn(12); v ^= (u32) 1 << t; }
		twr(ap + st, 2, v, (u32) 0);
		for (i = 2; i < m; i++) tval(ap + i * st, 0);
		for (i = 0; i < m * n; i++) twr(bp + i, 2, (u32) FONE, (u32) 0);
	} else {
		for (i = 0; i < m; i++) tval(ap + i * st, cls);
		for (i = 0; i < m * n; i++) tval(bp + i, cls);
	}
	for (i = 0; i < 64; i++) tuse[i] = 0;
	tspan(ap, m, st, 1);
	tspan(bp, m * n, 1, 1);
	for (i = 0; i < n; i++)                /* C's old values, where nothing else is */
		if (!tuse[cp + i * st]) { traw(&lo, &hi, 0, 15); twr(cp + i * st, 4, lo, hi); }
	k = rn(100);
	t = k < 80 ? 2 : rn(2);
	W(TVDC, (u32) t << 13);
	W(TCLIP, (u32) 0);
	cmd = (u32) (m - 1) << 30 | (u32) (n - 1) << 28 | (u32) sg << 24 | (u32) ap << 16 |
	      (u32) bp << 8 | (u32) cp;
	W(TCMD(st - 1), cmd);
	for (i = 0; i < n; i++) trd(cp + i * st);
	R(TCLIP, (u32) ALL);
	R(STATUS, (u32) SM);
}

u32 tcoord(kind, c)                        /* a vertex coordinate of a kind: c 0 x .. 3 w */
	int kind, c;
{
	u32 v;
	int k;

	k = rn(100);
	if (kind == 2) {
		if (c == 3 && k < 50) { v = FONE; k = rn(2); return k ? v : v ^ 0x80000000; }
		return k < 85 ? tfltm() : tflt();
	}
	if (k < 80) { v = (u32) ri(-3000, 3000); if (kind == 1) { v <<= 16; v |= rnd() & 0xFFFF; } }
	else v = tint();
	if (c == 3 && k < 40) { v = kind == 1 ? (u32) 0x10000 : (u32) 1; }
	return v;
}

/* tmv: the vertex pipeline: MV matrix, relative points, clip check, divide, VDC */
void s_tmv(idx)
	int idx;
{
	int i, j, h, z, dv, rows, cols, mp, vp, vk, vm, kind, t, rel, nv, r, k, e, cls, vn;
	u32 mv, vdc, clip, v, lo, hi;

	tecpro();
	i = rn(2); rows = i ? 4 : 3;
	j = rn(4); cols = j + 1;
	h = pct(30);
	z = pct(30);
	dv = pct(15);
	vm = pct(25);
	vk = rn(2);
	vn = vk ? 6 : 4;
	mp = ri(11, 64 - rows * cols);
	for (k = 0; k < 40; k++) {             /* the VDC matrix apart from MV's */
		vp = ri(11, 64 - vn);
		if (vp + vn <= mp || vp >= mp + rows * cols) break;
	}
	k = rn(100);
	clip = k < 50 ? (u32) 0 : rnd() & 0x01030303;
	for (r = 0; r < 11; r++) { traw(&lo, &hi, 6, 11); twr(r, 4, lo, hi); }   /* old values */
	cls = rn(100);
	for (k = 0; k < rows * cols; k++) {
		e = rn(100);
		if (cls < 55) {                    /* the kind of matrix software loads */
			if (e < 35) twr(mp + k, 2, (u32) 0, (u32) 0);
			else if (e < 55) { v = FONE; e = rn(2); twr(mp + k, 2, e ? v : v ^ 0x80000000, (u32) 0); }
			else tval(mp + k, 0);
		} else tval(mp + k, cls);
	}
	for (k = 0; k < vn; k++) tval(vp + k, 0);
	k = rn(100);
	t = k < 60 ? 2 : rn(2);
	mv = (u32) dv << 15 | (u32) h << 13 | (u32) z << 12 | (u32) i << 10 | (u32) j << 8 | (u32) mp;
	vdc = (u32) t << 13 | (u32) vm << 12 | (u32) vk << 8 | (u32) vp;
	W(TMV, mv); W(TVDC, vdc); W(TCLIP, clip);
	nv = ri(1, 2);
	for (; nv > 0; nv--) {
		kind = rn(3);
		t = rn(5);
		rel = pct(30);
		k = rn(100);
		if (k < 70) {                      /* as software does: z, w, then y, then x */
			if (pct(40)) { v = tcoord(kind, 2); W(TVX(kind, t, rel, 2), v); }
			if (pct(30)) { v = tcoord(kind, 3); W(TVX(kind, t, rel, 3), v); }
			v = tcoord(kind, 1); W(TVX(kind, t, rel, 1), v);
			v = tcoord(kind, 0); W(TVX(kind, t, rel, 0), v);
		} else if (k < 85) {               /* y z w in any order, x last */
			for (e = 0; e < 3; e++) {
				r = ri(1, 3);
				v = tcoord(kind, r); W(TVX(kind, t, rel, r), v);
			}
			v = tcoord(kind, 0); W(TVX(kind, t, rel, 0), v);
		} else if (k < 95) {               /* x first: it transforms what is there */
			v = tcoord(kind, 0); W(TVX(kind, t, rel, 0), v);
			v = tcoord(kind, 1); W(TVX(kind, t, rel, 1), v);
		} else { v = tcoord(kind, 0); W(TVX(kind, t, rel, 0), v); }
	}
	for (r = 0; r < 11; r++) trd(r);
	R(TCLIP, (u32) ALL);
	R(TMV, (u32) ALL);
	R(STATUS, (u32) SM);
}

/* tclip: CLIPCHECK as a register, and the clip check of points against the unit pyramid */
static u32 tcm[] = { 0xBF800000, 0x3F800000, 0, 0x3F7FFFFF, 0x3F800001, 0xBF7FFFFF, 0xBF800001,
                     0x3FC00000, 0xBFC00000, 0x3F000000, 0xBF000000, 0x40000000, 0xC0000000 };

void s_tclip(idx)
	int idx;
{
	int k, n, i, j, h, c;
	u32 v, w, clip;

	tecpro();
	if (idx < 300) {                       /* written and read back */
		v = rnd();
		k = rn(100);
		if (k < 60) v &= 0x81FFFFFF;
		W(TCLIP, v); R(TCLIP, (u32) ALL);
		R(STATUS, (u32) SM);
		v = rnd();
		W(TCLIP, v); R(TCLIP, (u32) ALL);
		return;
	}
	i = rn(2);                             /* rows */
	j = rn(4);                             /* columns - 1 */
	h = pct(60);
	k = rn(100);
	clip = k < 70 ? (u32) 0x01030303 : rnd() & 0x01FFFFFF;
	for (k = 0; k < 16; k++) {             /* the identity, at DATA16 (column by column) */
		n = rn(100);
		if (n < 85) twr(16 + k, 2, (k % (i ? 5 : 4)) == 0 ? (u32) FONE : (u32) 0, (u32) 0);
		else tval(16 + k, 0);
	}
	W(TMV, (u32) h << 13 | (u32) i << 10 | (u32) j << 8 | (u32) 16);
	W(TVDC, (u32) VT_FLT);
	W(TCLIP, clip);
	n = ri(1, 4);
	for (; n > 0; n--) {
		k = rn(13); w = tcm[k];
		if (pct(15)) w ^= 0x80000000;
		W(TVX(2, T_POINT, 0, 3), w);
		for (c = 2; c >= 0; c--) {
			k = rn(100);
			if (k < 70) { k = rn(13); v = tcm[k]; }
			else v = tfltm();
			W(TVX(2, T_POINT, 0, c), v);
		}
		R(TCLIP, (u32) ALL);
	}
	R(STATUS, (u32) SM);
	for (k = 4; k < 8; k++) trd(k);
}

/* tauto: vertices transformed and autoloaded into the FBC, then drawn */
void s_tauto(idx)
	int idx;
{
	struct at a;
	int j, k, n, i, kind, t, t0, rel, s, vm, p;
	u32 v, sc, fr;
	float f;

	randat(&a);
	if (pct(60)) a.rop = (a.rop & 0xFFFF0000) | 0xCCCC;
	prologue(&a, 1);
	W(TCLIP, (u32) 0);
	k = rn(100);
	j = k < 80 ? 1 : rn(4);                /* columns - 1: y and x autoloaded when j >= 1 */
	k = rn(100);                           /* scale: 1, 1/2, 2, -1 */
	s = k < 55 ? 0 : k < 70 ? 1 : k < 85 ? 2 : 3;
	sc = s == 0 ? (u32) FONE : s == 1 ? (u32) 0x3F000000 : s == 2 ? (u32) 0x40000000 : (u32) 0xBF800000;
	/* a 3-row matrix at DATA34 (as xnews's identity at 0x22): x' = s x + tx, y' = s y + ty */
	for (k = 0; k < 3 * (j + 1); k++) twr(34 + k, 2, (u32) 0, (u32) 0);
	twr(34, 2, sc, (u32) 0);
	if (j >= 1) twr(34 + 4, 2, sc, (u32) 0);
	k = rn(3);
	v = k == 0 ? (u32) CX : k == 1 ? (u32) CX << 16 : (u32) 0;
	twr(34 + 2, k == 2 ? 2 : k, k == 2 ? (u32) 0x440C0000 : v, (u32) 0);   /* 560.0 = CX */
	if (j >= 1) {
		k = rn(3);
		v = k == 0 ? (u32) CY : k == 1 ? (u32) CY << 16 : (u32) 0;
		twr(34 + 5, k == 2 ? 2 : k, k == 2 ? (u32) 0x43960000 : v, (u32) 0);   /* 300.0 = CY */
	}
	vm = 0;
	W(TMV, (u32) 0x4000 | (u32) j << 8 | (u32) 34);
	W(TVDC, (u32) VT_FLT | (u32) vm << 12);
	t0 = rn(4);                            /* point, line, triangle or quadrilateral */
	n = t0 == T_POINT ? ri(1, 3) : ri(2, 5);
	for (i = 0; i < n; i++) {
		kind = rn(3);
		t = i == 0 && t0 != T_POINT && pct(50) ? T_POINT : t0;
		rel = i > 0 && pct(25);
		for (k = 1; k >= 0; k--) {         /* y, then x */
			p = ri(-36, 36);
			fr = rnd() & 0xFFFF;
			if (rel) { p /= 3; }
			if (kind == 0) v = (u32) p;
			else if (kind == 1) v = (u32) p << 16 | fr;
			else { f = (float) p + (float) fr / 65536.0; v = *(u32 *) &f; }   /* exact */
			W(TVX(kind, t, rel, k), v);
		}
		if (t0 == T_LINE && i > 0) G((u32) SM);
		if (t0 == T_POINT) G((u32) SM);
	}
	if (t0 == T_TRI || t0 == T_QUAD) G((u32) SM);
	I();
	for (i = 0; i < 4; i++) { R(XR(i), (u32) ALL); R(YR(i), (u32) ALL); }
	R(MISC, (u32) MISCM);
	trd(4); trd(5);
	R(TCLIP, (u32) ALL);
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
int nodump;                                /* raw -n: no dumps printed (still checksummed) */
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
			if (rawmode && !nodump) printf(sparse ? "D %d %d %d %d s\n" : "D %d %d %d %d\n", o->a, o->b, o->w, o->h);
			for (y = o->b; y < o->b + o->h; y++) {
				for (x = o->a; x < o->a + o->w; x += 4) {
					v = *pixw(x, y);
					for (k = 24; k >= 0; k -= 8) {
						n = (int) (v >> k) & 0xFF;
						cbyte(n);
						if (nodump) ;
						else if (rawmode && !sparse) printf("%02x", n);
						else if (rawmode && n != (bgop == 'C' ? (int) (bgv & 0xFF) :
						                          hpix(x + 3 - k / 8, y, bgv)))
							printf("P %d %d %02x\n", x + 3 - k / 8, y, n);
					}
				}
				if (rawmode && !sparse && !nodump) printf("\n");
			}
			if (rawmode && sparse && !nodump) printf(".\n");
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
	fprintf(stderr, "usage: cg6vec [-f] [-s] [-n] [-d dev] info | list | io OPS... | run SUITE [SEED [N [FIRST]]] |\n");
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
		else if (strcmp(argv[0], "-n") == 0) nodump = 1;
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
