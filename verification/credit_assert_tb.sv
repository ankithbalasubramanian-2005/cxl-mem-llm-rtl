`timescale 1ns/1ps
module credit_assert_tb;
  parameter integer DIRECTION=0;
  reg clk=0,rst_n=0;always #5 clk=~clk;
  reg [1:0] tx_send=0,buf_free=0;
  reg rx_crd_valid=0,crd_taken=0;
  reg [3:0] rx_reqcrd=0,rx_datacrd=0,rx_rspcrd=0;
  wire [6:0] tx_credits_0,tx_credits_1;
  wire [1:0] can_send;
  wire [3:0] crd_req_field,crd_data_field,crd_rsp_field;
  wire crd_pending;wire [7:0] pend_0,pend_1;
  credit_tracker #(.DIRECTION(DIRECTION)) dut(.*);
  credit_tracker_assertions #(.DIRECTION(DIRECTION)) monitor(.*);
  reg [31:0] rng=32'h1badf00d;
  function automatic [31:0] step(input reg [31:0] x);
    reg [31:0] y;begin y=x^(x<<13);y=y^(y>>17);step=y^(y<<5);end
  endfunction
  task tick;begin @(posedge clk);#2;@(negedge clk);end endtask
  integer i;
  initial begin
    tick();rst_n=1;
    // Saturation and simultaneous drain/free: first exposes the new S2R2 defect.
    buf_free=3;repeat(239) tick();crd_taken=1;tick();
    buf_free=0;repeat(10) tick();crd_taken=0;
    // Receive + send together; ignored cache fields; zero-credit send; clamp.
    rx_crd_valid=1;rx_reqcrd=15;rx_datacrd=15;rx_rspcrd=15;tick();
    tx_send=3;tick();rx_reqcrd=7;rx_datacrd=7;rx_rspcrd=7;tick();
    for(i=0;i<2000;i=i+1) begin
      rng=step(rng);tx_send=rng[1:0];buf_free=rng[3:2];crd_taken=rng[4];
      rx_crd_valid=rng[5];rx_reqcrd=rng[9:6];rx_datacrd=rng[13:10];rx_rspcrd=rng[17:14];
      rst_n=(i%251!=0);tick();
    end
    $display("PASS credit assertions D%0d: directed saturation, simultaneous events, 2000 deterministic-random cycles",DIRECTION);$finish;
  end
  initial begin #1000000;$fatal(1,"TB_TIMEOUT");end
endmodule
