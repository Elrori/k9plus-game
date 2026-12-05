`timescale 1ns/1ps
// Mode-0, MSB-first SPI mailbox. link_clk >= 8 * SCLK (8 MHz initial).
// K9S1,type,flags,seq LE16,len LE16,payload,CRC16-CCITT LE16.
// CRC covers header+payload, seed ffff. type 1 submits, 3 ACKs a reply;
// zero-filled polls have no side effects. MISO type 0=status, 2=reply.
// Flags: 0=ready, 1=reply retained, 2=accepted sequence valid.
// Commands execute only after CS rises with exact length and valid CRC.
// Replies survive truncated reads until an explicit, CRC-protected ACK.
module k9_spi_link (
    input wire link_clk, sys_clk, sys_rst,
    input wire spi_sck, spi_mosi, spi_cs_n,
    output wire spi_miso, spi_ready,
    output wire [9:0] rx_dout,
    output wire rx_empty,
    input wire rx_rd_en,
    input wire [7:0] tx_din,
    input wire tx_wr_en, tx_commit,
    output wire tx_room,
    input wire command_busy,
    output logic link_activity = 0
);
    function automatic [15:0] crc_byte(input [15:0] c,input [7:0] b);
        reg [15:0] v;
        begin
            v=c^{b,8'b0};
            for(integer i=0;i<8;i=i+1) v=v[15]?(v<<1)^16'h1021:v<<1;
            crc_byte=v;
        end
    endfunction
    (* ram_style="block" *) logic [7:0] rx_mem[0:2047];
    (* ram_style="block" *) logic [7:0] tx_mem[0:2047];
    logic request_toggle=0, done_toggle=0, reply_toggle=0, ack_toggle=0;
    logic [15:0] request_len=0, last_seq=0;
    logic inflight=0, reply_pending=0, seen=0;
    (* ASYNC_REG="TRUE" *) logic [1:0] reset_sync=3;
    (* ASYNC_REG="TRUE" *) logic [2:0] sck_sync=0, cs_sync=7;
    (* ASYNC_REG="TRUE" *) logic [1:0] mosi_sync=0;
    (* ASYNC_REG="TRUE" *) logic [1:0] done_sync=0, reply_sync=0;
    logic done_seen=0, reply_seen=0;
    wire link_rst=reset_sync[1];
    wire cs_start=cs_sync[2]&&!cs_sync[1];
    wire cs_end=!cs_sync[2]&&cs_sync[1];
    wire rise=!sck_sync[2]&&sck_sync[1];
    wire fall=sck_sync[2]&&!sck_sync[1];
    assign spi_ready=!inflight&&!reply_pending&&!link_rst;
    logic [7:0] header[0:9];
    logic [7:0] shifter=0;
    logic [2:0] bit_count=0;
    logic [11:0] byte_count=0;
    logic overflow=0, allowed=0;
    logic [15:0] rx_crc=16'hffff, wire_crc=0;
    wire [15:0] wire_len={header[9],header[8]};
    wire [15:0] wire_seq={header[7],header[6]};
    wire [7:0] in_byte={shifter[6:0],mosi_sync[1]};
    logic [15:0] snap_seq=0,snap_len=0,tx_crc=16'hffff;
    logic [7:0] snap_flags=0, out_byte, tx_read;
    logic miso=0;
    assign spi_miso=spi_cs_n?1'bz:miso;
    wire [10:0] tx_addr=11'(byte_count-12'd10);
    always @(posedge link_clk) tx_read<=tx_mem[tx_addr];
    always_comb begin
        case(byte_count)
            0:out_byte="K"; 1:out_byte="9"; 2:out_byte="S"; 3:out_byte="1";
            4:out_byte=snap_flags[1]?8'd2:8'd0;
            5:out_byte=snap_flags;
            6:out_byte=snap_seq[7:0]; 7:out_byte=snap_seq[15:8];
            8:out_byte=snap_len[7:0]; 9:out_byte=snap_len[15:8];
            default:begin
                if(byte_count<10+snap_len) out_byte=tx_read;
                else if(byte_count==10+snap_len) out_byte=tx_crc[7:0];
                else if(byte_count==11+snap_len) out_byte=tx_crc[15:8];
                else out_byte=0;
            end
        endcase
    end
    logic [15:0] reply_len=0;
    always @(posedge link_clk) begin
        reset_sync<={reset_sync[0],sys_rst};
        sck_sync<={sck_sync[1:0],spi_sck};
        cs_sync<={cs_sync[1:0],spi_cs_n};
        mosi_sync<={mosi_sync[0],spi_mosi};
        done_sync<={done_sync[0],done_toggle};
        reply_sync<={reply_sync[0],reply_toggle};
        if(link_rst) begin
            request_toggle<=0; ack_toggle<=0; inflight<=0; reply_pending<=0;
            seen<=0;done_seen<=0;reply_seen<=0;byte_count<=0;bit_count<=0;
            miso<=0;link_activity<=0;
        end else begin
            if(done_sync[1]!=done_seen) begin done_seen<=done_sync[1];inflight<=0;end
            if(reply_sync[1]!=reply_seen) begin reply_seen<=reply_sync[1];reply_pending<=1;end
            if(cs_start) begin
                bit_count<=0;byte_count<=0;overflow<=0;shifter<=0;
                rx_crc<=16'hffff;tx_crc<=16'hffff;wire_crc<=0;miso<=0;
                allowed<=spi_ready;
                snap_seq<=last_seq;snap_len<=reply_pending?reply_len:16'd0;
                snap_flags<={5'b0,seen,reply_pending,spi_ready};
            end else if(!cs_sync[1]) begin
                if(rise) begin
                    shifter<=in_byte;bit_count<=bit_count+1'b1;
                    if(bit_count==7) begin
                        if(byte_count==4095) overflow<=1;else byte_count<=byte_count+1'b1;
                        if(byte_count<10) header[byte_count]<=in_byte;
                        if(byte_count<10 || byte_count<10+wire_len) rx_crc<=crc_byte(rx_crc,in_byte);
                        else if(byte_count==10+wire_len) wire_crc[7:0]<=in_byte;
                        else if(byte_count==11+wire_len) wire_crc[15:8]<=in_byte;
                        if(allowed && byte_count>=10 && byte_count<1482)
                            rx_mem[11'(byte_count-10)]<=in_byte;
                        if(byte_count<10+snap_len) tx_crc<=crc_byte(tx_crc,out_byte);
                    end
                end
                if(fall) miso<=out_byte[7-bit_count];
            end
            if(cs_end && !overflow && bit_count==0 && byte_count==12+wire_len &&
               wire_len<=1472 && header[0]=="K" && header[1]=="9" &&
               header[2]=="S" && header[3]=="1" && header[5]==0 && rx_crc==wire_crc) begin
                if(header[4]==1 && allowed && wire_len>=16 && (!seen || wire_seq!=last_seq)) begin
                    last_seq<=wire_seq;request_len<=wire_len;seen<=1;inflight<=1;
                    request_toggle<=!request_toggle;link_activity<=!link_activity;
                end
                if(header[4]==3 && wire_len==0 && reply_pending && wire_seq==last_seq) begin
                    reply_pending<=0;ack_toggle<=!ack_toggle;
                end
            end
        end
    end

    // Two mailbox memories, held stable until synchronized ownership transfer.
    // The RAM read is synchronous; RX publishes a FWFT byte only once fetched.
    (* ASYNC_REG="TRUE" *) logic [1:0] req_sync=0, ack_sync=0;
    logic req_seen=0,ack_seen=0;
    logic [2:0] rx_state=0;
    logic [10:0] rx_pos=0;
    logic [7:0] rx_byte;
    logic [9:0] rx_word=0;
    logic rx_valid=0;
    logic [11:0] tx_pos=0;
    logic tx_held=0;
    assign rx_dout=rx_word;
    assign rx_empty=!rx_valid;
    assign tx_room=!tx_held;
    always @(posedge sys_clk) rx_byte<=rx_mem[rx_pos];
    always @(posedge sys_clk) begin
        req_sync<={req_sync[0],request_toggle};ack_sync<={ack_sync[0],ack_toggle};
        if(tx_wr_en && tx_pos>=2 && tx_pos<2050) tx_mem[11'(tx_pos-2)]<=tx_din;
        if(sys_rst) begin
            rx_state<=0;rx_valid<=0;rx_pos<=0;req_seen<=0;done_toggle<=0;
            reply_toggle<=0;ack_seen<=0;tx_held<=0;tx_pos<=0;reply_len<=0;
        end else begin
            if(ack_sync[1]!=ack_seen) begin ack_seen<=ack_sync[1];tx_held<=0;end
            if(tx_wr_en) begin
                if(tx_pos==0) reply_len[7:0]<=tx_din;
                if(tx_pos==1) reply_len[15:8]<=tx_din;
                tx_pos<=tx_pos+1'b1;
            end
            if(tx_commit) begin tx_pos<=0;tx_held<=1;reply_toggle<=!reply_toggle;end
            case(rx_state)
                0:if(req_sync[1]!=req_seen) begin req_seen<=req_sync[1];rx_pos<=0;rx_state<=1;end
                1:rx_state<=2;
                2:begin rx_word<=rx_pos==request_len?10'h100:{2'b0,rx_byte};rx_valid<=1;rx_state<=3;end
                3:if(rx_rd_en) begin
                    rx_valid<=0;
                    if(rx_pos==request_len) rx_state<=4;
                    else begin rx_pos<=rx_pos+1'b1;rx_state<=1;end
                end
                4:if(!command_busy) begin done_toggle<=!done_toggle;rx_state<=0;end
                default:rx_state<=0;
            endcase
        end
    end
endmodule
