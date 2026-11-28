module tb_gba_resident_bridge;
 reg mclk=0,clk=0;always #30 mclk=~mclk;always #7.5 clk=~clk;
 reg rst=1,resetn=0,enabled=0,cr=0,cw=0,paused=0;
 reg [23:0]ca=0;reg [31:0]cd=0;reg [3:0]cb=15;reg [1:0]cp=1;
 wire [31:0]cq[1:3];wire ready;
 reg hv=0,hw=0;wire hr,hd;reg [20:0]ha=0;reg [31:0]hwd=0;reg [3:0]hs=15;wire [31:0]hqd;
 wire v,w;wire [20:0]a;wire [31:0]d;wire [3:0]b;
 reg rv=0;reg [31:0]q=0;wire fault;wire [31:0]transactions;
 gba_resident_bridge dut(.mclk(mclk),.resetn(resetn),.cpu_rd(cr),.cpu_wr(cw),.cpu_addr(ca),
 .cpu_wdata(cd),.cpu_be(cb),.cpu_port(cp),.cpu_rdata(cq),.cpu_ready(ready),.cpu_paused(paused),
 .clk(clk),.rst(rst),.enabled(enabled),.host_valid(hv),.host_ready(hr),.host_write(hw),
 .host_addr(ha),.host_wdata(hwd),.host_strb(hs),.host_done(hd),.host_rdata(hqd),
 .req_valid(v),.req_ready(1'b1),.req_write(w),.req_addr(a),.req_wdata(d),.req_strb(b),
 .rsp_valid(rv),.rsp_rdata(q),.rsp_error(1'b0),.fault(fault),.transactions(transactions));
 reg busy=0;integer delay=0,checks=0,requests=0;
 reg [20:0]expected_addr;
 always @(posedge clk)begin
   rv<=0;
   if(v&&!busy)begin
     if(a!==expected_addr)$fatal(1,"address %h expected %h",a,expected_addr);
     busy<=1;delay<=5;requests=requests+1;
   end
   if(busy)begin
     if(delay==0)begin busy<=0;rv<=1;q<=32'h12345678;end else delay<=delay-1;
   end
 end
 task access(input [23:0]address,input [20:0]physical,input [3:0]be,input [1:0]port,input [31:0]expect_data);
 integer before_count;begin
   before_count=requests;expected_addr=physical;
   @(negedge mclk);ca=address;cb=be;cp=port;cr=1;
   @(negedge mclk);cr=0;
   wait(ready);@(negedge mclk);
   if(cq[port]!==expect_data)$fatal(1,"data p%0d %h expected %h",port,cq[port],expect_data);
   repeat(5)@(negedge mclk);
   if(requests!=before_count+1)$fatal(1,"duplicate transaction");
   checks=checks+1;
 end endtask
 initial begin
   repeat(4)@(negedge clk);rst=0;
   expected_addr=21'h1fffff;ha=expected_addr;hv=1;
   @(negedge clk);hv=0;wait(hd);@(negedge clk);
   if(hqd!==32'h12345678)$fatal(1,"host read");checks=checks+1;
   enabled=1;repeat(4)@(negedge mclk);resetn=1;
   access(24'h000123,21'h000123,15,1,32'h12345678);
   access(24'h1dffff,21'h1dffff,1,2,32'h78787878);
   access(24'h800000,21'h1e0000,2,3,32'h56565656);
   access(24'h80ffff,21'h1effff,4,1,32'h34343434);
   access(24'hc00000,21'h1f0000,8,2,32'h12121212);
   access(24'hc03fff,21'h1f3fff,3,3,32'h56785678);
   access(24'hc07fff,21'h1f3fff,12,1,32'h12341234);
   resetn=0;enabled=0;repeat(8)@(negedge mclk);
   enabled=1;repeat(4)@(negedge mclk);resetn=1;
   access(24'h002000,21'h002000,15,2,32'h12345678);
   // A cache miss can finish before the gated CPU clock restarts. Preserve
   // the ready pulse until the always-on bridge sees the clock resumed.
   expected_addr=21'h012345;
   @(negedge mclk);ca=24'h012345;cp=1;cb=15;cr=1;paused=1;
   @(negedge mclk);cr=0;
   repeat(16)begin @(negedge mclk);if(ready)$fatal(1,"ready lost while CPU paused");end
   paused=0;wait(ready);@(negedge mclk);
   if(cq[1]!==32'h12345678)$fatal(1,"paused response corrupted");checks=checks+1;
   if(fault)$fatal(1,"unexpected fault");
   $display("GBA_RESIDENT_BRIDGE_PASS checks=%0d requests=%0d",checks,requests);$finish;
 end
 initial begin #100000;$fatal(1,"timeout");end
endmodule
