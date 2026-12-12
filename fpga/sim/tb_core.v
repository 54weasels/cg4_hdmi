// tb_core.v - whole-core test: 68030 host -> board model -> cg4_core -> SDRAM model,
// with the video output checked pixel by pixel in all four output modes.
// Frames are cut vertically (core SIM=1: 8 source lines). Horizontal timing and pixel clocks
// are real, so line fetch time and SDRAM contention are realistic.
`timescale 1ns/1ps
`default_nettype none
`ifndef DBG_CTL
`define DBG_CTL 8'h00                            // cg4_core CTL after reset (e.g. 8'h0A: old RD_LAT 4)
`endif
module tb_core;
    reg clk = 0;  always #6.173 clk = ~clk;      // 81 MHz
    real phalf = 6.859;                          // pixel clock half period, set per mode
    reg pclk = 0; always #(phalf) pclk = ~pclk;
    reg rst = 1, prst = 1;
    reg [1:0] mode = 2'd3;

    `include "p4_sig.vh"

    // ---------------------------------------------------------------- DUT
    wire [15:0] fd_o; wire fd_oe;
    wire n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh, ck_l, ck_h, n_en_rd, n_en_dsk, dsack0_o, dsack1_o;
    wire inty_n, busy, sdram_ready, underrun;
    wire [15:0] FD;
    wire [7:0] vr, vg, vb; wire vde, vhs, vvs;
    wire sclk, scke, scs_n, sras_n, scas_n, swe_n; wire [3:0] sdqm; wire [10:0] saddr; wire [1:0] sba;
    wire [31:0] sdq;

    localparam SH = 8;                           // source lines in simulation
    cg4_core #(.SIM(1), .INTY_CLKS(920), .DBG_CTL_INIT(`DBG_CTL)) core (
        .clk(clk), .clk_sd(clk), .rst(rst), .pclk(pclk), .prst(prst), .mode(mode),
        .as_in(AS_N), .ds_in(DS_N), .fd_i(FD), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o), .inty_n(inty_n),
        .r(vr), .g(vg), .b(vb), .de(vde), .hs(vhs), .vs(vvs),
        .bus_busy(busy), .sdram_ready(sdram_ready), .underrun(underrun),
        .O_sdram_clk(sclk), .O_sdram_cke(scke), .O_sdram_cs_n(scs_n), .O_sdram_ras_n(sras_n),
        .O_sdram_cas_n(scas_n), .O_sdram_wen_n(swe_n), .O_sdram_dqm(sdqm),
        .O_sdram_addr(saddr), .O_sdram_ba(sba), .IO_sdram_dq(sdq));

    // The model's clock lags the controller's by 3 ns, so it takes each command in the clock it
    // was issued. That gives the read latency measured on the bench (RD_LAT = 3, see sdram.v);
    // what causes it in hardware is not pinned down.
    wire sclk_m;
    assign #3.0 sclk_m = sclk;
    sdram_model sdm (.clk(sclk_m), .cke(scke), .cs_n(scs_n), .ras_n(sras_n), .cas_n(scas_n),
                     .we_n(swe_n), .dqm(sdqm), .addr(saddr), .ba(sba), .dq(sdq));

    `include "p4_host.vh"

    // ---------------------------------------------------------------- mode descriptions (SIM sizes)
    // independent of video.v: active size, image origin and size, scale, vsync polarity, pclk
    integer m_hact, m_vact, m_x0, m_y0, m_w, m_h, m_num, m_den, m_vpol; real m_mhz;
    task set_mode(input [1:0] m);
        begin
            case (m)
                3: begin m_hact = 1152; m_vact = 8;  m_x0 = 0;   m_y0 = 0; m_w = 1152; m_h = 8;  m_num = 1; m_den = 1; m_vpol = 0; m_mhz = 72.9;  end
                2: begin m_hact = 1280; m_vact = 12; m_x0 = 64;  m_y0 = 2; m_w = 1152; m_h = 8;  m_num = 1; m_den = 1; m_vpol = 0; m_mhz = 75.6;  end
                1: begin m_hact = 1920; m_vact = 10; m_x0 = 268; m_y0 = 0; m_w = 1383; m_h = 10; m_num = 5; m_den = 6; m_vpol = 1; m_mhz = 74.25; end
                0: begin m_hact = 1920; m_vact = 12; m_x0 = 384; m_y0 = 2; m_w = 1152; m_h = 8;  m_num = 1; m_den = 1; m_vpol = 1; m_mhz = 74.25; end
            endcase
            prst = 1; #100;
            mode = m; phalf = 500.0 / m_mhz;
            #200 prst = 0;
        end
    endtask

    // ---------------------------------------------------------------- video capture
    reg [23:0] cap [0:15][0:1919];
    integer cx = 0, cy = -1, frames = 0, inty_pulses = 0;
    reg vde_d = 0, vs_d = 0, inty_d = 1, synced = 0;
    real inty_t0 = 0;   // synced: a vsync seen since the last mode change
    wire vs_act = m_vpol ? vvs : ~vvs;
    always @(posedge pclk) begin
        vde_d <= vde; vs_d <= vs_act; inty_d <= inty_n;
        if (prst) begin synced = 0; cy = -1; end
        else begin
            if (!vs_d && vs_act) begin frames = frames + 1; cy = -1; synced = 1; end   // vsync start
            if (inty_d && !inty_n) begin inty_pulses = inty_pulses + 1; inty_t0 = $realtime; end
            if (!inty_d && inty_n && inty_t0 > 0 && synced &&
                ($realtime - inty_t0 < 12000.0 || $realtime - inty_t0 > 12800.0)) begin
                errors = errors + 1; $display("%t ERROR mode %0d V.INTY- width %0.0f ns", $time, mode, $realtime - inty_t0);
            end
            if (vde && !vde_d) begin cy = cy + 1; cx = 0; end
            if (vde && cy >= 0 && cy < 16) begin
                if (cx < 1920) cap[cy][cx] = {vr, vg, vb};
                cx = cx + 1;
            end
            if (!vde && vde_d && synced && cy >= 0 && cx != m_hact) begin
                errors = errors + 1; $display("%t ERROR mode %0d line %0d has %0d pixels", $time, mode, cy, cx);
            end
        end
    end
    task wait_frames(input integer n); integer f0; begin f0 = frames; wait (frames >= f0 + n); end endtask

    // ---------------------------------------------------------------- expected picture
    reg [23:0] pal [0:255]; reg [23:0] ovc [0:3];
    reg [7:0]  pix [0:SH-1][0:1151]; reg ovb [0:SH-1][0:1151]; reg enb [0:SH-1][0:1151];
    function [23:0] src_px(input integer y, input integer x);
        reg [1:0] ol;
        begin
            ol = {ovb[y][x] & enb[y][x], enb[y][x]};   // OL0 = enable, OL1 = enable & overlay
            src_px = (ol == 0) ? pal[pix[y][x]] : ovc[ol];
        end
    endfunction
    function [23:0] expect_px(input integer y, input integer x);   // output coordinates
        if (x < m_x0 || x >= m_x0 + m_w || y < m_y0 || y >= m_y0 + m_h) expect_px = 24'h0;
        else expect_px = src_px(((y - m_y0) * m_num) / m_den, ((x - m_x0) * m_num) / m_den);
    endfunction
    task check_picture(input [8*24-1:0] what);
        integer bad, xx, yy;
        begin
            bad = 0;
            for (yy = 0; yy < m_vact; yy = yy + 1)
                for (xx = 0; xx < m_hact; xx = xx + 1)
                    if (cap[yy][xx] !== expect_px(yy, xx)) begin
                        bad = bad + 1;
                        if (bad <= 6) $display("ERROR %0s pixel (%0d,%0d) got %h expected %h", what, xx, yy, cap[yy][xx], expect_px(yy, xx));
                    end
            if (bad) begin errors = errors + 1; $display("ERROR %0s: %0d wrong pixels", what, bad); end
            else $display("%0s: all %0d pixels match", what, m_vact * m_hact);
        end
    endtask

    integer x, y, i, bad, m, f0, i0;
    reg [31:0] w;
    localparam DBG = OVL + 25'h1FFC0;            // cg4_core debug registers
    function [31:0] cword(input integer yy, input integer kk);    // colour word kk of line yy
        cword = {pix[yy][4*kk], pix[yy][4*kk+1], pix[yy][4*kk+2], pix[yy][4*kk+3]};
    endfunction
    function [31:0] pword(input integer yy, input integer kk, input integer en);   // plane word
        integer j;
        for (j = 0; j < 32; j = j + 1) pword[31 - j] = en ? enb[yy][32*kk + j] : ovb[yy][32*kk + j];
    endfunction
    initial begin
        for (y = 0; y < SH; y = y + 1) for (x = 0; x < 1152; x = x + 1) begin
            pix[y][x] = 0; ovb[y][x] = 0; enb[y][x] = 0;
        end
`ifdef DUMP
        $dumpfile("tb_core.vcd"); $dumpvars(1, tb_core);
