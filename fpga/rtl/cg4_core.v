`timescale 1ns/1ps
// cg4_core.v - everything except clocking and I/O primitives (simulated as one unit).
`default_nettype none
module cg4_core #(
    parameter SDRAM_MHZ = 81,
    parameter SIM = 0,                                           // short frames in simulation
    parameter INTY_CLKS = 920
) (
    input  wire        clk,              // system / SDRAM clock
    input  wire        rst,
    input  wire        pclk,             // pixel clock
    input  wire        prst,
    input  wire [1:0]  mode,             // output mode (see video.v), stable while prst is low

    // P4 interface board signals
    input  wire        as_in,
    input  wire        ds_in,
    input  wire [15:0] fd_i,
    output wire [15:0] fd_o,
    output wire        fd_oe,
    output wire        n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh,
    output wire        ck_l, ck_h, n_en_rd, n_en_dsk,
    output wire        dsack0_o, dsack1_o,
    output wire        inty_n,

    // video out (pclk)
    output wire [7:0]  r, g, b,
    output wire        de, hs, vs,

    // status
    output wire        bus_busy,
    output wire        sdram_ready,
    output wire        underrun,

    // SDRAM
    output wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_ras_n,
    output wire        O_sdram_cas_n, O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    wire        en_video, init_n, disacc_n;
    wire        mem_req, mem_we, mem_ack;
    wire [20:0] mem_addr;
    wire [31:0] mem_wdata, mem_rdata;
    wire [3:0]  mem_be;
    wire        dac_req, dac_we, dac_ack;
    wire [1:0]  dac_c;
    wire [7:0]  dac_wdata, dac_rdata;

    p4_bus bus (
        .clk(clk), .rst(rst), .as_in(as_in), .ds_in(ds_in),
        .fd_i(fd_i), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o),
        .en_video(en_video), .init_n(init_n), .disacc_n(disacc_n),
        .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
        .mem_be(mem_be), .mem_ack(mem_ack), .mem_rdata(mem_rdata),
        .dac_req(dac_req), .dac_we(dac_we), .dac_c(dac_c), .dac_wdata(dac_wdata),
        .dac_ack(dac_ack), .dac_rdata(dac_rdata), .busy(bus_busy));

    // ------------------------------------------------------------ power-up test pattern
    // Fills the frame buffer once after SDRAM init: colour = (x ^ y) & 0xFF on the 1152x900
    // area, everything else 0 (with the Bt458's grey power-up palette that is an XOR pattern).
    // The original VRAM powered up random and the PROM clears it. The fill stops at the first
    // host access, which is queued behind the word in flight.
    wire       b_req, b_start, b_valid;
    reg        fill_on, fill_busy, host_pend, owner_host;
    reg [18:0] fptr;
    reg [8:0]  fx;                       // word in line (0..287)
    reg [10:0] fy;
    wire [7:0] fb0 = {fx[5:0], 2'b00} ^ fy[7:0];
    wire [31:0] fdata = (fptr < 19'h40000 && fy < 900) ?
                        {fb0, fb0 ^ 8'd1, fb0 ^ 8'd2, fb0 ^ 8'd3} : 32'h0;
    reg        a_req;
    wire       a_ack;
    wire       a_we    = owner_host ? mem_we : 1'b1;
    wire [18:0] a_addr = owner_host ? mem_addr[20:2] : fptr;
    wire [31:0] a_wdata = owner_host ? mem_wdata : fdata;
    wire [3:0]  a_be   = owner_host ? mem_be : 4'hF;
    assign mem_ack = a_ack & owner_host;
    always @(posedge clk) begin
        a_req <= 1'b0;
        if (rst) begin
            fill_on <= 1'b1; fill_busy <= 1'b0; host_pend <= 1'b0; owner_host <= 1'b0;
            fptr <= 0; fx <= 0; fy <= 0;
        end else begin
            if (mem_req) begin host_pend <= 1'b1; fill_on <= 1'b0; end
            if (a_ack && !owner_host) fill_busy <= 1'b0;
            if ((host_pend || mem_req) && !fill_busy && !a_req) begin
                // forward the host request (its fields are held by p4_bus until mem_ack)
                owner_host <= 1'b1; a_req <= 1'b1; host_pend <= 1'b0;
            end else if (fill_on && sdram_ready && !fill_busy && !a_req && !mem_req && !b_req) begin  // video first
                owner_host <= 1'b0; a_req <= 1'b1; fill_busy <= 1'b1;
            end
            if (a_ack && !owner_host) begin
                fptr <= fptr + 1'b1;
                if (fx == 287) begin fx <= 0; fy <= fy + 1'b1; end else fx <= fx + 1'b1;
                if (fptr == 19'h4FFFF) fill_on <= 1'b0;
            end
        end
    end

    wire [18:0] b_addr;
    wire [5:0]  b_len;
    wire [31:0] b_rdata;

    sdram #(.CLK_MHZ(SDRAM_MHZ)) mem (
        .clk(clk), .rst(rst), .ready(sdram_ready),
        .a_req(a_req), .a_we(a_we), .a_addr(a_addr), .a_wdata(a_wdata),
        .a_be(a_be), .a_ack(a_ack), .a_rdata(mem_rdata),
        .b_req(b_req), .b_addr(b_addr), .b_len(b_len), .b_start(b_start),
        .b_valid(b_valid), .b_rdata(b_rdata),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n),
        .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm),
        .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));

    wire [7:0] vp;
    wire [1:0] vol;
    wire       vde, ftick, win;
    video #(.SIM(SIM), .INTY_CLKS(INTY_CLKS)) vid (
        .pclk(pclk), .prst(prst), .mode(mode), .p(vp), .ol(vol), .de(vde), .hs_o(hs), .vs_o(vs), .de_o(win),
        .frame_tick(ftick), .inty_n(inty_n), .en_video(en_video),
        .clk(clk), .rst(rst | ~sdram_ready), .b_req(b_req), .b_addr(b_addr), .b_len(b_len),
        .b_start(b_start), .b_valid(b_valid), .b_rdata(b_rdata), .underrun(underrun));

    bt458 dac (
        .clk(clk), .rst(rst), .req(dac_req), .we(dac_we), .c(dac_c), .wdata(dac_wdata),
        .ack(dac_ack), .rdata(dac_rdata),
        .pclk(pclk), .frame_tick(ftick), .p(vp), .ol(vol), .de(vde),
        .r(r), .g(g), .b(b), .de_o());
    assign de = win;            // EN.VIDEO blanks to black inside the window, like BLANK*
endmodule
`default_nettype wire
