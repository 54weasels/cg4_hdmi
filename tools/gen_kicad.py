#!/usr/bin/env python3
"""
Generate the KiCad project (symbols, footprint, schematic sheets) for CG4-HDMI
from tools/design.py.  Output goes to hw/.

    python3 tools/gen_kicad.py

Every pin gets a short wire stub ending in a global label / power symbol /
no-connect flag, so connectivity is exactly the tables in design.py.
"""
import os, uuid, math, json, datetime
import design as D

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hw")
PROJ = "cg4_hdmi"
LIB = "cg4_hdmi"
G = 2.54
DATE = datetime.date.today().isoformat()
REV = "0.1"


def uid(*parts):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "cg4_hdmi/" + "/".join(map(str, parts))))


def f(x):
    s = f"{x:.4f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def snap(v, g=1.27):
    return round(round(v / g) * g, 4)


def q(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


FONT = "(effects (font (size 1.27 1.27)))"
FONT_HIDE = "(effects (font (size 1.27 1.27)) hide)"
FONT_L = "(effects (font (size 1.27 1.27)) (justify left))"

# ---------------------------------------------------------------------------
# Symbol library model
# ---------------------------------------------------------------------------
class Pin:
    def __init__(self, num, name, etype, x, y, ang, length=G, hidden=False):
        self.num, self.name, self.etype = str(num), name, etype
        self.x, self.y, self.ang, self.length, self.hidden = x, y, ang, length, hidden

    def sexpr(self):
        h = " hide" if self.hidden else ""
        return (f'(pin {self.etype} line (at {f(self.x)} {f(self.y)} {self.ang}) (length {f(self.length)}){h} '
                f'(name {q(self.name)} {FONT}) (number {q(self.num)} {FONT}))')


class Sym:
    def __init__(self, name, ref, desc="", power=False, units=1, fp="", pin_names_hide=False,
                 pin_numbers_hide=False):
        self.name, self.ref, self.desc, self.power = name, ref, desc, power
        self.units = units
        self.graphics = {}   # unit -> list of sexpr strings (unit 0 = common)
        self.pins = {}       # unit -> [Pin]
        self.fp = fp
        self.pin_names_hide = pin_names_hide
        self.pin_numbers_hide = pin_numbers_hide
        self.value = name

    def add_pin(self, unit, pin):
        self.pins.setdefault(unit, []).append(pin)

    def add_gfx(self, unit, s):
        self.graphics.setdefault(unit, []).append(s)

    def pin_by_num(self, num):
        for u, pl in self.pins.items():
            for p in pl:
                if p.num == str(num):
                    return u, p
        raise KeyError(f"{self.name} pin {num}")

    def sexpr(self, prefix):
        nm = f"{prefix}{self.name}"
        out = [f"(symbol {q(nm)}"]
        if self.power:
            out.append("(power)")
        if self.pin_numbers_hide:
            out.append("(pin_numbers hide)")
        if self.pin_names_hide:
            out.append("(pin_names (offset 0) hide)")
        else:
            out.append("(pin_names (offset 0.508))")
        out.append("(exclude_from_sim no) (in_bom {}) (on_board {})".format(
            "no" if self.power else "yes", "no" if self.power else "yes"))
        rp = "(at 0 1.27 0)"
        out.append(f'(property "Reference" {q(self.ref)} {rp} {FONT_HIDE if self.power else FONT})')
        out.append(f'(property "Value" {q(self.value)} (at 0 -1.27 0) {FONT})')
        out.append(f'(property "Footprint" {q(self.fp)} (at 0 0 0) {FONT_HIDE})')
        out.append(f'(property "Datasheet" "" (at 0 0 0) {FONT_HIDE})')
        out.append(f'(property "Description" {q(self.desc)} (at 0 0 0) {FONT_HIDE})')
        units = sorted(set(self.graphics) | set(self.pins))
        for u in units:
            out.append(f'(symbol {q(f"{self.name}_{u}_1")}')
            out += self.graphics.get(u, [])
            out += [p.sexpr() for p in self.pins.get(u, [])]
            out.append(")")
        out.append(")")
        return "\n".join(out)


def rect(x1, y1, x2, y2, fill="background"):
    return (f"(rectangle (start {f(x1)} {f(y1)}) (end {f(x2)} {f(y2)}) "
            f"(stroke (width 0.254) (type default)) (fill (type {fill})))")


def poly(pts, fill="none", w=0.254):
    p = " ".join(f"(xy {f(x)} {f(y)})" for x, y in pts)
    return f"(polyline (pts {p}) (stroke (width {w}) (type default)) (fill (type {fill})))"


def text(s, x, y, size=1.27):
    return f'(text {q(s)} (at {f(x)} {f(y)} 0) (effects (font (size {size} {size}))))'


def box_symbol(name, ref, left, right, top=(), bottom=(), width=20.32, desc="", fp="", unit=1, sym=None,
               title=None):
    """left/right: list of (num, name, type) or None for a gap."""
    s = sym or Sym(name, ref, desc, fp=fp)
    rows = max(len(left), len(right))
    h = (rows + 1) * G
    top_y = round((rows - 1) / 2 * G / G) * G + G  # first pin row y
    y0 = math.ceil((rows - 1) / 2) * G
    ytop = y0 + G + (2 * G if top else 0)
    ybot = y0 - rows * G - (2 * G if bottom else 0)
    hw = width / 2
    s.add_gfx(unit, rect(-hw, ytop, hw, ybot))
    s.ytop = max(getattr(s, "ytop", -1e9), ytop + (G + 1.27 if top else 0))
    s.ybot = min(getattr(s, "ybot", 1e9), ybot - (G + 1.27 if bottom else 0))
    if title:
        s.add_gfx(unit, text(title, 0, ytop + 1.27 + (G if top else 0)))
    for i, e in enumerate(left):
        if e:
            s.add_pin(unit, Pin(e[0], e[1], e[2], -hw - G, y0 - i * G, 0))
    for i, e in enumerate(right):
        if e:
            s.add_pin(unit, Pin(e[0], e[1], e[2], hw + G, y0 - i * G, 180))
    for i, e in enumerate(top):
        x = (i - (len(top) - 1) / 2) * G
        s.add_pin(unit, Pin(e[0], e[1], e[2], x, ytop + G, 270))
    for i, e in enumerate(bottom):
        x = (i - (len(bottom) - 1) / 2) * G
        s.add_pin(unit, Pin(e[0], e[1], e[2], x, ybot - G, 90))
    return s


SYMS = {}


def build_symbols():
    # 74LVC16244A
    P = D.P16244
    left = [(P[f"{n}A{k}"], f"{n}A{k}", "input") for n in range(1, 5) for k in range(1, 5)]
    left += [None] + [(P[f"{n}OE"], f"~{{{n}OE}}", "input") for n in range(1, 5)]
    right = [(P[f"{n}Y{k}"], f"{n}Y{k}", "tri_state") for n in range(1, 5) for k in range(1, 5)]
    top = [(p, "VCC", "power_in") for p in D.VCC48]
    bot = [(p, "GND", "power_in") for p in D.GND48]
    SYMS["74LVC16244A"] = box_symbol("74LVC16244A", "U", left, right, top, bot, 25.4,
                                     "16-bit buffer/line driver, 3-state, 5V tolerant I/O",
                                     "Package_SO:TSSOP-48_6.1x12.5mm_P0.5mm")
    # 74LVC16374A
    P = D.P16374
    left = [(P[f"{h}D{k}"], f"{h}D{k}", "input") for h in (1, 2) for k in range(1, 9)]
    left += [None, (P["1CLK"], "1CLK", "input"), (P["2CLK"], "2CLK", "input"),
             (P["1OE"], "~{1OE}", "input"), (P["2OE"], "~{2OE}", "input")]
    right = [(P[f"{h}Q{k}"], f"{h}Q{k}", "tri_state") for h in (1, 2) for k in range(1, 9)]
    SYMS["74LVC16374A"] = box_symbol("74LVC16374A", "U", left, right, top, bot, 25.4,
                                     "16-bit edge-triggered D flip-flop, 3-state, 5V tolerant I/O",
                                     "Package_SO:TSSOP-48_6.1x12.5mm_P0.5mm")
    # 74LVC244A
    P = D.P244
    left = [(P[f"1A{k}"], f"1A{k}", "input") for k in range(1, 5)] + [(P["1OE"], "~{1OE}", "input"), None] + \
           [(P[f"2A{k}"], f"2A{k}", "input") for k in range(1, 5)] + [(P["2OE"], "~{2OE}", "input")]
    right = [(P[f"1Y{k}"], f"1Y{k}", "tri_state") for k in range(1, 5)] + [None, None] + \
            [(P[f"2Y{k}"], f"2Y{k}", "tri_state") for k in range(1, 5)]
    SYMS["74LVC244A"] = box_symbol("74LVC244A", "U", left, right, [(20, "VCC", "power_in")],
                                   [(10, "GND", "power_in")], 15.24,
                                   "Octal buffer, 3-state, 5V tolerant", "Package_SO:TSSOP-20_4.4x6.5mm_P0.65mm")
    # 74LVC2G32
    P = D.P2G32
    left = [(P["1A"], "1A", "input"), (P["1B"], "1B", "input"), None, (P["2A"], "2A", "input"), (P["2B"], "2B", "input")]
    right = [None, (P["1Y"], "1Y", "output"), None, None, (P["2Y"], "2Y", "output")]
    s = box_symbol("74LVC2G32", "U", left, right, [(8, "VCC", "power_in")], [(4, "GND", "power_in")], 10.16,
                   "Dual 2-input OR gate, 5V tolerant inputs (TI DCT / SM8)", "Package_SO:SSOP-8_2.95x2.8mm_P0.65mm")
    SYMS["74LVC2G32"] = s
    # resistors
    SYMS["R_Pack04"] = box_symbol("R_Pack04", "RN", [(str(i), f"R{i}", "passive") for i in range(1, 5)],
                                  [(str(9 - i), f"R{i}", "passive") for i in range(1, 5)], width=7.62,
                                  desc="4 resistor array, convex, 0603", fp="Resistor_SMD:R_Array_Convex_4x0603")
    SYMS["R"] = box_symbol("R", "R", [("1", "~", "passive")], [("2", "~", "passive")], width=5.08,
                           desc="Resistor", fp="Resistor_SMD:R_0603_1608Metric")
    # Tang Nano 20K
    left, right = [], []
    for pad, v, net in D.nano_pads():
        if isinstance(v, str):
            nm, et = v, "passive"
        else:
            nm, et = f"IO{v}/{D.NANO_SHARED.get(v, '')}".rstrip("/"), "bidirectional"
        hp = int(pad)
        lbl = f"J5.{hp}" if hp <= 20 else f"J6.{hp-20}"
        e = (pad, f"{lbl} {nm}".replace(" 10k^", "").replace("(BL616)", "*"), et)
        (right if hp <= 20 else left).append(e)
    SYMS["TangNano20K"] = box_symbol("TangNano20K", "M", left, right, (), (), 66.04,
                                     "Sipeed Tang Nano 20K (GW2AR-LV18QN88) on 2x 1x20 2.54mm sockets, HDMI on module",
                                     f"{LIB}:TangNano20K_Socket", title="Tang Nano 20K (top view: J6 left, J5 right)")
    # P4 connector, 3 units (rows a, b, c)
    s = Sym("P4_DIN41612", "P", "Sun P4 bus, DIN 41612 3x32 male (card side)", units=3,
            fp="Connector_DIN:DIN41612_R_3x32_Male_Vertical_THT")
    for u, row in enumerate("abc", 1):
        ent = [(f"{row}{i}", D.p4_pin_name(f"{row}{i}"), "passive") for i in range(1, 33)]
        box_symbol(None, None, [], ent, width=12.7, sym=s, unit=u, title=f"P4 row {row}")
    SYMS["P4_DIN41612"] = s
    # passives
    c = Sym("C", "C", "Unpolarized capacitor", pin_names_hide=True, pin_numbers_hide=True)
    c.add_gfx(1, poly([(-2.032, 0.762), (2.032, 0.762)], w=0.508))
    c.add_gfx(1, poly([(-2.032, -0.762), (2.032, -0.762)], w=0.508))
    c.add_pin(1, Pin(1, "~", "passive", 0, 3.81, 270, 3.048))
    c.add_pin(1, Pin(2, "~", "passive", 0, -3.81, 90, 3.048))
    SYMS["C"] = c
    d = Sym("D_Schottky", "D", "Schottky diode", pin_names_hide=True, pin_numbers_hide=True)
    d.add_gfx(1, poly([(1.27, 1.27), (1.27, -1.27), (-1.27, 0), (1.27, 1.27)], fill="none"))
    d.add_gfx(1, poly([(-1.905, 0.635), (-1.905, 1.27), (-1.27, 1.27), (-1.27, -1.27), (-0.635, -1.27), (-0.635, -0.635)]))
    d.add_pin(1, Pin(1, "K", "passive", -3.81, 0, 0))
    d.add_pin(1, Pin(2, "A", "passive", 3.81, 0, 180))
    SYMS["D_Schottky"] = d
    rn = box_symbol("R_Network09", "RN", [(1, "COM", "passive")],
                    [(i, f"R{i-1}", "passive") for i in range(2, 11)], width=7.62,
                    desc="9-resistor bussed network, SIP-10", fp="Resistor_THT:R_Array_SIP10")
    SYMS["R_Network09"] = rn
    jp = box_symbol("Jumper_2x2", "JP", [(1, "1", "passive"), (3, "3", "passive")],
                    [(2, "2", "passive"), (4, "4", "passive")], width=5.08,
                    desc="2x2 jumper header", fp="Connector_PinHeader_2.54mm:PinHeader_2x02_P2.54mm_Vertical")
    SYMS["Jumper_2x2"] = jp
    # power symbols
    for nm in ("+5V", "+3V3", "+5V_MOD"):
        p = Sym(nm, "#PWR", f"Power symbol for net {nm}", power=True, pin_names_hide=True)
        p.add_gfx(0, poly([(-0.762, 1.27), (0, 2.54), (0.762, 1.27)]))
        p.add_gfx(0, poly([(0, 0), (0, 2.54)]))
        p.add_pin(0, Pin(1, "~", "power_in", 0, 0, 90, 0, hidden=True))
        SYMS[nm] = p
    p = Sym("GND", "#PWR", "Power symbol for net GND", power=True, pin_names_hide=True)
    p.add_gfx(0, poly([(0, 0), (0, -1.27), (1.27, -1.27), (0, -2.54), (-1.27, -1.27), (0, -1.27)]))
    p.add_pin(0, Pin(1, "~", "power_in", 0, 0, 270, 0, hidden=True))
    SYMS["GND"] = p
    p = Sym("PWR_FLAG", "#FLG", "Marks a net as driven by a power source", power=True, pin_names_hide=True)
    p.add_gfx(0, poly([(0, 0), (0, 1.27), (-1.016, 1.905), (0, 2.54), (1.016, 1.905), (0, 1.27)]))
    p.add_pin(0, Pin(1, "~", "power_out", 0, 0, 90, 0, hidden=True))
    SYMS["PWR_FLAG"] = p


# ---------------------------------------------------------------------------
# Schematic sheet writer
# ---------------------------------------------------------------------------
class Sheet:
    def __init__(self, key, title, fname, paper, page, sheet_uuid):
        self.key, self.title, self.fname, self.paper, self.page = key, title, fname, paper, page
        self.uuid = uid("sheet", key)
        self.sheet_uuid = sheet_uuid      # uuid of the sheet symbol in root
        self.items = []
        self.used = set()
        self.pwr_n = 0

    def path(self):
        return f"/{ROOT_UUID}/{self.sheet_uuid}"

    def wire(self, x1, y1, x2, y2):
        self.items.append(f"(wire (pts (xy {f(x1)} {f(y1)}) (xy {f(x2)} {f(y2)})) "
                          f"(stroke (width 0) (type default)) (uuid {q(uid(self.key,'w',x1,y1,x2,y2))}))")

    def junction(self, x, y):
        self.items.append(f"(junction (at {f(x)} {f(y)}) (diameter 0) (color 0 0 0 0) (uuid {q(uid(self.key,'j',x,y))}))")

    def noconn(self, x, y):
        self.items.append(f"(no_connect (at {f(x)} {f(y)}) (uuid {q(uid(self.key,'nc',x,y))}))")

    def glabel(self, net, x, y, ang):
        just = {0: "left", 180: "right", 90: "left", 270: "right"}[ang]
        self.items.append(
            f"(global_label {q(net)} (shape bidirectional) (at {f(x)} {f(y)} {ang}) (fields_autoplaced yes) "
            f"(effects (font (size 1.27 1.27)) (justify {just})) (uuid {q(uid(self.key,'gl',net,x,y))}) "
            f'(property "Intersheetrefs" "${{INTERSHEET_REFS}}" (at {f(x)} {f(y)} 0) {FONT_HIDE}))')

    def text(self, s, x, y, size=2.0):
        self.items.append(f'(text {q(s)} (exclude_from_sim no) (at {f(x)} {f(y)} 0) '
                          f'(effects (font (size {size} {size})) (justify left top)) (uuid {q(uid(self.key,"t",s[:40],x,y))}))')

    def place(self, libname, ref, value, x, y, unit=1, fp=None, desc=None, ang=0, power=False):
        sym = SYMS[libname]
        self.used.add(libname)
        if hasattr(sym, "ytop") and not power:
            ry, vy = y - sym.ytop - 1.27 - (2.54 if libname in ("TangNano20K", "P4_DIN41612") else 0), y - sym.ybot + 1.27
            rx = x + (sym.ytop * 0 + 6.35 if libname in ("TangNano20K", "P4_DIN41612") else 0)
        else:
            ry, vy, rx = y - 2.54, y + (3.81 if libname == "GND" else -3.81 if power else 2.54), x
        if libname in ("C", "D_Schottky"):
            ry, vy, rx = y - 1.27, y + 1.27, x + 3.81
        props = [
            f'(property "Reference" {q(ref)} (at {f(rx)} {f(ry)} 0) {FONT_HIDE if power else (FONT_L if libname in ("C","D_Schottky") else FONT)})',
            f'(property "Value" {q(value)} (at {f(rx if libname in ("C","D_Schottky") else x)} {f(vy)} 0) {FONT_L if libname in ("C","D_Schottky") else FONT})',
            f'(property "Footprint" {q(fp if fp is not None else sym.fp)} (at {f(x)} {f(y)} 0) {FONT_HIDE})',
            f'(property "Datasheet" "" (at {f(x)} {f(y)} 0) {FONT_HIDE})',
            f'(property "Description" {q(desc or sym.desc)} (at {f(x)} {f(y)} 0) {FONT_HIDE})',
        ]
        pins = []
        for u, pl in sym.pins.items():
            if u in (0, unit):
                for p in pl:
                    pins.append(f'(pin {q(p.num)} (uuid {q(uid(self.key, ref, unit, "pin", p.num))}))')
        self.items.append(
            f"(symbol (lib_id {q(LIB + ':' + libname)}) (at {f(x)} {f(y)} {ang}) (unit {unit}) "
            f"(exclude_from_sim no) (in_bom {'no' if power else 'yes'}) (on_board {'no' if power else 'yes'}) (dnp no) "
            f"(uuid {q(uid(self.key, 'sym', ref, unit))}) " + " ".join(props) + " " + " ".join(pins) +
            f' (instances (project {q(PROJ)} (path {q(self.path())} (reference {q(ref)}) (unit {unit})))))')

    def power(self, net, x, y):
        self.pwr_n += 1
        ref = f"#PWR_{self.key}_{self.pwr_n:03d}"
        self.place(net, ref, net, x, y, power=True)

    def flag(self, net, x, y):
        """power symbol + PWR_FLAG at the same point"""
        x, y = snap(x), snap(y)
        self.power(net, x, y)
        self.pwr_n += 1
        self.place("PWR_FLAG", f"#FLG_{self.key}_{self.pwr_n:03d}", "PWR_FLAG", x, y, power=True)

    def component(self, ref, x, y, unit=1, stub=2.54):
        """place component and terminate every pin of this unit per design.py"""
        x, y = snap(x), snap(y)
        c = D.COMPONENTS[ref]
        sym = SYMS[c["sym"]]
        self.place(c["sym"], ref, c["value"], x, y, unit=unit, fp=c["fp"], desc=c["desc"] or None)
        rails = {}
        for u, pl in sym.pins.items():
            if u not in (0, unit):
                continue
            for p in pl:
                net = c["pins"].get(p.num)
                px, py = x + p.x, y - p.y
                dx, dy = {0: (-1, 0), 180: (1, 0), 270: (0, -1), 90: (0, 1)}[p.ang]
                if net in D.POWER_NETS and dx == 0 and sum(
                        1 for q2 in pl if c["pins"].get(q2.num) == net and q2.ang == p.ang) > 1:
                    rails.setdefault((net, dy), []).append((px, py))
                    continue
                if net is None:
                    self.noconn(px, py)
                    continue
                ex, ey = px + dx * stub, py + dy * stub
                self.wire(px, py, ex, ey)
                if net in D.POWER_NETS:
                    self.power(net, ex, ey)
                else:
                    ang = {(-1, 0): 180, (1, 0): 0, (0, -1): 90, (0, 1): 270}[(dx, dy)]
                    self.glabel(net, ex, ey, ang)
        # several VCC/GND pins on one edge: stub each, join with one rail, one power symbol
        for (net, dy), pts in rails.items():
            pts.sort()
            ry = pts[0][1] + dy * stub
            for px, py in pts:
                self.wire(px, py, px, ry)
            for (xa, _), (xb, _) in zip(pts, pts[1:]):
                self.wire(xa, ry, xb, ry)
            for xa, _ in pts[1:-1]:
                self.junction(xa, ry)
            self.junction(pts[0][0], ry) if len(pts) > 1 else None
            self.power(net, pts[0][0] - 2.54, ry)
            self.wire(pts[0][0] - 2.54, ry, pts[0][0], ry)

    def write(self, root=False, sheets=()):
        lib = "\n".join(SYMS[n].sexpr(LIB + ":") for n in sorted(self.used))
        tb = (f'(title_block (title {q("CG4-HDMI - " + self.title)}) (date {q(DATE)}) (rev {q(REV)}) '
              f'(company "Sun CG4 P4 framebuffer, Tang Nano 20K reimplementation") '
              f'(comment 1 "Generated by tools/gen_kicad.py from tools/design.py"))')
        body = [f'(kicad_sch (version 20231120) (generator "eeschema") (generator_version "8.0") '
                f'(uuid {q(ROOT_UUID if root else self.uuid)}) (paper {q(self.paper)}) {tb}',
                f"(lib_symbols {lib})"]
        body += self.items
        if root:
            for sh in sheets:
                body.append(sh)
            body.append('(sheet_instances (path "/" (page "1")))')
        body.append(")")
        with open(os.path.join(ROOT, self.fname), "w") as fh:
            fh.write("\n".join(body) + "\n")


ROOT_UUID = uid("root")


def gen_sheets():
    sheets = {}
    page = 2
    for key, title, fname in D.SHEETS:
        sheets[key] = Sheet(key, title, fname, "A2" if key == "bus" else "A3", page, uid("sheetsym", key))
        page += 1

    # ---- P4 connector & power -------------------------------------------
    s = sheets["p4"]
    for u, x in ((1, 60), (2, 150), (3, 240)):
        s.component("P1", x, 110.49, unit=u)
    s.component("D1", 100.33, 228.6)
    s.component("C16", 130.81, 228.6)
    s.component("C17", 148.59, 228.6)
    for i, n in enumerate(("+5V", "+5V_MOD", "GND")):
        s.flag(n, 180.34 + i * 15.24, 228.6)
    s.text("P4 pinout copied 1:1 from the v1 reproduction (../cg4/schematics/kicad).\n"
           "VEE (-5.2V, a31/b31) only fed the ECL pixel clock and is not used.\n"
           "b5-b9 stay grounded exactly as on the original (possible ID straps).\n"
           "D1: the Nano 20K ties USB VBUS straight to its 5V rail (fuse only),\n"
           "so the Schottky keeps a plugged-in USB cable from back-feeding the host.", 30, 250)

    # ---- bus buffers ----------------------------------------------------------
    s = sheets["bus"]
    cols = (75, 205, 335, 465)
    for ref, x in zip(("U1", "U2", "U3", "U4"), cols):
        s.component(ref, x, 90.17)
    for ref, x in zip(("U5", "U6"), cols[:2]):
        s.component(ref, x, 215.9)
    s.component("U7", cols[2], 205.74)
    s.component("U8", cols[3], 195.58)
    s.component("RN1", cols[3], 248.92)
    s.component("RA8", cols[2], 256.54)
    for i in range(14):
        s.component(f"C{i+1}", 60.96 + i * 12.7, 320.04)
    s.text("U1/U2: address + control -> FD  |  U3/U4: write data -> FD  |  U5/U6: FD -> read data (registered)\n"
           "Only one of U1-U4 is enabled at a time (FPGA sequences nOE_AL/AH/DL/DH).\n"
           "U8 ORs P4AS- into the DSACK and read-data output enables, so both release within a few ns of\n"
           "P4AS- going high (P4 spec 6r: DSACK tristate <= 15 ns after AS) regardless of FPGA latency.\n"
           "RN1 holds every enable inactive and INTY- negated until the FPGA has configured.\n"
           "C1-C12: two per 48-pin device, C13: U7, C14: U8 - place next to the VCC pins.", 30, 345)

    # ---- FPGA module ---------------------------------------------------------
    s = sheets["fpga"]
    s.component("M1", 190.5, 125.73)
    s.component("JP1", 330.2, 76.2)
    s.component("C15", 330.2, 116.84)
    s.flag("+3V3", 355.6, 116.84)   # sourced by the module's own 3.3 V buck (MT3520B)
    for i, ref in enumerate(D.R_MOD):
        s.component(ref, 45.72 + (i // 4) * 50.8, 40.64 + (i % 4) * 25.4)
    s.text("Module pins 51 (audio amp enable) and 79 (WS2812) are left open: firmware keeps the amp off\n"
           "and uses the WS2812 as a status LED. FD3/FD13 carry the SD-card 10k pull-ups, the LED pins carry\n"
           "the active-low enables (activity indicators). IO75/IO76/IO86 also go to the BL616 USB bridge;\n"
           "its stock debugger firmware leaves them high-Z.\n"
           "The module's HDMI receptacle lines up with the 9-pin opening of the P4 slave-card drawing\n"
           "(270-1288-01); mount it low (low-profile sockets or soldered) to suit the panel height.\n"
           "RA1-RA7, R1: series termination at the module for FD and the FPGA-driven lines (RA8 at U7).\n"
           "Fit 22R, or 0R if the lines turn out clean.\n"
           "JP1: MODE1:MODE0 open = 1, jumper = 0. 11 = 1152x900@60, 10 = 1280x1024@50 (1:1 centred),\n"
           "01 = 1920x1080@30 x1.2, 00 = 1920x1080@30 1:1.", 30, 200)

    # ---- root ---------------------------------------------------------------
    root = Sheet("root", "Top level", f"{PROJ}.kicad_sch", "A4", 1, None)
    root.uuid = ROOT_UUID
    sheet_items = []
    for i, (key, title, fname) in enumerate(D.SHEETS):
        sh = sheets[key]
        x, y = 30 + i * 85, 60
        sheet_items.append(
            f"(sheet (at {f(x)} {f(y)}) (size 70 40) (fields_autoplaced yes) "
            f"(stroke (width 0.1524) (type solid)) (fill (color 0 0 0 0.0000)) (uuid {q(sh.sheet_uuid)}) "
            f'(property "Sheetname" {q(title)} (at {f(x)} {f(y - 0.7)} 0) (effects (font (size 1.27 1.27)) (justify left bottom))) '
            f'(property "Sheetfile" {q(fname)} (at {f(x)} {f(y + 40.6)} 0) (effects (font (size 1.27 1.27)) (justify left top))) '
            f'(instances (project {q(PROJ)} (path {q("/" + ROOT_UUID)} (page {q(str(sh.page))})))))')
    root.text("CG4-HDMI: Sun CG4 (P4 bus, 1152x900, 8-bit colour + overlay + enable, Bt458) reimplemented\n"
              "on a Sipeed Tang Nano 20K with HDMI output. All connectivity is generated from tools/design.py;\n"
              "see docs/architecture.md.", 30, 130)
    root.write(root=True, sheets=sheet_items)
    for sh in sheets.values():
        sh.write()


# ---------------------------------------------------------------------------
# Library files, footprint, project
# ---------------------------------------------------------------------------
def gen_lib():
    with open(os.path.join(ROOT, f"{LIB}.kicad_sym"), "w") as fh:
        fh.write('(kicad_symbol_lib (version 20231120) (generator "gen_kicad.py") (generator_version "8.0")\n')
        for n in sorted(SYMS):
            fh.write(SYMS[n].sexpr("") + "\n")
        fh.write(")\n")
    with open(os.path.join(ROOT, "sym-lib-table"), "w") as fh:
        fh.write(f'(sym_lib_table (version 7)\n  (lib (name "{LIB}")(type "KiCad")(uri "${{KIPRJMOD}}/{LIB}.kicad_sym")(options "")(descr "CG4-HDMI project symbols"))\n)\n')
    with open(os.path.join(ROOT, "fp-lib-table"), "w") as fh:
        fh.write(f'(fp_lib_table (version 7)\n  (lib (name "{LIB}")(type "KiCad")(uri "${{KIPRJMOD}}/{LIB}.pretty")(options "")(descr "CG4-HDMI project footprints"))\n)\n')


def gen_footprint():
    """Tang Nano 20K on two 1x20 2.54 mm sockets.
    Origin = J5 pin 1. +X towards the HDMI end, J6 row at +20.32 mm.
    Geometry from Sipeed iBOM Tang_Nano_20K_3920 (board 54.09 x 22.60 mm)."""
    os.makedirs(os.path.join(ROOT, f"{LIB}.pretty"), exist_ok=True)
    L = []
    L.append('(footprint "TangNano20K_Socket" (version 20240108) (generator "gen_kicad.py") (layer "F.Cu")')
    L.append('(descr "Sipeed Tang Nano 20K on 2x 1x20 2.54mm low-profile sockets, rows 20.32mm apart. '
             'Pads 1-20 = J5 1-20, pads 21-40 = J6 1-20. HDMI at +X end.")')
    L.append('(tags "Tang Nano 20K FPGA module socket")')
    L.append('(property "Reference" "M1" (at 24.13 -3.5 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))')
    L.append('(property "Value" "TangNano20K" (at 24.13 23.5 0) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))')
    L.append('(attr through_hole)')
    x0, y0, x1, y1 = -2.632, -1.134, 51.46, 21.47
    def line(l, a, b, c, d, w):
        L.append(f'(fp_line (start {f(a)} {f(b)}) (end {f(c)} {f(d)}) (stroke (width {w}) (type default)) (layer "{l}"))')
    for l, w, m in (("F.Fab", 0.1, 0), ("F.CrtYd", 0.05, 0.5), ("F.SilkS", 0.12, 0.2)):
        a, b, c, d = x0 - m, y0 - m, x1 + m, y1 + m
        line(l, a, b, c, b, w); line(l, c, b, c, d, w); line(l, c, d, a, d, w); line(l, a, d, a, b, w)
    # HDMI receptacle (from iBOM: 10 x 16.1 mm, centred on the module axis, front at the board edge)
    line("F.Fab", 40.28, 2.11, 51.46, 2.11, 0.1); line("F.Fab", 40.28, 18.21, 51.46, 18.21, 0.1)
    line("F.Fab", 40.28, 2.11, 40.28, 18.21, 0.1)
    L.append('(fp_text user "HDMI" (at 45.8 10.16 90) (layer "F.SilkS") (effects (font (size 1.5 1.5) (thickness 0.2))))')
    L.append('(fp_text user "USB-C" (at 1.2 10.16 90) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))')
    L.append('(fp_text user "J5" (at -1.5 -2.2 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))')
    L.append('(fp_text user "J6" (at -1.5 22.5 0) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))')
    for i in range(20):
        for base, y in ((1, 0.0), (21, 20.32)):
            n = base + i
            shape = "rect" if n in (1, 21) else "circle"
            L.append(f'(pad "{n}" thru_hole {shape} (at {f(i*G)} {f(y)}) (size 1.7 1.7) (drill 1.0) '
                     f'(layers "*.Cu" "*.Mask"))')
    L.append(")")
    with open(os.path.join(ROOT, f"{LIB}.pretty", "TangNano20K_Socket.kicad_mod"), "w") as fh:
        fh.write("\n".join(L) + "\n")


def gen_project():
    pro = os.path.join(ROOT, f"{PROJ}.kicad_pro")
    if os.path.exists(pro):
        return
    data = {"meta": {"filename": f"{PROJ}.kicad_pro", "version": 1},
            "board": {"design_settings": {}},
            "schematic": {"legacy_lib_dir": "", "legacy_lib_list": []},
            "sheets": [[ROOT_UUID, "Root"]] + [[uid("sheetsym", k), t] for k, t, _ in D.SHEETS],
            "text_variables": {}}
    with open(pro, "w") as fh:
        json.dump(data, fh, indent=2)


if __name__ == "__main__":
    os.makedirs(ROOT, exist_ok=True)
    build_symbols()
    gen_lib()
    gen_footprint()
    gen_sheets()
    gen_project()
    print("written to", os.path.abspath(ROOT))
