# Halation65 iOS 工程目录结构与核心模块职责说明

**工程说明 v1.0 · 2026-12-02**

iOS 工程使用 Swift、Objective-C++ 和 Metal。AVFoundation 负责采集，VideoToolbox 与 AVAssetWriter 负责编码和封装。色彩算法复用现有纯 C++17 核心，由 CMake 和 Xcode 引用同一套源码。

当前 C++ 源码位于 `entry/src/main/cpp/color/`，桌面测试位于 `tests/native_color_unit/`。`core/color/` 和 `ios/` 是 iOS 迁移后的目标目录。M1 冻结后从 M0 最小真机工程开始，随节点增加模块。[iOS 技术架构书](iOS原生_Real-Time_LUT_影像引擎技术架构书.md) · [项目路线图](项目节点安排与分模块独立开发路线图（修订终稿）.md)

## 一、环境和设备能力

- 最低系统目标为 iOS 17。Xcode 构建 iPhone arm64 真机目标。可选功能按系统版本、镜头格式、GPU 和硬编能力检测。
- C++17 色彩核心用 CMake 独立编译和回归。Objective-C++ 桥接层用 `.mm` 编译，接入 Swift 与 C++。
- M0 在主力真机验证相机、GPU、显示和编码池。用 `forceTierBMock` 覆盖兼容档流程，并按发布范围验证实际不同机型。

| 档位 | 采集选择 | 启用条件 |
| --- | --- | --- |
| S | Apple Log / BT.2020，10-bit `x420` | 选定物理镜头和格式支持 Apple Log。 |
| A | HLG / BT.2020，10-bit `x420` | 支持 HLG、对应尺寸与帧率。 |
| B | 显式 `.sRGB`，8-bit `420v` | 支持 8-bit 双平面采集，或调试、兼容模式选择该档。 |

`CapabilityProbe` 返回可选择的组合，`DeviceTierPolicy` 决定当前档位。前者也记录 EDR、ProRes、Camera Control 等可选能力，后者将按实际格式和设备验证结果启用功能。

## 二、目录结构

以下为目标结构。M0 初始化时将已冻结的色彩源码移至 `core/color/`，同步更新 `tests/native_color_unit/CMakeLists.txt`。CMake 回归通过后，Xcode 引用同一份源码。M2 使用 M0 报告中的实测参数。

```text
Halation65/
├── core/
│   └── color/
│       ├── CMakeLists.txt
│       ├── lut_types.h
│       ├── cube_parser.*
│       ├── mobius_align.*
│       ├── cst_transform.*
│       ├── tetrahedral_ref.*
│       ├── color_science.*
│       └── lut_baker.*
├── tests/
│   └── native_color_unit/              # CTest、色彩参考数据、精度与耗时验证
└── ios/
    ├── Halation65.xcodeproj
    ├── App/                            # 启动、依赖装配、权限和会话生命周期
    ├── Bridge/
    │   ├── LutEngineBridge.h / .mm      # C++ 配方、烘焙状态与 LUT 数据
    │   └── MetalPipelineBridge.h / .mm  # Core Video 平面映射接口
    ├── Camera/
    │   ├── CapabilityProbe.swift
    │   ├── DeviceTierPolicy.swift
    │   ├── CameraSessionManager.swift
    │   ├── ExposureAEController.swift
    │   ├── ThermalPowerGovernor.swift
    │   └── CameraControlHandler.swift
    ├── Renderer/
    │   ├── MetalRenderer.swift
    │   ├── MicroPyramidResources.swift
    │   ├── LutTextureRing.swift
    │   ├── OpticalModulator.swift
    │   └── Shaders/
    │       ├── CommonUniforms.h
    │       ├── Pass0PyramidAndHist.metal
    │       ├── Pass1MainOptical.metal
    │       └── Pass2Display1Tap.metal
    ├── Media/
    │   ├── VideoEncoderSinkProtocol.swift
    │   ├── VTPrewarmEncoderSink.swift
    │   ├── VideoRecorderCoordinator.swift
    │   ├── PureCinemaAudioPipeline.swift
    │   └── GainMapPhotoCapture.swift    # V1.1
    ├── LutAssets/                       # LUT 导入、配方保存与分享入口
    ├── UI/                              # SwiftUI 取景和操作控件
    └── Tests/
        └── MetalPipelineTests/         # XCTest 真机验证
```

