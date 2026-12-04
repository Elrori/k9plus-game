`timescale 1ns/1ps
// Actual bridge/cache/flash/masked/SDRAM path with behavioral pin data.
// Synthetic SD timing; not electrical closure or a game execution trace.
module tb_gba_memory_path;
 parameter integer FAST=0, OPTIMIZED=1, WAYS=1, PROFILE=1;
 localparam integer WAY_STEP=(8192/WAYS)*128;
 localparam real MCLK_PERIOD=FAST ? (1.0e9*48/825000000) : 60.0;
 reg clk=0,mclk=0,rst=1,resetn=0,run=0,paged=0,cr=0,cw=0;
 always #(FAST ? (1.0e9/137500000) : 7.5) clk=~clk; always #(MCLK_PERIOD/2) mclk=~mclk;
 reg [31:0] cdata=0; reg [23:0] ca=0;reg [3:0] cb=15;wire ready;wire [31:0] q[1:3];
 wire av,aq,aw,arv,ae,rom;wire [20:0] aa;wire [24:0]ra;wire[31:0]ad,ard;wire[3:0]abe;
 wire pv,pq,pw,prv,pe;wire[20:0]pa;wire[31:0]pd,prd;wire[3:0]pbe;
 wire bv,bq,bw,brv,be;wire[20:0]ba;wire[31:0]bd,brd;wire[3:0]bbe;
 wire mv,mq,mw,mrv,me;wire[20:0]ma;wire[31:0]md,mrd;
 wire pause_req,busy,fault;wire[31:0]hits,misses;
 gba_resident_bridge bridge(.mclk(mclk),.resetn(resetn),.cpu_rd(cr),.cpu_wr(cw),.cpu_paused(1'b0),
 .cpu_addr(ca),.cpu_wdata(cdata),.cpu_be(cb),.cpu_port(2'd1),.cpu_rdata(q),.cpu_ready(ready),
 .clk(clk),.rst(rst),.enabled(run),.maintenance(1'b0),.host_valid(1'b0),.host_write(1'b0),
 .host_addr(21'd0),.host_wdata(32'd0),.host_strb(4'd0),
 .req_valid(av),.req_ready(aq),.req_write(aw),.req_addr(aa),.req_wdata(ad),.req_strb(abe),
 .rsp_valid(arv),.rsp_rdata(ard),.rsp_error(ae),.req_rom(rom),.req_rom_addr(ra));
 reg map_read=0; reg [31:0] map_lba=0;
 always @(posedge clk)if(pv&&pq)begin
  map_read<=pa>=21'h1c0000 && pa<21'h1d0000;
  map_lba<=32'd100+(pa-21'h1c0000);
 end
 always @(posedge clk)if(arv&&ae)$fatal(1,"memory path returned error");
 wire [31:0] stage_map,stage_token,stage_transfer,stage_fill;
 gba_paged_storage #(.SD_FAST_LOW(FAST ? 3 : 2),.CACHE_WAYS(WAYS)) storage(.clk(clk),.rst(rst),.run(run),.paged(paged),
 .rom_size(26'd33554432),.data_first(32'd100),.data_end(32'd100000),
 .req_valid(av),.req_ready(aq),.req_write(aw),.req_rom(rom),.req_rom_addr(ra),.req_addr(aa),
 .req_wdata(ad),.req_strb(abe),.rsp_valid(arv),.rsp_rdata(ard),.rsp_error(ae),
 .mem_valid(pv),.mem_ready(pq),.mem_write(pw),.mem_addr(pa),.mem_wdata(pd),.mem_strb(pbe),
 .mem_done(prv),.mem_rdata(map_read?map_lba:prd),.mem_error(pe),
 .sd_init_req(1'b0),.sd_host_req(1'b0),.sd_host_lba(32'd0),.maintenance(1'b0),
 .sd_host_write(1'b0),.sd_host_wdata(8'd0),.sd_host_blocks(8'd1),.sd_host_next(1'b0),
 .sd_miso(1'b1),.pause_request(pause_req),.cache_fault(fault),.hits(hits),.misses(misses),
 .profile_map(stage_map),.profile_token(stage_token),.profile_transfer(stage_transfer),.profile_fill(stage_fill));
 gba_backup_flash flash(.clk(clk),.rst(rst),.reset_cart(!run),.bypass(1'b0),.backup_type(3'd2),
 .req_valid(pv),.req_ready(pq),.req_write(pw),.req_addr(pa),.req_wdata(pd),.req_strb(pbe),
 .rsp_valid(prv),.rsp_rdata(prd),.rsp_error(pe),.mem_valid(bv),.mem_ready(bq),.mem_write(bw),
 .mem_addr(ba),.mem_wdata(bd),.mem_strb(bbe),.mem_done(brv),.mem_rdata(brd),.mem_error(be),.dirty_clear(1'b0));
 gba_masked_memory #(.WORD_CACHE_ENABLE(OPTIMIZED)) masked(.clk(clk),.rst(rst),.req_valid(bv),.req_ready(bq),.req_write(bw),
 .req_addr(ba),.req_wdata(bd),.req_wstrb(bbe),.rsp_valid(brv),.rsp_ready(1'b1),
 .rsp_rdata(brd),.rsp_error(be),.mem_req_valid(mv),.mem_req_ready(mq),.mem_req_write(mw),
 .mem_req_addr(ma),.mem_req_wdata(md),.mem_rsp_valid(mrv),.mem_rsp_rdata(mrd),.mem_rsp_error(me));
 tri [31:0] dq; wire [10:0] sa; wire [1:0] sb; wire nr,nc,nw;
 sdram_gba_packed #(.FREQ(FAST ? 68750000 : 66666667)) memory(.clk(clk),.rst(rst),.req_valid(mv),.req_ready(mq),.req_write(mw),
 .req_addr(ma),.req_wdata(md),.rsp_valid(mrv),.rsp_rdata(mrd),.rsp_error(me),.busy(busy),
 .SDRAM_DQ(dq),.SDRAM_A(sa),.SDRAM_BA(sb),.SDRAM_nRAS(nr),.SDRAM_nCAS(nc),.SDRAM_nWE(nw));
 gba_perf_sdram_model #(.FREQ(FAST ? 68750000 : 66666667)) model(.clk(clk),.rst(rst),.dq(dq),.a(sa),.ba(sb),.nras(nr),.ncas(nc),.nwe(nw));
 integer syscycle=0,pause_cycles=0;always @(posedge clk)begin syscycle=syscycle+1;if(pause_req)pause_cycles=pause_cycles+1;end
 function automatic [31:0] expected_word(input [23:0] address);
 reg [31:0] lba; reg [7:0] seed;
 begin
  lba=100+(address>>7);seed=lba[7:0]^lba[15:8];
  for(integer b=0;b<4;b=b+1)expected_word[b*8+:8]=8'((address<<2)+b)^seed;
 end endfunction
 task access(input [23:0] address,input bit wr,input [3:0]mask,input [159:0]label_name, input [31:0] data=0, expected=0);
 realtime started;integer before_pause;
 begin
  @(negedge mclk);ca=address;cdata=data;cw=wr;cr=!wr;cb=mask;before_pause=pause_cycles;
  @(posedge mclk);started=$realtime;
  @(negedge mclk);cr=0;cw=0;
  wait(ready); #1; if(!wr && q[1] !== expected) $fatal(1,"data %s expected=%h got=%h",label_name,expected,q[1]);
  $display("PATH %s ready_ns=%0.1f consumer_ns=%0.1f pause_us=%0.3f hits=%0d misses=%0d",label_name,$realtime-started-1,$realtime-started-1+MCLK_PERIOD,(pause_cycles-before_pause)*(FAST ? 1.0e6/68750000 : 0.015),hits,misses);
  repeat(5)@(negedge mclk);
 end endtask
 initial begin
  repeat(4)@(negedge clk);rst=0;wait(!busy);run=1;repeat(6)@(negedge mclk);resetn=1;repeat(520)@(negedge mclk);
  access(24'h001000,0,15,"resident cold");
  access(24'h001000,0,15,"resident L1 hit");
  access(24'h800000,0,15,"EWRAM read");
  access(24'h800000,1,15,"EWRAM word write",32'h11223344);
  access(24'h800000,1,3,"EWRAM half write",32'h0000abcd);
  access(24'h800000,0,15,"EWRAM cached read",0,32'h1122abcd);
  access(24'h800001,1,15,"EWRAM eviction",32'hdeadbeef);
  access(24'h800000,0,15,"EWRAM reread",0,32'h1122abcd);
  paged=1;repeat(8300)@(negedge clk);
  access(24'h004000,0,15,"paged SD miss",0,expected_word(24'h004000));
  access(24'h004001,0,15,"paged buffer hit",0,expected_word(24'h004001));
  access(24'h004001,0,15,"paged L1 hit",0,expected_word(24'h004001));
  if(fault||hits!=1||misses!=1)$fatal(1,"cache fault or unexpected counters");
  for(integer w=1;w<WAYS;w=w+1)
   access(24'(24'h004000+w*WAY_STEP),0,15,"conflicting fill",0,expected_word(24'(24'h004000+w*WAY_STEP)));
  for(integer round=0;round<3;round=round+1)
   for(integer w=0;w<WAYS;w=w+1)
    access(24'(24'h004002+round+w*WAY_STEP),0,15,"coexisting hit",0,expected_word(24'(24'h004002+round+w*WAY_STEP)));
  if(fault||misses!=WAYS)$fatal(1,"conflicting sectors did not coexist");
  access(24'(24'h004000+WAYS*WAY_STEP),0,15,"full set eviction",0,expected_word(24'(24'h004000+WAYS*WAY_STEP)));
  if(fault||misses!=WAYS+1)$fatal(1,"replacement did not miss once");
  if(PROFILE && (stage_map==0||stage_token==0||stage_transfer==0||stage_fill==0)) $fatal(1,"missing profiling stage");
  if(PROFILE && stage_map+stage_token+stage_transfer+stage_fill!=pause_cycles) $fatal(1,"profiling stages do not sum to paused clocks");
  $display("PROFILE map=%0d token=%0d transfer=%0d fill=%0d total=%0d",stage_map,stage_token,stage_transfer,stage_fill,pause_cycles);
  @(negedge clk);run=0;repeat(3)@(negedge clk);
  if(PROFILE && (stage_map||stage_token||stage_transfer||stage_fill||pause_req)) $fatal(1,"profiling reset failed");
  $display("GBA_MEMORY_PATH_PASS WAYS=%0d data-checked synthetic-SD",WAYS);$finish;
 end
 initial begin #10000000;$fatal(1,"timeout");end
endmodule
module sd_spi #(parameter SLOW_HALF=1,FAST_HALF=1,FAST_LOW=1,MULTI_READ=0)(
 input clk,rst,init_req,rd_req,wr_req,input[31:0]lba,output sd_cs_n,sd_sck,sd_mosi,input sd_miso,
 output ready,busy,output reg done=0,output err,output[7:0]err_code,output sdhc,
 output[7:0]rd_data,output reg rd_valid=0,output[8:0]wr_addr,input[7:0]wr_data,
 input[7:0]rd_blocks,input rd_next,output rd_block_done);
 reg active=0;reg [7:0] seed=0;integer delay=0,index=0;assign ready=!active;assign busy=active;
 assign err=0;assign err_code=0;assign sdhc=1;assign sd_cs_n=1;assign sd_sck=0;assign sd_mosi=1;
 assign rd_data=8'(index-1)^seed;assign wr_addr=0;assign rd_block_done=done;
 always @(posedge clk)begin
  done<=0;rd_valid<=0;
  if(rd_req&&!active)begin active<=1;delay<=FAST_LOW==3 ? 2062 : 1999;index<=0;seed<=lba[7:0]^lba[15:8];end
  else if(active)begin
   if(delay>0)delay<=delay-1;
   else if(index<512)begin rd_valid<=1;index<=index+1;delay<=8*(1+FAST_LOW)-1;end
   else begin done<=1;active<=0;end
  end
 end
endmodule
