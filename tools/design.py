"""
CG4-HDMI: single source of truth for the circuit.

Everything (KiCad symbols, schematic sheets, PCB netlist checks) is generated
from the tables in this file, so the connectivity lives in one place.
Run tools/gen_kicad.py to regenerate hw/.
"""

# ---------------------------------------------------------------------------
# P4 connector: pin -> net.  Copied 1:1 from the v1 reproduction netlist
# (../cg4/schematics/kicad), which is the reference.
# ---------------------------------------------------------------------------
P4 = {}
for i in range(16):
    P4[f"a{i+1}"] = f"P4_D{i}"
    P4[f"c{i+1}"] = f"P4_D{i+16}"
P4["a17"] = "GND"
for i in range(13):
    P4[f"a{18+i}"] = f"P4_A{i}"
P4["a31"] = None            # VEE -5.2 V (only the ECL clock used it) - not connected
P4["a32"] = "+5V"
for p in (1, 3, 5, 6, 7, 8, 9, 12, 17, 21, 24, 26, 27):
    P4[f"b{p}"] = "GND"
P4.update({
    "b2": "P4_CLK", "b4": None, "b10": "P4_DSACK0_N", "b11": "P4_DSACK1_N",
    "b13": "+5V", "b14": "+5V", "b15": "+5V", "b16": "+5V",
    "b18": "P4_SIZ0", "b19": "P4_SIZ1", "b20": "P4_WRITE_N",
    "b22": "P4_INTY_N", "b23": "P4_EN_VIDEO", "b25": "P4_AS_N",
    "b28": "P4_DISACC_N", "b29": "P4_DS_N", "b30": "P4_INIT_N",
    "b31": None, "b32": "+5V",
})
P4["c17"] = "GND"
for i in range(12):
    P4[f"c{18+i}"] = f"P4_A{13+i}"
P4.update({"c30": "GND", "c31": "P4_CS3_N", "c32": "+5V"})
assert len(P4) == 96

# Pin names shown on the P4 symbol (signal names as in the v1 schematic / P4 spec)
def p4_pin_name(pin):
    n = P4[pin]
    if n is None:
        return "VEE" if pin in ("a31", "b31") else "NC"
    return n.replace("P4_", "")

# ---------------------------------------------------------------------------
# Tang Nano 20K (rev 3921-3923). Pad number = J5 pin (1..20) or 20 + J6 pin.
# FPGA pin numbers from Sipeed schematic Tang_Nano_20K_3923.
# ---------------------------------------------------------------------------
NANO_J5 = ["5V", "GND", 76, 80, 42, 41, 56, 54, 51, 48, 55, 49, 86, 79, "GND", "3V3", 72, 71, 53, 52]
NANO_J6 = [73, 74, 75, 85, 77, 15, 16, 27, 28, 25, 26, 29, 30, 31, 17, 20, 19, 18, "3V3", "GND"]
# on-board functions sharing the header pins (for documentation / symbol)
NANO_SHARED = {
    76: "SPI_MOSI(BL616)", 80: "SD_D2 10k^", 42: "LCD_R3", 41: "LCD_R4", 56: "I2S_BCLK",
    54: "I2S_DIN", 51: "PA_SD/EN", 48: "LCD_DE", 55: "I2S_LRCK", 49: "LCD_BL",
    86: "SPI_DIR(BL616)", 79: "WS2812", 72: "HSPI_D1", 71: "HSPI_D0", 53: "DCD_CLK",
    52: "DCD_DAT", 73: "HSPI_D2", 74: "HSPI_D3", 75: "SPI_MISO(BL616)", 85: "SD_D1 10k^",
    77: "LCD_CK", 15: "LED0", 16: "LED1", 27: "LCD_B7", 28: "LCD_B6", 25: "LCD_HS",
    26: "LCD_VS", 29: "LCD_B5", 30: "LCD_B4", 31: "LCD_B3", 17: "LED2", 20: "LED5",
    19: "LED4", 18: "LED3",
}
# FPGA pin -> carrier net
FPGA_PIN_NET = {
    # 16-bit internal bus FD[15:0]
    73: "FD0", 74: "FD1", 75: "FD2", 85: "FD3", 77: "FD4", 27: "FD5", 28: "FD6", 25: "FD7",
    26: "FD8", 29: "FD9", 30: "FD10", 31: "FD11", 76: "FD12", 80: "FD13", 42: "FD14", 41: "FD15",
    # buffer enables (active low) - on the LED pins, so the LEDs show bus activity
    15: "nOE_AL", 16: "nOE_AH", 17: "nOE_DL", 18: "nOE_DH", 19: "nEN_RD", 20: "nEN_DSK",
    # read-data register clocks
    56: "CK_L", 54: "CK_H",
    # direct strobes
    48: "AS_IN", 71: "CLK_IN", 52: "DS_IN",
    55: "DSACK0_O", 49: "DSACK1_O", 72: "INTY_O",
    # configuration jumpers
    86: "MODE0", 53: "MODE1",
    # 51 (audio amp enable) and 79 (WS2812 status LED) are left unconnected on purpose
}
NANO_PWR = {"5V": "+5V_MOD", "GND": "GND", "3V3": "+3V3"}

