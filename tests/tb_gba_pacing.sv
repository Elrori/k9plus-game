`timescale 1ns/1ps
// UNISIM BUFGCEs: exact rational period, pulse widths, complete 1:3 groups,
// asynchronous SD/menu pauses, reset bypass, and no maintenance on rate gaps.
module tb_gba_pacing;
 reg mclk=0,fclk=0,run=0,pause=0;
 always #30 mclk=~mclk; always #10 fclk=~fclk;
 wire cm,cf,paused,request_paused;
 integer mc=0,fc=0,checks=0;
 time lm=0,lf=0;
 localparam integer DEN=4296875,NUM=4194304;
 gba_clock_pause #(.SOURCE_HZ(17187500),.TARGET_HZ(16777216)) dut(
   .mclk(mclk),.fclk(fclk),.run(run),.pause_request(pause),
   .core_mclk(cm),.core_fclk(cf),.paused(paused),.request_paused(request_paused));
 always @(posedge cm)mc++;
 always @(posedge cf)fc++;
 always @(cm)begin if(lm!=0 && $time-lm<30)$fatal(1,"runt mclk");lm=$time;end
 always @(cf)begin if(lf!=0 && $time-lf<10)$fatal(1,"runt fclk");lf=$time;end
 task automatic exact_period;
   integer m0,f0,pm,pf,dm,df,last_gap,gap;
   longint expected;
   begin
     m0=mc;f0=fc;pm=mc;pf=fc;last_gap=0;
     for(integer n=1;n<=DEN;n++)begin
       @(negedge mclk);#1;dm=mc-pm;df=fc-pf;pm=mc;pf=fc;
       if(df!=3*dm || dm<0 || dm>1)$fatal(1,"split clock group n=%0d m=%0d f=%0d",n,dm,df);
       if(request_paused)$fatal(1,"pacing incorrectly grants maintenance");
       expected=(longint'(n)*NUM)/DEN;
       if(mc-m0!=expected)$fatal(1,"rate discrepancy at n=%0d actual=%0d expected=%0d",n,mc-m0,expected);
       if(dm==0)begin
         if(last_gap!=0)begin gap=n-last_gap;if(gap!=41 && gap!=42)$fatal(1,"uneven gap %0d",gap);end
         last_gap=n;
       end
     end
     if(mc-m0!=NUM || fc-f0!=3*NUM)$fatal(1,"not exact 2^24 Hz rate");
     checks++;
   end
 endtask
 initial begin : test
   integer m0,f0,p0,pm,pf;
   #201;repeat(5)@(posedge mclk);run=1;@(negedge mclk);#1;
   exact_period();
   for(integer i=1;i<=24;i++)begin
     #(i*7);pause=1;wait(request_paused);@(negedge mclk);#1;
     m0=mc;f0=fc;p0=dut.pacing.phase;
     repeat(i+5)@(negedge mclk);#1;
     if(mc!=m0 || fc!=f0 || dut.pacing.phase!=p0)$fatal(1,"pause did not freeze clocks/phase");
     pause=0;wait(!request_paused);#1;pm=mc;pf=fc;
     repeat(100)begin
       @(negedge mclk);#1;
       if(fc-pf!=3*(mc-pm))$fatal(1,"ratio lost on resume");pm=mc;pf=fc;
     end
     checks++;
   end
   @(posedge mclk);run=0;repeat(5)@(negedge mclk);#1;m0=mc;f0=fc;
   repeat(100)@(negedge mclk);#1;
   if(mc-m0!=100 || fc-f0!=300 || request_paused)$fatal(1,"reset clocks gated");
   @(posedge mclk);run=1;@(negedge mclk);#1;
   exact_period();
   $display("GBA_PACING_PASS checks=%0d exact_cycles=%0d ratio=1:3 gap=41/42",checks,NUM);$finish;
 end
 initial begin #600000000;$fatal(1,"pacing timeout");end
endmodule
