# Getting started

How to make the card, put either bitstream on it, set up the Sun, and build the bitstreams yourself. Release 1.0.0; what each release contains is in [../CHANGELOG.md](../CHANGELOG.md).

## 1. What you need

- **A Sun 3/60.** That is the only machine the card has been tested in: boot PROM 3.0.1, SunOS 4.1.1. The CG6 needs a boot PROM that knows the GX. Rev 3.0.1 does; rev 1.6 and 1.9 have no CG6 support at all.
- **The board** (section 2) with a **Sipeed Tang Nano 20K**.
- **An HDMI monitor** that takes 1152×900 at 60 Hz, or one of the other output modes (section 4).
- **A Mac or Linux computer** with [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build), and a USB-C cable for the Nano. Flashing needs only its `openFPGALoader`. Building also uses yosys, nextpnr-himbaechel and apicula, and the testbenches use Icarus Verilog.

## 2. Making the board

| File | What |
|---|---|
| `hw/jlcpcb/cg4_hdmi_gerbers.zip` | Gerbers and drill files: a 4-layer board, 220.98 × 195.58 mm |
| `hw/jlcpcb/bom_jlcpcb.csv`, `cpl_jlcpcb.csv` | the SMD parts, for JLCPCB's assembly: the bus buffers, the series resistor arrays, the capacitors and D1 |
| `hw/bom_digikey_tht.csv` | the hand-soldered parts: the 96-pin DIN 41612 connector P1, RN1, the mode header JP1 and its jumpers, and the module sockets |
| `hw/cg4_hdmi.kicad_pro` | the KiCad 9 project the files were made from |

