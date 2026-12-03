`timescale 1ns/1ps
module tb_gba_clock_profile;
 reg ref25=0; always #20 ref25=~ref25;
 wire mclk,fclk,sysclk,locked,cm,cf,paused;
 reg run=0,pause=0; integer mc=0,fc=0; real last_m=0,last_f=0;
 k9_clocks #(.CORE_MULT(33.0),.CORE_DIV(1),.CORE_O0(16.0),.CORE_O1(12),.CORE_O3(48)) clocks(
 .clk_25m(ref25),.clk_nes(fclk),.clk_aux(mclk),.clk_sdram(sysclk),.nes_locked(locked),.ps_en(1'b0),.ps_incdec(1'b0));
 gba_clock_pause gate(.mclk(mclk),.fclk(fclk),.run(run),.pause_request(pause),.core_mclk(cm),.core_fclk(cf),.paused(paused));
 always @(posedge cm)mc++; always @(posedge cf)fc++;
 always @(cm) if(locked)begin
  if(last_m!=0 && $realtime-last_m<29.0)$fatal(1,"runt mclk");last_m=$realtime;
 end
 always @(cf) if(locked)begin
  if(last_f!=0 && $realtime-last_f<9.6)$fatal(1,"runt fclk");last_f=$realtime;
 end
 initial begin : test
  real start_m,start_s; integer m0,f0;
  wait(locked); repeat(20)@(negedge mclk);run=1;
  @(posedge mclk); start_m=$realtime;repeat(100)@(posedge mclk);
  if(($realtime-start_m)<5817 || ($realtime-start_m)>5820)$fatal(1,"mclk frequency");
  @(posedge sysclk); start_s=$realtime; repeat(100)@(posedge sysclk);
  if(($realtime-start_s)<1453 || ($realtime-start_s)>1456)$fatal(1,"sysclk frequency");
  for(integer i=1;i<20;i++)begin
   #(i*7);pause=1;wait(paused);repeat(3)@(negedge mclk);m0=mc;f0=fc;
   repeat(10)@(negedge mclk);if(mc!=m0||fc!=f0)$fatal(1,"clock ran while paused");
   pause=0;wait(!paused);repeat(3)@(negedge mclk);m0=mc;f0=fc;
   repeat(20)@(negedge mclk);#1;
   if(mc-m0!=20||fc-f0!=60)$fatal(1,"clock phase/ratio after resume");
  end
  $display("GBA_CLOCK_PROFILE_PASS mclk=825/48MHz fclk=3*mclk sysclk=825/12MHz");$finish;
 end
 initial begin #200000;$fatal(1,"timeout");end
endmodule
