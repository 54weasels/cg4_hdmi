# CG4 and CG6 graphics cards for sun3 P4 bus

100% AI-built implementation of the SUN3 CG4/6 in FPGA. It's basically a P4 adapter carrier board for a Sipeed Tang Nano FPGA, with a couple of discrete components to multiplex its bus since there aren't enough pins available. The FPGA simulates the BT RAMDAC, the control PAL logic and the video memory - aside from providing the HDMI output. For the CG6, full implementation of the TEC provides 2D and 3D support just like the original.

You can switch between CD4 and CG6 by building and deploying a new bitstream to the card. you cannot flash the FPGA with the sun3 powered on, but you don't have to take the card out.

This is based on the [original replica](https://github.com/54weasels/cg4) which was 100% hand-traced, built and developed. Sadly the "real" replica is not economically feasible given the number of obsolete parts it contains. If AI isn't your thing that's fine, the original is still available.

You can check out what went into building this by following the [conversation](docs/build-history.md). Updated auto-routing got much better and took care of the board in minutes.

## Status

Working in a Sun 3/60 under SunOS 4.1: the boot PROM console, OpenWindows and Sunview displays over HDMI with no artifacts for both versions, and the card passes its own access tests on the Sun (December 2026). CG6 acceleration for both 2D and 3D for CG6 also works and passes all the tests. Open items are listed in [docs/architecture.md](docs/architecture.md#4-status-and-open-items).

## Where things are

| Path | What |
|---|---|
| [docs/architecture.md](docs/architecture.md) | the spec: host-visible behaviour, board, pin map, mechanics, gateware outline |
| [docs/build-history.md](docs/build-history.md) | how it was designed and brought up |
| [docs/cg6.md](docs/cg6.md) | the CG6 (GX) implementation |
| `tools/`, `hw/` | netlist source and generators; the routed KiCad project and fabrication files |
| [fpga/](fpga/README.md) | gateware, testbenches, build and flash |
| [fpga/hosttest/](fpga/hosttest/README.md) | test programs that run on the Sun |

Have fun!
