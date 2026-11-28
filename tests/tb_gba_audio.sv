`timescale 1ns/1ps
// Real generated APU/MMIO: PSG pitch, length, sweep, envelope and DMA cadence.
module tb_gba_audio;
    reg clk=0;always #30 clk=~clk;
    reg reset=1,gb_on=0,gb_bus_rst=1,gb_bus_rnw=0,gb_bus_ena=0;
    reg [31:0]gb_bus_din=0;reg [27:0]gb_bus_adr=0;
    wire [31:0]gb_bus_dout;wire [1:0]sound_dma_req;
    wire [15:0]sound_out_left,sound_out_right;wire [63:0]debug_fifocount;
    reg timer0_tick=0;
    gba_sound dut(.clk(clk),.reset(reset),.gb_on(gb_on),
        .gb_bus_din(gb_bus_din),.gb_bus_dout(gb_bus_dout),.gb_bus_adr(gb_bus_adr),
        .gb_bus_rnw(gb_bus_rnw),.gb_bus_ena(gb_bus_ena),.gb_bus_done(1'b1),
        .gb_bus_acc(2'b10),.gb_bus_be(4'hf),.gb_bus_rst(gb_bus_rst),
        .timer0_tick(timer0_tick),.timer1_tick(1'b0),.sound_dma_req(sound_dma_req),
        .sound_out_left(sound_out_left),.sound_out_right(sound_out_right),
        .debug_fifocount(debug_fifocount));
    int cycles=0,checks=0;always @(posedge clk)cycles<=cycles+1;
    task automatic wr(input [27:0]a,input [31:0]v);
        @(negedge clk);gb_bus_adr=a;gb_bus_din=v;gb_bus_ena=1;
        @(negedge clk);gb_bus_ena=0;repeat(4)@(negedge clk);
    endtask
    task automatic power;
        wr('h84,0);repeat(8)@(negedge clk);wr('h84,'h80);repeat(8)@(negedge clk);
    endtask
    int last1=0,last2=0,last3=0,last4=0,n1=0,n2=0,n3=0,n4=0;
    reg [2:0]p1=0,p2=0;reg [4:0]p3=0;reg [14:0]p4=0;bit measure=0;
    always @(negedge clk)if(measure)begin
        if(dut.igba_sound_ch1.wavetable_ptr!=p1)begin
            if(n1>1&&cycles-last1!=256)$fatal(1,"PSG1 period %0d expected256",cycles-last1);
            p1=dut.igba_sound_ch1.wavetable_ptr;last1=cycles;n1++;
        end
        if(dut.igba_sound_ch2.wavetable_ptr!=p2)begin
            if(n2>1&&cycles-last2!=512)$fatal(1,"PSG2 period %0d expected512",cycles-last2);
            p2=dut.igba_sound_ch2.wavetable_ptr;last2=cycles;n2++;
        end
        if(dut.igba_sound_ch3.wavetable_ptr!=p3)begin
            if(n3>1&&cycles-last3!=256)$fatal(1,"PSG3 period %0d expected256",cycles-last3);
            p3=dut.igba_sound_ch3.wavetable_ptr;last3=cycles;n3++;
        end
        if(dut.igba_sound_ch4.lfsr!=p4)begin
            if(n4>1&&cycles-last4!=64)$fatal(1,"PSG4 period %0d expected64",cycles-last4);
            p4=dut.igba_sound_ch4.lfsr;last4=cycles;n4++;
        end
    end
    int start,sample_start;
    initial begin
        repeat(5)@(negedge clk);reset=0;gb_bus_rst=0;gb_on=1;power();
        wr('h60,'hf0000000);wr('h64,'h87f0);
        wr('h68,'hf000);wr('h6c,'h87e0);
        wr('h70,'h20000080);wr('h74,'h87e0);
        wr('h78,'hf000);wr('h7c,'h8001);
        repeat(2048)@(negedge clk);measure=1;repeat(8192)@(negedge clk);measure=0;
        if(n1<20||n2<10||n3<20||n4<100)$fatal(1,"no PSG pitch transitions");checks+=4;
        // MMIO on arbitrary CPU phases must still be observed.
        power();wr('h60,'hf13f0011);wr('h64,'hc400);start=cycles;
        wait(!dut.igba_sound_ch1.ch_on);
        if(cycles-start<65520||cycles-start>65550)$fatal(1,"length cycles %0d",cycles-start);checks++;
        power();wr('h60,'hf1000011);wr('h64,'h8400);
        repeat(131100)@(negedge clk);
        if(dut.igba_sound_ch1.freq_divider!=1536)$fatal(1,"sweep cadence %0d",dut.igba_sound_ch1.freq_divider);checks++;
        repeat(131100)@(negedge clk);
        if(dut.igba_sound_ch1.envelope_add!=1)$fatal(1,"envelope cadence");checks++;
        // Direct sound must NOT get divided by four with PSG.
        wr('h80,'h03040000);
        for(int i=0;i<6;i++)wr('ha0,'h12345678);
        sample_start=debug_fifocount[31:0];
        for(int i=0;i<16;i++)begin
            timer0_tick=1;@(negedge clk);timer0_tick=0;repeat(31)@(negedge clk);
            if(i%4==3)wr('ha0,'h12345678);
        end
        repeat(8)@(negedge clk);
        if(debug_fifocount[31:0]-sample_start!=16)$fatal(1,"DMA sample cadence");checks++;
        $display("GBA_AUDIO_PASS checks=%0d PSG1=%0d PSG2=%0d PSG3=%0d",checks,n1,n2,n3);$finish;
    end
    initial begin #60000000;$fatal(1,"APU timeout");end
endmodule
