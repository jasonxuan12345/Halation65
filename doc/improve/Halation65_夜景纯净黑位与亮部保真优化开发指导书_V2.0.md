# Halation65 夜景纯净黑位与亮部保真优化开发指导书（V2.0 定稿）

> **适用架构**：One-Stream 4K 10-bit 视频流同源预览与多帧截帧拍照管线（`Tier-A: 10-bit HLG` / `Tier-S: 10-bit Apple Log`）  
> **技术路线**：**纯 Metal + Swift 物理自适应方案（0 训练模型 · 0 包体增量 · 0 帧滞后 · 录像 0 呼吸）**  
> **核心红线**：**白天零改动 · 室内暗光不压暗 · 预览/录像/拍照 100% 同源所见即所得 · 不重烤 LUT · 不破坏 Uniform ABI**

---

## 一、设计演进与核心原则

本定稿方案针对夜景“黑天空发灰、暖黄路灯周边天空泛红、亮部易过曝涂抹”三大痛点，彻底摒弃了容易误伤室内暗光的单一 `EV100` 全局压暗，以及容易在摇镜时闪黑/切死黑的暴力梯度黑底减法，确立 **三大正交支柱**：

1. **支柱一（管“黑不黑”）**：**BT.2100 指数平滑回归 `invOOTF` + 极轻单像素保色相软趾部**  
   不依赖全局构图统计、不做黑电平减法、严格单调递增、摇镜零跳变，在完全不碰白天与室内主体的前提下消除 `+2 EV` 以上的数学抬黑与 ISP 残余微灰。
2. **支柱二（管“红不红、亮处色彩准”）**：**确定性双 CAT16 多光源空间白平衡 + 保边引导权重**  
   直接复用 `CinemaAWBEstimator` 已知的“留暖 Mired 偏移量”构造精确逆向中性矩阵 `M_neutral`，结合当前帧亮度与已有金字塔照度场做 0 帧延迟保边空间混合——路灯与室内暖灯区保留真实暖黄氛围，无光源黑夜空独立回归中性纯黑；**录像 0 呼吸、摇镜 0 拖影、拍照手抖 0 彩边撕裂**。
3. **支柱三（管“清不清晰、不误伤室内”）**：**现网三处联动扫雷**  
   严守 `evAdaptiveBiasEV` 上限 `-0.45 EV` 不动（杜绝室内暗光过暗的历史回归）；仅在“低照度 × 高亮暗反差”双特征夜景下松绑 `darkFloorP50`、阻断白天逆光 `shadowLiftParam` 误抬黑天空、收敛 `Halation` 红晕，并为 `Pass3` 微反差加极暗门控。

### 架构红线（严禁触碰）
- **严禁切换 `AVCaptureSession` 到 `.photo` 或 Bayer RAW 模式**（严守 0 黑屏、0 会话重配）。
- **严禁扩大 `evAdaptiveBiasEV` 全局负偏置上限**（保持现网 `-0.45 EV`，确保室内暗光曝光安全）。
- **严禁引入全局帧统计式黑电平硬减法（`c - b_est`）**（杜绝摇镜黑位跳变、死黑切层与光滑暗物误杀）。
- **严禁破坏 Uniform ABI**：
  - `FrameUniforms` 严格保持 `128` 字节（16B 对齐），复用偏移 `124` 的预留槽位 `m6Reserved0`。
  - `S9BurstPass12Uniforms` 严格保持 `192` 字节（16B 对齐），复用偏移 `188` 的 `_pad0`。
- **严禁在 LUT 之后硬切黑电平，严禁修改 `.cube` 或 `LutBaker33`**。

---

## 二、现网代码根因定位（已核实）

