#!/usr/bin/env python3
"""
Create hw/cg4_hdmi.kicad_pcb: outline, P4 position and 4-layer stack copied from
the v1 board, footprints placed, nets assigned from tools/design.py, inner planes.
Routing is left to the user (Freerouting or by hand).

Must run with KiCad's bundled Python (it needs the pcbnew module):
  /Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/3.9/bin/python3 tools/gen_pcb.py
Refuses to overwrite an existing board unless --force is given (it would wipe routing).
"""
import os, sys, uuid
import pcbnew

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import design as D

HW = os.path.join(HERE, "..", "hw")
OUT = os.path.join(HW, "cg4_hdmi.kicad_pcb")
KFP = "/Applications/KiCad/KiCad.app/Contents/SharedSupport/footprints"
mm = pcbnew.FromMM

# Board outline: Sun drawing "P4 slave card" 270-1288-01, intermediate size. The v1 board is
# not to spec, so only its P4 connector position is reused. Datum = right-hand DIN41612 mounting
# hole; x grows to the left and y towards the rear edge in the drawing.
P4_POS, P4_ROT = (207.6704, 46.1264), 90.0          # pad a1 at (207.67, 46.126)
DX, DY = 292.04, 43.886 + 160.02                    # drawing datum (0,0): rear row of holes
EDGE = (DX - 220.98 + 4.81, DY + 26.42 - 195.58,    # left, top (backplane side)
        DX + 4.81, DY + 26.42)                      # right, bottom (rear edge)
NOTCH = (DX - 12.20, DY + 13.97)                    # rear-right corner step: x from, rear edge y
OUTLINE = [(EDGE[0], EDGE[1]), (EDGE[2], EDGE[1]), (EDGE[2], NOTCH[1]), (NOTCH[0], NOTCH[1]),
           (NOTCH[0], EDGE[3]), (EDGE[0], EDGE[3])]
NANO_FP_EDGE = 51.46                                # module edge (HDMI end) from J5 pin 1, footprint +X
MODULE_OVERHANG = 1.0                               # module edge past the board edge, mm
# HDMI (centred between the module's socket rows) on the drawing's 9-pin connector position:
# right flange hole at 100.98 mm from the datum, DE9 flange holes 24.99 mm apart.
MODULE_X = DX - (100.98 + 24.99 / 2)                # = 178.565
MOD_Y1 = EDGE[3] + MODULE_OVERHANG - NANO_FP_EDGE   # y of module pins 1 / 21 (north end)
# two M3 holes either side of the HDMI receptacle, for a user-made bracket
BRACKET_HOLES = {"H5": (MODULE_X - 20.0, EDGE[3] - 5.3), "H6": (MODULE_X + 20.0, EDGE[3] - 5.3)}

# Standoff holes, Sun drawing "P4 slave card" 270-1288-01: 3.96 mm plated, on a grid whose
# datum is the right-hand DIN41612 mounting hole (292.04, 43.886 here). Rows: the DIN hole line
# and 160.02 mm towards the rear edge; columns 0, 90.18 and (intermediate card) 210.03 mm.
# The rear row is aligned under the DIN holes (90.00 apart; the drawing's 90.18 is within the
# hole clearance). The two DIN-row holes at 0 / 90.18 are the connector's own mounting holes.
STANDOFFS = {"H1": (DX, DY), "H2": (DX - 90.0, DY),
             "H3": (DX - 210.03, DY), "H4": (DX - 210.03, DY - 160.02)}


def uid(*parts):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "cg4_hdmi/" + "/".join(map(str, parts))))


def load_fp(fpid):
    lib, name = fpid.split(":")
    path = os.path.join(HW, "cg4_hdmi.pretty") if lib == "cg4_hdmi" else os.path.join(KFP, lib + ".pretty")
    fp = pcbnew.FootprintLoad(path, name)
    if fp is None:
        raise SystemExit(f"footprint not found: {fpid}")
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp


def pad_pos(fp, num):
    for p in fp.Pads():
        if p.GetNumber() == num:
            v = p.GetPosition()
            return pcbnew.ToMM(v.x), pcbnew.ToMM(v.y)
    raise KeyError(num)


