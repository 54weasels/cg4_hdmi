`timescale 1ns/1ps
// top.v - the CG4-HDMI board on a Tang Nano 20K (GW2AR-LV18QN88C8/I7), for every card.
// Pin map: ../../../docs/architecture.md section 2.2, ../../cg4_hdmi.cst.
//
// The card is chosen at build time (Makefile CARD=cg4|cg6): CARD_CG6 defined builds the CG6
// (rtl/cg6/cg6_core.v), otherwise the CG4 (rtl/cg4/cg4_core.v). Both cores have the same ports.
//
// Clocks: 27 MHz in, then
//   rPLL A: 81 MHz      system, P4 sequencer, SDRAM
//   rPLL B: TMDS serialiser clock (5 x pixel clock, OSER10 is DDR); CLKDIV /5 = pixel clock.
//           The dividers are dynamic and follow the MODE jumpers:
//             mode 3 (open) 364.5 MHz  = 27 * 27 / 2  -> 72.9 MHz  1152x900@60
//             mode 2        378 MHz    = 27 * 28 / 2  -> 75.6 MHz  1280x1024@50 CVT-RB
//             (bench, TMDS rate per lane: 0.74-0.76 Gb/s clean, 0.86 no signal, 0.92 shimmering,
//              1.08 no picture)
//             mode 1, 0     371.25 MHz = 27 * 55 / 4  -> 74.25 MHz 1080p30
//           ODIV = 2 throughout. The static values (mode 3) also set the loop filter; the other
//           two stay within its range (see docs). 1080p60 would need 742.5 MHz, above
//           the 625 MHz rPLL limit.
`default_nettype none
module top (
    input  wire        clk27,

    // CG4-HDMI carrier
    inout  wire [15:0] fd,
    output wire        n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh,
    output wire        n_en_rd, n_en_dsk,
    output wire        ck_l, ck_h,
    input  wire        as_in, ds_in, clk_in,
    output wire        dsack0_o, dsack1_o,
    output wire        inty_o,
    input  wire        mode0, mode1,

    // module peripherals that share our pins or must be parked
    output wire        pa_en,            // audio amplifier enable: keep off
    output wire        ws2812,           // on-board RGB LED: status (see below)

    // HDMI
    // scalar ports: nextpnr-himbaechel does not pair vector LVDS ports
    output wire        tmds_clk_p, tmds_clk_n,
    output wire        tmds_d0_p, tmds_d0_n, tmds_d1_p, tmds_d1_n, tmds_d2_p, tmds_d2_n,

    // in-package SDRAM
    output wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_ras_n,
    output wire        O_sdram_cas_n, O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    assign pa_en  = 1'b0;

    // ------------------------------------------------------------ clocks
    wire clk, clk_sd, lock_sys, fclk, lock_tmds, pclk;
    // SDRAM clock pin phase: CLKOUTP lags clk by SD_PHASE x 22.5 deg; "1100" = 270 deg, i.e. the
    // pin clock leads clk by 90 deg (3.1 ns). See sdram.v for the read-capture timing.
    localparam SD_PHASE = "1100";

    // ------------------------------------------------------------ mode jumpers -> TMDS PLL
    // in the 27 MHz domain (it never stops). A changed setting must be stable for ~10 ms;
    // then the dividers are loaded and the PLL is reset. Hot-swapping a jumper works too.
    reg [1:0]  m_s1 = 2'b11, m_s2 = 2'b11, m_cand = 2'b11, mode27 = 2'b11;
    reg [18:0] m_cnt = 0;
    reg [7:0]  pll_rst_cnt = 8'hFF;
    always @(posedge clk27) begin
        m_s1 <= {mode1, mode0}; m_s2 <= m_s1;
        if (m_s2 != m_cand) begin m_cand <= m_s2; m_cnt <= 0; end
        else if (m_cnt != 19'h7FFFF) m_cnt <= m_cnt + 1'b1;
        else if (m_cand != mode27) begin mode27 <= m_cand; pll_rst_cnt <= 8'hFF; end
        if (pll_rst_cnt != 0) pll_rst_cnt <= pll_rst_cnt - 1'b1;
    end
    wire pll_rst = pll_rst_cnt != 0;
    reg [5:0] idiv_sel, fbdiv_sel;               // static encoding: divider - 1
    always @(*) case (mode27)
        2'd3:    begin idiv_sel = 6'd1; fbdiv_sel = 6'd26; end
        2'd2:    begin idiv_sel = 6'd1; fbdiv_sel = 6'd27; end   // 378 MHz -> 75.6
        default: begin idiv_sel = 6'd3; fbdiv_sel = 6'd54; end
    endcase
    // mode into the pixel domain: only changes while the PLL is reset (prst held)
    reg [1:0] mode_p1, mode_p2;
    always @(posedge pclk) begin mode_p1 <= mode27; mode_p2 <= mode_p1; end
    rPLL #(.FCLKIN("27"), .IDIV_SEL(0), .FBDIV_SEL(2), .ODIV_SEL(8),
           .PSDA_SEL(SD_PHASE), .DUTYDA_SEL("1000")) pll_sys (
        .CLKIN(clk27), .CLKOUT(clk), .LOCK(lock_sys),
        .CLKOUTP(clk_sd), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));
    // dynamic select inputs take the inverted static encoding (Gowin UG286 convention)
    rPLL #(.FCLKIN("27"), .IDIV_SEL(1), .FBDIV_SEL(26), .ODIV_SEL(2),
           .DYN_IDIV_SEL("true"), .DYN_FBDIV_SEL("true")) pll_tmds (
        .CLKIN(clk27), .CLKOUT(fclk), .LOCK(lock_tmds),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(pll_rst), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(~fbdiv_sel), .IDSEL(~idiv_sel), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));
    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) div5 (
        .HCLKIN(fclk), .RESETN(lock_tmds), .CALIB(1'b0), .CLKOUT(pclk));

    // resets: held until the PLL locks, released synchronously
    reg [3:0] rst_sr = 4'hF, prst_sr = 4'hF;
    always @(posedge clk  or negedge lock_sys)  if (!lock_sys)  rst_sr  <= 4'hF; else rst_sr  <= {rst_sr[2:0], 1'b0};
    always @(posedge pclk or negedge lock_tmds) if (!lock_tmds) prst_sr <= 4'hF; else prst_sr <= {prst_sr[2:0], 1'b0};
    wire rst = rst_sr[3], prst = prst_sr[3];

    // ------------------------------------------------------------ core
    wire [15:0] fd_o;
    wire        fd_oe;
    assign fd = fd_oe ? fd_o : 16'hzzzz;

    wire [7:0] r, g, b;
    wire       de, hs, vs, bus_busy, sdram_ready, underrun;