`App/` 负责把模块连接起来。`UI/` 发送拍摄或调色请求。视频帧从 `Camera/` 交给 `Renderer/`，输出分别交给显示图层和 `Media/`。`Bridge/` 接入 C++ 和 Core Video。`core/color/` 从标准 C++ 接口读取配方和数据，保持独立测试能力。[iOS 演进方案 §5.1](Halation65_当前方案路线与iOS平台技术演进方案书.md)

## 三、模块职责和交付阶段

| 模块 | 拥有的数据或状态 | 向下游交付 | 阶段 |
| --- | --- | --- | --- |
| `core/color/` | `.cube` 解析、相机曲线、色域与白平衡、双 LUT 混合、输出变换 | `LutBaker33::Bake` 的状态和 `BakedLut33` | M1 冻结接口，M0 迁移目录 |
| `App/` | 应用生命周期、权限、依赖装配 | 可用的拍摄会话、界面状态和权限状态 | M0 起 |
| `Bridge/` | C++ 对象边界、配方参数和 Core Video 映射 | LUT 节点、烘焙结果、Y/UV Metal 纹理 | M0/M2 |
| `CameraSessionManager` | 物理镜头、活跃格式、帧率、防抖与睡眠状态 | 采集帧、PTS、色彩附件及相机状态 | M0/M2 |
| `MetalRenderer` 与资源模块 | PSO、在途帧、Pass 0–2、LUT 和微金字塔纹理 | 1080p 预览、4K Y/UV 编码缓冲、直方图 | M0/M2 |
| `VideoEncoderSinkProtocol` 与 `VTPrewarmEncoderSink` | 编码器配置、像素缓冲池和编码回调 | 编码样本及状态。ProRes 根据 M0 的能力结论接入。 | M0 验证、M3 集成 |
| `VideoRecorderCoordinator` | 录制和停录状态、首帧 PTS、MOV 写入、后台与容量 | 录制状态和已封装文件 | M3 |
| `PureCinemaAudioPipeline` | 同会话音频样本、限幅和电平计算 | 同时钟音频、样本时间及低频电平 | M3 |
| `ExposureAEController` 与 `ThermalPowerGovernor` | 曝光和白平衡策略、温控及预览档 | 相机设置、渲染参数与监看节奏 | M4 |
| `UI/` 与 `LutAssets/` | 取景操作、配方、LUT 导入和产品提示 | 用户操作与配方变更 | M5 |

