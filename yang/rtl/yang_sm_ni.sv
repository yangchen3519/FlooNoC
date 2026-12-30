`default_nettype none
module yang_sm_ni #(
  parameter bit SM = 0,
  parameter int unsigned CLIENT_DEPTH = 4,
  parameter int unsigned RETURN_DEPTH = 2
) (
  input wire logic clk, rst_n,
  input wire logic i_l1d_req_valid,
  output logic o_l1d_req_ready,
  input wire yang_noc_pkg::l1d_req_t i_l1d_req,
  output logic o_l1d_rsp_valid,
  input wire logic i_l1d_rsp_ready,
  output yang_noc_pkg::l1d_rsp_t o_l1d_rsp,
  input wire logic i_l1i_req_valid,
  output logic o_l1i_req_ready,
  input wire yang_noc_pkg::l1i_req_t i_l1i_req,
  output logic o_l1i_rsp_valid,
  input wire logic i_l1i_rsp_ready,
  output yang_noc_pkg::l1i_rsp_t o_l1i_rsp,
  input wire logic i_tma_req_valid,
  output logic o_tma_req_ready,
  input wire yang_noc_pkg::tma_req_t i_tma_req,
  output logic o_tma_rsp_valid,
  input wire logic i_tma_rsp_ready,
  output yang_noc_pkg::tma_rsp_t o_tma_rsp,
  output logic [1:0] o_req_valid,
  input wire logic [1:0] i_req_ready,
  output yang_noc_pkg::req_t [1:0] o_req,
  input wire logic [1:0] i_rsp_valid,
  output logic [1:0] o_rsp_ready,
  input wire yang_noc_pkg::rsp_t [1:0] i_rsp
);
  import yang_noc_pkg::req_t;
  import yang_noc_pkg::rsp_t;
  logic [1:0] q_valid, q_ready, rx_ready;
  req_t [1:0] q_data;

  // Buffer the L1D payload before adding the routing header and fixed
  // control fields. L1D and L1I only arbitrate after their input queues.
  yang_noc_pkg::l1d_req_t l1d_head;
  yang_queue #(.T(yang_noc_pkg::l1d_req_t),.DEPTH(CLIENT_DEPTH)) u_l1d_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(i_l1d_req_valid),.o_ready(o_l1d_req_ready),
    .i_data(i_l1d_req),.o_valid(q_valid[0]),.i_ready(q_ready[0]),.o_data(l1d_head)
  );
  assign q_data[0] = yang_noc_pkg::pack_l1d_req(l1d_head, SM);

  logic l1d_rx_valid;
  yang_noc_pkg::l1d_rsp_t l1d_rx_data;
  assign l1d_rx_valid = i_rsp_valid[0] && (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_D);
  assign l1d_rx_data = yang_noc_pkg::unpack_l1d_rsp(i_rsp[0]);
  yang_queue #(.T(yang_noc_pkg::l1d_rsp_t),.DEPTH(RETURN_DEPTH)) u_l1d_rx (
    .clk(clk),.rst_n(rst_n),.i_valid(l1d_rx_valid),.o_ready(rx_ready[0]),
    .i_data(l1d_rx_data),.o_valid(o_l1d_rsp_valid),.i_ready(i_l1d_rsp_ready),.o_data(o_l1d_rsp)
  );

  // Store only the sector address and tag until the shared arbiter.
  yang_noc_pkg::l1i_req_t l1i_head;
  yang_noc_pkg::l1i_rsp_t l1i_rx_data;
  logic l1i_rx_valid;
  yang_queue #(.T(yang_noc_pkg::l1i_req_t),.DEPTH(CLIENT_DEPTH)) u_l1i_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(i_l1i_req_valid),.o_ready(o_l1i_req_ready),
    .i_data(i_l1i_req),.o_valid(q_valid[1]),.i_ready(q_ready[1]),.o_data(l1i_head)
  );
  assign q_data[1] = yang_noc_pkg::pack_l1i_req(l1i_head, SM);
  assign l1i_rx_valid = i_rsp_valid[0] && (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_I);
  assign l1i_rx_data = yang_noc_pkg::unpack_l1i_rsp(i_rsp[0]);
  yang_queue #(.T(yang_noc_pkg::l1i_rsp_t),.DEPTH(RETURN_DEPTH)) u_l1i_rx (
    .clk(clk),.rst_n(rst_n),.i_valid(l1i_rx_valid),.o_ready(rx_ready[1]),
    .i_data(l1i_rx_data),.o_valid(o_l1i_rsp_valid),.i_ready(i_l1i_rsp_ready),.o_data(o_l1i_rsp)
  );

  // Only DI arbitrates. The TMA port never borrows the other port.
  floo_wormhole_arbiter #(.NumRoutes(2),.flit_t(req_t)) u_di (
    .clk_i(clk),.rst_ni(rst_n),.valid_i(q_valid[1:0]),.ready_o(q_ready[1:0]),
    .data_i(q_data[1:0]),.valid_o(o_req_valid[0]),.ready_i(i_req_ready[0]),.data_o(o_req[0])
  );
  assign o_rsp_ready[0] = (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_I && rx_ready[1]) ||
                          (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_D && rx_ready[0]);

  // kind 11 on the TMA bus is a vector operation. No vector executor is
  // connected to this profile. Never accept it into a scalar E32 route.
  yang_noc_pkg::tma_req_t tma_head;
  logic tma_supported, tma_push, tma_space;
  assign tma_supported = i_tma_req.kind != yang_noc_pkg::TMA_REDUCE;
  assign tma_push = i_tma_req_valid && tma_supported;
  assign o_tma_req_ready = tma_space && (!i_tma_req_valid || tma_supported);
  yang_queue #(.T(yang_noc_pkg::tma_req_t),.DEPTH(CLIENT_DEPTH)) u_tma_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(tma_push),.o_ready(tma_space),
    .i_data(i_tma_req),.o_valid(o_req_valid[1]),.i_ready(i_req_ready[1]),.o_data(tma_head)
  );
  assign o_req[1] = yang_noc_pkg::pack_tma_req(tma_head, SM);

  yang_noc_pkg::tma_rsp_t tma_rx_data;
  logic tma_rx_valid, tma_rx_ready, tma_return;
  assign tma_return = i_rsp[1].hdr.gid[11:10] == yang_noc_pkg::CID_T;
  assign tma_rx_valid = i_rsp_valid[1] && tma_return;
  assign o_rsp_ready[1] = tma_rx_ready && tma_return;
  assign tma_rx_data = yang_noc_pkg::unpack_tma_rsp(i_rsp[1]);
  yang_queue #(.T(yang_noc_pkg::tma_rsp_t),.DEPTH(RETURN_DEPTH)) u_tma_rx (
    .clk(clk),.rst_n(rst_n),.i_valid(tma_rx_valid),.o_ready(tma_rx_ready),
    .i_data(tma_rx_data),.o_valid(o_tma_rsp_valid),.i_ready(i_tma_rsp_ready),.o_data(o_tma_rsp)
  );
endmodule
`default_nettype wire
