# cg6vec: the same GX tests everywhere

`cg6vec` runs a fixed, numbered set of drawing and register tests against a cgsix card.
The same tests run in three places:

| Where | Card | How |
|---|---|---|
| A SPARCstation with an SBus GX | the real thing: the reference | `cg6vec run` |
| The 3/60 with this board built as a CG6 (`make CARD=cg6`) | ours, on the P4 bus | `cg6vec run` |
| A Mac or Linux PC | ours, in simulation (`../../sim/cg6/tb_cg6vec.v`) | `make vec` in `../../sim` |

Each test prints one CRC-32 over everything it read back. Two cards agree on a test when the
CRCs are equal. For a test that differs, `cg6vec raw` prints everything it read and every
pixel, and `cg6cmp.py show` points at the differences.

The cgsix mmap layout is the same on sun3 and sun4c, so one program serves both machines.

## What a test is

- **Independent.** A test is generated from (suite, seed, index) alone. It starts by putting
  the FBC into a known state: an idle wait, a hidden point, an index load, and cleared x0..y3.
  Any single test can be rerun by itself.
- **Confined.** Tests draw only in a 96×80 box at (512,256), and dump only that box. The rest
  of the screen does not matter, and the box fits at any resolution.
- **Seeded background.** Each test first fills the box through the frame buffer, with a hashed
  pattern (85%) or one colour (15%).
- **Random attributes.** Each test sets random attributes:
  - raster op, colours and masks;
  - pattern and its alignment;
  - raster offset;
  - clip window: the whole box (60%), a window around its centre (30%), or any window,
    inverted ones included (10%).

The suites, with their default sizes (`cg6vec list`):

