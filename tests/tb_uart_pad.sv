`timescale 1ns/1ps
module uart_pad_case #(parameter integer HZ=21_484_375, parameter integer DELTA=0)(output logic done=0);
    localparam integer B=(HZ+57600)/115200;
    logic clk=0,rst=1,rx=1;
    always #5 clk=~clk;
    wire [11:0] p1,p2;
    wire menu;
    wire [1:0] connected;
    k9_uart_pad #(.CLK_HZ(HZ),.TIMEOUT_MS(10)) dut(
        .clk,.rst,.rx,.joy1(p1),.joy2(p2),.menu,.connected);
    task automatic cycles(input integer n); repeat(n) @(negedge clk); endtask
    task automatic byte_tx(input [7:0] data,input bit good_stop=1);
        rx=0;cycles(B+DELTA);
        for(integer i=0;i<8;i=i+1)begin rx=data[i];cycles(B+DELTA);end
        rx=good_stop;cycles(B+DELTA);rx=1;
    endtask
    function automatic [7:0] crc8(input [7:0] crc,data);
        reg [7:0] c;
        begin c=crc^data;for(integer i=0;i<8;i=i+1)c=c[7]?(c<<1)^8'h07:c<<1;crc8=c;end
    endfunction
    task automatic frame(input [7:0] flags,input [15:0] a,b,input bit corrupt=0,input [7:0] seq=0);
        reg [7:0] data[0:9];reg [7:0] crc;
        data[0]=8'ha5;data[1]=8'h5a;data[2]=1;data[3]=seq;data[4]=flags;
        data[5]=a[7:0];data[6]=a[15:8];data[7]=b[7:0];data[8]=b[15:8];crc=0;
        for(integer i=2;i<9;i=i+1)crc=crc8(crc,data[i]);
        data[9]=crc^(corrupt?8'h01:8'h00);
        for(integer i=0;i<10;i=i+1)byte_tx(data[i]);cycles(5);
    endtask
    task automatic check(input bit ok,input string msg);
        if(!ok)$fatal(1,"UART HZ=%0d delta=%0d: %s",HZ,DELTA,msg);
    endtask
    initial begin
        cycles(20);rst=0;cycles(20);
        check(p1===0&&p2===0&&menu===0,"reset idle");
        frame(3,16'h1c91,16'h0222,0,255);
        check(p1===12'hc91&&p2===12'h222&&menu&&connected==3,"atomic two-player frame and menu");
        frame(3,16'h0000,16'h0000,1);
        check(p1===12'hc91&&p2===12'h222,"CRC rejection");
        frame(8'h83,0,0);check(p1===12'hc91,"reserved flags rejection");
        frame(3,16'h8000,0);check(p1===12'hc91,"reserved pad bits rejection");
        frame(1,0,16'hffff);check(p1===12'hc91,"reserved bits cannot bypass CRC validity");
        frame(1,16'h0001,16'h0010,0,0);
        check(p1===1&&p2===0&&!menu&&connected==1,"seq wrap, explicit disconnect and release");
        byte_tx(8'hff);byte_tx(8'ha5);byte_tx(8'ha5);byte_tx(8'h10);
        byte_tx(8'ha5);byte_tx(8'h5a);byte_tx(1);cycles(HZ/1000*4);
        frame(3,16'h00a5,16'h005a);check(p1===12'ha5&&p2===12'h5a,"resync and embedded sync bytes");
        byte_tx(0,0);cycles(B*3);frame(3,16'h0110,16'h0202);
        check(p1===12'h110&&p2===12'h202,"bad stop recovery");
        // No valid traffic: stale held buttons must be released by watchdog.
        cycles(HZ/1000*11);check(p1===0&&p2===0&&!menu&&connected==0,"watchdog release");
        // Noise and broken frames cannot refresh watchdog.
        frame(1,16'h0002,0);cycles(HZ/1000*5);
        frame(1,16'h0001,0,1);cycles(HZ/1000*6);
        check(p1===0,"invalid frame does not refresh watchdog");
        frame(1,16'h1000,0);check(menu,"menu before reset");
        rst=1;cycles(3);check(p1===0&&!menu,"reset release");
        $display("UART_CASE_PASS HZ=%0d delta=%0d",HZ,DELTA);done=1;
    end
endmodule
module tb_uart_pad;
    wire [5:0] done;
    uart_pad_case #(.HZ(21_484_375)) nes(done[0]);
    uart_pad_case #(.HZ(33_333_333)) gb(done[1]);
    uart_pad_case #(.HZ(66_666_667)) gba(done[2]);
    uart_pad_case #(.HZ(68_750_000)) gba_performance(done[5]);
    uart_pad_case #(.HZ(21_484_375),.DELTA(3)) slow(done[3]);
    uart_pad_case #(.HZ(21_484_375),.DELTA(-3)) fast(done[4]);
    initial begin wait(&done);$display("TB_UART_PAD_PASS");$finish;end
    initial begin #100_000_000;$fatal(1,"UART test timeout");end
endmodule
