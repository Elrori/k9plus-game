`timescale 1ns/1ps

module tb_iprog;
    localparam [23:0] SLOT_ADDR = 24'h400000;
    logic clk = 0;
    logic go = 0;
    always #23 clk = !clk;

    k9_iprog dut (
        .clk(clk), .go(go), .addr(SLOT_ADDR),
        .raw_we(1'b0), .raw_idx(4'd0), .raw_word(32'd0), .raw_n(5'd0)
    );

    // UG470 Table 7-1 plus a NOOP after WBSTAR, with each byte bit-reversed.
    localparam logic [31:0] EXPECTED [0:8] = '{
        32'hffff_ffff, 32'h5599_aa66, 32'h0400_0000, 32'h0c40_0080,
        32'h0002_0000, 32'h0400_0000, 32'h0c00_0180, 32'h0000_00f0, 32'h0400_0000
    };

    initial begin
        // The UNISIM ICAPE2 model initializes before accepting user writes.
        #10000;
        @(negedge clk);
        if (dut.icap.CSIB !== 1'b1) $fatal(1, "ICAP active before go");
        go = 1;
        @(posedge clk);

        for (int i = 0; i < 9; i++) begin
            @(posedge clk);
            if (dut.icap.CSIB !== 1'b1) $fatal(1, "Missing ICAP gap before word %0d", i);
            if (i == 5 && dut.icap.SIM_CONFIGE2_INST.wbstar_reg[0] !== {8'h00, SLOT_ADDR})
                $fatal(1, "UNISIM WBSTAR=%08h", dut.icap.SIM_CONFIGE2_INST.wbstar_reg[0]);
            @(posedge clk);
            if (dut.icap.CSIB !== 1'b0 || dut.icap.RDWRB !== 1'b0 ||
                dut.icap.I !== EXPECTED[i])
                $fatal(1, "ICAP write %0d: CSIB=%b RDWRB=%b I=%08h",
                       i, dut.icap.CSIB, dut.icap.RDWRB, dut.icap.I);
        end

        // The system holds go high while waiting for reconfiguration.
        repeat (30) @(posedge clk);
        repeat (3) begin
            @(posedge clk);
            if (dut.icap.CSIB !== 1'b1) $fatal(1, "ICAP did not return to idle");
        end
        $display("TB_IPROG_PASS");
        $finish;
    end
endmodule
