# 鸿蒙原生 Real-Time LUT 影像引擎技术预研书（重构版 v2.1）

> **文档定位**：本技术预研书面向 HarmonyOS 6.1+（API 24+）原生影像生态，围绕“**达芬奇级确定性色彩与双 LUT 叠加**、**无反有机质感与鸿蒙物理硬件红利**、**顺应麒麟 Maleoon GPU 硬件特性的 AFBC 零拷贝管线**、**全链路工程稳定与前置真机 PoC 闭环**”四大支柱，对标松下 LUMIX S9 与 iOS 端 Kino / Halide，确立既具跨平台技术代差、又能在真机稳定落地的最终架构方案。

---

## 一、 核心需求与架构重构总纲

为确保项目不陷入“纸面理想化”、“色彩科学误区”或“移动 GPU 驱动暗坑”，本版架构确立 **5 项核心底层定型**：

1. **色彩科学分层解耦**：彻底取消在 V1.0 SDR 8-bit 成品信号上强行叠加 AgX / 线性 CAT16 的“二次色调映射”方案。V1.0 专注**逆向中和 + 松下 S9 式双 LUT 叠加 + 零带宽程序化胶片颗粒**；待 V2.0 接入 10-bit `BT2020_HLG` 物理高动态底片后，再启用真·AgX / OpenDRT 与线性 CAT16。
2. **顺应 Maleoon GPU 的 AFBC 压缩 RGBA + 硬件流式 CSC 路线**：放弃存在兼容与掉 AFBC 风险的 `GL_EXT_YUV_target` 及 Vulkan Compute 硬写 Multi-planar YUV。V1.0 采用 **OpenGL ES 3.2 直接渲染 AFBC 压缩 `RGBA8`** 至编码器 `OHNativeWindow`；V2.0 演进 Vulkan 时采用 **`VK_OHOS_surface` 光栅化渲染 `VK_FORMAT_A2B10G10R10_UNORM_PACK32` Swapchain**（或配合鸿蒙 VPE），由 VPU/DSS 硬件 CSC 单元流式（On-the-fly）完成 YUV 转换。
3. **双轻量独立 Draw Call 隔离编码与预览**：规避 4K 编码与 1080p 预览分辨率不同无法 MRT 的限制，通过**复用同一份输入纹理与 3D LUT 的两次独立极简 Draw Call**，实现零中间 FBO 落地，并彻底隔离“纯净成片”与“带辅助监看线的预览画面”。
4. **重塑 NPU 与专业监看（防 Atomic Stall）**：彻底砍掉导致“色彩呼吸效应（Color Breathing）”的录中 $2 \sim 4\text{\ Hz}$ 动态改色 LUT，将 NPU 转向**录前 AI 场景配方推荐**；斑马纹/伪色零开销融入预览 Pass，**实时直方图剥离为降频稀疏 Compute Shader（Shared Memory 局部归约）**，杜绝全局原子锁停顿。
5. **前置 PoC 与务实排期**：在正式启动业务开发前增设 **Phase 0（1–2 周真机 PoC 验证）**，先行验证 AFBC/HEBC 保活、可变光圈行为、ISP 锐化边界与跨端色差 4 大生死项，V1.0 研发周期锁定为务实的 **8–10 周**。

---

## 专题一：确定性色彩管线与松下 S9 级双 LUT 架构

### 1. 行业痛点与精度基准

市面常规手机 LUT App 的“塑料感与假还原”，主要源于依赖硬件三线性插值（`GL_LINEAR`）、忽略 `.cube` 的 `DOMAIN_MIN / DOMAIN_MAX` 与 1D Shaper 定义，以及未锁定色彩空间元数据导致“取景器、相册与电脑三端不同色”。

我们的色彩管线坚守以下底层标准：

