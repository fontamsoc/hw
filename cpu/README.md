# FonTamPU (ftpu)

FonTamPU, abbreviated `ftpu`, is the RISC-V Processing Unit implemented in this directory.
`ccx.sv` is its Core Complex top module: `PUCNT` instances of `pu.sv` plus `lib/wb_arbiter.sv`
and `lib/wb_cdc.sv`, presented to a target as SystemVerilog `module ccx`.

Single-issue in-order 4 stages pipeline with branch-JAL-RET-prediction (BHT: 4096 entries, RAS: 8 entries).
The stages are IF (Fetch) ID (Decode) EX (Execute) WB (WriteBack).
Memory access is not considered a stage in the design, but just another late result that takes multiple cycles like division.

## Pipeline structure

Four in-order stages, single issue, implemented in `pu.sv`:

- **IF (Fetch)** — drives the i-cache, predicts branches/JAL/RET (BHT 4096 entries, RAS 8 entries), and presents the fetched instruction's register ids (`iF_rdId`, `iF_rs1Id`, `iF_rs2Id`) and decoded `iF_*` control to ID.
- **ID (Decode)** — reads the source operands (with forwarding), checks their availability against the scoreboard, stalls until they are ready, and latches the decoded instruction (`iD_pc`, `iD_insn`, `iD_func3`, `iD_Iimm`, ...).
- **EX (Execute)** — ALU (`eX_aluOut_i`), comparators, shifter, branch/jump resolution (`eX_JumpOrBranch_i`) and result selection (`eX_rslt_i`); the result is latched into `eX_rslt`/`eX_rdId`.
- **WB (Register WriteBack, `rW`)** — writes the result into the register file `gprDat[]` and unlocks the destination in the scoreboard.

Memory access is **not** a stage: a load (like MUL/DIV) is a *late result* that leaves EX, runs for several cycles in its own unit, and rejoins at WB when done (see *Late results*).

### Stage advancement and stalls

Each stage exposes a `*_carryon` (may the instruction advance?) and, except WB, a `*_en` (`carryon && !halted_o`):

- `iD_stalled` holds an instruction in ID when EX cannot accept it (`!iD_eX_carryon`), a fence is waiting on the d-cache, a required multi-cycle unit is busy (`iD_opImul_bsy`/`iD_opIdiv_bsy`/`iD_ldUnit_bsy`/`iD_stUnit_bsy`), or **any required operand is still locked**. The operand check is keyed by the instruction's operand pattern (`iD_is3OprndD12`, `iD_is2OprndD1`, `iD_is2Oprnd12`, `iD_is1OprndD`) over `iD_rdRdy`/`iD_rs1Rdy`/`iD_rs2Rdy`.
- `iD_carryon = iD_flushed || !iD_stalled` (a flushed instruction is allowed to drain).
- The pipeline has WriteBack priority, so **EX never stalls for WriteBack** (`eX_rW_carryon` is tied high); a completed load/MUL/DIV result is held and retires only when the pipeline yields the slot. Multicycle back-pressure therefore lives at *issue* (`iD_op*_bsy`, load `max_pending`/FIFO-full).
- `rW_isMulticycle` flags the cycle a held late result actually retires (the pipeline yielded the slot); `rW_multicyclePending` (a completed load response or a MUL/DIV result is held) gates async traps.

The `_iF_*` signals (`_iF_rdId`, `_iF_rs1Id`, `_iF_rs2Id`, `_iF_use_rdId`) select the fetch-stage value when a new instruction is admitted (`iD_en`) or the held ID value while stalled.

## Register scoreboard and operand forwarding

Architectural state is the register file `gprDat[GPRCNT]` plus a one-bit-per-register scoreboard `gprRdy[GPRCNT]` (`1` = value present, `0` = a write is in flight). Reset sets all of `gprRdy` to `1`.

### Locking and unlocking (`gprRdy`)

- **Lock** (`gprLock = _iF_use_rdId && !_iF_flushed`): when an instruction that writes a destination is admitted into ID and is not flushed, its `rd` is marked not-ready (`gprRdy[_iF_rdId] <= 0`). A flushed (wrong-path) instruction never locks.
- **Unlock** (`gprUnlock`): when WB writes a register (`rW_we_i`), `gprRdy[rW_idx_i] <= 1`, guarded so a register that is *simultaneously* being (re)locked by a younger instruction is not released spuriously.
- `rdWasLocked` records whether a destination was *already* locked when it got locked again (two in-flight writers of the same register). Its single consumer is the exception fix-up in EX: when an instruction is interrupted, its destination is unlocked by a writeback whose write into `gprDat` is suppressed, unless `rdWasLocked` says an older writer still owns it — in which case the unlock is left to that writer. Because the unlock is held back whenever the instruction leaving ID targets the same register, `rdWasLocked` has to be keyed on the unlock actually happening rather than on a writeback merely occurring; reading `rW_we_i` alone used to drop the lock of a late result still in flight, letting a trap release a register it did not own. A simulation-only monitor at the end of `pu.sv`, compiled in when `SIMULATION_MONITOR` is defined, guards the underlying invariant: a register is never marked ready while a late result still targets it.

