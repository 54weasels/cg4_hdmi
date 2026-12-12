/*
 * cg4test.c - byte-lane / access-size test for a cgfour (CG4-HDMI) frame buffer, run on the Sun.
 *
 * Every write size (byte, word, long) at every alignment, every read size at every alignment,
 * back-to-back partial writes with changing data, and a randomised stress loop. Each test is
 * checked byte by byte against plain memory semantics, which is all that software expects.
 *
 * Build (SunOS 4.1, bundled K&R cc, no -O):   cc -o cg4test cg4test.c
 * Run as root:                                 ./cg4test  [device]  [region offset ...]
 *
 * Default regions: the cgfour mmap layout is overlay (128K), enable (128K), then colour, which
 * SunOS only maps up to the page holding the last visible pixel (0x13E000 in all at 1152x900).
 * The mapping length is found by trying, and the test words sit past the visible area at the
 * end of each region. They are restored afterwards.
 */
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/mman.h>
#include <sys/ioctl.h>
#ifdef sun
#include <sun/fbio.h>
#endif

#ifndef __STDC__
#define volatile
#endif

#define MAPLEN  0x140000

typedef volatile unsigned char  *bp;
typedef volatile unsigned short *wp;
typedef volatile unsigned int   *lp;   /* 32 bits, on the Sun and on a 64-bit test host */

static unsigned char sh[16];            /* expected contents of the 16 test bytes */
static unsigned char v[4] = { 0xa1, 0xb2, 0xc3, 0xd4 };
static unsigned long pat[4] = { 0x11223344, 0x55667788, 0x99aabbcc, 0xddeeff00 };
static int errs, shown;
static unsigned long seed = 12345;
static int big = 1;                     /* host byte order: the Sun is big-endian */

/* put an n-byte value into b[] in host byte order */
static void
put(b, val, n)
	unsigned char *b; unsigned long val; int n;
{
	int i;

	for (i = 0; i < n; i++)
		b[big ? n - 1 - i : i] = val >> (8 * i);
}

static unsigned long
get(b, n)
	unsigned char *b; int n;
{
	unsigned long val = 0;
	int i;

	for (i = 0; i < n; i++)
		val |= (unsigned long) b[big ? n - 1 - i : i] << (8 * i);
	return val;
}

static unsigned long
rnd()
{
	seed = seed * 1103515245 + 12345;
	return (seed >> 8) & 0xffffff;
}

static void
fill(p)
	bp p;
{
	int i;

	for (i = 0; i < 4; i++) {
		((lp) p)[i] = pat[i];
		put(sh + 4*i, pat[i], 4);
	}
}

/* compare the 16 bytes (read back as 4 aligned longs) against sh[] */
static int
check(p, what, size, off, quiet)
	bp p; char *what; int size, off, quiet;
{
	unsigned char got[16];
	unsigned long w;
	int i, bad = 0;

	for (i = 0; i < 4; i++) {
		w = ((lp) p)[i];
		put(got + 4*i, w, 4);
	}
	for (i = 0; i < 16; i++)
		if (got[i] != sh[i])
			bad = 1;
	if (bad) {
		errs++;
		if (!quiet || shown < 12) {
			shown++;
			printf("  %s size %d at +%d\n    expect", what, size, off);
			for (i = 0; i < 16; i++) printf(" %02x", sh[i]);
			printf("\n    got   ");
			for (i = 0; i < 16; i++) printf(" %02x", got[i]);
			printf("\n          ");
			for (i = 0; i < 16; i++) printf(got[i] != sh[i] ? " ^^" : "   ");
			printf("\n");
		}
	}
	return bad;
}

static void
do_write(p, size, off, quiet)
	bp p; int size, off, quiet;
{
	unsigned long val = get(v, size);

	fill(p);
	if (check(p, "fill (aligned longs)", 4, 0, quiet))
		return;
	switch (size) {
	case 1: p[off] = val; break;
	case 2: *(wp) (p + off) = val; break;
	case 4: *(lp) (p + off) = val; break;
	}
	put(sh + off, val, size);
	check(p, "write", size, off, quiet);
}

static void
do_read(p, size, off)
	bp p; int size, off;
{
	unsigned long got, exp;

	fill(p);
	switch (size) {
	case 1: got = p[off]; break;
	case 2: got = *(wp) (p + off); break;
	default: got = *(lp) (p + off); break;
	}
	exp = get(sh + off, size);
	if (got != exp) {
		errs++;
		printf("  read size %d at +%d: expect %0*lx got %0*lx\n",
		       size, off, size * 2, exp, size * 2, got);
	}
}

