# ArkTS + NDK C++ 工程目录结构与核心模块职责说明文档（v5.1 终极定稿对齐版）

> **核心工程原则**：**硬件能力驱动（Capability-Driven），严禁硬编码机型白名单；分层单向依赖，严禁热路径阻塞、严禁编码通路 GPU 旋转列写与隐式拷贝**。
> 
> 1. **10-bit HLG 纯净场景线性高采低出、双底片能效切换与 IDT-LMT-ODT 静态折叠**：V1.0 默认向 Camera Kit 请求 `10-bit BT2020_HLG_LIMIT (P010)` 流（绕开 ISP 8-bit 强锐化与强 LTM 分支，白拿 3 档真实高光细节），同时保留 **“大师 10-bit 高动态 / 极寒 8-bit 超长录”双底片切换项**；在纯 C++ 色彩引擎（零系统依赖，支持 PC 端独立单测）中按 **纯净 Scene-Referred IDT（仅执行 $\text{OETF}_{\text{HLG}}^{-1}$ 场景线性化，严禁叠加显示端正向 OOTF $Y_S^{\gamma-1}$ 防暗部压死与双重过饱和 $\rightarrow$ 真实松下 V-Log 映射 $\rightarrow$ 关键词标准表优先 + 5 锚点嗅探 + 三点抛物线亚网格中灰拐点 $x_{\text{pivot}}$ 与 Möbius 有理自动对齐）$\rightarrow$ LMT（LMS CAT16 白平衡偏置 $\rightarrow$ OKLab 双 LUT 混合 $\rightarrow$ Base/Look 夹心式自然肤色保护 $\rightarrow$ 红枫原色 CCT 双照度暖偏解耦 $\rightarrow$ H-K 减色法染料密度）$\rightarrow$ 可插拔 ODT** 静态折叠为唯一一张 $33^3$ FP16 3D LUT（耗时 $<1.2\text{\ ms}$）。
> 2. **空间域三频段光学重塑、Limited-to-Full 归一化与常驻 L1/L2 缓存亲和**：通过 100% 驻留 GPU L2 Cache 的 **632KB 两级 `R11F_G11F_B10F` 极微统计金字塔（Pass 0A $960\times 540 \rightarrow$ Pass 0B $480\times 270$，Maleoon GPU 实测预算 $<0.5 \sim 0.8\text{\ ms}$）** 提取 Karis 防闪烁物理红晕能量 $H_{\text{scalar}}$、局部均值 $\mu_Y$ 与局部平均绝对偏差 $\sigma_{\text{MAD}}$；在多平面采样入口强制执行 **Limited-to-Full Range 归一化**（杜绝 `BT2020_HLG_LIMIT` 抬黑发灰）；在主渲染 Pass 1 中完成 **径向微柔化 4-Tap 旋转网格解锐 + ISO/对焦距离动态阻尼逆 LTM + Pre-LUT $\cos^4\theta$ 物理暗角 + YUV $r_Y^{0.65}$ 色度恒定缩放 + 单指令指数级 `exp2()` HLG 雅可比导数阻尼红晕 + $33^3$ 无分支四面体查表 + 8KB L1 蓝噪声颗粒（含 $\sigma_{\text{MAD}}$ 视觉掩蔽与关闭颗粒时的 $\pm 0.5\text{\ LSB}$ 防 8-bit 断层微抖动兜底）**；在 Pass 2 中通过 **4-Tap 双线性 Tent 滤波器** 实现零摩尔纹上屏、屏幕旋转适配与 V2.0 纯净 V-Log 录制时的 Assist LUT 实时监看。
> 3. **编码零 GPU 旋转红线、三级零死锁双流、VPE 硬件 CSC、零 `eglMakeCurrent` 切换与双向硬件 Fence 同步**：**Pass 1 编码通路严禁执行 GPU 90 度旋转列写**（全程保持传感器原生横置光栅行序读写，物理方向仅写入 MP4 `tkhd` 旋转矩阵元数据）；预配 `1080p PreviewOutput` + `4K VideoOutput` 双流，通过 **Idle（4K 断电省电 $>70\%$）$\rightarrow$ TouchDown Pre-Warm（4K 零拷贝 Dummy Drain $0\text{\ ms}$ 热启）$\rightarrow$ Recording（1080p Dummy Drain 防 HAL 死锁，单源 4K 唯一驱动）** 状态机，配合 `OH_VideoProcessing`（VPE）硬件流式 CSC、`OH_AVCodec`（`QP_MIN=18, QP_MAX=34`）与 `OHAudio` 无损软膝限幅原声，达成画质、手感与温控续航的行业天花板。

---

## 一、 适用环境、硬件基础约束与机型分级矩阵

本项目的核心差异化深度绑定华为旗舰硬件红利（10-bit HLG 通路、物理可变光圈、红枫原色多光谱传感器、高速 Sensor 读出、Maleoon GPU L1/L2 缓存与 VPE/HEBC 硬件压缩），在工程准入期明确**软件基线、芯片与传感器硬件约束、以及三档机型能力分级**。

### 1. 软件与编译硬基线

* **最低运行系统**：HarmonyOS 6.1.1（API 24）起（满足 Camera Kit 物理光圈、10-bit HLG P010 流、VPE 硬件色彩转换、OH_AVCodec QP 区间控制、OHAudio 无损采集及微秒级快门/ISO 控制基线）。
* **V2.0 旗舰扩展系统**：HarmonyOS 7.0+（API 26+，用于按需探测 `CAMERA_FORMAT_DNG_XDRAW` 线性 RAW 与分布式软总线多机位导演监看能力）。
* **开发工具与架构**：DevEco Studio（Stage 模型）、ArkTS + C++17 NDK（CMake + N-API），**仅编译 `arm64-v8a`**（全面启用 ARM64 NEON 与原生 FP16 指令集，不兼容 32 位架构）。
* **图形后端要求**：OpenGL ES 3.2（强制要求支持 `GL_R11F_G11F_B10F`、`GL_RGBA16F` 3D 纹理、Compute Shader 3.1+ 及 `EGL_ANDROID_native_fence_sync` 双向硬件栅栏）与 Vulkan 1.1+（支持 `VK_OHOS_external_memory`、`VK_FORMAT_B10G11R11_UFLOAT_PACK32` 与 `shaderFloat16`）。

### 2. 目标机型硬件分级与能力约束表

