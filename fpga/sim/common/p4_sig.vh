// p4_sig.vh - P4 host-side signals (include before the DUT)
    // ---------------------------------------------------------------- P4 bus (host side)
    reg  [24:0] A = 0;
    reg         SIZ0 = 0, SIZ1 = 0, WRITE_N = 1, CS3_N = 1, AS_N = 1, DS_N = 1;
    reg         DISACC_N = 1, EN_VIDEO = 1, INIT_N = 1;
    reg  [31:0] hd = 0;  reg hd_oe = 0;
    wire [31:0] D;
    wire        DSACK0_N, DSACK1_N;
    assign D = hd_oe ? hd : 32'hzzzzzzzz;
    pullup (DSACK0_N); pullup (DSACK1_N);
    genvar gi;
    generate for (gi = 0; gi < 32; gi = gi + 1) begin : pu pullup (D[gi]); end endgenerate

