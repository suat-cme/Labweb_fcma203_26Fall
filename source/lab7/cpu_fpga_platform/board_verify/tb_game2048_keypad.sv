//==========================================================================
// tb_game2048_keypad.sv - full FPGA CPU + SRAM + UART + keypad 2048 test
// The included expected BIN was generated from the Yonex algorithm. Every
// UART byte is checked after each physical row/column key, including moves,
// merges, score/best score, restart, quit and CR/LF expansion.
// BAUD=10 Mbaud and 4 ms debounce shorten simulation; hardware uses 115200
// baud and 20 ms debounce. No CPU hierarchy signals affect the pass/fail
// comparison; the same test can therefore be reused by student CPUs.
//==========================================================================
`timescale 1ns/1ps

module tb_game2048_keypad;
    localparam integer BIT_NS  = 100;
    localparam integer WORDS   = 8192;
    localparam integer N_KEYS  = 27;
    localparam integer MAX_BYTES = 32768;

    reg clk100 = 1'b0;
    always #5 clk100 = ~clk100;

    reg         rx;
    wire        tx;
    wire [1:0]  led;
    wire [3:0]  kp_row;
    reg  [3:0]  kp_col;
    wire [13:0] sram_a;
    wire [15:0] sram_dq;
    wire        sram_ce_n, sram_oe_n, sram_we_n, sram_ub_n, sram_lb_n;

    reg         key_hold;
    integer     key_row;
    integer     key_col;
    always @(*) begin
        kp_col = 4'b1111;
        if (key_hold && !kp_row[key_row])
            kp_col[key_col] = 1'b0;
    end

    fpga_top #(.AW(13), .CHAW(14), .SYS_DIV(20), .BAUD(10_000_000),
               .TAA_CYC(2), .TWP_CYC(2), .RD_WAIT(20),
               .KEY_DEBOUNCE_MS(4)) dut (
        .clk100(clk100), .uart_rx(rx), .uart_tx(tx), .led(led),
        .kp_row(kp_row), .kp_col(kp_col),
        .sram_a(sram_a), .sram_dq(sram_dq),
        .sram_ce_n(sram_ce_n), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n),
        .sram_ub_n(sram_ub_n), .sram_lb_n(sram_lb_n)
    );

    sram_chip_model #(.CHAW(14), .TAA(8)) u_chip (
        .a(sram_a), .dq(sram_dq),
        .ce_n(sram_ce_n), .oe_n(sram_oe_n), .we_n(sram_we_n),
        .ub_n(sram_ub_n), .lb_n(sram_lb_n)
    );

    reg [31:0] image [0:WORDS-1];
    reg [7:0]  expected [0:MAX_BYTES-1];
    reg [31:0] offsets [0:N_KEYS+1];
    reg [3:0]  key_list [0:N_KEYS-1];
    reg [8*256-1:0] image_path, expected_path, offsets_path, keys_path;

    integer errors = 0;
    integer tests = 0;
    integer pulses = 0;
    integer fd;
    integer total_bytes;
    integer i, j;
    integer current_segment = 0;
    integer current_position = -1;

    always @(posedge clk100)
        if (dut.u_keypad.key_pulse)
            pulses = pulses + 1;

    initial begin
        if (!$value$plusargs("HEX=%s", image_path))
            image_path = "game2048_mem.hex";
        if (!$value$plusargs("EXP=%s", expected_path))
            expected_path = "game2048_expected.bin";
        if (!$value$plusargs("OFFS=%s", offsets_path))
            offsets_path = "game2048_offsets.hex";
        if (!$value$plusargs("KEYS=%s", keys_path))
            keys_path = "game2048_keys.hex";

        $readmemh(image_path, image);
        $readmemh(offsets_path, offsets);
        $readmemh(keys_path, key_list);
        for (i = 0; i < WORDS; i = i + 1) begin
            u_chip.mem[2*i]   = image[i][15:0];
            u_chip.mem[2*i+1] = image[i][31:16];
        end

        fd = $fopen(expected_path, "rb");
        if (fd == 0) begin
            $display("[FAIL] cannot open %0s", expected_path);
            $finish;
        end
        total_bytes = $fread(expected, fd);
        $fclose(fd);
        if (total_bytes != offsets[N_KEYS+1]) begin
            $display("[FAIL] reference size %0d does not match final offset %0d",
                     total_bytes, offsets[N_KEYS+1]);
            $finish;
        end
    end

    task host_send_byte;
        input [7:0] b;
        integer k;
        begin
            rx = 1'b0; #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin
                rx = b[k]; #(BIT_NS);
            end
            rx = 1'b1; #(BIT_NS);
        end
    endtask

    task host_recv_byte;
        output [7:0] b;
        integer k;
        begin
            @(negedge tx);
            #(BIT_NS/2);
            for (k = 0; k < 8; k = k + 1) begin
                #(BIT_NS); b[k] = tx;
            end
            #(BIT_NS);
        end
    endtask

    task cmd_simple;
        input [7:0] c;
        reg [7:0] ack;
        begin
            fork
                host_send_byte(c);
                host_recv_byte(ack);
            join
            tests = tests + 1;
            if (ack !== 8'h4B) begin
                $display("[FAIL] command 0x%02h: expected ACK, got 0x%02h", c, ack);
                errors = errors + 1;
            end else begin
                $display("[OK] command 0x%02h returned ACK", c);
            end
        end
    endtask

    task expect_tx;
        input [7:0] exp;
        input integer position;
        reg [7:0] got;
        begin
            host_recv_byte(got);
            tests = tests + 1;
            if (got !== exp) begin
                if (errors < 20)
                    $display("[FAIL] segment %0d byte %0d: expected 0x%02h, got 0x%02h",
                             current_segment, position, exp, got);
                errors = errors + 1;
            end
        end
    endtask

    task expect_segment;
        input integer segment;
        integer last;
        begin
            current_segment = segment;
            // offsets[] stores cumulative byte positions, including the end.
            last = offsets[segment+1];
            $display("[INFO] segment %0d: checking %0d UART bytes",
                     segment, offsets[segment+1] - offsets[segment]);
            for (j = offsets[segment]; j < last; j = j + 1) begin
                current_position = j;
                expect_tx(expected[j], j);
            end
        end
    endtask

    task expect_signal;
        input got;
        input exp;
        input [8*64-1:0] what;
        begin
            tests = tests + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: expected %0b, got %0b", what, exp, got);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        rx = 1'b1;
        key_hold = 1'b0;
        key_row = 0;
        key_col = 0;
        repeat (20) @(posedge clk100);

        $display("============================================================");
        $display("Yonex 2048 FPGA CPU and physical keypad exact-data test");
        cmd_simple(8'h47);
        expect_segment(0);              // reset + seed prompt

        for (i = 0; i < N_KEYS; i = i + 1) begin
            key_row = key_list[i][3:2];
            key_col = key_list[i][1:0];
            key_hold = 1'b1;
            expect_segment(i+1);
            tests = tests + 1;
            if (dut.u_uart.key_data_r !== key_list[i]) begin
                $display("[FAIL] key %0d code: expected 0x%01h, got 0x%01h",
                         i, key_list[i], dut.u_uart.key_data_r);
                errors = errors + 1;
            end
            key_hold = 1'b0;
            #12_000_000;
            expect_signal(dut.u_keypad.key_down, 1'b0,
                          "keypad release before next input");
            tests = tests + 1;
            if (pulses != i + 1) begin
                $display("[FAIL] key pulse count after %0d keys: got %0d", i + 1, pulses);
                errors = errors + 1;
            end
        end

        expect_signal(led[1], 1'b1, "CPU still running");
        cmd_simple(8'h1D);
        expect_signal(led[0], 1'b1, "CPU halted LED");

        $display("------------------------------------------------------------");
        if (errors == 0)
            $display("GAME2048 KEYPAD TEST PASSED: %0d keys, %0d UART bytes, %0d checks",
                     N_KEYS, total_bytes, tests);
        else
            $display("GAME2048 KEYPAD TEST FAILED: %0d error(s) in %0d checks",
                     errors, tests);
        $display("============================================================");
        $finish;
    end

    initial begin
        #1_000_000_000;              // software divide + 27 debounce cycles
        $display("[FAIL] 2048 test watchdog timeout");
        $display("[DEBUG] PC=0x%08h IR=0x%08h segment=%0d position=%0d key=%0d/%0d",
                 dut.u_cpu.pc_out, dut.u_cpu.IR, current_segment,
                 current_position, key_row, key_col);
        $display("[DEBUG] key_ready=%0b key_code=0x%01h pulses=%0d tests=%0d errors=%0d",
                 dut.u_uart.key_ready, dut.u_uart.key_data_r,
                 pulses, tests, errors);
        $display("[DEBUG] sp=0x%08h ra=0x%08h mem_addr=0x%08h mem_rdata=0x%08h",
                 dut.u_cpu.u_regfile.regs[2], dut.u_cpu.u_regfile.regs[1],
                 dut.u_cpu.mem_addr, dut.u_cpu.mem_rdata);
        $finish;
    end
endmodule
