`timescale 1ns/1ps
// cg6_fbc.v - the FBC's registers: attributes, the four vertex slots, command start, status.
//
// Offsets are libpixrect's cg6fbc.h (0xFF700000 + off). Every register reads back as written
// (cg6_core keeps a shadow copy), except the ones answered here (hit):
//   0x000 FHC config (mirror)          0x014 DRAWSTATUS  read: draw the slots
//   0x004 MISC (fields, vblank, index) 0x018 BLITSTATUS  read: start the blit
//   0x008 CLIPCHECK (24 bits, stored)  0x080.. x0 y0 .. x3 y3 (the slots)
//   0x010 STATUS                       0x108 RASTEROP (2-bit fields kept when written 0)
// Widths measured on an SBus GX (cg6vec regs): x0..y3, PIXELMASK and PATTERN keep 32 bits;
// RASTEROFF and the clip window 16 (read sign-extended), AUTOINC 8 (sign-extended), FCOLOR,
// BCOLOR and PLANEMASK 8, PATTALIGN 4 + 4, CLIPCHECK 24; z and colour (0x088, 0x08C, ...)
// read 0. MISC bit 22 is a plain stored bit and bit 6 always reads 1.
//
// The vertex slots, as measured on the GX (cg6vec io; docs/cg6.md has the experiments):
// - MISC's index i says where the next coordinate goes. An indexed coordinate write
//   (0x800-0x93C) stores its value into slots i, i+1, ... (mod 4) of x0..x3 or y0..y3:
//   point 4 slots, line 3, triangle 2, quadrilateral 1, rectangle 2. ABS adds RASTEROFF,
//   REL adds the same coordinate of slot i-1.
// - The index advances by 1 on every x write (point, line, triangle, quadrilateral) and on
//   every write, x or y, for a rectangle. Nothing else moves it and nothing restarts it, so
//   y-then-x vertices land whole and the four slots always hold a quadrilateral:
//   a triangle (v0 v1 v2 v2), a line (a b b b), a point four times, a rectangle its corners.
// - DRAWSTATUS draws the quadrilateral of slots 0-3, whatever was written last (measured:
//   point, line, poly and rect suites); cg6_engine has the fill rules. A point (four equal
//   slots) or a line (a b b b) is then exactly its pixels in overlapping mode and nothing in
//   non-overlapping mode; a rectangle loses its last row and column in non-overlapping mode.
// - Status of DRAWSTATUS and BLITSTATUS (whole words checked against every GX draw fetched):
//   draw bits 2:0 over slots 0-3, source bits 13:11 over slots 0-1, destination bits 10:8 over
//   slots 2-3 (visible = all inside the clip window, hidden = all beyond the same edge,
//   intersect = the rest), compared as 32-bit signed numbers. The slots' shape is a point (all
//   equal), a line (three in a row equal), a rectangle (axis-aligned corners in ring order) or
//   else a polygon. A draw goes to software (DRAW_SOFTWARE, EXCEPTION, nothing drawn) when it
//   intersects and a slot coordinate is outside -16384..16383, or the shape is a polygon with
//   a slot x more than 1024 beyond CLIPMINX/CLIPMAXX or slot y's more than 1024 beyond both
//   CLIPMINY and CLIPMAXY, or the shape is a line and every slot is more than 1024 outside the
//   window; none of these if the last coordinate written was a rectangle's and the slots
//   enclose the window. Also when it is not hidden and the shape is a polygon whose edges go
//   down, up, down, up (a row would cross four edges). Otherwise DRAW_HARDWARE. BLIT_SOFTWARE instead of BLIT_HARDWARE when a coordinate is out of
//   that range and the destination is not hidden (EXCEPTION for a blit).
//   RASTEROP attr = 1 (unsupported) adds EXCEPTION | UNSUPPORTED_ATTR and nothing is drawn.
//   STATUS then reads the same bits without EXCEPTION.
//
// Behaviour taken from Sun's software (see docs/cg6.md for each rule's source):
// - MISC and RASTEROP 2-bit fields keep their value when written 0 (Solaris: "IGNORE").
// - MISC bit 19 is set when a vertical blank begins and cleared by writing it 1.
// - xnews's region fill (a rectangle, then IPOINTABSX and ITRIABSX for new left and right
//   x's) needs no special case: the slots are still the rectangle's corners.
// - DRAWSTATUS/BLITSTATUS while busy return EXCEPTION|FULL|BUSY and start nothing.
//
// The engine takes a command (cmd_*) when idle and copies every attribute it needs at that
// moment, so register writes after a command never change it. While a command waits to be
// taken (cmd_pend), register writes are held (no ack) so the waiting command sees the
// attributes as they were when it was issued; that wait is at most one font row.
// Coordinates are kept as written (32 bits) and saturated to 16 bits for drawing; a draw the
// hardware takes always fits in 16 bits.
`default_nettype none
module cg6_fbc (
    input  wire        clk,
    input  wire        rst,

    // host (cg6_core): one request at a time, fields held until ack
    input  wire        rq,
    input  wire        we,
    input  wire [11:2] off,
    input  wire [31:0] wd,                 // write data, merged with the shadow by byte lane
    output reg         ack,
    output reg         hit,                // valid with ack: rd answers the read
    output reg  [31:0] rd,

    input  wire [31:0] fhc,                // FHC config, read at FBC+0
    input  wire        vb_rise,            // pulse: a vertical blank began
    input  wire        tec_exc,            // TEC exception (STATUS bit 30)

    // engine
    input  wire        eng_busy,
    input  wire        eng_pick,           // pulse: a pixel passed every test in pick mode
    output reg         cmd_pend,
    input  wire        cmd_take,
    output reg  [2:0]  cmd_kind,
    output reg  [2:0]  cmd_n,              // polygon vertices
    output reg  [63:0] cmd_vx,             // 4 x 16 bits, vertex 0 in [15:0]
    output reg  [63:0] cmd_vy,
    output reg  [31:0] cmd_fw,             // font word

    // attributes, live (the engine copies them when it takes a command)
    output reg  [15:0] a_rop,
    output reg  [7:0]  a_fcolor,
    output reg  [7:0]  a_bcolor,
    output wire [7:0]  a_pmask,            // effective plane mask
    output wire [31:0] a_pixmask,          // effective pixel mask
    output wire [1:0]  a_patt,             // 1 zeros, 2 ones, 3 the pattern
    output wire        a_nonovl,           // polygon field = non-overlapping
    output reg  [255:0] a_pattern,         // PATTERN0 in [255:224]
    output reg  [3:0]  a_ax,
    output reg  [3:0]  a_ay,
    output reg  [15:0] a_cminx,            // clip window, low 16 bits, signed
    output reg  [15:0] a_cminy,
    output reg  [15:0] a_cmaxx,
    output reg  [15:0] a_cmaxy,
    output wire [1:0]  a_data,             // MISC data: 1 colour8, 2 colour1, 3 hrmono
    output wire        a_pick              // MISC draw = pick
);
    localparam K_POINT = 3'd0, K_LINE = 3'd1, K_POLY = 3'd2, K_RECT = 3'd3,
               K_BLIT  = 3'd4, K_FONT = 3'd5, K_NONE = 3'd7;
    localparam P_POINT = 3'd0, P_LINE = 3'd1, P_TRI = 3'd2, P_QUAD = 3'd3, P_RECT = 3'd4;

    function [15:0] sat16(input [31:0] v);
        sat16 = (v[31:15] == 17'h00000 || v[31:15] == 17'h1FFFF) ? v[15:0] :
                v[31] ? 16'h8000 : 16'h7FFF;
    endfunction

    // ------------------------------------------------------------ registers
    reg [1:0]  m_blit, m_data, m_draw;
    reg [1:0]  m_bf0, m_bf1, m_bf2;          // buffer state, read at 13:12, 11:10, 9:8
    reg        m_vblank, m_b22;
    reg [1:0]  r_plane, r_pixel, r_patt, r_polyg, r_attr;
    reg        r_rast, r_plot;
    reg [31:0] xr [0:3];
    reg [31:0] yr [0:3];
    reg [31:0] rox, roy, aix, aiy;
    reg [7:0]  pmask_r;
    reg [31:0] pixmask_r;
    reg [23:0] clipchk;
    reg        acc_pick;
    reg        st_uns;                     // last DRAWSTATUS/BLITSTATUS, for STATUS
    reg        st_ovf;                     // a relative coordinate overflowed: sticky, bit 21
    reg [2:0]  st_tec;
    reg [15:8] st_blit;
    reg [4:0]  st_draw;

    assign a_pmask   = (r_plane == 2'd1) ? 8'h00 : (r_plane == 2'd3) ? pmask_r : 8'hFF;
    assign a_pixmask = (r_pixel == 2'd1) ? 32'h0 : (r_pixel == 2'd3) ? pixmask_r : 32'hFFFFFFFF;
    assign a_patt    = (r_patt == 2'd0) ? 2'd2 : r_patt;
    assign a_nonovl  = (r_polyg == 2'd2);
    assign a_data    = m_data;
    assign a_pick    = (m_draw == 2'd2);

    // TEC clip status (STATUS 18:16). The GX computes it in the TEC (TEC CLIP 31:28); not
    // modelled yet: every draw measured so far reads TEC_VISIBLE.
    wire [2:0] tec_cl = 3'b001;

    // ------------------------------------------------------------ vertex slots
    reg [1:0]  slot;                       // MISC index: where the next coordinate goes

    // one shared slot mux: the sequencer's slot, else the previous slot (REL base)
    reg        sq_on;
    reg [2:0]  sq_c;                       // step; step 4 revisits entry 0 to close the ring
    wire [1:0] sq_i = sq_c[1:0];
    reg [7:0]  sq_list;                    // 4 slots x 2 bits, entry 0 in [1:0]
    wire [1:0] msel = sq_on ? sq_list[{sq_i, 1'b0} +: 2] : slot - 2'd1;
    wire [31:0] xm = xr[msel], ym = yr[msel];

    // ------------------------------------------------------------ decode of the request
    wire        idx   = off[11];                    // 0x800..
    wire [2:0]  it    = off[8:6];
    wire [3:0]  ir    = off[5:2];
    wire        i_crd = idx && off[10:9] == 2'b00 && it <= 3'd4 &&
                        (ir == 4'd0 || ir == 4'd1 || ir == 4'd4 || ir == 4'd5);
    wire        i_rel = ir[2];
    wire        i_y   = ir[0];
    wire [31:0] vbase = i_rel ? (i_y ? ym : xm) : (i_y ? roy : rox);
    reg  [31:0] vb_q;                                // vbase, registered (H_VTX)
    reg  [2:0]  it_q;
    reg         rel_q, y_q;
    wire [31:0] vsum  = wd + vb_q;
    // slots an indexed write fills, counted from the index
    wire [2:0]  fill  = (it_q == P_POINT) ? 3'd4 : (it_q == P_LINE) ? 3'd3 :
                        (it_q == P_QUAD)  ? 3'd1 : 3'd2;

    localparam A_MISC = 10'h001, A_CLIP = 10'h002, A_STAT = 10'h004, A_DRAW = 10'h005,
               A_BLIT = 10'h006, A_FONT = 10'h007, A_RAST = 10'h042;

    // ------------------------------------------------------------ host state machine
    // H_SEQ reads one slot a clock; the clock after, it is saturated into the command and its
    // clip tests accumulated (sq_v), so H_SEQ2 waits for the last one.
    // An indexed coordinate write takes H_VTX: its base (RASTEROFF or slot i-1) is registered
    // first, then added.
    localparam H_IDLE = 3'd0, H_SEQ = 3'd1, H_DONE = 3'd2, H_FIN = 3'd3, H_SEQ2 = 3'd4,
               H_VTX = 3'd5;
    reg [2:0]  hs;
    reg        sq_v;                       // sq_x/sq_y hold slot sq_s, command vertex sq_j
    reg        sq_cl;                      // ... or entry 0 again, closing the ring
    reg [1:0]  sq_j, sq_s;
    reg [31:0] pv_x, pv_y;                 // the previous step's slot
    reg [3:0]  ed_x, ed_y, ed_dn;          // edge k (entry k to k+1): x equal, y equal, y down
    reg [3:0]  pv_oc;                      // the previous step's outcode
    reg [15:0] ed_sd;                      // edge k's sides (both ends beyond), [4k+3:4k] as oc
    reg [31:0] sq_x, sq_y;
    reg [1:0]  sq_purp;                    // 0 draw, 1 blit, 3 font
    reg [2:0]  sq_n;
    reg [2:0]  sq_kind;
    reg [3:0]  oc_or, oc_and;              // outcodes over slots 0-3, 0-1 (_s), 2-3 (_d)
    reg [3:0]  oc_or_s, oc_and_s, oc_or_d, oc_and_d;
    reg        oor, band;                  // a coordinate beyond +-16K; an x beyond the band
    reg        bya, byb, bout;             // a y above / below the band; every slot outside it
    reg        rq_d;                       // request seen (rq is a strobe)

    wire [31:0] cminx = {{16{a_cminx[15]}}, a_cminx}, cmaxx = {{16{a_cmaxx[15]}}, a_cmaxx};
    wire [31:0] cminy = {{16{a_cminy[15]}}, a_cminy}, cmaxy = {{16{a_cmaxy[15]}}, a_cmaxy};
    wire        lt_x = $signed(sq_x) < $signed(cminx), gt_x = $signed(sq_x) > $signed(cmaxx);
    wire        lt_y = $signed(sq_y) < $signed(cminy), gt_y = $signed(sq_y) > $signed(cmaxy);
    wire [3:0]  oc = {lt_x, gt_x, lt_y, gt_y};
    wire        s_oor  = !(sq_x[31:14] == 18'h0 || sq_x[31:14] == 18'h3FFFF) ||
                         !(sq_y[31:14] == 18'h0 || sq_y[31:14] == 18'h3FFFF);
    wire        s_band = $signed(sq_x) < $signed(cminx - 32'd1024) ||
                         $signed(sq_x) > $signed(cmaxx + 32'd1024);
    wire        s_bya  = $signed(sq_y) < $signed(cminy - 32'd1024);
    wire        s_byb  = $signed(sq_y) > $signed(cmaxy + 32'd1024);
    function [2:0] clipbits(input [3:0] o_or, input [3:0] o_and);   // {hidden, intersect, visible}
        clipbits = {o_and != 0, o_or != 0 && o_and == 0, o_or == 0};
    endfunction

    // the status word of the slots just sequenced (H_FIN)
    wire [2:0]  f_draw = clipbits(oc_or, oc_and);
    wire [2:0]  f_src  = clipbits(oc_or_s, oc_and_s);
    wire [2:0]  f_dst  = clipbits(oc_or_d, oc_and_d);
    wire [3:0]  ed_p   = ed_x & ed_y;                              // edges of zero length
    wire        f_spt  = &ed_p;
    wire        f_sln  = |(ed_p & {ed_p[0], ed_p[3:1]});              // two in a row
    wire        f_srt  = (ed_x[1] & ed_x[3] & ed_y[0] & ed_y[2]) | (ed_x[0] & ed_x[2] & ed_y[1] & ed_y[3]);
    wire        f_poly = !(f_spt || f_sln || f_srt);
    wire        f_nmon = !(|ed_y) && ed_dn[0] == ed_dn[2] && ed_dn[1] == ed_dn[3] && ed_dn[0] != ed_dn[1];
    // the quadrilateral encloses the clip window: edges 0 and 2 beyond opposite sides, and so
    // edges 1 and 3 (oc bits: 3 left, 2 right, 1 above, 0 below)
    function opp(input [3:0] a, input [3:0] b);
        opp = (a[3] & b[2]) | (a[2] & b[3]) | (a[1] & b[0]) | (a[0] & b[1]);
    endfunction
    wire        f_encl = opp(ed_sd[3:0], ed_sd[11:8]) && opp(ed_sd[7:4], ed_sd[15:12]);
    // software, for a draw that intersects (measured: point, line, poly, rect, clip suites and
    // probes): a coordinate out of range; a polygon with an x beyond the guard band, or with y's
    // beyond it both above and below; a line with neither end inside the band and ends beyond it
    // in both x and y (beyond it only in x, or only in y, is drawn). None of these when the slots
    // enclose the window, whatever was written last (the GX fills the window; points and lines
    // never enclose it)
    wire        f_ex   = f_encl;
    wire        f_dsw  = (f_draw[1] && !f_ex && (oor || (f_poly && (band || (bya && byb))) ||
                                                 (f_sln && bout && band && (bya || byb)))) ||
                         (!f_draw[2] && f_poly && f_nmon);
    wire        f_bsw  = oor && !f_dst[2];
    wire        f_uns  = (r_attr == 2'd1);
    // bit 21: a relative coordinate write overflowed 32 bits since STATUS was last written; until
    // then every draw is an exception and is not done (measured: point 252 and probes)
    wire [30:0] f_word = {5'b0, f_uns, 3'b0, st_ovf, 2'b0, tec_cl, !f_bsw, f_bsw, f_src, f_dst,
                          3'b000, !f_dsw, f_dsw, f_draw};

    wire busy = eng_busy | cmd_pend;
    // MISC readback. On a (single-buffered) GX the buffer fields BWRITE0 14:13, BWRITE1 12:11,
    // BREAD 10:9 and BDISP 8:7 are not what is stored: three 2-bit states at 13:12, 11:10 and
    // 9:8 are, each set by the written bit pair at its own position (low bit 1: 01, else high
    // bit 1: 10, else kept), and bits 14 and 7 read 0 (measured: 512 MISC writes, docs/cg6.md)
    wire [31:0] misc_v = {9'h0, m_b22, m_blit, m_vblank, m_data, m_draw, 1'b0, m_bf0, m_bf1,
                          m_bf2, 1'b0, 1'b1, slot, 4'h0};
    wire [31:0] rast_v = {r_plane, r_pixel, r_patt, r_polyg, r_attr, 4'h0, r_rast, r_plot, a_rop};
    wire [31:0] stat_v = {1'b0, tec_exc, cmd_pend, busy, 2'b00, st_uns, 3'b000, st_ovf, acc_pick,
                          1'b0, st_tec, st_blit, 3'b000, st_draw};
    localparam [31:0] REFUSED = 32'hB0000000;     // EXCEPTION | FULL | BUSY

    integer k;
    always @(posedge clk) begin
        ack <= 1'b0;
        if (cmd_take) cmd_pend <= 1'b0;
        if (eng_pick) acc_pick <= 1'b1;
        if (vb_rise)  m_vblank <= 1'b1;
        sq_v <= 1'b0;
        if (sq_v && !sq_cl) begin                       // slot sq_s: command vertex sq_j, clip
            cmd_vx[{sq_j, 4'h0} +: 16] <= sat16(sq_x);
            cmd_vy[{sq_j, 4'h0} +: 16] <= sat16(sq_y);
            oc_or <= oc_or | oc; oc_and <= oc_and & oc;
            if (sq_s[1]) begin oc_or_d <= oc_or_d | oc; oc_and_d <= oc_and_d & oc; end
            else         begin oc_or_s <= oc_or_s | oc; oc_and_s <= oc_and_s & oc; end
            if (s_oor)  oor  <= 1'b1;
            if (s_band) band <= 1'b1;
            if (s_bya)  bya  <= 1'b1;
            if (s_byb)  byb  <= 1'b1;
            if (!(s_band || s_bya || s_byb)) bout <= 1'b0;
        end
        if (sq_v) begin                                 // the edge from the previous step
            if (sq_cl || sq_j != 2'd0) begin
                ed_x[sq_j - 1'b1]  <= (sq_x == pv_x);
                ed_y[sq_j - 1'b1]  <= (sq_y == pv_y);
                ed_dn[sq_j - 1'b1] <= ($signed(sq_y) > $signed(pv_y));
                ed_sd[{sq_j - 1'b1, 2'b00} +: 4] <= pv_oc & oc;
            end
            pv_x <= sq_x; pv_y <= sq_y; pv_oc <= oc;
        end
        if (rst) begin
            hs <= H_IDLE; rq_d <= 1'b0; cmd_pend <= 1'b0; sq_on <= 1'b0;
            m_blit <= 0; m_data <= 0; m_draw <= 0; m_bf0 <= 0; m_bf1 <= 0; m_bf2 <= 0;
            m_vblank <= 1'b0; m_b22 <= 1'b0;
            r_plane <= 0; r_pixel <= 0; r_patt <= 0; r_polyg <= 0; r_attr <= 0; r_rast <= 0; r_plot <= 0;
            a_rop <= 16'h0; acc_pick <= 1'b0;
            st_uns <= 1'b0; st_ovf <= 1'b0; st_tec <= 3'b000; st_blit <= 8'h00; st_draw <= 5'h00;
            slot <= 0; clipchk <= 24'h0;
        end else case (hs)
        H_IDLE: begin
            if (rq) rq_d <= 1'b1;
            if ((rq || rq_d) && !(we && cmd_pend)) begin
                rq_d <= 1'b0;
                hit  <= 1'b0;
                hs   <= H_DONE;                          // default: answer next cycle
                // a sequenced request starts with empty clip accumulators
                oc_or <= 4'h0; oc_and <= 4'hF; oc_or_s <= 4'h0; oc_and_s <= 4'hF;
                oc_or_d <= 4'h0; oc_and_d <= 4'hF; oor <= 1'b0; band <= 1'b0;
                bya <= 1'b0; byb <= 1'b0; bout <= 1'b1;
                if (!we) begin
                    // ---------------------------------------------------- reads
                    if (off == 10'h000) begin hit <= 1'b1; rd <= fhc; end
                    else if (off == A_MISC) begin hit <= 1'b1; rd <= misc_v; end
                    else if (off == A_STAT) begin hit <= 1'b1; rd <= stat_v; end
                    else if (off == A_RAST) begin hit <= 1'b1; rd <= rast_v; end
                    else if (off == A_CLIP) begin hit <= 1'b1; rd <= {8'h0, clipchk}; end
                    else if (off[11:6] == 6'b000010 && !off[3]) begin           // x0 y0 .. x3 y3
                        hit <= 1'b1;
                        rd  <= off[2] ? yr[off[5:4]] : xr[off[5:4]];
                    end else if (off[11:6] == 6'b000010) begin                  // z, colour: 0
                        hit <= 1'b1; rd <= 32'h0;
                    end else if ((off[11:4] == 8'h0C || off[11:4] == 8'h0D) && !off[3]) begin  // RASTEROFF, AUTOINC
                        hit <= 1'b1;
                        case ({off[4], off[2]})
                            2'b00: rd <= rox;  2'b01: rd <= roy;
                            2'b10: rd <= aix;  default: rd <= aiy;
                        endcase
                    end else if ((off[11:4] == 8'h0E || off[11:4] == 8'h0F) && !off[3]) begin  // clip window
                        hit <= 1'b1;
                        case ({off[2], off[4]})
                            2'b00: rd <= cminx;
                            2'b01: rd <= cmaxx;
                            2'b10: rd <= cminy;
                            default: rd <= cmaxy;
                        endcase
                    end else if (off == 10'h040 || off == 10'h041 || off == 10'h043) begin
                        hit <= 1'b1;                                            // 8-bit colours
                        rd  <= {24'h0, off[3] ? pmask_r : off[2] ? a_bcolor : a_fcolor};
                    end else if (off == 10'h047) begin                          // PATTALIGN
                        hit <= 1'b1; rd <= {12'h0, a_ax, 12'h0, a_ay};
                    end else if (off == A_DRAW || off == A_BLIT) begin
                        hit <= 1'b1;
                        if (busy) rd <= REFUSED;
                        else begin
                            // every slot, rotated so that the command's vertices come first,
                            // then the first again to close the ring of edges
                            hs <= H_SEQ; sq_on <= 1'b1; sq_c <= 0; sq_n <= 3'd5;
                            sq_purp <= (off == A_BLIT) ? 2'd1 : 2'd0;
                            // (every draw is the quadrilateral of the slots: the engine fills it)
                            sq_kind <= (off == A_BLIT) ? K_BLIT : K_POLY; sq_list <= 8'b11_10_01_00;
                        end
                    end
                end else begin
                    // ---------------------------------------------------- writes
                    if (off == A_MISC) begin
                        if (wd[21:20] != 0) m_blit  <= wd[21:20];
                        if (wd[18:17] != 0) m_data  <= wd[18:17];
                        if (wd[16:15] != 0) m_draw  <= wd[16:15];
                        if (wd[12]) m_bf0 <= 2'b01; else if (wd[13]) m_bf0 <= 2'b10;
                        if (wd[10]) m_bf1 <= 2'b01; else if (wd[11]) m_bf1 <= 2'b10;
                        if (wd[8])  m_bf2 <= 2'b01; else if (wd[9])  m_bf2 <= 2'b10;
                        if (wd[19]) m_vblank <= 1'b0;
                        m_b22 <= wd[22];
                        if (wd[6])  slot <= wd[5:4];
                    end
                    if (off == A_CLIP) clipchk <= wd[23:0];
                    if (off == A_STAT && wd[31]) acc_pick <= 1'b0;
                    if (off == A_STAT) st_ovf <= 1'b0;                  // any STATUS write
                    if (off == A_RAST) begin
                        if (wd[31:30] != 0) r_plane <= wd[31:30];
                        if (wd[29:28] != 0) r_pixel <= wd[29:28];
                        if (wd[27:26] != 0) r_patt  <= wd[27:26];
                        if (wd[25:24] != 0) r_polyg <= wd[25:24];
                        if (wd[23:22] != 0) r_attr  <= wd[23:22];
                        r_rast <= wd[17]; r_plot <= wd[16]; a_rop <= wd[15:0];
                    end
                    if (off[11:6] == 6'b000010 && !off[3]) begin      // x0 y0 .. x3 y3
                        if (off[2]) yr[off[5:4]] <= wd; else xr[off[5:4]] <= wd;
                    end
                    case (off)
                        10'h030: rox <= {{16{wd[15]}}, wd[15:0]};     // the GX keeps 16 bits
                        10'h031: roy <= {{16{wd[15]}}, wd[15:0]};
                        10'h034: aix <= {{24{wd[7]}}, wd[7:0]};       // and 8 here
                        10'h035: aiy <= {{24{wd[7]}}, wd[7:0]};
                        10'h038: a_cminx <= wd[15:0];
                        10'h039: a_cminy <= wd[15:0];
                        10'h03C: a_cmaxx <= wd[15:0];
                        10'h03D: a_cmaxy <= wd[15:0];
                        10'h040: a_fcolor <= wd[7:0];
                        10'h041: a_bcolor <= wd[7:0];
                        10'h043: pmask_r <= wd[7:0];
                        10'h044: pixmask_r <= wd;
                        10'h047: begin a_ax <= wd[19:16]; a_ay <= wd[3:0]; end
                        default: ;
                    endcase
                    if (off[11:5] == 7'b0001001)                      // 0x120..0x13C
                        a_pattern[(7 - off[4:2]) * 32 +: 32] <= wd;
                    if (off == A_FONT) begin                          // a row: x0, x1, y0
                        hs <= H_SEQ; sq_on <= 1'b1; sq_c <= 0; sq_n <= 3'd2;
                        sq_list <= 8'b00_00_01_00; sq_purp <= 2'd3; sq_kind <= K_FONT;
                        cmd_fw <= wd;
                    end
                    // ---- indexed coordinates
                    if (i_crd) begin
                        vb_q <= vbase; it_q <= it; rel_q <= i_rel; y_q <= i_y;
                        hs <= H_VTX;
                    end
                end
            end
        end
        H_SEQ: begin
            // one slot a clock through the shared slot mux
            sq_x <= xm; sq_y <= ym; sq_j <= sq_i; sq_s <= msel; sq_v <= 1'b1;
            sq_cl <= sq_c[2];
            sq_c <= sq_c + 1'b1;
            if (sq_c == sq_n - 1'b1) begin sq_on <= 1'b0; hs <= H_SEQ2; end
        end
        H_SEQ2: hs <= H_FIN;                            // the last clip test
        H_VTX: begin                                    // indexed x or y (i_crd)
            hs <= H_IDLE; ack <= 1'b1;
            for (k = 0; k < 4; k = k + 1)
                if ({1'b0, k[1:0] - slot} < fill) begin
                    if (y_q) yr[k] <= vsum; else xr[k] <= vsum;
                end
            if (it_q == P_RECT || !y_q) slot <= slot + 1'b1;
            // a relative write whose 32-bit signed add overflows (ABS + RASTEROFF does not set it)
            if (rel_q && wd[31] == vb_q[31] && vsum[31] != wd[31]) st_ovf <= 1'b1;
        end
        H_FIN: begin                                    // finish a sequenced request
            hs <= H_IDLE; ack <= 1'b1;
            case (sq_purp)
            2'd0, 2'd1: begin                           // DRAWSTATUS, BLITSTATUS
                rd <= {f_uns || st_ovf || (sq_purp == 2'd1 ? f_bsw : f_dsw), f_word};
                st_uns <= f_uns; st_tec <= tec_cl; st_blit <= f_word[15:8]; st_draw <= f_word[4:0];
                if (!f_uns && !st_ovf &&
                    (sq_purp == 2'd1 ? !(f_bsw || f_dst[2]) : !(f_dsw || f_draw[2]))) begin
                    // rectangle-shaped slots, or slots enclosing the window (the GX fills the
                    // window): K_RECT, which an inverted clip window clips differently
                    cmd_pend <= 1'b1; cmd_n <= 3'd4;
                    cmd_kind <= (sq_kind == K_POLY && (f_srt || f_ex)) ? K_RECT : sq_kind;
                end
            end
            default: if (!f_uns) begin                  // FONT: issue, then autoincrement
                // (with RASTEROP attr unsupported: neither, measured)
                cmd_pend <= 1'b1; cmd_kind <= K_FONT; cmd_n <= 3'd2;
                xr[0] <= xr[0] + aix; xr[1] <= xr[1] + aix;   // y1 stays (measured)
                yr[0] <= yr[0] + aiy;
            end
            endcase
        end
        default: begin                                  // H_DONE: plain access answered
            hs <= H_IDLE; ack <= 1'b1;
        end
        endcase
    end
endmodule
`default_nettype wire