- **完备 C++ `.cube` 解析器**：完整兼容 Adobe Cube LUT 1.0 及达芬奇扩展字段，支持 $17 / 33 / 65$ 及非标节点数、`LUT_1D_SIZE`、`DOMAIN_MIN / DOMAIN_MAX` 与容错清洗，严格遵守 R 轴最快、G 轴次之、B 轴最慢的内存布局。
- **真·GPU 无分支四面体插值（$33^3$ FP16）**：运行时 3D LUT 锁定为 `33x33x33` 的 `GL_RGB16F` / `R16G16B16A16_SFLOAT`（容量约 $216\text{\ KB}$，高命中率常驻移动 GPU L2 缓存）。在 Shader 中直接执行无分支四面体插值，锁定黑白灰主对角线不偏移、天空与肤色渐变零断层，渲染结果与达芬奇对齐至 $\Delta E < 2$。
- **全端确定性色彩封装**：V1.0 显式锁定 Camera Kit 与 `OH_AVCodec` 封装色彩空间为 `BT709_LIMIT` 并严格写入标准 NCLC 元数据，杜绝 sRGB / Display P3 / BT.709 隐式漂移。

### 2. 松下 S9 级“基础影调 + 双 LUT 叠加”零功耗折叠模型

松下 LUMIX S9 Real-Time LUT 封神的核心在于 **Photo Style（基础影调）+ 双 LUT 自由混合（独立不透明度）**。我们通过 **CPU 静态折叠预烘焙（Pipeline Folding）** 实现完全等价的操控体验与零额外 GPU 功耗：

$$\text{LUT}_{\text{final}}(c) = \text{Mix}(\text{LUT}_2(\text{Mix}(\text{LUT}_1(f_{\text{base}}(c)),\ f_{\text{base}}(c),\ \alpha_1)),\ \ldots,\ \alpha_2)$$

- **双层独立控制**：支持用户同时挂载 **LUT 1（基础风格底色）** 与 **LUT 2（创意氛围调色）**，并独立调节不透明度 $\alpha_1, \alpha_2 \in [0, 1]$ 及色温/色调微调。
- **参数变更瞬时烘焙**：仅在用户调整参数或切换配方时，在 CPU 端 $<1\text{\ ms}$ 数学复合为**唯一一张 $33^3$ FP16 3D LUT** 上传 GPU；录制全程锁定不变，确保绝对色彩确定性与极低帧耗。

### 3. V1.0 与 V2.0 分层色彩科学演进（杜绝二次色调映射）

| 维度         | V1.0（SDR 8-bit 确定性轨）                                           | V2.0（10-bit 物理高动态轨）                                                                           |
| ---------- | -------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| **输入信号本质** | `BT709_LIMIT`（Display-Referred，ISP 已做 LTM 与伽马压缩）               | `BT2020_HLG` P010（Scene-Referred，LOFIC 物理单帧高动态）                                               |
| **前置处理**   | **逆向中和**：适当欠曝（$-0.3 \sim -0.7\text{\ EV}$ 保高光）+ 轻量柔化曲线拉平官方生硬反差 | **1D Shaper + 严格数学 CST**（HLG Inverse OETF $\rightarrow$ 线性光 $\rightarrow$ 目标 Rec.709 / V-Log） |
| **高级色彩科学** | 严禁套用 AgX（避免高光发灰、反差塌陷）                                          | 启用 **真·AgX / OpenDRT 路径归白 + 减色饱和度密度 + 线性域 CAT16 色适应**                                         |
| **核心能力**   | 双 LUT 叠加 + 静态肤色保护 + 程序化有机颗粒                                    | 无缝直吃松下 V-Log 社区 `.cube` + 物理柔和过曝滚降                                                            |

---

## 专题二：逼近无反相机的有机质感与鸿蒙物理硬件红利

手机视频的“数码味”由**色彩断层**与**ISP 暴力锐化白边（Overshoot）/ 涂抹感**共同造成。单靠 3D LUT 点运算无法彻底消除空间域数码味，必须采用“**光学物理红利 + 零带宽程序化颗粒 + 硬件色彩锚点**”的组合拳。

### 1. 零带宽开销的“程序化有机颗粒（Procedural Film Grain）”

为在不增加多 Pass 模糊与 DDR 带宽的前提下消除手机 ISP 电子锐化与暗部涂抹感，我们在 LUT Fragment Shader 末尾嵌入极低算力的 ALU 哈希程序化胶片颗粒：

