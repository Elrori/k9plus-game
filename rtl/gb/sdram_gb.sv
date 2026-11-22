`timescale 1ns/1ps

// SDRAM controller for the Game Boy core (clk = 2x GB system clock).
//
// MiSTer-style channel: rd/wr are edge triggered, addr is the core's 25-bit
// byte address (ROM below 8 MB, cart RAM at bank 01 = 0x80_0000+), dout[7:0]
// returns the addressed byte.  The K9+ SDRAM has no DQM pins, so:
//   * ROM (read only) is packed 4 bytes per 32-bit word: words 0x00000-0xFFFFF,
//     up to 4 MB.  A one-word cache answers sequential fetches immediately.
//   * Cart RAM uses one word per byte: words 0x100000 + cram address (128 KB).
//   * Downloads (ROM loading) arrive as bytes; every 4th byte writes a word.
module sdram_gb #(
    parameter int FREQ = 66_666_667
) (
    input  wire        clk,
    input  wire        resetn,
    output logic       busy,

    inout  wire [31:0] SDRAM_DQ,
    output logic [10:0] SDRAM_A,
    output logic [1:0]  SDRAM_BA,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_nWE,

    input  wire [24:0] addr,
    input  wire        rd,
    input  wire        wr,
    input  wire [7:0]  din,
    output logic [7:0] dout,

    input  wire        dl_wr,          // one byte of ROM image
    input  wire [21:0] dl_addr,
    input  wire [7:0]  dl_data
);
    localparam logic [2:0] CMD_NOP = 3'b111, CMD_ACTIVE = 3'b011, CMD_READ = 3'b101,
                           CMD_WRITE = 3'b100, CMD_PRECHARGE = 3'b010,
                           CMD_REFRESH = 3'b001, CMD_MRS = 3'b000;
    localparam int INIT_WAIT = FREQ / 1000 * 210 / 1000;
    localparam int REFRESH_INTERVAL = FREQ / 1000 * 7 / 1000;   // 7 us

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

    wire is_rom = addr[24:23] == 2'b00;
    wire [20:0] word = is_rom ? {1'b0, addr[21:2]} : {4'b1000, addr[16:0]};

    typedef enum logic [3:0] {S_INIT, S_IDLE, S_ACT, S_RW, S_WAIT, S_DONE, S_REF} st_t;
    st_t st = S_INIT;
    logic [15:0] init_cnt = 0;
    logic [3:0]  init_step = 0;
    logic [3:0]  wcnt;
    logic [10:0] ref_cnt = 0;
    logic        ref_due = 0;
    logic        rd_d = 0, wr_d = 0, dl_d = 0;
    logic        req_rd = 0, req_wr = 0;
    logic [20:0] req_word;
    logic [1:0]  req_lane;
    logic        req_rom;
    logic [7:0]  req_din;
    logic [19:0] cache_word = '1;
    logic        cache_ok = 0;
    logic [31:0] cache_data;
    logic [23:0] dl_acc;
    logic        dl_pend = 0;
    logic [19:0] dl_word;
    logic [31:0] dl_val;
    logic        op_dl, op_wr;
    logic [20:0] op_word;
    logic [31:0] op_data;

    function automatic [7:0] lane(input [31:0] w, input [1:0] l);
        return w[8*l +: 8];
    endfunction

    always_ff @(posedge clk) begin
        cmd_q <= CMD_NOP;
        dq_oe_n_q <= '1;
        if (!resetn) begin
            st <= S_INIT; init_cnt <= 0; init_step <= 0; busy <= 1;
            req_rd <= 0; req_wr <= 0; dl_pend <= 0; cache_ok <= 0;
            rd_d <= 0; wr_d <= 0; dl_d <= 0;
        end else begin
            // request capture (edge triggered, from the 1x clock domain)
            rd_d <= rd; wr_d <= wr; dl_d <= dl_wr;
            if (rd & ~rd_d) begin
                req_rd <= 1; req_word <= word; req_lane <= addr[1:0];
                req_rom <= is_rom;
            end
            if (wr & ~wr_d) begin
                req_wr <= 1; req_word <= word; req_din <= din; req_rom <= is_rom;
            end
            if (dl_wr & ~dl_d) begin
                case (dl_addr[1:0])
                    2'd0: dl_acc[7:0] <= dl_data;
                    2'd1: dl_acc[15:8] <= dl_data;
                    2'd2: dl_acc[23:16] <= dl_data;
                    2'd3: begin
                        dl_pend <= 1;
                        dl_word <= dl_addr[21:2];
                        dl_val <= {dl_data, dl_acc};
                        cache_ok <= 0;
                    end
                endcase
            end
            if (ref_cnt != 11'(REFRESH_INTERVAL)) ref_cnt <= ref_cnt + 1'b1;
            else ref_due <= 1;

            case (st)
                S_INIT: begin
                    init_cnt <= init_cnt + 1'b1;
                    case (init_step)
                        0: if (init_cnt == 16'(INIT_WAIT)) begin
                               cmd_q <= CMD_PRECHARGE; a_q[10] <= 1;
                               init_step <= 1; init_cnt <= 0;
                           end
                        1,2,3,4,5,6,7,8: if (init_cnt == 12) begin
                               cmd_q <= CMD_REFRESH; init_step <= init_step + 1'b1; init_cnt <= 0;
                           end
                        9: if (init_cnt == 12) begin
                               cmd_q <= CMD_MRS; a_q <= 11'b000_0_00_010_0_000; ba_q <= 0;
                               init_step <= 10; init_cnt <= 0;
                           end
                        default: if (init_cnt == 8) begin busy <= 0; st <= S_IDLE; end
                    endcase
                end
                S_IDLE: begin
                    if (req_rd && req_rom && cache_ok && cache_word == req_word[19:0]) begin
                        dout <= lane(cache_data, req_lane);           // cache hit
                        req_rd <= 0;
                    end else if (ref_due) begin
                        ref_due <= 0; ref_cnt <= 0;
                        cmd_q <= CMD_REFRESH;
                        wcnt <= 5;
                        st <= S_REF;
                    end else if (dl_pend || req_rd || req_wr) begin
                        op_dl <= dl_pend;
                        op_wr <= dl_pend || req_wr;
                        op_word <= dl_pend ? {1'b0, dl_word} : req_word;
                        op_data <= dl_pend ? dl_val : {4{req_din}};
                        cmd_q <= CMD_ACTIVE;
                        ba_q <= dl_pend ? {1'b0, dl_word[19]} : req_word[20:19];
                        a_q <= dl_pend ? dl_word[18:8] : req_word[18:8];
                        wcnt <= 1;
                        st <= S_ACT;
                    end
                end
                S_ACT: if (wcnt != 0) wcnt <= wcnt - 1'b1;          // tRCD 2 clocks
                else begin
                    cmd_q <= op_wr ? CMD_WRITE : CMD_READ;
                    ba_q <= op_word[20:19];
                    a_q <= {3'b100, op_word[7:0]};                    // auto precharge
                    if (op_wr) begin
                        dq_oe_n_q <= '0;
                        dq_out_q <= op_data;
                    end
                    wcnt <= op_wr ? 4 : 2;          // read: capture 3 clocks after READ
                    st <= S_WAIT;
                end
                S_WAIT: if (wcnt != 0) wcnt <= wcnt - 1'b1;
                else st <= S_DONE;
                S_DONE: begin
                    // dq_in_q holds the word captured 3 clocks after READ
                    if (op_dl) dl_pend <= 0;
                    else if (op_wr) req_wr <= 0;
                    else begin
                        req_rd <= 0;
                        dout <= req_rom ? lane(dq_in_q, req_lane) : dq_in_q[7:0];
                        if (req_rom) begin
                            cache_ok <= 1; cache_word <= req_word[19:0]; cache_data <= dq_in_q;
                        end
                    end
                    st <= S_IDLE;
                end
                S_REF: if (wcnt != 0) wcnt <= wcnt - 1'b1; else st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
