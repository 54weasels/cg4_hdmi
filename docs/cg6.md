# CG6 (GX) on the CG4-HDMI board

**Goal:** the same board, built with `make CARD=cg6`, is a P4 GX: Sun's "Lego", `cgsix`, boards 501-1374, 501-1505 and 501-1532. Host software must not be able to tell it from the original. That covers the boot PROM, the SunOS 4.1.x kernel, pixrect and SunView, OpenWindows, X11, sundiag, and XGL/PHIGS.

The order of work is OpenWindows first, then SunView. The CG4 stays buildable and unchanged (`make`, the default).

**Status (2026-12-11):** analysis done, source tree split (`fpga/rtl/common`, `cg4`, `cg6`), no CG6 gateware yet.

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
  - It also saves TEC MV, CLIP and VDC, and DATA00–63 **twice**: once with VDC = 0x8000 and once with 0xA000, the TEC's two internal banks.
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

The first CG6 build in hardware (12131502), in the user's 3/60 with PROM 3.0.1 and the GENERIC SunOS 4.1.1_U1 kernel, which already has `cgsix0 at obmem 7 csr 0xff000000`:
- The PROM console and the kernel came up on it; the kernel reported `cgsix0`. Text and OpenWindows drew correctly.
- **The whole picture flickered on every console scroll and every large OpenWindows redraw.** A scroll is one full-screen blit. The engine shares SDRAM port A with the host and asks again within two clocks of each word, and port A always went before the video fetch, so the fetch waited for the whole blit. `tb_cg6` now checks `underrun` (it was set by its own rectangle tests already) and measures the fix: a line fetch took up to 3658 clocks against an 1458-clock line, and takes at most 727 with `sdram.v`'s `B_WAIT` = 64 (a video request waits at most 64 clocks). Build 12131601.
- The cost: a font row that meets a line fetch takes longer, and the next FONT write is held until it is done, up to 6.0 µs (2.85 µs before). The 3/60's bus timeout is not documented. The vec bench's host now waits 10 µs before it calls a device absent, and prints the longest holds.
- With 12131601 the flicker is gone (user, 2026-12-13), and `cg6vec run all 1` on the 3/60 (50 minutes, no timeouts, no bus errors) gives the same checksum as the simulation in all 14,569 tests, the failing ones included: against the GX, everything matches except the known 60 blits, line 1362 and the 65 TEC register tests. The results are in `fpga/hosttest/cg6/results/p4_3_60_v1_s1.txt`. The first run differed in 1919 queue tests: Sun's 68020 cc evaluates function arguments right to left, so `s_queue`'s `vtx(t, 0, near(...), near(...), rn(2))` drew its random numbers in another order and the 3/60 played other tests. `cg6vec.c` now takes them into variables first; every suite generates byte for byte as before on the Mac and the SPARCstation.
- **The OpenWindows 2.0 logo and solitaire's drag outlines are missing.** xnews draws NeWS paths through the TEC, whose arithmetic is not built yet; the GX has no overlay plane.

### Not pinned down by any document or Sun software

These need a real GX to settle; an SBus GX is register-compatible. The FBC manual's §3.3–3.4 and chapter 4 are missing from the only scan.
- non-rectangular draws in an inverted clip window (line 1362), and blits with unequal source and destination sizes;
- the TEC's 36-bit internal arithmetic: rounding, saturation and exceptions. Patent US5038309 gives only the format;
- PICK mode, LINEAR/HRMONO saturation, and when the FBC reports "software must draw".

## 3. Sources

- **On snowball** (`ssh snowball`, read-only):
  - the Priem FBC manual (`first_party/P1_HW/sun3/arch_manual/Sun_GX_FBC_Jan1988.pdf`);
  - the TEC and cursor manual (`third_party/P1_HW/sun4/datasheet/Sun_GX_TEC_Jan1988.pdf`);
  - 800-5114-10 and the LSI L64845 manual;
  - Priem/Malachowsky patents US5038309 (TEC numbers), US5142668 (index loading), US5157764 (test window) and US4958146 (raster-op mux);
  - Romain Dolbeau's SBusFPGA (SBus TurboGX, rectangles only, no TEC);
  - **the MiSTer Sun-3 core** (`third_party/P3_SYS_SW/sun3/emulator/MiSTer-devel_Sun-3_MiSTer.tar.gz`, GPL-3.0). Its `docs/cg6.md` is a GX spec checked against Sun's 68020 libpixrect, the PROM and xnews 2.0. It also has a C model of the card (`tools/cg6model`) and RTL (`rtl/sun3/sun3_cg6*.sv`). Its GX runs SunOS 4.1.1, SunView and OpenWindows 2.0 on an emulated 3/60. It leaves out the TEC's divide, VDC multiply, clip planes and exceptions; PICK; LINEAR/HRMONO; and COMMAND2–4.
- **On this Mac:**
  - the 3/60 PROM images (`~/Documents/sun/3_60/bootprom/Sun360/Roms/`, 3.0.1 is the only one with CG6 support);
  - the sun3 4.1.1 driver (`~/Documents/sun/sunos_sources/4.1.1/SCCS_DIRECTORIES/sys/sundev/cgsix.c`);
  - the 4.1.3 sundiag cg6 tests (`~/Documents/sun/sunos_sources/4.1.3/diagnostics/sundiag/tests/cg6/`).
- **Not used:** MAME's `cgsix.cpp` is an untested SBus TurboGX with no lines, polygons, clipping or TEC, and it ignores the plane mask. Use it for register names only.

