# 节点 M4 开发指导书：iOS 相机控制（3A/防抖）、四态热控与硬件交互引擎（v1.1 终局定稿）

> **文档状态**：红蓝对抗二轮终审签发版（Baseline v1.1 Final，已合入全部 P0/P1 补丁与准出清单，100% CLOSED，准予立即进入研发）
>
> **联合签发**：红队（iOS / AVFoundation / Metal / 热控与并发稳定性评审组） × 蓝队（iOS 相机控制、温控功耗与硬件交互架构师）
>
> **对齐基线**：《Halation65 iOS 原生 Real-Time LUT 影像引擎技术架构书（v1.0）》、《Halation65 iOS 项目节点安排与分模块独立开发路线图（v1.2）》、《节点 M2 开发指导书（v1.1 Apple Silicon 终局版）》、《节点 M3 开发指导书（v1.1 终局定稿）》及架构决议 `ADR-M4-01 ~ ADR-M4-09`
>
> **开发角色**：阶段 D —— iOS 相机控制（3A/防抖）、温控功耗与硬件交互工程师
>
> **目标软硬件基线**：iOS 17.0+（`AVCaptureEventInteraction` 17.2+，`AVCaptureControl` 18.0+ 按运行时能力探测启用），Apple Silicon（`arm64`），Swift 5.10/6 + `AVFoundation` + `CoreMotion` + `Metal`
>
> **预计工期**：6 个有效工作日（Day 19 $\sim$ Day 24；适配无 Mac 云打包工作流，**全程仅需 2 次真机装机集中验证**）

---

## 一、 M4 核心使命、前置契约保护与“两包集中验证”策略

完成 M1 色彩核心、M2 Metal 渲染与 M3 纯本机录制后，M4 的核心使命是为引擎装上**线性域高光优先测光大脑、抗 ND 误杀的双照度白平衡门控、无冲突热控与暗场仲裁器，以及原生硬件操控入口**。

### 1. 对 M1 / M2 / M3 既有契约的严格保护

| 上游模块 | 既有契约与冻结状态 | M4 的零侵入接入方式 |
| :--- | :--- | :--- |
| **M1 `core/color/`** | 已打 Git Tag **绝对冻结**，零代码修改。 | 先执行 2 分钟静态审计确认 `ambient_cct_kelvin` 在 `core/color/` 中仅被 `ApplyDualIlluminantWarmDamp` 单点消费；Swift 侧将目标衰减 $d_{\text{eff}} \in [0, 0.30]$ 闭式反解为等效 `ambient_cct_kelvin` 注入 `LutEngineBridge`，**不改 M1 一行 C++ 代码**。 |
| **M2 `ios/Renderer/`** | `Pass0PyramidAndHist.metal` 已直接统计 256 桶 `yFull`，`CommonUniforms.h` 已预埋 `kFC_EnableHistogram` 与 `kFC_SeriousThermal1Tap`。 | **Pass 0 / Pass 1 Shader 零重写**：CPU 侧用 256 元查表完成线性化；录中直接切 `kFC_EnableHistogram = false` 关停直方图；`MetalRenderer` 仅订阅单一仲裁指令 `EffectivePreviewPowerPolicy`。 |
| **M3 `ios/Media/`** | 已预留 `setPrioritizeEncodingSpeed(_:)`、`setTargetBitRateScale(_:)`（并同步缩放 `DataRateLimits`）与 `stopRecording(reason: .thermalCritical)`。 | `.serious` 态以预览降频 + 1-Tap 解锐 + 轻度压暗为主降耗杠杆，码率缩放作辅助降 NAND 发热；`.critical` 态走 M3 标准 7 步防死锁收尾。 |

### 2. 无 Mac 云打包工作流的“两包集中验证”策略（拒绝碎片化编译）

为避免每写完一个文件就触发一次 GitHub Actions 云端构建与 Sideloadly 装机，M4 严格将开发与验证切分为**两次集中出包**：

* **Day 19 $\sim$ Day 21（连续编码，0 次真机装机）**：连续完成 Step 1（线性域 AE）、Step 2（$EV_{100}$ 门控与锁参）、Step 3（`lensPosition` 呼吸与防抖回读）及 `M4TelemetryRecorder` 遥测记录器。
* **真机验证包 Build A（Day 21 末，第 1 次装机）**：一次装机，在室内窗景、50 Hz 灯光、夜景路灯/红蓝霓虹、室内暖灯与户外夕阳（含 ND 补偿开关）下连拍，导出 CSV 遥测回 Windows 用 Python 一次性验完 Step 1 $\sim$ Step 3。
* **Day 22 $\sim$ Day 23（连续编码，0 次真机装机）**：连续完成 Step 4（四态热控与 `PreviewPowerPolicyResolver` 仲裁器）、Step 5（三脚架暗场、`IdleTimerCoordinator`、双解耦硬件控制）及 `M4DebugOverrides` 3 秒快进面板。
* **真机验证包 Build B（Day 24，第 2 次装机）**：一次装机，集中完成四态热控压测、三脚架暗场/拿起自醒/防误触、Camera Control 协同及全量 Exit Gates 结项门禁验收。

