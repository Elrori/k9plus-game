`timescale 1ns/1ps
module system_timer_case #(parameter integer HZ=68750000)(output reg done=0);
 reg clk=0,rst=1;always #5 clk=~clk;
 k9_system #(.CLK_HZ(HZ),.CORE_TYPE(4)) dut(.clk(clk),.rst(rst),
 .key_n(4'hf),.pad_uart_rx(1'b1),.rx_empty(1'b1),.rx_dout(10'd0),.tx_room(1'b1),
 .sd_ready(1'b0),.sd_busy(1'b0),.sd_done(1'b0),.sd_err(1'b0),
 .loader_done(1'b0),.loader_fail(1'b0),.ext_load_done(1'b0),.ext_load_error(1'b0),
 .ext_running(1'b0),.ext_reply_done(1'b0),.ext_busy(1'b0),.ext_failed(1'b0),.ext_flush_done(1'b0));
 initial begin
  repeat(4)@(negedge clk);rst=0;
  force dut.menu_on=0;force dut.joy_all1=12'h00c;
  @(negedge clk);
  dut.sec_div=HZ-2;dut.uptime=7;dut.pad_timer=HZ/2-1;dut.hot_timer=HZ/2-1;
  dut.joy_net1=12'h00c;dut.joy_net2=12'h001;
  @(negedge clk);
  if(dut.sec_div!=HZ-1||dut.uptime!=7||dut.pad_timer!=HZ/2||dut.hot_timer!=HZ/2)
   $fatal(1,"timer terminal value truncated HZ=%0d",HZ);
  @(negedge clk);
  if(dut.sec_div!=0||dut.uptime!=8||dut.joy_net1!=0||dut.joy_net2!=0||!dut.ev_menu)
   $fatal(1,"timer expiry incorrect HZ=%0d",HZ);
  if(HZ>67108864)begin
   dut.sec_div=67108863;dut.pad_timer=33554431;dut.hot_timer=33554431;
   @(negedge clk);
   if(dut.sec_div!=67108864||dut.pad_timer!=33554432||dut.hot_timer!=33554432)
    $fatal(1,"timer overflow HZ=%0d",HZ);
  end
  $display("SYSTEM_TIMER_CASE_PASS HZ=%0d secbits=%0d halfbits=%0d",HZ,$bits(dut.sec_div),$bits(dut.pad_timer));done=1;
 end
endmodule
module tb_gba_system_timers;
 wire a,b,c;system_timer_case #(.HZ(21484375)) old_nes(a);
 system_timer_case #(.HZ(66666667)) old_gba(b);system_timer_case #(.HZ(68750000)) fast_gba(c);
 initial begin wait(a&&b&&c);$display("GBA_SYSTEM_TIMERS_PASS");$finish;end
 initial begin #10000;$fatal(1,"timer test timeout");end
endmodule