- **亮度自适应权重**：模拟真实银盐颗粒物理分布——在中间调适度凸显质感，在极暗部与极高光平滑衰减，避免暗部彩噪污染与高光发脏。
- **收益**：**零额外 DDR 内存读写**，仅消耗极少量 GPU ALU 周期，即可在视觉心理上瞬间“打散”锐化白边与塑料涂抹感，赋予画面接近松下/富士的有机电影质感。

### 2. 核武器功能：物理可变光圈 $\times$ Auto-Motion（自动 $180^\circ$ 电影快门）

借鉴 iOS 标杆 Kino 的 Auto-Motion 理念，但借助华为旗舰独占的**物理（连续）可变光圈**（API 24+）实现 iPhone 物理层面无法企及的降维打击：

- **一键电影动态模糊**：用户开启“Auto-Motion”后，引擎自动联动 **物理可变光圈 + ISO**，死死锁住 $180^\circ$ 快门角（$t_{\text{shutter}} = \frac{1}{2 \times \text{FPS}}$，如 $24\text{\ fps}$ 锁 $1/50\text{\ s}$，$30\text{\ fps}$ 锁 $1/60\text{\ s}$）。白天户外无需外挂物理 ND 滤镜即可获得丝滑运动模糊；同时收缩至 $f/2.2 \sim f/2.8$ 黄金光圈可压低边缘球差，带来自然光学微反差。
- **三重防翻车护栏**：
  1. **电网防频闪吸附**：室内 $50\text{\ Hz} / 60\text{\ Hz}$ 人工光源下自动吸附至安全快门（如 $1/50\text{\ s}$、$1/100\text{\ s}$），杜绝滚动黑条；
  2. **非连续光圈防闪跳**：步进光圈机型严格执行“**开录前自动定档、开录后锁定物理光圈**”，仅在连续可变光圈旗舰上允许平滑过渡；
  3. **EIS 手持防果冻保护**：高强度 EIS 手持走动时根据 IMU 运动幅度智能限制快门下限，避免慢快门引发的果冻抽搐糊；仅在稳态运镜、三脚架或关闭 EIS 时释放完整 $180^\circ$ 快门角。

### 3. 拥抱“红枫原色多光谱”与“LOFIC”硬件红利

- **红枫原色作为绝对色彩锚点**：关闭上层美颜与 AI 增艳，顺应并锁定华为红枫原色多光谱摄像头底层物理校色后的中性输出作为白平衡基准，从源头杜绝复杂室内灯光下的脏偏色。
- **LOFIC 物理高动态（V2.0）**：直接接入保留物理单帧高光余量的 10-bit P010 洁净流，配合鸿蒙原生 **VPE（Video Processing Engine）** 硬件卸载色彩前处理或转换，再以全局 AgX 影调曲线柔和揉进 `.cube`。
- **拍照/视频同源出片**：V1.0 拍照走红枫校色后的高分 YUV 离屏复用同源 LUT 与颗粒管线，保证夜景降噪与照片/视频完全同色；针对 API 26+ 支持 **`CAMERA_FORMAT_DNG_XDRAW`** 的新旗舰，开辟独占高宽容度无反级显影通道。

### 4. 重构 NPU 与专业监看：录前智能推荐 + 零 Stall 辅助监看

- **录前 AI 场景配方推荐（Kirin NPU / MindSpore Lite）**：取景阶段低频分析画面（逆光人像、夜景霓虹、阴天街拍、森林绿植等），主动推荐最匹配的 LUT 配方与推荐 EV 欠曝值；**一旦点击录制，立即停止所有 AI 色彩干预并全程锁定**，彻底杜绝色彩呼吸效应。
- **像素级监看与统计级监看严格解耦**：
  - **斑马纹（Zebra）与伪色（False Color）**：属于纯像素点运算，直接在**预览 Pass** 的 Fragment Shader 中用几行 `step / smoothstep` 零开销叠加，且绝对不污染编码成片；
  - **实时直方图（Histogram）**：严禁在 1080p Fragment Shader 中直接对 SSBO 执行全局 `atomicAdd`（200 万像素争抢 256 个 Bin 会引发严重 GPU Atomic Stall 与功耗飙升）。改为**每 $2 \sim 3$ 帧（$15 \sim 20\text{\ fps}$ 更新率）触发一次极小 Compute Shader**，仅做 $160 \times 90$ 或 $320 \times 180$ 的稀疏网格采样，并利用 **Workgroup Shared Memory 局部归约**后再合并写入全局内存，耗时 $<0.05\text{\ ms}$，彻底实现零功耗负担。