Locking gates fetch admission and is itself gated by the same-cycle branch flush (`_iF_flushed` includes `iF_eX_JumpOrBranch_i`), so lock/unlock and branch resolution form a single-cycle control loop.

### Forwarding network

ID reads each operand through a two-source bypass before falling back to the register file (same mux for `iD_rs1` and `iD_rs2`):

```
iD_rs1 = (rs1Id == EX-dest && EX-dest valid) ? iD_eX_rslt   // forward from EX
       : (rs1Id == WB-dest && WB-dest valid) ? iD_rW_rslt   // forward from WB / late result
       : rs1Id ? gprDat[rs1Id] : 0;                          // register file (x0 reads 0)
```

The two forwarding sources are checked **EX before WB** (the EX result is the younger, closer producer, so it must win the mux when both match the same source id):

- **`iD_eX_*`** — by default the instruction currently in EX (the registered `eX_rslt`/`eX_rdId`). Under `PUFWDALL` it is instead sourced **combinationally from the WriteBack arbiter** (`rW_we_i`/`rW_idx_i`/`rW_dat_i`), so a late result (load/MUL/DIV) becomes forwardable **the same cycle it retires** instead of a cycle later through `iD_rW_*`; because the operand-ready test feeds the issue gate, this also releases the destination WAW gate (below) a cycle sooner. That trades fewer load/MUL/DIV-use stall cycles for a deeper forwarding cone (the arbiter mux now drives the ID compares). It is **off by default** and is only correct together with the `iD_rW` capture guards in the writeback path.
- **`iD_rW_*`** — a registered snapshot (`iD_rW_rdId`, `iD_rW_rslt`) of the previous cycle's writeback, updated to mirror the WriteBack arbiter: the EX result, a completing late result (load/MUL/DIV), or the result of an instruction interrupted by an exception, which is never used: decode is flushed while it is forwarded.

