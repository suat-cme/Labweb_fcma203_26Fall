##=========================================================================
## minisys.xdc - Minisys 实验板（XC7A100T-1FGG484C）完整约束
## 依据：Minisys 硬件手册 1.1
## 顶层：fpga_top
##
## SRAM：三片 IS61WV51216BLL-10MI 组成 512K x 48bit。
##       本设计使用 U4 的低 16 位 MEM_D[15:0]，三片共享地址和控制信号；
##       高 32 位数据通道不使用。CHAW=19，一个 32 位字拆成两个半字访问。
##=========================================================================

## 配置电压
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

##-------------------------------------------------------------------------
## 100 MHz 晶振
##-------------------------------------------------------------------------
set_property PACKAGE_PIN Y18 [get_ports clk100]
set_property IOSTANDARD LVCMOS33 [get_ports clk100]
create_clock -period 10.000 -name clk100 [get_ports clk100]

## CPU 慢时钟：fpga_top.sys_clk_r = clk100 / 20 = 5 MHz
create_generated_clock -name cpu_clk -source [get_ports clk100] \
    -divide_by 20 [get_pins sys_clk_r_reg/Q]

## 快慢时钟按周期数约定交换稳定数据，不做跨时钟时序约束
set_clock_groups -asynchronous \
    -group [get_clocks clk100] \
    -group [get_clocks cpu_clk]

## 复位使用 FPGA 上电自动复位；上位机 'S' 命令可停止并复位 CPU。
## 手册 1.1 图 1-3 标注的 R20 在 XC7A100T-FGG484 中为 GND，不能作按键输入。

##-------------------------------------------------------------------------
## CP2102 USB 转 UART：115200 8N1
##   uart_rx 为 FPGA 接收，uart_tx 为 FPGA 发送
##-------------------------------------------------------------------------
set_property PACKAGE_PIN Y19 [get_ports uart_rx]
set_property PACKAGE_PIN V18 [get_ports uart_tx]
set_property IOSTANDARD LVCMOS33 [get_ports {uart_rx uart_tx}]
set_false_path -from [get_ports uart_rx]
set_false_path -to   [get_ports uart_tx]

