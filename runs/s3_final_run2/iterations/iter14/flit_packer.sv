module flit_packer #(
  parameter int DIRECTION  = 0,
  parameter int MAX_CHUNKS = 8
) (
  input  logic                      clk,
  input  logic                      rst_n,
  input  logic                      msg_valid,
  output logic                      msg_ready,
  input  logic                      msg_kind,
  input  logic [3:0]                msg_opcode,
  input  logic [51:0]               msg_addr,
  input  logic [15:0]               msg_tag,
  input  logic                      msg_poison,
  input  logic [63:0]               msg_byte_en,
  input  logic [128*MAX_CHUNKS-1:0] msg_data,
  input  logic                      chunks_ovr_en,
  input  logic [3:0]                chunks_ovr,
  input  logic [3:0]                crd_req_field,
  input  logic [3:0]                crd_data_field,
  input  logic [3:0]                crd_rsp_field,
  output logic                      crd_taken,
  input  logic                      force_llcrd,
  output logic                      flit_valid,
  input  logic                      flit_ready,
  output logic [527:0]              flit_out,
  output logic                      flit_is_control,
  output logic                      flit_is_alldata
);

  localparam logic [2:0] SLOT_H0 = 3'b000;
  localparam logic [2:0] SLOT_H3 = 3'b011;
  localparam logic [2:0] SLOT_H4 = 3'b100;
  localparam logic [2:0] SLOT_H5 = 3'b101;
  localparam logic [2:0] SLOT_G0 = 3'b000;
  localparam logic [2:0] SLOT_G3 = 3'b011;
  localparam logic [2:0] SLOT_G4 = 3'b100;
  localparam logic [2:0] SLOT_G5 = 3'b101;

  localparam logic [3:0] OP_M2S_MEMRD      = 4'b0001;
  localparam logic [3:0] OP_M2S_MEMRDDATA  = 4'b0010;
  localparam logic [3:0] OP_M2S_MEMWR      = 4'b0001;
  localparam logic [3:0] OP_M2S_MEMWRPTL   = 4'b0010;
  localparam logic [3:0] OP_S2M_CMP        = 4'b0000;
  localparam logic [3:0] OP_S2M_MEMDATA    = 4'b0000;

  localparam logic [2:0] CTL_FMT_LLCRD = 3'b000;
  localparam logic [3:0] LLCTRL_LLCRD  = 4'b0000;
  localparam logic [3:0] SUBTYPE_CRED  = 4'b0000;

  logic [3:0] rem;
  logic       lat;

  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt;

  logic [127:0] slot0, slot1, slot2, slot3;
  logic [15:0]  crc16;

  logic slot_free;
  logic llcrd_eff;

  logic [31:0] hdr_base;

  logic [127:0] m2s_req_slot0;
  logic [127:0] m2s_rwd_slot0;
  logic [127:0] s2m_drs_slot0;
  logic [127:0] s2m_ndr_slot0;
  logic [127:0] llcrd_slot0;

  logic [2:0] slot0_sel, slot1_sel, slot2_sel, slot3_sel;
  logic       sz_bit, be_bit;

  logic [3:0] crd_req_used, crd_data_used, crd_rsp_used;

  // Storage for rollover chunks
  logic [127:0] stored_chunks [0:MAX_CHUNKS-1];
  logic [3:0]   stored_chunk_cnt;
  logic [3:0]   next_chunk_idx;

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

  always_comb begin
    logic [127:0] s0;
    logic [86:0]  msg;
    logic [51:0]  a;
    logic [15:0]  t;
    logic         p;
    logic [63:0]  be;
    logic [3:0]   op;
    logic         is_req;
    is_req = (DIRECTION == 0) ? (msg_kind == 1'b0) : (msg_kind == 1'b0);
    op     = msg_opcode;
    a      = msg_addr;
    t      = msg_tag;
    p      = msg_poison;
    be     = msg_byte_en;
    msg    = '0;
    if (DIRECTION == 0) begin
      if (is_req) begin
        msg[0]     = 1'b1;
        msg[4:1]   = op;
        msg[7:5]   = 3'b000;
        msg[9:8]   = 2'b11;
        msg[11:10] = 2'b00;
        msg[27:12] = t;
        msg[74:28] = a[51:5];
        msg[76:75] = 2'b00;
        msg[80:77] = 4'b0000;
        msg[86:81] = 6'b000000;
      end else begin
        msg[0]     = 1'b1;
        msg[4:1]   = op;
        msg[7:5]   = 3'b000;
        msg[9:8]   = 2'b11;
        msg[11:10] = 2'b00;
        msg[27:12] = t;
        msg[73:28] = a[51:6];
        msg[74]    = p;
        msg[76:75] = 2'b00;
        msg[80:77] = 4'b0000;
        msg[86:81] = 6'b000000;
      end
    end else begin
      if (is_req) begin
        msg[0]     = 1'b1;
        msg[3:1]   = op[2:0];
        msg[5:4]   = 2'b11;
        msg[7:6]   = 2'b00;
        msg[23:8]  = t;
        msg[24]    = p;
        msg[28:25] = 4'b0000;
        msg[30:29] = 2'b00;
        msg[39:31] = 9'b0;
      end else begin
        msg[9:0]   = 10'b0;
        msg[10]    = 1'b1;
        msg[13:11] = op[2:0];
        msg[15:14] = 2'b11;
        msg[17:16] = 2'b00;
        msg[33:18] = t;
        msg[37:34] = 4'b0000;
        msg[39:38] = 2'b00;
        msg[69:40] = 30'b0;
      end
    end
    s0 = {9'b0, msg, 32'h0};
    if (DIRECTION == 0) begin
      m2s_req_slot0 = is_req ? s0 : '0;
      m2s_rwd_slot0 = is_req ? '0 : s0;
      s2m_drs_slot0 = '0;
      s2m_ndr_slot0 = '0;
    end else begin
      m2s_req_slot0 = '0;
      m2s_rwd_slot0 = '0;
      s2m_drs_slot0 = is_req ? s0 : '0;
      s2m_ndr_slot0 = is_req ? '0 : s0;
    end
  end

  always_comb begin
    logic [127:0] s0;
    s0 = '0;
    s0[0]   = 1'b1;
    s0[1]   = 1'b0;
    s0[2]   = 1'b0;
    s0[4:3] = 2'b00;
    s0[7:5] = CTL_FMT_LLCRD;
    s0[15:8] = 8'b0;
    s0[19:16] = 4'b0;
    s0[23:20] = crd_rsp_field;
    s0[27:24] = crd_req_field;
    s0[31:28] = crd_data_field;
    s0[35:32] = LLCTRL_LLCRD;
    s0[39:36] = SUBTYPE_CRED;
    s0[127:40] = 88'b0;
    llcrd_slot0 = s0;
  end

  always_comb begin
    logic [3:0] n;
    if (chunks_ovr_en) n = chunks_ovr;
    else begin
      if (DIRECTION == 0) begin
        if (msg_kind == 1'b0) n = 4'd0;
        else if (msg_opcode == OP_M2S_MEMWRPTL) n = 4'd5;
        else n = 4'd4;
      end else begin
        if (msg_kind == 1'b0) n = 4'd0;
        else n = 4'd4;
      end
    end
    chunk_cnt = n;
    for (int i = 0; i < MAX_CHUNKS; i++) begin
      if (i < chunk_cnt) begin
        if (DIRECTION == 0 && msg_kind == 1'b1 && msg_opcode == OP_M2S_MEMWRPTL && i == 4)
          chunk_list[i] = {64'b0, msg_byte_en};
        else
          chunk_list[i] = msg_data[128*i +: 128];
      end else
        chunk_list[i] = '0;
    end
  end

  always_comb begin
    slot_free = !flit_valid || flit_ready;
    llcrd_eff = lat || force_llcrd;
    msg_ready = rst_n && slot_free && (rem == 4'd0) && !llcrd_eff;
  end

  // Combinational flit construction and crd_taken determination
  logic crd_taken_comb;
  always_comb begin
    // Default assignments
    slot0 = '0; slot1 = '0; slot2 = '0; slot3 = '0;
    slot0_sel = (DIRECTION == 0) ? SLOT_H5 : SLOT_H3;
    slot1_sel = (DIRECTION == 0) ? SLOT_G4 : SLOT_G5;
    slot2_sel = (DIRECTION == 0) ? SLOT_G4 : SLOT_G5;
    slot3_sel = (DIRECTION == 0) ? SLOT_G4 : SLOT_G5;
    sz_bit = 1'b0; be_bit = 1'b0;
    crd_req_used = crd_req_field; crd_data_used = crd_data_field; crd_rsp_used = crd_rsp_field;
    crc16 = 16'h0000;
    flit_is_control = 1'b0;
    flit_is_alldata = 1'b0;
    crd_taken_comb = 1'b0;

    if (rem > 4'd3) begin
      // All-data flit
      flit_is_alldata = 1'b1;
      slot0 = stored_chunks[0];
      slot1 = stored_chunks[1];
      slot2 = stored_chunks[2];
      slot3 = stored_chunks[3];
      slot0_sel = SLOT_G0; slot1_sel = SLOT_G0; slot2_sel = SLOT_G0; slot3_sel = SLOT_G0;
      crd_req_used = 4'b0; crd_data_used = 4'b0; crd_rsp_used = 4'b0;
      crd_taken_comb = 1'b0;
    end else if (rem > 0) begin
      // Rollover protocol flit
      flit_is_alldata = 1'b0;
      flit_is_control = 1'b0;
      // Slot0 empty with appropriate selector
      slot0_sel = (DIRECTION == 0) ? SLOT_H5 : SLOT_H3;
      sz_bit = 1'b0; be_bit = 1'b0;
      // Compute header
      logic [31:0] hdr_base_local;
      hdr_base_local = 32'h0;
      hdr_base_local[0] = 1'b0;
      hdr_base_local[1] = 1'b0;
      hdr_base_local[2] = 1'b0;
      hdr_base_local[3] = be_bit;
      hdr_base_local[4] = sz_bit;
      hdr_base_local[7:5] = slot0_sel;
      hdr_base_local[10:8] = slot1_sel;
      hdr_base_local[13:11] = slot2_sel;
      hdr_base_local[16:14] = slot3_sel;
      hdr_base_local[19:17] = 3'b0;
      hdr_base_local[23:20] = crd_rsp_used;
      hdr_base_local[27:24] = crd_req_used;
      hdr_base_local[31:28] = crd_data_used;
      slot0 = hdr_base_local;
      // Fill slots 1..rem with remaining chunks
      next_chunk_idx = stored_chunk_cnt - rem;
      if (rem >= 1) begin
        slot1 = stored_chunks[next_chunk_idx];
        slot1_sel = SLOT_G0;
      end
      if (rem >= 2) begin
        slot2 = stored_chunks[next_chunk_idx + 1];
        slot2_sel = SLOT_G0;
      end
      if (rem >= 3) begin
        slot3 = stored_chunks[next_chunk_idx + 2];
        slot3_sel = SLOT_G0;
      end
      // Remaining slots empty
      if (rem < 3) begin
        slot3_sel = (DIRECTION == 0) ? SLOT_G4 : SLOT_G5;
      end
      if (rem < 2) begin
        slot2_sel = (DIRECTION == 0) ? SLOT_G4 : SLOT_G5;
      end
      crd_taken_comb = 1'b1;
    end else if (llcrd_eff) begin
      // LLCRD flit
      flit_is_control = 1'b1;
      slot0 = llcrd_slot0;
      slot0_sel = SLOT_H0;
      crd_req_used = crd_req_field; crd_data_used = crd_data_field; crd_rsp_used = crd_rsp_field;
      crd_taken_comb = 1'b1;
    end else if (msg_valid) begin
      // New message flit
      if (DIRECTION == 0) begin
        if (msg_kind == 1'b0) begin
          // M2S Req
          slot0_sel = SLOT_H5;
          // Compute header
          logic [31:0] hdr_base_local;
          hdr_base_local = 32'h0;
          hdr_base_local[0] = 1'b0;
          hdr_base_local[1] = 1'b0;
          hdr_base_local[2] = 1'b0;
          hdr_base_local[3] = be_bit;
          hdr_base_local[4] = sz_bit;
          hdr_base_local[7:5] = slot0_sel;
          hdr_base_local[10:8] = slot1_sel;
          hdr_base_local[13:11] = slot2_sel;
          hdr_base_local[16:14] = slot3_sel;
          hdr_base_local[19:17] = 3'b0;
          hdr_base_local[23:20] = crd_rsp_used;
          hdr_base_local[27:24] = crd_req_used;
          hdr_base_local[31:28] = crd_data_used;
          slot0 = m2s_req_slot0 | hdr_base_local;
        end else begin
          // M2S RwD
          slot0_sel = SLOT_H4;
          sz_bit = 1'b1;
          be_bit = (msg_opcode == OP_M2S_MEMWRPTL);
          // Compute header
          logic [31:0] hdr_base_local;
          hdr_base_local = 32'h0;
          hdr_base_local[0] = 1'b0;
          hdr_base_local[1] = 1'b0;
          hdr_base_local[2] = 1'b0;
          hdr_base_local[3] = be_bit;
          hdr_base_local[4] = sz_bit;
          hdr_base_local[7:5] = slot0_sel;
          hdr_base_local[10:8] = slot1_sel;
          hdr_base_local[13:11] = slot2_sel;
          hdr_base_local[16:14] = slot3_sel;
          hdr_base_local[19:17] = 3'b0;
          hdr_base_local[23:20] = crd_rsp_used;
          hdr_base_local[27:24] = crd_req_used;
          hdr_base_local[31:28] = crd_data_used;
          slot0 = m2s_rwd_slot0 | hdr_base_local;
        end
        if (chunk_cnt > 0) begin
          slot1 = chunk_list[0];
          slot1_sel = SLOT_G0;
        end
        if (chunk_cnt > 1) begin
          slot2 = chunk_list[1];
          slot2_sel = SLOT_G0;
        end
        if (chunk_cnt > 2) begin
          slot3 = chunk_list[2];
          slot3_sel = SLOT_G0;
        end
      end else begin
        // S2M
        slot0_sel = SLOT_H3;
        if (msg_kind == 1'b0) begin
          // NDR
          sz_bit = 1'b0;
        end else begin
          // DRS
          sz_bit = 1'b1;
        end
        be_bit = 1'b0;
        // Compute header
        logic [31:0] hdr_base_local;
        hdr_base_local = 32'h0;
        hdr_base_local[0] = 1'b0;
        hdr_base_local[1] = 1'b0;
        hdr_base_local[2] = 1'b0;
        hdr_base_local[3] = be_bit;
        hdr_base_local[4] = sz_bit;
        hdr_base_local[7:5] = slot0_sel;
        hdr_base_local[10:8] = slot1_sel;
        hdr_base_local[13:11] = slot2_sel;
        hdr_base_local[16:14] = slot3_sel;
        hdr_base_local[19:17] = 3'b0;
        hdr_base_local[23:20] = crd_rsp_used;
        hdr_base_local[27:24] = crd_req_used;
        hdr_base_local[31:28] = crd_data_used;
        if (msg_kind == 1'b0)
          slot0 = s2m_ndr_slot0 | hdr_base_local;
        else
          slot0 = s2m_drs_slot0 | hdr_base_local;
        if (chunk_cnt > 0) begin
          slot1 = chunk_list[0];
          slot1_sel = SLOT_G0;
        end
        if (chunk_cnt > 1) begin
          slot2 = chunk_list[1];
          slot2_sel = SLOT_G0;
        end
        if (chunk_cnt > 2) begin
          slot3 = chunk_list[2];
          slot3_sel = SLOT_G0;
        end
      end
      crd_taken_comb = 1'b1;
    end else begin
      // Idle
      crd_taken_comb = 1'b0;
    end
  end

  assign crd_taken = crd_taken_comb;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid <= 1'b0;
      flit_out   <= '0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem        <= 4'd0;
      lat        <= 1'b0;
      stored_chunk_cnt <= 4'd0;
      for (int i = 0; i < MAX_CHUNKS; i++) stored_chunks[i] <= '0;
    end else begin
      if (slot_free) begin
        if (rem > 4'd3) begin
          flit_valid <= 1'b1;
          flit_out   <= {crc16, slot3, slot2, slot1, slot0};
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b1;
          rem        <= rem - 4'd4;
          lat        <= llcrd_eff;
        end else if (rem > 0) begin
          flit_valid <= 1'b1;
          flit_out   <= {crc16, slot3, slot2, slot1, slot0};
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          rem        <= 4'd0;
          lat        <= llcrd_eff;
        end else if (llcrd_eff) begin
          flit_valid <= 1'b1;
          flit_out   <= {crc16, slot3, slot2, slot1, slot0};
          flit_is_control <= 1'b1;
          flit_is_alldata <= 1'b0;
          rem        <= 4'd0;
          lat        <= 1'b0;
        end else if (msg_valid) begin
          flit_valid <= 1'b1;
          flit_out   <= {crc16, slot3, slot2, slot1, slot0};
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          if (chunk_cnt > 3) begin
            rem <= chunk_cnt - 4'd3;
            // Store chunks for rollover
            stored_chunk_cnt <= chunk_cnt;
            for (int i = 0; i < MAX_CHUNKS; i++) stored_chunks[i] <= chunk_list[i];
          end else begin
            rem <= 4'd0;
          end
          lat        <= llcrd_eff;
        end else begin
          flit_valid <= 1'b0;
          flit_out   <= '0;
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          rem        <= 4'd0;
          lat        <= llcrd_eff;
        end
      end else begin
        lat <= llcrd_eff;
      end
    end
  end

endmodule
