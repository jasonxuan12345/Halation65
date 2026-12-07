# Batch 2 真机验证（含 Batch 1 遗留待办 M0-B1-01 / 02 / 03）

当前阶段结论（2026-12-04）：按 DR-011，Batch 2 基本摸底完成，可进入 Batch 3。性能/精细标定转后续阶段；以下保留原始操作流程和历史门禁，不作为新的 M0 性能阻塞条件。最新证据见 tests/m0/batch2_2nd_supplement。

前置：Batch 1 功能 Review 已通过（[历史 Review](../../../tests/m0/batch1/m0_batch1_review.json)）。本轮实现 `M0-B1-01/02/03` 的修复与复验，并开发 **PoC 3–4**；待办关闭以真机结果为准。2026-12-03 回传报告显示 quad shuffle 自检失败、REC DualOut GPU 耗时尚未达标，Batch 2 未放行。详细结果见 [M0 真机验证记录](<../../../doc/record/M0/M0真机验证记录.md>)，材料见 [tests/m0/batch2](../../../tests/m0/batch2/)。
1. **`M0-B1-02`（编译器优化对齐）**：Release 构建配置已显式对齐 `-O3` + ThinLTO（`GCC_OPTIMIZATION_LEVEL=3`, `LLVM_LTO=YES_THIN`），并在界面标题栏及 `m0_batch2_report.json` 中记录实测编译标志。`core/color/` 代码零修改。
2. **`M0-B1-01` / `M0-B1-03`（统计窗口隔离与丢帧归属）**：`sweep()` 与 GPU 基准测试均改用 `beginWindow()` / `endWindow()` 显式界定起止时间，仅等待窗口内已提交帧完成，独立记录 `captureWindowSeconds` 与 `drainTailSeconds`，不再把全局 `drain()` 尾段或后续采集帧混入 10 秒统计。
3. **PoC 3（Pass 0 三级微金字塔 + 15 Hz 直方图 + 双域防 NaN）**：640×360 (`rg11b10Float`) → 320×180 (`rg11b10Float`) → 160×90 (`r16Float`)，红晕能量钳位 `<= 32.0h`，每 4 帧在 Pass 0A 内融合 256-bin 直方图，并支持逐帧 `NaN/Inf/Negative` GPU 审计及红色覆盖图层。
4. **PoC 4（Pass 1 空间三频段 + `quad_shuffle_xor` SLC 双输出 + Pass 2 1-Tap 上屏）**：支持 `IDLE 1080p`、`REC DualOut`（直写 `MockEncodeBufferPool` 4K `x420/420v` + `1080p bgr10a2Unorm`）、`REC NoPreview`；支持逐 Pass GPU Stage-Boundary 时间戳采样及 `chromaOffsetScale` / `previewGrainCompGain` 实时标定滑块。

---

## 真机验收步骤

1. **装包**：从 GitHub Actions 下载 `Halation65M0-unsigned.ipa`（确认 `ios-m0-package` 日志已断言 `lut_baker.cpp` 带 `-O3` 与 `-flto=thin`），通过 Sideloadly 安装。打开 App 确认顶部显示 `C++ -O3 · LTO YES_THIN`。
2. **复测 `M0-B1-02` & `M0-B1-01`**：
   - 在后置广角 S / A / B × 24 / 30 / 60 fps 至少测 S/A/B 4K60 及 4K30，点击「10s / 60Hz LUT 热切压测」。
   - 核对 `Bake ms P50` 是否较 Batch 1 的 4.49–5.22 ms 显著下降（目标 `< 1.2 ms`），并核对 `窗内帧 completed/submitted` 与 `窗长 ≈ 10.0s` 是否一致。
3. **PoC 3 强光防 NaN 与直方图验证**：
   - 对准强光源（台灯灯丝 / 阳光反射金属面 / 强高光窗边），将调试视图切到 **「Pass 0C 红晕」** 与 **「NaN 标红」** 观察 5 秒，确认无红块与黑色坏块，保存各一张 PNG。
   - 切回 **「正常取景」**，点击 **「PoC 3：10s 强光 NaN & 直方图校验」**，确认报告中 `nanCount = 0`、`infCount = 0`、`negCount = 0`、`maxHalation <= 32.0`、`totalPixels == 230400`、`readbackMicroseconds` 处于低微秒级。
4. **PoC 4 4K60 双输出 GPU 耗时与画质标定**：
   - 切至后置广角 **S AppleLog · 4K60**，点击 **「PoC 4：10s 纯 GPU 耗时基准 (REC DualOut · 目标 <5.5ms)」**（此时自动关闭诊断核与非正常视图，仅测生产 Pass 0–2），以及 **「PoC 4：10s IDLE 1080p 纯 GPU 基准」**。
   - 切至 **「4K 编码回读」** 视图并切回 `REC DualOut`，对比 `IDLE 1080p` 与 `REC DualOut` 的锐度/颗粒一致性，微调 `previewGrainCompGain`（默认 `1.35`）与 `chromaOffsetScale`（默认 `1.0` 对齐高反差彩色边缘）。
   - 打开「开启逐帧诊断校验」，在 `REC DualOut` 下运行 3 秒观察实时遥测，确认 `编码违例 0/0`（10-bit `x420` 低 6 位全 0 且处于视频量程内）。
5. **导出报告**：点击 **「导出 Batch 2 报告 (m0_batch2_report.json)」**，从「文件 → 我的 iPhone → Halation65 M0 → M0Reports」拷回 `m0_batch2_report.json` 及全部 PNG，放入本地供审核。
