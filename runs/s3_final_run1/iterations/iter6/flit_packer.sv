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

  localparam logic [2:0] SEL_G0 = 3'b000;
  localparam logic [2:0] SEL_H3 = 3'b011;
  localparam logic [2:0] SEL_H4 = 3'b100;
  localparam logic [2:0] SEL_H5 = 3'b101;
  localparam logic [2:0] SEL_G4 = 3'b100;
  localparam logic [2:0] SEL_G5 = 3'b101;

  logic [3:0]  rem;
  logic        lat;
  logic        slot_free;
  logic        llcrd_eff;
  logic        is_m2s;
  logic [3:0]  chunk_ptr;
  logic [127:0] stored_chunks [0:MAX_CHUNKS-1];

  assign is_m2s     = (DIRECTION == 0);
  assign slot_free  = !flit_valid || flit_ready;
  assign llcrd_eff  = lat || force_llcrd;
  assign msg_ready  = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  function automatic logic [31:0] build_protocol_header(
    input logic [3:0] data_crd,
    input logic [3:0] req_crd,
    input logic [3:0] rsp_crd,
    input logic [2:0] slot3_sel,
    input logic [2:0] slot2_sel,
    input logic [2:0] slot1_sel,
    input logic [2:0] slot0_sel,
    input logic       sz,
    input logic       be
  );
    return { data_crd, req_crd, rsp_crd, 3'b000, slot3_sel, slot2_sel, slot1_sel, slot0_sel, sz, be, 3'b000 };
  endfunction

  logic [127:0] slot0_bits;
  logic [127:0] slot1_bits, slot2_bits, slot3_bits;
  logic [2:0]   s1_sel, s2_sel, s3_sel;
  logic [3:0]   next_rem;
  logic [3:0]   next_chunk_ptr;
  logic         next_lat;
  logic         take_crd;
  logic         is_ctrl, is_alldata;
  logic [527:0] next_flit;
  logic [31:0]  hdr32;

  // New message chunk list and header fields
  logic [127:0] new_chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   new_num_chunks;
  logic [2:0]   new_slot0_sel;
  logic [2:0]   new_empty_sel;
  logic         new_hdr_sz;
  logic         new_hdr_be;

  always_comb begin
    // Defaults for new message
    new_empty_sel = is_m2s ? SEL_G4 : SEL_G5;
    new_slot0_sel = is_m2s ? SEL_H5 : SEL_H3;
    new_hdr_sz = 1'b0;
    new_hdr_be = 1'b0;
    new_num_chunks = 0;
    for (int i = 0; i < MAX_CHUNKS; i++) new_chunk_list[i] = '0;

    // Header fields based on message kind/opcode (independent of chunks_ovr_en)
    if (is_m2s) begin
      if (msg_kind == 1'b0) begin // Req
        new_slot0_sel = SEL_H5;
        new_hdr_sz = 1'b0;
        new_hdr_be = 1'b0;
      end else begin // RwD
        new_slot0_sel = SEL_H4;
        new_hdr_sz = 1'b1;
        if (msg_opcode == 4'b0010) begin // MemWrPtl
          new_hdr_be = 1'b1;
        end else begin
          new_hdr_be = 1'b0;
        end
      end
    end else begin // S2M
      if (msg_kind == 1'b1) begin // DRS
        new_slot0_sel = SEL_H3;
        new_hdr_sz = 1'b1;
        new_hdr_be = 1'b0;
      end else begin // NDR
        new_slot0_sel = SEL_H3;
        new_hdr_sz = 1'b0;
        new_hdr_be = 1'b0;
      end
    end

    // Chunk list
    if (chunks_ovr_en) begin
      new_num_chunks = chunks_ovr;
      for (int i = 0; i < MAX_CHUNKS; i++)
        if (i < chunks_ovr) new_chunk_list[i] = msg_data[128*i +: 128];
    end else begin
      if (is_m2s) begin
        if (msg_kind == 1'b0) begin // Req
          new_num_chunks = 0;
        end else begin // RwD
          if (msg_opcode == 4'b0010) begin // MemWrPtl
            new_num_chunks = 5;
            for (int i = 0; i < 4; i++) new_chunk_list[i] = msg_data[128*i +: 128];
            new_chunk_list[4] = {64'b0, msg_byte_en};
          end else begin // MemWr
            new_num_chunks = 4;
            for (int i = 0; i < 4; i++) new_chunk_list[i] = msg_data[128*i +: 128];
          end
        end
      end else begin // S2M
        if (msg_kind == 1'b1) begin // DRS
          new_num_chunks = 4;
          for (int i = 0; i < 4; i++) new_chunk_list[i] = msg_data[128*i +: 128];
        end else begin // NDR
          new_num_chunks = 0;
        end
      end
    end

    // Main flit construction
    slot0_bits = '0;
    slot1_bits = '0;
    slot2_bits = '0;
    slot3_bits = '0;
    s1_sel = new_empty_sel; s2_sel = new_empty_sel; s3_sel = new_empty_sel;
    next_rem = rem;
    next_chunk_ptr = chunk_ptr;
    next_lat = lat;
    take_crd = 1'b0;
    is_ctrl  = 1'b0;
    is_alldata = 1'b0;
    next_flit = '0;
    hdr32 = '0;

    if (slot_free) begin
      if (rem > 0) begin
        // Rollover flits
        if (rem > 4'd3) begin
          // All-data flit
          is_alldata = 1'b1;
          slot0_bits = stored_chunks[chunk_ptr];
          slot1_bits = stored_chunks[chunk_ptr+1];
          slot2_bits = stored_chunks[chunk_ptr+2];
          slot3_bits = stored_chunks[chunk_ptr+3];
          next_rem = rem - 4;
          next_chunk_ptr = chunk_ptr + 4;
          next_lat = llcrd_eff;
        end else begin
          // Protocol flit with rollover chunks in slots 1..rem
          logic [2:0] rollover_slot0_sel = is_m2s ? SEL_H5 : SEL_H3;
          slot0_bits = '0;
          if (rem >= 1) slot1_bits = stored_chunks[chunk_ptr];
          if (rem >= 2) slot2_bits = stored_chunks[chunk_ptr+1];
          if (rem >= 3) slot3_bits = stored_chunks[chunk_ptr+2];
          s1_sel = (rem >= 1) ? SEL_G0 : new_empty_sel;
          s2_sel = (rem >= 2) ? SEL_G0 : new_empty_sel;
          s3_sel = (rem >= 3) ? SEL_G0 : new_empty_sel;
          next_rem = 0;
          next_chunk_ptr = chunk_ptr + rem;
          next_lat = llcrd_eff;
          take_crd = 1'b1;
          hdr32 = build_protocol_header(crd_data_field, crd_req_field, crd_rsp_field,
                                        s3_sel, s2_sel, s1_sel, rollover_slot0_sel, 1'b0, 1'b0);
          slot0_bits[31:0] = hdr32;
        end
      end else if (llcrd_eff) begin
        // LLCRD control flit
        is_ctrl = 1'b1;
        slot0_bits = '0;
        slot0_bits[0]     = 1'b1;  // Type = 1
        slot0_bits[1]     = 1'b0;  // RV
        slot0_bits[2]     = 1'b0;  // Ak
        slot0_bits[4:3]   = 2'b00; // RSVD
        slot0_bits[7:5]   = 3'b000; // CTL_FMT
        slot0_bits[15:8]  = 8'h00; // RSVD
        slot0_bits[19:16] = 4'h0;  // RSVD
        slot0_bits[23:20] = crd_rsp_field;
        slot0_bits[27:24] = crd_req_field;
        slot0_bits[31:28] = crd_data_field;
        slot0_bits[35:32] = 4'b0000; // LLCTRL = LLCRD
        slot0_bits[39:36] = 4'b0000; // SubType
        slot0_bits[63:40] = 24'h0;   // bytes 5-7
        slot0_bits[127:64] = 64'h0;  // Payload
        next_lat = 1'b0;
        take_crd = 1'b1;
      end else if (msg_valid) begin
        // New message flit
        logic [127:0] hdr;
        hdr = '0;
        if (is_m2s) begin
          if (msg_kind == 1'b0) begin // Req (H5)
            hdr[32]     = 1'b1;
            hdr[36:33]  = msg_opcode;
            hdr[39:37]  = 3'b000;
            hdr[41:40]  = 2'b11;
            hdr[43:42]  = 2'b00;
            hdr[59:44]  = msg_tag;
            hdr[106:60] = msg_addr[51:5];
            hdr[108:107] = 2'b00;
            hdr[112:109] = 4'b0000;
          end else begin // RwD (H4)
            hdr[32]     = 1'b1;
            hdr[36:33]  = msg_opcode;
            hdr[39:37]  = 3'b000;
            hdr[41:40]  = 2'b11;
            hdr[43:42]  = 2'b00;
            hdr[59:44]  = msg_tag;
            hdr[105:60] = msg_addr[51:6];
            hdr[106]    = msg_poison;
            hdr[108:107] = 2'b00;
            hdr[112:109] = 4'b0000;
          end
        end else begin
          if (msg_kind == 1'b1) begin // DRS (H3 first message)
            hdr[32]     = 1'b1;
            hdr[35:33]  = msg_opcode[2:0];
            hdr[37:36]  = 2'b11;
            hdr[39:38]  = 2'b00;
            hdr[55:40]  = msg_tag;
            hdr[56]     = msg_poison;
            hdr[60:57]  = 4'b0000;
            hdr[62:61]  = 2'b00;
          end else begin // NDR (H3 second message)
            hdr[72]     = 1'b1;
            hdr[75:73]  = msg_opcode[2:0];
            hdr[77:76]  = 2'b11;
            hdr[79:78]  = 2'b00;
            hdr[95:80]  = msg_tag;
            hdr[99:96]  = 4'b0000;
            hdr[101:100] = 2'b00;
          end
        end
        // Set slot selectors for slots 1-3 based on new_num_chunks
        if (new_num_chunks >= 1) begin slot1_bits = new_chunk_list[0]; s1_sel = SEL_G0; end
        if (new_num_chunks >= 2) begin slot2_bits = new_chunk_list[1]; s2_sel = SEL_G0; end
        if (new_num_chunks >= 3) begin slot3_bits = new_chunk_list[2]; s3_sel = SEL_G0; end
        // Build protocol header for slot0
        hdr32 = build_protocol_header(crd_data_field, crd_req_field, crd_rsp_field,
                                      s3_sel, s2_sel, s1_sel, new_slot0_sel, new_hdr_sz, new_hdr_be);
        slot0_bits = { hdr[127:32], hdr32 };
        // Determine rollover
        if (new_num_chunks > 3) begin
          next_rem = new_num_chunks - 3;
          next_chunk_ptr = 3;
        end else begin
          next_rem = 0;
          next_chunk_ptr = 0;
        end
        next_lat = llcrd_eff;
        take_crd = 1'b1;
      end else begin
        next_lat = llcrd_eff;
      end
    end else begin
      next_lat = llcrd_eff;
    end

    next_flit = { 16'h0000, slot3_bits, slot2_bits, slot1_bits, slot0_bits };
  end

  // Register crd_taken one cycle later to match testbench expectation (asserted when flit is output)
  logic take_crd_reg;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      take_crd_reg <= 1'b0;
    end else begin
      take_crd_reg <= take_crd;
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
      chunk_ptr       <= 4'd0;
      for (int i = 0; i < MAX_CHUNKS; i++) stored_chunks[i] <= '0;
    end else begin
      if (slot_free) begin
        flit_valid      <= (rem > 0) || llcrd_eff || msg_valid;
        flit_out        <= next_flit;
        flit_is_control <= is_ctrl;
        flit_is_alldata <= is_alldata;
        rem             <= next_rem;
        lat             <= next_lat;
        chunk_ptr       <= next_chunk_ptr;
        // Load stored_chunks when a new message is accepted
        if (msg_valid && !llcrd_eff && rem == 0) begin
          for (int i = 0; i < MAX_CHUNKS; i++) stored_chunks[i] <= new_chunk_list[i];
        end
      end
    end
  end

  assign crd_taken = rst_n && take_crd_reg;

endmodule
