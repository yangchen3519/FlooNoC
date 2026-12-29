# YANG sector NoC

[RTL top](rtl/yang_noc.sv) · [Packed types and routing](rtl/yang_noc_pkg.sv) · [Transport test](tests/tb_yang_noc.sv)

Two SMs share four 512 KiB L2 slices. Each SM has a DI port shared by
L1D and L1I, and a dedicated TMA port. Each port transports one request
and one response per cycle under no contention and no backpressure.
The two unicast planes instantiate the upstream `floo_router` with four
inputs, four outputs, one VC, and source routing. Port number X on one side
and X on the other are different endpoints, so `NoLoopback=0`.

```mermaid
flowchart LR
  D0["SM0 D + I"] <--> DI0["DI 0"]
  T0["SM0 TMA"] <--> TN0["TMA 0"]
  D1["SM1 D + I"] <--> DI1["DI 1"]
  T1["SM1 TMA"] <--> TN1["TMA 1"]
  DI0 & TN0 & DI1 & TN1 --> Q["4 × 4 request router"]
  Q --> N["4 independent slice NIs"]
  N <--> S["4 AXI4 ports and 4 E32 ports"]
  N --> R["4 × 4 response router"]
  R --> DI0 & TN0 & DI1 & TN1
```

## Build

The only generated RTL is [yang_fabric.sv](rtl/yang_fabric.sv). It is
checked in for direct use. Run from the FlooNoC repository root with Python
3.10+ and the FlooGen dependencies in `pyproject.toml`.

```sh
python yang/generate.py
python yang/generate.py --check
```

The custom generator uses FlooGen's graph compiler and verifies all 32
directed routes before projecting the two classes of endpoints onto two
4-port planes. Endpoint order is part of the contract. The YAML address
ranges are placeholders for the generic system address map. Running stock
`floogen rtl` on this input would generate AXI chimneys with that synthetic
map. For GPU traffic only the hardware XOR hash selects the physical slice.

For XSim, provide the two source trees pinned in the repository's Bender.lock.
Use `bender checkout` and `bender path` or existing checkouts of
`common_cells@63b7c50d43e462b59506f69d341ff1e40202866d` and
`axi@0ccc838fe06aeeb857eb83c6be9a915c4bf99566`.

```sh
python yang/run_xsim.py --common-cells "$(bender path common_cells)" --axi "$(bender path axi)"
```

Pass `--vivado-bin DIR` if the Vivado launchers are outside PATH. The runner
uses a temporary build directory. Its `sources()` function gives the ordered
design file list. Include `hw/include`, `common_cells/include`, and
`axi/include` from the respective trees. No SRAM or PDK files are needed.

## Integration contract

* All transfers use valid/ready on the rising edge of one clock. Keep a
  stalled payload stable. Assert active-low reset for at least two edges.
  The top samples reset for the FlooNoC async-reset primitives. Start traffic
  after a sampled release. Coordinate reset with all endpoints, with no
  surviving stale responses.
* The SM boundary is **after translation, permissions and address validation**.
  Each SM has three `client_req_t` inputs and three `client_rsp_t` outputs.
  Indices 0 through 5 are D0, I0, T0, D1, I1, T1. This is a normalized
  transport interface. Translation, PTW, warp splitting, register writeback,
  fence execution, and L2 cache/ATU execution live outside this block.
* A 32 B memory request uses a full aligned PA40, size=5 (log2 bytes), and
  one sector per handshake. L1I issues four independent reads per 128 B line.
  Descriptor reads use the TMA tag. Send only authorized operations. The source
  enforces program dependencies and must keep each non-posted tag unique
  through the final client handshake. Distinct IDs may return out of order.
  Clients must eventually accept responses to non-posted work without
  waiting for new requests.
* The 13-bit ID is `{sm,client[1:0],tag[9:0]}`. Client codes are 1=D,
  2=TMA, 3=I. L1D uses {txn_id, sector} for reads, {txn_id, 00} for
  writes and atomics. TMA keeps its tag. L1I supplies a unique sector tag.
  Client 0 is reserved for prefetch replies, consumed at the slice. Each
  posted PF requires the physical L2 prefetch R response for drain accounting.
* The two hash parity masks on PA[39:7] are 0x145111 and 0x2228a2.
  Normal L2 connections are independent single-beat AXI4 subsets with
  **13-bit echoed IDs**, ARUSER[7:0] and AWUSER[6:0]. The old 8-bit ID or
  single-port native wrapper requires integration changes. No AXI ID truncation
  or per-ID ROB is used. W and AW can stall independently. The source must
  supply real cache attributes. LU/NA defaults of FIRST/UNCHANGED are provisional
  replacement-hint mappings, configurable via HINT_LU and HINT_NA. NA has no
  lossless no-allocation encoding on this two-bit interface.
* DI atomics use E32 (4-byte object PA, size=2, scope=3, sem=0, policy=0,
  evict=1, op 0..4 or 7..11). The operands in data[31:0] and data[63:32]
  are new value/operand and compare. The E32 endpoint must echo the full
  opaque 16-bit key {word_offset, global_id}. Its physical size field is 4.
  Even discard returns exactly one terminal response. The client receives
  old value in low 32 bits and a separate word offset. An L1 AXI-facing
  wrapper must place it at that offset and restore RUSER. No TMA Reduce
  conversion is performed.
* `i_hold_new` pauses new admission and allows all accepted traffic to
  finish. Wait for `o_idle` while holding the stop for coordinated drain.
  It accounts for all endpoints through normal/atomic client handshakes
  and PF absorption. The system must separately quiesce upstream queues.
  Global fatal isolation and the maintenance command sequencer are external.

## Transport details

| Field | Request | Response |
|---|---|---|
| Flit | 384 bits | 288 bits |
| Common header | 32 bits | 32 bits |
| Body | 64 control + 32 byte enables + 256 data | 256 data |
| Kind | RD=0, WR=1, PF=2, AT=3 | DATA=0, ACK=1, AT_RSP=2 |
| aux[7:0] | zero | status[2:0], word offset[2:0], data valid, CAS success |

Header MSB to LSB is route[1:0], source[2:0], last, collective_op[2:0],
global_id[12:0], kind[1:0], aux[7:0]. Every flit is last, unicast. The route
is consumed on the single hop. On return, global_id reconstructs the target
DI/TMA port. Atomic result bit 32 carries did_write on the wire. AXI status
is zero-extended and E32 status is preserved.

Default FIFO depths are 4 per source, 4/2 per router input/output, 2 per
ordinary and atomic slice queue, 2 per R/B/atomic response queue, and 2 per
client return. Depths must be at least 2. DI and slice response arbitration
use locking round robin. The slice NI checks opposite-class buffered lines
before admission. A newer same-line request waits for the earlier class to
hand off to L2. For writes both AW and W must transfer. After acceptance L2
owns ordering. Shared links can still experience head-of-line blocking.
No additional VOQ, aging priority, or 128-entry ID allocator is assumed.

## Verification scope

The self-checking test emulates L2 responses. It checks all 16 port pairs in
both directions, an independently computed set/slice hash, four simultaneous
read and write streams in separate phases, skewed AW/W, ID recovery, status,
prefetch absorption, E32 old values and discard, same-line ordering, hotspot
contention and drain/resume. The test measures link throughput with ready
sinks. It does not establish full GPU integration, AXI compliance for bursts,
formal liveness, timing closure, or area.
