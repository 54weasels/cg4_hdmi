# How cg4_hdmi was built: conversation history

This project was designed in one long working session between the author and
Claude Code (Claude Opus 5.5), from the morning of 28 November 2026 to the
morning of 29 November 2026. The first git commit followed on 1 December. The
card was brought up in a Sun 3/60 from 8 to 11 December, over two more sessions
(section 14).

These notes are rebuilt from the Claude Code session transcripts:

- The author's prompts are quoted word for word.
- Claude's replies are condensed to what was found, decided or built.
- Tool calls (shell commands, file reads, web searches) are left out.
- Times are US Pacific.

The design session ran long enough that its context was summarised three times
along the way. That had no visible effect on the work.

---

## Timeline at a glance

| When (Pacific) | Phase | Outcome |
|---|---|---|
| Nov 28, 09:29 | Starting point | Claude surveys the v1 CG4 KiCad reproduction in `../cg4` |
| 09:39–10:46 | Architecture | Tang Nano 9K proposed, then rejected; the card must be an exact 32-bit P4 drop-in; Tang Nano 20K chosen |
| 10:46–11:03 | Hardware generation | `tools/design.py` becomes the single source; schematic (ERC 0, 108 nets verified) and placed PCB generated |
| 11:50–12:01 | Gateware, host side | Bt458 emulation, P4 bus sequencer and PAL decode, simulated with a 68030 bus-sizing model |
| 12:27–15:31 | Toolchain | Author installs OSS CAD Suite; first synthesis for GW2AR-18 |
| 15:36–15:50 | Gateware, video side | SDRAM controller, video timing, HDMI, top level; first bitstream meets timing |
| 16:12–16:17 | **First bench test** | Bare Nano 20K shows the XOR test pattern at 1152×900@60 over HDMI |
| 16:18–17:22 | Output modes | Four jumper-selected modes; the Nano's HDMI speed limit measured on the bench |
| 17:41–18:20 | Mechanics and loose ends | PAL U1001 decoded (INTY width); board outline redrawn from Sun drawing 270-1288-01; HDMI aligned to the 9-pin opening; termination and bracket holes added |
| Nov 28 evening | Routing | Author routes the 4-layer board in KiCad/Freerouting |
| Nov 29, 01:01–10:25 | Manufacturing | Digi-Key BOM, then JLCPCB SMD assembly files plus a through-hole Digi-Key list |
| Dec 1, 23:18 | First commit | `db2be52 first commit` |
| Dec 8, 23:21 | **First boot in a 3/60** | The Nano was running Sipeed's demo from flash, which hung the host; gateware flashed |
| Dec 9, 00:12–18:14 | Bt458 and planes | Register spacing and overlay plane order changed to what Sun software expects; console and OpenWindows display |
| Dec 9, 18:52 – Dec 11, 00:01 | Glyph damage, part 1 | `cg4test` over the serial console finds the decompiled U1010 byte-lane term; textbook lanes |
| Dec 11, 00:11–18:48 | Glyph damage, part 2 | Memory proven right; debug registers show the SDRAM data a clock early; capture moved; artifact-free |

---

## 1. Starting point

**Nov 28, 09:29. Author:**
> I developed a sun microsystems cg4 graphics card reproduction at /Users/<>/Documents/PCBs/cg4

**Claude** surveyed the v1 project, a KiCad recreation of the Sun CG4 "Prism" P4 card (8-bit colour plus overlay and enable planes, 1152×900). It contained:

- the schematic sheets
- several board variants
- production files
- JEDEC dumps of all 11 PALs (U1000–U1010)
- datasheets: Bt457/Bt458, HM53461 VRAM and the P4 bus spec

Claude offered three ways to get HDMI out:

- digitise the Bt458's analog output
- tap the digital pixel stream and drive a TMDS transmitter
- build an add-on board

## 2. First architecture: Tang Nano 9K

**09:39. Author:**
> let's design a HDMI version around a Sipeed Tang Nano 9K. the goal is to minimize the number of components, so the FGPA should emulate the memory, the PAL logic, the register/settings/functionality of the RAMDAC. we'll have to design a new set of schematics and a new board, keeping just the p4 connector.

**Claude** worked from the v1 schematic and the PAL dumps:

- **Netlist:** exported the v1 netlist and mapped every P4 pin.
- **PALs:** wrote a small PAL decompiler (16L8/16R8/20R6/20L8) and decompiled the address and data-path PALs from the JEDEC dumps.
- **Address map** recovered from the PALs:
  - RAMDAC at 0x200000
  - overlay plane at 0x400000
  - enable plane at 0x600000
  - colour plane at 0x800000
