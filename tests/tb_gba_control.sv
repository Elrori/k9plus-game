module tb_gba_control;
 reg clk=0;always #7.5 clk=~clk;
 reg rst=1;reg [9:0]rx=0;reg empty=1;wire pop;
 wire [7:0]tx;wire tw,tc,run;wire [11:0]joy;
 wire hv,hw;wire [20:0]ha;wire [31:0]hd;wire [3:0]hs;
 reg done=0;reg [31:0]q=0;reg [31:0]mem[0:15];
 reg [7:0]reply_data[0:2047];integer ri=0,checks=0;
 wire [15:0]fb;wire pe,pi;
 k9gba_control dut(.clk(clk),.rst(rst),.rx_dout(rx),.rx_empty(empty),.rx_rd_en(pop),
 .tx_din(tx),.tx_wr_en(tw),.tx_room(1'b1),.tx_commit(tc),.run(run),.joy(joy),
 .host_valid(hv),.host_ready(1'b1),.host_write(hw),.host_addr(ha),.host_wdata(hd),
 .host_strb(hs),.host_done(done),.host_rdata(q),.mem_busy(1'b0),.fault(1'b0),
 .transactions(32'd0),.pc(28'h8000000),.frames(32'd3),.pixels(32'd4),
 .fb_data(16'h1234),.fb_valid(1'b1),.fb_request(),.fb_addr(fb),.ps_en(pe),.ps_incdec(pi),.ps_done(pe),
 .sd_ready(1'b1),.sd_busy(1'b0),.sd_done(1'b0),.sd_error(1'b0),.sdhc(1'b1),
 .sd_valid(1'b0),.sd_data(8'd0),.cache_hits(32'd0),.cache_misses(32'd0),.cache_paused(1'b0));
 always @(posedge clk)begin
   done<=hv;
   if(hv&&ha<16)begin
     if(hw)for(integer b=0;b<4;b=b+1)if(hs[b])mem[ha][b*8+:8]<=hd[b*8+:8];
     q<=mem[ha];
   end
   if(tw)begin reply_data[ri]=tx;ri=ri+1;end
 end
 task send_byte(input [9:0]v);begin
   @(negedge clk);rx=v;empty=0;
   @(posedge clk);while(!pop)@(posedge clk);
   @(negedge clk);empty=1;
 end endtask
 task packet(input [7:0]cmd,input [31:0]a,b,input integer n);begin
   ri=0;
   send_byte(75);send_byte(57);send_byte(71);send_byte(cmd);
   send_byte(1);send_byte(0);send_byte(0);send_byte(0);
   for(integer i=0;i<4;i=i+1)send_byte((a>>(8*i))&255);
   for(integer i=0;i<4;i=i+1)send_byte((b>>(8*i))&255);
   for(integer i=0;i<n;i=i+1)send_byte(i+8'h31);
   send_byte(10'h100);
 end endtask
 task response(input [7:0]code);begin
   wait(tc);@(negedge clk);
   if(reply_data[8]!==code)$fatal(1,"bad result %h expected %h",reply_data[8],code);
   checks=checks+1;repeat(3)@(posedge clk);
 end endtask
 initial begin
   for(integer i=0;i<16;i=i+1)mem[i]=32'hffffffff;
   repeat(4)@(negedge clk);rst=0;
   packet(1,0,0,0);response(0);
   if(ri!=58)$fatal(1,"status length %d",ri);
   packet(112,0,0,0);response(0);
   if(ri!=138||{reply_data[25],reply_data[24],reply_data[23],reply_data[22]}!==32'h41424734)$fatal(1,"GBA signature/status");
   packet(64,159,0,0);response(0);
   if(ri!=494)$fatal(1,"screenshot length");
   for(integer i=14;i<494;i=i+2)if({reply_data[i+1],reply_data[i]}!==16'h1234)$fatal(1,"screenshot pixel");
   packet(32,8,0,0);response(0);
   packet(33,0,8,8);response(0);
   if(mem[0]!==32'h34333231||mem[1]!==32'h38373635)$fatal(1,"packed upload %h %h",mem[0],mem[1]);
   packet(33,0,8,8);response(1);
   packet(33,8,8,3);response(1);
   packet(82,32'h800000,4,0);response(2);
   packet(82,0,8,0);response(0);
   if({reply_data[17],reply_data[16],reply_data[15],reply_data[14]}!==32'h34333231)$fatal(1,"readback bytes wrong");
   packet(34,0,0,0);response(0);if(!run)$fatal(1,"run missing");
   packet(32,7,0,0);response(0);
   packet(33,0,7,7);response(0);
   if(mem[1]!==32'h38373635)$fatal(1,"tail mask must preserve prior high byte %h",mem[1]);
   packet(81,2,0,0);response(0);
   if({reply_data[11],reply_data[10]}!==2)$fatal(1,"phase handshake");
   $display("GBA_CONTROL_PASS checks=%0d",checks);$finish;
 end
 initial begin #30000000;$fatal(1,"timeout state=%d",dut.state);end
endmodule