##-------------------------------------------------------------------------
## 红色 LED：RLD0 = CPU 停止，RLD1 = CPU 运行；高电平点亮
##-------------------------------------------------------------------------
set_property PACKAGE_PIN N19 [get_ports {led[0]}]
set_property PACKAGE_PIN N20 [get_ports {led[1]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]

##-------------------------------------------------------------------------
## SRAM 地址：三片芯片共享 MEM_A[18:0]
##-------------------------------------------------------------------------
set_property PACKAGE_PIN W20  [get_ports {sram_a[0]}]
set_property PACKAGE_PIN W19  [get_ports {sram_a[1]}]
set_property PACKAGE_PIN V20  [get_ports {sram_a[2]}]
set_property PACKAGE_PIN U20  [get_ports {sram_a[3]}]
set_property PACKAGE_PIN AB22 [get_ports {sram_a[4]}]
set_property PACKAGE_PIN AB21 [get_ports {sram_a[5]}]
set_property PACKAGE_PIN Y22  [get_ports {sram_a[6]}]
set_property PACKAGE_PIN Y21  [get_ports {sram_a[7]}]
set_property PACKAGE_PIN AA21 [get_ports {sram_a[8]}]
set_property PACKAGE_PIN AA20 [get_ports {sram_a[9]}]
set_property PACKAGE_PIN W22  [get_ports {sram_a[10]}]
set_property PACKAGE_PIN W21  [get_ports {sram_a[11]}]
set_property PACKAGE_PIN T20  [get_ports {sram_a[12]}]
set_property PACKAGE_PIN R19  [get_ports {sram_a[13]}]
set_property PACKAGE_PIN P19  [get_ports {sram_a[14]}]
set_property PACKAGE_PIN U21  [get_ports {sram_a[15]}]
set_property PACKAGE_PIN T21  [get_ports {sram_a[16]}]
set_property PACKAGE_PIN V22  [get_ports {sram_a[17]}]
set_property PACKAGE_PIN U22  [get_ports {sram_a[18]}]

##-------------------------------------------------------------------------
## SRAM 数据：U4 的 MEM_D[15:0]
##-------------------------------------------------------------------------
set_property PACKAGE_PIN AA18 [get_ports {sram_dq[0]}]
set_property PACKAGE_PIN AB18 [get_ports {sram_dq[1]}]
set_property PACKAGE_PIN U17  [get_ports {sram_dq[2]}]
set_property PACKAGE_PIN U18  [get_ports {sram_dq[3]}]
set_property PACKAGE_PIN P14  [get_ports {sram_dq[4]}]
set_property PACKAGE_PIN R14  [get_ports {sram_dq[5]}]
set_property PACKAGE_PIN R18  [get_ports {sram_dq[6]}]
set_property PACKAGE_PIN T18  [get_ports {sram_dq[7]}]
set_property PACKAGE_PIN N17  [get_ports {sram_dq[8]}]
set_property PACKAGE_PIN P17  [get_ports {sram_dq[9]}]
set_property PACKAGE_PIN P15  [get_ports {sram_dq[10]}]
set_property PACKAGE_PIN R16  [get_ports {sram_dq[11]}]
set_property PACKAGE_PIN N13  [get_ports {sram_dq[12]}]
set_property PACKAGE_PIN N14  [get_ports {sram_dq[13]}]
set_property PACKAGE_PIN P16  [get_ports {sram_dq[14]}]
set_property PACKAGE_PIN R17  [get_ports {sram_dq[15]}]

##-------------------------------------------------------------------------
## SRAM 控制：CE/OE/WE/UB/LB 均低有效
##-------------------------------------------------------------------------
set_property PACKAGE_PIN V17  [get_ports sram_ce_n]
set_property PACKAGE_PIN AB20 [get_ports sram_oe_n]
set_property PACKAGE_PIN W17  [get_ports sram_we_n]
set_property PACKAGE_PIN V19  [get_ports sram_ub_n]
set_property PACKAGE_PIN AA19 [get_ports sram_lb_n]

set_property IOSTANDARD LVCMOS33 [get_ports {sram_a[*] sram_dq[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {sram_ce_n sram_oe_n sram_we_n sram_ub_n sram_lb_n}]

## 外部异步 SRAM 的 tAA/tWP 由控制器的快时钟周期数保证
set_false_path -to   [get_ports {sram_a[*] sram_dq[*] sram_ce_n sram_oe_n sram_we_n sram_ub_n sram_lb_n}]
set_false_path -from [get_ports {sram_dq[*]}]

##-------------------------------------------------------------------------
## 4x4 矩阵小键盘：K8~K5 为行，K4~K1 为列（手册 1.1 第 13 页）
## FPGA 逐行输出低电平；列输入使用上拉，由行列组合译出 0~15 键号。
## K9/L4 接固定电平，不参与扫描。
##-------------------------------------------------------------------------
set_property PACKAGE_PIN L5 [get_ports {kp_row[0]}]
set_property PACKAGE_PIN J6 [get_ports {kp_row[1]}]
set_property PACKAGE_PIN K6 [get_ports {kp_row[2]}]
set_property PACKAGE_PIN M2 [get_ports {kp_row[3]}]
set_property PACKAGE_PIN K3 [get_ports {kp_col[0]}]
set_property PACKAGE_PIN L3 [get_ports {kp_col[1]}]
set_property PACKAGE_PIN J4 [get_ports {kp_col[2]}]
set_property PACKAGE_PIN K4 [get_ports {kp_col[3]}]
# 行列同处 Bank35，VCCO=3.3V；不能将列改为LVCMOS18，否则DRC BIVC-1。
set_property IOSTANDARD LVCMOS33 [get_ports {kp_row[*] kp_col[*]}]
set_property PULLUP true [get_ports {kp_col[*]}]
set_false_path -from [get_ports {kp_col[*]}]
