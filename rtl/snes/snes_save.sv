// Reuse the verified FAT/CRC double-snapshot store with byte-replicated SNES SRAM.
module snes_save(
 input clk,rst,loading,load_strobe,input [7:0]load_data,
 input loader_done,loader_fail,has_save,native_mode,menu_on,run,paused,dirty,flush_req,command_busy,
 input [31:0]rom_size,fat_lba,fat_size,data_lba,data_end,directory,last_cluster,
 input [7:0]spc,nfats,
 output wire busy,failed,ready,pause_req,flush_done,dirty_clear,
 output wire sd_rd,sd_wr,output wire [31:0]sd_lba,output wire [7:0]sd_wdata,
 input [8:0]sd_waddr,input sd_busy,sd_done,sd_error,sd_valid,input [7:0]sd_data,
 output wire mem_active,mem_we,mem_oe,output wire [16:0]mem_addr,output wire [7:0]mem_data,
 input [7:0]mem_q
);
 reg loading_d=0;reg [2:0]state=0;
 reg [31:0]crc=32'hffffffff,identity=0,size=0,cfat,csize,cdata,cend,cdir,clast;
 reg [7:0]cspc,cnfats;reg enabled=0,prepared=0;
 reg [16:0]clear_addr=0;reg [4:0]clear_tick=0;
 wire active,done,error,store_pause,mvalid,mwrite,mready,mdone;
 wire [20:0]maddr;wire [31:0]mwdata,mrdata;
 wire prepare=state==3;
 function automatic [31:0]crc_byte(input [31:0]c,input [7:0]b);
  reg [31:0]v;begin v=c^b;for(integer n=0;n<8;n=n+1)v=v[0]?(v>>1)^32'hedb88320:v>>1;crc_byte=v;end
 endfunction
 always @(posedge clk)begin
  loading_d<=loading;
  if(rst)begin state<=0;prepared<=0;enabled<=0;end
  else if(loading&&!loading_d)begin
   state<=1;prepared<=0;crc<=32'hffffffff;enabled<=native_mode;
   size<=rom_size;cfat<=fat_lba;csize<=fat_size;cdata<=data_lba;cend<=data_end;
   cdir<=directory;clast<=last_cluster;cspc<=spc;cnfats<=nfats;
  end else if(loading&&load_strobe)crc<=crc_byte(crc,load_data);
  else case(state)
   1:if(!loading&&loader_done&&!loader_fail)begin
    identity<=crc^32'hffffffff;clear_addr<=0;clear_tick<=0;
    if(has_save)state<=2;else begin state<=0;prepared<=1;enabled<=0;end
   end
   2:begin
    clear_tick<=clear_tick+1;
    if(clear_tick==31)begin
     if(clear_addr==17'h1ffff)begin if(enabled)state<=3;else begin state<=0;prepared<=1;end end
     else clear_addr<=clear_addr+1;
    end
   end
   3:state<=4;
   4:if(done)begin state<=0;prepared<=!error;end
  endcase
 end
 assign ready=prepared;
 assign busy=state!=0||active;
 assign failed=error&&enabled;
 assign pause_req=menu_on||busy||flush_req;
 assign flush_done=(!run||paused)&&!busy&&(!enabled||!dirty)&&!failed;
 wire [31:0]generation;wire [7:0]error_code;
 gba_save_store store(.clk,.rst(rst||(loading&&!loading_d)),.prepare,.force_save(flush_req&&enabled),
  .menu_on,.run(run&&enabled),.can_start((!command_busy||flush_req)&&state==0),.paused,.dirty,.dirty_clear,
  .rom_crc(identity),.rom_size(size[25:0]),.backup_type(3'd1),
  .fat_lba(cfat),.fat_size(csize),.data_lba(cdata),.data_end(cend),.directory(cdir),.last_cluster(clast),.spc(cspc),.nfats(cnfats),
  .active,.done,.error,.pause_req(store_pause),.generation,.error_code,
  .sd_rd,.sd_wr,.sd_lba,.sd_waddr,.sd_wdata,.sd_busy,.sd_done,.sd_error,.sd_valid,.sd_data,
  .mem_valid(mvalid),.mem_ready(mready),.mem_write(mwrite),.mem_addr(maddr),.mem_wdata(mwdata),.mem_strb(),.mem_done(mdone),.mem_rdata(mrdata),
  .ee_addr(),.ee_wdata(),.ee_we(),.ee_rdata(8'hff));
 // The SDRAM engine services a held byte request in at most two master cycles.
 // Eight cycles per byte cover command, CAS, and the return register, conservatively.
 reg transfer=0,write_q=0,ack=0;reg [1:0]lane=0;reg [3:0]tick=0;
 reg [16:0]base=0;reg [31:0]data_q=0,result=0;
 assign mready=!transfer&&!ack;
 assign mdone=ack;assign mrdata=result;
 always @(posedge clk)begin
  ack<=0;
  if(rst)transfer<=0;
  else if(mvalid&&mready)begin transfer<=1;write_q<=mwrite;base<={maddr[14:0],2'b00};data_q<=mwdata;lane<=0;tick<=0;end
  else if(transfer)begin
   tick<=tick+1;
   if(tick==15)begin
    result[lane*8+:8]<=mem_q;tick<=0;
    if(lane==3)begin transfer<=0;ack<=1;end else lane<=lane+1;
   end
  end
 end
 assign mem_active=state==2||active;
 assign mem_addr=state==2?clear_addr:base+lane;
 assign mem_data=state==2?8'hff:data_q>>(lane*8);
 assign mem_we=state==2?(clear_tick<4):(transfer&&write_q&&tick<4);
 assign mem_oe=transfer&&!write_q;
endmodule
