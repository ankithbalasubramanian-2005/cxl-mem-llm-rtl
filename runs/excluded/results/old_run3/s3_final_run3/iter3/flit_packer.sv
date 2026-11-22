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

  localparam logic [2:0] FMT_H0 = 3'b000;
  localparam logic [2:0] FMT_H3 = 3'b011;
  localparam logic [2:0] FMT_H4 = 3'b100;
  localparam logic [2:0] FMT_H5 = 3'b101;
  localparam logic [2:0] FMT_G0 = 3'b000;
  localparam logic [2:0] FMT_G3 = 3'b011;
  localparam logic [2:0] FMT_G4 = 3'b100;
  localparam logic [2:0] FMT_G5 = 3'b101;

  typedef enum logic [1:0] {
    ST_IDLE,
    ST_ROLLOVER,
    ST_LLCRD
  } state_e;

  state_e state, nxt_state;

  logic [3:0] rem, nxt_rem;
  logic [127:0] chunk_buf [0:MAX_CHUNKS-1];
  logic [3:0] chunk_cnt;
  logic       llcrd_latch, nxt_llcrd_latch;

  logic slot_free;
  logic llcrd_eff;
  logic msg_ready_int;
  logic crd_taken_int;
  logic flit_valid_int;
  logic flit_is_control_int;
  logic flit_is_alldata_int;
  logic [FLIT_BITS-1:0] flit_out_int;

  assign slot_free = !flit_valid || flit_ready;
  assign llcrd_eff = llcrd_latch || force_llcrd;
  assign msg_ready_int = rst_n && slot_free && (rem == 0) && !llcrd_eff;

  function automatic logic [3:0] enc_credit(input int unsigned n);
    if (n == 0)        return 4'b0000;
    else if (n == 1)   return 4'b0001;
    else if (n == 2)   return 4'b0010;
    else if (n <= 4)   return 4'b0011;
    else if (n <= 8)   return 4'b0100;
    else if (n <= 16)  return 4'b0101;
    else if (n <= 32)  return 4'b0110;
    else               return 4'b0111;
  endfunction

  function automatic logic [127:0] build_slot0_header(
    input logic        is_control,
    input logic        sz,
    input logic        be,
    input logic [2:0]  s0,
    input logic [2:0]  s1,
    input logic [2:0]  s2,
    input logic [2:0]  s3,
    input logic [3:0]  reqcrd,
    input logic [3:0]  datacrd,
    input logic [3:0]  rspcrd
  );
    logic [127:0] h;
    h = '0;
    h[0]   = is_control;          // Type: 0=Protocol, 1=Control
    h[1]   = 1'b0;                // RV
    h[2]   = 1'b0;                // Ak
    h[3]   = be;                  // BE
    h[4]   = sz;                  // Sz
    h[7:5] = s0;                  // Slot0 format
    h[10:8]= s1;                  // Slot1 format
    h[13:11]= s2;                 // Slot2 format
    h[16:14]= s3;                 // Slot3 format
    h[19:17]= 3'b0;               // RSVD
    h[23:20]= rspcrd;             // RspCrd
    h[27:24]= reqcrd;             // ReqCrd
    h[31:28]= datacrd;            // DataCrd
    return h;
  endfunction

  function automatic logic [127:0] build_llcrd_slot0(
    input logic [3:0] reqcrd,
    input logic [3:0] datacrd,
    input logic [3:0] rspcrd
  );
    logic [127:0] h;
    h = '0;
    h[0]   = 1'b1;                // Type = Control
    h[1]   = 1'b0;                // RV
    h[2]   = 1'b0;                // Ak
    h[4:3] = 2'b0;                // RSVD
    h[7:5] = 3'b000;              // CTL_FMT
    h[15:8]= 8'b0;                // RSVD
    h[19:16]= 4'b0;               // RSVD
    h[23:20]= rspcrd;             // RspCrd
    h[27:24]= reqcrd;             // ReqCrd
    h[31:28]= datacrd;            // DataCrd
    h[35:32]= 4'b0000;            // LLCTRL = LLCRD
    h[39:36]= 4'b0000;            // SubType
    h[63:40]= 24'b0;              // RSVD
    h[127:64]= 64'b0;             // Payload
    return h;
  endfunction

  function automatic logic [127:0] build_m2s_req_slot0(
    input logic [3:0]  opcode,
    input logic [51:0] addr,
    input logic [15:0] tag
  );
    logic [127:0] s;
    s = '0;
    s[32]   = 1'b1;               // Valid
    s[36:33]= opcode;             // MemOpcode
    s[39:37]= 3'b000;             // SnpType
    s[41:40]= 2'b11;              // MetaField
    s[43:42]= 2'b00;              // MetaValue
    s[59:44]= tag;                // Tag
    s[106:60]= addr[51:5];        // Address[51:5]
    s[108:107]= 2'b0;             // TC
    s[112:109]= 4'b0;             // LD-ID
    s[118:113]= 6'b0;             // RSVD
    return s;
  endfunction

  function automatic logic [127:0] build_m2s_rwd_slot0(
    input logic [3:0]  opcode,
    input logic [51:0] addr,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
    s = '0;
    s[32]   = 1'b1;               // Valid
    s[36:33]= opcode;             // MemOpcode
    s[39:37]= 3'b000;             // SnpType
    s[41:40]= 2'b11;              // MetaField
    s[43:42]= 2'b00;              // MetaValue
    s[59:44]= tag;                // Tag
    s[105:60]= addr[51:6];        // Address[51:6]
    s[106]  = poison;             // Poison
    s[108:107]= 2'b0;             // TC
    s[112:109]= 4'b0;             // LD-ID
    s[118:113]= 6'b0;             // RSVD
    return s;
  endfunction

  function automatic logic [127:0] build_s2m_drs_slot0(
    input logic [2:0]  opcode,
    input logic [15:0] tag,
    input logic        poison
  );
    logic [127:0] s;
    s = '0;
    s[32]   = 1'b1;               // Valid
    s[35:33]= opcode;             // Opcode
    s[37:36]= 2'b11;              // MetaField
    s[39:38]= 2'b00;              // MetaValue
    s[55:40]= tag;                // Tag
    s[56]   = poison;             // Poison
    s[60:57]= 4'b0;               // LD-ID
    s[62:61]= 2'b00;              // DevLoad
    s[71:63]= 9'b0;               // RSVD
    return s;
  endfunction

  function automatic logic [127:0] build_s2m_ndr_slot0(
    input logic [2:0]  opcode,
    input logic [15:0] tag
  );
    logic [127:0] s;
    s = '0;
    s[72]   = 1'b1;               // Valid
    s[75:73]= opcode;             // Opcode
    s[77:76]= 2'b11;              // MetaField
    s[79:78]= 2'b00;              // MetaValue
    s[95:80]= tag;                // Tag
    s[99:96]= 4'b0;               // LD-ID
    s[101:100]= 2'b00;            // DevLoad
    return s;
  endfunction

  function automatic logic [127:0] build_be_chunk(input logic [63:0] be);
    logic [127:0] c;
    c = '0;
    c[63:0]   = be[31:0];
    c[127:64] = be[63:32];
    return c;
  endfunction

  always_comb begin
    nxt_state       = state;
    nxt_rem         = rem;
    nxt_llcrd_latch = llcrd_latch;
    flit_valid_int  = 1'b0;
    flit_is_control_int = 1'b0;
    flit_is_alldata_int = 1'b0;
    flit_out_int    = '0;
    crd_taken_int   = 1'b0;

    if (slot_free) begin
      if (rem > 0) begin
        nxt_state = ST_ROLLOVER;
        if (rem > 3) begin
          // All-data flit
          flit_is_alldata_int = 1'b1;
          flit_out_int[127:0]   = chunk_buf[chunk_cnt - rem];
          flit_out_int[255:128] = chunk_buf[chunk_cnt - rem + 1];
          flit_out_int[383:256] = chunk_buf[chunk_cnt - rem + 2];
          flit_out_int[511:384] = chunk_buf[chunk_cnt - rem + 3];
          flit_out_int[527:512] = 16'h0000;
          nxt_rem = rem - 4;
          flit_valid_int = 1'b1;
          // crd_taken_int = 0 for all-data flit
        end else begin
          // Rollover protocol flit (rem = 1,2,3)
          logic [127:0] hdr;
          logic [2:0] s0, s1, s2, s3;
          logic sz, be;
          logic empty_fmt, data_fmt;
          int chunks_in_this_flit = rem;

          if (DIRECTION == 0) begin
            s0 = FMT_H5;
            empty_fmt = FMT_G4;
            data_fmt  = FMT_G0;
          end else begin
            s0 = FMT_H3;
            empty_fmt = FMT_G5;
            data_fmt  = FMT_G0;
          end
          sz = 1'b0; be = 1'b0;

          s1 = (1 <= chunks_in_this_flit) ? data_fmt : empty_fmt;
          s2 = (2 <= chunks_in_this_flit) ? data_fmt : empty_fmt;
          s3 = (3 <= chunks_in_this_flit) ? data_fmt : empty_fmt;

          hdr = build_slot0_header(1'b0, sz, be, s0, s1, s2, s3,
                                   crd_req_field, crd_data_field, crd_rsp_field);
          flit_out_int[127:0] = hdr; // no message in slot0 (Valid=0)

          case (rem)
            3: begin
              flit_out_int[255:128] = chunk_buf[chunk_cnt - 3];
              flit_out_int[383:256] = chunk_buf[chunk_cnt - 2];
              flit_out_int[511:384] = chunk_buf[chunk_cnt - 1];
            end
            2: begin
              flit_out_int[255:128] = chunk_buf[chunk_cnt - 2];
              flit_out_int[383:256] = chunk_buf[chunk_cnt - 1];
              flit_out_int[511:384] = '0;
            end
            1: begin
              flit_out_int[255:128] = chunk_buf[chunk_cnt - 1];
              flit_out_int[383:256] = '0;
              flit_out_int[511:384] = '0;
            end
          endcase
          flit_out_int[527:512] = 16'h0000;
          nxt_rem = 0;
          crd_taken_int = 1'b1;
          flit_valid_int = 1'b1;
        end
        nxt_llcrd_latch = llcrd_eff;
      end else if (llcrd_eff) begin
        nxt_state = ST_LLCRD;
        flit_is_control_int = 1'b1;
        flit_out_int[127:0] = build_llcrd_slot0(crd_req_field, crd_data_field, crd_rsp_field);
        flit_out_int[511:128] = '0;
        flit_out_int[527:512] = 16'h0000;
        flit_valid_int = 1'b1;
        crd_taken_int = 1'b1;
        nxt_llcrd_latch = 1'b0;
      end else if (msg_valid) begin
        logic [127:0] hdr;
        logic [127:0] msg_slot0;
        logic [2:0] s0, s1, s2, s3;
        logic sz, be;
        logic empty_fmt, data_fmt;
        int unsigned n_chunks;
        logic [127:0] chunks [0:MAX_CHUNKS-1];
        int i;
        int chunks_in_this_flit;

        if (chunks_ovr_en) begin
          n_chunks = chunks_ovr;
          for (i = 0; i < MAX_CHUNKS; i++) begin
            chunks[i] = msg_data[128*i +: 128];
          end
        end else begin
          if (DIRECTION == 0) begin
            if (msg_kind == 1'b0) begin // Req
              n_chunks = 0;
            end else begin // RwD
              if (msg_opcode == 4'b0010) begin // MemWrPtl
                n_chunks = 5;
                chunks[0] = msg_data[127:0];
                chunks[1] = msg_data[255:128];
                chunks[2] = msg_data[383:256];
                chunks[3] = msg_data[511:384];
                chunks[4] = build_be_chunk(msg_byte_en);
              end else begin // MemWr
                n_chunks = 4;
                chunks[0] = msg_data[127:0];
                chunks[1] = msg_data[255:128];
                chunks[2] = msg_data[383:256];
                chunks[3] = msg_data[511:384];
              end
            end
          end else begin
            if (msg_kind == 1'b0) begin // NDR
              n_chunks = 0;
            end else begin // DRS
              n_chunks = 4;
              chunks[0] = msg_data[127:0];
              chunks[1] = msg_data[255:128];
              chunks[2] = msg_data[383:256];
              chunks[3] = msg_data[511:384];
            end
          end
        end

        chunk_cnt = n_chunks;
        for (i = 0; i < MAX_CHUNKS; i++) chunk_buf[i] = chunks[i];

        if (DIRECTION == 0) begin
          empty_fmt = FMT_G4;
          data_fmt  = FMT_G0;
          if (msg_kind == 1'b0) begin // Req
            s0 = FMT_H5;
            msg_slot0 = build_m2s_req_slot0(msg_opcode, msg_addr, msg_tag);
            sz = 1'b0; be = 1'b0;
          end else begin // RwD
            s0 = FMT_H4;
            msg_slot0 = build_m2s_rwd_slot0(msg_opcode, msg_addr, msg_tag, msg_poison);
            sz = 1'b1;
            be = (msg_opcode == 4'b0010) ? 1'b1 : 1'b0;
          end
        end else begin
          empty_fmt = FMT_G5;
          data_fmt  = FMT_G0;
          if (msg_kind == 1'b0) begin // NDR
            s0 = FMT_H3;
            msg_slot0 = build_s2m_ndr_slot0(msg_opcode[2:0], msg_tag);
            sz = 1'b0; be = 1'b0;
          end else begin // DRS
            s0 = FMT_H3;
            msg_slot0 = build_s2m_drs_slot0(msg_opcode[2:0], msg_tag, msg_poison);
            sz = 1'b1; be = 1'b0;
          end
        end

        chunks_in_this_flit = (n_chunks > 3) ? 3 : n_chunks;
        s1 = (1 <= chunks_in_this_flit) ? data_fmt : empty_fmt;
        s2 = (2 <= chunks_in_this_flit) ? data_fmt : empty_fmt;
        s3 = (3 <= chunks_in_this_flit) ? data_fmt : empty_fmt;

        hdr = build_slot0_header(1'b0, sz, be, s0, s1, s2, s3,
                                 crd_req_field, crd_data_field, crd_rsp_field);
        flit_out_int[127:0] = hdr | msg_slot0;

        if (n_chunks == 0) begin
          flit_out_int[511:128] = '0;
          flit_out_int[527:512] = 16'h0000;
          flit_valid_int = 1'b1;
          crd_taken_int = 1'b1;
          nxt_rem = 0;
          nxt_state = ST_IDLE;
          nxt_llcrd_latch = llcrd_eff;
        end else if (n_chunks <= 3) begin
          case (n_chunks)
            3: begin
              flit_out_int[255:128] = chunks[0];
              flit_out_int[383:256] = chunks[1];
              flit_out_int[511:384] = chunks[2];
            end
            2: begin
              flit_out_int[255:128] = chunks[0];
              flit_out_int[383:256] = chunks[1];
              flit_out_int[511:384] = '0;
            end
            1: begin
              flit_out_int[255:128] = chunks[0];
              flit_out_int[383:256] = '0;
              flit_out_int[511:384] = '0;
            end
          endcase
          flit_out_int[527:512] = 16'h0000;
          flit_valid_int = 1'b1;
          crd_taken_int = 1'b1;
          nxt_rem = 0;
          nxt_state = ST_IDLE;
          nxt_llcrd_latch = llcrd_eff;
        end else begin
          // n_chunks > 3: first flit has 3 chunks, rollover for the rest
          flit_out_int[255:128] = chunks[0];
          flit_out_int[383:256] = chunks[1];
          flit_out_int[511:384] = chunks[2];
          flit_out_int[527:512] = 16'h0000;
          flit_valid_int = 1'b1;
          crd_taken_int = 1'b1;
          nxt_rem = n_chunks - 3;
          nxt_state = ST_ROLLOVER;
          nxt_llcrd_latch = llcrd_eff;
        end
      end else begin
        nxt_state = ST_IDLE;
        nxt_rem = 0;
        nxt_llcrd_latch = llcrd_eff;
      end
    end else begin
      nxt_llcrd_latch = llcrd_eff;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state         <= ST_IDLE;
      rem           <= 4'd0;
      llcrd_latch   <= 1'b0;
      flit_valid    <= 1'b0;
      flit_is_control <= 1'b0;
      flit_is_alldata <= 1'b0;
      flit_out      <= '0;
    end else begin
      state         <= nxt_state;
      rem           <= nxt_rem;
      llcrd_latch   <= nxt_llcrd_latch;
      if (slot_free) begin
        flit_valid    <= flit_valid_int;
        flit_is_control <= flit_is_control_int;
        flit_is_alldata <= flit_is_alldata_int;
        flit_out      <= flit_out_int;
      end
    end
  end

  assign msg_ready = msg_ready_int;
  assign crd_taken = crd_taken_int;

endmodule
