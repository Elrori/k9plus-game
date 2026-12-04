// Native loader validates FAT and builds one LBA per ROM sector at 0x700000.
// Runtime misses are read-only; saves/host writes require paused maintenance.
module gba_paged_storage #(parameter CACHE_LINES=8192, SD_FAST_LOW=2, CACHE_WAYS=1)(
 input wire clk,rst,run,paged,
 input wire [25:0]rom_size,input wire [31:0]data_first,data_end,
 input wire req_valid,output wire req_ready,input wire req_write,req_rom,
 input wire [24:0]req_rom_addr,input wire [20:0]req_addr,
 input wire [31:0]req_wdata,input wire [3:0]req_strb,
 output wire rsp_valid,output wire [31:0]rsp_rdata,output wire rsp_error,
 output wire mem_valid,input wire mem_ready,output wire mem_write,
 output wire [20:0]mem_addr,output wire [31:0]mem_wdata,output wire [3:0]mem_strb,
 input wire mem_done,input wire [31:0]mem_rdata,input wire mem_error,
 input wire sd_init_req,sd_host_req,input wire [31:0]sd_host_lba,
 input wire maintenance,sd_host_write,input wire [7:0]sd_host_wdata,output wire [8:0]sd_host_waddr,
 input wire [7:0]sd_host_blocks,input wire sd_host_next,output wire sd_block_done,
 output wire sd_ready,sd_busy,sd_done,sd_error,sdhc,
 output wire [7:0]sd_data,output wire sd_valid,
 output wire sd_cs_n,sd_sck,sd_mosi,input wire sd_miso,
 output wire pause_request,output wire cache_fault,
 output wire [31:0]hits,misses,
 output reg [31:0]profile_map=0,profile_token=0,profile_transfer=0,profile_fill=0
);
 wire cv,cq,crv,cre,cmv,cmq,cmw,cmrv,cmre,csq,csr;
 wire [20:0]cma;wire [31:0]cmd,crd;wire [15:0]sector;
 wire paging=req_rom&&paged;
 reg [1:0]owner=0;reg memory_pending=0,direct_pending=0;
 wire map_ready,map_done;
 wire [1:0]chosen;
 assign req_ready=paging?cq:!memory_pending&&chosen==0&&mem_ready;
 assign cv=req_valid&&paging;
 always @(posedge clk)begin
   if(rst)direct_pending<=0;
   else begin
     if(req_valid&&req_ready&&!paging)direct_pending<=1;
     if(mem_done&&owner==0)direct_pending<=0;
   end
 end
 assign rsp_valid=crv||(mem_done&&owner==0&&direct_pending);
 assign rsp_rdata=crv?crd:mem_rdata;
 assign rsp_error=crv?cre:mem_error;
 wire sd_stream,sd_stream_done,sd_stream_error;
 gba_rom_cache #(.CACHE_LINES(CACHE_LINES),.WAYS(CACHE_WAYS)) cache(
   .clk(clk),.rst(rst||!run),.req_valid(cv),.req_ready(cq),
   .req_addr(req_rom_addr),.rom_size(rom_size),
   .rsp_valid(crv),.rsp_ready(1'b1),.rsp_rdata(crd),.rsp_error(cre),
   .invalidate(1'b0),.invalidate_ready(),.invalidate_done(),
   .busy(),.stall(),.faulted(cache_fault),.hit_count(hits),.miss_count(misses),
   .mem_req_valid(cmv),.mem_req_ready(cmq),.mem_req_write(cmw),
   .mem_req_addr(cma),.mem_req_wdata(cmd),.mem_rsp_valid(cmrv),
   .mem_rsp_rdata(mem_rdata),.mem_rsp_error(mem_error),
   .sd_req_valid(csq),.sd_req_ready(csr),.sd_req_sector(sector),
   .sd_rd_valid(sd_stream),.sd_rd_data(sd_data),
   .sd_done(sd_stream_done),.sd_error(sd_stream_error));
 // Release before the response traverses the always-on CPU bridge.
 reg missing=0;
 always @(posedge clk)begin
   if(rst||!run)missing<=0;
   else if(csq)missing<=1;
   else if(crv)missing<=0;
 end
 assign pause_request=missing;
 localparam IDLE=0,MAP_REQ=1,MAP_WAIT=2,CARD_REQ=3,CARD_WAIT=4,MAP_ERROR=5;
 reg [2:0]state=IDLE;reg [15:0]sector_q;reg [31:0]lba_q;
 reg card_read=0;wire card_done,card_error,card_valid,card_busy,card_ready;
 reg saw_data=0;
 always @(posedge clk)begin
   if(rst||!run)begin
     profile_map<=0;profile_token<=0;profile_transfer<=0;profile_fill<=0;saw_data<=0;
   end else begin
     if(state!=CARD_WAIT)saw_data<=0;
     else if(card_valid)saw_data<=1;
     if(missing)begin
       if(state==MAP_REQ||state==MAP_WAIT||state==CARD_REQ)profile_map<=profile_map+1;
       else if(state==CARD_WAIT&&!saw_data)profile_token<=profile_token+1;
       else if(state==CARD_WAIT)profile_transfer<=profile_transfer+1;
       else profile_fill<=profile_fill+1;
     end
   end
 end
 assign csr=state==IDLE&&card_ready&&run&&paged;
 always @(posedge clk)begin
   card_read<=0;
   if(rst||!run)state<=IDLE;
   else case(state)
     IDLE:if(csq&&csr)begin sector_q<=sector;state<=MAP_REQ;end
     MAP_REQ:if(map_ready)state<=MAP_WAIT;
     MAP_WAIT:if(map_done)begin
       if(mem_error||mem_rdata<data_first||mem_rdata>=data_end||mem_rdata==0)state<=MAP_ERROR;
       else begin lba_q<=mem_rdata;state<=CARD_REQ;end
     end
     CARD_REQ:if(card_ready)begin card_read<=1;state<=CARD_WAIT;end
     CARD_WAIT:if(card_done)state<=IDLE;
     MAP_ERROR:state<=IDLE;
     default:state<=IDLE;
   endcase
 end
 assign sd_stream=state==CARD_WAIT&&card_valid;
 assign sd_stream_done=(state==CARD_WAIT&&card_done)||state==MAP_ERROR;
 assign sd_stream_error=card_error||state==MAP_ERROR;
 // SLOW_HALF=86 keeps initialization below 400kHz at both 66.667 and
 // 68.75MHz. Fast-profile LOW=3 retains >=30ns card MISO settling.
 sd_spi #(.SLOW_HALF(86),.FAST_HALF(1),.FAST_LOW(SD_FAST_LOW),.MULTI_READ(1)) card(
   .clk(clk),.rst(rst),.sd_cs_n(sd_cs_n),.sd_sck(sd_sck),.sd_mosi(sd_mosi),.sd_miso(sd_miso),
   .init_req(sd_init_req&&(!run||maintenance)),.rd_req(card_read||(sd_host_req&&(!run||maintenance))),
   .wr_req(sd_host_write&&(!run||maintenance)&&sd_host_lba!=0),.lba(card_read||state==CARD_WAIT?lba_q:sd_host_lba),
   .ready(card_ready),.busy(card_busy),.done(card_done),.err(card_error),.err_code(),.sdhc(sdhc),
   .rd_data(sd_data),.rd_valid(card_valid),.wr_addr(sd_host_waddr),.wr_data(sd_host_wdata),
   .rd_blocks(card_read||state==CARD_WAIT?8'd1:sd_host_blocks),
   .rd_next(sd_host_next),.rd_block_done(sd_block_done));
 assign sd_ready=card_ready;assign sd_busy=card_busy;
 assign sd_done=card_done;assign sd_error=card_error;assign sd_valid=card_valid;
 wire map_valid=state==MAP_REQ;
 wire direct_valid=req_valid&&!paging;
 assign chosen=map_valid?2:cmv?1:0;
 assign mem_valid=!memory_pending&&(map_valid||cmv||direct_valid);
 assign mem_write=chosen==2?1'b0:chosen==1?cmw:req_write;
 assign mem_addr=chosen==2?21'h1c0000+{5'd0,sector_q}:chosen==1?cma:req_addr;
 assign mem_wdata=chosen==1?cmd:req_wdata;
 assign mem_strb=chosen==0?req_strb:4'hf;
 assign cmq=!memory_pending&&chosen==1&&mem_ready;
 assign map_ready=!memory_pending&&chosen==2&&mem_ready;
 assign cmrv=memory_pending&&owner==1&&mem_done;
 assign map_done=memory_pending&&owner==2&&mem_done;
 always @(posedge clk)begin
   if(rst)begin memory_pending<=0;owner<=0;end
   else begin
     if(mem_valid&&mem_ready)begin memory_pending<=1;owner<=chosen;end
     if(mem_done)memory_pending<=0;
   end
 end
endmodule