| # | 文件与符号锚点 | 现网实现 | 夜景副作用 |
|---|---|---|---|
| **1** | `ios/Renderer/Shaders/S9SignalFrontend.h`<br>`core/color/s9_signal_align.cpp`<br>`decode_tier_a_hlg_to_aligned_linear_bt2020` | `pow(max(Y_s, 1e-6), -1/6) * 1.427546` | 极暗区发散奇点：HLG `0.05` 被放大 `4.65×`（+2.2 EV），`0.02` 放大 `6.31×`（+2.7 EV），`0.005` 达 `10×`（+3.3 EV），将 ISP 底灰暴力放大为亮灰。 |
| **2** | `ios/Camera/CinemaAWBEstimator.swift`<br>`keepWarmRatio` / `warmRetainedMired` | 暖路灯下保留 `26%`（`AWBw` `50%`）暖偏，且 `LiveCameraTransport.swift` 写死 `preserveAmbientWarmth = true` | 全局单白平衡将地面路灯的暖偏无差别强加给无光源的暗天空，叠加抬黑后大面积泛红。 |
| **3** | `ios/Renderer/OpticalModulator.swift`<br>`computeShadowLiftUniform`<br>`S9BurstMergePass3.metal` / `Pass1MainOptical.metal` | 即使 `ISO >= 800`，`highIsoCap` 仍留 `0.25~0.58 EV` 提亮，且 `Pass3` 乘以 `chromaComp = 1 + deltaP * 1.6` | 夜景路灯触发 `pullDownEV` 时，白天逆光逻辑误把黑天空当暗人脸抬亮并放大暗部色偏。 |
| **4** | `ios/Camera/ExposureAEController.swift`<br>`AEInputMode.darkFloorP50` / `s9Error` | 硬托底 `darkFloorP50 = 0.032` | 大片黑天空落入中位数 `p50` 时，AE 强行将天空拉到线性 `0.032`（V-Log `> 0.26`）并推高 ISO，触发苹果 HLG ISP 激进涂抹。 |
| **5** | `ios/Renderer/Shaders/Pass1MainOptical.metal`<br>`ios/Renderer/Shaders/S9BurstMergePass3.metal`<br>`S9MicroContrastAndChromaClean.h` | `halationStrength = 0.30~0.35`，`damp ≈ 1.0` 时往黑天空加 `float3(1.0, 0.28, 0.0)`；微反差在 `log2(Y + 1e-4)` 域无暗部门控 | 路灯高光以满增益直接往黑天空铺橙红晕；黑天空 HLG/MCTF 压缩斑块被微反差放大。 |

---

## 三、支柱一：BT.2100 指数平滑回归 `invOOTF` + 极轻单像素软趾部

### 3.1 BT.2100 指数平滑回归 `invOOTF`（零开关、严格单调、室内零变化）

#### 修改锚点
- `ios/Renderer/Shaders/S9SignalFrontend.h -> decode_tier_a_hlg_to_aligned_linear_bt2020`
- `core/color/s9_signal_align.cpp -> DecodeTierAHlgToAlignedLinearBt2020`
- `ios/Camera/ExposureAEController.swift -> AEInputMode.linearize`（`.hlg` 分支同步更新，保持测光与 Shader 解码同源）

#### 数学公式
在完成 `E = hlg_inverse_oetf(hlgRGB)` 与 `Y_s = max(dot(E, float3(0.2627, 0.6780, 0.0593)), 1e-6)` 后，将固定指数 `-1/6` 替换为随 `Y_s` 平滑过渡的回归指数 $\alpha(Y_s)$：

$$
w_{\text{ootf}} = \operatorname{smoothstep}(0.0,\; 0.015,\; Y_s), \qquad
\alpha(Y_s) = -\frac{1}{6} \cdot w_{\text{ootf}}
$$

$$
\text{invOOTF} = Y_s^{\alpha(Y_s)}, \qquad
\text{sceneLinear} = E \cdot \text{invOOTF} \cdot 1.427546
$$

#### 数学性质与数值证明
1. **严格单调递增（无反相、无折点）**：  
   对输出亮度 $L(y) = 1.427546 \cdot y^{1 + \alpha(y)}$ 求对数导数：
   $$
   \frac{d}{dy}\ln L(y) = \frac{1 + \alpha(y)}{y} + \alpha'(y)\ln y
   $$
   在 $y \in (0, 0.015)$ 内：$1 + \alpha(y) \ge 5/6 > 0$，且 $\alpha'(y) \le 0$、$\ln y < 0 \implies \alpha'(y)\ln y \ge 0$。两项均严格非负，全定义域 $C^1$ 光滑且严格单调递增。
2. **白天与室内主体 100% 零改动**：  
   `Y_s >= 0.015` 对应 `sceneLinear >= 0.043`（中灰下 `2.1` 档以上，覆盖一切白天画面、室内墙面、桌面与阴影人脸），此处 $w_{\text{ootf}} \equiv 1.0 \implies \alpha \equiv -1/6$，**与现网逐比特一致**。
