# Changelog

Versions are MAJOR.MINOR.REVISION:
- **A minor version** (1.1, 1.2, …) ships new bitstreams: fixes or additions to the gateware.
- **A revision** (1.0.1, 1.0.2, …) changes only the documentation, tools or test programs; the bitstreams stay as they were.

Each entry names the bitstreams it ships and what they were tested with. How to flash them is in [docs/getting-started.md](docs/getting-started.md).

## 1.0.0 (2026-12-18)

The first public release.

### Bitstreams

| Card | File | Build | clk / pclk |
|---|---|---|---|
| CG4 | `fpga/build/cg4/cg4_hdmi.fs` | 12112137 | 133.9 / 125.6 MHz |
| CG6 (GX) | `fpga/build/cg6tec2/cg6_hdmi.fs` | 12151038 (seed 5) | 94.9 / 122.3 MHz |

The board is `hw/` as committed on 2026-12-01.

### Tested

Both bitstreams were tested in a Sun 3/60 with boot PROM 3.0.1 and SunOS 4.1.1's GENERIC kernel, at 1152×900 over HDMI.

**CG4:**
- the boot PROM console, SunView and OpenWindows, with no artifacts;
- `cg4test`, `cg4seq` and `cg4dbg test` pass.

**CG6:**
- the boot PROM console, SunView and its demos (`cursor_demo` and `canvas_demo` included), OpenWindows 2.0 and its demos, and XGL 1.1's demos;
- `cg6vec` (version 1, seed 1):
  - `regs` matches the real GX in all 113 tests;
  - the six TEC suites give the simulation's results in all 8,100 tests;
  - the ten drawing suites give the same results in simulation as they did on the 3/60 with the previous build, 12142104, in all 14,456 tests;
  - no bus timeouts;
- `tectime`, a million iterations of each case, with no faults.

sundiag's `cg6test` passed on the first build with the TEC (12132352). The TEC was rewritten since; the rewrite gives the same results bit for bit in simulation.

### Known issues

- **CG6:** while XGL 1.1's `xgl_logo` runs under OpenWindows, the whole picture goes black for under a second now and then. The Sun keeps running, and nothing else does it.
- **CG6, compared with a real GX** ([docs/cg6.md](docs/cg6.md)): 228 of the 14,569 `cg6vec` tests differ, in corner cases not modelled yet:
  - blits whose source and destination differ in size (60 tests);
  - one triangle in an inverted clip window;
  - TEC: a divide by a negative w, a divide with fewer than four columns, and COMMANDs whose result overlaps their operands (167 tests).
- **CG6, not done yet:** PICK mode's test window, and the LINEAR/HRMONO modes.
- **Both:** the SDRAM's timing margin hasn't been measured.
- **Mechanics:** there is no rear bracket yet. With standard sockets the HDMI receptacle sits above the rear-panel opening ([docs/getting-started.md](docs/getting-started.md) section 2).
