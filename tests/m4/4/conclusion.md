# M4 Build B 第四轮结论与后续修复口径

一、第四轮真机客观事实（已核验 report.json 与录像逐包时间戳，受测提交 `8c7230f`）

总体结论：161 项检查中 159 PASS / 2 FAIL（状态 COMPLETED_WITH_FAILURES）。两项 FAIL 都是同一指标：母片最大帧间隔 1 为 maxGapMS = 50.004ms（门限 25.0ms），吞吐门禁因同一 maxGap 连带 FAIL。

吞吐瓶颈已消除：4K60 录制期间 captureDrops / preEncodeDroppedFrames / encoderAdmissionDroppedFrames / noDrawableDrops / gpuErrors 均为 0，平均约 59.88fps。仅 3 帧丢失，全部是 inFlightDrops：开录进入 nominal 时连续拒 2 帧（50ms），previewDivisor 3→1 后再拒 1 帧（33.334ms）。4K30/4K24 及启停循环通过。

二、根因（代码层面，第四轮之后确认）

MetalRenderer 三票门控与 Pass 2 `nextDrawable()` 共用串行渲染队列：相机回调以 timeout:.now() 抢不到票就连母片一起丢；GPU 完成还要 hop 回该队列才归还票。开录与 divisor 切回全帧率预览时 30–50ms 预览背压即可填满三票。

三、后续代码修复（2026-12-07 合入 main，不是第四轮真机包）

录制母片与预览背压解耦：录制期不因预览门控立即拒收相机帧；drawable 不可用、在途压力或 divisor 3→1 时该帧降级为 recNoPreviewWrite；GPU 完成在串行 hop 前归还槽位。Build B 契约与宿主逻辑回归覆盖“录制期预览背压 / 切 divisor 时母片零 inFlightDrops”。

四、通过口径

- **已通过**：解耦修复的代码，以及本地/CI 可执行的契约校验与逻辑回归。
- **未闭环**：修复后的真机 Build B、实体按键/拿起/触觉/屏幕观感。第四轮 `tests/m4/4/` 仍是旧缺口证据，不在此补写新的真机日志或时间戳。

M4 按“代码与自动化通过，真机复验待补”记通过；不要把第四轮报告改写成全绿 PASS。
