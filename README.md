# VeriPower X

**A synthesizable SystemVerilog power-management controller for multi-domain SoCs.**

VeriPower X manages performance and power for a five-domain SoC (CPU, GPU, NPU, Memory, Peripheral). It combines DVFS, workload-aware policy, thermal and battery protection, and a power-gating sequencer with retention and isolation. Software controls it through an APB register interface.

- Technology-independent RTL (generic FPGA / ASIC flow)
- Single file: `veripower_x_final.sv`
- Lint-clean and simulated with Verilator

---

## Features

| Block | Description |
|---|---|
| **DVFS engine** | 4 performance levels. Voltage rises before frequency; frequency drops before voltage. PMIC/PLL request-ack handshakes with timeout fault. |
| **Workload policy** | Smoothed CPU/GPU/NPU utilization, trend-based peak prediction, idle and sleep detection, software QoS floor. |
| **Thermal manager** | Normal / Warm (70 °C) / Hot (85 °C) / Critical (100 °C) with hysteresis and immediate escalation. |
| **Battery manager** | Low (20 %) and Critical (8 %) thresholds with hysteresis. |
| **Power-domain sequencers** | One FSM per domain: quiesce, save, isolate, power off; power on, power-good, restore, de-isolate, clock enable. |
| **Dependency closure** | Enabling a domain automatically powers the domains it depends on (configurable matrix). |
| **Interrupts and faults** | Maskable IRQ, write-1-to-clear status, per-domain fault reporting. |
| **Safety** | Reset asserts asynchronously and releases synchronously. Handshake inputs go through 2-flop synchronizers. Sensor inputs use a stable-sample filter. |
| **Observability** | Cycle counter, DVFS transition counter, domain transition counter, predicted-load register. |

---

## Architecture (block diagram)

```mermaid
flowchart TB
    SW["Software / CPU<br/>APB3 bus"] <--> REGS["Register file<br/>CTRL, PERF, QOS, IRQ, FAULT"]

    TEMP["temperature_c"] --> FILT["Stable-sample filter"]
    BATT["battery_percent"] --> FILT
    FILT --> THERM["Thermal FSM<br/>Normal / Warm / Hot / Critical"]
    FILT --> BMON["Battery monitor<br/>Low / Critical"]

    UTIL["CPU / GPU / NPU utilization<br/>domain_activity"] --> SMOOTH["Smoothing, trend prediction,<br/>idle counter"]

    REGS --> POLICY["Policy engine<br/>performance level"]
    SMOOTH --> POLICY
    THERM --> POLICY
    BMON --> POLICY

    POLICY --> DVFS["DVFS FSM"]
    DVFS <--> PMICPLL["PMIC / PLL<br/>request and ack"]

    POLICY --> DEP["Dependency closure<br/>target domain mask"]
    REGS --> DEP
    THERM --> DEP
    BMON --> DEP

    DEP --> SEQ["5x Domain sequencers<br/>CPU, GPU, NPU, MEM, PERIPH"]
    SEQ <--> HS["quiesce / save / restore ack<br/>power_good"]
    SEQ --> OUTS["isolation_enable<br/>power_switch_on<br/>clock_enable_request"]

    THERM --> EVT["Event and IRQ logic"]
    BMON --> EVT
    DVFS --> EVT
    SEQ --> EVT
    EVT --> REGS
    REGS --> IRQ["irq output"]
```

---

## RTL schematic

Elaborated RTL netlist of the top module `veripower_x`, generated with Quartus Prime Lite 25.1 (RTL Viewer, Cyclone V target). It shows the complete controller in one view: the APB register file, sensor filters, policy logic, DVFS FSM and the five domain sequencers. The viewer splits the full design over several pages, and this image is page 1.

<p align="center">
  <img src="docs/rtl_schematic.png" alt="RTL schematic of VeriPower X generated in Quartus Prime Lite RTL Viewer" width="100%">
</p>

---

## Workflows

### 1. Overall control flow

