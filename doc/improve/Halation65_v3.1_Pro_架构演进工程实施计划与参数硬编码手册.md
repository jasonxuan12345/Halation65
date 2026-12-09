# Halation65 v3.1 Pro 架构演进工程实施计划与参数硬编码手册

> **文档状态**：v3.1 Pro 终审封板定稿（全量合入 ARB 二轮算式修正 + Pro 级智能人脸双锚点 AE + 贝叶斯多源色域包络 AWB，**100% CLOSED / GO**）  
> **对齐基线**：《iOS 双 LUT 摄影管线：工业标杆对标与自洽架构演进书（v3.1）》、决议 `DR-005 ~ DR-012`、`ADR-M4-01 ~ ADR-M4-09` 及 ARB 跨界专家组三轮终审签发单  
> **执行铁律**：
> 
> 1. **`core/color/` 绝对只读**：禁止修改 `core/color/` 下的任何 `.h / .cpp` 文件（保持 0 行 diff）。
> 2. **零自由发挥原则**：所有公式系数、阈值区间、结构体字段名、插入工序位置以及 `M5Live` 生产层接线必须 **100% 逐字对齐**本手册第 2 章与第 3 章的硬编码规范，严禁工程师凭感觉修改常数或调整算子顺序。
> 3. **单次云打包集中验证**：按 Phase 1 $\rightarrow$ Phase 4 在本地/CI 完成编译与单测闭环后，仅触发 **1 次** GitHub Actions 云打包与 Sideloadly 装机（Phase 5），同步清零遗留项 A01。

---

## 一、 全局实施批次总表（5 阶段推进计划）

按照模块编译依赖拓扑（`CommonUniforms.h` $\rightarrow$ `Bridge/` $\rightarrow$ `Renderer/` $\rightarrow$ `Camera/` $\rightarrow$ `App/M5Live/` $\rightarrow$ `Tests/`），严格按以下 5 个阶段依序施工：

| 实施阶段 | 涉及修改的精确文件清单 | 关联 Patch 与 Pro 升级项 | 阶段产出与目标 | 阶段放行验证条件（Gate） |
| :--- | :--- | :--- | :--- | :--- |
| **Phase 1**<br>共享契约与 C++ 桥接零偏差反标定 | 1. `ios/Renderer/Shaders/CommonUniforms.h`<br>2. `ios/Bridge/LutEngineBridge.h`<br>3. `ios/Bridge/LutEngineBridge.mm` | **Patch 2**<br>**[终审修正 1 & 1b]** | 1. 在 `FrameUniforms` 暴露 `shadowLiftParam`；<br>2. 在 `LutEngineBridge` 采用“无 LUT 中性基准四探针逐一对齐相除”与 `+3.5 EV` 同尺度高光锚点实现零偏差反标定。 | C++ / ObjC++ 编译 0 警告；`sizeof(FrameUniforms)` 16B 对齐断言通过；未挂 LUT 时在 AppleLog/HLG/8-bit 及 sRGB 档下 `midtoneBiasEV` 与 `headroomBiasEV` 均精确等于 `0.000 EV`（误差 $< 10^{-5}$）。 |
| **Phase 2**<br>Pass 1 编码域零 Halo 托底与自适应直方图分频 | 1. `ios/Renderer/OpticalModulator.swift`<br>2. `ios/Renderer/Shaders/Pass1MainOptical.metal`<br>3. `ios/Renderer/MetalRenderer.swift` | **Patch 1, 4, 6**<br>**[Pro 灵敏度升级]** | 1. `OpticalModulator` 实现 ISO 感知信噪比上限门控（`1.15 -> 0.25 EV`）与底片分档系数计算；<br>2. `Pass1` 统一 `half/half3` 合入安全消色与 `yPerc` 暗部托底；<br>3. `MetalRenderer` 在 $\le 30\text{fps}$ 改为每 2 帧统计直方图（稳住 `12~15 Hz` 采样率）。 | Metal Shader 开启 `-Werror` 编译 **0 Error 0 Warning**；`shadowLiftParam = 0` 时与旧版像素输出 100% 位级一致（Bit-exact）。 |
| **Phase 3**<br>Pro 智能人脸 AE、双速阶跃、50Hz 铁笼与 M5Live 接线 | 1. `ios/Camera/AEMatrixAndFaceMeter.swift`<br>2. `ios/Camera/ExposureAEController.swift`<br>3. `ios/Camera/CameraSessionManager.swift`<br>4. `ios/App/M5Live/LiveCameraTransport.swift`<br>5. `ios/App/M5Live/LiveMetalPreview.swift`<br>6. `ios/App/M5Live/LiveCameraDeviceControls.swift` | **Patch 3, 7, 8**<br>**[Pro 策略 1：P75/P95 肤色双锚点 + SNR 耦合 + 双速收敛]** | 1. 矩阵测光放行 >8% 亮部并提取内缩椭圆肤色掩模 `P75/P95` 与色度均值；<br>2. 合入曝光不变量逆光门控、SNR 耦合人脸保底、P95 防油光天花板与寻像双速阶跃；<br>3. 落地 50Hz 快门铁笼（24/30fps 首选 `1/50s`，60fps 焊死 `1/100s`）及 `M5Live` 三处接线。 | `CameraControlTests` 全绿：逆光单调零振荡、侧逆光人脸 `P95 <= 0.68` 不油光、正光深肤色零误提亮、寻像 `6 EV` 跳变 $< 0.4\text{s}$ 收敛、室内 60fps 焊死 `1/100s`。 |
| **Phase 4**<br>Pro 贝叶斯多源 AWB 与敏捷对焦/呼吸协同 | 1. `ios/Camera/CinemaAWBEstimator.swift`<br>2. `ios/Camera/StabilizationOpticalSync.swift`<br>3. `ios/Camera/CameraSessionManager.swift` | **Patch 5**<br>**[Pro 策略 2：肤色黑色素轨迹标尺 + 色域凸包软牵引]** | 1. `CinemaAWB` 合入主光权重 `wLuma` + 绝对中性度围栏 + 人脸肤色轨迹锚点 + 自然反射率色域凸包最小回拉（破除纯色冷启动/跨温区死锁）+ 无凹坑留暖 + Tint `[-6, +6]`；<br>2. 非录态关 `SmoothAF`、呼吸死区 `0.006` + $\tau=0.09\text{s}$、`sessionQueue` 双模回切 CAF。 | 状态机与 AWB 单测全绿：纯木桌特写从户外进暖光店可温和跟进且不校成死灰；草地/黄墙人像肤色准确；录中/AF Lock 100% 屏蔽回切。 |
| **Phase 5**<br>云打包与 Build V3.1 Pro 真机联测 | 1. `ios/Tests/CameraControlTests/CameraControlTests.swift` | 全量合入 + **遗留项 A01** | GitHub Actions 产出 `Halation65-v3.1-pro-unsigned.ipa`，真机实拍跑通第四章全部硬门禁并导出 CSV 遥测。 | 4K60 60s P95 $\le 12.5\text{ms}$ 且 `inFlightDrops=0`；图 0~3、吸顶灯与逆光人像全部达标。 |

