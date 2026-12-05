`timescale 1ns/1ps
module tb_snes_loader;
 reg clk=0,rst=1,loading=0,strobe=0;reg [7:0] data=0;
 always #5 clk=~clk;
 wire done,fail,copier,pal;wire [23:0] count,rom_mask,ram_mask;wire [7:0] rom_type;
 snes_loader dut(.*);
 task automatic check(input integer hi,header,chip,badmap);
   integer total,base;begin
     total=(hi?65536:32768)+header*512;base=(hi?'hffc0:'h7fc0)+header*512;
     @(negedge clk);loading=1;@(negedge clk);
     for(integer i=0;i<total;i=i+1)begin
       strobe=1;data=0;
       case(i-base)
         21:data=badmap?'h25:'h20+hi;
         22:data=chip;
         23:data=hi?6:5;
         24:data=1;
         25:data=hi?2:1;
         28:data='hcb;29:data='hed;30:data='h34;31:data='h12;61:data='h80;
       endcase
       @(negedge clk);
     end
     strobe=0;loading=0;repeat(2)@(negedge clk);
     if(!done || fail!=(chip>2||badmap))$fatal(1,"acceptance hi=%d header=%d chip=%d map=%d",hi,header,chip,badmap);
     if(!fail && (copier!=header || rom_type!=hi || pal!=hi ||
       rom_mask!=(hi?65535:32767) || ram_mask!=2047))$fatal(1,"metadata mismatch");
   end
 endtask
 initial begin
   repeat(2)@(negedge clk);rst=0;
   check(0,0,0,0);check(0,1,2,0);check(1,0,1,0);check(1,1,2,0);
   check(0,0,3,0);check(1,0,0,1);
   $display("SNES_LOADER_PASS: LoROM/HiROM/copier/PAL/unsupported-chip/map checks");$finish;
 end
endmodule
