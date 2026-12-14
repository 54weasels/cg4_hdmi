`timescale 1ns/1ps
// p4_lanes.v - byte lanes of a 32-bit P4 port (68020/68030 dynamic bus sizing).
//
// The equations are the CG4's U1008/U1009, decompiled from their fuse maps (docs/architecture.md
// section 1.1). They are the textbook 68020 table for a 32-bit port, so every card uses them
// for its 32-bit regions. For each lane: does the CPU drive it on a write and take it on a read.
// Lane numbering: lane[3] = D31..24, lane[2] = D23..16, lane[1] = D15..8, lane[0] = D7..0.
`default_nettype none
module p4_lanes (
    input  wire [1:0] a,              // A1, A0
    input  wire       siz1,
    input  wire       siz0,
    output wire [3:0] lane
);
    wire a0 = a[0], a1 = a[1];
    assign lane[3] = ~a0 & ~a1;
    assign lane[2] = (a0 & ~a1) | (~siz0 & ~a1) | (siz1 & ~a1);
    assign lane[1] = (~a0 & a1) | (siz1 & a0 & ~a1) | (~siz0 & ~siz1 & ~a1) | (siz0 & siz1 & ~a1);
    assign lane[0] = (a0 & a1) | (siz1 & a1) | (~siz0 & ~siz1) | (siz0 & siz1 & a0);
endmodule
`default_nettype wire
