`timescale 1ns/1ps
// BL1/CL2 data/timing model shared with the packed SDRAM regression.
// No vendor/electrical qualification is implied.
module gba_perf_sdram_model #(parameter integer FREQ=66666667)(input clk,rst,inout wire [31:0] dq,
 input [10:0]a,input [1:0]ba,input nras,ncas,nwe);
 localparam real T=1.0e9/FREQ,T_OUT=3.5,T_IN=1.5;
 localparam integer CL=2;
 logic pin_clk; always @(clk)pin_clk <= #(T*0.75+T_OUT) clk;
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

    initial for(integer i=0;i<2097152;i++) memory[i]=0;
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

endmodule
