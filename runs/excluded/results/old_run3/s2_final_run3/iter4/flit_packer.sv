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
  logic [127:0] chunk_reg [0:MAX_CHUNKS-1];
  logic [3:0]   chunk_cnt_reg;

  logic slot_free;
  logic llcrd_eff;
  logic take_msg;
  logic take_llcrd;
  logic take_roll;
  logic roll_is_alldata;

  logic is_rwd, is_wrptl, is_drs, is_req, is_ndr;
  logic hdr_sz, hdr_be;
  logic [3:0] chunk_cnt;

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
  end

  logic [95:0] slot0_msg_comb;
  always_comb begin
    slot0_msg_comb = '0;
    if (DIRECTION == 0) begin
      if (is_req) begin
        slot0_msg_comb[0]     = 1'b1;
        slot0_msg_comb[4:1]   = msg_opcode;
        slot0_msg_comb[7:5]   = 3'b000;
        slot0_msg_comb[9:8]   = 2'b11;
        slot0_msg_comb[11:10] = 2'b00;
        slot0_msg_comb[27:12] = msg_tag;
        slot0_msg_comb[74:28] = msg_addr[51:5];
        slot0_msg_comb[76:75] = 2'b00;
        slot0_msg_comb[80:77] = 4'b0000;
        slot0_msg_comb[86:81] = 6'b0;
      end else if (is_rwd) begin
        slot0_msg_comb[0]     = 1'b1;
        slot0_msg_comb[4:1]   = msg_opcode;
        slot0_msg_comb[7:5]   = 3'b000;
        slot0_msg_comb[9:8]   = 2'b11;
        slot0_msg_comb[11:10] = 2'b00;
        slot0_msg_comb[27:12] = msg_tag;
        slot0_msg_comb[73:28] = msg_addr[51:6];
        slot0_msg_comb[74]    = msg_poison;
        slot0_msg_comb[76:75] = 2'b00;
        slot0_msg_comb[80:77] = 4'b0000;
        slot0_msg_comb[86:81] = 6'b0;
      end
    end else begin
      if (is_drs) begin
        slot0_msg_comb[0]     = 1'b1;
        slot0_msg_comb[3:1]   = msg_opcode[2:0];
        slot0_msg_comb[5:4]   = 2'b11;
        slot0_msg_comb[7:6]   = 2'b00;
        slot0_msg_comb[23:8]  = msg_tag;
        slot0_msg_comb[24]    = msg_poison;
        slot0_msg_comb[28:25] = 4'b0000;
        slot0_msg_comb[30:29] = 2'b00;
        slot0_msg_comb[39:31] = 9'b0;
      end else if (is_ndr) begin
        slot0_msg_comb[40]    = 1'b1;
        slot0_msg_comb[43:41] = msg_opcode[2:0];
        slot0_msg_comb[45:44] = 2'b11;
        slot0_msg_comb[47:46] = 2'b00;
        slot0_msg_comb[63:48] = msg_tag;
        slot0_msg_comb[67:64] = 4'b0000;
        slot0_msg_comb[69:68] = 2'b00;
      end
    end
  end

  function automatic logic [31:0] build_hdr(input logic [2:0] slot0_fmt, input logic be, input logic sz,
                                            input logic [3:0] crd_req, input logic [3:0] crd_data, input logic [3:0] crd_rsp);
    logic [31:0] h;
    h[0]     = 1'b0;
    h[1]     = 1'b0;
    h[2]     = 1'b0;
    h[3]     = be;
    h[4]     = sz;
    h[7:5]   = slot0_fmt;
    h[10:8]  = 3'd0;
    h[13:11] = 3'd0;
    h[16:14] = 3'd0;
    h[19:17] = 3'd0;
    h[23:20] = crd_rsp;
    h[27:24] = crd_req;
    h[31:28] = crd_data;
    return h;
  endfunction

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
  logic [3:0]           slot0_fmt_msg;
  logic [3:0]           slot0_fmt_empty;

  always_comb begin
    slot0_fmt_msg  = (DIRECTION == 0) ? (is_rwd ? 3'd4 : 3'd5) : 3'd3;
    slot0_fmt_empty = (DIRECTION == 0) ? 3'd5 : 3'd3;

    next_flit       = '0;
    next_is_ctrl    = 1'b0;
    next_is_alldata = 1'b0;
    next_rem        = rem;
    next_lat        = lat;

    if (take_roll) begin
      if (roll_is_alldata) begin
        next_flit[127:0]   = chunk_reg[chunk_cnt_reg - rem];
        next_flit[255:128] = chunk_reg[chunk_cnt_reg - rem + 1];
        next_flit[383:256] = chunk_reg[chunk_cnt_reg - rem + 2];
        next_flit[511:384] = chunk_reg[chunk_cnt_reg - rem + 3];
        next_flit[527:512] = 16'h0000;
        next_is_alldata    = 1'b1;
        next_rem           = rem - 4;
        next_lat           = llcrd_eff;
      end else begin
        next_flit[31:0]    = build_hdr(slot0_fmt_empty, 1'b0, 1'b0, crd_req_field, crd_data_field, crd_rsp_field);
        next_flit[127:32]  = '0;
        if (rem >= 1) next_flit[255:128] = chunk_reg[chunk_cnt_reg - rem];
        if (rem >= 2) next_flit[383:256] = chunk_reg[chunk_cnt_reg - rem + 1];
        if (rem >= 3) next_flit[511:384] = chunk_reg[chunk_cnt_reg - rem + 2];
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
    end else if (take_msg) begin
      next_flit[31:0]      = build_hdr(slot0_fmt_msg, hdr_be, hdr_sz, crd_req_field, crd_data_field, crd_rsp_field);
      next_flit[127:32]    = slot0_msg_comb;
      if (chunk_cnt >= 1) next_flit[255:128] = chunk_reg[0];
      if (chunk_cnt >= 2) next_flit[383:256] = chunk_reg[1];
      if (chunk_cnt >= 3) next_flit[511:384] = chunk_reg[2];
      next_flit[527:512]   = 16'h0000;
      if (chunk_cnt > 3)   next_rem = chunk_cnt - 3;
      else                 next_rem = 0;
      next_lat             = llcrd_eff;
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
      for (int i = 0; i < MAX_CHUNKS; i++) chunk_reg[i] <= '0;
    end else if (slot_free) begin
      flit_valid       <= take_roll || take_llcrd || take_msg;
      flit_out         <= next_flit;
      flit_is_control  <= next_is_ctrl;
      flit_is_alldata  <= next_is_alldata;
      rem              <= next_rem;
      lat              <= next_lat;
      if (take_msg) begin
        chunk_cnt_reg <= chunk_cnt;
        for (int i = 0; i < MAX_CHUNKS; i++) chunk_reg[i] <= msg_data[128*i +: 128];
        if (is_wrptl && chunk_cnt == 5) chunk_reg[4] <= {64'b0, msg_byte_en};
      end
    end
  end

endmodule
