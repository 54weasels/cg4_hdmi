/*
 * tectime.c - how fast a GX's TEC is, and what the host sees while it works.
 *
 * Each case does the same thing N times back to back (a vertex, a register write or a STATUS
 * read) and times the loop with gettimeofday; the best of 3 runs is printed as ns per
 * iteration. Cases marked "+st" read STATUS after every vertex and count the values seen, to
 * tell whether the card answers while its TEC works (BUSY or FULL set) or holds the read until
 * it is done, as the CG6 board does. "poll" spins on STATUS BUSY after every vertex.
 *
 * Built for the real GX in the SPARCstation (the reference); on the CG6 board in a 3/60 the
 * heavy cases would be held past the 3/60's 3.2 us bus timeout.
 *
 * SunOS 4.1, K&R cc, no -O:   cc -o tectime tectime.c
 * Run from a serial login with no window system:   ./tectime [N]     (N default 100000)
 * It changes the TEC's MV, CLIP and VDC and the FBC's MISC (all restored, ^C included),
 * DATA16..31 and DATA40..45 (left), and the FBC's point registers (autoload).
 */
#include <stdio.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/mman.h>
#include <sys/time.h>

#ifndef __STDC__
#define volatile                           /* SunOS 4 cc: no volatile; without -O it still
                                              does every access */
#endif

typedef unsigned int u32;
typedef volatile unsigned int *rp;

#define VBASE    0x70000000                /* /dev/cgsix0 mmap offset of the FBC; TEC at +0x1000 */
#define MISC     0x004
#define STATUS   0x010
#define TMV      0x1000
#define TCLIP    0x1004
#define TVDC     0x1008
#define TCMD1    0x1010                    /* COMMAND1 */
#define TDATA(i) (0x1100 + 4 * (i))
#define TVX(kind, t, rel, c) (0x1800 + 0x200 * (kind) + 0x40 * (t) + 0x10 * (rel) + 4 * (c))
                                           /* kind 0 integer, 2 float; t 0 point; c 0 x .. 3 w */
#define S_BUSY   0x10000000
#define VT_FLT   0x4000

#define FX       0x42C80000                /* 100.0 */
#define FY       0x42480000                /* 50.0 */
#define FZ       0x40000000                /* 2.0 */
#define FW       0x3F800000                /* 1.0 */
#define PLIM     100000                    /* polls of BUSY before giving up on one vertex */

/* MV: divide 15, rows 10 (0: 3, 1: 4), columns-1 9:8, matrix at DATA16 */
#define M32      0x0110
#define M44      0x0710
#define MDIV     0x8000
/* VDC: on 12, z too 8, coefficients at DATA40 */
#define VDCON    0x1128
#define CLIPON   0x01030303

#define OP_RD    0                         /* read STATUS */
#define OP_WD    1                         /* write DATA60 */
#define OP_X     2                         /* write x */
#define OP_YX    3                         /* write y, x */
#define OP_ZWYX  4                         /* write z, w, y, x */
#define OP_XS    5                         /* write x, read STATUS */
#define OP_XP    6                         /* write x, poll STATUS until not BUSY */
#define OP_CMD   7                         /* write COMMAND1 */

struct tcase {
	char *name;
	int mv, vdc, clip, kind, op;
	u32 cmd;                               /* OP_CMD: the COMMAND word */
};

struct tcase cases[] = {
	{ "read STATUS",                   M32, 0, 0, 2, OP_RD },
	{ "write DATA60",                  M32, 0, 0, 2, OP_WD },
	{ "3x2 int x",                     M32, 0, 0, 0, OP_X },
	{ "3x2 float x",                   M32, 0, 0, 2, OP_X },
	{ "3x2 float y,x",                 M32, 0, 0, 2, OP_YX },
	{ "4x4 x",                         M44, 0, 0, 2, OP_X },
	{ "4x4 clip x",                    M44, 0, CLIPON, 2, OP_X },
	{ "4x4 VDC x",                     M44, VDCON, 0, 2, OP_X },
	{ "4x4 div VDC clip x",            M44 | MDIV, VDCON, CLIPON, 2, OP_X },
	{ "4x4 div VDC clip z,w,y,x",      M44 | MDIV, VDCON, CLIPON, 2, OP_ZWYX },
	{ "3x2 x +st",                     M32, 0, 0, 2, OP_XS },
	{ "4x4 div VDC clip x +st",        M44 | MDIV, VDCON, CLIPON, 2, OP_XS },
	{ "4x4 div VDC clip x poll",       M44 | MDIV, VDCON, CLIPON, 2, OP_XP },
	/* C (1xn) = A (1xm) B (mxn): m-1 31:30, n-1 29:28, A 23:16 (DATA40), B 15:8 (DATA16), C 7:0 (DATA48) */
	{ "COMMAND1 1x1",                  M32, 0, 0, 2, OP_CMD, 0x00281030 },
	{ "COMMAND1 4x4",                  M32, 0, 0, 2, OP_CMD, 0xF0281030 },
	{ 0 }
};

static u32 fv[] = { 0x3F800000, 0x3F000000, 0x3E800000, 0x3F400000 };   /* 1 .5 .25 .75 */

char *fbcb;
u32 s_misc, s_mv, s_clip, s_vdc;
int saved;

#define NSV 8                              /* distinct STATUS values counted */
u32 sv[NSV];
long sn[NSV], sother, polls, gaveup;

rp reg(off)
	int off;
{
	return (rp) (fbcb + off);
}