---

## 二、 M4 涉及目录结构与线程/并发边界

### 1. 工程目录结构

```text
Halation65/
└── ios/
    ├── Camera/                                     # [M4 主战场]
    │   ├── MotionTelemetryService.swift            # [Step 1 新建] 全局唯一 CMMotionManager 单例 (25/4/0 Hz)
    │   ├── CameraWhiteBalanceSanitizer.swift       # [Step 2 新建] isFinite + 范围钳位 + lastValidGains/5500K 回退
    │   ├── ExposureAEController.swift              # [Step 1 新建] 线性域高光 AE + 单调夜景护栏 + syncTime + 50/60Hz
    │   ├── IlluminanceCCTGate.swift                # [Step 2 新建] EV_100 + ND 补偿 + 4Hz 限频(手动 bypass)
    │   ├── StabilizationOpticalSync.swift          # [Step 3 新建] lensPosition 分镜头呼吸(定焦短路) + EIS 回读
    │   ├── PreviewPowerPolicyResolver.swift        # [Step 4 新建] 无状态纯函数仲裁器 (热控 vs 三脚架暗场)
    │   ├── ThermalPowerGovernor.swift              # [Step 4 新建] 四态热控 + 待机热保护 + 15s 滞回
    │   ├── TripodCinemaDimController.swift         # [Step 5 新建] 30s 静止整数分频暗场 + 0.25s 唤醒 + 拿起自醒
    │   ├── IdleTimerCoordinator.swift              # [Step 5 新建] @MainActor 托管 isIdleTimerDisabled 防锁屏杀录
    │   ├── HardwareControlCoordinator.swift        # [Step 5 新建] 17.2+ EventInteraction 与 18.0+ Slider 解耦
    │   ├── M4TelemetryRecorder.swift               # [Step 3 新建] 环形缓冲 + 5s/异常强刷 CSV 导出 + Debug 3s 快进
    │   └── CameraSessionManager.swift              # [Step 1~5 更新] 统一 sessionQueue 串行硬件写入 + controlEpoch 锁参
    ├── Renderer/
    │   ├── OpticalModulator.swift                  # [Step 3~4 更新] 呼吸缩放、1-Tap 开关与双斜坡(1.5s 暗/0.25s 亮)
    │   └── MetalRenderer.swift                     # [Step 1,4,5 更新] 1KiB 直方图值拷贝 + 订阅单一仲裁指令
    └── Tests/
        └── CameraControlTests/                     # [Step 6 新建] 线性 AE、EV_100、仲裁器与状态机纯逻辑单测
```

### 2. 线程与硬件锁归口铁律（`ADR-M4-07`）

| 队列 / 机制 | 唯一职责 | 绝对禁令 |
| :--- | :--- | :--- |
| **`sessionQueue`（串行）** | **全 App 唯一允许调用 `device.lockForConfiguration()` 写入 `AVCaptureDevice` 硬件参数的队列**（涵盖 AE 下发、开录锁参、切镜头、防抖配置）。 | 严禁 `controlQueue` 与 `CameraSessionManager` 并发争抢硬件锁。 |
| **`controlQueue`（串行）** | 接收 `MetalRenderer` 值拷贝的 1 KiB 直方图计算 $\Delta EV_{\text{eff}}$；计算 $EV_{100}$ 门控与限频；运行热控与暗场状态机并输出 `EffectivePreviewPowerPolicy`。 | 严禁主线程同步阻塞等待 `controlQueue`。 |
| **`controlEpoch`（`OSAllocatedUnfairLock`）** | 单调递增令牌。点击开录时**无阻塞原子自增 `controlEpoch`**，立即令所有在途 AE 计算结果失效；随后在 `sessionQueue` 直接锁定最后一次已提交目标值（冷启动未提交过则兜底读取经清洗的实时硬件值）。 | 严禁在主线程做同步屏障引发 20 $\sim$ 40 ms UI 卡顿。 |

---

## 三、 分步开发执行详单（Step 1 $\sim$ Step 6 · 共 6 个有效工作日）