---

## 专题三：极致稳定的视频拍摄与工程可靠性

1. **Camera Kit 分场景防抖调度**：通过 `isVideoStabilizationModeSupported` 探测各镜头帧率能力——日常手持默认 `AUTO / MIDDLE`；暗光夜景提示切换 `LOW`（侧重 OIS 光学防抖，规避 EIS 鬼影）；三脚架与稳定器一键 `OFF` 换取 100% 满画幅与更低 ISP 负载。
2. **进阶专业杀手锏：Gyroflow 伴随陀螺仪日志（V2.0）**：关闭 EIS 的纯净画幅模式下，后台极低开销线程同步采集高频 IMU 陀螺仪数据，按硬件帧时间戳写入极小 `.gcsv` 伴随文件，无缝接入桌面端开源 **Gyroflow** 实现零果冻效应电影级增稳。
3. **硬件单调时钟透传（零音画漂移）**：底层 C++ 管线严格透传 `OH_NativeImage` 硬件采集单调时间戳至编码器，严禁使用系统壁钟重打标，确保数小时长录零音画偏移。
4. **断电/闪退级防丢片落盘（fMP4）**：进阶录制采用 **Fragmented MP4（fMP4，每 $2 \sim 5\text{\ s}$ 写入独立 `moof+mdat` 分片）**，极端关机或闪退时已录制画面仍 99.9% 完整可读。

---

## 专题四：无损体验的芯片级能效架构（顺应 Maleoon GPU 实战版）

### 1. 第一性原理与设计底线

**底线**：正常录制全程保留清晰、流畅、满帧率的实时取景预览，绝不靠黑屏或抽帧卡顿换续航。  
**功耗真凶**：（1）LPDDR 内存总线搬运量（每 $1\text{\ GB/s}$ 约耗电 $100 \sim 200\text{\ mW}$）；（2）SoC DVFS 电压-频率二次方陡坡（$P \propto C \cdot V^2 \cdot f$）；（3）错用通用算力、打破硬件无损压缩（AFBC/HEBC）或触发 GPU Atomic 争用。

### 2. 端到端低功耗渲染与存储数据流

```text
                                 ┌──► (参数/配方变更时, <1ms) CPU 静态折叠预烘焙
                                 │       [逆向中和 + 双 LUT 混合 + 色温偏置 (+ V2.0 AgX/CAT16)]
                                 │              └──► 唯一 33³ FP16 3D LUT (216KB 常驻 L2 缓存)
                                 ▼
[Camera Kit 单流 + 定焦锁单摄] ──► [OH_NativeBuffer (全链路严格保活 AFBC/HEBC 无损压缩)]
                                                │
          ┌─────────────────────────────────────┼────────────────────────────────────┐
          ▼ (Pass 1: 4K 纯净编码)                ▼ (Pass 2: 1080p 监看预览)            ▼ (每2~3帧, 15~20fps)
[无分支 FP16 四面体 + 颗粒]             [复用输入纹理 + 3D LUT + 颗粒]       [稀疏 Compute Shader]
[GLES RGBA8 / V2.0 Vulkan RGBA1010102]  [+ 零开销斑马纹 / 伪色叠加]          [160x90 + Shared Mem 归约]
          │                                     │                                    │
(AFBC 压缩直写编码器 OHNativeWindow)    (AFBC 压缩直写 1080p XComponent)             ▼
          ▼                                     ▼                            [实时直方图 UI 更新]
[VPU 硬件 CSC 流式转 YUV -> OH_AVCodec] [LTPO 精准锁频 + HWC 硬件直通]       (耗时 <0.05ms, 零 Stall)
[低延迟 P 帧 (无 B 帧)]                  [OLED 零 120Hz 空转 / 零 GPU 合成]
          │
(4~8MB 环形缓冲突发聚合写)
          ▼
[UFS 闪存间歇进入 H8 深度休眠]
```