3. **夜景纯黑天空立降 `+2 EV` 以上虚假抬亮**：  
   - `hlgRGB = 0.05`（`Y_s = 0.00083`）：`invOOTF` 从 `3.26×` 降至 `1.06×`（净压暗 `-1.62 EV`）；
   - `hlgRGB = 0.02`（`Y_s = 0.00013`）：`invOOTF` 从 `4.42×` 降至 `1.00×`（净压暗 `-2.14 EV`）；
   - `Y_s -> 0` 时平滑退回纯 ITU-R BT.2100 场景线性光，且**无需任何 `EV100` 门控**，视频摇镜 0 跳变。

### 3.2 极轻单像素保色相软趾部（吸收苹果 HLG ISP 残余微灰）

#### 修改锚点
- `ios/Renderer/Shaders/S9SignalFrontend.h`（新增共享内联函数 `apply_s9_soft_black_toe`）
- `core/color/s9_signal_align.h/.cpp`（新增对应 C++ 黄金函数 `ApplyS9SoftBlackToe`）
- `ios/Renderer/Shaders/Pass1MainOptical.metal`（S9 V-Log 预览分支）
- `ios/Renderer/Shaders/S9BurstMergePass12.metal`（融合输出前，与预览共用）

#### 数学公式
由高 ISO 温和调制极小趾部系数 $f$（绝不做减法，不做整帧统计）：

$$
w_{\text{iso}} = \operatorname{smoothstep}(200.0,\; 800.0,\; \text{currentISO}), \qquad
f = f_{\max} \cdot w_{\text{iso}}
$$

- `Tier-A HLG`：$f_{\max} = 0.0025$；
- `Tier-S Apple Log`：$f_{\max} = 0.0008$。

对线性 BT.2020 像素 $\vec{c}$ 计算亮度 $Y = \max(\text{dot}(\vec{c}, \vec{k}_{2020}), 0)$：

$$
g_{\text{toe}} = \frac{Y}{Y + f + 10^{-6}}, \qquad
\vec{c}' = \vec{c} \cdot g_{\text{toe}}
$$

#### 安全性校验
- **白天低 ISO（`ISO <= 200`）**：$f = 0 \implies g_{\text{toe}} \equiv 1.0$（零影响）。
- **室内高 ISO 主体（`ISO = 800`, `Y = 0.15`）**：$g_{\text{toe}} = 0.15 / 0.1525 = 0.984$（仅 `-0.02 EV`，肉眼不可察，绝不压暗室内）。
- **极暗夜空 ISP 灰底（`ISO = 800`, `Y = 0.0015`）**：$g_{\text{toe}} = 0.375$（平滑压黑，且 $Y > 0 \implies \vec{c}' > 0$，绝不切死黑、不出 Banding、摇镜零跳变）。

---

## 四、支柱二：确定性双 CAT16 多光源空间白平衡 + 保边引导权重

### 4.1 物理本质与防视频呼吸设计
城市夜景是典型的**混合双光源**（地面暖黄路灯 + 上方无光源暗空）。传统单白平衡无法同时兼顾，而传统“每帧重猜局部色温”的多光源 AWB 又会在录视频时引发**色彩呼吸（Chromatic Pumping）**与**摇镜色斑拖影**。

本方案将 **时间端（两个白点矩阵）** 与 **空间端（当前帧保边权重）** 彻底解耦：

1. **时间端（确定性、0 猜测、录像 0 呼吸）**：
   - 在 `ios/Camera/CinemaAWBEstimator.swift -> CinemaAWBEstimator.fuse` 中，`warmRetainedMired` 已有明确计算：
     ```swift
     let rawRetainedWarmMired = max(0.0, sceneRawMired - d65Mired) * keepWarmRatio
     ```
   - 在 `CinemaAWBState` 中新增一阶平滑字段 `var smoothedRetainedWarmMired: Double = 0.0`（复用现有 `effectiveStepAlpha` 阻尼；当硬件 WB 锁定或录像锁定 WB 时保持冻结）。
   - **亮光/暖色照射区**：使用单位矩阵 `I`（100% 保留硬件 WB 的暖黄路灯与室内暖灯氛围）。
   - **无光暗空区**：使用将白点回调 `-retainedWarmMired`（恢复严格中性 D65）的 **CAT16 色适应矩阵 `M_neutral`**。
   - **白天/冷光/AWBc 场景**：`retainedWarmMired == 0` → `M_neutral == I` → **数学上严格退化为恒等变换（0 影响）**。

