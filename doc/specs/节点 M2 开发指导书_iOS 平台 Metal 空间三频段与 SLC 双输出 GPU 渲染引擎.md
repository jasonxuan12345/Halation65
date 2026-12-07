# 节点 M2 开发指导书：iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎（v1.1 Apple Silicon 终局版）

> **文档状态**：可执行开发基线（承接 M1 纯 C++17 色彩核心封板，落地 iOS Metal 终局管线）  
> **对齐基线**：《Halation65：当前技术方案路线总览与 iOS 平台架构演进方案书（v1.1 终局定稿）》、《节点 M1 开发指导书（v5.1）》、《项目节点安排与分模块独立开发路线图》及红蓝对抗决议 `ADR-iOS-01 ~ ADR-iOS-09`  
> **开发角色**：阶段 B —— iOS / Apple Silicon GPU 渲染架构师 & 资深项目经理  
> **目标软硬件基线**：iOS 17.0+（iOS 18+ 特性按运行时探测启用），Apple Silicon A15 ~ A18 Pro / M 系列（`arm64`，Apple7 / Apple8 / Apple9 GPU Family），Xcode + Swift 5.10/6 + Objective-C++ (`.mm`) + Metal 3 + 纯 C++17 核心（`core/color/`）  
> **预计工期**：6 个有效工作日（对应冲刺排期 Phase 3：Day 6 ∼ Day 11，Step 1 ∼ Step 6 逐层锁死）

---

## 一、 架构迁移核心洞察：从 Maleoon GLES 3.2 到 Apple Silicon Metal 微架构

在完成 M1 纯 C++17 色彩引擎（含 `AppleLogToLinear()` 增补与 `DR-008` `BT.1886` 锁死）及 3 天 iOS M0 真机 PoC 摸底后，M2 的核心任务是将原鸿蒙 GLES 3.2 渲染管线升级为 **100% 榨干 Apple Silicon 硬件微架构红利的 Metal 无分支计算与渲染管线**。

### 1. Apple A/M 系列芯片 GPU 微架构红利与 M2 工程兑现表

| Apple Silicon 硬件特性                                    | 原鸿蒙 GLES 3.2 痛点                                                                | iOS M2 终局微架构设计（编码铁律）                                                                                                                                                   | 核心性能 / 画质收益                                                |
| ----------------------------------------------------- | ------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| **16~32MB 片上 SLC（System Level Cache）与 UMA**           | Pass 1 写 4K 编码 Buffer 后，Pass 2 需跨系统总线回读 4K 纹理降采样，带宽惩罚高达 ∼1.5 GB/s              | **RECORDING 态 Pass 1 SLC 双输出**：在 4K Compute Kernel 寄存器内顺手通过 `quad_shuffle_xor` 将 2×2 均值写出至 `1080p bgr10a2Unorm`（约 8.3 MB，100% 驻留 SLC）；**Pass 2 退化为 1-Tap `linear` 采样** | 彻底消灭录制态 4K 跨内存回读，省去 ∼1.5 GB/s DRAM 带宽，根除 4-Tap 双重模糊        |
| **SIMD-group / Quad Shuffle 指令 (`quad_shuffle_xor`)** | GLES Fragment Shader 无法直接写 NV12/P010 双平面，需额外依赖 VPE 硬件 CSC 转换                   | **寄存器内零共享内存 UV 下采样**：在 `16x16` Threadgroup 内利用 `quad_shuffle_xor` 完成 2×2 像素块色度均值与预览均值，单 Pass 原地直写 `VTCompressionSession` 预热池的 `x420` / `420v` 双平面纹理                    | 省去独立 CSC 硬件/Pass 开销，零 `threadgroup` 屏障等待，实现 0.0 ms 零拷贝直通硬编 |
| **`MTLFunctionConstantValues` 静态编译特化**                | Uber-Shader 动态 `if/switch` 造成 ALU 分支发散与 VGPR（通用向量寄存器）暴涨，降低 GPU Occupancy       | **静态无分支 PSO 家族**：将底片模式（`AppleLog/HLG/709`）、Chroma 相位、直方图帧开关、状态机模式（`IDLE_1080p` / `REC_DualOut` / `REC_NoPreviewWrite`）全部编译为静态 PSO                                      | 0 动态分支指令，最小化活跃寄存器占用，拉满 Apple GPU Threadgroup 并发占有率         |
| **16-bit `half` 原生双倍吞吐 ALU**                          | FP32 与 FP16 混用易产生隐式类型转换指令（`fcvt`）气泡                                            | **全链路 `half` / `half3` / `half4` 寄存器流水线**（仅 UV 相位坐标与 R2​ 序列步进用 `float`）；Pass 1 查 333 `rgba16Float` 3D 纹理直接用整数坐标 `lutTex.read(uint3)` 绕开硬件采样器开销                         | 算术吞吐翻倍，功耗降低 ∼35%，且严守 `<= 32.0h` 防 `RG11B10Float` 溢出传染      |
| **CoreVideo `IOSurface` 零拷贝双平面桥接**                    | `EGLImage` + `dup()` 手动管理 Android/OHOS Native Fence FD，极易发生 Double-Close 或句柄泄漏 | **`CVMetalTextureCache` + `DispatchSemaphore(3)` + 3 槽独立 `MTLTexture(3D)`**：由 Metal Command Buffer 硬件调度自动维护 `IOSurface` 读写依赖，CPU 侧零 FD 手动管理                            | 彻底根除 Fence 句柄泄漏与死锁隐患，T3 异步烘焙与 T2 120Hz/60Hz 渲染 100% 无锁并行   |

---

### 2. M1 → M2 接口衔接与 M0 标定参数注入契约

NaN. **M1 `core/color/` 100% 零改动直接链接**：

- M1 产出的 `BakedLut33`（`alignas(64) uint16_t rgba16f[33 * 33 * 33 * 4]`，287,496 Bytes）内存布局与 Metal `MTLPixelFormatRGBA16Float` 3D 纹理 **100% 字节级同构**。

- 在 M2 中通过极薄 Objective-C++ 桥接层 `LutEngineBridge.mm` 调起 `LutBaker33::Bake(...)`，产出的 `BakedLut33` 直接通过 `MTLTexture.replace(region:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:)` 写入当前空闲的 3D LUT 纹理槽（耗时 <0.08 ms）。

NaN. **M0 实测常数注入槽（`CommonUniforms.h`）**：

- 将 M0 PoC 4 与 PoC 5 实测签字的 `kPreviewGrainCompGain`（默认 `1.35h`，补偿录制态 4K→1080p 2×2 均值造成的颗粒标准差 σ 衰减）、`chromaOffsetUV`（`TopLeft` vs `Center` 色度偏移）以及 `uMaxEdrHeadroom` / `uCinemaDimFactor` 统一纳入 16 字节对齐的 `FrameUniforms` 结构体。

