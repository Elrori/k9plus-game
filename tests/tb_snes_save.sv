`timescale 1ns/1ps
module tb_snes_save;
 localparam SPC=1;
 reg clk=0;always #5 clk=~clk;
 reg rst=1,loading=0,strobe=0,ldone=0,menu=0,run=0,dirty=0,flush=0;
 wire busy,failed,ready,pause_req,flush_done,clear;
 wire sr,sw;wire [31:0]lba;reg sb=0,sd=0,se=0,sv=0;reg [7:0]sdata=0;
 reg [8:0]saddr=0;wire [7:0]wdata;
 wire ma,mw,mo;wire [16:0]addr;wire [7:0]data;reg [7:0]mq=0;
 reg [7:0]card[0:524287],ram[0:131071];
 integer pos=0,delay=0,writes=0;reg writing=0,fail_write=0,short_read=0;
 reg [31:0]card_lba;
 snes_save dut(.clk,.rst,.loading,.load_strobe(strobe),.load_data(8'h5a),.loader_done(ldone),.loader_fail(1'b0),.has_save(1'b1),
 .native_mode(1'b1),.menu_on(menu),.run,.paused(pause_req),.dirty,.flush_req(flush),.command_busy(flush),
 .rom_size(32'd32768),.fat_lba(32'd10),.fat_size(32'd8),.data_lba(32'd26),.data_end(32'd1024),.directory(32'd2),.last_cluster(32'd999),.spc(8'd1),.nfats(8'd2),
 .busy,.failed,.ready,.pause_req,.flush_done,.dirty_clear(clear),
 .sd_rd(sr),.sd_wr(sw),.sd_lba(lba),.sd_waddr(saddr),.sd_wdata(wdata),.sd_busy(sb),.sd_done(sd),.sd_error(se),.sd_valid(sv),.sd_data(sdata),
 .mem_active(ma),.mem_we(mw),.mem_oe(mo),.mem_addr(addr),.mem_data(data),.mem_q(mq));
 always @(posedge clk)begin
  if(ma)begin mq<=ram[addr];if(mw)ram[addr]<=data;end
  if(clear)dirty<=0;
 end
 always @(posedge clk)begin
  sd<=0;sv<=0;se<=0;
  if(!sb&&(sr||sw))begin
   if(lba>=1024||sw&&lba<10)$fatal(1,"unsafe LBA %d",lba);
   sb<=1;card_lba=lba;writing=sw;pos=0;saddr<=0;delay=2;
  end else if(sb)begin
   if(delay!=0)delay=delay-1;
   else if(pos<(short_read&&!writing?511:512))begin
    if(writing)begin if(!fail_write)card[card_lba*512+pos]=wdata;end
    else begin sdata<=card[card_lba*512+pos];sv<=1;end
    pos=pos+1;saddr<=pos;delay=1;
   end else begin sb<=0;sd<=1;se<=writing&&fail_write;if(writing)writes=writes+1;end
  end
 end
 task setfat(input integer c,input [31:0]v);begin
  for(integer b=0;b<4;b=b+1)begin card[10*512+c*4+b]=v>>(b*8);card[18*512+c*4+b]=v>>(b*8);end
 end endtask

 task load;
 begin
  @(negedge clk);run=0;ldone=0;loading=1;
  repeat(3)@(negedge clk);strobe=1;
  repeat(32)@(negedge clk);strobe=0;loading=0;
  repeat(2)@(negedge clk);ldone=1;
  wait(ready||failed);if(failed)$fatal(1,"prepare failure %d",dut.error_code);
  repeat(3)@(negedge clk);run=1;
 end endtask
 initial begin
  for(integer n=0;n<524288;n=n+1)card[n]=0;
  for(integer n=0;n<131072;n=n+1)ram[n]=0;
  for(integer n=0;n<8;n=n+1)setfat(n,32'h0fffffff);
  repeat(5)@(negedge clk);rst=0;load();
  for(integer n=0;n<131072;n=n+1)if(ram[n]!=8'hff)$fatal(1,"initial clear %d",n);
  for(integer n=0;n<131072;n=n+1)ram[n]=8'(n^(n>>8));
  dirty=1;menu=1;flush=1;
  @(negedge clk);wait(busy);wait(flush_done);@(negedge clk);flush=0;menu=0;
  if(dut.generation!=2)$fatal(1,"flush generation");
  load();
  for(integer n=0;n<131072;n=n+1)if(ram[n]!=8'(n^(n>>8)))$fatal(1,"restore mismatch %d",n);
  card[(dut.store.file_lba+258)*512+123]^=8'h80;
  load();
  for(integer n=0;n<131072;n=n+1)if(ram[n]!=8'hff)$fatal(1,"fallback mismatch %d",n);
  $display("SNES_SAVE_PASS: initialization, forced flush during command, byte lanes, reload, CRC fallback");$finish;
 end
 initial begin #500000000;$fatal(1,"timeout state=%d store=%d",dut.state,dut.store.state);end
endmodule
