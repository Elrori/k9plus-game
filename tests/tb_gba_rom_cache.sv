`timescale 1ns/1ps

// No board/card writes: fully behavioural backing services.
module tb_gba_rom_cache;
    localparam int LINES = 4;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;
    logic req_valid = 0, rsp_ready = 1, invalidate = 0;
    logic [24:0] req_addr = 0;
    logic [25:0] rom_size = 26'd33554432;
    wire req_ready, rsp_valid, rsp_error, invalidate_ready, invalidate_done;
    wire [31:0] rsp_rdata, hit_count, miss_count;
    wire busy, stall, faulted;
    wire mem_req_valid, mem_req_write;
    wire [20:0] mem_req_addr;
    wire [31:0] mem_req_wdata;
    wire mem_req_ready;
    logic mem_rsp_valid = 0, mem_rsp_error = 0;
    logic [31:0] mem_rsp_rdata = 0;
    wire sd_req_valid, sd_req_ready;
    wire [15:0] sd_req_sector;
    logic sd_rd_valid = 0, sd_done = 0, sd_error = 0;
    logic [7:0] sd_rd_data = 0;

    gba_rom_cache #(.CACHE_LINES(LINES), .TIMEOUT_CYCLES(2048)) dut (.*);

    int checks = 0, cycles = 0, sd_requests = 0, mem_requests = 0;
    int sd_mode = 0, generation = 0;
    int fail_write_word = -1;
    bit block_sd_request = 0, block_mem_request = 0, hold_mem_response = 0;
    bit error_next_mem = 0, error_next_read = 0;
    bit mem_pending = 0, mem_write_q, mem_error_q;
    int mem_delay;
    logic [20:0] mem_addr_q;
    logic [31:0] mem_wdata_q;
    logic [31:0] memory [0:LINES*128-1];
    bit sd_active = 0;
    int sd_pos, sd_delay, sd_mode_q, sd_generation_q;
    logic [15:0] sd_sector_q;

    assign mem_req_ready = !mem_pending && !block_mem_request && (cycles % 5 != 0);
    assign sd_req_ready = !sd_active && !block_sd_request && (cycles % 3 != 0);

    function automatic [7:0] rom_byte(input int addr, input int gen);
        return 8'(addr ^ (addr >> 7) ^ (addr >> 16) ^ (gen * 8'hb7));
    endfunction
    function automatic [31:0] rom_word(input int addr, input int gen);
        return {rom_byte(addr+3, gen), rom_byte(addr+2, gen),
                rom_byte(addr+1, gen), rom_byte(addr, gen)};
    endfunction
    task automatic check(input bit pass, input string label_text);
        checks++;
        if (!pass) $fatal(1, "FAIL %s at %0t", label_text, $time);
    endtask

    always @(posedge clk) begin
        cycles <= cycles + 1;
        mem_rsp_valid <= 0; sd_rd_valid <= 0; sd_done <= 0; sd_error <= 0;
        if (rst) begin
            mem_pending <= 0; sd_active <= 0;
        end else begin
            if (mem_req_valid && mem_req_ready) begin
                mem_requests <= mem_requests + 1;
                mem_pending <= 1; mem_delay <= 2 + (cycles % 3);
                mem_addr_q <= mem_req_addr; mem_write_q <= mem_req_write;
                mem_wdata_q <= mem_req_wdata;
                mem_error_q <= error_next_mem || (error_next_read && !mem_req_write) ||
                               (mem_req_write && int'(mem_req_addr[6:0]) == fail_write_word);
                if (mem_req_write && int'(mem_req_addr[6:0]) == fail_write_word) fail_write_word <= -1;
                error_next_mem <= 0;
                if (!mem_req_write) error_next_read <= 0;
                if (mem_req_addr >= LINES*128) $fatal(1, "cache memory outside allocation");
            end
            if (mem_pending && !hold_mem_response) begin
                if (mem_delay != 0) mem_delay <= mem_delay - 1;
                else begin
                    mem_pending <= 0; mem_rsp_valid <= 1; mem_rsp_error <= mem_error_q;
                    if (mem_write_q && !mem_error_q) memory[mem_addr_q] <= mem_wdata_q;
                    mem_rsp_rdata <= memory[mem_addr_q];
                end
            end
            if (sd_req_valid && sd_req_ready) begin
                sd_requests <= sd_requests + 1; sd_active <= 1;
                sd_pos <= 0; sd_delay <= 3; sd_sector_q <= sd_req_sector;
                sd_mode_q <= sd_mode; sd_generation_q <= generation;
            end
            if (sd_active && sd_mode_q != 4) begin
                if (sd_delay != 0) sd_delay <= sd_delay - 1;
                else begin
                    // mode 1 explicit early error; 2 short; 3 overlong;
                    // 5 error on final byte; normal done with final byte.
                    if ((sd_mode_q == 1 && sd_pos == 20) ||
                        (sd_mode_q == 2 && sd_pos == 100)) begin
                        sd_done <= 1; sd_error <= sd_mode_q == 1; sd_active <= 0;
                    end else begin
                        sd_rd_valid <= 1;
                        sd_rd_data <= rom_byte(int'(sd_sector_q)*512 + sd_pos, sd_generation_q);
                        sd_pos <= sd_pos + 1; sd_delay <= 1;
                        if (sd_mode_q != 6 && ((sd_mode_q != 3 && sd_pos == 511) || sd_pos == 512)) begin
                            sd_done <= 1; sd_error <= sd_mode_q == 5; sd_active <= 0;
                        end
                    end
                end
            end
        end
    end

    task automatic reset_cache;
        @(negedge clk); rst = 1; req_valid = 0; invalidate = 0; rsp_ready = 1;
        block_sd_request = 0; block_mem_request = 0; hold_mem_response = 0;
        error_next_mem = 0; error_next_read = 0; sd_mode = 0;
        fail_write_word = -1;
        #1;
        check(!req_ready && !invalidate_ready && !rsp_valid &&
              !mem_req_valid && !sd_req_valid, "reset immediately masks all handshakes");
        repeat (3) @(negedge clk);
        rst = 0;
        wait (req_ready); @(negedge clk);
        check(!faulted, "reset clears fault");
    endtask
    task automatic do_read(input int addr, input bit expected_error, input int response_delay = 0);
        int waited;
        logic [31:0] held_data;
        logic held_error;
        @(negedge clk); req_addr = 25'(addr); req_valid = 1; rsp_ready = 0; #1;
        waited = 0;
        while (!req_ready) begin
            @(negedge clk); waited++;
            if (waited > 10000) $fatal(1, "request never accepted");
        end
        check(stall, "stall asserted on accepting cycle");
        @(negedge clk); req_valid = 0; waited = 0;
        while (!rsp_valid) begin
            @(negedge clk); waited++;
            if (waited > 15000) $fatal(1, "response never arrived");
        end
        check(rsp_error === expected_error, $sformatf("error expected=%0b addr=%h", expected_error, addr));
        if (!expected_error) check(rsp_rdata === rom_word(addr, generation), $sformatf("word/endian addr=%h actual=%h", addr, rsp_rdata));
        else check(rsp_rdata == 0, "error never exposes old data");
        held_data = rsp_rdata; held_error = rsp_error;
        repeat(response_delay) begin
            @(negedge clk);
            check(rsp_valid && rsp_rdata === held_data && rsp_error === held_error, "response held under backpressure");
            check(!req_ready && stall, "no second outstanding request");
        end
        rsp_ready = 1; @(negedge clk);
    endtask
    task automatic invalidate_cache;
        @(negedge clk); invalidate = 1;
        wait(invalidate_ready); @(negedge clk); invalidate = 0;
        wait(invalidate_done); @(negedge clk);
        check(req_ready, "invalidate returns idle");
    endtask

    initial begin : tests
        int before_sd, before_mem;
        reset_cache();
        before_sd = sd_requests;
        do_read(0, 0, 5);
        check(sd_requests == before_sd + 1 && miss_count == 1, "cold miss");
        before_mem = mem_requests;
        do_read(4, 0); do_read(508, 0);
        check(sd_requests == before_sd + 1 && hit_count == 2, "same sector hits");
        check(mem_requests == before_mem, "recent sector reuses buffer without SDRAM reads");
        do_read(512, 0); before_mem = mem_requests;
        do_read(0, 0);
        check(mem_requests == before_mem + 1, "older resident sector reads SDRAM");
        before_mem = mem_requests; do_read(516, 0, 5);
        check(mem_requests == before_mem, "older resident read preserves recent buffer identity");
        do_read(512, 0); do_read(1024, 0); do_read(1536, 0);
        do_read(2048, 0); before_sd = sd_requests; do_read(0, 0);
        check(sd_requests == before_sd + 1, "conflict evicts earlier tag");
        do_read(33554428, 0); // exact final word of 32 MiB address space
        before_sd = sd_requests; before_mem = mem_requests;
        rom_size = 26'd1027; do_read(1024, 1); do_read(2, 1);
        rom_size = 0; do_read(0, 1);
        rom_size = 26'd33554433; do_read(0, 1);
        check(sd_requests == before_sd && mem_requests == before_mem, "range errors do not touch services");
        invalidate_cache(); rom_size = 26'd1028;
        do_read(1024, 0);
        check(memory[2*128+1] == 0 && memory[2*128+127] == 0, "tail sector padded beyond actual file");
        rom_size = 26'd33554432; generation = 1; invalidate_cache();
        do_read(1024, 0); // no stale word from prior ROM
        for (int mode = 1; mode <= 5; mode++) if (mode != 4) begin
            invalidate_cache(); sd_mode = mode; before_mem = mem_requests;
            do_read(0, 1);
            check(mem_requests == before_mem && !faulted, "malformed/error sector never published or written");
            sd_mode = 0; do_read(0, 0);
        end
        invalidate_cache(); error_next_mem = 1; do_read(0, 1);
        check(!faulted, "reported fill error retryable");
        before_sd = sd_requests; do_read(0, 0);
        check(sd_requests == before_sd + 1, "partial fill did not publish tag");
        // Evict sector zero, then fail halfway through its replacement.
        // Neither the old tag nor the half-written replacement may hit.
        fail_write_word = 64; do_read(2048, 1); before_sd = sd_requests;
        do_read(0, 0);
        check(sd_requests == before_sd + 1, "failed conflicting fill invalidates old tag");
        do_read(2048, 0); before_sd = sd_requests; do_read(2048, 0);
        check(sd_requests == before_sd, "retry fills complete replacement");
        error_next_read = 1; do_read(0, 1); before_sd = sd_requests; do_read(0, 0);
        check(sd_requests == before_sd + 1, "reported read error invalidates line");
        for (int i = 0; i < 32; i++)
            do_read(((i*7919*512) ^ (i*4)) & 25'h1fffffc, 0, i % 3);
        // Hold invalidate while busy; it cannot discard an outstanding
        // frontend response or a service operation. It is accepted only
        // after that read's response completes.
        fork
            do_read(512, 0, 4);
            begin
                wait(sd_active); @(negedge clk); invalidate = 1;
                check(!invalidate_ready, "busy invalidate is not accepted early");
                wait(invalidate_ready); @(posedge clk); @(negedge clk); invalidate = 0;
                wait(invalidate_done); @(negedge clk);
            end
        join
        before_sd = sd_requests; do_read(512, 0);
        check(sd_requests == before_sd + 1, "queued invalidation clears completed fill");
        // A coordinated reset during a pending sector discards all tags.
        @(negedge clk); req_addr = 1024; req_valid = 1;
        @(negedge clk); req_valid = 0;
        wait(sd_active); repeat(10) @(negedge clk); reset_cache();
        do_read(1024, 0);
        // Stuck service timeouts quarantine until a coordinated reset.
        invalidate_cache(); block_sd_request = 1; do_read(0, 1);
        check(faulted && !req_ready && !sd_req_valid, "SD request timeout quarantined");
        reset_cache(); sd_mode = 4; do_read(0, 1);
        check(faulted && !req_ready, "SD stream timeout quarantined");
        // Explicitly resume the ALREADY ACCEPTED service, not merely the
        // mode for its next request; inject actual late bytes and done.
        check(sd_active && sd_mode_q == 4, "timed-out SD transaction remains outstanding");
        @(negedge clk); sd_mode_q = 0;
        wait(sd_rd_valid);
        check(faulted && !req_ready, "late SD bytes cannot release quarantine");
        wait(sd_done); @(negedge clk); repeat (4) @(negedge clk);
        check(faulted && !req_ready, "late service cannot clear quarantine");
        reset_cache(); sd_mode = 6; do_read(0, 1);
        check(faulted && !req_ready, "endless overflowing SD stream cannot avoid timeout");
        reset_cache(); block_mem_request = 1; do_read(0, 1);
        check(faulted && !req_ready, "memory request timeout quarantined");
        reset_cache(); hold_mem_response = 1; do_read(0, 1);
        check(faulted && !req_ready, "memory response timeout quarantined");
        hold_mem_response = 0; repeat (10) @(negedge clk);
        check(faulted && !req_ready, "late memory ACK ignored");
        reset_cache(); do_read(0, 0);
        // Assert reset exactly while a backend write request is exposed:
        // no service can accept a ghost write on the next clock edge.
        invalidate_cache();
        @(negedge clk); req_addr = 512; req_valid = 1;
        @(negedge clk); req_valid = 0;
        wait(mem_req_valid && mem_req_write);
        @(negedge clk); rst = 1; req_valid = 1; invalidate = 1; #1;
        before_mem = mem_requests;
        check(!req_ready && !invalidate_ready && !rsp_valid &&
              !mem_req_valid && !sd_req_valid, "reset suppresses pending request and frontend accept");
        @(posedge clk); @(negedge clk);
        check(mem_requests == before_mem, "no ghost memory write during reset");
        reset_cache(); do_read(512, 0);
        $display("GBA_ROM_CACHE_PASS checks=%0d SD_reads=%0d memory_transactions=%0d", checks, sd_requests, mem_requests);
        $finish;
    end
    initial begin #10000000; $fatal(1, "global timeout state=%0d req=%b inv=%b sd_active=%b sd_mode=%0d", dut.state, req_valid, invalidate, sd_active, sd_mode); end
endmodule