# Series termination (22R, 0R if not needed) for the ~100 mm run between the module and the
# buffers. FPGA-driven lines and FD are terminated at the module (net "<name>_M" on the module
# side). The U7-driven strobes are terminated at U7 (net "<name>_B" on the U7 side).
# 4x0603 arrays: element i = pad i (module/U7 side) to pad 9-i. Grouped by module pin order.
R_MOD = {   # ref -> lines in pad 1..4 order
    # left row (J6), arrays rotated 180 deg on the board: listed south to north
    "RA1": ["FD3", "FD2", "FD1", "FD0"],
    "RA2": ["FD5", "nOE_AH", "nOE_AL", "FD4"],
    "RA3": ["FD9", "FD8", "FD7", "FD6"],
    "RA4": ["nEN_DSK", "nOE_DL", "FD11", "FD10"],
    "RA5": [None, None, "nOE_DH", "nEN_RD"],
    # right row (J5), not rotated: north to south
    "RA6": ["FD12", "FD13", "FD14", "FD15"],
    "RA7": ["CK_L", "CK_H", "DSACK0_O", "DSACK1_O"],
    "R1":  ["INTY_O"],
}
R_U7 = {"RA8": ["AS_IN", "CLK_IN", "DS_IN", None]}
TERM_M = {n for v in R_MOD.values() for n in v if n}
TERM_B = {n for v in R_U7.values() for n in v if n}

def mod_net(n):
    return n + "_M" if n and n in TERM_M else n

def u7_net(n):
    return n + "_B" if n in TERM_B else n

def nano_pads():
    """list of (pad, fpga_pin_or_power, net)"""
    out = []
    for i, v in enumerate(NANO_J5):
        out.append((str(i + 1), v, NANO_PWR[v] if isinstance(v, str) else mod_net(FPGA_PIN_NET.get(v))))
    for i, v in enumerate(NANO_J6):
        out.append((str(21 + i), v, NANO_PWR[v] if isinstance(v, str) else mod_net(FPGA_PIN_NET.get(v))))
    return out

# ---------------------------------------------------------------------------
# Logic parts: pin number -> net
# ---------------------------------------------------------------------------
# 74LVC16244A (TSSOP-48 DGG) pinout
P16244 = {
    "1OE": 1, "1Y1": 2, "1Y2": 3, "1Y3": 5, "1Y4": 6, "2Y1": 8, "2Y2": 9, "2Y3": 11, "2Y4": 12,
    "3Y1": 13, "3Y2": 14, "3Y3": 16, "3Y4": 17, "4Y1": 19, "4Y2": 20, "4Y3": 22, "4Y4": 23,
    "4OE": 24, "3OE": 25, "4A4": 26, "4A3": 27, "4A2": 29, "4A1": 30, "3A4": 32, "3A3": 33,
    "3A2": 35, "3A1": 36, "2A4": 37, "2A3": 38, "2A2": 40, "2A1": 41, "1A4": 43, "1A3": 44,
    "1A2": 46, "1A1": 47, "2OE": 48,
}
P16374 = {
    "1OE": 1, "1Q1": 2, "1Q2": 3, "1Q3": 5, "1Q4": 6, "1Q5": 8, "1Q6": 9, "1Q7": 11, "1Q8": 12,
    "2Q1": 13, "2Q2": 14, "2Q3": 16, "2Q4": 17, "2Q5": 19, "2Q6": 20, "2Q7": 22, "2Q8": 23,
    "2OE": 24, "2CLK": 25, "2D8": 26, "2D7": 27, "2D6": 29, "2D5": 30, "2D4": 32, "2D3": 33,
    "2D2": 35, "2D1": 36, "1D8": 37, "1D7": 38, "1D6": 40, "1D5": 41, "1D4": 43, "1D3": 44,
    "1D2": 46, "1D1": 47, "1CLK": 48,
}
VCC48 = (7, 18, 31, 42)
GND48 = (4, 10, 15, 21, 28, 34, 39, 45)
P244 = {"1OE": 1, "1A1": 2, "2Y4": 3, "1A2": 4, "2Y3": 5, "1A3": 6, "2Y2": 7, "1A4": 8, "2Y1": 9,
        "2A1": 11, "1Y4": 12, "2A2": 13, "1Y3": 14, "2A3": 15, "1Y2": 16, "2A4": 17, "1Y1": 18, "2OE": 19}
