// Self-checking single-master model; no physical SDRAM or board writes.
module tb_gba_word_cache;
    localparam integer ADDR_WIDTH = 5;
    localparam integer TIMEOUT_CYCLES = 12;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst = 1;
    logic req_valid = 0, req_write = 0, rsp_ready = 0;
    wire req_ready, rsp_valid, rsp_error, faulted;
    logic [ADDR_WIDTH-1:0] req_addr = 0;
    logic [31:0] req_wdata = 0;
    logic [3:0] req_wstrb = 0;
    wire [31:0] rsp_rdata;
    wire mem_req_valid, mem_req_ready, mem_req_write, mem_rsp_valid, mem_rsp_error;
    wire [ADDR_WIDTH-1:0] mem_req_addr;
    wire [31:0] mem_req_wdata, mem_rsp_rdata;

    gba_masked_memory #(.ADDR_WIDTH(ADDR_WIDTH), .TIMEOUT_CYCLES(TIMEOUT_CYCLES), .WORD_CACHE_ENABLE(1), .WORD_CACHE_BASE(0), .WORD_CACHE_MASK(16)) dut (
        .clk, .rst, .req_valid, .req_ready, .req_write, .req_addr, .req_wdata, .req_wstrb,
        .rsp_valid, .rsp_ready, .rsp_rdata, .rsp_error, .faulted,
        .mem_req_valid, .mem_req_ready, .mem_req_write, .mem_req_addr, .mem_req_wdata,
        .mem_rsp_valid, .mem_rsp_rdata, .mem_rsp_error
    );

    logic [31:0] memory [0:31];
    logic allow_accept = 1, immediate_ack = 0;
    logic fail_read = 0, fail_write = 0;
    integer response_delay = 2;
    logic pending = 0, pending_write, pending_error;
    logic [ADDR_WIDTH-1:0] pending_addr;
    logic [31:0] pending_data;
    integer delay_left;
    logic scheduled_valid = 0, scheduled_error = 0;
    logic [31:0] scheduled_data = 0;
    integer read_count = 0, write_count = 0;
    integer checks = 0;
    wire immediate_response = immediate_ack && mem_req_valid && mem_req_ready;
    assign mem_req_ready = allow_accept && !pending && !rst;
    assign mem_rsp_valid = scheduled_valid || immediate_response;
    assign mem_rsp_error = immediate_response ? (mem_req_write ? fail_write : fail_read) : scheduled_error;
    assign mem_rsp_rdata = immediate_response ? memory[mem_req_addr] : scheduled_data;

    // Backend accepts whole-word writes only, and acknowledges writes too.
    always @(posedge clk) begin
        scheduled_valid <= 0;
        if (rst) begin
            pending <= 0; read_count <= 0; write_count <= 0;
            scheduled_error <= 0; scheduled_data <= 0;
        end else begin
            if (pending) begin
                if (delay_left > 0) delay_left <= delay_left - 1;
                else begin
                    pending <= 0; scheduled_valid <= 1;
                    scheduled_error <= pending_error;
                    scheduled_data <= memory[pending_addr];
                    if (pending_write && !pending_error) memory[pending_addr] <= pending_data;
                end
            end
            if (mem_req_valid && mem_req_ready) begin
                if (mem_req_write) write_count <= write_count + 1;
                else read_count <= read_count + 1;
                if (immediate_ack) begin
                    if (mem_req_write && !fail_write) memory[mem_req_addr] <= mem_req_wdata;
                end else begin
                    pending <= 1; pending_write <= mem_req_write;
                    pending_error <= mem_req_write ? fail_write : fail_read;
                    pending_addr <= mem_req_addr; pending_data <= mem_req_wdata;
                    delay_left <= response_delay;
                end
            end
        end
    end

    task automatic check(input logic okay, input string message);
        begin
            checks = checks + 1;
            if (okay !== 1'b1) $fatal(1, "FAIL: %s @%0t", message, $time);
        end
    endtask

    // Verify backend request stability under backpressure.
    logic held_request = 0;
    logic held_write;
    logic [ADDR_WIDTH-1:0] held_addr;
    logic [31:0] held_data;
    always @(posedge clk) begin
        if (rst) held_request <= 0;
        else begin
            if (held_request && !faulted) begin
                check(mem_req_valid, "backend valid held until acceptance");
                check({mem_req_write, mem_req_addr, mem_req_wdata} ===
                      {held_write, held_addr, held_data}, "backend fields stable");
            end
            held_request <= mem_req_valid && !mem_req_ready;
            held_write <= mem_req_write; held_addr <= mem_req_addr; held_data <= mem_req_wdata;
        end
    end

    task automatic reset_adapter;
        begin
            @(negedge clk); rst = 1; req_valid = 0; rsp_ready = 0;
            repeat (3) @(negedge clk);
            rst = 0;
            @(negedge clk);
            check(req_ready && !rsp_valid && !faulted, "reset clears fault and restores idle");
        end
    endtask

    task automatic transaction(
        input logic wr, input logic [ADDR_WIDTH-1:0] address,
        input logic [31:0] data, input logic [3:0] strobe,
        input logic [31:0] expected_data, input logic expected_error,
        input integer expected_reads, input integer expected_writes,
        input integer response_stall = 0
    );
        integer start_reads, start_writes, guard_count;
        logic [31:0] saved_data;
        logic saved_error;
        begin
            start_reads = read_count; start_writes = write_count;
            @(negedge clk);
            req_write = wr; req_addr = address; req_wdata = data; req_wstrb = strobe;
            req_valid = 1; rsp_ready = 0; guard_count = 0;
            @(posedge clk);
            while (!req_ready) begin
                guard_count = guard_count + 1;
                if (guard_count > 100) $fatal(1, "front request not accepted");
                @(posedge clk);
            end
            @(negedge clk); req_valid = 0; guard_count = 0;
            while (!rsp_valid) begin
                check(!req_ready, "one front request outstanding");
                @(negedge clk); guard_count = guard_count + 1;
                if (guard_count > 100) $fatal(1, "front response missing");
            end
            check(rsp_error === expected_error, "front error status");
            check(rsp_rdata === expected_data, "front data / zero write response");
            saved_data = rsp_rdata; saved_error = rsp_error;
            repeat (response_stall) begin
                @(negedge clk);
                check(rsp_valid && !req_ready, "response backpressure holds valid");
                check(rsp_rdata === saved_data && rsp_error === saved_error, "response stable");
            end
            if (read_count - start_reads != expected_reads || write_count - start_writes != expected_writes)
                $display("COUNT wr=%0b addr=%0d reads=%0d expected=%0d writes=%0d expected=%0d", wr, address,
                         read_count-start_reads, expected_reads, write_count-start_writes, expected_writes);
            check(read_count - start_reads == expected_reads, "backend read count");
            check(write_count - start_writes == expected_writes, "backend write count");
            rsp_ready = 1;
            @(negedge clk); rsp_ready = 0;
            check(!rsp_valid, "response retires exactly once");
        end
    endtask

    logic [31:0] expected;
    integer mask, lane;
    initial begin
        for (integer i = 0; i < 32; i++) memory[i] = 32'h11223344 ^ i;
        reset_adapter();
        transaction(0, 0, 0, 0, 32'h11223344, 0, 1, 0);
        transaction(0, 0, 0, 0, 32'h11223344, 0, 0, 0, 5);
        transaction(1, 0, 32'haabbccdd, 15, 0, 0, 0, 1);
        transaction(0, 0, 0, 0, 32'haabbccdd, 0, 0, 0);
        expected = 32'haabbccdd;
        for (mask = 1; mask < 15; mask++) begin
            for (lane = 0; lane < 4; lane++)
                if (mask & (1 << lane)) expected[lane*8 +: 8] = 8'h50 + mask + lane;
            transaction(1, 0, {8'(8'h53+mask),8'(8'h52+mask),8'(8'h51+mask),8'(8'h50+mask)},
                        4'(mask), 0, 0, 0, 1, mask%3);
            check(memory[0] == expected, "write-through commits every mask before response");
            transaction(0, 0, 0, 0, expected, 0, 0, 0);
        end
        transaction(1, 1, 32'hffffffff, 0, 0, 0, 0, 0);
        transaction(0, 0, 0, 0, expected, 0, 0, 0);
        transaction(0, 16, 0, 0, memory[16], 0, 1, 0);
        transaction(0, 16, 0, 0, memory[16], 0, 1, 0);
        transaction(1, 16, 32'h12345678, 15, 0, 0, 0, 1);
        transaction(1, 16, 32'hab, 1, 0, 0, 1, 1);
        transaction(0, 0, 0, 0, expected, 0, 0, 0);
        transaction(0, 1, 0, 0, memory[1], 0, 1, 0);
        transaction(0, 0, 0, 0, expected, 0, 1, 0);
        fail_write = 1;
        transaction(1, 0, 32'hffffffff, 3, 0, 1, 0, 1);
        fail_write = 0;
        transaction(0, 0, 0, 0, expected, 0, 1, 0);
        fail_read = 1;
        transaction(1, 2, 32'hffffffff, 3, 0, 1, 1, 0);
        fail_read = 0;
        transaction(0, 0, 0, 0, expected, 0, 1, 0);
        immediate_ack = 1;
        transaction(1, 3, 32'h12345678, 15, 0, 0, 0, 1);
        transaction(1, 3, 32'hab00, 2, 0, 0, 0, 1);
        transaction(0, 3, 0, 0, 32'h1234ab78, 0, 0, 0);
        immediate_ack = 0; allow_accept = 0;
        fork
            begin repeat(6) @(negedge clk); allow_accept = 1; end
            transaction(1, 3, 32'hcdef0000, 12, 0, 0, 0, 1, 4);
        join
        transaction(0, 3, 0, 0, 32'hcdefab78, 0, 0, 0);
        allow_accept = 0;
        transaction(1, 3, 32'hffffffff, 3, 0, 1, 0, 0);
        check(faulted && !req_ready, "cached RMW timeout quarantines adapter");
        allow_accept = 1; reset_adapter();
        transaction(0, 3, 0, 0, 32'hcdefab78, 0, 1, 0);
        response_delay = TIMEOUT_CYCLES + 6;
        transaction(1, 3, 32'h11220000, 12, 0, 1, 0, 1);
        repeat(TIMEOUT_CYCLES+10) @(negedge clk);
        check(faulted && !rsp_valid && memory[3] == 32'h1122ab78, "late write never returns cached success");
        reset_adapter(); response_delay = 2;
        transaction(0, 3, 0, 0, 32'h1122ab78, 0, 1, 0);
        reset_adapter(); memory[3] = 32'hcafebabe;
        transaction(0, 3, 0, 0, 32'hcafebabe, 0, 1, 0);
        $display("TB_GBA_WORD_CACHE_PASS checks=%0d",checks); $finish;
    end
    initial begin #200000; $fatal(1, "global timeout"); end
endmodule