| Suite | Tests | What |
|---|---|---|
| `regs` | 113 | What each FBC, TEC and THC cursor register keeps of 0, ~0, 0xAAAAAAAA, 0x55555555 and random values. TEC data in both banks. |
| `point` | 300 | 1–4 points, absolute and relative, some far off. |
| `line` | 2000 | Polylines of 1–4 segments, random raster ops, patterns, masks, clips and offsets. Some endpoints are up to any 32-bit value. |
| `linex` | 4356 | Every line with \|dx\|,\|dy\| ≤ 16, in both directions and both polygon modes, drawn with XOR so double-plotted pixels show. |
| `poly` | 2000 | Triangles and quadrilaterals, concave and bow-tie included. Started as libpixrect does (a point first), with relative vertices, and redrawn on a second clip. |
| `rect` | 1000 | Rectangles, including xnews's "same rows, new x's" follow-ups. |
| `blit` | 1000 | Copies in the box in libpixrect's register order. Overlapping, and some with source and destination of different sizes. |
| `font` | 800 | Colour1 and colour8 FONT rows written back to back (as libpixrect does), autoincrement, then x0/x1/y0/y1 read back. |
| `clip` | 1000 | CLIPCHECK and the draw/blit status for vertices around, on and far beyond the clip edges. |
| `queue` | 2000 | Unusual orders of writes to the vertex queue: lone x's and y's, other primitives' registers, index loads, x0..y3 written directly, and draws of incomplete primitives. Half end with a whole primitive. Then x0..y3 and MISC are read back. |
| `tdata` | 1500 | TEC data registers: a value written as an integer, 16.16 fixed, float, raw internal halves (also disagreeing ones), an illegal type, or through a vertex register; read back raw and as every type, with CLIPCHECK and STATUS after each read. |
| `tmul` | 2000 | One TEC product, C = ±A × B (COMMAND1, m = n = 1), raw operands of every size, C in place sometimes. |
| `tdot` | 1500 | COMMAND1–4 with random m, n, identity signs and pointers, overlapping now and then, and sums that cancel. |
| `tmv` | 1500 | The vertex pipeline without autoload: every MV shape, the point size bits, divide, the VDC multiply, clip enables, integer/fixed/float vertices of every primitive, absolute and relative, in software's write order and others. DATA00–10 read back raw. |
| `tclip` | 800 | CLIPCHECK written and read (300), then points around the unit pyramid's planes, CLIPCHECK read after each. |
| `tauto` | 800 | Vertices autoloaded into the FBC through a scale-and-translate matrix (xnews's use), drawn; x0..y3, MISC, DATA04/05 and the box read back. |

The TEC suites (`tdata` to `tauto`) do not fill or dump the box, except `tauto`. They read every
TEC result in both internal views (VDC types 4 and 5), so `raw` output gives the TEC's 36-bit
results exactly, for fitting its arithmetic. They were added to version 1 without changing the
first ten suites, whose tests generate byte for byte as before.

Generation must not depend on the compiler: C leaves the order of a call's arguments open, and
Sun's 68020 cc evaluates them right to left. Never pass two random draws to one call; take them
into variables first. Check with `cg6vec gen SUITE 1 | sum` on each machine.

The tests are version 1. A change to any test changes `VERSION` in `cg6vec.c`, and results
from different versions are not compared.

## What the tests do not touch

- The THC timing registers, HCMISC, the FHC and the DAC: these could upset the monitor or the
  kernel.
- The TEC COMMAND registers.
- Illegal (3) encodings in MISC and RASTEROP fields.

Draws start the way libpixrect starts them: `cg6_draw_done`, which reads DRAWSTATUS until it is
accepted. Registers are written while the FBC is busy only where libpixrect does so, for FONT
rows. Every poll gives up after 4 million reads; the test then records a timeout and goes on.

The registers it changes are saved first and put back at the end, also on ^C. The THC cursor
is left off screen with empty planes.

Run it from a serial login with no window system running, so nothing else drives the FBC at
the same time.

## Build

K&R C, like the CG4 tools. On either Sun:

```
cc -o cg6vec cg6vec.c
```

On a Mac or Linux PC (for `gen`, and to check the program with `-f`, which runs against plain memory):

```
cc -std=gnu89 -w -o cg6vec cg6vec.c
```

The kernel needs the cgsix driver. On the SPARCstation `/dev/cgsix0` exists once the GX is
configured. On the 3/60 it needs a kernel with `cgsix0` at the P4 address. `-d DEV` names
another device.

## Running it

```
./cg6vec info                       # FHC id/revision/resolution, MISC, STATUS, TEC: save this too
./cg6vec run all 1 >& gx_v1_s1.txt  # every suite, seed 1
./cg6vec run line 1 200 >& l.txt    # the first 200 line tests
./cg6vec raw line 1 17 42 >& r.txt  # tests 17 and 42 in full
./cg6vec raw line 1 0-9 >& r.txt    # tests 0 to 9
./cg6vec -n raw tauto 1 0-799 >& r.txt   # every value read, no pixel dumps (same checksums)
./cg6vec io w 1008 8000 r 1100      # by hand: w OFF VAL, r OFF, i (idle), g / l (draw / blit)
./cg6vec io f 512 256 96 80 0 d 512 256 96 80 0   # fill a box with a byte; list its runs unlike it
./cg6vec io @probes.txt > p.gx      # read the operations from a file (# starts a comment)
```

In `io`, offsets and values are hex and box coordinates decimal: `f X Y W H V` fills, and
`d X Y W H V` prints `p Y X0 X1 VAL` for each run of equal pixels unlike V. X and W must be
multiples of 4. The Sun's console takes only about 256 characters a line, so put long
sequences in a file and upload it.

Only one program may drive the FBC at a time. Never run `raw` or `io` while a `run` is going in
the background. `io` does not save or restore anything. The cgsix driver gives each process its
own FBC context, so whatever one `io` run sets up is gone in the next: set everything up in
the same run.

SunOS 4's `awk` reads its input even with only a BEGIN block, so give it `</dev/null` inside
backquotes.

On a SPARCstation 1+ a test takes about 0.13 s, almost all of it filling and checksumming the
box, so `run all` takes about half an hour.
`sunterm.py` (one level up) moves files both ways over the serial console:

- Upload `cg6vec.c` (30 KB, about 3 minutes):
  `python3 ../sunterm.py upload cg6vec.c /var/tmp/cg6/cg6vec.c`.
- Fetch the results, for example with
  `python3 ../sunterm.py fetch /var/tmp/cg6/gx_v1_s1.txt gx_v1_s1.txt`.

`sunterm.py` defaults to 9600 7E1, the 3/60's setting; a SPARCstation console is usually
`--bits 8 --parity n`.

## Comparing

```
python3 cg6cmp.py cmp gx_v1_s1.txt ours_v1_s1.txt     # per suite: how many differ, and which
python3 cg6cmp.py show gx_raw.txt ours_raw.txt 17 42  # the values that differ, a map of the pixels
python3 cg6cmp.py digest raw.txt                      # raw output -> checksum lines
```

`cmp` prints a ready `cg6vec raw ...` line for the first few failing tests of each suite. Run it
on both machines, then `show` the two files.

The real GX's results are the reference. Keep them in `../../sim/cg6/golden/`:
- `info` output: `gx_info.txt`;
- `run all` results per seed: `gx_v1_s1.txt`, ...;
- raw output of any test looked into: `gx_v1_s1_raw_line.txt`, ...

## In simulation

From `fpga/sim`:

```
make vec SUITE=poly N=100                     # -> vec/sim_poly.txt (checksums), vec/raw_poly.txt
make vec SUITE=line N=200 FIRST=400 REF=cg6/golden/gx_v1_s1.txt
python3 ../hosttest/cg6/cg6cmp.py show cg6/golden/gx_v1_s1_raw_line.txt vec/raw_line.txt 17
```

The bench makes register accesses over the P4 bus models, exactly as the 3/60 makes them.
It fills and dumps the box straight in the SDRAM model.

One test takes about 0.8 s on the author's Mac, so the whole set takes about 3 hours: run slices of a
suite, or run several suites in parallel.

## Rasterisation probes

`probes.py` draws chosen shapes, one primitive each, in solid colour on a cleared box: lines
with exact ties in both directions and vertex orders, triangles, a square as a quadrilateral and
as a rectangle, a bowtie, a concave quadrilateral, each in both polygon modes. It writes the
same probes for both sides:

```
python3 probes.py ops probes.txt                      # upload; on the Sun: cg6vec io @probes.txt > p.gx
python3 probes.py vec ../../sim/vec/probes.vec        # then, from fpga/sim:
vvp -n tb_cg6vec.vvp +vec=vec/probes.vec +out=vec/probes_sim.raw
python3 probes.py cmp p.gx ../../sim/vec/probes_sim.raw   # status and pixel maps, side by side
```

## Helper scripts

| Script | What |
|---|---|
| `simsuite.sh SUITE N [K]` | Tests 0..N-1 of a suite in the vector sim, in K parallel slices (default 8), merged into `fpga/sim/vec/ck_SUITE.txt` and `ck_SUITE.raw`, then compared with `gx_v1_s1.txt`. |
| `gxraw.sh SUITE OUT IDX...` | Runs `cg6vec -s raw` on the SPARCstation, fetches the result to OUT and checks it against the checksums the Sun printed. |
| `iocheck.sh NAME` | Runs the probe set `io/NAME.txt` in the vector sim and compares it with the GX's output, `../../sim/cg6/golden/io/gx_NAME.txt`. |
| `iocmp.py` | What `iocheck.sh` uses: `vec` turns an io probe file into bench vectors, `cmp` compares GX and sim results probe by probe, `wrap` reflows a probe file to 120-character lines for `sunterm.py upload`. |

## Results from our card (`results/`)

`p4_3_60_v1_s1.txt`: `cg6vec run all 1` with CG6 build 12131601 in the Sun 3/60 (2026-12-13).
It matches the simulation in all 14,569 tests. Later builds were checked against the simulation
the same way (`../../../docs/cg6.md` section 2).

`gx_tectime.txt` is from the real GX, not our card: `tectime 100000` on the SPARCstation
(2026-12-14). `tectime.c` sends the same TEC vertex, COMMAND, register write or STATUS read
back to back and prints ns per iteration, and whether STATUS showed BUSY right after a vertex.
Build it like `cg6vec` (`cc -o tectime tectime.c`) and run it with no window system. Builds
before 12151038 held the heavy cases past the 3/60's bus timeout. With 12151038, the release
image, it runs on the 3/60: use N of a million there, because the 3/60's clock ticks every
20 ms. `../../../docs/cg6.md`, "Status and performance", compares the two cards.

## Probe sets (`io/`)

Each line of `io/NAME.txt` is one probe: `cg6vec io` ops, starting from a known state. `.labels`
names the probes, and `NAME.py` regenerates the file where there is one. To run a set on the GX:

```
python3 iocmp.py wrap io/status.txt up.txt
python3 ../sunterm.py --bits 8 --parity n upload up.txt /var/tmp/cg6/status.txt
#   on the Sun: ./cg6vec io @status.txt >& status.gx; then fetch status.gx
./iocheck.sh status       # after putting the GX output in ../../sim/cg6/golden/io/gx_status.txt
```

| Set | Probes | Sim vs GX (2026-12-13) |
|---|---|---|
| `status` | DRAWSTATUS for chosen slot sets after each write type | 17/17 |
| `misc` | MISC buffer fields: every pair of writes | 128/128 |
| `probes` | `probes.py ops`: line ties, triangles, quadrilaterals | 47/47 |
| `invclip` | Every shape in inverted clip windows | 47/50: x-inverted triangles, diagonal and horizontal lines are not modelled |
| `overflow` | Relative and absolute coordinate overflow, and what clears it | 13/13 |

TEC probe sets: `python3 analysis/ioreplay.py NAME` checks the model against the GX;
`./iocheck.sh NAME` then `python3 analysis/teccmp.py --io NAME` checks the RTL against both.
`cg6vec io @FILE` reads at most 8192 tokens a file; split a longer set at probe boundaries and run
the parts in one process (`./cg6vec io @a.txt @b.txt`), so the TEC's state carries over.

| Set | Probes | Model vs GX (2026-12-13) |
|---|---|---|
| `tecdiv` | The divide: r(w) over a mantissa sweep and extremes, + B, z, fewer columns, autoload with VDC, divide and clip | 171/195: negative w and fewer than 4 columns are not modelled |
| `tecrcp` | r(w) at 31 bits (w in [2, 4)): d in 1/256 steps, finely near 1, 1.5 and 1.75 | 346/346 |
| `tecneg` | The same for negative w | not modelled |

## Analysis scripts (`analysis/`)

Python models of the GX and the fitters that found the rules in `docs/cg6.md`. They run
`fpga/sim/vec/cg6vec` (`make vec/cg6vec` in `fpga/sim`) and read the golden results; `paths.py`
says where.

| Script | What |
|---|---|
| `gxmodel.py` | The GX's drawing in Python: points, lines, quadrilaterals and rectangles, no blits or font. |
| `stmodel.py SUITE RAW` | The DRAWSTATUS model, word for word against a raw file. |
| `fitall.py SUITE N` | `gxmodel` against the GX checksums of the first N tests. |
| `quaddda.py` | The quadrilateral fill as the RTL does it (edge DDAs at half rows), against `gxmodel`. |
| `bfit.py IDX...` | For a blit in `gx_v1_s1_raw_blit.txt`: the source offsets that explain every pixel. |
| `blitfit4.py` | Blit alignment variants against the checksums. Needs `simsuite.sh blit 1000` first. |
| `inv.py SUITE IDX` | Slots, status and row extents of each draw of a test, for inverted clip windows. |
| `ovscan.py` | Which tests overflow 32-bit coordinates. Needs `simsuite.sh` of point, line, poly, rect, clip and queue. |
| `fontfit.py` | FONT variants against the checksums. |
| `lineoracle.py RAW IDX...` | Which line rule's pixels reproduce a linex checksum. |
| `raster.py`, `regtab.py`, `ck.py` | Helpers: a candidate polygon rule, a register table from raw files, checksum loading. |
| `tecmodel.py` | The TEC as measured: number format, multiplier, accumulator, COMMAND, MV, clip check, VDC, the divide's reciprocal, autoload. The RTL's reference. |
| `tecfit.py [--chain] SUITE [-t IDX]` | Replays a TEC suite's raw GX output (`golden/tec/`) on `tecmodel`; `--chain` keeps one model through the suite, as the GX ran it; `-t` shows one test. |
| `ioreplay.py NAME` | Replays a TEC probe set's GX output (`golden/io/gx_NAME.txt`) on `tecmodel`. |
| `teccmp.py SUITE` / `teccmp.py --io NAME` | The RTL's TEC (`make vec SUITE=...` in `fpga/sim`, or `./iocheck.sh NAME`) against the GX and against `tecmodel`, read by read: RTL ≠ model is an RTL bug, RTL = model ≠ GX a gap in the model. |
| `tdview2.py`, `tdotview.py`, `tmvview.py`, `tdin.py`, `tdview.py`, `tmview.py`, `mulfit.py` | Views and early fitters for the TEC suites (`tdotview.py`: a COMMAND's products per C element; `tmvview.py`: tmv failures by configuration). |

## Reading a raw file

```
# cg6vec 1 line 1 raw        version, suite, seed
T 17                         test 17
V 0014 00000002              a value read: offset (mmap offset - 0x70000000), value & mask
Q 0014                       a poll that timed out
D 512 256 96 80              a dump of the box: 80 rows of 96 pixels in hex follow
E 1f2e3d4c                   the end, and the test's CRC (the Sun prints it; the bench does not)
```

Offsets: 0x0000 FBC, 0x1000 TEC, 0x4000 FHC, 0x5000 THC. On the P4 bus these are 0x700000,
0x701000, 0x300000 and 0x301000.

The vector files that `cg6vec gen` writes for the bench use the same offsets:

| Line | Meaning |
|---|---|
| `W off val` | Write. |
| `R off mask` | Read. |
| `G mask` / `L mask` | DRAWSTATUS / BLITSTATUS until accepted. |
| `I` | Wait until idle. |
| `C x y w h colour` / `F x y w h seed` | Fill the box. |
| `D x y w h` | Dump. |
