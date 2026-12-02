# ArkTS + NDK C++ 工程目录结构与核心模块职责说明文档

> **核心工程原则**：**硬件能力驱动（Capability-Driven），严禁硬编码机型白名单；分层单向依赖，严禁热路径跨层**。ArkTS 只做低频状态调度与极简 UI；纯 C++ 色彩引擎零系统依赖，可在 PC 端脱离真机独立验证；NDK 渲染内核抽象图形后端接口，确保 V1.0 到 V2.0 平滑演进且在不同硬件档位机型上优雅分级。

---

## 一、 适用环境、硬件基础约束与机型分级矩阵

本项目的核心差异化深度绑定华为旗舰硬件红利，因此必须在工程准入期明确**软件基线、芯片与传感器硬件约束、以及三档机型能力分级**，避免研发范围失控。

### 1. 软件与编译硬基线
* **最低运行系统**：HarmonyOS 6.1.1（API 24）起（满足 Camera Kit 物理光圈、微秒级快门/ISO 及专业视频控制开放基线）。
* **V2.0 旗舰扩展系统**：HarmonyOS 7.0+（API 26+，用于按需探测 `CAMERA_FORMAT_DNG_XDRAW` 等最新计算 RAW 能力）。
* **开发工具与架构**：DevEco Studio（Stage 模型）、ArkTS + C++17 NDK（CMake + N-API），**仅编译 `arm64-v8a`**（利用 ARM64 NEON 与原生 FP16 指令集，不兼容 32 位架构）。
* **图形后端要求**：V1.0 要求 OpenGL ES 3.2 + `GL_RGB16F` 浮点纹理（优先探测 `GL_EXT_YUV_target`）；V2.0 要求完整 Vulkan 1.1+（支持 `VK_OHOS_external_memory` 与 `shaderFloat16`）。

### 2. 目标机型硬件分级与能力约束表

| 分级定位 | 必须具备的硬件基础 | 代表参考机型（截至 2026 年底） | 启用能力范围与工程策略 |
| :--- | :--- | :--- | :--- |
| **Tier S（满血基准机）** | 麒麟旗舰 SoC（达芬奇 NPU + 马良 GPU 完整 FP16/Vulkan/AFBC）、**连续/十档物理可变光圈**、**红枫原色多光谱镜头**、**LOFIC 硬件高动态主摄**、**1–120Hz LTPO OLED**、Camera Kit 支持 4K 60fps + 10-bit `P010` (`BT2020_HLG`) + VPE | HUAWEI Mate 90 Pro Max / 典藏版 / RS、Pura 90 Pro Max / Ultra、Pura 80 Ultra / Pro+、Mate 80 Pro Max / RS 等顶级影像旗舰 | **100% 解锁 V1.0 + V2.0 全部功能**：连续可变光圈平滑联动 $180^\circ$ 快门、LOFIC 10-bit 底片 + VPE 卸载、红枫多光谱色彩锚点、$2\sim 4\text{Hz}$ NPU 动态 LUT、Vulkan $2\times 2$ 单读双写、LTPO 精准锁频、API 26 `DNG_XDRAW` 拍照。 |
| **Tier A（主力推荐旗舰）** | 麒麟旗舰级 SoC、**物理可变光圈（连续或 F1.4–F4.0 十档步进）**、红枫原色摄像头（或旗舰 RYYB 多摄 OIS）、1–120Hz LTPO 屏、支持 4K 60fps 稳定录播 | HUAWEI Mate 90 / Mate 90 Pro、Mate 80 / Mate 80 Pro、Pura 90 Pro、Pura 80 / Pura 80 Pro、Mate 70 全系、Mate X6 / X7 旗舰折叠屏 | **完整吃透 V1.0 核心体验，V2.0 按硬件探测解锁**：十档步进光圈机型强制启用**开录锁定物理光圈**防止跳变；无 LOFIC 机型在 V2.0 走标准 10-bit HLG 曲线（收敛高光滚降幅度）。 |
| **Tier B（基础兼容层）** | HarmonyOS 6.1.1+（API 24+）、支持 OpenGL ES 3.2（FP16 纹理）、Camera Kit 稳定输出 4K 30fps 或 1080p 60fps `BT709_LIMIT` 视频流 | HUAWEI Mate 60 / Pura 70 系列（有物理光圈但无红枫与 LOFIC）、Pura 90 标准版（固定 F1.8 光圈）、nova 旗舰系列及主流鸿蒙机型 | **仅提供“松下式极简 LUT 直出”基础体验，自动优雅降级**：无物理可变光圈机型自动隐藏光圈控制项（$180^\circ$ 快门优先模式仅调 ISO，强光提示外挂 ND 或切回常规 AE）；无 LTPO 屏锁系统支持的 60Hz 档；无红枫镜头切通用中性内置 LUT；屏蔽 V2.0 10-bit LOFIC 入口。 |
| **拦截基线（不支持）** | API 低于 24、不支持 GLES 3.2 / FP16 纹理、或第三方 Camera Kit 无法提供稳定 1080p 30fps 输出的低端/老旧机型 | 非纯血鸿蒙设备及入门级老旧终端 | 启动阶段由 `CapabilityProbe` 明确拦截并提示硬件不满足要求，不在工程中做兼容性魔改。 |

