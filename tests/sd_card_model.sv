`timescale 1ns/1ps

// Behavioural SDHC card in SPI mode, backed by a byte array.
// Supports CMD0, CMD8, CMD55/ACMD41, CMD58, CMD16, CMD17, CMD24.
module sd_card_model #(
    parameter int BYTES = 1 << 20,
    parameter string IMAGE = ""
) (
    input  wire cs_n,
    input  wire sck,
    input  wire mosi,
    output logic miso
);
    logic [7:0] mem [0:BYTES-1];
    initial begin
        for (int i = 0; i < BYTES; i++) mem[i] = 8'h00;
        begin
            string img;
            img = $test$plusargs("native") ? "sd_native_image.hex" :
                  $test$plusargs("fat") ? "sd_fat_image.hex" : IMAGE;
            if ($test$plusargs("empty")) img = "sd_empty.hex";
            if ($test$plusargs("missing")) img = "sd_missing.hex";
            if ($test$plusargs("limit")) img = "sd_limit.hex";
            if ($test$plusargs("super")) img = "sd_super.hex";
            if ($test$plusargs("broken")) img = "sd_broken.hex";
            if ($test$plusargs("oversize")) img = "sd_oversize.hex";
            if (img != "") $readmemh(img, mem);
        end
        miso = 1'b1;
    end

    logic [7:0] q [$];          // response bytes
    logic [7:0] cmd_buf [0:5];
    int         cmd_cnt = 0;
    logic [7:0] rx = 0;
    int         bitn = 0;
    logic [7:0] cur_out = 8'hff;
    bit         app_cmd = 0;
    int         acmd41_tries = 0;
    bit         idle = 1;

    typedef enum {M_CMD, M_WR_TOKEN, M_WR_DATA} mode_t;
    mode_t mode = M_CMD;
    int    wr_cnt;
    int    wr_addr;
    logic  busy_out = 0;
    int    busy_bytes = 0;

    int reads = 0, writes = 0, multi_reads = 0, stops = 0;
    bit multi = 0;
    int multi_lba = 0;
    task automatic stream_block();
        reads++;
        push(8'hff); push(8'hff); push(8'hff); push(8'hfe);
        for (int i=0;i<512;i++) push(mem[(multi_lba*512+i)%BYTES]);
        push(8'h12); push(8'h34); multi_lba++;
    endtask

    task automatic push(input logic [7:0] b);
        q.push_back(b);
    endtask

    task automatic execute();
        logic [5:0] idx;
        logic [31:0] arg;
        idx = cmd_buf[0][5:0];
        arg = {cmd_buf[1], cmd_buf[2], cmd_buf[3], cmd_buf[4]};
        push(8'hff);                                      // NCR
        if (app_cmd && idx == 41) begin
            app_cmd = 0;
            acmd41_tries++;
            if (acmd41_tries >= 3) idle = 0;
            push(idle ? 8'h01 : 8'h00);
            return;
        end
        app_cmd = 0;
        case (idx)
            0: begin idle = 1; push(8'h01); end
            8: begin push(8'h01); push(8'h00); push(8'h00); push(8'h01); push(cmd_buf[4]); end
            55: begin app_cmd = 1; push(idle ? 8'h01 : 8'h00); end
            58: begin push(8'h00); push(8'hc0); push(8'hff); push(8'h80); push(8'h00); end
            16: push(8'h00);
            17: begin
                reads++;
                push(8'h00);
                push(8'hff); push(8'hff); push(8'hff);
                push(8'hfe);
                for (int i = 0; i < 512; i++) push(mem[(arg * 512 + i) % BYTES]);
                push(8'h12); push(8'h34);
            end
            18: begin
                multi_reads++; multi=1; multi_lba=arg; push(8'h00);
            end
            12: begin
                stops++; multi=0; q.delete();
                // Exactly one stuff byte, R1, then busy and ready.
                push(8'h7f); push(8'h00); push(8'h00); push(8'hff);
            end
            24: begin
                push(8'h00);
                mode = M_WR_TOKEN;
                wr_addr = arg * 512;
            end
            default: push(8'h04);                          // illegal command
        endcase
    endtask

    task automatic handle_byte(input logic [7:0] b);
        case (mode)
            M_CMD: begin
                if (cmd_cnt == 0 && b[7:6] != 2'b01) return;
                cmd_buf[cmd_cnt] = b;
                cmd_cnt++;
                if (cmd_cnt == 6) begin
                    cmd_cnt = 0;
                    execute();
                end
            end
            M_WR_TOKEN: if (b == 8'hfe) begin mode = M_WR_DATA; wr_cnt = 0; end
            M_WR_DATA: begin
                if (wr_cnt < 512) mem[(wr_addr + wr_cnt) % BYTES] = b;
                wr_cnt++;
                if (wr_cnt == 514) begin
                    writes++;
                    mode = M_CMD;
                    push(8'he5);                           // data accepted (xxx00101)
                    for (int i = 0; i < 20; i++) push(8'h00); // busy
                end
            end
        endcase
    endtask

    always @(posedge sck) if (!cs_n) begin
        rx = {rx[6:0], mosi};
        bitn++;
        if (bitn == 8) begin
            bitn = 0;
            handle_byte(rx);
        end
    end

    always @(negedge sck) if (!cs_n) begin
        if (bitn == 0) begin
            if (q.size()==0 && multi && cmd_cnt==0) stream_block();
            cur_out = q.size() != 0 ? q.pop_front() : 8'hff;
            miso <= cur_out[7];
        end else begin
            miso <= cur_out[7 - bitn];
        end
    end

    always @(posedge cs_n) begin
        bitn = 0;
        cmd_cnt = 0; multi = 0;
        q.delete();
        miso <= 1'b1;
    end
endmodule
