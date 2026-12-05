`timescale 1ns/1ps

`ifndef K9_FONT_MEM
`define K9_FONT_MEM "font8x8.mem"
`endif

// SNES RGB555 capture and DSP-cadenced audio, with the shared K9 HDMI/menu shell.
module snes_video (
    input  wire        clk,            // SNES master clock
    input  wire        resetn,
    input wire dotclk,hde,vde,
    input wire [8:0] x,y,
    input wire [14:0] pixel,
    input wire [15:0] fb_rd_addr,
    output reg [5:0] fb_rd_data,
    output reg fb_rd_valid=0,
    output reg [15:0] fb_rd_addr_q,
    input wire audio_ready,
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
    localparam int GB_X0 = (1280 - 768) / 2;
    localparam int AUDIO_RATE = 32000;
    localparam int CLKFRQ = 74375;  // kHz

    // ------------------------------------------------------------------
    // Framebuffer capture and 224/239-line display selection
    // ------------------------------------------------------------------
    reg dot_d=0,vde_d=0,overscan=0,saw_overscan=0;
    always @(posedge clk)begin
      vde_d<=vde;
      if(vde&&y[7:0]>=224)saw_overscan<=1;
      if(vde_d&&!vde)begin overscan<=saw_overscan;saw_overscan<=0;end
    end
    (* ASYNC_REG="TRUE" *) reg [1:0] overscan_sync=0;
    always @(posedge clk_pixel)overscan_sync<={overscan_sync[0],overscan};
    wire [9:0] image_top=overscan_sync[1]?10'd0:10'd24;
    wire [9:0] image_bottom=overscan_sync[1]?10'd720:10'd696;

    // Register the complete write transaction before the BRAM address mux.
    // Independent-clock read/write overlap requires WRITE_FIRST (UG473).
    reg fb_we=0;
    reg [15:0] fb_waddr;
    reg [14:0] fb_wdata;
    wire [15:0] fb_a_addr=fb_we?fb_waddr:fb_rd_addr;
    logic [15:0] fb_b_addr;
    wire [14:0] fb_b_data,debug_pixel;
    always @(posedge clk)begin
      dot_d<=dotclk;
      fb_we<=dotclk&&!dot_d&&hde&&vde&&y[7:0]<240;
      fb_waddr<={y[7:0],x[8:1]};
      fb_wdata<=pixel;
      fb_rd_addr_q<=fb_rd_addr;
      fb_rd_valid<=!fb_we;
    end
    always @* fb_rd_data={debug_pixel[4:3],debug_pixel[9:8],debug_pixel[14:13]};

    xpm_memory_tdpram #(
        .MEMORY_SIZE(65536 * 15),
        .MEMORY_PRIMITIVE("block"),
        .CLOCKING_MODE("independent_clock"),
        .MEMORY_INIT_FILE("none"),
        .USE_MEM_INIT(0),
        .WAKEUP_TIME("disable_sleep"),
        .ADDR_WIDTH_A(16), .WRITE_DATA_WIDTH_A(15), .READ_DATA_WIDTH_A(15),
        .BYTE_WRITE_WIDTH_A(15), .READ_LATENCY_A(1), .WRITE_MODE_A("write_first"),
        .ADDR_WIDTH_B(16), .WRITE_DATA_WIDTH_B(15), .READ_DATA_WIDTH_B(15),
        .BYTE_WRITE_WIDTH_B(15), .READ_LATENCY_B(1), .WRITE_MODE_B("write_first")
    ) fb (
        .clka(clk), .rsta(1'b0), .ena(1'b1), .regcea(1'b1),
        .wea(fb_we), .addra(fb_a_addr), .dina(fb_wdata), .douta(debug_pixel),
        .clkb(clk_pixel), .rstb(1'b0), .enb(1'b1), .regceb(1'b1),
        .web(1'b0), .addrb(fb_b_addr), .dinb(15'd0), .doutb(fb_b_data),
        .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
        .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
        .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb()
    );

    // ------------------------------------------------------------------
    // Text RAM and font
    // ------------------------------------------------------------------
    (* ram_style = "distributed" *) logic [7:0] text_mem [0:2047];
    initial for (int i = 0; i < 2048; i++) text_mem[i] = 8'h20;
    always_ff @(posedge clk) begin
        if (text_we) text_mem[text_addr] <= text_wdata;
        text_rdata <= text_mem[text_addr];
    end

    (* rom_style = "distributed" *) logic [7:0] font [0:1023];
    initial $readmemh(`K9_FONT_MEM, font);

    // ------------------------------------------------------------------
    // Audio
    // ------------------------------------------------------------------
    // Samples cross as a stable stereo bundle, qualified by a synchronized
    // toggle. HDMI CTS follows the DSP's actual ~32 kHz cadence.
    reg [15:0] sample_hold_l=0,sample_hold_r=0;
    reg sample_toggle=0;
    always @(posedge clk)if(audio_ready)begin
      sample_hold_l<=mute?16'd0:sample_l;
      sample_hold_r<=mute?16'd0:sample_r;
      sample_toggle<=~sample_toggle;
    end
    (* ASYNC_REG="TRUE" *) reg [2:0] sample_sync=0;
    reg sample_seen=0,clk_audio=0;
    reg [11:0] silence_count=0;
    logic [15:0] audio_sample_word[1:0];
    always @(posedge clk_pixel)begin
      sample_sync<={sample_sync[1:0],sample_toggle};
      sample_seen<=sample_sync[2];clk_audio<=0;
      if(sample_sync[2]!=sample_seen)begin
        audio_sample_word[0]<=sample_hold_l;
        audio_sample_word[1]<=sample_hold_r;
        clk_audio<=1;silence_count<=0;
      end else if(silence_count==12'd3000)begin
        // Also transmit silence while the core is held in reset/menu.
        audio_sample_word[0]<=0;audio_sample_word[1]<=0;
        clk_audio<=1;silence_count<=0;
      end else silence_count<=silence_count+1'b1;
    end

    (* ASYNC_REG = "TRUE" *) logic menu_s0, menu_s1;
    (* ASYNC_REG = "TRUE" *) logic [2:0] opt_s0, opt_s1;
    always_ff @(posedge clk_pixel) begin
        menu_s0 <= menu_on;
        menu_s1 <= menu_s0;
        opt_s0 <= {scanlines, aspect};
        opt_s1 <= opt_s0;
    end
    wire scan_on = opt_s1[2];

    // ------------------------------------------------------------------
    // Scan-out: 3x3 pixels, centered 768-pixel-wide image
    // ------------------------------------------------------------------
    wire [10:0] cx;
    wire [9:0]  cy;
    wire [10:0] frame_width;
    wire [9:0]  frame_height;
    wire [10:0] cx_next = cx == frame_width - 1'b1 ? 11'd0 : cx + 1'b1;
    logic active = 0;
    logic [7:0]  xx;
    logic [2:0]  xsub, ysub;
    logic [15:0] line_base;
    logic        dark_line = 0;
    assign fb_b_addr = line_base + xx;
    always_ff @(posedge clk_pixel) begin
        if (cx_next == GB_X0) begin
            active <= cy >= image_top && cy < image_bottom; xx <= 0; xsub <= 0;
        end else if (active) begin
            if (xsub == 2) begin
                xsub <= 0;
                if (xx == 255) active <= 0;
                else xx <= xx + 1'b1;
            end else xsub <= xsub + 1'b1;
        end
        if (cx == frame_width - 1'b1) begin
            if (cy >= image_bottom || cy < image_top) begin
                ysub <= 0; line_base <= 0;
            end else if (ysub == 2) begin
                ysub <= 0; line_base <= line_base + 16'd256;
            end else ysub <= ysub + 1'b1;
        end
        dark_line <= ysub == 2;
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

    wire [23:0] gb_rgb = {fb_b_data[4:0], fb_b_data[4:2], fb_b_data[9:5], fb_b_data[9:7],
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
        .PRODUCT_DESCRIPTION({"K9+ FPGA SNES", 24'd0}),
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

endmodule
