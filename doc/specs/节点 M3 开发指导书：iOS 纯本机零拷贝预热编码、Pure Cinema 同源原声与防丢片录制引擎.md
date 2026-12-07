# 节点 M3 开发指导书：iOS 纯本机零拷贝预热编码、Pure Cinema 同源原声与防丢片录制引擎（v1.1 终局定稿）

> **文档状态**：红蓝对抗三轮终审签发版（Baseline v1.1 Final，已合入全部 P0 并发补丁、DSP 单测数学修正与边界护栏，准予立即进入研发）  
> **联合签发**：红队（iOS / VideoToolbox / CoreAudio / 并发稳定性评审组） × 蓝队（iOS 音视频媒体引擎与录制稳定性架构师）  
> **对齐基线**：《Halation65 iOS 原生 Real-Time LUT 影像引擎技术架构书（v1.0）》、《Halation65：当前技术方案路线总览与 iOS 平台架构演进方案书（v1.1 终局定稿）》、《节点 M1 开发指导书（v5.1）》、《节点 M2 开发指导书（v1.1 Apple Silicon 终局版）》及架构决议 ADR-iOS-03-Rev1、ADR-iOS-06-Rev1、ADR-iOS-08、ADR-M3-01 ~ ADR-M3-10  

> **参考文档**：[iOS原生_Real-Time_LUT_影像引擎技术架构书.md](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>)

> **开发角色**：阶段 C —— iOS 音视频媒体引擎与录制稳定性工程师  
> **目标软硬件基线**：iOS 17.0+，Apple Silicon（arm64），Swift 5.10/6 + Objective-C++（.mm）+ 纯 C++17 音频核心 + VideoToolbox + `AVFoundation` + CoreAudio + Photos  
> **预计工期**：5.5 ~ 6 个有效工作日（Day 12 ~ Day 17，含 0.5 ~ 1 天专用于 20 分钟 4K60 VFR 长录与混沌压测）  

## 一、M3 范围边界与纯本机精简契约（V1.0 聚焦 vs V1.1 演进）

完成 M1 色彩核心冻结（Git Tag）与 M2 Metal 空间三频段双输出引擎后，M3 将 M2 阶段验证通过的 Mock 编码缓冲池替换为生产级纯 iPhone 本机录制管线——去除早期外设包袱，集中工程算力把 HEVC 零拷贝硬编、全档位 1-1-1 色彩一致、首帧零丢失、20 分钟 4K60 VFR 相对时钟漂移 < 2 ms，以及分片抗强杀防丢片 彻底做透。

> **参考文档**：[iOS原生_Real-Time_LUT_影像引擎技术架构书.md](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>)

### 1. 本阶段锁死范围 vs 明确推迟至 V1.1 的外设项

| 能力域 | M3（V1.0 纯本机终局版）锁死方案 | 推迟至 V1.1 的项与隔离方式 |
| --- | --- | --- |
| 视频编码与色彩标签 | 仅落地 HEVC 硬编一条主航道；按 ADR-iOS-03-Rev1 将 10-bit 常规档（`x420` + HEVC `Main10`）与 8-bit 兼容档（420v + HEVC Main + Pass 1 TPDF 抖动）统一锁死为标准视频标签 NCLC 1-1-1（`ITU_R_709_2`），并与取景器 `CAMetalLayer.colorspace = .itur_709` 对齐。 | ProRes 422 LT / 422 编码分流推迟至 V1.1；M3 保留轻量级 `VideoEncoderSinkProtocol` 接口占位，协调层零感知。 |
| 音频采集与路由 | 显式关闭 `automaticallyConfiguresApplicationAudioSession`，以 `.playAndRecord` + `.measurement` + `[.allowBluetoothA2DP, .defaultToSpeaker]` 绑定单颗物理内置麦克风（Mono），经 `core/audio/` 两级零延迟限幅器与无锁 32 块池后，由 `AVAssetWriterInput` 动态按声道封装 `min(320_000, 160_000 * ch)` AAC-LC（Mono 160 kbps）；无麦权限时静默降级 `videoOnly`。 | 外接蓝牙 / USB-C 麦热插拔静音垫帧、多麦立体声/波束成形与 48 kHz / 24-bit LPCM 封装推迟至 V1.1。 |
| 存储与零拷贝移交 | 录制期直写 `Library/Application Support/PendingRecordings/`（禁放 `tmp/`），启用 10 s 分片 .mov；封包完成后经 `PHAssetResourceCreationOptions.shouldMoveFile = true` APFS 零拷贝移交系统相册，并配冷启动孤儿扫描恢复。 | 外接 USB-C SSD 直录（安全作用域权限、外接卷掉盘恢复）推迟至 V1.1。 |
| 本机防丢片底线 | 全量落地五层防线：① 10 s `moof` 分片抗 Jetsam/SIGKILL 秒杀；② `willResignActive` GPU 围栏 + 双队列 TOCTOU 屏障；③ `beginBackgroundTask` 异步收尾；④ 本机即时空间 `volumeAvailableCapacityKey` < 2.0 GB 看门狗；⑤ 1.5 s 音频静默断流看门狗。 | 无删减，属于纯本机录制核心稳定性门禁。 |

### 2. M1 / M2 → M3 接口接缝与冻结基线保护

- 严守 M1 `core/color/` 冻结红线：M1 色彩核心已打 Git Tag 冻结，M3 不改动 `core/color/` 任何源码（仅在编码侧统一选用 Rec.709 ODT 输出契约）；新增的纯 C++17 音频限幅器独立存放于 `core/audio/`，零平台头文件依赖。

> **参考文档**：[iOS原生_Real-Time_LUT_影像引擎技术架构书.md](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>)

- 彻底解耦 MetalRenderer 与 `VTCompressionSession` 生命周期（ADR-iOS-06-Rev1）：废弃原直接读取 `VTCompressionSessionGetPixelBufferPool` 的设计，改由 Media 层独立维护有界 IOSurface + MetalCompatibility 的 `CVPixelBufferPool`（硬上限 6 帧，约 144 MB），实现同样的 DMA 100% 零拷贝，同时让 `VTCompressionSession` 遇到退后台 -12903 失效时可静默热重建而不牵连渲染器。

- 提前预留 M4 温控接口：编码器暴露 `setPrioritizeEncodingSpeed(_ enabled: Bool)`，并在 Step 5 真机实测活跃会话动态修改是否生效；若返回 `kVTPropertyNotSupportedErr`，自动回退为动态调整 `AverageBitRate`（如降至基准码率的 0.75×）供 M4 温控兜底。

> **参考文档**：[Halation65_当前方案路线与iOS平台技术演进方案书.md](<../Halation65_当前方案路线与iOS平台技术演进方案书.md>)

## 二、M3 涉及目录结构、线程队列模型与模块单向依赖图

### 1. 工程目录结构

