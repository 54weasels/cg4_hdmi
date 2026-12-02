# CG4-HDMI — architecture (rev 0.1)

A P4-bus card that must be a **transparent drop-in** for the Sun CG4 ("Prism": Bt458, 1152×900, 8-bit colour + overlay + enable planes), with HDMI output.

- **Module:** a **Sipeed Tang Nano 20K** (GW2AR-LV18QN88: 20.7K LUT4, 828 Kbit BSRAM, 64 Mbit 32-bit SDRAM in package, HDMI connector on the module).
- **What the FPGA replaces:** the 42 VRAMs, all 11 PALs, the Bt458, the ECL clock and the analog video section.
- **Reference:** the v1 reproduction in `../cg4/schematics/kicad` (netlist + PAL dumps). The saildart scan is an on-board variant and is used only for memory layout.

Generated files:

| Path | What |
|---|---|
| `tools/design.py` | **single source of truth**: every pin → net |
| `tools/gen_kicad.py` | writes symbols, footprint, the 4 schematic sheets |
| `tools/gen_pcb.py` | writes the board (outline, placement, nets, planes). Run it with KiCad's Python; it refuses to overwrite a routed board without `--force` |
| `hw/` | KiCad 9 project. ERC: 0 violations. The netlist is checked against `design.py` (108 nets, identical) |

---

## 1. Host-visible behaviour to reproduce (from the v1 netlist + decompiled PALs)

### 1.1 Address decode (U1005, PAL16L8) and port sizes

Every region also needs `C.S3-` low. A24 is not decoded (the original ignores it).

| Region (offset in slot) | Decode PA23..PA17 | Size used | DSACK1/0 | Port | Lanes |
|---|---|---|---|---|---|
| Bt458 RAMDAC 0x200000 | `0010000` | mirrors in 128 KB | H/L | **8-bit** | D31–24 |
| Plane "D8" 0x400000 (overlay) | `0100000` | 128 KB | L/H | **16-bit** | D31–16 |
| Plane "D9" 0x600000 (enable) | `0110000` | 128 KB | L/H | **16-bit** | D31–16 |
| Colour 0x800000 | `1000xxx` | 1 MB | L/L | **32-bit** | D31–0 |

- The P4 spec (1987 prelim) says "32-bit ports only". This card predates that and relies on 68030 dynamic bus sizing for the RAMDAC and the planes. Both the PAL equations and the RAM wiring confirm this, so we copy it exactly.
- **Byte lanes** follow U1008–U1010. In the 32-bit region the lane is selected by SIZ1:0 and A1:0. In the 16-bit planes it is selected by A0 alone.
- **Bt458 register select:** C0 = A11, C1 = A10. The four registers sit at +0x000, +0x400, +0x800 and +0xC00.
- **DSACK behaviour:** DSACK is only driven while `CS3 & AS & SEL`. Once asserted it is held until CS3 negates, and it must go to tristate ≤ 15 ns after P4AS- rises (spec 6r).
- **Not on the card:** the P4 register (ID, video enable, interrupt enable/clear) is on the CPU board. The card only sees `EN.VIDEO` (b23) and drives `V.INTY-` (b22). `DISACC-` (b28) blocked CPU accesses in the old arbiter. b23 and b28 are "reserved" pins in the spec.

### 1.2 Pixel composition (output sheet)

Bt458 OL0 = plane 0x400000 and OL1 = plane 0x400000 AND plane 0x600000. P7..0 = the colour byte. All of this then goes through the Bt458 command register, read mask and blink mask. Plane data is MSB first: D31 of word 0 is the first pixel on the line.

### 1.3 Timing

- The original runs at 92.9405 MHz, 1504 × 937 total, about 66 Hz.
- **V.INTY-** is a registered pulse at V count 936, the end of active video (U1004: `INTY := SCEN & VRES`).
- Video is blanked when EN.VIDEO is low.

---

## 2. Board

### 2.1 Bus interface

The Nano 20K has 34 header I/O at 3.3 V. The bus needs about 70 signals, so the bus goes through a **16-bit internal bus FD[15:0]** with 5 V-tolerant LVC parts.

