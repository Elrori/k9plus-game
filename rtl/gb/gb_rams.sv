`timescale 1ns/1ps

// Xilinx replacements for the Altera altsyncram wrappers used by the MiSTer
// Gameboy core (rtl/dpram.vhd, rtl/spram.vhd).  Same module/port names,
// registered outputs (1 clock latency) like the originals.

`ifndef K9_GB_BOOT_HEX
`define K9_GB_BOOT_HEX "cgb_boot.hex"
`endif

module dpram #(
    parameter addr_width = 8,
    parameter data_width = 8,
    parameter mem_init_file = " "
) (
    input  wire                  clock_a,
    input  wire                  clken_a = 1'b1,
    input  wire [addr_width-1:0] address_a,
    input  wire [data_width-1:0] data_a = '0,
    input  wire                  wren_a = 1'b0,
    output logic [data_width-1:0] q_a,
    input  wire                  clock_b,
    input  wire                  clken_b = 1'b1,
    input  wire [addr_width-1:0] address_b = '0,
    input  wire [data_width-1:0] data_b = '0,
    input  wire                  wren_b = 1'b0,
    output logic [data_width-1:0] q_b
);
    logic [data_width-1:0] mem [0:(1 << addr_width) - 1];
    initial for (int i = 0; i < (1 << addr_width); i++) mem[i] = '0;
    always_ff @(posedge clock_a) if (clken_a) begin
        if (wren_a) mem[address_a] <= data_a;
        q_a <= mem[address_a];
    end
    always_ff @(posedge clock_b) if (clken_b) begin
        if (wren_b) mem[address_b] <= data_b;
        q_b <= mem[address_b];
    end
endmodule

// Only the boot ROM uses this: port A 4K x 8 read, port B (16-bit download
// writes) is not used on the K9+.
module dpram_dif #(
    parameter addr_width_a = 8,
    parameter data_width_a = 8,
    parameter addr_width_b = 8,
    parameter data_width_b = 8,
    parameter mem_init_file = " "
) (
    input  wire                    clock,
    input  wire [addr_width_a-1:0] address_a,
    input  wire [data_width_a-1:0] data_a = '0,
    input  wire                    enable_a = 1'b1,
    input  wire                    wren_a = 1'b0,
    output logic [data_width_a-1:0] q_a,
    input  wire                    cs_a = 1'b1,
    input  wire [addr_width_b-1:0] address_b = '0,
    input  wire [data_width_b-1:0] data_b = '0,
    input  wire                    enable_b = 1'b1,
    input  wire                    wren_b = 1'b0,
    output logic [data_width_b-1:0] q_b,
    input  wire                    cs_b = 1'b1
);
    (* rom_style = "block" *) logic [data_width_a-1:0] mem [0:(1 << addr_width_a) - 1];
    initial $readmemh(`K9_GB_BOOT_HEX, mem);
    always_ff @(posedge clock) if (enable_a) q_a <= mem[address_a];
    assign q_b = '0;
endmodule

module spram #(
    parameter addr_width = 8,
    parameter data_width = 8
) (
    input  wire                  clock,
    input  wire                  clken = 1'b1,
    input  wire [addr_width-1:0] address,
    input  wire [data_width-1:0] data,
    input  wire                  wren = 1'b0,
    output logic [data_width-1:0] q
);
    logic [data_width-1:0] mem [0:(1 << addr_width) - 1];
    always_ff @(posedge clock) if (clken) begin
        if (wren) mem[address] <= data;
        q <= mem[address];
    end
endmodule