| 分级定位               | 必须具备的硬件基础                                                                                                                                                                                                                                | 代表参考机型（截至 2026 年底）                                                                                                 | 启用能力范围与工程策略                                                                                                                                                                                                                                                                                                                                                                                          |
|:------------------ |:---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |:------------------------------------------------------------------------------------------------------------------ |:---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Tier S（满血基准机）**  | 麒麟旗舰 SoC（Maleoon GPU 完整 FP16/AFBC/HEBC + VPE 硬件引擎）、**连续/十档物理可变光圈**、**红枫原色多光谱镜头**、**LOFIC / 高动态主摄（支持高帧率低果冻读出）**、**1–120Hz LTPO OLED（支持 XDR 高亮激发）**、**侧边智感握姿实体键**、Camera Kit 支持 `1080p + 4K 60fps` 10-bit `P010` (`BT2020_HLG_LIMIT`) 双流预配 | HUAWEI Mate 90 Pro Max / RS、Pura 90 Pro Max / Ultra、Pura 80 Ultra / Pro+、Mate 80 Pro Max / RS 等顶级影像旗舰              | **100% 解锁 V1.0 + V1.1 + V2.0 全部功能**：V1.0 默认启用 **10-bit HLG 纯净场景线性高采低出**（附极寒 8-bit 切换项）、三级零死锁双流（$0\text{\ ms}$ 热启）、632KB L2 两级微金字塔（Pass 0A/0B $<0.8\text{\ ms}$）+ 三频段光学重塑（Pass 1 编码零 GPU 旋转）+ 4-Tap Tent 上屏（Pass 2）、15fps 稀疏直方图录前高光优先测光（Highlight-Weighted AE）、Auto-Motion 录前寻优定光圈/录中物理锁死、红枫 CCT 双照度暖偏解耦、智感实体键半按锁曝光/全按开录、2.35:1 / 65:24 (XPAN) 宽银幕直出、Ultra HDR 胶片抓拍、V2.0 纯净 V-Log 录制 + Assist LUT 监看。 |
| **Tier A（主力推荐旗舰）** | 麒麟旗舰级 SoC、**物理可变光圈（连续或 F1.4–F4.0 十档步进）**、红枫原色摄像头（或旗舰 RYYB 多摄 OIS）、1–120Hz LTPO 屏、支持 10-bit `BT2020_HLG_LIMIT` 4K 30/60fps 稳定采集与 VPE 硬件转换                                                                                                 | HUAWEI Mate 90 / Mate 90 Pro、Mate 80 / Mate 80 Pro、Pura 90 Pro、Pura 80 / Pura 80 Pro、Mate 70 全系、Mate X6 / X7 旗舰折叠屏 | **完整吃透 V1.0 + V1.1 核心体验，V2.0 按硬件探测解锁**：完整启用 **10-bit HLG 高采低出**（及“大师 10-bit / 极寒 8-bit”双底片切换）、双 LUT IDT-LMT-ODT 折叠（含关键词优先 + 亚网格抛物线 Möbius 中灰对齐）、632KB 微金字塔与空间三频段去数码味管线、录前高光优先测光与录中物理光圈/EV/AWB 100% 锁死；无侧边智感实体键机型自动映射音量键/屏幕快门 TouchDown 预热。                                                                                                                                                           |
| **Tier B（基础兼容层）**  | HarmonyOS 6.1.1+（API 24+）、支持 OpenGL ES 3.2（`R11F_G11F_B10F` 与 `RGBA16F`）、Camera Kit 仅支持 8-bit `NV12` (`BT709_LIMIT`) 或无物理可变光圈/无红枫多光谱镜头                                                                                                   | HUAWEI Mate 60 / Pura 70 标准版、Pura 90 标准版（固定光圈）、nova 旗舰系列及主流纯血鸿蒙机型                                                  | **提供“松下 S9 级双 LUT 色彩与空间三频段去数码味”核心体验，自动优雅降级**：若不支持 10-bit P010 输入（或用户开启极寒 8-bit 模式），IDT 自动切换至 **路径 B（8-bit 反 S 曲线 + 二阶连续有理软膝高光脱色虚拟 V-Log 沙盒）**；无物理可变光圈机型自动隐藏光圈环（Auto-Motion 仅联动快门角、陀螺仪运动底线与 ISO，强光提示外挂 ND）；无红枫镜头时读取系统 AWB 估算色温驱动双照度暖偏阻尼；屏蔽 V2.0 10-bit 纯净 V-Log 录制入口。                                                                                                                                 |
| **拦截基线（不支持）**      | API 低于 24、不支持 GLES 3.2 / `R11F_G11F_B10F` / Compute Shader、或无法提供稳定 1080p/4K 硬编与硬件 Fence 同步的老旧终端                                                                                                                                          | 非纯血鸿蒙设备及入门级老旧终端                                                                                                    | 启动阶段由 `CapabilityProbe` 明确拦截并提示硬件不满足要求，不在工程中做破坏架构纯净度的兼容性魔改。                                                                                                                                                                                                                                                                                                                                          |

### 3. 硬件适配架构铁律

* **禁止按型号字符串做分支**：业务层与 NDK 渲染层严禁出现 `if (model == "Mate 90")` 之类硬编码。
* **Phase 0 自适应能力探测与两段式解耦**：启动时由 `CapabilityProbe.ets` 配合 C++ `BufferAuditor` 真实查询 Camera Kit 10-bit P010 双流支持度、高速 Sensor 读出 Profile、物理光圈类型、VPE 硬件 CSC 以及 **Y/UV 双平面视图（含 Limited-to-Full 归一化）vs `samplerExternalOES` 的 HEBC/AFBC 硬件压缩保活路径**，生成只读 `CapabilityMatrix`；再交由 `DeviceTierPolicy.ets` 统一映射为运行时功能开关矩阵（`DeviceTierProfile`），所有 UI 与 C++ 渲染管线只消费该开关矩阵。

---

## 二、 顶层分层架构与依赖关系（DAG 无环约束）

整个工程严格遵循单向依赖（有向无环图），下层模块**绝对禁止**反向引用上层模块；彻底砍掉低 ROI 的 NPU 场景推荐线程，将核心算力聚焦于确定性色彩科学、空间三频段光学重塑与软硬协同零拷贝通路：

```text
+-----------------------------------------------------------------------------------+
| [Layer 1: ArkTS 极简松下 S9 风 UI 与交互层]                                        |
|  ViewfinderPage / DualLutDialWheel / OpticalTextureBar / WhiteBalance2DPad /      |
|  AudioLevelMeter(30fps) / AspectCropOverlay(2.35:1 & 65:24 XPAN) / 双底片能效开关  |
+-----------------------------------------+-----------------------------------------+
                                          | (单向状态绑定，120fps 丝滑交互，只读 DeviceTierProfile)
+-----------------------------------------v-----------------------------------------+
| [Layer 2: ArkTS 相机光学控制与系统协同层]                                          |
|  CapabilityProbe -> DeviceTierPolicy / CameraSessionMgr(10-bit HLG / 8-bit 极寒双流)|
|  ExposureAEController(录前 Y_p99 高光优先测光 + Auto-Motion 光圈录中锁死 + 陀螺仪快门底线)|
|  PrimeLensController / SmartGripKeyHandler / DisplaySyncMgr(LTPO) / ThermalGuard   |
+-----------------------------------------+-----------------------------------------+
                                          | (N-API 控制面 + 轻量级帧光学元数据同步 + 15Hz/30Hz 状态订阅)
+-----------------------------------------v-----------------------------------------+
| [Layer 3: C++ NDK 管线编排、三级双流状态机与音视频硬件直通层]                       |
|  RenderPipelineCoordinator / RenderThread(绑定中核, 0 次 eglMakeCurrent 切换)      |
|  StreamStateController(Idle 4K断电 -> TouchDown 4K DummyDrain -> Record 1080p空消费)|
|  OpticalModulator(ISO/焦段动态解锐&逆LTM调制 + Limited-to-Full & 8/10bit Dither参数)|
|  VpeCscBridge(OH_VideoProcessing) / AvCodecVideoEncoder(QP 18~34, 零GPU旋转) /     |
|  Mp4MuxerSink(写入 tkhd 旋转矩阵 & colr NCLC) / PureCinemaAudio / UltraHdrPacker   |
+-----------------------+-----------------------------------+-----------------------+
                        |                                   |
+-----------------------v-----------------------+ +---------v-----------------------+
| [Layer 4A: 空间三频段 GPU 图形后端抽象层]      | | [Layer 4B: 纯 C++17 色彩科学引擎]|
| IRenderBackend (Gles32Backend / VulkanBackend)| | (零鸿蒙/GL头文件依赖，支持PC单测)|
|  ├─ Pass 0A (960x540: Limit->Full+Karis+d_960)| |  ├─ CubeParser (5锚点嗅探+清洗)  |
|  ├─ Pass 0B (480x270: 9-Tap红晕 + σ_MAD包络)  | |  ├─ MobiusAlign (关键词表优先 +  |
|  ├─ Pass 1  (4K原生行序: 解锐/逆LTM/cos4暗角/ | |  |   5点差分+三点抛物线亚网格拐点)|
|  |   exp2雅可比红晕/四面体/颗粒+0.5LSB微抖动) | |  ├─ CstTransform (纯净HLG逆OETF/ |
|  ├─ Pass 2  (4-Tap Tent上屏+屏幕旋转+监看LUT) | |  |   严禁正向OOTF/VLog/OKLab)    |
|  └─ Pass Hist (15fps 稀疏 Compute Y_p99 统计) | |  ├─ ColorScience (CAT16/夹心肤色/|
|  + 双向硬件 DMA Fence + EGLImage LRU 缓存池   | |  |   红枫CCT双照度解耦/减色密度) |
|                                               | |  └─ LutBaker33 (IDT-LMT-ODT折叠) |
+-----------------------------------------------+ +---------------------------------+
```

## 三、 DevEco Studio 完整工程目录结构（v5.1 对齐版）

