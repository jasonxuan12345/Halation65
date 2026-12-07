# Halation65 iOS 工程目录结构与核心模块职责说明

更新：2026-12-07，核对代码基线 `e1faa62`。这里描述实际目录；规划和实测结论见[收尾核对](项目收尾核对与遗留任务清单.md)、[技术决策](DECISIONS.md)。

## 一、工程入口与构建

最低目标 iOS 17、iPhone arm64。Swift 5、Objective-C++、Metal 复用同一份 C++17 色彩核心和 C++ 音频核心。相机、硬编、EDR 和硬件控件按系统及设备能力选择。

| XcodeGen 配置 | 生成工程 / scheme | 实际用途 |
| --- | --- | --- |
| `ios/project-live.yml` | `Halation65Live.xcodeproj` / `Halation65Live` | 真实拍摄 UI；应用 target 名仍为 `Halation65UI`，编译条件 `H65_LIVE_UI`，同时编入引擎和 M0Harness 的可复用实现。 |
| `ios/project-ui.yml` | `Halation65UI.xcodeproj` / `Halation65UI` | 独立模拟 UI 与交互测试。 |
| `ios/project.yml` | `Halation65M0.xcodeproj` / `Halation65M0` | M0/M2/M3/M4 探针与一键真机验证。 |

工程由 XcodeGen 生成并忽略，源码库中维护 YAML。Live/UI 的 Bundle ID 都是 `com.halation65.ui`，安装会互相更新；M0 验证应用独立。CI 配置见仓库 `.github/workflows/`；当前仅 Live 配置 push 触发，其余手动触发。

## 二、实际目录

```text
core/
├── color/                     纯 C++17 色彩引擎和 CMake
└── audio/                     双级音频包络限幅和 CMake
ios/
├── project.yml                验证工程
├── project-ui.yml             模拟 UI 工程
├── project-live.yml           真实拍摄工程
├── App/
│   ├── M0Harness/             验证 App、共享渲染驱动、各阶段验证器
│   ├── M5UI/                  SwiftUI @main 入口和两套 App 图标
│   └── M5Live/                真实 transport、设备控制与 Metal 视图
├── Bridge/                    ObjC++、Core Video、音频及原子门控
├── Camera/                    采集、AE/WB、运动、光学、热控和遥测
├── Renderer/
│   ├── *.swift                帧资源、渲染/显示/统计管线
│   └── Shaders/               共享参数与 Pass 0/1/2 Metal
├── Media/                     HEVC/MOV、音频、恢复、照片与 Live Photo
├── UI/
│   ├── Domain/                模型、命令/事件、LUT 导入、配方持久化
│   ├── Panels/                设置、调色、LUT/配方和回放面板
│   ├── Viewfinder/            取景容器和独立遥测状态
│   ├── Components/            主题与控件
│   └── Resources/LUTs/        10 张内建 33³ Rec.709 .cube
├── LutAssets/                 仅 .gitkeep 占位
└── Tests/
    ├── CameraControlTests/
    ├── CameraUIModelTests/
    ├── CameraUIFlowTests/
    ├── CameraUILiveTests/
    ├── MediaPipelineTests/
    └── MetalPipelineTests/
tests/
├── native_color_unit/         色彩 CTest、参考数据、精度/性能/分配审计
├── native_audio_unit/         DSP、桥接与零分配审计
├── ios_m0_ring/               C++ 参数布局与三槽状态
├── ios_m2_step*/              Swift 逻辑、桥接、Python 证据检查
├── ios_m3_step*/              编码、时序、恢复和音频检查
├── ios_m4_*/                  AE、WB、光学、热控及契约检查
└── m0/、m2/、m3/、m4/         已归档报告、复核与部分原始材料
tools/
└── generate_builtin_luts.mjs   内建 LUT 生成器（会写入 ios/UI/Resources/LUTs）
doc/
├── *.md                       核心说明、路线图、决策与收尾核对
├── specs/                     M0–M4 指导书
├── record/                    M0/M2/M3 分目录和既有 M4-* 记录
└── Archive/                   历史方案
review/                        历史评审
```