---

## 二、 M2 涉及目录结构与模块单向依赖图

M2 严格遵循《演进方案书 v1.1》第五章锁定的跨平台目录结构，所有新增代码位于 `ios/Bridge/`、`ios/Camera/`（流控与睡眠底座）与 `ios/Renderer/`，**严禁在 C++ `core/color/` 中混入任何 Objective-C 或 Metal 头文件**：

```
Halation65/
├── core/color/                                     # [M1 已封板] 纯 C++17 色彩静态库 (含 AppleLogToLinear)
└── ios/
    ├── Bridge/                                     # [Step 1 新建] 极薄 ObjC++ 桥接层 (零业务逻辑)
    │   ├── LutEngineBridge.h / .mm                 # 封装 LutBaker33 + 单原子位打包三槽 LutTripleSwapBuffer
    │   └── MetalPipelineBridge.h / .mm             # CVMetalTextureCache 双平面零拷贝映射与 PixelBuffer 审计
    ├── Camera/                                     # [Step 2 新建] 物理单摄 4K 定配与两级无闪睡眠状态机
    │   ├── CapabilityProbe.swift                   # 硬件分级探测 (Tier S/A/B + forceTierBMock 软开关)
    │   ├── DeviceTierPolicy.swift                  # 三轨底片 (AppleLog / HLG / 8-bit sRGB) 路由策略
    │   └── CameraSessionManager.swift              # 物理单摄 + .standard 防抖 + 8s 隔帧丢弃 + 45s 帧门控唤醒
    ├── Renderer/                                   # [Step 1 ~ Step 6 核心战场] Metal 空间三频段渲染引擎
    │   ├── LutTextureRing.swift                    # [Step 1] 3 张独立 33^3 rgba16Float MTLTexture(3D) 环形池
    │   ├── MicroPyramidResources.swift             # [Step 3] 640->320->160 三级金字塔 + UMA 3槽直方图 Buffer
    │   ├── OpticalModulator.swift                  # [Step 4] 双域分治参数调制 + Q0.32 R2 低差异序列步进器
    │   ├── MetalRenderer.swift                     # [Step 2~5] 静态 PSO 家族管理 + Semaphore(3) + 0.032s 步进
    │   └── Shaders/
    │       ├── CommonUniforms.h                    # [Step 1] C++/ObjC++/Swift/Metal 四方共享 C 头文件 (16B对齐)
    │       ├── Pass0PyramidAndHist.metal           # [Step 3] Pass 0A+256-bin直方图融合 + 双域分治(<=32h) + 0B/0C
    │       ├── Pass1MainOptical.metal              # [Step 4] IDLE 1080p / REC SLC双输出 / REC NoPreviewWrite
    │       └── Pass2Display1Tap.metal              # [Step 5] 1-Tap linear + 旋转 + XPAN + EDR软钳位 + 暗场乘数
    └── Tests/MetalPipelineTests/                   # [Step 6 新建] XCTest 真机 GPU 耗时、精度与零泄漏门禁套件
```

**模块单向依赖拓扑**：  
`core/color/` → `CommonUniforms.h` → `Bridge/` (`LutEngineBridge` & `MetalPipelineBridge`) → `Renderer/` (`LutTextureRing` & `MicroPyramidResources` & `Shaders/*.metal` & `MetalRenderer`) ← `Camera/` (`CameraSessionManager`)

---

## 三、 分步开发执行详单（Step 1 ∼ Step 6 · 共 6 天）

---

### Step 1（Day 6）：共享 Uniform 契约、无锁三槽 3D LUT 环与 `CVMetalTextureCache` 零拷贝底座

#### 1. 新建/修改文件清单

- **新建** `ios/Renderer/Shaders/CommonUniforms.h`

- **新建** `ios/Bridge/LutEngineBridge.h` / `LutEngineBridge.mm`

- **新建** `ios/Bridge/MetalPipelineBridge.h` / `MetalPipelineBridge.mm`

- **新建** `ios/Renderer/LutTextureRing.swift`

#### 2. 开发目的

NaN. 冻结 CPU（Swift / ObjC++）与 GPU（Metal Shading Language）完全共享的 16 字节对齐 `FrameUniforms` 与 `MTLFunctionConstantValues` 索引契约，消除跨语言结构体字节偏移错位 Bug；

NaN. 落地单原子位打包三槽 `LutTripleSwapBuffer` 与 3 张独立 333 `rgba16Float` `MTLTexture(type3D)` 映射，实现 T3 后台烘焙线程与 T2 Metal 渲染线程 **100% 无锁零等待交换**；

NaN. 封装 `CVMetalTextureCache` 双平面零拷贝映射与 `IOSurface` 硬件属性审计器（替代原鸿蒙 `BufferAuditor`），严防 CPU 映射标志污染或发生隐式内存重拷贝。

#### 3. 核心算法与数据结构方案

