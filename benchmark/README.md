# Nexys A7 板上吞吐量测量

测量使用原工程的 3 路、6 位 QC-LDPC 译码核心和 6 个 BRAM 向量。每种向量连续回放 32 帧。计数在 FPGA 内进行，每批结束后通过板载 USB 串口发送结果。USB 和串口传输的时间不计入结果。100 MHz 为板载振荡器的标称频率。

| 计数 | 起止点 |
| --- | --- |
| 核心周期 | 帧命令接受后的第一拍到最终伴随式检查结束，含 BRAM 装载空拍 |
| 首输出延迟 | 帧命令接受到第一组硬判决被回放逻辑接收 |
| 稳态帧间隔 | 同批首帧命令到第 32 帧命令之间的周期数除以 31 |
| 整批周期 | 同批首帧命令到第 32 帧最后一组输出被接收 |

回放吞吐量等于 324 信息位乘以 100 MHz 后除以实测的稳态帧间隔，含 BRAM 输入、迭代译码和整个输出流。成功信息吞吐量还扣除了已知存在信息位错误的测试帧。限轮含噪向量预期伴随式失败，RTL 逐位输出仍须与定点参考一致。重复样本用于复核计数一致性。

## 复现

在项目根目录执行下列命令。构建需要 Vivado 和 Python 的 NumPy，采集另需 pyserial。Vivado 未加入 PATH 时可传入 -VivadoRoot 或设置 XILINX_VIVADO，依赖版本见 [requirements.txt](../requirements.txt)。USB 串口使用 115200 8N1，可按当前端口号替换 COM11。写入使用 JTAG 易失配置。

~~~powershell
.\benchmark\run.ps1 sim
.\benchmark\run.ps1 build
.\benchmark\run.ps1 program
python .\benchmark\capture.py COM11 --batches 3
.\benchmark\run.ps1 program -Bitstream .\results\qc_ldpc_selftest.bit
~~~

采集脚本在 results 下保存原始 UART 数据和 CSV。每条 UART 记录含 44 字节，依次为 QCL1、9 个小端 32 位字段、END!。字段顺序为帧数和向量编号、校验失败数和参考不符数、迭代次数总和、核心周期总和、首输出延迟总和、首尾帧命令跨度、整批跨度、计算周期总和、写回周期总和。前两个字段的高低各 16 位，其余字段均为完整 32 位整数。

## 2026-11-27 实测

每种向量采集 3 批、共 96 帧，六种合计 576 帧。三批计数一致，硬判决和参考元数据均匹配。限轮含噪向量的 96 帧按预期未通过伴随式检查，正确的信息吞吐量记为 0。

| 迭代数 | 译码核心周期 | 首输出延迟 | 稳态帧间隔 | 信息吞吐量 |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 7,992 | 79.94 µs | 84.25 µs | 3.8457 Mbit/s |
| 3 | 23,112 | 231.14 µs | 235.45 µs | 1.3761 Mbit/s |
| 4 | 30,672 | 306.74 µs | 311.05 µs | 1.0416 Mbit/s |

[实测 CSV](../results/throughput_board_20261127_135607.csv) · [原始 UART 记录](../results/throughput_board_20261127_135607.bin) · [测量位流烧录日志](../results/qc_ldpc_benchmark_jtag_20261127_135606.log) · [恢复原位流验证](../results/jtag_verify_20261127_135659.log)
