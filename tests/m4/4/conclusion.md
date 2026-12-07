不能直接标为 无条件 PASS，但原来的 45fps 持续掉帧问题确实已经解决；剩下的 2 项 FAIL 指向同一个很窄、很清晰的瞬态问题，是否继续查取决于你是要“严格过门禁”还是“有条件放行”。

一、这份报告的客观事实（已核验 report.json 与录像逐包时间戳）
总体结论：161 项检查中 159 PASS / 2 FAIL（状态 COMPLETED_WITH_FAILURES），两项 FAIL 都是同一个指标超限：
母片最大帧间隔 1：maxGapMS = 50.004ms（门限 limitMS = 25.0ms，即 1.5 / 60s）
母片吞吐与零丢帧 1：因 MediaThroughputGate.passed 内部同样卡 maxGap <= 1.5 / fps，连带判 FAIL。
吞吐瓶颈已经消除：
4K60 录制期间（1469 帧，24.47 秒）：captureDrops = 0、preEncodeDroppedFrames = 0、encoderAdmissionDroppedFrames = 0、noDrawableDrops = 0、gpuErrors = 0；display.json 里的相机来帧间隔 sourceIntervalMS 在整段 4K60 录制期全部稳定在 16.65–16.68ms，encoded == appended == 1466，平均 59.88 fps，末尾 GPU 耗时 11.32ms < 16.67ms。
4K30、4K24 及 10 次启停循环全部 maxGapMS ≈ 33.34ms / 41.68ms，全部 PASS。
仅有的 3 帧丢失精准发生在两个瞬态：
renderAudits[0] 显示唯一损失是 inFlightDrops 增量 3（received 1469 -> rendered 1466）。
用 ffprobe 扫描 recording_427857F8-1C70-41BD-A4C6-DC58311C93E9.mov 的 1466 个视频包 PTS，发现只有两处 > 20ms 缺口：
第 5 帧（t = 0.067s -> 0.117s，间隔 50.000ms）：开录刚进入 nominal（previewDivisor = 1）时连续拒掉 2 帧；
第 1411 帧（t = 23.533s -> 23.567s，间隔 33.334ms）：对应 CSV（m4_buildA_export_FB408CDF-C908-4DBE-BF1D-6A535BCCFFF5.csv）第 138 行 effectivePowerPolicy 将 previewDivisor 从 3 切回 1、serious1Tap 从 true 切回 false 后约 0.18s 处，拒掉 1 帧。
二、为什么会在这两个瞬间触发 inFlightDrops？（代码层面分析）

与之前的 45fps 编码/队列问题不同，这两个点高度集中在 渲染准入信号量与 Pass 2 预览上屏的耦合：

MetalRenderer.swift 的 inFlightSemaphore 并发容量只有 3；
M0ProbeRenderer.swift 在 camera.frames 队列以 timeout: .now() 尝试抢占信号量，抢不到就直接整帧丢弃（连同录制母片一起丢）；
同时，当 previewDivisor == 1 时，M0ProbeRenderer.swift 在串行渲染队列 queue 上同步调用 layer?.nextDrawable()，并且 frameFlow.endFrame()（M0ProbeRenderer.swift）还要等 GPU 完成后再 queue.async 排回 queue 尾部才能释放信号量。

因此，只要开录首帧切换或 divisor 3 -> 1（minimumPresentDuration 从 0.046s 切回 0、4-tap 恢复）时，nextDrawable() / CoreAnimation 合成或 GPU 出现一次 30–50ms 的瞬时背压，3 个在途槽位一满就会直接拒掉相机来帧，直接把录制母片切出 33.3ms / 50ms 空洞。

三、能不能 PASS？还需要继续研究吗？

按工程事实分两种口径建议：

不能直接标 PASS 的原因：

report.json 自动门禁明确是 COMPLETED_WITH_FAILURES，50ms 超出 25ms 红线 1 倍；
从实拍体验讲，在开录第 0.067 秒连丢 2 帧（50ms 卡顿）是可感知的起步微卡顿；
此外，按 M4-Step4-Step6-BuildB.md，实体音量键/Camera Control 按压、真机拾起与实际 critical 等本就还是 PENDING。

是否值得继续查？

不需要再回头大面积排查编码器/缓冲池了（那部分已经验证干净，编码前与迟到丢帧都是 0）；
但很值得花很小一轮把这 3 帧 inFlightDrops 收口掉，因为方向已经非常明确，不需要猜：
核心思路是把预览背压与录制母片解耦：例如当预览 nextDrawable() 或 inFlight 出现拥堵时优先降级为 recNoPreviewWrite（只跳过 Pass 2 上屏，不拒收录制帧），或者排查开录第 5 帧和 divisor 3 -> 1 切换瞬间的 nextDrawable() / queue 阻塞与 endFrame() 释放时机。

结论建议：

如果你现在只是做阶段联调或临时交付记录，可以按 “4K60 吞吐修复有效，有条件保留（遗留开录/切态瞬态 3 帧 inFlightDrops，maxGap = 50ms）” 留档，但不要写成全绿 PASS；
如果目标是 M4 Build B 4K60 门禁全绿过线，建议再针对 inFlightDrops 做这一小步解耦修复后重跑一次 Build B。需要的话我可以直接帮你检查 M0ProbeRenderer 里的信号量与 nextDrawable() 保护逻辑。
