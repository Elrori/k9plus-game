`timescale 1ns/1ps
// ESP32 -> FPGA, 115200 8N1. See docs/WIRELESS_PAD.md for wire format.
// State is committed atomically only after CRC and reserved-bit validation.
module k9_uart_pad #(
    parameter integer CLK_HZ = 21_484_375,
    parameter integer BAUD = 115200,
    parameter integer TIMEOUT_MS = 250
) (
    input wire clk, rst,
    input wire rx,
    output logic [11:0] joy1, joy2,
    output logic menu,
    output logic [1:0] connected
);
    localparam integer BIT_CLKS = (CLK_HZ + BAUD/2) / BAUD;
    localparam integer CW = $clog2(BIT_CLKS + 1);
    localparam integer DEAD_CLKS = CLK_HZ / 1000 * TIMEOUT_MS;
    localparam integer DW = $clog2(DEAD_CLKS + 1);
    localparam integer GAP_CLKS = CLK_HZ / 1000 * 3;
    localparam integer GW = $clog2(GAP_CLKS + 1);
    (* ASYNC_REG = "TRUE" *) logic [1:0] rx_sync = 2'b11;
    always_ff @(posedge clk) rx_sync <= rst ? 2'b11 : {rx_sync[0], rx};

    localparam [2:0] IDLE=0, START=1, DATA=2, STOP=3, RECOVER=4;
    logic [2:0] rx_state;
    logic [CW-1:0] bit_timer;
    logic [2:0] bit_index;
    logic [7:0] shift, byte_data;
    logic byte_valid, byte_error;
    always_ff @(posedge clk) begin
        byte_valid <= 0;
        byte_error <= 0;
        if (rst) begin
            rx_state <= IDLE; bit_timer <= 0; bit_index <= 0;
            shift <= 0; byte_data <= 0;
        end else case (rx_state)
            IDLE: if (!rx_sync[1]) begin
                bit_timer <= CW'(BIT_CLKS/2 - 1); rx_state <= START;
            end
            START: if (bit_timer != 0) bit_timer <= bit_timer - 1'b1;
                else if (rx_sync[1]) rx_state <= IDLE; // reject short glitches
                else begin
                    bit_timer <= CW'(BIT_CLKS-1); bit_index <= 0; rx_state <= DATA;
                end
            DATA: if (bit_timer != 0) bit_timer <= bit_timer - 1'b1;
                else begin
                    shift[bit_index] <= rx_sync[1];
                    bit_timer <= CW'(BIT_CLKS-1);
                    if (bit_index == 7) rx_state <= STOP;
                    else bit_index <= bit_index + 1'b1;
                end
            STOP: if (bit_timer != 0) bit_timer <= bit_timer - 1'b1;
                else begin
                    rx_state <= IDLE;
                    if (rx_sync[1]) begin byte_data <= shift; byte_valid <= 1; end
                    else begin byte_error <= 1; rx_state <= RECOVER; end
                end
            // A break/low stop is not another start: wait for idle first.
            RECOVER: if (rx_sync[1]) rx_state <= IDLE;
            default: rx_state <= IDLE;
        endcase
    end

    function automatic [7:0] crc8(input [7:0] crc, data);
        reg [7:0] c;
        begin
            c = crc ^ data;
            for (integer i=0; i<8; i=i+1) c = c[7] ? (c << 1)^8'h07 : c << 1;
            crc8 = c;
        end
    endfunction

    logic [3:0] pos;
    logic [7:0] crc, flags, p1_lo, p1_hi, p2_lo, p2_hi;
    logic [GW-1:0] gap;
    logic [DW-1:0] dead;
    always_ff @(posedge clk) begin
        if (rst) begin
            pos <= 0; crc <= 0; gap <= 0; dead <= DW'(DEAD_CLKS);
            flags <= 0; p1_lo <= 0; p1_hi <= 0; p2_lo <= 0; p2_hi <= 0;
            joy1 <= 0; joy2 <= 0; menu <= 0; connected <= 0;
        end else begin
            if (dead < DW'(DEAD_CLKS)) dead <= dead + 1'b1;
            else begin joy1 <= 0; joy2 <= 0; menu <= 0; connected <= 0; end
            if (gap < GW'(GAP_CLKS)) gap <= gap + 1'b1;
            else pos <= 0;
            if (byte_error) pos <= 0;
            if (byte_valid) begin
                gap <= 0;
                case (pos)
                    0: if (byte_data == 8'ha5) pos <= 1;
                    1: if (byte_data == 8'h5a) pos <= 2;
                       else pos <= byte_data == 8'ha5 ? 1 : 0;
                    2: begin
                        crc <= crc8(0,byte_data);
                        pos <= byte_data == 1 ? 3 : (byte_data == 8'ha5 ? 1 : 0);
                    end
                    3: begin crc <= crc8(crc,byte_data); pos <= 4; end // seq, wraps/reboots allowed
                    4: begin flags <= byte_data; crc <= crc8(crc,byte_data); pos <= 5; end
                    5: begin p1_lo <= byte_data; crc <= crc8(crc,byte_data); pos <= 6; end
                    6: begin p1_hi <= byte_data; crc <= crc8(crc,byte_data); pos <= 7; end
                    7: begin p2_lo <= byte_data; crc <= crc8(crc,byte_data); pos <= 8; end
                    8: begin p2_hi <= byte_data; crc <= crc8(crc,byte_data); pos <= 9; end
                    9: begin
                        pos <= byte_data == 8'ha5 ? 1 : 0;
                        if (byte_data == crc && flags[7:2] == 0 &&
                            p1_hi[7:5] == 0 && p2_hi[7:5] == 0) begin
                            joy1 <= flags[0] ? {p1_hi[3:0],p1_lo} : 12'd0;
                            joy2 <= flags[1] ? {p2_hi[3:0],p2_lo} : 12'd0;
                            menu <= flags[0] && p1_hi[4];
                            connected <= flags[1:0]; dead <= 0;
                        end
                    end
                    default: pos <= 0;
                endcase
            end
        end
    end
endmodule
