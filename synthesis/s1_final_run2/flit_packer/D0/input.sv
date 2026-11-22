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

  // Combinational signals for next flit
  logic [127:0] slot0_msg;   // 96-bit message part for protocol flits, 128-bit for data
  logic [127:0] slot1, slot2, slot3;
  logic [15:0]  crc16;
  logic [2:0]   sel0, sel1, sel2, sel3;
  logic         type_bit, ak_bit, be_bit, sz_bit;
  logic [3:0]   reqcrd, datacrd, rspcrd;
  logic         is_control, is_alldata;
  logic [31:0]  hdr;
  logic [527:0] flit_out_next;
  logic         flit_valid_next, flit_is_control_next, flit_is_alldata_next;
  logic [3:0]   rem_next;
  logic         lat_next;
  logic         crd_taken_int;

  function automatic logic [95:0] build_slot0_msg_m2s_req(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [95:0] m;
    m = '0;
    m[0]   = 1'b1;                       // Valid
    m[4:1] = opcode;                     // MemOpcode
    m[7:5] = 3'b000;                     // SnpType
    m[9:8] = 2'b11;                      // MetaField
    m[11:10] = 2'b00;                    // MetaValue
    m[27:12] = tag;                      // Tag
    m[74:28] = addr[51:5];               // Address[51:5]
    m[76:75] = 2'b00;                    // TC
    m[80:77] = 4'b0000;                  // LD-ID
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
    m[73:28] = addr[51:6];               // Address[51:6]
    m[74]    = poison;                   // Poison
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
    m[40]   = 1'b1;                      // Valid at bit 40 (72-32)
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
    s[0]   = 1'b1;       // Type = 1
    s[2]   = 1'b0;       // Ak = 0
    s[7:5] = 3'b000;     // CTL_FMT = 000
    s[23:20] = rspcrd;
    s[27:24] = reqcrd;
    s[31:28] = datacrd;
    s[35:32] = 4'b0000;  // LLCTRL = 0000
    s[39:36] = 4'b0000;  // SubType = 0000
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

  // Combinational next-state logic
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
    sel0 = FMT_H5; sel1 = FMT_G4; sel2 = FMT_G4; sel3 = FMT_G4;
    flit_valid_next = 1'b0;
    flit_is_control_next = 1'b0;
    flit_is_alldata_next = 1'b0;
    rem_next = rem;
    lat_next = llcrd_eff;
    crd_taken_int = 1'b0;

    if (!rst_n) begin
      // During reset, output zeros
      flit_out_next = '0;
    end else if (slot_free) begin
      if (rem > 0) begin
        // Rollover flit
        flit_valid_next = 1'b1;
        if (rem > 3) begin
          // All-data flit
          is_alldata = 1'b1;
          sel0 = FMT_G0; sel1 = FMT_G0; sel2 = FMT_G0; sel3 = FMT_G0;
          slot0_msg = msg_data[127:0];
          slot1 = msg_data[255:128];
          slot2 = msg_data[383:256];
          slot3 = msg_data[511:384];
          rem_next = rem - 4;
          flit_is_alldata_next = 1'b1;
        end else begin
          // Protocol flit with rollover chunks
          sel0 = (DIRECTION == 0) ? FMT_H5 : FMT_H3;
          sel1 = (rem >= 1) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          sel2 = (rem >= 2) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          sel3 = (rem >= 3) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          if (rem >= 1) slot1 = msg_data[127:0];
          if (rem >= 2) slot2 = msg_data[255:128];
          if (rem >= 3) slot3 = msg_data[383:256];
          rem_next = 4'd0;
          crd_taken_int = 1'b1;
        end
        lat_next = llcrd_eff;
      end else if (llcrd_eff) begin
        // LLCRD control flit
        is_control = 1'b1;
        type_bit = 1'b1;
        slot0_msg = build_llcrd_slot0(reqcrd, datacrd, rspcrd);
        sel0 = FMT_H5; // arbitrary, not used
        sel1 = FMT_G4; sel2 = FMT_G4; sel3 = FMT_G4;
        flit_valid_next = 1'b1;
        flit_is_control_next = 1'b1;
        lat_next = 1'b0;
        crd_taken_int = 1'b1;
      end else if (msg_valid) begin
        // New message
        logic [3:0] nch;
        nch = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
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
          if (nch >= 1) begin sel1 = FMT_G0; slot1 = msg_data[127:0]; end else sel1 = FMT_G4;
          if (nch >= 2) begin sel2 = FMT_G0; slot2 = msg_data[255:128]; end else sel2 = FMT_G4;
          if (nch >= 3) begin sel3 = FMT_G0; slot3 = msg_data[383:256]; end else sel3 = FMT_G4;
          if (nch == 4) rem_next = 4'd1;
          else if (nch == 5) rem_next = 4'd2;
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
          if (nch >= 1) begin sel1 = FMT_G0; slot1 = msg_data[127:0]; end else sel1 = FMT_G5;
          if (nch >= 2) begin sel2 = FMT_G0; slot2 = msg_data[255:128]; end else sel2 = FMT_G5;
          if (nch >= 3) begin sel3 = FMT_G0; slot3 = msg_data[383:256]; end else sel3 = FMT_G5;
          if (nch == 4) rem_next = 4'd1;
        end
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
        // LLCRD: slot0_msg is full 128-bit slot0
        flit_out_next = {16'h0000, slot3, slot2, slot1, slot0_msg};
      end else begin
        // Protocol flit: slot0_msg is 96-bit message
        flit_out_next = {16'h0000, slot3, slot2, slot1, slot0_msg, hdr};
      end
    end else begin
      // Hold: keep previous flit_out_reg (no change)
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
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        flit_valid      <= flit_valid_next;
        flit_is_control <= flit_is_control_next;
        flit_is_alldata <= flit_is_alldata_next;
        flit_out_reg    <= flit_out_next;
        rem             <= rem_next;
        lat             <= lat_next;
      end else begin
        lat <= lat_next;
      end
    end
  end

endmodule
