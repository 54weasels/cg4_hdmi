// tb_cg6vec.v - plays a cg6vec vector file (fpga/hosttest/cg6/cg6vec.c, `cg6vec gen`) against
// cg6_core, and writes what it read in cg6vec's raw format, so cg6cmp.py can checksum it and
// compare it with a real GX.
//
//   vvp tb_cg6vec.vvp +vec=FILE +out=FILE
//
// Register accesses go over the P4 bus (the 68030 and board models), as on the 3/60. The box
// fills (C, F) and dumps (D) go straight to the SDRAM model, which holds the colour frame
// buffer at word y*288 + x/4, pixel x&3 = 0 in bits 31:24.
`timescale 1ns/1ps
`default_nettype none
module tb_cg6vec;
    reg clk = 0;  always #6.173 clk = ~clk;      // 81 MHz
    reg pclk = 0; always #6.859 pclk = ~pclk;    // 72.9 MHz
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

    // cg6vec register offsets (mmap offset - 0x70000000) -> P4 offsets
    function [24:0] p4a(input [15:0] off);
        p4a = (off < 16'h2000) ? 25'h700000 + off :           // FBC, TEC
              (off < 16'h4000) ? 25'h200000 + (off - 16'h2000) : // DAC
              (off < 16'h5000) ? 25'h300000 + (off - 16'h4000) : // FHC
                                 25'h301000 + (off - 16'h5000);  // THC
    endfunction

    // cg6vec.c hpix(): a background pixel
    function [7:0] hpix(input [31:0] x, input [31:0] y, input [31:0] s);
        reg [31:0] h;
        begin
            h = x * 32'h9E3779B1;
            h = h ^ (y * 32'h85EBCA77);
            h = h ^ (s * 32'hC2B2AE3D);
            h = h ^ (h >> 15);
            h = h * 32'h2C1B3C6D;
            h = h ^ (h >> 13);
            hpix = h[31:24];
        end
    endfunction

    localparam LIMIT = 200000;                   // polls before a timeout
    localparam [15:0] O_STATUS = 16'h0010;

    integer fin, fout, code, n, x, y, w, h, idx, tests;
    reg [8*1024-1:0] vecname, outname, rest;
    reg [7:0]  vop;
    reg [15:0] off;
    reg [31:0] v, m;
    integer t0;
    initial begin
        if (!$value$plusargs("vec=%s", vecname)) begin $display("FAIL: no +vec=FILE"); $finish; end
        if (!$value$plusargs("out=%s", outname)) outname = "tb_cg6vec.out";
        fin = $fopen(vecname, "r");
        fout = $fopen(outname, "w");
        if (fin == 0 || fout == 0) begin $display("FAIL: cannot open the files"); $finish; end
        #200 rst = 0; #100 prst = 0;
        wait (sdram_ready); #1000;
        tests = 0;
        while (!$feof(fin)) begin
            code = $fscanf(fin, " %c", vop);
            if (code != 1) vop = 0;
            case (vop)
            "#": begin
                code = $fgets(rest, fin);
                $fwrite(fout, "#%0s", rest);
            end
            "T": begin
                code = $fscanf(fin, "%d", idx);
                $fwrite(fout, "T %0d\n", idx);
                tests = tests + 1;
                if (tests % 50 == 0) $display("%t  %0d tests", $time, tests);
            end
            "E": $fwrite(fout, "E\n");
            "W": begin
                code = $fscanf(fin, "%h %h", off, v);
                wr32(p4a(off), v);
            end
            "R": begin
                code = $fscanf(fin, "%h %h", off, m);
                rd32(p4a(off));
                $fwrite(fout, "V %h %h\n", off, r & m);
            end
            "G", "L": begin                      // libpixrect's cg6_draw_done
                code = $fscanf(fin, "%h", m);
                off = (vop == "G") ? 16'h0014 : 16'h0018;
                n = 0;
                r = 32'hA0000000;
                while (r[31] && r[29] && n < LIMIT) begin rd32(p4a(off)); n = n + 1; end
                if (n >= LIMIT) $fwrite(fout, "Q %h\n", off);
                else if (m != 0) $fwrite(fout, "V %h %h\n", off, r & m);
            end
            "I": begin
                n = 0;
                r = 32'h10000000;
                while (r[28] && n < LIMIT) begin rd32(p4a(O_STATUS)); n = n + 1; end
                if (n >= LIMIT) $fwrite(fout, "Q %h\n", O_STATUS);
            end
            "C", "F", "D": begin
                code = $fscanf(fin, "%d %d %d %d %h", x, y, w, h, v);
                if (vop == "D") $fwrite(fout, "D %0d %0d %0d %0d\n", x, y, w, h);
                for (t0 = y; t0 < y + h; t0 = t0 + 1) begin
                    for (n = x; n < x + w; n = n + 4) begin
                        if (vop == "C")
                            sdm.mem[t0 * 288 + n / 4] = {4{v[7:0]}};
                        else if (vop == "F")
                            sdm.mem[t0 * 288 + n / 4] = {hpix(n, t0, v), hpix(n + 1, t0, v),
                                                         hpix(n + 2, t0, v), hpix(n + 3, t0, v)};
                        else
                            $fwrite(fout, "%h", sdm.mem[t0 * 288 + n / 4]);
                    end
                    if (vop == "D") $fwrite(fout, "\n");
                end
            end
            0: ;
            default: begin
                $display("FAIL: tb_cg6vec: unknown vop '%c'", vop);
                $finish;
            end
            endcase
        end
        $fclose(fout);
        $display("tb_cg6vec: %0d tests played (%0t)", tests, $time);
        $display("bus: AS->DSACK read %0d..%0d ns, write %0d..%0d ns, %0d over %0d ns (the 3/60 times out at about 3200)",
                 rmin, rmax, wmin, wmax, nlong, LONG_NS);
        $finish;
    end
endmodule
`default_nettype wire
