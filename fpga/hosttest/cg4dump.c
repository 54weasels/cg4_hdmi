/*
 * cg4dump.c - save the visible overlay plane to ovl.bin (1152x900, 1 bit, MSB = left)
 * and summarise the enable and colour planes, to tell frame-buffer contents from display
 * artifacts.
 *
 * Build (SunOS 4.1):   cc -o cg4dump cg4dump.c        Run as root: ./cg4dump [device]
 */
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/mman.h>

#define MAPLEN  0x140000
#define W       1152
#define H       900
#define PB      (W / 8 * H)             /* bytes per visible plane */

main(argc, argv)
	int argc; char **argv;
{
	char *dev = "/dev/cgfour0";
	unsigned char *base, *ovl, *ena, *col, *buf;
	long hist[256];
	int fd, maplen, pg, i, n, shown;
	FILE *f;

	if (argc > 1) dev = argv[1];
	if ((fd = open(dev, O_RDWR)) < 0) { perror(dev); exit(1); }
	pg = getpagesize();
	base = (unsigned char *) -1;
	for (maplen = MAPLEN; maplen > 0 && base == (unsigned char *) -1; maplen -= pg)
		base = (unsigned char *) mmap((caddr_t) 0, maplen, PROT_READ, MAP_SHARED, fd, (off_t) 0);
	if (base == (unsigned char *) -1) { perror("mmap"); exit(1); }
	ovl = base; ena = base + 0x20000; col = base + 0x40000;

	/* copy with aligned long reads, then write out */
	buf = (unsigned char *) malloc(PB);
	for (i = 0; i < PB / 4; i++) ((unsigned long *) buf)[i] = ((unsigned long *) ovl)[i];
	if ((f = fopen("ovl.bin", "w")) == NULL || fwrite(buf, 1, PB, f) != PB) { perror("ovl.bin"); exit(1); }
	fclose(f);
	printf("ovl.bin: %d bytes\n", PB);

	for (i = 0; i < PB / 4; i++) ((unsigned long *) buf)[i] = ((unsigned long *) ena)[i];
	for (i = n = shown = 0; i < PB; i++)
		if (buf[i] != 0xff) {
			n++;
			if (shown++ < 16)
				printf("  enable byte x=%d y=%d is %02x\n", i % (W / 8) * 8, i / (W / 8), buf[i]);
		}
	printf("enable plane: %d of %d visible bytes not ff\n", n, PB);
	if (n && (f = fopen("ena.bin", "w")) != NULL) { fwrite(buf, 1, PB, f); fclose(f); printf("ena.bin written\n"); }

	for (i = 0; i < 256; i++) hist[i] = 0;
	for (i = 0; i < W * H / 4; i++) {
		unsigned long w = ((unsigned long *) col)[i];
		hist[w >> 24]++; hist[w >> 16 & 0xff]++; hist[w >> 8 & 0xff]++; hist[w & 0xff]++;
	}
	printf("colour plane, values with more than 100 pixels:\n");
	for (i = n = 0; i < 256; i++)
		if (hist[i] > 100 && n++ < 16) printf("  %02x: %ld\n", i, hist[i]);
	if (n > 16) printf("  ... %d values in all\n", n);
	exit(0);
}
