module tb_gba_paged_storage;
 reg clk=0;always #7.5 clk=~clk;
 reg rst=1,run=0,paged=0,v=0,w=0,rom=0;
 reg [24:0]ra=0;reg [20:0]a=0;reg [31:0]d=0;
 wire ready,rv,error;wire [31:0]q,hits,misses;
 wire mv,mw;wire [20:0]ma;wire [31:0]md;wire [3:0]ms;
 reg done=0;reg [31:0]mq=0;reg [31:0]memory[0:1023];
 reg init=0,hostread=0;wire sr,sb,sd,se,sh,sv,pause,fault;wire [7:0]sdata;
 reg [31:0]map0=100,map1=101,map32=200,mapmax=300;
 integer checks=0,reads=0;wire cs,sck,mosi;
 gba_paged_storage #(.CACHE_LINES(32))dut(
 .clk(clk),.rst(rst),.run(run),.paged(paged),.rom_size(26'd33554432),
 .data_first(32'd100),.data_end(32'd1000),
 .req_valid(v),.req_ready(ready),.req_write(w),.req_rom(rom),.req_rom_addr(ra),
 .req_addr(a),.req_wdata(d),.req_strb(4'hf),.rsp_valid(rv),.rsp_rdata(q),.rsp_error(error),
 .mem_valid(mv),.mem_ready(1'b1),.mem_write(mw),.mem_addr(ma),.mem_wdata(md),.mem_strb(ms),
 .mem_done(done),.mem_rdata(mq),.mem_error(1'b0),
 .sd_init_req(init),.sd_host_req(hostread),.sd_host_lba(32'd100),
 .maintenance(1'b0),.sd_host_write(1'b0),.sd_host_wdata(8'd0),.sd_host_waddr(),
 .sd_ready(sr),.sd_busy(sb),.sd_done(sd),.sd_error(se),.sdhc(sh),.sd_data(sdata),.sd_valid(sv),
 .sd_cs_n(cs),.sd_sck(sck),.sd_mosi(mosi),.sd_miso(1'b1),
 .pause_request(pause),.cache_fault(fault),.hits(hits),.misses(misses));
 reg pending=0;integer delay=0;reg [20:0]addr;reg write_q;reg [31:0]data_q;
 always @(posedge clk)begin
   done<=0;
   if(mv)begin
     if(pending)$fatal(1,"overlapping backend requests");
     pending<=1;addr<=ma;write_q<=mw;data_q<=md;delay<=2;
   end
   if(pending)begin
     if(delay!=0)delay<=delay-1;
     else begin
       pending<=0;done<=1;
       if(addr>=21'h1c0000)begin
         case(addr-21'h1c0000)
           0:mq<=map0;1:mq<=map1;32:mq<=map32;65535:mq<=mapmax;
           default:mq<=0;
         endcase
         if(write_q)$fatal(1,"mapper must never write mapping");
       end else begin
         if(write_q)memory[addr[9:0]]<=data_q;
         mq<=memory[addr[9:0]];
       end
     end
   end
 end
 task access(input bit isrom,input [24:0]address,input [31:0]expected,input bit expect_error);
 begin
   @(negedge clk);rom=isrom;ra=address;a=address[22:2];v=1;
   do @(posedge clk);while(!ready);
   @(negedge clk);v=0;
   wait(rv);#1;if(error!==expect_error||(!error&&q!==expected))
     $fatal(1,"read %h got %h error %b expected %h error %b",address,q,error,expected,expect_error);
   checks=checks+1;@(negedge clk);repeat(3)@(negedge clk);
 end endtask
 initial begin
   memory[0]=32'h12345678;repeat(4)@(negedge clk);rst=0;
   access(0,0,32'h12345678,0);
   init=1;@(negedge clk);init=0;wait(sd);@(negedge clk);
   paged=1;run=1;repeat(40)@(negedge clk);
   access(1,0,32'h67666564,0); // sector100 byte0..3
   access(1,4,32'h6b6a6968,0); // hit, no SD
   access(1,512,32'h68676665,0);
   access(1,16384,32'hcbcac9c8,0); // same line as sector0, evicts
   access(1,0,32'h67666564,0); // reload evicted sector
   access(1,25'h1fffffc,32'h2b2a2928,0); // final32MiB word, sector300 bytes508..511
   map1=0;access(1,512,32'h68676665,0); // remains a hit
   map32=0;access(1,16384,0,1); // invalid mapping rejected
   if(fault)$fatal(1,"unexpected fatal cache error");
   if(dut.card.reads!=5)$fatal(1,"wrong SD reads %d",dut.card.reads);
   $display("GBA_PAGED_STORAGE_PASS checks=%d hits=%d misses=%d",checks,hits,misses);$finish;
 end
 initial begin #10000000;$fatal(1,"timeout state %d cache %d",dut.state,dut.cache.state);end
endmodule
// Deterministic asynchronous-latency service, byte stream without backpressure.
module sd_spi #(parameter SLOW_HALF=1,FAST_HALF=1,FAST_LOW=FAST_HALF,MULTI_READ=0)(
 input wire clk,rst,init_req,rd_req,wr_req,input wire [31:0]lba,
 output wire sd_cs_n,sd_sck,sd_mosi,input wire sd_miso,
 output reg ready=0,busy=0,done=0,err=0,output wire [7:0]err_code,output wire sdhc,
 output reg [7:0]rd_data=0,output reg rd_valid=0,output wire [8:0]wr_addr,input wire [7:0]wr_data,
 input wire [7:0]rd_blocks,input wire rd_next,output wire rd_block_done);
 assign rd_block_done=done;
 reg [9:0]index=0;reg [31:0]base=0;integer delay=0,reads=0;
 assign sd_cs_n=1;assign sd_sck=0;assign sd_mosi=1;assign err_code=0;assign sdhc=1;assign wr_addr=0;
 always @(posedge clk)begin
   done<=0;rd_valid<=0;
   if(wr_req)$fatal(1,"SD WRITE FORBIDDEN");
   if(rst)begin ready<=0;busy<=0;end
   else if(init_req)begin ready<=1;done<=1;end
   else if(rd_req)begin
     if(!ready||busy)$fatal(1,"card not ready");
     reads<=reads+1;ready<=0;busy<=1;base<=lba;delay<=25;index<=0;
   end else if(busy)begin
     if(delay!=0)delay<=delay-1;
     else if(index<512)begin rd_valid<=1;rd_data<=base+index;index<=index+1;end
     else begin done<=1;ready<=1;busy<=0;end
   end
 end
endmodule
