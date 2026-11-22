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

  logic [6:0] snd [0:1];
  logic [7:0] pend [0:1];

  function automatic logic [6:0] dec_credit (input logic [2:0] code);
    case (code)
      3'd0: dec_credit = 7'd0;
      3'd1: dec_credit = 7'd1;
      3'd2: dec_credit = 7'd2;
      3'd3: dec_credit = 7'd4;
      3'd4: dec_credit = 7'd8;
      3'd5: dec_credit = 7'd16;
      3'd6: dec_credit = 7'd32;
      3'd7: dec_credit = 7'd64;
    endcase
  endfunction

  function automatic logic [2:0] enc_credit (input logic [7:0] cnt);
    if (cnt == 0) enc_credit = 3'd0;
    else if (cnt >= 64) enc_credit = 3'd7;
    else if (cnt >= 32) enc_credit = 3'd6;
    else if (cnt >= 16) enc_credit = 3'd5;
    else if (cnt >= 8)  enc_credit = 3'd4;
    else if (cnt >= 4)  enc_credit = 3'd3;
    else if (cnt >= 2)  enc_credit = 3'd2;
    else                enc_credit = 3'd1;
  endfunction

  function automatic logic [3:0] make_field (input logic [7:0] pend_cnt);
    logic [2:0] code;
    code = enc_credit(pend_cnt);
    make_field = {1'b1, code};
  endfunction

  always_comb begin
    logic [7:0] pend_avail [0:1];
    pend_avail[0] = pend[0] + buf_free[0];
    pend_avail[1] = pend[1] + buf_free[1];

    tx_credits_0 = snd[0];
    tx_credits_1 = snd[1];
    can_send[0]  = (snd[0] != 0);
    can_send[1]  = (snd[1] != 0);
    pend_0       = pend[0];
    pend_1       = pend[1];
    crd_pending  = (pend_avail[0] != 0) || (pend_avail[1] != 0);

    if (DIRECTION == 0) begin
      crd_req_field  = 4'b0000;
      crd_data_field = make_field(pend_avail[1]);
      crd_rsp_field  = make_field(pend_avail[0]);
    end else begin
      crd_req_field  = make_field(pend_avail[0]);
      crd_data_field = make_field(pend_avail[1]);
      crd_rsp_field  = 4'b0000;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH;
      pend[1] <= RX_DEPTH;
    end else begin
      logic [7:0] snd_nxt [0:1];
      logic [8:0] pend_nxt [0:1];
      logic [7:0] pend_avail [0:1];

      pend_avail[0] = pend[0] + buf_free[0];
      pend_avail[1] = pend[1] + buf_free[1];

      for (int i = 0; i < 2; i++) begin
        snd_nxt[i]  = snd[i];
        pend_nxt[i] = pend_avail[i];
      end

      // Add returned credits
      if (DIRECTION == 0) begin
        if (rx_crd_valid && rx_reqcrd[3])  snd_nxt[0] = snd_nxt[0] + dec_credit(rx_reqcrd[2:0]);
        if (rx_crd_valid && rx_datacrd[3]) snd_nxt[1] = snd_nxt[1] + dec_credit(rx_datacrd[2:0]);
      end else begin
        if (rx_crd_valid && rx_rspcrd[3])  snd_nxt[0] = snd_nxt[0] + dec_credit(rx_rspcrd[2:0]);
        if (rx_crd_valid && rx_datacrd[3]) snd_nxt[1] = snd_nxt[1] + dec_credit(rx_datacrd[2:0]);
      end

      // Subtract sent messages (use updated credits)
      if (tx_send[0] && snd_nxt[0] != 0) snd_nxt[0] = snd_nxt[0] - 1;
      if (tx_send[1] && snd_nxt[1] != 0) snd_nxt[1] = snd_nxt[1] - 1;

      // Update pending credits
      if (crd_taken) begin
        if (DIRECTION == 0) begin
          pend_nxt[0] = pend_nxt[0] - dec_credit(crd_rsp_field[2:0]);
          pend_nxt[1] = pend_nxt[1] - dec_credit(crd_data_field[2:0]);
        end else begin
          pend_nxt[0] = pend_nxt[0] - dec_credit(crd_req_field[2:0]);
          pend_nxt[1] = pend_nxt[1] - dec_credit(crd_data_field[2:0]);
        end
      end

      for (int i = 0; i < 2; i++) begin
        if (snd_nxt[i] > CREDIT_MAX) snd[i] <= CREDIT_MAX;
        else                         snd[i] <= snd_nxt[i][6:0];
        if (pend_nxt[i] > PEND_MAX)  pend[i] <= PEND_MAX;
        else                         pend[i] <= pend_nxt[i][7:0];
      end
    end
  end

endmodule
