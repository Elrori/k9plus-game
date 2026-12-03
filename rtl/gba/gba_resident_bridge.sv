// Resident first-stage memory map. CPU and debug share one packed/RMW backend.
// ROM <=7.5MiB; EWRAM=0x780000, backup=0x7c0000 (128KiB).
module gba_resident_bridge(
 input wire mclk, resetn, input wire cpu_rd,cpu_wr,input wire cpu_paused,
 input wire [25:2] cpu_addr, input wire [31:0] cpu_wdata,
 input wire [3:0] cpu_be, input wire [1:0] cpu_port,
 output logic [31:0] cpu_rdata [1:3], output logic cpu_ready,
 input wire clk,rst, input wire enabled,input wire maintenance,
 input wire host_valid, output wire host_ready, input wire host_write,
 input wire [20:0] host_addr, input wire [31:0] host_wdata,
 input wire [3:0] host_strb, output logic host_done,
 output logic [31:0] host_rdata,
 output wire req_valid,input wire req_ready,output wire req_write,
 output wire [20:0] req_addr,output wire [31:0] req_wdata,
 output wire [3:0] req_strb,input wire rsp_valid,
 input wire [31:0] rsp_rdata,input wire rsp_error,
 output logic fault,output logic [31:0] transactions,
 output logic req_rom,output logic [24:0] req_rom_addr,output wire req_host,output wire quiescent
);
 logic request_toggle=0, response_toggle=0;
 logic [23:0] ca; logic [31:0] cd; logic [3:0] cb;
 logic cw; logic [1:0] cp;
 (* ASYNC_REG="TRUE" *) logic [1:0] rs=0, qs=0;
 (* ASYNC_REG="TRUE" *) logic [1:0] cpu_reset_sync=0;
 logic [31:0] response_data; logic [3:0] response_be; logic response_error;
 logic [1:0] response_port; logic pending=0;
 logic [31:0] expanded_data;
 // Small CPU-clock L1: a hit avoids both CDC round trips and the packed
 // SDRAM/cache arbitration. ROM only: EWRAM/backup writes cannot alias it.
 // Synchronous tag/data reads infer BRAM rather than a large LUT mux.
 // The valid bit fits in the existing BRAM width. Serial invalidation
 // removes 512 resettable FFs and their address decode/read mux. Requests
 // bypass L1 during the 512-cycle clear; the CPU need not wait for it.
 (* ram_style="block" *) logic [47:0] l1 [0:511];
 logic l1_clearing=1; logic [8:0] l1_clear_index=0;
 logic [47:0] l1_q;
 wire l1_fill = pending && rs[1]==request_toggle && !cpu_paused &&
                !cw && !ca[23] && !response_error;
 always @(posedge mclk) begin
   if(!resetn)begin l1_clearing<=1; l1_clear_index<=0; end
   else begin
     if(l1_clearing)begin
       if(l1_clear_index==511)l1_clearing<=0;
       else l1_clear_index<=l1_clear_index+1'b1;
     end
     // A single muxed write port preserves BRAM inference.
     if(l1_clearing || l1_fill)
       l1[l1_clearing ? l1_clear_index : ca[8:0]] <=
         l1_clearing ? 48'd0 : {1'b1,ca[23:9],response_data};
   end
 end
 logic [23:0] lookup_addr; logic [3:0] lookup_be;
 logic [1:0] lookup_port; logic lookup=0;
 logic [31:0] hit_data;
 always @* begin
   case(lookup_be)
     1:hit_data={4{l1_q[7:0]}};2:hit_data={4{l1_q[15:8]}};
     4:hit_data={4{l1_q[23:16]}};8:hit_data={4{l1_q[31:24]}};
     3:hit_data={2{l1_q[15:0]}};12:hit_data={2{l1_q[31:16]}};
     default:hit_data=l1_q[31:0];
   endcase
 end
 always @(posedge mclk) begin
   rs <= {rs[0],response_toggle}; if(!cpu_paused)cpu_ready <= 0;
   if(!resetn) begin request_toggle<=0; pending<=0;rs<=0;lookup<=0;
     cpu_rdata[1]<=0;cpu_rdata[2]<=0;cpu_rdata[3]<=0;
   end else begin
     if((cpu_rd||cpu_wr)&&!pending&&!lookup&&!cpu_ready&&!cpu_paused) begin
       ca<=cpu_addr;cd<=cpu_wdata;cb<=cpu_be;cw<=cpu_wr;cp<=cpu_port;
       if(cpu_rd&&!cpu_wr&&!cpu_addr[25]&&!l1_clearing)begin
         lookup<=1;lookup_addr<=cpu_addr;lookup_be<=cpu_be;lookup_port<=cpu_port;
         l1_q<=l1[cpu_addr[10:2]];
       end else begin request_toggle<=!request_toggle;pending<=1;end
     end
     if(lookup&&!cpu_paused)begin
       lookup<=0;
       if(l1_q[47]&&l1_q[46:32]==lookup_addr[23:9])begin
         cpu_rdata[lookup_port]<=hit_data;cpu_ready<=1;
       end else begin request_toggle<=!request_toggle;pending<=1;end
     end
     if(pending && rs[1]==request_toggle && !cpu_paused) begin
       case(response_port)
         1:cpu_rdata[1]<=expanded_data;
         2:cpu_rdata[2]<=expanded_data;
         3:cpu_rdata[3]<=expanded_data;
       endcase
       cpu_ready<=1; pending<=0;
     end
   end
 end
 logic [1:0] state=0; logic owner=0; logic seen=0;
 assign quiescent=state==0&&qs[1]==seen;
 assign req_host=!owner;
 always @* begin
   case(response_be)
     1:expanded_data={4{response_data[7:0]}};
     2:expanded_data={4{response_data[15:8]}};
     4:expanded_data={4{response_data[23:16]}};
     8:expanded_data={4{response_data[31:24]}};
     3:expanded_data={2{response_data[15:0]}};
     12:expanded_data={2{response_data[31:16]}};
     default:expanded_data=response_data;
   endcase
 end
 logic w;logic [20:0] addr;logic [31:0] data;logic [3:0] be;
 assign host_ready=!rst&&state==0&&((!enabled&&!cpu_reset_sync[1])||(maintenance&&qs[1]==seen));
 assign req_valid=!rst&&state==1;assign req_write=w;
 assign req_addr=addr;assign req_wdata=data;assign req_strb=be;
 always @(posedge clk) begin
   qs<={qs[0],request_toggle};cpu_reset_sync<={cpu_reset_sync[0],resetn};host_done<=0;
   if(rst) begin state<=0;seen<=0;qs<=0;response_toggle<=0;fault<=0;transactions<=0;end
   else if(enabled&&!cpu_reset_sync[1])begin
     // Soft reset does not drop cartridge run. Reset both handshake epochs
     // together or resetting the CPU toggle replays its previous request.
     state<=0;seen<=0;qs<=0;response_toggle<=0;
   end
   else if(!enabled&&owner&&state!=0)begin
     // Abandon a stopped CPU request; backend wrapper independently drains
     // its physical transaction before accepting a new host operation.
     state<=0;seen<=0;qs<=0;response_toggle<=0;
   end
   else case(state)
     0:begin
       if(!enabled)begin seen<=0;qs<=0;response_toggle<=0;end
       if(host_valid&&host_ready) begin
         owner<=0;w<=host_write;addr<=host_addr;data<=host_wdata;be<=host_strb;state<=1;req_rom<=0;
       end else if(enabled && qs[1]!=seen) begin
         owner<=1;seen<=qs[1];w<=cw;data<=cd;be<=cb;state<=1;
         req_rom<=!ca[23];req_rom_addr<={ca[22:0],2'b0};
         if(!ca[23]) addr<=ca[20:0];
         else if(ca[23:16]==8'h80) addr<=21'h1e0000+ca[15:0];
         else addr<=21'h1f0000+{7'd0,ca[13:0]};
       end
     end
     1:if(req_ready) state<=2;
     2:if(rsp_valid) begin
       fault<=fault|rsp_error;transactions<=transactions+1;
       if(owner) begin response_data<=rsp_rdata;response_be<=cb;response_port<=cp;response_error<=rsp_error;
         response_toggle<=seen;
       end else begin host_rdata<=rsp_rdata;host_done<=1;end
       state<=0;
     end
     default:state<=0;
   endcase
 end
endmodule
