`timescale 1ns/1ps
// video.v - output timing for 4 jumper-selected modes, line fetch from SDRAM, scaling,
// pixel unpacking for the Bt458.
//
//  mode (MODE1:0)  output                          pclk       image placement
//   3  (11, open)  1152x900  @60  CVT-RB 1312x926  72.9 MHz   1:1
//   2  (10)        1280x1024 @50  CVT-RB 1440x1049 75.6 MHz  1:1 centred (64, 62)
//                  Bench (TMDS line rate per lane): 0.74-0.76 Gb/s clean; 0.86 no signal;
//                  0.92 shimmering; 1.08 no picture. Hence 1280x1024 at 50 Hz.
//   1  (01)        1920x1080 @30  CEA  2200x1125   74.25 MHz  x1.2 nearest, 1383x1080 centred
//   0  (00)        1920x1080 @30  CEA  2200x1125   74.25 MHz  1:1 centred (384, 90)
// The pixel clock itself comes from the TMDS PLL, which top.v sets per mode. `mode` must
// be stable while prst is low; it is sampled during prst.
//
// Frame-buffer layout (SDRAM word addresses, big-endian, as written by p4_bus):
//   colour  0x00000 + y*288   1 byte per pixel, pixel 0 = bits 31..24
//   overlay 0x40000 + y*36    1 bit per pixel,  pixel 0 = bit 31     (PLANES = 1 only)
//   enable  0x48000 + y*36
// Bt458 inputs (PLANES = 1, the CG4): P = colour, OL0 = enable, OL1 = enable & overlay.
// PLANES = 0 (the CG6): only the colour plane is fetched; OL comes from the card (ol_in, its
// hardware cursor), computed from src_x/src_y/src_in and registered once by the card.
//   The v1 trace has the two planes the other way round (OL0 = overlay). Sun software needs this
//   order: with the enable plane at all ones the console shows overlay colours 1/3 whatever the
//   colour plane holds, and clearing the enable plane (OpenWindows) hides the console entirely.
//   Bench, 3/60: with the traced order, the PROM console background showed the colour plane and
//   the console text stayed visible on top of OpenWindows.
//
// Scaling is a DDA: source coordinate += N/D per output pixel/line (N = D for 1:1).
// At the start of each output line, the next *distinct* source line is fetched into the
// other half of a ping-pong buffer: 360 words, about 6 us at 81 MHz.
`default_nettype none
module video #(
    parameter SIM = 0,                            // 1: short frames (vertical only) for simulation
    parameter INTY_CLKS  = 920,                   // V.INTY- width in pclk cycles (~12.4 us, see below)
    parameter PLANES     = 1                      // 1: colour + overlay + enable (CG4); 0: colour only
) (
    // ---------------- pixel clock domain
    input  wire        pclk,
    input  wire        prst,
    input  wire [1:0]  mode,
    output reg  [7:0]  p,                         // to bt458 (registered)
    output reg  [1:0]  ol,
    output reg         de,                        // Bt458 BLANK*: image area and EN.VIDEO
    output wire        hs_o,                      // aligned to bt458 output (3 more clocks)
    output wire        vs_o,
    output wire        de_o,                      // HDMI display window, aligned like hs_o/vs_o
    output reg         frame_tick,                // end of the image: Bt458 blink timebase
    output wire        vblank,                    // outside the image vertically (level)
    output wire [10:0] src_x,                     // source pixel of the current output pixel
    output wire [9:0]  src_y,                     //   (stage 0; the card registers ol_in from these)
    output wire        src_in,                    //   inside the 1152x900 image
    input  wire [1:0]  ol_in,                     // PLANES = 0: overlay inputs, one stage after src_*
    output reg         inty_n,                    // V.INTY-
    input  wire        en_video,                  // from p4_bus (other domain), blanks if 0

    // ---------------- system clock domain
    input  wire        clk,
    input  wire        rst,
    output reg         b_req,
    output reg  [18:0] b_addr,
    output reg  [5:0]  b_len,
    input  wire        b_start,
    input  wire        b_valid,
    input  wire [31:0] b_rdata,
    output reg         underrun,                  // sticky: a fetch was still running at the next request

    // ---------------- bench diagnostics (cg4_core debug registers, clk domain)
    input  wire         dbg_farm,                 // pulse: arm the fetch capture
    input  wire [9:0]   dbg_fline,
    input  wire [8:0]   dbg_fidx,
    output reg  [127:0] dbg_fcap,                 // 4 port-B words, the first in [127:96]
    output reg          dbg_fdone,
    input  wire         dbg_darm,                 // pulse: arm the display snoop
    input  wire [9:0]   dbg_dline,
    input  wire [8:0]   dbg_dcidx,
    input  wire [5:0]   dbg_dpidx,
    output reg  [127:0] dbg_dcol,                 // colour words dcidx..+3 as displayed (pclk regs,
    output reg  [31:0]  dbg_dovl,                 //   read only once dbg_ddone is set)
    output reg  [31:0]  dbg_dena,
    output wire         dbg_ddone
);
    localparam SRC_W = 1152;
    localparam CW = SRC_W / 4;                    // colour words per line (288)
    localparam PW = SRC_W / 32;                   // plane words per line (36)
    localparam LW = PLANES ? CW + 2 * PW : CW;    // words fetched per line

    // ================================================================ mode table (pclk)
    // x_end/y_end are the first position after the image; only equality compares are used
    reg [11:0] h_tot, h_act, hs_beg, hs_end, x_beg, x_end;
    reg [10:0] v_tot, v_act, vs_beg, vs_end, y_beg, y_end;
    reg        h_pol, v_pol;
    reg [3:0]  num, den;                          // source step per output step = num/den (<= 1)
    always @(posedge pclk) if (prst) begin
        case (mode)
        2'd3: begin   // 1152x900@60 CVT-RB
            h_tot <= 1312; h_act <= 1152; hs_beg <= 1152+48; hs_end <= 1152+48+32; h_pol <= 1;
            x_beg <= 0; x_end <= 1152; num <= 1; den <= 1;
            if (SIM) begin v_tot <= 12; v_act <= 8; vs_beg <= 9; vs_end <= 11; y_beg <= 0; y_end <= 8; end
            else     begin v_tot <= 926; v_act <= 900; vs_beg <= 903; vs_end <= 910; y_beg <= 0; y_end <= 900; end
            v_pol <= 0;
        end
        2'd2: begin   // 1280x1024@50 CVT-RB (1440x1049, 75.6 MHz), centred
            h_tot <= 1440; h_act <= 1280; hs_beg <= 1280+48; hs_end <= 1280+48+32; h_pol <= 1;
            x_beg <= 64; x_end <= 64+1152; num <= 1; den <= 1;
            if (SIM) begin v_tot <= 16; v_act <= 12; vs_beg <= 13; vs_end <= 15; y_beg <= 2; y_end <= 10; end
            else     begin v_tot <= 1049; v_act <= 1024; vs_beg <= 1027; vs_end <= 1034; y_beg <= 62; y_end <= 962; end
            v_pol <= 0;
        end
        2'd1: begin   // 1080p30, x1.2
            h_tot <= 2200; h_act <= 1920; hs_beg <= 1920+88; hs_end <= 1920+88+44; h_pol <= 1;
            x_beg <= 268; x_end <= 268+1383; num <= 5; den <= 6;
            if (SIM) begin v_tot <= 14; v_act <= 10; vs_beg <= 11; vs_end <= 13; y_beg <= 0; y_end <= 10; end
            else     begin v_tot <= 1125; v_act <= 1080; vs_beg <= 1084; vs_end <= 1089; y_beg <= 0; y_end <= 1080; end
            v_pol <= 1;
        end
        default: begin // 1080p30, 1:1 centred
            h_tot <= 2200; h_act <= 1920; hs_beg <= 1920+88; hs_end <= 1920+88+44; h_pol <= 1;
            x_beg <= 384; x_end <= 384+1152; num <= 1; den <= 1;
            if (SIM) begin v_tot <= 16; v_act <= 12; vs_beg <= 13; vs_end <= 15; y_beg <= 2; y_end <= 10; end
            else     begin v_tot <= 1125; v_act <= 1080; vs_beg <= 1084; vs_end <= 1089; y_beg <= 90; y_end <= 990; end
            v_pol <= 1;
        end
        endcase
    end

    // ================================================================ timing (pclk)
    // Every boundary becomes "counter == target - 1" (mod total), precomputed from the mode
    // table, so the per-pixel logic is equality compares only (timing at 108 MHz).
    function [11:0] hprev(input [11:0] t, input [11:0] tot);   // t-1 mod tot
        hprev = (t == 0) ? tot - 1'b1 : t - 1'b1;
    endfunction
    function [10:0] vprev(input [10:0] t, input [10:0] tot);
        vprev = (t == 0) ? tot - 1'b1 : t - 1'b1;
    endfunction
    function [10:0] vprev2(input [10:0] t, input [10:0] tot);  // t-2 mod tot
        vprev2 = (t >= 2) ? t - 2'd2 : t + tot - 2'd2;
    endfunction
    reg [11:0] c_hlast, c_hact, c_hsb, c_hse, c_xb, c_xe;
    reg [10:0] c_vlast, c_vact, c_vsb, c_vse, c_yb, c_ye, c_yb2, c_ye2;
    always @(posedge pclk) begin
        c_hlast <= h_tot - 1'b1;            c_vlast <= v_tot - 1'b1;
        c_hact  <= h_act - 1'b1;            c_vact  <= v_act - 1'b1;
        c_hsb   <= hprev(hs_beg, h_tot);    c_vsb   <= vprev(vs_beg, v_tot);
        c_hse   <= hprev(hs_end, h_tot);    c_vse   <= vprev(vs_end, v_tot);
        c_xb    <= hprev(x_beg, h_tot);     c_yb    <= vprev(y_beg, v_tot);
        c_xe    <= hprev(x_end, h_tot);     c_ye    <= vprev(y_end, v_tot);
        c_yb2   <= vprev2(y_beg, v_tot);    c_ye2   <= vprev2(y_end, v_tot);
    end

    reg [11:0] hc;
    reg [10:0] vc;
    reg        h_last;                            // registered: hc == c_hlast
    always @(posedge pclk) begin
        if (prst) begin hc <= 0; vc <= 0; h_last <= 1'b0; end
        else begin
            hc     <= h_last ? 12'd0 : hc + 1'b1;
            h_last <= (hc == c_hlast - 1'b1);      // c_hlast is static, so this is a constant
            if (h_last) vc <= (vc == c_vlast) ? 11'd0 : vc + 1'b1;
        end
    end

    // flags for the current pixel: set/cleared when the counter is one before the boundary
    reg act_h, act_v, hs, vs, win_h, win_v;
    always @(posedge pclk) begin
        if (prst) begin act_h <= 1; act_v <= 1; hs <= 0; vs <= 0; win_h <= 0; win_v <= 0; end
        else begin
            if (h_last) act_h <= 1'b1; else if (hc == c_hact) act_h <= 1'b0;
            if (hc == c_hsb) hs <= 1'b1; else if (hc == c_hse) hs <= 1'b0;
            if (hc == c_xb) win_h <= 1'b1; else if (hc == c_xe) win_h <= 1'b0;
            if (h_last) begin
                if (vc == c_vlast) act_v <= 1'b1; else if (vc == c_vact) act_v <= 1'b0;
                if (vc == c_vsb) vs <= 1'b1; else if (vc == c_vse) vs <= 1'b0;
                if (vc == c_yb) win_v <= 1'b1; else if (vc == c_ye) win_v <= 1'b0;
            end
        end
    end
    wire act = act_h & act_v;
    assign vblank = ~win_v;

    // vertical DDA, run on the last pixel of line vc: cur_sy becomes the source line of the
    // line about to start (vc+1), nxt_sy that of the one after (vc+2). When that source
    // differs, it is fetched now (one whole line ahead) into buffer half nxt_sy[0].
    reg [9:0]  cur_sy, nxt_sy;
    reg [3:0]  acc_v;                             // < den; acc + num fits in 4 bits
    reg        nxt_in;                            // line vc+2 is inside the image
    reg [9:0]  req_line;
    reg        req_tgl;
    always @(posedge pclk) begin
        if (prst) begin req_tgl <= 1'b0; nxt_in <= 1'b0; cur_sy <= 0; nxt_sy <= 0; acc_v <= 0; end
        else if (h_last) begin
            cur_sy <= nxt_sy;
            if (vc == c_yb2) begin
                nxt_sy <= 0; acc_v <= 0; nxt_in <= 1'b1;
                req_line <= 0; req_tgl <= ~req_tgl;
            end else if (nxt_in && vc != c_ye2) begin
                if (acc_v + num >= den) begin
                    acc_v  <= acc_v + num - den;
                    nxt_sy <= nxt_sy + 1'b1;
                    req_line <= nxt_sy + 1'b1; req_tgl <= ~req_tgl;
                end else
                    acc_v <= acc_v + num;
            end else
                nxt_in <= 1'b0;
        end
    end

    // horizontal DDA: sx = source pixel of the current output pixel
    reg [10:0] sx;
    reg [3:0]  acc_h;
    always @(posedge pclk) begin
        if (hc == c_xb) begin sx <= 0; acc_h <= 0; end
        else if (acc_h + num >= den) begin sx <= sx + 1'b1; acc_h <= acc_h + num - den; end
        else acc_h <= acc_h + num;
    end
    assign src_x  = sx;
    assign src_y  = cur_sy;
    assign src_in = win_h & win_v;

    // end of image: V.INTY- and the Bt458 blink timebase.
    // Original (U1001/U1004 decoded): V.CLK = pixel clock / 16, line = 94 V.CLK (1504 px), frame
    // 937 lines (1152x900 at 66 Hz, 92.94 MHz). V.INTY- := SCEN & VRES, i.e. low for the active
    // part (72 V.CLK = 1152 px = 12.4 us) of the last displayed line, once per frame. Here the
    // pulse starts at the line after the image and lasts INTY_CLKS pclk (~12.4 us in every mode).
    reg [9:0] inty_cnt;
    always @(posedge pclk) begin
        frame_tick <= 1'b0;
        if (prst) begin inty_n <= 1'b1; inty_cnt <= 0; end
        else if (hc == 0 && vc == y_end) begin
            frame_tick <= 1'b1; inty_n <= 1'b0; inty_cnt <= INTY_CLKS - 1;
        end else if (inty_cnt != 0) inty_cnt <= inty_cnt - 1'b1;
        else inty_n <= 1'b1;
    end

    reg [1:0] env_s;
    always @(posedge pclk) env_s <= {env_s[0], en_video};

    // line buffers: written in clk domain, read in pclk domain, indexed by source-line parity
    reg [31:0] cbuf [0:1023];                     // {parity, word[8:0]}
    reg [31:0] obuf [0:127];                      // {parity, word[5:0]}
    reg [31:0] ebuf [0:127];

    // stage 0 -> 1: buffer read
    reg [31:0] cw_q, ow_q, ew_q;
    reg [4:0]  x1;
    reg        img1, act1, hs1, vs1;
    always @(posedge pclk) begin
        cw_q <= cbuf[{cur_sy[0], sx[10:2]}];
        ow_q <= obuf[{cur_sy[0], sx[10:5]}];
        ew_q <= ebuf[{cur_sy[0], sx[10:5]}];
        x1   <= sx[4:0];
        img1 <= win_h & win_v & env_s[1];
        act1 <= act;
        hs1  <= hs ^ ~h_pol;
        vs1  <= vs ^ ~v_pol;
    end
    // stage 1 -> 2: unpack
    always @(posedge pclk) begin
        case (x1[1:0])
            2'd0: p <= cw_q[31:24];
            2'd1: p <= cw_q[23:16];
            2'd2: p <= cw_q[15:8];
            2'd3: p <= cw_q[7:0];
        endcase
        ol <= PLANES ? {ow_q[31 - x1] & ew_q[31 - x1], ew_q[31 - x1]} : ol_in;
        de <= img1;
    end
    // HDMI syncs and window: 1 stage above + 1 + 3 in bt458
    reg [3:0] hs_d, vs_d, de_d;
    always @(posedge pclk) begin
        hs_d <= {hs_d[2:0], hs1}; vs_d <= {vs_d[2:0], vs1}; de_d <= {de_d[2:0], act1};
    end
    assign hs_o = hs_d[3];
    assign vs_o = vs_d[3];
    assign de_o = de_d[3];

    // ================================================================ system domain: line fetch
    reg [2:0]  tgl_s;
    reg [9:0]  line;
    reg        busy;
    reg [8:0]  wptr;                              // next word to store
    always @(posedge clk) tgl_s <= {tgl_s[1:0], req_tgl};
    wire new_line = tgl_s[2] ^ tgl_s[1];

    // Incremental burst generator: running address and words left in the current segment
    // (colour, overlay, enable). The burst length is registered; after each accepted burst
    // there are 2 settle clocks before the next request.
    reg [1:0]  seg;
    reg [18:0] addr;
    reg [8:0]  left;
    reg [5:0]  chunk;
    reg [1:0]  hold;
    reg        done;                              // all requests issued
    wire [8:0] row_left = 9'd256 - addr[7:0];
    always @(posedge clk) begin
        if (left < row_left) chunk <= (left < 32) ? left[5:0] : 6'd32;
        else                 chunk <= (row_left < 32) ? row_left[5:0] : 6'd32;
    end

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; b_req <= 1'b0; wptr <= 0; underrun <= 1'b0; done <= 1'b1;
        end else begin
            if (new_line) begin
                if (busy) underrun <= 1'b1;
                line <= req_line;                 // stable for at least a line in pclk domain
                busy <= 1'b1; wptr <= 0; done <= 1'b0;
                seg  <= 0;
                addr <= {req_line, 8'd0} + {req_line, 5'd0};          // line * 288
                left <= CW;
                hold <= 2'd3;
                b_req <= 1'b0;
            end else if (busy) begin
                if (hold != 0) hold <= hold - 1'b1;
                b_req  <= !done && hold == 0 && !b_start;
                b_len  <= chunk;
                b_addr <= addr;
                if (b_start) begin
                    hold <= 2'd2;
                    if (left == b_len) begin       // segment finished
                        seg <= seg + 1'b1;
                        if (!PLANES)       done <= 1'b1;
                        else if (seg == 0) begin addr <= 19'h40000 + {line, 5'd0} + {line, 2'd0}; left <= PW; end  // line * 36
                        else if (seg == 1) begin addr <= 19'h48000 + {line, 5'd0} + {line, 2'd0}; left <= PW; end
                        else done <= 1'b1;
                    end else begin
                        addr <= addr + b_len;
                        left <= left - b_len;
                    end
                end
                if (b_valid) begin
                    wptr <= wptr + 1'b1;
                    if (wptr == LW - 1) busy <= 1'b0;
                end
            end
        end
    end
    // buffer writes (separate blocks so they infer as RAM write ports)
    wire [8:0] wo = wptr - CW;
    wire [8:0] we = wptr - (CW + PW);
    wire wen_c = b_valid && wptr < CW;
    wire wen_o = b_valid && wptr >= CW && wptr < CW + PW;
    wire wen_e = b_valid && wptr >= CW + PW;
    always @(posedge clk) if (wen_c) cbuf[{line[0], wptr[8:0]}] <= b_rdata;
    always @(posedge clk) if (wen_o) obuf[{line[0], wo[5:0]}] <= b_rdata;
    always @(posedge clk) if (wen_e) ebuf[{line[0], we[5:0]}] <= b_rdata;

    // ================================================================ bench diagnostics
    // Fetch capture (clk): after dbg_farm, in the next fetch of source line dbg_fline, the 4
    // port-B words from slot dbg_fidx (0..356), exactly as the SDRAM controller delivered them.
    reg [1:0] fc_n;
    reg       fc_on;
    always @(posedge clk) begin
        if (rst) begin fc_on <= 1'b0; dbg_fdone <= 1'b0; end
        else if (dbg_farm) begin fc_on <= 1'b1; fc_n <= 0; dbg_fdone <= 1'b0; end
        else if (fc_on && busy && b_valid && line == dbg_fline && (fc_n != 0 || wptr == dbg_fidx)) begin
            dbg_fcap <= {dbg_fcap[95:0], b_rdata};
            fc_n <= fc_n + 1'b1;
            if (fc_n == 2'd3) begin fc_on <= 1'b0; dbg_fdone <= 1'b1; end
        end
    end

    // Display snoop (pclk): after dbg_darm, on the next output line showing source line
    // dbg_dline, the line-buffer words the display read for colour words dcidx..dcidx+3 and
    // plane word dpidx. Each arm steps a Gray-coded count across to pclk; done means the
    // snoop has served the latest count, however many arms came (the host writes in halves).
    // The selects are static by the time the count arrives.
    reg [2:0] ds_n = 3'd0;                        // clk: arms, binary
    reg [2:0] ds_g = 3'd0;                        //      and Gray
    always @(posedge clk) if (dbg_darm) begin ds_n <= ds_n + 1'b1; ds_g <= (ds_n + 1'b1) ^ ((ds_n + 1'b1) >> 1); end
    reg [2:0] ds_s1 = 3'd0, ds_s2 = 3'd0, ds_s3 = 3'd0;   // pclk
    reg [2:0] ds_ack = 3'd0;
    reg       ds_on = 1'b0, ds_seen = 1'b0;
    reg [8:0] s_c1;                               // stage-1 copies of the read addresses
    reg [5:0] s_p1;
    reg       s_in1;
    always @(posedge pclk) begin
        s_c1 <= sx[10:2]; s_p1 <= sx[10:5]; s_in1 <= win_h & win_v;
        ds_s1 <= ds_g; ds_s2 <= ds_s1; ds_s3 <= ds_s2;
        if (ds_s3 != ds_s2) begin ds_on <= 1'b1; ds_seen <= 1'b0; end
        else if (ds_on) begin
            if (s_in1 && cur_sy == dbg_dline) begin
                ds_seen <= 1'b1;
                if (s_c1 == dbg_dcidx)         dbg_dcol[127:96] <= cw_q;
                if (s_c1 == dbg_dcidx + 9'd1)  dbg_dcol[95:64]  <= cw_q;
                if (s_c1 == dbg_dcidx + 9'd2)  dbg_dcol[63:32]  <= cw_q;
                if (s_c1 == dbg_dcidx + 9'd3)  dbg_dcol[31:0]   <= cw_q;
                if (s_p1 == dbg_dpidx) begin dbg_dovl <= ow_q; dbg_dena <= ew_q; end
            end
            if (h_last && ds_seen) begin ds_on <= 1'b0; ds_ack <= ds_s3; end
        end
    end
    reg [2:0] dk_s1 = 3'd0, dk_s2 = 3'd0;         // clk
    always @(posedge clk) begin dk_s1 <= ds_ack; dk_s2 <= dk_s1; end
    assign dbg_ddone = dk_s2 == ds_g;
endmodule
`default_nettype wire
