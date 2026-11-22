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
  logic [7:0] add [1:0];
  logic [7:0] take_val [1:0];

  function automatic logic [3:0] enc_credit(input logic [7:0] n);
    logic [2:0] e;
    if (n == 0)        e = 3'b000;
    else if (n <= 1)   e = 3'b001;
    else if (n <= 2)   e = 3'b010;
    else if (n <= 4)   e = 3'b011;
    else if (n <= 8)   e = 3'b100;
    else if (n <= 16)  e = 3'b101;
    else if (n <= 32)  e = 3'b110;
    else               e = 3'b111;
    return {1'b1, e};
  endfunction

  function automatic logic [7:0] dec_credit(input logic [3:0] f);
    if (f[3] != 1'b1) return 8'd0;
    case (f[2:0])
      3'b000: return 8'd0;
      3'b001: return 8'd1;
      3'b010: return 8'd2;
      3'b011: return 8'd4;
      3'b100: return 8'd8;
      3'b101: return 8'd16;
      3'b110: return 8'd32;
      3'b111: return 8'd64;
    endcase
  endfunction

  always_comb begin
    if (DIRECTION == 0) begin
      add[0] = dec_credit(rx_reqcrd);
      add[1] = dec_credit(rx_datacrd);
      take_val[0] = dec_credit(crd_rsp_field);
      take_val[1] = dec_credit(crd_data_field);
    end else begin
      add[0] = dec_credit(rx_rspcrd);
      add[1] = dec_credit(rx_datacrd);
      take_val[0] = dec_credit(crd_req_field);
      take_val[1] = dec_credit(crd_data_field);
    end
  end

  always_comb begin
    if (DIRECTION == 0) begin
      crd_req_field = 4'b0000;
      crd_data_field = enc_credit(pend[1]);
      crd_rsp_field = enc_credit(pend[0]);
    end else begin
      crd_req_field = enc_credit(pend[0]);
      crd_data_field = enc_credit(pend[1]);
      crd_rsp_field = 4'b0000;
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
      snd[0] <= 7'd0;
      snd[1] <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      for (int i = 0; i < 2; i++) begin
        logic [7:0] snd_next;
        snd_next = snd[i];
        if (tx_send[i] && snd[i] != 0) snd_next = snd_next - 1;
        if (rx_crd_valid) snd_next = snd_next + add[i];
        if (snd_next > CREDIT_MAX) snd_next = CREDIT_MAX;
        snd[i] <= snd_next[6:0];

        logic [8:0] pend_next;
        pend_next = pend[i];
        if (crd_taken) begin
          if (pend_next >= take_val[i]) pend_next = pend_next - take_val[i];
          else pend_next = 0;
        end
        if (buf_free[i]) pend_next = pend_next + 1;
        if (pend_next > PEND_MAX) pend_next = PEND_MAX;
        pend[i] <= pend_next[7:0];
      end
    end
  end

endmodule
