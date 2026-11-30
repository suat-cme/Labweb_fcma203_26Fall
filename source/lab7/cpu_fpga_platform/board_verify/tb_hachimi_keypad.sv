//==========================================================================
// tb_hachimi_keypad.sv - exact Yonex UART picture and 4x4 keypad test
//
// Checks every byte sent by the CPU against the original data1/data2:
//   reset: ESC[2J; each frame: ESC[H; every source LF becomes CR LF.
// A host UART character must set RX only and must NOT set KEY_STATUS.
// A physical keypad column then triggers the open-mouth data2 frame.
// BAUD=10 Mbaud only shortens simulation; the board uses 115200 baud.
//==========================================================================
`timescale 1ns/1ps

module tb_hachimi_keypad;
    localparam integer BIT_NS = 100;        // 10 Mbaud, 10 clk100 cycles/bit
    localparam integer WORDS  = 8192;       // 32 KB / 4
    localparam integer N1     = 11246;
    localparam integer N2     = 11879;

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

    // Model a physical key: its column is low only while its row is scanned.
    reg         key_hold;
    integer     key_row;
    integer     key_col;
    always @(*) begin
        kp_col = 4'b1111;
        if (key_hold && !kp_row[key_row])
            kp_col[key_col] = 1'b0;
    end

    integer errors = 0;
    integer tests  = 0;
    integer i;
    integer key_pulse_count = 0;
    integer fd;
    integer read1, read2;
    integer debug_which = 0;
    integer debug_position = -1;

    fpga_top #(.AW(13), .CHAW(14), .SYS_DIV(20), .BAUD(10_000_000),
               .TAA_CYC(2), .TWP_CYC(2), .RD_WAIT(20)) dut (
        .clk100(clk100), .uart_rx(rx), .uart_tx(tx), .led(led),
        .kp_row(kp_row), .kp_col(kp_col),
        .sram_a(sram_a), .sram_dq(sram_dq),
        .sram_ce_n(sram_ce_n), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n),
        .sram_ub_n(sram_ub_n), .sram_lb_n(sram_lb_n)
    );

    always @(posedge clk100)
        if (dut.u_keypad.key_pulse)
            key_pulse_count = key_pulse_count + 1;

    sram_chip_model #(.CHAW(14), .TAA(8)) u_chip (
        .a(sram_a), .dq(sram_dq),
        .ce_n(sram_ce_n), .oe_n(sram_oe_n), .we_n(sram_we_n),
        .ub_n(sram_ub_n), .lb_n(sram_lb_n)
    );

    reg [31:0] image [0:WORDS-1];
    reg [7:0] expected1 [0:N1-1];
    reg [7:0] expected2 [0:N2-1];
    reg [8*256-1:0] image_path, data1_path, data2_path;

    initial begin
        if (!$value$plusargs("HEX=%s", image_path))
            image_path = "hachimi_mem.hex";
        if (!$value$plusargs("D1=%s", data1_path))
            data1_path = "hachimi_data1.bin";
        if (!$value$plusargs("D2=%s", data2_path))
            data2_path = "hachimi_data2.bin";

        $readmemh(image_path, image);
        for (i = 0; i < WORDS; i = i + 1) begin
            u_chip.mem[2*i]   = image[i][15:0];
            u_chip.mem[2*i+1] = image[i][31:16];
        end

        fd = $fopen(data1_path, "rb");
        if (fd == 0) begin
            $display("[FAIL] cannot open %0s", data1_path);
            $finish;
        end
        read1 = $fread(expected1, fd);
        $fclose(fd);
        fd = $fopen(data2_path, "rb");
        if (fd == 0) begin
            $display("[FAIL] cannot open %0s", data2_path);
            $finish;
        end
        read2 = $fread(expected2, fd);
        $fclose(fd);
        if (read1 != N1 || read2 != N2) begin
            $display("[FAIL] reference sizes: data1=%0d data2=%0d", read1, read2);
            $finish;
        end
    end

    task host_send_byte;
        input [7:0] b;
        integer j;
        begin
            rx = 1'b0; #(BIT_NS);
            for (j = 0; j < 8; j = j + 1) begin
                rx = b[j]; #(BIT_NS);
            end
            rx = 1'b1; #(BIT_NS);
        end
    endtask

    task host_recv_byte;
        output [7:0] b;
        integer j;
        begin
            @(negedge tx);
            #(BIT_NS/2);
            for (j = 0; j < 8; j = j + 1) begin
                #(BIT_NS); b[j] = tx;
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
                    $display("[FAIL] TX byte %0d: expected 0x%02h, got 0x%02h",
                             position, exp, got);
                errors = errors + 1;
            end
        end
    endtask

    task expect1;
        input got;
        input exp;
        input [8*64-1:0] what;
        begin
            tests = tests + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: expected %0b, got %0b", what, exp, got);
                errors = errors + 1;
            end else begin
                $display("[OK] %0s", what);
            end
        end
    endtask

    task expect32;
        input [31:0] got;
        input [31:0] exp;
        input [8*64-1:0] what;
        begin
            tests = tests + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: expected %0d, got %0d", what, exp, got);
                errors = errors + 1;
            end else begin
                $display("[OK] %0s: %0d", what, got);
            end
        end
    endtask

    task expect_home;
        begin
            expect_tx(8'h1B, -3);
            expect_tx(8'h5B, -2);
            expect_tx(8'h48, -1);         // ESC[H
        end
    endtask

    task check_frame;
        input integer which;
        integer j;
        integer count;
        reg [7:0] exp;
        begin
            debug_which = which;
            debug_position = -1;
            $display("[INFO] waiting for data%0d frame", which);
            expect_home();
            count = (which == 1) ? N1 : N2;
            for (j = 0; j < count; j = j + 1) begin
                debug_position = j;
                exp = (which == 1) ? expected1[j] : expected2[j];
                if (exp == 8'h0A)
                    expect_tx(8'h0D, j);  // uart_putstr inserts CR first
                expect_tx(exp, j);
            end
            debug_position = count;
            if (errors == 0)
                $display("[OK] data%0d matched all %0d original UTF-8 bytes, with CR/LF",
                         which, count);
            else
                $display("[INFO] completed data%0d with %0d accumulated error(s)",
                         which, errors);
        end
    endtask

    initial begin
        rx = 1'b1;
        key_hold = 1'b0;
        key_row = 0;
        key_col = 0;
        repeat (20) @(posedge clk100);

        $display("============================================================");
        $display("Yonex Hachimi exact UART data and keypad-only test");

        cmd_simple(8'h47);              // G; bridge ACK before CPU release
        expect_tx(8'h1B, -4);           // screen_reset: ESC[2J
        expect_tx(8'h5B, -3);
        expect_tx(8'h32, -2);
        expect_tx(8'h4A, -1);
        check_frame(1);                 // screen_home + exact data1
        expect1(kp_row != 4'b0000, 1'b1, "keypad row scanner active");

        // Host characters remain ordinary UART RX and cannot open the mouth.
        host_send_byte(8'h61);
        #100_000;
        expect1(dut.u_uart.rx_ready, 1'b1, "host UART character reached RX status");
        expect1(dut.u_uart.key_ready, 1'b0, "host UART character did not trigger keypad status");
        expect1(tx, 1'b1, "UART TX remains idle without a keypad event");

        // Real row/column keypad input: hold beyond the 20 ms debounce period.
        key_row = 2;
        key_col = 2;
        key_hold = 1'b1;
        check_frame(2);                 // screen_home + exact data2
        expect1(led[1], 1'b1, "CPU running after keypad key");
        expect1(led[0], 1'b1, "debounced keypad LED on while key is held");
        #1_000_000;
        expect32(key_pulse_count, 1, "one pulse while keypad key remains held");

        key_hold = 1'b0;
        #25_000_000;
        expect1(led[0], 1'b0, "debounced keypad LED off after key release");
        expect32(key_pulse_count, 1, "no extra pulse after keypad release");

        // Stop during the 5,000,000-iteration delay; board test checks timing.
        cmd_simple(8'h1D);
        expect1(led[0], 1'b1, "CPU halted LED after Ctrl-]");

        $display("------------------------------------------------------------");
        if (errors == 0)
            $display("HACHIMI KEYPAD TEST PASSED: %0d byte/signal checks ok", tests);
        else
            $display("HACHIMI KEYPAD TEST FAILED: %0d error(s) in %0d checks", errors, tests);
        $display("============================================================");
        $finish;
    end

    initial begin
        #400_000_000;                   // CPU-bound UTF-8 output + debounce
        $display("[FAIL] Hachimi test watchdog timeout");
        $display("[DEBUG] PC=0x%08h IR=0x%08h key_ready=%0b rx_ready=%0b key_pulses=%0d",
                 dut.u_cpu.pc_out, dut.u_cpu.IR, dut.u_uart.key_ready,
                 dut.u_uart.rx_ready, key_pulse_count);
        $display("[DEBUG] frame=%0d position=%0d kp_col=%b tests=%0d errors=%0d",
                 debug_which, debug_position, kp_col, tests, errors);
        $display("[DEBUG] s1=0x%08h s2=0x%08h CPU mem_addr=0x%08h mem_rdata=0x%08h",
                 dut.u_cpu.u_regfile.regs[9], dut.u_cpu.u_regfile.regs[18],
                 dut.u_cpu.mem_addr, dut.u_cpu.mem_rdata);
        $finish;
    end
endmodule
