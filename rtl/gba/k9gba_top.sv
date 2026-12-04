module k9gba_top #(parameter integer GBA_FAST_CLOCK = 1, GBA_CACHE_WAYS = 4, GBA_ORIGINAL_PACE = 1)(
 input wire clk_25m,input wire [3:0]key_n,output wire [1:0]led,
 input wire pad_uart_rx,
 output wire tmds_clk_p,tmds_clk_n,output wire [2:0]tmds_d_p,tmds_d_n,
 output wire sdram_clk,output wire [10:0]sdram_addr,output wire [1:0]sdram_ba,
 output wire sdram_ras_n,sdram_cas_n,sdram_we_n,inout wire [31:0]sdram_dq,
 output wire sd_cs_n,sd_sck,sd_mosi,input wire sd_miso,
 output wire eth_tx_clk,output wire [3:0]eth_tx_data,output wire eth_tx_ctl,eth_rst_n,
 input wire eth_rx_clk,input wire [3:0]eth_rx_data,input wire eth_rx_ctl,
 output wire eth_mdc,inout wire eth_mdio,
 output wire flash_cs_n,flash_mosi,input wire flash_miso,output wire flash_wp_n,flash_hold_n
);
 wire fclk,clk,clk16,sdpin,locked,pclk,pclk5,hl,refclk,rl,ps_en,ps_incdec,ps_done;
 wire phase_go,phase_done;
 // Fast profile: 825/48 = 17.1875 MHz; preserve the original 1:3:4
 // mclk:fclk:system relationship (arbitrary ratios create short CDC paths).
 // GBA_FAST_CLOCK=0 retains the previous 16.666667/50 MHz profile.
 localparam integer SYSTEM_HZ=GBA_FAST_CLOCK ? 68_750_000 : 66_666_667;
 k9_clocks #(.CORE_MULT(GBA_FAST_CLOCK ? 33.0 : 32.0),.CORE_DIV(1),
   .CORE_O0(16.0),.CORE_O1(12),.CORE_O3(48)) clocks(
   .clk_25m(clk_25m),.clk_nes(fclk),.clk_sdram(clk),.clk_sdpin(sdpin),.clk_aux(clk16),
   .nes_locked(locked),.ps_en(phase_go),.ps_incdec(ps_incdec),.ps_done(phase_done),
   .clk_pixel(pclk),.clk_pixel5(pclk5),.hdmi_locked(hl),.clk_200m(refclk),.ref_locked(rl));
 logic [15:0] rp='1;always @(posedge clk)rp<=locked?{rp[14:0],1'b0}:'1;
 wire rst=rp[15];
 // MMCM PSCLK is fclk. Transfer both command and completion as toggles.
 logic phase_request=0,phase_response=0,phase_seen=0;
 (* ASYNC_REG="TRUE" *)logic [1:0] phase_rs=0,phase_qs=0;
 logic phase_sent=0,phase_pulse=0,phase_ack=0;
 always @(posedge clk)begin
   phase_rs<={phase_rs[0],phase_response};phase_ack<=0;
   if(ps_en)phase_request<=!phase_request;
   if(phase_rs[1]!=phase_seen)begin phase_seen<=phase_rs[1];phase_ack<=1;end
 end
 always @(posedge fclk)begin
   phase_qs<={phase_qs[0],phase_request};phase_pulse<=0;
   if(phase_qs[1]!=phase_sent)begin phase_sent<=phase_qs[1];phase_pulse<=1;end
   if(phase_done)phase_response<=phase_sent;
 end
 assign phase_go=phase_pulse;assign ps_done=phase_ack;
 ODDR #(.DDR_CLK_EDGE("SAME_EDGE")) sdclk(.C(sdpin),.CE(1'b1),.D1(1'b1),.D2(1'b0),
   .Q(sdram_clk),.R(1'b0),.S(1'b0));
 assign eth_mdc=0;assign eth_mdio=1'bz;
 // Preserve the K9 PHY strap/clock configuration exactly as NES/GB do.
 // Pulsing this pin after FPGA configuration drops the physical link.
 assign eth_rst_n=1'b1;
 wire [9:0]rx_data;wire rx_empty,rx_pop,tx_room,tx_wr,commit;
 wire [7:0]tx_data;
 k9_eth ethernet(.clk_200m(refclk),.ref_locked(rl),.eth_rx_clk(eth_rx_clk),
   .eth_rx_data(eth_rx_data),.eth_rx_ctl(eth_rx_ctl),.eth_tx_clk(eth_tx_clk),
   .eth_tx_data(eth_tx_data),.eth_tx_ctl(eth_tx_ctl),.sys_clk(clk),.sys_rst(rst),
   .rx_dout(rx_data),.rx_empty(rx_empty),.rx_rd_en(rx_pop),.tx_din(tx_data),
   .tx_wr_en(tx_wr),.tx_room(tx_room),.tx_commit(commit),.eth_activity(),.eth_clk_beat());
 wire run;wire [11:0]joy;wire [2:0]backup_type;
 wire menu_on,maintenance,runtime_busy,runtime_failed,runtime_pause;
 wire paged;wire [25:0]rom_size;wire [31:0]data_first,data_end;
 wire sd_init_req,sd_host_req,sd_host_write;wire [31:0]sd_host_lba;
 wire [8:0]sd_waddr;wire [7:0]sd_wdata;
 wire sd_ready,sd_busy,sd_done,sd_error,sdhc,sd_valid;wire [7:0]sd_data;
 wire pause_request,cache_fault,paused,request_paused,core_mclk,core_fclk;
 wire [31:0]cache_hits,cache_misses;
 // Finish the loading 1->0 handshake before an already-open menu can
 // gate the core. Otherwise the ungated boot counter expires while the
 // memory core never observes loading, leaving gbaon low after resume.
 // Keep memory/SD clocks and phase relationships; pace all emulated logic
 // to the original 2^24 cycles/s using uniformly distributed clock groups.
 gba_clock_pause #(.SOURCE_HZ(17_187_500),.TARGET_HZ(GBA_FAST_CLOCK&&GBA_ORIGINAL_PACE ? 16_777_216 : 0))
   clock_pause(.mclk(clk16),.fclk(fclk),.run(run&&!ext_reset&&boot[3]),.pause_request(pause_request||runtime_pause),
   .core_mclk(core_mclk),.core_fclk(core_fclk),.paused(paused),.request_paused(request_paused));
 wire hv,hr,hw,hd;wire [20:0]ha;wire [31:0]hwd,hrd;wire [3:0]hs;
 wire busy,fault;wire [31:0]transactions,frames,pixels;
 wire [31:0]frames_sys,pixels_sys;
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) frames_cdc(
   .src_clk(fclk),.src_in_bin(frames),.dest_clk(clk),.dest_out_bin(frames_sys));
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) pixels_cdc(
   .src_clk(fclk),.src_in_bin(pixels),.dest_clk(clk),.dest_out_bin(pixels_sys));
 wire [27:0]pc;wire [15:0]fb_addr,fb_data;wire fb_request,fb_valid;
 wire shell_sd_init,shell_sd_rd,shell_sd_wr;wire [31:0]shell_lba,runtime_lba;
 wire [7:0]shell_wdata,runtime_wdata;wire runtime_rd,runtime_wr;
 wire [7:0]runtime_blocks;wire runtime_next,sd_block_done;
 wire [10:0]text_addr;wire text_we;wire [7:0]text_wdata,text_rdata;
 wire ext_load,ext_done,ext_error,shell_run,shell_loading;
 wire ext_flush,ext_flushed,ext_reset,bridge_quiet;
 wire [31:0]ext_cluster,ext_size,ext_fat,ext_fatsize,ext_dir,ext_last;
 wire [7:0]ext_spc,ext_nfats;
 wire ext_cmd_req,ext_reply_done;wire [7:0]ext_cmd,ext_packet_data,ext_reply_code,ext_reply_data;
 wire [31:0]ext_arg0,ext_arg1;wire [10:0]ext_plen,ext_packet_addr,ext_reply_len,ext_reply_addr;
 wire fl_go,fl_done,iprog_go,icap_we;wire [2:0]fl_op;wire [23:0]fl_addr,iprog_addr;
 wire [9:0]fl_len;wire [31:0]fl_info,icap_word;wire [7:0]fl_rd,fl_idx;wire fl_valid;
 wire [3:0]icap_idx;wire [4:0]icap_n;
 wire ee_we,cart_dirty,flash_dirty,dirty_clear;wire [12:0]ee_addr;wire [7:0]ee_wdata,ee_rdata;
 spi_flash flash(.clk(clk),.rst(rst),.flash_cs_n(flash_cs_n),.flash_mosi(flash_mosi),.flash_miso(flash_miso),
   .flash_wp_n(flash_wp_n),.flash_hold_n(flash_hold_n),.op_go(fl_go),.op(fl_op),.addr(fl_addr),.rd_len(fl_len),
   .busy(),.done(fl_done),.info(fl_info),.rd_data(fl_rd),.rd_valid(fl_valid),.wr_idx(fl_idx),.wr_data(shell_wdata));
 k9_iprog iprog(.clk(clk),.go(iprog_go),.addr(iprog_addr),.raw_we(icap_we),.raw_idx(icap_idx),.raw_word(icap_word),.raw_n(icap_n));
 // v9: original-rate pacing; f009 retains an explicit unpaced comparison.
 localparam [31:0] PERF_BUILD_ID=GBA_FAST_CLOCK ? (GBA_ORIGINAL_PACE ? 32'h6b0ac009 : 32'h6b0af009) : 32'h6b0a0009;
 k9_system #(.CLK_HZ(SYSTEM_HZ),.BUILD_ID(PERF_BUILD_ID),.CORE_TYPE(4),.MAX_ROM_BYTES(33554432)) system(
   .clk(clk),.rst(rst),.key_n(key_n),.pad_uart_rx(pad_uart_rx),.rx_dout(rx_data),.rx_empty(rx_empty),.rx_rd_en(rx_pop),
   .tx_din(tx_data),.tx_wr_en(tx_wr),.tx_room(tx_room),.tx_commit(commit),.eth_activity(1'b0),
   .sd_init_req(shell_sd_init),.sd_rd_req(shell_sd_rd),.sd_wr_req(shell_sd_wr),.sd_lba(shell_lba),
   .sd_ready(sd_ready),.sd_busy(sd_busy),.sd_done(sd_done),.sd_err(sd_error),.sd_err_code(8'd1),.sd_sdhc(sdhc),
   .sd_rd_data(sd_data),.sd_rd_valid(sd_valid),.sd_wr_addr(sd_waddr),.sd_wr_data(shell_wdata),
   .loading(shell_loading),.load_data(),.load_strobe(),.loader_done(run),.loader_fail(ext_error),.mapper_flags(64'h41424734),
   .nes_run(shell_run),.menu_on(menu_on),.aspect(),.scanlines(),.joy1(joy),.joy2(),
   .text_addr(text_addr),.text_we(text_we),.text_wdata(text_wdata),.text_rdata(text_rdata),
   .fb_rd_addr(),.fb_rd_data(6'd0),.fb_rd_valid(1'b1),.fb_rd_addr_q(16'd0),
   .mem_active(),.mem_addr(),.mem_we(),.mem_oe(),.mem_din(),.mem_dout(8'd0),.sdram_busy(busy),
   .ps_en(ps_en),.ps_incdec(ps_incdec),.ps_done(ps_done),
   .fl_go(fl_go),.fl_op(fl_op),.fl_addr(fl_addr),.fl_len(fl_len),.fl_done(fl_done),.fl_info(fl_info),
   .fl_rd_data(fl_rd),.fl_rd_valid(fl_valid),.fl_wr_idx(fl_idx),.iprog_go(iprog_go),.iprog_addr(iprog_addr),
   .icap_we(icap_we),.icap_idx(icap_idx),.icap_word(icap_word),.icap_n(icap_n),.led(),
   .ext_load_req(ext_load),.ext_load_done(ext_done),.ext_load_error(ext_error),
   .ext_rom_cluster(ext_cluster),.ext_rom_size(ext_size),.ext_fat_lba(ext_fat),.ext_fat_size(ext_fatsize),
   .ext_data_lba(data_first),.ext_data_end(data_end),.ext_rom_dir(ext_dir),.ext_last_cluster(ext_last),
   .ext_spc(ext_spc),.ext_nfats(ext_nfats),.ext_running(run),.ext_busy(runtime_busy),.ext_failed(runtime_failed),
   .ext_command(ext_cmd_req),.ext_cmd(ext_cmd),.ext_arg0(ext_arg0),.ext_arg1(ext_arg1),.ext_payload_len(ext_plen),
   .ext_packet_addr(ext_packet_addr),.ext_packet_data(ext_packet_data),.ext_reply_done(ext_reply_done),
   .ext_reply_code(ext_reply_code),.ext_reply_len(ext_reply_len),.ext_reply_addr(ext_reply_addr),.ext_reply_data(ext_reply_data),
   .ext_flush_req(ext_flush),.ext_flush_done(ext_flushed),.ext_reset(ext_reset));
 gba_native_runtime #(.BUILD_ID(PERF_BUILD_ID)) runtime(.clk(clk),.rst(rst),.load_req(ext_load),.menu_on(menu_on),.paused(request_paused),.mem_busy(busy),.fault(fault|cache_fault),
   .quiescent(bridge_quiet),.flush_req(ext_flush),.flush_done(ext_flushed),
   .rom_cluster(ext_cluster),.file_size(ext_size),.fat_lba(ext_fat),.fat_size(ext_fatsize),.data_lba(data_first),.data_end(data_end),
   .rom_dir(ext_dir),.last_cluster(ext_last),.spc(ext_spc),.nfats(ext_nfats),.load_done(ext_done),.load_error(ext_error),
   .run(run),.paged(paged),.rom_size(rom_size),.backup_type(backup_type),.pause_req(runtime_pause),.maintenance(maintenance),
   .busy(runtime_busy),.failed(runtime_failed),.host_valid(hv),.host_ready(hr),.host_write(hw),.host_addr(ha),.host_wdata(hwd),
   .host_strb(hs),.host_done(hd),.host_rdata(hrd),.sd_read(runtime_rd),.sd_write(runtime_wr),.sd_lba(runtime_lba),
   .sd_blocks(runtime_blocks),.sd_next(runtime_next),.sd_block_done(sd_block_done),
   .sd_ready(sd_ready),.sd_busy(sd_busy),.sd_done(sd_done),.sd_error(sd_error),.sd_valid(sd_valid),.sd_data(sd_data),
   .sd_waddr(sd_waddr),.sd_wdata(runtime_wdata),.cmd_req(ext_cmd_req),.cmd(ext_cmd),.arg0(ext_arg0),.arg1(ext_arg1),
   .payload_len(ext_plen),.packet_addr(ext_packet_addr),.packet_data(ext_packet_data),.reply_done(ext_reply_done),.reply_code(ext_reply_code),
   .reply_len(ext_reply_len),.reply_addr(ext_reply_addr),.reply_data(ext_reply_data),.pc(pc),.frames(frames_sys),.pixels(pixels_sys),
   .transactions(transactions),.hits(cache_hits),.misses(cache_misses),.fb_data(fb_data),.fb_valid(fb_valid),.fb_request(fb_request),.fb_addr(fb_addr),
   .ee_addr(ee_addr),.ee_wdata(ee_wdata),.ee_we(ee_we),.ee_rdata(ee_rdata),.dirty(cart_dirty|flash_dirty),.dirty_clear(dirty_clear),
   .profile_stalls(profile_stalls),.profile_cycles(profile_cycles),.audio_samples(audio_samples),.audio_underruns(audio_underruns),
   .profile_map(profile_map),.profile_token(profile_token),.profile_transfer(profile_transfer),.profile_fill(profile_fill));
 wire [31:0]profile_map,profile_token,profile_transfer,profile_fill;
 reg [31:0]profile_stalls=0,profile_cycles=0;
 always @(posedge clk)begin
   if(!run)begin profile_stalls<=0;profile_cycles<=0;end
   else if(!menu_on)begin
     profile_cycles<=profile_cycles+1;
     if(pause_request)profile_stalls<=profile_stalls+1;
   end
 end
 wire [63:0]core_audio;wire [31:0]audio_samples,audio_underruns;
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) audio_sample_cdc(
   .src_clk(core_mclk),.src_in_bin(core_audio[31:0]),.dest_clk(clk),.dest_out_bin(audio_samples));
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) audio_underrun_cdc(
   .src_clk(core_mclk),.src_in_bin(core_audio[63:32]),.dest_clk(clk),.dest_out_bin(audio_underruns));
 assign sd_init_req=shell_sd_init;
 assign sd_host_req=runtime_busy?runtime_rd:shell_sd_rd;
 assign sd_host_write=runtime_busy?runtime_wr:shell_sd_wr;
 assign sd_host_lba=runtime_busy?runtime_lba:shell_lba;
 assign sd_wdata=runtime_busy?runtime_wdata:shell_wdata;
 (* ASYNC_REG="TRUE" *)logic [2:0]rs=0;
 always @(posedge clk16)rs<={rs[1:0],run&&!rst&&!ext_reset};
 logic [3:0]boot=0;always @(posedge clk16)if(!rs[2])boot<=0;else if(!(&boot))boot<=boot+1;
 wire [2:0]loading=rs[2]&&!boot[3]?3'd1:3'd0;
 wire [25:2]ca;wire [31:0]cwd,crd[1:3];wire cr,cw,ready;wire [3:0]cb;wire [1:0]cp;
 wire [7:0]px,py;wire [17:0]pixel;wire pwe,on;wire [15:0]al,ar;
 // NESTang host A is bit0; GBATang expects bit8 for A and bit0 for B.
 wire [11:0]gj={joy[11:10],1'b0,joy[0],joy[7:2],1'b0,joy[1]};
 gba_core gba(.clk16(core_mclk),.clk50(core_fclk),.resetn(rs[2]),.backup_type(backup_type),.joy_btns(gj),
   .loading(loading),.loader_do(8'd0),.loader_do_valid(1'b0),.gba_on(on),.debug_pc(pc),.debug_audio(core_audio),
   .cpu_mem_addr(ca),.cpu_mem_wdata(cwd),.cpu_mem_rdata(crd),.cpu_mem_rd(cr),.cpu_mem_wr(cw),
   .cpu_mem_be(cb),.cpu_mem_ready(ready),.backup_written(1'b0),.cpu_mem_port(cp),
   .eeprom_clk(clk),.eeprom_rd(1'b1),.eeprom_wr(ee_we),.eeprom_addr(ee_addr),.eeprom_rdata(ee_rdata),.eeprom_wdata(ee_wdata),
   .cartram_dirty_clear(dirty_clear),.cartram_dirty(cart_dirty),.config_backup_type(),
   .pixel_out_x(px),.pixel_out_y(py),.pixel_out_data(pixel),.pixel_out_we(pwe),
   .sound_out_left(al),.sound_out_right(ar));
 wire av,aq,aw,rv,re,backend_fault;wire [20:0]aa;wire [31:0]ad,rd;wire [3:0]abe;
 wire req_rom,req_host;wire [24:0]req_rom_addr;
 gba_resident_bridge bridge(.mclk(clk16),.resetn(rs[2]),.cpu_rd(cr),.cpu_wr(cw),.cpu_paused(paused),
   .cpu_addr(ca),.cpu_wdata(cwd),.cpu_be(cb),.cpu_port(cp),.cpu_rdata(crd),.cpu_ready(ready),
   .clk(clk),.rst(rst),.enabled(run),.maintenance(maintenance),.host_valid(hv),.host_ready(hr),.host_write(hw),
   .host_addr(ha),.host_wdata(hwd),.host_strb(hs),.host_done(hd),.host_rdata(hrd),
   .req_valid(av),.req_ready(aq),.req_write(aw),.req_addr(aa),.req_wdata(ad),.req_strb(abe),
   .rsp_valid(rv),.rsp_rdata(rd),.rsp_error(re),.fault(fault),.transactions(transactions),
   .req_rom(req_rom),.req_rom_addr(req_rom_addr),.req_host(req_host),.quiescent(bridge_quiet));
 wire pv,pq,pw,prv,pre;wire [20:0]pa;wire [31:0]pd,prd;wire [3:0]ps;
 gba_paged_storage #(.SD_FAST_LOW(GBA_FAST_CLOCK ? 3 : 2),.CACHE_WAYS(GBA_CACHE_WAYS)) storage(.clk(clk),.rst(rst),.run(run),.paged(paged),
   .rom_size(rom_size),.data_first(data_first),.data_end(data_end),
   .req_valid(av),.req_ready(aq),.req_write(aw),.req_rom(req_rom),.req_rom_addr(req_rom_addr),
   .req_addr(aa),.req_wdata(ad),.req_strb(abe),.rsp_valid(rv),.rsp_rdata(rd),.rsp_error(re),
   .mem_valid(pv),.mem_ready(pq),.mem_write(pw),.mem_addr(pa),.mem_wdata(pd),.mem_strb(ps),
   .mem_done(prv),.mem_rdata(prd),.mem_error(pre),
   .sd_init_req(sd_init_req),.sd_host_req(sd_host_req),.sd_host_lba(sd_host_lba),
   .maintenance(maintenance),.sd_host_write(sd_host_write),.sd_host_waddr(sd_waddr),.sd_host_wdata(sd_wdata),
   .sd_host_blocks(runtime_busy?runtime_blocks:8'd1),.sd_host_next(runtime_next),.sd_block_done(sd_block_done),
   .sd_ready(sd_ready),.sd_busy(sd_busy),.sd_done(sd_done),.sd_error(sd_error),.sdhc(sdhc),
   .sd_data(sd_data),.sd_valid(sd_valid),.sd_cs_n(sd_cs_n),.sd_sck(sd_sck),.sd_mosi(sd_mosi),.sd_miso(sd_miso),
   .pause_request(pause_request),.cache_fault(cache_fault),.hits(cache_hits),.misses(cache_misses),
   .profile_map(profile_map),.profile_token(profile_token),.profile_transfer(profile_transfer),.profile_fill(profile_fill));
 wire bv,bq,bw,brv,bre;wire [20:0]ba;wire [31:0]bd,brd;wire [3:0]bs;
 gba_backup_flash backup(.clk(clk),.rst(rst),.reset_cart(!run),.bypass(req_host),.backup_type(backup_type),
   .req_valid(pv),.req_ready(pq),.req_write(pw),.req_addr(pa),.req_wdata(pd),.req_strb(ps),
   .rsp_valid(prv),.rsp_rdata(prd),.rsp_error(pre),.mem_valid(bv),.mem_ready(bq),
   .mem_write(bw),.mem_addr(ba),.mem_wdata(bd),.mem_strb(bs),
   .mem_done(brv),.mem_rdata(brd),.mem_error(bre),.dirty(flash_dirty),.dirty_clear(dirty_clear));
 wire mv,mq,mw,mrv,merr;wire [20:0]ma;wire [31:0]md,mrd;
 gba_masked_memory #(.WORD_CACHE_ENABLE(1)) masked(.clk(clk),.rst(rst),.req_valid(bv),.req_ready(bq),.req_write(bw),
   .req_addr(ba),.req_wdata(bd),.req_wstrb(bs),.rsp_valid(brv),.rsp_ready(1'b1),
   .rsp_rdata(brd),.rsp_error(bre),.faulted(backend_fault),.mem_req_valid(mv),.mem_req_ready(mq),
   .mem_req_write(mw),.mem_req_addr(ma),.mem_req_wdata(md),.mem_rsp_valid(mrv),
   .mem_rsp_rdata(mrd),.mem_rsp_error(merr));
 sdram_gba_packed #(.FREQ(SYSTEM_HZ)) memory(.clk(clk),.rst(rst),.req_valid(mv),.req_ready(mq),.req_write(mw),
   .req_addr(ma),.req_wdata(md),.rsp_valid(mrv),.rsp_rdata(mrd),.rsp_error(merr),
   .busy(busy),.refresh_count(),.SDRAM_DQ(sdram_dq),.SDRAM_A(sdram_addr),.SDRAM_BA(sdram_ba),
   .SDRAM_nRAS(sdram_ras_n),.SDRAM_nCAS(sdram_cas_n),.SDRAM_nWE(sdram_we_n));
 gba_video video(.clk(fclk),.we(pwe&&!paused),.x(px),.y(py),.pixel(pixel),.sample_l(al),.sample_r(ar),
   .running(on&&!menu_on),.clk_pixel(pclk),.clk_pixel5(pclk5),.sys_clk(clk),
   .menu_on(menu_on),.text_addr(text_addr),.text_we(text_we),.text_wdata(text_wdata),.text_rdata(text_rdata),
   .debug_addr(fb_addr),.debug_data(fb_data),.debug_req(fb_request),.debug_valid(fb_valid),
   .tmds_clk_p(tmds_clk_p),.tmds_clk_n(tmds_clk_n),.tmds_d_p(tmds_d_p),.tmds_d_n(tmds_d_n),
   .frames(frames),.pixels(pixels));
 assign led={!(fault|backend_fault),!on};
endmodule
