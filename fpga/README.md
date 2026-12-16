# CG4-HDMI gateware

Target: Tang Nano 20K (GW2AR-LV18QN88C8/I7). Spec: `../docs/architecture.md` (CG4) and
`../docs/cg6.md` (CG6, in progress).

The board can carry one of two cards, chosen at build time. Both use the same pins, clocks,
bus sequencer, SDRAM controller, RAMDAC and HDMI output (`rtl/common/`). Only the core differs:
`rtl/cg4/` is the CG4, `rtl/cg6/` the CG6 (GX). `CARD` defaults to `cg4`.

```
make                  # CG4 bitstream -> build/cg4/cg4_hdmi.fs (yosys + nextpnr-himbaechel + apicula)
make CARD=cg6         # CG6 bitstream -> build/cg6/cg6_hdmi.fs (SEED=5 first, else the best of SEEDS)
make load [CARD=...]  # program SRAM (volatile) over the module's USB
make flash [CARD=...] # program the module's flash, then read it back
make sim              # all testbenches (Icarus Verilog); make -C sim DUMP=1 ... also writes VCDs
make clean [CARD=...] # removes build/<card> only
```
The toolchain is OSS CAD Suite, expected at `~/Documents/oss-cad-suite` (override with `OSS=.../bin`).
Each build stamps its date and time into `build/<card>/build_id.vh`. The Sun can read the CG4's
stamp back with `hosttest/cg4dbg`; the CG6 does not use it.

The CG6 fills about 93% of the logic, and about half of all placement seeds fail at that fill.
So it places through `place_seeds.sh`: `SEED` first, and if that fails every seed in `SEEDS` at
once (`make CARD=cg6 SEEDS="1 2 3 4 5 6 7 8"`, the default), keeping the fastest that passes. It
prints the seed to give as `SEED` next time. docs/cg6.md section 4 has the details.

`build/cg4_hdmi.fs` and the other files directly in `build/` are build 12111840, the image
verified on the 3/60 on 2026-12-11, kept as it was committed. New builds go to `build/<card>/`.

## Status

The card works in a Sun 3/60 under SunOS 4.1, verified 2026-12-11 with build 12111840:
- boot PROM console and OpenWindows display without artifacts;
- `cg4test` and `cg4seq` pass on every region;
- `cg4dbg test` finds the video path right.

The tools are described in `hosttest/README.md`. How each problem was found is in
`../docs/build-history.md`, section 14.

## Modules

