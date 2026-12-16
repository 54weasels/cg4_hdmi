`timescale 1ns/1ps
// cg6_tec.v - the TEC (+0x701000), the GX's transform engine, as measured on a real SBus GX.
//
// The reference is fpga/hosttest/cg6/analysis/tecmodel.py, and docs/cg6.md section 2 ("TEC
// arithmetic") has the rules. Offsets (cg6tec.h): 0x000 MV, 0x004 CLIPCHECK, 0x008 VDC,
// 0x010-0x01C COMMAND1-4, 0x100-0x1FC DATA00-63, 0x800-0xDFC the integer, fixed and float
// vertex registers (kind 0x200 apart, primitive 0x40, relative 0x10, coordinate 4).
//
// A data register is 36 bits: a 32-bit two's-complement mantissa M and a 4-bit exponent E, the
// value M 2^-24 256^(E-8). They live in BSRAM as two 18-bit halves, {M[31:18], E} and M[17:0]:
// INTRNL1 writes the first, INTRNL0 the second. The engine's temporaries sit above DATA63. The
// register file is kept twice, so a term reads both its operands in one clock.
//
// The engine computes dot products of up to four terms; COMMAND, MV, VDC and the divide's
// Goldschmidt reciprocal are all made of them. It is a pipeline, a term a clock:
//   I0 issue (operand addresses), I1 register file, I2 operands, I3-I4 the 32x32 product (four
//   18x18 DSPs), PR the product floored to 32 bits, then the block-floating accumulator:
//   B1 align, B2 add, B3 normalise (every byte step at once).
// B1 needs the previous term's B3 result, so a dot product's terms enter 3 clocks apart. Up to
// four dot products of one kind (a group: a COMMAND's or MV's columns, VDC's axes) are issued
// interleaved, term by term, each with its own accumulator context, so a group of 3 or 4 runs at
// a term a clock. A group's reads all happen before its first result is written (its last round
// is issued within 4 clocks, a result is written 10 later), so results go straight to their
// registers and still land after every read, as the GX's do (a COMMAND's C over its A or B, an MV
// matrix over DATA04-07).
//
// The divide is a chain of small groups, each on the last one's result: that result goes to a
// forwarding register too, and the next group starts as soon as it is sure to be there when read
// (its operand stage). The MV issues its last column (w) first, so the divide starts on it while
// the other columns finish; the scales (x' A) and the clip check go in the chain's gaps. The clip
// check has its own pipelined comparator, a comparison a clock, its operands fetched through the
// second read port in clocks the issue leaves free.
//
// A COMMAND or an X write is acknowledged at once. The engine then runs (busy), and cg6_core
// holds every FBC and TEC access until it is done, autoload's FBC writes included. The GX holds
// them too (a STATUS read after a vertex never shows BUSY: tectime.c); this engine is meant to
// be at least as fast as the GX's, so no access is held longer than on a GX.
//
// Not measured on the GX, so as tecmodel.py: the divide by a negative w (~w through the same
// steps, negated) and with fewer than 4 columns; a COMMAND whose C overlaps A or B (all reads
// first, then all writes: 6 of tdot's 1500 differ).
`default_nettype none
module cg6_tec (
    input  wire        clk,
    input  wire        rst,
    input  wire        rq,
    input  wire        we,
    input  wire [11:2] off,
    input  wire [31:0] wd,
    output reg         ack,
    output reg         hit,
    output reg  [31:0] rd,
    output wire        exc,                  // TEC exception: CLIPCHECK 31, FBC STATUS bit 30
    output wire        busy,                 // the engine runs: hold FBC and TEC accesses
    output reg         al_req,               // autoload: write al_wd to the FBC register al_off
    output reg  [11:2] al_off,
    output reg  [31:0] al_wd,
    input  wire        al_ack
);
    // ------------------------------------------------------------ number helpers
    function [3:0] ewrap(input [5:0] e);             // E out of 0..15: bits 2:0, bit 3 = e3 ^ e4
        ewrap = {e[3] ^ e[4], e[2:0]};
    endfunction
    function inr(input [5:0] e);                     // 0 <= e <= 15, e two's complement
        inr = (e[5:4] == 2'b00);
    endfunction
    function sgn9(input [8:0] v);                    // all nine bits equal
        sgn9 = (&v) | ~(|v);
    endfunction

    // integer (tg 11) or 16.16 (tg 9) out: {exception, M >>> 8 (tg - E)}; 0 from 4 bytes down;
    // above, the shift wraps mod 4 and it is an exception
    function [32:0] shout(input [31:0] m, input [3:0] e, input [3:0] tg);
        reg [5:0]  d;
        reg [31:0] r;
        begin
            d = {2'b00, tg} - {2'b00, e};
            r = $signed(m) >>> {d[1:0], 3'b000};
            shout = (!d[5] && d[4:2] != 3'b000) ? 33'h0 : {d[5], r};
        end
    endfunction

    // float out: the magnitude's leading one looked for in bits 31..23 only, the rest truncated.
    // a = |m|, a clock after m; what needs only m and e is ready by then: m == 0 (z), and
    // e + 7 and e + 8 for the exponent 8 e + 62 + q = 8 (e + 7 + (q >= 2)) + (q + 6) mod 8
    function [31:0] to_flt(input s, input [31:0] a, input [3:0] e, input z, input [4:0] e7,
                           input [4:0] e8);
        reg [3:0]  q;                                // the leading one's bit - 23
        reg [3:0]  q6;
        reg [30:0] f;
        begin
            q = a[31] ? 4'd8 : a[30] ? 4'd7 : a[29] ? 4'd6 : a[28] ? 4'd5 : a[27] ? 4'd4 :
                a[26] ? 4'd3 : a[25] ? 4'd2 : a[24] ? 4'd1 : 4'd0;
            q6 = q + 4'd6;
            f = a[30:0] >> q;                        // the leading one (bit 23 + q) drops out
            if (z) to_flt = {1'b0, e[3], e, 3'b000, 23'h0};
            else   to_flt = {s, (q >= 4'd2) ? e8 : e7, q6[2:0], f[22:0]};
        end
    endfunction


    // ------------------------------------------------------------ registers
    localparam [9:0] A_MV = 10'h000, A_CLIP = 10'h001, A_VDC = 10'h002;
    reg  [15:0] mv;                       // keeps 0xF73F; 12/13: the point has z/w
    reg  [15:0] vdc;                      // keeps 0xF13F
    reg  [31:0] clip;                     // 31 exception, 24 check on, 23:0 the per-axis bits
    reg  [31:0] cmd;                      // the last COMMAND written, any of the four
    wire        is_cmd  = (off[11:4] == 8'h01);
    wire        is_data = (off[11:8] == 4'h1);
    wire        is_vtx  = off[11] && off[10:9] != 2'b11;
    assign exc = clip[31];

    // CLIPCHECK 30:28 from the accumulated bits: hidden if an axis saw only LT or only GT;
    // else visible if at most one kind was seen over the three axes; else intersect
    wire [3:0]  ca0 = clip[7:4], ca1 = clip[15:12], ca2 = clip[23:20], cor = ca0 | ca1 | ca2;
    wire        chid = ca0 == 4'd4 || ca0 == 4'd1 || ca1 == 4'd4 || ca1 == 4'd1 ||
                       ca2 == 4'd4 || ca2 == 4'd1;
    wire [2:0]  cres = chid ? 3'd4 : ((cor & (cor - 4'd1)) == 4'h0) ? 3'd1 : 3'd2;
    wire [31:0] clip_rd = {clip[31], cres, 3'b000, clip[24:0]};

    // ------------------------------------------------------------ the register file (BSRAM)
    // 0-63 DATA00-63; temporaries: 68-70 Q (x' A, an axis each; 2D: 70 holds E z' for DATA10
    // until the others are in, as DATA10 may be one of their operands), 72 N, 73 D, 74 F (1/w's
    // steps)
    localparam [6:0] T_Q = 7'd68, T_N = 7'd72, T_D = 7'd73, T_F = 7'd74;
    // an operand: {const, address}; constants 0x80 zero, 0x81 1.0, 0x82 2.0, and for the
    // divide 0x83 the last marked result, 0x84 |w|, 0x85 the seed N, 0x86 R = 1/w (the last
    // marked result with w's sign); the last four are formed from registers that hold still
    localparam [7:0] K_ZERO = 8'h80, K_ONE = 8'h81, K_TWO = 8'h82, K_FWD = 8'h83, K_W = 8'h84,
                     K_N0 = 8'h85, K_R = 8'h86;
    reg  [35:0] fwd;                      // the last marked result
    // port A's operands: the register file, 1.0, 2.0, the seed N; port B's: the register file,
    // 0, 1.0, the last marked result, |w|, R
    function [35:0] opnd_a(input [7:0] s, input [35:0] q, input [35:0] n);
        if (!s[7]) opnd_a = q;
        else case (s[2:0])
            3'd1: opnd_a = {32'h01000000, 4'd8};
            3'd2: opnd_a = {32'h02000000, 4'd8};
            default: opnd_a = n;
        endcase
    endfunction
    function [35:0] opnd_b(input [7:0] s, input [35:0] q, input [35:0] f, input [35:0] w,
                           input [35:0] r);
        if (!s[7]) opnd_b = q;
        else case (s[2:0])
            3'd1: opnd_b = {32'h01000000, 4'd8};
            3'd3: opnd_b = f;
            3'd4: opnd_b = w;
            3'd6: opnd_b = r;
            default: opnd_b = 36'h0;
        endcase
    endfunction

    (* ram_style = "block" *) reg [17:0] rah [0:127];   // port A's copy
    (* ram_style = "block" *) reg [17:0] ral [0:127];
    (* ram_style = "block" *) reg [17:0] rbh [0:127];   // port B's copy
    (* ram_style = "block" *) reg [17:0] rbl [0:127];
    reg  [6:0]  raA, raB, wa;
    reg  [17:0] wdh, wdl, qah_m, qal_m, qbh_m, qbl_m, byd_h, byd_l;
    reg         weh, wel, bah, bal, bbh, bbl;
    integer ii;
    initial for (ii = 0; ii < 128; ii = ii + 1) begin
        rah[ii] = 18'h0; ral[ii] = 18'h0; rbh[ii] = 18'h0; rbl[ii] = 18'h0;
    end
    // the write port: a result (res, registered once after the accumulator) or the sequencer's
    // write (wa, wdh, wdl, weh, wel); never both in one clock
    reg         res_w;
    reg  [6:0]  res_a;
    reg  [35:0] res;
    wire        rf_weh = res_w | weh, rf_wel = res_w | wel;
    wire [6:0]  rf_wa  = res_w ? res_a : wa;
    wire [17:0] rf_wdh = res_w ? {res[35:22], res[3:0]} : wdh;
    wire [17:0] rf_wdl = res_w ? res[21:4] : wdl;
    always @(posedge clk) begin
        if (rf_weh) begin rah[rf_wa] <= rf_wdh; rbh[rf_wa] <= rf_wdh; end
        if (rf_wel) begin ral[rf_wa] <= rf_wdl; rbl[rf_wa] <= rf_wdl; end
        qah_m <= rah[raA]; qal_m <= ral[raA];
        qbh_m <= rbh[raB]; qbl_m <= rbl[raB];
        bah <= rf_weh && rf_wa == raA;     // read during a write: the new data
        bal <= rf_wel && rf_wa == raA;
        bbh <= rf_weh && rf_wa == raB;
        bbl <= rf_wel && rf_wa == raB;
        byd_h <= rf_wdh;
        byd_l <= rf_wdl;
    end
    wire [17:0] qah = bah ? byd_h : qah_m, qal = bal ? byd_l : qal_m;
    wire [17:0] qbh = bbh ? byd_h : qbh_m, qbl = bbl ? byd_l : qbl_m;
    wire [35:0] qa = {qah[17:4], qal, qah[3:0]};          // {M, E}
    wire [35:0] qb = {qbh[17:4], qbl, qbh[3:0]};

    // ------------------------------------------------------------ a group of dot products
    // the kinds: COMMAND's and MV's columns; VDC's x'' = A x' + B; the divide's scales Q = A x',
    // D = w N, F = 2 - D, N and D times F, and its finals x'' = Q R + B
    localparam [2:0] J_CMD = 3'd0, J_MV = 3'd1, J_VDC = 3'd2, J_Q = 3'd3, J_D0 = 3'd4,
                     J_F = 3'd5, J_ND = 3'd6, J_FIN = 3'd7;
    reg  [2:0]  g_kind;
    reg  [1:0]  g_si;                     // J_ND: the Goldschmidt step
    reg  [1:0]  g_n1, g_nd1;              // terms - 1, dot products - 1
    reg         g_low, g_mk, g_sh, g_rev; // VDC 4/5's low products; mark slot 0's last term;
                                          // the MV's (counted); slots in reverse
    reg  [1:0]  ck;                       // COMMANDk+1: A and C step k + 1
    reg         v_rel, v_r4;              // the vertex: relative, 4 rows
    reg  [1:0]  v_cols;                   // columns - 1
    reg  [2:0]  v_prim;
    wire        jlow = (vdc[15:14] == 2'b10);                  // VDC 4 or 5: low products

    // issue: rounds of one term of every dot product, last term first; a round takes at least
    // 3 clocks (the accumulator's loop), so groups of 1 or 2 leave gaps
    reg         i_busy;
    reg  [1:0]  i_ti, i_sl;               // the round's term, the slot in it (= dot product)
    wire [1:0]  i_rl = (g_nd1 == 2'd3) ? 2'd3 : 2'd2;          // a round's last slot
    wire        i_go = i_busy && (i_sl <= g_nd1);
    wire        i_free = !i_busy || (i_sl == i_rl && i_ti == 2'd0);   // a new group may start
    reg  [1:0]  i_d;                      // the slot's dot product (slots in reverse: nd1 first)
    reg  [5:0]  g_ba [0:3];               // a dot product's base: the MV's A, COMMAND's B

    reg  [5:0]  ti_st;                    // ti (k + 1)
    always @* case (ck)
        2'd0: ti_st = {4'h0, i_ti};
        2'd1: ti_st = {3'h0, i_ti, 1'b0};
        2'd2: ti_st = (i_ti == 2'd0) ? 6'd0 : (i_ti == 2'd1) ? 6'd3 : (i_ti == 2'd2) ? 6'd6 : 6'd9;
        default: ti_st = {2'h0, i_ti, 2'b00};
    endcase

    // a term's operands and destination, from the group's kind, the dot product and the term
    reg  [7:0]  tA, tB;
    reg         tN, tF;                   // the product negated; the result's exceptions count
    reg  [6:0]  tD;
    reg  [5:0]  cmul;                     // COMMAND: column d's C step, d (k + 1)
    wire [5:0]  vpa = vdc[5:0] + {3'b000, i_d, 1'b0};           // VDC's A for axis d, vp + 2d
    wire [5:0]  vpb = vdc[5:0] + {3'b000, i_d, 1'b1};           // and its B
    wire        ndn = (i_d == 2'd0) == (g_si == 2'd2);         // J_ND: this one is N
    always @* begin
        case (ck)
        2'd0: cmul = {4'h0, i_d};
        2'd1: cmul = {3'h0, i_d, 1'b0};
        2'd2: cmul = {3'h0, i_d, 1'b0} + {4'h0, i_d};
        default: cmul = {2'h0, i_d, 2'b00};
        endcase
        tA = {2'b00, cmd[21:16] + ti_st};
        tB = {2'b00, g_ba[i_d] + {4'h0, i_ti}};
        tN = cmd[{3'b110, ~i_ti}];
        tF = 1'b1;
        tD = {1'b0, cmd[5:0] + cmul};
        case (g_kind)
        J_MV: begin
            tA = (v_rel && i_ti == {1'b1, v_r4}) ? 8'd4 + {6'h0, i_d}
                                                 : {2'b00, g_ba[i_d] + {4'h0, i_ti}};
            tN = 1'b0;
            case (i_ti)
            2'd0: tB = 8'd0;
            2'd1: tB = 8'd1;
            2'd2: tB = v_r4 ? (mv[12] ? 8'd2 : K_ZERO) : (mv[13] ? 8'd3 : K_ONE);
            default: tB = mv[13] ? 8'd3 : K_ONE;
            endcase
            tD = 7'd4 + {5'h0, i_d};
        end
        J_VDC: begin                                         // A x' + B 1
            tA = {2'b00, i_ti[0] ? vpb : vpa}; tB = i_ti[0] ? K_ONE : 8'd4 + {6'h0, i_d};
            tN = 1'b0; tD = 7'd8 + {5'h0, i_d};
        end
        J_Q: begin                                           // 2D: E z' without an exception
            tA = {2'b00, vpa}; tB = 8'd4 + {6'h0, i_d};
            tN = 1'b0; tD = T_Q + {5'h0, i_d}; tF = !(i_d == 2'd2 && !vdc[8]);
        end
        J_D0: begin tA = K_N0; tB = K_W; tN = 1'b0; tD = T_D; end
        J_F: begin                                           // - 1 D, then 2 1
            tA = i_ti[0] ? K_ONE : K_TWO; tB = i_ti[0] ? K_FWD : K_ONE; tN = i_ti[0]; tD = T_F;
        end
        J_ND: begin                                          // N F (N0 the first time), D F
            tA = ndn ? ((g_si == 2'd0) ? K_N0 : {1'b0, T_N}) : {1'b0, T_D}; tB = K_FWD;
            tN = 1'b0; tD = ndn ? T_N : T_D;
        end
        J_FIN: begin                                         // Q R, then B 1
            tA = i_ti[0] ? {2'b00, vpb} : {1'b0, T_Q + {5'h0, i_d}}; tB = i_ti[0] ? K_ONE : K_R;
            tN = 1'b0; tD = 7'd8 + {5'h0, i_d};
        end
        default: ;
        endcase
    end
    // a term's tag: 1:0 context (= dot product), 2 first, 3 last, 10:4 destination, 11 flag,
    // 12 low products, 13 no normalising (conversions in), 14 marked: the result goes to fwd and
    // the next step may start on it, 15 an MV result (counted)
    localparam TW = 16;
    wire [TW-1:0] i_tag = {g_sh, g_mk && i_ti == 2'd0 && i_sl == 2'd0, 1'b0, g_low, tF,
                           tD, i_ti == 2'd0, i_ti == g_n1, i_d};

    // ------------------------------------------------------------ front: operands, product
    reg         v1, v2, v3, v4, v6;       // (6: I4, the product, before PR)
    reg  [TW-1:0] t1, t2, t3, t4, t6;
    reg         n1, n2, n3, n4, n6;       // the product negated
    reg  [7:0]  fa1, fb1, fa2, fb2;
    reg  [35:0] oa, ob;                   // {M, E}
    wire signed [17:0] a_h = {{2{oa[35]}}, oa[35:20]}, a_l = {2'b00, oa[19:4]};
    wire signed [17:0] b_h = {{2{ob[35]}}, ob[35:20]}, b_l = {2'b00, ob[19:4]};
    reg  signed [35:0] pp_hh, pp_hl, pp_lh, pp_ll;
    wire signed [34:0] mid = pp_hl + pp_lh;                  // the two middle products
    reg  [63:0] p;
    reg  [5:0]  e9_4, e9_6;               // EA + EB - 9
    // the product: floored at bit 16, or a byte higher until it fits; low: the low 32 bits
    wire        p_f16 = (p[63:47] == {17{p[63]}});
    wire        p_f24 = sgn9(p[63:55]);
    wire [31:0] p_mn  = p_f16 ? p[47:16] : p_f24 ? p[55:24] : p[63:32];
    wire [5:0]  p_en  = e9_6 + (p_f16 ? 6'd0 : p_f24 ? 6'd1 : 6'd2);
    wire [31:0] p_ml  = n6 ? -p[31:0] : p[31:0];

    reg         pr_v, pr_neg, pr_skip;
    reg  [31:0] pr_m;
    reg  [5:0]  pr_e;
    reg  [7:0]  pr_fill;
    reg  [TW-1:0] pr_t;

    // ------------------------------------------------------------ back: accumulate
    reg  [31:0] acc [0:3];                // a context per dot product of a group
    reg  [3:0]  ae  [0:3];
    reg  [3:0]  ax, az;                   // exception so far, sum zero
    // B1 align: the smaller exponent's operand shifted right, floored; dropped from 4 bytes down
    wire [1:0]  c1  = pr_t[1:0];
    wire        f1  = pr_t[2];
    wire [31:0] A1  = f1 ? 32'h0 : acc[c1];
    wire [3:0]  AE1 = f1 ? 4'h0 : ae[c1];
    wire        AZ1 = f1 | az[c1];
    wire        AX1 = !f1 & ax[c1];
    wire [3:0]  pe_w  = ewrap(pr_e);
    wire        a_up  = AZ1 || (pe_w > AE1);
    wire [3:0]  a_d   = a_up ? pe_w - AE1 : AE1 - pe_w;
    wire [31:0] a_src = a_up ? A1 : pr_m;
    wire signed [31:0] a_sr = $signed(a_src) >>> {a_d[1:0], 3'b000};   // alone: arithmetic
    wire [31:0] a_sh  = (a_d[3:2] != 2'b00) ? 32'h0 : a_sr;
    reg         b_v, aneg, bkeep, bx;
    reg  [TW-1:0] b_t;
    reg  [31:0] aacc, am_;
    reg  [3:0]  ae_n;
    reg  [7:0]  afill;
    // B2 add; a sum that overflows goes a byte right
    wire [33:0] b_a   = {{2{aacc[31]}}, aacc};
    wire [33:0] b_m   = {{2{am_[31]}}, am_};
    wire [34:0] b_x   = {b_a, 1'b1} + {b_m ^ {34{aneg}}, aneg};  // a +- m, one carry chain
    wire [33:0] b_s   = b_x[34:1];
    wire        b_ovf = !(b_s[33:31] == 3'b000 || b_s[33:31] == 3'b111);
    reg         c_v, ckeep, cx;
    reg  [TW-1:0] c_t;
    reg  [31:0] s;
    reg  [5:0]  se;
    reg  [7:0]  cfill;
    // B3 normalise: left a byte at a time while |M| < 2^23 (the fill byte first, then zeros),
    // all the steps at once: at most 4 (3 without a fill byte); none after an overflow
    wire        g1 = !c_t[13] && !ckeep && sgn9(s[31:23]) && (s[31] || s[22:0] != 23'h0);
    wire        g2 = sgn9(s[23:15]) && (s[23] || s[14:0] != 15'h0 || cfill != 8'h0);
    wire        g3 = sgn9(s[15:7])  && (s[15] || s[6:0] != 7'h0 || cfill != 8'h0);
    wire        g4 = sgn9({s[7:0], cfill[7]}) && (s[7] || cfill[6:0] != 7'h0);
    wire [2:0]  nk = !g1 ? 3'd0 : !g2 ? 3'd1 : !g3 ? 3'd2 : !g4 ? 3'd3 : 3'd4;
    reg  [31:0] ns;
    always @* case (nk)
        3'd0: ns = s;
        3'd1: ns = {s[23:0], cfill};
        3'd2: ns = {s[15:0], cfill, 8'h0};
        3'd3: ns = {s[7:0], cfill, 16'h0};
        default: ns = {cfill, 24'h0};
    endcase
    wire [5:0]  nse = se - {3'b000, nk};
    wire        nsz = (s == 32'h0);
    // a kept sum (a zero product) comes through as acc + 0, not normalised: the same M and E,
    // and zero as before (a context's zero flag is always acc == 0)
    wire [31:0] r_acc = ns;
    wire [3:0]  r_ae  = ewrap(nse);
    wire        r_az  = nsz;
    wire        r_ax  = cx | (!nsz && !inr(nse));
    wire [35:0] r_val = r_az ? 36'h0 : {r_acc, r_ae};
    wire [6:0]  r_dst = c_t[10:4];
    reg         res_s;                    // B4: one of the MV's results is in
    reg  [1:0]  res_si;

    reg  [3:0]  pending;                  // dot products issued, not yet written back
    reg         gd1, gd6;                 // the marked term has reached B1, I4
    wire        gw1 = gd1 || (pr_v && pr_t[14]);
    wire        gw6 = gd6 || (v6 && t6[14]);
    reg  [2:0]  mv_left;                  // the MV's columns not yet in
    reg         w3;                       // the MV's w (column 3) is in fwd
    wire        mv_done = (mv_left == 3'd0);
    wire        eng_idle = !i_busy && pending == 4'd0;

    // ------------------------------------------------------------ the clip check
    // the comparisons, exact: the sign of v + w (v + 0 for z), then of v - w. The operand with
    // the smaller exponent is floored to the other's (all of it from 4 bytes down); the bits it
    // loses (sticky) decide when the rest comes to zero. Three stages, a comparison a clock
    // Its operands come from the register file through port B, in clocks the issue leaves free:
    // w (DATA07 with 4 columns, else DATA03 if the point has w, else 1.0), then each axis's v
    // (DATA04-06), fetched while the one before is compared
    reg         cl_busy;
    reg  [2:0]  cl_k;                     // the comparison fed: axis k/2, then - w if k odd
    reg  [1:0]  cl_na1;                   // axes - 1
    reg  [1:0]  cl_fa;                    // the next axis to fetch
    reg         cl_fe, cl_fw;             // axes left to fetch; w to fetch
    reg         cl_vv, cl_wv;             // v, w are in
    reg         cf1, cf2, cf1w, cf2w;     // a fetch in flight (of w)
    reg  [35:0] cl_v, cl_w;
    wire [1:0]  cl_ax = cl_k[2:1];
    wire        cl_feed = cl_busy && cl_vv && cl_wv;
    wire        cl_fgo  = cl_busy && !i_go && !cf1 && !cf2 &&
                          (cl_fw || (cl_fe && (!cl_vv || (cl_feed && !cl_k[0]))));
    wire        cl_z  = (cl_ax == 2'd2) && !cl_k[0];
    // v and w hold until K2 has read them: the next v comes in 2 clocks after the axis's
    // first comparison is fed, at the earliest
    wire [3:0]  k_be0 = cl_z ? cl_v[3:0] : cl_w[3:0];
    reg         k1_v, k1_ab, k1_sub, k1_z, k2_v, k2_ab, k2_sub, k2_st, k3_v, k3_sub;
    reg  [1:0]  k1_ax, k2_ax, k3_ax;
    reg  [3:0]  k1_d;
    reg  [31:0] k2_ys, k2_xs;
    reg  [1:0]  k3_res;                   // {negative, zero}
    wire [31:0] k_bm  = k1_z ? 32'h0 : cl_w[35:4];
    wire [31:0] k_xm  = k1_ab ? k_bm : cl_v[35:4];            // the one shifted
    wire signed [31:0] k_xr = $signed(k_xm) >>> {k1_d[1:0], 3'b000};
    wire [31:0] k_lost = k_xm & ~(32'hFFFFFFFF << {k1_d[1:0], 3'b000});
    wire [34:0] k_x   = {{2{k2_ys[31]}}, k2_ys, 1'b1} + {{{2{k2_xs[31]}}, k2_xs} ^ {34{k2_sub}}, k2_sub};
    wire [33:0] k_t   = k_x[34:1];                               // y +- xs
    wire        k_zt  = (k_t == 34'h0) && !k2_st;                // y +- (xs + f), f > 0 iff sticky
    wire        k_nt  = k_t[33] || (k_t == 34'h0 && k2_st && k2_sub);
    reg         c_lt, c_eq;
    wire [1:0]  cmp_r = k3_res;
    // the axis's result: LT (v < -w, or v < 0), GT (v > w)
    wire        cw_pos = !cl_w[35];
    reg         en_lo, en_hi;
    always @* case (k3_ax)
        2'd0: begin en_lo = clip[1];  en_hi = clip[0];  end
        2'd1: begin en_lo = clip[9];  en_hi = clip[8];  end
        default: begin en_lo = clip[17]; en_hi = clip[16]; end
    endcase
    wire        c_ltv = cw_pos ? (c_lt & en_lo) : (c_lt | c_eq | ~en_lo);
    wire        c_gtv = cw_pos ? (~(cmp_r[1] | cmp_r[0]) & en_hi) : (~cmp_r[1] | ~en_hi);
    wire [3:0]  c_acc = (c_ltv && c_gtv) ? 4'd8 : c_ltv ? 4'd4 : c_gtv ? 4'd1 : 4'd2;

    // ------------------------------------------------------------ the sequencer
    localparam [4:0] S_IDLE = 5'd0,  S_HR1 = 5'd1,  S_HR2 = 5'd2,  S_HR3 = 5'd3,  S_HR4 = 5'd4,
                     S_WAIT = 5'd5,  S_MVW = 5'd6,  S_VDW = 5'd7,  S_RCQ = 5'd8,  S_RCZ = 5'd9,
                     S_RC3 = 5'd23,
                     S_RC4 = 5'd10,  S_RC6 = 5'd11, S_RC7 = 5'd12, S_RC8 = 5'd13,
                     S_FIN = 5'd15,  S_FINW = 5'd16, S_AUW = 5'd17, S_AU1 = 5'd18, S_AU2 = 5'd19,
                     S_AU3 = 5'd20,  S_AU4 = 5'd21, S_AU5 = 5'd22;
    reg  [4:0]  st;
    reg  [1:0]  jj;                       // autoload: the coordinate
    reg  [35:0] hq;                       // a register read by the sequencer
    reg  [31:0] ha;                       // |hq's M|, for float out
    reg  [31:0] rm;                       // the divide: w's mantissa made positive
    reg         r_neg, r_zero, st_z, au8;
    reg  [1:0]  gsi;                      // Goldschmidt step
    assign busy = (st != S_IDLE);

    // conversions in, done by the accumulator as a one-term sum: 0 integer (at E 11) and 1 16.16
    // (at E 9) normalised a byte at a time; 2 float: the significand shifted up 0..7 bits and
    // negated, E wrapped (out of range: an exception), not normalised; 3, 6, 7: M = v, E = 0.
    // The type is the vertex register's kind, or VDC's. 4 and 5 write their halves directly.
    wire [2:0]  wt  = is_vtx ? {1'b0, off[10:9]} : vdc[15:13];
    wire [8:0]  fk  = {1'b0, wd[30:23]} - 9'd62;
    wire [30:0] fm  = {7'h0, 1'b1, wd[22:0]} << fk[2:0];
    wire [32:0] hs = shout(hq[35:4], hq[3:0], (st == S_HR3 && vdc[15:13] == 3'd1) ? 4'd9 : 4'd11);
    reg  [32:0] hs_r;                     // host reads: hs and float out's parts, a clock ahead
    reg         hf_z;
    reg  [4:0]  hf_e7, hf_e8;

    // the reciprocal's seed: w = d 2^x, i d's two bits after the leading one: (7 - i)/8 2^-x.
    // rm's leading one is at L: s_t = 24 - L (the old loop's count of shifts, from -6). Its
    // byte is found as w comes in, with the two bits below that byte (s_w: the byte at 9:2);
    // the bit in it the clock after
    reg  [5:0]  s_t;
    reg  [1:0]  s_i;
    reg  [5:0]  s_16e;                    // 16 - E
    reg  [1:0]  s_b;
    reg  [9:0]  s_w;
    wire [31:0] w_r   = hq[35] ? ~hq[35:4] : hq[35:4];          // rm to be
    wire [1:0]  w_b   = (w_r[30:24] != 7'h0) ? 2'd3 : (w_r[23:16] != 8'h0) ? 2'd2 :
                        (w_r[15:8] != 8'h0) ? 2'd1 : 2'd0;
    wire [9:0]  w_win = (w_b == 2'd3) ? {1'b0, w_r[30:22]} : (w_b == 2'd2) ? w_r[23:14] :
                        (w_b == 2'd1) ? w_r[15:6] : {w_r[7:0], 2'b00};
    wire [2:0]  s_l3  = s_w[9] ? 3'd7 : s_w[8] ? 3'd6 : s_w[7] ? 3'd5 : s_w[6] ? 3'd4 :
                        s_w[5] ? 3'd3 : s_w[4] ? 3'd2 : s_w[3] ? 3'd1 : 3'd0;
    wire [5:0]  s_adj = {{3{s_t[5]}}, s_t[5:3]};                // -1..3
    wire [9:0]  s_hi  = {7'h0, 3'd7 - {1'b0, s_i}} << s_t[2:0];
    wire [31:0] s_m   = {1'b0, s_hi, 21'h0};                    // (7 - i) at bit 21..28
    wire [3:0]  s_e   = ewrap(s_16e + s_adj);
    // the divide's operands: |w| (with w's E), the seed N, R = 1/w
    wire [35:0] k_w = {rm, hq[3:0]};
    wire [35:0] k_n = {s_m, s_e};
    wire [35:0] k_r = r_zero ? 36'h0 : {r_neg ? -fwd[35:4] : fwd[35:4], fwd[3:0]};

    always @(posedge clk) ha <= hq[35] ? -hq[35:4] : hq[35:4];

    // the engine's and the sequencer's writes share the register file's port
    reg  [3:0]  p_inc;
    task rfw(input [6:0] a, input [35:0] v);           // write a whole register
        begin
            wa <= a; wdh <= {v[35:22], v[3:0]}; wdl <= v[21:4]; weh <= 1'b1; wel <= 1'b1;
        end
    endtask
    task grp(input [2:0] kind, input [1:0] tn1, input [1:0] nd1, input low, input mk);
        begin
            g_kind <= kind; g_si <= gsi; g_n1 <= tn1; g_nd1 <= nd1; g_low <= low; g_mk <= mk; g_sh <= 1'b0;
            g_rev <= 1'b0;
            i_busy <= 1'b1; i_ti <= tn1; i_sl <= 2'd0; i_d <= 2'd0;
            if (mk) begin gd1 <= 1'b0; gd6 <= 1'b0; end
            p_inc = p_inc + {2'b00, nd1} + 4'd1;
        end
    endtask
    task clip_go;                                      // the clip check, on the MV's results
        if (clip[24]) begin
            cl_na1 <= (v_cols == 2'd3) ? 2'd2 : v_cols;
            cl_k <= 3'd0; cl_busy <= 1'b1;
            cl_fa <= 2'd0; cl_fe <= 1'b1; cl_vv <= 1'b0;
            cl_fw <= (v_cols == 2'd3) || mv[13];
            cl_wv <= !((v_cols == 2'd3) || mv[13]);
            cl_w  <= {32'h01000000, 4'd8};
        end
    endtask
    task w_in;                                         // w (in hq) for the divide: R = 0 for 0, -1
        begin
            r_neg <= hq[35];
            rm <= w_r; s_b <= w_b; s_w <= w_win;
            s_16e <= 6'd16 - {2'b00, hq[3:0]};
            r_zero <= (w_r == 32'h0);
            if (hq[35:4] == 32'h0) clip[31] <= 1'b1;
            st <= (w_r == 32'h0) ? S_RCQ : S_RC4;
        end
    endtask
    task vend(input wait_cl);                          // the vertex is done, but for autoload
        if (wait_cl || mv[14]) st <= S_AUW;
        else begin mv[13:12] <= 2'b00; st <= S_IDLE; end
    endtask

    integer di;
    always @(posedge clk) begin
        ack <= 1'b0; weh <= 1'b0; wel <= 1'b0;
        p_inc = 4'h0;
        if (rst) begin
            st <= S_IDLE; i_busy <= 1'b0; pending <= 4'h0; gd1 <= 1'b0; gd6 <= 1'b0;
            cl_busy <= 1'b0; r_zero <= 1'b0; st_z <= 1'b0; mv_left <= 3'd0; w3 <= 1'b0;
            cf1 <= 1'b0; cf2 <= 1'b0;
            v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; v6 <= 1'b0;
            pr_v <= 1'b0; b_v <= 1'b0; c_v <= 1'b0; k1_v <= 1'b0; k2_v <= 1'b0; k3_v <= 1'b0;
            res_w <= 1'b0; res_s <= 1'b0;
            al_req <= 1'b0;
            mv <= 16'h0; vdc <= 16'h0; clip <= 32'h0; cmd <= 32'h0;
        end else begin
            // ---------------------------------------------------- issue
            if (i_busy) begin
                if (i_sl == i_rl) begin
                    i_sl <= 2'd0; i_d <= g_rev ? g_nd1 : 2'd0;
                    if (i_ti == 2'd0) i_busy <= 1'b0; else i_ti <= i_ti - 2'd1;
                end else begin
                    i_sl <= i_sl + 2'd1; i_d <= g_rev ? i_d - 2'd1 : i_d + 2'd1;
                end
            end
            v1 <= i_go;
            if (i_go) begin
                fa1 <= tA; fb1 <= tB; n1 <= tN; t1 <= i_tag;
                raA <= tA[6:0]; raB <= tB[6:0];
            end
            // ---------------------------------------------------- front
            v2 <= v1; fa2 <= fa1; fb2 <= fb1; n2 <= n1; t2 <= t1;      // I1: the register file
            v3 <= v2; n3 <= n2; t3 <= t2;                              // I2: the operands
            oa <= opnd_a(fa2, qa, k_n);
            ob <= opnd_b(fb2, qb, fwd, k_w, k_r);
            v4 <= v3; n4 <= n3; t4 <= t3;                              // I3
            pp_hh <= a_h * b_h; pp_hl <= a_h * b_l; pp_lh <= a_l * b_h; pp_ll <= a_l * b_l;
            e9_4 <= {2'b00, oa[3:0]} + {2'b00, ob[3:0]} - 6'd9;
            v6 <= v4; n6 <= n4; t6 <= t4; e9_6 <= e9_4;                // I4: two carry chains
            if (v6 && t6[14]) gd6 <= 1'b1;
            p <= {pp_hh[31:0], pp_ll[31:0]} + {{13{mid[34]}}, mid, 16'h0};
            pr_v <= v6;                                                // PR
            if (v6) begin
                pr_m    <= t6[12] ? p_ml : p_mn;
                pr_e    <= t6[12] ? e9_6 + 6'd2 : p_en;          // low: EA + EB - 7
                pr_neg  <= t6[12] ? 1'b0 : n6;
                pr_fill <= t6[12] ? p[31:24] : 8'h0;
                pr_skip <= (p == 64'h0);
                pr_t    <= t6;
            end
            // ---------------------------------------------------- back
            b_v <= pr_v;                                               // B1
            if (pr_v) begin
                b_t <= pr_t; bkeep <= pr_skip;                         // a zero operand: no part
                aacc <= (a_up && !pr_skip) ? a_sh : A1;
                am_  <= pr_skip ? 32'h0 : a_up ? pr_m : a_sh;
                ae_n <= (a_up && !pr_skip) ? pe_w : AE1;
                aneg <= pr_neg && !pr_skip; afill <= pr_fill;
                bx <= AX1 | (!pr_skip && !inr(pr_e));                  // the product's E out of range
                if (pr_t[14]) gd1 <= 1'b1;
            end
            c_v <= b_v;                                                // B2
            if (b_v) begin
                c_t <= b_t; ckeep <= bkeep; cx <= bx;
                cfill <= afill;
                s  <= b_ovf ? {{6{b_s[33]}}, b_s[33:8]} : b_s[31:0];
                se <= {2'b00, ae_n} + {5'h0, b_ovf};
            end
            if (c_v) begin                                             // B3
                acc[c_t[1:0]] <= r_acc; ae[c_t[1:0]] <= r_ae;
                ax[c_t[1:0]] <= r_ax; az[c_t[1:0]] <= r_az;
                if (c_t[3]) begin                                      // the dot product's result
                    res <= r_val; res_a <= r_dst; res_si <= c_t[1:0];
                    if (c_t[14]) fwd <= r_val;
                    if (c_t[11] && r_ax) clip[31] <= 1'b1;
                end
            end
            // B4: the result into the register file (the port's mux, above); the MV's counted
            res_w <= c_v && c_t[3];
            res_s <= c_v && c_t[3] && c_t[15];
            if (res_s) begin
                mv_left <= mv_left - 3'd1;
                if (res_si == 2'd3) w3 <= 1'b1;                // the MV's w, marked: in fwd
            end

            // ---------------------------------------------------- the clip check
            cf1 <= cl_fgo; cf1w <= cl_fw;                              // fetch
            cf2 <= cf1; cf2w <= cf1w;
            if (cl_fgo) begin
                raB <= cl_fw ? ((v_cols == 2'd3) ? 7'd7 : 7'd3) : 7'd4 + {5'h0, cl_fa};
                if (cl_fw) cl_fw <= 1'b0;
                else begin cl_fa <= cl_fa + 2'd1; if (cl_fa == cl_na1) cl_fe <= 1'b0; end
            end
            if (cl_feed) begin
                cl_k <= cl_k + 3'd1;
                if (cl_k[0]) cl_vv <= 1'b0;                            // both comparisons fed
            end
            if (cf2) begin
                if (cf2w) begin cl_w <= qb; cl_wv <= 1'b1; end
                else begin cl_v <= qb; cl_vv <= 1'b1; end
            end
            k1_v <= cl_feed;                                           // K1
            k1_ab  <= (cl_v[3:0] >= k_be0);
            k1_d   <= (cl_v[3:0] >= k_be0) ? cl_v[3:0] - k_be0 : k_be0 - cl_v[3:0];
            k1_z   <= cl_z; k1_sub <= cl_k[0]; k1_ax <= cl_ax;
            k2_v <= k1_v; k2_ab <= k1_ab; k2_sub <= k1_sub; k2_ax <= k1_ax;   // K2
            k2_ys  <= k1_ab ? cl_v[35:4] : k_bm;
            k2_xs  <= (k1_d[3:2] != 2'b00) ? {32{k_xm[31]}} : k_xr;
            k2_st  <= (k1_d[3:2] != 2'b00) ? (k_xm != 32'h0) : (k_lost != 32'h0);
            k3_v <= k2_v; k3_sub <= k2_sub; k3_ax <= k2_ax;           // K3
            k3_res <= (!k2_ab && k2_sub) ? {!k_nt && !k_zt, k_zt} : {k_nt, k_zt};   // v - w = -(w - v)
            if (k3_v) begin
                if (!k3_sub) begin c_lt <= cmp_r[1]; c_eq <= cmp_r[0]; end
                else begin
                    case (k3_ax)
                    2'd0: begin clip[3:2] <= {c_ltv, c_gtv};   clip[7:4] <= clip[7:4] | c_acc; end
                    2'd1: begin clip[11:10] <= {c_ltv, c_gtv}; clip[15:12] <= clip[15:12] | c_acc; end
                    default: begin clip[19:18] <= {c_ltv, c_gtv}; clip[23:20] <= clip[23:20] | c_acc; end
                    endcase
                    if (k3_ax == cl_na1) cl_busy <= 1'b0;
                end
            end

            // ---------------------------------------------------- sequencer
            case (st)
            S_IDLE: if (rq) begin
                hit <= 1'b0;
                if (!we) begin
                    if (off == A_MV)        begin rd <= {16'h0, mv};  hit <= 1'b1; ack <= 1'b1; end
                    else if (off == A_CLIP) begin rd <= clip_rd;      hit <= 1'b1; ack <= 1'b1; end
                    else if (off == A_VDC)  begin rd <= {16'h0, vdc}; hit <= 1'b1; ack <= 1'b1; end
                    else if (is_cmd)        begin rd <= cmd;          hit <= 1'b1; ack <= 1'b1; end
                    else if (is_data)       begin raA <= {1'b0, off[7:2]}; st <= S_HR1; end
                    else ack <= 1'b1;
                end else begin
                    ack <= 1'b1;
                    if (off == A_MV) mv <= wd[15:0] & 16'hF73F;
                    else if (off == A_CLIP) clip <= wd;
                    else if (off == A_VDC) vdc <= wd[15:0] & 16'hF13F;
                    else if (is_cmd) begin                     // COMMANDk+1: C (1 x n) = A (1 x m) I B (m x n)
                        cmd <= wd; ck <= off[3:2];
                        for (di = 0; di < 4; di = di + 1)      // column j: B + j m, to C + j (k + 1)
                            g_ba[di] <= wd[13:8] + di[5:0] * ({4'h0, wd[31:30]} + 6'd1);
                        grp(J_CMD, wd[31:30], wd[29:28], jlow, 1'b0);
                        st <= S_WAIT;
                    end else if (is_data && vdc[15:14] == 2'b10) begin   // INTRNL0, INTRNL1
                        rfw({1'b0, off[7:2]}, {wd, wd[3:0]});
                        if (vdc[13]) wel <= 1'b0; else weh <= 1'b0;
                    end else if (is_data || is_vtx) begin      // DATAn, or DATA0c by the kind
                        pr_v <= 1'b1; p_inc = p_inc + 4'd1;    // into the accumulator as is
                        pr_t <= {2'b00, wt[2:1] != 2'b00, 1'b0, 1'b1,
                                 is_data ? {1'b0, off[7:2]} : {5'h0, off[3:2]}, 1'b1, 1'b1, 2'd0};
                        pr_fill <= 8'h0;
                        pr_m    <= (wt == 3'd2) ? {1'b0, fm} : wd;
                        pr_e    <= (wt == 3'd2) ? fk[8:3] : (wt == 3'd0) ? 6'd11 : (wt == 3'd1) ? 6'd9 : 6'd0;
                        pr_neg  <= (wt == 3'd2) && wd[31];
                        pr_skip <= (wt == 3'd2) ? (wd[30:0] == 31'h0) : (wd == 32'h0);
                        st <= S_WAIT;
                    end
                    if (is_vtx) begin
                        if (off[3:2] == 2'd2) mv[12] <= 1'b1;
                        if (off[3:2] == 2'd3) mv[13] <= 1'b1;
                        if (off[3:2] == 2'd0) begin            // X: transform the point
                            v_rel <= off[4]; v_prim <= off[8:6];
                            v_r4 <= mv[10]; v_cols <= mv[9:8];
                            // the columns, a dot product each, to DATA04-07; x (term
                            // 0) is read last, when its conversion is in. The last column
                            // first: the divide starts on w
                            for (di = 0; di < 4; di = di + 1)  // column j: A + j rows
                                g_ba[di] <= mv[5:0] + di[5:0] * (mv[10] ? 6'd4 : 6'd3);
                            grp(J_MV, mv[10] ? 2'd3 : 2'd2, mv[9:8], jlow, 1'b1);
                            g_sh <= 1'b1; g_rev <= 1'b1; i_d <= mv[9:8];
                            mv_left <= {1'b0, mv[9:8]} + 3'd1; w3 <= 1'b0;
                            st <= S_MVW;
                        end
                    end
                end
            end
            S_HR1: st <= S_HR2;
            S_HR2: begin hq <= qa; st <= S_HR3; end
            S_HR3: begin
                hs_r <= hs; hf_z <= (hq[35:4] == 32'h0);
                hf_e7 <= {1'b0, hq[3:0]} + 5'd7; hf_e8 <= {1'b0, hq[3:0]} + 5'd8;
                st <= S_HR4;
            end
            S_HR4: begin
                case (vdc[15:13])
                3'd5: rd <= {hq[35:8], hq[3:0]};
                3'd0, 3'd1: begin rd <= hs_r[31:0]; if (hs_r[32]) clip[31] <= 1'b1; end
                3'd2: rd <= to_flt(hq[35], ha, hq[3:0], hf_z, hf_e7, hf_e8);
                default: rd <= hq[35:4];
                endcase
                hit <= 1'b1; ack <= 1'b1; st <= S_IDLE;
            end
            S_WAIT: if (eng_idle) st <= S_IDLE;

            // ---- the vertex: MV, then the clip check beside VDC (and the divide), autoload
            S_MVW: begin
                if (!i_busy) raA <= 7'd7;                // DATA07, w for the divide when not written now
                if (mv[15]) begin
                    if (v_cols == 2'd3) begin                // the MV's w, marked: in fwd before w3
                        if (w3) w_in; else hq <= fwd;
                    end else if (mv_done) begin hq <= qa; st <= S_RC3; end
                end else if (mv_done) begin
                    clip_go;
                    if (vdc[12]) begin
                        grp(J_VDC, 2'd1, vdc[8] ? 2'd2 : 2'd1, jlow, 1'b0);   // x'' = A x' + B
                        st <= S_VDW;
                    end else vend(clip[24]);
                end
            end
            S_VDW: if (eng_idle) vend(cl_busy);

            // ---- 1/w (DATA07): Goldschmidt, three steps, in the TEC's own arithmetic
            S_RC3: w_in;
            S_RC4: begin
                s_t <= 6'd24 - {1'b0, s_b, s_l3};
                s_i <= {s_w[{1'b0, s_l3} + 4'd1], s_w[{1'b0, s_l3}]};
                st <= S_RC6;
            end
            S_RC6: if (i_free) begin                             // D = w N
                grp(J_D0, 2'd0, 2'd0, 1'b0, 1'b1);
                gsi <= 2'd0;
                st <= S_RCQ;
            end
            // the scales x' A, once the MV is all in (the divide needs nothing of them), and
            // the clip check; 2D: z's E z' waits in 70 for DATA10, without an exception
            S_RCQ: if (i_free && mv_done) begin
                clip_go;
                grp(J_Q, 2'd0, 2'd2, jlow, 1'b0);
                st <= r_zero ? S_RCZ : S_RC7;
            end
            S_RCZ: if (eng_idle) begin st_z <= 1'b1; st <= S_FIN; end   // the scales are in
            S_RC7: if (gw1) begin                                // F = 2 - D
                grp(J_F, 2'd1, 2'd0, 1'b0, 1'b1);
                st <= S_RC8;
            end
            S_RC8: if (gw1) begin                                // N = N F, D = D F
                // slot 0 is marked: D for the next F, the last time N (R is made from it)
                grp(J_ND, 2'd0, 2'd1, 1'b0, 1'b1);
                if (gsi == 2'd2) st <= S_FIN;
                else begin gsi <= gsi + 2'd1; st <= S_RC7; end
            end
            // x'' = (A x') R + B; 2D: not z. R is read in the second round, 6 clocks after the
            // start: N3 is in fwd 3 clocks after it leaves I4 (or R is 0 when 1/w is)
            S_FIN: if (i_free && (gw6 || st_z)) begin
                grp(J_FIN, 2'd1, vdc[8] ? 2'd2 : 2'd1, jlow, 1'b0);
                st <= S_FINW;
            end
            S_FINW: begin
                if (!i_busy) raA <= T_Q + 7'd2;
                if (eng_idle) begin
                if (!vdc[8]) rfw(7'd10, qa);                    // 2D: E z' to DATA10, now
                st_z <= 1'b0; r_zero <= 1'b0;
                vend(cl_busy);
                end
            end

            // ---- autoload: y, then x, as integers into the FBC's ABS register
            S_AUW: if (!cl_busy) begin
                if (!mv[14]) begin mv[13:12] <= 2'b00; st <= S_IDLE; end
                else begin
                    au8 <= vdc[12] | mv[15];
                    jj <= (v_cols != 2'd0 || vdc[12] || mv[15]) ? 2'd1 : 2'd0;
                    st <= S_AU1;
                end
            end
            S_AU1: begin raA <= (au8 ? 7'd8 : 7'd4) + {5'h0, jj}; st <= S_AU2; end
            S_AU2: st <= S_AU5;
            S_AU5: begin hq <= qa; st <= S_AU3; end
            S_AU3: begin
                al_wd <= hs[31:0];
                if (hs[32]) clip[31] <= 1'b1;
                al_off <= {1'b1, 2'b00, v_prim, 2'b00, jj};
                al_req <= 1'b1;
                st <= S_AU4;
            end
            S_AU4: if (al_ack) begin
                al_req <= 1'b0;
                if (jj == 2'd0) begin mv[13:12] <= 2'b00; st <= S_IDLE; end
                else begin jj <= 2'd0; st <= S_AU1; end
            end
            default: st <= S_IDLE;
            endcase

            pending <= pending + p_inc - {3'b000, c_v && c_t[3]};
`ifdef SIM
            if (res_w && (weh || wel)) $display("%t cg6_tec: the sequencer and a result want the register file at once", $time);
            if (p_inc != 4'h0 && !i_free) $display("%t cg6_tec: a group started while one is issued", $time);
`endif
        end
    end
`ifdef SIM
    // +tecbusy: each busy period's length in clocks, from the write that starts it
    integer bz_n;
    reg     bz_on, bz_pr;
    initial begin bz_n = 0; bz_pr = $test$plusargs("tecbusy"); bz_on = 1'b0; end
    always @(posedge clk) begin
        if (busy) bz_n = bz_n + 1;
        else if (bz_n != 0) begin
            if (bz_pr) $display("%t cg6_tec: busy %0d clocks", $time, bz_n);
            bz_n = 0;
        end
    end
`endif
endmodule
`default_nettype wire
