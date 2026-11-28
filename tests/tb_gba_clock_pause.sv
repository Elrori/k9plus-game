`timescale 1ns/1ps
module tb_gba_clock_pause;
 reg mclk=0,fclk=0,run=0,pause=0;always #30 mclk=~mclk;always #10 fclk=~fclk;
 wire cm,cf,paused;integer mc=0,fc=0,m0,f0,checks=0;
 gba_clock_pause dut(.mclk(mclk),.fclk(fclk),.run(run),.pause_request(pause),
 .core_mclk(cm),.core_fclk(cf),.paused(paused));
 always @(posedge cm)mc=mc+1;always @(posedge cf)fc=fc+1;
 time last_m=0,last_f=0;
 always @(cm)begin if(last_m!=0&&$time-last_m<30)$fatal(1,"runt mclk");last_m=$time;end
 always @(cf)begin if(last_f!=0&&$time-last_f<10)$fatal(1,"runt fclk");last_f=$time;end
 initial begin
   repeat(5)@(negedge mclk);run=1;
   for(integer i=1;i<14;i=i+1)begin
     #(i*7);pause=1;wait(paused);repeat(2)@(negedge mclk);m0=mc;f0=fc;
     repeat(10)@(negedge mclk);
     if(mc!=m0||fc!=f0)$fatal(1,"core clock ran while paused");
     pause=0;wait(!paused);repeat(3)@(negedge mclk);
     if(mc<=m0||fc<=f0)$fatal(1,"clock did not resume");checks=checks+1;
   end
   $display("GBA_CLOCK_PAUSE_PASS checks=%d",checks);$finish;
 end
 initial begin #100000;$fatal(1,"clock pause timeout");end
endmodule