### 3. 硬件适配架构铁律
* **禁止按型号字符串做分支**：业务层与渲染层严禁出现 `if (model == "Mate 90")` 之类硬编码。
* **两段式解耦**：启动时由 `CapabilityProbe.ets` 通过 Camera Kit / Display / NDK 真实查询能力，生成只读 `CapabilityMatrix`；再交由 `DeviceTierPolicy.ets` 统一映射为运行时功能开关矩阵（如 `hasContinuousAperture`、`hasSteppedAperture`、`supports10BitP010`、`supportsLtpoLock`），所有 UI 与控制逻辑只消费开关矩阵。

---

## 二、 顶层分层架构与依赖关系（DAG 无环约束）

整个工程严格遵循单向依赖（有向无环图），下层模块**绝对禁止**反向引用上层模块：

```text
+-----------------------------------------------------------------------+
|  [Layer 1: ArkTS UI 与交互层]  ViewfinderPage / LutDial / ExposureBar  |
+-----------------------------------+-----------------------------------+
                                    | (单向状态绑定，只读 DeviceTierPolicy 开关)
+-----------------------------------v-----------------------------------+
|  [Layer 2: ArkTS 系统调度层]   CapabilityProbe -> DeviceTierPolicy     |
|                                CameraManager / ExposureAE / Recorder  |
|                                DisplaySync(LTPO) / ThermalGuard       |
+-----------------------------------+-----------------------------------+
                                    | (低频控制面 N-API，绝无逐帧回调)
+-----------------------------------v-----------------------------------+
|  [Layer 3: C++ NDK 管线编排层] RenderPipelineCoordinator / RenderThread|
|                                OH_NativeImage / NativeWindow Targets  |
+-----------------+-------------------------------------+---------------+
                  |                                     |
+-----------------v-----------------+ +-----------------v---------------+
| [Layer 4A: 图形后端抽象层]         | | [Layer 4B: 纯C++色彩科学引擎]    |
| IRenderBackend                    | | (零鸿蒙依赖，支持PC独立单测!)     |
|  ├─ Gles32Backend (V1.0)          | | CubeParser / AgX / CAT16 /      |
|  └─ VulkanComputeBackend (V2.0)   | | SubtractiveDensity / LutBaker33 |
+-----------------------------------+ +---------------------------------+
```

---

## 三、 DevEco Studio 完整工程目录结构