| Ref | Part | Job |
|---|---|---|
| U1 | 74LVC16244A | A0–A15 → FD (`nOE_AL`) |
| U2 | 74LVC16244A | A16–A24, SIZ0/1, WRITE-, CS3-, DISACC-, EN.VIDEO, INIT- → FD (`nOE_AH`) |
| U3 / U4 | 74LVC16244A | write data D0–15 / D16–31 → FD (`nOE_DL` / `nOE_DH`) |
| U5 / U6 | 74LVC16374A | FD → read data D0–15 / D16–31. Loaded one half at a time (`CK_L`, `CK_H`), then all 32 bits driven together (`OE_RD_N`) |
| U7 | 74LVC244A | always on: AS-, CLK, DS- in; INTY- out. Gated: DSACK0-, DSACK1- out (`OE_DSK_N`) |
| U8 | 74LVC2G32 | `OE_DSK_N = AS + nEN_DSK` and `OE_RD_N = AS + nEN_RD`. DSACK and read data release in hardware within a few ns of P4AS- rising |
| RN1 | 10 k ×9, SIP-10 | holds every enable inactive and INTY- negated until the FPGA is configured |
| D1 | SS34 | P4 +5 V → module 5 V. The Nano ties USB VBUS straight to its 5 V rail (fuse only), so this blocks back-feed into the host |
| C1–C17 | | 2 × 100 nF per 48-pin part, 100 nF on U7 and U8, 10 µF bulk on +5V, +5V_MOD and +3V3 |
| JP1 | 2×2 header | MODE1:0 video-mode select |
| M1 | Tang Nano 20K | on 2 × 1×20 2.54 mm sockets |

That is 8 logic ICs plus the module. 3.3 V comes from the module's own MT3520B buck (2 A class).

### 2.2 FPGA pin map

| Module pin | FPGA | Net | Shared on-board function |
|---|---|---|---|
| J6.1–5 | 73 74 75 85 77 | FD0–FD4 | HSPI, SPI_MISO (BL616), SD_D1 10k pull-up, LCD_CK |
| J6.6, J6.7 | 15, 16 | nOE_AL, nOE_AH | LED0, LED1 (activity) |
| J6.8–14 | 27 28 25 26 29 30 31 | FD5–FD11 | LCD |
| J6.15–18 | 17 20 19 18 | nOE_DL, nEN_DSK, nEN_RD, nOE_DH | LED2, LED5, LED4, LED3 |
| J5.3–6 | 76 80 42 41 | FD12–FD15 | SPI_MOSI (BL616), SD_D2 10k pull-up, LCD |
| J5.7, J5.8 | 56, 54 | CK_L, CK_H | I2S (amp kept in shutdown) |
| J5.10 | 48 | AS_IN | LCD_DE |
| J5.11, J5.12 | 55, 49 | DSACK0_O, DSACK1_O | I2S_LRCK, LCD_BL |
| J5.13, J5.19 | 86, 53 | MODE0, MODE1 | SPI_DIR (BL616), DCD_CLK |
| J5.17, J5.18, J5.20 | 72, 71, 52 | INTY_O, CLK_IN, DS_IN | HSPI, DCD |
| J5.9, J5.14 | 51, 79 | *open* | PA_SD/EN (drive low), WS2812 (status LED) |

FPGA pins 75, 76 and 86 also reach the BL616 USB bridge. Its stock debugger firmware leaves them high-Z.

### 2.3 Mechanics

- **Outline:** identical to v1, 226.5 × 195.5 mm. P1 is at the exact v1 position. The board has 4 layers: In1 = GND plane, In2 = +3V3 plane.
- **Module position:** M1 stands vertically, HDMI end towards the rear, overhanging the rear edge by 1 mm. The HDMI receptacle is centred on the drawing's 9-pin connector position: x = 178.56 mm, which is 113.48 mm from the datum (flange hole at 100.98 plus half of the DE9's 24.99 mm hole spacing). Its power parts D1, C17 and C15 sit beside it.
- **Bracket holes** H5/H6 (M3, plated, no net) sit 20 mm either side of the HDMI centre, 5.3 mm in from the rear edge, for a user-made bracket.
- **Series termination:** RA1–RA7 and R1 (22 Ω, 4×0603 arrays) sit beside the module pins on FD and every FPGA-driven line. RA8 sits at U7 on AS-/CLK/DS- towards the module. Fit 0 Ω if the lines prove clean. Module-side nets are named `<net>_M`, U7-side nets `<net>_B`.
- **Net class Power** (+5V, +5V_MOD, +3V3, GND): 0.5 mm tracks, 0.8/0.4 mm vias. It is written to the project file, so Freerouting picks it up.
- **DE15 jackscrew holes dropped:** they collide with the module socket rows.
- **Standoff holes** H1–H4 (3.96 mm, plated, no net) follow Sun drawing 270-1288-01. Its datum is the right-hand DIN41612 mounting hole (292.04, 43.886), with rows at the DIN line and 160.02 mm towards the rear, and columns at 0, 90.18 and 210.03 mm (intermediate card). The two DIN-line holes at 0 and 90.18 are the connector's own holes. The module is moved 3 mm left of the old DE15 centre to clear H1.
- **Outline:** follows Sun drawing 270-1288-01 (intermediate card), not the v1 board, which is out of spec. The board is 220.98 × 195.58 mm, with the right edge 4.81 mm past the datum hole and a rear-edge step from 12.20 mm left of the datum, 13.97 mm behind it. Only v1's P4 connector position is reused, and it defines the datum.
- **Height:** the P4 spec (VME rules) allows about 13.7 mm of component height. Standard 8.5 mm sockets would put the HDMI centre about 13 mm up, above the old DE15 opening.
  - Use **low-profile machined sockets** (about 3–4.5 mm), or solder the module down with a standard header.
  - Either way, the HDMI centre lands about 7–9 mm above the board.