### 3. 六大芯片级软硬协同降功耗策略

1. **原生 AFBC 压缩 RGBA 直出 + 硬件流式 CSC（彻底避开驱动雷区）**：
   
   - **规避 `GL_EXT_YUV_target` 兼容坑**：`GL_EXT_YUV_target` 历史上主要由高通 Adreno 推动，在 Mali / 华为自研 Maleoon GPU 的鸿蒙 GLES 驱动上，极易出现未暴露该扩展或渲染至 `OHNativeWindow` 时隐式回退为 Linear 布局（破坏 AFBC）的风险。
   - **V1.0 稳健最优解**：采用 **OpenGL ES 3.2 + `OES_EGL_image_external`**，直接渲染 **AFBC/HEBC 压缩的 `RGBA8`** 至 `OH_VideoEncoder_GetSurface()` 提供的 `OHNativeWindow`。当该压缩 Buffer 交付 VPU（编码器）或 DSS（显示合成）时，芯片内部硬件色彩转换单元（CSC）会在读取 AFBC 压缩块的同时**流式（On-the-fly）转为 YUV**，并不会在 DDR 中额外写出 $33.2\text{\ MB}$ 的未压缩 RGBA 副本。
   - **V2.0 Vulkan 高稳演进**：彻底放弃 Compute Shader 硬写 Multi-planar P010（极难生成华为私有 AFBC/HEBC 压缩头）。升级 Vulkan 时，通过鸿蒙 **`VK_OHOS_surface`** 扩展将编码器 `OHNativeWindow` 创建为 **`VK_FORMAT_A2B10G10R10_UNORM_PACK32` Swapchain**，走标准光栅化后端保活硬件压缩写回并由硬件 CSC 流式转换；或配合鸿蒙原生 **VPE（Video Processing Engine）**，让固定功能硬件完成最终的 P010 转换与硬件压缩。

2. **双轻量独立 Draw Call 隔离编码与预览（零中间 FBO）**：
   
   - 鉴于 GLES/Vulkan 的 MRT（多渲染目标）要求所有 Attachment 分辨率严格一致，无法在单个 Render Pass 内同时输出 4K 编码与 1080p 预览，且预览叠加的斑马纹/伪色绝不可写入成片，我们采用**两次超轻量独立 Draw Call（完全复用同一份 `OH_NativeImage` 与 3D LUT）**：
     - **Pass 1（4K 编码）**：采样相机纹理 + 3D LUT + 颗粒 $\rightarrow$ 直写 4K 编码器 `OHNativeWindow`；
     - **Pass 2（1080p 预览）**：同样采样相机纹理（受 L2 Cache 与 AFBC 加持，1080p 降采样读取带宽极微）+ 3D LUT + 颗粒 + 斑马纹/伪色 $\rightarrow$ 直写 1080p 预览 `XComponent`。
   - **收益**：彻底消除中间 FBO 写回 DDR，天然隔离纯净成片与监看叠加层，且在 4K 与 1080p 异构分辨率下实现最低总功耗。

3. **端到端 AFBC/HEBC 硬件无损压缩保活**：
   
   - 严苛审计视频主通路中所有 `OH_NativeBuffer` 与 `OHNativeWindow` 的 `Usage` 标志位，**绝对禁止任何 `CPU_READ / CPU_WRITE` 标志污染视频主通路**，避免破坏硬件压缩（典型压缩率 40% ∼ 55%）或触发驱动隐式拷贝（Hidden Blit）。

