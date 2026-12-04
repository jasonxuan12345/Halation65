# Halation65 iOS 项目节点安排与分模块独立开发路线图

**路线图 v1.2 · 2026-12-04**

阶段边界更新：按 DR-011，M0 以能力/接口/关键正确性及路线可行性摸底为目标；性能数值和精细标定移交正式工程阶段，不在 M0 优化至最终目标。Batch 2 基本摸底完成，Batch 3 开发中、待真机验证。原计划窗口与性能目标保留为后续参考。

先完成 **M1 Step 5** 并冻结 C++ 色彩核心，再通过 Windows 编码、XcodeGen 与 GitHub Actions（Apple Silicon runner）云打包并在主力 iPhone 上完成 **iOS M0**。M0 六项真机验证通过后，开始 **iOS M2 Metal 渲染**。M2 的设计和指导书可以提前评审。

当前色彩核心、Apple Log 输入和 iOS 验证工程已实现，Batch 0–2 已回传真机材料；烘焙及 GPU 性能优化尚待正式工程阶段完成。[Step 5 实测记录](../tests/native_color_unit/step5_seam_results.md) · [iOS 技术架构书](iOS原生_Real-Time_LUT_影像引擎技术架构书.md)

## 一、开发环境与节点顺序

M1 在桌面环境用 CMake、CTest 验证，并在 GitHub Actions Apple Silicon runner 上补跑 ARM64 回归。iOS M0 起采用无 Mac 方案：Windows 编写代码并以 `XcodeGen`（`ios/project.yml`）维护工程，公开仓库通过 GitHub Actions（Apple Silicon runner）云端构建未签名 `.ipa`（严禁证书/凭据入库），Windows 侧用 Sideloadly 签名安装至主力 iPhone 真机（有开发者账号时可走 TestFlight/Ad-Hoc），日志与崩溃排查配合 `pymobiledevice3`（USB 拉取）及 App 内置导出；M2/M3 若遇深度 Metal GPU 调优瓶颈再按需补充本地 Apple Silicon Mac。最低系统目标为 iOS 17。优先在主力真机验证最高可用档、HLG 档和 8-bit 兼容路径。使用 `forceTierBMock` 覆盖 8-bit 软件流程，发布前按支持范围补齐其他设备的真机回归。性能、功耗、镜头和编码能力以真机为准。

| 阶段 | 计划窗口 | 主责模块 | 该阶段交付 |
| --- | --- | --- | --- |
| M1 色彩核心 | Day 1–2 | C++ 色彩核心、`tests/native_color_unit/` | Step 5 收口，补 Apple Log 输入及 Base/Look 解码，打 Tag。 |
| iOS M0 真机验证 | Day 3–5 | `ios/` 最小真机工程 | 6 项验证、实测报告和 M2 标定参数。 |
| iOS M2 Metal 渲染 | Day 6–11 | `Bridge/`、`Camera/`、`Renderer/` | 单摄采集、实时预览和 4K 编码像素缓冲。 |
| iOS M3 正式录制 | Day 12–18 | `Media/` | HEVC 录制、音画同步、文件写入和中断恢复。 |
| iOS M4 相机控制 | Day 19–24 | `Camera/`、`Renderer/` | 高光优先 AE、白平衡、防抖、热控和设备控制。 |
| iOS M5 发布 | Day 25 起 | `UI/`、`LutAssets/`、真机测试 | SwiftUI 取景、LUT 与配方操作、支持机型回归和 V1.0 发布验收。 |

Day 1 从本轮 M1 收口冲刺开始计。时间窗口来自 iOS 方案的有效工作日估算，实际启动日期由上一阶段验收结果确定。[iOS 演进方案 §5.2](Halation65_当前方案路线与iOS平台技术演进方案书.md) · [iOS 工程目录与模块职责](<iOS 工程目录结构与核心模块职责说明文档.md>)

## 二、各阶段任务与验收

### M1 色彩核心冻结