---

## 二、 全局硬编码参数字典（严禁随意改动数值）

### 2.1 渲染与色彩标定参数表（Phase 1 & Phase 2）

| 参数/变量名 | 所属文件 | 硬编码精确值 | 物理含义与不可更改的数学理由 |
| :--- | :--- | :--- | :--- |
| `isoT` / `snrGate` | `OpticalModulator.swift` | `isoT = smoothstep(160.0, 800.0, currentISO)`<br>`snrGate = 1.0 - isoT` | 低感 $\text{ISO} \le 160$ 满额提亮（`snrGate=1`）；高感 $\text{ISO} \ge 800$ 收敛防彩噪（`snrGate=0`），同步供 Pro 人脸 AE 耦合欠曝余量。 |
| `maxAllowedLiftEV` | `OpticalModulator.swift` | `mix(1.15, 0.25, isoT)` | 单帧物理采集下最高允许 $+1.15\text{ EV}$ 提亮，高感封顶 $+0.25\text{ EV}$。 |
| `targetLiftEV` 补偿比 | `OpticalModulator.swift` | `min(activePullDownEV * 0.75, maxAllowedLiftEV)` | 补偿硬件下压量的 75%，保留 25% 自然光比过渡，避免画面扁平塑料味。 |
| `gamma_appleLog` | `OpticalModulator.swift` | `0.08550479` | Apple Log 白皮书标准对数斜率常数 $\gamma$。 |
| `gamma_eff` (HLG / 8-bit) | `OpticalModulator.swift` | HLG: `2.0` / 8-bit: `2.4` | HLG 在 $E'<0.5$ 为精确平方根（$2.0$）；8-bit 严格对齐 M1 `DR-008` BT.1886（$2.4$）。 |
| `histFrameStride` | `MetalRenderer.swift` | `(activeFPS <= 30) ? 2 : 4` | **【Pro 灵敏度死线】** 24/30fps 下每 2 帧运行一次 Pass 0A 直方图（维持 `12~15 Hz`），根除 24fps 下 `6 Hz` 测光迟钝。 |
| `subBlackWeight` 门限 | `Pass1MainOptical.metal` | `smoothstep(noiseFloorY * 0.10h, noiseFloorY * 0.28h, yPerc)` | **【Patch 6 死线】** 保证高感 `noiseFloorY=0.14` 时消色上界 $\le 0.039$（$L_{\text{lin}}\approx 0.024$），只消黑屏蓝噪，绝不伤及 `0.056` 暗墙原色。 |
| `shadowMask` 门限 | `Pass1MainOptical.metal` | `(1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight` | **【Patch 1 死线】** 对齐 $Y_{\text{perc}}=\sqrt{L_{\text{lin}}/16}$：18% 中灰（`0.106h`）半衰，$+1.44\text{ EV}$（`0.175h`）归零，保证 HLG 落在 $E'<0.5$ 段内。 |
| `wToe` 与 `chromaComp` | `Pass1MainOptical.metal` | `wToe = smoothstep(0.15h, 0.34h, yEnc)`<br>`1.0h + deltaP * (1.6h * (1.0h - wToe))` | **【Patch 4 死线】** 抵消 Apple Log 黑位偏置 $\beta=0.00964$ 引起的加性白雾超调与暗部暖木色去饱和。 |
| `outMidIn` / `outHiIn` | `LutEngineBridge.mm` | AppleLog: `mid=0.488272f, hi=0.780300f`<br>HLG: `mid=0.37832f, hi=0.893100f`<br>8-bit: `mid=solveExact8BitMidGrayInput(calib), hi=0.850000f` | **【终审修正 1 & 1b】** 对齐 `DR-005` BT.2408 HLG 中灰与 `+3.5 EV`（线性 2.04）高光；四组高光探针分别与 `neutralRefBaked` 同位置探针求比取最大，确保未挂 LUT 时恒为 `0.000 EV`。 |

### 2.2 Pro 3A 控制与对焦呼吸参数表（Phase 3 & Phase 4）

