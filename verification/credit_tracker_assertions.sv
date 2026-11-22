// Simulation-only, black-box SystemVerilog immediate assertions.
// Derived independently from recovered specification section 8.12.
// Attach as a separate monitor; do not change the DUT or frozen judge.
`timescale 1ns/1ps
module credit_tracker_assertions #(
  parameter integer DIRECTION=0, RX_DEPTH=16, CREDIT_MAX=64, PEND_MAX=255
)(
  input wire clk,rst_n,rx_crd_valid,crd_taken,
  input wire [1:0] tx_send,buf_free,can_send,
  input wire [6:0] tx_credits_0,tx_credits_1,
  input wire [7:0] pend_0,pend_1,
  input wire [3:0] rx_reqcrd,rx_datacrd,rx_rspcrd,
  input wire [3:0] crd_req_field,crd_data_field,crd_rsp_field,
  input wire crd_pending
);
  integer snd0=0,snd1=0,p0=RX_DEPTH,p1=RX_DEPTH;
  integer add0,add1,next_s0,next_s1,next_p0,next_p1;
  reg initialized=0;
  function automatic integer decode(input reg [3:0] field);
    decode=(!field[3] || field[2:0]==0) ? 0 : (1 << (field[2:0]-1));
  endfunction
  function automatic [3:0] encode(input integer n);
    integer k;
    begin
      encode=4'h8;
      for(k=1;k<=7;k=k+1) if(n >= (1 << (k-1))) encode=8+k;
    end
  endfunction
  task check_outputs;
    begin
      assert(tx_credits_0 === snd0[6:0] && tx_credits_1 === snd1[6:0])
        else $fatal(1,"A_CREDIT_SENDER expected=%0d,%0d observed=%0d,%0d",snd0,snd1,tx_credits_0,tx_credits_1);
      assert(pend_0 === p0[7:0] && pend_1 === p1[7:0])
        else $fatal(1,"A_CREDIT_PENDING expected=%0d,%0d observed=%0d,%0d",p0,p1,pend_0,pend_1);
      assert(can_send === {(snd1!=0),(snd0!=0)}) else $fatal(1,"A_CAN_SEND");
      assert(crd_pending === ((p0!=0)||(p1!=0))) else $fatal(1,"A_PENDING_FLAG");
      assert(crd_data_field === encode(p1)) else $fatal(1,"A_DATA_ENCODING");
      if(DIRECTION==0) begin
        assert(crd_req_field === 4'b0) else $fatal(1,"A_RESERVED_REQ_FIELD");
        assert(crd_rsp_field === encode(p0)) else $fatal(1,"A_RSP_ENCODING");
      end else begin
        assert(crd_rsp_field === 4'b0) else $fatal(1,"A_RESERVED_RSP_FIELD");
        assert(crd_req_field === encode(p0)) else $fatal(1,"A_REQ_ENCODING");
      end
    end
  endtask
  always @(posedge clk) begin
    if(initialized) check_outputs();
    if(!rst_n) begin snd0=0;snd1=0;p0=RX_DEPTH;p1=RX_DEPTH; end
    else begin
      add0=rx_crd_valid ? decode(DIRECTION==0 ? rx_reqcrd : rx_rspcrd) : 0;
      add1=rx_crd_valid ? decode(rx_datacrd) : 0;
      next_s0=snd0-((tx_send[0] && snd0!=0)?1:0)+add0;
      next_s1=snd1-((tx_send[1] && snd1!=0)?1:0)+add1;
      next_p0=p0-(crd_taken ? decode(encode(p0)):0)+buf_free[0];
      next_p1=p1-(crd_taken ? decode(encode(p1)):0)+buf_free[1];
      snd0=next_s0>CREDIT_MAX ? CREDIT_MAX:next_s0;
      snd1=next_s1>CREDIT_MAX ? CREDIT_MAX:next_s1;
      p0=next_p0>PEND_MAX ? PEND_MAX:next_p0;
      p1=next_p1>PEND_MAX ? PEND_MAX:next_p1;
    end
    initialized=1;
    #1; check_outputs();
  end
endmodule
