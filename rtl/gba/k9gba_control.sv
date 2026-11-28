// Experimental volatile-only GBA loader/debug protocol. No SD/Flash writes.
module k9gba_control #(parameter [31:0] BUILD_ID=0)(
 input wire clk,rst,input wire [9:0] rx_dout,input wire rx_empty,
 output wire rx_rd_en,output logic [7:0] tx_din,output logic tx_wr_en,
 input wire tx_room,output logic tx_commit,
 output logic run,output logic [11:0] joy,output logic [2:0] backup_type=0,
 output wire host_valid,input wire host_ready,output logic host_write,
 output logic [20:0] host_addr,output logic [31:0] host_wdata,
 output logic [3:0] host_strb,input wire host_done,input wire [31:0] host_rdata,
 input wire mem_busy,fault,input wire [31:0] transactions,
 input wire [27:0] pc,input wire [31:0] frames,pixels,
 input wire [15:0] fb_data,input wire fb_valid,output logic fb_request,output logic [15:0] fb_addr,
 output logic ps_en,ps_incdec,input wire ps_done,
 output logic paged=0,output logic [25:0]rom_size=0,
 output logic [31:0]data_first=0,data_end=0,
 output logic sd_init_req=0,sd_host_req=0,output logic [31:0]sd_host_lba=0,
 input wire sd_ready,sd_busy,sd_done,sd_error,sdhc,sd_valid,input wire [7:0]sd_data,
 input wire [31:0]cache_hits,cache_misses,input wire cache_paused
);
 localparam RX=0,EXEC=1,READ0=2,READ1=3,BYTE=4,MEM=5,WAITMEM=6,
   REPLY=7,LEN1=8,HEADER=9,BODY=10,COMMIT=11,READMEM=12,WAITREAD=13,
   SCREEN=14,SCREENWAIT=15,PHASE=16,STORE=17,BODYWAIT=18,SCREENHIGH=19,INITRAM=20,WAITINIT=21,
   SDINIT=22,SDREAD=23;
 logic [4:0] state=RX;
 (* ram_style="block" *) logic [7:0] packet[0:2047];
 (* ram_style="block" *) logic [7:0] body[0:2047];
 logic [7:0] hdr[0:15];
 logic [10:0] plen=0,ptr=0,count=0,rlen=0,idx=0,payload_len=0;
 logic [31:0] response_arg=0,store_word=0;
 logic [10:0] store_addr=0;logic [1:0] store_lane=0;
 logic [4:0] after_store=RX;logic [1:0] reply_kind=0;
 logic [7:0] body_q;logic [15:0] screen_word;
 logic [31:0] snap_pc,snap_frames,snap_pixels,snap_tx;
 logic [7:0] rd,result=0;logic [31:0] offset=0,total=0;
 logic [1:0] byte_lane=0;logic [31:0] word_buf=0;
 logic [31:0] arg0,arg1;
 always @* begin
   arg0={hdr[11],hdr[10],hdr[9],hdr[8]};arg1={hdr[15],hdr[14],hdr[13],hdr[12]};
 end
 logic [25:0] second=0;logic [31:0] uptime=0;logic [25:0] pad_age=0;
 logic [15:0] good=0,bad=0;logic [15:0] phase=0,steps=0;
 logic phase_pending=0;
 assign rx_rd_en=state==RX&&!rx_empty;
 assign host_valid=state==MEM||state==READMEM||state==INITRAM;
 always @(posedge clk)begin rd<=packet[ptr];body_q<=body[idx];end
 task reply(input [7:0] code,input [10:0] n);
   begin result<=code;rlen<=n;idx<=0;state<=REPLY;end
 endtask
 function automatic [7:0] status_byte(input [10:0] a);
 begin
   status_byte=0;
   case(a)
     0:status_byte=1;1:status_byte=run?2:1;8,9:status_byte=255;
     11:status_byte=run?1:0;12:status_byte="4";13:status_byte="G";14:status_byte="B";15:status_byte="A";
     16:status_byte={7'd0,sd_ready};17:status_byte={7'd0,sdhc};
     20:status_byte=phase[7:0];21:status_byte=phase[15:8];
     22:status_byte=joy[7:0];23:status_byte={4'd0,joy[11:8]};
     26:status_byte=good[7:0];27:status_byte=good[15:8];28:status_byte=bad[7:0];29:status_byte=bad[15:8];
     30,31,32,33:status_byte=BUILD_ID>>((a-30)*8);
     34,35,36,37:status_byte=uptime>>((a-34)*8);
     38:status_byte={6'd0,mem_busy,!run};
     48,49,50,51:status_byte=snap_pc>>((a-48)*8);
     52,53,54,55:status_byte=snap_frames>>((a-52)*8);
     56,57,58,59:status_byte=snap_pixels>>((a-56)*8);
     60,61,62,63:status_byte=snap_tx>>((a-60)*8);
     64,65,66,67:status_byte=offset>>((a-64)*8);
     68:status_byte={7'd0,fault};
     69:status_byte={7'd0,paged};70:status_byte={7'd0,cache_paused};71:status_byte=1;
     72,73,74,75:status_byte=cache_hits>>((a-72)*8);
     76,77,78,79:status_byte=cache_misses>>((a-76)*8);
     80,81,82,83:status_byte=rom_size>>((a-80)*8);
   endcase
 end
 endfunction
 always @(posedge clk) begin
   tx_wr_en<=0;tx_commit<=0;ps_en<=0;fb_request<=0;sd_init_req<=0;sd_host_req<=0;
   if(second==66_666_666) begin second<=0;uptime<=uptime+1;end else second<=second+1;
   if(pad_age==33_333_333) joy<=0;else pad_age<=pad_age+1;
   if(rst) begin state<=RX;plen<=0;run<=0;joy<=0;offset<=0;good<=0;bad<=0;end
   else case(state)
     RX:if(!rx_empty) begin
       if(rx_dout[9:8]==0) begin
         packet[plen]<=rx_dout[7:0];if(plen<16)hdr[plen]<=rx_dout[7:0];
         if(plen<2047)plen<=plen+1;
       end else begin
         plen<=0;payload_len<=plen-16;
         if(rx_dout[9:8]==1&&plen>=16)begin good<=good+1;state<=EXEC;end
         else bad<=bad+1;
       end
     end
     EXEC:begin
       reply_kind<=0;response_arg<=0;
       if({hdr[0],hdr[1],hdr[2]}!="K9G")state<=RX;
       else case(hdr[3])
         1,112:begin
           reply_kind<=1;snap_pc<={4'd0,pc};snap_frames<=frames;
           snap_pixels<=pixels;snap_tx<=transactions;
           reply(0,hdr[3]==112?128:48);
         end
         2:begin joy<=arg0[11:0];pad_age<=0;state<=RX;end
         32:begin
           if(arg0==0||arg0>32'h780000||mem_busy||arg1>4)reply(2,0);
           else begin run<=0;offset<=0;total<=arg0;rom_size<=arg0[25:0];paged<=0;backup_type<=arg1[2:0];
             host_addr<=21'h1e0000;host_write<=1;host_wdata<=0;host_strb<=15;state<=INITRAM;end
         end
         33:begin
           response_arg<=offset;
           if(run||arg0!=offset||arg1==0||arg1>1456||arg0+arg1>total||arg1!=payload_len||arg0[1:0]!=0)reply(1,4);
           else begin ptr<=16;count<=arg1[10:0];byte_lane<=0;word_buf<=0;state<=READ0;end
         end
         34:begin
           if(offset!=total||fault||(paged&&(!sd_ready||data_first==0||data_end<=data_first)))reply(1,0);
           else begin run<=1;response_arg<=1;reply(0,8);end
         end
         48:begin run<=!arg0[0];reply(0,0);end
         50:begin run<=0;reply(0,0);end
         16:begin
           if(run||sd_busy)reply(2,0);
           else begin sd_init_req<=1;state<=SDINIT;end
         end
         17:begin
           if(run||!sd_ready||sd_busy)reply(2,0);
           else begin sd_host_lba<=arg0;sd_host_req<=1;idx<=4;response_arg<=arg0;reply_kind<=2;state<=SDREAD;end
         end
         115:begin
           if(run||arg0<192||arg0>32'h2000000||arg0[1:0]!=0||arg1>4||!sd_ready||sd_busy)reply(2,0);
           else begin paged<=1;rom_size<=arg0[25:0];offset<=0;
             total<=((arg0+511)>>9)<<2;backup_type<=arg1[2:0];data_first<=0;data_end<=0;
             host_addr<=21'h1e0000;host_write<=1;host_wdata<=0;host_strb<=15;state<=INITRAM;
           end
         end
         116:begin
           if(run||!paged||arg0==0||arg1<=arg0)reply(2,0);
           else begin data_first<=arg0;data_end<=arg1;reply(0,0);end
         end
         81:begin
           if(run)reply(2,0);
           else begin steps<=arg0[15]? -arg0[15:0]:arg0[15:0];
             ps_incdec<=!arg0[15];phase_pending<=0;state<=PHASE;end
         end
         82:begin
           if(run||arg1==0||arg1>1024||arg0>32'h800000-arg1||arg0[1:0]!=0||arg1[1:0]!=0)reply(2,0);
           else begin host_addr<=arg0[22:2];host_write<=0;count<=arg1[10:0];idx<=4;
             response_arg<=arg0;reply_kind<=2;state<=READMEM;end
         end
         64:begin
           // GBA-specific screenshot: one RGB555 row, 240*2 bytes.
           if(arg0>=160)reply(2,0);
           else begin fb_addr<=arg0[7:0]*240;idx<=4;count<=480;
             response_arg<=arg0;reply_kind<=2;state<=SCREEN;end
         end
         default:reply(255,0);
       endcase
     end
     READ0:state<=READ1;
     READ1:state<=BYTE;
     BYTE:begin
       word_buf[byte_lane*8+:8]<=rd;ptr<=ptr+1;count<=count-1;
       if(byte_lane==3||count==1)begin
         host_addr<=(paged?21'h1c0000:21'd0)+offset[22:2];host_write<=1;
         host_wdata<=word_buf|(32'(rd)<<(byte_lane*8));
         host_strb<=(5'd1<<(byte_lane+1))-1;state<=MEM;
       end else begin byte_lane<=byte_lane+1;state<=READ0;end
     end
     MEM:if(host_ready)state<=WAITMEM;
     WAITMEM:if(host_done)begin
       offset<=offset+byte_lane+1;
       if(count==0)begin response_arg<=offset+byte_lane+1;reply(0,4);end
       else begin byte_lane<=0;word_buf<=0;state<=READ0;end
     end
     READMEM:if(host_ready)state<=WAITREAD;
     INITRAM:if(host_ready)state<=WAITINIT;
     WAITINIT:if(host_done)begin
       host_addr<=host_addr+1;
       if(host_addr==21'h1effff)host_wdata<=32'hffffffff;
       if(host_addr==21'h1f7fff)reply(0,0);else state<=INITRAM;
     end
     WAITREAD:if(host_done)begin
       store_word<=host_rdata;store_addr<=idx;store_lane<=0;
       idx<=idx+4;count<=count-4;host_addr<=host_addr+1;state<=STORE;
       if(count==4)begin rlen<=idx+4;result<=0;after_store<=REPLY;end else after_store<=READMEM;
     end
     STORE:begin
       body[store_addr]<=store_word[7:0];store_addr<=store_addr+1;
       store_word<=store_word>>8;store_lane<=store_lane+1;
       if(store_lane==3)begin state<=after_store;if(after_store==REPLY)idx<=0;end
     end
     SCREEN:begin fb_request<=1;state<=SCREENWAIT;end
     SCREENWAIT:if(fb_valid)begin
       body[idx]<=fb_data[7:0];screen_word<=fb_data;idx<=idx+1;state<=SCREENHIGH;
     end
     SCREENHIGH:begin
       body[idx]<=screen_word[15:8];idx<=idx+1;fb_addr<=fb_addr+1;count<=count-2;
       if(count==2)reply(0,484);else state<=SCREEN;
     end
     SDINIT:if(sd_done)begin reply_kind<=1;reply(sd_error?2:0,48);end
     SDREAD:begin
       if(sd_valid&&idx<516)begin body[idx]<=sd_data;idx<=idx+1;end
       if(sd_done)begin
         if(sd_error||idx!=516)reply(2,0);else reply(0,516);
       end
     end
     PHASE:begin
       if(steps==0&&!phase_pending)begin response_arg<={16'd0,phase};reply(0,2);end
       else if(!phase_pending)begin ps_en<=1;phase_pending<=1;end
       else if(ps_done)begin phase_pending<=0;steps<=steps-1;phase<=ps_incdec?phase+1:phase-1;end
     end
     REPLY:if(tx_room)begin tx_din<=8'(rlen+8);tx_wr_en<=1;state<=LEN1;end
     LEN1:begin tx_din<=8'((rlen+8)>>8);tx_wr_en<=1;state<=HEADER;idx<=0;end
     HEADER:begin
       tx_wr_en<=1;
       case(idx)
         0:tx_din<=75;1:tx_din<=57;2:tx_din<=71;3:tx_din<=hdr[3]|128;
         4:tx_din<=hdr[4];5:tx_din<=hdr[5];6:tx_din<=result;7:tx_din<=0;
       endcase
       idx<=idx+1;if(idx==7)begin idx<=0;state<=rlen==0?COMMIT:BODYWAIT;end
     end
     BODYWAIT:state<=BODY;
     BODY:if(tx_room)begin
       if(reply_kind==1)tx_din<=status_byte(idx);
       else if(idx<4)tx_din<=response_arg>>(idx[1:0]*8);
       else if(reply_kind==2)tx_din<=body_q;else tx_din<=0;
       tx_wr_en<=1;idx<=idx+1;state<=idx==rlen-1?COMMIT:BODYWAIT;
     end
     COMMIT:begin tx_commit<=1;state<=RX;end
     default:state<=RX;
   endcase
 end
endmodule