```text
RealtimeLutCamera/
├── AppScope/                             # 应用全局配置（app.json5, 图标, 名称）
├── entry/
│   ├── src/main/
│   │   ├── module.json5                  # 权限声明(CAMERA/MICROPHONE/MEDIA)与 API 24 基线
│   │   ├── resources/
│   │   │   └── rawfile/
│   │   │       └── builtin_luts/         # 内置 .cube（分红枫旗舰专调组与通用中性组）
│   │   │
│   │   ├── ets/                          # ================= ArkTS 层 =================
│   │   │   ├── entryability/
│   │   │   │   └── EntryAbility.ets      # 应用生命周期、窗口沉浸式与方向锁定
│   │   │   ├── model/                    # 纯数据结构与状态模型（无业务逻辑）
│   │   │   │   ├── CapabilityMatrix.ets  # 真机硬件底层查询原始能力模型
│   │   │   │   ├── DeviceTierProfile.ets # 分级策略结果（Tier S/A/B + 功能可见性开关）
│   │   │   │   ├── LutRecipe.ets         # LUT 配方模型（路径/强度/CAT16偏移/AgX开关）
│   │   │   │   ├── ExposureState.ets     # 快门/ISO/光圈/防抖/定焦状态模型
│   │   │   │   └── RecordConfig.ets      # 分辨率/帧率/色域/码率/编码格式配置
│   │   │   ├── camera/                   # Camera Kit 核心封装与硬件红利调度
│   │   │   │   ├── CapabilityProbe.ets   # 启动期全镜头硬件能力与 API 24/26 真实探测
│   │   │   │   ├── DeviceTierPolicy.ets  # 硬件分级裁决器（统一产出功能启用与降级策略）
│   │   │   │   ├── CameraSessionMgr.ets  # Camera Kit 单流配置、BT709色域锁定与生命周期
│   │   │   │   ├── ExposureAEController.ets # 180°快门优先AE + 连续/步进光圈分策 + 50Hz防频闪 + EIS护栏
│   │   │   │   ├── PrimeLensController.ets  # 定焦模式（物理锁定单摄，停用多摄预热）
│   │   │   │   └── PhotoCaptureCoord.ets # 同源高分 YUV / API 26 DNG_XDRAW 拍照协调器
│   │   │   ├── recorder/                 # 录像封装与相册落盘
│   │   │   │   ├── VideoRecorderMgr.ets  # V1.0 AVRecorder 管理(InputSurfaceId)与状态机
│   │   │   │   └── MediaAssetSaver.ets   # PhotoAccessHelper 媒体库入库与 NCLC 元数据校验
│   │   │   ├── lut/                      # LUT 文件资产管理
│   │   │   │   ├── LutRepository.ets     # 槽位持久化（Preferences/沙箱目录）与增删排序
│   │   │   │   └── LutFileImporter.ets   # 系统 FilePicker 导入外部 .cube 与合法性预检
│   │   │   ├── system/                   # 鸿蒙系统级能效与硬件协同
│   │   │   │   ├── DisplaySyncMgr.ets    # LTPO 屏幕刷新率精准锁频投票（非LTPO自动降级）
│   │   │   │   ├── ThermalGuard.ets      # @ohos.resourceschedule.systemload 高危热预警兜底
│   │   │   │   └── HapticFeedback.ets    # 拨盘切换线性马达微震反馈封装
│   │   │   ├── bridge/                   # N-API 类型安全薄封装
│   │   │   │   ├── NativeEngineBridge.ets # 封装 liblutengine.so 所有控制指令与低频回调
│   │   │   │   └── liblutengine/index.d.ts # Native 导出接口 TypeScript 类型定义
│   │   │   ├── pages/
│   │   │   │   └── ViewfinderPage.ets    # 主取景页（独立无遮挡 XComponent + HWC 扁平叠层）
│   │   │   └── components/               # 极简松下风组件（严禁使用 backdropBlur）
│   │   │       ├── LutDialWheel.ets      # 单手盲操 LUT 拨盘转盘
│   │   │       ├── QuickParamBar.ets     # 强度 / CAT16 二维偏色 / 定焦 / 光圈快调条(按分级动态显隐)
│   │   │       ├── RecordControlBar.ets  # 1Hz 计时器与录制/拍照切换按钮
│   │   │       └── TripodDarkOverlay.ets # 可选三脚架纯黑 OLED 伴侣遮罩
│   │   │
│   │   └── cpp/                          # ================ NDK C++ 层 ================
│   │       ├── CMakeLists.txt            # 编译配置（仅 arm64-v8a，开启 -O3 / NEON / FP16）
│   │       ├── napi/                     # N-API 胶水层（仅做参数校验与指令转发）
│   │       │   ├── napi_init.cpp         # 模块注册入口与 XComponent 生命周期绑定
│   │       │   ├── engine_napi_bridge.cpp # 控制面指令映射（严禁逐帧调用）
│   │       │   └── tsfn_notifier.h/.cpp  # 极低频异步事件回报（如首帧就绪、错误码）
│   │       │
│   │       ├── color/                    # 【独立子库：纯 C++17，零鸿蒙头文件依赖】
│   │       │   ├── CMakeLists.txt        # 可被 PC 端单元测试直接引入的 STATIC 库
│   │       │   ├── lut_types.h           # 3D/1D LUT 内存结构、BakedLut33(FP16)、ColorParams
│   │       │   ├── cube_parser.h/.cpp    # 完备 Adobe .cube 解析器(17/33/65/1D/DOMAIN/清洗)
│   │       │   ├── color_science.h/.cpp  # AgX 路径归白 / 减色密度 / 线性 CAT16 / 肤色椭圆保护
│   │       │   ├── cst_transform.h/.cpp  # BT.709 / BT.2020 HLG(V2) / V-Log 数学 CST 转换
│   │       │   ├── lut_baker.h/.cpp      # Pipeline Folding：CPU <1ms 折叠烘焙为 33³ FP16
│   │       │   └── tetrahedral_ref.h/.cpp # CPU 标准四面体参考实现（用于 PC 精度对比单测）
│   │       │
│   │       ├── core/                     # NDK 线程模型、调度与内存审计
│   │       │   ├── render_pipeline.h/.cpp # 管线总协调器（协调输入流、烘焙、渲染、录制与拍照）
│   │       │   ├── render_thread.h/.cpp  # 独占渲染线程（QoS/FFRT 绑定中/小核，事件驱动零空转）
│   │       │   ├── lut_double_buffer.h   # 无锁双缓冲 LUT 交换槽（支持参数拖动与2Hz热替换）
│   │       │   ├── buffer_auditor.h/.cpp # OH_NativeBuffer Usage 审计（杜绝 CPU_READ 破坏 AFBC）
│   │       │   └── frame_pacer.h/.cpp    # 硬件单调时间戳透传与异常帧率统计
│   │       │
│   │       ├── surface/                  # 鸿蒙底层图像流输入与多输出靶面管理
│   │       │   ├── camera_input.h/.cpp   # OH_NativeImage 生命周期、帧可用回调与变换矩阵获取
│   │       │   ├── preview_target.h/.cpp # XComponent NativeWindow 包装 + HWC 旋转缩放属性下发
│   │       │   ├── record_target.h/.cpp  # AVRecorder/AVCodec Input NativeWindow 安全挂载与卸载
│   │       │   └── photo_offscreen.h/.cpp # 独立后台离屏渲染上下文（高分拍照同源出片）
│   │       │
│   │       ├── gpu/                      # 图形后端抽象层（V1 GLES -> V2 Vulkan 平滑插拔）
│   │       │   ├── render_backend.h      # IRenderBackend 纯虚接口定义
│   │       │   ├── gles32/               # V1.0 后端
│   │       │   │   ├── egl_context.h/.cpp    # 单 EGLContext + 双 EGLSurface 管理
│   │       │   │   ├── gles32_backend.h/.cpp # 单 Pass + GL_EXT_YUV_target + 无锁 LUT 上传
│   │       │   │   └── shaders_gles.h        # 无分支 FP16 四面体 Shader 源码常量
│   │       │   └── vulkan/               # V2.0 预留后端（实现同一 IRenderBackend 接口）
│   │       │       ├── vk_context.h/.cpp     # VK_OHOS_external_memory 零拷贝导入
│   │       │       ├── vk_compute_backend.h/.cpp # 2x2 单读双写直出 NV12/P010 Compute 管线
│   │       │       └── lut_2x2.comp          # Vulkan Compute Shader（FP16 打包无分支四面体）
│   │       │
│   │       └── v2_ext/                   # V2.0 扩展模块接口预留（V1.0 编译为空桩）
│   │           ├── vpe_processor.h       # 鸿蒙 VPE 硬件色彩空间与 HDR Vivid 元数据卸载接口
│   │           ├── npu_scene_advisor.h   # 2~4Hz MindSpore Lite 异步场景/肤色感知接口
│   │           ├── gyroflow_logger.h     # 高频 IMU 采集与 .gcsv 伴随日志写入接口
│   │           └── fmp4_burst_muxer.h    # OH_AVCodec(无B帧) + 4~8MB 内存聚合并发写 fMP4 接口
│   │
│   └── src/ohosTest/                     # 鸿蒙真机仪器化集成测试（能力矩阵/烤机脚本）
│
└── tests/
    └── native_color_unit/                # 【PC 端独立工程】直接链接 entry/src/main/cpp/color
        ├── CMakeLists.txt                # macOS / Windows / Linux 本地极速编译
        ├── test_cube_parser.cpp          # 野生 .cube 边界用例压测
        ├── test_color_accuracy.cpp       # 对比达芬奇基准图，自动校验 ΔE < 2
        ├── test_baker_perf.cpp           # 压测 CPU 折叠预烘焙耗时 (< 1ms)
        └── golden_assets/                # 标准测试图、多款 .cube 与达芬奇参考输出 PNG
```

