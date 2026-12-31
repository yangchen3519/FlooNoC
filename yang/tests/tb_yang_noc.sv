`timescale 1ns/1ps
`default_nettype none
// Standalone transport test. Each slice emulates single-beat AXI and E32
// responses, not cache execution. Tags can repeat at different clients.
module tb_yang_noc;
  import yang_noc_pkg::*;
  logic clk, rst_n, hold_new, idle;
  logic [5:0] v, rr;
  wire [5:0] ready, rv;
  // Reference transactions use byte addresses independent of the DUT format.
  typedef struct packed {
    logic [9:0] tag;
    logic [1:0] kind;
    logic [39:0] pa;
    logic [1:0] policy;
    logic [2:0] evict;
    logic [3:0] atomic_op;
    logic return_enable;
    logic [31:0] mask;
    logic [255:0] data;
  } txn_t;
  // Test-only snapshots of the flat slice pins for the scoreboard.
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
  } slice_outputs_t;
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
  } slice_inputs_t;

  txn_t [5:0] req;
  wire l1d_rsp_t [5:0] rsp;
  // Check the flat contract independently of the DUT's packed declarations.
  wire [1:0][347:0] dreq;
  for (genvar s=0;s<2;s++) begin : g_data
    localparam int D=3*s;
    assign dreq[s]={req[D].tag,req[D].kind,req[D].pa[39:5],
                    req[D].policy,req[D].evict,req[D].mask,
                    req[D].pa[4:2],req[D].atomic_op,
                    req[D].return_enable,req[D].data};
  end
  wire [1:0][44:0] ireq;
  wire [1:0][266:0] irsp;
  for (genvar s=0;s<2;s++) begin : g_ifetch
    localparam int I=3*s+1;
    assign ireq[s]={req[I].tag,req[I].pa[39:5]};
    // Retain every bit of the compact response in the shared scoreboard.
    assign rsp[I]={irsp[s][266:257],DATA,2'b00,irsp[s][256],3'b0,
                   !irsp[s][256],2'b00,irsp[s][255:0]};
  end
  wire [1:0][339:0] treq;
  wire [1:0][266:0] trsp;
  for (genvar s=0;s<2;s++) begin : g_tma
    localparam int T=3*s+2;
    assign treq[s]={req[T].tag,req[T].kind,req[T].pa[39:5],
                    req[T].policy,req[T].evict,req[T].mask,req[T].data};
    assign rsp[T]={trsp[s][266:257],2'b00,2'b00,trsp[s][256],6'b0,trsp[s][255:0]};
  end
  wire slice_outputs_t [3:0] l2;
  slice_inputs_t [3:0] ret;
  yang_noc dut (
    .clk(clk),.rst_n(rst_n),.i_hold_new(hold_new),.o_idle(idle),
    .i_l1d_req_valid({v[3],v[0]}),.o_l1d_req_ready({ready[3],ready[0]}),
    .i_l1d_req(dreq),
    .o_l1d_rsp_valid({rv[3],rv[0]}),.i_l1d_rsp_ready({rr[3],rr[0]}),
    .o_l1d_rsp({rsp[3],rsp[0]}),
    .i_l1i_req_valid({v[4],v[1]}),.o_l1i_req_ready({ready[4],ready[1]}),
    .i_l1i_req(ireq),
    .o_l1i_rsp_valid({rv[4],rv[1]}),.i_l1i_rsp_ready({rr[4],rr[1]}),
    .o_l1i_rsp(irsp),
    .i_tma_req_valid({v[5],v[2]}),.o_tma_req_ready({ready[5],ready[2]}),
    .i_tma_req(treq),
    .o_tma_rsp_valid({rv[5],rv[2]}),.i_tma_rsp_ready({rr[5],rr[2]}),
    .o_tma_rsp(trsp),
    .o_s_arvalid({l2[3].arvalid,l2[2].arvalid,l2[1].arvalid,l2[0].arvalid}),
    .i_s_arready({ret[3].arready,ret[2].arready,ret[1].arready,ret[0].arready}),
    .o_s_arid({l2[3].arid,l2[2].arid,l2[1].arid,l2[0].arid}),
    .o_s_araddr({l2[3].araddr,l2[2].araddr,l2[1].araddr,l2[0].araddr}),
    .o_s_arlen({l2[3].arlen,l2[2].arlen,l2[1].arlen,l2[0].arlen}),
    .o_s_arsize({l2[3].arsize,l2[2].arsize,l2[1].arsize,l2[0].arsize}),
    .o_s_arburst({l2[3].arburst,l2[2].arburst,l2[1].arburst,l2[0].arburst}),
    .o_s_aruser({l2[3].aruser,l2[2].aruser,l2[1].aruser,l2[0].aruser}),
    .i_s_rvalid({ret[3].rvalid,ret[2].rvalid,ret[1].rvalid,ret[0].rvalid}),
    .o_s_rready({l2[3].rready,l2[2].rready,l2[1].rready,l2[0].rready}),
    .i_s_rid({ret[3].rid,ret[2].rid,ret[1].rid,ret[0].rid}),
    .i_s_rdata({ret[3].rdata,ret[2].rdata,ret[1].rdata,ret[0].rdata}),
    .i_s_rresp({ret[3].rresp,ret[2].rresp,ret[1].rresp,ret[0].rresp}),
    .i_s_rlast({ret[3].rlast,ret[2].rlast,ret[1].rlast,ret[0].rlast}),
    .o_s_awvalid({l2[3].awvalid,l2[2].awvalid,l2[1].awvalid,l2[0].awvalid}),
    .i_s_awready({ret[3].awready,ret[2].awready,ret[1].awready,ret[0].awready}),
    .o_s_awid({l2[3].awid,l2[2].awid,l2[1].awid,l2[0].awid}),
    .o_s_awaddr({l2[3].awaddr,l2[2].awaddr,l2[1].awaddr,l2[0].awaddr}),
    .o_s_awlen({l2[3].awlen,l2[2].awlen,l2[1].awlen,l2[0].awlen}),
    .o_s_awsize({l2[3].awsize,l2[2].awsize,l2[1].awsize,l2[0].awsize}),
    .o_s_awburst({l2[3].awburst,l2[2].awburst,l2[1].awburst,l2[0].awburst}),
    .o_s_awuser({l2[3].awuser,l2[2].awuser,l2[1].awuser,l2[0].awuser}),
    .o_s_wvalid({l2[3].wvalid,l2[2].wvalid,l2[1].wvalid,l2[0].wvalid}),
    .i_s_wready({ret[3].wready,ret[2].wready,ret[1].wready,ret[0].wready}),
    .o_s_wdata({l2[3].wdata,l2[2].wdata,l2[1].wdata,l2[0].wdata}),
    .o_s_wstrb({l2[3].wstrb,l2[2].wstrb,l2[1].wstrb,l2[0].wstrb}),
    .o_s_wlast({l2[3].wlast,l2[2].wlast,l2[1].wlast,l2[0].wlast}),
    .i_s_bvalid({ret[3].bvalid,ret[2].bvalid,ret[1].bvalid,ret[0].bvalid}),
    .o_s_bready({l2[3].bready,l2[2].bready,l2[1].bready,l2[0].bready}),
    .i_s_bid({ret[3].bid,ret[2].bid,ret[1].bid,ret[0].bid}),
    .i_s_bresp({ret[3].bresp,ret[2].bresp,ret[1].bresp,ret[0].bresp}),
    .o_s_atom_req_valid({l2[3].atom_valid,l2[2].atom_valid,l2[1].atom_valid,l2[0].atom_valid}),
    .i_s_atom_req_ready({ret[3].atom_ready,ret[2].atom_ready,ret[1].atom_ready,ret[0].atom_ready}),
    .o_s_atom_req({l2[3].atom_req,l2[2].atom_req,l2[1].atom_req,l2[0].atom_req}),
    .i_s_atom_rsp_valid({ret[3].atom_valid,ret[2].atom_valid,ret[1].atom_valid,ret[0].atom_valid}),
    .o_s_atom_rsp_ready({l2[3].atom_ready,l2[2].atom_ready,l2[1].atom_ready,l2[0].atom_ready}),
    .i_s_atom_rsp({ret[3].atom_rsp,ret[2].atom_rsp,ret[1].atom_rsp,ret[0].atom_rsp})
  );

  integer tick, accepted, completed, pf_in, pf_out, num_at, aw_first, w_first;
  integer sent[0:5], target[0:5];
  integer phase, phase_start, consecutive, peak, drained;
  logic [31:0] rnd;
  logic [15:0] paths;
  logic [5:0] rsp_stall;
  l1d_rsp_t [5:0] held;
  logic [8191:0] busy, seen;
  txn_t expected [0:8191];
  logic [3:0] got_aw, got_w, have_atom;
  slice_outputs_t [3:0] old, saved_aw, saved_w;
  slice_inputs_t [3:0] old_ret;
  logic [3:0] rd_stall, aw_stall, w_stall, at_stall;
  integer saw_error, no_value, read_run, read_peak, max_wait;
  integer waiting[0:5];
  integer hazard_stage;
  integer tma_ok, tma_err, descriptors;
  logic [1:0] tma_rx_stall;
  bit [1023:0] tma_tag_seen [0:1];
  integer ifetch_run, ifetch_peak, ifetch_ok, ifetch_err;
  logic [1:0] ifetch_tx_stall, ifetch_rx_stall, di_together, ifetch_reordered;
  logic [1:0][31:0] mask_seen;
  logic [1:0][159:0] e32_seen;

  // Expected physical hint for the default LU/NA mapping.
  function automatic logic [1:0] ref_hint(input logic [2:0] evict);
    case (evict)
      0,3: return 2'b01;
      1:   return 2'b10;
      2:   return 2'b11;
      default: return 2'b00;
    endcase
  endfunction

  // Independent reference uses the expanded two-stage L2 equation.
  function automatic integer ref_slice(input logic [39:0] pa);
    logic [22:0] t;
    logic [7:0] g;
    logic [1:0] s;
    t=pa[39:17];
    g=pa[16:9] ^ {^(t & 23'h202),^(t & 23'h104),^(t & 23'h88),^(t & 23'h42),
                  ^(t & 23'h820),^(t & 23'h11),^(t & 23'h2008),^(t & 23'h1004)};
    s=pa[8:7] ^ {^({t,g}&31'h2228),^({t,g}&31'h40144)};
    return int'(s);
  endfunction
  function automatic gid_t key(input integer c, input logic [9:0] tag);
    logic [1:0] cid;
    cid=(c%3==0)?2'd1:(c%3==1)?2'd3:2'd2;
    return {c>=3,cid,tag};
  endfunction
  function automatic logic [255:0] pattern(input gid_t id, input logic [39:0] pa);
    return {4{11'h523,id,pa}};
  endfunction
  function automatic txn_t stimulus(input integer c, input integer i);
    txn_t x;
    integer port, d;
    x='0;
    port=(c/3)*2+(c%3==2 ? 1:0);
    d=(port+i/4)%4;
    x.kind=RD;
    x.pa=(d<<7) | ((i%4)<<5);
    x.evict=1;
    if (phase==1 || phase==4 || phase==6) begin
      x.kind=phase==1 ? WR : RD;
      x.pa=(port<<7) | ((i%4)<<5);
    end
    if (phase==2) begin
      x.pa=(40'hc9327_89a20 * (i+1) + c*32);
      if (c%3!=1) begin
        case ((i+c)%8)
          0,4: x.kind=WR;
          1: x.kind=PF;
          3,5: x.kind=c%3==0 ? AT : RD;
          default: x.kind=RD;
        endcase
      end
    end
    if (phase==5) x.pa=40'h1234567800 | ((i%4)<<5);
    if (phase==7) x.pa=40'hffffffff80 | ((i%4)<<5);
    if (phase==8) x.pa=40'(port+i)<<7;
    if (phase==9) begin
      x.kind=AT;
      x.pa=40'hffffffffe0 - (40'(i)<<5);
    end
    if (phase==10) begin
      x.kind=i[0] ? WR : RD;
      x.pa=40'h8000000000 | (40'(i)<<5);
      x.policy={1'b0,i[1]};
      x.evict=3'((i/4)%6);
    end
    if (phase==3) begin
      x.pa=40'h4000;
      x.kind=(i==0 || i==2) ? AT : (i==1 ? WR : RD);
    end
    if (x.kind==AT) begin
      x.pa[4:2]=i%8;
      x.atomic_op=(i%8==3) ? 11 : 0;
      x.return_enable=(i%8!=5);
      if (phase==9) begin
        x.atomic_op=4'(i/16 + (i>=80 ? 2 : 0));
        x.return_enable=i[3];
      end
    end
    if (x.kind==PF) x.evict=0;
    x.tag = (c%3==0) ? (i*4+(x.kind==RD ? x.pa[6:5] : 0)) : i;
    if (phase==6) x.tag=960+i;
    if (phase==7) x.tag=1023-i;
    x.data = {8{32'hb00c0000+32'(c*1024+i)}};
    x.data[63:32]=32'h12340000+i;
    x.mask = 32'h5555ffff ^ i;
    if (c%3==0) begin
      if (x.kind!=WR) x.mask='0;
      if (x.kind==RD || x.kind==PF) x.data='0;
      if (x.kind==PF) x.evict=1;
      if (x.kind==AT) begin
        x.data[255:64]='0;
        if (x.atomic_op!=11) x.data[63:32]='0;
      end
      if (phase==9) x.tag=10'((96+i)*4);
      if (phase==10) begin
        x.tag[9:2]=8'(192+i);
        if (x.kind==WR) x.mask=32'b1 << (i/2);
      end
    end
    if (c%3==2) begin
      // Mirror the producer's read/write slot encoding, independent of the DUT.
      x.tag = (x.kind==PF) ? 10'b0 : {x.kind==WR,i[8:0]};
      if (phase==11) begin
        x.policy=0;
        case (i%4)
          0: begin x.kind=RD; x.tag={8'hfc,i[3:2]}; end
          1: begin x.kind=WR; x.tag=10'h340+10'(i/4); x.policy=1; end
          2: begin x.kind=RD; x.tag=10'h19f-10'(i/4); x.policy=1; end
          3: begin x.kind=PF; x.tag=0; end
        endcase
      end
      if (phase==12) begin
        x.kind=i[0] ? WR : RD;
        x.tag={i[0],i[9:1]};
      end
      if (phase==13) begin
        x.kind=TMA_REDUCE; x.tag={6'h3e,i[3:0]};
      end
      if (x.kind==RD || x.kind==PF) begin x.mask='0; x.data='0; end
      if (x.kind==TMA_REDUCE) x.mask=32'h0000_00ff;
    end
    return x;
  endfunction

  task automatic check_route(input integer s,input gid_t id,input logic [39:0] pa,
                             input logic [1:0] kind);
    integer port;
    if (ref_slice(pa)!=s) $fatal(1,"wrong slice pa=%h s=%d",pa,s);
    if (!busy[id] || seen[id] || expected[id].pa!==pa || expected[id].kind!==kind)
      $fatal(1,"unexpected L2 access %h id=%h kind=%d",pa,id,kind);
    seen[id]=1;
    port=2*id[12]+(id[11:10]==CID_T);
    paths[4*port+s]=1;
    if (phase==3) begin
      if (id[9:2] != hazard_stage) $fatal(1,"same-line overtaking");
      hazard_stage++;
    end
  endtask

  task automatic step;
    logic [5:0] fire;
    integer c,s,arrival,returned;
    gid_t id;
    slice_outputs_t a;
    slice_inputs_t b;
    txn_t x;
    logic [3:0] stall;
    logic [1:0] code;
    tick++;
    if (tick>12000) $fatal(1,"timeout phase=%0d in=%0d out=%0d",phase,accepted,completed);
    rnd={rnd[30:0],rnd[31]^rnd[21]^rnd[1]^rnd[0]};
    for (c=0;c<6;c++) begin
      if (!v[c] && sent[c]<target[c]) begin
        v[c]=1; req[c]=stimulus(c,sent[c]);
      end
      rr[c]=(phase!=2 || (rnd[c] || rnd[c+8]));
      if (phase==11 && c%3==2) rr[c]=(tick-phase_start>18);
    end
    for (s=0;s<4;s++) begin
      stall=(phase==2) ? rnd[4*s+:4] : 4'b0;
      ret[s].arready=(!ret[s].rvalid || l2[s].rready) && !stall[0];
      // Delay the first line of each SM independently of the second line.
      if (phase==8 && s%2==0 && tick-phase_start<=20) ret[s].arready=0;
      ret[s].awready=(!ret[s].bvalid || l2[s].bready) && !stall[1] && !got_aw[s];
      ret[s].wready=(!ret[s].bvalid || l2[s].bready) && !stall[2] && !got_w[s];
      ret[s].atom_ready=have_atom[s] && (!ret[s].atom_valid || l2[s].atom_ready)
                       && !stall[3] && (phase!=3 || tick-phase_start>18);
    end
    #4;
    fire=v & ready;
    for (int sm=0;sm<2;sm++) begin
      if (v[3*sm+1] && !ready[3*sm+1]) ifetch_tx_stall[sm]=1;
      if (rv[3*sm+1] && !rr[3*sm+1]) ifetch_rx_stall[sm]=1;
      if (fire[3*sm] && fire[3*sm+1]) di_together[sm]=1;
      if (rv[3*sm+2] && !rr[3*sm+2]) tma_rx_stall[sm]=1;
    end
    returned=0;
    if (phase==5) begin
      for (c=0;c<6;c++) begin
        if (v[c] && !ready[c]) waiting[c]++; else waiting[c]=0;
        if(waiting[c]>max_wait) max_wait=waiting[c];
      end
    end
    if (hold_new && |ready) $fatal(1,"admission during drain");
    for (c=0;c<6;c++) begin
      if (fire[c]) begin
        id=key(c,req[c].tag);
        if (req[c].kind==PF) pf_in++;
        else begin
          if (busy[id]) $fatal(1,"source tag reused");
          busy[id]=1;seen[id]=0;expected[id]=req[c];
        end
        sent[c]++;accepted++;
      end
      if (rsp_stall[c] && (!rv[c] || rsp[c]!==held[c])) $fatal(1,"unstable client response");
      held[c]=rsp[c];rsp_stall[c]=rv[c] && !rr[c];
      if (rv[c] && rr[c]) begin
        id=key(c,rsp[c].tag);x=expected[id];
        if (!busy[id] || !seen[id])
          $fatal(1,"bad retirement %h at %d",id,tick);
        busy[id]=0;completed++;returned++;
        code=(phase==2 && id[4]) ? 2'b10 : 2'b00;
        if (c%3==1) begin
          if (phase==7) code=x.pa[6:5];
          if (phase==8 && id[9:0]==1 && busy[key(c,10'd0)])
            ifetch_reordered[c/3]=1;
          if (irsp[c/3][256] !== (code!=0)) $fatal(1,"L1I error flag %h",id);
          if (code==0) begin
            if (irsp[c/3][255:0]!==pattern(id,x.pa)) $fatal(1,"L1I data %h",id);
            ifetch_ok++;
          end else ifetch_err++;
        end else if (c%3==2) begin
          if (trsp[c/3][256] !== (code!=0)) $fatal(1,"TMA status id=%h",id);
          if (code!=0) tma_err++; else tma_ok++;
          if (x.kind==RD && code==0 && trsp[c/3][255:0]!==pattern(id,x.pa))
            $fatal(1,"TMA data id=%h",id);
          if (x.kind==RD && id[9:2]==8'hfc) descriptors++;
          tma_tag_seen[c/3][id[9:0]]=1;
        end else if (x.kind==AT) begin
          if (rsp[c].kind!==AT_RSP || rsp[c].word_offset!==x.pa[4:2] ||
              rsp[c].status!==0 || rsp[c].data_valid!==x.return_enable ||
              rsp[c].did_write!==1 || rsp[c].cas_success!==(x.atomic_op==11) ||
              rsp[c].data[31:0] !== (x.return_enable ? 32'h98761234 : 32'b0))
            $fatal(1,"atomic response %h",id);
        end else begin
          if (rsp[c].status!=={1'b0,code}) $fatal(1,"status %h",id);
          if (code!=0) saw_error++;
          if (x.kind==WR && rsp[c].kind!==ACK) $fatal(1,"bad ACK");
          if (x.kind==RD && (rsp[c].kind!==DATA ||
              rsp[c].data!==pattern(id,x.pa))) $fatal(1,"read data %h",id);
        end
      end
    end
    arrival=0;
    for (s=0;s<4;s++) begin
      a=l2[s];b=ret[s];
      if (rd_stall[s] && (!a.arvalid || a.arid!==old[s].arid || a.araddr!==old[s].araddr))
        $fatal(1,"unstable AR");
      if (aw_stall[s] && (!a.awvalid || a.awid!==old[s].awid || a.awaddr!==old[s].awaddr))
        $fatal(1,"unstable AW");
      if (w_stall[s] && (!a.wvalid || a.wdata!==old[s].wdata || a.wstrb!==old[s].wstrb))
        $fatal(1,"unstable W");
      if (at_stall[s] && (!a.atom_valid || a.atom_req!==old[s].atom_req)) $fatal(1,"unstable AT");
      rd_stall[s]=a.arvalid && !b.arready;
      aw_stall[s]=a.awvalid && !b.awready;
      w_stall[s]=a.wvalid && !b.wready;
      at_stall[s]=a.atom_valid && !b.atom_ready;
      old[s]=a;
    end
    old_ret=ret;
    clk=1;
    #1;
    v=v & ~fire;
    for (s=0;s<4;s++) begin
      a=old[s]; b=old_ret[s];
      if (b.rvalid && a.rready) begin
        if (b.rid[11:10]==0) begin pf_out++;completed++;end
        ret[s].rvalid=0;
      end
      if (b.bvalid && a.bready) ret[s].bvalid=0;
      if (b.atom_valid && a.atom_ready) ret[s].atom_valid=0;
      if (a.arvalid && b.arready) begin
        id=a.arid;
        if (a.arlen!=0 || a.arsize!=5 || a.arburst!=1) $fatal(1,"bad AR");
        if (id[11:10]==0) begin
          if (a.aruser!=={1'b0,id[9:8],2'b00,1'b1,2'b10} || ref_slice(a.araddr)!=s)
            $fatal(1,"bad PF");
        end else begin
          check_route(s,id,a.araddr,RD);
          x=expected[id];
          if (a.aruser!=={1'b0,id[11:10],x.policy,1'b0,ref_hint(x.evict)})
            $fatal(1,"ARUSER");
        end
        ret[s].rvalid=1;ret[s].rlast=1;ret[s].rid=id;
        ret[s].rdata=pattern(id,a.araddr);
        ret[s].rresp=(phase==7) ? a.araddr[6:5] :
                     (phase==2 && id[4]) ? 2'b10 : 2'b00;
      end
      if (a.awvalid && b.awready) begin
        if (!a.wvalid || !b.wready) aw_first++;
        if (got_aw[s]) $fatal(1,"duplicate AW");
        saved_aw[s]=a;got_aw[s]=1;
      end
      if (a.wvalid && b.wready) begin
        if (!a.awvalid || !b.awready) w_first++;
        if (got_w[s] || !a.wlast) $fatal(1,"duplicate W or no LAST");
        saved_w[s]=a;got_w[s]=1;
      end
      if (got_aw[s] && got_w[s]) begin
        id=saved_aw[s].awid;
        check_route(s,id,saved_aw[s].awaddr,WR);
        x=expected[id];
        if (saved_w[s].wdata!==x.data || saved_w[s].wstrb!==x.mask ||
            saved_aw[s].awlen!=0 || saved_aw[s].awsize!=5 || saved_aw[s].awburst!=1 ||
            saved_aw[s].awuser!=={1'b0,id[11:10],x.policy,ref_hint(x.evict)})
          $fatal(1,"bad write %h",id);
        if (phase==10) mask_seen[id[12]] |= saved_w[s].wstrb;
        got_aw[s]=0;got_w[s]=0;arrival++;
        ret[s].bvalid=1;ret[s].bid=id;
        ret[s].bresp=(phase==2 && id[4]) ? 2'b10 : 2'b00;
      end
      have_atom[s]=a.atom_valid && !b.atom_ready;
      if (a.atom_valid && b.atom_ready) begin
        id=a.atom_req[206:194];x=expected[id];
        if (id[11:10]!=CID_D) $fatal(1,"non-L1D request reached E32");
        check_route(s,id,a.atom_req[193:154],AT);
        if (a.atom_req[209:207]!==x.pa[4:2] ||
            a.atom_req[153:129]!=={11'b0,x.atomic_op,3'd4,1'b0,3'd3,3'd1} ||
            a.atom_req[127:64]!=={32'b0,x.data[31:0]} || a.atom_req[63:0]!=={32'b0,x.data[63:32]} ||
            a.atom_req[128]!==!x.return_enable) $fatal(1,"bad E32");
        if (phase==9) begin
          integer op_idx;
          op_idx=int'(a.atom_req[142:139]);
          if (op_idx>=7) op_idx-=2;
          e32_seen[id[12]][16*op_idx+int'({!a.atom_req[128],a.atom_req[209:207]})]=1;
        end
        num_at++;if (a.atom_req[128]) no_value++;
        ret[s].atom_valid=1;
        ret[s].atom_rsp={a.atom_req[209:194],3'b0,x.return_enable,
                         x.return_enable ? 64'h98761234 : 64'b0,
                         x.atomic_op==11,1'b1};
      end
    end
    if (phase==4) begin
      read_run=(returned==4)?read_run+1:0;
      if(read_run>read_peak) read_peak=read_run;
    end
    if (phase==6) begin
      ifetch_run=(returned==2)?ifetch_run+1:0;
      if (ifetch_run>ifetch_peak) ifetch_peak=ifetch_run;
    end
    if (phase==1) begin
      consecutive=(arrival==4)?consecutive+1:0;
      if (consecutive>peak) peak=consecutive;
    end
    if (idle && (completed!=accepted)) $fatal(1,"false idle");
    #5;clk=0;
  endtask

  initial begin
    clk=0;rst_n=0;v=0;rr=0;req='0;ret='0;hold_new=0;
    tick=0;accepted=0;completed=0;pf_in=0;pf_out=0;num_at=0;
    aw_first=0;w_first=0;rnd=32'h1374c0de;paths=0;busy='0;seen='0;
    got_aw=0;got_w=0;have_atom=0;rd_stall=0;aw_stall=0;w_stall=0;at_stall=0;
    peak=0;consecutive=0;no_value=0;saw_error=0;hazard_stage=0;rsp_stall=0;
    repeat(4) begin #5;clk=1;#5;clk=0;end
    read_run=0;read_peak=0;max_wait=0;
    rst_n=1;#5;clk=1;#5;clk=0;
    ifetch_run=0;ifetch_peak=0;ifetch_ok=0;ifetch_err=0;
    ifetch_tx_stall=0;ifetch_rx_stall=0;di_together=0;ifetch_reordered=0;
    mask_seen='0;e32_seen='0;
    tma_ok=0;tma_err=0;descriptors=0;tma_rx_stall='0;
    // Match the TMA slot decoder for all 4096 kind/tag pairs, including
    // reserved gaps, wrong-kind uses and ignored prefetch tags.
`ifndef SYNTHESIS
    for (int t=0;t<1024;t++) begin
      if (dut.tma_tag_valid(RD,t[9:0]) !== ((!t[9] && t[8:0]<416) || t[9:2]==8'hfc) ||
          dut.tma_tag_valid(WR,t[9:0]) !== (t[9] && t[8:0]<416) ||
          dut.tma_tag_valid(TMA_REDUCE,t[9:0]) !== (t[9:4]==6'h3e) ||
          dut.tma_tag_valid(PF,t[9:0]) !== 1'b1)
        $fatal(1,"TMA kind/tag contract %h",t[9:0]);
    end
`endif
    for (phase=0;phase<13;phase++) begin
      phase_start=tick;hold_new=0;
      for (integer j=0;j<6;j++) begin
        sent[j]=0;waiting[j]=0;
        case(phase)
          0: target[j]=16;
          1: target[j]=(j%3==1)?0:48;
          2: target[j]=192;
          3: target[j]=(j==0)?4:0;
          4: target[j]=(j%3==1)?0:64;
          5: target[j]=48;
          6: target[j]=(j%3==1)?64:0; // both instruction ports at full rate
          7: target[j]=(j%3==1)?4:0;  // last PA40 line, reversed tags, every RRESP
          8: target[j]=(j%3==1)?2:0;  // require tag 1 before tag 0 on each SM
          9: target[j]=(j%3==0)?160:0; // 10 E32 ops x 8 offsets x return/discard
         10: target[j]=(j%3==0)?64:0;  // each WSTRB bit, policy and hint
         11: target[j]=(j%3==2)?16:0;  // descriptor, write, read, posted prefetch
         12: target[j]=(j%3==2)?2*416:0; // all read and write slots per SM
        endcase
      end
      drained=0;
      while (!drained) begin
        step();
        drained=1;
        for(integer j=0;j<6;j++) if (sent[j]<target[j]) drained=0;
      end
      hold_new=1;
      do step(); while(!idle);
      if (phase==4 && read_peak!=64) $fatal(1,"read rate, peak=%0d",read_peak);
      if (phase==5) begin
        // While paused, offer a new L1D read and hold it stable until resume.
        v[0]=1;req[0]=stimulus(0,49);repeat(3) step();
        if(!idle || !v[0]) $fatal(1,"stop failed");
        hold_new=0;step();
        if(v[0]) $fatal(1,"resume failed");
        hold_new=1;do step(); while(!idle);
      end
      if (|busy || completed!=accepted || pf_in!=pf_out || |got_aw || |got_w)
        $fatal(1,"missing transaction");
      if (phase==0 && paths!==16'hffff) $fatal(1,"missing route");
      if (phase==1 && peak!=48) $fatal(1,"write rate, peak=%0d",peak);
      $display("phase=%0d cycles=%0d accepted=%0d completed=%0d",phase,tick-phase_start,accepted,completed);
    end
    if (!aw_first || !w_first || !num_at || !no_value || !saw_error || !pf_out || hazard_stage!=4)
      $fatal(1,"coverage");
    $display("L1I peak_cycles=%0d ok=%0d err=%0d tx_stall=%b rx_stall=%b DI=%b reordered=%b",
             ifetch_peak,ifetch_ok,ifetch_err,ifetch_tx_stall,ifetch_rx_stall,di_together,ifetch_reordered);
    if (ifetch_peak!=64 || !ifetch_err || !ifetch_ok || !(&ifetch_reordered) ||
        !(&ifetch_tx_stall) || !(&ifetch_rx_stall) || !(&di_together)) $fatal(1,"L1I coverage");
    if (mask_seen!=='1 || e32_seen!=='1) $fatal(1,"missing L1D mask or E32 combinations");
    $display("L1D both SMs: 32 byte enables and 160 E32 combinations per SM");
    if (!tma_ok || !tma_err || descriptors!=8 || !(&tma_rx_stall))
      $fatal(1,"TMA coverage");
    for (int sm=0;sm<2;sm++) begin
      if (!(&tma_tag_seen[sm][10'h19f:10'h000]) || !(&tma_tag_seen[sm][10'h39f:10'h200]) ||
          !(&tma_tag_seen[sm][10'h3f3:10'h3f0]) || $countones(tma_tag_seen[sm])!=836)
        $fatal(1,"Incomplete TMA tag echo coverage SM%0d",sm);
    end
    // Present unsupported Reduce on both ports after drain and keep the
    // transactions asserted until the test ends. No take or fake response.
    hold_new=0;
    req[2]=stimulus(2,0);req[5]=stimulus(5,15);
    v[2]=1;v[5]=1;
    repeat(16) begin
      step();
      if (!v[2] || !v[5] || rv!='0 || !idle) $fatal(1,"Reduce admitted or acknowledged");
      for (int k=0;k<4;k++)
        if (l2[k].arvalid || l2[k].awvalid || l2[k].wvalid || l2[k].atom_valid)
          $fatal(1,"Reduce leaked to a slice");
    end
    $display("TMA ok=%0d errors=%0d descriptors=%0d echoed_tags_per_sm=836 reduce_blocked=2",tma_ok,tma_err,descriptors);
    $display("parallel_reads=%0d hotspot_max_input_wait=%0d",read_peak,max_wait);
    $display("YANG_NOC_PASS routes=%h parallel_writes=%0d atomic=%0d discard=%0d pf=%0d errors=%0d",
              paths,peak,num_at,no_value,pf_out,saw_error);
    $finish;
  end
endmodule
`default_nettype wire
