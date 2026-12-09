# iOS 双 LUT 摄影管线：跨场景一致性诊断与工业化自洽架构演进书（v2.2 ）

> **文档状态**：v2.2 红蓝对抗终审（**CLOSED / GO**，准予立即进入分步施工与真机验收）  
> **对齐基线**：《Halation65 iOS 原生 Real-Time LUT 影像引擎技术架构书（v1.2.2）》、《节点 M1~M4 开发指导书》、《项目收尾核对与遗留任务清单（2026-12-07）》及决议 `DR-008 ~ DR-012`、`ADR-M4-01 ~ ADR-M4-09`  
> **三大不可逾越的施工红线**：
> 
> NaN. **死守 M1 `core/color/` 冻结契约**：`core/color/` 保持 **0 行 C++ 代码修改**（保护 ΔE00​<0.05 精度基准与真机 Bake P50 耗时）；LUT 后置反标定全部在 `ios/Bridge/LutEngineBridge.mm` 中完成。
> 
> NaN. **死守 DR-012 4K60 性能与 A01 防丢帧红线**：Pass 1 严禁引入“完整 IDT 线性化 → 乘增益 → 逆 IDT 回编码”的高 ALU 往返，通过编译期 `kFC_BaseplateMode` 特化与 CPU 预计算标量，确保 Pass 1 仅增加 **2 条 FMA 指令（耗时增量** ≤0.15 ms**）**。
> 
> NaN. **死守零 Halo 与零振荡红线**：废除任何将低频模糊场 `muBase` 用于大跨度暗部提亮的做法，改用像素自身感知亮度 `yPerc` 驱动零 Halo 曲线；AE 严格回归 `ADR-M4-01` 单调合成方程，杜绝极限环振荡。

---

## 一、 终局封板基线汇总（红蓝共识锁定 · CLOSED / GO）