```text
RealtimeLutCamera/
├── AppScope/                                 # 应用全局配置（app.json5, 图标, 名称）
├── entry/
│   ├── src/main/
│   │   ├── module.json5                      # 权限声明(CAMERA/MICROPHONE/MEDIA/VIBRATE/GYROSCOPE)与 API 24 基线
│   │   ├── resources/
│   │   │   └── rawfile/
│   │   │       ├── builtin_luts/             # 内置大师胶片配方库（分 Base Log 还原组与 Look 创意风格组）
│   │   │       └── textures/
│   │   │           └── blue_noise_64x64.bin  # 8KB Void-and-Cluster 离线预计算双通道 8-bit 蓝噪声纹理(常驻L1 Cache)
│   │   │
│   │   ├── ets/                              # ========================== ArkTS 层 ==========================
│   │   │   ├── entryability/
│   │   │   │   └── EntryAbility.ets          # 应用生命周期、全屏沉浸式、设备重力方向监听与高刷初始化
│   │   │   ├── model/                        # 纯数据结构与状态模型（无业务逻辑）
│   │   │   │   ├── CapabilityMatrix.ets      # 真机底层能力模型(含10-bit P010双流/高速读出/VPE/HEBC/物理光圈/智感键)
│   │   │   │   ├── DeviceTierProfile.ets     # 硬件分级裁决结果(Tier S/A/B + 10bit高采低出开关 + UI显隐矩阵)
│   │   │   │   ├── LutRecipe.ets             # 松下S9双LUT配方模型(Base+Look槽位/2D白平衡/三频段光学参数/画幅比例)
│   │   │   │   ├── ExposureState.ets         # 快门/ISO/光圈/Y_p99高光分位数/EV偏置/陀螺仪运动态/红枫CCT模型
│   │   │   │   └── RecordConfig.ets          # 【v5.1更新】含“大师10-bit高动态/极寒8-bit长录”底片模式、XPAN/2.35:1分辨率、设备重力旋转角(tkhdAngle)与QP区间配置
│   │   │   ├── camera/                       # Camera Kit 核心封装与光学硬件红利调度
│   │   │   │   ├── CapabilityProbe.ets       # 启动期全镜头 10-bit HLG 双流、高速读出 Profile、光圈与 API 24/26 真实探测
│   │   │   │   ├── DeviceTierPolicy.ets      # 硬件分级裁决器（统一产出 10-bit 高采低出或 8-bit 软膝降级等策略）
│   │   │   │   ├── CameraSessionMgr.ets      # 【v5.1更新】支持“大师 10-bit BT2020_HLG_LIMIT / 极寒 8-bit BT709_LIMIT”双底片切换、1080p+4K 双流预配、三级状态机与录中锁 AWB
│   │   │   │   ├── ExposureAEController.ets  # 录前 Y_p99 高光优先测光 + Auto-Motion 180°快门(录中锁死光圈/EV) + 陀螺仪运动快门底线(1/48s vs 1/100s) + 50/60Hz防频闪
│   │   │   │   ├── PrimeLensController.ets   # 定焦模式（物理锁定单摄，停用多摄平滑变焦预热以切断副摄待机功耗）
│   │   │   │   └── PhotoCaptureCoord.ets     # 同源 10-bit 高分帧捕获与 ISO 21496-1 Ultra HDR (SDR+GainMap) 拍照协调器
│   │   │   ├── recorder/                     # 录像生命周期编排与媒体库落盘
│   │   │   │   ├── VideoRecorderMgr.ets      # 对接 C++ VPE+AVCodec+OHAudio 录制管线状态机(TouchDown预热->锁定tkhd旋转角开录->同步停录)
│   │   │   │   └── MediaAssetSaver.ets       # PhotoAccessHelper 媒体库零拷贝入库、Ultra HDR 封面绑定与 NCLC/tkhd 元数据校验
│   │   │   ├── lut/                          # 双 LUT 资产与松下 LUMIX Lab 式配方生态管理
│   │   │   │   ├── LutRepository.ets         # 双槽位配方持久化（街拍/人像/人文/自然/黑白分类）与内置 8 套大师胶片配方管理
│   │   │   │   ├── LutFileImporter.ets       # 系统 FilePicker 导入外部野生 .cube 与关键词/5锚点类型嗅探结果展示
│   │   │   │   └── RecipeQrCodec.ets         # V1.1 配方二维码打包生成与扫码解析器(含双LUT+光学三频段参数+画幅)
│   │   │   ├── system/                       # 鸿蒙系统级能效、传感器与实体外设协同
│   │   │   │   ├── DisplaySyncMgr.ets        # LTPO 屏幕刷新率精准锁频投票（拨盘滑动 120Hz 满帧，静止取景匹配帧率）
│   │   │   │   ├── SmartGripKeyHandler.ets   # 华为旗舰侧边智感握姿实体键监听（半按锁 AE/AF/光圈/高光EV，全按0延迟开录）
│   │   │   │   ├── GyroMotionMonitor.ets     # @ohos.sensor 陀螺仪角速度方差与重力方向监测（驱动 1/48s vs 1/100s 快门底线及 MP4 tkhd 旋转角）
│   │   │   │   ├── ThermalGuard.ets          # @ohos.resourceschedule.systemload 高危热预警兜底（高温时可提示切换至“极寒 8-bit 长录”模式）
│   │   │   │   └── HapticFeedback.ets        # 拨盘切换、色温滑块、光圈环切换的精密机械棘轮线性马达微震反馈
│   │   │   ├── bridge/                       # N-API 类型安全薄封装与高频/低频通道分离
│   │   │   │   ├── NativeEngineBridge.ets    # 封装 liblutengine.so 控制面指令、帧级光学元数据下发与 15Hz Y_p99 / 30Hz 音频电平订阅
│   │   │   │   └── liblutengine/index.d.ts   # Native 导出接口 TypeScript 严格类型定义
│   │   │   ├── pages/
│   │   │   │   └── ViewfinderPage.ets        # 主取景页（独立无遮挡 XComponent + HWC 扁平叠层 + 快门 TouchDown 预热手势拦截）
│   │   │   └── components/                   # 极简松下 S9 风 120fps 组件（严禁使用 backdropBlur 破坏 HWC）
│   │   │       ├── DualLutDialWheel.ets      # 松下 S9 风格 120fps 底部配方滚轮与 [Base: Log] / [Look: Rec.709] 双槽位抽屉
│   │   │       ├── OpticalTextureBar.ets     # 空间三频段光学质感快调条(解锐/逆LTM反差/红晕/暗角/银盐颗粒[支持0.0纯净微抖动]/高光滚降软肩)
│   │   │       ├── WhiteBalance2DPad.ets     # 松下风格 CIE CAT16 琥珀-蓝(AB) / 绿-品红(GM) 二维色温偏置触控盘
│   │   │       ├── AspectCropOverlay.ets     # 16:9 / 2.35:1 / 65:24 (XPAN) 宽银幕画幅裁切遮罩、变形镜头反挤压、双底片模式切换与斑马纹开关
│   │   │       ├── AudioLevelMeter.ets       # Pure Cinema 30fps 双声道峰值/RMS 实时电平表与外接 USB-C 麦克风指示器
│   │   │       ├── RecordControlBar.ets      # 1Hz 计时器、TouchDown 预热感知快门键、光圈/快门角锁定状态指示与 Ultra HDR 抓拍键
│   │   │       └── TripodDarkOverlay.ets     # 可选三脚架纯黑 OLED 伴侣遮罩
│   │   │
│   │   └── cpp/                              # ========================= NDK C++ 层 =========================
│   │       ├── CMakeLists.txt                # 编译配置（仅 arm64-v8a，开启 -O3 / -march=armv8.2-a+fp16+dotprod / NEON）
│   │       ├── napi/                         # N-API 胶水层（控制面指令 + 轻量级帧光学元数据同步 + 异步状态回报）
│   │       │   ├── napi_init.cpp             # 模块注册入口与 XComponent 生命周期绑定
│   │       │   ├── engine_napi_bridge.cpp    # 控制面与光学参数指令映射（双LUT切换、双底片Range切换、三级状态机、帧ISO/焦距/CCT更新）
│   │       │   └── tsfn_notifier.h/.cpp      # 线程安全异步通知器（15fps Y_p99 高光分位数回报、30fps 音频电平、录制落盘完成回调）
│   │       │
│   │       ├── color/                        # 【独立子库：纯 C++17 确定性色彩引擎，零鸿蒙/GL头文件依赖，100% 支持 PC 单测】
│   │       │   ├── CMakeLists.txt            # 可被 PC 端单元测试直接链接的 STATIC 库
│   │       │   ├── lut_types.h               # 双 LUT 槽位结构、IDT/ODT 模式枚举、轻量机型标定系数 gamma_calib(默认1.0)、BakedLut33(FP16)
│   │       │   ├── cube_parser.h/.cpp        # 完备 .cube 解析器(提取文件名与TITLE头小写元数据) + 5 锚点色彩特征联合嗅探分类器
│   │       │   ├── mobius_align.h/.cpp       # 【v5.1升级】两级精密中灰拐点探测(一级10大官方Log关键词标准表精确匹配 + 二级5点平滑导数&三点抛物线亚网格插值 x_pivot) + Möbius 有理自动对齐
│   │       │   ├── cst_transform.h/.cpp      # 【v5.1修订】纯净 Scene-Referred BT.2100 HLG 逆OETF(严禁乘显示端正向OOTF Y_S^{γ-1}，仅乘线性基准缩放 κ_scale 与可选微标定 γ_calib) / 8-bit 反S曲线+软膝降级 / 官方 V-Log 桥接 / OKLab & OKLCh 正逆变换
│   │       │   ├── color_science.h/.cpp      # LMS CAT16 2D白平衡偏置 / Base-Look 夹心式(Sandwich)马氏距离四次余弦窗自然肤色保护 / 红枫 CCT 双照度暗部暖偏解耦 / H-K 减色法染料密度 / ODT Filmic 高光软肩归白脱色
│   │       │   ├── lut_baker.h/.cpp          # IDT-LMT-ODT 7 步静态管线折叠预烘焙(<1.2ms 生成主 LUT 与 V2.0 纯净 V-Log 监看双 LUT)
│   │       │   └── tetrahedral_ref.h/.cpp    # CPU 标准无分支四面体插值参考实现（用于 PC 端与达芬奇 ΔE < 1.0 像素级比对单测）
│   │       │
│   │       ├── core/                         # NDK 渲染调度、三级零死锁双流状态机、动态光学调制与内存审计
│   │       │   ├── render_pipeline.h/.cpp    # 管线总协调器（统筹双流输入、Pass 0/1/2 渲染、15fps 直方图、VPE/AVCodec 零旋转录制与 Ultra HDR 抓拍）
│   │       │   ├── render_thread.h/.cpp      # 独占渲染线程（QoS/FFRT 绑定中核，单 EGLContext 永久绑定屏幕 Surface，0 次 eglMakeCurrent 切换）
│   │       │   ├── stream_state_machine.h/.cpp # 三级零死锁双流状态机（Idle 4K断电 -> TouchDown 4K DummyDrain 预热 -> Recording 1080p DummyDrain 空消费）
│   │       │   ├── optical_modulator.h/.cpp  # 【v5.1升级】计算 ISO/FocusDistance 动态解锐&逆LTM参数 + 10-bit P010 / 8-bit NV12 Limited-to-Full Range 归一化矩阵 + 指数雅可比衰减率 u_HlgDampRate(8.0) + 8/10-bit 零颗粒微抖动系数 u_DitherScale8Bit
│   │       │   ├── lut_double_buffer.h       # 无锁双缓冲 3D LUT 乒乓交换槽（支撑 120fps 拨盘丝滑切换与参数拖动零卡顿）
│   │       │   ├── buffer_auditor.h/.cpp     # OH_NativeBuffer Usage & Format 审计（强制校验 10-bit P010 / AFBC / HEBC 零 CPU_READ 污染）
│   │       │   └── frame_pacer.h/.cpp        # 相机硬件单调曝光时间戳(cameraPtsNs)精确透传与帧率稳定性监控
│   │       │
│   │       ├── surface/                      # 鸿蒙底层双路图像流输入与多输出靶面管理
│   │       │   ├── camera_dual_input.h/.cpp  # 1080p Preview 与 4K Video 双路 OH_NativeImage 包装、Dummy Drain 即取即还空消费与自适应 Y/UV 平面或 OES 绑定
│   │       │   ├── preview_target.h/.cpp     # XComponent NativeWindow 包装、宽银幕视口映射与 Pass 2 / HWC 屏幕旋转变换下发（与 Pass 1 编码解耦）
│   │       │   └── photo_offscreen.h/.cpp    # 独立后台共享上下文离屏渲染器（输出 10-bit 线性高光与 8-bit SDR 胶片图供 Ultra HDR 封装）
│   │       │
│   │       ├── media/                        # V1.0 鸿蒙硬件 VPE 流式 CSC、AVCodec 零旋转精准控码编码、OHAudio 无损原声与 Ultra HDR 封装
│   │       │   ├── vpe_csc_bridge.h/.cpp     # 封装 OH_VideoProcessing (VPE) 硬件流式色彩转换(RGBA/RGB10A2 -> 带 AFBC 的 NV12/P010 Limited Range)
│   │       │   ├── avcodec_encoder.h/.cpp    # 【v5.1更新】封装 OH_AVCodec 硬件 HEVC 编码器(全程保持传感器原生光栅行序尺寸零 GPU 旋转、50~60Mbps、显式锁定 QP_MIN=18 / QP_MAX=34、支持 XPAN/2.35:1 宽银幕直出)
│   │       │   ├── mp4_muxer_sink.h/.cpp     # 【v5.1更新】封装 OH_AVMuxer 音视频硬件时间戳混流、显式写入 MP4 `tkhd` 物理旋转矩阵(0/90/180/270°)、标准 `colr`(NCLC 1-1-1 或 9-18-9)及胶片配方元数据
│   │       │   ├── pure_cinema_audio.h/.cpp  # 封装 OHAudio (OH_AudioStreamBuilder) 48kHz/24-bit 绕过系统降噪/AGC 原声直采 + -1.0dBFS 数字软膝防爆音限幅器 + AAC-LC 320kbps 编码 + 30fps 双声道电平计算
│   │       │   └── ultra_hdr_packer.h/.cpp   # ISO 21496-1 Ultra HDR 合成器（计算对数 GainMap 增益图并封装鸿蒙原生 XDR 胶片 JPEG 与高动态视频封面）
│   │       │
│   │       ├── gpu/                          # 空间三频段图形后端抽象层（GLES 3.2 与 Vulkan 双后端同一接口）
│   │       │   ├── render_backend.h          # IRenderBackend 纯虚接口定义（统一抽象 Pass 0A/0B、Pass 1 原生行序、Pass 2 旋转上屏、Pass Hist 与双向 Fence 提交）
│   │       │   ├── gles32/                   # V1.0 主力渲染后端
│   │       │   │   ├── egl_context_mgr.h/.cpp      # 单 EGLContext 锁死屏幕 Surface + EGLImage LRU 缓存池 + 双向硬件 DMA Fence (eglWaitSyncKHR / eglDupNativeFenceFDANDROID)
│   │       │   │   ├── micro_pyramid_fbo.h/.cpp    # 632KB L2 常驻两级 R11F_G11F_B10F 统计金字塔 FBO 管理 (960x540 506KB + 480x270 126KB, 实测预算 <0.5~0.8ms)
│   │       │   │   ├── hist_compute_pass.h/.cpp    # 15fps 稀疏 Compute Shader 直方图与 99.5% 分位高光 Y_p99 非阻塞回读器
│   │       │   │   ├── gles32_backend.h/.cpp       # 完整编排 Pass 0A -> Pass 0B -> Pass 1 (4K 原生行序 FBO) -> glFlush 先行送显 VPE -> Pass 2 (Tent 滤波 + 屏幕旋转上屏) -> eglSwapBuffers
│   │       │   │   └── shaders/                    # 【v5.1全面定稿】模块化着色器源码常量
│   │       │   │       ├── shader_pass0a_down960.h # 【v5.1更新】Limited->Full 归一化入口 + 5-Tap 重叠双线性采样 + Karis 逆亮度阻尼防闪烁高光提纯 + 4.0x 初级绝对偏差 d_960
│   │       │   │       ├── shader_pass0b_down480.h # 9-Tap 各向同性高斯扩散(圆度99%) + 两级级联局部平均绝对偏差 sigma_MAD 包络
│   │       │   │       ├── shader_pass1_main4k.h   # 【v5.1更新】严禁GPU旋转纯行序读写 + Limited->Full 归一化 + 径向微柔化 4-Tap 解锐 + ISO自适应逆LTM + Pre-LUT cos^4暗角 + YUV r_Y^0.65 色度恒定缩放 + exp2()单指令指数级雅可比阻尼红晕 + 33^3 四面体查表 + 1920x1080 蓝噪声颗粒与关闭颗粒时的 ±0.5 LSB 防8-bit断层微抖动兜底
│   │       │   │       ├── shader_pass2_tent_blit.h# 4-Tap 双线性 Tent 抗摩尔纹上屏 + 屏幕视口旋转矩阵 + 宽银幕/变形反挤压 + V2.0 纯净 Log 监看 Assist LUT 挂载 + 斑马纹/伪色
│   │       │   │       └── shader_hist_compute.h   # 15fps 稀疏采样亮度直方图 Compute Shader
│   │       │   └── vulkan/                   # Vulkan 高性能后端（实现同一 IRenderBackend 接口）
│   │       │       ├── vk_context.h/.cpp           # VK_OHOS_external_memory 零拷贝导入与 Timeline Semaphore / Fence 同步
│   │       │       └── vk_pipeline_backend.h/.cpp  # 基于 B10G11R11_UFLOAT_PACK32 的三频段渲染与 2x2 单读双写管线
│   │       │
│   │       └── v2_ext/                       # V1.1 / V2.0 进阶扩展模块预留（已彻底移除废弃的 npu_scene_advisor.h）
│   │           ├── lookahead_gyro_ring.h     # V1.1 可选 6 帧 OHNativeWindowBuffer 环形队列前瞻陀螺仪零相位增稳与果冻校正接口
│   │           ├── dsoftbus_director_sink.h  # V2.0 鸿蒙分布式软总线（DSoftBus）超低延迟多机位平板/手表导演监视器与远程调色接口
│   │           └── raw_xdraw_processor.h     # V2.0 面向 API 26+ 的 CAMERA_FORMAT_DNG_XDRAW 线性计算 RAW 显影接口
│   │
│   └── src/ohosTest/                         # 鸿蒙真机仪器化集成测试与 Phase 0 硬核 PoC 排雷套件
│       └── ets/poc_phase0/                   # 【v5.1更新】对应 v5.1 架构书第六章 Phase 0 的 8 项真机硬核 PoC 自动压测脚本
│           ├── Poc1_10BitHlgColorChartPowerTest.ets # 实拍24色卡核验纯净 OETF_HLG^-1 准度(标定 γ_calib 是否保持 1.0) + P010 vs NV12 电流差实测(决定老旗舰双底片默认策略)
│           ├── Poc2_HebcLimitRangeZeroRotTest.ets   # 实测 Y/UV 多平面(含 Limited->Full) vs OES 的 HEBC/AFBC 保活 + Pass 1 编码零 GPU 旋转与 MP4 tkhd 旋转全端播放验证
│           ├── Poc3_MicroPyramidExp2DampTest.ets    # 实测 Maleoon GPU 下 632KB 微金字塔真实耗时(验收红线 <0.8ms) + 四档 ISO 阻尼与 exp2 雅可比衰减率 u_HlgDampRate(8.0) 标定
│           ├── Poc4_DualStreamStressTest.ets        # 连续 500 次快速点按/长按录制，压测 Idle->TouchDown DummyDrain->Record 零死锁与待机省电(>70%)
│           └── Poc6_GrainDitherEncoderQpTest.ets    # 森林高频摇镜 4K60fps 验证 sigma_MAD 掩蔽颗粒与 QP_MAX=34 零丢帧 + 零颗粒模式 ±0.5 LSB 蓝天渐变零 8-bit 断层验证
│
└── tests/
    └── native_color_unit/                    # 【PC 端独立工程】直接链接 entry/src/main/cpp/color（macOS/Windows/Linux 极速编译）
        ├── CMakeLists.txt
        ├── test_cube_5anchor_sniffer.cpp     # 压测野生 .cube 解析与 5 锚点特征分类器鉴别 Base Log / Look 709 准确率(100%)
        ├── test_mobius_subgrid_pinning.cpp   # 【v5.1升级】验证 10 大官方 Log 关键词精确查表 + 无标识野生 LUT 的 5 点平滑导数 & 三点抛物线亚网格插值 x_pivot 零阶梯跳变精度
        ├── test_scene_referred_idt_folding.cpp # 【v5.1升级】验证纯净 Scene-Referred HLG 逆变换(无双重 OOTF 暗部压死)、CAT16、OKLab 双 LUT 混合、夹心肤色、红枫 CCT 解耦与减色密度精度(ΔE < 1.0)
        ├── test_baker_perf.cpp               # 压测 7 步 IDT-LMT-ODT 静态管线折叠预烘焙耗时 (< 1.2ms)
        └── golden_assets/                    # 标准测试图、跨品牌社区 .cube 库与达芬奇参考输出基准图

```

