# CG6 (GX) on the CG4-HDMI board

**Goal:** the same board, built with `make CARD=cg6`, is a P4 GX: Sun's "Lego", `cgsix`, boards 501-1374, 501-1505 and 501-1532. Host software must not be able to tell it from the original. That covers the boot PROM, the SunOS 4.1.x kernel, pixrect and SunView, OpenWindows, X11, sundiag, and XGL/PHIGS.

The CG4 stays buildable and unchanged (`make`, the default).

This document is the CG6's specification and the record of how it was checked. Section 1 covers the board, and section 2 what Sun's software needs, what a real GX was measured to do, and the bring-up in the 3/60. Sections 3 to 6 are the sources, the FPGA budget, the plan and the open questions. How to flash and use the card is in [getting-started.md](getting-started.md).

## Status and performance

**Release 1.0.0 (2026-12-18) is build 12151038**, `fpga/build/cg6tec2/cg6_hdmi.fs`. It was tested in a Sun 3/60 with boot PROM 3.0.1 and SunOS 4.1.1's GENERIC kernel:
- the PROM console, the kernel's `cgsix0`, SunView and its demos, OpenWindows 2.0 and its demos, and the XGL 1.1 demos all run;
- sundiag's `cg6test` passes. It was run on 12132352, the first build with the TEC; the TEC rewritten since gives the same results bit for bit (section 2, "The TEC's speed");
- `cg6vec` (section 2 and `fpga/hosttest/cg6/README.md`):
  - all 113 register tests match the real GX;
  - of the 14,569 tests, 228 differ from the GX, all of them in corner cases not modelled yet: 60 blits whose source and destination differ in size, line 1362 (a triangle in an inverted clip window), and 6 tdot and 161 tmv tests (a divide by a negative w, a divide with fewer than four columns, and COMMANDs whose result overlaps their operands);
  - on the 3/60, the card gives the simulation's results.

Not done yet: PICK's test window and LINEAR/HRMONO (section 4). PHIGS hasn't been tried.

**The TEC** is faster than the real GX's in every case measured. The GX's TEC time lies between its loop time in `tectime`, on a SPARCstation 1+, and that time less a plain register write. Ours is the TEC's busy time in simulation, at 12.35 ns a clock. Section 2, "The TEC's speed", has the method.

| Case | Real GX, ns | This card, ns |
|---|---|---|
| 3×2 vertex (OpenWindows' 2D) | 247–650 | **222** |
| 4×4 vertex | 508–911 | **320** |
| 4×4 + clip check | 767–1,170 | **543** |
| 4×4 + viewport (VDC) | 810–1,213 | **506** |
| 4×4 + divide + VDC + clip check | 1,417–1,820 | **1,197** |
| COMMAND1, 1×1 / 4×4 | 161–564 / 724–1,127 | **123 / 308** |

In the 3/60 (`tectime`, a million iterations of each case), the 68020 sets the pace:
- a vertex write takes 940 ns, the 3/60's own loop, in every case up to 4×4 with VDC: the TEC is done before the CPU writes again;
- the heaviest vertex takes 1,260 ns, and a COMMAND1 1,940;
- a STATUS read takes 1,440 ns and a register write 1,480.

**The FBC** fills about 123 full screens a second (about 128 Mpixel/s), with or without a plane mask. A plane-masked fill reads and writes every word of the frame buffer. This was measured on the 3/60 from the console, five minutes for each mode, with build 12151543: 12151038 with diagnostic counters added, and the same drawing engine.

**The bus:** the longest hold measured in simulation is about 2.1 µs, by `cursor_demo`'s FONT rows. After the heaviest vertex, the next access waits at most 1.26 µs. The 3/60 gives up on a cycle after 3.2 µs (section 2, "The 3/60's bus timeout").

**Known issue: `xgl_logo`.**
- **The symptom:** under OpenWindows with XGL 1.1's `xgl_logo` running, the whole screen goes black for just under a second, at random.
- **What doesn't happen:**
  - the monitor shows no "no signal" banner;
  - the card's LED stays green;
  - the Sun keeps running.
- **When:** never without `xgl_logo`; the other XGL, SunView and OpenWindows demos don't do it.
- **Ruled out:** a diagnostic build counted, through several blanks:
  - no all-black frames;
  - no HDMI PLL resets;
  - no mode changes;
  - no frames with video off.

  The host's display registers (HCMISC, the DAC's mask, blink and command) didn't change either.
- **No comparison:** a real GX can't be compared, because on a SPARCstation 1+ with XGL 2.0 `xgl_logo` doesn't run.

It is still open.

## 1. The board needs no change

- **Address window:** every CG6 region lies inside the 3/60's P4 window (+0x200000 and up). A24 is not decoded.
- **Ports:** every region is a 32-bit port, so DSACK0- and DSACK1- are both asserted. The board drives each one separately.
- **Interrupt:** it is `V.INTY-` on b22, as for the CG4. The kernel enables level 4 through the 3/60's interrupt register (`IR_ENA_VID4`).
- **Frame buffer:** the colour frame buffer has the CG4's layout: 1 MB at +0x800000, 1152 bytes a line. The CG6 has no overlay or enable plane.
- **Board signals:** C.S3- (c31) is a 68020 cycle-state signal, not a region select. The CG4 gateware qualifies every access with it, so the CG6 can do the same (inferred). EN.VIDEO and DISACC- are not used by the CG6; it blanks through the THC.

## 2. What the software requires

Sources are given in brackets:
- **PROM** is the 3/60 Rev 3.0.1 PROM, disassembled.
- **K** is the sun3 4.1.1 `sys/sundev/cgsix.c`.
- **xnews** is OpenWindows 2.0's sun3 `xnews`.

### Address map (P4 offsets)

| Offset | Block | Notes |
|---|---|---|
| +0x200000 | Bt458 | Registers at +0, +4, +8, +C (C1:C0 = A3:A2). Data on **D31:24**, one component per access, 32-bit port. The PROM writes control bytes replicated (0x06060606); the kernel writes `n << 24` |
| +0x240000, +0x280000 | DHC, ALT | Never touched by 3/60 software; they must still acknowledge |
| +0x300000 | FHC | Configuration; the P4 ID is in bits 31:24 |
| +0x301000 | THC | Timing at 0x800–0x814, HCMISC at 0x818, cursor at 0x8FC–0x9FC |
| +0x380000 | ROM | 64 KB; bits 7:0 of each long word |
| +0x700000 | FBC | Drawing engine |
| +0x701000 | TEC | Transform engine |
| +0x800000 | Colour frame buffer | 1 MB, 1152 bytes a line, byte, word and long access (32-bit port lanes) |

+0x400000 and +0x600000 are not on the card. The kernel maps a blank page there for CG4 emulation (K 609-651).

### FHC and the ID

- Bits 31:24 read **0x60** (1152×900).
  - 0x61 is 1152×900 to the PROM but 2308×1800 to the kernel.
  - The PROM accepts `(id & 0xF8) == 0x60`; the kernel accepts `(id >> 24 & 0xF0) == 0x60` and indexes its resolution table with the low nibble (PROM 0xFEF2552, K 351-403).
