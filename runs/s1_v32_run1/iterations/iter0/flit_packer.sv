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

  localparam int SLOT_BITS = 128;
  localparam int FLIT_BITS = 528;

  typedef enum logic [1:0] {
    S_IDLE,
    S_ROLLOVER,
    S_LLCRD,
    S_MSG
  } state_e;

  state_e state, nxt_state;

  logic [3:0] rem, nxt_rem;
  logic       lat, nxt_lat;
  logic       slot_free;
  logic       llcrd_eff;
  logic       msg_accepted;

  logic [FLIT_BITS-1:0] nxt_flit;
  logic                 nxt_flit_valid;
  logic                 nxt_flit_is_control;
  logic                 nxt_flit_is_alldata;

  logic [127:0] slot0_hdr;
  logic [127:0] slot0_msg;
  logic [127:0] slot1, slot2, slot3;
  logic [15:0]  crc_val;

  logic [3:0]   data_chunks_total;
  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic         hdr_sz, hdr_be;

  function automatic logic [3:0] enc_credit(input logic [7:0] cnt);
    logic [2:0] e;
    begin
      if (cnt == 0)       e = 3'b000;
      else if (cnt == 1)  e = 3'b001;
      else if (cnt == 2)  e = 3'b010;
      else if (cnt == 4)  e = 3'b011;
      else if (cnt == 8)  e = 3'b100;
      else if (cnt == 16) e = 3'b101;
      else if (cnt == 32) e = 3'b110;
      else                e = 3'b111;
      return {1'b1, e};
    end
  endfunction

  function automatic logic [127:0] build_slot0_header(
    input logic        is_control,
    input logic [2:0]  slot0_fmt,
    input logic [2:0]  slot1_fmt,
    input logic [2:0]  slot2_fmt,
    input logic [2:0]  slot3_fmt,
    input logic        sz_bit,
    input logic        be_bit,
    input logic [3:0]  reqcrd,
    input logic [3:0]  datacrd,
    input logic [3:0]  rspcrd
  );
    logic [127:0] h;
    begin
      h = '0;
      h[0]   = is_control ? 1'b1 : 1'b0;        // Type
      h[1]   = 1'b0;                            // RV
      h[2]   = 1'b0;                            // Ak
      h[3]   = be_bit;                          // BE
      h[4]   = sz_bit;                          // Sz
      h[7:5] = slot0_fmt;                       // Slot0
      h[10:8]= slot1_fmt;                       // Slot1
      h[13:11]= slot2_fmt;                      // Slot2
      h[16:14]= slot3_fmt;                      // Slot3
      h[19:17]= 3'b0;                           // RSVD
      h[23:20]= rspcrd;                         // RspCrd
      h[27:24]= reqcrd;                         // ReqCrd
      h[31:28]= datacrd;                        // DataCrd
      return h;
    end
  endfunction

  function automatic logic [127:0] build_llcrd_slot0(
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd
  );
    logic [127:0] h;
    begin
      h = '0;
      h[0]    = 1'b1;       // Type = Control
      h[1]    = 1'b0;       // RV
      h[2]    = 1'b0;       // Ak
      h[4:3]  = 2'b0;       // RSVD
      h[7:5]  = 3'b000;     // CTL_FMT
      h[15:8] = 8'b0;       // RSVD
      h[19:16]= 4'b0;       // RSVD
      h[23:20]= rspcrd;     // RspCrd
      h[27:24]= reqcrd;     // ReqCrd
      h[31:28]= datacrd;    // DataCrd
      h[35:32]= 4'b0000;    // LLCTRL = LLCRD
      h[39:36]= 4'b0000;    // SubType = 0
      h[63:40]= 24'b0;      // bytes 5-7 = 0
      h[127:64]= 64'b0;     // Payload = 0
      return h;
    end
  endfunction

  function automatic logic [127:0] build_m2s_req_slot0(
    input logic [3:0]  opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;          // Valid
      s[36:33]= opcode;        // MemOpcode
      s[39:37]= 3'b000;        // SnpType = No-Op
      s[41:40]= 2'b11;         // MetaField = No-Op
      s[43:42]= 2'b00;         // MetaValue
      s[59:44]= tag;           // Tag
      s[106:60]= addr[51:5];   // Address[51:5]
      s[108:107]= 2'b0;        // TC
      s[112:109]= 4'b0;        // LD-ID
      s[118:113]= 6'b0;        // RSVD
      return s;
    end
  endfunction

  function automatic logic [127:0] build_m2s_rwd_slot0(
    input logic [3:0]  opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;          // Valid
      s[36:33]= opcode;        // MemOpcode
      s[39:37]= 3'b000;        // SnpType
      s[41:40]= 2'b11;         // MetaField
      s[43:42]= 2'b00;         // MetaValue
      s[59:44]= tag;           // Tag
      s[105:60]= addr[51:6];   // Address[51:6]
      s[106]  = poison;        // Poison
      s[108:107]= 2'b0;        // TC
      s[112:109]= 4'b0;        // LD-ID
      s[118:113]= 6'b0;        // RSVD
      return s;
    end
  endfunction

  function automatic logic [127:0] build_s2m_drs_slot0(
    input logic [2:0]  opcode,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
    begin
      s = '0;
      s[32]   = 1'b1;          // Valid
      s[35:33]= opcode;        // Opcode
      s[37:36]= 2'b11;         // MetaField
      s[39:38]= 2'b00;         // MetaValue
      s[55:40]= tag;           // Tag
      s[56]   = poison;        // Poison
      s[60:57]= 4'b0;          // LD-ID
      s[62:61]= 2'b00;         // DevLoad
      s[71:63]= 9'b0;          // RSVD
      return s;
    end
  endfunction

  function automatic logic [127:0] build_s2m_ndr_slot0(
    input logic [2:0]  opcode,
    input logic [15:0] tag
  );
    logic [127:0] s;
    begin
      s = '0;
      s[72]   = 1'b1;          // Valid
      s[75:73]= opcode;        // Opcode
      s[77:76]= 2'b11;         // MetaField
      s[79:78]= 2'b00;         // MetaValue
      s[95:80]= tag;           // Tag
      s[99:96]= 4'b0;          // LD-ID
      s[101:100]= 2'b00;       // DevLoad
      return s;
    end
  endfunction

  function automatic logic [127:0] build_be_chunk(input logic [63:0] be);
    logic [127:0] c;
    begin
      c = '0;
      c[31:0]   = be[31:0];
      c[63:32]  = be[63:32];
      return c;
    end
  endfunction

  always_comb begin
    slot_free      = !flit_valid || flit_ready;
    llcrd_eff      = lat || force_llcrd;
    msg_accepted   = slot_free && msg_valid && (rem == 0) && !llcrd_eff;

    nxt_state = state;
    nxt_rem   = rem;
    nxt_lat   = lat;
    nxt_flit_valid = 1'b0;
    nxt_flit = '0;
    nxt_flit_is_control = 1'b0;
    nxt_flit_is_alldata = 1'b0;
    crd_taken = 1'b0;

    if (slot_free) begin
      nxt_lat = llcrd_eff;
      unique case (1'b1)
        (rem > 0): begin
          nxt_state = S_ROLLOVER;
          if (rem > 3) begin
            nxt_flit_is_alldata = 1'b1;
            nxt_flit[127:0]   = chunk_list[0];
            nxt_flit[255:128] = chunk_list[1];
            nxt_flit[383:256] = chunk_list[2];
            nxt_flit[511:384] = chunk_list[3];
            nxt_flit[527:512] = crc_val;
            nxt_rem = rem - 4;
            for (int i = 0; i < MAX_CHUNKS-4; i++) begin
              chunk_list[i] = chunk_list[i+4];
            end
          end else begin
            nxt_flit_is_alldata = 1'b0;
            nxt_flit[127:0] = slot0_hdr;
            if (rem >= 1) nxt_flit[255:128] = chunk_list[0];
            if (rem >= 2) nxt_flit[383:256] = chunk_list[1];
            if (rem >= 3) nxt_flit[511:384] = chunk_list[2];
            nxt_flit[527:512] = crc_val;
            nxt_rem = 0;
            crd_taken = 1'b1;
          end
        end
        (llcrd_eff): begin
          nxt_state = S_LLCRD;
          nxt_flit_is_control = 1'b1;
          nxt_flit[127:0] = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
          nxt_flit[527:128] = '0;
          nxt_flit[527:512] = crc_val;
          nxt_lat = 1'b0;
          crd_taken = 1'b1;
        end
        (msg_valid): begin
          nxt_state = S_MSG;
          nxt_flit[127:0] = slot0_hdr;
          if (data_chunks_total >= 1) nxt_flit[255:128] = chunk_list[0];
          if (data_chunks_total >= 2) nxt_flit[383:256] = chunk_list[1];
          if (data_chunks_total >= 3) nxt_flit[511:384] = chunk_list[2];
          nxt_flit[527:512] = crc_val;
          if (data_chunks_total > 3) begin
            nxt_rem = data_chunks_total - 3;
            for (int i = 0; i < MAX_CHUNKS-3; i++) begin
              chunk_list[i] = chunk_list[i+3];
            end
          end else begin
            nxt_rem = 0;
          end
          crd_taken = 1'b1;
        end
        default: begin
          nxt_state = S_IDLE;
          nxt_flit_valid = 1'b0;
        end
      endcase
      nxt_flit_valid = (rem > 0) || llcrd_eff || msg_valid;
    end else begin
      nxt_lat = llcrd_eff;
    end
  end

  always_comb begin
    if (chunks_ovr_en) begin
      data_chunks_total = chunks_ovr;
      for (int i = 0; i < MAX_CHUNKS; i++) begin
        chunk_list[i] = msg_data[128*i +: 128];
      end
    end else begin
      unique case (DIRECTION)
        0: begin // M2S
          if (!msg_kind) begin // Req
            data_chunks_total = 0;
          end else begin // RwD
            if (msg_opcode == 4'h2) begin // MemWrPtl
              data_chunks_total = 5;
              chunk_list[0] = msg_data[127:0];
              chunk_list[1] = msg_data[255:128];
              chunk_list[2] = msg_data[383:256];
              chunk_list[3] = msg_data[511:384];
              chunk_list[4] = build_be_chunk(msg_byte_en);
            end else begin // MemWr
              data_chunks_total = 4;
              chunk_list[0] = msg_data[127:0];
              chunk_list[1] = msg_data[255:128];
              chunk_list[2] = msg_data[383:256];
              chunk_list[3] = msg_data[511:384];
            end
          end
        end
        1: begin // S2M
          if (!msg_kind) begin // NDR
            data_chunks_total = 0;
          end else begin // DRS
            data_chunks_total = 4;
            chunk_list[0] = msg_data[127:0];
            chunk_list[1] = msg_data[255:128];
            chunk_list[2] = msg_data[383:256];
            chunk_list[3] = msg_data[511:384];
          end
        end
      endcase
    end
  end

  always_comb begin
    slot0_hdr = '0;
    slot0_msg = '0;
    slot1 = '0; slot2 = '0; slot3 = '0;
    hdr_sz = 1'b0; hdr_be = 1'b0;
    crc_val = 16'h0000;

    if (DIRECTION == 0) begin // M2S
      if (!msg_kind) begin // Req
        slot0_hdr = build_slot0_header(1'b0, 3'b101, 3'b100, 3'b100, 3'b100, 1'b0, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_m2s_req_slot0(msg_opcode, msg_addr, msg_tag);
      end else begin // RwD
        hdr_sz = 1'b1;
        hdr_be = (msg_opcode == 4'h2);
        slot0_hdr = build_slot0_header(1'b0, 3'b100, 3'b000, 3'b000, 3'b000, hdr_sz, hdr_be,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_m2s_rwd_slot0(msg_opcode, msg_addr, msg_tag, msg_poison);
      end
    end else begin // S2M
      if (!msg_kind) begin // NDR
        slot0_hdr = build_slot0_header(1'b0, 3'b011, 3'b000, 3'b000, 3'b000, 1'b0, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_s2m_ndr_slot0(msg_opcode[2:0], msg_tag);
      end else begin // DRS
        hdr_sz = 1'b1;
        slot0_hdr = build_slot0_header(1'b0, 3'b011, 3'b000, 3'b000, 3'b000, hdr_sz, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_s2m_drs_slot0(msg_opcode[2:0], msg_tag, msg_poison);
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state            <= S_IDLE;
      rem              <= 4'd0;
      lat              <= 1'b0;
      flit_valid       <= 1'b0;
      flit_out         <= '0;
      flit_is_control  <= 1'b0;
      flit_is_alldata  <= 1'b0;
    end else begin
      state            <= nxt_state;
      rem              <= nxt_rem;
      lat              <= nxt_lat;
      flit_valid       <= nxt_flit_valid;
      flit_out         <= nxt_flit;
      flit_is_control  <= nxt_flit_is_control;
      flit_is_alldata  <= nxt_flit_is_alldata;
    end
  end

  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;

endmodule
