# M2 Step 3 专家方案验证包

日期：2026-12-05。本包用于一次安装集中验证专家第二轮建议。真机结果尚待回传，不自动推广候选；原有两轮报告及 SHA-256 保留。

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

[下载本轮未签名 IPA](https://github.com/jasonxuan12345/Halation65/actions/runs/47490802712/artifacts/15920905033)，解压后用 Sideloadly 签名安装，App 顶部 Git 应为 **`97b3715`**。Artifact 外层 ZIP 为 752,711 字节，SHA-256 `652e11687256c70e8515cb7e5e87420ba31096ddfd1f3c53126a35217a171830`（不是内部 IPA 的摘要）。后续记录同步不改变该二进制。

## 真机操作：一次点击

1. 备份现有两轮 `m2_step3_report.json`。安装本轮 IPA，核对交付时提供的 Git。
2. 冷却至 Thermal nominal，关闭 iOS 低电量模式，保持 App 前台。选已有可用的 Back Camera · back / 60fps / S AppleLog / forceTierBMock 关闭，应用配置；关闭自动睡眠。
3. 点击原来的 **“Step 3：一键全套性能定位”一次**。程序自动暂停相机并运行上述全部对照，不需要手动切换三档、候选或输入。此次比上一包多了稳态流，请等“全套定位已导出”且取景恢复，不在中途切后台或启动其他测试。
4. 从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”取出 **`m2_step3_report.json`**，保存到新目录 **`D:\Dev_App\Halation65\tests\m2\step3_expert_validation\`**。失败或采集不完整也原样交回，勿反复覆盖。
5. 本轮不要求重跑 Step1/2 或旧亮场入口。胜出候选确定后，再安排性能轮与数值轮分开的实采回归；System Trace / GPU Capture 的证据缺口继续明确保留。

主要 JSON 入口：`synthetic.diagnostics.cases`、`benchmarks`、`anchorComparisons`、`concurrencyControls`、`streams`、`stageProfiles`、`pipelines`、`counterSamplingSupport`。`collectionComplete` 只表示计划采集完整且阶段数据有效，不等于性能通过。
