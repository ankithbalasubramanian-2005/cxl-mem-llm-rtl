`timescale 1ns/1ps
module packer_assert_tb;
  parameter integer DIRECTION=0,MAX_CHUNKS=8;
  reg clk=0,rst_n=0;always #5 clk=~clk;
  reg msg_valid=0,msg_kind=0,msg_poison=0,chunks_ovr_en=0,force_llcrd=0,flit_ready=0;
  reg [3:0] msg_opcode=0,chunks_ovr=0,crd_req_field=0,crd_data_field=8,crd_rsp_field=0;
  reg [51:0] msg_addr=0;reg [15:0] msg_tag=0;reg [63:0] msg_byte_en=0;
  reg [128*MAX_CHUNKS-1:0] msg_data=0;
  wire msg_ready,crd_taken,flit_valid,flit_is_control,flit_is_alldata;
  wire [527:0] flit_out;
  flit_packer #(.DIRECTION(DIRECTION),.MAX_CHUNKS(MAX_CHUNKS)) dut(.*);
  flit_packer_assertions #(.DIRECTION(DIRECTION),.MAX_CHUNKS(MAX_CHUNKS)) monitor(.*);
  reg [31:0] rng=32'hc001cafe;
  function automatic [31:0] step(input reg [31:0] x);
    reg [31:0] y;begin y=x^(x<<13);y=y^(y>>17);step=y^(y<<5);end
  endfunction
  task tick;begin @(posedge clk);#2;@(negedge clk);end endtask
  integer i,j,n;
  initial begin
    tick();rst_n=1;flit_ready=1;
    // Sweep every legal override, with rollover, LLCRD deferral and backpressure.
    for(n=0;n<=8;n=n+1) begin
      msg_valid=1;msg_kind=1;msg_opcode=DIRECTION==0?2:0;
      chunks_ovr_en=1;chunks_ovr=n;force_llcrd=0;flit_ready=1;
      tick();msg_valid=0;force_llcrd=1;flit_ready=0;tick();
      force_llcrd=0;tick();flit_ready=1;repeat(7)tick();
    end
    // Vary source offers as allowed by this project's offered-message contract.
    for(i=0;i<2000;i=i+1) begin
      rng=step(rng);rst_n=(i%251!=0);msg_valid=rng[0];msg_kind=rng[1];
      flit_ready=rng[2];force_llcrd=(rng[6:3]==0);chunks_ovr_en=rng[7];chunks_ovr=rng[11:8]%9;
      msg_opcode=DIRECTION==0?(rng[12]?2:1):0;
      msg_addr={rng[19:0],rng};msg_tag=rng[15:0];msg_poison=rng[13];msg_byte_en={rng,~rng};
      for(j=0;j<MAX_CHUNKS;j=j+1)msg_data[128*j+:128]={rng,32'(j),~rng,32'(i)};
      crd_req_field=DIRECTION==0?0:8|rng[16:14];crd_data_field=8|rng[19:17];
      crd_rsp_field=DIRECTION==0?8|rng[22:20]:0;
      tick();
    end
    $display("PASS packer assertions D%0d: chunk sweep 0..8, stalls, LLCRD, resets, 2000 deterministic-random cycles",DIRECTION);$finish;
  end
  initial begin #1000000;$fatal(1,"TB_TIMEOUT");end
endmodule
