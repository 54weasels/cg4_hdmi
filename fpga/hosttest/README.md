# Bench tools for a Sun 3/60

These programs run on the Sun, as root, against `/dev/cgfour0`. They are what found and
confirmed every fix made on the 3/60 (see `../../docs/build-history.md`, section 14). The CG6's
tools, `cg6vec` and `tectime`, are in `cg6/` (`cg6/README.md`).

They are K&R C for SunOS 4.1's bundled `cc`. Build them without `-O`:

```
cc -o cg4test cg4test.c
cc -o cg4seq  cg4seq.c cg4ops.s
cc -o cg4dump cg4dump.c
cc -o cg4pat  cg4pat.c
cc -o cg4dbg  cg4dbg.c
```

On the bench Sun they live in `/var/tmp/cg4`, which survives reboots.

## The programs

| Program | What it does | Safe under OpenWindows |
|---|---|---|
| `cg4test` | Every read and write size (byte, word, long) at every alignment, plus 20,000 random writes, checked byte by byte against plain memory. Uses 16 bytes past the visible area of each region, and restores them. | yes |
| `cg4seq` + `cg4ops.s` | What console and window code does: 68020 bit-field instructions, read-modify-writes at any alignment, back-to-back loops and `movem` bursts. Each runs on RAM and on the frame buffer, and the results are compared. Uses 128 bytes past the visible area. | yes |
| `cg4dump` | Saves the visible overlay plane to `ovl.bin` (1152×900, 1 bit, MSB first) and summarises the other planes. It shows what memory holds, to compare with what the screen shows. | yes |
| `cg4pat [s]` | Draws word-aligned bars on the right third of the screen for a photo, then restores it after `s` seconds (default 180). Any error in the video fetch shows up as streaks or shifted bars. Measure against the screen edges, not against the pattern itself. | draws over it |
| `cg4dbg` | Reads the gateware's debug registers (below). | `test` flickers one line |

A clean card gives:
- `cg4test`: "0 failing checks";
- `cg4seq`: "0 failing cases";
- `cg4dbg test`: "fetch and display both right".

## cg4dbg and the debug registers

The gateware answers in the last 64 bytes of the overlay window (mmap offset `0x1FFC0`). That
memory lies past the visible plane, and the registers are described in `../rtl/cg4/cg4_core.v`.

```
./cg4dbg               build stamp and switches, e.g. "build 12-11 18:40 (id 12111840)"
./cg4dbg ctl HEX       set the switches (power-up clears them to 0, normal operation)
./cg4dbg test [LINE]   check the video path on one source line (default 100)
```

- **Build stamp.** `make` writes the date and time of each build into `build_id.vh` in its build
  folder (`../build/cg4/` by default). Reading it back is the way to confirm which image a flash
  left running: release 1.0.0's CG4 reads 12112137.
- **Switches.** These move the SDRAM read capture by a clock. In each field, 0 = normal,
  1 = a clock earlier, 2 = a clock later:
  - bits [1:0]: the video fetch;
  - bits [3:2]: the Sun's own reads.

  For example, `ctl 0A` puts both back on the old capture point, which broke the picture.
  Use them to check timing margin, or to back out without reflashing.
- **`test`.** It tags every word of one line with its fetch slot:
  - c0..c287 colour, o0..o35 overlay, e0..e35 enable.

  It then compares two things against the tags: what the video fetch got from the SDRAM, and
  what the display read from the line buffer. It restores the line afterwards. If the line is
  redrawn while the test runs, it can report a false mismatch.

## Getting files to the Sun

`sunterm.py` runs on the computer (Mac or Linux) and drives the Sun's root console over a USB serial adapter
(9600 7E1). It sends a line only after the previous one has echoed back, so the Sun's input
never overflows. It also leaves the port without hanging up, so the login survives.

```
python3 sunterm.py upload cg4dbg.c /var/tmp/cg4/cg4dbg.c     # ~200 bytes/s; compare `sum` on both ends
python3 sunterm.py send 'cd /var/tmp/cg4; cc -o cg4dbg cg4dbg.c && echo built' --until 'built|rror'
python3 sunterm.py send './cg4test >& t.txt; tail -3 t.txt' --quiet 5 --max 600
python3 sunterm.py fetch /var/tmp/cg4/ovl.bin ovl.bin           # uuencoded, checked with sum
```

The default port is in the script; `--port` overrides it. The Sun's shell is csh:
- redirect with `>&`;
- run loops through `sh -c '...'`;
- keep long output in a file and `tail` it.

## Flashing with the card in the Sun

- Power the Sun off, then plug in the Nano's USB. With the Sun halted at `>` the Nano's
  programmer didn't show up once.
- Check it is visible with `openFPGALoader --scan-usb`, where it is the SIPEED USB Debugger,
  0403:6010.
- Flash with `openFPGALoader -b tangnano20k --write-flash --verify FILE.fs`, or `make flash`,
  which runs the same command. Both read the image back. Then unplug the USB and power the Sun
  on. `../../docs/getting-started.md` says which image is which.
- Never flash while SunOS is running. The card stops answering while the flash runs, and comes
  back reset.
