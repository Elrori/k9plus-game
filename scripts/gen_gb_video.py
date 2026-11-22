"""Derive rtl/gb/gb_video.sv from rtl/nes_video.sv (text layer, audio, HDMI kept)."""
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
src = (ROOT / "rtl" / "nes_video.sv").read_text(encoding="utf-8")


def between(a, b):
    i = src.index(a)
    j = src.index(b, i)
    return src[i:j]


text_audio = between("    // ------------------------------------------------------------------\n    // Text RAM and font",
                     "    // Visible NES width")
text_layer = between("    // ------------------------------------------------------------------\n    // Menu text layer",
                     "    logic [23:0] nes_palette [0:63];")
hdmi = between("    // ------------------------------------------------------------------\n    // HDMI",
               "    // 2C02 palette")
hdmi = hdmi.replace('{"K9+ FPGA NES", 32\'d0}', '{"K9+ FPGA GB", 40\'d0}')
header = src[:src.index("module nes_video")]

out = header + '''// Game Boy / Game Boy Color video: 160x144 captured from the core's LCD
// output, scaled 5x to 800x720 and centred; menu text layer, audio and HDMI as
// in nes_video.sv.
module gb_video (
    input  wire        clk,            // GB system clock
    input  wire        resetn,
    input  wire        ce,
    input  wire        lcd_clkena,
    input  wire [14:0] lcd_data,       // GBC: {b5, g5, r5}
    input  wire [1:0]  lcd_data_gb,    // DMG shade
    input  wire [1:0]  lcd_mode,
    input  wire        lcd_on,
    input  wire        is_gbc,
    input  wire [15:0] sample_l,
    input  wire [15:0] sample_r,

    input  wire        menu_on,
    input  wire        mute,
    input  wire [1:0]  aspect,
    input  wire        scanlines,
    input  wire [10:0] text_addr,
    input  wire        text_we,
    input  wire [7:0]  text_wdata,
    output logic [7:0] text_rdata,

    input  wire        clk_pixel,
    input  wire        clk_pixel5,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    localparam int XSTART = (1280 - 960) / 2;      // text layer
    localparam int GB_X0 = (1280 - 800) / 2;
    localparam int AUDIO_RATE = 48000;
    localparam int CLKFRQ = 74375;  // kHz
    localparam int AUDIO_CLK_DELAY = CLKFRQ * 1000 / AUDIO_RATE / 2;

    // ------------------------------------------------------------------
    // LCD capture (as MiSTer lcd.v: pointer restarts when the LCD turns
    // off or enters VBlank)
    // ------------------------------------------------------------------
    logic [14:0] wptr = 0;
    logic        lcd_off = 1, lcd_off_r = 1;
    logic        fb_we = 0;
    logic [14:0] fb_waddr, fb_wdata;
    wire  [14:0] dmg_color [0:3];
    assign dmg_color[0] = {5'd17, 5'd27, 5'd24};   // light green-grey
    assign dmg_color[1] = {5'd11, 5'd19, 5'd16};
    assign dmg_color[2] = {5'd7,  5'd11, 5'd9};
    assign dmg_color[3] = {5'd3,  5'd4,  5'd3};
    always_ff @(posedge clk) begin
        fb_we <= 0;
        lcd_off <= !lcd_on || lcd_mode == 2'd1;
        lcd_off_r <= lcd_off;
        if (lcd_off ^ lcd_off_r) wptr <= 0;
        else if (ce && lcd_clkena) begin
            if (wptr < 15'd23040) begin
                fb_we <= 1;
                fb_waddr <= wptr;
                fb_wdata <= is_gbc ? lcd_data : dmg_color[lcd_data_gb];
            end
            wptr <= wptr + 1'b1;
        end
    end

    logic [14:0] fb_b_addr;
    wire  [14:0] fb_b_data;
    xpm_memory_tdpram #(
        .MEMORY_SIZE(32768 * 15), .MEMORY_PRIMITIVE("block"),
        .CLOCKING_MODE("independent_clock"), .MEMORY_INIT_FILE("none"),
        .USE_MEM_INIT(0), .WAKEUP_TIME("disable_sleep"),
        .ADDR_WIDTH_A(15), .WRITE_DATA_WIDTH_A(15), .READ_DATA_WIDTH_A(15),
        .BYTE_WRITE_WIDTH_A(15), .READ_LATENCY_A(1), .WRITE_MODE_A("read_first"),
        .ADDR_WIDTH_B(15), .WRITE_DATA_WIDTH_B(15), .READ_DATA_WIDTH_B(15),
        .BYTE_WRITE_WIDTH_B(15), .READ_LATENCY_B(1), .WRITE_MODE_B("read_first")
    ) fb (
        .clka(clk), .rsta(1'b0), .ena(1'b1), .regcea(1'b1),
        .wea(fb_we), .addra(fb_waddr), .dina(fb_wdata), .douta(),
        .clkb(clk_pixel), .rstb(1'b0), .enb(1'b1), .regceb(1'b1),
        .web(1'b0), .addrb(fb_b_addr), .dinb(15'd0), .doutb(fb_b_data),
        .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
        .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
        .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb()
    );

''' + text_audio.replace("logic [15:0] sample_m;\n    always_ff @(posedge clk) sample_m <= mute ? 16'd0 : sample;",
                         "logic [15:0] sample_m, sample_rm;\n    always_ff @(posedge clk) begin\n        sample_m <= mute ? 16'd0 : sample_l;\n        sample_rm <= mute ? 16'd0 : sample_r;\n    end") \
    .replace("(* ASYNC_REG = \"TRUE\" *) logic [15:0] audio_s0, audio_s1;",
             "(* ASYNC_REG = \"TRUE\" *) logic [15:0] audio_s0, audio_s1, audio_r0, audio_r1;") \
    .replace("        audio_s0 <= sample_m;\n        audio_s1 <= audio_s0;\n        audio_sample_word[0] <= audio_s1;\n        audio_sample_word[1] <= audio_s1;",
             "        audio_s0 <= sample_m;\n        audio_s1 <= audio_s0;\n        audio_r0 <= sample_rm;\n        audio_r1 <= audio_r0;\n        audio_sample_word[0] <= audio_s1;\n        audio_sample_word[1] <= audio_r1;") + '''    wire scan_on = opt_s1[2];

    // ------------------------------------------------------------------
    // Scan-out: 5x5 pixel blocks, 800x720 at x = 240
    // ------------------------------------------------------------------
    wire [10:0] cx;
    wire [9:0]  cy;
    wire [10:0] frame_width;
    wire [9:0]  frame_height;
    wire [10:0] cx_next = cx == frame_width - 1'b1 ? 11'd0 : cx + 1'b1;
    logic active = 0;
    logic [7:0]  xx;
    logic [2:0]  xsub, ysub;
    logic [14:0] line_base;
    logic        dark_line = 0;
    assign fb_b_addr = line_base + xx;
    always_ff @(posedge clk_pixel) begin
        if (cx_next == GB_X0) begin
            active <= cy < 720; xx <= 0; xsub <= 0;
        end else if (active) begin
            if (xsub == 4) begin
                xsub <= 0;
                if (xx == 159) active <= 0;
                else xx <= xx + 1'b1;
            end else xsub <= xsub + 1'b1;
        end
        if (cx == frame_width - 1'b1) begin
            if (cy == frame_height - 1'b1) begin
                ysub <= 0; line_base <= 0;
            end else if (ysub == 4) begin
                ysub <= 0; line_base <= line_base + 15'd160;
            end else ysub <= ysub + 1'b1;
        end
        dark_line <= ysub == 4;
    end

''' + text_layer + '''    wire [23:0] gb_rgb = {fb_b_data[4:0], fb_b_data[4:2], fb_b_data[9:5], fb_b_data[9:7],
                          fb_b_data[14:10], fb_b_data[14:12]};
    logic [23:0] rgb;
    always_ff @(posedge clk_pixel) begin
        if (menu_s1 && t_in2)
            rgb <= t_font[t_fx2] ? (t_hl2 ? HL_FG : MENU_FG) : (t_hl2 ? HL_BG : MENU_BG);
        else if (active && scan_on && dark_line)
            rgb <= {1'b0, gb_rgb[23:17], 1'b0, gb_rgb[15:9], 1'b0, gb_rgb[7:1]};
        else if (active)
            rgb <= gb_rgb;
        else
            rgb <= BORDER;
    end

''' + hdmi + "endmodule\n"
(ROOT / "rtl" / "gb" / "gb_video.sv").write_text(out, encoding="utf-8", newline="\n")
print("wrote rtl/gb/gb_video.sv")
