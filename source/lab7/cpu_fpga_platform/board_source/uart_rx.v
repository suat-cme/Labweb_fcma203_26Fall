//==========================================================================
// uart_rx.v - UART receiver, 8N1, mid-bit sampling
//
//   clk 100 MHz, baud 115200 -> CLKS_PER_BIT = 868 (error +0.006%)
//   rx line idle high; start bit falling edge triggers reception;
//   each bit sampled at its center (start bit verified at half-bit).
//   rx_valid pulses 1 clk when a byte with a valid stop bit is received.
//==========================================================================
`timescale 1ns/1ps

module uart_rx #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115200
)(
    input  wire       clk,
    input  wire       rst,          // synchronous, active high
    input  wire       rx,           // serial line, idle high
    output reg  [7:0] rx_data,      // received byte (LSB first on the wire)
    output reg        rx_valid      // 1-clock pulse on byte received
);
    localparam integer CLKS_PER_BIT = CLK_HZ / BAUD;   // 868 @ 100 MHz/115200

    //----------------------------------------------------------------------
    // 2-flop synchronizer (async serial input)
    //----------------------------------------------------------------------
    reg rx_meta, rx_sync;
    always @(posedge clk) begin
        if (rst) begin
            rx_meta <= 1'b1;
            rx_sync <= 1'b1;
        end else begin
            rx_meta <= rx;
            rx_sync <= rx_meta;
        end
    end

    //----------------------------------------------------------------------
    // Receive FSM
    //----------------------------------------------------------------------
    localparam [1:0] S_IDLE  = 2'd0,
                     S_START = 2'd1,
                     S_DATA  = 2'd2,
                     S_STOP  = 2'd3;

    reg [1:0]  state;
    reg [15:0] clk_cnt;
    reg [2:0]  bit_idx;

    always @(posedge clk) begin
        if (rst) begin
            state    <= S_IDLE;
            clk_cnt  <= 16'd0;
            bit_idx  <= 3'd0;
            rx_data  <= 8'd0;
            rx_valid <= 1'b0;
        end else begin
            rx_valid <= 1'b0;
            case (state)
                // wait for start-bit falling edge
                S_IDLE: begin
                    clk_cnt <= 16'd0;
                    if (rx_sync == 1'b0)
                        state <= S_START;
                end
                // middle of start bit: confirm it is still low (not a glitch)
                S_START: begin
                    if (clk_cnt == CLKS_PER_BIT/2 - 1) begin
                        clk_cnt <= 16'd0;
                        if (rx_sync == 1'b0) state <= S_DATA;
                        else                 state <= S_IDLE;
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                // sample 8 data bits at bit centers, LSB first
                S_DATA: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt          <= 16'd0;
                        rx_data[bit_idx] <= rx_sync;
                        if (bit_idx == 3'd7) begin
                            bit_idx <= 3'd0;
                            state   <= S_STOP;
                        end else
                            bit_idx <= bit_idx + 3'd1;
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                // middle-to-end of stop bit: framing check + byte strobe
                S_STOP: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        state   <= S_IDLE;
                        if (rx_sync == 1'b1)
                            rx_valid <= 1'b1;   // framing ok
                    end else
                        clk_cnt <= clk_cnt + 16'd1;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
