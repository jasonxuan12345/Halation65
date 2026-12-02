# Halation65：当前技术方案路线总览与 iOS 平台架构演进方案书

> **文档状态**：待专家对抗性评审（RFC v1.0，面向 iOS / Metal / AVFoundation / 色彩科学红队复审）  
> **对齐基线**：《技术架构书 v5.1》、《M1 开发指导书 v5.1》、《M2 开发指导书 v5.2 定稿》、《DECISIONS.md（DR-001 ~ DR-008）》、《TRACKING_LIST.md v1.9》  
> **目标平台**：iOS 17.0+（iOS 18+ 特性按运行时能力探测启用），Apple Silicon（`arm64`），Xcode + Swift + Objective-C++ + Metal + 纯 C++17 核心  
> **阅读约定**：文中严格区分 **【已验证现状】**（仓库已有代码/实测）、**【iOS 确定方案】**（平台明确规范与架构设计）、**【M0 待测裁决】**（必须在 iOS 真机 PoC 用 Instruments/实拍数据拍板的假设）。

---

## 第一章：当前方案路线与工程现状基线

### 1.1 原鸿蒙技术路线全景与已完成的架构纠偏

Halation65 的产品目标是打造一台**“松下 LUMIX S9 级实时双 LUT + 空间三频段光学质感电影机”**。原设计针对 HarmonyOS 6.1.1+ 与麒麟 Maleoon GPU，采用“单人四顶帽子、门禁驱动（Gate-Driven）”分阶段推进：

1. **M0（真机硬件底牌摸底，2~3 天）**：探测 10-bit `P010` (`BT2020_HLG_LIMIT`) 双流、物理可变光圈、VPE 与 `OH_ConsumerSurface` 上屏/空消费（原路线按“M0 后置/并入 M2 Step 2”推进，尚未执行）。
2. **M1（纯 C++17 确定性双 LUT 色彩科学引擎，5 天）**：零平台头文件依赖，PC 端闭环实现 `.cube` 解析与 5 锚点嗅探、10 大官方 Log 白皮书曲线 + 亚网格抛物线 Möbius 中灰对齐、纯净 Scene-Referred HLG 逆 OETF（禁乘正向 OOTF）与 8-bit 软膝降级、CAT16 2D 白平衡、OKLab 双 LUT 混合、红枫 CCT 双照度暖偏解耦、夹心式肤色保护、H-K 减色法密度、可插拔 ODT，最终静态折叠烘焙为 $33^3$ `RGBA16F` 3D LUT（`< 1.2 ms`）。
3. **M2（三级零死锁双流 + 微金字塔 + 空间三频段 GLES 3.2，8~9 天）**：
   - **重要纠偏（M2 v5.2 已修正）**：原 v5.1 架构书误将 `960×540 + 480×270` `GL_R11F_G11F_B10F` 按 `1 Byte/px` 算成 `632 KB`（实际裸体积达 `2.59 MB`，且 4K 下红晕支撑半径仅约 `13.5 px`）。M2 v5.2 定稿已将其正式修正为三级双核微金字塔：**Pass 0A `640×360`（`R11F_G11F_B10F`，`900 KiB`）$\rightarrow$ Pass 0B `320×180`（`R11F_G11F_B10F`，`225 KiB`）$\rightarrow$ Pass 0C `160×90`（`R16F`，`28.1 KiB`）**，裸体积合计 **`1.15 MiB`**，等效 4K 宽域红晕半径 **`45~55 px`**，并落地单原子位打包三槽 `LutTripleSwapBuffer`、$Q0.32$ 定点 $R_2$ 低差异序列与 `IEncodeSurfaceSink` 编码解耦。
   - **Pass 1**：传感器原生横置行序读写（严禁 GPU 旋转），完成径向 4-Tap 解锐、ISO/焦距动态逆 LTM、$\cos^4\theta$ 暗角、YUV 色度恒定缩放、`exp2()` HLG 雅可比指数阻尼红晕、$33^3$ 无分支四面体查表、8KB 蓝噪声颗粒与 $\pm 0.5\text{ LSB}$ 防断层微抖动。
   - **Pass 2**：4-Tap 双线性 Tent 抗摩尔纹降采样 + 屏幕旋转矩阵 + 宽银幕遮罩上屏。
4. **M3（VPE + AVCodec + OHAudio 零旋转录制，6~7 天）**：VPE 硬件 CSC 转换至 `NV12/P010` Limited Range；`OH_AVCodec` 锁定 `QP_MIN=18, QP_MAX=34` 原生行序编码；MP4 `tkhd` 写物理旋转角、`colr` 写 NCLC；`OHAudio` `48kHz/24-bit` 绕过系统降噪/AGC + `-1.0 dBFS` 软膝限幅器。
5. **M4a/b（光学与感知控制，8 天）**：15fps 稀疏直方图 $Y_{\text{p99}}$ 录前高光优先 AE；Auto-Motion 联动物理光圈 $f/4.0$ 逼近 $180^\circ$ 快门且录中 100% 硬件锁死光圈/EV/AWB/$T_{\text{knee}}$；帧级 ISO/焦距光学调制、红枫 CCT 解耦、陀螺仪 $1/48\text{s}$ vs $1/100\text{s}$ 快门底线、定焦锁定与侧边智感键。
6. **M5（松下 S9 风 120fps 极简 UI，6~7 天）** & **M6/M7-8（V1.1 Ultra HDR / 二维码 & V2.0 HDR / Pure V-Log）**。

### 1.2 仓库代码资产审计与迁移沉没成本

经核查当前仓库工作区，项目正处于 **M1 Step 4 闭环、Step 5 本地收口** 的黄金切分点：

| 仓库目录 / 模块 | 当前状态 **【已验证现状】** | 转战 iOS 平台复用评估 | 迁移沉没成本 |
| :--- | :--- | :--- | :--- |
| `entry/src/main/cpp/color/`<br>（含 `lut_types.h`、`tetrahedral_ref`、`cube_parser`、`mobius_align`、`cst_transform`、`color_science`、`lut_baker`） | Step 1~4 已完成 Debug / Release-LTO / ASan 三模式与红蓝两轮对抗验收（DR-001~DR-008）；Step 5 `lut_baker.h/.cpp` 与测试套件已写入工作区待收口 | **100% 直接复用**。零鸿蒙/EGL/GLES 头文件依赖；`BakedLut33`（64B 对齐 `33³ RGBA16F`）与 ARMv8.2 `__fp16` 快路径原生契合 Apple Silicon 与 Metal `rgba16Float` | **0** |
| `tests/native_color_unit/` | 已有 6 套单测通过验收，Step 5 精度（CIEDE2000）与零堆分配测试待最后锁死 | **100% 直接复用**（PC CMake 回归 + Xcode XCTest 复用同一份 `cpp/color/`） | **0** |
| `entry/src/main/cpp/{core,gpu,surface,media,napi,v2_ext}/` | 全部仅含 `.gitkeep` 空占位，无任何已编写生产代码 | 按 iOS Metal / AVFoundation / CoreVideo / CoreMedia 架构重设实现 | **0** |
| `entry/src/main/ets/` 与 `ohosTest/` | 全部仅含 `.gitkeep` 空占位，无任何 ArkTS 代码 | 替换为 SwiftUI + Swift + 极薄 Objective-C++ 桥接层 | **0** |

