module tb_gba_resident_bridge;
 reg mclk=0,clk=0;always #30 mclk=~mclk;always #7.5 clk=~clk;
 reg rst=1,resetn=0,enabled=0,cr=0,cw=0,paused=0,maintenance=0;
 reg [23:0]ca=0;reg [31:0]cd=0;reg [3:0]cb=15;reg [1:0]cp=1;
 wire [31:0]cq[1:3];wire ready;
 reg hv=0,hw=0;wire hr,hd;reg [20:0]ha=0;reg [31:0]hwd=0;reg [3:0]hs=15;wire [31:0]hqd;
 wire v,w;wire [20:0]a;wire [31:0]d;wire [3:0]b;
 reg rv=0,backend_error=0;reg [31:0]q=0;wire fault;wire [31:0]transactions;
 gba_resident_bridge dut(.mclk(mclk),.resetn(resetn),.cpu_rd(cr),.cpu_wr(cw),.cpu_addr(ca),
 .cpu_wdata(cd),.cpu_be(cb),.cpu_port(cp),.cpu_rdata(cq),.cpu_ready(ready),.cpu_paused(paused),
 .clk(clk),.rst(rst),.enabled(enabled),.maintenance(maintenance),.host_valid(hv),.host_ready(hr),.host_write(hw),
 .host_addr(ha),.host_wdata(hwd),.host_strb(hs),.host_done(hd),.host_rdata(hqd),
 .req_valid(v),.req_ready(1'b1),.req_write(w),.req_addr(a),.req_wdata(d),.req_strb(b),
 .rsp_valid(rv),.rsp_rdata(q),.rsp_error(backend_error),.fault(fault),.transactions(transactions));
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
   // During serial clear, ROM requests must still complete through memory.
   access(24'h000123,21'h000123,15,1,32'h12345678);
   wait(!dut.l1_clearing);
   access(24'h000123,21'h000123,15,1,32'h12345678);
   // Same word must hit without another backend request, including Thumb
   // upper/lower-half expansion. The source holds valid through ready.
   begin integer before_count;before_count=requests;
     @(negedge mclk);ca=24'h000123;cb=12;cp=1;cr=1;
     wait(ready);@(posedge mclk);@(negedge mclk);cr=0;
     if(cq[1]!==32'h12341234)$fatal(1,"L1 lane expansion");
     repeat(7)@(negedge mclk);
     if(requests!=before_count)$fatal(1,"L1 hit reached backend");
     checks=checks+1;
   end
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
   @(negedge mclk);ca=24'h012345;cp=1;cb=15;cr=1;
   @(negedge mclk);cr=0;paused=1;
   repeat(16)begin @(negedge mclk);if(ready)$fatal(1,"ready lost while CPU paused");end
   paused=0;wait(ready);@(negedge mclk);
   if(cq[1]!==32'h12345678)$fatal(1,"paused response corrupted");checks=checks+1;
   repeat(8)@(negedge mclk);
   // Direct-mapped conflict and every ROM address bit must be tagged.
   access(24'h002200,21'h002200,15,2,32'h12345678);
   access(24'h002000,21'h002000,15,2,32'h12345678);
   access(24'h400123,21'h000123,15,1,32'h12345678);
   // A paused host maintenance transaction must not reset the CPU/L1.
   paused=1;maintenance=1;expected_addr=21'h1f0000;ha=expected_addr;
   @(negedge clk);hv=1;wait(hr);@(negedge clk);hv=0;wait(hd);@(negedge clk);
   if(!resetn||hqd!=32'h12345678)$fatal(1,"maintenance reset or bad data");
   maintenance=0;paused=0;repeat(5)@(negedge mclk);checks=checks+1;
   // F5 asserts CPU reset while cartridge run remains high. The CDC request
   // and response epochs must restart together, not accept a stale toggle.
   access(24'h004015,21'h004015,15,1,32'h12345678);
   if(dut.response_toggle==0)access(24'h004016,21'h004016,15,1,32'h12345678);
   begin integer before_reset;before_reset=requests;
   @(negedge mclk);resetn=0;
   repeat(10)@(negedge mclk);
   if(requests!=before_reset)$fatal(1,"soft reset replayed stale request");
   if(dut.response_toggle!==0||dut.seen!==0)$fatal(1,"soft reset left stale CDC epoch");
   end
   resetn=1;repeat(6)@(negedge mclk);
   access(24'h006456,21'h006456,15,3,32'h12345678);
   if(fault)$fatal(1,"unexpected fault");
   wait(!dut.l1_clearing);
   // A formerly cached word must miss after reset, even when tag matches.
   access(24'h400123,21'h000123,15,1,32'h12345678);
   backend_error=1;access(24'h400124,21'h000124,15,1,32'h12345678);
   backend_error=0;
   // Retry must reach the backend: an errored response cannot enter L1.
   access(24'h400124,21'h000124,15,1,32'h12345678);
   if(!fault)$fatal(1,"backend error not reported");
   // A short reset restarts a complete scrub; stale high-index lines must
   // not reappear when reset ends before all 512 entries were cleared.
   @(negedge mclk);resetn=0;repeat(3)@(negedge mclk);resetn=1;
   access(24'h400124,21'h000124,15,1,32'h12345678);
   repeat(8)@(negedge mclk);resetn=0;repeat(3)@(negedge mclk);resetn=1;
   wait(!dut.l1_clearing);
   access(24'h400124,21'h000124,15,1,32'h12345678);
   $display("GBA_RESIDENT_BRIDGE_PASS checks=%0d requests=%0d",checks,requests);$finish;
 end
 initial begin #300000;$fatal(1,"timeout");end
endmodule
