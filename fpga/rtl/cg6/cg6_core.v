`timescale 1ns/1ps
// cg6_core.v - the GX (cgsix) card: everything except clocking and I/O primitives.
// Same ports as ../cg4/cg4_core.v; ../common/top.v picks it when CARD_CG6 is defined.
//
//   p4_bus + cg6_decode   the P4 slave (all regions 32-bit ports)
//   cg6_thc               FHC, THC: ID, video on, retrace interrupt, cursor registers
//   cg6_fbc               FBC registers, vertex queue, command start
//   cg6_tec               TEC: registers and the transform engine; autoload writes the FBC
//   cg6_engine            drawing engine, an SDRAM client
//   bt458                 the DAC: data on D31:24, C1:C0 = A3:A2, one component per access
//   video (PLANES = 0) + cg6_cursor   colour plane scan-out with the THC cursor on OL1:OL0
//
// Register reads: every FHC/THC/FBC/TEC register reads back from a shadow copy of what was
// written (BSRAM), unless its block answers the read itself (hit). Byte and word writes merge
// into the shadow's word. ROM, DHC and ALT accesses are acknowledged; they read 0 (the ROM's
// first word not 0x64: no colour logo, the PROM draws its monochrome one).
// SDRAM port A is shared by the host's frame-buffer accesses (first) and the engine, whose
// accesses are bursts of up to 32 words (sdram.v A_BURST): a host cycle held behind the engine
// must end well inside the 3/60's bus timeout, about 3.2 us (docs/cg6.md). p4_bus ends a cycle
// the CPU has given up on without DSACK (ABORT_SAFE).
// While the TEC computes (after a COMMAND or an X write, both acknowledged at once), FBC and
// TEC accesses wait; its autoload writes go to the FBC and the shadow like a host write.
`default_nettype none
module cg6_core #(
    parameter SDRAM_MHZ = 81,
    parameter SIM = 0,
    parameter INTY_CLKS = 920,                                   // unused (the THC interrupts)
    parameter [7:0] DBG_CTL_INIT = 8'h00                         // unused
) (
    input  wire        clk,
    input  wire        clk_sd,
    input  wire        rst,
    input  wire        pclk,
    input  wire        prst,
    input  wire [1:0]  mode,

    input  wire        as_in,
    input  wire        ds_in,
    input  wire [15:0] fd_i,
    output wire [15:0] fd_o,
    output wire        fd_oe,
    output wire        n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh,
    output wire        ck_l, ck_h, n_en_rd, n_en_dsk,
    output wire        dsack0_o, dsack1_o,
    output wire        inty_n,

    output wire [7:0]  r, g, b,
    output wire        de, hs, vs,

    output wire        bus_busy,
    output wire        sdram_ready,
    output wire        underrun,

    output wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_ras_n,
    output wire        O_sdram_cas_n, O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    // ------------------------------------------------------------ P4 slave
    wire [24:0] cyc_addr;
    wire        cyc_siz0, cyc_siz1, cyc_write, cyc_cs3_n;
    wire        dec_sel, dec_dsack0, dec_dsack1;
    wire [3:0]  dec_lane;
    wire        t_req, t_we;
    wire [24:0] t_addr;
    wire [31:0] t_wdata;
    wire [3:0]  t_lane;
    reg         t_ack;
    reg  [31:0] t_rdata;

    p4_bus #(.ABORT_SAFE(1)) seq (           // the CG6 can hold a cycle: see p4_bus.v
        .clk(clk), .rst(rst), .as_in(as_in), .ds_in(ds_in),
        .fd_i(fd_i), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o),
        .en_video(), .init_n(), .disacc_n(),
        .cyc_addr(cyc_addr), .cyc_siz0(cyc_siz0), .cyc_siz1(cyc_siz1), .cyc_write(cyc_write),
        .cyc_cs3_n(cyc_cs3_n),
        .dec_sel(dec_sel), .dec_dsack0(dec_dsack0), .dec_dsack1(dec_dsack1), .dec_lane(dec_lane),
        .t_req(t_req), .t_we(t_we), .t_addr(t_addr), .t_wdata(t_wdata), .t_lane(t_lane),
        .t_ack(t_ack), .t_rdata(t_rdata), .busy(bus_busy));

    cg6_decode dec (
        .pa(cyc_addr[23:0]), .a(cyc_addr[1:0]), .siz1(cyc_siz1), .siz0(cyc_siz0), .cs3_n(cyc_cs3_n),
        .sel(dec_sel), .r_dac(), .r_fhc(), .r_fbc(), .r_rom(), .r_misc(), .r_dfb(),
        .dsack0(dec_dsack0), .dsack1(dec_dsack1), .lane(dec_lane));

    // the request's region (t_addr is held until t_ack)
    wire q_dac, q_fhc, q_fbc, q_rom, q_misc, q_dfb;
    cg6_decode qdec (
        .pa(t_addr[23:0]), .a(t_addr[1:0]), .siz1(1'b0), .siz0(1'b0), .cs3_n(1'b0),
        .sel(), .r_dac(q_dac), .r_fhc(q_fhc), .r_fbc(q_fbc), .r_rom(q_rom), .r_misc(q_misc),
        .r_dfb(q_dfb), .dsack0(), .dsack1(), .lane());

    // ------------------------------------------------------------ registers: shadow + blocks
    reg  [31:0] sh [0:2047];
    reg  [31:0] sh_q;
    reg         sh_we;
    wire [1:0]  pg = {q_fbc, t_addr[12]};              // 0 FHC, 1 THC, 2 FBC, 3 TEC
    wire        iw;                                    // the TEC's autoload write
    wire [11:2] al_off;
    wire [10:0] sh_a = iw ? {2'b10, al_off[11], al_off[9:2]} : {pg, t_addr[11], t_addr[9:2]};
    reg  [31:0] mrg;
    integer shi;
    initial for (shi = 0; shi < 2048; shi = shi + 1) sh[shi] = 32'h0;   // as the BSRAM powers up
    always @(posedge clk) begin
        if (sh_we) sh[sh_a] <= mrg;
        sh_q <= sh[sh_a];
    end

    reg         thc_rq, fbc_rq, tec_rq;
    wire        thc_ack, fbc_ack, tec_ack, thc_hit, fbc_hit, tec_hit;
    wire [31:0] thc_rd, fbc_rd, tec_rd;
    wire        blk_ack = thc_ack | fbc_ack | tec_ack;
    wire        blk_hit = q_fhc ? thc_hit : t_addr[12] ? tec_hit : fbc_hit;
    wire [31:0] blk_rd  = q_fhc ? thc_rd  : t_addr[12] ? tec_rd  : fbc_rd;

    // DAC
    reg         dac_req;
    wire        dac_ack;
    wire [7:0]  dac_rdata;

    // SDRAM port A: host first, then the engine
    reg         a_req, a_own;                   // a_own: 1 = engine
    reg         h_pend;
    wire        a_ack, a_rvalid, a_wtake;
    wire [31:0] a_rdata;
    wire        e_req, e_we, e_busy, e_pick;
    wire [18:0] e_addr;
    wire [5:0]  e_len;                          // the engine moves bursts (sdram A_BURST)
    wire [5:0]  a_len   = a_own ? e_len : 6'd1;
    wire [31:0] e_wdata;
    wire [3:0]  e_be;
    reg         e_pend, a_busy;
    wire        a_we    = a_own ? e_we : t_we;
    wire [18:0] a_addr  = a_own ? e_addr : {1'b0, t_addr[19:2]};
    wire [31:0] a_wdata = a_own ? e_wdata : t_wdata;
    wire [3:0]  a_be    = a_own ? e_be : t_lane;
    wire        e_ack   = a_ack & a_own;

    function [31:0] merge(input [31:0] old, input [31:0] d, input [3:0] be);
        merge = {be[3] ? d[31:24] : old[31:24], be[2] ? d[23:16] : old[23:16],
                 be[1] ? d[15:8]  : old[15:8],  be[0] ? d[7:0]   : old[7:0]};
    endfunction

    localparam R_IDLE = 3'd0, R_SH = 3'd1, R_BLK = 3'd2, R_WAIT = 3'd3, R_DAC = 3'd4, R_MEM = 3'd5,
               R_DONE = 3'd6, R_IW = 3'd7;
    reg [2:0] rs;
    reg       iw_done;
    reg       t_pend;                                  // t_req (a strobe) not taken yet
    reg [11:2] f_off;                                  // the FBC's request: the host's or autoload's
    reg        f_we;
    wire      tec_busy, al_req;
    wire [31:0] al_wd;
    assign iw = (rs == R_IW) || iw_done;
    wire      al_ack = (rs == R_IW) && fbc_ack;
    always @(posedge clk) begin
        t_ack <= 1'b0; sh_we <= 1'b0; dac_req <= 1'b0;
        iw_done <= (rs == R_IW) && fbc_ack;            // the shadow write, at the FBC address
        if (t_req) t_pend <= 1'b1;
        thc_rq <= 1'b0; fbc_rq <= 1'b0; tec_rq <= 1'b0;
        a_req <= 1'b0;
        if (e_req) e_pend <= 1'b1;
        if (rst) begin rs <= R_IDLE; t_pend <= 1'b0; h_pend <= 1'b0; e_pend <= 1'b0; a_busy <= 1'b0; a_own <= 1'b0; end
        else begin
            // ---- host request dispatch
            case (rs)
            R_IDLE: if (al_req && !iw_done) begin                         // autoload
                mrg <= al_wd; f_off <= al_off; f_we <= 1'b1; fbc_rq <= 1'b1; rs <= R_IW;
            end else if ((t_req || t_pend) && !(q_fbc && tec_busy)) begin
                t_pend <= 1'b0;
                if (q_dfb) begin h_pend <= 1'b1; rs <= R_MEM; end
                else if (q_dac) begin dac_req <= 1'b1; rs <= R_DAC; end
                else if (q_fhc || q_fbc) rs <= R_SH;
                else begin t_rdata <= 32'h0; t_ack <= 1'b1; end          // ROM, DHC, ALT
            end
            R_IW: if (fbc_ack) begin sh_we <= 1'b1; rs <= R_IDLE; end
            R_SH: rs <= R_BLK;                                            // shadow read
            R_BLK: begin
                mrg <= merge(sh_q, t_wdata, t_lane);
                if (q_fhc) thc_rq <= 1'b1;
                else if (t_addr[12]) tec_rq <= 1'b1;
                else begin fbc_rq <= 1'b1; f_off <= t_addr[11:2]; f_we <= t_we; end
                rs <= R_WAIT;
            end
            R_WAIT: if (blk_ack) begin
                sh_we   <= t_we;
                t_rdata <= blk_hit ? blk_rd : sh_q;
                t_ack   <= 1'b1;
                rs <= R_DONE;
            end
            R_DAC: if (dac_ack) begin t_rdata <= {4{dac_rdata}}; t_ack <= 1'b1; rs <= R_IDLE; end
            R_MEM: if (a_ack && !a_own) begin t_rdata <= a_rdata; t_ack <= 1'b1; rs <= R_IDLE; end
            default: rs <= R_IDLE;                                        // R_DONE: shadow written
            endcase
            // ---- SDRAM port A arbitration (one access at a time)
            if (a_ack) a_busy <= 1'b0;
            if (a_ack && !a_own) h_pend <= 1'b0;
            if (a_ack && a_own) e_pend <= 1'b0;
            if (!a_busy && !a_ack) begin
                if (h_pend)                        begin a_own <= 1'b0; a_req <= 1'b1; a_busy <= 1'b1; end
                else if (e_pend || e_req)          begin a_own <= 1'b1; a_req <= 1'b1; a_busy <= 1'b1; end
            end
        end
    end
    // a_req is raised the clock after a_own changes, so the fields are stable with it

    // ------------------------------------------------------------ blocks
    wire        vblank_p, video_on, cur_we, vb_rise, tec_exc;
    wire [5:0]  cur_wa;
    wire [31:0] cur_wd, cur_xy, fhc;
    cg6_thc thc (
        .clk(clk), .rst(rst), .rq(thc_rq), .we(t_we), .thc(t_addr[12]), .off(t_addr[11:2]), .wd(mrg),
        .ack(thc_ack), .hit(thc_hit), .rd(thc_rd),
        .vblank_p(vblank_p), .vb_rise(vb_rise), .fhc(fhc), .video_on(video_on),
        .cur_we(cur_we), .cur_wa(cur_wa), .cur_wd(cur_wd), .cur_xy(cur_xy), .inty_n(inty_n));

    wire        cmd_pend, cmd_take;
    wire [2:0]  cmd_kind, cmd_n;
    wire [63:0] cmd_vx, cmd_vy;
    wire [31:0] cmd_fw;
    wire [15:0] a_rop, a_cminx, a_cminy, a_cmaxx, a_cmaxy;
    wire [7:0]  a_fcolor, a_bcolor, a_pmask;
    wire [31:0] a_pixmask;
    wire [1:0]  a_patt, a_data;
    wire        a_nonovl, a_pick;
    wire [255:0] a_pattern;
    wire [3:0]  a_ax, a_ay;
    cg6_fbc fbc (
        .clk(clk), .rst(rst), .rq(fbc_rq), .we(f_we), .off(f_off), .wd(mrg),
        .ack(fbc_ack), .hit(fbc_hit), .rd(fbc_rd),
        .fhc(fhc), .vb_rise(vb_rise), .tec_exc(tec_exc),
        .eng_busy(e_busy), .eng_pick(e_pick),
        .cmd_pend(cmd_pend), .cmd_take(cmd_take), .cmd_kind(cmd_kind), .cmd_n(cmd_n),
        .cmd_vx(cmd_vx), .cmd_vy(cmd_vy), .cmd_fw(cmd_fw),
        .a_rop(a_rop), .a_fcolor(a_fcolor), .a_bcolor(a_bcolor), .a_pmask(a_pmask),
        .a_pixmask(a_pixmask), .a_patt(a_patt), .a_nonovl(a_nonovl), .a_pattern(a_pattern),
        .a_ax(a_ax), .a_ay(a_ay), .a_cminx(a_cminx), .a_cminy(a_cminy), .a_cmaxx(a_cmaxx),
        .a_cmaxy(a_cmaxy), .a_data(a_data), .a_pick(a_pick));

    cg6_tec tec (
        .clk(clk), .rst(rst), .rq(tec_rq), .we(t_we), .off(t_addr[11:2]), .wd(mrg),
        .ack(tec_ack), .hit(tec_hit), .rd(tec_rd), .exc(tec_exc), .busy(tec_busy),
        .al_req(al_req), .al_off(al_off), .al_wd(al_wd), .al_ack(al_ack));

    cg6_engine eng (
        .clk(clk), .rst(rst),
        .cmd_pend(cmd_pend), .cmd_take(cmd_take), .cmd_kind(cmd_kind), .cmd_n(cmd_n),
        .cmd_vx(cmd_vx), .cmd_vy(cmd_vy), .cmd_fw(cmd_fw),
        .a_rop(a_rop), .a_fcolor(a_fcolor), .a_bcolor(a_bcolor), .a_pmask(a_pmask),
        .a_pixmask(a_pixmask), .a_patt(a_patt), .a_nonovl(a_nonovl), .a_pattern(a_pattern),
        .a_ax(a_ax), .a_ay(a_ay), .a_cminx(a_cminx), .a_cminy(a_cminy), .a_cmaxx(a_cmaxx),
        .a_cmaxy(a_cmaxy), .a_data(a_data), .a_pick(a_pick),
        .busy(e_busy), .pick_hit(e_pick),
        .m_req(e_req), .m_we(e_we), .m_addr(e_addr), .m_len(e_len), .m_wdata(e_wdata), .m_be(e_be),
        .m_ack(e_ack), .m_rvalid(a_rvalid & a_own), .m_wtake(a_wtake & a_own), .m_rdata(a_rdata));

    // ------------------------------------------------------------ SDRAM, video, DAC
    wire        b_req, b_start, b_valid;
    wire [18:0] b_addr;
    wire [5:0]  b_len;
    wire [31:0] b_rdata;
    sdram #(.CLK_MHZ(SDRAM_MHZ), .B_WAIT(64), .A_BURST(1)) mem (     // see sdram.v
        .clk(clk), .clk_sd(clk_sd), .rst(rst), .ready(sdram_ready),
        .a_req(a_req), .a_we(a_we), .a_addr(a_addr), .a_wdata(a_wdata),
        .a_be(a_be), .a_ack(a_ack), .a_rdata(a_rdata),
        .a_len(a_len), .a_rvalid(a_rvalid), .a_wtake(a_wtake),
        .b_req(b_req), .b_addr(b_addr), .b_len(b_len), .b_start(b_start),
        .b_valid(b_valid), .b_rdata(b_rdata),
        .dbg_alat(2'b00), .dbg_blat(2'b00),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n),
        .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm),
        .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq));

    wire [7:0]  vp;
    wire [1:0]  vol, col;
    wire        vde, ftick, win, s_in;
    wire [10:0] s_x;
    wire [9:0]  s_y;
    video #(.SIM(SIM), .INTY_CLKS(INTY_CLKS), .PLANES(0)) vid (
        .pclk(pclk), .prst(prst), .mode(mode), .p(vp), .ol(vol), .de(vde), .hs_o(hs), .vs_o(vs),
        .de_o(win), .frame_tick(ftick), .vblank(vblank_p), .src_x(s_x), .src_y(s_y), .src_in(s_in),
        .ol_in(col), .inty_n(), .en_video(video_on),
        .clk(clk), .rst(rst | ~sdram_ready), .b_req(b_req), .b_addr(b_addr), .b_len(b_len),
        .b_start(b_start), .b_valid(b_valid), .b_rdata(b_rdata), .underrun(underrun),
        .dbg_farm(1'b0), .dbg_fline(10'h0), .dbg_fidx(9'h0), .dbg_fcap(), .dbg_fdone(),
        .dbg_darm(1'b0), .dbg_dline(10'h0), .dbg_dcidx(9'h0), .dbg_dpidx(6'h0),
        .dbg_dcol(), .dbg_dovl(), .dbg_dena(), .dbg_ddone());

    cg6_cursor cur (
        .clk(clk), .we(cur_we), .wa(cur_wa), .wd(cur_wd), .xy(cur_xy),
        .pclk(pclk), .sx(s_x), .sy(s_y), .sin(s_in), .ol(col));

    bt458 dac (
        .clk(clk), .rst(rst), .req(dac_req), .we(t_we), .c(t_addr[3:2]), .wdata(t_wdata[31:24]),
        .ack(dac_ack), .rdata(dac_rdata),
        .pclk(pclk), .frame_tick(ftick), .p(vp), .ol(vol), .de(vde),
        .r(r), .g(g), .b(b), .de_o());
    assign de = win;
endmodule
`default_nettype wire
