// VeriPower X - Final integrated SoC power-management controller
// Technology-independent synthesizable SystemVerilog RTL
// Target: RTL Bench / generic FPGA or ASIC RTL flow
//
// Domains: 0=CPU, 1=GPU, 2=NPU, 3=MEMORY, 4=PERIPHERAL
// Memory is retained as the always-on infrastructure domain.
// DOMAIN_DEPENDENCIES: five rows of five bits; row N lists domains required
// by domain N. Default: CPU/GPU/NPU/PERIPHERAL depend on MEMORY.
//
// Integration contract:
// - Workload activity/utilization inputs are synchronous to clk.
// - Multi-bit sensors must be held stable long enough for the sampling filter.
// - PMIC/PLL/domain acknowledgements are level handshakes and must return low
//   after request deassertion. power_good must reflect the actual rail status.
// - This controller does not implement physical PMIC, PLL, isolation, or switch cells.

module vpx_sync2 #(
    parameter integer W = 1,
    parameter logic [W-1:0] RESET_VALUE = '0
)(
    input logic clk, input logic rst_n,
    input logic [W-1:0] d, output logic [W-1:0] q
);
    logic [W-1:0] meta;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin meta <= RESET_VALUE; q <= RESET_VALUE; end
        else begin meta <= d; q <= meta; end
    end
endmodule