> **关键结论**：鸿蒙专属代码沉没成本为 **零**。唯一沉淀下来的全部高价值资产是 **纯 C++17 色彩科学引擎（M1）** 与 **完整数学/图形算法设计**——这两者向 iOS 迁移不仅零损失，反而能吃满 Apple Log、UMA 零拷贝、Metal Compute `quad_shuffle` 和 ProRes 硬件编码的平台红利。

---

## 第二章：端到端架构映射总表（HarmonyOS v5.1/v5.2 vs iOS 最优方案）

| 子系统 | 原鸿蒙方案（v5.1 / v5.2） | iOS 最优技术方案 **【iOS 确定方案】** | 迁移性质 | 架构收益 / 代价 |
| :--- | :--- | :--- | :--- | :--- |
| **1. 色彩底片与 IDT** | 双轨：10-bit `P010` HLG（需 $\kappa$ 与 $\gamma_{\text{calib}}$ 经验标定）/ 8-bit `NV12` 软膝 | **三轨**：`kMaster10BitAppleLog`（Pro 机型默认，原生 Scene-Referred BT.2020）+ `kMaster10BitHlg`（标准版）+ `kArctic8Bit709`（强制 `sRGB` 防误给 P3） | **能力升级** | **核心质变**：Apple Log 从 ISP 源头绕开 Smart HDR/Deep Fusion 强 LTM，无需猜测 $\kappa$ |
| **2. 色彩引擎核心 (`color/`)** | 纯 C++17 静态库，`BakedLut33` (`rgba16f`) | 原样保留为独立跨平台子库，补充 `AppleLogToLinear()` 逆变换；Xcode 直接以 C++17 + ObjC++（`.mm`）静态链接 | **直接复用** | M1 全部资产与单测零破坏继承 |
| **3. GPU 后端与纹理同步** | GLES 3.2 + 单 `EGLContext` + `1x1 Pbuffer` 保活 + `EGLImage` LRU + `dup()` DMA Fence fd + 磁盘 `glProgramBinary` | **Metal** + `CVMetalTextureCache`（直接映射 `Y/UV` 双平面，彻底告别 OES）+ `DispatchSemaphore(3)` + 3 槽独立 `MTLTexture(3D)` + `.metallib` / `MTLBinaryArchive` | **架构重写（更简）** | 消除 EGL 上下文丢失、`EGLImage` ABA 泄漏、DMA Fence fd 竞态与 OES 驱动黑盒 |
| **4. 相机流控与零黑屏** | 双路 `OH_ConsumerSurface`（1080p + 4K）+ `IDLE` 4K 断电 + `TOUCH_DOWN` 4K Dummy Drain + `RECORDING` 1080p Dummy Drain | **单流零黑屏**：物理单摄锁定 4K `activeFormat`（禁虚拟多摄），`IDLE` 时 Pass 1 写 1080p 靶面 + 动态降帧率，`TOUCH_DOWN` 拉满帧率并预建 `AVAssetWriter` | **架构重写（差异适配）** | iOS 不支持同单摄同时挂两路不同尺寸 VideoDataOutput；单流切靶面可实现真正 `0 ms` 无黑屏开录，但需在 M0 实测待机温控 |
| **5. 微金字塔与空间三频段** | Pass 0A(`640×360`) → 0B(`320×180`) → 0C(`160×90 R16F`)；Pass 1 GLES Fragment 写原生行序 `OHNativeWindowBuffer` | 同款 `1.15 MiB` 三级微金字塔（`MTLStorageModePrivate` + `LoadActionDontCare`）；**Pass 1 优先 Compute + `quad_shuffle_xor` 原地直写 `420v/x420` 双平面**（备选 BGRA 交 VTPixelTransfer）；Pass 2 4-Tap Tent + `CAMetalLayer` | **能力升级** | 原地直写 YUV420 在 4K60 下预计可省去 VideoToolbox 隐式色彩/重排路径约 `~4.0 GB/s` 带宽，且精确控制 Limited Range 量化 |
| **6. 直方图与高光 AE** | 15fps 稀疏 Compute Shader + `TSFN` 回报 $Y_{\text{p99}}$ | Metal Compute 256-bin `threadgroup` 局部归约 + UMA **`MTLStorageModeShared`** 3 槽环形缓冲无阻塞读取计算 $Y_{\text{p99}}$ | **架构重写（更简）** | Apple Silicon 统一内存下无需跨总线 Staging 拷贝 |
| **7. CSC、编码与封装** | `OH_VideoProcessing` (VPE) + `OH_AVCodec`（`QP 18~34`）+ `OH_AVMuxer` 写 `tkhd` & `colr` | 零 VPE：Pass 1 直接喂给 `AVAssetWriterInputPixelBufferAdaptor` + `VideoToolbox` 硬件 **HEVC 高码率（无 B 帧 + `DataRateLimits`）** 或 **ProRes 422 LT/422**；`AVAssetWriterInput.transform` 写 `tkhd` | **能力升级 + 局部妥协** | **妥协**：VideoToolbox 不开放硬锁 `QP_MIN/MAX`；**升级**：Pro 机型独占硬编 ProRes 10-bit 帧内保颗粒 |
| **8. 音频与时钟同步** | `OHAudio` 绕过降噪/AGC + `-1.0 dBFS` 软膝 + 30Hz 电平 + `cameraPtsNs` 对齐 | `AVAudioSession(mode: .measurement)` + **同 `synchronizationClock` 的 `AVCaptureAudioDataOutput`** + 复用 C++ `-1.0 dBFS` 软膝 + 320kbps AAC-LC / 24-bit LPCM | **架构重写（更简）** | 共享硬件 `CMClock` 根除 20 分钟长录漂移 |
| **9. 硬件特性与外设** | 物理可变光圈（Auto-Motion 收 $f/4.0$）+ 红枫多光谱 CCT + 侧边智感键 + 线性马达 | **砍除可变光圈**（强光提示外挂 ND）；CCT 改用 `deviceWhiteBalanceGains` 反算（开录锁死 + 限幅防呆）；iOS 18+ **Camera Control** + **CoreHaptics** | **硬件妥协** | 坦诚接受无物理光圈与无独立多光谱芯片的物理限制，不强行软件造假 |
| **10. 抓拍与 UI 合成** | 离屏双图合成 ISO 21496-1 Ultra HDR + ArkTS HWC 无模糊直通 | iOS 18+ 原生 **ISO 21496-1 Gain Map** + `CAMetalLayer` **EDR 高亮激发** + SwiftUI 禁实时模糊叠层 + `CADisplayLink` `24~120Hz` ProMotion | **能力升级** | 原生 Gain Map 生态与 EDR 取景闭环更成熟 |

