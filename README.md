# CG4 and CG6 graphics cards for sun3 P4 bus

100% AI-built implementation of the SUN3 CG4/6 in FPGA. It's basically a P4 adapter carrier board for a Sipeed Tang Nano FPGA, with a couple of discrete components to multiplex its bus since there aren't enough pins available. The FPGA simulates the BT RAMDAC, the control PAL logic and the video memory - aside from providing the HDMI output. For the CG6, full implementation of the TEC provides 2D and 3D support just like the original.

You can switch between CG4 and CG6 by building and deploying a new bitstream to the card. You cannot flash the FPGA with the sun3 powered on, but you don't have to take the card out.

This is based on the [original replica](https://github.com/54weasels/cg4) which was 100% hand-traced, built and developed. Sadly the "real" replica is not economically feasible given the number of obsolete parts it contains. If AI isn't your thing that's fine, the original is still available.

You can check out what went into building this by following the [conversation](docs/build-history.md). Updated auto-routing got much better and took care of the board in minutes.

**Version 1.0.0** (December 2026) is the first public release. Changes and fixes will come as 1.x versions and revisions, listed in [CHANGELOG.md](CHANGELOG.md).

## Status

Both versions work in a Sun 3/60 (boot PROM 3.0.1, SunOS 4.1.1). The boot PROM console, SunView and OpenWindows display over HDMI with no artifacts, and the card passes its own tests on the Sun (December 2026). Open items are listed in [docs/architecture.md](docs/architecture.md#4-status-and-open-items).

**CG4:** the colour plane, overlay and enable planes and the Bt458 RAMDAC, as on Sun's original card. The kernel finds it as `cgfour0`.

**CG6 (GX):** the kernel finds it as `cgsix0`, and the software that uses it runs:
- the boot PROM console, drawn by the card's drawing engine;
- SunView and its demos, OpenWindows 2.0 and its demos, and the XGL 1.1 demos, 2D and 3D;
- sundiag's `cg6test`, which checks the drawing engine, the TEC, the colour map and a 3D render.

The CG6 has all three of the GX's parts:
- the **FBC**, the drawing engine: points, lines, triangles, quadrilaterals, rectangles, blits and text, with raster ops, plane and pixel masks, patterns and clipping;
- the **TEC**, the transform engine, all of it: matrix products, 2D and 3D vertex transforms, clip checks, viewport scaling, the perspective divide and loading the results into the FBC. Its 36-bit number format and arithmetic were fitted to a real GX bit for bit;
- the **THC**: video timing, the vertical-retrace interrupt and the 32×32 hardware cursor.

It was checked against a real SBus GX in a SPARCstation 1+, with a set of 14,569 numbered tests that runs on the real card, on this one in the 3/60, and in simulation. All 113 register tests match the GX. All but 228 of the drawing and TEC tests do too. The rest are corner cases whose GX behaviour isn't modelled yet:
- blits whose source and destination differ in size, and a triangle in an inverted clip window, which libpixrect and X never draw;
- in the TEC: a divide by a negative w, a divide with fewer than four columns, and COMMANDs whose result overlaps their operands.

The details are in [docs/cg6.md](docs/cg6.md).

## Performance (CG6)

- **The TEC is faster than the real GX's in every case measured.** A 2D vertex, as OpenWindows sends them, takes 222 ns, against at least 247 ns on the GX. The heaviest 3D vertex (a 4×4 matrix, clip check, viewport and perspective divide) takes 1.2 µs, against at least 1.4 µs.
- **In the 3/60, the 68020 sets the pace.** Each vertex write goes through as fast as the CPU can send it (940 ns a write) for everything up to a 4×4 transform with viewport scaling.
- **The FBC fills** about 123 full screens a second, about 128 Mpixel/s, with or without a plane mask.

The measurements and how they were taken are in [docs/cg6.md](docs/cg6.md#status-and-performance).

## Known issues

- **CG6:** while XGL 1.1's `xgl_logo` demo runs under OpenWindows, the whole picture goes black for under a second now and then. The Sun keeps running, and nothing else does it. It is still open.
- Tested only in a Sun 3/60. Other sun3 machines with a P4 slot have not been tried.

## Try it

You need the board with a Tang Nano 20K on it, an HDMI monitor, and a computer with `openFPGALoader` (it comes with [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)). The bitstreams that were tested in the 3/60 are in the repository, so you don't have to build anything.

With the Sun **powered off** (the card can stay in its slot), plug the Nano's USB-C into the computer and flash one of them:

```
openFPGALoader -b tangnano20k --write-flash --verify fpga/build/cg4/cg4_hdmi.fs      # CG4
openFPGALoader -b tangnano20k --write-flash --verify fpga/build/cg6tec2/cg6_hdmi.fs  # CG6 (GX)
```

Then unplug the USB and power the Sun on. The CG6 needs the GENERIC kernel, or one configured with `cgsix0`.

[docs/getting-started.md](docs/getting-started.md) has the details: making the board, the video-mode jumpers, the Sun's PROM and kernel, building the bitstreams from source, and checking the card from the Sun.

## Where things are

| Path | What |
|---|---|
| [docs/getting-started.md](docs/getting-started.md) | making the board, flashing it, setting up the Sun, building from source |
| [CHANGELOG.md](CHANGELOG.md) | releases, their bitstreams and what they were tested with |
| [docs/architecture.md](docs/architecture.md) | the spec: host-visible behaviour, board, pin map, mechanics, gateware outline |
| [docs/cg6.md](docs/cg6.md) | the CG6 (GX): what it does, how it was checked against a real GX, performance, FPGA budget |
| [docs/build-history.md](docs/build-history.md) | how it was designed and brought up |
| `tools/`, `hw/` | netlist source and generators; the routed KiCad project and fabrication files |
| [fpga/](fpga/README.md) | gateware, testbenches, build and flash |
| [fpga/hosttest/](fpga/hosttest/README.md) | test programs that run on the Sun |

Have fun!