## 4. FPGA budget

### Our core, measured (2026-12-13)

`make CARD=cg6`, placed and routed (nextpnr-himbaechel): build 12131601, with every rule from the GX probes of 2026-12-13 and the video fetch's turn at the SDRAM. Everything in section 2 is included except the TEC's arithmetic, PICK's test window, and LINEAR/HRMONO. This is the engine that draws every primitive as the GX's quadrilateral (section 3):

| Resource | Used | Of | |
|---|---|---|---|
| LUT4 + ALU (one logic cell each) | 11,904 + 3,826 = **15,730** | 20,736 | 76% |
| FF | 6,514 | 15,552 | 42% |
| BSRAM | 10 | 46 | 21% |
| LUT RAM (RAM16SDP4) | 32 | 648 | |
| DSP | 0 | 48 | the edge set-up divides now, it no longer multiplies |
| clk (engine, SDRAM, bus) | **84.1 MHz** | needs 81 | met, 4% margin |
| pclk | 126 MHz | needs 75.6 (constraint 108) | met |

The 2026-12-11 build, before the quadrilateral engine, measured 15,190 cells, 6,042 FF and 87.1 MHz. Its critical path is now the line buffer's BSRAM output (2.3 ns to data) through the blit's funnel shift into the source register. It has no carry chain, so the two-chain rule doesn't catch it. If a later build fails timing, register the line buffer's output first: one more clock per blit word.

Synthesis per block, from the 2026-12-11 build. These figures are about 20% below the placed ones, because placement adds pass-through LUTs in front of flip-flops it cannot pair with their driver:

| Block | LUT | ALU | FF |
|---|---|---|---|
| `cg6_engine` (spans, raster op, lines, polygons, blits, font) | 4,142 | 2,165 | 2,676 |
| `cg6_fbc` (registers, vertex queue, clip check) | 2,081 | 274 | 1,235 |
| `cg6_core`, `cg6_thc`, `cg6_cursor`, `cg6_tec` (store only), `cg6_decode` | 583 | 32 | 349 |
| shared: video, bt458, sdram, p4_bus, TMDS, top | about 2,100 | about 560 | about 1,990 |

Still to add:
- **the TEC's arithmetic**, firmware on a PicoRV32 (measured alone: 1,450 LUT4, 600 FF, one DSP), plus its program store in BSRAM;
- PICK's test window, and LINEAR/HRMONO. These are comparators and span-unit changes, a few hundred cells.

**Projected: about 18,000 of 20,736 logic cells (about 87%). A full CG6 fits, but tightly.** If routing or timing gets hard at that fill, area can come back without dropping features:
- step the four polygon edges one at a time, not in parallel (about 300 cells);
- move the polygon edge set-up (divide, multiply, octants) into the TEC firmware;
- keep the pattern and the vertex registers in BSRAM.

The first build failed timing at 55 MHz because of single-cycle set-up arithmetic. The rule now is **at most two carry chains per clock**. Set-up, which runs once per primitive or per polygon row, is spread over extra states. Indexed vertex writes take one more clock, with the base registered before the add.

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

**Status (2026-12-11):**
- Stages 1–3 are written, except the TEC's arithmetic. The TEC registers are stored and read back.
- `sim/cg6/tb_cg6.v` passes. It replays the PROM's set-up and checks every primitive against a reference frame buffer. The polygon reference is the GX's quadrilateral rule (section 2, "What gets drawn"); it used to be libpixrect's `pr_polygon2.c`, which the GX does not follow.
- Nothing has run on the 3/60 yet.
- `fpga/hosttest/cg6/cg6vec` is a differential test set: 14,569 numbered tests, one CRC each.
  - It runs the same tests on a real SBus GX (the reference), on this board in the 3/60, and in simulation (`sim/cg6/tb_cg6vec.v`, `make vec`).
  - Every suite plays end to end in simulation. Nothing has been compared with a real GX yet.
  - Its README has the workflow.

1. **PROM console:**
   - generic decode for the CG6 map;
   - FHC/THC with a live VSYNC bit;
   - the DAC on D31:24;
   - ROM space that acknowledges;
   - full FBC register readback;
   - rectangle fill, COLOR1 font and blits;
   - a colour-only scan-out.
2. **SunOS `cgsix0`:** the retrace interrupt, MISC bit 19, the context-switch registers (both TEC banks), and the hardware cursor.
3. **OpenWindows:** lines, points, polygons, pattern, masks, clip, raster offset, COLOR8 font, and the TEC.
4. **SunView and pixrect.**
5. **The rest of the original:** PICK, LINEAR/HRMONO, the test window, the TEC's 3D path and exceptions, sundiag, XGL/PHIGS.

## 6. Open questions

- **Licence:** the MiSTer core is GPL-3.0. Porting its RTL or C model would make the CG6 gateware GPL-3.0.
- **A real GX (P4 or SBus)** to measure the behaviour section 2 lists as undocumented. A SPARCstation with an SBus GX is being set up. `cg6vec` holds the tests, and its results will go into `fpga/sim/cg6/golden/`.
- **Register readback details**, which `cg6vec regs` will settle:
  - what TEC MV/VDC/CLIP keep (sundiag expects MV 0xAAAA to read back 0xA22A; ours keeps all 32 bits);
  - what STATUS reads after a write of 0;
  - TEC data with VDC type 0;
  - whether the THC cursor registers read back at all.
- **The Sun's kernel configuration:** it needs `cgsix0` and `/dev/cgsix0`.
