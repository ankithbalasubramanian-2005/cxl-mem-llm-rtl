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

  logic [3:0] rem;
  logic [3:0] chunk_idx;
  logic       lat;

  logic slot_free;
  logic llcrd_eff;
  logic msg_ready_int;

  assign slot_free   = !flit_valid || flit_ready;
  assign llcrd_eff   = lat || force_llcrd;
  assign msg_ready   = rst_n && slot_free && (rem == 4'd0) && !llcrd_eff;

  logic [127:0] slot0, slot1, slot2, slot3;
  logic [15:0]  crc16;
  logic [2:0]   slot0_fmt, slot1_fmt, slot2_fmt, slot3_fmt;
  logic         hdr_type, hdr_ak, hdr_be, hdr_sz;
  logic [2:0]   hdr_rsvd;
  logic [3:0]   hdr_rspcrd, hdr_reqcrd, hdr_datacrd;
  logic         flit_is_ctrl, flit_is_alldata_int;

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

  function automatic logic [2:0] empty_slot_fmt();
    logic [2:0] fmt;
    begin
      if (DIRECTION == 0) fmt = SLOT_G4;
      else fmt = SLOT_G5;
      return fmt;
    end
  endfunction

  always_comb begin
    slot0 = '0; slot1 = '0; slot2 = '0; slot3 = '0;
    slot0_fmt = SLOT_H0; slot1_fmt = SLOT_G0; slot2_fmt = SLOT_G0; slot3_fmt = SLOT_G0;
    hdr_type = 1'b0; hdr_ak = 1'b0; hdr_be = 1'b0; hdr_sz = 1'b0; hdr_rsvd = 3'd0;
    hdr_rspcrd = crd_rsp_field; hdr_reqcrd = crd_req_field; hdr_datacrd = crd_data_field;
    flit_is_ctrl = 1'b0; flit_is_alldata_int = 1'b0;
    crc16 = 16'h0000;

    if (rem > 4'd0) begin
      if (rem > 4'd3) begin
        flit_is_alldata_int = 1'b1;
        slot0 = get_chunk(chunk_idx,     msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot1 = get_chunk(chunk_idx + 1, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot2 = get_chunk(chunk_idx + 2, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot3 = get_chunk(chunk_idx + 3, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot0_fmt = SLOT_G0; slot1_fmt = SLOT_G0; slot2_fmt = SLOT_G0; slot3_fmt = SLOT_G0;
      end else begin
        slot0_fmt = (DIRECTION == 0) ? SLOT_H5 : SLOT_H3;
        slot1_fmt = empty_slot_fmt();
        slot2_fmt = empty_slot_fmt();
        slot3_fmt = empty_slot_fmt();
        if (rem >= 4'd1) begin
          slot1 = get_chunk(chunk_idx, msg_kind, msg_opcode, msg_byte_en, msg_data);
          slot1_fmt = SLOT_G0;
        end
        if (rem >= 4'd2) begin
          slot2 = get_chunk(chunk_idx + 1, msg_kind, msg_opcode, msg_byte_en, msg_data);
          slot2_fmt = SLOT_G0;
        end
        if (rem >= 4'd3) begin
          slot3 = get_chunk(chunk_idx + 2, msg_kind, msg_opcode, msg_byte_en, msg_data);
          slot3_fmt = SLOT_G0;
        end
      end
    end else if (llcrd_eff) begin
      flit_is_ctrl = 1'b1;
      slot0 = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
      slot0_fmt = SLOT_H0;
      slot1_fmt = SLOT_G0; slot2_fmt = SLOT_G0; slot3_fmt = SLOT_G0;
    end else if (msg_valid) begin
      logic [3:0] nchunks;
      nchunks = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
      if (DIRECTION == 0) begin
        if (!msg_kind) begin
          slot0 = build_m2s_req(msg_opcode, msg_addr, msg_tag);
          slot0_fmt = SLOT_H5;
          hdr_sz = 1'b0; hdr_be = 1'b0;
        end else begin
          slot0 = build_m2s_rwd(msg_opcode, msg_addr, msg_tag, msg_poison);
          slot0_fmt = SLOT_H4;
          hdr_sz = 1'b1;
          hdr_be = (msg_opcode == OP_M2S_MEMWRPTL);
        end
      end else begin
        if (!msg_kind) begin
          slot0 = build_s2m_ndr(msg_opcode[2:0], msg_tag);
          slot0_fmt = SLOT_H3;
          hdr_sz = 1'b0; hdr_be = 1'b0;
        end else begin
          slot0 = build_s2m_drs(msg_opcode[2:0], msg_tag, msg_poison);
          slot0_fmt = SLOT_H3;
          hdr_sz = 1'b1; hdr_be = 1'b0;
        end
      end
      slot1_fmt = empty_slot_fmt();
      slot2_fmt = empty_slot_fmt();
      slot3_fmt = empty_slot_fmt();
      if (nchunks >= 1) begin
        slot1 = get_chunk(0, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot1_fmt = SLOT_G0;
      end
      if (nchunks >= 2) begin
        slot2 = get_chunk(1, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot2_fmt = SLOT_G0;
      end
      if (nchunks >= 3) begin
        slot3 = get_chunk(2, msg_kind, msg_opcode, msg_byte_en, msg_data);
        slot3_fmt = SLOT_G0;
      end
    end else begin
      slot0_fmt = SLOT_H0;
      slot1_fmt = SLOT_G0; slot2_fmt = SLOT_G0; slot3_fmt = SLOT_G0;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_out        <= '0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem             <= 4'd0;
      chunk_idx       <= 4'd0;
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        if (rem > 4'd0) begin
          if (rem > 4'd3) begin
            flit_out        <= {crc16, slot3, slot2, slot1, slot0};
            flit_is_control <= 1'b0;
            flit_is_alldata <= 1'b1;
            flit_valid      <= 1'b1;
            rem             <= rem - 4'd4;
            chunk_idx       <= chunk_idx + 4'd4;
          end else begin
            logic [31:0] hdr;
            logic [127:0] slot0_full;
            hdr = {hdr_datacrd, hdr_reqcrd, hdr_rspcrd, hdr_rsvd,
                   slot3_fmt, slot2_fmt, slot1_fmt, slot0_fmt,
                   hdr_sz, hdr_be, hdr_ak, 1'b0, hdr_type};
            slot0_full = {slot0[127:32], hdr};
            flit_out        <= {crc16, slot3, slot2, slot1, slot0_full};
            flit_is_control <= 1'b0;
            flit_is_alldata <= 1'b0;
            flit_valid      <= 1'b1;
            chunk_idx       <= chunk_idx + rem;
            rem             <= 4'd0;
          end
          lat <= llcrd_eff;
        end else if (llcrd_eff) begin
          flit_out        <= {crc16, slot3, slot2, slot1, slot0};
          flit_is_control <= 1'b1;
          flit_is_alldata <= 1'b0;
          flit_valid      <= 1'b1;
          lat             <= 1'b0;
        end else if (msg_valid) begin
          logic [31:0] hdr;
          logic [3:0]  nchunks;
          logic [127:0] slot0_full;
          nchunks = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
          hdr = {hdr_datacrd, hdr_reqcrd, hdr_rspcrd, hdr_rsvd,
                 slot3_fmt, slot2_fmt, slot1_fmt, slot0_fmt,
                 hdr_sz, hdr_be, hdr_ak, 1'b0, hdr_type};
          slot0_full = {slot0[127:32], hdr};
          flit_out        <= {crc16, slot3, slot2, slot1, slot0_full};
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          flit_valid      <= 1'b1;
          if (nchunks > 4'd3) begin
            rem       <= nchunks - 4'd3;
            chunk_idx <= 4'd3;
          end else begin
            rem       <= 4'd0;
            chunk_idx <= 4'd0;
          end
          lat <= llcrd_eff;
        end else begin
          logic [31:0] hdr;
          logic [127:0] slot0_full;
          hdr = {hdr_datacrd, hdr_reqcrd, hdr_rspcrd, hdr_rsvd,
                 slot3_fmt, slot2_fmt, slot1_fmt, slot0_fmt,
                 hdr_sz, hdr_be, hdr_ak, 1'b0, hdr_type};
          slot0_full = {slot0[127:32], hdr};
          flit_out        <= {crc16, slot3, slot2, slot1, slot0_full};
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          flit_valid      <= 1'b1;
          lat             <= llcrd_eff;
        end
      end else begin
        lat <= llcrd_eff;
      end
    end
  end

  assign crd_taken = slot_free && (rem <= 4'd3);

endmodule