---

## 第三章：核心技术更新详述（面向 iOS 技术最优）

### 3.1 色彩底片与三轨 IDT 升级：吃透 Apple Log 与 `x420` 精度契约

#### 1. 三轨 `IdtBaseplateMode` 定义与数学契约

在 `entry/src/main/cpp/color/lut_types.h` 中将 `IdtBaseplateMode` 扩展为三轨（保持枚举向后兼容）：

```cpp
enum class IdtBaseplateMode : uint8_t {
    kMaster10BitHlg      = 0, ///< 路径 A1: 10-bit BT2020_HLG (鸿蒙 P010 / iOS 标准版 HLG_BT2020)
    kArctic8Bit709       = 1, ///< 路径 B:  8-bit BT.709 极寒/低配降级沙盒
    kMaster10BitAppleLog = 2  ///< 路径 A2 (iOS Pro 优先): 10-bit Scene-Referred Apple Log (BT.2020)
};
```

- **路径 A2（`kMaster10BitAppleLog` — Tier S 默认主路）**：
  - 在 `AVCaptureDevice` 上请求 `AVCaptureColorSpace.appleLog`，底层以 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`x420`) 吐出 **Scene-Referred 线性对数流**（原色为 **ITU-R BT.2020 D65**）。
  - 对齐现有 [cst_transform.cpp](file:///c:/Users/xjn3sgh/OneDrive%20-%20Bosch%20Group/Project/AI/Halation65/entry/src/main/cpp/color/cst_transform.cpp#L658-L666) 中的 Apple Log Profile White Paper 常数：
    $$R_0 = -0.05641088,\quad R_t = 0.01,\quad c = 47.28711236,\quad \gamma = 0.08550479,\quad \beta = 0.00964052,\quad \delta = 0.69336945$$
    $$P_t = c \cdot (R_t - R_0)^2 \approx 0.209359$$
  - 在 `cst_transform` 新增闭式精确逆变换 `AppleLogToLinear(float p)`：
    $$R = \begin{cases} R_0 + \sqrt{\max(P, 0) / c}, & 0 \le P < P_t \\ 2^{(P - \delta)/\gamma} - \beta, & P \ge P_t \end{cases}$$
    > **设计细节**：`AppleLogToLinear(0.4847...)` 精确映射至 `0.18` 场景线性中灰，**零 `kappa` 与 `gamma_calib` 经验猜值**；输入低于 $P_t$ 时允许还原出官方定义的微小负线性值（或随色域矩阵送入后续阶段），不破坏暗部连续性；随后左乘 `GetColorSpaceMatrix(kLinearBt2020, working_space)` 进入现有 CAT16 → LMT → ODT 管线。
  - **额外红利**：当用户挂载为 iPhone 制作的 Apple Log Base LUT（`KnownLogCurveId::kAppleLog` + `CameraGamutId::kBt2020`）时，`kMaster10BitAppleLog` + `ComputeBaseLogLookupCoordinate` 形成理论直通（仅经过 CAT16 WB 矩阵），往返几乎无编码重采样损失。

- **路径 A1（`kMaster10BitHlg` — Tier A 标准版主路）**：
  - 针对不支持 `appleLog` 但支持 `AVCaptureColorSpace.HLG_BT2020` 的非 Pro 机型，沿用纯净 $\text{OETF}_{\text{HLG}}^{-1}$。
  - **【M0 待测裁决】**：需实拍确认 Apple ISP 输出的 `HLG_BT2020` 是否自带系统级局部反差或 OOTF 压暗，并在需要时通过既有 `ColorCalibrationConfig`（`gamma_calib`、`hlg_diffuse_white_signal`、`kappa_override`）零重构回填。

- **路径 B（`kArctic8Bit709` — Tier B / 极寒 8-bit 降级）**：
  - **防色域错配铁律**：iOS 相机默认广色域常选择 `AVCaptureColorSpace.P3_D65`。开启 8-bit 降级流时，必须在 Swift 会话配置中**显式设置 `activeColorSpace = .sRGB`**，确保其原色与 `cst_transform` 中的 Rec.709 矩阵严格对齐（若 V1.1 需要在 8-bit 下保留 P3 广色域，再在 `ColorSpaceId` 扩展 `kLinearDisplayP3`）。

#### 2. `x420` 10-bit MSB 与 `420v` 8-bit Limited-to-Full 精确归一化

iOS CoreVideo 10-bit 双平面格式 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`（`x420`）采用 **10-bit MSB 左对齐存放在 16-bit 无符号整数高 10 位**（即有效码值 $D_{10} \in [0, 1023]$ 实际存储为 $D_{16} = D_{10} \times 64 \in [0, 65472]$）。当 Metal 采样 `r16Unorm` / `rg16Unorm` 纹理时，硬件除以 **`65535.0`** 而非 `65472.0`：

- **10-bit `x420`（BT.2020 Limited Range：$Y \in [64, 940]$，$Cb/Cr \in [64, 960]$，乘 $64$ 后为 $Y_{16} \in [4096, 60160]$，跨度 $56064$；$C_{16}$ 中心 $32768$，跨度 $57344$）**：
  $$Y_{\text{full}} = \text{clamp}\left(Y_{\text{unorm16}} \cdot \frac{65535.0}{56064.0} - \frac{4096.0}{56064.0},\ 0.0,\ 1.0\right)$$
  $$C_{\text{norm}} = C_{\text{unorm16}} \cdot \frac{65535.0}{57344.0} - \frac{32768.0}{57344.0}$$
  > 若按传统的 `(v - 64/1023) / (876/1023)` 写，分母会系统性偏大 `65535/65472`（约 `0.1%` 白位压缩与微弱零点漂移），在精细 LUT 边界会引入不必要误差。
- **8-bit `420v`（$Y \in [16, 235]$，跨度 $219$；$C \in [16, 240]$，中心 $128$，跨度 $224$）**：
  $$Y_{\text{full}} = \text{clamp}\left(Y_{\text{unorm8}} \cdot \frac{255.0}{219.0} - \frac{16.0}{219.0},\ 0.0,\ 1.0\right),\qquad C_{\text{norm}} = C_{\text{unorm8}} \cdot \frac{255.0}{224.0} - \frac{128.0}{224.0}$$

#### 3. 空间三频段与 Apple Log 必须分底片重标定（核心防翻车点）

原 Pass 0A 与 Pass 1 的若干硬编码参数隐含了“输入信号为 HLG”的假设，迁移到 Apple Log 后**必须解耦为按 `IdtBaseplateMode` 下发的独立配置组**：
1. **高光红晕提纯阈值与阻尼率**：HLG 下漫反射白 $1.0\times$ 在 `0.75`，光源高光集中在 `[0.75, 1.0]`，故使用了 `exp2(-u_HlgDampRate * ...)`（`8.0`）抑制 HLG 对数斜率爆炸；而 Apple Log 中漫反射白位于 `~0.694`，`[0.70, 1.0]` 横跨十余档宽容度，且对数曲线斜率本身平缓得多——**若沿用 HLG 阈值和 `8.0` 阻尼率，要么白墙狂爆红晕，要么高光红晕被压死**。
2. **解锐与逆 LTM 强度**：Apple Log 硬件已关闭强锐化与强 LTM，此时再叠加高强度“4-Tap 解锐 + 逆 LTM”会让画面过度发软、发闷；因此 `OpticalModulator` 需维护三套基准曲线表（`AppleLog / HLG / 8-bit 709`），对 Apple Log 下调默认解锐和逆 LTM 权重，把空间质感留给光学红晕、暗角和细颗粒。

---

### 3.2 Metal 空间三频段渲染管线：榨干 Apple Silicon TBDR

#### 1. 管线拓扑与双平面零拷贝数据流

```text
[AVCaptureVideoDataOutput (4K, x420 / 420v, 物理单摄)]
    │  (零拷贝 CVMetalTextureCacheCreateTextureFromImage)
    ▼
[texCamY (r16Unorm/r8Unorm) + texCamUV (rg16Unorm/rg8Unorm)]
    │
    ├──► [Pass 0A: 640×360 RG11B10Float] (Private, LoadDontCare, Limited→Full, Karis高光+d640)
    │         │
    │         ├──► [Pass 0B: 320×180 RG11B10Float] (半纹素9-Tap: H_core, μ_Y, 4·σ_MAD)
    │         │         │
    │         │         └──► [Pass 0C: 160×90 R16Float] (半纹素9-Tap: 54px宽域红晕 H_wide)
    │         │
    │         └──► [Pass Hist (每4帧 15fps Compute)]: 256-bin threadgroup 原子直方图 → Shared 环形槽 → Y_p99
    │
    ▼
[Pass 1 Compute Kernel (推荐主路) / Render Pass (保底对比路)]
    │  • 100% half 混合精度；4-Tap 解锐仅采单通道 texCamY (省 50% 邻域带宽)
    │  • 逆 LTM + cos^4 暗角 + 色度缩放 + 指数/线性红晕 + 33^3 uint3 tex.read() 四面体查表 + 蓝噪声/TPDF
    │  • IDLE态: 写入 1080p bgra8/bgr10a2 Private 纹理 (省 75% Pass 1 像素算力)
    │  • RECORDING态 (主路): quad_shuffle_xor 2×2 Quad 归约原地直写 CVPixelBuffer (x420 / 420v)
    │
    ├──► (RECORDING) [AVAssetWriterInputPixelBufferAdaptor] ──► VideoToolbox (HEVC / ProRes)
    │
    └──► [Pass 2 Fragment: 4-Tap Tent 滤波 + 旋转矩阵 + XPAN遮罩 + 屏幕TPDF] ──► CAMetalLayer (EDR)
```

#### 2. 相比原 GLES 3.2 方案的五大 Metal 专属优化

1. **彻底淘汰 OES 黑盒与 `EGLImage` 基础设施**：
   - `CVMetalTextureCache` 直接零拷贝绑定 `Y/UV` 双平面，原 GLES 中占极大篇幅的 `1x1 Pbuffer` 保活、`EGLImage` `seqNum` LRU 池、切流防泄漏清池、`dup(fenceFd)` 双重所有权移交**全部归零删除**。
2. **Pass 1 Compute + `quad_shuffle_xor` 原地直写 YUV420（核心带宽优化）**：
   - 若 Pass 1 输出 `BGRA8`/`BGR10A2`，`AVAssetWriter` 内部的 `VTPixelTransfer` 必须额外对整帧 4K（`~33.2 MB/帧`）做一次全屏读 + 色彩矩阵 + 4:2:0 下采样写出 `~12.4 MB/帧`（4K60fps 额外吞吐约 `~2.7~4.0 GB/s` 内存带宽）。
   - **iOS 推荐主路**：直接从 `AVAssetWriterInputPixelBufferAdaptor.pixelBufferPool` 取出带 `kCVPixelBufferMetalCompatibilityKey: true` 的 `420v`/`x420` `CVPixelBuffer`，将其 `Plane 0 (Y)` 与 `Plane 1 (UV)` 映射为 Metal 写纹理。Pass 1 Compute Kernel 按 $2\times 2$ 线程对齐的 `16×16` Threadgroup 派发，每个线程独立完成 1 像素的光学调制与 LUT 查表后：
     - 将计算出的有限域 $Y$ 直接写入 `texOutY.write(y_val, gid)`；
     - 在偶数坐标像素通过 Apple Silicon 单周期 SIMD 指令 **`quad_shuffle_xor(cb, 1)`、`quad_shuffle_xor(cb, 2)`、`quad_shuffle_xor(cb, 3)`** 零 shared-memory 同步完成 $2\times 2$ 盒式下采样均值，由偶数线程 `(gid.x & 1) == 0 && (gid.y & 1) == 0` 写入 `texOutUV.write(half2(cb_avg, cr_avg), gid >> 1)`。
   - **【M0 待测裁决】**：需明确两件事——① `Pass 2` 随后要读取 Pass 1 输出上屏，若 Pass 1 写 YUV 双平面，Pass 2 的 4-Tap Tent 降采样要读 `texOutY` + `texOutUV` 两次纹理，需对比“Pass 1 直写 YUV + Pass 2 读 YUV”与“Pass 1 写 BGRA + VTPixelTransfer”两条路径在 Instruments 下的真实总能耗与帧耗时；② 确认 Apple Metal `CVMetalTextureCache` 对 `x420` 目标平面赋予 `MTLTextureUsageShaderWrite` 在各系统版本上的兼容性与 4:2:0 色度采样居中对齐。因此 Day 1 保留 BGRA 路径作 A/B 对照基准。
3. **3 槽 `MTLTexture(3D)` 环形替换，消灭异步烘焙数据竞争**：
   - Metal 下 CPU 与 GPU 异步并行（允许最多 3 帧 In-Flight，由 `DispatchSemaphore(value: 3)` 控制）。**绝对禁止**在单张 `MTLTexture` 上于帧间隙直接调用 `replaceRegion`（会导致正在渲染前一帧的 GPU 读到半新半旧的 LUT）。
   - **正确做法**：在 GPU 侧预分配 **3 张独立的 `33×33×33 rgba16Float` 3D `MTLTexture`**，直接与 M1 `LutTripleSwapBuffer` 的 `slot[0..2]` 一一绑定。只有当 T2 消费槽切换至新槽号时，才对空闲槽对应的那张 `MTLTexture` 执行 `replaceRegion`，实现**真·零锁、零气泡、零等待热更新**。
   - **查表方式**：Pass 1 四面体插值直接用 `uint3` 整型坐标调用 `lutTex.read(idx)`（彻底规避硬件滤波精度与半体素偏移问题）；Pass 2 的 Assist LUT 硬件三线性采样严格沿用 **DR-007** 公式 `c * (32.0h / 33.0h) + (0.5h / 33.0h)`。
4. **15fps 稀疏直方图与共享内存零拷贝**：
   - 每 4 帧（15Hz）在 `Pass 0A`（`640×360`）上派发一个轻量 Compute Kernel，每个 Threadgroup 内部用 `threadgroup atomic_uint local_hist[256]` 归约后再原子累加到全局 256-bin `MTLBuffer`（`MTLStorageModeShared` 3 槽环形轮转）。CPU 在 3 帧后无锁读取并算得 $Y_{\text{p99}}$，**严禁使用 `waitUntilCompleted()` 卡死渲染/相机线程**。
5. **录制防背压与 `.metallib` 预编译**：
   - `CAMetalLayer` 配置 `framebufferOnly = true`、`maximumDrawableCount = 3`、`allowsNextDrawableTimeout = true`。若录制期 `nextDrawable()` 返回 `nil` 或热降频需保录制，直接跳过 Pass 2 编码上屏，保死 60fps 编码管线。所有 Shader 编译期打包进 `default.metallib`，并配合 `MTLBinaryArchive` 预热 PSO 消除首帧卡顿。

---

### 3.3 相机流控重构：告别双流 Dummy Drain，转向“物理单摄单流零黑屏”

这是鸿蒙迁移到 iOS **架构变化最大** 的模块，必须先把底层限制摆在桌面上：

- **iOS 底层物理限制**：在 `AVCaptureSession` 中，**同一物理摄像头无法同时挂载两路不同分辨率的 `AVCaptureVideoDataOutput`**（`1080p` + `4K` 双输出会被直接截断或迫使硬件下采样失效）；同时，如果在按下录制键时去重配 `device.activeFormat`，会引发 `200~500 ms` 的取景器黑屏和 AE/AF 瞬态漂移。
- **iOS 最优替代架构（单流定配 + 动态帧率/渲染靶面分级）**：
  1. **物理单摄锁定**：明确请求 `.builtInWideAngleCamera` / `.builtInUltraWideCamera` / `.builtInTelephotoCamera`，**严禁使用虚拟多摄 `.builtInTripleCamera`**（彻底消灭副摄常驻功耗、焦段临界自动跳镜头以及各摄标定不一致问题）。
  2. **格式一次性锁死**：初始化即选中目标 4K（`3840×2160`）且支持目标帧率与色彩空间（`appleLog` / `HLG_BT2020` / `sRGB`）的 `AVCaptureDevice.Format`，显式关闭 `automaticallyAdjustsVideoHDREnabled` 与系统 `cinematicExtended` 防抖（避免多帧缓存高延迟）。
  3. **三级状态机重构**：
     - **`IDLE` 态**：相机维持 4K 采集，但 **Pass 1 渲染至 1080p Private 纹理**（Pass 1 像素算力直接缩减 **75%**），无 `AVAssetWriter` 写入开销；若待机超过 5 秒无交互，可在当前 `activeFormat` 合法区间内平滑调低 `activeVideoMinFrameDuration`（如 `60fps → 30fps`，不改 `activeFormat` 即无黑屏），进一步压缩传感器与 GPU 功耗。
     - **`TOUCH_DOWN_PREWARM` 态**：手指按下快门瞬间，恢复满帧率 `activeVideoMinFrameDuration`，并在专用后台串行队列异步预创建临时 `.mov` 路径的 `AVAssetWriter` 与 `pixelBufferPool` 预热；若手指滑出取消或 3 秒超时看门狗触发，立即撤销并清理临时文件。
     - **`RECORDING` 态**：仅切换 Pass 1 靶面至 `AVAssetWriterInputPixelBufferAdaptor` 的 4K `CVPixelBuffer` 并开始喂帧——**`0 ms` 起录、0 黑屏、0 AE 跳变**。
  4. **热保护闭环**：监听 `ProcessInfo.thermalState`，达 `.serious` 时 UI 轻提示一键切换至“极寒 8-bit 超长录”或 30fps，达 `.critical` 时强制保护停录落盘防系统强杀。

---

### 3.4 零旋转编码、保颗粒码控、NCLC 防色偏与 Pure Cinema 原声

1. **编码零 GPU 旋转**：
   - `AVCaptureConnection.videoRotationAngle` 固定为传感器原生横置 `0°`（确保 Pass 1 全程光栅行序读写）。
   - 开录瞬间读取 `CMMotionManager` 设备重力方向（$0^\circ/90^\circ/180^\circ/270^\circ$），换算为 `CGAffineTransform` 写入 `AVAssetWriterInput.transform`，由 MP4/MOV `tkhd` 旋转矩阵原子负责播放器自适应旋转。
2. **双档视频编码策略（正视 VideoToolbox 无直接 QP 硬锁的限制）**：
   - **差异点坦白**：鸿蒙 `OH_AVCodec` 支持直接设置 `QP_MIN=18, QP_MAX=34`；苹果 `VideoToolbox` 不对外暴露 `QP_MIN/QP_MAX` 公共属性，只提供 `AverageBitRate`、`DataRateLimits` 与 `Quality`（仅部分模式生效）。
   - **挡位 A — 高码率零 B 帧 HEVC（通用主力档）**：选用 `AVVideoCodecType.hevc`（`.mov` 容器），显式设置 `AllowFrameReordering = false`（关闭 B 帧降低延迟并稳定帧内颗粒），`MaxKeyFrameIntervalDuration = 1.0`，4K30 设 `55~65 Mbps`、4K60 设 `85~100 Mbps`（配合 `DataRateLimits` 控制峰值防森林摇镜丢帧）。
   - **挡位 B — ProRes 10-bit 大师档（Tier S Pro 机型独占降维打击）**：iPhone Pro 硬件加速编码 `AVVideoCodecType.proRes422LT` / `proRes422`，全帧内 10-bit 压缩，**100% 物理级保留银盐蓝噪声颗粒，彻底无视时间域码率坍塌**，且可原生配合外接 USB-C SSD 直录。
3. **NCLC / `colr` 标签精确写入（解决 QuickTime Gamma Shift）**：
   - 必须同时在 `AVVideoCompressionPropertiesKey`（`ColorPrimaries / TransferFunction / YCbCrMatrix`）与 `CVBufferSetAttachment` 写明像素色彩标签，防止编码器默认盲猜：
     - **V1.0 SDR Rec.709**：`1-1-1`（`ITU_R_709_2` + `ITU_R_709_2` + `ITU_R_709_2`）；同时将 **“QuickTime 经典 Gamma 1.96 偏亮问题 vs `BT.1886 (2.4)` 跨生态一致性”** 列为 M0/M3 必测门禁（衔接 `DR-008` 未决验证项）。
     - **V2.0 HDR HLG**：`9-18-9`（`ITU_R_2020` + `ITU_R_2100_HLG` + `ITU_R_2020`），触发系统相册与支持设备 XDR 自动激发。
     - **V2.0 Pure Apple Log / V-Log 10-bit**：封装未压调色线性/对数灰片流并附加标准容器色彩标记供后期达芬奇直认。
4. **Pure Cinema 无损原声与同源时钟**：
   - `AVAudioSession` 设为 `.playAndRecord` + **`mode: .measurement`**（苹果官方用于绕过语音增强、回声消除与激进 AGC 泵浦的专用模式）+ `.allowBluetoothA2DP` / USB-C 外麦优先路由。
   - 音频采集使用与视频同属于一个 `AVCaptureSession` 的 **`AVCaptureAudioDataOutput`**（确保音视频 `CMSampleBuffer` 共享同一硬件 `synchronizationClock`，**严禁混用独立 `AVAudioEngine`** 避免 20 分钟长录积累数十毫秒音画漂移）。
   - 音频 DSP 回调直接复用纯 C++ `-1.0 dBFS` 数字软膝防爆音限幅器与 30Hz 峰值/RMS 电平表；HEVC 档编码 `320 kbps AAC-LC`，ProRes 档直接写入 **`48 kHz / 24-bit` 无压缩 LPCM**。

---

### 3.5 物理硬件差异取舍、Camera Control 与 UI/抓拍升级

| 原华为旗舰特性 | iOS 平台替代 / 诚实取舍方案 |
| :--- | :--- |
| **物理十档可变光圈（Auto-Motion 收 $f/4.0$）** | **明确砍除**。iPhone 全系定光圈（主摄 $f/1.78$ 左右）。保留 15fps $Y_{\text{p99}}$ 录前高光优先 AE（压制 EV 保高光）+ 陀螺仪运动快门底线（$1/48\text{s}$ vs $1/100\text{s}$）+ **开录后 `setExposureModeCustom` / `setWhiteBalanceModeLocked` 100% 硬件锁死**。晴天户外快门迫近高帧率无法维持 $180^\circ$ 快门角时，在 HUD 温和提示“建议加装外挂 ND 滤镜”。 |
| **红枫原色多光谱传感器（独立物理 CCT）** | **降级为增益反算 + 限幅保护**。通过 `AVCaptureDevice.temperatureAndTintValues(for: device.deviceWhiteBalanceGains)` 估算环境 CCT，开录前带死区防抖更新双照度暖偏阻尼，开录瞬间锁死。因 RGB 传感器在极端单色光（纯钠灯/舞台单色 LED）下与真实多光谱存在偏差，**在 iOS 上对阻尼强度增设安全上限并与置信度校验，防止误把落日暖调误认为室内灯光强行消暖**。 |
| **侧边智感握姿实体键** | iOS 18+ 在支持机型接入 **Camera Control**（`AVCaptureEventInteraction` + `AVCaptureControl` 滑块/半按触发预热与开录）；老机型无缝回退物理音量键触发。 |
| **线性马达微震反馈** | 升级为 **CoreHaptics (`CHHapticEngine`)** 自定义瞬态/连续棘轮波形，完美复刻机械镜头光圈环与 S9 拨盘手感。 |
| **ISO 21496-1 Ultra HDR 抓拍** | iOS 18+ 原生支持生成与写入 **ISO 21496-1 Adaptive HDR Gain Map (HEIF/JPEG)**，且可结合 `CAMetalLayer.wantsExtendedDynamicRangeContent = true` 实现取景器实时 EDR 高光激发。 |
| **UI 合成直通（防模糊层）** | SwiftUI 承载外围 120fps 控件，`MTKView` / `CAMetalLayer` 独占全屏取景层；严禁在取景画面上方盖 `.ultraThinMaterial` / `.blur()` 等离屏玻璃模糊（会破坏 CoreAnimation 图层合成带宽与功耗）；配合 `CADisplayLink` `preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 120, preferred: 120)` 动态匹配滑动与静止帧率。 |

---

## 第四章：iOS 机型硬件分级矩阵（Capability-Driven，严禁型号硬编码）

由启动阶段 `CapabilityProbe.swift` 实时探测 `AVCaptureDevice.formats`、`MTLDevice.supportsFamily` 与系统版本生成只读 `CapabilityMatrix`，统一映射至三档运行策略（保留 **`forceTierBMock`** 调试软开关，用单台 Pro 机型即可 100% 回归全部降级路径）：

| 能力分级 | 硬件探测准入条件 | 默认底片与 IDT | 编码与核心功能开关 |
| :--- | :--- | :--- | :--- |
| **Tier S（满血电影机）** | 支持 `AVCaptureColorSpace.appleLog` + 4K60 `x420` + ProRes 硬件编码 + Apple8/Apple9 GPU +（可选）ProMotion 120Hz / Camera Control | **`kMaster10BitAppleLog`**<br>（支持一键切 `kArctic8Bit709` 极寒模式） | 解锁全部 V1.0 + V1.1 + V2.0：Apple Log 高采低出、ProRes 422 LT/422 & 高码率 HEVC、EDR 取景、Camera Control、ISO 21496-1 Gain Map、V2.0 Pure Apple Log 直出 |
| **Tier A（标准 10-bit 旗舰）** | 不支持 `appleLog`，但支持 `AVCaptureColorSpace.HLG_BT2020` 10-bit `x420` + Apple7+ GPU + 4K30/60 采集 | **`kMaster10BitHlg`**<br>（支持切 `kArctic8Bit709` 极寒模式） | 完整 V1.0 核心体验：10-bit HLG 场景线性化（`ColorCalibrationConfig` 标定）、双 LUT 折叠、三级微金字塔与空间三频段、高码率 HEVC 零旋转录制、录前 $Y_{\text{p99}}$ AE + 录中锁死 |
| **Tier B（基础兼容 / 极寒兜底）** | iOS 17+，仅支持 8-bit `420v` (`sRGB`) 或开启 `forceTierBMock` / 高温强制降级 | **`kArctic8Bit709`**<br>（强制 `AVCaptureColorSpace.sRGB`） | 路径 B 反 S 曲线 + 对数软膝降级沙盒、空间三频段（含 $\pm 0.5\text{ LSB}$ 8-bit 零断层微抖动）、HEVC 8-bit 录制；屏蔽 ProRes 与 V2.0 Pure Log 直出入口 |
| **拦截（不支持）** | `< iOS 17.0`、不支持 `MTLTextureType3D` `rgba16Float`、或无 `4K/1080p` `420v` 稳定采集能力 | — | 启动直接拦截并清晰提示硬件门槛，不做破坏架构纯净度的兼容魔改 |

---

## 第五章：跨平台工程目录结构、M0 PoC 清单与迭代排期

### 5.1 跨平台友好的目录重组方案

保持 `cpp/color/` 纯净独立，PC 端 CMake 单测与 Xcode 共享同一份底层代码（Zero Duplication）：

```text
Halation65/
├── core/color/                               # [直接沿用现 entry/src/main/cpp/color/] 纯 C++17 静态库
│   ├── CMakeLists.txt                        # PC 端 Debug / Release-LTO / ASan 编译与单测入口
│   ├── lut_types.h                           # 新增 IdtBaseplateMode::kMaster10BitAppleLog
│   ├── cst_transform.h / .cpp                # 新增 AppleLogToLinear() 精确闭式逆变换
│   └── ... (cube_parser / mobius_align / color_science / lut_baker / tetrahedral_ref)
├── tests/native_color_unit/                  # PC 端独立 C++ 门禁套件 (6+2 套件，含 CIEDE2000 & 零分配压测)
└── ios/                                      # [新增 iOS 原生工程，Xcode / SwiftPM + ObjC++]
    ├── Halation65.xcodeproj
    ├── App/
    │   ├── Info.plist / Entitlements
    │   └── Halation65App.swift
    ├── Bridge/                               # 极薄 Objective-C++ (.h/.mm) 胶水层 (零业务逻辑)
    │   ├── LutEngineBridge.h / .mm           # 封装 C++ LutBaker33 / CubeParser / OpticalModulator / AudioLimiter
    │   └── MetalPipelineBridge.h / .mm       # 桥接 CVPixelBufferRef -> MTLTexture 与 3D LUT 环形槽同步
    ├── Camera/                               # Swift AVFoundation 光学与单流状态机
    │   ├── CapabilityProbe.swift
    │   ├── DeviceTierPolicy.swift            # 含 forceTierBMock 软开关
    │   ├── CameraSessionManager.swift        # 物理单摄锁定 + 4K 单流 + 录中硬件锁死
    │   ├── ExposureAEController.swift        # 15fps Y_p99 高光优先 AE + 陀螺仪 1/48s vs 1/100s 快门底线
    │   └── CameraControlHandler.swift        # iOS 18+ Camera Control + 音量键回退
    ├── Renderer/                             # Metal 空间三频段引擎
    │   ├── MetalRenderer.swift               # 3-frame Semaphore + CAMetalLayer(EDR) + Pass 0/1/2/Hist 编排
    │   ├── MicroPyramidResources.swift       # 640->320->160 Private 纹理与 XPAN 动态子视口
    │   ├── LutTextureRing.swift              # 3 张独立 33^3 rgba16Float 3D MTLTexture 环形槽
    │   └── Shaders/
    │       ├── CommonUniforms.h              # Swift/ObjC++/Metal 共享 16B 对齐常量结构体
    │       ├── Pass0Pyramid.metal            # Pass 0A/0B/0C (含 x420 MSB 精确归一化)
    │       ├── PassHistYp99.metal            # 256-bin threadgroup 原子直方图
    │       ├── Pass1MainOptical.metal        # Compute (quad_shuffle_xor 直写 x420/420v) + Fragment (BGRA对比路)
    │       └── Pass2TentDisplay.metal        # 4-Tap Tent + 旋转 + XPAN 遮罩 + 屏幕 TPDF 抖动
    ├── Media/                                # VideoToolbox + 同源音频封装
    │   ├── VideoRecorderManager.swift        # AVAssetWriter + tkhd 矩阵 + NCLC colr + HEVC/ProRes
    │   ├── PureCinemaAudioPipeline.swift     # .measurement 会话 + 同步时钟 AudioDataOutput + C++ 软膝限幅
    │   └── GainMapPhotoCapture.swift         # ISO 21496-1 Gain Map 抓拍
    ├── LutAssets/                            # 配方管理、FilePicker 导入与二维码编解码
    └── UI/                                   # 松下 S9 极简 120fps SwiftUI 视图与 CoreHaptics