def main():
    if os.path.exists(OUT) and "--force" not in sys.argv:
        raise SystemExit(f"{OUT} exists - pass --force to regenerate (destroys routing)")
    b = pcbnew.BOARD()
    b.SetCopperLayerCount(4)
    b.SetLayerName(pcbnew.In1_Cu, "In1.Cu")
    b.SetLayerName(pcbnew.In2_Cu, "In2.Cu")
    ds = b.GetDesignSettings()
    ds.SetCopperLayerCount(4)
    ds.m_MinClearance = mm(0.15)
    ds.m_TrackMinWidth = mm(0.15)
    ds.m_ViasMinSize = mm(0.5)
    ds.m_MinThroughDrill = mm(0.3)
    nc = ds.m_NetSettings.GetDefaultNetclass()
    nc.SetClearance(mm(0.15)); nc.SetTrackWidth(mm(0.2)); nc.SetViaDiameter(mm(0.6)); nc.SetViaDrill(mm(0.3))

    # outline
    for (x0, y0), (x1, y1) in zip(OUTLINE, OUTLINE[1:] + OUTLINE[:1]):
        r = pcbnew.PCB_SHAPE(b)
        r.SetShape(pcbnew.SHAPE_T_SEGMENT)
        r.SetStart(pcbnew.VECTOR2I(mm(x0), mm(y0)))
        r.SetEnd(pcbnew.VECTOR2I(mm(x1), mm(y1)))
        r.SetLayer(pcbnew.Edge_Cuts); r.SetWidth(mm(0.05))
        b.Add(r)

    # nets
    nets = {}
    for n in sorted(D.netmap()):
        ni = pcbnew.NETINFO_ITEM(b, n)
        b.Add(ni)
        nets[n] = ni

    sheet_uuid = {k: uid("sheetsym", k) for k, _, _ in D.SHEETS}

    # placement table: ref -> (x, y, rot)
    X0 = 214.0
    place = {
        # write-data/read-data pairs under the data pins, address/control under the address pins
        "U3": (X0, 64.0, 90), "U4": (X0 + 19, 64.0, 90),
        "U5": (X0, 84.0, 90), "U6": (X0 + 19, 84.0, 90),
        "U1": (X0 + 43, 64.0, 90), "U2": (X0 + 62, 64.0, 90),
        "U7": (X0 + 45, 84.0, 90), "U8": (X0 + 58, 84.0, 0),
        "RN1": (X0 + 45, 96.0, 0),
        "C16": (286.0, 56.0, 0), "JP1": (247.0, 222.0, 0),
        # module power parts, kept at the same offsets from the module centre
        "D1": (MODULE_X + 3.8, 170.0, 90), "C17": (MODULE_X + 3.8, 164.0, 0),
        "C15": (MODULE_X + 14.6, 216.0, 90),
        # series termination next to the module pins (row pitch 2.54 from pin 1 at y = MOD_Y1)
        "RA1": (MODULE_X - 14.6, MOD_Y1 + 1.5 * 2.54, 180), "RA2": (MODULE_X - 14.6, MOD_Y1 + 5.5 * 2.54, 180),
        "RA3": (MODULE_X - 14.6, MOD_Y1 + 9.5 * 2.54, 180), "RA4": (MODULE_X - 14.6, MOD_Y1 + 13.5 * 2.54, 180),
        "RA5": (MODULE_X - 14.6, MOD_Y1 + 16.5 * 2.54 + 0.8, 180),
        "RA6": (MODULE_X + 14.6, MOD_Y1 + 3.5 * 2.54, 0), "RA7": (MODULE_X + 14.6, MOD_Y1 + 8.5 * 2.54, 0),
        "R1": (MODULE_X + 14.6, MOD_Y1 + 16 * 2.54, 0),
        "RA8": (250.0, 84.0, 0),
    }
    caps = {"U1": ("C1", "C2"), "U2": ("C3", "C4"), "U3": ("C5", "C6"), "U4": ("C7", "C8"),
            "U5": ("C9", "C10"), "U6": ("C11", "C12"), "U7": ("C13",), "U8": ("C14",)}
    for u, cs in caps.items():
        x, y, _ = place[u]
        for i, c in enumerate(cs):
            place[c] = (x - 4 + 8 * i, y - 7.5, 0) if len(cs) == 2 else (x + 6, y + 3, 90)

    for ref, c in D.COMPONENTS.items():
        fp = load_fp(c["fp"])
        fp.SetReference(ref)
        fp.SetValue(c["value"])
        unit1 = uid(c["sheet"], "sym", ref, 1)
        fp.SetPath(pcbnew.KIID_PATH(f"/{sheet_uuid[c['sheet']]}/{unit1}"))
        b.Add(fp)
        for p in fp.Pads():
            n = c["pins"].get(p.GetNumber())
            if n:
                p.SetNet(nets[n])
        if ref == "P1":
            fp.SetOrientationDegrees(P4_ROT)
            fp.SetPosition(pcbnew.VECTOR2I(mm(P4_POS[0]), mm(P4_POS[1])))
            ax, ay = pad_pos(fp, "a1")
            assert abs(ax - 207.67) < 0.05 and abs(ay - 46.126) < 0.05, (ax, ay)
        elif ref == "M1":
            # module +X (towards HDMI) must point to board +Y (rear edge)
            for rot in (0, 90, 180, 270):
                fp.SetOrientationDegrees(rot)
                fp.SetPosition(pcbnew.VECTOR2I(0, 0))
                x1, y1 = pad_pos(fp, "1"); x20, y20 = pad_pos(fp, "20"); x21, y21 = pad_pos(fp, "21")
                if abs(x20 - x1) < .01 and y20 - y1 > 48 and x21 - x1 < -20:
                    break
            else:
                raise SystemExit("no module orientation found")
            # J5 row on the right, J6 row 20.32 mm to its left; centred on MODULE_X
            tx = MODULE_X + 10.16
            ty = EDGE[3] + MODULE_OVERHANG - NANO_FP_EDGE
            fp.SetPosition(pcbnew.VECTOR2I(mm(tx - x1), mm(ty - y1)))
            fp.Reference().SetPosition(pcbnew.VECTOR2I(mm(MODULE_X), mm(MOD_Y1 + 12)))
        else:
            x, y, rot = place[ref]
            fp.SetOrientationDegrees(rot)
            fp.SetPosition(pcbnew.VECTOR2I(mm(x), mm(y)))

    # standoff holes (board-only: no schematic symbols, no net)
    for ref, (x, y) in STANDOFFS.items():
        fp = load_fp("MountingHole:MountingHole_4mm_Pad")
        fp.SetReference(ref); fp.SetValue("standoff 3.96")
        fp.SetBoardOnly(True); fp.SetExcludedFromBOM(True); fp.SetExcludedFromPosFiles(True)
        fp.SetPosition(pcbnew.VECTOR2I(mm(x), mm(y)))
        b.Add(fp)

    for ref, (x, y) in BRACKET_HOLES.items():
        fp = load_fp("MountingHole:MountingHole_3.2mm_M3_Pad")
        fp.SetReference(ref); fp.SetValue("M3 bracket")
        fp.SetBoardOnly(True); fp.SetExcludedFromBOM(True); fp.SetExcludedFromPosFiles(True)
        fp.SetPosition(pcbnew.VECTOR2I(mm(x), mm(y)))
        b.Add(fp)

    # inner planes: In1 = GND, In2 = +3V3 (with +5V island to be drawn by hand if wanted)
    for layer, net in ((pcbnew.In1_Cu, "GND"), (pcbnew.In2_Cu, "+3V3")):
        z = pcbnew.ZONE(b)
        z.SetLayer(layer)
        z.SetNet(nets[net])
        z.SetLocalClearance(mm(0.3))
        z.SetMinThickness(mm(0.25))
        z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
        ol = z.Outline()
        ol.NewOutline()
        for x, y in OUTLINE:                      # fill is clipped to the board edge
            ol.Append(mm(x), mm(y))
        z.SetZoneName(f"{net}_plane")
        b.Add(z)

    # silkscreen
    for txt, x, y, sz in (("CG4-HDMI  rev 0.1", 120, 60, 3.0),
                          ("Sun CG4 P4 framebuffer - Tang Nano 20K", 120, 66, 1.5),
                          ("M1: low-profile sockets, HDMI to rear panel", 140, 172, 1.2)):
        t = pcbnew.PCB_TEXT(b)
        t.SetText(txt); t.SetPosition(pcbnew.VECTOR2I(mm(x), mm(y)))
        t.SetLayer(pcbnew.F_SilkS); t.SetTextSize(pcbnew.VECTOR2I(mm(sz), mm(sz)))
        t.SetTextThickness(mm(sz * 0.15))
        b.Add(t)

    # zones are filled when the board is opened (press B) - ZONE_FILLER crashes headless
    b.Save(OUT)
    txt = open(OUT).read().replace('(paper "A4")', '(paper "A3")', 1)   # PAGE_INFO isn't exposed to Python
    open(OUT, "w").write(txt)
    print("saved", os.path.abspath(OUT))
    set_netclasses()


def set_netclasses():
    """Power net class (0.5 mm tracks, 0.8/0.4 vias) in the project file; Freerouting honours it."""
    import json
    pro = os.path.join(HW, "cg4_hdmi.kicad_pro")
    d = json.load(open(pro))
    ns = d.setdefault("net_settings", {})
    cls = [c for c in ns.get("classes", []) if c.get("name") != "Power"]
    base = dict(next((c for c in cls if c.get("name") == "Default"), {}))
    base.update(name="Power", track_width=0.5, clearance=0.15, via_diameter=0.8, via_drill=0.4, priority=0)
    ns["classes"] = cls + [base]
    ns["netclass_patterns"] = [{"netclass": "Power", "pattern": n} for n in sorted(D.POWER_NETS)]
    json.dump(d, open(pro, "w"), indent=2)
    print("net class Power:", ", ".join(sorted(D.POWER_NETS)))


if __name__ == "__main__":
    main()
