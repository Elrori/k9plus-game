`timescale 1ns/1ps

`ifndef K9_BUILD_ID
`define K9_BUILD_ID 32'h0
`endif

// K9+ FPGA NES console top level.
//
// NES core, mappers, APU, PPU and GameLoader: NESTang (third_party/nestang).
// Board specific parts: clocks, SDRAM controller, HDMI, SD card, Ethernet
// control and the menu/system controller.
module k9nes_top (
    input  wire        clk_25m,
    input  wire [3:0]  key_n,
    input  wire        pad_uart_rx,
    output wire [1:0]  led,

    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n,

    output wire        sdram_clk,
    output wire [10:0] sdram_addr,
    output wire [1:0]  sdram_ba,
    output wire        sdram_ras_n,
    output wire        sdram_cas_n,
    output wire        sdram_we_n,
    inout  wire [31:0] sdram_dq,

    output wire        sd_cs_n,
    output wire        sd_sck,
    output wire        sd_mosi,
    input  wire        sd_miso,

    output wire        eth_tx_clk,
    output wire [3:0]  eth_tx_data,
    output wire        eth_tx_ctl,
    output wire        eth_rst_n,
    input  wire        eth_rx_clk,
    input  wire [3:0]  eth_rx_data,
    input  wire        eth_rx_ctl,
    output wire        eth_mdc,
    inout  wire        eth_mdio,

    output wire        flash_cs_n,
    output wire        flash_mosi,
    input  wire        flash_miso,
    output wire        flash_wp_n,
    output wire        flash_hold_n
);
    // ------------------------------------------------------------------
    // Clocks and resets
    // ------------------------------------------------------------------
    wire clk, fclk, clk_sdpin, nes_locked;
    wire clk_pixel, clk_pixel5, hdmi_locked;
    wire clk_200m, ref_locked;
    wire ps_en, ps_incdec, ps_done;
    k9_clocks clocks (
        .clk_25m, .clk_nes(clk), .clk_sdram(fclk), .clk_sdpin, .nes_locked,
        .ps_en, .ps_incdec, .ps_done,
        .clk_pixel, .clk_pixel5, .hdmi_locked, .clk_200m, .ref_locked
    );

    logic [15:0] rst_pipe = '1;
    always_ff @(posedge clk)
        rst_pipe <= nes_locked ? {rst_pipe[14:0], 1'b0} : '1;
    wire rst = rst_pipe[15];
    wire sys_resetn = !rst;

    (* ASYNC_REG = "TRUE" *) logic [1:0] fresetn_sync = 0;
    always_ff @(posedge fclk) fresetn_sync <= {fresetn_sync[0], sys_resetn};
    wire fresetn = fresetn_sync[1];

    ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .SRTYPE("SYNC")) sdram_clk_oddr (
        .C(clk_sdpin), .CE(1'b1), .D1(1'b1), .D2(1'b0), .Q(sdram_clk), .R(1'b0), .S(1'b0)
    );

    // ------------------------------------------------------------------
    // NES
    // ------------------------------------------------------------------
    logic reset_nes = 1;
    logic clkref = 0;
    wire [5:0] color;
    wire [15:0] sample;
    wire [8:0] scanline, cycle;
    wire [2:0] joypad_out;
    wire [1:0] joypad_clock;
    wire [4:0] joypad1_data, joypad2_data;
    wire [2:0] nes_ce;

    wire [21:0] memory_addr_cpu, memory_addr_ppu;
    wire memory_read_cpu, memory_read_ppu, memory_write_cpu, memory_write_ppu;
    wire [7:0] memory_din_cpu, memory_din_ppu, memory_dout_cpu, memory_dout_ppu;

    logic [63:0] mapper_flags = 0;
    wire int_audio = 1'b1;
    wire ext_audio = (mapper_flags[7:0] == 19) | (mapper_flags[7:0] == 24) |
                     (mapper_flags[7:0] == 26);

    NES nes (
        .clk(clk), .reset_nes(reset_nes), .cold_reset(1'b0),
        .sys_type(2'b00), .nes_div(nes_ce),
        .mapper_flags(mapper_flags),
        .sample(sample), .color(color),
        .joypad_out(joypad_out), .joypad_clock(joypad_clock),
        .joypad1_data(joypad1_data), .joypad2_data(joypad2_data),
        .fds_busy(1'b0), .fds_eject(1'b0), .diskside_req(), .diskside(2'b00),
        .audio_channels(5'b11111),
        .cpumem_addr(memory_addr_cpu), .cpumem_read(memory_read_cpu),
        .cpumem_din(memory_din_cpu), .cpumem_write(memory_write_cpu),
        .cpumem_dout(memory_dout_cpu),
        .ppumem_addr(memory_addr_ppu), .ppumem_read(memory_read_ppu),
        .ppumem_write(memory_write_ppu), .ppumem_din(memory_din_ppu),
        .ppumem_dout(memory_dout_ppu),
        .bram_addr(), .bram_din(8'h00), .bram_dout(), .bram_write(), .bram_override(),
        .cycle(cycle), .scanline(scanline),
        .int_audio(int_audio), .ext_audio(ext_audio),
        .apu_ce(), .gg(1'b0), .gg_code(129'd0), .gg_avail(), .gg_reset(1'b0),
        .emphasis(), .save_written()
    );

    // ------------------------------------------------------------------
    // ROM loader (NESTang GameLoader)
    // ------------------------------------------------------------------
    wire loading;
    wire [7:0] load_data;
    wire load_strobe;
    wire [21:0] loader_addr;
    wire [7:0] loader_write_data;
    wire loader_write;
    wire [63:0] loader_flags;
    wire loader_done, loader_fail;
    logic loading_r = 0;
    always_ff @(posedge clk) loading_r <= loading;
    wire loader_reset = loading & ~loading_r;

    GameLoader loader (
        .clk(clk), .reset(rst | loader_reset), .downloading(loading),
        .filetype(8'b0000_0010), .is_bios(1'b0), .invert_mirroring(1'b0),
        .indata(load_data), .indata_clk(load_strobe),
        .mem_addr(loader_addr), .mem_data(loader_write_data), .mem_write(loader_write),
        .bios_download(), .mapper_flags(loader_flags), .busy(), .done(loader_done),
        .error(loader_fail), .rom_loaded()
    );

    logic loader_write_mem = 0, loader_write_r = 0;
    logic [7:0] loader_write_data_mem;
    logic [21:0] loader_addr_mem;
    always_ff @(posedge clk) begin
        loader_write_r <= loader_write;
        loader_write_mem <= loader_write || loader_write_r;     // 2-cycle pulse
        if (loader_write) begin
            loader_addr_mem <= loader_addr;
            loader_write_data_mem <= loader_write_data;
        end
        if (loader_done) mapper_flags <= loader_flags;
    end

    // ------------------------------------------------------------------
    // System controller
    // ------------------------------------------------------------------
    wire nes_run, menu_on, scanlines;
    wire [1:0] aspect;
    wire [11:0] joy1, joy2;
    wire mem_active, mem_we, mem_oe;
    wire [21:0] mem_addr;
    wire [7:0] mem_din;
    wire sdram_busy;

    wire nes_hold = loading | ~nes_run;
    logic nes_hold_r = 1;
    always_ff @(posedge clk) begin
        nes_hold_r <= nes_hold;
        clkref <= ~clkref;
        if (!nes_hold && nes_hold_r) begin
            reset_nes <= 0;
            clkref <= 1;
        end else if (nes_hold) begin
            reset_nes <= 1;
        end
        if (rst) reset_nes <= 1;
    end

    // ------------------------------------------------------------------
    // SDRAM
    // ------------------------------------------------------------------
    wire [21:0] addrB = loading ? loader_addr_mem : mem_active ? mem_addr : memory_addr_cpu;
    wire weB = loading ? loader_write_mem : mem_active ? mem_we : memory_write_cpu;
    wire [7:0] dinB = loading ? loader_write_data_mem : mem_active ? mem_din : memory_dout_cpu;
    wire oeB = loading ? 1'b0 : mem_active ? mem_oe : memory_read_cpu;
    wire [7:0] doutB;
    assign memory_din_cpu = doutB;

    // clkref and the request signals are NES-clock registers sampled in the
    // phase-related 4x clock domain.
    sdram_k9 #(.CL(2)) sdram (
        .clk(fclk), .resetn(fresetn), .clkref(clkref), .busy(sdram_busy),
        .SDRAM_DQ(sdram_dq), .SDRAM_A(sdram_addr), .SDRAM_BA(sdram_ba),
        .SDRAM_nRAS(sdram_ras_n), .SDRAM_nCAS(sdram_cas_n), .SDRAM_nWE(sdram_we_n),
        .addrA(memory_addr_ppu), .weA(memory_write_ppu), .dinA(memory_dout_ppu),
        .oeA(memory_read_ppu), .doutA(memory_din_ppu),
        .addrB(addrB), .weB(weB), .dinB(dinB), .oeB(oeB), .doutB(doutB)
    );

    // ------------------------------------------------------------------
    // Joypads (NESTang): SNES-style 12-bit button words from the system.
    // bit 0 A, 1 B, 2 SELECT, 3 START, 4 UP, 5 DOWN, 6 LEFT, 7 RIGHT,
    // 8 turbo A, 9 turbo B.
    // ------------------------------------------------------------------
    wire auto_a, auto_b, auto_a2, auto_b2;
    Autofire #(.FREQ(21_484_375)) af_a (.clk(clk), .resetn(sys_resetn), .btn(joy1[8]), .out(auto_a));
    Autofire #(.FREQ(21_484_375)) af_b (.clk(clk), .resetn(sys_resetn), .btn(joy1[9]), .out(auto_b));
    Autofire #(.FREQ(21_484_375)) af_a2 (.clk(clk), .resetn(sys_resetn), .btn(joy2[8]), .out(auto_a2));
    Autofire #(.FREQ(21_484_375)) af_b2 (.clk(clk), .resetn(sys_resetn), .btn(joy2[9]), .out(auto_b2));

    logic [7:0] joypad_bits, joypad_bits2;
    logic [1:0] last_joypad_clock;
    always_ff @(posedge clk) begin
        if (joypad_out[0]) begin
            joypad_bits <= {joy1[7:2], joy1[1] | auto_b, joy1[0] | auto_a};
            joypad_bits2 <= {joy2[7:2], joy2[1] | auto_b2, joy2[0] | auto_a2};
        end
        if (!joypad_clock[0] && last_joypad_clock[0])
            joypad_bits <= {1'b1, joypad_bits[7:1]};
        if (!joypad_clock[1] && last_joypad_clock[1])
            joypad_bits2 <= {1'b1, joypad_bits2[7:1]};
        last_joypad_clock <= joypad_clock;
    end
    assign joypad1_data = {4'b0000, joypad_bits[0]};
    assign joypad2_data = {4'b0000, joypad_bits2[0]};

    // ------------------------------------------------------------------
    // Video / audio
    // ------------------------------------------------------------------
    wire [10:0] text_addr;
    wire text_we;
    wire [7:0] text_wdata, text_rdata;
    wire [15:0] fb_rd_addr, fb_rd_addr_q;
    wire [5:0] fb_rd_data;
    wire fb_rd_valid;
    nes_video video (
        .clk(clk), .resetn(sys_resetn),
        .color(color), .cycle(cycle), .scanline(scanline), .sample(sample >> 1),
        .menu_on(menu_on), .mute(menu_on || !nes_run),
        .aspect(aspect), .scanlines(scanlines),
        .text_addr, .text_we, .text_wdata, .text_rdata,
        .fb_rd_addr, .fb_rd_data, .fb_rd_valid, .fb_rd_addr_q,
        .clk_pixel, .clk_pixel5,
        .tmds_clk_p, .tmds_clk_n, .tmds_d_p, .tmds_d_n
    );

    // ------------------------------------------------------------------
    // SD card
    // ------------------------------------------------------------------
    wire sd_init_req, sd_rd_req, sd_wr_req;
    wire [31:0] sd_lba;
    wire sd_ready, sd_busy, sd_done, sd_err, sd_sdhc, sd_rd_valid;
    wire [7:0] sd_err_code, sd_rd_data, sd_wr_data;
    wire [8:0] sd_wr_addr;
    sd_spi sd (
        .clk(clk), .rst(rst),
        .sd_cs_n, .sd_sck, .sd_mosi, .sd_miso,
        .init_req(sd_init_req), .rd_req(sd_rd_req), .wr_req(sd_wr_req), .lba(sd_lba),
        .ready(sd_ready), .busy(sd_busy), .done(sd_done), .err(sd_err),
        .err_code(sd_err_code), .sdhc(sd_sdhc),
        .rd_data(sd_rd_data), .rd_valid(sd_rd_valid),
        .wr_addr(sd_wr_addr), .wr_data(sd_wr_data)
    );

    // ------------------------------------------------------------------
    // Ethernet
    // ------------------------------------------------------------------
    assign eth_rst_n = 1'b1;
    assign eth_mdc = 1'b0;
    assign eth_mdio = 1'bz;
    wire [9:0] rx_dout;
    wire rx_empty, rx_rd_en;
    wire [7:0] tx_din;
    wire tx_wr_en, tx_room, tx_commit, eth_activity;
    (* mark_debug = "true" *) wire eth_clk_beat;
    (* mark_debug = "true" *) logic [7:0] dbg_rx_seen = 0;
    always_ff @(posedge clk) if (!rx_empty && dbg_rx_seen != 8'hff) dbg_rx_seen <= dbg_rx_seen + 1'b1;
    k9_eth eth (
        .clk_200m, .ref_locked,
        .eth_rx_clk, .eth_rx_data, .eth_rx_ctl,
        .eth_tx_clk, .eth_tx_data, .eth_tx_ctl,
        .sys_clk(clk), .sys_rst(rst),
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room, .tx_commit, .eth_activity, .eth_clk_beat
    );

    wire fl_go, fl_done, fl_rd_valid, iprog_go;
    wire [2:0] fl_op;
    wire [23:0] fl_addr, iprog_addr;
    wire [9:0] fl_len;
    wire [31:0] fl_info;
    wire [7:0] fl_rd_data, fl_wr_idx;
    spi_flash flash (
        .clk(clk), .rst(rst),
        .flash_cs_n, .flash_mosi, .flash_miso, .flash_wp_n, .flash_hold_n,
        .op_go(fl_go), .op(fl_op), .addr(fl_addr), .rd_len(fl_len),
        .busy(), .done(fl_done), .info(fl_info),
        .rd_data(fl_rd_data), .rd_valid(fl_rd_valid),
        .wr_idx(fl_wr_idx), .wr_data(sd_wr_data)
    );
    wire icap_we;
    wire [3:0] icap_idx;
    wire [31:0] icap_word;
    wire [4:0] icap_n;
    k9_iprog iprog (.clk(clk), .go(iprog_go), .addr(iprog_addr),
                    .raw_we(icap_we), .raw_idx(icap_idx), .raw_word(icap_word), .raw_n(icap_n));

    k9_system #(.CLK_HZ(21_484_375), .BUILD_ID(`K9_BUILD_ID)) system (
        .clk(clk), .rst(rst), .key_n, .pad_uart_rx,
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room, .tx_commit, .eth_activity,
        .sd_init_req, .sd_rd_req, .sd_wr_req, .sd_lba,
        .sd_ready, .sd_busy, .sd_done, .sd_err, .sd_err_code, .sd_sdhc,
        .sd_rd_data, .sd_rd_valid, .sd_wr_addr, .sd_wr_data,
        .loading, .load_data, .load_strobe,
        .loader_done, .loader_fail, .mapper_flags(loader_flags),
        .nes_run, .menu_on, .aspect, .scanlines, .joy1, .joy2,
        .text_addr, .text_we, .text_wdata, .text_rdata,
        .fb_rd_addr, .fb_rd_data, .fb_rd_valid, .fb_rd_addr_q,
        .mem_active, .mem_addr, .mem_we, .mem_oe, .mem_din, .mem_dout(doutB),
        .sdram_busy,
        .ps_en, .ps_incdec, .ps_done,
        .fl_go, .fl_op, .fl_addr, .fl_len, .fl_done, .fl_info,
        .fl_rd_data, .fl_rd_valid, .fl_wr_idx, .iprog_go, .iprog_addr,
        .icap_we, .icap_idx, .icap_word, .icap_n,
        .led
    );
endmodule
