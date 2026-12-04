module tb_gba_native_runtime;
 reg clk=0;always #7.5 clk=~clk;
 reg rst=1,load=0,menu=1;wire run,paged,done,err;wire [25:0]size;wire [2:0]backup;
 wire hv,hw,hd;wire [20:0]ha;wire [31:0]hwd;wire [3:0]hs;
 reg pending=0,memdone=0;reg [31:0]memq=0;
 wire sr,sw,snext;wire [7:0]sblocks;wire [31:0]slba;reg sb=0,sd=0,sv=0,sblock=0;reg [7:0]sdata=0;
 reg [7:0]leftblocks=0,spc=1;reg held=0;
 reg [7:0]rom[0:1023];reg [31:0]memory[0:255];
 integer checks=0,words=0,pos=0,delay=0,reads=0;reg [31:0]card_lba;
 reg bad=0;wire pause_req,maintenance,busy,failed,flushed;
 reg [31:0]file_size=1024;
 reg [10:0] reply_addr=0; wire [7:0] reply_data;
 localparam [127:0] STAGES=128'hfedcba98_76543210_89abcdef_01234567;
 function automatic [31:0]expected_crc(input integer length);
  reg [31:0]c;begin c=32'hffffffff;
   for(integer n=0;n<length;n=n+1)begin
    c=c^rom[n];for(integer bitno=0;bitno<8;bitno=bitno+1)c=c[0]?(c>>1)^32'hedb88320:c>>1;
   end
   expected_crc=c;
  end
 endfunction
 gba_native_runtime dut(.clk(clk),.rst(rst),.load_req(load),.menu_on(menu),.paused(1'b1),
  .mem_busy(1'b0),.fault(1'b0),.quiescent(1'b1),.flush_req(1'b0),.flush_done(flushed),
  .rom_cluster(32'd3),.file_size(file_size),.fat_lba(32'd10),.fat_size(32'd8),.data_lba(32'd26),
  .data_end(32'd1024),.rom_dir(32'd2),.last_cluster(32'd999),.spc(spc),.nfats(8'd2),
  .load_done(done),.load_error(err),.run(run),.paged(paged),.rom_size(size),.backup_type(backup),
  .pause_req(pause_req),.maintenance(maintenance),.busy(busy),.failed(failed),
  .host_valid(hv),.host_ready(!pending),.host_write(hw),.host_addr(ha),.host_wdata(hwd),.host_strb(hs),
  .host_done(memdone),.host_rdata(memq),.sd_read(sr),.sd_write(sw),.sd_lba(slba),.sd_ready(1'b1),
  .sd_blocks(sblocks),.sd_next(snext),.sd_block_done(sblock),
  .sd_busy(sb),.sd_done(sd),.sd_error(1'b0),.sd_valid(sv),.sd_data(sdata),.sd_waddr(9'd0),.sd_wdata(),
  .cmd_req(1'b0),.cmd(8'h70),.arg0(32'd0),.arg1(32'd0),.payload_len(11'd0),.packet_addr(),.packet_data(8'd0),
  .reply_done(),.reply_code(),.reply_len(),.reply_addr(reply_addr),.reply_data(reply_data),.pc(28'd0),.frames(32'd0),
  .pixels(32'd0),.transactions(32'd0),.hits(32'd0),.misses(32'd0),.fb_data(16'd0),.fb_valid(1'b0),
  .fb_request(),.fb_addr(),.ee_addr(),.ee_wdata(),.ee_we(),.ee_rdata(8'd0),.dirty(1'b0),.dirty_clear(),
  .profile_map(STAGES[31:0]),.profile_token(STAGES[63:32]),
  .profile_transfer(STAGES[95:64]),.profile_fill(STAGES[127:96]));
 always @(posedge clk)begin
  memdone<=0;
  if(hv&&!pending)begin
   if(!hw||hs!=15)$fatal(1,"unexpected loader bus operation");
   if(ha<256)begin memory[ha]<=hwd;words=words+1;end
   else if(ha<21'h1e0000||ha>=21'h1f8000)$fatal(1,"resident loader corrupted ROM/map address %h",ha);
   pending<=1;
  end else if(pending)begin pending<=0;memdone<=1;end
  sd<=0;sv<=0;sblock<=0;
  if(sw)$fatal(1,"no-backup ROM must never write SD");
  if(sr&&!sb)begin sb<=1;pos=0;delay=2;card_lba=slba;reads=reads+1;leftblocks=sblocks;held=0;end
  else if(sb)begin
   if(held)begin if(snext)begin held=0;pos=0;delay=2;card_lba=card_lba+1;end end
   else if(delay>0)delay=delay-1;
   else if(pos<512)begin
    sdata<=card_lba==(26+spc)?rom[pos]:card_lba==29?rom[pos+512]:card_lba==10&&pos==12?8'd5:0;
    sv<=1;pos=pos+1;
   end else begin sblock<=1;if(leftblocks>1)begin leftblocks=leftblocks-1;held=1;end else begin sb<=0;sd<=1;end end
  end
 end
 task load_cart;begin
  @(negedge clk);load=1;wait(done);@(negedge clk);load=0;repeat(8)@(negedge clk);
 end endtask
 initial begin
  for(integer n=0;n<1024;n=n+1)rom[n]=8'(n*17+3);
  for(integer n=160;n<192;n=n+1)rom[n]=0;
  rom[178]=8'h96;
  begin reg [7:0]sum;sum=8'h19;for(integer n=160;n<189;n=n+1)sum=sum+rom[n];rom[189]=-sum;end
  repeat(4)@(negedge clk);rst=0;load_cart();
  if(err||!run||paged||backup!=0||size!=1024||words!=256||reads!=3)$fatal(1,"native fragmented load failed state=%d words=%d reads=%d",dut.state,words,reads);
  for(integer n=0;n<256;n=n+1)if(memory[n]!=={rom[n*4+3],rom[n*4+2],rom[n*4+1],rom[n*4]})$fatal(1,"ROM word %d",n);
  if(dut.rom_crc!==expected_crc(1024))$fatal(1,"fragmented CRC differs");
  checks=checks+1;
  for(integer byte_no=0;byte_no<16;byte_no=byte_no+1)begin
   reply_addr=11'(112+byte_no);#1;
   if(reply_data!==STAGES[byte_no*8+:8])$fatal(1,"status stage byte %0d",byte_no);
   checks=checks+1;
  end
  // Menu pauses without dropping run or changing the cartridge image.
  menu=0;repeat(10)@(negedge clk);menu=1;repeat(10)@(negedge clk);
  if(!run||!pause_req)$fatal(1,"menu reset the cartridge");checks=checks+1;
  spc=2;words=0;reads=0;load_cart();
  if(err||!run||words!=256||reads!=1)$fatal(1,"multi-block cluster load failed");
  for(integer n=0;n<256;n=n+1)if(memory[n]!=={rom[n*4+3],rom[n*4+2],rom[n*4+1],rom[n*4]})$fatal(1,"burst ROM word %d",n);
  if(dut.rom_crc!==expected_crc(1024))$fatal(1,"burst CRC differs");
  checks=checks+1;
  file_size=772;words=0;reads=0;load_cart();
  if(err||!run||words!=193||reads!=1||dut.offset!=772||dut.rom_crc!==expected_crc(772))$fatal(1,"partial sector/CRC failed");
  checks=checks+1;file_size=1024;
  rom[178]=0;load_cart();if(!err||run)$fatal(1,"invalid fixed header accepted");checks=checks+1;
  // 32MiB is 65536 sectors, not a zero-valued 16-bit sector count.
  file_size=32'h2000000;spc=32;
  @(negedge clk);load=1;wait(dut.state==1);#1;
  if(dut.load_sectors!=65536||dut.burst_count!=32)$fatal(1,"32MiB count overflow");
  checks=checks+1;
  $display("GBA_NATIVE_RUNTIME_PASS checks=%0d",checks);$finish;
 end
 initial begin #25000000;$fatal(1,"runtime timeout state=%0d count=%d",dut.state,dut.read_count);end
endmodule
