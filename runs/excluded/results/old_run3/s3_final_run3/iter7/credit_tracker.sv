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

  function automatic int unsigned dec_credit(input logic [3:0] f);
    if (f[3] == 1'b0) return 0;
    case (f[2:0])
      3'b000: return 0;
      3'b001: return 1;
      3'b010: return 2;
      3'b011: return 4;
      3'b100: return 8;
      3'b101: return 16;
      3'b110: return 32;
      3'b111: return 64;
    endcase
  endfunction

  function automatic logic [3:0] enc_credit_greedy(input int unsigned n);
    if (n == 0)        return 4'b1000;  // CXL.mem select bit = 1, 0 credits
    else if (n >= 64)  return 4'b1111;
    else if (n >= 32)  return 4'b1110;
    else if (n >= 16)  return 4'b1101;
    else if (n >= 8)   return 4'b1100;
    else if (n >= 4)   return 4'b1011;
    else if (n >= 2)   return 4'b1010;
    else               return 4'b1001;
  endfunction

  logic [6:0] snd [0:1];
  logic [7:0] pend [0:1];

  logic [3:0] req_field_c, data_field_c, rsp_field_c;
  logic       pending_c;

  always_comb begin
    if (DIRECTION == 0) begin
      req_field_c  = 4'b0000;
      data_field_c = enc_credit_greedy(pend[1]);
      rsp_field_c  = enc_credit_greedy(pend[0]);
    end else begin
      req_field_c  = enc_credit_greedy(pend[0]);
      data_field_c = enc_credit_greedy(pend[1]);
      rsp_field_c  = 4'b0000;
    end
    pending_c = (pend[0] != 0) || (pend[1] != 0);
  end

  assign crd_req_field  = req_field_c;
  assign crd_data_field = data_field_c;
  assign crd_rsp_field  = rsp_field_c;
  assign crd_pending    = pending_c;
  assign pend_0         = pend[0];
  assign pend_1         = pend[1];
  assign tx_credits_0   = snd[0];
  assign tx_credits_1   = snd[1];
  assign can_send       = {snd[1] != 0, snd[0] != 0};

  always_ff @(posedge clk) begin
    int unsigned add0, add1;
    int unsigned take0, take1;
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH;
      pend[1] <= RX_DEPTH;
    end else begin
      add0 = 0; add1 = 0;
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

      take0 = 0; take1 = 0;
      if (crd_taken) begin
        if (DIRECTION == 0) begin
          take0 = dec_credit(rsp_field_c);
          take1 = dec_credit(data_field_c);
        end else begin
          take0 = dec_credit(req_field_c);
          take1 = dec_credit(data_field_c);
        end
      end
      pend[0] <= (pend[0] - take0 + buf_free[0] > PEND_MAX) ? PEND_MAX :
                 pend[0] - take0 + buf_free[0];
      pend[1] <= (pend[1] - take1 + buf_free[1] > PEND_MAX) ? PEND_MAX :
                 pend[1] - take1 + buf_free[1];
    end
  end

endmodule
