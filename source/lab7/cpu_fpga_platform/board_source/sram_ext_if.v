//==========================================================================
// 模块名称 : sram_ext_if
// 功能描述 : 板载异步 SRAM（16 位宽）控制器。
//            把 CPU 侧的 32 位字访问拆成两个 16 位总线周期，对 CPU
//            呈现"异步读"语义：
//              - mem_wren==0 且地址变化（或写操作之后）时自动重读，
//                读出的 32 位数据锁存在 mem_rdata 并保持；
//              - mem_wren!=0 时触发一次写事务（低半字、高半字各一个
//                总线周期，UB/LB 对应字节使能），写完等待 mem_wren
//                归零后恢复读刷新。
// 时序约束 : clk 为快时钟（如 100MHz）。
//              TAA_CYC 个 clk 周期 >= 芯片 tAA（地址到数据有效）；
//              TWP_CYC 个 clk 周期 >= 芯片 tWP（写脉冲宽度）。
//            CPU 使用分频后的慢时钟，其一个周期必须大于一次完整
//            读/写事务时间（见 fpga_top 的时钟分频参数）。
// 芯片引脚 : 16 位异步 SRAM，带 UB/LB 字节使能（如 IS61WV25616、
//            各类 16bit PSRAM/SRAM 均可适配，时序参数用参数调整）。
//==========================================================================
module sram_ext_if #(
    parameter AW      = 11,   // CPU 侧字地址宽度
    parameter CHAW    = 18,   // 芯片半字地址宽度（256K x 16bit -> 18）
    parameter TAA_CYC = 2,    // 读地址保持的快时钟周期数（>= tAA / tclk）
    parameter TWP_CYC = 2     // 写脉冲的快时钟周期数（>= tWP / tclk）
)(
    input  wire             clk,        // 快时钟
    input  wire             reset,      // 同步复位，高有效
    // CPU / UART 调试桥侧：字寻址，异步读语义
    input  wire [AW-1:0]    mem_addr,   // 字地址
    input  wire [31:0]      mem_wdata,
    input  wire [3:0]       mem_wren,   // 字节写使能；全 0 表示读
    output reg  [31:0]      mem_rdata,
    output wire             busy,       // 正忙于读/写事务（含等待写使能撤出）
    output reg              wr_ack,     // 写请求已被锁存（1 拍脉冲）
    // 板载 SRAM 芯片引脚
    output reg  [CHAW-1:0]  sram_a,     // 半字地址
    inout  wire [15:0]      sram_dq,
    output reg              sram_ce_n,
    output reg              sram_oe_n,
    output reg              sram_we_n,
    output reg              sram_ub_n,
    output reg              sram_lb_n
);

    localparam S_IDLE  = 3'd0;
    localparam S_RDL   = 3'd1;
    localparam S_RDH   = 3'd2;
    localparam S_WRL   = 3'd3;
    localparam S_WRH   = 3'd4;
    localparam S_WWAIT = 3'd5;

    reg [2:0]     state;
    reg [7:0]     cnt;
    reg [AW-1:0]  raddr;        // 正在读的地址
    reg [AW-1:0]  waddr;        // 正在写的地址
    reg [31:0]    wdata_r;      // 正在写的数据
    reg [3:0]     wren_r;       // 正在写的字节使能
    reg [AW-1:0]  last_addr;    // 上次完成读的地址
    reg           force_rd;     // 复位后 / 写操作后强制重读

    reg           drv_en;       // dq 驱动使能（写时驱动，其余高阻）
    reg [15:0]    drv_data;

    assign sram_dq = drv_en ? drv_data : 16'hzzzz;
    assign busy    = (state != S_IDLE);

    //----------------------------------------------------------------------
    // 时序状态机
    //----------------------------------------------------------------------
    always @(posedge clk) begin
        if (reset) begin
            state     <= S_IDLE;
            cnt       <= 8'd0;
            wr_ack    <= 1'b0;
            mem_rdata <= 32'd0;
            last_addr <= {AW{1'b1}};
            force_rd  <= 1'b1;
            raddr     <= {AW{1'b0}};
            waddr     <= {AW{1'b0}};
            wdata_r   <= 32'd0;
            wren_r    <= 4'd0;
        end else begin
            wr_ack <= 1'b0;                 // 默认，仅在锁存写请求时拉高 1 拍
            case (state)
                //----------------------------------------------------------
                S_IDLE: begin
                    if (mem_wren != 4'b0000) begin
                        // 锁存写请求，先写低半字（有使能时）
                        waddr    <= mem_addr;
                        wdata_r  <= mem_wdata;
                        wren_r   <= mem_wren;
                        force_rd <= 1'b1;
                        wr_ack   <= 1'b1;
                        cnt      <= TWP_CYC + 1;  // TWP_CYC 拍 WE 脉冲 + 1 拍数据保持
                        if (mem_wren[1:0] != 2'b00) state <= S_WRL;
                        else                        state <= S_WRH;
                    end else if (force_rd || (mem_addr != last_addr)) begin
                        raddr <= mem_addr;
                        state <= S_RDL;
                        cnt   <= TAA_CYC;
                    end
                end
                //----------------------------------------------------------
                S_RDL: begin
                    if (cnt <= 8'd1) begin
                        mem_rdata[15:0] <= sram_dq;
                        state <= S_RDH;
                        cnt   <= TAA_CYC;
                    end else cnt <= cnt - 8'd1;
                end
                S_RDH: begin
                    if (cnt <= 8'd1) begin
                        mem_rdata[31:16] <= sram_dq;
                        last_addr <= raddr;
                        force_rd  <= 1'b0;
                        state     <= S_IDLE;
                    end else cnt <= cnt - 8'd1;
                end
                //----------------------------------------------------------
                S_WRL: begin
                    if (cnt <= 8'd1) begin
                        if (wren_r[3:2] != 2'b00) begin
                            state <= S_WRH;
                            cnt   <= TWP_CYC + 1;
                        end else state <= S_WWAIT;
                    end else cnt <= cnt - 8'd1;
                end
                S_WRH: begin
                    if (cnt <= 8'd1) state <= S_WWAIT;
                    else             cnt   <= cnt - 8'd1;
                end
                //----------------------------------------------------------
                S_WWAIT: begin
                    // 等 CPU 撤出写使能（慢时钟周期结束），避免重复写
                    if (mem_wren == 4'b0000) state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    //----------------------------------------------------------------------
    // 组合输出：芯片引脚与 dq 驱动
    // 写事务最后 1 拍释放 WE（posedge 时芯片锁存数据），数据继续保持，
    // 保证数据保持时间。
    //----------------------------------------------------------------------
    always @(*) begin
        sram_a    = {CHAW{1'b0}};
        sram_ce_n = 1'b1;
        sram_oe_n = 1'b1;
        sram_we_n = 1'b1;
        sram_ub_n = 1'b1;
        sram_lb_n = 1'b1;
        drv_en    = 1'b0;
        drv_data  = 16'h0000;
        case (state)
            S_RDL: begin
                sram_a    = {{(CHAW-AW-1){1'b0}}, raddr, 1'b0};
                sram_ce_n = 1'b0;
                sram_oe_n = 1'b0;
                sram_ub_n = 1'b0;
                sram_lb_n = 1'b0;
            end
            S_RDH: begin
                sram_a    = {{(CHAW-AW-1){1'b0}}, raddr, 1'b1};
                sram_ce_n = 1'b0;
                sram_oe_n = 1'b0;
                sram_ub_n = 1'b0;
                sram_lb_n = 1'b0;
            end
            S_WRL: begin
                sram_a    = {{(CHAW-AW-1){1'b0}}, waddr, 1'b0};
                sram_ce_n = 1'b0;
                sram_we_n = (cnt > 8'd1) ? 1'b0 : 1'b1;
                sram_lb_n = ~wren_r[0];
                sram_ub_n = ~wren_r[1];
                drv_en    = 1'b1;
                drv_data  = wdata_r[15:0];
            end
            S_WRH: begin
                sram_a    = {{(CHAW-AW-1){1'b0}}, waddr, 1'b1};
                sram_ce_n = 1'b0;
                sram_we_n = (cnt > 8'd1) ? 1'b0 : 1'b1;
                sram_lb_n = ~wren_r[2];
                sram_ub_n = ~wren_r[3];
                drv_en    = 1'b1;
                drv_data  = wdata_r[31:16];
            end
            default: ;
        endcase
    end

endmodule
