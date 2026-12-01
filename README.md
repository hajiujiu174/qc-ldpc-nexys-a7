# QC-LDPC 译码器首版

采用 IEEE 802.11 的 (648, 324) QC-LDPC 码，提升因子为 27。首版包含 Python 参考链路、3 路并行定点 RTL 和 Nexys A7-100T 的 BRAM 回放自检。设计使用 100 MHz 板载时钟。

基矩阵见 [ieee80211_648_r12.txt](ieee80211_648_r12.txt)。每个非空子块的第 `r` 行在第 `(r + shift) mod 27` 列取 1，`-1` 表示全零子块。矩阵尺寸为 324×648，编码器在 GF(2) 上求校验位，对每个生成码字检查 `Hcᵀ = 0`。来源见 [IEEE Std 802.11-2012，第 20.3.11.7.4 节及附录 F 表 F-1(a)](https://mrncciew.com/wp-content/uploads/2014/10/ieee-802-11-2012.pdf)。

## 参考模型与实验

- [qc_ldpc.py](qc_ldpc.py) 实现系统编码、BPSK、AWGN、浮点和定点分层归一化 Min-Sum。正 LLR 对应 0，零也判为 0。量化比例统一为 2，输入半值向远离零的方向取整。定点 5、6、8 位 LLR 各使用等宽边消息与比 LLR 多两位的 APP，全部对称饱和。校验外信息乘 `3/4` 后按幅值四舍五入。分层方法参见 [Hocevar](https://doi.org/10.1109/sips.2004.1363033)。
- [vectors/frames.json](vectors/frames.json) 记录 6 个测试帧的预期输出状态与周期。ROM 包含逐组输入 LLR 和全部码字硬判决。`awgn_samples.npz` 保留定向含噪帧的接收信号、原始 LLR、缩放后的量化前 LLR、定点输入及发送和译码码字。
- [BER/FER 数据](results/ber_fer_preview.csv) 和[图](results/ber_fer_preview.png) 取样 0–4 dB，步长 0.5 dB，每个配置每点最多 200 帧。每个信噪比下各配置用同一帧序列及同一噪声。BER、FER 都按前 324 个信息位计算，伴随式失败另计。图中的空心三角标的是零误帧点的单侧 95% FER 上界，零 BER 点在对数轴上留空。

```powershell
python .\experiments.py vectors .\vectors
python .\experiments.py sweep .\results\ber_fer_preview.csv --frames 200
python .\plot_preview.py .\results\ber_fer_preview.csv .\results\ber_fer_preview.png
```

参考模型需要 NumPy，绘图另需 Matplotlib。仓库中的 [requirements.txt](requirements.txt) 记录了验证使用的 Python 依赖版本。`sweep` 省略 `--frames` 时按每点 200 个误帧或 100 万帧先到者停止。

## RTL 与周期

[qc_ldpc_decoder.sv](rtl/qc_ldpc_decoder.sv) 每个时钟组并行扫描 3 个提升行，每路沿当前校验节点的邻接边先求符号积、最小及次小幅值，再逐边完成就地写回。APP 的 Bank 由提升列索引模 3 决定。27 是 3 的倍数，每个循环移位只对 3 个 Bank 做旋转，三个访问互不冲突。边消息按提升行模 3 分 Bank。首轮把旧消息视为零，复位后重新装入完整 LLR 即可开始下一帧。

`start_valid && start_ready` 锁存 16 位帧号、迭代上限和提前终止开关。`max_iter=0` 在 RTL 中按 1 处理。输入以 `llr_valid && llr_ready` 接收 216 组，每组 3 个有符号 6 位 LLR，最低 6 位为第一路。输出以 `out_valid && out_ready` 接收，最低位对应最早码字索引，前 108 组共 324 位是信息位，之后为校验位。最后一组拉高 `out_last`。开始输出时帧号、伴随式状态、迭代数及周期计数均已稳定。

总周期从帧命令接受后的第一个时钟开始，到最终伴随式检查结束，含 LLR 装载和输入空拍。每轮含 5,184 个读出、计算及检查周期和 2,376 个写回相关周期。该计数截止于输出流开始前。Bank 冲突停顿为零。以下数据取自 [XSim 逐帧日志](results/rtl_sim.log)。

| 测试帧 | 迭代数 | 总周期 | 伴随式 |
| --- | ---: | ---: | --- |
| 无噪声、幅值并列 | 1 | 7,776 | 通过 |
| 符号翻转、零输入和负饱和，另插 6 个输入空拍 | 1 | 7,782 | 通过 |
| 无噪声、关闭提前终止 | 3 | 22,896 | 通过 |
| 全零 LLR | 1 | 7,776 | 通过 |
| 含噪帧，在上限处收敛 | 4 | 30,456 | 通过 |
| 同一含噪帧，限制 1 轮 | 1 | 7,776 | 失败 |

含噪帧的输入硬判决有 73 个码字位错误，4 轮后全部纠正。测试还覆盖译码中途复位、输入空拍和输出背压。按 100 MHz 和总周期折算，1 轮及 4 轮分别约为 4.17 和 1.06 Mbit/s。该折算使用 324 个信息位，范围到最终伴随式检查。

## Vivado 与回放

```powershell
.\run_vivado.ps1 sim
.\run_vivado.ps1 bitstream
```

脚本使用 Vivado 2024.2。若 Vivado 未加入 PATH，可通过 `-VivadoRoot` 指定安装目录，或在当前 PowerShell 会话中设置 `$env:XILINX_VIVADO`。位流供 Nexys A7-100T 使用。加载后会自动回放 6 帧并核对输出，`CPU RESET` 可重新开始。`LED0` 表示结束，`LED1` 表示所有帧匹配，`LED2` 表示存在差异，`LED3` 表示正在运行。自检通过时 LED0 和 LED1 亮。含噪限轮帧的预期结果就是校验失败，自检按该预期比对。

Vivado 2024.2 已生成 [qc_ldpc_selftest.bit](results/qc_ldpc_selftest.bit)。布线后 100 MHz 时序通过，WNS 为 +0.001 ns，WHS 为 +0.057 ns。资源为 598 个 LUT、267 个寄存器、8 个 RAMB18 和 1 个 RAMB36。DRC 有 0 个错误及 6 条 LUT 配对警告。[时序报告](results/timing.rpt) · [资源报告](results/utilization.rpt) · [DRC 报告](results/drc.rpt)

## 实板验证与吞吐量

Nexys A7-100T 已通过 JTAG 加载首版位流，6 个 BRAM 自检向量全部匹配。板上吞吐量计数累计回放 576 帧，三批数据一致。1、3、4 轮的稳态信息吞吐量分别为 3.8457、1.3761、1.0416 Mbit/s。测量按每帧 324 个信息位及板载标称 100 MHz 换算，串口只回传计数。

- [实板自检日志](results/jtag_verify_20261127_133738.log)
- [板上吞吐量 CSV](results/throughput_board_20261127_135607.csv) · [原始串口数据](results/throughput_board_20261127_135607.bin)
- [吞吐量测量与复现](benchmark/README.md) · [测量位流](results/qc_ldpc_benchmark.bit)

UART 装帧、9 路并行及完整样本量扫参属于后续阶段。仓库中的文本日志去除了本机路径、主机名、进程号和板卡序列号，周期计数与验证结果保持原样。
