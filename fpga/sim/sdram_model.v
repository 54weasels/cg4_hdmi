`timescale 1ns/1ps
// sdram_model.v - behavioural SDR SDRAM, 4 banks x 2048 rows x 256 columns x 32 bits
// (only rows 0..511 are stored, enough for the CG4 frame buffer).
// Samples commands on the rising edge of clk. Read data appears tAC after the CL-th edge
// and holds until tOH after the next edge, so the controller's RD_LAT is really exercised.
// Flags protocol errors: commands to a closed or already-open bank, tRCD/tRP/tRC
// violations, REFRESH with a bank open, an unexpected mode register value.
`default_nettype none
module sdram_model #(
    parameter real T_AC = 5.5, T_OH = 2.5,
    parameter CL = 2, T_RCD = 2, T_RP = 2, T_RC = 6
) (
    input  wire        clk,
    input  wire        cke, cs_n, ras_n, cas_n, we_n,
    input  wire [3:0]  dqm,
    input  wire [10:0] addr,
    input  wire [1:0]  ba,
    inout  wire [31:0] dq
);
    reg [31:0] mem [0:(1 << 19) - 1];            // {row[8:0], bank, col}
    integer k;
    initial for (k = 0; k < (1 << 19); k = k + 1) mem[k] = 32'h0;

    reg        open_ [0:3];
    reg [10:0] row  [0:3];
    integer    t_act [0:3], t_pre [0:3];
    integer    cyc = 0, errors = 0;
    reg        mode_ok = 0;
    initial for (k = 0; k < 4; k = k + 1) begin open_[k] = 0; t_act[k] = -100; t_pre[k] = -100; end

    reg [31:0] dq_r; reg dq_oe = 0;
    assign dq = dq_oe ? dq_r : 32'hzzzzzzzz;

    // read pipeline
    reg        rv [0:CL]; reg [31:0] rd [0:CL];
    initial for (k = 0; k <= CL; k = k + 1) rv[k] = 0;

    task err(input [8*48-1:0] m); begin errors = errors + 1; $display("%t SDRAM ERROR %0s", $time, m); end endtask

    wire [18:0] idx = {row[ba][8:0], ba, addr[7:0]};
    always @(posedge clk) begin
        cyc = cyc + 1;
        for (k = CL; k > 0; k = k - 1) begin rv[k] = rv[k-1]; rd[k] = rd[k-1]; end
        rv[0] = 0;
        if (cke && !cs_n) case ({ras_n, cas_n, we_n})
            3'b011: begin                                         // ACT
                if (open_[ba]) err("ACT to open bank");
                if (cyc - t_pre[ba] < T_RP) err("tRP");
                if (cyc - t_act[ba] < T_RC) err("tRC");
                if (addr > 511) err("row out of model range");
                open_[ba] = 1; row[ba] = addr; t_act[ba] = cyc;
            end
            3'b101, 3'b100: begin                                 // READ / WRITE
                if (!mode_ok) err("access before MODE");
                if (!open_[ba]) err("access to closed bank");
                if (cyc - t_act[ba] < T_RCD) err("tRCD");
                if (we_n) begin rv[0] = 1; rd[0] = mem[idx]; end
                else begin
                    if (!dqm[3]) mem[idx][31:24] = dq[31:24];
                    if (!dqm[2]) mem[idx][23:16] = dq[23:16];
                    if (!dqm[1]) mem[idx][15:8]  = dq[15:8];
                    if (!dqm[0]) mem[idx][7:0]   = dq[7:0];
                end
                if (addr[10]) begin open_[ba] = 0; t_pre[ba] = cyc + 1; end   // auto-precharge
            end
            3'b010: begin                                         // PRECHARGE
                if (addr[10]) for (k = 0; k < 4; k = k + 1) begin open_[k] = 0; t_pre[k] = cyc; end
                else begin open_[ba] = 0; t_pre[ba] = cyc; end
            end
            3'b001: for (k = 0; k < 4; k = k + 1) if (open_[k]) err("REFRESH with open bank");
            3'b000: begin
                mode_ok = 1;
                if (addr != 11'h020) err("unexpected mode register");
            end
            default: ;
        endcase
        // output: the read sampled CL edges ago drives after tAC; otherwise release after tOH
        if (rv[CL]) fork begin #(T_OH) dq_r = 32'hxxxxxxxx; #(T_AC - T_OH) begin dq_r = rd[CL]; dq_oe = 1; end end join_none
        else        fork begin #(T_OH) dq_oe = 0; end join_none
    end
endmodule
`default_nettype wire