## 四、 核心模块职责矩阵与硬性边界（v5.1 全面对齐）

### 1. ArkTS 侧核心模块职责与防混乱红线

| 模块名                                          | 核心职责（v5.1 架构对齐）                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | 严禁越界的事项（防混乱红线）                                                                                                             |
| -------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| **`CapabilityProbe`**                        | 启动时探测真机全镜头 **10-bit `BT2020_HLG_LIMIT` (`P010`) 双流预配能力**、**高帧率 Sensor 读出 Profile**（压制果冻效应）、物理光圈类型（连续/步进/固定）、红枫原色传感器、VPE 硬件 CSC、侧边智感实体键与 LTPO 支持度，配合 C++ 探测 HEBC/AFBC 最佳采样路径，生成只读 `CapabilityMatrix`。                                                                                                                                                                                                                                                                                                                                | 严禁在代码中硬编码机型名称；严禁假定所有设备均支持 10-bit P010（必须为 Tier B 或老旗舰极寒模式提供 8-bit 软膝降级通道）。                                                 |
| **`DeviceTierPolicy`**                       | 将 `CapabilityMatrix` 裁决为 `Tier S / A / B / Unsupported` 与细粒度功能开关（如 `use10BitHlgSupersample`、`supportsDualBaseplateSwitch`、`hasPhysicalAperture`、`supportsXpanCrop`、`supportsUltraHdr`），统一驱动 UI 显隐与 C++ 管线配置。                                                                                                                                                                                                                                                                                                                        | 严禁各业务或 UI 组件私自拼装硬件判断条件，确保全局降级逻辑唯一出口。                                                                                       |
| **`CameraSessionMgr`**                       | 1. **10-bit HLG 高采低出与双底片切换（v5.1 新增）**：在 Tier S/A 上默认开启“**大师 10-bit 高动态**”（请求 `CAMERA_FORMAT_YCBCR_P010` + `OH_COLORSPACE_BT2020_HLG_LIMIT` 绕开 ISP 强锐化与强 LTM），同时支持用户在专业设置中切换至“**极寒 8-bit 超长录**”（`NV12` + `BT709_LIMIT`）以兼顾老旗舰极限温控；<br>2. **双流预配与三级状态机**：初始化时将 `1080p PreviewOutput` 与 `4K VideoOutput` 一并加入 Session 完成 `CommitConfig`；待机仅启动 1080p（4K `Stop` 硬件断电），手指 `TouchDown` 快门瞬间异步唤醒 4K 流进入 Dummy Drain 预热，正式开录通知 C++ 将 1080p 切入 Dummy Drain 空消费；<br>3. **开录锁死 AWB**：默认开启“开录瞬间 100% 锁死白平衡（或 $\tau=4.0\text{\ s}$ 高阻尼 AWB）”。     | 严禁在待机时常驻运行 4K 流浪费功耗；严禁在启停录制时触发 `CaptureSession` 重建黑屏；严禁在录制态挂起 1080p 流而不执行 Dummy Drain 归还 Buffer（会导致 Camera HAL 队列饥饿死锁）。    |
| **`ExposureAEController`**                   | 1. **录前高光优先测光（Highlight-Weighted AE）**：在取景阶段消费 C++ 每 15fps 回报的 $Y_{\text{p99}}$ 高光分位数，通过 `setExposureBias` 动态压制硬件 EV（默认维持 $-0.3 \sim -1.0\text{\ EV}$ 宁欠勿曝基线，保护 10-bit 高光落入 $[0.72, 0.86]$ 软肩区）；<br>2. **Auto-Motion 与录中 100% 硬件锁死**：取景期联动物理光圈（晴天缩至 $f/4.0$，室内停在 $f/2.0\sim f/2.8$ 最佳微反差档）逼近 $180^\circ$ 快门；**按下录制键（或半按智感键）瞬间，100% 硬件锁死物理光圈叶片、EV 偏置与 LUT 输入比例**；<br>3. **陀螺仪运动状态 $\times$ 快门角底线协同**：结合 `GyroMotionMonitor`，平稳机位/云台完全解锁 $1/48\text{\ s}$ 电影慢快门，检测到步行晃动自动将快门下限平滑抬升至 **$1/100\text{\ s}$**，根除慢快门与硬件 EIS 帧间对齐冲突产生的果冻抖动。 | **严禁在录制过程中动态调整 EV 曝光补偿、切换物理光圈档位或用 Shader 做软件 AGC（会导致画面亮度呼吸抽搐与光圈咔哒声）**；严禁在手持步行晃动时强锁 $1/48\text{\ s}$ 慢快门。                   |
| **`VideoRecorderMgr`**                       | 协调 C++ 侧 `VpeCscBridge` + `AvCodecEncoder` + `PureCinemaAudio` + `Mp4MuxerSink` 的完整生命周期；开录瞬间读取 `GyroMotionMonitor` 的设备物理重力方向（$0^\circ/90^\circ/180^\circ/270^\circ$）下发给 `Mp4MuxerSink` 写入 MP4 `tkhd` 旋转矩阵；支持 `16:9 (3840x2160)`、`2.35:1 (3840x1632)` 与 `65:24 XPAN (3840x1416)` 原生宽银幕裁切直出。                                                                                                                                                                                                                                          | 严禁在竖屏录制时把宽高对调为 `2160x3840` 迫使 GPU 执行 90 度列写旋转；停止录制时必须**先通过同步屏障等待 C++ 完成最后一帧 4K FBO 渲染、VPE 转换与 Fence 归还**，再通知编码器 EOS 与封包落盘。 |
| **`SmartGripKeyHandler` & `DisplaySyncMgr`** | 适配侧边智感握姿按键（半按锁定 AE/AF/光圈/高光 EV，全按 $0\text{\ ms}$ 开录）；滑动底部松下 S9 拨盘时向 LTPO 申请 $120\text{\ Hz}$ 极速响应，静止取景时精准锁频至视频帧率整数倍（24/30/60Hz）。                                                                                                                                                                                                                                                                                                                                                                                                    | 非 LTPO 机型自动按可用刷新率回退；严禁在 60fps 录制时将屏幕刷新率锁在 30Hz。                                                                            |
| **`ViewfinderPage` & 松下风 UI 组件**             | 承载全屏无遮挡 `XComponent`、120fps 双 LUT 配方滚轮、三频段光学质感调节条、2D 白平衡触控盘、65:24 XPAN 遮罩、双底片模式开关与 30fps 双声道电平表。                                                                                                                                                                                                                                                                                                                                                                                                                                    | **严禁使用 `backdropBlur`、全屏半透明遮罩或复杂圆角裁剪 `XComponent`**，死保 DPU HWC 硬件合成直通；录制期间自动锁死高光滚降膝点 $T_{\text{knee}}$ 等易引发闪烁的滑杆。          |

