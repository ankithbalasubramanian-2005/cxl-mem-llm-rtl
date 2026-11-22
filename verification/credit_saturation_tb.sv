`timescale 1ns/1ps
module credit_saturation_tb;
  parameter integer DIRECTION = 0;
  reg clk=0, rst_n=0;
  always #5 clk=~clk;
  reg [1:0] tx_send=0, buf_free=0;
  reg rx_crd_valid=0, crd_taken=0;
  reg [3:0] rx_reqcrd=0, rx_datacrd=0, rx_rspcrd=0;
  wire [6:0] tx_credits_0,tx_credits_1;
  wire [1:0] can_send;
  wire [3:0] crd_req_field,crd_data_field,crd_rsp_field;
  wire crd_pending;
  wire [7:0] pend_0,pend_1;
  credit_tracker #(.DIRECTION(DIRECTION)) dut(.*);
  task tick;
    begin @(posedge clk); #1; @(negedge clk); end
  endtask
  initial begin
    tick(); rst_n=1;
    if (pend_0 !== 16 || pend_1 !== 16) $fatal(1,"Reset failed");
    buf_free=2'b11;
    repeat (239) tick();
    if (pend_0 !== 255 || pend_1 !== 255) $fatal(1,"Setup failed: %0d %0d",pend_0,pend_1);
    crd_taken=1;
    // Old pending=255; outgoing code=7 returns 64; one buffer frees.
    // Contract: min(255 - 64 + 1, 255) = 192, on both channels.
    tick();
    $display("DIRECTION=%0d expected=192,192 observed=%0d,%0d",DIRECTION,pend_0,pend_1);
    if (pend_0 !== 192 || pend_1 !== 192) $fatal(1,"Pending-credit saturation/drain ordering violates section 8.12");
    $display("PASS targeted saturation/drain test");
    $finish;
  end
  initial begin #100000; $fatal(1,"Timeout"); end
endmodule
