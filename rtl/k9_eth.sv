`timescale 1ns/1ps

// Ethernet front end for the game console.
//
// * RGMII PHY0, 1000BASE-T only (same proven timing as the FM radio project).
// * Frames are FCS-checked by axis_gmii_rx.  UDP payloads for PORT addressed
//   to IP, the subnet broadcast or 255.255.255.255 are queued to the system
//   clock domain as 10-bit words: {2'b00,data} for payload bytes followed by
//   one marker {2'b01,8'h00} (good frame) or {2'b10,8'h00} (bad/truncated).
//   A frame is dropped whole when the FIFO cannot hold a maximum payload.
// * ARP requests for IP are answered.
// * Replies: the system domain writes {len_lo, len_hi, payload...} into the TX
//   FIFO and pulses tx_commit once the whole payload is written.  The reply is
//   sent as UDP from PORT to the source of the most recent good command frame.
module k9_eth #(
    parameter logic [47:0] MAC  = 48'h02_4b_39_4e_45_53,
    parameter logic [31:0] IP   = {8'd169, 8'd254, 8'd75, 8'd57},
    parameter logic [31:0] MASK = 32'hffff_0000,
    parameter logic [15:0] PORT = 16'd50100
) (
    input  wire        clk_200m,
    input  wire        ref_locked,

    input  wire        eth_rx_clk,
    input  wire [3:0]  eth_rx_data,
    input  wire        eth_rx_ctl,
    output wire        eth_tx_clk,
    output wire [3:0]  eth_tx_data,
    output wire        eth_tx_ctl,

    input  wire        sys_clk,
    input  wire        sys_rst,
    output wire [9:0]  rx_dout,
    output wire        rx_empty,
    input  wire        rx_rd_en,
    input  wire [7:0]  tx_din,
    input  wire        tx_wr_en,
    output wire        tx_room,        // space for one maximum reply
    input  wire        tx_commit,
    output logic       eth_activity,   // sys domain, toggles per good frame
    output logic       eth_clk_beat    // sys domain, toggles every 2^20 RX clocks
);
    // ------------------------------------------------------------------
    // Clock and reset
    // ------------------------------------------------------------------
    wire clk;
    wire [7:0] gmii_rxd;
    wire gmii_rx_dv, gmii_rx_er;
    k9_rgmii_rx_phy rx_phy (
        .phy_clk(eth_rx_clk), .idelay_refclk(clk_200m), .idelay_rst(!ref_locked),
        .rgmii_rxd(eth_rx_data), .rgmii_rx_ctl(eth_rx_ctl), .clk(clk),
        .gmii_rxd, .gmii_rx_dv, .gmii_rx_er
    );

    logic [7:0] rst_pipe = 8'hff;
    always_ff @(posedge clk) rst_pipe <= {rst_pipe[6:0], 1'b0};
    wire rst = rst_pipe[7];

    // ------------------------------------------------------------------
    // MAC receive with FCS check
    // ------------------------------------------------------------------
    wire [7:0] rx_tdata;
    wire rx_tvalid, rx_tlast;
    wire [0:0] rx_tuser;
    axis_gmii_rx #(.CONTAIN_FCS(0)) mac_rx (
        .clk(clk), .rst(rst),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .m_axis_tdata(rx_tdata), .m_axis_tvalid(rx_tvalid),
        .m_axis_tlast(rx_tlast), .m_axis_tuser(rx_tuser),
        .ptp_ts(96'd0), .clk_enable(1'b1), .mii_select(1'b0),
        .cfg_rx_enable(1'b1),
        .start_packet(), .error_bad_frame(), .error_bad_fcs()
    );

    // ------------------------------------------------------------------
    // Frame parser
    // ------------------------------------------------------------------
    logic [10:0] idx = 0;
    logic        dst_bcast, dst_us;
    logic [47:0] src_mac;
    logic [15:0] ethertype;
    logic        ipv4_ok;
    logic [31:0] src_ip, dst_ip;
    logic [15:0] src_port, dst_port, udp_len;
    logic [15:0] arp_oper;
    logic [47:0] arp_sha;
    logic [31:0] arp_spa, arp_tpa;
    logic        accepting = 0;
    logic [10:0] payload_left;
    logic        marker_pending = 0;
    logic        marker_good;

    logic        fifo_wr_en;
    logic [9:0]  fifo_din;
    wire         fifo_prog_full;
    wire         fifo_wr_busy;

    logic [47:0] tgt_mac = 48'hffff_ffff_ffff;
    logic [31:0] tgt_ip = 32'hffff_ffff;
    logic [15:0] tgt_port = PORT;
    logic        arp_req = 0;
    logic [47:0] arp_req_mac;
    logic [31:0] arp_req_ip;
    logic        good_toggle = 0;

    wire [31:0] bcast_ip = IP | ~MASK;
    wire [31:0] dst_ip_now = {dst_ip[23:0], rx_tdata};
    wire [10:0] payload_after = payload_left - 1'b1;

    function automatic [7:0] mac_byte(input [47:0] mac, input [2:0] i);
        mac_byte = mac[47 - 8*i -: 8];
    endfunction

    always_ff @(posedge clk) begin
        fifo_wr_en <= 0;
        arp_req <= 0;
        if (rst) begin
            idx <= 0;
            accepting <= 0;
            marker_pending <= 0;
        end else begin
            if (marker_pending) begin
                fifo_wr_en <= 1;
                fifo_din <= {marker_good ? 2'b01 : 2'b10, 8'h00};
                marker_pending <= 0;
            end
            if (rx_tvalid) begin
                idx <= rx_tlast ? 11'd0 : (idx == 11'h7ff ? idx : idx + 1'b1);

                if (idx == 0) begin
                    dst_bcast <= rx_tdata == 8'hff;
                    dst_us <= rx_tdata == mac_byte(MAC, 0);
                end else if (idx <= 5) begin
                    dst_bcast <= dst_bcast && rx_tdata == 8'hff;
                    dst_us <= dst_us && rx_tdata == mac_byte(MAC, 3'(idx));
                end
                if (idx >= 6 && idx <= 11) src_mac <= {src_mac[39:0], rx_tdata};
                if (idx == 12 || idx == 13) ethertype <= {ethertype[7:0], rx_tdata};

                // IPv4 / UDP
                if (idx == 14) ipv4_ok <= rx_tdata == 8'h45;
                if (idx == 20) ipv4_ok <= ipv4_ok && rx_tdata[5:0] == 0;  // no fragments
                if (idx == 21) ipv4_ok <= ipv4_ok && rx_tdata == 0;
                if (idx == 23) ipv4_ok <= ipv4_ok && rx_tdata == 8'd17;
                if (idx >= 26 && idx <= 29) src_ip <= {src_ip[23:0], rx_tdata};
                if (idx >= 30 && idx <= 33) dst_ip <= dst_ip_now;
                if (idx == 34 || idx == 35) src_port <= {src_port[7:0], rx_tdata};
                if (idx == 36 || idx == 37) dst_port <= {dst_port[7:0], rx_tdata};
                if (idx == 38 || idx == 39) udp_len <= {udp_len[7:0], rx_tdata};

                // ARP
                if (idx == 20 || idx == 21) arp_oper <= {arp_oper[7:0], rx_tdata};
                if (idx >= 22 && idx <= 27) arp_sha <= {arp_sha[39:0], rx_tdata};
                if (idx >= 28 && idx <= 31) arp_spa <= {arp_spa[23:0], rx_tdata};
                if (idx >= 38 && idx <= 41) arp_tpa <= {arp_tpa[23:0], rx_tdata};

                if (idx == 41) begin
                    accepting <= ethertype == 16'h0800 && ipv4_ok &&
                                 (dst_us || dst_bcast) && dst_port == PORT &&
                                 (dst_ip == IP || dst_ip == bcast_ip ||
                                  dst_ip == 32'hffff_ffff) &&
                                 udp_len >= 16'd8 && udp_len <= 16'd1480 &&
                                 !fifo_prog_full && !fifo_wr_busy;
                    payload_left <= 11'(udp_len - 16'd8);
                end else if (accepting && payload_left != 0) begin
                    fifo_wr_en <= 1;
                    fifo_din <= {2'b00, rx_tdata};
                    payload_left <= payload_after;
                end

                if (rx_tlast) begin
                    if (accepting) begin
                        marker_pending <= 1;
                        marker_good <= !rx_tuser[0] && idx > 41 &&
                                       (payload_left == 0 || payload_left == 1);
                        if (!rx_tuser[0] && idx > 41 &&
                            (payload_left == 0 || payload_left == 1)) begin
                            tgt_mac <= src_mac;
                            tgt_ip <= src_ip;
                            tgt_port <= src_port;
                            good_toggle <= ~good_toggle;
                        end
                    end
                    accepting <= 0;
                    if (!rx_tuser[0] && ethertype == 16'h0806 && arp_oper == 16'd1 &&
                        arp_tpa == IP && idx >= 41) begin
                        arp_req <= 1;
                        arp_req_mac <= arp_sha;
                        arp_req_ip <= arp_spa;
                    end
                end
            end
        end
    end

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"),
        .FIFO_WRITE_DEPTH(4096),
        .WRITE_DATA_WIDTH(10),
        .READ_DATA_WIDTH(10),
        .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0),
        .PROG_FULL_THRESH(4096 - 1600),
        .USE_ADV_FEATURES("0002"),
        .CDC_SYNC_STAGES(3)
    ) rx_fifo (
        .rst(rst), .wr_clk(clk), .wr_en(fifo_wr_en), .din(fifo_din),
        .full(), .prog_full(fifo_prog_full), .wr_rst_busy(fifo_wr_busy),
        .rd_clk(sys_clk), .rd_en(rx_rd_en), .dout(rx_dout), .empty(rx_empty),
        .rd_rst_busy(),
        .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0),
        .almost_full(), .wr_ack(), .overflow(), .wr_data_count(),
        .almost_empty(), .data_valid(), .underflow(), .rd_data_count(),
        .prog_empty(), .sbiterr(), .dbiterr()
    );

    // ------------------------------------------------------------------
    // Reply path
    // ------------------------------------------------------------------
    wire [7:0] txf_dout;
    wire txf_empty;
    logic txf_rd_en;
    wire txf_prog_full, txf_wr_busy;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"),
        .FIFO_WRITE_DEPTH(4096),
        .WRITE_DATA_WIDTH(8),
        .READ_DATA_WIDTH(8),
        .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0),
        .PROG_FULL_THRESH(4096 - 1100),
        .USE_ADV_FEATURES("0002"),
        .CDC_SYNC_STAGES(3)
    ) tx_fifo (
        .rst(sys_rst), .wr_clk(sys_clk), .wr_en(tx_wr_en), .din(tx_din),
        .full(), .prog_full(txf_prog_full), .wr_rst_busy(txf_wr_busy),
        .rd_clk(clk), .rd_en(txf_rd_en), .dout(txf_dout), .empty(txf_empty),
        .rd_rst_busy(),
        .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0),
        .almost_full(), .wr_ack(), .overflow(), .wr_data_count(),
        .almost_empty(), .data_valid(), .underflow(), .rd_data_count(),
        .prog_empty(), .sbiterr(), .dbiterr()
    );
    assign tx_room = !txf_prog_full && !txf_wr_busy;

    logic [7:0] commit_cnt_sys = 0;
    always_ff @(posedge sys_clk)
        if (sys_rst) commit_cnt_sys <= 0;
        else if (tx_commit) commit_cnt_sys <= commit_cnt_sys + 1'b1;
    wire [7:0] commit_cnt_eth;
    xpm_cdc_gray #(.DEST_SYNC_FF(4), .WIDTH(8)) commit_cdc (
        .src_clk(sys_clk), .src_in_bin(commit_cnt_sys),
        .dest_clk(clk), .dest_out_bin(commit_cnt_eth)
    );

    logic [19:0] beat_cnt = 0;
    always_ff @(posedge clk) beat_cnt <= beat_cnt + 1'b1;
    xpm_cdc_single #(.DEST_SYNC_FF(3)) beat_cdc (
        .src_clk(clk), .src_in(beat_cnt[19]), .dest_clk(sys_clk), .dest_out(eth_clk_beat)
    );

    // Activity indication for the LED.
    xpm_cdc_single #(.DEST_SYNC_FF(3)) activity_cdc (
        .src_clk(clk), .src_in(good_toggle), .dest_clk(sys_clk), .dest_out(eth_activity)
    );

    typedef enum logic [3:0] {
        T_IDLE, T_LEN0, T_LEN1, T_SUM0, T_SUM1, T_SUM2, T_BUILD, T_HDR, T_PAY, T_ARP
    } tstate_t;
    tstate_t tstate = T_IDLE;
    logic [7:0]   sent_cnt = 0;
    logic [15:0]  pay_len;
    logic [15:0]  pay_cnt;
    logic [335:0] hdr;
    logic [5:0]   hdr_idx;
    logic         arp_pending = 0;
    logic [47:0]  arp_mac;
    logic [31:0]  arp_ip;
    logic [47:0]  cur_mac;
    logic [31:0]  cur_ip;
    logic [15:0]  cur_port;
    logic [19:0]  csum;
    logic [15:0]  ip_len;

    logic [7:0] s_tdata;
    logic s_tvalid, s_tlast;
    wire s_tready;

    always_comb begin
        s_tdata = hdr[335:328];
        s_tvalid = 0;
        s_tlast = 0;
        txf_rd_en = 0;
        case (tstate)
            T_HDR: s_tvalid = 1;
            T_ARP: begin s_tvalid = 1; s_tlast = hdr_idx == 41; end
            T_PAY: begin
                s_tdata = txf_dout;
                s_tvalid = 1;
                s_tlast = pay_cnt == pay_len - 1'b1;
                txf_rd_en = s_tready;
            end
            T_LEN0, T_LEN1: txf_rd_en = !txf_empty;
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            tstate <= T_IDLE;
            sent_cnt <= commit_cnt_eth;
            arp_pending <= 0;
        end else begin
            if (arp_req) begin
                arp_pending <= 1;
                arp_mac <= arp_req_mac;
                arp_ip <= arp_req_ip;
            end
            case (tstate)
                T_IDLE: begin
                    hdr_idx <= 0;
                    if (arp_pending) begin
                        arp_pending <= 0;
                        hdr <= {arp_mac, MAC, 16'h0806, 16'h0001, 16'h0800,
                                8'h06, 8'h04, 16'h0002, MAC, IP, arp_mac, arp_ip};
                        tstate <= T_ARP;
                    end else if (sent_cnt != commit_cnt_eth) begin
                        cur_mac <= tgt_mac;
                        cur_ip <= tgt_ip;
                        cur_port <= tgt_port;
                        tstate <= T_LEN0;
                    end
                end
                T_LEN0: if (!txf_empty) begin pay_len[7:0] <= txf_dout; tstate <= T_LEN1; end
                T_LEN1: if (!txf_empty) begin pay_len[15:8] <= txf_dout; tstate <= T_SUM0; end
                T_SUM0: begin
                    ip_len <= pay_len + 16'd28;
                    csum <= 20'h04500 + 20'h04000 + 20'h04011 +
                            IP[31:16] + IP[15:0];
                    tstate <= T_SUM1;
                end
                T_SUM1: begin
                    csum <= csum + ip_len + cur_ip[31:16] + cur_ip[15:0];
                    tstate <= T_SUM2;
                end
                T_SUM2: begin
                    csum <= {4'd0, csum[15:0]} + csum[19:16];
                    tstate <= T_BUILD;
                end
                T_BUILD: begin
                    hdr <= {cur_mac, MAC, 16'h0800,
                            8'h45, 8'h00, ip_len, 16'h0000, 16'h4000, 8'h40, 8'h11,
                            ~(csum[15:0] + csum[19:16]),
                            IP, cur_ip,
                            PORT, cur_port, pay_len + 16'd8, 16'h0000};
                    pay_cnt <= 0;
                    tstate <= T_HDR;
                end
                T_HDR: if (s_tready) begin
                    hdr <= {hdr[327:0], 8'h00};
                    hdr_idx <= hdr_idx + 1'b1;
                    if (hdr_idx == 41) tstate <= T_PAY;
                end
                T_PAY: if (s_tready) begin
                    pay_cnt <= pay_cnt + 1'b1;
                    if (s_tlast) begin
                        sent_cnt <= sent_cnt + 1'b1;
                        tstate <= T_IDLE;
                    end
                end
                T_ARP: if (s_tready) begin
                    hdr <= {hdr[327:0], 8'h00};
                    hdr_idx <= hdr_idx + 1'b1;
                    if (hdr_idx == 41) tstate <= T_IDLE;
                end
                default: tstate <= T_IDLE;
            endcase
        end
    end

    wire [7:0] r_tdata;
    wire r_tvalid, r_tready, r_tlast;
    k9_axis_register tx_pipe (
        .clk(clk), .rst(rst),
        .s_data(s_tdata), .s_valid(s_tvalid), .s_ready(s_tready), .s_last(s_tlast),
        .m_data(r_tdata), .m_valid(r_tvalid), .m_ready(r_tready), .m_last(r_tlast)
    );

    wire [7:0] gmii_txd;
    wire gmii_tx_en;
    wire gmii_tx_er;
    axis_gmii_tx #(.ENABLE_PADDING(1), .MIN_FRAME_LENGTH(64)) mac_tx (
        .clk(clk), .rst(rst),
        .s_axis_tdata(r_tdata), .s_axis_tvalid(r_tvalid),
        .s_axis_tready(r_tready), .s_axis_tlast(r_tlast),
        .s_axis_tuser(1'b0), .gmii_txd(gmii_txd),
        .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .ptp_ts(96'd0), .m_axis_ptp_ts(), .m_axis_ptp_ts_tag(),
        .m_axis_ptp_ts_valid(), .clk_enable(1'b1), .mii_select(1'b0),
        .cfg_ifg(8'd12), .cfg_tx_enable(1'b1),
        .start_packet(), .error_underflow()
    );
    rgmii_tx rgmii (
        .clk(clk), .clk90(clk), .tx_byte(gmii_txd), .tx_valid(gmii_tx_en),
        .rgmii_tx_clk(eth_tx_clk), .rgmii_txd(eth_tx_data), .rgmii_tx_ctl(eth_tx_ctl)
    );
endmodule
