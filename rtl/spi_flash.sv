`timescale 1ns/1ps

// SPI flash (MX25L12845G, 24-bit addresses) in x1 mode.  CCLK is driven
// through STARTUPE2; WP#/HOLD# (D2/D3) are held high.
// Operations (one at a time, start with op_go):
//   OP_ID      read JEDEC id (3 bytes) + status register -> info
//   OP_READ    read rd_len bytes from addr, streamed on rd_data/rd_valid
//   OP_ERASE   64 KB block erase at addr, waits until done
//   OP_PROG    page program 256 bytes from wr_data (wr_idx = byte index,
//              data must be valid 2 clocks after wr_idx changes), waits
//   OP_UNPROT  write status register = 0 (clear block protection)
module spi_flash (
    input  wire        clk,
    input  wire        rst,
    output logic       flash_cs_n,
    output logic       flash_mosi,
    input  wire        flash_miso,
    output wire        flash_wp_n,
    output wire        flash_hold_n,

    input  wire        op_go,
    input  wire [2:0]  op,
    input  wire [23:0] addr,
    input  wire [9:0]  rd_len,
    output logic       busy,
    output logic       done,
    output logic [31:0] info,
    output logic [7:0] rd_data,
    output logic       rd_valid,
    output logic [7:0] wr_idx,
    input  wire  [7:0] wr_data
);
    localparam logic [2:0] OP_ID = 0, OP_READ = 1, OP_ERASE = 2, OP_PROG = 3, OP_UNPROT = 4;
    assign flash_wp_n = 1'b1;
    assign flash_hold_n = 1'b1;

    logic sck = 0;
    STARTUPE2 #(.PROG_USR("FALSE"), .SIM_CCLK_FREQ(0.0)) startup (
        .CFGCLK(), .CFGMCLK(), .EOS(), .PREQ(), .CLK(1'b0), .GSR(1'b0), .GTS(1'b0),
        .KEYCLEARB(1'b1), .PACK(1'b0), .USRCCLKO(sck), .USRCCLKTS(1'b0),
        .USRDONEO(1'b1), .USRDONETS(1'b1)
    );

    // byte engine, SPI mode 0, clk/2
    logic       x_go = 0, x_busy = 0, x_done;
    logic [7:0] x_tx, x_sh;
    logic [3:0] x_bit;
    always_ff @(posedge clk) begin
        x_done <= 0;
        if (rst) begin
            x_busy <= 0; sck <= 0;
        end else if (!x_busy) begin
            if (x_go) begin
                x_busy <= 1; x_sh <= x_tx; flash_mosi <= x_tx[7]; x_bit <= 0;
            end
        end else if (!sck) begin
            sck <= 1;
            x_sh <= {x_sh[6:0], flash_miso};
        end else begin
            sck <= 0;
            if (x_bit == 7) begin x_busy <= 0; x_done <= 1; end
            else begin x_bit <= x_bit + 1'b1; flash_mosi <= x_sh[7]; end
        end
    end

    typedef enum logic [3:0] {S_IDLE, S_WAKE, S_WREN, S_CMD, S_DATA, S_END, S_POLL, S_POLL2,
                              S_FINISH} st_t;
    st_t st = S_IDLE;
    logic [2:0]  cur_op;
    logic [39:0] hdr;
    logic [2:0]  hdr_n, hdr_i;
    logic [9:0]  cnt;
    logic        inflight = 0;
    logic [1:0]  pw;
    logic        woke = 0;

    always_ff @(posedge clk) begin
        x_go <= 0;
        done <= 0;
        rd_valid <= 0;
        if (rst) begin
            st <= S_IDLE; busy <= 0; flash_cs_n <= 1; inflight <= 0; woke <= 0;
        end else case (st)
            S_IDLE: if (op_go) begin
                busy <= 1;
                cur_op <= op;
                cnt <= 0;
                // STARTUPE2 ignores the first three USRCCLKO edges
                st <= woke ? (op == OP_ERASE || op == OP_PROG || op == OP_UNPROT ? S_WREN : S_CMD)
                           : S_WAKE;
            end
            S_WAKE: if (!inflight) begin
                x_tx <= 8'hff; x_go <= 1; inflight <= 1;
            end else if (x_done) begin
                inflight <= 0; woke <= 1;
                st <= (cur_op == OP_ERASE || cur_op == OP_PROG || cur_op == OP_UNPROT) ? S_WREN : S_CMD;
            end
            S_WREN: if (!inflight) begin
                flash_cs_n <= 0; x_tx <= 8'h06; x_go <= 1; inflight <= 1;
            end else if (x_done) begin
                inflight <= 0; flash_cs_n <= 1; st <= S_CMD;
            end
            S_CMD: begin
                if (!inflight && flash_cs_n) begin
                    // header bytes: command [+ 24-bit address] [+ status value]
                    case (cur_op)
                        OP_ID:     begin hdr <= {8'h9f, 32'd0}; hdr_n <= 1; end
                        OP_READ:   begin hdr <= {8'h03, addr, 8'd0}; hdr_n <= 4; end
                        OP_ERASE:  begin hdr <= {8'hd8, addr, 8'd0}; hdr_n <= 4; end
                        OP_PROG:   begin hdr <= {8'h02, addr, 8'd0}; hdr_n <= 4; end
                        default:   begin hdr <= {8'h01, 8'h00, 24'd0}; hdr_n <= 2; end
                    endcase
                    hdr_i <= 0;
                    flash_cs_n <= 0;
                end else if (!inflight) begin
                    x_tx <= hdr[39:32]; x_go <= 1; inflight <= 1;
                end else if (x_done) begin
                    inflight <= 0;
                    hdr <= {hdr[31:0], 8'd0};
                    hdr_i <= hdr_i + 1'b1;
                    wr_idx <= 0;
                    pw <= 2;
                    if (hdr_i + 1'b1 == hdr_n)
                        st <= (cur_op == OP_ERASE || cur_op == OP_UNPROT) ? S_END : S_DATA;
                end
            end
            S_DATA: begin
                if (pw != 0) pw <= pw - 1'b1;
                else if (!inflight) begin
                    x_tx <= cur_op == OP_PROG ? wr_data : 8'hff; x_go <= 1; inflight <= 1;
                end else if (x_done) begin
                    inflight <= 0;
                    cnt <= cnt + 1'b1;
                    if (cur_op == OP_PROG) begin wr_idx <= wr_idx + 1'b1; pw <= 2; end
                    if (cur_op == OP_READ) begin rd_data <= x_sh; rd_valid <= 1; end
                    if (cur_op == OP_ID) info <= {info[23:0], x_sh};
                    if ((cur_op == OP_PROG && cnt == 255) || (cur_op == OP_READ && cnt + 1'b1 == rd_len) ||
                        (cur_op == OP_ID && cnt == 2))
                        st <= S_END;
                end
            end
            S_END: begin
                flash_cs_n <= 1;
                st <= (cur_op == OP_READ) ? S_FINISH : S_POLL;
            end
            // read status register until WIP clears (also gives info[7:0] for OP_ID)
            S_POLL: if (!inflight && flash_cs_n) begin
                flash_cs_n <= 0;
                x_tx <= 8'h05; x_go <= 1; inflight <= 1;
            end else if (inflight && x_done) begin
                inflight <= 0; st <= S_POLL2;
            end
            S_POLL2: if (!inflight) begin
                x_tx <= 8'hff; x_go <= 1; inflight <= 1;
            end else if (x_done) begin
                inflight <= 0;
                flash_cs_n <= 1;
                if (cur_op == OP_ID) begin info <= {info[23:0], x_sh}; st <= S_FINISH; end
                else if (!x_sh[0]) st <= S_FINISH;
                else st <= S_POLL;
            end
            S_FINISH: begin
                flash_cs_n <= 1; busy <= 0; done <= 1; st <= S_IDLE;
            end
            default: st <= S_IDLE;
        endcase
    end
endmodule

// Warm boot (IPROG) to a flash byte address through ICAPE2.
module k9_iprog (
    input  wire        clk,
    input  wire        go,
    input  wire [23:0] addr,
    // optional raw word list (debug): when raw_n != 0, go sends raw[0..n-1]
    input  wire        raw_we,
    input  wire [3:0]  raw_idx,
    input  wire [31:0] raw_word,
    input  wire [4:0]  raw_n
);
    logic [31:0] raw [0:15];
    always_ff @(posedge clk) if (raw_we) raw[raw_idx] <= raw_word;
    function automatic [31:0] swap(input [31:0] w);   // ICAPE2 bit order per byte
        for (int b = 0; b < 4; b++)
            for (int i = 0; i < 8; i++) swap[b*8 + i] = w[b*8 + 7 - i];
    endfunction
    logic [4:0] idx = 0;
    logic       run = 0;
    logic       go_r = 0;
    logic       csib = 1;
    logic [31:0] icap_data = 32'hffff_ffff;
    logic [31:0] word;
    always_comb if (raw_n != 0) word = idx < raw_n ? raw[idx[3:0]] : 32'h2000_0000;
    else case (idx)
        0: word = 32'hffff_ffff;
        1: word = 32'haa99_5566;     // sync
        2: word = 32'h2000_0000;     // noop
        3: word = 32'h3002_0001;     // write WBSTAR
        4: word = {8'h00, addr};
        5: word = 32'h2000_0000;     // noop after WBSTAR
        6: word = 32'h3000_8001;     // write CMD
        7: word = 32'h0000_000f;     // IPROG
        default: word = 32'h2000_0000;
    endcase
    always_ff @(posedge clk) begin
        go_r <= go;
        if (!run && go && !go_r) begin
            idx <= 0;
            run <= 1;
        end
        if (run) begin
            // On K9+, continuous writes can drop the WBSTAR write even
            // though IPROG executes. Deselect ICAP between each word.
            csib <= !csib;
            if (csib) icap_data <= swap(word);
            else if (idx == 5'd20) run <= 0;
            else idx <= idx + 1'b1;
        end
    end
    ICAPE2 #(.ICAP_WIDTH("X32")) icap (
        .O(), .CLK(clk), .CSIB(csib), .I(icap_data), .RDWRB(1'b0)
    );
endmodule