- **1. 跨语言共享头文件（`CommonUniforms.h`）**：
  
  ```
  #ifndef HALATION65_COMMON_UNIFORMS_H
  #define HALATION65_COMMON_UNIFORMS_H
  
  #ifdef __METAL_VERSION__
  #include <metal_stdlib>
  using namespace metal;
  #define H65_ALIGN16 alignas(16)
  #else
  #include <simd/simd.h>
  #include <stdint.h>
  #define H65_ALIGN16 __attribute__((aligned(16)))
  #endif
  
  // MTLFunctionConstant 静态特化索引契约 (严禁运行时动态分支)
  enum FunctionConstantIndex : uint32_t {
      kFC_BaseplateMode        = 0, // 0: HLG_10Bit, 1: Rec709_8Bit, 2: AppleLog_10Bit
      kFC_PipelineWorkMode     = 1, // 0: IDLE_1080p, 1: REC_DualOut, 2: REC_NoPreviewWrite(.fair奇数帧)
      kFC_EnableHistogram      = 2, // bool: Pass 0A 每4帧(15Hz)开启256-bin直方图归约
      kFC_ChromaSampleTopLeft  = 3, // bool: true=BT.2020 TopLeft(0,0), false=Rec.709 Center(0.5,0.5)
      kFC_EnableAssistLut      = 4, // bool: Pass 2 V2.0 Pure Log 监看辅助 3D LUT 开关
      kFC_SeriousThermal1Tap   = 5  // bool: .serious 温控态下径向 4-Tap 解锐退化为 1-Tap
  };
  
  struct H65_ALIGN16 FrameUniforms {
      simd_float2 invSource4KSize;     // (1.0/3840.0, 1.0/2160.0)
      simd_float2 invChromaSize;       // (1.0/1920.0, 1.0/1080.0)
      simd_float2 chromaPhaseOffset;   // TopLeft: (-0.25/1920, -0.25/1080), Center: (0, 0)
      simd_float2 grainPhaseOffset;    // 由 Q0.32 R2 低差异序列生成的每帧蓝噪声随机平移
  
      // 空间三频段光学重塑参数 (经 OpticalModulator 按底片/ISO/焦距调制后注入)
      float desharpStrength;           // 4-Tap 旋转网格径向微柔化解锐强度 [0.0, 1.0]
      float focalLengthNormScale;      // 跟随内参 (fx, fy) 低通滤波的对焦呼吸解锐缩放因子
      float invLtmStrength;            // 二阶巴特沃斯平顶门控逆 LTM 强度
      float noiseFloorY;               // 暗部底噪保护起点 Y_floor_iso in [0.04, 0.14]
  
      float halationStrength;          // 物理红晕强度
      float halationDampRate;          // 雅可比指数阻尼率 (默认 8.0)
      float vignetteStrength;          // Pre-LUT cos^4(theta) 光学暗角强度 (死锁画幅中心 0.5, 0.5)
      float vignetteAspect;            // 画幅宽高比校正因子
  
      float grainSigma;                // 蓝噪声银盐颗粒强度 (0.0 时自动退化为 +/-0.5 LSB TPDF 微抖动)
      float previewGrainCompGain;      // RECORDING 态 1080p SLC 预览分支颗粒衰减补偿 (默认 1.35)
      float maxEdrHeadroom;            // Pass 2 EDR 软钳位上限 (常温 >1.0, .fair/暗场 1.5s 平滑降至 1.0)
      float cinemaDimFactor;           // Pass 2 三脚架导演暗场乘数 (常温 1.0, 暗场态平滑降至 0.3)
  
      simd_float2 cropGateMinUV;       // 宽银幕/XPAN 裁切片门左上角归一化坐标
      simd_float2 cropGateMaxUV;       // 宽银幕/XPAN 裁切片门右下角归一化坐标
      uint32_t    rotationQuadrants;   // Pass 2 屏幕旋转象限 (0, 1, 2, 3 对应 0/90/180/270 度)
      uint32_t    histRingSlotIndex;   // Pass 0A 15Hz 直方图写入的 UMA Shared 环形槽下标 (0, 1, 2)
      uint32_t    frameSequenceId;     // 全局单调递增帧号
      uint32_t    _reservedPad;
  };
  
  #endif // HALATION65_COMMON_UNIFORMS_H
  ```

- **2. 单原子三槽 `LutTripleSwapBuffer` 与 3 张独立 3D `MTLTexture` 环形池**：
  
  - 在 `LutEngineBridge.mm` 中维护 3 个 64 字节对齐的 `BakedLut33` 槽位与一个 `std::atomic<uint8_t> state_bits_`（bit `[1:0]` 为 `write_idx`，bit `[3:2]` 为 `latest_idx`，bit `[5:4]` 为 `read_idx`，bit `6` 为 `has_new_lut` 标志）。
  
  - 在 `LutTextureRing.swift` 中预分配 3 张独立的 `MTLTextureDescriptor`（`type3D`, `pixelFormat = .rgba16Float`, `width = 33, height = 33, depth = 33`, `storageMode = .shared`——因 Apple Silicon 为 UMA 统一内存，`.shared` 允许 T3 线程在 `LutBaker33::Bake` 完成后直接调用 `texture[writeIdx].replace(...)` 将 281 KB 数据刷入对应纹理槽，随后仅通过一次 `atomic_exchange` 发布 `latest_idx`，**T2 渲染线程在 Command Encoder 中直接绑定 `texture[readIdx]`，全程 0 GPU Blit 拷贝、0 线程锁等待**！）。

- **3. `CVMetalTextureCache` 双平面零拷贝映射与 `SurfaceAuditor`**：
  
  - `MetalPipelineBridge.mm` 接收相机回调的 `CMSampleBuffer`（或 `VTCompressionSession` 预热池分配的编码输出 `CVPixelBuffer`）：
    
    - `Plane 0 (Luma Y)`：10-bit `x420` 映射为 `MTLPixelFormatR16Unorm`（3840×2160），8-bit `420v` 映射为 `MTLPixelFormatR8Unorm`；
    
    - `Plane 1 (Chroma CbCr)`：10-bit `x420` 映射为 `MTLPixelFormatRG16Unorm`（1920×1080），8-bit `420v` 映射为 `MTLPixelFormatRG8Unorm`。
  
  - **Debug 零拷贝审计门禁**：在 Debug 模式下每次映射强制断言 `CVPixelBufferGetIOSurface(pixelBuffer) != nullptr`，并校验 `CVPixelBufferPool` 属性未包含 CPU 同步锁死标志，确保 100% 走 `IOSurface` 硬件零拷贝快路径。

#### 4. 单步验收标准

- 编译通过 `LutEngineBridge.mm`、`MetalPipelineBridge.mm` 与 `LutTextureRing.swift`；

- 编写并发压测：T3 线程以 500 Hz 狂刷 `LutBaker33::Bake` 并更新三槽，同时 T2 线程以 120 Hz 读取绑定 `MTLTexture(3D)`，连续运行 10,000 次 **0 数据撕裂、0 锁阻塞、耗时抖动** <0.02 ms。

---

### Step 2（Day 7）：物理单摄 4K 定配、两级无闪待机睡眠与三级流控状态机

#### 1. 新建/修改文件清单

- **新建** `ios/Camera/CapabilityProbe.swift`

- **新建** `ios/Camera/DeviceTierPolicy.swift`

- **新建** `ios/Camera/CameraSessionManager.swift`

- **新建** `ios/Renderer/MetalRenderer.swift`（基础骨架与 `DispatchSemaphore(3)` 帧节流器）

#### 2. 开发目的

NaN. 替代原鸿蒙双路 `OH_ConsumerSurface` 状态机，落地 iOS **物理单摄 4K 一次性定配**（严禁使用 `.builtInTripleCamera` 虚拟镜头，严禁动态修改 `activeVideoMinFrameDuration` 引发 ISP 闪烁）；

NaN. 实现 `CapabilityProbe`（含 **`forceTierBMock: Bool`** 单机模拟 8-bit 降级开关）与三轨底片自动路由（Tier S 默认 `.appleLog` `x420`、Tier A 默认 `.HLG_BT2020` `x420`、Tier B 强制锁死 `.sRGB` `420v`）；

NaN. 落地 **ADR-iOS-04 待机两级无闪烁睡眠状态机（8s 隔帧丢弃 + 45s 钳位锁参息屏 + 第 2 帧有效渲染门控揭幕）** 与 `.standard` 低延迟防抖。

#### 3. 核心算法与状态机方案

