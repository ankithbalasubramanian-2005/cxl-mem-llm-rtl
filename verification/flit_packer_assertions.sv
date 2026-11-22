// Simulation-only immediate assertions, based on specification section 8.12.
// Tracks control/rollover state independently; does not duplicate field packing.
`timescale 1ns/1ps
module flit_packer_assertions #(
  parameter integer DIRECTION=0,MAX_CHUNKS=8
)(
  input wire clk,rst_n,msg_valid,msg_ready,msg_kind,force_llcrd,
  input wire chunks_ovr_en,flit_valid,flit_ready,flit_is_control,flit_is_alldata,crd_taken,
  input wire [3:0] msg_opcode,chunks_ovr,crd_req_field,crd_data_field,crd_rsp_field,
  input wire [527:0] flit_out
);
  integer rem=0,total,oldrem;
  reg lat=0,initialized=0,free_slot,eff,expect_ready,expect_taken;
  reg oldvalid,oldcontrol,olddata,expect_valid,expect_control,expect_data;
  reg [527:0] oldflit;
  reg [3:0] saved_req,saved_data,saved_rsp;
  always @(posedge clk) begin
    free_slot=(!flit_valid || flit_ready);eff=lat || force_llcrd;
    expect_ready=rst_n && free_slot && rem==0 && !eff;
    expect_taken=rst_n && free_slot && ((rem>0 && rem<=3) || (rem==0 && (eff || msg_valid)));
    if(initialized) begin
      assert(msg_ready === expect_ready) else $fatal(1,"A_MSG_READY");
      assert(crd_taken === expect_taken) else $fatal(1,"A_CREDIT_TAKEN");
    end
    oldvalid=flit_valid;oldcontrol=flit_is_control;olddata=flit_is_alldata;oldflit=flit_out;
    expect_valid=oldvalid;expect_control=oldcontrol;expect_data=olddata;
    saved_req=crd_req_field;saved_data=crd_data_field;saved_rsp=crd_rsp_field;
    oldrem=rem;
    if(!rst_n) begin
      rem=0;lat=0;expect_valid=0;expect_control=0;expect_data=0;
    end else begin
      lat=eff;
      if(free_slot) begin
        expect_valid=1;expect_control=0;expect_data=0;
        if(rem>0) begin
          expect_data=(rem>3);rem=(rem>3)?rem-4:0;
        end else if(eff) begin expect_control=1;lat=0; end
        else if(msg_valid) begin
          if(chunks_ovr_en) total=chunks_ovr;
          else if(!msg_kind) total=0;
          else total=(DIRECTION==0 && msg_opcode==2)?5:4;
          rem=(total>3)?total-3:0;
        end else expect_valid=0;
      end
    end
    initialized=1;
    #1;
    assert(flit_valid === expect_valid) else $fatal(1,"A_FLIT_VALID");
    if(!rst_n) begin
      assert(flit_out === 528'b0 && flit_is_control === 1'b0 && flit_is_alldata === 1'b0)
        else $fatal(1,"A_RESET_OUTPUTS");
    end else if(!free_slot) begin
      assert({flit_valid,flit_is_control,flit_is_alldata,flit_out} === {oldvalid,oldcontrol,olddata,oldflit})
        else $fatal(1,"A_BACKPRESSURE_STABLE");
    end else if(expect_valid) begin
      assert(flit_is_control === expect_control && flit_is_alldata === expect_data)
        else $fatal(1,"A_ROLLOVER_LLCRD_PRIORITY");
      assert(flit_out[527:512] === 16'b0) else $fatal(1,"A_CRC_SCOPE_ZERO");
      if(!expect_data) begin
        assert(flit_out[27:24] === saved_req && flit_out[31:28] === saved_data && flit_out[23:20] === saved_rsp)
          else $fatal(1,"A_HEADER_CREDIT_CAPTURE");
        assert(flit_out[0] === expect_control) else $fatal(1,"A_HEADER_TYPE");
      end
      if(expect_control) begin
        assert(flit_out[511:32] === 480'b0) else $fatal(1,"A_LLCRD_RESERVED");
        assert(flit_out[19:1] === 19'b0) else $fatal(1,"A_LLCRD_FORMAT");
      end
    end
  end
endmodule
