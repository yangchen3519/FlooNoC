`default_nettype none
// Small independent ready/valid queues. No fall-through. Three-channel RR
// and router buffering use the pinned FlooNoC/common_cells implementations.
module yang_queue #(
  parameter type T = logic,
  parameter int unsigned DEPTH = 2
) (
  input wire logic clk, rst_n,
  input wire logic i_valid,
  output logic o_ready,
  input wire T i_data,
  output logic o_valid,
  input wire logic i_ready,
  output T o_data
);
  cc_stream_fifo_optimal_wrap #(
    .Depth(DEPTH), .data_t(T)
  ) u_fifo (
    .clk_i(clk), .rst_ni(rst_n), .clr_i(1'b0), .flush_i(1'b0),
    .valid_i(i_valid), .ready_o(o_ready), .data_i(i_data),
    .valid_o(o_valid), .ready_i(i_ready), .data_o(o_data), .usage_o()
  );
endmodule
`default_nettype wire