static void
test_region(p, name)
	bp p; char *name;
{
	static int sizes[3] = { 1, 2, 4 };
	unsigned char save[16];
	int s, off, i, n, e0;

	for (i = 0; i < 16; i++) save[i] = p[i];
	printf("%s\n", name);
	e0 = errs;

	for (s = 0; s < 3; s++)                 /* every size at every alignment */
		for (off = 4; off < 8; off++)
			do_write(p, sizes[s], off, 0);
	for (s = 0; s < 3; s++)
		for (off = 4; off < 8; off++)
			do_read(p, sizes[s], off);

	fill(p);                                /* back-to-back writes, data changing */
	for (i = 0; i < 16; i++) { p[i] = 0x30 + i; sh[i] = 0x30 + i; }
	check(p, "16 consecutive byte writes", 1, 0, 0);
	fill(p);
	for (i = 0; i < 8; i++) { ((wp) p)[i] = 0x4040 + i * 0x0203; put(sh + 2*i, 0x4040L + i * 0x0203, 2); }
	check(p, "8 consecutive word writes", 2, 0, 0);
	fill(p);
	for (i = 0; i < 7; i++) { *(wp) (p + 1 + 2*i) = 0x6060 + i * 0x0305; put(sh + 1 + 2*i, 0x6060L + i * 0x0305, 2); }
	check(p, "7 consecutive odd-address word writes", 2, 1, 0);
	fill(p);                                /* read-modify-write, as text drawing does */
	for (i = 0; i < 16; i++) { p[i] |= 0x80; sh[i] |= 0x80; }
	check(p, "16 byte read-modify-writes", 1, 0, 0);

	shown = 0;                              /* random stress: size, offset, data */
	n = errs;
	for (i = 0; i < 20000; i++) {
		unsigned long r = rnd();
		v[0] = r; v[1] = r >> 8; v[2] = r >> 16; v[3] = r ^ 0x5a;
		do_write(p, sizes[r % 3], 4 + (int) ((r >> 4) % 4), 1);
	}
	printf("  random stress: %d failures in 20000 writes\n", errs - n);
	v[0] = 0xa1; v[1] = 0xb2; v[2] = 0xc3; v[3] = 0xd4;

	for (i = 0; i < 16; i++) p[i] = save[i];
	printf("  %s\n", errs == e0 ? "OK" : "FAILURES");
}

long strtol();

main(argc, argv)
	int argc; char **argv;
{
	char *dev = "/dev/cgfour0";
	long offs[8];
	int n = 0, fd, i, maplen, pg;
	char *base, name[64];

	{ unsigned long x = 0x01020304; big = *(unsigned char *) &x == 1; }
	if (argc > 1) dev = argv[1];
	for (i = 2; i < argc && n < 8; i++)
		offs[n++] = strtol(argv[i], (char **) 0, 0);
#ifdef SELFTEST
	/* plain memory instead of the frame buffer: checks the test itself (must report 0) */
	maplen = 0x13e000;
	base = (char *) calloc(maplen, 1);
	fd = 0;
#else
	if ((fd = open(dev, O_RDWR)) < 0) { perror(dev); exit(1); }
#ifdef FBIOGTYPE
	{
		struct fbtype t;

		if (ioctl(fd, FBIOGTYPE, &t) == 0)
			printf("%s: type %d, %dx%d, depth %d, cmsize %d, size 0x%x\n", dev,
			       t.fb_type, t.fb_width, t.fb_height, t.fb_depth, t.fb_cmsize, t.fb_size);
	}
#endif
	/* the driver refuses pages past its own size, which depends on the screen size */
	pg = getpagesize();
	base = (char *) -1;
	for (maplen = MAPLEN; maplen > 0 && base == (char *) -1; maplen -= pg)
		base = (char *) mmap((caddr_t) 0, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) 0);
	if (base == (char *) -1) { perror("mmap"); exit(1); }
	maplen += pg;
	printf("mapped 0x%x bytes\n", maplen);
#endif
	if (n == 0) {
		offs[0] = 0x1ff00;              /* overlay plane, past the visible area */
		offs[1] = 0x3ff00;              /* enable plane */
		offs[2] = maplen - 0x100;       /* colour, past the last visible pixel */
		n = 3;
	}
	for (i = 0; i < n; i++)
		if (offs[i] < 0 || offs[i] + 16 > maplen) {
			printf("offset 0x%lx is outside the 0x%x byte mapping\n", offs[i], maplen);
			exit(1);
		}
	for (i = 0; i < n; i++) {
		sprintf(name, "region +0x%lx%s", offs[i],
		        n == 3 && argc <= 2 ? (i == 0 ? " (overlay)" : i == 1 ? " (enable)" : " (colour)") : "");
		test_region((bp) (base + offs[i]), name);
	}
	printf("%d failing checks\n", errs);
	exit(errs != 0);
}
