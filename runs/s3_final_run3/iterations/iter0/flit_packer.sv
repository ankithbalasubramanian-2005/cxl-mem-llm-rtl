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

  localparam logic [2:0] SLOT_H0 = 3'b000;
  localparam logic [2:0] SLOT_H3 = 3'b011;
  localparam logic [2:0] SLOT_H4 = 3'b100;
  localparam logic [2:0] SLOT_H5 = 3'b101;
  localparam logic [2:0] SLOT_G0 = 3'b000;
  localparam logic [2:0] SLOT_G3 = 3'b011;
  localparam logic [2:0] SLOT_G4 = 3'b100;
  localparam logic [2:0] SLOT_G5 = 3'b101;

  localparam logic [3:0] OP_MEM_RD      = 4'b0001;
  localparam logic [3:0] OP_MEM_RD_DATA = 4'b0010;
  localparam logic [3:0] OP_MEM_WR      = 4'b0001;
  localparam logic [3:0] OP_MEM_WR_PTL  = 4'b0010;
  localparam logic [3:0] OP_CMP         = 4'b0000;
  localparam logic [3:0] OP_MEM_DATA    = 4'b0000;

  logic [3:0] rem;
  logic       lat;
  logic       slot_free;
  logic       llcrd_eff;
  logic [527:0] flit_next;
  logic         flit_valid_next;
  logic         flit_is_control_next;
  logic         flit_is_alldata_next;
  logic         crd_taken_next;
  logic [3:0]   rem_next;
  logic         lat_next;

  logic [127:0] slot0, slot1, slot2, slot3;
  logic [15:0]  crc_val;

  logic [127:0] chunk_list [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt;
  logic         sz_hdr, be_hdr;
  logic [2:0]   slot0_fmt;
  logic [2:0]   slot1_fmt, slot2_fmt, slot3_fmt;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = lat || force_llcrd;
  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  function automatic logic [3:0] enc_credit (input logic [7:0] n);
    logic [2:0] e;
    begin
      if (n == 0)       e = 3'b000;
      else if (n == 1)  e = 3'b001;
      else if (n == 2)  e = 3'b010;
      else if (n <= 4)  e = 3'b011;
      else if (n <= 8)  e = 3'b100;
      else if (n <= 16) e = 3'b101;
      else if (n <= 32) e = 3'b110;
      else              e = 3'b111;
      return {1'b1, e};
    end
  endfunction

  function automatic logic [3:0] dec_credit (input logic [3:0] f);
    logic [7:0] n;
    begin
      if (!f[3]) return 8'd0;
      case (f[2:0])
        3'b000: n = 8'd0;
        3'b001: n = 8'd1;
        3'b010: n = 8'd2;
        3'b011: n = 8'd4;
        3'b100: n = 8'd8;
        3'b101: n = 8'd16;
        3'b110: n = 8'd32;
        3'b111: n = 8'd64;
        default: n = 8'd0;
      endcase
      return n;
    end
  endfunction

  always_comb begin
    logic [127:0] hdr;
    logic [127:0] msg0, msg1;
    logic [127:0] data_chunks [0:3];
    logic [3:0]   i;
    logic [3:0]   n_chunks;
    logic         is_req, is_rwd, is_ndr, is_drs;
    logic         is_memwr, is_memwrptl;

    is_req      = (DIRECTION == 0) && (msg_kind == 0);
    is_rwd      = (DIRECTION == 0) && (msg_kind == 1);
    is_ndr      = (DIRECTION == 1) && (msg_kind == 0);
    is_drs      = (DIRECTION == 1) && (msg_kind == 1);
    is_memwr    = is_rwd && (msg_opcode == OP_MEM_WR);
    is_memwrptl = is_rwd && (msg_opcode == OP_MEM_WR_PTL);

    if (chunks_ovr_en) begin
      n_chunks = chunks_ovr;
      for (i = 0; i < MAX_CHUNKS; i++) begin
        if (i < n_chunks) chunk_list[i] = msg_data[128*i +: 128];
        else              chunk_list[i] = 128'h0;
      end
    end else begin
      if (is_req || is_ndr) begin
        n_chunks = 0;
      end else if (is_drs || is_memwr) begin
        n_chunks = 4;
        for (i = 0; i < 4; i++) chunk_list[i] = msg_data[128*i +: 128];
      end else if (is_memwrptl) begin
        n_chunks = 5;
        for (i = 0; i < 4; i++) chunk_list[i] = msg_data[128*i +: 128];
        chunk_list[4] = {64'h0, msg_byte_en};
      end else begin
        n_chunks = 0;
      end
    end

    sz_hdr = (is_rwd || is_drs);
    be_hdr = is_memwrptl;

    if (DIRECTION == 0) begin
      slot0_fmt = is_rwd ? SLOT_H4 : SLOT_H5;
      slot1_fmt = SLOT_G4;
      slot2_fmt = SLOT_G4;
      slot3_fmt = SLOT_G4;
    end else begin
      slot0_fmt = SLOT_H3;
      slot1_fmt = SLOT_G5;
      slot2_fmt = SLOT_G5;
      slot3_fmt = SLOT_G5;
    end

    hdr = 128'h0;
    hdr[0]   = 1'b0;
    hdr[1]   = 1'b0;
    hdr[2]   = 1'b0;
    hdr[3]   = be_hdr;
    hdr[4]   = sz_hdr;
    hdr[7:5] = slot0_fmt;
    hdr[10:8] = slot1_fmt;
    hdr[13:11] = slot2_fmt;
    hdr[16:14] = slot3_fmt;
    hdr[19:17] = 3'b0;
    hdr[23:20] = crd_rsp_field;
    hdr[27:24] = crd_req_field;
    hdr[31:28] = crd_data_field;

    msg0 = 128'h0;
    msg1 = 128'h0;

    if (is_req) begin
      msg0[32] = 1'b1;
      msg0[36:33] = msg_opcode;
      msg0[39:37] = 3'b000;
      msg0[41:40] = 2'b11;
      msg0[43:42] = 2'b00;
      msg0[59:44] = msg_tag;
      msg0[106:60] = msg_addr[51:5];
      msg0[108:107] = 2'b00;
      msg0[112:109] = 4'b0000;
    end else if (is_rwd) begin
      msg0[32] = 1'b1;
      msg0[36:33] = msg_opcode;
      msg0[39:37] = 3'b000;
      msg0[41:40] = 2'b11;
      msg0[43:42] = 2'b00;
      msg0[59:44] = msg_tag;
      msg0[105:60] = msg_addr[51:6];
      msg0[106] = msg_poison;
      msg0[108:107] = 2'b00;
      msg0[112:109] = 4'b0000;
    end else if (is_drs) begin
      msg0[32] = 1'b1;
      msg0[35:33] = msg_opcode[2:0];
      msg0[37:36] = 2'b11;
      msg0[39:38] = 2'b00;
      msg0[55:40] = msg_tag;
      msg0[56] = msg_poison;
      msg0[60:57] = 4'b0000;
      msg0[62:61] = 2'b00;
    end else if (is_ndr) begin
      msg1[72] = 1'b1;
      msg1[75:73] = msg_opcode[2:0];
      msg1[77:76] = 2'b11;
      msg1[79:78] = 2'b00;
      msg1[95:80] = msg_tag;
      msg1[99:96] = 4'b0000;
      msg1[101:100] = 2'b00;
    end

    slot0 = hdr | msg0 | msg1;
    slot1 = 128'h0;
    slot2 = 128'h0;
    slot3 = 128'h0;
    crc_val = 16'h0000;

    if (rem > 0) begin
      if (rem > 4) begin
        slot0 = chunk_list[0];
        slot1 = chunk_list[1];
        slot2 = chunk_list[2];
        slot3 = chunk_list[3];
        for (i = 0; i < MAX_CHUNKS - 4; i++) chunk_list[i] = chunk_list[i+4];
        rem_next = rem - 4;
        flit_is_alldata_next = 1'b1;
        flit_is_control_next = 1'b0;
        crd_taken_next = 1'b0;
      end else begin
        slot0 = 128'h0;
        slot0[0] = 1'b0;
        slot0[1] = 1'b0;
        slot0[2] = 1'b0;
        slot0[3] = 1'b0;
        slot0[4] = 1'b0;
        if (DIRECTION == 0) slot0[7:5] = SLOT_H5;
        else                slot0[7:5] = SLOT_H3;
        slot0[10:8] = SLOT_G0;
        slot0[13:11] = (rem >= 2) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
        slot0[16:14] = (rem == 3) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
        slot0[19:17] = 3'b0;
        slot0[23:20] = crd_rsp_field;
        slot0[27:24] = crd_req_field;
        slot0[31:28] = crd_data_field;
        slot1 = chunk_list[0];
        slot2 = (rem >= 2) ? chunk_list[1] : 128'h0;
        slot3 = (rem == 3) ? chunk_list[2] : 128'h0;
        rem_next = 0;
        flit_is_alldata_next = 1'b0;
        flit_is_control_next = 1'b0;
        crd_taken_next = 1'b1;
      end
    end else if (llcrd_eff) begin
      slot0 = 128'h0;
      slot0[0] = 1'b1;
      slot0[1] = 1'b0;
      slot0[2] = 1'b0;
      slot0[4:3] = 2'b00;
      slot0[7:5] = 3'b000;
      slot0[15:8] = 8'h00;
      slot0[19:16] = 4'h0;
      slot0[23:20] = crd_rsp_field;
      slot0[27:24] = crd_req_field;
      slot0[31:28] = crd_data_field;
      slot0[35:32] = 4'b0000;
      slot0[39:36] = 4'b0000;
      slot0[63:40] = 24'h0;
      slot1 = 128'h0;
      slot2 = 128'h0;
      slot3 = 128'h0;
      rem_next = 0;
      flit_is_alldata_next = 1'b0;
      flit_is_control_next = 1'b1;
      crd_taken_next = 1'b1;
    end else if (msg_valid) begin
      if (n_chunks > 3) begin
        slot1 = chunk_list[0];
        slot2 = chunk_list[1];
        slot3 = chunk_list[2];
        for (i = 0; i < MAX_CHUNKS - 3; i++) chunk_list[i] = chunk_list[i+3];
        rem_next = n_chunks - 3;
      end else if (n_chunks > 0) begin
        slot1 = chunk_list[0];
        slot2 = (n_chunks >= 2) ? chunk_list[1] : 128'h0;
        slot3 = (n_chunks == 3) ? chunk_list[2] : 128'h0;
        rem_next = 0;
      end else begin
        rem_next = 0;
      end
      flit_is_alldata_next = 1'b0;
      flit_is_control_next = 1'b0;
      crd_taken_next = 1'b1;
    end else begin
      rem_next = 0;
      flit_is_alldata_next = 1'b0;
      flit_is_control_next = 1'b0;
      crd_taken_next = 1'b0;
    end

    flit_next = {crc_val, slot3, slot2, slot1, slot0};
    flit_valid_next = (rem > 0) || llcrd_eff || msg_valid;
    lat_next = llcrd_eff;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_out        <= 528'h0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      crd_taken       <= 1'b0;
      rem             <= 4'd0;
      lat             <= 1'b0;
    end else begin
      if (slot_free) begin
        flit_valid      <= flit_valid_next;
        flit_out        <= flit_next;
        flit_is_control <= flit_is_control_next;
        flit_is_alldata <= flit_is_alldata_next;
        crd_taken       <= crd_taken_next;
        rem             <= rem_next;
        lat             <= lat_next;
      end else begin
        lat <= lat_next;
      end
    end
  end

endmodule