4. **LTPO 刷新率精准锁频 + HWC 硬件图层直通**：
   
   - 通过鸿蒙 `DisplaySync` / `OH_NativeWindow` 预期帧率投票，录 $30\text{\ fps}$ 锁 $30\text{\ Hz}$、录 $60\text{\ fps}$ 锁 $60\text{\ Hz}$，消灭 $120\text{\ Hz}$ 空转与帧间隔微抖动；预览 `XComponent` 设为独立无遮挡硬件图层，严禁叠加全屏 `backdropBlur` 或圆角裁切，通过 `OH_NativeWindow_NativeWindowHandleOpt` 将旋转/缩放交由 DPU 固定硬件完成，让 GPU 退出屏幕合成。

5. **GPU 微架构压榨 + 降频稀疏直方图（死守 DVFS 电压地板）**：
   
   - 四面体插值采用纯算术 `mix / step` **全无分支实现**，消除 Wavefront 分支发散；除 UV 坐标保留 `highp` 外，色彩与颗粒计算全程 **原生 FP16 打包（`mediump` / `f16vec4`）**，ALU 吞吐翻倍且寄存器占用减半。
   - 直方图采用 **$15 \sim 20\text{\ fps}$ 稀疏网格 Compute Shader + Shared Memory 局部归约**，彻底消除全局原子锁阻塞，避免把 GPU 顶上高压高频档位。

6. **CPU 超大核深睡 + 定焦锁单摄 + 无 B 帧与 UFS 突发聚合写**：
   
   - 录制热路径彻底断绝每帧 N-API 跨语言通信与帧内 `malloc`/GC，配合鸿蒙线程 QoS / FFRT 将极轻量提交固定在中/小核，让超大核稳睡 C-state；提供“定焦模式（Prime Lens）”物理锁定单摄，切断备用广角/长焦 CMOS 与 OIS 待命供电。
   - 编码锁定 **Low-Delay P 帧（IPPP...）** + 黄金能效 HEVC 码率（4K 30fps 约 $35 \sim 45\text{\ Mbps}$）；封装层设立 $4 \sim 8\text{\ MB}$ 环形缓冲每 $1 \sim 2\text{\ s}$ 顺序突发写盘，放任 UFS 闪存 95% 时间进入 **H8 深度休眠**。同时提供可选的“三脚架息屏伴侣模式”与 `@ohos.resourceschedule.systemload` 高温强制刷盘安全防线。

---

## 专题五：鸿蒙软硬协同护城河与产品生态

### 1. 难以复制的跨平台技术矩阵

| 鸿蒙专属软硬件/产品能力               | 我们的深度放大方式                                                 | 形成的竞争代差                        |
| -------------------------- | --------------------------------------------------------- | ------------------------------ |
| **物理（连续）可变光圈**             | 联动 **Auto-Motion** 锁死 $180^\circ$ 快门角 + 黄金光圈微反差           | iPhone 物理层面完全无法实现，户外免挂 ND      |
| **红枫原色多光谱摄像头**             | 锁定为绝对白平衡锚点，保障复杂灯光下套 `.cube` 不偏色                           | 彻底告别手机 LUT 室内脏色顽疾              |
| **双 LUT 配方 + 程序化颗粒**       | CPU 折叠零带宽颗粒 + **Recipe 二维码一键分享**                          | 对标松下 S9 / LUMIX Lab，形成传播与商业化闭环 |
| **LOFIC + VPE（V2.0）**      | 10-bit P010 洁净流 + Vulkan `RGBA1010102` / VPE 硬件卸载 + 真·AgX | 摆脱多帧鬼影与塑料 HDR，逼近无反宽容度          |
| **LTPO + HWC + AFBC/HEBC** | 压缩 RGBA 直出 + VPU 流式 CSC + 双轻量 Draw Call + 零 GPU 合成        | 第三方 4K 实时 LUT 亮屏录制温控天花板        |

### 2. LUT 配方（Recipe）分享生态

将「基础中和曲线 + LUT 1 + LUT 2 + 双层不透明度 + 颗粒强度 + 色温/色调偏置 + 默认欠曝 EV」打包为极轻量的 `.json` 或专属二维码，支持用户像松下 LUMIX Lab 一样一键扫码导入、导出与社区分享“胶片配方”，构建高粘性创作者生态。

