#!/usr/bin/env python3
"""
JLCPCB fabrication + assembly files from hw/cg4_hdmi.kicad_pcb (the routed board, never modified).

  python3 tools/jlc_export.py

Writes hw/jlcpcb/:
  cg4_hdmi_gerbers.zip   Gerbers + Excellon drill (upload as the PCB)
  bom_jlcpcb.csv         Comment, Designator, Footprint, LCSC Part #
  cpl_jlcpcb.csv         Designator, Mid X, Mid Y, Layer, Rotation
Only the SMD parts are assembled. M1 (Tang Nano 20K) and the through-hole parts P1, RN1 and JP1
(hand-soldered, see hw/bom_digikey_tht.csv) are left out of BOM and CPL.
"""
import csv, os, subprocess, sys, tempfile, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
HW = os.path.join(HERE, "..", "hw")
PCB = os.path.join(HW, "cg4_hdmi.kicad_pcb")
OUT = os.path.join(HW, "jlcpcb")
KC = "/Applications/KiCad/KiCad.app/Contents/MacOS/kicad-cli"

# value -> (LCSC part, manufacturer part). Checked on lcsc.com / jlcpcb.com 2026-11-29.
LCSC = {
    "74LVC16244A": ("C7822", "TI SN74LVC16244ADGGR"),       # JLC stock 50 on 2026-11-29; same TSSOP-48
    "74LVC16374A": ("C7665", "TI SN74LVC16374ADGGR"),       # in stock at LCSC; same TSSOP-48
    "74LVC244A":   ("C6079", "Nexperia 74LVC244APW,118"),
    "74LVC2G32":   ("C2862085", "TI SN74LVC2G32DCTR (DCT / SM8)"),
    "SS34":        ("C8678", "SS34 40V 3A SMA"),
    "100nF":       ("C1591", "Samsung CL10B104KB8NNNC"),
    "10uF":        ("C15850", "Samsung CL21A106KAYNNNE"),
    "4x22R":       ("C107373", "Yageo YC164-JR-0722RL"),
    "22R":         ("C23345", "UNI-ROYAL 0603WAF220JT5E"),
}
# through-hole parts are hand-soldered (hw/bom_digikey_tht.csv), the module is supplied
SKIP = {"M1", "P1", "RN1", "JP1"}


def run(*args):
    r = subprocess.run([KC, *args], capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stderr or r.stdout)


def main():
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as t:
        # ---- Gerbers + drill
        g = os.path.join(t, "g") + "/"
        run("pcb", "export", "gerbers", "-o", g, "--layers",
            "F.Cu,In1.Cu,In2.Cu,B.Cu,F.Paste,B.Paste,F.Silkscreen,B.Silkscreen,F.Mask,B.Mask,Edge.Cuts",
            "--subtract-soldermask", PCB)
        run("pcb", "export", "drill", "-o", g, "--format", "excellon", "--excellon-separate-th",
            "--generate-map", "--map-format", "gerberx2", PCB)
        z = os.path.join(OUT, "cg4_hdmi_gerbers.zip")
        with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
            for f in sorted(os.listdir(g)):
                zf.write(os.path.join(g, f), f)
        # ---- placement
        pos = os.path.join(t, "pos.csv")
        run("pcb", "export", "pos", "-o", pos, "--format", "csv", "--units", "mm", "--side", "both",
            "--exclude-dnp", PCB)
        rows = list(csv.DictReader(open(pos)))

    parts = [r for r in rows if r["Ref"] not in SKIP]
    with open(os.path.join(OUT, "cpl_jlcpcb.csv"), "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["Designator", "Mid X", "Mid Y", "Layer", "Rotation"])
        for r in parts:
            w.writerow([r["Ref"], r["PosX"] + "mm", r["PosY"] + "mm",
                        "Top" if r["Side"] == "top" else "Bottom", r["Rot"]])

    groups = {}
    for r in parts:
        groups.setdefault((r["Val"], r["Package"]), []).append(r["Ref"])
    missing = []
    with open(os.path.join(OUT, "bom_jlcpcb.csv"), "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["Comment", "Designator", "Footprint", "LCSC Part #", "Manufacturer Part"])
        for (val, pkg), refs in sorted(groups.items(), key=lambda kv: kv[1][0]):
            lcsc, mpn = LCSC.get(val, ("", ""))
            if not mpn:
                missing.append(val)
            w.writerow([val, ",".join(sorted(refs, key=lambda s: (s.rstrip("0123456789"), int(s[len(s.rstrip("0123456789")):] or 0)))),
                        pkg, lcsc, mpn])
    u8 = [r for r in parts if r["Ref"] == "U8"]
    print(f"wrote {OUT}: gerbers zip, BOM ({len(groups)} lines), CPL ({len(parts)} parts)")
    if u8 and "SOT-23-8" in u8[0]["Package"]:
        print("WARNING: U8 still has the SOT-23-8 footprint. Run Tools > Update PCB from Schematic,"
              " re-route U8, then rerun this script.")
    if missing:
        print("WARNING: no part number for values:", missing)


if __name__ == "__main__":
    main()