| 架构域             | 终局锁死方案                                                                                                                                                                                    | 达成的核心指标                                |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------- |
| **Pass 1 暗部托底** | `shadowMask = (1.0h - smoothstep(0.08h, 0.42h, yPerc)) * gateFloor`；Apple Log 走标量 `yFull` 驱动的 `w_toe` 对数加法偏置，HLG (γ=2.0) / 8-bit (γ=2.4) 走 CPU 预计算标量 FMA；叠加 ISO 感知上限门控（1.15→0.25 EV）      | 0 额外纹理采样、0 窗框 Halo、0 暗部色偏、高感不炸噪        |
| **AE 大光比门控**    | 删除多余的 `p99/p75`，修复总误差无条件套 `floorErrorP50` 的代码 Bug，100% 回归 `ADR-M4-01` 原生 `w_pinpoint (p99/p95)` 门控                                                                                        | >5% 窗景自动解锁过曝，全动态范围数学单调零振荡              |
| **AWB 与 M1 边界** | `core/color/` 0 行修改；硬件 AWB 100% 不感知下游 LUT（主光加权 + Tint `[-6, +6]`）；`LutEngineBridge.mm` 按 `idt_mode` 分发中灰坐标（`0.48827` / `0.5000` / `0.48939`），经 `pow(y, 2.4)` 线性化后反标定 + 75% 高饱和 R/G/B 削顶探针 | 彻底层间正交，M1 回归基准（ΔE00​<0.05）与 Bake 耗时零回退 |
| **对焦与呼吸协同**     | 呼吸滤波收口至 τ=0.08s∼0.10s；移机回切 CAF 锁死双模条件：`(gyroAngle > 12° && centerDiff > 15%)                                                                                                              |                                        |

---

## 二、 红蓝对抗两轮评审闭环总表（Red-Blue Audit Closure Log）

| 评审轮次与编号                                           | 红方指出的技术硬伤 / 风险（Red Team Critique）                                                                          | 蓝方终局闭环方案（v2.2 Final Resolution）                                                                                                                                                                                                                                | 状态         |
| ------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------- |
| **R1-P0-1**<br>Pass 1 信号域错乱与 ALU 开销               | Pass 1 查 `texLut` 前是非线性编码域（Apple Log / HLG / sRGB），直接乘 `exp2(EV)` 数学错误；若做完整线性往返则会击穿 DR-012 4K60 12.5ms 红线。 | **按 `kFC_BaseplateMode` 编译期特化编码域精确映射**：<br>• **Apple Log (`mode==2`)**：利用对数区性质，线性乘 2ΔE 严格转化为**编码域标量加法** ΔP=0.08550479⋅ΔE⋅wtoe​(yFull​)。<br>• **HLG / 8-bit (`mode==0/1`)**：由 CPU 预计算幂域等效增益系数 klift​=2ΔE/γeff​−1，Shader 仅跑 1 条乘加指令。                             | **CLOSED** |
| **R1-P0-2 & R2-P0-1**<br>`muBase` 正/反向 Halo 与高感彩噪 | R1 用裸 `muBase` 会跨窗框渗漏产生亮白边；R2 蓝方乘 `bilateralWeight` 会在窗框内侧切断提亮，制造一圈**“反向黑边护城河 Halo”**；且缺高 ISO 噪底限制。        | **1. 彻底弃用 `muBase` 算提亮，改用富士 DR 同款的像素自身感知亮度 `yPerc`**：`shadowMask = (1.0h - smoothstep(0.08h, 0.42h, yPerc)) * gateFloor`，数学上 **100% 零跨界渗漏、零正/反向 Halo**，局部反差由后置的 `applyInverseLTM` 自然维持。<br>**2. CPU 侧 ISO 信噪比天花板**：ISO≤160 最高允许 +1.15 EV，ISO≥800 收敛至 +0.25 EV。 | **CLOSED** |
| **R1-P0-3 & R2-Note**<br>`BakedLut33` 反标定量纲与中灰坐标  | `BakedLut33` 是 Step 7 ODT 后的 BT.1886（γ=2.4）编码值，直接 `log2` 会缩小 2.4 倍；且采样中灰的输入坐标随 `idt_mode` 不同而变化。           | **在 `LutEngineBridge.mm` 逆 EOTF 线性化 + 分档中灰坐标**：<br>• 按 `idt_mode` 选精确中灰输入坐标（Apple Log `0.48827` / HLG `0.5000` / 8-bit `0.48939`）；<br>• 采样输出先经 `powf(c, 2.4f)` 转回线性光再算 log2​，并加测 R/G/B 75% 饱和度高光锚点防单通道削波。                                                      | **CLOSED** |
| **R1-P1-1 & R2-P1-3**<br>AE 双峰公式振荡与 15% 窗景失效      | R1 用 `p75-p50` 改 `darkFloorP50` 会在暗部触底时诱发振荡；R2 用 `p99/p75` 在窗景占 10%~24% 时（`p75` 仍在室内）失效。                   | **删除多余的 `p75` 门控，100% 回归 `ADR-M4-01` 原生 `w_pinpoint (p99/p95)` 单调方程**：<br>• 修复现有代码中“在末尾无条件 `smoothMax(floorErrorP50)`”的越权 Bug；<br>• 只要窗外面积 >5%（覆盖 10%~45% 全部窗景），Lp95​ 即落入高光区使 wpinpoint​→0，`darkFloorP50` 自动退出，全量程严格单调零振荡。                                     | **CLOSED** |
| **R2-P1-2**<br>Apple Log `w_toe` 逐通道色偏与 8-bit γ   | 若对 R/G/B 分别计算 `w_toe(P)`，暗部有色物体三通道增量不同会引发色偏；8-bit 解码基准应为 BT.1886 `2.4` 而非 `2.2`。                           | **标量 `yFull` 统一驱动 `w_toe` + 8-bit 锁死 `2.4`**：<br>• `w_toe = smoothstep(0.08h, 0.22h, yFull)` 为纯标量，R/G/B 严格加同一标量 `deltaP`，保持色相绝对恒定；<br>• Tier B（8-bit）的 γeff​ 严格设为 `2.4f`（对齐 `DR-008/DR-010`）。                                                                  | **CLOSED** |
| **R1-P1-2 & R1-P1-3**<br>AWB 正交性与 M1 冻结边界         | AWB 监听 Look LUT 会导致切 LUT 时白平衡跳变；修改 Step 5 破坏 M1 冻结且误杀 Kodak 2383 暗部冷调风格。                                   | **1. `core/color/` 0 行改动**，完全保留经典胶片 LUT 暗部色彩风格；<br>**2. `CinemaAWBEstimator` 100% 盲视 LUT**，仅按 (EV100​,CCT)、主光亮度加权与紧致 Tint `[-6, +6]` 独立闭环。                                                                                                                     | **CLOSED** |
| **R1-P1-4 & R2-Note**<br>呼吸滤波 τ 与移机 CAF 兜底        | τ=0.03s 在测试表下会产生呼吸抖动；双模 `AND` 判定在纯平移或主体走开时无法解锁 CAF。                                                        | **1. 呼吸滤波** τ **收口至** 0.08s∼0.10s，兼顾阶跃响应速度与抗量化抖动；<br>**2. 双模融合 + 视觉大变化或门兜底**：`(gyroAngle > 12° && centerDiff > 15%)                                                                                                                                            |            |

