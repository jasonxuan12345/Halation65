# 节点 M0 开发指导书：iOS 无 Mac 云打包与六项真机验证探针

> **文档状态**：v1.0 · 2026-12-03（可执行开发基线，适配无本地 Mac 研发链路）  
> **对齐基线**：[项目路线图 v1.1](<../Halation65 iOS 项目节点安排与分模块独立开发路线图.md>) · [iOS 技术架构书](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>) · [iOS 演进方案 §5.3](<../Halation65_当前方案路线与iOS平台技术演进方案书.md>) · [iOS 工程目录结构](<../iOS 工程目录结构与核心模块职责说明文档.md>) · [M2 开发指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)
> **目标真机与系统**：iPhone 17 Pro Max（iOS 27），最低部署目标 iOS 17.0

---

## 零、项目背景与硬性约束（开发前必读）

1. **必读基准文档与契约**（严禁脱离已有设计另起炉灶）：
   - [AGENTS.md](<../../AGENTS.md>)（严禁过度防御性代码、保持最小改动、Fail Fast）
   - [Halation65 iOS 项目节点安排与分模块独立开发路线图.md](<../Halation65 iOS 项目节点安排与分模块独立开发路线图.md>)（v1.1，已切换为无 Mac 方案）
   - [iOS 工程目录结构与核心模块职责说明文档.md](<../iOS 工程目录结构与核心模块职责说明文档.md>)
   - [Halation65_当前方案路线与iOS平台技术演进方案书.md](<../Halation65_当前方案路线与iOS平台技术演进方案书.md>)（重点对齐 §5.3 PoC 1–6 与 ADR-iOS-01 ~ ADR-iOS-09）
   - [节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)（重点对齐 `CommonUniforms.h` 与模块依赖拓扑）
   - [lut_types.h](<../../core/color/lut_types.h>)、[lut_baker.h](<../../core/color/lut_baker.h>)
2. **无 Mac 云打包与 Public 仓库安全红线**：
   - 无本地 Mac，工程完全由 `XcodeGen`（`ios/project.yml`）自动生成 `.xcodeproj`，**禁止提交含个人签名/本地路径的手工工程配置**。
   - 仓库为 **public 公开仓库**：GitHub Actions 仅构建**未签名 `.ipa`**（`CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""`），**严禁将任何证书、`.p12`、Provisioning Profile 或 Apple ID 凭据写入仓库或日志**。
   - 真机侧通过 Windows 端 Sideloadly 重签安装（如有开发者账号则走 TestFlight/Ad-Hoc），日志与崩溃排查配合 `pymobiledevice3`（USB 拉取）及 App 内置导出。
3. **代码目录与修改边界**：
   - **`core/color/` 只读原则**：禁止改动 `core/color/` 算法逻辑（若仅因 Apple Clang / ARM64 编译报错必须修改，须保持最小改动并单独说明原因）。
   - **正式底层模块目录**：可复用于 M2/M3 的模块直接落位于 `ios/Bridge/`、`ios/Camera/`、`ios/Renderer/`、`ios/Media/`。
   - **M0 隔离目录**：仅用于 M0 验收的探针 UI、压测控制器、屏幕 HUD 与报告导出统一隔离在 `ios/App/M0Harness/`，禁止将测试/UI 逻辑污染到底层渲染、桥接与采集模块中。
4. **分批推进铁律**：
   - 按 **Batch 0 → Batch 1 → Batch 2 → Batch 3** 顺序分批执行。
   - **每次仅实现当前指定 Batch**：确认 GitHub Actions 全绿并产出 `.ipa` Artifact 后即停止，等待真机实测结果与 Review 放行结论，再进入下一 Batch。

---

## 一、Batch 0：工具链闭环 + M1 ARM64 回归（先跑通装机）

**目标**：验证 `XcodeGen + GitHub Actions + Sideloadly` 装机全链路，并顺手补跑 `core/color/` 在 Apple Silicon ARM64 上的 CTest 回归与性能数据。

### 1.1 任务清单

1. **新建 `ios/project.yml`（XcodeGen 配置）**：
   - Target `Halation65M0`：iOS Application，架构 `arm64`，Deployment Target `17.0`，C++17，配置 Objective-C++ 桥接头文件。
   - 直接编译链接 `core/color/*.cpp`（排除 `CMakeLists.txt`）。
   - `Info.plist` 必备键：`NSCameraUsageDescription`、`NSMicrophoneUsageDescription`、`UIFileSharingEnabled = YES`、`LSSupportsOpeningDocumentsInPlace = YES`（保证 `Documents/M0Reports/` 下的 JSON 报告、截图与 MOV 样片可在 iPhone「文件」App 直接查看并拷回 Windows）。
