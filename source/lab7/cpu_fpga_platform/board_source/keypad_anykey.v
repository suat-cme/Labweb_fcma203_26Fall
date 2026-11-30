//==========================================================================
// 模块名称 : keypad_anykey
// 功能描述 : Minisys 4x4 矩阵小键盘逐行扫描、20ms 消抖和单次按键事件。
//            保留原 key_pulse 任意键接口，并增加 key_code/key_down：
//            key_code = {行号,列号}，范围 0~15；key_down 为消抖后按下状态。
//            每四行组成一轮扫描，只在整轮结束后更新消抖候选值，避免把
//            非按键行误判为松手。一轮内不能唯一译码时按无有效键处理。
//==========================================================================
`timescale 1ns/1ps
module keypad_anykey #(
    parameter CLK_HZ      = 100_000_000,
    parameter DEBOUNCE_MS = 20,
    parameter SCAN_ROW_MS = 1
)(
    input  wire       clk,
    input  wire       reset,
    output wire [3:0] kp_row,
    input  wire [3:0] kp_col,
    output reg        key_pulse,
    output reg  [3:0] key_code,
    output reg        key_down
);

    localparam integer SCAN_CYCLES = (CLK_HZ / 1000) * SCAN_ROW_MS;
    localparam integer FULL_SCAN_MS = 4 * SCAN_ROW_MS;
    localparam integer DEBOUNCE_SAMPLES =
        (DEBOUNCE_MS + FULL_SCAN_MS - 1) / FULL_SCAN_MS;

    reg [1:0]  row_idx;
    reg [31:0] scan_cnt;
    reg [3:0]  col_meta;
    reg [3:0]  col_sync;

    reg [4:0]  cycle_code;      // 本轮已发现的唯一键，31=尚未发现
    reg [4:0]  debounce_code;   // 完整扫描轮候选键，31=无有效键
    reg [4:0]  stable_code;
    reg [31:0] debounce_cnt;
    reg        armed;

    assign kp_row = ~(4'b0001 << row_idx);

    function [4:0] encode_key;
        input [1:0] row;
        input [3:0] col;
        begin
            case (col)
                4'b1110: encode_key = {1'b0, row, 2'd0};
                4'b1101: encode_key = {1'b0, row, 2'd1};
                4'b1011: encode_key = {1'b0, row, 2'd2};
                4'b0111: encode_key = {1'b0, row, 2'd3};
                default: encode_key = 5'h1F;
            endcase
        end
    endfunction

    wire [4:0] scanned_code = encode_key(row_idx, col_sync);
    // 把本行结果并入本轮；不同位置的多键不能形成有效唯一键号。
    wire [4:0] cycle_result = (scanned_code == 5'h1F) ? cycle_code :
                              (cycle_code == 5'h1F) ? scanned_code :
                              (cycle_code == scanned_code) ? cycle_code : 5'h1F;

    always @(posedge clk) begin
        if (reset) begin
            row_idx       <= 2'd0;
            scan_cnt      <= 32'd0;
            col_meta      <= 4'b1111;
            col_sync      <= 4'b1111;
            cycle_code    <= 5'h1F;
            debounce_code <= 5'h1F;
            stable_code   <= 5'h1F;
            debounce_cnt  <= 32'd0;
            armed         <= 1'b1;
            key_pulse     <= 1'b0;
            key_code      <= 4'd0;
            key_down      <= 1'b0;
        end else begin
            col_meta  <= kp_col;
            col_sync  <= col_meta;
            key_pulse <= 1'b0;

            if (scan_cnt >= SCAN_CYCLES - 1) begin
                scan_cnt <= 32'd0;

                if (row_idx == 2'd3) begin
                    row_idx    <= 2'd0;
                    cycle_code <= 5'h1F;

                    // 每完整四轮只更新一次候选值，并进行整轮消抖。
                    if (cycle_result != debounce_code) begin
                        debounce_code <= cycle_result;
                        debounce_cnt  <= 32'd1;
                    end else if (stable_code != cycle_result) begin
                        if (debounce_cnt >= DEBOUNCE_SAMPLES - 1) begin
                            stable_code <= cycle_result;
                            key_down    <= (cycle_result != 5'h1F);

                            if (cycle_result == 5'h1F) begin
                                armed <= 1'b1;
                            end else if (armed) begin
                                key_code  <= cycle_result[3:0];
                                key_pulse <= 1'b1;
                                armed     <= 1'b0;
                            end
                        end else begin
                            debounce_cnt <= debounce_cnt + 1'b1;
                        end
                    end
                end else begin
                    row_idx    <= row_idx + 1'b1;
                    cycle_code <= cycle_result;
                end
            end else begin
                scan_cnt <= scan_cnt + 1'b1;
            end
        end
    end

endmodule
