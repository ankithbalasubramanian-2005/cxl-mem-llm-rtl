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

  localparam logic [2:0] FMT_G0 = 3'b000;
  localparam logic [2:0] FMT_G3 = 3'b011;
  localparam logic [2:0] FMT_G4 = 3'b100;
  localparam logic [2:0] FMT_G5 = 3'b101;
  localparam logic [2:0] FMT_H3 = 3'b011;
  localparam logic [2:0] FMT_H4 = 3'b100;
  localparam logic [2:0] FMT_H5 = 3'b101;

  localparam logic [3:0] OP_M2S_MEMRD      = 4'h1;
  localparam logic [3:0] OP_M2S_MEMRDDATA  = 4'h2;
  localparam logic [3:0] OP_M2S_MEMWR      = 4'h1;
  localparam logic [3:0] OP_M2S_MEMWRPTL   = 4'h2;
  localparam logic [3:0] OP_S2M_CMP        = 4'h0;
  localparam logic [3:0] OP_S2M_MEMDATA    = 4'h0;

  logic slot_free;
  logic [3:0] rem;
  logic lat;
  logic llcrd_eff;
  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = lat || force_llcrd;
  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  function automatic logic [3:0] enc_credit (input logic [7:0] cnt);
    logic [3:0] code;
    begin
      if (cnt >= 64) code = 4'd7;
      else if (cnt >= 32) code = 4'd6;
      else if (cnt >= 16) code = 4'd5;
      else if (cnt >= 8)  code = 4'd4;
      else if (cnt >= 4)  code = 4'd3;
      else if (cnt >= 2)  code = 4'd2;
      else if (cnt >= 1)  code = 4'd1;
      else                code = 4'd0;
      return code;
    end
  endfunction

  function automatic logic [127:0] build_slot0_m2s_req (
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;
      s[36:33] = opcode;
      s[39:37] = 3'b000;
      s[41:40] = 2'b11;
      s[43:42] = 2'b00;
      s[59:44] = tag;
      s[106:60] = addr[51:5];
      s[108:107] = 2'b00;
      s[112:109] = 4'b0000;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_slot0_m2s_rwd (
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
      s[39:37] = 3'b000;
      s[41:40] = 2'b11;
      s[43:42] = 2'b00;
      s[59:44] = tag;
      s[105:60] = addr[51:6];
      s[106]    = poison;
      s[108:107] = 2'b00;
      s[112:109] = 4'b0000;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_slot0_s2m_drs (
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
      s[39:38] = 2'b00;
      s[55:40] = tag;
      s[56]    = poison;
      s[60:57] = 4'b0000;
      s[62:61] = 2'b00;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_slot0_s2m_ndr (
    input logic [2:0] opcode,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[72]   = 1'b1;
      s[75:73] = opcode;
      s[77:76] = 2'b11;
      s[79:78] = 2'b00;
      s[95:80] = tag;
      s[99:96] = 4'b0000;
      s[101:100] = 2'b00;
      return s;
    end
  endfunction

  function automatic logic [127:0] build_be_chunk (input logic [63:0] be);
    logic [127:0] s;
    begin
      s = '0;
      s[31:0]   = be[31:0];
      s[63:32]  = be[63:32];
      return s;
    end
  endfunction

  function automatic logic [527:0] build_protocol_flit (
    input logic [2:0] slot0_fmt,
    input logic [2:0] slot1_fmt,
    input logic [2:0] slot2_fmt,
    input logic [2:0] slot3_fmt,
    input logic       sz,
    input logic       be,
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd,
    input logic [127:0] slot0_msg,
    input logic [127:0] slot1_msg,
    input logic [127:0] slot2_msg,
    input logic [127:0] slot3_msg
  );
    logic [527:0] f;
    begin
      f = '0;
      f[0]   = 1'b0;
      f[1]   = 1'b0;
      f[2]   = 1'b0;
      f[3]   = be;
      f[4]   = sz;
      f[7:5] = slot0_fmt;
      f[10:8] = slot1_fmt;
      f[13:11] = slot2_fmt;
      f[16:14] = slot3_fmt;
      f[19:17] = 3'b000;
      f[23:20] = rspcrd;
      f[27:24] = reqcrd;
      f[31:28] = datacrd;
      f[127:32] = slot0_msg[127:32];
      f[255:128] = slot1_msg;
      f[383:256] = slot2_msg;
      f[511:384] = slot3_msg;
      f[527:512] = 16'h0000;
      return f;
    end
  endfunction

  function automatic logic [527:0] build_alldata_flit (
    input logic [127:0] c0,
    input logic [127:0] c1,
    input logic [127:0] c2,
    input logic [127:0] c3
  );
    logic [527:0] f;
    begin
      f = '0;
      f[127:0]   = c0;
      f[255:128] = c1;
      f[383:256] = c2;
      f[511:384] = c3;
      f[527:512] = 16'h0000;
      return f;
    end
  endfunction

  function automatic logic [527:0] build_llcrd_flit (
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd
  );
    logic [527:0] f;
    begin
      f = '0;
      f[0]   = 1'b1;
      f[1]   = 1'b0;
      f[2]   = 1'b0;
      f[4:3] = 2'b00;
      f[7:5] = 3'b000;
      f[15:8] = 8'h00;
      f[19:16] = 4'h0;
      f[23:20] = rspcrd;
      f[27:24] = reqcrd;
      f[31:28] = datacrd;
      f[35:32] = 4'h0;
      f[39:36] = 4'h0;
      f[63:40] = 24'h000000;
      f[127:64] = 64'h0;
      f[527:512] = 16'h0000;
      return f;
    end
  endfunction

  logic [527:0] next_flit;
  logic         next_flit_valid;
  logic         next_flit_is_control;
  logic         next_flit_is_alldata;
  logic [3:0]   next_rem;
  logic         next_lat;
  logic         crd_taken_c;

  always_comb begin
    logic [127:0] s1, s2, s3;
    logic [2:0]   f1, f2, f3;
    logic [2:0]   s0_fmt;
    logic [127:0] s0_msg;
    logic [2:0]   s1_fmt, s2_fmt, s3_fmt;
    logic [127:0] s1_msg, s2_msg, s3_msg;
    logic         sz, be;
    logic         is_rwd, is_drs, is_memwrptl;

    next_flit_valid      = 1'b0;
    next_flit            = '0;
    next_flit_is_control = 1'b0;
    next_flit_is_alldata = 1'b0;
    next_rem             = rem;
    next_lat             = lat;
    crd_taken_c          = 1'b0;

    if (rst_n && slot_free) begin
      if (rem > 0) begin
        if (rem > 3) begin
          next_flit            = build_alldata_flit(chunk_list[chunk_cnt - rem],
                                                    chunk_list[chunk_cnt - rem + 1],
                                                    chunk_list[chunk_cnt - rem + 2],
                                                    chunk_list[chunk_cnt - rem + 3]);
          next_flit_valid      = 1'b1;
          next_flit_is_alldata = 1'b1;
          next_rem             = rem - 4;
          next_lat             = llcrd_eff;
        end else begin
          s1 = '0; s2 = '0; s3 = '0;
          f1 = FMT_G4; f2 = FMT_G4; f3 = FMT_G4;
          if (DIRECTION == 1) begin
            f1 = FMT_G5; f2 = FMT_G5; f3 = FMT_G5;
          end
          if (rem >= 1) begin s1 = chunk_list[chunk_cnt - rem]; f1 = FMT_G0; end
          if (rem >= 2) begin s2 = chunk_list[chunk_cnt - rem + 1]; f2 = FMT_G0; end
          if (rem >= 3) begin s3 = chunk_list[chunk_cnt - rem + 2]; f3 = FMT_G0; end
          s0_fmt = (DIRECTION == 0) ? FMT_H5 : FMT_H3;
          next_flit = build_protocol_flit(s0_fmt, f1, f2, f3, 1'b0, 1'b0,
                                          crd_req_field, crd_data_field, crd_rsp_field,
                                          '0, s1, s2, s3);
          next_flit_valid      = 1'b1;
          next_rem             = 0;
          next_lat             = llcrd_eff;
          crd_taken_c          = 1'b1;
        end
      end else if (llcrd_eff) begin
        next_flit            = build_llcrd_flit(crd_req_field, crd_data_field, crd_rsp_field);
        next_flit_valid      = 1'b1;
        next_flit_is_control = 1'b1;
        next_lat             = 1'b0;
        crd_taken_c          = 1'b1;
      end else if (msg_valid) begin
        s1_msg = '0; s2_msg = '0; s3_msg = '0;
        s1_fmt = FMT_G4; s2_fmt = FMT_G4; s3_fmt = FMT_G4;
        if (DIRECTION == 1) begin
          s1_fmt = FMT_G5; s2_fmt = FMT_G5; s3_fmt = FMT_G5;
        end
        is_rwd = 1'b0; is_drs = 1'b0; is_memwrptl = 1'b0;
        if (DIRECTION == 0) begin
          if (!msg_kind) begin
            s0_fmt = FMT_H5;
            s0_msg = build_slot0_m2s_req(msg_opcode, msg_addr, msg_tag);
            sz = 1'b0; be = 1'b0;
            chunk_cnt = 0;
          end else begin
            s0_fmt = FMT_H4;
            s0_msg = build_slot0_m2s_rwd(msg_opcode, msg_addr, msg_tag, msg_poison);
            is_rwd = 1'b1;
            is_memwrptl = (msg_opcode == OP_M2S_MEMWRPTL);
            sz = 1'b1;
            be = is_memwrptl;
            if (chunks_ovr_en) begin
              chunk_cnt = chunks_ovr;
              for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] = msg_data[128*i +: 128];
            end else begin
              if (is_memwrptl) begin
                chunk_cnt = 5;
                chunk_list[0] = msg_data[127:0];
                chunk_list[1] = msg_data[255:128];
                chunk_list[2] = msg_data[383:256];
                chunk_list[3] = msg_data[511:384];
                chunk_list[4] = build_be_chunk(msg_byte_en);
              end else begin
                chunk_cnt = 4;
                chunk_list[0] = msg_data[127:0];
                chunk_list[1] = msg_data[255:128];
                chunk_list[2] = msg_data[383:256];
                chunk_list[3] = msg_data[511:384];
              end
            end
          end
        end else begin
          if (!msg_kind) begin
            s0_fmt = FMT_H3;
            s0_msg = build_slot0_s2m_ndr(msg_opcode[2:0], msg_tag);
            sz = 1'b0; be = 1'b0;
            chunk_cnt = 0;
          end else begin
            s0_fmt = FMT_H3;
            s0_msg = build_slot0_s2m_drs(msg_opcode[2:0], msg_tag, msg_poison);
            is_drs = 1'b1;
            sz = 1'b1; be = 1'b0;
            if (chunks_ovr_en) begin
              chunk_cnt = chunks_ovr;
              for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] = msg_data[128*i +: 128];
            end else begin
              chunk_cnt = 4;
              chunk_list[0] = msg_data[127:0];
              chunk_list[1] = msg_data[255:128];
              chunk_list[2] = msg_data[383:256];
              chunk_list[3] = msg_data[511:384];
            end
          end
        end
        if (chunk_cnt > 3) begin
          s1_msg = chunk_list[0]; s1_fmt = FMT_G0;
          s2_msg = chunk_list[1]; s2_fmt = FMT_G0;
          s3_msg = chunk_list[2]; s3_fmt = FMT_G0;
          next_rem = chunk_cnt - 3;
        end else if (chunk_cnt > 0) begin
          s1_msg = chunk_list[0]; s1_fmt = FMT_G0;
          if (chunk_cnt > 1) begin s2_msg = chunk_list[1]; s2_fmt = FMT_G0; end
          if (chunk_cnt > 2) begin s3_msg = chunk_list[2]; s3_fmt = FMT_G0; end
          next_rem = 0;
        end else begin
          next_rem = 0;
        end
        next_flit = build_protocol_flit(s0_fmt, s1_fmt, s2_fmt, s3_fmt, sz, be,
                                        crd_req_field, crd_data_field, crd_rsp_field,
                                        s0_msg, s1_msg, s2_msg, s3_msg);
        next_flit_valid = 1'b1;
        next_lat = llcrd_eff;
        crd_taken_c = 1'b1;
      end else begin
        next_flit_valid = 1'b0;
        next_lat = llcrd_eff;
      end
    end else begin
      next_lat = llcrd_eff;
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
      chunk_cnt       <= 4'd0;
      for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] <= '0;
    end else if (slot_free) begin
      flit_valid      <= next_flit_valid;
      flit_out        <= next_flit;
      flit_is_control <= next_flit_is_control;
      flit_is_alldata <= next_flit_is_alldata;
      rem             <= next_rem;
      lat             <= next_lat;
      if (msg_valid && msg_ready) begin
        if (DIRECTION == 0) begin
          if (!msg_kind) begin
            chunk_cnt <= 0;
          end else begin
            if (chunks_ovr_en) begin
              chunk_cnt <= chunks_ovr;
            end else begin
              chunk_cnt <= (msg_opcode == OP_M2S_MEMWRPTL) ? 4'd5 : 4'd4;
            end
            for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] <= msg_data[128*i +: 128];
            if (!chunks_ovr_en && (msg_opcode == OP_M2S_MEMWRPTL)) begin
              chunk_list[4] <= build_be_chunk(msg_byte_en);
            end
          end
        end else begin
          if (!msg_kind) begin
            chunk_cnt <= 0;
          end else begin
            if (chunks_ovr_en) begin
              chunk_cnt <= chunks_ovr;
            end else begin
              chunk_cnt <= 4;
            end
            for (int i = 0; i < MAX_CHUNKS; i++) chunk_list[i] <= msg_data[128*i +: 128];
          end
        end
      end
    end
  end

  assign crd_taken = rst_n && slot_free && crd_taken_c;

endmodule