## 三、核心模块职责

| 模块 / 核心文件 | 负责内容 |
| --- | --- |
| `core/color/lut_types.h`、`tetrahedral_ref.*` | LUT/参数契约、FP16、CPU 四面体参考。 |
| `cube_parser.*`、`cube_ascii_float.h`、`mobius_align.*` | cube 解析、locale 独立读取、五锚点分类与中灰对齐。 |
| `cst_transform.*`、`color_science.*`、`lut_baker.*`、`simd_math.h` | IDT、V-Log/OKLab、LMT/ODT、33³ 烘焙和 SIMD。 |
| `core/audio/audio_envelope_limiter.*` | 固定增益、包络限幅与软削波。 |
| `App/M0Harness/M0ProbeRenderer.swift`、`M0LutStressRunner.swift` | 可复用渲染驱动、调色生产队列、LUT 发布及照片请求；Live 当前仍使用这些实现，不能把 Harness 全当成废弃文件。 |
| `App/M5UI/Halation65UIApp.swift`、`App/M5Live/LiveCameraTransport.swift` | 选择模拟/真实入口，适配 UI 命令和相机/渲染/媒体事件。 |
| `Camera/CapabilityProbe.swift`、`DeviceTierPolicy.swift`、`CameraSessionManager.swift` | 镜头、原生 1080p/4K、帧率/采集色彩选择，AVCaptureSession 配置、音视频投递与 UI 控制。 |
| `ExposureAEController.swift`、`CameraWhiteBalanceSanitizer.swift`、`IlluminanceCCTGate.swift` | 高光 AE、WB 有效增益、照度/CCT 门控和锁参。 |
| `StabilizationOpticalSync.swift`、`MotionTelemetryService.swift` | 分镜头呼吸表、EIS 回读、统一运动采样。 |
| `ThermalPowerGovernor.swift`、`PreviewPowerPolicyResolver.swift`、`TripodCinemaDimController.swift`、`IdleTimerCoordinator.swift` | 四态热控、预览分频/亮度仲裁、暗场与唤醒、防锁屏。 |
| `HardwareControlCoordinator.swift`、`M4TelemetryRecorder.swift` | 硬件快门/EV 交互、CSV 遥测和异常强刷。 |
| `Bridge/LutEngineBridge.*`、`MetalPipelineBridge.*` | Swift/C++ 色彩接口、Y/UV Metal 映射、池和表面检查。 |
| `AudioCaptureBridge.*`、`AudioLimiterBridge.*`、`RecordingGateBridge.*`、`LutSlotState.h` | 音频缓冲/原子所有权、DSP 和录制/三槽门控；`M0RecordingProbe.*`、`M3MovieProbeBridge.*` 验证文件。 |
| `Renderer/MetalRenderer.swift`、`LutTextureRing.swift` | 帧资源/在途票、GPU 提交、LUT 三槽和完成回调。 |
| `PyramidPipeline.swift`、`OpticalPipeline.swift`、`DisplayPipeline.swift` | Pass 0 统计、Pass 1 双输出、Pass 2 呈现；`OpticalMath`、`OpticalModulator` 提供数学/参数。 |
| `Media/VideoEncoderSinkProtocol.swift`、`VTPrewarmEncoderSink.swift`、`VideoCompressionSessionDriver.swift` | 编码配置、HEVC 预热、提交/回调和故障重建。 |
| `BoundedIOSurfaceBufferPool.swift`、`EncoderSubmissionLedger.swift`、`M3VideoRenderHandoff.swift` | 六帧输出池、提交账本和 GPU 完成后交接。 |
| `VideoRecorderCoordinator.swift`、`RecordingLifecycle.swift`、`RecordingCommitFence.swift`、`PendingRecordingRecovery.swift` | MOV/分片、启停、后台围栏、异步入库和未完成文件恢复。 |
| `PureCinemaAudioPipeline.swift`、`AudioPrerollQueue.swift`、`AudioCaptureTiming.swift`、`AudioBlockPoolBox.swift` | 同源音频、预录裁剪、时钟和有界 PCM 池。 |
| `StillPhotoEncoder.swift`、`LivePhotoRecorder.swift` | HEIC/JPEG、旋转/照片 XPAN 裁切、视频环形缓冲与 Live Photo 元数据。无 Gain Map 模块。 |
| `UI/Domain/`、`Panels/`、`Viewfinder/` | UI 状态、LUT/配方、设置/拍摄操作和高频遥测叶子刷新；图标切换由 UI 模型调用系统 API。 |

