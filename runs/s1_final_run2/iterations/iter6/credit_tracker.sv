module credit_tracker #(
  parameter int DIRECTION  = 0,
  parameter int RX_DEPTH   = 16,
  parameter int CREDIT_MAX = 64,
  parameter int PEND_MAX   = 255
) (
  input  logic       clk,
  input  logic       rst_n,
  input  logic [1:0] tx_send,
  output logic [6:0] tx_credits_0,
  output logic [6:0] tx_credits_1,
  output logic [1:0] can_send,
  input  logic       rx_crd_valid,
  input  logic [3:0] rx_reqcrd,
  input  logic [3:0] rx_datacrd,
  input  logic [3:0] rx_rspcrd,
  input  logic [1:0] buf_free,
  output logic [3:0] crd_req_field,
  output logic [3:0] crd_data_field,
  output logic [3:0] crd_rsp_field,
  input  logic       crd_taken,
  output logic       crd_pending,
  output logic [7:0] pend_0,
  output logic [7:0] pend_1
);

  logic [6:0] snd [1:0];
  logic [7:0] pend [1:0];

  function automatic logic [6:0] dec_credit(input logic [3:0] f);
    logic [6:0] v;
    if (f[3] == 1'b0) v = 7'd0;
    else begin
      case (f[2:0])
        3'd0: v = 7'd0;
        3'd1: v = 7'd1;
        3'd2: v = 7'd2;
        3'd3: v = 7'd4;
        3'd4: v = 7'd8;
        3'd5: v = 7'd16;
        3'd6: v = 7'd32;
        3'd7: v = 7'd64;
      endcase
    end
    return v;
  endfunction

  function automatic logic [3:0] encode_credit_value(input logic [6:0] val);
    logic [2:0] e;
    case (val)
      7'd0:   e = 3'd0;
      7'd1:   e = 3'd1;
      7'd2:   e = 3'd2;
      7'd4:   e = 3'd3;
      7'd8:   e = 3'd4;
      7'd16:  e = 3'd5;
      7'd32:  e = 3'd6;
      7'd64:  e = 3'd7;
      default: e = 3'd0;
    endcase
    return {1'b1, e};
  endfunction

  function automatic logic [3:0] take_largest(input logic [7:0] cnt);
    logic [6:0] largest;
    if (cnt == 0) largest = 7'd0;
    else if (cnt >= 64) largest = 7'd64;
    else if (cnt >= 32) largest = 7'd32;
    else if (cnt >= 16) largest = 7'd16;
    else if (cnt >= 8)  largest = 7'd8;
    else if (cnt >= 4)  largest = 7'd4;
    else if (cnt >= 2)  largest = 7'd2;
    else                largest = 7'd1;
    return encode_credit_value(largest);
  endfunction

  assign tx_credits_0 = snd[0];
  assign tx_credits_1 = snd[1];
  assign can_send     = {snd[1] != 0, snd[0] != 0};
  assign pend_0       = pend[0];
  assign pend_1       = pend[1];
  assign crd_pending  = (pend[0] != 0) || (pend[1] != 0);

  always_comb begin
    if (DIRECTION == 0) begin
      crd_req_field  = 4'b0000;
      crd_data_field = take_largest(pend[1]);
      crd_rsp_field  = take_largest(pend[0]);
    end else begin
      crd_req_field  = take_largest(pend[0]);
      crd_data_field = take_largest(pend[1]);
      crd_rsp_field  = 4'b0000;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      logic [6:0] add0, add1;
      logic [7:0] next_pend0, next_pend1;
      add0 = 7'd0; add1 = 7'd0;
      if (rx_crd_valid) begin
        if (DIRECTION == 0) begin
          add0 = dec_credit(rx_reqcrd);
          add1 = dec_credit(rx_datacrd);
        end else begin
          add0 = dec_credit(rx_rspcrd);
          add1 = dec_credit(rx_datacrd);
        end
      end
      snd[0] <= (snd[0] - (tx_send[0] && snd[0] != 0) + add0 > CREDIT_MAX) ? CREDIT_MAX :
                snd[0] - (tx_send[0] && snd[0] != 0) + add0;
      snd[1] <= (snd[1] - (tx_send[1] && snd[1] != 0) + add1 > CREDIT_MAX) ? CREDIT_MAX :
                snd[1] - (tx_send[1] && snd[1] != 0) + add1;

      next_pend0 = pend[0];
      next_pend1 = pend[1];
      if (crd_taken) begin
        if (DIRECTION == 0) begin
          logic [6:0] dec_data, dec_rsp;
          dec_data = dec_credit(crd_data_field);
          dec_rsp  = dec_credit(crd_rsp_field);
          next_pend1 = (pend[1] >= dec_data) ? pend[1] - dec_data : 8'd0;
          next_pend0 = (pend[0] >= dec_rsp)  ? pend[0] - dec_rsp  : 8'd0;
        end else begin
          logic [6:0] dec_req, dec_data;
          dec_req  = dec_credit(crd_req_field);
          dec_data = dec_credit(crd_data_field);
          next_pend0 = (pend[0] >= dec_req)  ? pend[0] - dec_req  : 8'd0;
          next_pend1 = (pend[1] >= dec_data) ? pend[1] - dec_data : 8'd0;
        end
      end
      next_pend0 = (next_pend0 + buf_free[0] > PEND_MAX) ? PEND_MAX : next_pend0 + buf_free[0];
      next_pend1 = (next_pend1 + buf_free[1] > PEND_MAX) ? PEND_MAX : next_pend1 + buf_free[1];
      pend[0] <= next_pend0;
      pend[1] <= next_pend1;
    end
  end

endmodule
