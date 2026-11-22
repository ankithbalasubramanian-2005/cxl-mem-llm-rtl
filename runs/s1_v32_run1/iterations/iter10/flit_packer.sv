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
  logic [127:0] slot0_combined;
  logic [127:0] empty_slot0_hdr;
  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [127:0] chunk_reg   [0:MAX_CHUNKS-1];
  logic [3:0]   data_chunks_total;
  logic [3:0]   data_chunks_total_reg;
  logic         hdr_sz, hdr_be;
  logic [15:0]  crc_val;

  logic         msg_buffer_valid;
  logic         msg_kind_buf;
  logic [3:0]   msg_opcode_buf;
  logic [51:0]  msg_addr_buf;
  logic [15:0]  msg_tag_buf;
  logic         msg_poison_buf;
  logic [63:0]  msg_byte_en_buf;
  logic         chunks_ovr_en_buf;
  logic [3:0]   chunks_ovr_buf;
  logic [127:0] msg_data_buf [0:MAX_CHUNKS-1];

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
      h[0]   = is_control ? 1'b1 : 1'b0;
      h[1]   = 1'b0;
      h[2]   = 1'b0;
      h[3]   = be_bit;
      h[4]   = sz_bit;
      h[7:5] = slot0_fmt;
      h[10:8]= slot1_fmt;
      h[13:11]= slot2_fmt;
      h[16:14]= slot3_fmt;
      h[19:17]= 3'b0;
      h[23:20]= rspcrd;
      h[27:24]= reqcrd;
      h[31:28]= datacrd;
      return h;
    end
  endfunction

  function automatic logic [127:0] build_empty_slot0_header(
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd,
    input logic [2:0] slot1_fmt,
    input logic [2:0] slot2_fmt,
    input logic [2:0] slot3_fmt
  );
    logic [127:0] h;
    logic [2:0] slot0_fmt;
    begin
      h = '0;
      h[0]   = 1'b0;
      h[1]   = 1'b0;
      h[2]   = 1'b0;
      h[3]   = 1'b0;
      h[4]   = 1'b0;
      if (DIRECTION == 0) slot0_fmt = 3'b101;
      else                slot0_fmt = 3'b011;
      h[7:5] = slot0_fmt;
      h[10:8] = slot1_fmt;
      h[13:11] = slot2_fmt;
      h[16:14] = slot3_fmt;
      h[19:17] = 3'b0;
      h[23:20] = rspcrd;
      h[27:24] = reqcrd;
      h[31:28] = datacrd;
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
      h[0]    = 1'b1;
      h[1]    = 1'b0;
      h[2]    = 1'b0;
      h[4:3]  = 2'b0;
      h[7:5]  = 3'b000;
      h[15:8] = 8'b0;
      h[19:16]= 4'b0;
      h[23:20]= rspcrd;
      h[27:24]= reqcrd;
      h[31:28]= datacrd;
      h[35:32]= 4'b0000;
      h[39:36]= 4'b0000;
      h[63:40]= 24'b0;
      h[127:64]= 64'b0;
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
      s[32]   = 1'b1;
      s[36:33]= opcode;
      s[39:37]= 3'b000;
      s[41:40]= 2'b11;
      s[43:42]= 2'b00;
      s[59:44]= tag;
      s[106:60]= addr[51:5];
      s[108:107]= 2'b0;
      s[112:109]= 4'b0;
      s[118:113]= 6'b0;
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
      s[32]   = 1'b1;
      s[36:33]= opcode;
      s[39:37]= 3'b000;
      s[41:40]= 2'b11;
      s[43:42]= 2'b00;
      s[59:44]= tag;
      s[105:60]= addr[51:6];
      s[106]  = poison;
      s[108:107]= 2'b0;
      s[112:109]= 4'b0;
      s[118:113]= 6'b0;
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
      s[32]   = 1'b1;
      s[35:33]= opcode;
      s[37:36]= 2'b11;
      s[39:38]= 2'b00;
      s[55:40]= tag;
      s[56]   = poison;
      s[60:57]= 4'b0;
      s[62:61]= 2'b00;
      s[71:63]= 9'b0;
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
      s[72]   = 1'b1;
      s[75:73]= opcode;
      s[77:76]= 2'b11;
      s[79:78]= 2'b00;
      s[95:80]= tag;
      s[99:96]= 4'b0;
      s[101:100]= 2'b00;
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

  logic [2:0] empty_slot_fmt;
  always_comb begin
    empty_slot_fmt = (DIRECTION == 0) ? 3'b100 : 3'b101;
  end

  always_comb begin
    logic [2:0] s1_fmt, s2_fmt, s3_fmt;
    // Default assignments to avoid latches
    data_chunks_total = 4'd0;
    for (int i = 0; i < MAX_CHUNKS; i++) begin
      chunk_list[i] = '0;
    end

    if (chunks_ovr_en) begin
      data_chunks_total = chunks_ovr;
      for (int i = 0; i < MAX_CHUNKS; i++) begin
        chunk_list[i] = msg_data[128*i +: 128];
      end
    end else begin
      unique case (DIRECTION)
        0: begin
          if (!msg_kind) begin
            data_chunks_total = 0;
          end else begin
            if (msg_opcode == 4'h2) begin
              data_chunks_total = 5;
              chunk_list[0] = msg_data[127:0];
              chunk_list[1] = msg_data[255:128];
              chunk_list[2] = msg_data[383:256];
              chunk_list[3] = msg_data[511:384];
              chunk_list[4] = build_be_chunk(msg_byte_en);
            end else begin
              data_chunks_total = 4;
              chunk_list[0] = msg_data[127:0];
              chunk_list[1] = msg_data[255:128];
              chunk_list[2] = msg_data[383:256];
              chunk_list[3] = msg_data[511:384];
            end
          end
        end
        1: begin
          if (!msg_kind) begin
            data_chunks_total = 0;
          end else begin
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
    logic [2:0] s1_fmt, s2_fmt, s3_fmt;
    slot0_hdr = '0;
    slot0_msg = '0;
    hdr_sz = 1'b0; hdr_be = 1'b0;
    crc_val = 16'h0000;

    s1_fmt = (data_chunks_total >= 1) ? 3'b000 : empty_slot_fmt;
    s2_fmt = (data_chunks_total >= 2) ? 3'b000 : empty_slot_fmt;
    s3_fmt = (data_chunks_total >= 3) ? 3'b000 : empty_slot_fmt;

    if (DIRECTION == 0) begin
      if (!msg_kind) begin
        slot0_hdr = build_slot0_header(1'b0, 3'b101, empty_slot_fmt, empty_slot_fmt, empty_slot_fmt, 1'b0, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_m2s_req_slot0(msg_opcode, msg_addr, msg_tag);
      end else begin
        hdr_sz = 1'b1;
        hdr_be = (msg_opcode == 4'h2);
        slot0_hdr = build_slot0_header(1'b0, 3'b100, s1_fmt, s2_fmt, s3_fmt, hdr_sz, hdr_be,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_m2s_rwd_slot0(msg_opcode, msg_addr, msg_tag, msg_poison);
      end
    end else begin
      if (!msg_kind) begin
        slot0_hdr = build_slot0_header(1'b0, 3'b011, empty_slot_fmt, empty_slot_fmt, empty_slot_fmt, 1'b0, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_s2m_ndr_slot0(msg_opcode[2:0], msg_tag);
      end else begin
        hdr_sz = 1'b1;
        slot0_hdr = build_slot0_header(1'b0, 3'b011, s1_fmt, s2_fmt, s3_fmt, hdr_sz, 1'b0,
                                       crd_req_field, crd_data_field, crd_rsp_field);
        slot0_msg = build_s2m_drs_slot0(msg_opcode[2:0], msg_tag, msg_poison);
      end
    end
    slot0_combined = slot0_hdr | slot0_msg;
  end

  always_comb begin
    logic [2:0] s1_fmt, s2_fmt, s3_fmt;
    s1_fmt = (rem >= 1) ? 3'b000 : empty_slot_fmt;
    s2_fmt = (rem >= 2) ? 3'b000 : empty_slot_fmt;
    s3_fmt = (rem >= 3) ? 3'b000 : empty_slot_fmt;
    empty_slot0_hdr = build_empty_slot0_header(crd_req_field, crd_data_field, crd_rsp_field, s1_fmt, s2_fmt, s3_fmt);
  end

  always_comb begin
    slot_free      = !flit_valid || flit_ready;
    llcrd_eff      = lat || force_llcrd;
    msg_accepted   = slot_free && msg_valid && (rem == 0) && !llcrd_eff;

    // Default: hold current flit
    nxt_state            = state;
    nxt_rem              = rem;
    nxt_lat              = lat;
    nxt_flit_valid       = flit_valid;
    nxt_flit             = flit_out;
    nxt_flit_is_control  = flit_is_control;
    nxt_flit_is_alldata  = flit_is_alldata;
    crd_taken            = 1'b0;

    if (!rst_n) begin
      crd_taken = 1'b0;
    end else if (slot_free) begin
      nxt_lat = llcrd_eff;
      unique case (1'b1)
        (rem > 0): begin
          nxt_state = S_ROLLOVER;
          nxt_flit_valid = 1'b1;
          if (rem > 3) begin
            nxt_flit_is_alldata = 1'b1;
            nxt_flit_is_control = 1'b0;
            nxt_flit[127:0]   = chunk_reg[0];
            nxt_flit[255:128] = chunk_reg[1];
            nxt_flit[383:256] = chunk_reg[2];
            nxt_flit[511:384] = chunk_reg[3];
            nxt_flit[527:512] = crc_val;
            nxt_rem = rem - 4;
          end else begin
            nxt_flit_is_alldata = 1'b0;
            nxt_flit_is_control = 1'b0;
            nxt_flit[127:0] = empty_slot0_hdr;
            if (rem >= 1) nxt_flit[255:128] = chunk_reg[0];
            if (rem >= 2) nxt_flit[383:256] = chunk_reg[1];
            if (rem >= 3) nxt_flit[511:384] = chunk_reg[2];
            nxt_flit[527:512] = crc_val;
            nxt_rem = 0;
            crd_taken = 1'b1;
          end
        end
        (llcrd_eff): begin
          nxt_state = S_LLCRD;
          nxt_flit_valid = 1'b1;
          nxt_flit_is_control = 1'b1;
          nxt_flit_is_alldata = 1'b0;
          nxt_flit[127:0] = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
          nxt_flit[527:128] = '0;
          nxt_flit[527:512] = crc_val;
          nxt_lat = 1'b0;
          crd_taken = 1'b1;
        end
        (msg_valid): begin
          nxt_state = S_MSG;
          nxt_flit_valid = 1'b1;
          nxt_flit_is_control = 1'b0;
          nxt_flit_is_alldata = 1'b0;
          nxt_flit[127:0] = slot0_combined;
          if (data_chunks_total >= 1) nxt_flit[255:128] = chunk_list[0];
          if (data_chunks_total >= 2) nxt_flit[383:256] = chunk_list[1];
          if (data_chunks_total >= 3) nxt_flit[511:384] = chunk_list[2];
          nxt_flit[527:512] = crc_val;
          if (data_chunks_total > 3) begin
            nxt_rem = data_chunks_total - 3;
          end else begin
            nxt_rem = 0;
          end
          crd_taken = 1'b1;
        end
        default: begin
          nxt_state = S_IDLE;
          nxt_flit_valid = 1'b0;
          nxt_flit_is_control = 1'b0;
          nxt_flit_is_alldata = 1'b0;
          nxt_flit = '0;
        end
      endcase
    end else begin
      nxt_lat = llcrd_eff;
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
      msg_buffer_valid <= 1'b0;
      data_chunks_total_reg <= 4'd0;
      for (int i=0; i<MAX_CHUNKS; i++) chunk_reg[i] <= '0;
    end else begin
      state            <= nxt_state;
      rem              <= nxt_rem;
      lat              <= nxt_lat;
      flit_valid       <= nxt_flit_valid;
      flit_out         <= nxt_flit;
      flit_is_control  <= nxt_flit_is_control;
      flit_is_alldata  <= nxt_flit_is_alldata;

      if (msg_accepted) begin
        msg_buffer_valid <= 1'b1;
        msg_kind_buf     <= msg_kind;
        msg_opcode_buf   <= msg_opcode;
        msg_addr_buf     <= msg_addr;
        msg_tag_buf      <= msg_tag;
        msg_poison_buf   <= msg_poison;
        msg_byte_en_buf  <= msg_byte_en;
        chunks_ovr_en_buf<= chunks_ovr_en;
        chunks_ovr_buf   <= chunks_ovr;
        data_chunks_total_reg <= data_chunks_total;
        for (int i=0; i<MAX_CHUNKS; i++) begin
          msg_data_buf[i] <= msg_data[128*i +: 128];
        end
        if (data_chunks_total > 3) begin
          for (int i=0; i<MAX_CHUNKS-3; i++) chunk_reg[i] <= chunk_list[i+3];
          for (int i=MAX_CHUNKS-3; i<MAX_CHUNKS; i++) chunk_reg[i] <= '0;
        end else begin
          for (int i=0; i<MAX_CHUNKS; i++) chunk_reg[i] <= chunk_list[i];
        end
      end

      if (slot_free && rem > 0) begin
        if (rem > 3) begin
          for (int i=0; i<MAX_CHUNKS-4; i++) chunk_reg[i] <= chunk_reg[i+4];
          for (int i=MAX_CHUNKS-4; i<MAX_CHUNKS; i++) chunk_reg[i] <= '0;
        end else begin
          msg_buffer_valid <= 1'b0;
        end
      end
    end
  end

  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;

endmodule
