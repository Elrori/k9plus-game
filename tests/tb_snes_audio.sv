`timescale 1ns/1ps
module tb_snes_audio;
reg clk=0,rst=0;always #23.272727 clk=~clk;
reg [15:0] sa=0;reg [7:0] sd=0;reg sw=1;
wire en,ce,ready;wire [15:0] addr,l,r;wire [7:0] wd,di;reg [7:0] q;
wire we,oe,cs;
reg [7:0] ram[0:65535];
DSP dut(.CLK(clk),.RST_N(rst),.ENABLE(1'b1),.PAL(1'b0),.SMP_EN(en),.SMP_CE(ce),
.SMP_A(sa),.SMP_DO(sd),.SMP_WE_N(sw),.SMP_DI(di),.RAM_A(addr),.RAM_Q(q),.RAM_D(wd),
.RAM_WE_N(we),.RAM_OE_N(oe),.RAM_CE_N(cs),.AUDIO_L(l),.AUDIO_R(r),.SND_RDY(ready),
.DBG_REG(8'd0),.DBG_DAT_IN(8'd0),.DBG_DAT_WR(1'b0),.DBG_DAT_OUT());
always @(posedge clk)begin q<=ram[addr];if(!cs&&!we)ram[addr]<=wd;end
task buswrite(input [15:0] a,input [7:0] d);
 @(negedge clk);sa=a;sd=d;sw=0;
 do @(posedge clk);while(!(ce&&en));
 @(negedge clk);sw=1;
endtask
task wr(input [7:0] a,input [7:0] d);
 buswrite('hf2,a);buswrite('hf3,d);
endtask
integer fd,n=0,bad=0,nonzero=0,peak=0,stage=0;
always @(negedge clk)if(ready)begin
 $fwrite(fd,"%0d %0d\n",$signed(l),$signed(r));
 n=n+1;if(n>30)begin
 if(stage<4 && l!==r)bad=bad+1;
 if((^{l,r})===1'bx)$fatal(1,"Unknown audio sample");
 if(stage==0 && $signed(l)>peak)peak=$signed(l);
 if(stage==0 && -$signed(l)>peak)peak=-$signed(l);
 if(l!=0)nonzero=nonzero+1;
 end
end
initial begin
 fd=$fopen("build/snes/audio_samples.txt","w");
 for(integer i=0;i<65536;i=i+1)ram[i]=0;
`ifndef AUDIO_NETLIST
 for(integer i=0;i<128;i=i+1)begin dut.REGRAM[i]=0;dut.BRR_BUF[i]=0;end
`endif
 // One looping filter-0 BRR block, alternating +7/-7 square wave.
 ram['h200]='h00;ram['h201]='h03;ram['h202]='h00;ram['h203]='h03;
 ram['h300]='hc3;
 for(integer i=1;i<=8;i=i+1)ram['h300+i]=(i<=4)?8'h77:8'h99;
 repeat(10)@(negedge clk);rst=1;
 for(integer i=0;i<128;i=i+1)wr(i,0);
 wr('h6c,'h20);wr('h5d,'h02);wr('h0c,'h7f);wr('h1c,'h7f);
 wr('h00,'h7f);wr('h01,'h7f);wr('h02,'h00);wr('h03,'h10);
 wr('h04,0);wr('h05,0);wr('h07,'h7f);wr('h4c,1);
 // Exercise all BRR predictor filters, then fractional pitch and stereo gain.
 #2000000;stage=1;ram['h300]='hc7;
 #750000;stage=2;ram['h300]='hcb;
 #750000;stage=3;ram['h300]='hcf;
 #750000;stage=4;wr('h01,'h40);wr('h02,'h65);wr('h03,'h07);
 #750000;$fclose(fd);
 $display("AUDIO samples=%0d unequal=%0d nonzero=%0d peak=%0d",n,bad,nonzero,peak);
 if(bad||nonzero<100||peak<27900||peak>28100)$fatal(1,"AUDIO_FAIL");
 $display("SNES_AUDIO_PASS");$finish;
end
endmodule