```text
Halation65/
├── core/
│   ├── color/                                      # [M1 冻结] 零改动
│   └── audio/                                      # [Step 1 新建] 纯 C++17 零堆分配音频核心
│       ├── CMakeLists.txt                          # PC 端 Debug/Release/ASan 独立构建与单测入口
│       └── audio_envelope_limiter.h / .cpp         # 固定增益 + 0.4ms/60ms 包络限幅 + 末级软削波
├── ios/
│   ├── Bridge/
│   │   ├── AudioLimiterBridge.h / .mm              # [Step 1 新建] 极薄 ObjC++ 封装 + 无锁 32 块池桥接
│   │   └── MetalPipelineBridge.h / .mm             # [Step 2 更新] 自建池映射、附件对齐与像素回读断言
│   ├── Camera/
│   │   └── CameraSessionManager.swift              # [Step 3 更新] 关闭自动音频配置 + 预览期挂载内置麦/降级
│   ├── Renderer/
│   │   ├── MetalRenderer.swift                     # [Step 2 更新] 接入 Media 有界池、编码前背压与 GPU 围栏
│   │   └── Shaders/Pass1MainOptical.metal          # [Step 2 视实测微调] float 量化升级 + 32x8 Left 兜底分支
│   ├── Media/                                      # [Step 1 ~ Step 4 核心战场]
│   │   ├── VideoEncoderSinkProtocol.swift          # [Step 1] 统一编码协议 (为 V1.1 ProRes 留缝)
│   │   ├── BoundedIOSurfaceBufferPool.swift        # [Step 1] 独立有界 IOSurface+Metal 缓冲池 (上限 6 帧)
│   │   ├── VTPrewarmEncoderSink.swift              # [Step 1~2] VT 预热、1-1-1 注入、-12903 无感热重建
│   │   ├── AudioBlockPoolBox.swift                 # [Step 3] 强引用保活 32x32KB 原子位图无锁块池
│   │   ├── PureCinemaAudioPipeline.swift           # [Step 3] .measurement 单麦 + 限幅 + ceil 裁剪 + 心跳
│   │   ├── VideoRecorderCoordinator.swift          # [Step 4] 拆队状态机 + 分片 Writer + 7 步收尾 + 异步入库
│   │   ├── LocalStorageWatchdog.swift              # [Step 4] 1 Hz 即时可用空间 < 2.0 GB 看门狗
│   │   └── PendingRecordingRecovery.swift          # [Step 4] 冷启动孤儿扫描与 pendingImportURLs 互斥
│   └── Tests/
│       └── MediaPipelineTests/                     # [Step 5 新建] 元数据、零拷贝、同步与混沌门禁测试套件
└── tests/
    └── native_audio_unit/                          # [Step 5 新建] PC 端 C++ 限幅器数学精度与零分配单测
```

### 2. 五条串行队列边界与并发铁律（根除死锁、TOCTOU 与主线程卡顿）

| 队列 / 线程 | 唯一职责 | 绝对禁令 |
| --- | --- | --- |
| Main Thread | 接收 `UI` 点击、`willResignActive` / `wasInterrupted` 通知，仅做原子置位封锁、申请 `beginBackgroundTask` 与异步派发。 | 严禁同步等待 GPU、`VT`、`AVAssetWriter` 或 `lifecycleQueue`。 |
| `videoCaptureQueue` | 接收相机帧，检查 `isVideoRecordBlocked` 与编码前背压水位，提交 Metal `CommandBuffer` 并 enter() GPU Group。 | 严禁调用 `VT` 编码或写盘。 |
| `audioCaptureQueue` | 接收音频帧，检查 `isAudioRecordBlocked`，调用 C++ 限幅器写入 `AudioBlockPoolBox` 独立块，更新心跳并投递。 | 严禁 Swift ARC 堆分配、ObjC 动态派发或互斥锁等待。 |
| `encodeDispatchQueue` | 接收 Metal addCompletedHandler 的轻量派发，同步执行 `VTCompressionSessionEncodeFrame`。 | 绝不在 Metal 完成线程直接调 `VT`；不操作 `AVAssetWriter`。 |
| `writerQueue` | 专职维护 30 帧视频/音频待写缓冲、执行 `AVAssetWriterInput.append` 与 markAsFinished()。 | 严禁在此队列内调 `VT.flushPendingFrames` 或 `finishWriting` 同步等待。 |
| `lifecycleQueue` | 专职编排 startRecording、stopRecording、双队列 TOCTOU 排空屏障、GPU/VT 排空与 `finishWriting`。 | 与 `writerQueue` 严格拆队；`expirationHandler` 严禁回锁本队列。 |

## 三、分步开发执行详单（Step 1 ~ Step 5 · 共 5.5 ~ 6 个有效工作日）

### Step 1（Day 12）：两级音频 DSP 核心、独立有界 IOSurface 池与 VTCompressionSession 预热底座

#### 1. 新建文件清单

- 新建 `core/audio/CMakeLists.txt`
- 新建 `core/audio/audio_envelope_limiter.h / audio_envelope_limiter.cpp`
- 新建 `ios/Bridge/AudioLimiterBridge.h / AudioLimiterBridge.mm`
- 新建 `ios/Media/VideoEncoderSinkProtocol.swift`
- 新建 `ios/Media/BoundedIOSurfaceBufferPool.swift`
- 新建 `ios/Media/VTPrewarmEncoderSink.swift`

#### 2. 开发目的

- 落地物理自洽、零 Lookahead 延迟、零堆分配的两级 C++17 音频包络限幅器，既消除静态削波谐波失真，又消除 0 ms Attack 阶跃喀哒声；
- 落地与 `VTCompressionSession` 生命周期彻底解耦的有界 IOSurface 缓冲池，确保池满必返 nil 且内存严格封顶；
- 落地常驻预热、统一 1-1-1 色彩属性前移注入、支持 -12903 无感热重建的 HEVC 硬编引擎。

#### 3. 核心算法与系统架构方案

##### 1. 纯 C++17 两级零延迟音频动态包络限幅器（audio_envelope_limiter.cpp）

**前置固定线性数字增益**：默认保守设为 +6.0 dB（$\approx 1.99526\times$），暴露无 AGC 档位 `InputGainPreset`（`.standard (+6 dB) / .loudEnvironmentPad (0 dB)`），补偿 `.measurement` 关闭系统 AGC 后的低拾音电平，同时避免户外高声压持续压平动态。

**前级（平滑峰值包络限幅器）**：

参数锁死：阈值 $T = -2.0\text{ dBFS}$（线性幅值 $0.79433$），指数平滑 Attack 时间常数 $\tau_{\mathrm{att}} = 0.4\text{ ms}$（范围 0.3–0.5 ms），Release 时间常数 $\tau_{\mathrm{rel}} = 60\text{ ms}$。

离散一阶系数：$\alpha_{\mathrm{att}} = e^{-1/(f_s \cdot \tau_{\mathrm{att}})}$，$\alpha_{\mathrm{rel}} = e^{-1/(f_s \cdot \tau_{\mathrm{rel}})}$。对当前采样帧全声道取最大幅值 $m[n] = \max_c \lvert x_c[n] \rvert$（立体声通道联动防声像漂移），更新包络与增益：

