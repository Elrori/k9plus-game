`timescale 1ns/1ps

`ifndef K9_MENU_MEM
`define K9_MENU_MEM "menu_text.mem"
`endif

// K9+ NES system controller (runs on the NES master clock).
//
// * Executes UDP commands from the host (k9game.py), see docs/PROTOCOL.md.
// * Reads the K9 game library from the SD card, draws the menu into the
//   720p text layer and streams the selected ROM into NESTang's GameLoader.
// * Accepts ROM uploads over Ethernet, SD sector reads/writes, joypad state,
//   screenshots, SDRAM self test and SDRAM clock phase adjustment.
module k9_system #(
    parameter int CLK_HZ = 21_484_375,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter logic [7:0]  CORE_TYPE = 8'd1,          // 1 NES (2/3 GB/GBC core)
    parameter logic [23:0] SLOT_GB = 24'h40_0000,     // flash address of the GB/GBC core
    parameter logic [23:0] SLOT_NES = 24'h00_0000,
    parameter logic [23:0] SLOT_GBA = 24'h80_0000,
    parameter logic [23:0] SLOT_SNES = 24'hc0_0000,
    parameter int          MAX_ROM_BYTES = 1_200_000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [3:0]  key_n,

    // K9G packet stream
    input  wire [9:0]  rx_dout,
    input  wire        rx_empty,
    output logic       rx_rd_en,
    output logic [7:0] tx_din,
    output logic       tx_wr_en,
    input  wire        tx_room,
    output logic       tx_commit,
    input  wire        link_activity,
    output wire        command_busy,

    // SD card
    output logic       sd_init_req,
    output logic       sd_rd_req,
    output logic       sd_wr_req,
    output logic [31:0] sd_lba,
    input  wire        sd_ready,
    input  wire        sd_busy,
    input  wire        sd_done,
    input  wire        sd_err,
    input  wire [7:0]  sd_err_code,
    input  wire        sd_sdhc,
    input  wire [7:0]  sd_rd_data,
    input  wire        sd_rd_valid,
    input  wire [8:0]  sd_wr_addr,
    output logic [7:0] sd_wr_data,

    // ROM loader
    output logic       loading,
    output logic [7:0] load_data,
    output logic       load_strobe,
    input  wire        loader_done,
    input  wire        loader_fail,
    input  wire [63:0] mapper_flags,

    // NES control
    output logic       nes_run,        // 0 holds the NES in reset
    output logic       menu_on,
    output logic [1:0] aspect,
    output logic       scanlines,
    output logic [11:0] joy1,
    output logic [11:0] joy2,

    // 720p text layer
    output logic [10:0] text_addr,
    output logic       text_we,
    output logic [7:0] text_wdata,
    input  wire [7:0]  text_rdata,

    // framebuffer read port
    output logic [15:0] fb_rd_addr,
    input  wire [5:0]  fb_rd_data,
    input  wire        fb_rd_valid,
    input  wire [15:0] fb_rd_addr_q,

    // SDRAM debug access (replaces the CPU port while mem_active)
    output logic       mem_active,
    output logic [21:0] mem_addr,
    output logic       mem_we,
    output logic       mem_oe,
    output logic [7:0] mem_din,
    input  wire [7:0]  mem_dout,
    input  wire        sdram_busy,

    // SDRAM clock phase
    output logic       ps_en,
    output logic       ps_incdec,
    input  wire        ps_done,

    // SPI flash / warm boot
    output logic       fl_go,
    output logic [2:0] fl_op,
    output logic [23:0] fl_addr,
    output logic [9:0] fl_len,
    input  wire        fl_done,
    input  wire [31:0] fl_info,
    input  wire [7:0]  fl_rd_data,
    input  wire        fl_rd_valid,
    input  wire [7:0]  fl_wr_idx,
    output logic       iprog_go,
    output logic [23:0] iprog_addr,
    output logic       icap_we,
    output logic [3:0] icap_idx,
    output logic [31:0] icap_word,
    output logic [4:0] icap_n,

    output logic [1:0] led,
    // Optional native loader takeover (unused by the NES and GB shells).
    output wire ext_native,output wire ext_load_req, input wire ext_load_done,ext_load_error,
    output wire [31:0] ext_rom_cluster,ext_rom_size,ext_fat_lba,ext_fat_size,
    output wire [31:0] ext_data_lba,ext_data_end,ext_rom_dir,ext_last_cluster,
    output wire [7:0] ext_spc,ext_nfats,
    input wire ext_running,
    output wire ext_command,output wire [7:0] ext_cmd,
    output wire [31:0] ext_arg0,ext_arg1,output wire [10:0] ext_payload_len,
    input wire [10:0] ext_packet_addr,output wire [7:0] ext_packet_data,
    input wire ext_reply_done,input wire [7:0] ext_reply_code,
    input wire [10:0] ext_reply_len,output wire [10:0] ext_reply_addr,
    input wire [7:0] ext_reply_data,input wire ext_busy,ext_failed,
    output wire ext_flush_req, input wire ext_flush_done,output wire ext_reset
);
    localparam int PAGE = 22;
    localparam int LIST_ROW = 3;
    localparam logic [3:0] MSG_TITLE = 0, MSG_RULE = 1, MSG_HELP1 = 2, MSG_HELP2 = 3,
                           MSG_NOSD = 4, MSG_NOLIB = 5, MSG_HOWTO1 = 6, MSG_HOWTO2 = 7,
                           MSG_EMPTY = 8, MSG_LOADING = 9, MSG_LOADFAIL = 10,
                           MSG_FOOTER = 11, MSG_READING = 12, MSG_SDERR = 13;
    localparam logic [4:0] MSG_NOCORE = 22;
    localparam logic [4:0] MSG_SETUP = 14, MSG_ASPECT = 15, MSG_SCAN = 18,
                           MSG_SETHELP1 = 20, MSG_SETHELP2 = 21;
    localparam logic [7:0] CMD_PING = 8'h01, CMD_PAD = 8'h02,
                           CMD_SD_INIT = 8'h10, CMD_SD_READ = 8'h11, CMD_SD_WRITE = 8'h12,
                           CMD_LIB_RELOAD = 8'h13,
                           CMD_LOAD_BEGIN = 8'h20, CMD_LOAD_DATA = 8'h21, CMD_LOAD_END = 8'h22,
                           CMD_MENU = 8'h30, CMD_SELECT = 8'h31, CMD_RESET = 8'h32,
                           CMD_SETTINGS = 8'h33,
                           CMD_FL_ID = 8'h60, CMD_FL_ERASE = 8'h61, CMD_FL_PROG = 8'h62,
                           CMD_FL_READ = 8'h63, CMD_REBOOT = 8'h64, CMD_FL_UNPROT = 8'h65,
                           CMD_ICAP_RAW = 8'h66,
                           CMD_FB_READ = 8'h40, CMD_TEXT_READ = 8'h41,
                           CMD_BIST = 8'h50, CMD_PHASE = 8'h51, CMD_MEM_READ = 8'h52;
    localparam int MS = CLK_HZ / 1000;

    // ------------------------------------------------------------------
    // Memories
    // ------------------------------------------------------------------
    (* rom_style = CORE_TYPE==4 ? "distributed" : "block" *) logic [7:0] msg_rom [0:2047];
    initial $readmemh(`K9_MENU_MEM, msg_rom);
    logic [10:0] msg_ra;
    logic [7:0] msg_rd;
    always_ff @(posedge clk) msg_rd <= msg_rom[msg_ra];

    (* ram_style = CORE_TYPE==4 ? "distributed" : "block" *) logic [7:0] pkt_mem [0:2047];
    logic        pk_we;
    logic [10:0] pk_wa, pk_ra;
    logic [7:0]  pk_wd, pk_rd;
    logic        sd_wr_mode;
    logic        fl_wr_mode;
    wire  [10:0] pk_ra_eff = sd_wr_mode ? 11'd16 + sd_wr_addr :
                             fl_wr_mode ? 11'd16 + fl_wr_idx :
                             ext_command ? ext_packet_addr : pk_ra;
    always_ff @(posedge clk) begin
        if (pk_we) pkt_mem[pk_wa] <= pk_wd;
        pk_rd <= pkt_mem[pk_ra_eff];
    end
    assign sd_wr_data = pk_rd;

    (* ram_style = CORE_TYPE==4 ? "distributed" : "block" *) logic [7:0] sec_mem [0:511];
    logic       sb_we;
    logic [8:0] sb_wa, sb_ra;
    logic [7:0] sb_wd, sb_rd;
    always_ff @(posedge clk) begin
        if (sb_we) sec_mem[sb_wa] <= sb_wd;
        sb_rd <= sec_mem[sb_ra];
    end

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    function automatic [19:0] bcd5(input [15:0] v);
        logic [35:0] s;
        s = {20'd0, v};
        for (int i = 0; i < 16; i++) begin
            for (int d = 0; d < 5; d++)
                if (s[16 + 4*d +: 4] >= 5) s[16 + 4*d +: 4] = s[16 + 4*d +: 4] + 4'd3;
            s = s << 1;
        end
        return s[35:16];
    endfunction

    // NES address that sdram_k9 folds onto 21-bit word w (inverse of fold()).
    function automatic [21:0] unfold(input [20:0] w);
        if (w[20:19] != 2'b11) unfold = {w[20:19], 1'b0, w[18:0]};
        else if (w[18]) unfold = {4'b1111, w[17:0]};
        else unfold = {2'b11, w[17], 2'b00, w[16:0]};
    endfunction

    function automatic [7:0] printable(input [7:0] c);
        return (c >= 8'h20 && c < 8'h7f) ? c : 8'h3f;
    endfunction

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------
    typedef enum logic [7:0] {
        ST_BOOT, ST_BOOT_TITLE, ST_SDINIT, ST_SDINIT_WAIT, ST_LIB, ST_LIB_HDR, ST_LIB_FOUND,
        ST_FAT_START, ST_FAT_SIG, ST_FAT_SUPER, ST_FAT_PART, ST_FAT_PTYPE, ST_FAT_PSTART,
        ST_FAT_VBR, ST_FAT_V1, ST_FAT_V2, ST_FAT_V3, ST_FAT_SHIFT, ST_FAT_DIRREAD,
        ST_FAT_DIRSCAN, ST_FAT_E0, ST_FAT_E1, ST_FAT_E2, ST_FAT_E3, ST_FAT_E4,
        SF_START, SF_WAIT,
        N_MOUNT, N_GEOM, N_TOTAL, N_FLAGS, N_BEGIN, N_READ, N_ENTRY, N_BYTE, N_PARSE,
        N_NEXT, N_CHAIN, N_CHAIN_DONE, N_END, N_INDEX, N_STORE,
        N_FAT, N_FAT_DONE, N_FAT_VALUE, N_ROM_NEXT, N_HEADER, N_HEADER_CHECK,
        N_VALIDATE, N_INDEX_READ, N_INDEX_WAIT, N_INDEX_WRITE,
        N_BOOT_ALLOC, N_BOOT_SCAN, N_BOOT_TEST, N_BOOT_DATA, N_BOOT_FAT,
        N_BOOT_FAT_EDIT, N_BOOT_FAT_WRITE, N_BOOT_DIR, N_BOOT_DIR_EDIT, N_BOOT_READY,
        SW_COPY, SW_COPY_WAIT, SW_COPY_WRITE,
        ST_FL_GO, ST_FL_WAIT, ST_FL_DONE, ST_REBOOT, ST_ICAP_LOAD,
        ST_BOOTREQ, ST_BOOTREQ_CHK, ST_BOOTREQ_IDX, ST_BOOTREQ_GO,
        ST_XCORE, ST_XCORE_SCAN, ST_XCORE_REQ, ST_XCORE_BOOT,
        SW_FILL, SW_ISSUE, SW_WAIT,
        ST_LIB_PAGES, ST_SHOW, ST_LIB_REPLY, ST_IDLE,
        ST_RX, ST_HDR, ST_HDR_WAIT, ST_EXEC,
        ST_CMD_DONE,
        ST_SDW_ISSUE, ST_SDW_WAIT, ST_SDW_DONE,
        ST_FEED, ST_FEED_WAIT, ST_LOAD_END_WAIT,
        ST_MOVE, ST_MOVE_PAGE, ST_MOVE_HL,
        ST_OPEN_MENU,
        ST_GAME, ST_GAME_ENTRY, ST_GAME_START, ST_GAME_SECTOR, ST_GAME_NEXT,
        ST_GAME_FINISH, ST_GAME_FAIL, ST_EXT_LOAD, ST_EXT_COMMAND,ST_EXT_FLUSH,ST_EXT_GUARD,
        ST_HOLD, ST_BIST_W, ST_BIST_R, ST_BIST_DONE,
        ST_PHASE, ST_PHASE_WAIT,
        // SD read subroutine
        SR_ISSUE, SR_WAIT,
        // painter
        P_FILL, P_MSG, P_MSG_WAIT, P_NUM, P_ENTRY, P_ENTRY_READ, P_ENTRY_NAME,
        P_ENTRY_NAME_WAIT, P_HL, P_HL_WAIT, P_BCD, P_BCD_STEP,
        N_NAME_CLEAR,N_NAME_LFN,N_NAME_SHORT,
        // render sequence
        R_START, R_STEP, S_START, S_STEP,
        // reply engine
        RP_START, RP_LEN1, RP_HDR, RP_PRE, RP_BULK, RP_BULK_WAIT, RP_COMMIT
    } state_t;

    state_t state = ST_BOOT;
    state_t sr_ret, p_ret, r_ret, rp_ret;
    logic ext_guarded=0;
    assign ext_flush_req=CORE_TYPE>=4&&(state==ST_EXT_FLUSH||state==ST_EXT_GUARD);

    logic [23:0] timer;
    logic [15:0] cnt;               // generic loop counter
    logic [3:0]  wait_cnt;

    // packet
    logic [10:0] pk_len;
    logic [7:0]  hdr [0:15];
    logic [3:0]  hdr_i;
    wire  [7:0]  cmd = hdr[3];
    wire  [31:0] arg0 = {hdr[11], hdr[10], hdr[9], hdr[8]};
    wire  [31:0] arg1 = {hdr[15], hdr[14], hdr[13], hdr[12]};
    logic [15:0] rx_good_cnt, rx_bad_cnt;

    // SD
    logic        sd_ok;
    logic [31:0] sr_lba;
    logic        sr_to_loader;
    logic        sr_err;
    logic [8:0]  sr_idx;
    logic [31:0] cache_lba;
    logic        cache_valid;

    // library
    logic        lib_valid;
    logic [15:0] game_count;
    logic [31:0] dir_lba;
    logic [31:0] lib_base;          // library start: 0, or the first sector of K9NES.LIB
    logic        lib_in_file;
    logic [31:0] boot_lba;          // boot request sector (relative), 0 = none
    logic        check_boot;
    // flash / cross-core
    state_t      fl_ret;
    logic        fl_to_sec;
    logic [7:0]  game_type;
    logic [23:0] xcore_slot;
    logic [31:0] sync_sh;
    // FPGA-generated SD sector write (boot requests)
    logic [9:0]  sw_i;
    logic        sw_request;
    logic [31:0] sw_lba;
    state_t      sw_ret;
    // FAT32 locator
    logic [31:0] part_lba, fat_data_lba, fat_root_lba, fat_size, fat_root_cl;
    logic [15:0] fat_reserved;
    logic [7:0]  fat_spc, fat_nfats;
    logic [2:0]  fat_shift;
    logic [2:0]  part_i;
    logic [7:0]  dir_sec;
    logic [4:0]  dir_ent;
    logic [15:0] file_cl_hi;
    // Native /rom index: the same 64-byte records as the legacy menu, but
    // offset 48 holds a FAT cluster instead of a contiguous library LBA.
    localparam int NATIVE_MAX = 512;
    (* ram_style = "block" *) logic [7:0] native_index [0:NATIVE_MAX*64-1];
    logic ni_we;
    logic [14:0] ni_wa, ni_ra;
    logic [7:0] ni_wd, ni_rd;
    always_ff @(posedge clk) begin
        if (ni_we) native_index[ni_wa] <= ni_wd;
        ni_rd <= native_index[ni_ra];
    end
    logic native_mode, native_root;
    logic [31:0] native_rom_cl, native_legacy_cl, native_boot_cl;
    logic [31:0] native_dir_cl, native_dir_lba, native_hops, native_last_cl;
    logic [31:0] native_total, native_fat_lba, native_fat_cl, native_next_cl;
    logic [31:0] native_file_cl;
    logic [7:0] native_file_sec;
    logic [7:0] native_entry [0:31];
    logic [5:0] native_byte;
    (* ram_style="distributed" *)logic [7:0] native_name [0:47];
    logic [5:0] native_name_i;
    logic [8:0] native_name_base;
    state_t native_name_ret;
    wire [8:0] native_name_pos=native_name_base+native_name_i;
    wire [5:0] native_name_off=native_name_i<5?1+native_name_i*2:
        native_name_i<11?14+(native_name_i-5)*2:28+(native_name_i-11)*2;
    logic [4:0] native_lfn_next;
    logic [7:0] native_lfn_sum;
    logic [7:0] native_short_sum;
    logic native_lfn_valid;
    logic [31:0] native_entry_cl, native_entry_size;
    logic [7:0] native_kind;
    logic native_snes_pass; // Append SNES after legacy entries, preserving old-core boot indices.
    generate if(CORE_TYPE>=4)begin:native_name_ram
        logic name_we;logic [5:0]name_wa;logic [7:0]name_wd;
        always_comb begin
            name_we=0;name_wa=native_name_i;name_wd=0;
            case(state)
                N_NAME_CLEAR:name_we=1;
                N_NAME_LFN:begin
                    name_we=native_name_pos<48;name_wa=native_name_pos[5:0];
                    name_wd=native_entry[native_name_off+1]==0 ? native_entry[native_name_off] :
                        native_entry[native_name_off+1]==8'hff ? 0 : "?";
                end
                N_NAME_SHORT:begin
                    name_we=1;name_wd=native_entry[native_name_i]==" " ? 0 : native_entry[native_name_i];
                end
            endcase
        end
        always_ff @(posedge clk)if(name_we)native_name[name_wa]<=name_wd;
    end endgenerate
    logic [31:0] native_free_lba, native_alloc_cl;
    logic [8:0] native_free_offset;
    logic native_have_slot;
    logic [1:0] native_fat_copy;
    logic [8:0] native_copy_i;
    logic [14:0] native_index_base;
    logic native_trainer;
    state_t native_fat_ret;

    function automatic [31:0] native_lba(input [31:0] cluster);
        return fat_data_lba + ((cluster - 32'd2) << fat_shift);
    endfunction
    function automatic [7:0] upper(input [7:0] c);
        return c >= "a" && c <= "z" ? c - 8'd32 : c;
    endfunction
    function automatic [7:0] native_checksum();
        logic [7:0] value;
        value = 0;
        for (int i = 0; i < 11; i++)
            value = {value[0], value[7:1]} + native_entry[i];
        return value;
    endfunction
    // 4-byte little-endian fetch from the sector buffer
    logic [8:0]  f_addr;
    logic [31:0] f_val;
    logic [1:0]  f_k;
    state_t      f_ret;
    logic [15:0] cursor, page_base, page_index, page_total, last_page_base;
    logic [15:0] new_cursor, old_cursor;
    logic [15:0] cur_game;
    logic        game_valid;
    logic [15:0] sel_game;
    logic        lib_reply;

    // loader
    logic [31:0] rom_lba, rom_size, load_left;
    wire [31:0] source_pos = rom_size - load_left;
    logic [31:0] load_expect;
    logic [10:0] feed_i, feed_n;
    logic [1:0]  feed_phase;
    logic        load_error;
    logic        net_loading;

    // painter
    logic [4:0]  p_row, p_row_end;
    logic [5:0]  p_col;
    logic [4:0]  p_msg;
    logic        settings_on;
    logic        set_item;
    logic        rx_settings_reply;
    logic [7:0]  p_char;
    logic        p_first;
    logic [2:0]  p_digits;
    logic        p_zero;
    logic        p_on;
    logic [15:0] p_idx;
    logic [19:0] p_bcd;
    logic [15:0] bcd_input;
    logic [35:0] bcd_shift;
    logic [4:0] bcd_left;
    logic [35:0] bcd_adjust,bcd_next;
    always_comb begin
        bcd_adjust=bcd_shift;
        for(int digit=0;digit<5;digit++)
            if(bcd_shift[16+4*digit+:4]>=5)
                bcd_adjust[16+4*digit+:4]=bcd_shift[16+4*digit+:4]+4'd3;
        bcd_next={bcd_adjust[34:0],1'b0};
    end
    logic        p_name_end;

    // render
    logic [4:0]  r_step;
    logic [4:0]  r_line;

    // reply
    logic [7:0]  rp_cmd, rp_result;
    logic [7:0]  rp_pre [0:15];
    logic [4:0]  rp_pre_len;
    logic [3:0]  rp_src;
    logic [10:0] rp_bulk_len;
    logic [15:0] rp_base;
    logic [10:0] rp_i;
    localparam logic [3:0] SRC_NONE = 0, SRC_STATUS = 1, SRC_SEC = 2, SRC_FB = 3,
                           SRC_TEXT = 4, SRC_MEM = 5;
    wire  [15:0] rp_total = 16'd8 + rp_pre_len + rp_bulk_len;

    // input
    logic [11:0] joy_net1, joy_net2;
    wire [11:0] joy_all1 = joy_net1;
    wire [11:0] joy_all2 = joy_net2;
    // Above 67.1MHz the old fixed widths truncate one-second/half-second
    // limits. Preserve legacy widths and grow only for faster profiles.
    localparam integer HALF_TIMER_BITS = $clog2(CLK_HZ/2+1)>25 ? $clog2(CLK_HZ/2+1) : 25;
    localparam integer SECOND_TIMER_BITS = $clog2(CLK_HZ)>26 ? $clog2(CLK_HZ) : 26;
    logic [HALF_TIMER_BITS-1:0] pad_timer;
    logic [15:0] key_div;
    logic [3:0]  key_s0, key_s1, keys;
    logic [11:0] mb_prev;
    logic [25:0] rep_timer;
    logic [HALF_TIMER_BITS-1:0] hot_timer;
    logic        ev_up, ev_down, ev_left, ev_right, ev_a, ev_b, ev_menu, ev_sel;
    logic [3:0]  keys_prev;

    // self test / phase / hold
    logic [20:0] bist_n, bist_i;
    logic        bist_full;
    logic [15:0] lfsr, bist_seed;
    logic [31:0] bist_errors, bist_first;
    logic [7:0]  bist_exp, bist_got;
    logic [15:0] phase;
    logic [15:0] phase_steps;
    logic        hold_nes;
    assign ext_reset=CORE_TYPE==4&&hold_nes;
    logic [31:0] uptime;
    logic [SECOND_TIMER_BITS-1:0] sec_div;

    wire [11:0] key_joy = {2'b00, 2'b00, 2'b00, keys[2], keys[1], 2'b00, keys[0], keys[3]};
    wire [11:0] mb = joy_all1 | key_joy;
    wire [11:0] pressed = mb & ~mb_prev;

    assign joy1 = menu_on ? 12'd0 : joy_all1;
    assign joy2 = menu_on ? 12'd0 : joy_all2;
    assign nes_run = game_valid && !hold_nes && !mem_active;
    assign ext_load_req = CORE_TYPE == 4 && state == ST_EXT_LOAD;
    assign ext_native=native_mode;
    assign ext_rom_cluster=rom_lba; assign ext_rom_size=rom_size;
    assign ext_fat_lba=native_fat_lba; assign ext_fat_size=fat_size;
    assign ext_data_lba=fat_data_lba; assign ext_data_end=part_lba+native_total;
    assign ext_rom_dir=native_rom_cl; assign ext_last_cluster=native_last_cl;
    assign ext_spc=fat_spc; assign ext_nfats=fat_nfats;
    assign ext_command=CORE_TYPE==4 && state==ST_EXT_COMMAND;
    assign ext_cmd=cmd;assign ext_arg0=arg0;assign ext_arg1=arg1;
    assign ext_payload_len=pk_len-16;assign ext_packet_data=pk_rd;
    assign ext_reply_addr=rp_i;
    assign command_busy = state != ST_IDLE;
    assign rx_rd_en = state == ST_RX && !rx_empty;

    // Status block (48 bytes)
    logic [7:0] status_byte;
    always_comb begin
        logic [7:0] i;
        i = rp_i[7:0];
        status_byte = 8'h00;
        case (i)
            0: status_byte = 8'd1;
            1: status_byte = loading ? 8'd3 : (menu_on || !game_valid) ? 8'd1 : 8'd2;
            2: status_byte = {5'd0, sd_err, sd_sdhc, sd_ready};
            3: status_byte = sd_err_code;
            4: status_byte = game_count[7:0];   5: status_byte = game_count[15:8];
            6: status_byte = cursor[7:0];       7: status_byte = cursor[15:8];
            8: status_byte = game_valid ? cur_game[7:0] : 8'hff;
            9: status_byte = game_valid ? cur_game[15:8] : 8'hff;
            10: status_byte = {7'd0, lib_valid};
            11: status_byte = {5'd0, load_error | (CORE_TYPE==4 && ext_failed), loader_fail, loader_done};
            12: status_byte = mapper_flags[7:0];   13: status_byte = mapper_flags[15:8];
            14: status_byte = mapper_flags[23:16]; 15: status_byte = mapper_flags[31:24];
            16: status_byte = mapper_flags[39:32]; 17: status_byte = mapper_flags[47:40];
            18: status_byte = mapper_flags[55:48]; 19: status_byte = mapper_flags[63:56];
            20: status_byte = phase[7:0];       21: status_byte = phase[15:8];
            22: status_byte = joy_all1[7:0];    23: status_byte = {4'd0, joy_all1[11:8]};
            24: status_byte = joy_all2[7:0];    25: status_byte = {4'd0, joy_all2[11:8]};
            26: status_byte = rx_good_cnt[7:0]; 27: status_byte = rx_good_cnt[15:8];
            28: status_byte = rx_bad_cnt[7:0];  29: status_byte = rx_bad_cnt[15:8];
            30: status_byte = BUILD_ID[7:0];    31: status_byte = BUILD_ID[15:8];
            32: status_byte = BUILD_ID[23:16];  33: status_byte = BUILD_ID[31:24];
            34: status_byte = uptime[7:0];      35: status_byte = uptime[15:8];
            36: status_byte = uptime[23:16];    37: status_byte = uptime[31:24];
            38: status_byte = {6'd0, sdram_busy, menu_on};
            39: status_byte = {4'd0, keys};
            40: status_byte = lib_base[7:0];    41: status_byte = lib_base[15:8];
            42: status_byte = lib_base[23:16];  43: status_byte = lib_base[31:24];
            44: status_byte = {5'd0, 1'b1, native_mode, lib_in_file};
            45: status_byte = {4'd0, settings_on, scanlines, aspect};
            46: status_byte = 8'h47;
            47: status_byte = 8'h34;
            default: status_byte = 8'h00;
        endcase
    end

    // Reply helper: header + up to 16 prefix bytes + bulk source.
    task automatic reply(input [7:0] result, input [4:0] pre_len, input [3:0] src,
                         input [10:0] bulk_len, input state_t ret);
        rp_cmd <= cmd | 8'h80;
        rp_result <= result;
        rp_pre_len <= pre_len;
        rp_src <= src;
        rp_bulk_len <= bulk_len;
        rp_ret <= ret;
        state <= RP_START;
    endtask

    always_ff @(posedge clk) begin
        tx_wr_en <= 0;
        tx_commit <= 0;
        pk_we <= 0;
        sb_we <= 0;
        text_we <= 0;
        load_strobe <= 0;
        ps_en <= 0;
        ni_we <= 0;

        if (rst) begin
            state <= ST_BOOT;
            timer <= 0;
            sd_init_req <= 0;
            sd_rd_req <= 0;
            sd_wr_req <= 0;
            sd_wr_mode <= 0;
            sd_ok <= 0;
            cache_valid <= 0;
            lib_valid <= 0;
            lib_base <= 0;
            lib_in_file <= 0;
            game_count <= 0;
            cursor <= 0;
            page_base <= 0;
            page_index <= 0;
            page_total <= 1;
            last_page_base <= 0;
            game_valid <= 0;
            cur_game <= 16'hffff;
            loading <= 0;
            net_loading <= 0;
            load_error <= 0;
            menu_on <= 1;
            lib_reply <= 0;
            settings_on <= 0;
            set_item <= 0;
            fl_go <= 0;
            fl_wr_mode <= 0;
            fl_to_sec <= 0;
            iprog_go <= 0;
            icap_we <= 0;
            icap_n <= 0;
            check_boot <= 0;
            boot_lba <= 0;
            native_mode <= 0;
            native_trainer <= 0;
            rx_settings_reply <= 0;
            aspect <= 0;
            scanlines <= 0;
            ev_sel <= 0;
            joy_net1 <= 0;
            joy_net2 <= 0;
            pad_timer <= 0;
            mb_prev <= 0;
            ev_up <= 0; ev_down <= 0; ev_left <= 0; ev_right <= 0;
            ev_a <= 0; ev_b <= 0; ev_menu <= 0;
            hot_timer <= 0;
            keys <= 0;
            keys_prev <= 0;
            mem_active <= 0;
            mem_we <= 0;
            mem_oe <= 0;
            hold_nes <= 0;
            phase <= 0;
            rx_good_cnt <= 0;
            rx_bad_cnt <= 0;
            uptime <= 0;
            sec_div <= 0;
            led <= 0;
        end else begin
            // ----------------------------------------------------------
            // Housekeeping: uptime, keys, joypad timeout, menu events
            // ----------------------------------------------------------
            if (sec_div == SECOND_TIMER_BITS'(CLK_HZ - 1)) begin
                sec_div <= 0;
                uptime <= uptime + 1'b1;
            end else sec_div <= sec_div + 1'b1;

            key_div <= key_div + 1'b1;
            if (key_div == 0) begin
                key_s0 <= ~key_n;
                key_s1 <= key_s0;
                if (key_s0 == key_s1) keys <= key_s1;
            end

            if (pad_timer == HALF_TIMER_BITS'(CLK_HZ / 2)) begin
                joy_net1 <= 0;
                joy_net2 <= 0;
            end else pad_timer <= pad_timer + 1'b1;

            mb_prev <= mb;
            keys_prev <= keys;
            if (menu_on) begin
                if (pressed[7:4] != 0) rep_timer <= 0;
                else if (mb[7:4] != 0) rep_timer <= rep_timer + 1'b1;
                if (pressed[4]) ev_up <= 1;
                if (pressed[5]) ev_down <= 1;
                if (pressed[6]) ev_left <= 1;
                if (pressed[7]) ev_right <= 1;
                if (pressed[7:4] == 0 && rep_timer == 26'(CLK_HZ / 1000 * 400)) begin
                    rep_timer <= 26'(CLK_HZ / 1000 * (400 - 70));
                    if (mb[4]) ev_up <= 1;
                    if (mb[5]) ev_down <= 1;
                    if (mb[6]) ev_left <= 1;
                    if (mb[7]) ev_right <= 1;
                end
                if (pressed[0] || pressed[3]) ev_a <= 1;
                if (pressed[1]) ev_b <= 1;
                if (pressed[2]) ev_sel <= 1;
                hot_timer <= 0;
                ev_menu <= 0;
            end else begin
                ev_up <= 0; ev_down <= 0; ev_left <= 0; ev_right <= 0;
                ev_a <= 0; ev_b <= 0; ev_sel <= 0;
                if (joy_all1[2] && joy_all1[3]) begin
                    if (hot_timer == HALF_TIMER_BITS'(CLK_HZ / 2)) ev_menu <= 1;
                    else hot_timer <= hot_timer + 1'b1;
                end else hot_timer <= 0;
                if (keys[0] && !keys_prev[0]) ev_menu <= 1;
            end

            fl_go <= 0;
            if (fl_rd_valid && fl_to_sec) begin
                sb_we <= 1;
                sb_wa <= sr_idx;
                sb_wd <= fl_rd_data;
                sr_idx <= sr_idx + 1'b1;
            end

            // SD read data routing
            if (sd_rd_valid) begin
                if (sr_to_loader) begin
                    if (load_left != 0) begin
                        load_data <= native_mode && CORE_TYPE == 1 && source_pos == 6
                                     ? sd_rd_data & 8'hfb : sd_rd_data;
                        load_strobe <= !(native_mode && CORE_TYPE == 1 && native_trainer &&
                                         source_pos >= 16 && source_pos < 528);
                        load_left <= load_left - 1'b1;
                    end
                end else begin
                    sb_we <= 1;
                    sb_wa <= sr_idx;
                    sb_wd <= sd_rd_data;
                    sr_idx <= sr_idx + 1'b1;
                end
            end

            led[0] <= game_valid ? !menu_on : uptime[0];
            led[1] <= link_activity;

            // ----------------------------------------------------------
            // Main state machine
            // ----------------------------------------------------------
            case (state)
                ST_BOOT: begin
                    timer <= timer + 1'b1;
                    // Clear the whole text layer, then wait for the SDRAM.
                    text_addr <= timer[10:0];
                    text_wdata <= 8'h20;
                    text_we <= !timer[11];
                    if (timer[11] && !sdram_busy && timer > 24'(MS * 20)) begin
                        p_row <= 0; p_col <= 0; p_msg <= MSG_TITLE;
                        p_ret <= ST_BOOT_TITLE;
                        state <= P_MSG;
                    end
                end
                ST_BOOT_TITLE: begin
                    p_row <= 1; p_msg <= MSG_RULE;
                    p_ret <= ST_SDINIT;
                    state <= P_MSG;
                end

                ST_SDINIT: begin
                    sd_init_req <= 1;
                    if (sd_busy) begin
                        sd_init_req <= 0;
                        state <= ST_SDINIT_WAIT;
                    end
                end
                ST_SDINIT_WAIT: if (sd_done) begin
                    sd_ok <= !sd_err;
                    cache_valid <= 0;
                    state <= ST_LIB;
                end

                // Locate the game library: a K9NESLIB header in LBA 0 (dedicated
                // card), else the file K9NES.LIB in the root directory of the
                // first FAT32 partition (or of a partitionless FAT32 card).
                // The file must be contiguous; host/k9game.py allocates it so.
                ST_LIB: begin
                    lib_valid <= 0;
                    game_count <= 0;
                    lib_base <= 0;
                    lib_in_file <= 0;
                    native_mode <= 0;
                    check_boot <= 0;
                    boot_lba <= 0;
                    if (!sd_ok) begin
                        state <= ST_LIB_PAGES;
                    end else begin
                        sr_lba <= 0;
                        sr_to_loader <= 0;
                        sr_ret <= ST_LIB_HDR;
                        cnt <= 0;
                        wait_cnt <= 0;
                        state <= SR_ISSUE;
                    end
                end
                ST_LIB_HDR: begin
                    // Fetch header bytes 0..19 one at a time (2-cycle latency).
                    if (sr_err) begin
                        state <= ST_LIB_PAGES;
                    end else if (wait_cnt == 0) begin
                        sb_ra <= cnt[8:0];
                        wait_cnt <= 2;
                    end else if (wait_cnt != 1) begin
                        wait_cnt <= wait_cnt - 1'b1;
                    end else begin
                        wait_cnt <= 0;
                        cnt <= cnt + 1'b1;
                        case (cnt)
                            0: lib_valid <= sb_rd == "K";
                            1: lib_valid <= lib_valid && sb_rd == "9";
                            2: lib_valid <= lib_valid && sb_rd == "N";
                            3: lib_valid <= lib_valid && sb_rd == "E";
                            4: lib_valid <= lib_valid && sb_rd == "S";
                            5: lib_valid <= lib_valid && sb_rd == "L";
                            6: lib_valid <= lib_valid && sb_rd == "I";
                            7: lib_valid <= lib_valid && sb_rd == "B";
                            8: lib_valid <= lib_valid && sb_rd == 8'd1;
                            12: game_count[7:0] <= sb_rd;
                            13: game_count[15:8] <= sb_rd;
                            14, 15: lib_valid <= lib_valid && sb_rd == 0;  // count < 65536
                            16: dir_lba[7:0] <= sb_rd;
                            17: dir_lba[15:8] <= sb_rd;
                            18: dir_lba[23:16] <= sb_rd;
                            19: dir_lba[31:24] <= sb_rd;
                            32: boot_lba[7:0] <= sb_rd;
                            33: boot_lba[15:8] <= sb_rd;
                            34: boot_lba[23:16] <= sb_rd;
                            35: boot_lba[31:24] <= sb_rd;
                            default: ;
                        endcase
                        if (cnt == 35) state <= ST_LIB_FOUND;
                    end
                end
                ST_LIB_FOUND: begin
                    if (lib_valid) begin
                        dir_lba <= dir_lba + lib_base;
                        check_boot <= boot_lba != 0 && !lib_reply;
                        boot_lba <= boot_lba == 0 ? 32'd0 : boot_lba + lib_base;
                        state <= ST_LIB_PAGES;
                    end else if (!lib_in_file) begin
                        state <= ST_FAT_START;      // sec_buf still holds LBA 0
                    end else begin
                        state <= ST_LIB_PAGES;
                    end
                end

                ST_FAT_START: begin
                    f_addr <= 9'd508; f_ret <= ST_FAT_SIG; state <= SF_START;
                end
                ST_FAT_SIG: begin
                    if (f_val[31:16] != 16'haa55) state <= ST_LIB_PAGES;
                    else begin f_addr <= 9'd82; f_ret <= ST_FAT_SUPER; state <= SF_START; end
                end
                ST_FAT_SUPER: begin
                    part_i <= 0;
                    if (f_val == 32'h3354_4146) begin       // "FAT3": FAT32 boot sector in LBA 0
                        part_lba <= 0;
                        state <= ST_FAT_VBR;
                    end else state <= ST_FAT_PART;
                end
                ST_FAT_PART: begin
                    if (part_i == 4) state <= ST_LIB_PAGES;
                    else begin
                        f_addr <= 9'(446 + 16 * part_i + 4);
                        f_ret <= ST_FAT_PTYPE;
                        state <= SF_START;
                    end
                end
                ST_FAT_PTYPE: begin
                    if (f_val[7:0] == 8'h0b || f_val[7:0] == 8'h0c) begin
                        f_addr <= 9'(446 + 16 * part_i + 8);
                        f_ret <= ST_FAT_PSTART;
                        state <= SF_START;
                    end else begin
                        part_i <= part_i + 1'b1;
                        state <= ST_FAT_PART;
                    end
                end
                ST_FAT_PSTART: begin
                    part_lba <= f_val;
                    sr_lba <= f_val;
                    sr_ret <= ST_FAT_VBR;
                    state <= SR_ISSUE;
                end
                ST_FAT_VBR: begin
                    if (sr_err) state <= ST_LIB_PAGES;
                    else begin f_addr <= 9'd13; f_ret <= ST_FAT_V1; state <= SF_START; end
                end
                ST_FAT_V1: begin
                    fat_spc <= f_val[7:0];
                    fat_reserved <= f_val[23:8];
                    fat_nfats <= f_val[31:24];
                    f_addr <= 9'd36; f_ret <= ST_FAT_V2; state <= SF_START;
                end
                ST_FAT_V2: begin
                    fat_size <= f_val;
                    f_addr <= 9'd44; f_ret <= ST_FAT_V3; state <= SF_START;
                end
                ST_FAT_V3: begin
                    fat_root_cl <= f_val;
                    fat_data_lba <= part_lba + fat_reserved +
                                    (fat_nfats == 8'd2 ? {fat_size[30:0], 1'b0} : fat_size);
                    fat_shift <= 0;
                    if (fat_spc == 0 || fat_nfats == 0 || f_val < 2) state <= ST_LIB_PAGES;
                    else state <= ST_FAT_SHIFT;
                end
                ST_FAT_SHIFT: begin
                    if ((8'd1 << fat_shift) == fat_spc) begin
                        fat_root_lba <= fat_data_lba + ((fat_root_cl - 32'd2) << fat_shift);
                        dir_sec <= 0;
                        state <= N_MOUNT;
                    end else if (fat_shift == 7) state <= ST_LIB_PAGES;
                    else fat_shift <= fat_shift + 1'b1;
                end
                ST_FAT_DIRREAD: begin
                    // scan the first cluster of the root directory
                    if (dir_sec == fat_spc) state <= ST_LIB_PAGES;
                    else begin
                        sr_lba <= fat_root_lba + dir_sec;
                        sr_ret <= ST_FAT_DIRSCAN;
                        dir_ent <= 0;
                        state <= SR_ISSUE;
                    end
                end
                ST_FAT_DIRSCAN: begin
                    if (sr_err) state <= ST_LIB_PAGES;
                    else if (dir_ent == 16) begin
                        dir_sec <= dir_sec + 1'b1;
                        state <= ST_FAT_DIRREAD;
                    end else begin
                        f_addr <= {dir_ent[3:0], 5'd0};
                        f_ret <= ST_FAT_E0;
                        state <= SF_START;
                    end
                end
                ST_FAT_E0: begin
                    if (f_val[7:0] == 8'h00) state <= ST_LIB_PAGES;          // end of directory
                    else if (f_val == 32'h454e_394b) begin                   // "K9NE"
                        f_addr <= {dir_ent[3:0], 5'd4}; f_ret <= ST_FAT_E1; state <= SF_START;
                    end else begin
                        dir_ent <= dir_ent + 1'b1; state <= ST_FAT_DIRSCAN;
                    end
                end
                ST_FAT_E1: begin
                    if (f_val == 32'h2020_2053) begin                        // "S   "
                        f_addr <= {dir_ent[3:0], 5'd8}; f_ret <= ST_FAT_E2; state <= SF_START;
                    end else begin
                        dir_ent <= dir_ent + 1'b1; state <= ST_FAT_DIRSCAN;
                    end
                end
                ST_FAT_E2: begin
                    // "LIB" and an attribute that is neither a directory nor a label
                    if (f_val[23:0] == 24'h42_494c && (f_val[31:24] & 8'h18) == 0) begin
                        f_addr <= {dir_ent[3:0], 5'd20}; f_ret <= ST_FAT_E3; state <= SF_START;
                    end else begin
                        dir_ent <= dir_ent + 1'b1; state <= ST_FAT_DIRSCAN;
                    end
                end
                ST_FAT_E3: begin
                    file_cl_hi <= f_val[15:0];
                    f_addr <= {dir_ent[3:0], 5'd26}; f_ret <= ST_FAT_E4; state <= SF_START;
                end
                ST_FAT_E4: begin
                    if ({file_cl_hi, f_val[15:0]} < 2) state <= ST_LIB_PAGES;
                    else begin
                        lib_base <= fat_data_lba + (({file_cl_hi, f_val[15:0]} - 32'd2) << fat_shift);
                        sr_lba <= fat_data_lba + (({file_cl_hi, f_val[15:0]} - 32'd2) << fat_shift);
                        lib_in_file <= 1;
                        sr_ret <= ST_LIB_HDR;
                        cnt <= 0;
                        wait_cnt <= 0;
                        state <= SR_ISSUE;
                    end
                end

                // FAT32 native directory scanner. Directory and ROM cluster
                // chains are followed through FAT1; no contiguous-file assumption.
                N_MOUNT: begin
                    f_addr <= 9'd11; f_ret <= N_GEOM; state <= SF_START;
                end
                N_GEOM: begin
                    if (f_val[15:0] != 512 || fat_reserved == 0 ||
                        (fat_nfats != 1 && fat_nfats != 2) || fat_size == 0)
                        state <= ST_LIB_PAGES;
                    else begin f_addr <= 9'd32; f_ret <= N_TOTAL; state <= SF_START; end
                end
                N_TOTAL: begin
                    native_total <= f_val;
                    native_fat_lba <= part_lba + fat_reserved;
                    native_last_cl <= ((f_val - fat_reserved - (fat_nfats == 2 ? fat_size << 1 : fat_size)) >> fat_shift) + 1;
                    f_addr <= 9'd40; f_ret <= N_FLAGS; state <= SF_START;
                end
                N_FLAGS: begin
                    if (f_val[7] || native_total <= fat_data_lba - part_lba ||
                        fat_root_cl < 2 || fat_root_cl > native_last_cl ||
                        ((native_last_cl >> 7) >= fat_size)) state <= ST_LIB_PAGES;
                    else begin
                        native_root <= 1;
                        native_mode <= 0;
                        native_rom_cl <= 0; native_legacy_cl <= 0; native_boot_cl <= 0;
                        native_dir_cl <= fat_root_cl;
                        native_have_slot <= 0;
                        native_hops <= 0;
                        state <= N_BEGIN;
                    end
                end
                N_BEGIN: begin
                    native_dir_lba <= native_lba(native_dir_cl);
                    dir_sec <= 0;
                    native_lfn_valid <= 0;
                    state <= N_READ;
                end
                N_READ: begin
                    if (dir_sec == fat_spc) begin
                        native_fat_cl <= native_dir_cl;
                        native_fat_ret <= N_CHAIN_DONE;
                        state <= N_FAT;
                    end else begin
                        sr_lba <= native_dir_lba + dir_sec;
                        sr_to_loader <= 0; sr_ret <= N_ENTRY;
                        dir_ent <= 0;
                        state <= SR_ISSUE;
                    end
                end
                N_ENTRY: begin
                    if (sr_err) begin lib_valid <= 0; state <= ST_LIB_PAGES; end
                    else if (dir_ent == 16) begin dir_sec <= dir_sec + 1'b1; state <= N_READ; end
                    else begin
                        native_byte <= 0; native_short_sum<=0; sb_ra <= {dir_ent[3:0], 5'd0};
                        wait_cnt <= 1; state <= N_BYTE;
                    end
                end
                N_BYTE: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        native_entry[native_byte] <= sb_rd;
                        // One byte arrives at a time already. Avoid chaining
                        // eleven dependent rotate/adds into the menu FSM.
                        if(CORE_TYPE>=4&&native_byte<11)
                            native_short_sum<={native_short_sum[0],native_short_sum[7:1]}+sb_rd;
                        if (native_byte == 31) state <= N_PARSE;
                        else begin
                            native_byte <= native_byte + 1'b1;
                            sb_ra <= sb_ra + 1'b1; wait_cnt <= 1;
                        end
                    end
                end
                N_PARSE: begin : parse_native_entry
                    logic [31:0] cluster, size;
                    logic [7:0] kind, checksum;
                    integer pos, off, ordinal;
                    cluster = {4'd0, native_entry[21][3:0], native_entry[20], native_entry[27], native_entry[26]};
                    size = {native_entry[31], native_entry[30], native_entry[29], native_entry[28]};
                    kind = 0;
                    checksum = CORE_TYPE>=4?native_short_sum:native_checksum();
                    if (upper(native_entry[8]) == "N" && upper(native_entry[9]) == "E" && upper(native_entry[10]) == "S") kind = 1;
                    if (upper(native_entry[8]) == "G" && upper(native_entry[9]) == "B") begin
                        if (native_entry[10] == " ") kind = 2;
                        if (upper(native_entry[10]) == "C") kind = 3;
                        if (upper(native_entry[10]) == "A") kind = 4;
                    end
                    if (upper(native_entry[8]) == "S" &&
                        ((upper(native_entry[9]) == "F" && upper(native_entry[10]) == "C") ||
                         (upper(native_entry[9]) == "M" && upper(native_entry[10]) == "C"))) kind = 5;
                    state <= N_NEXT;
                    if (native_root && !native_have_slot &&
                        (native_entry[0] == 0 || native_entry[0] == 8'he5)) begin
                        native_have_slot <= 1;
                        native_free_lba <= native_dir_lba + dir_sec;
                        native_free_offset <= {dir_ent[3:0], 5'd0};
                    end
                    if (native_entry[0] == 0) state <= N_END;
                    else if (native_entry[0] == 8'he5) native_lfn_valid <= 0;
                    else if (native_entry[11] == 8'h0f) begin
                        ordinal = native_entry[0] & 8'h1f;
                        if (ordinal >= 1 && ordinal <= 20 && native_entry[12] == 0 &&
                            native_entry[26] == 0 && native_entry[27] == 0 &&
                            (native_entry[0][6] || (native_lfn_valid &&
                             ordinal == native_lfn_next && native_entry[13] == native_lfn_sum))) begin
                            if (native_entry[0][6]) begin
                                if(CORE_TYPE<4)for (int i = 0; i < 48; i++) native_name[i] <= 0;
                                native_lfn_sum <= native_entry[13];
                            end
                            native_lfn_valid <= 1;
                            native_lfn_next <= 5'(ordinal - 1);
                            if(CORE_TYPE>=4)begin
                                native_name_i<=0;native_name_base<=(ordinal-1)*13;
                                native_name_ret<=N_NAME_LFN;
                                state<=native_entry[0][6]?N_NAME_CLEAR:N_NAME_LFN;
                            end else for (int i = 0; i < 13; i++) begin
                                pos = (ordinal - 1) * 13 + i;
                                off = i < 5 ? 1 + i * 2 : i < 11 ? 14 + (i - 5) * 2 : 28 + (i - 11) * 2;
                                if (pos < 48) native_name[pos] <= native_entry[off + 1] == 0
                                    ? native_entry[off] : native_entry[off + 1] == 8'hff ? 0 : "?";
                            end
                        end else native_lfn_valid <= 0;
                    end else begin
                        native_lfn_valid <= 0;
                        if (native_root) begin
                            // Fixed short names also exist when Windows creates LFNs.
                            if ((native_entry[11] & 8'h16) == 8'h10 &&
                                upper(native_entry[0]) == "R" && upper(native_entry[1]) == "O" && upper(native_entry[2]) == "M" &&
                                {native_entry[3], native_entry[4], native_entry[5], native_entry[6], native_entry[7], native_entry[8], native_entry[9], native_entry[10]} == 64'h2020202020202020)
                                native_rom_cl <= cluster;
                            if ((native_entry[11] & 8'h18) == 0 &&
                                {native_entry[0], native_entry[1], native_entry[2], native_entry[3], native_entry[4], native_entry[5], native_entry[6], native_entry[7], native_entry[8], native_entry[9], native_entry[10]} == "K9NES   LIB") native_legacy_cl <= cluster;
                            if ((native_entry[11] & 8'h19) == 0 && size >= 512 &&
                                {native_entry[0], native_entry[1], native_entry[2], native_entry[3], native_entry[4], native_entry[5], native_entry[6], native_entry[7], native_entry[8], native_entry[9], native_entry[10]} == "K9BOOT  REQ") native_boot_cl <= cluster;
                        end else if ((native_entry[11] & 8'h1e) == 0 && kind != 0 &&
                                     size >= 16 && cluster >= 2 && cluster <= native_last_cl && game_count < NATIVE_MAX &&
                                     ((kind == 5) == native_snes_pass)) begin
                            native_entry_cl <= cluster; native_entry_size <= size; native_kind <= kind;
                            if (!(native_lfn_valid && native_lfn_next == 0 && native_lfn_sum == checksum)) begin
                                if(CORE_TYPE<4)begin
                                    for (int i = 0; i < 48; i++) native_name[i] <= 0;
                                    for (int i = 0; i < 8; i++) native_name[i] <= native_entry[i] == " " ? 0 : native_entry[i];
                                end
                            end
                            cnt <= 0;
                            if(CORE_TYPE>=4&&!(native_lfn_valid&&native_lfn_next==0&&native_lfn_sum==checksum))begin
                                native_name_i<=0;native_name_ret<=N_NAME_SHORT;state<=N_NAME_CLEAR;
                            end else state <= N_STORE;
                        end
                    end
                end
                N_NAME_CLEAR:begin
                    if(native_name_i==47)begin native_name_i<=0;state<=native_name_ret;end
                    else native_name_i<=native_name_i+1'b1;
                end
                N_NAME_LFN:begin
                    if(native_name_i==12)state<=N_NEXT;else native_name_i<=native_name_i+1'b1;
                end
                N_NAME_SHORT:begin
                    if(native_name_i==7)state<=N_STORE;else native_name_i<=native_name_i+1'b1;
                end
                N_STORE: begin
                    ni_we <= 1; ni_wa <= {game_count[8:0], cnt[5:0]};
                    ni_wd <= 0;
                    if (cnt < 48) ni_wd <= native_name[cnt[5:0]];
                    case (cnt)
                        48: ni_wd <= native_entry_cl[7:0]; 49: ni_wd <= native_entry_cl[15:8];
                        50: ni_wd <= native_entry_cl[23:16]; 51: ni_wd <= native_entry_cl[31:24];
                        52: ni_wd <= native_entry_size[7:0]; 53: ni_wd <= native_entry_size[15:8];
                        54: ni_wd <= native_entry_size[23:16]; 55: ni_wd <= native_entry_size[31:24];
                        60: ni_wd <= native_kind;
                        default: ;
                    endcase
                    cnt <= cnt + 1'b1;
                    if (cnt == 63) begin game_count <= game_count + 1'b1; state <= N_NEXT; end
                end
                N_NEXT: begin dir_ent <= dir_ent + 1'b1; state <= N_ENTRY; end
                N_CHAIN_DONE: begin
                    if (sr_err) begin lib_valid <= 0; state <= ST_LIB_PAGES; end
                    else if (native_next_cl >= 32'h0ffffff8) state <= N_END;
                    else if (native_next_cl < 2 || native_next_cl > native_last_cl || native_hops >= 65535) begin
                        lib_valid <= 0; state <= ST_LIB_PAGES;
                    end else begin
                        native_dir_cl <= native_next_cl;
                        native_dir_lba <= native_lba(native_next_cl);
                        native_hops <= native_hops + 1'b1;
                        dir_sec <= 0; state <= N_READ;
                    end
                end
                N_END: begin
                    if (native_root) begin
                        if (native_rom_cl >= 2 && native_rom_cl <= native_last_cl) begin
                            native_mode <= 1; native_root <= 0; lib_valid <= 1; game_count <= 0;
                            native_snes_pass <= 0;
                            native_dir_cl <= native_rom_cl; native_hops <= 0;
                            boot_lba <= native_boot_cl >= 2 && native_boot_cl <= native_last_cl ? native_lba(native_boot_cl) : 0;
                            check_boot <= native_boot_cl >= 2 && native_boot_cl <= native_last_cl && !lib_reply;
                            state <= N_BEGIN;
                        end else if (native_legacy_cl >= 2 && native_legacy_cl <= native_last_cl) begin
                            lib_base <= native_lba(native_legacy_cl); lib_in_file <= 1;
                            sr_lba <= native_lba(native_legacy_cl); sr_ret <= ST_LIB_HDR;
                            cnt <= 0; wait_cnt <= 0; state <= SR_ISSUE;
                        end else state <= ST_LIB_PAGES;
                    end else if (!native_snes_pass && game_count < NATIVE_MAX) begin
                        native_snes_pass <= 1;
                        native_dir_cl <= native_rom_cl; native_hops <= 0;
                        state <= N_BEGIN;
                    end else state <= ST_LIB_PAGES;
                end
                N_FAT: begin
                    if (native_fat_cl < 2 || native_fat_cl > native_last_cl) begin
                        sr_err <= 1; state <= native_fat_ret;
                    end else begin
                        sr_lba <= native_fat_lba + (native_fat_cl >> 7);
                        sr_to_loader <= 0; sr_ret <= N_FAT_DONE; state <= SR_ISSUE;
                    end
                end
                N_FAT_DONE: begin
                    if (sr_err) state <= native_fat_ret;
                    else begin f_addr <= {native_fat_cl[6:0], 2'b00}; f_ret <= N_FAT_VALUE; state <= SF_START; end
                end
                N_FAT_VALUE: begin native_next_cl <= f_val & 32'h0fffffff; state <= native_fat_ret; end

                // Copy one index page into the existing sector buffer. The
                // painter and ROM selector then use their unchanged record format.
                N_INDEX: begin native_copy_i <= 0; state <= N_INDEX_READ; cache_valid <= 0; end
                N_INDEX_READ: begin ni_ra <= native_index_base + native_copy_i; wait_cnt <= 1; state <= N_INDEX_WAIT; end
                N_INDEX_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin sb_we <= 1; sb_wa <= native_copy_i; sb_wd <= ni_rd; state <= N_INDEX_WRITE; end
                end
                N_INDEX_WRITE: begin
                    if (native_copy_i == 511) begin sr_err <= 0; state <= sr_ret; end
                    else begin native_copy_i <= native_copy_i + 1'b1; state <= N_INDEX_READ; end
                end
                N_ROM_NEXT: begin
                    if (sr_err || native_next_cl < 2 || native_next_cl > native_last_cl)
                        state <= ST_GAME_FAIL;
                    else begin
                        native_file_cl <= native_next_cl; native_file_sec <= 0;
                        sr_lba <= native_lba(native_next_cl); sr_to_loader <= 1;
                        sr_ret <= ST_GAME_NEXT; state <= SR_ISSUE;
                    end
                end
                N_HEADER: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else begin f_addr <= 9'd4; f_ret <= N_HEADER_CHECK; state <= SF_START; end
                end
                N_HEADER_CHECK: begin
                    native_trainer <= f_val[18];
                    if (f_val[7:0] == 0 || f_val[7:0] > 32 || f_val[15:8] > 64 ||
                        rom_size < 16 + (32'(f_val[7:0]) << 14) + (32'(f_val[15:8]) << 13) + (f_val[18] ? 512 : 0))
                        state <= ST_GAME_FAIL;
                    else begin
                        loading <= 1; game_valid <= 0; load_error <= 0; timer <= 0;
                        state <= ST_GAME_SECTOR;
                    end
                end

                // Subroutine: f_val := sec_buf[f_addr +: 4], little endian
                SF_START: begin
                    sb_ra <= f_addr;
                    f_k <= 0;
                    wait_cnt <= 1;
                    state <= SF_WAIT;
                end
                SF_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        f_val <= {sb_rd, f_val[31:8]};
                        f_k <= f_k + 1'b1;
                        if (f_k == 3) state <= f_ret;
                        else begin
                            sb_ra <= sb_ra + 1'b1;
                            wait_cnt <= 1;
                        end
                    end
                end

                // Page bookkeeping by repeated addition (no divider).
                ST_LIB_PAGES: begin
                    if (!lib_valid) game_count <= 0;
                    last_page_base <= 0;
                    page_total <= 1;
                    cnt <= PAGE;
                    if (cursor >= game_count) cursor <= 0;
                    state <= ST_SHOW;
                end
                ST_SHOW: begin
                    // finish page count, then render
                    if (cnt < game_count) begin
                        last_page_base <= cnt;
                        page_total <= page_total + 1'b1;
                        cnt <= cnt + PAGE;
                    end else begin
                        new_cursor <= cursor;
                        old_cursor <= 16'hffff;     // force a full render
                        state <= ST_MOVE;
                    end
                end

                ST_LIB_REPLY: begin
                    lib_reply <= 0;
                    reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                end

                // ------------------------------------------------------
                ST_IDLE: begin
                    pk_len <= 0;
                    if (!rx_empty) begin
                        state <= ST_RX;
                    end else if (CORE_TYPE>=4 && ext_busy) begin
                        // Persistence owns the SD until its verified commit.
                    end else if (menu_on && settings_on) begin
                        // settings page: item 0 aspect, item 1 scanlines
                        if (ev_up || ev_down) begin
                            ev_up <= 0; ev_down <= 0;
                            set_item <= !set_item;
                            state <= S_START;
                        end else if (ev_left || ev_right || ev_a) begin
                            ev_left <= 0; ev_right <= 0; ev_a <= 0;
                            if (set_item) scanlines <= !scanlines;
                            else if (ev_left) aspect <= aspect == 0 ? 2'd2 : aspect - 1'b1;
                            else aspect <= aspect == 2 ? 2'd0 : aspect + 1'b1;
                            state <= S_START;
                        end else if (ev_b || ev_sel) begin
                            ev_b <= 0; ev_sel <= 0;
                            settings_on <= 0;
                            r_ret <= ST_IDLE;
                            state <= R_START;
                        end
                    end else if (menu_on) begin
                        if (ev_sel) begin
                            ev_sel <= 0;
                            settings_on <= 1;
                            set_item <= 0;
                            state <= S_START;
                        end else if (ev_up) begin
                            ev_up <= 0;
                            if (game_count != 0) begin
                                old_cursor <= cursor;
                                new_cursor <= cursor == 0 ? game_count - 1'b1 : cursor - 1'b1;
                                state <= ST_MOVE;
                            end
                        end else if (ev_down) begin
                            ev_down <= 0;
                            if (game_count != 0) begin
                                old_cursor <= cursor;
                                new_cursor <= cursor == game_count - 1'b1 ? 16'd0 : cursor + 1'b1;
                                state <= ST_MOVE;
                            end
                        end else if (ev_left) begin
                            ev_left <= 0;
                            if (game_count != 0) begin
                                old_cursor <= cursor;
                                new_cursor <= cursor >= PAGE ? cursor - PAGE : 16'd0;
                                state <= ST_MOVE;
                            end
                        end else if (ev_right) begin
                            ev_right <= 0;
                            if (game_count != 0) begin
                                old_cursor <= cursor;
                                new_cursor <= cursor + PAGE < game_count ? cursor + PAGE
                                                                         : game_count - 1'b1;
                                state <= ST_MOVE;
                            end
                        end else if (ev_a) begin
                            ev_a <= 0;
                            if (game_count != 0) begin
                                sel_game <= cursor;
                                state <= ST_GAME;
                            end
                        end else if (ev_b) begin
                            ev_b <= 0;
                            if (game_valid || (CORE_TYPE==4 && ext_running)) menu_on <= 0;
                        end
                    end else if (ev_menu) begin
                        ev_menu <= 0;
                        state <= ST_OPEN_MENU;
                    end
                end

                ST_OPEN_MENU: begin
                    menu_on <= 1;
                    settings_on <= 0;
                    ev_sel <= 0;
                    ev_up <= 0; ev_down <= 0; ev_left <= 0; ev_right <= 0;
                    ev_a <= 0; ev_b <= 0;
                    old_cursor <= 16'hffff;
                    new_cursor <= (game_valid && cur_game < game_count) ? cur_game : cursor;
                    state <= ST_MOVE;
                end

                // Cursor change: find the page by repeated addition, then
                // either re-render or just move the highlight.
                ST_MOVE: begin
                    cnt <= 0;
                    page_index <= 0;
                    state <= ST_MOVE_PAGE;
                end
                ST_MOVE_PAGE: begin
                    if (cnt + PAGE <= new_cursor) begin
                        cnt <= cnt + PAGE;
                        page_index <= page_index + 1'b1;
                    end else begin
                        cursor <= new_cursor;
                        if (old_cursor == 16'hffff || cnt != page_base) begin
                            page_base <= cnt;
                            r_ret <= lib_reply ? ST_LIB_REPLY : check_boot ? ST_BOOTREQ : ST_IDLE;
                            state <= R_START;
                        end else begin
                            p_row <= 5'(LIST_ROW + old_cursor - page_base);
                            p_col <= 0;
                            p_on <= 0;
                            p_ret <= ST_MOVE_HL;
                            state <= P_HL;
                        end
                    end
                end
                ST_MOVE_HL: begin
                    p_row <= 5'(LIST_ROW + cursor - page_base);
                    p_col <= 0;
                    p_on <= 1;
                    p_ret <= ST_IDLE;
                    state <= P_HL;
                end

                // ------------------------------------------------------
                // Packet reception and dispatch
                // ------------------------------------------------------
                ST_RX: if (!rx_empty) begin
                    if (rx_dout[9:8] == 2'b00) begin
                        if (pk_len != 11'h7ff) begin
                            pk_we <= 1;
                            pk_wa <= pk_len;
                            pk_wd <= rx_dout[7:0];
                            pk_len <= pk_len + 1'b1;
                        end
                    end else if (rx_dout[8] && pk_len >= 8) begin
                        rx_good_cnt <= rx_good_cnt + 1'b1;
                        hdr_i <= 0;
                        wait_cnt <= 0;
                        for (int k = 0; k < 16; k++) hdr[k] <= 8'h00;
                        state <= ST_HDR;
                    end else begin
                        rx_bad_cnt <= rx_bad_cnt + 1'b1;
                        state <= ST_IDLE;
                    end
                end
                ST_HDR: begin
                    pk_ra <= {7'd0, hdr_i};
                    state <= ST_HDR_WAIT;
                    wait_cnt <= 1;
                end
                ST_HDR_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        hdr[hdr_i] <= pk_rd;
                        hdr_i <= hdr_i + 1'b1;
                        state <= (hdr_i == 15 || 11'(hdr_i) + 1'b1 == pk_len) ? ST_EXEC : ST_HDR;
                    end
                end

                ST_EXEC: begin
                    if (hdr[0] != "K" || hdr[1] != "9" || hdr[2] != "G") begin
                        rx_bad_cnt <= rx_bad_cnt + 1'b1;
                        state <= ST_IDLE;
                    end else if(CORE_TYPE>=4 && ext_running && !ext_guarded &&
                      (cmd==CMD_SD_INIT||cmd==CMD_SD_READ||cmd==CMD_SD_WRITE||cmd==CMD_LIB_RELOAD||
                       cmd==CMD_SELECT||cmd==CMD_RESET||cmd==CMD_REBOOT||cmd==CMD_FL_ID||
                       cmd==CMD_FL_ERASE||cmd==CMD_FL_PROG||cmd==CMD_FL_READ||cmd==CMD_FL_UNPROT||
                       (CORE_TYPE==5&&(cmd==CMD_LOAD_BEGIN||cmd==CMD_MEM_READ||cmd==CMD_BIST))))begin
                        menu_on<=1;state<=ST_EXT_GUARD;
                    end else if(CORE_TYPE==4 && (cmd==8'h70 || cmd==8'h20 || cmd==8'h21 || cmd==8'h22 ||
                                cmd==8'h73 || cmd==8'h74 || cmd==8'h75 || cmd==8'h76 || cmd==8'h77 || cmd==8'h40 || cmd==8'h52))begin
                        state<=ST_EXT_COMMAND;
                    end else if(CORE_TYPE>=4 && ext_busy && cmd!=CMD_PING && cmd!=CMD_PAD && cmd!=CMD_MENU)begin
                        reply(8'd2,5'd0,SRC_NONE,11'd0,ST_IDLE);
                    end else begin
                        ext_guarded<=0;
                        case (cmd)
                            CMD_PING: reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                            CMD_PAD: begin
                                joy_net1 <= arg0[11:0];
                                joy_net2 <= arg0[27:16];
                                pad_timer <= 0;
                                if (arg1[0]) reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                                else state <= ST_IDLE;
                            end
                            CMD_SD_INIT: begin
                                sd_ok <= 0;
                                lib_reply <= 1;
                                state <= ST_SDINIT;
                            end
                            CMD_LIB_RELOAD: begin
                                cache_valid <= 0;
                                lib_reply <= 1;
                                state <= ST_LIB;
                            end
                            CMD_SD_READ: begin
                                sr_lba <= arg0;
                                sr_to_loader <= 0;
                                sr_ret <= ST_CMD_DONE;
                                state <= SR_ISSUE;
                            end
                            CMD_SD_WRITE: begin
                                if (pk_len < 11'd528) begin
                                    rp_pre[0] <= arg0[7:0]; rp_pre[1] <= arg0[15:8];
                                    rp_pre[2] <= arg0[23:16]; rp_pre[3] <= arg0[31:24];
                                    reply(8'hfe, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                                end else state <= ST_SDW_ISSUE;
                            end
                            CMD_LOAD_BEGIN: begin
                                loading <= 1;
                                net_loading <= 1;
                                game_valid <= 0;
                                load_error <= 0;
                                load_expect <= 0;
                                reply(8'd0, 5'd0, SRC_NONE, 11'd0, ST_IDLE);
                            end
                            CMD_LOAD_DATA: begin
                                rp_pre[0] <= load_expect[7:0];  rp_pre[1] <= load_expect[15:8];
                                rp_pre[2] <= load_expect[23:16]; rp_pre[3] <= load_expect[31:24];
                                if (!net_loading) begin
                                    reply(8'd2, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                                end else if (arg0 == load_expect &&
                                             11'(arg1[15:0]) + 11'd16 <= pk_len &&
                                             arg1[15:0] <= 16'd1456) begin
                                    feed_i <= 0;
                                    feed_n <= arg1[10:0];
                                    feed_phase <= 0;
                                    state <= ST_FEED;
                                end else if (arg0 < load_expect) begin
                                    reply(8'd0, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                                end else begin
                                    reply(8'd1, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                                end
                            end
                            CMD_LOAD_END: begin
                                loading <= 0;
                                timer <= 0;
                                state <= ST_LOAD_END_WAIT;
                            end
                            CMD_MENU: begin
                                if (arg0[0]) begin
                                    state <= ST_OPEN_MENU;
                                end else begin
                                    if (game_valid || (CORE_TYPE==4 && ext_running)) menu_on <= 0;
                                    reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                                end
                            end
                            CMD_SELECT: begin
                                if (arg0[15:0] < game_count) begin
                                    sel_game <= arg0[15:0];
                                    state <= ST_GAME;
                                end else reply(8'd1, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                            end
                            CMD_FL_ID: begin
                                fl_op <= 3'd0; fl_ret <= ST_FL_DONE; state <= ST_FL_GO;
                            end
                            CMD_FL_UNPROT: begin
                                fl_op <= 3'd4; fl_ret <= ST_FL_DONE; state <= ST_FL_GO;
                            end
                            CMD_FL_ERASE: begin
                                fl_op <= 3'd2; fl_addr <= arg0[23:0];
                                fl_ret <= ST_FL_DONE; state <= ST_FL_GO;
                            end
                            CMD_FL_PROG: begin
                                if (pk_len < 11'd272) reply(8'hfe, 5'd0, SRC_NONE, 11'd0, ST_IDLE);
                                else begin
                                    fl_wr_mode <= 1;
                                    fl_op <= 3'd3; fl_addr <= arg0[23:0];
                                    fl_ret <= ST_FL_DONE; state <= ST_FL_GO;
                                end
                            end
                            CMD_FL_READ: begin
                                fl_op <= 3'd1; fl_addr <= arg0[23:0];
                                fl_len <= arg1[15:0] > 16'd512 ? 10'd512 : arg1[9:0];
                                fl_to_sec <= 1; sr_idx <= 0; cache_valid <= 0;
                                fl_ret <= ST_FL_DONE; state <= ST_FL_GO;
                            end
                            CMD_ICAP_RAW: begin
                                // arg0 = word count (1..16), words (little endian) from byte 16
                                icap_n <= 0;
                                cnt <= 0;
                                wait_cnt <= 0;
                                state <= ST_ICAP_LOAD;
                            end
                            CMD_REBOOT: begin
                                iprog_addr <= arg0[23:0];
                                timer <= 0;
                                reply(8'd0, 5'd0, SRC_NONE, 11'd0, ST_REBOOT);
                            end
                            CMD_SETTINGS: begin
                                aspect <= arg0[1:0] > 2 ? 2'd0 : arg0[1:0];
                                scanlines <= arg0[2];
                                if (menu_on && settings_on) begin
                                    rx_settings_reply <= 1;
                                    state <= S_START;
                                end
                                else reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                            end
                            CMD_RESET: begin
                                hold_nes <= 1;
                                timer <= 0;
                                state <= ST_HOLD;
                            end
                            CMD_FB_READ: begin
                                rp_pre[0] <= arg0[7:0];
                                rp_pre[1] <= (arg0[15:8] == 0 || arg0[15:8] > 4) ? 8'd1 : arg0[15:8];
                                rp_pre[2] <= 0; rp_pre[3] <= 0;
                                rp_base <= {arg0[7:0], 8'd0};
                                reply(8'd0, 5'd4, SRC_FB,
                                      (arg0[15:8] == 0 || arg0[15:8] > 4) ? 11'd256
                                                                          : {arg0[10:8], 8'd0},
                                      ST_IDLE);
                            end
                            CMD_TEXT_READ: begin
                                rp_pre[0] <= arg0[7:0]; rp_pre[1] <= arg0[15:8];
                                rp_pre[2] <= 0; rp_pre[3] <= 0;
                                rp_base <= arg0[15:0];
                                reply(8'd0, 5'd4, SRC_TEXT,
                                      arg0[31:16] > 16'd1024 ? 11'd1024 : arg0[26:16], ST_IDLE);
                            end
                            CMD_MEM_READ: begin
                                rp_pre[0] <= arg0[7:0]; rp_pre[1] <= arg0[15:8];
                                rp_pre[2] <= arg0[23:16]; rp_pre[3] <= arg0[31:24];
                                rp_base <= 0;
                                mem_addr <= arg0[21:0];
                                mem_active <= 1;
                                reply(8'd0, 5'd4, SRC_MEM,
                                      arg1[15:0] > 16'd1024 ? 11'd1024 : arg1[10:0], ST_CMD_DONE);
                            end
                            CMD_BIST: begin
                                bist_n <= arg0[20:0] == 0 ? 21'h7ffff : arg0[20:0];
                                bist_full <= arg1[0];
                                bist_seed <= {arg1[15:8], 8'h5a} | 16'd1;
                                lfsr <= {arg1[15:8], 8'h5a} | 16'd1;
                                bist_i <= 0;
                                bist_errors <= 0;
                                bist_first <= 32'hffff_ffff;
                                mem_active <= 1;
                                timer <= 0;
                                state <= ST_BIST_W;
                            end
                            CMD_PHASE: begin
                                phase_steps <= arg0[15:0];
                                state <= ST_PHASE;
                            end
                            default: reply(8'hff, 5'd0, SRC_NONE, 11'd0, ST_IDLE);
                        endcase
                    end
                end

                // Completion of commands that used a subroutine.
                ST_CMD_DONE: begin
                    case (cmd)
                        CMD_SD_READ: begin
                            rp_pre[0] <= sr_lba[7:0]; rp_pre[1] <= sr_lba[15:8];
                            rp_pre[2] <= sr_lba[23:16]; rp_pre[3] <= sr_lba[31:24];
                            rp_base <= 0;
                            reply(sr_err ? sd_err_code : 8'd0, 5'd4, sr_err ? SRC_NONE : SRC_SEC,
                                  sr_err ? 11'd0 : 11'd512, ST_IDLE);
                        end
                        CMD_MEM_READ: begin
                            mem_active <= 0;
                            state <= ST_IDLE;
                        end
                        default: state <= ST_IDLE;
                    endcase
                end

                // ------------------------------------------------------
                // SD write from packet bytes 16..527
                // ------------------------------------------------------
                ST_SDW_ISSUE: begin
                    sd_wr_mode <= 1;
                    sd_lba <= arg0;
                    sd_wr_req <= 1;
                    cache_valid <= 0;
                    if (sd_busy) begin
                        sd_wr_req <= 0;
                        state <= ST_SDW_WAIT;
                    end
                end
                ST_SDW_WAIT: if (sd_done) begin
                    sd_wr_mode <= 0;
                    rp_pre[0] <= arg0[7:0]; rp_pre[1] <= arg0[15:8];
                    rp_pre[2] <= arg0[23:16]; rp_pre[3] <= arg0[31:24];
                    reply(sd_err ? sd_err_code : 8'd0, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                end

                // ------------------------------------------------------
                // Feed packet bytes 16.. into the loader, 4 clocks per byte
                // ------------------------------------------------------
                ST_FEED: begin
                    if (feed_i == feed_n) begin
                        load_expect <= load_expect + feed_n;
                        rp_pre[0] <= 8'(load_expect + feed_n);
                        rp_pre[1] <= 8'((load_expect + feed_n) >> 8);
                        rp_pre[2] <= 8'((load_expect + feed_n) >> 16);
                        rp_pre[3] <= 8'((load_expect + feed_n) >> 24);
                        reply(8'd0, 5'd4, SRC_NONE, 11'd0, ST_IDLE);
                    end else begin
                        pk_ra <= 11'd16 + feed_i;
                        feed_phase <= 0;
                        state <= ST_FEED_WAIT;
                    end
                end
                ST_FEED_WAIT: begin
                    feed_phase <= feed_phase + 1'b1;
                    if (feed_phase == 1) begin
                        load_data <= pk_rd;
                        load_strobe <= 1;
                    end
                    if (feed_phase == 2) begin
                        feed_i <= feed_i + 1'b1;
                        state <= ST_FEED;
                    end
                end
                ST_LOAD_END_WAIT: begin
                    timer <= timer + 1'b1;
                    if (timer == 64) begin
                        net_loading <= 0;
                        load_error <= loader_fail || !loader_done;
                        game_valid <= loader_done && !loader_fail;
                        cur_game <= 16'hffff;
                        if (loader_done && !loader_fail) menu_on <= 0;
                        rp_pre[0] <= {6'd0, loader_fail, loader_done};
                        rp_pre[1] <= 0; rp_pre[2] <= 0; rp_pre[3] <= 0;
                        rp_pre[4] <= mapper_flags[7:0];   rp_pre[5] <= mapper_flags[15:8];
                        rp_pre[6] <= mapper_flags[23:16]; rp_pre[7] <= mapper_flags[31:24];
                        reply((loader_done && !loader_fail) ? 8'd0 : 8'd1, 5'd8, SRC_NONE,
                              11'd0, ST_IDLE);
                    end
                end

                // ------------------------------------------------------
                // Load game sel_game from the SD library
                // ------------------------------------------------------
                ST_GAME: begin
                    p_row <= 25; p_col <= 0; p_msg <= MSG_LOADING;
                    menu_on<=1;
                    p_ret <= CORE_TYPE>=4 ? ST_EXT_FLUSH : ST_GAME_ENTRY;
                    state <= P_MSG;
                end
                ST_EXT_GUARD:begin
                    if(ext_failed)reply(8'd3,5'd0,SRC_NONE,11'd0,ST_IDLE);
                    else if(ext_flush_done)begin ext_guarded<=1;state<=ST_EXEC;end
                end
                ST_EXT_FLUSH:begin
                    if(ext_failed)state<=ST_GAME_FAIL;
                    else if(ext_flush_done)state<=ST_GAME_ENTRY;
                end
                ST_GAME_ENTRY: begin
                    sr_lba <= dir_lba + sel_game[15:3];
                    sr_to_loader <= 0;
                    if (native_mode) begin
                        native_index_base <= {sel_game[8:3], 9'd0};
                        sr_ret <= ST_GAME_START; state <= N_INDEX;
                    end else if (cache_valid && cache_lba == dir_lba + sel_game[15:3]) begin
                        sr_err <= 0;
                        state <= ST_GAME_START;
                    end else begin
                        sr_ret <= ST_GAME_START;
                        state <= SR_ISSUE;
                    end
                    cnt <= 0;
                    wait_cnt <= 0;
                end
                ST_GAME_START: begin
                    // entry bytes 48..55: lba, size
                    if (sr_err) begin
                        state <= ST_GAME_FAIL;
                    end else if (wait_cnt == 0) begin
                        sb_ra <= {sel_game[2:0], 6'd48 + cnt[5:0]};
                        wait_cnt <= 2;
                    end else if (wait_cnt != 1) begin
                        wait_cnt <= wait_cnt - 1'b1;
                    end else begin
                        wait_cnt <= 0;
                        cnt <= cnt + 1'b1;
                        if (cnt < 4) rom_lba <= {sb_rd, rom_lba[31:8]};
                        else if (cnt < 8) rom_size <= {sb_rd, rom_size[31:8]};
                        if (cnt == 12) game_type <= sb_rd;
                        if (cnt == 12) begin
                            if (sb_rd != CORE_TYPE && !(CORE_TYPE == 8'd1 && sb_rd == 8'd0) &&
                                !(CORE_TYPE == 8'd2 && (sb_rd == 8'd2 || sb_rd == 8'd3))) begin
                                state <= ST_XCORE;            // game for another core
                            end else if (native_mode && CORE_TYPE == 4) begin
                                loading<=1;game_valid<=0;load_error<=0;state<=ST_EXT_LOAD;
                            end else if (native_mode && CORE_TYPE == 1) begin
                                sr_lba <= native_lba(rom_lba); sr_to_loader <= 0;
                                sr_ret <= N_HEADER; state <= SR_ISSUE;
                            end else begin
                                state <= ST_GAME_SECTOR;
                                native_trainer <= 0;
                                loading <= 1;
                                game_valid <= 0;
                                load_error <= 0;
                                timer <= 0;
                            end
                        end
                    end
                end
                ST_EXT_COMMAND: if(ext_reply_done)begin
                    reply(ext_reply_code,0,4'd6,ext_reply_len,ST_IDLE);
                end
                ST_EXT_LOAD: begin
                    if(ext_load_done)begin
                        loading<=0;timer<=0;
                        state<=ext_load_error?ST_GAME_FAIL:ST_GAME_FINISH;
                    end
                end
                ST_GAME_SECTOR: begin
                    timer <= timer + 1'b1;
                    if (timer == 1) begin
                        if (rom_size < 32'd16 || rom_size > 32'(MAX_ROM_BYTES)) begin
                            state <= ST_GAME_FAIL;
                        end else begin
                            load_left <= rom_size;
                            native_file_cl <= rom_lba; native_file_sec <= 0;
                        end
                    end else if (timer == 8) begin
                        sr_lba <= native_mode ? native_lba(rom_lba) : rom_lba + lib_base;
                        sr_to_loader <= 1;
                        sr_ret <= ST_GAME_NEXT;
                        state <= SR_ISSUE;
                    end
                end
                ST_GAME_NEXT: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else if (load_left == 0) begin
                        sr_to_loader <= 0;
                        loading <= 0;
                        timer <= 0;
                        state <= ST_GAME_FINISH;
                    end else if (native_mode && native_file_sec + 1 == fat_spc) begin
                        native_fat_cl <= native_file_cl; native_fat_ret <= N_ROM_NEXT;
                        state <= N_FAT;
                    end else begin
                        native_file_sec <= native_file_sec + 1'b1;
                        sr_lba <= sr_lba + 1'b1;
                        sr_ret <= ST_GAME_NEXT;
                        state <= SR_ISSUE;
                    end
                end
                ST_GAME_FINISH: begin
                    if(timer!=64)timer <= timer + 1'b1;
                    if (timer == 64 && !(CORE_TYPE==5 && ext_busy)) begin
                        if (loader_done && !loader_fail && !(CORE_TYPE==5 && ext_failed)) begin
                            game_valid <= 1;
                            cur_game <= sel_game;
                            menu_on <= 0;
                            p_row <= 25; p_row_end <= 25; p_col <= 0; p_char <= 8'h20;
                            p_ret <= ST_IDLE;
                            state <= P_FILL;
                        end else state <= ST_GAME_FAIL;
                    end
                end
                ST_GAME_FAIL: begin
                    sr_to_loader <= 0;
                    loading <= 0;
                    load_error <= 1;
                    game_valid <= 0;
                    menu_on <= 1;
                    p_row <= 25; p_col <= 0; p_msg <= MSG_LOADFAIL;
                    p_ret <= ST_IDLE;
                    state <= P_MSG;
                end

                // ------------------------------------------------------
                // NES soft reset: hold reset for 1 ms
                // ------------------------------------------------------
                ST_HOLD: begin
                    timer <= timer + 1'b1;
                    if (timer == 24'(MS)) begin
                        hold_nes <= 0;
                        reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                    end
                end

                // ------------------------------------------------------
                // SDRAM self test through the CPU port (NES held in reset)
                // ------------------------------------------------------
                ST_BIST_W: begin
                    timer <= timer + 1'b1;
                    if (timer[23:4] == 0) begin
                        // let the NES enter reset
                    end else begin
                        case (timer[1:0])
                            0: begin
                                mem_addr <= bist_full ? unfold(bist_i)
                                                      : {2'b01, 1'b0, bist_i[18:0]};
                                mem_din <= lfsr[7:0];
                                mem_we <= 1;
                            end
                            2: begin
                                mem_we <= 0;
                                lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                            end
                            3: begin
                                bist_i <= bist_i + 1'b1;
                                if (bist_i == bist_n - 1'b1) begin
                                    bist_i <= 0;
                                    lfsr <= bist_seed;
                                    timer <= 0;
                                    state <= ST_BIST_R;
                                end
                            end
                            default: ;
                        endcase
                    end
                end
                ST_BIST_R: begin
                    timer <= timer + 1'b1;
                    case (timer[2:0])
                        0: begin
                            mem_addr <= bist_full ? unfold(bist_i)
                                                  : {2'b01, 1'b0, bist_i[18:0]};
                            mem_oe <= 1;
                        end
                        2: mem_oe <= 0;
                        7: begin
                            if (mem_dout != lfsr[7:0]) begin
                                bist_errors <= bist_errors + 1'b1;
                                if (bist_errors == 0) begin
                                    bist_first <= {10'd0, mem_addr};
                                    bist_exp <= lfsr[7:0];
                                    bist_got <= mem_dout;
                                end
                            end
                            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
                            bist_i <= bist_i + 1'b1;
                            if (bist_i == bist_n - 1'b1) state <= ST_BIST_DONE;
                        end
                        default: ;
                    endcase
                end
                ST_BIST_DONE: begin
                    mem_active <= 0;
                    if (bist_full) game_valid <= 0;
                    rp_pre[0] <= bist_errors[7:0];  rp_pre[1] <= bist_errors[15:8];
                    rp_pre[2] <= bist_errors[23:16]; rp_pre[3] <= bist_errors[31:24];
                    rp_pre[4] <= bist_first[7:0];   rp_pre[5] <= bist_first[15:8];
                    rp_pre[6] <= bist_first[23:16]; rp_pre[7] <= bist_first[31:24];
                    rp_pre[8] <= bist_exp; rp_pre[9] <= bist_got;
                    rp_pre[10] <= phase[7:0]; rp_pre[11] <= phase[15:8];
                    reply(bist_errors == 0 ? 8'd0 : 8'd1, 5'd12, SRC_NONE, 11'd0, ST_IDLE);
                end

                // ------------------------------------------------------
                // SDRAM clock phase (MMCM fine phase shift, 1/56 VCO period)
                // ------------------------------------------------------
                ST_PHASE: begin
                    if (phase_steps == 0) begin
                        rp_pre[0] <= phase[7:0]; rp_pre[1] <= phase[15:8];
                        reply(8'd0, 5'd2, SRC_NONE, 11'd0, ST_IDLE);
                    end else begin
                        ps_en <= 1;
                        ps_incdec <= !phase_steps[15];
                        state <= ST_PHASE_WAIT;
                    end
                end
                ST_PHASE_WAIT: if (ps_done) begin
                    if (phase_steps[15]) begin
                        phase <= phase - 1'b1;
                        phase_steps <= phase_steps + 1'b1;
                    end else begin
                        phase <= phase + 1'b1;
                        phase_steps <= phase_steps - 1'b1;
                    end
                    state <= ST_PHASE;
                end

                // ------------------------------------------------------
                // Subroutine: read one SD block (sr_lba) to sec_buf or loader
                // ------------------------------------------------------
                SR_ISSUE: begin
                    sd_lba <= sr_lba;
                    sd_rd_req <= 1;
                    sr_idx <= 0;
                    if (sd_busy) begin
                        sd_rd_req <= 0;
                        state <= SR_WAIT;
                    end
                end
                SR_WAIT: if (sd_done) begin
                    sr_err <= sd_err;
                    if (!sr_to_loader) begin
                        cache_valid <= !sd_err;
                        cache_lba <= sr_lba;
                    end
                    state <= sr_ret;
                end

                // ------------------------------------------------------
                // SPI flash operation (fl_op/fl_addr/fl_len set by caller)
                // ------------------------------------------------------
                ST_FL_GO: begin
                    fl_go <= 1;
                    state <= ST_FL_WAIT;
                end
                ST_FL_WAIT: if (fl_done) begin
                    fl_wr_mode <= 0;
                    fl_to_sec <= 0;
                    state <= fl_ret;
                end
                ST_FL_DONE: begin
                    rp_pre[0] <= fl_info[7:0];   rp_pre[1] <= fl_info[15:8];
                    rp_pre[2] <= fl_info[23:16]; rp_pre[3] <= fl_info[31:24];
                    reply(8'd0, 5'd4, cmd == CMD_FL_READ ? SRC_SEC : SRC_NONE,
                          cmd == CMD_FL_READ ? {1'b0, fl_len} : 11'd0, ST_IDLE);
                end
                ST_ICAP_LOAD: begin
                    icap_we <= 0;
                    if (cnt[5:2] == arg0[3:0] && cnt[1:0] == 0 && cnt != 0 || cnt == 64) begin
                        icap_n <= arg0[4:0];
                        timer <= 0;
                        reply(8'd0, 5'd0, SRC_NONE, 11'd0, ST_REBOOT);
                    end else if (wait_cnt == 0) begin
                        pk_ra <= 11'd16 + cnt[10:0];
                        wait_cnt <= 2;
                    end else if (wait_cnt != 1) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        wait_cnt <= 0;
                        icap_word <= {pk_rd, icap_word[31:8]};
                        cnt <= cnt + 1'b1;
                        if (cnt[1:0] == 3) begin
                            icap_we <= 1;
                            icap_idx <= cnt[5:2];
                        end
                    end
                end
                ST_REBOOT: begin
                    // let the reply leave, then warm boot
                    timer <= timer + 1'b1;
                    if (timer == 24'(MS * 5)) iprog_go <= 1;
                end

                // ------------------------------------------------------
                // Boot request left by another core: "K9BOOT", type, 0, index
                // ------------------------------------------------------
                ST_BOOTREQ: begin
                    check_boot <= 0;
                    sr_lba <= boot_lba;
                    sr_to_loader <= 0;
                    sr_ret <= ST_BOOTREQ_CHK;
                    state <= SR_ISSUE;
                end
                ST_BOOTREQ_CHK: begin
                    if (sr_err) state <= ST_IDLE;
                    else begin f_addr <= 9'd0; f_ret <= ST_BOOTREQ_IDX; state <= SF_START; end
                end
                ST_BOOTREQ_IDX: begin
                    if (f_val != 32'h4f42_394b) state <= ST_IDLE;          // "K9BO"
                    else begin f_addr <= 9'd8; f_ret <= ST_BOOTREQ_GO; state <= SF_START; end
                end
                ST_BOOTREQ_GO: begin
                    // f_val[15:0] = game index; clear the request, then start it
                    sw_request <= 0;
                    sw_lba <= boot_lba;
                    sw_ret <= ST_GAME;
                    sw_i <= 0;
                    state <= SW_FILL;
                end

                // ------------------------------------------------------
                // Game for another core: check the core is in flash, leave a
                // boot request on the SD card, then warm boot into the core.
                // ------------------------------------------------------
                ST_XCORE: begin
                    xcore_slot <= game_type == 8'd5 ? SLOT_SNES : game_type == 8'd4 ? SLOT_GBA : game_type == 8'd1 ? SLOT_NES : SLOT_GB;
                    fl_op <= 3'd1; fl_addr <= game_type == 8'd5 ? SLOT_SNES : game_type == 8'd4 ? SLOT_GBA : game_type == 8'd1 ? SLOT_NES : SLOT_GB; fl_len <= 10'd128;
                    fl_to_sec <= 1; sr_idx <= 0; cache_valid <= 0;
                    fl_ret <= ST_XCORE_SCAN;
                    cnt <= 0; wait_cnt <= 0; sync_sh <= 0;
                    state <= ST_FL_GO;
                end
                ST_XCORE_SCAN: begin
                    if (sync_sh == 32'haa99_5566) begin
                        sw_request <= 1;
                        sw_lba <= boot_lba;
                        sw_ret <= ST_XCORE_BOOT;
                        sw_i <= 0;
                        state <= boot_lba != 0 ? SW_FILL : native_mode ? N_BOOT_ALLOC : ST_GAME_FAIL;
                    end else if (cnt == 128) begin
                        p_row <= 25; p_col <= 0; p_msg <= MSG_NOCORE;
                        p_ret <= ST_IDLE;
                        state <= P_MSG;
                    end else if (wait_cnt == 0) begin
                        sb_ra <= cnt[8:0];
                        wait_cnt <= 2;
                    end else if (wait_cnt != 1) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        wait_cnt <= 0;
                        sync_sh <= {sync_sh[23:0], sb_rd};
                        cnt <= cnt + 1'b1;
                    end
                end
                ST_XCORE_BOOT: begin
                    iprog_addr <= xcore_slot;
                    iprog_go <= !sr_err;
                    if (sr_err) state <= ST_GAME_FAIL;
                end

                // ------------------------------------------------------
                // Write a generated sector to sw_lba: a boot request for
                // (game_type, sel_game) when sw_request, else zeros.
                // For a request being consumed, f_val holds bytes 8..11.
                // ------------------------------------------------------
                // Create a normal root K9BOOT.REQ file on first cross-core
                // launch. Never use an MBR gap or another file's sector. Data
                // precedes FAT publication, which precedes the directory entry.
                N_BOOT_ALLOC: begin
                    if (!native_have_slot) state <= ST_GAME_FAIL;
                    else begin
                        native_alloc_cl <= 2;
                        sr_lba <= native_fat_lba; sr_to_loader <= 0;
                        sr_ret <= N_BOOT_SCAN; state <= SR_ISSUE;
                    end
                end
                N_BOOT_SCAN: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else begin f_addr <= {native_alloc_cl[6:0], 2'b00}; f_ret <= N_BOOT_TEST; state <= SF_START; end
                end
                N_BOOT_TEST: begin
                    if ((f_val & 32'h0fffffff) == 0) begin
                        // A valid request may be written before publication; it
                        // is unreachable until the directory entry is committed.
                        sw_request <= 1; sw_lba <= native_lba(native_alloc_cl);
                        sw_ret <= N_BOOT_FAT; sw_i <= 0; state <= SW_FILL;
                    end else if (native_alloc_cl >= native_last_cl) state <= ST_GAME_FAIL;
                    else begin
                        native_alloc_cl <= native_alloc_cl + 1'b1;
                        if (native_alloc_cl[6:0] == 127) begin
                            sr_lba <= sr_lba + 1'b1; sr_ret <= N_BOOT_SCAN; state <= SR_ISSUE;
                        end else state <= N_BOOT_SCAN;
                    end
                end
                N_BOOT_FAT: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else begin
                        native_fat_copy <= 0;
                        sr_lba <= native_fat_lba + (native_alloc_cl >> 7);
                        sr_to_loader <= 0; sr_ret <= N_BOOT_FAT_EDIT; state <= SR_ISSUE;
                    end
                end
                N_BOOT_FAT_EDIT: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else begin native_copy_i <= 0; sw_ret <= N_BOOT_FAT_WRITE; state <= SW_COPY; end
                end
                N_BOOT_FAT_WRITE: begin
                    pk_we <= 1; pk_wa <= 11'd16 + {native_alloc_cl[6:0], 2'b00} + cnt[1:0];
                    pk_wd <= cnt[1:0] == 3 ? 8'h0f : 8'hff;
                    cnt <= cnt + 1'b1;
                    if (cnt == 3) begin
                        sw_lba <= native_fat_lba + (native_alloc_cl >> 7) + (native_fat_copy == 0 ? 0 : fat_size);
                        sw_ret <= N_BOOT_DIR; state <= SW_ISSUE;
                    end
                end
                N_BOOT_DIR: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else if (native_fat_copy + 1 < fat_nfats) begin
                        native_fat_copy <= native_fat_copy + 1'b1;
                        sr_lba <= native_fat_lba + fat_size + (native_alloc_cl >> 7);
                        sr_ret <= N_BOOT_FAT_EDIT; state <= SR_ISSUE;
                    end else begin
                        sr_lba <= native_free_lba; sr_ret <= N_BOOT_DIR_EDIT; state <= SR_ISSUE;
                    end
                end
                N_BOOT_DIR_EDIT: begin
                    if (sr_err) state <= ST_GAME_FAIL;
                    else begin native_copy_i <= 0; sw_ret <= N_BOOT_READY; state <= SW_COPY; end
                end
                N_BOOT_READY: begin
                    pk_we <= 1; pk_wa <= 11'd16 + native_free_offset + cnt[4:0];
                    pk_wd <= 0;
                    case (cnt)
                        0: pk_wd <= "K"; 1: pk_wd <= "9"; 2: pk_wd <= "B";
                        3: pk_wd <= "O"; 4: pk_wd <= "O"; 5: pk_wd <= "T";
                        6, 7: pk_wd <= " "; 8: pk_wd <= "R"; 9: pk_wd <= "E"; 10: pk_wd <= "Q";
                        11: pk_wd <= 8'h20;
                        20: pk_wd <= native_alloc_cl[23:16]; 21: pk_wd <= native_alloc_cl[31:24];
                        26: pk_wd <= native_alloc_cl[7:0]; 27: pk_wd <= native_alloc_cl[15:8];
                        29: pk_wd <= 8'd2;
                        default: ;
                    endcase
                    cnt <= cnt + 1'b1;
                    if (cnt == 31) begin
                        boot_lba <= native_lba(native_alloc_cl);
                        sw_lba <= native_free_lba; sw_ret <= ST_XCORE_BOOT; state <= SW_ISSUE;
                    end
                end
                // Sector-preserving read/modify/write helper for metadata.
                SW_COPY: begin sb_ra <= native_copy_i; wait_cnt <= 1; state <= SW_COPY_WAIT; end
                SW_COPY_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin pk_we <= 1; pk_wa <= 11'd16 + native_copy_i; pk_wd <= sb_rd; state <= SW_COPY_WRITE; end
                end
                SW_COPY_WRITE: begin
                    if (native_copy_i == 511) begin cnt <= 0; state <= sw_ret; end
                    else begin native_copy_i <= native_copy_i + 1'b1; state <= SW_COPY; end
                end
                SW_FILL: begin
                    pk_we <= 1;
                    pk_wa <= 11'd16 + sw_i;
                    case (sw_i)
                        0: pk_wd <= sw_request ? "K" : 8'h00;
                        1: pk_wd <= sw_request ? "9" : 8'h00;
                        2: pk_wd <= sw_request ? "B" : 8'h00;
                        3: pk_wd <= sw_request ? "O" : 8'h00;
                        4: pk_wd <= sw_request ? "O" : 8'h00;
                        5: pk_wd <= sw_request ? "T" : 8'h00;
                        6: pk_wd <= sw_request ? game_type : 8'h00;
                        8: pk_wd <= sw_request ? sel_game[7:0] : 8'h00;
                        9: pk_wd <= sw_request ? sel_game[15:8] : 8'h00;
                        default: pk_wd <= 8'h00;
                    endcase
                    sw_i <= sw_i + 1'b1;
                    if (sw_i == 511) state <= SW_ISSUE;
                end
                SW_ISSUE: begin
                    sd_wr_mode <= 1;
                    sd_lba <= sw_lba;
                    sd_wr_req <= 1;
                    cache_valid <= 0;
                    if (sd_busy) begin
                        sd_wr_req <= 0;
                        state <= SW_WAIT;
                    end
                end
                SW_WAIT: if (sd_done) begin
                    sd_wr_mode <= 0;
                    sr_err <= sd_err;
                    if (!sw_request) begin
                        // consumed request: start the game it named
                        sel_game <= f_val[15:0];
                        state <= (f_val[15:0] < game_count) ? sw_ret : ST_IDLE;
                    end else state <= sw_ret;
                end

                // ------------------------------------------------------
                // Painter
                // ------------------------------------------------------
                P_FILL: begin
                    // rows p_row..p_row_end, cols 0..39 := p_char
                    text_addr <= {p_row, p_col};
                    text_wdata <= p_char;
                    text_we <= 1;
                    if (p_col == 39) begin
                        p_col <= 0;
                        if (p_row == p_row_end) state <= p_ret;
                        else p_row <= p_row + 1'b1;
                    end else p_col <= p_col + 1'b1;
                end
                P_MSG: begin
                    msg_ra <= {p_msg, p_col};
                    wait_cnt <= 1;
                    state <= P_MSG_WAIT;
                end
                P_MSG_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        text_addr <= {p_row, p_col};
                        text_wdata <= msg_rd;
                        text_we <= 1;
                        if (p_col == 39) begin
                            p_col <= 0;
                            state <= p_ret;
                        end else begin
                            p_col <= p_col + 1'b1;
                            state <= P_MSG;
                        end
                    end
                end
                P_NUM: begin
                    // p_digits digits of p_bcd, least significant first, ending
                    // at column p_col; leading zeros become spaces unless p_zero.
                    text_addr <= {p_row, p_col};
                    text_wdata <= (p_zero || p_first || p_bcd != 0) ? {4'h3, p_bcd[3:0]} : 8'h20;
                    text_we <= 1;
                    p_first <= 0;
                    p_bcd <= {4'd0, p_bcd[19:4]};
                    p_col <= p_col - 1'b1;
                    p_digits <= p_digits - 1'b1;
                    if (p_digits == 1) state <= p_ret;
                end
                // Share one five-digit add/shift unit in the resource-tight
                // GBA shell instead of four fully unrolled converters.
                P_BCD:begin bcd_shift<={20'd0,bcd_input};bcd_left<=16;state<=P_BCD_STEP;end
                P_BCD_STEP:begin
                    bcd_shift<=bcd_next;bcd_left<=bcd_left-1'b1;
                    if(bcd_left==1)begin p_bcd<=bcd_next[35:16];state<=P_NUM;end
                end
                P_ENTRY: begin
                    // row p_row shows game p_idx: " 0001 name..."
                    if (native_mode) begin
                        native_index_base <= {p_idx[8:3], 9'd0};
                        sr_ret <= P_ENTRY_READ; state <= N_INDEX;
                    end else if (cache_valid && cache_lba == dir_lba + p_idx[15:3]) begin
                        sr_err <= 0;
                        state <= P_ENTRY_READ;
                    end else begin
                        sr_lba <= dir_lba + p_idx[15:3];
                        sr_to_loader <= 0;
                        sr_ret <= P_ENTRY_READ;
                        state <= SR_ISSUE;
                    end
                end
                P_ENTRY_READ: begin
                    // number in columns 1..4, name from column 6
                    p_col <= 6;
                    cnt <= 0;
                    p_name_end <= sr_err;
                    state <= P_ENTRY_NAME;
                end
                P_ENTRY_NAME: begin
                    sb_ra <= {p_idx[2:0], cnt[5:0]};
                    wait_cnt <= 1;
                    state <= P_ENTRY_NAME_WAIT;
                end
                P_ENTRY_NAME_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        text_addr <= {p_row, p_col};
                        text_we <= 1;
                        if (p_name_end || sb_rd == 0) begin
                            p_name_end <= 1;
                            text_wdata <= 8'h20;
                        end else text_wdata <= printable(sb_rd);
                        cnt <= cnt + 1'b1;
                        if (p_col == 39) begin
                            // number, right aligned at column 4
                            p_col <= 4;
                            p_first <= 1;
                            if(CORE_TYPE>=4)bcd_input<=p_idx+1'b1;
                            else p_bcd <= bcd5(p_idx + 1'b1);
                            p_digits <= 4;
                            p_zero <= 1;
                            state <= CORE_TYPE>=4?P_BCD:P_NUM;
                        end else begin
                            p_col <= p_col + 1'b1;
                            state <= P_ENTRY_NAME;
                        end
                    end
                end
                P_HL: begin
                    text_addr <= {p_row, p_col};
                    wait_cnt <= 1;
                    state <= P_HL_WAIT;
                end
                P_HL_WAIT: begin
                    if (wait_cnt != 0) wait_cnt <= wait_cnt - 1'b1;
                    else begin
                        text_we <= 1;
                        if (p_col == 0) text_wdata <= p_on ? 8'h90 : 8'h20;
                        else text_wdata <= {p_on, text_rdata[6:0]};
                        if (p_col == 39) begin
                            p_col <= 0;
                            state <= p_ret;
                        end else begin
                            p_col <= p_col + 1'b1;
                            state <= P_HL;
                        end
                    end
                end

                // ------------------------------------------------------
                // Full menu render
                // ------------------------------------------------------
                R_START: begin
                    r_step <= 0;
                    r_line <= 0;
                    p_col <= 0;
                    p_row <= 2; p_row_end <= 29; p_char <= 8'h20;
                    p_ret <= R_STEP;
                    state <= P_FILL;
                end
                R_STEP: begin
                    r_step <= r_step + 1'b1;
                    p_ret <= R_STEP;
                    p_col <= 0;
                    case (r_step)
                        0: begin
                            if (!sd_ok) begin p_row <= 5; p_msg <= MSG_NOSD; state <= P_MSG; end
                            else if (!lib_valid) begin p_row <= 5; p_msg <= MSG_NOLIB; state <= P_MSG; end
                            else if (game_count == 0) begin p_row <= 5; p_msg <= MSG_EMPTY; state <= P_MSG; end
                            else begin
                                // list entries
                                if (page_base + r_line < game_count && r_line < PAGE) begin
                                    p_row <= 5'(LIST_ROW + r_line);
                                    p_idx <= page_base + r_line;
                                    r_line <= r_line + 1'b1;
                                    r_step <= 0;
                                    state <= P_ENTRY;
                                end
                            end
                        end
                        1: if (sd_ok && !lib_valid) begin p_row <= 7; p_msg <= MSG_HOWTO1; state <= P_MSG; end
                        2: if (sd_ok && !lib_valid) begin p_row <= 8; p_msg <= MSG_HOWTO2; state <= P_MSG; end
                        3: begin p_row <= 26; p_msg <= MSG_RULE; state <= P_MSG; end
                        4: begin p_row <= 27; p_msg <= MSG_FOOTER; state <= P_MSG; end
                        5: begin
                            p_row <= 27; p_col <= 8; p_first <= 1;
                            if(CORE_TYPE>=4)bcd_input<=page_index+1'b1;
                            else p_bcd <= bcd5(page_index + 1'b1);
                            p_digits <= 3; p_zero <= 0;
                            state <= CORE_TYPE>=4?P_BCD:P_NUM;
                        end
                        6: begin
                            p_row <= 27; p_col <= 12; p_first <= 1;
                            if(CORE_TYPE>=4)bcd_input<=page_total;
                            else p_bcd <= bcd5(page_total);
                            p_digits <= 3; p_zero <= 0;
                            state <= CORE_TYPE>=4?P_BCD:P_NUM;
                        end
                        7: begin
                            p_row <= 27; p_col <= 27; p_first <= 1;
                            if(CORE_TYPE>=4)bcd_input<=game_count;
                            else p_bcd <= bcd5(game_count);
                            p_digits <= 5; p_zero <= 0;
                            state <= CORE_TYPE>=4?P_BCD:P_NUM;
                        end
                        8: begin p_row <= 28; p_msg <= MSG_HELP1; state <= P_MSG; end
                        9: begin p_row <= 29; p_msg <= MSG_HELP2; state <= P_MSG; end
                        10: if (sd_ok && lib_valid && game_count != 0) begin
                            p_row <= 5'(LIST_ROW + cursor - page_base);
                            p_on <= 1;
                            state <= P_HL;
                        end
                        default: state <= r_ret;
                    endcase
                end

                // ------------------------------------------------------
                // Settings page render
                // ------------------------------------------------------
                S_START: begin
                    r_step <= 0;
                    p_col <= 0;
                    p_row <= 2; p_row_end <= 29; p_char <= 8'h20;
                    p_ret <= S_STEP;
                    state <= P_FILL;
                end
                S_STEP: begin
                    r_step <= r_step + 1'b1;
                    p_ret <= S_STEP;
                    p_col <= 0;
                    case (r_step)
                        0: begin p_row <= 4; p_msg <= MSG_SETUP; state <= P_MSG; end
                        1: begin p_row <= 8; p_msg <= MSG_ASPECT + aspect; state <= P_MSG; end
                        2: begin p_row <= 10; p_msg <= MSG_SCAN + scanlines; state <= P_MSG; end
                        3: begin p_row <= 26; p_msg <= MSG_RULE; state <= P_MSG; end
                        4: begin p_row <= 28; p_msg <= MSG_SETHELP1; state <= P_MSG; end
                        5: begin p_row <= 29; p_msg <= MSG_SETHELP2; state <= P_MSG; end
                        6: begin p_row <= set_item ? 5'd10 : 5'd8; p_on <= 1; state <= P_HL; end
                        default: begin
                            // a network CMD_SETTINGS that re-rendered the page still replies
                            if (cmd == CMD_SETTINGS && rx_settings_reply) begin
                                rx_settings_reply <= 0;
                                reply(8'd0, 5'd0, SRC_STATUS, 11'd48, ST_IDLE);
                            end else state <= ST_IDLE;
                        end
                    endcase
                end

                // ------------------------------------------------------
                // Reply engine
                // ------------------------------------------------------
                RP_START: begin
                    rp_i <= 0;
                    if (!tx_room) state <= rp_ret;        // drop reply, host retries
                    else begin
                        tx_din <= rp_total[7:0];
                        tx_wr_en <= 1;
                        state <= RP_LEN1;
                    end
                end
                RP_LEN1: begin
                    tx_din <= rp_total[15:8];
                    tx_wr_en <= 1;
                    state <= RP_HDR;
                end
                RP_HDR: begin
                    tx_wr_en <= 1;
                    case (rp_i[2:0])
                        0: tx_din <= "K";
                        1: tx_din <= "9";
                        2: tx_din <= "G";
                        3: tx_din <= rp_cmd;
                        4: tx_din <= hdr[4];
                        5: tx_din <= hdr[5];
                        6: tx_din <= rp_result;
                        default: tx_din <= 8'h00;
                    endcase
                    rp_i <= rp_i + 1'b1;
                    if (rp_i == 7) begin
                        rp_i <= 0;
                        state <= rp_pre_len != 0 ? RP_PRE : (rp_bulk_len != 0 ? RP_BULK : RP_COMMIT);
                    end
                end
                RP_PRE: begin
                    tx_wr_en <= 1;
                    tx_din <= rp_pre[rp_i[3:0]];
                    rp_i <= rp_i + 1'b1;
                    if (rp_i == 11'(rp_pre_len) - 1'b1) begin
                        rp_i <= 0;
                        state <= rp_bulk_len != 0 ? RP_BULK : RP_COMMIT;
                    end
                end
                RP_BULK: begin
                    // present the source address for byte rp_i
                    wait_cnt <= 1;
                    case (rp_src)
                        SRC_SEC: sb_ra <= rp_i[8:0];
                        SRC_TEXT: text_addr <= 11'(rp_base + rp_i);
                        SRC_FB: fb_rd_addr <= rp_base + rp_i;
                        SRC_MEM: begin
                            mem_oe <= 1;
                            wait_cnt <= 7;
                        end
                        default: wait_cnt <= 0;
                    endcase
                    state <= RP_BULK_WAIT;
                end
                RP_BULK_WAIT: begin
                    if (rp_src == SRC_MEM && wait_cnt == 5) mem_oe <= 0;
                    if (wait_cnt != 0) begin
                        wait_cnt <= wait_cnt - 1'b1;
                    end else if (rp_src != SRC_FB || (fb_rd_valid && fb_rd_addr_q == fb_rd_addr)) begin
                        tx_wr_en <= 1;
                        case (rp_src)
                            6: tx_din <= ext_reply_data;
                            SRC_STATUS: tx_din <= status_byte;
                            SRC_SEC: tx_din <= sb_rd;
                            SRC_TEXT: tx_din <= text_rdata;
                            SRC_FB: tx_din <= {2'b00, fb_rd_data};
                            SRC_MEM: begin
                                tx_din <= mem_dout;
                                mem_addr <= mem_addr + 1'b1;
                            end
                            default: tx_din <= 8'h00;
                        endcase
                        rp_i <= rp_i + 1'b1;
                        state <= rp_i == rp_bulk_len - 1'b1 ? RP_COMMIT : RP_BULK;
                    end
                end
                RP_COMMIT: begin
                    tx_commit <= 1;
                    state <= rp_ret;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
