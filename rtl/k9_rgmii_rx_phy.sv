`timescale 1ns/1ps

// Board-specific RGMII input timing.  Protocol parsing intentionally lives in
// k9_udp_endpoint so this module can be reused by diagnostics and future MACs.
module k9_rgmii_rx_phy (
    input  wire        phy_clk,
    input  wire        idelay_refclk,
    input  wire        idelay_rst,
    input  wire [3:0]  rgmii_rxd,
    input  wire        rgmii_rx_ctl,
    output wire        clk,
    output wire [7:0]  gmii_rxd,
    output wire        gmii_rx_dv,
    output wire        gmii_rx_er
);
    wire [4:0] ddr_q1, ddr_q2;
    wire [4:0] rgmii_input = {rgmii_rxd, rgmii_rx_ctl};
    wire [4:0] rgmii_delayed;
    assign clk = phy_clk;

    IDELAYCTRL idelay_control (.REFCLK(idelay_refclk), .RST(idelay_rst), .RDY());
    genvar n;
    generate
        for (n = 0; n < 5; n = n + 1) begin : rx_delay_and_ddr
            IDELAYE2 #(
                .CINVCTRL_SEL("FALSE"), .DELAY_SRC("IDATAIN"),
                .HIGH_PERFORMANCE_MODE("TRUE"), .IDELAY_TYPE("FIXED"),
                .IDELAY_VALUE(12), .PIPE_SEL("FALSE"),
                .REFCLK_FREQUENCY(200.0), .SIGNAL_PATTERN("DATA")
            ) input_delay (
                .DATAOUT(rgmii_delayed[n]), .DATAIN(1'b0), .C(phy_clk),
                .CE(1'b0), .INC(1'b0), .IDATAIN(rgmii_input[n]),
                .CNTVALUEIN(5'd0), .CNTVALUEOUT(), .LD(1'b0),
                .LDPIPEEN(1'b0), .REGRST(1'b0), .CINVCTRL(1'b0)
            );
            IDDR #(.DDR_CLK_EDGE("SAME_EDGE_PIPELINED"), .SRTYPE("ASYNC")) input_ddr (
                .C(phy_clk), .CE(1'b1), .D(rgmii_delayed[n]), .R(1'b0), .S(1'b0),
                .Q1(ddr_q1[n]), .Q2(ddr_q2[n])
            );
        end
    endgenerate

    assign gmii_rxd = {ddr_q2[4:1], ddr_q1[4:1]};
    assign gmii_rx_dv = ddr_q1[0];
    assign gmii_rx_er = ddr_q1[0] ^ ddr_q2[0];
endmodule
