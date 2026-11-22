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

  logic [3:0] buf_cnt;
  logic       lat;
  logic [127:0] chunk_buf [0:MAX_CHUNKS-1];

  logic       slot_free;
  logic       llcrd_eff;
  logic [527:0] flit_next;
  logic         flit_valid_next;
  logic         flit_is_control_next;
  logic         flit_is_alldata_next;
  logic [3:0]   buf_cnt_next;
  logic         lat_next;
  logic [127:0] chunk_buf_next [0:MAX_CHUNKS-1];
  logic         build_header;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = lat || force_llcrd;
  assign msg_ready = rst_n && slot_free && (buf_cnt == 0) && !llcrd_eff;

  always_comb begin
    logic         is_req, is_rwd, is_ndr, is_drs;
    logic         is_memwr, is_memwrptl;
    logic [3:0]   temp_cnt;
    logic [127:0] temp_chunks [0:MAX_CHUNKS-1];
    logic         sz_hdr, be_hdr;
    logic [2:0]   slot0_fmt;
    logic [3:0]   chunks_this_flit;
    int i;

    // Default assignments for reset guard
    flit_valid_next      = 1'b0;
    flit_is_control_next = 1'b0;
    flit_is_alldata_next = 1'b0;
    build_header         = 1'b0;
    buf_cnt_next         = buf_cnt;
    lat_next             = llcrd_eff;
    for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = chunk_buf[i];
    flit_next = 528'h0;

    if (!rst_n) begin
      // During reset, force all next-state to reset values and build_header=0
      flit_valid_next      = 1'b0;
      flit_is_control_next = 1'b0;
      flit_is_alldata_next = 1'b0;
      build_header         = 1'b0;
      buf_cnt_next         = 4'd0;
      lat_next             = 1'b0;
      for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
      flit_next = 528'h0;
    end else if (slot_free) begin
      is_req      = (DIRECTION == 0) && (msg_kind == 0);
      is_rwd      = (DIRECTION == 0) && (msg_kind == 1);
      is_ndr      = (DIRECTION == 1) && (msg_kind == 0);
      is_drs      = (DIRECTION == 1) && (msg_kind == 1);
      is_memwr    = is_rwd && (msg_opcode == OP_MEM_WR);
      is_memwrptl = is_rwd && (msg_opcode == OP_MEM_WR_PTL);

      if (chunks_ovr_en) begin
        temp_cnt = chunks_ovr;
        for (i = 0; i < MAX_CHUNKS; i++) begin
          if (i < chunks_ovr) temp_chunks[i] = msg_data[128*i +: 128];
          else                temp_chunks[i] = 128'h0;
        end
      end else begin
        if (is_req || is_ndr) begin
          temp_cnt = 0;
        end else if (is_drs || is_memwr) begin
          temp_cnt = 4;
          for (i = 0; i < 4; i++) temp_chunks[i] = msg_data[128*i +: 128];
        end else if (is_memwrptl) begin
          temp_cnt = 5;
          for (i = 0; i < 4; i++) temp_chunks[i] = msg_data[128*i +: 128];
          temp_chunks[4] = {64'h0, msg_byte_en};
        end else begin
          temp_cnt = 0;
        end
      end

      sz_hdr = (is_rwd || is_drs);
      be_hdr = is_memwrptl;

      if (DIRECTION == 0) begin
        slot0_fmt = is_rwd ? SLOT_H4 : SLOT_H5;
      end else begin
        slot0_fmt = SLOT_H3;
      end

      if (buf_cnt > 0) begin
        if (buf_cnt > 3) begin
          flit_next[127:0]   = chunk_buf[0];
          flit_next[255:128] = chunk_buf[1];
          flit_next[383:256] = chunk_buf[2];
          flit_next[511:384] = chunk_buf[3];
          for (i = 0; i < MAX_CHUNKS-4; i++) chunk_buf_next[i] = chunk_buf[i+4];
          for (i = MAX_CHUNKS-4; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
          buf_cnt_next = buf_cnt - 4;
          flit_is_alldata_next = 1'b1;
          flit_valid_next = 1'b1;
          build_header = 1'b0;
        end else begin
          logic [127:0] slot0, slot1, slot2, slot3;
          slot0 = 128'h0;
          slot0[0] = 1'b0;
          slot0[1] = 1'b0;
          slot0[2] = 1'b0;
          slot0[3] = 1'b0;
          slot0[4] = 1'b0;
          slot0[7:5] = (DIRECTION == 0) ? SLOT_H5 : SLOT_H3;
          slot0[10:8]  = (buf_cnt >= 1) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
          slot0[13:11] = (buf_cnt >= 2) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
          slot0[16:14] = (buf_cnt == 3) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
          slot0[19:17] = 3'b0;
          slot0[23:20] = crd_rsp_field;
          slot0[27:24] = crd_req_field;
          slot0[31:28] = crd_data_field;
          slot1 = (buf_cnt >= 1) ? chunk_buf[0] : 128'h0;
          slot2 = (buf_cnt >= 2) ? chunk_buf[1] : 128'h0;
          slot3 = (buf_cnt == 3) ? chunk_buf[2] : 128'h0;
          flit_next = {16'h0000, slot3, slot2, slot1, slot0};
          for (i = 0; i < MAX_CHUNKS-buf_cnt; i++) chunk_buf_next[i] = chunk_buf[i+buf_cnt];
          for (i = MAX_CHUNKS-buf_cnt; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
          buf_cnt_next = 0;
          flit_is_alldata_next = 1'b0;
          flit_is_control_next = 1'b0;
          flit_valid_next = 1'b1;
          build_header = 1'b1;
        end
      end else if (llcrd_eff) begin
        logic [127:0] slot0;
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
        flit_next = {16'h0000, 128'h0, 128'h0, 128'h0, slot0};
        buf_cnt_next = 0;
        for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
        flit_is_alldata_next = 1'b0;
        flit_is_control_next = 1'b1;
        flit_valid_next = 1'b1;
        build_header = 1'b1;
        lat_next = 1'b0;
      end else if (msg_valid) begin
        logic [127:0] slot0, slot1, slot2, slot3;
        logic [127:0] hdr, msg0, msg1;
        chunks_this_flit = (temp_cnt > 3) ? 3 : temp_cnt;

        hdr = 128'h0;
        hdr[0] = 1'b0;
        hdr[1] = 1'b0;
        hdr[2] = 1'b0;
        hdr[3] = be_hdr;
        hdr[4] = sz_hdr;
        hdr[7:5] = slot0_fmt;
        hdr[10:8]  = (chunks_this_flit >= 1) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
        hdr[13:11] = (chunks_this_flit >= 2) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
        hdr[16:14] = (chunks_this_flit == 3) ? SLOT_G0 : (DIRECTION==0 ? SLOT_G4 : SLOT_G5);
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
        slot1 = (chunks_this_flit >= 1) ? temp_chunks[0] : 128'h0;
        slot2 = (chunks_this_flit >= 2) ? temp_chunks[1] : 128'h0;
        slot3 = (chunks_this_flit == 3) ? temp_chunks[2] : 128'h0;
        flit_next = {16'h0000, slot3, slot2, slot1, slot0};

        if (temp_cnt > 3) begin
          for (i = 0; i < MAX_CHUNKS-3; i++) chunk_buf_next[i] = temp_chunks[i+3];
          for (i = MAX_CHUNKS-3; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
          buf_cnt_next = temp_cnt - 3;
        end else begin
          for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
          buf_cnt_next = 0;
        end
        flit_is_alldata_next = 1'b0;
        flit_is_control_next = 1'b0;
        flit_valid_next = 1'b1;
        build_header = 1'b1;
      end else begin
        flit_valid_next = 1'b0;
        buf_cnt_next = 0;
        for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = 128'h0;
        build_header = 1'b0;
      end
    end else begin
      flit_next = flit_out;
      flit_valid_next = flit_valid;
      flit_is_control_next = flit_is_control;
      flit_is_alldata_next = flit_is_alldata;
      buf_cnt_next = buf_cnt;
      for (i = 0; i < MAX_CHUNKS; i++) chunk_buf_next[i] = chunk_buf[i];
      build_header = 1'b0;
      lat_next = llcrd_eff;
    end
  end

  assign crd_taken = slot_free && build_header;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid      <= 1'b0;
      flit_out        <= 528'h0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      buf_cnt         <= 4'd0;
      lat             <= 1'b0;
      for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf[i] <= 128'h0;
    end else begin
      if (slot_free) begin
        flit_valid      <= flit_valid_next;
        flit_out        <= flit_next;
        flit_is_control <= flit_is_control_next;
        flit_is_alldata <= flit_is_alldata_next;
        buf_cnt         <= buf_cnt_next;
        lat             <= lat_next;
        for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf[i] <= chunk_buf_next[i];
      end else begin
        lat <= lat_next;
      end
    end
  end

endmodule