---

### 2. NDK C++ 侧核心模块职责与防混乱红线（v5.1 首席架构师排雷定稿）

| 模块名                                                                        | 核心职责（v5.1 架构对齐）                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | 严禁越界的事项（防混乱红线）                                                                                                                                                                                                                                             |
| -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`color/`（纯 C++17 色彩引擎静态库）**                                              | 执行 **IDT-LMT-ODT 7 步静态管线折叠预烘焙（$<1.2\text{\ ms}$）**：<br>1. **纯净 Scene-Referred IDT（v5.1 修订）**：对已完成 Limited-to-Full 归一化的 10-bit HLG 信号仅执行 $\text{OETF}_{\text{HLG}}^{-1}$ 场景线性化并乘以线性曝光基准缩放 $\kappa_{\text{scale}}$（可选微标定 $\gamma_{\text{calib}} \in [0.95, 1.05]$，默认严格为 $1.0$；或走 8-bit 反 S 曲线 + 有理软膝降级）$\rightarrow$ LMS CAT16 2D 白平衡偏置 $\rightarrow$ **两级精密中灰拐点自动对齐**（一级优先扫描文件名/`TITLE` 命中 10 大官方 Log 标准中灰表；二级对未知野生 LUT 采用 **5 点中心平滑导数 + 三点抛物线亚网格极值插值** 求连续 $x_{\text{pivot}}$，再经 Möbius 有理映射对齐）；<br>2. **LMT**：Base LUT 查表与 OKLab 感知均匀混合 $\rightarrow$ Look LUT 查表 $\rightarrow$ **红枫 CCT 双照度暗部暖偏解耦 ($\lambda_{\text{warm\_damp}}$)** $\rightarrow$ **夹心式（Sandwich）自然肤色保护**（OKLCh 马氏距离 + $C^2$ 四次余弦窗回退色相/色度，100% 保留 $L_{\text{look}}$ 光影反差）$\rightarrow$ **H-K 减色法染料密度**；<br>3. **可插拔 ODT**：V1.0 Rec.709 Filmic 软肩归白脱色 / V2.0 Rec.2020 HLG 或纯净 V-Log 直出。                  | **【v5.1 数学红线】严禁在步骤 1 HLG 逆转换后叠加显示端正向 OOTF（即严禁乘以 $Y_S^{\gamma_{\text{sys}}-1}, \gamma_{\text{sys}} \approx 1.2$），否则会导致暗部压死与双重过饱和**；<br>**【v5.1 精度红线】严禁仅用离散整数网格索引求中灰拐点（会产生 $0.03125$ 量化阶梯跳变，必须使用关键词表 + 三点抛物线亚网格插值）**；<br>严禁引入任何鸿蒙 NDK、EGL、GLES 或 Vulkan 头文件。 |
| **`StreamStateController` & `CameraDualInput`**                            | 维护 `1080p Preview` 与 `4K Video` 双路 `OH_NativeImage` 的 **三级零死锁状态机**：<br>- `IDLE`：仅消费 1080p 纹理送入 Pass 0/1；<br>- `TOUCH_DOWN_PREWARM`：4K 流启动，CPU 回调执行 **零拷贝 Dummy Drain（`Acquire` 后立即 `ReleaseNativeWindowBuffer`，耗时 $<0.01\text{\ ms}$）**；<br>- `RECORDING`：反过来将 **1080p 流切入 Dummy Drain 空消费**（维持 HAL 队列畅通防死锁），全管线 **100% 由同一帧 4K 纹理唯一驱动**（彻底根除双流半帧错位残影与 EIS 防抖视差）。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 严禁在录制态同时对 1080p 和 4K 两路流跑 GPU 渲染；严禁在任何状态下停止归还已启动 Output 的 Buffer。                                                                                                                                                                                          |
| **`MicroPyramidFbo` & `Gles32Backend` (Pass 0A/0B)**                       | 维护 100% 常驻 GPU L2 Cache 的 **632KB 两级 `R11F_G11F_B10F`（32-bit 无符号浮点）极微统计金字塔**（Maleoon GPU 实测预算 $<0.5 \sim 0.8\text{\ ms}$）：<br>- **Pass 0A ($960\times 540$, 506KB)**：输入侧先执行 **Limited-to-Full Range 归一化**（10-bit P010 Limit 为 `YScale=1023/876, YOffset=-64/876`）$\rightarrow$ 5-Tap 重叠双线性采样 + **Karis 逆亮度阻尼加权**（根除高光点运镜频闪 Fireflies）提取 $H_{960}$、均值 $Y_{960}$、并在 FP32 寄存器内直接计算预乘 $4.0\times$ 的初级绝对偏差 $d_{960}$；<br>- **Pass 0B ($480\times 270$, 126KB)**：9-Tap 各向同性高斯扩散（99% 圆度，等效 4K 下 $32\sim 60\text{\ px}$ 物理红晕能量 $H_{\text{scalar}}$）、中低频均值 $\mu_Y$ 与 **两级级联局部平均绝对偏差包络 $\sigma_{\text{MAD}}$**。                                                                                                                                                                                                                                                                     | **【v5.1 Range 红线】严禁在多平面采样 `BT2020_HLG_LIMIT` / `BT709_LIMIT` 时漏掉 Limited-to-Full 归一化（会导致黑位抬升发灰与对比度塌陷）**；<br>严禁使用 `RGBA16F` 浪费双倍带宽；严禁采用二阶矩相减 $\mu_{Y^2}-\mu_Y^2$ 计算方差（必须使用 FP32 寄存器预相减的 $\sigma_{\text{MAD}}$）。                                             |
| **`Gles32Backend` (Pass 1 主渲染 & Pass 2 Tent 上屏)**                          | - **Pass 1 (4K 原生行序主渲染)**：执行 **Limited-to-Full 归一化中心采样 + 100% 命中同一 L1 Cache Block 的 4-Tap 旋转网格微偏移采样** $\rightarrow$ **径向光学边缘微柔化解锐 $k_{\text{desharp}}(r)$** $\rightarrow$ **一阶单调软饱和 $\times$ 二阶巴特沃斯平顶门控 $\times$ ISO/焦段动态阻尼逆 LTM** $\rightarrow$ **Pre-LUT $\cos^4\theta$ 物理渐晕暗角** $\rightarrow$ **YUV 空间 $r_Y^{0.65}$ 色度恒定缩放**（0 色相偏移）$\rightarrow$ **单指令指数级 `exp2(-u_HlgDampRate * max(0, Y - 0.45))` HLG 雅可比导数阻尼注入物理红晕**（精确匹配 HLG 高光约 $16\times$ 导数衰减，根除高光岩浆红边）$\rightarrow$ **$33^3$ FP16 无分支四面体查表** $\rightarrow$ **8KB L1 蓝噪声银盐颗粒（开启颗粒走 $1920\times 1080$ 团簇坐标 + $\sigma_{\text{MAD}}$ 视觉掩蔽；关闭颗粒时自动切换至原生 4K 坐标施加 `u_DitherScale8Bit` $\pm 0.5\text{\ LSB}$ 防 8-bit 断层微抖动兜底）**；<br>- **Pass 2 (上屏 Blit)**：采用 **4-Tap 双线性 Tent 滤波器**（偏移 $\pm 0.75$ 纹素覆盖 $4\times 4$ 源像素）彻底消除非整数倍视口砖墙摩尔纹，同时在此 Pass 顶点矩阵（或 HWC 属性）完成屏幕旋转方向适配，并在 V2.0 纯净 V-Log 录制时挂载 Assist LUT 供屏幕实时监看。 | **【v5.1 微架构红线】Pass 1 编码渲染严禁执行 GPU 90 度旋转列写（必须全程保持传感器原生横置光栅行序读写，杜绝打穿 L2 Cache 行与 LPDDR5 分页导致写带宽能耗暴涨 30% ∼ 50%）**；<br>**【v5.1 红晕与防断层红线】严禁继续使用衰减不足的多项式近似阻尼红晕（必须用 `exp2` 指数阻尼）；严禁在 `u_sigma_grain == 0.0` 时完全关闭蓝噪声抖动导致 8-bit 天空出现色带**。                         |
| **`EglContextMgr`（零 `eglMakeCurrent` 与双向 Fence）**                          | 主渲染线程唯一 `EGLContext` **永久绑定屏幕 `Surface_Screen`（全程 0 次 `eglMakeCurrent` 切换）**；录制态通过 `OH_NativeWindow_NativeWindowRequestBuffer` 向 VPE 输入窗口借出 4K 原生行序 Buffer，导入 `releaseFenceFd`（`eglWaitSyncKHR` GPU 硬件等待，CPU 0 阻塞），通过 **LRU 缓存池** 复用 `EGLImage` 挂载至 `m_fbo4K` 渲染 Pass 1；渲染完立即创建 `gpuFence` 并调用 `glFlush()` 导出 `acquireFenceFd` **先行提交给 VPE/编码器（与屏幕 `eglSwapBuffers` 的 VSync 等待彻底解耦）**。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | **严禁在每帧渲染中调用 `eglMakeCurrent` 在两个 `EGLSurface` 间来回切换**；**严禁在将 `releaseFenceFd` 移交 `eglCreateSyncKHR` 或将 `acquireFenceFd` 移交 `FlushBuffer` 后手动调用 `close(fd)`（会导致 Double-Close 崩溃）**。                                                                        |
| **`VpeCscBridge` & `AvCodecEncoder` & `Mp4MuxerSink` & `PureCinemaAudio`** | 1. **VPE 硬件流式 CSC**：调用 `OH_VideoProcessing` 将 Pass 1 输出的 4K 原生行序 Buffer 零拷贝硬件转换为带 AFBC/HEBC 的 `NV12 / P010`（Limited Range）并直连 `OH_AVCodec`；<br>2. **编码防涂抹、防爆码率与 `tkhd` 零旋转封装**：4K 30fps 设定 $50\sim 60\text{\ Mbps}$，显式锁定 **`QP_MIN = 18, QP_MAX = 34`**；由 `Mp4MuxerSink` 写入标准 MP4 `colr`（NCLC `1-1-1` 或 `9-18-9`）与 **`tkhd` 物理旋转矩阵元数据（$0^\circ/90^\circ/180^\circ/270^\circ$）**；<br>3. **Pure Cinema 无损原声**：基于 `OH_AudioStreamBuilder` 绕过系统通信级 AI 降噪与激进 AGC，直采 `48kHz / 24-bit` 双声道原声，植入 **$-1.0\text{\ dBFS}$ 数字软膝限幅器** 防爆音，编码为 **320kbps AAC-LC**。                                                                                                                                                                                                                                                                                                                      | 严禁将 `QP_MAX` 死锁在 28 以下（极端复杂运动场景会触发瞬时码率突破 180Mbps 导致硬件丢帧）；严禁漏写 MP4 `tkhd` 旋转矩阵或 `colr` 色彩原子。                                                                                                                                                                |