```mermaid
flowchart TD
    A["Every clock cycle"] --> B["Sample sensors and utilization"]
    B --> C["Compute smoothed utilization,<br/>predicted peak, idle count"]
    C --> D["Start with software performance request"]
    D --> E{"Auto PM enabled<br/>and idle?"}
    E -- "Idle over IDLE_THRESHOLD" --> F["Cap level at 1"]
    E -- "Idle over SLEEP_THRESHOLD" --> G["Level 0 and gate domains"]
    E -- "Predicted load high" --> H["Raise level by 1"]
    E -- "No change" --> I
    F --> I["Apply QoS floor"]
    G --> I
    H --> I
    I --> J{"Battery low?"}
    J -- Yes --> K["Cap level at 1"]
    J -- No --> L
    K --> L{"Thermal level?"}
    L -- "Warm" --> M["Cap level at 2"]
    L -- "Hot" --> N["Cap level at 1"]
    L -- "Critical" --> O["Force level 0"]
    L -- "Normal" --> P
    M --> P{"Battery critical?"}
    N --> P
    O --> Q
    P -- Yes --> Q["Level 0, only MEMORY powered"]
    P -- No --> R["Final policy level"]
    Q --> R
    R --> S["DVFS FSM moves toward the level"]
    R --> T["Domain sequencers power domains up or down"]
```

### 2. DVFS state machine

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> VUP: target voltage higher
    IDLE --> FUP: target frequency higher
    IDLE --> FDOWN: target frequency lower
    IDLE --> VDOWN: target voltage lower
    VUP --> WAIT_LOW: PMIC ack
    FUP --> WAIT_LOW: PLL ack and lock
    FDOWN --> WAIT_LOW: PLL ack and lock
    VDOWN --> WAIT_LOW: PMIC ack
    WAIT_LOW --> IDLE: acks released
    VUP --> FAULT: timeout
    FUP --> FAULT: timeout
    FDOWN --> FAULT: timeout
    VDOWN --> FAULT: timeout
    WAIT_LOW --> FAULT: timeout
    FAULT --> IDLE: software clears FAULT bit 0
```

Ordering rule: voltage goes **up before** frequency, and frequency goes **down before** voltage.

### 3. Power-domain sequencer (one per domain)

```mermaid
stateDiagram-v2
    [*] --> ON
    ON --> QUIESCE: domain no longer needed
    QUIESCE --> SAVE: quiesce ack
    SAVE --> ISOLATE: save ack
    ISOLATE --> OFF
    OFF --> POWERUP: domain needed again
    POWERUP --> PGOOD
    PGOOD --> RESTORE: power good
    RESTORE --> DEISO: restore ack
    DEISO --> CLOCK
    CLOCK --> ON
    ON --> ERROR: power good lost
    QUIESCE --> ERROR: timeout
    SAVE --> ERROR: timeout
    PGOOD --> ERROR: timeout
    RESTORE --> ERROR: timeout
    ERROR --> OFF: software clears DOMAIN_FAULT
```

### 4. Thermal state machine

```mermaid
stateDiagram-v2
    [*] --> NORMAL
    NORMAL --> WARM: temp at or above 70
    NORMAL --> HOT: temp at or above 85
    NORMAL --> CRITICAL: temp at or above 100
    WARM --> HOT: temp at or above 85
    WARM --> CRITICAL: temp at or above 100
    WARM --> NORMAL: temp below 67
    HOT --> CRITICAL: temp at or above 100
    HOT --> WARM: temp below 82
    CRITICAL --> HOT: temp below 95
```

Escalation is immediate. De-escalation needs a 3 to 5 degree margin (hysteresis) so the state does not flap.

### 5. System power state

```mermaid
stateDiagram-v2
    [*] --> ACTIVE
    ACTIVE --> ECO: level 2
    ACTIVE --> IDLE: level 1 or idle
    IDLE --> SLEEP: long idle or battery critical
    SLEEP --> ACTIVE: workload returns
    ACTIVE --> THERMAL: temperature critical
    ACTIVE --> FAULT: DVFS or domain fault
    THERMAL --> ACTIVE: cooled and recovered
    FAULT --> ACTIVE: faults cleared
```

Priority from highest to lowest: THERMAL, FAULT, SLEEP, IDLE, ECO, ACTIVE.

### 6. Example: entering sleep and waking up

```mermaid
sequenceDiagram
    participant W as Workload
    participant C as VeriPower X
    participant D as DVFS and PMIC/PLL
    participant P as Power domain

    W->>C: utilization drops to zero
    C->>C: idle counter reaches SLEEP_THRESHOLD
    C->>D: policy level 0
    D-->>C: frequency down, then voltage down (acks)
    C->>P: quiesce request
    P-->>C: quiesce ack
    C->>P: retention save request
    P-->>C: save ack
    C->>P: isolation on, power switch off
    Note over C,P: only MEMORY stays powered
    W->>C: activity returns
    C->>P: power switch on
    P-->>C: power_good
    C->>P: restore request
    P-->>C: restore ack
    C->>P: isolation off, clock enable
    C->>D: voltage up, then frequency up
