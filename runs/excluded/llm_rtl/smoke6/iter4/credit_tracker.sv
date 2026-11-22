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

  function automatic logic [6:0] dec_cred(input logic [3:0] f);
    logic [6:0] v;
    begin
      if (!f[3]) v = 7'd0;
      else case (f[2:0])
        3'b000: v = 7'd0;
        3'b001: v = 7'd1;
        3'b010: v = 7'd2;
        3'b011: v = 7'd4;
        3'b100: v = 7'd8;
        3'b101: v = 7'd16;
        3'b110: v = 7'd32;
        3'b111: v = 7'd64;
      endcase
      return v;
    end
  endfunction

  function automatic logic [3:0] enc_cred(input logic [7:0] v);
    logic [3:0] f;
    begin
      if (v == 0) f = 4'b1000;
      else if (v >= 64) f = 4'b1111;
      else if (v >= 32) f = 4'b1110;
      else if (v >= 16) f = 4'b1101;
      else if (v >= 8)  f = 4'b1100;
      else if (v >= 4)  f = 4'b1011;
      else if (v >= 2)  f = 4'b1010;
      else              f = 4'b1001;
      return f;
    end
  endfunction

  logic [6:0] add0, add1;
  logic [7:0] take0, take1;

  always_comb begin
    can_send[0] = (snd[0] != 0);
    can_send[1] = (snd[1] != 0);
    crd_pending = (pend[0] != 0) || (pend[1] != 0);
    pend_0 = pend[0];
    pend_1 = pend[1];

    if (DIRECTION == 0) begin
      crd_req_field  = 4'b0000;
      crd_data_field = enc_cred(pend[1]);
      crd_rsp_field  = enc_cred(pend[0]);
    end else begin
      crd_req_field  = enc_cred(pend[0]);
      crd_data_field = enc_cred(pend[1]);
      crd_rsp_field  = 4'b0000;
    end
  end

  always_comb begin
    add0 = 7'd0; add1 = 7'd0;
    if (rx_crd_valid) begin
      if (DIRECTION == 0) begin
        add0 = dec_cred(rx_reqcrd);
        add1 = dec_cred(rx_datacrd);
      end else begin
        add0 = dec_cred(rx_rspcrd);
        add1 = dec_cred(rx_datacrd);
      end
    end
  end

  always_comb begin
    take0 = 8'd0; take1 = 8'd0;
    if (crd_taken) begin
      if (DIRECTION == 0) begin
        take0 = dec_cred(crd_rsp_field);
        take1 = dec_cred(crd_data_field);
      end else begin
        take0 = dec_cred(crd_req_field);
        take1 = dec_cred(crd_data_field);
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      logic [7:0] snd0_nxt, snd1_nxt;
      logic [8:0] pend0_nxt, pend1_nxt;

      snd0_nxt = snd[0] - (tx_send[0] && snd[0] != 0) + add0;
      snd1_nxt = snd[1] - (tx_send[1] && snd[1] != 0) + add1;
      snd[0]  <= (snd0_nxt > CREDIT_MAX) ? CREDIT_MAX : snd0_nxt[6:0];
      snd[1]  <= (snd1_nxt > CREDIT_MAX) ? CREDIT_MAX : snd1_nxt[6:0];

      pend0_nxt = pend[0] - take0 + buf_free[0];
      pend1_nxt = pend[1] - take1 + buf_free[1];
      pend[0] <= (pend0_nxt > PEND_MAX) ? PEND_MAX : pend0_nxt[7:0];
      pend[1] <= (pend1_nxt > PEND_MAX) ? PEND_MAX : pend1_nxt[7:0];
    end
  end

  assign tx_credits_0 = snd[0];
  assign tx_credits_1 = snd[1];

endmodule
