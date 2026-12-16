# VeriPower X

**A synthesizable SystemVerilog power-management controller for multi-domain SoCs.**

VeriPower X manages performance and power for a five-domain SoC (CPU, GPU, NPU, Memory, Peripheral). It combines DVFS, workload-aware policy, thermal and battery protection, and a power-gating sequencer with retention and isolation. Software controls it through an APB register interface.

- Technology-independent RTL (generic FPGA / ASIC flow)
- Single module: `rtl/veripower_x.sv`
- Verified in simulation with Verilator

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

## Power-down / power-up sequence (per domain)

```
Power down:  ON -> QUIESCE -> SAVE -> ISOLATE -> OFF
Power up:    OFF -> POWERUP -> PGOOD -> RESTORE -> DEISO -> CLOCK -> ON
Any handshake timeout or power-good loss -> ERROR (cleared through DOMAIN_FAULT)
```

---

## Integration notes

- Workload activity and utilization inputs must be synchronous to `clk`.
- Multi-bit sensor inputs (`temperature_c`, `battery_percent`) must be held stable long enough for the sampling filter.
- PMIC, PLL and domain acknowledgements are level handshakes and must return low after the request is deasserted. `power_good` must reflect the real rail status.
- This module is the controller only. Isolation cells, power switches, PMIC and PLL are not included.

---

## Simulation

Tested with [Verilator](https://www.veripool.org/verilator/) (5.x):

```bash
verilator --lint-only -Wno-fatal --top-module veripower_x rtl/veripower_x.sv
```

A directed self-checking testbench covers register access, DVFS ramp, idle/sleep/wake, thermal and battery protection, DVFS timeout faults and domain power-good faults.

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