### Step 1（Day 19）：全局运动单例与线性域单调防振荡高光 AE（`ADR-M4-01`、`ADR-M4-07`）

#### 1. 新建/修改文件清单

* **新建** `ios/Camera/MotionTelemetryService.swift`
* **新建** `ios/Camera/ExposureAEController.swift`
* **更新** `ios/Renderer/MetalRenderer.swift`（在 `addCompletedHandler` 内直接执行 1 KiB 直方图值拷贝并派发 `controlQueue`；录中默认切 `kFC_EnableHistogram = false`）

#### 2. 核心算法与防坑锁死方案

* **1. 全局唯一 `MotionTelemetryService`（`ADR-M4-07`、`ADR-M4-08`）**：
  * 持有全 App 唯一的 `CMMotionManager`，强制调用 `startDeviceMotionUpdates(using: .xArbitraryZVertical)` 读取**系统融合已去零偏的 `CMDeviceMotion.rotationRate`**（严禁使用未去温漂的原始 `CMGyroData`）。
  * 自适应频率切换：**活跃取景 25 Hz**（快速捕捉急摇保护快门） $\rightarrow$ **录制中 4 Hz**（250 ms 周期，低功耗检测三脚架静止与拿起自醒） $\rightarrow$ **深睡/后台 0 Hz**（`stopDeviceMotionUpdates()` 彻底断电）。

* **2. 256 元查表线性化（Zero Shader Rewrite）**：
  * `ExposureAEController` 切换输入档时预生成 `binToLinearLUT[256]`：Apple Log 严格按架构书分段逆变换 $R(P) = 2^{(P-\delta)/\gamma} - \beta$（18% 中灰锚定 $P \approx 0.4883$）；HLG 用逆 OETF；8-bit 用 BT.1886 `pow(y, 2.4)`。
  * 从 1 KiB 直方图副本 $O(256)$ 同步读出 $L_{p50}$、$L_{p95}$、$L_{p99}$。Apple Log 档默认 $L_{\text{target}}$ 初始按 18% 中灰上方 $+3.5\text{ EV}$（$L_{\text{target}} \approx 2.04$，$P \approx 0.78$）起测，并支持叠加自定义滑块偏移 `userExposureBiasEV`（$L_{\text{target,eff}} = L_{\text{target}} \cdot 2^{\text{userExposureBiasEV}}$）。

* **3. EV 误差域单调下界夜景保护公式（数学可证零振荡）**：
  * 设夜景中位保底锚点 $L_{p50,\text{floor}} = 0.045$（中灰下方 $-2.0\text{ EV}$），分别计算三项 EV 误差：
    $$\Delta EV_{p99} = \log_2\left(\frac{L_{\text{target,eff}}}{\max(L_{p99}, 10^{-4})}\right),\quad \Delta EV_{p95} = \log_2\left(\frac{L_{\text{target,eff}}}{\max(L_{p95}, 10^{-4})}\right),\quad \Delta EV_{\text{floor}} = \log_2\left(\frac{L_{p50,\text{floor}}}{\max(L_{p50}, 10^{-4})}\right)$$
  * 用尺度不变的 EV 落差定义点光源权重（严格保证 $\text{edge}_0 < \text{edge}_1$）：
    $$w_{\text{pinpoint}} = \operatorname{smoothstep}\left(1.5,\ 3.0,\ \log_2\frac{\max(L_{p99}, 10^{-4})}{\max(L_{p95}, 10^{-4})}\right)$$
  * 最终合成误差（随曝光严格单调递减，存在唯一平衡点，彻底杜绝极限环振荡）：
    $$\Delta EV_{\text{guard}} = \min(\Delta EV_{p95},\ \Delta EV_{\text{floor}})$$
    $$\Delta EV_{\text{eff}} = \operatorname{lerp}\left(\Delta EV_{p99},\ \max(\Delta EV_{p99},\ \Delta EV_{\text{guard}}),\ w_{\text{pinpoint}}\right)$$
  * 施加死区（$|\Delta EV_{\text{eff}}| < 0.08\text{ EV}$ 不动作）与最大步长钳位（$\pm 0.25\text{ EV/step}$）。

* **4. `syncTime` Smith Predictor 延迟门控 + 超时熔断**：
  * 记录 `setExposureModeCustom` 回调的 `syncTime`。先校验 `CMTIME_IS_NUMERIC(syncTime)`，在 `samplePTS < syncTime` 期间丢弃旧直方图；若单调时钟等待超过 **300 ms** 自动熔断放行下一次 AE，严防卡死。

