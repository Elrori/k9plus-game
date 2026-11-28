// Self-checking single-master model; no physical SDRAM or board writes.
module tb_gba_masked_memory;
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

    gba_masked_memory #(.ADDR_WIDTH(ADDR_WIDTH), .TIMEOUT_CYCLES(TIMEOUT_CYCLES)) dut (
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
    integer lane, mask;
    initial begin
        for (integer i = 0; i < 32; i = i + 1) memory[i] = 32'h11223344 ^ i;
        reset_adapter();
        transaction(0, 0, 0, 0, 32'h11223344, 0, 1, 0);
        transaction(1, 0, 32'hdeadbeef, 4'hf, 0, 0, 0, 1, 5);
        transaction(0, 0, 0, 0, 32'hdeadbeef, 0, 1, 0);
        transaction(1, 1, 32'hffffffff, 0, 0, 0, 0, 0);
        transaction(0, 1, 0, 0, 32'h11223345, 0, 1, 0);

        transaction(1, 2, 32'ha1b2c3d4, 4'hf, 0, 0, 0, 1);
        expected = 32'ha1b2c3d4;
        for (lane = 0; lane < 4; lane = lane + 1) begin
            expected[lane*8 +: 8] = 8'h10 + lane;
            transaction(1, 2, (32'h10 + lane) << (lane*8), 4'b0001 << lane, 0, 0, 1, 1);
            transaction(0, 2, 0, 0, expected, 0, 1, 0);
        end
        transaction(1, 2, 32'h0000abcd, 4'b0011, 0, 0, 1, 1);
        transaction(1, 2, 32'h98760000, 4'b1100, 0, 0, 1, 1);
        transaction(0, 2, 0, 0, 32'h9876abcd, 0, 1, 0);

        // Include every nontrivial mask, including noncontiguous lanes.
        expected = 32'h9876abcd;
        for (mask = 1; mask < 15; mask = mask + 1) begin
            for (lane = 0; lane < 4; lane = lane + 1)
                if (mask & (1 << lane)) expected[lane*8 +: 8] = 8'h50 + mask + lane;
            transaction(1, 2, {8'(8'h53+mask), 8'(8'h52+mask), 8'(8'h51+mask), 8'(8'h50+mask)},
                        4'(mask), 0, 0, 1, 1);
            transaction(0, 2, 0, 0, expected, 0, 1, 0);
        end

        allow_accept = 0;
        fork
            begin
                repeat (6) @(negedge clk); allow_accept = 1;
            end
            transaction(1, 3, 32'h76543210, 4'hf, 0, 0, 0, 1, 4);
        join
        transaction(0, 3, 0, 0, 32'h76543210, 0, 1, 0);

        // Backpressure between the read and write of a partial update. The
        // merged whole word must remain stable and no second request may enter.
        fork
            begin
                @(posedge clk);
                while (!(mem_req_valid && mem_req_ready && !mem_req_write)) @(posedge clk);
                @(negedge clk); allow_accept = 0;
                repeat (8) @(negedge clk);
                allow_accept = 1;
            end
            transaction(1, 3, 32'h000000ef, 4'h1, 0, 0, 1, 1);
        join
        transaction(0, 3, 0, 0, 32'h765432ef, 0, 1, 0);
        transaction(1, 3, 32'h76543210, 4'hf, 0, 0, 0, 1);

        fail_read = 1;
        transaction(0, 3, 0, 0, 0, 1, 1, 0);
        transaction(1, 3, 32'hffff0000, 4'hc, 0, 1, 1, 0);
        check(memory[3] == 32'h76543210, "failed RMW read never writes");
        fail_read = 0; fail_write = 1;
        transaction(1, 3, 32'h55555555, 4'hf, 0, 1, 0, 1);
        transaction(1, 3, 32'haaaa0000, 4'hc, 0, 1, 1, 1);
        check(memory[3] == 32'h76543210, "refused write preserves modeled memory");
        fail_write = 0;
        check(!faulted, "explicit backend errors do not poison future requests");
        transaction(0, 3, 0, 0, 32'h76543210, 0, 1, 0);

        // Acknowledge on the accepting edge, including both RMW operations.
        immediate_ack = 1;
        transaction(1, 4, 32'h12345678, 4'hf, 0, 0, 0, 1);
        transaction(1, 4, 32'h00ab0000, 4'h4, 0, 0, 1, 1);
        transaction(0, 4, 0, 0, 32'h12ab5678, 0, 1, 0);
        immediate_ack = 0;

        allow_accept = 0;
        transaction(1, 5, 32'hcafebabe, 4'hf, 0, 1, 0, 0);
        check(faulted && !req_ready && !mem_req_valid, "accept timeout faults closed");
        allow_accept = 1;
        repeat (4) @(negedge clk);
        check(!req_ready && memory[5] == (32'h11223344 ^ 5), "faulted adapter cannot submit old write");
        reset_adapter();

        // Response timeout followed by actual late response: never satisfy a
        // different front transaction after retiring the timeout error.
        response_delay = TIMEOUT_CYCLES + 6;
        transaction(0, 3, 0, 0, 0, 1, 1, 0, 2);
        check(faulted && !req_ready, "response timeout faults closed");
        repeat (TIMEOUT_CYCLES + 10) @(negedge clk);
        check(!pending && !req_ready && !rsp_valid, "late response discarded while faulted");
        reset_adapter(); response_delay = 2;
        transaction(0, 3, 0, 0, 32'h76543210, 0, 1, 0);

        // Full-write ack timeout does not imply rollback. Model the delayed
        // backend actually committing later, and ensure no false success.
        response_delay = TIMEOUT_CYCLES + 6;
        transaction(1, 6, 32'hfacefeed, 4'hf, 0, 1, 0, 1);
        check(faulted && !req_ready, "write response timeout faults closed");
        repeat (TIMEOUT_CYCLES + 10) @(negedge clk);
        check(memory[6] == 32'hfacefeed && !rsp_valid, "late physical write is not reported successful");
        reset_adapter(); response_delay = 2;

        // Timeout the write-accept phase specifically after a successful RMW
        // read. No write was accepted, so the old word is still present.
        fork
            begin
                @(posedge clk);
                while (!(mem_req_valid && mem_req_ready && !mem_req_write)) @(posedge clk);
                @(negedge clk); allow_accept = 0;
            end
            transaction(1, 3, 32'h0000ffff, 4'h3, 0, 1, 1, 0);
        join
        check(faulted && memory[3] == 32'h76543210, "RMW write-accept timeout preserves old word");
        allow_accept = 1;
        reset_adapter();

        // Timeout waiting for the write acknowledgment after a successful
        // RMW read, then discard the late ack and require coordinated reset.
        fork
            begin
                @(posedge clk);
                while (!(mem_req_valid && mem_req_ready && !mem_req_write)) @(posedge clk);
                @(negedge clk); response_delay = TIMEOUT_CYCLES + 6;
            end
            transaction(1, 7, 32'h0000abcd, 4'h3, 0, 1, 1, 1);
        join
        check(faulted && !req_ready, "RMW write-response timeout faults closed");
        repeat (TIMEOUT_CYCLES + 10) @(negedge clk);
        check(memory[7] == 32'h1122abcd && !rsp_valid, "late RMW commit never falsely acknowledges");
        reset_adapter(); response_delay = 2;

        // Backend shares reset; reset during RMW read must prevent the write.
        response_delay = 7;
        @(negedge clk); req_valid = 1; req_write = 1; req_addr = 3;
        req_wdata = 32'hffffffff; req_wstrb = 4'h3;
        @(negedge clk); req_valid = 0;
        repeat (2) @(negedge clk);
        check(pending && !pending_write, "RMW read outstanding before reset");
        reset_adapter(); response_delay = 2;
        repeat (10) @(negedge clk);
        check(!rsp_valid && memory[3] == 32'h76543210, "reset prevents stale RMW write/ack");
        transaction(0, 3, 0, 0, 32'h76543210, 0, 1, 0);
        $display("TB_GBA_MASKED_MEMORY_PASS checks=%0d", checks);
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "global test timeout");
    end
endmodule