`endif
        set_mode(3);
        #200 rst = 0;
        wait (sdram_ready);
        $display("%t SDRAM ready", $time);

        // palette: entry i = (i, 255-i, i^0x5A); overlays 1..3 distinct
        wr8(DA, 8'h00);
        for (i = 0; i < 256; i = i + 1) begin
            pal[i] = {i[7:0], 8'd255 - i[7:0], i[7:0] ^ 8'h5A};
            wr8(DCM, pal[i][23:16]); wr8(DCM, pal[i][15:8]); wr8(DCM, pal[i][7:0]);
        end
        ovc[0] = 24'h000000; ovc[1] = 24'hFF0000; ovc[2] = 24'h00FF00; ovc[3] = 24'h0000FF;
        wr8(DA, 8'h00);
        for (i = 0; i < 4; i = i + 1) begin wr8(DOM, ovc[i][23:16]); wr8(DOM, ovc[i][15:8]); wr8(DOM, ovc[i][7:0]); end
        wr8(DA, 8'h04); wr8(DCT, 8'hFF);
        wr8(DA, 8'h05); wr8(DCT, 8'h00);
        wr8(DA, 8'h06); wr8(DCT, 8'h43);

        // picture: colour ramps on every line, an overlay/enable pattern on lines 2 and 5
        for (y = 0; y < SH; y = y + 1)
            for (x = 0; x < 1152; x = x + 4) begin
                for (i = 0; i < 4; i = i + 1) pix[y][x+i] = (x + i + 37 * y) & 8'hFF;
                w = {pix[y][x], pix[y][x+1], pix[y][x+2], pix[y][x+3]};
                wr32(COL + y * 1152 + x, w);
            end
        for (y = 2; y < SH; y = y + 3)
            for (x = 0; x < 1152; x = x + 16) begin
                for (i = 0; i < 16; i = i + 1) begin
                    ovb[y][x+i] = ((x + i) % 7) < 3;
                    enb[y][x+i] = ((x + i) % 11) < 5;
                end
                w = 0;
                for (i = 0; i < 16; i = i + 1) w[31 - i] = ovb[y][x+i];
                wr16(OVL + y * 144 + x / 8, w[31:16]);
                for (i = 0; i < 16; i = i + 1) w[31 - i] = enb[y][x+i];
                wr16(ENA + y * 144 + x / 8, w[31:16]);
            end
        $display("%t frame buffer written", $time);

        // every mode: two settling frames, then the whole active area of the next frame
        for (m = 3; m >= 0; m = m - 1) begin
            set_mode(m);
            wait_frames(3);
            f0 = frames; i0 = inty_pulses;
            wait_frames(2);
            check_picture(m == 3 ? "1152x900@60" : m == 2 ? "1280x1024@50" : m == 1 ? "1080p30 x1.2" : "1080p30 1:1");
            check(inty_pulses - i0, frames - f0, "one V.INTY- per frame");
        end

        // back to native: readback through SDRAM during video, EN.VIDEO blanking
        set_mode(3); wait_frames(3);
        rd32(COL + 3 * 1152 + 40); check(r, {pix[3][40], pix[3][41], pix[3][42], pix[3][43]}, "colour readback");
        rd16(OVL + 5 * 144 + 2);   check(r[15:8], {ovb[5][16], ovb[5][17], ovb[5][18], ovb[5][19],
                                                     ovb[5][20], ovb[5][21], ovb[5][22], ovb[5][23]}, "overlay readback");
        EN_VIDEO = 0; wait_frames(2);
        bad = 0;
        for (x = 0; x < 1152; x = x + 1) if (cap[3][x] !== 24'h0) bad = bad + 1;
        if (bad) begin errors = errors + 1; $display("ERROR EN.VIDEO=0 but %0d lit pixels", bad); end
        EN_VIDEO = 1;

        // bench debug registers (cg4_core): ID, CTL, fetch capture, display snoop
        rd32(DBG + 0); check(r, 32'h00051000, "debug ID");
        rd32(DBG + 4); check(r, `DBG_CTL, "debug CTL");
        wr32(DBG + 4, `DBG_CTL); rd32(DBG + 4); check(r, `DBG_CTL, "debug CTL rewritten");
        // fetch capture, line 3 from colour slot 30 (a burst starts at 32)
        wr32(DBG + 8, {16'd3, 16'd30});
        wait_frames(2);
        rd32(DBG + 12); check(r[31], 1, "fetch capture done");
        for (i = 0; i < 4; i = i + 1) begin
            rd32(DBG + 16 + 4 * i); check(r, cword(3, 30 + i), "fetch capture word");
        end
        // display snoop, line 5: colour words 30..33, plane word 3
        wr32(DBG + 32, {16'd5, 6'd3, 1'b0, 9'd30});
        wait_frames(2);
        rd32(DBG + 36); check(r[31], 1, "display snoop done");
        for (i = 0; i < 4; i = i + 1) begin
            rd32(DBG + 40 + 4 * i); check(r, cword(5, 30 + i), "display snoop colour word");
        end
        rd32(DBG + 56); check(r, pword(5, 3, 0), "display snoop overlay word");
        rd32(DBG + 60); check(r, pword(5, 3, 1), "display snoop enable word");
        $display("debug registers checked (CTL %h)", `DBG_CTL);

        check(underrun, 0, "no line-fetch underrun");
        check(sdm.errors, 0, "SDRAM protocol errors");
        if (errors == 0) $display("PASS: tb_core (%0t)", $time);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
    initial begin #60_000_000; $display("FAIL: timeout"); $finish; end
endmodule
`default_nettype wire