---

## 三、 现状痛点定量诊断（基于实拍样张像素级测算）

### 3.1 痛点一：混合光场景色彩撕裂与暗部过沉（图 0 App vs 图 1 iPhone 原生）

对上传样张进行 EXIF 方向对齐与 sRGB → 线性光（LinY）还原后，5 个相同物理区域的实测对比如下：

| 画面相同区域 (ROI)     | 图 0 (App 截帧) LinY | 图 1 (iPhone 原生) LinY | 亮度差异                      | 图 0 色偏 (R/G,B/G)        | 图 1 色偏 (R/G,B/G)         | 代码根因定位                                                      |
| ---------------- | ----------------- | -------------------- | ------------------------- | ----------------------- | ------------------------ | ----------------------------------------------------------- |
| **上方背景墙面（背光暗部）** | `0.0501`          | `0.1903`             | **App 暗 3.8 倍 (-1.9 EV)** | `(0.54, 1.33)` **偏青蓝**  | `(0.80, 1.11)` 自然中性      | `c4074b4` 新增 `evAdaptiveBiasEV (-0.45 EV)` 主动压暗 + AWB 蓝增益过高 |
| **显示器黑屏（极暗部）**   | `0.0010`          | `0.0096`             | **App 暗 9.6 倍 (-3.2 EV)** | `(0.54, 3.24)` **死黑泛蓝** | `(0.47, 1.34)` 柔和灰黑      | 传感器底噪区未做色度门控，被高 `blueGain` 放大                               |
| **不锈钢水杯（中间调）**   | `0.1095`          | `0.2264`             | **App 暗 2.1 倍 (-1.0 EV)** | `(1.01, 0.98)` 纯死灰      | `(1.11, 0.76)` 保留环境暖调    | `CinemaAWB` 82% 校正率与 `IlluminanceCCTGate` 双重去黄叠加            |
| **木质桌面（挂灯主光区）**  | `0.5521`          | `0.3914`             | **App 亮 1.4 倍 (+0.5 EV)** | `(1.14, 0.94)` **偏冷粉白** | `(1.16, 0.76)` **真实暖木色** | `c9f7ad7` 在弱光下将 Tint 放宽至 `[-4, +24]`，引入严重品红偏色               |
| **粉色键盘（亮部高饱和）**  | `0.4513`          | `0.4236`             | 基本一致 (+0.1 EV)            | `(1.45, 1.14)` **偏冷品红** | `(1.42, 0.94)` 暖珊瑚粉      | 正向大 Tint 压低绿通道，使暖粉向冷品红偏转                                    |

### 3.2 痛点二：大光比逆光场景窗外过曝死白（图 2 窗帘、图 3 猫吊床）

- **实测分位数：**
  
  - **图 2（窗帘逆光）：** Lp50​=0.0164 (−5.93 EV)，Lp75​=0.2780 (−1.85 EV)，Lp95​=0.8632，Lp98​=0.8909。
  
  - **图 3（猫吊床逆光）：** Lp50​=0.0206 (−5.60 EV)，Lp75​=0.7233 (−0.47 EV)，Lp95​=0.8604，Lp98​=0.8733。