## 四、数据与执行边界

相机视频从 `CameraSessionManager` 到渲染驱动，音频交媒体管线。会话配置及硬件写入由会话队列串行处理。调色解析/烘焙在已有生产队列完成，由 LUT ring 发布完整版本。相机帧及 Core Video 映射资源保持到 GPU 完成；母片交接发生在 GPU 写完之后，编码结束再回收相关资源。

| 数据 / Pass | 当前约定 |
| --- | --- |
| 输入档 | S=Apple Log/BT.2020 10-bit x420；A=HLG/BT.2020 10-bit；B=sRGB 8-bit 420v，按实际镜头、尺寸和帧率筛选。 |
| LUT | 33³ RGBA16F，R 最快、G 次之、B 最慢；有效负载 287,496 字节，行 264 字节、层 8,712 字节。 |
| `CommonUniforms.h` | CPU/Metal 共享布局，按每帧快照读取，记录输入尺寸和光学/显示参数。 |
| Pass 0 | `Pass0PyramidAndHist.metal` 输出三级空间统计与按需直方图；录制关闭直方图不等于跳过母片统计。 |
| Pass 1 | `Pass1MainOptical.metal` 负责调色/光学和原生尺寸 Y/UV、预览输出；支持 NoPreviewWrite，预览压力与母片分别处理。 |
| Pass 2 | `Pass2Display1Tap.metal` 负责方向、视频 XPAN 遮罩、EDR/亮度映射，作用于显示。 |
| 录制 | Live 正式输出为 HEVC SDR，10/8-bit 统一 1-1-1；方向通过轨道矩阵表达，保留采集 PTS。M0 旧探针保留兼容档实验。 |
| 照片 | 调色后纹理按采集尺寸导出，旋转后可 XPAN 实裁切；Live 配对视频固定 1080p，和 4K 静态照片尺寸分开。 |
| UI | 画面由 Metal 图层显示；电平/直方图独立于根视图状态，完成写入后才报告录像结束。 |

M1 色彩含 HDR/兼容曲线不表示 Live 已支持 HDR 成片或 ProRes。规范变更以 [DECISIONS](DECISIONS.md)和各阶段明确验收为准，历史设计文件保留其上下文。

## 五、验证入口

- 原生色彩/音频：CMake + CTest，命令见[README](../README.md#构建与测试)。性能需 Release，虚拟化计时豁免只限指定 CI。
- M0/M4：`project.yml` 对应验证 App、一键结果包及 `tests/m0/`、`tests/m4/`；宿主 Swift/契约检查在手动 M0 工作流。
- M2/M3：`tests/ios_m2_*`、`tests/ios_m3_*`、设备 Metal/Media XCTest、Python MOV 核验器；已有 CI 编译不等于物理执行。
- M5：`project-live.yml` 的模型/Live/界面测试在模拟采集下运行，`project-ui.yml` 独立验证演示交互。真机系统 API、相册和性能另验。
- `tests/m2/`、`tests/m3/`、`tests/m4/` 保存历史报告；大媒体/临时包不一概在 Git 中，链接和哈希不能代替当前实测。
