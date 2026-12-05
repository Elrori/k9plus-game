`timescale 1ns/1ps

// This Zelda II translation targets the legacy emulator mapper-19 CHR RAM
// extension (separate from CIRAM), not standard Namco 163 hardware. Match the
// complete iNES image, independent of filename and upload path. No ROM changes.
module k9_nes_rom_quirks (
    input wire clk, reset, strobe,
    input wire [7:0] data,
    output wire n163_separate_chr_ram
);
    reg [31:0] crc = 32'hffffffff;
    reg [18:0] count = 0;
    function automatic [31:0] crc_byte(input [31:0] previous, input [7:0] value);
        reg [31:0] c;
        begin
            c = previous ^ {24'd0, value};
            for (integer i = 0; i < 8; i = i + 1)
                c = (c >> 1) ^ (c[0] ? 32'hedb88320 : 32'd0);
            crc_byte = c;
        end
    endfunction
    always @(posedge clk) begin
        if (reset) begin
            crc <= 32'hffffffff;
            count <= 0;
        end else if (strobe) begin
            crc <= crc_byte(crc, data);
            if (!(&count)) count <= count + 1'b1;
        end
    end
    assign n163_separate_chr_ram = count == 19'd262160 &&
                                  crc == ~32'hfed6b127;
endmodule