1. 补齐 Apple Log 相机输入的分段逆变换，并保留现有 HLG 和 8-bit 枚举值。用 iOS 架构书中的分段点、18% 中灰及对照向量做回归。
2. 确认 Rec.709 Base/Look LUT 输出统一用 BT.1886 的 2.4 次幂解码。校验混合与肤色保护使用同一定义。确认常规 SDR 与兼容 SDR 的输出传函及 `BakedLut33` 纹理接口。
3. 在 Debug、Release-LTO 和 ASan 下完成回归。Release 测试确认烘焙热路径零动态分配，耗时小于 1.2 ms。按 DR-009 分开验收 FP16 折叠精度和 33³ 网格采样误差。

| 精度项 | 通过条件 |
| --- | --- |
| 烘焙折叠 | 实际 FP16 表与理想 FP64 同网格表都用四面体插值，全测试集最大 ΔE₀₀ < 0.05。 |
| 端到端采样 | 与逐像素 FP64 直算比较，色卡、肤色、灰阶与色域内斜坡平均 ΔE₀₀ < 0.50，最大值 < 1.00。 |
| BT.2020 越界折角 | 全量程斜坡平均 ΔE₀₀ < 0.50，折叠误差最大值 < 0.05，端到端峰值不超过理想网格峰值加 0.05。 |

通过后打 M1 Git Tag。XcodeGen 生成的 iOS 工程与 CMake 引用同一份 C++ 源码。[M1 指导书](<节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md>) · [DR-008、DR-009](DECISIONS.md)

### iOS M0 真机验证

M0 初始化时将已冻结的色彩源码移到 `core/color/`，同步更新 CMake 引用并跑回归。基于 `ios/project.yml`（XcodeGen）生成最小真机自检工程并引用同一份源码，先跑通第 0 步工具链闭环（`XcodeGen` + GitHub Actions 云打未签名 `.ipa` + Windows 侧 Sideloadly 装机，并顺带执行 `core/color/` ARM64 回归），再分 3 个验证包依次落地（包 1：PoC 1–2；包 2：PoC 3–4；包 3：PoC 5–6）。以下测试逐项记录设备、系统、镜头、格式、帧率、温控状态和可复跑的步骤。

| 编号 | 验证事项 | 交给 M2 或 M3 的结果 |
| --- | --- | --- |
| 1 | 枚举物理镜头、4K24/30/60、Apple Log / HLG / 8-bit、防抖、硬编和 Camera Control。 | 设备能力表与 S/A/B 路由。 |
| 2 | 实拍渐变并核对 `x420` 有效位。快速切换 LUT，检查三槽纹理的发布和回收。 | 10-bit 位宽证据与稳定的 LUT 切换。 |
| 3 | 验证三级微金字塔和融合直方图。对强光、路灯和暗部做实拍，测 GPU 与读取时机。 | 红晕及局部统计标定，画面无 NaN 黑块。 |
| 4 | 验证 Pass 1 4K Y/UV 与 1080p 预览双输出。检查色度相位、锐度、颗粒与 SLC 计数。 | 主力档 4K60 双输出总 GPU 耗时 < 5.5 ms，输出相位和颗粒补偿参数。 |
| 5 | 验证 8 秒轻睡眠、45 秒深睡眠、100 次唤醒、HLG 色彩标定、约 30 Hz 热控监看和 EDR 软钳位。 | 监看节奏、无黑闪与无异常吞帧记录、HLG 标定和功耗数据。 |
| 6 | 验证编码池映射、首个可录帧、音画 PTS、MOV 的 `colr` 和 `tkhd`，验证支持设备的 ProRes 路径。 | 可播放样片、文件元数据、编码池属性及 ProRes 路由结论。 |

