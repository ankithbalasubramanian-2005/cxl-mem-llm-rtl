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
  logic [127:0] chunk_list_reg [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt_reg;

  logic slot_free;
  logic llcrd_eff;
  logic take_msg;
  logic take_llcrd;
  logic take_roll;
  logic roll_is_alldata;

  assign slot_free   = !flit_valid || flit_ready;
  assign llcrd_eff   = lat || force_llcrd;
  assign msg_ready   = rst_n && slot_free && (rem == 0) && !llcrd_eff;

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
    logic is_rwd, is_wrptl, is_drs, is_req, is_ndr;
    logic hdr_sz, hdr_be;
    logic [3:0] slot0_fmt, slot1_fmt, slot2_fmt, slot3_fmt;
    logic [31:0] hdr_base;
    logic [95:0] slot0_msg;
    logic [3:0] chunk_cnt;
    logic [127:0] chunk_list [0:MAX_CHUNKS-1];

    next_flit       = '0;
    next_is_ctrl    = 1'b0;
    next_is_alldata = 1'b0;
    next_rem        = rem;
    next_lat        = lat;

    hdr_base = 32'b0;
    hdr_base[27:24] = crd_req_field;
    hdr_base[31:28] = crd_data_field;
    hdr_base[23:20] = crd_rsp_field;

    if (take_msg) begin
      is_rwd    = (DIRECTION == 0) &&  msg_kind;
      is_wrptl  = is_rwd && (msg_opcode == 4'h2);
      is_drs    = (DIRECTION == 1) &&  msg_kind;
      is_req    = (DIRECTION == 0) && !msg_kind;
      is_ndr    = (DIRECTION == 1) && !msg_kind;

      hdr_sz = is_rwd || is_drs;
      hdr_be = is_wrptl;

      hdr_base[3] = hdr_be;
      hdr_base[4] = hdr_sz;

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

      slot0_msg = '0;
      if (DIRECTION == 0) begin
        slot0_fmt = is_rwd ? 4'd4 : 4'd5;
        slot1_fmt = (chunk_cnt >= 1) ? 4'd0 : 4'd4;
        slot2_fmt = (chunk_cnt >= 2) ? 4'd0 : 4'd4;
        slot3_fmt = (chunk_cnt >= 3) ? 4'd0 : 4'd4;

        if (is_req) begin
          slot0_msg[0]      = 1'b1;
          slot0_msg[4:1]    = msg_opcode;
          slot0_msg[7:5]    = 3'b000;
          slot0_msg[9:8]    = 2'b11;
          slot0_msg[11:10]  = 2'b00;
          slot0_msg[27:12]  = msg_tag;
          slot0_msg[74:28]  = msg_addr[51:5];
          slot0_msg[76:75]  = 2'b00;
          slot0_msg[80:77]  = 4'b0000;
          slot0_msg[86:81]  = 6'b0;
        end else if (is_rwd) begin
          slot0_msg[0]      = 1'b1;
          slot0_msg[4:1]    = msg_opcode;
          slot0_msg[7:5]    = 3'b000;
          slot0_msg[9:8]    = 2'b11;
          slot0_msg[11:10]  = 2'b00;
          slot0_msg[27:12]  = msg_tag;
          slot0_msg[73:28]  = msg_addr[51:6];
          slot0_msg[74]     = msg_poison;
          slot0_msg[76:75]  = 2'b00;
          slot0_msg[80:77]  = 4'b0000;
          slot0_msg[86:81]  = 6'b0;
        end
      end else begin
        slot0_fmt = 4'd3;
        slot1_fmt = (chunk_cnt >= 1) ? 4'd0 : 4'd5;
        slot2_fmt = (chunk_cnt >= 2) ? 4'd0 : 4'd5;
        slot3_fmt = (chunk_cnt >= 3) ? 4'd0 : 4'd5;

        if (is_drs) begin
          slot0_msg[0]      = 1'b1;
          slot0_msg[3:1]    = msg_opcode[2:0];
          slot0_msg[5:4]    = 2'b11;
          slot0_msg[7:6]    = 2'b00;
          slot0_msg[23:8]   = msg_tag;
          slot0_msg[24]     = msg_poison;
          slot0_msg[28:25]  = 4'b0000;
          slot0_msg[30:29]  = 2'b00;
          slot0_msg[39:31]  = 9'b0;
        end else if (is_ndr) begin
          slot0_msg[40]     = 1'b1;
          slot0_msg[43:41]  = msg_opcode[2:0];
          slot0_msg[45:44]  = 2'b11;
          slot0_msg[47:46]  = 2'b00;
          slot0_msg[63:48]  = msg_tag;
          slot0_msg[67:64]  = 4'b0000;
          slot0_msg[69:68]  = 2'b00;
        end
      end

      hdr_base[7:5]   = slot0_fmt[2:0];
      hdr_base[10:8]  = slot1_fmt[2:0];
      hdr_base[13:11] = slot2_fmt[2:0];
      hdr_base[16:14] = slot3_fmt[2:0];

      next_flit[31:0]      = hdr_base;
      next_flit[127:32]    = slot0_msg;
      if (chunk_cnt >= 1) next_flit[255:128] = chunk_list[0];
      if (chunk_cnt >= 2) next_flit[383:256] = chunk_list[1];
      if (chunk_cnt >= 3) next_flit[511:384] = chunk_list[2];
      next_flit[527:512]   = 16'h0000;

      if (chunk_cnt > 3)   next_rem = chunk_cnt - 3;
      else                 next_rem = 0;
      next_lat             = llcrd_eff;

    end else if (take_roll) begin
      if (roll_is_alldata) begin
        next_flit[127:0]   = chunk_list_reg[chunk_cnt_reg - rem];
        next_flit[255:128] = chunk_list_reg[chunk_cnt_reg - rem + 1];
        next_flit[383:256] = chunk_list_reg[chunk_cnt_reg - rem + 2];
        next_flit[511:384] = chunk_list_reg[chunk_cnt_reg - rem + 3];
        next_flit[527:512] = 16'h0000;
        next_is_alldata    = 1'b1;
        next_rem           = rem - 4;
        next_lat           = llcrd_eff;
      end else begin
        logic [3:0] s0_fmt, s1_fmt, s2_fmt, s3_fmt;
        logic [31:0] roll_hdr;

        roll_hdr = 32'b0;
        roll_hdr[27:24] = crd_req_field;
        roll_hdr[31:28] = crd_data_field;
        roll_hdr[23:20] = crd_rsp_field;

        if (DIRECTION == 0) begin
          s0_fmt = 4'd5;
          s1_fmt = (rem >= 1) ? 4'd0 : 4'd4;
          s2_fmt = (rem >= 2) ? 4'd0 : 4'd4;
          s3_fmt = (rem >= 3) ? 4'd0 : 4'd4;
        end else begin
          s0_fmt = 4'd3;
          s1_fmt = (rem >= 1) ? 4'd0 : 4'd5;
          s2_fmt = (rem >= 2) ? 4'd0 : 4'd5;
          s3_fmt = (rem >= 3) ? 4'd0 : 4'd5;
        end

        roll_hdr[7:5]   = s0_fmt[2:0];
        roll_hdr[10:8]  = s1_fmt[2:0];
        roll_hdr[13:11] = s2_fmt[2:0];
        roll_hdr[16:14] = s3_fmt[2:0];

        next_flit[31:0]    = roll_hdr;
        next_flit[127:32]  = '0;
        next_flit[255:128] = '0;
        next_flit[383:256] = '0;
        next_flit[511:384] = '0;
        if (rem >= 1) next_flit[255:128] = chunk_list_reg[chunk_cnt_reg - rem];
        if (rem >= 2) next_flit[383:256] = chunk_list_reg[chunk_cnt_reg - rem + 1];
        if (rem >= 3) next_flit[511:384] = chunk_list_reg[chunk_cnt_reg - rem + 2];
        next_flit[527:512] = 16'h0000;
        next_rem           = 0;
        next_lat           = llcrd_eff;
      end

    end else if (take_llcrd) begin
      next_flit[0]         = 1'b1;
      next_flit[1]         = 1'b0;
      next_flit[2]         = 1'b0;
      next_flit[4:3]       = 2'b00;
      next_flit[7:5]       = 3'b000;
      next_flit[15:8]      = 8'h00;
      next_flit[19:16]     = 4'h0;
      next_flit[23:20]     = crd_rsp_field;
      next_flit[27:24]     = crd_req_field;
      next_flit[31:28]     = crd_data_field;
      next_flit[35:32]     = 4'b0000;
      next_flit[39:36]     = 4'b0000;
      next_flit[63:40]     = 24'h0;
      next_flit[127:64]    = 64'h0;
      next_flit[255:128]   = '0;
      next_flit[383:256]   = '0;
      next_flit[511:384]   = '0;
      next_flit[527:512]   = 16'h0000;
      next_is_ctrl         = 1'b1;
      next_lat             = 1'b0;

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
      chunk_cnt_reg    <= 4'd0;
      for (int i = 0; i < MAX_CHUNKS; i++) begin
        chunk_list_reg[i] <= '0;
      end
    end else begin
      lat <= next_lat;

      if (slot_free) begin
        flit_valid       <= take_roll || take_llcrd || take_msg;
        flit_out         <= next_flit;
        flit_is_control  <= next_is_ctrl;
        flit_is_alldata  <= next_is_alldata;
        rem              <= next_rem;

        if (take_msg) begin
          logic is_rwd, is_wrptl, is_drs;
          logic [3:0] chunk_cnt;
          is_rwd    = (DIRECTION == 0) &&  msg_kind;
          is_wrptl  = is_rwd && (msg_opcode == 4'h2);
          is_drs    = (DIRECTION == 1) &&  msg_kind;

          if (chunks_ovr_en) begin
            chunk_cnt = chunks_ovr;
          end else begin
            if (is_rwd)       chunk_cnt = is_wrptl ? 4'd5 : 4'd4;
            else if (is_drs)  chunk_cnt = 4'd4;
            else              chunk_cnt = 4'd0;
          end

          chunk_cnt_reg <= chunk_cnt;
          for (int i = 0; i < MAX_CHUNKS; i++) begin
            chunk_list_reg[i] <= msg_data[128*i +: 128];
          end
          if (is_wrptl && chunk_cnt == 5) begin
            chunk_list_reg[4] <= {64'b0, msg_byte_en};
          end
        end
      end
    end
  end

endmodule