- **Bits 31:20 are read-only:**
  - The PROM writes 0x10BBB to the FHC, and re-probes on most entries into the monitor.
  - The other GENERIC drivers' `p4probe` writes `(id & ~1) ^ 0x7F000000` and rejects the card if bits 30:24 change (`fbutil.c` 120-193).
- **Revision** (23:20) is **1** (`cg6_thc.v` parameter `FHC_REV`):
  - The kernel (4.1.1 sun3, 4.1.4) writes 0x090B00 to the FHC for revision 0, 0x10BBB for revision 1 and 0xBBB for later ones.
  - The PROM writes 0x10BBB, which matches revision 1.
  - libpixrect's FBC workarounds (`cg6var.h`) apply only to revision 0.
- **FBC+0** is a read-only mirror of the FHC.

### Boot PROM 3.0.1 (init at 0xFEF6070, console drawing at 0xFEF66xx–0xFEF6Fxx)

- **FBC start-up values** (table at 0xFEFD588):
  - RASTEROP = 0xA9806C60
  - MISC = 0x14AAC0
  - FCOLOR = 0xFF, AUTOINCY = 1, CLIP = screen
  - FHC = 0x10BBB
- **TEC:** writes 0 to +0x000, +0x004 and +0x008.
- **HCMISC:** 0x1000 (reset), then 0x8F.
- **THC timing:** 0x10009, 0x570000, 0x15005D, 0x10005, 0x2403A8, 0x16B.
- **VSYNC wait:** then it **waits for 15 VSYNC periods on HCMISC bit 8, with no timeout**. The bit must follow the raster while video is still off.
- **Video on:** HCMISC = 0x48F.
- **DAC:**
  - command 0x40, read mask 0xFF, blink mask 0;
  - entry 0 white, entry 255 black.
- **Never touched:** the PROM never maps the colour frame buffer, and never enables the interrupt.
- **Console drawing:**
  - **Fill:** IRECTABSY/X with inclusive corners, then a DRAWSTATUS read.
  - **Text:** COLOR1 FONT writes, 12×22 glyphs, MSB leftmost, AUTOINCY = 1.
  - **Scrolling and insert/delete character:** a blit from X0..Y3 plus a BLITSTATUS read. It overlaps in both directions.
  - **Cursor:** XOR via BCOLOR = 0xFF.
  - **Polls:** STATUS bit 28 (BUSY), and DRAWSTATUS/BLITSTATUS bit 29 (FULL).