用无 Mac 内置自检方案配合真机样片和文件元数据完成验收：用 `MTLCommandBuffer.gpuStartTime / gpuEndTime` 统计 Pass 0/1/2 的 P50/P95/P99 耗时并实时浮窗显示；内置预览切图（正常画面、`fract(Y*64)` 10-bit 条纹、Pass 0 微金字塔、NaN 标红层）和屏幕实时标定滑块（`chromaOffsetUV`、`kPreviewGrainCompGain`、LUT 混合）；PoC 5 通过 `ProcessInfo.thermalState`、帧间隔吞帧统计与实测温升/外置功率计核验；PoC 6 将 `m0_report.json` 与实录 `.mov` 导出至“文件”App，拷回 Windows 用 `ffprobe` 校验 `colr`（`1-1-1` / `1-13-1`）与 `tkhd` 原子。ProRes、EDR 和硬件控件按档位验证，记录支持条件及回退路径。6 项完成验收后开始 M2。[iOS 架构书的 M0 验收](iOS原生_Real-Time_LUT_影像引擎技术架构书.md) · [iOS 演进方案 §5.3](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### iOS M2 Metal 渲染

按 M2 指导书的六步推进。

1. 建立共享参数结构、三槽 LUT 和 Core Video 双平面映射。
2. 接入物理单摄 4K 采集与待机睡眠、唤醒。
3. 实现 640 × 360、320 × 180、160 × 90 三级微金字塔。合并 256 桶直方图和 Pass 0A。
4. 实现 Pass 1 空间三频段、4K 编码缓冲与 1080p 预览双输出、`NoPreviewWrite`。
5. 实现 Pass 2 旋转、XPAN 遮罩、EDR 软钳位和预览节奏。
6. 用真机联调，检查图像、帧序、资源生命周期和 GPU 耗时。

主力真机 4K60 双输出的结项门槛为总 GPU 耗时 < 5.0 ms。用 M0 编码验证程序检查 4K 缓冲、PTS 与样片。回归 Apple Log、HLG 和调试兼容档，验证录制切换、热控切换、强光和反复唤醒。M2 交付 GPU 写好的缓冲。正式编码、音频和文件状态归 M3。[iOS M2 开发指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

### iOS M3 编码与防丢片

- 用 `VTCompressionSession` 预热和预分配缓冲。在 M2 渲染输出上接入正式编码。常用档为 10-bit SDR HEVC Main10，兼容档为 8-bit SDR，ProRes 按真机能力接入。
- 用首个可用关键帧建立 MOV 时间轴。音频共享采集时钟，通过同源采集、软膝限幅和样本裁切与视频对齐。核对 `colr`、`tkhd` 和像素传函。
- 验证 20 分钟录制的音画漂移绝对值 < 2 ms。模拟外麦断开、切后台和容量不足。确认文件能结束写入并播放，记录帧丢失和中断原因。

### iOS M4 曝光、白平衡和热控

- 用 Pass 0A 的高光分位数驱动录前 AE，开录冻结曝光、白平衡与方向。照度门控分别测试室内暖灯和夕阳。
- 在支持设备上验证 `.standard` 防抖和解锐参数响应。暗角中心固定在画幅中心。
- 用热状态减少监看开销。`.fair` 下仍逐帧处理母片，`.critical` 时完成封装后停录。验证三脚架暗场的唤醒和触控，记录整机功耗变化。
- 接入系统与硬件均支持的 Camera Control。验证它与屏幕控件使用相同录制状态。

### iOS M5 SwiftUI 取景与发布

- 集成双 LUT 滚轮、三频段调节、白平衡盘、XPAN 取景和录制状态。验证 `.cube` 导入、配方保存与重新打开。
- 将音频电平等高频状态限制在对应 SwiftUI 叶子组件。在开发态通过根视图重绘计数/日志（有 Mac 时配合 Instruments）检查稳态录制时根视图刷新次数。
- 按发布支持范围回归采集档、录制档、方向、功耗、持续录制和异常停录。核验 QuickTime、达芬奇和目标社交播放环境中的成片。

## 三、首发之后

| 版本 | 演进范围 | 通过条件 |
| --- | --- | --- |
| V1.1 | 支持设备上的 ISO 21496-1 Gain Map 抓拍与封面、配方分享、监看辅助。 | 系统相册和目标播放器显示符合预期。配方导入能重建同一配置。 |
| V2.0 | 10-bit HDR 成片、纯 Log 母片与辅助 LUT 监看。 | 输出和监看独立验证传函、色域、标签、时间戳和播放。 |

## 四、模块交接时核对

- **色彩核心交给渲染**。冻结输入坐标、采集档、输出传函和 33³ 纹理布局。核对 GPU 四面体与 C++ 参考结果。
- **渲染交给录制**。以 GPU 完成为交接点。固定像素格式、量程、色度位置、帧序和采集 PTS。编码方向由视频轨元数据表达。
- **系统状态交给界面**。界面接收低频状态和遥测。每帧画面由 Metal 图层显示。录制完成由写入方确认。
