`timescale 1ns/1ps
// Exercise the real SPI shifter, not the storage tests' sector-level stub.
module sd_spi_speed_case #(parameter HI=2, LO=2, INIT_HALF=4, CHECK_INIT_LIMIT=0,
                          parameter real CLOCK_NS=15.0)(output bit passed=0);
    reg clk=0; always #(CLOCK_NS/2) clk=~clk;
    reg rst=1,init_req=0,rd_req=0,wr_req=0;
    reg [31:0] lba=0;reg [7:0]blocks=1;reg next_block=0;wire block_done;
    wire cs,sck,mosi,miso,raw_miso,ready,busy,done,err,sdhc,rd_valid;
    // The card does not change MISO instantaneously at a falling SCK edge.
    // This catches the rejected HI=2 LO=1 variant which an ideal model hides.
    assign #18 miso=raw_miso;
    wire [7:0] err_code,rd_data; wire [8:0] wr_addr;
    reg [7:0] wr_data=0; reg [8:0] wr_addr_q=0;
    always @(posedge clk)begin wr_addr_q<=wr_addr;wr_data<=pattern(wr_addr_q);end
    function automatic [7:0] pattern(input int a);pattern=(a*37)^(a>>3)^8'hc7;endfunction
    sd_spi #(.SLOW_HALF(INIT_HALF),.FAST_HALF(HI),.FAST_LOW(LO),.MULTI_READ(1)) dut(
        .clk(clk),.rst(rst),.sd_cs_n(cs),.sd_sck(sck),.sd_mosi(mosi),.sd_miso(miso),
        .init_req(init_req),.rd_req(rd_req),.wr_req(wr_req),.lba(lba),
        .ready(ready),.busy(busy),.done(done),.err(err),.err_code(err_code),.sdhc(sdhc),
        .rd_data(rd_data),.rd_valid(rd_valid),.wr_addr(wr_addr),.wr_data(wr_data),
        .rd_blocks(blocks),.rd_next(next_block),.rd_block_done(block_done));
    sd_card_model #(.BYTES(4096)) card(.cs_n(cs),.sck(sck),.mosi(mosi),.miso(raw_miso));
    realtime rise_at=0, fall_at=0, high_min=0;
    bit saw_rise=0, saw_fall=0;
    integer init_edges=0, fast_edges=0;
    always @(posedge sck) if(!rst)begin
        // Fast mode changes only between bytes. The first new byte uses
        // the new divider even when the previous falling edge was slow.
        if(saw_fall && $realtime-fall_at+0.02 < (dut.fast ? LO : INIT_HALF)*CLOCK_NS)
            $fatal(1,"SPI LOW pulse too short HI=%0d LO=%0d",HI,LO);
        if(CHECK_INIT_LIMIT && saw_fall && !dut.fast && $realtime-fall_at+0.02 < 1250.0)
            $fatal(1,"SPI initialization LOW exceeds 400kHz limit");
        if(dut.fast)begin
            fast_edges++;
            if(CHECK_INIT_LIMIT && saw_fall && $realtime-fall_at+0.02 < 30.0)
                $fatal(1,"SPI fast LOW loses card MISO settling time");
        end else init_edges++;
        rise_at=$realtime; saw_rise=1; high_min=(dut.fast ? HI : INIT_HALF)*CLOCK_NS;
        if(CHECK_INIT_LIMIT && !dut.fast && high_min < 1250.0)
            $fatal(1,"SPI initialization HIGH exceeds 400kHz limit");
    end
    always @(negedge sck) if(!rst)begin
        if(saw_rise && $realtime-rise_at+0.02 < high_min)
            $fatal(1,"SPI HIGH pulse too short HI=%0d LO=%0d",HI,LO);
        fall_at=$realtime; saw_fall=1;
    end
    int count=0,reads=0;
    always @(posedge clk)if(rd_valid)begin
        if(rd_data!==pattern(count))$fatal(1,"SPI HI=%0d LO=%0d data[%0d]=%02x",HI,LO,count,rd_data);
        count<=count+1;
    end
    task automatic complete;
        wait(done); #1; if(err)$fatal(1,"SPI HI=%0d LO=%0d error=%02x",HI,LO,err_code);
        wait(!busy); repeat(3)@(negedge clk);
    endtask
    initial begin
        repeat(5)@(negedge clk);rst=0;init_req=1;@(negedge clk);init_req=0;complete();
        if(!ready||!sdhc)$fatal(1,"init failed");
        for(int i=0;i<512;i++)card.mem[512+i]=pattern(i);
        lba=1;rd_req=1;@(negedge clk);rd_req=0;complete();
        if(count!=512)$fatal(1,"read count %0d",count);
        lba=3;wr_req=1;@(negedge clk);wr_req=0;complete();
        for(int i=0;i<512;i++)if(card.mem[1536+i]!==pattern(i))$fatal(1,"write data %0d",i);
        count=0;rd_req=1;@(negedge clk);rd_req=0;complete();
        if(count!=512||card.reads!=2||card.writes!=1)$fatal(1,"transaction count");
        for(int i=0;i<1536;i++)card.mem[2048+i]=pattern(i);
        count=0;blocks=3;lba=4;rd_req=1;@(negedge clk);rd_req=0;
        repeat(2)begin
            wait(block_done);@(negedge clk);
            begin int held;held=count;repeat(100)@(negedge clk);
              if(count!=held||!busy||cs)$fatal(1,"burst failed backpressure");end
            next_block=1;@(negedge clk);next_block=0;
        end
        complete();
        if(count!=1536||card.multi_reads!=1||card.stops!=1||card.multi)$fatal(1,"burst/stop count");
        // A regular read after CMD12 must not inherit a streaming state.
        blocks=1;lba=3;count=0;rd_req=1;@(negedge clk);rd_req=0;complete();
        if(count!=512||card.writes!=1)$fatal(1,"post-burst read/write isolation");
        if(init_edges==0||fast_edges==0)$fatal(1,"missing SPI timing coverage");
        $display("SD_SPI_SPEED_CASE_PASS HI=%0d LO=%0d CLOCK_NS=%0.6f INIT_HALF=%0d",HI,LO,CLOCK_NS,INIT_HALF);passed=1;
    end
endmodule
module tb_sd_spi_speed;
    wire a,b,c,d;
    sd_spi_speed_case #(.HI(2),.LO(2)) normal(a);
    sd_spi_speed_case #(.HI(1),.LO(2)) faster(b);
    sd_spi_speed_case #(.HI(1),.LO(3)) asymmetric(c);
    sd_spi_speed_case #(.HI(1),.LO(3),.INIT_HALF(86),.CHECK_INIT_LIMIT(1),
                        .CLOCK_NS(1.0e9/68750000)) gba_performance(d);
    initial begin wait(a&&b&&c&&d);$display("SD_SPI_SPEED_PASS");$finish;end
    initial begin #20000000;$fatal(1,"SPI timeout");end
endmodule