2. **新建最小真机空壳（`ios/App/M0Harness/`）**：
   - 启动后请求相机权限并显示后置广角实时预览画面；
   - 屏幕顶部显示设备型号、iOS 系统版本、构建 Git Commit Hash；
   - 提供「导出自检测试文件」按钮，向 `Documents/M0Reports/m0_batch0_smoke.json` 写入设备名、iOS 版本、Metal Device 名称与 GPU Family 信息。
3. **新建 `.github/workflows/ios-m0-build.yml`**：
   - 使用 Apple Silicon macOS runner（优先 `macos-latest` 或搭载最新 Xcode 的 Apple Silicon 镜像），开头打印 `xcodebuild -version` 与 `uname -m`。
   - **Job 1（M1 ARM64 回归）**：使用 CMake 编译 `tests/native_color_unit/`（Release + LTO），运行全部 CTest 用例并打印 `test_baker_perf` 的 ARM64 实测耗时，将完整测试日志上传为 Artifact `m1-arm64-ctest-log`。
   - **Job 2（iOS M0 无签名打包）**：`brew install xcodegen` → `xcodegen generate --spec ios/project.yml` → `xcodebuild -scheme Halation65M0 -sdk iphoneos -configuration Release ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build` → 打包 `Payload/Halation65M0.app` 压缩为 `Halation65M0-unsigned.ipa` 并上传 Artifact。

### 1.2 完成标准

- GitHub Actions 两个 Job 全绿，成功产出 `m1-arm64-ctest-log` 与 `Halation65M0-unsigned.ipa`。

---

## 二、Batch 1：PoC 1（硬件底牌探测）+ PoC 2（`x420` 10-bit 验身与 3 槽 LUT 无锁热切）

**前置条件**：Batch 0 真机装机通过且 `m1-arm64-ctest-log` / `m0_batch0_smoke.json` Review 通过。

### 2.1 任务清单

1. **硬件底牌探测（`ios/Camera/CapabilityProbe.swift` & `DeviceTierPolicy.swift`，PoC 1）**：
   - 严格枚举**物理定焦单摄**（`.builtInWideAngleCamera` / `.builtInUltraWideCamera` / `.builtInTelephotoCamera`），确保零虚拟多摄混入。
   - 逐镜头探测 4K24 / 4K30 / 4K60 下的 `appleLog` / `HLG_BT2020` / `sRGB` 格式支持、`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`（`x420`）与 `420v` 支持情况、`.standard` 防抖兼容性、ProRes 422 LT / 422 硬编支持、EDR 最大 headroom、Camera Control 可用性；输出 Tier S / A / B 路由策略与 `forceTierBMock` 软开关。
2. **C++ 桥接、3 槽 LUT 环与零拷贝绑定（PoC 2）**：
   - `ios/Bridge/LutEngineBridge.h` / `LutEngineBridge.mm`：封装 `lut_engine::color::LutBaker33::Bake` 与原子槽位切换，零多余内存拷贝。
   - `ios/Bridge/MetalPipelineBridge.h` / `MetalPipelineBridge.mm`：用 `CVMetalTextureCache` 完成 `x420` / `420v` 双平面零拷贝映射，并记录 `CVPixelBufferGetIOSurface` 硬件属性审计结果。
   - `ios/Renderer/LutTextureRing.swift`：管理 3 张独立 `33x33x33 rgba16Float` `MTLTexture(type3D)` 环形槽（`BakedLut33` 有效载荷 `287,496` Bytes，`bytesPerRow = 264`，`bytesPerImage = 8712`），配合 `DispatchSemaphore(3)` 实现无锁热切。
3. **M0 界面与导出（`ios/App/M0Harness/`）**：
   - 支持手动切换底片档位（Tier S AppleLog / Tier A HLG / Tier B Mock 8-bit）；
   - 预览模式切换：`正常 LUT 渲染` / `10-bit 验身条纹 fract(Y_full * 64.0)`；
   - 提供「LUT 高频滑块 + 自动 10 秒 60Hz 扫频热切压测」按钮（统计烘焙耗时 P50/P95/max、槽位竞争等待次数、丢帧数、撕裂/报错计数）；
   - 「导出 Batch 1 报告」保存 `Documents/M0Reports/m0_batch1_report.json`（完整设备能力表、选定格式色彩附件、LUT 烘焙与热切压测统计）及一键保存当前 `fract(Y*64)` 验身截图 PNG。

### 2.2 完成标准

- GitHub Actions 编译打包全绿，0 Error 0 Warning。

---

## 三、Batch 2：PoC 3（微金字塔 + 直方图 + 防 NaN）+ PoC 4（Pass 1 SLC 双输出 + 相位/颗粒标定）

