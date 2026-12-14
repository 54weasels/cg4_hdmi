# Results from a real GX

These are the reference results for `cg6vec` (`../../../hosttest/cg6/`), taken on a SPARCstation
with an SBus GX. Record the machine, the card's part number, the PROM version and the
`cg6vec info` output with them.

| File | What |
|---|---|
| `gx_info.txt` | `cg6vec info` |
| `gx_v1_s1.txt` | `cg6vec run all 1`: one CRC per test, version 1, seed 1 |
| `gx_v1_s1_raw_SUITE.txt` | `cg6vec raw SUITE 1 IDX...`: everything those tests read |
| `io/gx_NAME.txt` | `cg6vec io @NAME.txt` with the probes in `../../../hosttest/cg6/io/NAME.txt` |

The GX here is a SPARCstation 1+ ("nuisance", SunOS 4.1.4) with an SBus GX in slot 3, serial
console at 9600 8N1. The `linex` results in `gx_v1_s1.txt` were rerun on 2026-12-13 with
`cg6vec.c`'s `s_linex` fix: 643 changed.

The probe outputs (2026-12-13):

| File | What it pinned down |
|---|---|
| `io/gx_status.txt` | DRAWSTATUS for chosen slot sets: the enclosing exemption, the line guard-band rule |
| `io/gx_misc.txt` | MISC's three 2-bit buffer fields, over 512 writes |
| `io/gx_probes.txt` | `probes.py`: line ties, triangles, quadrilaterals, bowties |
| `io/gx_invclip.txt` | Draws in inverted clip windows (min > max) |
| `io/gx_overflow.txt` | The sticky STATUS bit 21 on relative-coordinate overflow |
| `gx_v1_s1_raw_blit.txt` | 20 failing blits, 12 of them with source and destination of different sizes |

Compare a simulation slice against them from `fpga/sim`:

```
make vec SUITE=line N=200 REF=cg6/golden/gx_v1_s1.txt
```

or with the scripts in `../../../hosttest/cg6/`: `simsuite.sh SUITE N` for a whole suite in
parallel, `iocheck.sh NAME` for a probe set.