- **P4 control register:** it lives on the CPU board, not on the card.
- **First draft of `docs/architecture.md`.**

The draft hit the Nano 9K's limit of about 28 usable 3.3 V pins. Claude proposed showing the colour plane to the host as a 16-bit port, which would need fewer chips, and asked the author to choose. Claude couldn't read the PDFs yet, because poppler wasn't installed and its attempt to install it was blocked.

## 3. "A complete transparent drop-in": the bus-width question

**10:21. Author:**
> Is there a better sipeed FPGA available, which has the desired number of pins and easy HDMI? can you confirm from the documentation and other searches that the CPU does not address the board as a single 32bit wide access? I installed poppler. this board has to be a complete transparent drop-in for the original card, as far as host is concerned

**Claude** read the P4 spec and the decompiled PALs. The host *does* make single 32-bit accesses, so the 16-bit idea was dropped. The original card's dynamic bus sizing became a hard requirement for the copy:

| Region | DSACK asserted | Port width | Data lines |
|---|---|---|---|
| RAMDAC, 0x200000 | DSACK0 only | 8-bit | D31–24 |
| Overlay/enable planes, 0x400000 / 0x600000 | DSACK1 only | 16-bit | D31–16 |
| Colour plane, 0x800000 | both | 32-bit | D31–0 |

Other findings at this point:

- **Bt458 register select** is wired as C0 = A11 and C1 = A10, which differs from the P4 spec appendix.
- **Release timing:** the P4 spec says DSACK must tri-state within 15 ns of AS- rising. An FPGA can't guarantee that, so a 74LVC2G32 OR gate releases DSACK and read data in hardware.
- **Board comparison:** Claude started a background comparison of Sipeed's boards.

**10:31. Author (correction):**
> the saildart schematic is only good for the memory layout, as the version it represents was included on-board rather than on p4, hence the differences. the kicad schematics should be the reference.

**Claude** recorded the rule: the KiCad v1 netlist and PAL dumps are authoritative. The conclusions above already came from those sources, so none changed.

The board comparison then recommended the **Tang Primer 20K**: about 88 usable 3.3 V I/O, enough to wire the bus directly with no multiplexing.

## 4. Choosing the Tang Nano 20K

**10:40. Author:**
> go read Sipeed's core-board schematic and answer your own question about pin availability and compatibility. can we upsample to 1080p for convenience and better compatibility? the primer 20k looks the best so far, however it's an extreme overkill and adds the complexity of soldering fine-pitch so-dimm and hdmi sockets.

**Claude** downloaded Sipeed's schematics and mapped all 104 Primer 20K edge pins to their banks and voltages. It confirmed about 88 usable 3.3 V I/O, then recommended the **Tang Nano 20K** instead:

- **FPGA:** GW2AR-18, the same family as the Primer 20K.
- **Memory:** 8 MB of 32-bit SDRAM inside the FPGA package.
- **HDMI:** the connector is on the module, on dedicated pins, so it uses up no header pins.
- **Headers:** two 2.54 mm rows with 34 GPIO at 3.3 V.

An exact 32-bit port fits in those 34 pins by multiplexing the P4 bus onto a 16-bit internal bus. That takes 4× 74LVC16244, 2× 74LVC16374 (registered read data, so all 32 bits are driven at once), a 74LVC244 and the 74LVC2G32.

On 1080p, Claude said it was possible. Scaling 900 lines to 1080 is a factor of 1.2, which leaves artifacts, and 1080p60 might be beyond the chip's serializer. It proposed four jumper-selected output modes.

**10:46. Author:**
> yes let's update to Tang Nano 20K and continue

## 5. Generating the schematic and PCB

**Claude** built the hardware as generated output from a single source:

- **`tools/design.py`:** the netlist as Python tables. It holds the P4 pinout copied pin for pin from v1, the Nano 20K header map, the FPGA pin assignment and every component.
- **`tools/gen_kicad.py`:** writes the KiCad 8 project: four sheets, symbols, and a custom `TangNano20K_Socket` footprint. Header hole positions came from Sipeed's DXF and iBOM data.
- **`tools/gen_pcb.py`:** uses KiCad's bundled Python and pcbnew to place the parts and build a 4-layer stack with GND on In1 and +3V3 on In2.

