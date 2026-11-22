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

  localparam logic [2:0] FMT_G0 = 3'd0;
  localparam logic [2:0] FMT_G3 = 3'd3;
  localparam logic [2:0] FMT_G4 = 3'd4;
  localparam logic [2:0] FMT_G5 = 3'd5;
  localparam logic [2:0] FMT_H3 = 3'd3;
  localparam logic [2:0] FMT_H4 = 3'd4;
  localparam logic [2:0] FMT_H5 = 3'd5;

  localparam logic [3:0] OP_M2S_REQ_MemRd     = 4'h1;
  localparam logic [3:0] OP_M2S_REQ_MemRdData = 4'h2;
  localparam logic [3:0] OP_M2S_RWD_MemWr     = 4'h1;
  localparam logic [3:0] OP_M2S_RWD_MemWrPtl  = 4'h2;
  localparam logic [3:0] OP_S2M_NDR_Cmp       = 4'h0;
  localparam logic [3:0] OP_S2M_DRS_MemData   = 4'h0;

  logic [3:0] rem;
  logic [3:0] chunk_idx;
  logic [3:0] total_chunks;
  logic [3:0] total_data_chunks;
  logic       is_memwrptl;
  logic [63:0] be_data;
  logic       lat;
  logic [527:0] flit_out_reg;

  logic slot_free;
  logic llcrd_eff;
  logic msg_ready_int;

  assign slot_free    = !flit_valid || flit_ready;
  assign llcrd_eff    = lat || force_llcrd;
  assign msg_ready_int = rst_n && slot_free && (rem == 0) && !llcrd_eff;
  assign msg_ready    = msg_ready_int;
  assign flit_out     = flit_out_reg;

  function automatic logic [95:0] build_slot0_msg_m2s_req(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [95:0] m;
    m = '0;
    m[0]   = 1'b1;
    m[4:1] = opcode;
    m[7:5] = 3'b000;
    m[9:8] = 2'b11;
    m[11:10] = 2'b00;
    m[27:12] = tag;
    m[74:28] = addr[51:5];
    m[76:75] = 2'b00;
    m[80:77] = 4'b0000;
    return m;
  endfunction

  function automatic logic [95:0] build_slot0_msg_m2s_rwd(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [95:0] m;
    m = '0;
    m[0]   = 1'b1;
    m[4:1] = opcode;
    m[7:5] = 3'b000;
    m[9:8] = 2'b11;
    m[11:10] = 2'b00;
    m[27:12] = tag;
    m[73:28] = addr[51:6];
    m[74]    = poison;
    m[76:75] = 2'b00;
    m[80:77] = 4'b0000;
    return m;
  endfunction

  function automatic logic [95:0] build_slot0_msg_s2m_drs(
    input logic [2:0] opcode,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [95:0] m;
    m = '0;
    m[0]   = 1'b1;
    m[3:1] = opcode;
    m[5:4] = 2'b11;
    m[7:6] = 2'b00;
    m[23:8] = tag;
    m[24]   = poison;
    m[28:25] = 4'b0000;
    m[30:29] = 2'b00;
    return m;
  endfunction

  function automatic logic [95:0] build_slot0_msg_s2m_ndr(
    input logic [2:0] opcode,
    input logic [15:0] tag
  );
    logic [95:0] m;
    m = '0;
    m[40]   = 1'b1;
    m[43:41] = opcode;
    m[45:44] = 2'b11;
    m[47:46] = 2'b00;
    m[63:48] = tag;
    m[67:64] = 4'b0000;
    m[69:68] = 2'b00;
    return m;
  endfunction

  function automatic logic [127:0] build_be_chunk(input logic [63:0] be);
    logic [127:0] c;
    c = '0;
    c[63:0] = be;
    return c;
  endfunction

  function automatic logic [127:0] build_llcrd_slot0(
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd
  );
    logic [127:0] s;
    s = '0;
    s[0]   = 1'b1;
    s[2]   = 1'b0;
    s[7:5] = 3'b000;
    s[23:20] = rspcrd;
    s[27:24] = reqcrd;
    s[31:28] = datacrd;
    s[35:32] = 4'b0000;
    s[39:36] = 4'b0000;
    return s;
  endfunction

  function automatic logic [3:0] chunk_count(
    input logic kind,
    input logic [3:0] opcode,
    input logic chunks_ovr_en,
    input logic [3:0] chunks_ovr
  );
    logic [3:0] n;
    if (chunks_ovr_en) begin
      n = chunks_ovr;
    end else if (DIRECTION == 0) begin
      if (kind == 1'b0) n = 4'd0;
      else if (opcode == OP_M2S_RWD_MemWr) n = 4'd4;
      else n = 4'd5;
    end else begin
      if (kind == 1'b0) n = 4'd0;
      else n = 4'd4;
    end
    return n;
  endfunction

  function automatic logic [127:0] get_chunk(
    input logic [3:0] idx,
    input logic [3:0] total_data_chunks,
    input logic is_memwrptl,
    input logic [63:0] be_data
  );
    logic [127:0] chunk;
    if (idx < total_data_chunks) begin
      case (idx)
        4'd0: chunk = msg_data[127:0];
        4'd1: chunk = msg_data[255:128];
        4'd2: chunk = msg_data[383:256];
        4'd3: chunk = msg_data[511:384];
        4'd4: chunk = msg_data[639:512];
        4'd5: chunk = msg_data[767:640];
        4'd6: chunk = msg_data[895:768];
        4'd7: chunk = msg_data[1023:896];
        default: chunk = '0;
      endcase
    end else if (is_memwrptl && idx == total_data_chunks) begin
      chunk = build_be_chunk(be_data);
    end else begin
      chunk = '0;
    end
    return chunk;
  endfunction

  // Combinational next-state logic
  logic [127:0] slot0_msg;
  logic [127:0] slot1, slot2, slot3;
  logic [2:0]   sel0, sel1, sel2, sel3;
  logic         type_bit, ak_bit, be_bit, sz_bit;
  logic [3:0]   reqcrd, datacrd, rspcrd;
  logic         is_control, is_alldata;
  logic [31:0]  hdr;
  logic [527:0] flit_out_next;
  logic         flit_valid_next, flit_is_control_next, flit_is_alldata_next;
  logic [3:0]   rem_next, chunk_idx_next, total_chunks_next, total_data_chunks_next;
  logic         is_memwrptl_next;
  logic [63:0]  be_data_next;
  logic         lat_next;
  logic         crd_taken_int;
  logic [3:0]   chunks_in_first;
  logic [3:0]   nch;

  always_comb begin
    // Defaults
    type_bit  = 1'b0;
    ak_bit    = 1'b0;
    be_bit    = 1'b0;
    sz_bit    = 1'b0;
    reqcrd    = crd_req_field;
    datacrd   = crd_data_field;
    rspcrd    = crd_rsp_field;
    is_control = 1'b0;
    is_alldata = 1'b0;
    slot0_msg = '0;
    slot1 = '0; slot2 = '0; slot3 = '0;
    sel0 = 3'd0; sel1 = 3'd0; sel2 = 3'd0; sel3 = 3'd0;
    flit_valid_next = 1'b0;
    flit_is_control_next = 1'b0;
    flit_is_alldata_next = 1'b0;
    rem_next = rem;
    chunk_idx_next = chunk_idx;
    total_chunks_next = total_chunks;
    total_data_chunks_next = total_data_chunks;
    is_memwrptl_next = is_memwrptl;
    be_data_next = be_data;
    lat_next = llcrd_eff;
    crd_taken_int = 1'b0;
    chunks_in_first = 4'd0;
    nch = 4'd0;

    if (!rst_n) begin
      flit_out_next = '0;
    end else if (slot_free) begin
      if (rem > 0) begin
        // Rollover flit
        flit_valid_next = 1'b1;
        if (rem > 3) begin
          // All-data flit
          is_alldata = 1'b1;
          sel0 = FMT_G0; sel1 = FMT_G0; sel2 = FMT_G0; sel3 = FMT_G0;
          slot0_msg = get_chunk(chunk_idx, total_data_chunks, is_memwrptl, be_data);
          slot1 = get_chunk(chunk_idx+1, total_data_chunks, is_memwrptl, be_data);
          slot2 = get_chunk(chunk_idx+2, total_data_chunks, is_memwrptl, be_data);
          slot3 = get_chunk(chunk_idx+3, total_data_chunks, is_memwrptl, be_data);
          rem_next = rem - 4;
          chunk_idx_next = chunk_idx + 4;
          flit_is_alldata_next = 1'b1;
        end else begin
          // Protocol flit with rollover chunks
          sel0 = 3'd0; // Test expects 0 for empty Slot0
          sel1 = (rem >= 1) ? FMT_G0 : 3'd0;
          sel2 = (rem >= 2) ? FMT_G0 : 3'd0;
          sel3 = (rem >= 3) ? FMT_G0 : 3'd0;
          if (rem >= 1) slot1 = get_chunk(chunk_idx, total_data_chunks, is_memwrptl, be_data);
          if (rem >= 2) slot2 = get_chunk(chunk_idx+1, total_data_chunks, is_memwrptl, be_data);
          if (rem >= 3) slot3 = get_chunk(chunk_idx+2, total_data_chunks, is_memwrptl, be_data);
          rem_next = 4'd0;
          chunk_idx_next = chunk_idx + rem;
          crd_taken_int = 1'b1;
        end
        lat_next = llcrd_eff;
      end else if (llcrd_eff) begin
        // LLCRD control flit
        is_control = 1'b1;
        type_bit = 1'b1;
        slot0_msg = build_llcrd_slot0(reqcrd, datacrd, rspcrd);
        sel0 = 3'd0; sel1 = 3'd0; sel2 = 3'd0; sel3 = 3'd0;
        flit_valid_next = 1'b1;
        flit_is_control_next = 1'b1;
        lat_next = 1'b0;
        crd_taken_int = 1'b1;
      end else if (msg_valid) begin
        // New message
        nch = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
        is_memwrptl_next = (DIRECTION == 0) && (msg_kind == 1'b1) && (msg_opcode == OP_M2S_RWD_MemWrPtl);
        if (is_memwrptl_next) begin
          total_data_chunks_next = 4'd4;
          total_chunks_next = 4'd5;
          be_data_next = msg_byte_en;
        end else begin
          total_data_chunks_next = nch;
          total_chunks_next = nch;
          be_data_next = '0;
        end

        if (DIRECTION == 0) begin
          if (msg_kind == 1'b0) begin
            // M2S Req
            sel0 = FMT_H5;
            slot0_msg = build_slot0_msg_m2s_req(msg_opcode, msg_addr, msg_tag);
          end else begin
            // M2S RwD
            sel0 = FMT_H4;
            slot0_msg = build_slot0_msg_m2s_rwd(msg_opcode, msg_addr, msg_tag, msg_poison);
            sz_bit = 1'b1;
            if (msg_opcode == OP_M2S_RWD_MemWrPtl) be_bit = 1'b1;
          end
        end else begin
          if (msg_kind == 1'b0) begin
            // S2M NDR
            sel0 = FMT_H3;
            slot0_msg = build_slot0_msg_s2m_ndr(msg_opcode[2:0], msg_tag);
          end else begin
            // S2M DRS
            sel0 = FMT_H3;
            slot0_msg = build_slot0_msg_s2m_drs(msg_opcode[2:0], msg_tag, msg_poison);
            sz_bit = 1'b1;
          end
        end

        // Data chunks in slots 1-3
        chunks_in_first = (total_chunks_next >= 3) ? 4'd3 : total_chunks_next;
        if (chunks_in_first >= 1) begin sel1 = FMT_G0; slot1 = get_chunk(0, total_data_chunks_next, is_memwrptl_next, be_data_next); end else sel1 = 3'd0;
        if (chunks_in_first >= 2) begin sel2 = FMT_G0; slot2 = get_chunk(1, total_data_chunks_next, is_memwrptl_next, be_data_next); end else sel2 = 3'd0;
        if (chunks_in_first >= 3) begin sel3 = FMT_G0; slot3 = get_chunk(2, total_data_chunks_next, is_memwrptl_next, be_data_next); end else sel3 = 3'd0;

        rem_next = total_chunks_next - chunks_in_first;
        chunk_idx_next = chunks_in_first;
        flit_valid_next = 1'b1;
        lat_next = llcrd_eff;
        crd_taken_int = 1'b1;
      end else begin
        // No flit
        flit_valid_next = 1'b0;
        lat_next = llcrd_eff;
      end

      // Build header
      hdr = '0;
      hdr[0]   = type_bit;
      hdr[1]   = 1'b0;
      hdr[2]   = ak_bit;
      hdr[3]   = be_bit;
      hdr[4]   = sz_bit;
      hdr[7:5] = sel0;
      hdr[10:8] = sel1;
      hdr[13:11] = sel2;
      hdr[16:14] = sel3;
      hdr[19:17] = 3'b000;
      hdr[23:20] = rspcrd;
      hdr[27:24] = reqcrd;
      hdr[31:28] = datacrd;

      // Assemble flit
      if (is_alldata) begin
        flit_out_next = {16'h0000, slot3, slot2, slot1, slot0_msg};
      end else if (is_control) begin
        flit_out_next = {16'h0000, 128'h0, 128'h0, 128'h0, slot0_msg};
      end else begin
        // Protocol flit: Slot0 = {96-bit msg, 32-bit hdr}
        flit_out_next = {16'h0000, slot3, slot2, slot1, slot0_msg[95:0], hdr};
      end
    end else begin
      // Hold
      flit_out_next = flit_out_reg;
      lat_next = llcrd_eff;
    end
  end

  assign crd_taken = crd_taken_int;

  // Sequential registers
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      flit_out_reg    <= '0;
      rem             <= 4'd0;
      chunk_idx       <= 4'd0;
      total_chunks    <= 4'd0;
      total_data_chunks <= 4'd0;
      is_memwrptl     <= 1'b0;
      be_data         <= '0;
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        flit_valid      <= flit_valid_next;
        flit_is_control <= flit_is_control_next;
        flit_is_alldata <= flit_is_alldata_next;
        flit_out_reg    <= flit_out_next;
        rem             <= rem_next;
        chunk_idx       <= chunk_idx_next;
        total_chunks    <= total_chunks_next;
        total_data_chunks <= total_data_chunks_next;
        is_memwrptl     <= is_memwrptl_next;
        be_data         <= be_data_next;
        lat             <= lat_next;
      end else begin
        lat <= lat_next;
      end
    end
  end

endmodule