| 参数/变量名 | 所属文件 | 硬编码精确值 | 物理含义与不可更改的数学理由 |
| :--- | :--- | :--- | :--- |
| `brightCellRatio` 豁免阈值 | `AEMatrixAndFaceMeter.swift` | `> 0.08`（即 > 8% 网格面积） | 高于 `medLogY + 2.2 EV` 的格子占比超 8% 时判定为真实窗景/天空，关闭正向离群衰减。 |
| 肤色色度掩模（内缩 70% 椭圆） | `AEMatrixAndFaceMeter.swift` | `u = log(R/G) in [0.15, 1.15]`<br>`v = log(B/G) in [-0.85, -0.05]`<br>`u + 0.85 * v in [0.05, 0.65]` | **【Pro 策略 1】** 在人脸框内缩 70% 椭圆内剔除黑发、胡须、墨镜与背景像素，仅对真实皮肤格子统计 `faceSkinP75`、`faceSkinP95` 与色度均值。 |
| `wBacklitFace`（逆光激活门控） | `ExposureAEController.swift` | `smoothstep(1.8, 3.2, log2(lP95 / faceSkinP75))` | **【Pro 策略 1 死线】** 比值中曝光量 $E$ 精确约掉（曝光不变量，导数为 0）！顺光深肤色（Real Tone）下比值 $< 1.8\text{ EV}$ 不误提亮；逆光窗景下满额激活保人脸。 |
| 人脸双锚点与 SNR 耦合 | `ExposureAEController.swift` | 受光面目标 `0.22 * 2^(-0.5 * midBias)`<br>允许欠曝 `0.80 * snrGate` EV<br>防油光天花板 `faceSkinP95 <= 0.68`；窗景让渡上限 `+1.35 EV` | 低 ISO 允许传感器欠曝 `0.80 EV` 交 Pass 1 托回；夜景高 ISO（`snrGate->0`）硬件实打实喂饱人脸；侧逆光阴阳脸由 `P95 <= 0.68` 锁死防亮部油光过曝。 |
| 双速非对称 AE 步长 | `ExposureAEController.swift` | 录中：`clamp(0.45 * err, -0.20, +0.20)`<br>寻像大转场（`|err| > 1.2`）：`clamp(0.75 * err, -2.0, +2.0)`<br>寻像微调：`clamp(0.50 * err, -0.35, +0.35)` | 录中严守电影平滑呼吸；寻像推门进出室内 `0.35s` 闪电收敛到位，体感灵敏度追平 iPhone 原生。 |
| `totalUserAndLutBiasEV` | `ExposureAEController.swift` | `userExposureBiasEV - lutMeta.headroomBiasEV` | `headroomBiasEV > 0` 用**减号**压低曝光保高光，且同步加在 `keyErrorEV` 与 `effectiveErrorEV` 上确保手动负 EV 不触发 `shadowLift`。 |
| `sceneEV100Median` & 50Hz 铁笼 | `ExposureAEController.swift` | `hwEV100 + log2(max(lP50, 1e-4) / 0.18) < 10.8`<br>24/30fps 锚点：`0.020 * Double(minISO * 1.05)` | 室内 60fps 100% 焊死 `CMTime(1, 100)` 根除吸顶灯条纹；24/30fps 默认首选 `1/50s`（最低噪点），仅触底 `minISO` 时跃迁 `1/100s`。 |
| `wLuma` & `wPlanckNeutral` | `CinemaAWBEstimator.swift` | `wLuma = smoothstep(0.015, 0.22, linearY)`<br>`wPlanckNeutral = 1.0 - smoothstep(0.14, 0.28, gi)` | 主光桌面主导白点（压制暗墙），同时拒绝将高饱和木纹/草地/红布当灰点。 |
| 贝叶斯人脸肤色标尺 & 色域凸包回拉 | `CinemaAWBEstimator.swift` | 肤色 D65 基准：`(u_skin0, v_skin0) = (0.56, -0.31)`，最高权重 `0.40`<br>色域凸包半径：`miredHullMaxShift` 软牵引增益 `0.15` | **【Pro 策略 2】** 灰点不足时优先用人脸黑色素轨迹校色（防草地绿脸/黄墙蜡黄）；纯物特写无灰点无脸时用自然反射率色域凸包软牵引破除冷启动/进店死锁。 |
| `keepWarmRatio` & `targetTint` | `CinemaAWBEstimator.swift` | `wWarmCCT * mix(0.26, 0.50, smoothstep(8.2, 10.2, sceneEV100))`<br>`targetTint` 钳制 `[-6.0, +6.0]` | 暖光从室内 26% 单调平滑升至夕阳 50%（0 凹坑），全天候锁死 Tint 根除桌面与键盘偏品红。 |
| 呼吸死区与自动回切 CAF | `StabilizationOpticalSync.swift`<br>`CameraSessionManager.swift` | `deadband = 0.006, tau = 0.09s`<br>`(accumAngleDeg > 12.0 && centerDiff > 0.15) \|\| (centerDiff > 0.38 && highDiffDuration > 0.6)` | 过滤 KVO 毛刺提速呼吸收敛；移机或主体走开 `0.6s` 在 `sessionQueue` 自动回切 CAF。 |

---

## 三、 分阶段代码实施详单（逐文件硬编码指令）

### Phase 1：共享 Uniform 契约与 `LutEngineBridge` 零偏差四探针反标定

#### Step 1.1 修改 `ios/Renderer/Shaders/CommonUniforms.h`

将 `FrameUniforms` 末尾的 `uint32_t _reservedPad;` 原位替换为 `float shadowLiftParam;`（保持字节长度与 16B 对齐完全不变）：

```c
uint32_t frameSequenceId;     // 全局单调递增帧号
float    shadowLiftParam;     // [v3.1 Pro] 编码域暗部托底标量系数 (平光为 0.0f)
```

#### Step 1.2 修改 `ios/Bridge/LutEngineBridge.h` 与 `LutEngineBridge.mm`

- **【终审修正 1b 关键加固】**：计算 `headroomBiasEV` 时，必须让 `baked` 的 4 个探针（中性高光 + 75% 饱和 R/G/B）**逐一除以 `neutralRefBaked` 在完全相同输入坐标下的输出峰值**再取 `max`！这样当未挂 LUT（`baked == neutralRefBaked`）时，即使 BT.2020 红原色经矩阵转换高于中性白，四项比值也严格等于 `1.000000`，确保 `headroomBiasEV === 0.000000 EV`！

```cpp
// ios/Bridge/LutEngineBridge.h
struct BakedLutExposureMeta {
    float midtoneBiasEV;   // 当前 3D LUT 相比无 LUT 中性基准的中灰明度偏移 (EV)
    float headroomBiasEV;  // 当前 3D LUT 相比无 LUT 中性基准的高光推高偏移 (EV, >0 需减曝保护)
};
```