Problems along the way:

- **Schematic wouldn't load:** caused by unescaped newlines in strings.
- **532 off-grid endpoints:** fixed by snapping everything to the 1.27 mm grid.
- **Power rail wires didn't connect:** fixed with segmented wires plus junctions.
- **pcbnew crashed when filling zones from a script:** zone fill is left to the user (press B in KiCad).

**Result at 11:03:**

- ERC reports 0 violations.
- The exported netlist matches `design.py` exactly, all 108 nets.
- The board is placed but not routed.
- Added an SS34 diode so the module's USB 5 V can't back-feed the host, and pull-ups that keep the buffers off until the FPGA has configured.

## 6. Gateware: the host side

**11:50. Author:**
> Start working on the FPGA code. I'm pretty sure the DAC has to be fully emulated since the host reads and writes registers for configuration and for pallete changes

**Claude** read the Bt458 datasheet and decompiled the byte-lane PALs U1008–U1010, then wrote three modules:

- **`fpga/rtl/p4_decode.v`:** the PAL decode equations.
- **`fpga/rtl/bt458.v`:** a full Bt458 emulation:
  - the address register and the R/G/B write cycle
  - auto-increment with the correct wrap points
  - read, blink and command registers, plus the test register
  - readback exactly as the datasheet describes
  - the pixel side: overlays, masks, blink and blanking
- **`fpga/rtl/p4_bus.v`:** the sequencer that drives the multiplexed buffers. It never puts two drivers on the internal bus at once.

It also wrote **`fpga/sim/tb_p4.v`**, a testbench with a 68030 model that does dynamic bus sizing, so long and unaligned accesses split into multiple cycles as on the real CPU.

**Simulation result:**

- 600 random accesses match a reference model.
- Port sizes are correct in each region.
- Bus release happens within 15 ns.
- The card answers each access in about 0.2–0.4 µs.

**Quirk found in the original:** PAL U1010 makes a misaligned plane write also overwrite the even byte below it. The gateware copies this by default, with a parameter to switch to textbook 68030 behaviour.

## 7. Toolchain

**12:27. Author:**
> I want to install the open source tools, where are they

**Claude** pointed to OSS CAD Suite: yosys, nextpnr-himbaechel, apicula and openFPGALoader, with install steps for Apple Silicon.

**15:30. Author:**
> I installed the tools in ~/Documents/oss-cad-suite

**Claude** found the tools worked when called by full path. The first synthesis put both palette copies into block RAM, and the code so far used about 6% of the chip.

## 8. Gateware: the video side and the first bitstream

**15:36. Author:**
> continue

**Claude** wrote the rest of the gateware:

- **`sdram.v`:** the controller for the in-package SDRAM. Host accesses get priority; the display reads in bursts.
- **`video.v`:** 1152×900@60 reduced-blanking timing, line prefetch into ping-pong buffers, and the vertical-blank interrupt (INTY).
- **`hdmi_tx.v`:** TMDS encoding through OSER10 serializers and TLVDS_OBUF outputs. The pins were checked against Sipeed's own HDMI example.
- **`top.v`, `cg4_hdmi.cst`, `cg4_hdmi.sdc`, Makefile.**
- **Power-up test pattern:** an XOR pattern fills the frame buffer at startup, so a bare Nano can be tested without the carrier board.
- **New testbenches:**
  - `tb_core.v`: the whole card against a timing-checked SDRAM model
  - `tb_tmds.v`: a round-trip check of the HDMI encoder

The whole-card simulation caught three real bugs:

1. The SDRAM auto-precharge bit was on A8 instead of A10.
2. SDRAM read data was captured one clock early.
3. The power-up fill starved the video fetch.

**First full build:**

- about 9% of the logic and 6 of 46 block RAMs
- system clock 85 MHz (81 MHz needed)
- pixel clock 81 MHz (72.9 MHz needed)

## 9. First bench test

**16:12. Author:**
> ok I attached a tang to the computer, program it and let's see

**Claude** loaded the bitstream into SRAM only, with nothing written to flash, and listed what each possible result would mean.

**16:17. Author:**
> yes I see the checkerboard pattern, filled within a fraction of a second of loading. LED1 is lit steadily, the rest are off

This confirmed on real hardware:

- both PLLs
- the SDRAM, including the read latency worked out on paper (RD_LAT = 4)
- the line fetch
- HDMI output
- the bus interface idling correctly

## 10. Output modes, and the Nano 20K's HDMI speed limit

