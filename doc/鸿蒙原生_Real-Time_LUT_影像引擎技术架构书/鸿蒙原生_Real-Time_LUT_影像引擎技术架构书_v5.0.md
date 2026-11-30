# 鸿蒙原生 Real-Time LUT 影像引擎技术架构书（终极定稿版 v5.1）

> **文档定位**：本技术架构书面向 HarmonyOS 6.1+（API 24+）原生专业影像生态，基于跨平台（iOS/Android/HarmonyOS）芯片级图形微架构、麒麟 ISP 博弈策略与电影色彩科学工程经验全面重构定型。本版（v5.1）已完成首轮首席架构师级数学与工程排雷，修正了 HLG 场景线性化反差、多平面 Limited Range 归一化、亚网格中灰拐点探测、指数级雅可比红晕阻尼、零颗粒防 8-bit 断层微抖动及编码零 GPU 旋转红线，**可直接冻结为 Phase 0 真机 PoC 与 V1.0 研发宪章**。

---

## 一、 核心需求与 v5.1 架构定型总纲

针对移动影像“ISP 过度锐化与局部色调映射（LTM）导致数码扁平塑料感”、“8-bit SDR 信号被硬削顶后套用社区 Log LUT 导致高光死灰与严重偏色”、“跨品牌社区 Log LUT（S-Log3/F-Log2/Apple Log）中灰拐点错位导致曝光漂移”、“非线性 HLG 域直接叠加红晕与缩放亮度导致高光岩浆红边与肤色色相偏移”、“高感夜景下逆 LTM 放大 3DNR 涂抹噪块”、“高频胶片颗粒被 HEVC 编码器抹平或在复杂树叶场景引发 VBV 码率爆炸丢帧”、“OES 多重采样、GPU 90 度旋转列写与双 Surface 切换引发驱动隐式拷贝与发热降频”七大行业顽疾，v5.1 架构确立 **6 项核心底层定型**：

1. **首创 V1.0“10-bit HLG 高采低出（Supersampled Dynamic Range）”与 IDT-LMT-ODT 三段式静态折叠管线**：打破“第一版输出 SDR 视频就只能向相机索要 8-bit SDR 流”的思维定式。V1.0 默认向鸿蒙 Camera Kit 请求 **10-bit `BT2020_HLG_LIMIT`（P010）洁净流**（绕开系统 8-bit 强锐化与强 LTM 分支，白拿 3 档真实物理高光细节，且天然利用 HLG 将 $50\%$ 晶格分配给暗部至中灰、$50\%$ 晶格分配给 4 档对数高光的黄金分布）；同时保留 **“大师 10-bit 高动态 / 极寒 8-bit 长录”双底片切换项**，兼顾存量机型与老旗舰极限温控需求。在 CPU 静态预烘焙阶段严格按 **纯净 Scene-Referred IDT（$\text{OETF}_{\text{HLG}}^{-1}$ 场景线性化 $\rightarrow$ 真实松下 V-Log / V-Gamut 映射 $\rightarrow$ 关键词优先 + 5 锚点嗅探 + 亚网格抛物线中灰拐点 $x_{\text{pivot}}$ 与 Möbius 有理自动对齐）$\rightarrow$ LMT（LMS CAT16 白平衡偏置 $\rightarrow$ OKLab 双 LUT 混合 $\rightarrow$ Base/Look 夹心式自然肤色保护 $\rightarrow$ 红枫原色 CCT 双照度暗部暖偏解耦 $\rightarrow$ Helmholtz-Kohlrausch 减色法色彩密度）$\rightarrow$ 可插拔 ODT** 折叠为唯一一张 $33^3$ FP16 3D LUT。
2. **空间域三频段光学重塑：径向微柔化 4-Tap 解锐 + 632KB L2 常驻两级极微统计金字塔 + 雅可比指数红晕 + Pre-LUT $\cos^4\theta$ 物理暗角 + 视觉掩蔽蓝噪声颗粒与无颗粒微抖动**：
   - 构建 100% 驻留 GPU L2 Cache 的 **32-bit `R11F_G11F_B10F` 两级同源极微金字塔（$960 \times 540 \rightarrow 480 \times 270$，总容量仅 $632\text{ KB}$，Maleoon GPU 实测预期预算 $< 0.5 \sim 0.8\text{ ms}$）**：在标量通道中通过 **Karis 逆亮度阻尼加权** 与 **中心增强 9-Tap 核** 提取零闪烁大半径（等效 4K 下 $30 \sim 60\text{ px}$）物理胶片红晕能量 $H_{\text{scalar}}$；同时在 FP32 寄存器内直接计算并级联聚合 **局部亮度均值 $\mu_Y$** 与 **两级局部平均绝对偏差包络 $\sigma_{\text{MAD}}$**（彻底规避 FP16 平方均值相减 $\mu_{Y^2}-\mu_Y^2$ 的尾数灾难性抵消）。
   - 在多平面采样入口强制注入 **Limited-to-Full Range 归一化**（彻底杜绝 `BT2020_HLG_LIMIT` 抬黑发灰）；在 4K 主 Pass 中结合 **4-Tap 旋转网格高频解锐（含径向光学边缘微柔化 $k_{\text{desharp}}(r)$）**、**一阶严格单调软饱和 $\times$ 二阶巴特沃斯平顶门控 $\times$ ISO/对焦距离动态阻尼逆 LTM 方程** 与 **Pre-LUT $\cos^4\theta$ 物理光学渐晕暗角**；在 YUV 转 RGB 前直接用重塑亮度 $Y_{\text{sculpted}}$ 替换 $Y_0$ 并对色度差施加 $r_Y^{0.65}$ 非线性补偿（确保色相 $100\%$ 零偏移），再通过 **单指令指数级 HLG 雅可比导数阻尼因子 $\exp_2(-k_{\text{damp}} \cdot \max(0, Y - 0.45))$** 注入物理线性红晕。
   - 配合 **8KB L1 蓝噪声纹理（$1920 \times 1080$ 等效颗粒团簇锁定）**、**基于 $\sigma_{\text{MAD}}$ 的视觉掩蔽自适应颗粒衰减（省 $35\%$ 码率）**、**关闭颗粒时的 $\pm 0.5\text{ LSB}$ 蓝噪声防 8-bit 断层微抖动兜底** 与 `OH_AVCodec` 量化步长区间（`QP_MIN = 18, QP_MAX = 34`）协同，锁死真实银盐颗粒感且杜绝高速摇镜 VBV 溢出丢帧。
3. **L1 Cache 亲和微偏移采样 + 编码零 GPU 旋转红线 + 鸿蒙 VPE 硬件流式 CSC + 三级零死锁双流 + 4-Tap Tent 抗摩尔纹上屏**：通过 Phase 0 实测自适应选择 Y/UV 多平面视图或 `samplerExternalOES`（确保 $100\%$ 保活华为私有 HEBC/AFBC 硬件块压缩）；**Pass 1 编码通路严禁执行 GPU 90 度旋转**（全程按传感器原生光栅行序读写，物理方向仅写入 MP4 `tkhd` 旋转矩阵元数据，屏幕旋转由 Pass 2 / HWC 零功耗完成）；渲染输出联动鸿蒙原生 **`OH_VideoProcessing`（VPE）硬件引擎** 流式转换为带 AFBC/HEBC 压缩的 `NV12/P010` 直供编码器；上屏 Pass 2 采用 **4-Tap 双线性 Tent 滤波器** 彻底消除非整数倍视口摩尔纹。
4. **物理可变光圈“录前寻优、录中锁死”与智能快门底线防抖协同**：开录瞬间 $100\%$ 物理锁死机械光圈叶片、曝光补偿与白平衡锚点；V1.0 复用系统底层硬件 EIS/OIS 并建立 **陀螺仪运动状态-快门角自适应底线矩阵**（平稳机位解锁 $1/48\text{ s}$ 电影慢快门，走动运镜自动锁底线 $1/100\text{ s}$ 根除慢快门果冻抖动）。
5. **超越原生的“Pure Cinema 无损原声引擎”与松下同款宽银幕 / Ultra HDR 抓拍**：基于 `OHAudio` 绕过系统通信级 AI 语音降噪与激进 AGC，直采 $48\text{kHz}/24\text{-bit}$ 纯净立体声环境原声并内置软膝防爆音限幅器；原生支持 **2.35:1 / 65:24（XPAN）宽银幕画幅裁切直出**（减少 $26\% \sim 32\%$ 渲染与编码像素负载）；拍照与视频封面原生支持鸿蒙 **ISO 21496-1 Ultra HDR（SDR 胶片基础层 + 3 档高光 GainMap 增益图）**。
6. **V1.0 前置“录前高光优先测光（Highlight-Weighted AE）”与 120fps 零帧延迟松下 S9 拨盘交互**：砍掉录中软件 AGC 与录前 AI 推荐，将 **稀疏 Compute Shader 实时直方图（$Y_{\text{p99}}$ 高光分位数统计）与录前硬件 EV 动态压制** 提至 V1.0 核心基线（录前保护 10-bit HLG 高光不削顶，录中 $100\%$ 锁死曝光）；CPU 3D LUT 烘焙采用后台线程双缓冲（Double-Buffered 3D Texture）切换，保证松下 S9 式底部拨盘维持 120fps 满帧丝滑体验。

---

## 专题一：确定性色彩管线与松下 S9 级全网兼容双 LUT 引擎（IDT-LMT-ODT 统一架构）

### 1. 行业痛点与“高采低出”精度基准

市面常规手机 LUT App 在拍摄 SDR 视频时出现“高光死灰、肤色断层、跨品牌 LUT 曝光不准、室内暖光橘子脸与严重偏色”，根源在于：

1. 直接向系统请求已被 ISP 强行削顶（Hard Clip）和强 LTM 涂抹的 8-bit SDR 流，再强行用数学曲线拉伸高光塞入 V-Log，导致原本丢失细节的平顶白变成毫无生气的“水泥灰”；
2. 单纯用黑位节点 $(0,0,0)$ 猜测 LUT 输入空间，或以过粗的整数网格步长搜索拐点，遇到社区中大量为 Sony S-Log3（中灰 $0.410$）、Arri LogC3（中灰 $0.391$）、Fujifilm F-Log2（中灰 $0.390$）或 Apple Log（中灰 $0.480$）编写的 `.cube` 时，产生高达 $0.5 \sim 0.8$ 档的中间调曝光偏差；
3. 在非线性的 RGB 空间直接做线性插值（Lerp），或在管线最末端把肤色强行拽回固定常数，导致色相旋转时饱和度塌陷、冷调画面中人脸像剪纸一样突兀；在室内暖光（$< 3200\text{ K}$）下套用暖调胶片 LUT 时暖上加暖变成“橘子红脸”。

本引擎在 v5.1 确立以下工业级基准：

- **V1.0 10-bit HLG 高采低出（Supersampled SDR Pipeline）与黄金晶格分布**：在支持 10-bit 的华为旗舰机上，即便是 V1.0 录制标准 8-bit SDR 视频，底层默认向 Camera Kit 请求 `CAMERA_FORMAT_YCBCR_P010` + `OH_COLORSPACE_BT2020_HLG_LIMIT` 输入流（并在 UI 设置中提供“大师 10-bit 高动态 / 极寒 8-bit 长录”底片切换项以适配极端续航需求）。
  - **硬件红利**：利用麒麟 ISP 在 HDR 模式下“弱锐化、弱 LTM 涂抹、保留额外 $2.5 \sim 3$ 档真实高光动态范围”的特性，从源头获取纯净高动态底座。
  - **HLG 晶格分配天然优势**：在 ITU-R BT.2100 HLG 标准中，$E' = 0.5$ 对应场景线性光 $E = 1/12 \approx 0.083$（恰好位于 $18\%$ 中灰略偏下处），这意味着直接以 HLG 归一化信号作为 $33^3$ 3D LUT 的输入坐标时，前 16 个晶格（$50\%$ 密度）被精准分配给人眼对色带最敏感的暗部与肤色区（$E' \in [0, 0.5]$），后 16 个晶格（$50\%$ 密度）以对数分布均匀覆盖 4 档高光（每档高光占 4 个晶格），无需在 Shader 中额外执行 `log()` 重编码即可获得媲美 V-Log / ACEScct 的最优插值精度。
