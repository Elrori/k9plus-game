`timescale 1ns/1ps
module tb_nes_rom_quirks;
    reg clk=0;
    always #5 clk=~clk;
    reg reset=1, strobe=0;
    reg [7:0] data=0;
    wire match_rom;
    reg [7:0] rom[0:262159];
    k9_nes_rom_quirks dut(clk,reset,strobe,data,match_rom);
    task send_rom(input corrupt);
        @(negedge clk); reset=1; strobe=0;
        @(negedge clk); reset=0;
        for(integer i=0;i<262160;i=i+1) begin
            data=rom[i] ^ ((corrupt && i==100) ? 8'h01 : 8'h00);
            strobe=1;
            @(negedge clk); strobe=0;
            if(i<262159 && match_rom) $fatal(1,"Matched truncated ROM");
            @(negedge clk);
        end
    endtask
    initial begin
        $readmemh("rom.hex",rom);
        send_rom(0);
        if(!match_rom) $fatal(1,"Known image was not recognized");
        strobe=1; data=0; @(negedge clk); strobe=0;
        if(match_rom) $fatal(1,"Extra byte retained compatibility");
        send_rom(1);
        if(match_rom) $fatal(1,"Changed image got compatibility");
        send_rom(0);
        if(!match_rom) $fatal(1,"Reload failed");
        reset=1; @(negedge clk);
        if(match_rom) $fatal(1,"Reset retained compatibility");
        $display("NES_ROM_QUIRKS_PASS: exact image, truncation, mutation, extra, reload");
        $finish;
    end
endmodule
