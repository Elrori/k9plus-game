// Native FAT loader / debug endpoint. SD and SDRAM run while GBA is paused.
// The shell owns Ethernet/menu/multiboot; this engine owns cartridge lifetime.
module gba_native_runtime #(parameter BUILD_ID=32'h6b0a0005)(
 input wire clk,rst,load_req,menu_on,paused,mem_busy,fault,quiescent,flush_req,
 output wire flush_done,
 input wire [31:0]rom_cluster,file_size,fat_lba,fat_size,data_lba,data_end,rom_dir,last_cluster,
 input wire [7:0]spc,nfats,
 output logic load_done=0,load_error=0,run=0,paged=0,
 output logic [25:0]rom_size=0,output logic [2:0]backup_type=0,
 output wire pause_req,maintenance,output wire busy,output wire failed,
 output wire host_valid,input wire host_ready,output wire host_write,
 output wire [20:0]host_addr,output wire [31:0]host_wdata,
 output wire [3:0]host_strb,input wire host_done,input wire [31:0]host_rdata,
 output wire sd_read,sd_write,output wire [31:0]sd_lba,
 output wire [7:0]sd_blocks,output wire sd_next,input wire sd_block_done,
 input wire sd_ready,sd_busy,sd_done,sd_error,sd_valid,input wire [7:0]sd_data,
 input wire [8:0]sd_waddr,output wire [7:0]sd_wdata,
 input wire cmd_req,input wire [7:0]cmd,input wire [31:0]arg0,arg1,
 input wire [10:0]payload_len,output logic [10:0]packet_addr=0,input wire [7:0]packet_data,
 output logic reply_done=0,output logic [7:0]reply_code=0,output logic [10:0]reply_len=0,
 input wire [10:0]reply_addr,output wire [7:0]reply_data,
 input wire [27:0]pc,input wire [31:0]frames,pixels,transactions,hits,misses,
 input wire [15:0]fb_data,input wire fb_valid,output logic fb_request=0,output logic [15:0]fb_addr=0,
 output wire [12:0]ee_addr,output wire [7:0]ee_wdata,output wire ee_we,input wire [7:0]ee_rdata,
 input wire dirty,output wire dirty_clear,
 input wire [31:0]profile_stalls,profile_cycles,audio_samples,audio_underruns,
 input wire [31:0]profile_map,profile_token,profile_transfer,profile_fill
);
 localparam IDLE=0,INIT=1,INIT_WAIT=2,ROM_SECTOR=3,ROM_MAP=4,ROM_MAP_WAIT=5,
   ROM_SCAN=6,ROM_WORD=7,ROM_WORD_WAIT=8,ROM_ADVANCE=9,FAT_READ=10,FAT_NEXT=11,
   CARD=12,CARD_WAIT=13,PREP_SAVE=14,WAIT_SAVE=15,START=16,LOAD_ACK=17,
   COMMAND=18,CMD_READ=19,CMD_READ_WAIT=20,CMD_STORE=21,CMD_ACK=22,
   SCREEN=23,SCREEN_WAIT=24,SCREEN_HIGH=25,PACK_READ=26,PACK_WAIT=27,
   PACK_BYTE=28,PACK_WORD=29,PACK_WORD_WAIT=30,STOP_WAIT=31,FAIL=32,MAP_ACK=33,WORD_ACK=34,BURST_NEXT=35,BURST_WAIT=36;
 reg [5:0]state=IDLE,ret=IDLE;
 reg [31:0]cluster,sector_no,offset=0,total=0,card_lba,rom_crc=32'hffffffff;
 reg [7:0]cluster_sector=0;reg [9:0]i=0,read_count=0;
 reg [15:0]burst_left=0;reg [7:0]card_blocks=1;
 reg rom_read=0;
 reg [16:0]load_sectors=0;
 wire [16:0]sectors_left=load_sectors-{1'b0,sector_no[15:0]};
 wire [7:0]cluster_left=spc-cluster_sector;
 wire [7:0]burst_count=sectors_left<cluster_left?sectors_left[7:0]:cluster_left;
 reg [79:0]signature=0;reg [31:0]word_buf=0,timer=0;
 reg [1:0]lane=0;reg [10:0]out_i=0,left=0;reg [31:0]echo=0;
 reg [15:0]screen_word;reg [31:0]load_size;
 reg [7:0]header_sum=0;
 reg header_fixed=0;
 reg [31:0]cart_fat=0,cart_fatsize=0,cart_data=0,cart_end=0,cart_dir=0,cart_last=0;
 reg [7:0]cart_spc=0,cart_nfats=0;
 reg local_write=0;reg [20:0]local_addr=0;reg [31:0]local_data=0;
 (* ram_style="distributed" *)reg [7:0]sector0[0:127],sector1[0:127],sector2[0:127],sector3[0:127];
 wire [6:0]sector_ra=state==FAT_NEXT?cluster[6:0]:i[8:2];
 wire [31:0]sector_word={sector3[sector_ra],sector2[sector_ra],sector1[sector_ra],sector0[sector_ra]};
 wire [7:0]sector_byte=sector_word>>(i[1:0]*8);
 (* ram_style="distributed" *)reg [7:0]response[0:1023];
 wire store_active,store_done,store_error,store_pause,store_mvalid,store_mwrite;
 wire [20:0]store_maddr;wire [31:0]store_mdata;wire [3:0]store_mstrb;
 wire store_rd,store_wr;wire [31:0]store_lba;wire [7:0]store_wdata;
 reg store_prepare=0,store_force=0;wire [31:0]save_generation;wire [7:0]save_code;
 wire local_host=state==INIT||state==ROM_MAP_WAIT||state==ROM_WORD_WAIT||state==CMD_READ||state==PACK_WORD;
 // Save engine uses a separate port; top-level arbitrates it ahead of us.
 assign pause_req=menu_on||store_pause||flush_req;
 assign maintenance=paused&&quiescent&&!sd_busy;
 assign flush_done=(!run||(paused&&quiescent&&!mem_busy&&!sd_busy))&&!dirty&&!store_active&&!store_error;
 assign busy=store_active||state!=IDLE;
 assign failed=store_error;
 assign host_valid=store_active?store_mvalid:local_host;
 assign host_addr=store_active?store_maddr:local_addr;
 assign host_write=store_active?store_mwrite:local_write;
 assign host_wdata=store_active?store_mdata:local_data;
 assign host_strb=store_active?store_mstrb:4'hf;
 assign sd_read=(state==CARD&&!sd_busy)||store_rd;
 assign sd_write=store_wr;
 assign sd_lba=store_active?store_lba:card_lba;
 assign sd_blocks=store_active?8'd1:card_blocks;
 assign sd_next=state==BURST_NEXT;
 assign sd_wdata=store_wdata;
 assign reply_data=(cmd==8'h70||cmd==8'h75) ? status(reply_addr) : reply_addr<4 ? echo>>(reply_addr*8) : response[reply_addr-4];
 function automatic [31:0]crc_byte(input [31:0]c,input [7:0]b);
   reg [31:0]v;begin v=c^b;for(integer n=0;n<8;n=n+1)v=v[0]?(v>>1)^32'hedb88320:v>>1;crc_byte=v;end
 endfunction
 function automatic [7:0]status(input [10:0]a);
 begin status=0;case(a)
  0:status=1;1:status=run&&!menu_on?2:1;12:status="4";13:status="G";14:status="B";15:status="A";
  30,31,32,33:status=BUILD_ID>>((a-30)*8);
  38:status={6'd0,mem_busy,menu_on};
  48,49,50,51:status=pc>>((a-48)*8);
  52,53,54,55:status=frames>>((a-52)*8);56,57,58,59:status=pixels>>((a-56)*8);
  60,61,62,63:status=transactions>>((a-60)*8);64,65,66,67:status=offset>>((a-64)*8);
  68:status=fault;69:status=paged;70:status=paused;71:status=1;
  72,73,74,75:status=hits>>((a-72)*8);76,77,78,79:status=misses>>((a-76)*8);
  80,81,82,83:status=rom_size>>((a-80)*8);84:status=backup_type;85:status=dirty;
  86:status=store_active;87:status=save_code;
  88,89,90,91:status=save_generation>>((a-88)*8);
  92,93,94,95:status=(rom_crc^32'hffffffff)>>((a-92)*8);
  96,97,98,99:status=profile_stalls>>((a-96)*8);
  100,101,102,103:status=profile_cycles>>((a-100)*8);
  104,105,106,107:status=audio_samples>>((a-104)*8);
  108,109,110,111:status=audio_underruns>>((a-108)*8);
  112,113,114,115:status=profile_map>>((a-112)*8);
  116,117,118,119:status=profile_token>>((a-116)*8);
  120,121,122,123:status=profile_transfer>>((a-120)*8);
  124,125,126,127:status=profile_fill>>((a-124)*8);
 endcase end
 endfunction
 wire save_mem_ready,save_mem_done;wire [31:0]save_mem_rdata;
 assign save_mem_ready=host_ready&&store_active;
 assign save_mem_done=host_done&&store_active;assign save_mem_rdata=host_rdata;
 // This arbiter is safe because the cartridge is frozen and each master
 // holds ownership until its acknowledged transaction has completed.
 // Export the combined bus through explicit internal mux wires below.
 gba_save_store saves(.clk(clk),.rst(rst),.prepare(store_prepare),.force_save(store_force),
  .menu_on(menu_on||flush_req),.run(run),.can_start(state==IDLE&&!cmd_req&&!load_req),
  .paused(paused&&quiescent&&!sd_busy&&!mem_busy),.dirty(dirty),.dirty_clear(dirty_clear),
  .rom_crc(rom_crc^32'hffffffff),.rom_size(rom_size),.backup_type(backup_type),
  .fat_lba(cart_fat),.fat_size(cart_fatsize),.data_lba(cart_data),.data_end(cart_end),
  .directory(cart_dir),.last_cluster(cart_last),.spc(cart_spc),.nfats(cart_nfats),
  .active(store_active),.done(store_done),.error(store_error),.pause_req(store_pause),
  .generation(save_generation),.error_code(save_code),
  .sd_rd(store_rd),.sd_wr(store_wr),.sd_lba(store_lba),.sd_waddr(sd_waddr),.sd_wdata(store_wdata),
  .sd_busy(sd_busy),.sd_done(sd_done),.sd_error(sd_error),.sd_valid(sd_valid),.sd_data(sd_data),
  .mem_valid(store_mvalid),.mem_ready(save_mem_ready),.mem_write(store_mwrite),.mem_addr(store_maddr),
  .mem_wdata(store_mdata),.mem_strb(store_mstrb),.mem_done(save_mem_done),.mem_rdata(save_mem_rdata),
  .ee_addr(ee_addr),.ee_wdata(ee_wdata),.ee_we(ee_we),.ee_rdata(ee_rdata));
 always @(posedge clk)if((state==CARD_WAIT||state==BURST_WAIT)&&sd_valid&&read_count<512)begin
  case(read_count[1:0])
   0:sector0[read_count[8:2]]<=sd_data;
   1:sector1[read_count[8:2]]<=sd_data;
   2:sector2[read_count[8:2]]<=sd_data;
   3:sector3[read_count[8:2]]<=sd_data;
  endcase
 end
 always @(posedge clk)begin
  load_done<=0;reply_done<=0;fb_request<=0;store_prepare<=0;store_force<=0;
  // CRC, header and backup signatures are computed in the byte stream,
  // not in a second, serialized 512-cycle scan after every SD read.
  if(rom_read&&sd_valid&&(state==CARD_WAIT||state==BURST_WAIT)&&offset<load_size)begin
   signature<={signature[71:0],sd_data};
   rom_crc<=crc_byte(rom_crc,sd_data);offset<=offset+1;
   if(offset>=32'ha0&&offset<=32'hbd)header_sum<=header_sum+sd_data;
   if(offset==32'hb2)header_fixed<=sd_data==8'h96;
   if({signature[63:0],sd_data}=="FLASH1M_V")backup_type<=2;
   else if(backup_type!=2&&({signature[71:0],sd_data}=="FLASH512_V"||{signature[47:0],sd_data}=="FLASH_V"))backup_type<=1;
   else if(backup_type==0&&{signature[55:0],sd_data}=="EEPROM_V")backup_type<=4;
   else if(backup_type==0&&({signature[39:0],sd_data}=="SRAM_V"||{signature[55:0],sd_data}=="SRAM_F_V"))backup_type<=3;
  end
  if(rst)begin state<=IDLE;run<=0;load_error<=0;end
  else case(state)
   IDLE:begin
    if(load_req&&!store_active&&!store_error)begin
     run<=0;load_error<=0;rom_size<=file_size[25:0];load_size<=file_size;
     cart_fat<=fat_lba;cart_fatsize<=fat_size;cart_data<=data_lba;cart_end<=data_end;
     cart_dir<=rom_dir;cart_last<=last_cluster;cart_spc<=spc;cart_nfats<=nfats;
     header_sum<=8'h19;header_fixed<=0;
     paged<=file_size>32'h780000;backup_type<=0;rom_crc<=32'hffffffff;signature<=0;
     cluster<=rom_cluster;cluster_sector<=0;sector_no<=0;offset<=0;
     burst_left<=0;card_blocks<=1;rom_read<=0;load_sectors<=(file_size+511)>>9;
     local_addr<=21'h1e0000;local_write<=1;local_data<=0;state<=INIT;
     if(file_size<192||file_size>32'h2000000||file_size[1:0]!=0)state<=FAIL;
    end else if(cmd_req)begin
     reply_code<=0;reply_len<=0;echo<=arg0;
     if(store_active&&cmd!=8'h70&&cmd!=8'h75)begin reply_code<=2;state<=CMD_ACK;end else state<=COMMAND;
    end
   end
   INIT:if(host_ready)state<=INIT_WAIT;
   INIT_WAIT:if(host_done)begin
    local_addr<=local_addr+1;
    if(local_addr==21'h1effff)local_data<=32'hffffffff;
    if(local_addr==21'h1f7fff)begin i<=0;state<=ROM_SECTOR;end else state<=INIT;
   end
   ROM_SECTOR:begin
    if(cluster<2||cluster>last_cluster||sector_no>=65536)state<=FAIL;
    else begin
     card_lba<=data_lba+(cluster-2)*spc+cluster_sector;ret<=ROM_MAP;state<=CARD;
     card_blocks<=burst_count;burst_left<=burst_count;rom_read<=1;
    end
   end
   CARD:if(!sd_busy)begin read_count<=0;timer<=0;state<=CARD_WAIT;end
   CARD_WAIT:begin
    timer<=timer+1;
    if(sd_valid)begin read_count<=read_count+1;end
    if(sd_done||(rom_read&&burst_left>1&&sd_block_done))begin
     if(sd_error||read_count!=512)state<=FAIL;else state<=ret;
    end
    else if(timer==66_666_666)state<=FAIL;
   end
   BURST_NEXT:begin read_count<=0;timer<=0;state<=BURST_WAIT;end
   BURST_WAIT:begin
    timer<=timer+1;
    if(sd_valid)read_count<=read_count+1;
    if(sd_done||(burst_left>1&&sd_block_done))begin
     if(sd_error||read_count!=512)state<=FAIL;else state<=ROM_MAP;
    end else if(timer==66_666_666)state<=FAIL;
   end
   ROM_MAP:begin
    // A resident ROM may occupy 0x700000; never overwrite it with a map.
    if(paged)begin local_addr<=21'h1c0000+sector_no;local_write<=1;local_data<=card_lba;state<=ROM_MAP_WAIT;end
    else begin state<=ROM_WORD;i<=0;local_addr<=sector_no*128;end
   end
   ROM_MAP_WAIT:if(host_ready)state<=MAP_ACK;
   MAP_ACK:if(host_done)begin state<=ROM_ADVANCE;i<=0;end
   ROM_WORD:begin
    local_write<=1;local_data<=sector_word;
    state<=ROM_WORD_WAIT;
   end
   ROM_WORD_WAIT:if(host_ready)begin state<=WORD_ACK;end
   WORD_ACK:if(host_done)begin
     if(i<508&&sector_no*512+i+4<load_size)begin i<=i+4;local_addr<=local_addr+1;state<=ROM_WORD;end
     else state<=ROM_ADVANCE;
   end
   ROM_ADVANCE:begin
    if(offset>=load_size)state<=PREP_SAVE;
    else begin
     sector_no<=sector_no+1;
     if(burst_left>1)begin
      burst_left<=burst_left-1'b1;cluster_sector<=cluster_sector+1;card_lba<=card_lba+1;state<=BURST_NEXT;
     end else if(cluster_sector+1<spc)begin cluster_sector<=cluster_sector+1;state<=ROM_SECTOR;end
     else begin cluster_sector<=0;card_lba<=fat_lba+(cluster>>7);ret<=FAT_NEXT;state<=CARD;card_blocks<=1;rom_read<=0;end
    end
   end
   FAT_NEXT:begin
    cluster<=sector_word&32'h0fffffff;state<=ROM_SECTOR;
   end
   PREP_SAVE:begin
    if(!header_fixed||header_sum!=0)state<=FAIL;
    else begin store_prepare<=1;state<=WAIT_SAVE;end
   end
   WAIT_SAVE:if(store_done)begin if(store_error)state<=FAIL;else state<=START;end
   START:begin run<=1;load_done<=1;state<=LOAD_ACK;end
   LOAD_ACK:if(!load_req)state<=IDLE;
   COMMAND:case(cmd)
    8'h70:begin reply_len<=128;state<=CMD_ACK;end
    8'h75:begin reply_len<=128;state<=CMD_ACK;end
    8'h76:begin store_force<=1;state<=CMD_ACK;end
    8'h52:begin
     if(run&&!paused||arg0[1:0]!=0||arg1==0||arg1>1024||arg1[1:0]!=0||arg0>32'h800000-arg1)begin reply_code<=2;state<=CMD_ACK;end
     else begin local_addr<=arg0[22:2];local_write<=0;left<=arg1[10:0];out_i<=0;reply_len<=arg1[10:0]+4;state<=CMD_READ;end
    end
    8'h40:begin
     if(arg0>=160)begin reply_code<=2;state<=CMD_ACK;end
     else begin fb_addr<=arg0*240;out_i<=0;reply_len<=484;state<=SCREEN;end
    end
    default:begin reply_code<=255;state<=CMD_ACK;end
   endcase
   CMD_READ:if(host_ready)state<=CMD_READ_WAIT;
   CMD_READ_WAIT:if(host_done)begin word_buf<=host_rdata;lane<=0;state<=CMD_STORE;end
   CMD_STORE:begin response[out_i]<=word_buf>>(lane*8);out_i<=out_i+1;lane<=lane+1;
    if(lane==3)begin local_addr<=local_addr+1;left<=left-4;state<=left==4?CMD_ACK:CMD_READ;end
   end
   SCREEN:begin fb_request<=1;state<=SCREEN_WAIT;end
   SCREEN_WAIT:if(fb_valid)begin response[out_i]<=fb_data[7:0];screen_word<=fb_data;out_i<=out_i+1;state<=SCREEN_HIGH;end
   SCREEN_HIGH:begin response[out_i]<=screen_word[15:8];out_i<=out_i+1;fb_addr<=fb_addr+1;state<=out_i==479?CMD_ACK:SCREEN;end
   CMD_ACK:begin reply_done<=1;if(!cmd_req)state<=IDLE;end
   FAIL:begin run<=0;load_error<=1;load_done<=1;state<=LOAD_ACK;end
   default:state<=FAIL;
  endcase
 end
endmodule
