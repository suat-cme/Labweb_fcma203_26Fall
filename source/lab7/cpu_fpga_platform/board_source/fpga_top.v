//==========================================================================
// 模块名称 : fpga_top
// 功能描述 : FPGA 板级顶层（xc7a100t）
//              - multicpu_top（EXTERNAL_MEM=1）：RV32I 多周期 CPU，
//                跑分频后的慢时钟 sys_clk；
//              - uart_bridge：上位机调试桥，跑 100MHz 快时钟，负责下载
//                程序、拉住/释放 CPU 复位、回读内存（CPU 停止时占总线）；
//              - sram_ext_if：板载 16 位异步 SRAM 控制器，跑快时钟，
//                对 CPU/桥呈现异步读语义。
// 总线仲裁 : cpu_rst=1（CPU 停止）时 UART 桥占用 SRAM 总线；
//            cpu_rst=0（CPU 运行）时 CPU 占用，桥的 W/R 命令会被 NACK。
// 时钟分频 : sys_clk = clk100 / SYS_DIV（SYS_DIV 须为偶数）。慢时钟周期
//            必须大于 sram_ext_if 一次完整读/写事务时间（约
//            4*(TAA_CYC+1) 个快时钟周期），默认 SYS_DIV=20 → 5MHz。
//            演示用 fabric 分频即可；正式设计建议改用 Clocking Wizard。
// Minisys : 使用三片 IS61WV51216BLL-10MI 中的低 16 位数据通道，
//            19 位半字地址；上电自动复位，UART 'S' 命令可复位 CPU。
//==========================================================================
module fpga_top #(
    parameter CLK_HZ   = 100_000_000,
    parameter BAUD     = 115200,
    parameter AW       = 13,            // CPU/桥侧字地址宽度（13 -> 32KB）
    parameter CHAW     = 19,            // Minisys SRAM：512K x 16bit / 芯片
    parameter SYS_DIV  = 20,            // 慢时钟分频比（偶数）
    parameter TAA_CYC  = 2,             // 20ns >= IS61WV51216BLL-10MI tAA
    parameter TWP_CYC  = 2,             // 20ns >= 芯片 tWP
    parameter RD_WAIT  = 20,            // 桥读等待快时钟周期数
    parameter KEY_DEBOUNCE_MS = 20,     // 小键盘消抖时间，板级仿真可缩短
    parameter START_PC = 32'h8000_0000  // CPU 起始 PC（高位截断别名到窗口 0）
)(
    input  wire             clk100,     // 板载 100MHz 晶振（Y18）
    input  wire             uart_rx,
    output wire             uart_tx,
    output wire [1:0]       led,        // led[0]=停止/按键 led[1]=CPU运行
    // Minisys 4x4 小键盘：逐行拉低，检测列组合并译出键号
    output wire [3:0]       kp_row,
    input  wire [3:0]       kp_col,
    // 板载 SRAM 芯片引脚（使用 48 位总线中的低 16 位，带 UB/LB）
    output wire [CHAW-1:0]  sram_a,
    inout  wire [15:0]      sram_dq,
    output wire             sram_ce_n,
    output wire             sram_oe_n,
    output wire             sram_we_n,
    output wire             sram_ub_n,
    output wire             sram_lb_n
);

    //----------------------------------------------------------------------
    // 上电复位：FPGA 配置完成后保持 3 拍，随后自动释放。
    // 不使用手册标注的 R20：该封装中 R20 为 GND，不是用户 I/O。
    //----------------------------------------------------------------------
    reg [2:0] rst_sync = 3'b111;
    always @(posedge clk100)
        rst_sync <= {rst_sync[1:0], 1'b0};
    wire rst_i = rst_sync[2];           // 快时钟域复位，高有效

    //----------------------------------------------------------------------
    // 慢时钟分频：sys_clk = clk100 / SYS_DIV
    //----------------------------------------------------------------------
    reg [15:0] divcnt    = 16'd0;
    reg        sys_clk_r = 1'b0;
    always @(posedge clk100) begin
        if (divcnt == (SYS_DIV/2 - 1)) begin
            divcnt    <= 16'd0;
            sys_clk_r <= ~sys_clk_r;
        end else begin
            divcnt <= divcnt + 16'd1;
        end
    end
    wire sys_clk = sys_clk_r;

    //----------------------------------------------------------------------
    // UART 调试桥（快时钟域）。INTERACTIVE=1 时，CPU 运行期间的普通串口
    // 字节交给程序；Ctrl-] 保留为上位机停止命令。
    //----------------------------------------------------------------------
    wire           cpu_rst;             // 1 = CPU 停止，桥占总线和 TX
    wire [AW-1:0]  br_addr;
    wire [31:0]    br_wdata;
    wire           br_we;
    wire           bridge_tx;
    wire           cpu_uart_tx;

    wire [31:0]    mem_rdata;
    wire           mem_busy;
    wire           mem_wr_ack;

    uart_bridge #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .AW(AW),
                  .RD_WAIT(RD_WAIT), .INTERACTIVE(1))
    u_bridge (
        .clk(clk100), .rst(rst_i),
        .rx(uart_rx), .tx(bridge_tx),
        .cpu_rst(cpu_rst),
        .mem_addr(br_addr), .mem_wdata(br_wdata), .mem_we(br_we),
        .mem_rdata(mem_rdata), .mem_busy(mem_busy), .mem_wr_ack(mem_wr_ack)
    );

    //----------------------------------------------------------------------
    // CPU（慢时钟域，EXTERNAL_MEM=1：存储器接口引出）
    //----------------------------------------------------------------------
    wire [31:0] cpu_mem_addr;           // 字节地址
    wire [31:0] cpu_mem_wdata;
    wire [3:0]  cpu_mem_wren;

    // CPU 内存映射 UART：0x10000000~0x100000FF
    wire        cpu_uart_sel = (cpu_mem_addr[31:12] == 20'h10000);
    wire [31:0] cpu_uart_rdata;
    wire [31:0] cpu_mem_rdata = cpu_uart_sel ? cpu_uart_rdata : mem_rdata;

    multi_cycle_CPU_top #(.AW(AW), .EXTERNAL_MEM(1)) u_cpu (
        .clk        (sys_clk),
        .reset      (rst_i | cpu_rst),
        .start_pc   (START_PC),
        .mem_addr_o (cpu_mem_addr),
        .mem_wdata_o(cpu_mem_wdata),
        .mem_wren_o (cpu_mem_wren),
        .mem_rdata_i(cpu_mem_rdata)
    );

    //----------------------------------------------------------------------
    // 总线仲裁：CPU 停止时桥占 SRAM；运行时 UART 访问不进入 SRAM
    //----------------------------------------------------------------------
    wire [AW-1:0] if_addr  = cpu_rst ? br_addr          : cpu_mem_addr[AW+1:2];
    wire [31:0]    if_wdata = cpu_rst ? br_wdata         : cpu_mem_wdata;
    wire [3:0]     if_wren  = cpu_rst ? {4{br_we}}       :
                              (cpu_uart_sel ? 4'b0000    : cpu_mem_wren);

    //----------------------------------------------------------------------
    // Minisys 小键盘逐行扫描。key_pulse 保持原任意键事件语义；key_code
    // 为行列键号，供 2048 的方向/退出/重开输入，学生 CPU 接口不变。
    //----------------------------------------------------------------------
    wire       key_pulse;
    wire [3:0] key_code;
    wire       key_down;
    keypad_anykey #(.CLK_HZ(CLK_HZ), .DEBOUNCE_MS(KEY_DEBOUNCE_MS)) u_keypad (
        .clk(clk100), .reset(rst_i | cpu_rst),
        .kp_row(kp_row), .kp_col(kp_col), .key_pulse(key_pulse),
        .key_code(key_code), .key_down(key_down)
    );

    //----------------------------------------------------------------------
    // CPU 内存映射 UART 外设
    //----------------------------------------------------------------------
    uart_dev #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_uart (
        .clk(clk100), .reset(rst_i | cpu_rst),
        .cpu_sel(cpu_uart_sel && !cpu_rst),
        .cpu_addr(cpu_mem_addr[7:0]),
        .cpu_wdata(cpu_mem_wdata), .cpu_wren(cpu_mem_wren),
        .cpu_rdata(cpu_uart_rdata),
        .rx(uart_rx), .key_event(key_pulse), .key_code(key_code),
        .tx(cpu_uart_tx)
    );

    // 停止时发送桥 ACK/回读数据；运行时发送 CPU 程序数据
    assign uart_tx = cpu_rst ? bridge_tx : cpu_uart_tx;

    //----------------------------------------------------------------------
    // 板载 SRAM 控制器（快时钟域）
    //----------------------------------------------------------------------
    sram_ext_if #(.AW(AW), .CHAW(CHAW), .TAA_CYC(TAA_CYC), .TWP_CYC(TWP_CYC))
    u_sramif (
        .clk(clk100), .reset(rst_i),
        .mem_addr(if_addr), .mem_wdata(if_wdata), .mem_wren(if_wren),
        .mem_rdata(mem_rdata), .busy(mem_busy), .wr_ack(mem_wr_ack),
        .sram_a(sram_a), .sram_dq(sram_dq),
        .sram_ce_n(sram_ce_n), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n),
        .sram_ub_n(sram_ub_n), .sram_lb_n(sram_lb_n)
    );

    //----------------------------------------------------------------------
    // LED 指示。CPU运行时led[0]显示消抖后的按键状态；CPU停止时常亮。
    //----------------------------------------------------------------------
    assign led[0] = cpu_rst | key_down;
    assign led[1] = ~cpu_rst;           // 亮 = CPU 运行

endmodule