P2G32 = {"1A": 1, "1B": 2, "2Y": 3, "2A": 5, "2B": 6, "1Y": 7}


def buf16244(inputs, outputs, oe):
    """inputs/outputs: 16 nets each, index i -> (n=i//4+1, k=i%4+1)"""
    m = {}
    for i in range(16):
        n, k = i // 4 + 1, i % 4 + 1
        m[P16244[f"{n}A{k}"]] = inputs[i]
        m[P16244[f"{n}Y{k}"]] = outputs[i]
    for n in range(1, 5):
        m[P16244[f"{n}OE"]] = oe
    for p in VCC48: m[p] = "+3V3"
    for p in GND48: m[p] = "GND"
    return m


def reg16374(inputs, outputs, clk, oe):
    m = {}
    for i in range(16):
        h, k = i // 8 + 1, i % 8 + 1
        m[P16374[f"{h}D{k}"]] = inputs[i]
        m[P16374[f"{h}Q{k}"]] = outputs[i]
    m[P16374["1CLK"]] = m[P16374["2CLK"]] = clk
    m[P16374["1OE"]] = m[P16374["2OE"]] = oe
    for p in VCC48: m[p] = "+3V3"
    for p in GND48: m[p] = "GND"
    return m


FD = [f"FD{i}" for i in range(16)]
D_LO = [f"P4_D{i}" for i in range(16)]
D_HI = [f"P4_D{i}" for i in range(16, 32)]
A_LO = [f"P4_A{i}" for i in range(16)]
A_HI = [f"P4_A{i}" for i in range(16, 24)] + [
    "P4_SIZ0", "P4_SIZ1", "P4_WRITE_N", "P4_A24",
    "P4_CS3_N", "P4_DISACC_N", "P4_EN_VIDEO", "P4_INIT_N"]

U7 = {P244["1OE"]: "GND",
      P244["1A1"]: "P4_AS_N", P244["1Y1"]: u7_net("AS_IN"),
      P244["1A2"]: "P4_CLK", P244["1Y2"]: u7_net("CLK_IN"),
      P244["1A3"]: "INTY_O", P244["1Y3"]: "P4_INTY_N",
      P244["1A4"]: "P4_DS_N", P244["1Y4"]: u7_net("DS_IN"),
      P244["2OE"]: "OE_DSK_N",
      P244["2A1"]: "DSACK0_O", P244["2Y1"]: "P4_DSACK0_N",
      P244["2A2"]: "DSACK1_O", P244["2Y2"]: "P4_DSACK1_N",
      P244["2A3"]: "GND", P244["2Y3"]: None,
      P244["2A4"]: "GND", P244["2Y4"]: None,
      10: "GND", 20: "+3V3"}
U8 = {P2G32["1A"]: "P4_AS_N", P2G32["1B"]: "nEN_DSK", P2G32["1Y"]: "OE_DSK_N",
      P2G32["2A"]: "P4_AS_N", P2G32["2B"]: "nEN_RD", P2G32["2Y"]: "OE_RD_N",
      4: "GND", 8: "+3V3"}

RN1_NETS = ["nOE_AL", "nOE_AH", "nOE_DL", "nOE_DH", "nEN_RD", "nEN_DSK", "INTY_O", "MODE0", "MODE1"]

# ---------------------------------------------------------------------------
# Component list: ref -> dict(sym, value, footprint, pins{num:net}, sheet)
# ---------------------------------------------------------------------------
C0603 = "Capacitor_SMD:C_0603_1608Metric"
C0805 = "Capacitor_SMD:C_0805_2012Metric"
TSSOP48 = "Package_SO:TSSOP-48_6.1x12.5mm_P0.5mm"

COMPONENTS = {}

def add(ref, sym, value, fp, pins, sheet, desc=""):
    COMPONENTS[ref] = dict(sym=sym, value=value, fp=fp, pins={str(k): v for k, v in pins.items()},
                           sheet=sheet, desc=desc)

add("P1", "P4_DIN41612", "P4 (DIN41612 3x32 male)", "Connector_DIN:DIN41612_R_3x32_Male_Vertical_THT",
    P4, "p4")
add("D1", "D_Schottky", "SS34", "Diode_SMD:D_SMA", {1: "+5V_MOD", 2: "+5V"}, "p4",
    "blocks back-feed from the Nano's USB VBUS into the host")