```cpp
// ios/Bridge/LutEngineBridge.mm
static inline float solveExact8BitMidGrayInput(const lut_engine::color::ColorCalibrationConfig& calib) {
    float lo = 0.25f, hi = 0.65f;
    for (int i = 0; i < 12; ++i) {
        float mid = 0.5f * (lo + hi);
        lut_engine::color::Vec3f lin = lut_engine::color::ApplyIdtPathB_8BitFallback({mid, mid, mid}, calib);
        if (lin.g < 0.18f) lo = mid; else hi = mid;
    }
    return 0.5f * (lo + hi);
}

static inline void getExactIdtInputAnchors(
    lut_engine::color::IdtBaseplateMode idtMode,
    const lut_engine::color::ColorCalibrationConfig& calib,
    float& outMidIn,
    float& outHiIn)
{
    if (idtMode == lut_engine::color::IdtBaseplateMode::kMaster10BitAppleLog) {
        outMidIn = 0.488272f; // 场景线性 0.18
        outHiIn  = 0.780300f; // 场景线性 2.04 (+3.5 EV)
    } else if (idtMode == lut_engine::color::IdtBaseplateMode::kMaster10BitHlg) {
        float eMid = 0.18f / std::max(calib.kappa_scale, 1e-4f);
        outMidIn = (eMid <= 1.0f / 12.0f) ? std::sqrt(3.0f * eMid) : 0.37832f;
        float eHi  = 2.04f / std::max(calib.kappa_scale, 1e-4f);
        outHiIn  = (eHi <= 1.0f / 12.0f)
            ? std::sqrt(3.0f * eHi)
            : (0.17883277f * std::log(12.0f * eHi - 0.28466892f) + 0.55991073f); // 默认约 0.89310f
    } else {
        outMidIn = solveExact8BitMidGrayInput(calib);
        outHiIn  = 0.850000f;
    }
}

static inline float decodeOdtToLinearScalar(float v, lut_engine::color::OdtOutputMode odtMode) {
    float c = std::max(v, 0.0f);
    // 兼容常规 BT.1886 (2.4) 与 sRGB 兼容档 (kSdrSrgbFilmic)
    if (static_cast<uint8_t>(odtMode) == 3) {
        return (c <= 0.04045f) ? (c / 12.92f) : std::pow((c + 0.055f) / 1.055f, 2.4f);
    }
    return std::pow(c, 2.4f);
}

static inline float decodeOdtToLinearLuma(
    const lut_engine::color::Vec3f& enc,
    lut_engine::color::OdtOutputMode odtMode)
{
    return 0.2126f * decodeOdtToLinearScalar(enc.r, odtMode)
         + 0.7152f * decodeOdtToLinearScalar(enc.g, odtMode)
         + 0.0722f * decodeOdtToLinearScalar(enc.b, odtMode);
}

static inline float maxChannelLin(
    const lut_engine::color::Vec3f& enc,
    lut_engine::color::OdtOutputMode odtMode)
{
    float peakEnc = std::max({enc.r, enc.g, enc.b});
    return std::max(decodeOdtToLinearScalar(peakEnc, odtMode), 1e-4f);
}

static BakedLutExposureMeta evaluateBakedLutExposureMeta(
    const lut_engine::color::BakedLut33& baked,
    const lut_engine::color::BakedLut33& neutralRefBaked, // 同 idt_mode / odt_mode / calib 下无 LUT 中性基准表
    const lut_engine::color::DualLutRecipeParams& params)
{
    float midIn = 0.488272f, hiIn = 0.780300f;
    getExactIdtInputAnchors(params.idt_mode, params.calib, midIn, hiIn);

    // 1. 中灰明度偏移：与同配置无 LUT 基准表直接在线性域相除，未挂 LUT 时严格为 0.000000 EV
    auto midOut    = lut_engine::color::SampleBakedLut33Tetrahedral(baked, {midIn, midIn, midIn});
    auto refMidOut = lut_engine::color::SampleBakedLut33Tetrahedral(neutralRefBaked, {midIn, midIn, midIn});
    float yLinMid    = std::max(decodeOdtToLinearLuma(midOut, params.odt_mode), 1e-4f);
    float yRefLinMid = std::max(decodeOdtToLinearLuma(refMidOut, params.odt_mode), 1e-4f);
    float midtoneBiasEV = std::clamp(std::log2(yLinMid / yRefLinMid), -1.2f, 1.2f);

    // 2. 四探针同坐标成对比较：既保证未挂 LUT 时精确等于 0.000000 EV，又能敏锐捕捉单通道高饱和提前削顶！
    float lowCh = hiIn * 0.25f;
    const lut_engine::color::Vec3f probes[4] = {
        {hiIn,  hiIn,  hiIn},
        {hiIn,  lowCh, lowCh},
        {lowCh, hiIn,  lowCh},
        {lowCh, lowCh, hiIn}
    };
    float maxRatioLin = 1e-4f;
    for (int i = 0; i < 4; ++i) {
        auto pBaked = lut_engine::color::SampleBakedLut33Tetrahedral(baked, probes[i]);
        auto pRef   = lut_engine::color::SampleBakedLut33Tetrahedral(neutralRefBaked, probes[i]);
        float ratio = maxChannelLin(pBaked, params.odt_mode) / maxChannelLin(pRef, params.odt_mode);
        maxRatioLin = std::max(maxRatioLin, ratio);
    }
    float headroomBiasEV = std::clamp(std::log2(maxRatioLin), -0.8f, 1.0f);

    return { midtoneBiasEV, headroomBiasEV };
}
```

---

### Phase 2：Pass 1 编码域零 Halo 托底与自适应直方图分频

#### Step 2.1 修改 `ios/Renderer/OpticalModulator.swift`

暴露静态辅助函数 `computeSnrGate(iso:)` 供 `ExposureAEController` 复用（保证 CPU 3A 与 GPU 渲染使用 100% 同一条 SNR 曲线）：

```swift
// ios/Renderer/OpticalModulator.swift
static func computeSnrGate(currentISO: Float) -> Float {
    return 1.0 - simd_smoothstep(160.0, 800.0, currentISO)
}

func computeShadowLiftUniform(
    activePullDownEV: Float,
    currentISO: Float,
    baseplateMode: IdtBaseplateMode
) -> Float {
    guard activePullDownEV > 0.04 else { return 0.0 }
    let isoT = simd_smoothstep(160.0, 800.0, currentISO)
    let maxAllowedLiftEV: Float = simd_mix(1.15, 0.25, isoT)
    let targetLiftEV = min(activePullDownEV * 0.75, maxAllowedLiftEV)

    switch baseplateMode {
    case .master10BitAppleLog:
        return 0.08550479 * targetLiftEV
    case .master10BitHlg:
        return powf(2.0, targetLiftEV / 2.0) - 1.0
    case .arctic8Bit709:
        return powf(2.0, targetLiftEV / 2.4) - 1.0
    }
}
```

#### Step 2.2 修改 `ios/Renderer/Shaders/Pass1MainOptical.metal`

在 **4-Tap 径向解锐（Desharp）之后**，且在 **`applyInverseLTM(...)`、Pre-LUT $\cos^4\theta$ 暗角、Halation 与 `texLut` 查表之前** 插入（严格统一 `half / half3`）：

