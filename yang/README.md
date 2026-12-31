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
  Each client group has two lanes indexed by SM, with SM0 in the low bits.
  The top now groups request, response and valid/ready signals by client.
  Existing users of the six-wide client array must rewire the old slots
  as shown below. The internal drain counter still uses D0, I0, T0, D1, I1, T1.
  Translation, PTW, warp splitting, register writeback, fence execution,
  and L2 cache/ATU execution live outside this block.

  | Old slots | Request port | Response port | Payload bits per SM (req/rsp) |
  |---|---|---|---|
  | 0, 3 | `i_l1d_req` | `o_l1d_rsp` | 348 / 277 |
  | 1, 4 | `i_l1i_req` | `o_l1i_rsp` | 45 / 267 |
  | 2, 5 | `i_tma_req` | `o_tma_rsp` | 340 / 267 |

  Each group has `i_*_req_valid`, `o_*_req_ready`, `o_*_rsp_valid` and
  `i_*_rsp_ready`. The SM NI stores each client's native request and
  response type in its own queues. The request router sees only one
  common sector format.
* L1D presents one 348-bit request per transfer. The two SMs occupy
  [347:0] and [695:348]. The NI buffers this exact format, hashes
  sector_addr[34:2] and emits a 384-bit flit into the shared DI arbiter.

  | L1D bits | Field | Meaning |
  |---|---|---|
  | [347:338] | `tag` | Original transaction and sector tag |
  | [337:336] | `kind` | 0 RD, 1 WR, 2 PF2, 3 AT |
  | [335:301] | `sector_addr` | PA[39:5] |
  | [300:299] | `policy` | Physical cache policy |
  | [298:296] | `evict` | Replacement hint |
  | [295:264] | `byte_mask` | WR byte enables, zero otherwise |
  | [263:261] | `word_offset` | AT PA[4:2], zero otherwise |
  | [260:257] | `atomic_op` | E32 opcode, zero otherwise |
  | [256] | `return_enable` | AT old-value request, zero otherwise |
  | [255:0] | `data` | WR data or E32 operands, zero for RD and PF2 |

  The physical sector number travels to the slice without the byte offset.
  Each slice NI drives `{sector_addr, 5'b0}` on AXI and
  `{sector_addr, word_offset, 2'b00}` on E32. Size and scope are fixed by
  the selected endpoint. The L1D response FIFO stores `l1d_rsp_t` directly.
* L1I submits four independent reads per 128 B line. Check the entire PA40
  range and DEFAULT policy before issuing. Each `l1i_req_t` carries the
  physical read tag [44:35] and PA[39:5] in [34:0]. The 45-bit request
  FIFO feeds the hash and packer at its head. The DI arbiter sees the
  usual RD flit with policy 0, EN (evict 1), and zero mask/data.
  Each `l1i_rsp_t` carries the original tag [266:257], error [256], and
  sector data [255:0]. Consume the response even on error and discard
  invalid data. A nonzero status, a missing data-valid flag, or a non-DATA
  reply indicates an error. L1I reassembles sectors by tag. Its independent
  267-bit response FIFO shares DI link bandwidth with L1D.
* TMA has a 340-bit request FIFO and a 267-bit return FIFO. The request
  fields are tag [339:330], kind [329:328], sector_addr [327:293],
  policy [292:291], evict [290:288], control [287:256] and data [255:0].
  Writes use the control word as a byte mask. Reads and prefetches set
  [287:0] to zero. TMA R6 uses 416 slots in each direction. Reads use
  `0x000..0x19F`, writes `0x200..0x39F` and descriptor reads `0x3F0..0x3F3`.
  The return carries tag [266:257], error [256] and
  data [255:0]. Only successful reads have valid data. Writes wait for B.
  A posted prefetch ignores the source tag and has no TMA response.
* TMA kind 3 reserves tags `0x3E0..0x3EF` for vector Reduce. The field layout
  is defined by `reduce_ctrl_t`. Execution is outside this version.
  Producers must leave Reduce disabled. While a Reduce is offered the NI
  holds ready low, makes no L2 access and generates no response. This
  prevents confusion with L1D kind 3 (scalar E32). Issuing Reduce would
  stall the TMA request stream.
* Ordinary transfers carry one 32 B sector per handshake. Send only
  authorized operations. The source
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
  The 37 named `o_s_*` and `i_s_*` ports connect directly to the four
  slice NIs. Index 0 occupies the low bits, including each 210-bit E32
  request and 86-bit E32 response. Normal L2 connections use single-beat
  AXI4 subsets with
  **13-bit echoed IDs**, ARUSER[7:0] and AWUSER[6:0]. The old 8-bit ID or
  single-port native wrapper requires integration changes. No AXI ID truncation
  or per-ID ROB is used. W and AW can stall independently. The source must
  supply real cache attributes. LU/NA defaults of FIRST/UNCHANGED are provisional
  replacement-hint mappings, configurable via HINT_LU and HINT_NA. NA has no
  lossless no-allocation encoding on this two-bit interface.
* DI atomics use the fixed E32 profile (4-byte object, scope=3, sem=0, policy=0,
  evict=1, op 0..4 or 7..11). The operands in data[31:0] and data[63:32]
  are new value/operand and compare. The E32 endpoint must echo the full
  opaque 16-bit key {word_offset, global_id}. Its physical size field is 4.
  Even discard returns exactly one terminal response. The client receives
  old value in the low 32 bits and a separate word offset.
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
| Body | 16 padding + 35 sector + 2 policy + 3 evict + 32 byte enables + 8 E32 + 256 data | 256 data |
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
contention and drain/resume. On each flat L1D input it exercises every byte
enable, the six replacement hints, default and uncached access, and the
cross product of ten E32 opcodes, eight word offsets and both return modes.
It checks the flat L1I bit layout, all four
RRESP values on the highest PA40 line, independent stalls, simultaneous DI
acceptance, full-rate instruction reads, and forced out-of-order replies
across slices on both SMs. The assertion test checks all 4096 TMA kind/tag
pairs. The transport test covers all 836 returning tags per SM, byte masks,
R and B failures, return backpressure and disabled Reduce on both SMs.
The test measures link throughput with ready
sinks. It does not establish full GPU integration, AXI compliance for bursts,
formal liveness, timing closure, or area.
