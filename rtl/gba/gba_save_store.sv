// Power-fail-tolerant battery RAM persistence. Only ordinary FAT-allocated
// CRC32.SAV files in /rom are writable; never raw sectors or an existing ROM.
// Two 128KiB snapshots, each with its own committed CRC header, alternate.
// A new file is fully initialized before FAT/directory publication. Existing
// files must have the exact layout and contiguous, validated FAT chain.
module gba_save_store(
 input wire clk,rst,prepare,force_save,menu_on,run,can_start,paused,dirty,
 output wire dirty_clear,input wire [31:0]rom_crc,input wire [25:0]rom_size,
 input wire [2:0]backup_type,input wire [31:0]fat_lba,fat_size,data_lba,data_end,directory,last_cluster,
 input wire [7:0]spc,nfats,
 output wire active,output logic done=0,error=0,output wire pause_req,
 output logic [31:0]generation=0,output logic [7:0]error_code=0,
 output wire sd_rd,sd_wr,output wire [31:0]sd_lba,input wire [8:0]sd_waddr,
 output wire [7:0]sd_wdata,input wire sd_busy,sd_done,sd_error,sd_valid,input wire [7:0]sd_data,
 output wire mem_valid,input wire mem_ready,output wire mem_write,output wire [20:0]mem_addr,
 output wire [31:0]mem_wdata,output wire [3:0]mem_strb,input wire mem_done,input wire [31:0]mem_rdata,
 output wire [12:0]ee_addr,output wire [7:0]ee_wdata,output wire ee_we,input wire [7:0]ee_rdata
);
 localparam IDLE=0,DIR_READ=1,DIR_ENTRY=2,DIR_NEXT=3,FAT_FETCH=4,FAT_VALUE=5,
   FILE_CHECK=6,FILE_CHAIN=7,ALLOC=8,ALLOC_VALUE=9,INIT_FILE=10,INIT_NEXT=11,
   LINK_READ=12,LINK_EDIT=13,LINK_NEXT=14,PUBLISH_READ=15,PUBLISH=16,PUBLISH_DONE=17,
   HEAD0=18,HEAD1=19,CHOOSE=20,VERIFY=21,VERIFY_DATA=22,VERIFIED=23,
   RESTORE=24,RESTORE_DATA=25,RESTORE_WAIT=26,EE_RESTORE=27,
   SNAPSHOT=28,SNAP_MEM=29,SNAP_WAIT=30,SNAP_BYTE=31,SNAP_EE=32,SNAP_EE_WAIT=33,
   WRITE_DATA=34,WRITE_NEXT=35,COMMIT=36,COMMIT_CHECK=37,FINISH=38,FAULT=39,
   READ=40,READ_WAIT=41,WRITE=42,WRITE_WAIT=43,HEADER_CHECK=44,CLEAR_EE=45,
   RESTORE_NEXT=46,SCAN_HEAD=47,COMMIT_VERIFY=48,INIT_READ=49,INIT_CHECK=50,
   COMMIT_CRC=51,END_READ=52,END_EDIT=53,END_WRITE=54,END_FAT=55,
   LINK_BYTES=56,PUBLISH_BYTES=57,PUBLISH_END=58,DIR_CAPTURE=59;
 reg [5:0]state=IDLE,ret=IDLE,fat_ret;
 // Four byte lanes with ONE shared asynchronous word read. Parallel fixed
 // header taps / 32 directory taps prevent RAM inference and cost >11k LUT.
 (* ram_style="distributed" *)reg [7:0]sector0[0:127],sector1[0:127],sector2[0:127],sector3[0:127];
 reg [6:0]sector_ra;
 wire [31:0]sector_q={sector3[sector_ra],sector2[sector_ra],sector1[sector_ra],sector0[sector_ra]};
 wire [7:0]sector_byte;
 reg [7:0]head[0:35],entry[0:31];
 reg [31:0]lba=0,cluster,dir_cluster,dir_sector=0,dir_hops=0,next_cluster;
 reg [31:0]file_cluster,file_lba,free_lba=0,alloc_cluster,alloc_start=0,alloc_run=0;
 reg [8:0]free_off,ent=0,idx=0;
 assign sector_byte=sector_q>>(idx[1:0]*8);
 reg [9:0]received=0;
 reg free_end=0;reg [31:0]free_next=0;
 reg [31:0]chain_index=0,needed=0,fat_cluster;
 wire [31:0]entry_value=chain_index+1==needed?32'h0fffffff:file_cluster+chain_index+1;
 reg [1:0]fat_copy=0;reg [31:0]init_sector=0;
 reg [31:0]crc=32'hffffffff,expected_crc=0,body_crc[0:1],gen[0:1];
 reg [1:0]valid=0,checked=0;reg bank=0,selected=0,restoring=0,save_mode=0,new_file=0;
 reg header_identity=0;
 reg [8:0]block=0;reg [16:0]byte_pos=0;reg [31:0]word_data=0;
 reg [31:0]timer=0;reg clear=0,force_pending=0;
 wire [31:0]size=32'd263168;
 wire [31:0]header_lba=file_lba+(bank?257:0);
 wire [31:0]data_sector=header_lba+1+block;
 wire [31:0]fat_entry=sector_q;
 wire [31:0]entry_cluster={4'd0,entry[21][3:0],entry[20],entry[27],entry[26]};
 wire [31:0]entry_size={entry[31],entry[30],entry[29],entry[28]};
 wire [31:0]h_rom={head[11],head[10],head[9],head[8]};
 wire [31:0]h_size={head[15],head[14],head[13],head[12]};
 wire [31:0]h_gen={head[23],head[22],head[21],head[20]};
 wire [31:0]h_crc={head[31],head[30],head[29],head[28]};
 wire [31:0]h_check={head[35],head[34],head[33],head[32]};
 assign active=state!=IDLE;assign pause_req=(active||error)&&run;
 assign dirty_clear=clear;
 assign sd_rd=state==READ&&!sd_busy;
 assign sd_wr=state==WRITE&&!sd_busy&&lba!=0&&lba>=fat_lba&&lba<data_end;
 assign sd_lba=lba;assign sd_wdata=sector_q>>(sd_waddr[1:0]*8);
 assign mem_valid=state==RESTORE_DATA||state==SNAP_MEM;
 assign mem_write=state==RESTORE_DATA;
 assign mem_addr=21'h1f0000+{6'd0,block,idx[8:2]};
 assign mem_wdata=sector_q;
 assign mem_strb=15;
 assign ee_addr=state==CLEAR_EE?byte_pos[12:0]:{block[3:0],idx};
 assign ee_wdata=state==CLEAR_EE?8'hff:sector_byte;
 assign ee_we=state==CLEAR_EE||state==EE_RESTORE;
 function automatic [31:0]crc_byte(input [31:0]c,input [7:0]b);
  reg [31:0]v;begin v=c^b;for(integer n=0;n<8;n=n+1)v=v[0]?(v>>1)^32'hedb88320:v>>1;crc_byte=v;end
 endfunction
 function automatic [7:0]hexchar(input [3:0]v);hexchar=v<10?"0"+v:"A"+v-10;endfunction
 function automatic [7:0]namebyte(input integer n);
  namebyte=n<8?hexchar(rom_crc>>((7-n)*4)):n==8?"S":n==9?"A":"V";
 endfunction
 function automatic [7:0]headerbyte(input integer n);
  begin headerbyte=0;case(n)
   0:headerbyte="K";1:headerbyte="9";2:headerbyte="S";3:headerbyte="2";4:headerbyte=1;
   8,9,10,11:headerbyte=rom_crc>>((n-8)*8);
   12,13,14,15:headerbyte=rom_size>>((n-12)*8);16:headerbyte=backup_type;
   20,21,22,23:headerbyte=(generation+1)>>((n-20)*8);
   24:headerbyte=0;25:headerbyte=0;26:headerbyte=2;
   28,29,30,31:headerbyte=expected_crc>>((n-28)*8);
   32,33,34,35:headerbyte=(crc^32'hffffffff)>>((n-32)*8);
  endcase end
 endfunction
 function automatic [7:0]directorybyte(input [8:0]n);
  begin
   directorybyte=0;
   if(n<11)directorybyte=namebyte(n);
   else case(n)
    11:directorybyte=8'h20;
    20:directorybyte=file_cluster[23:16];21:directorybyte=file_cluster[31:24];
    26:directorybyte=file_cluster[7:0];27:directorybyte=file_cluster[15:8];
    28,29,30,31:directorybyte=size>>((n-28)*8);
   endcase
  end
 endfunction
 // Exactly one byte-write port. Parallel directory/FAT edits otherwise
 // expand the entire sector into thousands of flip-flops and muxes.
 reg sector_we;reg [8:0]sector_wa;reg [7:0]sector_wd;
 always @* begin
  sector_ra=idx[8:2];
  case(state)
   WRITE,WRITE_WAIT:sector_ra=sd_waddr[8:2];
   DIR_CAPTURE:sector_ra=ent[8:2]+idx[8:2];
   FAT_VALUE,LINK_BYTES:sector_ra=fat_cluster[6:0];
   PUBLISH:sector_ra=free_off[8:2];
  endcase
 end
 always @* begin
  sector_we=0;sector_wa=idx;sector_wd=0;
  case(state)
   INIT_FILE:begin sector_we=1;sector_wd=8'hff;end
   LINK_BYTES:begin
    sector_we=1;sector_wa={fat_cluster[6:0],2'b00}+idx;
    sector_wd=idx==3?{sector_q[31:28],entry_value[27:24]}:8'(entry_value>>(idx*8));
   end
   END_EDIT:begin sector_we=1;sector_wa=0;end
   PUBLISH_BYTES:begin sector_we=1;sector_wa=free_off+idx;sector_wd=directorybyte(idx);end
   PUBLISH_END:begin sector_we=free_end&&free_off<480;sector_wa=free_off+32;end
   SNAP_BYTE:begin sector_we=1;sector_wd=word_data>>(idx[1:0]*8);end
   SNAP_EE_WAIT:begin sector_we=1;sector_wd=block<16?ee_rdata:8'hff;end
   COMMIT:begin sector_we=1;sector_wd=headerbyte(idx);end
   READ_WAIT:begin sector_we=sd_valid&&received<512;sector_wa=received[8:0];sector_wd=sd_data;end
  endcase
 end
 always @(posedge clk)if(sector_we&&!rst)begin
  case(sector_wa[1:0])
   0:sector0[sector_wa[8:2]]<=sector_wd;
   1:sector1[sector_wa[8:2]]<=sector_wd;
   2:sector2[sector_wa[8:2]]<=sector_wd;
   3:sector3[sector_wa[8:2]]<=sector_wd;
  endcase
 end
 always @(posedge clk)begin
  if(state==READ_WAIT&&sd_valid&&received<36)head[received]<=sd_data;
  if(state==DIR_CAPTURE)entry[idx[4:0]]<=sector_byte;
 end
 task read_sector(input [31:0]a,input [5:0]r);begin lba<=a;ret<=r;state<=READ;end endtask
 task write_sector(input [31:0]a,input [5:0]r);begin lba<=a;ret<=r;state<=WRITE;end endtask
 task fat_read(input [31:0]c,input [5:0]r);begin fat_cluster<=c;fat_ret<=r;read_sector(fat_lba+(c>>7),FAT_VALUE);end endtask
 task fail(input [7:0]c);begin error_code<=c;error<=1;state<=FAULT;end endtask
 always @(posedge clk)begin
  done<=0;clear<=0;
  if(force_save)force_pending<=1;
  if(rst)begin state<=IDLE;error<=0;generation<=0;force_pending<=0;end
  else case(state)
   IDLE:begin
    if(prepare)begin
     error<=0;error_code<=0;generation<=0;valid<=0;checked<=0;free_lba<=0;
     dir_cluster<=directory;dir_sector<=0;dir_hops<=0;new_file<=0;save_mode<=0;free_end<=0;free_next<=0;
     // spc is a validated power of two; constant divide elaborates cheaply.
     needed<=spc==1?514:spc==2?257:spc==4?129:spc==8?65:spc==16?33:spc==32?17:spc==64?9:5;
     byte_pos<=0;selected<=0;
     state<=CLEAR_EE;
    // Full verified snapshots run only on explicit save/menu/switch.
    // A one-second full snapshot causes periodic freezes during play.
    end else if(run&&can_start&&dirty&&!clear&&!error&&(force_pending||force_save||menu_on))begin
     force_pending<=0;save_mode<=1;bank<=!selected;block<=0;crc<=32'hffffffff;state<=SNAPSHOT;
    end else if((force_pending||force_save)&&!dirty)begin done<=1;force_pending<=0;end
   end
   CLEAR_EE:begin
    if(byte_pos==8191)begin if(backup_type==0)state<=FINISH;else state<=DIR_READ;end
    else byte_pos<=byte_pos+1;
   end
   DIR_READ:begin
    if(dir_cluster<2||dir_cluster>last_cluster||dir_hops>65535)fail(1);
    else read_sector(data_lba+(dir_cluster-2)*spc+dir_sector,DIR_CAPTURE);
    ent<=0;
   end
   DIR_CAPTURE:begin if(idx==31)begin idx<=0;state<=DIR_ENTRY;end else idx<=idx+1;end
   DIR_ENTRY:begin : entry_scan
    reg match_name;match_name=1;
    for(integer n=0;n<11;n=n+1)if(entry[n]!=namebyte(n))match_name=0;
    if((entry[0]==0||entry[0]==8'he5)&&free_lba==0)begin
     free_lba<=lba;free_off<=ent;free_end<=entry[0]==0;
     if(ent==480&&dir_sector+1<spc)free_next<=lba+1;
    end
    if(entry[0]==0)begin alloc_cluster<=2;alloc_run<=0;state<=ALLOC;end
    else if(match_name)begin
     if(entry[11]!=8'h20||entry_size!=size)fail(2);
     else begin file_cluster<=entry_cluster;file_lba<=data_lba+(entry_cluster-2)*spc;chain_index<=0;state<=FILE_CHECK;end
    end else if(ent==480)state<=DIR_NEXT;else begin ent<=ent+32;idx<=0;state<=DIR_CAPTURE;end
   end
   DIR_NEXT:if(dir_sector+1<spc)begin dir_sector<=dir_sector+1;state<=DIR_READ;end
    else fat_read(dir_cluster,FAT_FETCH);
   FAT_VALUE:begin next_cluster<=fat_entry&32'h0fffffff;state<=fat_ret;end
   FAT_FETCH:begin
    if(next_cluster>=32'h0ffffff8)begin alloc_cluster<=2;alloc_run<=0;state<=ALLOC;end
    else begin dir_cluster<=next_cluster;dir_sector<=0;dir_hops<=dir_hops+1;state<=DIR_READ;end
   end
   FILE_CHECK:begin
    if(file_cluster<2||file_cluster+needed-1>last_cluster)fail(3);
    else fat_read(file_cluster+chain_index,FILE_CHAIN);
   end
   FILE_CHAIN:begin
    if((chain_index+1<needed&&next_cluster!=file_cluster+chain_index+1)||
       (chain_index+1==needed&&next_cluster<32'h0ffffff8))fail(4);
    else if(chain_index+1==needed)begin bank<=0;state<=HEAD0;end
    else begin chain_index<=chain_index+1;state<=FILE_CHECK;end
   end
   ALLOC:begin if(free_lba==0||alloc_cluster>last_cluster)fail(5);else fat_read(alloc_cluster,ALLOC_VALUE);end
   ALLOC_VALUE:begin
    if(next_cluster==0)begin
     if(alloc_run==0)alloc_start<=alloc_cluster;
     alloc_run<=alloc_run+1;
     if(alloc_run+1==needed)begin
      file_cluster<=alloc_run==0?alloc_cluster:alloc_start;
      file_lba<=data_lba+((alloc_run==0?alloc_cluster:alloc_start)-2)*spc;
      idx<=0;state<=INIT_FILE;init_sector<=0;new_file<=1;
     end else begin alloc_cluster<=alloc_cluster+1;state<=ALLOC;end
    end else begin alloc_run<=0;alloc_cluster<=alloc_cluster+1;state<=ALLOC;end
   end
   INIT_FILE:begin if(idx==511)begin idx<=0;write_sector(file_lba+init_sector,INIT_NEXT);end else idx<=idx+1;end
   INIT_NEXT:read_sector(file_lba+init_sector,INIT_CHECK);
   INIT_CHECK:begin
    if(sector_byte!=8'hff)fail(15);
    else if(idx==511)begin idx<=0;state<=INIT_READ;end else idx<=idx+1;
   end
   INIT_READ:begin
    if(init_sector==513)begin
     // Commit the first valid snapshot before publishing directory metadata.
     bank<=0;block<=0;idx<=0;crc<=32'hffffffff;save_mode<=1;state<=SNAPSHOT;
    end
    else begin init_sector<=init_sector+1;write_sector(file_lba+init_sector+1,INIT_NEXT);end
   end
   LINK_READ:begin fat_cluster<=file_cluster+chain_index;read_sector(fat_lba+fat_copy*fat_size+((file_cluster+chain_index)>>7),LINK_EDIT);end
   LINK_EDIT:begin idx<=0;state<=LINK_BYTES;end
   LINK_BYTES:begin if(idx==3)state<=LINK_NEXT;else idx<=idx+1;end
   LINK_NEXT:begin
    write_sector(lba,chain_index+1==needed?(fat_copy+1==nfats?PUBLISH_READ:LINK_READ):LINK_READ);
    if(chain_index+1==needed)begin chain_index<=0;fat_copy<=fat_copy+1;end else chain_index<=chain_index+1;
   end
   PUBLISH_READ:begin
    if(free_end&&free_off==480&&free_next!=0)read_sector(free_next,END_EDIT);
    else if(free_end&&free_off==480)fat_read(dir_cluster,END_FAT);
    else read_sector(free_lba,PUBLISH);
   end
   END_FAT:begin
    if(next_cluster>=32'h0ffffff8)read_sector(free_lba,PUBLISH);
    else if(next_cluster<2||next_cluster>last_cluster)fail(1);
    else read_sector(data_lba+(next_cluster-2)*spc,END_EDIT);
   end
   END_EDIT:state<=END_WRITE;
   END_WRITE:write_sector(lba,END_READ);
   END_READ:read_sector(free_lba,PUBLISH);
   PUBLISH:begin
    // The retained slot must still be free. Never replace user metadata.
    if(sector_q[7:0]!=0&&sector_q[7:0]!=8'he5)fail(6);
    else begin idx<=0;state<=PUBLISH_BYTES;end
   end
   PUBLISH_BYTES:begin if(idx==31)state<=PUBLISH_END;else idx<=idx+1;end
   PUBLISH_END:state<=PUBLISH_DONE;
   PUBLISH_DONE:write_sector(free_lba,FINISH);
   HEAD0:read_sector(file_lba,SCAN_HEAD);
   HEAD1:begin bank<=1;read_sector(file_lba+257,SCAN_HEAD);end
   SCAN_HEAD:begin
    idx<=0;crc<=32'hffffffff;state<=HEADER_CHECK;
    header_identity<=({head[0],head[1],head[2],head[3]}=="K9S2"&&head[4]==1&&
      h_rom==rom_crc&&h_size==rom_size&&head[16]==backup_type&&{head[26],head[25],head[24]}==24'h020000);
   end
   HEADER_CHECK:begin
    crc<=crc_byte(crc,sector_byte);idx<=idx+1;
    if(idx==31)begin
     valid[bank]<=header_identity&&h_check==(crc_byte(crc,sector_byte)^32'hffffffff);
     gen[bank]<=h_gen;body_crc[bank]<=h_crc;state<=bank?CHOOSE:HEAD1;
    end
   end
   CHOOSE:begin
    if(valid==0)begin if(new_file)state<=FINISH;else fail(7);end
    else begin
     bank<=valid==1?0:valid==2?1:gen[1]>gen[0];
     block<=0;crc<=32'hffffffff;restoring<=0;state<=VERIFY;
    end
   end
   VERIFY:read_sector(data_sector,VERIFY_DATA);
   VERIFY_DATA:begin
    crc<=crc_byte(crc,sector_byte);idx<=idx+1;
    if(idx==511)begin idx<=0;if(block==255)state<=VERIFIED;else begin block<=block+1;state<=VERIFY;end end
   end
   VERIFIED:begin
    if(restoring)begin
     if((crc^32'hffffffff)!=expected_crc)fail(13);
     else begin idx<=0;crc<=32'hffffffff;state<=COMMIT;end
    end else if((crc^32'hffffffff)!=body_crc[bank])begin valid[bank]<=0;state<=CHOOSE;end
    else begin selected<=bank;generation<=gen[bank];block<=0;idx<=0;state<=RESTORE;end
   end
   RESTORE:read_sector(data_sector,backup_type==4?EE_RESTORE:RESTORE_DATA);
   RESTORE_DATA:if(mem_ready)state<=RESTORE_WAIT;
   RESTORE_WAIT:if(mem_done)begin
    if(idx==508)begin idx<=0;state<=RESTORE_NEXT;end else begin idx<=idx+4;state<=RESTORE_DATA;end
   end
   EE_RESTORE:begin idx<=idx+1;if(idx==511)begin idx<=0;state<=RESTORE_NEXT;end end
   RESTORE_NEXT:begin
    if(block==255||(backup_type==4&&block==15))state<=FINISH;
    else begin block<=block+1;state<=RESTORE;end
   end
   SNAPSHOT:if(!run||paused)begin idx<=0;state<=backup_type==4?SNAP_EE:SNAP_MEM;end
   SNAP_MEM:if(mem_ready)state<=SNAP_WAIT;
   SNAP_WAIT:if(mem_done)begin word_data<=mem_rdata;state<=SNAP_BYTE;end
   SNAP_BYTE:begin
    crc<=crc_byte(crc,word_data>>(idx[1:0]*8));idx<=idx+1;
    if(idx==511)state<=WRITE_DATA;else if(idx[1:0]==3)state<=SNAP_MEM;
   end
   SNAP_EE:state<=SNAP_EE_WAIT;
   SNAP_EE_WAIT:begin
    crc<=crc_byte(crc,block<16?ee_rdata:8'hff);idx<=idx+1;
    if(idx==511)state<=WRITE_DATA;else state<=SNAP_EE;
   end
   WRITE_DATA:write_sector(data_sector,WRITE_NEXT);
   WRITE_NEXT:begin
    if(block==255)begin expected_crc<=crc^32'hffffffff;block<=0;idx<=0;crc<=32'hffffffff;state<=VERIFY;restoring<=1;end
    else begin block<=block+1;state<=SNAPSHOT;end
   end
   COMMIT:begin
    if(idx<32)crc<=crc_byte(crc,headerbyte(idx));idx<=idx+1;
    if(idx==511)begin idx<=0;write_sector(header_lba,COMMIT_CHECK);end
   end
   COMMIT_CHECK:read_sector(header_lba,COMMIT_CRC);
   COMMIT_CRC:begin
    idx<=0;crc<=32'hffffffff;state<=COMMIT_VERIFY;
    header_identity<=({head[0],head[1],head[2],head[3]}=="K9S2"&&h_rom==rom_crc&&h_size==rom_size&&
       h_gen==generation+1&&h_crc==expected_crc);
   end
   COMMIT_VERIFY:if(idx<32)begin crc<=crc_byte(crc,sector_byte);idx<=idx+1;end else begin
    if(!header_identity||h_check!=(crc^32'hffffffff))fail(14);
    else begin generation<=generation+1;selected<=bank;
     if(new_file)begin new_file<=0;chain_index<=0;fat_copy<=0;state<=LINK_READ;end
     else state<=FINISH;
    end
   end
   FINISH:begin done<=1;clear<=1;state<=IDLE;end
   READ:if(!sd_busy)begin received<=0;timer<=0;state<=READ_WAIT;end
   READ_WAIT:begin
    timer<=timer+1;
    if(sd_valid&&received<1023)received<=received+1;
    if(sd_done)begin if(sd_error||received!=512)fail(8);else begin idx<=0;state<=ret;end end
    else if(timer==66_666_666)fail(9);
   end
   WRITE:begin
    if(lba==0||lba<fat_lba||lba>=data_end)fail(10);
    else if(!sd_busy)begin timer<=0;state<=WRITE_WAIT;end
   end
   WRITE_WAIT:begin timer<=timer+1;if(sd_done)begin if(sd_error)fail(11);else state<=ret;end else if(timer==66_666_666)fail(12);end
   FAULT:begin done<=1;state<=IDLE;end
   default:fail(255);
  endcase
 end
endmodule
