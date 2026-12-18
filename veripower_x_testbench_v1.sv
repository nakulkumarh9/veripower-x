`timescale 1ns/1ps
module tb_veripower_x;
logic clk; logic reset_n;
initial begin clk = 0; forever #5 clk = ~clk; end
logic        psel, penable, pwrite;
logic [11:0] paddr;
logic [31:0] pwdata;
logic [31:0] prdata;
logic        pready, pslverr;
logic [4:0]  domain_activity;
logic [7:0]  cpu_utilization, gpu_utilization, npu_utilization;
logic [7:0]  temperature_c, battery_percent;
logic [1:0]  requested_voltage_level, requested_frequency_level;
logic        pmic_voltage_request, pmic_voltage_ack;
logic        pll_frequency_request, pll_frequency_ack, pll_locked;
logic [4:0]  domain_quiesce_request, domain_quiesce_ack;
logic [4:0]  retention_save_request, retention_save_ack;
logic [4:0]  retention_restore_request, retention_restore_ack;
logic [4:0]  isolation_enable, power_switch_on, power_good;
logic [4:0]  clock_enable_request;
logic        irq;
logic [7:0]  interrupt_status, fault_status;
logic [2:0]  system_power_state;
logic [1:0]  applied_performance_level;
logic        thermal_alert, battery_alert;
veripower_x #(.IDLE_THRESHOLD(16),.SLEEP_THRESHOLD(64),.DVFS_TIMEOUT(32),.DOMAIN_TIMEOUT(64)) dut (
.clk(clk),.reset_n(reset_n),.psel(psel),.penable(penable),.pwrite(pwrite),.paddr(paddr),.pwdata(pwdata),.prdata(prdata),.pready(pready),.pslverr(pslverr),
.domain_activity(domain_activity),.cpu_utilization(cpu_utilization),.gpu_utilization(gpu_utilization),.npu_utilization(npu_utilization),
.temperature_c(temperature_c),.battery_percent(battery_percent),
.requested_voltage_level(requested_voltage_level),.requested_frequency_level(requested_frequency_level),
.pmic_voltage_request(pmic_voltage_request),.pmic_voltage_ack(pmic_voltage_ack),
.pll_frequency_request(pll_frequency_request),.pll_frequency_ack(pll_frequency_ack),.pll_locked(pll_locked),
.domain_quiesce_request(domain_quiesce_request),.domain_quiesce_ack(domain_quiesce_ack),
.retention_save_request(retention_save_request),.retention_save_ack(retention_save_ack),
.retention_restore_request(retention_restore_request),.retention_restore_ack(retention_restore_ack),
.isolation_enable(isolation_enable),.power_switch_on(power_switch_on),.power_good(power_good),.clock_enable_request(clock_enable_request),
.irq(irq),.interrupt_status(interrupt_status),.fault_status(fault_status),.system_power_state(system_power_state),
.applied_performance_level(applied_performance_level),.thermal_alert(thermal_alert),.battery_alert(battery_alert));
always_ff @(posedge clk or negedge reset_n) begin
if (!reset_n) begin pmic_voltage_ack <= 1'b0; pll_frequency_ack <= 1'b0; pll_locked <= 1'b1; end
else begin
if (pmic_voltage_request && !pmic_voltage_ack) pmic_voltage_ack <= 1'b1;
else if (!pmic_voltage_request) pmic_voltage_ack <= 1'b0;
if (pll_frequency_request && !pll_frequency_ack) pll_frequency_ack <= 1'b1;
else if (!pll_frequency_request) pll_frequency_ack <= 1'b0;
pll_locked <= 1'b1;
end
end
genvar g;
generate
for (g = 0; g < 5; g++) begin : domain_model
always_ff @(posedge clk or negedge reset_n) begin
if (!reset_n) begin
domain_quiesce_ack[g] <= 1'b0; retention_save_ack[g] <= 1'b0; retention_restore_ack[g] <= 1'b0; power_good[g] <= 1'b1;
end else begin
if (domain_quiesce_request[g] && !domain_quiesce_ack[g]) domain_quiesce_ack[g] <= 1'b1;
else if (!domain_quiesce_request[g]) domain_quiesce_ack[g] <= 1'b0;
if (retention_save_request[g] && !retention_save_ack[g]) retention_save_ack[g] <= 1'b1;
else if (!retention_save_request[g]) retention_save_ack[g] <= 1'b0;
if (retention_restore_request[g] && !retention_restore_ack[g]) retention_restore_ack[g] <= 1'b1;
else if (!retention_restore_request[g]) retention_restore_ack[g] <= 1'b0;
power_good[g] <= power_switch_on[g];
end
end
end
endgenerate
task automatic apb_write(input logic [11:0] addr, input logic [31:0] data);
@(posedge clk); psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b1; paddr <= addr; pwdata <= data;
@(posedge clk); penable <= 1'b1;
@(posedge clk); while (!pready) @(posedge clk);
psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0;
endtask
task automatic apb_read(input logic [11:0] addr, output logic [31:0] data);
@(posedge clk); psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b0; paddr <= addr;
@(posedge clk); penable <= 1'b1;
@(posedge clk); while (!pready) @(posedge clk);
data = prdata; psel <= 1'b0; penable <= 1'b0;
endtask
int error_count = 0;
logic [31:0] rdata;

task automatic check(input string name, input logic cond);
  if (!cond) begin $display("[FAIL] %s", name); error_count++; end
  else begin $display("[PASS] %s", name); end
endtask

// Wait until cond-style flag is true or timeout (cycles)
task automatic wait_cycles(input int n);
  repeat (n) @(posedge clk);
endtask

localparam logic [2:0] SYS_ACTIVE=0, SYS_ECO=1, SYS_IDLE=2, SYS_SLEEP=3, SYS_THERM=4, SYS_FAULT=5;

initial begin
  reset_n = 0; psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
  domain_activity = 5'b11111; cpu_utilization = 8'd50; gpu_utilization = 8'd40; npu_utilization = 8'd30;
  temperature_c = 8'd40; battery_percent = 8'd80;
  repeat (10) @(posedge clk); reset_n = 1; repeat (5) @(posedge clk);

  $display("\n=== Test 1: VERSION register ===");
  apb_read(12'h028, rdata);
  check("VERSION == 0x56505810", rdata === 32'h56505810);

  $display("\n=== Test 2: Reset defaults ===");
  apb_read(12'h004, rdata);
  $display("  STATUS = 0x%08h", rdata);
  check("No faults after reset", fault_status === 8'h00);
  check("All domains powered after reset", power_switch_on === 5'b11111);
  check("Isolation released after reset", isolation_enable === 5'b00000);
  check("IRQ low after reset", irq === 1'b0);
  apb_read(12'h000, rdata); check("CTRL reset value == 1", rdata === 32'h1);
  apb_read(12'h00C, rdata); check("DOMAIN_EN reset value == 0x1F", rdata[4:0] === 5'h1F);

  $display("\n=== Test 3: PERF = 3 reaches level 3 ===");
  apb_write(12'h008, 32'h0000_0003);
  wait_cycles(150);
  $display("  applied_performance_level=%0d  V/F=%0d/%0d", applied_performance_level, requested_voltage_level, requested_frequency_level);
  check("DVFS settled at level 3", applied_performance_level === 2'd3);
  apb_read(12'h038, rdata);
  $display("  DVFS_COUNT=%0d", rdata);
  check("DVFS transitions counted", rdata != 0);
  check("No DVFS fault", fault_status[0] === 1'b0);

  $display("\n=== Test 4: Thermal critical ===");
  temperature_c = 8'd105; wait_cycles(10);
  check("Thermal alert asserted", thermal_alert === 1'b1);
  check("State == THERMAL", system_power_state === SYS_THERM);
  wait_cycles(30);
  check("Non-memory domains powered off in thermal critical", power_switch_on === 5'b01000);
  check("Fault bit2 (thermal critical) latched", fault_status[2] === 1'b1);
  temperature_c = 8'd50; wait_cycles(60);
  check("Thermal alert cleared after cooldown", thermal_alert === 1'b0);
  check("Domains powered back on after cooldown", power_switch_on === 5'b11111);

  $display("\n=== Test 5: Battery critical ===");
  battery_percent = 8'd5; wait_cycles(10);
  check("Battery alert asserted", battery_alert === 1'b1);
  check("Fault bit3 (battery critical) latched", fault_status[3] === 1'b1);
  battery_percent = 8'd90; wait_cycles(60);
  check("Battery alert cleared", battery_alert === 1'b0);

  $display("\n=== Test 5b: Fault / IRQ write-1-to-clear ===");
  apb_read(12'h010, rdata); $display("  IRQ_STATUS=0x%02h", rdata[7:0]);
  check("IRQ_STATUS has events", rdata[7:0] != 0);
  apb_write(12'h010, 32'h0000_00FF);
  apb_write(12'h018, 32'h0000_00FF);
  wait_cycles(3);
  check("FAULT cleared", fault_status === 8'h00);
  check("IRQ_STATUS cleared", interrupt_status === 8'h00);
  check("IRQ deasserted", irq === 1'b0);
  wait_cycles(10);
  check("State not FAULT after clearing", system_power_state !== SYS_FAULT);

  $display("\n=== Test 6: Idle -> Sleep ===");
  domain_activity = 5'b00000; cpu_utilization = 8'd0; gpu_utilization = 8'd0; npu_utilization = 8'd0;
  wait_cycles(150);
  $display("  state=%0d power_switch_on=%b perf=%0d", system_power_state, power_switch_on, applied_performance_level);
  check("State == SLEEP", system_power_state === SYS_SLEEP);
  check("Only MEMORY domain powered in sleep", power_switch_on === 5'b01000);
  check("Performance dropped to level 0", applied_performance_level === 2'd0);

  $display("\n=== Test 7: Wake ===");
  domain_activity = 5'b11111; cpu_utilization = 8'd200; gpu_utilization = 8'd180; npu_utilization = 8'd150;
  wait_cycles(250);
  $display("  state=%0d power_switch_on=%b perf=%0d", system_power_state, power_switch_on, applied_performance_level);
  check("State == ACTIVE after wake", system_power_state === SYS_ACTIVE);
  check("All domains back on", power_switch_on === 5'b11111);
  check("Clocks enabled on all domains", clock_enable_request === 5'b11111);
  check("Isolation released", isolation_enable === 5'b00000);
  check("Performance back to level 3", applied_performance_level === 2'd3);
  check("No faults after wake", fault_status === 8'h00);

  $display("\n=== Test 8: Register readback ===");
  apb_read(12'h01C, rdata); $display("  TEMP=%0d", rdata[7:0]);  check("TEMP == 50", rdata[7:0] === 8'd50);
  apb_read(12'h020, rdata); $display("  BATT=%0d", rdata[7:0]);  check("BATTERY == 90", rdata[7:0] === 8'd90);
  apb_read(12'h024, rdata); $display("  UTIL=%0d", rdata[7:0]);  check("UTIL ~ 200 (>=190)", rdata[7:0] >= 8'd190);
  apb_read(12'h040, rdata); $display("  PRED=%0d", rdata[7:0]);
  apb_read(12'h044, rdata); $display("  POLICY=0x%02h", rdata[7:0]); check("POLICY perf == 3", rdata[1:0] === 2'd3);
  apb_read(12'h034, rdata); $display("  CYCLES=%0d", rdata);    check("CYCLE_COUNT running", rdata > 32'd500);
  apb_read(12'h03C, rdata); $display("  DOMAIN_COUNT=%0d", rdata); check("DOMAIN_COUNT nonzero", rdata != 0);

  $display("\n=== Test 9: IRQ mask / status ===");
  apb_write(12'h014, 32'h0000_0000);
  apb_read (12'h014, rdata); check("IRQ_MASK readback == 0", rdata[7:0] === 8'h00);
  temperature_c = 8'd75; wait_cycles(10);   // warm -> thermal event
  check("IRQ masked while event pending", (interrupt_status != 0) && (irq === 1'b0));
  apb_write(12'h014, 32'h0000_00FF);
  wait_cycles(2);
  check("IRQ asserts after unmask", irq === 1'b1);
  apb_write(12'h010, 32'h0000_00FF);
  wait_cycles(2);
  check("IRQ clears after W1C", irq === 1'b0);
  temperature_c = 8'd40; wait_cycles(10);

  $display("\n=== Test 10: APB error responses ===");
  @(posedge clk); psel <= 1; penable <= 0; pwrite <= 0; paddr <= 12'hFFC;
  @(posedge clk); penable <= 1; #1;
  check("pslverr on invalid address", pslverr === 1'b1);
  @(posedge clk); psel <= 0; penable <= 0;
  @(posedge clk); psel <= 1; penable <= 0; pwrite <= 1; paddr <= 12'h028; pwdata <= 32'h0;
  @(posedge clk); penable <= 1; #1;
  check("pslverr on write to read-only VERSION", pslverr === 1'b1);
  @(posedge clk); psel <= 0; penable <= 0; pwrite <= 0;
  apb_read(12'h028, rdata);
  check("VERSION unchanged", rdata === 32'h56505810);

  $display("\n=== Test 11: QoS floor ===");
  cpu_utilization = 8'd0; gpu_utilization = 8'd0; npu_utilization = 8'd0; domain_activity = 5'b11111;
  apb_write(12'h008, 32'h0000_0000);
  apb_write(12'h030, 32'h0000_0002);
  wait_cycles(150);
  $display("  perf=%0d", applied_performance_level);
  check("QoS floor holds perf >= 2", applied_performance_level >= 2'd2);

  repeat (20) @(posedge clk);
  $display("\n========================================");
  if (error_count == 0) $display("  ALL CHECKS PASSED");
  else $display("  FAILED: %0d error(s)", error_count);
  $display("========================================\n");
  $finish;
end
initial begin #2_000_000; $display("[ERROR] Simulation timeout"); $finish; end
initial begin $dumpfile("tb_veripower_x.vcd"); $dumpvars(0, tb_veripower_x); end
endmodule