- **1. 物理单摄 4K 定配与色彩空间硬锁死（`CameraSessionManager.swift`）**：
  
  - 仅枚举物理定焦镜头（`.builtInWideAngleCamera` / `.builtInUltraWideCamera` / `.builtInTelephotoCamera`）；
  
  - 在 `session.beginConfiguration()` 与 `commitConfiguration()` 事务内遵守严格顺序：
    
    NaN. 设置 `device.activeFormat`（匹配 3840×2160，支持目标帧率且 `supportedColorSpaces` 包含 `.appleLog` 或 `.HLG_BT2020`）；
    
    NaN. 显式设置 `device.automaticallyAdjustsVideoHDREnabled = false`；
    
    NaN. 显式设置 `device.activeColorSpace`：**当处于 Tier B / 极寒 8-bit / `forceTierBMock` 模式时，必须强制指定 `device.activeColorSpace = .sRGB`**（严防 iOS 默认回退至 `P3_D65` 导致 Rec.709 LUT 发生矩阵色偏！）；
    
    NaN. 设置 `videoConnection.preferredVideoStabilizationMode = .standard`（1∼2 帧极低延迟，100% 兼容 Apple Log，禁用 `.cinematicExtended`）；
    
    NaN. 开启 `videoDataOutput.alwaysDiscardsLateVideoFrames = true`，并在输出字典请求 `kCVPixelBufferMetalCompatibilityKey: true`。

- **2. 四态无闪流控与待机睡眠状态机（`StreamPowerState`）**：
  
  ```
  [ACTIVE_IDLE (4K 采集, Pass 1 仅跑 1080p 网格直写 texPreview1080p, 省 75% 算力)]
       │
       ├──(60fps 档无触控且陀螺仪 ||ω|| < 0.05 rad/s 持续 > 8s)──► [LIGHT_SLEEP_30HZ]
       │      • Sensor 保持 60fps 零扰动 (0 闪烁!)，captureOutput 入口直接丢弃奇数帧 CMSampleBuffer
       │      • 触屏 / 晃动机身 / 按快门：0.0ms 立即切回 ACTIVE_IDLE 或 RECORDING
       │
       ├──(机身朝下或无操作挂机 > 45s)──► [DEEP_SLEEP_STOPPED]
       │      • 缓存当前 iso / exposureDuration / lensPosition / deviceWhiteBalanceGains
       │      • 拉起 "轻触唤醒取景" 遮罩 -> session.stopRunning() (ISP 与 GPU 功耗归零)
       │      • 触屏唤醒铁律：
       │          1) 先将缓存 WB Gains 严格 clamp 至 [1.0, device.maxWhiteBalanceGain] (防崩溃!)
       │          2) 以 .custom / .locked 锁死旧曝光与白平衡 -> session.startRunning()
       │          3) 计数器等待【第 2 帧有效 captureOutput 完成 Metal 渲染上屏】后，执行 120ms 遮罩淡出
       │          4) 遮罩淡出完毕后再平滑恢复 .continuousAutoExposure / .continuousAutoWhiteBalance
       │
       └──(点击录制键 / Camera Control 全按：0.0ms 瞬态切换)──► [RECORDING_DUAL_OUT]
              • Pass 1 切为 3840x2160 线程网格，从 VTCompressionSessionPool 取帧直写 4K x420 + 1080p SLC 预览
  ```

- **3. `DispatchSemaphore(3)` 零阻塞三缓冲管线（`MetalRenderer.swift`）**：
  
  - 维护 `inFlightSemaphore = DispatchSemaphore(value: 3)`。每帧进入 `renderFrame(sampleBuffer:)` 时执行非阻塞 `inFlightSemaphore.wait(timeout: .now())`（若超时则直接安全丢弃当帧，绝不卡死相机回调队列 `videoCaptureQueue`），并在 `commandBuffer.addCompletedHandler` 中执行 `inFlightSemaphore.signal()`。

#### 4. 单步验收标准

- 真机验证 `CapabilityProbe` 正确识别当前 iPhone 分级，且开启 `forceTierBMock = true` 时强制切入 `420v` + `.sRGB`；

- 在 60fps 待机下静置 8 秒无缝切入 30fps 轻睡眠（肉眼观察画面 **0 亮度微闪、0 对焦重搜**）；静置 45 秒进入深睡眠并连续手动点击唤醒 **50 次**：**0 次 `NSInvalidArgumentException` 白平衡越界崩溃、0 次首帧黑屏或过曝暴闪**。

---

### Step 3（Day 8）：Pass 0A + 256-Bin 直方图单核融合、双域分治与三级微金字塔（`Pass0PyramidAndHist.metal`）

#### 1. 新建/修改文件清单

- **新建** `ios/Renderer/MicroPyramidResources.swift`

- **新建** `ios/Renderer/Shaders/Pass0PyramidAndHist.metal`

#### 2. 开发目的

NaN. 落地经 M2 v5.2 与 iOS v1.1 纠偏锁死的三级常驻 SLC 微金字塔：**Pass 0A (**640×360**, `RG11B10Float`,** 900 KiB**)** → **Pass 0B (**320×180**, `RG11B10Float`,** 225 KiB**)** → **Pass 0C (**160×90**, `R16Float`,** 28.1 KiB**)**，裸体积合计 1.15 MiB，等效 4K 宽域物理红晕半径达 45∼55 px；

NaN. **严守 ADR-iOS-09 铁律**：**Pass 0 每帧 1:1 实时计算，严禁隔帧复用**（彻底杜绝 4K60 慢放横摇时出现 32 px 奇偶帧红晕脱节抽搐）；

NaN. **落地 ADR-iOS-01 双域分治与 Pass 0A + Pass Hist 单核寄存器融合**：在 Pass 0A 同一次遍历中同时产出“感知均匀域局部统计量 (μY​,4σMAD​)”、“轻量近似线性域防溢出红晕源（`<= 32.0h`）”以及每 4 帧（15Hz）一次的 `threadgroup` 256-bin 高光直方图归约。

#### 3. 核心算法与 Metal Shader 方案

- **1. 内存与纹理分配（`MicroPyramidResources.swift`）**：
  
  - `texPyr0A`：640×360，`.rg11b10Float`，`.storageModePrivate`，`.shaderRead | .shaderWrite`（R 通道存感知域均值 μY​，G 通道存预乘 4.0× 的感知域局部离差 4σMAD​，B 通道存高光提纯后的线性红晕能量 Hsrc​）；
  
  - `texPyr0B`：320×180，`.rg11b10Float`，`.storageModePrivate`（对 `texPyr0A` 做 5-Tap 降采样，为 Pass 1 提供局部低频基座 μbase​、平滑 σMAD​ 与中程红晕能量）；
  
  - `texPyr0C`：160×90，`.r16Float`，`.storageModePrivate`（仅对红晕能量通道做 9-Tap 99% 圆度高斯扩散，提供 4K 下等效 54 px 宽域电影片基散射红晕）；
  
  - `histRingBuffers[3]`：3 个独立的 256×sizeof(uint32_t)=1024 Bytes `MTLBuffer`（`.storageModeShared`，CPU/GPU 零拷贝共享，供 M4 `ExposureAEController` 无阻塞读取计算 Yp99​）。

