`timescale 1ns/1ps
module tb_gba_core;
 reg raw16=0,raw50=0,run=0,menu=1;always #30 raw16=~raw16;always #10 raw50=~raw50;
 wire clk16,clk50,paused;
 reg [2:0]rs=0;reg [3:0]boot=0;
 always @(posedge raw16)begin
   rs<={rs[1:0],run};
   if(!rs[2])boot<=0;else if(!(&boot))boot<=boot+1;
 end
 wire resetn=rs[2];wire [2:0]loading=rs[2]&&!boot[3]?3'd1:3'd0;
 gba_clock_pause gate(.mclk(raw16),.fclk(raw50),.run(run&&boot[3]),.pause_request(menu),
   .core_mclk(clk16),.core_fclk(clk50),.paused(paused));
 wire on;wire [27:0]pc;
 wire [25:2]a;wire [31:0]d;reg [31:0]q[1:3];wire rd,wr;wire [3:0]be;wire [1:0]port;
 reg ready=0;wire [7:0]x,y;wire [17:0]pixel;wire we;wire [15:0]al,ar;
 gba_core dut(.clk16(clk16),.clk50(clk50),.resetn(resetn),.backup_type(3'd3),.joy_btns(12'd0),
 .loading(loading),.loader_do(8'd0),.loader_do_valid(1'b0),.gba_on(on),.debug_pc(pc),
 .cpu_mem_addr(a),.cpu_mem_wdata(d),.cpu_mem_rdata(q),.cpu_mem_rd(rd),.cpu_mem_wr(wr),
 .cpu_mem_be(be),.cpu_mem_ready(ready),.backup_written(1'b0),.cpu_mem_port(port),
 .eeprom_clk(clk50),.eeprom_rd(1'b0),.eeprom_wr(1'b0),.eeprom_addr(13'd0),.eeprom_rdata(),.eeprom_wdata(8'd0),
 .cartram_dirty_clear(1'b0),.cartram_dirty(),.config_backup_type(),
 .pixel_out_x(x),.pixel_out_y(y),.pixel_out_data(pixel),.pixel_out_we(we),
 .sound_out_left(al),.sound_out_right(ar));
 reg [31:0]rom[0:2097151];reg [31:0]ram[0:98303];
 reg [31:0]value;reg pending=0;reg [23:0]addr;reg write;reg [31:0]wd;
 reg [3:0]b;reg [1:0]p;integer tx=0,cycles=0,pix=0,frames=0,known=0;
 integer ram_index,game_cycles=0,game_frames=0;
 reg [17:0] framebuffer[0:38399];
 integer image_file;
 reg [27:0] trace_pc[0:31];reg [31:0]trace_code[0:31];integer trace_index=0;
 initial begin
   if($test$plusargs("intrwait"))begin
     for(integer i=0;i<2097152;i=i+1)rom[i]=0;
     // Define the upstream unconnected input for simulation. This regression
     // does not exercise DMA open-bus semantics; no board tie-off is assumed.
     force dut.dma.dma_bus_unread=1'b0;
   end
   $readmemh("rom.hex",rom);
   for(integer i=0;i<98304;i=i+1)ram[i]=0;
   q[1]=0;q[2]=0;q[3]=0;
   repeat(6)@(negedge raw16);run=1;
   wait(paused);repeat(6)@(negedge raw16);
   if(!on)$fatal(1,"menu gated core before cartridge loading handshake");
   menu=0;wait(!paused);
 end
 always @(posedge clk16)begin
   ready<=0;
   if(resetn)begin
     cycles=cycles+1;
     if(pc>=28'h8000000)game_cycles=game_cycles+1;
     if(dut.cpu_en&&!dut.halt)begin
       trace_pc[trace_index%32]=dut.cpu.cmd_addr;trace_code[trace_index%32]=dut.cpu.cmd;trace_index=trace_index+1;
     end
     // A normal SWI return at 0x170 prefetches 0x174/178. Fetch PC alone
     // must not classify a pipelined return as an exception.
     if((pc==28'h174 && dut.cpu.cpsr[4:0]==5'h1b) ||
        (pc==28'h178 && dut.cpu.cpsr[4:0]==5'h11))begin
       $display("GBA_EXCEPTION pc=%h lr=%h und_lr=%h abt_lr=%h cpsr=%h sp=%h",pc,dut.cpu.re,dut.cpu.re_und,dut.cpu.re_abt,dut.cpu.cpsr,dut.cpu.rd);
       for(integer i=0;i<32;i=i+1)$display("GBA_TRACE pc=%h cmd=%h",trace_pc[(trace_index+i)%32],trace_code[(trace_index+i)%32]);
       $fatal(1,"unexpected GBA exception");
     end
     if(cycles>30 && cycles<4000 && dut.rom_en===1'bx)begin
       $display("CPU_X cycle=%d pc=%h cmd=%h code=%h en=%b int=%b wait=%b hold=%b flags=%b%b%b%b rn=%h rm=%h cpsr_t=%b",cycles,pc,dut.cpu.cmd,dut.cpu.code,dut.cpu_en,dut.cpu.int_all,dut.cpu.wait_en,dut.cpu.hold_en,dut.cpu.cpsr_n,dut.cpu.cpsr_z,dut.cpu.cpsr_c,dut.cpu.cpsr_v,dut.cpu.rn,dut.cpu.code_rm,dut.cpu.cpsr_t);
       $fatal(1,"unknown ROM request");
     end
     if((rd||wr)&&!pending&&!ready)begin pending<=1;addr<=a;write<=wr;wd<=d;b<=be;p<=port;end
     if(pending)begin
       if(!addr[23])value=rom[addr[20:0]];
       else begin
         ram_index=(addr[23:16]==8'h80) ? {16'd0,addr[15:0]} : 65536+{18'd0,addr[13:0]};
         value=ram[ram_index];
       end
       if(write&&addr[23])for(integer i=0;i<4;i=i+1)if(b[i])ram[ram_index][8*i+:8]<=wd[8*i+:8];
       case(b)
         1:value={4{value[7:0]}};2:value={4{value[15:8]}};
         4:value={4{value[23:16]}};8:value={4{value[31:24]}};
         3:value={2{value[15:0]}};12:value={2{value[31:16]}};
       endcase
       q[p]<=value;ready<=1;pending<=0;tx=tx+1;
     end
     if(cycles%100000==0)$display("GBA_CORE_PROGRESS cycles=%d pc=%h on=%b tx=%d frames=%d pix=%d known=%d halt=%b line=%d gcycles=%d",cycles,pc,on,tx,frames,pix,known,dut.halt,dut.gpu.igba_gpu_timing.linecounter,dut.gpu.igba_gpu_timing.cycles_reg);
     if(cycles==30000 && tx==0)$fatal(1,"no external transactions");
     if($test$plusargs("intrwait"))begin
       if(ram[0]===32'h600d600d)begin
         if(ram[1]!==4 || ram[2]!==4)$fatal(1,"wrong IRQ/return count");
         $display("GBA_INTRWAIT_PASS cycles=%0d returns=%0d irqs=%0d",cycles,ram[1],ram[2]);$finish;
       end
       if(ram[0]===32'hbad0bad0)$fatal(1,"IntrWait clobbered callee-saved registers");
       if(cycles==2000000)$fatal(1,"BIOS IntrWait failed to return four times");
     end else if(($test$plusargs("performance") ? ram[65539][15:0]>=3 : game_frames==3) || cycles==3000000)begin
       if($test$plusargs("performance"))begin
         $display("GBA_CPU_REFERENCE loops_per_visible_frame=%0d SRAM=%h %h %h %h",ram[65538][23:0],ram[65536],ram[65537],ram[65538],ram[65539]);
         if(ram[65536]!==32'h5653394b||ram[65538][23:0]==0||ram[65539][15:0]<3)$fatal(1,"performance mailbox missing");
       end
       if(tx<100||frames<1||known<100)$fatal(1,"core failed to execute/render");
       if(game_cycles<1000)$fatal(1,"still in BIOS, not game execution");
       image_file=$fopen("game.ppm","w");
       $fwrite(image_file,"P3%c240 160%c255%c",10,10,10);
       for(integer i=0;i<38400;i=i+1)
         $fwrite(image_file,"%0d %0d %0d%c",framebuffer[i][17:12]*255/63,framebuffer[i][11:6]*255/63,framebuffer[i][5:0]*255/63,10);
       $fclose(image_file);
       $display("GBA_CORE_SMOKE_PASS tx=%d frames=%d pixels=%d known=%d pc=%h",tx,frames,pix,known,pc);$finish;
     end
   end
 end
 always @(posedge clk50)if(we&&x<240&&y<160)begin
   framebuffer[y*240+x]=pixel;
   pix=pix+1;if((^pixel)!==1'bx)known=known+1;
   if(x==239&&y==159)begin frames=frames+1;if(game_cycles>1000)game_frames=game_frames+1;end
 end
 initial begin #190000000;$fatal(1,"timeout");end
endmodule
