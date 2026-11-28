实验七 RV32I 全指令多周期 CPU 设计
========================


在实验六中设计的单周期 CPU 的基础上，我们将在本实验中完成多周期实现的版本，通过仿真验证，并运用我们自己设计的 CPU 完成一些有趣的功能。


1. 多周期 CPU 设计与仿真
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
多周期 CPU 设计
-------------------------------
参考课堂上讲解的 7 条指令版本单周期转换到多周期的方法，将实验六中 RV32I 全指令的单周期 CPU 改为用多周期实现。

.. admonition:: 必做内容1：多周期 CPU 数据通路设计 
   :class: mytodo

   画出本次实验的多周期 CPU 数据通路图。


.. admonition:: 必做内容2：多周期 CPU verilog 代码设计
   :class: mytodo

   根据你画出的数据通路图，完成多周期 CPU 的 verilog 代码设计。

   一些模块可以复用，如 ALU、ALUcontrol、imm_gen、regfile、pc 寄存器模块。
   
   还有一些模块需要针对多周期进行修改：

   * 存储器将 imem 和 dmem 的功能合二为一，module 名为 mem
   * 增加周期间数据传递所用的寄存器，如 IR、MDR、A、B、PCNext、ALUOut 等
   * 增加必要的多路选择逻辑，如 mem 的地址输入、mem 的数据输入、regfile 的写数据、ALU 的两个输入等
   * control 模块中，用有限状态机 FSM 实现对各时钟周期的控制

   为了防止 testbench 中抓取信号时因找不到而报错，请按以下规则设计，以保证被引用的节点存在：

   .. figure:: ./pics/naming.png
      :alt: naming
      :align: center
      :scale: 80

  
   Top 模块的部分代码示例如下，请将其他部分补充完整。

   .. code-block:: v
      :caption: top 代码
      :linenos:

      module multi_cycle_CPU_top #(
         parameter AW = 14
      )(
         input  wire        clk,
         input  wire        reset,
         input  wire [31:0] start_pc    // 程序起始地址：复位后 PC 从该地址开始取指令
      );

         //--------------------------------------------------------------------------
         // 给定的一部分内部连线
         //--------------------------------------------------------------------------
         wire [31:0] pc;             // 当前 PC
         reg  [31:0] IR;             // IR 输出的指令
         reg  [31:0] MDR;            // MDR 输出的数据
         reg  [31:0] A;              // A stores read_data_1 of register
         reg  [31:0] B;              // B stores read_data_2 of register
         reg  [31:0] PCNext;         // PCNext stores pc+4
         reg  [31:0] ALUOut;

         wire [31:0] read_data_1;    // 寄存器堆读口 1
         wire [31:0] read_data_2;    // 寄存器堆读口 2

         wire [31:0] imm;            // 立即数


         //--------------------------------------------------------------------------
         // 请补充其他
         //--------------------------------------------------------------------------



多周期 CPU 仿真
-------------------------------
本次实验的 testbench 文件直接提供，:download:`tb_rv32i.sv (点击下载) <tb_rv32i.sv>` 。

与之前类似，testbench 中需要在测试前用系统函数 ``$readmemh`` 对指令寄存器 imem 和数据寄存器 dmem 进行初始化。为指令存储器 imem 和数据存储器 dmem 准备的初始化机器码文件提供如下，:download:`imem.hex (点击下载) <imem.hex>` 和 :download:`dmem.hex (点击下载) <dmem.hex>`。请下载这两个 .hex 文件并以 simulation source 的途径添加到 project 中。

本次多周期 CPU 验证的 golden 模型，采用 RISC-V 官方的软件模拟器 Spike 的结果。Spike 的运行结果事先打印在文件中 :download:`ref_trace.txt (点击下载) <ref_trace.txt>`，由验证环境导入。验证环境在每条指令执行结束后，也就是下一条指令的 S0（取指）阶段比对 dut 和 ref 的结果。请下载这个 .txt 文件并以 simulation source 的途径添加到 project 中。


.. admonition:: 必做内容3：CPU testbench 仿真
   :class: mytodo

   完成 Top 模块的测试。

   如果对比结果有误，软件会在 Tcl Console 一栏内给出提示信息。如下图所示。

   .. figure:: ./pics/error.png
      :alt: error
      :align: center
      :scale: 60

   请 de 出所有的 bug，并对所有测试用例都通过的界面进行截图，示例如下。

   .. figure:: ./pics/pass.png
      :alt: pass
      :align: center
      :scale: 100


2. CPU 的 FPGA 实现与应用
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
CPU 的 FPGA 实现与应用
-------------------------------



3. 报告提交
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

本次实验需要提交：

   * 实验报告：:download:`下载实验报告模板 <Lab7_Report_26Fall.docx>` 
   * ``.v`` 文件压缩包：只需设计文件，无需仿真文件
   * 演示视频：录制 “哈气猫咪” 和 “2048” 的演示视频，要求将学生卡放置在镜头内

三项一同扫码提交（支持从微信聊天记录上传）。

.. raw:: html

   <p>Deadline ：<strong style="color: #d32f2f;">2026-12-20 23:59:59 </strong>。</p>

.. figure:: ./pics/FCMA203_26Fall_Lab7QR.png
   :alt: QRcode
   :scale: 50
   :align: center
