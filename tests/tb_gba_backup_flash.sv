module tb_gba_backup_flash;
 reg clk=0;always #7.5 clk=~clk;reg rst=1,reset_cart=0;reg [2:0]kind=2;
 reg v=0,w=0;wire ready,rv,err;reg [20:0]a=0;reg [31:0]d=0;reg [3:0]be=1;wire [31:0]q;
 wire mv,mw;wire [20:0]ma;wire [31:0]md;wire [3:0]mb;reg done=0;reg [31:0]mq=0;
 reg [31:0]mem[0:32767];integer checks=0;
 gba_backup_flash dut(.clk(clk),.rst(rst),.reset_cart(reset_cart),.bypass(1'b0),.dirty_clear(1'b0),.backup_type(kind),
 .req_valid(v),.req_ready(ready),.req_write(w),.req_addr(a),.req_wdata(d),.req_strb(be),
 .rsp_valid(rv),.rsp_rdata(q),.rsp_error(err),.mem_valid(mv),.mem_ready(1'b1),
 .mem_write(mw),.mem_addr(ma),.mem_wdata(md),.mem_strb(mb),.mem_done(done),.mem_rdata(mq),.mem_error(1'b0));
 always @(posedge clk)begin
   done<=mv;if(mv)begin
     mq<=mem[ma[14:0]];
     if(mw)for(integer i=0;i<4;i=i+1)if(mb[i])mem[ma[14:0]][8*i+:8]<=md[8*i+:8];
   end
 end
 task access(input bit write,input [15:0]addr,input [7:0]value);begin
   @(negedge clk);wait(ready);v=1;w=write;a=21'h1f0000+addr[15:2];be=1<<addr[1:0];d=32'(value)<<(8*addr[1:0]);
   @(negedge clk);v=0;wait(rv);@(negedge clk);if(err)$fatal(1,"unexpected error");
 end endtask
 task cmd(input [7:0]c);begin access(1,16'h5555,8'haa);access(1,16'h2aaa,8'h55);access(1,16'h5555,c);end endtask
 task check_byte(input [15:0]addr,input [7:0]expected);reg [7:0]actual;begin
   access(0,addr,0);actual=q>>(addr[1:0]*8);
   if(actual!==expected)$fatal(1,"read %h=%h expected %h",addr,actual,expected);checks=checks+1;
 end endtask
 initial begin
   for(integer i=0;i<32768;i=i+1)mem[i]='1;repeat(4)@(negedge clk);rst=0;
   cmd(8'h90);check_byte(0,8'h62);check_byte(1,8'h13);access(1,0,8'hf0);check_byte(0,8'hff);
   cmd(8'ha0);access(1,16'h1235,8'h5a);check_byte(16'h1235,8'h5a);check_byte(16'h1234,8'hff);
   cmd(8'ha0);access(1,16'h1235,8'hf0);check_byte(16'h1235,8'h50);
   cmd(8'hb0);access(1,0,1);check_byte(16'h1235,8'hff);
   cmd(8'ha0);access(1,16'h1235,8'h24);check_byte(16'h1235,8'h24);
   cmd(8'hb0);access(1,0,0);check_byte(16'h1235,8'h50);
   cmd(8'h80);access(1,16'h5555,8'haa);access(1,16'h2aaa,8'h55);access(1,16'h1000,8'h30);check_byte(16'h1235,8'hff);
   cmd(8'hb0);access(1,0,1);check_byte(16'h1235,8'h24);
   cmd(8'h80);cmd(8'h10);check_byte(16'h1235,8'hff);
   kind=1;cmd(8'h90);check_byte(0,8'h32);check_byte(1,8'h1b);
   reset_cart=1;repeat(3)@(negedge clk);reset_cart=0;check_byte(0,8'hff);
   $display("GBA_BACKUP_FLASH_PASS checks=%0d",checks);$finish;
 end
 initial begin #3000000;$fatal(1,"timeout");end
endmodule