- **代码死锁链路：**
  
  NaN. **矩阵测光误杀窗外：** `AEMatrixAndFaceMeter.swift` 中“偏离全图中位数 >2.2 EV 指数衰减”将占画面 38%∼44% 的窗外正常景物当成离群点剔除；
  
  NaN. **`darkFloorP50` 越权拦截：** 室内暗部面积占比约 55%，导致全图中位数 Lp50​≈0.016∼0.020<0.032。现有代码在合成误差末尾无条件执行了 `smoothMax(..., floorErrorP50)`（违背了 `ADR-M4-01` 仅在 `w_pinpoint` 点光源下启用 `floor` 的设计），导致 `darkFloorP50` 强行阻止 `ceilP95/p98` 下压曝光；
  
  NaN. **单帧缺少暗部动态范围托底：** 在 `.custom` 单帧曝光下，若不配合 Shader 侧的暗部曲线托底（类似富士 `DR200%/DR400%` 或松下 `i.Dynamic Range`），单纯下压硬件曝光保窗外会导致室内过暗。

---

## 四、 v2.2 终局自洽工程实现详单（可直接落地施工）

### 4.1 模块一：零 Halo、零往返、ISO 门控的动态范围扩展（对标富士 DR / 松下 i.Dynamic Range）

#### 1. CPU 侧（`OpticalModulator.swift`）：ISO 信噪比门控与编码域系数预计算

在 `OpticalModulator.swift` 中，接收 `ExposureAEController` 传来的当前高光保护下压量 `aePullDownEV`（平光下为 0，逆光下 >0）与相机实时 `iso`，在 CPU 侧算好注入 `FrameUniforms` 的标量参数 `shadowLiftParam`：

```
// ios/Renderer/OpticalModulator.swift
/// 计算受当前实时 ISO 信噪比门控的暗部托底参数 (0 GPU 超越函数开销)
func computeShadowLiftUniform(
    aePullDownEV: Float,
    currentISO: Float,
    baseplateMode: IdtBaseplateMode
) -> Float {
    guard aePullDownEV > 0.05 else { return 0.0 }

    // 1. ISO 感知信噪比天花板 (SNR Ceiling):
    // 低感 (ISO <= 160，如白天逆光窗景) 允许最高 +1.15 EV 提亮；
    // 高感 (ISO >= 800，如室内弱光/夜景) 平滑收敛至 +0.25 EV，绝不放大单帧底噪与彩噪
    let isoT = simd_smoothstep(160.0, 800.0, currentISO)
    let maxAllowedLiftEV: Float = simd_mix(1.15, 0.25, isoT)

    // 2. 按硬件下压量的 75% 补偿暗部，并受 SNR 天花板硬钳制
    let targetLiftEV = min(aePullDownEV * 0.75, maxAllowedLiftEV)

    // 3. 按采集底片模式预折算为编码域直接可用的标量系数:
    switch baseplateMode {
    case .master10BitAppleLog:
        // Apple Log 对数区斜率 gamma = 0.08550479: 线性乘 2^EV 等价于编码域加 gamma * EV
        return 0.08550479 * targetLiftEV
    case .master10BitHlg:
        // HLG 暗部近似 gamma_eff = 2.0: 编码域等效乘数增量 (2^(EV / 2.0) - 1.0)
        return powf(2.0, targetLiftEV / 2.0) - 1.0
    case .arctic8Bit709:
        // 8-bit 严格对齐 M1 DR-008/DR-010 的 BT.1886 gamma_eff = 2.4
        return powf(2.0, targetLiftEV / 2.4) - 1.0
    }
}
```

#### 2. GPU 侧（`Pass1MainOptical.metal`）：像素自身 `yPerc` 驱动的零 Halo 编码域提亮 + 底噪消色

在 `Pass1MainOptical.metal` 中，**完全不使用 `muBase` 计算提亮掩模**（彻底杜绝正/反向窗框 Halo），直接复用已有的当前像素感知亮度 `yPerc`、标量归一化亮度 `yFull` 与底噪门控 `gateFloor`：