$$
e[n] =
\begin{cases}
\alpha_{\mathrm{att}} e[n-1] + (1-\alpha_{\mathrm{att}})m[n], & m[n] > e[n-1] \\
\alpha_{\mathrm{rel}} e[n-1] + (1-\alpha_{\mathrm{rel}})m[n], & m[n] \le e[n-1]
\end{cases}
$$

$$
g[n] = \min\left(1.0, \frac{T}{\max(e[n], 10^{-7})}\right)
$$

采用 $0.4\text{ ms}$ 极快指数 Attack 而非 $0\text{ ms}$ 瞬时阶跃，彻底消除单采样增益折角“喀哒”声；亚毫秒级瞬态尖峰短暂越过 $-2.0\text{ dBFS}$ 后移交末级电路平滑兜底。

**末级（保护性 $C^1$ 软削波）**：

仅对经过前级增益 $u = x \cdot g[n]$ 后仍超过 $T_{\mathrm{clip}} = -1.2\text{ dBFS}$（$0.87096$）的亚毫秒级尖峰生效，硬天花板 $T_{\mathrm{ceil}} = -1.0\text{ dBFS}$（$0.89125$）：

$$
y =
\begin{cases}
u, & \lvert u \rvert \le T_{\mathrm{clip}} \\
\operatorname{sign}(u) \cdot \left(T_{\mathrm{clip}} + (T_{\mathrm{ceil}} - T_{\mathrm{clip}}) \cdot \tanh\left(\frac{\lvert u \rvert - T_{\mathrm{clip}}}{T_{\mathrm{ceil}} - T_{\mathrm{clip}}}\right)\right), & \lvert u \rvert > T_{\mathrm{clip}}
\end{cases}
$$

**格式安全契约**：完整支持 Int16（Interleaved / Non-Interleaved）与 Float32；Int16 归一化按 `/ 32768.0f` 读取，回写时严格钳位至 `[-32768, 32767]` 防 -32768 非对称符号翻转爆音。单次遍历同步输出 Peak / RMS dBFS 给无锁原子电平快照。

##### 2. 独立有界 IOSurface + Metal 缓冲池（BoundedIOSurfaceBufferPool.swift）

**池属性 poolAttributes**：`kCVPixelBufferPoolMinimumBufferCountKey: 4`。

**像素缓冲属性 pixelBufferAttributes**：

- `kCVPixelBufferPixelFormatTypeKey`：`x420`（10-bit）或 420v（8-bit）；

- `kCVPixelBufferWidthKey` / `kCVPixelBufferHeightKey`：传感器原生行序分辨率（如 3840 × 2160）；

- `kCVPixelBufferMetalCompatibilityKey`: true 与 `kCVPixelBufferIOSurfacePropertiesKey`: [:]。

**硬限流分配**：每次取帧必须调用 `CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, auxAttributes, &pixelBuffer)`，其中 `auxAttributes = [kCVPixelBufferPoolAllocationThresholdKey: 6]`。当 6 帧全在 GPU/VT 流水线中时，CoreVideo 严格返回 `kCVReturnWouldExceedAllocationThreshold`（上层收 nil 执行掉帧保预览），将 4K `x420` 编码池显存死锁在 <= 144 MB。

**后台显存回收**：监听 `UIApplication.didEnterBackgroundNotification`（在录制已完全停稳后）调用 `CVPixelBufferPoolFlush(pool, .excessBuffers)` 立即归还待机显存，彻底消除驻留内存炸弹。

##### 3. VideoEncoderSinkProtocol 与 VTPrewarmEncoderSink.swift

```swift
enum VideoEncodingProfile: Equatable {
    case hevc10BitSDR_1_1_1(width: Int, height: Int, fps: Int)  // Tier S/A 默认: x420 + Main10 + 1-1-1
    case hevc8BitSDR_1_1_1(width: Int, height: Int, fps: Int)   // 兼容档: 420v + Main + 1-1-1 (统一标签)
}

protocol VideoEncoderSinkProtocol: AnyObject {
    var onEncodedSampleBuffer: ((CMSampleBuffer, Bool) -> Void)? { get set }
    var onEncodingError: ((Error) -> Void)? { get set }

    func prewarm(profile: VideoEncodingProfile) throws
    func encode(pixelBuffer: CVPixelBuffer,
                pts: CMTime,
                duration: CMTime,
                forceKeyFrame: Bool) throws
    func setPrioritizeEncodingSpeed(_ enabled: Bool) -> Bool
    func setTargetBitRateScale(_ scale: Double)
    func flushPendingFrames(until pts: CMTime) throws
    func invalidate()
}
```

属性前移注入（必须在 `VTCompressionSessionPrepareToEncodeFrames` 之前）：

- 档位与实时流水线：`HEVC_Main10_AutoLevel`（10-bit）或 `HEVC_Main_AutoLevel`（8-bit）；`RealTime = true`；`AllowFrameReordering = false`（零 B 帧，保证 `DTS == PTS`）；`MaxKeyFrameIntervalDuration = 1.0`；`ExpectedFrameRate = fps`；

- 码率与峰值限制：`AverageBitRate` 按 4K30 60 Mbps / 4K60 90 Mbps，配 `DataRateLimits`（1 秒窗口 1.35×）；`PrioritizeEncodingSpeedOverQuality = false`；

- 全档统一 NCLC 1-1-1：`ColorPrimaries = ITU_R_709_2`、`TransferFunction = ITU_R_709_2`、`YCbCrMatrix = ITU_R_709_2`；ChromaLocationTopField / `BottomField` 按 Day 13 实测结论统一注入 Center 或 Left。

**`kVTInvalidSessionErr` (-12903) 无感热重建**：在 encode(...) 或前后台切回时若捕获 -12903，立即在 `encodeDispatchQueue` 上销毁旧会话并按缓存的 currentProfile 同步重建 + PrepareToEncodeFrames，并对该帧强制置 `forceKeyFrame = true` 重试一次，全程与 MetalRenderer 和 `BoundedIOSurfaceBufferPool` 零耦合。

#### 4. 单步验收标准

PC 端 test_audio_limiter.cpp（Debug + Release + ASan）全绿：

- -12 dBFS 线性区增益误差 < 10^-6；阶跃脉冲相邻采样增益变化光滑无喀哒折角；
- +6 dBFS 瞬态尖刺在初始 0.4 ms Attack 窗口内实测触发末级软削波（证明非死代码），且绝对输出峰值严格 <= -1.0 dBFS；
- 1 kHz 持续 -1.0 dBFS 正弦波经前级追踪下垂（$\delta \approx 0.05$，理论稳态峰值约 -1.55 dBFS）后，稳态峰值严格落在 [-2.05, -1.40] dBFS 区间内（低于 -1.2 dBFS 软削波起效点）且 1 kHz 稳态 THD < 1.0%；热路径堆分配次数 = 0。
- iOS 真机测试 `BoundedIOSurfaceBufferPool`：连续申请 6 帧全部成功且 100% 具备 IOSurface 背书，第 7 帧必返 nil；释放任意 1 帧后第 7 次申请立即恢复成功；后台 Flush 后内存立降。

### Step 2（Day 13）：M2 → M3 GPU 零拷贝对接、ChromaLocation 实证、float 量化加固与 tkhd 锁死