2. **空间端（0 帧延迟、摇镜 0 拖影、手抖 0 彩边）**：
   - **直接复用现网已有金字塔局部亮度，零新增 Pass**：
     - 预览 `Pass1MainOptical.metal`：像素线性亮度 $Y_{\text{pix}}$ + 现有 `texPyr0B` 解码出的局部低频照度均值 $\mu_Y$；
     - 拍照 `S9BurstMergePass3.metal`：像素线性亮度 $Y_{\text{pix}}$ + 现有 `mediumAndHalationTex` 的局部照度均值 $\mu_Y$（跑在 `Pass12` 已完成陀螺仪+块匹配对齐融合后的单帧线性图上，手抖不会引发多帧色彩错位）。
   - **保边引导暗空权重 $w_{\text{dark}}(x,y)$（消除建筑边缘 Halo 与色溢）**：
     计算边缘差异 $d = |Y_{\text{pix}} - \mu_Y|$ 与保边置信度（类 Guided Filter 边缘停驻）：
     $$
     e_{\text{stop}} = \operatorname{smoothstep}(0.008,\; 0.040,\; d), \qquad
     I_{\text{guided}} = \operatorname{mix}\!\left(\max(\mu_Y,\; Y_{\text{pix}}),\; Y_{\text{pix}},\; e_{\text{stop}}\right)
     $$
     $$
     w_{\text{dark}} = 1.0 - \operatorname{smoothstep}(0.003,\; 0.022,\; I_{\text{guided}})
     $$
     - **亮处路灯 / 暖光墙面 / 室内主体**（$Y_{\text{pix}} \ge 0.022$）：$w_{\text{dark}} = 0$ → 100% 保持暖黄氛围；
     - **路灯旁边的建筑屋顶硬边缘**（屋顶亮、紧挨着的天空暗，$d$ 大 → $e_{\text{stop}} \to 1 \implies I_{\text{guided}} \approx Y_{\text{pix}}$）：边缘精准截断，**暖光不溢出到黑天空，黑天空不漂移到亮建筑，零 Halo**；
     - **均匀黑夜空**（$Y_{\text{pix}} < 0.003$ 且 $\mu_Y < 0.003$）：$w_{\text{dark}} = 1$ → 100% 应用 `M_neutral`，精准抵消全局留暖造成的泛红；
     - **拍照手抖产生运动模糊边缘**：$I_{\text{guided}}$ 随模糊平滑连续过渡，且两端仅为温和的留暖差（如 26% ↔ 0%），**绝不撕裂或冒出青绿怪色**。

### 4.2 精确 CAT16 锥体色适应计算（Linear BT.2020 共享内联实现）

在 `S9SignalFrontend.h`（及 `core/color/s9_signal_align.cpp`）中提供纯内联 `apply_s9_dual_illuminant_dark_wb(float3 lin2020, float muY, float retainedWarmMired)`：
1. 若 `retainedWarmMired <= 0.5f` 或 `w_dark <= 1e-4f`，直接早退返回 `lin2020`（零额外开销）。
2. 将当前留暖色温 $T_{\text{warm}} = 10^6 / (\text{d65Mired} + \text{retainedWarmMired})$ 经 Planckian CIE $(u',v')$ 转换为目标白点 XYZ（复用现网 `PrecomputeCat16WbMatrix` 同源的 CIE CAT16 矩阵 $M_{\text{CAT16}}$），或在 Host 侧（Swift）每帧预算出 **BT.2020 线性域 3 个 Von Kries CAT16 锥体比值** `(gL, gM, gS)`：
   - **推荐（更精确且省 GPU ALU）**：由 Host 侧每帧根据 `smoothedRetainedWarmMired` 精确算出 `float3 cat16ConeGain = (gL, gM, gS)`（或由 Shader 根据 `retainedWarmMired` 查/算 `M_CAT16` 锥体比值，保证 `FrameUniforms` 严守 128 字节不变！）。
   - **极简高精度公式（保持 `FrameUniforms` 128B 零扩容）**：
     - 在 `FrameUniforms` 偏移 `124` 的预留 32-bit 槽位（原 `m6Reserved0`）打包两个 `uint16`（`pack_unorm2x16`）：
       - 低 16 位：`retainedWarmMired / 150.0`（精度 `0.002 Mired`，远超肉眼分辨极限）；
       - 高 16 位：`softToeF / 0.01`（精度 `1.5e-7`）。
     - 在 `S9SignalFrontend.h` 内联函数中，由 `retainedWarmMired` 直接用常量 `3×3` 矩阵 `M_BT2020_to_CAT16` 与 `M_CAT16_to_BT2020` 执行 Von Kries 锥体色适应（并做 BT.2020 亮度归一化确保中性灰亮度严格守恒），最后按 `w_dark` 混合：
       $$
       \vec{c}_{\text{wb}} = \operatorname{mix}\!\left(\vec{c},\; \vec{c}_{\text{neutral}},\; w_{\text{dark}}\right)
       $$
