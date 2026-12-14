`timescale 1ns/1ps
// cg6_thc.v - FHC (+0x300000) and THC (+0x301000): configuration, video control, vertical
// retrace interrupt, hardware cursor registers.
//
// FHC config (cg6fbc.h FHC_CONFIG_*): 31:24 the frame-buffer ID, 23:20 the FBC revision, both
// read-only (SunOS's p4probe writes the register back with bits 30:24 inverted and expects the
// ID unchanged); 19:0 stored. The kernel and the PROM write 0x10BBB to a revision-1 FBC, which
// is what the 3/60 PROM 3.0.1 writes unconditionally, so 1 is the default revision.
// libpixrect switches on its FBC0 workarounds only for revision 0.
//
// THC (cg6thc.h): 0x800-0x814 video timing, stored (the board makes its own HDMI timing);
// 0x818 HCMISC; 0x8FC cursor position x 31:16, y 15:0 (top left; an SBus GX keeps the sign
// and bits 10:0 of each and reads them sign-extended); 0x900-0x97C cursor
// plane A, 0x980-0x9FC plane B, 32 rows of 32 bits, MSB leftmost. The kernel loads A = mask,
// B = mask & image (cgsix.c cg6_setcurshape).
// HCMISC: 19:16 THC revision; 12 reset; 10 video on; 9 sync, 8 vsync (status, read-only);
// 7 sync enable; 6 cursor resolution; 5 interrupt enable; 4 interrupt pending (set when a
// vertical blank begins, cleared by writing 1); 3:0 stored.
// The PROM waits for 15 vsyncs on bit 8 with no timeout, so it follows the board's raster.
// V.INTY- = enable AND pending.
`default_nettype none
module cg6_thc #(
    parameter [7:0] FB_ID   = 8'h60,          // 1152x900
    parameter [3:0] FHC_REV = 4'd1,
    parameter [3:0] THC_REV = 4'd0
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        rq,
    input  wire        we,
    input  wire        thc,                   // 0: FHC page (+0x300000), 1: THC (+0x301000)
    input  wire [11:2] off,
    input  wire [31:0] wd,
    output reg         ack,
    output reg         hit,
    output reg  [31:0] rd,

    input  wire        vblank_p,              // pclk domain, level
    output reg         vb_rise,               // clk: a vertical blank began

    output wire [31:0] fhc,
    output wire        video_on,
    output reg         cur_we,                // cursor plane write: row cur_wa (0-31 A, 32-63 B)
    output reg  [5:0]  cur_wa,
    output reg  [31:0] cur_wd,
    output reg  [31:0] cur_xy,
    output wire        inty_n
);
    reg [19:0] fhc_lo;
    assign fhc = {FB_ID, FHC_REV, fhc_lo};

    reg  m_reset, m_video, m_syncen, m_curres, m_inten, m_pend;
    reg  [3:0] m_cyc;
    reg  [2:0] vb_s;
    always @(posedge clk) vb_s <= {vb_s[1:0], vblank_p};
    wire vb = vb_s[2];
    assign video_on = m_video & ~m_reset;
    assign inty_n   = ~(m_inten & m_pend);
    wire [31:0] misc_v = {12'h0, THC_REV, 3'b000, m_reset, 1'b0, m_video, vb, vb,
                          m_syncen, m_curres, m_inten, m_pend, m_cyc};

    always @(posedge clk) begin
        ack <= 1'b0; cur_we <= 1'b0;
        vb_rise <= vb_s[1] & ~vb_s[2];
        if (vb_s[1] & ~vb_s[2]) m_pend <= 1'b1;
        if (rst) begin
            fhc_lo <= 20'h0; cur_xy <= 32'hFFE0FFE0;
            m_reset <= 1'b0; m_video <= 1'b0; m_syncen <= 1'b0; m_curres <= 1'b0;
            m_inten <= 1'b0; m_pend <= 1'b0; m_cyc <= 4'h0;
        end else if (rq) begin
            ack <= 1'b1;
            hit <= 1'b0;
            if (!thc) begin
                if (off == 10'h000) begin
                    hit <= 1'b1; rd <= fhc;
                    if (we) fhc_lo <= wd[19:0];
                end
            end else begin
                if (off == 10'h206) begin                     // 0x818 HCMISC
                    hit <= 1'b1; rd <= misc_v;
                    if (we) begin
                        m_reset <= wd[12]; m_video <= wd[10]; m_syncen <= wd[7];
                        m_curres <= wd[6]; m_inten <= wd[5]; m_cyc <= wd[3:0];
                        if (wd[4]) m_pend <= 1'b0;
                    end
                end
                if (off == 10'h23F) begin                     // 0x8FC: sign + 11 bits each
                    hit <= 1'b1; rd <= cur_xy;
                    if (we) cur_xy <= {{5{wd[31]}}, wd[26:16], {5{wd[15]}}, wd[10:0]};
                end
                if (we && off[11:8] == 4'b1001) begin         // 0x900-0x9FC
                    cur_we <= 1'b1; cur_wa <= off[7:2]; cur_wd <= wd;
                end
            end
        end
    end
endmodule
`default_nettype wire
