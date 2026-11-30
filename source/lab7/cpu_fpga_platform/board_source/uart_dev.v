//==========================================================================
// 模块名称 : uart_dev
// 功能描述 : CPU 侧内存映射 UART 外设，供 RV32I 程序轮询收发。
//            与上位机调试桥共用物理串口，但只在 CPU 运行时由本模块占用
//            TX；CPU 停止时本模块复位，避免调试命令残留成按键事件。
//
// 寄存器映射（基址 0x10000000，均用 lw/sw 访问）：
//   offset 0x00  RX_DATA    只读：bit[7:0] 为最近接收字节
//   offset 0x04  RX_STATUS  只读：bit0=1 表示收到新字节或兼容按键事件
//   offset 0x08  TX_DATA    只写：写入 bit[7:0] 启动一次 UART 发送
//   offset 0x0C  TX_STATUS  只读：bit0=1 表示发送器忙
//   offset 0x10  RX_CLEAR   只写：写任意字清除 RX_STATUS.ready
//   offset 0x14  KEY_STATUS 只读：bit0=1 表示 4x4 小键盘有新按键事件
//   offset 0x18  KEY_CLEAR  只写：写任意字清除 KEY_STATUS.pending
//   offset 0x1C  KEY_DATA   只读：bit[3:0] 为最近一次按键的 {行号,列号}
//
// KEY_STATUS 独立于 UART RX_STATUS，hachimi 程序只接受真实的板载按键；
// 2048 进一步读取 KEY_DATA 区分方向、退出和重开。原有 RX 行为保持不变。
//
// 写脉冲处理：CPU 的 mem_wren 在一个慢时钟周期内保持有效，本模块在快时钟
//             域对其做边沿检测，确保一次 sw 只发送/清除一次。
//==========================================================================
`timescale 1ns/1ps
module uart_dev #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115200
)(
    input  wire        clk,             // 快时钟
    input  wire        reset,           // 高有效；fpga_top 接入 rst|cpu_rst
    // CPU 访存接口
    input  wire        cpu_sel,
    input  wire [7:0]  cpu_addr,        // 外设内字节地址
    input  wire [31:0] cpu_wdata,
    input  wire [3:0]  cpu_wren,
    output reg  [31:0] cpu_rdata,
    // 物理 UART 与板载小键盘事件；按键同时提供独立 pending 状态
    input  wire        rx,
    input  wire        key_event,
    input  wire [3:0]  key_code,
    output wire        tx
);

    wire [7:0] rx_data_w;
    wire       rx_valid;
    reg  [7:0] rx_data_r;
    reg        rx_ready;
    reg        key_ready;
    reg  [3:0] key_data_r;

    reg  [7:0] tx_data_r;
    reg        tx_start;
    wire       tx_busy;
    wire       tx_done;

    uart_rx #(CLK_HZ, BAUD) u_rx (
        .clk(clk), .rst(reset), .rx(rx),
        .rx_data(rx_data_w), .rx_valid(rx_valid)
    );

    uart_tx #(CLK_HZ, BAUD) u_tx (
        .clk(clk), .rst(reset),
        .tx_data(tx_data_r), .tx_start(tx_start),
        .tx_busy(tx_busy), .tx_done(tx_done), .tx(tx)
    );

    // CPU 写有效电平的边沿检测
    reg write_d;
    wire write_now = cpu_sel && (cpu_wren != 4'b0000);

    always @(posedge clk) begin
        if (reset) begin
            rx_data_r  <= 8'd0;
            rx_ready   <= 1'b0;
            key_ready  <= 1'b0;
            key_data_r <= 4'd0;
            tx_data_r  <= 8'd0;
            tx_start   <= 1'b0;
            write_d    <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            write_d  <= write_now;

            if (key_event) begin
                key_ready  <= 1'b1;
                key_data_r <= key_code;
            end

            if (rx_valid || key_event) begin
                // 兼容旧程序：同一拍同时到达时优先保留真实 UART 字节。
                rx_data_r <= rx_valid ? rx_data_w : 8'h4B;
                rx_ready  <= 1'b1;
            end

            if (write_now && !write_d) begin
                case (cpu_addr)
                    8'h08: begin
                        // 程序应先查询 TX_STATUS；忙时丢弃本次写，避免重入。
                        if (!tx_busy) begin
                            tx_data_r <= cpu_wdata[7:0];
                            tx_start  <= 1'b1;
                        end
                    end
                    8'h10: rx_ready  <= 1'b0;
                    8'h18: key_ready <= 1'b0;
                    default: ;
                endcase
            end
        end
    end

    // 异步读，CPU 在其慢时钟周期末尾采样
    always @(*) begin
        case (cpu_addr)
            8'h00:   cpu_rdata = {24'd0, rx_data_r};
            8'h04:   cpu_rdata = {31'd0, rx_ready};
            8'h0C:   cpu_rdata = {31'd0, tx_busy};
            8'h14:   cpu_rdata = {31'd0, key_ready};
            8'h1C:   cpu_rdata = {28'd0, key_data_r};
            default: cpu_rdata = 32'd0;
        endcase
    end

endmodule
