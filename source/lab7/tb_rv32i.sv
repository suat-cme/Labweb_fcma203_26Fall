//==========================================================================
// tb_rv32i.sv - Instruction-by-instruction lockstep testbench
//
//   DUT (multicpu_top) and Spike run the same program:
//     - imem.hex / dmem.hex are loaded into the DUT SRAM here in the TB,
//       so the DUT itself carries no memory-init parameters and stays
//       fully synthesizable.
//     - ref_trace.txt (converted from Spike --log-commits) is the golden
//       reference. Each time the DUT retires one instruction (its FSM
//       returns to S0/FETCH), the TB compares against the next ref line:
//         * PC of the retired instruction
//         * 32-bit instruction encoding
//         * all 32 general-purpose registers (shadow regfile follows Spike)
//         * store memory write address + data
//
//   Program start address is given by START_PC below and matches the base
//   of imem.hex: $readmemh loads imem.hex at sram word (START_PC[15:0]>>2).
//
//   Compatible with both Vivado xsim and Icarus Verilog (-g2012).
//==========================================================================
`timescale 1ns/1ps

module tb_rv32i;

    //----------------------------------------------------------------------
    // Parameters: start_pc cooperates with the base address of imem.hex
    //----------------------------------------------------------------------
    localparam [31:0]  START_PC    = 32'h8000_0000;   // == link.ld .text base
    localparam [31:0]  DATA_BASE   = 32'h8000_3000;   // == link.ld .data base
    localparam integer IMEM_WORD0  = (START_PC[15:0]  >> 2);  // sram word 0
    localparam integer DMEM_WORD0  = (DATA_BASE[15:0] >> 2);  // sram word 0xC00
    localparam integer IMEM_WORDS  = 3072;            // 12 KB text window
    localparam integer DMEM_WORDS  = 512;             // 2 KB data window
    localparam integer MAX_ERROR_INSTR = 5;   // stop after 5 erroneous instructions
    localparam integer MAX_CYCLES      = 500000;

    //----------------------------------------------------------------------
    // Clock / reset / start_pc / DUT
    //   start_pc is an input SIGNAL of the DUT (not a parameter): the
    //   verification environment drives it, and the same value decides
    //   where imem.hex is loaded into the SRAM (sram word START_PC[15:0]>>2).
    //----------------------------------------------------------------------
    reg         clk;
    reg         reset;
    reg  [31:0] start_pc;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    multi_cycle_CPU_top #(
        .AW (14)
    ) dut (
        .clk      (clk),
        .reset    (reset),
        .start_pc (start_pc)
    );

    //----------------------------------------------------------------------
    // Golden-reference bookkeeping
    //----------------------------------------------------------------------
    reg  [31:0] shadow [0:31];      // shadow register file, follows Spike
    integer     fd;
    integer     rc;
    reg  [31:0] ref_pc;
    reg  [31:0] ref_enc;
    integer     ref_rdnum;
    reg  [31:0] ref_rdval;
    reg  [31:0] ref_ldaddr;
    reg  [31:0] ref_staddr;
    reg  [31:0] ref_stval;
    reg  [8*128-1:0] ref_dis;       // disassembly text (spaces -> '_')

    integer     errors;             // total mismatch count (all kinds)
    integer     err_instr;          // number of instructions that had >=1 mismatch
    integer     instr_count;
    integer     cycles;
    integer     i;
    integer     k;

    reg  [31:0] fetch_pc;           // PC of the instruction being fetched now
    reg         have_fetch;         // 0 until the first fetch cycle is seen
    reg         instr_failed;       // current instruction had a mismatch
    reg         sim_done;           // stop request; single top-level $finish below

    // Reference-side source operands of the retiring instruction, captured
    // from the shadow regfile BEFORE the retiring instruction's writeback
    // is applied (i.e. the values the instruction actually consumed).
    reg  [31:0] ref_rs1val;
    reg  [31:0] ref_rs2val;
    reg  [31:0] ref_imm;

    // Store compare temporaries (lane-masked for sb/sh)
    reg  [31:0] dut_stword;
    reg         st_ok;

    //----------------------------------------------------------------------
    // Immediate decoder (same rules as imm_gen.v, used for error reports)
    //----------------------------------------------------------------------
    function [31:0] imm_of;
        input [31:0] inst;
        begin
            case (inst[6:0])
                7'b0010011,                       // OP-IMM
                7'b0000011,                       // LOAD
                7'b1100111:                       // JALR
                    imm_of = {{20{inst[31]}}, inst[31:20]};
                7'b0100011:                       // STORE
                    imm_of = {{20{inst[31]}}, inst[31:25], inst[11:7]};
                7'b1100011:                       // BRANCH
                    imm_of = {{19{inst[31]}}, inst[31], inst[7],
                              inst[30:25], inst[11:8], 1'b0};
                7'b0110111,                       // LUI
                7'b0010111:                       // AUIPC
                    imm_of = {inst[31:12], 12'b0};
                7'b1101111:                       // JAL
                    imm_of = {{11{inst[31]}}, inst[31], inst[19:12],
                              inst[20], inst[30:21], 1'b0};
                default:
                    imm_of = 32'b0;
            endcase
        end
    endfunction

    //----------------------------------------------------------------------
    // X-aware print helpers: an unknown (X/Z) value is printed as <X>
    // instead of raw 'x' hex digits, so a quick glance tells "this value
    // is unknown" apart from a legitimate value that merely differs.
    //----------------------------------------------------------------------
    task print_val32;
        input [8*48-1:0] name;
        input [31:0]     v;
        begin
            if (^v === 1'bx)
                $display("%0s = <X: unknown/undriven>", name);
            else
                $display("%0s = 0x%08h", name, v);
        end
    endtask

    task print_pair32;
        input [8*48-1:0] name;
        input [31:0]     dv;
        input [31:0]     rv;
        begin
            if ((^dv === 1'bx) && (^rv === 1'bx))
                $display("%0s : DUT = <X>  REF = <X>", name);
            else if (^dv === 1'bx)
                $display("%0s : DUT = <X: unknown/undriven>  REF = 0x%08h", name, rv);
            else if (^rv === 1'bx)
                $display("%0s : DUT = 0x%08h  REF = <X: unknown>", name, dv);
            else
                $display("%0s : DUT = 0x%08h  REF = 0x%08h", name, dv, rv);
        end
    endtask

    //----------------------------------------------------------------------
    // FSM state name (debug prints only)
    //----------------------------------------------------------------------
    function [8*10-1:0] state_name;
        input [3:0] s;
        begin
            case (s)
                4'd0:    state_name = "S0_FETCH";
                4'd1:    state_name = "S1_DECODE";
                4'd2:    state_name = "S2_MEMADR";
                4'd3:    state_name = "S3_MEMREAD";
                4'd4:    state_name = "S4_MEMWB";
                4'd5:    state_name = "S5_MEMWRITE";
                4'd6:    state_name = "S6_EXER";
                4'd7:    state_name = "S7_ALUWB";
                4'd8:    state_name = "S8_EXEI";
                4'd9:    state_name = "S9_LUI";
                4'd10:   state_name = "S10_EXJALR";
                4'd11:   state_name = "S11_WBJALR";
                4'd12:   state_name = "S12_JAL";
                4'd13:   state_name = "S13_BR";
                default: state_name = "UNKNOWN";
            endcase
        end
    endfunction

    //----------------------------------------------------------------------
    // dump_dut_state: DUT internal registers at the compare point.
    // Called on EVERY error so the DUT's actual results are always visible,
    // even when some of them are X.
    //----------------------------------------------------------------------
    task dump_dut_state;
        begin
            $display("  ---- DUT internal state at compare point ----");
            if (^dut.u_control.present_state === 1'bx)
                $display("    FSM state = <X>");
            else
                $display("    FSM state = %0s (%0d)",
                         state_name(dut.u_control.present_state),
                         dut.u_control.present_state);
            print_val32("    PC (current fetch PC)", dut.pc);
            print_val32("    IR (retired instr)  ", dut.IR);
            print_val32("    A  (rs1 latch)      ", dut.A);
            print_val32("    B  (rs2 latch)      ", dut.B);
            print_val32("    ALUOut              ", dut.ALUOut);
            print_val32("    MDR                 ", dut.MDR);
            print_val32("    PCNext              ", dut.PCNext);
        end
    endtask

    //----------------------------------------------------------------------
    // dump_regfile: all 32 registers, DUT vs reference side by side,
    // mismatches flagged with '*'. Called on the FIRST error only.
    //----------------------------------------------------------------------
    task dump_regfile;
        integer kk;
        begin
            $display("  ---- register file: DUT vs REF (* = mismatch) ----");
            for (kk = 0; kk < 32; kk = kk + 1) begin
                if (dut.u_regfile.regs[kk] !== shadow[kk]) begin
                    if (^dut.u_regfile.regs[kk] === 1'bx)
                        $display("    x%0d : DUT = <X>        REF = 0x%08h  *", kk, shadow[kk]);
                    else
                        $display("    x%0d : DUT = 0x%08h  REF = 0x%08h  *",
                                 kk, dut.u_regfile.regs[kk], shadow[kk]);
                end else begin
                    $display("    x%0d : DUT = 0x%08h  REF = 0x%08h",
                             kk, dut.u_regfile.regs[kk], shadow[kk]);
                end
            end
        end
    endtask

    //----------------------------------------------------------------------
    // Common error report: PC / encoding / disassembly / source operands.
    // Source operands are printed with BOTH the DUT value and the
    // reference-model value:
    //   register operand : DUT = dut.A / dut.B (latched at decode),
    //                      REF = shadow regfile before this writeback
    //   immediate operand: DUT = dut.imm (actual imm_gen output),
    //                      REF = imm_of(ref_enc) (TB-side decode)
    // Which operands are printed depends on the instruction format:
    //   R-type: rs1, rs2        I-type/LOAD/JALR: rs1, imm
    //   S/B-type: rs1, rs2, imm U/J-type: imm only
    // If the DUT instruction register itself is X, operand decoding is
    // meaningless; the report says so explicitly and points at the most
    // likely cause (the fetch address was not covered by imem.hex).
    //----------------------------------------------------------------------
    task report_common;
        reg has_rs1;
        reg has_rs2;
        reg has_imm;
        reg [8*48-1:0] opname;
        begin
            if (^fetch_pc === 1'bx)
                $display("  failing instruction PC : DUT = <X: unknown>  REF = 0x%08h",
                         ref_pc);
            else
                $display("  failing instruction PC : DUT = 0x%08h  REF = 0x%08h",
                         fetch_pc, ref_pc);
            if (^dut.IR === 1'bx) begin
                // ---- DUT fetched unknown bits: cannot decode fields ------
                $display("  instruction encoding   : DUT = <X: unknown>  REF = 0x%08h", ref_enc);
                $display("  disassembly (REF)      : %0s", ref_dis);
                $display("  source operands        : cannot decode - DUT instruction encoding is X");
                if (^fetch_pc === 1'bx)
                    $display("  hint: PC itself is X - trace X propagation upstream (datapath/regs)");
                else begin
                    $display("  hint: the DUT fetched X at PC 0x%08h - check that imem.hex covers", fetch_pc);
                    $display("        this address and that start_pc matches the hex base");
                end
            end else begin
                // ---- normal report: decode operand usage by format -------
                case (dut.IR[6:0])
                    7'b0110011:  begin has_rs1 = 1'b1; has_rs2 = 1'b1; has_imm = 1'b0; end
                    7'b0010011,                           // OP-IMM
                    7'b0000011,                           // LOAD
                    7'b1100111: begin has_rs1 = 1'b1; has_rs2 = 1'b0; has_imm = 1'b1; end
                    7'b0100011,                           // STORE
                    7'b1100011: begin has_rs1 = 1'b1; has_rs2 = 1'b1; has_imm = 1'b1; end
                    7'b0110111,                           // LUI
                    7'b0010111,                           // AUIPC
                    7'b1101111: begin has_rs1 = 1'b0; has_rs2 = 1'b0; has_imm = 1'b1; end
                    default:     begin has_rs1 = 1'b1; has_rs2 = 1'b1; has_imm = 1'b1; end
                endcase
                if (^dut.IR[31:7] === 1'bx) begin
                    // opcode known but operand fields contain X
                    $display("  instruction encoding   : DUT = <partially X> 0x%08h  REF = 0x%08h",
                             dut.IR, ref_enc);
                end else begin
                    $display("  instruction encoding   : 0x%08h (binary %b)",
                             dut.IR, dut.IR);
                end
                $display("  disassembly            : %0s", ref_dis);
                if (has_rs1) begin
                    $swrite(opname, "  source operand rs1 = x%0d (register)  ", dut.IR[19:15]);
                    print_pair32(opname, dut.A, ref_rs1val);
                end
                if (has_rs2) begin
                    $swrite(opname, "  source operand rs2 = x%0d (register)  ", dut.IR[24:20]);
                    print_pair32(opname, dut.B, ref_rs2val);
                end
                if (has_imm)
                    print_pair32("  source operand imm (sign-extended)    ", dut.imm, ref_imm);
            end
            if (ref_ldaddr !== 32'hFFFFFFFF)
                $display("  load address (REF)    : 0x%08h", ref_ldaddr);
            // always show what the DUT actually produced
            dump_dut_state;
            if (errors == 1)
                dump_regfile;   // full side-by-side table on first error only
        end
    endtask

    //----------------------------------------------------------------------
    // retire_and_check: called once per retired instruction (at the S0
    // fetch cycle of the *next* instruction). At that moment:
    //   dut.IR  = retired instruction encoding
    //   dut.A/B = source operand values actually used by the DUT
    //   fetch_pc = PC of the retired instruction (captured one fetch ago)
    //----------------------------------------------------------------------
    task retire_and_check;
        begin
            // ---- fetch next golden reference line -------------------------
            rc = $fscanf(fd, "%h %h %d %h %h %h %h %s\n",
                         ref_pc, ref_enc, ref_rdnum, ref_rdval,
                         ref_ldaddr, ref_staddr, ref_stval, ref_dis);
            if (rc == -1) begin
                $display("============================================================");
                if (errors == 0)
                    $display("TEST PASSED: all %0d retired instructions match Spike", instr_count);
                else
                    $display("TEST FAILED: %0d erroneous instructions, %0d mismatch(es) in %0d retired instructions",
                             err_instr, errors, instr_count);
                $display("============================================================");
                sim_done = 1'b1;
                disable retire_and_check;
            end

            instr_count  = instr_count + 1;
            instr_failed = 1'b0;
            if (instr_count % 1000 == 0)
                $display("[info] %0d instructions compared, no mismatch so far",
                         instr_count);

            // ---- capture reference-side source operands ------------------
            // shadow still holds the architectural state at decode time of
            // the retiring instruction (its writeback is applied below)
            ref_rs1val = shadow[dut.IR[19:15]];
            ref_rs2val = shadow[dut.IR[24:20]];
            ref_imm    = imm_of(dut.IR);

            // ---- 1) PC and instruction encoding ---------------------------
            if ((ref_pc !== fetch_pc) || (ref_enc !== dut.IR)) begin
                errors = errors + 1;
                $display("[FAIL] instruction #%0d: PC/encoding divergence", instr_count);
                report_common;
                if (^fetch_pc === 1'bx)
                    $display("  DUT : PC = <X: unknown>");
                else
                    $display("  DUT : PC = 0x%08h", fetch_pc);
                print_val32("  DUT : encoding      ", dut.IR);
                $display("  REF : PC = 0x%08h  encoding = 0x%08h", ref_pc, ref_enc);
                $display("Fatal: control flow diverged, cannot resynchronize. Stopping.");
                sim_done = 1'b1;
                disable retire_and_check;
            end

            // ---- 2) apply reference writeback to the shadow regfile -------
            if ((ref_rdnum < 32) && (ref_rdnum != 0))
                shadow[ref_rdnum] = ref_rdval;

            // ---- 3) compare all 32 registers ------------------------------
            for (k = 0; k < 32; k = k + 1) begin
                if (dut.u_regfile.regs[k] !== shadow[k]) begin
                    errors       = errors + 1;
                    instr_failed = 1'b1;
                    $display("[FAIL] instruction #%0d: register value mismatch", instr_count);
                    report_common;
                    if (^dut.u_regfile.regs[k] === 1'bx)
                        $display("  register x%0d : DUT = <X: unknown>  REF = 0x%08h",
                                 k, shadow[k]);
                    else
                        $display("  register x%0d : DUT = 0x%08h  REF = 0x%08h",
                                 k, dut.u_regfile.regs[k], shadow[k]);
                end
            end

            // ---- 4) compare store memory write ----------------------------
            // Spike logs only the value the instruction actually stores:
            // full word for sw, one byte for sb, one halfword for sh.
            // Compare accordingly: sw checks the whole word; sb/sh check
            // only the lane(s) selected by the store address offset (the
            // neighbour bytes in that word are covered by earlier/later
            // stores and by the loads' register writeback checks).
            if (ref_staddr !== 32'hFFFFFFFF) begin
                dut_stword = dut.u_mem.u_sram.sram[(ref_staddr[15:0]) >> 2];
                case (dut.IR[14:12])        // funct3: 000=sb 001=sh else=sw
                    3'b000: begin           // sb: one byte lane
                        case (ref_staddr[1:0])
                            2'd0:    st_ok = (dut_stword[7:0]   === ref_stval[7:0]);
                            2'd1:    st_ok = (dut_stword[15:8]  === ref_stval[7:0]);
                            2'd2:    st_ok = (dut_stword[23:16] === ref_stval[7:0]);
                            default: st_ok = (dut_stword[31:24] === ref_stval[7:0]);
                        endcase
                    end
                    3'b001:                 // sh: one halfword lane
                        st_ok = ref_staddr[1] ? (dut_stword[31:16] === ref_stval[15:0])
                                              : (dut_stword[15:0]  === ref_stval[15:0]);
                    default:                // sw: whole word
                        st_ok = (dut_stword === ref_stval);
                endcase
                if (!st_ok) begin
                    errors       = errors + 1;
                    instr_failed = 1'b1;
                    $display("[FAIL] instruction #%0d: memory write mismatch", instr_count);
                    report_common;
                    if (^dut_stword === 1'bx)
                        $display("  memory word containing address 0x%08h : DUT = <X: unknown>",
                                 ref_staddr);
                    else
                        $display("  memory word at 0x%08h : DUT = 0x%08h",
                                 {ref_staddr[31:2], 2'b00}, dut_stword);
                    case (dut.IR[14:12])
                        3'b000: $display("  expected (sb, byte offset %0d)   : REF = 0x%02h",
                                         ref_staddr[1:0], ref_stval[7:0]);
                        3'b001: $display("  expected (sh, halfword offset %0d): REF = 0x%04h",
                                         {ref_staddr[1], 1'b0}, ref_stval[15:0]);
                        default: $display("  expected (sw, whole word)         : REF = 0x%08h",
                                          ref_stval);
                    endcase
                end
            end

            // ---- stop after MAX_ERROR_INSTR erroneous instructions --------
            if (instr_failed) begin
                err_instr = err_instr + 1;
                if (err_instr >= MAX_ERROR_INSTR) begin
                    $display("============================================================");
                    $display("Fatal: %0d erroneous instructions reached, stopping.",
                             MAX_ERROR_INSTR);
                    $display("TEST FAILED: %0d erroneous instructions, %0d mismatch(es) total",
                             err_instr, errors);
                    $display("============================================================");
                    sim_done = 1'b1;
                    disable retire_and_check;
                end
            end
        end
    endtask

    //----------------------------------------------------------------------
    // Retire detector: every instruction passes through S0 exactly once.
    // At the negedge of an S0 cycle, the previous instruction has fully
    // retired (register write and memory write both happened on the
    // posedge that entered this S0), and dut.IR / dut.A / dut.B still
    // hold the retired instruction's information.
    //----------------------------------------------------------------------
    always @(negedge clk) begin
        if (!reset && (dut.u_control.present_state == 4'd0)) begin
            if (have_fetch)
                retire_and_check;
            fetch_pc   = dut.pc;
            have_fetch = 1'b1;
        end
    end

    //----------------------------------------------------------------------
    // Initialization
    //----------------------------------------------------------------------
    initial begin
        errors       = 0;
        err_instr    = 0;
        instr_count  = 0;
        cycles       = 0;
        have_fetch   = 1'b0;
        instr_failed = 1'b0;
        sim_done     = 1'b0;
        fd           = 0;
        fetch_pc     = 32'b0;
        for (i = 0; i < 32; i = i + 1)
            shadow[i] = 32'b0;

        // Load program and data into the DUT SRAM (TB side only).
        // imem.hex starts at the sram word addressed by START_PC[15:0]>>2,
        // dmem.hex at DATA_BASE[15:0]>>2 - this is how start_pc and the
        // hex files cooperate.
        $readmemh("imem.hex", dut.u_mem.u_sram.sram, IMEM_WORD0, IMEM_WORD0 + IMEM_WORDS - 1);
        $readmemh("dmem.hex", dut.u_mem.u_sram.sram, DMEM_WORD0, DMEM_WORD0 + DMEM_WORDS - 1);

        fd = $fopen("ref_trace.txt", "r");
        if (fd == 0) begin
            $display("Fatal: cannot open ref_trace.txt");
            sim_done = 1'b1;
        end
        else begin

        $display("============================================================");
        $display("RV32I multicycle CPU lockstep verification vs Spike");
        $display("  START_PC  = 0x%08h  (imem.hex base)", START_PC);
        $display("  DATA_BASE = 0x%08h  (dmem.hex base)", DATA_BASE);
        $display("============================================================");

        reset    = 1'b1;
        start_pc = START_PC;    // drive the DUT start_pc input; keep it
                                // stable before and during reset
        repeat (8) @(posedge clk);
        // Deassert reset away from both clock edges. Releasing it exactly on
        // negedge clk would race with the negedge-triggered retire detector
        // (simulator-dependent scheduling order: xsim and iverilog resolve
        // it differently), which can silently skip the first fetch record
        // and misalign the whole lockstep comparison by one instruction.
        #2 reset = 1'b0;
        end
    end

    //----------------------------------------------------------------------
    // Watchdog
    //----------------------------------------------------------------------
    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > MAX_CYCLES) begin
            $display("[FAIL] watchdog timeout after %0d cycles (%0d instructions compared)",
                     cycles, instr_count);
            sim_done = 1'b1;
        end
    end

    //----------------------------------------------------------------------
    // Single top-level $finish (xsim GUI workaround).
    // Calling $finish from inside a task makes the Vivado GUI pop up
    //   "Unable to open file '' because file does not have read permission"
    // when the simulation ends - a harmless GUI source-navigation quirk.
    // Every stop request above only sets sim_done; the actual $finish
    // happens here, at module top level, exactly once.
    //----------------------------------------------------------------------
    always @(sim_done) begin
        if (sim_done) begin
            if (fd != 0) $fclose(fd);
            $finish;
        end
    end

endmodule
