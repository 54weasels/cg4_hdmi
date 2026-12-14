`timescale 1ns/1ps
// cg4_bus.v - the CG4's side of the P4 bus: the shared sequencer (../common/p4_bus.v) with the
// CG4's decode (cg4_decode.v), and its regions mapped onto the frame-buffer and RAMDAC ports.
//
// Frame-buffer port: byte address, big-endian 32-bit words:
//   0x000000-0x0FFFFF colour (32-bit port)
//   0x100000-0x11FFFF overlay plane "D8" (16-bit port on D31..16)
//   0x120000-0x13FFFF enable plane  "D9"
// A plane access carries 16 bits on D31..16; A1 selects the half of the stored 32-bit word.
//
// RAMDAC port: the Bt458's C1:C0 and its data on D31..24 (an 8-bit port).
`default_nettype none
module cg4_bus #(
    parameter SETTLE = 3,                    // clocks from buffer enable to sampling FD
    parameter GAP    = 1,                    // dead clocks between two FD drivers
    parameter EXACT_PLANE_LANES = 0          // see cg4_decode.v
) (
    input  wire        clk,
    input  wire        rst,

    // board pins
    input  wire        as_in,
    input  wire        ds_in,
    input  wire [15:0] fd_i,
    output wire [15:0] fd_o,
    output wire        fd_oe,
    output wire        n_oe_al,
    output wire        n_oe_ah,
    output wire        n_oe_dl,
    output wire        n_oe_dh,
    output wire        ck_l,
    output wire        ck_h,
    output wire        n_en_rd,
    output wire        n_en_dsk,
    output wire        dsack0_o,
    output wire        dsack1_o,

    // host status, sampled while idle
    output wire        en_video,
    output wire        init_n,
    output wire        disacc_n,

    // frame buffer port (fields held until mem_ack)
    output wire        mem_req,
    output wire        mem_we,
    output wire [20:0] mem_addr,             // byte address (bits 1:0 are always 0)
    output wire [31:0] mem_wdata,
    output wire [3:0]  mem_be,               // be[3] = bits 31..24
    input  wire        mem_ack,
    input  wire [31:0] mem_rdata,

    // RAMDAC port
    output wire        dac_req,
    output wire        dac_we,
    output wire [1:0]  dac_c,
    output wire [7:0]  dac_wdata,
    input  wire        dac_ack,
    input  wire [7:0]  dac_rdata,

    // debug / LED
    output wire        busy
);
    // ------------------------------------------------------------ sequencer and decode
    wire [24:0] cyc_addr;
    wire        cyc_siz0, cyc_siz1, cyc_write, cyc_cs3_n;
    wire        sel, dk0, dk1;
    wire [3:0]  lane;
    cg4_decode #(.EXACT_PLANE_LANES(EXACT_PLANE_LANES)) dec (
        .pa(cyc_addr[23:17]), .a(cyc_addr[1:0]), .siz1(cyc_siz1), .siz0(cyc_siz0), .cs3_n(cyc_cs3_n),
        .sel(sel), .r_col(), .r_dac(), .r_ovl(), .r_ena(),
        .dsack0(dk0), .dsack1(dk1), .lane(lane));

    wire        t_req, t_we, t_ack;
    wire [24:0] t_addr;
    wire [31:0] t_wdata, t_rdata;
    wire [3:0]  t_lane;
    p4_bus #(.SETTLE(SETTLE), .GAP(GAP)) seq (
        .clk(clk), .rst(rst), .as_in(as_in), .ds_in(ds_in),
        .fd_i(fd_i), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o),
        .en_video(en_video), .init_n(init_n), .disacc_n(disacc_n),
        .cyc_addr(cyc_addr), .cyc_siz0(cyc_siz0), .cyc_siz1(cyc_siz1), .cyc_write(cyc_write),
        .cyc_cs3_n(cyc_cs3_n),
        .dec_sel(sel), .dec_dsack0(dk0), .dec_dsack1(dk1), .dec_lane(lane),
        .t_req(t_req), .t_we(t_we), .t_addr(t_addr), .t_wdata(t_wdata), .t_lane(t_lane),
        .t_ack(t_ack), .t_rdata(t_rdata), .busy(busy));

    // ------------------------------------------------------------ the request, by region
    // The request's address is held, and the cycle has already passed U1005 (with CS3), so its
    // region is decoded again from the address alone.
    wire q_col, q_dac, q_ovl;
    cg4_decode #(.EXACT_PLANE_LANES(EXACT_PLANE_LANES)) qdec (
        .pa(t_addr[23:17]), .a(t_addr[1:0]), .siz1(1'b0), .siz0(1'b0), .cs3_n(1'b0),
        .sel(), .r_col(q_col), .r_dac(q_dac), .r_ovl(q_ovl), .r_ena(),
        .dsack0(), .dsack1(), .lane());

    // frame buffer: byte address of the 32-bit word holding this access
    assign mem_req   = t_req & ~q_dac;
    assign mem_we    = t_we;
    assign mem_addr  = q_col ? {1'b0, t_addr[19:2], 2'b00} :
                       q_ovl ? {4'b1000, t_addr[16:2], 2'b00} :
                               {4'b1001, t_addr[16:2], 2'b00};
    assign mem_wdata = q_col ? t_wdata : (t_addr[1] ? {16'h0, t_wdata[31:16]} : {t_wdata[31:16], 16'h0});
    assign mem_be    = q_col ? t_lane  : (t_addr[1] ? {2'b00, t_lane[3:2]}   : {t_lane[3:2], 2'b00});

    // RAMDAC. Register select accepts two layouts:
    //   traced card (v1 netlist): C1 = A10, C0 = A11 -> regs at +0/+800/+400/+C00
    //   Sun software (NetBSD sun3 btreg.h, struct bt_regs of u_ints):
    //                             C1 = A3,  C0 = A2  -> addr/cmap/ctrl/omap at +0/+4/+8/+C
    // Only an address that sets bits from both layouts (e.g. +0x404) differs from the original.
    assign dac_req   = t_req & q_dac;
    assign dac_we    = t_we;
    assign dac_c     = {t_addr[10] | t_addr[3], t_addr[11] | t_addr[2]};
    assign dac_wdata = t_wdata[31:24];

    // the answer, as the CPU sees it on D31..0
    assign t_ack   = q_dac ? dac_ack : mem_ack;
    assign t_rdata = q_dac ? {4{dac_rdata}} :
                     q_col ? mem_rdata :
                     (t_addr[1] ? {2{mem_rdata[15:0]}} : {2{mem_rdata[31:16]}});
endmodule
`default_nettype wire
