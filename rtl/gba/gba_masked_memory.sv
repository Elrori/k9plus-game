`timescale 1ns/1ps

// Single-outstanding, word-addressed adapter for an unmasked 32-bit memory.
// This is NOT a pin-level SDRAM controller. It permits densely packed data
// on K9+ SDRAM despite DQM being tied low. The front end performs any byte
// extraction/rotation/extension: a read returns the complete 32-bit word.
//
// req_* is accepted on req_valid && req_ready. rsp_* holds stable until
// rsp_valid && rsp_ready. A write response has rdata=0. A zero-strobe write
// succeeds without touching memory. A partial write locks this adapter through
// read-modify-write; other masters MUST NOT bypass it during that sequence.
// Backend writes require acknowledgment. mem_rsp_valid has no backpressure
// and may coincide with request acceptance. Explicit errors are never success.
// A write error cannot promise rollback of a write already attempted.
//
// Each backend acceptance/wait phase is bounded by TIMEOUT_CYCLES. Timeout
// faults closed until reset: without transaction IDs a late response cannot
// safely be matched to a new request. Reset MUST reset/drain the backend too;
// adapter reset alone cannot cancel an issued physical memory write.
module gba_masked_memory #(
    parameter integer ADDR_WIDTH = 21,
    parameter integer TIMEOUT_CYCLES = 1024, // must be >= 1
    // All masters touching this range must pass through this adapter.
    // Write-through, one word only: no dirty state and no extra BRAM.
    parameter integer WORD_CACHE_ENABLE = 0,
    parameter logic [ADDR_WIDTH-1:0] WORD_CACHE_BASE = 21'h1e0000,
    parameter logic [ADDR_WIDTH-1:0] WORD_CACHE_MASK = 21'h1f0000
) (
    input  wire                    clk,
    input  wire                    rst,
    input  wire                    req_valid,
    output wire                    req_ready,
    input  wire                    req_write,
    input  wire [ADDR_WIDTH-1:0]   req_addr, // 32-bit word index, NOT byte address
    input  wire [31:0]             req_wdata,
    input  wire [3:0]              req_wstrb,
    output logic                   rsp_valid,
    input  wire                    rsp_ready,
    output logic [31:0]            rsp_rdata,
    output logic                   rsp_error,
    output logic                   faulted,
    output wire                    mem_req_valid,
    input  wire                    mem_req_ready,
    output wire                    mem_req_write,
    output wire [ADDR_WIDTH-1:0]   mem_req_addr,
    output wire [31:0]             mem_req_wdata,
    input  wire                    mem_rsp_valid,
    input  wire [31:0]             mem_rsp_rdata,
    input  wire                    mem_rsp_error
);
    localparam integer TIMER_WIDTH = TIMEOUT_CYCLES > 1 ? $clog2(TIMEOUT_CYCLES) : 1;
    localparam logic [TIMER_WIDTH-1:0] TIMER_LAST = TIMEOUT_CYCLES - 1;
    typedef enum logic [2:0] {
        IDLE, ISSUE_READ, WAIT_READ, ISSUE_WRITE, WAIT_WRITE, RESPOND
    } state_t;
    state_t state;
    logic [TIMER_WIDTH-1:0] timer;
    logic [ADDR_WIDTH-1:0] address;
    logic [31:0] write_data;
    logic [3:0] write_strobe;
    logic partial_write;
    logic word_valid;
    logic [ADDR_WIDTH-1:0] word_address;
    logic [31:0] word_data;
    wire request_cacheable = WORD_CACHE_ENABLE &&
                            ((req_addr & WORD_CACHE_MASK) == WORD_CACHE_BASE);
    wire address_cacheable = WORD_CACHE_ENABLE &&
                            ((address & WORD_CACHE_MASK) == WORD_CACHE_BASE);
    wire word_hit = request_cacheable && word_valid && word_address == req_addr;

    assign req_ready = !rst && !faulted && state == IDLE;
    assign mem_req_valid = !rst && !faulted && (state == ISSUE_READ || state == ISSUE_WRITE);
    assign mem_req_write = state == ISSUE_WRITE;
    assign mem_req_addr = address;
    assign mem_req_wdata = write_data;

    function automatic [31:0] merge_bytes(
        input [31:0] old_data, input [31:0] new_data, input [3:0] strobe
    );
        integer lane;
        begin
            merge_bytes = old_data;
            for (lane = 0; lane < 4; lane = lane + 1)
                if (strobe[lane]) merge_bytes[lane*8 +: 8] = new_data[lane*8 +: 8];
        end
    endfunction

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE; timer <= 0; address <= 0; write_data <= 0;
            write_strobe <= 0; partial_write <= 0;
            word_valid <= 0; word_address <= 0; word_data <= 0;
            rsp_valid <= 0; rsp_rdata <= 0; rsp_error <= 0; faulted <= 0;
        end else begin
            case (state)
                IDLE: if (req_valid && req_ready) begin
                    address <= req_addr; write_data <= req_wdata;
                    write_strobe <= req_wstrb;
                    partial_write <= req_write && req_wstrb != 4'b1111;
                    timer <= 0; rsp_rdata <= 0; rsp_error <= 0;
                    if (req_write && req_wstrb == 0) begin
                        rsp_valid <= 1; state <= RESPOND;
                    end else if (req_write) begin
                        // A failed/late physical write may have changed RAM.
                        // Publish the replacement only after successful ACK.
                        if (request_cacheable) word_valid <= 0;
                        if (req_wstrb == 4'b1111) state <= ISSUE_WRITE;
                        else if (word_hit) begin
                            write_data <= merge_bytes(word_data, req_wdata, req_wstrb);
                            state <= ISSUE_WRITE;
                        end else state <= ISSUE_READ;
                    end else if (word_hit) begin
                        rsp_rdata <= word_data; rsp_valid <= 1; state <= RESPOND;
                    end else state <= ISSUE_READ;
                end
                ISSUE_READ, WAIT_READ: begin
                    if ((state == WAIT_READ || mem_req_ready) && mem_rsp_valid) begin
                        timer <= 0;
                        if (mem_rsp_error) begin
                            word_valid <= 0;
                            rsp_error <= 1; rsp_valid <= 1; state <= RESPOND;
                        end else if (partial_write) begin
                            write_data <= merge_bytes(mem_rsp_rdata, write_data, write_strobe);
                            state <= ISSUE_WRITE;
                        end else begin
                            if (address_cacheable) begin
                                word_valid <= 1; word_address <= address;
                                word_data <= mem_rsp_rdata;
                            end
                            rsp_rdata <= mem_rsp_rdata; rsp_valid <= 1; state <= RESPOND;
                        end
                    end else if (state == ISSUE_READ && mem_req_ready) begin
                        timer <= 0; state <= WAIT_READ;
                    end else if (timer == TIMER_LAST) begin
                        word_valid <= 0;
                        faulted <= 1; rsp_error <= 1; rsp_valid <= 1; state <= RESPOND;
                    end else timer <= timer + 1'b1;
                end
                ISSUE_WRITE, WAIT_WRITE: begin
                    if ((state == WAIT_WRITE || mem_req_ready) && mem_rsp_valid) begin
                        if (mem_rsp_error) word_valid <= 0;
                        else if (address_cacheable) begin
                            word_valid <= 1; word_address <= address; word_data <= write_data;
                        end
                        rsp_error <= mem_rsp_error; rsp_valid <= 1; state <= RESPOND;
                    end else if (state == ISSUE_WRITE && mem_req_ready) begin
                        timer <= 0; state <= WAIT_WRITE;
                    end else if (timer == TIMER_LAST) begin
                        word_valid <= 0;
                        faulted <= 1; rsp_error <= 1; rsp_valid <= 1; state <= RESPOND;
                    end else timer <= timer + 1'b1;
                end
                RESPOND: if (rsp_valid && rsp_ready) begin
                    rsp_valid <= 0; state <= IDLE;
                end
                default: begin
                    word_valid <= 0;
                    faulted <= 1; rsp_error <= 1; rsp_rdata <= 0;
                    rsp_valid <= 1; state <= RESPOND;
                end
            endcase
        end
    end
endmodule
