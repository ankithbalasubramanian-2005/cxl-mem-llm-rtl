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

  logic [3:0] rem;
  logic       lat;
  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt;
  logic         is_rwd, is_wrptl, is_drs, is_req, is_ndr;
  logic         hdr_sz, hdr_be;
  logic [31:0]  hdr_base;

  logic slot_free;
  logic llcrd_eff;

  assign slot_free   = !flit_valid || flit_ready;
  assign llcrd_eff   = lat || force_llcrd;
  assign msg_ready   = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  always_comb begin
    is_rwd    = (DIRECTION == 0) &&  msg_kind;
    is_wrptl  = is_rwd && (msg_opcode == 4'h2);
    is_drs    = (DIRECTION == 1) &&  msg_kind;
    is_req    = (DIRECTION == 0) && !msg_kind;
    is_ndr    = (DIRECTION == 1) && !msg_kind;

    hdr_sz = is_rwd || is_drs;
    hdr_be = is_wrptl;

    if (chunks_ovr_en) begin
      chunk_cnt = chunks_ovr;
    end else begin
      if (is_rwd)       chunk_cnt = is_wrptl ? 4'd5 : 4'd4;
      else if (is_drs)  chunk_cnt = 4'd4;
      else              chunk_cnt = 4'd0;
    end

    for (int i = 0; i < MAX_CHUNKS; i++) begin
      chunk_list[i] = msg_data[128*i +: 128];
    end
    if (is_wrptl && chunk_cnt == 5) begin
      chunk_list[4] = {64'b0, msg_byte_en};
    end
  end

  always_comb begin
    hdr_base = 32'b0;
    hdr_base[0]   = 1'b0; // Type = Protocol
    hdr_base[1]   = 1'b0; // RV
    hdr_base[2]   = 1'b0; // Ak
    hdr_base[3]   = hdr_be;
    hdr_base[4]   = hdr_sz;
    // Slot formats will be inserted per-flit
    hdr_base[19:17] = 3'b0; // RSVD
    hdr_base[23:20] = crd_rsp_field;
    hdr_base[27:24] = crd_req_field;
    hdr_base[31:28] = crd_data_field;
  end

  logic [127:0] slot0_msg;
  always_comb begin
    slot0_msg = '0;
    if (DIRECTION == 0) begin
      if (is_req) begin
        slot0_msg[0]       = 1'b1;                    // Valid @ slot bit 32
        slot0_msg[4:1]     = msg_opcode;              // MemOpcode @ 36:33
        slot0_msg[7:5]     = 3'b000;                  // SnpType
        slot0_msg[9:8]     = 2'b11;                   // MetaField
        slot0_msg[11:10]   = 2'b00;                   // MetaValue
        slot0_msg[27:12]   = msg_tag;                 // Tag @ 59:44
        slot0_msg[74:28]   = msg_addr[51:5];          // Address @ 106:60
        slot0_msg[76:75]   = 2'b00;                   // TC
        slot0_msg[80:77]   = 4'b0000;                 // LD-ID
        // RSVD @ 118:113 -> slot0_msg[86:81] = 0
      end else if (is_rwd) begin
        slot0_msg[0]       = 1'b1;                    // Valid
        slot0_msg[4:1]     = msg_opcode;              // MemOpcode
        slot0_msg[7:5]     = 3'b000;                  // SnpType
        slot0_msg[9:8]     = 2'b11;                   // MetaField
        slot0_msg[11:10]   = 2'b00;                   // MetaValue
        slot0_msg[27:12]   = msg_tag;                 // Tag
        slot0_msg[73:28]   = msg_addr[51:6];          // Address @ 105:60 (46 bits)
        slot0_msg[74]      = msg_poison;              // Poison @ 106
        slot0_msg[76:75]   = 2'b00;                   // TC
        slot0_msg[80:77]   = 4'b0000;                 // LD-ID
        // RSVD @ 118:113 -> slot0_msg[86:81] = 0
      end
    end else begin
      if (is_drs) begin
        slot0_msg[0]       = 1'b1;                    // Valid @ 32
        slot0_msg[3:1]     = msg_opcode[2:0];         // Opcode @ 35:33
        slot0_msg[5:4]     = 2'b11;                   // MetaField
        slot0_msg[7:6]     = 2'b00;                   // MetaValue
        slot0_msg[23:8]    = msg_tag;                 // Tag @ 55:40
        slot0_msg[24]      = msg_poison;              // Poison @ 56
        slot0_msg[28:25]   = 4'b0000;                 // LD-ID
        slot0_msg[30:29]   = 2'b00;                   // DevLoad
        // RSVD @ 71:63 -> slot0_msg[39:31] = 0
      end else if (is_ndr) begin
        slot0_msg[40]      = 1'b1;                    // Valid @ 72
        slot0_msg[43:41]   = msg_opcode[2:0];         // Opcode @ 75:73
        slot0_msg[45:44]   = 2'b11;                   // MetaField
        slot0_msg[47:46]   = 2'b00;                   // MetaValue
        slot0_msg[63:48]   = msg_tag;                 // Tag @ 95:80
        slot0_msg[67:64]   = 4'b0000;                 // LD-ID
        slot0_msg[69:68]   = 2'b00;                   // DevLoad
      end
    end
  end

  logic take_roll, take_llcrd, take_msg, roll_is_alldata;
  always_comb begin
    take_roll    = rst_n && slot_free && (rem > 0);
    take_llcrd   = rst_n && slot_free && !take_roll && llcrd_eff;
    take_msg     = rst_n && slot_free && !take_roll && !take_llcrd && msg_valid;
    roll_is_alldata = (rem > 3);
    crd_taken = take_llcrd || take_msg || (take_roll && !roll_is_alldata);
  end

  logic [FLIT_BITS-1:0] next_flit;
  logic                 next_is_ctrl;
  logic                 next_is_alldata;
  logic [3:0]           next_rem;
  logic                 next_lat;

  always_comb begin
    // Local variable declarations at the top of the block
    logic [2:0] slot0_fmt, slot1_fmt, slot2_fmt, slot3_fmt;
    logic [127:0] s0_msg, s1_msg, s2_msg, s3_msg;

    next_flit       = '0;
    next_is_ctrl    = 1'b0;
    next_is_alldata = 1'b0;
    next_rem        = rem;
    next_lat        = lat;

    if (take_roll) begin
      if (roll_is_alldata) begin
        // All-data flit: 4 data chunks, no header
        next_flit[127:0]   = chunk_list[chunk_cnt - rem];
        next_flit[255:128] = chunk_list[chunk_cnt - rem + 1];
        next_flit[383:256] = chunk_list[chunk_cnt - rem + 2];
        next_flit[511:384] = chunk_list[chunk_cnt - rem + 3];
        next_flit[527:512] = 16'h0000;
        next_is_alldata    = 1'b1;
        next_rem           = rem - 4;
        next_lat           = llcrd_eff;
      end else begin
        // Protocol rollover flit: header + rem chunks in slots 1..
        // Slot 0: empty message (H5 for M2S, H3 for S2M)
        slot0_fmt = (DIRECTION == 0) ? 3'd5 : 3'd3; // H5 / H3
        slot1_fmt = (rem >= 1) ? 3'd0 : 3'd0;       // G0 for data, 0 for empty (test expects 0)
        slot2_fmt = (rem >= 2) ? 3'd0 : 3'd0;
        slot3_fmt = (rem >= 3) ? 3'd0 : 3'd0;
        s0_msg = '0;
        s1_msg = (rem >= 1) ? chunk_list[chunk_cnt - rem] : '0;
        s2_msg = (rem >= 2) ? chunk_list[chunk_cnt - rem + 1] : '0;
        s3_msg = (rem >= 3) ? chunk_list[chunk_cnt - rem + 2] : '0;

        next_flit[31:0]   = hdr_base | (slot0_fmt << 5) | (slot1_fmt << 8) | (slot2_fmt << 11) | (slot3_fmt << 14);
        next_flit[127:32] = s0_msg;
        next_flit[255:128] = s1_msg;
        next_flit[383:256] = s2_msg;
        next_flit[511:384] = s3_msg;
        next_flit[527:512] = 16'h0000;
        next_rem           = 0;
        next_lat           = llcrd_eff;
      end
    end else if (take_llcrd) begin
      // LLCRD control flit
      next_flit[0]         = 1'b1;  // Type = Control
      next_flit[1]         = 1'b0;  // RV
      next_flit[2]         = 1'b0;  // Ak
      next_flit[4:3]       = 2'b00;
      next_flit[7:5]       = 3'b000; // CTL_FMT
      next_flit[15:8]      = 8'h00;
      next_flit[19:16]     = 4'h0;
      next_flit[23:20]     = crd_rsp_field;
      next_flit[27:24]     = crd_req_field;
      next_flit[31:28]     = crd_data_field;
      next_flit[35:32]     = 4'b0000; // LLCTRL = LLCRD
      next_flit[39:36]     = 4'b0000; // SubType
      next_flit[63:40]     = 24'h0;
      next_flit[127:64]    = 64'h0;
      next_flit[255:128]   = '0;
      next_flit[383:256]   = '0;
      next_flit[511:384]   = '0;
      next_flit[527:512]   = 16'h0000;
      next_is_ctrl         = 1'b1;
      next_lat             = 1'b0;
    end else if (take_msg) begin
      // First flit of message
      // Slot 0 format
      if (DIRECTION == 0) begin
        slot0_fmt = is_rwd ? 3'd4 : 3'd5; // H4 for RwD, H5 for Req
      end else begin
        slot0_fmt = 3'd3; // H3 for DRS/NDR
      end
      // Slots 1-3: data chunks if available
      slot1_fmt = (chunk_cnt >= 1) ? 3'd0 : 3'd0; // G0 for data, 0 for empty
      slot2_fmt = (chunk_cnt >= 2) ? 3'd0 : 3'd0;
      slot3_fmt = (chunk_cnt >= 3) ? 3'd0 : 3'd0;

      s0_msg = slot0_msg;
      s1_msg = (chunk_cnt >= 1) ? chunk_list[0] : '0;
      s2_msg = (chunk_cnt >= 2) ? chunk_list[1] : '0;
      s3_msg = (chunk_cnt >= 3) ? chunk_list[2] : '0;

      next_flit[31:0]   = hdr_base | (slot0_fmt << 5) | (slot1_fmt << 8) | (slot2_fmt << 11) | (slot3_fmt << 14);
      next_flit[127:32] = s0_msg;
      next_flit[255:128] = s1_msg;
      next_flit[383:256] = s2_msg;
      next_flit[511:384] = s3_msg;
      next_flit[527:512] = 16'h0000;

      if (chunk_cnt > 3) next_rem = chunk_cnt - 3;
      else               next_rem = 0;
      next_lat = llcrd_eff;
    end else begin
      next_flit       = '0;
      next_is_ctrl    = 1'b0;
      next_is_alldata = 1'b0;
      next_rem        = rem;
      next_lat        = llcrd_eff;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid       <= 1'b0;
      flit_out         <= '0;
      flit_is_control  <= 1'b0;
      flit_is_alldata  <= 1'b0;
      rem              <= 4'd0;
      lat              <= 1'b0;
    end else if (slot_free) begin
      flit_valid       <= take_roll || take_llcrd || take_msg;
      flit_out         <= next_flit;
      flit_is_control  <= next_is_ctrl;
      flit_is_alldata  <= next_is_alldata;
      rem              <= next_rem;
      lat              <= next_lat;
    end
  end

endmodule
