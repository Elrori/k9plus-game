`timescale 1ns/1ps
// Actual generated serial EEPROM + mixed-width XPM, not a byte-array mock.
module tb_gba_eeprom;
 reg clk=0,rv_clk=0,rst=1,cs=1,model=1,valid=0,wr=0,din=0;
 always #30 clk=~clk;
 always #7.5 rv_clk=~rv_clk;
 reg [16:0]count=81;
 reg rv_wr=0;reg [12:0]rv_addr=0;reg [7:0]rv_wdata=0;
 wire ready,dout,written;wire [7:0]rv_rdata;
 integer checks=0,writes=0;
 gba_eeprom dut(.clk(clk),.rst(rst),.cs(cs),.model(model),.dma_eepromcount(count),
  .valid(valid),.write(wr),.ready(ready),.din(din),.dout(dout),
  .rv_clk(rv_clk),.rv_rd(1'b1),.rv_wr(rv_wr),.rv_addr(rv_addr),
  .rv_wdata(rv_wdata),.rv_rdata(rv_rdata),.written(written));
 always @(posedge clk)if(written)writes=writes+1;
 task sendbit(input bit value);begin
  @(negedge clk);valid=1;wr=1;din=value;
  @(negedge clk);valid=0;wr=0;
 end endtask
 task getbit(output bit value);begin
  @(negedge clk);valid=1;wr=0;
  @(negedge clk);value=dout;valid=0;
 end endtask
 task writeblock(input integer address,input integer width,input [63:0]value);
 integer i;begin
  count=width==6?73:81;repeat(3)@(negedge clk);
  sendbit(1);sendbit(0);
  for(i=width-1;i>=0;i=i-1)sendbit((address>>i)&1);
  for(i=63;i>=0;i=i-1)sendbit(value[i]);
  sendbit(0);repeat(3)@(negedge clk);checks=checks+1;
 end endtask
 task readblock(input integer address,input integer width,input [63:0]expected);
 integer i;bit sample;reg [63:0]value;begin
  count=width==6?9:17;repeat(3)@(negedge clk);
  sendbit(1);sendbit(1);
  for(i=width-1;i>=0;i=i-1)sendbit((address>>i)&1);
  sendbit(0);
  for(i=0;i<4;i=i+1)getbit(sample);
  for(i=63;i>=0;i=i-1)begin getbit(sample);value[i]=sample;end
  if(value!==expected)$fatal(1,"EEPROM serial address=%h actual=%h expected=%h",address,value,expected);
  checks=checks+1;
 end endtask
 initial begin
  repeat(5)@(negedge clk);rst=0;repeat(4)@(negedge clk);
  writeblock(0,14,64'h0123456789abcdef);
  writeblock(1023,14,64'hf0e1d2c3b4a59687);
  readblock(0,14,64'h0123456789abcdef);
  readblock(1023,14,64'hf0e1d2c3b4a59687);
  // Soft reset resets only protocol, never the battery RAM contents.
  rst=1;repeat(4)@(negedge clk);rst=0;repeat(4)@(negedge clk);
  readblock(1023,14,64'hf0e1d2c3b4a59687);
  // Always-on byte port must work while serial core clock is not accessing.
  @(negedge rv_clk);rv_addr=8191;rv_wdata=8'ha5;rv_wr=1;
  @(negedge rv_clk);rv_wr=0;repeat(3)@(negedge rv_clk);
  if(rv_rdata!==8'ha5)$fatal(1,"EEPROM maintenance byte write/read");checks=checks+1;
  writeblock(63,6,64'h55aa00ff12345678);
  readblock(63,6,64'h55aa00ff12345678);
  if(writes!=3)$fatal(1,"EEPROM completion pulses=%0d",writes);
  $display("GBA_EEPROM_SERIAL_PASS checks=%0d",checks);$finish;
 end
 initial begin #200000;$fatal(1,"EEPROM timeout");end
endmodule