* **5. 50 Hz / 60 Hz 抗频闪快门表与强光连续缩短策略**：
  | 录制帧率 | 60 Hz 电网默认快门 | 50 Hz 抗频闪默认快门 | 50 Hz 专业备选 |
  | :--- | :--- | :--- | :--- |
  | **24 fps** | `1/48 s` ($180^\circ$) | `1/50 s` ($172.8^\circ$) | — |
  | **30 fps** | `1/60 s` ($180^\circ$) | `1/50 s` ($216^\circ$) | `1/100 s` ($108^\circ$) |
  | **60 fps** | `1/120 s` ($180^\circ$) | `1/100 s` ($216^\circ$) | — |
  * 运动急摇（25 Hz 陀螺仪 $\|\boldsymbol{\omega}\| > 0.6\text{ rad/s}$）时允许平滑抬升快门下限防拖影。
  * **ISO 触底 `minISO` 策略**：一旦需要比 `1/100 s`（50 Hz）或 `1/120 s`（60 Hz）更短的快门，**取消无物理意义的 1/200 s 阶梯**，一律改为**连续平滑缩短快门**并在持续超过 1.5 s 时弹出非阻塞“建议加装外置 ND”提示。

---

### Step 2（Day 20）：白平衡防绿清洗、抗 ND 误杀的 $EV_{100}$ 门控与无阻塞锁参（`ADR-M4-04`）

#### 1. 新建/修改文件清单

* **新建** `ios/Camera/CameraWhiteBalanceSanitizer.swift`
* **新建** `ios/Camera/IlluminanceCCTGate.swift`
* **更新** `ios/Camera/CameraSessionManager.swift`（挂载无阻塞 `controlEpoch` 开录锁参）

#### 2. 核心算法与防坑锁死方案

* **1. `CameraWhiteBalanceSanitizer`（严禁回退 `(1, 1, 1)`）**：
  * 持有 `lastValidGains` 缓存。每次校验三通道 `isFinite` 后硬钳位至 `[1.0, device.maxWhiteBalanceGain]`。
  * 若遇异常帧（`NaN` / `Inf`）：优先回退 `lastValidGains`；仅冷启动尚无合法帧时，回退 `device.deviceWhiteBalanceGains(for: WhiteBalanceTemperatureAndTintValues(temperature: 5500, tint: 0))` 经钳位后的值，**严禁回退原始 `(1, 1, 1)` 导致全片变绿**。
  * 在 `temperatureAndTintValues(for:)`、开录锁参、45 s 深睡眠唤醒三处强制复用。

* **2. 抗外置 ND 误杀的 $EV_{100}$ 门控**：
  * 物理场景照度（叠加用户标记的外置 ND 档位 `ndCompensationStops`，默认 `0`，支持 `0/2/3/4/5/6 EV`）：
    $$EV_{100,\text{scene}} = \log_2\left(\frac{N^2}{t}\right) - \log_2\left(\frac{\mathrm{ISO}}{100.0}\right) + \text{ndCompensationStops}$$
  * 当用户开启 `preserveAmbientWarmth`（“保留环境暖光”）时强制 $d_{\text{eff}} = 0$；否则按平滑公式计算：
    $$w_{\text{cct}} = \operatorname{smoothstep}(3800.0,\ 2700.0,\ \mathrm{CCT}),\quad w_{\text{ev}} = 1.0 - \operatorname{smoothstep}(7.0,\ 8.5,\ EV_{100,\text{scene}})$$
    $$d_{\text{eff}} = 0.30 \cdot w_{\text{cct}} \cdot w_{\text{ev}} \in [0.0,\ 0.30]$$

* **3. 自动限频 vs 手动 Bypass 直通**：
  * 自动 CCT 驱动的 $d_{\text{eff}}$ 仅在 $|\Delta d_{\text{eff}}| \ge 0.02$（或触达 `0.0` / `0.30` 端点）且距离上次重烘焙 $\ge 250\text{ ms}$（最高 4 Hz）时触发 M1 重烘焙；录中完全冻结（0 次自动重烘焙）。
  * **手动 Bypass 通道**：用户主动拨动 `ndCompensationStops`、`preserveAmbientWarmth`、双 LUT 强度或 2D 白平衡盘时，**绕过 250 ms 限频器立即触发重烘焙**，保证零滞后跟手体验。

---

### Step 3（Day 21）：`lensPosition` 分镜头呼吸、防抖回读与遥测记录器（`ADR-M4-03`、`ADR-M4-09`）

#### 1. 新建/修改文件清单

* **新建** `ios/Camera/StabilizationOpticalSync.swift`
* **新建** `ios/Camera/M4TelemetryRecorder.swift`
* **更新** `ios/Renderer/OpticalModulator.swift`

