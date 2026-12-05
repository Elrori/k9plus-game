`timescale 1ns/1ps
// Adapted from sdram_k9: identical SDRAM command timing; packed ROM and byte-wide RAM.
module sdram_snes #(
    parameter int FREQ = 85_937_500,
    parameter int CL = 2
) (
    input  wire        clk,
    input  wire        resetn,
    input  wire        clkref,
    output logic       busy,

    inout  wire [31:0] SDRAM_DQ,
    output logic [10:0] SDRAM_A,
    output logic [1:0]  SDRAM_BA,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_nWE,

    input  wire [21:0] addrA,       // PPU
    input  wire        weA,
    input  wire [7:0]  dinA,
    input  wire        oeA,
    output logic [7:0] doutA,

    input  wire [23:0] addrB,       // CPU / loader / self test
    input  wire        weB,
    input  wire [31:0] dinB,
    input  wire        oeB,
    output logic [7:0] doutB
);
    // RAS# CAS# WE#
    localparam logic [2:0] CMD_NOP = 3'b111, CMD_ACTIVE = 3'b011,
                           CMD_READ = 3'b101, CMD_WRITE = 3'b100,
                           CMD_PRECHARGE = 3'b010, CMD_REFRESH = 3'b001,
                           CMD_MRS = 3'b000;
    localparam logic [10:0] MODE_REG = {4'b0000, 3'(CL), 1'b0, 3'b000}; // BL=1
    localparam int INIT_WAIT = FREQ / 1000 * 210 / 1000;   // 210 us
    localparam int REFRESH_INTERVAL = FREQ / 1000 * 15 / 1000 - 40; // < 15.6 us

    (* IOB = "TRUE" *) logic [2:0]  cmd_q = CMD_NOP;
    (* IOB = "TRUE" *) logic [10:0] a_q = 0;
    (* IOB = "TRUE" *) logic [1:0]  ba_q = 0;
    (* IOB = "TRUE" *) logic [31:0] dq_out_q = 0;
    (* IOB = "TRUE" *) logic [31:0] dq_oe_n_q = '1;
    (* IOB = "TRUE" *) logic [31:0] dq_in_q = 0;

    assign {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = cmd_q;
    assign SDRAM_A = a_q;
    assign SDRAM_BA = ba_q;

    genvar gi;
    generate
        for (gi = 0; gi < 32; gi++) begin : g_dq
            assign SDRAM_DQ[gi] = dq_oe_n_q[gi] ? 1'bz : dq_out_q[gi];
        end
    endgenerate

    always_ff @(posedge clk) dq_in_q <= SDRAM_DQ;

    function automatic [20:0] fold(input [21:0] a);
        if (a[21:20] != 2'b11)
            fold = {a[21:20], a[18:0]};
        else if (a[19] & a[18])
            fold = {3'b111, a[17:0]};
        else
            fold = {3'b110, a[19], a[16:0]};
    endfunction
    wire [20:0] wordA = fold(addrA);
    wire [20:0] wordB = addrB[23] ? {3'b110,addrB[17:0]} : addrB[22:2];
    logic [23:0] last_addrB=0;
    logic [1:0] laneB=0,rd_lane=0;

    logic [7:0] cycle = 8'b0000_0001;
    logic clkref_r = 0;
    logic init_done = 0;
    logic [15:0] init_cnt = 0;
    logic [4:0]  init_step = 0;
    logic [10:0] refresh_cnt = 0;
    logic need_refresh = 0;

    logic oeA_d = 0, weA_d = 0, oeB_d = 0, weB_d = 0;
    logic [21:0] last_addrA=0;
    wire reqA = (oeA && (!oeA_d || addrA!=last_addrA)) | (~weA_d & weA);
    wire reqB = (oeB && (!oeB_d || addrB != last_addrB)) | (~weB_d & weB);

    logic        slot_valid = 0, slot_we = 0, slot_port_b = 0;
    logic [20:0] slot_addr = 0;
    logic [31:0] slot_din = 0;

    logic [3:0] rd_cnt = 0;
    logic       rd_port_b = 0;

    always_ff @(posedge clk) begin
        cmd_q <= CMD_NOP;
        dq_oe_n_q <= '1;

        if (!resetn) begin
            init_done <= 0;
            init_cnt <= 0;
            init_step <= 0;
            busy <= 1;
            cycle <= 8'b0000_0001;
            slot_valid <= 0;
            rd_cnt <= 0;
            oeA_d <= 0; weA_d <= 0; oeB_d <= 0; weB_d <= 0;
            refresh_cnt <= 0;
            need_refresh <= 0;
        end else if (!init_done) begin
            // Power-up: 210 us NOP, PRECHARGE ALL, 8x AUTO REFRESH, MRS.
            init_cnt <= init_cnt + 1'b1;
            case (init_step)
                0: if (init_cnt == 16'(INIT_WAIT)) begin
                       cmd_q <= CMD_PRECHARGE;
                       a_q[10] <= 1'b1;
                       init_step <= 1;
                       init_cnt <= 0;
                   end
                1,2,3,4,5,6,7,8: if (init_cnt == 16) begin
                       cmd_q <= CMD_REFRESH;
                       init_step <= init_step + 1'b1;
                       init_cnt <= 0;
                   end
                9: if (init_cnt == 16) begin
                       cmd_q <= CMD_MRS;
                       a_q <= MODE_REG;
                       ba_q <= 2'b00;
                       init_step <= 10;
                       init_cnt <= 0;
                   end
                default: if (init_cnt == 8) begin
                       init_done <= 1;
                       busy <= 0;
                       cycle <= 0;      // no slot until the first clkref alignment
                   end
            endcase
        end else begin
            clkref_r <= clkref;
            if (clkref & ~clkref_r)
                cycle <= 8'b1000_0000;           // next cycle is c0
            else
                cycle <= {cycle[6:0], cycle[7]};

            if (refresh_cnt != 11'(REFRESH_INTERVAL))
                refresh_cnt <= refresh_cnt + 1'b1;
            else
                need_refresh <= 1;

            if (cycle[0]) begin
                oeA_d <= oeA_d & oeA; weA_d <= weA_d & weA;
                oeB_d <= oeB_d & oeB; weB_d <= weB_d & weB;
                slot_valid <= 0;
                if (reqB) begin
                    oeB_d <= oeB; weB_d <= weB;
                    slot_valid <= 1;
                    slot_port_b <= 1;
                    slot_we <= weB;
                    slot_addr <= wordB;
                    slot_din <= dinB;
                    laneB <= addrB[23] ? 2'd0 : addrB[1:0];
                    last_addrB <= addrB;
                    cmd_q <= CMD_ACTIVE;
                    ba_q <= wordB[20:19];
                    a_q <= wordB[18:8];
                end else if (reqA) begin
                    oeA_d <= oeA; weA_d <= weA; last_addrA<=addrA;
                    slot_valid <= 1;
                    slot_port_b <= 0;
                    slot_we <= weA;
                    slot_addr <= wordA;
                    slot_din <= {4{dinA}};
                    cmd_q <= CMD_ACTIVE;
                    ba_q <= wordA[20:19];
                    a_q <= wordA[18:8];
                end else if (need_refresh) begin
                    cmd_q <= CMD_REFRESH;
                    need_refresh <= 0;
                    refresh_cnt <= 0;
                end
            end

            if (cycle[3] && slot_valid) begin
                cmd_q <= slot_we ? CMD_WRITE : CMD_READ;
                ba_q <= slot_addr[20:19];
                a_q <= {3'b100, slot_addr[7:0]};   // A10: auto precharge
                if (slot_we) begin
                    dq_oe_n_q <= '0;
                    dq_out_q <= slot_din;
                end else begin
                    rd_cnt <= 4'(CL + 2);
                    rd_port_b <= slot_port_b;
                    rd_lane <= laneB;
                end
            end

            if (rd_cnt != 0) begin
                rd_cnt <= rd_cnt - 1'b1;
                if (rd_cnt == 1) begin
                    if (rd_port_b) doutB <= dq_in_q[rd_lane*8 +: 8];
                    else doutA <= dq_in_q[7:0];
                end
            end
        end
    end
endmodule
