`timescale 1ns/1ps
// cg4_core.v - everything except clocking and I/O primitives (simulated as one unit).
`default_nettype none
module cg4_core #(
    parameter SDRAM_MHZ = 81,
    parameter SIM = 0,                                           // short frames in simulation
    parameter INTY_CLKS = 920,
    parameter [7:0] DBG_CTL_INIT = 8'h00                         // CTL debug register after reset
) (
    input  wire        clk,              // system / SDRAM clock
    input  wire        clk_sd,           // same frequency, phase-shifted: drives the SDRAM clock pin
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

    cg4_bus bus (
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
    reg        dbg_go;                   // a host access to the debug registers, served below
    wire       dbg_hit = mem_addr[20:6] == 15'h47FF;          // SDRAM words 0x47FF0..0x47FFF
    reg  [7:0]   dbg_ctl;                // debug registers (see the end of this module)
    reg  [31:0]  dbg_fsel, dbg_dsel;
    reg          dbg_farm, dbg_darm;
    wire [127:0] dbg_fcap, dbg_dcol;
    wire [31:0]  dbg_dovl, dbg_dena;
    wire         dbg_fdone, dbg_ddone;
    reg [18:0] fptr;
    reg [8:0]  fx;                       // word in line (0..287)
    reg [10:0] fy;
    wire [7:0] fb0 = {fx[5:0], 2'b00} ^ fy[7:0];
    wire [31:0] fdata = (fptr < 19'h40000 && fy < 900) ?
                        {fb0, fb0 ^ 8'd1, fb0 ^ 8'd2, fb0 ^ 8'd3} : 32'h0;
    reg        a_req;
    wire       a_ack;
    wire [31:0] sd_rdata;
    reg        dbg_ack;
    reg [31:0] dbg_q;
    wire       a_we    = owner_host ? mem_we : 1'b1;
    wire [18:0] a_addr = owner_host ? mem_addr[20:2] : fptr;
    wire [31:0] a_wdata = owner_host ? mem_wdata : fdata;
    wire [3:0]  a_be   = owner_host ? mem_be : 4'hF;
    assign mem_ack   = (a_ack & owner_host) | dbg_ack;
    assign mem_rdata = dbg_ack ? dbg_q : sd_rdata;
    always @(posedge clk) begin
        a_req <= 1'b0;
        dbg_go <= 1'b0;
        if (rst) begin
            fill_on <= 1'b1; fill_busy <= 1'b0; host_pend <= 1'b0; owner_host <= 1'b0;
            fptr <= 0; fx <= 0; fy <= 0;
        end else begin
            if (mem_req) begin host_pend <= 1'b1; fill_on <= 1'b0; end
            if (a_ack && !owner_host) fill_busy <= 1'b0;
            if ((host_pend || mem_req) && !fill_busy && !a_req && !dbg_go) begin
                // forward the host request (its fields are held by cg4_bus until mem_ack)
                host_pend <= 1'b0;
                if (dbg_hit) dbg_go <= 1'b1;
                else begin owner_host <= 1'b1; a_req <= 1'b1; end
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
        .clk(clk), .clk_sd(clk_sd), .rst(rst), .ready(sdram_ready),
        .a_req(a_req), .a_we(a_we), .a_addr(a_addr), .a_wdata(a_wdata),
        .a_be(a_be), .a_ack(a_ack), .a_rdata(sd_rdata),
        .b_req(b_req), .b_addr(b_addr), .b_len(b_len), .b_start(b_start),
        .b_valid(b_valid), .b_rdata(b_rdata),
        .dbg_alat(dbg_ctl[3:2]), .dbg_blat(dbg_ctl[1:0]),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n),
        .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm),
        .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));

    wire [7:0] vp;
    wire [1:0] vol;
    wire       vde, ftick, win;
    video #(.SIM(SIM), .INTY_CLKS(INTY_CLKS)) vid (
        .pclk(pclk), .prst(prst), .mode(mode), .p(vp), .ol(vol), .de(vde), .hs_o(hs), .vs_o(vs), .de_o(win),
        .frame_tick(ftick), .vblank(), .src_x(), .src_y(), .src_in(), .ol_in(2'b00),
        .inty_n(inty_n), .en_video(en_video),
        .clk(clk), .rst(rst | ~sdram_ready), .b_req(b_req), .b_addr(b_addr), .b_len(b_len),
        .b_start(b_start), .b_valid(b_valid), .b_rdata(b_rdata), .underrun(underrun),
        .dbg_farm(dbg_farm), .dbg_fline(dbg_fsel[25:16]), .dbg_fidx(dbg_fsel[8:0]),
        .dbg_fcap(dbg_fcap), .dbg_fdone(dbg_fdone),
        .dbg_darm(dbg_darm), .dbg_dline(dbg_dsel[25:16]), .dbg_dcidx(dbg_dsel[8:0]),
        .dbg_dpidx(dbg_dsel[15:10]),
        .dbg_dcol(dbg_dcol), .dbg_dovl(dbg_dovl), .dbg_dena(dbg_dena), .dbg_ddone(dbg_ddone));

    // ------------------------------------------------------------ bench debug registers
    // SDRAM words 0x47FF0..0x47FFF, the last 64 bytes of the overlay window (mmap offset
    // 0x1FFC0 on /dev/cgfour0), lie past the 1152x900 plane and are never displayed; host
    // accesses there reach these registers instead (the power-up fill still writes the SDRAM).
    // Plane ports are 16 bits wide, so the host reads and writes each register in halves.
    // A zero CTL is normal operation, so stray writes of zeros change nothing.
    //   0 ID     build stamp MMDDhhmm (hex digits)                       read only
    //   1 CTL    SDRAM read capture (sdram.v): [1:0] video (port B), [3:2] host (port A);
    //            each 0 = RD_LAT, 1 = a clock earlier, 2 = a clock later
    //   2 FSEL   fetch capture: [25:16] source line, [8:0] slot (0..287 colour, 288..323
    //            overlay, 324..359 enable); every write arms
    //   3 FSTAT  [31] done  [30] underrun (sticky)
    //   4..7     FCAP0..3: the port-B words for 4 slots from that one, as delivered
    //   8 DSEL   display snoop: [25:16] source line, [15:10] plane word, [8:0] colour word;
    //            every write arms
    //   9 DSTAT  [31] done
    //   10..13   DCOL0..3: colour words cidx..cidx+3 as the display read them
    //   14, 15   DOVL, DENA: overlay and enable plane word as the display read them
`ifdef SIM
    localparam [31:0] BUILD_ID = 32'h00051000;
`else
    `include "build_id.vh"
`endif
    wire [3:0]   dbg_r = mem_addr[5:2];
    reg  [31:0]  dbg_v;
    always @(*) case (dbg_r)
        4'd0:  dbg_v = BUILD_ID;
        4'd1:  dbg_v = {24'h0, dbg_ctl};
        4'd2:  dbg_v = dbg_fsel;
        4'd3:  dbg_v = {dbg_fdone, underrun, 30'h0};
        4'd4:  dbg_v = dbg_fcap[127:96];
        4'd5:  dbg_v = dbg_fcap[95:64];
        4'd6:  dbg_v = dbg_fcap[63:32];
        4'd7:  dbg_v = dbg_fcap[31:0];
        4'd8:  dbg_v = dbg_dsel;
        4'd9:  dbg_v = {dbg_ddone, 31'h0};
        4'd10: dbg_v = dbg_dcol[127:96];
        4'd11: dbg_v = dbg_dcol[95:64];
        4'd12: dbg_v = dbg_dcol[63:32];
        4'd13: dbg_v = dbg_dcol[31:0];
        4'd14: dbg_v = dbg_dovl;
        default: dbg_v = dbg_dena;
    endcase
    function [31:0] merge(input [31:0] old, input [31:0] d, input [3:0] be);
        merge = {be[3] ? d[31:24] : old[31:24], be[2] ? d[23:16] : old[23:16],
                 be[1] ? d[15:8]  : old[15:8],  be[0] ? d[7:0]   : old[7:0]};
    endfunction
    wire [31:0] dbg_w = merge(dbg_v, mem_wdata, mem_be);
    always @(posedge clk) begin
        dbg_ack <= 1'b0; dbg_farm <= 1'b0; dbg_darm <= 1'b0;
        if (rst) begin
            dbg_ctl <= DBG_CTL_INIT; dbg_fsel <= 0; dbg_dsel <= 0;
        end else if (dbg_go) begin
            dbg_ack <= 1'b1;
            dbg_q   <= dbg_v;
            if (mem_we) case (dbg_r)
                4'd1: dbg_ctl <= dbg_w[7:0];
                4'd2: begin dbg_fsel <= dbg_w & 32'h03FF01FF; dbg_farm <= 1'b1; end
                4'd8: begin dbg_dsel <= dbg_w & 32'h03FFFDFF; dbg_darm <= 1'b1; end
                default: ;
            endcase
        end
    end

    bt458 dac (
        .clk(clk), .rst(rst), .req(dac_req), .we(dac_we), .c(dac_c), .wdata(dac_wdata),
        .ack(dac_ack), .rdata(dac_rdata),
        .pclk(pclk), .frame_tick(ftick), .p(vp), .ol(vol), .de(vde),
        .r(r), .g(g), .b(b), .de_o());
    assign de = win;            // EN.VIDEO blanks to black inside the window, like BLANK*
endmodule
`default_nettype wire