---

## 四、 核心模块职责矩阵与硬性边界

### 1. ArkTS 侧核心模块职责

| 模块名 | 核心职责 | 严禁越界的事项（防混乱红线） |
| :--- | :--- | :--- |
| **`CapabilityProbe`** | 启动时探测真机全镜头 `videoProfiles` / `photoProfiles`、物理光圈类型（连续/步进/固定）、防抖档位、色彩空间、LTPO 与 `DNG_XDRAW` 支持度，生成只读 `CapabilityMatrix`。 | 不得在代码里硬编码机型名称或假定存在 4K 60fps / 可变光圈。 |
| **`DeviceTierPolicy`** | 将 `CapabilityMatrix` 裁决为 `Tier S / A / B / Unsupported` 与细粒度功能开关，统一驱动 UI 显隐与降级行为。 | 不得让各业务模块私自拼装硬件判断条件，确保全局降级逻辑唯一出口。 |
| **`CameraSessionMgr`** | 管理单路 `VideoOutput`（绑定 C++ `OH_NativeImage` 的 `surfaceId`）与同源拍照流，显式锁定 `BT709_LIMIT`，关闭上层 AI 美颜与鲜艳模式。 | 严禁开启双路预览+录像视频流；严禁在录中做未经保护的 Session 重建。 |
| **`ExposureAEController`** | 执行 $180^\circ$ 快门优先状态机：区分连续光圈与步进光圈策略（步进光圈开录锁死防跳变）、$50\text{Hz}/60\text{Hz}$ 防频闪吸附、手持 EIS 防模糊快门下限保护。 | 不得绕过防抖状态强行锁死慢速快门；固定光圈机型不得调用物理光圈接口。 |
| **`PrimeLensController`** | 将“单摄锁定”封装为“定焦模式”，关闭多摄平滑变焦预热以切断备用 CMOS 与 OIS 待机供电。 | 不得在定焦激活期间静默触发跨物理镜头切换。 |
| **`VideoRecorderMgr`** | 封装 `AVRecorder`（V1.0）的准备、拿取 `inputSurfaceId`、启动、停止与文件落盘，并向 Native 侧按严格顺序通知录制态切换。 | 停止录制时必须**先通知 C++ 解绑录制 Surface 并等待同步确认**，再调 `AVRecorder.stop()`。 |
| **`DisplaySyncMgr`** | 根据当前录制帧率（24/30/60fps）向 LTPO 屏幕申报目标刷新率，消除 $120\text{Hz}$ 空转；非 LTPO 机型自动按可用刷新率优雅回退。 | 不得强行降低刷新率低于录制帧率（如录 60fps 绝不锁 30Hz）。 |
| **`ViewfinderPage` & UI** | 承载全屏无遮挡 `XComponent` 与松下风极简拨盘，计时器 $1\text{Hz}$ 刷新，按 `DeviceTierProfile` 显隐硬件专属控件。 | **严禁使用 `backdropBlur`、全屏半透明渐变或复杂圆角遮挡 `XComponent`**，死保 HWC 硬件直通。 |