M2 用 M0 的编码验证程序检查 GPU 输出，M3 接入正式录制协调、音频和文件处理。`GainMapPhotoCapture` 在 V1.1 按设备能力接入。[iOS M2 指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

### Metal Pass 的读写边界

| 模块 | 输入 | 输出 |
| --- | --- | --- |
| `Pass0PyramidAndHist.metal` | 当前帧 Y/UV 与采集档 | 640 × 360、320 × 180、160 × 90 三级纹理及按需直方图。录制母片逐帧重算。 |
| `Pass1MainOptical.metal` | 当前相机纹理、空间统计、LUT 和当帧参数 | 待机写 1080p 预览。录制写 4K `x420/420v` 与 1080p 预览。温控允许按节奏跳过预览写。 |
| `Pass2Display1Tap.metal` | 1080p 中间纹理及显示参数 | 按方向和 XPAN 遮罩呈现。显示映射、EDR 和暗场乘数仅作用于预览。 |

## 四、执行位置和资源所有权

| 执行位置 | 负责 | 交接规则 |
| --- | --- | --- |
| 主线程 | SwiftUI、取景图层生命周期、交互 | 下发用户请求，消费低频状态。画面由 Metal 图层接收。 |
| 相机会话控制队列 | 配置镜头、格式、曝光和白平衡，管理启停 | 串行应用会话变更。深睡眠唤醒后由渲染确认第 2 帧有效画面，再撤遮罩。 |
| 相机采集回调 | 接收音视频样本、采集 PTS 和附件 | 将视频交给渲染，音频交给音频处理。保留会话的时间基准。 |
| Metal 提交队列 | 纹理绑定、Pass 编排、完成回调 | 读取当帧参数和 LUT 快照。输入 `CMSampleBuffer`、`CVPixelBuffer` 与 `CVMetalTexture` 持有到 GPU 完成。 |
| LUT 工作队列 | 文件读取、解析与 CPU 烘焙 | 发布完整 LUT 版本。`LutTextureRing` 等对应纹理确认空闲后再上传。 |
| 编码与写入队列 | 编码提交、样本排序、MOV 封装 | GPU 写完才将 4K 缓冲交给编码器。缓冲在编码器用完后回收。文件写完才报告停录完成。 |

在途帧上限与 LUT 槽可复用状态分别跟踪。编码排队保留采集时间戳和可观察的错误。待机、热控和暗场策略可以降低预览频率。正常录制的母片继续逐帧计算。

## 五、跨模块数据契约

| 数据 | 生产方 → 使用方 | 约定 |
| --- | --- | --- |
| 采集配置 | `DeviceTierPolicy` → Camera / Renderer / Media | 明确镜头、格式、帧率、像素格式、输入档和附件解释。切换时更新同一版本的配置。 |
| 相机帧 | `CameraSessionManager` → Renderer | 传递像素缓冲、采集 PTS、色域、传函、量程和色度位置。Renderer 完成 Limited-to-Full 和 YUV 到 RGB 转换。 |
| 烘焙 LUT | C++ → Bridge → `LutTextureRing` | 33³ `RGBA16F`，节点按 R、G、B 从快到慢排列。有效载荷 287,496 字节，每行 264 字节，每层 8,712 字节。使用同一输入域与插值测试。 |
| `FrameUniforms` | Camera、调色控制和 Renderer → Metal | 共享头维护 16 字节对齐和字段偏移。每帧固定参数快照、LUT 版本和采集标定。 |
| 直方图 | Pass 0A → `ExposureAEController` | 读取 GPU 已完成的槽。60 fps 下每四帧一次约为 15 Hz。 |
| 录制图像 | Pass 1 → `VTPrewarmEncoderSink` | 原生行序的 4K 视频量程 Y/UV 与帧时序。格式、色度位置和色彩附件与编码档一致。由轨道矩阵表达方向。 |
| 预览图像 | Pass 1 → Pass 2 → `CAMetalLayer` | 1080p 中间纹理和对应显示映射。预览耗时、颗粒补偿和热控显示仅影响取景。 |
| 音频和文件 | 音频管线与编码器 → `VideoRecorderCoordinator` | 使用同会话时钟。以首个可用关键帧建立文件起点。结束写入后回报文件状态。 |
| 状态遥测 | Camera、Renderer、Media → UI | 发布录制、热控、错误与低频音频电平。高频控件各自刷新。 |

颜色公式、采样坐标、文件标签与验收值以架构书为准。跨模块新增接口先明确数据生产方、消费者、所有权和回收时机，再在 M0 或对应节点做集成验证。[iOS 技术架构书](iOS原生_Real-Time_LUT_影像引擎技术架构书.md)

## 六、验证入口

- `tests/native_color_unit/` 验证色彩核心。按 M1 的 Debug、Release-LTO、ASan 和 DR-009 精度用例执行。
- iOS M0 用最小工程跑采集、纹理、GPU、温控和编码的六项真机实验，并保存报告。
- `ios/Tests/MetalPipelineTests/` 用于 M2 真机回归。检查 LUT 坐标与热切、Y/UV 位宽与色度位置、GPU 耗时、帧序和资源回收。
- M3 用样片核对 `colr`、`tkhd`、音画同步和中断后文件完整性。M5 按支持设备与模式验证完成路径。
