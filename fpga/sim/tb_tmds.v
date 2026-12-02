// tb_tmds.v - TMDS encoder: decode every output word back, check control codes and DC balance.
`timescale 1ns/1ps
module tb_tmds;
    reg clk = 0; always #5 clk = ~clk;
    reg [7:0] d = 0; reg [1:0] c = 0; reg de = 0;
    wire [9:0] q;
    tmds_enc dut (.clk(clk), .d(d), .c(c), .de(de), .q(q));
    reg [7:0] d0, d1; reg [1:0] c0, c1; reg de0, de1;
    integer i, k, errors = 0, disp = 0, maxd = 0;
    reg [7:0] t, dec;
    always @(posedge clk) begin d0 <= d; c0 <= c; de0 <= de; d1 <= d0; c1 <= c0; de1 <= de0; end   // 2-stage encoder
    initial begin
        @(posedge clk);
        for (i = 0; i < 20000; i = i + 1) begin
            @(negedge clk);
            if (i > 1) begin
                if (de1) begin
                    t = q[9] ? ~q[7:0] : q[7:0];
                    dec[0] = t[0];
                    for (k = 1; k < 8; k = k + 1) dec[k] = q[8] ? t[k] ^ t[k-1] : ~(t[k] ^ t[k-1]);
                    if (dec !== d1) begin errors = errors + 1; if (errors < 5) $display("ERROR %h -> %b -> %h", d1, q, dec); end
                    for (k = 0; k < 10; k = k + 1) disp = disp + (q[k] ? 1 : -1);
                    if (disp > maxd) maxd = disp; if (-disp > maxd) maxd = -disp;
                end else if (q !== (c1 == 0 ? 10'b1101010100 : c1 == 1 ? 10'b0010101011 :
                                    c1 == 2 ? 10'b0101010100 : 10'b1010101011)) errors = errors + 1;
                else disp = 0;
            end
            de = ($random % 64) != 0; d = (i % 3) ? $random : 8'hFF; c = $random;
        end
        $display("max running disparity %0d bits", maxd);
        if (errors == 0 && maxd <= 20) $display("PASS: tb_tmds"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
