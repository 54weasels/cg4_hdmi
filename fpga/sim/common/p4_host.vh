// p4_host.vh - shared testbench code: P4 host signals, CG4-HDMI board model (U1-U8),
// 68030 bus master with dynamic bus sizing, reference model of what the original card stores.
// Include inside a module that has declared clk, rst and the DUT pin nets (fd_o, fd_oe,
// n_oe_*, ck_l, ck_h, n_en_rd, n_en_dsk, dsack0_o, dsack1_o, FD).

// p4_host.vh - shared testbench code: P4 host signals, CG4-HDMI board model (U1-U8),
// 68030 bus master with dynamic bus sizing, reference model of what the original card stores.
// Include inside a module that has declared clk, rst and the DUT pin nets (fd_o, fd_oe,
// n_oe_*, ck_l, ck_h, n_en_rd, n_en_dsk, dsack0_o, dsack1_o, FD).

    // ---------------------------------------------------------------- board model
    localparam TB = 4.0;                                   // LVC buffer delay
    wire [15:0] a_hi = {INIT_N, EN_VIDEO, DISACC_N, CS3_N, A[24], WRITE_N, SIZ1, SIZ0, A[23:16]};
    assign #TB FD = !n_oe_al ? A[15:0]   : 16'hzzzz;   // U1
    assign #TB FD = !n_oe_ah ? a_hi      : 16'hzzzz;   // U2
    assign #TB FD = !n_oe_dl ? D[15:0]   : 16'hzzzz;   // U3
    assign #TB FD = !n_oe_dh ? D[31:16]  : 16'hzzzz;   // U4
    assign     FD = fd_oe    ? fd_o      : 16'hzzzz;   // FPGA
    reg [15:0] u5 = 0, u6 = 0;
    always @(posedge ck_l) u5 <= #TB FD;
    always @(posedge ck_h) u6 <= #TB FD;
    wire oe_rd_n, oe_dsk_n;
    assign #3 oe_rd_n  = AS_N | n_en_rd;                    // U8
    assign #3 oe_dsk_n = AS_N | n_en_dsk;
    assign #TB D        = !oe_rd_n  ? {u6, u5} : 32'hzzzzzzzz;
    assign #TB DSACK0_N = !oe_dsk_n ? dsack0_o : 1'bz;      // U7 group 2
    assign #TB DSACK1_N = !oe_dsk_n ? dsack1_o : 1'bz;

    integer errors = 0;
    task fail(input [8*96-1:0] msg); begin errors = errors + 1; $display("%t ERROR %0s", $time, msg); end endtask

    // FD contention monitor (enables, sampled every clock)
    always @(posedge clk) if (!rst &&
        ((!n_oe_al) + (!n_oe_ah) + (!n_oe_dl) + (!n_oe_dh) + fd_oe) > 1) fail("FD contention");

    // ---------------------------------------------------------------- 68030 model
    // one bus cycle; returns port size (0 = no response), read data
    integer port;
    integer rmin = 99999, rmax = 0, wmin = 99999, wmax = 0;   // AS (write: DS) -> DSACK, ns
    integer nlong = 0;                       // cycles answered after more than LONG_NS
    localparam LONG_NS = 2500;
    integer to_ns = 10000;                   // the host gives up (bus error) after this; 3200 = the 3/60
    integer nberr = 0;                       // cycles given up
    reg [31:0] rdata_bus;
    task bus_cycle(input [24:0] a, input [2:0] nbytes, input wr, input [31:0] wdat, input cs);
        integer to; realtime t_as;
        begin
            #7;
            A = a; {SIZ1, SIZ0} = nbytes[1:0]; WRITE_N = ~wr; CS3_N = ~cs;
            #10 AS_N = 0;
            if (wr) begin hd = wdat; hd_oe = 1; #25 DS_N = 0; end else DS_N = 0;
            // no DSACK in to_ns (10 us): nothing answers. The 3/60 itself gives up after about
            // 3.2 us (64 CPU clocks in state S5: U107, docs/cg6.md), so a card must answer well
            // before that: cycles over LONG_NS are counted (nlong).
            to = 0;
            while (DSACK0_N !== 1'b0 && DSACK1_N !== 1'b0 && to < to_ns) begin #1 to = to + 1; end
            if (to >= to_ns) nberr = nberr + 1;
            else begin
                if (to > LONG_NS) nlong = nlong + 1;
                if (wr) begin if (to > wmax) wmax = to; if (to < wmin) wmin = to; end
                else    begin if (to > rmax) rmax = to; if (to < rmin) rmin = to; end
            end
            port = (to >= to_ns) ? 0 :
                   (DSACK0_N === 1'b0 && DSACK1_N === 1'b0) ? 4 :
                   (DSACK1_N === 1'b0) ? 2 : 1;
            #30 rdata_bus = D;                             // ~ one CPU clock after DSACK
            AS_N = 1; DS_N = 1; t_as = $realtime;
            #15;
            if (DSACK0_N !== 1'bz && DSACK0_N !== 1'b1 || DSACK1_N !== 1'bz && DSACK1_N !== 1'b1)
                fail("DSACK not released 15 ns after AS");
            if (!wr && D !== 32'hFFFFFFFF) fail("data bus not released 15 ns after AS");
            hd_oe = 0;
            CS3_N = 1;
            #40;
        end
    endtask

    // full operand access with 68030 dynamic bus sizing.  data is right-aligned (byte 0 = MSB).
    reg [31:0] op;
    task cpu(input [24:0] a, input [2:0] n, input wr, input [31:0] wdat, input cs, output [31:0] rd, output integer psize);
        integer left, done, xfer, j; reg [24:0] ca; reg [7:0] bytes [0:3]; reg [31:0] lanes;
        begin
            for (j = 0; j < 4; j = j + 1) bytes[j] = wdat >> (8 * (n - 1 - j));
            left = n; done = 0; rd = 0; psize = -1;
            while (left > 0) begin
                ca = a + done;
                // write lanes: 32-bit view, 16-bit view and 8-bit view at once
                lanes = 32'h0;
                for (j = 0; j < 4; j = j + 1)
                    if (j >= ca[1:0] && j - ca[1:0] < left) lanes[31 - 8*j -: 8] = bytes[done + j - ca[1:0]];
                // 16-bit port view (D31..16) and 8-bit port view (D31..24)
                if (ca[1] && !ca[0]) begin
                    lanes[31:24] = bytes[done];
                    if (left > 1) lanes[23:16] = bytes[done + 1];
                end
                if (ca[1] && ca[0]) lanes[23:16] = bytes[done];
                if (ca[0]) lanes[31:24] = bytes[done];
                bus_cycle(ca, (left >= 4) ? 3'd4 : left[2:0], wr, lanes, cs);
                if (wr && port != 0) ref_cycle(ca, (left >= 4) ? 3'd4 : left[2:0], lanes);
                if (port == 0) begin psize = 0; left = 0; end
                else begin
                    if (psize == -1) psize = port;
                    xfer = (port == 4) ? 4 - ca[1:0] : (port == 2) ? 2 - ca[0] : 1;
                    if (xfer > left) xfer = left;
                    for (j = 0; j < xfer; j = j + 1)
                        bytes[done + j] = (port == 4) ? rdata_bus[31 - 8*(ca[1:0] + j) -: 8] :
                                          (port == 2) ? rdata_bus[31 - 8*(ca[0] + j) -: 8] :
                                                        rdata_bus[31:24];
                    done = done + xfer; left = left - xfer;
                end
            end
            if (!wr) for (j = 0; j < n; j = j + 1) rd = (rd << 8) | bytes[j];
        end
    endtask

    // convenience wrappers
    reg [31:0] r; integer ps;
    task wr8 (input [24:0] a, input [7:0]  d); cpu(a, 1, 1, d, 1, r, ps); endtask
    task wr16(input [24:0] a, input [15:0] d); cpu(a, 2, 1, d, 1, r, ps); endtask
    task wr32(input [24:0] a, input [31:0] d); cpu(a, 4, 1, d, 1, r, ps); endtask
    task rd8 (input [24:0] a); cpu(a, 1, 0, 0, 1, r, ps); endtask
    task rd16(input [24:0] a); cpu(a, 2, 0, 0, 1, r, ps); endtask
    task rd32(input [24:0] a); cpu(a, 4, 0, 0, 1, r, ps); endtask
    task check(input [31:0] got, input [31:0] exp, input [8*64-1:0] what);
        if (got !== exp) begin
            errors = errors + 1;
            $display("%t ERROR %0s: got %h expected %h", $time, what, got, exp);
        end
    endtask

    // reference model for the frame buffer (byte addressed, card offsets)
    reg [7:0] refm [0:'h13FFFF];
    function [20:0] fbbyte(input [24:0] a);    // card offset -> frame buffer byte
        fbbyte = a[23] ? {1'b0, a[19:0]} : a[21] ? {4'b1001, a[16:0]} : {4'b1000, a[16:0]};
    endfunction
    task refwr(input [24:0] a, input integer n, input [31:0] d); integer j;
        for (j = 0; j < n; j = j + 1) refm[fbbyte(a + j)] = d >> (8 * (n - 1 - j));
    endtask
    // what the original card stores for one write bus cycle. Lane enables are written out
    // from the U1008-U1009 fuse listings (not shared with the RTL). Plane lanes are textbook
    // 16-bit port lanes: U1010's extra A1 = 0 term was disproved on the 3/60 (see p4_decode.v).
    task ref_cycle(input [24:0] a, input [2:0] n, input [31:0] d);
        reg s0, s1, a0, a1; integer j;
        begin
            {s1, s0} = n[1:0]; a0 = a[0]; a1 = a[1];
            if (a[23]) begin                                     // colour, 32-bit port
                for (j = 0; j < 4; j = j + 1)
                    if (j >= a[1:0] && j - a[1:0] < ((n == 0 || n == 4) ? 4 : n))
                        refm[fbbyte({a[24:2], 2'b00}) + j] = d[31 - 8*j -: 8];
            end else if (a[22]) begin                            // planes, 16-bit port, D31..16
                if (!a0)                                refm[fbbyte({a[24:1], 1'b0})]     = d[31:24];
                if ( a0 || !s0 || s1)                   refm[fbbyte({a[24:1], 1'b0}) + 1] = d[23:16];
            end
        end
    endtask
    function [31:0] refrd(input [24:0] a, input integer n); integer j;
        begin refrd = 0; for (j = 0; j < n; j = j + 1) refrd = (refrd << 8) | refm[fbbyte(a + j)]; end
    endfunction

    localparam COL = 25'h800000, OVL = 25'h400000, ENA = 25'h600000, DAC = 25'h200000;
    localparam DA = DAC + 25'h000, DCM = DAC + 25'h800, DCT = DAC + 25'h400, DOM = DAC + 25'hC00;