- **2. Pass 0A 融合 Compute Kernel 核心逻辑（`Pass0PyramidAndHist.metal`）**：
  
  - **MSB 精确归一化（Function Constant 分发）**：
    
    - 当 `kFC_BaseplateMode != 1`（即 10-bit `x420`）：  
      `half yFull = saturate(half(yUnorm16) * (65535.0h / 56064.0h) - (4096.0h / 56064.0h));`
    
    - 当 `kFC_BaseplateMode == 1`（即 8-bit `420v`）：  
      `half yFull = saturate(half(yUnorm8) * (255.0h / 219.0h) - (16.0h / 219.0h));`
  
  - **双域分治（Dual-Domain Split）——防黑边 Halo 与防 `RG11B10Float` `NaN` 传染**：
    
    NaN. **轻量近似线性域红晕源提取（Halation in Linear Domain）**：
    
    - 将 5-Tap 采样点的归一化码值 Yfull​ 用极简闭式曲线还原为近似场景线性亮度 Llin​（中灰锚定 0.18h）；
    
    - **【防溢出死线】**：执行 Karis 防闪烁加权与高光阈值门控后，**必须严格执行硬钳位 `half hEnergy = clamp(rawHalation, 0.0h, 32.0h);`**！因为 `RG11B10Float` 的 10-bit 蓝通道最大表示值为 65024 且无符号位，锁死 `32.0h` 上限可 100% 免疫正午烈日/车灯直射引发的 `Inf/NaN` 顺金字塔传染黑块。
    
    NaN. **感知均匀域局部统计（Desharp & Inv-LTM in Perceptual Domain）**：
    
    - **严禁直接用线性光** Llin​ **算均值**！先将 5 个采样点映射至感知均匀准对数/平方根域：Yperc​=clamp(Llin​,0.0h,16.0h)×0.0625h​；
    
    - 计算局部感知均值 μY​=51​∑k=04​Yperc,k​ 与平均绝对离差 σMAD​=51​∑k=04​∣Yperc,k​−μY​∣，并将 σMAD​×4.0h 写入 G 通道以充分利用 11-bit 尾数精度。
  
  - **15Hz 零开销直方图单核融合（由 `kFC_EnableHistogram` 静态编译控制）**：
    
    - 非直方图帧（3/4 的帧）绑定 `kFC_EnableHistogram = false` 的 PSO，Shader 内**0 条原子指令、0 共享内存占用**；
    
    - 每逢第 4 帧绑定 `kFC_EnableHistogram = true` 的 PSO：在 `16x16` Threadgroup 内声明 `threadgroup atomic_uint localHist[256]`，将中心感知亮度量化为 `uint bin = uint(saturate(yFull) * 255.0h + 0.5h)` 执行局部原子累加，并在 `threadgroup_barrier(mem_flags::mem_threadgroup)` 后由前 256 个线程一次性原子合并至 `globalHistRing[uniforms.histRingSlotIndex]`。

#### 4. 单步验收标准

- Xcode Metal System Trace 实测：Pass 0A + Pass 0B + Pass 0C 三级总 GPU 耗时在 4K 输入下 <0.45 ms（远优于原鸿蒙 <0.8 ms 门禁）；

- 对准正午强光灯丝、金属反光面连续拍摄，用 Xcode Capture GPU Frame 检查 `texPyr0A / 0B / 0C` 全图 **0 个 `NaN` 或 `Inf` 像素**；

- 15Hz 环形直方图在 CPU 侧直接读取计算出的 Yp99​ 分位数与全图参考值误差 <0.005。

---

### Step 4（Day 9）：Pass 1 空间三频段主核、SLC 双输出与 `quad_shuffle_xor` 原地 YUV 编码（`Pass1MainOptical.metal`）

#### 1. 新建/修改文件清单

- **新建** `ios/Renderer/OpticalModulator.swift`

- **新建** `ios/Renderer/Shaders/Pass1MainOptical.metal`

#### 2. 开发目的

NaN. 实现完整空间三频段光学重塑管线（L1/SLC 100% 命中的 4-Tap 旋转网格径向微柔化解锐 + 二阶巴特沃斯平顶门控逆 LTM + Pre-LUT cos4θ 死锁中心暗角 + 单指令 `fast::exp2` 雅可比指数阻尼红晕 + 333 `lutTex.read(uint3)` 无分支四面体查表 + Q0.32 R2​ 序列蓝噪声银盐颗粒与 TPDF 微抖动）；

NaN. **落地 ADR-iOS-02 静态三模式 PSO 与 SLC 双输出**：

- `IDLE_1080p`（1920×1080 网格）：Y 走硬件 2×2 盒式均值，UV 走 `1:1` 纹素中心 + Chroma 相位隔离，直写 `texPreview1080p`（立省 75% 像素算力）；

- `REC_DualOut`（3840×2160 网格，`16x16` Threadgroup）：利用 `quad_shuffle_xor` 在寄存器内同时直写 **4K `x420/420v` 双平面编码 Buffer** 与 **带 `kPreviewGrainCompGain`（`1.35h`）颗粒衰减补偿的 `1080p bgr10a2Unorm` 预览纹理**；

- `REC_NoPreviewWrite`（供 `.fair` 温控态 4K60 奇数帧使用）：静态剔除 `texPreview1080p` 写操作，零分支白省一半 SLC 写带宽。

#### 3. 核心算法与 Metal 微架构实现方案

- **1. IDLE 与 RECORDING 零锐度跳变采样契约**：
  
  - **Chroma 相位双向校准**：当 `kFC_ChromaSampleTopLeft == true`（BT.2020 `x420`）时，采样 `texCamUV` 的归一化坐标加上 `uniforms.chromaPhaseOffset`（即 `(-0.25 / 1920.0, -0.25 / 1080.0)`），彻底根除高对比度霓虹灯边缘 0.5 px 品红/绿彩边。
  
  - **IDLE 态 1080p 网格的 Y/UV 采样隔离**：
    
    - `texCamY`（3840×2160）采样坐标为 `(float2(gid) * 2.0 + 1.0) * uniforms.invSource4KSize`，正好落在 4 个 4K Luma 纹素几何中心，触发硬件双线性采样器免费完成无摩尔纹 2×2 Box Filter；
    
    - `texCamUV`（天然为 1920×1080）采样坐标**必须为 `(float2(gid) + 0.5) * uniforms.invChromaSize + uniforms.chromaPhaseOffset`**（1:1 采样，严禁误套 2×2 均值坐标导致色度发糊！）。