#### 2. 核心方案与 Build A 集中验证

* **1. `device.lensPosition` 主路径与定焦短路（`ADR-M4-03`）**：
  * 生产链路**不强行开启 `isCameraIntrinsicMatrixDeliveryEnabled`**，彻底消除与 `.standard` EIS 的硬件互斥风险。
  * 切镜头时先检测 `isFocusModeSupported(.autoFocus) || isFocusModeSupported(.continuousAutoFocus)`：若为固定焦距镜头（如无微距超广角），**直接短路呼吸模块，死锁 `focalLengthNormScale = 1.0`**。
  * 自动对焦镜头以 `lensPosition = 1.0`（无穷远）锚定 `1.0`，按物理镜头独立查表输出 `[0.92, 1.10]` 并经一阶低通滤波（$\tau = 0.25\text{ s}$）；`commitConfiguration()` 后强制回读 `videoConnection.activeVideoStabilizationMode` 写入遥测。
  * 核验 `Pass1MainOptical.metal` Pre-LUT $\cos^4\theta$ 暗角中心绝对死锁在 `(0.5, 0.5)`。

* **2. `M4TelemetryRecorder`（`ADR-M4-09`）**：
  * 记录 `(pts, Y_p99, Y_p95, Y_p50, deltaEV, iso, shutter, EV100, rawCCT, d_eff, focalScale, thermalState, previewDivisor, gyroMag, buttonLatencyMs)` 至内存环形缓冲。
  * **强制刷盘保护**：每 **5 s** 定时刷盘，并在收到 `.critical` 或 `willResignActive` 时强制 `flush()`，导出 CSV 至 `Documents/` 供“文件”App 拷回 Windows 用 Python 绘图。

> **【真机验证包 Build A · Day 21 末 · 第 1 次云打包装机】**
> 一次性验证 Step 1 $\sim$ Step 3：室内窗景高光收敛、50 Hz 灯光无频闪、夜景路灯无拉风箱、**夜景红蓝霓虹灯高饱和单通道余量核验**、室内暖灯 vs 户外夕阳（挂 ND 补偿）双照度门控、开录锁参零漂移、`.standard` 防抖回读与暗角 0 漂移。导出 CSV 回 Windows 画曲线确认全部收敛后，再进入 Day 22 编码。

---

### Step 4（Day 22）：四态热控引擎与双源策略仲裁器（`ADR-M4-02`、`ADR-M4-06`）

#### 1. 新建/修改文件清单

* **新建** `ios/Camera/PreviewPowerPolicyResolver.swift`
* **新建** `ios/Camera/ThermalPowerGovernor.swift`
* **更新** `ios/Renderer/MetalRenderer.swift`、`ios/Renderer/OpticalModulator.swift`

#### 2. 核心算法与整数分频铁律

* **1. 采集帧率严格整数分频表（`ADR-M4-02` · 彻底废除 `CAFrameRateRange` 与跨频 24 Hz）**：
  | 采集帧率 | `.fair` 热控监看 | `.serious` 热控监看 | 三脚架暗场监看 |
  | :--- | :--- | :--- | :--- |
  | **60 fps** | 1/2 分频 $\rightarrow$ **30 Hz** (`0.030s`) | 1/3 分频 $\rightarrow$ **20 Hz** (`0.046s`) | 1/4 分频 $\rightarrow$ **15 Hz** (`0.062s`) |
  | **30 fps** | 维持 30 Hz 或 1/2 $\rightarrow$ **15 Hz** (`0.062s`) | 1/2 分频 $\rightarrow$ **15 Hz** (`0.062s`) | 1/2 分频 $\rightarrow$ **15 Hz** (`0.062s`) |
  | **24 fps** | 维持 24 Hz | 1/2 分频 $\rightarrow$ **12 Hz** (`0.078s`) | 1/2 分频 $\rightarrow$ **12 Hz** (`0.078s`) |
  * 所有被分频跳过的帧，Pass 1 强制切 `REC_NoPreviewWrite` PSO，**绝不调用 `metalLayer.nextDrawable()`，绝不编码 Pass 2**；保留帧调用 `present(drawable, afterMinimumDuration:)`，同时兼容 120 Hz ProMotion 与 60 Hz 屏，零 Drawable 背压。

