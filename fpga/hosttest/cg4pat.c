/*
 * cg4pat.c - draw patterns that make video fetch errors obvious, on the right third of the
 * screen (x 768..1151), then restore the screen after N seconds (default 180).
 *
 *   rows   0..199  overlay: 32-pixel black and white bars (words ffffffff / 00000000)
 *   rows 200..399  overlay: one black bar in four
 *   rows 400..599  overlay: aaaaaaaa / 55555555 words (every bit toggles)
 *   rows 600..899  colour plane (enable cleared): 4-pixel bars of index ff / 00
 *
 * The memory always holds exactly these patterns (cg4dump can confirm). Grey or black
 * streaks inside the white bars, or ghost bars to the right of black ones, are made by
 * the video fetch.
 *
 * Build: cc -o cg4pat cg4pat.c            Run as root: ./cg4pat [seconds] &
 */
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/mman.h>

#define MAPLEN  0x140000
#define RB      144                     /* bytes per plane row */
#define X0      96                      /* first byte of the area in a plane row (x 768) */
#define NB      48                      /* plane bytes per row in the area */
#define CB      384                     /* colour bytes per row in the area */

typedef unsigned long *lp;

main(argc, argv)
	int argc; char **argv;
{
	char *base;
	lp ovl, ena, col, so, se, sc, p;
	int fd, maplen, pg, secs, y, i;

	secs = argc > 1 ? atoi(argv[1]) : 180;
	if ((fd = open("/dev/cgfour0", O_RDWR)) < 0) { perror("/dev/cgfour0"); exit(1); }
	pg = getpagesize();
	base = (char *) -1;
	for (maplen = MAPLEN; maplen > 0 && base == (char *) -1; maplen -= pg)
		base = (char *) mmap((caddr_t) 0, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t) 0);
	if (base == (char *) -1) { perror("mmap"); exit(1); }
	ovl = (lp) base; ena = (lp) (base + 0x20000); col = (lp) (base + 0x40000);
	so = (lp) malloc(900 * NB); se = (lp) malloc(300 * NB); sc = (lp) malloc(300 * CB);

	for (y = 0; y < 900; y++)
		for (i = 0; i < NB / 4; i++) so[y * NB / 4 + i] = ovl[(y * RB + X0) / 4 + i];
	for (y = 600; y < 900; y++) {
		for (i = 0; i < NB / 4; i++) se[(y - 600) * NB / 4 + i] = ena[(y * RB + X0) / 4 + i];
		for (i = 0; i < CB / 4; i++) sc[(y - 600) * CB / 4 + i] = col[(y * 1152 + 768) / 4 + i];
	}

	for (y = 0; y < 600; y++) {
		p = ovl + (y * RB + X0) / 4;
		for (i = 0; i < NB / 4; i++)
			p[i] = y < 200 ? (i & 1 ? 0 : 0xffffffff) :
			       y < 400 ? (i % 4 ? 0 : 0xffffffff) :
			                 (i & 1 ? 0x55555555 : 0xaaaaaaaa);
	}
	for (y = 600; y < 900; y++) {
		p = col + (y * 1152 + 768) / 4;
		for (i = 0; i < CB / 4; i++) p[i] = i & 1 ? 0 : 0xffffffff;
		p = ena + (y * RB + X0) / 4;
		for (i = 0; i < NB / 4; i++) p[i] = 0;
	}
	printf("pattern drawn, restoring in %d s\n", secs);
	fflush(stdout);
	sleep(secs);

	for (y = 0; y < 900; y++)
		for (i = 0; i < NB / 4; i++) ovl[(y * RB + X0) / 4 + i] = so[y * NB / 4 + i];
	for (y = 600; y < 900; y++) {
		for (i = 0; i < NB / 4; i++) ena[(y * RB + X0) / 4 + i] = se[(y - 600) * NB / 4 + i];
		for (i = 0; i < CB / 4; i++) col[(y * 1152 + 768) / 4 + i] = sc[(y - 600) * CB / 4 + i];
	}
	printf("screen restored\n");
	exit(0);
}
