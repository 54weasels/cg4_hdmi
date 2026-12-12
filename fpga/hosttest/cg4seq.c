/*
 * cg4seq.c - run 68020 access patterns (cg4ops.s) on the cgfour frame buffer and on RAM,
 * and compare. cg4test.c checks single accesses from C. This one checks what console and
 * window system code does: bit-field instructions, read-modify-write instructions at any
 * alignment, back-to-back write, read and copy loops, and movem bursts.
 *
 * Each case fills a 128-byte window with the same random data in RAM and in the frame
 * buffer, runs one routine on both, and compares every byte, plus the result of routines
 * that read. A RAM-against-RAM pass runs first and must report 0 (checks the harness).
 *
 * Build (SunOS 4.1, no -O):   cc -o cg4seq cg4seq.c cg4ops.s
 * Run as root:                ./cg4seq [device]
 * The windows are off-screen and restored afterwards.
 */
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/mman.h>

#ifndef __STDC__
#define volatile
#endif

#define MAPLEN  0x140000
#define WIN     128                     /* bytes compared around each case */
#define AT      32                      /* where a routine's pointer starts in the window */
#define NL      (WIN / 4)

typedef volatile unsigned char *bp;
typedef volatile unsigned long *lp;

extern int bf_chg(), bf_set(), bf_clr(), bf_ins(), bf_ext();
extern int eor_l(), or_l(), and_l(), add_l(), not_l(), eor_w(), or_w(), not_w(), eor_b(), not_b();
extern int wr_l(), wr_w(), wr_b(), clr_l(), xl_loop(), xw_loop(), xb_loop();
extern int cp_l(), cp_w(), cp_b(), mm_cp(), cu_chg(), cu_ins(), rd_sum();

#define K_BF    0       /* fn(p, off, width, val)              */
#define K_RMW   1       /* fn(p + k, val)                      */
#define K_WR    2       /* fn(p + k, n, val, step)             */
#define K_CP    3       /* fn(p + ks, p + 40 + kd, n)          */
#define K_CU    4       /* fn(p, off, width, rows, stride, val) */
#define K_SUM   5       /* fn(p + k, n)                        */

struct op {
	char *name;
	int (*fn)();
	int kind, size, ret;            /* size: bytes per element; ret: result is compared */
	int cases, fails, shown;
} ops[] = {
	{ "bfchg",       bf_chg, K_BF,  0, 0 },
	{ "bfset",       bf_set, K_BF,  0, 0 },
	{ "bfclr",       bf_clr, K_BF,  0, 0 },
	{ "bfins",       bf_ins, K_BF,  0, 0 },
	{ "bfextu",      bf_ext, K_BF,  0, 1 },
	{ "eorl d,(a)",  eor_l,  K_RMW, 4, 0 },
	{ "orl d,(a)",   or_l,   K_RMW, 4, 0 },
	{ "andl d,(a)",  and_l,  K_RMW, 4, 0 },
	{ "addl d,(a)",  add_l,  K_RMW, 4, 0 },
	{ "notl (a)",    not_l,  K_RMW, 4, 0 },
	{ "eorw d,(a)",  eor_w,  K_RMW, 2, 0 },
	{ "orw d,(a)",   or_w,   K_RMW, 2, 0 },
	{ "notw (a)",    not_w,  K_RMW, 2, 0 },
	{ "eorb d,(a)",  eor_b,  K_RMW, 1, 0 },
	{ "notb (a)",    not_b,  K_RMW, 1, 0 },
	{ "movl d,(a)+", wr_l,   K_WR,  4, 0 },
	{ "movw d,(a)+", wr_w,   K_WR,  2, 0 },
	{ "movb d,(a)+", wr_b,   K_WR,  1, 0 },
	{ "clrl (a)+",   clr_l,  K_WR,  4, 0 },
	{ "eorl d,(a)+", xl_loop, K_WR, 4, 0 },
	{ "eorw d,(a)+", xw_loop, K_WR, 2, 0 },
	{ "eorb d,(a)+", xb_loop, K_WR, 1, 0 },
	{ "movl (a)+,(a)+", cp_l, K_CP, 4, 0 },
	{ "movw (a)+,(a)+", cp_w, K_CP, 2, 0 },
	{ "movb (a)+,(a)+", cp_b, K_CP, 1, 0 },
	{ "moveml 8 longs", mm_cp, K_CP, 0, 0 },
	{ "bfchg rows",  cu_chg, K_CU,  0, 0 },
	{ "bfins rows",  cu_ins, K_CU,  0, 0 },
	{ "movl (a)+ sum", rd_sum, K_SUM, 4, 1 },
};
#define NOPS    (sizeof ops / sizeof ops[0])

static unsigned long ram[NL], ram2[NL], init[NL], snap[NL], save[NL];
static int errs;
static unsigned long seed = 4711;

static unsigned long
rnd()
{
	seed = seed * 1103515245 + 12345;
	return (seed >> 8) & 0xffff;
}

static unsigned long
rnd32()
{
	return rnd() << 16 ^ rnd();
}

static unsigned long
call(o, b, x)
	struct op *o; bp b; long *x;
{
	switch (o->kind) {
	case K_BF:  return (*o->fn)(b + AT, x[0], x[1], x[2]);
	case K_RMW: return (*o->fn)(b + AT + x[0], x[1]);
	case K_WR:  return (*o->fn)(b + AT + x[0], x[1], x[2], x[3]);
	case K_CP:  return (*o->fn)(b + AT + x[0], b + AT + 40 + x[1], x[2]);
	case K_CU:  return (*o->fn)(b + AT, x[0], x[1], x[2], x[3], x[4]);
	case K_SUM: return (*o->fn)(b + AT + x[0], x[1]);
	}
	return 0;
}