- **2. 空间三频段光学重塑核心算子（全 `half` 寄存器内闭环）**：
  
  NaN. **径向 4-Tap 旋转网格微柔化解锐（跟随内参焦距呼吸，脱离 EIS 主点）**：
  
  - 半径随距画幅几何中心 `(0.5, 0.5)` 的归一化距离 r 与 `uniforms.focalLengthNormScale` 温和递增；`.serious` 温控态下由 `kFC_SeriousThermal1Tap` 静态退化为 1-Tap。
  
  NaN. **感知域二阶巴特沃斯平顶门控逆 LTM（零黑边 Halo）**：
  
  - 从 `texPyr0B` 读取局部感知均值 μbase​ 与局部离差 σMAD​，结合暗部底噪保护起点 `noiseFloorY` 平滑压平数码 ISP 过度锐化与局部反差，且在 `kFC_BaseplateMode == 2`（Apple Log）下由 `OpticalModulator.swift` 自动下调默认解锐与逆 LTM 基准权重。
  
  NaN. **Pre-LUT** cos4θ **艺术暗角（ADR-iOS-07 死锁画幅中心 `(0.5, 0.5)`）**：
  
  - 在送入 3D LUT 前的准线性/对数域施加自然光学暗角，严格锚定输出画幅中心 `(0.5, 0.5)`，绝不跟随防抖瞬态抖动。
  
  NaN. **单指令 `fast::exp2` 雅可比指数阻尼双核红晕**：
  
  - 融合 `texPyr0B`（中核）与 `texPyr0C`（54 px 宽域核）的红晕能量 Hscalar​，利用高光指数阻尼 wdamp​=fast::exp2(−uHlgDampRate​⋅Ynorm2​) 注入红绿胶片乳剂散射分量，保证高光中心不泛红、边缘呈现柔美胶片光晕。
  
  NaN. **真·无分支四面体** 333 **3D LUT 查表（`lutTex.read(uint3)`）**：
  
  - 将 [0,1]3 坐标缩放至 32.0h，拆分整数晶格基点 `uint3 i0` 与小数余量 `half3 f`；利用 `select()` 无分支置换网络求出 `f_max >= f_mid >= f_min` 及两个对角顶点偏移，直接执行 4 次 `lutTex.read(uint3(i), 0)` 整数坐标读取并线性加权——**比三次线性插值提升对角线色阶精度，且省去硬件 Sampler 3D 滤波开销**。
  
  NaN. **片门锚定蓝噪声银盐颗粒与 `kPreviewGrainCompGain` 零跳变补偿**：
  
  - 颗粒 UV 严格锚定在片门物理归一化坐标 `uv_gate`（由 Q0.32 定点 R2​ 低差异序列每帧无周期平移），当 `grainSigma == 0.0` 时自动回退至 ±0.5 LSB 三角概率密度（TPDF）防断层微抖动。

- **3. `quad_shuffle_xor` 寄存器内零拷贝直写 4K YUV + 1080p SLC 预览**：

  - 输入 Y′CbCr → RGB 按采集格式的矩阵和量化范围解码。输出 RGB → Y′CbCr 按交付档选择矩阵和量化范围。常规 SDR（`1-1-1`）与兼容 SDR（`1-13-1`）固定使用 BT.709 非恒定亮度矩阵。将来增加 BT.2020 HDR 交付时，按输出格式独立静态特化。
  
  ```
  // Pass1MainOptical.metal (RECORDING 态核心写出段示意)
  // rgbClean 为四面体查表后纯净色彩，grainDelta 为当帧银盐颗粒增量
  half3 rgbMaster = saturate(rgbClean + grainDelta);
  
  // 1. V1.0 的 SDR 编码固定使用 BT.709 矩阵
  half yNorm  = dot(rgbMaster, kOut709LumaCoeffs);
  half2 cbcrNorm = half2(dot(rgbMaster, kOut709CbCoeffs), dot(rgbMaster, kOut709CrCoeffs));
  
  // 写出 4K Luma Plane 0 (10-bit x420 MSB 左对齐映射 / 8-bit 420v 映射)
  half yLimited = yNorm * (56064.0h / 65535.0h) + (4096.0h / 65535.0h);
  texOutY.write(ushort(yLimited * 65535.0h + 0.5h), gid);
  
  // 利用 Apple GPU SIMD-group quad_shuffle_xor 在寄存器内完成 2x2 盒式均值 (0 共享内存开销!)
  half2 uvAvg = cbcrNorm;
  uvAvg += quad_shuffle_xor(uvAvg, 1); // 水平相邻线程求和
  uvAvg += quad_shuffle_xor(uvAvg, 2); // 垂直相邻线程求和
  uvAvg *= 0.25h;                      // Center (0.5, 0.5) 相位精确均值
  
  // 若启用预览写出 (REC_DualOut 模式)，同步在寄存器内完成带颗粒补偿的 1080p 预览均值
  if (kFC_PipelineWorkMode == 1) {
      half3 rgbPreview = saturate(rgbClean + grainDelta * half(uniforms.previewGrainCompGain));
      rgbPreview += quad_shuffle_xor(rgbPreview, 1);
      rgbPreview += quad_shuffle_xor(rgbPreview, 2);
      rgbPreview *= 0.25h;
      if (((gid.x | gid.y) & 1u) == 0u) {
          texPreview1080p.write(half4(rgbPreview, 1.0h), gid >> 1);
      }
  }
  
  // 2x2 Quad 左上角偶数线程写出 1920x1080 Chroma Plane 1
  if (((gid.x | gid.y) & 1u) == 0u) {
      half2 uvLimited = uvAvg * (57344.0h / 65535.0h) + (32768.0h / 65535.0h);
      texOutUV.write(ushort2(uvLimited * 65535.0h + 0.5h), gid >> 1);
  }
  ```

#### 4. 单步验收标准

- Xcode Metal System Trace 实测：
  
  - `IDLE_1080p` 态 Pass 1 耗时 <1.1 ms；
  
  - `REC_DualOut` 态（4K 双平面直写 + 1080p SLC 预览双输出）Pass 1 耗时 <3.6 ms，Apple Silicon SLC 缓存命中率 >92%；

- 真机切换 `IDLE` ↔ `RECORDING` 连续 30 次：肉眼与截帧放大 400% 对比取景器画面，**边缘锐度、色度相位与胶片颗粒粗细 100% 零跳变**。

---

### Step 5（Day 10）：Pass 2 极简 1-Tap 上屏、NTSC 容差 30Hz 步进与软钳位卸载 EDR（`Pass2Display1Tap.metal`）

#### 1. 新建/修改文件清单

- **新建** `ios/Renderer/Shaders/Pass2Display1Tap.metal`