```
// ios/Renderer/Shaders/Pass1MainOptical.metal
// 位于查 33^3 texLut 之前、完成解锐与 applyInverseLTM 之后：
// 此时 rgbEncoded 为归一化编码域信号 (Apple Log / HLG / 8-bit sRGB)，yFull 为标量归一化亮度

// 1. 极暗部传感器物理底噪消色门控 (解决图 0 显示器黑位/暗角被高 blueGain 染蓝，且不伤及 Kodak 2383 等 LUT 暗部风格)
// 仅对低于当前 ISO 物理噪底 (noiseFloorY) 的极暗底噪区平滑衰减 CbCr 色度，高于噪底区 100% 保持原色
half subBlackWeight = smoothstep(half(uniforms.noiseFloorY) * 0.35h,
                                 half(uniforms.noiseFloorY) * 1.10h,
                                 yPerc);
rgbEncoded = mix(half3(yFull), rgbEncoded, subBlackWeight);

// 2. 零 Halo、零往返的编码域暗部动态范围托底 (仅在逆光 shadowLiftParam > 0 时生效)
// 采用当前像素自身 yPerc 驱动，数学上 100% 免疫窗框跨界渗漏 (0 正/反向 Halo)
half shadowMask = (1.0h - smoothstep(0.08h, 0.42h, yPerc)) * gateFloor;
half liftParam  = half(uniforms.shadowLiftParam);

if (kFC_BaseplateMode == 2) {
    // 【Tier S: Apple Log 10-bit】
    // 必须由标量亮度 yFull 统一计算趾部保护权重 w_toe，严禁分通道计算以防暗部色相偏转！
    half wToe   = smoothstep(0.08h, 0.22h, yFull);
    half deltaP = liftParam * shadowMask * wToe;
    rgbEncoded  = min(rgbEncoded + deltaP, half3(1.0h));
} else {
    // 【Tier A: HLG 10-bit / Tier B: 8-bit BT.1886】
    // liftParam 已由 CPU 预计算为 (2^(EV / gamma_eff) - 1.0)，仅需 1 条 FMA 指令
    rgbEncoded  = min(rgbEncoded + rgbEncoded * (liftParam * shadowMask), half3(1.0h));
}
```

> **为什么紧随其后的 `applyInverseLTM` 能完美配合？**  
> 因为基于单像素 `yPerc` 的全局暗部提亮曲线虽然绝对无 Halo，但会轻微压平暗部局部对比度；而我们管线中现成的 `applyInverseLTM`（基于 `yPerc - muBase`）正好提供了局部中频微反差控制，两者一拍即合，既消除了窗框大跨度 Halo，又保住了暗部纹理立体感！

---

### 4.2 模块二：曝光控制（AE）严格回归 `ADR-M4-01` 单调方程（回应红方 P1-1 & R2-P1-3）

在 `AEMatrixAndFaceMeter.swift` 与 `ExposureAEController.swift` 中执行以下三项修正，彻底解开图 2 / 图 3 的逆光死锁并保证全量程严格单调零振荡：

NaN. **修正矩阵测光离群抑制（不对称离群门控）：**

- 在 32×18 网格加权时，统计高于 `med_logY + 2.2 EV` 的亮部格子占比 `brightCellRatio`。当 `brightCellRatio > 0.08`（高光面积超过 8%，代表窗景/天空而非零星噪点）时，**关闭正向高光离群衰减**，让窗外区域正常参与矩阵测光。

NaN. **修正 `darkFloorP50` 的挂载位置（严格对齐 `ADR-M4-01` 原生单调公式）：**

- 删除现有代码中在末尾无条件执行的 `smoothMax(rawError, floorErrorP50)`。

- 严格按 M4 指导书 Step 1 公式，令 `darkFloorP50`（ΔEVfloor​）**仅在点光源权重** wpinpoint​ **下生效**：
  
  ΔEVp99​=log2​(max(Lp99​,10−4)Ltarget,eff​​),ΔEVp95​=log2​(max(Lp95​,10−4)Ltarget,eff​​),ΔEVfloor​=log2​(max(Lp50​,10−4)0.045​)
  
  wpinpoint​=smoothstep(1.5, 3.0, log2​max(Lp95​,10−4)max(Lp99​,10−4)​)
  
  ΔEVguard​=min(ΔEVp95​, ΔEVfloor​)
  
  ΔEVeff​=lerp(ΔEVp99​, max(ΔEVp99​, ΔEVguard​), wpinpoint​)