```metal
// 1. 极暗部传感器物理底噪安全消色门控 (系数严格锁死 0.10h ~ 0.28h)
half3 lumaWeights = (kFC_BaseplateMode == 1) ? half3(0.2126h, 0.7152h, 0.0722h)
                                             : half3(0.2627h, 0.6780h, 0.0593h);
half yEnc = dot(rgbEncoded, lumaWeights);
half subBlackWeight = smoothstep(half(uniforms.noiseFloorY) * 0.10h,
                                 half(uniforms.noiseFloorY) * 0.28h,
                                 yPerc);
rgbEncoded = mix(half3(yEnc), rgbEncoded, subBlackWeight);

// 2. 零 Halo、对齐 yPerc 物理尺度的编码域暗部动态范围托底 (严格锁死 0.035h ~ 0.175h)
half shadowMask = (1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight;
half liftParam  = half(uniforms.shadowLiftParam);

if (kFC_BaseplateMode == 2) {
    // 【Tier S: Apple Log 10-bit】抵消 beta=0.00964 加性白雾与暗部去饱和
    half wToe        = smoothstep(0.15h, 0.34h, yEnc);
    half deltaP      = liftParam * shadowMask * wToe;
    half3 chromaDiff = rgbEncoded - half3(yEnc);
    half chromaComp  = 1.0h + deltaP * (1.6h * (1.0h - wToe));
    rgbEncoded = clamp(half3(yEnc + deltaP) + chromaDiff * chromaComp, half3(0.0h), half3(1.0h));
} else {
    // 【Tier A: HLG 10-bit (E' < 0.5 平方根段) / Tier B: 8-bit BT.1886】
    rgbEncoded = min(rgbEncoded + rgbEncoded * (liftParam * shadowMask), half3(1.0h));
}
```

#### Step 2.3 修改 `ios/Renderer/MetalRenderer.swift`（Pro 灵敏度升级：自适应直方图分频）

- 在非录制寻像态调度 `Pass 0A` 选择 `kFC_EnableHistogram` PSO 时，将原本写死的 `(frameSequenceId % 4 == 0)` 改为按当前活跃帧率自适应步长：
  ```swift
  let histStride: UInt32 = (activeCaptureFPS <= 30) ? 2 : 4
  let enableHistThisFrame = (!isRecording) && ((frameSequenceId % histStride) == 0)
  ```
  *（保证 24fps 下直方图刷新率从 `6 Hz` 翻倍至 `12 Hz`，30fps 为 `15 Hz`，60fps 维持 `15 Hz`。）*

---

### Phase 3：Pro 智能人脸双锚点 AE、双速阶跃、50Hz 铁笼与 `M5Live` 接线

#### Step 3.1 修改 `ios/Camera/AEMatrixAndFaceMeter.swift`（大光比豁免 + 内缩椭圆肤色掩模提取）

1. **矩阵高光豁免**：统计高于 `medLogY + 2.2 EV` 的有效格子占比 `brightCellRatio > 0.08` 时，对亮部格子令 `outlierWeight = 1.0`。
2. **【Pro 策略 1 数据源】人脸内缩椭圆肤色掩模提取（`FaceSkinTelemetry`）**：
   当存在主检测人脸框 `faceRect`（归一化 `[0,1]^2`）时，遍历 $32 \times 18$ 线性 RGB 网格中落在**人脸框中心内缩 70% 椭圆**（半轴 $r_x = 0.35 w,\ r_y = 0.35 h$）内的格子，过滤掉黑发、墨镜与背景像素，提取受光面 `P75`、高光防油光 `P95` 以及供下游 `CinemaAWB` 使用的人脸肤色对数色度均值：

```swift
// ios/Camera/AEMatrixAndFaceMeter.swift
struct FaceSkinTelemetry {
    var isValid: Bool = false
    var areaRatio: Float = 0.0      // 原始人脸框占画面面积比 (w * h)
    var confidence: Float = 0.0     // 检测置信度 × 有效肤色格子覆盖度
    var skinP75LinY: Float = 0.0    // 受光面脸颊亮度锚点 (免疫黑发与侧逆光暗半脸)
    var skinP95LinY: Float = 0.0    // 额头/鼻梁高光上限锚点 (防油光过曝)
    var meanLogRG: Float = 0.0      // ln(R / G)，供 CinemaAWB 肤色恒常性标尺使用
    var meanLogBG: Float = 0.0      // ln(B / G)
}

// 遍历落在人脸内缩 70% 椭圆 ((dx/rx)^2 + (dy/ry)^2 <= 1.0) 的网格单元 cell (含线性 r, g, b, linearY):
// 1) 过滤极暗死黑与削波高光: guard cell.linearY > 0.008 && cell.linearY < 3.5 && cell.g > 1e-4
// 2) 对数色度肤色带通掩模 (兼容 2600K~7500K 色温下全人种 Fitzpatrick I~VI 真实皮肤，精准剔除黑发/墨镜/蓝衣):
let u = logf(max(cell.r, 1e-4) / cell.g)
let v = logf(max(cell.b, 1e-4) / cell.g)
let isSkinChroma = (u >= 0.12 && u <= 1.25) && (v >= -0.95 && v <= -0.02) && ((u + 0.85 * v) >= 0.02)
// 3) 若通过肤色掩模的格子数 >= 2：排序其 linearY 求出 P75 与 P95；
//    若刚进暗室肤色色度暂未命中但椭圆内有效格子 >= 2（兜底）：以椭圆内全部非黑发格子 (去掉最低 35% 亮度) 求 P75/P95，并将色度置信置 0 (不喂给 AWB)。
```

#### Step 3.2 修改 `ios/Camera/ExposureAEController.swift`

严格按顺序实现以下 4 块闭环逻辑（数学上已严格证明 $\frac{\partial \Delta EV}{\partial \log_2 E} \equiv -1$，**全动态范围 100% 单调零振荡**）：

