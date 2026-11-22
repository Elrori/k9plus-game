`timescale 1ns/1ps

`ifndef K9_FONT_MEM
`define K9_FONT_MEM "font8x8.mem"
`endif

// NES video/audio to 720p HDMI, adapted from NESTang's nes2hdmi.sv for
// Xilinx 7-series (OSERDESE2 via hdl-util/hdmi, OBUFDS TMDS_33 outputs).
//
// Differences from NESTang:
// * The menu is a native 720p text layer: 40x30 cells of an 8x8 font scaled
//   3x, filling the centred 960x720 4:3 area.  Text RAM is written from the
//   system (NES clock) domain; bit 7 of a character selects highlight colours.
// * Framebuffer port A doubles as a read port for Ethernet screenshots.
// * Audio is muted while the menu is shown.
module nes_video (
    input  wire        clk,            // NES clock
    input  wire        resetn,
    input  wire [5:0]  color,
    input  wire [8:0]  cycle,
    input  wire [8:0]  scanline,
    input  wire [15:0] sample,

    // system domain controls (clk)
    input  wire        menu_on,
    input  wire        mute,
    input  wire [1:0]  aspect,         // 0 4:3, 1 square pixels, 2 full 16:9
    input  wire        scanlines,
    input  wire [10:0] text_addr,      // {row[4:0], col[5:0]}
    input  wire        text_we,
    input  wire [7:0]  text_wdata,
    output logic [7:0] text_rdata,
    input  wire [15:0] fb_rd_addr,     // {y[7:0], x[7:0]}
    output wire  [5:0] fb_rd_data,
    output logic       fb_rd_valid,    // fb_rd_data holds pixel fb_rd_addr_q
    output logic [15:0] fb_rd_addr_q,

    input  wire        clk_pixel,
    input  wire        clk_pixel5,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    localparam int WIDTH = 256;
    localparam int HEIGHT = 240;
    localparam int XSTART = (1280 - 960) / 2;
    localparam int XSTOP = (1280 + 960) / 2;
    localparam int AUDIO_RATE = 48000;
    localparam int CLKFRQ = 74375;  // kHz
    localparam int AUDIO_CLK_DELAY = CLKFRQ * 1000 / AUDIO_RATE / 2;

    // ------------------------------------------------------------------
    // Framebuffer, 256x240 palette indices
    // ------------------------------------------------------------------
    logic [15:0] fb_waddr;
    logic [5:0]  fb_wdata;
    logic        fb_we = 0;
    wire  [15:0] fb_a_addr = fb_we ? fb_waddr : fb_rd_addr;
    logic [15:0] fb_b_addr;
    wire  [5:0]  fb_b_data;

    logic [8:0] r_scanline, r_cycle;
    always_ff @(posedge clk) begin
        r_scanline <= scanline;
        r_cycle <= cycle;
        fb_we <= 1'b0;
        if ((r_scanline != scanline || r_cycle != cycle) && scanline < 9'd240 && ~cycle[8]) begin
            fb_waddr <= {scanline[7:0], cycle[7:0]};
            fb_wdata <= color;
            fb_we <= 1'b1;
        end
        fb_rd_valid <= !fb_we;
        fb_rd_addr_q <= fb_rd_addr;
    end

    // Port A: NES writes / screenshot reads (clk).  Port B: scan-out (clk_pixel).
    xpm_memory_tdpram #(
        .MEMORY_SIZE(65536 * 6),
        .MEMORY_PRIMITIVE("block"),
        .CLOCKING_MODE("independent_clock"),
        .MEMORY_INIT_FILE("none"),
        .USE_MEM_INIT(0),
        .WAKEUP_TIME("disable_sleep"),
        .ADDR_WIDTH_A(16), .WRITE_DATA_WIDTH_A(6), .READ_DATA_WIDTH_A(6),
        .BYTE_WRITE_WIDTH_A(6), .READ_LATENCY_A(1), .WRITE_MODE_A("read_first"),
        .ADDR_WIDTH_B(16), .WRITE_DATA_WIDTH_B(6), .READ_DATA_WIDTH_B(6),
        .BYTE_WRITE_WIDTH_B(6), .READ_LATENCY_B(1), .WRITE_MODE_B("read_first")
    ) fb (
        .clka(clk), .rsta(1'b0), .ena(1'b1), .regcea(1'b1),
        .wea(fb_we), .addra(fb_a_addr), .dina(fb_wdata), .douta(fb_rd_data),
        .clkb(clk_pixel), .rstb(1'b0), .enb(1'b1), .regceb(1'b1),
        .web(1'b0), .addrb(fb_b_addr), .dinb(6'd0), .doutb(fb_b_data),
        .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
        .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
        .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb()
    );

    // ------------------------------------------------------------------
    // Text RAM and font
    // ------------------------------------------------------------------
    (* ram_style = "block" *) logic [7:0] text_mem [0:2047];
    initial for (int i = 0; i < 2048; i++) text_mem[i] = 8'h20;
    always_ff @(posedge clk) begin
        if (text_we) text_mem[text_addr] <= text_wdata;
        text_rdata <= text_mem[text_addr];
    end

    (* rom_style = "block" *) logic [7:0] font [0:1023];
    initial $readmemh(`K9_FONT_MEM, font);

    // ------------------------------------------------------------------
    // Audio
    // ------------------------------------------------------------------
    logic [$clog2(AUDIO_CLK_DELAY)-1:0] audio_divider = 0;
    logic clk_audio = 0;
    always_ff @(posedge clk_pixel) begin
        if (audio_divider != AUDIO_CLK_DELAY - 1)
            audio_divider <= audio_divider + 1'b1;
        else begin
            clk_audio <= ~clk_audio;
            audio_divider <= 0;
        end
    end

    logic [15:0] sample_m;
    always_ff @(posedge clk) sample_m <= mute ? 16'd0 : sample;
    (* ASYNC_REG = "TRUE" *) logic [15:0] audio_s0, audio_s1;
    logic [15:0] audio_sample_word [1:0];
    always_ff @(posedge clk_pixel) begin
        audio_s0 <= sample_m;
        audio_s1 <= audio_s0;
        audio_sample_word[0] <= audio_s1;
        audio_sample_word[1] <= audio_s1;
    end

    (* ASYNC_REG = "TRUE" *) logic menu_s0, menu_s1;
    (* ASYNC_REG = "TRUE" *) logic [2:0] opt_s0, opt_s1;
    always_ff @(posedge clk_pixel) begin
        menu_s0 <= menu_on;
        menu_s1 <= menu_s0;
        opt_s0 <= {scanlines, aspect};
        opt_s1 <= opt_s0;
    end
    // Visible NES width: 256 pixels scaled to 960 (4:3), 822 (8:7 pixel
    // aspect, square at 3.21x) or 1280 (stretched), centred.
    wire [10:0] nes_w = opt_s1[1:0] == 2'd1 ? 11'd822 : opt_s1[1:0] == 2'd2 ? 11'd1280 : 11'd960;
    wire [10:0] nes_x0 = opt_s1[1:0] == 2'd1 ? 11'd229 : opt_s1[1:0] == 2'd2 ? 11'd0 : 11'd160;
    wire        scan_on = opt_s1[2];

    // ------------------------------------------------------------------
    // Video timing and scaling (NESTang): 256x224 visible -> 960x720
    // ------------------------------------------------------------------
    wire [10:0] cx;
    wire [9:0]  cy;
    wire [10:0] frame_width;
    wire [9:0]  frame_height;
    logic active = 0;
    logic [7:0] xx, yy;
    logic [10:0] xcnt, ycnt;
    logic [9:0] cy_r;
    assign fb_b_addr = {yy, xx} + 16'(8*256);
    wire [10:0] cx_next = cx == frame_width - 1'b1 ? 11'd0 : cx + 1'b1;
    logic dark_line = 0;

    always_ff @(posedge clk_pixel) begin
        logic active_t;
        logic [10:0] xcnt_next, ycnt_next;
        xcnt_next = xcnt + 11'd256;
        ycnt_next = ycnt + 11'd224;
        active_t = 0;
        if (cx_next == nes_x0) begin
            active_t = 1;
            active <= 1;
        end else if (cx_next == nes_x0 + nes_w) begin
            active_t = 0;
            active <= 0;
        end
        if (active_t | active) begin
            xcnt <= xcnt_next;
            if (xcnt_next >= nes_w) begin
                xcnt <= xcnt_next - nes_w;
                xx <= xx + 1'b1;
            end
        end
        cy_r <= cy;
        if (cy[0] != cy_r[0]) begin
            ycnt <= ycnt_next;
            if (ycnt_next >= 720) begin
                ycnt <= ycnt_next - 11'd720;
                yy <= yy + 1'b1;
            end
        end
        if (cx_next == nes_x0) begin
            xx <= 0;
            xcnt <= 0;
        end
        // darken the last output line of every NES line
        dark_line <= ycnt >= 11'(720 - 224);
        if (cy == 0) begin
            yy <= 0;
            ycnt <= 0;
        end
    end

    // ------------------------------------------------------------------
    // Menu text layer: cell counters run from cx/cy, 3-stage pipeline
    // ------------------------------------------------------------------
    logic       tx_in = 0;
    logic [1:0] tx_sub;
    logic [2:0] tx_fx;
    logic [5:0] tx_col;
    logic [1:0] ty_sub;
    logic [2:0] ty_fy;
    logic [4:0] ty_row;
    always_ff @(posedge clk_pixel) begin
        if (cx == XSTART - 3) begin
            tx_in <= 1; tx_sub <= 0; tx_fx <= 0; tx_col <= 0;
        end else if (tx_in) begin
            if (tx_sub == 2) begin
                tx_sub <= 0;
                if (tx_fx == 7) begin
                    tx_fx <= 0;
                    tx_col <= tx_col + 1'b1;
                    if (tx_col == 39) tx_in <= 0;
                end else tx_fx <= tx_fx + 1'b1;
            end else tx_sub <= tx_sub + 1'b1;
        end
        if (cx == frame_width - 1'b1) begin
            if (cy == frame_height - 1'b1) begin
                ty_sub <= 0; ty_fy <= 0; ty_row <= 0;
            end else if (ty_sub == 2) begin
                ty_sub <= 0;
                if (ty_fy == 7) begin
                    ty_fy <= 0;
                    ty_row <= ty_row + 1'b1;
                end else ty_fy <= ty_fy + 1'b1;
            end else ty_sub <= ty_sub + 1'b1;
        end
    end

    logic [7:0] t_char;
    logic [2:0] t_fx1, t_fx2;
    logic       t_in1, t_in2;
    logic [7:0] t_font;
    logic       t_hl2;
    always_ff @(posedge clk_pixel) begin
        t_char <= text_mem[{ty_row, tx_col}];
        t_fx1 <= tx_fx;
        t_in1 <= tx_in;
        t_font <= font[{t_char[6:0], ty_fy}];
        t_hl2 <= t_char[7];
        t_fx2 <= t_fx1;
        t_in2 <= t_in1;
    end

    localparam logic [23:0] MENU_BG = 24'h101c3c;
    localparam logic [23:0] MENU_FG = 24'he8e8e8;
    localparam logic [23:0] HL_BG   = 24'hf0a020;
    localparam logic [23:0] HL_FG   = 24'h101010;
    localparam logic [23:0] BORDER  = 24'h000000;

    logic [23:0] nes_palette [0:63];
    logic [23:0] rgb;
    always_ff @(posedge clk_pixel) begin
        if (menu_s1 && t_in2)
            rgb <= t_font[t_fx2] ? (t_hl2 ? HL_FG : MENU_FG) : (t_hl2 ? HL_BG : MENU_BG);
        else if (active && scan_on && dark_line)
            rgb <= {1'b0, nes_palette[fb_b_data][23:17], 1'b0, nes_palette[fb_b_data][15:9],
                    1'b0, nes_palette[fb_b_data][7:1]};
        else if (active)
            rgb <= nes_palette[fb_b_data];
        else
            rgb <= BORDER;
    end

    // ------------------------------------------------------------------
    // HDMI
    // ------------------------------------------------------------------
    logic [2:0] tmds;
    wire tmds_clock;
    hdmi #(
        .VIDEO_ID_CODE(4),
        .DVI_OUTPUT(0),
        .VIDEO_REFRESH_RATE(60.0),
        .IT_CONTENT(1),
        .AUDIO_RATE(AUDIO_RATE),
        .AUDIO_BIT_WIDTH(16),
        .VENDOR_NAME({"K9PLUS", 16'd0}),
        .PRODUCT_DESCRIPTION({"K9+ FPGA NES", 32'd0}),
        .START_X(0),
        .START_Y(0)
    ) hdmi_tx (
        .clk_pixel_x5(clk_pixel5),
        .clk_pixel(clk_pixel),
        .clk_audio(clk_audio),
        .rgb(rgb),
        .reset(1'b0),
        .audio_sample_word(audio_sample_word),
        .tmds(tmds),
        .tmds_clock(tmds_clock),
        .cx(cx),
        .cy(cy),
        .frame_width(frame_width),
        .frame_height(frame_height),
        .screen_width(),
        .screen_height()
    );

    OBUFDS #(.IOSTANDARD("TMDS_33")) obuf_clk (.I(tmds_clock), .O(tmds_clk_p), .OB(tmds_clk_n));
    genvar gi;
    generate
        for (gi = 0; gi < 3; gi++) begin : g_tmds
            OBUFDS #(.IOSTANDARD("TMDS_33")) obuf_d (.I(tmds[gi]), .O(tmds_d_p[gi]), .OB(tmds_d_n[gi]));
        end
    endgenerate

    // 2C02 palette: https://www.nesdev.org/wiki/PPU_palettes (as NESTang)
    assign nes_palette[0] = 24'h545454;  assign nes_palette[1] = 24'h001e74;  assign nes_palette[2] = 24'h081090;  assign nes_palette[3] = 24'h300088;
    assign nes_palette[4] = 24'h440064;  assign nes_palette[5] = 24'h5c0030;  assign nes_palette[6] = 24'h540400;  assign nes_palette[7] = 24'h3c1800;
    assign nes_palette[8] = 24'h202a00;  assign nes_palette[9] = 24'h083a00;  assign nes_palette[10] = 24'h004000; assign nes_palette[11] = 24'h003c00;
    assign nes_palette[12] = 24'h00323c; assign nes_palette[13] = 24'h000000; assign nes_palette[14] = 24'h000000; assign nes_palette[15] = 24'h000000;
    assign nes_palette[16] = 24'h989698; assign nes_palette[17] = 24'h084cc4; assign nes_palette[18] = 24'h3032ec; assign nes_palette[19] = 24'h5c1ee4;
    assign nes_palette[20] = 24'h8814b0; assign nes_palette[21] = 24'ha01464; assign nes_palette[22] = 24'h982220; assign nes_palette[23] = 24'h783c00;
    assign nes_palette[24] = 24'h545a00; assign nes_palette[25] = 24'h287200; assign nes_palette[26] = 24'h087c00; assign nes_palette[27] = 24'h007628;
    assign nes_palette[28] = 24'h006678; assign nes_palette[29] = 24'h000000; assign nes_palette[30] = 24'h000000; assign nes_palette[31] = 24'h000000;
    assign nes_palette[32] = 24'heceeec; assign nes_palette[33] = 24'h4c9aec; assign nes_palette[34] = 24'h787cec; assign nes_palette[35] = 24'hb062ec;
    assign nes_palette[36] = 24'he454ec; assign nes_palette[37] = 24'hec58b4; assign nes_palette[38] = 24'hec6a64; assign nes_palette[39] = 24'hd48820;
    assign nes_palette[40] = 24'ha0aa00; assign nes_palette[41] = 24'h74c400; assign nes_palette[42] = 24'h4cd020; assign nes_palette[43] = 24'h38cc6c;
    assign nes_palette[44] = 24'h38b4cc; assign nes_palette[45] = 24'h3c3c3c; assign nes_palette[46] = 24'h000000; assign nes_palette[47] = 24'h000000;
    assign nes_palette[48] = 24'heceeec; assign nes_palette[49] = 24'ha8ccec; assign nes_palette[50] = 24'hbcbcec; assign nes_palette[51] = 24'hd4b2ec;
    assign nes_palette[52] = 24'hecaeec; assign nes_palette[53] = 24'hecaed4; assign nes_palette[54] = 24'hecb4b0; assign nes_palette[55] = 24'he4c490;
    assign nes_palette[56] = 24'hccd278; assign nes_palette[57] = 24'hb4de78; assign nes_palette[58] = 24'ha8e290; assign nes_palette[59] = 24'h98e2b4;
    assign nes_palette[60] = 24'ha0d6e4; assign nes_palette[61] = 24'ha0a2a0; assign nes_palette[62] = 24'h000000; assign nes_palette[63] = 24'h000000;
endmodule
