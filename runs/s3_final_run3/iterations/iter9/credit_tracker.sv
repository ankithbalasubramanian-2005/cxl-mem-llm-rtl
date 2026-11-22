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

  logic [6:0] snd_next [0:1];
  logic [7:0] pend_next [0:1];

  logic [6:0] tx_credits_0_reg, tx_credits_1_reg;
  logic [1:0] can_send_reg;

  function automatic logic [3:0] enc_credit (input logic [7:0] n);
    logic [2:0] e;
    begin
      if (n >= 64)       e = 3'b111;
      else if (n >= 32)  e = 3'b110;
      else if (n >= 16)  e = 3'b101;
      else if (n >= 8)   e = 3'b100;
      else if (n >= 4)   e = 3'b011;
      else if (n >= 2)   e = 3'b010;
      else if (n >= 1)   e = 3'b001;
      else               e = 3'b000;
      return {1'b1, e};
    end
  endfunction

  function automatic logic [7:0] dec_credit (input logic [3:0] f);
    logic [7:0] n;
    begin
      if (!f[3]) return 8'd0;
      case (f[2:0])
        3'b000: n = 8'd0;
        3'b001: n = 8'd1;
        3'b010: n = 8'd2;
        3'b011: n = 8'd4;
        3'b100: n = 8'd8;
        3'b101: n = 8'd16;
        3'b110: n = 8'd32;
        3'b111: n = 8'd64;
        default: n = 8'd0;
      endcase
      return n;
    end
  endfunction

  always_comb begin
    logic [7:0] add_snd [0:1];
    logic [7:0] sub_snd [0:1];
    logic [7:0] add_pend [0:1];
    logic [7:0] sub_pend [0:1];
    logic [6:0] snd_next_local [0:1];
    logic [7:0] pend_next_local [0:1];
    logic [3:0] crd_req_field_next, crd_data_field_next, crd_rsp_field_next;
    int i;

    for (i = 0; i < 2; i++) begin
      add_snd[i]   = 7'd0;
      sub_snd[i]   = 7'd0;
      add_pend[i]  = 8'd0;
      sub_pend[i]  = 8'd0;
      snd_next_local[i]  = snd[i];
      pend_next_local[i] = pend[i];
    end

    if (rx_crd_valid) begin
      if (DIRECTION == 0) begin
        if (rx_reqcrd[3])  add_snd[0] = dec_credit(rx_reqcrd);
        if (rx_datacrd[3]) add_snd[1] = dec_credit(rx_datacrd);
      end else begin
        if (rx_rspcrd[3])  add_snd[0] = dec_credit(rx_rspcrd);
        if (rx_datacrd[3]) add_snd[1] = dec_credit(rx_datacrd);
      end
    end

    sub_snd[0] = (tx_send[0] && snd[0] != 0) ? 7'd1 : 7'd0;
    sub_snd[1] = (tx_send[1] && snd[1] != 0) ? 7'd1 : 7'd0;

    snd_next_local[0] = snd[0] - sub_snd[0] + add_snd[0];
    snd_next_local[1] = snd[1] - sub_snd[1] + add_snd[1];
    if (snd_next_local[0] > CREDIT_MAX) snd_next_local[0] = CREDIT_MAX;
    if (snd_next_local[1] > CREDIT_MAX) snd_next_local[1] = CREDIT_MAX;

    add_pend[0] = buf_free[0] ? 8'd1 : 8'd0;
    add_pend[1] = buf_free[1] ? 8'd1 : 8'd0;

    if (DIRECTION == 0) begin
      crd_req_field_next  = 4'b0000;
      crd_data_field_next = enc_credit(pend[1]);
      crd_rsp_field_next  = enc_credit(pend[0]);
    end else begin
      crd_req_field_next  = enc_credit(pend[0]);
      crd_data_field_next = enc_credit(pend[1]);
      crd_rsp_field_next  = 4'b0000;
    end

    if (crd_taken) begin
      if (DIRECTION == 0) begin
        if (crd_rsp_field_next[3])  sub_pend[0] = dec_credit(crd_rsp_field_next);
        if (crd_data_field_next[3]) sub_pend[1] = dec_credit(crd_data_field_next);
      end else begin
        if (crd_req_field_next[3])  sub_pend[0] = dec_credit(crd_req_field_next);
        if (crd_data_field_next[3]) sub_pend[1] = dec_credit(crd_data_field_next);
      end
    end

    pend_next_local[0] = pend[0] - sub_pend[0] + add_pend[0];
    pend_next_local[1] = pend[1] - sub_pend[1] + add_pend[1];
    if (pend_next_local[0] > PEND_MAX) pend_next_local[0] = PEND_MAX;
    if (pend_next_local[1] > PEND_MAX) pend_next_local[1] = PEND_MAX;

    snd_next[0]  = snd_next_local[0];
    snd_next[1]  = snd_next_local[1];
    pend_next[0] = pend_next_local[0];
    pend_next[1] = pend_next_local[1];

    pend_0 = pend[0];
    pend_1 = pend[1];

    crd_pending = (pend[0] != 0) || (pend[1] != 0);

    crd_req_field  = crd_req_field_next;
    crd_data_field = crd_data_field_next;
    crd_rsp_field  = crd_rsp_field_next;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]              <= 7'd0;
      snd[1]              <= 7'd0;
      pend[0]             <= RX_DEPTH[7:0];
      pend[1]             <= RX_DEPTH[7:0];
      tx_credits_0_reg    <= 7'd0;
      tx_credits_1_reg    <= 7'd0;
      can_send_reg        <= 2'b00;
    end else begin
      snd[0]              <= snd_next[0];
      snd[1]              <= snd_next[1];
      pend[0]             <= pend_next[0];
      pend[1]             <= pend_next[1];
      tx_credits_0_reg    <= snd_next[0];
      tx_credits_1_reg    <= snd_next[1];
      can_send_reg        <= {snd_next[1] != 0, snd_next[0] != 0};
    end
  end

  assign tx_credits_0 = tx_credits_0_reg;
  assign tx_credits_1 = tx_credits_1_reg;
  assign can_send     = can_send_reg;

endmodule
