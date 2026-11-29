`timescale 1ns/1ps

`ifndef K9_BUILD_ID
`define K9_BUILD_ID 32'h0
`endif

// K9+ Game Boy / Game Boy Color core (MiSTer Gameboy core in
// third_party/gameboy).  Same board shell as k9nes_top: HDMI, SD library and
// menu, Ethernet control, SPI flash / warm boot.
module k9gb_top (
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
    // Clocks: clk 33.33 MHz (GB system clock, 8x 4.19 MHz nominal, 0.66% slow),
    // clk_ram 66.67 MHz for the SDRAM.
    // ------------------------------------------------------------------
    wire clk, clk_ram, clk_sdpin, core_locked;
    wire clk_pixel, clk_pixel5, hdmi_locked, clk_200m, ref_locked;
    wire ps_en, ps_incdec, ps_done;
    k9_clocks #(.CORE_MULT(32.0), .CORE_DIV(1), .CORE_O0(24.0), .CORE_O1(12)) clocks (
        .clk_25m, .clk_nes(clk), .clk_sdram(clk_ram), .clk_sdpin, .nes_locked(core_locked),
        .ps_en, .ps_incdec, .ps_done,
        .clk_pixel, .clk_pixel5, .hdmi_locked, .clk_200m, .ref_locked
    );
    logic [15:0] rst_pipe = '1;
    always_ff @(posedge clk) rst_pipe <= core_locked ? {rst_pipe[14:0], 1'b0} : '1;
    wire rst = rst_pipe[15];
    (* ASYNC_REG = "TRUE" *) logic [1:0] rresetn_sync = 0;
    always_ff @(posedge clk_ram) rresetn_sync <= {rresetn_sync[0], !rst};
    ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .SRTYPE("SYNC")) sdram_clk_oddr (
        .C(clk_sdpin), .CE(1'b1), .D1(1'b1), .D2(1'b0), .Q(sdram_clk), .R(1'b0), .S(1'b0)
    );

    // ------------------------------------------------------------------
    // System controller and shell
    // ------------------------------------------------------------------
    wire loading, load_strobe, nes_run, menu_on, scanlines;
    wire [1:0] aspect;
    wire [7:0] load_data;
    wire [11:0] joy1, joy2;
    wire mem_active, mem_we, mem_oe;
    wire [21:0] mem_addr;
    wire [7:0] mem_din;
    wire sdram_busy;
    wire [10:0] text_addr;
    wire text_we;
    wire [7:0] text_wdata, text_rdata;
    wire [15:0] fb_rd_addr;

    // ROM loading: bytes go to the SDRAM (packed) and, as 16-bit words, to
    // cart_top so it can parse the cartridge header like a MiSTer download.
    logic [21:0] dl_count = 0;
    logic        dl_wr = 0;
    logic [21:0] dl_addr;
    logic [7:0]  dl_data, dl_low;
    logic        ioctl_wr = 0;
    logic [24:0] ioctl_addr;
    logic [15:0] ioctl_dout;
    logic        loading_r = 0;
    logic        loader_done = 0, loader_fail = 0;
    always_ff @(posedge clk) begin
        dl_wr <= 0;
        ioctl_wr <= 0;
        loading_r <= loading;
        if (loading && !loading_r) begin
            dl_count <= 0; loader_done <= 0; loader_fail <= 0;
        end
        if (loading && load_strobe) begin
            dl_wr <= 1; dl_addr <= dl_count; dl_data <= load_data;
            if (!dl_count[0]) dl_low <= load_data;
            else begin
                ioctl_wr <= 1;
                ioctl_addr <= {3'd0, dl_count[21:1], 1'b0};
                ioctl_dout <= {load_data, dl_low};
            end
            dl_count <= dl_count + 1'b1;
        end
        if (!loading && loading_r) begin
            loader_done <= dl_count >= 22'h150;
            loader_fail <= dl_count < 22'h150;
        end
    end

    // ------------------------------------------------------------------
    // Game Boy
    // ------------------------------------------------------------------
    wire reset = rst | loading | !nes_run;
    wire ce_cpu, ce_cpu_n, ce_cpu2x;
    wire [14:0] cart_addr;
    wire cart_a15, cart_rd, cart_wr, cart_oe, nCS, sdram_rd;
    wire [7:0] cart_do, cart_di;
    wire [15:0] gb_audio_l, gb_audio_r;
    wire lcd_clkena, lcd_on, lcd_vsync, speed, dma_on;
    wire [14:0] lcd_data;
    wire [1:0] lcd_data_gb, lcd_mode, joy_p54;
    wire [22:0] mbc_addr;
    wire cram_rd, cram_wr, is_cram_addr;
    wire [16:0] cram_addr;
    wire [7:0] cart_ram_size, sdram_dout;
    wire isGBC_game;
    logic isGBC = 0;
    always_ff @(posedge clk) if (loading) isGBC <= isGBC_game;

    speedcontrol speedcontrol (
        .clk_sys(clk), .pause(1'b0), .speedup(1'b0), .cart_act(cart_wr | cart_rd),
        .save_act(1'b0), .DMA_on(dma_on), .ce(ce_cpu), .ce_n(ce_cpu_n), .ce_2x(ce_cpu2x),
        .refresh(), .ff_on()
    );

    // NES-layout buttons -> GB P14/P15 matrix (0 = pressed)
    wire [3:0] joy_dir = ~{joy1[5], joy1[4], joy1[6], joy1[7]} | {4{joy_p54[0]}};
    wire [3:0] joy_btn = ~{joy1[3], joy1[2], joy1[1], joy1[0]} | {4{joy_p54[1]}};

    gb gb (
        .reset(reset), .clk_sys(clk), .ce(ce_cpu), .ce_n(ce_cpu_n), .ce_2x(ce_cpu2x),
        .joystick(8'd0), .isGBC(isGBC), .real_cgb_boot(1'b0), .isSGB(1'b0), .extra_spr_en(1'b0),
        .ext_bus_addr(cart_addr), .ext_bus_a15(cart_a15), .cart_rd(cart_rd), .cart_wr(cart_wr),
        .cart_do(cart_do), .cart_di(cart_di), .cart_oe(cart_oe), .nCS(nCS), .PHI(),
        .sdram_rd(sdram_rd),
        .cgb_boot_download(1'b0), .dmg_boot_download(1'b0), .sgb_boot_download(1'b0),
        .ioctl_wr(1'b0), .ioctl_addr(25'd0), .ioctl_dout(16'd0),
        .boot_gba_en(1'b0), .fast_boot_en(1'b0),
        .audio_l(gb_audio_l), .audio_r(gb_audio_r), .audio_no_pops(1'b0), .megaduck(1'b0),
        .lcd_clkena(lcd_clkena), .lcd_data(lcd_data), .lcd_data_gb(lcd_data_gb),
        .lcd_mode(lcd_mode), .lcd_on(lcd_on), .lcd_vsync(lcd_vsync),
        .joy_p54(joy_p54), .joy_din(joy_dir & joy_btn), .speed(speed), .DMA_on(dma_on),
        .gg_reset(1'b0), .gg_en(1'b0), .gg_code(129'd0), .gg_available(),
        .sc_int_clock2(), .serial_clk_in(1'b0), .serial_clk_out(), .serial_data_in(1'b1),
        .serial_data_out(),
        .increaseSSHeaderCount(1'b0), .cart_ram_size(cart_ram_size),
        .save_state(1'b0), .load_state(1'b0), .savestate_number(2'd0),
        .sleep_savestate(), .savestate_ovr(),
        .SaveStateExt_Din(), .SaveStateExt_Adr(), .SaveStateExt_wren(), .SaveStateExt_rst(),
        .SaveStateExt_Dout(64'd0), .SaveStateExt_load(),
        .Savestate_CRAMAddr(), .Savestate_CRAMRdEn(), .Savestate_CRAMRWrEn(),
        .Savestate_CRAMWriteData(), .Savestate_CRAMReadData(16'd0),
        .SAVE_out_Din(), .SAVE_out_Dout(64'd0), .SAVE_out_Adr(), .SAVE_out_rnw(),
        .SAVE_out_ena(), .SAVE_out_be(), .SAVE_out_done(1'b0),
        .savestate_sdram_busy(1'b0), .rewind_on(1'b0), .rewind_active(1'b0)
    );

    logic ce_32k = 0;
    logic [9:0] ce_32k_div = 0;
    always_ff @(posedge clk) begin
        ce_32k_div <= ce_32k_div + 1'b1;
        ce_32k <= !ce_32k_div;
    end

    cart_top cart (
        .reset(reset), .clk_sys(clk), .ce_cpu(ce_cpu), .ce_cpu2x(ce_cpu2x), .speed(speed),
        .megaduck(1'b0), .duck_md0_mode(1'b0), .mapper_sel(3'd0),
        .cart_addr(cart_addr), .cart_a15(cart_a15), .cart_rd(cart_rd), .cart_wr(cart_wr),
        .cart_do(cart_do), .cart_di(cart_di), .cart_oe(cart_oe), .nCS(nCS),
        .mbc_addr(mbc_addr), .dn_write(), .cart_ready(),
        .is_cram_addr(is_cram_addr), .cram_rd(cram_rd), .cram_wr(cram_wr), .cram_bram_wr(),
        .cram_addr(cram_addr),
        .cart_download(loading), .ram_mask_file(), .ram_size(cart_ram_size),
        .has_save(), .bram_save(), .isGBC_game(isGBC_game), .isSGB_game(),
        .ioctl_download(loading), .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr),
        .ioctl_dout(ioctl_dout), .ioctl_wait(),
        .bk_wr(1'b0), .bk_rtc_wr(1'b0), .bk_addr(17'd0), .bk_data(16'd0), .bk_q(),
        .img_size({42'd0, dl_count}), .rom_di(sdram_dout),
        .joystick_analog_0(16'd0), .ce_32k(ce_32k), .RTC_time(33'd0),
        .RTC_timestampOut(), .RTC_savedtimeOut(), .RTC_inuse(),
        .SaveStateExt_Din(64'd0), .SaveStateExt_Adr(10'd0), .SaveStateExt_wren(1'b0),
        .SaveStateExt_rst(1'b0), .SaveStateExt_Dout(), .savestate_load(1'b0),
        .savestate_ovr(1'b0), .Savestate_CRAMAddr(20'd0), .Savestate_CRAMRWrEn(1'b0),
        .Savestate_CRAMWriteData(16'd0), .Savestate_CRAM_Q(), .rumbling()
    );

    // ------------------------------------------------------------------
    // SDRAM
    // ------------------------------------------------------------------
    wire [24:0] sd_addr = is_cram_addr ? {2'b01, 6'd0, cram_addr} : {2'b00, mbc_addr};
    sdram_gb #(.FREQ(66_666_667)) sdram (
        .clk(clk_ram), .resetn(rresetn_sync[1]), .busy(sdram_busy),
        .SDRAM_DQ(sdram_dq), .SDRAM_A(sdram_addr), .SDRAM_BA(sdram_ba),
        .SDRAM_nRAS(sdram_ras_n), .SDRAM_nCAS(sdram_cas_n), .SDRAM_nWE(sdram_we_n),
        .addr(sd_addr), .rd(~loading & sdram_rd), .wr(cram_wr), .din(cart_di), .dout(sdram_dout),
        .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data)
    );

    // ------------------------------------------------------------------
    // Video / audio
    // ------------------------------------------------------------------
    gb_video video (
        .clk(clk), .resetn(!rst), .ce(ce_cpu),
        .lcd_clkena(lcd_clkena), .lcd_data(lcd_data), .lcd_data_gb(lcd_data_gb),
        .lcd_mode(lcd_mode), .lcd_on(lcd_on), .is_gbc(isGBC),
        .sample_l(gb_audio_l), .sample_r(gb_audio_r),
        .menu_on(menu_on), .mute(menu_on || !nes_run), .aspect(aspect), .scanlines(scanlines),
        .text_addr, .text_we, .text_wdata, .text_rdata,
        .clk_pixel, .clk_pixel5, .tmds_clk_p, .tmds_clk_n, .tmds_d_p, .tmds_d_n
    );

    // ------------------------------------------------------------------
    // SD card, Ethernet, flash
    // ------------------------------------------------------------------
    wire sd_init_req, sd_rd_req, sd_wr_req;
    wire [31:0] sd_lba;
    wire sd_ready, sd_busy, sd_done, sd_err, sd_sdhc, sd_rd_valid;
    wire [7:0] sd_err_code, sd_rd_data, sd_wr_data;
    wire [8:0] sd_wr_addr;
    sd_spi sd (
        .clk(clk), .rst(rst), .sd_cs_n, .sd_sck, .sd_mosi, .sd_miso,
        .init_req(sd_init_req), .rd_req(sd_rd_req), .wr_req(sd_wr_req), .lba(sd_lba),
        .ready(sd_ready), .busy(sd_busy), .done(sd_done), .err(sd_err),
        .err_code(sd_err_code), .sdhc(sd_sdhc),
        .rd_data(sd_rd_data), .rd_valid(sd_rd_valid),
        .wr_addr(sd_wr_addr), .wr_data(sd_wr_data)
    );

    assign eth_rst_n = 1'b1;
    assign eth_mdc = 1'b0;
    assign eth_mdio = 1'bz;
    wire [9:0] rx_dout;
    wire rx_empty, rx_rd_en, tx_wr_en, tx_room, tx_commit, eth_activity;
    wire [7:0] tx_din;
    k9_eth eth (
        .clk_200m, .ref_locked,
        .eth_rx_clk, .eth_rx_data, .eth_rx_ctl, .eth_tx_clk, .eth_tx_data, .eth_tx_ctl,
        .sys_clk(clk), .sys_rst(rst),
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room, .tx_commit, .eth_activity, .eth_clk_beat()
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

    k9_system #(.CLK_HZ(33_333_333), .BUILD_ID(`K9_BUILD_ID), .CORE_TYPE(8'd2),
                .MAX_ROM_BYTES(4 * 1024 * 1024)) system (
        .clk(clk), .rst(rst), .key_n, .pad_uart_rx,
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room, .tx_commit, .eth_activity,
        .sd_init_req, .sd_rd_req, .sd_wr_req, .sd_lba,
        .sd_ready, .sd_busy, .sd_done, .sd_err, .sd_err_code, .sd_sdhc,
        .sd_rd_data, .sd_rd_valid, .sd_wr_addr, .sd_wr_data,
        .loading, .load_data, .load_strobe,
        .loader_done, .loader_fail, .mapper_flags({56'd0, cart_ram_size}),
        .nes_run, .menu_on, .aspect, .scanlines, .joy1, .joy2,
        .text_addr, .text_we, .text_wdata, .text_rdata,
        .fb_rd_addr, .fb_rd_data(6'd0), .fb_rd_valid(1'b1), .fb_rd_addr_q(fb_rd_addr),
        .mem_active, .mem_addr, .mem_we, .mem_oe, .mem_din, .mem_dout(8'd0),
        .sdram_busy,
        .ps_en, .ps_incdec, .ps_done,
        .fl_go, .fl_op, .fl_addr, .fl_len, .fl_done, .fl_info,
        .fl_rd_data, .fl_rd_valid, .fl_wr_idx, .iprog_go, .iprog_addr,
        .icap_we, .icap_idx, .icap_word, .icap_n,
        .led
    );
endmodule