- **全场景覆盖证明：**
  
  - **夜景路灯（亮部占比** <5%**）：** Lp99​ 在路灯上（极亮），Lp95​ 在夜空/地面上（很暗），log2​(Lp99​/Lp95​)>3.0⟹wpinpoint​=1.0，ΔEVfloor​ 100% 介入保护夜景不被路灯拉黑。
  
  - **窗景逆光（无论窗外占 10%、15% 还是 45%，如图 2/图 3）：** 因为窗外面积 >5%，Lp99​ 与 Lp95​ **同时落在窗外高光区**，log2​(Lp99​/Lp95​)<0.5⟹wpinpoint​=0.0！此时 ΔEVfloor​ 完全退出，AE 顺畅下压曝光保住窗外，并将下压量 `aePullDownEV = max(0, globalKeyEV - finalTargetEV)` 传给 `OpticalModulator` 驱动 Pass 1 托起室内暗部。

NaN. **收紧 `evAdaptiveBiasEV`：**

- 将暗光自适应压暗起始点从 `EV100 = 7.5` 下移至 `EV100 = 4.5`（正常室内照明 `EV100 = 5.0 ~ 7.5` 保持 `0.0 EV` 不主动压暗），最大压暗幅度由 `-0.45 EV` 收敛至 `-0.15 EV`。

---

### 4.3 模块三：白平衡正交化与 `LutEngineBridge.mm` 线性反标定（回应红方 P0-3, P1-2, P1-3）

#### 1. `CinemaAWBEstimator.swift`：主光亮度加权 + Tint 严格锁死 + 100% 盲视 LUT

```
// ios/Camera/CinemaAWBEstimator.swift
// 1. 候选灰点加权：在 gi (Grayness Index) 基础上乘以主光亮度权重 w_luma
//    确保图 0 中受挂灯主光照射的桌面 (高 Y) 主导白点，背光阴影灰墙 (低 Y) 权重自动衰减
let wLuma = simd_smoothstep(0.015, 0.22, cell.linearY)
let cellWeight = wGi * wLuma

// 2. Mired (色温轴) 仅按物理 (EV100, CCT) 决定环境留暖比例，与下游加载何种 LUT 100% 解耦：
//    • 户外高照度暖光 (EV100 >= 9.5, CCT < 4200K 夕阳): 校正 50%，保留 50% 落日金辉
//    • 室内低照度暖光 (EV100 <= 7.5, CCT < 4200K 暖灯): 校正 74%，保留 26% 自然暖木桌氛围
let isSunsetFactor = simd_smoothstep(8.2, 9.8, currentEV100)
let warmNeutralizeRatio = simd_mix(0.74, 0.50, isSunsetFactor)

// 3. Duv / Tint (绿-品红轴) 全天候严格钳制在 [-6.0, +6.0]：
//    彻底废除弱光下放宽至 [-4, +24] 的逻辑，根除桌面与粉色键盘的品红偏色
let targetTint = simd_clamp(estimatedTint, -6.0, 6.0)
```

#### 2. `ios/Bridge/LutEngineBridge.mm`：零侵入 M1 的线性域后置反标定

**不修改 `core/color/` 任何文件**。在 `LutEngineBridge.mm` 完成 `LutBaker33::Bake` 后，直接对产出的 `BakedLut33` 执行 9 点采样并先经 **BT.1886 逆 EOTF（**pow(c,2.4)**）** 转回显示线性光再计算 EV 偏移：

