`timescale 1ns/1ps
// p4_bus.v - P4 slave sequencer for the multiplexed CG4-HDMI bus interface.
//
// Board (hw/, tools/design.py):
//   U1 A0..A15                -> FD  when nOE_AL = 0
//   U2 A16..A23, SIZ0, SIZ1, WRITE-, A24, CS3-, DISACC-, EN.VIDEO, INIT- -> FD  when nOE_AH = 0
//   U3 D0..D15 / U4 D16..D31  -> FD  when nOE_DL / nOE_DH = 0
//   U5 / U6  FD -> D0..15 / D16..31, clocked by CK_L / CK_H, driven while AS- & nEN_RD are both low
//   U7  DSACK0-/DSACK1- driven from DSACK0_O/DSACK1_O while AS- & nEN_DSK are both low
// U8 ORs the enables with AS-, so the card leaves the data bus and DSACK in hardware as soon
// as AS- rises. The FPGA only has to put its own enables back before the next cycle.
//
// Idle: U2 stays on, so EN.VIDEO, INIT- and DISACC- are sampled continuously, and A16-A24,
// SIZ, WRITE and CS3 are already captured when AS- falls.
//
// Bus cycle: AS- low -> capture high group -> U1 -> capture A0-15 -> decode
//   not ours                       : wait for AS- high (no DSACK)
//   write                          : wait DS-, U4 (+U3 when lanes 1/0 are used) -> request -> DSACK
//   read                           : request -> load U5/U6 through FD -> nEN_RD -> DSACK
//
// Lane/port handling follows p4_decode. Memory is addressed in bytes, big-endian 32-bit words:
//   0x000000-0x0FFFFF colour (32-bit port)
//   0x100000-0x11FFFF overlay plane "D8" (16-bit port on D31..16)
//   0x120000-0x13FFFF enable plane  "D9"
`default_nettype none
module p4_bus #(
    parameter SETTLE = 3,                    // clocks from buffer enable to sampling FD
    parameter GAP    = 1                     // dead clocks between two FD drivers
) (
    input  wire        clk,
    input  wire        rst,

    // board pins
    input  wire        as_in,                // P4 AS- (async)
    input  wire        ds_in,                // P4 DS- (async)
    input  wire [15:0] fd_i,
    output reg  [15:0] fd_o,
    output reg         fd_oe,
    output reg         n_oe_al,
    output reg         n_oe_ah,
    output reg         n_oe_dl,
    output reg         n_oe_dh,
    output reg         ck_l,
    output reg         ck_h,
    output reg         n_en_rd,
    output reg         n_en_dsk,
    output reg         dsack0_o,             // level driven onto DSACK0- (0 = asserted)
    output reg         dsack1_o,

    // host status, sampled while idle
    output reg         en_video,
    output reg         init_n,
    output reg         disacc_n,

    // frame buffer port
    output reg         mem_req,
    output reg         mem_we,
    output reg  [20:0] mem_addr,             // byte address (bits 1:0 are always 0)
    output reg  [31:0] mem_wdata,
    output reg  [3:0]  mem_be,               // be[3] = bits 31..24
    input  wire        mem_ack,
    input  wire [31:0] mem_rdata,

    // RAMDAC port
    output reg         dac_req,
    output reg         dac_we,
    output reg  [1:0]  dac_c,
    output reg  [7:0]  dac_wdata,
    input  wire        dac_ack,
    input  wire [7:0]  dac_rdata,

    // debug / LED
    output reg         busy
);
    // ------------------------------------------------------------ input synchronisers
    reg [2:0] as_sr = 3'b111, ds_sr = 3'b111;
    always @(posedge clk) begin
        as_sr <= {as_sr[1:0], as_in};
        ds_sr <= {ds_sr[1:0], ds_in};
    end
    wire as_act = ~as_sr[1] & ~as_sr[2];     // low for two samples
    wire as_neg =  as_sr[1] &  as_sr[2];
    wire ds_act = ~ds_sr[1] & ~ds_sr[2];

    // ------------------------------------------------------------ latched cycle
    reg [15:0] alo, ahi, dlo, dhi;
    wire [24:0] addr  = {ahi[11], ahi[7:0], alo};
    wire        siz0  = ahi[8];
    wire        siz1  = ahi[9];
    wire        write = ~ahi[10];
    wire        cs3_n = ahi[12];

    wire sel, r_col, r_dac, r_ovl, r_ena, dk0, dk1;
    wire [3:0] lane;
    p4_decode dec (
        .pa(addr[23:17]), .a(addr[1:0]), .siz1(siz1), .siz0(siz0), .cs3_n(cs3_n),
        .sel(sel), .r_col(r_col), .r_dac(r_dac), .r_ovl(r_ovl), .r_ena(r_ena),
        .dsack0(dk0), .dsack1(dk1), .lane(lane)
    );

    // frame-buffer byte address of the 32-bit word holding this access
    wire [20:0] fb_addr = r_col ? {1'b0, addr[19:2], 2'b00} :
                          r_ovl ? {4'b1000, addr[16:2], 2'b00} :
                                  {4'b1001, addr[16:2], 2'b00};
    wire [31:0] wd = {dhi, dlo};
    // plane ports carry 16 bits on D31..16; A1 selects the half of the stored 32-bit word
    wire [31:0] fb_wdata = r_col ? wd : (addr[1] ? {16'h0, dhi} : {dhi, 16'h0});
    wire [3:0]  fb_be    = r_col ? lane : (addr[1] ? {2'b00, lane[3:2]} : {lane[3:2], 2'b00});

    // ------------------------------------------------------------ sequencer
    localparam S_IDLE   = 4'd0,  S_ALO_GAP = 4'd1, S_ALO  = 4'd2,  S_DEC   = 4'd3,
               S_WDS    = 4'd4,  S_DH      = 4'd5, S_DL_G = 4'd6,  S_DL    = 4'd7,
               S_REQ    = 4'd8,  S_WAIT    = 4'd9, S_LDL  = 4'd10, S_LDH   = 4'd11,
               S_RDEN   = 4'd12, S_DSACK   = 4'd13, S_END = 4'd14, S_IGN   = 4'd15;
    reg [3:0]  st;
    reg [3:0]  t;                            // per-state timer
    reg [31:0] rd;                           // read data to present (D31..0)
    reg        ahi_ok;                       // U2 has been on long enough to sample

    always @(posedge clk) begin
        mem_req <= 1'b0;
        dac_req <= 1'b0;
        if (t != 4'hF) t <= t + 4'd1;           // saturating
        if (rst) begin
            st <= S_IDLE; t <= 0; ahi_ok <= 1'b0;
            n_oe_al <= 1; n_oe_ah <= 1; n_oe_dl <= 1; n_oe_dh <= 1;
            ck_l <= 0; ck_h <= 0; n_en_rd <= 1; n_en_dsk <= 1;
            dsack0_o <= 1; dsack1_o <= 1; fd_oe <= 0; fd_o <= 0;
            en_video <= 0; init_n <= 1; disacc_n <= 1; busy <= 0;
        end else case (st)
            S_IDLE: begin
                busy    <= 1'b0;
                n_oe_ah <= 1'b0;
                if (t >= SETTLE) begin
                    ahi_ok   <= 1'b1;
                    ahi      <= fd_i;
                    disacc_n <= fd_i[13];
                    en_video <= fd_i[14];
                    init_n   <= fd_i[15];
                end
                if (as_act && ahi_ok) begin
                    // fd_i (U2 contents) is captured on this same edge
                    ahi     <= fd_i;
                    n_oe_ah <= 1'b1;
                    ahi_ok  <= 1'b0;
                    busy    <= 1'b1;
                    st <= S_ALO_GAP; t <= 0;
                end
            end
            S_ALO_GAP: if (t >= GAP) begin n_oe_al <= 1'b0; st <= S_ALO; t <= 0; end
            S_ALO: if (t >= SETTLE) begin
                alo <= fd_i; n_oe_al <= 1'b1; st <= S_DEC; t <= 0;
            end
            S_DEC: begin
                // decode outputs are valid now (alo/ahi registered last cycle)
                dsack0_o <= ~dk0;
                dsack1_o <= ~dk1;
                dlo <= 16'h0; dhi <= 16'h0;
                if (!sel)        st <= S_IGN;
                else if (write)  st <= S_WDS;
                else             st <= S_REQ;
                t <= 0;
            end
            S_WDS: if (ds_act && t >= GAP) begin n_oe_dh <= 1'b0; st <= S_DH; t <= 0; end
                   else if (as_neg) st <= S_END;           // aborted cycle
            S_DH: if (t >= SETTLE) begin
                dhi <= fd_i; n_oe_dh <= 1'b1; t <= 0;
                st  <= (r_col && (lane[1] || lane[0])) ? S_DL_G : S_REQ;
            end
            S_DL_G: if (t >= GAP) begin n_oe_dl <= 1'b0; st <= S_DL; t <= 0; end
            S_DL: if (t >= SETTLE) begin dlo <= fd_i; n_oe_dl <= 1'b1; st <= S_REQ; t <= 0; end
            S_REQ: begin
                if (r_dac) begin
                    dac_req   <= 1'b1;
                    dac_we    <= write;
                    // Register select accepts two layouts:
                    //   traced card (v1 netlist): C1 = A10, C0 = A11 -> regs at +0/+800/+400/+C00
                    //   Sun software (NetBSD sun3 btreg.h, struct bt_regs of u_ints):
                    //                             C1 = A3,  C0 = A2  -> addr/cmap/ctrl/omap at +0/+4/+8/+C
                    // Only an address that sets bits from both layouts (e.g. +0x404) differs from
                    // the original.
                    dac_c     <= {addr[10] | addr[3], addr[11] | addr[2]};
                    dac_wdata <= dhi[15:8];
                end else begin
                    mem_req   <= 1'b1;
                    mem_we    <= write;
                    mem_addr  <= fb_addr;
                    mem_wdata <= fb_wdata;
                    mem_be    <= fb_be;
                end
                st <= S_WAIT; t <= 0;
            end
            S_WAIT: begin
                if (r_dac ? dac_ack : mem_ack) begin
                    if (r_dac)       rd <= {4{dac_rdata}};
                    else if (r_col)  rd <= mem_rdata;
                    else             rd <= addr[1] ? {2{mem_rdata[15:0]}} : {2{mem_rdata[31:16]}};
                    st <= write ? S_DSACK : S_LDL;
                    t <= 0;
                end
            end
            // load U5 (D15..0) then U6 (D31..16) through FD; every buffer is off here
            S_LDL: begin
                fd_oe <= 1'b1;
                fd_o  <= rd[15:0];
                ck_l  <= (t == 4'd1);
                if (t == 4'd2) begin ck_l <= 1'b0; st <= S_LDH; t <= 0; end
            end
            S_LDH: begin
                fd_o <= rd[31:16];
                ck_h <= (t == 4'd1);
                if (t == 4'd2) begin ck_h <= 1'b0; fd_oe <= 1'b0; st <= S_RDEN; t <= 0; end
            end
            S_RDEN: begin
                n_en_rd <= 1'b0;
                if (t >= 4'd1) begin st <= S_DSACK; t <= 0; end
            end
            S_DSACK: begin
                n_en_dsk <= 1'b0;
                if (as_neg) st <= S_END;
            end
            S_IGN: if (as_neg) st <= S_END;
            S_END: begin
                // U8 has already released the bus; reset the enables for the next cycle
                n_en_dsk <= 1'b1; n_en_rd <= 1'b1;
                dsack0_o <= 1'b1; dsack1_o <= 1'b1;
                st <= S_IDLE; t <= 0;
            end
            default: st <= S_IDLE;
        endcase
    end
endmodule
`default_nettype wire
