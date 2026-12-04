// Both emulated clocks stop; memory/bridge/HDMI/Ethernet/SD stay ungated.
module gba_clock_pause #(
 parameter integer SOURCE_HZ=17_187_500, TARGET_HZ=0
)(
 input wire mclk,fclk,run,pause_request,
 output wire core_mclk,core_fclk,output wire paused,
 output reg request_paused=0
);
 (* ASYNC_REG="TRUE" *)reg [1:0] request_sync=0;
 reg enable=1;
 always @(posedge mclk)request_sync<={request_sync[0],pause_request&&run};
 // fclk=3*mclk, with common falling edge. CE settles during low phase.
 // A pacing gap suppresses one complete mclk / three-fclk group. The
 // ungated bridge must hold cpu_ready throughout it, just as for an SD
 // pause. It must NOT grant runtime maintenance or save access, however.
 always @(negedge mclk)request_paused<=run&&request_sync[1];
 generate if(TARGET_HZ>0 && TARGET_HZ<SOURCE_HZ)begin : pacing
   function automatic integer gcd(input integer a,input integer b);
     integer t;
     begin while(b!=0)begin t=a%b;a=b;b=t;end gcd=a;end
   endfunction
   localparam integer SCALE=gcd(SOURCE_HZ,TARGET_HZ);
   localparam integer DEN=SOURCE_HZ/SCALE, NUM=TARGET_HZ/SCALE;
   localparam integer DROP=DEN-NUM, WIDTH=$clog2(DEN);
   reg [WIDTH-1:0] phase=0;
   // Exact reduced rational accumulator: 4194304/4296875 at 17.1875MHz.
   // Gaps are spread 41/42 source cycles apart, not clustered per frame.
   // Freeze the phase during SD/menu pauses; never accrue catch-up debt.
   always @(negedge mclk)begin
     if(!run)begin phase<=0;enable<=1;end
     else if(request_sync[1])enable<=0;
     else if(phase>=DROP)begin phase<=phase-DROP;enable<=1;end
     else begin phase<=phase+NUM;enable<=0;end
   end
 end else begin : unpaced
   always @(negedge mclk)enable<=!run||!request_sync[1];
 end endgenerate
 BUFGCE main_gate(.I(mclk),.CE(enable),.O(core_mclk));
 BUFGCE fast_gate(.I(fclk),.CE(enable),.O(core_fclk));
 assign paused=!enable;
endmodule
