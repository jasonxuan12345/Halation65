# Halation65：当前技术方案路线总览与 iOS 平台架构演进方案书（v1.1 终局定稿）

> **文档状态**：红蓝对抗终审签发版（Baseline v1.1 Final，含热管理与低功耗终局矩阵，准予立即进入研发冲刺）  
> **联合签发**：红队（iOS / Metal / 显示硬件 / 色彩科学评审组） $\times$ 蓝队（iOS 影像平台首席架构师 & 项目经理）  
> **对齐基线**：《技术架构书 v5.1》、《M1 开发指导书 v5.1》、《M2 开发指导书 v5.2 定稿》、《DECISIONS.md（DR-001 ~ DR-009）》、《TRACKING_LIST.md v1.9》  
> **目标平台**：iOS 17.0+（iOS 18+ 特性按运行时能力探测启用），Apple Silicon（`arm64`），Xcode + Swift + Objective-C++ + Metal + 纯 C++17 核心  
> **阅读约定**：文中严格区分 **【已验证现状】**（仓库已有代码/实测）、**【v1.1 终局锁死方案】**（经红蓝多轮对抗闭环的平台最优规范）与 **【M0 实测标定项】**（Day 3~5 在 iOS 真机用 Instruments 与实拍数据签字拍板的定量指标）。

---

## 第一章：当前方案路线与工程现状基线

### 1.1 原鸿蒙技术路线全景与已完成的架构纠偏

Halation65 的产品目标是打造一台**“松下 LUMIX S9 级实时双 LUT + 空间三频段光学质感电影机”**，在 iOS 平台上实现**同级最低功耗、工业级色彩与胶片质感、100% 契合 Apple Silicon 硬件微架构**的标杆体验。原设计针对 HarmonyOS 6.1.1+ 与麒麟 Maleoon GPU，采用“单人四顶帽子、门禁驱动（Gate-Driven）”分阶段推进：

1. **M0（真机硬件底牌摸底，原 2~3 天）**：探测 10-bit `P010` (`BT2020_HLG_LIMIT`) 双流、物理可变光圈、VPE 与 `OH_ConsumerSurface` 上屏/空消费（原路线尚未执行）。
2. **M1（纯 C++17 确定性双 LUT 色彩科学引擎，5 天）**：零平台头文件依赖，PC 端闭环实现 `.cube` 解析与 5 锚点嗅探、10 大官方 Log 白皮书曲线 + 亚网格抛物线 Möbius 中灰对齐、纯净 Scene-Referred HLG 逆 OETF（禁乘正向 OOTF）与 8-bit 软膝降级、CAT16 2D 白平衡、OKLab 双 LUT 混合、CCT 双照度暖偏解耦、夹心式肤色保护、H-K 减色法密度、可插拔 ODT，最终静态折叠烘焙为 $33^3$ `RGBA16F` 3D LUT（$< 1.2\text{\ ms}$）。
3. **M2（三级零死锁双流 + 微金字塔 + 空间三频段，原 GLES 3.2）**：
   - **重要纠偏（M2 v5.2 已修正）**：原 v5.1 架构书误将 $960 \times 540 + 480 \times 270$ `GL_R11F_G11F_B10F` 按 $1\text{\ Byte/px}$ 算成 $632\text{\ KB}$（实际裸体积达 $2.59\text{\ MB}$，且 4K 下红晕支撑半径仅约 $13.5\text{\ px}$）。M2 v5.2 定稿已将其正式修正为三级双核微金字塔：**Pass 0A** $640 \times 360$**（`R11F_G11F_B10F`，$900\text{\ KiB}$）** $\rightarrow$ **Pass 0B** $320 \times 180$**（`R11F_G11F_B10F`，$225\text{\ KiB}$）** $\rightarrow$ **Pass 0C** $160 \times 90$**（`R16F`，$28.1\text{\ KiB}$）**，裸体积合计 **$1.15\text{\ MiB}$**，等效 4K 宽域红晕半径 **$45 \sim 55\text{\ px}$**，并落地单原子位打包三槽 `LutTripleSwapBuffer`、$Q0.32$ 定点 $R_2$ 低差异序列与编码器接口解耦。
4. **M3 ~ M6**：原规划涵盖零旋转录制、高光优先 AE、物理可变光圈联动、松下 S9 风 120fps 极简 UI 及 V1.1/V2.0 演进特性。

### 1.2 仓库代码资产审计与迁移沉没成本

经核查当前仓库工作区，项目正处于 **M1 Step 4 闭环、Step 5 本地收口** 的黄金切分点：

| 仓库目录 / 模块                                                                                                                                   | 当前状态 **【已验证现状】**                                                                                           | 转战 iOS 平台复用评估                                                                                                                        | 迁移沉没成本 |
| ------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ------ |
| `entry/src/main/cpp/color/`<br>（含 `lut_types.h`、`tetrahedral_ref`、`cube_parser`、`mobius_align`、`cst_transform`、`color_science`、`lut_baker`） | Step 1~4 已完成 Debug / Release-LTO / ASan 三模式与红蓝对抗验收（DR-001~DR-008）；Step 5 `lut_baker.h/.cpp` 与测试套件已写入工作区待收口 | **100% 直接复用**。零鸿蒙/EGL/GLES 头文件依赖；`BakedLut33`（64B 对齐 $33^3$ `RGBA16F`）与 ARMv8.2 `__fp16` 快路径原生契合 Apple Silicon 与 Metal `rgba16Float` | **0**  |
| `tests/native_color_unit/`                                                                                                                  | 已有 6 套单测通过验收，Step 5 精度（CIEDE2000）与零堆分配测试待最后锁死                                                              | **100% 直接复用**（PC CMake 回归 + Xcode XCTest 共享同一份底层 `color/`）                                                                           | **0**  |
| `entry/src/main/cpp/{core,gpu,surface,media,napi,v2_ext}/`                                                                                  | 全部仅含 `.gitkeep` 空占位，无任何已编写生产代码                                                                             | 按 iOS Metal / AVFoundation / CoreVideo / VideoToolbox 终局架构原生实现                                                                       | **0**  |
| `entry/src/main/ets/` 与 `ohosTest/`                                                                                                         | 全部仅含 `.gitkeep` 空占位，无任何 ArkTS 代码                                                                           | 替换为 SwiftUI（叶子节点隔离）+ Swift + 极薄 Objective-C++ 桥接层                                                                                    | **0**  |

> **关键结论**：鸿蒙专属代码沉没成本为 **0**。沉淀下来的全部核心资产是 **纯 C++17 色彩科学引擎（M1）** 与 **完整数学/图形算法设计**——向 iOS 迁移不仅零损失，反而全面吃透 Apple Log、UMA + $16 \sim 32\text{\ MB}$ SLC 缓存、Metal Compute `quad_shuffle_xor`、`VTCompressionSession` 预热池与 ProRes 硬件编码的平台红利。

---

## 第二章：端到端架构映射总表（HarmonyOS v5.2 vs iOS v1.1 终局方案）