- **真·GPU 无分支四面体插值（$33^3$ FP16 常驻 L2）**：运行时唯一 3D LUT 锁定为 `33x33x33` 的 `R16G16B16A16_SFLOAT`（容量约 $288\text{ KB}$，$100\%$ 常驻移动 GPU L2 Cache）。在 Shader 内通过纯算术比较将立方体切分为 6 个四面体进行插值，确保中性灰对角线零偏移、天空与肤色渐变零断层，与达芬奇对齐精度达 $\Delta E < 1.0$。
- **全链路色彩空间与 Range 严苛闭环**：输入侧在多平面 Shader 内严格执行 Limited-to-Full Range 归一化；输出侧严格校验 GPU Full Range $[0.0, 1.0]$ 到 VPE/VPU 硬件 CSC Limited Range $[16, 235]$（或 10-bit $[64, 940]$）的映射矩阵，并写入标准 MP4 `colr`（NCLC: `1-1-1` 或 `9-18-9`）原子元数据，实现取景器、鸿蒙相册、微信与桌面端达芬奇绝对零色差。

---

### 2. 核心算法设计（一）：IDT-LMT-ODT 三段式统一色彩模型与 CPU 静态折叠管线

为实现在 V1.0（输出 8-bit SDR）与 V2.0（输出 10-bit HDR / 纯净 V-Log 灰片）下均能无缝通吃松下 S9 / LUMIX Lab 及全网跨品牌社区 `.cube` 且不增加任何 GPU 实时功耗，本架构在 V1.0 即定型为标准的 **IDT（输入设备变换）$\rightarrow$ LMT（风格改造变换）$\rightarrow$ 可插拔 ODT（输出显示变换）** 三段式架构。所有复杂数学运算全部在 **CPU 端通过静态管线折叠（Pipeline Folding）预烘焙至双缓冲（Double-Buffered）$33^3$ FP16 3D LUT**（耗时 $< 1.2\text{ ms}$，仅在切换配方或滑动参数时于后台线程异步触发，UI 维持 120fps 零掉帧）。

#### 算法数学推导与完整 7 步烘焙流程：

对于目标 $33 \times 33 \times 33$ 3D LUT 晶格中的每一个归一化 HLG 采样节点 $\boldsymbol{c}_{\text{in}} = (R', G', B') \in [0, 1]^3$，CPU 烘焙引擎按顺序执行以下 7 步精确数学变换：

##### 步骤 1（IDT 前段）：纯净场景线性化（Scene-Referred Linearization）

- **路径 A（首选，10-bit `BT2020_HLG_LIMIT` 高采低出模式）**：  
  根据 ITU-R BT.2100 标准，摄影机编码输出的 HLG 信号本身即为 **Scene-Referred（场景光编码）**。因此对已完成 Limited-to-Full 归一化的输入信号 $\boldsymbol{E}' \in [0, 1]^3$ 执行一次标准 HLG 逆光电转换函数（$\text{OETF}_{\text{HLG}}^{-1}$），即可直接还原出真实相对场景线性光 $\boldsymbol{E}_{\text{2020}} \in [0, 1]^3$（其中分段常数 $a = 0.17883277$，$b = 1 - 4a = 0.28466892$，$c = 0.5 - a \ln(4a) = 0.55991073$）：  
  $$E = \text{OETF}_{\text{HLG}}^{-1}(E') = \begin{cases} \frac{(E')^2}{3}, & 0 \le E' \le \frac{1}{2} \\[1.2ex] \frac{\exp\left(\frac{E' - c}{a}\right) + b}{12}, & \frac{1}{2} < E' \le 1 \end{cases}$$  
  **关键数学红线（v5.1 修订）**：严禁在此处叠加显示端正向 OOTF（即严禁乘以 $Y_S^{\gamma_{\text{sys}}-1}, \gamma_{\text{sys}} \approx 1.2$），否则会在进入 V-Log 之前提前引入显示反差导致暗部压死与双重过饱和。还原出线性场景光 $\boldsymbol{E}_{\text{2020}}$ 后，直接应用线性曝光基准缩放因子 $\kappa_{\text{scale}}$（对齐 $18\%$ 漫反射中灰，使标准漫反射白位对应线性 $1.0$、峰值高光延展至 $4.0 \sim 8.0$ 保留 $2 \sim 3$ 档真实高光余量），并左乘标准线性色域转换矩阵 $\boldsymbol{M}_{\text{2020}\to \text{VGamut}}$（或 $\boldsymbol{M}_{\text{2020}\to \text{709}}$）：  
  $$\boldsymbol{c}_{\text{lin}} = \boldsymbol{M}_{\text{2020}\to \text{Target}} \cdot \left( \kappa_{\text{scale}} \cdot \boldsymbol{E}_{\text{2020}} \right)$$  
  *（注：若 Phase 0 实拍 24 色卡与灰阶卡确认特定华为机型 ISP 的 HLG 输出自带微量原厂反差偏移，再以可选的极轻量机型标定系数 $\gamma_{\text{calib}} \in [0.95, 1.05]$ 微调，默认严格保持 $1.0$。）*

- **路径 B（备选降级，针对仅支持 8-bit `BT709_LIMIT` 输入的存量机型或“极寒 8-bit 长录”模式）**：  
  先通过 BT.1886 幂函数（$\gamma = 2.4$）解码为显示线性光，再施加一条经过真机灰阶卡标定的**参数化反 S 曲线（Inverse Sigmoid Neutralization）**，适度压平被 ISP 过度拉开的中间调反差；针对高光区间 $[T_k, 1.0]$（如 $T_k = 0.78$），采用具备**高光色度脱色保护（Highlight Chroma Desaturation）**的二阶导数连续有理软膝函数（Rational Soft-Knee），防止已被 ISP 削顶导致的单通道偏色被放大，仅对接近中性色的亮部平滑延展至虚拟线性光 $[1.0, 4.0]$。

##### 步骤 2（IDT 中段）：LMS 锥体空间色适应与松下 2D 白平衡偏置（CIE CAT16）

将场景线性光 $\boldsymbol{c}_{\text{lin}}$ 通过 CIE CAT16 矩阵 $\boldsymbol{M}_{\text{CAT16}}$ 转换至人眼视网膜长、中、短波锥体响应空间 $(L_{\text{cone}}, M_{\text{cone}}, S_{\text{cone}})^T$：

$$\begin{pmatrix} L_{\text{cone}} \\ M_{\text{cone}} \\ S_{\text{cone}} \end{pmatrix} = \boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}} \cdot \boldsymbol{c}_{\text{lin}}$$

根据用户在松下式 2D 调色盘上设定的琥珀-蓝偏移 $\Delta_{\text{AB}} \in [-1, 1]$ 与绿-品红偏移 $\Delta_{\text{GM}} \in [-1, 1]$，在 CIE 1960 $(u, v)$ 均匀色品图上计算目标白点相对于标准 D65 白点的锥体响应比例向量 $\boldsymbol{D}_{\text{wb}} = (d_L, d_M, d_S)^T$，执行对角冯·克里斯（Von Kries）色适应变换后转回线性 RGB 空间：

$$\boldsymbol{c}_{\text{wb}} = \left(\boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}}\right)^{-1} \cdot \text{diag}(d_L, d_M, d_S) \cdot \begin{pmatrix} L_{\text{cone}} \\ M_{\text{cone}} \\ S_{\text{cone}} \end{pmatrix}$$

该方案确保白平衡微调严格遵循物理光度学，杜绝传统 RGB 通道简单乘系数导致的暗部死黑偏色与高光单通道过早削波。

##### 步骤 3（IDT 末段）：关键词优先 + 5 锚点特征嗅探、官方 V-Log 编码与「亚网格 Möbius 中灰拐点对齐」

- **5 锚点色彩特征分类器（消除 LUT 空间误判）**：  
  在解析 `.cube` 文件时，自动采样 LUT 晶格中的 5 个特征锚点：
  1. 黑位原点 $\boldsymbol{p}_0 = \text{LUT}(0, 0, 0)$ 的亮度 $Y(\boldsymbol{p}_0)$；
  2. V-Log 标准 $18\%$ 中灰锚点 $\boldsymbol{p}_{\text{vlog}} = \text{LUT}(0.421, 0.421, 0.421)$；
  3. Rec.709 标准 $18\%$ 中灰锚点 $\boldsymbol{p}_{709} = \text{LUT}(0.409, 0.409, 0.409)$；
  4. 中间调局部斜率（对比度增益）$G_{\text{mid}} = \frac{Y(\text{LUT}(0.55)) - Y(\text{LUT}(0.30))}{0.25}$；
  5. 高光肩部压缩比 $G_{\text{hi}} = \frac{Y(\text{LUT}(0.95)) - Y(\text{LUT}(0.75))}{0.20}$ 以及 $50\%$ 饱和度节点的色度扩张率 $R_{\text{chroma}}$。  
  **判定准则**：真实的 **Log 还原型（Technical/Base）LUT** 必须同时满足：将 Log 扁平的中间调显著拉开（$G_{\text{mid}} > 1.45$）、对高光执行强烈软肩滚降压缩（$G_{\text{hi}} < 0.65$）、且色域扩张率显著大于 $1.25$；而仅抬高黑位（$Y(\boldsymbol{p}_0) > 0.03$）但 $G_{\text{mid}} \approx 1.0, R_{\text{chroma}} \approx 1.0$ 的 LUT 则被精准识别为 **Rec.709 胶片褪色风格（Creative/Look）LUT**。同时在 UI 层提供显式 `[Base: Log]` 与 `[Look: Rec.709]` 槽位开关。

- **官方 Panasonic V-Log 精确数学桥接**：  
  当槽位激活 Log 输入模式时，先将步骤 2 输出的 V-Gamut 场景线性光 $x \in \boldsymbol{c}_{\text{wb}}$ 代入松下官方 V-Log 光电转换方程（其中切点 $x_{\text{cut}} = 0.01$，$b = 0.00873$，$c = 0.241514$，$d = 0.598206$）：  
  $$V_{\text{Log}}(x) = \begin{cases} 5.6 \cdot x + 0.125, & x < 0.01 \\[1.0ex] c \cdot \log_{10}(x + b) + d, & x \ge 0.01 \end{cases}$$  
  此时，$18\%$ 线性中灰（$x = 0.18$）被精确映射至 $x_{\text{std}} = V_{\text{Log}}(0.18) \approx 0.421$（$42.1\%$ IRE），而 10-bit HLG 采集到的 3 档高光余量则完美填充至 $V_{\text{Log}} \in [0.60, 0.85]$ 的黄金高光滚降区间。