---

## 五、 线程模型与 N-API 控制面/元数据契约（v5.1 极简三线程隔离）

v5.1 架构收敛为职责极其纯粹的**三线程 + 硬件音频回调隔离模型**，确保超大核深度休眠、UI 120fps 满帧与录制零掉帧：

### 1. 极简三线程 + 音频实时回调模型

| 线程主体                                              | 调度特征与核绑定                                             | 核心职责与允许执行的操作                                                                                                                                                                                                                                                                                                                                                             |
| ------------------------------------------------- | ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **T1: ArkTS UI 与相机状态机主线程**                        | 交互与 VSync 驱动（滑动拨盘时 120Hz）                            | 极简松下风 UI 渲染、Camera Kit 双流预配与三级状态切换（含大师 10-bit / 极寒 8-bit 底片切换）、消费 15fps $Y_{\text{p99}}$ 驱动录前高光优先 AE、监听陀螺仪运动状态/重力旋转角与侧边智感实体键、下发 N-API 控制指令。                                                                                                                                                                                                                              |
| **T2: Native 渲染与硬件 Fence 编排主线程 (`RenderThread`)** | `OH_NativeImage` 帧可用事件驱动，QoS 绑定中核，单 `EGLContext` 零切换 | 执行三级双流消费（含 Dummy Drain）、提交 Pass 0A/0B（632KB 微金字塔 $<0.8\text{\ ms}$）$\rightarrow$ Pass 1（4K 原生行序主渲染，零 GPU 旋转）$\rightarrow$ 先行 `glFlush` + `FlushBuffer` 送显 VPE/编码器 $\rightarrow$ Pass 2（4-Tap Tent + 屏幕方向矩阵上屏）$\rightarrow$ `eglSwapBuffers`；每 4 帧触发 1 次稀疏直方图 Compute Shader 非阻塞回读 $Y_{\text{p99}}$。<br>**【红线】录制热路径内严禁 `new / malloc`、文件 I/O、字符串拼接、GPU 90 度旋转列写或同步阻塞等待。** |
| **T3: 色彩折叠烘焙与 Ultra HDR 离屏工作线程 (`WorkerThread`)** | 按需条件变量唤醒，平时 0% CPU 挂起                                | 异步读取解析 `.cube`（关键词标准表优先 + 5 锚点嗅探 + 三点抛物线亚网格中灰拐点计算）、执行 $<1.2\text{\ ms}$ 的 7 步纯净 Scene-Referred IDT-LMT-ODT 静态管线折叠预烘焙并写入 `LutDoubleBuffer` 后台槽位；按快门拍照时在独立共享 Context 离屏渲染并打包 **ISO 21496-1 Ultra HDR JPEG**。                                                                                                                                                               |
| **TA: OHAudio 实时音频采集回调线程 (`AudioCallback`)**      | 系统实时音频高优调度                                           | 执行 `48kHz / 24-bit` PCM 零分配环形读取、$-1.0\text{\ dBFS}$ 数字软膝防爆音限幅、送入 `OH_AVCodec` AAC-LC 320kbps 硬件编码队列，并以 30Hz 原子更新双声道峰值/RMS 电平。                                                                                                                                                                                                                                            |