| 子系统                        | 原鸿蒙方案（v5.1 / v5.2）                                                                 | iOS 终局技术方案 **【v1.1 终局锁死方案】**                                                                                                                                                                                      | 迁移性质           | 架构收益 / 关键演进                                                          |
| -------------------------- | ---------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------- | -------------------------------------------------------------------- |
| **1. 色彩底片与 IDT**           | 双轨：10-bit `P010` HLG（需 $\kappa$ 经验标定）/ 8-bit `NV12` 软膝                             | **三轨**：`kMaster10BitAppleLog`（Tier S 默认，原生 Scene-Referred BT.2020）+ `kMaster10BitHlg`（Tier A）+ `kArctic8Bit709`（强制 `.sRGB`）；Look LUT 锁死 `BT.1886 (2.4)` 解码                                                        | **能力升级**       | Apple Log 从 ISP 源头绕开 Smart HDR 强 LTM，零经验猜值；`x420` 严格执行 MSB 左对齐精确归一化  |
| **2. 色彩引擎核心 (`color/`)**   | 纯 C++17 静态库，`BakedLut33` (`rgba16f`)                                               | 原样保留为跨平台独立子库，补齐 `AppleLogToLinear()` 闭式逆变换；Xcode 直接以 C++17 + ObjC++（`.mm`）静态链接                                                                                                                                    | **直接复用**       | M1 全部资产与单测零破坏继承，48 小时内封板冻结                                           |
| **3. GPU 微架构与着色器**         | GLES 3.2 + 单 `EGLContext` + `EGLImage` LRU + `dup()` DMA Fence + `glProgramBinary` | **Metal 无分支静态 PSO**（`MTLFunctionConstantValues` 预编译，含 `.fair` 态 `NoPreviewWrite` 变体）+ `CVMetalTextureCache` 双平面零拷贝 + `DispatchSemaphore(3)` + 3 槽独立 `MTLTexture(3D)`                                              | **架构重写（更简更强）** | 消除 EGL/OES 黑盒与动态分支 VGPR 浪费，拉满 Apple GPU Occupancy                    |
| **4. 相机流控、待机睡眠与录制热管理**     | 双路 `OH_ConsumerSurface`（1080p + 4K）+ `IDLE` 4K 断电 + Dummy Drain                    | **物理单摄 4K 定配** + **默认 24/30fps 电影帧率**；待机 60fps 采用 **8s 隔帧丢弃 + 45s 锁参息屏 `stopRunning`（第 2 帧渲染门控唤醒）**；录制期遵循 **“保母片、削监看”四态热控**（`.fair` 提前锁 30Hz 监看 + 软钳位卸载 EDR，配套 `2 Hz` 陀螺仪三脚架暗场监看）                                 | **低功耗重构**      | 根除切帧率闪烁与 Swapchain 重建黑闪，把机身温度压制在 $41^\circ \text{C}$ 平衡线，长录续航翻倍      |
| **5. 微金字塔、双域分治与 SLC 双输出**  | Pass 0A/0B/0C + 独立 Pass Hist；Pass 1 写原生行序 Buffer；Pass 2 4-Tap Tent                 | **Pass 0 每帧 1:1 实时计算（严禁隔帧复用！）** + 256-bin 直方图单核融合；**双域分治**（红晕走 $\le 32.0\text{h}$ 轻量线性域，解锐/逆 LTM 走感知域）；录制态 **Pass 1 同时直写 4K `x420` + 1080p `bgr10a2`**（命中 SLC + 颗粒补偿）；**Pass 2 退化为 1-Tap `linear` + 软钳位/暗场乘数**    | **微架构级跃迁**     | 消灭录制态 4K YUV 跨内存回读（省 $\sim 1.5\text{\ GB/s}$ 带宽），杜绝 60p 慢放红晕脱节，预览零跳变 |
| **6. 零拷贝瞬态开录与编码**          | VPE + `OH_AVCodec`（`QP 18~34`）+ `OH_AVMuxer` 写 `tkhd` & `colr`                     | **`VTCompressionSession` 常驻预热（待机 0 编码功耗）** + 编码池原生取帧 + 首帧强刷 IDR + `VTSessionSetProperty` 注入 `colr` + 异步 `AVAssetWriter(outputSettings: nil)` Passthrough；Tier S/A 默认 **10-bit SDR (`HEVC Main10`)** + ProRes 协议解耦 | **工业级突破**      | $0.0\text{\ ms}$ 首帧开录、零磁盘废文件、零 `IOSurface` 隐式重拷贝、10-bit 无断层保颗粒       |
| **7. 同源原声与外拍装甲**           | `OHAudio` 绕过降噪 + `-1.0 dBFS` 软膝 + `cameraPtsNs` 对齐                                 | `.measurement` 会话 + 同 `synchronizationClock` `AVCaptureAudioDataOutput` + $< 100\text{\ KB}$ 音频微队列对齐 `firstVideoIDR_PTS` + **外麦热插拔静音垫帧不断录 + 后台封包抢救 + $1.5\text{\ GB}$ 磁盘看门狗**                                     | **鲁棒性加固**      | 首帧音画 $0.0\text{\ ms}$ 严丝合缝，外拍拔线/来电/满盘 100% 不丢片                       |
| **8. 光学防抖、CCT 与 120Hz UI** | 物理可变光圈 + 红枫多光谱 CCT + ArkTS HWC 直通                                                  | 砍除可变光圈（提示外挂 ND）；`.standard` 防抖 + **暗角死锁 `(0.5, 0.5)` / 解锐随焦距呼吸**；$EV_{100} \le 7.5 \land \text{CCT} < 3800\text{K}$ **平滑照度门控**；SwiftUI 叶子 `@Observable` + `Canvas` 隔离 30Hz/15Hz 刷新                                | **体验精调**       | 杜绝防抖“手电筒暗角乱晃”、杜绝夕阳暖调被误杀、主线程根视图录制期 `0 次/秒` 重绘                         |

---

## 第三章：核心技术终局规范详述（v1.1 编码铁律）

### 3.1 色彩底片、MSB 精确归一化、双域分治与 Chroma 相位契约

#### 1. 三轨 `IdtBaseplateMode` 与 `DR-008` 终局拍板

在 `core/color/lut_types.h` 中将 `IdtBaseplateMode` 扩展为三轨（保持既有枚举值向后兼容）：

```cpp
enum class IdtBaseplateMode : uint8_t {
    kMaster10BitHlg      = 0, ///< 路径 A1 (Tier A): 10-bit BT2020_HLG (iOS HLG_BT2020)
    kArctic8Bit709       = 1, ///< 路径 B  (Tier B / 极寒 / 社交8-bit): 8-bit Rec.709 (强制 .sRGB)
    kMaster10BitAppleLog = 2  ///< 路径 A2 (Tier S 默认): 10-bit Scene-Referred Apple Log (BT.2020)
};
```