`ifdef CARD_CG6
    cg6_core core (
`else
    cg4_core core (
`endif
        .clk(clk), .clk_sd(clk_sd), .rst(rst), .pclk(pclk), .prst(prst), .mode(mode_p2),
        .as_in(as_in), .ds_in(ds_in), .fd_i(fd), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o), .inty_n(inty_o),
        .r(r), .g(g), .b(b), .de(de), .hs(hs), .vs(vs),
        .bus_busy(bus_busy), .sdram_ready(sdram_ready), .underrun(underrun),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n),
        .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm),
        .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));

    // ------------------------------------------------------------ status LED (WS2812)
    //   green  all clocks locked, SDRAM ready
    //   blue   system PLL not locked or SDRAM initialising
    //   red    TMDS PLL not locked (outside a deliberate mode-change reset)
    //   yellow TMDS PLL lost lock by itself within the last ~0.6 s (unstable)
    reg [2:0]  lk_s, rdy_s, sys_s;
    reg [23:0] unstable = 0;
    always @(posedge clk27) begin
        lk_s  <= {lk_s[1:0], lock_tmds};
        rdy_s <= {rdy_s[1:0], sdram_ready};
        sys_s <= {sys_s[1:0], lock_sys};
        if (lk_s[2] && !lk_s[1] && !pll_rst) unstable <= 24'hFFFFFF;
        else if (unstable != 0) unstable <= unstable - 1'b1;
    end
    reg [23:0] led_grb;                          // G, R, B; dim
    always @(*) begin
        if (!lk_s[2] && !pll_rst)        led_grb = 24'h00_18_00;
        else if (unstable != 0)          led_grb = 24'h10_18_00;
        else if (!sys_s[2] || !rdy_s[2]) led_grb = 24'h00_00_18;
        else                             led_grb = 24'h18_00_00;
    end
    ws2812 led (.clk27(clk27), .grb(led_grb), .dout(ws2812));

    hdmi_tx tx (
        .pclk(pclk), .fclk(fclk), .rst(prst), .r(r), .g(g), .b(b), .de(de), .hs(hs), .vs(vs),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p({tmds_d2_p, tmds_d1_p, tmds_d0_p}),
        .tmds_d_n({tmds_d2_n, tmds_d1_n, tmds_d0_n}));
endmodule
`default_nettype wire
