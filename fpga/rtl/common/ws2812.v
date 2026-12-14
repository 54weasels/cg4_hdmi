`timescale 1ns/1ps
// ws2812.v - drive the Tang Nano 20K's on-board WS2812 RGB LED (FPGA pin 79) from 27 MHz.
// Sends one 24-bit GRB word, MSB first, then >280 us low (reset), repeatedly.
// Bit timing at 37 ns per clock: period 34 clk (1.26 us), '0' high 10 clk (0.37 us),
// '1' high 19 clk (0.70 us).
`default_nettype none
module ws2812 (
    input  wire        clk27,
    input  wire [23:0] grb,
    output reg         dout
);
    reg [5:0]  t = 0;                // clock within a bit
    reg [4:0]  bitn = 0;             // 0..23 data bits, 24 = reset gap
    reg [13:0] gap = 0;
    reg [23:0] sh = 0;
    always @(posedge clk27) begin
        if (bitn == 24) begin
            dout <= 1'b0;
            if (gap == 14'd9000) begin gap <= 0; bitn <= 0; t <= 0; sh <= grb; end
            else gap <= gap + 1'b1;
        end else begin
            dout <= (t < (sh[23] ? 6'd19 : 6'd10));
            if (t == 6'd33) begin
                t <= 0; sh <= {sh[22:0], 1'b0}; bitn <= bitn + 1'b1;
            end else t <= t + 1'b1;
        end
    end
endmodule
`default_nettype wire