---

## 3. FPGA design (implemented in `fpga/`; status and limits in `fpga/README.md`)

```
 AS_IN ─► bus_fsm ──nOE_AL/AH──► latch A[23:0], SIZ, WRITE, CS3, DISACC, EN.VIDEO, INIT
            │  decode (U1005 eqns) → region, port size, byte lanes (U1008-10 eqns)
            │  write: wait DS_IN, nOE_DL/DH → latch D[31:0] → post to SDRAM/Bt458 → DSACK
            │  read : fetch → FD→CK_L, FD→CK_H → nEN_RD → DSACK ; release on AS (hardware)
            ▼
   SDRAM ctrl (32-bit SDR, in package) ◄── line prefetch ── video timing ── Bt458 core
   colour 1 MB, planes 2×128 KB             (2 line BSRAM)   (modes below)   cmap 256×24,
                                                                              omap, masks, cmd
                                         ─► pixel = OL/cmap ─► scaler (opt) ─► TMDS ─► HDMI
```

| MODE1:0 | Output | Pixel clock | Notes |
|---|---|---|---|
| 11 (no jumpers) | 1152×900 at 60 Hz, CVT-RB (1312×926) | 72.9 MHz | native, sharp |
| 10 | 1280×1024 at 50 Hz, CVT-RB (1440×1049), image 1:1 centred | 75.6 MHz | for monitors that reject 1152×900 |
| 01 | 1920×1080 at 30 Hz, ×1.2 nearest-neighbour (1383×1080), centred | 74.25 MHz | TV-friendly |
| 00 | 1920×1080 at 30 Hz, image 1:1 centred | 74.25 MHz | sharp, smaller |

All four modes are verified on a bench Nano 20K. The HDMI link is clean at 0.74–0.76 Gb/s per lane and fails at 0.86 Gb/s and above, so 1280×1024 at 60 Hz and 1080p60 are out (1080p60 also exceeds the 625 MHz PLL limit). Details: `fpga/README.md`.

INTY- is generated once per output frame, right after the image, low for about 12.4 µs. That matches the original (decoded from U1001/U1004): V.CLK is the pixel clock divided by 16, a line is 94 V.CLK (1504 px), a frame is 937 lines, giving 1152×900 at 66 Hz from 92.94 MHz. U1001's SCEN- is low for the 72 active V.CLK of each line, and V.INTY- is SCEN AND VRES, so it is low for the active part of the last displayed line: 1152 px = 12.4 µs.

INIT- (b30, RESET- in the P4 spec) is a no-connect on the original (501-1210). The Boot PROM initialises the Bt458 and VRAM in software, and on reset the CPU board drops EN.VIDEO and masks V.INTY- itself. The gateware ignores INIT- too: every wait state of the bus sequencer already leaves when AS- is negated, so an access cut short by reset cannot hang it. INIT- must never trigger FPGA reconfiguration, because a watchdog reset pulses it for only 6.4 µs.

---

## 4. Open items

1. **Card retention:** outline and standoff holes follow the P4 drawing. The HDMI sits in the 9-pin opening.
2. **Physical checks:** measure the rear-panel opening and choose the socket height so the HDMI receptacle lines up.
3. **INTY- / INIT-:** done (section 3).
4. **Routing:** not done yet (Freerouting or by hand). Suggested net classes: +5V/+5V_MOD/GND 0.5 mm, P4 bus 0.2 mm.
5. **Firmware:** write the gateware (section 3) and bring it up on the bench before plugging into a host.
