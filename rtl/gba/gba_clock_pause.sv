// Both emulated clocks stop; memory/bridge/HDMI/Ethernet/SD stay ungated.
module gba_clock_pause(
 input wire mclk,fclk,run,pause_request,
 output wire core_mclk,core_fclk,output wire paused
);
 (* ASYNC_REG="TRUE" *)reg [1:0] request_sync=0;
 reg enable=1;
 always @(posedge mclk)request_sync<={request_sync[0],pause_request&&run};
 // fclk=3*mclk, with common falling edge. CE settles during low phase.
 always @(negedge mclk)enable<=!run||!request_sync[1];
 BUFGCE main_gate(.I(mclk),.CE(enable),.O(core_mclk));
 BUFGCE fast_gate(.I(fclk),.CE(enable),.O(core_fclk));
 assign paused=!enable;
endmodule
