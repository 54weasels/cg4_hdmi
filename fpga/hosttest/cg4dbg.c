/*
 * cg4dbg.c - the bench debug registers of the CG4-HDMI gateware (fpga/rtl/cg4_core.v).
 *
 * They answer in the last 64 bytes of the overlay plane window (mmap offset 0x1FFC0 on
 * /dev/cgfour0), past the 1152x900 plane. On a build without them that is plain memory, and
 * the build stamp reads as nonsense.
 *
 *   cg4dbg                 build stamp and switches
 *   cg4dbg ctl HEX         set the switches (0 = normal operation; power-up clears them).
 *                          SDRAM read capture, each 0 = RD_LAT, 1 = a clock earlier,
 *                          2 = a clock later:  [1:0] video fetch   [3:2] host accesses
 *   cg4dbg test [LINE]     tag every word of one source line (default 100) with its fetch slot,
 *                          then show what the video fetch got from the SDRAM ("fetch") and what
 *                          the display read back from the line buffer ("disp"), and restore
 *
 * Slots are in fetch order: c0..c287 colour, o0..o35 overlay, e0..e35 enable. Each probe
 * crosses a burst or segment boundary. The test line flickers for a moment.
 *
 * Bench, 3/60, 2026-12-11: with the old read capture (now ctl 2), "fetch @30" got
 * c31 c31 c32 c33: the SDRAM data came a clock earlier than designed.
 *
 * Build: cc -o cg4dbg cg4dbg.c            Run as root.
 */
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/mman.h>

#define MAPLEN  0x140000
#define DREG    0x1FFC0                 /* debug registers, in the overlay window */
#define ENA     0x20000
#define COL     0x40000

typedef unsigned long ul;

char *base;
ul *dr;
int line, fbad, dbad;

ul tag(s)                               /* the word stored in slot s */
	int s;
{
	if (s < 288) return 0xC0010000L | s;
	if (s < 324) return 0xC0020000L | (s - 288);
	return 0xC0030000L | (s - 324);
}

ul *slotp(s)                            /* where slot s of the test line lives */
	int s;
{
	if (s < 288) return (ul *) (base + COL + line * 1152 + s * 4);
	if (s < 324) return (ul *) (base + line * 144 + (s - 288) * 4);
	return (ul *) (base + ENA + line * 144 + (s - 324) * 4);
}

char *name(v)                           /* a tag as its slot name, anything else in hex */
	ul v;
{
	static char buf[8][12];
	static int n;
	char *b;
	int seg;

	b = buf[n++ & 7];
	seg = (v >> 16) & 0xFF;
	if ((v >> 24) == 0xC0 && seg >= 1 && seg <= 3 && (v & 0xFFFF) < 288)
		sprintf(b, "%c%d", "?coe"[seg], (int) (v & 0xFFFF));
	else
		sprintf(b, "%08lx", v);
	return b;
}

waitbit(r)                              /* wait for the done bit of register r */
	int r;
{
	int i;

	for (i = 0; i < 100; i++) {
		if (dr[r] & 0x80000000L) return 1;
		usleep(10000);
	}
	return 0;
}

fetch(s)
	int s;
{
	ul got[4];
	int i, bad;

	dr[2] = ((ul) line << 16) | s;
	if (!waitbit(3)) { printf("fetch @%d: no capture\n", s); fbad++; return; }
	for (i = 0; i < 4; i++) got[i] = dr[4 + i];
	printf("fetch @%-3d got ", s);
	for (i = 0; i < 4; i++) printf(" %-5s", name(got[i]));
	printf("  want");
	bad = 0;
	for (i = 0; i < 4; i++) {
		printf(" %-5s", name(tag(s + i)));
		if (got[i] != tag(s + i)) bad++;
	}
	printf("%s\n", bad ? "  <-" : "");
	fbad += bad;
}

disp(c, p)
	int c, p;
{
	ul got[6], want[6];
	int i, bad;

	dr[8] = ((ul) line << 16) | ((ul) p << 10) | c;
	if (!waitbit(9)) { printf("disp c%d o%d: no capture\n", c, p); dbad++; return; }
	for (i = 0; i < 4; i++) { got[i] = dr[10 + i]; want[i] = tag(c + i); }
	got[4] = dr[14]; want[4] = tag(288 + p);
	got[5] = dr[15]; want[5] = tag(324 + p);
	printf("disp  c%-3d got ", c);
	for (i = 0; i < 6; i++) printf(" %-5s", name(got[i]));
	printf("  want");
	bad = 0;
	for (i = 0; i < 6; i++) {
		printf(" %-5s", name(want[i]));
		if (got[i] != want[i]) bad++;
	}
	printf("%s\n", bad ? "  <-" : "");
	dbad += bad;
}

showctl(c)
	ul c;
{
	static char *cap[] = { "RD_LAT", "a clock earlier", "a clock later", "RD_LAT (3)" };

	printf("ctl %02lx: SDRAM read capture: video %s, host %s\n",
	       c, cap[c & 3], cap[(c >> 2) & 3]);
}

main(argc, argv)
	int argc;
	char **argv;
{
	int fd, maplen, pg, s;
	ul save[360], id;

	if ((fd = open("/dev/cgfour0", O_RDWR)) < 0) { perror("/dev/cgfour0"); exit(1); }
	pg = getpagesize();
	base = (char *) -1;
	for (maplen = MAPLEN; maplen > 0 && base == (char *) -1; maplen -= pg)
		base = (char *) mmap((caddr_t) 0, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) 0);
	if (base == (char *) -1) { perror("mmap"); exit(1); }
	dr = (ul *) (base + DREG);

	id = dr[0];
	printf("build %02lx-%02lx %02lx:%02lx (id %08lx)\n",
	       id >> 24, (id >> 16) & 0xFF, (id >> 8) & 0xFF, id & 0xFF, id);
	if ((id >> 24) < 1 || (id >> 24) > 0x12)
		printf("that is no build stamp: this board has no debug registers\n");
	if (argc > 2 && strcmp(argv[1], "ctl") == 0)
		dr[1] = strtol(argv[2], (char **) 0, 16);
	showctl(dr[1]);
	if (argc < 2 || strcmp(argv[1], "test") != 0) exit(0);

	line = argc > 2 ? atoi(argv[2]) : 100;
	if (line < 0 || line > 899) { fprintf(stderr, "line 0..899\n"); exit(1); }
	for (s = 0; s < 360; s++) save[s] = *slotp(s);
	for (s = 0; s < 360; s++) *slotp(s) = tag(s);
	usleep(50000);                      /* two frames: every fetch from now on sees the tags */
	printf("line %d\n", line);
	fetch(30); fetch(286); fetch(318); fetch(354);
	disp(30, 31); disp(254, 0);
	for (s = 0; s < 360; s++) *slotp(s) = save[s];

	if (fbad) printf("the video fetch already gets wrong words from the SDRAM\n");
	else if (dbad) printf("the SDRAM words are right; the line buffer holds wrong ones\n");
	else printf("fetch and display both right\n");
	exit(0);
}