---

### 2. N-API 接口契约表（控制面 + 轻量级帧光学元数据）

| 接口名称                                                   | 调用时机 / 频率                       | 执行方向                    | 职责与同步约束                                                                                                                                                                                                                |
| ------------------------------------------------------ | ------------------------------- | ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `initEngine(capabilityConfig)`                         | 启动 1 次                          | ArkTS $\rightarrow$ C++ | 创建 `RenderThread`、加载 8KB 蓝噪声至 L1、分配 632KB 微金字塔 FBO、创建 `1080p Preview` 与 `4K Video` 双路 `OH_NativeImage`，返回 `{ previewSurfaceId, video4KSurfaceId }` 供 Camera Kit 预配 Session。                                            |
| `setBaseplateMode(is10BitHlg, isLimitRange)`           | 启动或切换“大师10-bit / 极寒8-bit”时      | ArkTS $\rightarrow$ C++ | 更新 `OpticalModulator` 的 **Limited-to-Full Range 归一化 Uniform 参数**（`u_YRangeScaleOffset`, `u_UVRangeCenterScale`）与微抖动步长 `u_DitherScale8Bit`，并通知 T3 切换 IDT 路径 A（10-bit HLG 纯净逆 OETF）或路径 B（8-bit 反 S 曲线 + 软膝）重烘焙。          |
| `setStreamState(state, recordConfig)`                  | 快门 `TouchDown` / `TouchUp` / 停录 | ArkTS $\rightarrow$ C++ | 驱动三级零死锁状态机切换：`IDLE`（仅 1080p）$\rightarrow$ `TOUCH_DOWN_PREWARM`（4K 启动并执行零拷贝 Dummy Drain）$\rightarrow$ `RECORDING`（1080p 切入 Dummy Drain，锁定设备重力角写入 MP4 `tkhd` 旋转矩阵，4K 原生行序唯一驱动 Pass 0/1/2 并开启 VPE+AVCodec+OHAudio）。       |
| `updateDualLutRecipe(recipeConfig)`                    | 切换配方 / 导入 `.cube` / 调混合度或白平衡时   | ArkTS $\rightarrow$ C++ | 投递至 T3 工作线程执行关键词/5 锚点嗅探、亚网格抛物线 Möbius 拐点对齐与 7 步 IDT-LMT-ODT 折叠烘焙（$<1.2\text{\ ms}$），通过 `LutDoubleBuffer` 无锁双缓冲原子生效，UI 保持 120fps 零卡顿。                                                                                   |
| `updateOpticalTextureParams(params)`                   | 拖动解锐/逆LTM/红晕/暗角/颗粒滑杆时           | ArkTS $\rightarrow$ C++ | 原子更新 Uniform 配置（当 `sigma_grain == 0.0` 时 Shader 自动无缝切入 $\pm 0.5\text{\ LSB}$ 蓝噪声防 8-bit 断层微抖动；若调整了高光软肩膝点 $T_{\text{knee}}$ 或减色密度，同时唤醒 T3 极速重烘焙 3D LUT；录制期间锁定 $T_{\text{knee}}$）。                                       |
| `updateFrameOpticalMeta(iso, focusDistM, cctK, isRec)` | Camera `CaptureResult` 回调更新时    | ArkTS $\rightarrow$ C++ | 极轻量无锁原子写入当前帧真实 `ISO`、`FocusDistance` 与环境色温 `CCT`：由 `OpticalModulator` 动态计算 $k_{\text{desharp\_iso}}, k_{\text{body\_iso}}, Y_{\text{floor\_iso}}$（高感自动压制 3DNR 噪块放大，人像近焦微柔化）；取景期若 `CCT` 显著变化则触发双照度暖偏阻尼更新（开录瞬间 100% 锁死）。 |
| `detachRecordPipelineSync()`                           | 点击停止录像时                         | ArkTS $\rightarrow$ C++ | **同步屏障**：等待 T2 完成当前 4K 帧渲染与 `FlushBuffer(acquireFenceFd)`、停止 `OHAudio` 采集、等待 VPE 与 `OH_AVCodec` 刷出尾帧并由 `Mp4MuxerSink` 写完 MP4 `tkhd` / `colr` / `moov` 原子后安全返回。                                                         |
| `captureUltraHdrPhoto(inputBuffer, outPath)`           | 按下拍照键或截取视频封面时                   | ArkTS $\rightarrow$ C++ | 投递至 T3 离屏渲染 8-bit SDR 胶片成片与 10-bit 线性高光对数 GainMap，封装输出鸿蒙原生 **ISO 21496-1 Ultra HDR JPEG**。                                                                                                                             |
| `registerEngineTelemetryCallback(cb)`                  | 启动注册 1 次                        | C++ $\rightarrow$ ArkTS | 通过 `tsfn_notifier` 以 **15Hz** 回报稀疏直方图高光分位数 `yP99`（供 `ExposureAEController` 执行录前高光优先测光），以 **30Hz** 回报双声道峰值/RMS 音频电平（驱动 `AudioLevelMeter`）。                                                                              |
| `releaseEngine()`                                      | 退出销毁时                           | ArkTS $\rightarrow$ C++ | 按序停止线程、释放所有 `OHNativeWindow`、VPE/AVCodec/OHAudio 实例、`EGLImage` 缓存池与 GPU 纹理资源。                                                                                                                                          |