**16:18. Author:**
> let's go in the order you proposed, start with 1

**Claude** made the extra modes work by reprogramming the HDMI PLL at runtime: apicula supports dynamic PLL dividers. The changes:

- **Scaler:** added a nearest-neighbour scaler.
- **Timing fixes:** pipelined the TMDS encoder and precomputed the mode-dependent timing values, so the design meets timing at 108 MHz.
- **Mode switching:** the jumpers are debounced from the 27 MHz clock, then the PLL is reloaded and reset.

**1080p60 turned out to be impossible on this chip:** it needs a 742.5 MHz serializer clock, and the PLL tops out at 625 MHz.

**16:47. Author:**
> 86 to ground is no output. 53 to ground works, gives centered checkerboard pattern that fills the height. both to ground also works, with a smaller centered pattern.

So the dynamic-PLL encoding Claude had guessed was right, and both 1080p30 modes worked. To tell a PLL fault from a link-speed fault, Claude turned the Nano's WS2812 RGB LED into a status light:

- green: everything running
- red: HDMI PLL not locked
- yellow: HDMI PLL unstable
- blue: memory still starting up

While doing this it also made the line-fetch address generation incremental. The system clock went from failing at 78 MHz to passing at 144 MHz.

**16:52. Author:**
> same behavior, 86 to gnd is green LED and no picture

So the PLL locked at 540 MHz and the 1.08 Gb/s link was the problem. Claude switched the mode to reduced-blanking 1280×1024@60 at 0.92 Gb/s.

**17:12. Author:**
> 86 to ground is green LED but the monitor is struggling to lock on the picture. Wen it does lock on, there are shimmering artifacts on the screen in a repeating pattern. I can see the underlying checkerboard pattern image solid

Claude put two slower candidates on the board: 1280×1024@50 and a tighter 1280×1024@60.4.

**17:21. Author:**
> 86 to gnd works well now, no issue. both to ground monitor says no signal

The final modes, all confirmed on the author's monitor:

| MODE1:0 | Output | Image |
|---|---|---|
| 11 (no jumpers) | 1152×900 @ 60 Hz | native, 1:1 |
| 10 | 1280×1024 @ 50 Hz | 1:1, centred |
| 01 | 1920×1080 @ 30 Hz | scaled ×1.2 |
| 00 | 1920×1080 @ 30 Hz | 1:1, centred |

The Nano 20K's HDMI limit, measured on the bench:

| Rate per HDMI pair | Result |
|---|---|
| 0.74–0.76 Gb/s | clean |
| 0.86 Gb/s | no signal |
| 0.92 Gb/s | shimmering, slow to lock |
| 1.08 Gb/s | no picture |

So any output mode has to keep the pixel clock at or below about 76 MHz.

## 11. Loose ends: PAL U1001, INIT-, and the P4 drawing

**17:41. Author:**
> I can route the board too in kicad and with freeroute. what's left after routing the board?

**Claude** listed what remained:

- **Mechanical checks:** rear retention, module height, USB access.
- **Fabrication files.**
- **Two gateware details:** the INTY pulse width and INIT-.
- **A bring-up plan.**
- **Risks that only show in a real Sun:**
  - the host's bus-error timeout
  - the U1010 byte-lane quirk
  - 30/50 Hz interrupt rates in the non-native modes

