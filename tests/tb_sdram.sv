`timescale 1ns/1ps

// sdram_k9 against a behavioural SDR SDRAM (CL2/BL1, auto precharge only).
// Checks command spacing (tRCD, tRC, tRAS), byte replication, the address fold
// and that CPU/PPU reads return the right data before the NES samples them.
module tb_sdram;
    localparam real T = 11.636;
    logic fclk = 0;
    always #(T / 2) fclk = ~fclk;
    logic sdpin;
    // Pin clock at 270 deg plus the same output delay as the command pins.
    localparam real T_OUT = 3.5, T_IN = 1.5;
    always @(fclk) sdpin <= #(T * 0.75 + T_OUT) fclk;

    // NES clock = fclk / 4, rising together with fclk
    logic clk = 0;
    int div = 0;
    always @(posedge fclk) begin
        div <= (div + 1) % 4;
        if (div == 1) clk <= 1;
        if (div == 3) clk <= 0;
    end

    logic resetn = 0;
    logic clkref = 0;
    always @(posedge clk) clkref <= ~clkref;

    wire [31:0] dq;
    wire [10:0] a;
    wire [1:0] ba;
    wire nras, ncas, nwe;
    logic [21:0] addrA = 0, addrB = 0;
    logic weA = 0, oeA = 0, weB = 0, oeB = 0;
    logic [7:0] dinA = 0, dinB = 0;
    wire [7:0] doutA, doutB;
    wire busy;

    sdram_k9 #(.CL(2)) dut (
        .clk(fclk), .resetn, .clkref, .busy,
        .SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba),
        .SDRAM_nRAS(nras), .SDRAM_nCAS(ncas), .SDRAM_nWE(nwe),
        .addrA, .weA, .dinA, .oeA, .doutA,
        .addrB, .weB, .dinB, .oeB, .doutB
    );

    // ---------------- SDRAM model
    logic [31:0] mem [int];
    logic [10:0] open_row [0:3];
    bit row_open [0:3];
    real t_act [0:3];
    real t_last_act = -1000;
    int errors = 0;
    logic [31:0] dq_drive = 'z;
    assign #(T_IN) dq = dq_drive;
    // what the SDRAM sees, after the FPGA output delay
    wire [31:0] dq_m;
    wire [10:0] a_m;
    wire [1:0]  ba_m;
    wire nras_m, ncas_m, nwe_m;
    assign #(T_OUT) dq_m = dq;
    assign #(T_OUT) a_m = a;
    assign #(T_OUT) ba_m = ba;
    assign #(T_OUT) {nras_m, ncas_m, nwe_m} = {nras, ncas, nwe};
    logic mode_set = 0;
    int refreshes = 0;

    task automatic err(input string s);
        errors++;
        $display("FAIL @%0t: %s", $time, s);
    endtask

    // CL2: data tAC (5.4 ns) after the first edge following READ, held tOH.
    task automatic drive_read(input logic [31:0] v);
        fork
            begin
                @(posedge sdpin); #5.4 dq_drive = v;
                @(posedge sdpin); #2.5 dq_drive = 'z;
            end
        join_none
    endtask

    always @(posedge sdpin) begin
        case ({nras_m, ncas_m, nwe_m})
            3'b011: begin   // ACTIVE
                if (row_open[ba_m]) err("ACTIVE to a bank with an open row");
                if ($realtime - t_last_act < 60.0) err($sformatf("tRC violated: %0.1f ns", $realtime - t_last_act));
                row_open[ba_m] = 1;
                open_row[ba_m] = a_m;
                t_act[ba_m] = $realtime;
                t_last_act = $realtime;
            end
            3'b101, 3'b100: begin   // READ / WRITE
                int key;
                if (!row_open[ba_m]) err("READ/WRITE without ACTIVE");
                if ($realtime - t_act[ba_m] < 18.0) err($sformatf("tRCD violated: %0.1f ns", $realtime - t_act[ba_m]));
                if (!a_m[10]) err("no auto precharge");
                key = {ba_m, open_row[ba_m], a_m[7:0]};
                if (nwe_m == 1'b0) begin
                    if (dq_m[7:0] !== dq_m[15:8] || dq_m[7:0] !== dq_m[31:24]) err("write data not replicated");
                    mem[key] = dq_m;
                end else begin
                    drive_read(mem.exists(key) ? mem[key] : 32'hx);
                end
                // auto precharge after tRAS from ACTIVE
                if ($realtime - t_act[ba_m] < 42.0 - 11.7) err($sformatf("tRAS too short: %0.1f ns", $realtime - t_act[ba_m]));
                row_open[ba_m] = 0;
            end
            3'b001: begin
                refreshes++;
                if ($realtime - t_last_act < 60.0) err("REFRESH within tRC of ACTIVE");
                t_last_act = $realtime;
            end
            3'b000: mode_set = (a_m[6:4] == 3'd2 && a_m[2:0] == 3'd0);
            default: ;
        endcase
    end

    // The multicycle constraint in k9nes.xdc relies on c0 being executed three
    // (or seven) SDRAM clocks after a NES clock edge.
    int since_clk = 0;
    int c0_seen = 0;
    always @(posedge fclk) begin
        since_clk = (div == 1) ? 0 : since_clk + 1;   // clk rises at this edge when div==1
        if (resetn && dut.init_done && dut.cycle[0]) begin
            c0_seen++;
            if (since_clk != 3) err($sformatf("c0 %0d fclk after a NES clock edge", since_clk));
        end
    end

    // ---------------- NES-like requesters
    // CPU: one access per 12 NES clocks; PPU: one read per 8 NES clocks,
    // both issued at clkref==1 and held, data sampled 3 NES clocks later.
    logic [7:0] ref_mem [int];
    int checks = 0;

    task automatic cpu_write(input [21:0] adr, input [7:0] d);
        @(posedge clk iff clkref == 0);   // clkref becomes 1 at this edge
        addrB <= adr; dinB <= d; weB <= 1;
        repeat (6) @(posedge clk);
        weB <= 0;
        repeat (6) @(posedge clk);
        ref_mem[adr] = d;
    endtask

    task automatic cpu_read(input [21:0] adr);
        @(posedge clk iff clkref == 0);
        addrB <= adr; oeB <= 1;
        repeat (3) @(posedge clk);
        #0.1;
        checks++;
        if (doutB !== ref_mem[adr]) err($sformatf("CPU read %06x: got %02x want %02x", adr, doutB, ref_mem[adr]));
        repeat (3) @(posedge clk);
        oeB <= 0;
        repeat (6) @(posedge clk);
    endtask

    bit ppu_run = 0;
    int ppu_checks = 0;
    initial begin
        wait (ppu_run);
        forever begin
            logic [21:0] adr;
            adr = 22'h200000 | ($urandom % 256);
            @(posedge clk iff clkref == 0);
            addrA <= adr; oeA <= 1;
            repeat (5) @(posedge clk);      // may lose the slot to the CPU once
            #0.1;
            if (ref_mem.exists(adr)) begin
                ppu_checks++;
                if (doutA !== ref_mem[adr]) err($sformatf("PPU read %06x: got %02x want %02x", adr, doutA, ref_mem[adr]));
            end
            repeat (1) @(posedge clk);
            oeA <= 0;
            repeat (4) @(posedge clk);
        end
    end

    initial begin
        repeat (10) @(posedge fclk);
        resetn = 1;
        wait (!busy);
        if (!mode_set) err("mode register not set to CL2/BL1");
        // CHR data the PPU will read
        for (int i = 0; i < 256; i++) cpu_write(22'h200000 | i, 8'(i * 13 + 1));
        for (int i = 0; i < 256; i++)
        ppu_run = 1;
        // CPU traffic across all folded regions while the PPU runs
        for (int i = 0; i < 300; i++) begin
            logic [21:0] adr;
            logic [20:0] w;
            w = 21'($urandom);
            if (w[20:19] != 2'b11) adr = {w[20:19], 1'b0, w[18:0]};
            else if (w[18]) adr = {4'b1111, w[17:0]};
            else adr = {2'b11, w[17], 2'b00, w[16:0]};
            if (adr[21:20] == 2'b10 && adr[18:8] == 0) adr[8] = 1;   // keep PPU area intact
            cpu_write(adr, 8'($urandom));
            cpu_read(adr);
        end
        // NESTang's CIRAM (0x30_0000), work RAM (0x38_0000), PRG RAM
        // (0x3C_0000) and CHR RAM (0x3F_8000) must not alias each other.
        cpu_write(22'h300123, 8'h11);
        cpu_write(22'h380123, 8'h22);
        cpu_write(22'h3c0123, 8'h33);
        cpu_write(22'h3f8123, 8'h44);
        cpu_read(22'h300123);
        cpu_read(22'h380123);
        cpu_read(22'h3c0123);
        cpu_read(22'h3f8123);
        // a[19] is folded away below 0x30_0000: 0x08_0000 aliases 0x00_0000
        cpu_write(22'h000123, 8'h5a);
        ref_mem[22'h080123] = 8'h5a;
        cpu_read(22'h080123);
        repeat (2000) @(posedge clk);
        $display("tb_sdram: %0d CPU checks, %0d PPU checks, %0d refreshes, %0d errors",
                 checks, ppu_checks, refreshes, errors);
        $display("c0 alignment checked %0d times", c0_seen);
        if (errors == 0 && refreshes > 10 && ppu_checks > 100) $display("TB_SDRAM_PASS");
        $finish;
    end
endmodule
