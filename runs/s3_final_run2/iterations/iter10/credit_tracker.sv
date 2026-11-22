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

  logic [7:0] add_snd [0:1];

  function automatic logic [7:0] dec_credit (input logic [3:0] f);
    logic [7:0] v;
    begin
      if (f[3] == 1'b0) v = 8'd0;
      else begin
        unique case (f[2:0])
          3'b000: v = 8'd0;
          3'b001: v = 8'd1;
          3'b010: v = 8'd2;
          3'b011: v = 8'd4;
          3'b100: v = 8'd8;
          3'b101: v = 8'd16;
          3'b110: v = 8'd32;
          3'b111: v = 8'd64;
          default: v = 8'd0;
        endcase
      end
      return v;
    end
  endfunction

  function automatic logic [2:0] enc_credit (input logic [7:0] n);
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
      return e;
    end
  endfunction

  always_comb begin
    if (DIRECTION == 0) begin
      add_snd[0] = dec_credit(rx_reqcrd);
      add_snd[1] = dec_credit(rx_datacrd);
    end else begin
      add_snd[0] = dec_credit(rx_rspcrd);
      add_snd[1] = dec_credit(rx_datacrd);
    end
  end

  always_comb begin
    logic [7:0] n0, n1;
    n0 = pend[0];
    n1 = pend[1];
    if (DIRECTION == 0) begin
      crd_req_field  = 4'b0000;
      crd_data_field = {1'b1, enc_credit(n1)};
      crd_rsp_field  = {1'b1, enc_credit(n0)};
    end else begin
      crd_req_field  = {1'b1, enc_credit(n0)};
      crd_data_field = {1'b1, enc_credit(n1)};
      crd_rsp_field  = 4'b0000;
    end
  end

  always_comb begin
    can_send[0] = (snd[0] != 7'd0);
    can_send[1] = (snd[1] != 7'd0);
    tx_credits_0 = snd[0];
    tx_credits_1 = snd[1];
    pend_0 = pend[0];
    pend_1 = pend[1];
    crd_pending = (pend[0] != 8'd0) || (pend[1] != 8'd0);
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0]  <= 7'd0;
      snd[1]  <= 7'd0;
      pend[0] <= RX_DEPTH[7:0];
      pend[1] <= RX_DEPTH[7:0];
    end else begin
      // Sender credit counters
      for (int i = 0; i < 2; i++) begin
        logic [7:0] nxt_snd;
        nxt_snd = snd[i];
        if (tx_send[i] && snd[i] != 7'd0) nxt_snd = nxt_snd - 7'd1;
        if (rx_crd_valid) nxt_snd = nxt_snd + add_snd[i];
        if (nxt_snd > CREDIT_MAX) nxt_snd = CREDIT_MAX;
        snd[i] <= nxt_snd[6:0];
      end

      // Pending return counters: combine crd_taken subtraction and buf_free increment
      if (DIRECTION == 0) begin
        logic [7:0] v0, v1;
        v0 = dec_credit(crd_rsp_field);
        v1 = dec_credit(crd_data_field);
        for (int i = 0; i < 2; i++) begin
          logic [8:0] nxt_pend;
          nxt_pend = pend[i];
          if (crd_taken) begin
            if (i == 0) begin
              if (nxt_pend >= v0) nxt_pend = nxt_pend - v0; else nxt_pend = 8'd0;
            end else begin
              if (nxt_pend >= v1) nxt_pend = nxt_pend - v1; else nxt_pend = 8'd0;
            end
          end
          if (buf_free[i]) begin
            nxt_pend = nxt_pend + 9'd1;
          end
          if (nxt_pend > PEND_MAX) nxt_pend = PEND_MAX;
          pend[i] <= nxt_pend[7:0];
        end
      end else begin
        logic [7:0] v0, v1;
        v0 = dec_credit(crd_req_field);
        v1 = dec_credit(crd_data_field);
        for (int i = 0; i < 2; i++) begin
          logic [8:0] nxt_pend;
          nxt_pend = pend[i];
          if (crd_taken) begin
            if (i == 0) begin
              if (nxt_pend >= v0) nxt_pend = nxt_pend - v0; else nxt_pend = 8'd0;
            end else begin
              if (nxt_pend >= v1) nxt_pend = nxt_pend - v1; else nxt_pend = 8'd0;
            end
          end
          if (buf_free[i]) begin
            nxt_pend = nxt_pend + 9'd1;
          end
          if (nxt_pend > PEND_MAX) nxt_pend = PEND_MAX;
          pend[i] <= nxt_pend[7:0];
        end
      end
    end
  end

endmodule