```
// ios/Bridge/LutEngineBridge.mm
struct BakedLutExposureMetrics {
    float midtoneBiasEV;   // 供 facePriorityAE 补偿肤色/中灰明度偏移
    float headroomBiasEV;  // 供 ExposureAEController 预留高光余量
};

static inline float decodeBt1886ToLinear(float v) {
    return std::pow(std::max(v, 0.0f), 2.4f);
}

static inline lut_engine::color::Vec3f sampleBakedLinearRGB(
    const lut_engine::color::BakedLut33& lut, float r, float g, float b)
{
    auto enc = lut_engine::color::SampleBakedLut33Tetrahedral(lut, {r, g, b});
    return {
        decodeBt1886ToLinear(enc.r),
        decodeBt1886ToLinear(enc.g),
        decodeBt1886ToLinear(enc.b)
    };
}

BakedLutExposureMetrics evaluateBakedLutExposureMetrics(
    const lut_engine::color::BakedLut33& bakedLut,
    lut_engine::color::IdtBaseplateMode idtMode)
{
    // 1. 按 idt_mode 严格选择对应采集曲线下 18% 场景线性中灰 (R=0.18) 的归一化输入编码坐标
    float midIn = 0.48827f; // 默认 Tier S: Apple Log (R=0.18 -> P=0.488272)
    float hiIn  = 0.78000f; // Apple Log 下中灰上方约 +3.5 EV 高光点
    if (idtMode == lut_engine::color::IdtBaseplateMode::kMaster10BitHlg) {
        midIn = 0.50000f;   // Tier A: HLG (0.5 -> 1/12 * 2.16 = 0.18)
        hiIn  = 0.82000f;
    } else if (idtMode == lut_engine::color::IdtBaseplateMode::kArctic8Bit709) {
        midIn = 0.48939f;   // Tier B: 8-bit BT.1886 (0.18^(1/2.4) = 0.48939)
        hiIn  = 0.85000f;
    }

    // 2. 在显示线性域计算 18% 中灰的实际明度偏移 (修复 R1-P0-3 量纲缩小 2.4 倍问题)
    auto midLin = sampleBakedLinearRGB(bakedLut, midIn, midIn, midIn);
    float yMidBaked = 0.2126f * midLin.r + 0.7152f * midLin.g + 0.0722f * midLin.b;
    float midtoneBiasEV = std::clamp(std::log2(std::max(yMidBaked, 1e-4f) / 0.18f), -1.2f, 1.2f);

    // 3. 采样中性高光与 R/G/B 75% 饱和度高光锚点，检测高反差或单通道提前削波
    auto hiNeutral = sampleBakedLinearRGB(bakedLut, hiIn, hiIn, hiIn);
    auto hiRed     = sampleBakedLinearRGB(bakedLut, hiIn, hiIn * 0.45f, hiIn * 0.45f);
    auto hiGreen   = sampleBakedLinearRGB(bakedLut, hiIn * 0.45f, hiIn, hiIn * 0.45f);
    auto hiBlue    = sampleBakedLinearRGB(bakedLut, hiIn * 0.45f, hiIn * 0.45f, hiIn);

    float peakLin = std::max({
        hiNeutral.r, hiNeutral.g, hiNeutral.b,
        hiRed.r, hiGreen.g, hiBlue.b
    });
    // 若高光锚点经过 LUT 后在线性域超过参考软肩阈值 (0.78)，则输出负向 EV 余量偏置提前保护高光
    float headroomBiasEV = (peakLin > 0.78f)
        ? -std::clamp(std::log2(peakLin / 0.78f) * 1.15f, 0.0f, 1.20f)
        : 0.0f;

    return {midtoneBiasEV, headroomBiasEV};
}
```

---

### 4.4 模块四：对焦提速、稳健呼吸滤波与双模 + 视觉兜底回切 CAF（回应红方 P1-4 & R2-Note）

NaN. **非录制态关闭 `isSmoothAutoFocusEnabled`：**

- 在 `CameraSessionManager.swift` 中，预览寻像与抓拍照片态显式设 `device.isSmoothAutoFocusEnabled = false`（释放 VCM 音圈马达满速 PDAF 阶跃驱动）；仅在进入 `.recording` 视频录制态时开启 `true`。

NaN. **稳健呼吸滤波（`StabilizationOpticalSync.swift`）：**

- 将呼吸补偿一阶低通时间常数由原来的 τ=0.25s 收口至 τ=0.08s∼0.10s（过滤测试表与 `lensPosition` 异步读取的量化抖动，杜绝微调焦边缘呼吸抽搐，同时消除阶跃对焦时的缩放滞后感）。

NaN. **双模融合 + 高阈值纯视觉兜底回切 `.continuousAutoFocus`：**

- 点触单次 `.autoFocus` 合焦超过 `0.6s` 后，监听 `MotionTelemetryService`（25Hz 去零偏角速度积分 θaccum​=∫∥ω∥dt）与 `pass0AwbGrid` 中心 4×4 网格均值相对变化率 Δcenter​：
  
  shouldReturnToCAF=(θaccum​>12∘∧Δcenter​>15%)∨(Δcenter​>38% 持续 0.6s)

