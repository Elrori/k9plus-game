module tb_gba_save_store #(parameter SPC=1, BACKUP=2);
 reg clk=0;always #7.5 clk=~clk;
 reg rst=1,prepare=0,force_save=0,menu=0,run=0,dirty=0,can_start=1;
 wire active,done,error,pause_req,clear;wire [31:0]generation;wire [7:0]code;
 wire sr,sw;wire [31:0]lba;reg sb=0,sd=0,se=0,sv=0;reg [7:0]sdata=0;
 reg [8:0]saddr=0;wire [7:0]wdata;
 wire mv,mw;wire [20:0]ma;wire [31:0]md;wire [3:0]ms;reg mDone=0;reg [31:0]mq=0;
 wire [12:0]ea;wire [7:0]ed;wire ew;reg [7:0]eq;
 reg [7:0]card[0:524287],ee[0:8191];reg [31:0]ram[0:32767];
 integer pos=0,delay=0,checks=0,writes=0;reg writing=0,fail_write=0,short_read=0;
 reg [31:0]card_lba;reg pending=0;integer mi;integer file_lba;
 gba_save_store dut(.clk(clk),.rst(rst),.prepare(prepare),.force_save(force_save),.menu_on(menu),
 .run(run),.can_start(can_start),.paused(pause_req),.dirty(dirty),.dirty_clear(clear),.rom_crc(32'h1234abcd),.rom_size(26'd32768),.backup_type(3'(BACKUP)),
 .fat_lba(32'd10),.fat_size(32'd8),.data_lba(32'd26),.data_end(32'd1024),.directory(32'd2),.last_cluster(32'((1024-26)/SPC+1)),.spc(8'(SPC)),.nfats(8'd2),
 .active(active),.done(done),.error(error),.pause_req(pause_req),.generation(generation),.error_code(code),
 .sd_rd(sr),.sd_wr(sw),.sd_lba(lba),.sd_waddr(saddr),.sd_wdata(wdata),.sd_busy(sb),.sd_done(sd),.sd_error(se),.sd_valid(sv),.sd_data(sdata),
 .mem_valid(mv),.mem_ready(!pending),.mem_write(mw),.mem_addr(ma),.mem_wdata(md),.mem_strb(ms),.mem_done(mDone),.mem_rdata(mq),
 .ee_addr(ea),.ee_wdata(ed),.ee_we(ew),.ee_rdata(eq));
 always @(posedge clk)begin
  mDone<=0;eq<=ee[ea];if(ew)ee[ea]<=ed;
  if(clear)dirty<=0;
  if(mv&&!pending)begin
   if(ma<21'h1f0000||ma>=21'h1f8000)$fatal(1,"save memory out of range");
   mi=ma-21'h1f0000;if(mw)ram[mi]<=md;mq<=ram[mi];pending<=1;
  end else if(pending)begin pending<=0;mDone<=1;end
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
 task prep;begin @(negedge clk);prepare=1;@(negedge clk);prepare=0;wait(done);@(negedge clk);
  if(error)$fatal(1,"prepare failed code=%0d state=%0d",code,dut.state);checks=checks+1;repeat(3)@(negedge clk);
 end endtask
 initial begin
  for(integer n=0;n<524288;n=n+1)card[n]=0;
  for(integer n=0;n<32768;n=n+1)ram[n]=32'hffffffff;
  for(integer n=0;n<8;n=n+1)setfat(n,32'h0fffffff);
  // Original file occupies cluster 3, plus reserved original data clusters.
  for(integer n=0;n<11;n=n+1)card[26*512+n]="ORIGINALBIN">>(8*(10-n));
  card[26*512+11]=32;card[26*512+26]=3;card[26*512+29]=2;
  for(integer n=(26+SPC)*512;n<(26+6*SPC)*512;n=n+1)card[n]=8'ha5;
  // Bytes after a directory end marker are undefined and must stay hidden.
  for(integer n=64;n<96;n=n+1)card[26*512+n]=8'h77;
  repeat(5)@(negedge clk);rst=0;prep();
  if(generation!=1)$fatal(1,"initial snapshot missing %d",generation);
  file_lba=dut.file_lba;
  for(integer n=(26+SPC)*512;n<(26+6*SPC)*512;n=n+1)if(card[n]!=8'ha5)$fatal(1,"original file overwritten");
  if(card[26*512+64]!=0)$fatal(1,"directory end marker lost");checks=checks+1;
  checks=checks+1;
  for(integer n=0;n<32768;n=n+1)ram[n]=32'h98765432^n;
  for(integer n=0;n<8192;n=n+1)ee[n]=8'ha5^n;
  // A one-cycle command while the runtime is servicing a network request
  // must remain pending until the memory/SD maintenance window is safe.
  can_start=0;run=1;dirty=1;force_save=1;@(negedge clk);force_save=0;
  repeat(12)@(negedge clk);
  if(active||generation!=1)$fatal(1,"save ignored maintenance guard");checks=checks+1;
  can_start=1;
  wait(done);repeat(3)@(negedge clk);
  if(error||generation!=2||dirty)$fatal(1,"snapshot failed code=%d gen=%d dirty=%d",code,generation,dirty);checks=checks+1;
  run=0;for(integer n=0;n<32768;n=n+1)ram[n]=0;
  for(integer n=0;n<8192;n=n+1)ee[n]=0;
  prep();if(generation!=2)$fatal(1,"latest generation not loaded");
  if(BACKUP==4)begin
   for(integer n=0;n<8192;n=n+1)if(ee[n]!=(8'ha5^8'(n)))$fatal(1,"EEPROM restore byte %d",n);
  end else for(integer n=0;n<32768;n=n+1)if(ram[n]!=(32'h98765432^n))$fatal(1,"restore word %d",n);
  checks=checks+1;
  // Corrupt newer payload: boot must restore the older valid snapshot.
  card[(file_lba+258)*512+123]^=8'h80;
  prep();if(generation!=1)$fatal(1,"corrupt slot did not fall back");
  if(BACKUP==4)begin
   for(integer n=0;n<8192;n=n+1)if(ee[n]!=8'hff)$fatal(1,"EEPROM fallback byte %d",n);
  end else for(integer n=0;n<32768;n=n+1)if(ram[n]!=32'hffffffff)$fatal(1,"fallback data %d",n);
  checks=checks+1;
  // A good payload cannot rescue a torn/corrupt committed header.
  card[(file_lba+258)*512+123]^=8'h80;
  card[(file_lba+257)*512+20]^=8'h40;
  prep();if(generation!=1)$fatal(1,"corrupt header did not fall back");checks=checks+1;
  card[(file_lba+257)*512+20]^=8'h40;
  // A short sector must fail before any SD metadata/data write is issued.
  begin integer previous_writes;previous_writes=writes;short_read=1;
   @(negedge clk);prepare=1;@(negedge clk);prepare=0;wait(done);repeat(3)@(negedge clk);
   if(!error||code!=8||writes!=previous_writes)$fatal(1,"short read not rejected safely");checks=checks+1;
   short_read=0;
  end
  prep();if(generation!=2)$fatal(1,"failed prepare did not recover");
  // Return to generation 1 before the intentional write-failure assertion.
  card[(file_lba+258)*512+123]^=8'h80;prep();
  fail_write=1;run=1;dirty=1;force_save=1;@(negedge clk);force_save=0;
  wait(done);repeat(3)@(negedge clk);
  if(!error||!dirty||generation!=1||!pause_req)$fatal(1,"write failure must preserve dirty and pause");checks=checks+1;
  $display("GBA_SAVE_STORE_PASS checks=%0d writes=%0d file_lba=%0d spc=%0d backup=%0d",checks,writes,file_lba,SPC,BACKUP);$finish;
 end
 initial begin #250000000;$fatal(1,"save timeout state=%d code=%d idx=%d block=%d",dut.state,code,dut.idx,dut.block);end
endmodule
module tb_gba_save_sram;tb_gba_save_store #(.SPC(4),.BACKUP(3)) test();endmodule
module tb_gba_save_eeprom;tb_gba_save_store #(.SPC(8),.BACKUP(4)) test();endmodule
// Match the real card's 16KiB clusters, including the 17-cluster SAV chain.
module tb_gba_save_card32;tb_gba_save_store #(.SPC(32),.BACKUP(3)) test();endmodule
