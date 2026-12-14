`timescale 1ns/1ps
// bt458.v - functional model of the Brooktree Bt458 RAMDAC, MPU side and pixel side.
//
// Follows Bt457/Bt458 datasheet L45801 rev N, sections 1.3 and 2:
//   C1 C0  register
//    0  0  address register ADDR[7:0]  (any access also clears the R/G/B counter)
//    0  1  colour palette RAM, ADDR $00-$FF, R,G,B byte sequence, ADDR++ after blue, $FF -> $00
//    1  1  overlay colours,    ADDR $00-$03, R,G,B byte sequence, ADDR++ after blue (3 -> 4)
//    1  0  control: ADDR $04 read mask, $05 blink mask, $06 command, $07 test. No ADDR increment.
// Writes to an invalid ADDR are ignored. Reads from one return 0 (the datasheet only says
// "invalid data").
// The palette is written as one 24-bit word after the blue byte. Partial R/G writes are held
// in a buffer.
//
// MPU port: system clock domain, one request at a time, ack one or two cycles later.
// Pixel port: pixel clock domain, fixed 3-clock latency from (p, ol, de) to (r, g, b).
// The registers are quasi-static, so the pixel side just double-registers them. As on the
// real part, a write can disturb at most a pixel or two.
`default_nettype none
module bt458 #(
    parameter INIT_GREY = 1                  // power-up palette: 1 = grey ramp, 0 = black
) (
    // ---------------- MPU side (clk) ----------------
    input  wire        clk,
    input  wire        rst,
    input  wire        req,                  // one-cycle strobe
    input  wire        we,
    input  wire [1:0]  c,                    // {C1, C0}
    input  wire [7:0]  wdata,
    output reg         ack,
    output reg  [7:0]  rdata,

    // ---------------- pixel side (pclk) ----------------
    input  wire        pclk,
    input  wire        frame_tick,           // one pulse per displayed frame (blink timebase)
    input  wire [7:0]  p,                    // colour plane byte
    input  wire [1:0]  ol,                   // {OL1, OL0}
    input  wire        de,                   // active video; outside it the output is black
    output reg  [7:0]  r,
    output reg  [7:0]  g,
    output reg  [7:0]  b,
    output reg         de_o
);
    // ------------------------------------------------------------------ registers
    reg  [7:0]  addr;
    reg  [1:0]  rgb_cnt;                     // 0 = red, 1 = green, 2 = blue
    reg  [7:0]  rbuf, gbuf;
    reg  [7:0]  read_mask, blink_mask, cmd;
    reg  [3:0]  test;
    reg  [23:0] ovl [0:3];

    // two copies of the palette: one read by the MPU (clk), one read by the video side (pclk)
    reg  [23:0] pal_mpu [0:255];
    reg  [23:0] pal_vid [0:255];
    integer i;
    initial begin
        for (i = 0; i < 256; i = i + 1) begin
            pal_mpu[i] = INIT_GREY ? {3{i[7:0]}} : 24'h0;
            pal_vid[i] = INIT_GREY ? {3{i[7:0]}} : 24'h0;
        end
    end

    wire ovl_ok  = addr[7:2] == 6'd0;
    wire ctl_ok  = addr[7:2] == 6'd1;
    wire is_blue = rgb_cnt == 2'd2;
    wire [23:0] pal_wr_word = {rbuf, gbuf, wdata};

    // palette write port (shared by both copies)
    wire pal_we = req & we & (c == 2'b01) & is_blue;
    always @(posedge clk) if (pal_we) pal_mpu[addr] <= pal_wr_word;
    always @(posedge clk) if (pal_we) pal_vid[addr] <= pal_wr_word;

    // MPU palette read port, registered
    reg [23:0] pal_q;
    always @(posedge clk) pal_q <= pal_mpu[addr];

    // DAC-input snapshot for the test register (synchronised from pclk)
    reg [23:0] snap_p, snap_s1, snap_s2;

    function [7:0] pick;                     // select a byte of an RGB word by the R/G/B counter
        input [23:0] w; input [1:0] n;
        pick = (n == 2'd0) ? w[23:16] : (n == 2'd1) ? w[15:8] : w[7:0];
    endfunction

    function [3:0] test_nibble;
        input [23:0] rgb; input [3:0] t;
        reg [7:0] s;
        begin
            s = t[0] ? rgb[23:16] : t[1] ? rgb[15:8] : t[2] ? rgb[7:0] : 8'h00;
            test_nibble = t[3] ? s[3:0] : s[7:4];
        end
    endfunction

    // read pipeline: req -> (pal_q valid) -> ack
    reg        rd_pend;
    reg [1:0]  rd_c;
    reg [1:0]  rd_cnt;
    reg [7:0]  rd_addr;

    always @(posedge clk) begin
        ack <= 1'b0;
        if (rst) begin
            addr <= 8'h00; rgb_cnt <= 2'd0; rd_pend <= 1'b0;
            read_mask <= 8'hFF; blink_mask <= 8'h00; cmd <= 8'h40; test <= 4'h0;
            ovl[0] <= 24'h000000; ovl[1] <= 24'hFFFFFF; ovl[2] <= 24'hFFFFFF; ovl[3] <= 24'h000000;
        end else if (rd_pend) begin
            // second read cycle: pal_q now holds pal_mpu[rd_addr]
            rd_pend <= 1'b0;
            ack     <= 1'b1;
            case (rd_c)
                2'b00: rdata <= rd_addr;
                2'b01: rdata <= pick(pal_q, rd_cnt);
                2'b11: rdata <= (rd_addr[7:2] == 6'd0) ? pick(ovl[rd_addr[1:0]], rd_cnt) : 8'h00;
                2'b10: case (rd_addr)
                           8'h04: rdata <= read_mask;
                           8'h05: rdata <= blink_mask;
                           8'h06: rdata <= cmd;
                           8'h07: rdata <= {test_nibble(snap_s2, test), test};
                           default: rdata <= 8'h00;
                       endcase
            endcase
        end else if (req) begin
            if (we) begin
                ack <= 1'b1;
                case (c)
                    2'b00: begin addr <= wdata; rgb_cnt <= 2'd0; end
                    2'b01, 2'b11: begin
                        case (rgb_cnt)
                            2'd0: rbuf <= wdata;
                            2'd1: gbuf <= wdata;
                            default: ;
                        endcase
                        if (is_blue) begin
                            if (c == 2'b11 && ovl_ok) ovl[addr[1:0]] <= pal_wr_word;
                            if (c == 2'b01 || ovl_ok) addr <= addr + 8'd1;
                            rgb_cnt <= 2'd0;
                        end else
                            rgb_cnt <= rgb_cnt + 2'd1;
                    end
                    2'b10: if (ctl_ok) case (addr[1:0])
                               2'd0: read_mask  <= wdata;
                               2'd1: blink_mask <= wdata;
                               2'd2: cmd        <= wdata;
                               2'd3: test       <= wdata[3:0];
                           endcase
                endcase
            end else begin
                // reads: capture the state, answer next cycle when pal_q is valid
                rd_pend <= 1'b1;
                rd_c    <= c;
                rd_cnt  <= rgb_cnt;
                rd_addr <= addr;
                case (c)
                    2'b00: rgb_cnt <= 2'd0;
                    2'b01, 2'b11:
                        if (is_blue) begin
                            if (c == 2'b01 || ovl_ok) addr <= addr + 8'd1;
                            rgb_cnt <= 2'd0;
                        end else
                            rgb_cnt <= rgb_cnt + 2'd1;
                    default: ;
                endcase
            end
        end
    end

    // ------------------------------------------------------------------ pixel side
    // control registers into pclk
    reg [7:0]  rm_s1, rm_s2, bm_s1, bm_s2, cmd_s1, cmd_s2;
    reg [95:0] ovl_s1, ovl_s2;
    always @(posedge pclk) begin
        rm_s1  <= read_mask;  rm_s2  <= rm_s1;
        bm_s1  <= blink_mask; bm_s2  <= bm_s1;
        cmd_s1 <= cmd;        cmd_s2 <= cmd_s1;
        ovl_s1 <= {ovl[3], ovl[2], ovl[1], ovl[0]};
        ovl_s2 <= ovl_s1;
    end

    // blink: CR5:4 = 00 16 on/48 off, 01 16/16, 10 32/32, 11 64/64 (frames)
    reg [6:0] blink_cnt = 7'd0;
    always @(posedge pclk) if (frame_tick) blink_cnt <= blink_cnt + 7'd1;
    reg blink_on;
    always @(*) case (cmd_s2[5:4])
        2'b00: blink_on = blink_cnt[5:4] == 2'b00;
        2'b01: blink_on = ~blink_cnt[4];
        2'b10: blink_on = ~blink_cnt[5];
        2'b11: blink_on = ~blink_cnt[6];
    endcase

    // stage 1: masks and overlay enables, palette address
    wire [7:0] p_eff = p & rm_s2 & ~(blink_on ? 8'h00 : bm_s2);
    wire ol0 = ol[0] & cmd_s2[0] & ~(cmd_s2[2] & ~blink_on);
    wire ol1 = ol[1] & cmd_s2[1] & ~(cmd_s2[3] & ~blink_on);
    reg [1:0]  ol_1;
    reg        de_1;
    reg [23:0] pal_rd;
    always @(posedge pclk) begin
        pal_rd <= pal_vid[p_eff];
        ol_1   <= {ol1, ol0};
        de_1   <= de;
    end

    // stage 2: palette/overlay select (datasheet table 1-4)
    reg [23:0] rgb_2;
    reg        de_2;
    always @(posedge pclk) begin
        de_2 <= de_1;
        case (ol_1)
            2'b00: rgb_2 <= cmd_s2[6] ? pal_rd : ovl_s2[23:0];
            2'b01: rgb_2 <= ovl_s2[47:24];
            2'b10: rgb_2 <= ovl_s2[71:48];
            2'b11: rgb_2 <= ovl_s2[95:72];
        endcase
    end

    // stage 3: blanking
    always @(posedge pclk) begin
        de_o <= de_2;
        {r, g, b} <= de_2 ? rgb_2 : 24'h000000;
        if (de_2) snap_p <= rgb_2;
    end
    always @(posedge clk) begin snap_s1 <= snap_p; snap_s2 <= snap_s1; end
endmodule
`default_nettype wire
