`timescale 1ns/1ps
// Game Genie cheat engine stub: the MiSTer cheatcodes.sv does not elaborate in
// Vivado and cheats are not used on the K9+.
module CODES #(
    parameter ADDR_WIDTH = 16,
    parameter DATA_WIDTH = 8,
    parameter MAX_CODES = 32,
    parameter BIG_ENDIAN = 0
) (
    input  clk,
    input  reset,
    input  enable,
    output available,
    input  [ADDR_WIDTH - 1:0] addr_in,
    input  [DATA_WIDTH - 1:0] data_in,
    input  [128:0] code,
    output genie_ovr,
    output [DATA_WIDTH - 1:0] genie_data
);
    assign available = 1'b0;
    assign genie_ovr = 1'b0;
    assign genie_data = data_in;
endmodule
