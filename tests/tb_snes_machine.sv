`timescale 1ns/1ps

// SNES integration against a timed CL2 SDRAM model, including full-frame coverage.
module tb_snes_machine;
    localparam real T = 11.636;
    logic fclk = 0;
    always #(T / 2) fclk = ~fclk;
    logic sdpin;
    // Pin clock at 270 deg plus the same output delay as the command pins.
    localparam real T_OUT = 3.5, T_IN = 1.5;
    always @(fclk) sdpin <= #(T * 0.75 + T_OUT) fclk;

    // NES clock = fclk / 4, rising together with fclk
    logic clk = 0;
    int div = 0;
    always @(posedge fclk) begin
        div <= (div + 1) % 4;
        if (div == 1) clk <= 1;
        if (div == 3) clk <= 0;
    end


    logic resetn=0,loading=0,load_strobe=0;
    logic [7:0] load_data=0;
    wire [31:0] dq;wire [10:0] a;wire [1:0] ba;wire nras,ncas,nwe;
    wire [7:0] dout;wire busy,done,fail,run;
    wire dotclk,hde,vde;wire [8:0] x,y;wire [14:0] pixel;
    reg pause_request=0,maint=0,maint_we=0,maint_oe=0;
    reg [16:0]maint_addr=0;reg [7:0]maint_data=0;
    wire paused;
    snes_machine dut(.clk,.fclk,.rst(!resetn),.fresetn(resetn),.loading,.load_strobe,.load_data,
      .pause_req(pause_request),.paused,.save_active(maint),.save_we(maint_we),.save_oe(maint_oe),.save_addr(maint_addr),.save_data(maint_data),.dirty_clear(1'b0),.nes_run(1'b1),.joy1(12'h002),.joy2(12'h001),.mem_active(1'b0),.mem_we(1'b0),.mem_oe(1'b0),
      .mem_addr(22'd0),.mem_din(8'd0),.doutB(dout),.sdram_busy(busy),.loader_done(done),.loader_fail(fail),
      .sdram_addr(a),.sdram_ba(ba),.sdram_ras_n(nras),.sdram_cas_n(ncas),.sdram_we_n(nwe),.sdram_dq(dq),
      .dotclk,.hde,.vde,.x,.y,.pixel,.run);
    // ---------------- SDRAM model
    logic [31:0] mem [int];
    logic [10:0] open_row [0:3];
    bit row_open [0:3];
    real t_act [0:3];
    real t_last_act = -1000;
    int errors = 0;
    logic [31:0] dq_drive = 'z;
    assign #(T_IN) dq = dq_drive;
    // what the SDRAM sees, after the FPGA output delay
    wire [31:0] dq_m;
    wire [10:0] a_m;
    wire [1:0]  ba_m;
    wire nras_m, ncas_m, nwe_m;
    assign #(T_OUT) dq_m = dq;
    assign #(T_OUT) a_m = a;
    assign #(T_OUT) ba_m = ba;
    assign #(T_OUT) {nras_m, ncas_m, nwe_m} = {nras, ncas, nwe};
    logic mode_set = 0;
    int refreshes = 0;

    task automatic err(input string s);
        errors++;
        $display("FAIL @%0t: %s", $time, s);
    endtask

    // CL2: data tAC (5.4 ns) after the first edge following READ, held tOH.
    task automatic drive_read(input logic [31:0] v);
        fork
            begin
                @(posedge sdpin); #5.4 dq_drive = v;
                @(posedge sdpin); #2.5 dq_drive = 'z;
            end
        join_none
    endtask

    always @(posedge sdpin) begin
        case ({nras_m, ncas_m, nwe_m})
            3'b011: begin   // ACTIVE
                if (row_open[ba_m]) err("ACTIVE to a bank with an open row");
                if ($realtime - t_last_act < 60.0) err($sformatf("tRC violated: %0.1f ns", $realtime - t_last_act));
                row_open[ba_m] = 1;
                open_row[ba_m] = a_m;
                t_act[ba_m] = $realtime;
                t_last_act = $realtime;
            end
            3'b101, 3'b100: begin   // READ / WRITE
                int key;
                if (!row_open[ba_m]) err("READ/WRITE without ACTIVE");
                if ($realtime - t_act[ba_m] < 18.0) err($sformatf("tRCD violated: %0.1f ns", $realtime - t_act[ba_m]));
                if (!a_m[10]) err("no auto precharge");
                key = {ba_m, open_row[ba_m], a_m[7:0]};
                if (nwe_m == 1'b0) begin
                    mem[key] = dq_m;
                end else begin
                    drive_read(mem.exists(key) ? mem[key] : 32'hx);
                end
                // auto precharge after tRAS from ACTIVE
                if ($realtime - t_act[ba_m] < 42.0 - 11.7) err($sformatf("tRAS too short: %0.1f ns", $realtime - t_act[ba_m]));
                row_open[ba_m] = 0;
            end
            3'b001: begin
                refreshes++;
                if ($realtime - t_last_act < 60.0) err("REFRESH within tRC of ACTIVE");
                t_last_act = $realtime;
            end
            3'b000: mode_set = (a_m[6:4] == 3'd2 && a_m[2:0] == 3'd0);
            default: ;
        endcase
    end

    reg capture=0, dot_previous=0;
    bit [65535:0] covered='0;
    integer captured=0,bad_pixels=0;
    always @(posedge clk) begin
      dot_previous<=dotclk;
      if(capture && dotclk && !dot_previous && hde && vde && y[7:0]<224) begin
        covered[{y[7:0],x[8:1]}]=1;
        captured=captured+1;
        if(pixel!==15'h001f)begin
          if(bad_pixels<8)$display("BAD_PIXEL x=%d y=%d rgb=%h",x[8:1],y[7:0],pixel);
          bad_pixels=bad_pixels+1;
        end
      end
    end
    reg [31:0] rom[0:8191];
    initial begin
      $readmemh("build/snes/diagnostic.hex",rom);
      for(integer i=0;i<8192;i=i+1)mem[i]=rom[i];
      #100;resetn=1;
      wait(!busy);
      // Exercise the actual streaming parser but retain preloaded SDRAM data.
      @(negedge clk);loading=1;repeat(2)@(negedge clk);
      for(integer i=0;i<32768;i=i+1)begin
        load_data=rom[i/4]>>(8*(i%4));load_strobe=1;
        @(negedge clk);load_strobe=0;repeat(7)@(negedge clk);
      end
      loading=0;wait(done);#1;
      if(fail)$fatal(1,"loader rejected diagnostic");
      while(!mem.exists('h180000))@(posedge clk);
      if(mem['h180000]!==32'ha5a5a5a5)$fatal(1,"CPU/WRAM test failed");
      $display("WRAM_OK");
      repeat(10000)@(posedge clk);
      $display("VIDEO hde=%b vde=%b pixel=%h",hde,vde,pixel);
      wait(hde&&vde&&pixel==15'h001f);
      while(!mem.exists('h18012f))@(posedge clk);
      for(integer i=0;i<32;i=i+1)
        if(mem['h180200+i]!==32'h01010101*(8'ha0+i))$fatal(1,"DMA ROM -> WRAM mismatch %d",i);
      for(integer i=0;i<16;i=i+1)begin
        if(mem['h180100+i]!==32'h01010101*(i==0))$fatal(1,"pad1 bit %d",i);
        if(mem['h180120+i]!==32'h01010101*(i==8))$fatal(1,"pad2 bit %d",i);
      end
      @(negedge vde); @(posedge vde); capture=1;
      @(negedge vde); capture=0;
      $display("FRAME captured=%d unique=%d bad=%d",captured,$countones(covered),bad_pixels);
      if($countones(covered)!=256*224 || bad_pixels!=0)$fatal(1,"full-frame capture corrupt");
      @(negedge clk);pause_request=1;wait(paused);@(negedge clk);maint=1;
      for(integer i=0;i<8;i=i+1)begin
        maint_addr=i;maint_data=8'hd0+i;maint_we=1;
        repeat(4)@(negedge clk);maint_we=0;repeat(12)@(negedge clk);
      end
      maint_oe=1;
      for(integer i=0;i<8;i=i+1)begin
        maint_addr=i;repeat(16)@(negedge clk);
        if(dout!==8'hd0+i)$fatal(1,"SRAM maintenance byte %d read=%h",i,dout);
      end
      maint=0;maint_oe=0;pause_request=0;repeat(200)@(negedge clk);
      if(paused)$fatal(1,"core failed to resume");
      if(errors)$fatal(1,"SDRAM timing failed");
      $display("SNES_MACHINE_PASS: packed ROM, reset vector, CPU, WRAM, DMA, two pads, PPU RGB555");$finish;
    end
    initial begin #80000000;$fatal(1,"SNES timeout PC=%h ROM=%h WRAM=%h",dut.snes.CA,dut.ra,dut.wa);end
endmodule

