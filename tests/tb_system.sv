`timescale 1ns/1ps

// System-level test: k9_system + sd_spi + SD card model + NESTang GameLoader.
// Ethernet FIFOs, text RAM, framebuffer and SDRAM debug port are modelled here.
module tb_system #(parameter CORE=1);
    localparam int CLK_HZ = 21_484_375;
    logic clk = 0;
    always #23.273 clk = ~clk;
    logic rst = 1;

    // ---------------- Ethernet FIFO models
    logic [9:0] rxq [$];
    logic [9:0] rx_dout = 0;
    logic       rx_empty = 1;
    wire        rx_rd_en;
    // first-word-fall-through FIFO model
    always @(posedge clk) begin
        if (rx_rd_en && rxq.size()) void'(rxq.pop_front());
        rx_empty <= rxq.size() == 0;
        rx_dout <= rxq.size() ? rxq[0] : 10'h000;
    end

    wire [7:0] tx_din;
    wire tx_wr_en, tx_commit;
    logic [7:0] txbuf [$];
    typedef logic [7:0] bytes_t [$];
    logic [7:0] reply_mem [0:63][0:2047];
    int reply_len [0:63];
    int reply_head = 0, reply_tail = 0;
    always @(posedge clk) begin
        if (tx_wr_en) txbuf.push_back(tx_din);
        if (tx_commit) begin
            int len;
            len = {txbuf[1], txbuf[0]};
            if (txbuf.size() != len + 2) $error("reply length %0d but %0d bytes queued", len, txbuf.size() - 2);
            for (int i = 2; i < txbuf.size(); i++) reply_mem[reply_tail % 64][i - 2] = txbuf[i];
            reply_len[reply_tail % 64] = txbuf.size() - 2;
            reply_tail++;
            txbuf.delete();
        end
    end

    // ---------------- SD card
    wire sd_init_req, sd_rd_req, sd_wr_req;
    wire [31:0] sd_lba;
    wire sd_ready, sd_busy, sd_done, sd_err, sd_sdhc, sd_rd_valid;
    wire [7:0] sd_err_code, sd_rd_data, sd_wr_data;
    wire [8:0] sd_wr_addr;
    wire sd_cs_n, sd_sck, sd_mosi, sd_miso;
    sd_spi #(.SLOW_HALF(27), .FAST_HALF(1)) sd (
        .clk, .rst, .sd_cs_n, .sd_sck, .sd_mosi, .sd_miso,
        .init_req(sd_init_req), .rd_req(sd_rd_req), .wr_req(sd_wr_req), .lba(sd_lba),
        .ready(sd_ready), .busy(sd_busy), .done(sd_done), .err(sd_err),
        .err_code(sd_err_code), .sdhc(sd_sdhc),
        .rd_data(sd_rd_data), .rd_valid(sd_rd_valid),
        .wr_addr(sd_wr_addr), .wr_data(sd_wr_data)
    );
    sd_card_model #(.BYTES(1 << 22), .IMAGE("sd_image.hex")) card (
        .cs_n(sd_cs_n), .sck(sd_sck), .mosi(sd_mosi), .miso(sd_miso)
    );

    // ---------------- loader
    wire loading, load_strobe;
    wire [7:0] load_data;
    wire [21:0] loader_addr;
    wire [7:0] loader_wdata;
    wire loader_write, loader_done, loader_fail;
    wire [63:0] loader_flags;
    logic loading_r = 0;
    always @(posedge clk) loading_r <= loading;
    GameLoader loader (
        .clk, .reset(rst | (loading & ~loading_r)), .downloading(loading),
        .filetype(8'b0000_0010), .is_bios(1'b0), .invert_mirroring(1'b0),
        .indata(load_data), .indata_clk(load_strobe),
        .mem_addr(loader_addr), .mem_data(loader_wdata), .mem_write(loader_write),
        .bios_download(), .mapper_flags(loader_flags), .busy(), .done(loader_done),
        .error(loader_fail), .rom_loaded()
    );
    logic [7:0] nesmem [int];
    int strobe_gap_min = 1000, last_strobe = -100, cyc = 0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (loader_write) nesmem[loader_addr] = loader_wdata;
        if (load_strobe) begin
            if (cyc - last_strobe < strobe_gap_min) strobe_gap_min = cyc - last_strobe;
            last_strobe = cyc;
        end
    end

    // ---------------- text RAM / framebuffer / SDRAM debug models
    wire [10:0] text_addr;
    wire text_we;
    wire [7:0] text_wdata;
    logic [7:0] text_rdata;
    logic [7:0] text [0:2047];
    initial for (int i = 0; i < 2048; i++) text[i] = 8'h20;
    always @(posedge clk) begin
        if (text_we) text[text_addr] <= text_wdata;
        text_rdata <= text[text_addr];
    end

    wire [15:0] fb_rd_addr;
    logic [5:0] fb_rd_data;
    logic fb_rd_valid;
    logic [15:0] fb_rd_addr_q;
    always @(posedge clk) begin
        fb_rd_data <= fb_rd_addr[5:0] ^ fb_rd_addr[13:8];
        fb_rd_valid <= cyc % 4 != 0;      // emulate NES write cycles
        fb_rd_addr_q <= fb_rd_addr;
    end

    wire mem_active, mem_we, mem_oe;
    wire [21:0] mem_addr;
    wire [7:0] mem_din;
    logic [7:0] mem_dout;
    logic [7:0] sdram [int];
    always @(posedge clk) begin
        if (mem_we) sdram[mem_addr] = mem_din;
        if (mem_oe) mem_dout <= sdram.exists(mem_addr) ? sdram[mem_addr] : 8'h00;
    end

    logic ps_done = 0;
    wire ps_en, ps_incdec;
    always @(posedge clk) ps_done <= ps_en;

    // The cross-core check reads a flash header and looks for its sync word.
    wire fl_go, iprog_go;
    wire [23:0] fl_addr, iprog_addr;
    logic [7:0] flash_index = 130;
    localparam logic [7:0] FLASH_SYNC [0:3] = '{8'haa, 8'h99, 8'h55, 8'h66};
    wire [7:0] fl_rd_data = flash_index >= 48 && flash_index < 52
                          ? FLASH_SYNC[flash_index - 48] : 8'hff;
    always @(posedge clk) begin
        if (fl_go) flash_index <= 0;
        else if (flash_index < 130) flash_index <= flash_index + 1'b1;
    end

    wire nes_run, menu_on;
    wire [11:0] joy1, joy2;
    wire [1:0] led;
    logic [3:0] key_n = 4'hf;
    logic pad_uart_rx = 1;

    logic ext_running=0, ext_flushed=0, ext_dirty=0;
    wire ext_flush, ext_load;
    logic ext_done=0;
    integer flush_cycles=0;
    always @(posedge clk)begin
        ext_done<=ext_load;
        if(ext_load)ext_running<=1;
        if(ext_flush)begin
            flush_cycles<=flush_cycles+1;
            if(flush_cycles==80)begin ext_dirty<=0;ext_flushed<=1;end
            if(ext_dirty&&sd_rd_req)$fatal(1,"shell touched SD before dirty flush");
        end else begin flush_cycles<=0;ext_flushed<=0;end
    end
    k9_system #(.CLK_HZ(CLK_HZ), .BUILD_ID(32'h1234_5678),.CORE_TYPE(CORE)) dut (
        .clk, .rst, .key_n, .pad_uart_rx,
        .rx_dout, .rx_empty, .rx_rd_en,
        .tx_din, .tx_wr_en, .tx_room(1'b1), .tx_commit, .eth_activity(1'b0),
        .sd_init_req, .sd_rd_req, .sd_wr_req, .sd_lba,
        .sd_ready, .sd_busy, .sd_done, .sd_err, .sd_err_code, .sd_sdhc,
        .sd_rd_data, .sd_rd_valid, .sd_wr_addr, .sd_wr_data,
        .loading, .load_data, .load_strobe,
        .loader_done(CORE==4?ext_running:loader_done), .loader_fail(CORE==4?1'b0:loader_fail), .mapper_flags(loader_flags),
        .nes_run, .menu_on, .joy1, .joy2,
        .text_addr, .text_we, .text_wdata, .text_rdata,
        .fb_rd_addr, .fb_rd_data, .fb_rd_valid, .fb_rd_addr_q,
        .mem_active, .mem_addr, .mem_we, .mem_oe, .mem_din, .mem_dout,
        .sdram_busy(1'b0),
        .ps_en, .ps_incdec, .ps_done,
        .fl_go, .fl_addr, .fl_done(flash_index == 129), .fl_info(32'd0),
        .fl_rd_data, .fl_rd_valid(flash_index < 128), .iprog_go, .iprog_addr,
        .led,.ext_running(ext_running),.ext_busy(1'b0),.ext_failed(1'b0),
        .ext_flush_req(ext_flush),.ext_flush_done(ext_flushed),.ext_load_req(ext_load),.ext_load_done(ext_done),.ext_load_error(1'b0)
    );

    // ---------------- helpers
    int errors = 0;
    task automatic check(input bit cond, input string msg);
        if (!cond) begin
            errors++;
            $display("FAIL: %s", msg);
        end else $display("ok:   %s", msg);
    endtask

    int seq = 100;
    task automatic send(input logic [7:0] cmd, input logic [31:0] a0 = 0, input logic [31:0] a1 = 0,
                        input bytes_t payload = {});
        logic [7:0] p [$];
        seq++;
        p = {"K", "9", "G", cmd, seq[7:0], seq[15:8], 8'h00, 8'h00,
             a0[7:0], a0[15:8], a0[23:16], a0[31:24], a1[7:0], a1[15:8], a1[23:16], a1[31:24]};
        foreach (payload[i]) p.push_back(payload[i]);
        foreach (p[i]) rxq.push_back({2'b00, p[i]});
        rxq.push_back(10'h100);
    endtask

    task automatic wait_reply(input logic [7:0] cmd, output bytes_t r, input int timeout_us = 200000);
        int t;
        t = 0;
        while (reply_head == reply_tail && t < timeout_us) begin
            #1000;
            t++;
        end
        if (reply_head == reply_tail) begin
            $display("FAIL: timeout waiting for reply 0x%02x", cmd);
            errors++;
            r = {};
            return;
        end
        r = {};
        for (int i = 0; i < reply_len[reply_head % 64]; i++) r.push_back(reply_mem[reply_head % 64][i]);
        reply_head++;
        if (r[3] != (cmd | 8'h80) || {r[5], r[4]} != seq[15:0])
            $display("FAIL: unexpected reply cmd %02x seq %0d (want %02x/%0d)", r[3], {r[5], r[4]}, cmd | 8'h80, seq);
    endtask

    function automatic string text_row(input int row);
        string s;
        s = "";
        for (int c = 0; c < 40; c++) begin
            logic [7:0] ch;
            ch = text[row * 64 + c];
            if (ch[7]) ch = ch & 8'h7f;
            if (ch == 8'h10) ch = ">";
            s = {s, string'(ch)};
        end
        return s;
    endfunction

    function automatic bit row_highlighted(input int row);
        return text[row * 64 + 5][7];
    endfunction

    task automatic dump_screen();
        for (int r = 0; r < 30; r++) $display("  |%s|%s", text_row(r), row_highlighted(r) ? " <" : "");
    endtask

    function automatic int u32(input int base);
        return {card.mem[base + 3], card.mem[base + 2], card.mem[base + 1], card.mem[base]};
    endfunction

    task automatic check_rom_in_nesmem(input int rom_base, input int size, input string what);
        int prg, chr, bad;
        prg = card.mem[rom_base + 4] * 16384;
        chr = card.mem[rom_base + 5] * 8192;
        bad = 0;
        for (int i = 0; i < prg; i++)
            if (!nesmem.exists(i) || nesmem[i] !== card.mem[rom_base + 16 + i]) bad++;
        for (int i = 0; i < chr; i++)
            if (!nesmem.exists(32'h200000 + i) || nesmem[32'h200000 + i] !== card.mem[rom_base + 16 + prg + i]) bad++;
        check(bad == 0 && size == 16 + prg + chr, $sformatf("%s: PRG %0d + CHR %0d bytes placed correctly (%0d mismatches)",
              what, prg, chr, bad));
    endtask

    task automatic press(input logic [11:0] buttons);
        send(8'h02, {4'd0, 12'd0, 4'd0, buttons});
        #3_000_000;
        send(8'h02, 0);
        #3_000_000;
    endtask

    task automatic uart_frame(input [15:0] a,input [15:0] b=0,input [7:0] flags=1);
        logic [7:0] frame[0:9];
        logic [7:0] crc;
        frame[0]=8'ha5;frame[1]=8'h5a;frame[2]=1;frame[3]=0;frame[4]=flags;
        frame[5]=a[7:0];frame[6]=a[15:8];frame[7]=b[7:0];frame[8]=b[15:8];crc=0;
        for(int i=2;i<9;i++)begin
            crc=crc^frame[i];
            for(int j=0;j<8;j++)crc=crc[7]?(crc<<1)^8'h07:crc<<1;
        end
        frame[9]=crc;
        for(int i=0;i<10;i++)begin
            @(negedge clk);pad_uart_rx=0;repeat((CLK_HZ+57600)/115200)@(negedge clk);
            for(int j=0;j<8;j++)begin
                pad_uart_rx=frame[i][j];repeat((CLK_HZ+57600)/115200)@(negedge clk);
            end
            pad_uart_rx=1;repeat((CLK_HZ+57600)/115200)@(negedge clk);
        end
        repeat(8)@(negedge clk);
    endtask
    task automatic uart_press(input [15:0] buttons);
        uart_frame(buttons);#3_000_000;uart_frame(0);#3_000_000;
    endtask
    task automatic wireless_tests();
        int cursor_before;
        cursor_before=dut.cursor;
        uart_press(16'h0020);
        check(dut.cursor==cursor_before+1,"UART DOWN navigates native menu");
        uart_press(16'h0010);
        check(dut.cursor==cursor_before,"UART UP restores menu cursor");
        uart_press(16'h0001);
        wait(dut.state==dut.ST_IDLE&&!loading);#200_000;
        check(nes_run&&!menu_on,"UART A loads game from menu");
        send(8'h02,32'h00200001);#100_000;
        uart_frame(16'h0c02,16'h0040,3);
        check(joy1==12'hc03&&joy2==12'h060,"Ethernet plus UART merge for both players, including GBA L/R");
        send(8'h01);wait_reply(8'h01,r);
        check({r[31],r[30]}==16'h0c03&&{r[33],r[32]}==16'h0060,"status reports merged input");
        send(8'h02,0);#100_000;
        check(joy1==12'hc02&&joy2==12'h040,"network release does not erase wireless input");
        uart_frame(0,0,0);check(joy1==0&&joy2==0,"wireless disconnect releases both players");
        uart_frame(16'h1000);wait(menu_on);wait(dut.state==dut.ST_IDLE);#100_000;
        check(menu_on&&joy1==0,"Share opens menu and masks game inputs");
        uart_frame(0);uart_press(16'h0002);
        check(!menu_on&&nes_run,"UART B resumes game");
        // Wireless heartbeats keep held buttons even when Ethernet times out.
        for(int i=0;i<60;i++)begin uart_frame(16'h0010);#9_000_000;end
        check(joy1==12'h010,"wireless hold survives Ethernet watchdog");
        #260_000_000;check(joy1==0&&joy2==0,"250ms UART watchdog clears stale buttons");
        for(int i=0;i<60;i++)begin uart_frame(16'h000c);#9_000_000;end
        check(menu_on,"wireless SELECT+START hold opens menu");
        uart_frame(0);
        if(errors==0)$display("TB_WIRELESS_SYSTEM_PASS");else $fatal(1,"wireless integration failed");
        $finish;
    endtask

    bytes_t r, payload;
    logic [7:0] netrom [0:24591];
    task automatic native_tests();
        int first, cluster, sector, offset, expected, fatbase, boot;
        check(dut.native_mode && dut.lib_valid && dut.game_count == 29, "native /rom finds 29 visible ROMs through extended directories");
        check(text_row(3).substr(6, 17) == "Page game 00", {"native LFN name: ", text_row(3)});
        if ($test$plusargs("badrom")) begin
            send(8'h31, 26); wait(dut.state != dut.ST_IDLE);
            wait(dut.state == dut.ST_IDLE && !loading); #200_000;
            check(dut.load_error && menu_on && !nes_run, "bad/truncated FAT chain or oversized ROM is safely rejected");
            if (errors == 0) $display("TB_BADROM_PASS");
            else $fatal(1, "native bad-ROM test failed");
            $finish;
        end
        press(12'h080);
        check(dut.page_base == 22 && dut.cursor == 22, "native menu next page");
        check(text_row(7).substr(6, 23) == "Gamma Test Trainer", {"trainer LFN on page 2: ", text_row(7)});
        send(8'h31, 26);
        wait (dut.state != dut.ST_IDLE);
        wait (dut.state == dut.ST_IDLE && !loading);
        #200_000;
        check(nes_run && !menu_on && !dut.load_error && dut.cur_game == 26, "fragmented original NES with trainer loads");
        first = {dut.native_index[26*64+51], dut.native_index[26*64+50], dut.native_index[26*64+49], dut.native_index[26*64+48]};
        cluster = first; sector = 0; offset = 528;
        fatbase = dut.native_fat_lba * 512;
        for (int i = 0; i < 24576; i++) begin
            int address, value;
            if (offset == 512) begin
                offset = 0; sector++;
                if (sector == dut.fat_spc) begin sector = 0; cluster = u32(fatbase + cluster*4) & 32'h0fffffff; end
            end
            // Skip the file's 16-byte header and 512-byte trainer.
            if (i == 0) begin cluster = u32(fatbase + first*4) & 32'h0fffffff; offset = 16; end
            address = (dut.fat_data_lba + ((cluster - 2) << dut.fat_shift) + sector)*512 + offset;
            value = i < 16384 ? nesmem[i] : nesmem[32'h200000 + i - 16384];
            if (value !== card.mem[address]) begin check(0, $sformatf("native ROM byte %0d", i)); break; end
            offset++;
        end
        send(8'h13); wait_reply(8'h13, r);
        check(dut.native_mode && dut.game_count == 29, "native reload keeps all entries");
        check(dut.boot_lba == 0, "ordinary copied card needs no pre-generated request file");
        send(8'h31, 27);
        wait (iprog_go);
        boot = dut.boot_lba * 512;
        check(iprog_addr == 24'h400000 && boot != 0, "native GB selection allocates request and switches core");
        check(u32(boot) == 32'h4f42394b && u32(boot + 8) == 27, "native request preserves selected index");
        check((u32(fatbase + dut.native_alloc_cl*4) & 32'h0fffffff) == 32'h0fffffff, "request cluster allocated in FAT1");
        check((u32(fatbase + dut.fat_size*512 + dut.native_alloc_cl*4) & 32'h0fffffff) == 32'h0fffffff, "request cluster allocated in FAT2");
        check(card.mem[dut.native_free_lba*512 + dut.native_free_offset] == "K", "request published in root directory");
        // Simulate reconfiguration of the controller; this bench is NES, so
        // consume a NES request to verify automatic reload and request clearing.
        card.mem[boot + 6] = 1; card.mem[boot + 8] = 26;
        rst = 1; repeat (20) @(posedge clk); rst = 0;
        wait (dut.state == dut.ST_IDLE && !loading); #200_000;
        check(nes_run && !menu_on && dut.cur_game == 26 && !dut.load_error, "native boot request auto-loads after controller reset");
        check(u32(boot) == 0, "native boot request consumed once");
        $display("tb_native: %0d errors", errors);
        if (errors == 0) $display("TB_NATIVE_PASS");
        else $fatal(1, "native test failed");
        $finish;
    endtask
    task automatic gba_shell_tests();
        check(dut.native_mode && dut.game_count==29,"formal GBA scans native menu");
        // Reuse an existing record with its type changed to GBA in the model.
        dut.native_index[26*64+60]=4;
        send(8'h31,26);
        wait(ext_load);wait(dut.state==dut.ST_IDLE&&!loading);#200000;
        check(ext_running&&!menu_on&&dut.cur_game==26,$sformatf("formal GBA loader selection acknowledged run=%b menu=%b cur=%d error=%b",ext_running,menu_on,dut.cur_game,dut.load_error));
        ext_dirty=1;
        uart_frame(16'h1000);wait(menu_on);wait(dut.state==dut.ST_IDLE);#100000;
        check(menu_on&&ext_running,"ESC opens menu without resetting running cartridge");
        uart_frame(0);
        send(8'h30,0);wait_reply(8'h30,r);
        check(!menu_on&&ext_running,"resume preserves running cartridge");
        send(8'h11,0);wait_reply(8'h11,r);
        check(!ext_dirty&&menu_on&&ext_running,"SD management waits for verified flush");
        ext_dirty=1;
        send(8'h31,27);wait(iprog_go);
        check(!ext_dirty&&iprog_addr==24'h400000,"GBA to GB waits for save before IPROG");
        if(errors==0)$display("TB_GBA_SHELL_PASS");else $fatal(1,"GBA shell test failed");
        $finish;
    endtask
    initial begin
        $readmemh("net.hex", netrom);
        repeat (20) @(posedge clk);
        rst = 0;

        // ---- boot: SD init, library header, menu
        wait (dut.state == dut.ST_IDLE);
        #100_000;
        $display("menu after boot:");
        dump_screen();
        if ($test$plusargs("empty") || $test$plusargs("missing") || $test$plusargs("limit")) begin
            if ($test$plusargs("empty")) check(dut.native_mode && dut.lib_valid && dut.game_count == 0, "empty /rom is valid");
            if ($test$plusargs("missing")) check(!dut.lib_valid && dut.game_count == 0, "missing /rom reports no library");
            if ($test$plusargs("limit")) check(dut.native_mode && dut.lib_valid && dut.game_count == 512, "native menu clamps at 512 ROMs");
            if (errors == 0) $display("TB_DIRECTORY_EDGE_PASS");
            else $fatal(1, "directory edge test failed");
            $finish;
        end
        if(CORE==4)gba_shell_tests();
        if($test$plusargs("wireless"))wireless_tests();
        if ($test$plusargs("native")) native_tests();
        check(sd_ready && sd_sdhc, "SD card initialised as SDHC");
        if ($test$plusargs("fat"))
            check(dut.lib_in_file && dut.lib_base != 0,
                  $sformatf("library found as K9NES.LIB in FAT32 at LBA %0d", dut.lib_base));
        else
            check(!dut.lib_in_file && dut.lib_base == 0, "library found at LBA 0 (dedicated card)");
        check(dut.lib_valid && dut.game_count == 3, $sformatf("library valid with %0d games", dut.game_count));
        check(text_row(3).substr(0, 15) == ">0001 Alpha Test", {"entry 1 is Alpha Test and selected: ", text_row(3)});
        check(text_row(5).substr(1, 15) == "0003 Gamma Test", {"entry 3 is Gamma Test: ", text_row(5)});
        check(row_highlighted(3) && !row_highlighted(4), "cursor highlight on row 3");
        check(text_row(27).substr(0, 27) == " Page   1/  1    Games     3", {"footer: ", text_row(27)});

        // ---- status
        send(8'h01);
        wait_reply(8'h01, r);
        check(r.size() == 8 + 48 && r[8] == 1 && r[8 + 4] == 3 && r[8 + 30] == 8'h78,
              $sformatf("PING status (len %0d, games %0d)", r.size(), r.size() > 12 ? r[12] : -1));

        // ---- SD read back of the library header
        send(8'h11, dut.lib_base);
        wait_reply(8'h11, r);
        check(r.size() == 8 + 4 + 512 && r[6] == 0 && r[12] == "K" && r[19] == "B", "SD_READ returns the library header");

        // ---- SD write / read near the end of the card
        payload = {};
        for (int i = 0; i < 512; i++) payload.push_back(8'(i * 7 + 3));
        send(8'h12, 8100, 0, payload);
        wait_reply(8'h12, r);
        check(r[6] == 0 && card.writes == 1, "SD_WRITE LBA 8100 accepted");
        send(8'h11, 8100);
        wait_reply(8'h11, r);
        begin
            int bad = 0;
            for (int i = 0; i < 512; i++) if (r[12 + i] != 8'(i * 7 + 3)) bad++;
            check(r.size() == 524 && bad == 0, $sformatf("SD read back of written block (%0d mismatches)", bad));
        end

        // ---- menu navigation over the network joypad
        press(12'h020);   // down
        check(row_highlighted(4) && !row_highlighted(3) && dut.cursor == 1, "DOWN moves cursor to entry 2");
        press(12'h010);   // up
        press(12'h010);   // up wraps to the last entry
        check(row_highlighted(5) && dut.cursor == 2, "UP wraps to entry 3");

        // ---- settings page
        press(12'h004);   // SELECT
        check(dut.settings_on && text_row(4).substr(16, 23) == "SETTINGS", {"SELECT opens settings: ", text_row(4)});
        press(12'h080);   // RIGHT
        check(dut.aspect == 1 && text_row(8).substr(25, 37) == "Square pixels", {"RIGHT changes aspect: ", text_row(8)});
        press(12'h020);   // DOWN
        press(12'h001);   // A
        check(dut.scanlines && text[10 * 64 + 5][7], "DOWN + A turns scanlines on (row highlighted)");
        press(12'h002);   // B
        check(!dut.settings_on && row_highlighted(5), "B returns to the game list");

        // ---- start the selected game from SD (Gamma Test)
        nesmem.delete();
        press(12'h001);   // A
        wait (dut.state == dut.ST_IDLE && !loading);
        #200_000;
        check(nes_run && !menu_on && dut.cur_game == 2, "game 3 started from SD, menu closed");
        check(strobe_gap_min >= 4, $sformatf("loader strobes are >= 4 clocks apart (min %0d)", strobe_gap_min));
        begin
            int entry, lba, size;
            entry = (dut.lib_base + 2) * 512 + 2 * 64;
            lba = u32(entry + 48) + dut.lib_base;
            size = u32(entry + 52);
            check_rom_in_nesmem(lba * 512, size, "SD game load");
        end

        // ---- joypad passes through while the game runs
        send(8'h02, 12'h0a5);
        #2_000_000;
        check(joy1 == 12'h0a5, "joypad reaches the NES while playing");
        send(8'h02, 0);

        // ---- SELECT+START opens the menu again
        for (int i = 0; i < 7; i++) begin
            send(8'h02, 12'h00c);
            #100_000_000;
        end
        check(menu_on && joy1 == 0, "SELECT+START hold opens the menu and masks the NES joypad");
        send(8'h02, 0);
        #2_000_000;
        check(row_highlighted(5), "menu reopens on the running game");
        press(12'h002);   // B resumes
        check(!menu_on && nes_run, "B resumes the game");

        // ---- network ROM upload
        nesmem.delete();
        send(8'h20, 24592);
        wait_reply(8'h20, r);
        check(r[6] == 0 && loading, "LOAD_BEGIN");
        for (int off = 0; off < 24592; off += 1024) begin
            int n;
            n = (24592 - off) < 1024 ? 24592 - off : 1024;
            payload = {};
            for (int i = 0; i < n; i++) payload.push_back(netrom[off + i]);
            send(8'h21, off, n, payload);
            wait_reply(8'h21, r);
            if (r[6] != 0 || {r[11], r[10], r[9], r[8]} != off + n)
                check(0, $sformatf("LOAD_DATA at %0d", off));
        end
        // a retransmitted chunk is acknowledged without being fed again
        payload = {};
        for (int i = 0; i < 16; i++) payload.push_back(8'h00);
        send(8'h21, 0, 16, payload);
        wait_reply(8'h21, r);
        check(r[6] == 0 && {r[11], r[10], r[9], r[8]} == 24592, "duplicate LOAD_DATA is acked, not re-fed");
        send(8'h22);
        wait_reply(8'h22, r);
        check(r[6] == 0 && r[8][0] && nes_run && !menu_on, "LOAD_END: loader done, game running");
        begin
            int bad = 0;
            for (int i = 0; i < 16384; i++) if (nesmem[i] !== netrom[16 + i]) bad++;
            for (int i = 0; i < 8192; i++) if (nesmem[32'h200000 + i] !== netrom[16 + 16384 + i]) bad++;
            check(bad == 0, $sformatf("network ROM placed correctly (%0d mismatches)", bad));
        end

        // ---- screenshot line
        send(8'h40, 32'h0000_0205);   // y=5, 2 lines
        wait_reply(8'h40, r);
        begin
            int bad = 0;
            for (int i = 0; i < 512; i++) begin
                logic [15:0] a;
                a = 16'h0500 + i;
                if (r[12 + i] != {2'b00, a[5:0] ^ a[13:8]}) bad++;
            end
            check(r.size() == 12 + 512 && bad == 0, $sformatf("FB_READ 2 lines (%0d mismatches)", bad));
        end

        // ---- text read
        send(8'h41, (64 << 16) | 0);
        wait_reply(8'h41, r);
        check(r.size() == 12 + 64 && r[12 + 14] == "K", "TEXT_READ row 0");

        // ---- SDRAM self test through the debug port
        send(8'h50, 4096, 32'h0000_0100);
        wait_reply(8'h50, r, 2000000);
        check(r[6] == 0 && {r[11], r[10], r[9], r[8]} == 0, "BIST over the SDRAM model passes");

        // ---- phase step
        send(8'h51, -16'sd5);
        wait_reply(8'h51, r);
        check({r[9], r[8]} == 16'hfffb, "PHASE -5 steps");

        // ---- select a GB entry and verify the request persisted before IPROG
        begin
            int lib_header, directory, boot_sector;
            lib_header = dut.lib_base * 512;
            directory = lib_header + u32(lib_header + 16) * 512;
            boot_sector = lib_header + u32(lib_header + 32) * 512;
            card.mem[directory + 2 * 64 + 60] = 8'd2;
            send(8'h13);
            wait_reply(8'h13, r);
            send(8'h31, 2);
            wait (iprog_go);
            check(fl_addr == 24'h400000 && iprog_addr == 24'h400000, "GB selection warm boots to slot 0x400000");
            check(u32(boot_sector) == 32'h4f42_394b && u32(boot_sector + 4) == 32'h0002_544f &&
                  u32(boot_sector + 8) == 32'd2, "GB boot request contains the selected game index");
        end

        $display("tb_system: %0d errors", errors);
        if (errors == 0) $display("TB_SYSTEM_PASS");
        else $fatal(1, "system test failed");
        $finish;
    end

    initial begin
        repeat (30) #100_000_000;
        $display("FAIL: global timeout");
        $fatal(1, "global timeout");
    end
endmodule
module tb_gba_shell;tb_system #(.CORE(4)) test();endmodule
module tb_gb_shell;tb_system #(.CORE(2)) test();endmodule