3. **极暗传感器底噪残余色度轻收敛（可选保底，保护蓝调天空）**：
   - 仅在真正接近零光的绝对底噪区（$Y < 0.006$ 且高 ISO `w_iso > 0`），对残余色度（超出 CAT16 校正的非黑体钠灯/低 CRI 色噪）做轻度向中性灰收敛：
     $$
     w_{\text{noiseDesat}} = 0.55 \cdot w_{\text{iso}} \cdot \left(1.0 - \operatorname{smoothstep}(0.0008,\; 0.0060,\; Y)\right)
     $$
     $$
     \vec{c}_{\text{out}} = \operatorname{mix}\!\left(\vec{c}_{\text{wb}},\; \text{float3}(Y),\; w_{\text{noiseDesat}}\right)
     $$
   - 蓝调天空与暗部景物都在 $Y > 0.006$ 之上，**完全不受影响**。

---

## 五、支柱三：现网三处联动扫雷（绝不压暗室内暗光）

### 5.1 高反差夜景特征权重 `nightContrastWeight`（仅用于 AE 扫雷与 Halation，不压全局曝光）

为了严格区分 **“室内暗光（低 EV、低/中反差）”** 与 **“城市夜景（低 EV、路灯+黑天空高反差）”**：

$$
w_{\text{lowEV}} = \operatorname{smoothstep}(6.5,\; 3.5,\; \text{sceneEV100})
$$
$$
w_{\text{contrast}} = \operatorname{smoothstep}(3.5,\; 5.5,\; \log_2(\text{p98} / \max(\text{p50},\; 10^{-4})))
$$
$$
w_{\text{pitchBlack}} = \operatorname{smoothstep}(2.0,\; 0.5,\; \text{sceneEV100})
$$
$$
\text{nightContrastWeight} = \max\!\left(w_{\text{lowEV}} \cdot w_{\text{contrast}},\; w_{\text{pitchBlack}}\right)
$$

- **室内咖啡馆 / 客厅 / 餐厅**（`EV100 = 4.0`，画面均匀 `log2(p98/p50) = 2.5 EV`）：`w_contrast = 0` → **`nightContrastWeight = 0.0`** → **AE 与 `shadowLiftParam` 与 Halation 一比特不动！**
- **繁华商街 / 路灯夜景**（`EV100 = 3.0~5.5`，路灯 `p98` 高、黑夜空 `p50` 低，`log2(p98/p50) = 5.5~7.0 EV`）：**精准命中**！

### 5.2 三处精准改动

1. **AE 曝光控制（`ios/Camera/ExposureAEController.swift`）**：
   - **`evAdaptiveBiasEV` 严格保持现有 `-0.45 EV` 上限不动！**
   - 仅将 `s9Error` 里的 `darkFloorP50` 改为由 `nightContrastWeight`（且受人脸保护）调制：
     $$
     \text{effectiveDarkFloorP50} = \operatorname{mix}\!\left(0.032,\; 0.008,\; \text{nightContrastWeight} \cdot (1 - 0.75 \cdot \text{activeFaceWeight})\right)
     $$
   - 效果：高反差夜景不再强行把黑天空拉到 `0.032`，让高光保护自然压住路灯并把硬件 ISO 降低 1~2 档（苹果 ISP 自动退出最狠涂抹档位，亮处更清晰）。