/* one case: same start data in RAM and at fb, run the routine on both, compare */
static void
one(o, fb, x)
	struct op *o; bp fb; long *x;
{
	unsigned long rr, rf;
	unsigned char *e, *g;
	int i, n, bad = 0;

	for (i = 0; i < NL; i++) init[i] = rnd32();
	for (i = 0; i < NL; i++) ram[i] = init[i];
	for (i = 0; i < NL; i++) ((lp) fb)[i] = init[i];
	rr = call(o, (bp) ram, x);
	rf = call(o, fb, x);
	for (i = 0; i < NL; i++) snap[i] = ((lp) fb)[i];
	e = (unsigned char *) ram; g = (unsigned char *) snap;
	for (i = 0; i < WIN; i++) if (e[i] != g[i]) bad = 1;
	if (o->ret && rr != rf) bad = 1;
	o->cases++;
	if (!bad) return;
	errs++; o->fails++;
	if (o->shown++ >= 4) return;
	printf("  %s  args", o->name);
	for (i = 0; i < 5; i++) printf(" %ld", x[i]);
	if (o->ret) printf("  result expect %08lx got %08lx", rr, rf);
	printf("\n    byte (window+): expect/got:");
	for (i = n = 0; i < WIN; i++)
		if (e[i] != g[i] && n++ < 12)
			printf(" +%d:%02x/%02x", i, e[i], g[i]);
	if (n > 12) printf(" ... (%d bytes)", n);
	printf("\n");
}

/* parameters for case number c of op o; c < 0 picks random ones. returns 0 past the last */
static int
params(o, c, x)
	struct op *o; int c; long *x;
{
	int r = c < 0;
	long n;

	x[0] = x[1] = x[2] = x[3] = x[4] = 0;
	switch (o->kind) {
	case K_BF:                      /* off 0..39 x width 1..32 */
		if (r) c = rnd() % 1280;
		if (c >= 1280) return 0;
		x[0] = c / 32; x[1] = c % 32 + 1; x[2] = rnd32();
		return 1;
	case K_RMW:                     /* byte offset 0..7, 4 values each */
		if (r) c = rnd() % 32;
		if (c >= 32) return 0;
		x[0] = c % 8; x[1] = rnd32();
		return 1;
	case K_WR:                      /* offset 0..3 x count 1..16 */
		if (r) c = rnd() % 64;
		if (c >= 64) return 0;
		x[0] = c % 4; x[1] = c / 4 + 1; x[2] = rnd32(); x[3] = rnd32();
		return 1;
	case K_CP:                      /* src offset 0..3 x dst offset 0..3 x count 1..8 */
		if (r) c = rnd() % 128;
		if (c >= 128) return 0;
		x[0] = c % 4; x[1] = c / 4 % 4; n = c / 16 + 1;
		x[2] = o->size == 4 ? n : o->size == 2 ? 2 * n : 4 * n;
		return 1;
	case K_CU:                      /* off 0..23 x width 1,4,8,12,16,24,32 x stride 16..19 */
		if (r) c = rnd() % 672;
		if (c >= 672) return 0;
		{ static int w[7] = { 1, 4, 8, 12, 16, 24, 32 };
		  x[0] = c % 24; x[1] = w[c / 24 % 7]; }
		x[2] = 4; x[3] = 16 + c / 168; x[4] = rnd32();
		return 1;
	case K_SUM:                     /* offset 0..3 x count 1..16 */
		if (r) c = rnd() % 64;
		if (c >= 64) return 0;
		x[0] = c % 4; x[1] = c / 4 + 1;
		return 1;
	}
	return 0;
}

static void
region(fb, name)
	bp fb; char *name;
{
	long x[5];
	int i, c, e0 = errs;

	for (i = 0; i < NL; i++) save[i] = ((lp) fb)[i];
	for (i = 0; i < NOPS; i++) ops[i].cases = ops[i].fails = ops[i].shown = 0;
	printf("%s\n", name);
	for (i = 0; i < NOPS; i++)
		for (c = 0; params(&ops[i], c, x); c++)
			one(&ops[i], fb, x);
	for (c = 0; c < 20000; c++) {       /* random mix */
		i = rnd() % NOPS;
		params(&ops[i], -1, x);
		one(&ops[i], fb, x);
	}
	for (i = 0; i < NOPS; i++)
		if (ops[i].fails)
			printf("  %-16s %5d of %5d cases failed\n", ops[i].name, ops[i].fails, ops[i].cases);
	for (i = 0; i < NL; i++) ((lp) fb)[i] = save[i];
	printf("  %s\n", errs == e0 ? "OK" : "FAILURES");
}

main(argc, argv)
	int argc; char **argv;
{
	char *dev = "/dev/cgfour0", *base;
	int fd, maplen, pg;

	if (argc > 1) dev = argv[1];
	region((bp) ram2, "RAM against RAM (checks this program, must be OK)");
	if ((fd = open(dev, O_RDWR)) < 0) { perror(dev); exit(1); }
	pg = getpagesize();
	base = (char *) -1;
	for (maplen = MAPLEN; maplen > 0 && base == (char *) -1; maplen -= pg)
		base = (char *) mmap((caddr_t) 0, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) 0);
	if (base == (char *) -1) { perror("mmap"); exit(1); }
	maplen += pg;
	printf("mapped 0x%x bytes\n", maplen);
	region((bp) (base + 0x1fb00), "overlay +0x1fb00");
	region((bp) (base + 0x3fb00), "enable +0x3fb00");
	region((bp) (base + maplen - 0x200), "colour, end of mapping - 0x200");
	printf("%d failing cases\n", errs);
	exit(errs != 0);
}
