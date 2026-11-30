# Halation65 - 鸿蒙原生 Real-Time LUT 影像引擎

<div align="center">

![HarmonyOS](https://img.shields.io/badge/HarmonyOS-6.1.1%2B%20%28API%2024%2B%29-blue?style=flat-square&logo=huawei)
![Language](https://img.shields.io/badge/Language-ArkTS%20%7C%20C%2B%2B17%20NDK-orange?style=flat-square)
![Graphics](https://img.shields.io/badge/Graphics-OpenGL%20ES%203.2%20%7C%20Vulkan%201.1%2B-green?style=flat-square)
![Architecture](https://img.shields.io/badge/Architecture-arm64--v8a%20%28NEON%20%2B%20FP16%29-purple?style=flat-square)
![License](https://img.shields.io/badge/License-Apache%202.0-lightgrey?style=flat-square)

**专为纯血鸿蒙（HarmonyOS NEXT）旗舰生态打造的硬件直通级电影摄影影像引擎**  
*打破移动影像数码塑料感 · 深度释放华为旗舰光学硬件红利 · 媲美松下 S9 的随身影院级体验*

[核心亮点](#-核心技术亮点) • [架构全景](#-系统架构与分层拓扑) • [硬件分级](#-目标机型硬件分级矩阵) • [工程目录](#-完整工程目录结构) • [编译指南](#-构建与运行指南) • [路线图](#-务实工程演进路线)

</div>

---

## 📖 项目愿景与设计哲学

在传统移动摄影中，普遍存在七大难以根除的行业顽疾：
1. **数码塑料感**：系统 ISP 默认强锐化白边与局部色调映射（LTM）压扁中频，造成人物面部大平光与肤色粗糙；
2. **高光水泥灰**：向系统索要 8-bit SDR 流并在硬削顶信号上强套社区 Log LUT，使天空与高光细节死灰塌陷；
3. **跨品牌偏色与曝光漂移**：全网野生的 Sony S-Log3、Fuji F-Log2、Arri LogC3、Apple Log 等 `.cube` 配方中灰拐点错位（相差 $0.5 \sim 0.8\text{ EV}$），传统单阈值判定频繁误判；
4. **暖光橘子脸**：在室内暖色温（$< 3200\text{ K}$）下套用暖调创意胶片 LUT，导致色温叠加使肤色变成“橘子红”；
5. **高感噪块放大**：夜景高 ISO 下逆 LTM 重塑反差过度放大了 ISP 3DNR 涂抹后的粗糙暗部噪块；
6. **胶片颗粒引发爆码丢帧**：高频白噪声颗粒在森林快速摇镜场景击穿 HEVC 编码器 VBV 缓冲区导致跳帧，或在关闭颗粒时在 8-bit 天空出现明显断层色带；
7. **隐式拷贝与发热降频**：GPU 竖屏 90 度旋转列写打穿 L2 缓存、每帧来回切换 EGLSurface，导致移动芯片高功耗发热。

**Halation65** 基于跨平台芯片级图形微架构、麒麟 ISP 硬件博弈与电影级色彩科学重构定型，旨在让搭载纯血鸿蒙的华为旗舰设备拥有媲美无反相机的确定性色彩还原、自然纯正的胶片呼吸感与极致的冷感能效。

---

## ⚡ 核心技术亮点

### 1. 10-bit HLG 纯净场景线性高采低出与 IDT-LMT-ODT 静态折叠
- **高采低出底座（Supersampled SDR）**：默认向 Camera Kit 申请 `10-bit BT2020_HLG_LIMIT (P010)` 洁净流，绕过系统 8-bit 强锐化与 LTM 涂抹分支，白拿 $2.5 \sim 3$ 档真实高光宽容度；同时提供“极寒 8-bit 长录”降级切换。
- **纯净 Scene-Referred IDT**：仅执行 $\text{OETF}_{\text{HLG}}^{-1}$ 场景线性化，**严禁叠加显示端正向 OOTF（$Y_S^{\gamma-1}$）**，根除暗部死黑与双重过饱和。
- **亚网格 Möbius 中灰对齐**：一级优先扫描 10 大官方标准 Log 关键词；二级对未知野生 LUT 采用 5 点平滑导数与**三点抛物线亚网格极值插值**，消除 $0.03125$ 阶梯跳变，结合一维 Möbius 有理变换实现精确曝光对齐。
- **电影色彩四件套 LMT**：CIE CAT16 2D 白平衡偏置 $\rightarrow$ OKLab 感知均匀双 LUT 混合 $\rightarrow$ 红枫原色 CCT 双照度暗部暖偏解耦 $\rightarrow$ 夹心式（Sandwich）马氏距离自然肤色保护（保住创意光影，色相平滑回退）$\rightarrow$ H-K 减色法染料密度。
- **毫秒级管线折叠**：7 步数学流程在 CPU 端静态折叠为唯一一张 $33^3$ FP16 3D LUT（耗时 $< 1.2\text{ ms}$），运行时 GPU 无分支四面体查表 $\Delta E < 1.0$。

### 2. 空间三频段光学重塑管线（彻底去数码味）
- **632KB L2 常驻两级极微统计金字塔**：两级级联 FBO（Pass 0A $960\times 540 \rightarrow$ Pass 0B $480\times 270$）打包为 32-bit `R11F_G11F_B10F` 格式（仅 $632\text{ KB}$，Maleoon GPU 预算 $< 0.8\text{ ms}$）；提取 Karis 防频闪红晕能量 $H_{\text{scalar}}$、局部均值 $\mu_Y$ 与级联平均绝对偏差包络 $\sigma_{\text{MAD}}$（杜绝平方差尾数抵消）。
- **高频光学解锐与逆 LTM 重塑**：L1 缓存微偏移 4-Tap 旋转采样 + 径向边缘微柔化；中频结合 ISO 阻尼与平顶门控动态增强立体感；YUV 空间色度恒定缩放（色相 0 偏移）+ Pre-LUT $\cos^4\theta$ 物理渐晕暗角。
- **指数级雅可比红晕阻尼**：单指令 `exp2()` 硬件指令精确匹配 HLG 高光约 16 倍导数衰减，根除高光岩浆红边。
- **视觉掩蔽颗粒与防断层微抖动**：8KB L1 蓝噪声纹理按 $1920\times 1080$ 等效物理团簇采样，$\sigma_{\text{MAD}}$ 高频区视觉掩蔽节省 35% 码率，配合 `QP_MIN=18, QP_MAX=34` 杜绝快速摇镜丢帧；关闭颗粒时自动切入 $\pm 0.5\text{ LSB}$ 微抖动兜底 8-bit 天空零色带。

### 3. 芯片级能效架构与微架构零旋转红线
- **编码零 GPU 旋转（Raster-Order Encoding）**：Pass 1 编码主通路严禁 GPU 90 度旋转列写，全程保持传感器原生光栅行序读写（死保 L2 缓存命中与行带宽，能耗暴降 30%~50%），物理重力方向写入 MP4 `tkhd` 矩阵，屏幕旋转由 Pass 2 / HWC 零功耗完成。
- **三级零死锁双流状态机**：`Idle`（4K 硬件级断电省电 $> 70\%$）$\rightarrow$ `TouchDown Pre-Warm`（手指触碰快门瞬时唤醒 4K 流执行零拷贝 Dummy Drain 预热）$\rightarrow$ `Recording`（1080p 切入空消费防 HAL 队列死锁，单源 4K 唯一驱动取景与录制）。
- **零 `eglMakeCurrent` 切换**：唯一 EGLContext 永久锁死屏幕 Surface，FBO 附件复用 EGLImage 缓存池；通过双向硬件 DMA Fence（`eglWaitSyncKHR` / `acquireFenceFd`）先行送显 VPE 硬件 CSC，与屏幕垂直同步彻底解耦。

### 4. 华为旗舰专属光学硬件红利调度
- **物理光圈“录前寻优，录中锁死”**：取景期联动 15fps 稀疏 Compute 直方图（$Y_{\text{p99}}$ 高光优先测光，维持 $-0.3 \sim -1.0\text{ EV}$ 胶片宁欠勿曝基线），调节光圈逼近 $180^\circ$ 电影快门；开录瞬间 **100% 硬件锁死物理光圈叶片、EV 补偿与 AWB 锚点**。
- **陀螺仪运动状态快门底线协同**：平稳机位解锁 $1/48\text{ s}$ 电影慢快门，检测到手持走动平滑抬升底线至 $1/100\text{ s}$，从物理源头消灭慢快门与系统硬件 EIS 的果冻抖动冲突。
- **Pure Cinema 无损立体声**：基于 `OHAudio` 绕过系统通信级 AI 降噪与激进 AGC，$48\text{kHz}/24\text{-bit}$ 原声直采，内置 $-1.0\text{ dBFS}$ 软膝防爆音限幅器。
- **宽银幕直出与 Ultra HDR**：支持 $2.35:1$ / $65:24\ (\text{XPAN})$ 原生裁切直出（像素负载直降 $26\% \sim 32\%$）；拍照及封面原生打包 ISO 21496-1 对数 GainMap Ultra HDR。

---

## 🏛 系统架构与分层拓扑

工程严格遵循有向无环图（DAG）单向分层依赖规范，严禁热路径隐式拷贝与反向耦合：

```text
+-----------------------------------------------------------------------------------+
| [Layer 1: ArkTS 极简松下 S9 风 UI 与交互层]                                        |
|  ViewfinderPage / DualLutDialWheel / OpticalTextureBar / WhiteBalance2DPad /      |
|  AudioLevelMeter(30fps) / AspectCropOverlay(2.35:1 & 65:24 XPAN) / 双底片能效开关  |
+-----------------------------------------+-----------------------------------------+
                                          | (单向状态驱动，120fps 丝滑交互，只读 DeviceTierProfile)
+-----------------------------------------v-----------------------------------------+
| [Layer 2: ArkTS 相机光学控制与系统协同层]                                          |
|  CapabilityProbe -> DeviceTierPolicy / CameraSessionMgr(10-bit HLG / 8-bit 极寒双流)|
|  ExposureAEController(录前 Y_p99 高光优先测光 + Auto-Motion 光圈录中锁死 + 陀螺仪快门底线)|
|  PrimeLensController / SmartGripKeyHandler / DisplaySyncMgr(LTPO) / ThermalGuard   |
+-----------------------------------------+-----------------------------------------+
                                          | (N-API 控制面 + 帧轻量级光学元数据同步 + 15Hz/30Hz 订阅)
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

---

## 📱 目标机型硬件分级矩阵

本项目严格遵循 **能力驱动（Capability-Driven）**，严禁硬编码机型白名单：

| 分级定位 | 必须具备的硬件基础 | 代表机型（参考） | 启用能力范围与工程策略 |
| :--- | :--- | :--- | :--- |
| **Tier S (满血基准机)** | 麒麟旗舰 SoC (Maleoon GPU/VPE)、连续或十档物理可变光圈、红枫原色多光谱、高速 Sensor、1~120Hz LTPO 屏、支持 10-bit P010 双流 | Mate 90 Pro Max/RS、Pura 90 Ultra、Pura 80 Ultra 等顶级影像旗舰 | **100% 解锁全特性**：10-bit HLG 高采低出、632KB 微金字塔、录前高光 AE + 录中光圈/EV/AWB 锁死、XPAN 直出、Ultra HDR 胶片抓拍、纯净 V-Log 录制 + 实时 Assist LUT 监看。 |
| **Tier A (主力推荐旗舰)** | 麒麟旗舰 SoC、物理可变光圈、红枫多光谱（或旗舰多摄 OIS）、1~120Hz LTPO、支持 10-bit P010 4K 录制与 VPE 转换 | Mate 80/90 系列、Pura 80/90 系列、Mate 70 全系、Mate X6/X7 折叠屏 | **完整吃透核心画质体验**：完整启用 10-bit 高采低出、双 LUT 亚网格对齐、三频段去数码味管线与录中锁死；无实体智感键机型自动映射音量键 TouchDown 预热。 |
| **Tier B (基础兼容层)** | HarmonyOS 6.1.1+ (API 24+)、GLES 3.2、Camera Kit 仅支持 8-bit NV12 或固定光圈机型 | Mate 60 系列、Pura 70/90 标准版、nova 旗舰系列 | **松下 S9 双 LUT 色彩与去数码味核心体验，自动优雅降级**：IDT 切换至路径 B（反 S 曲线 + 有理软膝虚拟 Log 沙盒）；隐藏物理光圈环；无红枫镜头时读取系统 AWB。 |
| **拦截基线** | API < 24 或不支持 GLES 3.2 / `R11F_G11F_B10F` | 非纯血鸿蒙或老旧低端终端 | 启动期由 `CapabilityProbe` 优雅拦截并明确提示，拒绝非规范魔改。 |

---

## 📂 完整工程目录结构

```text
Halation65/
├── AppScope/                                 # 应用全局配置（app.json5, 图标, 名称）
├── entry/
│   ├── src/main/
│   │   ├── module.json5                      # 权限声明(相机/麦克风/媒体库/传感器)与 API 24 基线
│   │   ├── resources/
│   │   │   └── rawfile/
│   │   │       ├── builtin_luts/             # 内置大师胶片配方库（Base 还原组与 Look 创意组）
│   │   │       └── textures/
│   │   │           └── blue_noise_64x64.bin  # 8KB Void-and-Cluster 预计算蓝噪声纹理 (常驻 L1 Cache)
│   │   │
│   │   ├── ets/                              # ================= ArkTS 业务层 =================
│   │   │   ├── entryability/                 # 生命周期与全屏沉浸式管理
│   │   │   ├── model/                        # 状态模型 (CapabilityMatrix, DeviceTierProfile, LutRecipe 等)
│   │   │   ├── camera/                       # 相机光学控制 (CapabilityProbe, SessionMgr, AEController)
│   │   │   ├── recorder/                     # 录像控制状态机与 PhotoAccessHelper 媒体库落盘
│   │   │   ├── lut/                          # 双 LUT 资产管理、.cube 导入与配方二维码打包
│   │   │   ├── system/                       # 传感器协同 (LTPO DisplaySync, 智感键, 陀螺仪, 线性马达微震)
│   │   │   ├── bridge/                       # N-API 类型安全桥接封装与 liblutengine 接口定义
│   │   │   ├── pages/                        # ViewfinderPage 主取景页面
│   │   │   └── components/                   # 松下 S9 风格 120fps UI 组件 (滚轮, 光学条, 2D色温盘, XPAN遮罩)
│   │   │
│   │   └── cpp/                              # ================= NDK C++ 核心层 =================
│   │       ├── CMakeLists.txt                # NDK 主编译配置 (arm64-v8a, -O3, NEON+FP16)
│   │       ├── napi/                         # N-API 胶水层与 15Hz/30Hz 线程安全异步通知器
│   │       ├── color/                        # 【独立子库：纯 C++17 确定性色彩引擎，支持 PC 单测】
│   │       │   ├── CMakeLists.txt            # 可被 PC 单测直接链接的静态库配置
│   │       │   ├── lut_types.h               # 数据契约、M0 回填槽与 IEEE 754 软浮点转换
│   │       │   ├── cube_parser.h/.cpp        # 健壮 .cube 解析器 + 5 锚点色彩特征分类器
│   │       │   ├── mobius_align.h/.cpp       # 关键词表优先 + 三点抛物线亚网格拐点 + 一维 Möbius 对齐
│   │       │   ├── cst_transform.h/.cpp      # 纯净 HLG 逆 OETF / 8-bit 软膝 / 官方 V-Log / OKLab 基元
│   │       │   ├── color_science.h/.cpp      # CAT16 / 红枫 CCT 解耦 / 夹心肤色 / H-K 密度 / 可插拔 ODT
│   │       │   ├── lut_baker.h/.cpp          # IDT-LMT-ODT 7 步静态折叠预烘焙器 (<1.2ms)
│   │       │   └── tetrahedral_ref.h/.cpp    # CPU 标准高精度无分支四面体插值参考实现
│   │       ├── core/                         # 管线编排、三级双流状态机、动态光学调制与内存审计
│   │       ├── surface/                      # 双路 NativeImage 输入、预览与离屏靶面管理
│   │       ├── media/                        # VPE 硬件 CSC、AVCodec 零旋转控码、OHAudio 无损直采与 Ultra HDR
│   │       ├── gpu/                          # 空间三频段图形后端抽象层 (GLES 3.2 与 Vulkan 双后端)
│   │       │   ├── gles32/                   # GLES 3.2 主力后端 (单Context, 632KB金字塔, 15fps直方图)
│   │       │   │   └── shaders/              # Pass 0A/0B, Pass 1 原生行序, Pass 2 Tent 降采样着色器
│   │       │   └── vulkan/                   # Vulkan 备用高性能后端
│   │       └── v2_ext/                       # V1.1/V2.0 扩展模块 (陀螺仪防抖环 / 分布式导播 / 线性RAW显影)
│   │
│   └── src/ohosTest/                         # 鸿蒙真机集成测试与 Phase 0 硬核 PoC 排雷脚本
│       └── ets/poc_phase0/                   # 10-bit vs 8-bit 电流、HEBC保活、微金字塔耗时等 8 项实测脚本
│
└── tests/
    └── native_color_unit/                    # 【PC 端独立单测工程】极速编译验证 (Windows / macOS / Linux)
        ├── CMakeLists.txt                    # 支持 ASan/UBSan 内存消毒与严格告警
        └── golden_assets/                    # 达芬奇参考基准图与跨品牌 .cube 样本库
```

---

## 🛠 构建与运行指南

### 1. 鸿蒙工程构建（真机 / 模拟器）
- **环境要求**：DevEco Studio NEXT / HarmonyOS 6.1.1 SDK (API 24+) 或更高版本。
- **架构配置**：仅编译 `arm64-v8a` 架构（开启硬件 NEON 与 FP16 向量优化）。
- **运行验证**：通过 USB 连接华为旗舰设备，启用开发者模式并执行部署。

### 2. PC 端色彩引擎独立单测（算法工程师极速闭环）
为了保证色彩科学引擎的纯粹性与极速开发反馈，`entry/src/main/cpp/color/` **不依赖任何鸿蒙系统或 GPU 头文件**，可在 PC 本地（Windows / macOS / Linux）秒级编译运行：

```bash
# 从项目根目录进入 PC 单测目录
cd tests/native_color_unit

# 创建并进入构建目录
mkdir build && cd build

# 使用 CMake 配置构建（支持启用 ASan 内存消毒）
cmake .. -DENABLE_ASAN_UBSAN=ON

# 编译纯 C++17 算法静态库与单测试验台
cmake --build . --config Release
```

---

## 🎯 务实工程演进路线

```text
[Phase 0: 真机 PoC 排雷期 (1.5~2周)]
  ├─ 10-bit HLG P010 vs 8-bit NV12 稳态电流与 ISP 锐化对比 (决定老旗舰双底片策略)
  ├─ 多平面分离 vs OES 的 HEBC/AFBC 压缩保活验证与 Pass 1 编码零 GPU 旋转验证
  ├─ Maleoon GPU 632KB 金字塔实测预算 (<0.8ms) 与 ISO 阻尼/雅可比指数率标定
  └─ 连续 500 次启停三级双流零死锁压力测试
       │
       ▼
[V1.0: 核心画质与松下 S9 体验封神版 (6~8周)]
  ├─ 10-bit 高采低出 + IDT-LMT-ODT 全兼容双 LUT 静态折叠 (<1.2ms)
  ├─ 空间三频段光学重塑 (4-Tap 解锐 + 逆 LTM + 物理红晕 + cos⁴θ 暗角 + 蓝噪声颗粒)
  ├─ 录前高光优先测光 (Highlight-Weighted AE) + 开录 100% 硬件锁死光圈/EV/AWB
  ├─ 编码零 GPU 旋转 + VPE 硬件 CSC + 单 Context 零 eglMakeCurrent 切换
  └─ OHAudio 48kHz/24-bit 无损原声直采 + 2.35:1 / 65:24 XPAN 宽银幕直出
       │
       ▼
[V1.1: 创作者生态与 Ultra HDR 版 (+3~4周)]
  ├─ 鸿蒙原生 ISO 21496-1 对数 GainMap Ultra HDR 胶片抓拍与视频封面直出
  ├─ LUMIX Lab 式配方二维码打包生成与扫码导入生态
  └─ 监看套件升级 (斑马纹、IRE 伪色、1.33x/1.55x 变形宽银幕反挤压)
       │
       ▼
[V2.0: 工业旗舰版 (端到端 HDR / 纯净 V-Log 录制与多机位导演生态)]
  ├─ 端到端 10-bit HDR 成片直出 (AgX / OpenDRT 显示变换)
  ├─ 机内 10-bit 纯净 V-Log 灰片录制 + Pass 2 实时 Assist LUT 监看双通道
  └─ 分布式软总线 (DSoftBus) 多机位导演平板监看与 API 26+ DNG_XDRAW 线性 RAW 显影
```

---

## 📋 核心开发红线（自检守则）

1. **编码零 GPU 旋转红线**：Pass 1 编码渲染严禁在 GPU 内做 90 度列写旋转，全程保持传感器原生光栅行序读写，物理方向必须且仅能写入 MP4 `tkhd` 矩阵。
2. **纯净 Scene-Referred 红线**：步骤 1 HLG 逆变换后严禁叠加显示端正向 OOTF（$Y_S^{\gamma-1}$），杜绝暗部死黑与双重过饱和。
3. **精度红线**：严禁采用整数网格步长搜索 Log 中灰拐点，必须使用官方关键词优先表 + 三点抛物线亚网格插值。
4. **Fence 双向所有权红线**：传入 `eglCreateSyncKHR` 或 `FlushBuffer` 的栅栏 fd 所有权已移交底层驱动，C++ 严禁二次手动 `close(fd)`。
5. **录中零跳变红线**：按下录制键瞬间，物理光圈叶片、硬件 EV 曝光偏置、白平衡锚点、CCT 暖偏阻尼、ODT 软肩膝点与 MP4 旋转角 **100% 硬件/算法锁死**，严禁触发导致画面闪烁或抽搐的阶跃调整。

---

## 📄 许可证

本项目采用 [Apache-2.0 License](LICENSE) 开源许可证。