- **更新** `ios/Renderer/MetalRenderer.swift`（合入 Pass 2 渲染通道、`.fair` 态 `0.032s` ProMotion 锁频与 EDR 软钳位状态机）

#### 2. 开发目的

NaN. 既然 `texPreview1080p` 在 IDLE 与 RECORDING 态均已完成高质量 2×2 盒式预滤波，**Pass 2 彻底废除 4-Tap Tent 滤波，退化为极简 1-Tap 硬件 `linear` 采样**，消除双重模糊并砍掉 75% 显示采样带宽；

NaN. 落地 **ADR-iOS-09 监看侧静默省电双绝招**：

- **严禁录中翻转 `CAMetalLayer.wantsExtendedDynamicRangeContent`**（防 Swapchain 重建黑闪），改在 Pass 2 末尾通过 `uMaxEdrHeadroom` 软钳位（Soft Roll-off）与 `uCinemaDimFactor` 暗场乘数实现零闪烁卸载 OLED 电荷泵高压功耗；

- 实现 `.fair` 态 4K60 奇数帧跳过 Pass 2 与 `nextDrawable()`，偶数帧通过 `present(drawable, afterMinimumDuration: 0.032)`（预留 1.37 ms NTSC 59.94 fps 抖动容差）配合 `CAFrameRateRange(24, 30, 30)` 丝滑锁死 30Hz 监看。

#### 3. 核心算法与渲染控制方案

- **1. Pass 2 Fragment Shader（`Pass2Display1Tap.metal`）**：
  
  - **屏幕方向象限旋转与画幅遮罩（Aspect Crop Overlay）**：在顶点或片元坐标上执行 0∘/90∘/180∘/270∘ 无分支正交旋转；对超出 `cropGateMinUV ~ cropGateMaxUV`（如 `2.35:1` 或 `65:24 XPAN`）的像素直接输出纯黑 `half4(0.0h, 0.0h, 0.0h, 1.0h)`（激活 OLED 像素级断电省电）。
  
  - **可选 V2.0 Assist LUT 监看通道（`kFC_EnableAssistLut`）**：当处于 V2.0 Pure Apple Log / V-Log 录制模式时，使用 **DR-007** 硬件三线性半纹素对齐公式 `uvLut = rgb * (32.0h / 33.0h) + (0.5h / 33.0h)` 采样辅助监看 3D LUT。
  
  - **零闪烁 EDR 高光软钳位与三脚架暗场压暗**：
    
    ```
    // 1. 1-Tap 硬件双线性采样 SLC 常驻的 1080p 预览纹理
    half3 color = texPreview1080p.sample(linearSampler, uvRotated).rgb;
    
    // 2. 平滑 EDR Headroom 软肩钳位 (当 uMaxEdrHeadroom -> 1.0 时零黑闪卸载 OLED EDR 高压)
    half maxH = half(uniforms.maxEdrHeadroom);
    half peak = max3(color.r, color.g, color.b);
    if (peak > 0.85h && maxH < 2.0h) {
        half knee = 0.85h;
        half compressed = knee + (maxH - knee) * tanh((peak - knee) / max(maxH - knee, 0.001h));
        color *= (compressed / peak);
    }
    color = min(color, half3(maxH));
    
    // 3. 三脚架导演暗场乘数 (常温 1.0h, 暗场监看平滑降至 0.3h, 配合 +/-0.5 LSB 抖动防暗部色带)
    color = color * half(uniforms.cinemaDimFactor) + dither10Bit;
    return half4(color, 1.0h);
    ```

- **2. `CAMetalLayer` 配置与 `.fair` 态 `0.032s` 无吞帧步进（`MetalRenderer.swift`）**：
  
  - `metalLayer.pixelFormat = .bgr10a2Unorm`（SDR 模式显式绑定 `CGColorSpace.itur_709` 且锁死 `wantsExtendedDynamicRangeContent = false`；HDR/Log 辅助监看模式升级 `.rgba16Float` 并常驻 `wantsExtendedDynamicRangeContent = true`）；
  
  - 当 `ThermalPowerGovernor`（M4 完整接入，M2 提供调试触发接口）通知进入 `.fair` 30Hz 监看省电态时：
    
    - 4K60 的奇数帧（`frameSequenceId & 1 == 1`）：Pass 1 绑定 `kPass1_Record_NoPreviewWrite` PSO，**不调用 `metalLayer.nextDrawable()`，不编码 Pass 2**，直接 `commandBuffer.commit()` 送交硬编；
    
    - 4K60 的偶数帧：正常执行 Pass 1 双输出 + Pass 2 上屏，并调用 **`commandBuffer.present(drawable, afterMinimumDuration: 0.032)`**。

#### 4. 单步验收标准

- Pass 2 1-Tap 渲染耗时在 Xcode Metal System Trace 下 <0.25 ms；

- 模拟触发 `.fair` 省电切换与三脚架暗场过渡：屏幕在 1.5 s 内丝滑收敛高光与亮度，**全程 0 黑屏闪烁、0 Swapchain 重建卡顿**；在 59.94 fps 相机输入下开启 `afterMinimumDuration(0.032)` 连续运行 10 分钟，ProMotion 稳定锁在 **30.0 Hz，0 次 VSync 错位吞帧抖动**。

---

### Step 6（Day 11）：全管线集成联调、Instruments 性能审计与 M2 硬性门禁闭环

#### 1. 新建/修改文件清单

- **新建** `ios/Tests/MetalPipelineTests/MetalPipelineBenchmarkTests.swift`

- **更新** `ios/Bridge/LutEngineBridge.mm`（暴露全量 M2 调色与三频段实时调节接口供 M3/M5 绑定）

#### 2. 开发目的

NaN. 将 Step 1 ∼ Step 5 串联为端到端闭环管线（Camera 4K `x420/420v` → Pass 0A+Hist / 0B / 0C → Pass 1 静态三模式 + 3D LUT + 空间三频段 → Pass 2 1-Tap 上屏 + Mock 编码输出池循环回收）；

NaN. 在主力真机上同时跑通 **Tier S（Apple Log 10-bit）**、**Tier A（HLG 10-bit）** 与 **`forceTierBMock`（8-bit `.sRGB`）** 三种底片模式的全套自动化与实拍测试，签字关闭 M2 Exit Gate。

#### 3. 自动化与真机联调测试方案

- **Mock 编码池闭环压测（为 M3 铺平道路）**：在 M3 `VTCompressionSession` 正式接入前，由 `MetalPipelineBridge` 创设一个与 `VTCompressionSession` 规格 100% 一致的 `CVPixelBufferPool`（3840×2160 `x420` / `420v`，`IOSurface` 支持），在 `RECORDING` 态每帧从池中取 Buffer 交由 Pass 1 原地写出并在 `commandBuffer.addCompletedHandler` 中验证生成的 Y/UV 平面像素合法性与色度相位。