---

## 六、 防失控工程铁律（v5.1 开发期间每日自检）

1. **Phase 0 真机排雷先行铁律**：在展开完整 UI 开发前，必须在真机跑通 `src/ohosTest/ets/poc_phase0/` 下的 8 项基准测试，用实测数据锁定：
   
   - 实拍 24 色卡核验纯净 $\text{OETF}_{\text{HLG}}^{-1}$ 场景线性还原准度（决定 $\gamma_{\text{calib}}$ 保持 $1.0$），以及 10-bit `P010` vs 8-bit `NV12` 的稳态电流差（若老旗舰差值 $>200\sim 300\text{\ mA}$ 则引导启用“极寒 8-bit”切换）；
   
   - Maleoon GPU 下 Y/UV 多平面（含 Limited-to-Full 归一化）vs `samplerExternalOES` 的 HEBC/AFBC 压缩保活路径，以及 632KB 微金字塔真实耗时（验收红线 **$<0.8\text{\ ms}$**）；
   
   - Pass 1 原生行序零 GPU 旋转编码 + MP4 `tkhd` 旋转矩阵全端播放方向验证，以及连续 500 次启停三级双流零死锁。

2. **色彩算法 PC 单测先行铁律**：任何涉及 `cpp/color/` 的数学改动（纯净 HLG 逆变换、关键词表 + 三点抛物线亚网格 Möbius 中灰对齐、CAT16、OKLab 双 LUT 混合、夹心式肤色保护、红枫 CCT 双照度暖偏阻尼、H-K 减色密度、四面体插值），必须先在 `tests/native_color_unit/` 下通过 20 款跨品牌/野生 `.cube` 的亚网格曝光对齐测试、达芬奇基准图 $\Delta E < 1.0$ 像素比对与 $<1.2\text{\ ms}$ 烘焙耗时压测，再编译进鸿蒙 `.so`。

3. **Fence 与 Buffer 所有权严苛审计铁律**：
   
   - 凡是传入 `eglCreateSyncKHR(..., EGL_SYNC_NATIVE_FENCE_ANDROID, ...)` 成功的 `releaseFenceFd`，以及传入 `OH_NativeWindow_NativeWindowFlushBuffer` 的 `acquireFenceFd`，所有权均已移交底层驱动，**C++ 代码中绝对禁止再次手动调用 `close(fd)`**；
   
   - `BufferAuditor` 在 Debug 模式下强制拦截任何在主渲染与 VPE 通路中混入 `NATIVEBUFFER_USAGE_CPU_READ` 标志的操作，以及拦截任何试图在 Pass 1 编码 FBO 中将宽高旋转对调的操作，100% 死保 AFBC/HEBC 硬件块压缩与光栅行序写入带宽。

4. **录中零跳变铁律**：按下录制键瞬间，物理光圈档位、硬件 EV 曝光补偿偏置、AWB 白平衡锚点、红枫 CCT 暖偏阻尼系数、ODT 高光软肩膝点 $T_{\text{knee}}$ 与 MP4 `tkhd` 旋转角 **100% 硬件/算法锁死**，严禁在录制期间触发任何导致画面亮度抽搐或色温突变的阶跃调节。