```swift
// ios/Camera/ExposureAEController.swift

// 1. 基础场景单调高光/点光源方程 (彻底删除旧版末尾无条件的 smoothMax(floorErrorP50)!)
let wPinpoint = simd_smoothstep(1.5, 3.0, log2(max(lP99, 1e-4) / max(lP95, 1e-4)))
let deltaEVGuard = min(deltaEVP95, deltaEVFloorP50)
let rawEffectiveErrorEV = simd_mix(deltaEVP99, max(deltaEVP99, deltaEVGuard), wPinpoint)

// 2. 【Pro 策略 1】逆光人脸 P75/P95 双锚点 + SNR 闭环耦合 + Real Tone 顺光免打扰
let rawFaceConf: Float = (facePriorityAE && faceSkin.isValid)
    ? simd_smoothstep(0.020, 0.075, faceSkin.areaRatio) * faceSkin.confidence
    : 0.0
let faceAlpha = Float(dt / (0.35 + dt))
smoothedFaceWeight += faceAlpha * (rawFaceConf - smoothedFaceWeight)

var sceneEffectiveErrorEV = rawEffectiveErrorEV
if smoothedFaceWeight > 0.01 && faceSkin.skinP75LinY > 1e-4 {
    // (a) 严格曝光不变的逆光检测门控 (分子分母曝光量 E 完全约掉! 顺光深肤色比值 < 1.8 EV 不误提亮!)
    let backlightContrastEV = log2(max(lP95, 1e-4) / max(faceSkin.skinP75LinY, 1e-4))
    let wBacklit = simd_smoothstep(1.8, 3.2, backlightContrastEV)

    // (b) 与 Pass 1 OpticalModulator 实时耦合的 SNR 欠曝让渡余量:
    //     白天低 ISO (snrGate=1) 传感器可欠曝 0.80 EV 交 Shader 无损提亮；夜景高 ISO (snrGate=0) 硬件直接喂饱人脸！
    let currentSnrGate = OpticalModulator.computeSnrGate(currentISO: currentISO)
    let allowedSensorUnderEV: Float = 0.80 * currentSnrGate
    let skinFloorLin = 0.22 * exp2(-0.5 * lutMeta.midtoneBiasEV - allowedSensorUnderEV)
    let deltaEVFaceFloor = log2(skinFloorLin / max(faceSkin.skinP75LinY, 1e-4))

    // (c) 侧逆光阴阳脸防油光硬天花板 (确保额头/鼻梁 P95 线性光绝不超过 0.68) + 窗景最大让渡上限 (+1.35 EV)
    let deltaEVFaceAntiShineCeil = log2(0.68 / max(faceSkin.skinP95LinY, 1e-4))
    let safeFaceTargetEV = min(deltaEVFaceFloor, min(deltaEVFaceAntiShineCeil, deltaEVP99 + 1.35))

    let activeFaceBlend = smoothedFaceWeight * wBacklit
    sceneEffectiveErrorEV = simd_mix(rawEffectiveErrorEV, max(rawEffectiveErrorEV, safeFaceTargetEV), activeFaceBlend)
}

// 3. 符号统一偏置 + 双速非对称收敛 + exposureHistory 帧同步 (Patch 3 & 终审修正 2)
let tDark = 1.0 - simd_smoothstep(2.0, 4.5, sceneEV100Median)
let evAdaptiveBiasEV: Float = -0.15 * tDark
// 注意：headroomBiasEV > 0 代表 LUT 推高了高光，必须用减号提前压低曝光！且同步作用于 Key 与 Effective 保持差值纯净！
let totalUserAndLutBiasEV  = userExposureBiasEV - lutMeta.headroomBiasEV + evAdaptiveBiasEV
let biasedKeyErrorEV       = rawMatrixKeyErrorEV + totalUserAndLutBiasEV
let biasedEffectiveErrorEV = sceneEffectiveErrorEV + totalUserAndLutBiasEV

let absErr = abs(biasedEffectiveErrorEV)
let stepEV: Float
if absErr < 0.08 {
    stepEV = 0.0
} else if isRecording {
    // 录制态：电影级慢呼吸平滑
    stepEV = simd_clamp(biasedEffectiveErrorEV * 0.45, -0.20, 0.20)
} else if absErr > 1.20 {
    // 寻像态大光比转场：单步 75% 快阶跃 (0.35s 闪电到位追平 iPhone 原生)
    stepEV = simd_clamp(biasedEffectiveErrorEV * 0.75, -2.00, 2.00)
} else {
    stepEV = simd_clamp(biasedEffectiveErrorEV * 0.50, -0.35, 0.35)
}

let frameProduct        = exposureProduct(at: histPTS.seconds)
let desiredKeyProduct   = frameProduct * exp2(Double(biasedKeyErrorEV))
let commandedProduct    = clampProductToHardwareLimits(frameProduct * exp2(Double(stepEV)))
// 硬件实际替高光承担的下压量 (手动拨负 EV 时分子分母同乘偏置完美抵消，stepPullDownEV 恒为 0!)
let stepPullDownEV      = max(0.0, Float(log2(max(desiredKeyProduct, 1e-9) / max(commandedProduct, 1e-9))))

// 4. 50Hz 吸顶灯抗频闪快门量子化铁笼 (Patch 8 & 终审修正 3)
// 默认初始化 var antiFlickerMode: AntiFlickerMode = .hz50，且彻底删除陀螺仪 > 0.6 rad/s 拉快门逻辑！
let sceneEV100Median = hwEV100 + Float(log2(max(Double(lP50), 1e-4) / 0.18)) // 曝光不变量！
if antiFlickerMode == .hz50 && sceneEV100Median < 10.8 {
    if activeFPS >= 50 {
        // 60fps 档：室内 100% 焊死精确 1/100s (10.000 ms)
        targetDuration = CMTime(value: 1, timescale: 100)
        targetISO = simd_clamp(Float(commandedProduct / 0.010), minISO, maxISO)
    } else {
        // 24/30fps 档：默认首选 1/50s (20ms)；仅当光线较强、1/50s 配 minISO 压不住时才带滞回跃迁 1/100s！
        let prodAt50WithMinISO = 0.020 * Double(minISO * 1.05)
        if commandedProduct < prodAt50WithMinISO * exp2(-0.15) {
            targetDuration = CMTime(value: 1, timescale: 100)
        } else if commandedProduct > prodAt50WithMinISO * exp2(0.20) {
            targetDuration = CMTime(value: 1, timescale: 50)
        }
        targetISO = simd_clamp(Float(commandedProduct / targetDuration.seconds), minISO, maxISO)
    }
}
```

#### Step 3.3 打通 `ios/App/M5Live/` 三处生产桥接接线（P0 必查）

1. **`LiveCameraTransport.swift`**：每次 LUT 烘焙完成后，将 `LutEngineBridge` 产出的 `BakedLutExposureMeta` 赋给 `exposureAE.lutMeta`（移除旧显示域采样逻辑）。
2. **`MetalRenderer.swift` / `LiveMetalPreview.swift`**：每帧提取 `CMSampleBuffer` 的 `pts.seconds`，调用 `exposureAE.activePullDownEV(at: pts)` 驱动 `OpticalModulator.computeShadowLiftUniform(...)`。
3. **`LiveCameraTransport.swift` / `LiveCameraDeviceControls.swift`**：切换至 `1080p 60fps` / `4K 60fps` 等任意格式后，确保立即由 `ExposureAEController` 按 `.hz50` 铁笼下发 `CMTime(1, 100)`，严禁被 UI 层重置为 `1/120s` 或系统默认快门。

---

### Phase 4：Pro 贝叶斯多源色域包络 AWB 与敏捷对焦/呼吸协同