* **2. 无状态纯函数仲裁器 `PreviewPowerPolicyResolver`（消除热控与暗场写冲突）**：
  * `MetalRenderer` 与 HUD 仅订阅仲裁器输出的唯一合成策略：
    * `effectiveDivisor = max(thermalDivisor, tripodDivisor)`
    * `effectiveDim = min(thermalDim, tripodDim)`（渐暗斜坡 **1.5 s**，唤醒亮屏斜坡 **0.25 s**）
    * `effectiveHudOpacity = min(thermalHud, tripodHud)`（常态 `1.0` / `.serious` `0.75` / 暗场 `0.25`）
    * `effectiveEdrCap = min(thermalEdrCap, tripodEdrCap)`（**严禁录中翻转 `wantsExtendedDynamicRangeContent`**）

* **3. 四态热控 + 待机热保护（`ADR-M4-06`）**：
  * App 启动与回前台**主动拉取初始 `ProcessInfo.processInfo.thermalState`**。
  * **`.nominal`**：满帧预览、4-Tap 解锐、满血码率。
  * **`.fair`**：按上表整数分频降监看帧率，EDR 余量 1.5 s 平滑降至 `1.0`；**Pass 0 与 4K 母片 100% 零妥协**。
  * **`.serious`**：主降耗杠杆为 ① 进一步整数分频（20/15/12 Hz）；② 切 `kFC_SeriousThermal1Tap = true`（1-Tap 解锐）；③ 屏幕与 HUD 柔和压暗至 `0.75`。辅助降 NAND 发热：调用 M3 `setPrioritizeEncodingSpeed(true)`，不支持则回退 `setTargetBitRateScale(0.75)`（同步缩放 `DataRateLimits`）。待机态预览降频并将深睡阈值由 `45 s` 缩短至 `15 s`。
  * **`.critical`**：录制中立即触发 M3 `stopRecording(reason: .thermalCritical)` 完整封包；待机态**禁用录制按钮**并弹窗提示降温。
  * **15 秒降温滞回**：高温向低温恢复需持续满 15 秒才解除降载，防临界温度反复横跳。

---

### Step 5（Day 23）：三脚架暗场、防锁屏托管与双解耦硬件控制（`ADR-M4-05`、`ADR-M4-08`）

#### 1. 新建/修改文件清单

* **新建** `ios/Camera/TripodCinemaDimController.swift`
* **新建** `ios/Camera/IdleTimerCoordinator.swift`
* **新建** `ios/Camera/HardwareControlCoordinator.swift`
* **更新** `ios/Camera/CameraSessionManager.swift`

#### 2. 核心方案锁死

* **1. `IdleTimerCoordinator`（防 30 s 系统自动锁屏杀录）**：
  * `@MainActor` 单一托管 `UIApplication.shared.isIdleTimerDisabled`：活跃取景/录制置 `true`，深睡或切后台立即恢复 `false`。

* **2. 三脚架暗场与“拿起即醒”**：
  * **触发条件**：`.recording` 态 + 30 s 无触控 + `MotionTelemetryService`（4 Hz 去零偏 `rotationRate`）连续 30 s 满足 $\|\boldsymbol{\omega}\| < 0.03\text{ rad/s}$。
  * **执行动作**：向 `PreviewPowerPolicyResolver` 申请暗场分频（15/12 Hz）、`tripodDim = 0.30`、`tripodHud = 0.25`、`tripodEdrCap = 1.0`。
  * **三种唤醒方式**（唤醒亮屏斜坡统一 **0.25 s**）：
    1. **触屏首触唤醒**：全屏透明拦截层吞掉首次点击，仅唤醒取景，绝不误停录制；
    2. **拿起即醒**：4 Hz `rotationRate` **连续 2 次采样（约 0.5 s）** 满足 $\|\boldsymbol{\omega}\| > 0.15\text{ rad/s}$，自动平滑唤醒；
    3. **物理按键首按防误停（终审裁决）**：默认“首按仅唤醒、再按才停录”（设置项预留直停开关），首按唤醒时同步触发 `.light` 触觉反馈 + 1.5 s 顶部轻提示“已唤醒取景，再次按下停止录制”，并附带 **250 ms 防连击窗**。

* **3. 双 API 彻底解耦的硬件控制（`ADR-M4-05`）**：
  * **`ShutterHardwareEventBridge`（iOS 17.2+）**：挂载于取景容器 `UIView` 的 `AVCaptureEventInteraction`，统一承接 Camera Control 全按与音量键快门。仅响应 `event.phase == .ended`（忽略 `.began`/`.cancelled`）+ `300 ms` 防抖，并在遥测中单独记录 `hardwareButtonToTriggerLatency`。**进入设置页/LUT 导入页/回放页等非取景态时必须置 `interaction.isEnabled = false`**，释放音量键。
  * **`CameraControlSliderBridge`（iOS 18.0+）**：检查 `captureSession.supportsControls`，配对调用 `setControlsDelegate(_:queue:)` 并在 `beginConfiguration/commitConfiguration` 内经 `canAddControl` 注册自定义 `AVCaptureSlider`（`-2.0 ... +2.0 EV`，步进 `1/3 EV`），直接驱动 `ExposureAEController.userExposureBiasEV`；开录置 `isEnabled = false`，停录恢复。同时透出 `isSystemControlsOverlayActive` 供 M5 SwiftUI 避让系统浮层。

