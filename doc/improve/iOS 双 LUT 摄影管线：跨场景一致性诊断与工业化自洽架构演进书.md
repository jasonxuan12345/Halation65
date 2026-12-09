*Note: the links and images in this document may point to external sources. Please review them before opening.*

# iOS 双 LUT 摄影管线：工业标杆对标与自洽架构演进书（v3.1 终极封板定稿）

> **文档状态**：v3.1 工业标杆横向对标 + ARB 四位专家两轮终审补丁全量合入版（**100% CLOSED / GO**）  
> **对齐基线**：《Halation65 iOS 原生 Real-Time LUT 影像引擎技术架构书（v1.2.2）》、《节点 M1~M4 开发指导书》、《项目收尾核对与遗留任务清单》及决议 `DR-005 ~ DR-012`、`ADR-M4-01 ~ ADR-M4-09`  
> **核心演进哲学**：彻底摒弃“围着旧代码打 `if-else` 补丁”的局部思维，直接对标 **Apple iOS 原生 ISP**、**松下 LUMIX S9 (Venus Engine)** 与 **富士 DR 管线** 的工业级第一性原理，用 **“硬件高光保护曝光（ETTR）+ 抗频闪快门量子化铁笼 + 帧同步编码域零 Halo 暗部托底 + 照度/色温先验正交 AWB + 纯静态 3D LUT 逆 EOTF 标定”** 构建跨场景 100% 自洽的影像系统。

---

## 一、 跳出原有代码：先进工业平台（iOS 原生 / 松下 S9 / 富士）到底是怎么做的？

为什么用 iPhone 原生相机或松下 LUMIX S9 随手拍“室内桌面混合光（图 0/1）”和“窗边大光比逆光（图 2/3）”，从来不需要用户调参就能既保住窗外云彩、又让室内木桌温暖通透？因为先进平台在底层遵循了以下 **四大工业级黄金范式**：

### 1.1 动态范围与大光比处理：为什么先进平台不会“保了室内就炸窗外”？

