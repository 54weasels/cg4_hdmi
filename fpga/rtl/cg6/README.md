# rtl/cg6: the CG6 (GX) core

`../../../docs/cg6.md` has the specification, sources, FPGA budget and plan. `../common/top.v`
instantiates `cg6_core.v` when the build defines `CARD_CG6` (`make CARD=cg6`).

| File | What it is |
|---|---|
| `cg6_core.v` | Same ports as `../cg4/cg4_core.v`. It has the shared P4 sequencer (`../common/p4_bus.v`), the register shadow, the SDRAM arbiter, scan-out (`../common/video.v` with `PLANES=0`) and the RAMDAC. |
| `cg6_decode.v` | The GX P4 map: DAC, DHC, ALT, FHC/THC, ROM, FBC/TEC and DFB. Every region is a 32-bit port, so the lanes come from `../common/p4_lanes.v`. |
| `cg6_thc.v` | The FHC config and ID, plus the THC: HCMISC (vsync, interrupt, video enable), timing registers and cursor position. |
| `cg6_cursor.v` | The 32×32 two-plane hardware cursor, overlaid on scan-out. |
| `cg6_fbc.v` | FBC registers: attributes, the vertex queue, DRAWSTATUS/BLITSTATUS/FONT command start, CLIPCHECK and STATUS. |
| `cg6_engine.v` | The drawing engine, 4 pixels per SDRAM word. It draws points, lines, rectangles, 3/4-vertex polygons, blits and COLOR1/COLOR8 font rows. It applies the raster op, plane and pixel masks, pattern and clip. A span moves through SDRAM in bursts of up to 32 words: the destination words it needs are read into a span buffer, the output is computed a word a clock, then written out. |
| `cg6_tec.v` | The TEC, bit for bit as `../../hosttest/cg6/analysis/tecmodel.py`, and faster than the GX's in every case measured: 36-bit data registers in BSRAM (two copies, so two read ports), and a pipeline that takes a term a clock: a 32×32 multiply on four DSPs, then a byte-normalising accumulator with four contexts, so a COMMAND's, MV's or VDC's dot products run interleaved. The divide is a chain of small dot-product groups. The clip check has its own comparator. A sequencer runs COMMAND, the vertex transform (MV), clip check, VDC, the divide and autoload. COMMAND and X writes are posted; `cg6_core.v` holds FBC and TEC accesses while it runs and does autoload's FBC writes. |

Register reads not answered by a block come from the shadow copy in `cg6_core.v`.

The test bench is `../../sim/cg6/tb_cg6.v` (`make tb_cg6` in `../../sim`).
