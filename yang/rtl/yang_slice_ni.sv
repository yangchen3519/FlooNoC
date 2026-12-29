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
    assign match[i] = valid_q[i] && (slots_q[i].ctrl.pa[39:7] == i_data.ctrl.pa[39:7]);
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
  output yang_noc_pkg::slice_req_t o_l2,
  input wire yang_noc_pkg::slice_rsp_t i_l2,
  output logic o_pf_retire
);
  import yang_noc_pkg::req_t;
  import yang_noc_pkg::rsp_t;
  req_t mem, atom;
  logic is_atom, mem_busy, atom_busy, mem_space, atom_space;
  logic mem_put, atom_put, mem_valid, atom_valid, mem_take;
  assign is_atom = i_req.hdr.kind == yang_noc_pkg::AT;
  assign o_req_ready = is_atom ? (atom_space && !mem_busy) : (mem_space && !atom_busy);
  assign mem_put = i_req_valid && !is_atom && !atom_busy;
  assign atom_put = i_req_valid && is_atom && !mem_busy;
  yang_line_queue #(.DEPTH(MEM_DEPTH)) u_mem_fifo (
    .clk(clk),.rst_n(rst_n),.i_valid(mem_put),.o_ready(mem_space),.i_data(i_req),
    .o_conflict(mem_busy),.o_valid(mem_valid),.i_ready(mem_take),.o_data(mem)
  );
  yang_line_queue #(.DEPTH(ATOM_DEPTH)) u_atom_fifo (
    .clk(clk),.rst_n(rst_n),.i_valid(atom_put),.o_ready(atom_space),.i_data(i_req),
    .o_conflict(atom_busy),.o_valid(atom_valid),.i_ready(i_l2.atom_ready),.o_data(atom)
  );

  // Hold the packed write until BOTH halves have transferred, in either order.
  logic aw_sent_q, w_sent_q, write, prefetch, writing;
  logic [2:0] client;
  logic [1:0] mem_hint;
  assign write = mem.hdr.kind == yang_noc_pkg::WR;
  assign prefetch = mem.hdr.kind == yang_noc_pkg::PF;
  assign writing = mem_valid && write;
  assign mem_take = write ? ((aw_sent_q || i_l2.awready) && (w_sent_q || i_l2.wready))
                          : i_l2.arready;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aw_sent_q <= 1'b0;
      w_sent_q <= 1'b0;
    end else begin
      aw_sent_q <= writing && !mem_take && (aw_sent_q || i_l2.awready);
      w_sent_q <= writing && !mem_take && (w_sent_q || i_l2.wready);
    end
  end
  assign client = {1'b0, prefetch ? mem.hdr.gid[9:8] : mem.hdr.gid[11:10]};
  assign mem_hint = prefetch ? 2'b10 : yang_noc_pkg::hint(mem.ctrl.evict,HINT_LU,HINT_NA);
  assign o_l2.arvalid = mem_valid && !write;
  assign o_l2.arid = mem.hdr.gid;
  assign o_l2.araddr = mem.ctrl.pa;
  assign o_l2.arlen = 8'd0;
  assign o_l2.arsize = 3'd5;
  assign o_l2.arburst = 2'b01;
  assign o_l2.aruser = {client, mem.ctrl.policy, prefetch, mem_hint};
  assign o_l2.awvalid = writing && !aw_sent_q;
  assign o_l2.awid = mem.hdr.gid;
  assign o_l2.awaddr = mem.ctrl.pa;
  assign o_l2.awlen = 8'd0;
  assign o_l2.awsize = 3'd5;
  assign o_l2.awburst = 2'b01;
  assign o_l2.awuser = {client, mem.ctrl.policy, mem_hint};
  assign o_l2.wvalid = writing && !w_sent_q;
  assign o_l2.wdata = mem.data;
  assign o_l2.wstrb = mem.mask;
  assign o_l2.wlast = 1'b1;

  // E32 b32: the opaque 16-bit echo key also carries the word offset.
  // No opcode translation, lane expansion or transaction remapping.
  assign o_l2.atom_valid = atom_valid;
  assign o_l2.atom_req = {atom.ctrl.pa[4:2], atom.hdr.gid, atom.ctrl.pa,
                         8'b0, 3'b0, atom.ctrl.atomic_op, 3'd4, atom.ctrl.sem[0],
                         atom.ctrl.scope, atom.ctrl.evict, !atom.ctrl.return_enable,
                         32'b0, atom.data[31:0], 32'b0, atom.data[63:32]};

  // Separate R/B/atomic sinks, with a locking RR on the shared response link.
  logic pf_rsp;
  logic [2:0] rx_valid, rx_ready, tx_valid, tx_ready;
  rsp_t [2:0] rx_data, tx_data;
  assign pf_rsp = i_l2.rvalid && i_l2.rid[11:10] == yang_noc_pkg::CID_PF;
  assign o_l2.rready = rst_n && (pf_rsp || rx_ready[0]);
  assign o_pf_retire = i_l2.rvalid && o_l2.rready && pf_rsp;
  assign rx_valid[0] = i_l2.rvalid && !pf_rsp;
  assign rx_data[0].hdr = yang_noc_pkg::response_header(SLICE, i_l2.rid, yang_noc_pkg::DATA,
                        {1'b0, i_l2.rresp, 3'd0, (i_l2.rresp == 2'b00), 1'b0});
  assign rx_data[0].data = i_l2.rdata;
  assign o_l2.bready = rst_n && rx_ready[1];
  assign rx_valid[1] = i_l2.bvalid;
  assign rx_data[1].hdr = yang_noc_pkg::response_header(SLICE, i_l2.bid, yang_noc_pkg::ACK,
                        {1'b0,i_l2.bresp,5'b0});
  assign rx_data[1].data = '0;
  assign o_l2.atom_ready = rst_n && rx_ready[2];
  assign rx_valid[2] = i_l2.atom_valid;
  assign rx_data[2].hdr = yang_noc_pkg::response_header(SLICE, i_l2.atom_rsp[82:70],
                        yang_noc_pkg::AT_RSP, {i_l2.atom_rsp[69:67],i_l2.atom_rsp[85:83],
                        i_l2.atom_rsp[66],i_l2.atom_rsp[1]});
  assign rx_data[2].data = {223'b0,i_l2.atom_rsp[0],i_l2.atom_rsp[33:2]};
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
endmodule
`default_nettype wire
