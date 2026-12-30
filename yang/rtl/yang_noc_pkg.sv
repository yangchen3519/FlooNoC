`default_nettype none
package yang_noc_pkg;
  // Client order for accounting: D0,I0,T0,D1,I1,T1. Node order: DI0,T0,DI1,T1.
  localparam logic [1:0] CID_PF = 2'd0, CID_D = 2'd1, CID_T = 2'd2, CID_I = 2'd3;
  localparam logic [1:0] RD = 2'd0, WR = 2'd1, PF = 2'd2, AT = 2'd3;
  localparam logic [1:0] DATA = 2'd0, ACK = 2'd1, AT_RSP = 2'd2;
  localparam logic [1:0] TMA_REDUCE = 2'd3;
  typedef logic [12:0] gid_t;
  typedef struct packed {
    logic [1:0] dst_id;         // consumed by the single 4x4 source-routed hop
    logic [2:0] src_id;         // global endpoint, not an AXI ID
    logic       last;
    logic [2:0] collective_op;
    gid_t       gid;
    logic [1:0] kind;
    logic [7:0] aux;
  } hdr_t;
  // The fabric keeps physical sector addresses all the way to the slice.
  // The padding keeps the existing 384-bit router link width.
  typedef struct packed {
    hdr_t         hdr;
    logic [15:0]  reserved;
    logic [34:0]  sector_addr;
    logic [1:0]   policy;
    logic [2:0]   evict;
    logic [31:0]  byte_mask;
    logic [2:0]   word_offset;
    logic [3:0]   atomic_op;
    logic         return_enable;
    logic [255:0] data;
  } req_t;
  typedef struct packed {
    hdr_t hdr;
    logic [255:0] data;
  } rsp_t;

  // L1D wire format. Only WR uses byte_mask. Only AT uses the next
  // three fields. Sector address is PA[39:5] for all four request kinds.
  typedef struct packed {
    logic [9:0]   tag;
    logic [1:0]   kind;
    logic [34:0]  sector_addr;
    logic [1:0]   policy;
    logic [2:0]   evict;
    logic [31:0]  byte_mask;
    logic [2:0]   word_offset;
    logic [3:0]   atomic_op;
    logic         return_enable;
    logic [255:0] data;
  } l1d_req_t;

  typedef struct packed {
    logic [9:0]   tag;
    logic [1:0]   kind;
    logic [2:0]   status;
    logic [2:0]   word_offset;
    logic         data_valid;
    logic         cas_success;
    logic         did_write;
    logic [255:0] data;
  } l1d_rsp_t;

  // Authorized instruction reads only. Keep the tag opaque through the NI.
  typedef struct packed {
    logic [9:0]   tag;
    logic [34:0]  sector_addr;  // PA[39:5]
  } l1i_req_t;
  typedef struct packed {
    logic [9:0]   tag;
    logic         error;
    logic [255:0] data;
  } l1i_rsp_t;

  // TMA has its own op namespace. Only the TMA bus shares bits 287:256
  // between a write mask and a vector reduction descriptor.
  typedef struct packed {
    logic        reserved;
    logic [2:0]  atomic_op;
    logic [3:0]  element_type;
    logic        noftz;
    logic        tensor;
    logic [3:0]  physical_type;
    logic        tf32;
    logic        ftz;
    logic [15:0] element_mask;
  } reduce_ctrl_t;
  typedef union packed {
    logic [31:0] byte_mask;
    reduce_ctrl_t reduce;
  } tma_control_t;
  typedef struct packed {
    logic [9:0]   tag;
    logic [1:0]   kind;
    logic [34:0]  sector_addr;
    logic [1:0]   policy;
    logic [2:0]   evict;
    tma_control_t control;
    logic [255:0] data;
  } tma_req_t;
  typedef struct packed {
    logic [9:0]   tag;
    logic         error;
    logic [255:0] data;
  } tma_rsp_t;

  function automatic logic [1:0] slice_id(input logic [34:0] sector_addr);
    slice_id[0] = ^(sector_addr[34:2] & 33'h000145111);
    slice_id[1] = ^(sector_addr[34:2] & 33'h0002228a2);
  endfunction

  function automatic logic [1:0] return_port(input gid_t gid);
    return {gid[12], gid[11:10] == CID_T};
  endfunction

  // LU and NA have no distinct two-bit encodings. Defaults are policy choices,
  // exposed on the top and never implemented by blindly truncating evict.
  function automatic logic [1:0] hint(input logic [2:0] evict,
                                      input logic [1:0] lu, input logic [1:0] na);
    case (evict)
      3'd0: return 2'b01;
      3'd1: return 2'b10;
      3'd2: return 2'b11;
      3'd3: return lu;
      3'd4: return 2'b00;
      3'd5: return na;
      default: return 2'b10;
    endcase
  endfunction

  function automatic hdr_t request_header(input logic sm, input logic [1:0] client,
      input logic [9:0] tag, input logic [1:0] kind, input logic [34:0] sector_addr);
    logic [1:0] dst;
    gid_t id;
    dst = slice_id(sector_addr);
    id = (kind == PF) ? {sm, CID_PF, client, 6'b0, dst} : {sm, client, tag};
    return {dst, 1'b0, sm, client == CID_T, 1'b1, 3'b000, id, kind, 8'b0};
  endfunction

  function automatic req_t pack_l1d_req(input l1d_req_t src, input logic sm);
    pack_l1d_req.hdr = request_header(sm, CID_D, src.tag, src.kind, src.sector_addr);
    pack_l1d_req.reserved = '0;
    pack_l1d_req.sector_addr = src.sector_addr;
    pack_l1d_req.policy = src.policy;
    pack_l1d_req.evict = src.evict;
    pack_l1d_req.byte_mask = src.byte_mask;
    pack_l1d_req.word_offset = src.word_offset;
    pack_l1d_req.atomic_op = src.atomic_op;
    pack_l1d_req.return_enable = src.return_enable;
    pack_l1d_req.data = src.data;
  endfunction

  function automatic req_t pack_l1i_req(input l1i_req_t src, input logic sm);
    pack_l1i_req = '0;
    pack_l1i_req.hdr = request_header(sm, CID_I, src.tag, RD, src.sector_addr);
    pack_l1i_req.sector_addr = src.sector_addr;
    pack_l1i_req.evict = 3'd1;
  endfunction

  function automatic req_t pack_tma_req(input tma_req_t src, input logic sm);
    pack_tma_req = '0;
    pack_tma_req.hdr = request_header(sm, CID_T, src.tag, src.kind, src.sector_addr);
    pack_tma_req.sector_addr = src.sector_addr;
    pack_tma_req.policy = src.policy;
    pack_tma_req.evict = src.evict;
    pack_tma_req.byte_mask = src.control.byte_mask;
    pack_tma_req.data = src.data;
  endfunction

  function automatic hdr_t response_header(input logic [1:0] slice_num,
      input gid_t gid, input logic [1:0] kind, input logic [7:0] aux);
    return {return_port(gid), 1'b1, slice_num, 1'b1, 3'b0, gid, kind, aux};
  endfunction

  function automatic l1d_rsp_t unpack_l1d_rsp(input rsp_t flit);
    unpack_l1d_rsp.tag = flit.hdr.gid[9:0];
    unpack_l1d_rsp.kind = flit.hdr.kind;
    unpack_l1d_rsp.status = flit.hdr.aux[7:5];
    unpack_l1d_rsp.word_offset = flit.hdr.aux[4:2];
    unpack_l1d_rsp.data_valid = flit.hdr.aux[1];
    unpack_l1d_rsp.cas_success = flit.hdr.aux[0];
    unpack_l1d_rsp.did_write = (flit.hdr.kind == AT_RSP) && flit.data[32];
    unpack_l1d_rsp.data = (flit.hdr.kind == AT_RSP) ? {224'b0,flit.data[31:0]} : flit.data;
  endfunction

  // Every completed read consumes a tag, including a failed read.
  function automatic l1i_rsp_t unpack_l1i_rsp(input rsp_t flit);
    unpack_l1i_rsp.tag = flit.hdr.gid[9:0];
    unpack_l1i_rsp.error = (flit.hdr.aux[7:5] != 3'd0) ||
                           (flit.hdr.kind != DATA) || !flit.hdr.aux[1];
    unpack_l1i_rsp.data = flit.data;
  endfunction

  function automatic tma_rsp_t unpack_tma_rsp(input rsp_t flit);
    unpack_tma_rsp.tag = flit.hdr.gid[9:0];
    unpack_tma_rsp.error = (flit.hdr.aux[7:5] != 3'd0) ||
                           !((flit.hdr.kind == DATA && flit.hdr.aux[1]) ||
                             (flit.hdr.kind == ACK && !flit.hdr.aux[1]));
    unpack_tma_rsp.data = flit.data;
  endfunction
endpackage
`default_nettype wire
