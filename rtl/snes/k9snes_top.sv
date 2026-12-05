`timescale 1ns/1ps

`ifndef K9_BUILD_ID
`define K9_BUILD_ID 32'h0
`endif

// K9+ FPGA SNES console top level.
//
// SNESTang core; see third_party/snestang for provenance.
// Board specific parts: clocks, SDRAM controller, HDMI, SD card, SPI
// control and the menu/system controller.
module k9snes_top (
    input  wire        clk_25m,
    input  wire [3:0]  key_n,
    input wire spi_sck, spi_mosi, spi_cs_n,
    output wire spi_miso, spi_ready,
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
    wire ps_en, ps_incdec, ps_done;
    k9_clocks clocks (
        .clk_25m, .clk_nes(clk), .clk_sdram(fclk), .clk_sdpin, .nes_locked,
        .ps_en, .ps_incdec, .ps_done,
        .clk_pixel, .clk_pixel5, .hdmi_locked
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


    wire loading,load_strobe,nes_run,menu_on,scanlines,loader_done,loader_fail;
    wire [7:0] load_data;
    wire [1:0] aspect;
    wire [11:0] joy1,joy2;
    wire mem_active,mem_we,mem_oe,sdram_busy;
    wire [21:0] mem_addr;
    wire [7:0] mem_din,doutB,wq;
    wire [63:0] loader_flags;
    wire dotclk,hde,vde,run,audio_ready;
    wire [8:0] x,y;
    wire [14:0] pixel;
    wire [15:0] audio_l,audio_r;
    wire save_pause,save_busy,save_failed,save_ready,save_dirty,dirty_clear,paused,has_save;
    wire save_mem_active,save_mem_we,save_mem_oe;
    wire [16:0]save_mem_addr;wire [7:0]save_mem_data;
    snes_machine machine(.clk,.fclk,.rst,.fresetn,.loading,.load_strobe,.nes_run(nes_run&&save_ready),
      .pause_req(save_pause),.save_active(save_mem_active),.save_we(save_mem_we),.save_oe(save_mem_oe),
      .save_addr(save_mem_addr),.save_data(save_mem_data),.dirty_clear,.dirty(save_dirty),.paused,.has_save,
      .load_data,.joy1,.joy2,.mem_active,.mem_we,.mem_oe,.mem_addr,.mem_din,.doutB,
      .sdram_busy,.loader_done,.loader_fail,.loader_flags,
      .sdram_addr,.sdram_ba,.sdram_ras_n,.sdram_cas_n,.sdram_we_n,.sdram_dq,
      .dotclk,.hde,.vde,.x,.y,.pixel,.audio_l,.audio_r,.audio_ready,.run);
    wire [10:0] text_addr;
    wire text_we;
    wire [7:0] text_wdata,text_rdata;
    wire [15:0] fb_rd_addr,fb_rd_addr_q;
    wire [5:0] fb_rd_data;
    wire fb_rd_valid;
    snes_video video(.clk,.resetn(sys_resetn),.dotclk,.hde,.vde,.x,.y,.pixel,
      .audio_ready,.sample_l(audio_l),.sample_r(audio_r),.menu_on,.mute(menu_on||!run),.aspect,.scanlines,
      .text_addr,.text_we,.text_wdata,.text_rdata,.fb_rd_addr,.fb_rd_data,.fb_rd_valid,.fb_rd_addr_q,
      .clk_pixel,.clk_pixel5,.tmds_clk_p,.tmds_clk_n,.tmds_d_p,.tmds_d_n);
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
        .init_req(sd_init_req), .rd_req(save_mem_active?save_sd_rd:sd_rd_req), .wr_req(save_mem_active?save_sd_wr:sd_wr_req), .lba(save_mem_active?save_sd_lba:sd_lba),
        .ready(sd_ready), .busy(sd_busy), .done(sd_done), .err(sd_err),
        .err_code(sd_err_code), .sdhc(sd_sdhc),
        .rd_data(sd_rd_data), .rd_valid(sd_rd_valid),
        .wr_addr(sd_wr_addr), .wr_data(save_mem_active?save_sd_data:sd_wr_data)
    );

    // ------------------------------------------------------------------
    // ESP32 SPI gateway
    // ------------------------------------------------------------------
    wire [9:0] rx_dout;
    wire rx_empty, rx_rd_en, tx_wr_en, tx_room, tx_commit, link_activity, command_busy;
    wire [7:0] tx_din;
    k9_spi_link link (
        .link_clk(fclk), .sys_clk(clk), .sys_rst(rst),
        .spi_sck, .spi_mosi, .spi_cs_n, .spi_miso, .spi_ready,
        .rx_dout, .rx_empty, .rx_rd_en, .tx_din, .tx_wr_en,
        .tx_room, .tx_commit, .command_busy, .link_activity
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

    wire native_mode,flush_req,flush_done;
    wire [31:0]rom_size, fat_lba,fat_size,data_lba,data_end,rom_dir,last_cluster;
    wire [7:0]spc,nfats;
    wire save_sd_rd,save_sd_wr;wire [31:0]save_sd_lba;wire [7:0]save_sd_data;
    snes_save saves(.clk,.rst,.loading,.load_strobe,.load_data,.loader_done,.loader_fail,.has_save,
      .native_mode,.menu_on,.run,.paused,.dirty(save_dirty),.flush_req,.command_busy,
      .rom_size,.fat_lba,.fat_size,.data_lba,.data_end,.directory(rom_dir),.last_cluster,.spc,.nfats,
      .busy(save_busy),.failed(save_failed),.ready(save_ready),.pause_req(save_pause),.flush_done,.dirty_clear,
      .sd_rd(save_sd_rd),.sd_wr(save_sd_wr),.sd_lba(save_sd_lba),.sd_wdata(save_sd_data),.sd_waddr(sd_wr_addr),
      .sd_busy,.sd_done,.sd_error(sd_err),.sd_valid(sd_rd_valid),.sd_data(sd_rd_data),
      .mem_active(save_mem_active),.mem_we(save_mem_we),.mem_oe(save_mem_oe),.mem_addr(save_mem_addr),.mem_data(save_mem_data),.mem_q(doutB));
    k9_system #(.CLK_HZ(21_484_375), .BUILD_ID(`K9_BUILD_ID), .CORE_TYPE(8'd5), .MAX_ROM_BYTES(4194816)) system (
        .clk(clk), .rst(rst), .key_n,
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room, .tx_commit, .link_activity, .command_busy,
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
        .ext_native(native_mode),.ext_rom_size(rom_size),.ext_fat_lba(fat_lba),.ext_fat_size(fat_size),
        .ext_data_lba(data_lba),.ext_data_end(data_end),.ext_rom_dir(rom_dir),.ext_last_cluster(last_cluster),.ext_spc(spc),.ext_nfats(nfats),
        .ext_busy(save_busy),.ext_failed(save_failed),.ext_running(save_ready),.ext_flush_req(flush_req),.ext_flush_done(flush_done),
        .led
    );
endmodule
