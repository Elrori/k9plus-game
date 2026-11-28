// Emulated cartridge flash lives only in SDRAM, never board SPI Flash.
// Panasonic 64K / Sanyo 128K command sets: ID, byte program, 4K erase,
// chip erase and 64K bank selection. One request / response at a time.
module gba_backup_flash(
 input wire clk,rst,reset_cart,input wire bypass,input wire [2:0] backup_type,
 input wire req_valid,output wire req_ready,input wire req_write,
 input wire [20:0] req_addr,input wire [31:0] req_wdata,input wire [3:0] req_strb,
 output logic rsp_valid=0,output logic [31:0] rsp_rdata,output logic rsp_error=0,
 output wire mem_valid,input wire mem_ready,output logic mem_write,
 output logic [20:0] mem_addr,output logic [31:0] mem_wdata,output logic [3:0] mem_strb,
 input wire mem_done,input wire [31:0] mem_rdata,input wire mem_error,
 output logic dirty=0,input wire dirty_clear
);
 localparam IDLE=0,SEND=1,WAIT=2,ERASE_SEND=3,ERASE_WAIT=4,PROG_SEND=5,PROG_WAIT=6;
 logic [2:0] state=IDLE;logic [2:0] unlock=0;
 logic id_mode=0,program_byte=0,bank_pending=0,erase_armed=0,bank=0;
 logic [15:0] erase_left=0;logic [20:0] program_addr;logic [3:0] program_be;
 logic [31:0] program_data;
 wire is_flash=!reset_cart&&!bypass&&(backup_type==1||backup_type==2);
 wire is_backup=req_addr>=21'h1f0000&&req_addr<21'h1f8000;
 wire [1:0] lane=req_strb[0]?0:req_strb[1]?1:req_strb[2]?2:3;
 wire [15:0] byte_addr={req_addr[13:0],lane};
 wire [7:0] byte_data=req_wdata>>(lane*8);
 wire [20:0] physical=21'h1f0000+{6'd0,(bank&&(backup_type==2)),req_addr[13:0]};
 assign req_ready=state==IDLE&&!rst;
 assign mem_valid=state==SEND||state==ERASE_SEND||state==PROG_SEND;
 always @(posedge clk)begin
   rsp_valid<=0;rsp_error<=0;
   if(dirty_clear)dirty<=0;
   if(mem_done&&!mem_error&&mem_write&&mem_addr>=21'h1f0000&&mem_addr<21'h1f8000&&!reset_cart&&!bypass)dirty<=1;
   if(rst)begin state<=IDLE;unlock<=0;id_mode<=0;program_byte<=0;bank_pending<=0;erase_armed<=0;bank<=0;end
   else begin
     if(reset_cart)begin unlock<=0;id_mode<=0;program_byte<=0;bank_pending<=0;erase_armed<=0;bank<=0;end
     case(state)
       IDLE:if(req_valid)begin
         mem_addr<=req_addr;mem_write<=req_write;mem_wdata<=req_wdata;mem_strb<=req_strb;
         if(!is_flash||!is_backup)state<=SEND;
         else if(!req_write)begin
           if(id_mode&&byte_addr<2)begin
             rsp_rdata<=backup_type==2?32'h13131362:32'h1b1b1b32;rsp_valid<=1;
           end else begin mem_addr<=physical;state<=SEND;end
         end else begin
           rsp_valid<=1;rsp_rdata<=0;
           if(program_byte)begin
             program_byte<=0;rsp_valid<=0;program_addr<=physical;program_be<=req_strb;program_data<=req_wdata;
             mem_addr<=physical;mem_write<=0;state<=PROG_SEND;
           end else if(byte_data==8'hf0)begin id_mode<=0;unlock<=0;erase_armed<=0;bank_pending<=0;end
           else if(bank_pending)begin if(byte_addr==0)bank<=byte_data[0];bank_pending<=0;unlock<=0;end
           else case(unlock)
             0:if(byte_addr==16'h5555&&byte_data==8'haa)unlock<=1;
             1:begin if(byte_addr==16'h2aaa&&byte_data==8'h55)unlock<=2;else unlock<=0;end
             2:begin
               unlock<=0;
               if(erase_armed)begin
                 erase_armed<=0;
                 if(byte_data==8'h30||(byte_addr==16'h5555&&byte_data==8'h10))begin
                   mem_write<=1;mem_wdata<=32'hffffffff;mem_strb<=15;rsp_valid<=0;state<=ERASE_SEND;
                   if(byte_data==8'h10)begin mem_addr<=21'h1f0000;erase_left<=backup_type==2?32768:16384;end
                   else begin mem_addr<={physical[20:10],10'd0};erase_left<=1024;end
                 end
               end else if(byte_addr==16'h5555)case(byte_data)
                 8'h90:id_mode<=1;8'h80:erase_armed<=1;
                 8'ha0:program_byte<=1;8'hb0:bank_pending<=1;
               endcase
             end
             default:unlock<=0;
           endcase
         end
       end
       SEND:if(mem_ready)state<=WAIT;
       WAIT:if(mem_done)begin rsp_valid<=1;rsp_rdata<=mem_rdata;rsp_error<=mem_error;state<=IDLE;end
       PROG_SEND:if(mem_ready)state<=PROG_WAIT;
       PROG_WAIT:if(mem_done)begin
         if(mem_error)begin rsp_valid<=1;rsp_error<=1;state<=IDLE;end
         else begin mem_addr<=program_addr;mem_write<=1;mem_wdata<=program_data&mem_rdata;mem_strb<=program_be;state<=SEND;end
       end
       ERASE_SEND:if(mem_ready)state<=ERASE_WAIT;
       ERASE_WAIT:if(mem_done)begin
         if(mem_error||erase_left==1)begin rsp_valid<=1;rsp_error<=mem_error;state<=IDLE;end
         else begin erase_left<=erase_left-1;mem_addr<=mem_addr+1;state<=ERASE_SEND;end
       end
       default:state<=IDLE;
     endcase
   end
 end
endmodule