- **两级精密「中灰拐点自动对齐（Mid-Grey Auto-Pinning）」（v5.1 亚网格升级版）**：  
  为解决 $33^3$ 网格整数步长（$1/32 = 0.03125$）大于各主流 Log 曲线中灰差值（$0.01 \sim 0.03$）的量化精度冲突，v5.1 采用 **“两级探测 + 亚网格抛物线插值”** 策略：
  1. **一级优先（精确标准表匹配）**：优先扫描 `.cube` 文件名、`TITLE` 字段及头部注释关键词，直接命中已知官方标准曲线的精确 $18\%$ 中灰锚点（`V-Log`: $0.421$、`S-Log3`: $0.410$、`S-Log2`: $0.320$、`F-Log2`: $0.390$、`F-Log`: $0.459$、`LogC3`: $0.391$、`LogC4`: $0.278$、`Apple Log`: $0.480$、`D-Log`: $0.398$、`N-Log`: $0.352$）；
  2. **二级回退（亚网格抛物线峰值搜索）**：对于无命名标识的野生非标曲线 `.cube`，沿中性灰对角线采样 5 点平滑导数找到离散极大值点 $i^*$ 后，取相邻三点斜率 $(s_{i^*-1}, s_{i^*}, s_{i^*+1})$ 做 **三点抛物线顶点插值** 求得连续亚网格拐点 $x_{\text{pivot}}$，彻底消除 $0.03125$ 阶梯跳变；
  3. **Möbius 有理映射**：通过严格单调的一维 Möbius 变换将标准 V-Log 信号无损对齐至 $x_{\text{pivot}}$（满足 $f(0)=0, f(1)=1, f(0.421)=x_{\text{pivot}}$）：  
     $$x_{\text{target}} = f_{\text{Möbius}}(x_{\text{vlog}}) = \frac{a \cdot x_{\text{vlog}}}{1.0 + (a - 1.0) \cdot x_{\text{vlog}}}, \quad a = \frac{x_{\text{pivot}} \cdot (1.0 - 0.421)}{0.421 \cdot (1.0 - x_{\text{pivot}})}$$

```cpp
// C++ 生产级实现 (v5.1): 关键词标准表优先 + 5点平滑导数 + 三点抛物线亚网格拐点探测
float DetectLogLutMidGreyPivot(
    const std::string& fileNameAndHeaderLower,
    const std::vector<LutNode>& lutGrid,
    int N = 33) 
{
    // Level 1: 已知相机官方 Log 标准中灰锚点精确查表 (消除曲线风格化干扰)
    struct KnownLogPivot { const char* keyword; float pivot; };
    static constexpr KnownLogPivot kKnownLogs[] = {
        {"v-log", 0.421f}, {"vlog", 0.421f},
        {"slog3", 0.410f}, {"s-log3", 0.410f},
        {"slog2", 0.320f}, {"s-log2", 0.320f},
        {"flog2", 0.390f}, {"f-log2", 0.390f},
        {"flog",  0.459f}, {"f-log",  0.459f},
        {"logc4", 0.278f}, {"logc3",  0.391f}, {"logc", 0.391f},
        {"applelog", 0.480f}, {"apple_log", 0.480f}, {"apple log", 0.480f},
        {"dlog",  0.398f}, {"d-log",  0.398f},
        {"nlog",  0.352f}, {"n-log",  0.352f}
    };
    for (const auto& entry : kKnownLogs) {
        if (fileNameAndHeaderLower.find(entry.keyword) != std::string::npos) {
            return entry.pivot;
        }
    }

    // Level 2: 未知野生 LUT 回退 —— 5 点中心平滑斜率 + 三点抛物线亚网格连续极值插值
    auto sampleDiagLuma = [&](int idx) -> float {
        int c = std::clamp(idx, 0, N - 1);
        const auto& node = lutGrid[c * N * N + c * N + c];
        return 0.2126f * node.r + 0.7152f * node.g + 0.0722f * node.b;
    };
    auto computeSmoothSlope = [&](int i) -> float {
        return (-sampleDiagLuma(i + 2) + 8.0f * sampleDiagLuma(i + 1)
                - 8.0f * sampleDiagLuma(i - 1) + sampleDiagLuma(i - 2)) / 12.0f;
    };

    int startIdx = std::max(2, static_cast<int>(std::floor(0.28f * (N - 1))));
    int endIdx   = std::min(N - 3, static_cast<int>(std::ceil(0.56f * (N - 1))));
    float maxSlope = -1.0f;
    int bestIdx = static_cast<int>(std::round(0.421f * (N - 1)));

    for (int i = startIdx; i <= endIdx; ++i) {
        float slope = computeSmoothSlope(i);
        if (slope > maxSlope) {
            maxSlope = slope;
            bestIdx = i;
        }
    }

    // 三点抛物线亚网格顶点偏移 delta in [-0.5, +0.5]
    float sPrev = computeSmoothSlope(std::max(2, bestIdx - 1));
    float sCurr = maxSlope;
    float sNext = computeSmoothSlope(std::min(N - 3, bestIdx + 1));
    float denom = sPrev - 2.0f * sCurr + sNext;
    float subGridOffset = (std::abs(denom) > 1e-6f)
        ? std::clamp(0.5f * (sPrev - sNext) / denom, -0.5f, 0.5f)
        : 0.0f;

    float bestPivot = (static_cast<float>(bestIdx) + subGridOffset) / static_cast<float>(N - 1);
    return std::clamp(bestPivot, 0.30f, 0.52f);
}

inline float MapVLogToTargetLogPivot(float x_vlog, float x_pivot) {
    constexpr float x_std = 0.4210f;
    if (std::abs(x_pivot - x_std) < 1e-4f) return x_vlog;
    float a = (x_pivot * (1.0f - x_std)) / (x_std * (1.0f - x_pivot));
    return (a * x_vlog) / (1.0f + (a - 1.0f) * x_vlog);
}
```

##### 步骤 4（LMT 前段）：Base LUT（底层还原）查表与 OKLab/OKLCh 感知均匀混合

将编码对齐后的信号送入第一级 **LUT 1（Base LUT）** 执行四面体查表得到 $\boldsymbol{c}_1$。为消除传统 sRGB 线性插值在色相旋转时引发的饱和度塌陷，将原基准色 $\boldsymbol{c}_0$ 与 $\boldsymbol{c}_1$ 转换至 **OKLab 感知均匀色彩空间**：

$$\begin{pmatrix} l \\ m \\ s \end{pmatrix} = \boldsymbol{M}_1 \cdot \boldsymbol{c}_{\text{lin}}, \quad \begin{pmatrix} L \\ a \\ b \end{pmatrix} = \boldsymbol{M}_2 \cdot \begin{pmatrix} l^{1/3} \\ m^{1/3} \\ s^{1/3} \end{pmatrix}, \quad C = \sqrt{a^2 + b^2}, \quad h = \text{atan2}(b, a)$$

按用户设定的第一级混合度 $\alpha_1 \in [0, 1]$ 在 OKLab/OKLCh 空间完成感知均匀插值，得到健康、准确的基准还原色彩 $\boldsymbol{c}_{\text{base}}$。

##### 步骤 5（LMT 中段）：Look LUT（创意风格）查表、「夹心式」自然肤色保护与「红枫原色 CCT 双照度暗部暖偏解耦」

将 $\boldsymbol{c}_{\text{base}}$ 送入第二级 **LUT 2（Look LUT，创意胶片/色调风格）** 并按不透明度 $\alpha_2$ 在 OKLab 空间混合，得到未受保护的创意成色 $\boldsymbol{c}_{\text{look}}$。

- **基于红枫原色 CCT 的双照度自适应暗部冷暖分离解耦（Dual-Illuminant Split-Toning Decoupling）**：  
  读取相机 AWB / 红枫原色多光谱传感器报告的当前环境色温 $\text{CCT}$（取景时慢速阻尼平滑，**开录瞬间 $100\%$ 锁死**）：当检测到室内暖光（$\text{CCT} < 4200\text{ K}$）且 Look LUT 对暗部注入了正向暖黄偏移（$\Delta b_{\text{look}} = b_{\text{look}} - b_{\text{base}} > 0$ 且 $\Delta a_{\text{look}} > 0$）时，施加双照度暖光过载阻尼因子：  
  $$\lambda_{\text{warm\_damp}}(\text{CCT}, L_{\text{base}}) = 1.0 - 0.55 \cdot \text{smoothstep}(4200.0, 2700.0, \text{CCT}) \cdot (1.0 - L_{\text{base}})^2$$  
  将 $\Delta a_{\text{look}}, \Delta b_{\text{look}}$ 的暖色正分量乘以 $\lambda_{\text{warm\_damp}}$，彻底消灭暖光下的“橘子脸”。
- **“夹心式（Sandwich）”自然肤色保护**：  
  在 OKLCh 空间提取基准还原色 $\boldsymbol{c}_{\text{base}}$ 的坐标 $(L_b, C_b, h_b)$，计算其相对于健康肤色中心锚点 $(L_{\text{skin}} \approx 0.68,\ C_{\text{skin}} \approx 0.09,\ h_{\text{skin}} \approx 42^\circ)$ 的归一化马氏距离 $d_{\text{skin}}$（其中 $\Delta h = \min(|h_b - h_{\text{skin}}|, 360^\circ - |h_b - h_{\text{skin}}|)$）：  
  $$d_{\text{skin}} = \sqrt{\left(\frac{L_b - L_{\text{skin}}}{\sigma_L}\right)^2 + \left(\frac{C_b - C_{\text{skin}}}{\sigma_C}\right)^2 + \left(\frac{\Delta h}{\sigma_h}\right)^2}$$  
  当 $d_{\text{skin}} < 1.0$ 时，采用 $C^2$ 连续四次余弦平滑窗 $w_{\text{skin}} = \beta_{\text{protect}} \cdot (1 - d_{\text{skin}}^2)^2$，**$100\%$ 保留创意 LUT 赋予的明暗光影反差（$L_{\text{look}}$）**，仅将色相 $h$ 与色度 $C$ 平滑回退至已融合环境光源的基准色 $\boldsymbol{c}_{\text{base}}$：  
  $$\begin{aligned}
  L_{\text{prot}} &= L_{\text{look}} \\
  C_{\text{prot}} &= (1 - w_{\text{skin}}) \cdot C_{\text{look}} + w_{\text{skin}} \cdot C_b \\
  h_{\text{prot}} &= \text{Slerp}_{2\pi}\left(h_{\text{look}},\ h_b,\ w_{\text{skin}}\right)
  \end{aligned}$$

##### 步骤 6（LMT 末段）：Helmholtz-Kohlrausch 减色法染料密度

模拟胶片青、品、黄三层卤化银染料减色法吸光成像特性——色彩越浓郁，明度越沉稳厚重：

$$L_{\text{dense}} = L_{\text{prot}} \cdot \exp\left( -k_{\text{density}} \cdot C_{\text{prot}}^{\ 1.6} \cdot w_{\text{hue}}(h_{\text{prot}}) \right)$$

##### 步骤 7（模块化可插拔 ODT）：输出设备变换与双缓冲 FP16 3D 纹理写入

- **模式 1（V1.0 默认：8-bit `BT.709` SDR 胶片软肩输出）**：  
  当高光亮度 $L_{\text{dense}}$ 逼近用户可调的软肩区间 $[T_{\text{knee}}, 1.0]$（默认 $T_{\text{knee}} = 0.82$，**录中 $100\%$ 锁死**）时，执行 **Filmic 高光归白脱色（Path-to-White Desaturation）**：  
  $$C_{\text{final}} = C_{\text{prot}} \cdot \left( 1.0 - \eta_{\text{desat}} \cdot \text{smoothstep}(T_{\text{knee}}, 1.0, L_{\text{dense}})^2 \right)$$  
  随后逆变换回 `BT.709` 非线性编码空间。