**前置条件**：Batch 1 真机报告与 10-bit 条纹截图 Review 通过。

### 3.1 任务清单

1. **跨语言共享契约（`ios/Renderer/Shaders/CommonUniforms.h`）**：
   - 严格对齐 [M2 开发指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>) 中的 16 字节对齐 `FrameUniforms` 与 `FunctionConstantIndex`。
2. **微金字塔与单核融合直方图（`ios/Renderer/MicroPyramidResources.swift` + `ios/Renderer/Shaders/Pass0PyramidAndHist.metal`，PoC 3）**：
   - 实现 `640×360 → 320×180 → 160×90` 三级微金字塔（双域分治，红晕线性域强制 `<= 32.0h` 钳位防 `NaN` 传染）+ 256-bin 直方图单核融合（每 4 帧 15Hz 写入 UMA 3 槽环形 Buffer，CPU 仅读取 GPU 已完成槽）。
3. **静态无分支双输出管线（`ios/Renderer/Shaders/Pass1MainOptical.metal` + `Pass2Display1Tap.metal` + `ios/Renderer/MetalRenderer.swift`，PoC 4）**：
   - 使用 `MTLFunctionConstantValues` 编译静态无分支 PSO 家族（`IDLE_1080p` / `REC_DualOut` / `REC_NoPreviewWrite`、`TopLeft` vs `Center` Chroma 相位等）。
   - `REC_DualOut` 模式下，在 4K Compute Kernel 寄存器内通过 `quad_shuffle_xor` 同时写出 `4K x420` 编码缓冲与 `1080p bgr10a2Unorm` 预览纹理（颗粒项乘 `previewGrainCompGain`），`Pass 2` 统一走 `1-Tap linear` 上屏。
   - 用同一帧关闭颗粒和抖动，在编码量化前比较红晕旁路与红晕强度为零时的线性化、回映路径。记录最大差值，误差须在对应采集档的参考往返精度内。锁定曝光和白平衡后，用 HLG 和 8-bit 档分别对拍霓虹或车尾灯、逆光人像和金属反光，检查红晕开关是否造成灯边硬切、色相断层或整幅亮度跳变。
4. **无 Mac 核心黑匣子仪器（代替 Instruments / Metal 抓帧，必须精准实现）**：
   - **硬件 GPU 耗时统计**：利用 `MTLCommandBuffer.gpuStartTime` 与 `gpuEndTime` 分别统计 **Pass 0 / Pass 1 / Pass 2 / 全管线总 GPU 耗时** 的 P50 / P95 / P99 / max（ms），并在屏幕 HUD 实时刷新；
   - **可视化切图调试**：提供切换按钮：`正常画面` / `Pass 0 微金字塔` / `NaN/Inf 标红报警层（检测到任何非有限像素值全屏亮品红并累加 NaN 帧计数）`；
   - **屏幕实时标定控件**：`IDLE ↔ REC` 切换、`Chroma TopLeft ↔ Center` 切换、`kPreviewGrainCompGain` 滑块（`0.80 ~ 2.00`，默认 `1.35`）、`颗粒开关`；
   - **报告导出**：「导出 Batch 2 报告」输出 `Documents/M0Reports/m0_batch2_report.json`（4K60 下各 Pass GPU 耗时分布、NaN 计数、直方图读取延迟、实测选定的 `chromaOffsetUV` 与 `kPreviewGrainCompGain`）。

### 3.2 完成标准

- GitHub Actions 编包全绿，Metal Shader 编译 0 Error 0 Warning。

---

## 四、Batch 3：PoC 5（两级睡眠 + 30Hz 热控 + EDR 软钳位）+ PoC 6（VT 预热池直写 MOV & ProRes 路由）

**前置条件**：Batch 2 真机全管线 GPU 耗时（目标 `< 5.5 ms`）与参数标定 Review 通过。

### 4.1 任务清单

1. **待机睡眠与热控节流验证（`ios/Camera/CameraSessionManager.swift`，PoC 5）**：
   - 实现待机 8s 隔帧丢弃、45s 钳位锁参息屏（`stopRunning`）与第 2 帧有效渲染门控唤醒；
   - 提供「100 次唤醒自动压测」按钮（缩短等待间隔自动循环 100 次，记录每次唤醒耗时、首有效帧序号、黑帧/异常计数）；
   - 提供模拟 `.fair` 热状态开关：启用 `REC_NoPreviewWrite` + `present(drawable, afterMinimumDuration: 0.032)` 锁 30Hz 监看（统计 59.94/60fps 下连续 30 秒的帧间隔分布与吞帧数）+ `uMaxEdrHeadroom` 1.5s 平滑软钳位；全程记录 `ProcessInfo.thermalState` 变化。