```

---

## Domains

| Index | Domain |
|---|---|
| 0 | CPU |
| 1 | GPU |
| 2 | NPU |
| 3 | Memory (always on) |
| 4 | Peripheral |

---

## System power states

| Value | State | Meaning |
|---|---|---|
| 0 | ACTIVE | Full performance |
| 1 | ECO | Performance level 2 |
| 2 | IDLE | Low performance or idle detected |
| 3 | SLEEP | Long idle or critical battery, only Memory powered |
| 4 | THERMAL | Critical temperature, forced to level 0 |
| 5 | FAULT | DVFS or domain fault pending |

---

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `IDLE_THRESHOLD` | 16 | Idle cycles before IDLE state |
| `SLEEP_THRESHOLD` | 256 | Idle cycles before SLEEP (domains gated) |
| `DVFS_TIMEOUT` | 1024 | Cycles to wait for PMIC/PLL ack |
| `DOMAIN_TIMEOUT` | 4096 | Cycles to wait for domain handshakes |
| `TEMP_WARM / HOT / CRITICAL` | 70 / 85 / 100 | Thermal thresholds (°C) |
| `BATTERY_LOW / CRITICAL` | 20 / 8 | Battery thresholds (%) |
| `DOMAIN_DEPENDENCIES` | CPU, GPU, NPU, Peripheral depend on Memory | 5x5 dependency matrix, row N = domains required by domain N |

---

## Register map (APB, 12-bit address)

| Offset | Name | Access | Description |
|---|---|---|---|
| 0x000 | CTRL | RW | Bit 0 = automatic power management enable (reset = 1) |
| 0x004 | STATUS | RO | System state, voltage/frequency level, DVFS state, domain-on and fault flags |
| 0x008 | PERF | RW | [1:0] software performance request; [3:2] applied level (read) |
| 0x00C | DOMAIN_EN | RW | [4:0] domain enable mask |
| 0x010 | IRQ_STATUS | W1C | Interrupt status |
| 0x014 | IRQ_MASK | RW | Interrupt mask |
| 0x018 | FAULT | W1C | Fault status (writing bit 0 also clears a DVFS fault) |
| 0x01C | TEMP | RO | Filtered temperature |
| 0x020 | BATTERY | RO | Filtered battery percentage |
| 0x024 | UTIL | RO | Peak smoothed utilization |
| 0x028 | VERSION | RO | `0x56505810` |
| 0x02C | DOMAIN_FAULT | W1C | Per-domain fault, write 1 to clear and recover |
| 0x030 | QOS | RW | [1:0] minimum performance floor |
| 0x034 | CYCLE_COUNT | RO | Free-running cycle counter |
| 0x038 | DVFS_COUNT | RO | Completed DVFS transitions |
| 0x03C | DOMAIN_COUNT | RO | Domain power-down transitions |
| 0x040 | PREDICTED | RO | Predicted peak utilization |
| 0x044 | POLICY | RO | Policy level, thermal level, battery flags |

Access to an invalid address, or a write to a read-only register, returns `PSLVERR`.

### Interrupt / fault bits

| Bit | IRQ_STATUS | FAULT |
|---|---|---|
| 0 | Thermal alert | DVFS fault |
| 1 | Battery low | Domain fault |
| 2 | DVFS fault | Thermal critical |
| 3 | Domain fault | Battery critical |
| 4 | Thermal critical | - |
| 5 | Battery critical | - |

---

## Integration notes

- Workload activity and utilization inputs must be synchronous to `clk`.
- Multi-bit sensor inputs (`temperature_c`, `battery_percent`) must be held stable long enough for the sampling filter.
- PMIC, PLL and domain acknowledgements are level handshakes and must return low after the request is deasserted. `power_good` must reflect the real rail status.
- This module is the controller only. Isolation cells, power switches, PMIC and PLL are not included.

---

## Simulation

Lint check with [Verilator](https://www.veripool.org/verilator/) (5.x):

```bash
verilator --lint-only -Wno-fatal --top-module veripower_x veripower_x_final.sv
```

---

## Known limitations

- Voltage level and frequency level currently follow the same policy level (no separate V/F table).
- Sensor capture uses a stable-sample filter and needs a source-side hold protocol.
- Not yet verified with formal tools, UPF power intent or coverage-driven verification.

---

## Author

**Nakul Kumar H**, B.E. at NIE, Mysuru
GitHub: [@nakulkumarh9](https://github.com/nakulkumarh9)

## License

See [LICENSE](LICENSE).