- **动态配方与三频段滑杆 120Hz 狂刷压测**：通过定时器模拟用户以 120 Hz 连续滑动双 LUT 混合比、2D 白平衡与三频段光学滑杆，同时保持 4K60 `RECORDING_DUAL_OUT` 满载渲染，用 Instruments 审计 CPU/GPU 分配与帧耗时。

---

## 四、 M2 结项硬性门禁核对单（Exit Gates Checklist）

在宣布 M2 完成并切入节点 M3（`VTCompressionSession` 零拷贝预热编码 + Pure Cinema 同源原声 + 防丢片装甲）前，必须逐项勾选以下全部硬性门禁，**任一项未达标严禁进入 M3**：

- **门禁 1（零拷贝与零动态分配审计）**：
  
  - Debug `SurfaceAuditor` 100% 绿灯：相机输入与编码输出 `CVPixelBuffer` 100% 具备 `IOSurface` 背书，热路径 `malloc/new` 次数 =0；
  
  - Xcode Allocations & Leaks 连续压测 10,000 帧（含 50 次 `IDLE <-> RECORDING` 切换与 50 次深睡眠唤醒）：**内存曲线水平零爬升，0 个 `CVMetalTexture` / `CMSampleBuffer` 泄漏**。

- **门禁 2（Instruments Metal System Trace 耗时红线）**：
  
  - 在主力真机 4K 60fps `RECORDING_DUAL_OUT` 满血态下：
    
    - Pass 0A（含 15Hz 直方图融合）+ Pass 0B + Pass 0C 合计耗时 <0.5 ms；
    
    - Pass 1（4K `x420` 原地写出 + 1080p `bgr10a2` SLC 预览双输出）耗时 <3.8 ms；
    
    - Pass 2（1-Tap `linear` 上屏 + 遮罩 + 软钳位）耗时 <0.3 ms；
    
    - **全管线单帧总 GPU 耗时稳定** <5.0 ms（远低于 60fps 的 16.67 ms 预算，SLC 缓存命中率 >90%）。

- **门禁 3（光学质感与数学正确性实拍核验）**：

  - **SDR 输出矩阵**：将固定灰、红、绿、蓝色块送入 Pass 1 的编码写出段，关闭颗粒和抖动，每个色块覆盖完整的 2×2 色度采样块。用 Apple Log 和 HLG 的采集配置分别写出常规 SDR `x420` 与兼容 SDR `420v`。在压缩前读取 Y/UV 码值，按各自位深和视频范围与独立的 BT.709 参考计算逐项比较，允许最多 1 个对应位深的码值误差。
  
  - **太阳/强光防 `NaN` 门禁**：对准正午烈日反光与夜间路灯，微金字塔 `<= 32.0h` 钳位生效，全画面 **0 处黑块/坏点**；`halationDampRate = 8.0` 下高光红晕自然柔和无“岩浆硬红边”；
  
  - **双域分治防 Halo 门禁**：树枝逆光与高反差建筑边缘开启最大逆 LTM 与解锐时，**0 处明暗交界黑边/白边 Halo 伪影**；
  
  - **零摩尔纹与零断层门禁**：斜线百叶窗与纱窗取景 **0 肉眼砖墙摩尔纹**；`grainSigma = 0.0` 时 8-bit 蓝天渐变靠 ±0.5 LSB TPDF 微抖动实现 **0 肉眼色带**；
  
  - **零跳变门禁**：按下录制键从 `IDLE`（1080p 网格）切入 `RECORDING`（4K 网格 + SLC 1080p 预览 + `kPreviewGrainCompGain` 补偿）瞬间，取景器画面 **锐度、色彩、颗粒粗细 100% 零跳变**。

- **门禁 4（待机两级睡眠与 `.fair` 省电步进零闪烁核验）**：
  
  - 8s 隔帧丢弃轻睡眠与 45s 钳位锁参深睡眠（第 2 帧有效渲染门控揭幕）连续切换 **0 闪烁、0 崩溃**；
  
  - `.fair` 态奇数帧 `NoPreviewWrite` + 偶数帧 `afterMinimumDuration(0.032)` 30Hz 锁频 + Pass 2 `uMaxEdrHeadroom` 软钳位卸载 EDR 实测整机功耗立降 >0.5 W，且切换全程 **0 黑闪、0 吞帧**。

- **门禁 5（单机三轨底片全覆盖回归）**：
  
  - 在同一台主力真机上分别跑通 `kMaster10BitAppleLog`、`kMaster10BitHlg` 与开启 `forceTierBMock` 的 `kArctic8Bit709`（强制 `.sRGB`）三套管线，色彩与达芬奇基准一致。

---

## 五、 iOS M2 个人开发者每日自检五大红线清单（Daily Solo-Dev Checklist）

NaN. **母片神圣不可侵犯红线**：Pass 0 微金字塔是否严格保持**每帧 1:1 实时同步计算**（绝不允许为了省 0.02W 电去做隔帧复用导致 4K60 慢放红晕抽搐）？Pass 0A 红晕源是否严格执行了 **`clamp(L_lin, 0.0h, 32.0h)`** 防止 `RG11B10Float` 溢出 `NaN`？

NaN. **双域分治与底片锁死红线**：解锐与逆 LTM 的局部均值 μY​ 是否严格在**感知均匀域**而非线性域计算？切换到 8-bit `kArctic8Bit709` 模式时，是否**显式强制设置了 `device.activeColorSpace = .sRGB`** 防止 iOS 落入 `P3_D65` 偏色？

NaN. **带宽与零跳变红线**：录制态是否利用 `quad_shuffle_xor` 在 Pass 1 寄存器内同时产出了 4K `x420` 与 1080p `bgr10a2`（并乘上 `previewGrainCompGain` 颗粒补偿）？IDLE 态采样 `texCamUV` 是否严格保持了 **`1:1` 纹素中心 + Chroma 相位偏移**（严禁对 UV 套用 2×2 均值坐标）？

NaN. **零分支与零拷贝红线**：Shader 内是否消除了所有运行时动态 `if/switch`，100% 改由 `MTLFunctionConstantValues` 静态 PSO 驱动？3D LUT 是否走 3 张独立 `.shared` `MTLTexture(3D)` + `lutTex.read(uint3)` 无锁交换？

NaN. **无闪省电与防崩红线**：是否彻底废除了动态修改 `activeVideoMinFrameDuration` 和录中翻转 `CAMetalLayer.wantsExtendedDynamicRangeContent`？45s 深睡眠唤醒锁参前是否对 `deviceWhiteBalanceGains` 执行了 **`[1.0, maxWhiteBalanceGain]` 硬钳位** 并等待**第 2 帧有效渲染上屏**后再淡出遮罩？