void restore()
{
	if (!saved) return;
	*reg(TMV) = s_mv; *reg(TCLIP) = s_clip; *reg(TVDC) = s_vdc; *reg(MISC) = s_misc;
}

void onint(sig)
	int sig;
{
	restore();
	printf("interrupted: TEC MV, CLIP, VDC and MISC restored\n");
	exit(1);
}

void tally(s)
	u32 s;
{
	int k;

	for (k = 0; k < NSV; k++) {
		if (sn[k] && sv[k] == s) { sn[k]++; return; }
		if (!sn[k]) { sv[k] = s; sn[k] = 1; return; }
	}
	sother++;
}

void setup(c)
	struct tcase *c;
{
	int k;

	*reg(TVDC) = VT_FLT;
	for (k = 0; k < 16; k++) *reg(TDATA(16 + k)) = fv[k & 3];
	for (k = 0; k < 6; k++) *reg(TDATA(40 + k)) = fv[k & 3];
	*reg(TMV) = (u32) c->mv;
	*reg(TCLIP) = (u32) c->clip;
	*reg(TVDC) = (u32) (VT_FLT | c->vdc);
	*reg(STATUS) = 0;
}

long run(c, n)                             /* microseconds for n iterations */
	struct tcase *c;
	int n;
{
	struct timeval t0, t1;
	register rp px, py, pz, pw, ps, pd, pc;
	register int i, p;
	register u32 s, x;

	px = reg(TVX(c->kind, 0, 0, 0));
	py = reg(TVX(c->kind, 0, 0, 1));
	pz = reg(TVX(c->kind, 0, 0, 2));
	pw = reg(TVX(c->kind, 0, 0, 3));
	ps = reg(STATUS);
	pd = reg(TDATA(60));
	pc = reg(TCMD1);
	x = c->kind == 2 ? (u32) FX : (u32) 100;
	setup(c);
	gettimeofday(&t0, (struct timezone *) 0);
	switch (c->op) {
	case OP_RD:
		for (i = n; i > 0; i--) s = *ps;
		break;
	case OP_WD:
		for (i = n; i > 0; i--) *pd = (u32) FW;
		break;
	case OP_X:
		for (i = n; i > 0; i--) *px = x;
		break;
	case OP_YX:
		for (i = n; i > 0; i--) { *py = (u32) FY; *px = x; }
		break;
	case OP_ZWYX:
		for (i = n; i > 0; i--) { *pz = (u32) FZ; *pw = (u32) FW; *py = (u32) FY; *px = x; }
		break;
	case OP_XS:
		for (i = n; i > 0; i--) { *px = x; s = *ps; tally(s); }
		break;
	case OP_CMD:
		for (i = n; i > 0; i--) *pc = c->cmd;
		break;
	case OP_XP:
		for (i = n; i > 0; i--) {
			*px = x;
			for (p = 0; (*ps & S_BUSY) && p < PLIM; p++) ;
			polls += p;
			if (p >= PLIM) gaveup++;
		}
		break;
	}
	gettimeofday(&t1, (struct timezone *) 0);
	return (t1.tv_sec - t0.tv_sec) * 1000000L + (t1.tv_usec - t0.tv_usec);
}

main(argc, argv)
	int argc;
	char **argv;
{
	struct tcase *c;
	struct timeval a, b;
	long us, best, step;
	int n, fd, k, r;

	n = argc > 1 ? atoi(argv[1]) : 100000;
	if (n < 1) n = 100000;
	if ((fd = open("/dev/cgsix0", O_RDWR)) < 0) { perror("/dev/cgsix0"); exit(1); }
	fbcb = (char *) mmap((caddr_t) 0, 0x2000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) VBASE);
	if (fbcb == (char *) -1) { perror("mmap"); exit(1); }

	step = 1000000L;                       /* the clock's step: the smallest change seen */
	for (k = 0; k < 20; k++) {
		gettimeofday(&a, (struct timezone *) 0);
		do gettimeofday(&b, (struct timezone *) 0);
		while (b.tv_sec == a.tv_sec && b.tv_usec == a.tv_usec);
		us = (b.tv_sec - a.tv_sec) * 1000000L + (b.tv_usec - a.tv_usec);
		if (us < step) step = us;
	}

	s_misc = *reg(MISC); s_mv = *reg(TMV); s_clip = *reg(TCLIP); s_vdc = *reg(TVDC);
	saved = 1;
	signal(SIGINT, onint);
	printf("tectime: N %d, best of 3, gettimeofday step %ld us\n", n, step);
	printf("%-28s %9s   %s\n", "case", "ns/iter", "STATUS seen (value x count)");
	for (c = cases; c->name; c++) {
		best = -1;
		for (k = 0; k < NSV; k++) sn[k] = 0;
		sother = polls = gaveup = 0;
		for (r = 0; r < 3; r++) {
			us = run(c, n);
			if (best < 0 || us < best) best = us;
		}
		printf("%-28s %9.0f  ", c->name, (double) best * 1000.0 / n);
		if (c->op == OP_XS) {
			for (k = 0; k < NSV && sn[k]; k++) printf(" %08x x %ld", sv[k], sn[k]);
			if (sother) printf(" others x %ld", sother);
		}
		if (c->op == OP_XP) printf(" %.2f BUSY polls/vertex, %ld gave up", (double) polls / (3.0 * n), gaveup);
		printf("  end %08x\n", *reg(STATUS));
		fflush(stdout);
	}
	restore();
	exit(0);
}