| 平台体系                                                     | 底层物理与算法实现机制（它们是怎么做的？）                                                                                                                                                                                                                                                                                                                                                                | 对 Halation65 的架构启示（我们为什么不能只靠改 AE 阈值？）                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Apple iOS 原生相机**<br>*(Smart HDR / EDR 视频流)*            | **1. 硬件双曝光/多帧融合（Bracketing Fusion）：** 拍照与普通视频流（非 `.custom` 锁死）下，ISP 交错采集长曝光（保室内暗部信噪比）与短曝光（保窗外高光）[Adjust HDR camera settings on iPhone - Apple Support (IN)](https://www.google.com/url?q=https%3A%2F%2Fsupport.apple.com%2Fen-in%2Fguide%2Fiphone%2Fiph2cafe2ebc%2Fios)。<br>**2. 语义与局部色调映射（LTM Grid）：** ISP 硬件内置边缘保持导向滤波（Guided Filter）与双边网格（Bilateral Grid），在空间上将窗外区域独立压暗、室内区域独立提亮。 | 一旦为了专业视频闭环调用了 `setExposureModeCustom`，iOS 底层的自动多帧括号融合就被旁路，退化为**单帧物理传感器直出**。此时若没有后置的动态范围扩展层，单帧光比必然崩盘。                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| **松下 LUMIX S9**<br>*(REAL TIME LUT + `i.Dynamic Range`)* | **1. 12/14-bit V-Log 宽容度 + 高光加权测光：** S9 在视频模式下采用 12-bit 读出，测光系统严守高光不削波（宁可全局欠曝 $1.0 \sim 1.5\text{\ EV}$ 抓回窗外细节）[Panasonic Lumix DC-S9 in-depth review \                                                                                                                                                                                                                              | DPReview]([https://www.dpreview.com/reviews/panasonic-s9-in-depth-review/](https://www.google.com/url?q=https%3A%2F%2Fwww.dpreview.com%2Freviews%2Fpanasonic-s9-in-depth-review%2F))。<br>**2. `i.Dynamic Range`（智能动态范围控制）：** 在进入用户挂载的双 LUT（My Photo Style）**之前**，Venus 引擎根据当帧硬件欠曝量，在暗部与低中间调施加一条**受实时 ISO 噪底限制的平滑托底曲线**，将暗部拉回正常明度，而高光保持硬件欠曝后的丰富层次 [Combining LUTs for a More Neutral Cinematic Look? : r/Lumix](https://www.google.com/url?q=https%3A%2F%2Fwww.reddit.com%2Fr%2FLumix%2Fcomments%2F1t9bgsx%2Fcombining_luts_for_a_more_neutral_cinematic_look%2F)。 |
| **富士 X-Processor 5**<br>*(DR200% / DR400%)*              | **硬件欠曝 1~2 档 + 像素自身单调暗部托底曲线：** 开启 DR200%/400% 时，相机硬件强制降低 $1 \sim 2\text{\ EV}$ 曝光量以留出高光余量，随后在 ISP 曲线阶段仅对中灰以下的像素做单调非线性提亮（完全不依赖低频模糊图，因此 **100% 零窗框 Halo 伪影**）。                                                                                                                                                                                                                         | 用像素自身感知亮度 `yPerc` 驱动暗部托底（富士模式），配合我们已有的 `applyInverseLTM` 恢复局部中频微反差，既能跑进 4K60 $0.12\text{\ ms}$ 预算，又彻底根除正/反向 Halo！                                                                                                                                                                                                                                                                                                                                                                                                                                                 |

---

### 1.2 双 LUT 架构与色彩管理：松下 S9 是如何做到“套任何 LUT 都不崩”的？

在松下 LUMIX S9 中，用户可以在 `My Photo Style` 里自由组合两个 LUT（Slot 1 Base LUT + Slot 2 Look LUT，各自支持 10% ∼ 100% 透明度调节）。松下之所以能保证同一个双 LUT 配方在户外、室内、夜景下表现完全一致，靠的是两条铁律：

1. **输入域色彩空间自动对齐（Base Photo Style Binding）：**
   - 松下 S9 识别到第一个 LUT 是 V-Log 转换表时，底层工作空间自动切换为 `V-Log / V-Gamut`（18% 中灰精确锚定在 `0.421`）；若识别为标准 Rec.709 风格表，则自动以内置 `Standard / Natural` 软肩曲线为基底。
   - **对比我们的现状：** 我们在 M1 `core/color/` 中已经实现了比松下更先进的 **5 锚点嗅探 + Möbius 亚网格中灰对齐 + OKLab 感知混合 + 夹心肤色保护**。但之前在桥接层反算 LUT 曝光偏移时，漏掉了对输出做 BT.1886 逆 EOTF（$\gamma=2.4$）线性化，且把 HLG 中灰写死成了 `0.5000`（与 M1 `DR-005` 的 BT.2408 基准 `0.37832` 差了 $+0.81\text{\ EV}$）。把这层度量衡对齐，我们的双 LUT 引擎就真正超越了 S9 硬件。
2. **3D LUT 与硬件 AWB 职责彻底正交（Single Source of Truth）：**
   - 松下 S9 的硬件 AWB（含 `AWB` 标准、`AWBc` 冷调、`AWBw` 留暖）在 Sensor RAW 域独立完成白点对齐，**绝不因为用户在下游切换了不同的 Look LUT 而动态跳变硬件白平衡增益**。

---

### 1.3 混合光白平衡（AWB）：先进 ISP 如何解决“桌面挂灯+背光冷墙（图 0 vs 图 1）”？

在图 0 的场景中（下半部是 $3500\text{\ K}$ 暖白屏幕挂灯照亮的木桌，上半部是背光暗部灰墙），Apple iOS 原生 ISP 与现代微单采用了 **贝叶斯照度先验（Illuminance-Prior Bayesian AWB）+ 主光加权**：

1. **主光源照度优先（Key-Light Luminance Weighting）：** 统计白点时，每个网格的投票权重与该网格的真实线性亮度 $Y$ 正相关。受主光源直射的亮部（桌面、纸巾）拥有最高话语权；背光暗部（上方灰墙，主要受漫反射或屏幕微弱冷光影响）权重极低，绝不允许暗部阴影把全图 `blueGain` 顶高 [Day-to-Night Image Synthesis for Training Nighttime Neural ISPs](https://www.google.com/url?q=https%3A%2F%2Fopenaccess.thecvf.com%2Fcontent%2FCVPR2022%2Fpapers%2FPunnappurath_Day-to-Night_Image_Synthesis_for_Training_Nighttime_Neural_ISPs_CVPR_2022_paper.pdf)。
2. **普朗克黑体轨迹非对称钳制（Planckian Locus Duv Clamping）：**
   - **沿黑体轨迹方向（Mired / 色温轴）：** 遵循人眼不完全色适应（Hunt / Bartleson 效应）——在高照度低色温（$\text{EV}_{100} \ge 9.5$，户外落日夕阳）下保留约 50% 金辉；在低照度低色温（$\text{EV}_{100} \le 7.5$，室内暖灯）下保留约 25% ∼ 30% 温馨暖底（松下 `AWBw` 与苹果原生策略）。
   - **垂直黑体轨迹方向（Duv / Tint 绿-品红轴）：** 自然界真实黑体光源（日光、钨丝灯、夕阳）均严格落在普朗克轨迹附近（$\text{Duv} \approx 0$）。在室内弱光下，先进 ISP 会**主动收紧 Tint 修正范围（如 `[-6, +6]`）**，绝不允许为了迁就彩色物体（如粉色键盘、暖木桌）而施加高达 `+24` 的品红增益！
3. **传感器底噪色度抑制（Sub-Black Chroma Suppression）：** 在极暗部（接近传感器 Read Noise 噪底区，$L_{\text{lin}} < 0.02$），由于高 `blueGain` / `redGain` 会将暗电流噪声放大为蓝紫色块（如图 0 显示器黑屏 $B/G = 3.24$），主流 ISP 会在进入调色前将极暗噪底区的色差向编码域等亮度中性灰平滑收敛。

---

### 1.4 自动对焦与呼吸补偿：iOS 原生与微单如何兼顾“抓拍秒合焦”与“录片无果冻”？

1. **相位对焦（PDAF）马达斜率双模切换：** iPhone 镜头的音圈马达（VCM）在硬件上只需 $50 \sim 80\text{\ ms}$ 即可根据 Dual-Pixel 相位差一步到位。苹果提供 `isSmoothAutoFocusEnabled` 专门用于在**视频录制中**限制 VCM 驱动电流斜率以模拟电影跟焦员缓慢拉焦；但在**日常取景寻像与静态抓拍**时必须关闭该限速，否则对焦体感会慢 $2 \sim 3$ 倍。
2. **点触对焦后的 IMU + 视觉双模解锁（Focus Lock Release）：** 当用户点击屏幕触发单次对焦后，系统同时监测 **IMU 陀螺仪角位移积分（检测用户是否转机位换构图）** 与 **对焦框局部特征变化（检测被摄主体是否走开）**，一旦触发立即平滑切回中心连续自动对焦（CAF）。

---

## 二、 终局封板基线与 ARB 专家两轮终审补丁汇总（v3.1 CLOSED / GO）

结合上述工业标杆范式、两轮红蓝对抗以及架构终审委员会（ARB 四位跨界专家）的两轮数值验算，我们将整套演进方案锁定为以下 **四大架构域 + 8 项施工前必打微创补丁（Pre-Flight Patches）**：

### 2.1 四大架构域终局锁死表

| 架构域                                                   | 对标的工业标杆范式                                          | Halation65 v3.1 终局锁死实现方案                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | 达成的核心指标                                                                  |
| ----------------------------------------------------- | -------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| **1. 动态范围扩展**<br>(`Pass1` + `OpticalModulator`)       | **松下 S9 `i.Dynamic Range`** + **富士 `DR200%/400%`** | • **工序位置：** 放在解锐（Desharp）之后、`applyInverseLTM` 与查 `texLut` 之前。<br>• **极暗噪底消色：** `subBlackWeight = smoothstep(noiseFloorY * 0.10h, noiseFloorY * 0.28h, yPerc)`（高感封顶 $Y_{\text{perc}} \le 0.039$，绝不误伤暗墙原色）。<br>• **零 Halo 掩模：** 对齐 $Y_{\text{perc}} = \sqrt{L_{\text{lin}}/16}$ 物理尺度，采用 `shadowMask = (1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight`。<br>• **编码域精确映射：** Apple Log 走带 $\beta=0.00964$ 白雾补偿与色差斜率保持的对数加法；HLG ($\gamma=2.0$) / 8-bit ($\gamma=2.4$) 走 CPU 预计算标量 FMA；叠加 ISO 信噪比天花板（$1.15 \to 0.25\text{\ EV}$）。 | 0 额外纹理采样、0 正/反向窗框 Halo、0 高感半屏褪色、0 暗部发灰、4K60 P95 增量 $\le 0.12\text{\ ms}$ |
| **2. 曝光控制、帧同步与抗频闪**<br>(`ExposureAEController`)       | **松下高光优先测光** + **ISP 帧级同步** + **工频快门铁笼**           | • **单调解锁：** 删除末尾越权的 `smoothMax(floorErrorP50)`，100% 回归 `ADR-M4-01` 原生 `w_pinpoint (p99/p95)` 单调方程（窗景 >5% 自动解锁）。<br>• **帧同步与减曝守恒：** 扩展 `exposureHistory` 表，保证 `keyErrorEV` 与 `effectiveErrorEV` 共享同一 `userExposureBiasEV`（手动减曝时完美约掉不打架），按 `renderPTS` 查表驱动 Shader 提亮。<br>• **抗频闪量子化铁笼：** 50Hz 默认初始化；当 $\text{EV}_{100,\text{median}} < 10.8$ 时，60fps 焊死 `CMTime(1, 100)`，24/30fps 仅允许 `{1/50s, 1/100s}` 离散跳变，禁陀螺仪拉快门。                                                                                                                   | >5% 窗景自动救回高光，手动减曝拍剪影不反顶，0 暴亮闪烁（Zero Flash Pop），彻底根除室内 50Hz 吸顶灯横条纹        |
| **3. 正交白平衡与反标定**<br>(`CinemaAWB` + `LutEngineBridge`) | **iOS 贝叶斯主光 AWB** + **S9 静态 LUT 隔离**               | • **M1 零改动：** `core/color/` 0 行修改；硬件 AWB 100% 不感知 LUT（主光亮度加权 `wLuma` + Tint 锁死 `[-6, +6]`）。<br>• **精确反标定：** 在 `LutEngineBridge.mm` 严格对齐 `DR-005` 逆输入中灰坐标（Apple Log `0.48827` / HLG BT.2408 `0.37832` / 8-bit 二分求根匹配 `cst_transform`），先经 `pow(y, 2.4)` 线性化再算 $\log_2$ + 75% 饱和度 R/G/B 削顶探针。                                                                                                                                                                                                                                             | 彻底解决图 0 桌面偏粉冷与暗墙泛蓝，切 LUT 白平衡零跳变，消除 HLG $+0.81\text{\ EV}$ 标定错配           |
| **4. 敏捷对焦与呼吸协同**<br>(`CameraSessionManager` + `Sync`) | **iOS PDAF 满速阶跃** + **双模解锁 CAF**                   | • 非录态显式置 `isSmoothAutoFocusEnabled = false`；<br>• `lensPosition` 加 `0.006` 死区（Deadband）后进 $\tau = 0.09\text{s}$ 低通滤波；<br>• 移机回切 CAF 强制在 `sessionQueue` 串行执行（在 `isRecording \                                                                                                                                                                                                                                                                                                                                                           | \                                                                        |

---

### 2.2 ARB 四位专家两轮终审拦截的 8 项必打补丁（Pre-Flight Patches 完整闭环表）

| 补丁编号                                     | 发现专家与级别                           | 原方案隐患（为什么上真机会翻车？）                                                                                                                                                                                 | v3.1 终审锁死修正方案                                                                                                                                                                                                                                            |
| ---------------------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Patch 1**<br>`yPerc` 尺度修正              | **专家二 (3A/ISP)**<br>【P0 致命数学 Bug】 | `Pass 0A` 中 $Y_{\text{perc}} = \sqrt{L_{\text{lin}} / 16}$，因此 **18% 中灰只有 `0.106`**，**100% 纯白是 `0.250`**！原版写 `smoothstep(0.08, 0.42, yPerc)` 会导致中灰被提亮 98%、纯白高光被提亮 50%，全图发灰且冲入 HLG 对数段。             | 修正为对齐 $Y_{\text{perc}}$ 真实物理尺度的范围：<br>`shadowMask = (1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight;`<br>（$L_{\text{lin}}=0.02$ 满幅提亮，18% 中灰 `0.106` 处半衰，$L_{\text{lin}}=0.49$ 即中灰上方 $+1.44\text{\ EV}$ 处完全归零，且严格保证 HLG 落在 $E'<0.5$ 纯平方根段内！）  |
| **Patch 2**<br>`DR-005` 中灰对齐与 8-bit 求根   | **专家三 & 专家一**<br>【P0 跨模块契约事故】     | 1) M1 早就在 `DR-005` 中将 HLG 标定改为 BT.2408 基准（$\kappa \approx 3.7741$，18% 中灰对应输入 `0.37832f`），传 `0.5000f` 会凭空多报 $+0.81\text{\ EV}$；<br>2) 8-bit 存在 `DR-005` (`0.40901f`) 与 `DR-010` (`0.48939f`) 口径差异。 | 在 `LutEngineBridge.mm` 中废除盲猜常数：HLG 按 `calib.kappa_scale` 精确反求 `midIn = 0.37832f`；8-bit 直接在初始化时用二分法对 `ApplyIdtPathB_8BitFallback` 求线性输出等于 `0.18f` 的精确根（配 Debug `assert`），100% 代码真值闭环！                                                                     |
| **Patch 3**<br>`exposureHistory` 帧同步     | **专家二 (3A/ISP)**<br>【P0 瞬态暴闪 Bug】 | 1) 若用闭环残差算 `aePullDownEV`，硬件曝光到位后残差归零会导致稳态提亮消失；<br>2) CPU 算出 `aePullDownEV` 当帧立刻提亮 Shader，但 CMOS 硬件减曝滞后 2~3 帧（`syncTime`）才到达，导致摇镜瞬间 2 帧暴亮闪烁（Flash Pop）。                                           | **直接复用并扩展现有的 `exposureHistory` 表：** 每次下发曝光时记录 `stepPullDownEV = max(0, log2(desiredProduct_key / commandedProduct))` 与转换后的 `syncPTS`；渲染每帧时按 `renderPTS` 查表获取已在传感器生效的 `pullDownEV`（冷启动初值 `0.0`），实现硬件压暗与 Shader 提亮同帧 1:1 抵消！                               |
| **Patch 4**<br>Apple Log $\beta$ 白雾补偿与工序 | **专家一 & 专家三**<br>【P1 色彩/渲染缺陷】     | 1) 放在 `applyInverseLTM` 之后会抹平刚恢复的微反差；<br>2) Apple Log 因黑位常数 $\beta = 0.00964$，直接加标量 $\Delta P$ 会在解码后多出 $(2^{\Delta E}-1)\beta$ 加性白雾，导致暗部超调 +51% 且暖木色发白去饱和；<br>3) 底噪消色混向 `yFull` 存在矩阵偏差。           | 1) **移至 `applyInverseLTM` 之前**；<br>2) 底噪消色改为混向编码域自身中性值 `yEnc = dot(rgbEncoded, lumaWeights)`；<br>3) Apple Log 档用 `wToe = smoothstep(0.15h, 0.34h, yEnc)` 抑制低端 $\beta$ 过冲，并对色差 `(rgbEncoded - yEnc)` 乘 `1.0h + deltaP * 1.6h * (1.0h - wToe)` 保住暗部暖木色饱和度。 |
| **Patch 5**<br>呼吸死区与 `sessionQueue` 锁    | **专家一 (iOS 主程)**<br>【P1 并发/抖动隐患】  | 1) `lensPosition` 异步阶梯更新在 $\tau=0.08\text{s}$ 下有微抖；<br>2) CAF 回切若不在 `sessionQueue` 执行会引发硬件锁竞争，且缺录制/手动锁死保护。                                                                                        | 1) `lensPosition` 进 $\tau=0.09\text{s}$ 低通前加 `0.006` 变化死区（Deadband）；<br>2) CAF 回切强制派发 `sessionQueue`，且在 `isRecording \                                                                                                                                   |
| **Patch 6**<br>`subBlackWeight` 高感防褪色    | **专家三 (色彩科学)**<br>【P0 高感半屏黑白陷阱】   | `noiseFloorY` 在室内高 ISO 下会涨到 `0.14`。原版写 `noiseFloorY * 1.10h = 0.154` 超过了 18% 中灰（`0.106`），会将图 0 的暗墙（`yPerc=0.056`）100% 抽成黑白死灰并掐死暗部提亮！                                                              | 将消色门限系数从 `(0.35h, 1.10h)` 收敛为 **`(0.10h, 0.28h)`**：即使 `noiseFloorY = 0.14`，消色上界也严格封顶在 `yPerc = 0.039`（$L_{\text{lin}} \approx 0.024$），显示器黑屏（`0.008`）100% 消蓝，而暗墙与深木桌 100% 保住原色！                                                                           |
| **Patch 7**<br>手动 EV 补偿防打架               | **专家二 (3A/ISP)**<br>【P0 交互打架 Bug】 | 当用户在平光下手动拉低 `userExposureBiasEV`（如 `-1.5 EV`）想拍低调剪影时，若 `keyErrorEV` 未同步加上该偏置，`stepPullDownEV` 会误以为是高光压暗而把暗部反顶回来 `+1.1 EV`！                                                                        | 强制保证 `keyErrorEV` 与 `effectiveErrorEV` **共享完全相同的 `userExposureBiasEV + lutBiasEV`**：计算比值 `desiredKeyProduct / commandedProduct` 时分子分母同乘 $2^{\text{bias}}$ 完美约掉，`stepPullDownEV` 严格只度量高光比中灰额外多压的档数！                                                       |
| **Patch 8**<br>50Hz 吸顶灯快门量子化铁笼           | **专家一 & 专家二**<br>【P0 室内横条纹根治】     | 逆光解锁后 AE 更积极压曝光；室内拍吸顶灯触及 `minISO` 或触发陀螺仪 `>0.6 rad/s` 时，快门一旦跌破 `1/100s`（或落入 `.hz60` 的 `1/120s`），在 60fps 下必出严重明暗横条纹。                                                                               | **抗频闪量子化快门铁笼：** 默认锁 `.hz50`；废除陀螺仪连续拉快门；当全图中位数照度 $\text{EV}_{100,\text{median}} < 10.8$ 时，50Hz 60fps 快门 **100% 焊死 `CMTime(1, 100)`（10.000ms）**，24/30fps 仅允许在 `{CMTime(1, 50), CMTime(1, 100)}` 离散切换！                                                      |

---

## 三、 现状痛点定量诊断（实拍样张像素级测算留档）

### 3.1 痛点一：混合光场景色彩撕裂与暗部过沉（图 0 App vs 图 1 iPhone 原生）

| 画面相同区域 (ROI)     | 图 0 (App 截帧) $\text{LinY}$ | 图 1 (iPhone 原生) $\text{LinY}$ | 亮度差异                      | 图 0 色偏 $(R/G, B/G)$     | 图 1 色偏 $(R/G, B/G)$      | 代码根因定位                                                                     |
| ---------------- | -------------------------- | ----------------------------- | ------------------------- | ----------------------- | ------------------------ | -------------------------------------------------------------------------- |
| **上方背景墙面（背光暗部）** | `0.0501`                   | `0.1903`                      | **App 暗 3.8 倍 (-1.9 EV)** | `(0.54, 1.33)` **偏青蓝**  | `(0.80, 1.11)` 自然中性      | `c4074b4` 新增 `evAdaptiveBiasEV (-0.45 EV)` 主动压暗 + 暗墙篡夺 AWB 白点拉高 `blueGain` |
| **显示器黑屏（极暗部）**   | `0.0010`                   | `0.0096`                      | **App 暗 9.6 倍 (-3.2 EV)** | `(0.54, 3.24)` **死黑泛蓝** | `(0.47, 1.34)` 柔和灰黑      | 传感器底噪区未做色度门控，被高 `blueGain` 放大                                              |
| **不锈钢水杯（中间调）**   | `0.1095`                   | `0.2264`                      | **App 暗 2.1 倍 (-1.0 EV)** | `(1.01, 0.98)` 纯死灰      | `(1.11, 0.76)` 保留环境暖调    | `CinemaAWB` 82% 校正率过猛，抽干了室内基础暖意                                            |
| **木质桌面（挂灯主光区）**  | `0.5521`                   | `0.3914`                      | **App 亮 1.4 倍 (+0.5 EV)** | `(1.14, 0.94)` **偏冷粉白** | `(1.16, 0.76)` **真实暖木色** | `c9f7ad7` 在弱光下将 Tint 放宽至 `[-4, +24]`，引入严重品红偏色                              |
| **粉色键盘（亮部高饱和）**  | `0.4513`                   | `0.4236`                      | 基本一致 (+0.1 EV)            | `(1.45, 1.14)` **偏冷品红** | `(1.42, 0.94)` 暖珊瑚粉      | 正向大 Tint 压低绿通道，使暖粉向冷品红偏转                                                   |

### 3.2 痛点二：大光比逆光场景窗外过曝死白（图 2 窗帘、图 3 猫吊床）

- **实测分位数：**
  - **图 2（窗帘逆光）：** $L_{p50} = 0.0164\ (-5.93\text{\ EV})$，$L_{p75} = 0.2780\ (-1.85\text{\ EV})$，$L_{p95} = 0.8632$，$L_{p98} = 0.8909$。
  - **图 3（猫吊床逆光）：** $L_{p50} = 0.0206\ (-5.60\text{\ EV})$，$L_{p75} = 0.7233\ (-0.47\text{\ EV})$，$L_{p95} = 0.8604$，$L_{p98} = 0.8733$。
- **死锁根因：** 室内暗部面积占比约 55% 导致 $L_{p50} < 0.032$；现有代码在误差合成末尾无条件执行了 `smoothMax(..., floorErrorP50)`，导致原本只该在点光源（$w_{\text{pinpoint}}$）下生效的夜景底线强行拦截了高光保护；同时 $32 \times 18$ 矩阵测光将偏离中位数 $> 2.2\text{\ EV}$ 的窗外高光当成离群点剔除。

---

## 四、 v3.1 终局自洽工程实现详单（含全部 8 项专家补丁，可直接合入）

### 4.1 模块一：帧同步、零 Halo、高感防褪色、抗 $\beta$ 白雾的动态范围扩展（Patch 1, 4, 6）

#### 1. CPU 侧（`OpticalModulator.swift`）：接收经 `exposureHistory` 帧同步后的 `activePullDownEV`

```swift
// ios/Renderer/OpticalModulator.swift
/// 计算当前渲染帧 (已按 renderPTS 从 exposureHistory 查表对齐) 的编码域暗部托底参数
func computeShadowLiftUniform(
    activePullDownEV: Float,
    currentISO: Float,
    baseplateMode: IdtBaseplateMode
) -> Float {
    guard activePullDownEV > 0.04 else { return 0.0 }

    // 1. ISO 感知信噪比天花板 (SNR Ceiling):
    // 低感 (ISO <= 160，如白天逆光窗景) 允许最高 +1.15 EV 提亮；
    // 高感 (ISO >= 800，如室内弱光/夜景) 平滑收敛至 +0.25 EV，绝不放大单帧底噪与彩噪
    let isoT = simd_smoothstep(160.0, 800.0, currentISO)
    let maxAllowedLiftEV: Float = simd_mix(1.15, 0.25, isoT)

    // 2. 按当前帧已在传感器生效的下压量的 75% 补偿暗部，并受 SNR 天花板钳制
    let targetLiftEV = min(activePullDownEV * 0.75, maxAllowedLiftEV)

    // 3. 按采集底片模式预折算为编码域直接可用的标量系数 (0 GPU 超越函数):
    switch baseplateMode {
    case .master10BitAppleLog:
        // Apple Log 对数区斜率 gamma = 0.08550479
        return 0.08550479 * targetLiftEV
    case .master10BitHlg:
        // Patch 1 已确保 shadowMask 严格落在 yPerc < 0.175 (即 HLG E' < 0.5 精确平方根段 gamma_eff = 2.0)
        return powf(2.0, targetLiftEV / 2.0) - 1.0
    case .arctic8Bit709:
        // 8-bit 严格对齐 M1 DR-008/DR-010 的 BT.1886 gamma_eff = 2.4
        return powf(2.0, targetLiftEV / 2.4) - 1.0
    }
}
```

#### 2. GPU 侧（`Pass1MainOptical.metal`）：高感安全消色 + 精准 `yPerc` 尺度 + 抵消 Apple Log $\beta$ 白雾

```metal
// ios/Renderer/Shaders/Pass1MainOptical.metal
// 【Patch 4 精确工序位置】：位于解锐 (Desharp) 之后、applyInverseLTM 与 Pre-LUT 暗角、texLut 查表之前！
// 此时 rgbEncoded 为归一化编码域信号，yPerc = sqrt(clamp(L_lin, 0, 16) / 16) (18%中灰精确为 0.106h)

// 1. 【Patch 6】极暗部传感器物理底噪消色门控 (系数严格收敛为 0.10h ~ 0.28h)
//    即使高感下 noiseFloorY 涨至 0.14，消色上界也严格封顶在 yPerc = 0.039 (L_lin ≈ 0.024)：
//    显示器黑屏 (yPerc=0.008) 100% 干净消蓝，而暗墙 (yPerc=0.056) 与 18% 中灰 (0.106) 100% 保住原色！
half3 lumaCoeffs = (kFC_BaseplateMode == 1)
    ? half3(0.2126h, 0.7152h, 0.0722h)  // Tier B: BT.709
    : half3(0.2627h, 0.6780h, 0.0593h); // Tier S/A: BT.2020
half yEnc = dot(rgbEncoded, lumaCoeffs);
half subBlackWeight = smoothstep(half(uniforms.noiseFloorY) * 0.10h,
                                 half(uniforms.noiseFloorY) * 0.28h,
                                 yPerc);
rgbEncoded = mix(half3(yEnc), rgbEncoded, subBlackWeight);

// 2. 【Patch 1】对齐 yPerc = sqrt(L_lin/16) 真实物理尺度的零 Halo 编码域暗部托底
//    yPerc = 0.035 (L_lin ≈ 0.02) 以下满幅提亮；yPerc = 0.106 (18%中灰) 处平滑半衰；
//    yPerc = 0.175 (L_lin ≈ 0.49，中灰上方 +1.44 EV) 完全归零！
half shadowMask = (1.0h - smoothstep(0.035h, 0.175h, yPerc)) * subBlackWeight;
half liftParam  = half(uniforms.shadowLiftParam);

if (kFC_BaseplateMode == 2) {
    // 【Tier S: Apple Log 10-bit · Patch 4 抗 beta=0.00964 加性白雾与色度保持】
    half wToe   = smoothstep(0.15h, 0.34h, yEnc);
    half deltaP = liftParam * shadowMask * wToe;
    half3 chromaDiff = rgbEncoded - yEnc;
    // 补偿极暗部因线性偏置常数 beta 引起的对数斜率变陡与白雾去饱和，保住暗部暖木色浓度
    half chromaComp  = 1.0h + deltaP * (1.6h * (1.0h - wToe));
    rgbEncoded = clamp(half3(yEnc + deltaP) + chromaDiff * chromaComp, half3(0.0h), half3(1.0h));
} else {
    // 【Tier A: HLG 10-bit (yPerc < 0.175 严格落在 E' < 0.5 平方根段，数学精确！) / Tier B: 8-bit BT.1886】
    rgbEncoded = min(rgbEncoded + rgbEncoded * (liftParam * shadowMask), half3(1.0h));
}

// 3. 紧接着执行 applyInverseLTM(...)，利用 (yPerc - muBase) 自然恢复提亮后暗部的局部立体纹理！
```

---

### 4.2 模块二：曝光控制（AE）单调方程、手动 EV 守恒同步与 50Hz 快门量子化铁笼（Patch 3, 7, 8）

#### 1. 回归 `ADR-M4-01` 原生单调方程 + 大面积高光不剔除

- 在 `AEMatrixAndFaceMeter.swift` 中，当高于 `med_logY + 2.2 EV` 的亮格子占比 `brightCellRatio > 0.08` 时，关闭正向离群指数衰减。
- 在 `ExposureAEController.swift` 中，删除末尾无条件的 `smoothMax(rawError, floorErrorP50)`，让 $\Delta EV_{\text{floor}}$ 严格只受点光源权重 $w_{\text{pinpoint}} = \mathrm{smoothstep}(1.5, 3.0, \log_2(L_{p99}/L_{p95}))$ 门控（窗景面积 > 5% 时 $w_{\text{pinpoint}} \to 0$，自动解开逆光死锁；< 5% 的小台灯/路灯保持 $w_{\text{pinpoint}} = 1.0$ 保护室内暗部）。
- 将 `evAdaptiveBiasEV` 的介入起点从 `EV100 = 7.5` 下移至 `4.5`，最大压暗由 `-0.45 EV` 收敛至 `-0.15 EV`。

#### 2. 扩展 `exposureHistory` 实现零暴闪帧同步与手动减曝守恒（Patch 3 & Patch 7）

```swift
// ios/Camera/ExposureAEController.swift
struct ExposureHistoryEntry {
    let pts: Double          // 经 CMSyncConvertTime 转至 sessionClock 的硬件生效时间戳
    let product: Double      // 硬件实际 clamp 后的 exposureDuration.seconds * Double(iso)
    let pullDownEV: Float    // 该帧硬件实际替高光承担的下压量 (供 Pass 1 按 renderPTS 查表同步提亮)
}

// 冷启动初值显式置 0.0
private var currentPullDownEV: Float = 0.0

// 1. 【Patch 7 铁律】：keyErrorEV 与 effectiveErrorEV 必须共享完全相同的 userExposureBiasEV 与 lutBiasEV！
//    这样当用户手动拉低 EV 补偿 (如 -1.5 EV 想拍暗调剪影) 时，desiredKeyProduct 与 commandedProduct
//    同乘 2^(-1.5) 在比值中 100% 约掉，stepPullDownEV == 0.0，绝不把用户想要的暗调反顶成灰片！
let totalUserAndLutBiasEV = userExposureBiasEV + lutHeadroomBiasEV
let biasedKeyErrorEV       = rawKeyErrorEV + totalUserAndLutBiasEV
let biasedEffectiveErrorEV = rawEffectiveErrorEV + totalUserAndLutBiasEV

let frameProduct = exposureProduct(at: histPTS.seconds)
let desiredKeyProduct   = frameProduct * exp2(Double(biasedKeyErrorEV))
let desiredFinalProduct = frameProduct * exp2(Double(biasedEffectiveErrorEV))

// 2. 在 tickFrame 执行 smoothStep (或非 smooth 直接步进) 得到本次下发的 commandedProduct 时:
//    stepPullDownEV 严格只度量“高光保护比用户当前设定的中灰目标额外多压了多少档”
let stepPullDownEV = max(0.0, Float(log2(max(desiredKeyProduct, 1e-9) / max(commandedProduct, 1e-9))))
self.currentPullDownEV = stepPullDownEV

// 3. 在 CameraSessionManager 的 setExposureModeCustom 回调中 (无论是否开启 smoothMode 均统一入表):
//    • 读取真实的 device.exposureDuration.seconds * Double(device.iso) 作为 actualProduct
//    • 若 syncTime 有效则转 sessionClock；若偶发 .invalid 则用 nowSessionPTS + 0.050s 兜底
//    • 插入 exposureHistory 并始终保持按 pts 升序 (上限 16 条)
func activePullDownEV(at renderPTS: Double) -> Float {
    for entry in exposureHistory.reversed() where entry.pts <= renderPTS {
        return entry.pullDownEV
    }
    return currentPullDownEV
}
```

#### 3. 抗 50Hz 吸顶灯频闪“快门量子化铁笼”（Patch 8 终局落地）

为彻底防止逆光解锁后在室内拍 50Hz 吸顶灯（100Hz 光强脉动）因触及 `minISO` 或摇镜而缩短快门引发滚动横条纹（Banding），在 `AEShutterPolicy` 中实施硬性铁笼约束：

1. **区域工频默认锁死：** 默认（及中国/欧洲 50Hz 电网区）强制初始化 `antiFlickerMode = .hz50`（严禁落入 `.hz60` 的 `1/48s` 或 `1/120s`）。
2. **废除陀螺仪连续拉快门：** 彻底移除“陀螺仪 $\Vert \boldsymbol{\omega}\Vert > 0.6\text{\ rad/s}$ 平滑抬升快门下限”的逻辑，防抖由硬件 OIS 与 `.standard` EIS 承担，绝不破坏工频同步积分周期。
3. **室内照度量子化铁笼（$\text{EV}_{100,\text{median}} < 10.8$）：**  
   利用直方图全图中位数 $L_{p50}$ 与当前曝光参数计算真实场景中位数照度 $\text{EV}_{100,\text{median}}$。只要 $\text{EV}_{100,\text{median}} < 10.8$（代表处于室内或非阳光直射户外）：
   - **50Hz + 60fps 档：** 快门时间 **100% 焊死在精确有理数 `CMTime(value: 1, timescale: 100)`（`10.000 ms`）**，仅调节 ISO；
   - **50Hz + 24/30fps 档：** 快门时间 **仅允许在 `{ CMTime(value: 1, timescale: 50), CMTime(value: 1, timescale: 100) }` 两个精确工频整周期档位间离散切换**（带 $0.35\text{\ EV}$ 滞回防跳），**严禁因局部 1% 吸顶灯芯过曝而在 `minISO` 下将快门缩短至 `< 1/100s` 的非周期区间**！
   - 仅当 $\text{EV}_{100,\text{median}} \ge 10.8$（确认为纯正户外强日光）且 ISO 触及 `minISO` 时，才解开铁笼允许快门连续缩短并触发外置 ND 滤镜提示。

---

### 4.3 模块三：正交白平衡与对齐 `DR-005` 的 `LutEngineBridge.mm` 线性反标定（Patch 2）

#### 1. 明确硬件 AWB 与 `IlluminanceCCTGate` 的正交分工语义

- **硬件层（`CinemaAWBEstimator.swift`）：** 负责**场景环境光留暖与主光对齐**（完全不知道下游挂了什么 LUT）：
  - 引入主光亮度权重 `wLuma = simd_smoothstep(0.015, 0.22, cell.linearY)`，让受挂灯直射的桌面主导白点，背光暗墙权重自动衰减；
  - Mired 色温轴按 $(\text{EV}_{100}, \text{CCT})$ 平滑决定留暖比例：室内暖光（$\text{EV}_{100} \le 7.5$）校正 74%（保留 26% **物理暖木色底蕴**），户外高照度夕阳（$\text{EV}_{100} \ge 9.5$）校正 50%（保留 50% 落日金辉）；
  - Duv / Tint 轴全天候严格钳制在 **`[-6.0, +6.0]`**（废除弱光放宽至 `+24` 的逻辑）。
- **LUT 烘焙层（`IlluminanceCCTGate` + M1 `ApplyDualIlluminantWarmDamp`）：** 仅负责**当用户额外加载了强暖调 Look LUT（$\Delta a > 0, \Delta b > 0$）时，在低照度暖光下对 Look LUT 新增的暗部暖偏移做最高 30% 的阻尼**（若加载中性 LUT 则 $\Delta a = 0$，完全不动作，绝不抽干硬件 AWB 留下的 26% 环境暖底）。

#### 2. `ios/Bridge/LutEngineBridge.mm`：严格对齐 `DR-005` 与代码真值求根的线性反标定（Patch 2）

```cpp
// ios/Bridge/LutEngineBridge.mm
// 【Patch 2 铁律】：严禁硬编码猜数！直接对齐 DR-005 标定常数并对 8-bit 路径执行二分法精确求根，
// 确保无论 ColorCalibrationConfig 如何配置，输入坐标 100% 对应 M1 场景线性 0.18f 中灰！

static inline float solveExact8BitMidGrayInput(const lut_engine::color::ColorCalibrationConfig& calib) {
    // 利用路径 B 单调性，12 次二分迭代即可在 < 0.1 us 内求得使线性输出精确等于 0.18f 的输入码值
    // (无论底层遵循 DR-005 的 0.409008f 还是 DR-010 的 0.48939f，均实现 100% 自动兼容零误差)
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
        // Apple Log White Paper: R=0.18 -> P = 0.48827246f; R=2.04 (+3.5 EV) -> P = 0.7803f
        outMidIn = 0.488272f;
        outHiIn  = 0.780300f;
    } else if (idtMode == lut_engine::color::IdtBaseplateMode::kMaster10BitHlg) {
        // 严格对齐 DECISIONS.md DR-005 BT.2408 基准 (kappa_scale = 3.7741, E'=0.75 -> 1.0):
        // R = 0.18 -> E = 0.18 / calib.kappa_scale = 0.047693 -> E' = sqrt(3 * E) = 0.37826f (绝非 0.5000f!)
        float eMid = 0.18f / std::max(calib.kappa_scale, 1e-4f);
        outMidIn = (eMid <= 1.0f / 12.0f) ? std::sqrt(3.0f * eMid) : 0.37832f;
        outHiIn  = 0.75000f; // BT.2408 100% 漫反射白基准点
    } else {
        // Tier B 8-bit: 直接通过 M1 真实函数二分反求 0.18 中灰根，消除文档口径歧义
        outMidIn = solveExact8BitMidGrayInput(calib);
        outHiIn  = 0.85000f;
    }
}
```

随后对采样出的 `BakedLut33` 结果先执行 `std::pow(std::max(v, 0.0f), 2.4f)` 还原到显示线性域，再计算 `midtoneBiasEV` 与包含 R/G/B 75% 高饱和探针的 `headroomBiasEV`。

---

### 4.4 模块四：对焦提速、带死区呼吸滤波与 `sessionQueue` 安全回切 CAF（Patch 5）

1. **非录态释放 VCM 满速对焦：** 在 `CameraSessionManager.swift` 中，非录制态强制设 `device.isSmoothAutoFocusEnabled = false`，录制态设 `true`。

2. **`lensPosition` 死区 + $\tau = 0.09\text{s}$ 低通滤波（`StabilizationOpticalSync.swift`）：**
   
   ```swift
   // ios/Camera/StabilizationOpticalSync.swift
   // 【Patch 5.1】：过滤 lensPosition KVO 30~60Hz 异步阶梯量化微抖
   let rawLensPos = frameDevice.lensPosition
   if abs(rawLensPos - lastAcceptedLensPos) >= 0.006 {
      lastAcceptedLensPos = rawLensPos
   }
   // 一阶低通 tau = 0.09s (比原 0.25s 快 2.8 倍，且无微调焦边缘果冻抽动)
   let alpha = Float(dt / (0.09 + dt))
   smoothedLensPos += alpha * (lastAcceptedLensPos - smoothedLensPos)
   ```

3. **强制运行于 `sessionQueue` 的双模 + 视觉兜底 CAF 回切（`CameraSessionManager.swift`）：**
   
   - **触发条件：** 点触单次 `.autoFocus` 合焦完成 $> 0.6\text{s}$ 后，满足：  
     shouldReturnToCAF = (θ_(accum) > 12° ∧ Δ_(center) > 15%) ∨ (Δ_(center) > 38% 持续 0.6s)
   - **线程与状态机护栏（Patch 5.2）：**
     - 在 `isRecording == true || isUserAEAFLocked == true`（录制中或用户长按锁死 AE/AF）时**硬屏蔽自动回切**；
     - 触发解锁时，必须派发至唯一的硬件写队列 `sessionQueue.async` 调用 `device.lockForConfiguration()`，显式置 `device.isSubjectAreaChangeMonitoringEnabled = false`，将 `focusPointOfInterest` 复位至 `(0.5, 0.5)` 并切回 `.continuousAutoFocus`。

---

## 五、 终局验收方案（合并遗留项 A01 为“Build V3.1 终局验收包”）

按 ARB 委员会建议，将上述改动与《项目收尾核对与遗留任务清单》中的 P0 遗留项 **A01** 合并打包，一次性完成以下 5 项真机硬性门禁核验：

- [ ] **门禁 1（4K60 60 秒长录 GPU P95 与 A01 清零）**：真机 4K60 连续录制 60 秒，验证 GPU P95 $\le 12.5\text{\ ms}$（对比 DR-012 基线 $12.14\text{\ ms}$ 增量 $\le 0.12\text{\ ms}$），且母片 `inFlightDrops == 0`、`maxGap <= 25ms`（正式关闭 A01）。
- [ ] **门禁 2（图 0 vs 图 1 桌面混合光与高感暗墙复测）**：固定同一屏幕挂灯桌面机位，验证上方背光墙面色偏回落至 $B/G \in [1.05, 1.15]$ 且高 ISO 下暗墙不褪色为黑白灰（验证 Patch 6 `subBlackWeight` 上界 $\le 0.039$），显示器黑屏无蓝噪，木桌面恢复 $B/G \in [0.76, 0.82]$ 温暖木色，粉色键盘无冷品红偏转。
- [ ] **门禁 3（图 2 / 图 3 逆光窗景、摇镜零暴闪与手动减曝测试）**：从纯室内缓慢摇镜至 15% 窗景、40% 窗景及夜间路灯，导出 M4 CSV 遥测，确认窗外高光不爆、窗框交界 **0 正/反向 Halo**、摇镜过渡 **0 暴亮闪烁（Zero Flash Pop）**；在平光下手动拉低 EV 滑块至 `-1.5 EV`，验证 `stepPullDownEV == 0.0`，暗调剪影不被反顶发灰（验证 Patch 7）。
- [ ] **门禁 4（室内 50Hz 吸顶灯 60fps 零横条纹测试）**：在室内对准各类 50Hz LED 吸顶灯/灯带开启 1080p60 与 4K60 晃动机身及贴近灯罩，确认 $\text{EV}_{100,\text{median}} < 10.8$ 下快门焊死 `1/100s`（`10.000 ms`），全程 **0 明暗滚动横条纹**（验证 Patch 8）。
- [ ] **门禁 5（LUT 切换白平衡零漂移与抓拍秒合焦测试）**：室内暖光下高频切换冷/暖 Look LUT 验证 `deviceWhiteBalanceGains` 读数零跳变；远近交替点击物体抓拍，验证 PDAF 阶跃响应干脆、移机 $15^\circ$ 或平移换景后 $0.6\text{s}$ 自动回切 CAF。

## Sources

- [Panasonic Lumix DC-S9 in-depth review | DPReview](https://www.google.com/url?q=https%3A%2F%2Fwww.dpreview.com%2Freviews%2Fpanasonic-s9-in-depth-review%2F)
- [Adjust HDR camera settings on iPhone - Apple Support (IN)](https://www.google.com/url?q=https%3A%2F%2Fsupport.apple.com%2Fen-in%2Fguide%2Fiphone%2Fiph2cafe2ebc%2Fios)
- [Combining LUTs for a More Neutral Cinematic Look? : r/Lumix](https://www.google.com/url?q=https%3A%2F%2Fwww.reddit.com%2Fr%2FLumix%2Fcomments%2F1t9bgsx%2Fcombining_luts_for_a_more_neutral_cinematic_look%2F)
- [Day-to-Night Image Synthesis for Training Nighttime Neural ISPs](https://www.google.com/url?q=https%3A%2F%2Fopenaccess.thecvf.com%2Fcontent%2FCVPR2022%2Fpapers%2FPunnappurath_Day-to-Night_Image_Synthesis_for_Training_Nighttime_Neural_ISPs_CVPR_2022_paper.pdf)
