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
         reg  [31:0] A;              // rs1 源操作数寄存器的输出
         reg  [31:0] B;              // rs2 源操作数寄存器的输出
         reg  [31:0] PCNext;         // 寄存 pc + 4
         reg  [31:0] ALUOut;

         wire [31:0] read_data_1;    // 寄存器堆读口 1
         wire [31:0] read_data_2;    // 寄存器堆读口 2

         wire [31:0] imm;            // 立即数


         //--------------------------------------------------------------------------
         // 请补充其他
         //--------------------------------------------------------------------------



多周期 CPU 仿真验证
-------------------------------
与之前类似，本次实验的 testbench 文件直接提供。testbench 中需要在测试前用系统函数 ``$readmemh`` 对指令寄存器 imem 和数据寄存器 dmem 进行初始化。

与之前不同的是，本次采用 RISC-V 官方的软件模拟器 ``Spike`` 的结果作为 CPU 验证的 golden 模型。Spike 的运行结果事先打印在 .txt 文件中，由验证环境导入。验证环境在每条指令执行结束后，也就是下一条指令的 S0（取指）阶段比对 dut 和 ref 的结果。

请下载以下 4 个文件，并以 simulation source 的途径添加到 project 中。

   * :download:`tb_rv32i.sv (点击下载) <tb_rv32i.sv>` ：testbench 文件
   * :download:`imem.hex (点击下载) <imem.hex>` ：须预读的指令机器码文件
   * :download:`dmem.hex (点击下载) <dmem.hex>` ：须预读的数据机器码文件
   * :download:`ref_trace.txt (点击下载) <ref_trace.txt>` ：Spike 模拟器的运行结果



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
经过不断扩充和打磨，一个具备基础指令集的 CPU 通过了指令级的测试，我们终于可以让它上板，成为真正的 **硬件** 处理器啦！不过，板上的实现和单纯仿真还是有着一些不同，需要对代码做一些改造。

存储器的板上实现
-------------------------------
存储器单元在仿真时，是通过例化 SRAM 模块实现的，从模块层次结构上看，SRAM 模块被包含在 CPU 顶层中。然而，在 FPGA 板上实现时，存储器的功能是由板载 RAM 芯片完成的。

.. figure:: ./pics/sram_chip.png
   :alt: sram_chip
   :align: center
   :scale: 25

为了实现仿真排错和上板实现两种设置之间的丝滑切换，需要将 CPU 中的与存储相连的 4 个信号引出 CPU 模块，以便和板载内存相连。并且添加一个参数 ``EXTERNAL_MEM`` 来表示是否使用外部存储，如代码示例。这个参数可以用来选择两路存储器的读出数据 RDATA 中的一路，进入 CPU 的其他模块。这部分对 CPU 的模块改动请自行完成。

.. figure:: ./pics/sram_external.png
   :alt: sram_external
   :align: center
   :scale: 100

.. code-block:: v
   :caption: top 代码
   :emphasize-lines: 3, 9, 10, 11, 12
   :linenos:

   module multi_cycle_CPU_top #(
      parameter AW = 14,
      parameter EXTERNAL_MEM = 0
   )(
      input  wire        clk,
      input  wire        reset,
      input  wire [31:0] start_pc,    // 程序起始地址：复位后 PC 从该地址开始取指令
      
      output wire [31:0] mem_addr_o,  // mem 的访问地址
      output wire [31:0] mem_wdata_o, // mem 的写入数据
      output wire [3:0]  mem_wren_o,  // mem 的字节写使能
      input  wire [31:0] mem_rdata_i  // mem 的读出数据
   );

   ......



给 CPU 配上外设
-------------------------------
现在，处理器和存储器分别都有了各自的硬件实现，不过这个处理器目前还很 “封闭”，只能从存储器中取指执行，缺少和外部世界实时交互的能力。真实的计算机系统通常会连接很多外设，例如键盘、鼠标、显示器、网卡、磁盘、定时器和串口等。

所以，接下来我们为 CPU 增加一个非常经典的外设：UART 串口，帮助它和外界进行数据传输。UART 可以让处理器向外传输 (transmit) 字符信息，也可以进一步从外部接收 (receive) 输入信息。在裸机系统和嵌入式系统中，串口经常被用来输出调试信息，类似于软件中的 print。完成 UART 扩展后，我们的 CPU 就不再只是 “默默运行”，而是能够通过串口把运行结果打印出来。如果我们把 FPGA 实现的 CPU 通过串口和另一台计算机（比如我们台式主机或者笔记本电脑，此处我们叫它 “上位机”）连接起来，那么它们就可以进行通信啦！

那么问题又来了，处理器是如何操控外设的呢？处理器本质上是在读写外设内部的寄存器。这些寄存器对外设的功能起到控制作用。 对于处理器来说，只要这些外设内部的寄存器被映射到了某个地址，处理器就可以通过 load 或 store 访存指令来访问它们，就像访问常规存储器一样。

这就是 **"MMIO"** (Memory Mapped I/O，内存映射 I/O) 的核心思想：把外设寄存器映射到处理器的统一地址空间中，让处理器可以像访问内存一样访问外设。例如，我们可以约定地址空间如下：

   * 程序的存储空间  : ``0x8000_0000 ~ 0x8000_FFFF``
   * 数据的存储空间  : ``0x8001_0000 ~ 0x8001_FFFF``
   * UART 映射空间  : ``0x1000_0000 ~ 0x1000_0FFF``

