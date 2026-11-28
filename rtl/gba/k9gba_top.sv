module k9gba_top(
 input wire clk_25m,input wire [3:0]key_n,output wire [1:0]led,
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
 k9_clocks #(.CORE_MULT(32.0),.CORE_DIV(1),.CORE_O0(16.0),.CORE_O1(12),.CORE_O3(48)) clocks(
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
 // SD is read-only; configuration Flash remains completely inactive.
 assign flash_cs_n=1;assign flash_mosi=0;assign flash_wp_n=1;assign flash_hold_n=1;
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
 wire paged;wire [25:0]rom_size;wire [31:0]data_first,data_end;
 wire sd_init_req,sd_host_req;wire [31:0]sd_host_lba;
 wire sd_ready,sd_busy,sd_done,sd_error,sdhc,sd_valid;wire [7:0]sd_data;
 wire pause_request,cache_fault,paused,core_mclk,core_fclk;
 wire [31:0]cache_hits,cache_misses;
 gba_clock_pause clock_pause(.mclk(clk16),.fclk(fclk),.run(run),.pause_request(pause_request),
   .core_mclk(core_mclk),.core_fclk(core_fclk),.paused(paused));
 wire hv,hr,hw,hd;wire [20:0]ha;wire [31:0]hwd,hrd;wire [3:0]hs;
 wire busy,fault;wire [31:0]transactions,frames,pixels;
 wire [31:0]frames_sys,pixels_sys;
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) frames_cdc(
   .src_clk(fclk),.src_in_bin(frames),.dest_clk(clk),.dest_out_bin(frames_sys));
 xpm_cdc_gray #(.WIDTH(32),.DEST_SYNC_FF(2)) pixels_cdc(
   .src_clk(fclk),.src_in_bin(pixels),.dest_clk(clk),.dest_out_bin(pixels_sys));
 wire [27:0]pc;wire [15:0]fb_addr,fb_data;wire fb_request,fb_valid;
 k9gba_control #(.BUILD_ID(32'h6b0a0002)) control(
   .clk(clk),.rst(rst),.rx_dout(rx_data),.rx_empty(rx_empty),.rx_rd_en(rx_pop),
   .tx_din(tx_data),.tx_wr_en(tx_wr),.tx_room(tx_room),.tx_commit(commit),.run(run),.joy(joy),.backup_type(backup_type),
   .host_valid(hv),.host_ready(hr),.host_write(hw),.host_addr(ha),.host_wdata(hwd),
   .host_strb(hs),.host_done(hd),.host_rdata(hrd),.mem_busy(busy),.fault(fault|cache_fault),
   .transactions(transactions),.pc(pc),.frames(frames_sys),.pixels(pixels_sys),
   .fb_data(fb_data),.fb_addr(fb_addr),.fb_request(fb_request),.fb_valid(fb_valid),
   .ps_en(ps_en),.ps_incdec(ps_incdec),.ps_done(ps_done),
   .paged(paged),.rom_size(rom_size),.data_first(data_first),.data_end(data_end),
   .sd_init_req(sd_init_req),.sd_host_req(sd_host_req),.sd_host_lba(sd_host_lba),
   .sd_ready(sd_ready),.sd_busy(sd_busy),.sd_done(sd_done),.sd_error(sd_error),
   .sdhc(sdhc),.sd_valid(sd_valid),.sd_data(sd_data),
   .cache_hits(cache_hits),.cache_misses(cache_misses),.cache_paused(paused));
 (* ASYNC_REG="TRUE" *)logic [2:0]rs=0;
 always @(posedge clk16)rs<={rs[1:0],run&&!rst};
 logic [3:0]boot=0;always @(posedge clk16)if(!rs[2])boot<=0;else if(!(&boot))boot<=boot+1;
 wire [2:0]loading=rs[2]&&!boot[3]?3'd1:3'd0;
 wire [25:2]ca;wire [31:0]cwd,crd[1:3];wire cr,cw,ready;wire [3:0]cb;wire [1:0]cp;
 wire [7:0]px,py;wire [17:0]pixel;wire pwe,on;wire [15:0]al,ar;
 // NESTang host A is bit0; GBATang expects bit8 for A and bit0 for B.
 wire [11:0]gj={joy[11:10],1'b0,joy[0],joy[7:2],1'b0,joy[1]};
 gba_core gba(.clk16(core_mclk),.clk50(core_fclk),.resetn(rs[2]),.backup_type(backup_type),.joy_btns(gj),
   .loading(loading),.loader_do(8'd0),.loader_do_valid(1'b0),.gba_on(on),.debug_pc(pc),
   .cpu_mem_addr(ca),.cpu_mem_wdata(cwd),.cpu_mem_rdata(crd),.cpu_mem_rd(cr),.cpu_mem_wr(cw),
   .cpu_mem_be(cb),.cpu_mem_ready(ready),.backup_written(1'b0),.cpu_mem_port(cp),
   .eeprom_rd(1'b0),.eeprom_wr(1'b0),.eeprom_addr(13'd0),.eeprom_rdata(),.eeprom_wdata(8'd0),
   .cartram_dirty_clear(1'b0),.cartram_dirty(),.config_backup_type(),
   .pixel_out_x(px),.pixel_out_y(py),.pixel_out_data(pixel),.pixel_out_we(pwe),
   .sound_out_left(al),.sound_out_right(ar));
 wire av,aq,aw,rv,re,backend_fault;wire [20:0]aa;wire [31:0]ad,rd;wire [3:0]abe;
 wire req_rom;wire [24:0]req_rom_addr;
 gba_resident_bridge bridge(.mclk(clk16),.resetn(rs[2]),.cpu_rd(cr),.cpu_wr(cw),.cpu_paused(paused),
   .cpu_addr(ca),.cpu_wdata(cwd),.cpu_be(cb),.cpu_port(cp),.cpu_rdata(crd),.cpu_ready(ready),
   .clk(clk),.rst(rst),.enabled(run),.host_valid(hv),.host_ready(hr),.host_write(hw),
   .host_addr(ha),.host_wdata(hwd),.host_strb(hs),.host_done(hd),.host_rdata(hrd),
   .req_valid(av),.req_ready(aq),.req_write(aw),.req_addr(aa),.req_wdata(ad),.req_strb(abe),
   .rsp_valid(rv),.rsp_rdata(rd),.rsp_error(re),.fault(fault),.transactions(transactions),
   .req_rom(req_rom),.req_rom_addr(req_rom_addr));
 wire pv,pq,pw,prv,pre;wire [20:0]pa;wire [31:0]pd,prd;wire [3:0]ps;
 gba_paged_storage storage(.clk(clk),.rst(rst),.run(run),.paged(paged),
   .rom_size(rom_size),.data_first(data_first),.data_end(data_end),
   .req_valid(av),.req_ready(aq),.req_write(aw),.req_rom(req_rom),.req_rom_addr(req_rom_addr),
   .req_addr(aa),.req_wdata(ad),.req_strb(abe),.rsp_valid(rv),.rsp_rdata(rd),.rsp_error(re),
   .mem_valid(pv),.mem_ready(pq),.mem_write(pw),.mem_addr(pa),.mem_wdata(pd),.mem_strb(ps),
   .mem_done(prv),.mem_rdata(prd),.mem_error(pre),
   .sd_init_req(sd_init_req),.sd_host_req(sd_host_req),.sd_host_lba(sd_host_lba),
   .sd_ready(sd_ready),.sd_busy(sd_busy),.sd_done(sd_done),.sd_error(sd_error),.sdhc(sdhc),
   .sd_data(sd_data),.sd_valid(sd_valid),.sd_cs_n(sd_cs_n),.sd_sck(sd_sck),.sd_mosi(sd_mosi),.sd_miso(sd_miso),
   .pause_request(pause_request),.cache_fault(cache_fault),.hits(cache_hits),.misses(cache_misses));
 wire bv,bq,bw,brv,bre;wire [20:0]ba;wire [31:0]bd,brd;wire [3:0]bs;
 gba_backup_flash backup(.clk(clk),.rst(rst),.reset_cart(!run),.backup_type(backup_type),
   .req_valid(pv),.req_ready(pq),.req_write(pw),.req_addr(pa),.req_wdata(pd),.req_strb(ps),
   .rsp_valid(prv),.rsp_rdata(prd),.rsp_error(pre),.mem_valid(bv),.mem_ready(bq),
   .mem_write(bw),.mem_addr(ba),.mem_wdata(bd),.mem_strb(bs),
   .mem_done(brv),.mem_rdata(brd),.mem_error(bre));
 wire mv,mq,mw,mrv,merr;wire [20:0]ma;wire [31:0]md,mrd;
 gba_masked_memory masked(.clk(clk),.rst(rst),.req_valid(bv),.req_ready(bq),.req_write(bw),
   .req_addr(ba),.req_wdata(bd),.req_wstrb(bs),.rsp_valid(brv),.rsp_ready(1'b1),
   .rsp_rdata(brd),.rsp_error(bre),.faulted(backend_fault),.mem_req_valid(mv),.mem_req_ready(mq),
   .mem_req_write(mw),.mem_req_addr(ma),.mem_req_wdata(md),.mem_rsp_valid(mrv),
   .mem_rsp_rdata(mrd),.mem_rsp_error(merr));
 sdram_gba_packed memory(.clk(clk),.rst(rst),.req_valid(mv),.req_ready(mq),.req_write(mw),
   .req_addr(ma),.req_wdata(md),.rsp_valid(mrv),.rsp_rdata(mrd),.rsp_error(merr),
   .busy(busy),.refresh_count(),.SDRAM_DQ(sdram_dq),.SDRAM_A(sdram_addr),.SDRAM_BA(sdram_ba),
   .SDRAM_nRAS(sdram_ras_n),.SDRAM_nCAS(sdram_cas_n),.SDRAM_nWE(sdram_we_n));
 gba_video video(.clk(fclk),.we(pwe&&!paused),.x(px),.y(py),.pixel(pixel),.sample_l(al),.sample_r(ar),
   .running(on),.clk_pixel(pclk),.clk_pixel5(pclk5),.sys_clk(clk),
   .debug_addr(fb_addr),.debug_data(fb_data),.debug_req(fb_request),.debug_valid(fb_valid),
   .tmds_clk_p(tmds_clk_p),.tmds_clk_n(tmds_clk_n),.tmds_d_p(tmds_d_p),.tmds_d_n(tmds_d_n),
   .frames(frames),.pixels(pixels));
 assign led={!(fault|backend_fault),!on};
endmodule