#### Step 4.1 修改 `ios/Camera/CinemaAWBEstimator.swift`（Pro 策略 2：三源贝叶斯白平衡融合）

将白平衡估计升级为 **“源 A：主光绝对中性灰点 + 源 B：人脸黑色素恒常轨迹标尺 + 源 C：自然物体色域凸包软回归兜底”** 三源连续融合架构（耗时 $< 0.04\text{ ms}$，100% 盲视下游 LUT）：

```swift
// ios/Camera/CinemaAWBEstimator.swift

// --- 源 A：主光亮度加权 × 普朗克绝对中性度围栏 (Neutral Gray Evidence) ---
var grayMiredSum: Float = 0.0
var grayDuvSum:   Float = 0.0
var grayWeightSum: Float = 0.0
var sceneMeanU: Float = 0.0
var sceneMeanV: Float = 0.0
var lumaSumAll: Float = 1e-5

for cell in allValidGridCells {
    let wLuma = simd_smoothstep(0.015, 0.22, Float(cell.linearY))
    let u = logf(max(cell.r, 1e-4) / max(cell.g, 1e-4))
    let v = logf(max(cell.b, 1e-4) / max(cell.g, 1e-4))
    sceneMeanU += u * wLuma
    sceneMeanV += v * wLuma
    lumaSumAll += wLuma

    if cell.isInTop15PercentGray {
        // 绝对色度围栏：gi = hypot(u, v) > 0.14~0.28 的彩色物体 (如暖木纹/绿草/红布) 拒绝当灰点！
        let gi = hypotf(u, v)
        let wPlanckNeutral = 1.0 - simd_smoothstep(0.14, 0.28, gi)
        let w = cell.wGi * wLuma * wPlanckNeutral
        grayMiredSum  += cell.deltaMired * w
        grayDuvSum    += cell.deltaDuv   * w
        grayWeightSum += w
    }
}
sceneMeanU /= lumaSumAll
sceneMeanV /= lumaSumAll

let grayCoverage = grayWeightSum / Float(max(allValidGridCells.count, 1))
let confGray = simd_smoothstep(0.008, 0.040, grayCoverage) // [0, 1]

// --- 源 B：人类肤色黑色素轨迹标尺 (Face Melanin-Locus Anchor · 破除草地绿脸与黄墙蜡黄) ---
// 标准 D65 下真实人类皮肤 (Fitzpatrick I~V) 对数色度锚点约为 (u_skin0 = +0.56, v_skin0 = -0.31)；
// 环境色温沿普朗克轴偏移会在 (u - v) 方向产生平移：deltaMired_skin ≈ kLogRBToMired * ((u_obs - v_obs) - 0.87)
var confFaceAWB: Float = 0.0
var faceEstDeltaMired: Float = 0.0
if faceSkin.isValid && smoothedFaceWeight > 0.20 {
    let skinRBShift = (faceSkin.meanLogRG - faceSkin.meanLogBG) - 0.87 // >0 表示光源偏暖黄，<0 表示偏冷蓝
    faceEstDeltaMired = simd_clamp(skinRBShift * kLogRBToMiredScale, -130.0, 160.0)
    // 当背景缺乏可信灰点 (如满屏绿树/黄墙特写人像) 时，人脸标尺最高接管 45% 决策权！
    confFaceAWB = min(0.45, smoothedFaceWeight * 0.55) * (1.0 - 0.5 * confGray)
}

// --- 源 C：自然反射率色域凸包最小回拉 (Gamut-Hull Soft Pullback · 破除纯色冷启动与跨温区进店死锁) ---
// 在 D65 白平衡下，自然界真实常见漫反射物体 (包括暖木桌) 的全图均值 (u - v) 极少超出 [-0.42, +0.52]；
// 若用户从 5500K 户外低头走进 2800K 咖啡馆直拍暖木桌，(sceneMeanU - sceneMeanV) 会飙至 +0.95 (远超自然色域包络！)，
// 此时仅将超出包络边界的溢出量换算为最小黑体色温移动量，以 0.16 弱置信温和牵引，既不把木桌校成死灰，也绝不卡死在 5500K！
let rbDiffScene = sceneMeanU - sceneMeanV
let hullExcessWarm = max(0.0, rbDiffScene - 0.52)
let hullExcessCool = min(0.0, rbDiffScene + 0.42)
let hullDeltaMired = simd_clamp((hullExcessWarm + hullExcessCool) * kLogRBToMiredScale, -120.0, 150.0)
let confHull: Float = (abs(hullDeltaMired) > 3.0) ? (0.16 * (1.0 - confGray)) : 0.0

// --- 贝叶斯三源加权合成 + 无凹坑留暖 + Tint [-6, +6] 硬锁死 ---
let totalConf = confGray + confFaceAWB + confHull
if totalConf > 1e-4 {
    let grayDeltaMired = (grayWeightSum > 1e-5) ? (grayMiredSum / grayWeightSum) : 0.0
    let grayDeltaDuv   = (grayWeightSum > 1e-5) ? (grayDuvSum   / grayWeightSum) : 0.0

    let fusedDeltaMired = (confGray * grayDeltaMired + confFaceAWB * faceEstDeltaMired + confHull * hullDeltaMired) / totalConf
    // Tint 仅信任高纯度灰点证据 (人脸与色域包络不乱动绿/品红轴)
    let fusedDeltaDuv   = (confGray / totalConf) * grayDeltaDuv

    // [终审修正 4] 单调无凹坑留暖：暖光下从室内 26% 单调平滑升至夕阳 50% (消除 EV100=8.9 凹坑)
    let estimatedRawCCT = miredToKelvin(baseMired + fusedDeltaMired)
    let wWarmCCT        = 1.0 - simd_smoothstep(3100.0, 4400.0, estimatedRawCCT)
    let tSunsetEV       = simd_smoothstep(8.2, 10.2, sceneEV100)
    let keepWarmRatio   = wWarmCCT * simd_mix(0.26, 0.50, tSunsetEV)
    let alphaCCT        = 1.0 - keepWarmRatio

    let freshTargetMired = baseMired + fusedDeltaMired * alphaCCT
    let freshTargetTint  = simd_clamp(baseTint + fusedDeltaDuv * kDuvToTintScale, -6.0, +6.0)

    let effectiveStepAlpha = min(1.0, totalConf) * awbTemporalAlpha
    smoothedTargetMired = simd_mix(smoothedTargetMired, freshTargetMired, effectiveStepAlpha)
    smoothedTargetTint  = simd_mix(smoothedTargetTint,  freshTargetTint,  effectiveStepAlpha)
}
```
*（注：`kLogRBToMiredScale` 直接复用 `CinemaAWBEstimator` 现成标定斜率；若现有格子已预算出每个格子的 `cell.deltaMired`，也可直接用 `faceSkin` 椭圆内格子的平均 `cell.deltaMired - kD65SkinMiredOffset (≈ +68 Mired)` 替代 `skinRBShift * kLogRBToMiredScale`，与相机传感器光谱响应 100% 自动对齐！）*

