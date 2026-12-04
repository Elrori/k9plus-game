`timescale 1ns/1ps

// ROM-only cache used by gba_paged_storage.
// 4 MiB packed external RAM, 512-byte lines; optional set associativity.
// req_addr is a 32-bit-aligned BYTE offset into a ROM of up to 32 MiB.
// mem_req_addr is a 32-bit WORD index relative to the cache allocation.
// sd_req_sector is a logical sector within the ROM FILE, never a card LBA;
// a separate, validated FAT mapping and SD arbiter must translate it.
//
// One request outstanding. Both services must respond no earlier than the
// cycle after their request handshake. Memory writes require an ACK too.
// SD streams exactly 512 bytes without backpressure, then done (done may
// coincide with the last byte); sd_error is sampled only with sd_done.
// No cache tag is published until all 128 external writes acknowledge.
// A reported service error is retryable. A service TIMEOUT quarantines the
// cache until a COORDINATED reset of cache AND services, since responses
// have no IDs and could otherwise be mistaken for a later transaction.
//
// invalidate is an idle-only valid/ready request: hold it until ready,
// then wait for invalidate_done before changing ROM mapping/size. Reset
// and invalidate clear tags serially (no giant flip-flop reset array).
// The caller must freeze the whole emulated machine on a pending read,
// not just its CPU. HDMI, audio output, refresh and SD must keep running.
// stall is NOT a drop-in inverse CE for the request source and response
// consumer: it stays high in S_RESPONSE. An always-running bridge must
// accept/latch that response, then safely release the whole-machine CE.
module gba_rom_cache #(
    parameter int CACHE_LINES = 8192,
    parameter int MEM_ADDR_WIDTH = 21,
    parameter int TIMEOUT_CYCLES = 100_000_000,
    parameter int BUFFER_REUSE = 1,
    parameter int WAYS = 1
) (
    input wire clk, input wire rst,
    input wire req_valid, output wire req_ready,
    input wire [24:0] req_addr, input wire [25:0] rom_size,
    output wire rsp_valid, input wire rsp_ready,
    output logic [31:0] rsp_rdata, output logic rsp_error,
    input wire invalidate, output wire invalidate_ready,
    output logic invalidate_done,
    output wire busy, output wire stall, output logic faulted,
    output logic [31:0] hit_count, output logic [31:0] miss_count,
    output wire mem_req_valid, input wire mem_req_ready,
    output wire mem_req_write, output wire [MEM_ADDR_WIDTH-1:0] mem_req_addr,
    output wire [31:0] mem_req_wdata,
    input wire mem_rsp_valid, input wire [31:0] mem_rsp_rdata,
    input wire mem_rsp_error,
    output wire sd_req_valid, input wire sd_req_ready,
    output wire [15:0] sd_req_sector,
    input wire sd_rd_valid, input wire [7:0] sd_rd_data,
    input wire sd_done, input wire sd_error
);
    localparam int INDEX_BITS = $clog2(CACHE_LINES);
    localparam int SET_BITS = $clog2(CACHE_LINES / WAYS);
    localparam int WAY_BITS = WAYS == 1 ? 1 : $clog2(WAYS);
    localparam int TAG_BITS = 16 - SET_BITS;
    localparam int ENTRY_BITS = WAYS * (TAG_BITS + 1);
    localparam int META_BITS = ENTRY_BITS + (WAYS == 1 ? 0 : WAY_BITS);
    localparam int TIMER_BITS = (TIMEOUT_CYCLES < 2) ? 1 : $clog2(TIMEOUT_CYCLES);
    initial begin
        if (CACHE_LINES < 2 || CACHE_LINES > 32768 || (1 << INDEX_BITS) != CACHE_LINES)
            $error("CACHE_LINES must be a power of two in [2, 32768]");
        if (MEM_ADDR_WIDTH < INDEX_BITS + 7 || TIMEOUT_CYCLES < 2)
            $error("Invalid address width or timeout");
        if ((WAYS != 1 && WAYS != 2 && WAYS != 4) || CACHE_LINES / WAYS < 2)
            $error("WAYS must be 1/2/4 with at least two sets");
    end

    typedef enum logic [3:0] {
        S_CLEAR, S_IDLE, S_CHECK, S_SD_REQ, S_SD_STREAM,
        S_FILL_FETCH, S_FILL_REQ, S_FILL_WAIT,
        S_READ_REQ, S_READ_WAIT, S_RESPONSE, S_FAULT, S_BUFFER_RESPONSE
    } state_t;
    state_t state = S_CLEAR;
    (* ram_style = "block" *) logic [META_BITS-1:0] tags [0:CACHE_LINES/WAYS-1];
    (* ram_style = "block" *) logic [31:0] sector_buffer [0:127];
    logic [META_BITS-1:0] tag_q;
    logic [SET_BITS-1:0] clear_index, set_index;
    logic [INDEX_BITS-1:0] cache_index;
    logic [WAY_BITS-1:0] chosen_way, line_way;
    logic tag_hit, empty_found;
    logic [15:0] sector_q;
    logic [25:0] size_q;
    logic [6:0] request_word, fill_word;
    logic [31:0] fill_data;
    logic buffer_valid;
    logic [15:0] buffer_sector;
    wire buffer_hit = BUFFER_REUSE && buffer_valid && buffer_sector == sector_q;
    logic [23:0] accumulator;
    logic [9:0] byte_count;
    logic stream_overflow;
    logic [TIMER_BITS-1:0] timer;
    wire timeout_now = timer == TIMER_BITS'(TIMEOUT_CYCLES - 1);
    wire [7:0] safe_byte = ({1'b0, sector_q, 9'b0} + 26'(byte_count) < size_q)
                         ? sd_rd_data : 8'h00;
    wire tag_publish = state == S_FILL_WAIT && mem_rsp_valid && !mem_rsp_error && fill_word == 127;
    // Round-robin replacement stored beside tags: no FF array or hit write.
    // Empty ways take priority; replacement advances only after a good fill.
    always_comb begin
        chosen_way = WAYS == 1 ? '0 : WAY_BITS'(tag_q >> ENTRY_BITS);
        tag_hit = 0; empty_found = 0;
        for (integer w=0; w<WAYS; w=w+1) begin
            if (!tag_q[w*(TAG_BITS+1)+TAG_BITS] && !empty_found) begin
                chosen_way = WAY_BITS'(w); empty_found = 1;
            end
        end
        for (integer w=0; w<WAYS; w=w+1) begin
            if (tag_q[w*(TAG_BITS+1)+TAG_BITS] &&
                tag_q[w*(TAG_BITS+1) +: TAG_BITS] == sector_q[15:SET_BITS]) begin
                chosen_way = WAY_BITS'(w); tag_hit = 1;
            end
        end
    end
    wire tag_clear_line = state == S_CHECK && !tag_hit;
    wire tag_read_failed = state == S_READ_WAIT && mem_rsp_valid && mem_rsp_error;
    wire tag_we = state == S_CLEAR || tag_publish || tag_clear_line || tag_read_failed;
    wire [SET_BITS-1:0] tag_waddr = state == S_CLEAR ? clear_index : set_index;
    logic [META_BITS-1:0] tag_wdata;
    always_comb begin
        tag_wdata = tag_q;
        for (integer w=0; w<WAYS; w=w+1) begin
            if (WAY_BITS'(w) == (state == S_CHECK ? chosen_way : line_way))
                tag_wdata[w*(TAG_BITS+1) +: TAG_BITS+1] =
                    tag_publish ? {1'b1,sector_q[15:SET_BITS]} : '0;
        end
        if (WAYS > 1 && tag_publish)
            tag_wdata = (tag_wdata & META_BITS'((64'd1 << ENTRY_BITS)-1)) |
                        (META_BITS'(WAY_BITS'(line_way+1'b1)) << ENTRY_BITS);
        if (state == S_CLEAR) tag_wdata = '0;
    end
    // Keep one synchronous read port and one multiplexed write port; putting
    // the different write indices in FSM branches makes Vivado 2019.1 infer
    // distributed RAM instead of the intended small BRAM tag store.
    always_ff @(posedge clk) begin
        if (!rst && tag_we) tags[tag_waddr] <= tag_wdata;
        if (state == S_IDLE && req_valid && !invalidate)
            tag_q <= tags[req_addr[9 +: SET_BITS]];
        // Share the original synchronous read port and output register.
        // Do not add an asynchronous read or a second copy of this BRAM.
        if (state == S_FILL_FETCH || (state == S_CHECK && buffer_hit))
            fill_data <= sector_buffer[state == S_FILL_FETCH ? fill_word : request_word];
    end

    assign req_ready = !rst && state == S_IDLE && !invalidate;
    assign invalidate_ready = !rst && state == S_IDLE;
    assign rsp_valid = !rst && state == S_RESPONSE;
    assign busy = rst || state != S_IDLE;
    // Also assert in the acceptance cycle: CE must not advance before data.
    assign stall = busy || req_valid || invalidate;
    assign sd_req_valid = !rst && state == S_SD_REQ;
    assign sd_req_sector = sector_q;
    assign mem_req_valid = !rst && (state == S_FILL_REQ || state == S_READ_REQ);
    assign mem_req_write = state == S_FILL_REQ;
    assign mem_req_addr = MEM_ADDR_WIDTH'({cache_index,
                                         (state == S_FILL_REQ ? fill_word : request_word)});
    assign mem_req_wdata = fill_data;

    always_ff @(posedge clk) begin
        invalidate_done <= 0;
        if (rst) begin
            state <= S_CLEAR; clear_index <= 0; timer <= 0;
            faulted <= 0; hit_count <= 0; miss_count <= 0;
            rsp_error <= 0; rsp_rdata <= 0;
            byte_count <= 0; stream_overflow <= 0;
            buffer_valid <= 0; buffer_sector <= 0;
        end else begin
            case (state)
                S_CLEAR: begin
                    if (clear_index == SET_BITS'(CACHE_LINES / WAYS - 1)) begin
                        state <= S_IDLE; invalidate_done <= 1;
                    end else clear_index <= clear_index + 1'b1;
                end
                S_IDLE: begin
                    timer <= 0;
                    if (invalidate) begin
                        buffer_valid <= 0;
                        clear_index <= 0; state <= S_CLEAR;
                    end else if (req_valid) begin
                        rsp_error <= 0; rsp_rdata <= 0;
                        if (req_addr[1:0] != 0 || rom_size > 26'd33554432 ||
                            ({1'b0, req_addr} + 26'd4) > rom_size) begin
                            rsp_error <= 1; state <= S_RESPONSE;
                        end else begin
                            sector_q <= req_addr[24:9]; size_q <= rom_size;
                            request_word <= req_addr[8:2];
                            set_index <= req_addr[9 +: SET_BITS];
                            state <= S_CHECK;
                        end
                    end
                end
                S_CHECK: begin
                    cache_index <= INDEX_BITS'(chosen_way) << SET_BITS | INDEX_BITS'(set_index);
                    line_way <= chosen_way;
                    if (tag_hit) begin
                        hit_count <= hit_count + 1'b1;
                        state <= buffer_hit ? S_BUFFER_RESPONSE : S_READ_REQ;
                    end else begin
                        // A new stream replaces the buffer even if it fails.
                        buffer_valid <= 0;
                        miss_count <= miss_count + 1'b1;
                        byte_count <= 0; stream_overflow <= 0; accumulator <= 0;
                        state <= S_SD_REQ;
                    end
                end
                S_SD_REQ: begin
                    if (sd_req_ready) begin timer <= 0; state <= S_SD_STREAM; end
                    else if (timeout_now) begin
                        faulted <= 1; rsp_error <= 1; state <= S_RESPONSE;
                    end else timer <= timer + 1'b1;
                end
                S_SD_STREAM: begin
                    // Bound the entire transfer, not just inter-byte idle.
                    // An overflowing/broken service could otherwise keep
                    // sending bytes forever while withholding sd_done.
                    if (!timeout_now) timer <= timer + 1'b1;
                    if (sd_rd_valid) begin
                        if (byte_count < 512) begin
                            case (byte_count[1:0])
                                0: accumulator[7:0] <= safe_byte;
                                1: accumulator[15:8] <= safe_byte;
                                2: accumulator[23:16] <= safe_byte;
                                3: sector_buffer[byte_count[8:2]] <= {safe_byte, accumulator};
                            endcase
                            byte_count <= byte_count + 1'b1;
                        end else stream_overflow <= 1;
                    end
                    if (sd_done) begin
                        timer <= 0;
                        if (sd_error || stream_overflow ||
                            (byte_count + 10'(sd_rd_valid)) != 512) begin
                            rsp_error <= 1; state <= S_RESPONSE;
                        end else begin fill_word <= 0; state <= S_FILL_FETCH; end
                    end else if (timeout_now) begin
                        faulted <= 1; rsp_error <= 1; state <= S_RESPONSE;
                    end
                end
                S_FILL_FETCH: begin
                    state <= S_FILL_REQ; timer <= 0;
                end
                S_FILL_REQ, S_READ_REQ: begin
                    if (mem_req_ready) begin
                        timer <= 0;
                        state <= state == S_FILL_REQ ? S_FILL_WAIT : S_READ_WAIT;
                    end else if (timeout_now) begin
                        faulted <= 1; rsp_error <= 1; state <= S_RESPONSE;
                    end else timer <= timer + 1'b1;
                end
                S_FILL_WAIT: begin
                    if (mem_rsp_valid) begin
                        timer <= 0;
                        if (mem_rsp_error) begin rsp_error <= 1; state <= S_RESPONSE; end
                        else if (fill_word == 127) begin
                            buffer_valid <= BUFFER_REUSE != 0; buffer_sector <= sector_q;
                            // Retain the backing read/error check on initial fill.
                            state <= S_READ_REQ;
                        end else begin fill_word <= fill_word + 1'b1; state <= S_FILL_FETCH; end
                    end else if (timeout_now) begin
                        faulted <= 1; rsp_error <= 1; state <= S_RESPONSE;
                    end else timer <= timer + 1'b1;
                end
                S_READ_WAIT: begin
                    if (mem_rsp_valid) begin
                        if (mem_rsp_error) buffer_valid <= 0;
                        timer <= 0; rsp_error <= mem_rsp_error;
                        rsp_rdata <= mem_rsp_error ? 32'd0 : mem_rsp_rdata;
                        state <= S_RESPONSE;
                    end else if (timeout_now) begin
                        faulted <= 1; rsp_error <= 1; state <= S_RESPONSE;
                    end else timer <= timer + 1'b1;
                end
                S_BUFFER_RESPONSE: begin
                    rsp_rdata <= fill_data; state <= S_RESPONSE;
                end
                S_RESPONSE: if (rsp_ready) state <= faulted ? S_FAULT : S_IDLE;
                S_FAULT: ; // only coordinated reset can discard late responses safely
                default: begin faulted <= 1; state <= S_FAULT; end
            endcase
        end
    end
endmodule