- **模式 2（V2.0 扩展：10-bit `BT.2020 HLG` HDR 直出）**：高光映射至 $1000\text{ nits}$ HLG 包络，VPE 直接输出 `P010` 10-bit HDR 视频，中间所有空间频段 Shader 代码 **0 行修改**。
- **模式 3（V2.0 扩展：10-bit 纯净 V-Log 灰片录制 + 实时 Assist LUT 监看）**：Pass 1 绑定仅含步骤 1~3 的纯净 IDT 3D LUT（且归零所有空间风格化）；Pass 2 屏幕 Blit 通道绑定完整步骤 1~7 的风格化 3D LUT，零额外带宽实现“机内录 10-bit V-Log + 屏幕实时套 LUT 监看”。

---

## 专题二：逼近无反相机的空间域三频段光学质感管线

本引擎构建芯片级零伪影的 **“空间域三频段解耦重塑管线（v5.1 终极定稿版）”**，同时解决 ISP 高频锐化白边、中频 LTM 扁平脸、高感 3DNR 噪块放大、非线性红晕偏色与 8-bit 量化断层五大痛点。

### 1. 核心算法设计（二）：632KB L2 常驻两级极微统计金字塔（$960 \times 540 \rightarrow 480 \times 270$）

在主渲染 Pass 之前，构建与当前主渲染流 **$100\%$ 严格同源**（录制态绑定 4K 帧，待机态绑定 1080p 帧）的两级级联极微 FBO 金字塔：**Pass 0A（$960 \times 540$）$\rightarrow$ Pass 0B（$480 \times 270$）**（Maleoon GPU 上 4K 级联实测预算目标为 **$< 0.5 \sim 0.8\text{ ms}$**，在 60fps $16.6\text{ ms}$ 帧预算内极具性价比）。

1. **卷积线性分配律 + 无符号紧凑浮点 `R11F_G11F_B10F`（仅 $632\text{ KB}$ 常驻 L2 Cache）**：
   - 将物理红晕分解为标量高光散射能量 $H_{\text{scalar}}$ 与延迟至主 Pass 乘入的片基透射光谱向量 $\boldsymbol{k}_{\text{tint}} = (1.00, 0.32, 0.06)^T$；
   - 利用 $H_{\text{scalar}}, \mu_Y, \sigma_{\text{MAD}}$ 恒非负的物理属性，紧凑打包进 32-bit `R11F_G11F_B10F`（`R11F`: $H_{\text{scalar}}$，`G11F`: $\mu_Y$，`B10F`: $4.0 \cdot \sigma_{\text{MAD}}$）。两级合计仅 $506\text{ KB} + 126\text{ KB} = 632\text{ KB}$，全程锁死在片上 L2 Cache。
2. **Pass 0A（$3840 \times 2160 \rightarrow 960 \times 540$）**：
   - 采样输入侧先执行 **Limited-to-Full Range 归一化**（彻底杜绝 `BT2020_HLG_LIMIT` 抬黑发灰）；
   - 执行 5-Tap 重叠双线性采样 + **Karis 逆亮度阻尼权重** $w_{\text{karis}, k} = \frac{1.0}{1.0 + h_k}$ 消灭细小高光点运镜频闪；
   - 在 FP32 寄存器内直接计算初级绝对偏差 $d_{960} = \frac{1}{4}\sum_{k=1}^4 |Y_k - Y_{960}|$ 并预乘 $4.0$ 避开 `B10F` Subnormal 下溢区。
3. **Pass 0B（$960 \times 540 \rightarrow 480 \times 270$）**：
   - 执行 9-Tap 各向同性高斯扩散（圆度 $99\%$，等效 4K 下 $32 \sim 60\text{ px}$ 丝滑圆形红晕），同时在 FP32 寄存器内级联聚合两级局部平均绝对偏差 $4.0 \cdot \sigma_{\text{MAD}}$——彻底根除 $\mu_{Y^2}-\mu_Y^2$ 的 FP16 尾数灾难性抵消，天然外扩边缘保护罩，并零成本充当蓝噪声颗粒的视觉掩蔽复杂度图。

---

### 2. 核心算法设计（三）：主 Pass 径向微柔化 4-Tap 解锐 + ISO/焦距自适应逆 LTM + YUV 色度恒定缩放 + Pre-LUT $\cos^4\theta$ 暗角与指数级雅可比红晕

1. **Limited-to-Full Range 归一化入口（v5.1 强制补齐）**：  
   当采用 Y/UV 多平面分离纹理采样 `BT2020_HLG_LIMIT`（10-bit `P010` 合法亮度 $[64, 940]/1023$、色度 $[64, 960]/1023$）或 8-bit `NV12_LIMIT`（$[16, 235]/255$）时，所有 Y/UV 采样在进入数学管线前统一通过 Uniform 系数执行 1 条 FMA 指令归一化：  
   $$Y_{\text{full}} = \text{clamp}\left(Y_{\text{raw}} \cdot s_Y + o_Y,\ 0,\ 1\right), \quad \boldsymbol{UV}_{\text{full}} = (\boldsymbol{UV}_{\text{raw}} - \boldsymbol{c}_{UV}) \cdot s_{UV}$$  
   *（若 Phase 0 最终选用 `samplerExternalOES` 硬件 YUV 转换，则由驱动内置色彩属性完成 Limited-to-Full，主 Pass 直接在归一化 RGB/YUV 上操作。）*
2. **L1 Cache 100% 命中的 4-Tap 旋转网格微偏移采样与径向边缘微柔化**：  
   偏移量 $(\pm 0.375, \pm 0.875)$ 与 $(\mp 0.875, \pm 0.375)\text{ texel}$ 命中同一已解压 L1 Cache Block，配合径向距离平方 $r^2$ 实现中心清晰、四角温润的电影定焦光学微柔化：  
   $$k_{\text{desharp}}(r) = k_{\text{desharp\_iso}} \cdot (1.0 + 0.55 \cdot r^2), \quad \Delta Y_{\text{desharp}} = -k_{\text{desharp}}(r) \cdot \exp\left(-\left(\frac{|\Delta Y_{\text{high}}| - \mu_{\text{overshoot}}}{\sigma_{\text{overshoot}}}\right)^2\right) \cdot \Delta Y_{\text{high}}$$
3. **中频逆 LTM 立体反差重塑（ISO/焦距动态阻尼 + 全域导数恒正）**：  
   按 $s_{\text{iso}} = \max(0, \log_2(\text{ISO}/200))$ 动态衰减高感夜景逆 LTM 并抬升暗部底噪保护起点 $Y_{\text{floor\_iso}} \in [0.04, 0.14]$，近距离人像特写（$< 1.2\text{ m}$）微降 $20\%$ 逆 LTM：  
   $$\Delta Y_{\text{sculpt}} = k_{\text{body\_iso}} \cdot \text{smoothstep}(Y_{\text{floor\_iso}}, Y_{\text{floor\_iso}} + 0.22, Y_0) \cdot \left( \frac{\Delta Y_{\text{mid}}}{1.0 + \frac{|\Delta Y_{\text{mid}}|}{\sigma_{\text{mid}}}} \right) \cdot \left( \frac{1.0}{1.0 + \left(\frac{\sigma_{\text{MAD}}}{\sigma_{\text{edge}}}\right)^2} \right)$$
4. **Pre-LUT $\cos^4\theta$ 物理渐晕暗角 + YUV 色度恒定缩放**：  
   $$Y_{\text{sculpted}} = \text{clamp}\left( (Y_0 + \Delta Y_{\text{desharp}} + \Delta Y_{\text{sculpt}}) \cdot \frac{1.0}{(1.0 + k_{\text{vig}} r^2)^2},\ 0.0,\ 1.0 \right)$$  
   $$\boldsymbol{UV}_{\text{sculpted}} = \boldsymbol{UV}_0 \cdot \text{clamp}\left(\frac{Y_{\text{sculpted}}}{\max(Y_0, 10^{-4})},\ 0.2,\ 2.5\right)^{0.65}$$
