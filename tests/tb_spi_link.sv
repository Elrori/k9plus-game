`timescale 1ns/1ps
module tb_spi_link;
 reg link_clk=0,sys_clk=0,rst=1,sck=0,mosi=0,cs=1;
 always #7.5 link_clk=~link_clk;
 always #23.27 sys_clk=~sys_clk;
 wire miso,ready;wire[9:0]rd;wire empty,room;
 reg pop=0,wr=0,commit=0,busy=0;reg[7:0]din=0;
 k9_spi_link dut(.link_clk,.sys_clk,.sys_rst(rst),.spi_sck(sck),.spi_mosi(mosi),
 .spi_cs_n(cs),.spi_miso(miso),.spi_ready(ready),.rx_dout(rd),.rx_empty(empty),
 .rx_rd_en(pop),.tx_din(din),.tx_wr_en(wr),.tx_commit(commit),.tx_room(room),.command_busy(busy),.link_activity());
 byte tx[0:2047],rx[0:2047];integer accepted=0,count=0,want=16;bit respond=0;
 function automatic[15:0]crc(input[15:0]c,input[7:0]b);
 reg[15:0]v;begin v=c^{b,8'b0};for(int i=0;i<8;i++)v=v[15]?(v<<1)^16'h1021:v<<1;return v;end endfunction
 task packet(input integer kind,seq,n);
 reg[15:0]c;begin
 tx[0]="K";tx[1]="9";tx[2]="S";tx[3]="1";tx[4]=kind;tx[5]=0;
 tx[6]=seq;tx[7]=seq>>8;tx[8]=n;tx[9]=n>>8;
 for(int i=0;i<n;i++)tx[i+10]=i^8'hb6;
 c=16'hffff;for(int i=0;i<n+10;i++)c=crc(c,tx[i]);tx[n+10]=c;tx[n+11]=c>>8;
 end endtask
 task transfer(input integer n);
 begin cs=0;#250;
 for(int i=0;i<n;i++)begin
 for(int b=7;b>=0;b--)begin mosi=tx[i][b];#62.5;sck=1;rx[i][b]=miso;#62.5;sck=0;end
 end #100;cs=1;#500;end endtask
 task poll(input integer n);begin for(int i=0;i<n;i++)tx[i]=0;transfer(n);end endtask
 task check_frame(input integer n);
 reg[15:0]c;begin c=16'hffff;for(int i=0;i<n+10;i++)c=crc(c,rx[i]);
 if(rx[0]!="K"||rx[1]!="9"||rx[2]!="S"||rx[3]!="1"||rx[n+10]!==c[7:0]||rx[n+11]!==c[15:8])$fatal(1,"MISO frame/CRC n=%d",n);
 end endtask
 task put(input[7:0]v);begin @(negedge sys_clk);wr=1;din=v;end endtask
 initial forever begin
 @(negedge sys_clk);pop=0;
 if(!empty) begin
 busy=1;pop=1;
 if(rd[9:8]==0)begin
 if(rd[7:0]!==8'(count^8'hb6))$fatal(1,"payload %d got %h",count,rd);
 count=count+1;
 end else begin
 if(count!=want)$fatal(1,"length got %d expected %d",count,want);
 count=0;accepted=accepted+1;
 @(negedge sys_clk);pop=0;
 if(respond)begin
 put(1036&255);put(1036>>8);
 for(int i=0;i<1036;i++)put(i^8'h7c);
 @(negedge sys_clk);wr=0;commit=1;
 @(negedge sys_clk);commit=0;
 end
 repeat(4)@(negedge sys_clk);busy=0;
 end
 end
 end
 initial begin
 #1000;rst=0;#2000;
 poll(12);check_frame(0);if(!rx[5][0])$fatal(1,"not ready");
 // CRC failure, short frame, trailing bytes: no publication.
 packet(1,1,16);tx[20]^=1;transfer(28);#2000;if(accepted)$fatal;
 packet(1,1,16);transfer(27);#2000;if(accepted)$fatal;
 packet(1,1,16);transfer(29);#2000;if(accepted)$fatal;
 packet(1,1,16);transfer(28);#10000;if(accepted!=1)$fatal(1,"first accept %d",accepted);
 packet(1,1,16);transfer(28);#10000;if(accepted!=1)$fatal(1,"duplicate executed");
 want=1472;respond=1;packet(1,65535,1472);transfer(1484);#500000;
 if(accepted!=2)$fatal(1,"maximum request");
 poll(12);if(!rx[5][1]||{rx[9],rx[8]}!=1036)$fatal(1,"reply missing");
 poll(517); // deliberately interrupted read
 poll(1048);check_frame(1036);
 for(int i=0;i<1036;i++)if(rx[i+10]!==8'(i^8'h7c))$fatal(1,"reply byte %d",i);
 poll(1048);check_frame(1036); // repeat intact, still not consumed
 packet(3,3,0);transfer(12);if(ready)$fatal(1,"wrong seq ACK");
 packet(3,65535,0);tx[10]^=1;transfer(12);if(ready)$fatal(1,"bad CRC ACK");
 packet(3,65535,0);transfer(12);#2000;if(!ready)$fatal(1,"ACK did not release");
 want=16;respond=0;packet(1,0,16);transfer(28);#10000;
 if(accepted!=3)$fatal(1,"sequence wrap");
 $display("K9_SPI_LINK_PASS: CRC/truncation/duplicate/max request/max reply/re-read/ACK/wrap");$finish;
 end
 initial begin #20000000;$fatal(1,"timeout");end
endmodule