---

### Step 6（Day 24）：纯逻辑单测与 Build B 终局集中验收

#### 1. 新建文件清单

* **新建** `ios/Tests/CameraControlTests/CameraControlTests.swift`（覆盖线性域 EV 单调性、$EV_{100}$ + ND 补偿、白平衡清洗、`PreviewPowerPolicyResolver` 交叉仲裁与 `controlEpoch` 并发单测）

#### 2. 真机验证包 Build B（Day 24 · 第 2 次云打包装机）集中验收矩阵

在 `#if DEBUG` 下启用 `M4DebugOverrides`（将 30 s 暗场与 15 s 热控滞回压缩为 **3 s**，支持手动注入 `.fair/.serious/.critical`），一次装机跑完以下全部验收项：

| 验证场景 | 执行动作 | 硬性通过标准 |
| :--- | :--- | :--- |
| **四态热控 + 仲裁交叉** | 4K60 录制中依次注入 `.fair` $\rightarrow$ 进入三脚架暗场 $\rightarrow$ 注入 `.serious` $\rightarrow$ 唤醒暗场 $\rightarrow$ 恢复 `.nominal` $\rightarrow$ 注入 `.critical`。 | 整数分频零 Drawable 阻塞、0 黑闪；唤醒暗场仍处于 `.serious` 时平滑停在 `0.75`（仲裁生效）；`.critical` < 400 ms 完整封包且 CSV 强刷无丢尾；待机 `.critical` 禁录。 |
| **三脚架暗场全交互** | 30 s（Debug 3 s）静止入暗场，分别测：① 触屏首触；② 拿起机身（连续 2 次 > 0.15 rad/s）；③ 物理键首按（验证触觉 + Toast + 250 ms 防连击）。 | 0.25 s 干脆亮屏，HUD 同步压暗/恢复，自动锁屏不杀录，0 误停录。 |
| **Camera Control 协同** | 物理键与屏幕键交替启停 20 次；滑动自定义 EV 滑块；开录验证滑块锁死；切至非取景弹窗页按音量键。 | 状态 100% 同步；录中滑块锁死；弹窗页音量键正常调节系统音量不误开录。 |

---

## 四、 M4 结项硬性门禁核对单（Exit Gates Checklist）

进入 M5（SwiftUI 取景操控、LUT/配方管理与 V1.0 发布回归）前，以下门禁必须全部勾绿：

* [ ] **门禁 1（线性域单调 AE 与防频闪）**：Pass 0A 1 KiB 值拷贝无回绕；线性域单调夜景公式零拉风箱（含夜景红蓝霓虹灯核验）；`syncTime` + 300 ms 熔断生效；50 Hz（24/30 fps `1/50 s`、60 fps `1/100 s`）与 60 Hz 抗频闪正常；ISO 触底连续缩短快门 + ND 提示。
* [ ] **门禁 2（双照度门控、WB 防绿与 M1 冻结）**：`core/color/` 零改动且确认 `ambient_cct_kelvin` 单点消费；$EV_{100}$ 计入 ND 补偿且自动限频 $\le 4\text{ Hz}$（手动 bypass）；白平衡异常回退 `lastValidGains` $\rightarrow$ 5500 K 标定增益（禁用 `(1,1,1)`）；`controlEpoch` 无阻塞锁参。
* [ ] **门禁 3（防抖与呼吸零冲突）**：`lensPosition` 主路径零 EIS 互斥，定焦镜头短路锁死 `1.0`；`activeVideoStabilizationMode` 回读绿灯；暗角中心死锁 `(0.5, 0.5)`。
* [ ] **门禁 4（四态热控、整数分频与仲裁器）**：录中关停 `kFC_EnableHistogram`；整数分频 0 阻塞 0 黑闪；`PreviewPowerPolicyResolver` 仲裁无冲突；待机热保护、15 s 滞回与 `.critical` 封包全绿；`isIdleTimerDisabled` 托管、去零偏 `rotationRate` 拿起自醒、0.25 s 唤醒与物理首按反馈全通。
* [ ] **门禁 5（硬件解耦与无 Mac 遥测）**：17.2+ `AVCaptureEventInteraction`（弹窗页禁用）与 18.0+ 自定义 EV `AVCaptureSlider`（透出系统浮层避让态）解耦工作；`M4TelemetryRecorder` 5 s 定时/异常强刷 CSV 导出正常。