**17:49. Author:**
> go ahead and decode pal u1001. [Image #1] is the P4 drawing you were asking for. Here are more specs:

The attached image was Sun drawing **270-1288-01 "P4 Slave Card"**. Claude extended the decompiler to the PAL20X10 and decoded U1001:

- **U1001** is the horizontal counter: pixel clock ÷16, 94 counts, so 1504 pixels per line.
- **Original timing**, with U1004: 1152×900 at **66 Hz**, 92.94 MHz pixel clock, 937 lines.
- **V.INTY-** is low for the visible part of the last displayed line: **12.4 µs**, once per frame. The gateware now produces exactly that in every mode, and the testbench checks it.
- **Standoff holes** H1–H4 were added from the drawing. Its datum is the right-hand mounting hole of the P4 connector.
- **v1 vs. the drawing:** Claude found two differences in the outline and asked which to trust.

**17:56. Author (correction):**
> the CG4 board you looked at is not physically in spec, don't take those dimensions as referece, go by the definition from the picture. here's what my other research says about init-

The author's research said INIT- is a no-connect on the real 501-1210 card. The Boot PROM initialises the Bt458 and VRAM in software.

**Claude:**

- **Outline:** redrew it entirely from the drawing: 220.98 × 195.58 mm, with the rear-corner step. Only the P4 connector position was kept from v1.
- **INIT-:** confirmed that the bus sequencer already abandons any cycle when AS- goes high. INIT- adds nothing, so it stays unused.
- **Memory:** saved the rule that v1 is a reference for the circuit only, never for dimensions.

**18:04. Author:**
> the location of the HDMI port should line up with the 9-pin connector in the diagram i provided you

**Claude** worked the 9-pin connector's centre out from the drawing: 100.98 mm to its right-hand hole, plus half the DE9's 24.99 mm hole spacing. That puts it at board x = 178.565, and the module was centred there. This added a roughly 100 mm run between the module and the bus buffers.

## 12. Risk review, termination and mounting

**18:07. Author:**
> what carries the biggest risk in this design, needing to make physical modifications to the p4 carrier board?

**Claude** ranked the risks:

1. The HDMI socket's height and depth against the rear-panel opening, which is fixed by how the module sits.
2. Component height in the card stack.
3. Cable strain on a socketed module.
4. Ringing on the 100 mm bus run.

It recommended a paper or 3D-printed mock-up and series-resistor footprints.

**18:13. Author:**
> as long as the HDMI port lines up with the case opening, we're fine. I'll design some way to hold the board as long as you make two mounting holes anywhere around the opening. add as many footprints as possible to minimize my work for placement and routing

**Claude** added, all in `design.py` and both generators:

- **Termination:** 22 Ω series termination on 30 lines: arrays RA1–RA8 plus R1, each next to the pins it serves.
- **Bracket holes:** M3 holes H5/H6, 20 mm either side of the HDMI centre.
- **Power net class:** 0.5 mm tracks.

ERC stays clean, and every part is placed.

**18:20. Author:**
> did you already make this a 4-layer board with ground and power in the inner planes?

**Claude:** yes. In1 is GND and In2 is +3V3, but the zones must be filled in KiCad (press B). It suggested marking the inner layers as "power" so Freerouting wouldn't route signals on them.

## 13. Routing and manufacturing

The author then made cosmetic changes and routed the board in KiCad and Freerouting.

**Nov 29, 01:01. Author:**
> ok i made some cosmetic changes and routed the board. can you generate a BOM from digikey for all the items except the tang fpga which I already have

**Claude** pulled the parts list from the routed board and looked up each part. It found that **nobody makes the 74LVC2G32 in the SOT-23-8 footprint** used for U8. It switched U8 to TI SN74LVC2G32DCTR in the SM8 package and changed the footprint in the source. The routed board was left untouched, for the author to update from the schematic.

**01:14. Author:**
> can i just not deal with any of this and have everything except the tang be filled in by jlcpcb?

**Claude** wrote **`tools/jlc_export.py`**. It exports Gerbers, a BOM with LCSC numbers and a placement file from the routed board, without modifying it.

**01:30. Author:**
> i updated the board for u8. you should check all parts so as to minimize my work. i can solder all the through-hole parts. is this not a good connector for p1? https://www.digikey.com/en/products/detail/amphenol-cs-fci/86093967814755ELF/5203859

**Claude:**

- **Board check:** DRC on the updated board shows 0 unconnected items and 0 schematic mismatches.
- **P1:** confirmed the Amphenol 86093967814755ELF (style R, 96-pin, straight, solder tails) is a good fit.
- **JLCPCB:** the export now covers SMD parts only, 35 parts. U5/U6 moved to the in-stock TI part.
- **Digi-Key:** created `hw/bom_digikey_tht.csv` for the through-hole parts: P1, RN1, JP1, shunts and optional sockets.

**09:10. Author:**
> why not switch to TI's SN74LVC16244ADGGR right from the start. please minimize the work I need to do

**Claude** agreed it had missed that part. It moved U1–U4 to TI SN74LVC16244ADGGR (LCSC C7822), a pin-compatible drop-in, and regenerated the JLCPCB files. Every line now has an LCSC number.

**10:25. Author:**
> show me the product IDs for what I need to buy from digikey

**Claude** listed the Digi-Key part numbers for the through-hole parts. It didn't guess the "-ND" number for P1; the author already had the product page.

**Dec 1, 23:18.** First commit: `db2be52 first commit`.

## 14. Bring-up in a Sun 3/60

By 8 December the author had a built card. Bring-up took three evenings and two more Claude Code
sessions. The author ran the Sun and took photos of the screen. From 10 December Claude also
worked on the Sun directly, through its serial console. Every new image was flashed with the
Sun powered off and the Nano's USB plugged in.

### Sipeed's demo in flash

**Dec 8, 23:21. Author:**
> I get a running LED pattern over the TANG nano, and the sun3/60 doesn't boot - all LEDs are stuck on

**Claude:** every bench test had loaded the bitstream into SRAM only, so the Nano was booting
Sipeed's factory demo from flash. The module's six LEDs share pins with the buffer enables, so
the demo's LED chaser turned the read-data and DSACK drivers onto the host bus and corrupted the
boot PROM's first reads. `make flash` fixed it, and the Sun booted.

### The Bt458 register spacing

**Dec 9, 00:12. Author:**
> ok now it boots, but nothing shows on the screen - the test pattern goes away, the machine boots. when I go into the video diagnostics tests, the test pattern starts showing. the memory tests pass. the color map (brooktree) tests all fail. I think the ramdac is not emulated correctly. what do we do now

**Claude:** the Bt458 emulation was right, but its address decode wasn't.
- The traced card selects the four registers with A11/A10, so they sit 0x400 apart.
- Sun software spaces them 4 bytes apart; NetBSD's sun3 `struct bt_regs` shows the layout.
  On the 3/60 it also writes the palette packed into longs.
- With the old decode, every PROM access hit the address register.

The gateware now decodes C0 = A11 | A2 and C1 = A10 | A3, so both layouts work. `tb_p4` gained
tests for the packed layout, and they fail on the old decode exactly as the Sun did.

**00:32. Author:**
> ok, now it works, and displays. The levels are weird the white is very dark

### The plane order

**18:06. Author:**
> the color is the console background behind the text. it's flat grey. the color-map tests are passing. upon another reboot, the text gets displayed over the initial test pattern, so I think there's no clear instruction(s). another time it booted with a blue background. when openwindows starts, it renders on top of the previous console content.

**Claude:** the photo showed the overlay and enable planes on the Bt458's OL0/OL1 inputs the
wrong way round. Wired as traced, the enable plane can't hide the overlay. So the console showed
whatever colour memory held behind it, and old console text stayed on top of OpenWindows. The
enable plane now gates the overlay. As with the register spacing, the trace and Sun's software
disagreed, and the software won.

**18:10. Author:**
> is it safe to plug in USB and flash while the sun3/60 is powered and using the board?

**Claude:** plugging in is safe, because D1 stops USB power from feeding back into the Sun.
Flashing under SunOS is not: the card stops answering while the flash runs and comes back reset.

### Glyph damage, part 1: a byte-lane quirk

**18:52. Author:**
> ok the colors, reseting, everything is good right now - except that there are rendering artifacts:

**Claude:** the damage was always a small piece of a character, duplicated or misplaced, on the
1-bit console and in OpenWindows alike. Claude wrote `fpga/hosttest/cg4test.c`, which tests every
access size at every alignment, plus random writes, against plain memory. It then suggested
copying the file over with scp.

**21:17. Author:**
> i'll do this but you must be joking about ssh, this is a sun 3/60 just generating the keys takes hours and the handshake takes minutes and times out. I'll nfs/telnet/ftp it as appropriate

**22:38. Author:**
> what is the latency of this system

**Claude:** a write shows up within one refresh or less, as on the original, because each line
is fetched just before it is drawn. In simulation, a host access takes 0.3–0.9 µs.

**Dec 10, 23:50. Author:**
> ok here's the deal. The network on the sun 3/60 doesn't work right now. However, I got this computer connected to it over serial. there's a terminal at /dev/tty.usbserial-A90879B7 running at 9600 (and I think 7E1) that's logged into root on the sun 3/60. can you get the c file onto the machine through this console, compile and run it and check the status? please note the terminal gets saturated easily

**Claude** wrote `sunterm.py`, which sends a file a line at a time and waits for each line's echo,
then compiled and ran the test on the Sun.
- **Colour plane:** perfect, so the SDRAM byte masks work on hardware.
- **Overlay and enable planes:** one fault and nothing else. A word or long write at an odd
  address with A1 = 0 also wrote the byte below it.

That was the extra term decompiled from PAL U1010, which the gateware had copied on purpose
(section 6). SunOS's 1-bit text code writes words at odd addresses, so each glyph smeared into
its left neighbour. The planes now use textbook lanes, and `cg4test` passed everywhere.

### Glyph damage, part 2: the video fetch

**Dec 11, 00:11. Author:**
> problem is still visible in text mode - including some horizontal visual artifacts. check out the duplication at "transceiver cable" and visual artifacts at the end of "link-editor directory cache":

**Claude** wrote two more tools:
- `cg4seq` runs bit-field, read-modify-write and `movem` patterns on RAM and on the frame
  buffer and compares them. It passed.
- `cg4dump` copies the overlay plane back to the Mac. It was pixel-perfect: no `cablabl`, no
  dashes.

So memory held the right picture, and the damage happened when it was read out for display.
`cg4pat` then drew word-aligned bars for a photo.

**00:42. Author:**
> here's the photo of the screen - it's weird because the artifacts are stable - they stay where they are, as the text is scrolling up.

**Claude** read the photo as wrong words at the start of each video read burst. Two fixes
followed, each built on a wrong model of the fault, and each was flashed and changed nothing:
- **00:54:** the SDRAM clock pin moved a quarter cycle ahead, for a sampling-margin theory.
- **17:08:** each burst read its first word twice, for a theory that the line-buffer write
  enable arrived a clock late.

**00:59. Author:**
> looks exactly the same. is this a monitor rescaling artifact or something?

**17:12. Author:**
> started and console logged in. sorry to say, image looks exactly the same. are you flashing correctly?

**Claude** confirmed the flash path was sound, and asked for new photos. This time it measured
them against the edges of the screen rather than against the pattern itself. That showed what
the first reading had missed:
- the whole pattern sat one word (32 pixels) to the left;
- every word showed the *next* word, and each burst's last word appeared twice.

Counted from the pattern, that had looked like errors only at burst starts. Two causes fitted:
the SDRAM data arriving a clock early, or the line buffer storing each word a clock late.
Claude proposed a diagnostic image to tell them apart.

**17:37. Author:**
> ok go ahead, build the diagnostic image

**Claude** added debug registers in an unused corner of the overlay window, and a Sun-side tool,
`cg4dbg`, to drive them. They provide:
- a build stamp the Sun can read;
- a capture of the words the video fetch got from the SDRAM;
- a snoop on what the display read back from the line buffer;
- switches that move the read capture.

**17:51. Author:**
> ok restarted and logged in

One run of `cg4dbg test` answered it. Fetch slot 30 got word 31: the SDRAM delivered each word a
clock earlier than the controller assumed, so each capture in a burst took the next READ's word.
- **Single reads from the Sun still came out right,** because the released bus holds its last
  value. That is why every host test had passed.
- **The line buffer and display were fine.**
- **With capture a clock earlier,** switched from the Sun, every probed line came out right,
  and `cg4test` and `cg4seq` still passed.

There is an irony here: on 28 November the simulation had moved this capture a clock *later*
(see "Bugs caught before hardware"). The SDRAM model follows the datasheet, but the part on the
Nano delivers its data a clock earlier, for reasons not yet pinned down.

**18:36. Author:**
> i went away for a while so any test pattern disappeared before I could take a picture - but the video that's displayed right now looks good, no artifacts of any way anywhere

**Claude** made the earlier capture the default for both video and host reads, and removed the
first-word repeat. The debug registers stay in. The simulation's SDRAM model now has the bench
latency, and starting it with the old capture point reproduces the broken picture.

**18:48. Author:**
> ok i restarted the sun. everything looks good. the console is logged in. heads-up I'm running openwindows

Build 12111840 checked out on the Sun:
- `cg4dbg test` was right on ten lines;
- `cg4test` and `cg4seq` found 0 failures, with the Sun's own reads at the new latency too.

---

## Key decisions

| Decision | Why |
|---|---|
| Exact copy of the original bus behaviour: 32-bit colour, 16-bit planes, 8-bit RAMDAC, with the original DSACK and byte lanes | The author's requirement of a transparent drop-in; the host does make single 32-bit accesses |
| Tang Nano 20K, not the Nano 9K or Primer 20K | The 9K lacks pins; the Primer 20K is overkill and needs fine-pitch SO-DIMM and HDMI soldering. The Nano 20K has SDRAM in the package and HDMI on the module |
| 16-bit internal bus through 74LVC buffers, with registered read-back | Fits the 34 header pins while still presenting all 32 bits at once |
| A 74LVC2G32 gates DSACK and read data on AS- | The P4 spec's 15 ns release can't be guaranteed by FPGA logic |
| `hw/` generated from `tools/design.py` | Keeps the netlist verifiable (ERC 0, all 108 nets matched); generation stopped once the author began routing |
| KiCad v1 netlist and PAL dumps for the circuit; Sun drawing 270-1288-01 for mechanics | Both were corrections from the author: the saildart scan is an on-board variant, and the v1 board isn't dimensionally in spec |
| HDMI centred on the drawing's 9-pin opening (x = 178.565) | So it lines up with the existing chassis cutout |
| Output modes kept at or below about 76 MHz pixel clock | Measured on the bench: the Nano's HDMI output fails above about 0.76 Gb/s per pair |
| INIT- left unused | No-connect on the real card; the bus logic already recovers when AS- goes away |
| JLCPCB assembles the SMD parts; the author hand-solders the through-hole parts | Least work for the author |
| Where the Sun and the trace disagree, follow the Sun: Bt458 register select, overlay plane order, plane byte lanes | Each traced or decompiled behaviour failed on the 3/60 in a way Sun's software explains |
| Test on the Sun itself, over its serial console | The network was down; the tools in `fpga/hosttest` separated memory faults from display faults |
| Keep the debug registers in the gateware | They tell which image is running, and can check and switch the SDRAM read timing from the Sun without reflashing |

## Bugs caught before hardware

Simulation caught these before anything ran on the Nano:

- SDRAM auto-precharge on the wrong address bit (A8 instead of A10)
- SDRAM read data captured one clock early. That was according to the model; the real part
  delivers a clock earlier still, so on the 3/60 this "fix" caused the glyph damage of
  section 14
- the power-up test fill starving the video fetch
- HDMI data-enable tied to the EN.VIDEO blanking, so turning the video off also dropped DE
- vertical scaler accumulator overflow, and a line-timing error, in the ×1.2 mode
- pixel-clock timing failures at 108 MHz, fixed by precomputing the mode boundaries
- system-clock timing failure, fixed by incremental line-fetch addressing

## Bugs found in the Sun

| Symptom | Cause | Fix |
|---|---|---|
| Sun hangs, all LEDs on | Sipeed's demo in flash drove the buffer enables | `make flash` before installing |
| Console black; colour-map tests fail | Bt458 registers decoded 0x400 apart; Sun software uses 4 | C0 = A11 \| A2, C1 = A10 \| A3 |
| Colour plane behind console text; console over OpenWindows | Overlay and enable planes swapped on OL0/OL1 | Enable plane gates the overlay |
| Console glyphs smeared to the left | Decompiled U1010 term: odd-address plane words also wrote the byte below | Textbook 16-bit lanes |
| Fixed fragments next to glyphs, and stray dashes | SDRAM data a clock earlier than designed; video showed each next word | Read capture a clock earlier (RD_LAT 3) |

## Verified on hardware vs. still open

**Verified on a bare Tang Nano 20K (Nov 28):**

- PLLs, including runtime reprogramming
- SDRAM at 81 MHz
- video fetch and HDMI output
- all four output modes
- the status LED

**Verified in a Sun 3/60 (Dec 8–11):**

- P4 bus timing, DSACK and port sizes, with no bus errors
- the Bt458 emulation, including the PROM's colour-map tests
- every access size and alignment on every region (`cg4test`), and console and window-system
  instruction patterns (`cg4seq`)
- the PROM console and OpenWindows, free of artifacts

**Still open:**

- SDRAM timing margin, and why the data arrives a clock early
- SunOS with the 30/50 Hz vertical interrupts of the non-native modes
- the rear-panel fit and a retention bracket

## Where things are

| Path | What |
|---|---|
| `docs/architecture.md` | Full spec: address map, pin table, mechanics, video modes |
| `tools/design.py` | Netlist source of truth |
| `tools/gen_kicad.py`, `tools/gen_pcb.py` | Schematic and initial-PCB generators. Don't rerun `gen_pcb.py --force`: it would wipe the routing |
| `tools/jlc_export.py` | Regenerates `hw/jlcpcb/` from the routed board |
| `hw/` | KiCad project, routed by the author |
| `fpga/rtl/` | Gateware |
| `fpga/sim/` | Icarus Verilog testbenches (`make sim`) |
| `fpga/hosttest/` | Tests and tools that run on the Sun, and the serial-console helper |
| `fpga/README.md` | Build, load, flash and bring-up steps |