#### 1. 修改/新建文件清单

- 更新 `ios/Bridge/MetalPipelineBridge.h / MetalPipelineBridge.mm`
- 更新 `ios/Renderer/MetalRenderer.swift`
- 核验/更新 `ios/Renderer/Shaders/Pass1MainOptical.metal`

#### 2. 开发目的

- Day 13 第一小时优先完成 Apple 硬件 HEVC 编码器对 `ChromaLocation` = Center 是否零转换直通 的真机实证，决定沿用 Center 还是启用无接缝 32 × 8 Apron Left 兜底滤波；
- 将 `x420` 10-bit 末尾量化升格为 float 消除 half 1 LSB 漂移，并用像素回读断言锁死黑/灰/白码值；
- 打通 编码前背压 → 自建有界池 → Pass 1 直写 → `encodeDispatchQueue` 异步送编 → 首帧持续置位 IDR 零拷贝闭环，同时对齐取景器 `CAMetalLayer.colorspace = .itur_709`。

> **参考文档**：[Halation65_当前方案路线与iOS平台技术演进方案书.md](<../Halation65_当前方案路线与iOS平台技术演进方案书.md>)

#### 3. 核心接线与兜底方案

##### 1. Day 13 第一小时首要实证门禁：ChromaLocation 硬件直通核查

喂入带 `kCVImageBufferChromaLocation_Center` 附件的 4K `x420` IOSurface 至 `VTCompressionSession`，同步检查 Xcode Instruments（确认零 `VTPixelTransferSession` 隐式转换）与 ffprobe 输出流 VUI（确认保留 `chroma_location=center`）。

**分支 A（硬件原生直通 Center）**：保持 M2 Pass 1 quad_shuffle_xor 2×2 盒式均值不变，附件与 `VT` 统一标 Center。