- **路径 A2（`kMaster10BitAppleLog` — Tier S 主力底片）**：
  - 请求 `AVCaptureColorSpace.appleLog`，底层以 `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`x420`) 输出原生 **ITU-R BT.2020 D65** 场景对数流。
  - 严格采用 Apple Log Profile White Paper 常数实现 `cst_transform` 闭式逆变换 `AppleLogToLinear(float P)`：  
    $R_0 = -0.05641088,\ \ R_t = 0.01,\ \ c = 47.28711236,\ \ \gamma = 0.08550479,\ \ \beta = 0.00964052,\ \ \delta = 0.69336945$  
    $P_t = c \cdot (R_t - R_0)^2 \approx 0.209359$  
    $R = \begin{cases} R_0 + \sqrt{\max(P, 0) / c}, & 0 \le P < P_t \\ 2^{(P - \delta)/\gamma} - \beta, & P \ge P_t \end{cases}$  
    输入 $P \approx 0.4847$ 精确还原至 $0.18$ 场景线性中灰，零经验猜值；当挂载原生 Apple Log Base LUT 时形成近似恒等直通。
- **路径 A1（`kMaster10BitHlg` — Tier A 标准旗舰底片）**：沿用纯净 $\text{OETF}_{\text{HLG}}^{-1}$，在 M0 PoC 5 中实拍核对 `ColorCalibrationConfig` 默认值。
- **路径 B（`kArctic8Bit709` — Tier B / 极寒 / 社交兼容档）**：会话配置**强制显式指定 `activeColorSpace = .sRGB`**，严防 iOS 默认切入 `P3_D65` 导致矩阵色偏。
- **DR-008 正式封板**：所有 Rec.709 Creative Look LUT 与 Base LUT 的内部逆电光解码统一锁死为 **`BT.1886`（纯 $2.4$ 幂函数）**，严格对齐达芬奇调色生态基准。

#### 2. `x420` 10-bit MSB 左对齐与 `420v` 精确归一化

iOS `x420` 将 10-bit 码值 $D_{10} \in [0, 1023]$ 左移 6 位存放在 16-bit 高 10 位（$D_{16} = D_{10} \times 64 \in [0, 65472]$），Metal `r16Unorm`/`rg16Unorm` 硬件采样分母为 $65535.0$：

- **10-bit `x420`（BT.2020 Limited Range：$Y_{16} \in [4096, 60160]$，跨度 $56064$；$C_{16}$ 中心 $32768$，跨度 $57344$）**：  
  $Y_{\text{full}} = \text{clamp}\left(Y_{\text{unorm16}} \cdot \frac{65535.0}{56064.0} - \frac{4096.0}{56064.0},\ 0.0,\ 1.0\right)$  
  $C_{\text{norm}} = C_{\text{unorm16}} \cdot \frac{65535.0}{57344.0} - \frac{32768.0}{57344.0}$
- **8-bit `420v`（Limited Range：$Y \in [16, 235]$，$C \in [16, 240]$）**：  
  $Y_{\text{full}} = \text{clamp}\left(Y_{\text{unorm8}} \cdot \frac{255.0}{219.0} - \frac{16.0}{219.0},\ 0.0,\ 1.0\right),\ \ \ \ C_{\text{norm}} = C_{\text{unorm8}} \cdot \frac{255.0}{224.0} - \frac{128.0}{224.0}$

#### 3. 空间三频段“双域分治”数学契约（防 Halo 与防 `half` 溢出）

为彻底消除 Apple Log、HLG 与 8-bit 709 三种底片的曲线斜率差异，同时遵循人眼韦伯-费希纳定律（Weber-Fechner Law），空间三频段执行**双域分治**：

1. **高光红晕（Halation）走“轻量近似线性光域”**：
   - 胶片乳剂散射与片基反射属于物理光子能量叠加。Pass 0A 提取红晕能量时，用 $2 \sim 3$ 条 `fast::exp2` / FMA 指令将当帧局部信号还原为近似场景线性亮度 $L_{\text{lin}}$（中灰锚定 $0.18$）。
   - **防溢出硬钳位**：将线性红晕源能量经软膝压缩后严格钳位在 **`clamp(L_lin, 0.0h, 32.0h)`**（覆盖中灰以上约 $7.5$ 档高光），杜绝太阳直射边缘在平方/滤波运算中突破 `RG11B10Float`（上限 $65024$）引发微金字塔 `NaN` 传染（NaN Poisoning）。
2. **径向解锐与逆 LTM 走“感知均匀域（Perceptual Domain）”**：
   - **严禁在线性光域计算局部均值 $\mu_Y$ 与 $\sigma_{\text{MAD}}$**（否则占比 1% 的高光路灯会将周围暗部均值拉高十倍，造成严重黑边 Halo 伪影）。
   - Pass 0A 局部统计通道统一将 $L_{\text{lin}}$ 映射至感知均匀的平方根/准对数域（如 $Y_{\text{perc}} = \sqrt{\text{clamp}(L_{\text{lin}}, 0.0\text{h}, 16.0\text{h}) / 16.0\text{h}}$）计算 $\mu_Y$ 与 $4 \cdot \sigma_{\text{MAD}}$，并对 `AppleLog` 单独下调 `OpticalModulator` 默认解锐与逆 LTM 强度权重（因 Apple Log 源头已无 ISP 锐化与强 LTM）。

#### 4. 4:2:0 色度采样相位（Chroma Siting）双向对齐

- **输入采样对齐（防霓虹灯 $0.5\text{\ px}$ 彩边）**：BT.2020 (`x420`) 标准色度位置为 `TopLeft`（Co-sited $(0.0, 0.0)$），而 Rec.709 (`420v`) 常为 `Center` $(0.5, 0.5)$。Pass 1 使用硬件 `linear` 采样 `texCamUV` 时，根据输入帧 `kCVImageBufferChromaLocationTopFieldKey` 通过 Function Constant / Uniform 注入精确 UV 相位偏移（如 `TopLeft` 下在归一化 UV 坐标补偿 $(-0.25 / W_{\text{uv}}, -0.25 / H_{\text{uv}})$）。
- **输出编码对齐**：Pass 1 Compute 采用 `quad_shuffle_xor` 完成 $2 \times 2$ 盒式均值写出 `texOutUV` 时，输出色度相位严格位于像素块中心，显式通过 `CVBufferSetAttachment` 与 `VTCompressionSession` 标记 `kCVImageBufferChromaLocation_Center`（M0 PoC 4 同步对比 BT.2020 直接取偶数线程 `TopLeft` 相位的画质与算力收益）。

---

### 3.2 Metal 空间三频段渲染管线：算子融合、SLC 双输出与零跳变预览

#### 1. v1.1 终局管线拓扑图

```text
[AVCaptureVideoDataOutput (4K 3840x2160, x420 / 420v, 物理单摄)]
|  (零拷贝 CVMetalTextureCacheCreateTextureFromImage)
    v
[texCamY (3840x2160 r16Unorm/r8Unorm) + texCamUV (1920x1080 rg16Unorm/rg8Unorm)]
|
    +--> [Pass 0A + Hist 融合 Compute (640x360 RG11B10Float, 每帧 1:1 实时计算, 严禁隔帧复用!)]
|         |  • 单次遍历完成 MSB 归一化 + 轻量线性红晕源(<=32.0h) + 感知域统计量
|         |  • 每 4 帧(15Hz)在寄存器内顺手执行 threadgroup 256-bin 归约 -> UMA Shared 3槽环形缓冲 -> Y_p99
|         v
|    [Pass 0B (320x180 RG11B10Float)] --> [Pass 0C (160x90 R16Float, 54px 宽域红晕)]
|
    v
[Pass 1 Main Optical Compute (MTLFunctionConstantValues 静态无分支 PSO 家族)]
|  • 100% half 混合精度 + 3 槽独立 33^3 rgba16Float MTLTexture(3D) tex.read(uint3) 四面体查表
|  • 颗粒噪声场锚定归一化片门物理坐标 uv_gate
|  +-> [IDLE 态 (1920x1080 线程网格)]:
|  |     • texCamY 采 (gid*2 + 1.0)/4K_size 硬件免费 2x2 Box 均值；texCamUV 采 1:1 纹素中心 + Chroma 偏移
|  |     • 直接写出 [texPreview1080p (1920x1080 bgr10a2Unorm, Private)] (省 75% 像素算力)
|  |
|  +-> [RECORDING 态 (3840x2160 线程网格, 16x16 Threadgroup)]:
|        • 目标 1 (每帧必跑): 从 VTCompressionSessionGetPixelBufferPool 取帧，quad_shuffle_xor 原地直写 4K x420/420v
|        • 目标 2 (常温每帧 / .fair 态仅偶数帧，奇数帧绑定 kPass1_Record_NoPreviewWrite 静态 PSO):
|                  偶数线程将寄存器内调色后 RGB (乘 kPreviewGrainCompGain ~ 1.35h 补偿均值颗粒衰减)
|                  经 quad_shuffle_xor 2x2 均值顺手写出 [texPreview1080p] (完美驻留 16~32MB SLC 缓存!)
|
    +--> (RECORDING 目标 1) --> [VTCompressionSession 硬编] --> [CMSampleBuffer 微队列] --> [AVAssetWriter Passthrough]
|
    +--> (IDLE & RECORDING 统一读 [texPreview1080p]；.fair 4K60 奇数帧直接跳过 Pass 2 与 nextDrawable)
              v
         [Pass 2 Display Render Pass (极简 1-Tap linear + 旋转 + XPAN 遮罩 + uMaxEdrHeadroom 软钳位 + uCinemaDimFactor + TPDF)]
              v
         [CAMetalLayer (SDR 锁死 wantsEDR=false / HDR&Log 常驻 true 严禁录中翻转, afterMinimumDuration 精准锁频)]