既然 UART 被编入了统一地址空间，那么当然也应该用 CPU 中引出的 4 个信号来控制读写。

.. figure:: ./pics/uart_sram.png
   :alt: uart_sram.png
   :align: center
   :scale: 40


上位机的控制
-------------------------------
如果要让上图中的 CPU 运行程序，程序代码需要在运行之前被放到板载内存中去，这个步骤由谁完成呢？由于上位机是具备操作系统的完备计算机系统，这个任务当然要交给它。

实际上，上位机此时需要发挥很多大作用，包括下载程序到内存、从内存回读程序、调试 CPU等等。所以我们需要给上位机开辟一条路径，让它可以完成这些工作。如下图所示，增加了调试桥的功能，并且由于调试桥也需要访问内存，所以新增了总线仲裁的模块用来选择在某一个时刻是让 CPU 还是调试桥访问内存。

.. figure:: ./pics/fpga_top.png
   :alt: fpga_top.png
   :align: center
   :scale: 40


放心，这里我们直接给出包含外设和控制路径的板上系统代码：:download:`cpu_fpga_platform.zip (点击下载) <cpu_fpga_platform.zip>` ，各文件夹的内容如图所示。

.. figure:: ./pics/platform.png
   :alt: platform.png
   :align: center
   :scale: 80

请将压缩包解压，然后进行以下步骤：

   * 将文件夹 board_source 中所有 .v 文件添加到 vivado project 中作为 source files
   * 将 fpga_top 模块设置为顶层
   * 添加 constraints 文件夹中的约束文件
   * 进行综合、实现、生成 bitstream 文件
   * 连接 FPGA 板，将 bitstream 文件下载到板内

把你写的 CPU 用起来！
-------------------------------
CPU 的 UART 和上位机的串口已经连接。但是上位机有很多个串口，首先要确定的是CPU 连接到了上位机的哪个串口。这个可以通过查看 **设备管理器** 获知。如图所示的例子中，串口号为 “COM4”，你用的上位机中可能不一样，取决于你把数据线插进了哪一个 USB 插口。

.. figure:: ./pics/serialNo.png
   :alt: serialNo.png
   :align: center
   :scale: 90

CPU 的 UART 传出来的信息我们需要在上位机（台式机或笔记本）上进行监测，这里我们不另外安装软件，而是用 Windows Powershell 来实现。打开解压后的文件夹，右键选择 “在终端中打开”。

.. figure:: ./pics/windowpowershell.png
   :alt: windowpowershell.png
   :align: center
   :scale: 45


CPU 已经万事俱备，只欠程序。在 apps 文件夹中我们准备了两个小程序做演示之用。

程序一： ``哈气猫咪``:

在打开的终端中键入以下命令 (注意替换实际的串口号) 并等待......

``powershell -ExecutionPolicy Bypass -File apps\hachimi\hachimi_host.ps1 -Port COM4 -Verify``

如果成功，终端中出现一只可爱的小猫咪，此时如果按动 FPGA 板上的键盘的任意键，生气的猫咪开始哈气。不过这只猫咪脾气尚可，很短时间它就会恢复可爱状态。

.. figure:: ./pics/耄耋.jpg
   :alt: 耄耋.jpg
   :align: center
   :scale: 70

这是一个简单的交互式程序，但它涵盖了处理器与外设交互的核心流程：轮询 UART 接收 → 处理 → 发送 UART 数据。它的工作流程如下：

   1. 处理器启动后，通过 UART 向外发送小猫图像的 ASCII 字符串；
   2. 程序进入等待循环，不断检测 UART 接收寄存器是否有数据；
   3. 当用户按下键盘上的任意按键时，这个按键字符被发送给 UART 接收寄存器；
   4. 处理器接收了这个按键字符，向外发送的字符串切换到"哈气"模式；
   5. 延时一段时间后，程序重新发送"乖巧"模式的字符串，回到等待状态。

程序二： ``2048 游戏``:

在打开的终端中键入以下命令 (注意替换实际的串口号) 并等待......

``ppowershell -ExecutionPolicy Bypass -File apps\game2048\game2048_host.ps1 -Port COM4 -Verify``

如果成功，终端中会提醒输入游戏的种子，此后便可以在终端上玩起来了。

玩家通过上下左右滑动方块 (2=上、4=左、6=右、8=下、A=退出、B=重开)，将相同的数字合并，目标是组合出2048的值。

   1. 棋盘与初始数字：游戏在4×4的方格棋盘上进行，初始会随机生成两个数字方块。
   2. 移动与合并：玩家每次可以选择上下左右一个方向滑动，所有方块会向该方向靠拢。相同数字的方块碰撞时会合并，合并后的数字为原数字之和（如2+2=4，4+4=8）。
   3. 新增方块：每次有效移动后，系统会在空白格随机生成一个新方块。
   4. 得分机制：每次合并的数字即为得分，分数累加。
   5. 游戏结束条件：当棋盘被填满且没有可合并的相邻方块时，游戏结束。

.. figure:: ./pics/2048key.png
   :alt: 2048key.png
   :align: center
   :scale: 20


3. 报告提交
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
恭喜伙伴们走完了处理器设计之旅：ALU -> 7 条指令单周期 -> 全指令单周期 -> 全指令多周期处理器，并在 FPGA 上用你自己的处理器运行程序 —— 你已经构建了一台能够真正运行的计算机，尽管它还是婴幼级。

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
