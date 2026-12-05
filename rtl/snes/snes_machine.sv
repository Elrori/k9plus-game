`timescale 1ns/1ps
// Board-independent integration, also exercised against the timed SDRAM model.
module snes_machine(
 input clk,fclk,rst,fresetn,loading,load_strobe,nes_run,
 input pause_req,save_active,save_we,save_oe,dirty_clear,
 input [16:0] save_addr,input [7:0] save_data,
 output reg dirty=0,output wire paused,output wire has_save,
 input [7:0] load_data, input [11:0] joy1,joy2,
 input mem_active,mem_we,mem_oe,input [21:0] mem_addr,input [7:0] mem_din,
 output [7:0] doutB,output sdram_busy,loader_done,loader_fail,
 output [63:0] loader_flags,
 output [10:0] sdram_addr,output [1:0] sdram_ba,
 output sdram_ras_n,sdram_cas_n,sdram_we_n,inout [31:0] sdram_dq,
 output dotclk,hde,vde,output [8:0] x,y,output [14:0] pixel,
 output [15:0] audio_l,audio_r,output audio_ready,output run);
 wire [7:0] wq;
 // Isolate the SDRAM clock domain from the CPU's combinational data path.
 // Requests start early enough for this extra master-clock register.
 reg [7:0] cartridge_q=0,wram_q=0;
 always @(posedge clk)begin cartridge_q<=doutB;wram_q<=wq;end
    wire rce,roe,bce,boe,bwe,wce,woe,wwe,brd,wrd;
    wire core_clk;
    reg core_ce=1;
    reg [4:0] settle=0;
    always @(negedge clk)begin
      if(!run)begin core_ce<=1;settle<=0;end
      else if(pause_req)begin core_ce<=0;settle<=0;end
      else if(settle!=31)settle<=settle+1;
      else core_ce<=1;
    end
    BUFGCE core_gate(.I(clk),.CE(core_ce),.O(core_clk));
    reg [4:0] stopped=0;
    always @(posedge clk)if(core_ce)stopped<=0;else if(stopped!=31)stopped<=stopped+1;
    assign paused=!run||stopped==31;
    wire [23:0] count,rom_mask,ram_mask;
    assign has_save=ram_mask!=0;
    always @(posedge clk)begin
      if(rst||loading||dirty_clear)dirty<=0;
      else if(run&&core_ce&&!bce&&!bwe&&has_save)dirty<=1;
    end
    wire [7:0] rom_type;
    wire copier,pal;
    assign loader_flags={32'h534e4553,24'd0,rom_type};
    snes_loader loader(.clk,.rst,.loading,.strobe(load_strobe),.data(load_data),
      .done(loader_done),.fail(loader_fail),.count,.rom_type,.rom_mask,.ram_mask,.copier,.pal);
    reg [23:0] pack_data=0,dl_addr=0;
    reg [31:0] dl_data=0;
    reg dl_we=0,dl_we_d=0,clkref=0;
    always @(posedge clk)begin
      clkref<=~clkref;dl_we<=0;dl_we_d<=dl_we;
      if(loading&&load_strobe)begin
        pack_data<={load_data,pack_data[23:8]};
        if(count[1:0]==3)begin
          dl_addr<={count[23:2],2'b00};dl_data<={load_data,pack_data};dl_we<=1;
        end
      end
    end
    assign run= !rst && nes_run && !loading && !sdram_busy && loader_done && !loader_fail;
    wire [23:0] ra;
    wire [19:0] ba;
    wire [16:0] wa;
    wire [7:0] bd,wd;
    wire [23:0] addrB=loading?dl_addr:save_active?{7'b1000001,save_addr}:mem_active?{2'd0,mem_addr}:
      !bce?{7'b1000001,ba[16:0]}:ra+(copier?24'd512:24'd0);
    wire weB=loading?(dl_we|dl_we_d):save_active?save_we:mem_active?mem_we:run&&!bce&&!bwe;
    wire oeB=loading?1'b0:save_active?save_oe:mem_active?mem_oe:run&&(!bce?!brd:!rce);
    wire [31:0] dinB=loading?dl_data:save_active?{4{save_data}}:mem_active?{4{mem_din}}:{4{bd}};
    sdram_snes sdram(.clk(fclk),.resetn(fresetn),.clkref,.busy(sdram_busy),
      .SDRAM_DQ(sdram_dq),.SDRAM_A(sdram_addr),.SDRAM_BA(sdram_ba),
      .SDRAM_nRAS(sdram_ras_n),.SDRAM_nCAS(sdram_cas_n),.SDRAM_nWE(sdram_we_n),
      .addrA({5'b11000,wa}),.weA(run&&!wce&&!wwe),.dinA(wd),
      .oeA(run&&!wce&&!wrd),.doutA(wq),.addrB,.weB,.dinB,.oeB,.doutB);
    wire [15:0] va1,va2,aa;
    wire [7:0] vd1,vd2,ad;
    reg [7:0] vq1,vq2,aq;
    wire vw1,vw2,ace,aoe,awe;
    (* ram_style="block" *) reg [7:0] vram1[0:32767],vram2[0:32767],aram[0:65535];
    always @(posedge core_clk)begin
      vq1<=vram1[va1[14:0]];vq2<=vram2[va2[14:0]];aq<=aram[aa];
      if(run&&!vw1)vram1[va1[14:0]]<=vd1;
      if(run&&!vw2)vram2[va2[14:0]]<=vd2;
      if(run&&!ace&&!awe)aram[aa]<=ad;
    end
    wire joy_strb,jclk1,jclk2;
    reg [15:0] js1=0,js2=0;
    reg jc1=0,jc2=0;
    always @(posedge core_clk)begin
      jc1<=jclk1;jc2<=jclk2;
      if(joy_strb)begin
        js1<={4'd0,joy1[11:10],joy1[9],joy1[0],joy1[7:2],joy1[8],joy1[1]};
        js2<={4'd0,joy2[11:10],joy2[9],joy2[0],joy2[7:2],joy2[8],joy2[1]};
      end else begin
        if(jc1&&!jclk1)js1<={1'b1,js1[15:1]};
        if(jc2&&!jclk2)js2<={1'b1,js2[15:1]};
      end
    end
    wire raw_audio_ready;
    assign audio_ready=raw_audio_ready&&core_ce;
    main snes(.MCLK(core_clk),.RESET_N(run),.ENABLE(1'b1),
      .ROM_TYPE(rom_type),.ROM_MASK(rom_mask),.RAM_MASK(ram_mask),
      .ROM_ADDR(ra),.ROM_Q({8'd0,cartridge_q}),.ROM_CE_N(rce),.ROM_OE_N(roe),
      .BSRAM_ADDR(ba),.BSRAM_D(bd),.BSRAM_Q(cartridge_q),.BSRAM_CE_N(bce),.BSRAM_OE_N(boe),.BSRAM_WE_N(bwe),.BSRAM_RD_N(brd),
      .WRAM_ADDR(wa),.WRAM_D(wd),.WRAM_Q(wram_q),.WRAM_CE_N(wce),.WRAM_OE_N(woe),.WRAM_WE_N(wwe),.WRAM_RD_N(wrd),
      .VRAM1_ADDR(va1),.VRAM1_DI(vq1),.VRAM1_DO(vd1),.VRAM1_WE_N(vw1),
      .VRAM2_ADDR(va2),.VRAM2_DI(vq2),.VRAM2_DO(vd2),.VRAM2_WE_N(vw2),
      .ARAM_ADDR(aa),.ARAM_D(ad),.ARAM_Q(aq),.ARAM_CE_N(ace),.ARAM_OE_N(aoe),.ARAM_WE_N(awe),
      .BLEND(1'b0),.PAL(pal),.DIS_SHORTLINE(1'b0),
      .DOTCLK(dotclk),.RGB_OUT(pixel),.HBLANKn(hde),.VBLANKn(vde),.X_OUT(x),.Y_OUT(y),
      .JOY1_DI({1'b1,~js1[0]}),.JOY2_DI({1'b1,~js2[0]}),
      .JOY_STRB(joy_strb),.JOY1_CLK(jclk1),.JOY2_CLK(jclk2),.JOY2_P6_in(1'b1),
      .EXT_RTC(65'd0),.SPC_MODE(1'b0),.IO_ADDR(17'd0),.IO_DAT(16'd0),.IO_WR(1'b0),
      .AUDIO_L(audio_l),.AUDIO_R(audio_r),.AUDIO_READY(raw_audio_ready),.AUDIO_EN(1'b1),
      .DBG_SEL(8'd0),.DBG_REG(8'd0),.DBG_DAT_IN(8'd0),.DBG_REG_WR(1'b0));
endmodule
