//==========================================================================
// 模块名称 : sram_chip_model
// 功能描述 : 16 位异步 SRAM 芯片行为模型（带 UB/LB 字节使能），
//            仅用于仿真验证 sram_ext_if 控制器，不上板。
// 时序模型 : 读：CE=0、OE=0、WE=1 时，地址稳定 TAA 纳秒后驱动 dq；
//            写：WE 上升沿（CE 仍有效时）锁存 dq 到存储阵列，
//            控制器保证 WE 上升后数据仍保持 1 个时钟周期。
//==========================================================================
`timescale 1ns/1ps
module sram_chip_model #(
    parameter CHAW   = 12,    // 半字地址宽度（12 -> 4K x 16bit = 8KB）
    parameter TAA    = 8      // 地址到数据有效时间（ns）
)(
    input  wire [CHAW-1:0] a,
    inout  wire [15:0]     dq,
    input  wire            ce_n,
    input  wire            oe_n,
    input  wire            we_n,
    input  wire            ub_n,
    input  wire            lb_n
);

    reg [15:0] mem [0:(1<<CHAW)-1];

    // 异步读：带 TAA 传播延时
    assign #(TAA) dq = (!ce_n && !oe_n && we_n) ? mem[a] : 16'hzzzz;

    // 写：WE 上升沿锁存（此时控制器仍保持数据有效）
    always @(posedge we_n) begin
        if (!ce_n) begin
            if (!lb_n) mem[a][7:0]  = dq[7:0];
            if (!ub_n) mem[a][15:8] = dq[15:8];
        end
    end

endmodule