---

## 五、 红蓝对抗终审决议闭环档案（ADR-M4-01 $\sim$ ADR-M4-09 · 100% CLOSED）

| 决议编号 | 评审议题与底层暗坑 | 终局裁决状态 | 锁定执行方案摘要 |
| :--- | :--- | :--- | :--- |
| **`ADR-M4-01`** | 非线性域 AE 误差、夜景极限环振荡、ISP 延迟与 50 Hz 频闪 | **CLOSED** | 256 元 `binToLinearLUT` 转线性域；EV 误差域单调下界保护公式（$L_{p50,\text{floor}}=0.045$）；`syncTime` + 300 ms 熔断；50 Hz 默认 `1/50 s`（24/30 fps）与 `1/100 s`（60 fps），ISO 触底连续缩短 + ND 提示。 |
| **`ADR-M4-02`** | 30 fps 下 24 Hz (`0.040s`) 堵死 Drawable 池与 `CAFrameRateRange` 误用 | **CLOSED** | 彻底废除跨频 24 Hz 与 `CAFrameRateRange`，锁死采集帧率整数分频（30/20/15/12 Hz + `0.030/0.046/0.062/0.078s`），跳过帧走 `REC_NoPreviewWrite`。 |
| **`ADR-M4-03`** | 内参矩阵与 `.standard` EIS 互斥及定焦镜头 `lensPosition` 锚点陷阱 | **CLOSED** | 改用 `device.lensPosition` 按物理镜头分表为主路径（定焦镜头直接短路锁死 `1.0`）；`commitConfiguration` 后强制回读 `activeVideoStabilizationMode`。 |
| **`ADR-M4-04`** | 外置 ND 误杀夕阳、LUT 重烘焙风暴与 WB 回退 `(1,1,1)` 变绿 | **CLOSED** | `EV100` 计入 `ndCompensationStops` 及暖光直通（手动均走 bypass）；自动 CCT 死区 `0.02` + $\le 4\text{ Hz}$ 限频；确认 M1 `ambient_cct_kelvin` 单点消费；WB 异常回退 `lastValidGains` $\rightarrow$ 5500 K 标定增益。 |
| **`ADR-M4-05`** | 系统曝光滑块在 `.custom` 失效、EventInteraction 强绑 iOS 18 及弹窗音量劫持 | **CLOSED** | 17.2+ `AVCaptureEventInteraction`（`.ended` + 300 ms 防抖，非取景态禁用）与 18.0+ 自定义 EV `AVCaptureSlider` 解耦；透出 `isSystemControlsOverlayActive` 供 M5 避让。 |
| **`ADR-M4-06`** | 录中直方图空转、`.serious` 伪省电与待机过热盲区 | **CLOSED** | 录中切 `kFC_EnableHistogram = false`；`.serious` 主降预览帧率 + 1-Tap + 压暗 `0.75`，码率缩放退居辅助；补齐启动读取、`.critical` 禁录、待机降频与 15 s 深睡。 |
| **`ADR-M4-07`** | 多 `CMMotionManager` 冲突、主线程锁参卡顿与直方图回绕 | **CLOSED** | 全局唯一 `MotionTelemetryService`（25/4/0 Hz）；`OSAllocatedUnfairLock` 无阻塞 `controlEpoch` + 唯一 `sessionQueue` 串行硬件写入；`addCompletedHandler` 内 1 KiB 值拷贝。 |
| **`ADR-M4-08`** | 热控/暗场写冲突、原始陀螺仪温漂、30 s 锁屏杀录与物理首按体验 | **CLOSED** | 新增无状态 `PreviewPowerPolicyResolver` 仲裁器；锁死去零偏 `CMDeviceMotion.rotationRate`；托管 `isIdleTimerDisabled`；HUD 同步压暗；0.25 s 唤醒 + 拿起自醒 + 物理首按 `.light` 触觉/Toast/250 ms 防连击。 |
| **`ADR-M4-09`** | 无 Mac 工作流调试黑盒与崩溃丢最后 30 s 日志 | **CLOSED** | `M4TelemetryRecorder` 每 5 s 及 `.critical`/`willResignActive` 强刷 CSV 供 Windows Python 绘图；`#if DEBUG` 提供 3 s 快进计时与模拟热态注入。 |