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

  localparam logic [2:0] FMT_H0 = 3'b000;
  localparam logic [2:0] FMT_H3 = 3'b011;
  localparam logic [2:0] FMT_H4 = 3'b100;
  localparam logic [2:0] FMT_H5 = 3'b101;
  localparam logic [2:0] FMT_G0 = 3'b000;
  localparam logic [2:0] FMT_G3 = 3'b011;
  localparam logic [2:0] FMT_G4 = 3'b100;
  localparam logic [2:0] FMT_G5 = 3'b101;

  localparam logic [3:0] OP_M2S_MEMRD     = 4'b0001;
  localparam logic [3:0] OP_M2S_MEMRDDATA = 4'b0010;
  localparam logic [3:0] OP_M2S_MEMWR     = 4'b0001;
  localparam logic [3:0] OP_M2S_MEMWRPTL  = 4'b0010;
  localparam logic [2:0] OP_S2M_CMP       = 3'b000;
  localparam logic [2:0] OP_S2M_MEMDATA   = 3'b000;

  logic slot_free;
  logic lat;
  logic llcrd_eff;
  logic [3:0] rem;
  logic [3:0] n_chunks;
  logic [127:0] chunk_buf_reg [0:MAX_CHUNKS-1];
  logic [3:0] n_chunks_reg;
  logic [127:0] slot0_msg;
  logic [2:0] slot0_fmt;
  logic sz_bit, be_bit;
  logic [2:0] slot1_fmt, slot2_fmt, slot3_fmt;
  logic [127:0] slot1_data, slot2_data, slot3_data;
  logic [31:0] hdr;
  logic [527:0] flit_out_next;
  logic flit_valid_next, flit_is_control_next, flit_is_alldata_next;
  logic crd_taken_comb;
  logic lat_next;
  logic load_new_msg;
  logic [31:0] rollover_hdr;
  logic [3:0] rem_next;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = lat || force_llcrd;
  assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;
  assign load_new_msg = slot_free && msg_valid && (rem == 0) && !llcrd_eff;
  assign crd_taken = crd_taken_comb;

  function automatic logic [3:0] enc_credit(input logic [7:0] n);
    logic [2:0] e;
    if (n == 0)        e = 3'b000;
    else if (n <= 1)   e = 3'b001;
    else if (n <= 2)   e = 3'b010;
    else if (n <= 4)   e = 3'b011;
    else if (n <= 8)   e = 3'b100;
    else if (n <= 16)  e = 3'b101;
    else if (n <= 32)  e = 3'b110;
    else               e = 3'b111;
    return {1'b1, e};
  endfunction

  function automatic logic [7:0] dec_credit(input logic [3:0] f);
    if (f[3] != 1'b1) return 8'd0;
    case (f[2:0])
      3'b000: return 8'd0;
      3'b001: return 8'd1;
      3'b010: return 8'd2;
      3'b011: return 8'd4;
      3'b100: return 8'd8;
      3'b101: return 8'd16;
      3'b110: return 8'd32;
      3'b111: return 8'd64;
    endcase
  endfunction

  always_comb begin
    logic [127:0] chunk_buf_comb [0:MAX_CHUNKS-1];
    n_chunks = 4'd0;
    for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf_comb[i] = 128'h0;
    slot0_msg = 128'h0;
    slot0_fmt = FMT_H0;
    sz_bit = 1'b0;
    be_bit = 1'b0;
    if (DIRECTION == 0) begin
      slot1_fmt = FMT_G4; slot2_fmt = FMT_G4; slot3_fmt = FMT_G4;
    end else begin
      slot1_fmt = FMT_G5; slot2_fmt = FMT_G5; slot3_fmt = FMT_G5;
    end
    slot1_data = 128'h0; slot2_data = 128'h0; slot3_data = 128'h0;

    if (chunks_ovr_en) begin
      n_chunks = chunks_ovr;
      for (int i = 0; i < MAX_CHUNKS; i++)
        if (i < chunks_ovr) chunk_buf_comb[i] = msg_data[128*i +: 128];
    end else begin
      if (DIRECTION == 0) begin
        if (msg_kind == 1'b0) begin
          n_chunks = 4'd0;
        end else begin
          if (msg_opcode == OP_M2S_MEMWR) begin
            n_chunks = 4'd4;
            for (int i = 0; i < 4; i++) chunk_buf_comb[i] = msg_data[128*i +: 128];
          end else if (msg_opcode == OP_M2S_MEMWRPTL) begin
            n_chunks = 4'd5;
            for (int i = 0; i < 4; i++) chunk_buf_comb[i] = msg_data[128*i +: 128];
            chunk_buf_comb[4] = {64'h0, msg_byte_en};
          end
        end
      end else begin
        if (msg_kind == 1'b1) begin
          n_chunks = 4'd4;
          for (int i = 0; i < 4; i++) chunk_buf_comb[i] = msg_data[128*i +: 128];
        end else begin
          n_chunks = 4'd0;
        end
      end
    end

    if (DIRECTION == 0) begin
      if (msg_kind == 1'b0) begin
        slot0_fmt = FMT_H5;
        slot0_msg[32] = 1'b1;
        slot0_msg[36:33] = msg_opcode;
        slot0_msg[39:37] = 3'b000;
        slot0_msg[41:40] = 2'b11;
        slot0_msg[43:42] = 2'b00;
        slot0_msg[59:44] = msg_tag;
        slot0_msg[106:60] = msg_addr[51:5];
        slot0_msg[108:107] = 2'b00;
        slot0_msg[112:109] = 4'b0000;
      end else begin
        slot0_fmt = FMT_H4;
        slot0_msg[32] = 1'b1;
        slot0_msg[36:33] = msg_opcode;
        slot0_msg[39:37] = 3'b000;
        slot0_msg[41:40] = 2'b11;
        slot0_msg[43:42] = 2'b00;
        slot0_msg[59:44] = msg_tag;
        slot0_msg[105:60] = msg_addr[51:6];
        slot0_msg[106] = msg_poison;
        slot0_msg[108:107] = 2'b00;
        slot0_msg[112:109] = 4'b0000;
        sz_bit = 1'b1;
        if (msg_opcode == OP_M2S_MEMWRPTL) be_bit = 1'b1;
      end
    end else begin
      if (msg_kind == 1'b1) begin
        slot0_fmt = FMT_H3;
        slot0_msg[32] = 1'b1;
        slot0_msg[35:33] = msg_opcode[2:0];
        slot0_msg[37:36] = 2'b11;
        slot0_msg[39:38] = 2'b00;
        slot0_msg[55:40] = msg_tag;
        slot0_msg[56] = msg_poison;
        slot0_msg[60:57] = 4'b0000;
        slot0_msg[62:61] = 2'b00;
        sz_bit = 1'b1;
      end else begin
        slot0_fmt = FMT_H3;
        slot0_msg[72] = 1'b1;
        slot0_msg[75:73] = msg_opcode[2:0];
        slot0_msg[77:76] = 2'b11;
        slot0_msg[79:78] = 2'b00;
        slot0_msg[95:80] = msg_tag;
        slot0_msg[99:96] = 4'b0000;
        slot0_msg[101:100] = 2'b00;
      end
    end

    if (n_chunks > 0) begin
      slot1_data = chunk_buf_comb[0];
      slot1_fmt = FMT_G0;
      if (n_chunks > 1) begin
        slot2_data = chunk_buf_comb[1];
        slot2_fmt = FMT_G0;
        if (n_chunks > 2) begin
          slot3_data = chunk_buf_comb[2];
          slot3_fmt = FMT_G0;
        end
      end
    end
  end

  always_comb begin
    hdr = 32'h0;
    hdr[0] = 1'b0;
    hdr[1] = 1'b0;
    hdr[2] = 1'b0;
    hdr[3] = be_bit;
    hdr[4] = sz_bit;
    hdr[7:5] = slot0_fmt;
    hdr[10:8] = slot1_fmt;
    hdr[13:11] = slot2_fmt;
    hdr[16:14] = slot3_fmt;
    hdr[19:17] = 3'b000;
    if (DIRECTION == 0) begin
      hdr[23:20] = crd_rsp_field;
      hdr[27:24] = 4'b0000;
      hdr[31:28] = crd_data_field;
    end else begin
      hdr[23:20] = 4'b0000;
      hdr[27:24] = crd_req_field;
      hdr[31:28] = crd_data_field;
    end
  end

  always_comb begin
    // Defaults: hold current values
    flit_valid_next = flit_valid;
    flit_out_next = flit_out;
    flit_is_control_next = flit_is_control;
    flit_is_alldata_next = flit_is_alldata;
    crd_taken_comb = 1'b0;
    rem_next = rem;
    lat_next = lat;

    if (slot_free) begin
      if (rem > 0) begin
        if (rem > 3) begin
          // all-data flit
          flit_out_next[127:0]   = chunk_buf_reg[n_chunks_reg - rem];
          flit_out_next[255:128] = chunk_buf_reg[n_chunks_reg - rem + 1];
          flit_out_next[383:256] = chunk_buf_reg[n_chunks_reg - rem + 2];
          flit_out_next[511:384] = chunk_buf_reg[n_chunks_reg - rem + 3];
          flit_out_next[527:512] = 16'h0000;
          flit_valid_next = 1'b1;
          flit_is_alldata_next = 1'b1;
          flit_is_control_next = 1'b0;
          rem_next = rem - 4;
        end else begin
          // protocol rollover flit
          rollover_hdr = 32'h0;
          rollover_hdr[0] = 1'b0;
          rollover_hdr[1] = 1'b0;
          rollover_hdr[2] = 1'b0;
          rollover_hdr[3] = 1'b0;
          rollover_hdr[4] = 1'b0;
          rollover_hdr[7:5] = (DIRECTION == 0) ? FMT_H5 : FMT_H3;
          rollover_hdr[10:8]  = (rem >= 1) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          rollover_hdr[13:11] = (rem >= 2) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          rollover_hdr[16:14] = (rem >= 3) ? FMT_G0 : ((DIRECTION == 0) ? FMT_G4 : FMT_G5);
          rollover_hdr[19:17] = 3'b000;
          if (DIRECTION == 0) begin
            rollover_hdr[23:20] = crd_rsp_field;
            rollover_hdr[27:24] = 4'b0000;
            rollover_hdr[31:28] = crd_data_field;
          end else begin
            rollover_hdr[23:20] = 4'b0000;
            rollover_hdr[27:24] = crd_req_field;
            rollover_hdr[31:28] = crd_data_field;
          end
          flit_out_next[127:0] = {96'h0, rollover_hdr};
          if (rem >= 1) begin
            flit_out_next[255:128] = chunk_buf_reg[n_chunks_reg - rem];
          end else begin
            flit_out_next[255:128] = 128'h0;
          end
          if (rem >= 2) begin
            flit_out_next[383:256] = chunk_buf_reg[n_chunks_reg - rem + 1];
          end else begin
            flit_out_next[383:256] = 128'h0;
          end
          if (rem >= 3) begin
            flit_out_next[511:384] = chunk_buf_reg[n_chunks_reg - rem + 2];
          end else begin
            flit_out_next[511:384] = 128'h0;
          end
          flit_out_next[527:512] = 16'h0000;
          flit_valid_next = 1'b1;
          flit_is_alldata_next = 1'b0;
          flit_is_control_next = 1'b0;
          crd_taken_comb = 1'b1;
          rem_next = 0;
        end
        lat_next = llcrd_eff;
      end else if (llcrd_eff) begin
        // LLCRD flit
        logic [127:0] slot0_llcrd;
        slot0_llcrd = 128'h0;
        slot0_llcrd[0] = 1'b1;
        slot0_llcrd[7:5] = 3'b000;
        slot0_llcrd[35:32] = 4'b0000;
        slot0_llcrd[39:36] = 4'b0000;
        if (DIRECTION == 0) begin
          slot0_llcrd[23:20] = crd_rsp_field;
          slot0_llcrd[27:24] = 4'b0000;
          slot0_llcrd[31:28] = crd_data_field;
        end else begin
          slot0_llcrd[23:20] = 4'b0000;
          slot0_llcrd[27:24] = crd_req_field;
          slot0_llcrd[31:28] = crd_data_field;
        end
        flit_out_next[127:0] = slot0_llcrd;
        flit_out_next[527:128] = 399'h0;
        flit_valid_next = 1'b1;
        flit_is_control_next = 1'b1;
        flit_is_alldata_next = 1'b0;
        crd_taken_comb = 1'b1;
        lat_next = 1'b0;
      end else if (msg_valid) begin
        // New message first flit
        flit_out_next[127:0] = {slot0_msg[127:32], hdr};
        flit_out_next[255:128] = slot1_data;
        flit_out_next[383:256] = slot2_data;
        flit_out_next[511:384] = slot3_data;
        flit_out_next[527:512] = 16'h0000;
        flit_valid_next = 1'b1;
        flit_is_control_next = 1'b0;
        flit_is_alldata_next = 1'b0;
        crd_taken_comb = 1'b1;
        if (n_chunks > 3) rem_next = n_chunks - 3;
        else rem_next = 0;
        lat_next = llcrd_eff;
      end else begin
        // No flit to send
        flit_valid_next = 1'b0;
        flit_is_control_next = 1'b0;
        flit_is_alldata_next = 1'b0;
        lat_next = llcrd_eff;
      end
    end else begin
      // No slot free, hold current flit, but latch llcrd
      lat_next = llcrd_eff;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      flit_valid <= 1'b0;
      flit_out <= 528'h0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      rem <= 4'd0;
      lat <= 1'b0;
      n_chunks_reg <= 4'd0;
      for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf_reg[i] <= 128'h0;
    end else begin
      flit_valid <= flit_valid_next;
      flit_out <= flit_out_next;
      flit_is_control <= flit_is_control_next;
      flit_is_alldata <= flit_is_alldata_next;
      rem <= rem_next;
      lat <= lat_next;
      if (load_new_msg) begin
        n_chunks_reg <= (chunks_ovr_en) ? chunks_ovr : 
                        (DIRECTION == 0) ? 
                          (msg_kind == 1'b0 ? 4'd0 : 
                           (msg_opcode == OP_M2S_MEMWR ? 4'd4 : 
                            (msg_opcode == OP_M2S_MEMWRPTL ? 4'd5 : 4'd0))) :
                          (msg_kind == 1'b1 ? 4'd4 : 4'd0);
        if (chunks_ovr_en) begin
          for (int i = 0; i < MAX_CHUNKS; i++)
            if (i < chunks_ovr) chunk_buf_reg[i] <= msg_data[128*i +: 128];
            else chunk_buf_reg[i] <= 128'h0;
        end else if (DIRECTION == 0) begin
          if (msg_kind == 1'b1) begin
            if (msg_opcode == OP_M2S_MEMWR) begin
              for (int i = 0; i < 4; i++) chunk_buf_reg[i] <= msg_data[128*i +: 128];
              chunk_buf_reg[4] <= 128'h0;
            end else if (msg_opcode == OP_M2S_MEMWRPTL) begin
              for (int i = 0; i < 4; i++) chunk_buf_reg[i] <= msg_data[128*i +: 128];
              chunk_buf_reg[4] <= {64'h0, msg_byte_en};
            end else begin
              for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf_reg[i] <= 128'h0;
            end
          end else begin
            for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf_reg[i] <= 128'h0;
          end
        end else begin
          if (msg_kind == 1'b1) begin
            for (int i = 0; i < 4; i++) chunk_buf_reg[i] <= msg_data[128*i +: 128];
            for (int i = 4; i < MAX_CHUNKS; i++) chunk_buf_reg[i] <= 128'h0;
          end else begin
            for (int i = 0; i < MAX_CHUNKS; i++) chunk_buf_reg[i] <= 128'h0;
          end
        end
      end
    end
  end

endmodule
