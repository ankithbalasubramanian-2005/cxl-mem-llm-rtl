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

  assign tx_credits_0 = snd[0];
  assign tx_credits_1 = snd[1];
  assign can_send = {snd[1] != 0, snd[0] != 0};
  assign pend_0 = pend[0];
  assign pend_1 = pend[1];
  assign crd_pending = (pend[0] != 0) || (pend[1] != 0);

  function automatic logic [2:0] enc_credit(input logic [7:0] cnt);
    logic [2:0] c;
    begin
      if      (cnt >= 64) c = 3'd7;
      else if (cnt >= 32) c = 3'd6;
      else if (cnt >= 16) c = 3'd5;
      else if (cnt >=  8) c = 3'd4;
      else if (cnt >=  4) c = 3'd3;
      else if (cnt >=  2) c = 3'd2;
      else if (cnt >=  1) c = 3'd1;
      else                c = 3'd0;
      return c;
    end
  endfunction

  function automatic logic [7:0] dec_credit(input logic [2:0] code);
    logic [7:0] v;
    begin
      unique case (code)
        3'd0: v = 8'd0;
        3'd1: v = 8'd1;
        3'd2: v = 8'd2;
        3'd3: v = 8'd4;
        3'd4: v = 8'd8;
        3'd5: v = 8'd16;
        3'd6: v = 8'd32;
        3'd7: v = 8'd64;
        default: v = 8'd0;
      endcase
      return v;
    end
  endfunction

  logic [3:0] req_field_c, data_field_c, rsp_field_c;
  logic [7:0] sub_pend_0, sub_pend_1;
  logic [7:0] add_snd_0, add_snd_1;
  logic       sub_snd_0, sub_snd_1;

  always_comb begin
    // Output fields based on current pend (registered)
    if (DIRECTION == 0) begin
      req_field_c  = 4'b0000;
      data_field_c = {1'b1, enc_credit(pend[1])};
      rsp_field_c  = {1'b1, enc_credit(pend[0])};
    end else begin
      req_field_c  = {1'b1, enc_credit(pend[0])};
      data_field_c = {1'b1, enc_credit(pend[1])};
      rsp_field_c  = 4'b0000;
    end

    // Sender credit additions from received fields
    add_snd_0 = 0;
    add_snd_1 = 0;
    if (rx_crd_valid) begin
      if (DIRECTION == 0) begin
        if (rx_reqcrd[3])  add_snd_0 = dec_credit(rx_reqcrd[2:0]);
        if (rx_datacrd[3]) add_snd_1 = dec_credit(rx_datacrd[2:0]);
      end else begin
        if (rx_rspcrd[3])  add_snd_0 = dec_credit(rx_rspcrd[2:0]);
        if (rx_datacrd[3]) add_snd_1 = dec_credit(rx_datacrd[2:0]);
      end
    end

    // Sender credit decrements from tx_send
    sub_snd_0 = (tx_send[0] && snd[0] != 0);
    sub_snd_1 = (tx_send[1] && snd[1] != 0);

    // Pending credit decrements from crd_taken (greedy drain based on current pend)
    sub_pend_0 = 0;
    sub_pend_1 = 0;
    if (crd_taken) begin
      if (DIRECTION == 0) begin
        sub_pend_0 = dec_credit(rsp_field_c[2:0]);
        sub_pend_1 = dec_credit(data_field_c[2:0]);
      end else begin
        sub_pend_0 = dec_credit(req_field_c[2:0]);
        sub_pend_1 = dec_credit(data_field_c[2:0]);
      end
    end
  end

  // Next-state logic
  logic [6:0] snd_n [0:1];
  logic [7:0] pend_n [0:1];

  always_comb begin
    // Sender counters: subtract sends, add received credits, saturate
    snd_n[0] = snd[0] - sub_snd_0 + add_snd_0;
    snd_n[1] = snd[1] - sub_snd_1 + add_snd_1;
    if (snd_n[0] > CREDIT_MAX) snd_n[0] = CREDIT_MAX;
    if (snd_n[1] > CREDIT_MAX) snd_n[1] = CREDIT_MAX;

    // Pending counters: subtract returned credits, add buf_free, saturate
    pend_n[0] = pend[0] - sub_pend_0 + buf_free[0];
    pend_n[1] = pend[1] - sub_pend_1 + buf_free[1];
    if (pend_n[0] > PEND_MAX) pend_n[0] = PEND_MAX;
    if (pend_n[1] > PEND_MAX) pend_n[1] = PEND_MAX;
  end

  // Registers
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0] <= 7'd0;
      snd[1] <= 7'd0;
      pend[0] <= RX_DEPTH;
      pend[1] <= RX_DEPTH;
    end else begin
      snd[0] <= snd_n[0];
      snd[1] <= snd_n[1];
      pend[0] <= pend_n[0];
      pend[1] <= pend_n[1];
    end
  end

  // Output assignments
  assign crd_req_field  = req_field_c;
  assign crd_data_field = data_field_c;
  assign crd_rsp_field  = rsp_field_c;

endmodule