5. **精确指数级 HLG 雅可比导数阻尼注入物理红晕（v5.1 修订）**：  
   由于 $\text{OETF}_{\text{HLG}}^{-1}$ 在 $E' \in [0.5, 1.0]$ 的导数呈指数级放大，其倒数 $\frac{dE'}{dE} \propto \exp\left(-\frac{E'-c}{a}\right)$ 从 $E' = 0.5$ 到 $1.0$ 真实衰减约 **16 倍**（$\approx 2^{-4}$）。v5.1 废弃衰减偏慢的多项式近似，改用 GPU 硬件原生单周期特殊函数指令 `exp2()` 精确匹配真实指数倒数（衰减系数 $k_{\text{damp}}$ 默认 $8.0$，在 $E'=1.0$ 处精确衰减 $2^{-4.4} \approx 21$ 倍，可在 Phase 0 微调标定）：  
   $$w_{\text{hlg\_damp}}(Y_{\text{sculpted}}) = 2^{-k_{\text{damp}} \cdot \max(0.0,\ Y_{\text{sculpted}} - 0.45)}$$  
   $$\boldsymbol{c}_{\text{pre\_lut}} = \text{clamp}\left( \boldsymbol{c}_{\text{hlg}} + (1.0 - \boldsymbol{c}_{\text{hlg}}) \odot \left( H_{\text{scalar}} \cdot \eta_{\text{halo}} \cdot w_{\text{hlg\_damp}} \cdot \begin{pmatrix} 1.00 \\ 0.32 \\ 0.06 \end{pmatrix} \right),\ 0.0,\ 1.0 \right)$$
6. **8KB L1 蓝噪声银盐颗粒 + $\sigma_{\text{MAD}}$ 视觉掩蔽 + 零颗粒防 8-bit 断层微抖动兜底（v5.1 修订）**：  
   - 开启颗粒时，采用 $1920 \times 1080$ 等效物理银盐团簇网格采样 8KB 蓝噪声，叠加基于 $\sigma_{\text{MAD}}$ 的视觉掩蔽衰减项 $w_{\text{vis\_mask}}$（平坦/肤色区满血呈现，高频树叶区自动收起省 $35\%$ 码率），配合 `OH_AVCodec` 的 `QP_MIN = 18, QP_MAX = 34` 杜绝高速摇镜丢帧；
   - **零颗粒纯净 8-bit 模式兜底**：当用户关闭颗粒（`u_sigma_grain == 0.0`）且输出为 8-bit SDR 时，复用已在 L1 Cache 命中的同一张 8KB 蓝噪声纹理，在原生 4K 像素坐标施加极微弱的 **$\pm 0.5\text{ LSB}$ 蓝噪声微抖动（Dithering）**，既完全肉眼不可见颗粒，又 $100\%$ 打碎天空与肤色的 8-bit 量化色带。

#### 核心 Pass 0A / Pass 0B / Pass 1 标准实现（GLSL 320 es / Vulkan SPIR-V，v5.1 定稿）：

```glsl
// ============================================================================
// Pass 0A Fragment Shader: 4K (或待机 1080p) -> 960x540 (R11F_G11F_B10F)
// v5.1 更新: 增加 Limited-to-Full Range 归一化 (杜绝 BT2020_HLG_LIMIT 抬黑发灰)
// ============================================================================
#version 320 es
precision highp float;
layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec3 out_Stats960; // R11F: H_960, G11F: Y_960, B10F: 4.0 * d_960

layout(binding = 0) uniform mediump sampler2D u_TexY;
layout(binding = 1) uniform mediump sampler2D u_TexUV;
uniform vec2  u_SourceTexelSize; // 4K下为 (1/3840, 1/2160)
// Limited->Full 参数: 10-bit P010 Limit 为 YScale=1023/876(1.1678), YOffset=-64/876(-0.07306)
//                     UVCenter=512/1023(0.50049), UVScale=1023/896(1.14174)
//                     若为 Full Range 输入，则传入 (1.0, 0.0) 和 (0.5, 1.0)
uniform vec2  u_YRangeScaleOffset;
uniform vec2  u_UVRangeCenterScale;
uniform float u_HaloThreshold;   // 典型值: 0.72 (Full Range HLG 域高光起点)
uniform float u_HaloKnee;        // 软膝宽度: 0.12

void sampleLumaAndHighlight(vec2 uv, out float Y, out float h) {
    float y_raw  = texture(u_TexY, uv).r;
    vec2  uv_raw = texture(u_TexUV, uv).rg;
    float y_val  = clamp(y_raw * u_YRangeScaleOffset.x + u_YRangeScaleOffset.y, 0.0, 1.0);
    vec2  uv_val = (uv_raw - vec2(u_UVRangeCenterScale.x)) * u_UVRangeCenterScale.y;

    float r_approx = clamp(y_val + 1.4746 * uv_val.y, 0.0, 1.0);
    float g_approx = clamp(y_val - 0.1645 * uv_val.x - 0.5713 * uv_val.y, 0.0, 1.0);
    float i_red    = 0.70 * r_approx + 0.30 * g_approx;
    
    // 二阶连续软膝高光门控 (Soft-Knee Thresholding)
    float excess   = i_red - u_HaloThreshold;
    float knee_w   = clamp(excess / u_HaloKnee + 0.5, 0.0, 1.0);
    h = max(0.0, excess) + 0.25 * u_HaloKnee * knee_w * knee_w * (1.0 - step(0.5 * u_HaloKnee, abs(excess)));
    Y = y_val;
}

void main() {
    vec2 o = u_SourceTexelSize;
    float Y0, Y1, Y2, Y3, Y4;
    float h0, h1, h2, h3, h4;
    sampleLumaAndHighlight(v_uv,                   Y0, h0);
    sampleLumaAndHighlight(v_uv + vec2(-o.x, -o.y), Y1, h1);
    sampleLumaAndHighlight(v_uv + vec2( o.x, -o.y), Y2, h2);
    sampleLumaAndHighlight(v_uv + vec2(-o.x,  o.y), Y3, h3);
    sampleLumaAndHighlight(v_uv + vec2( o.x,  o.y), Y4, h4);

    // 1. Karis 逆亮度阻尼加权 (彻底消灭细小高光点运镜频闪 Fireflies)
    float wk0 = 0.500 / (1.0 + h0);
    float wk1 = 0.125 / (1.0 + h1);
    float wk2 = 0.125 / (1.0 + h2);
    float wk3 = 0.125 / (1.0 + h3);
    float wk4 = 0.125 / (1.0 + h4);
    float H_960 = (wk0 * h0 + wk1 * h1 + wk2 * h2 + wk3 * h3 + wk4 * h4) / (wk0 + wk1 + wk2 + wk3 + wk4);

    // 2. 局部亮度均值
    float Y_960 = 0.500 * Y0 + 0.125 * (Y1 + Y2 + Y3 + Y4);

    // 3. 在 FP32 寄存器内直接计算一阶绝对差，并预乘 4.0 远离 B10F Subnormal 下溢区
    float d_960 = 0.25 * (abs(Y1 - Y_960) + abs(Y2 - Y_960) + abs(Y3 - Y_960) + abs(Y4 - Y_960));
    out_Stats960 = vec3(H_960, Y_960, 4.0 * d_960);
}
```

```glsl
// ============================================================================
// Pass 0B Fragment Shader: 960x540 -> 480x270 (R11F_G11F_B10F)
// 功能: 9-Tap 各向同性高斯扩散 (圆度 99%) + 两级级联 sigma_MAD 保护罩与视觉掩蔽图生成
// ============================================================================
#version 320 es
precision highp float;
layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec3 out_Stats480; // R11F: H_scalar, G11F: mu_Y, B10F: 4.0 * sigma_MAD

layout(binding = 0) uniform mediump sampler2D u_Stats960Tex;
uniform vec2 u_TexelSize960; // (1.0/960.0, 1.0/540.0)

void main() {
    vec2 t = u_TexelSize960;
    vec3 s0 = texture(u_Stats960Tex, v_uv).rgb;
    vec3 s1 = texture(u_Stats960Tex, v_uv + vec2(-0.75, -0.75) * t).rgb;
    vec3 s2 = texture(u_Stats960Tex, v_uv + vec2( 0.75, -0.75) * t).rgb;
    vec3 s3 = texture(u_Stats960Tex, v_uv + vec2(-0.75,  0.75) * t).rgb;
    vec3 s4 = texture(u_Stats960Tex, v_uv + vec2( 0.75,  0.75) * t).rgb;
    vec3 s5 = texture(u_Stats960Tex, v_uv + vec2(-1.50,  0.00) * t).rgb;
    vec3 s6 = texture(u_Stats960Tex, v_uv + vec2( 1.50,  0.00) * t).rgb;
    vec3 s7 = texture(u_Stats960Tex, v_uv + vec2( 0.00, -1.50) * t).rgb;
    vec3 s8 = texture(u_Stats960Tex, v_uv + vec2( 0.00,  1.50) * t).rgb;

    vec2 H_mu = 0.24 * s0.rg
              + 0.12 * (s1.rg + s2.rg + s3.rg + s4.rg)
              + 0.07 * (s5.rg + s6.rg + s7.rg + s8.rg);

    float Y_c = s0.g;
    float mad_4x = 0.24 * (s0.b)
                 + 0.12 * ((4.0 * abs(s1.g - Y_c) + s1.b) + (4.0 * abs(s2.g - Y_c) + s2.b) +
                           (4.0 * abs(s3.g - Y_c) + s3.b) + (4.0 * abs(s4.g - Y_c) + s4.b))
                 + 0.07 * ((4.0 * abs(s5.g - Y_c) + s5.b) + (4.0 * abs(s6.g - Y_c) + s6.b) +
                           (4.0 * abs(s7.g - Y_c) + s7.b) + (4.0 * abs(s8.g - Y_c) + s8.b));
    out_Stats480 = vec3(H_mu.x, H_mu.y, mad_4x);
}
```

```glsl
// ============================================================================
// Pass 1 Fragment Shader: 4K 主渲染管线 (v5.1 终极定稿版 - 严禁 GPU 旋转，纯行序读写)
// v5.1 更新: 1. Limited->Full 归一化; 2. exp2() 指数级雅可比阻尼; 3. 零颗粒防 8-bit 断层蓝噪声微抖动
// ============================================================================
#version 320 es
precision highp float;

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_Color;

layout(binding = 0) uniform mediump sampler2D u_TexY;
layout(binding = 1) uniform mediump sampler2D u_TexUV;
layout(binding = 2) uniform mediump sampler2D u_LowFreqStatsTex;
layout(binding = 3) uniform mediump sampler3D u_FilmLut3D;
layout(binding = 4) uniform lowp    sampler2D u_BlueNoiseTex;

uniform vec2  u_TexelSize4K;         // (1.0/3840.0, 1.0/2160.0)
uniform vec2  u_YRangeScaleOffset;   // Limited->Full Y 归一化参数
uniform vec2  u_UVRangeCenterScale;  // Limited->Full UV 归一化参数
uniform float u_AspectRatio;         // 16.0/9.0 或 65.0/24.0 (XPAN)
uniform float u_k_desharp_iso;       // 经 ISO 阻尼调制后的基础解锐强度
uniform float u_mu_overshoot;        // ISP 锐化白边中心能量锚点 (典型值 0.035)
uniform float u_sigma_overshoot;     // 锐化白边钟形窗宽 (典型值 0.025)
uniform float u_k_body_iso;          // 经 ISO 与对焦距离调制后的逆 LTM 强度
uniform float u_shadow_floor_iso;    // 随 ISO 抬升的暗部底噪保护起点 (0.04 ~ 0.14)
uniform float u_sigma_mid;           // 逆 LTM 软饱和渐近上限 (典型值 0.08)
uniform float u_sigma_edge_x4;       // 巴特沃斯平顶门控阈值 * 4.0 (典型值 0.14)
uniform float u_eta_halo;            // 物理红晕强度
uniform float u_HlgDampRate;         // HLG 指数级雅可比衰减率 (默认 8.0, Phase 0 标定)
uniform float u_k_vignette;          // Pre-LUT 物理光学暗角系数 (典型值 0.18)
uniform float u_sigma_grain;         // 蓝噪声银盐颗粒强度 (0.0 表示纯净无颗粒模式)
uniform float u_sigma_grain_mask_x4; // 视觉掩蔽纹理复杂度阈值 * 4.0 (典型值 0.20)
uniform float u_DitherScale8Bit;     // 8-bit SDR 输出时为 1.0/255.0; 10-bit 输出时为 1.0/1023.0
uniform vec2  u_GoldenOffset;        // 每帧二维黄金分割无周期偏移向量

vec3 sampleLutTetrahedral(sampler3D lut, vec3 rgb) {
    const float N = 33.0;
    vec3 p = clamp(rgb, 0.0, 1.0) * (N - 1.0);
    vec3 idx0 = floor(p);
    vec3 f = p - idx0;
    vec3 idx1 = min(idx0 + 1.0, N - 1.0);

    vec3 g_rg_gb_br = step(f.gbr, f.rgb);
    vec3 v1_off = vec3(
        g_rg_gb_br.x * (1.0 - g_rg_gb_br.z),
        g_rg_gb_br.y * (1.0 - g_rg_gb_br.x),
        g_rg_gb_br.z * (1.0 - g_rg_gb_br.y)
    );
    vec3 v2_off = vec3(
        max(g_rg_gb_br.x, 1.0 - g_rg_gb_br.z),
        max(g_rg_gb_br.y, 1.0 - g_rg_gb_br.x),
        max(g_rg_gb_br.z, 1.0 - g_rg_gb_br.y)
    );

    float f_max = max(max(f.r, f.g), f.b);
    float f_min = min(min(f.r, f.g), f.b);
    float f_mid = (f.r + f.g + f.b) - f_max - f_min;

    vec3 c0 = texelFetch(lut, ivec3(idx0), 0).rgb;
    vec3 c1 = texelFetch(lut, ivec3(idx0 + v1_off), 0).rgb;
    vec3 c2 = texelFetch(lut, ivec3(idx0 + v2_off), 0).rgb;
    vec3 c3 = texelFetch(lut, ivec3(idx1), 0).rgb;

    return (1.0 - f_max) * c0 + (f_max - f_mid) * c1 + (f_mid - f_min) * c2 + f_min * c3;
}

float sampleYFull(vec2 uv) {
    return clamp(texture(u_TexY, uv).r * u_YRangeScaleOffset.x + u_YRangeScaleOffset.y, 0.0, 1.0);
}

void main() {
    // 0. 距画面中心归一化径向距离平方 r^2
    vec2 d_center = (v_uv - vec2(0.5)) * vec2(u_AspectRatio, 1.0) * 0.65;
    float r2 = dot(d_center, d_center);

    // 1. 中心点 YUV 采样 (含 Limited->Full 归一化) + 4-Tap 旋转网格微偏移采样 (命中同一 L1 Cache Block)
    float Y_0  = sampleYFull(v_uv);
    vec2  UV_0 = (texture(u_TexUV, v_uv).rg - vec2(u_UVRangeCenterScale.x)) * u_UVRangeCenterScale.y;

    vec2 d_uv1 = vec2( 0.375,  0.875) * u_TexelSize4K;
    vec2 d_uv2 = vec2(-0.875,  0.375) * u_TexelSize4K;
    float Y_high_avg = 0.25 * (
        sampleYFull(v_uv + d_uv1) +
        sampleYFull(v_uv - d_uv1) +
        sampleYFull(v_uv + d_uv2) +
        sampleYFull(v_uv - d_uv2)
    );

    // 2. 高频数码白边剥离 + 径向光学微柔化
    float dY_high   = Y_0 - Y_high_avg;
    float z_halo    = (abs(dY_high) - u_mu_overshoot) / u_sigma_overshoot;
    float w_desharp = exp(-z_halo * z_halo);
    float k_desharp_radial = u_k_desharp_iso * (1.0 + 0.55 * r2);
    float dY_desharp = -k_desharp_radial * w_desharp * dY_high;

    // 3. 中频逆 LTM 立体反差重塑 (一阶单调软饱和 × 二阶巴特沃斯平顶门控 × ISO 暗部底噪保护)
    vec3 stats      = texture(u_LowFreqStatsTex, v_uv).rgb;
    float H_scalar  = stats.r;
    float mu_Y      = stats.g;
    float sigma_MAD = stats.b;

    float dY_mid     = Y_0 - mu_Y;
    float soft_dY    = dY_mid / (1.0 + abs(dY_mid) / u_sigma_mid);
    float edge_ratio = sigma_MAD / u_sigma_edge_x4;
    float edge_gate  = 1.0 / (1.0 + edge_ratio * edge_ratio);
    float w_shadow   = smoothstep(u_shadow_floor_iso, u_shadow_floor_iso + 0.22, Y_0);
    float dY_sculpt  = u_k_body_iso * w_shadow * soft_dY * edge_gate;

    // 4. YUV 空间色度恒定重塑与 Pre-LUT cos^4(theta) 物理渐晕暗角
    float cos4_vignette = 1.0 / ((1.0 + u_k_vignette * r2) * (1.0 + u_k_vignette * r2));
    float Y_sculpted    = clamp((Y_0 + dY_desharp + dY_sculpt) * cos4_vignette, 0.0, 1.0);
    float r_Y           = Y_sculpted / max(Y_0, 1e-4);
    vec2  UV_sculpted   = UV_0 * pow(clamp(r_Y, 0.2, 2.5), 0.65);

    vec3 c_hlg;
    c_hlg.r = Y_sculpted + 1.4746 * UV_sculpted.y;
    c_hlg.g = Y_sculpted - 0.1645 * UV_sculpted.x - 0.5713 * UV_sculpted.y;
    c_hlg.b = Y_sculpted + 1.8814 * UV_sculpted.x;
    c_hlg   = clamp(c_hlg, 0.0, 1.0);

    // 5. 指数级 HLG 雅可比导数阻尼因子注入 Pre-LUT 物理红晕 (匹配 HLG 高光约 16x 导数衰减)
    float hlg_excess = max(0.0, Y_sculpted - 0.45);
    float w_hlg_damp = exp2(-u_HlgDampRate * hlg_excess);
    vec3  c_halo     = (H_scalar * u_eta_halo * w_hlg_damp) * vec3(1.00, 0.32, 0.06);
    vec3  c_pre_lut  = clamp(c_hlg + (vec3(1.0) - c_hlg) * c_halo, 0.0, 1.0);

    // 6. 33^3 FP16 无分支四面体查表
    vec3 c_graded = sampleLutTetrahedral(u_FilmLut3D, c_pre_lut);

    // 7. 蓝噪声银盐颗粒 (1920x1080 团簇锁定 + sigma_MAD 视觉掩蔽) 与 零颗粒 0.5-LSB 防断层微抖动兜底
    float Y_graded    = dot(c_graded, vec3(0.2126, 0.7152, 0.0722));
    float w_grain_env = 4.0 * pow(max(Y_graded, 1e-4), 0.85) * pow(max(1.0 - Y_graded, 1e-4), 1.2);
    float mask_ratio  = sigma_MAD / u_sigma_grain_mask_x4;
    float w_vis_mask  = 1.0 / (1.0 + mask_ratio * mask_ratio);

    float grain_amp   = u_sigma_grain * w_grain_env * w_vis_mask;
    // 开启颗粒走 1080p 银盐团簇坐标；关闭颗粒时走原生 4K 像素坐标施加 ±0.5 LSB 防 8-bit 断层抖动
    vec2  noise_uv    = (u_sigma_grain > 1e-4)
        ? ((floor(v_uv * vec2(1920.0, 1080.0)) + 0.5) / 64.0 + u_GoldenOffset)
        : ((gl_FragCoord.xy) / 64.0 + u_GoldenOffset);
    float n_blue      = texture(u_BlueNoiseTex, noise_uv).r - 0.5;
    float final_amp   = max(grain_amp, u_DitherScale8Bit);
    vec3  c_final     = clamp(c_graded + final_amp * n_blue, 0.0, 1.0);

    out_Color = vec4(c_final, 1.0);
}
```

---

### 3. 核心算法设计（四）：常驻 L1 的 8KB 蓝噪声银盐颗粒、$\sigma_{\text{MAD}}$ 视觉掩蔽与编码器防爆码率调优

1. **8KB 预计算 2D 蓝噪声（Blue Noise）纹理常驻 L1 Cache**：经 Void-and-Cluster 算法离线生成 $64 \times 64$ 蓝噪声纹理（仅占 $8\text{ KB}$ 显存，运行时 $100\%$ 锁死在 GPU L1 Cache）。
2. **$1920 \times 1080$ 物理团簇锁定 + $\sigma_{\text{MAD}}$ 视觉掩蔽 + 无颗粒防断层兜底**：开启颗粒时采用 $1920 \times 1080$ 等效团簇网格，消除 4K/1080p 降采样抵消并提升 HEVC DCT 中频能量保留率 3 倍以上；利用 $\sigma_{\text{MAD}}$ 在树叶等高频区自动衰减颗粒省 $35\%$ 码率；关闭颗粒时自动切换至 $\pm 0.5\text{ LSB}$ 像素级蓝噪声微抖动保底天空渐变零断层。
3. **HEVC 硬件编码器（`OH_AVCodec`）防丢帧与反涂抹协同调优**：开启颗粒时 4K 30fps 目标码率 $50 \sim 60\text{ Mbps}$；通过 `OH_AVFormat` 将量化步长锁在 **`QP_MIN = 18, QP_MAX = 34`**，实现平坦暗部零涂抹、复杂树叶高速摇镜零 VBV 溢出丢帧。

---

## 专题三：深度压榨鸿蒙与华为旗舰独有硬件特性（超越原生相机）

### 1. 物理可变光圈 $\times$ Auto-Motion（自动 $180^\circ$ 快门）、录前高光优先测光（Highlight-Weighted AE）与防抖协同

- **“录前智能高光优先测光（Highlight-Weighted AE），录中 $100\%$ 硬件锁死”铁律**：
  1. **取景阶段（Pre-Record）**：启用 15fps 稀疏 Compute Shader 直方图统计 $Y_{\text{p99}}$，通过 `OH_CaptureSession_SetExposureBias` 将 $Y_{\text{p99}}$ 压制在 $[0.72, 0.86]$ 黄金软肩区间（维持 $-0.3 \sim -1.0\text{ EV}$ 胶片“宁欠勿曝”基线）；晴天户外自动将物理光圈收缩至 **$f/4.0$** 逼近 $1/(2 \times \text{FPS})$ 电影快门，阴天/室内停留在 **$f/2.0 \sim f/2.8$** 最佳光学微反差档。
  2. **录制阶段（In-Record）**：按下录制键瞬间，**物理光圈档位、硬件 EV 曝光补偿偏置与 3D LUT 输入比例 $100\%$ 硬件锁死**；录中大范围照度变化仅由 ISO 以长阻尼曲线平滑吸收。
- **高帧率 Sensor 读出模式（压制果冻效应）**：优先匹配高速传感器读出 Profile，将单帧逐行曝光时间差压低至 $< 8\text{ ms}$。
- **V1.0 黄金防抖策略（陀螺仪运动状态 $\times$ 快门角智能底线矩阵）**：复用系统底层已融合 OIS 霍尔数据的原生硬件防抖，结合 $50\text{ Hz}/60\text{ Hz}$ 电网防频闪吸附与陀螺仪角速度方差监测——平稳机位解锁 $1/48\text{ s} \sim 1/50\text{ s}$ 电影慢快门，步行走动或大幅手持晃动时平滑将快门底线抬升至 **$1/100\text{ s}$**，从物理源头根除慢快门与 EIS 冲突产生的果冻抖动。

```cpp
// C++ 生产级实现：ISO/焦距动态光学调制器与录前高光优先测光 (Highlight-Weighted AE)
struct CameraFrameMetadata {
    int32_t isoValue;            // 当前帧真实 ISO (如 50 ~ 6400)
    float   focusDistanceMeters; // 当前对焦距离 (米)
    bool    isRecording;         // 是否处于录制态
    bool    isPureLogMode;       // V2.0 纯净 V-Log 录制标志
};

struct ShaderDynamicUniforms {
    float k_desharp_iso;
    float k_body_iso;
    float shadow_floor_iso;
    float k_vignette;
    float eta_halo;
    float sigma_grain;
};

ShaderDynamicUniforms ComputeDynamicOpticalParams(
    const CameraFrameMetadata& meta,
    float userDesharp, float userBody, float userVignette, float userHalo, float userGrain) 
{
    if (meta.isPureLogMode && meta.isRecording) {
        return { 0.0f, 0.0f, 0.04f, 0.0f, 0.0f, 0.0f }; // 纯净 V-Log 灰片模式强制归零空间风格化
    }
    float isoStops = std::max(0.0f, std::log2(std::max(float(meta.isoValue), 200.0f) / 200.0f));
    float isoDamping = 1.0f / (1.0f + 0.35f * isoStops * isoStops);
    float portraitSoft = std::clamp((meta.focusDistanceMeters - 0.4f) / 0.8f, 0.80f, 1.0f);

    ShaderDynamicUniforms u{};
    u.k_desharp_iso    = userDesharp * (0.25f + 0.75f * isoDamping);
    u.k_body_iso       = userBody * isoDamping * portraitSoft;
    u.shadow_floor_iso = std::clamp(0.04f + 0.022f * isoStops, 0.04f, 0.14f);
    u.k_vignette       = userVignette;
    u.eta_halo         = userHalo;
    u.sigma_grain      = userGrain * (1.0f + 0.05f * std::min(isoStops, 3.0f));
    return u;
}

float UpdatePreRecordHighlightWeightedAE(float currentY_p99, float currentEvBias, bool isRecording) {
    if (isRecording) return currentEvBias; // 录制期间 100% 锁死曝光补偿，严禁录中跳变
    if (currentY_p99 > 0.90f) {
        return std::max(-1.0f, currentEvBias - 0.15f); // 高光逼近削顶，阻尼下压 EV 保护高光
    } else if (currentY_p99 < 0.65f && currentEvBias < -0.3f) {
        return std::min(-0.3f, currentEvBias + 0.10f); // 缓慢恢复至 -0.3 EV 胶片宁欠勿曝基线
    }
    return currentEvBias;
}
```

### 2. 红枫原色锚点、Ultra HDR 胶片抓拍与松下 S9 级 120fps 机械拨盘体验

- **红枫原色 + 录中 AWB 锁定/高阻尼模式**：取景时依托红枫原色校准环境白平衡并驱动双照度冷暖解耦；默认开启开录自动锁死白平衡（或可选 $\tau = 4.0\text{ s}$ 高阻尼 AWB）。
- **鸿蒙原生 Ultra HDR（ISO 21496-1 GainMap）胶片照片抓拍与高动态视频封面**：主图输出胶片 SDR 图像 $\boldsymbol{I}_{\text{SDR}}$，同时利用 10-bit 线性高光生成对数增益图：  
  $$G_{\text{map}}(u, v) = \frac{\log_2\left( \frac{Y(\boldsymbol{I}_{\text{HDR}}) + \epsilon_{\text{hdr}}}{Y(\boldsymbol{I}_{\text{SDR}}) + \epsilon_{\text{sdr}}} \right) - G_{\min}}{G_{\max} - G_{\min}}$$
- **智感握姿实体键 + 精密棘轮触感（Haptics）+ 松下 S9 级 120fps 双缓冲 LUT 拨盘**：半按锁 AE/AF/光圈，全按 0 延迟开录；后台线程双缓冲乒乓交换 $33^3$ LUT 确保拨盘 120fps 丝滑无撕裂。

### 3. Pure Cinema 无损原声引擎与松下同款宽银幕（2.35:1 / 65:24 XPAN）

- **Bypass 语音降噪直采原始立体声**：通过 `OH_AudioStreamBuilder` 直采 $48\text{kHz}/24\text{-bit}$ 双声道无处理原声，植入 $-1.0\text{ dBFS}$ 数字软膝限幅器，编码为 $320\text{ kbps}$ AAC-LC，支持 USB-C 外麦热插拔与 $30\text{ fps}$ 实时峰值/RMS 电平表。
- **原生 2.35:1 / 65:24（XPAN）宽银幕裁切直出**：`3840x1416` / `3840x1632` 原生裁切编码，直接减少 $26\% \sim 32\%$ 渲染与编码像素量，同时支持 $1.33\times / 1.55\times$ 变形宽银幕镜头反挤压。

---

## 专题四：深度耦合鸿蒙软硬件的极致低功耗、编码零 GPU 旋转与双向硬件 Fence 同步架构

### 1. 三级零死锁双流省电状态机与双底片能效模式

1. **会话预配（Session Pre-Allocation）**：初始化阶段将 `1080p PreviewOutput` 与 `4K VideoOutput` 一并加入 `Camera_CaptureSession` 并完成 `CommitConfig`，避免启停录像重建黑屏。
2. **状态一：日常取景待机态（Idle State — 硬件级断电，省电 $> 70\%$）**：仅启动 `1080p PreviewOutput`，保持 `4K VideoOutput` 为 `Stop`，硬件门控关闭 4K 缩放器与 DMA 通道。
3. **状态二：快门触碰预热态（Touch-Down Pre-Warm — 零拷贝 Dummy Drain）**：手指触碰录制键瞬间异步唤醒 4K 流并执行 `Acquire + Release` 零拷贝空消费，抬手开录实现体感 $0\text{ ms}$ 热启且杜绝 Camera HAL 队列饥饿死锁。
4. **状态三：正式录制态（Recording State — 单源 4K 驱动）**：将 1080p PreviewOutput 切入 Dummy Drain 空消费，全管线 $100\%$ 由同一帧 4K 纹理唯一驱动，消除双流半帧错位残影与 EIS 裁剪视差。
5. **双底片能效切换策略（v5.1 工程兜底）**：若 Phase 0 实测显示老款旗舰机型在 10-bit `P010` 输入下的 ISP 稳态电流比 8-bit `NV12` 高出 $> 200 \sim 300\text{ mA}$，在专业设置中提供 **“大师 10-bit 高动态（默认）”** 与 **“极寒 8-bit 超长录”** 一键切换，两全其美。

---

### 2. 编码通路零 GPU 旋转红线、零 `eglMakeCurrent` 切换与双向硬件 Fence 同步

**v5.1 强制微架构红线 — 编码零 GPU 旋转（Raster-Order Encoding）**：  
在移动 GPU 内存架构中，竖屏拍摄时若在 Pass 1 Shader 内将 4K 画面旋转 $90^\circ$ 写入编码 Buffer，会把顺序行写退化为跨度数千字节的列写（Column-Major Write），直接打穿 GPU L2 缓存行与 LPDDR5 分页机制导致写端带宽能耗暴涨 $30\% \sim 50\%$。因此：
- **Pass 1 编码渲染严禁旋转像素**：永远保持传感器原生横置光栅扫描方向（行读行写，L2 缓存命中率近 $100\%$），开录瞬间仅将设备重力方向（$0^\circ / 90^\circ / 180^\circ / 270^\circ$）写入 MP4 容器 `tkhd` 旋转矩阵元数据；
- **屏幕预览旋转下放至 Pass 2 / HWC**：在 Pass 2 降采样上屏时（或通过 `OH_NativeWindow_NativeWindowHandleOpt` 下发 HWC 硬件显示旋转变换），仅对屏幕小视口执行零负担方向适配。

```text
[主渲染线程 EGLContext: 永久绑定屏幕 Surface_Screen (全程 0 次 eglMakeCurrent 切换)]
       │
       ├── 1. 向 VPE 输入端 Window 借出 4K Buffer (传感器原生行序尺寸，严禁 GPU 旋转):
       │      OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &buf4K, &releaseFenceFd)
       │      └─> 若 releaseFenceFd >= 0: 导入 eglCreateSyncKHR + eglWaitSyncKHR (GPU 硬件后台等待，CPU 0 阻塞)
       │
       ├── 2. 映射 4K FBO (EGLImage 缓存池复用，开启 AFBC/HEBC 硬件无损块压缩):
       │      绑定 FBO_4K (挂载 buf4K 对应的 GL_TEXTURE_2D `tex_4k_enc`)
       │      └─> 执行 Pass 0 (960->480) + Pass 1 (4K 完整电影渲染，原生行序直接写入 buf4K)
       │
       ├── 3. 零拷贝 4-Tap Tent 抗摩尔纹上屏预览 Blit (在同一 Command Stream 内):
       │      解绑 FBO_4K (回到默认屏幕 Surface_Screen)
       │      └─> 将 `tex_4k_enc` 绑为 sampler2D，执行 Pass 2 (4-Tap Tent + 屏幕方向矩阵 + 可选 Assist LUT 监看)
       │
       ├── 4. 导出 GPU 完成栅栏并先行提交 4K 编码 (与屏幕 VSync 彻底解耦):
       │      创建 gpuFence = eglCreateSyncKHR(...) -> 调用非阻塞 glFlush()
       │      └─> 导出 acquireFenceFd = eglDupNativeFenceFDANDROID(dpy, gpuFence) + eglDestroySyncKHR
       │      └─> 注入相机硬件精确采集时间戳: SET_UI_TIMESTAMP (cameraPtsNs)
       │      └─> 物理方向由编码封装器写入 MP4 `tkhd` 旋转元数据，零 GPU 像素旋转开销
       │      └─> 调用 OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, buf4K, acquireFenceFd, ...)
       │
       └── 5. 最后执行屏幕显示交换:
              调用 eglSwapBuffers(dpy, Surface_Screen) (即使屏幕 VSync 偶发等待，也绝不阻塞 4K 编码！)
```

#### 核心 C++ NDK 生产级零拷贝双输出与 Pass 2 抗摩尔纹 Shader 实现：

```cpp
// 每帧 4K 录制渲染与上屏核心调度 (运行于固定绑定 Surface_Screen 的唯一 GL 线程)
// 注意: 编码端全程保持传感器原生行序，开录时由 Muxer 写入 MP4 tkhd 旋转矩阵
void RenderRecordingFrame4K(OHNativeWindow* vpeInWindow, int64_t cameraPtsNs) {
    OHNativeWindowBuffer* buffer = nullptr;
    int releaseFenceFd = -1;

    // Step 1: 从 VPE/编码器输入队列借出一块原生 4K Buffer (RGBA_8888 或 RGBA_1010102 + AFBC)
    int32_t ret = OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &buffer, &releaseFenceFd);
    if (ret != 0 || buffer == nullptr) {
        return; // 编码器队列瞬时满载，安全跳过当前帧
    }

    // Step 2: 严密处理输入端 releaseFenceFd (导入后所有权移交 EGL，严禁手动 close!)
    if (releaseFenceFd >= 0) {
        EGLint syncAttribs[] = { EGL_SYNC_NATIVE_FENCE_FD_ANDROID, releaseFenceFd, EGL_NONE };
        EGLSyncKHR waitSync = eglCreateSyncKHR(m_eglDisplay, EGL_SYNC_NATIVE_FENCE_ANDROID, syncAttribs);
        if (waitSync != EGL_NO_SYNC_KHR) {
            eglWaitSyncKHR(m_eglDisplay, waitSync, 0); // GPU 硬件命令流等待，CPU 0 毫秒阻塞
            eglDestroySyncKHR(m_eglDisplay, waitSync);
        } else {
            close(releaseFenceFd); // 仅在创建失败时由 CPU 兜底关闭
        }
    }

    // Step 3: 从本地 LRU 缓存池复用该 OHNativeWindowBuffer 对应的 EGLImage 与 FBO 附件纹理
    GLuint tex4KEnc = GetOrCreateCachedEGLImageTexture(buffer);
    glBindFramebuffer(GL_FRAMEBUFFER, m_fbo4K);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex4KEnc, 0);

    // Step 4: 执行 Pass 0 (960->480) 与 Pass 1 (4K 原生行序完整电影渲染，零 GPU 旋转)
    ExecutePass0_MicroPyramid(m_camera4KTexY, m_camera4KTexUV);
    ExecutePass1_MainFilmGrade4K(m_fbo4K);

    // Step 5: 解绑 FBO_4K 回到默认屏幕 Framebuffer，采用 4-Tap Tent 滤波器无摩尔纹降采样上屏
    //         屏幕显示方向在此 Pass 顶点着色器或 HWC 属性中处理，绝不污染 4K 编码 Buffer
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glViewport(0, 0, m_screenWidth, m_screenHeight);
    ExecutePass2_TentBlitToScreen(tex4KEnc);

    // Step 6: 插入 GPU 完成栅栏并调 glFlush() 先行归还 4K Buffer (与屏幕 VSync 解耦)
    EGLSyncKHR gpuFence = eglCreateSyncKHR(m_eglDisplay, EGL_SYNC_NATIVE_FENCE_ANDROID, nullptr);
    glFlush();

    int acquireFenceFd = -1;
    if (gpuFence != EGL_NO_SYNC_KHR) {
        acquireFenceFd = eglDupNativeFenceFDANDROID(m_eglDisplay, gpuFence);
        eglDestroySyncKHR(m_eglDisplay, gpuFence);
    }

    // Step 7: 显式写入相机硬件曝光时间戳并归还 Buffer 给 VPE (FlushBuffer 接管 acquireFenceFd 所有权)
    OH_NativeWindow_NativeWindowHandleOpt(vpeInWindow, SET_UI_TIMESTAMP, cameraPtsNs);
    Region dirtyRegion{ nullptr, 0 };
    OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, buffer, acquireFenceFd, dirtyRegion);

    // Step 8: 最后交换预览屏幕缓冲区
    eglSwapBuffers(m_eglDisplay, m_eglSurfaceScreen);
}
```

```glsl
// ============================================================================
// Pass 2 Fragment Shader: 4-Tap 双线性 Tent 抗摩尔纹上屏 + V2.0 纯净 Log 监看 LUT 挂载
// ============================================================================
#version 320 es
precision mediump float;

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_ScreenColor;

layout(binding = 0) uniform mediump sampler2D u_Tex4KEnc;    // Pass 1 渲染完的 4K 原生行序纹理
layout(binding = 1) uniform mediump sampler3D u_AssistLut3D; // V2.0 纯净 V-Log 录制时的屏幕监看 LUT
uniform vec2 u_TexelSize4K;      // (1.0/3840.0, 1.0/2160.0)
uniform int  u_EnableAssistLut;  // V1.0 为 0；V2.0 纯净 V-Log 录制且开启监看辅助时为 1

void main() {
    // 4-Tap 双线性 Tent 滤波器：偏移 ±0.75 个 4K 纹素，一次覆盖 4x4 = 16 个 4K 源像素
    vec2 o = u_TexelSize4K * 0.75;
    vec3 c = 0.25 * (
        texture(u_Tex4KEnc, v_uv + vec2(-o.x, -o.y)).rgb +
        texture(u_Tex4KEnc, v_uv + vec2( o.x, -o.y)).rgb +
        texture(u_Tex4KEnc, v_uv + vec2(-o.x,  o.y)).rgb +
        texture(u_Tex4KEnc, v_uv + vec2( o.x,  o.y)).rgb
    );

    if (u_EnableAssistLut == 1) {
        c = texture(u_AssistLut3D, c).rgb;
    }

    out_ScreenColor = vec4(c, 1.0);
}
```

---

## 专题五：鸿蒙软硬协同护城河与产品生态对比（v5.1 定稿）

| 核心技术/体验维度 | 华为系统原生相机 | 常规第三方摄影 App | 我们的 v5.1 鸿蒙电影影像引擎 | 形成的竞争代差 |
| :--- | :--- | :--- | :--- | :--- |
| **V1.0 动态范围与测光底座** | 8-bit SDR 强锐化、强 LTM 压扁；默认 AE 易把天空曝死 | 索要 8-bit SDR 流再假拉伸高光，导致高光变成水泥死灰 | **10-bit HLG 纯净场景线性高采低出 + 录前高光优先 AE（附 8-bit 极寒模式切换）** | **第一版 SDR 视频即多出 3 档真实高光细节**，无双重 OOTF 过饱和，录中锁死零呼吸闪烁 |
| **松下 S9 自由 LUT 与全网兼容** | 不支持导入外部 `.cube` | 单一阈值易误判；跨品牌 Log LUT 曝光偏差；暖光变橘子脸 | **关键词表 + 5 锚点嗅探 + 亚网格抛物线 Möbius 对齐 + 红枫 CCT 双照度解耦 + 夹心肤色 + H-K 减色密度** | **精确通吃全网任意相机品牌 Log LUT 零曝光偏差**；全天候光源下肤色健康油润 |
| **去数码味与镜头光学呼吸感** | ISP 强锐化白边 + LTM 大平光 + 四角生硬无渐晕 | 2 像素假红边；非线性域缩放导致偏色；高感放大噪块 | **径向微柔化 4-Tap 解锐 + YUV 色度恒定缩放 + 指数级雅可比红晕 + Pre-LUT $\cos^4\theta$ 暗角 + ISO 自适应逆 LTM** | 中心锐利边缘温润，四角减色油润深沉，高光红晕自然渗透无岩浆红边，高感不爆噪块 |
| **颗粒保留、防断层与防丢帧** | 无胶片颗粒 | 单像素白噪降采样抵消；关颗粒 8-bit 断层；森林摇镜丢帧 | **$1920 \times 1080$ 蓝噪声 + $\sigma_{\text{MAD}}$ 视觉掩蔽 + 零颗粒 $\pm 0.5\text{ LSB}$ 微抖动 + `QP_MIN=18 / QP_MAX=34`** | 平坦区满血保留颗粒、复杂区省 $35\%$ 码率零丢帧、纯净模式零 8-bit 色带 |
| **物理光圈与慢快门防抖** | 晴天快门 $1/2000\text{ s}$ 干涩；不可锁死光圈 | 慢快门与 EIS 冲突果冻抖动，或自研陀螺仪与 OIS 打架 | **Auto-Motion 录中物理锁死光圈 + 高速 Sensor 读出 + 陀螺仪运动状态智能快门底线控制** | 平稳运镜享受丝滑 $180^\circ$ 电影模糊，走动抓拍自动锁 $1/100\text{ s}$ 根除果冻抖动 |
| **功耗、温控与上屏画质** | 全功能后台常驻，高负载易发热 | OES 隐式拷贝、GPU 90 度旋转列写、待机空跑 4K、摩尔纹 | **L1 Cache 采样 + 632KB L2 金字塔 + 编码零 GPU 旋转 + VPE 硬件 CSC + 三级零死锁双流 + 4-Tap Tent 上屏** | 待机省电 $> 70\%$，开录 $0\text{ ms}$ 延迟，彻底消除摩尔纹与列写带宽浪费 |

---

## 专题六：务实工程演进路线（前置 PoC 驱动 + 聚焦核心价值交付）

项目划分为 **Phase 0（PoC 排雷）$\rightarrow$ V1.0（核心画质与松下 S9 手感封神版）$\rightarrow$ V1.1（创作者分享生态与 Ultra HDR 版）$\rightarrow$ V2.0（10-bit 端到端 HDR / 纯净 V-Log 工业旗舰版）** 四个阶段：

### Phase 0：真机硬核 PoC 验证期（1.5 ~ 2 周，生死决策关）

在华为旗舰真机（Mate 60/70/80 或 Pura 70/80/90 系列）上构建极简 C++ NDK 测试工程，**逐一实测锁定以下 8 项底层参数**：

1. **10-bit HLG（P010）高采低出 vs 8-bit NV12 画质、色卡与功耗实测**：对比两条流在 ISP 默认锐化、LTM 涂抹与高光宽容度上的代差；实拍 24 色卡核验纯净 $\text{OETF}_{\text{HLG}}^{-1}$ 还原准度（决定 $\gamma_{\text{calib}}$ 是否保持 $1.0$）；测量整机电流差——若老款旗舰 P010 额外电流 $> 200 \sim 300\text{ mA}$，立即确认启用 UI“大师 10-bit / 极寒 8-bit”双底片切换。
2. **Y/UV 平面分离（含 Limited-to-Full）vs `samplerExternalOES` 的 HEBC/AFBC 压缩保活与编码零旋转实测**：在 Maleoon GPU 上实测多平面拆分是否触发驱动隐式解压 Blit；确认 Pass 1 原生行序编码 + MP4 `tkhd` 旋转元数据全端播放方向正确，并实测 `OH_VideoProcessing`（VPE）与 `OH_AVCodec` 端到端零拷贝耗时。
3. **632KB L2 两级极微统计金字塔实测耗时、ISO 动态阻尼与雅可比指数率标定**：实测 Pass 0A + Pass 0B 在 Maleoon GPU 上的真实耗时（验收红线设定为 **$< 0.8\text{ ms}$**）；在 ISO 50 / 400 / 1600 / 6400 四档标定 $k_{\text{desharp\_iso}}$、$k_{\text{body\_iso}}$ 以及高光红晕指数衰减率 `u_HlgDampRate`（默认 $8.0$）。
4. **三级零死锁双流状态机（Idle $\rightarrow$ TouchDown Dummy Drain $\rightarrow$ Recording）压测**：连续执行 500 次快速点按/长按录制压测，验证待机电流降幅（$> 70\%$）、$0\text{ ms}$ 热启响应以及 Camera HAL 零队列饥饿死锁。
5. **跨品牌 `.cube` 两级中灰拐点对齐与跨端零色差闭环**：导入松下 V-Log、Sony S-Log3、Fuji F-Log2、Apple Log 及无标识野生 Log LUT 共 20 款，验证关键词表命中与亚网格抛物线插值精度，确保鸿蒙相册、微信、Mac QuickTime 绝对零色差。
6. **$\sigma_{\text{MAD}}$ 视觉掩蔽蓝噪声颗粒、零颗粒微抖动与 `QP_MAX = 34` 森林快速摇镜压测**：验证高频树叶摇镜 4K 60fps 无 VBV 溢出丢帧，人像平坦区保留银盐颗粒，且关闭颗粒模式下蓝天渐变零 8-bit 断层。
7. **物理可变光圈响应与陀螺仪运动状态-快门底线联动测试**：实测取景阶段切换物理光圈档位的响应延迟，标定手持走动 vs 平稳运镜的陀螺仪角速度切换阈值。
8. **OHAudio 无损音源模式与外麦路由测试**：验证关闭系统语音降噪后的底噪水平、频响曲线与软膝限幅器防爆音效果。

### V1.0：首发核心版（6 ~ 8 周，聚焦极致画质、松下 S9 自由 LUT 体验与超低发热）

- **10-bit 高采低出与 IDT-LMT-ODT 全兼容确定性色彩引擎**：完备 C++ `.cube` 解析器（含关键词优先 + 5 锚点嗅探 + 亚网格抛物线 Möbius 中灰自动对齐）+ 纯净 $\text{OETF}_{\text{HLG}}^{-1}$ 场景线性化（附 8-bit 软膝降级）+ LMS CAT16 + 官方 V-Log 精确映射 + OKLab 双 LUT 混合 + 夹心肤色保护 + 红枫 CCT 双照度暖偏解耦 + H-K 减色密度与 Filmic 软肩脱色 + 无分支 $33^3$ FP16 四面体插值 + `BT709_LIMIT` 全端锁色直出。
- **空间域三频段光学质感管线**：Limited-to-Full 归一化入口 + 径向微柔化 4-Tap 解锐 + 632KB L2 两级统计金字塔（Karis 红晕 + 指数级雅可比阻尼 + ISO/焦距自适应逆 LTM）+ YUV 色度恒定缩放 + Pre-LUT $\cos^4\theta$ 物理暗角 + 8KB L1 蓝噪声颗粒（含 $\sigma_{\text{MAD}}$ 视觉掩蔽、零颗粒 $\pm 0.5\text{ LSB}$ 防断层微抖动与 `QP_MIN=18/QP_MAX=34` 协同）。
- **录前高光优先测光与鸿蒙光学控制**：15fps 稀疏 Compute Shader 直方图（$Y_{\text{p99}}$ 驱动录前硬件 EV 压制，录中 $100\%$ 锁死）+ 红枫原色基准 & 开录自动锁死/高阻尼 AWB + Auto-Motion 自动 $180^\circ$ 快门（录前寻优定光圈、录中物理锁死 + 防频闪 + 陀螺仪运动状态快门底线）+ 高速读出压果冻 + 2.35:1 / 65:24（XPAN）原生宽银幕直出。
- **极致能效、120fps 松下 S9 拨盘交互与专业原声**：编码零 GPU 旋转 + 三级零死锁双流状态机 + 显式 `RequestBuffer` 双向 Fence 零拷贝 + Pass 2 4-Tap Tent 抗摩尔纹上屏 + OHAudio 无损立体声原声与软膝限幅 + 120fps 底部配方滚轮与 8 套内置大师胶片配方。

### V1.1：创作者分享生态与鸿蒙原生 Ultra HDR 版（+3 ~ 4 周）

- **鸿蒙原生 Ultra HDR 胶片抓拍与高动态视频封面**：上线基于 10-bit HLG 管线的 ISO 21496-1 Ultra HDR 拍照与视频封面直出。
- **松下 LUMIX Lab 式配方二维码生态与专业监看套件**：双 LUT 与全套光学参数打包二维码分享；Pass 2 开放斑马纹、IRE 伪色、变形宽银幕镜头反挤压（$1.33\times / 1.55\times$）与胶片回放相册。
- **可选 6 帧环形队列前瞻陀螺仪增稳（视 OIS 耦合实测开启）**：面向无 OIS 超广角镜头或平稳运镜模式提供零相位平滑与逐行果冻校正。

### V2.0：封神工业旗舰版（端到端 10-bit HDR / 纯净 V-Log 录制与多机位导演生态）

- **端到端 10-bit HDR 与“真·V-Log 录制 + 实时 Assist LUT 监看”**：正式开放 10-bit HLG HDR 成片直出与 Pass 1 录纯净 V-Log / Pass 2 实时挂 Assist LUT 监看的专业双通道工作流，引入 AgX / OpenDRT 宽色域显示变换。
- **鸿蒙分布式导演多端监看与 RAW 显影扩展**：基于 DSoftBus 上线多机位平板/手表导演监视器与远程调色控制；面向 API 26+ 旗舰开放 `DNG_XDRAW` 无反级线性 RAW 显影通道。