2. **VT 预热池零拷贝直写与封装路由验证（`ios/Media/VideoEncoderSinkProtocol.swift` & `VTPrewarmEncoderSink.swift`，PoC 6）**：
   - 使用 `VTCompressionSessionPrepareToEncodeFrames` 预热编码池，Pass 1 直接渲染至编码池取出的 `CVPixelBuffer`（记录取帧 `IOSurfaceID` 与送编 `IOSurfaceID` 比对零隐式拷贝）；
   - 开录首帧强刷 IDR，通过 `VTSessionSetProperty` 前移注入 `colr`（10-bit HEVC Main10 写 `1-1-1`，8-bit 兼容档写 `1-13-1`）与 `tkhd` 方向矩阵，配合同会话音频双微队列对齐 PTS 写入 `.mov`；
   - 用同一套数字灰阶和同一段肤色素材，比较现行 `1-1-1`、仅用于实验的回放补偿版 `1-1-1` 和 `1-13-1`。记录补偿版的实际输出曲线，并核对 iPhone 取景器、相册和目标社交平台上传转码后的暗部、中灰与肤色。用校准到 BT.1886（Gamma 2.4）的监看作基准，记录设备和播放环境。根据结果决定是否需要调整交付曲线。
   - 提供 ProRes 422 LT 录制测试开关，实测 Passthrough 与 `AVAssetWriterInput` 原生窄池两条路径的 `colr` / `clap` 透传兼容性。
3. **数据与样片导出**：
   - 保存 `m0_batch3_report.json` 及三段 5~10 秒实录样片（`poc6_hevc10_111.mov`、`poc6_srgb8_1131.mov`、`poc6_prores422lt.mov`）至 `Documents/M0Reports/`。

### 4.2 完成标准

- GitHub Actions 编包全绿。

---

## 五、真机实测执行与 Review 放行门禁表

每完成一个 Batch，测试员在 iPhone 17 Pro Max 完成实测并将产物放回 Windows 仓库外/指定目录进行验收：

| 批次 | 真机操作步骤 | 回传 Review 材料 | 放行门禁 |
| :--- | :--- | :--- | :--- |
| **Batch 0** | 下载 `Halation65M0-unsigned.ipa`，Windows 用 Sideloadly 装机，授权相机并确认后摄出图，点击导出。 | 1. Actions `m1-arm64-ctest-log`<br>2. `m0_batch0_smoke.json` | 1. M1 ARM64 CTest 全绿且性能达标<br>2. 真机预览正常出图、文件可导出 |
| **Batch 1** | 切到 `fract(Y*64)` 对准**均匀渐变白墙**截图；执行「10 秒 LUT 自动扫频热切压测」；点击导出。 | 1. `m0_batch1_report.json`<br>2. 白墙验身条纹截图 PNG | 1. 物理镜头与 S/A/B 格式底牌完整<br>2. `x420` 16 级条纹平滑无截断、热切 0 撕裂 0 报错 |
| **Batch 2** | 对准**强光灯丝/高光反光**切 NaN 标红层确认无红块；4K60 下反复切 `IDLE ↔ REC`，现场标定最清晰无彩边的 Chroma 相位与颗粒零跳变的 `kPreviewGrainCompGain`。完成 §3.1 的红晕对照后导出。 | 1. `m0_batch2_report.json`<br>2. 观感备注、红晕零强度差值和对拍样片 | 1. 4K60 双输出全管线 GPU 总耗时 `< 5.5 ms`<br>2. NaN 计数为 0，Chroma 相位与颗粒补偿参数签字锁定<br>3. 红晕零强度误差在参考精度内，实拍无可见硬切、色相断层或整幅亮度跳变 |
| **Batch 3** | 跑完「100 次唤醒自动压测」+ 30 秒模拟 `.fair` 30Hz 监看 + 分别录制 HEVC 10-bit / 8-bit / ProRes 样片各 5~10 秒；从「文件」App 拷回电脑。完成 §4.1 的跨端回放对照。 | 1. `m0_batch3_report.json`<br>2. 3 段 `.mov` 样片<br>3. 回放对照样片与记录 | 1. 100 次唤醒 0 黑闪 0 崩溃，30Hz 监看 0 异常吞帧<br>2. `IOSurfaceID` 零拷贝核验通过；`ffprobe` 确认 `1-1-1` / `1-13-1` `colr`、`tkhd`、首帧 PTS 与 ProRes 最终路线<br>3. 记录各端的灰阶和肤色差异，确认 SDR 交付曲线 |

> **收口交付**：4 个 Batch 全部放行后，将 `m0_batch0~3_report.json` 关键结论与标定参数回填至 `ColorCalibrationConfig` / `FrameUniforms` 契约，正式解锁 **iOS M2 Metal 渲染**开发。
