//==========================================================================
// uart_bridge.v - host-PC <-> FPGA debug bridge (lives OUTSIDE the CPU)
//
//   Role: the host downloads program/data into the shared SRAM, holds or
//   releases the CPU reset, and reads memory back for the demo. The bridge
//   owns the SRAM port while the CPU is halted (cpu_rst=1).
//
//   Binary command protocol (multi-byte fields little-endian):
//     host -> FPGA:
//       'W' 0x57  addr[2] data[4] : write one 32-bit word to SRAM
//                                   (addr = BYTE address, addr[1:0] ignored)
//       'R' 0x52  addr[2]         : read one 32-bit word from SRAM
//       'G' 0x47                  : release CPU reset -> CPU runs
//       'S' 0x53                  : hold CPU in reset -> bridge owns SRAM
//       Ctrl-] 0x1D               : in INTERACTIVE mode, stop CPU from either
//                                   the halted or running state (returns ACK)
//     FPGA -> host:
//       'K' 0x4B                  : ACK for W/G/S/Ctrl-]
//       4 bytes                   : read data reply for R (LSB first)
//       '?' 0x3F                  : NACK for invalid commands in debug mode
//
//   INTERACTIVE=1: while the CPU runs, ordinary UART bytes belong to the
//   CPU program and are ignored by this bridge (no NACK and no W/R parsing).
//   Only Ctrl-] remains a host escape command. The G ACK is sent BEFORE the
//   CPU is released, so fpga_top can safely switch the TX pin to the CPU UART.
//   INTERACTIVE=0 preserves the original debug-only protocol and NACK rules.
//
//   SRAM port: word-addressed master port; fpga_top muxes it against the
//   CPU memory port (bridge owns it while cpu_rst=1). The port targets the
//   sram_ext_if controller: writes hold mem_we until mem_wr_ack, then wait
//   for mem_busy==0; reads wait RD_WAIT clocks after mem_addr changes
//   before capturing mem_rdata.
//==========================================================================
`timescale 1ns/1ps

module uart_bridge #(
    parameter CLK_HZ  = 100_000_000,
    parameter BAUD    = 115200,
    parameter AW      = 11,             // SRAM word addr width (8 KB @ AW=11)
    parameter RD_WAIT = 20,             // clk cycles for read data to be valid
    parameter INTERACTIVE = 0           // 1 = running CPU owns ordinary UART bytes
)(
    input  wire         clk,
    input  wire         rst,            // synchronous, active high
    // UART pins
    input  wire         rx,
    output wire         tx,
    // CPU control
    output reg          cpu_rst,        // 1 = CPU held in reset
    // SRAM master port (word addressed, via sram_ext_if)
    output reg  [AW-1:0] mem_addr,
    output reg  [31:0]  mem_wdata,
    output reg          mem_we,         // held until mem_wr_ack (full-word write)
    input  wire [31:0]  mem_rdata,
    input  wire         mem_busy,       // controller busy with a transaction
    input  wire         mem_wr_ack      // write request latched (1-clk pulse)
);

    //----------------------------------------------------------------------
    // UART transceiver
    //----------------------------------------------------------------------
    wire [7:0] rx_data;
    wire       rx_valid;
    reg  [7:0] tx_data_r;
    reg        tx_start;
    wire       tx_busy;
    wire       tx_done;

    uart_rx #(CLK_HZ, BAUD) u_rx (
        .clk(clk), .rst(rst), .rx(rx),
        .rx_data(rx_data), .rx_valid(rx_valid)
    );
    uart_tx #(CLK_HZ, BAUD) u_tx (
        .clk(clk), .rst(rst),
        .tx_data(tx_data_r), .tx_start(tx_start),
        .tx_busy(tx_busy), .tx_done(tx_done), .tx(tx)
    );

    //----------------------------------------------------------------------
    // Command FSM
    //----------------------------------------------------------------------
    localparam [7:0] CMD_W   = 8'h57,   // 'W'
                     CMD_R   = 8'h52,   // 'R'
                     CMD_G   = 8'h47,   // 'G'
                     CMD_S   = 8'h53,   // 'S'
                     CMD_ESC = 8'h1D;   // Ctrl-] : interactive host escape
    localparam [7:0] ACK  = 8'h4B,      // 'K'
                     NACK = 8'h3F;      // '?'

    localparam [4:0]
        B_CMD    = 5'd0,                // wait for command byte
        B_WA0    = 5'd1,                // W: addr low byte
        B_WA1    = 5'd2,                // W: addr high byte
        B_WD0    = 5'd3,                // W: data byte 0 (LSB)
        B_WD1    = 5'd4,
        B_WD2    = 5'd5,
        B_WD3    = 5'd6,                // W: data byte 3 (MSB)
        B_WWR    = 5'd7,                // W: issue SRAM write request
        B_RA0    = 5'd8,                // R: addr low byte
        B_RA1    = 5'd9,                // R: addr high byte
        B_RCAP   = 5'd10,               // R: wait RD_WAIT, then capture read data
        B_TD0    = 5'd11,               // R: send data byte 0 (LSB)
        B_TD1    = 5'd12,
        B_TD2    = 5'd13,
        B_TD3    = 5'd14,               // R: send data byte 3 (MSB)
        B_ACK    = 5'd15,               // send 'K'
        B_NACK   = 5'd16,               // send '?'
        B_TXWAIT = 5'd17,               // wait tx_done, then -> after_tx
        B_WACK   = 5'd18,               // W: hold mem_we until mem_wr_ack
        B_WDONE  = 5'd19;               // W: wait mem_busy==0 (write completed)

    reg [4:0]  state, after_tx;
    reg [15:0] addr_b;                  // byte address from host
    reg [31:0] data_b;                  // write data / read data buffer
    reg        cmd_rej;                 // 1 = consume payload, then NACK
    reg [7:0]  wait_cnt;                // read data settle counter
    reg        go_pending;              // interactive G: release after ACK

    always @(posedge clk) begin
        if (rst) begin
            state      <= B_CMD;
            after_tx   <= B_CMD;
            cpu_rst    <= 1'b1;         // CPU halted after power-up
            cmd_rej    <= 1'b0;
            addr_b     <= 16'd0;
            data_b     <= 32'd0;
            mem_addr   <= {AW{1'b0}};
            mem_wdata  <= 32'd0;
            mem_we     <= 1'b0;
            tx_data_r  <= 8'd0;
            tx_start   <= 1'b0;
            wait_cnt   <= 8'd0;
            go_pending <= 1'b0;
        end else begin
            // defaults (single-cycle strobes)
            tx_start <= 1'b0;

            case (state)
                //----------------------------------------------------------
                B_CMD: begin
                    if (rx_valid) begin
                        if (INTERACTIVE && !cpu_rst) begin
                            // Running CPU owns ordinary bytes. Only the host
                            // escape is interpreted by the debug bridge.
                            if (rx_data == CMD_ESC) begin
                                cpu_rst <= 1'b1;
                                state   <= B_ACK;
                            end
                        end else begin
                            case (rx_data)
                                CMD_W: begin cmd_rej <= ~cpu_rst; state <= B_WA0; end
                                CMD_R: begin cmd_rej <= ~cpu_rst; state <= B_RA0; end
                                CMD_G: begin
                                    if (INTERACTIVE) go_pending <= 1'b1;
                                    else             cpu_rst    <= 1'b0;
                                    state <= B_ACK;
                                end
                                CMD_S: begin cpu_rst <= 1'b1; state <= B_ACK; end
                                CMD_ESC: begin
                                    if (INTERACTIVE) begin
                                        cpu_rst <= 1'b1;
                                        state   <= B_ACK;
                                    end else state <= B_NACK;
                                end
                                default: state <= B_NACK;
                            endcase
                        end
                    end
                end
                //----------------------------------------------------------
                // W addr_lo addr_hi d0 d1 d2 d3 -> write word, ACK
                B_WA0: if (rx_valid) begin addr_b[7:0]  <= rx_data; state <= B_WA1; end
                B_WA1: if (rx_valid) begin addr_b[15:8] <= rx_data; state <= B_WD0; end
                B_WD0: if (rx_valid) begin data_b[7:0]   <= rx_data; state <= B_WD1; end
                B_WD1: if (rx_valid) begin data_b[15:8]  <= rx_data; state <= B_WD2; end
                B_WD2: if (rx_valid) begin data_b[23:16] <= rx_data; state <= B_WD3; end
                B_WD3: if (rx_valid) begin data_b[31:24] <= rx_data; state <= B_WWR; end
                B_WWR: begin
                    if (cmd_rej) begin
                        state <= B_NACK;        // rejected: payload consumed, no write
                    end else begin
                        mem_addr  <= addr_b[AW+1:2];    // byte addr -> word index
                        mem_wdata <= data_b;
                        mem_we    <= 1'b1;              // held until mem_wr_ack
                        state     <= B_WACK;
                    end
                end
                B_WACK: begin
                    if (mem_wr_ack) begin       // controller latched the write
                        mem_we <= 1'b0;
                        state  <= B_WDONE;
                    end
                end
                B_WDONE: begin
                    if (!mem_busy)              // write transaction finished
                        state <= B_ACK;
                end
                //----------------------------------------------------------
                // R addr_lo addr_hi -> 4 data bytes (LSB first)
                B_RA0: if (rx_valid) begin addr_b[7:0]  <= rx_data; state <= B_RA1; end
                B_RA1: if (rx_valid) begin
                    addr_b[15:8] <= rx_data;
                    mem_addr     <= {rx_data[AW-7:0], addr_b[7:2]}; // word index
                    wait_cnt     <= RD_WAIT;
                    state        <= B_RCAP;
                end
                B_RCAP: begin
                    if (cmd_rej) begin
                        state <= B_NACK;        // rejected: payload consumed, no read
                    end else if (wait_cnt > 8'd1) begin
                        wait_cnt <= wait_cnt - 8'd1;    // wait for sram_ext_if
                    end else begin
                        data_b    <= mem_rdata;         // read data valid now
                        tx_data_r <= mem_rdata[7:0];    // launch byte 0 immediately
                        tx_start  <= 1'b1;
                        after_tx  <= B_TD1;
                        state     <= B_TXWAIT;
                    end
                end
                B_TD1: begin tx_data_r <= data_b[15:8];  tx_start <= 1'b1;
                             after_tx <= B_TD2; state <= B_TXWAIT; end
                B_TD2: begin tx_data_r <= data_b[23:16]; tx_start <= 1'b1;
                             after_tx <= B_TD3; state <= B_TXWAIT; end
                B_TD3: begin tx_data_r <= data_b[31:24]; tx_start <= 1'b1;
                             after_tx <= B_CMD; state <= B_TXWAIT; end
                //----------------------------------------------------------
                B_ACK:  begin tx_data_r <= ACK;  tx_start <= 1'b1;
                              after_tx <= B_CMD; state <= B_TXWAIT; end
                B_NACK: begin tx_data_r <= NACK; tx_start <= 1'b1;
                              after_tx <= B_CMD; state <= B_TXWAIT; end
                //----------------------------------------------------------
                B_TXWAIT: begin
                    if (tx_done) begin
                        state <= after_tx;
                        // In interactive mode the G reply uses the bridge TX
                        // path while cpu_rst is still 1. Release only after
                        // the ACK stop bit, then fpga_top switches TX to CPU.
                        if (INTERACTIVE && go_pending) begin
                            cpu_rst    <= 1'b0;
                            go_pending <= 1'b0;
                        end
                    end
                end
                default: state <= B_CMD;
            endcase
        end
    end

endmodule