### 2. NDK C++ 侧核心模块职责

| 模块名 | 核心职责 | 严禁越界的事项（防混乱红线） |
| :--- | :--- | :--- |
| **`color/`（纯算法静态库）** | 负责 `.cube` 解析、AgX 路径归白、减色密度、线性 CAT16、肤色保护、CST 转换与 $33^3$ FP16 折叠预烘焙。 | **严禁引入任何鸿蒙 NDK 或 EGL/Vulkan 头文件**，保证 100% 可在 PC 端单独运行单测。 |
| **`RenderThread`** | 独占底层图形上下文，事件驱动消费相机帧；通过 QoS / FFRT 控制在中核或能效小核运行。 | **录制热路径内严禁 `new / malloc`、文件 I/O、字符串拼接或同步调用 ArkTS**。 |
| **`LutDoubleBuffer`** | 维护两块静态预分配的 $33^3$ FP16 内存区（前台只读 + 后台写入），通过原子指针/版本号实现无锁热替换。 | 禁止用全局互斥锁阻塞渲染线程等待 CPU 烘焙完成。 |
| **`BufferAuditor`** | 在初始化及录制挂载时检查所有主通路 `OH_NativeBuffer` 的 `Usage` 标志。 | 一旦检测到主通路被污染写入 `CPU_READ`（导致 AFBC 退化），在 Debug 模式直接断言报错。 |
| **`PreviewTarget`** | 绑定 `XComponent` 的 `OHNativeWindow`，直接下发显示硬件旋转/缩放变换矩阵交由 DPU 处理。 | 禁止在 GPU Shader 里做本可由 HWC 硬件直通完成的屏幕级缩放旋转。 |
| **`IRenderBackend` / `Gles32Backend`** | 执行单 Pass 渲染与无分支 FP16 四面体插值，将相机帧渲染至预览面与录制面；V1.0 优先探测 `GL_EXT_YUV_target` 减少 RGBA 膨胀。 | 禁止在常规录像主通路引入多 Pass FBO 或空间卷积滤波。 |
| **`PhotoOffscreen`** | 在独立后台线程维护独立共享 EGLContext，接收高分拍照 YUV/缓冲，**复用同一份无分支四面体 LUT Shader** 离屏出图。 | 禁止阻塞主视频渲染线程，保证拍照瞬间取景不卡顿。 |

