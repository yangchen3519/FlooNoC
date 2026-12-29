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
  input wire logic [5:0] i_req_valid,
  output logic [5:0] o_req_ready,
  input wire yang_noc_pkg::client_req_t [5:0] i_req,
  output logic [5:0] o_rsp_valid,
  input wire logic [5:0] i_rsp_ready,
  output yang_noc_pkg::client_rsp_t [5:0] o_rsp,
  output yang_noc_pkg::slice_req_t [3:0] o_l2,
  input wire yang_noc_pkg::slice_rsp_t [3:0] i_l2
);
  logic [5:0] enter, space;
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
  assign enter = i_req_valid & {6{admit}};
  assign o_req_ready = space & {6{admit}};

  for (genvar s=0; s<2; s++) begin : g_sm
    yang_sm_ni #(.SM(s == 1),.CLIENT_DEPTH(CLIENT_DEPTH),.RETURN_DEPTH(RETURN_DEPTH)) u_sm (
      .clk(clk),.rst_n(fabric_rst_n),
      .i_valid(enter[3*s+:3]),.o_ready(space[3*s+:3]),.i_payload(i_req[3*s+:3]),
      .o_valid(o_rsp_valid[3*s+:3]),.i_ready(i_rsp_ready[3*s+:3]),.o_payload(o_rsp[3*s+:3]),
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
      .o_l2(o_l2[j]),.i_l2(i_l2[j]),.o_pf_retire(pf_retire[j])
    );
  end

  // Only a drain counter, never a second ID allocator. Normal transactions
  // live through the consuming client's handshake, PF through the L2 R beat.
  logic [5:0] accepted, completed;
  logic [15:0] live_q;
  logic [16:0] live_next;
  function automatic logic [16:0] events(input logic [5:0] v);
    return 17'(v[0]) + 17'(v[1]) + 17'(v[2]) + 17'(v[3]) + 17'(v[4]) + 17'(v[5]);
  endfunction
  assign accepted = i_req_valid & o_req_ready;
  assign completed = o_rsp_valid & i_rsp_ready;
  assign live_next = {1'b0,live_q} + events(accepted) - events(completed) - events({2'b0,pf_retire});
  always_ff @(posedge clk) begin
    if (!rst_n || !fabric_rst_n) live_q <= '0;
    else live_q <= live_next[15:0];
  end
  assign o_idle = fabric_rst_n && live_q == '0 && !(|accepted);

`ifndef SYNTHESIS
  initial begin
    if ($bits(yang_noc_pkg::req_t) != 384 || $bits(yang_noc_pkg::rsp_t) != 288)
      $fatal(1,"Unexpected flit size");
    if (CLIENT_DEPTH<2 || ROUTER_IN<2 || ROUTER_OUT<2 ||
        MEM_DEPTH<2 || RETURN_DEPTH<2 || ATOM_DEPTH<2) $fatal(1,"FIFO depth < 2");
  end
  always @(posedge clk) if (rst_n && fabric_rst_n) begin
    if (live_next[16]) $fatal(1,"In-flight count out of range");
    for (int c=0; c<6; c++) if (accepted[c]) begin
      if ((c%3 == 1) && i_req[c].kind != yang_noc_pkg::RD) $fatal(1,"L1I only reads");
      if (i_req[c].ctrl.policy == 3 || i_req[c].ctrl.evict >= 6)
        $fatal(1,"Illegal policy or replacement hint");
      if (i_req[c].kind == yang_noc_pkg::PF && i_req[c].ctrl.policy != 0)
        $fatal(1,"PF requires DEFAULT policy");
      if (i_req[c].kind == yang_noc_pkg::AT) begin
        if (c%3 != 0 || i_req[c].tag[1:0] != '0 || i_req[c].ctrl.pa[1:0] != '0 ||
            i_req[c].ctrl.size != 2 || i_req[c].ctrl.policy != 0 ||
            i_req[c].ctrl.sem != 0 || i_req[c].ctrl.scope != 3 ||
            i_req[c].ctrl.evict != 1 || !(i_req[c].ctrl.atomic_op inside {[0:4],[7:11]}))
          $fatal(1,"Unsupported E32 command");
      end else if (i_req[c].ctrl.pa[4:0] != '0 || i_req[c].ctrl.size != 5)
        $fatal(1,"Expected aligned 32-byte sector");
    end
    for (int j=0; j<4; j++)
      if (i_l2[j].rvalid && o_l2[j].rready && !i_l2[j].rlast) $fatal(1,"Burst response");
  end
`endif
endmodule
`default_nettype wire
