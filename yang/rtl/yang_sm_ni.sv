`default_nettype none
module yang_sm_ni #(
  parameter bit SM = 0,
  parameter int unsigned CLIENT_DEPTH = 4,
  parameter int unsigned RETURN_DEPTH = 2
) (
  input wire logic clk, rst_n,
  input wire logic [2:0] i_valid,
  output logic [2:0] o_ready,
  input wire yang_noc_pkg::client_req_t [2:0] i_payload,
  output logic [2:0] o_valid,
  input wire logic [2:0] i_ready,
  output yang_noc_pkg::client_rsp_t [2:0] o_payload,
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

  for (genvar c=0; c<3; c++) begin : g_client
    localparam bit PORT = (c == 2);
    localparam logic [1:0] CLIENT = c == 0 ? yang_noc_pkg::CID_D :
                                    c == 1 ? yang_noc_pkg::CID_I : yang_noc_pkg::CID_T;
    req_t tx_data;
    logic rx_valid;
    yang_noc_pkg::client_rsp_t rx_data;
    assign tx_data = yang_noc_pkg::pack_req(i_payload[c], CLIENT, {SM, PORT});
    yang_queue #(.T(req_t),.DEPTH(CLIENT_DEPTH)) u_tx (
      .clk(clk),.rst_n(rst_n),.i_valid(i_valid[c]),.o_ready(o_ready[c]),
      .i_data(tx_data),.o_valid(q_valid[c]),.i_ready(q_ready[c]),.o_data(q_data[c])
    );
    assign rx_valid = i_rsp_valid[PORT] && i_rsp[PORT].hdr.gid[11:10] == CLIENT;
    assign rx_data = yang_noc_pkg::unpack_rsp(i_rsp[PORT]);
    yang_queue #(.T(yang_noc_pkg::client_rsp_t),.DEPTH(RETURN_DEPTH)) u_rx (
      .clk(clk),.rst_n(rst_n),.i_valid(rx_valid),.o_ready(rx_ready[c]),
      .i_data(rx_data),.o_valid(o_valid[c]),.i_ready(i_ready[c]),.o_data(o_payload[c])
    );
  end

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