> **参考文档**：[节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

**分支 B（若硬件触发隐式转换或强制覆盖为 Left）**：严禁隔列点抽样，立即启用编译期 Function Constant 控制的 `Left (0.0, 0.5)` 无接缝 6-Tap 滤波分支：

- 线程组规格：32 × 8（覆盖 30 × 8 有效像素，两端 `tid.x == 0` 与 `tid.x == 31` 为 1 像素水平 Apron；3840 / 30 = 128 与 2160 / 8 = 270 均精确整除），共享内存 `threadgroup half2 tgCbCr[8][32]` 仅占 1 KiB；

- 两处硬性边界护栏：① 仅有效列 `tid.x >= 1 && tid.x <= 30` 执行 texOutY.write(...)（防止 Apron 线程重复写或越界写）；② `groupX == 0` 且 `tid.x == 0` 的最左边缘全局横坐标必须执行 `max(0, global_x)` 钳位（右边缘同理执行 `min(width - 1, global_x)`），防止越界采样；

- 偶数全局列执行水平 `[0.25, 0.5, 0.25]` + 垂直 `[0.5, 0.5]` 6-Tap Co-sited 滤波写入 texOutUV，附件与 `VT` 统一改为 Left。

##### 2. x420 r16Unorm 末尾量化 float 升级与像素回读断言

为杜绝 half（仅 10-bit 尾数）在中性色度 512（32768 / 65535）附近出现 $\pm 1\text{ LSB}$ 舍入漂移，Pass 1 末尾写出 texOutY / texOutUV 升级为 float 精度计算（10-bit: `y_unorm = (yNorm * 56064.0f + 4096.0f) / 65535.0f`，`c_unorm = (cNorm * 57344.0f + 32768.0f) / 65535.0f`；8-bit: Y 16–235 / C 16–240 + TPDF 抖动）。

> **参考文档**：[iOS原生_Real-Time_LUT_影像引擎技术架构书.md](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>)

Debug 单元测试对送编 `CVPixelBuffer` 做一次平面回读断言，验证注入纯黑 / 中性灰 / 纯白测试图时，10-bit 高 10 位实测值严格等于 64 / 512 / 940（4096 / 32768 / 60160），0 LSB 偏差。

##### 3. 编码前背压、三端附件同源与 encodeDispatchQueue 解耦

**编码前背压主防线**：`videoCaptureQueue` 在提交录制态 Metal 渲染前，读取原子变量 `writerPendingVideoFrames`；若 >= 6 帧，或 `BoundedIOSurfaceBufferPool`.acquire() 返回 nil，本帧自动降级为仅渲染预览纹理（不送编），递增 `preEncodeDroppedFrames` 计数，保证 `VT` 始终编码连续参考的干净 VFR 流，零花屏。

**三端附件同源**：MetalPipelineBridge.mm 对每张送编 `CVPixelBuffer` 写入与 `VTCompressionSession` 100% 一致的 `ITU_R_709_2`（1-1-1）+ 实测选定的 `ChromaLocation` 附件。

**非阻塞完成派发与持续 IDR 置位**：进入录制渲染前执行 inFlightRecordGpuGroup.enter()；在 commandBuffer.addCompletedHandler 中先校验 `commandBuffer.status == .completed`（失败则释放缓冲并立即 leave()，绝不消耗 `forceNextIDR` 标志），成功后异步派发至 `encodeDispatchQueue` 调用 encoderSink.encode(...) 并在送编提交后执行 inFlightRecordGpuGroup.leave()。`forceNextIDR` 仅在收到首个成功 IDR 回调后由协调器清零，根除首帧 GPU 失败导致永久卡死 `waitingFirstIDR`。

**取景器 OOTF 与 `tkhd` 方向锁死**：核验 SDR 取景器 `CAMetalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_709)` 与 1-1-1 成片同源；开录瞬间按设备物理朝向锁死唯一 `CGAffineTransform` 写入 `AVAssetWriterInput.transform`，4K 编码像素零旋转。

> **参考文档**：[Halation65_当前方案路线与iOS平台技术演进方案书.md](<../Halation65_当前方案路线与iOS平台技术演进方案书.md>)

#### 4. 单步验收标准

- Instruments 实证 Pass 1 → VideoToolbox 零 `VTPixelTransferSession` 隐式转换、零额外缓冲拷贝；
- 像素回读断言通过（64 / 512 / 940 误差 0 LSB）；ffprobe 核验输出码流同时满足 10-bit 与 8-bit 均携带标准 1-1-1 且色度相位与 Shader 实测分支一致；
- 主动模拟 `writerPendingVideoFrames = 8` 触发编码前背压，导出成片流畅无任何花屏马赛克。

### Step 3（Day 14）：Pure Cinema 本机单麦原声、无锁 32 块池与精确 ceil() 首帧裁剪

#### 1. 新建/修改文件清单

- 新建 `ios/Media/AudioBlockPoolBox.swift`
- 新建 `ios/Media/PureCinemaAudioPipeline.swift`
- 更新 `ios/Camera/CameraSessionManager.swift`

#### 2. 开发目的

- 彻底堵死 `AVCaptureSession` 静默覆盖 `.measurement` 的暗坑，明确预览期挂载、AirPods 监听豁免与无麦权限 `videoOnly` 降级契约；
- 落地强引用保活、Wait-Free 无锁 32 块音频池（含创建失败防泄漏回滚），杜绝原地覆写系统 `CMBlockBuffer` 与异步 Use-After-Free；
- 落地 ceil() 精确跨边界首帧裁剪、`latestASBD` 冷启动兜底与 1.5 s 音频静默断流心跳。

#### 3. 核心音频架构方案

##### 1. AVAudioSession 定配、权限降级与路由精准过滤

**防静默覆盖铁律**：在 CameraSessionManager 初始化会话时，第一行即显式设置 `captureSession.automaticallyConfiguresApplicationAudioSession = false`。

**音频会话与内置麦绑定**：配置类别 `.playAndRecord`、模式 `.measurement`、选项 `[.allowBluetoothA2DP, .defaultToSpeaker]`（严禁传 `.allowBluetooth` HFP，从而锁死不用蓝牙麦同时保住戴 AirPods 监听不踢回听筒）；通过 `AVAudioSessionPortDescription.setPreferredDataSource` 按后摄/前摄显式绑定对应单颗物理内置麦（Mono，不依赖 `.measurement` 下互斥的多麦波束成形与立体声）。请求 `preferredSampleRate = 48000.0`、`preferredIOBufferDuration = 0.010`，后续全链路以实际回调 ASBD 为准。

**预览期挂载与权限被拒降级**：

- 麦克风已授权（`.authorized`）：在进入取景器初始化 `AVCaptureSession` 时直接挂载内置麦输入与 `AVCaptureAudioDataOutput`（共享同一 `synchronizationClock`，绝不在按快门瞬间调 `commitConfiguration` 导致 100–300 ms 黑闪）。

- 麦克风权限被拒（`.denied` / `.restricted`）：不拦截拍摄，自动降级为 `videoOnly` 静音录制模式——跳过音频输入输出挂载，`UI` 展示非阻塞“静音录制”标识，协调器以 `audioInput == nil` 正常启用分片封装并绕过音频心跳看门狗。

**路由变更精准过滤**：监听 `AVAudioSession.routeChangeNotification` 时，静默忽略纯输出端口变更（戴/摘 AirPods 不断录）；仅当 currentRoute.inputs 发生内置麦实际丢失，或收到 interruptionNotification(.began) / mediaServicesWereResetNotification 时触发安全停录封包。

##### 2. 强引用保活无锁 32 块池（AudioBlockPoolBox.swift）

预分配 1 MiB 64 字节对齐内存，切分为 32 块 × 32 KiB（单块覆盖上限 4096 采样 × 2 声道 × 4 字节，通吃 470 / 480 / 512 / 960 / 1024 等任意硬件包长与 Non-Interleaved 布局）。

通过单原子 32 位位图 `std::atomic<uint32_t> freeMask{0xFFFFFFFFu}` 实现 Wait-Free 分配（CAS 取最低置位）与归还（fetch_or），音频回调线程 0 锁阻塞、0 堆分配。

**异步生命周期防 UAF 与失败回滚护栏**：

```swift
// 创建自有连续 CMBlockBuffer，强引用保活 AudioBlockPoolBox 直至 AAC 编码线程释放完毕
let retainedRefcon = Unmanaged.passRetained(poolBox).toOpaque()
var blockSource = CMBlockBufferCustomBlockSource(
    version: kCMBlockBufferCustomBlockSourceVersion,
    AllocateBlock: nil,
    FreeBlock: audioBlockPoolFreeCallback, // 内部先 fetch_or 归还槽位，再 fromOpaque(refcon).release()
    refCon: retainedRefcon
)
let status = CMBlockBufferCreateWithMemoryBlock(
    allocator: kCFAllocatorDefault,
    memoryBlock: slotPtr,
    blockLength: byteCount,
    blockAllocator: nil,
    customBlockSource: &blockSource,
    offsetToData: 0,
    dataLength: byteCount,
    flags: 0,
    blockBufferOut: &blockBuffer
)
if status != noErr {
    // 硬性护栏：创建失败时系统不会调用 FreeBlock，必须手动归还槽位并释放强引用防泄漏
    poolBox.releaseSlot(slotIndex)
    Unmanaged<AudioBlockPoolBox>.fromOpaque(retainedRefcon).release()
}
```

若极端背压导致 `freeMask == 0` 或单包 > 32 KiB，自动降级为单次系统 kCFAllocatorDefault 堆分配（不走 `FreeBlock`）并累加 `audioPoolFallbackCount` 遥测，绝不崩溃或踩内存。

##### 3. 动态码率、冷启动 latestASBD 兜底、ceil() 首帧裁剪与 1.5 s 心跳

**首包 ASBD 快照与冷启动兜底**：预览期收到首包音频即原子保存 `latestASBD`。若冷启动毫秒级闪电开录导致首帧 IDR 比首包音频先到（`latestASBD == nil`），协调器直接回退读取 `AVAudioSession.sharedInstance().sampleRate` 与 `inputNumberOfChannels` 组装 `outputSettings`（`AVAssetWriterInput` 自带格式转换），不崩溃、不卡死 `waitingFirstIDR`。

**AAC-LC 动态码率与声道布局**：

- `AVFormatIDKey`: `kAudioFormatMPEG4AAC`

- `AVSampleRateKey`: 实际 `sampleRate`

- `AVNumberOfChannelsKey`: 实际 `channelCount`

- `AVEncoderBitRateKey`: `min(320_000, 160_000 * channelCount)`（Mono 160 kbps，V1.1 Stereo 320 kbps，根除单声道 320 kbps -11800 报错）

- `AVChannelLayoutKey`: 显式以 Data 封装 AudioChannelLayout 结构体（Mono 填 `kAudioChannelLayoutTag_Mono`，Stereo 填 `kAudioChannelLayoutTag_Stereo`）。

**音频微队列与 ceil() 跨边界裁剪**：微队列上限 < 100 KiB（Mono 48 kHz 16-bit 约 1.0 s）。确定 `firstVideoIDR_PTS` 后遍历队列：

- `audioEndPTS <= firstVideoIDR_PTS`：整包丢弃；

- `audioPTS < firstVideoIDR_PTS < audioEndPTS`：在已拷贝至自有连续 `CMBlockBuffer` 的样本上，按 `trimSamples = Int(ceil((firstVideoIDR_PTS - audioPTS).seconds * sampleRate))` 向上取整计算裁剪点数；若 `0 < trimSamples < numSamples`，调用 `CMSampleBufferCopySampleBufferForRange` 裁去头部多余采样点（保证 `0 <= trimmedAudioPTS - firstVideoIDR_PTS < 1 ms`）；若 `trimSamples >= numSamples`，整包丢弃；

- `audioPTS >= firstVideoIDR_PTS`：原样入列。

**1.5 s 音频静默断流心跳**：每包音频回调原子写入单调时钟 `lastAudioCallbackUptimeNs = DispatchTime.now().uptimeNanoseconds`；硬性护栏：每次 startRecording() 进入瞬间必须将其显式重置为当前 now（严禁残留 0 或上一段录制的旧时间戳，防开录 500 ms 后误杀）。

#### 4. 单步验收标准

- 真机在安静室内与高声压街头实测 `.measurement` + +6 dB 固定增益（及 0 dB PAD 档），确认无 AGC 抽吸感、无削顶破音；
- 录制中途佩戴与摘下 AirPods：音频输入仍牢牢绑定机身内置麦，录制不中断、无爆音；
- 关闭系统麦克风权限冷启动拍摄：自动进入 `videoOnly` 模式并正常落盘可播分片 .mov；
- 遥测日志断言首帧跨边界裁剪 `0 <= trimmedAudioPTS - firstVideoIDR_PTS < 1 ms`；重复初始化/销毁 `PureCinemaAudioPipeline` 50 次在 Instruments Leaks 下验证 `AudioBlockPoolBox` 0 泄漏、0 Use-After-Free。

### Step 4（Day 15）：拆队录制状态机、7 步零死锁收尾、分片 .mov 与冷启动孤儿恢复

#### 1. 新建文件清单

- 新建 `ios/Media/VideoRecorderCoordinator.swift`
- 新建 `ios/Media/LocalStorageWatchdog.swift`
- 新建 `ios/Media/PendingRecordingRecovery.swift`

#### 2. 开发目的

- 落地 `lifecycleQueue` 与 `writerQueue` 彻底拆队的幂等状态机，以 7 步收尾时序同时消灭 TOCTOU 后台强杀、尾帧丢失、`writerQueue` 死锁与相册 IPC 阻塞 `.idle` 四大并发地雷；
- 落地 10 s 分片 .mov、`Library/Application Support/PendingRecordings/` 落盘、`shouldMoveFile = true` APFS 零拷贝入相册与冷启动互斥孤儿恢复；
- 落地本机真实即时空间 < 2.0 GB 看门狗与 1.5 s 音频静默断流看门狗。

#### 3. 核心状态机与防丢片方案

##### 1. 完整状态机与 7 步防死锁收尾时序

```text
[idle]
   │  startRecording() (lifecycleQueue):
   │   • 重置 lastAudioCallbackUptimeNs = now，置位 forceNextIDR = true
   │   • 解封 isVideoRecordBlocked = false / isAudioRecordBlocked = false
   │   • 锁死 tkhd 方向，启动 LocalStorageWatchdog(2.0GB) 与 AudioHeartbeat(1.5s)
   │   • 开启音频微队列，通知 MetalRenderer 切 RECORDING
   ▼
[waitingFirstIDR]
   │  • 收到第 1 帧视频 IDR -> 清零 forceNextIDR -> 读取 CMVideoFormatDescription (hvcC + 1-1-1 colr)
   │  • 在 Library/Application Support/PendingRecordings/ 创建唯一 URL 并记录 activeRecordingURL
   │  • 初始化 AVAssetWriter:
   │      movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
   │      shouldOptimizeForNetworkUse = false
   │  • 挂载 VideoInput(outputSettings: nil, sourceFormatHint:, transform: tkhd)
   │    与 AudioInput(动态 AAC 160/320kbps, latestASBD 或 AVAudioSession 兜底；videoOnly 时 nil)
   │  • startWriting() -> startSession(atSourceTime: firstVideoIDR_PTS)
   │  • 追赶写入首帧 IDR、后续视频包与 ceil() 裁剪后的音频包
   ▼
[recording]
   │  • 稳态直通写盘；writerQueue 有界队列上限 30 帧视频 (~6 MB) + 32 包音频
   │  • 编码后极端溢出兜底：进入 waitingNextIDR 丢弃残余 GoP 并置位 forceNextIDR 强刷 IDR 恢复
   │  • 任一停录触发 (用户点击 / willResignActive / wasInterrupted / 音频输入丢失 / 1.5s 音频断流 / < 2.0GB / .critical)
   ▼
[finalizing] (幂等门控：重复停录直接返回)
   │  Step 1 [触发点同步]: 立刻原子置位 isVideoRecordBlocked = true & isAudioRecordBlocked = true，
   │                       申请 beginBackgroundTask(expirationHandler 仅打日志 + endBackgroundTask，绝不回锁 lifecycleQueue)，
   │                       异步派发收尾至 lifecycleQueue
   │  Step 2 [TOCTOU 屏障]: lifecycleQueue 上先执行 videoCaptureQueue.sync {} 与 audioCaptureQueue.sync {}，
   │                        封死所有已过检查但未提交的逃逸视频帧与迟到音频包
   │  Step 3 [排空 GPU]:   inFlightRecordGpuGroup.wait(timeout: .now() + .milliseconds(100))
   │                       (didEnterBackground 若计数 >0 补最多 50ms 轻等，确保 0 后台残留 Metal 命令)
   │  Step 4 [排空 VT]:    encodeDispatchQueue.sync {} -> encoderSink.flushPendingFrames(until: .invalid)
   │                       (VT 回调经 writerQueue.async 投递尾帧，零死锁)
   │  Step 5 [FIFO 封口]:  writerQueue.sync { drainRemainingBuffers(); markInputsAsFinished() }
   │                       (所有 append 入口带防御性状态守卫，非 .recording/.draining 直接丢弃)
   │                       * 快退分支：若 assetWriter == nil (极速停录仍在 waitingFirstIDR)，
   │                         清空微队列、清零 forceNextIDR、立即切回 .idle 并 endBackgroundTask
   │  Step 6 [写盘解耦]:   在 lifecycleQueue (非 writerQueue) 调用 assetWriter.finishWriting 并用局部信号量等完；
   │                       落盘成功后将 fileURL 移入线程安全 pendingImportURLs 集合，清空 activeRecordingURL，
   │                       【立即将状态机切回 .idle】以瞬间响应下一次快门！
   │  Step 7 [异步入相册]: 独立后台队列执行 PHPhotoLibrary.performChanges (options.shouldMoveFile = true)；
   │                       成功后从 pendingImportURLs 移除 (仅在文件仍残留时 removeItem，严禁放无条件 defer)；
   │                       失败或无相册权限时保留文件于 PendingRecordings/ 供 App 内待导出；最后 endBackgroundTask
   ▼
[idle]
```

##### 2. 双看门狗与冷启动孤儿恢复（LocalStorageWatchdog.swift & PendingRecordingRecovery.swift）

**真实空间看门狗**：1 Hz 定时读取本机卷 URLResourceKey.`volumeAvailableCapacityKey`（拒绝包含可清理缓存的 `ImportantUsageKey`），剩余低于 2.0 GB（`2_000_000_000` 字节）立即经 `lifecycleQueue` 触发 `stopRecording(reason: .insufficientStorage)`。

**音频静默断流看门狗**：仅在非 `videoOnly` 录制态运行 2 Hz（500 ms）巡检，若 `now - lastAudioCallbackUptimeNs > 1.5 s`，立即触发 `stopRecording(reason: .audioStreamStalled)`，防止 10 s 分片 Writer 无限憋住 4K60 视频帧引发 OOM。

**冷启动孤儿扫描器**：App 启动完成（及回到前台空闲态）后异步扫描 `Library/Application Support/PendingRecordings/`（目录已标记 `isExcludedFromBackup = true`）：

- 强互斥跳过当前 `activeRecordingURL` 以及 `pendingImportURLs` 集合中的所有文件，防闪电开录误扫；

- 用 `AVURLAsset` 检查 `isPlayable && duration.seconds > 0.1`：可播文件（含上次被 SIGKILL 秒杀的分片 .mov）走 `shouldMoveFile = true` 补入系统相册（若相册无权限则计入 App 内“待导出列表”不无限报错）；不可播的零字节残片直接清理。

#### 4. 单步验收标准

- 连续 30 次极速“开录 0.3 秒 → 停录 → 立即再开录”压测：因 `.idle` 已与相册入库解耦，0 卡顿、0 `AVAssetWriter` 状态崩溃、0 尾帧丢失、0 孤儿文件残留；
- 录制中分别执行切后台、拉起闹钟、拨入电话与模拟 1.5 s 音频停流：100% 在 < 400 ms 内安全落盘可播放 .mov，0 次后台 kMTLCommandBufferErrorNotPermitted 强杀。

### Step 5（Day 16 ~ Day 17 · 1.5 天）：元数据核验、4K60 20 分钟 VFR 长录与全量混沌门禁

#### 1. 新建文件清单

- 新建 `tests/native_audio_unit/test_audio_limiter.cpp`
- 新建 `ios/Tests/MediaPipelineTests/MediaPipelineTests.swift`

#### 2. 端到端实测与混沌验收矩阵

| 测试类别 | 真机执行方法 | 硬性通过标准 |
| --- | --- | --- |
| **双档 1-1-1 色彩与方向核验** | 分别用 10-bit 与 8-bit 档在 4 个物理方向录制色卡+灰阶+人像样片，用 `ffprobe -show_streams -show_format` 审计并对比取景器、QuickTime、系统相册、达芬奇与微信。 | • 两档均严格携带 `color_primaries=bt709`、`color_trc=bt709`、`color_space=bt709`（1-1-1）及实测选定的 `chroma_location`；<br>• 10-bit 与 8-bit 切换肉眼零 Gamma 跳变，取景器（`.itur_709`）与 QuickTime/相册一致，4 象限 `tkhd` 正确。 |
| **4K60 20 分钟 VFR 音画同步（三项拆分指标）** | 4K60 10-bit 连续录制 20 分钟（期间主动注入模拟编码前背压 VFR 丢帧），同步拍摄“毫秒级循环光条 + 整秒 1 kHz 蜂鸣”测试源与首尾合掌打板。 | • 相对时钟漂移 < 2 ms / 20 min：ffprobe 首尾 PTS/音频采样计数连续，且 00:05 与 19:55 光声相位差变化 < 2 ms；<br>• 首帧裁剪 < 1 ms：日志断言 `0 <= trimmedAudioPTS - firstVideoIDR_PTS < 1 ms`；<br>• 绝对初相 < 1 帧（< ±16.7 ms）：达芬奇与 QuickTime 回放视听完全贴合。 |
| **SIGKILL 强杀分片恢复测试** | 录制 4K60 满 2 分钟时直接在 Xcode 点击 Stop（模拟 Jetsam 秒杀），重新冷启动 App。 | • 冷启动扫描器自动识别 `PendingRecordings/` 中的分片 .mov 并补入相册，前 1 分 50 秒+ 素材 100% 完整可播。 |
| **低空间零拷贝入相册测试** | 将测试机剩余即时空间压至 2.5 GB，连续录制 1.2 GB 视频至手动停录，再继续录至触碰 2.0 GB 红线。 | • 1.2 GB 视频经 `shouldMoveFile = true` 秒级零拷贝入相册零 ENOSPC；触碰 2.0 GB 红线立即优雅停录封包不损片。 |
| **本机混沌与 M4 接口预验** | 录制中依次执行：① 拨入电话/弹闹钟；② 上滑切后台；③ 戴上/摘下 AirPods；④ 拒绝麦权限录 `videoOnly`；⑤ 模拟 1.5 s 音频停流；⑥ 活跃会话调用 `setPrioritizeEncodingSpeed(true)`。 | • ①②⑤ 100% 落盘可播 .mov 且 0 后台 Metal 强杀；③ 不断录；④ 正常静音录；⑥ 记录硬件返回值，若报 -12900 验证 `AverageBitRate * 0.75` 兜底生效。 |

## 四、M3 结项硬性门禁核对单（Exit Gates Checklist）

进入 M4（高光优先 AE、$EV_{100}$ 门控 CCT、`.standard` 防抖锚点与 ThermalPowerGovernor 四态热控）前，以下门禁必须全部勾绿，任一项不达标严禁结项：

> **参考文档**：[iOS原生_Real-Time_LUT_影像引擎技术架构书.md](<../iOS原生_Real-Time_LUT_影像引擎技术架构书.md>)

- [ ] **门禁 1（零拷贝、有界内存与 -12903 韧性）**：Instruments 核验 Pass 1 → 自建 `BoundedIOSurfaceBufferPool`（上限 6 帧）→ VideoToolbox 全程零 `VTPixelTransferSession` 隐式转换、零额外拷贝；退后台 Flush 显存回落、回前台 -12903 自动热重建成功；10,000 帧录制内存水平零泄漏。

- [ ] **门禁 2（统一 1-1-1 色彩、量化与方向交付）**：ffprobe 验证 10-bit 与 8-bit 成片均为标准 1-1-1 与实测一致的 `ChromaLocation`；`x420` 像素回读 64 / 512 / 940 误差 0 LSB；取景器（`.itur_709`）、系统相册、QuickTime、达芬奇与微信无反差跳变；4 象限 `tkhd` 正确。

- [ ] **门禁 3（音画同步三指标与 DSP 单测全绿）**：PC 端 test_audio_limiter.cpp 全绿（含 1 kHz [-2.05, -1.40] dBFS / THD < 1.0% 与软削波触发证明）；4K60 20 分钟 VFR 长录满足相对漂移 < 2 ms、首帧裁剪 < 1 ms、绝对初相 < 1 帧。

- [ ] **门禁 4（全场景防丢片混沌通关）**：Xcode Stop 模拟 SIGKILL 后分片 .mov 冷启动 100% 找回；2.5 GB 剩余空间录 1.2 GB 零拷贝入相册成功；< 2.0 GB 看门狗、1.5 s 音频静默看门狗、来电/闹钟/切后台、AirPods 戴摘不断录、`videoOnly` 无麦降级与 30 次极速启停全部 0 崩 0 丢片。

- [ ] **门禁 5（架构洁净度与后续演进解耦）**：`core/color/` 保持 M1 Git Tag 零修改；`VideoEncoderSinkProtocol` 随时可插拔 V1.1 ProRes；M4 温控降载接口已完成真机可用性实测并签字。

## 五、M3 个人开发者每日自检七大红线清单

- **防花屏背压红线**：是否把常规背压丢帧 100% 前置在编码之前（`writerPendingVideoFrames >= 6` 或自建池返 nil）？编码后极端溢出是否严格执行 GoP 级截断 + 强刷 IDR，绝不随机丢弃中间 P 帧？

- **拆队与 TOCTOU 屏障红线**：finalizing 是否运行在独立 `lifecycleQueue`？是否在等待 GPU Group 之前先执行了 `videoCaptureQueue.sync {}` 与 `audioCaptureQueue.sync {}`？`finishWriting` 是否在 `writerQueue` 之外等待且 `expirationHandler` 绝不回锁 `lifecycleQueue`？

- **三端同源 1-1-1 与 float 量化红线**：`CVPixelBuffer` 附件、`VTCompressionSession` 属性与 `AVAssetWriter` Passthrough 是否三端完全一致为 1-1-1？Pass 1 末尾写出 `r16Unorm` 是否已升格为 float 计算？若启用 32 × 8 Left 兜底，是否锁死 `tid.x in 1...30` 写保护与左边缘 `max(0, global_x)` 钳位？

- **音频会话与动态码率红线**：`captureSession.automaticallyConfiguresApplicationAudioSession = false` 是否已写死？`.playAndRecord` 是否补了 `.allowBluetoothA2DP`（且禁 `.allowBluetooth`）？AAC 码率是否按 `min(320_000, 160_000 * channelCount)` 动态计算且冷启动 `latestASBD == nil` 有兜底？

- **无锁块池防 UAF 与失败回滚红线**：`AudioBlockPoolBox` 是否用 `Unmanaged.passRetained` 传入 `refcon` 并在 `FreeBlock` 中先归还槽位再 release？`CMBlockBufferCreateWithMemoryBlock != noErr` 分支是否手动归还了 `freeMask` 与强引用？

- **分片、心跳与零拷贝入库红线**：`movieFragmentInterval = 10s` 是否配齐了 `shouldOptimizeForNetworkUse = false` 与 1.5 s 音频静默看门狗（且每次 startRecording() 重置心跳为 now）？入相册是否锁死 `shouldMoveFile = true` 且绝不在无条件 defer 中删文件？

- **即时空间与孤儿互斥红线**：磁盘看门狗是否读取 `volumeAvailableCapacityKey`（非 `ImportantUsageKey`）且阈值 >= 2.0 GB？冷启动扫描 `PendingRecordings/` 是否同时互斥跳过了 `activeRecordingURL` 与 `pendingImportURLs`？

## 六、红蓝对抗终审决议闭环档案（ADR Closure Log · 100% CLOSED）

经红蓝双方三轮高强度代码级对抗，M3 全部 10 项核心架构争议与隐蔽工程雷区已全部锁死归档：

| 决议编号 | 评审议题与底层暗坑 | 终局裁决状态 | 锁定执行方案摘要 |
| --- | --- | --- | --- |
| ADR-M3-01 | 10-bit (1-1-1) 与 8-bit (1-13-1) 标签分裂（修订 ADR-iOS-03） | CLOSED（全 SDR 统一 1-1-1） | 10-bit 与 8-bit SDR 统一锁死 NCLC 1-1-1；取景器 `CAMetalLayer.colorspace = .itur_709` 对齐 ColorSync OOTF，消除双档跳变与社交/非编兼容炸弹。 |
| ADR-M3-02 | `VT` 内部缓冲池上限失效与 -12903 级联崩溃（修订 ADR-iOS-06） | CLOSED（独立有界 IOSurface 池） | Media 层自建 IOSurface + Metal 池并通过 `AllocationThreshold = 6` 硬限流；后台 Flush 显存；`VT` 捕获 -12903 独立无感热重建。 |
| ADR-M3-03 | 编码后丢 P 帧导致整秒 HEVC 花屏 | CLOSED（编码前主背压 + GoP 兜底） | `writerPendingVideoFrames >= 6` 时在编码前丢弃原帧生成干净 VFR；30 帧编码后队列极端溢出则整 GoP 丢弃并强刷 IDR。 |
| ADR-M3-04 | `ChromaLocation` = Center 直通性、Left 抗锯齿与 `r16Unorm` 1 LSB 漂移 | CLOSED（Day 13 实证 + 32×8 6-Tap） | Day 13 首小时实测 Center 零转换；回退 Left 时用 32×8 1 KiB 共享内存 6-Tap（带 `tid.x in 1...30` 写保护与 `max(0, x)` 钳位）；`r16Unorm` 末尾升格 float。 |
| ADR-M3-05 | 音频静态 tanh 失真、0 ms Attack 死代码与原地改写系统缓冲 | CLOSED（0.4ms/60ms 包络 + 无锁 32 块池） | `core/audio/` 采用 +6 dB 固定增益 + 0.4 ms / 60 ms -2.0 dBFS 包络 + [-1.2, -1.0] dBFS 软削波（1 kHz 单测收敛 [-2.05, -1.40] dBFS、THD < 1.0%）；`AudioBlockPoolBox` 强引用保活 + 失败回滚。 |
| ADR-M3-06 | `.measurement` 被覆盖、Mono 320 kbps 崩溃与 AirPods 误停录 | CLOSED（防覆写 + 动态码率 + A2DP 豁免） | 显式关闭 `automaticallyConfiguresApplicationAudioSession`；补 `.allowBluetoothA2DP`；码率按 `min(320_000, 160_000 * ch)` + `latestASBD` 冷启动兜底；无麦权限降级 `videoOnly`。 |
| ADR-M3-07 | 收尾 `writerQueue` 死锁、TOCTOU 后台强杀、漏排空音频与入库卡 `.idle` | CLOSED（双队列拆分 + 7 步屏障） | 拆出 `lifecycleQueue`；停录先置原子封锁再 `videoCaptureQueue.sync` + `audioCaptureQueue.sync` 堵死 TOCTOU；`finishWriting` 落盘后移入 `pendingImportURLs` 立刻回 `.idle`，相册入库独立异步。 |
| ADR-M3-08 | Jetsam 秒杀丢 `moov`、分片音频憋死内存与孤儿恢复竞态 | CLOSED（10s 分片 + 1.5s 心跳 + 互斥恢复） | 启用 `movieFragmentInterval = 10s`；配 1.5 s 音频静默看门狗（开录重置 now）；存 `Application Support/PendingRecordings/`，冷启动扫描互斥 `activeRecordingURL` 与 `pendingImportURLs`。 |
| ADR-M3-09 | 入相册全量拷贝双倍空间与 `ImportantUsageKey` 误报 ENOSPC | CLOSED（shouldMoveFile + 即时空间 2.0 GB） | 入相册强制 `shouldMoveFile = true` APFS 零拷贝；看门狗改查 `volumeAvailableCapacityKey` 并将硬停录线上调至 2.0 GB。 |
| ADR-M3-10 | 拍手绝对值 < 2 ms 违背帧周期量化物理下限 | CLOSED（三指标拆分 + 5.5–6 天排期） | 拆分为“4K60 20 分钟 VFR 相对漂移 < 2 ms + ceil() 首帧裁剪 < 1 ms + 绝对初相 < 1 帧”，并留足 1.5 天专跑长录与全量混沌压测。 |
