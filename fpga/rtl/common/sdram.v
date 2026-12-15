`timescale 1ns/1ps
// sdram.v - controller for the GW2AR-18's in-package 64 Mbit SDR SDRAM (2M x 32, 4 banks,
// 2048 rows x 256 columns).
//
// The SDRAM clock pin is clk_sd (clk shifted in phase by the PLL, leading by 90 deg, see top.v)
// through an ODDR. The capture flip-flops are fabric cells, so each DQ bit has its own routing
// delay.
//
// RD_LAT is measured, not derived: the DQ pins hold the data of a READ registered at clk edge t
// when sampled at edge t+3. Bench, 3/60, 2026-12-11 (hosttest/cg4dbg reads back the words the
// video fetch got): the derivation (SDRAM samples the command at edge t+1, CL 2, so t+4)
// captured the next READ's word in every burst, and every video word showed one slot early. A
// single read still came out right at t+4, because the released bus holds the last value, so
// the host tests never saw it. Why the data comes a clock earlier than derived is not pinned
// down; the phase of the clock pin after the ODDR is the likely suspect. Recheck with
// `cg4dbg test` if the clock or its phase changes; dbg_alat/dbg_blat move each port's capture
// by a clock from the Sun (cg4_core CTL register).
//
// Mode register: burst length 1, CL 2. A burst is a READ every clock within one open row,
// the last one with auto-precharge.
//
// Ports, one transfer at a time. Priority: refresh > A > B, except that with B_WAIT a B request
// that has waited B_WAIT clocks goes before A.
//   A: single 32-bit word with byte enables (host accesses from p4_bus); with A_BURST, a burst
//      of 1..32 words that must not cross a 256-word row (the CG6's drawing engine)
//   B: read burst of 1..32 words that must not cross a 256-word row (video line fetch)
// Word address w[18:0]: column = w[7:0], bank = w[9:8], row = w[18:10].
`default_nettype none
module sdram #(
    parameter CLK_MHZ = 81,
    parameter RD_LAT  = 3,               // see above: measured
    parameter T_RCD   = 2,               // ACT -> READ/WRITE, clocks
    parameter T_RP    = 2,               // precharge -> next ACT
    parameter T_RC    = 6,               // ACT -> ACT
    parameter T_WR    = 2,               // last write -> precharge
    parameter T_RFC   = 7,               // REFRESH -> next command
    parameter REFI    = 7 * CLK_MHZ,     // 7 us between refreshes (spec: 4096 per 64 ms)
    // 0 (CG4): A always first. Its only A client is the host, which leaves gaps.
    // N (CG6): the drawing engine shares A and asks again within two clocks of each word, so
    //   with A always first a long blit or fill starved the video fetch for its whole length:
    //   on the 3/60 the screen flickered at every console scroll (2026-12-13; tb_cg6 measures a
    //   3658-clock fetch for an 1458-clock line). With N, each burst of a line fetch waits at
    //   most N clocks plus about 54 (the A access under way, the burst), so the 9 bursts of an
    //   18 us line (1458 clocks, 1152x900, the tightest mode) take at most about 9N + 490.
    //   cg6_core uses 64: at most about 1066 on paper, 727 measured under a full-width blit.
    //   The cost: an engine command that meets a line fetch runs longer. A host write held
    //   behind it must stay well inside the 3/60's bus timeout, about 3.2 us (64 CPU clocks
    //   in state S5, U107 of the 3/60; docs/cg6.md), which single-word engine accesses did
    //   not (FONT rows up to 5.7 us): hence A_BURST.
    parameter B_WAIT = 0,
    // 0 (CG4): A is one word. 1 (CG6): A moves a_len words (1..32, within one 256-word row) in
    //   one burst, a READ or WRITE every clock as B does; a_rvalid marks each word read,
    //   a_wtake each word written, and a_ack comes with the last word either way.
    parameter A_BURST = 0
) (
    input  wire        clk,
    input  wire        clk_sd,           // clk shifted in phase, for the SDRAM clock pin only
    input  wire        rst,
    output reg         ready,            // initialisation done

    input  wire        a_req,            // one-cycle strobe; held fields until a_ack
    input  wire        a_we,
    input  wire [18:0] a_addr,
    input  wire [31:0] a_wdata,
    input  wire [3:0]  a_be,             // be[3] = bits 31..24
    output reg         a_ack,
    output reg  [31:0] a_rdata,
    // A_BURST only (leave unconnected otherwise)
    input  wire [5:0]  a_len,            // words, 1..32 (0 counts as 1)
    output reg         a_rvalid,         // a_rdata holds the next word read
    output wire        a_wtake,          // a_wdata/a_be are taken at this clock edge: present
                                         // the next word's from the edge on

    input  wire        b_req,            // level: request pending, sampled when idle
    input  wire [18:0] b_addr,
    input  wire [5:0]  b_len,            // 1..32
    output reg         b_start,          // request accepted (fetcher may present the next one)
    output reg         b_valid,          // one per word, in order
    output reg  [31:0] b_rdata,

    // bench switches (cg4_core CTL register; 0 = normal): read capture of each port,
    // 0 = RD_LAT, 1 = RD_LAT-1, 2 = RD_LAT+1
    input  wire [1:0]  dbg_alat,
    input  wire [1:0]  dbg_blat,

    // SDRAM pins (named as apicula/nextpnr expect for GW2AR-18C)
    output wire        O_sdram_clk,
    output reg         O_sdram_cke,
    output reg         O_sdram_cs_n,
    output reg         O_sdram_ras_n,
    output reg         O_sdram_cas_n,
    output reg         O_sdram_wen_n,
    output reg  [3:0]  O_sdram_dqm,
    output reg  [10:0] O_sdram_addr,
    output reg  [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    // ------------------------------------------------------------ clock out
`ifdef SIM
    assign O_sdram_clk = clk;
`else
    ODDR oddr_clk (.D0(1'b1), .D1(1'b0), .TX(1'b0), .CLK(clk_sd), .Q0(O_sdram_clk), .Q1());
`endif

    // ------------------------------------------------------------ DQ
    reg [31:0] dq_out;
    reg        dq_oe;
    reg [31:0] dq_in;
    assign IO_sdram_dq = dq_oe ? dq_out : 32'hzzzzzzzz;
    always @(posedge clk) dq_in <= IO_sdram_dq;

    // command encoding {ras, cas, we}
    localparam C_NOP = 3'b111, C_ACT = 3'b011, C_RD = 3'b101, C_WR = 3'b100,
               C_PRE = 3'b010, C_REF = 3'b001, C_MRS = 3'b000;
    task cmd(input [2:0] c); {O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n} <= c; endtask

    // ------------------------------------------------------------ state
    localparam S_INIT = 0, S_INIT_PRE = 1, S_INIT_REF = 2, S_INIT_MRS = 3, S_IDLE = 4,
               S_REF = 5, S_A_ACT = 6, S_A_RW = 7, S_B_ACT = 8, S_B_RD = 9, S_TAIL = 10;
    reg [3:0]  st;
    reg [15:0] t;                        // generic wait counter
    reg [3:0]  init_refs;
    reg [15:0] refi_cnt;
    reg        ref_due;
    reg [3:0]  rc_cnt;                   // clocks since last ACT
    reg [18:0] cur;                      // current word address
    reg [5:0]  left;
    reg [5:0]  aleft;                    // A words still to command (A_BURST)
    wire       a_last = A_BURST == 0 || aleft == 6'd1;   // A's last word (constant without A_BURST)
    reg [RD_LAT+1:0] rd_pipe_a, rd_pipe_b;  // [RD_LAT]: dq_in holds the data (dq_in is itself
                                         // a register); one more stage for a switch at 2
    reg [RD_LAT+1:0] rd_last_a;          // with rd_pipe_a: that READ was the burst's last
    wire a_cap = dbg_alat == 2'd1 ? rd_pipe_a[RD_LAT-1] :
                 dbg_alat == 2'd2 ? rd_pipe_a[RD_LAT+1] : rd_pipe_a[RD_LAT];
    wire a_lastc = dbg_alat == 2'd1 ? rd_last_a[RD_LAT-1] :
                   dbg_alat == 2'd2 ? rd_last_a[RD_LAT+1] : rd_last_a[RD_LAT];
    wire b_cap = dbg_blat == 2'd1 ? rd_pipe_b[RD_LAT-1] :
                 dbg_blat == 2'd2 ? rd_pipe_b[RD_LAT+1] : rd_pipe_b[RD_LAT];
    localparam T_TAIL = RD_LAT + 2 + T_RP; // after a READ: its data is in, even with a switch at 2
    reg        a_pend, a_pend_we;        // request latched until served
    assign a_wtake = A_BURST != 0 && st == S_A_RW && t == 0 && a_pend_we;
    reg [7:0]  b_age;                    // B_WAIT: clocks the B request has waited
    wire       b_due = B_WAIT != 0 && b_req && b_age >= B_WAIT;

    always @(posedge clk)
        if (rst || !b_req || b_start) b_age <= 8'd0;
        else if (b_age != 8'hFF) b_age <= b_age + 1'b1;

    always @(posedge clk) begin
        if (rst) refi_cnt <= 0;
        else if (refi_cnt == REFI - 1) refi_cnt <= 0;
        else refi_cnt <= refi_cnt + 1'b1;
    end

    always @(posedge clk) begin
        a_ack   <= 1'b0;
        a_rvalid <= 1'b0;
        b_valid <= 1'b0;
        b_start <= 1'b0;
        cmd(C_NOP);
        dq_oe   <= 1'b0;
        if (rc_cnt != 4'hF) rc_cnt <= rc_cnt + 1'b1;
        if (t != 0) t <= t - 1'b1;
        if (refi_cnt == REFI - 1) ref_due <= 1'b1;
        if (a_req) begin a_pend <= 1'b1; a_pend_we <= a_we; end

        // read data capture
        rd_pipe_a <= {rd_pipe_a[RD_LAT:0], 1'b0};
        rd_last_a <= {rd_last_a[RD_LAT:0], 1'b0};
        rd_pipe_b <= {rd_pipe_b[RD_LAT:0], 1'b0};
        if (a_cap) begin
            a_rdata <= dq_in; a_rvalid <= 1'b1;
            if (A_BURST == 0 || a_lastc) a_ack <= 1'b1;
        end
        if (b_cap) begin b_rdata <= dq_in; b_valid <= 1'b1; end

        if (rst) begin
            st <= S_INIT; t <= 200 * CLK_MHZ; ready <= 1'b0;
            O_sdram_cke <= 1'b0; O_sdram_cs_n <= 1'b1; O_sdram_dqm <= 4'hF;
            O_sdram_addr <= 0; O_sdram_ba <= 0;
            ref_due <= 1'b0; rc_cnt <= 4'hF; a_pend <= 1'b0;
            rd_pipe_a <= 0; rd_pipe_b <= 0; rd_last_a <= 0;
        end else case (st)
            // power-up: 200 us with CKE high, PRECHARGE ALL, 8 x REFRESH, MODE
            S_INIT: begin
                O_sdram_cke <= 1'b1; O_sdram_cs_n <= 1'b0;
                if (t == 0) begin
                    cmd(C_PRE); O_sdram_addr[10] <= 1'b1;
                    t <= T_RP; st <= S_INIT_PRE; init_refs <= 0;
                end
            end
            S_INIT_PRE: if (t == 0) begin cmd(C_REF); t <= T_RFC; st <= S_INIT_REF; end
            S_INIT_REF: if (t == 0) begin
                if (init_refs == 7) begin
                    cmd(C_MRS); O_sdram_ba <= 2'b00;
                    O_sdram_addr <= 11'h020;                   // BL1, sequential, CL2
                    t <= 3; st <= S_INIT_MRS;
                end else begin
                    cmd(C_REF); t <= T_RFC; init_refs <= init_refs + 1'b1;
                end
            end
            S_INIT_MRS: if (t == 0) begin ready <= 1'b1; st <= S_IDLE; end

            S_IDLE: if (rc_cnt >= T_RC - 1) begin
                if (ref_due) begin
                    cmd(C_REF); ref_due <= 1'b0; t <= T_RFC; st <= S_TAIL;
                end else if ((a_pend || a_req) && !b_due) begin
                    cur <= a_addr;
                    aleft <= (A_BURST != 0 && a_len != 6'd0) ? a_len : 6'd1;
                    cmd(C_ACT); O_sdram_ba <= a_addr[9:8]; O_sdram_addr <= {2'b00, a_addr[18:10]};
                    rc_cnt <= 0; t <= T_RCD - 1; st <= S_A_RW;
                end else if (b_req) begin
                    cur <= b_addr; left <= b_len; b_start <= 1'b1;
                    cmd(C_ACT); O_sdram_ba <= b_addr[9:8]; O_sdram_addr <= {2'b00, b_addr[18:10]};
                    rc_cnt <= 0; t <= T_RCD - 1; st <= S_B_RD;
                end
            end
            // one word a clock; A10 (auto-precharge) on the last. Single: the first is the last.
            S_A_RW: if (t == 0) begin
                O_sdram_addr <= {a_last, 2'b00, cur[7:0]};
                a_pend <= 1'b0;
                if (A_BURST != 0) begin cur <= cur + 1'b1; aleft <= aleft - 1'b1; end
                if (a_pend_we) begin
                    cmd(C_WR); dq_oe <= 1'b1; dq_out <= a_wdata; O_sdram_dqm <= ~a_be;
                    if (a_last) begin a_ack <= 1'b1; t <= T_WR + T_RP; st <= S_TAIL; end
                end else begin
                    cmd(C_RD); O_sdram_dqm <= 4'h0;
                    rd_pipe_a[0] <= 1'b1; rd_last_a[0] <= a_last;
                    if (a_last) begin t <= T_TAIL; st <= S_TAIL; end
                end
            end
            S_B_RD: if (t == 0) begin
                O_sdram_dqm <= 4'h0;
                cmd(C_RD);
                O_sdram_addr <= {left == 6'd1, 2'b00, cur[7:0]};   // A10 on the last word
                rd_pipe_b[0] <= 1'b1;
                cur  <= cur + 1'b1;
                left <= left - 1'b1;
                if (left == 1) begin t <= T_TAIL; st <= S_TAIL; end
            end
            S_TAIL: if (t == 0) begin O_sdram_dqm <= 4'hF; st <= S_IDLE; end
            default: st <= S_IDLE;
        endcase
    end
endmodule
`default_nettype wire