2. **阻断 `shadowLiftParam` 误抬黑天空（`ios/Renderer/OpticalModulator.swift`）**：
   - `computeShadowLiftUniform` 新增默认参数 `nightContrastWeight: Float = 0`（兼容全部旧调用与旧单测）；
   - 返回值乘以 `(1.0 - 0.90 * clamp(nightContrastWeight, 0, 1))`。
   - 白天逆光人像、室内弱光场景 `nightContrastWeight == 0`，逆光暗部托底 100% 不受影响；夜景路灯触发 `pullDownEV` 时不再顺手把黑天空抬亮并放大色度。

3. **微反差暗部门控 + 夜景高反差 Halation 收敛**：
   - **`S9MicroContrastAndChromaClean.h` & `core/color/s9_micro_contrast.cpp`**：
     在 `apply_camera_optics_micro_contrast_and_chroma_clean` 中新增默认参数 `float isoGate = 0.0f`（$= \operatorname{smoothstep}(200, 800, \text{currentISO})$），对 `boostedMid` 乘以暗部门控：
     $$
     w_{\text{mc}} = \operatorname{mix}\!\left(1.0,\; \operatorname{smoothstep}(0.004,\; 0.024,\; Y),\; \text{isoGate}\right)
     $$
     白天低 ISO（`isoGate = 0`）恒为 `1.0`；高 ISO 夜景极暗区不放大 HLG/MCTF 压缩斑块，亮部与中灰保持完整微反差清晰度。
   - **Halation 收敛（`OpticalModulator.swift` Host 调制）**：
     高反差夜景下对有效 `halationStrength` 乘以 `(1.0 - 0.60 * nightContrastWeight)`（预览 `FrameUniforms` 与拍照 `S9MergedPass3Params` 同源使用），避免路灯光晕将大片黑夜空染红，同时室内暖灯氛围不受影响。

---

## 六、Uniform ABI 契约清单（零破坏核对）

| 结构体 | 文件路径 | 字节数 / 对齐 | 复用 / 新增字段 | 兼容性 |
|---|---|---|---|---|
| `FrameUniforms` | `ios/Renderer/Shaders/CommonUniforms.h` | **`128 B` / `16 B`（不变）** | 偏移 `124`：`float m6Reserved0` 改为 `uint32_t nightOpticsPacked`（低16位 `retainedWarmMired/150`，高16位 `softToeF/0.01`） | 所有 `static_assert` 偏移与总长度 100% 保持 |
| `S9BurstPass12Uniforms` | `ios/Renderer/Shaders/S9StillBurstUniforms.h` | **`192 B` / `16 B`（不变）** | 偏移 `188`：`uint32_t _pad0` 改为 `float softToeF`（由 `currentISO` 与 `activeTier` 计算） | 所有 `static_assert` 偏移与总长度 100% 保持 |
| `S9MergedPass3Params` | `ios/Renderer/Shaders/S9BurstMergePass3.metal`<br>`ios/Renderer/S9BurstMergePass3Pipeline.swift` | 私有扩展（同步更新两端） | 尾部追加 `float retainedWarmMired;` 与 `float isoGate;`（默认 `0.0`） | 仅 Pass3 内部私有使用，默认 0 向后兼容 |

---

## 七、LUT 系统兼容性保障

- **零重烤、全兼容**：全部改动位于 **Linear BT.2020 → V-Gamut → V-Log 之前**，内置富士/松下 LUT 与用户导入的任意 `.cube` LUT 无需任何修改。
- **还原真相机 V-Log 黑位锚点**：纯黑夜空从错误偏高的 V-Log `0.26~0.35` 回归松下标准黑位 `0.125` 附近，各 LUT 的反差、高光滚降和暗部色调按设计原意准确显影。
- **复古/褪色 LUT 风格保留**：Eterna、Classic Neg 等在 V-Log `0.125` 自身写入的胶片灰位或暗部青/绿调在查表后 100% 保留，不会被硬切死黑。
- **强对比 LUT 安全**：极轻软趾部 `f_max = 0.0025` 且不做减法，Velvia / 高反差黑白 LUT 暗部保留过渡层次，不死黑断层。

---

## 八、分阶段实施计划与测试验收矩阵

按 **3 个最小独立 Phase** 依次实施与验收（每阶段均可独立提交并真机对比）：