**Value and readiness are tracked separately, and that split is what keeps forwarding robust.** Operand *readiness* (`iD_rdRdy`/`iD_rs1Rdy`/`iD_rs2Rdy`) is true if the source matches an in-flight EX or WB destination, if it was ready when latched at decode (`iD_*Rdy_ <= gprRdy[...]`), or if it became ready while the instruction was stalled — and that last bit `iD_*Rdy__` is **sticky-latched** (once set it stays set until the instruction issues). The forwarded *value* `iD_rs1`/`iD_rs2`, by contrast, is **recomputed combinationally every cycle** and backstopped by the register-file read `iD_rs1_ <= gprDat[_iF_rs1Id]`, which is **re-sampled every stalled cycle** (`_iF_rs1Id = iD_en ? iF_rs1Id : iD_rs1Id` holds the stalled instruction's id, and the producer wrote `gprDat` when it retired). So even after the forward window that first signalled "ready" has passed, the value delivered at issue is still correct — from whichever window is live that cycle, else from the register file. This rests on one invariant: the scoreboard guarantees a **single legitimate producer per register** at any time.

### Late results (memory, MUL, DIV)

Loads, `MUL` and `DIV` produce no value in EX. They leave EX having locked their destination, run for several cycles in `ldUnit` / `opImul` / `opIdiv`, and rejoin at WB on completion. **The pipeline has WriteBack priority** (`rW_pipeWrites`): the WriteBack arbiter selects, in strict priority order, **pipeline (`rW_pipeWrites`) > load (`ldUnit_memAck`) > MUL (`opImul_done`) > DIV (`opIdiv_done`) > clmul (`opClmul_done`) > zbb (`opZbb_done`) > P (`opPsimd_done`, `PURV32P` builds) > FPU (`opFpu_done`, `PURV32ZFINX` builds)** — so the EX result is written first, and a completed late result is *held* — MUL/DIV/clmul/zbb/P in their `ostb`/`ordy` handshake, a load in the dCache response skidbuf via `dCache_m_bsy_i` — retiring only in a cycle the pipeline yields the slot. `rW_isMulticycle` flags such a held-result retirement, and the `iD_rW_*` snapshot mirrors the arbiter's `rW_idx_i`/`rW_dat_i` so `iD_rW_*` always equals what was written to `gprDat`. So an independent pipeline instruction no longer stalls behind a late-result writeback (the original structural hazard); it stalls only on a true data dependency through `gprRdy`. The retiring result also unlocks its destination in `gprRdy`; async traps are held (`rW_multicyclePending`) until any held result retires, and `csrInstret` counts both a pipeline instruction and a multicycle result retiring the same cycle. Because each multicycle unit holds its own internal state and connects to the pipeline only through a registered handshake (`stb`/`rdy`, with the result entering the forwarding network via `iD_rW_*`), its per-cycle logic is a *self-contained register-to-register path*, isolated from the pipeline's combinational cones (so e.g. the radix-4 divider's trial-subtraction carry chain in `idiv.sv` is a separate timing path).

### Branch / jump resolution and flush

`eX_JumpOrBranch_i` is resolved in EX from the decoded control and the dedicated branch comparator (`eX_eq_i`/`eX_brLt_i`/`eX_brLtu_i`), plus JALR, FENCE.I, ERET, prediction-miss and exception conditions. In the same cycle it redirects fetch (`iF_pc`, via `iF_eX_JumpOrBranch_i` and `eX_JumpOrBranchAddr_i`) and flushes the mis-fetched instruction(s) through `_iF_flushed`, which also suppresses their scoreboard lock. Mispredicted branches/JAL/RET and exceptions take the same redirect path, and it costs two issue slots: the resolving cycle, whose fetch was already launched, and the cycle spent re-reading the i-cache from the freshly captured `iF_pc`.

`PUEARLYREDIRECTFETCH` recovers the second slot for the branch cause alone. In the resolving cycle the i-cache index and tag, and the branch-prediction-table index, are driven from the anti-prediction of the two registered candidates (`iD_pc_plus_INSNBITSzBy8` / `iD_pc_plus_iD_Bimm`) rather than from `iF_pc_i`, and the fetch that read produces is exempted from the flush -- so the target enters decode one cycle earlier. `iF_pc` is untouched and still captures the same address through `eX_JumpOrBranchAddr_i`, which is what keeps the fetch miss controller, `excEpc`/`excTval` and the return-address stack unchanged. The exemption is withdrawn when an exception is taken in that same cycle, as `iF_pc` then goes to the trap vector while the read went to the branch target. JALR, RET, FENCE.I, ERET and exceptions keep the two-cycle path, their targets not being registered candidates.

### I-cache miss and refill

An i-cache miss holds fetch for four issue slots: the miss verdict, presenting the request on the shared bus, the response clockcycle, in which the refilled word is written into the i-cache, and the probe that reads it back out. While the refill is in flight the re-read of the missing pc is withheld (`iCache_re_w`), the brams holding the miss verdict on their outputs, so the fill write lands on a settled array instead of colliding with a same-set read that the `no_rw_check` brams would be licensed to resolve arbitrarily. A refill for a pc that fetching has since left, after a redirect, is written while other pcs are being read; a read made on the edge of that write, whichever set it is of, is discarded and made again in the next clockcycle (`iF_fillClash`), at the cost of that clockcycle. With `PUICACHERWCHECK`, the i-cache block rams are built without `no_rw_check`, keep the read-during-write behaviour of the RTL, such a read returning the old tag and the old word, and it is not made again: Vivado, which does not read that attribute, builds them so either way.

`PUICACHEFILLBYPASS` recovers the probe slot: the refilled word is captured beside the fill write and presented in place of the i-cache read for the one clockcycle the fetch stage consumes it, with the hit forced for that clockcycle only, so a miss costs three slots instead of four. The capture is qualified by the response being for the word still being fetched (`iF_mem_addr` against `iF_pc`), by the i-cache not already holding it, and by no redirect landing in that clockcycle; it is held until consumed, so a stalled decode costs no more than an ordinary hit, and cleared by any redirect. The miss state machine never sees the forced hit, and nothing bus-facing changes.

### Return-address stack

`ras0..ras7` is a shift register with no pointer: a call — JAL or JALR with `rd` x1 — pushes `iD_pc_plus_INSNBITSzBy8`, a return — JALR with `rd` x0 and `rs1` x1 — shifts everything back down, and both are gated on `iD_insn_valid`, so a wrong-path call or return never updates it and no misprediction recovery is needed. A push past 8 entries drops `ras7` on the floor.

A pop of an empty stack leaves `ras7` in place, so it shifts back down and the last entry repeats. **That is deliberate and must stay that way.** It insures every predicted return address is one the pu has already executed from, and therefore mapped and aligned. This design has no instruction-access-fault and there is no bus watchdog, so a speculative fetch of an unmapped address reaches the default slave: in simulation it trips the default-slave trap, and on the FPGA tops the default device (dev/dfltdev.sv) acknowledges it with a NOP and raises interrupt source 0, so that the OS reports a fault which never happened architecturally. Such a fetch does reach the bus in practice, because a return whose `rs1` is still locked -- the ordinary `lw ra,N(sp)` epilogue -- stalls in ID and delays the redirect that would otherwise cancel the refill. Clearing `ras7` on underflow instead would turn every underflow into exactly that case, as address null is unmapped on every target.

`ras0..ras7` have no reset: they power up null, and until 8 calls have been made, the entries which no call has written yet stay null. A return with no call of its own before it -- `ret` used as a jump, or a return ahead of the first call after power-up -- may hence be predicted to address null, with the effect described above: the one case in which a predicted return address is not one already executed from. **A return must therefore follow its call.** Code which returns only from what it called never meets that case, hence the stack is deliberately neither reset (240 flops) nor its entries counted (on the fetch-loop cone).

Entries hold only `[WORDBITSZ-1:2]`, hence a return prediction is aligned by construction and can never raise the misaligned-fetch exception; only the branch and JAL predictions can.

## Peculiarities:
- When the ftpu is reset, the stack pointer register is set to the end of RAM. By convention, RAM starts at 0x1000.
- Indefinitely halt (setting STATUS.MIE to 0) when an exception occurs and the trap vector address is null.
- There is no support for vectored interrupt.
- There is no difference between between mret sret; they are both eret.
- Machine and Supervisor Software Interrupts are not implemented. MIE.MSIE MIE.SSIE MIP.MSIP
	MIP.SSIP and MIDELEG.MSI read null and ignore writes, and no arm of the interrupt priority
	order produces them, hence neither interrupt cause 3 nor interrupt cause 1 is ever reported in
	MCAUSE nor in SCAUSE, MCAUSE 3 being left to the synchronous Breakpoint alone. There never was
	an external source for them, which are often used for IPIs, and they were the only pending bits
	with no hardware source behind them, hence a hart writing its own MIP was the only way either
	could be raised, and nothing does: underLineOS dispatches the machine timer and the machine
	external interrupt only. Delivery of machine-level interprocessor interrupts is done through
	external interrupts (MEI), dev/irqctrl.sv command CMDINTDST targeting the destination hart,
	which the controller holds pending for that hart until it acknowledges it, one sent while one
	is already pending merging with it; the same command targeting the destination -1 requests a
	system reset from the reset controller. wfi never woke on one either, its wake condition having
	always listed the external and the timer interrupts only.
- There is support for Second Trap Value Register CSRs csrMtval2 csrStval2.
- csrMtimecmp csrMtimecmph are not memory mapped and use 12'h34d 12'h35d CSRs.
- csrTime and csrCycle get their value from the same register, which is compared against csrMtimecmp for timer interrupt.
- In User Privilege, a CSR instruction raises an illegal instruction exception only as it does in
	the other privileges, ie: when the privilege field of its address is above User, or when it
	writes a read-only CSR. Hence cycle time instret, their high halves, and the clock frequency
	at 12'hcc0 are always readable, MCOUNTEREN and SCOUNTEREN not being implemented (they read
	null and ignore writes), and fflags frm fcsr (PURV32ZFINX) and vxsat (PURV32P) are
	accessible. MSTATUS MIE MIP are decoded without the privilege field of the address, hence
	User Privilege reaches them through 12'h000 12'h004 12'h044, whose writes modify none of
	their bits. Every other SYSTEM instruction but ecall and ebreak, ie: mret sret wfi
	sfence.vma, raises an illegal instruction exception in User Privilege.
- MEI MTI trigger only if their corresponding bit in MIDELEG is 0.
- SEI STI trigger only if MEI MTI corresponding bit in MIDELEG is 1.
- SEI STI are never delivered to Machine Privilege, hence MCAUSE only report Machine interrupts and exceptions.
- MEI MTI can never be delivered to Supervisor Privilege, hence SCAUSE only report Supervisor interrupts and exceptions.
- Simultaneous interrupts are taken in the decreasing priority order MEI, SEI, MTI, STI;
	a delegated SEI is therefore taken ahead of a pending MTI, unlike the spec
	which takes Machine-destined interrupts before Supervisor-destined ones.
- A pending enabled interrupt is taken on the first clock cycle for which no multi-cycle
	result is pending retirement; it does not need those conditions to line-up with a
	particular clock cycle parity, which formerly allowed a two-instruction load spinloop
	to starve interrupts indefinitely.
- Atomic memory operations resolve in memory: a dirty data-cache-hit is written back before the
	read-modify-write, a clean one is dropped and the operation reads memory, and either is
	invalidated; an atomic access allocates nothing in the data-cache and evicts nothing from it. With
	the ccx parameter `ATOMIC_COHERENCE` null, which the tops leave by default, they do not participate
	in the cache-coherency protocol: other harts' cached copies are not invalidated by an atomic write.
	Software must therefore access an atomically-manipulated variable exclusively through atomic
	instructions (a plain load can observe a stale value, and a plain store, which reaches memory only
	when written back, is not seen by another hart's atomic access even where the cache-coherency
	protocol has already carried it to that hart's data-cache, as the atomic access drops a clean
	data-cache-hit and reads memory), and initialize it using an atomic instruction (e.g. amoswap of 0)
	rather than a plain store: the plain store sits dirty in the initializing hart's data-cache, so its
	write-back before the initializing hart's first own atomic access would overwrite an update that
	another hart made in memory meanwhile; a plain store also leaves memory holding whatever a
	runtime-allocated chunk held before. underLineOS zeroes .bss and copies .data with atomic accesses
	at boot, which leaves the rule to memory the boot does not initialize: runtime-allocated memory,
	.noinit and .persistent.
	With `ATOMIC_COHERENCE` non-null, on a coherency ring, they take part in the cache-coherency
	protocol: the read of a load-reserved, or of an atomic memory operation, first issues a take, a
	coherency request which removes the word from every other hart's data-cache, a dirty copy being
	written back to memory first, and is made in memory under the bus lock only once the take has come
	back around, or at once when it hits a copy marked exclusive, whole or partial, ie: which no other
	hart's data-cache holds but through a store just made, which then comes after the atomic, no take
	being issued; the write which follows it, the store-conditional's or the atomic memory operation's,
	is made in memory, which releases the lock. The data-cache holds the ring off from the take's
	return, or from such a read, until that write, hence the read sees every store made before it by
	any hart, no stale copy is left behind the write, and a plain store made meanwhile by another hart
	comes after it. A word may thus be accessed by atomic and plain accesses alike, and be initialized
	by a plain store, as SMP Linux does: its ticket spinlock takes a ticket with an atomic add and
	releases the lock with a plain store to half of the same word. A data-cache which has a coherency
	request of its own that may be for the word still travelling the ring lets the take go by marked,
	its copy left as it is: a coherency write, ie: it holds the word dirty and cannot write it back, as
	that coherency write would carry the older bytes to copies made after the atomic; or its coherency
	read of that word, which the take thus leaves to complete. The hart which issued the take issues it
	again, and every data-cache that the take went through marked accepts nothing from its hart until a
	take of the same hart comes by unmarked, a hold that it keeps for each hart, hence a take is issued
	again fewer times than there are harts, whatever the other harts load or store. A take costs a
	round trip of the ring, about two clockcycles per hart: memtest, which reads and writes every word
	through atomic memory operations, takes 11% longer with 2 harts and 34% longer with 4 than with
	`ATOMIC_COHERENCE` null, whereas coremark does not change measurably; the parameter adds to each
	hart about 300 gates and 4 flip-flops before the mapping to LUTs, mostly in its data-cache; an
	atomic memory operation which follows a plain load, or a plain store of any of its bytes, that its
	hart made to a word which no other hart holds, issues no take, hence costs no trip of the ring. An
	atomic access to a word that is not cached, ie: a device register, as every command of hwdrvchar.h
	and hwdrvirqctrl.h is, issues no take, no data-cache holding such a word. Memory still receives
	every atomic write, which a reset relies on, as it discards the dirty words of the data-caches: a
	value meant to survive one is written atomically, as underLineOS writes the pristine copy of .data
	and `__rst_flg` at boot; the coherency itself then no longer requires those atomic accesses, nor
	that .bss be zeroed with them. rv32-sim/apps/smpatomic covers the shapes that SMP Linux uses.
- Ordinary cached writes do participate, and an atomic memory operation is ordered against the ones
	its hart already made: dcache.sv holds off the first access of a load-reserved, or of an atomic
	memory operation's read, until every coherency write this data-cache put on the ring has travelled
	it and come back. `coherency_write_pending` counts those still in flight, and `m_wb_bsy_o` keeps
	the hart busy for as long as it is non-null. The acknowledgement that decrements it is the request
	arriving back at the data-cache that issued it, which is after every other one has seen it, hence a
	null count means applied everywhere rather than merely sent. A store is counted only from the
	clockedge which ends its test of the cache (TSTHIT), hence `m_wb_bsy_o` holds the access off while
	a store is in TSTHIT as well; both waits apply on a coherency ring only, ie: while `coherency_en_i`
	is high, as no coherency write is issued otherwise. With `ATOMIC_COHERENCE` non-null, the take of
	an atomic memory operation follows those coherency writes on the ring, hence would wait for them as
	well, but an atomic memory operation on a word which is not to be cached, or hitting a copy marked
	exclusive, issues none, nor does any with it null: such an atomic memory operation resolves in
	memory, and while it holds the bus lock this data-cache stops accepting ring traffic altogether,
	hence its effect becomes visible through memory while the writes before it may still be visible
	only through the ring; the wait is what insures that ordering. Without the wait, the ordinary
	release shape, ie: plain stores to shared data followed by an atomic memory operation that
	publishes them, would let the hart which acquires afterwards read its own cache-entry, which those
	writes had not yet reached. The wait on the count costs about one part in ten thousand of a
	two-hart run, as the count is non-null only just after a burst of writes to shared cache-entries,
	and that on a store in TSTHIT a clockcycle at most.
	Whatever `ATOMIC_COHERENCE`, a miss replacing a dirty word of the data-cache writes it back only
	once the coherency writes of its hart which may be for that word have come back around, ie: those
	to a cache set whose low bits are the same, which a stream of stores replacing dirty words waits
	for only when it comes back to such a cache set while its coherency writes kept travelling: memory
	would otherwise get bytes which such a coherency write is yet to carry to the copies made since,
	and two harts writing a word in turn could leave memory holding the older value.
	A fence whose predecessor set holds W and whose successor set holds R, such as fence rw,rw, waits
	likewise for every coherency write that its hart put on the ring to have come back, through the
	data-cache's `coherency_pending_o`: the ring keeps the order of the requests of a data-cache, which
	orders a store before a later store, but a load answered from a data-cache-entry can be made before
	a store of the same hart has reached the other data-caches, hence two harts each storing, fencing,
	then loading the word of the other could both read the old values, which fence rw,rw forbids and
	the smp_mb() of Linux relies on. fence.tso, which does not order a store before a later load, and
	the fences of acquire and release do not wait. The wait lasts a round trip of the ring at most; a
	fence which syncs with the ring, as described next, does not wait so.
	On a ring of more than two harts, that is not enough, the ring not being multi-copy atomic: a
	coherency write reaches the other data-caches one after the other, hence two harts each loading
	a word, fencing with fence rw,rw, then loading another word, could see the stores of two other
	harts to those words in opposite orders, which RVWMO, the smp_mb() of Linux and the seq_cst of
	C11 forbid. Once issued, a full fence, ie: one whose predecessor and successor sets both hold R
	and W, and an atomic memory operation whose aq and rl bits are both set, as the `_atomic_*` of
	underLineOS are, thus make their hart present a sync after the access that they make, if any: a
	read selecting no byte, which the data-cache acknowledges only once a coherency read that it
	puts on the ring for it has come back around, its hart's next access waiting meanwhile. Every
	coherency write travelling the ring when that coherency read was issued has then reached the
	data-cache, and every one of its own has come back around, hence a fence which syncs does not
	wait as above. A sync costs a round trip of the ring, about two clockcycles per hart, as a take
	does: a loop of fence rw,rw takes 11 clockcycles per round with 4 harts and 19 with 8, against
	3. With `ATOMIC_COHERENCE` non-null, a sync which follows the access after a locked read whose
	take came back unmarked costs two clockcycles only, the take having made the trip already, ie:
	that of a fully-ordered atomic memory operation, or the fence rw,rw which follows the
	store-conditional of a fully-ordered compare-and-swap in Linux. With it null, no take is issued,
	and a fully-ordered atomic memory operation costs the trip: smplock, made of such atomics, takes
	35% longer with 4 harts, against 1.5% with `ATOMIC_COHERENCE` non-null; coremark does not change
	measurably with 3, 4 or 8 harts either way. With two harts, a coherency write has a single other
	data-cache to reach, and nothing syncs. rv32-sim/apps/iriw covers it.
	The other fences, ie: fence r,r, r,rw, rw,r, fence.tso and those of acquire and release, do not
	sync, nor does an address dependency, hence two harts can still see the stores of two others in
	opposite orders through them, which RVWMO forbids whereas the Linux memory model and C11 allow
	it; nor do the aq and rl bits of a load-reserved or of a store-conditional, as the seq_cst
	compare-and-swap of gcc sets them, nor those of an atomic memory operation which does not set
	both, the core reading them nowhere else. Making those cumulative would take coherency writes
	which every data-cache applies at once, ie: a protocol of two trips of the ring. With
	`ATOMIC_COHERENCE` null, a sync right after a load-reserved is the access which follows a locked
	one: forced to miss, it releases the lock, and makes no trip.
	Plain stores of two harts to the same byte are not ordered either when their coherency writes
	cross on the ring: each data-cache applies the coherency write of the other after its own store,
	hence each ends up holding the value of the other, memory the value of the one written back
	last, and a third data-cache holding the word the value of the coherency write which reached it
	last, ie: the harts do not agree on a single order of those stores, which RVWMO requires, as do
	the Linux memory model and C11 of their atomics, a relaxed atomic store being a plain store.
	Such stores are to be ordered by software, through a lock or atomics.
	A coherency write occupies a place on the ring from the clockcycle it is issued until it comes
	back, so the count can never exceed what the ring holds, and `coherency_write_pending` is sized
	from that rather than from the hart count: this data-cache's own coherency output register and its
	skidbuf, plus, for each of the others, its request capture registers, its coherency output register
	and its skidbuf. That width matters more than it looks, as the count is tested for non-null by
	`m_wb_bsy_o` for the wait above; by `coherency_pending_o` for that of the fence; by the dirty state
	that a coherency write of another data-cache leaves in a copy (`cache_drt_i`), which one writing
	the whole word makes clean only while no coherency write of this data-cache travels; and by the
	test of the coherency writes which may be for a word (`coherency_write_bkt_hit`), on which the
	write-back of a dirty word is held and, with `ATOMIC_COHERENCE` non-null, a take is marked. A count
	too large for its width does not lose precision, it reads null, which removes both waits entirely,
	makes clean a copy that is to stay dirty, and writes a dirty word back, or lets a take go by
	unmarked, while a coherency write which may be for that word travels, and nothing an application
	prints would show any of that. A simulation-only monitor at the end of `dCacheSub`, compiled in
	when `SIMULATION_MONITOR` is defined, reports it instead, along with the count exceeding the ring
	capacity that the width is derived from.
- A data-cache stalled on an access the bus has not accepted stops the coherency ring, and that is a
	way for one hart to stop the others which has nothing to do with arbitration. dcache.sv holds
	`coherency_bsy_o_` for as long as the data-cache is outside READY and TSTHIT, so a data-cache
	parked in REFILL or WRITEB on an access no device will accept -- a device holding its bus busy,
	as an unmapped address is acknowledged by the default device on the FPGA tops -- refuses ring
	traffic for as long as that lasts, and `m_wb_bsy_o` then holds every other hart's data-cache busy through
	`coherency_stb_r`. Those harts stall having presented no bus request at all, hence they are not
	starved of the bus and giving them the bus changes nothing. With `ATOMIC_COHERENCE` non-null,
	the take of every atomic memory operation travels the ring as well, as does every sync on a ring
	of more than two harts: a hart so parked then stops the atomics, the full fences and the
	fully-ordered atomics of every other hart, whether or not their data-caches miss. That is why a
	hart which stalls a load on a device wedges the whole machine whereas one which stalls an
	instruction fetch does not, a fetch leaving the data-cache in READY so that the ring keeps
	flowing. It is also how a grant held for any reason comes to stop the hart holding it: the harts
	it starves park their own refills, and their data-caches then refuse the ring that the holder
	needs. Bounding this needs the ring decoupled from the data-cache's state, which this design
	does not do.
- lib/wb_arbiter.sv rotates its grant when the granted hart stops requesting, and otherwise once
	that hart has held it `GRANTHELDLIMIT` clockcycles and another hart is requesting. The second
	term is what bounds it: a hart holds its strobe asserted until its access is accepted, and a
	device is under no obligation to ever accept one, dev/serial_*.sv holding wb_bsy_o for as long
	as its receive buffer is empty so that a read of the data register waits for a byte. Without a
	bound, a hart reading that register, or fetching from it, held the bus for as long as no byte
	came, and every other hart is held busy meanwhile, which reaches instruction fetching through
	memctrl.pu.sv, hence executes nothing at all. rv32-sim/apps/smpfair covers it, and a
	simulation-only monitor at the end of the arbiter, compiled in when `SIMULATION_MONITOR` is
	defined, reports a grant held very much past the bound while another hart is waiting.
	Preempting a hart mid-access loses nothing, as it re-presents the identical request until
	accepted, and a response carries the hart it belongs to through the arbiter's pendingAcks fifo
	rather than through the grant. `GRANTHELDLIMIT` has a floor as well as a purpose, though, and it
	is the bus lock that sets it: rotation is blocked while the lock is held, so a limit shorter than
	the interval between a hart's accesses hands the grant away in the very clockcycle the lock
	releases, and the hart it hands to takes the lock with its own next access before the first can
	issue one. The harts then pass the lock back and forth and none of them completes a sequence of
	atomics, which at a limit of four is enough for smplock to report cpu1 starved. Rotating on every
	clockcycle fails differently and worse: the grant then sits on a hart which is not requesting for
	most clockcycles, the lowest and highest active hart being tracked by scans which lag a grant
	moving that fast, so the bus idles and nothing finishes. The limit is sized well clear of both.
	Note also that the rotation reads the bus lock's next value rather than the lock itself, so that
	it cannot rotate away from the hart whose locked access is being accepted at that very
	clockedge: that would leave the grant on another hart with the lock set, and the write-back
	which releases it could never issue. The rotation as it was needed no such guard, never firing
	on a clockcycle the granted hart was requesting, and an accepted access implies a requesting
	hart; the quantum term does fire then, hence the guard.
- A load-reserved, and the read phase of an atomic memory operation, raise the Wishbone bus lock,
	which lib/wb_arbiter.sv turns into a grant hold: while it is set the granted hart cannot change and
	every other hart is held busy, which reaches instruction fetching through memctrl.pu.sv, hence a
	hart that is not granted executes nothing at all. It is released by the lock owner's next accepted
	access that does not carry it, ie: the store-conditional's store, or the atomic memory operation's
	write-back. Instruction fetches interleaved inside that window carry the lock, so that they hold it
	rather than release it; every other access the hart can make inside that window either carries it
	too, the data-cache's own write-back and refill, or is suppressed for the duration, the
	cache-coherency path.
	A store-conditional is allowed to issue no store at all: branched over, which is what gcc emits for
	a compare-and-swap whose compare fails, its reservation cancelled, or with no store-conditional
	after the load-reserved.
	With `ATOMIC_COHERENCE` null, nothing bounds when the releasing access comes: such an abandoned
	sequence holds the bus until that hart's next load, store or atomic. That access is forced to miss
	the data-cache as well, so that it reaches the bus and releases the lock whether or not it hits: a
	load's data-cache-hit is invalidated, and written back first when dirty, and a store is made in
	memory, the bytes that it writes being invalidated in its data-cache. Being forced to miss, that
	access does not take part in the cache-coherency protocol: a store leaves stale the copies that the
	other harts' data-caches hold of the bytes it writes, which its own data-cache then reads back on
	its next load of them, and a load can return data from memory older than a dirty copy that another
	hart's data-cache holds. That access is therefore to be an atomic one, or one to data that no other
	hart may cache, ie: the path of a failed compare-and-swap is to make one before touching shared
	data. A retry loop holding a load-reserved and no other data access, ie:
	`1: lr.w t0,(a0); bnez t0,1b`, issues none and starves the other harts for as long as it spins; use
	instead the compare-and-swap shape, whose store-conditional is inside the loop. Note that the
	starvation is not observed to be one-sided: the holder stops making progress as well rather than
	running on, so a lock left held wedges the whole machine rather than merely losing a hart. A
	store-conditional's success being decided at decode (`_amoUnit_lrValid`), breaking the lock early
	would let one report success after another hart had interposed.
	With `ATOMIC_COHERENCE` non-null, the lock is held for as long as the reservation lasts, and it is
	the reservation which is ended: on a coherency ring, while the access last presented by a hart is a
	load-reserved, its next load, store or atomic waits, and the hart releases the lock first with a
	read of the reserved word selecting no byte, which cancels the reservation; it does so as well as
	soon as the reservation is cancelled by anything but a memory access, ie: a fetch redirect (a
	mispredicted branch, a jump, a trap), a fence, a system instruction or a store-conditional to
	another address, which issues no store. Every access but the store-conditional's store thus comes
	after the release, and takes part in the cache-coherency protocol. As a branch or a return
	predicted right is no redirect, a jalr, a backward jal and a backward branch predicted taken cancel
	a reservation as well on a coherency ring, none of which a constrained LR/SC loop takes between its
	load-reserved and its store-conditional: a loop which follows a load-reserved whose
	store-conditional does not come thus releases the lock at its first iteration, a return does at
	once, and a store-conditional reached through such a jump fails. Hence a retry loop holding a
	load-reserved and no other data access, ie: `1: lr.w t0,(a0); bnez t0,1b`, releases the bus and the
	ring between its load-reserveds, and stops neither the other harts nor their loads of that word. A
	stretch of instructions making no memory access, taking no jump backward and no jalr, after an
	abandoned load-reserved, still holds the lock until its end, and the holder then stops the other
	harts rather than merely running ahead of them. A load-reserved of a device register is to be
	followed by its store-conditional: the read which releases it reaches the device, which does not
	tell it apart from a read, a device ignoring the byte select; and a trap may come between the two.
	Without a ring, the access which follows a locked one is forced to miss the data-cache, so that it
	reaches the bus and releases the lock, the data-cache being alone.
- The alternate link register x5/t0 is not supported by the return-address stack, which recognizes only
	x1/ra: a call is JAL or JALR with rd x1, a return is JALR with rd x0 and rs1 x1, hence the
	return-address-stack hints that the RISC-V spec defines for x5 are not implemented. That is a
	prediction policy and never an architectural one, as every JALR is resolved in EX and redirected
	to its exact target; an x5 based call or return merely costs the two issue slots of a fetch
	redirect instead of being predicted. x5 is ignored by both the push and the pop, hence it never
	unbalances the stack, and the prediction of surrounding x1 call/return pairs is never degraded.
	Insure the toolchain is not built with -msave-restore: the millicode routines that it calls are
	entered by a JALR writing x5 and return through a JALR reading x5, neither of which is predicted.
- Load and store encodings whose func3 is 3'b011 or 3'b111 issue a memory operation with sel == 0 instead of trapping.
	On a ring of more than two harts, such a load is a sync, as described for the fences above, and
	returns an undefined value; elsewhere, a simulation-only monitor of dcache.sv, compiled in when
	`SIMULATION_MONITOR` is defined, reports it.
- The "P" packed-SIMD extension is implemented in part, under `PURV32P`: what is in, what is left
	out and how an encoding left out behaves are in [P-EXTENSION.md](P-EXTENSION.md).
