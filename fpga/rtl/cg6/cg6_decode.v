`timescale 1ns/1ps
// cg6_decode.v - the GX's P4 address map (sundev/cg6reg.h, P4 offsets; A24 is not decoded).
//
//   0x200000  8 KB   Bt458 (CMAP)        0x300000  8 KB   FHC (+0) and THC (+0x1000)
//   0x240000  8 KB   DHC                 0x380000  64 KB  ROM
//   0x280000  8 KB   ALT                 0x700000  8 KB   FBC (+0) and TEC (+0x1000)
//   0x800000  1 MB   colour frame buffer (DFB)
//
// Every region is a 32-bit port (DSACK0- and DSACK1-). Nothing answers at 0x400000/0x600000:
// the kernel maps a blank page there for CG4 emulation, it never reaches the card.
// The region sizes are cg6reg.h's mmap sizes; how finely the real board decodes is not known.
`default_nettype none
module cg6_decode (
    input  wire [23:0] pa,
    input  wire [1:0]  a,          // A1, A0 (= pa[1:0])
    input  wire        siz1,
    input  wire        siz0,
    input  wire        cs3_n,

    output wire        sel,
    output wire        r_dac,
    output wire        r_fhc,      // FHC/THC page
    output wire        r_fbc,      // FBC/TEC page
    output wire        r_rom,
    output wire        r_misc,     // DHC, ALT: answer, read 0
    output wire        r_dfb,
    output wire        dsack0,
    output wire        dsack1,
    output wire [3:0]  lane
);
    wire cs = ~cs3_n;
    assign r_dac  = cs & (pa[23:13] == 11'h100);
    assign r_misc = cs & (pa[23:13] == 11'h120 || pa[23:13] == 11'h140);
    assign r_fhc  = cs & (pa[23:13] == 11'h180);
    assign r_rom  = cs & (pa[23:16] == 8'h38);
    assign r_fbc  = cs & (pa[23:13] == 11'h380);
    assign r_dfb  = cs & (pa[23:20] == 4'h8);
    assign sel    = r_dac | r_misc | r_fhc | r_rom | r_fbc | r_dfb;
    assign dsack0 = sel;
    assign dsack1 = sel;
    p4_lanes l32 (.a(a), .siz1(siz1), .siz0(siz0), .lane(lane));
endmodule
`default_nettype wire