`python3 tools/jlc_export.py` makes the JLCPCB files again from the board (it needs KiCad 9's `kicad-cli`).

- **Outline:** it follows Sun's P4 card drawing (270-1288-01), not the original CG4's board.
- **Height:** the BOM's module sockets are the standard 8.5 mm ones. With them the HDMI receptacle sits about 13 mm above the board, higher than the rear-panel opening. Low-profile machined sockets, or soldering the module down, bring it to about 7–9 mm ([architecture.md](architecture.md) section 2.3).
- **Bracket:** there is no rear bracket yet. Holes H5 and H6 beside the HDMI receptacle are for one you make yourself.

**Flash the Nano before it goes into a Sun for the first time** (section 3). A new Nano boots Sipeed's demo, whose LED chaser drives the board's buffer enables and hangs the Sun.

## 3. Flashing a bitstream

The images that were tested in the 3/60 are in the repository:

| Card | File | Build |
|---|---|---|
| CG4 | `fpga/build/cg4/cg4_hdmi.fs` | 12112137 |
| CG6 (GX) | `fpga/build/cg6tec2/cg6_hdmi.fs` | 12151038 |

The other folders in `fpga/build/` hold earlier images, kept for reference ([../fpga/README.md](../fpga/README.md)).

1. **Power the Sun off.** The card can stay in its slot.
2. **Plug the Nano's USB-C** into the computer. Check that it is there: `openFPGALoader --scan-usb` lists it as the SIPEED USB Debugger, 0403:6010.
3. **Flash it.** `--verify` reads the image back:
   ```
   openFPGALoader -b tangnano20k --write-flash --verify fpga/build/cg4/cg4_hdmi.fs      # CG4
   openFPGALoader -b tangnano20k --write-flash --verify fpga/build/cg6tec2/cg6_hdmi.fs  # CG6
   ```
4. **Unplug the USB,** then power the Sun on.

Never flash while the Sun is running. The card stops answering while the flash runs, and comes back reset. With the Sun halted at the PROM's `>` prompt, the Nano's programmer once didn't show up at all.

If `openFPGALoader` isn't on your `PATH`, it is in OSS CAD Suite's `bin/`. On Linux it also needs permission to open the USB device: see openFPGALoader's documentation for the udev rule.

To switch between the CG4 and the CG6, flash the other file and make sure the kernel has the right driver (section 5).

## 4. Output modes (jumper JP1)

JP1 is a 2×2 header. A jumper on pins 1–2 pulls MODE0 low; one on pins 3–4 pulls MODE1 low.

| Jumpers | MODE1:0 | Output | Pixel clock | Image |
|---|---|---|---|---|
| none | 11 | 1152×900 at 60 Hz, CVT-RB | 72.9 MHz | 1:1, the native size |
| 1–2 | 10 | 1280×1024 at 50 Hz, CVT-RB | 75.6 MHz | 1:1, centred: for monitors that reject 1152×900 |
| 3–4 | 01 | 1920×1080 at 30 Hz | 74.25 MHz | ×1.2 nearest-neighbour, centred |
| both | 00 | 1920×1080 at 30 Hz | 74.25 MHz | 1:1, centred |

A jumper change takes effect within about 20 ms, even while the Sun runs. In the 30 and 50 Hz modes the Sun's retrace interrupt follows the output frame rate, and so does the Bt458's blink rate. The HDMI link can't go faster than about 0.76 Gb/s a lane, so 1280×1024 at 60 Hz and 1080p60 aren't possible ([../fpga/README.md](../fpga/README.md)).

The Nano's RGB LED shows the card's state:
- **green:** everything is up;
- **blue:** the SDRAM is initialising, or the system PLL is unlocked;
- **red:** the HDMI PLL is unlocked;
- **yellow:** the HDMI PLL lost lock recently.

## 5. Setting up the Sun

- **Console:** the PROM finds either card with the console set as for a colour P4 card (EEPROM byte 0x1F = 0x12, the CG4's setting). For the CG6, 0x20, which makes the PROM probe the P4 slot directly, works too.
- **Kernel:** the CG4 needs `cgfour0` in the kernel and the CG6 needs `cgsix0`. SunOS 4.1.1's GENERIC kernel has both. GENERIC_SMALL, SDST60 and DL60 have the CG6's line commented out:
  ```
  cgsix0 at obmem 7 csr 0xff000000 priority 4
  ```
  To use one of those, uncomment the line and rebuild the kernel as usual.
- **Devices:** `/dev/cgfour0` and `/dev/cgsix0`. `MAKEDEV std` makes both. If one is missing, run `cd /dev; ./MAKEDEV cgsix0`.
- **Window systems:** SunView and OpenWindows use the console frame buffer, `/dev/fb`, so they run on either card without changes.

## 6. Checking the card from the Sun

The boot messages (`dmesg`) list `cgfour0` or `cgsix0`.

**CG4:** the programs in [../fpga/hosttest/](../fpga/hosttest/README.md) test every access size and alignment against plain memory. A good card gives:
- `cg4test`: "0 failing checks";
- `cg4seq`: "0 failing cases";
- `cg4dbg test`: "fetch and display both right".

`cg4dbg` on its own prints the build stamp, 12112137 for the release image.

**CG6:**
- **sundiag's cg6 test:** run it from the console with no window system: `/usr/diag/sundiag/cg6test v p` should end with "Stopped successfully". It checks the FBC, the TEC, lines, polygons, blits, the colour map and a 3D render.
- **The GX test set:** `cg6vec`, in [../fpga/hosttest/cg6/](../fpga/hosttest/cg6/README.md), runs the tests whose results from a real GX are in `fpga/sim/cg6/golden/`. `cg6vec run regs 1` checks all 113 registers.
- **TEC timings:** `tectime` prints them.

Run these programs, and anything else that draws through the FBC directly, only with no window system running: only one program may drive the FBC at a time.

The programs are K&R C for SunOS's own `cc`. To get them onto the Sun, `fpga/hosttest/sunterm.py` uploads files over the serial console, or use whatever you normally use.

## 7. Building the bitstreams

```
git clone https://github.com/54weasels/cg4_hdmi.git
cd cg4_hdmi/fpga
make B=build/my-cg4                 # CG4: build/my-cg4/cg4_hdmi.fs, under a minute
make CARD=cg6 B=build/my-cg6        # CG6: build/my-cg6/cg6_hdmi.fs, about 6 minutes (see below)
make sim                            # the testbenches (Icarus Verilog): all four should PASS
make flash B=build/my-cg4           # or: make flash CARD=cg6 B=build/my-cg6
```

`make flash` runs the same `openFPGALoader --write-flash --verify` as section 3, so the same rules apply: the Sun must be off. `make load` writes the FPGA's SRAM instead: it is volatile, for the bench.

- **Toolchain.** The Makefile looks for OSS CAD Suite in `~/Documents/oss-cad-suite`; give `OSS=/path/to/oss-cad-suite/bin` if yours is elsewhere. Release 1.0.0 was built with the 2026-11-28 build: yosys 0.71+140, nextpnr-himbaechel 0.11.1-132 and openFPGALoader 1.2.0.
- **Use your own `B=` folder.** Without it, `make` builds into `build/cg4` or `build/cg6`. Those folders are in the repository. `build/cg4` holds the CG4 release image; `build/cg6` holds an early CG6 build (12131601), not the release. `make` decides what to rebuild by file times, and a clone doesn't keep them, so it may rebuild those images or take them as up to date and flash them as they are. A new folder always builds from source. `make clean` deletes the whole `build/<card>` folder, so only use it with your own `B=`.
- **The CG6 and placement seeds.** The CG6 fills about 93% of the FPGA's logic, and at that fill many placement seeds fail. The build tries seed 5 first. With the same tools and sources, seed 5 rebuilds 12151038 exactly, bit for bit. If it fails, the build tries seeds 1–8 at once and keeps the fastest that meets timing. That can take up to 30 minutes, and it prints the seed to give as `SEED=` next time. With other tool versions the netlist differs, so seed 5 may not place. If no seed of 1–8 does, try `SEEDS="9 10 11 12"`. [cg6.md](cg6.md) section 4 has the details.
- **Timing.** nextpnr's log (`nextpnr.log` in the build folder) must show clk at 81 MHz or more; pclk is constrained at 108 MHz. The CG4 makes 125–135 MHz on both; the CG6 release image makes 94.9 MHz clk and 122.3 MHz pclk.
- **The build stamp.** `make` writes the date and time into `build_id.vh` in the build folder. The CG4 reports it through `cg4dbg`. The CG6 doesn't use it, so its netlist doesn't depend on when it was built.
- **A bare Nano.** No board is needed to check a CG4 build: `make load B=build/my-cg4` on a Nano by itself shows an XOR test pattern at 1152×900 on its HDMI output.

[../fpga/README.md](../fpga/README.md) describes the gateware's modules, the testbenches and the measured limits.
