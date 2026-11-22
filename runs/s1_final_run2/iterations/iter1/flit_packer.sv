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

  logic slot_free;
  logic llcrd_eff;
  logic msg_ready_int;

  assign slot_free    = !flit_valid || flit_ready;
  assign llcrd_eff    = lat || force_llcrd;
  assign msg_ready_int = rst_n && slot_free && (rem == 0) && !llcrd_eff;
  assign msg_ready    = msg_ready_int;

  logic [127:0] slot0, slot1, slot2, slot3;
  logic [15:0]  crc16;
  logic [2:0]   sel0, sel1, sel2, sel3;
  logic         type_bit, ak_bit, be_bit, sz_bit;
  logic [3:0]   reqcrd, datacrd, rspcrd;
  logic         is_control, is_alldata;

  function automatic logic [3:0] enc_credit(input logic [7:0] cnt);
    logic [2:0] e;
    if (cnt == 0)       e = 3'd0;
    else if (cnt <= 1)  e = 3'd1;
    else if (cnt <= 2)  e = 3'd2;
    else if (cnt <= 4)  e = 3'd3;
    else if (cnt <= 8)  e = 3'd4;
    else if (cnt <= 16) e = 3'd5;
    else if (cnt <= 32) e = 3'd6;
    else                e = 3'd7;
    return {1'b1, e};
  endfunction

  function automatic logic [127:0] build_slot0_m2s_req(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] s;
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
  endfunction

  function automatic logic [127:0] build_slot0_m2s_rwd(
    input logic [3:0] opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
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
  endfunction

  function automatic logic [127:0] build_slot0_s2m_drs(
    input logic [2:0] opcode,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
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
  endfunction

  function automatic logic [127:0] build_slot0_s2m_ndr(
    input logic [2:0] opcode,
    input logic [15:0] tag
  );
    logic [127:0] s;
    s = '0;
    s[72]   = 1'b1;
    s[75:73] = opcode;
    s[77:76] = 2'b11;
    s[79:78] = 2'b00;
    s[95:80] = tag;
    s[99:96] = 4'b0000;
    s[101:100] = 2'b00;
    return s;
  endfunction

  function automatic logic [127:0] build_be_chunk(input logic [63:0] be);
    logic [127:0] s;
    s = '0;
    s[63:0]   = be[31:0];
    s[127:64] = be[63:32];
    return s;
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

  always_comb begin
    type_bit  = 1'b0;
    ak_bit    = 1'b0;
    be_bit    = 1'b0;
    sz_bit    = 1'b0;
    reqcrd    = crd_req_field;
    datacrd   = crd_data_field;
    rspcrd    = crd_rsp_field;
    is_control = 1'b0;
    is_alldata = 1'b0;
    slot0 = '0; slot1 = '0; slot2 = '0; slot3 = '0;
    sel0 = FMT_H5; sel1 = FMT_G4; sel2 = FMT_G4; sel3 = FMT_G4;

    if (rem > 0) begin
      if (rem > 3) begin
        is_alldata = 1'b1;
        sel0 = FMT_G0; sel1 = FMT_G0; sel2 = FMT_G0; sel3 = FMT_G0;
        slot0 = msg_data[127:0];
        slot1 = msg_data[255:128];
        slot2 = msg_data[383:256];
        slot3 = msg_data[511:384];
      end else begin
        sel0 = (DIRECTION == 0) ? FMT_H5 : FMT_H3;
        sel1 = (rem >= 1) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
        sel2 = (rem >= 2) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
        sel3 = (rem >= 3) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
        if (rem >= 1) slot1 = msg_data[127:0];
        if (rem >= 2) slot2 = msg_data[255:128];
        if (rem >= 3) slot3 = msg_data[383:256];
      end
    end else if (llcrd_eff) begin
      is_control = 1'b1;
      type_bit = 1'b1;
      sel0 = FMT_H5;
      slot0 = build_llcrd_slot0(reqcrd, datacrd, rspcrd);
      sel1 = FMT_G4; sel2 = FMT_G4; sel3 = FMT_G4;
    end else if (msg_valid) begin
      logic [3:0] nch;
      nch = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
      if (DIRECTION == 0) begin
        if (msg_kind == 1'b0) begin
          sel0 = FMT_H5;
          slot0 = build_slot0_m2s_req(msg_opcode, msg_addr, msg_tag);
        end else begin
          sel0 = FMT_H4;
          slot0 = build_slot0_m2s_rwd(msg_opcode, msg_addr, msg_tag, msg_poison);
          sz_bit = 1'b1;
          if (msg_opcode == OP_M2S_RWD_MemWrPtl) be_bit = 1'b1;
        end
        if (nch >= 1) begin sel1 = FMT_G0; slot1 = msg_data[127:0]; end else sel1 = FMT_G4;
        if (nch >= 2) begin sel2 = FMT_G0; slot2 = msg_data[255:128]; end else sel2 = FMT_G4;
        if (nch >= 3) begin sel3 = FMT_G0; slot3 = msg_data[383:256]; end else sel3 = FMT_G4;
        if (nch == 4) rem = 4'd1;
        else if (nch == 5) rem = 4'd2;
      end else begin
        if (msg_kind == 1'b0) begin
          sel0 = FMT_H3;
          slot0 = build_slot0_s2m_ndr(msg_opcode[2:0], msg_tag);
        end else begin
          sel0 = FMT_H3;
          slot0 = build_slot0_s2m_drs(msg_opcode[2:0], msg_tag, msg_poison);
          sz_bit = 1'b1;
        end
        if (nch >= 1) begin sel1 = FMT_G0; slot1 = msg_data[127:0]; end else sel1 = FMT_G5;
        if (nch >= 2) begin sel2 = FMT_G0; slot2 = msg_data[255:128]; end else sel2 = FMT_G5;
        if (nch >= 3) begin sel3 = FMT_G0; slot3 = msg_data[383:256]; end else sel3 = FMT_G5;
        if (nch == 4) rem = 4'd1;
      end
    end
  end

  always_comb begin
    logic [31:0] hdr;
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
    if (is_alldata) begin
      flit_out = {16'h0000, slot3, slot2, slot1, slot0};
    end else begin
      flit_out = {16'h0000, slot3, slot2, slot1, slot0[95:0], hdr};
    end
    crc16 = 16'h0000;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem             <= 4'd0;
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        if (rem > 0) begin
          if (rem > 3) rem <= rem - 4;
          else rem <= 4'd0;
          flit_valid      <= 1'b1;
          flit_is_control <= 1'b0;
          flit_is_alldata <= (rem > 3);
          lat <= llcrd_eff;
        end else if (llcrd_eff) begin
          flit_valid      <= 1'b1;
          flit_is_control <= 1'b1;
          flit_is_alldata <= 1'b0;
          lat <= 1'b0;
        end else if (msg_valid) begin
          logic [3:0] nch;
          nch = chunk_count(msg_kind, msg_opcode, chunks_ovr_en, chunks_ovr);
          if (DIRECTION == 0) begin
            if (msg_kind == 1'b1) begin
              if (msg_opcode == OP_M2S_RWD_MemWr) begin
                if (nch == 4) rem <= 4'd1;
                else if (nch == 5) rem <= 4'd2;
              end
            end
          end else begin
            if (msg_kind == 1'b1 && nch == 4) rem <= 4'd1;
          end
          flit_valid      <= 1'b1;
          flit_is_control <= 1'b0;
          flit_is_alldata <= 1'b0;
          lat <= llcrd_eff;
        end else begin
          flit_valid <= 1'b0;
          lat <= llcrd_eff;
        end
      end else begin
        lat <= llcrd_eff;
      end
    end
  end

  assign crd_taken = slot_free && (rem > 0 || llcrd_eff || msg_valid);

endmodule
