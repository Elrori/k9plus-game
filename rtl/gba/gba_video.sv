// Native RGB555 framebuffer, 4x integer scale, independent always-on HDMI.
module gba_video(
 input wire clk,input wire we,input wire [7:0] x,y,input wire [17:0] pixel,
 input wire [15:0] sample_l,sample_r,input wire running,
 input wire clk_pixel,clk_pixel5,
 input wire sys_clk,input wire debug_req,input wire [15:0] debug_addr,
 input wire menu_on,input wire [10:0]text_addr,input wire text_we,input wire [7:0]text_wdata,
 output logic [7:0]text_rdata,
 output logic debug_valid=0,output logic [15:0] debug_data,
 output wire tmds_clk_p,tmds_clk_n,output wire [2:0] tmds_d_p,tmds_d_n,
 output logic [31:0] frames=0,pixels=0
);
 // Split at line 128 to avoid XPM rounding 38,400 words to 65,536.
 // Both banks remain true dual-port so HDMI and debug share no clock.
 wire [14:0] wa=y[6:0]*240+x;
 logic debug_toggle=0,debug_response=0,debug_seen=0;
 (* ASYNC_REG="TRUE" *)logic [1:0] debug_sync=0,response_sync=0;
 logic [1:0] debug_state=0;logic [15:0] debug_result;
 logic [15:0] debug_addr_latched=0;
 wire debug_capture=debug_state==1;
 wire fb_we=we&&x<240&&y<160&&!debug_capture;
 wire debug_high=debug_addr_latched>=16'd30720;
 wire [15:0] debug_local=debug_high?debug_addr_latched-16'd30720:debug_addr_latched;
 wire [15:0] fb_debug_lo,fb_debug_hi;
 wire [15:0] fb_debug=debug_high?fb_debug_hi:fb_debug_lo;
 always @(posedge sys_clk)begin
   response_sync<={response_sync[0],debug_response};debug_valid<=0;
   if(debug_req)debug_toggle<=!debug_toggle;
   if(response_sync[1]!=debug_seen)begin
     debug_seen<=response_sync[1];debug_data<=debug_result;debug_valid<=1;
   end
 end
 always @(posedge clk) begin
   debug_sync<={debug_sync[0],debug_toggle};
   case(debug_state)
     0:if(debug_sync[1]!=debug_response)begin
       debug_addr_latched<=debug_addr;debug_state<=1;
     end
     1:debug_state<=2;
     2:begin debug_result<=fb_debug;debug_state<=3;end
     3:begin debug_response<=debug_sync[1];debug_state<=0;end
   endcase
   if(fb_we)begin
     pixels<=pixels+1;
     if(x==239&&y==159)frames<=frames+1;
   end
 end
 wire [10:0] cx,fw;wire [9:0]cy,fh;
 wire active=cx>=160&&cx<1120&&cy>=40&&cy<680;
 wire [7:0] sx=(cx-160)>>2,sy=(cy-40)>>2;
 wire [14:0] ra=sy[6:0]*240+sx;
 wire [15:0] qlo,qhi;logic bank_q=0;
 wire [15:0] q=bank_q?qhi:qlo;logic active_q=0;logic [23:0] rgb=0;
 for(genvar bank=0;bank<2;bank=bank+1)begin:fb_bank
 localparam AW=bank==0?15:13;
 wire [15:0] douta,doutb;
 if(bank==0)begin
   assign fb_debug_lo=douta;assign qlo=doutb;
 end else begin
   assign fb_debug_hi=douta;assign qhi=doutb;
 end
 xpm_memory_tdpram #(
   .MEMORY_SIZE((bank==0?32768:8192)*16),.MEMORY_PRIMITIVE("block"),
   .CLOCKING_MODE("independent_clock"),.ADDR_WIDTH_A(AW),.ADDR_WIDTH_B(AW),
   .WRITE_DATA_WIDTH_A(16),.READ_DATA_WIDTH_A(16),.BYTE_WRITE_WIDTH_A(16),
   .WRITE_DATA_WIDTH_B(16),.READ_DATA_WIDTH_B(16),.BYTE_WRITE_WIDTH_B(16),
   .READ_LATENCY_A(1),.READ_LATENCY_B(1),
   .WRITE_MODE_A("read_first"),.WRITE_MODE_B("read_first")
 ) fb(.clka(clk),.clkb(clk_pixel),.ena(1'b1),.enb(1'b1),
   .rsta(1'b0),.rstb(1'b0),.regcea(1'b1),.regceb(1'b1),
   .wea(fb_we&&(y[7]==bank)),.web(1'b0),
   .addra(debug_capture?debug_local[AW-1:0]:wa[AW-1:0]),
   .addrb(active?ra[AW-1:0]:{AW{1'b0}}),.dina({1'b0,pixel[17:13],pixel[11:7],pixel[5:1]}),
   .dinb(16'd0),.douta(douta),.doutb(doutb),.sleep(1'b0),
   .injectsbiterra(1'b0),.injectdbiterra(1'b0),.injectsbiterrb(1'b0),.injectdbiterrb(1'b0));
 end
 (* ram_style="block" *)logic [7:0]text_mem[0:2047];
 initial for(integer n=0;n<2048;n=n+1)text_mem[n]=8'h20;
 always @(posedge sys_clk)begin
   if(text_we)text_mem[text_addr]<=text_wdata;
   text_rdata<=text_mem[text_addr];
 end
 (* rom_style="block" *)logic [7:0]font[0:1023];
`ifndef K9_FONT_MEM
`define K9_FONT_MEM "font8x8.mem"
`endif
 initial $readmemh(`K9_FONT_MEM,font);
 (* ASYNC_REG="TRUE" *)reg [1:0]menu_sync=0;
 reg tx_in=0;reg [1:0]tx_sub=0,ty_sub=0;reg [2:0]tx_fx=0,ty_fy=0;
 reg [5:0]tx_col=0;reg [4:0]ty_row=0;
 reg [7:0]t_char,t_font;reg [2:0]t_fx1,t_fx2;reg t_in1,t_in2,t_hl2;
 always @(posedge clk_pixel)begin
   menu_sync<={menu_sync[0],menu_on};
   if(cx==157)begin tx_in<=1;tx_sub<=0;tx_fx<=0;tx_col<=0;end
   else if(tx_in)begin
     if(tx_sub==2)begin tx_sub<=0;if(tx_fx==7)begin tx_fx<=0;tx_col<=tx_col+1;if(tx_col==39)tx_in<=0;end else tx_fx<=tx_fx+1;end
     else tx_sub<=tx_sub+1;
   end
   if(cx==fw-1)begin
     if(cy==fh-1)begin ty_sub<=0;ty_fy<=0;ty_row<=0;end
     else if(ty_sub==2)begin ty_sub<=0;if(ty_fy==7)begin ty_fy<=0;ty_row<=ty_row+1;end else ty_fy<=ty_fy+1;end
     else ty_sub<=ty_sub+1;
   end
   t_char<=text_mem[{ty_row,tx_col}];t_fx1<=tx_fx;t_in1<=tx_in;
   t_font<=font[{t_char[6:0],ty_fy}];t_hl2<=t_char[7];t_fx2<=t_fx1;t_in2<=t_in1;
 end
 always @(posedge clk_pixel)begin
   bank_q<=sy[7];
   active_q<=active;
   if(menu_sync[1])rgb<=t_in2?(t_font[t_fx2]?(t_hl2?24'h101010:24'he8e8e8):(t_hl2?24'hf0a020:24'h101c3c)):24'd0;
   else rgb<=active_q?{q[14:10],q[14:12],q[9:5],q[9:7],q[4:0],q[4:2]}:24'd0;
 end
 logic [9:0] ad=0;logic aclk=0;
 always @(posedge clk_pixel)if(ad==773)begin ad<=0;aclk<=!aclk;end else ad<=ad+1;
 (* ASYNC_REG="TRUE" *)logic [15:0] al0,al1,ar0,ar1;
 logic [15:0] audio[1:0];
 always @(posedge clk_pixel)begin
   al0<=running?sample_l:16'd0;al1<=al0;ar0<=running?sample_r:16'd0;ar1<=ar0;
   audio[0]<=al1;audio[1]<=ar1;
 end
 wire [2:0] tmds;wire tc;
 hdmi #(.VIDEO_ID_CODE(4),.DVI_OUTPUT(0),.VIDEO_REFRESH_RATE(60.0),
   .IT_CONTENT(1),.AUDIO_RATE(48000),.AUDIO_BIT_WIDTH(16),
   .VENDOR_NAME({"K9PLUS",16'd0}),.PRODUCT_DESCRIPTION({"K9+ GBA",72'd0}),
   .START_X(0),.START_Y(0)) hdmi_tx(
   .clk_pixel_x5(clk_pixel5),.clk_pixel(clk_pixel),.clk_audio(aclk),.rgb(rgb),
   .reset(1'b0),.audio_sample_word(audio),.tmds(tmds),.tmds_clock(tc),
   .cx(cx),.cy(cy),.frame_width(fw),.frame_height(fh),.screen_width(),.screen_height());
 OBUFDS #(.IOSTANDARD("TMDS_33")) obuf_clk(.I(tc),.O(tmds_clk_p),.OB(tmds_clk_n));
 for(genvar i=0;i<3;i=i+1)begin:g
   OBUFDS #(.IOSTANDARD("TMDS_33")) obuf_d(.I(tmds[i]),.O(tmds_d_p[i]),.OB(tmds_d_n[i]));
 end
endmodule
