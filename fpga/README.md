# CG4-HDMI gateware

Target: Tang Nano 20K (GW2AR-LV18QN88C8/I7). Spec: `../docs/architecture.md`.

```
make            # bitstream -> build/cg4_hdmi.fs (yosys + nextpnr-himbaechel + apicula)
make load       # program SRAM (volatile) over the module's USB
make flash      # program the module's flash
make sim        # all testbenches (Icarus Verilog)
```
The toolchain is OSS CAD Suite, expected at `~/Documents/oss-cad-suite` (override with `OSS=.../bin`).

## Modules

| File | What |
|---|---|
| `rtl/top.v` | PLLs (81 MHz system/SDRAM; TMDS PLL reprogrammed per mode), resets, pins, status LED |
| `rtl/ws2812.v` | on-board RGB status LED driver |
| `rtl/cg4_core.v` | wires everything together; power-up test-pattern fill |
| `rtl/p4_decode.v` | U1005 region/DSACK decode, U1008-U1010 byte lanes (decompiled fuse maps) |
| `rtl/p4_bus.v` | P4 slave sequencer for the multiplexed FD bus (U1-U8) |
| `rtl/bt458.v` | full Bt458: ADDR + R/G/B counter, palette, overlays, masks, command, test, pixel path |
| `rtl/sdram.v` | in-package SDRAM: host port (word, byte enables) + video burst port, refresh |
| `rtl/video.v` | 4 output modes, scaler, line prefetch, pixel unpack, V.INTY-, blink tick |
| `rtl/hdmi_tx.v` | TMDS encoders, OSER10, TLVDS_OBUF (DVI signalling) |
| `cg4_hdmi.cst` / `.sdc` | pins (from `tools/design.py`) and clock constraints |

Last build: 1901 LUT4 (9%), 1226 DFF, 6 of 46 BSRAM, both rPLLs. Post-route maximum frequency:
- clk: 85 MHz (target 81)
- pclk: 81 MHz (target 72.9)

## Testbenches (`sim/`)

- **`tb_p4`**: a 68030 master with dynamic bus sizing, on a model of the board's buffers
  (U1-U8 with delays). It checks:
  - port sizes and no response off-card
  - 600 random accesses against a reference model
  - Bt458 register semantics and the pixel path
  - no FD contention
  - DSACK and data released 15 ns after AS-
- **`tb_core`**: the same host model on the whole core with a timing-checked SDRAM model. It
  programs the palette and overlays, writes a picture, and compares every pixel of the HDMI-side
  output. It also checks readback during video, EN.VIDEO blanking, one V.INTY- per frame, no
  line-fetch underrun and no SDRAM protocol violations.
- **`tb_tmds`**: decodes the encoder output back and checks the control codes and DC balance.

## Bench bring-up on a bare Nano 20K

No carrier is needed. The FD/AS/DS pins have internal pull-ups, so the bus reads as idle.
After `make load` the HDMI output should show 1152x900 at 60 Hz with an XOR test pattern
(power-up fill and grey palette). That confirms the PLLs, the SDRAM, the line fetch and HDMI.
The pattern is replaced by the host's own picture once the card is in a Sun.

**Verified 2026-11-28 on a bare Nano 20K:** XOR pattern shown correctly at 1152x900 60 Hz with
LED1 steady. So the PLLs, the SDRAM at 81 MHz with RD_LAT = 4, the line fetch and HDMI all work on hardware.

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

- **x1.2 scaling:** nearest-neighbour, so every 5th pixel and every 5th line is doubled. A
  filtered scaler would need two source lines and a second palette read port.
- **Frame rate:** in the 30 and 50 Hz modes, V.INTY- and the Bt458 blink rate follow the output
  frame rate.
- **V.INTY-:** about 12.4 µs once per frame, as on the original (U1001/U1004 decoded: the
  active part of the last line of a 1504x937 frame at 92.94 MHz, which is 66 Hz).
  `tb_core` checks the width.
- **INIT- (P4 b30):** unconnected on the original card, so it is ignored here too.
- **Bus timing:** the host waits 0.2-0.4 µs per access, plus up to one video burst (about 0.5 µs)
  when SDRAM is busy.
