`timescale 1ns/1ps

// SD card controller in SPI mode.
//
// Supports SDSC (byte addressed) and SDHC/SDXC (block addressed) cards.
// Initialization runs at clk/(2*SLOW_HALF) (~400 kHz), data transfers at
// clk/(FAST_HALF+FAST_LOW). One 512-byte block per request: CMD17 read streams the
// payload out on rd_data/rd_valid; CMD24 write fetches it through wr_addr /
// wr_data (wr_data must be valid two clocks after wr_addr changes, which a
// synchronous BRAM satisfies).
module sd_spi #(
    parameter int SLOW_HALF = 27,
    parameter int FAST_HALF = 1,
    // Optional asymmetric fast clock. SPI mode 0 samples MISO at the rising
    // edge: preserve LOW time after the card changes data at the falling edge.
    parameter int FAST_LOW = FAST_HALF,
    parameter bit MULTI_READ = 0
) (
    input  wire        clk,
    input  wire        rst,

    output logic       sd_cs_n,
    output logic       sd_sck,
    output logic       sd_mosi,
    input  wire        sd_miso,

    input  wire        init_req,
    input  wire        rd_req,
    input  wire        wr_req,
    input  wire [31:0] lba,

    output logic       ready,       // initialized and idle
    output logic       busy,
    output logic       done,        // one-cycle pulse at the end of a request
    output logic       err,         // valid with done
    output logic [7:0] err_code,
    output logic       sdhc,

    output logic [7:0] rd_data,
    output logic       rd_valid,
    output logic [8:0] wr_addr,
    input  wire  [7:0] wr_data,
    // Pause SCK between burst blocks until the consumer drains its buffer.
    input wire [7:0] rd_blocks,
    input wire rd_next,
    output logic rd_block_done = 0
);
    // -------------------------------------------------------------------
    // Byte engine, SPI mode 0, MSB first.
    // -------------------------------------------------------------------
    logic       fast = 0;
    logic       spi_go = 0;
    logic [7:0] spi_tx = 8'hff;
    logic [7:0] spi_rx;
    logic       spi_done;
    logic       spi_busy = 0;
    logic [7:0] spi_sh;
    logic [2:0] spi_bit;
    logic       spi_high;
    localparam FAST_MAX = FAST_HALF > FAST_LOW ? FAST_HALF : FAST_LOW;
    localparam DIV_MAX = SLOW_HALF > FAST_MAX ? SLOW_HALF : FAST_MAX;
    localparam DIV_BITS = $clog2(DIV_MAX) > 0 ? $clog2(DIV_MAX) : 1;
    logic [DIV_BITS-1:0] spi_div;

    wire [DIV_BITS-1:0] half = fast ? DIV_BITS'(FAST_HALF - 1) : DIV_BITS'(SLOW_HALF - 1);
    wire [DIV_BITS-1:0] low_half = fast ? DIV_BITS'(FAST_LOW - 1) : DIV_BITS'(SLOW_HALF - 1);

    always_ff @(posedge clk) begin
        spi_done <= 0;
        if (rst) begin
            spi_busy <= 0;
            sd_sck <= 0;
            sd_mosi <= 1;
        end else if (!spi_busy) begin
            if (spi_go) begin
                spi_busy <= 1;
                spi_sh <= spi_tx;
                sd_mosi <= spi_tx[7];
                spi_bit <= 3'd7;
                spi_high <= 0;
                spi_div <= low_half;
            end
        end else if (spi_div != 0) begin
            spi_div <= spi_div - 1'b1;
        end else begin
            if (!spi_high) begin
                spi_div <= half;
                sd_sck <= 1;
                spi_high <= 1;
                spi_sh <= {spi_sh[6:0], sd_miso};
            end else begin
                spi_div <= low_half;
                sd_sck <= 0;
                spi_high <= 0;
                if (spi_bit == 0) begin
                    spi_busy <= 0;
                    spi_done <= 1;
                    sd_mosi <= 1;
                end else begin
                    spi_bit <= spi_bit - 1'b1;
                    sd_mosi <= spi_sh[7];
                end
            end
        end
    end
    assign spi_rx = spi_sh;

    // -------------------------------------------------------------------
    // Command layer.
    // -------------------------------------------------------------------
    typedef enum logic [5:0] {
        S_IDLE, S_PWR, S_CMD0, S_CMD0_R, S_CMD8, S_CMD8_R, S_CMD8_R7,
        S_CMD55, S_CMD55_R, S_ACMD41, S_ACMD41_R, S_CMD58, S_CMD58_R,
        S_CMD58_OCR, S_CMD16, S_CMD16_R, S_INIT_OK,
        S_RD_CMD, S_RD_R1, S_RD_TOKEN, S_RD_DATA, S_RD_CRC,
        S_WR_CMD, S_WR_R1, S_WR_GAP, S_WR_TOKEN, S_WR_DATA, S_WR_CRC,
        S_WR_RESP, S_WR_BUSY,
        S_RELEASE, S_FINISH, S_FAIL,
        // command sender
        S_TX_PRE, S_TX_BYTES, S_TX_RESP,
        S_RD_HOLD, S_STOP_CMD, S_STOP_STUFF, S_STOP_R1, S_STOP_BUSY
    } state_t;
    state_t state = S_IDLE, ret_state = S_IDLE;

    logic        in_flight = 0;     // current state already issued a byte
    logic [47:0] cmd_frame;
    logic [2:0]  cmd_idx;
    logic [3:0]  resp_tries;
    logic [7:0]  r1;
    logic [19:0] wait_cnt;
    logic [12:0] retry_cnt;
    logic [9:0]  byte_cnt;
    logic        sd_v2;
    logic [31:0] ocr;
    logic [31:0] lba_q;
    logic        op_init, op_read;
    logic [1:0]  wr_wait;
    logic [7:0]  fail_code;
    logic multi = 0, stopping = 0;
    logic [7:0] blocks_left = 0;

    wire [31:0] block_arg = sdhc ? lba_q : {lba_q[22:0], 9'd0};

    always_ff @(posedge clk) begin
        spi_go <= 0;
        done <= 0;
        rd_valid <= 0;
        rd_block_done <= 0;
        if (rst) begin
            state <= S_IDLE;
            in_flight <= 0;
            ready <= 0;
            busy <= 0;
            err <= 0;
            err_code <= 0;
            sdhc <= 0;
            fast <= 0;
            multi <= 0; stopping <= 0;
            sd_cs_n <= 1;
        end else begin
            case (state)
                S_IDLE: begin
                    in_flight <= 0;
                    busy <= 0;
                    if (init_req) begin
                        busy <= 1;
                        ready <= 0;
                        op_init <= 1;
                        fast <= 0;
                        sd_cs_n <= 1;
                        byte_cnt <= 0;
                        retry_cnt <= 0;
                        state <= S_PWR;
                    end else if (!ready && (rd_req || wr_req)) begin
                        busy <= 1;
                        fail_code <= 8'h01;
                        op_init <= 0;
                        state <= S_FAIL;
                    end else if (ready && (rd_req || wr_req)) begin
                        busy <= 1;
                        op_init <= 0;
                        op_read <= rd_req;
                        lba_q <= lba;
                        multi <= MULTI_READ && rd_req && rd_blocks > 1;
                        blocks_left <= MULTI_READ && rd_blocks > 1 ? rd_blocks : 1;
                        stopping <= 0;
                        state <= rd_req ? S_RD_CMD : S_WR_CMD;
                    end
                end

                // >= 74 clocks with CS high.
                S_PWR: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= byte_cnt + 1'b1;
                        if (byte_cnt == 15) state <= S_CMD0;
                    end
                end

                S_CMD0: begin cmd_frame <= {2'b01, 6'd0, 32'd0, 8'h95}; ret_state <= S_CMD0_R; state <= S_TX_PRE; end
                S_CMD0_R: begin
                    sd_cs_n <= 1;
                    if (r1 == 8'h01) state <= S_CMD8;
                    else if (retry_cnt == 31) begin fail_code <= 8'h10; state <= S_FAIL; end
                    else begin retry_cnt <= retry_cnt + 1'b1; state <= S_CMD0; end
                end

                S_CMD8: begin cmd_frame <= {2'b01, 6'd8, 32'h0000_01aa, 8'h87}; ret_state <= S_CMD8_R; state <= S_TX_PRE; end
                S_CMD8_R: begin
                    retry_cnt <= 0;
                    byte_cnt <= 0;
                    if (r1 == 8'h01) state <= S_CMD8_R7;
                    else if (r1[2]) begin sd_v2 <= 0; sd_cs_n <= 1; state <= S_CMD55; end
                    else begin fail_code <= 8'h11; state <= S_FAIL; end
                end
                S_CMD8_R7: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= byte_cnt + 1'b1;
                        if (byte_cnt == 3) begin
                            sd_cs_n <= 1;
                            if (spi_rx == 8'haa) begin sd_v2 <= 1; state <= S_CMD55; end
                            else begin fail_code <= 8'h12; state <= S_FAIL; end
                        end
                    end
                end

                S_CMD55: begin cmd_frame <= {2'b01, 6'd55, 32'd0, 8'hff}; ret_state <= S_CMD55_R; state <= S_TX_PRE; end
                S_CMD55_R: begin
                    if (r1[7:1] == 0) state <= S_ACMD41;
                    else begin fail_code <= 8'h13; state <= S_FAIL; end
                end
                S_ACMD41: begin cmd_frame <= {2'b01, 6'd41, sd_v2 ? 32'h4000_0000 : 32'd0, 8'hff}; ret_state <= S_ACMD41_R; state <= S_TX_PRE; end
                S_ACMD41_R: begin
                    sd_cs_n <= 1;
                    if (r1 == 8'h00) state <= sd_v2 ? S_CMD58 : S_CMD16;
                    else if (r1 != 8'h01 || retry_cnt == 13'd6000) begin
                        fail_code <= 8'h14; state <= S_FAIL;
                    end else begin
                        retry_cnt <= retry_cnt + 1'b1;
                        state <= S_CMD55;
                    end
                end

                S_CMD58: begin cmd_frame <= {2'b01, 6'd58, 32'd0, 8'hff}; ret_state <= S_CMD58_R; state <= S_TX_PRE; end
                S_CMD58_R: begin
                    byte_cnt <= 0;
                    if (r1 == 8'h00) state <= S_CMD58_OCR;
                    else begin fail_code <= 8'h15; state <= S_FAIL; end
                end
                S_CMD58_OCR: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        ocr <= {ocr[23:0], spi_rx};
                        byte_cnt <= byte_cnt + 1'b1;
                        if (byte_cnt == 3) begin
                            sd_cs_n <= 1;
                            sdhc <= ocr[22];   // OCR bit 30 (CCS), first byte bit 6
                            state <= ocr[22] ? S_INIT_OK : S_CMD16;
                        end
                    end
                end

                S_CMD16: begin sdhc <= 0; begin cmd_frame <= {2'b01, 6'd16, 32'd512, 8'hff}; ret_state <= S_CMD16_R; state <= S_TX_PRE; end end
                S_CMD16_R: begin
                    if (r1 == 8'h00) state <= S_INIT_OK;
                    else begin fail_code <= 8'h16; state <= S_FAIL; end
                end
                S_INIT_OK: begin
                    fast <= 1;
                    ready <= 1;
                    state <= S_RELEASE;
                end

                // ------------------------------- read
                S_RD_CMD: begin cmd_frame <= {2'b01, (multi ? 6'd18 : 6'd17), block_arg, 8'hff}; ret_state <= S_RD_R1; state <= S_TX_PRE; end
                S_RD_R1: begin
                    wait_cnt <= 0;
                    if (r1 == 8'h00) state <= S_RD_TOKEN;
                    else begin fail_code <= 8'h20; state <= S_FAIL; end
                end
                S_RD_TOKEN: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        wait_cnt <= wait_cnt + 1'b1;
                        byte_cnt <= 0;
                        if (spi_rx == 8'hfe) state <= S_RD_DATA;
                        else if (spi_rx != 8'hff) begin fail_code <= 8'h21; state <= S_FAIL; end
                        else if (&wait_cnt[16:0]) begin fail_code <= 8'h22; state <= S_FAIL; end
                    end
                end
                S_RD_DATA: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        rd_data <= spi_rx;
                        rd_valid <= 1;
                        byte_cnt <= byte_cnt + 1'b1;
                        if (byte_cnt == 511) begin byte_cnt <= 0; state <= S_RD_CRC; end
                    end
                end
                S_RD_CRC: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= byte_cnt + 1'b1;
                        if (byte_cnt == 1) begin
                            rd_block_done <= 1;
                            if (!multi) state <= S_RELEASE;
                            else if (blocks_left == 1) state <= S_STOP_CMD;
                            else begin blocks_left <= blocks_left - 1'b1; state <= S_RD_HOLD; end
                        end
                    end
                end
                S_RD_HOLD: if (rd_next) begin wait_cnt <= 0; state <= S_RD_TOKEN; end
                // CMD12 has a stuff byte before R1 and no leading 0xff.
                S_STOP_CMD: begin
                    cmd_frame <= {2'b01, 6'd12, 32'd0, 8'hff};
                    cmd_idx <= 0; stopping <= 1; ret_state <= S_STOP_R1;
                    state <= S_TX_BYTES;
                end
                S_STOP_STUFF: begin
                    if (!in_flight) begin spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1; end
                    else if (spi_done) begin in_flight <= 0; resp_tries <= 0; state <= S_TX_RESP; end
                end
                S_STOP_R1: begin
                    if (r1 != 0) begin fail_code <= 8'h23; state <= S_FAIL; end
                    else begin wait_cnt <= 0; state <= S_STOP_BUSY; end
                end
                S_STOP_BUSY: begin
                    if (!in_flight) begin spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1; end
                    else if (spi_done) begin
                        in_flight <= 0; wait_cnt <= wait_cnt + 1'b1;
                        if (spi_rx == 8'hff) begin multi <= 0; state <= S_RELEASE; end
                        else if (&wait_cnt) begin fail_code <= 8'h24; state <= S_FAIL; end
                    end
                end

                // ------------------------------- write
                S_WR_CMD: begin cmd_frame <= {2'b01, 6'd24, block_arg, 8'hff}; ret_state <= S_WR_R1; state <= S_TX_PRE; end
                S_WR_R1: begin
                    if (r1 == 8'h00) state <= S_WR_GAP;
                    else begin fail_code <= 8'h30; state <= S_FAIL; end
                end
                S_WR_GAP, S_WR_TOKEN: begin
                    if (!in_flight) begin
                        spi_tx <= state == S_WR_TOKEN ? 8'hfe : 8'hff;
                        spi_go <= 1; in_flight <= 1;
                        wr_addr <= 0;
                        wr_wait <= 2;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= 0;
                        state <= state == S_WR_GAP ? S_WR_TOKEN : S_WR_DATA;
                    end
                end
                S_WR_DATA: begin
                    if (wr_wait != 0) begin
                        wr_wait <= wr_wait - 1'b1;
                    end else if (!in_flight) begin
                        spi_tx <= wr_data; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= byte_cnt + 1'b1;
                        wr_addr <= wr_addr + 1'b1;
                        wr_wait <= 2;
                        if (byte_cnt == 511) begin byte_cnt <= 0; state <= S_WR_CRC; end
                    end
                end
                S_WR_CRC: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        byte_cnt <= byte_cnt + 1'b1;
                        wait_cnt <= 0;
                        if (byte_cnt == 1) state <= S_WR_RESP;
                    end
                end
                S_WR_RESP: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        wait_cnt <= wait_cnt + 1'b1;
                        if (spi_rx[4:0] == 5'b00101) begin wait_cnt <= 0; state <= S_WR_BUSY; end
                        else if (spi_rx != 8'hff || wait_cnt == 16) begin
                            fail_code <= 8'h31; state <= S_FAIL;
                        end
                    end
                end
                S_WR_BUSY: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        wait_cnt <= wait_cnt + 1'b1;
                        if (spi_rx == 8'hff) state <= S_RELEASE;
                        else if (&wait_cnt) begin fail_code <= 8'h32; state <= S_FAIL; end
                    end
                end

                // ------------------------------- common
                S_FAIL: begin
                    err_code <= fail_code;
                    if (op_init) ready <= 0;
                    sd_cs_n <= 1;
                    err <= 1;
                    done <= 1;
                    state <= S_FINISH;
                end
                S_RELEASE: begin
                    sd_cs_n <= 1;
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        err <= 0;
                        err_code <= 0;
                        done <= 1;
                        state <= S_FINISH;
                    end
                end
                S_FINISH: begin
                    busy <= 0;
                    state <= S_IDLE;
                end

                // Command sender: 0xff, 6 command bytes, then poll R1.
                S_TX_PRE: begin
                    sd_cs_n <= 0;
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        cmd_idx <= 0;
                        state <= S_TX_BYTES;
                    end
                end
                S_TX_BYTES: begin
                    if (!in_flight) begin
                        spi_tx <= cmd_frame[47:40]; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        cmd_frame <= {cmd_frame[39:0], 8'hff};
                        cmd_idx <= cmd_idx + 1'b1;
                        resp_tries <= 0;
                        if (cmd_idx == 5) state <= stopping ? S_STOP_STUFF : S_TX_RESP;
                    end
                end
                S_TX_RESP: begin
                    if (!in_flight) begin
                        spi_tx <= 8'hff; spi_go <= 1; in_flight <= 1;
                    end else if (spi_done) begin
                        in_flight <= 0;
                        resp_tries <= resp_tries + 1'b1;
                        if (!spi_rx[7] || resp_tries == 9) begin
                            r1 <= spi_rx;
                            state <= ret_state;
                        end
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