---

## 五、 线程模型与 N-API 控制面契约

### 1. 四线程隔离模型（确保超大核深度休眠）

| 线程 | 运行主体 | 调度特征 | 允许执行的操作 |
| :--- | :--- | :--- | :--- |
| **T1: ArkTS UI 主线程** | ArkTS | 交互触发 | UI 渲染、Camera/Recorder 状态机调用、下发 N-API 控制指令 |
| **T2: Native 渲染主线程** | C++ (`RenderThread`) | 事件驱动，绑定中/小核 | `OH_NativeImage` 消费、GPU 提交预览与录像帧、时间戳透传 |
| **T3: 色彩烘焙与拍照工作线程** | C++ (`WorkerThread`) | 按需唤醒，平时挂起 | `.cube` 文件读取解析、$<1\text{ms}$ CPU 预烘焙、后台离屏高分拍照渲染 |
| **T4: V2 低频异步感知线程** | C++ / NPU（仅 Tier S/A） | $2 \sim 4\text{Hz}$ 极低频 | 消费极小缩略图副本，评估肤色/光影并触发 T3 重烘焙 |

### 2. N-API 极简控制面接口表（绝无每帧通信）

| 接口名称 | 调用频率 | 执行方向 | 职责与同步约束 |
| :--- | :--- | :--- | :--- |
| `initEngine(config)` | 启动 1 次 | ArkTS $\rightarrow$ C++ | 创建 `RenderThread`、`OH_NativeImage`，返回 `cameraSurfaceId` 给 Camera Kit |
| `setPreviewSurface(xComponentId)` | 生命周期变更 | ArkTS $\rightarrow$ C++ | 绑定/解绑 `XComponent` 预览窗口并下发 HWC 旋转属性 |
| `updateLutFile(filePath)` | 切换 LUT 时 | ArkTS $\rightarrow$ C++ | 投递至 T3 后台解析 `.cube` 并触发烘焙，通过无锁双缓冲原子生效 |
| `updateColorParams(params)` | 拖动滑杆时 | ArkTS $\rightarrow$ C++ | 更新强度、AgX、减色密度、CAT16、肤色保护，投递 T3 极速重烘焙 |
| `attachRecordSurface(surfaceId, meta)` | 点击录像时 | ArkTS $\rightarrow$ C++ | 将 `AVRecorder` 的 `surfaceId` 转为 `OHNativeWindow` 并切入录像态 |
| `detachRecordSurfaceSync()` | 停止录像时 | ArkTS $\rightarrow$ C++ | **同步屏障**：等待 T2 完成当前帧并安全销毁录制面后返回，确保 `stop()` 零崩溃 |
| `setPreviewPause(paused)` | 切暗屏伴侣时 | ArkTS $\rightarrow$ C++ | 仅用于三脚架可选暗屏伴侣态，暂停预览绘制；常规录制恒为 `false` |
| `captureStyledPhoto(yuvBuffer, outPath)` | 按下快门时 | ArkTS $\rightarrow$ C++ | 投递至 T3 离屏复用同源 Shader 渲染高分照片并异步回调结果 |
| `releaseEngine()` | 退出销毁时 | ArkTS $\rightarrow$ C++ | 按序停止线程、释放所有 NativeWindow、EGL/Vulkan 资源与缓冲池 |

---

## 六、 防失控工程铁律（开发期间每日自检）

1. **算法先行验证铁律**：任何色彩公式改动（AgX、减色、CAT16、四面体），必须先在 `tests/native_color_unit/` 下通过 PC 端像素级测试与耗时压测，再编译进鸿蒙 `.so`。
2. **输入可回放铁律**：`CameraInput` 抽象一层静态图片/本地测试视频注入开关（Mock Input），允许在不举着手机对窗外拍的情况下，在桌面上对同一段标准高反差素材反复调校着色器与能效指标。
3. **双轨机型回归铁律**：涉及硬件能力的任何里程碑，必须在至少 1 台 **Tier S/A 主力旗舰**验证满血能力，并在 1 台 **Tier B 降级机型**验证自动隐藏与降级无崩溃。
4. **单次只动一层的铁律**：调通裸流预览前绝不碰 `.cube`；调通稳定 30 分钟录像前绝不写拨盘动画；V1.0 闭环发布前绝不提前展开 V2.0 的 Vulkan / fMP4 / NPU 代码编写。