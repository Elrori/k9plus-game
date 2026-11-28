`timescale 1ns/1ps

// Experimental K9+ M12L64322A backend: 2M x 32-bit, all 8 MiB addressable.
// One whole-word request outstanding; rsp_valid is a one-cycle response/ACK.
// There are no DQM pins and no lane replication. Put gba_masked_memory in front
// when byte/halfword strobes are needed. No other master may bypass that RMW
// adapter if atomic masked writes are required.
//
// clk is the SDRAM controller clock, not the GBA clock. The separate SDRAM CLK
// pin must use the board's phase-shifted clock (nominal 270 degrees), as in
// sdram_k9. Command/address/output data and input data use IOB registers.
// Capture latency includes that phase and the registered input pipeline. This
// experimental 50-85 MHz implementation still requires pin-phase/BIST testing
// and real input/output timing constraints before board qualification.
//
// Conservative slow-bin timings: tRCD/tRP >=21ns, tRAS>=45ns, tRC>=66ns,
// tRFC>=70ns, tWR>=max(21ns,2 clocks), tMRD>=3 clocks. BL1, CL2 or CL3,
// sequential burst, programmed-length writes; every access auto-precharges.
// Defaults cover the M12L64322A -7 timing table conservatively. Reference:
// ESMT M12L64322A(2U), AC operating conditions / auto-precharge descriptions.
// Refresh is scheduled <=7us nominal; an admission guard reserves a complete
// worst-case operation before that deadline, even under continuous traffic.
// The specified refresh interval is 15.6us; each command advances its counter.
// We use <7.8125us as an extra margin, but this is not a temperature rating.
//
// busy means initialization only; use req_ready for normal backpressure.
// rst discards in-flight requests/responses; memory contents become unspecified.
// Command pins remain synchronous registered outputs. Coordinated
// reset with the requester/RMW adapter is required. No pin-level ECC exists:
// rsp_error stays zero; electrical/data errors must be found by external BIST.
module sdram_gba_packed #(
    parameter integer FREQ = 66_666_667,
    parameter integer CL = 2
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        req_valid,
    output wire        req_ready,
    input  wire        req_write,
    input  wire [20:0] req_addr, // word index: {bank[1:0],row[10:0],column[7:0]}
    input  wire [31:0] req_wdata,
    output wire        rsp_valid,
    output logic [31:0] rsp_rdata,
    output wire        rsp_error,
    output wire        busy,
    output logic [31:0] refresh_count,
    inout  wire [31:0] SDRAM_DQ,
    output wire [10:0] SDRAM_A,
    output wire [1:0]  SDRAM_BA,
    output wire        SDRAM_nRAS,
    output wire        SDRAM_nCAS,
    output wire        SDRAM_nWE
);
    function automatic integer clocks_for_ns(input integer ns);
        clocks_for_ns = (64'(FREQ) * ns + 999_999_999) / 1_000_000_000;
    endfunction
    function automatic integer max2(input integer a, input integer b);
        max2 = a > b ? a : b;
    endfunction
    localparam integer INIT_CYCLES = clocks_for_ns(210_000);
    localparam integer TRCD = max2(2, clocks_for_ns(21));
    localparam integer TRP = max2(2, clocks_for_ns(21));
    localparam integer TRAS = max2(3, clocks_for_ns(45));
    localparam integer TRC = clocks_for_ns(66);
    localparam integer TRFC = max2(5, clocks_for_ns(70));
    localparam integer TWR = max2(2, clocks_for_ns(21));
    // Deliberately conservative recovery from CAS, not from ACTIVE: covers
    // tRAS before AP, tWR, tRP, tRC, and registered read-data capture.
    localparam integer POST_CYCLES = max2(max2(TRAS + TRP, TWR + TRP), max2(TRC, CL + 3)) + 1;
    localparam integer MAX_OPERATION = TRCD + POST_CYCLES + 3;
    localparam integer REFRESH_INTERVAL = (64'(FREQ) * 7_000) / 1_000_000_000;
    localparam integer REFRESH_TRIGGER = REFRESH_INTERVAL - MAX_OPERATION;
    localparam logic [2:0] CMD_NOP = 3'b111, CMD_ACTIVE = 3'b011,
        CMD_READ = 3'b101, CMD_WRITE = 3'b100, CMD_PRECHARGE = 3'b010,
        CMD_REFRESH = 3'b001, CMD_MRS = 3'b000;
    localparam logic [10:0] MODE_REG = {4'b0000, 3'(CL), 1'b0, 3'b000};

    initial begin
        if (FREQ < 50_000_000 || FREQ > 85_000_000 || (CL != 2 && CL != 3))
            $error("sdram_gba_packed supports 50-85MHz and CL2/CL3 only");
        if (REFRESH_TRIGGER <= 0) $error("refresh admission guard invalid");
    end

    (* IOB = "TRUE" *) logic [2:0] cmd_q = CMD_NOP;
    (* IOB = "TRUE" *) logic [10:0] a_q = 0;
    (* IOB = "TRUE" *) logic [1:0] ba_q = 0;
    // Data and tri-state FFs share IOB control resources. Both run every
    // clock without a fabric-driven SR/CE pin. Keep the reset/idle-to-high
    // behavior on the T-register D input, not an extracted synchronous set;
    // otherwise Vivado can infer incompatible I/T reset signals (AVAL-250).
    (* IOB = "TRUE", EXTRACT_RESET = "NO", EXTRACT_ENABLE = "NO" *) logic [31:0] dq_out_q = 0;
    (* IOB = "TRUE", EXTRACT_RESET = "NO", EXTRACT_ENABLE = "NO" *) logic [31:0] dq_oe_n_q = '1;
    (* IOB = "TRUE" *) logic [31:0] dq_in_q;
    assign {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = cmd_q;
    assign SDRAM_A = a_q;
    assign SDRAM_BA = ba_q;
    for (genvar lane = 0; lane < 32; lane = lane + 1) begin : g_dq
        assign SDRAM_DQ[lane] = dq_oe_n_q[lane] ? 1'bz : dq_out_q[lane];
    end
    always_ff @(posedge clk) dq_in_q <= SDRAM_DQ;

    typedef enum logic [3:0] {
        INIT_HOLD, INIT_PRE, INIT_REFRESH, INIT_MODE,
        IDLE, ACTIVE_WAIT, ACCESS_WAIT, REFRESH_WAIT
    } state_t;
    state_t state = INIT_HOLD;
    logic initialized = 0;
    logic [31:0] wait_count = 0;
    logic [31:0] refresh_age = 0;
    logic [3:0] init_refreshes = 0;
    logic write_q;
    logic [20:0] address_q;
    logic [31:0] data_q;
    logic [3:0] read_capture = 0;
    logic [31:0] read_result;
    logic rsp_valid_q = 0;
    wire refresh_due = refresh_age >= REFRESH_TRIGGER;
    wire dq_write_cycle = !rst && state == ACTIVE_WAIT && wait_count == 0 && write_q;

    always_ff @(posedge clk) begin
        dq_out_q <= data_q;
        dq_oe_n_q <= {32{!dq_write_cycle}};
    end

    assign busy = !initialized;
    assign req_ready = !rst && initialized && state == IDLE && !refresh_due;
    assign rsp_valid = !rst && rsp_valid_q;
    assign rsp_error = 1'b0;

    always_ff @(posedge clk) begin
        cmd_q <= CMD_NOP;
        rsp_valid_q <= 0;
        if (rst) begin
            state <= INIT_HOLD; initialized <= 0; wait_count <= 0;
            refresh_age <= 0; init_refreshes <= 0; refresh_count <= 0;
            read_capture <= 0; rsp_rdata <= 0;
            write_q <= 0; address_q <= 0; data_q <= 0; read_result <= 0;
        end else begin
            if (initialized) refresh_age <= refresh_age + 1'b1;
            if (read_capture != 0) begin
                read_capture <= read_capture - 1'b1;
                if (read_capture == 1) read_result <= dq_in_q;
            end
            case (state)
                INIT_HOLD: begin
                    if (wait_count == INIT_CYCLES - 1) begin
                        cmd_q <= CMD_PRECHARGE; a_q <= 11'h400; ba_q <= 0;
                        wait_count <= TRP - 1; state <= INIT_PRE;
                    end else wait_count <= wait_count + 1'b1;
                end
                INIT_PRE: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else begin
                    cmd_q <= CMD_REFRESH; init_refreshes <= 1;
                    wait_count <= TRFC - 1; state <= INIT_REFRESH;
                end
                INIT_REFRESH: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else if (init_refreshes < 8) begin
                    cmd_q <= CMD_REFRESH; init_refreshes <= init_refreshes + 1'b1;
                    wait_count <= TRFC - 1;
                end else begin
                    cmd_q <= CMD_MRS; a_q <= MODE_REG; ba_q <= 0;
                    wait_count <= 2; state <= INIT_MODE;
                end
                INIT_MODE: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else begin
                    initialized <= 1; refresh_age <= 0; state <= IDLE;
                end
                IDLE: begin
                    if (refresh_due) begin
                        cmd_q <= CMD_REFRESH; refresh_age <= 0;
                        refresh_count <= refresh_count + 1'b1;
                        wait_count <= TRFC - 1; state <= REFRESH_WAIT;
                    end else if (req_valid && req_ready) begin
                        write_q <= req_write; address_q <= req_addr; data_q <= req_wdata;
                        cmd_q <= CMD_ACTIVE; ba_q <= req_addr[20:19]; a_q <= req_addr[18:8];
                        wait_count <= TRCD - 1; state <= ACTIVE_WAIT;
                    end
                end
                ACTIVE_WAIT: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else begin
                    cmd_q <= write_q ? CMD_WRITE : CMD_READ;
                    ba_q <= address_q[20:19]; a_q <= {3'b100, address_q[7:0]};
                    if (!write_q) read_capture <= CL + 3;
                    wait_count <= POST_CYCLES - 1; state <= ACCESS_WAIT;
                end
                ACCESS_WAIT: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else begin
                    rsp_valid_q <= 1; rsp_rdata <= write_q ? 32'd0 : read_result;
                    state <= IDLE;
                end
                REFRESH_WAIT: if (wait_count != 0) wait_count <= wait_count - 1'b1;
                else state <= IDLE;
                default: begin state <= INIT_HOLD; initialized <= 0; wait_count <= 0; end
            endcase
        end
    end
endmodule