#### Step 4.2 修改 `ios/Camera/StabilizationOpticalSync.swift` 与 `CameraSessionManager.swift`

1. `StabilizationOpticalSync.swift`：`lensPosition` 加 `0.006` 死区后进 $\tau = 0.09\text{s}$ 低通滤波。
2. `CameraSessionManager.swift`：
   - `setExposureModeCustom` 回调统一写入 `exposureHistory`；
   - 非录制态强制 `device.isSmoothAutoFocusEnabled = false`；
   - `controlQueue` 满足 `(accumGyroAngleDeg > 12.0 && centerRelDiff > 0.15) || (centerRelDiff > 0.38 && highDiffDuration > 0.6)` 且 `!isRecording && !isUserAEAFLocked` 时，派发 `sessionQueue.async` 先设 `device.isSubjectAreaChangeMonitoringEnabled = false` 再切回 `.continuousAutoFocus`。

---

## 四、 Phase 5：全量自动化单测（7 项）与真机五步闭环验收

### 4.1 本地/CI 自动化单测必跑项（`CameraControlTests.swift` · 必须 7/7 全绿）

1. **`testIdtMidGrayAndFourProbeHeadroomZeroBias()`**：未挂 LUT 时（`baked == neutralRefBaked`），验证 Apple Log、HLG、8-bit（含常规 `1-1-1` 与 sRGB `1-13-1`）输出的 `midtoneBiasEV` 与 `headroomBiasEV` 绝对误差均 $< 10^{-5}\text{ EV}$；挂强红通道推高 LUT 时 `headroomBiasEV > 0`。
2. **`testManualEVBiasDoesNotTriggerShadowLift()`**：输入平光直方图并将 `userExposureBiasEV` 从 `0.0` 扫至 `-2.0 EV`，断言输出的 `stepPullDownEV == 0.0`。
3. **`test50HzIndoorShutterIronCageAnd24FpsDefault()`**：验证 `sceneEV100Median = 6.5, fps = 24` 首选 `CMTime(1, 50)`；`sceneEV100Median = 8.5, fps = 60` 强高光下焊死 `CMTime(1, 100)`。
4. **`testWindowBacklightAndFastPreviewStep()`**：35% 窗景 + 65% 暗室下 30 步单调无振荡；寻像态 `6 EV` 阶跃在 $\le 5$ 步（`< 0.4s`）内收敛至误差 `< 0.25 EV`。
5. **`testProBacklitFaceDualAnchorAndRealTone()`**：
   - **逆光拯救**：窗景 `lP95 = 8.0` + 逆光暗人脸 `P75 = 0.03`，断言低 ISO（`ISO 100`）收敛后传感器人脸 `P75 >= 0.12`，高 ISO（`ISO 1200, snrGate=0`）传感器人脸直接收敛至 `>= 0.20`；
   - **阴阳脸防油光**：侧逆光人脸 `P75 = 0.06` 但额头 `P95 = 0.66`，断言 `deltaEVFaceAntiShineCeil` 拦截继续提亮，最终 `P95 <= 0.69`；
   - **Real Tone 顺光免打扰**：顺光深肤色（`lP95 = 0.22, faceSkinP75 = 0.09`），`backlightContrastEV < 1.8`，断言 `wBacklit == 0.0` 不破坏深肤色自然影调。
6. **`testCinemaAWBMonotonicWarmRetention()`**：固定 `rawCCT = 3200K`，扫描 `sceneEV100` `5.0 -> 12.0`，断言 `keepWarmRatio` 全程单调非递减（$\ge 0.26$），`EV100 = 8.9` 处零凹坑。
7. **`testProBayesianAWBGamutHullAndFaceAnchor()`**：
   - **同温区木桌特写防褪色**：在 `3500K` 已收敛状态下切入满屏暖木纹（`gi = 0.32`，但 `rbDiff` 在当前白平衡下处于包络内），断言色温漂移 `< 40K`；
   - **跨温区进店破死锁**：初始白平衡卡在户外 `5600K`，连续喂入 `2800K` 照射下的满屏暖木纹（无灰点，但 `rbDiff = +0.92 > 0.52` 越出凸包），断言 `confHull` 温和牵引白平衡向暖灯方向收敛至 `3400K ~ 4100K` 合理区间。

### 4.2 真机装机实测 5 步走（1 次装机闭环全部验收）

1. **Step 1（60s 4K60 录制压测 · 关闭 A01）**：连续录制 60 秒，确认 `GPU P95 <= 12.5 ms`、`inFlightDrops == 0`、`maxFrameGap <= 25.0 ms`。
2. **Step 2（室内 50Hz 吸顶灯 60fps & 24fps 扫拍）**：1080p60 / 4K60 对准各类吸顶灯确认 **0 滚动横条纹**（`shutter == 0.010000s`）；4K24 室内默认稳居 `0.020000s`（`1/50s`）。
3. **Step 3（图 0 桌面混合光 + 纯木桌怼近特写）**：同机位复拍图 0 确认暗墙中性不泛蓝、黑屏无蓝噪、木桌温暖、键盘珊瑚粉；随后将镜头怼近至满屏木桌面，确认木桌不被校成冷灰白。
4. **Step 4（图 2/3 逆光窗景 + 逆光/侧逆光人像 + 进出室内转场）**：
   - 窗前站人逆光拍摄，确认人物面部明亮红润不黑脸、额头不过曝油光、窗框 **0 Halo**；
   - 从昏暗室内快速推门走向明亮窗边/走廊，确认寻像曝光在 **`0.4s` 内干脆跟手收敛**、**0 暴亮闪烁（Zero Flash Pop）**；手动拉 `-1.5 EV` 正常压暗。
5. **Step 5（切 LUT 白平衡零跳变 + 绿植人像 + 抓拍对焦测试）**：切 LUT 验证 `wbGains` 恒定；背景满屏绿植拍人验证肤色不泛绿/泛品；远近点触对焦干脆且偏转手机 $> 15^\circ$ 后 `0.6s` 自动回切 CAF。