add("C16", "C", "10uF", C0805, {1: "+5V", 2: "GND"}, "p4")
add("C17", "C", "10uF", C0805, {1: "+5V_MOD", 2: "GND"}, "p4")

add("U1", "74LVC16244A", "74LVC16244A", TSSOP48, buf16244(A_LO, FD, "nOE_AL"), "bus", "A0-A15 -> FD")
add("U2", "74LVC16244A", "74LVC16244A", TSSOP48, buf16244(A_HI, FD, "nOE_AH"), "bus", "A16-A24 + control -> FD")
add("U3", "74LVC16244A", "74LVC16244A", TSSOP48, buf16244(D_LO, FD, "nOE_DL"), "bus", "write data D0-D15 -> FD")
add("U4", "74LVC16244A", "74LVC16244A", TSSOP48, buf16244(D_HI, FD, "nOE_DH"), "bus", "write data D16-D31 -> FD")
add("U5", "74LVC16374A", "74LVC16374A", TSSOP48, reg16374(FD, D_LO, "CK_L", "OE_RD_N"), "bus", "read data FD -> D0-D15")
add("U6", "74LVC16374A", "74LVC16374A", TSSOP48, reg16374(FD, D_HI, "CK_H", "OE_RD_N"), "bus", "read data FD -> D16-D31")
add("U7", "74LVC244A", "74LVC244A", "Package_SO:TSSOP-20_4.4x6.5mm_P0.65mm", U7, "bus", "strobes, DSACK, INTY")
add("U8", "74LVC2G32", "74LVC2G32", "Package_SO:SSOP-8_2.95x2.8mm_P0.65mm", U8, "bus",
    "OE = AS | enable : releases DSACK/data within ns of P4AS- rising")
for i in range(12):
    add(f"C{i+1}", "C", "100nF", C0603, {1: "+3V3", 2: "GND"}, "bus")
add("C13", "C", "100nF", C0603, {1: "+3V3", 2: "GND"}, "bus")
add("C14", "C", "100nF", C0603, {1: "+3V3", 2: "GND"}, "bus")
add("RN1", "R_Network09", "10k", "Resistor_THT:R_Array_SIP10",
    {1: "+3V3", **{i + 2: n for i, n in enumerate(RN1_NETS)}}, "bus",
    "safe idle levels while the FPGA is unconfigured")

add("M1", "TangNano20K", "Sipeed Tang Nano 20K", "cg4_hdmi:TangNano20K_Socket",
    {pad: net for pad, _, net in nano_pads()}, "fpga")
add("C15", "C", "10uF", C0805, {1: "+3V3", 2: "GND"}, "fpga")
RARRAY = "Resistor_SMD:R_Array_Convex_4x0603"
for ref, lines in R_MOD.items():
    if len(lines) == 1:
        add(ref, "R", "22R", "Resistor_SMD:R_0603_1608Metric",
            {1: mod_net(lines[0]), 2: lines[0]}, "fpga", "series termination at the source (0R if not needed)")
    else:
        pins = {}
        for i, n in enumerate(lines):
            pins[i + 1] = mod_net(n) if n else None
            pins[8 - i] = n
        add(ref, "R_Pack04", "4x22R", RARRAY, pins, "fpga", "series termination at the module (0R if not needed)")
for ref, lines in R_U7.items():
    pins = {}
    for i, n in enumerate(lines):
        pins[i + 1] = u7_net(n) if n else None
        pins[8 - i] = n
    add(ref, "R_Pack04", "4x22R", RARRAY, pins, "bus", "series termination at U7 (0R if not needed)")
add("JP1", "Jumper_2x2", "MODE", "Connector_PinHeader_2.54mm:PinHeader_2x02_P2.54mm_Vertical",
    {1: "MODE0", 2: "GND", 3: "MODE1", 4: "GND"}, "fpga", "video mode select")

SHEETS = [("p4", "P4 connector & power", "p4.kicad_sch"),
          ("bus", "P4 bus buffers", "bus.kicad_sch"),
          ("fpga", "Tang Nano 20K", "fpga.kicad_sch")]

POWER_NETS = {"GND", "+5V", "+5V_MOD", "+3V3"}


def netmap():
    nets = {}
    for ref, c in COMPONENTS.items():
        for pin, net in c["pins"].items():
            if net:
                nets.setdefault(net, []).append((ref, pin))
    return nets


if __name__ == "__main__":
    nm = netmap()
    for n in sorted(nm):
        print(f"{n:14s} {len(nm[n]):3d}  {' '.join(r+'.'+p for r,p in nm[n][:8])}")
    singles = [n for n, v in nm.items() if len(v) < 2]
    print("single-pin nets:", singles)
