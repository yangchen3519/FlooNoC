`default_nettype none
module yang_sm_ni #(
  parameter bit SM = 0,
  parameter int unsigned CLIENT_DEPTH = 4,
  parameter int unsigned RETURN_DEPTH = 2
) (
  input wire logic clk, rst_n,
  input wire logic [2:0] i_valid,
  output logic [2:0] o_ready,
  input wire yang_noc_pkg::l1d_req_t i_l1d_req,
  input wire yang_noc_pkg::l1i_req_t i_l1i_req,
  input wire yang_noc_pkg::client_req_t i_tma_req,
  output logic [2:0] o_valid,
  input wire logic [2:0] i_ready,
  output yang_noc_pkg::client_rsp_t [1:0] o_payload,
  output yang_noc_pkg::l1i_rsp_t o_l1i_rsp,
  output logic [1:0] o_req_valid,
  input wire logic [1:0] i_req_ready,
  output yang_noc_pkg::req_t [1:0] o_req,
  input wire logic [1:0] i_rsp_valid,
  output logic [1:0] o_rsp_ready,
  input wire yang_noc_pkg::rsp_t [1:0] i_rsp
);
  import yang_noc_pkg::req_t;
  import yang_noc_pkg::rsp_t;
  logic [2:0] q_valid, q_ready, rx_ready;
  req_t [2:0] q_data;

  // Buffer the L1D payload before adding the routing header and fixed
  // control fields. Handshakes and arbitration slots stay in D/I/T order.
  yang_noc_pkg::l1d_req_t l1d_head;
  yang_queue #(.T(yang_noc_pkg::l1d_req_t),.DEPTH(CLIENT_DEPTH)) u_l1d_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(i_valid[0]),.o_ready(o_ready[0]),
    .i_data(i_l1d_req),.o_valid(q_valid[0]),.i_ready(q_ready[0]),.o_data(l1d_head)
  );
  assign q_data[0] = yang_noc_pkg::pack_l1d_req(l1d_head, SM);

  req_t tma_tx_data;
  assign tma_tx_data = yang_noc_pkg::pack_req(i_tma_req, yang_noc_pkg::CID_T, {SM, 1'b1});
  yang_queue #(.T(req_t),.DEPTH(CLIENT_DEPTH)) u_tma_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(i_valid[2]),.o_ready(o_ready[2]),
    .i_data(tma_tx_data),.o_valid(q_valid[2]),.i_ready(q_ready[2]),.o_data(q_data[2])
  );

  // L1D and TMA retain their 277-bit responses on ports 0 and 1.
  for (genvar p=0; p<2; p++) begin : g_client
    localparam int unsigned C = 2*p;
    localparam logic [1:0] CLIENT = p == 0 ? yang_noc_pkg::CID_D : yang_noc_pkg::CID_T;
    logic rx_valid;
    yang_noc_pkg::client_rsp_t rx_data;
    assign rx_valid = i_rsp_valid[p] && i_rsp[p].hdr.gid[11:10] == CLIENT;
    assign rx_data = yang_noc_pkg::unpack_rsp(i_rsp[p]);
    yang_queue #(.T(yang_noc_pkg::client_rsp_t),.DEPTH(RETURN_DEPTH)) u_rx (
      .clk(clk),.rst_n(rst_n),.i_valid(rx_valid),.o_ready(rx_ready[C]),
      .i_data(rx_data),.o_valid(o_valid[C]),.i_ready(i_ready[C]),.o_data(o_payload[p])
    );
  end

  // Store only the sector address and tag until the shared arbiter.
  yang_noc_pkg::l1i_req_t l1i_head;
  yang_noc_pkg::l1i_rsp_t l1i_rx_data;
  logic l1i_rx_valid;
  yang_queue #(.T(yang_noc_pkg::l1i_req_t),.DEPTH(CLIENT_DEPTH)) u_l1i_tx (
    .clk(clk),.rst_n(rst_n),.i_valid(i_valid[1]),.o_ready(o_ready[1]),
    .i_data(i_l1i_req),.o_valid(q_valid[1]),.i_ready(q_ready[1]),.o_data(l1i_head)
  );
  assign q_data[1] = yang_noc_pkg::pack_l1i_req(l1i_head, SM);
  assign l1i_rx_valid = i_rsp_valid[0] && (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_I);
  assign l1i_rx_data = yang_noc_pkg::unpack_l1i_rsp(i_rsp[0]);
  yang_queue #(.T(yang_noc_pkg::l1i_rsp_t),.DEPTH(RETURN_DEPTH)) u_l1i_rx (
    .clk(clk),.rst_n(rst_n),.i_valid(l1i_rx_valid),.o_ready(rx_ready[1]),
    .i_data(l1i_rx_data),.o_valid(o_valid[1]),.i_ready(i_ready[1]),.o_data(o_l1i_rsp)
  );

  // Only DI arbitrates. The TMA port never borrows the other port.
  floo_wormhole_arbiter #(.NumRoutes(2),.flit_t(req_t)) u_di (
    .clk_i(clk),.rst_ni(rst_n),.valid_i(q_valid[1:0]),.ready_o(q_ready[1:0]),
    .data_i(q_data[1:0]),.valid_o(o_req_valid[0]),.ready_i(i_req_ready[0]),.data_o(o_req[0])
  );
  assign o_req_valid[1] = q_valid[2];
  assign o_req[1] = q_data[2];
  assign q_ready[2] = i_req_ready[1];
  assign o_rsp_ready[0] = (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_I && rx_ready[1]) ||
                          (i_rsp[0].hdr.gid[11:10] == yang_noc_pkg::CID_D && rx_ready[0]);
  assign o_rsp_ready[1] = i_rsp[1].hdr.gid[11:10] == yang_noc_pkg::CID_T && rx_ready[2];
endmodule
`default_nettype wire
