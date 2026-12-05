`timescale 1ns/1ps
module tb_nes_n163_compat;
    reg clk=0;
    always #5 clk=~clk;
    reg ce=0, reset=1, prg_write=0;
    reg [63:0] flags=64'h2313;
    reg [15:0] prg_ain=0;
    reg [7:0] prg_din=0;
    reg [13:0] chr_ain=0;
    wire [21:0] chr_aout;
    wire chr_allow, vram_ce;
    cart_top dut(.clk(clk), .ce(ce), .ppu_ce(1'b0), .reset(reset),
        .ppuflags(20'd0), .flags(flags), .prg_ain(prg_ain),
        .prg_read(1'b0), .prg_write(prg_write), .prg_din(prg_din),
        .prg_from_ram(8'd0), .chr_read(1'b1), .chr_write(1'b0),
        .chr_din(8'd0), .chr_ain(chr_ain), .chr_aout(chr_aout),
        .chr_allow(chr_allow), .vram_ce(vram_ce), .mapper_data_in(8'd0),
        .audio_in(16'd0), .diskside(2'd0), .fds_busy(1'b0), .fds_eject(1'b0));
    task bank_write(input [15:0] address, input [7:0] value);
        @(negedge clk); ce=1; prg_write=1; prg_ain=address; prg_din=value;
        @(negedge clk); ce=0; prg_write=0;
    endtask
    task check_address(input [13:0] address, input [21:0] expected, input writable);
        chr_ain=address; #1;
        if(chr_aout !== expected || (chr_allow || vram_ce) !== writable)
            $fatal(1,"CHR %04x got %06x write=%b expected %06x write=%b",
                address,chr_aout,chr_allow||vram_ce,expected,writable);
    endtask
    initial begin
        repeat(4) @(negedge clk); reset=0;
        bank_write(16'he800,8'h01);
        // All 32 extended banks: separate CHR memory only for the exact ROM.
        for(integer b=0;b<32;b=b+1) begin
            bank_write(16'hb800,8'he0+b);
            bank_write(16'hc000,8'he0+b);
            flags[35]=0;
            check_address(14'h1f40,22'h300340+((b&1)<<10),1);
            check_address(14'h2340,22'h300340+((b&1)<<10),1);
            flags[35]=1;
            check_address(14'h1f40,22'h3f8340+(b<<10),1);
            check_address(14'h2340,22'h300340+((b&1)<<10),1);
        end
        bank_write(16'hb800,8'h17);
        check_address(14'h1f40,22'h205f40,0);
        bank_write(16'hb800,8'he7);
        bank_write(16'he800,8'h81); // CHR RAM disabled for upper pattern half
        check_address(14'h1f40,22'h219f40,0);
        $display("NES_N163_COMPAT_PASS: 32 banks, CIRAM isolation, ROM, disable");
        $finish;
    end
endmodule
