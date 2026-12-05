# M2 Step 3 整包性能定位

目的：一次安装、一次点击，把当前疑点需要的对照数据集中在 `m2_step3_report.json`。这是诊断包，不自动把候选实现用于日常相机渲染，也不因诊断跑完而宣称 Step 3 性能通过。

## 包内对照

五种 Shader 特化版本共用相同光学公式、三级纹理和完整 4K 统计范围：

- `baseline`：逐像素线程组原子加法，作为本包重编译的基线。
- `runLength`：每线程扫描原来的 6×6 区域，连续相同 bin 先合并计数再做原子加法。检查纯白热点收益及噪声回退成本。
- `bankedRunLength4`：在 runLength 基础上使用四份局部直方图，每 64 个线程一份，最后归并。与 runLength 比较副本收益及额外共享内存成本。
- `cooperative`：同一线程组协作扫描 96×96 原图块，使一轮读取连续；保持逐像素原子加法。与 baseline 比较访问布局影响。
- `cooperativeRunLength`：协作读取再叠加连续 bin 合并。与 cooperative 比较合并收益。

所有版本统计全部 8,294,400 像素；不减少直方图频率，不放宽 P99 或耗时阈值。baseline 循环随共用实现重编译，不保证与旧 IPA 的机器码完全相同。

自动执行 S/A/B 三档 × 五版本 × 六种输入（超黑、超白、18% 灰、合法斜坡、稀疏高光、确定性噪声），共 **90 项正确性检查**。每项保存完整 GPU/CPU 256-bin 数组、P99 误差、数值审计及三级输出 SHA-256；候选输出必须与同输入 baseline 逐字节一致。行末填充不参与散列。

白场、斜坡、噪声各运行三档，每组包括一个 plain 控制和五种直方图实现，共 **54 组性能测试**。每组 12 轮预热、120 次不带 counter 的正式采样，合计 6,480 个正式样本；六种任务按每轮轮换起点交错执行，减少固定次序影响。报告保存每次耗时、执行安排、组前后热状态及全套前后热状态和低电量模式。分组前后状态不能证明中间从未发生热状态变化。

每组另采 **24 次**带阶段 counter 的诊断，记录清零、A/B/C、阶段间隙、Command Buffer 总时间、原始 ticks 及校准基线。使用 Metal `sampleTimestamps()` 成对 CPU/GPU 时钟，CPU 单位为纳秒；转换方法见 [Apple 文档](https://developer.apple.com/documentation/metal/converting-gpu-timestamps-into-cpu-time)。不复用旧 live 比例。阶段诊断包含 counter 自身开销，不能与无 counter 正式样本混用或用于门禁；`commandMinusStages` 包含间隙、外围及采样等成本，不能直接等同于调度开销。若 counter 不支持或校准/样本无效，保留明确状态及已有原始数据，不伪造耗时。

这些对照能帮助区分原子热点、访问布局、数学计算和执行间隙；不能仅凭总时间直接证明物理带宽饱和、寄存器瓶颈或 GPU 调频。细节仍可能需要 System Trace/Shader Profiler，但不必为上述对照逐个更换 IPA。

## 本轮真机操作

1. 安装本轮 Actions 的 IPA，核对顶部 Git 与交付的提交一致。先将旧 `m2_step3_report.json` 备份到原来的 `tests/m2/step3`，避免覆盖。
2. 手机冷却到顶部 `Thermal nominal`，关闭 iOS 低电量模式；测试期间保持前台，不录屏、不运行其他测试。
3. 在 App 选择已有可用配置：物理 **Back Camera · back**、**60 fps**、**S AppleLog**、**forceTierBMock 关闭**，点击“应用采集配置”，等取景恢复。关闭自动睡眠，热策略保持系统实测。其余光学设置无需为合成测试调整。
4. 点击 **“Step 3：一键全套性能定位”一次**。相机暂停，程序自动切换全部 S/A/B 合成输入和候选实现；不需要手动切档、不需要对准特定场景。保持前台，直到显示“全套定位已导出”且取景恢复。运行时长尚待真机实测，请等状态完成。
5. 本轮定位不要求重跑“10 秒亮场金字塔诊断”，也不要求重跑 Step 1/2。现有 S/B 亮场证据保留；候选进入实际相机路线后仍需对应亮场回归。
6. 从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”拷出 **`m2_step3_report.json`**，保存到 Windows 新目录 **`D:\Dev_App\Halation65\tests\m2\step3_diagnostics\`**。同样把 `FAILED`、正确性 false 或采集完整 false 的报告原样交回，不反复运行覆盖失败数据。

## 如何读结果

- `schemaVersion=2`。
- `synthetic.diagnostics.cases` 应为 90 项，检查 `correctnessPassed`、完整 bins 和输出散列。
- `synthetic.diagnostics.benchmarks` 应为 54 组，每组 `rawGpuMS` 120 项；`passed` 严格要求全部正数、有限且 `<0.45ms`。
- `synthetic.diagnostics.stageProfiles` 应为 54 组，每组 24 次；`status=OK` 才可使用其阶段归因，`collectionComplete` 表示计划采集完整且阶段诊断有效，不表示性能通过。
- 顶层 `synthetic.cases`/`benchmarks` 仍保留 baseline 原有 15 项/六组口径；总 `passed` 仍要求 baseline 正确性、六组白场性能和 live 审计，不能用候选结果替代。仅跑本轮定位时，总 `passed=false` 可能来自尚无本轮 live 记录或 baseline 性能失败，分析应看明细。
- 自动睡眠在测试入口关闭。合成结果写盘后恢复相机，保留原来的手动亮场入口。未自动推广任何候选，也不自动开始下一步开发。

## 编译与检查

测试提交 **`9c751f966970f1b3f99987f479346cdea0a1064c`**，分支 `codex/ios-m2-step3`。[Actions #33](https://github.com/jasonxuan12345/Halation65/actions/runs/47486167787) 两个 Job 均成功：iOS arm64 Release 零告警编译并完成 IPA 打包；Step 3 **281/281**（包含严格样本门禁和时钟校准边界）、Step 2 **37/37**、三槽/ABI **2/2**、M1 ARM64 **9/9** 及 MOV 元数据检查 **4/4** 通过。原有 M1 虚拟机吞吐豁免未扩展至本步。首轮 #32 的可选 counter 读回类型错误已修复，以 #33 产物为准。

[下载这一份未签名 IPA](https://github.com/jasonxuan12345/Halation65/actions/runs/47486167787/artifacts/15918641836)，解压后用 Sideloadly 签名安装，顶部 Git 核对 **`9c751f9`**。GitHub Artifact 压缩包大小 707,838 字节，SHA-256 `9ca7d29b4223b70fefa3e05527b3f66cc4d954542c719a893c50beca7c127f11`（这是 Artifact 外层包摘要，不是内部 IPA 的摘要）。后续文档同步不改变该测试二进制。

真机 90 项 GPU 正确性、54 组性能和阶段采集完整性尚待回传；CI 编译成功不代表这些实测已经通过。旧报告原始摘要仍为 `49c42a1e5df4f4d3702e5fd25cbdf0d6372170d7611f686cc6ed9170981cddf7`。
