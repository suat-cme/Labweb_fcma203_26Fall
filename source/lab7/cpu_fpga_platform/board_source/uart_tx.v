//==========================================================================
// uart_tx.v - UART transmitter, 8N1
//
//   clk 100 MHz, baud 115200 -> CLKS_PER_BIT = 868 (error +0.006%)
//   Handshake: while idle (tx_busy=0), a 1-clk tx_start pulse with tx_data
//   launches one frame (start + 8 data bits LSB-first + stop).
//   tx_done pulses 1 clk when the frame has fully left the shift register.
//==========================================================================
`timescale 1ns/1ps

module uart_tx #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115200
)(
    input  wire       clk,
    input  wire       rst,          // synchronous, active high
    input  wire [7:0] tx_data,      // byte to send
    input  wire       tx_start,     // 1-clock launch pulse (ignored if busy)
    output reg        tx_busy,      // frame in progress
    output reg        tx_done,      // 1-clock pulse when frame finished
    output reg        tx            // serial line, idle high
);
    localparam integer CLKS_PER_BIT = CLK_HZ / BAUD;   // 868 @ 100 MHz/115200

    localparam [1:0] S_IDLE  = 2'd0,
                     S_START = 2'd1,
                     S_DATA  = 2'd2,
                     S_STOP  = 2'd3;

    reg [1:0]  state;
    reg [15:0] clk_cnt;
    reg [2:0]  bit_idx;
    reg [7:0]  shreg;

    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            clk_cnt <= 16'd0;
            bit_idx <= 3'd0;
            shreg   <= 8'd0;
            tx      <= 1'b1;
            tx_busy <= 1'b0;
            tx_done <= 1'b0;
        end else begin
            tx_done <= 1'b0;
            case (state)
                S_IDLE: begin
                    tx      <= 1'b1;
                    tx_busy <= 1'b0;
                    clk_cnt <= 16'd0;
                    if (tx_start) begin
                        shreg   <= tx_data;
                        tx      <= 1'b0;        // start bit
                        tx_busy <= 1'b1;
                        state   <= S_START;
                    end
                end
                S_START: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        tx      <= shreg[0];    // first data bit (LSB first)
                        bit_idx <= 3'd0;
                        state   <= S_DATA;
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                S_DATA: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        if (bit_idx == 3'd7) begin
                            tx    <= 1'b1;      // stop bit
                            state <= S_STOP;
                        end else begin
                            tx      <= shreg[bit_idx + 3'd1];
                            bit_idx <= bit_idx + 3'd1;
                        end
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                S_STOP: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        state   <= S_IDLE;
                        tx_busy <= 1'b0;
                        tx_done <= 1'b1;
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
