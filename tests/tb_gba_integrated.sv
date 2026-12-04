`timescale 1ns/1ps
module tb_gba_integrated;
 parameter integer FAST=1, WAYS=1, PACE=0;
 localparam real MT=FAST ? (1.0e9*48/825000000) : 60.0;
 reg raw16=0,raw50=0,run=0,menu=1;integer halfcount=0; always #(MT/6) begin raw50=~raw50; halfcount=halfcount+1; if(halfcount==3)begin raw16=~raw16;halfcount=0;end end
 wire clk16,clk50,paused,pause_req,request_paused;
 reg [2:0]rs=0;reg [3:0]boot=0;
 always @(posedge raw16)begin
   rs<={rs[1:0],run};
   if(!rs[2])boot<=0;else if(!(&boot))boot<=boot+1;
 end
 wire resetn=rs[2];wire [2:0]loading=rs[2]&&!boot[3]?3'd1:3'd0;
 gba_clock_pause #(.TARGET_HZ(FAST&&PACE ? 16777216 : 0))
   gate(.mclk(raw16),.fclk(raw50),.run(run&&boot[3]),.pause_request(menu||pause_req),
   .core_mclk(clk16),.core_fclk(clk50),.paused(paused),.request_paused(request_paused));
 reg clk=0,rst=1;always #(FAST ? (1.0e9/137500000) : 7.5) clk=~clk;
 wire on;wire [27:0]pc;
 wire [25:2]a;wire [31:0]d;wire [31:0]q[1:3];wire rd,wr;wire [3:0]be;wire [1:0]port;
 wire ready;wire [7:0]x,y;wire [17:0]pixel;wire we;wire [15:0]al,ar;
 wire [63:0]audio_debug;
 gba_core dut(.clk16(clk16),.clk50(clk50),.resetn(resetn),.backup_type(3'd2),.joy_btns(12'd0),.debug_audio(audio_debug),
 .loading(loading),.loader_do(8'd0),.loader_do_valid(1'b0),.gba_on(on),.debug_pc(pc),
 .cpu_mem_addr(a),.cpu_mem_wdata(d),.cpu_mem_rdata(q),.cpu_mem_rd(rd),.cpu_mem_wr(wr),
 .cpu_mem_be(be),.cpu_mem_ready(ready),.backup_written(1'b0),.cpu_mem_port(port),
 .eeprom_clk(clk50),.eeprom_rd(1'b0),.eeprom_wr(1'b0),.eeprom_addr(13'd0),.eeprom_rdata(),.eeprom_wdata(8'd0),
 .cartram_dirty_clear(1'b0),.cartram_dirty(),.config_backup_type(),
 .pixel_out_x(x),.pixel_out_y(y),.pixel_out_data(pixel),.pixel_out_we(we),
 .sound_out_left(al),.sound_out_right(ar));
 wire av,aq,aw,arv,ae,rom;wire [20:0] aa;wire [24:0]ra;wire[31:0]ad,ard;wire[3:0]abe;
 wire pv,pq,pw,prv,pe;wire[20:0]pa;wire[31:0]pd,prd;wire[3:0]pbe;
 wire bv,bq,bw,brv,berr;wire[20:0]ba;wire[31:0]bd,brd;wire[3:0]bbe;
 wire mv,mq,mw,mrv,me;wire[20:0]ma;wire[31:0]md,mrd;
 wire busy,fault;wire[31:0]hits,misses;
 gba_resident_bridge bridge(.mclk(raw16),.resetn(resetn),.cpu_rd(rd),.cpu_wr(wr),.cpu_paused(paused),
 .cpu_addr(a),.cpu_wdata(d),.cpu_be(be),.cpu_port(port),.cpu_rdata(q),.cpu_ready(ready),
 .clk(clk),.rst(rst),.enabled(run),.maintenance(1'b0),.host_valid(1'b0),.host_write(1'b0),
 .host_addr(21'd0),.host_wdata(32'd0),.host_strb(4'd0),
 .req_valid(av),.req_ready(aq),.req_write(aw),.req_addr(aa),.req_wdata(ad),.req_strb(abe),
 .rsp_valid(arv),.rsp_rdata(ard),.rsp_error(ae),.req_rom(rom),.req_rom_addr(ra));
 always @(posedge clk)if(arv&&ae)$fatal(1,"memory path returned error");
 gba_paged_storage #(.SD_FAST_LOW(FAST ? 3 : 2),.CACHE_WAYS(WAYS)) storage(.clk(clk),.rst(rst),.run(run),.paged(1'b1),
 .rom_size(26'd33554432),.data_first(32'd100),.data_end(32'd100000),
 .req_valid(av),.req_ready(aq),.req_write(aw),.req_rom(rom),.req_rom_addr(ra),.req_addr(aa),
 .req_wdata(ad),.req_strb(abe),.rsp_valid(arv),.rsp_rdata(ard),.rsp_error(ae),
 .mem_valid(pv),.mem_ready(pq),.mem_write(pw),.mem_addr(pa),.mem_wdata(pd),.mem_strb(pbe),
 .mem_done(prv),.mem_rdata(prd),.mem_error(pe),
 .sd_init_req(1'b0),.sd_host_req(1'b0),.sd_host_lba(32'd0),.maintenance(1'b0),
 .sd_host_write(1'b0),.sd_host_wdata(8'd0),.sd_host_blocks(8'd1),.sd_host_next(1'b0),
 .sd_miso(1'b1),.pause_request(pause_req),.cache_fault(fault),.hits(hits),.misses(misses));
 gba_backup_flash flash(.clk(clk),.rst(rst),.reset_cart(!run),.bypass(1'b0),.backup_type(3'd2),
 .req_valid(pv),.req_ready(pq),.req_write(pw),.req_addr(pa),.req_wdata(pd),.req_strb(pbe),
 .rsp_valid(prv),.rsp_rdata(prd),.rsp_error(pe),.mem_valid(bv),.mem_ready(bq),.mem_write(bw),
 .mem_addr(ba),.mem_wdata(bd),.mem_strb(bbe),.mem_done(brv),.mem_rdata(brd),.mem_error(berr),.dirty_clear(1'b0));
 gba_masked_memory #(.WORD_CACHE_ENABLE(1)) masked(.clk(clk),.rst(rst),.req_valid(bv),.req_ready(bq),.req_write(bw),
 .req_addr(ba),.req_wdata(bd),.req_wstrb(bbe),.rsp_valid(brv),.rsp_ready(1'b1),
 .rsp_rdata(brd),.rsp_error(berr),.mem_req_valid(mv),.mem_req_ready(mq),.mem_req_write(mw),
 .mem_req_addr(ma),.mem_req_wdata(md),.mem_rsp_valid(mrv),.mem_rsp_rdata(mrd),.mem_rsp_error(me));
 tri [31:0] dq; wire [10:0] sa; wire [1:0] sb; wire nr,nc,nw;
 sdram_gba_packed #(.FREQ(FAST ? 68750000 : 66666667)) memory(.clk(clk),.rst(rst),.req_valid(mv),.req_ready(mq),.req_write(mw),
 .req_addr(ma),.req_wdata(md),.rsp_valid(mrv),.rsp_rdata(mrd),.rsp_error(me),.busy(busy),
 .SDRAM_DQ(dq),.SDRAM_A(sa),.SDRAM_BA(sb),.SDRAM_nRAS(nr),.SDRAM_nCAS(nc),.SDRAM_nWE(nw));
 gba_perf_sdram_model #(.FREQ(FAST ? 68750000 : 66666667)) model(.clk(clk),.rst(rst),.dq(dq),.a(sa),.ba(sb),.nras(nr),.ncas(nc),.nwe(nw));

 integer cycles=0,frames=0,pixels=0,tx=0;integer pauses=0,syscycles=0;
 reg [27:0] trace_pc[0:63];reg[31:0]trace_op[0:63];integer trace_i=0;
 integer frame_limit=6,game_frames=0;reg game_started=0;
 initial begin
  // Upstream leaves this input unconnected; four-state XSim sees Z,
  // whereas two-state simulation treats it as zero. Opt in explicitly
  // for the readable-DMA smoke test; invalid-source/open-bus is excluded.
  if($test$plusargs("dma_readable"))begin
   $display("SIM_ASSUMPTION dma_bus_unread=0; invalid DMA sources excluded");
   force dut.dma.dma_bus_unread=1'b0;
  end
  if($value$plusargs("frames=%d",frame_limit))begin end
  #2; for(integer i=0;i<65536;i++) model.memory[21'h1c0000+i]=100+i;
  for(integer i=0;i<32768;i++) model.memory[21'h1f0000+i]=32'hffffffff;
  repeat(6)@(negedge clk);rst=0;wait(!busy);
  repeat(6)@(negedge raw16);run=1;
  wait(request_paused);repeat(6)@(negedge raw16);
  if(!on)$fatal(1,"loading handshake");menu=0;
 end
 always @(posedge clk)begin
  if(run)begin syscycles++; if(pause_req)pauses++;end
  if(arv)begin tx++;if(ae)$fatal(1,"memory response error");end
 end
 always @(posedge clk16) if(resetn)begin
  cycles++;
  if(dut.cpu_en&&!dut.halt)begin trace_pc[trace_i%64]=dut.cpu.cmd_addr;trace_op[trace_i%64]=dut.cpu.cmd;trace_i++;end
  if(pc>=28'h8000000)game_started=1;
  if(cycles%250000==0)$display("INTEGRATED_PROGRESS cycles=%0d wall_ns=%0t pc=%h frames=%0d tx=%0d hits=%0d misses=%0d",cycles,$time,pc,frames,tx,hits,misses);
  if((pc==28'h174 && dut.cpu.cpsr[4:0]==5'h1b)||(pc==28'h178 && dut.cpu.cpsr[4:0]==5'h11))begin
   for(integer i=0;i<64;i++)$display("TRACE pc=%h op=%h",trace_pc[(trace_i+i)%64],trace_op[(trace_i+i)%64]);
   $fatal(1,"unexpected exception pc=%h cpsr=%h lr=%h undlr=%h sp=%h",pc,dut.cpu.cpsr,dut.cpu.re,dut.cpu.re_und,dut.cpu.rd);end
  if(cycles>10000000)$fatal(1,"core timeout");
 end
 always @(posedge clk50)if(we&&x<240&&y<160)begin
  if((^pixel)===1'bx)$fatal(1,"unknown pixel");pixels++;
  if(x==239&&y==159)begin
   frames++;
   $display("INTEGRATED_FRAME n=%0d wall_ns=%0t pc=%h tx=%0d sd_misses=%0d pause_cycles=%0d total_cycles=%0d",frames,$time,pc,tx,misses,pauses,syscycles);
   if(game_started)game_frames++;
   if(game_frames==frame_limit)begin
    if(!game_started||tx<100||pixels<38400||misses==0)$fatal(1,"no game execution");
    $display("GBA_INTEGRATED_PASS frames=%0d game_frames=%0d tx=%0d hits=%0d misses=%0d pause_cycles=%0d total_cycles=%0d audio_samples=%0d audio_underruns=%0d",frames,game_frames,tx,hits,misses,pauses,syscycles,audio_debug[31:0],audio_debug[63:32]);$finish;
   end
  end
 end
 initial begin #1000000000;$fatal(1,"global timeout");end
endmodule
module sd_spi #(parameter SLOW_HALF=1,FAST_HALF=1,FAST_LOW=1,MULTI_READ=0)(
 input clk,rst,init_req,rd_req,wr_req,input[31:0]lba,output sd_cs_n,sd_sck,sd_mosi,input sd_miso,
 output ready,busy,output reg done=0,output err,output[7:0]err_code,output sdhc,
 output[7:0]rd_data,output reg rd_valid=0,output[8:0]wr_addr,input[7:0]wr_data,
 input[7:0]rd_blocks,input rd_next,output rd_block_done);
 reg [7:0] rom[0:33554431]; initial $readmemh("rom_bytes.hex",rom); reg [31:0] sector=0; reg active=0;integer delay=0,index=0;assign ready=!active;assign busy=active;
 assign err=0;assign err_code=0;assign sdhc=1;assign sd_cs_n=1;assign sd_sck=0;assign sd_mosi=1;
 assign rd_data=rom[sector*512+index-1];assign wr_addr=0;assign rd_block_done=done;
 always @(posedge clk)begin
  done<=0;rd_valid<=0;
  if(rd_req&&!active)begin sector<=lba-100;active<=1;delay<=FAST_LOW==3 ? 2062 : 1999;index<=0;end
  else if(active)begin
   if(delay>0)delay<=delay-1;
   else if(index<512)begin rd_valid<=1;index<=index+1;delay<=8*(1+FAST_LOW)-1;end
   else begin done<=1;active<=0;end
  end
 end
endmodule
