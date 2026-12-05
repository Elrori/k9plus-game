`timescale 1ns/1ps
// Raw .sfc/.smc stream; optional 512-byte copier header retained in SDRAM.
module snes_loader(input clk,rst,loading,strobe,input [7:0] data,
 output reg done=0,fail=0, output reg [23:0] count=0,
 output reg [7:0] rom_type=0, output reg [23:0] rom_mask=0,ram_mask=0,
 output reg copier=0, output reg pal=0);
 reg loading_d=0;
 reg [7:0] h[0:255];
 integer best,score,bs,base;
 reg [15:0] sum,inv,vec;
 reg [23:0] size;
 always @(posedge clk) begin
  loading_d<=loading;
  if(rst || (loading&&!loading_d)) begin
   count<=0;done<=0;fail<=0;
   for(integer i=0;i<256;i=i+1)h[i]<=0;
  end else if(loading&&strobe)begin
   count<=count+1;
   if(count>=24'h007fc0&&count<24'h008000)h[count[5:0]]<=data;
   if(count>=24'h0081c0&&count<24'h008200)h[64+count[5:0]]<=data;
   if(count>=24'h00ffc0&&count<24'h010000)h[128+count[5:0]]<=data;
   if(count>=24'h0101c0&&count<24'h010200)h[192+count[5:0]]<=data;
  end else if(!loading&&loading_d)begin
   best=0;bs=-1;
   for(integer j=0;j<4;j=j+1)begin
    base=j*64;score=0;
    sum={h[base+31],h[base+30]};inv={h[base+29],h[base+28]};vec={h[base+61],h[base+60]};
    if((sum^inv)==16'hffff && sum!=0)score=score+8;
    if(vec>=16'h8000 && vec!=16'hffff)score=score+4;
    if(h[base+21]==(j<2?8'h20:8'h21)||h[base+21]==(j<2?8'h30:8'h31))score=score+4;
    if(count[9:0]==(j%2?512:0))score=score+2;else score=-100;
    if(score>bs)begin bs=score;best=j;end
   end
   base=best*64;copier<=best%2;pal<=h[base+25]>=2&&h[base+25]<=12;
   rom_type<={7'd0,(best>=2)};
   size=count-(best%2?512:0);
   rom_mask<=(24'd1024<<h[base+23][3:0])-1;
   ram_mask<=h[base+24][3:0]==0?0:(24'd1024<<h[base+24][3:0])-1;
   done<=1;
   // Enhancement-chip ROMs must not silently run as ordinary Lo/HiROM.
   fail<=bs<10 || size<32768 || size>4194304 || size[9:0]!=0 ||
         !(h[base+22]==0||h[base+22]==1||h[base+22]==2) ||
         !(h[base+21]==(best<2?8'h20:8'h21)||h[base+21]==(best<2?8'h30:8'h31)) ||
         h[base+23]<5 || h[base+23]>12 || h[base+24]>7;
  end
 end
endmodule
