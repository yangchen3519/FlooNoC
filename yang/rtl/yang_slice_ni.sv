`default_nettype none
// Per-class FIFO with a line hazard probe. Opposite classes may bypass a
// stalled head only on different lines. Ownership passes to L2 on handshake.
module yang_line_queue #(
  parameter int unsigned DEPTH = 2
) (
  input wire logic clk, rst_n,
  input wire logic i_valid,
  output logic o_ready,
  input wire yang_noc_pkg::req_t i_data,
  output logic o_conflict,
  output logic o_valid,
  input wire logic i_ready,
  output yang_noc_pkg::req_t o_data
);
  localparam int unsigned PW = $clog2(DEPTH);
  localparam logic [PW-1:0] LAST = PW'(DEPTH-1);
  logic [PW-1:0] head_q, tail_q;
  logic [DEPTH-1:0] valid_q, match;
  yang_noc_pkg::req_t slots_q [0:DEPTH-1];
  logic push, pop;
  assign o_valid = valid_q[head_q];
  assign o_ready = !valid_q[tail_q];
  assign o_data = slots_q[head_q];
  assign push = i_valid && o_ready;
  assign pop = o_valid && i_ready;
  assign o_conflict = |match;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head_q <= '0;
      tail_q <= '0;
    end else begin
      if (pop) head_q <= (head_q == LAST) ? '0 : head_q + 1'b1;
      if (push) tail_q <= (tail_q == LAST) ? '0 : tail_q + 1'b1;
    end
  end
  for (genvar i=0; i<DEPTH; i++) begin : g_entry
    logic put, take;
    assign put = push && (tail_q == PW'(i));
    assign take = pop && (head_q == PW'(i));
    assign match[i] = valid_q[i] && (slots_q[i].sector_addr[34:2] == i_data.sector_addr[34:2]);
    always_ff @(posedge clk) begin
      if (put) slots_q[i] <= i_data;
    end
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) valid_q[i] <= 1'b0;
      else if (put || take) valid_q[i] <= put;
    end
  end
endmodule

// One NI per physical L2 slice. The memory side uses 13-bit echo IDs.
module yang_slice_ni #(
  parameter logic [1:0] SLICE = 0,
  parameter int unsigned MEM_DEPTH = 2,
  parameter int unsigned ATOM_DEPTH = 2,
  parameter int unsigned RETURN_DEPTH = 2,
  parameter logic [1:0] HINT_LU = 2'b01,
  parameter logic [1:0] HINT_NA = 2'b00
) (
  input wire logic clk, rst_n,
  input wire logic i_req_valid,
  output logic o_req_ready,
  input wire yang_noc_pkg::req_t i_req,
  output logic o_rsp_valid,
  input wire logic i_rsp_ready,
  output yang_noc_pkg::rsp_t o_rsp,
  output logic      o_s_arvalid,
  input wire logic  i_s_arready,
  output logic     [12:0] o_s_arid,
  output logic     [39:0] o_s_araddr,
  output logic     [7:0] o_s_arlen,
  output logic     [2:0] o_s_arsize,
  output logic     [1:0] o_s_arburst,
  output logic     [7:0] o_s_aruser,
  input wire logic  i_s_rvalid,
  output logic      o_s_rready,
  input wire logic [12:0] i_s_rid,
  input wire logic [255:0] i_s_rdata,
  input wire logic [1:0] i_s_rresp,
  input wire logic  i_s_rlast,
  output logic      o_s_awvalid,
  input wire logic  i_s_awready,
  output logic     [12:0] o_s_awid,
  output logic     [39:0] o_s_awaddr,
  output logic     [7:0] o_s_awlen,
  output logic     [2:0] o_s_awsize,
  output logic     [1:0] o_s_awburst,
  output logic     [6:0] o_s_awuser,
  output logic      o_s_wvalid,
  input wire logic  i_s_wready,
  output logic     [255:0] o_s_wdata,
  output logic     [31:0] o_s_wstrb,
  output logic      o_s_wlast,
  input wire logic  i_s_bvalid,
  output logic      o_s_bready,
  input wire logic [12:0] i_s_bid,
  input wire logic [1:0] i_s_bresp,
  output logic      o_s_atom_req_valid,
  input wire logic  i_s_atom_req_ready,
  output logic     [209:0] o_s_atom_req,
  input wire logic  i_s_atom_rsp_valid,
  output logic      o_s_atom_rsp_ready,
  input wire logic [85:0] i_s_atom_rsp,
  output logic o_pf_retire
);
  import yang_noc_pkg::req_t;
  import yang_noc_pkg::rsp_t;
  req_t mem, atom;
  logic is_atom, mem_busy, atom_busy, mem_space, atom_space;
  logic mem_put, atom_put, mem_valid, atom_valid, mem_take;
  assign is_atom = (i_req.hdr.kind == yang_noc_pkg::AT) &&
                   (i_req.hdr.gid[11:10] == yang_noc_pkg::CID_D);
  assign o_req_ready = is_atom ? (atom_space && !mem_busy) : (mem_space && !atom_busy);
  assign mem_put = i_req_valid && !is_atom && !atom_busy;
  assign atom_put = i_req_valid && is_atom && !mem_busy;
  yang_line_queue #(.DEPTH(MEM_DEPTH)) u_mem_fifo (
    .clk(clk),.rst_n(rst_n),.i_valid(mem_put),.o_ready(mem_space),.i_data(i_req),
    .o_conflict(mem_busy),.o_valid(mem_valid),.i_ready(mem_take),.o_data(mem)
  );
  yang_line_queue #(.DEPTH(ATOM_DEPTH)) u_atom_fifo (
    .clk(clk),.rst_n(rst_n),.i_valid(atom_put),.o_ready(atom_space),.i_data(i_req),
    .o_conflict(atom_busy),.o_valid(atom_valid),.i_ready(i_s_atom_req_ready),.o_data(atom)
  );

  // Hold the packed write until BOTH halves have transferred, in either order.
  logic aw_sent_q, w_sent_q, write, prefetch, writing;
  logic [2:0] client;
  logic [1:0] mem_hint;
  assign write = mem.hdr.kind == yang_noc_pkg::WR;
  assign prefetch = mem.hdr.kind == yang_noc_pkg::PF;
  assign writing = mem_valid && write;
  assign mem_take = write ? ((aw_sent_q || i_s_awready) && (w_sent_q || i_s_wready))
                          : i_s_arready;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aw_sent_q <= 1'b0;
      w_sent_q <= 1'b0;
    end else begin
      aw_sent_q <= writing && !mem_take && (aw_sent_q || i_s_awready);
      w_sent_q <= writing && !mem_take && (w_sent_q || i_s_wready);
    end
  end
  assign client = {1'b0, prefetch ? mem.hdr.gid[9:8] : mem.hdr.gid[11:10]};
  assign mem_hint = prefetch ? 2'b10 : yang_noc_pkg::hint(mem.evict,HINT_LU,HINT_NA);
  assign o_s_arvalid = mem_valid && !write;
  assign o_s_arid = mem.hdr.gid;
  assign o_s_araddr = {mem.sector_addr, 5'b0};
  assign o_s_arlen = 8'd0;
  assign o_s_arsize = 3'd5;
  assign o_s_arburst = 2'b01;
  assign o_s_aruser = {client, mem.policy, prefetch, mem_hint};
  assign o_s_awvalid = writing && !aw_sent_q;
  assign o_s_awid = mem.hdr.gid;
  assign o_s_awaddr = {mem.sector_addr, 5'b0};
  assign o_s_awlen = 8'd0;
  assign o_s_awsize = 3'd5;
  assign o_s_awburst = 2'b01;
  assign o_s_awuser = {client, mem.policy, mem_hint};
  assign o_s_wvalid = writing && !w_sent_q;
  assign o_s_wdata = mem.data;
  assign o_s_wstrb = mem.byte_mask;
  assign o_s_wlast = 1'b1;

  // E32 b32: the opaque 16-bit echo key also carries the word offset.
  // No opcode translation, lane expansion or transaction remapping.
  assign o_s_atom_req_valid = atom_valid;
  assign o_s_atom_req = {atom.word_offset, atom.hdr.gid,
                         atom.sector_addr, atom.word_offset, 2'b00,
                         11'b0, atom.atomic_op, 3'd4, 1'b0, 3'd3, atom.evict,
                         !atom.return_enable, 32'b0, atom.data[31:0],
                         32'b0, atom.data[63:32]};

  // Separate R/B/atomic sinks, with a locking RR on the shared response link.
  logic pf_rsp;
  logic [2:0] rx_valid, rx_ready, tx_valid, tx_ready;
  rsp_t [2:0] rx_data, tx_data;
  assign pf_rsp = i_s_rvalid && i_s_rid[11:10] == yang_noc_pkg::CID_PF;
  assign o_s_rready = rst_n && (pf_rsp || rx_ready[0]);
  assign o_pf_retire = i_s_rvalid && o_s_rready && pf_rsp;
  assign rx_valid[0] = i_s_rvalid && !pf_rsp;
  assign rx_data[0].hdr = yang_noc_pkg::response_header(SLICE, i_s_rid, yang_noc_pkg::DATA,
                        {1'b0, i_s_rresp, 3'd0, (i_s_rresp == 2'b00), 1'b0});
  assign rx_data[0].data = i_s_rdata;
  assign o_s_bready = rst_n && rx_ready[1];
  assign rx_valid[1] = i_s_bvalid;
  assign rx_data[1].hdr = yang_noc_pkg::response_header(SLICE, i_s_bid, yang_noc_pkg::ACK,
                        {1'b0,i_s_bresp,5'b0});
  assign rx_data[1].data = '0;
  assign o_s_atom_rsp_ready = rst_n && rx_ready[2];
  assign rx_valid[2] = i_s_atom_rsp_valid;
  assign rx_data[2].hdr = yang_noc_pkg::response_header(SLICE, i_s_atom_rsp[82:70],
                        yang_noc_pkg::AT_RSP, {i_s_atom_rsp[69:67],i_s_atom_rsp[85:83],
                        i_s_atom_rsp[66],i_s_atom_rsp[1]});
  assign rx_data[2].data = {223'b0,i_s_atom_rsp[0],i_s_atom_rsp[33:2]};
  for (genvar k=0; k<3; k++) begin : g_rx
    yang_queue #(.T(rsp_t),.DEPTH(RETURN_DEPTH)) u_queue (
      .clk(clk),.rst_n(rst_n),.i_valid(rx_valid[k]),.o_ready(rx_ready[k]),
      .i_data(rx_data[k]),.o_valid(tx_valid[k]),.i_ready(tx_ready[k]),.o_data(tx_data[k])
    );
  end
  floo_wormhole_arbiter #(.NumRoutes(3),.flit_t(rsp_t)) u_response (
    .clk_i(clk),.rst_ni(rst_n),.valid_i(tx_valid),.ready_o(tx_ready),
    .data_i(tx_data),.valid_o(o_rsp_valid),.ready_i(i_rsp_ready),.data_o(o_rsp)
  );
`ifndef SYNTHESIS
  always @(posedge clk) if (rst_n) begin
    if (i_s_rvalid && o_s_rready && !i_s_rlast) $fatal(1,"Burst response");
    if (i_req_valid && i_req.hdr.kind == yang_noc_pkg::AT && !is_atom)
      $fatal(1,"Only scalar L1D atomics can reach the E32 port");
  end
`endif
endmodule
`default_nettype wire
