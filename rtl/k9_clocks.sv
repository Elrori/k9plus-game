`timescale 1ns/1ps

// Clock generation for the K9+ NES console.
//
// NES domain (one MMCM, all outputs phase related):
//   clk_nes    25 * 55 / 2 / 32 = 21.484 MHz  (NTSC master clock is 21.477 MHz)
//   clk_sdram  25 * 55 / 2 /  8 = 85.938 MHz  (exactly 4x clk_nes)
//   clk_sdpin  clk_sdram with a dynamically adjustable phase.  It only drives
//              the SDRAM CLK pin, so the read capture window can be centred
//              on real hardware through the PS* port.
// HDMI domain:
//   clk_pixel  25 * 29.75 / 10 = 74.375 MHz.  720p frame rate becomes
//              74.375e6 / (1650*750) = 60.10 Hz, matching the NES' 60.099 Hz.
//   clk_pixel5 371.875 MHz serializer clock.
// clk_200m: IDELAYCTRL reference for the RGMII receiver.
module k9_clocks #(
    parameter real SDRAM_PIN_PHASE = 270.0,
    // core clock MMCM: NES defaults; the GB build uses 25*32/24 and /12
    parameter real CORE_MULT = 55.0,
    parameter int  CORE_DIV = 2,
    parameter real CORE_O0 = 32.0,
    parameter int  CORE_O1 = 8,
    parameter int  CORE_O3 = 48
) (
    input  wire clk_25m,
    output wire clk_nes,
    output wire clk_sdram,
    output wire clk_sdpin,
    output wire clk_aux,
    output wire nes_locked,
    input  wire ps_en,          // clk_nes domain, one cycle
    input  wire ps_incdec,
    output wire ps_done,
    output wire clk_pixel,
    output wire clk_pixel5,
    output wire hdmi_locked,
    output wire clk_200m,
    output wire ref_locked
);
    wire nes_fb, nes_fb_buf, nes_c0, nes_c1, nes_c2, aux_raw;
    MMCME2_ADV #(
        .BANDWIDTH("OPTIMIZED"),
        .CLKIN1_PERIOD(40.0),
        .DIVCLK_DIVIDE(CORE_DIV),  // integer M keeps fine phase shift legal
        .CLKFBOUT_MULT_F(CORE_MULT),
        .CLKOUT0_DIVIDE_F(CORE_O0),
        .CLKOUT1_DIVIDE(CORE_O1),
        .CLKOUT2_DIVIDE(CORE_O1),
        .CLKOUT3_DIVIDE(CORE_O3),
        .CLKOUT2_PHASE(SDRAM_PIN_PHASE),
        .CLKOUT2_USE_FINE_PS("TRUE"),
        .COMPENSATION("ZHOLD")
    ) nes_mmcm (
        .CLKIN1(clk_25m), .CLKIN2(1'b0), .CLKINSEL(1'b1),
        .CLKFBIN(nes_fb_buf), .CLKFBOUT(nes_fb), .CLKFBOUTB(),
        .CLKOUT0(nes_c0), .CLKOUT0B(), .CLKOUT1(nes_c1), .CLKOUT1B(),
        .CLKOUT2(nes_c2), .CLKOUT2B(), .CLKOUT3(aux_raw), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .DADDR(7'd0), .DCLK(1'b0), .DEN(1'b0), .DI(16'd0), .DO(), .DRDY(), .DWE(1'b0),
        .PSCLK(clk_nes), .PSEN(ps_en), .PSINCDEC(ps_incdec), .PSDONE(ps_done),
        .LOCKED(nes_locked), .CLKINSTOPPED(), .CLKFBSTOPPED(),
        .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG nes_fb_bufg (.I(nes_fb), .O(nes_fb_buf));
    BUFG nes_clk_bufg (.I(nes_c0), .O(clk_nes));
    BUFG sdram_clk_bufg (.I(nes_c1), .O(clk_sdram));
    BUFG sdpin_clk_bufg (.I(nes_c2), .O(clk_sdpin));
    BUFG aux_clk_bufg (.I(aux_raw), .O(clk_aux));

    wire hdmi_fb, hdmi_fb_buf, hdmi_c0, hdmi_c1;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"),
        .CLKIN1_PERIOD(40.0),
        .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(29.75),
        .CLKOUT0_DIVIDE_F(2.0),
        .CLKOUT1_DIVIDE(10)
    ) hdmi_mmcm (
        .CLKIN1(clk_25m), .CLKFBIN(hdmi_fb_buf), .CLKFBOUT(hdmi_fb), .CLKFBOUTB(),
        .CLKOUT0(hdmi_c0), .CLKOUT0B(), .CLKOUT1(hdmi_c1), .CLKOUT1B(),
        .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(hdmi_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG hdmi_fb_bufg (.I(hdmi_fb), .O(hdmi_fb_buf));
    BUFG pixel5_bufg (.I(hdmi_c0), .O(clk_pixel5));
    BUFG pixel_bufg (.I(hdmi_c1), .O(clk_pixel));

    wire ref_fb, ref_fb_buf, ref_c0;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"),
        .CLKIN1_PERIOD(40.0),
        .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(40.0),
        .CLKOUT0_DIVIDE_F(5.0)
    ) ref_mmcm (
        .CLKIN1(clk_25m), .CLKFBIN(ref_fb_buf), .CLKFBOUT(ref_fb), .CLKFBOUTB(),
        .CLKOUT0(ref_c0), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(),
        .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(ref_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG ref_fb_bufg (.I(ref_fb), .O(ref_fb_buf));
    BUFG ref_bufg (.I(ref_c0), .O(clk_200m));
endmodule