| File | What |
|---|---|
| `rtl/common/top.v` | PLLs (81 MHz system/SDRAM, its clock pin 90° ahead; TMDS PLL reprogrammed per mode), resets, pins, status LED; instantiates the card's core |
| `rtl/common/ws2812.v` | on-board RGB status LED driver |
| `rtl/common/p4_bus.v` | P4 slave sequencer for the multiplexed FD bus (U1-U8), card-independent: the card supplies the decode and answers a request port |
| `rtl/common/p4_lanes.v` | byte lanes of a 32-bit port (U1008-U1009 decompiled; the textbook 68020 table) |
| `rtl/common/bt458.v` | full Bt458: ADDR + R/G/B counter, palette, overlays, masks, command, test, pixel path |
| `rtl/common/sdram.v` | in-package SDRAM: host port (word, byte enables) + video burst port, refresh |
| `rtl/common/video.v` | 4 output modes, scaler, line prefetch, pixel unpack, V.INTY-, blink tick, debug capture (today with the CG4's planes) |
| `rtl/common/hdmi_tx.v` | TMDS encoders, OSER10, TLVDS_OBUF (DVI signalling) |
| `rtl/cg4/cg4_core.v` | the CG4: wires everything together; power-up test-pattern fill; bench debug registers |
| `rtl/cg4/cg4_bus.v` | the CG4's regions on the shared sequencer: colour, planes and Bt458 ports; Bt458 register select for both layouts |
| `rtl/cg4/cg4_decode.v` | U1005 region/DSACK decode, U1008-U1010 byte lanes (decompiled fuse maps), textbook plane lanes |
| `rtl/cg6/` | the CG6 (GX): see `rtl/cg6/README.md` |
| `cg4_hdmi.cst` / `.sdc` | pins (from `tools/design.py`) and clock constraints, for every card |

Resources and timing in build 12111840:
- 3045 LUT4 (14%), 2115 DFF, 6 of 46 BSRAM and both rPLLs;
- clk reaches 138 MHz after routing, for 81 MHz needed;
- pclk reaches 140 MHz, for 75.6 MHz needed (it is constrained at 108).

## Where the trace and the Sun disagreed

On each of these, the Sun's software or the bench test overruled the v1 netlist and the
decompiled PALs. `../docs/architecture.md` section 1 has the details.

- **Bt458 register select:** C0 = A11 | A2 and C1 = A10 | A3. This serves both the traced 0x400
  spacing and the 4-byte `struct bt_regs` layout that Sun software uses.
- **Overlay inputs:** OL0 = enable and OL1 = enable AND overlay. The trace has the planes the
  other way round.
- **Plane byte lanes:** these are textbook 16-bit port lanes. The decompiled U1010 term smeared
  console text. `EXACT_PLANE_LANES = 1` in `rtl/cg4/cg4_decode.v` restores it.

## SDRAM read timing

`RD_LAT = 3` in `rtl/common/sdram.v` was measured on the 3/60. It is not derived: the data of a READ
issued at clock t is captured at t+3. The derivation (CL 2, plus the clock edge on which the
SDRAM samples the command) gives t+4, and that is how it was built until 2026-12-11.

At t+4, each capture in a video burst took the next READ's word, so the whole picture sat one
word to the left. A single host read still came out right, because the released bus holds the
last value. So every host test passed, and the bare-board test pattern couldn't show it either.

Why the data arrives a clock early is not pinned down; the clock-pin phase after the ODDR is
the suspect. `hosttest/cg4dbg` can move each port's capture by a clock from the Sun. If the clock
or its phase ever changes, re-check with `cg4dbg test`.

## Testbenches (`sim/`)

`sim/common/` holds the 68030 host and board model (`p4_sig.vh`, `p4_host.vh`), the SDRAM model
and `tb_tmds`; `sim/cg4/` the CG4's benches and `sim/cg6/` the CG6's.

- **`tb_p4`**: a 68030 master with dynamic bus sizing, on a model of the board's buffers
  (U1-U8 with delays). It checks:
  - port sizes and no response off-card;
  - 600 random accesses against a reference model;
  - Bt458 register semantics and the pixel path, in both register layouts (+0x400 spacing as
    traced, and the +4 spacing of Sun's `struct bt_regs` with packed long accesses);
  - no FD contention;
  - DSACK and data released 15 ns after AS-.
- **`tb_core`**: the same host model on the whole core, with a timing-checked SDRAM model. It
  programs the palette and overlays, writes a picture, and compares every pixel of the HDMI-side
  output in all four modes. It also checks:
  - readback during video;
  - EN.VIDEO blanking and one V.INTY- per frame;
  - no line-fetch underrun and no SDRAM protocol violations;
  - the debug registers.

  The model's clock lags the controller's by 3 ns, which gives the latency measured on the
  bench. `iverilog ... "-DDBG_CTL=8'h0A"` starts it with the old capture point. That reproduces
  the 3/60's broken picture and fails.
- **`tb_tmds`**: decodes the encoder output back and checks the control codes and DC balance.

## Bench bring-up on a bare Nano 20K

No carrier is needed. The FD/AS/DS pins have internal pull-ups, so the bus reads as idle.
After `make load` the HDMI output should show 1152x900 at 60 Hz with an XOR test pattern
(power-up fill and grey palette). That confirms the PLLs, the SDRAM, the line fetch and HDMI,
but not the exact word alignment of the fetch (see above). The pattern is replaced by the host's
own picture once the card is in a Sun.

Before putting the module in a Sun, write the gateware to flash with `make flash`. Otherwise
it boots Sipeed's demo, whose LED chaser drives the shared buffer-enable pins and hangs the host.

## Output modes (MODE jumpers, J5.13 = pin 86 = MODE0, J5.19 = pin 53 = MODE1; GND = 0)

| MODE1:0 | Output | Pixel clock | Image | Bench |
|---|---|---|---|---|
| 11 (open) | 1152x900 @ 60, CVT-RB | 72.9 MHz | 1:1 | verified |
| 10 | 1280x1024 @ 50, CVT-RB | 75.6 MHz | 1:1 centred | verified |
| 01 | 1920x1080 @ 30 | 74.25 MHz | x1.2 nearest-neighbour, centred | verified |
| 00 | 1920x1080 @ 30 | 74.25 MHz | 1:1 centred | verified |

- **Switching:** the TMDS PLL is reprogrammed through its dynamic IDSEL/FBDSEL inputs (inverted
  static encoding, confirmed on the bench). A jumper change takes effect after about 20 ms, even
  while the board is running.
- **HDMI line-rate limit,** measured on the Nano 20K (TLVDS, apicula's fixed drive):
  - 0.74-0.76 Gb/s per lane: clean
  - 0.86 Gb/s: no signal
  - 0.92 Gb/s: shimmering, slow to lock
  - 1.08 Gb/s: no picture

  So the pixel clock must stay at or below about 76 MHz. That rules out 1280x1024 @ 60 and
  1080p60, which in any case needs 742.5 MHz, above the 625 MHz rPLL limit.
- **Status LED (WS2812):**
  - green: everything up
  - blue: SDRAM initialising, or the system PLL is unlocked
  - red: the TMDS PLL is unlocked
  - yellow: the TMDS PLL recently lost lock

## Known limits / to do

- **SDRAM timing margin:** unmeasured. Measuring it would take sweeping the clock-pin phase
  from the Sun (dynamic PLL phase) and watching `cg4dbg test`.
- **x1.2 scaling:** nearest-neighbour, so every 5th pixel and every 5th line is doubled. A
  filtered scaler would need two source lines and a second palette read port.
- **Frame rate:** in the 30 and 50 Hz modes, V.INTY- and the Bt458 blink rate follow the output
  frame rate.
- **V.INTY-:** about 12.4 µs once per frame, as on the original (U1001/U1004 decoded: the
  active part of the last line of a 1504x937 frame at 92.94 MHz, which is 66 Hz).
  `tb_core` checks the width.
- **INIT- (P4 b30):** unconnected on the original card, so it is ignored here too.
- **Bus timing:** the host waits 0.3-0.9 µs per access in simulation. The upper end is when it
  meets a video burst or a refresh. Acknowledging writes as soon as the data is latched would
  cut about a third.