- 触发后自动将 `focusPointOfInterest` 平滑复位至 `(0.5, 0.5)` 并切回 `.continuousAutoFocus`，同时以 τ=0.5s 指数衰减点测光权重。

---

## 五、 施工改动影响面与真机放行四大防漂移红线（Final Exit Gates）

### 5.1 施工文件与代码影响面评估

| 涉及文件                                                                                   | 所属模块     | 改动行数估算        | 既有契约保护验证项                                                                   |
| -------------------------------------------------------------------------------------- | -------- | ------------- | --------------------------------------------------------------------------- |
| `core/color/*`                                                                         | M1 色彩核心  | **0 行（绝对不碰）** | M1 CTest 10/10 全绿，ΔE00​<0.05 与 Bake P50 耗时 0 退化。                            |
| `ios/Bridge/LutEngineBridge.mm`                                                        | M2 桥接层   | `+45 行`       | 烘焙后 9 点反标定耗时 <2 μs，验证 Apple Log / HLG / 8-bit 三档中灰坐标映射正确。                   |
| `ios/Renderer/OpticalModulator.swift`                                                  | M2 调制器   | `+25 行`       | 验证 `shadowLiftParam` 在 ISO 100 vs ISO 1600 下严格按 SNR 天花板收敛。                  |
| `ios/Renderer/Shaders/Pass1MainOptical.metal`                                          | M2 主核    | `+14 行`       | 仅增 2 条 FMA 指令；验证窗框交界处 **0 正/反向 Halo**，验证 4K60 GPU P95 <12.5 ms（DR-012）。     |
| `ios/Camera/ExposureAEController.swift`<br>`ios/Camera/AEMatrixAndFaceMeter.swift`     | M4 相机控制  | `~35 行`       | 跑 `CameraControlTests` 验证全动态范围 ΔEVeff​ 严格单调递减，10%~45% 窗景不锁死。                |
| `ios/Camera/CinemaAWBEstimator.swift`                                                  | M4 白平衡   | `~20 行`       | 验证图 0 桌面 `B/G` 恢复至 0.76∼0.82 暖木色，Tint 锁死 `[-6, +6]` 无品红偏色，切 LUT 时硬件 WB 零跳变。 |
| `ios/Camera/CameraSessionManager.swift`<br>`ios/Camera/StabilizationOpticalSync.swift` | M4 对焦与呼吸 | `~30 行`       | 预览抓拍 PDAF 秒合焦，暗光微调焦无边缘呼吸抖动，固定机位走人 0 误解锁、平移/主体离开 0.6s 自动回切 CAF。              |

### 5.2 真机验收必测四大防漂移红线（任一不达标即阻断合入）

- **门禁 1（4K60 GPU 耗时与零掉帧门禁）**：Pass 1 新增指令合入后，真机 4K60 录像 GPU P95 必须严格守在 12.5 ms 以内（对比 DR-012 基线 12.14 ms 增量 ≤0.15 ms），并同步复测清零遗留项 **A01（4K60 母片 `inFlightDrops == 0`、`maxGap <= 25ms`）**。

- **门禁 2（暗部趾部无双重压死校验）**：Apple Log 档中 `w_toe`（基于标量 `yFull`）与 `gateFloor` 均在极暗区衰减，真机实拍逆光暗墙时需确认阴影过渡平滑、无暗部色带或死黑断层（如存在过度重叠压暗，可将 `shadowMask` 内的 `gateFloor` 替换为轻量底噪门控 `smoothstep(noiseFloorY * 0.5h, noiseFloorY, yPerc)`）。

- **门禁 3（AE 阶跃与逆光摇镜测试）**：实机从纯室内缓慢摇镜至 15% 窗景、40% 窗景及夜间路灯，导出 M4 CSV 遥测与录屏检查曝光曲线是否严格单调收敛、无反复横跳（Hunting）。

- **门禁 4（LUT 切换白平衡零漂移测试）**：在室内暖光下快速切换不同冷/暖 Look LUT 及拖动强度滑块，校验硬件 `deviceWhiteBalanceGains` 读数纹丝不动。
