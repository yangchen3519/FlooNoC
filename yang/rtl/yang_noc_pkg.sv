`default_nettype none
package yang_noc_pkg;
  // Client order at the top level: D0,I0,T0,D1,I1,T1. Node order: DI0,T0,DI1,T1.
  localparam logic [1:0] CID_PF = 2'd0, CID_D = 2'd1, CID_T = 2'd2, CID_I = 2'd3;
  localparam logic [1:0] RD = 2'd0, WR = 2'd1, PF = 2'd2, AT = 2'd3;
  localparam logic [1:0] DATA = 2'd0, ACK = 2'd1, AT_RSP = 2'd2;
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
  typedef struct packed {
    logic [39:0] pa;
    logic [1:0]  policy;
    logic [2:0]  evict;
    logic [3:0]  atomic_op;
    logic [2:0]  size;          // log2(bytes); 5 sector, 2 E32
    logic [2:0]  scope;
    logic [1:0]  sem;
    logic        return_enable;
    logic [5:0]  reserved;
  } ctrl_t;
  typedef struct packed {
    hdr_t hdr;
    ctrl_t ctrl;
    logic [31:0] mask;
    logic [255:0] data;
  } req_t;
  typedef struct packed {
    hdr_t hdr;
    logic [255:0] data;
  } rsp_t;

  // Translated, authorized sector transactions. E32 uses object PA,
  // data[31:0]=operand/new, data[63:32]=compare.
  typedef struct packed {
    logic [9:0]   tag;
    logic [1:0]   kind;
    ctrl_t        ctrl;
    logic [31:0]  mask;
    logic [255:0] data;
  } client_req_t;
  typedef struct packed {
    logic [9:0]   tag;
    logic [1:0]   kind;
    logic [2:0]   status;
    logic [2:0]   word_offset;
    logic         data_valid;
    logic         cas_success;
    logic         did_write;
    logic [255:0] data;
  } client_rsp_t;

  // One physical slice. AXI fields omitted by the slice profile are not driven.
  typedef struct packed {
    logic arvalid;
    gid_t arid;
    logic [39:0] araddr;
    logic [7:0] arlen;
    logic [2:0] arsize;
    logic [1:0] arburst;
    logic [7:0] aruser;
    logic awvalid;
    gid_t awid;
    logic [39:0] awaddr;
    logic [7:0] awlen;
    logic [2:0] awsize;
    logic [1:0] awburst;
    logic [6:0] awuser;
    logic wvalid;
    logic [255:0] wdata;
    logic [31:0] wstrb;
    logic wlast;
    logic rready;
    logic bready;
    logic atom_valid;
    logic [209:0] atom_req;
    logic atom_ready;
  } slice_req_t;
  typedef struct packed {
    logic arready;
    logic awready;
    logic wready;
    logic rvalid;
    gid_t rid;
    logic [255:0] rdata;
    logic [1:0] rresp;
    logic rlast;
    logic bvalid;
    gid_t bid;
    logic [1:0] bresp;
    logic atom_ready;
    logic atom_valid;
    logic [85:0] atom_rsp;
  } slice_rsp_t;

  function automatic logic [1:0] slice_id(input logic [39:0] pa);
    slice_id[0] = ^(pa[39:7] & 33'h000145111);
    slice_id[1] = ^(pa[39:7] & 33'h0002228a2);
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

  function automatic req_t pack_req(input client_req_t src, input logic [1:0] client,
                                     input logic [1:0] port);
    logic [1:0] dst;
    gid_t id;
    dst = slice_id(src.ctrl.pa);
    // PF uses a reserved ID per source and slice. The original tag is ignored.
    id = (src.kind == PF) ? {port[1], CID_PF, client, 6'b0, dst}
                          : {port[1], client, src.tag};
    pack_req.hdr = {dst, 1'b0, port, 1'b1, 3'b000, id, src.kind, 8'b0};
    pack_req.ctrl = src.ctrl;
    pack_req.mask = (src.kind == WR) ? src.mask : '0;
    case (src.kind)
      WR: pack_req.data = src.data;
      AT: pack_req.data = {192'b0,src.data[63:0]};
      default: pack_req.data = '0;
    endcase
  endfunction

  function automatic hdr_t response_header(input logic [1:0] slice_num,
      input gid_t gid, input logic [1:0] kind, input logic [7:0] aux);
    return {return_port(gid), 1'b1, slice_num, 1'b1, 3'b0, gid, kind, aux};
  endfunction

  function automatic client_rsp_t unpack_rsp(input rsp_t flit);
    unpack_rsp.tag = flit.hdr.gid[9:0];
    unpack_rsp.kind = flit.hdr.kind;
    unpack_rsp.status = flit.hdr.aux[7:5];
    unpack_rsp.word_offset = flit.hdr.aux[4:2];
    unpack_rsp.data_valid = flit.hdr.aux[1];
    unpack_rsp.cas_success = flit.hdr.aux[0];
    unpack_rsp.did_write = (flit.hdr.kind == AT_RSP) && flit.data[32];
    unpack_rsp.data = (flit.hdr.kind == AT_RSP) ? {224'b0,flit.data[31:0]} : flit.data;
  endfunction
endpackage
`default_nettype wire
