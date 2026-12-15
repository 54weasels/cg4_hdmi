// tb_cg6.v - CG6 core test: 68030 host -> board model -> cg6_core -> SDRAM model.
//
// Checks the P4 map, the FHC/THC (ID, p4probe write, vsync, interrupt), the DAC's lanes,
// register readback, and the drawing engine against a behavioural reference of the frame
// buffer kept here, written from the rules in docs/cg6.md (raster op, plane and pixel masks,
// pattern, clip) and, for polygons, transcribed from libpixrect's pr_polygon2.c.
// After each drawing test the test area of the SDRAM model is compared with the reference.
`timescale 1ns/1ps
`default_nettype none
module tb_cg6;
    reg clk = 0;  always #6.173 clk = ~clk;      // 81 MHz
    reg pclk = 0; always #6.859 pclk = ~pclk;    // 72.9 MHz (1152x900 mode)
    reg rst = 1, prst = 1;

    `include "p4_sig.vh"

    wire [15:0] fd_o; wire fd_oe;
    wire n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh, ck_l, ck_h, n_en_rd, n_en_dsk, dsack0_o, dsack1_o;
    wire inty_n, busy, sdram_ready, underrun;
    wire [15:0] FD;
    wire [7:0] vr, vg, vb; wire vde, vhs, vvs;
    wire sclk, scke, scs_n, sras_n, scas_n, swe_n; wire [3:0] sdqm; wire [10:0] saddr; wire [1:0] sba;
    wire [31:0] sdq;

    cg6_core #(.SIM(1)) core (
        .clk(clk), .clk_sd(clk), .rst(rst), .pclk(pclk), .prst(prst), .mode(2'd3),
        .as_in(AS_N), .ds_in(DS_N), .fd_i(FD), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o), .inty_n(inty_n),
        .r(vr), .g(vg), .b(vb), .de(vde), .hs(vhs), .vs(vvs),
        .bus_busy(busy), .sdram_ready(sdram_ready), .underrun(underrun),
        .O_sdram_clk(sclk), .O_sdram_cke(scke), .O_sdram_cs_n(scs_n), .O_sdram_ras_n(sras_n),
        .O_sdram_cas_n(scas_n), .O_sdram_wen_n(swe_n), .O_sdram_dqm(sdqm),
        .O_sdram_addr(saddr), .O_sdram_ba(sba), .IO_sdram_dq(sdq));
    wire sclk_m;
    assign #3.0 sclk_m = sclk;
    sdram_model sdm (.clk(sclk_m), .cke(scke), .cs_n(scs_n), .ras_n(sras_n), .cas_n(scas_n),
                     .we_n(swe_n), .dqm(sdqm), .addr(saddr), .ba(sba), .dq(sdq));

    `include "p4_host.vh"

    // ---------------------------------------------------------------- addresses (P4 offsets)
    localparam FHC = 25'h300000, THC = 25'h301000, ROM = 25'h380000;
    localparam FBC = 25'h700000, TEC = 25'h701000, DFB = 25'h800000;
    localparam MISC = FBC + 'h004, CLIPCHK = FBC + 'h008, STATUS = FBC + 'h010;
    localparam DRAW = FBC + 'h014, BLIT = FBC + 'h018, FONT = FBC + 'h01C;
    localparam X0 = FBC + 'h080, Y0 = FBC + 'h084, X1 = FBC + 'h090, Y1 = FBC + 'h094;
    localparam X2 = FBC + 'h0A0, Y2 = FBC + 'h0A4, X3 = FBC + 'h0B0, Y3 = FBC + 'h0B4;
    localparam OFFX = FBC + 'h0C0, OFFY = FBC + 'h0C4, INCX = FBC + 'h0D0, INCY = FBC + 'h0D4;
    localparam CMINX = FBC + 'h0E0, CMINY = FBC + 'h0E4, CMAXX = FBC + 'h0F0, CMAXY = FBC + 'h0F4;
    localparam FCOL = FBC + 'h100, BCOL = FBC + 'h104, RASOP = FBC + 'h108;
    localparam PMASK = FBC + 'h10C, PIXMASK = FBC + 'h110, PALIGN = FBC + 'h11C, PAT0 = FBC + 'h120;
    localparam IPOINT = FBC + 'h800, ILINE = FBC + 'h840, ITRI = FBC + 'h880, IQUAD = FBC + 'h8C0;
    localparam IRECT = FBC + 'h900;

    // ---------------------------------------------------------------- reference frame buffer
    localparam W = 1152, H = 1024;
    reg [7:0] fb [0:W*H-1];
    integer k;
    reg [1:0] mi0;                         // MISC index before a primitive
    initial for (k = 0; k < W*H; k = k + 1) fb[k] = 8'h00;
    // attribute state mirrored here
    reg [15:0]  m_rop = 0;
    reg [7:0]   m_f = 0, m_b = 0, m_pm = 8'hFF;
    reg [31:0]  m_pix = 32'hFFFFFFFF;
    reg [1:0]   m_patt = 2'd2;
    reg         m_nonovl = 0;
    reg [255:0] m_pat = 0;
    reg [3:0]   m_ax = 0, m_ay = 0;
    integer     m_cx0 = 0, m_cy0 = 0, m_cx1 = W-1, m_cy1 = H-1, m_offx = 0, m_offy = 0;
    integer     m_pm_mode = 2, m_px_mode = 2;
    reg [7:0]   m_pm_r = 8'hFF;
    reg [31:0]  m_pix_r = 32'hFFFFFFFF;

    task ref_pix(input integer x, input integer y, input [7:0] s);
        integer i; reg [7:0] d, o;
        begin
            if (x >= m_cx0 && x <= m_cx1 && y >= m_cy0 && y <= m_cy1 && x >= 0 && x < W &&
                y >= 0 && y < H && m_pix[31 - (x & 31)]) begin
                d = fb[y*W + x];
                for (i = 0; i < 8; i = i + 1)
                    o[i] = m_pm[i] ? m_rop[m_f[i]*8 + m_b[i]*4 + s[i]*2 + d[i]] : d[i];
                fb[y*W + x] = o;
            end
        end
    endtask
    function patbit(input integer x, input integer y);
        reg [3:0] row; reg [31:0] wv; reg [15:0] hv;
        begin
            row = y + m_ay;
            wv = m_pat[(7 - row[3:1]) * 32 +: 32];
            hv = row[0] ? wv[15:0] : wv[31:16];
            patbit = hv[15 - ((x + m_ax) & 15)];
        end
    endfunction
    function [7:0] psrc(input integer x, input integer y);
        psrc = (m_patt == 2'd1) ? 8'h00 : (m_patt == 2'd3) ? {8{patbit(x, y)}} : 8'hFF;
    endfunction
    task ref_span(input integer y, input integer xl, input integer xr);
        integer x; begin for (x = xl; x <= xr; x = x + 1) ref_pix(x, y, psrc(x, y)); end
    endtask

    // compare rows y0..y1 of the SDRAM model with the reference
    task compare(input integer y0, input integer y1, input [8*32-1:0] what);
        integer x, y, bad; reg [31:0] w;
        begin
            bad = 0;
            for (y = y0; y <= y1; y = y + 1)
                for (x = 0; x < W; x = x + 4) begin
                    w = sdm.mem[y*288 + x/4];
                    if (w !== {fb[y*W+x], fb[y*W+x+1], fb[y*W+x+2], fb[y*W+x+3]}) begin
                        if (bad < 6) $display("  %0s: (%0d,%0d) got %h want %h", what, x, y, w,
                                              {fb[y*W+x], fb[y*W+x+1], fb[y*W+x+2], fb[y*W+x+3]});
                        bad = bad + 1;
                    end
                end
            if (bad) begin errors = errors + 1; $display("%t ERROR %0s: %0d words differ", $time, what, bad); end
            else $display("  %0s: frame buffer matches (rows %0d-%0d)", what, y0, y1);
        end
    endtask

    // ---------------------------------------------------------------- FBC helpers
    task idle; begin r = 32'h10000000; while (r & 32'h10000000) rd32(STATUS); end endtask
    task go_draw; begin r = 32'hA0000000; while (r[31] && r[29]) rd32(DRAW); end endtask
    task go_blit; begin r = 32'hA0000000; while (r[31] && r[29]) rd32(BLIT); end endtask
    task set_rop(input [31:0] v); begin wr32(RASOP, v); m_rop = v[15:0];
        if (v[31:30] == 1) m_pm_mode = 1; else if (v[31:30] == 2) m_pm_mode = 2; else if (v[31:30] == 3) m_pm_mode = 3;
        if (v[29:28] != 0) m_px_mode = v[29:28]; if (v[27:26] != 0) m_patt = v[27:26];
        if (v[25:24] != 0) m_nonovl = (v[25:24] == 2); upd; end endtask
    task upd; begin
        m_pm  = (m_pm_mode == 1) ? 8'h00 : (m_pm_mode == 3) ? m_pm_r : 8'hFF;
        m_pix = (m_px_mode == 1) ? 32'h0 : (m_px_mode == 3) ? m_pix_r : 32'hFFFFFFFF;
    end endtask
    task set_clip(input integer x0, input integer y0, input integer x1, input integer y1);
        begin wr32(CMINX, x0); wr32(CMINY, y0); wr32(CMAXX, x1); wr32(CMAXY, y1);
              m_cx0 = x0; m_cy0 = y0; m_cx1 = x1; m_cy1 = y1; end endtask
    task set_col(input [7:0] f, input [7:0] b); begin wr32(FCOL, f); wr32(BCOL, b); m_f = f; m_b = b; end endtask
    task set_masks(input [7:0] pm, input [31:0] px); begin wr32(PMASK, pm); wr32(PIXMASK, px);
        m_pm_r = pm; m_pix_r = px; upd; end endtask
    task set_pat(input [255:0] p, input [3:0] ax, input [3:0] ay); integer i;
        begin for (i = 0; i < 8; i = i + 1) wr32(PAT0 + 4*i, p[(7-i)*32 +: 32]);
              wr32(PALIGN, {12'h0, ax, 12'h0, ay}); m_pat = p; m_ax = ax; m_ay = ay; end endtask
    task vtx(input [24:0] grp, input integer x, input integer y);  // absolute, y then x
        begin wr32(grp + 4, y); wr32(grp, x); end endtask

    // rectangle through IRECT (overlap rule as set)
    task rect(input integer x0, input integer y0, input integer x1, input integer y1);
        integer xl, xr, yt, yb, yy;
        begin
            vtx(IRECT, x0, y0); vtx(IRECT, x1, y1); go_draw; idle;
            xl = (x0 < x1) ? x0 : x1; xr = (x0 < x1) ? x1 : x0;
            yt = (y0 < y1) ? y0 : y1; yb = (y0 < y1) ? y1 : y0;
            xl = xl + m_offx; xr = xr + m_offx; yt = yt + m_offy; yb = yb + m_offy;
            if (m_nonovl) begin xr = xr - 1; yb = yb - 1; end
            for (yy = yt; yy <= yb; yy = yy + 1) ref_span(yy, xl, xr);
        end
    endtask

    // line: Bresenham from the left end point (docs/cg6.md)
    task ref_line(input integer xa, input integer ya, input integer xb, input integer yb);
        integer x, y, dx, dy, sy, err, n, t;
        begin
            if (xa > xb) begin t = xa; xa = xb; xb = t; t = ya; ya = yb; yb = t; end
            dx = xb - xa; dy = yb - ya; sy = (dy < 0) ? -1 : 1; if (dy < 0) dy = -dy;
            x = xa; y = ya;
            if (dx >= dy) begin
                // an exact half: the larger y (GX)
                err = (sy < 0) ? -(dx >>> 1) : -((dx + 1) >>> 1);
                for (n = 0; n <= dx; n = n + 1) begin
                    ref_pix(x, y, psrc(x, y)); err = err + dy;
                    if ((sy < 0) ? (err > 0) : (err >= 0)) begin y = y + sy; err = err - dx; end
                    x = x + 1;
                end
            end else begin
                err = -((dy + 1) >>> 1);                 // an exact half: the larger x (GX)
                for (n = 0; n <= dy; n = n + 1) begin
                    ref_pix(x, y, psrc(x, y)); err = err + dx;
                    if (err >= 0) begin x = x + 1; err = err - dy; end
                    y = y + sy;
                end
            end
        end
    endtask

    // polygon: the GX's quadrilateral of slots 0-3 (cg6_engine.v; a triangle's 4th slot is its
    // 3rd vertex). Overlapping: each row from the leftmost to the rightmost pixel of the edges as
    // GX lines, rows ymin..ymax; non-overlapping: pixel centres inside, rows ymin..ymax-1.
    integer pvx [0:3], pvy [0:3];
    function integer fdiv(input integer a, input integer b);        // floor(a/b), b > 0
        fdiv = (a >= 0) ? a / b : -((-a + b - 1) / b);
    endfunction
    function integer cdiv(input integer a, input integer b); cdiv = -fdiv(-a, b); endfunction
    task ref_poly(input integer n);
        integer k, xa, ya, xb, yb, dx, dy, t, y, y0, y1, lo, hi, l, r, any, adx;
        begin
            if (n == 3) begin pvx[3] = pvx[2]; pvy[3] = pvy[2]; end
            y0 = pvy[0]; y1 = pvy[0];
            for (k = 1; k < 4; k = k + 1) begin
                if (pvy[k] < y0) y0 = pvy[k];
                if (pvy[k] > y1) y1 = pvy[k];
            end
            if (m_nonovl) y1 = y1 - 1;
            for (y = y0; y <= y1; y = y + 1) begin
                any = 0; lo = 0; hi = 0;
                for (k = 0; k < 4; k = k + 1) begin
                    xa = pvx[k]; ya = pvy[k]; xb = pvx[(k + 1) % 4]; yb = pvy[(k + 1) % 4];
                    if (ya > yb) begin t = xa; xa = xb; xb = t; t = ya; ya = yb; yb = t; end
                    dx = xb - xa; dy = yb - ya; adx = (dx < 0) ? -dx : dx;
                    l = 1; r = 0;                                   // empty
                    if (m_nonovl) begin
                        if (dy > 0 && ya <= y && y < yb) begin l = xa + cdiv(dx * (y - ya), dy); r = l; end
                    end else if (ya <= y && y <= yb) begin
                        if (dy == 0) begin l = (xa < xb) ? xa : xb; r = (xa < xb) ? xb : xa; end
                        else if (adx < dy) begin                     // y-major: nearest, half up
                            l = xa + fdiv(2 * dx * (y - ya) + dy, 2 * dy); r = l;
                        end else begin                               // x-major: the row's run
                            if (dx >= 0) begin
                                l = xa + cdiv(dx * (2 * (y - ya) - 1), 2 * dy);
                                r = xa + cdiv(dx * (2 * (y - ya) + 1), 2 * dy) - 1;
                            end else begin
                                l = xa + fdiv(dx * (2 * (y - ya) + 1), 2 * dy) + 1;
                                r = xa + fdiv(dx * (2 * (y - ya) - 1), 2 * dy);
                            end
                            if (l < ((xa < xb) ? xa : xb)) l = (xa < xb) ? xa : xb;
                            if (r > ((xa < xb) ? xb : xa)) r = (xa < xb) ? xb : xa;
                        end
                    end
                    if (l <= r) begin
                        if (!any || l < lo) lo = l;
                        if (!any || r > hi) hi = r;
                        any = 1;
                    end
                end
                if (m_nonovl) hi = hi - 1;
                if (any && lo <= hi) ref_span(y, lo, hi);
            end
        end
    endtask

    // ---------------------------------------------------------------- THC watch
    integer vs_toggles = 0;
    reg vb_last = 0;

    // ---------------------------------------------------------------- the test
    integer i, x, y, t0, nb0, nl0, rm0;
    reg [31:0] v, fw, fw2, fhc_v;
    initial begin
        `ifdef DUMP $dumpfile("tb_cg6.vcd"); $dumpvars(0, tb_cg6); `endif
        #200 rst = 0; #100 prst = 0;
        wait (sdram_ready); #1000;

        // ---- P4 map: the ID, p4probe's write, the regions that must not answer
        $display("FHC / P4 map");
        rd32(FHC); check(r, 32'h60100000, "FHC after reset");
        wr32(FHC, (32'h60100000 & ~32'h1) ^ 32'h7F000000);      // SunOS p4probe
        rd32(FHC); check(r[31:20], 12'h601, "FHC ID after p4probe write");
        wr32(FHC, 32'h00010BBB);                                 // PROM / kernel, FBC rev 1
        rd32(FHC); check(r, 32'h60110BBB, "FHC config");
        rd32(FBC); check(r, 32'h60110BBB, "FBC+0 mirrors FHC");
        cpu(25'h400000, 4, 0, 0, 1, r, ps); check(ps, 0, "nothing at 0x400000");
        cpu(25'h600000, 4, 0, 0, 1, r, ps); check(ps, 0, "nothing at 0x600000");
        cpu(ROM, 4, 0, 0, 1, r, ps); check(ps, 4, "ROM answers (32-bit port)");
        check(r[7:0] == 8'h64, 0, "ROM word 0 is not a colour logo");
        cpu(25'h240000, 4, 0, 0, 1, r, ps); check(ps, 4, "DHC answers");

        // ---- THC: PROM set-up, vsync status, interrupt
        $display("THC");
        wr32(THC + 'h818, 32'h1000); wr32(THC + 'h818, 32'h8F);
        wr32(THC + 'h800, 32'h10009); wr32(THC + 'h804, 32'h570000); wr32(THC + 'h808, 32'h15005D);
        wr32(THC + 'h80C, 32'h10005); wr32(THC + 'h810, 32'h2403A8); wr32(THC + 'h814, 32'h16B);
        rd32(THC + 'h808); check(r, 32'h15005D, "THC timing readback");
        for (i = 0; i < 3; i = i + 1) begin                     // the PROM's vsync wait
            t0 = 0; r = 0; while (!(r & 32'h100) && t0 < 4000) begin rd32(THC + 'h818); t0 = t0 + 1; end
            if (t0 >= 4000) fail("HCMISC vsync never set");
            t0 = 0; while ((r & 32'h100) && t0 < 4000) begin rd32(THC + 'h818); t0 = t0 + 1; end
            if (t0 >= 4000) fail("HCMISC vsync never cleared");
        end
        wr32(THC + 'h818, 32'h48F);                              // video on, pending cleared
        rd32(THC + 'h818); check(r & 32'h14AF, 32'h048F & 32'h14AF, "HCMISC readback");
        check(inty_n, 1, "no interrupt while disabled");
        wr32(THC + 'h818, 32'h4BF);                              // enable, clear pending
        t0 = 0; while (inty_n && t0 < 2000) begin #1000 t0 = t0 + 1; end
        check(inty_n, 0, "V.INTY- at the vertical blank");
        rd32(THC + 'h818); check(r[4], 1, "HCMISC pending");
        wr32(THC + 'h818, 32'h4BF);                              // acknowledge
        #200 check(inty_n, 1, "V.INTY- released by writing pending 1");
        wr32(THC + 'h818, 32'h48F);                              // disable again
        wr32(THC + 'h8FC, 32'hFFE0FFE0);
        rd32(THC + 'h8FC); check(r, 32'hFFE0FFE0, "cursor position readback");

        // ---- DAC: one component per access on D31:24
        $display("DAC");
        wr32(DAC, 32'h04040404); wr32(DAC + 'h8, 32'hFFFFFFFF);      // read mask
        wr32(DAC, 32'h06060606); wr32(DAC + 'h8, 32'h40404040);      // command
        wr32(DAC, 32'h04000000); rd32(DAC + 'h8); check(r[31:24], 8'hFF, "DAC read mask");
        wr32(DAC, 32'h00000000);
        wr32(DAC + 4, 32'hFF000000); wr32(DAC + 4, 32'hFF000000); wr32(DAC + 4, 32'hFF000000);
        wr32(DAC, 32'hFF000000);
        wr32(DAC + 4, 32'h12000000); wr32(DAC + 4, 32'h34000000); wr32(DAC + 4, 32'h56000000);
        wr32(DAC, 32'hFF000000);
        rd32(DAC + 4); check(r[31:24], 8'h12, "DAC red readback");
        rd32(DAC + 4); check(r[31:24], 8'h34, "DAC green readback");
        rd8(DAC + 4);  check(r[7:0], 8'h56, "DAC blue, byte read");

        // ---- FBC register readback (the PROM's and kernel's saved set)
        $display("FBC registers");
        wr32(MISC, 32'h0014AAC0);
        rd32(MISC); check(r & ~32'h80000, 32'h0014AA40, "MISC fields (as on the GX: bit 6 reads 1, bit 7 0)");
        wr32(MISC, 32'h0);                                       // fields written 0 keep
        rd32(MISC); check(r & ~32'h80000, 32'h0014AA40, "MISC kept on 0");
        set_rop(32'hA9806C60);
        rd32(RASOP); check(r, 32'hA9806C60, "RASTEROP");
        wr32(RASOP, 32'h00000000); rd32(RASOP); check(r, 32'hA9800000, "RASTEROP fields kept on 0");
        set_rop(32'hA9806C60);
        set_col(8'hFF, 8'h00); set_masks(8'hFF, 32'hFFFFFFFF); set_clip(0, 0, 1151, 1023);
        wr32(INCX, 0); wr32(INCY, 1); wr32(OFFX, 0); wr32(OFFY, 0);
        wr32(X0, 32'h12345678); rd32(X0); check(r, 32'h12345678, "X0 32 bits");
        wr32(Y3, 32'hFFFFFFF0); rd32(Y3); check(r, 32'hFFFFFFF0, "Y3");
        rd32(INCY); check(r, 1, "AUTOINCY (shadow)");
        rd32(PIXMASK); check(r, 32'hFFFFFFFF, "PIXELMASK (shadow)");
        // a data register is 36 bits (M, E), as measured: INTRNL0 (VDC 0x8000) writes M[17:0],
        // INTRNL1 (0xA000) M[31:18] and E; they read M and {M[31:4], E}
        wr32(TEC + 'h008, 32'h8000); wr32(TEC + 'h100, 32'hAAAA0000);
        wr32(TEC + 'h008, 32'hA000); wr32(TEC + 'h100, 32'h5555FFFF);
        rd32(TEC + 'h100); check(r, 32'h5556000F, "TEC DATA00 INTRNL1");
        wr32(TEC + 'h008, 32'h8000);
        rd32(TEC + 'h100); check(r, 32'h55560000, "TEC DATA00 INTRNL0");
        wr32(TEC + 'h008, 32'h0);
        rd32(STATUS); check(r & 32'h30000000, 0, "STATUS idle");

        // ---- rectangles: PROM fill (s = 1, f = FF: rop10 = C -> s), then rop / masks / clip
        $display("rectangles");
        rect(0, 0, 1151, 15);
        compare(0, 20, "fill 1152x16");
        set_col(8'h00, 8'hFF);
        rect(13, 2, 40, 9);                                       // f = 0: rop00/01 nibbles
        compare(0, 20, "fill f=0");
        set_rop(32'hFF806666);                                    // patt = pattern, s ^ d
        set_pat({16{16'hF0C3}}, 4'd3, 4'd1);
        m_pat[255 -: 32] = 32'h8001_7FFE; wr32(PAT0, 32'h8001_7FFE);
        set_col(8'h5A, 8'hC3); set_masks(8'h7E, 32'hF0F0FF0F);
        rect(7, 3, 101, 13);
        compare(0, 20, "pattern xor, plane and pixel masks");
        set_masks(8'hFF, 32'hFFFFFFFF);
        set_clip(20, 5, 60, 11);
        set_rop(32'hAA80CCCC);                                    // patt = ones, rop = s
        set_col(8'h31, 8'h31);
        rect(0, 0, 100, 15);
        compare(0, 20, "clip window");
        set_clip(0, 0, 1151, 1023);
        set_rop(32'h0200FF00);                                    // non-overlapping, fill f
        set_col(8'h77, 8'h00);
        rect(200, 4, 210, 8);                                     // leaves out x=210, y=8
        compare(0, 20, "non-overlapping rectangle");
        set_rop(32'h0100FF00);                                    // overlapping again
        wr32(OFFX, 300); wr32(OFFY, 2); m_offx = 300; m_offy = 2;
        rect(0, 0, 5, 3);
        compare(0, 20, "raster offset");
        wr32(OFFX, 0); wr32(OFFY, 0); m_offx = 0; m_offy = 0;
        // xnews region bands: a rectangle again by its x's alone
        set_rop(32'h0200FF00);
        set_col(8'h42, 8'h00);
        vtx(IRECT, 400, 6); vtx(IRECT, 420, 10); go_draw; idle;
        for (y = 6; y < 10; y = y + 1) ref_span(y, 400, 419);
        wr32(IPOINT, 430); wr32(ITRI, 437); go_draw; idle;
        for (y = 6; y < 10; y = y + 1) ref_span(y, 430, 436);
        compare(0, 20, "rectangle again by its x's");
        set_rop(32'h0100FF00);

        // ---- font: colour1 rows with autoincrement, x0 unaligned; colour8
        $display("font");
        wr32(MISC, 32'h00040000);                                 // data = colour1
        set_rop(32'h0080CCF0);                                    // f=1: s; f=0: ~s ... per plane
        set_col(8'hF0, 8'h0F);
        wr32(X0, 501); wr32(X1, 512); wr32(Y0, 3); wr32(Y1, 3); wr32(INCX, 0); wr32(INCY, 1);
        for (i = 0; i < 6; i = i + 1) begin
            fw = 32'hA5F0_0000 ^ (i * 32'h1230_0000);
            wr32(FONT, fw);
            for (x = 501; x <= 512; x = x + 1) ref_pix(x, 3 + i, {8{fw[31 - (x - 501)]}});
        end
        idle; compare(0, 20, "colour1 font");
        rd32(Y0); check(r, 9, "Y0 after 6 rows");
        wr32(MISC, 32'h00020000);                                 // data = colour8
        set_rop(32'h0080CCCC);
        wr32(X0, 602); wr32(X1, 605); wr32(Y0, 5); wr32(INCX, 4); wr32(INCY, 0);
        for (i = 0; i < 3; i = i + 1) begin
            fw = 32'h11223344 + i * 32'h01010101;
            wr32(FONT, fw);
            for (x = 0; x < 4; x = x + 1) ref_pix(602 + 4*i + x, 5, fw[31 - 8*x -: 8]);
        end
        idle; compare(0, 20, "colour8 font, autoincrement x");
        // libpixrect's cg6_rop drawing a 1-bit image (SunView's cursor_demo and canvas_demo
        // took bus errors here, 2026-12-14): each row X0, X1 = X0+31, Y0, then two FONT words
        // (INCX 32), never waiting for the engine; XOR, so every word reads d. The 3/60 gives up
        // on a cycle after about 3.2 us: no cycle may come near (nlong, checked at the end).
        wr32(MISC, 32'h00040000);
        set_rop(32'h00806666);
        wr32(INCX, 32); wr32(INCY, 0);
        for (i = 0; i < 64; i = i + 1) begin
            wr32(X0, 378); wr32(X1, 409); wr32(Y0, 110 + i);
            for (k = 0; k < 2; k = k + 1) begin
                fw = 32'h9E3779B9 * (i * 2 + k + 1);
                wr32(FONT, fw);
                for (x = 0; x < 32; x = x + 1) ref_pix(378 + 32*k + x, 110 + i, {8{fw[31 - x]}});
            end
        end
        idle; compare(110, 173, "1-bit image rows, back to back");
        set_rop(32'h0080CCCC); wr32(INCX, 4);
        wr32(MISC, 32'h00040000);

        // ---- blits: overlapping, both directions (libpixrect: x1 = x0 + w)
        $display("blits");
        set_rop(32'h0080CCCC);                                    // s
        set_col(8'hFF, 8'h00);
        wr32(X0, 3); wr32(Y0, 2); wr32(X1, 60); wr32(Y1, 9);      // source
        wr32(X2, 6); wr32(Y2, 4); wr32(X3, 63); wr32(Y3, 11);     // down and right, overlapping
        go_blit; idle;
        begin : bl1
            reg [7:0] tmp [0:63][0:15]; integer xx, yy;
            for (yy = 2; yy <= 9; yy = yy + 1) for (xx = 3; xx <= 60; xx = xx + 1) tmp[xx][yy] = fb[yy*W + xx];
            for (yy = 2; yy <= 9; yy = yy + 1) for (xx = 3; xx <= 60; xx = xx + 1) ref_pix(xx + 3, yy + 2, tmp[xx][yy]);
        end
        compare(0, 20, "blit down-right");
        wr32(X0, 101); wr32(Y0, 4); wr32(X1, 150); wr32(Y1, 13);
        wr32(X2, 97);  wr32(Y2, 1); wr32(X3, 146); wr32(Y3, 10);  // up and left
        set_clip(0, 0, 140, 1023);                                // destination clipped
        go_blit; idle;
        begin : bl2
            reg [7:0] tmp [0:160][0:15]; integer xx, yy;
            for (yy = 4; yy <= 13; yy = yy + 1) for (xx = 101; xx <= 150; xx = xx + 1) tmp[xx][yy] = fb[yy*W + xx];
            for (yy = 4; yy <= 13; yy = yy + 1) for (xx = 101; xx <= 150; xx = xx + 1) ref_pix(xx - 4, yy - 3, tmp[xx][yy]);
        end
        compare(0, 20, "blit up-left, clipped");
        set_clip(0, 0, 1151, 1023);

        // ---- points, lines (all octants), polygons
        $display("points, lines, polygons");
        set_rop(32'h0180FF00); set_col(8'h9C, 8'h00);
        vtx(IPOINT, 700, 2); go_draw; idle; ref_pix(700, 2, 8'hFF);
        compare(0, 20, "point");
        vtx(ILINE, 710, 3); vtx(ILINE, 750, 12); go_draw; idle; ref_line(710, 3, 750, 12);
        vtx(ILINE, 745, 18); go_draw; idle; ref_line(750, 12, 745, 18);     // polyline: from the end vertex
        vtx(ILINE, 790, 1); go_draw; idle; ref_line(745, 18, 790, 1);
        vtx(ILINE, 760, 17); go_draw; idle; ref_line(790, 1, 760, 17);
        vtx(ILINE, 760, 2); go_draw; idle; ref_line(760, 17, 760, 2);
        vtx(ILINE, 900, 2); go_draw; idle; ref_line(760, 2, 900, 2);
        compare(0, 20, "lines");
        set_rop(32'h0280FF00);                                    // non-overlapping
        set_col(8'h3D, 8'h00);
        pvx[0] = 820; pvy[0] = 2; pvx[1] = 870; pvy[1] = 6; pvx[2] = 851; pvy[2] = 19; pvx[3] = 805; pvy[3] = 14;
        vtx(IPOINT, pvx[0], pvy[0]); vtx(IQUAD, pvx[1], pvy[1]); vtx(IQUAD, pvx[2], pvy[2]);
        vtx(IQUAD, pvx[3], pvy[3]); go_draw; idle; ref_poly(4);
        compare(0, 20, "quadrilateral (point + 3 quad vertices)");
        pvx[0] = 960; pvy[0] = 19; pvx[1] = 1000; pvy[1] = 1; pvx[2] = 1100; pvy[2] = 15;
        rd32(MISC); mi0 = r[5:4];                                 // the index never restarts
        vtx(IPOINT, pvx[0], pvy[0]); vtx(ITRI, pvx[1], pvy[1]); vtx(ITRI, pvx[2], pvy[2]);
        go_draw; idle; ref_poly(3);
        compare(0, 20, "triangle");
        mi0 = mi0 + 2'd3; rd32(MISC); check(r[5:4], mi0, "MISC index after point + 2 triangle vertices (+3)");
        set_rop(32'h0180FF00);                                    // overlapping: edges included
        set_col(8'hA6, 8'h00);
        pvx[0] = 400; pvy[0] = 1; pvx[1] = 461; pvy[1] = 4; pvx[2] = 447; pvy[2] = 19; pvx[3] = 389; pvy[3] = 12;
        vtx(IPOINT, pvx[0], pvy[0]); vtx(IQUAD, pvx[1], pvy[1]); vtx(IQUAD, pvx[2], pvy[2]);
        vtx(IQUAD, pvx[3], pvy[3]); go_draw; idle; ref_poly(4);
        pvx[0] = 500; pvy[0] = 2; pvx[1] = 503; pvy[1] = 2; pvx[2] = 590; pvy[2] = 17;
        vtx(IPOINT, pvx[0], pvy[0]); vtx(ITRI, pvx[1], pvy[1]); vtx(ITRI, pvx[2], pvy[2]);
        go_draw; idle; ref_poly(3);
        compare(0, 20, "overlapping quad, thin triangle");

        // ---- refused while busy
        set_rop(32'h0180FF00);
        rect(0, 18, 1151, 19);                                    // (waits) then a long one:
        vtx(IRECT, 0, 0); vtx(IRECT, 1151, 1); rd32(DRAW);
        rd32(DRAW); check(r[31:28], 4'hB, "DRAWSTATUS while busy: EXCEPTION|FULL|BUSY");
        idle;
        for (y = 0; y < 2; y = y + 1) ref_span(y, 0, 1151);
        compare(0, 20, "after refused command");

        // ---- the video fetch keeps up while the engine streams: a console scroll or a big fill
        //      is one long command (2026-12-13, the 3/60: the screen flickered on every scroll)
        $display("video during a long blit");
        check(underrun, 0, "no video underrun before the long blit");
        set_rop(32'h0080CCCC); set_col(8'hFF, 8'h00); set_clip(0, 0, 1151, 1023);
        wr32(X0, 0); wr32(Y0, 0);  wr32(X1, 1151); wr32(Y1, 47);   // 48 whole rows,
        wr32(X2, 0); wr32(Y2, 60); wr32(X3, 1151); wr32(Y3, 107);  // about 150 video lines' time
        go_blit; idle;
        for (y = 0; y < 48; y = y + 1) for (x = 0; x < W; x = x + 1) ref_pix(x, y + 60, fb[y*W + x]);
        compare(60, 107, "full-width blit");
        check(underrun, 0, "no video underrun during the long blit");

        // ---- a cycle the CPU gives up on (the 3/60's bus timeout, about 3.2 us): the card must
        //      end it without DSACK, so that the next cycle, whichever device it is for, gets its
        //      own answer. A FONT write behind a busy engine and a waiting FONT is held this long.
        $display("bus timeout");
        rd32(FHC); fhc_v = r;
        set_rop(32'h0180CCCC);                                    // s: ones (rect), the font bit
        wr32(MISC, 32'h00040000);                                 // colour1
        vtx(IRECT, 0, 180); vtx(IRECT, 1151, 199); go_draw;       // 20 whole rows, not waited for
        wr32(X0, 100); wr32(X1, 131); wr32(Y0, 210); wr32(INCX, 32); wr32(INCY, 0);
        fw = 32'hC3A5_0FF1; fw2 = 32'h1E2D_3C4B;
        nb0 = nberr; nl0 = nlong; rm0 = rmax; to_ns = 3200;
        wr32(FONT, fw);                                           // waits for the engine
        wr32(FONT, fw2);                                          // held behind it: given up
        check(nberr - nb0, 1, "the second FONT write timed out");
        t0 = 0; ps = 0;
        while (ps == 0 && t0 < 200) begin rd32(FHC); t0 = t0 + 1; end
        check(r, fhc_v, "FHC read after a timed-out write (no stale DSACK)");
        rd32(FHC); check(r, fhc_v, "FHC read again");
        to_ns = 10000; nberr = nb0; nlong = nl0; rmax = rm0;     // those were meant
        idle;
        for (y = 180; y < 200; y = y + 1) ref_span(y, 0, 1151);
        for (x = 0; x < 32; x = x + 1) begin                      // the card still did the write
            ref_pix(100 + x, 210, {8{fw[31 - x]}}); ref_pix(132 + x, 210, {8{fw2[31 - x]}});
        end
        compare(180, 211, "after the timed-out write");
        set_rop(32'h0080CCCC); wr32(INCX, 4);
        // given up at every point of a read and of a write (4 ns steps): the cycles after must
        // be right, and the card must not drive D or DSACK into them
        nb0 = nberr; nl0 = nlong; rm0 = rmax; i = 0;
        for (t0 = 150; t0 < 480; t0 = t0 + 4) begin
            to_ns = t0; rd32(FHC); to_ns = 10000;
            rd32(FHC); if (r !== fhc_v) begin i = i + 1; if (i < 4) $display("  read given up at %0d ns: FHC read %h", t0, r); end
            to_ns = t0; wr32(X0, t0); to_ns = 10000;
            wr32(Y0, t0 + 1); rd32(Y0); if (r !== t0 + 1) begin i = i + 1; if (i < 4) $display("  write given up at %0d ns: Y0 read %h", t0, r); end
            rd32(FHC); if (r !== fhc_v) begin i = i + 1; if (i < 4) $display("  write given up at %0d ns: FHC read %h", t0, r); end
        end
        check(i, 0, "cycles after one given up at each point");
        $display("  %0d cycles given up in the sweep", nberr - nb0);
        nberr = nb0; nlong = nl0; rmax = rm0;

        $display("bus: AS->DSACK read %0d..%0d ns, write %0d..%0d ns, %0d over %0d ns", rmin, rmax, wmin, wmax,
                 nlong, LONG_NS);
        if (nlong != 0) fail("bus cycles held past LONG_NS: the 3/60 times out at about 3.2 us");
        if (errors == 0) $display("PASS: tb_cg6 (%0t)", $time);
        else $display("FAIL: tb_cg6, %0d errors", errors);
        $finish;
    end
    initial begin #400_000_000; $display("FAIL: tb_cg6 timeout"); $finish; end
    initial begin wait (underrun); $display("%t video underrun (a line fetch ran late)", $time); end
endmodule
`default_nettype wire