- **Readback:** around every character it saves 17 FBC registers and writes them back (0xFEF6C56, 0xFEF6E20). Every register must read back what was written.
- **Logo ROM:** read only when EEPROM 0x18F = 6. Word 0's low byte 0x64 means a 100-pixel-wide colour logo follows. Every ROM access must acknowledge.
- **Selection:**
  - EEPROM 0x1F = 0x20 selects the P4 probe directly.
  - With 0x12 (the CG4's setting), the CG4 probe gives up when something answers at +0x300000, and the PROM falls back to the P4 probe.
  - Rev 1.9 and 1.6 have no CG6 support at all.
  - The 3/60 this board runs in has Rev 3.0.1 (confirmed 2026-12-11).

### Kernel (SunOS 4.1.1 sun3)

- **Configuration:** `cgsix0 at obmem 7 csr 0xff000000 priority 4` is in GENERIC only; it is commented out in GENERIC_SMALL, SDST60 and DL60.
- **Console:** the kernel's console goes through the PROM.
- **Colour maps are loaded only in the vertical-retrace interrupt.**
  - FBIOPUTCMAP updates a shadow copy and sets HCMISC bit 5.
  - The level-4 service loads the overlay and colour maps and acknowledges by writing HCMISC bit 4 = 1 (K 225-241, 677-750, 1035-1121).
  - Without the interrupt, every call succeeds and the DAC never changes.
- **HCMISC interrupt bits:**
  - Bit 5 enables.
  - Bit 4 is pending: it is set at the start of the vertical retrace and cleared by writing 1.
  - `V.INTY-` = enable AND pending.
- **Context switch** (K 2158-2323):
  - It reads and writes back 33 FBC registers: STATUS, CLIPCHECK, MISC, X0..Y3, RASTEROFF, AUTOINC, CLIP, FCOLOR, BCOLOR, RASTEROP, PLANEMASK, PIXELMASK, PATTALIGN and PATTERN0–7.
  - It also saves TEC MV, CLIP and VDC, and DATA00–63 **twice**: once with VDC = 0x8000 and once with 0xA000 (INTRNL0 and INTRNL1). These are not two banks: they are the two views of each 36-bit register (section 2, "TEC data registers are 36 bits").
  - STATUS is restored last.

### FBC behaviour all software relies on

- **Register writes:**
  - The 2-bit fields of MISC and RASTEROP keep their value when written as 00.
  - MISC's index (5:4) is written only when bit 6 is set.
- **MISC bit 19:** set at the start of the vertical blank, cleared by writing 1. xnews spins on it before loading a colour map, and so does sundiag.
- **DRAWSTATUS/BLITSTATUS:** a read starts the command. While the engine is busy, a read returns EXCEPTION | FULL | BUSY and starts nothing.
- **Raster op:** chosen per plane by the (FCOLOR, BCOLOR) bit pair. Then the plane mask, the pixel mask, a 16×16 pattern (ALIGN is **added**, verified against libpixrect), the clip window (inclusive) and the raster offset (indexed registers only).
- **libpixrect/SunView** use points, lines, 2–4 point polygons, rectangles, blits and FONT in COLOR1 and COLOR8. The FONT paths have no software fallback.
- **xnews 2.0** draws OPEN LOOK and NeWS paths through the TEC:
  - MV = 0x112, VDC types 0/1/4, COMMAND1 matrix products;
  - fixed- and float-point vertex registers (0xA00, 0xC00) with autoload into the FBC.
- **sundiag** additionally uses COMMAND4, MV 0x710 with the VDC multiply, and IQUAD.

### Measured on an SBus GX (2026-12-12)

The card: a SPARCstation 1+ (Sun 4/65) running SunOS 4.1.4, with the GX in SBus slot 3. The kernel reports "1152x900, single buffered, 1M mappable, rev 8". The tool is `cg6vec`, version 1, seed 1; the raw results are in `fpga/sim/cg6/golden/`.

**Identity:**
- FHC reads 0x60810BBB: ID 0x60, FBC revision 8.
  - The low bits are 0x10BBB, the same value the 3/60 PROM writes, CPU field "68020" included, so SunOS writes it on a SPARC too.
- THC HCMISC reads 0x00030789: THC revision 3, video on, sync enabled.

**What the registers keep** (`regs` suite):

| Register | Kept |
|---|---|
| x0..y3, PIXELMASK, PATTERN0–7 | all 32 bits |
| z0..z3, colour0..3 (0x088, 0x08C, …) | nothing: they read 0 |
| RASTEROFFX/Y, CLIPMINX/Y, CLIPMAXX/Y | 16 bits, read sign-extended. A large value is truncated, not saturated. |
| AUTOINCX/Y | 8 bits, read sign-extended |
| FCOLOR, BCOLOR, PLANEMASK | 8 bits |
| PATTALIGN | bits 19:16 and 3:0 |
| CLIPCHECK | as written, 24 bits; drawing never updates it |
| STATUS | not writable; 0x0001A414 after a hidden point: TEC visible, BLIT_HARDWARE, source and destination hidden, DRAW_HARDWARE, DRAW_HIDDEN |
| MISC | bit 22 kept as a plain bit; bit 6 always reads 1; the buffer fields (14:7) are three 2-bit states at 13:12, 11:10, 9:8 (section 2, MISC buffer fields) |
| TEC MV | 0xF73F (sundiag's 0xAAAA → 0xA22A confirmed) |
| TEC VDC | 0xF13F |
| TEC CLIPCHECK | bits 24:0 kept; 31:28 computed from them (0 → 0x1, 0x555555 → 0x2, 0x4D976C → 0x4, 0xFFFFFF → 0xA) |
| THC cursor position | sign (bits 31, 15) and bits 26:16, 10:0, read sign-extended |
| THC cursor planes | all 32 bits |

**TEC data registers are 36 bits.** Each has 28 shared bits S (data bits 31:4) and two nibbles: N0, seen through INTRNL0 (VDC 0x8000), and N1, seen through INTRNL1 (VDC 0xA000).
- Writes:
  - INTRNL1 writes data bits 31:18 and N1 only.
  - INTRNL0 writes at least bits 17:4 and N0.
- Reading through INT (VDC 0) gives the INTRNL0 value shifted right arithmetically:
  - by 24, 16, 8 or 0 for N1 = 1x00, 1x01, 1x10, 1x11;
  - and 0 when N1 bit 3 is clear.
- This looks like a block-floating format, with N1 as its exponent tag. The two 18-bit halves suggest an 18×18 multiplier.

**TEC arithmetic (fitted to the GX, 2026-12-13).** The reference is `fpga/hosttest/cg6/analysis/tecmodel.py`. `tecfit.py --chain SUITE` replays a suite on it, one model through all the tests, because the GX ran each suite in one process and the registers a test leaves alone carry over. `ioreplay.py NAME` replays a probe set.
- **Number:** a 32-bit two's-complement mantissa M and a 4-bit exponent E; the value is M·2^(8(E−8)−24). That is US5038309's format, and N0/N1 above are M[3:0] and E.
- **Multiplier:** the exact 64-bit product, floored at bit 16. If that does not fit in 32 bits, it is floored a byte higher, and again, until it fits. E = EA + EB − 9, plus 1 a byte. The product is not normalized left.
- **Accumulator** (a COMMAND's dot product, each MV and VDC output):
  - The products go in **last first**.
  - The operand with the smaller exponent is shifted right to the larger one and floored. A product is floored before its sign is applied. An operand 4 bytes or more down is dropped.
  - A sum that overflows moves a byte right (floored, E + 1). After every step the accumulator is normalized left a byte at a time while |M| < 2^23.
  - An exponent leaving 0..15, at any step, sets the exception and wraps: bits 2:0 kept, bit 3 = e[3] ^ e[4]. A product floored to 0 still aligns the accumulator and is still range-checked; a true zero operand takes no part.
- **INTRNL types during a command** (VDC 4 or 5): each product is the low 32 bits of the exact product, at E = EA + EB − 7.
- **COMMAND:** C (1×n) = A (1×m)·I·B (m×n), with B column-major. A and C step by k+1 for COMMANDk+1. All reads happen before any C is written, except for 6 of 1500 tdot tests where C overlaps A or B (still open).
- **MV:**
  - Z and W writes set MV bits 12 and 13. The X write transforms and then clears them. The input is (x, y, z or 0, w or 1.0); 3 rows use (x, y, w).
  - A relative point uses the previous DATA04+c in place of the last row.
  - The results go to DATA04..07.
- **Clip check** (CLIP bit 24), done before VDC:
  - It applies the manual's comparisons to the exact values. w is DATA07 with 4 columns, else the input w.
  - Bits 3:2 hold the current LT and GT. The accumulated bit is BACKSIDE (both), LT, GT or INSIDE.
  - CLIPCHECK 30:28 is HIDDEN (4) if any axis saw only LT or only GT. Otherwise it is VISIBLE (1) if all the axes together saw at most one kind, else INTERSECT (2).
- **VDC** (VDC bit 12, or the divide):
  - x″ = A·x′ + B, as a 2-term dot product with B·1.0. y″ uses C and D; z″ uses E and F when k = 1. The results go to DATA08..10.
  - With the divide on, x″ = (A·x′)·r + B. With k = 0 the divide still leaves E·z′ in DATA10, without an exception.
- **Reciprocal r = 1/w′** (DATA07): **Goldschmidt division, three steps, on the TEC's own multiplier and adder.**
  - Write w = d·2^x with d in [1,2), and let i be d's two bits after the leading one. The seed is N = (7−i)/8·2^−x.
  - Then D = w·N, and three times: F = 2 − D, N = N·F, D = D·F. r is the final N.
  - This is bit-exact for all 498 positive w probed (`io/tecrcp`, `io/tecdiv`) and for every positive 4-column divide in tmv. 1/1.0 = 0x00FFFFFF/8 and 1/3 = 0x55555555/7.
- **Autoload:** the outputs are floored to integers and written to the FBC's **absolute** register of the same primitive (a relative point is already resolved). The source is DATA04/05, or DATA08/09 when VDC or the divide is on.
- **The RTL** (`rtl/cg6/cg6_tec.v`) does all of this bit for bit as `tecmodel.py` does, gaps included. `teccmp.py` compares every read three ways (RTL, model, GX). On the six suites and the three divide probe sets the RTL never differs from the model. Since 2026-12-15 it is a pipeline, a term a clock (section 2, "The TEC's speed"): a 2D vertex (xnews, 3×2) takes 18 clocks (222 ns), the heaviest 4×4 one (divide, VDC and clip) 97 (1.2 µs), faster than the GX in every case measured.
- **Still open:**
  - negative w (`io/tecneg`: the magnitude comes out 2^−23 + 1 LSB high for −2^k; not −w or ~w through the same steps);
  - the divide with fewer than 4 columns (DATA08 = 0 with 3 columns, history-dependent with 1; it looks like the microcode's schedule);
  - the C-over-A/B overlap of COMMANDs.

**The vertex "queue" is a ring of four slots** (probed with `cg6vec io`; it reproduces the clip bits of all 61 draws in the point, line and clip results, and the whole status word of 60; the 61st is the open guard-band question below):
- MISC's index i says where the next coordinate goes. A coordinate write to an indexed register stores the value into slots i, i+1, … (mod 4) of x0..x3 or y0..y3:
  - point 4 slots, line 3, triangle 2, quadrilateral 1;
  - rectangle 2 slots.
- **When the index advances:**
  - Point, line, triangle and quadrilateral: the index advances by 1 on each **x** write. A y write does not move it. libpixrect writes y, then x, so each vertex lands whole. Written x-first, each y lands one slot later.
  - Rectangle: **every** coordinate write, x or y, advances the index by 1, so a vertex moves it by 2.
- **So the FBC always holds a quadrilateral:**
  - a triangle written in order leaves (v0, v1, v2, v2);
  - a line (v0, v1, v1, v1); a point four copies;
  - a rectangle its four corners: written from index 0 with vertices a and b, (xb,ya) (xa,ya) (xa,yb) (xb,yb).
- xnews's "new x's for the last rectangle" (IPOINTABSX, then ITRIABSX) is just this fill rule: 4 slots, then 2.
- There is no queue state besides the index. Nothing restarts the queue, and the FBC has no notion of a complete vertex.
- **REL registers** add to the same coordinate of slot i−1, in either write order, rectangles included (probed). z writes (0x808, 0x848, 0x888, 0x8C8, 0x908, 0x818) do not move the index (probed).

**Clip status** (DRAWSTATUS, BLITSTATUS, STATUS) is computed over the four slots with full 32-bit signed comparisons:
- draw bits 2:0: all four slots;
- the "source" bits 13:11: slots 0–1;
- the "destination" bits 10:8: slots 2–3.

Each is hidden if every slot is beyond the same edge, visible if all are inside, and intersect otherwise. The same holds for points and lines, not only blits.

**Hardware or software** (these rules reproduce all 61 status words fetched raw, every status word in the point, line, poly, rect, clip and queue suites' checksums, and the 2026-12-13 status probes):
- **The slots' shape.** The four slots are a *point* (all equal), a *line* (three in a row equal), a *rectangle* (axis-aligned corners in ring order: x0 = x3, x1 = x2, y0 = y1, y2 = y3, or the same rotated by one) or else a *polygon*.
- **Out of range.** A draw that intersects the clip window goes to software (EXCEPTION + DRAW_SOFTWARE, 0x8000000A, nothing drawn) when a slot coordinate is outside −16384..16383.
  - **Except** when the slots enclose the clip window, whatever was written last: edges 0 and 2 (slot 0→1, 2→3) each lie wholly beyond opposite sides of the window, and so do edges 1 and 3. Such a draw fills the window and is done in hardware, out of range or beyond the guard band (12 rect tests, rectangles from −126011706 to 2521 among them, and rect 605's polygon-shaped slots). Slots that do not enclose it go to software: an edge passes through the window's rows or columns (clip 62, rect 498, 608, 998), or the quadrilateral lies wholly outside it (rect 814, clip 91). Hidden slot pairs alone are not enough. Quad and triangle writes get the exemption as well as rectangle writes: enclosing slots out of range or beyond the band, rectangle- or polygon-shaped, all fill the window in hardware (probes). Point and line slots can never enclose the window.
  - The GX seems to fill such a draw as the window rectangle itself, without its edges, which is why their range does not matter. In an inverted clip window it behaves like a rectangle (below).
- **Guard band**, 1024 pixels around the clip window. A draw that intersects also goes to software when:
  - it is a polygon with a slot x beyond the band: x < CLIPMINX − 1024 or x > CLIPMAXX + 1024. A rectangle written x, y, y, x leaves polygon-shaped slots, and gets the band (clip test 2);
  - it is a polygon with slot y's beyond the band **both** above (y < CLIPMINY − 1024) and below (y > CLIPMAXY + 1024): rect 608's triangles, clip 578. Beyond it on one side only is drawn in hardware (27 polygons);
  - it is a line with neither end inside the band, and ends beyond it in both x and y (line 15: (−923, 320) to (528, 7136)). Beyond it only in x (both ends left and right), or only in y, is drawn in hardware (probes), and so is a line with one end inside, however far the other end is (49 lines).
  - Clean rectangles have no band (one reaches x = 16383 in hardware). A quadrilateral whose slots happen to form an axis-aligned rectangle escapes the y band too (probe).
- **Relative coordinate overflow.** A REL write (0x810, 0x814, …) whose 32-bit signed add overflows, in x or y, either way, sets STATUS bit 21 at once. It stays set until STATUS is written (any value; a MISC write does not clear it). While it is set, DRAWSTATUS reports bit 21 and EXCEPTION on every draw, and nothing is drawn, even a point whose wrapped coordinate is visible (point 252, probes). ABS writes plus RASTEROFF (16 bits) do not set it, nor do the blit registers.
- **Monotone in y.** A polygon whose four edges all change y and go down, up, down, up goes to software unless it is hidden, even when visible. Such a polygon has rows crossing four edges. The slots of most blits (source corners, then destination corners) are such a bowtie whenever the source and destination rows overlap. So BLITSTATUS reports DRAW_SOFTWARE for those, and DRAW_HARDWARE otherwise (the draw bits do not stop the blit).
- Otherwise the status carries DRAW_HARDWARE (0x10), BLIT_HARDWARE (0x8000) and TEC_VISIBLE (0x10000): a visible draw reads 0x00018911, a hidden one 0x0001A414.
- **BLIT_SOFTWARE** (0x4000, with EXCEPTION for BLITSTATUS) replaces BLIT_HARDWARE when a coordinate is outside −16384..16383 and the destination (slots 2–3) is not hidden.
- **Unsupported attribute.** RASTEROP attr = 1 makes any draw return EXCEPTION | UNSUPPORTED_ATTR (0x82000000 with the usual bits) and draw nothing.
- CLIPCHECK is never updated by the FBC; it only keeps what is written.

**What gets drawn: every primitive is the quadrilateral of the four slots.** Points, lines, triangles, quadrilaterals and rectangles are all filled the same way; the last register written only affects the status rules above. These rules were found from the fetched pixels and then checked by checksum against every golden test of the draw suites. Our RTL (2026-12-13) matches all 2000 poly, 4356 linex, 1000 rect, 300 point, 1000 clip, 2000 queue and 800 font tests, and 1999 of 2000 line tests. Line 1362 is a triangle in an inverted x clip window.
- **GX lines:** each pixel is the nearest one to the exact line, stepping along the major axis. An exact half goes to the larger coordinate, x for a y-major line and y for an x-major one, whichever way the line is drawn. A diagonal counts as x-major (the same pixels either way).
- **Overlapping** (the polygon field not 2): each row from ymin to ymax is filled from the leftmost to the rightmost pixel of the four edges drawn as GX lines. So:
  - a point is its pixel;
  - a line (a b b b) is exactly its line;
  - a rectangle includes its last row and column;
  - a polygon includes its edges.
- **Non-overlapping** (RASTEROP 25:24 = 2): the pixel centres inside the quadrilateral. That is rows ymin..ymax−1, and on row y the x from ceil(left crossing) to ceil(right crossing) − 1, where a crossing is the edge's exact x at y. So a point or a line has no area and draws nothing (the 20 point tests that first differed), and a rectangle loses its last row and column.
- A quadrilateral the FBC lets through is monotone in y (see above), so each row has one span.
- `cg6_engine.v` steps each edge at half rows (x at y−½, y, y+½ as q + r/2dy) to get both modes from one datapath; `tb_cg6.v`'s reference computes the same rules with division.

**FONT** (all 800 font tests, from their checksums):
- After each FONT word, x0 and x1 advance by AUTOINCX and y0 by AUTOINCY; y1 does not move.
- A row runs from x0 to x1 inclusive, however wide, and repeats its word: pixel x0 + k takes bit 31 − (k mod 32) in colour1, byte k mod 4 in colour8. So x1 < x0 makes the row run the long way round, which is why such colour8 rows held the SBus until it timed out (below).
- With RASTEROP attr = 1 (unsupported) a FONT word draws nothing and nothing autoincrements.

**Blits with different source and destination sizes** (open). All 850 equal-size blit tests match; 136 of the 150 unequal ones are drawn by the GX. Ours copies a rectangle the size of the destination. On each axis where the destination lies further along (x2 ≥ x0, y2 > y0) it aligns the far ends of source and destination, otherwise the near ones, a row at a time. That matches 76 of the 136, so 940 of the 1000 blit tests. Raw dumps of 20 failing ones (2026-12-13) show:
- The GX also copies the destination's size.
- It almost always aligns both axes the same way, near ends (x0↔x2, y0↔y2) or far ends (x1↔x3, y1↔y3), and reads source rows outside the source rectangle if that alignment needs them (blit 163). Blit 739 is the exception: near ends in y, and either fits in x. Which way it aligns does not follow any comparison of the corners, extents or start addresses tried: blits 98, 806 and 238 go near, and 315, 945 and 798 far, all with x3 > x1, y2 < y0 and y3 < y1 except 238 (x3 < x1).
- When the destination is wider than the source, a row repeats with a period of 16 pixels. That period holds the source's own words (blit 945: x 540–543 and 536–539) and 8 pixels found nowhere in the frame buffer, presumably stale contents of a 16-pixel source buffer.

So matching these needs a model of the GX's source buffer. libpixrect and X never issue such blits.

**Inverted clip window** (CLIPMIN > CLIPMAX; 48 probes, rect 762, 817, line 1362). The status bits follow the usual outcodes, so most draws are hidden. Of those that intersect:
- **Rectangles** (rectangle-shaped slots, or slots enclosing the window): an inverted y window draws only row CLIPMINY, and an inverted x window only column CLIPMAXX. That is the rectangle clipped to the window with CLIPMAXY raised to CLIPMINY and CLIPMINX lowered to CLIPMAXX. Both fill modes behave this way. Modelled.
- **Other shapes** (open, not modelled): with x inverted, a triangle fills [CLIPMAXX, CLIPMINX] on rows where its left edge is left of CLIPMINX, and only CLIPMAXX on the row where that edge crosses it. A diagonal line fills whole rows (at least the 96-pixel dump box) where it passes x = CLIPMINX and CLIPMINX + 1, and nothing elsewhere. A horizontal line draws CLIPMAXX only. With y inverted, a triangle and a line draw nothing. Line 1362 is such a triangle.

**Checksum oracle.** Where the simulator's pixels already match, the GX's exact status values can be read back from its checksums: vary only the status records of the sim's raw output until the CRC matches. That is how the BLITSTATUS verdicts above were found without fetching raw data.

**MISC buffer fields** (regs test 0; 512 writes probed, all modelled): on this single-buffered GX, BWRITE0 14:13, BWRITE1 12:11, BREAD 10:9 and BDISP 8:7 are not what is stored. There are three 2-bit states, read at 13:12, 11:10 and 9:8. Each is set by the written bit pair at its own position: low bit 1 gives 01, else high bit 1 gives 10, else the state is kept. Bits 14 and 7 read 0. Nothing else depends on them. Bit 19 (the vblank latch) is set by vertical retrace, so it varies from read to read.

**Per-process state:** the SunOS cgsix driver gives each process its own FBC context, so state set by one `cg6vec io` run is gone in the next.

**Font rows:** a colour8 FONT row with x1 < x0, written back to back eight times, held the SBus until it timed out. That crashed the SPARCstation 1+ (watchdog reset). libpixrect never does this.

### In the 3/60 (2026-12-13)

The first CG6 build in hardware (12131502), in the author's 3/60 with PROM 3.0.1 and the GENERIC SunOS 4.1.1_U1 kernel, which already has `cgsix0 at obmem 7 csr 0xff000000`:
- The PROM console and the kernel came up on it; the kernel reported `cgsix0`. Text and OpenWindows drew correctly.
- **The whole picture flickered on every console scroll and every large OpenWindows redraw.** A scroll is one full-screen blit. The engine shares SDRAM port A with the host and asks again within two clocks of each word, and port A always went before the video fetch, so the fetch waited for the whole blit. `tb_cg6` now checks `underrun` (it was set by its own rectangle tests already) and measures the fix: a line fetch took up to 3658 clocks against an 1458-clock line, and takes at most 727 with `sdram.v`'s `B_WAIT` = 64 (a video request waits at most 64 clocks). Build 12131601.
- The cost: a font row that meets a line fetch takes longer, and the next FONT write is held until it is done, up to 6.0 µs (2.85 µs before). The 3/60's bus timeout is not documented. The vec bench's host now waits 10 µs before it calls a device absent, and prints the longest holds. (The timeout turned out to be about 3.2 µs, and these holds broke SunView: see below.)
- With 12131601 the flicker is gone (the author, 2026-12-13), and `cg6vec run all 1` on the 3/60 (50 minutes, no timeouts, no bus errors) gives the same checksum as the simulation in all 14,569 tests, the failing ones included: against the GX, everything matches except the known 60 blits, line 1362 and the 65 TEC register tests. The results are in `fpga/hosttest/cg6/results/p4_3_60_v1_s1.txt`. The first run differed in 1919 queue tests: Sun's 68020 cc evaluates function arguments right to left, so `s_queue`'s `vtx(t, 0, near(...), near(...), rn(2))` drew its random numbers in another order and the 3/60 played other tests. `cg6vec.c` now takes them into variables first; every suite generates byte for byte as before on the Mac and the SPARCstation.
- **The OpenWindows 2.0 logo and solitaire's drag outlines were missing** with 12131601. xnews draws NeWS paths through the TEC, whose arithmetic that build doesn't have; the GX has no overlay plane.
- **Build 12132352, with the TEC (2026-12-14):** the logo and solitaire's drag outlines appear and look right (the author). On the 3/60:
  - `regs`: all 113 tests match the GX.
  - The six TEC suites give the same checksum as the simulation in all 8,100 tests. Against the GX they differ only in the model's known gaps: 6 tdot and 161 tmv tests.
  - The ten drawing suites give the same checksums as 12131601 on the 3/60 in all 14,456 drawing tests, so the timing changes to the engine (section 4) changed no drawing. Against the GX: the known 60 blits and line 1362.
  - No timeouts in any suite.
  - **sundiag's `cg6test`** (1.13, 12/29/89) passes, run three times from the serial console with no window system: `/usr/diag/sundiag/cg6test v p`, "Stopped successfully", exit 0, 28.5 s of CPU a pass. Its subtests are the FBC, the TEC, lines, polygons, blits, a sine test, the colour map and a TEC 3D render. They draw through a mapping of the FBC, the TEC and the frame buffer (offset 0x70000000, 1130496 bytes), and report a failing pixel with its expected and actual values. The author watched the tests draw correctly.
  - The TEC suites read STATUS, whose low bits keep the last draw's history: 0x00018911 after a visible draw, 0x0001A414 after a hidden one, 0x00019212 after the ten drawing suites (2026-12-14), 0 from reset in the simulation. The GX run, the 3/60 run and the simulation each started from a different one. Compare the TEC suites with those bits made equal (rewrite the raw `V 0010` reads), or the checksums of all five non-drawing suites differ.

### The 3/60's bus timeout (2026-12-14)

- **SunView's `cursor_demo` and `canvas_demo` took bus errors** with 12132352 (the author). The other SunView demos looked right. `cursor_demo` faulted at startup and dumped core on quit; `canvas_demo` dumped core at startup.
  - Both cores stop in libpixrect's `cg6_rop` (libpixrect.so.2.11 at 0xdcca000; the PCs are `cg6_rop`+0x680 and +0x68c). That is the loop that draws a 1-bit image as FONT rows: X0, X1 = X0+31, Y0, then the row's FONT words, never waiting for the engine. The faulting instructions are a write to X1 and a FONT write.
  - With XOR, each 32-pixel word is 8 SDRAM reads and 8 writes. The engine did them one word at a time, about 186 clocks (2.3 µs), and up to 5.7 µs when a video line fetch came between. The next write is held all that time.
- **The 3/60 gives up on a bus cycle after about 3.2 µs.** U107, the RESET PAL (1595-01), has a 6-bit counter clocked by the 20 MHz CPU clock. It counts while the cycle is in state S5 (C.S5- from the U114 cycle-state chain) and asserts BERR.T- at all ones, after 64 clocks.
  - Sources: the author's 3/60 project: its decompiled `1595-01.EQN` and the board netlist.
  - The Sun-3 architecture manual leaves on-board timeouts to the implementation; it gives only the VMEbus's (at least 100 µs).
  - The CG4 never holds a cycle that long, and before the TEC nothing on the CG6 drew this way often enough to show.
- **A second fault:** `p4_bus.v` didn't notice a cycle the CPU had given up on. The card's late answer then drove DSACK into the next cycle, whichever device it was for.
- **The fix (build 12142104, `build/cg6burst`, flashed 2026-12-14):**
  - **Bursts:** the engine moves memory in bursts (`sdram.v` `A_BURST`). A span's destination words, when a written plane depends on them, are read into a span buffer in one burst. The output words are computed a word a clock back into it, then written in one burst. A blit's source row comes into the line buffer the same way. Bursts stop at 32 words and at 256-word SDRAM rows.
  - **Abandoned cycles:** `p4_bus.v` `ABORT_SAFE` ends a cycle the CPU has given up on without DSACK, and without enabling U8 if it was a read.
  - **The CG4:** both are parameters that default to the old behaviour. With those defaults yosys proves `sdram.v` and `p4_bus.v` equivalent to the old ones (`equiv_make`/`equiv_induct`), so the CG4 is unchanged.
  - **Results in simulation:**
    - All 15,369 tests of the ten drawing suites and tauto give the same checksums as before, and so do the other five TEC suites (7,300 tests).
    - The longest write in the font suite went from 5,725 to 1,478 ns. `cursor_demo`'s pattern went from 5,688 to 2,083 ns, with 8 of 400 rows over 1 µs.
    - The longest line fetch went from 726 to 788 clocks of a 1458-clock line.
  - **New tests:**
    - The vec bench counts cycles over 2.5 µs, and its host can give up on a cycle (`to_ns`, 3200 for the 3/60).
    - `tb_cg6` draws `cursor_demo`'s pattern and fails on any cycle over 2.5 µs. It also abandons a FONT write held behind a busy engine and checks that the next read gets its own data. Then it gives up on a read and on a write at every point of the cycle (4 ns steps) and checks the cycles after.
    - Both new tests fail on 12132352's RTL. With the old `p4_bus.v`, the read after the abandoned write gets 0xFFFFFFFF: the stale DSACK.
  - **In the 3/60 (2026-12-14):** SunView and its demos, `cursor_demo` and `canvas_demo` included, and OpenWindows and its demos all run without a fault (the author). `cg6vec run regs 1` matches the GX on all 113 registers, with no timeouts. The ten drawing suites (regs first, 65 minutes) give the same checksums as 12132352 on the 3/60 in all 14,456 drawing tests, with no timeouts, so the bursts changed no drawing in hardware either. Against the GX: the known 60 blits and line 1362.
    The six TEC suites (4 minutes) give the same answers as 12132352 and the simulation in all 8,100 tests, with no timeouts: `tauto` checksum for checksum, and the five others once their STATUS reads carry this run's starting history, 0x00019212 (found by search: the one value that matches, and it matches all 7,300).
- **Why the suites never timed out on the 3/60:** `cg6vec` interprets its vector file, so its accesses come microseconds apart and the engine has mostly finished before the next one. libpixrect's loops write back to back. The simulated host does too, so the simulation's holds are the ones to trust.
- **The TEC's speed.** Through build 12142104 the TEC ran its dot products one term at a time and held a 4×4 vertex with VDC and the divide for about 500 clocks (6 µs).
  - In tmv, 479 writes were held over 2.5 µs, the longest 6.3 µs, mostly VDC and vertex writes. In tclip, the longest read was 2.65 µs.
  - xnews draws 2D (about 1.1 µs), and cg6test passed, but a program that sent 3D vertices back to back would have taken bus errors.
  - **The GX's TEC was 2–4 times faster** (measured 2026-12-14 with `fpga/hosttest/cg6/tectime.c`; output in `results/gx_tectime.txt`). The program sends the same vertex or COMMAND 100,000 times back to back and times the loop. The GX's own TEC time lies between its loop time and that time less a plain write (403 ns).
  - **The GX holds too:** a STATUS read straight after a vertex never showed BUSY or FULL, in 300,000 reads after 3×2 vertices and 300,000 after the heaviest, and spinning on BUSY never spun. It holds the read until the TEC is done, as the board does. So the board's behaviour was right and only its speed was wrong.
  - **The TEC was rewritten for speed (2026-12-15).** It is now a pipeline, a term a clock (`rtl/cg6/cg6_tec.v`'s header): up to four dot products run interleaved, each with its own accumulator context. Results go straight to their registers. The divide is a chain of small groups on a forwarding register, started on w while the MV's other columns finish. The clip check has its own comparator. It gives the same answers as before, bit for bit: the six suites (0 of 8,100 differ from the model), the three divide probe sets (raw output identical to the old RTL), `tb_cg6`, `tb_core` and `tb_p4`. In simulation, regs, the ten drawing suites and tauto give the same checksums as before in all 15,369 tests (regs = GX in all 113).
  - It beats the GX's lower bound in every case. The board's figure is the TEC's busy time in `tb_cg6vec` (12.35 ns a clock); the old one is its longest bus hold for the same sequence.

    | Case | GX loop, ns | GX less a write | Old TEC, held ns | TEC now, busy ns (clocks) |
    |---|---|---|---|---|
    | write DATA60 / read STATUS | 403 / 558 | | 379 / 355 | 379 / 355 (bus cycle) |
    | 3×2 x (xnews 2D), int or float | 650 | 247 | 873–911 | **222** (18) |
    | 4×4 x | 911 | 508 | 2,108 | **320** (26) |
    | 4×4 + clip | 1,170 | 767 | 2,553 | **543** (44) |
    | 4×4 + VDC | 1,213 | 810 | 3,071 | **506** (41) |
    | 4×4 + divide + VDC + clip (z, w, y, x: 2,528) | 1,820 | 1,417 | 6,219 | **1,197** (97) |
    | COMMAND1 1×1 / 4×4 | 564 / 1,127 | 161 / 724 | 379 / 1,997 | **123 / 308** (10 / 25) |

  - The longest holds now: in the six suites, 1.12 µs on a write (tmv) and 615 ns on a read (tauto). After the heaviest vertex, the next access waits at most 1.26 µs. All are well under the 3/60's 3.2 µs.
  - **On the 3/60 (build 12151038, 2026-12-15):** the five TEC suites give the simulation's checksums in all 7,300 tests, with STATUS's history bits made equal (they started from 0x0001A414). tauto and regs give the same checksums as 12142104. No timeouts in any suite.
  - tectime on the 3/60 (N 1,000,000; ns a write, the 3/60's own loop included): one vertex write 940 in every case up to 4×4 with VDC (the TEC is done before the 68020 writes again), 4×4 with divide, VDC and clip 1,260, its z,w,y,x 3,160, COMMAND1 1,940. A STATUS read costs 1,440 and a register write 1,480. The GX does the heaviest vertex in 1,820 ns with the SPARCstation's faster CPU. A poll after every heavy vertex never saw BUSY: the card holds the read until the TEC is done.
  - The 3/60's clock ticks every 20 ms (tectime's step test says 1 µs), so short runs come out in whole microseconds: use N of a million.

### Not pinned down by any document or Sun software

These need a real GX to settle; an SBus GX is register-compatible. The FBC manual's §3.3–3.4 and chapter 4 are missing from the only scan.
- non-rectangular draws in an inverted clip window (line 1362), and blits with unequal source and destination sizes;
- the TEC's arithmetic is now fitted (section 2), except negative w in the divide, the divide with fewer than 4 columns, and COMMANDs whose C overlaps A or B;
- PICK mode, LINEAR/HRMONO saturation, and when the FBC reports "software must draw".

## 3. Sources

- **Documents and other implementations** (the author's archive):
  - the Priem FBC manual (`Sun_GX_FBC_Jan1988.pdf`);
  - the TEC and cursor manual (`Sun_GX_TEC_Jan1988.pdf`);
  - 800-5114-10 and the LSI L64845 manual;
  - Priem/Malachowsky patents US5038309 (TEC numbers), US5142668 (index loading), US5157764 (test window) and US4958146 (raster-op mux);
  - Romain Dolbeau's SBusFPGA (SBus TurboGX, rectangles only, no TEC);
  - **the MiSTer Sun-3 core** (MiSTer-devel's `Sun-3_MiSTer`, GPL-3.0). Its `docs/cg6.md` is a GX spec checked against Sun's 68020 libpixrect, the PROM and xnews 2.0. It also has a C model of the card (`tools/cg6model`) and RTL (`rtl/sun3/sun3_cg6*.sv`). Its GX runs SunOS 4.1.1, SunView and OpenWindows 2.0 on an emulated 3/60. It leaves out the TEC's divide, VDC multiply, clip planes and exceptions; PICK; LINEAR/HRMONO; and COMMAND2–4.
- **Sun's software** (the author's archive):
  - the 3/60 boot PROM images (3.0.1 is the only one with CG6 support);
  - the sun3 4.1.1 driver (`sys/sundev/cgsix.c`);
  - the 4.1.3 sundiag cg6 tests (`diagnostics/sundiag/tests/cg6/`).
- **Not used:** MAME's `cgsix.cpp` is an untested SBus TurboGX with no lines, polygons, clipping or TEC, and it ignores the plane mask. Use it for register names only.

## 4. FPGA budget

### Our core, measured (2026-12-15)

`make CARD=cg6 B=build/cg6tec` (seed 1), placed and routed with nextpnr-himbaechel: build 12132352. It has everything in section 2, the TEC included, except PICK's test window and LINEAR/HRMONO. It was flashed on 2026-12-14 (section 2, "In the 3/60").

Build 12142104 (`build/cg6burst`, seed 1, flashed 2026-12-14) adds the engine's SDRAM bursts and the bus abort handling (section 2, "The 3/60's bus timeout"). It uses 19,066 logic positions (92%: 14,956 LUT4 and 4,110 ALUs), 7,788 FF and 12 BSRAM (the span buffer is the new one); clk makes 93.4 MHz and pclk 126.8 MHz. The CG4 built from the same source makes clk 117 MHz with the same 2,107 FF.

Build 12151038 (`build/cg6tec2`, seed 5, 2026-12-15) has the rewritten TEC (section 2, "The TEC's speed"); it was flashed into the 3/60's card on 2026-12-15 and passes there (section 2). The table is for it. The TEC takes 3,574 positions placed, against the old one's 2,963.

| Resource | Used | Of | |
|---|---|---|---|
| Logic positions (nextpnr's LUT4 + ALU) | **19,294** | 20,736 | 93%: 10,754 LUTs, 4,042 pass-through LUTs, 4,188 ALUs, 310 for LUT RAM |
| FF | 8,072 | 15,552 | 52% |
| BSRAM | 14 | 46 | the TEC's register file is four (two copies, so two read ports) |
| LUT RAM (RAM16SDP4) | 41 | 648 | the TEC's accumulator contexts are nine |
| DSP (MULT18X18) | 4 | 48 | the TEC's 32×32 multiply |
| clk (engine, TEC, SDRAM, bus) | **94.9 MHz** | needs 81 | met, 17% margin |
| pclk | 122.3 MHz | needs 75.6 (constraint 108) | met |

**How full it is.** A tile has 8 logic positions, and an ALU takes one: slot k holds LUT k or ALU k, never both (checked on the placed netlist). nextpnr's `LUT4` line counts the LUTs, pass-throughs included, and LUT RAM, but not the ALUs, so the logic in use is LUT4 + ALU. This section used to say the opposite, and the percentages from it were LUT4 alone. Corrected: 12131601 was 76% full (the figure it was first given), 12142104 92%, 12151038 93%. In 12151038's placement, 2,580 of the 2,592 logic tiles hold logic and 1,755 are full. With the old TEC, early builds (about 71% by LUT4 alone) failed often: about one seed in three could not be legalised, and the rest made 45–78 MHz. These changes brought it to 89–94 MHz on five seeds of six (2026-12-14), all checked against the full drawing regression and the TEC suites:
- the TEC's clip comparator in three stages, its add/subtracts as one carry chain each, and the register file's output only into registers;
- the engine's clip window clamped to the frame buffer once a command, so each clamp is one comparison;
- a polygon row's X(y − ½) registered in its own state (P_QL, one more clock a row), and the y-major carry registered a state early;
- the pattern row rotated by alignx once a span, and the blit's source word kept apart (`keep`) from the font and pattern words.

The seed matters at this fill. At 92–93% about half the seeds fail to legalise: 3 of 8 for 12142104's netlist, 5 of 8 for 12151038's (seeds 1–4 and 8). Others place but miss 81 MHz. The CG6 does not use the build stamp, so the same sources give the same netlist (a rebuild of 12151038 in another folder is identical cell for cell), and the same seed gives the same result. Any edit can reshuffle the netlist, though. The same TEC logic built from a copy of the tree, with one comment different, came out 74 LUTs apart and placed on different seeds.

So the CG6 build places through `fpga/place_seeds.sh`. It tries `SEED` first (default 5, the best for 12151038: 94.9 MHz). If that fails, it tries every seed in `SEEDS` (default 1–8) at once and keeps the one with the fastest clk that passes. The other seeds' logs stay in `build/cg6/seeds/`, and it prints the seed to use as `SEED` next time. A run still going after `PLACE_LIMIT` seconds (1800) is stopped, because a failing legaliser sometimes searches for ever. If no seed passes, try more (`SEEDS="9 10 11 12"`), then the paths above. `--placer-heap-beta 0.8` rescued one of four failed seeds; a larger `--placer-heap-cell-placement-timeout` value means fewer attempts, not more.

**The synthesis target.** abc9 (synth_gowin's LUT mapper) maps for the least depth, then saves area only on paths shallower than the design's deepest one. So that path, wherever it is, sets the area of everything else. The old TEC's divide seed (a 31-bit leading-one search, then a barrel shifter) was the deepest path, at about 12.6 ns in abc9's units. Making it shallow dropped the target to 11.6 ns and grew the rest of the design by 820 positions. The CG6 Makefile now runs synth_gowin's LUT mapping with a fixed target, `abc9 -D 13300` (`ABC9_D`, ps of abc9's own LUT and carry delays, no routing). With it the final TEC source is 19,216 positions instead of 20,509 (whole design, before the build stamp). 16 ns saves 186 more, but the critical paths move into the FBC (86.7 MHz); 13.3 ns gives 85–95 MHz. The CG4 still uses plain synth_gowin.

Synthesis per block (yosys, not flattened; placement adds pass-through LUTs in front of flip-flops it cannot pair with their driver):

| Block | LUT | ALU | FF |
|---|---|---|---|
| `cg6_engine` (spans, raster op, lines, polygons, blits, font) | 4,641 | 2,170 | 3,076 |
| `cg6_tec` (register file, pipelined multiply-accumulate, divide chain, clip comparator, sequencer; 2026-12-15) | 2,846 | 416 | 1,415 |
| `cg6_fbc` (registers, vertex queue, clip check) | 2,100 | 464 | 1,223 |
| `cg6_core`, `cg6_thc`, `cg6_cursor`, `cg6_decode` | 652 | 32 | 355 |
| shared: video, bt458, sdram, p4_bus, TMDS, LED, top | 1,875 | 512 | 1,933 |

The TEC is a dedicated datapath, not the PicoRV32 firmware once planned (section 2, "TEC arithmetic"). It is four 18×18 DSPs and a block-floating accumulator in a pipeline, a term a clock, with four accumulator contexts. Each operation is a sequence of dot products.

Still to add: PICK's test window, and LINEAR/HRMONO. These are comparators and span-unit changes, a few hundred cells. If area or timing gets hard again, there is still room without dropping features:
- the FBC's guard-band tests in 18 bits instead of 32 (exact whenever no coordinate is out of range, the only time they count; about 170 cells);
- step the four polygon edges one at a time, not in parallel;
- keep the pattern and the vertex registers in BSRAM.

The first build failed timing at 55 MHz because of single-cycle set-up arithmetic. The rule now is **at most two carry chains per clock**. Set-up, which runs once per primitive or per polygon row, is spread over extra states. Indexed vertex writes take one more clock, with the base registered before the add. Two more rules came from the TEC builds:
- a BSRAM's output (2.3 ns to data) goes into a register or through one mux, never into arithmetic;
- abc9 maps for delay, so a small change can move a block's LUT count by hundreds. Compare variants by synthesising the whole design at the Makefile's fixed target and counting LUT4 + ALU after packing (`nextpnr-himbaechel ... --pack-only`), not one module;
- a flip-flop fed by anything but the LUT or ALU in its own position (another flip-flop, a DSP, a BSRAM, a MUX2) gets a pass-through LUT, a whole position. Plain register copies are not free: the TEC's 64-bit clip operand copies and its divide's copies of the MV results went for this.

### MiSTer GX, for comparison

The MiSTer GX RTL, synthesized as written for the GW2A with yosys (`yosys -m slang`, `read_slang --allow-use-before-declare`):

| Block | LUT4 + ALU | FF | Notes |
|---|---|---|---|
| Drawing engine | 8,700 | 3,378 | 16-pixel datapath, built for MiSTer's 16-bit SDRAM bursts |
| Registers, FHC/THC, cursor | 7,120 | 1,754 | cursor planes in flip-flops; a large readback mux |
| TEC (xnews's 2D subset) | 2,489 | 796 | one IEEE single multiply-add |
| **Total** | **18,309** | **5,928** | plus 7 BSRAM and 2 DSP |

Add about 3,500 for the shared board logic, and that design does not fit as written.

## 5. Plan

Each stage is checked in simulation, then on the 3/60 with host test programs in `fpga/hosttest/cg6/`.

**Status (release 1.0.0):** stages 1 to 4 are done and run on the 3/60 (section 2, "In the 3/60"). Of stage 5, the TEC's 3D path and exceptions, sundiag and XGL are done; PICK, LINEAR/HRMONO and the test window are still to do, and PHIGS hasn't been tried.
- `sim/cg6/tb_cg6.v` passes. It replays the PROM's set-up and checks every primitive against a reference frame buffer. The polygon reference is the GX's quadrilateral rule (section 2, "What gets drawn"); it used to be libpixrect's `pr_polygon2.c`, which the GX does not follow.
- `fpga/hosttest/cg6/cg6vec` is a differential test set: 14,569 numbered tests, one CRC each. It runs the same tests on a real SBus GX (the reference), on this board in the 3/60, and in simulation (`sim/cg6/tb_cg6vec.v`, `make vec`). Its README has the workflow.

1. **PROM console:**
   - generic decode for the CG6 map;
   - FHC/THC with a live VSYNC bit;
   - the DAC on D31:24;
   - ROM space that acknowledges;
   - full FBC register readback;
   - rectangle fill, COLOR1 font and blits;
   - a colour-only scan-out.
2. **SunOS `cgsix0`:** the retrace interrupt, MISC bit 19, the context-switch registers (the TEC's data registers through INTRNL0 and INTRNL1), and the hardware cursor.
3. **OpenWindows:** lines, points, polygons, pattern, masks, clip, raster offset, COLOR8 font, and the TEC.
4. **SunView and pixrect.**
5. **The rest of the original:** PICK, LINEAR/HRMONO, the test window, the TEC's 3D path and exceptions, sundiag, XGL/PHIGS.

## 6. Open questions

- **Licence:** the MiSTer core is GPL-3.0. Porting its RTL or C model would make the CG6 gateware GPL-3.0.
- **A real GX** is the reference: a SPARCstation 1+ with an SBus GX. Its results are in `fpga/sim/cg6/golden/`.
- **Register readback details** are settled: all 113 `cg6vec regs` tests match the GX (2026-12-13). The TEC's MV keeps 0xF73F, so 0xAAAA reads back 0xA22A as sundiag expects. VDC keeps 0xF13F. Data with VDC type 0 is an integer (section 2).
- **The Sun's kernel configuration:** it needs `cgsix0` and `/dev/cgsix0`.
