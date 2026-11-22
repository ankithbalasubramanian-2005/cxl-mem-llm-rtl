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
      else begin
        unique case (f[2:0])
          3'b000: v = 7'd0;
          3'b001: v = 7'd1;
          3'b010: v = 7'd2;
          3'b011: v = 7'd4;
          3'b100: v = 7'd8;
          3'b101: v = 7'd16;
          3'b110: v = 7'd32;
          3'b111: v = 7'd64;
        endcase
      end
      return v;
    end
  endfunction

  function automatic logic [7:0] dec_credit8(input logic [3:0] f);
    return dec_credit(f);
  endfunction

  function automatic logic [3:0] enc_credit7(input logic [7:0] cnt);
    logic [2:0] e;
    begin
      if (cnt == 0)       e = 3'b000;
      else if (cnt >= 64) e = 3'b111;
      else if (cnt >= 32) e = 3'b110;
      else if (cnt >= 16) e = 3'b101;
      else if (cnt >= 8)  e = 3'b100;
      else if (cnt >= 4)  e = 3'b011;
      else if (cnt >= 2)  e = 3'b010;
      else                e = 3'b001;
      return {1'b1, e};
    end
  endfunction

  always_comb begin
    can_send[0] = (snd[0] != 0);
    can_send[1] = (snd[1] != 0);
    crd_pending = (pend[0] != 0) || (pend[1] != 0);
    pend_0 = pend[0];
    pend_1 = pend[1];

    if (DIRECTION == 0) begin // host
      crd_req_field  = 4'b0000;
      crd_data_field = enc_credit7(pend[1]);
      crd_rsp_field  = enc_credit7(pend[0]);
    end else begin // device
      crd_req_field  = enc_credit7(pend[0]);
      crd_data_field = enc_credit7(pend[1]);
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
      logic [6:0] add0, add1;
      logic [7:0] take0, take1;
      logic [6:0] snd0_next, snd1_next;
      logic [7:0] pend0_next, pend1_next;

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

      // Sender counters with saturation
      snd0_next = snd[0] - (tx_send[0] && snd[0] != 0) + add0;
      snd1_next = snd[1] - (tx_send[1] && snd[1] != 0) + add1;
      snd[0] <= (snd0_next > CREDIT_MAX) ? CREDIT_MAX : snd0_next;
      snd[1] <= (snd1_next > CREDIT_MAX) ? CREDIT_MAX : snd1_next;

      take0 = 8'd0; take1 = 8'd0;
      if (crd_taken) begin
        if (DIRECTION == 0) begin
          take0 = dec_credit8(crd_rsp_field);
          take1 = dec_credit8(crd_data_field);
        end else begin
          take0 = dec_credit8(crd_req_field);
          take1 = dec_credit8(crd_data_field);
        end
      end

      // Pending counters with underflow protection and saturation
      if (take0 > pend[0]) begin
        pend0_next = buf_free[0];
      end else begin
        pend0_next = pend[0] - take0 + buf_free[0];
      end
      if (take1 > pend[1]) begin
        pend1_next = buf_free[1];
      end else begin
        pend1_next = pend[1] - take1 + buf_free[1];
      end
      pend[0] <= (pend0_next > PEND_MAX) ? PEND_MAX : pend0_next;
      pend[1] <= (pend1_next > PEND_MAX) ? PEND_MAX : pend1_next;
    end
  end

  assign tx_credits_0 = snd[0];
  assign tx_credits_1 = snd[1];

endmodule