---

## 专题六：务实工程演进路线（前置 PoC 驱动）

为避免在底层驱动与系统特性上盲目投入，项目严格划分为 **3 个里程碑阶段**：

### Phase 0：真机硬核 PoC 验证期（1–2 周，生死决策关）

在华为旗舰真机上构建极简 NDK Demo，**必须先验证通过以下 4 项指标，再启动业务 UI 开发**：

1. **AFBC/HEBC 保活与带宽温控实测**：在 Maleoon GPU 上验证 `OH_NativeImage` $\rightarrow$ GLES 渲染 `RGBA8` 至 `OH_VideoEncoder_GetSurface()` $\rightarrow$ VPU 硬件流式 CSC 编码链路是否全程保活 AFBC/HEBC（通过 `hidumper` 与 Profiler 实测 DDR 带宽及 4K 60fps 亮屏连录 15 分钟温控曲线），并实测双轻量 Draw Call 的真实帧耗。
2. **可变光圈录像行为探测**：实测 Camera Kit 录中或录前调整物理光圈是否会引发画面闪烁、AF 重新抽搐或帧率掉帧，敲定各机型的精确控制策略。
3. **ISP 默认锐化可控性探测**：全面探测鸿蒙 Camera Kit 底层参数，摸清能否降低或关闭视频流默认锐化度（若能降低，画质质感将直接跃升一个台阶）。
4. **跨端色彩一致性闭环**：实测录出的 `BT709_LIMIT` 成片在鸿蒙自带相册、微信传输、桌面端达芬奇与 QuickTime 中打开是否完全零色差。

### V1.0：首发惊艳版（8–10 周，聚焦核心闭环与极致手感）

- **色彩与质感核心**：完备 C++ `.cube` 解析器 + CPU 静态折叠预烘焙（逆向中和 + **松下 S9 式双 LUT 叠加** + 静态肤色保护）+ 无分支 $33^3$ FP16 四面体插值 + **零带宽程序化有机颗粒** + `BT709_LIMIT` 全端锁色。
- **鸿蒙独占红利**：红枫原色校色基准 + **Auto-Motion 自动 $180^\circ$ 电影快门（含防频闪、非连续光圈锁定、EIS 保护）** + 定焦模式物理锁单摄。
- **稳健低发热管线**：GLES 3.2 AFBC 压缩 `RGBA8` 直出 + VPU 流式 CSC + **双轻量独立 Draw Call（4K 编码 / 1080p 预览）** + LTPO 锁频 + HWC 硬件直通 + 零热路径 N-API + 硬件单调时钟防音画漂移。
- **专业交互闭环**：松下式极简拨盘盲操 UI + **斑马纹 / 伪色 + 降频稀疏直方图** + **LUT 配方二维码分享** + 同源高分 YUV 拍照 + 3–5 套针对华为传感器光谱特调的开箱即用配方 + 热安全兜底。

### V2.0：封神旗舰版（吃满底层芯片与高动态影像红利）

- **高宽容度色彩跃迁**：接入 **LOFIC 10-bit `BT2020_HLG`（P010）+ `1D Shaper` CST 映射 + 真·AgX / OpenDRT + 减色密度 + 线性域 CAT16**，支持直接导入松下 V-Log 社区 `.cube`。
- **工程与存储终极压榨**：升级 **Vulkan `VK_OHOS_surface`（`VK_FORMAT_A2B10G10R10_UNORM_PACK32` Swapchain）保活 AFBC/HEBC** 或联合 **VPE 固定硬件**完成 P010 转换与压缩；自研 `OH_AVCodec` 无 B 帧封装 + **UFS 突发聚合写 fMP4 断电防损**。
- **专业生态补完**：**录前 Kirin NPU AI 场景配方推荐**、**Gyroflow `.gcsv` 伴随陀螺仪日志**、以及面向 API 26+ 旗舰的 **`DNG_XDRAW` 同源无反拍照通道**。