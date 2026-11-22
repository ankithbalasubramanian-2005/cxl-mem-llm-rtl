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
  assign can_send     = { snd[1] != 0, snd[0] != 0 };
  assign pend_0       = pend[0];
  assign pend_1       = pend[1];
  assign crd_pending  = (pend[0] != 0) || (pend[1] != 0);

  function automatic logic [6:0] dec_credit(input logic [3:0] f);
    logic [2:0] v;
    v = f[2:0];
    case (v)
      3'b000: dec_credit = 7'd0;
      3'b001: dec_credit = 7'd1;
      3'b010: dec_credit = 7'd2;
      3'b011: dec_credit = 7'd4;
      3'b100: dec_credit = 7'd8;
      3'b101: dec_credit = 7'd16;
      3'b110: dec_credit = 7'd32;
      3'b111: dec_credit = 7'd64;
    endcase
  endfunction

  function automatic logic [7:0] dec_credit8(input logic [3:0] f);
    dec_credit8 = dec_credit(f);
  endfunction

  function automatic logic [3:0] enc_credit(input logic [7:0] v);
    logic [2:0] e;
    if (v >= 64) e = 3'b111;
    else if (v >= 32) e = 3'b110;
    else if (v >= 16) e = 3'b101;
    else if (v >= 8)  e = 3'b100;
    else if (v >= 4)  e = 3'b011;
    else if (v >= 2)  e = 3'b010;
    else if (v >= 1)  e = 3'b001;
    else              e = 3'b000;
    enc_credit = { 1'b1, e };
  endfunction

  logic [3:0] f0, f1, f2;
  logic [7:0] v0, v1;

  always_comb begin
    if (DIRECTION == 0) begin
      v0 = pend[0];
      v1 = pend[1];
      f0 = 4'b0000; // Reserved for M2S
      f1 = enc_credit(v1); // Active: S2M DRS
      f2 = enc_credit(v0); // Active: S2M NDR
    end else begin
      v0 = pend[0];
      v1 = pend[1];
      f0 = enc_credit(v0); // Active: M2S Req
      f1 = enc_credit(v1); // Active: M2S RwD
      f2 = 4'b0000; // Reserved for S2M
    end
  end

  assign crd_req_field  = f0;
  assign crd_data_field = f1;
  assign crd_rsp_field  = f2;

  logic [6:0] add_snd [0:1];
  logic [7:0] add_pend [0:1];

  always_comb begin
    add_snd[0] = 0; add_snd[1] = 0;
    add_pend[0] = 0; add_pend[1] = 0;
    if (rx_crd_valid) begin
      if (DIRECTION == 0) begin
        if (rx_reqcrd[3]) add_snd[0] = dec_credit(rx_reqcrd);
        if (rx_datacrd[3]) add_snd[1] = dec_credit(rx_datacrd);
      end else begin
        if (rx_rspcrd[3]) add_snd[0] = dec_credit(rx_rspcrd);
        if (rx_datacrd[3]) add_snd[1] = dec_credit(rx_datacrd);
      end
    end
    add_pend[0] = buf_free[0];
    add_pend[1] = buf_free[1];
  end

  // Registers to hold the credit fields that were sent in the last flit
  logic [3:0] last_f0, last_f1, last_f2;
  logic       last_crd_taken;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      last_f0 <= 4'b0; last_f1 <= 4'b0; last_f2 <= 4'b0;
      last_crd_taken <= 1'b0;
    end else begin
      if (crd_taken) begin
        last_f0 <= f0;
        last_f1 <= f1;
        last_f2 <= f2;
      end
      last_crd_taken <= crd_taken;
    end
  end

  logic [7:0] take_val [0:1];
  always_comb begin
    take_val[0] = 0; take_val[1] = 0;
    if (last_crd_taken) begin
      if (DIRECTION == 0) begin
        take_val[1] = dec_credit8(last_f1);
        take_val[0] = dec_credit8(last_f2);
      end else begin
        take_val[0] = dec_credit8(last_f0);
        take_val[1] = dec_credit8(last_f1);
      end
    end
  end

  logic [7:0] np;
  logic [6:0] ns;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snd[0] <= 7'd0; snd[1] <= 7'd0;
      pend[0] <= RX_DEPTH; pend[1] <= RX_DEPTH;
    end else begin
      for (int i = 0; i < 2; i++) begin
        ns = snd[i];
        if (tx_send[i] && ns != 0) ns = ns - 1;
        ns = ns + add_snd[i];
        if (ns > CREDIT_MAX) ns = CREDIT_MAX;
        snd[i] <= ns;

        np = pend[i];
        if (np >= take_val[i]) np = np - take_val[i]; else np = 0;
        np = np + add_pend[i];
        if (np > PEND_MAX) np = PEND_MAX;
        pend[i] <= np;
      end
    end
  end

endmodule
