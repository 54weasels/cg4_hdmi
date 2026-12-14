`timescale 1ns/1ps
// cg6_cursor.v - the THC's 32x32 two-plane cursor, overlaid on the colour plane (pixel clock).
//
// Where a pixel's plane A or B bit is set, the Bt458 shows overlay colour B*2 + A (OL1 = B,
// OL0 = A; the kernel's cg6_reset enables the DAC's overlay inputs for it). The mapping of A
// and B onto OL0/OL1 is inferred from the kernel loading A = mask and B = mask & image.
// The cursor's top-left pixel is at cur_xy (x 31:16, y 15:0, signed source coordinates).
// The planes are written in the system clock domain and read here once a line.
`default_nettype none
module cg6_cursor (
    input  wire        clk,
    input  wire        we,
    input  wire [5:0]  wa,                  // 0-31 plane A rows, 32-63 plane B rows
    input  wire [31:0] wd,
    input  wire [31:0] xy,                  // clk domain, quasi-static

    input  wire        pclk,
    input  wire [10:0] sx,                  // video.v src_x / src_y / src_in (stage 0)
    input  wire [9:0]  sy,
    input  wire        sin,
    output reg  [1:0]  ol                   // to video.v ol_in (stage 1)
);
    reg [31:0] pa [0:31];
    reg [31:0] pb [0:31];
    always @(posedge clk) if (we && !wa[5]) pa[wa[4:0]] <= wd;
    always @(posedge clk) if (we &&  wa[5]) pb[wa[4:0]] <= wd;

    reg [31:0] xy_s1, xy_s2;
    always @(posedge pclk) begin xy_s1 <= xy; xy_s2 <= xy_s1; end
    wire [15:0] dx = {5'h0, sx} - xy_s2[31:16];
    wire [15:0] dy = {6'h0, sy} - xy_s2[15:0];

    // the row of the current line: dy changes once a line, long before the image starts
    reg [31:0] ra, rb;
    reg        rin;
    always @(posedge pclk) begin
        ra  <= pa[dy[4:0]];
        rb  <= pb[dy[4:0]];
        rin <= (dy[15:5] == 11'h0);
    end
    always @(posedge pclk)
        ol <= (sin && rin && dx[15:5] == 11'h0) ? {rb[~dx[4:0]], ra[~dx[4:0]]} : 2'b00;
endmodule
`default_nettype wire
