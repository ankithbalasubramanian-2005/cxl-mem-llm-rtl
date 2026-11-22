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

  localparam logic [2:0] SLOT_H0 = 3'd0;
  localparam logic [2:0] SLOT_H3 = 3'd3;
  localparam logic [2:0] SLOT_H4 = 3'd4;
  localparam logic [2:0] SLOT_H5 = 3'd5;
  localparam logic [2:0] SLOT_G0 = 3'd0;
  localparam logic [2:0] SLOT_G3 = 3'd3;
  localparam logic [2:0] SLOT_G4 = 3'd4;
  localparam logic [2:0] SLOT_G5 = 3'd5;

  localparam logic [3:0] OP_M2S_MEMRD      = 4'h1;
  localparam logic [3:0] OP_M2S_MEMRDDATA  = 4'h2;
  localparam logic [3:0] OP_M2S_MEMWR      = 4'h1;
  localparam logic [3:0] OP_M2S_MEMWRPTL   = 4'h2;
  localparam logic [3:0] OP_S2M_CMP        = 3'd0;
  localparam logic [3:0] OP_S2M_MEMDATA    = 3'd0;

  typedef enum logic [1:0] {IDLE, FIRST_FLIT, ROLLOVER, LLCRD_FLIT} state_t;
  state_t state, next_state;

  logic [3:0] rem;
  logic       lat;
  logic       has_msg;
  logic       msg_kind_r;
  logic [3:0] msg_opcode_r;
  logic [51:0] msg_addr_r;
  logic [15:0] msg_tag_r;
  logic       msg_poison_r;
  logic [63:0] msg_byte_en_r;
  logic [128*MAX_CHUNKS-1:0] msg_data_r;
  logic [3:0] total_chunks;
  logic [3:0] chunk_idx;

  logic slot_free;
  logic llcrd_eff;
  logic msg_ready_int;

  assign slot_free   = !flit_valid || flit_ready;
  assign llcrd_eff   = lat || force_llcrd;
  assign msg_ready   = rst_n && slot_free && (state == IDLE) && !llcrd_eff;

  function automatic logic [3:0] enc_credit(input logic [7:0] cnt);
    logic [2:0] e;
    begin
      if (cnt == 0)       e = 3'd0;
      else if (cnt <= 1)  e = 3'd1;
      else if (cnt <= 2)  e = 3'd2;
      else if (cnt <= 4)  e = 3'd3;
      else if (cnt <= 8)  e = 3'd4;
      else if (cnt <= 16) e = 3'd5;
      else if (cnt <= 32) e = 3'd6;
      else                e = 3'd7;
      return {1'b1, e};
    end
  endfunction

  function automatic logic [127:0] build_m2s_req(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;
      s[36:33] = opcode;
      s[39:37] = 3'd0;
      s[41:40] = 2'b11;
      s[43:42] = 2'd0;
      s[59:44] = tag;
      s[106:60] = addr[51:5];
      s[108:107] = 2'd0;
      s[112:109] = 4'd0;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_m2s_rwd(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic poison
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;
      s[36:33] = opcode;
      s[39:37] = 3'd0;
      s[41:40] = 2'b11;
      s[43:42] = 2'd0;
      s[59:44] = tag;
      s[105:60] = addr[51:6];
      s[106]    = poison;
      s[108:107] = 2'd0;
      s[112:109] = 4'd0;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_s2m_drs(
    input logic [2:0] opcode,
    input logic [15:0] tag,
    input logic poison
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;
      s[35:33] = opcode;
      s[37:36] = 2'b11;
      s[39:38] = 2'd0;
      s[55:40] = tag;
      s[56]    = poison;
      s[60:57] = 4'd0;
      s[62:61] = 2'd0;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_s2m_ndr(
    input logic [2:0] opcode,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[72]   = 1'b1;
      s[75:73] = opcode;
      s[77:76] = 2'b11;
      s[79:78] = 2'd0;
      s[95:80] = tag;
      s[99:96] = 4'd0;
      s[101:100] = 2'd0;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_be_chunk(input logic [63:0] be);
    logic [127:0] s;
    begin
      s = '0;
      s[63:0]   = be[31:0];
      s[127:64] = be[63:32];
      return s;
    end
  endfunction

  function automatic logic [127:0] build_llcrd_slot0(
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd
  );
    logic [127:0] s;
    begin
      s = '0;
      s[0]   = 1'b1;
      s[2]   = 1'b0;
      s[7:5] = 3'd0;
      s[23:20] = rspcrd;
      s[27:24] = reqcrd;
      s[31:28] = datacrd;
      s[35:32] = 4'd0;
      s[39:36] = 4'd0;
      return s;
    end
  endfunction

  function automatic logic [3:0] chunk_count(
    input logic kind,
    input logic [3:0] opcode,
    input logic chunks_ovr_en,
    input logic [3:0] chunks_ovr
  );
    logic [3:0] n;
    begin
      if (chunks_ovr_en) n = chunks_ovr;
      else if (DIRECTION == 0) begin
        if (!kind) n = 4'd0;
        else if (opcode == OP_M2S_MEMWR) n = 4'd4;
        else n = 4'd5;
      end else begin
        if (!kind) n = 4'd0;
        else n = 4'd4;
      end
      return n;
    end
  endfunction

  function automatic logic [127:0] get_chunk(
    input logic [3:0] idx,
    input logic kind,
    input logic [3:0] opcode,
    input logic [63:0] byte_en,
    input logic [128*MAX_CHUNKS-1:0] data
  );
    logic [127:0] c;
    begin
      if (DIRECTION == 0) begin
        if (kind && (opcode == OP_M2S_MEMWRPTL) && (idx == 4'd4))
          c = build_be_chunk(byte_en);
        else
          c = data[128*idx +: 128];
      end else begin
        c = data[128*idx +: 128];
      end
      return c;
    end
  endfunction

  // Combinational next-state logic and output construction
  logic [127:0] slot0_n, slot1_n, slot2_n, slot3_n;
  logic [2:0]   slot0_fmt_n, slot1_fmt_n, slot2_fmt_n, slot3_fmt_n;
  logic         hdr_type_n, hdr_ak_n, hdr_be_n, hdr_sz_n;
  logic [2:0]   hdr_rsvd_n;
  logic [3:0]   hdr_rspcrd_n, hdr_reqcrd_n, hdr_datacrd_n;
  logic         flit_is_ctrl_n, flit_is_alldata_n;
  logic [15:0]  crc16_n;
  logic [3:0]   next_rem;
  logic [3:0]   next_chunk_idx;
  logic         next_has_msg;
  logic         next_lat;
  logic         crd_taken_n;
  logic [3:0]   nchunks;
  logic [3:0]   data_in_first;

  always_comb begin
    // Defaults
    slot0_n = '0; slot1_n = '0; slot2_n = '0; slot3_n = '0;
    slot0_fmt_n = SLOT_H0; slot1_fmt_n = SLOT_G0; slot2_fmt_n = SLOT_G0; slot3_fmt_n = SLOT_G0;
    hdr_type_n = 1'b0; hdr_ak_n = 1'b0; hdr_be_n = 1'b0; hdr_sz_n = 1'b0; hdr_rsvd_n = 3'd0;
    hdr_rspcrd_n = crd_rsp_field; hdr_reqcrd_n = crd_req_field; hdr_datacrd_n = crd_data_field;
    flit_is_ctrl_n = 1'b0; flit_is_alldata_n = 1'b0;
    crc16_n = 16'h0000;
    next_rem = rem;
    next_chunk_idx = chunk_idx;
    next_has_msg = has_msg;
    next_lat = lat;
    crd_taken_n = 1'b0;
    next_state = state;
    nchunks = 4'd0;
    data_in_first = 4'd0;

    case (state)
      IDLE: begin
        if (llcrd_eff) begin
          next_state = LLCRD_FLIT;
        end else if (msg_valid && msg_ready) begin
          next_state = FIRST_FLIT;
        end
      end
      FIRST_FLIT: begin
        if (slot_free) begin
          crd_taken_n = 1'b1;
          nchunks = total_chunks;
          data_in_first = (nchunks > 3) ? 3 : nchunks;
          // Build header
          if (DIRECTION == 0) begin
            if (!msg_kind_r) begin
              slot0_n = build_m2s_req(msg_opcode_r, msg_addr_r, msg_tag_r);
              slot0_fmt_n = SLOT_H5;
              hdr_sz_n = 1'b0; hdr_be_n = 1'b0;
            end else begin
              slot0_n = build_m2s_rwd(msg_opcode_r, msg_addr_r, msg_tag_r, msg_poison_r);
              slot0_fmt_n = SLOT_H4;
              hdr_sz_n = 1'b1;
              hdr_be_n = (msg_opcode_r == OP_M2S_MEMWRPTL);
            end
            slot1_fmt_n = SLOT_G4; slot2_fmt_n = SLOT_G4; slot3_fmt_n = SLOT_G4;
          end else begin
            if (!msg_kind_r) begin
              slot0_n = build_s2m_ndr(msg_opcode_r[2:0], msg_tag_r);
              slot0_fmt_n = SLOT_H3;
              hdr_sz_n = 1'b0; hdr_be_n = 1'b0;
            end else begin
              slot0_n = build_s2m_drs(msg_opcode_r[2:0], msg_tag_r, msg_poison_r);
              slot0_fmt_n = SLOT_H3;
              hdr_sz_n = 1'b1; hdr_be_n = 1'b0;
            end
            slot1_fmt_n = SLOT_G5; slot2_fmt_n = SLOT_G5; slot3_fmt_n = SLOT_G5;
          end
          // Fill up to 3 data chunks in slots 1-3
          if (data_in_first >= 1) slot1_n = get_chunk(chunk_idx, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
          if (data_in_first >= 2) slot2_n = get_chunk(chunk_idx+1, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
          if (data_in_first >= 3) slot3_n = get_chunk(chunk_idx+2, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
          next_chunk_idx = chunk_idx + data_in_first;
          if (nchunks > 3) begin
            next_rem = nchunks - 3;
            next_has_msg = 1'b0;
            next_state = ROLLOVER;
          end else begin
            next_rem = 0;
            next_has_msg = 1'b0;
            next_state = IDLE;
          end
        end
        next_lat = llcrd_eff;
      end
      ROLLOVER: begin
        if (slot_free) begin
          crd_taken_n = (rem <= 3); // protocol rollover flit carries header
          if (rem > 3) begin
            // all-data flit
            flit_is_alldata_n = 1'b1;
            slot0_n = get_chunk(chunk_idx, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            slot1_n = get_chunk(chunk_idx+1, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            slot2_n = get_chunk(chunk_idx+2, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            slot3_n = get_chunk(chunk_idx+3, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            slot0_fmt_n = SLOT_G0; slot1_fmt_n = SLOT_G0; slot2_fmt_n = SLOT_G0; slot3_fmt_n = SLOT_G0;
            next_chunk_idx = chunk_idx + 4;
            next_rem = rem - 4;
          end else begin
            // protocol flit with rollover chunks in slots 1..rem
            slot0_fmt_n = (DIRECTION == 0) ? SLOT_H5 : SLOT_H3;
            slot1_fmt_n = SLOT_G0; slot2_fmt_n = SLOT_G0; slot3_fmt_n = SLOT_G0;
            if (rem >= 1) slot1_n = get_chunk(chunk_idx, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            if (rem >= 2) slot2_n = get_chunk(chunk_idx+1, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            if (rem >= 3) slot3_n = get_chunk(chunk_idx+2, msg_kind_r, msg_opcode_r, msg_byte_en_r, msg_data_r);
            next_chunk_idx = chunk_idx + rem;
            next_rem = 0;
            next_state = IDLE;
          end
        end
        next_lat = llcrd_eff;
      end
      LLCRD_FLIT: begin
        if (slot_free) begin
          flit_is_ctrl_n = 1'b1;
          slot0_n = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
          slot0_fmt_n = SLOT_H0;
          slot1_fmt_n = SLOT_G4; slot2_fmt_n = SLOT_G4; slot3_fmt_n = SLOT_G4;
          crd_taken_n = 1'b1;
          next_lat = 1'b0;
          next_state = IDLE;
        end else begin
          next_lat = 1'b1;
        end
      end
    endcase
  end

  // Sequential logic
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_out        <= '0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem             <= 4'd0;
      lat             <= 1'b0;
      has_msg         <= 1'b0;
      msg_kind_r      <= 1'b0;
      msg_opcode_r    <= 4'd0;
      msg_addr_r      <= 52'd0;
      msg_tag_r       <= 16'd0;
      msg_poison_r    <= 1'b0;
      msg_byte_en_r   <= 64'd0;
      msg_data_r      <= '0;
      total_chunks    <= 4'd0;
      chunk_idx       <= 4'd0;
      state           <= IDLE;
    end else begin
      // Capture message when accepted
      if (msg_valid && msg_ready) begin
        has_msg       <= 1'b1;
        msg_kind_r    <= msg_kind;
        msg_opcode_r  <= msg_opcode;
        msg_addr_r    <= msg_addr;
        msg_tag_r     <= msg_tag;
        msg_poison_r  <= msg_poison;
        msg_byte_en_r <= msg_byte_en;
        msg_data_r    <= msg_data;
        total_chunks  <= chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
        chunk_idx     <= 4'd0;
      end

      // Update state and outputs
      state           <= next_state;
      rem             <= next_rem;
      chunk_idx       <= next_chunk_idx;
      has_msg         <= next_has_msg;
      lat             <= next_lat;

      if (slot_free) begin
        logic [31:0] hdr;
        hdr = {hdr_datacrd_n, hdr_reqcrd_n, hdr_rspcrd_n, hdr_rsvd_n,
               slot3_fmt_n, slot2_fmt_n, slot1_fmt_n, slot0_fmt_n,
               hdr_sz_n, hdr_be_n, hdr_ak_n, 1'b0, hdr_type_n};
        if (flit_is_alldata_n) begin
          flit_out        <= {crc16_n, slot3_n, slot2_n, slot1_n, slot0_n};
        end else begin
          flit_out        <= {crc16_n, slot3_n, slot2_n, slot1_n, slot0_n, hdr};
        end
        flit_is_control <= flit_is_ctrl_n;
        flit_is_alldata <= flit_is_alldata_n;
        flit_valid      <= 1'b1;
      end else if (!flit_ready && flit_valid) begin
        // hold
      end else begin
        flit_valid <= 1'b0;
      end
    end
  end

  assign crd_taken = crd_taken_n;

endmodule
