`timescale 1ns/1ps
// p4_decode.v - combinational replacement of the CG4 decode PALs.
//
// Equations are the decompiled fuse maps of the original card (see
// docs/architecture.md section 1.1):
//   U1005 (PAL16L8)  region select + DSACK port-size encoding
//   U1008/U1009      byte lanes of the 32-bit colour port (68030 dynamic sizing)
//   U1010            byte lanes of the two 16-bit plane ports
// Lane numbering: lane[3] = D31..24, lane[2] = D23..16, lane[1] = D15..8, lane[0] = D7..0.
`default_nettype none
module p4_decode #(
    // 1 = U1010 as decompiled: a misaligned word/long/3-byte write to a plane at A1:A0 = 01 also
    //     writes the even byte below it (with the 68030's duplicated D31..24 data).
    // 0 = textbook 68030 16-bit port byte enables (upper = !A0).
    // Bench, 3/60 (fpga/hosttest/cg4test.c): with 1, every odd-address word/long plane write at
    // A1 = 0 clobbered the byte below, and SunOS text in the overlay plane showed smeared glyph
    // pieces. SunOS expects plain memory, so 0 is the default.
    parameter EXACT_PLANE_LANES = 0
) (
    input  wire [23:17] pa,       // physical address bits used by U1005 (A24 is not decoded)
    input  wire [1:0]   a,        // A1, A0
    input  wire         siz1,
    input  wire         siz0,
    input  wire         cs3_n,

    output wire         sel,      // V.SEL- : the access is ours (U1005 also needs CS3)
    output wire         r_col,    // 0x800000 colour, 32-bit port
    output wire         r_dac,    // 0x200000 Bt458, 8-bit port on D31..24
    output wire         r_ovl,    // 0x400000 plane "D8" (overlay), 16-bit port
    output wire         r_ena,    // 0x600000 plane "D9" (enable),  16-bit port
    output wire         dsack0,   // assert DSACK0- (active high here)
    output wire         dsack1,   // assert DSACK1-
    output wire [3:0]   lane      // byte lanes the CPU drives (write) / samples (read)
);
    wire a17 = pa[17], a18 = pa[18], a19 = pa[19], a20 = pa[20];
    wire a21 = pa[21], a22 = pa[22], a23 = pa[23];
    wire a0 = a[0], a1 = a[1];
    wire cs = ~cs3_n;

    // U1005 product terms (V.SEL-, V.UNK1/2/3, CS.DAC-)
    wire t_col = ~a20 & ~a21 & ~a22 &  a23;
    wire t_ovl = ~a17 & ~a18 & ~a19 & ~a20 & ~a21 &  a22 & ~a23;
    wire t_dac = ~a17 & ~a18 & ~a19 & ~a20 &  a21 & ~a22 & ~a23;
    wire t_ena = ~a17 & ~a18 & ~a19 & ~a20 &  a21 &  a22 & ~a23;

    assign r_col = cs & t_col;
    assign r_ovl = cs & t_ovl;
    assign r_dac = cs & t_dac;
    assign r_ena = cs & t_ena;
    assign sel   = cs & (t_col | t_ovl | t_dac | t_ena);

    // DSACK0- = colour | DAC   (32-bit / 8-bit)
    // DSACK1- = colour | planes (32-bit / 16-bit)
    assign dsack0 = r_col | r_dac;
    assign dsack1 = r_col | r_ovl | r_ena;

    // U1008/U1009: 32-bit port lanes
    wire c3 = ~a0 & ~a1;
    wire c2 = (a0 & ~a1) | (~siz0 & ~a1) | (siz1 & ~a1);
    wire c1 = (~a0 & a1) | (siz1 & a0 & ~a1) | (~siz0 & ~siz1 & ~a1) | (siz0 & siz1 & ~a1);
    wire c0 = (a0 & a1) | (siz1 & a1) | (~siz0 & ~siz1) | (siz0 & siz1 & a0);
    // U1010: 16-bit port lanes (D31..24 / D23..16)
    wire p3 = ~a0 | (EXACT_PLANE_LANES ? ((~siz0 & ~a1) | (siz1 & ~a1)) : 1'b0);
    wire p2 =  a0 | ~siz0 | siz1;

    assign lane = r_col ? {c3, c2, c1, c0} :
                  (r_ovl | r_ena) ? {p3, p2, 2'b00} :
                  r_dac ? 4'b1000 : 4'b0000;
endmodule
`default_nettype wire