```

### 5.2 调整后开发路线图与工期估算（总计约 26 ~ 30 有效工作日）

| 节点 | 核心任务与交付目标 | 预计周期 | 关键验证环境 |
| :--- | :--- | :--- | :--- |
| **M1 收口与扩展** | 1. 完成当前 M1 Step 5 精度（CIEDE2000）与 `<1.2 ms` 零分配门禁；<br>2. 在 `cst_transform` 补充 `AppleLogToLinear()`、`kMaster10BitAppleLog` 烘焙分支及对应单测 | **2 天** | PC 端（零真机依赖） |
| **iOS M0（极简真机排雷）** | 跑通下节列出的 **5 项硬核 PoC**，用 Xcode Instruments 和实拍数据拍板未决假设 | **2~3 天** | Mac + 1 台 iPhone Pro |
| **M2（Metal 空间三频段）** | `CVMetalTextureCache` 双平面、三级微金字塔、3 槽 `MTLTexture(3D)`、Pass 1（锁死主路）与 Pass 2 Tent 亮屏 | **6~7 天** | iPhone 真机（含 Tier B Mock） |
| **M3（AVAssetWriter & 音频）** | 零 GPU 旋转 `tkhd`、NCLC `colr` 验证、HEVC 高码率 + ProRes 422 LT、同源时钟 `.measurement` 原声与 20 分钟音画对齐 | **4~5 天** | iPhone 真机 + QuickTime/达芬奇 |
| **M4（高光 AE & 硬件协同）** | 15fps Compute 直方图 $Y_{\text{p99}}$ 录前 AE、录中全锁死、陀螺仪快门底线、CCT 增益反算与 Camera Control / CoreHaptics | **5~6 天** | iPhone 真机（含户外/夜景） |
| **M5（松下 S9 120fps UI 封板）** | 双 LUT 滚轮、三频段光学调节条、2D 白平衡盘、XPAN 遮罩、30fps 电平表与单机双模回归封板 V1.0 | **5~6 天** | iPhone 真机双模回归 |
| **M6（V1.1 & V2.0）** | ISO 21496-1 Gain Map 抓拍、EDR 激发、配方二维码、V2.0 Pure Apple Log / HDR 直出 | **按需迭代** | iPhone Pro |

### 5.3 iOS M0（2~3 天）必须跑通的 5 项硬核 PoC 门禁

在正式写 M2 完整业务代码前，必须用最简测试工程在 iPhone 真机上用数据敲定以下 5 件事：

1. **PoC 1 — 能力底牌打印**：枚举全物理定焦镜头、可用 4K30/60 `appleLog` / `HLG_BT2020` / `sRGB` 格式、ProRes 支持状态及 Camera Control 可用性；确认无虚拟多摄混入。
2. **PoC 2 — `x420` 10-bit MSB 与 `fract(Y * 64.0)` 验身**：验证 `65535 / 56064` 归一化常数与 `r16Unorm` 采样；对着渐变白墙输出 `fract(Y * 64.0)` 锯齿条纹，确认 16 级丝滑过渡（真 10-bit，无隐式 8-bit 截断）。
3. **PoC 3 — 4K 单流待机温控与帧率切换基线**：连续运行“4K 采集 + Pass 1 1080p 渲染”及“待机动态调低 `activeVideoMinFrameDuration`（如 60→30fps）”15 分钟，用 Instruments Energy Log / `ProcessInfo.thermalState` 验证是否触及 `.serious` 降频以及切帧率瞬间有无 AE/肉眼跳变。
4. **PoC 4 — Pass 1 直写 YUV (`quad_shuffle`) vs BGRA + `VTPixelTransfer` 对决**：用 Xcode Metal GPU Counters 实测两套方案在 4K60 下的 GPU 时间、系统内存带宽与功耗，同时核验 `CVMetalTextureCache` 对 `x420` 写权限兼容性与 4:2:0 色度位置对齐。
5. **PoC 5 — Apple Log / HLG ISP 还原与 NCLC 跨端一致性**：实拍标准色卡与肤色，导入达芬奇与 QuickTime 核对：① `AppleLog` 是否存在隐藏局部反差；② `HLG_BT2020` 的 `ColorCalibrationConfig` 默认值是否自然；③ 录制的 SDR `1-1-1` 成片在 QuickTime / 微信 / 达芬奇间是否存在需要补偿的 Gamma Shift。

---

## 第六章：主动暴露的高风险点与专家对抗性评审议题（Red-Team Agenda）

以下 **6 个核心争议点** 刻意不作掩饰，请评审专家重点攻击、质疑并给出裁决意见：

### 议题 1：Apple Log 下空间三频段（红晕 / 逆 LTM / 解锐）的操作域选择
- **矛盾点**：Apple Log 的编码斜率与信号分布和 HLG 截然不同（漫反射白在 `~0.694` 而非 `0.75`，且没有高光端那样的急剧指数压扁）。若直接在 Apple Log 信号域提取红晕并做 `exp2(-rate * Y)` 阻尼，跨宽容度响应可能不如在线性光域稳健。
- **待评审选项**：
  - **方案 A**：保留信号域架构，仅为 Apple Log 重标定阈值、阻尼系数与三频段权重；
  - **方案 B**：在 Pass 0A / Pass 1 对局部亮度做极轻量的分段/近似线性化后再计算红晕和逆 LTM（算力多 2~3 条 ALU 指令，但物理行为跨底片更统一）。

### 议题 2：Pass 1 Compute `quad_shuffle_xor` 原地直写 YUV420 的净收益边界
- **矛盾点**：直写 `420v/x420` 虽然砍掉了 `VTPixelTransfer` 的隐式拷贝，但会让 Pass 1 从 Fragment Render Pass 变成 Compute Pass，且导致后续 **Pass 2 必须读取 Y+UV 两张纹理才能上屏**，同时 `IDLE` 态与 `RECORDING` 态靶面格式不同（`bgra` vs `yuv420`）会带来双路径维护成本。
- **待评审问题**：请评估 `quad_shuffle` 直写 YUV 在 Apple GPU TBDR 上是否存在写 `Plane 0/1` 的非 tile-local 内存惩罚？是否值得作为主路，还是先统一写 `bgr10a2Unorm`/`bgra8Unorm` 更稳？

### 议题 3：SDR `Rec.709 (1-1-1)` vs `BT.1886 (2.4)` 与苹果生态 QuickTime Gamma Shift（承接 DR-008）
- **矛盾点**：苹果系统播放器（QuickTime / AVFoundation / iOS 相册）对 `1-1-1` 标签执行约 `1.96` 合成解码预期，而 `BT.1886 (2.4)` 编码的成片打上 `1-1-1` 在 Mac/iPhone 上看起来会发灰发淡；反之若按 `1.96` 倒推补偿，在达芬奇或 Android/微信里又会偏暗发闷。与此同时，**DR-008** 还挂起着“Base/Look LUT 内部解码用 `Rec709InverseOetf` 还是 `BT.1886 2.4`”的独立核验项。
- **待评审问题**：iOS 端面对苹果生态的 `1-1-1` Gamma 约定，应该严格遵循达芬奇/标准 Rec.709（`1-1-1` 实事求是，把兼容交给 `colr`）还是在编码输出/测试基准上做特定适配？

### 议题 4：4K 单流待机的真实功耗与 `activeVideoMinFrameDuration` 动态降帧副作用
- **矛盾点**：因为 iOS 无法在单摄上同时挂 `1080p` 与 `4K` 两路 `VideoDataOutput`，待机时 Sensor 与 ISP 仍以 4K 吐帧，只省下了 GPU 后端 75% 像素计算。在 35°C 夏季户外长时间取景待机时，4K ISP 持续运行是否仍会比鸿蒙“4K 断电”更快触发 `.serious` 降频？如果靠动态降低 `activeVideoMinFrameDuration` 省电，切换帧率的一瞬间是否会打断连续对焦或让 `ExposureAEController` 产生亮度抽搐？

### 议题 5：无红枫多光谱传感器下 `deviceWhiteBalanceGains` 反算 CCT 的稳定性
- **矛盾点**：用主摄 RGB 增益估算环境 CCT 在面对暖色调拍摄对象（如大面积夕阳海面、暖黄墙面）时，AWB 会把画面误判成“低色温环境光”而试图拉冷；此时若直接驱动双照度暖偏阻尼，可能误伤用户想要的“日落金黄氛围”。
- **待评审问题**：无独立多光谱传感器的条件下，双照度暖偏阻尼在 iOS 上是否应当**限制最大衰减幅度（如封顶 25%~30%）、收紧触发 CCT 阈值（如 `< 3500K`）**，或改成带“室内暖光防橘子脸”显式开关的半自动策略？

### 议题 6：VideoToolbox 无硬锁 QP 下的 4K60 银盐颗粒保真边界
- **矛盾点**：在森林摇镜等高频纹理场景叠加蓝噪声胶片颗粒时，没有 `QP_MAX=34` 硬边界的 VideoToolbox HEVC 在 `DataRateLimits` 压制下可能出现局部宏块糊化或颗粒闪烁（块效应）。
- **待评审问题**：HEVC 下关闭 B 帧 + `85~100 Mbps` 是否足以稳住 4K60 颗粒质感？在产品策略上是否应在 UI 层引导“高颗粒 + 极致画质场景直接切 ProRes 422 LT”？

---

> **评审输出期望**：请各位专家针对上述 **第三章技术细节** 与 **第六章 6 项高风险议题** 逐条挑战并给出 `PASS / REVISE / BLOCK` 裁决，作为启动 M1 Apple Log 扩展与 iOS M0 PoC 编码前的唯一基线。
