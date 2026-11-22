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

  logic [6:0] add_snd [0:1];
  logic [7:0] sub_pend [0:1];

  function automatic logic [6:0] dec_credit(input logic [2:0] code);
    case (code)
      3'd0: dec_credit = 7'd0;
      3'd1: dec_credit = 7'd1;
      3'd2: dec_credit = 7'd2;
      3'd3: dec_credit = 7'd4;
      3'd4: dec_credit = 7'd8;
      3'd5: dec_credit = 7'd16;
      3'd6: dec_credit = 7'd32;
      3'd7: dec_credit = 7'd64;
      default: dec_credit = 7'd0;
    endcase
  endfunction

  function automatic logic [2:0] enc_credit(input logic [7:0] val);
    if (val >= 8'd64)      enc_credit = 3'd7;
    else if (val >= 8'd32) enc_credit = 3'd6;
    else if (val >= 8'd16) enc_credit = 3'd5;
    else if (val >= 8'd8)  enc_credit = 3'd4;
    else if (val >= 8'd4)  enc_credit = 3'd3;
    else if (val >= 8'd2)  enc_credit = 3'd2;
    else if (val >= 8'd1)  enc_credit = 3'd1;
    else                   enc_credit = 3'd0;
  endfunction

  always_comb begin
    add_snd[0] = 7'd0;
    add_snd[1] = 7'd0;
    if (rx_crd_valid) begin
      if (DIRECTION == 0) begin
        if (rx_reqcrd[3])   add_snd[0] = dec_credit(rx_reqcrd[2:0]);
        if (rx_datacrd[3])  add_snd[1] = dec_credit(rx_datacrd[2:0]);
      end else begin
        if (rx_rspcrd[3])   add_snd[0] = dec_credit(rx_rspcrd[2:0]);
        if (rx_datacrd[3])  add_snd[1] = dec_credit(rx_datacrd[2:0]);
      end
    end
  end

  always_comb begin
    sub_pend[0] = 8'd0;
    sub_pend[1] = 8'd0;
    if (crd_taken) begin
      if (DIRECTION == 0) begin
        sub_pend[0] = dec_credit(crd_rsp_field[2:0]);
        sub_pend[1] = dec_credit(crd_data_field[2:0]);
      end else begin
        sub_pend[0] = dec_credit(crd_req_field[2:0]);
        sub_pend[1] = dec_credit(crd_data_field[2:0]);
      end
    end
  end

  always_comb begin
    if (DIRECTION == 0) begin
      crd_req_field  = 4'b0000;
      crd_data_field = (pend[1] == 0) ? 4'b1000 : {1'b1, enc_credit(pend[1])};
      crd_rsp_field  = (pend[0] == 0) ? 4'b1000 : {1'b1, enc_credit(pend[0])};
    end else begin
      crd_req_field  = (pend[0] == 0) ? 4'b1000 : {1'b1, enc_credit(pend[0])};
      crd_data_field = (pend[1] == 0) ? 4'b1000 : {1'b1, enc_credit(pend[1])};
      crd_rsp_field  = 4'b0000;
    end
  end

  assign can_send    = {snd[1] != 0, snd[0] != 0};
  assign tx_credits_0 = snd[0];
  assign tx_credits_1 = snd[1];
  assign pend_0       = pend[0];
  assign pend_1       = pend[1];
  assign crd_pending  = (pend[0] != 0) || (pend[1] != 0);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      logic [7:0] snd0_n, snd1_n;
      logic [8:0] pend0_n, pend1_n;

      snd0_n = snd[0] - (tx_send[0] && snd[0] != 0) + add_snd[0];
      snd1_n = snd[1] - (tx_send[1] && snd[1] != 0) + add_snd[1];
      if (snd0_n > CREDIT_MAX) snd0_n = CREDIT_MAX;
      if (snd1_n > CREDIT_MAX) snd1_n = CREDIT_MAX;
      snd[0] <= snd0_n[6:0];
      snd[1] <= snd1_n[6:0];

      pend0_n = pend[0] - sub_pend[0] + buf_free[0];
      pend1_n = pend[1] - sub_pend[1] + buf_free[1];
      if (pend0_n > PEND_MAX) pend0_n = PEND_MAX;
      if (pend1_n > PEND_MAX) pend1_n = PEND_MAX;
      pend[0] <= pend0_n[7:0];
      pend[1] <= pend1_n[7:0];
    end
  end

endmodule
