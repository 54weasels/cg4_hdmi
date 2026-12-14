`timescale 1ns/1ps
// cg6_tec.v - the TEC (+0x701000): registers only, so far.
//
// cg6tec.h: 0x000 MV, 0x004 CLIPCHECK, 0x008 VDC, 0x010-0x01C COMMAND1-4, 0x100-0x1FC DATA00-63,
// 0x800-0xD1C the integer, fixed and float vertex registers.
// The data registers have two banks: the kernel's context switch saves and restores DATA00-63
// once with VDC = 0x8000 (type 4, INTRNL0) and once with 0xA000 (type 5, INTRNL1). Type 5
// reaches bank 1, every other type bank 0. Values are stored raw.
//
// Measured on an SBus GX (cg6vec regs): MV keeps 0xF73F, VDC 0xF13F (sundiag's MV 0xAAAA ->
// 0xA22A). CLIPCHECK keeps 24:0 and computes 31:28 (not modelled yet). The data registers are
// 36 bits, not two banks: see docs/cg6.md (not modelled yet).
//
// To come: the transform engine itself (VDC type conversions, MV vertex transforms with
// autoload into the FBC, COMMAND matrix products, divide, VDC multiply, clip planes and
// exceptions). Everything else here reads back from cg6_core's shadow copy.
`default_nettype none
module cg6_tec (
    input  wire        clk,
    input  wire        rst,
    input  wire        rq,
    input  wire        we,
    input  wire [11:2] off,
    input  wire [31:0] wd,
    output reg         ack,
    output reg         hit,
    output wire [31:0] rd,
    output wire        exc                   // TEC exception, FBC STATUS bit 30
);
    reg  [15:0] vdc;
    reg  [15:0] mv;
    wire        bank = (vdc[15:13] == 3'd5);
    wire        is_data = (off[11:8] == 4'h1);                            // 0x100-0x1FC
    reg  [31:0] dreg [0:127];
    reg  [31:0] dq;
    reg  [1:0]  st;
    reg  [1:0]  rsel;                    // 0 data, 1 MV, 2 VDC
    assign rd  = rsel == 2'd1 ? {16'h0, mv} : rsel == 2'd2 ? {16'h0, vdc} : dq;
    assign exc = 1'b0;
    always @(posedge clk) begin
        ack <= 1'b0;
        if (rst) begin st <= 2'd0; vdc <= 16'h0; mv <= 16'h0; end
        else case (st)
            2'd0: if (rq) begin
                hit  <= is_data || off == 10'h000 || off == 10'h002;
                rsel <= off == 10'h000 ? 2'd1 : off == 10'h002 ? 2'd2 : 2'd0;
                if (we && off == 10'h000) mv  <= wd[15:0] & 16'hF73F;
                if (we && off == 10'h002) vdc <= wd[15:0] & 16'hF13F;
                if (we && is_data) dreg[{bank, off[7:2]}] <= wd;
                st <= 2'd1;
            end
            2'd1: begin dq <= dreg[{bank, off[7:2]}]; st <= 2'd2; end
            default: begin ack <= 1'b1; st <= 2'd0; end
        endcase
    end
endmodule
`default_nettype wire