### Phase 1：支柱一（BT.2100 指数回归 `invOOTF` + 极轻软趾部）
- **涉及文件**：`S9SignalFrontend.h`、`core/color/s9_signal_align.h/.cpp`、`CommonUniforms.h`、`S9StillBurstUniforms.h`、`Pass1MainOptical.metal`、`S9BurstMergePass12.metal`、`ExposureAEController.swift`（`.hlg` `linearize` 对齐）、`OpticalModulator.swift`、`MetalRenderer.swift`、`S9StillBurstPipelineEntry.swift`。
- **单测验收**：
  - `test_s9_signal_align`：验证 `Y_s >= 0.015` 时输出与现网误差 `< 1e-6`；验证 `[0, 1]` 全域严格单调递增；验证 `hlgRGB = 0.02` 暗部增益回落至 `~1.43×`（原 `6.31×`）；验证 `ISO <= 200` 时软趾部 `g_toe == 1.0`。
  - `FrameUniforms == 128B` & `S9BurstPass12Uniforms == 192B` ABI 断言通过。

### Phase 2：支柱二（确定性双 CAT16 多光源空间白平衡 + 保边引导权重）
- **涉及文件**：`CinemaAWBEstimator.swift`、`CameraSessionManager.swift`、`S9SignalFrontend.h`、`core/color/s9_signal_align.h/.cpp`、`Pass1MainOptical.metal`、`S9BurstMergePass3.metal`、`S9BurstMergePass3Pipeline.swift`、`MetalRenderer.swift`。
- **单测验收**：
  - `CameraControlTests`：验证白天/冷光/`AWBc` 下 `smoothedRetainedWarmMired == 0`；验证 2700K 暖光下平稳阻尼产出 `retainedWarmMired`，WB 锁定时零漂移。
  - `test_s9_signal_align` / `S9SignalFrontendTests`：验证 `retainedWarmMired == 0` 恒等透传；验证 `Y_pix >= 0.022` 暖光亮区 100% 保留暖色、`Y_pix <= 0.003` 暗空区精确还原中性 D65 且亮度守恒；验证亮暗硬边缘无 Halo 溢色。

### Phase 3：支柱三（高反差夜景 AE 扫雷 + `shadowLiftParam` 阻尼 + 微反差暗部门控 & Halation 收敛）
- **涉及文件**：`ExposureAEController.swift`、`OpticalModulator.swift`、`S9MicroContrastAndChromaClean.h`、`core/color/s9_micro_contrast.cpp`、`S9BurstMergePass3.metal`、`S9BurstMergePass3Pipeline.swift`。
- **单测验收**：
  - `CameraControlTests`：
    - **室内暗光防回归测试**：`EV100 = 4.0` 且 `log2(p98/p50) = 2.5` 时，`nightContrastWeight == 0`、`darkFloorP50 == 0.032`、`shadowLiftParam` 与 `halationStrength` 与现网完全一致；
    - **高反差夜景测试**：`EV100 = 4.0` 且 `log2(p98/p50) = 5.8` 时，`effectiveDarkFloorP50` 平滑下探、`shadowLiftParam` 衰减至 `~10%`。
  - `test_s9_micro_contrast` / `S9MicroContrastAndChromaCleanTests`：验证低 ISO 恒等、高 ISO 极暗区不放大噪斑而中灰/亮部微反差不变。

### 真机 6 项终验标准
1. **白天晴天 / 逆光人像**：直方图与观感与改前 100% 一致。
2. **室内暗光（客厅 / 咖啡馆 / 暖光餐厅）**：整体亮度**绝不变暗**，暖氛围保留，暗角落更干净。
3. **暖黄路灯 + 大片黑夜空（拍照）**：路灯保持真实暖黄且不过曝，周边夜空呈纯净深黑无红晕，取景与成片 100% 所见即所得。
4. **夜景 4K 视频录制 + 快速摇镜**：天空黑位稳定无跳变、无色彩呼吸、建筑轮廓无拖影或彩边 Halo。
5. **夜景手持微抖拍照**：连拍对齐出片边缘干净平滑，无色彩撕裂或伪影。
6. **多套 LUT 切换（Provia / Classic Chrome / Classic Neg / Eterna / Velvia + 外部 `.cube`）**：各 LUT 风格准确，复古灰位保留，高对比不死黑。
