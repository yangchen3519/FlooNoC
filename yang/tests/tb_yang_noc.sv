`timescale 1ns/1ps
`default_nettype none
// Standalone transport test. Each slice emulates single-beat AXI and E32
// responses, not cache execution. Tags can repeat at different clients.
module tb_yang_noc;
  import yang_noc_pkg::*;
  logic clk, rst_n, hold_new, idle;
  logic [5:0] v, rr;
  wire [5:0] ready, rv;
  client_req_t [5:0] req;
  wire client_rsp_t [5:0] rsp;
  // Check the flat contract independently of the DUT's packed declarations.
  wire [1:0][347:0] dreq;
  for (genvar s=0;s<2;s++) begin : g_data
    localparam int D=3*s;
    assign dreq[s]={req[D].tag,req[D].kind,req[D].ctrl.pa[39:5],
                    req[D].ctrl.policy,req[D].ctrl.evict,req[D].mask,
                    req[D].ctrl.pa[4:2],req[D].ctrl.atomic_op,
                    req[D].ctrl.return_enable,req[D].data};
  end
  wire [1:0][44:0] ireq;
  wire [1:0][266:0] irsp;
  for (genvar s=0;s<2;s++) begin : g_ifetch
    localparam int I=3*s+1;
    assign ireq[s]={req[I].tag,req[I].ctrl.pa[39:5]};
    // Retain every bit of the compact response in the shared scoreboard.
    assign rsp[I]={irsp[s][266:257],DATA,2'b00,irsp[s][256],3'b0,
                   !irsp[s][256],2'b00,irsp[s][255:0]};
  end
  slice_req_t [3:0] l2;
  slice_rsp_t [3:0] ret;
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
    .i_tma_req({req[5],req[2]}),
    .o_tma_rsp_valid({rv[5],rv[2]}),.i_tma_rsp_ready({rr[5],rr[2]}),
    .o_tma_rsp({rsp[5],rsp[2]}),
    .o_l2(l2),.i_l2(ret)
  );

  integer tick, accepted, completed, pf_in, pf_out, num_at, aw_first, w_first;
  integer sent[0:5], target[0:5];
  integer phase, phase_start, consecutive, peak, drained;
  logic [31:0] rnd;
  logic [15:0] paths;
  logic [5:0] rsp_stall;
  client_rsp_t [5:0] held;
  logic [8191:0] busy, seen;
  client_req_t expected [0:8191];
  logic [3:0] got_aw, got_w, have_atom;
  slice_req_t [3:0] old, saved_aw, saved_w;
  slice_rsp_t [3:0] old_ret;
  logic [3:0] rd_stall, aw_stall, w_stall, at_stall;
  integer saw_error, no_value, read_run, read_peak, max_wait;
  integer waiting[0:5];
  integer hazard_stage;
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
  function automatic client_req_t stimulus(input integer c, input integer i);
    client_req_t x;
    integer port, d;
    x='0;
    port=(c/3)*2+(c%3==2 ? 1:0);
    d=(port+i/4)%4;
    x.kind=RD;
    x.ctrl.pa=(d<<7) | ((i%4)<<5);
    x.ctrl.evict=1; x.ctrl.size=5;
    if (phase==1 || phase==4 || phase==6) begin
      x.kind=phase==1 ? WR : RD;
      x.ctrl.pa=(port<<7) | ((i%4)<<5);
    end
    if (phase==2) begin
      x.ctrl.pa=(40'hc9327_89a20 * (i+1) + c*32);
      if (c%3!=1) begin
        case ((i+c)%8)
          0,4: x.kind=WR;
          1: x.kind=PF;
          3,5: x.kind=c%3==0 ? AT : RD;
          default: x.kind=RD;
        endcase
      end
    end
    if (phase==5) x.ctrl.pa=40'h1234567800 | ((i%4)<<5);
    if (phase==7) x.ctrl.pa=40'hffffffff80 | ((i%4)<<5);
    if (phase==8) x.ctrl.pa=40'(port+i)<<7;
    if (phase==9) begin
      x.kind=AT;
      x.ctrl.pa=40'hffffffffe0 - (40'(i)<<5);
    end
    if (phase==10) begin
      x.kind=i[0] ? WR : RD;
      x.ctrl.pa=40'h8000000000 | (40'(i)<<5);
      x.ctrl.policy={1'b0,i[1]};
      x.ctrl.evict=3'((i/4)%6);
    end
    if (phase==3) begin
      x.ctrl.pa=40'h4000;
      x.kind=(i==0 || i==2) ? AT : (i==1 ? WR : RD);
    end
    if (x.kind==AT) begin
      x.ctrl.pa[4:2]=i%8;
      x.ctrl.atomic_op=(i%8==3) ? 11 : 0;
      x.ctrl.sem=0; x.ctrl.scope=3; x.ctrl.size=2;
      x.ctrl.return_enable=(i%8!=5);
      if (phase==9) begin
        x.ctrl.atomic_op=4'(i/16 + (i>=80 ? 2 : 0));
        x.ctrl.return_enable=i[3];
      end
    end
    if (x.kind==PF) x.ctrl.evict=0;
    x.tag = (c%3==0) ? (i*4+(x.kind==RD ? x.ctrl.pa[6:5] : 0)) :
            ((c%3==2 && x.kind==WR) ? i+416 : i);
    if (phase==6) x.tag=960+i;
    if (phase==7) x.tag=1023-i;
    x.data = {8{32'hb00c0000+32'(c*1024+i)}};
    x.data[63:32]=32'h12340000+i;
    x.mask = 32'h5555ffff ^ i;
    if (c%3==0) begin
      if (x.kind!=WR) x.mask='0;
      if (x.kind==RD || x.kind==PF) x.data='0;
      if (x.kind==PF) x.ctrl.evict=1;
      if (x.kind==AT) begin
        x.data[255:64]='0;
        if (x.ctrl.atomic_op!=11) x.data[63:32]='0;
      end
      if (phase==9) x.tag=10'((96+i)*4);
      if (phase==10) begin
        x.tag[9:2]=8'(192+i);
        if (x.kind==WR) x.mask=32'b1 << (i/2);
      end
    end
    return x;
  endfunction

  task automatic check_route(input integer s,input gid_t id,input logic [39:0] pa,
                             input logic [1:0] kind);
    integer port;
    if (ref_slice(pa)!=s) $fatal(1,"wrong slice pa=%h s=%d",pa,s);
    if (!busy[id] || seen[id] || expected[id].ctrl.pa!==pa || expected[id].kind!==kind)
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
    slice_req_t a;
    slice_rsp_t b;
    client_req_t x;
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
        if (!busy[id] || !seen[id]) $fatal(1,"bad retirement %h at %d",id,tick);
        busy[id]=0;completed++;returned++;
        code=(phase==2 && id[4]) ? 2'b10 : 2'b00;
        if (c%3==1) begin
          if (phase==7) code=x.ctrl.pa[6:5];
          if (phase==8 && id[9:0]==1 && busy[key(c,10'd0)])
            ifetch_reordered[c/3]=1;
          if (irsp[c/3][256] !== (code!=0)) $fatal(1,"L1I error flag %h",id);
          if (code==0) begin
            if (irsp[c/3][255:0]!==pattern(id,x.ctrl.pa)) $fatal(1,"L1I data %h",id);
            ifetch_ok++;
          end else ifetch_err++;
        end else if (x.kind==AT) begin
          if (rsp[c].kind!==AT_RSP || rsp[c].word_offset!==x.ctrl.pa[4:2] ||
              rsp[c].status!==0 || rsp[c].data_valid!==x.ctrl.return_enable ||
              rsp[c].did_write!==1 || rsp[c].cas_success!==(x.ctrl.atomic_op==11) ||
              rsp[c].data[31:0] !== (x.ctrl.return_enable ? 32'h98761234 : 32'b0))
            $fatal(1,"atomic response %h",id);
        end else begin
          if (rsp[c].status!=={1'b0,code}) $fatal(1,"status %h",id);
          if (code!=0) saw_error++;
          if (x.kind==WR && rsp[c].kind!==ACK) $fatal(1,"bad ACK");
          if (x.kind==RD && (rsp[c].kind!==DATA ||
              rsp[c].data!==pattern(id,x.ctrl.pa))) $fatal(1,"read data %h",id);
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
          if (a.aruser!=={1'b0,id[11:10],x.ctrl.policy,1'b0,ref_hint(x.ctrl.evict)})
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
            saved_aw[s].awuser!=={1'b0,id[11:10],x.ctrl.policy,ref_hint(x.ctrl.evict)})
          $fatal(1,"bad write %h",id);
        if (phase==10) mask_seen[id[12]] |= saved_w[s].wstrb;
        got_aw[s]=0;got_w[s]=0;arrival++;
        ret[s].bvalid=1;ret[s].bid=id;
        ret[s].bresp=(phase==2 && id[4]) ? 2'b10 : 2'b00;
      end
      have_atom[s]=a.atom_valid && !b.atom_ready;
      if (a.atom_valid && b.atom_ready) begin
        id=a.atom_req[206:194];x=expected[id];
        check_route(s,id,a.atom_req[193:154],AT);
        if (a.atom_req[209:207]!==x.ctrl.pa[4:2] ||
            a.atom_req[153:129]!=={11'b0,x.ctrl.atomic_op,3'd4,1'b0,3'd3,3'd1} ||
            a.atom_req[127:64]!=={32'b0,x.data[31:0]} || a.atom_req[63:0]!=={32'b0,x.data[63:32]} ||
            a.atom_req[128]!==!x.ctrl.return_enable) $fatal(1,"bad E32");
        if (phase==9) begin
          integer op_idx;
          op_idx=int'(a.atom_req[142:139]);
          if (op_idx>=7) op_idx-=2;
          e32_seen[id[12]][16*op_idx+int'({!a.atom_req[128],a.atom_req[209:207]})]=1;
        end
        num_at++;if (a.atom_req[128]) no_value++;
        ret[s].atom_valid=1;
        ret[s].atom_rsp={a.atom_req[209:194],3'b0,x.ctrl.return_enable,
                         x.ctrl.return_enable ? 64'h98761234 : 64'b0,
                         x.ctrl.atomic_op==11,1'b1};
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
    for (phase=0;phase<11;phase++) begin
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
    $display("parallel_reads=%0d hotspot_max_input_wait=%0d",read_peak,max_wait);
    $display("YANG_NOC_PASS routes=%h parallel_writes=%0d atomic=%0d discard=%0d pf=%0d errors=%0d",
              paths,peak,num_at,no_value,pf_out,saw_error);
    $finish;
  end
endmodule
`default_nettype wire
