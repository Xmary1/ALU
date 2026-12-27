# Pipelined Priority-Queued ALU (SystemVerilog)

A pipelined 4-operation **ALU** with a parameterized priority instruction queue, FIFO tie-breaking, and credit-based backpressure, originally built during **AMD Summer Practice 2026** and refactored with a cycle-accurate, class-based **SystemVerilog** verification environment simulated in **Cadence Xcelium**.

## Architecture

```mermaid
flowchart LR
    In[instruction, instruction_valid] --> Q[Priority Queue<br/>INT_QUEUE_SIZE = 4]
    Wait[wait_before_execute] --> W[wait_count]
    Q -->|available != 0| BV[buffer_valid]
    W -->|dequeue| DE[Decode]
    Q -->|lowest priority<br/>then FIFO seq| DE
    DE --> EX[Execute<br/>ADD / SUB / AND / OR]
    EX --> ST[Store<br/>regfile 4×8-bit]
    ST --> Out[result, result_valid]
```

* **Priority Queue (`instruction_queue`):** Parameterized buffer (`INT_QUEUE_SIZE = 4`, configurable) storing 16-bit instructions with valid flags and a 32-bit arrival sequence counter (`queue_seq`). On each `dequeue`, the arbiter selects the valid slot with the **lowest numeric priority value** (`0` = highest, `15` = lowest), breaking ties in FIFO arrival order.
* **Dispatch Throttling (`wait_count`):** Loads `wait_before_execute` (`[1:0]`) after each dequeue and stalls further dispatches until the counter returns to `0`.
* **Credit-Based Backpressure (`buffer_valid`):** Tracks free slots with `available`, decrementing on `push` and incrementing on `result_valid` via `next_available` so idle cycles never leak queue credits.
* **Pipeline Stages:** `Decode → Execute → Store → Output`, computing 8-bit zero-extended results (`ADD`, `SUB`, `AND`, `OR`) and writing each result into a 4-entry, 8-bit register file (`regfile[0:3]`, currently write-only with no external read port).

## Instruction Format (16-bit)

| Bits | Field | Description |
| :--- | :--- | :--- |
| `[15:14]` | `opcode` | `2'b00` = `ADD`, `2'b01` = `SUB`, `2'b10` = `AND`, `2'b11` = `OR` |
| `[13:12]` | `reg_dest` | Destination register index (`0–3`) |
| `[11:8]` | `operand_a` | 4-bit unsigned operand A (zero-extended to 8 bits) |
| `[7:4]` | `operand_b` | 4-bit unsigned operand B (zero-extended to 8 bits) |
| `[3:0]` | `priority` | Scheduling priority (`4'd0` = highest, `4'd15` = lowest) |

> **Note on arithmetic:** `ADD` and `SUB` zero-extend both 4-bit operands to 8 bits, so `ADD` never overflows (`max = 30`) and `SUB` underflow wraps in 8-bit two's complement (e.g., `5 - 9 = 252` / `8'hFC`).

## Bugs Found & Fixed (Refactor)

* **Credit-leak deadlock:** Replaced `credits_pending` (which decremented every idle cycle and permanently locked `buffer_valid = 0` after 4 idle clocks) with `buffer_valid <= (next_available != 0)` derived directly from `available`.
* **Register file truncation:** Widened `regfile` from `[3:0]` to `[7:0]` so stored results match the 8-bit ALU output without discarding the upper nibble.
* **Width parameterization & safety:** Derived `free_idx`/`sel_idx` (`IDX_W`) and `available` (`CNT_W`) from `INT_QUEUE_SIZE`, guarded `push` with `free_found`, and explicitly zero-extended ALU operands.
* **Scoreboard reordering race:** Replaced the priority-only `pending` lookup with a cycle-accurate reference model mirroring `pending`, `sb_available`, `sb_wait_count`, and all 4 pipeline stages.
* **Stimulus clock-edge race:** Moved `wait_before_execute` from an asynchronous `always #13` block into the `negedge clk` `driver` clocking block and reset `seq_ctr` on reset.

## Verification Environment

The testbench uses a layered OOP SystemVerilog architecture (`test_in` / `test_out` interfaces with `clocking` blocks and `modport`s):

| Component | Role |
| :--- | :--- |
| `Transaction` | Holds randomized 16-bit instructions and sampled I/O fields |
| `Generator` | Generates `NUM_TRANSACTIONS` (15) constrained-random instructions over a mailbox |
| `Driver` | Drives instructions synchronously on `negedge clk`, injects a 6-cycle post-reset idle gap (exceeding `INT_QUEUE_SIZE`) and random 25% idle bubbles, and randomizes `wait_before_execute` (`0–3`) |
| `Monitor_IN` / `MonitorOut` | Passively sample DUT inputs and outputs on `negedge clk` via clocking blocks |
| `Scoreboard` | Lockstep reference model checking both `result_valid` timing and 8-bit `result` data |
| `Environment` | Connects mailboxes, runs reset and worker threads, and enforces a `TIMEOUT_CYCLES` (300) watchdog |

### Simulation Result (Cadence Xcelium `25.03-s001`)

* **Outcome:** `15/15 checked` — **`Matches=14, Mismatches=1`** (simulation finished at `Time=430`, waveform dumped to `alu.vcd`).
* **Deadlock & priority reordering verified:** Queue stayed alive across the idle gap from `Time=20` to `Time=100`, and higher-priority instructions overtook queued lower-priority ones (e.g., `7590` with `prio=0` at `T=170` and `4262` with `prio=2` at `T=200` both executed before `4249` with `prio=9` sent at `T=160`).
* **Known testbench startup artifact:** The single mismatch (`[SB] VALID MISMATCH Time=20 exp_valid=0 got_valid=x (got_res=x)`) is **not an RTL bug**. Because the monitors start before reset settles, they sample the initial `T=0` `x → 0` clock edge; that spurious error increments `mismatches` to `1` and ends the `completed + mismatches < 15` loop right before the 15th instruction (`12a2`, sent at `T=400`) drains out of the pipeline.

## How to Run

Because the testbench uses SystemVerilog OOP features (`class`, `mailbox`, `clocking`, `randomize()`), run it with a full SystemVerilog simulator (Cadence Xcelium, Synopsys VCS, Questa, or Aldec Riviera-PRO) rather than Icarus Verilog:

```bash
xrun -sv alu.sv tb_alu.sv
```

*(Also runs directly on EDA Playground with Cadence Xcelium `25.03`.)*
