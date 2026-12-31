`default_nettype none
// One clock. i_hold_new is a coordinated ingress stop after clients quiesce.
// All admitted traffic including prefetch replies must drain before reset.
module yang_noc #(
  parameter int unsigned CLIENT_DEPTH = 4,
  parameter int unsigned ROUTER_IN = 4,
  parameter int unsigned ROUTER_OUT = 2,
  parameter int unsigned RETURN_DEPTH = 2,
  parameter int unsigned MEM_DEPTH = 2,
  parameter int unsigned ATOM_DEPTH = 2,
  parameter logic [1:0] HINT_LU = 2'b01,
  parameter logic [1:0] HINT_NA = 2'b00
) (
  input wire logic clk, rst_n,
  input wire logic i_hold_new,
  output logic o_idle,
  input wire logic [1:0] i_l1d_req_valid,
  output logic [1:0] o_l1d_req_ready,
  input wire yang_noc_pkg::l1d_req_t [1:0] i_l1d_req,
  output logic [1:0] o_l1d_rsp_valid,
  input wire logic [1:0] i_l1d_rsp_ready,
  output yang_noc_pkg::l1d_rsp_t [1:0] o_l1d_rsp,
  input wire logic [1:0] i_l1i_req_valid,
  output logic [1:0] o_l1i_req_ready,
  input wire yang_noc_pkg::l1i_req_t [1:0] i_l1i_req,
  output logic [1:0] o_l1i_rsp_valid,
  input wire logic [1:0] i_l1i_rsp_ready,
  output yang_noc_pkg::l1i_rsp_t [1:0] o_l1i_rsp,
  input wire logic [1:0] i_tma_req_valid,
  output logic [1:0] o_tma_req_ready,
  input wire yang_noc_pkg::tma_req_t [1:0] i_tma_req,
  output logic [1:0] o_tma_rsp_valid,
  input wire logic [1:0] i_tma_rsp_ready,
  output yang_noc_pkg::tma_rsp_t [1:0] o_tma_rsp,
  output logic     [3:0] o_s_arvalid,
  input wire logic [3:0] i_s_arready,
  output logic     [3:0][12:0] o_s_arid,
  output logic     [3:0][39:0] o_s_araddr,
  output logic     [3:0][7:0] o_s_arlen,
  output logic     [3:0][2:0] o_s_arsize,
  output logic     [3:0][1:0] o_s_arburst,
  output logic     [3:0][7:0] o_s_aruser,
  input wire logic [3:0] i_s_rvalid,
  output logic     [3:0] o_s_rready,
  input wire logic [3:0][12:0] i_s_rid,
  input wire logic [3:0][255:0] i_s_rdata,
  input wire logic [3:0][1:0] i_s_rresp,
  input wire logic [3:0] i_s_rlast,
  output logic     [3:0] o_s_awvalid,
  input wire logic [3:0] i_s_awready,
  output logic     [3:0][12:0] o_s_awid,
  output logic     [3:0][39:0] o_s_awaddr,
  output logic     [3:0][7:0] o_s_awlen,
  output logic     [3:0][2:0] o_s_awsize,
  output logic     [3:0][1:0] o_s_awburst,
  output logic     [3:0][6:0] o_s_awuser,
  output logic     [3:0] o_s_wvalid,
  input wire logic [3:0] i_s_wready,
  output logic     [3:0][255:0] o_s_wdata,
  output logic     [3:0][31:0] o_s_wstrb,
  output logic     [3:0] o_s_wlast,
  input wire logic [3:0] i_s_bvalid,
  output logic     [3:0] o_s_bready,
  input wire logic [3:0][12:0] i_s_bid,
  input wire logic [3:0][1:0] i_s_bresp,
  output logic     [3:0] o_s_atom_req_valid,
  input wire logic [3:0] i_s_atom_req_ready,
  output logic     [3:0][209:0] o_s_atom_req,
  input wire logic [3:0] i_s_atom_rsp_valid,
  output logic     [3:0] o_s_atom_rsp_ready,
  input wire logic [3:0][85:0] i_s_atom_rsp
);
  logic [5:0] enter, space, accepted, completed;
  logic [3:0] tx_v, tx_r, rx_v, rx_r;
  logic [3:0] slice_q_v, slice_q_r, slice_p_v, slice_p_r;
  logic [3:0] pf_retire;
  yang_noc_pkg::req_t [3:0] tx, slice_q;
  yang_noc_pkg::rsp_t [3:0] rx, slice_p;
  // Sample the external synchronous reset before driving the async-reset
  // ports of FlooNoC/common_cells. Accept traffic only after release is sampled.
  logic fabric_rst_n, admit;
  always_ff @(posedge clk) fabric_rst_n <= rst_n;
  assign admit = fabric_rst_n && !i_hold_new;

  for (genvar s=0; s<2; s++) begin : g_sm
    logic [2:0] req_ready, rsp_valid, rsp_ready;
    assign enter[3*s+:3] = {i_tma_req_valid[s], i_l1i_req_valid[s], i_l1d_req_valid[s]}
                           & {3{admit}};
    assign req_ready = space[3*s+:3] & {3{admit}};
    assign {o_tma_req_ready[s], o_l1i_req_ready[s], o_l1d_req_ready[s]} = req_ready;
    assign {o_tma_rsp_valid[s], o_l1i_rsp_valid[s], o_l1d_rsp_valid[s]} = rsp_valid;
    assign rsp_ready = {i_tma_rsp_ready[s], i_l1i_rsp_ready[s], i_l1d_rsp_ready[s]};
    assign accepted[3*s+:3] = enter[3*s+:3] & space[3*s+:3];
    assign completed[3*s+:3] = rsp_valid & rsp_ready;
    yang_sm_ni #(.SM(s == 1),.CLIENT_DEPTH(CLIENT_DEPTH),.RETURN_DEPTH(RETURN_DEPTH)) u_sm (
      .clk(clk),.rst_n(fabric_rst_n),
      .i_l1d_req_valid(enter[3*s+0]), .o_l1d_req_ready(space[3*s+0]),
      .i_l1d_req(i_l1d_req[s]),
      .o_l1d_rsp_valid(rsp_valid[0]), .i_l1d_rsp_ready(rsp_ready[0]),
      .o_l1d_rsp(o_l1d_rsp[s]),
      .i_l1i_req_valid(enter[3*s+1]), .o_l1i_req_ready(space[3*s+1]),
      .i_l1i_req(i_l1i_req[s]),
      .o_l1i_rsp_valid(rsp_valid[1]), .i_l1i_rsp_ready(rsp_ready[1]),
      .o_l1i_rsp(o_l1i_rsp[s]),
      .i_tma_req_valid(enter[3*s+2]), .o_tma_req_ready(space[3*s+2]),
      .i_tma_req(i_tma_req[s]),
      .o_tma_rsp_valid(rsp_valid[2]), .i_tma_rsp_ready(rsp_ready[2]),
      .o_tma_rsp(o_tma_rsp[s]),
      .o_req_valid(tx_v[2*s+:2]),.i_req_ready(tx_r[2*s+:2]),.o_req(tx[2*s+:2]),
      .i_rsp_valid(rx_v[2*s+:2]),.o_rsp_ready(rx_r[2*s+:2]),.i_rsp(rx[2*s+:2])
    );
  end
  yang_fabric #(.INPUT_DEPTH(ROUTER_IN),.OUTPUT_DEPTH(ROUTER_OUT)) u_fabric (
    .clk(clk), .rst_n(fabric_rst_n),
    .i_req_valid(tx_v),.o_req_ready(tx_r),.i_req(tx),
    .o_req_valid(slice_q_v),.i_req_ready(slice_q_r),.o_req(slice_q),
    .i_rsp_valid(slice_p_v),.o_rsp_ready(slice_p_r),.i_rsp(slice_p),
    .o_rsp_valid(rx_v),.i_rsp_ready(rx_r),.o_rsp(rx)
  );
  for (genvar j=0; j<4; j++) begin : g_slice
    yang_slice_ni #(.SLICE(2'(j)),.MEM_DEPTH(MEM_DEPTH),.ATOM_DEPTH(ATOM_DEPTH),
                    .RETURN_DEPTH(RETURN_DEPTH),.HINT_LU(HINT_LU),.HINT_NA(HINT_NA)) u_slice (
      .clk(clk),.rst_n(fabric_rst_n),
      .i_req_valid(slice_q_v[j]),.o_req_ready(slice_q_r[j]),.i_req(slice_q[j]),
      .o_rsp_valid(slice_p_v[j]),.i_rsp_ready(slice_p_r[j]),.o_rsp(slice_p[j]),
      .o_s_arvalid(o_s_arvalid[j]),
      .i_s_arready(i_s_arready[j]),
      .o_s_arid(o_s_arid[j]),
      .o_s_araddr(o_s_araddr[j]),
      .o_s_arlen(o_s_arlen[j]),
      .o_s_arsize(o_s_arsize[j]),
      .o_s_arburst(o_s_arburst[j]),
      .o_s_aruser(o_s_aruser[j]),
      .i_s_rvalid(i_s_rvalid[j]),
      .o_s_rready(o_s_rready[j]),
      .i_s_rid(i_s_rid[j]),
      .i_s_rdata(i_s_rdata[j]),
      .i_s_rresp(i_s_rresp[j]),
      .i_s_rlast(i_s_rlast[j]),
      .o_s_awvalid(o_s_awvalid[j]),
      .i_s_awready(i_s_awready[j]),
      .o_s_awid(o_s_awid[j]),
      .o_s_awaddr(o_s_awaddr[j]),
      .o_s_awlen(o_s_awlen[j]),
      .o_s_awsize(o_s_awsize[j]),
      .o_s_awburst(o_s_awburst[j]),
      .o_s_awuser(o_s_awuser[j]),
      .o_s_wvalid(o_s_wvalid[j]),
      .i_s_wready(i_s_wready[j]),
      .o_s_wdata(o_s_wdata[j]),
      .o_s_wstrb(o_s_wstrb[j]),
      .o_s_wlast(o_s_wlast[j]),
      .i_s_bvalid(i_s_bvalid[j]),
      .o_s_bready(o_s_bready[j]),
      .i_s_bid(i_s_bid[j]),
      .i_s_bresp(i_s_bresp[j]),
      .o_s_atom_req_valid(o_s_atom_req_valid[j]),
      .i_s_atom_req_ready(i_s_atom_req_ready[j]),
      .o_s_atom_req(o_s_atom_req[j]),
      .i_s_atom_rsp_valid(i_s_atom_rsp_valid[j]),
      .o_s_atom_rsp_ready(o_s_atom_rsp_ready[j]),
      .i_s_atom_rsp(i_s_atom_rsp[j]),
      .o_pf_retire(pf_retire[j])
    );
  end

  // Only a drain counter, never a second ID allocator. Normal transactions
  // live through the consuming client's handshake, PF through the L2 R beat.
  logic [15:0] live_q;
  logic [16:0] live_next;
  function automatic logic [16:0] events(input logic [5:0] v);
    return 17'(v[0]) + 17'(v[1]) + 17'(v[2]) + 17'(v[3]) + 17'(v[4]) + 17'(v[5]);
  endfunction
  assign live_next = {1'b0,live_q} + events(accepted) - events(completed) - events({2'b0,pf_retire});
  always_ff @(posedge clk) begin
    if (!rst_n || !fabric_rst_n) live_q <= '0;
    else live_q <= live_next[15:0];
  end
  assign o_idle = fabric_rst_n && live_q == '0 && !(|accepted);

`ifndef SYNTHESIS
  // TMA R6 allocates 416 slots per direction. The gaps are not live tags.
  // Tag partitioning is a source contract. The datapath echoes all ten bits.
  function automatic logic tma_tag_valid(input logic [1:0] kind, input logic [9:0] tag);
    case (kind)
      yang_noc_pkg::RD: return (tag <= 10'h19f) ||
                               (tag >= 10'h3f0 && tag <= 10'h3f3);
      yang_noc_pkg::WR: return tag >= 10'h200 && tag <= 10'h39f;
      yang_noc_pkg::PF: return 1'b1;  // posted, client tag ignored
      yang_noc_pkg::TMA_REDUCE: return tag >= 10'h3e0 && tag <= 10'h3ef;
      default: return 1'b0;
    endcase
  endfunction

  initial begin
    if ($bits(yang_noc_pkg::req_t) != 384 || $bits(yang_noc_pkg::rsp_t) != 288)
      $fatal(1,"Unexpected flit size");
    if ($bits(yang_noc_pkg::l1d_req_t) != 348 || $bits(yang_noc_pkg::l1d_rsp_t) != 277)
      $fatal(1,"Unexpected L1D port width");
    if ($bits(yang_noc_pkg::l1i_req_t) != 45 || $bits(yang_noc_pkg::l1i_rsp_t) != 267)
      $fatal(1,"Unexpected L1I port width");
    if ($bits(yang_noc_pkg::tma_req_t) != 340 || $bits(yang_noc_pkg::tma_rsp_t) != 267)
      $fatal(1,"Unexpected TMA port width");
    if (CLIENT_DEPTH<2 || ROUTER_IN<2 || ROUTER_OUT<2 ||
        MEM_DEPTH<2 || RETURN_DEPTH<2 || ATOM_DEPTH<2) $fatal(1,"FIFO depth < 2");
  end
  always @(posedge clk) if (rst_n && fabric_rst_n) begin
    if (live_next[16]) $fatal(1,"In-flight count out of range");
    for (int s=0; s<2; s++) begin
      if (accepted[3*s]) begin
        yang_noc_pkg::l1d_req_t d;
        d = i_l1d_req[s];
        if (d.policy == 3 || d.evict >= 6) $fatal(1,"Illegal L1D cache attributes");
        if (d.kind != yang_noc_pkg::WR && d.byte_mask != '0)
          $fatal(1,"L1D byte_mask is write-only");
        if (d.kind == yang_noc_pkg::AT) begin
          if (d.tag[1:0] != '0 || d.policy != 0 || d.evict != 1 ||
              !(d.atomic_op inside {[0:4],[7:11]}))
            $fatal(1,"Unsupported E32 command");
        end else if (d.word_offset != '0 || d.atomic_op != '0 || d.return_enable)
          $fatal(1,"Unexpected E32 fields on non-atomic L1D access");
        if (d.kind == yang_noc_pkg::PF && d.policy != 0)
          $fatal(1,"PF requires DEFAULT policy");
      end
      // Check the offer, since a reserved Reduce can never handshake here.
      if (i_tma_req_valid[s] &&
          tma_tag_valid(i_tma_req[s].kind, i_tma_req[s].tag) !== 1'b1)
        $fatal(1,"Invalid TMA tag SM%0d kind=%b tag=%h",s,i_tma_req[s].kind,i_tma_req[s].tag);
      if (accepted[3*s+2]) begin
        yang_noc_pkg::tma_req_t t;
        t = i_tma_req[s];
        if (t.policy == 3 || t.evict >= 6) $fatal(1,"Illegal TMA cache attributes");
        if (t.kind == yang_noc_pkg::PF && t.policy != 0) $fatal(1,"PF requires DEFAULT policy");
        if ((t.kind == yang_noc_pkg::RD || t.kind == yang_noc_pkg::PF) &&
            {t.control, t.data} != '0) $fatal(1,"Unexpected TMA read payload");
        if (t.kind == yang_noc_pkg::TMA_REDUCE) $fatal(1,"TMA Reduce has no execution port");
      end
    end
  end
`endif
endmodule
`default_nettype wire
