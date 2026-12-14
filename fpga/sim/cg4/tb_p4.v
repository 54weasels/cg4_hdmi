// tb_p4.v - host-transparency testbench for cg4_bus (p4_bus + cg4_decode) + bt458.
//
// Models:
//   - a 68030 bus master with dynamic bus sizing (operand split per DSACK port size,
//     write-data lane duplication, read lane selection), asynchronous AS-/DS-/DSACK-
//   - the CG4-HDMI board: U1-U4 buffers onto FD, U5/U6 read registers, U7/U8 DSACK and
//     read-data gating, pull-ups, with propagation delays
//   - a frame-buffer memory with random latency
// Checks: data integrity against a reference byte model, Bt458 register semantics,
// DSACK port size per region, no response outside the card, FD contention, and that
// DSACK/data are released <= 15 ns after AS- rises (P4 spec 6r).
`timescale 1ns/1ps
`default_nettype none
module tb_p4;
    // ---------------------------------------------------------------- clocks
    reg clk = 0;  always #6.17 clk = ~clk;       // 81 MHz system clock (27 MHz x 3)
    reg pclk = 0; always #6.86 pclk = ~pclk;     // 72.9 MHz pixel clock
    reg rst = 1;

    `include "p4_sig.vh"

    // ---------------------------------------------------------------- DUT
    wire [15:0] fd_o; wire fd_oe;
    wire n_oe_al, n_oe_ah, n_oe_dl, n_oe_dh, ck_l, ck_h, n_en_rd, n_en_dsk, dsack0_o, dsack1_o;
    wire en_video, init_n, disacc_n, busy;
    wire mem_req, mem_we; wire [20:0] mem_addr; wire [31:0] mem_wdata; wire [3:0] mem_be;
    reg  mem_ack = 0; reg [31:0] mem_rdata = 0;
    wire dac_req, dac_we, dac_ack; wire [1:0] dac_c; wire [7:0] dac_wdata, dac_rdata;
    wire [15:0] FD;

    cg4_bus #(.SETTLE(2), .GAP(1)) bus (
        .clk(clk), .rst(rst), .as_in(AS_N), .ds_in(DS_N), .fd_i(FD), .fd_o(fd_o), .fd_oe(fd_oe),
        .n_oe_al(n_oe_al), .n_oe_ah(n_oe_ah), .n_oe_dl(n_oe_dl), .n_oe_dh(n_oe_dh),
        .ck_l(ck_l), .ck_h(ck_h), .n_en_rd(n_en_rd), .n_en_dsk(n_en_dsk),
        .dsack0_o(dsack0_o), .dsack1_o(dsack1_o),
        .en_video(en_video), .init_n(init_n), .disacc_n(disacc_n),
        .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
        .mem_be(mem_be), .mem_ack(mem_ack), .mem_rdata(mem_rdata),
        .dac_req(dac_req), .dac_we(dac_we), .dac_c(dac_c), .dac_wdata(dac_wdata),
        .dac_ack(dac_ack), .dac_rdata(dac_rdata), .busy(busy));

    reg [7:0] px = 0; reg [1:0] pol = 0; reg pde = 0; reg ftick = 0;
    wire [7:0] vr, vg, vb; wire vde;
    bt458 #(.INIT_GREY(0)) dac (
        .clk(clk), .rst(rst), .req(dac_req), .we(dac_we), .c(dac_c), .wdata(dac_wdata),
        .ack(dac_ack), .rdata(dac_rdata),
        .pclk(pclk), .frame_tick(ftick), .p(px), .ol(pol), .de(pde),
        .r(vr), .g(vg), .b(vb), .de_o(vde));

    // ---------------------------------------------------------------- frame-buffer model
    reg [31:0] fb [0:'h4FFFF];
    integer k;
    initial for (k = 0; k < 'h50000; k = k + 1) fb[k] = 32'h0;
    always @(posedge clk) begin
        mem_ack <= 0;
        if (mem_req) begin
            repeat ($urandom % 12) @(posedge clk);
            if (mem_we) begin
                if (mem_be[3]) fb[mem_addr[20:2]][31:24] <= mem_wdata[31:24];
                if (mem_be[2]) fb[mem_addr[20:2]][23:16] <= mem_wdata[23:16];
                if (mem_be[1]) fb[mem_addr[20:2]][15:8]  <= mem_wdata[15:8];
                if (mem_be[0]) fb[mem_addr[20:2]][7:0]   <= mem_wdata[7:0];
            end
            mem_rdata <= fb[mem_addr[20:2]];
            mem_ack <= 1;
        end
    end

    `include "p4_host.vh"


    integer n, sz, i2, seed;
    reg [24:0] ta; reg [31:0] td, ex;

    initial begin
        for (k = 0; k < 'h140000; k = k + 1) refm[k] = 0;
`ifdef DUMP
        $dumpfile("tb_p4.vcd"); $dumpvars(0, tb_p4);
`endif
        #100 rst = 0;
        #500;

        // ------------------------------------------------ port sizes
        rd32(COL);  check(ps, 4, "colour port size");
        rd32(OVL);  check(ps, 2, "overlay port size");
        rd32(ENA);  check(ps, 2, "enable port size");
        rd8(DA);    check(ps, 1, "DAC port size");
        cpu(25'h000000, 4, 0, 0, 1, r, ps); check(ps, 0, "no DSACK at 0x000000");
        cpu(25'h100000, 4, 0, 0, 1, r, ps); check(ps, 0, "no DSACK at 0x100000");
        cpu(25'h420000, 4, 0, 0, 1, r, ps); check(ps, 0, "no DSACK at 0x420000");
        cpu(COL,        4, 0, 0, 0, r, ps); check(ps, 0, "no DSACK without CS3");
        check(en_video, 1, "EN.VIDEO sampled");
        EN_VIDEO = 0; #400 check(en_video, 0, "EN.VIDEO follows");
        EN_VIDEO = 1;

        // ------------------------------------------------ random frame-buffer traffic
        seed = 1;
        for (n = 0; n < 600; n = n + 1) begin
            case ($urandom % 3) 0: ta = COL + ($urandom % 'h100000);
                                1: ta = OVL + ($urandom % 'h20000);
                                default: ta = ENA + ($urandom % 'h20000); endcase
            if (n < 300) ta = (n % 3 == 0 ? COL : n % 3 == 1 ? OVL : ENA) + ($urandom % 64); // hot spot
            sz = 1 + $urandom % 4;
            if (ta[23] && ta[19:0] > 'hFFFFC) ta = ta - 4;
            if (!ta[23] && ta[16:0] > 'h1FFFC) ta = ta - 4;
            if ($urandom % 2) begin
                td = $urandom;
                cpu(ta, sz, 1, td, 1, r, ps);
            end else begin
                cpu(ta, sz, 0, 0, 1, r, ps);
                ex = refrd(ta, sz);
                if (r !== ex) begin
                    errors = errors + 1;
                    $display("%t ERROR read %h size %0d: got %h expected %h", $time, ta, sz, r, ex);
                end
            end
        end
        // stored layout: colour byte 0 is bits 31..24 of word 0; planes start at 0x100000/0x120000
        wr32(COL + 0, 32'h11223344); check(fb[0], 32'h11223344, "colour word 0 layout");
        wr16(OVL + 2, 16'hA55A);     check(fb['h100000 >> 2][15:0], 16'hA55A, "overlay layout");
        wr8 (ENA + 1, 8'h3C);        check(fb['h120000 >> 2][23:16], 8'h3C, "enable layout");

        // misaligned long to a plane leaves the even byte below alone (the decompiled U1010
        // wrote D31..24 into it; on the 3/60 that smeared console text, see p4_decode.v)
        wr16(OVL + 'h100, 16'h0000); wr32(OVL + 'h101, 32'hA1B2C3D4);
        rd16(OVL + 'h100); check(r, 16'h00A1, "misaligned plane long: byte below untouched");

        // ------------------------------------------------ Bt458
        // control registers via address register, no auto-increment
        wr8(DA, 8'h04); wr8(DCT, 8'hFF);     // read mask
        wr8(DA, 8'h05); wr8(DCT, 8'h00);     // blink mask
        wr8(DA, 8'h06); wr8(DCT, 8'h43);     // command: palette, OL1/OL0 enabled
        wr8(DCT, 8'h47); rd8(DCT); check(r, 8'h47, "command read-modify-write");
        rd8(DA); check(r, 8'h06, "ADDR unchanged by control access");
        wr8(DA, 8'h07); wr8(DCT, 8'hF5); rd8(DCT); check(r[3:0], 4'h5, "test reg low nibble");
        wr8(DA, 8'h06); wr8(DCT, 8'h43);

        // palette: R,G,B per entry, auto-increment, wrap $FF -> $00
        wr8(DA, 8'hFE);
        for (i2 = 0; i2 < 4; i2 = i2 + 1) begin
            wr8(DCM, 8'h10 + i2); wr8(DCM, 8'h20 + i2); wr8(DCM, 8'h30 + i2);
        end
        rd8(DA); check(r, 8'h02, "palette ADDR wraps");
        wr8(DA, 8'hFE);
        for (i2 = 0; i2 < 4; i2 = i2 + 1) begin
            rd8(DCM); check(r, 8'h10 + i2, "pal R");
            rd8(DCM); check(r, 8'h20 + i2, "pal G");
            rd8(DCM); check(r, 8'h30 + i2, "pal B");
        end
        // writing ADDR resets the R/G/B counter mid-sequence
        wr8(DA, 8'h40); wr8(DCM, 8'hAA); wr8(DA, 8'h40);
        wr8(DCM, 8'h01); wr8(DCM, 8'h02); wr8(DCM, 8'h03);
        wr8(DA, 8'h40); rd8(DCM); check(r, 8'h01, "counter reset by ADDR write");
        // a long write to the 8-bit port is four byte cycles to the same register (dynamic sizing)
        wr8(DA, 8'h50); wr32(DCM, 32'hC1C2C3D1);
        wr8(DA, 8'h50); rd32(DCM); check(r, 32'hC1C2C300, "long to 8-bit port: R,G,B + stored R of 0x51");
        check(dac.pal_vid[8'h50], 24'hC1C2C3, "palette RAM 0x50");
        // overlay: ADDR 0..3, increments to 4 after overlay 3
        wr8(DA, 8'h02);
        wr8(DOM, 8'h80); wr8(DOM, 8'h81); wr8(DOM, 8'h82);
        wr8(DOM, 8'h90); wr8(DOM, 8'h91); wr8(DOM, 8'h92);
        rd8(DA); check(r, 8'h04, "overlay ADDR 3 -> 4");
        wr8(DA, 8'h03); rd8(DOM); rd8(DOM); rd8(DOM); check(r, 8'h92, "overlay 3 blue");
        // mirrors: A10/A11 only, anywhere in 128 KB
        rd8(DAC + 25'h1F000); check(r, 8'h04, "ADDR mirror at +0x1F000");
        rd8(DAC + 25'h1FC01); // omap mirror read (ADDR 4: invalid overlay -> 0)
        check(r, 8'h00, "invalid overlay address reads 0");

        // Sun software layout (NetBSD sun3 struct bt_regs): addr/cmap/ctrl/omap at +0/+4/+8/+C,
        // long accesses, packed R,G,B on the 3/60 (four byte cycles per long)
        wr32(DAC + 'h0, 32'h06060606); rd32(DAC + 'h8);
        check(r, 32'h43434343, "bt_regs: ctrl at +8 reads command");
        wr32(DAC + 'h8, 32'h43434343);
        wr32(DAC + 'h0, 32'h04040404); wr32(DAC + 'h8, 32'hFFFFFFFF);
        wr32(DAC + 'h0, 32'h06060606); rd32(DAC + 'h8); check(r, 32'h43434343, "bt_regs: command 0x43");
        wr32(DAC + 'h0, 32'h60606060);
        wr32(DAC + 'h4, 32'hA0A1A2B0); wr32(DAC + 'h4, 32'hB1B2C0C1); wr32(DAC + 'h4, 32'hC2D0D1D2);
        rd8(DAC + 'h0); check(r, 8'h64, "bt_regs: ADDR after 4 packed entries");
        check(dac.pal_vid[8'h61], 24'hB0B1B2, "bt_regs: packed palette 0x61");
        wr32(DAC + 'h0, 32'h60606060);
        rd32(DAC + 'h4); check(r, 32'hA0A1A2B0, "bt_regs: packed read 1");
        rd32(DAC + 'h4); check(r, 32'hB1B2C0C1, "bt_regs: packed read 2");
        rd32(DAC + 'h4); check(r, 32'hC2D0D1D2, "bt_regs: packed read 3");
        wr32(DAC + 'h0, 32'h01010101);
        wr8(DAC + 'hC, 8'h11); wr8(DAC + 'hC, 8'h22); wr8(DAC + 'hC, 8'h33);
        wr8(DAC + 'h0, 8'h01); rd8(DAC + 'hC); check(r, 8'h11, "bt_regs: omap at +C");
        wr8(DAC + 'h0, 8'h00);

        // ------------------------------------------------ pixel path
        wr8(DA, 8'h01); wr8(DOM, 8'hFF); wr8(DOM, 8'h00); wr8(DOM, 8'h00);   // overlay 1 = red
        wr8(DA, 8'h06); wr8(DCT, 8'h43);
        repeat (4) @(posedge pclk);
        @(posedge pclk) begin px <= 8'hFE; pol <= 2'b00; pde <= 1; end
        @(posedge pclk) begin px <= 8'hFE; pol <= 2'b01; end
        @(posedge pclk) begin px <= 8'hFE; pol <= 2'b00; pde <= 0; end
        @(posedge pclk);
        #1 check({vr, vg, vb}, 24'h102030, "pixel: palette[FE]");
        @(posedge pclk); #1 check({vr, vg, vb}, 24'hFF0000, "pixel: overlay 1");
        @(posedge pclk); #1 check({vr, vg, vb}, 24'h000000, "pixel: blanked");
        // read mask
        wr8(DA, 8'h04); wr8(DCT, 8'h0F);
        repeat (4) @(posedge pclk);
        @(posedge pclk) begin px <= 8'hF0; pde <= 1; end
        @(posedge pclk) pde <= 0;
        @(posedge pclk); @(posedge pclk); #1 check({vr, vg, vb}, 24'h122232, "read mask F0&0F -> entry 0");
        wr8(DA, 8'h00); rd8(DCM); check(r, 8'h12, "palette 0 R (written by the wrap test)");

        // ------------------------------------------------
        #1000;
        $display("AS->DSACK read %0d..%0d ns, DS->DSACK write %0d..%0d ns (memory latency 0-11 clocks)",
                 rmin, rmax, wmin, wmax);
        if (errors == 0) $display("PASS: tb_p4 (%0t)", $time);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
`default_nettype wire
