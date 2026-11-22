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

  typedef enum logic [1:0] {IDLE, ROLLOVER, LLCRD, NEW_MSG} flit_sel_e;

  logic [3:0] rem;
  logic       lat;
  logic       slot_free;
  logic       llcrd_eff;
  flit_sel_e  next_sel;
  logic [127:0] slot0, slot1, slot2, slot3;
  logic [15:0]  crc16;
  logic [3:0]   n_chunks;
  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   slot0_fmt, slot1_fmt, slot2_fmt, slot3_fmt;
  logic         sz_bit, be_bit;
  logic [31:0]  hdr32;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = lat || force_llcrd;
  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  function automatic logic [2:0] enc_credit (input logic [6:0] cnt);
    case (cnt)
      7'd0   : enc_credit = 3'd0;
      7'd1   : enc_credit = 3'd1;
      7'd2   : enc_credit = 3'd2;
      7'd3,
      7'd4   : enc_credit = 3'd3;
      7'd5,
      7'd6,
      7'd7,
      7'd8   : enc_credit = 3'd4;
      7'd9,
      7'd10,
      7'd11,
      7'd12,
      7'd13,
      7'd14,
      7'd15,
      7'd16  : enc_credit = 3'd5;
      7'd17,
      7'd18,
      7'd19,
      7'd20,
      7'd21,
      7'd22,
      7'd23,
      7'd24,
      7'd25,
      7'd26,
      7'd27,
      7'd28,
      7'd29,
      7'd30,
      7'd31,
      7'd32  : enc_credit = 3'd6;
      default: enc_credit = 3'd7;
    endcase
  endfunction

  function automatic logic [31:0] build_flit_hdr (
    input logic [3:0] slot0_fmt,
    input logic [3:0] slot1_fmt,
    input logic [3:0] slot2_fmt,
    input logic [3:0] slot3_fmt,
    input logic       sz_bit,
    input logic       be_bit,
    input logic [3:0] crd_req,
    input logic [3:0] crd_data,
    input logic [3:0] crd_rsp
  );
    logic [31:0] hdr;
    begin
      hdr[0]     = 1'b0;          // Type = Protocol
      hdr[1]     = 1'b0;          // RV
      hdr[2]     = 1'b0;          // Ak
      hdr[3]     = be_bit;        // BE
      hdr[4]     = sz_bit;        // Sz
      hdr[7:5]   = slot0_fmt[2:0];
      hdr[10:8]  = slot1_fmt[2:0];
      hdr[13:11] = slot2_fmt[2:0];
      hdr[16:14] = slot3_fmt[2:0];
      hdr[19:17] = 3'b0;          // RSVD
      hdr[23:20] = crd_rsp;
      hdr[27:24] = crd_req;
      hdr[31:28] = crd_data;
      build_flit_hdr = hdr;
    end
  endfunction

  function automatic logic [127:0] build_llcrd_slot0 (
    input logic [3:0] crd_req,
    input logic [3:0] crd_data,
    input logic [3:0] crd_rsp
  );
    logic [127:0] s0;
    begin
      s0 = '0;
      s0[0]     = 1'b1;          // Type = Control
      s0[1]     = 1'b0;          // RV
      s0[2]     = 1'b0;          // Ak
      s0[4:3]   = 2'b0;          // RSVD
      s0[7:5]   = 3'b000;        // CTL_FMT
      s0[19:16] = 4'b0;          // RSVD
      s0[23:20] = crd_rsp;
      s0[27:24] = crd_req;
      s0[31:28] = crd_data;
      s0[35:32] = 4'b0000;       // LLCTRL = LLCRD
      s0[39:36] = 4'b0000;       // SubType
      s0[127:40] = '0;           // Payload / RSVD
      build_llcrd_slot0 = s0;
    end
  endfunction

  function automatic logic [127:0] build_m2s_req_msg (
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] msg;
    begin
      msg = '0;
      msg[32]         = 1'b1;     // Valid
      msg[36:33]      = opcode;   // MemOpcode
      msg[39:37]      = 3'b000;   // SnpType
      msg[41:40]      = 2'b11;    // MetaField
      msg[43:42]      = 2'b00;    // MetaValue
      msg[59:44]      = tag;      // Tag
      msg[106:60]     = addr[51:5];
      msg[108:107]    = 2'b00;    // TC
      msg[112:109]    = 4'b0000;  // LD-ID
      msg[118:113]    = 6'b0;     // RSVD
      build_m2s_req_msg = msg;
    end
  endfunction

  function automatic logic [127:0] build_m2s_rwd_msg (
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic       poison
  );
    logic [127:0] msg;
    begin
      msg = '0;
      msg[32]         = 1'b1;     // Valid
      msg[36:33]      = opcode;   // MemOpcode
      msg[39:37]      = 3'b000;   // SnpType
      msg[41:40]      = 2'b11;    // MetaField
      msg[43:42]      = 2'b00;    // MetaValue
      msg[59:44]      = tag;      // Tag
      msg[105:60]     = addr[51:6];
      msg[106]        = poison;   // Poison
      msg[108:107]    = 2'b00;    // TC
      msg[112:109]    = 4'b0000;  // LD-ID
      msg[118:113]    = 6'b0;     // RSVD
      build_m2s_rwd_msg = msg;
    end
  endfunction

  function automatic logic [127:0] build_s2m_drs_msg (
    input logic [2:0] opcode,
    input logic [15:0] tag,
    input logic       poison
  );
    logic [127:0] msg;
    begin
      msg = '0;
      msg[32]         = 1'b1;     // Valid
      msg[35:33]      = opcode;   // Opcode
      msg[37:36]      = 2'b11;    // MetaField
      msg[39:38]      = 2'b00;    // MetaValue
      msg[55:40]      = tag;      // Tag
      msg[56]         = poison;   // Poison
      msg[60:57]      = 4'b0000;  // LD-ID
      msg[62:61]      = 2'b00;    // DevLoad
      msg[71:63]      = 9'b0;     // RSVD
      build_s2m_drs_msg = msg;
    end
  endfunction

  function automatic logic [127:0] build_s2m_ndr_msg (
    input logic [2:0] opcode,
    input logic [15:0] tag
  );
    logic [127:0] msg;
    begin
      msg = '0;
      msg[72]         = 1'b1;     // Valid
      msg[75:73]      = opcode;   // Opcode
      msg[77:76]      = 2'b11;    // MetaField
      msg[79:78]      = 2'b00;    // MetaValue
      msg[95:80]      = tag;      // Tag
      msg[99:96]      = 4'b0000;  // LD-ID
      msg[101:100]    = 2'b00;    // DevLoad
      build_s2m_ndr_msg = msg;
    end
  endfunction

  function automatic logic [127:0] build_be_chunk (
    input logic [63:0] byte_en
  );
    logic [127:0] be;
    begin
      be[63:0]   = byte_en;
      be[127:64] = 64'b0;
      build_be_chunk = be;
    end
  endfunction

  always_comb begin
    n_chunks = 0;
    for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] = '0;
    sz_bit = 1'b0;
    be_bit = 1'b0;

    if (chunks_ovr_en) begin
      n_chunks = chunks_ovr;
      for (int i = 0; i < MAX_CHUNKS; i++)
        if (i < chunks_ovr) chunk_list[i] = msg_data[128*i +: 128];
    end else begin
      if (DIRECTION == 0) begin // M2S
        if (msg_kind == 1'b0) begin // Req
          n_chunks = 0;
        end else begin // RwD
          if (msg_opcode == 4'h1) begin // MemWr
            n_chunks = 4;
            sz_bit = 1'b1;
            for (int i = 0; i < 4; i++) chunk_list[i] = msg_data[128*i +: 128];
          end else begin // MemWrPtl
            n_chunks = 5;
            sz_bit = 1'b1;
            be_bit = 1'b1;
            for (int i = 0; i < 4; i++) chunk_list[i] = msg_data[128*i +: 128];
            chunk_list[4] = build_be_chunk(msg_byte_en);
          end
        end
      end else begin // S2M
        if (msg_kind == 1'b1) begin // DRS
          n_chunks = 4;
          sz_bit = 1'b1;
          for (int i = 0; i < 4; i++) chunk_list[i] = msg_data[128*i +: 128];
        end else begin // NDR
          n_chunks = 0;
        end
      end
    end
  end

  always_comb begin
    slot0 = '0; slot1 = '0; slot2 = '0; slot3 = '0;
    slot0_fmt = 4'd0; slot1_fmt = 4'd0; slot2_fmt = 4'd0; slot3_fmt = 4'd0;
    hdr32 = '0;
    crc16 = 16'h0000;
    flit_is_control = 1'b0;
    flit_is_alldata = 1'b0;
    crd_taken = 1'b0;
    next_sel = IDLE;

    if (rst_n && slot_free) begin
      if (rem > 0) begin
        next_sel = ROLLOVER;
        if (rem > 3) begin
          flit_is_alldata = 1'b1;
          slot0 = chunk_list[0];
          slot1 = chunk_list[1];
          slot2 = chunk_list[2];
          slot3 = chunk_list[3];
          slot0_fmt = 4'd0; slot1_fmt = 4'd0; slot2_fmt = 4'd0; slot3_fmt = 4'd0;
        end else begin
          if (DIRECTION == 0) begin
            hdr32 = build_flit_hdr(4'd5, 4'd4, 4'd4, 4'd4, 1'b0, 1'b0,
                                    crd_req_field, crd_data_field, crd_rsp_field);
            slot0 = {96'b0, hdr32};
            slot0_fmt = 4'd5; slot1_fmt = 4'd4; slot2_fmt = 4'd4; slot3_fmt = 4'd4;
          end else begin
            hdr32 = build_flit_hdr(4'd3, 4'd5, 4'd5, 4'd5, 1'b0, 1'b0,
                                    crd_req_field, crd_data_field, crd_rsp_field);
            slot0 = {96'b0, hdr32};
            slot0_fmt = 4'd3; slot1_fmt = 4'd5; slot2_fmt = 4'd5; slot3_fmt = 4'd5;
          end
          if (rem >= 1) slot1 = chunk_list[0];
          if (rem >= 2) slot2 = chunk_list[1];
          if (rem >= 3) slot3 = chunk_list[2];
          slot1_fmt = 4'd0; slot2_fmt = 4'd0; slot3_fmt = 4'd0;
        end
        crd_taken = (rem <= 3);
      end else if (llcrd_eff) begin
        next_sel = LLCRD;
        flit_is_control = 1'b1;
        slot0 = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
        slot0_fmt = 4'd0; slot1_fmt = 4'd0; slot2_fmt = 4'd0; slot3_fmt = 4'd0;
        crd_taken = 1'b1;
      end else if (msg_valid) begin
        next_sel = NEW_MSG;
        logic [127:0] msg_content;
        if (DIRECTION == 0) begin
          if (msg_kind == 1'b0) begin // Req
            msg_content = build_m2s_req_msg(msg_opcode, msg_addr, msg_tag);
            slot0_fmt = 4'd5;
          end else begin // RwD
            msg_content = build_m2s_rwd_msg(msg_opcode, msg_addr, msg_tag, msg_poison);
            slot0_fmt = 4'd4;
          end
          slot1_fmt = 4'd4; slot2_fmt = 4'd4; slot3_fmt = 4'd4;
        end else begin
          if (msg_kind == 1'b1) begin // DRS
            msg_content = build_s2m_drs_msg(msg_opcode[2:0], msg_tag, msg_poison);
            slot0_fmt = 4'd3;
          end else begin // NDR
            msg_content = build_s2m_ndr_msg(msg_opcode[2:0], msg_tag);
            slot0_fmt = 4'd3;
          end
          slot1_fmt = 4'd5; slot2_fmt = 4'd5; slot3_fmt = 4'd5;
        end
        hdr32 = build_flit_hdr(slot0_fmt, slot1_fmt, slot2_fmt, slot3_fmt,
                                sz_bit, be_bit,
                                crd_req_field, crd_data_field, crd_rsp_field);
        slot0 = {msg_content[127:32], hdr32};
        if (n_chunks >= 1) slot1 = chunk_list[0];
        if (n_chunks >= 2) slot2 = chunk_list[1];
        if (n_chunks >= 3) slot3 = chunk_list[2];
        slot1_fmt = (n_chunks >= 1) ? 4'd0 : slot1_fmt;
        slot2_fmt = (n_chunks >= 2) ? 4'd0 : slot2_fmt;
        slot3_fmt = (n_chunks >= 3) ? 4'd0 : slot3_fmt;
        crd_taken = 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_out        <= '0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem             <= 4'd0;
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        flit_valid      <= (next_sel != IDLE);
        flit_is_control <= (next_sel == LLCRD);
        flit_is_alldata <= (next_sel == ROLLOVER && rem > 3);
        if (next_sel != IDLE) begin
          flit_out <= {crc16, slot3, slot2, slot1, slot0};
        end
        case (next_sel)
          ROLLOVER: begin
            if (rem > 3) rem <= rem - 4;
            else         rem <= 4'd0;
          end
          LLCRD: begin
            rem <= 4'd0;
          end
          NEW_MSG: begin
            rem <= (n_chunks > 3) ? n_chunks - 3 : 4'd0;
          end
          default: rem <= 4'd0;
        endcase
        lat <= (next_sel == LLCRD) ? 1'b0 : llcrd_eff;
      end else begin
        lat <= llcrd_eff;
      end
    end
  end

endmodule
