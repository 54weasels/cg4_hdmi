`timescale 1ns/1ps
// hdmi_tx.v - DVI/HDMI transmitter: TMDS 8b/10b encoders, Gowin OSER10 serialisers and
// TLVDS_OBUF outputs (pins 33-40 on the Tang Nano 20K).
// Plain DVI signalling (no data islands), which every HDMI sink accepts.
`default_nettype none
module tmds_enc (
    input  wire       clk,
    input  wire [7:0] d,
    input  wire [1:0] c,                 // {c1, c0}
    input  wire       de,
    output reg  [9:0] q
);
    function [3:0] ones8(input [7:0] v);
        ones8 = v[0] + v[1] + v[2] + v[3] + v[4] + v[5] + v[6] + v[7];
    endfunction
    wire [3:0] n1d = ones8(d);
    wire xnr = (n1d > 4) || (n1d == 4 && !d[0]);
    wire [8:0] qm;
    assign qm[0] = d[0];
    genvar i;
    generate for (i = 1; i < 8; i = i + 1) begin : g
        assign qm[i] = xnr ? ~(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
    end endgenerate
    assign qm[8] = ~xnr;

    // stage 1: transition-minimised word and its ones count (registered)
    reg [8:0] qm_r;
    reg [3:0] n1;
    reg       de_r;
    reg [1:0] c_r;
    always @(posedge clk) begin
        qm_r <= qm; n1 <= ones8(qm[7:0]); de_r <= de; c_r <= c;
    end
    // stage 2: DC balancing
    wire signed [5:0] diff = $signed({1'b0, n1, 1'b0}) - $signed(6'd8);   // n1 - n0
    reg  signed [5:0] cnt = 0;
    always @(posedge clk) begin
        if (!de_r) begin
            cnt <= 0;
            case (c_r)
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                2'b11: q <= 10'b1010101011;
            endcase
        end else if (cnt == 0 || diff == 0) begin
            q   <= {~qm_r[8], qm_r[8], qm_r[8] ? qm_r[7:0] : ~qm_r[7:0]};
            cnt <= qm_r[8] ? cnt + diff : cnt - diff;
        end else if ((cnt > 0 && diff > 0) || (cnt < 0 && diff < 0)) begin
            q   <= {1'b1, qm_r[8], ~qm_r[7:0]};
            cnt <= cnt + $signed({4'b0, qm_r[8], 1'b0}) - diff;
        end else begin
            q   <= {1'b0, qm_r[8], qm_r[7:0]};
            cnt <= cnt - $signed({4'b0, ~qm_r[8], 1'b0}) + diff;
        end
    end
endmodule

module hdmi_tx (
    input  wire       pclk,
    input  wire       fclk,              // 5 x pclk (OSER10 is DDR)
    input  wire       rst,
    input  wire [7:0] r, g, b,
    input  wire       de, hs, vs,
    output wire       tmds_clk_p, tmds_clk_n,
    output wire [2:0] tmds_d_p, tmds_d_n
);
    wire [9:0] q0, q1, q2;
    tmds_enc e0 (.clk(pclk), .d(b), .c({vs, hs}), .de(de), .q(q0));
    tmds_enc e1 (.clk(pclk), .d(g), .c(2'b00),    .de(de), .q(q1));
    tmds_enc e2 (.clk(pclk), .d(r), .c(2'b00),    .de(de), .q(q2));

    wire [9:0] word [0:3];
    assign word[0] = q0; assign word[1] = q1; assign word[2] = q2;
    assign word[3] = 10'b0000011111;     // clock channel

    wire [3:0] ser;
    genvar k;
    generate for (k = 0; k < 4; k = k + 1) begin : ch
        OSER10 #(.GSREN("false"), .LSREN("true")) s (
            .Q(ser[k]),
            .D0(word[k][0]), .D1(word[k][1]), .D2(word[k][2]), .D3(word[k][3]), .D4(word[k][4]),
            .D5(word[k][5]), .D6(word[k][6]), .D7(word[k][7]), .D8(word[k][8]), .D9(word[k][9]),
            .PCLK(pclk), .FCLK(fclk), .RESET(rst));
    end endgenerate

    TLVDS_OBUF ob0 (.I(ser[0]), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    TLVDS_OBUF ob1 (.I(ser[1]), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    TLVDS_OBUF ob2 (.I(ser[2]), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
    TLVDS_OBUF obc (.I(ser[3]), .O(tmds_clk_p),  .OB(tmds_clk_n));
endmodule
`default_nettype wire
