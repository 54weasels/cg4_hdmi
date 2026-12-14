`timescale 1ns/1ps
// cg6_engine.v - the FBC's drawing engine: points, lines, rectangles, 3/4-vertex polygons,
// blits and font rows, through the raster-op unit, into the colour frame buffer in SDRAM.
//
// Frame buffer: SDRAM word y*288 + x/4, pixel x&3 = 0 in bits 31:24 (as video.v reads it).
//
// Every primitive becomes spans (one row, x from xl to xr) and every span words of 4 pixels:
//   - clip: the clip window (inclusive) and the frame buffer (0..1151, 0..1023);
//   - the pixel mask: pixel x is written only if PIXELMASK bit 31-(x&31) is set;
//   - s, the raster op's source: the pattern (bit 15-((x+alignx)&15) of row (y+aligny)&15),
//     a font word (colour1: bit 31 at x0; colour8: a byte a pixel), or the blit's source;
//   - per plane i, the result is RASTEROP bit f*8+b*4+s*2+d (f, b: FCOLOR/BCOLOR bit i),
//     and planes outside the plane mask keep d;
//   - the destination is read only when a written plane depends on d.
// Pick mode writes nothing and reports a pixel that passed every test (pick_hit).
//
// Points, lines, triangles, quadrilaterals and rectangles are all the quadrilateral of the
// FBC's four vertex slots, as the GX draws them (measured, docs/cg6.md "What gets drawn"):
//   - overlapping (RASTEROP polygon field not 2): each row from the leftmost to the rightmost
//     pixel of the four edges drawn as GX lines (the nearest pixel, an exact half to the larger
//     coordinate), rows ymin..ymax: a point is its pixel, a line its pixels;
//   - non-overlapping: the pixel centres inside, rows ymin..ymax-1, x from ceil(left crossing)
//     to ceil(right crossing)-1: a point or line has no area and draws nothing.
// Blits read each source row into a line buffer, then write the destination row, rows
// bottom-up when the destination is lower, so overlapping copies are right.
//
// The engine copies every attribute when it takes a command (cmd_take), so the registers may
// change while it runs.
`default_nettype none
module cg6_engine (
    input  wire        clk,
    input  wire        rst,

    input  wire        cmd_pend,
    output reg         cmd_take,
    input  wire [2:0]  cmd_kind,
    input  wire [2:0]  cmd_n,
    input  wire [63:0] cmd_vx,
    input  wire [63:0] cmd_vy,
    input  wire [31:0] cmd_fw,

    input  wire [15:0] a_rop,
    input  wire [7:0]  a_fcolor,
    input  wire [7:0]  a_bcolor,
    input  wire [7:0]  a_pmask,
    input  wire [31:0] a_pixmask,
    input  wire [1:0]  a_patt,
    input  wire        a_nonovl,
    input  wire [255:0] a_pattern,
    input  wire [3:0]  a_ax,
    input  wire [3:0]  a_ay,
    input  wire [15:0] a_cminx,
    input  wire [15:0] a_cminy,
    input  wire [15:0] a_cmaxx,
    input  wire [15:0] a_cmaxy,
    input  wire [1:0]  a_data,
    input  wire        a_pick,

    output wire        busy,
    output reg         pick_hit,

    // SDRAM (through cg6_core's arbiter): strobe, fields held until m_ack
    output reg         m_req,
    output reg         m_we,
    output reg  [18:0] m_addr,
    output reg  [31:0] m_wdata,
    output reg  [3:0]  m_be,
    input  wire        m_ack,
    input  wire [31:0] m_rdata
);
    localparam K_POINT = 3'd0, K_LINE = 3'd1, K_POLY = 3'd2, K_RECT = 3'd3,
               K_BLIT  = 3'd4, K_FONT = 3'd5;
    localparam SRC_PAT = 2'd0, SRC_F1 = 2'd1, SRC_F8 = 2'd2, SRC_BLIT = 2'd3;

    // ================================================================ attribute copy
    reg [31:0]  t_rop;                     // per plane i: the rop nibble for its f, b at [4i+3:4i]
    reg [7:0]   s_pm;
    reg [31:0]  s_pixmask;
    reg [1:0]   s_patt;
    reg         s_nonovl, s_pick, s_needd;
    reg [255:0] s_pattern;
    reg [3:0]   s_ax, s_ay;
    reg signed [15:0] s_cminx, s_cminy, s_cmaxx, s_cmaxy;
    reg [1:0]   s_data;
    reg [2:0]   c_kind, c_n;
    reg signed [15:0] vx [0:3];
    reg signed [15:0] vy [0:3];
    reg [31:0]  c_fw;

    wire [31:0] t_new;
    wire [7:0]  dep;                       // plane i's result depends on d
    genvar gi;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_rop
        assign t_new[4*gi +: 4] = a_rop[{a_fcolor[gi], a_bcolor[gi], 2'b00} +: 4];
        assign dep[gi] = (t_new[4*gi] != t_new[4*gi+1]) || (t_new[4*gi+2] != t_new[4*gi+3]);
    end endgenerate

    // ================================================================ span unit
    reg         sp_go, sp_done;
    reg signed [17:0] sp_y, sp_xl, sp_xr, sp_sy, sp_dlt;
    reg [1:0]   sp_src;

    localparam SP_IDLE = 4'd0, SP_CLIP = 4'd1, SP_RS = 4'd2, SP_RSW = 4'd3, SP_LB0 = 4'd4,
               SP_LB1 = 4'd5, SP_LB2 = 4'd6, SP_LBW = 4'd7, SP_CALC = 4'd8, SP_DR = 4'd9,
               SP_W = 4'd10, SP_WW = 4'd11, SP_NEXT = 4'd12, SP_DONE = 4'd13, SP_CLIP2 = 4'd14;
    reg [3:0]   ss;
    reg signed [17:0] y, xl, xr, sy, dlt;
    reg [1:0]   src;
    reg [8:0]   wl, wr, wx;
    reg [1:0]   fl, fr;
    reg [18:0]  rowbase, srcbase;
    reg [15:0]  prow;
    reg signed [15:0] sw, swr;
    reg [31:0]  lo, dreg, sreg;
    reg [3:0]   mreg;
    reg signed [17:0] cxl, cxr;            // the span clipped (SP_CLIP -> SP_CLIP2)
    reg         yin;
    reg [4:0]   fsa;                       // font: (4*wx - x0) mod 32, the word's rotation

    // blit line buffer: source words of one row, indexed by source word mod 512
    reg [31:0]  lb [0:511];
    reg [31:0]  lb_q;
    wire signed [15:0] dw = dlt[17:2];
    wire [8:0]  lb_ra = wx + dw[8:0] + 9'd1;
    always @(posedge clk) lb_q <= lb[lb_ra];
    always @(posedge clk) if (ss == SP_RSW && m_ack) lb[sw[8:0]] <= m_rdata;

    // clip of the incoming span (SP_CLIP)
    wire signed [17:0] cminx = s_cminx, cmaxx = s_cmaxx, cminy = s_cminy, cmaxy = s_cmaxy;
    wire signed [17:0] xl_c0 = (xl > cminx) ? xl : cminx;
    wire signed [17:0] xl_c  = (xl_c0 > 0) ? xl_c0 : 18'sd0;
    wire signed [17:0] xr_c0 = (xr < cmaxx) ? xr : cmaxx;
    wire signed [17:0] xr_c  = (xr_c0 < 18'sd1151) ? xr_c0 : 18'sd1151;
    wire        y_in  = y >= cminy && y <= cmaxy && y >= 0 && y <= 18'sd1023;
    wire [3:0]  prow_i = y[3:0] + s_ay;
    wire signed [17:0] sxl = cxl + dlt, sxr = cxr + dlt;

    // per-word source and mask (SP_CALC)
    wire [3:0]  pbase = {wx[1:0], 2'b00} + s_ax;
    wire [31:0] prot2 = {prow, prow} << pbase;
    wire [3:0]  pat4 = (s_patt == 2'd1) ? 4'h0 : (s_patt == 2'd3) ? prot2[31:28] : 4'hF;
    // a font row runs x0..x1 and repeats its word: pixel x0+k takes bit 31-(k mod 32)
    // (colour1) or byte k mod 4 (colour8) (measured: all 800 font tests)
    wire [63:0] fsh = {c_fw, c_fw} << fsa;
    wire [63:0] fsh8 = {c_fw, c_fw} << {fsa[1:0], 3'b000};
    wire [63:0] fun = {lo, lb_q} << {dlt[1:0], 3'b000};
    wire [3:0]  s1 = (src == SRC_F1) ? fsh[63:60] : pat4;
    wire [31:0] s_word = (src == SRC_F8)   ? fsh8[63:32] :
                         (src == SRC_BLIT) ? fun[63:32] :
                         {{8{s1[3]}}, {8{s1[2]}}, {8{s1[1]}}, {8{s1[0]}}};
    wire [3:0]  m_pix  = s_pixmask[{~wx[2:0], 2'b00} +: 4];
    wire [3:0]  m_span;
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_span   // m_span[3-gi] = pixel gi
        assign m_span[3 - gi] = (wx != wl || gi >= fl) && (wx != wr || gi <= fr);
    end endgenerate
    wire [3:0]  m_word = m_span & m_pix;

    // raster op (SP_W)
    wire [31:0] rop_out;
    genvar gl;
    generate for (gl = 0; gl < 4; gl = gl + 1) begin : g_lane
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_plane
            wire sb = sreg[8*gl + gi], db = dreg[8*gl + gi];
            assign rop_out[8*gl + gi] = s_pm[gi] ? t_rop[4*gi + {sb, db}] : db;
        end
    end endgenerate

    always @(posedge clk) begin
        sp_done  <= 1'b0;
        pick_hit <= 1'b0;
        m_req    <= 1'b0;
        if (rst) ss <= SP_IDLE;
        else case (ss)
        SP_IDLE: if (sp_go) begin
            y <= sp_y; xl <= sp_xl; xr <= sp_xr; sy <= sp_sy; dlt <= sp_dlt; src <= sp_src;
            ss <= SP_CLIP;
        end
        SP_CLIP: begin
            cxl <= xl_c; cxr <= xr_c; yin <= y_in;
            rowbase <= {y[9:0], 8'h00} + {y[9:0], 5'h00};
            srcbase <= {sy[10:0], 8'h00} + {sy[10:0], 5'h00};
            prow <= s_pattern[(7 - prow_i[3:1]) * 32 + (prow_i[0] ? 0 : 16) +: 16];
            ss <= SP_CLIP2;
        end
        SP_CLIP2: begin
            wl <= cxl[10:2]; wr <= cxr[10:2]; fl <= cxl[1:0]; fr <= cxr[1:0];
            wx <= cxl[10:2];
            fsa <= {cxl[4:2], 2'b00} - vx[0][4:0];
            sw <= sxl[17:2]; swr <= sxr[17:2];
            if (!yin || cxl > cxr) ss <= SP_DONE;
            else if (src == SRC_BLIT) ss <= SP_RS;
            else ss <= SP_CALC;
        end
        SP_RS: begin
            m_req <= 1'b1; m_we <= 1'b0; m_addr <= srcbase + {{3{sw[15]}}, sw}; m_be <= 4'hF;
            ss <= SP_RSW;
        end
        SP_RSW: if (m_ack) begin
            if (sw == swr) ss <= SP_LB0;
            else begin sw <= sw + 1'b1; ss <= SP_RS; end
        end
        SP_LB0: begin wx <= wl - 1'b1; ss <= SP_LB1; end    // lb_q <- lb[wl + dw]
        SP_LB1: ss <= SP_LB2;
        SP_LB2: begin lo <= lb_q; wx <= wl; ss <= SP_LBW; end
        SP_LBW: ss <= SP_CALC;                              // lb_q <- lb[wx + dw + 1]
        SP_CALC: begin
            sreg <= s_word; mreg <= m_word;
            if (m_word == 4'h0) ss <= SP_NEXT;
            else if (s_pick) begin pick_hit <= 1'b1; ss <= SP_NEXT; end
            else if (s_needd) begin
                m_req <= 1'b1; m_we <= 1'b0; m_addr <= rowbase + wx; m_be <= 4'hF;
                ss <= SP_DR;
            end else begin dreg <= 32'h0; ss <= SP_W; end
        end
        SP_DR: if (m_ack) begin dreg <= m_rdata; ss <= SP_W; end
        SP_W: begin
            m_req <= 1'b1; m_we <= 1'b1; m_addr <= rowbase + wx; m_be <= mreg; m_wdata <= rop_out;
            ss <= SP_WW;
        end
        SP_WW: if (m_ack) ss <= SP_NEXT;
        SP_NEXT: begin
            if (wx == wr) ss <= SP_DONE;
            else begin
                wx <= wx + 1'b1; fsa <= fsa + 5'd4;
                if (src == SRC_BLIT) begin lo <= lb_q; ss <= SP_LBW; end
                else ss <= SP_CALC;
            end
        end
        default: begin sp_done <= 1'b1; ss <= SP_IDLE; end  // SP_DONE
        endcase
    end

    // ================================================================ quadrilateral edges
    // Edge k runs from slot k to slot k+1. From its top end (xt, yt), dx = xb - xt and
    // dy = yb - yt >= 0, it keeps X at half rows as q + r/D (D = 2dy, 0 <= r < D) and steps
    // dx/D each half row: q += dq (+1 on a carry), r += dr (-D). Its state is loaded with
    // X(yt - 1/2) on its first row. Row y, from X(y-1/2) = q0 + r0/D, X(y) = q1 + r1/D and
    // X(y+1/2) = q2 + r2/D:
    //   - y-major (|dx| < dy): the pixel q1 + (r1 >= dy);
    //   - x-major: dx >= 0 [q0 + (r0 != 0), q2 - (r2 == 0)], dx < 0 [q2 + 1, q0], within the
    //     edge's x range (never empty on its rows); horizontal: its x range on row yt;
    //   - the crossing, for non-overlapping fills (yt <= y < yb): q1 + (r1 != 0).
    // The span is the least to the greatest over the active edges (the FBC sends only
    // y-monotone quadrilaterals to the engine: a row has one span).
    reg         e_hz [0:3], e_xm [0:3], e_ng [0:3];
    reg signed [17:0] e_yt [0:3], e_yb [0:3], e_xmn [0:3], e_xmx [0:3];
    reg signed [17:0] e_dq [0:3], e_dq1 [0:3], e_qi [0:3];
    reg [17:0]  e_dy [0:3], e_dr [0:3], e_ri [0:3];
    reg signed [18:0] e_drm [0:3];                   // dr - D
    reg signed [17:0] e_q [0:3], e_q0 [0:3], e_q1 [0:3];  // X(y+1/2) after P_QB; y-1/2; y
    reg [17:0]  e_r [0:3], e_r0 [0:3], e_r1 [0:3];
    reg signed [17:0] e_lo [0:3], e_hi [0:3];
    reg         e_act [0:3], e_cl [0:3];

    // set-up of edge pe
    reg [1:0]   pe;
    reg signed [17:0] q_ax, q_ay, q_bx, q_by, q_xt, q_dx, q_yt, q_yb, q_xmn, q_xmx;
    reg signed [17:0] q_dq;
    reg [17:0]  q_dy, q_D, q_dr;
    reg         q_ng;
    reg [16:0]  dv_n, dv_q;                          // divider: |dx| / D
    reg [17:0]  dv_r;
    reg [4:0]   dv_c;
    wire [19:0] dv_t = {1'b0, dv_r, dv_n[16]} - {2'b00, q_D};

    // rows
    reg signed [17:0] qy, qy_end, qy_vis;            // row; last row; first row drawn
    reg signed [17:0] mm_a, mm_b, mx_a, mx_b;
    reg signed [17:0] p_lo01, p_lo23, p_hi01, p_hi23, f_lo, f_hi;
    reg         p_v01, p_v23, f_v;

    // one half-row step of every edge, from (sq, sr)
    wire signed [17:0] st_q0 [0:3], st_q1 [0:3];
    wire [17:0] st_r0 [0:3], st_r1 [0:3];
    function signed [17:0] stq(input signed [17:0] q, input [17:0] r, input [17:0] dr,
                               input signed [18:0] drm, input signed [17:0] dq,
                               input signed [17:0] dq1);
        reg signed [18:0] a2;
        begin a2 = $signed({1'b0, r}) + drm; stq = (a2 >= 0) ? q + dq1 : q + dq; end
    endfunction
    function [17:0] str(input [17:0] r, input [17:0] dr, input signed [18:0] drm);
        reg signed [18:0] a2;
        begin a2 = $signed({1'b0, r}) + drm; str = (a2 >= 0) ? a2[17:0] : r + dr; end
    endfunction
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_qstep
        // P_QA: from the state, or X(yt - 1/2) on the edge's first row
        wire ld = (qy == e_yt[gi]);
        assign st_q0[gi] = ld ? e_qi[gi] : e_q[gi];
        assign st_r0[gi] = ld ? e_ri[gi] : e_r[gi];
        assign st_q1[gi] = stq(st_q0[gi], st_r0[gi], e_dr[gi], e_drm[gi], e_dq[gi], e_dq1[gi]);
        assign st_r1[gi] = str(st_r0[gi], e_dr[gi], e_drm[gi]);
    end endgenerate

    // ================================================================ primitive sequencer
    // Set-up arithmetic is spread over states, at most two carry chains a clock (81 MHz).
    localparam P_IDLE = 5'd0, P_START = 5'd1, P_WAIT = 5'd2, P_END = 5'd3,
               P_BLIT = 5'd4, P_BLITW = 5'd5, P_S2 = 5'd6, P_S4 = 5'd8, P_S5 = 5'd9,
               P_MM2 = 5'd10, P_MM3 = 5'd11, P_E0 = 5'd12, P_E0B = 5'd13, P_E0C = 5'd14,
               P_EDIV = 5'd15, P_E1 = 5'd16, P_E4 = 5'd17, P_E5 = 5'd18,
               P_QA = 5'd19, P_QB = 5'd20, P_QC = 5'd21, P_QD = 5'd22, P_QE = 5'd23,
               P_QF = 5'd24, P_QG = 5'd25, P_QW = 5'd26;
    reg [4:0]   ps;
    assign busy = (ps != P_IDLE);

    reg signed [17:0] ry, ry_end, rxl, rxr, roff_y, roff_x; // blit rows, source offsets
    reg         rup;                                    // blit: rows bottom-up
    reg signed [17:0] sb, sc, sd;                       // blit set-up
    reg         s_bad;

    // rectangle and blit extents (P_START)
    wire signed [17:0] v0x = vx[0], v0y = vy[0], v1x = vx[1], v1y = vy[1];
    wire signed [17:0] v2x = vx[2], v2y = vy[2], v3x = vx[3], v3y = vy[3];
    // rows clamped to the clip window and the frame buffer
    function signed [17:0] cl_top(input signed [17:0] t, input signed [15:0] cmin);
        cl_top = (t > cmin) ? t : cmin;
        if (cl_top < 0) cl_top = 0;
    endfunction
    function signed [17:0] cl_bot(input signed [17:0] b, input signed [15:0] cmax);
        cl_bot = (b < cmax) ? b : cmax;
        if (cl_bot > 18'sd1023) cl_bot = 18'sd1023;
    endfunction

    // quadrilateral set-up: the edge's ends (P_E0), from the upper end (P_E0B)
    wire [1:0]  pe_n = pe + 1'b1;
    wire        e_sw = q_ay > q_by;
    // per-edge row values (P_QC), from X(y-1/2), X(y), X(y+1/2)
    wire signed [17:0] rw_lo [0:3], rw_hi [0:3];
    wire        rw_act [0:3];
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_row
        wire signed [17:0] q0 = e_q0[gi], q1 = e_q1[gi], q2 = e_q[gi];
        wire nz0 = e_r0[gi] != 0, nz1 = e_r1[gi] != 0, nz2 = e_r[gi] != 0;
        wire signed [17:0] cr = q1 + nz1;                           // the crossing
        wire signed [17:0] pym = q1 + (e_r1[gi] >= e_dy[gi]);       // y-major pixel
        assign rw_lo[gi] = s_nonovl ? cr : e_hz[gi] ? e_xmn[gi] : !e_xm[gi] ? pym :
                           e_ng[gi] ? q2 + 1'b1 : q0 + nz0;
        assign rw_hi[gi] = s_nonovl ? cr : e_hz[gi] ? e_xmx[gi] : !e_xm[gi] ? pym :
                           e_ng[gi] ? q0 : q2 - !nz2;
        assign rw_act[gi] = s_nonovl ? (!e_hz[gi] && e_yt[gi] <= qy && qy < e_yb[gi])
                                     : (e_yt[gi] <= qy && qy <= e_yb[gi]);
    end endgenerate
    localparam signed [17:0] BIG = 18'sh1FFFF, NBIG = -18'sh1FFFF;

    integer i;
    always @(posedge clk) begin
        cmd_take <= 1'b0;
        sp_go    <= 1'b0;
        if (rst) ps <= P_IDLE;
        else case (ps)
        P_IDLE: if (cmd_pend) begin
            cmd_take <= 1'b1;
            t_rop <= t_new; s_pm <= a_pmask; s_pixmask <= a_pixmask; s_patt <= a_patt;
            s_nonovl <= a_nonovl; s_pick <= a_pick; s_needd <= (a_pmask != 8'hFF) || |(dep & a_pmask);
            s_pattern <= a_pattern; s_ax <= a_ax; s_ay <= a_ay;
            s_cminx <= a_cminx; s_cminy <= a_cminy; s_cmaxx <= a_cmaxx; s_cmaxy <= a_cmaxy;
            // a rectangle in an inverted clip window (CLIPMIN > CLIPMAX) is clipped to CLIPMAXX
            // in x and to CLIPMINY in y (measured: rect 762, 817 and probes, docs/cg6.md). Other
            // shapes behave otherwise there, not modelled
            if (cmd_kind == K_RECT && $signed(a_cminx) > $signed(a_cmaxx)) s_cminx <= a_cmaxx;
            if (cmd_kind == K_RECT && $signed(a_cminy) > $signed(a_cmaxy)) s_cmaxy <= a_cminy;
            s_data <= a_data;
            c_kind <= cmd_kind; c_n <= cmd_n; c_fw <= cmd_fw;
            for (i = 0; i < 4; i = i + 1) begin
                vx[i] <= cmd_vx[16*i +: 16]; vy[i] <= cmd_vy[16*i +: 16];
            end
            ps <= P_START;
        end
        P_START: case (c_kind)
            K_FONT: begin
                sp_go <= 1'b1; sp_y <= v0y; sp_xl <= v0x; sp_xr <= v1x;
                sp_src <= (s_data == 2'd1) ? SRC_F8 : SRC_F1;
                ps <= P_WAIT;
            end
            K_BLIT: begin                                   // the two extents
                // the destination's extents; on an axis where the destination lies further
                // along (x2 >= x0, y2 > y0) the far ends are aligned, else the near ones. The
                // same offset when the extents are equal (measured: 79 of the GX's 136
                // unequal-size blits; the rest fit no straight copy)
                sb <= v3x - v2x; sd <= v3y - v2y;
                roff_x <= (v2x >= v0x) ? v1x - v3x : v0x - v2x;
                roff_y <= (v2y > v0y) ? v1y - v3y : v0y - v2y; rup <= v2y > v0y;
                ps <= P_S2;
            end
            default: begin                                  // point, line, polygon, rectangle
                mm_a <= (v0y < v1y) ? v0y : v1y; mm_b <= (v2y < v3y) ? v2y : v3y;
                mx_a <= (v0y > v1y) ? v0y : v1y; mx_b <= (v2y > v3y) ? v2y : v3y;
                pe <= 2'd0;
                ps <= P_MM2;
            end
        endcase
        P_WAIT: if (sp_done) ps <= P_END;
        // ---------------------------------------------------- blit set-up
        P_S2: begin                                         // the destination rectangle
            rxl <= v2x; rxr <= v3x; sc <= v2y; sd <= v3y;
            s_bad <= sb[17] | sd[17];
            ps <= P_S4;
        end
        P_S4: begin                                         // rows clamped
            sc <= cl_top(sc, s_cminy); sd <= cl_bot(sd, s_cmaxy);
            ps <= P_S5;
        end
        P_S5: begin
            ry <= rup ? sd : sc; ry_end <= rup ? sc : sd;
            ps <= (s_bad || sc > sd || rxl > rxr) ? P_END : P_BLIT;
        end
        P_BLIT: begin
            sp_go <= 1'b1; sp_y <= ry; sp_xl <= rxl; sp_xr <= rxr; sp_src <= SRC_BLIT;
            sp_sy <= ry + roff_y; sp_dlt <= roff_x;
            ps <= P_BLITW;
        end
        P_BLITW: if (sp_done) begin
            if (ry == ry_end) ps <= P_END;
            else begin ry <= rup ? ry - 1'b1 : ry + 1'b1; ps <= P_BLIT; end
        end
        // ---------------------------------------------------- quadrilateral: set-up
        P_MM2: begin
            mm_a <= (mm_a < mm_b) ? mm_a : mm_b; mx_a <= (mx_a > mx_b) ? mx_a : mx_b;
            ps <= P_MM3;
        end
        P_MM3: begin                                        // rows: first, last, first drawn
            qy <= mm_a;
            qy_end <= cl_bot(s_nonovl ? mx_a - 1'b1 : mx_a, s_cmaxy);
            qy_vis <= cl_top(mm_a, s_cminy);
            ps <= P_E0;
        end
        P_E0: begin
            q_ax <= vx[pe]; q_ay <= vy[pe]; q_bx <= vx[pe_n]; q_by <= vy[pe_n];
            ps <= P_E0B;
        end
        P_E0B: begin                                        // from the upper end
            q_xt <= e_sw ? q_bx : q_ax; q_yt <= e_sw ? q_by : q_ay; q_yb <= e_sw ? q_ay : q_by;
            q_dx <= e_sw ? q_ax - q_bx : q_bx - q_ax;
            q_dy <= e_sw ? q_ay - q_by : q_by - q_ay;
            q_xmn <= (q_ax < q_bx) ? q_ax : q_bx; q_xmx <= (q_ax < q_bx) ? q_bx : q_ax;
            ps <= P_E0C;
        end
        P_E0C: begin                                        // |dx| / D
            q_ng <= q_dx[17]; q_D <= {q_dy[16:0], 1'b0};
            dv_n <= q_dx[17] ? -q_dx[16:0] : q_dx[16:0];
            dv_r <= 18'd0; dv_c <= 5'd17;
            ps <= (q_dy == 0) ? P_E4 : P_EDIV;
        end
        P_EDIV: begin
            if (!dv_t[19]) dv_r <= dv_t[17:0]; else dv_r <= {dv_r[16:0], dv_n[16]};
            dv_q <= {dv_q[15:0], !dv_t[19]};
            dv_n <= {dv_n[15:0], 1'b0};
            dv_c <= dv_c - 1'b1;
            if (dv_c == 5'd1) ps <= P_E1;
        end
        P_E1: begin                                         // dx = dq*D + dr, 0 <= dr < D
            q_dq <= !q_ng ? $signed({1'b0, dv_q}) :
                    (dv_r != 0) ? -$signed({1'b0, dv_q}) - 18'sd1 : -$signed({1'b0, dv_q});
            q_dr <= (!q_ng || dv_r == 0) ? dv_r : q_D - dv_r;
            ps <= P_E4;
        end
        P_E4: begin                                         // the edge record
            e_hz[pe] <= (q_dy == 0); e_ng[pe] <= q_ng;
            e_xm[pe] <= (q_ng ? -q_dx : q_dx) >= $signed(q_dy);
            e_yt[pe] <= q_yt; e_yb[pe] <= q_yb; e_xmn[pe] <= q_xmn; e_xmx[pe] <= q_xmx;
            e_dy[pe] <= q_dy;
            e_dq[pe] <= q_dq; e_dq1[pe] <= q_dq + 18'sd1;
            e_dr[pe] <= q_dr; e_drm[pe] <= $signed({1'b0, q_dr}) - $signed({1'b0, q_D});
            // X(yt - 1/2) = xt - dx/D: floor -dq - (dr != 0), remainder D - dr (or 0)
            e_qi[pe] <= q_xt - q_dq - (q_dr != 0);
            e_ri[pe] <= (q_dr != 0) ? q_D - q_dr : 18'd0;
            ps <= P_E5;
        end
        P_E5: begin
            if (pe == 2'd3) ps <= (qy_vis > qy_end) ? P_END : P_QA;
            else begin pe <= pe + 1'b1; ps <= P_E0; end
        end
        // ---------------------------------------------------- quadrilateral: rows
        P_QA: begin                                         // X(y-1/2), X(y)
            for (i = 0; i < 4; i = i + 1) begin
                e_q0[i] <= st_q0[i]; e_r0[i] <= st_r0[i];
                e_q1[i] <= st_q1[i]; e_r1[i] <= st_r1[i];
            end
            ps <= P_QB;
        end
        P_QB: begin                                         // X(y+1/2): the next row's start
            for (i = 0; i < 4; i = i + 1) begin
                e_q[i] <= stq(e_q1[i], e_r1[i], e_dr[i], e_drm[i], e_dq[i], e_dq1[i]);
                e_r[i] <= str(e_r1[i], e_dr[i], e_drm[i]);
            end
            if (qy >= qy_vis) ps <= P_QC;
            else begin qy <= qy + 1'b1; ps <= P_QA; end     // above the clip window
        end
        P_QC: begin
            for (i = 0; i < 4; i = i + 1) begin
                e_lo[i] <= rw_lo[i]; e_hi[i] <= rw_hi[i]; e_act[i] <= rw_act[i];
                e_cl[i] <= !s_nonovl && !e_hz[i] && e_xm[i];
            end
            ps <= P_QD;
        end
        P_QD: begin                                         // x-major runs within the edge
            for (i = 0; i < 4; i = i + 1) begin
                if (!e_act[i]) begin e_lo[i] <= BIG; e_hi[i] <= NBIG; end
                else if (e_cl[i]) begin
                    if (e_lo[i] < e_xmn[i]) e_lo[i] <= e_xmn[i];
                    if (e_hi[i] > e_xmx[i]) e_hi[i] <= e_xmx[i];
                end
            end
            ps <= P_QE;
        end
        P_QE: begin
            p_lo01 <= (e_lo[0] < e_lo[1]) ? e_lo[0] : e_lo[1];
            p_lo23 <= (e_lo[2] < e_lo[3]) ? e_lo[2] : e_lo[3];
            p_hi01 <= (e_hi[0] > e_hi[1]) ? e_hi[0] : e_hi[1];
            p_hi23 <= (e_hi[2] > e_hi[3]) ? e_hi[2] : e_hi[3];
            p_v01 <= e_act[0] | e_act[1]; p_v23 <= e_act[2] | e_act[3];
            ps <= P_QF;
        end
        P_QF: begin
            f_lo <= (p_lo01 < p_lo23) ? p_lo01 : p_lo23;
            f_hi <= ((p_hi01 > p_hi23) ? p_hi01 : p_hi23) - s_nonovl;
            f_v <= p_v01 | p_v23;
            ps <= P_QG;
        end
        P_QG: begin
            if (f_v && f_lo <= f_hi) begin
                sp_go <= 1'b1; sp_y <= qy; sp_xl <= f_lo; sp_xr <= f_hi; sp_src <= SRC_PAT;
                ps <= P_QW;
            end else if (qy >= qy_end) ps <= P_END;
            else begin qy <= qy + 1'b1; ps <= P_QA; end
        end
        P_QW: if (sp_done) begin
            if (qy >= qy_end) ps <= P_END;
            else begin qy <= qy + 1'b1; ps <= P_QA; end
        end
        default: ps <= P_IDLE;                              // P_END
        endcase
    end
endmodule
`default_nettype wire
