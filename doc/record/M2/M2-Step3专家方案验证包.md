# M2 Step 3 专家方案验证包

> 当前状态更新（2026-12-05）：Step3已按用户决定条件放行，生产改为唯一 `coop_gather_1bank`。本文旧入口/候选/IPA是历史记录；当前包与入口见 [Step4开发与真机验证](<M2-Step4开发与真机验证.md>)，最终Trace挂账见 [条件放行记录](<M2-Step3条件放行记录.md>)。

日期：2026-12-05。本包用于一次安装集中验证专家第二轮建议。修复版真机流程已完整回传、90/90 正确性通过，性能仍未整体验收；详见 [修复版真机复核与后续问题](<M2-Step3专家方案真机复核与后续问题.md>)。原有报告及 SHA-256 保留，候选未自动推广。

**当前使用修复版 `a308489`：[下载 #35 IPA](https://github.com/jasonxuan12345/Halation65/actions/runs/47494508092/artifacts/15921394562)。旧版 `97b3715` 已确认存在稳态流收尾闪退。**

## 五个对照与生产路线

诊断顺序固定为：

1. `orig_873`：从 `873bdf6` 取回原样 `pass0APyramidAndHist`，只重命名入口为 `pass0APyramidAndHistOrig873`；双层循环、外层有效 gid 判断、原整数分箱保留。
2. `cooperative`：保留 `9c751f9` 的共用 helper 和 `kHistogramStrategy=3`，作为与第二轮结果连接的锚点。
3. `coop_gather_1bank`：3×3 次 2×2 gather 覆盖 96×96 原图块；无除法定点分箱、局部带权预合并、SIMD 带权合并；局部桶 1024B。
4. `coop_gather_4bank`：相同读取/分箱/归约，按 SIMD-group 分四份桶，4096B；不硬编码 SIMD 宽度。
5. `split_concurrent_hist`：A_plain 与相同的 1-bank HistOnly 在同一个 concurrent Compute Encoder 派发，B/C 保留各自 Encoder。依赖已有直接绑定、tracked 资源的访问排序；GPU command 成功完成后才读回。

日常相机 `PyramidPipeline` 默认仍为 `baseline`（上一包原生产路径）。它保留在枚举中，但不混入五策略正确性矩阵；不会因替换枚举意外改用 orig 或 gather。保留原有六组顶层摘要时显式写出 `anchorStrategy=orig_873`。

## 本次自动采集内容

- **90 项正确性**：五策略 × S/A/B × 六种既有输入，保留全部 bins、独立 CPU CDF、三级有效分量审计、光学常量参考、输出 SHA-256、plain 哨兵和新鲜性检查。候选散列与 orig_873 对照。
- **54 组交错基准**：三档 × 白场/斜坡/噪声 × 六任务（一个共同 plain、五个 hist）。每组 12 次预热和 120 次正式样本，保留全部样本。
- **6 组基线配对**：每档白场把 orig_873 与 legacy baseline 同包轮换测量，各 12+120 次。两者使用同一编码器创建方式和采样安排，用于增强重构退化的归因；不会把跨包差值当成单一改动收益。
- **36 组并发控制**：三档 × 三输入 × 四任务（plain、HistOnly 独立、相同 split kernels 的串行派发、并发派发），各 12+120 次。串行/并发控制只改变 dispatchType；HistOnly 的耗时单独标注，不可当成完整 Pass0 达标证据。总时间的改善仅支持并发收益，不能单凭加减法证明硬件时间线确实重叠。
- **45 组 3:1 稳态流**：五策略 × 三档 × 三输入。每组独立三纹理输入环、容量 3 的在途队列；16 帧预热后连续测 480 帧（360 plain、120 hist），不逐帧 waitUntilCompleted。它是无帧率限制的合成吞吐稳态，不等同于真实 60fps ISP 节拍，也不保证消除全部热缓存影响。
- **54 组阶段诊断**：每组另测 24 次，8 槽记录清零、A阶段、B、C。split 的 A阶段明确叫 `APlusHist`，代表两个 dispatch 所在 Encoder 的联合区间，不能声称得到各自 kernel 时间。原始 ticks、CPU/GPU 成对时钟和阶段间隙保留。
- **PSO 与能力属性**：五策略及 legacy baseline 的 plain/hist `threadExecutionWidth`、`maxTotalThreadsPerThreadgroup`、`staticThreadgroupMemoryLength`；设备实际返回的 stage/dispatch boundary 支持情况。它们是资源/能力信息，不等同于实测 occupancy、寄存器数或 spill。

全部正式时间合计 33,120 个 GPU 样本：6480 个主基准、720 个基线配对、4320 个并发控制、21600 个稳态流正式帧。另保留阶段采样及稳态预热帧供复核。

## 安全与统计口径修正

稳态流使用明确的空闲槽租约，不用 `frame%3` 配合全局信号量猜测槽位可用性；同一租约绑定输入对象和直方图槽。回调记录结果并释放真实槽位，最后才归还容量许可。共享 Swift 数组以锁保护；失败帧及无效时间戳保留，不删样本。全部在途命令排空后才释放资源。

每个稳态流在排空后核对最后一份有效直方图的完整 bins。正式回调不做每帧 CPU 纹理审计；因此该部分不宣称全部稳态帧都已逐像素检查 NaN/Inf。90 项完整正确性在独立阶段执行。

严格判定仍为有效样本数完整、所有时间正数有限且 `<0.45ms`。检查函数支持显式 expectedSamples，稳态 plain 要求 360，hist 要求 120；避免沿用写死 120 导致误判。

每组并列导出 strictMaxPassed，以及 mean/P50/P95 <0.45、P95 <0.50、P99 <0.65 的单项标志。这些新标志提供比较信息，不替换原严格门禁，也不表示项目已经批准新的验收口径。

`schemaVersion=3`。顶层 `synthetic.cases/benchmarks` 为 orig_873 的 15 项/六组；`synthetic.anchorStrategy` 说明锚点。由于生产路线仍是 legacy baseline，顶层 `acceptanceEvaluated=false`、`passed=false`，避免用 orig 的合成成绩替另一条生产路线验收。请以分策略证据和采集完整性分析诊断结果。

阶段诊断中 split 可能存在合法的 Encoder 区间重叠，因此按各自起止对检查，不强制不同 Encoder 全局串行时间序；间隙和 `commandMinusStages` 可为负，保留原值和语义。普通策略继续检查单调顺序。任何无效采样仍标记错误，不构造缺失 ticks。

## 本地与 CI 检查

本地已穷举核对 1024+256 个码值的定点分箱；检查 625 种小字母表 2×2 组合的带权预合并；检查完整 96 行及底部 48 行 tile 的像素覆盖无重漏。

新增源文本冻结检查，固定 orig_873（仅入口更名）以及原 cooperative helper、光学统计、旧分箱、plain kernel 的五个源码摘要，在 CI 中防止锚点无意漂移。CPU 回归新增定点分箱、360 样本门禁、乱序完成租约、重复回调及错误时间戳 JSON 检查。

测试提交 **`97b3715956266ec5876f3875b3d1915b21064c5f`**，分支 `codex/ios-m2-step3`，[Actions #34](https://github.com/jasonxuan12345/Halation65/actions/runs/47490802712) 双绿：iOS arm64 Release 零告警编译与 IPA 打包成功；Step3 CPU **1570/1570**、源码锚点 **5/5**、Step2 **37/37**、三槽/ABI **2/2**、M1 ARM64 **9/9**、MOV **4/4** 通过。CI 编译不能代替 A19 Pro 上的 gather 全桶正确性和性能实测。

[历史 #34 未签名 IPA（已确认闪退，不再用于本轮测试）](https://github.com/jasonxuan12345/Halation65/actions/runs/47490802712/artifacts/15920905033)，Git 为 `97b3715`。Artifact 外层 ZIP 为 752,711 字节，SHA-256 `652e11687256c70e8515cb7e5e87420ba31096ddfd1f3c53126a35217a171830`（不是内部 IPA 的摘要）。这轮 CI 编译通过没有覆盖实际 stream 的信号量释放路径。

## 稳态流闪退修复（2026-12-05）

用户 iOS 崩溃日志显示 `EXC_BREAKPOINT / SIGTRAP`，libdispatch 明确报告 `Semaphore object deallocated while in use (current value < original value)`，栈位于 `M2Step3Validation.stream` 的信号量释放。技术摘录见 [step3_crash_review.json](<../../../tests/m2/step3_crash_review.json>)；未收录设备标识、签名团队或私有容器路径。

原因是我在新增稳态流收尾时，等待并取走初始为 3 的全部许可后直接退出方法，信号量最终值成为 0。即使 GPU 回调已完成，Darwin libdispatch 仍禁止在当前值小于初始值时销毁该对象，因此主动触发 trap。日志支持这个具体释放错误，不支持把失败归因于 gather 或 PSO 初始化，也不证明先前全部正确性用例通过。

修复提交 `a3084891d29058946575de1b7ad5382e5ab9b7c1` 使用共用 drain helper：先等待全部 3 个许可归还，再恢复 3 个许可后才释放。未修改 GPU kernel、五个源码锚点或性能阈值。新增回归覆盖 0–3 个待完成任务、恢复许可数量、无额外 signal 和安全作用域退出；另在 macOS 子进程单独执行旧错误路径，检查它确实命中原生 trap。

补充 `M0Reports/m2_step3_progress.json`，在计时窗口之外原子写入当前阶段及 Git。成功时状态为 COMPLETED，正常捕获的错误为 FAILED；异常退出时保留最后 RUNNING 阶段。它不是数值/性能通过报告，不替代 `m2_step3_report.json`。

修复版 [Actions #35](https://github.com/jasonxuan12345/Halation65/actions/runs/47494508092) 双绿：Apple Silicon 上成功在子进程复现旧代码的原生 trap；实际 drain helper 的平衡回归通过，Step3 **1586/1586**、源码锚点 **5/5**、Step2 **37/37**、三槽/ABI **2/2**、M1 ARM64 **9/9**、MOV **4/4** 通过；iOS arm64 Release 零告警编译/打包成功。A19 Pro 本轮已完整跑完，45/45 稳态流无 GPU/租约错误，收尾闪退未复现；正确性与性能分开复核，不把完整跑完等同于性能验收。

[下载修复版未签名 IPA](https://github.com/jasonxuan12345/Halation65/actions/runs/47494508092/artifacts/15921394562)，安装后核对顶部 Git **`a308489`**。Artifact 外层 ZIP 为 756,832 字节，SHA-256 `4b8d091de071fe6c6f7dd1e599ca9b1c53f8982f3442c7c0d36bc36b8bbda02e`。后续文档同步不改变该测试二进制。

## 真机操作：一次点击

1. 备份现有两轮 `m2_step3_report.json`。安装本轮 IPA，核对交付时提供的 Git。
2. 冷却至 Thermal nominal，关闭 iOS 低电量模式，保持 App 前台。选已有可用的 Back Camera · back / 60fps / S AppleLog / forceTierBMock 关闭，应用配置；关闭自动睡眠。
3. 点击原来的 **“Step 3：一键全套性能定位”一次**。程序自动暂停相机并运行上述全部对照，不需要手动切换三档、候选或输入。此次比上一包多了稳态流，请等“全套定位已导出”且取景恢复，不在中途切后台或启动其他测试。
4. 从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”取出 **`m2_step3_report.json`** 和 **`m2_step3_progress.json`**，保存到新目录 **`D:\Dev_App\Halation65\tests\m2\step3_expert_validation\`**。若仍异常退出，只剩进度文件也原样交回。核对文件 gitCommit，避免将旧报告当作本轮；勿反复运行覆盖证据。
5. 本轮不要求重跑 Step1/2 或旧亮场入口。胜出候选确定后，再安排性能轮与数值轮分开的实采回归；System Trace / GPU Capture 的证据缺口继续明确保留。

主要 JSON 入口：`synthetic.diagnostics.cases`、`benchmarks`、`anchorComparisons`、`concurrencyControls`、`streams`、`stageProfiles`、`pipelines`、`counterSamplingSupport`。`collectionComplete` 只表示计划采集完整且阶段数据有效，不等于性能通过。
