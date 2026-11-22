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
    begin
      if (!f[3]) v = 7'd0;
      else case (f[2:0])
        3'd0: v = 7'd0;
        3'd1: v = 7'd1;
        3'd2: v = 7'd2;
        3'd3: v = 7'd4;
        3'd4: v = 7'd8;
        3'd5: v = 7'd16;
        3'd6: v = 7'd32;
        3'd7: v = 7'd64;
      endcase
      return v;
    end
  endfunction

  function automatic logic [6:0] largest_pow2(input logic [7:0] cnt);
    logic [6:0] v;
    begin
      if (cnt == 0) v = 7'd0;
      else if (cnt >= 64) v = 7'd64;
      else if (cnt >= 32) v = 7'd32;
      else if (cnt >= 16) v = 7'd16;
      else if (cnt >= 8)  v = 7'd8;
      else if (cnt >= 4)  v = 7'd4;
      else if (cnt >= 2)  v = 7'd2;
      else                v = 7'd1;
      return v;
    end
  endfunction

  function automatic logic [3:0] enc_credit(input logic [6:0] val);
    logic [2:0] e;
    begin
      if (val == 0)       e = 3'd0;
      else if (val == 1)  e = 3'd1;
      else if (val == 2)  e = 3'd2;
      else if (val == 4)  e = 3'd3;
      else if (val == 8)  e = 3'd4;
      else if (val == 16) e = 3'd5;
      else if (val == 32) e = 3'd6;
      else                e = 3'd7; // 64
      return {1'b1, e};
    end
  endfunction

  always_comb begin
    logic [6:0] ret_val_0, ret_val_1;
    ret_val_0 = largest_pow2(pend[0]);
    ret_val_1 = largest_pow2(pend[1]);
    if (DIRECTION == 0) begin
      crd_req_field  = 4'd0;
      crd_data_field = enc_credit(ret_val_1);
      crd_rsp_field  = enc_credit(ret_val_0);
    end else begin
      crd_req_field  = enc_credit(ret_val_0);
      crd_data_field = enc_credit(ret_val_1);
      crd_rsp_field  = 4'd0;
    end
    crd_pending = (pend[0] != 0) || (pend[1] != 0);
    pend_0 = pend[0];
    pend_1 = pend[1];
    tx_credits_0 = snd[0];
    tx_credits_1 = snd[1];
    can_send = {snd[1] != 0, snd[0] != 0};
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      logic [6:0] add0, add1;
      logic [7:0] next_pend_0, next_pend_1;
      logic [6:0] drain_val_0, drain_val_1;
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

      // Drain pending counters using the values that were sent (greedy largest power of two)
      drain_val_0 = dec_credit((DIRECTION == 0) ? crd_rsp_field : crd_req_field);
      drain_val_1 = dec_credit(crd_data_field);
      next_pend_0 = pend[0];
      next_pend_1 = pend[1];
      if (crd_taken) begin
        if (next_pend_0 >= drain_val_0) next_pend_0 = next_pend_0 - drain_val_0;
        else next_pend_0 = 8'd0;
        if (next_pend_1 >= drain_val_1) next_pend_1 = next_pend_1 - drain_val_1;
        else next_pend_1 = 8'd0;
      end
      next_pend_0 = (next_pend_0 + buf_free[0] > PEND_MAX) ? PEND_MAX : next_pend_0 + buf_free[0];
      next_pend_1 = (next_pend_1 + buf_free[1] > PEND_MAX) ? PEND_MAX : next_pend_1 + buf_free[1];
      pend[0] <= next_pend_0;
      pend[1] <= next_pend_1;
    end
  end

endmodule