module veripower_x #(
    parameter integer IDLE_THRESHOLD = 16,
    parameter integer SLEEP_THRESHOLD = 256,
    parameter integer DVFS_TIMEOUT = 1024,
    parameter integer DOMAIN_TIMEOUT = 4096,
    parameter integer TEMP_WARM = 70,
    parameter integer TEMP_HOT = 85,
    parameter integer TEMP_CRITICAL = 100,
    parameter integer BATTERY_LOW = 20,
    parameter integer BATTERY_CRITICAL = 8,
    parameter logic [24:0] DOMAIN_DEPENDENCIES = {
        5'b01000, 5'b00000, 5'b01000, 5'b01000, 5'b01000
    }
)(
    input logic clk, input logic reset_n,
    // APB3-like register interface
    input logic psel, input logic penable, input logic pwrite,
    input logic [11:0] paddr, input logic [31:0] pwdata,
    output logic [31:0] prdata, output logic pready, output logic pslverr,
    // Synchronous workload telemetry
    input logic [4:0] domain_activity,
    input logic [7:0] cpu_utilization, gpu_utilization, npu_utilization,
    // Asynchronous sensor buses; stable-sample filter applied internally
    input logic [7:0] temperature_c, battery_percent,
    // PMIC / PLL handshakes
    output logic [1:0] requested_voltage_level,
    output logic [1:0] requested_frequency_level,
    output logic pmic_voltage_request, input logic pmic_voltage_ack,
    output logic pll_frequency_request, input logic pll_frequency_ack,
    input logic pll_locked,
    // Power-domain handshakes
    output logic [4:0] domain_quiesce_request,
    input logic [4:0] domain_quiesce_ack,
    output logic [4:0] retention_save_request,
    input logic [4:0] retention_save_ack,
    output logic [4:0] retention_restore_request,
    input logic [4:0] retention_restore_ack,
    output logic [4:0] isolation_enable,
    output logic [4:0] power_switch_on,
    input logic [4:0] power_good,
    output logic [4:0] clock_enable_request,
    // Interrupt and status outputs
    output logic irq, output logic [7:0] interrupt_status,
    output logic [7:0] fault_status, output logic [2:0] system_power_state,
    output logic [1:0] applied_performance_level,
    output logic thermal_alert, output logic battery_alert
);

    // Register map
    localparam logic [11:0] A_CTRL=12'h000, A_STATUS=12'h004,
      A_PERF=12'h008, A_DOMAIN_EN=12'h00C, A_IRQ_STATUS=12'h010,
      A_IRQ_MASK=12'h014, A_FAULT=12'h018, A_TEMP=12'h01C,
      A_BATTERY=12'h020, A_UTIL=12'h024, A_VERSION=12'h028,
      A_DOMAIN_FAULT=12'h02C, A_QOS=12'h030, A_CYCLE_COUNT=12'h034,
      A_DVFS_COUNT=12'h038, A_DOMAIN_COUNT=12'h03C,
      A_PREDICTED=12'h040, A_POLICY=12'h044;

    localparam logic [2:0] SYS_ACTIVE=3'd0, SYS_ECO=3'd1, SYS_IDLE=3'd2,
      SYS_SLEEP=3'd3, SYS_THERM=3'd4, SYS_FAULT=3'd5;
    localparam logic [3:0] PD_ON=4'd0, PD_QUIESCE=4'd1, PD_SAVE=4'd2,
      PD_ISOLATE=4'd3, PD_OFF=4'd4, PD_POWERUP=4'd5, PD_PGOOD=4'd6,
      PD_RESTORE=4'd7, PD_DEISO=4'd8, PD_CLOCK=4'd9, PD_ERROR=4'd10;
    localparam logic [2:0] DV_IDLE=3'd0, DV_VUP=3'd1, DV_FUP=3'd2,
      DV_FDOWN=3'd3, DV_VDOWN=3'd4, DV_WAIT_LOW=3'd5, DV_FAULT=3'd6;

    // Asynchronous assertion, synchronous reset release.
    logic [1:0] reset_pipe;
    logic rst_n;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) reset_pipe <= 2'b00;
        else reset_pipe <= {reset_pipe[0],1'b1};
    end
    assign rst_n = reset_pipe[1];

    // Synchronize single-bit asynchronous handshakes.
    logic pmic_ack_s, pll_ack_s, pll_lock_s;
    logic [4:0] qack_s, save_ack_s, restore_ack_s, pgood_s;
    vpx_sync2 #(.W(3),.RESET_VALUE(3'b000)) u_dvfs_sync(
        .clk(clk),.rst_n(rst_n),.d({pmic_voltage_ack,pll_frequency_ack,pll_locked}),
        .q({pmic_ack_s,pll_ack_s,pll_lock_s}));
    vpx_sync2 #(.W(15),.RESET_VALUE(15'b0)) u_domain_ack_sync(
        .clk(clk),.rst_n(rst_n),
        .d({domain_quiesce_ack,retention_save_ack,retention_restore_ack}),
        .q({qack_s,save_ack_s,restore_ack_s}));
    vpx_sync2 #(.W(5),.RESET_VALUE(5'b11111)) u_pgood_sync(
        .clk(clk),.rst_n(rst_n),.d(power_good),.q(pgood_s));

    // Stable-sample sensor capture. This requires a source-side hold protocol;
    // repeated sampling alone is not a general coherent multi-bit CDC solution.
    logic [7:0] temp_s1,temp_s2,temp_value,batt_s1,batt_s2,batt_value;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            temp_s1<=8'd25; temp_s2<=8'd25; temp_value<=8'd25;
            batt_s1<=8'd100; batt_s2<=8'd100; batt_value<=8'd100;
        end else begin
            temp_s1<=temperature_c; temp_s2<=temp_s1;
            if (temp_s1==temp_s2) temp_value<=temp_s2;
            batt_s1<=battery_percent; batt_s2<=batt_s1;
            if (batt_s1==batt_s2) batt_value<=batt_s2;
        end
    end

    logic [31:0] control_reg;
    logic [4:0] domain_enable_reg,domain_fault,domain_target_on,domain_on_flags;
    logic [7:0] irq_mask_reg,irq_status_reg,fault_reg;
    logic [1:0] software_perf,qos_floor,policy_perf,policy_voltage,policy_frequency;
    logic [7:0] cpu_util_q,gpu_util_q,npu_util_q;
    logic [7:0] cpu_prev,gpu_prev,npu_prev,util_peak,predicted_peak;
    logic [15:0] idle_count;
    logic [1:0] thermal_level,thermal_next;
    logic battery_low,battery_critical;
    logic [2:0] dvfs_state;
    logic [15:0] dvfs_timer;
    logic [1:0] current_voltage,current_frequency;
    logic [3:0] domain_state[0:4];
    logic [15:0] domain_timer[0:4];
    logic [31:0] cycle_counter,dvfs_transition_counter,domain_transition_counter;
    logic addr_valid,addr_ro,apb_access,apb_write,apb_wr_ok;
    logic therm_q,batt_low_q,batt_crit_q,therm_crit_q,dvfs_fault_q;
    logic [4:0] domain_fault_q;
    integer dep_i,dep_j,seq_i;

    // APB decode
    always_comb begin
        addr_valid=1'b1; addr_ro=1'b0;
        case (paddr)
            A_CTRL,A_PERF,A_DOMAIN_EN,A_IRQ_STATUS,A_IRQ_MASK,A_FAULT,
            A_DOMAIN_FAULT,A_QOS: ;
            A_STATUS,A_TEMP,A_BATTERY,A_UTIL,A_VERSION,A_CYCLE_COUNT,
            A_DVFS_COUNT,A_DOMAIN_COUNT,A_PREDICTED,A_POLICY: addr_ro=1'b1;
            default: addr_valid=1'b0;
        endcase
    end
    assign apb_access=psel&&penable;
    assign apb_write=apb_access&&pwrite;
    assign pready=1'b1;
    assign pslverr=apb_access&&(!addr_valid||(pwrite&&addr_ro));
    assign apb_wr_ok=apb_write&&!pslverr;

    assign thermal_alert=(thermal_level!=0);
    assign battery_alert=battery_low;
    assign interrupt_status=irq_status_reg;
    assign fault_status=fault_reg;
    assign irq=|(irq_status_reg&irq_mask_reg);
    assign applied_performance_level=current_frequency;

    always_comb begin
        prdata=32'b0;
        case (paddr)
            A_CTRL: prdata=control_reg;
            A_STATUS: prdata={3'b0,domain_fault,3'b0,domain_on_flags,5'b0,
                              dvfs_state,current_frequency,current_voltage,1'b0,system_power_state};
            A_PERF: prdata={28'b0,current_frequency,software_perf};
            A_DOMAIN_EN: prdata={27'b0,domain_enable_reg};
            A_IRQ_STATUS: prdata={24'b0,irq_status_reg};
            A_IRQ_MASK: prdata={24'b0,irq_mask_reg};
            A_FAULT: prdata={24'b0,fault_reg};
            A_TEMP: prdata={24'b0,temp_value};
            A_BATTERY: prdata={24'b0,batt_value};
            A_UTIL: prdata={24'b0,util_peak};
            A_VERSION: prdata=32'h56505810;
            A_DOMAIN_FAULT: prdata={27'b0,domain_fault};
            A_QOS: prdata={30'b0,qos_floor};
            A_CYCLE_COUNT: prdata=cycle_counter;
            A_DVFS_COUNT: prdata=dvfs_transition_counter;
            A_DOMAIN_COUNT: prdata=domain_transition_counter;
            A_PREDICTED: prdata={24'b0,predicted_peak};
            A_POLICY: prdata={24'b0,2'b0,battery_critical,battery_low,thermal_level,policy_perf};
            default: prdata=32'b0;
        endcase
    end

    wire ev_thermal=thermal_alert&&!therm_q;
    wire ev_batt_low=battery_low&&!batt_low_q;
    wire ev_batt_critical=battery_critical&&!batt_crit_q;
    wire ev_thermal_critical=(thermal_level==2'd3)&&!therm_crit_q;
    wire ev_dvfs_fault=(dvfs_state==DV_FAULT)&&!dvfs_fault_q;
    wire ev_domain_fault=|(domain_fault&~domain_fault_q);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            control_reg<=32'h1; domain_enable_reg<=5'b11111;
            irq_mask_reg<=8'hFF; irq_status_reg<=0; fault_reg<=0;
            software_perf<=2'd3; qos_floor<=0;
            therm_q<=0; batt_low_q<=0; batt_crit_q<=0; therm_crit_q<=0;
            dvfs_fault_q<=0; domain_fault_q<=0;
        end else begin
            therm_q<=thermal_alert; batt_low_q<=battery_low;
            batt_crit_q<=battery_critical; therm_crit_q<=(thermal_level==2'd3);
            dvfs_fault_q<=(dvfs_state==DV_FAULT); domain_fault_q<=domain_fault;
            if (apb_wr_ok) begin
                case (paddr)
                    A_CTRL: control_reg<=pwdata;
                    A_PERF: software_perf<=pwdata[1:0];
                    A_DOMAIN_EN: domain_enable_reg<=pwdata[4:0];
                    A_IRQ_STATUS: irq_status_reg<=irq_status_reg&~pwdata[7:0];
                    A_IRQ_MASK: irq_mask_reg<=pwdata[7:0];
                    A_FAULT: fault_reg<=fault_reg&~pwdata[7:0];
                    A_QOS: qos_floor<=pwdata[1:0];
                    default: ;
                endcase
            end
            // New events override simultaneous software clears.
            if (ev_thermal) irq_status_reg[0]<=1'b1;
            if (ev_batt_low) irq_status_reg[1]<=1'b1;
            if (ev_dvfs_fault) begin irq_status_reg[2]<=1'b1; fault_reg[0]<=1'b1; end
            if (ev_domain_fault) begin irq_status_reg[3]<=1'b1; fault_reg[1]<=1'b1; end
            if (ev_thermal_critical) begin irq_status_reg[4]<=1'b1; fault_reg[2]<=1'b1; end
            if (ev_batt_critical) begin irq_status_reg[5]<=1'b1; fault_reg[3]<=1'b1; end
        end
    end

    // Utilization smoothing and bounded trend prediction.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cpu_util_q<=0; gpu_util_q<=0; npu_util_q<=0;
            cpu_prev<=0; gpu_prev<=0; npu_prev<=0;
            util_peak<=0; predicted_peak<=0; idle_count<=0;
        end else begin
            cpu_prev<=cpu_util_q; gpu_prev<=gpu_util_q; npu_prev<=npu_util_q;
            cpu_util_q<=cpu_util_q-(cpu_util_q>>2)+(cpu_utilization>>2);
            gpu_util_q<=gpu_util_q-(gpu_util_q>>2)+(gpu_utilization>>2);
            npu_util_q<=npu_util_q-(npu_util_q>>2)+(npu_utilization>>2);
            if (cpu_util_q>=gpu_util_q && cpu_util_q>=npu_util_q) util_peak<=cpu_util_q;
            else if (gpu_util_q>=npu_util_q) util_peak<=gpu_util_q;
            else util_peak<=npu_util_q;
            if ((cpu_util_q>cpu_prev)||(gpu_util_q>gpu_prev)||(npu_util_q>npu_prev)) begin
                if (util_peak>8'd223) predicted_peak<=8'hFF;
                else predicted_peak<=util_peak+8'd32;
            end else predicted_peak<=util_peak;
            if ((util_peak<8'd4)&&!(|domain_activity)) begin
                if (idle_count!=16'hFFFF) idle_count<=idle_count+1'b1;
            end else idle_count<=0;
        end
    end

    // Thermal state machine with hysteresis and immediate escalation.
    always_comb begin
        thermal_next=thermal_level;
        case (thermal_level)
            2'd0: begin
                if (temp_value>=TEMP_CRITICAL) thermal_next=2'd3;
                else if (temp_value>=TEMP_HOT) thermal_next=2'd2;
                else if (temp_value>=TEMP_WARM) thermal_next=2'd1;
            end
            2'd1: begin
                if (temp_value>=TEMP_CRITICAL) thermal_next=2'd3;
                else if (temp_value>=TEMP_HOT) thermal_next=2'd2;
                else if (temp_value+8'd3<TEMP_WARM) thermal_next=2'd0;
            end
            2'd2: begin
                if (temp_value>=TEMP_CRITICAL) thermal_next=2'd3;
                else if (temp_value+8'd3<TEMP_HOT) thermal_next=2'd1;
            end
            default: if (temp_value+8'd5<TEMP_CRITICAL) thermal_next=2'd2;
        endcase
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin thermal_level<=0; battery_low<=0; battery_critical<=0; end
        else begin
            thermal_level<=thermal_next;
            if (batt_value<=BATTERY_LOW) battery_low<=1'b1;
            else if (batt_value>=BATTERY_LOW+5) battery_low<=1'b0;
            if (batt_value<=BATTERY_CRITICAL) battery_critical<=1'b1;
            else if (batt_value>=BATTERY_CRITICAL+5) battery_critical<=1'b0;
        end
    end

    // Policy: predictive workload adjustment, QoS floor, and safety overrides.
    always_comb begin
        policy_perf=software_perf;
        if (control_reg[0]) begin
            if ((predicted_peak<8'd20)&&(policy_perf>2'd1)) policy_perf=2'd1;
            if ((idle_count>=IDLE_THRESHOLD)&&(policy_perf>2'd1)) policy_perf=2'd1;
            if (idle_count>=SLEEP_THRESHOLD) policy_perf=2'd0;
            if ((predicted_peak>8'd200)&&(policy_perf<2'd3)) policy_perf=policy_perf+1'b1;
        end
        if (policy_perf<qos_floor) policy_perf=qos_floor;
        if (battery_low&&(policy_perf>2'd1)) policy_perf=2'd1;
        if ((thermal_level==2'd1)&&(policy_perf>2'd2)) policy_perf=2'd2;
        if ((thermal_level==2'd2)&&(policy_perf>2'd1)) policy_perf=2'd1;
        if (battery_critical||(thermal_level==2'd3)) policy_perf=2'd0;
        policy_voltage=policy_perf; policy_frequency=policy_perf;
    end

    always_comb begin
        if (thermal_level==2'd3) system_power_state=SYS_THERM;
        else if ((fault_reg!=0)||(dvfs_state==DV_FAULT)||(|domain_fault)) system_power_state=SYS_FAULT;
        else if ((control_reg[0]&&(idle_count>=SLEEP_THRESHOLD))||battery_critical) system_power_state=SYS_SLEEP;
        else if ((control_reg[0]&&(idle_count>=IDLE_THRESHOLD))||(policy_perf<=2'd1)) system_power_state=SYS_IDLE;
        else if (policy_perf==2'd2) system_power_state=SYS_ECO;
        else system_power_state=SYS_ACTIVE;
    end

    // DVFS: voltage-up before frequency-up; frequency-down before voltage-down.
    // Each request remains asserted until ack; then ack must return low.
    always_comb begin
        requested_voltage_level=current_voltage;
        requested_frequency_level=current_frequency;
        if (dvfs_state==DV_VUP) requested_voltage_level=current_voltage+1'b1;
        else if ((dvfs_state==DV_VDOWN)&&(current_voltage!=0)) requested_voltage_level=current_voltage-1'b1;
        if (dvfs_state==DV_FUP) requested_frequency_level=current_frequency+1'b1;
        else if ((dvfs_state==DV_FDOWN)&&(current_frequency!=0)) requested_frequency_level=current_frequency-1'b1;
    end
    assign pmic_voltage_request=(dvfs_state==DV_VUP)||(dvfs_state==DV_VDOWN);
    assign pll_frequency_request=(dvfs_state==DV_FUP)||(dvfs_state==DV_FDOWN);
    wire dvfs_timeout=(dvfs_timer>=DVFS_TIMEOUT-1);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dvfs_state<=DV_IDLE; dvfs_timer<=0; current_voltage<=0; current_frequency<=0;
            dvfs_transition_counter<=0;
        end else begin
            case (dvfs_state)
                DV_IDLE: begin
                    dvfs_timer<=0;
                    if (!pmic_ack_s && !pll_ack_s) begin
                        if (policy_voltage>current_voltage) dvfs_state<=DV_VUP;
                        else if (policy_frequency>current_frequency) dvfs_state<=DV_FUP;
                        else if (policy_frequency<current_frequency) dvfs_state<=DV_FDOWN;
                        else if (policy_voltage<current_voltage) dvfs_state<=DV_VDOWN;
                    end
                end
                DV_VUP: begin
                    if (pmic_ack_s) begin
                        current_voltage<=current_voltage+1'b1; dvfs_state<=DV_WAIT_LOW;
                        dvfs_timer<=0; dvfs_transition_counter<=dvfs_transition_counter+1'b1;
                    end else if (dvfs_timeout) begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
                    else dvfs_timer<=dvfs_timer+1'b1;
                end
                DV_FUP: begin
                    if (pll_ack_s&&pll_lock_s) begin
                        current_frequency<=current_frequency+1'b1; dvfs_state<=DV_WAIT_LOW;
                        dvfs_timer<=0; dvfs_transition_counter<=dvfs_transition_counter+1'b1;
                    end else if (dvfs_timeout) begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
                    else dvfs_timer<=dvfs_timer+1'b1;
                end
                DV_FDOWN: begin
                    if (pll_ack_s&&pll_lock_s) begin
                        current_frequency<=current_frequency-1'b1; dvfs_state<=DV_WAIT_LOW;
                        dvfs_timer<=0; dvfs_transition_counter<=dvfs_transition_counter+1'b1;
                    end else if (dvfs_timeout) begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
                    else dvfs_timer<=dvfs_timer+1'b1;
                end
                DV_VDOWN: begin
                    if (pmic_ack_s) begin
                        current_voltage<=current_voltage-1'b1; dvfs_state<=DV_WAIT_LOW;
                        dvfs_timer<=0; dvfs_transition_counter<=dvfs_transition_counter+1'b1;
                    end else if (dvfs_timeout) begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
                    else dvfs_timer<=dvfs_timer+1'b1;
                end
                DV_WAIT_LOW: begin
                    if (!pmic_ack_s&&!pll_ack_s) begin dvfs_state<=DV_IDLE; dvfs_timer<=0; end
                    else if (dvfs_timeout) begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
                    else dvfs_timer<=dvfs_timer+1'b1;
                end
                DV_FAULT: begin
                    dvfs_timer<=0;
                    if (apb_wr_ok&&(paddr==A_FAULT)&&pwdata[0]) dvfs_state<=DV_IDLE;
                end
                default: begin dvfs_state<=DV_FAULT; dvfs_timer<=0; end
            endcase
        end
    end

    // Dependency closure: each enabled domain brings in its prerequisites.
    // Five passes are sufficient for a five-node dependency graph.
    logic [4:0] domain_target_work;
    always_comb begin
        domain_target_work=domain_enable_reg|5'b01000;
        if ((thermal_level==2'd3)||battery_critical) domain_target_work=5'b01000;
        if (control_reg[0] && (idle_count >= SLEEP_THRESHOLD))
            domain_target_work=5'b01000;
        for (dep_i=0;dep_i<5;dep_i=dep_i+1)
            for (dep_j=0;dep_j<5;dep_j=dep_j+1)
                if (domain_target_work[dep_j])
                    domain_target_work=domain_target_work|DOMAIN_DEPENDENCIES[dep_j*5 +: 5];
        domain_target_on=domain_target_work|5'b01000;
    end

    // Domain outputs. Isolation is released in PD_DEISO before clocks are enabled.
    genvar g;
    generate for (g=0;g<5;g=g+1) begin: GEN_DOMAIN_OUTPUTS
        assign domain_quiesce_request[g]=(domain_state[g]==PD_QUIESCE);
        assign retention_save_request[g]=(domain_state[g]==PD_SAVE);
        assign retention_restore_request[g]=(domain_state[g]==PD_RESTORE);
        assign isolation_enable[g]=!((domain_state[g]==PD_DEISO)||
                                     (domain_state[g]==PD_CLOCK)||(domain_state[g]==PD_ON));
        assign clock_enable_request[g]=(domain_state[g]==PD_CLOCK)||(domain_state[g]==PD_ON)||
                                      (domain_state[g]==PD_QUIESCE)||(domain_state[g]==PD_SAVE);
        assign power_switch_on[g]=!((domain_state[g]==PD_OFF)||(domain_state[g]==PD_ERROR));
        assign domain_on_flags[g]=(domain_state[g]==PD_ON);
    end endgenerate

    // Five independent power-domain sequencers.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            domain_fault<=0; domain_transition_counter<=0;
            for (seq_i=0;seq_i<5;seq_i=seq_i+1) begin domain_state[seq_i]<=PD_ON; domain_timer[seq_i]<=0; end
        end else begin
            for (seq_i=0;seq_i<5;seq_i=seq_i+1) begin
                case (domain_state[seq_i])
                    PD_ON: begin
                        domain_timer[seq_i]<=0;
                        if (!pgood_s[seq_i]) begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                        else if (!domain_target_on[seq_i] && !qack_s[seq_i]) begin
                            domain_state[seq_i]<=PD_QUIESCE;
                            domain_transition_counter<=domain_transition_counter+1'b1;
                        end
                    end
                    PD_QUIESCE: begin
                        if (qack_s[seq_i] && !save_ack_s[seq_i]) begin domain_state[seq_i]<=PD_SAVE; domain_timer[seq_i]<=0; end
                        else if (domain_timer[seq_i]>=DOMAIN_TIMEOUT-1) begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                        else domain_timer[seq_i]<=domain_timer[seq_i]+1'b1;
                    end
                    PD_SAVE: begin
                        if (save_ack_s[seq_i]) begin domain_state[seq_i]<=PD_ISOLATE; domain_timer[seq_i]<=0; end
                        else if (domain_timer[seq_i]>=DOMAIN_TIMEOUT-1) begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                        else domain_timer[seq_i]<=domain_timer[seq_i]+1'b1;
                    end
                    PD_ISOLATE: begin domain_state[seq_i]<=PD_OFF; domain_timer[seq_i]<=0; end
                    PD_OFF: begin
                        domain_timer[seq_i]<=0;
                        if (domain_target_on[seq_i]) domain_state[seq_i]<=PD_POWERUP;
                    end
                    PD_POWERUP: begin domain_state[seq_i]<=PD_PGOOD; domain_timer[seq_i]<=0; end
                    PD_PGOOD: begin
                        if (pgood_s[seq_i] && !restore_ack_s[seq_i]) begin domain_state[seq_i]<=PD_RESTORE; domain_timer[seq_i]<=0; end
                        else if (domain_timer[seq_i]>=DOMAIN_TIMEOUT-1) begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                        else domain_timer[seq_i]<=domain_timer[seq_i]+1'b1;
                    end
                    PD_RESTORE: begin
                        if (restore_ack_s[seq_i]) begin domain_state[seq_i]<=PD_DEISO; domain_timer[seq_i]<=0; end
                        else if (domain_timer[seq_i]>=DOMAIN_TIMEOUT-1) begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                        else domain_timer[seq_i]<=domain_timer[seq_i]+1'b1;
                    end
                    PD_DEISO: begin domain_state[seq_i]<=PD_CLOCK; domain_timer[seq_i]<=0; end
                    PD_CLOCK: begin domain_state[seq_i]<=PD_ON; domain_timer[seq_i]<=0; end
                    PD_ERROR: begin
                        domain_timer[seq_i]<=0;
                        if (apb_wr_ok&&(paddr==A_DOMAIN_FAULT)&&pwdata[seq_i]) begin
                            domain_fault[seq_i]<=1'b0; domain_state[seq_i]<=PD_OFF;
                        end
                    end
                    default: begin domain_state[seq_i]<=PD_ERROR; domain_fault[seq_i]<=1'b1; end
                endcase
            end
        end
    end

    // Always-on cycle counter.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_counter<=0;
        else cycle_counter<=cycle_counter+1'b1;
    end

endmodule
