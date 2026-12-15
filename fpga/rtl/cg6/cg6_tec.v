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
// INTRNL1 writes the first, INTRNL0 the second. The engine's temporaries sit above DATA63.
//
// The engine: a 32x32 multiplier (four 18x18 DSPs, three clocks) feeding a block-floating
// accumulator that aligns, adds and normalises a byte at a time. The dot product of up to four
// terms is its only operation: COMMAND, MV, VDC and the divide's Goldschmidt reciprocal are
// sequences of dot products. A term's fetch and multiply overlap the previous term's
// accumulation (the front and back machines below).
//
// A COMMAND or an X write is acknowledged at once. The engine then runs (busy), and cg6_core
// holds every FBC and TEC access until it is done, autoload's FBC writes included.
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
    // a = |m|, a clock earlier
    function [31:0] to_flt(input [31:0] m, input [31:0] a, input [3:0] e);
        reg [3:0]  q;                                // the leading one's bit - 23
        reg [7:0]  x;
        reg [30:0] f;
        begin
            q = a[31] ? 4'd8 : a[30] ? 4'd7 : a[29] ? 4'd6 : a[28] ? 4'd5 : a[27] ? 4'd4 :
                a[26] ? 4'd3 : a[25] ? 4'd2 : a[24] ? 4'd1 : 4'd0;
            x = {4'h0, q} + {1'b0, e, 3'b000} + 8'd62;
            f = a[30:0] >> q;                        // the leading one (bit 23 + q) drops out
            if (m == 32'h0) to_flt = {1'b0, {1'b0, e, 3'b000} + {e[3], 7'h0}, 23'h0};
            else            to_flt = {m[31], x, f[22:0]};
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
    // 0-63 DATA00-63; 64-67 staged results; 68 Q (x' A), 69 R (1/w), 70 N, 71 D, 72 F, 73 W
    localparam [6:0] T_STG = 7'd64, T_Q = 7'd68, T_R = 7'd69, T_N = 7'd70, T_D = 7'd71,
                     T_F = 7'd72, T_W = 7'd73;
    // an operand: {const, address}; constants 0x80 zero, 0x81 1.0, 0x82 2.0
    localparam [7:0] K_ZERO = 8'h80, K_ONE = 8'h81, K_TWO = 8'h82;
    function [35:0] opnd(input [7:0] s, input [35:0] q);
        opnd = !s[7] ? q : s[1] ? {32'h02000000, 4'd8} : s[0] ? {32'h01000000, 4'd8} : 36'h0;
    endfunction

    (* ram_style = "block" *) reg [17:0] rfh [0:127];
    (* ram_style = "block" *) reg [17:0] rfl [0:127];
    reg  [6:0]  ra, wa;
    reg  [17:0] wdh, wdl, qh_m, ql_m, byd_h, byd_l;
    reg         weh, wel, by_h, by_l;
    integer ii;
    initial for (ii = 0; ii < 128; ii = ii + 1) begin rfh[ii] = 18'h0; rfl[ii] = 18'h0; end
    always @(posedge clk) begin
        if (weh) rfh[wa] <= wdh;
        if (wel) rfl[wa] <= wdl;
        qh_m <= rfh[ra];
        ql_m <= rfl[ra];
        by_h <= weh && wa == ra;           // read during a write: the new data
        by_l <= wel && wa == ra;
        byd_h <= wdh;
        byd_l <= wdl;
    end
    wire [17:0] qh = by_h ? byd_h : qh_m;
    wire [17:0] ql = by_l ? byd_l : ql_m;
    wire [31:0] qm = {qh[17:4], ql};
    wire [3:0]  qe = qh[3:0];
    wire [35:0] qv = {qm, qe};

    // ------------------------------------------------------------ the dot product's job
    localparam [1:0] J_CMD = 2'd0, J_MV = 2'd1, J_X = 2'd2;
    reg  [1:0]  j_kind;
    reg  [6:0]  j_dst;
    reg         j_flag, j_low;
    reg  [7:0]  xa0, xb0, xa1, xb1;       // J_X: term 0 and term 1
    reg         xn1;
    reg  [1:0]  ti;                       // the front's term: last first
    reg  [1:0]  jj;                       // column / entry / axis counter
    reg  [5:0]  jbA, jbB;                 // the column's operand bases
    reg  [1:0]  ck;                       // COMMANDk+1: A and C step k + 1
    reg         v_rel, v_r4;              // the vertex: relative, 4 rows
    reg  [1:0]  v_cols;                   // columns - 1
    reg  [2:0]  v_prim;
    wire [1:0]  c_m1 = cmd[31:30], c_n1 = cmd[29:28];          // rows - 1, columns - 1
    wire        jlow = (vdc[15:14] == 2'b10);                  // VDC 4 or 5: low products

    reg  [5:0]  ti_st;                    // ti (k + 1)
    always @* case (ck)
        2'd0: ti_st = {4'h0, ti};
        2'd1: ti_st = {3'h0, ti, 1'b0};
        2'd2: ti_st = (ti == 2'd0) ? 6'd0 : (ti == 2'd1) ? 6'd3 : (ti == 2'd2) ? 6'd6 : 6'd9;
        default: ti_st = {2'h0, ti, 2'b00};
    endcase

    reg  [7:0]  tA, tB;
    reg         tN;
    always @* begin
        tA = {2'b00, jbA + ti_st};
        tB = {2'b00, jbB + {4'h0, ti}};
        tN = cmd[{3'b110, ~ti}];
        if (j_kind == J_MV) begin
            tA = (v_rel && ti == {1'b1, v_r4}) ? 8'd4 + {6'h0, jj} : {2'b00, jbA + {4'h0, ti}};
            tN = 1'b0;
            case (ti)
            2'd0: tB = 8'd0;
            2'd1: tB = 8'd1;
            2'd2: tB = v_r4 ? (mv[12] ? 8'd2 : K_ZERO) : (mv[13] ? 8'd3 : K_ONE);
            default: tB = mv[13] ? 8'd3 : K_ONE;
            endcase
        end else if (j_kind == J_X) begin
            tA = ti[0] ? xa1 : xa0;
            tB = ti[0] ? xb1 : xb0;
            tN = ti[0] & xn1;
        end
    end

    // ------------------------------------------------------------ front: fetch, multiply
    localparam [3:0] F_IDLE = 4'd0, F_A = 4'd1, F_B = 4'd2, F_CA = 4'd3, F_CB = 4'd4,
                     F_M0 = 4'd5, F_M1 = 4'd6, F_M2 = 4'd7, F_PR = 4'd8;
    reg  [3:0]  fs;
    reg  [7:0]  fa, fb;
    reg         fneg, flast;
    reg  [35:0] oa, ob;                   // {M, E}
    wire signed [17:0] a_h = {{2{oa[35]}}, oa[35:20]}, a_l = {2'b00, oa[19:4]};
    wire signed [17:0] b_h = {{2{ob[35]}}, ob[35:20]}, b_l = {2'b00, ob[19:4]};
    reg  signed [35:0] pp_hh, pp_hl, pp_lh, pp_ll;
    reg  signed [34:0] mid;
    reg  [63:0] p;
    // the product: floored at bit 16, or a byte higher until it fits; low: the low 32 bits
    wire        p_f16 = (p[63:47] == {17{p[63]}});
    wire        p_f24 = sgn9(p[63:55]);
    reg  [5:0]  eab9, eab7;               // EA + EB - 9, - 7 (registered at F_M1)
    wire [31:0] p_mn  = p_f16 ? p[47:16] : p_f24 ? p[55:24] : p[63:32];
    wire [5:0]  p_en  = eab9 + (p_f16 ? 6'd0 : p_f24 ? 6'd1 : 6'd2);
    wire [31:0] p_ml  = fneg ? -p[31:0] : p[31:0];

    reg         pr_valid, pr_neg, pr_skip, pr_last;
    reg  [31:0] pr_m;
    reg  [5:0]  pr_e;
    reg  [7:0]  pr_fill;

    // ------------------------------------------------------------ back: accumulate
    localparam [2:0] B_IDLE = 3'd0, B_ADD = 3'd1, B_NM = 3'd2, B_FIN = 3'd3;
    reg  [2:0]  bs;
    reg         j_nonorm;                 // a conversion in that keeps M as it is
    reg  [31:0] acc, aacc, am_;
    reg  [3:0]  ae, ae_n;
    reg  [5:0]  se;
    reg  [31:0] s;
    reg  [7:0]  afill;
    reg         aneg, blast, x, dot_done;
    // align: the smaller exponent's operand shifted right, floored; dropped from 4 bytes down
    wire [3:0]  pe_w  = ewrap(pr_e);
    wire        a_up  = (acc == 32'h0) || (pe_w > ae);
    wire [3:0]  a_d   = a_up ? pe_w - ae : ae - pe_w;
    wire [31:0] a_src = a_up ? acc : pr_m;
    wire signed [31:0] a_sr = $signed(a_src) >>> {a_d[1:0], 3'b000};   // alone: arithmetic
    wire [31:0] a_sh  = (a_d[3:2] != 2'b00) ? 32'h0 : a_sr;
    // add; a sum that overflows goes a byte right
    wire [33:0] b_a   = {{2{aacc[31]}}, aacc};
    wire [33:0] b_m   = {{2{am_[31]}}, am_};
    wire [34:0] b_x   = {b_a, 1'b1} + {b_m ^ {34{aneg}}, aneg};  // a +- m, one carry chain
    wire [33:0] b_s   = b_x[34:1];
    wire        b_ovf = !(b_s[33:31] == 3'b000 || b_s[33:31] == 3'b111);
    wire        n_go  = (s != 32'h0) && sgn9(s[31:23]) && !j_nonorm;

    // ------------------------------------------------------------ the sequencer
    localparam [5:0] S_IDLE = 6'd0,  S_HR1 = 6'd1,  S_HR2 = 6'd2,  S_HR3 = 6'd3,  S_WDOT = 6'd4,
                     S_CMD = 6'd5,   S_CMDN = 6'd6, S_CM0 = 6'd7,  S_CM1 = 6'd8,  S_CM2 = 6'd9,
                     S_MV = 6'd10,   S_MVN = 6'd11, S_CL0 = 6'd12, S_CL1 = 6'd13, S_CL2 = 6'd14,
                     S_CL3 = 6'd15,  S_CL4 = 6'd16, S_CL5 = 6'd17, S_CL6 = 6'd18, S_CL7 = 6'd19,
                     S_VD0 = 6'd20,  S_VD1 = 6'd21, S_VD2 = 6'd22, S_VD3 = 6'd23,
                     S_RC0 = 6'd24,  S_RC1 = 6'd25, S_RC2 = 6'd26, S_RC3 = 6'd27, S_RC4 = 6'd28,
                     S_RC5 = 6'd29,  S_RC6 = 6'd30, S_RC7 = 6'd31, S_RC8 = 6'd32, S_RC9 = 6'd33,
                     S_RC10 = 6'd34, S_RC11 = 6'd35,
                     S_AU0 = 6'd36,  S_AU1 = 6'd37, S_AU2 = 6'd38, S_AU3 = 6'd39, S_AU4 = 6'd40,
                     S_VEND = 6'd41, S_AU5 = 6'd42, S_KW = 6'd43, S_HR4 = 6'd44,
                     S_RC1B = 6'd45, S_RC12 = 6'd46, S_RC13 = 6'd47;
    reg  [5:0]  st, ret, cret;
    reg  [5:0]  cdst, cstep;              // commit: DATA destination and its step
    reg  [1:0]  ccnt;                     // commit: entries - 1
    reg  [35:0] hq;                       // a host read's register
    reg  [35:0] cw, cv;                   // clip check: w, the point's coordinate
    reg  [7:0]  wsel;
    reg         c_lt, c_eq;
    reg  [1:0]  kw;
    reg  [5:0]  kret;
    reg  [31:0] ha;                       // hq's M negated: |M| for float out, R's sign
    reg  [31:0] rm;                       // the divide: w's mantissa made positive
    reg         r_neg, au8;
    reg  [1:0]  gsi;
    assign busy = (st != S_IDLE);

    // conversions in, done by the accumulator as a one-term sum: 0 integer (at E 11) and 1 16.16
    // (at E 9) normalised a byte at a time; 2 float: the significand shifted up 0..7 bits and
    // negated, E wrapped (out of range: an exception), not normalised; 3, 6, 7: M = v, E = 0.
    // The type is the vertex register's kind, or VDC's. 4 and 5 write their halves directly.
    wire [2:0]  wt  = is_vtx ? {1'b0, off[10:9]} : vdc[15:13];
    wire [8:0]  fk  = {1'b0, wd[30:23]} - 9'd62;
    wire [30:0] fm  = {7'h0, 1'b1, wd[22:0]} << fk[2:0];
    wire [32:0] hs = shout(hq[35:4], hq[3:0], (st == S_HR4 && vdc[15:13] == 3'd1) ? 4'd9 : 4'd11);

    // the clip check's comparisons, exact: the sign of v + w (v + 0 for z), then of v - w. The
    // operand with the smaller exponent is floored to the other's (all of it from 4 bytes down);
    // the bits it loses (sticky) decide when the rest comes to zero. Three stages on held inputs
    reg         k_z, k_sub, k_ab, k_st;
    reg  [3:0]  k_d;
    reg  [31:0] k_xs, k_ys;
    reg  [1:0]  k_res;                    // {negative, zero}
    wire [31:0] k_bm  = k_z ? 32'h0 : cw[35:4];
    wire [3:0]  k_be  = k_z ? cv[3:0] : cw[3:0];
    wire [31:0] k_xm  = k_ab ? k_bm : cv[35:4];                // the one shifted
    wire signed [31:0] k_xr = $signed(k_xm) >>> {k_d[1:0], 3'b000};
    wire [31:0] k_lost = k_xm & ~(32'hFFFFFFFF << {k_d[1:0], 3'b000});
    wire [34:0] k_x   = {{2{k_ys[31]}}, k_ys, 1'b1} + {{{2{k_xs[31]}}, k_xs} ^ {34{k_sub}}, k_sub};
    wire [33:0] k_t   = k_x[34:1];                               // y +- xs
    wire        k_zt  = (k_t == 34'h0) && !k_st;                 // y +- (xs + f), f > 0 iff sticky
    wire        k_nt  = k_t[33] || (k_t == 34'h0 && k_st && k_sub);
    always @(posedge clk) begin
        k_ab  <= (cv[3:0] >= k_be);                          // v up: w (or 0) is shifted
        k_d   <= (cv[3:0] >= k_be) ? cv[3:0] - k_be : k_be - cv[3:0];
        k_ys  <= k_ab ? cv[35:4] : k_bm;
        k_xs  <= (k_d[3:2] != 2'b00) ? {32{k_xm[31]}} : k_xr;
        k_st  <= (k_d[3:2] != 2'b00) ? (k_xm != 32'h0) : (k_lost != 32'h0);
        k_res <= (!k_ab && k_sub) ? {!k_nt && !k_zt, k_zt} : {k_nt, k_zt};   // v - w = -(w - v)
    end
    wire [1:0]  cmp_r = k_res;
    // its result for the axis jj: LT (v < -w, or v < 0), GT (v > w)
    wire        cw_pos = !cw[35];
    reg         en_lo, en_hi;
    always @* case (jj)
        2'd0: begin en_lo = clip[1];  en_hi = clip[0];  end
        2'd1: begin en_lo = clip[9];  en_hi = clip[8];  end
        default: begin en_lo = clip[17]; en_hi = clip[16]; end
    endcase
    wire        c_ltv = cw_pos ? (c_lt & en_lo) : (c_lt | c_eq | ~en_lo);
    wire        c_gtv = cw_pos ? (~(cmp_r[1] | cmp_r[0]) & en_hi) : (~cmp_r[1] | ~en_hi);
    wire [3:0]  c_acc = (c_ltv && c_gtv) ? 4'd8 : c_ltv ? 4'd4 : c_gtv ? 4'd1 : 4'd2;

    // the reciprocal's seed: w = d 2^x, i d's two bits after the leading one: (7 - i)/8 2^-x.
    // rm is shifted up until its leading one (bit L) is at 30, 30 - L times
    reg  [5:0]  s_t;                      // 24 - L: -6 (L = 30) up to 24, a step a shift
    reg  [5:0]  s_16e;                    // 16 - E
    wire [5:0]  s_adj = {{3{s_t[5]}}, s_t[5:3]};                // -1..3
    wire [9:0]  s_hi  = {7'h0, 3'd7 - {1'b0, rm[29:28]}} << s_t[2:0];
    wire [31:0] s_m   = {1'b0, s_hi, 21'h0};                    // (7 - i) at bit 21..28
    wire [3:0]  s_e   = ewrap(s_16e + s_adj);

    task dot(input [1:0] kind, input [2:0] n, input [6:0] dst, input flag, input low,
             input [7:0] a0, input [7:0] b0, input [7:0] a1, input [7:0] b1, input n1,
             input [5:0] r);
        begin
            j_kind <= kind; ti <= n[1:0] - 2'd1; j_dst <= dst; j_flag <= flag; j_low <= low;
            xa0 <= a0; xb0 <= b0; xa1 <= a1; xb1 <= b1; xn1 <= n1;
            acc <= 32'h0; ae <= 4'h0; x <= 1'b0; j_nonorm <= 1'b0;
            fs <= F_A; ret <= r; st <= S_WDOT;
        end
    endtask
    task rfw(input [6:0] a, input [35:0] v);           // write a whole register
        begin
            wa <= a; wdh <= {v[35:22], v[3:0]}; wdl <= v[21:4]; weh <= 1'b1; wel <= 1'b1;
        end
    endtask
    task commit(input [5:0] d, input [5:0] stp, input [1:0] cnt, input [5:0] r);
        begin
            cdst <= d; cstep <= stp; ccnt <= cnt; cret <= r; jj <= 2'd0; st <= S_CM0;
        end
    endtask

    // ha: |M| (host read, S_HR3) or R with w's sign (S_RC12), from hq
    wire        ha_n = (st == S_HR3) ? hq[35] : r_neg;
    always @(posedge clk) ha <= ha_n ? -hq[35:4] : hq[35:4];

    always @(posedge clk) begin
        ack <= 1'b0; weh <= 1'b0; wel <= 1'b0; dot_done <= 1'b0;
        if (rst) begin
            st <= S_IDLE; fs <= F_IDLE; bs <= B_IDLE; pr_valid <= 1'b0; al_req <= 1'b0;
            mv <= 16'h0; vdc <= 16'h0; clip <= 32'h0; cmd <= 32'h0;
        end else begin
            // ---------------------------------------------------- front
            case (fs)
            F_A:  begin ra <= tA[6:0]; fa <= tA; fb <= tB; fneg <= tN; flast <= (ti == 2'd0);
                        fs <= F_B; end
            F_B:  begin ra <= fb[6:0]; fs <= F_CA; end
            F_CA: begin oa <= opnd(fa, qv); fs <= F_CB; end
            F_CB: begin ob <= opnd(fb, qv); fs <= F_M0; end
            F_M0: begin
                pp_hh <= a_h * b_h; pp_hl <= a_h * b_l; pp_lh <= a_l * b_h; pp_ll <= a_l * b_l;
                fs <= F_M1;
            end
            F_M1: begin
                mid <= pp_hl + pp_lh;
                eab9 <= {2'b00, oa[3:0]} + {2'b00, ob[3:0]} - 6'd9;
                eab7 <= {2'b00, oa[3:0]} + {2'b00, ob[3:0]} - 6'd7;
                fs <= F_M2;
            end
            F_M2: begin p <= {pp_hh[31:0], pp_ll[31:0]} + {{13{mid[34]}}, mid, 16'h0}; fs <= F_PR; end
            F_PR: if (!pr_valid) begin
                pr_valid <= 1'b1;
                pr_m    <= j_low ? p_ml : p_mn;
                pr_e    <= j_low ? eab7 : p_en;
                pr_neg  <= j_low ? 1'b0 : fneg;
                pr_fill <= j_low ? p[31:24] : 8'h0;
                pr_skip <= (p == 64'h0);
                pr_last <= flast;
                if (flast) fs <= F_IDLE;
                else begin ti <= ti - 2'd1; fs <= F_A; end
            end
            default: ;
            endcase

            // ---------------------------------------------------- back
            case (bs)
            B_IDLE: if (pr_valid) begin
                pr_valid <= 1'b0;
                blast <= pr_last;
                if (pr_skip) bs <= pr_last ? B_FIN : B_IDLE;  // a zero operand: no part at all
                else begin
                    if (!inr(pr_e)) x <= 1'b1;               // the product's E out of range
                    aacc <= a_up ? a_sh : acc;
                    am_  <= a_up ? pr_m : a_sh;
                    ae_n <= a_up ? pe_w : ae;
                    aneg <= pr_neg;
                    afill <= pr_fill;
                    bs <= B_ADD;
                end
            end
            B_ADD: begin
                s  <= b_ovf ? {{6{b_s[33]}}, b_s[33:8]} : b_s[31:0];
                se <= {2'b00, ae_n} + {5'h0, b_ovf};
                bs <= B_NM;
            end
            B_NM: if (n_go) begin                            // normalise left a byte at a time
                s <= {s[23:0], afill}; afill <= 8'h0; se <= se - 6'd1;
            end else begin
                acc <= s;
                ae  <= ewrap(se);
                if (s != 32'h0 && !inr(se)) x <= 1'b1;
                bs  <= blast ? B_FIN : B_IDLE;
            end
            B_FIN: begin
                rfw(j_dst, (acc == 32'h0) ? 36'h0 : {acc, ae});
                if (j_flag && x) clip[31] <= 1'b1;
                dot_done <= 1'b1;
                bs <= B_IDLE;
            end
            default: bs <= B_IDLE;
            endcase

            // ---------------------------------------------------- sequencer
            case (st)
            S_IDLE: if (rq) begin
                hit <= 1'b0;
                if (!we) begin
                    if (off == A_MV)        begin rd <= {16'h0, mv};  hit <= 1'b1; ack <= 1'b1; end
                    else if (off == A_CLIP) begin rd <= clip_rd;      hit <= 1'b1; ack <= 1'b1; end
                    else if (off == A_VDC)  begin rd <= {16'h0, vdc}; hit <= 1'b1; ack <= 1'b1; end
                    else if (is_cmd)        begin rd <= cmd;          hit <= 1'b1; ack <= 1'b1; end
                    else if (is_data)       begin ra <= {1'b0, off[7:2]}; st <= S_HR1; end
                    else ack <= 1'b1;
                end else begin
                    ack <= 1'b1;
                    if (off == A_MV) mv <= wd[15:0] & 16'hF73F;
                    else if (off == A_CLIP) clip <= wd;
                    else if (off == A_VDC) vdc <= wd[15:0] & 16'hF13F;
                    else if (is_cmd) begin                     // COMMANDk+1
                        cmd <= wd; ck <= off[3:2];
                        jj <= 2'd0; jbA <= wd[21:16]; jbB <= wd[13:8];
                        st <= S_CMD;
                    end else if (is_data && vdc[15:14] == 2'b10) begin   // INTRNL0, INTRNL1
                        rfw({1'b0, off[7:2]}, {wd, wd[3:0]});
                        if (vdc[13]) wel <= 1'b0; else weh <= 1'b0;
                    end else if (is_data || is_vtx) begin      // DATAn, or DATA0c by the kind
                        j_dst <= is_data ? {1'b0, off[7:2]} : {5'h0, off[3:2]};
                        j_flag <= 1'b1; j_nonorm <= (wt[2:1] != 2'b00);
                        acc <= 32'h0; ae <= 4'h0; x <= 1'b0;
                        pr_valid <= 1'b1; pr_last <= 1'b1; pr_fill <= 8'h0;
                        pr_m    <= (wt == 3'd2) ? {1'b0, fm} : wd;
                        pr_e    <= (wt == 3'd2) ? fk[8:3] : (wt == 3'd0) ? 6'd11 : (wt == 3'd1) ? 6'd9 : 6'd0;
                        pr_neg  <= (wt == 3'd2) && wd[31];
                        pr_skip <= (wt == 3'd2) ? (wd[30:0] == 31'h0) : (wd == 32'h0);
                        ret <= S_IDLE; st <= S_WDOT;
                    end
                    if (is_vtx) begin
                        if (off[3:2] == 2'd2) mv[12] <= 1'b1;
                        if (off[3:2] == 2'd3) mv[13] <= 1'b1;
                        if (off[3:2] == 2'd0) begin            // X: transform the point
                            v_rel <= off[4]; v_prim <= off[8:6];
                            v_r4 <= mv[10]; v_cols <= mv[9:8];
                            jj <= 2'd0; jbA <= mv[5:0];
                            ret <= S_MV;                     // once x is in
                        end
                    end
                end
            end
            S_HR1: st <= S_HR2;
            S_HR2: begin hq <= qv; st <= S_HR3; end
            S_HR3: st <= S_HR4;
            S_HR4: begin
                case (vdc[15:13])
                3'd5: rd <= {hq[35:8], hq[3:0]};
                3'd0, 3'd1: begin rd <= hs[31:0]; if (hs[32]) clip[31] <= 1'b1; end
                3'd2: rd <= to_flt(hq[35:4], ha, hq[3:0]);
                default: rd <= hq[35:4];
                endcase
                hit <= 1'b1; ack <= 1'b1; st <= S_IDLE;
            end
            S_WDOT: if (dot_done) st <= ret;

            // ---- COMMANDk+1: C (1 x n) = A (1 x m) I B (m x n)
            S_CMD: dot(J_CMD, {1'b0, c_m1} + 3'd1, T_STG + {5'h0, jj}, 1'b1, jlow,
                       K_ZERO, K_ZERO, K_ZERO, K_ZERO, 1'b0, S_CMDN);
            S_CMDN: if (jj == c_n1) commit(cmd[5:0], {4'h0, ck} + 6'd1, c_n1, S_IDLE);
                    else begin jj <= jj + 2'd1; jbB <= jbB + {4'h0, c_m1} + 6'd1; st <= S_CMD; end
            // ---- commit: staged results into DATA, all reads before any write
            S_CM0: begin ra <= T_STG + {5'h0, jj}; st <= S_CM1; end
            S_CM1: st <= S_CM2;
            S_CM2: begin
                rfw({1'b0, cdst}, qv);
                cdst <= cdst + cstep;
                if (jj == ccnt) st <= cret;
                else begin jj <= jj + 2'd1; st <= S_CM0; end
            end

            // ---- the vertex: MV, clip check, VDC (and divide), autoload
            S_MV: dot(J_MV, v_r4 ? 3'd4 : 3'd3, T_STG + {5'h0, jj}, 1'b1, jlow,
                      K_ZERO, K_ZERO, K_ZERO, K_ZERO, 1'b0, S_MVN);
            S_MVN: if (jj == v_cols) commit(6'd4, 6'd1, v_cols, S_CL0);
                   else begin jj <= jj + 2'd1; jbA <= jbA + (v_r4 ? 6'd4 : 6'd3); st <= S_MV; end
            S_CL0: if (!clip[24]) st <= S_VD0;
                   else begin
                       wsel <= (v_cols == 2'd3) ? 8'd7 : mv[13] ? 8'd3 : K_ONE;
                       ra <= (v_cols == 2'd3) ? 7'd7 : 7'd3;
                       st <= S_CL1;
                   end
            S_CL1: st <= S_CL2;
            S_CL2: begin cw <= opnd(wsel, qv); jj <= 2'd0; st <= S_CL3; end
            S_CL3: if (jj > v_cols || jj == 2'd3) st <= S_VD0;
                   else begin ra <= 7'd4 + {5'h0, jj}; st <= S_CL4; end
            S_CL4: st <= S_CL5;
            S_CL5: begin cv <= qv; k_z <= (jj == 2'd2); k_sub <= 1'b0; kw <= 2'd0; st <= S_KW; kret <= S_CL6; end
            S_KW: begin kw <= kw + 2'd1; if (kw == 2'd2) st <= kret; end   // the comparator's stages
            S_CL6: begin
                c_lt <= cmp_r[1]; c_eq <= cmp_r[0];
                k_z <= 1'b0; k_sub <= 1'b1; kw <= 2'd0; st <= S_KW; kret <= S_CL7;
            end
            S_CL7: begin
                case (jj)
                2'd0: begin clip[3:2] <= {c_ltv, c_gtv};   clip[7:4] <= clip[7:4] | c_acc; end
                2'd1: begin clip[11:10] <= {c_ltv, c_gtv}; clip[15:12] <= clip[15:12] | c_acc; end
                default: begin clip[19:18] <= {c_ltv, c_gtv}; clip[23:20] <= clip[23:20] | c_acc; end
                endcase
                jj <= jj + 2'd1;
                st <= S_CL3;
            end
            S_VD0: if (!(vdc[12] || mv[15])) st <= S_AU0;
                   else begin jj <= 2'd0; jbA <= vdc[5:0]; st <= mv[15] ? S_RC0 : S_VD1; end
            S_VD1: if (mv[15])                     // the scale x' A; 2D: z's E z' left in DATA10
                       dot(J_X, 3'd1, (jj == 2'd2 && !vdc[8]) ? T_STG + 7'd2 : T_Q,
                           !(jj == 2'd2 && !vdc[8]), jlow,
                           {2'b00, jbA}, 8'd4 + {6'h0, jj}, K_ZERO, K_ZERO, 1'b0, S_VD2);
                   else
                       dot(J_X, 3'd2, T_STG + {5'h0, jj}, 1'b1, jlow,
                           {2'b00, jbA}, 8'd4 + {6'h0, jj}, {2'b00, jbA + 6'd1}, K_ONE, 1'b0, S_VD3);
            S_VD2: if (jj == 2'd2 && !vdc[8]) st <= S_VD3;
                   else dot(J_X, 3'd2, T_STG + {5'h0, jj}, 1'b1, jlow,
                            {1'b0, T_Q}, {1'b0, T_R}, {2'b00, jbA + 6'd1}, K_ONE, 1'b0, S_VD3);
            S_VD3: if (jj == ((vdc[8] || mv[15]) ? 2'd2 : 2'd1))
                       commit(6'd8, 6'd1, (vdc[8] || mv[15]) ? 2'd2 : 2'd1, S_AU0);
                   else begin jj <= jj + 2'd1; jbA <= jbA + 6'd2; st <= S_VD1; end

            // ---- 1/w (DATA07): Goldschmidt, three steps, in the TEC's own arithmetic
            S_RC0: begin ra <= 7'd7; st <= S_RC1; end
            S_RC1: st <= S_RC1B;
            S_RC1B: begin hq <= qv; st <= S_RC2; end
            S_RC2: begin
                r_neg <= hq[35];
                rm <= hq[35] ? ~hq[35:4] : hq[35:4]; s_t <= 6'h3A;          // -6
                s_16e <= 6'd16 - {2'b00, hq[3:0]};
                if (hq[35:4] == 32'h0) begin rfw(T_R, 36'h0); clip[31] <= 1'b1; st <= S_VD1; end
                else if (hq[35:4] == 32'hFFFFFFFF) begin rfw(T_R, 36'h0); st <= S_VD1; end
                else begin rfw(T_W, {hq[35] ? ~hq[35:4] : hq[35:4], hq[3:0]}); st <= S_RC3; end
            end
            S_RC3: if (!rm[30]) begin rm <= {rm[30:0], 1'b0}; s_t <= s_t + 6'd1; end
                   else begin rfw(T_N, {s_m, s_e}); gsi <= 2'd0; st <= S_RC4; end
            S_RC4: dot(J_X, 3'd1, T_D, 1'b1, 1'b0, {1'b0, T_W}, {1'b0, T_N}, K_ZERO, K_ZERO,
                       1'b0, S_RC5);
            S_RC5: dot(J_X, 3'd2, T_F, 1'b1, 1'b0, K_TWO, K_ONE, {1'b0, T_D}, K_ONE, 1'b1, S_RC6);
            S_RC6: dot(J_X, 3'd1, T_N, 1'b1, 1'b0, {1'b0, T_N}, {1'b0, T_F}, K_ZERO, K_ZERO,
                       1'b0, S_RC7);
            S_RC7: dot(J_X, 3'd1, T_D, 1'b1, 1'b0, {1'b0, T_D}, {1'b0, T_F}, K_ZERO, K_ZERO,
                       1'b0, S_RC8);
            S_RC8: if (gsi == 2'd2) st <= S_RC9;
                   else begin gsi <= gsi + 2'd1; st <= S_RC5; end
            S_RC9: begin ra <= T_N; st <= S_RC10; end
            S_RC10: st <= S_RC11;
            S_RC11: begin hq <= qv; st <= S_RC12; end
            S_RC12: st <= S_RC13;                            // ha <- +-M
            S_RC13: begin rfw(T_R, {ha, hq[3:0]}); st <= S_VD1; end

            // ---- autoload: y, then x, as integers into the FBC's ABS register
            S_AU0: if (!mv[14]) st <= S_VEND;
                   else begin
                       au8 <= vdc[12] | mv[15];
                       jj <= (v_cols != 2'd0 || vdc[12] || mv[15]) ? 2'd1 : 2'd0;
                       st <= S_AU1;
                   end
            S_AU1: begin ra <= (au8 ? 7'd8 : 7'd4) + {5'h0, jj}; st <= S_AU2; end
            S_AU2: st <= S_AU5;
            S_AU5: begin hq <= qv; st <= S_AU3; end
            S_AU3: begin
                al_wd <= hs[31:0];
                if (hs[32]) clip[31] <= 1'b1;
                al_off <= {1'b1, 2'b00, v_prim, 2'b00, jj};
                al_req <= 1'b1;
                st <= S_AU4;
            end
            S_AU4: if (al_ack) begin
                al_req <= 1'b0;
                if (jj == 2'd0) st <= S_VEND;
                else begin jj <= 2'd0; st <= S_AU1; end
            end
            S_VEND: begin mv[13:12] <= 2'b00; st <= S_IDLE; end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
