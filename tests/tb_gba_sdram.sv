`timescale 1ns/1ps

// Behavioral SDRAM pin timing + actual packed-controller/RMW composition.
// Not a vendor model or electrical/timing closure proof for the real board.
module tb_gba_sdram;
    parameter integer FREQ = 66_666_667;
    parameter integer CL = 2;
    localparam real T = 1.0e9 / FREQ;
    localparam real T_OUT = 3.5, T_IN = 1.5;
    logic clk = 0, rst = 1;
    always #(T/2) clk = ~clk;
    logic pin_clk;
    always @(clk) pin_clk <= #(T*0.75 + T_OUT) clk;

    logic req_valid = 0, req_write = 0, rsp_ready = 1;
    logic [20:0] req_addr = 0;
    logic [31:0] req_wdata = 0;
    logic [3:0] req_wstrb = 0;
    wire req_ready, rsp_valid, rsp_error, faulted;
    wire [31:0] rsp_rdata;
    wire mem_req_valid, mem_req_ready, mem_req_write, mem_rsp_valid, mem_rsp_error;
    wire [20:0] mem_req_addr;
    wire [31:0] mem_req_wdata, mem_rsp_rdata;
    wire busy;
    wire [31:0] refresh_count;
    wire [31:0] dq;
    wire [10:0] a;
    wire [1:0] ba;
    wire nras, ncas, nwe;

    gba_masked_memory #(.ADDR_WIDTH(21), .TIMEOUT_CYCLES(512)) adapter (
        .clk, .rst, .req_valid, .req_ready, .req_write, .req_addr, .req_wdata, .req_wstrb,
        .rsp_valid, .rsp_ready, .rsp_rdata, .rsp_error, .faulted,
        .mem_req_valid, .mem_req_ready, .mem_req_write, .mem_req_addr, .mem_req_wdata,
        .mem_rsp_valid, .mem_rsp_rdata, .mem_rsp_error
    );
    sdram_gba_packed #(.FREQ(FREQ), .CL(CL)) dut (
        .clk, .rst, .req_valid(mem_req_valid), .req_ready(mem_req_ready),
        .req_write(mem_req_write), .req_addr(mem_req_addr), .req_wdata(mem_req_wdata),
        .rsp_valid(mem_rsp_valid), .rsp_rdata(mem_rsp_rdata), .rsp_error(mem_rsp_error),
        .busy, .refresh_count, .SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba),
        .SDRAM_nRAS(nras), .SDRAM_nCAS(ncas), .SDRAM_nWE(nwe)
    );

    // Separate command/output and input delays, with the board's pin-clock
    // phase. First data appears CL complete pin-clock cycles after READ.
    wire [10:0] a_m;
    wire [1:0] ba_m;
    wire nras_m, ncas_m, nwe_m;
    wire [31:0] dq_m;
    assign #(T_OUT) a_m = a;
    assign #(T_OUT) ba_m = ba;
    assign #(T_OUT) {nras_m,ncas_m,nwe_m} = {nras,ncas,nwe};
    assign #(T_OUT) dq_m = dq;
    logic [31:0] dq_drive = 'z;
    assign #(T_IN) dq = dq_drive;
    logic [31:0] memory [0:2097151];
    logic [31:0] reference_memory [0:2097151];
    bit row_open[0:3];
    logic [10:0] row[0:3];
    realtime last_active[0:3], bank_available[0:3];
    real last_refresh = -1000.0, last_any_active = -1000.0;
    real global_available = 0.0, reset_release = 0.0;
    integer initialization_refreshes = 0, runtime_refreshes = 0;
    integer checks = 0, accesses = 0, backend_requests = 0, backend_responses = 0;
    integer read_commands = 0, write_commands = 0;
    bit mode_set = 0, precharged = 0;
    bit bank_seen[0:3];
    logic previous_mem_held = 0;
    logic [53:0] held_fields;

    task automatic check(input logic condition, input string message);
        checks = checks + 1;
        if (condition !== 1'b1) $fatal(1, "FAIL: %s @%0t", message, $time);
    endtask
    integer pending_read_clocks = 0;
    logic [31:0] pending_read_data;

    always @(negedge rst) reset_release = $realtime;
    always @(posedge rst) begin
        mode_set = 0; precharged = 0; initialization_refreshes = 0;
        last_refresh = -1000.0; global_available = 0; dq_drive = 'z;
        pending_read_clocks = 0; last_any_active = -1000.0;
        for (integer bank = 0; bank < 4; bank = bank + 1) begin
            row_open[bank] = 0; last_active[bank] = -1000.0; bank_available[bank] = 0;
        end
    end

    realtime precharge_start;
    always @(posedge pin_clk) if (!rst) begin
        if (pending_read_clocks != 0) begin
            pending_read_clocks = pending_read_clocks - 1;
            if (pending_read_clocks == 0) begin
                dq_drive <= #5.4 pending_read_data;
                dq_drive <= #(T+2.5) 32'hzzzzzzzz;
            end
        end
        case ({nras_m,ncas_m,nwe_m})
            3'b010: begin
                check($realtime-reset_release >= 200000.0, "power-up NOP period at least200us");
                check(a_m[10], "initial PRECHARGE ALL");
                precharged = 1;
                for (integer bank = 0; bank < 4; bank = bank + 1) begin
                    row_open[bank] = 0; bank_available[bank] = $realtime + 21.0;
                end
                global_available = $realtime + 21.0;
            end
            3'b001: begin
                check(precharged, "refresh follows precharge");
                check($realtime + 0.01 >= global_available, "tRFC/tRP recovery before refresh");
                for (integer bank = 0; bank < 4; bank = bank + 1)
                    check(!row_open[bank] && $realtime+0.01 >= bank_available[bank], "all banks safely closed for refresh");
                if (mode_set) begin
                    runtime_refreshes = runtime_refreshes + 1;
                    check($realtime-last_refresh <= 7812.5, "refresh deadline under traffic/idle");
                end else initialization_refreshes = initialization_refreshes + 1;
                last_refresh = $realtime; global_available = $realtime + 70.0;
            end
            3'b000: begin
                check(initialization_refreshes == 8, "exactly eight initialization refreshes");
                check($realtime+0.01 >= global_available, "tRFC before MRS");
                check(a_m[6:4] == 3'(CL) && a_m[2:0] == 0 && !a_m[3] && !a_m[9], "CL/BL1/sequential mode");
                mode_set = 1; global_available = $realtime + 2*T;
            end
            3'b011: begin
                check(mode_set, "ACTIVE after initialization/MRS");
                check($realtime+0.01 >= global_available, "tRFC/tMRD before ACTIVE");
                check(!row_open[ba_m] && $realtime+0.01 >= bank_available[ba_m], "tRP/AP before ACTIVE");
                check($realtime-last_active[ba_m]+0.01 >= 66.0, "tRC same bank");
                check($realtime-last_any_active+0.01 >= 14.0, "tRRD between banks");
                row_open[ba_m] = 1; row[ba_m] = a_m;
                last_active[ba_m] = $realtime; last_any_active = $realtime; bank_seen[ba_m] = 1;
            end
            3'b100,3'b101: begin
                integer key;
                check(row_open[ba_m], "READ/WRITE has open row");
                check($realtime-last_active[ba_m]+0.01 >= 21.0, "tRCD >=21ns");
                check(a_m[10] && a_m[9:8] == 0, "auto precharge and valid8bit column");
                key = {ba_m,row[ba_m],a_m[7:0]};
                accesses = accesses + 1;
                if (!nwe_m) begin
                    check((^dq_m) !== 1'bx, "all32 write data bits driven");
                    check(dq_drive === 32'hzzzzzzzz, "no SDRAM/FPGA DQ bus contention");
                    memory[key] = dq_m; write_commands = write_commands + 1;
                    precharge_start = last_active[ba_m]+45.0;
                    if ($realtime+2*T > precharge_start) precharge_start = $realtime+2*T;
                    if ($realtime+21.0 > precharge_start) precharge_start = $realtime+21.0;
                end else begin
                    check((^memory[key]) !== 1'bx, "test reads initialized word");
                    pending_read_clocks = CL; pending_read_data = memory[key];
                    read_commands = read_commands + 1;
                    precharge_start = last_active[ba_m]+45.0;
                    if ($realtime+T > precharge_start) precharge_start = $realtime+T;
                end
                bank_available[ba_m] = precharge_start+21.0;
                if (last_active[ba_m]+66.0 > bank_available[ba_m]) bank_available[ba_m] = last_active[ba_m]+66.0;
                row_open[ba_m] = 0;
            end
            default: ;
        endcase
        // Check the deadline even if no later REFRESH ever arrives.
        if (mode_set) check($realtime-last_refresh <= 7812.5, "refresh cannot silently stop");
    end

    always @(posedge clk) if (!rst) begin
        if (mem_req_valid && mem_req_ready) backend_requests = backend_requests + 1;
        if (mem_rsp_valid) begin
            backend_responses = backend_responses + 1;
            check(backend_responses <= backend_requests, "no unsolicited backend response");
        end
        if (previous_mem_held) begin
            check(mem_req_valid, "backend valid held under refresh/access backpressure");
            check({mem_req_write,mem_req_addr,mem_req_wdata} === held_fields, "backend request fields stable");
        end
        previous_mem_held <= mem_req_valid && !mem_req_ready;
        held_fields <= {mem_req_write,mem_req_addr,mem_req_wdata};
    end else begin
        previous_mem_held <= 0; backend_requests = 0; backend_responses = 0;
    end

    task coordinated_reset;
        @(negedge clk); rst = 1; req_valid = 0; rsp_ready = 0;
        #0.1;
        check(!mem_req_ready && !mem_rsp_valid, "reset gates backend handshakes immediately");
        repeat(4) @(negedge clk);
        rst = 0;
        wait(!busy); @(negedge clk);
        check(mode_set && initialization_refreshes == 8, "reset repeats complete power-up sequence");
        check(!rsp_valid && !mem_rsp_valid && !faulted, "reset has no stale responses");
    endtask

    task transaction(input bit writing, input logic [20:0] address,
                               input logic [31:0] data, input logic [3:0] mask,
                               input integer response_delay = 0);
        integer timeout, lane;
        logic [31:0] old_value;
        begin
            @(negedge clk); req_valid = 1; req_write = writing; req_addr = address;
            req_wdata = data; req_wstrb = mask; rsp_ready = 0; timeout = 0;
            @(posedge clk);
            while (!req_ready) begin
                @(posedge clk); timeout++;
                if (timeout > 1000) $fatal(1, "front acceptance timeout");
            end
            @(negedge clk); req_valid = 0; timeout = 0;
            while (!rsp_valid) begin
                @(negedge clk); timeout++;
                if (timeout > 1000) $fatal(1, "front response timeout");
            end
            check(!rsp_error && !faulted, "memory operation succeeds");
            if (writing) begin
                old_value = reference_memory[address];
                if (mask == 4'hf) old_value = 0;
                for (lane=0; lane<4; lane++) if (mask[lane]) old_value[lane*8 +: 8] = data[lane*8 +: 8];
                reference_memory[address] = old_value;
                check(rsp_rdata === 0, "write response is zero");
                check(memory[address] === old_value, "packed data matches byte-mask reference");
            end else begin
                old_value = reference_memory[address];
                check(rsp_rdata === old_value, "read full word matches reference");
            end
            old_value = rsp_rdata;
            repeat(response_delay) begin
                @(negedge clk); check(rsp_valid && rsp_rdata === old_value && !req_ready,"front response stable while stalled");
            end
            rsp_ready = 1; @(negedge clk); rsp_ready = 0;
        end
    endtask

    logic [20:0] test_addresses[0:11];
    integer saved_refreshes;
    initial begin
        for(integer bank=0;bank<4;bank++) begin
            bank_seen[bank] = 0; row_open[bank] = 0; bank_available[bank] = 0; last_active[bank] = -1000;
        end
        repeat(5) @(negedge clk); rst = 0;
        check(!mem_req_ready && busy, "controller blocks requests while initializing");
        wait(!busy); @(negedge clk);
        check(mode_set && initialization_refreshes == 8, "initialization completed at pins before ready");
        test_addresses[0]=21'h000000; test_addresses[1]=21'h000001;
        test_addresses[2]=21'h0000ff; test_addresses[3]=21'h000100;
        test_addresses[4]=21'h07ffff; test_addresses[5]=21'h080000;
        test_addresses[6]=21'h0fffff; test_addresses[7]=21'h100000;
        test_addresses[8]=21'h17ffff; test_addresses[9]=21'h180000;
        test_addresses[10]=21'h1fff00; test_addresses[11]=21'h1fffff;
        for(integer i=0;i<12;i++) transaction(1,test_addresses[i],32'ha1b2c3d4 ^ (32'h1020304*i),4'hf,i%4);
        for(integer i=0;i<12;i++) transaction(0,test_addresses[i],0,0);
        begin
            integer count_before_zero;
            count_before_zero = accesses;
            transaction(1,test_addresses[0],32'hffffffff,0);
            check(accesses == count_before_zero, "zero-strobe has no SDRAM command side effects");
        end
        // Distinct data remains distinct throughout all banks, rows and lane0..3.
        for(integer bank=0;bank<4;bank++) begin
            for(integer lane=0;lane<4;lane++)
                transaction(1,test_addresses[bank*3],(32'h71+lane)<<(lane*8),4'b1<<lane);
            transaction(1,test_addresses[bank*3],32'h0000beef,4'h3);
            transaction(1,test_addresses[bank*3],32'hcafe0000,4'hc);
            transaction(1,test_addresses[bank*3],32'h12563478,4'ha);
            transaction(0,test_addresses[bank*3],0,0,5);
        end
        // Sustained request traffic and occasional frontend response stalls
        // cross many mandatory refresh windows without dropped transactions.
        for(integer i=0;i<180;i++) begin
            transaction(1,test_addresses[i%12],32'h89abcdef ^ i,4'hf);
            transaction(1,test_addresses[i%12],32'h76543210+i,4'(1+(i%14)));
            transaction(0,test_addresses[i%12],0,0,i%3);
        end
        for(integer bank=0;bank<4;bank++) check(bank_seen[bank], "all four physical banks reached");
        check(backend_requests == backend_responses, "one response for every accepted backend operation");
        saved_refreshes = runtime_refreshes;
        repeat(FREQ/10000) @(negedge clk); //100us completely idle
        check(runtime_refreshes >= saved_refreshes+12, "idle refresh continues without requests");
        check(read_commands > 100 && write_commands > 100 && refresh_count > 10, "meaningful read/write/refresh exercise");
        // Reset while idle, then while a READ command is in flight. Both
        // services reset together; pending read data must not become a response.
        coordinated_reset();
        transaction(1,21'h1fffff,32'h5a6b7c8d,4'hf);
        @(negedge clk); req_valid=1; req_write=0; req_addr=21'h1fffff;
        @(negedge clk); req_valid=0;
        wait(dut.read_capture != 0);
        coordinated_reset();
        transaction(1,21'h000100,32'h10293847,4'hf);
        transaction(0,21'h000100,0,0);
        // Interrupt before a pending WRITE reaches CAS; never replay it after
        // reset. Memory may retain old data, but the canceled command cannot ACK.
        @(negedge clk); req_valid=1; req_write=1; req_addr=21'h000100;
        req_wdata=32'hffffffff; req_wstrb=4'hf;
        @(negedge clk); req_valid=0;
        wait(mem_req_valid && mem_req_ready); @(posedge clk); #0.1;
        coordinated_reset();
        check(memory[21'h000100] === 32'h10293847, "reset before WRITE CAS has no ghost write");
        transaction(1,21'h080000,32'h8192a3b4,4'hf);
        transaction(0,21'h080000,0,0);
        check(backend_requests == backend_responses, "final reset epoch has balanced requests/responses");
        $display("TB_GBA_SDRAM_PASS FREQ=%0d CL=%0d checks=%0d accesses=%0d refreshes=%0d requests=%0d",FREQ,CL,checks,accesses,runtime_refreshes,backend_requests);
        $finish;
    end
    initial begin #5000000; $fatal(1,"global timeout state=%0d",dut.state); end
endmodule