```

#### 2. 六大图形微架构铁律（消除带宽回旋镖、母片污染与画面跳变）

1. **严禁 Pass 0 微金字塔隔帧复用（母片纯净度死线）**：
   - Pass 0 三级金字塔总体积仅 $1.15\text{\ MiB}$，100% 驻留 Apple Silicon 片上 SLC 缓存，60fps 下真实功耗仅 $\sim 0.02 \sim 0.03\text{\ W}$。若在 60fps 下隔帧复用上一帧 `texBase / texBlur2`，横摇跟拍（如半屏/秒）时相邻帧位移高达 $32\text{\ px}$，会导致 4K60 母片慢放时出现严重的 **30Hz 奇偶帧红晕脱节抽搐与逆 LTM 黑边频闪**，且破坏单帧瞬态纹理隔离。**因此 Pass 0 必须死守每帧 1:1 实时同步计算！**
2. **Pass 0A + Pass Hist 单核融合**：彻底删除独立的 `PassHistYp99.metal`。Pass 0A 采用 Compute Kernel，在生成 $640 \times 360$ 微金字塔首层的同一寄存器生命周期内，每逢第 4 帧（通过 Function Constant 双 PSO 切换，非直方图帧零分支零原子开销）执行 `threadgroup atomic_uint local_hist[256]` 归约并累加至 `MTLStorageModeShared` 3 槽环形 Buffer，省去一次 $640 \times 360$ 纹理重读与 Command Encoder 调度开销。
3. **RECORDING 态 SLC 双输出 + Pass 2 极简 1-Tap 统一**：
   - 录制态 Pass 1 在 4K Compute Kernel 内同时写出 **4K `x420/420v`（喂媒体引擎 DMA）** 与 **1080p `bgr10a2Unorm` 预览纹理（驻留 SLC 系统级缓存）**，彻底消灭 Pass 2 跨 RAM 回读 4K 双平面纹理的 $\sim 1.5\text{\ GB/s}$ 带宽惩罚。
   - 既然 `texPreview1080p` 在 IDLE 与 RECORDING 态均已完成高质量无混叠 $2 \times 2$ 预滤波，**Pass 2 彻底取消 4-Tap Tent 滤波，退化为 1-Tap 硬件 `linear` 采样 + 旋转遮罩**，避免双重模糊导致取景器发肉，并再砍 Pass 2 采样带宽 75%。
4. **IDLE / RECORDING 切换“零锐度跳变、零颗粒变淡”对齐**：
   - **UV 1:1 采样隔离**：4K `x420` 的 `texCamUV` 天然是 $1920 \times 1080$。IDLE 态（1080p 线程网格）读 `texCamY` 用 `(gid * 2 + 1.0) / 4K_size` 触发硬件 $2 \times 2$ 均值抗摩尔纹，但读 `texCamUV` **必须按 `1:1` 纹素中心 + Chroma 相位采样**，严禁套用 $2 \times 2$ 均值坐标造成色度边缘过糊。
   - **胶片颗粒 $\sigma$ 衰减单指令补偿**：RECORDING 态在 4K 像素注入颗粒后做 $2 \times 2$ 均值写入 1080p 预览，按统计规律高频噪声标准差会衰减 $\sigma / \sqrt{4} = 0.5\sigma$（实测视觉衰减约 35% ∼ 50%）。因此颗粒采样统一锚定片门归一化坐标 `uv_gate`，且在 RECORDING 态写出 `texPreview1080p` 分支上对颗粒项乘以编译期常量 **`kPreviewGrainCompGain`（约 `1.35h`，M0 PoC 4 精标）**，实现按下快门瞬间取景器颗粒感与锐度 **100% 零跳变**。
5. **`MTLFunctionConstantValues` 静态无分支 PSO 家族（含 `.fair` 免预览写变体）**：
   - 严禁在 Pass 0A / Pass 1 Shader 内使用运行时动态 `if/switch`。相机会话选定格式后，利用 Function Constants 异步预编译无分支静态 PSO（额外顺手编译一个 `kPass1_Record_NoPreviewWrite` 静态 PSO，耗时仅 $\sim 2\text{\ ms}$，供 `.fair` 30Hz 省电监看态的奇数帧绑定，零动态分支白省一半 1080p SLC 写操作）。
6. **Pass 2 软钳位无闪卸载 EDR 与 3 槽 `MTLTexture(3D)` 无锁替换**：
   - **严禁录制中途翻转 `CAMetalLayer.wantsExtendedDynamicRangeContent`**：SDR 拍摄模式该属性常驻 `false`；HDR / Apple Log 高动态辅助监看模式常驻 `true`。当温控 `.fair` 或暗场监看需要卸载 OLED 电荷泵高压功耗时，保持图层属性不动，在 Pass 2 末尾通过平滑插值 Uniform `uMaxEdrHeadroom`（在 $1.5\text{\ s}$ 内线性过渡至 `1.0`）做高光软钳位（Soft Roll-off），并配合 `uCinemaDimFactor`（默认 `1.0`，暗场态平滑降至 `0.3`），实现 **$0$ 黑闪、$0$ Swapchain 重建** 省下 $\sim 0.35\text{\ W}$ 面板功耗。
   - 预分配 3 张独立 $33 \times 33 \times 33$ `rgba16Float` 3D `MTLTexture` 与 C++ `LutTripleSwapBuffer` 一一映射；Pass 1 四面体插值使用 `lutTex.read(uint3)`，Pass 2 Assist LUT 严格沿用 **DR-007** 公式 `c * (32.0h / 33.0h) + (0.5h / 33.0h)`。

---

### 3.3 相机流控、待机两级无闪睡眠、录制期热控削峰与防抖解耦

1. **物理单摄锁死与格式一次性定配**：
   - 仅枚举物理定焦镜头（`.builtInWideAngleCamera` / `.builtInUltraWideCamera` / `.builtInTelephotoCamera`），**严禁使用虚拟多摄 `.builtInTripleCamera`**。
   - 一次性选定目标 4K `activeFormat` 与色彩空间，显式关闭 `automaticallyAdjustsVideoHDREnabled`。
2. **待机态：默认电影帧率 + 60fps 两级无闪烁睡眠节流（废除动态改 `activeVideoMinFrameDuration`）**：
   - **拦截原方案缺陷**：在自定义曝光/高光 AE 下动态修改 `activeVideoMinFrameDuration` 会触发 Sensor Readout 重定时微闪与 AF/AWB 重搜，**予以彻底废除**。
   - **第一道防线（产品默认帧率）**：默认帧率锁定 **`24fps / 25fps / 30fps`**（契合松下 S9 $180^\circ$ 电影律动，天然较 60fps 降低整机功耗 **45%+**），`60fps` 作为升格档按需开启。
   - **第二道防线（IDLE 待机 60fps 两级无感睡眠）**：
     - **Level 1 轻睡眠（无触控且陀螺仪静止 $> 8\text{\ s}$）**：保持 Sensor 60fps 不动（0 ISP 扰动、0 闪烁），在 `captureOutput` 入口立即释放奇数帧 `CMSampleBuffer`（**Drop-Frame Throttling**），GPU 与屏幕无缝降至 30fps；触屏或按快门第 $0\text{\ ms}$ 恢复满帧。
     - **Level 2 深睡眠（机身朝下或完全挂机 $> 45\text{\ s}$ 未录制）**：缓存当前镜头的 `iso`、`exposureDuration`、`lensPosition` 及 `deviceWhiteBalanceGains`，拉起极简“轻触唤醒取景”遮罩，调用 `session.stopRunning()` + `VTCompressionSessionInvalidate` 彻底关停 ISP 与媒体引擎（挂机功耗归零）。
     - **唤醒防崩与帧门控揭幕铁律**：触屏唤醒时，在 `startRunning()` 前先将缓存白平衡增益钳位至 **`[1.0, device.maxWhiteBalanceGain]`**（严防 `NSInvalidArgumentException` 闪退）并以 `.custom / .locked` 锁死旧参数；等待唤醒后 **第 2 帧有效 `captureOutput` 完成 Metal 渲染上屏** 后再执行 $120\text{\ ms}$ 遮罩淡出，淡出完毕再平滑交回连续 AE/AWB，做到唤醒 **$0$ 黑屏、$0$ 暴闪、$0$ 崩溃**。
3. **录制态：“保母片、削监看”提前削峰与三脚架导演暗场监看（Cinema Dimming）**：
   - **常温 `.nominal` 死保 60fps 丝滑跟拍**：机身未发热（$< 39^\circ \text{C}$）时，4K60 录制期取景器跑满 60fps，杜绝高速横摇运镜产生视觉跳格感与“掉帧误解”。
   - **刚温热 `.fair`（$\sim 39.5^\circ \text{C} \sim 41.5^\circ \text{C}$）无损母片静默削峰**：
     - **NTSC 容差 30Hz 监看锁频**：4K60 录制时，母片编码维持 100% 满血 60fps，但奇数帧 Pass 1 绑定 `kPass1_Record_NoPreviewWrite` 静态 PSO 并直接跳过 Pass 2 与 `layer.nextDrawable()`；偶数帧使用 **`commandBuffer.present(drawable, afterMinimumDuration: 0.032)`**（设定为 $32.0\text{\ ms}$，为 NTSC $59.94\text{\ fps}$ 的 $33.37\text{\ ms}$ 双帧间隔留出 $1.37\text{\ ms}$ GPU 抖动容差，杜绝 VSync 错位吞帧！），同时配合空转 `CADisplayLink` 声明 `CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)` 锁死 ProMotion 30Hz 刷新，并在取景器右上角点亮 **`VF 30p ECO`** 微标。
     - **无感卸载 EDR 与 UI 降频**：Pass 2 在 $1.5\text{\ s}$ 内将 `uMaxEdrHeadroom` 软钳位至 `1.0`，音频电平表由 `30Hz` 降为 `15Hz`，整机立省 $\sim 0.5 \sim 0.75\text{\ W}$，将温度死死按在 $41^\circ \text{C}$ 热平衡线上。
   - **三脚架导演暗场监看（Cinema Dimming）**：
     - **低功耗物理判定**：严禁按“15s 无触控”盲目变暗（会干扰手持长镜头运镜），亦不开启高频陀螺仪耗电；仅以 **`2 Hz`（每 $0.5\text{\ s}$ 一次）** 低频轮询 `deviceMotion.rotationRate`，当 **录制中无触控 $> 30\text{\ s}$ 且 $\Vert\omega\Vert < 0.05\text{\ rad/s}$ 持续稳定**（或用户手动点按侧边栏暗场键）时触发。
     - **执行与人性化豁免交互**：Pass 2 软钳位关闭 EDR 激发并将 `uCinemaDimFactor` 平滑降至 `0.3`（全屏 OLED 像素压暗 70%，绝对不乱改系统 `UIScreen.brightness` 防异常退后台致盲），取景器降至 `24Hz`（立省 $\sim 0.8 \sim 1.4\text{\ W}$）；屏幕浮现 `20%` 微亮提示 **`[三脚架节能监看 · 轻触恢复 | ✕ 本次录制不再自动变暗]`**。顶层挂载透明全屏手势拦截层：用户点 `✕` 则当次录制永久挂起自动变暗并恢复亮屏；轻触其余区域则仅恢复亮屏——**两种唤醒点击均在拦截层直接吞噬消费，100% 严禁穿透到底层触发重新对焦！**
4. **`.standard` 低延迟防抖与“解锐/暗角”空间锚点解耦**：
   - 配置完 `activeFormat` 与色彩空间后，校验 `connection.isVideoStabilizationSupported` 并显式启用 **`preferredVideoStabilizationMode = .standard`**（$1 \sim 2$ 帧超低延迟，兼容 `appleLog`，禁用高延迟 `.cinematicExtended`）。
   - **防“手电筒晃动效应”铁律**：$\cos^4\theta$ 艺术光学暗角**严格死锁在输出成片画幅几何中心 `(0.5, 0.5)`**，绝不跟随 OIS/EIS 瞬态主点抖动；径向 4-Tap 解锐仅读取每帧 `CameraIntrinsicMatrix` 中的等效焦距项 $(f_x, f_y)$ 经低通滤波感知对焦呼吸效应。

---

### 3.4 零拷贝 $0.0\text{\ ms}$ 瞬态开录、10-bit SDR Main10 与同源防丢片装甲

#### 1. `VTCompressionSession` 常驻预热 + Passthrough 零拷贝开录架构（HEVC 主航道）

摒弃 `TOUCH_DOWN` 预创建临时磁盘文件（规避 $15 \sim 45\text{\ ms}$ 同步 I/O 阻塞、废文件清理与 `mediaserverd` 抖动），亦无需自建 $100\text{\ MB}$ 裸图常驻池（规避 `IOSurface` Stride 不匹配导致的隐式重拷贝与 Jetsam 内存压力），采用工业级 **`Pre-warm Only, Encode on Trigger`** 架构：

1. **待机零功耗预热**：相机启动配置完成后，立即调用 `VTCompressionSessionCreate` + **`VTCompressionSessionPrepareToEncodeFrames`**。此时硬件编码器电路与原生对齐的 `CVPixelBufferPool` 已就绪，**$0$ 磁盘 I/O、$0$ 待机编码功耗**。
2. **色彩属性与编码参数前移注入（防 `colr` 丢失铁律）**：
   - 因后续 `AVAssetWriterInput(outputSettings: nil)` 处于 Passthrough 直通模式，外层无法挂载色彩字典，**必须在 `PrepareToEncodeFrames` 之前通过 `VTSessionSetProperty` 显式注入**：
     - 色彩与色度相位：`kVTCompressionPropertyKey_ColorPrimaries`、`TransferFunction`、`YCbCrMatrix`、`ChromaLocationTopField` / `BottomField`；
     - 颗粒保真与实时流水线：`kVTCompressionPropertyKey_ProfileLevel = kVTProfileLevel_HEVC_Main10_AutoLevel`（8-bit 档用 `Main_AutoLevel`）、`AllowFrameReordering = false`（零 B 帧）、`RealTime = true`、`MaxKeyFrameIntervalDuration = 1.0`、4K30 $55 \sim 65\text{\ Mbps}$ / 4K60 $85 \sim 100\text{\ Mbps}$（配 `DataRateLimits`）；
     - 温控自适应 RDO：`.nominal/.fair` 态下死保 `PrioritizeEncodingSpeedOverQuality = false` 以最高 RDO 精度锁住胶片颗粒；仅在升至 `.serious` 时动态切为 `true` 保死帧率。
3. **$0.0\text{\ ms}$ 开录与音画双微队列对齐**：
   - 点击录制第 $0$ 毫秒：Pass 1 直接从 **`VTCompressionSessionGetPixelBufferPool(session)`** 取原生 `CVPixelBuffer` 渲染（100% 硬件零拷贝），第 1 帧调用 `VTCompressionSessionEncodeFrame` 时强制附带 **`kVTEncodeFrameOptionKey_ForceKeyFrame: true`** 生成首帧 IDR。
   - 异步建文件窗口（约 $20 \sim 25\text{\ ms}$）内：编码回调吐出的压缩视频 `CMSampleBuffer`（仅 $\sim 1.5\text{\ MB/帧}$，自带完整 `CMFormatDescription` 与 `colr/hvcC`）暂存入视频微队列；同时 `AVCaptureAudioDataOutput` 吐出的音频包暂存入 **`< 100 KB` 音频环形微队列**。
   - 后台串行队列完成 `AVAssetWriter.startWriting()` 后，以 `firstVideoIDR_PTS` 调用 `startSession(atSourceTime:)`，将视频压缩包（`outputSettings: nil` + `sourceFormatHint`）与所有 `PTS >= firstVideoIDR_PTS` 的音频包一并追赶落盘——**首帧 $0.0\text{\ ms}$ 零丢失、音画 $0.0\text{\ ms}$ 严丝合缝**！
4. **ProRes 422 协议化解耦分流**：
   - 定义统一 `VideoEncoderSinkProtocol`。在 M0 PoC 6 中实测 ProRes 422 LT / 422 走 Passthrough 时的 `colr` 与 `clap` 原子透传兼容性；若存在系统直通层差异，ProRes 分支无缝切换至原生 `AVAssetWriterInput` + 3 帧 `IOSurface` 对齐窄池（$\sim 38\text{\ MB}$），业务层零感知。

#### 2. 10-bit SDR 默认化与 `1-1-1` / `1-13-1` 双轨色彩契约

- **像素绝不妥协**：严禁在编码像素中做 $1.96$ 压暗预补偿（否则微信、B站、小红书及达芬奇全线死黑）。App 取景器 `CAMetalLayer.colorspace` 显式绑定 `CGColorSpace(name: CGColorSpace.itur_709)`（HDR 模式切 `itur_2100_HLG`），确保取景器与系统相册一致。
- **双档输出模式**：
  1. **大师广播档（Tier S/A 默认）**：输出 **10-bit SDR (`x420` + `HEVC Main10`)**，NCLC 标签严格写标准 **`1-1-1`**（`ITU_R_709_2`），零额外硬件编码功耗彻底根除天空/暗墙 8-bit 断层并最大化保留银盐颗粒；颗粒强度 > 60% 时轻提示可一键切 ProRes 422 LT。
  2. **Apple/Web 社交秒发档（设置可选）**：输出 **8-bit SDR (`420v` + `HEVC Main` + Pass 1 $\pm 0.5\text{\ LSB}$ TPDF 抖动)**，NCLC 标签写标准 **`1-13-1`**（Transfer Function `13` = `IEC_sRGB`，**严禁使用代表 Unspecified 的非标 `2`**），100% 兼容老旧第三方软解器与安卓端微信秒发不卡顿。

#### 3. 外拍工业级防丢片装甲（M3 混沌门禁）

- **Pure Cinema 同源原声**：`AVAudioSession` 设为 `.playAndRecord` + **`mode: .measurement`**，与视频共用同一 `AVCaptureSession` 的 `AVCaptureAudioDataOutput`（共享硬件 `synchronizationClock`，禁混用独立 `AVAudioEngine`），经 C++ `-1.0 dBFS` 软膝限幅后封装 `320kbps AAC-LC` 或 ProRes 档 `48kHz/24-bit LPCM`。
- **外麦热插拔不断录**：监听 `AVAudioSession.routeChangeNotification`，当录制中途蓝牙/USB-C 无线麦意外断开时，在音频管线注入极短静音垫帧（Silence Padding）平滑过渡回机身麦克风，严防 `AVCaptureSession` 时间戳断流停录。
- **后台抢救与磁盘看门狗**：注册 `UIApplication.beginBackgroundTask` 应对来电/切后台中断，确保 `.mov` `moov` 原子安全封包；录制期每秒 1 次检查 `URLResourceKey.volumeAvailableCapacityForImportantUsageKey`，外接 USB-C SSD 或机身存储剩余 $< 1.5\text{\ GB}$ 时自动触发保护停录并弹窗提示。

---

### 3.5 $EV_{100}$ 照度门控 CCT、Camera Control 与 120Hz 零重绘 UI

| 核心模块                         | iOS v1.1 终局落地规范                                                                                                                                                                                                                                                                                   |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **无可变光圈高光优先 AE**             | 砍除可变光圈逻辑。利用 Pass 0A 融合产出的 15fps $Y_{\text{p99}}$ 驱动录前高光优先 AE + 陀螺仪运动快门底线（静止 $1/48\text{\ s}$ vs 运动 $1/100\text{\ s}$）；**开录瞬间 `setExposureModeCustom` + `setWhiteBalanceModeLocked` 100% 硬件锁死**；强光快门超限时温和提示加装外挂 ND 滤镜。                                                                             |
| **$EV_{100}$ 照度门控保护 CCT 反算** | 由当前镜头光圈 $N$、快门 $t$ 与感光度实时解算真实场景照度：$EV_{100} = \log_2(N^2 / t) - \log_2(\text{ISO} / 100)$。仅当 **`CCT < 3800K` 且 $EV_{100} \le 7.5$**（在 $EV_{100} \in [7.0, 8.5]$ 区间用 `smoothstep` 平滑过渡）时启用双照度暖偏阻尼，且最大衰减幅度封顶 **`30%`**——零硬件成本完美区分“户外金色夕阳（$EV_{100} \ge 9$，保留暖调）”与“室内昏暗暖光灯（$EV_{100} \le 7$，消除橘子脸）”。 |
| **Camera Control & 机械触感**    | iOS 18+ 接入原生 `AVCaptureEventInteraction` + `AVCaptureControl`（物理滑动调节 LUT 混合度/EV，全按瞬态开录），旧机型回退音量键；配合 `CoreHaptics` 定制棘轮脉冲复刻松下 S9 拨盘阻尼感。                                                                                                                                                            |
| **SwiftUI 零重绘隔离铁律**          | `CAMetalLayer` 独占底层全屏取景，上方**严禁叠加 `.ultraThinMaterial` / `.blur()`**；高频刷新组件（30Hz/15Hz 音频电平表、AE 偏移标尺、录制计时器）**强制封装为独立叶子 `@Observable` 组件 + SwiftUI `Canvas` 绘制**，严禁绑定在根视图 `ObservableObject` 上触发大视图树 Diff（录制期根视图重绘门禁锁死为 **`0 次/秒`**）。                                                                |

---

## 第四章：硬件能力分级矩阵与热管理低功耗终局矩阵

### 4.1 iOS 机型硬件分级矩阵（Capability-Driven，零型号硬编码）

启动时由 `CapabilityProbe.swift` 实时扫描硬件能力生成不可变 `CapabilityMatrix`（内置 **`forceTierBMock`** 调试开关，支持单台 Pro 机型 100% 回归所有降级分支）：

| 能力分级                        | 硬件探测准入条件                                                               | 默认底片与编码输出                                                                                        | 核心解锁特性                                                                                                                              |
| --------------------------- | ---------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------- |
| **Tier S（满血电影机）**           | 支持 `.appleLog` + 4K60 `x420` + ProRes 硬编 + Apple8/Apple9+ GPU          | **`kMaster10BitAppleLog`**<br>默认 **10-bit SDR (`HEVC Main10`, `1-1-1`)** 或 **ProRes 422 LT/422** | 全量解锁：Apple Log 原生线性化、SLC 双输出 4K60、外接 USB-C SSD ProRes 直录、EDR 取景、Camera Control、ISO 21496-1 Gain Map 抓拍、V2.0 Pure Apple Log / HDR 直出 |
| **Tier A（标准 10-bit 旗舰）**    | 不支持 `.appleLog`，支持 `.HLG_BT2020` 10-bit `x420` + Apple7+ GPU + 4K30/60 | **`kMaster10BitHlg`**<br>默认 **10-bit SDR (`HEVC Main10`, `1-1-1`)**                              | 完整 V1.0 核心体验：10-bit HLG 场景线性化、双 LUT 折叠、双域分治微金字塔、SLC 双输出、`VTCompressionSession` $0\text{\ ms}$ 开录、$EV_{100}$ 门控 CCT                  |
| **Tier B（基础兼容 / 极寒 / 社交档）** | 仅支持 8-bit `420v` 或开启 `forceTierBMock` / 高温降级 / 社交 `1-13-1` 档           | **`kArctic8Bit709`**（锁死 `.sRGB`）<br>**8-bit SDR (`HEVC Main` + TPDF 抖动)**                        | 路径 B 软膝降级沙盒、空间三频段、$\pm 0.5\text{\ LSB}$ 零断层抖动、8-bit 零拷贝录制；屏蔽 ProRes 与 V2.0 Pure Log                                                 |
| **拦截（不支持）**                 | `< iOS 17.0`、不支持 3D `rgba16Float` 纹理或无稳定 `420v` 采集                     | —                                                                                                | 启动友好拦截提示，绝不引入破坏管线纯净度的兼容补丁                                                                                                           |

### 4.2 录制期机身热管理与低功耗终局矩阵（“保母片、削监看”铁律）

由 `ThermalPowerGovernor.swift` 统一订阅 `ProcessInfo.thermalStateChangedNotification` 与 `2 Hz` 低频姿态监测，纯调度层驱动，零侵入底层色彩与编码核心：

| 机身温控 / 场景状态                                                                                        | 母片录制管线（Pass 0 + Pass 1 + 编码器）                                                                            | 屏幕取景监看管线（Pass 2 + OLED ProMotion）                                                                                                                                                                                                                                     | 真实整机省电收益                                                                                       | 用户感知与 HUD 交互                       |
| -------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- | ---------------------------------- |
| **1. 常温态 (`.nominal`)**<br>机身 $< 39^\circ \text{C}$                                                | **100% 满血**：<br>• Pass 0 每帧 1:1 实时计算（严禁隔帧复用！）<br>• Pass 1 双输出满帧率写出<br>• VideoToolbox 最高 RDO 保颗粒          | **100% 满血丝滑**：<br>• 4K60 下取景器跑满 60fps（杜绝横摇跟拍卡顿）<br>• HDR/Log 正常激发 EDR（SDR 锁死 `wantsEDR = false`）                                                                                                                                                                      | 基准线<br>*(已靠 SLC 双输出与零拷贝较传统管线省电 ∼ 40%)*                                                         | 满血丝滑跟拍，无任何降级提示                     |
| **2. 刚温热 (`.fair`)**<br>$\sim 39.5^\circ \text{C} \sim 41.5^\circ \text{C}$<br>**【提前温和削峰】**        | **100% 满血（母片神圣不可侵犯！）**：<br>• Pass 0 依然每帧 1:1 实时计算<br>• 4K60 母片依然真 60fps + 最高 RDO 编码                      | **监看侧静默省电**：<br>• 4K60 奇数帧绑定 `NoPreviewWrite` 静态 PSO 并跳过 Pass 2 + `nextDrawable()`<br>• 偶数帧 `afterMinimumDuration(0.032)` + `CAFrameRateRange(24,30,30)` 无抖动锁死 30Hz<br>• Pass 2 在 $1.5\text{\ s}$ 内将 `uMaxEdrHeadroom` 软钳位至 `1.0`（零黑闪卸载 EDR 高压）<br>• 音频电平表 UI 降为 15Hz | **立省 $\sim 0.5 \sim 0.75\text{\ W}$**<br>*(将机身温度死死按在 $41^\circ \text{C}$ 平衡线，阻止升入 `.serious`)* | 母片 $0$ 损；取景器右上角点亮极简微标 `VF 30p ECO` |
| **3. 三脚架暗场监看**<br>录制无触控 $> 30\text{\ s}$ 且 `2Hz` 陀螺仪 $\Vert\omega\Vert < 0.05\text{\ rad/s}$，或手动开启 | **100% 满血**：<br>• 母片录制毫发无损                                                                               | **深度压暗 OLED 电老虎**：<br>• Pass 2 软钳位关 EDR + `uCinemaDimFactor = 0.3`（全屏像素压暗 70%）<br>• 取景器刷新率降为 24Hz<br>• 顶层透明拦截层吞噬唤醒/关闭点击（严防穿透误触对焦）                                                                                                                                     | **立省 $\sim 0.8 \sim 1.4\text{\ W}$**<br>*(固定机位访谈/空镜长录续航延长近一倍)*                                 | 浮现 20% 微亮提示：`[三脚架节能监看 · 轻触恢复 \     |
| **4. 严重发热 (`.serious`)**<br>$> 44.5^\circ \text{C}$ 酷暑保命<br>*(达 `.critical` 自动封包安全停录)*             | **保帧率底线防御**：<br>• `PrioritizeEncodingSpeedOverQuality = true`<br>• Pass 1 径向 4-Tap 解锐退化为 1-Tap（切换静态 PSO） | • 维持 `.fair` 的 30Hz 监看与 `uMaxEdrHeadroom = 1.0` 软钳位<br>• 非录制待机态温和提示一键切“极寒 8-bit / 30fps”                                                                                                                                                                              | **再省 $\sim 0.3\text{\ W}$**                                                                    | 点亮橙色温控预警图标，死保录制不断片、不掉帧             |

---

## 第五章：工程目录结构、6 项 M0 真机 PoC 与 $28 \sim 33$ 天冲刺排期

### 5.1 跨平台零重复目录结构（v1.1 定稿）

```text
Halation65/
├── core/color/                               # [100% 复用现 cpp/color/] 纯 C++17 零依赖静态库
│   ├── CMakeLists.txt                        # PC 端 Debug / Release-LTO / ASan 编译与单测入口
│   ├── lut_types.h                           # 含 kMaster10BitAppleLog 三轨枚举
│   ├── cst_transform.h / .cpp                # 补齐 AppleLogToLinear() & DR-008 BT.1886(2.4) 锁死
│   └── ... (cube_parser / mobius_align / color_science / lut_baker / tetrahedral_ref)
├── tests/native_color_unit/                  # PC 端 CTest 门禁套件 (含 Step 5 CIEDE2000 & 零堆分配压测)
└── ios/                                      # [iOS 原生工程，Xcode + Swift + ObjC++ + Metal]
    ├── Halation65.xcodeproj
    ├── App/                                  # Info.plist / Entitlements / Halation65App.swift
    ├── Bridge/                               # 极薄 Objective-C++ (.h/.mm) 胶水层 (零业务逻辑)
    │   ├── LutEngineBridge.h / .mm           # 封装 LutBaker33 / CubeParser / OpticalModulator / AudioLimiter
    │   └── MetalPipelineBridge.h / .mm       # CVMetalTextureCache 双平面映射与 3D LUT 三槽同步
    ├── Camera/                               # AVFoundation 单摄定配、分级睡眠与热功耗治理
    │   ├── CapabilityProbe.swift & DeviceTierPolicy.swift
    │   ├── CameraSessionManager.swift        # 物理单摄 + .standard 防抖 + 8s 隔帧丢弃 + 45s 帧门控深睡眠
    │   ├── ThermalPowerGovernor.swift        # 四态温控调度(.fair 30Hz/EDR软钳位) + 2Hz 陀螺仪三脚架暗场门控
    │   ├── ExposureAEController.swift        # 15fps Y_p99 AE + EV100 照度门控 CCT + 录中硬件全锁死
    │   └── CameraControlHandler.swift        # iOS 18+ Camera Control + 音量键回退
    ├── Renderer/                             # Metal 无分支空间三频段引擎
    │   ├── MetalRenderer.swift               # Function Constants PSO 家族 + Semaphore(3) + 0.032s ProMotion 步进
    │   ├── MicroPyramidResources.swift       # 640->320->160 Private 纹理 + UMA Shared 3槽直方图缓冲
    │   ├── LutTextureRing.swift              # 3 张独立 33^3 rgba16Float 3D MTLTexture 无锁环形槽
    │   └── Shaders/
    │       ├── CommonUniforms.h              # Swift/ObjC++/Metal 共享 16B 对齐结构体与 Function Constant 索引
    │       ├── Pass0PyramidAndHist.metal     # Pass 0A + 256-bin 直方图单核融合 + 双域分治(<=32.0h) + 0B/0C
    │       ├── Pass1MainOptical.metal        # 静态 PSO: IDLE 1080p / REC 双输出 / REC NoPreviewWrite(.fair奇数帧)
    │       └── Pass2Display1Tap.metal        # 极简 1-Tap linear + 旋转 + XPAN + uMaxEdrHeadroom 软钳位 + 暗场乘数
    ├── Media/                                # 零拷贝预热编码与防丢片装甲
    │   ├── VideoEncoderSinkProtocol.swift    # 统一编码协议 (解耦 VT Passthrough 与 ProRes 窄池回退)
    │   ├── VTPrewarmEncoderSink.swift        # VTCompressionSession 预热池 + 首帧IDR + colr前移注入
    │   ├── VideoRecorderCoordinator.swift    # 音画双微队列 firstVideoIDR_PTS 对齐 + Passthrough 封装 + 后台/磁盘看门狗
    │   ├── PureCinemaAudioPipeline.swift     # .measurement 同源时钟采集 + 外麦热插拔静音垫帧 + C++ 软膝限幅
    │   └── GainMapPhotoCapture.swift         # iOS 18+ ISO 21496-1 Gain Map 抓拍
    ├── LutAssets/                            # 配方管理、FilePicker 导入与二维码分享
    └── UI/                                   # 松下 S9 极简 120fps SwiftUI (叶子 @Observable + Canvas + 暗场触控吞噬层)
```

### 5.2 Day 1 ~ Day 5 立即执行作战室与全周期排期表（$28 \sim 33$ 有效工作日）

| 冲刺阶段                        | 时间窗口                                       | 核心交付物（Deliverables）                                                                                                                    | 硬性验收门禁（Exit Gate）                                                                                                                                                              |
| --------------------------- | ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Phase 1：M1 色彩核心封板**       | **Day 1 ~ Day 2**<br>（2 天 / 48h）           | 1. `cst_transform` 补齐 `AppleLogToLinear()` 闭式分段逆变换；<br>2. `DR-008` 锁死 `BT.1886 (Gamma 2.4)` 解码 Base/Look LUT；<br>3. Step 5 全链路黄金基准单测闭环 | • PC 端 CTest Debug/Release-LTO/ASan 100% 绿灯<br>• 24 色卡 + 16 灰阶 CIEDE2000 Mean $< 0.5$, Max $< 1.2$<br>• 烘焙热路径 **0 次动态内存分配**，$< 1.2\text{\ ms}$，打 Tag 冻结                        |
| **Phase 2：iOS M0 真机 PoC**   | **Day 3 ~ Day 5**<br>（3 天 / 72h）           | 单页面无 UI 的 Xcode 真机验证靶场，跑通下节 **PoC 1 ~ PoC 6** 全套底层实测                                                                                   | • Instruments 签字：Pass 0+1(双输出)+2 总 GPU 耗时 $< 5.5\text{\ ms}$<br>• 开录首帧延迟 **`0.0 ms`**，无 `colr` 丢失，无颗粒跳变<br>• 8s/45s 待机睡眠及 `.fair` `0.032s` 30Hz 监看 + EDR 软钳位 **$0$ 闪烁 $0$ 吞帧** |
| **Phase 3：M2 Metal 管线**     | **Day 6 ~ Day 11**<br>（6 天）                | 双平面零拷贝、Pass 0A+Hist 融合、双域分治、Pass 1 SLC 双输出与 `NoPreviewWrite` 变体、Pass 2 1-Tap 软钳位、Chroma 校准                                             | • 4K60 连续预览/录制无掉帧，太阳直射边缘零 `NaN` 黑块<br>• 开录瞬间及 `.fair` 切入瞬间取景器锐度、颗粒、曝光 100% 零黑闪零跳变                                                                                              |
| **Phase 4：M3 录制与防丢片**       | **Day 12 ~ Day 18**<br>（6.5 天）             | `VTCompressionSession` 预热池、10-bit SDR Main10、ProRes 分流、音画微队列同步、外麦热插拔、后台抢救与 $1.5\text{\ GB}$ 磁盘看门狗                                      | • 20 分钟长录音画漂移 $< \pm 2\text{\ ms}$，QuickTime/达芬奇/微信色彩达标<br>• **混沌测试门禁**：录制中拔 USB-C 麦、弹闹钟、切后台、模拟满盘 100% 落盘可播 `.mov`                                                             |
| **Phase 5：M4 光学与热控协同**      | **Day 19 ~ Day 24**<br>（5.5 ~ 6 天）         | 15fps $Y_{\text{p99}}$ 高光 AE、录中全锁死、$EV_{100}$ 照度门控 CCT、`.standard` 防抖锚点解耦、`ThermalPowerGovernor` 四态热控 + 三脚架暗场、Camera Control           | • 户外夕阳暖调零误杀，手持微颤暗角零晃动<br>• 模拟 `.fair` 与三脚架暗场实测省电 $> 0.5 \sim 1.0\text{\ W}$ 且首触唤醒 100% 不误触对焦                                                                                   |
| **Phase 6：M5 UI 与 V1.0 封板** | **Day 25 ~ Day 31+**<br>（6 ~ 7 天 + Buffer） | 松下 S9 双 LUT 滚轮、三频段拨杆、2D 白平衡盘、XPAN 遮罩、叶子 `Canvas` 30Hz/15Hz 电平表与全机型双模回归封板                                                               | • **Instruments SwiftUI Body Counter 审计**：取景与录制期根视图重绘次数强制为 **`0 次/秒`**                                                                                                         |

### 5.3 iOS M0（Day 3 ~ Day 5）必须签字过关的 6 项硬核真机 PoC

1. **PoC 1 — 物理单摄与能力底牌探测**：枚举全物理定焦镜头、4K24/30/60 `appleLog` / `HLG_BT2020` / `sRGB` 格式、`.standard` 防抖兼容性、ProRes 硬编及 Camera Control 状态，确认零虚拟多摄混入。
2. **PoC 2 — `x420` MSB 精度验身与 3 槽 3D LUT 无锁热切**：实拍渐变白墙渲染 `fract(Y_full * 64.0)` 验证 16 级丝滑过渡（真 10-bit 零截断），同时高频滑动 LUT 混合比验证 `DispatchSemaphore(3)` 下零撕裂零气泡。
3. **PoC 3 — Pass 0A + 256-bin 直方图单核融合与双域防 `NaN` 压测**：对准正午强反光金属/灯丝实测微金字塔 `<= 32.0h` 钳位零 `NaN` 黑块，并用 Metal System Trace 验证融合 Compute Kernel 耗时与 UMA 环形槽无阻塞读取。
4. **PoC 4 — Pass 1 SLC 双输出带宽、Chroma 相位与颗粒零跳变标定**：用 Metal GPU Counters 实测录制态 `quad_shuffle_xor` 同时写 `4K x420 + 1080p bgr10a2` + Pass 2 `1-Tap` 总耗时（目标 $< 5.5\text{\ ms}$）与 SLC 命中率；校准 `texCamUV` 相位偏移，并标定 `kPreviewGrainCompGain`（约 `1.35h`）确保 IDLE 切 RECORDING 瞬间取景器锐度与颗粒零跳变。
5. **PoC 5 — 待机两级睡眠、录制 `.fair` 30Hz 步进与软钳位卸载 EDR 功耗验证**：用 Instruments Energy Log 实测 8s 隔帧丢弃、45s 钳位锁参息屏（100 次第 2 帧门控唤醒 $0$ 闪 $0$ 崩），以及模拟 `.fair` 态 `afterMinimumDuration(0.032)` 锁 30Hz（验证 $59.94\text{\ fps}$ 下 $0$ 吞帧抖动）+ `uMaxEdrHeadroom` $1.5\text{\ s}$ 软钳位（验证 $0$ 黑闪与真实功耗降幅）。
6. **PoC 6 — `VTCompressionSession` 预热池零拷贝、首帧 IDR、`colr` 透传与 ProRes 分流验证**：实测预热池取帧零隐式拷贝、首帧强刷 IDR + 音画双微队列 $0.0\text{\ ms}$ 对齐落盘；用 `ffprobe` / MP4Box 核验输出 `.mov` 完整包含 `1-1-1` / `1-13-1` `colr` 与 `tkhd` 原子，同时敲定 ProRes 422 LT 走 Passthrough 或原生窄池的最终路由。

---

## 第六章：红蓝对抗评审决议闭环档案（ADR Closure Log）

原 v1.0 第六章暴露的争议议题、底层微架构隐患及外部专家降功耗提议，经红蓝多轮高强度博弈已全部转化为锁定架构决议（**100% CLOSED**）：

| 决议编号           | 评审议题与底层暗坑                               | 终局裁决状态                           | 锁定执行方案摘要                                                                                                                                                                                                            |
| -------------- | --------------------------------------- | -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **ADR-iOS-01** | Apple Log 下空间三频段操作域选择                   | **CLOSED（双域分治）**                 | 红晕走轻量近似线性光域并钳位 `<= 32.0h` 防 `NaN`；解锐与逆 LTM 局部统计走感知均匀平方根/对数域，兼顾跨底片物理一致性与零黑边 Halo。                                                                                                                                    |
| **ADR-iOS-02** | Pass 1 直写 YUV 与 Pass 2 回读带宽矛盾           | **CLOSED（SLC 双输出 + 1-Tap）**      | 录制态 Pass 1 单核同时写出 `4K x420` 与 `1080p bgr10a2`（乘 `~1.35h` 颗粒补偿）；IDLE 态 Y 走硬件 $2 \times 2$ 均值且 UV 保持 `1:1` 隔离；Pass 2 统一退化为 `1-Tap linear` 读 1080p。                                                                    |
| **ADR-iOS-03** | SDR `1-1-1` Gamma Shift 与 `DR-008` 解码基准 | **CLOSED（双轨标准标签）**               | 像素严禁做 $1.96$ 压暗；`DR-008` 锁死 `BT.1886 (2.4)` 解码 Look LUT；Tier S/A 默认 **10-bit SDR (`HEVC Main10`, `1-1-1`)**，设置提供 **8-bit 社交兼容档 (`1-13-1` sRGB)**，禁用非标 `1-2-1`。                                                      |
| **ADR-iOS-04** | 4K 单流待机功耗与动态改帧率闪烁                       | **CLOSED（分级无闪节流）**               | 废除动态改 `activeVideoMinFrameDuration`；默认推 24/30fps；待机 60fps 档采用“8s 静止 GPU 隔帧丢弃 + 45s 钳位锁参息屏 `stopRunning` + 第 2 帧有效渲染门控唤醒”。                                                                                           |
| **ADR-iOS-05** | 无红枫传感器下 CCT 反算夕阳误判                      | **CLOSED（$EV_{100}$ 照度门控）**      | 引入真实照度 $EV_{100}$ 门控，仅当 `CCT < 3800K` 且 $EV_{100} \le 7.5$（平滑过渡）时启用暖偏阻尼，最大衰减封顶 `30%`。                                                                                                                               |
| **ADR-iOS-06** | 瞬态开录 I/O 阻塞、内存拷贝与颗粒保真                   | **CLOSED（VT 预热池 + Passthrough）** | 采用 `VTCompressionSessionPrepareToEncodeFrames` 零功耗预热、原生池零拷贝取帧、首帧强刷 IDR、`VTSessionSetProperty` 前移注入 `colr`、音画双微队列对齐及异步 `AVAssetWriter` Passthrough 落盘。                                                               |
| **ADR-iOS-07** | 防抖画面延迟与暗角随 EIS 晃动                       | **CLOSED（锚点拆分）**                 | 启用 `.standard` 低延迟防抖；$\cos^4\theta$ 暗角死锁画幅几何中心 `(0.5, 0.5)`，仅径向解锐低通跟随内参等效焦距。                                                                                                                                        |
| **ADR-iOS-08** | 外拍异常断录与 SwiftUI 高频刷新卡顿                  | **CLOSED（装甲门禁 + 叶子隔离）**          | 落地外麦断开静音垫帧回退、后台任务抢救封包、$1.5\text{\ GB}$ 磁盘看门狗；30Hz/15Hz UI 指示器强制使用独立叶子 `@Observable` + `Canvas`，根视图录制期 `0 次/秒` 重绘。                                                                                                   |
| **ADR-iOS-09** | 录制期降功耗红线：Pass 0 隔帧复用 vs 监看侧热控削峰         | **CLOSED（枪毙 Pass 0 复用，落地四态热控）**  | 永久拉黑 Pass 0 隔帧复用（防 4K60 慢放 $32\text{\ px}$ 红晕脱节）；常温保 60fps 监看；`.fair` 态启用 `NoPreviewWrite` 静态 PSO + `0.032s` NTSC 容差锁 30Hz 监看 + Pass 2 `uMaxEdrHeadroom` $1.5\text{\ s}$ 软钳位无闪卸载 EDR；配套 `2 Hz` 陀螺仪三脚架暗场监看与首触吞噬防误对焦。 |
