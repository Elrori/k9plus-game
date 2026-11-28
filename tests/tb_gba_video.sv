module tb_gba_video;
 reg clk=0,pclk=0,sys=0;always #10 clk=~clk;always #6.7 pclk=~pclk;always #7.5 sys=~sys;
 reg we=0,req=0;reg [7:0]x=0,y=0;reg [17:0]pixel=0;reg [15:0]addr=0;
 wire valid;wire [15:0]data;integer checks=0;
 gba_video dut(.clk(clk),.we(we),.x(x),.y(y),.pixel(pixel),.sample_l(16'd0),.sample_r(16'd0),
 .running(1'b1),.clk_pixel(pclk),.clk_pixel5(pclk),.sys_clk(sys),.debug_req(req),.debug_addr(addr),
 .menu_on(1'b0),.text_addr(11'd0),.text_we(1'b0),.text_wdata(8'd0),.text_rdata(),
 .debug_valid(valid),.debug_data(data),.tmds_clk_p(),.tmds_clk_n(),.tmds_d_p(),.tmds_d_n(),.frames(),.pixels());
 task put(input [7:0]xx,yy,input [14:0]color);begin
   @(negedge clk);x=xx;y=yy;pixel={color[14:10],1'b0,color[9:5],1'b0,color[4:0],1'b0};we=1;
   @(negedge clk);we=0;
 end endtask
 task get(input [15:0]a,input [14:0]expected);begin
   @(negedge sys);addr=a;req=1;@(negedge sys);req=0;wait(valid);
   if(data!=={1'b0,expected})$fatal(1,"framebuffer addr %d got %h expected %h",a,data,expected);
   @(negedge sys);checks=checks+1;
 end endtask
 initial begin
   put(0,0,15'h1234);put(239,127,15'h4321);put(0,128,15'h1ace);put(239,159,15'h7c1f);
   get(0,15'h1234);get(30719,15'h4321);get(30720,15'h1ace);get(38399,15'h7c1f);
   get(0,15'h1234);get(38399,15'h7c1f);
   $display("GBA_VIDEO_PASS checks=%d",checks);$finish;
 end
 initial begin #100000;$fatal(1,"video timeout");end
endmodule
// Only HDMI serialization is stubbed; both framebuffer banks use real XPM.
module hdmi #(parameter VIDEO_ID_CODE=4,DVI_OUTPUT=0,VIDEO_REFRESH_RATE=60.0,IT_CONTENT=1,
 AUDIO_RATE=48000,AUDIO_BIT_WIDTH=16,VENDOR_NAME=0,PRODUCT_DESCRIPTION=0,START_X=0,START_Y=0)(
 input clk_pixel_x5,clk_pixel,clk_audio,input [23:0]rgb,input reset,
 input [15:0]audio_sample_word[1:0],output [2:0]tmds,output tmds_clock,
 output [10:0]cx,frame_width,screen_width,output [9:0]cy,frame_height,screen_height);
 assign cx=160;assign cy=40;assign tmds=0;assign tmds_clock=0;
 assign frame_width=1650;assign frame_height=750;assign screen_width=1280;assign screen_height=720;
endmodule
module OBUFDS #(parameter IOSTANDARD="TMDS_33")(input I,output O,OB);assign O=I;assign OB=~I;endmodule
