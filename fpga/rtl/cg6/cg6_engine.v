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
// Memory moves in bursts (sdram.v A_BURST): a span's destination words (when a written plane
// depends on d) are read into the span buffer, the output words are computed one a clock back
// into it, and then written out; a blit's source row comes into the line buffer the same way.
// Bursts stop at 32 words and at 256-word SDRAM rows. A FONT word (32 pixels) thus takes
// about 50 clocks, not about 190 a word at a time: a host write held behind it must stay
// well inside the 3/60's bus timeout (about 3.2 us, docs/cg6.md).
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

    // SDRAM (through cg6_core's arbiter): strobe, fields held until m_ack, which comes with
    // the burst's last word; m_rvalid marks each word read, m_wtake each word written (the
    // next word's m_wdata/m_be follow from that clock edge on)
    output reg         m_req,
    output reg         m_we,
    output reg  [18:0] m_addr,
    output reg  [5:0]  m_len,
    output wire [31:0] m_wdata,
    output wire [3:0]  m_be,
    input  wire        m_ack,
    input  wire        m_rvalid,
    input  wire        m_wtake,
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

    localparam SP_IDLE = 4'd0, SP_CLIP = 4'd1, SP_CLIP2 = 4'd2, SP_CH = 4'd3, SP_CH2 = 4'd4,
               SP_CH3 = 4'd5, SP_RQ = 4'd6, SP_RW = 4'd7, SP_PRE = 4'd8, SP_PRE2 = 4'd9,
               SP_CMP = 4'd10, SP_FL = 4'd11, SP_DONE = 4'd12;
    // memory phase of a span: 0 blit source -> lb, 1 destination -> sb, 2 sb -> destination
    localparam PH_SRC = 2'd0, PH_DST = 2'd1, PH_WR = 2'd2;
    reg [3:0]   ss;
    reg [1:0]   ph;
    reg signed [17:0] y, xl, xr, sy, dlt;
    reg [1:0]   src;
    reg [8:0]   wl, wr, wx;
    reg [1:0]   fl, fr;
    reg [18:0]  rowbase, srcbase;
    reg [15:0]  prow;
    reg [31:0]  lo, sreg;
    reg [3:0]   mreg;
    reg signed [17:0] cxl, cxr;            // the span clipped (SP_CLIP -> SP_CLIP2)
    reg         yin;
    reg [4:0]   fsa;                       // font: (4*wx - x0) mod 32, the word's rotation
    // bursts (SP_CH .. SP_RW): words cw..cl of the row at cbase, in chunks
    reg signed [15:0] cw, cl;
    reg [18:0]  cbase, c_addr;
    reg [9:0]   c_rem;                     // words left, cl - cw + 1
    reg [5:0]   c_min;                     // min(c_rem, 32)
    reg [8:0]   c_tob;                     // words to the end of the SDRAM row
    reg         c_last;                    // this chunk is the phase's last
    reg [8:0]   ridx;                      // buffer index of the next word read
    reg [8:0]   wptr, wptr1;               // span buffer index of the next word written, +1
    reg         wphase;
    reg [3:0]   flc;                       // SP_FL: pipeline drain

    // blit line buffer: source words of one row, indexed by source word mod 512. lbr runs two
    // words ahead of wx, so in SP_CMP lo = lb[wx+dw] and lb_q = lb[wx+dw+1].
    reg [31:0]  lb [0:511];
    reg [31:0]  lb_q;
    reg [8:0]   lbr;
    wire signed [15:0] dw = dlt[17:2];
    always @(posedge clk) lb_q <= lb[lbr];
    always @(posedge clk) if (ph == PH_SRC && m_rvalid) lb[ridx] <= m_rdata;

    // span buffer: {byte mask, word}. Written by a destination read, then by the compute
    // pipeline; read by the compute pipeline (d), then by the write bursts.
    reg [35:0]  sbuf [0:511];
    reg [35:0]  sb_q;
    wire [8:0]  sb_ra = wphase ? (m_wtake ? wptr1 : wptr) : wx;
    reg         v1, v2;                    // compute pipeline: stage 1 (sreg, mreg, sb_q), 2 (wout)
    reg [8:0]   wx1, wx2;
    reg [35:0]  wout;
    wire        sb_we = (ph == PH_DST && m_rvalid) || v2;
    wire [8:0]  sb_wa = v2 ? wx2 : ridx;
    wire [35:0] sb_wd = v2 ? wout : {4'h0, m_rdata};
    always @(posedge clk) sb_q <= sbuf[sb_ra];
    always @(posedge clk) if (sb_we) sbuf[sb_wa] <= sb_wd;
    assign m_wdata = sb_q[31:0];
    assign m_be    = sb_q[35:32];

    // clip of the incoming span (SP_CLIP); the window is already within the frame buffer
    wire signed [17:0] cminx = s_cminx, cmaxx = s_cmaxx, cminy = s_cminy, cmaxy = s_cmaxy;
    wire signed [17:0] xl_c  = (xl > cminx) ? xl : cminx;
    wire signed [17:0] xr_c  = (xr < cmaxx) ? xr : cmaxx;
    wire        y_in  = y >= cminy && y <= cmaxy;
    wire [3:0]  prow_i = y[3:0] + s_ay;
    wire signed [17:0] sxl = cxl + dlt, sxr = cxr + dlt;

    // per-word source and mask (SP_CMP, word wx)
    // the pattern row is rotated by alignx once a span (SP_CLIP2); a word takes its nibble 3 - (wx & 3)
    wire [31:0] prot = {prow, prow} << s_ax;
    wire [3:0]  pnib = (wx[1:0] == 2'd0) ? prow[15:12] : (wx[1:0] == 2'd1) ? prow[11:8] :
                       (wx[1:0] == 2'd2) ? prow[7:4] : prow[3:0];
    wire [3:0]  pat4 = (s_patt == 2'd1) ? 4'h0 : (s_patt == 2'd3) ? pnib : 4'hF;
    // a font row runs x0..x1 and repeats its word: pixel x0+k takes bit 31-(k mod 32)
    // (colour1) or byte k mod 4 (colour8) (measured: all 800 font tests)
    wire [63:0] fsh = {c_fw, c_fw} << fsa;
    wire [63:0] fsh8 = {c_fw, c_fw} << {fsa[1:0], 3'b000};
    // the blit's word straight from the line buffer (BSRAM): kept apart from the font and
    // pattern words so that it passes one byte shift and one mux
    wire [63:0] fun = {lo, lb_q} << {dlt[1:0], 3'b000};
    (* keep *) wire [31:0] s_blit = fun[63:32];
    wire [3:0]  s1 = (src == SRC_F1) ? fsh[63:60] : pat4;
    (* keep *) wire [31:0] s_other = (src == SRC_F8) ? fsh8[63:32] :
                                    {{8{s1[3]}}, {8{s1[2]}}, {8{s1[1]}}, {8{s1[0]}}};
    wire [31:0] s_word = (src == SRC_BLIT) ? s_blit : s_other;
    wire [3:0]  m_pix  = s_pixmask[{~wx[2:0], 2'b00} +: 4];
    wire [3:0]  m_span;
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_span   // m_span[3-gi] = pixel gi
        assign m_span[3 - gi] = (wx != wl || gi >= fl) && (wx != wr || gi <= fr);
    end endgenerate
    wire [3:0]  m_word = m_span & m_pix;

    // raster op (stage 1 -> 2): d is the word read into the span buffer, or 0 when no
    // written plane depends on it
    wire [31:0] dsel = s_needd ? sb_q[31:0] : 32'h0;
    wire [31:0] rop_out;
    genvar gl;
    generate for (gl = 0; gl < 4; gl = gl + 1) begin : g_lane
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_plane
            wire sb = sreg[8*gl + gi], db = dsel[8*gl + gi];
            assign rop_out[8*gl + gi] = s_pm[gi] ? t_rop[4*gi + {sb, db}] : db;
        end
    end endgenerate

    // compute pipeline (runs whatever the state; SP_CMP feeds it)
    always @(posedge clk) begin
        pick_hit <= 1'b0;
        v2 <= v1 && !s_pick;
        if (v1) begin
            wout <= {mreg, rop_out}; wx2 <= wx1;
            if (s_pick && mreg != 4'h0) pick_hit <= 1'b1;
        end
        if (rst) v2 <= 1'b0;
    end

    always @(posedge clk) begin
        sp_done  <= 1'b0;
        m_req    <= 1'b0;
        v1       <= 1'b0;
        if (m_wtake) begin wptr <= wptr1; wptr1 <= wptr1 + 1'b1; end
        if (m_rvalid) ridx <= ridx + 1'b1;
        if (rst) begin ss <= SP_IDLE; wphase <= 1'b0; end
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
            prow <= prot[31:16];
            wl <= cxl[10:2]; wr <= cxr[10:2]; fl <= cxl[1:0]; fr <= cxr[1:0];
            wx <= cxl[10:2];
            fsa <= {cxl[4:2], 2'b00} - vx[0][4:0];
            if (!yin || cxl > cxr) ss <= SP_DONE;
            else if (src == SRC_BLIT) begin                 // source row first
                ph <= PH_SRC; cw <= sxl[17:2]; cl <= sxr[17:2]; cbase <= srcbase; ss <= SP_CH;
            end else if (s_needd && !s_pick) begin
                ph <= PH_DST; cw <= {7'h0, cxl[10:2]}; cl <= {7'h0, cxr[10:2]}; cbase <= rowbase;
                ss <= SP_CH;
            end else begin lbr <= cxl[10:2] + dw[8:0]; ss <= SP_PRE; end
        end
        // ---- one burst: words cw.. (at most 32, not past the SDRAM row)
        SP_CH: begin
            c_addr <= cbase + {{3{cw[15]}}, cw};
            c_rem  <= cl - cw + 1'b1;
            ridx <= cw[8:0];
            ss <= SP_CH2;
        end
        SP_CH2: begin
            c_min <= (c_rem < 10'd32) ? c_rem[5:0] : 6'd32;
            c_tob <= 9'd256 - c_addr[7:0];
            ss <= SP_CH3;
        end
        SP_CH3: begin
            m_len  <= ({3'b000, c_min} <= c_tob) ? c_min : c_tob[5:0];
            c_last <= ({3'b000, c_min} <= c_tob) && ({4'h0, c_min} == c_rem);
            ss <= SP_RQ;
        end
        SP_RQ: begin
            m_req <= 1'b1; m_we <= (ph == PH_WR); m_addr <= c_addr;
            ss <= SP_RW;
        end
        SP_RW: if (m_ack) begin
            cw <= cw + {10'h0, m_len};
            if (!c_last) ss <= SP_CH;
            else case (ph)
                PH_SRC: if (s_needd && !s_pick) begin
                    ph <= PH_DST; cw <= {7'h0, wl}; cl <= {7'h0, wr}; cbase <= rowbase; ss <= SP_CH;
                end else begin lbr <= wl + dw[8:0]; ss <= SP_PRE; end
                PH_DST: begin lbr <= wl + dw[8:0]; ss <= SP_PRE; end
                default: begin wphase <= 1'b0; ss <= SP_DONE; end
            endcase
        end
        // ---- compute: lb_q catches up (two clocks), then a word a clock
        SP_PRE:  begin lbr <= lbr + 1'b1; ss <= SP_PRE2; end
        SP_PRE2: begin lbr <= lbr + 1'b1; lo <= lb_q; ss <= SP_CMP; end
        SP_CMP: begin
            v1 <= 1'b1; sreg <= s_word; mreg <= m_word; wx1 <= wx;
            lbr <= lbr + 1'b1; lo <= lb_q;
            if (wx == wr) begin flc <= 4'd0; ss <= SP_FL; end
            else begin wx <= wx + 1'b1; fsa <= fsa + 5'd4; end
        end
        SP_FL: begin                                        // stage 1, 2 and the buffer write
            flc <= flc + 1'b1;
            if (flc == 4'd3) begin
                if (s_pick) ss <= SP_DONE;
                else begin
                    ph <= PH_WR; cw <= {7'h0, wl}; cl <= {7'h0, wr}; cbase <= rowbase;
                    wptr <= wl; wptr1 <= wl + 1'b1; wphase <= 1'b1;
                    ss <= SP_CH;
                end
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
    reg signed [17:0] e_dq [0:3], e_qi [0:3];
    reg [17:0]  e_dy [0:3], e_dr [0:3], e_ri [0:3];
    reg signed [18:0] e_drm [0:3];                   // dr - D
    reg signed [17:0] e_q [0:3], e_q0 [0:3], e_q1 [0:3];  // X(y+1/2) after P_QB; y-1/2; y
    reg [17:0]  e_r [0:3], e_r0 [0:3], e_r1 [0:3];
    reg signed [17:0] e_lo [0:3], e_hi [0:3];
    reg         e_act [0:3], e_cl [0:3];
    reg  [3:0]  e_ge;                                // r1 >= dy, the y-major pixel's carry (P_QB)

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
                               input signed [18:0] drm, input signed [17:0] dq);
        reg signed [18:0] a2;
        reg [18:0] t;
        begin
            a2 = $signed({1'b0, r}) + drm;
            t = {q, 1'b1} + {dq, !a2[18]};                 // q + dq, + 1 on a carry
            stq = t[18:1];
        end
    endfunction
    function [17:0] str(input [17:0] r, input [17:0] dr, input signed [18:0] drm);
        reg signed [18:0] a2;
        begin a2 = $signed({1'b0, r}) + drm; str = (a2 >= 0) ? a2[17:0] : r + dr; end
    endfunction
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_qstep
        // P_QL: X(y - 1/2), from the state or X(yt - 1/2) on the edge's first row; P_QA: X(y)
        wire ld = (qy == e_yt[gi]);
        assign st_q0[gi] = ld ? e_qi[gi] : e_q[gi];
        assign st_r0[gi] = ld ? e_ri[gi] : e_r[gi];
        assign st_q1[gi] = stq(e_q0[gi], e_r0[gi], e_dr[gi], e_drm[gi], e_dq[gi]);
        assign st_r1[gi] = str(e_r0[gi], e_dr[gi], e_drm[gi]);
    end endgenerate

    // ================================================================ primitive sequencer
    // Set-up arithmetic is spread over states, at most two carry chains a clock (81 MHz).
    localparam P_IDLE = 5'd0, P_START = 5'd1, P_WAIT = 5'd2, P_END = 5'd3,
               P_BLIT = 5'd4, P_BLITW = 5'd5, P_S2 = 5'd6, P_S4 = 5'd8, P_S5 = 5'd9,
               P_MM2 = 5'd10, P_MM3 = 5'd11, P_E0 = 5'd12, P_E0B = 5'd13, P_E0C = 5'd14,
               P_EDIV = 5'd15, P_E1 = 5'd16, P_E4 = 5'd17, P_E5 = 5'd18,
               P_QA = 5'd19, P_QB = 5'd20, P_QC = 5'd21, P_QD = 5'd22, P_QE = 5'd23,
               P_QF = 5'd24, P_QG = 5'd25, P_QW = 5'd26, P_QL = 5'd27;
    reg [4:0]   ps;
    assign busy = (ps != P_IDLE);

    reg signed [17:0] ry, ry_end, rxl, rxr, roff_y, roff_x; // blit rows, source offsets
    reg         rup;                                    // blit: rows bottom-up
    reg signed [17:0] sb, sc, sd;                       // blit set-up
    reg         s_bad;

    // rectangle and blit extents (P_START)
    wire signed [17:0] v0x = vx[0], v0y = vy[0], v1x = vx[1], v1y = vy[1];
    wire signed [17:0] v2x = vx[2], v2y = vy[2], v3x = vx[3], v3y = vy[3];
    // rows clamped to the clip window, itself within the frame buffer (P_START)
    function signed [17:0] cl_top(input signed [17:0] t, input signed [15:0] cmin);
        cl_top = (t > cmin) ? t : cmin;
    endfunction
    function signed [17:0] cl_bot(input signed [17:0] b, input signed [15:0] cmax);
        cl_bot = (b < cmax) ? b : cmax;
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
        wire signed [17:0] pym = q1 + e_ge[gi];                     // y-major pixel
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
        P_START: begin
          // the clip window within the frame buffer (0..1151, 0..1023): max(t, cmin, 0) is
          // max(t, max(cmin, 0)), so every later clamp is one comparison
          if (s_cminx < 0) s_cminx <= 16'sd0;
          if (s_cmaxx > 16'sd1151) s_cmaxx <= 16'sd1151;
          if (s_cminy < 0) s_cminy <= 16'sd0;
          if (s_cmaxy > 16'sd1023) s_cmaxy <= 16'sd1023;
          case (c_kind)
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
        end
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
            e_dq[pe] <= q_dq;
            e_dr[pe] <= q_dr; e_drm[pe] <= $signed({1'b0, q_dr}) - $signed({1'b0, q_D});
            // X(yt - 1/2) = xt - dx/D: floor -dq - (dr != 0), remainder D - dr (or 0)
            e_qi[pe] <= q_xt - q_dq - (q_dr != 0);
            e_ri[pe] <= (q_dr != 0) ? q_D - q_dr : 18'd0;
            ps <= P_E5;
        end
        P_E5: begin
            if (pe == 2'd3) ps <= (qy_vis > qy_end) ? P_END : P_QL;
            else begin pe <= pe + 1'b1; ps <= P_E0; end
        end
        // ---------------------------------------------------- quadrilateral: rows
        P_QL: begin                                         // X(y-1/2)
            for (i = 0; i < 4; i = i + 1) begin e_q0[i] <= st_q0[i]; e_r0[i] <= st_r0[i]; end
            ps <= P_QA;
        end
        P_QA: begin                                         // X(y)
            for (i = 0; i < 4; i = i + 1) begin e_q1[i] <= st_q1[i]; e_r1[i] <= st_r1[i]; end
            ps <= P_QB;
        end
        P_QB: begin                                         // X(y+1/2): the next row's start
            for (i = 0; i < 4; i = i + 1) begin
                e_q[i] <= stq(e_q1[i], e_r1[i], e_dr[i], e_drm[i], e_dq[i]);
                e_r[i] <= str(e_r1[i], e_dr[i], e_drm[i]);
                e_ge[i] <= (e_r1[i] >= e_dy[i]);
            end
            if (qy >= qy_vis) ps <= P_QC;
            else begin qy <= qy + 1'b1; ps <= P_QL; end     // above the clip window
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
            else begin qy <= qy + 1'b1; ps <= P_QL; end
        end
        P_QW: if (sp_done) begin
            if (qy >= qy_end) ps <= P_END;
            else begin qy <= qy + 1'b1; ps <= P_QL; end
        end
        default: ps <= P_IDLE;                              // P_END
        endcase
    end
endmodule
`default_nettype wire
