`timescale 1ns/1ps
module tb_gba_paced_bridge;
 reg raw16=0,raw50=0,clk=0;
 always #30 raw16=~raw16;always #10 raw50=~raw50;always #7.5 clk=~clk;
 reg rst=1,resetn=0,run=0,pause=0,cr=0;
 wire cm,cf,paused,requested,ready;
 wire [31:0] data[1:3];reg [23:0] address=0;
 wire v,w,rv_fault;wire [20:0] a;wire [31:0] d;wire [3:0] b;
 reg rv=0,active=0;reg [31:0] q=0;reg [20:0] saved_addr;
 integer delay=0,requests=0,checks=0;
 gba_clock_pause #(.TARGET_HZ(16777216)) gate(.mclk(raw16),.fclk(raw50),.run(run),.pause_request(pause),
   .core_mclk(cm),.core_fclk(cf),.paused(paused),.request_paused(requested));
 gba_resident_bridge dut(.mclk(raw16),.resetn(resetn),.cpu_rd(cr),.cpu_wr(1'b0),.cpu_paused(paused),
   .cpu_addr(address),.cpu_wdata(32'd0),.cpu_be(4'hf),.cpu_port(2'd1),.cpu_rdata(data),.cpu_ready(ready),
   .clk(clk),.rst(rst),.enabled(run),.maintenance(requested),.host_valid(1'b0),.host_write(1'b0),
   .host_addr(21'd0),.host_wdata(32'd0),.host_strb(4'd0),
   .req_valid(v),.req_ready(!active),.req_write(w),.req_addr(a),.req_wdata(d),.req_strb(b),
   .rsp_valid(rv),.rsp_rdata(q),.rsp_error(1'b0),.fault(rv_fault));
 always @(posedge clk)begin
   rv<=0;
   if(v&&!active)begin
     if(w)$fatal(1,"unexpected write");active<=1;saved_addr<=a;delay<=requests%19;requests++;
   end else if(active)begin
     if(delay==0)begin active<=0;rv<=1;q<=32'h5a000000^{11'd0,saved_addr};end
     else delay<=delay-1;
   end
 end
 // Hold the source request until a real core edge sees its response.
 task automatic read_word(input [23:0] addr,input [20:0] physical,input integer expected_requests);
   integer before_count;
   begin
     before_count=requests;
     @(negedge cm);address=addr;cr=1;
     @(posedge cm);while(!ready)@(posedge cm);
     if(data[1] !== (32'h5a000000^{11'd0,physical}))$fatal(1,"wrong response addr=%h data=%h",addr,data[1]);
     @(negedge cm);cr=0;
     repeat(3)@(negedge cm);
     if(requests-before_count!=expected_requests)$fatal(1,"lost/duplicate backend transaction addr=%h count=%0d",addr,requests-before_count);
     checks++;
   end
 endtask
 initial begin
   #200;rst=0;run=1;repeat(5)@(negedge raw16);resetn=1;
   wait(!dut.l1_clearing);
   for(integer n=0;n<1500;n++)begin
     read_word(24'h800000+n,21'h1e0000+n,1);
     read_word(n,n,1);
     read_word(n,n,0);
   end
   if(rv_fault)$fatal(1,"bridge fault");
   $display("GBA_PACED_BRIDGE_PASS checks=%0d requests=%0d",checks,requests);$finish;
 end
 // SD-like stalls at unrelated request/response phases, including L1 hits.
 initial begin
   wait(resetn);
   for(integer n=0;n<120;n++)begin
     #(1237+n*17);pause=1;wait(requested);repeat(n%13+2)@(negedge raw16);pause=0;wait(!requested);
   end
 end
 initial begin #10000000;$fatal(1,"paced bridge timeout");end
endmodule
