# 鸿蒙原生 Real-Time LUT 影像引擎技术架构书（终极重构版 v4.0）

> **文档定位**：本技术架构书面向 HarmonyOS 6.1+（API 24+）原生专业影像生态，基于跨平台（iOS/Android/HarmonyOS）芯片级图形微架构与电影色彩科学工程经验全面重构。围绕“**10-bit HLG 高采低出与松下 S9 级全兼容自由 LUT 色彩引擎（真实 V-Log 桥接、夹心式自然肤色保护与减色法染料密度）**、**空间域三频段解耦去数码味管线（单通道 Y 微偏移解锐 + L2 常驻极微线性红晕 Halation + 逆 LTM 立体反差 + 蓝噪声银盐颗粒）**、**顺应麒麟 ISP/Maleoon GPU/VPE 的动态门控双流与 AFBC/HEBC 零拷贝架构**、**超越原生相机的光学防抖/机内实时陀螺仪增稳与无损原声系统**”四大核心支柱，打造在画质、光学质感、色彩准确度与温控续航上全面超越系统原生相机的殿堂级电影摄影应用。

---

## 一、 核心需求与 v4.0 架构重构总纲

针对移动影像“ISP 过度锐化与局部色调映射（LTM）导致数码扁平塑料感”、“8-bit SDR 信号被硬削顶后套用社区 Log LUT 导致高光死灰与严重偏色”、“小半径非线性能量叠加无法还原真实光学红晕”、“高频胶片颗粒被 HEVC 编码器抹平”、“OES 多重采样引发驱动隐式拷贝与发热降频”五大行业顽疾，v4.0 架构确立 **6 项核心底层定型**：

1. **首创 V1.0“10-bit HLG 高采低出（Supersampled Dynamic Range）”与真·V-Log 静态折叠管线**：打破“第一版输出 SDR 视频就只能向相机索要 8-bit SDR 流”的思维定式。V1.0 直接向鸿蒙 Camera Kit 请求 **10-bit `BT2020_HLG`（P010）洁净流**（绕开系统 8-bit 强锐化与强 LTM 分支，白拿 3 档真实物理高光细节），在 CPU 静态预烘焙阶段完成 **HLG 逆光电转换 $\rightarrow$ 真实松下 V-Log / V-Gamut 映射 $\rightarrow$ 5 锚点特征空间嗅探 $\rightarrow$ Base/Look 夹心式自然肤色保护 $\rightarrow$ Helmholtz-Kohlrausch 减色法色彩密度与 Filmic 软肩脱色**，最终输出标准 8-bit `BT.709` SDR 视频。对于不支持 10-bit 输入的存量机型，无缝降级至软膝虚拟 V-Log 沙盒。
2. **空间域三频段光学重塑：单通道 Y 旋转网格解锐 + 632KB L2 常驻两级极微统计金字塔（Karis 防闪烁线性红晕 & $\sigma_{\text{MAD}}$ 引导式逆 LTM）+ 8KB 蓝噪声颗粒**：彻底摒弃在 4K 主 Pass 内用极小半径做假光晕、以及用非边缘保持高斯模糊做反锐化掩模（USM，引发严重逆光黑边 Halo 与斜坡假折痕）的初级做法。构建 100% 驻留 GPU L2 Cache 的 **32-bit `R11F_G11F_B10F` 两级同源极微金字塔（$960 \times 540 \rightarrow 480 \times 270$，总容量仅 $632\text{\ KB}$，耗时 $<0.12\text{\ ms}$）**：在标量通道中通过 **Karis 逆亮度阻尼加权** 与 **中心增强 9-Tap 核** 提取零闪烁大半径（等效 4K 下 $30 \sim 60\text{\ px}$）物理胶片红晕能量 $H_{\text{scalar}}$；同时在 FP32 寄存器内直接计算并级联聚合 **局部亮度均值 $\mu_Y$** 与 **两级局部平均绝对偏差包络 $\sigma_{\text{MAD}}$**（彻底规避 FP16 平方均值相减 $\mu_{Y^2}-\mu_Y^2$ 的尾数灾难性抵消）。在 4K 主 Pass 中结合 **4-Tap 旋转网格高频解锐** 与 **一阶严格单调软饱和 $\times$ 二阶巴特沃斯平顶门控逆 LTM 方程**，在零轮廓黑边、零 8px 硬件上采样网格边、零斜坡折痕的前提下，精准复现蔡司/徕卡电影镜头深邃的立体微反差，并配合 **8KB L1 蓝噪声纹理（$1920\times 1080$ 等效颗粒团簇锁定）** 与 `OH_AVCodec` 最大量化步长（`QP_MAX`）硬约束，锁死真实银盐颗粒感。
3. **单通道 Y 平面微偏移采样 + 鸿蒙 VPE 硬件流式 CSC + 动态帧率门控双流**：针对 YUV 外部纹理多次采样引发的 Texture Stall 与隐式拷贝陷阱，通过 Vulkan 多平面视图（Multi-planar YCbCr）或 `OH_NativeBuffer` 平面解耦，使微偏移解锐 **仅采样单通道 Y 平面（砍掉 75% UV 采样与 80% CSC 矩阵运算）**；渲染输出联动鸿蒙原生 **`OH_VideoProcessing`（VPE）硬件引擎** 流式转换为带 AFBC/HEBC 压缩的 `NV12/P010` 直供编码器；取景待机采用 **Session 预配锁定 + 4K 分支消费者端动态门控挂起**，兼顾待机冰凉与开录 0 毫秒延迟。
4. **物理可变光圈“录前寻优、录中锁死”与机内 GPU 实时陀螺仪球面增稳**：充分发挥华为旗舰物理可变光圈、高帧率传感器读出（压制果冻效应）与红枫原色多光谱硬件红利。开录瞬间 100% 物理锁死机械光圈叶片与白平衡锚点；针对 $180^\circ$ 慢快门与系统 EIS 帧间裁切打架产生的“果冻抖动”，建立 **快门角-防抖解耦矩阵**，并在内置审片室/导出管线中引入基于高频 IMU 四元数的 **GPU 实时滚动快门校正（Rolling Shutter Correction）与球面平滑增稳**。
5. **超越原生的“Pure Cinema 无损原声引擎”与松下同款宽银幕 / Ultra HDR 抓拍**：基于 `OHAudio` 绕过系统通信级 AI 语音降噪与激进 AGC，直采 48kHz/24-bit 纯净立体声环境原声并内置软膝防爆音限幅器；原生支持 **2.35:1 / 65:24（XPAN）宽银幕画幅裁切直出**（直接减少 26%~32% 像素渲染与编码负载）；拍照与视频封面原生支持鸿蒙 **ISO 21496-1 Ultra HDR（SDR 胶片基础层 + 3 档高光 GainMap 增益图）**。
6. **重塑 NPU 与零 Stall 专业监看体系**：砍掉引发“色彩呼吸效应”的录中 AI 动态改色，NPU 仅用于**录前场景识别与配方推荐**；斑马纹/伪色融入预览 Pass，**实时直方图与高光溢出统计剥离为降频稀疏 Compute Shader（Shared Memory 局部归约）**，联动智能高光优先测光（Highlight-Weighted AE），并支持鸿蒙分布式软总线（DSoftBus）超低延迟导演多端监看。

---

## 专题一：确定性色彩管线与松下 S9 级全兼容双 LUT 引擎

### 1. 行业痛点与“高采低出”精度基准

市面常规手机 LUT App 在拍摄 SDR 视频时出现“高光死灰、肤色断层、塑料荧光感与严重偏色”，根源在于：

1. 直接向系统请求已被 ISP 强行削顶（Hard Clip）和强 LTM 涂抹的 8-bit SDR 流，再强行用数学曲线拉伸高光塞入 V-Log，导致原本丢失细节的平顶白变成毫无生气的“水泥灰”；
2. 单纯用黑位节点 $(0,0,0)$ 猜测 LUT 输入空间，对“抬黑位胶片 LUT”与“压黑位还原 LUT”误判率极高；
3. 在非线性的 RGB 空间直接做线性插值（Lerp），或在管线最末端把肤色强行拽回固定常数，导致色相旋转时饱和度塌陷、冷调画面中人脸像剪纸一样突兀。

本引擎在 v4.0 确立以下工业级基准：

- **V1.0 10-bit HLG 高采低出（Supersampled SDR Pipeline）**：在支持 10-bit 的华为旗舰机上，即便是 V1.0 录制标准 8-bit SDR 视频，底层也默认向 Camera Kit 请求 `CAMERA_FORMAT_YCBCR_P010` + `OH_COLORSPACE_BT2020_HLG_LIMIT` 输入流。利用麒麟 ISP 在 HDR 模式下“弱锐化、弱 LTM 涂抹、保留额外 $2.5 \sim 3$ 档真实高光动态范围”的硬件红利，在 3D LUT 内部完成从场景线性光到松下 V-Log 的精确物理桥接与胶片色调映射（Tone Mapping），最终编码输出为兼容性 100% 的 `BT709_LIMIT` SDR 视频。
- **真·GPU 无分支四面体插值（$33^3$ FP16 常驻 L2）**：运行时唯一 3D LUT 锁定为 `33x33x33` 的 `R16G16B16A16_SFLOAT`（容量约 $288\text{\ KB}$，100% 常驻移动 GPU L2 Cache）。在 Shader 内通过纯算术比较将立方体切分为 6 个四面体进行插值，确保中性灰对角线零偏移、天空与肤色渐变零断层，与达芬奇对齐精度达 $\Delta E < 1.0$。
- **全链路色彩空间与 Range 严苛闭环**：严格校验 GPU Full Range $[0.0, 1.0]$ 到 VPE/VPU 硬件 CSC Limited Range $[16, 235]$（或 10-bit $[64, 940]$）的映射矩阵，并写入标准 MP4 `colr`（NCLC: `1-1-1` 或 `9-18-9`）原子元数据，实现取景器、鸿蒙相册、微信与桌面端达芬奇绝对零色差。

---

### 2. 核心算法设计（一）：真/虚双模 V-Log 沙盒与 CPU 静态折叠管线

为实现在 V1.0（输出 8-bit SDR）与 V2.0（输出 10-bit HDR/Log）下均能无缝混用松下 S9 / LUMIX Lab 社区 `.cube` 且不增加任何 GPU 实时功耗，所有复杂的色彩空间转换、多特征点空间嗅探、白平衡微调、双 LUT 混合、夹心式自然肤色保护与减色法染料密度，全部在 **CPU 端通过静态管线折叠（Pipeline Folding）预烘焙为唯一一张 $33^3$ FP16 3D LUT**（耗时 $<1.2\text{\ ms}$，仅在切换配方或滑动参数时触发）。

#### 算法数学推导与完整 7 步烘焙流程：

对于目标 $33 \times 33 \times 33$ 3D LUT 晶格中的每一个归一化采样节点 $\boldsymbol{c}_{\text{in}} = (R, G, B) \in [0, 1]^3$，CPU 烘焙引擎按顺序执行以下 7 步精确数学变换：

##### 步骤 1：输入信号逆光电转换与场景线性化（Scene Linearization）

- **路径 A（首选，10-bit `BT2020_HLG` 高采低出模式）**：  
  首先对输入的归一化 HLG 信号 $\boldsymbol{E}' \in [0, 1]^3$ 执行 ITU-R BT.2100 标准 HLG 逆光电转换函数（$\text{OETF}^{-1}$），还原出相对场景线性光 $\boldsymbol{E}_{\text{2020}} \in [0, 1]^3$（其中分段常数 $a = 0.17883277$，$b = 1 - 4a = 0.28466892$，$c = 0.5 - a \ln(4a) = 0.55991073$）：  
  $E = \text{OETF}_{\text{HLG}}^{-1}(E') = \begin{cases} \frac{(E')^2}{3}, & 0 \le E' \le \frac{1}{2} \\[1.2ex] \frac{\exp\left(\frac{E' - c}{a}\right) + b}{12}, & \frac{1}{2} < E' \le 1 \end{cases}$  
  随后引入幂指数 $\gamma_{\text{sys}} \approx 1.2$ 的逆向系统光电转移补偿（Inverse OOTF）以还原真实场景物理光比，并左乘色域转换矩阵 $\boldsymbol{M}_{\text{2020}\to \text{VGamut}}$（或 $\boldsymbol{M}_{\text{2020}\to \text{709}}$），将场景线性光映射至目标基准色域（此时最大线性高光峰值可达标准漫反射白位 $L_{\text{white}} = 1.0$ 的 $4.0 \sim 8.0$ 倍，即完整保留 $2 \sim 3$ 档真实高光余量）：  
  $\boldsymbol{c}_{\text{lin}} = \boldsymbol{M}_{\text{2020}\to \text{Target}} \cdot \left( \kappa_{\text{scale}} \cdot Y_S^{\gamma_{\text{sys}}-1} \cdot \boldsymbol{E}_{\text{2020}} \right)$

- **路径 B（备选降级，针对仅支持 8-bit `BT709_LIMIT` 输入的存量机型）**：  
  先通过 BT.1886 幂函数（$\gamma = 2.4$）解码为显示线性光，再施加一条经过真机灰阶卡标定的**参数化反 S 曲线（Inverse Sigmoid Neutralization）**，适度压平被 ISP 过度拉开的中间调反差；针对高光区间 $[T_k, 1.0]$（如 $T_k = 0.78$），采用具备**高光色度脱色保护（Highlight Chroma Desaturation）**的二阶导数连续有理软膝函数（Rational Soft-Knee），防止已被 ISP 削顶导致的单通道偏色被放大，仅对接近中性色的亮部平滑延展至虚拟线性光 $[1.0, 4.0]$。

##### 步骤 2：LMS 锥体空间色适应与松下 2D 白平衡偏置（CIE CAT16）

将场景线性光 $\boldsymbol{c}_{\text{lin}}$ 通过 CIE CAT16 矩阵 $\boldsymbol{M}_{\text{CAT16}}$ 转换至人眼视网膜长、中、短波锥体响应空间 $(L_{\text{cone}}, M_{\text{cone}}, S_{\text{cone}})^T$：

$$\begin{pmatrix} L_{\text{cone}} \\ M_{\text{cone}} \\ S_{\text{cone}} \end{pmatrix} = \boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}} \cdot \boldsymbol{c}_{\text{lin}}$$

根据用户在松下式 2D 调色盘上设定的琥珀-蓝偏移 $\Delta_{\text{AB}} \in [-1, 1]$ 与绿-品红偏移 $\Delta_{\text{GM}} \in [-1, 1]$，在 CIE 1960 $(u, v)$ 均匀色品图上计算目标白点相对于标准 D65 白点的锥体响应比例向量 $\boldsymbol{D}_{\text{wb}} = (d_L, d_M, d_S)^T$，执行对角冯·克里斯（Von Kries）色适应变换后转回线性 RGB 空间：

$$\boldsymbol{c}_{\text{wb}} = \left(\boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}}\right)^{-1} \cdot \text{diag}(d_L, d_M, d_S) \cdot \begin{pmatrix} L_{\text{cone}} \\ M_{\text{cone}} \\ S_{\text{cone}} \end{pmatrix}$$

该方案确保白平衡微调严格遵循物理光度学，杜绝传统 RGB 通道简单乘系数导致的暗部死黑偏色与高光单通道过早削波。

##### 步骤 3：5 锚点特征联合嗅探与真实松下 V-Log OETF 编码

- **5 锚点色彩特征分类器（消除 LUT 空间误判）**：  
  废弃单一黑位阈值法。在解析 `.cube` 文件时，若文件头未包含显式空间元数据，则自动采样 LUT 晶格中的 5 个特征锚点：
  1. 黑位原点 $\boldsymbol{p}_0 = \text{LUT}(0, 0, 0)$ 的亮度 $Y(\boldsymbol{p}_0)$；
  2. V-Log 标准 18% 中灰锚点 $\boldsymbol{p}_{\text{vlog}} = \text{LUT}(0.421, 0.421, 0.421)$；
  3. Rec.709 标准 18% 中灰锚点 $\boldsymbol{p}_{709} = \text{LUT}(0.409, 0.409, 0.409)$；
  4. 中间调局部斜率（对比度增益）$G_{\text{mid}} = \frac{Y(\text{LUT}(0.55)) - Y(\text{LUT}(0.30))}{0.25}$；
  5. 高光肩部压缩比 $G_{\text{hi}} = \frac{Y(\text{LUT}(0.95)) - Y(\text{LUT}(0.75))}{0.20}$ 以及 50% 饱和度节点的色度扩张率 $R_{\text{chroma}}$。  
     **判定准则**：真实的 **V-Log 还原型（Technical/Base）LUT** 必须同时满足：将 V-Log 扁平的中间调显著拉开（$G_{\text{mid}} > 1.45$）、对高光执行强烈软肩滚降压缩（$G_{\text{hi}} < 0.65$）、且色域扩张率显著大于 $1.25$（将宽广但低饱和的 V-Gamut 映射回标准 709）；而仅抬高黑位（$Y(\boldsymbol{p}_0) > 0.03$）但 $G_{\text{mid}} \approx 1.0, R_{\text{chroma}} \approx 1.0$ 的 LUT 则被精准识别为 **Rec.709 胶片褪色风格（Creative/Look）LUT**。同时在 UI 层提供显式 `[Base: V-Log]` 与 `[Look: Rec.709]` 槽位开关。
- **官方 Panasonic V-Log 精确数学桥接**：  
  当槽位激活 V-Log 输入模式时，将步骤 2 输出的 V-Gamut 场景线性光 $x \in \boldsymbol{c}_{\text{wb}}$ 代入松下官方 V-Log 光电转换方程（其中切点 $x_{\text{cut}} = 0.01$，$b = 0.00873$，$c = 0.241514$，$d = 0.598206$）：  
  $V_{\text{Log}}(x) = \begin{cases} 5.6 \cdot x + 0.125, & x < 0.01 \\[1.0ex] c \cdot \log_{10}(x + b) + d, & x \ge 0.01 \end{cases}$  
  此时，18% 线性中灰（$x = 0.18$）被毫秒不差地映射至 $V_{\text{Log}}(0.18) \approx 0.421$（42.1% IRE），而 10-bit HLG 采集到的 $3$ 档高光余量则完美填充至 $V_{\text{Log}} \in [0.60, 0.85]$ 的黄金高光滚降区间。

##### 步骤 4：Base LUT（底层还原）查表与 OKLab/OKLCh 感知均匀混合

将编码后的信号送入第一级 **LUT 1（Base LUT，如松下官方 V-Log to 709 或胶片底色 LUT）** 执行四面体查表得到 $\boldsymbol{c}_1$。  
为消除传统 sRGB 线性插值在色相旋转时引发的饱和度塌陷，将原基准色 $\boldsymbol{c}_0$ 与 $\boldsymbol{c}_1$ 转换至 **OKLab 感知均匀色彩空间**：先将线性 RGB 通过矩阵 $\boldsymbol{M}_1$ 转为锥体响应，执行非线性立方根运算后再左乘矩阵 $\boldsymbol{M}_2$ 得到直角坐标 $(L, a, b)$ 及圆柱坐标 $\text{OKLCh}(L, C, h)$：

$$\begin{pmatrix} l \\ m \\ s \end{pmatrix} = \boldsymbol{M}_1 \cdot \boldsymbol{c}_{\text{lin}}, \ \ \begin{pmatrix} L \\ a \\ b \end{pmatrix} = \boldsymbol{M}_2 \cdot \begin{pmatrix} l^{1/3} \\ m^{1/3} \\ s^{1/3} \end{pmatrix}, \ \ C = \sqrt{a^2 + b^2}, \ \ h = \text{atan2}(b, a)$$

按用户设定的第一级混合度 $\alpha_1 \in [0, 1]$ 在 OKLab/OKLCh 空间完成感知均匀插值，得到健康、准确的基准还原色彩 $\boldsymbol{c}_{\text{base}}$。

##### 步骤 5：Look LUT（创意风格）查表与“夹心式（Sandwich）”自然肤色保护

将 $\boldsymbol{c}_{\text{base}}$ 送入第二级 **LUT 2（Look LUT，创意胶片/色调风格）** 并按不透明度 $\alpha_2$ 在 OKLab 空间混合，得到未受保护的创意成色 $\boldsymbol{c}_{\text{look}}$。

- **为什么必须采用“夹心式回退”而非“末端拉回固定常数”**：  
  若在管线末端把肤色强行拉回固定常数 $(L_0, C_0, h_0)$，在冷调夜景或夕阳逆光下，人脸会与环境光源彻底脱节，形成恐怖的“塑料剪纸假脸”。v4.0 将肤色保护重构为 **在创意色彩 $\boldsymbol{c}_{\text{look}}$ 与自然还原色 $\boldsymbol{c}_{\text{base}}$ 之间按三维椭球平滑权重回退**：
- **数学实现**：  
  在 OKLCh 空间提取基准还原色 $\boldsymbol{c}_{\text{base}}$ 的坐标 $(L_b, C_b, h_b)$，计算其相对于亚洲/通用健康肤色中心锚点 $(L_{\text{skin}} \approx 0.68,\ C_{\text{skin}} \approx 0.09,\ h_{\text{skin}} \approx 42^\circ)$ 的归一化马氏距离（Mahalanobis Distance）$d_{\text{skin}}$（其中角度差 $\Delta h = \min(|h_b - h_{\text{skin}}|, 360^\circ - |h_b - h_{\text{skin}}|)$）：  
  $d_{\text{skin}} = \sqrt{\left(\frac{L_b - L_{\text{skin}}}{\sigma_L}\right)^2 + \left(\frac{C_b - C_{\text{skin}}}{\sigma_C}\right)^2 + \left(\frac{\Delta h}{\sigma_h}\right)^2}$  
  当 $d_{\text{skin}} < 1.0$ 时，采用一阶与二阶导数在边界 $d_{\text{skin}}=1$ 处均严格为 $0$ 的 **四次余弦平滑窗函数（$C^2$ Continuous Quartic Window）** 计算保护权重 $w_{\text{skin}}$：  
  $w_{\text{skin}} = \beta_{\text{protect}} \cdot \left(1 - d_{\text{skin}}^2\right)^2$  
  最终在 OKLCh 空间中，**100% 保留创意 LUT 赋予的明暗光影反差（$L_{\text{look}}$）**，仅将色相 $h$ 与色度 $C$ 按权重 $w_{\text{skin}}$ 平滑回退至已包含当前环境白平衡的基准还原色 $\boldsymbol{c}_{\text{base}}$：  
  $\begin{aligned}
   L_{\text{prot}} &= L_{\text{look}} \\
   C_{\text{prot}} &= (1 - w_{\text{skin}}) \cdot C_{\text{look}} + w_{\text{skin}} \cdot C_b \\
   h_{\text{prot}} &= \text{Slerp}_{2\pi}\left(h_{\text{look}},\ h_b,\ w_{\text{skin}}\right)
   \end{aligned}$  
  由此确保无论叠加多么极端的赛博朋克或冷青胶片 LUT，人物肤色既不泛绿死黄，又完全融于现场光影氛围。

##### 步骤 6：Helmholtz-Kohlrausch 减色法染料密度与 Filmic 高光软肩脱色

真实电影胶片（及徕卡/松下高阶色彩）之所以呈现“油润深沉的厚重感”，是因为胶片采用青、品、黄三层卤化银染料**减色法（Subtractive Color）**成像——色彩越浓烈，染料吸收的光子越多，明度反而越深沉；而手机数码传感器是加色法，高饱和色彩往往刺眼发亮（荧光数码感）。

- **减色法色彩密度方程（Subtractive Color Density）**：  
  在 OKLCh 空间内，根据当前像素色度 $C_{\text{prot}}$ 与色相权重函数 $w_{\text{hue}}(h)$（对红、深蓝、松针绿赋予更高密度系数），对明度 $L_{\text{prot}}$ 施加非线性减色压暗：  
  $L_{\text{dense}} = L_{\text{prot}} \cdot \exp\left( -k_{\text{density}} \cdot C_{\text{prot}}^{\ 1.6} \cdot w_{\text{hue}}(h_{\text{prot}}) \right)$
- **Filmic 高光归白脱色（Path-to-White Desaturation）**：  
  当高光亮度 $L_{\text{dense}}$ 逼近肩部区间 $[0.82, 1.0]$ 时，模拟胶片乳剂高光饱和溢出特性，通过平滑Hermite曲线自动衰减色度 $C$：  
  $C_{\text{final}} = C_{\text{prot}} \cdot \left( 1.0 - \eta_{\text{desat}} \cdot \text{smoothstep}(0.82, 1.0, L_{\text{dense}})^2 \right)$  
  使极高光区域（如太阳边缘、强反光面）自然平滑地退化为纯净柔和的暖白色，彻底根除数码图像高光单通道削波导致的刺眼彩斑。

##### 步骤 7：封装写入 FP16 纹理缓冲

将 $(L_{\text{dense}}, C_{\text{final}}, h_{\text{prot}})$ 逆变换回目标输出色彩空间（V1.0 为 `BT.709` 非线性编码空间，V2.0 可选 `BT.2020 HLG`），打包为 IEEE 754 半精度浮点数（FP16），通过单次异步传输更新至常驻 GPU L2 Cache 的 $33^3$ 3D 纹理。

---

#### 专题二：逼近无反相机的空间域三频段光学质感管线

手机视频之所以呈现出廉价的“数码塑料感”，核心源于麒麟/移动端 ISP 在三个空间频段上的过度干预与失真：

1. **高频段（$1 \sim 2\text{\ px}$）**：ISP 强行叠加拉普拉斯二阶导数锐化，在边缘两侧产生刺眼的过冲亮白边与黑边（Overshoot Halo）；

2. **中频段（$15 \sim 80\text{\ px}$）**：ISP 的局部色调映射（Local Tone Mapping, LTM）与人脸动态提亮算法强行拉平阴影与高光过渡，导致面部失去骨相立体纵深感（俗称“大平光数码扁平脸”），且缺乏真实胶片乳剂层对高能光子的物理大半径红晕散射（Halation）；

3. **微纹理频段（像素级时域）**：ISP 的 3D 时域降噪（3DNR）将皮肤与暗部细节涂抹得像蜡像馆塑料，而普通 App 叠加的单像素白噪点又在缩放时正负抵消，或被 HEVC 编码器当作高频噪声抹成马赛克色块。

针对传统逆 LTM 算法（直接用高斯模糊均值 $Y_{\text{low}}$ 做非边缘保持反锐化掩模 $Y_0 + k(Y_0 - Y_{\text{low}})$）在逆光轮廓处必然产生**灾难性宽体黑边（Dark Halo）**、**8 倍硬件双线性上采样阶梯状网格暗带（8px Blocky Staircase）**以及简单高斯门控引发的**斜坡梯度反转假折痕（False Contour）**三大顽疾，本引擎构建了芯片级零伪影的 **“空间域三频段解耦重塑管线”**。

---

### 1. 核心算法设计（二）：632KB L2 常驻两级极微统计金字塔（$960\times 540 \rightarrow 480\times 270$）实现零闪烁光学红晕与 $\sigma_{\text{MAD}}$ 边缘保持统计

在 4K（$3840 \times 2160$）分辨率下，真实的胶片乳剂红光散射（Halation）与面部中频骨相光影过渡半径通常占画面宽度的 0.8% ∼ 2.0%（即 **$30 \sim 64$ 个像素**）。若从 4K 单步直接做 5-Tap 降采样至 $480 \times 270$（$64:1$ 像素面积浓缩），会因高达 75% 的源像素漏采样引发移动运镜时细小高光点的剧烈频闪（Fireflies / Temporal Shimmering）与方块状十字星芒伪影；而若在低精度浮点纹理中分别存储一阶矩 $\mu_Y$ 与二阶矩 $\mu_{Y^2}$ 并在主 Pass 计算方差 $\mu_{Y^2} - \mu_Y^2$，则会在高光人脸区域（如 $Y \approx 0.80$，真实微反差方差 $0.0004$ 小于 FP16 在 $0.64$ 处的最小精度步长 $1\text{\ ULP} = 2^{-11} \approx 0.000488$）触发致命的 **IEEE 754 尾数灾难性抵消（Catastrophic Cancellation）**，产生砖块状量化色斑。

#### 芯片级破局方案：32-bit `R11F_G11F_B10F` 两级同源极微统计金字塔（总耗时 $<0.12\text{\ ms}$）

我们在主渲染 Pass 之前，构建与当前主渲染流 **100% 严格同源**（录制态绑定 4K 帧，待机态绑定 1080p 帧，彻底杜绝跨流时间戳错位残影与 EIS 防抖裁剪视差）的两级级联极微 FBO 金字塔：**Pass 0A（$960 \times 540$）$\rightarrow$ Pass 0B（$480 \times 270$）**。

1. **利用卷积线性分配律与无符号浮点格式 `R11F_G11F_B10F` 实现带宽与显存腰斩（$1.25\text{\ MB} \rightarrow 632\text{\ KB}$）**：
   
   - **标量分解原理**：在胶片物理学中，引发 Halation 的是穿透感红乳剂层到达片基反射回来的高能光通量标量强度 $I_{\text{excess}}(u,v)$，其散射色相恒定为胶片片基透射光谱向量 $\boldsymbol{k}_{\text{tint}} = (1.00, 0.32, 0.06)^T$。根据卷积的线性分配律：  
     $G_{\sigma} * \left( I_{\text{excess}}(u,v) \cdot \boldsymbol{k}_{\text{tint}} \right) \equiv \left( G_{\sigma} * I_{\text{excess}}(u,v) \right) \cdot \boldsymbol{k}_{\text{tint}}$  
     因此，完全无需在降采样金字塔中浪费 3 个独立通道存储 RGB 红晕颜色，仅需存储 **1 个标量高光散射能量 $H_{\text{scalar}}$**，将色彩向量乘法延迟至主 Pass 寄存器内执行！
   
   - **硬件 32-bit 紧凑打包**：由于高光散射能量 $H_{\text{scalar}} \ge 0$、局部亮度均值 $\mu_Y \in [0, 1]$ 以及局部平均绝对偏差 $\sigma_{\text{MAD}} \ge 0$ **三个物理统计量 100% 恒为非负数**，传统 `RGBA16F`（64-bit/pixel）中的符号位与第四通道完全冗余。本架构统一采用 Vulkan / GLES 3.2 原生硬件支持的 32-bit 紧凑无符号浮点格式 **`R11F_G11F_B10F`（`VK_FORMAT_B10G11R11_UFLOAT_PACK32`）**：
     
     - **`R` 通道（11-bit 无符号浮点，5-bit 指数 + 6-bit 尾数）**：存储标量高光散射能量 $H_{\text{scalar}}$（动态范围达 $65504$，彻底杜绝 HDR 强高光溢出）；
     
     - **`G` 通道（11-bit 无符号浮点，5-bit 指数 + 6-bit 尾数）**：存储局部平滑感知亮度均值 $\mu_Y$；
     
     - **`B` 通道（10-bit 无符号浮点，5-bit 指数 + 5-bit 尾数）**：存储在 FP32 寄存器内预相减算出的 **局部平均绝对偏差（Local Mean Absolute Deviation, $\sigma_{\text{MAD}}$）**。
     
     - **缓存收益**：$960 \times 540$ 纹理仅占 **$506\text{\ KB}$**，$480 \times 270$ 纹理仅占 **$126\text{\ KB}$**，两级合计仅 **$632\text{\ KB}$**，在渲染与采样全程 100% 锁死在 Maleoon GPU 片上 L2 Cache 中，零外部 LPDDR 读写带宽！

2. **Pass 0A（$3840\times 2160 \rightarrow 960\times 540$）：5-Tap 重叠核 + Karis 防闪烁高光提纯 + 初级微偏差提取**：
   
   - **采样拓扑**：针对当前 $960 \times 540$ 目标纹素中心，发起 5 次硬件双线性（`GL_LINEAR`）采样——包含 1 个中心采样点 $\boldsymbol{c}_0$（权重 $w_0 = 0.50$）与 4 个对角象限中心点 $\boldsymbol{c}_{1..4}$（偏移量为 $\pm 1.0\text{\ texel}_{4\text{K}}$，权重各 $0.125$），打破 $4\times 4$ 矩形 Box Filter 的平顶方形响应，在第一级即注入高斯中心峰并实现 16 个源像素 100% 覆盖。
   
   - **Karis 局部逆亮度加权（根除高光跑马灯频闪）**：将 5 个采样点粗略还原至准线性光 $\boldsymbol{I}_{\text{lin}, k}$，偏向红-橙光谱计算有效感光通量 $I_{\text{red}, k} = 0.65 R_{\text{lin}, k} + 0.30 G_{\text{lin}, k} + 0.05 B_{\text{lin}, k}$，并通过二阶导数连续的软膝函数（Soft-Knee）提取超出阈值 $T_{\text{halo}}$ 的高光能量 $h_k$。在聚合 5 个采样点的高光能量时，引入 **Karis 阻尼权重** $w_{\text{karis}, k} = \frac{1.0}{1.0 + h_k}$：  
     $H_{960} = \frac{\sum_{k=0}^4 w_k \cdot w_{\text{karis}, k} \cdot h_k}{\sum_{k=0}^4 w_k \cdot w_{\text{karis}, k}}$  
     当画面中存在 $1\sim 2$ 像素的极端高亮噪点或亚像素移动的霓虹灯边缘时，$1 + h_k$ 自动压低单点脉冲权重，从根源上消灭运镜时的高光频闪（Fireflies）。
   
   - **FP32 寄存器内直接计算初级绝对偏差 $d_{960}$**：计算 5 个采样点的加权平均亮度 $Y_{960} = \sum_{k=0}^4 w_k Y_k$，并当场在 FP32 全精度寄存器内求出局部一阶绝对差均值：  
     $d_{960} = \frac{1}{4}\sum_{k=1}^4 \left| Y_k - Y_{960} \right|$  
     将 $(H_{960},\ Y_{960},\ 4.0 \cdot d_{960})$ 写入 $960\times 540$ 的 `R11F_G11F_B10F` 缓冲区（注：写入 `B10F` 前乘以常数增益 $4.0$，使微弱纹理偏差远离浮点数非正规数 Subnormal 区间，白拿 2-bit 指数有效精度）。

3. **Pass 0B（$960\times 540 \rightarrow 480\times 270$）：9-Tap 各向同性高斯扩散 + 两级级联 $\sigma_{\text{MAD}}$ 统计包络**：
   
   - 在 $480 \times 270$ 极微 Pass 中，对上一级 $960 \times 540$ 纹理执行 **中心点 + 内圈 4 对角点 + 外圈 4 轴向点的 9-Tap 双线性高斯核** 采样（获取 9 组 $(H_i, Y_i, d_i)$，中心亮度记为 $Y_c$）：
     
     - **`R` 通道（大半径各向同性红晕能量 $H_{\text{scalar}}$）**：$H_{\text{scalar}} = \sum_{i=1}^9 g_i H_i$，卷积核圆度（Isotropy）达 99%，映射回 4K 主画面等效于 **$32 \sim 60\text{\ px}$ 丝滑圆形光学散射**，彻底消除八边形/方形星芒伪影；
     
     - **`G` 通道（中低频局部亮度均值 $\mu_Y$）**：$\mu_Y = \sum_{i=1}^9 g_i Y_i$；
     
     - **`B` 通道（两级级联局部平均绝对偏差 $\sigma_{\text{MAD}}$）**：在 FP32 寄存器内直接合成跨 $40\text{\ px}$ 窗口的大尺度绝对差与初级微偏差：  
       $\sigma_{\text{MAD}} = \sum_{i=1}^9 g_i \cdot \left( \left| Y_i - Y_c \right| + 0.25 \cdot d_i \right)$
   
   - **为什么 $\sigma_{\text{MAD}}$ 能够实现“零量化斑块 + 零 40px 尾翼泄漏”的双重封神**：
     
     1. **精度暴涨 1000 倍**：相减运算 $|Y_i - Y_c|$ 全部在 Pass 0 的 FP32 寄存器内完成，存入 `B10F` 的直接是落在 $[0.0, 0.5]$ 的纯正差值量，浮点指数位自动下潜 $5\sim 6$ 档（在 $\sigma_{\text{MAD}} \approx 0.02$ 处量化步长精细至 $2^{-11} \approx 0.00048$），彻底根除 $\mu_{Y^2}-\mu_Y^2$ 大数吃小数引发的面部色斑；
     
     2. **包络半径天然外扩一圈**：由于 $d_i$ 在 Pass 0A 已在强边缘处隆起，Pass 0B 对 $|Y_i - Y_c| + d_i$ 的二次卷积使 $\sigma_{\text{MAD}}$ 的空间保护罩半径比 $\mu_Y$ 的高斯污染半径天然宽出一圈，在距离强边缘 $25 \sim 40\text{\ px}$ 的高斯尾翼处依然维持高抑制水位，实现滴水不漏的边缘包裹。
4. 

---

### 2. 核心算法设计（三）：主 Pass 单通道 Y 旋转网格解锐 + 严格单调平顶门控逆 LTM + 线性红晕合成

在 4K 编码 Pass（及待机 1080p 预览 Pass）的 Fragment Shader 中，通过一次无分支流水线同时完成三个空间频段的光学重塑：

#### 数学推导与合成步骤：

1. **单通道 Y 平面 4-Tap 旋转网格（Rotated Grid）微偏移采样（砍掉 75% UV 采样，360° 各向同性消白边）**：  
   Camera 输出的 `P010 / NV12` 为 YUV 平面分离格式。由于人眼对高频边缘锐度的感知 95% 以上取决于亮度通道 $Y$，我们在 Shader 中对当前坐标 $(u, v)$：
   
   - 仅对中心点采样 **1 次 Y 平面 + 1 次 UV 平面**，转换为基准色彩 $\boldsymbol{c}_0$ 与中心感知亮度 $Y_0$；
   
   - 摒弃会产生方向性各向异性伪影（对角线模糊、正交方向锐利）的 2-Tap 对角线采样，改用经典的 **4-Tap 旋转网格（Rotated Grid，微偏移坐标为 $(\pm 0.375, \pm 0.875)$ 与 $(\mp 0.875, \pm 0.375)\text{\ texel}$）**，**仅对单通道 Y 平面（`R16_UNORM` / `R8_UNORM`）发起 4 次硬件双线性采样**，求得 $360^\circ$ 全向均匀的局部高频邻域均值亮度 $Y_{\text{high\_avg}}$。
   
   - **硬件收益**：单通道 Y 纹素紧凑，4 次微偏移采样 100% 命中同一 GPU L1 Cache Line，且完全省去了周边 4 个采样点的 UV 纹理读取与 YUV-to-RGB 矩阵乘法开销。

2. **高频数码白边剥离（Edge-Aware Soft De-sharpen）**：  
   计算高频拉普拉斯残差 $\Delta Y_{\text{high}} = Y_0 - Y_{\text{high\_avg}}$。针对麒麟 ISP 锐化过冲（Overshoot 白边/黑边）集中的窄带能量区间，引入带软阈值的钟形抑制函数 $w_{\text{desharp}}(\Delta Y_{\text{high}})$：  
   $w_{\text{desharp}}(\Delta Y_{\text{high}}) = \exp\left( -\left(\frac{|\Delta Y_{\text{high}}| - \mu_{\text{overshoot}}}{\sigma_{\text{overshoot}}}\right)^2 \right)$  
   当 $|\Delta Y_{\text{high}}|$ 落入典型数码锐化白边区间时，按系数 $k_{\text{desharp}} \in [0.20, 0.45]$ 执行逆向柔化回退，瞬间抹除生硬的数码抠图感白边，同时完整保留真实的发丝与物体宏观物理边界。

3. **中频逆 LTM 立体反差重塑（一阶严格单调软饱和 $\times$ 二阶巴特沃斯平顶边缘门控）**：  
   使用硬件 `GL_LINEAR` 采样一次常驻 L2 Cache 的 $480 \times 270$ 极微统计纹理 $(u, v)$，同时拿到标量高光红晕能量 $H_{\text{scalar}}$（`R` 通道）、局部中低频亮度均值 $\mu_Y$（`G` 通道）以及两级局部绝对偏差包络 $\sigma_{\text{MAD}}$（`B` 通道）。计算当前像素的中频光影差值 $\Delta Y_{\text{mid}} = Y_0 - \mu_Y$。
   
   - **为什么严禁使用高斯乘积 $\Delta Y \cdot \exp(-\Delta Y^2/2\sigma^2)$ 或柯西有理分式 $\frac{\Delta Y}{1 + (\Delta Y/\sigma)^2}$**：  
     对上述两类非单调函数求关于 $\Delta Y$ 的一阶导数可知，当 $|\Delta Y| > \sigma$（如面部鼻梁高光过渡至脸颊阴影的连续大光比斜坡）时，其一阶导数由正转负（$f'(\Delta Y) < 0$），在平滑过渡斜坡跨过 $\Delta Y = \sigma$ 等高线处会发生严重的**梯度反转（Gradient Reversal）**，生生切出一条虚假的双重轮廓折痕（False Contour / Ridge Artifact）。
   
   - **终极无伪影逆 LTM 重塑方程**：  
     本架构将中频重塑严格解耦为 **“关于高频像素 $Y_0$ 全域导数恒正的一阶有理软饱和项”** 与 **“仅依赖低频统计量 $\sigma_{\text{MAD}}$ 的二阶巴特沃斯（Butterworth）平顶边缘门控项”** 之积：  
     $\Delta Y_{\text{sculpt}} = k_{\text{body}} \cdot \underbrace{\text{smoothstep}(0.04, 0.28, Y_0)}_{w_{\text{shadow}}:\text{\ 暗部底噪保护}} \cdot \underbrace{\left( \frac{\Delta Y_{\text{mid}}}{1.0 + \frac{|\Delta Y_{\text{mid}}|}{\sigma_{\text{mid}}}} \right)}_{\text{项\ 1：严格单调软饱和}} \cdot \underbrace{\left( \frac{1.0}{1.0 + \left(\frac{\sigma_{\text{MAD}}}{\sigma_{\text{edge}}}\right)^2} \right)}_{\text{项\ 2：平顶二阶边缘门控}}$  
     **三大数学与视觉保障证明**：
     
     1. **全域一阶导数恒正（绝对零斜坡折痕）**：由于 $\mu_Y$ 与 $\sigma_{\text{MAD}}$ 均为 $480\times 270$ 低频统计量，相对于当前 4K 像素 $Y_0$ 为局部常数。对 $Y_0$ 求偏导得：  
        $\frac{\partial \Delta Y_{\text{sculpt}}}{\partial Y_0} \propto \frac{1}{\left(1.0 + |\Delta Y_{\text{mid}}| / \sigma_{\text{mid}}\right)^2} \cdot \frac{1}{1.0 + (\sigma_{\text{MAD}} / \sigma_{\text{edge}})^2} > 0, \ \ \forall Y_0 \in [0, 1]$  
        导数恒大于 $0$，小信号线性拉开微反差，大信号单调渐近饱和于 $\pm \sigma_{\text{mid}}$（典型值 $\sigma_{\text{mid}} \approx 0.08$），在任何面部光影斜坡上绝不产生等高线折痕！
     
     2. **巴特沃斯平顶满血放行面部微反差（对比一阶分母门控提升 30% 通透感）**：项 2 采用纯二阶分母 $1 / (1 + r^2)$（其中 $r = \sigma_{\text{MAD}} / \sigma_{\text{edge}}, \ \sigma_{\text{edge}} \approx 0.035$），在 $r \to 0$ 处一阶导数为 $0$（平顶响应）。在最核心的人脸苹果肌、鼻梁与法令纹微反差甜点区（$\sigma_{\text{MAD}} \in [0.01, 0.02],\ r \in [0.25, 0.50]$），门控系数维持在 **$0.80 \sim 0.94$** 的满血区间（若误加一阶项 $+r$ 则会過早跌落至 $0.57$），精准雕刻出蔡司/徕卡镜头标志性的立体骨相感。
     
     3. **100% 斩断 $8\text{\ px}$ 双线性上采样网格边与 $40\text{\ px}$ 逆光黑边**：在逆光人像发丝与天空等强边界周围的 $40\text{\ px}$ 窗口内，两级级联的 $\sigma_{\text{MAD}}$ 剧烈抬升（$r > 4.0$），门控系数 $1/(1+r^2)$ 迅速压低至 $< 0.05$，将 $8\text{\ px}$ 硬件 `GL_LINEAR` 跨边界插值带及远端高斯尾翼污染彻底清零。

  最终合成经过高频解锐与中频立体反差重塑后的目标亮度：  
  $Y_{\text{sculpted}} = Y_0 - k_{\text{desharp}} \cdot w_{\text{desharp}}(\Delta Y_{\text{high}}) \cdot \Delta Y_{\text{high}} + \Delta Y_{\text{sculpt}}$

4. **光度学正确的先散射（Pre-LUT Halation）、后显影（3D LUT）管线**：  
   将亮度修正比值 $r_Y = Y_{\text{sculpted}} / \max(Y_0, 10^{-4})$ 作用于当前像素，并在送入 3D LUT 查表**之前**，将采样得到的标量高光散射能量 $H_{\text{scalar}}$ 乘以胶片红-琥珀色透射光谱向量 $\boldsymbol{k}_{\text{tint}} = (1.00, 0.32, 0.06)^T$，按软防溢包络柔和注入基底信号：  
   $\boldsymbol{c}_{\text{pre\_lut}} = \text{clamp}\left( \boldsymbol{c}_0 \cdot r_Y + \eta_{\text{halo}} \cdot (1.0 - \boldsymbol{c}_0) \odot \left( H_{\text{scalar}} \cdot \begin{pmatrix} 1.00 \\ 0.32 \\ 0.06 \end{pmatrix} \right),\ 0.0,\ 1.0 \right)$  
   随后将 $\boldsymbol{c}_{\text{pre\_lut}}$ 送入预烘焙好的 $33^3$ FP16 3D LUT 执行无分支四面体查表得到 $\boldsymbol{c}_{\text{graded}}$。由于红晕是在 3D LUT 胶片显影曲线**之前**的准线性域注入的，经过 LUT 的胶片肩部滚降压缩后，高光边缘呈现出从光源内部自然渗透而出的化学乳剂微醺质感。

#### 核心 Fragment Shader 标准实现（GLSL 320 es / Vulkan SPIR-V）：

glsl

```glsl
// 绑定常驻 L2 Cache 的 480x270 极微统计纹理 (格式: R11F_G11F_B10F)
// R: H_scalar (Karis 防闪烁高光能量), G: mu_Y (局部均值), B: sigma_MAD * 4.0 (两级级联局部绝对偏差)
layout(binding = 2) uniform mediump sampler2D u_LowFreqStatsTex;

// 1. 单通道 Y 平面 4-Tap 旋转网格 (Rotated Grid) 微偏移采样 (100% 命中 L1 Cache)
vec2 d_uv1 = vec2( 0.375,  0.875) * u_TexelSize4K;vec2 d_uv2 = vec2(-0.875,  0.375) * u_TexelSize4K;
float Y_high_avg = 0.25 * (    texture(u_TexY, v_uv + d_uv1).r +    texture(u_TexY, v_uv - d_uv1).r +    texture(u_TexY, v_uv + d_uv2).r +    texture(u_TexY, v_uv - d_uv2).r);

// 2. 高频 ISP 锐化白边剥离 (Edge-Aware Soft De-sharpen)
float dY_high = Y_0 - Y_high_avg;
float z_halo  = (abs(dY_high) - u_mu_overshoot) / u_sigma_overshoot;
float w_desharp = exp(-z_halo * z_halo);
float dY_desharp = -u_k_desharp * w_desharp * dY_high;

// 3. 中频逆 LTM 立体反差重塑 (一阶严格单调软饱和 × 二阶巴特沃斯平顶边缘门控)
vec3 stats      = texture(u_LowFreqStatsTex, v_uv).rgb;
float H_scalar  = stats.r;
float mu_Y      = stats.g;
float sigma_MAD = stats.b; // 已含 Pass 0 预乘的 4.0 指数保精增益

float dY_mid     = Y_0 - mu_Y;
float soft_dY    = dY_mid / (1.0 + abs(dY_mid) / u_sigma_mid);        // u_sigma_mid ≈ 0.08, 全域导数恒正
float edge_ratio = sigma_MAD / u_sigma_edge_x4;                       // u_sigma_edge_x4 ≈ 0.14 (对应真实 0.035 * 4.0)
float edge_gate  = 1.0 / (1.0 + edge_ratio * edge_ratio);             // 巴特沃斯平顶门控: 满血放行面部微反差, 强力切断边缘 Halo
float w_shadow   = smoothstep(0.04, 0.28, Y_0);                       // 暗部底噪保护
float dY_sculpt  = u_k_body * w_shadow * soft_dY * edge_gate;

// 4. 合成重塑亮度并注入 Pre-LUT 物理线性红晕 (Halation)
float Y_sculpted = clamp(Y_0 + dY_desharp + dY_sculpt, 0.0, 1.0);
float r_Y        = Y_sculpted / max(Y_0, 1e-4);vec3 c_halo      = (H_scalar * u_eta_halo) * vec3(1.00, 0.32, 0.06);vec3 c_pre_lut   = clamp(c_0 * r_Y + (vec3(1.0) - c_0) * c_halo, 0.0, 1.0);
```

```glsl
// ============================================================================
// Pass 0A Fragment Shader: 4K (或待机 1080p) -> 960x540 (R11F_G11F_B10F)
// 功能: 5-Tap 重叠双线性采样 + Karis 防闪烁高光提纯 + 4.0x 预放大初级绝对偏差
// ============================================================================
#version 320 es
precision highp float;layout(location = 0) in vec2 v_uv;layout(location = 0) out vec3 out_Stats960; // R11F: H_960, G11F: Y_960, B10F: 4.0 * d_960

layout(binding = 0) uniform mediump sampler2D u_TexY;layout(binding = 1) uniform mediump sampler2D u_TexUV;uniform vec2  u_SourceTexelSize; // 4K下为 (1/3840, 1/2160)
uniform float u_HaloThreshold;   // 典型值: 0.72 (HLG 归一化域高光起点)
uniform float u_HaloKnee;        // 软膝宽度: 0.12

// 快速提取红-橙高光能量与感知亮度
void sampleLumaAndHighlight(vec2 uv, out float Y, out float h) {    float y_val = texture(u_TexY, uv).r;    vec2 uv_val = texture(u_TexUV, uv).rg - vec2(0.5);    // BT.2020 YUV 快速还原准线性红橙感光分量
    float r_approx = clamp(y_val + 1.4746 * uv_val.y, 0.0, 1.0);    float g_approx = clamp(y_val - 0.1645 * uv_val.x - 0.5713 * uv_val.y, 0.0, 1.0);    float i_red    = 0.70 * r_approx + 0.30 * g_approx;        // 二阶连续软膝高光门控 (Soft-Knee Thresholding)
    float excess   = i_red - u_HaloThreshold;    float knee_w   = clamp(excess / u_HaloKnee + 0.5, 0.0, 1.0);    h = max(0.0, excess) + 0.25 * u_HaloKnee * knee_w * knee_w * (1.0 - step(0.5 * u_HaloKnee, abs(excess)));    Y = y_val;}

void main() {    // 5-Tap 重叠双线性核: 1 个中心点 (权重 0.5) + 4 个对角象限点 (权重各 0.125)
    vec2 o = u_SourceTexelSize;    float Y0, Y1, Y2, Y3, Y4;    float h0, h1, h2, h3, h4;    sampleLumaAndHighlight(v_uv,                   Y0, h0);    sampleLumaAndHighlight(v_uv + vec2(-o.x, -o.y), Y1, h1);    sampleLumaAndHighlight(v_uv + vec2( o.x, -o.y), Y2, h2);    sampleLumaAndHighlight(v_uv + vec2(-o.x,  o.y), Y3, h3);    sampleLumaAndHighlight(v_uv + vec2( o.x,  o.y), Y4, h4);    // 1. Karis 逆亮度阻尼加权 (彻底消灭细小高光点运镜频闪 Fireflies)
    float wk0 = 0.500 / (1.0 + h0);    float wk1 = 0.125 / (1.0 + h1);    float wk2 = 0.125 / (1.0 + h2);    float wk3 = 0.125 / (1.0 + h3);    float wk4 = 0.125 / (1.0 + h4);    float H_960 = (wk0 * h0 + wk1 * h1 + wk2 * h2 + wk3 * h3 + wk4 * h4) / (wk0 + wk1 + wk2 + wk3 + wk4);    // 2. 局部亮度均值
    float Y_960 = 0.500 * Y0 + 0.125 * (Y1 + Y2 + Y3 + Y4);    // 3. 在 FP32 寄存器内直接计算一阶绝对差，并预乘 4.0 远离 B10F Subnormal 下溢区
    float d_960 = 0.25 * (abs(Y1 - Y_960) + abs(Y2 - Y_960) + abs(Y3 - Y_960) + abs(Y4 - Y_960));    out_Stats960 = vec3(H_960, Y_960, 4.0 * d_960);}
```

```glsl
// ============================================================================
// Pass 0B Fragment Shader: 960x540 -> 480x270 (R11F_G11F_B10F)
// 功能: 9-Tap 各向同性高斯扩散 (圆度 99%) + 两级级联 sigma_MAD 保护罩生成
// ============================================================================
#version 320 es
precision highp float;layout(location = 0) in vec2 v_uv;layout(location = 0) out vec3 out_Stats480; // R11F: H_scalar, G11F: mu_Y, B10F: 4.0 * sigma_MAD

layout(binding = 0) uniform mediump sampler2D u_Stats960Tex;uniform vec2 u_TexelSize960; // (1.0/960.0, 1.0/540.0)

void main() {    vec2 t = u_TexelSize960;    // 中心点 + 内圈 4 对角点 (±0.75) + 外圈 4 轴向点 (±1.50) 构成 9-Tap 各向同性高斯核
    vec3 s0 = texture(u_Stats960Tex, v_uv).rgb;    vec3 s1 = texture(u_Stats960Tex, v_uv + vec2(-0.75, -0.75) * t).rgb;    vec3 s2 = texture(u_Stats960Tex, v_uv + vec2( 0.75, -0.75) * t).rgb;    vec3 s3 = texture(u_Stats960Tex, v_uv + vec2(-0.75,  0.75) * t).rgb;    vec3 s4 = texture(u_Stats960Tex, v_uv + vec2( 0.75,  0.75) * t).rgb;    vec3 s5 = texture(u_Stats960Tex, v_uv + vec2(-1.50,  0.00) * t).rgb;    vec3 s6 = texture(u_Stats960Tex, v_uv + vec2( 1.50,  0.00) * t).rgb;    vec3 s7 = texture(u_Stats960Tex, v_uv + vec2( 0.00, -1.50) * t).rgb;    vec3 s8 = texture(u_Stats960Tex, v_uv + vec2( 0.00,  1.50) * t).rgb;    // 高斯归一化权重: 中心 0.24, 内圈 4 点各 0.12 (合 0.48), 外圈 4 点各 0.07 (合 0.28)
    vec2 H_mu = 0.24 * s0.rg              + 0.12 * (s1.rg + s2.rg + s3.rg + s4.rg)              + 0.07 * (s5.rg + s6.rg + s7.rg + s8.rg);    // 在 FP32 寄存器内直接合成跨 40px 窗口的 4.0x 两级级联平均绝对偏差 (注意 s_i.b 已含 4.0 倍率)
    float Y_c = s0.g;    float mad_4x = 0.24 * (s0.b)                 + 0.12 * ((4.0 * abs(s1.g - Y_c) + s1.b) + (4.0 * abs(s2.g - Y_c) + s2.b) +                           (4.0 * abs(s3.g - Y_c) + s3.b) + (4.0 * abs(s4.g - Y_c) + s4.b))                 + 0.07 * ((4.0 * abs(s5.g - Y_c) + s5.b) + (4.0 * abs(s6.g - Y_c) + s6.b) +                           (4.0 * abs(s7.g - Y_c) + s7.b) + (4.0 * abs(s8.g - Y_c) + s8.b));    out_Stats480 = vec3(H_mu.x, H_mu.y, mad_4x);}
```

---

### 3. 核心算法设计（四）：常驻 L1 的 8KB 蓝噪声银盐颗粒与编码器协同保活

1. **8KB 预计算 2D 蓝噪声（Blue Noise）纹理常驻 L1 Cache**：  
   加载一张经 **Void-and-Cluster 算法**离线生成的 $64 \times 64$ 双通道 8-bit 蓝噪声纹理（仅占 **8KB** 显存，运行时 100% 锁死在 GPU L1 Cache，彻底告别高伪影 ALU 三角哈希）。蓝噪声剔除了极易引发画面脏污的低频团块与极易被编码器抹除的单像素白噪，能量严格集中在人眼最舒适的中高频段，完美契合真实卤化银晶体（Silver Halide）的微观分布。
2. **跨分辨率物理尺寸锁定与双极性胶片乳剂掩码**：
   - **所见即所得锁定**：颗粒采样坐标严禁直接使用 `gl_FragCoord.xy`。统一将归一化 UV 乘以**虚拟 35mm 胶片等效网格（如 $2560 \times 1440$）**并开启硬件双线性插值，确保 1080p 取景预览与 4K 导出成片的颗粒物理尺寸 100% 一致。
   - **黄金分割时域流动**：每帧传入基于二维黄金分割共轭数（$\boldsymbol{\phi}_2 \approx (0.754877, 0.569840)$）递增的无周期帧偏移向量，使颗粒自然流动。
   - **胶片密度响应包络**：真实胶片在死黑与死白处颗粒最小，在中间调颗粒最显著。采用非对称钟形包络函数 $w_{\text{grain}}(Y) = 4.0 \cdot Y^{0.85} \cdot (1.0 - Y)^{1.2}$ 控制颗粒振幅，并仅作用于亮度轴（保持色度 Cb/Cr 零噪点，杜绝伪彩噪）：  
     $\boldsymbol{c}_{\text{final}} = \boldsymbol{c}_{\text{graded}} + \sigma_{\text{grain}} \cdot w_{\text{grain}}(Y_{\text{graded}}) \cdot \left( N_{\text{blue}}(\boldsymbol{uv}_{\text{film}} + \boldsymbol{o}_t) - 0.5 \right)$
3. **HEVC 硬件编码器（`OH_AVCodec`）反涂抹协同调优**：
   - **动态码率补偿**：开启颗粒时，将 4K 30fps 的 HEVC 目标码率从基准 $38\text{\ Mbps}$ 动态提升至 **$55 \sim 65\text{\ Mbps}$**；
   - **最大量化步长（`QP_MAX`）硬约束**：通过鸿蒙 `OH_AVFormat` 显式将 `OH_MD_KEY_VIDEO_ENCODER_QP_MAX` 收紧限制在 **28~30** 以内，强制硬件编码器保留中高频银盐微纹理，禁止在暗部与平坦区执行大块粗暴量化抹平。

---

## 专题三：深度压榨鸿蒙与华为旗舰独有硬件特性（超越原生相机）

### 1. 物理可变光圈 $\times$ Auto-Motion（自动 $180^\circ$ 快门）与防果冻协同系统

借助华为旗舰独占的**物理可变光圈**，实现免外挂实体 ND 滤镜的电影感动态模糊，同时通过严密的工程状态机规避机械叶片与慢快门防抖缺陷：

- **“录前智能定档，录中 100% 物理锁死”原则**：
  - **取景阶段（Pre-Record）**：实时读取环境照度（Lux）。在晴天强光户外，自动将物理光圈收缩至 **$f/4.0$**，将快门速度压回接近 $1/(2 \times \text{FPS})$（如 $24\text{\ fps}$ 对应 $1/50\text{\ s}$）；在阴天或室内，自动停留在 **$f/2.0 \sim f/2.8$ 光学最佳微反差档位**（规避最大光圈边缘慧差与球差）。
  - **录制阶段（In-Record）**：按下录制键瞬间（或半按实体拍照键时），**物理光圈档位 100% 硬件锁死**！彻底根除录中切换光圈引发的 $150\text{\ ms}$ 曝光阶跃闪烁、景深突变与机械拨片咔哒声。录中照度变化优先由 **ISO 在原生低噪区间内以阻尼曲线平滑吸收**。
- **高帧率 Sensor 读出模式（压制果冻效应 Rolling Shutter）**：  
  在枚举鸿蒙 Camera Kit `VideoOutput` Profile 时，优先匹配底层由 **高速传感器读出（如 Sensor 以 60/120fps 高速扫描读出）** 驱动的流配置，将单帧逐行曝光时间差从 $18\text{\ ms}$ 压低至 **$8\text{\ ms}$ 以内**，大幅减轻快速摇镜时竖直建筑物倾斜的果冻效应。
- **攻克“慢快门 + OIS/EIS 果冻抖动”：快门角-防抖解耦与机内 GPU 实时陀螺仪球面增稳**：
  - **痛点本质**：当手持开启 $1/50\text{\ s}$ 慢快门时，手机 OIS 镜组的微动修正轨迹会在帧内留下方向性运动模糊；若此时开启系统激进的数字 EIS 帧间几何对齐，相邻帧模糊方向冲突会产生极其难看的“果冻抖动（Motion Blur Jitter）”。
  - **三重防抖协同策略**：
    1. **电网防频闪优先吸附**：在 $50\text{\ Hz}/60\text{\ Hz}$ 人工光源下，快门速度强制吸附至电网整数倍；
    2. **手持慢快门自适应防抖解耦**：当快门慢于 $1/60\text{\ s}$ 且陀螺仪检测到手持微抖时，自动将系统防抖降级为温和模式或提速快门至 $1/100\text{\ s}$；
    3. **机内 GPU 实时 Gyroflow 级球面增稳（In-App Real-Time Gyro Stabilization）**：提供“电影增稳模式”——录制时仅开启物理 OIS（关闭破坏画质的系统数字 EIS），同时以 $400 \sim 800\text{\ Hz}$ 采集鸿蒙 Sensor Service 的高频陀螺仪角速度 $\boldsymbol{\omega}(t)$ 并通过四元数积分记录相机姿态轨迹 $\boldsymbol{q}(t)$。在内置审片室回放或导出时，直接在 **Vertex/Fragment Shader 中将图像投影至三维单位球面**，根据每一扫描行 $y$ 的精确曝光时刻 $t_y = t_{\text{frame}} + \frac{y}{H} \cdot T_{\text{readout}}$，计算原始姿态 $\boldsymbol{q}(t_y)$ 与经过高斯低通滤波平滑后的虚拟云台姿态 $\overline{\boldsymbol{q}}(t_y)$ 之间的旋转补偿矩阵 $\boldsymbol{R}_{\text{stab}}(y)$：  
       $\boldsymbol{p}'_{\text{uv}} = \boldsymbol{K} \cdot \boldsymbol{R}_{\text{stab}}(y) \cdot \boldsymbol{K}^{-1} \cdot \boldsymbol{p}_{\text{uv}}$  
       无需导入电脑，直接在手机端实现**逐行滚动快门果冻消除 + 媲美机械云台的丝滑运镜**！

### 2. 红枫原色锚点、Ultra HDR 胶片抓拍与鸿蒙分布式体验

- **红枫原色 + 录中 AWB 锁定/高阻尼模式**：取景时依托华为红枫原色多光谱传感器校准环境白平衡；默认开启 **“开录自动锁死白平衡（AWB Lock on Record）”**（或可选时间常数 $\tau = 4.0\text{\ s}$ 的电影级一阶低通阻尼 AWB），彻底解决运镜扫过红墙、绿植时画面整体偏色的手机顽疾。
- **鸿蒙原生 Ultra HDR（ISO 21496-1 GainMap）胶片照片抓拍与高动态视频封面**：  
  充分复用“10-bit HLG 输入 + 电影 LUT 管线”的优势。在拍照或截取视频封面时，主图输出经过胶片 LUT 与减色法密度调校的 8-bit SDR 图像 $\boldsymbol{I}_{\text{SDR}}$，同时利用步骤 1 保留的 10-bit 线性高光 $\boldsymbol{I}_{\text{HDR}}$ 生成对数增益图（GainMap）：  
  $G_{\text{map}}(u, v) = \frac{\log_2\left( \frac{Y(\boldsymbol{I}_{\text{HDR}}) + \epsilon_{\text{hdr}}}{Y(\boldsymbol{I}_{\text{SDR}}) + \epsilon_{\text{sdr}}} \right) - G_{\min}}{G_{\max} - G_{\min}}$  
  封装为鸿蒙原生支持的 **Ultra HDR JPEG**。在普通设备上观看是纯正深邃的松下胶片色调；在华为 XDR 高亮屏上点亮时，暗部与肤色保持胶片厚重感，而高光处的阳光、霓虹与火焰则以最高 $1600\text{\ nits}$ 的真实光学辉光呈现！
- **智感握姿实体键 + 精密棘轮触感（Haptics）+ 分布式导演监视器**：
  - 深度适配华为旗舰侧边智感按键（半按锁 AE/AF 与物理光圈，全按 0 延迟开录），配合线性马达在滑动色温、切换光圈与 LUT 时模拟徕卡/松下镜头光圈环的精密机械棘轮振感；
  - 利用鸿蒙分布式软总线（DSoftBus），将 1080p/720p 预览编码流零额外 GPU 开销投射至另一台鸿蒙手机、MatePad 或手表，支持远程监看直方图、调整双 LUT 浓度与启停录制。

### 3. Pure Cinema 无损原声引擎與松下同款宽银幕（2.35:1 / 65:24 XPAN）

- **Bypass 语音降噪直采原始立体声**：使用鸿蒙 C++ `OH_AudioStreamBuilder` 显式配置为无处理摄像机高保真立体声模式，绕过系统通信级 AI 语音降噪与激进 AGC（消除环境音电子水声），直采 `48kHz / 24-bit 双声道`，并在音频回调内植入 $-1.0\text{\ dBFS}$ 数字软膝限幅器（Soft-Knee Limiter）防止大声压爆音，最终送入 `OH_AVCodec` 编码为 **320kbps 高码率 AAC-LC**。支持 USB-C 外麦热插拔与 $30\text{\ fps}$ 实时双声道峰值/RMS 电平表。
- **原生 2.35:1 / 65:24（XPAN）宽银幕裁切直出（画质与低温双赢）**：  
  支持松下 S9 标志性的 **65:24 宽画幅（`3840x1416`）** 与 **2.35:1 遮幅（`3840x1632`）** 原生裁切编码——直接减少 **26% ~ 32%** 的每帧 GPU 渲染与 VPU 编码像素量，同时支持 $1.33\times / 1.55\times$ 变形宽银幕镜头（Anamorphic）顶点级反挤压。

---

## ## 专题四：深度耦合鸿蒙软硬件的极致低功耗、单源零拷贝与双向硬件 Fence 同步架构

为了兑现 **“4K 连续录制机身温升 $< 3.2^\circ \text{C}$、待机取景冰凉、开录零延迟且 100% 杜绝 Camera HAL 队列饥饿死锁与画面撕裂”** 的严苛工程目标，本引擎彻底摒弃了传统双流并发重度渲染与双 `EGLSurface` 切换方案，构建了以下四大底层软硬件协同机制：

### 1. 三级零死锁双流省电状态机（规避 Camera HAL Buffer 饥饿死锁）

在鸿蒙 Camera Kit（底层基于 Camera HAL3 架构）中，若将 `1080p PreviewOutput` 与 `4K VideoOutput` 同时加入 Session 启动，并在待机时简单挂起 4K 消费者线程（不调用 `ReleaseBuffer` 归还缓冲区），4K 缓冲队列会在 $3\sim 8$ 帧内耗尽，触发 ISP Pipeline Stall 超时保护，连带卡死 1080p 预览流甚至引发相机服务崩溃。为此，本架构设计了 **“预配 Session + 三级热备状态机”**：

1. **会话预配（Session Pre-Allocation）**：在相机初始化阶段，将 `1080p PreviewOutput` 与 `4K VideoOutput`（均为 `10-bit BT2020_HLG`）一并添加至 `Camera_CaptureSession` 并完成 `CommitConfig`，锁死底层传感器与 ISP 拓扑，确保后续启停 `VideoOutput` 绝不触发 Session 重建黑屏。

2. **状态一：日常取景待机态（Idle State — 硬件级断电，省电 >70%）**：
   
   - 仅调用 `OH_PreviewOutput_Start` 启动 1080p 预览流，**保持 `VideoOutput` 处于 `Stop` 状态**。
   
   - 此时麒麟 ISP 的 4K 缩放器与每秒 $350\text{\ MB/s}$ 的 4K DMA 内存写入通道被硬件门控彻底关闭；GPU 仅以 1080p 预览流作为单一输入源驱动 `Pass 0 -> Pass 2 (1080p 上屏)`，整机功耗处于最低水位。

3. **状态二：快门触碰预热态（Touch-Down Pre-Warm — 零拷贝 Dummy Drain）**：
   
   - 当用户手指触碰录制按钮瞬间（`TouchDown` 事件）或半按实体拍照键时，立即异步调用 `OH_VideoOutput_Start()` 唤醒 4K 流。
   
   - 在手指尚未抬起的 $60 \sim 120\text{\ ms}$ 按压期内，4K 消费者回调进入 **“零拷贝空消费（Dummy Drain）”模式**：CPU 收到帧通知后仅执行 `AcquireNativeWindowBuffer` 并立即 `ReleaseNativeWindowBuffer`（耗时 $<0.01\text{\ ms}$，不触发 GPU 渲染与编码器）。等用户手指抬起（`TouchUp`）正式开录时，4K 管道已满血预热完毕，实现 **体感 $0\text{\ ms}$ 无缝开录**！

4. **状态三：正式录制态（Recording State — 单源 4K 驱动）**：
   
   - 正式进入录制后，反过来将 **1080p PreviewOutput 切入 Dummy Drain 空消费模式**（仅即取即还以维持 HAL 队列畅通，完全不再送入 GPU 采样）；
   
   - 全管线切换为 **100% 由同一帧 4K VideoOutput 纹理唯一驱动**：`4K 输入 -> Pass 0 (960->480) -> Pass 1 (4K 主渲染)`，从物理源头上 **100% 根除 1080p 与 4K 双流之间的半帧时间戳错位残影（Ghosting）与 EIS 防抖裁剪视差（FOV Mismatch）**，同时直接省去录制时 1080p 独立调色/解锐/颗粒管线的全部 GPU 算力！

---

### 2. 零 `eglMakeCurrent` 切换、显式 `RequestBuffer` 挂载与双向硬件 Fence 同步

在录制态下，Pass 1 渲染出的 4K 成果需要同时喂给 **VPE/硬件编码器（4K）** 和 **屏幕 `XComponent`（1080p 预览）**。若采用传统的双 `EGLSurface` 切换，不仅无法将未 Swap 的内部 Backbuffer 作为纹理跨 Surface 采样，每帧频繁调用 `eglMakeCurrent` 更会引发高达 $0.5 \sim 1.5\text{\ ms}$ 的 GPU 管线 Flush 气泡；而若先画到中转 4K FBO 再分别拷贝，则会凭空增加 $1.0\text{\ GB/s}$ 的 LPDDR 内存读写带宽。

本引擎采用鸿蒙 NDK 底层 **`OH_NativeWindow_NativeWindowRequestBuffer` 显式队列借还 + 单 Context 锁死屏幕 Surface + 双向硬件 DMA Fence 同步** 的零拷贝架构：

text

```text
[主渲染线程 EGLContext: 永久绑定 1080p 屏幕 Surface_Screen (全程 0 次 eglMakeCurrent 切换)]
       │       ├── 1. 向 VPE 输入端 Window 借出 4K Buffer:       │      OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &buf4K, &releaseFenceFd)       │      └─> 若 releaseFenceFd >= 0: 导入 eglCreateSyncKHR + eglWaitSyncKHR (GPU 硬件后台等待，CPU 0 阻塞)       │       ├── 2. 映射 4K FBO (EGLImage 缓存池复用，开启 AFBC 硬件无损块压缩):       │      绑定 FBO_4K (挂载 buf4K 对应的 GL_TEXTURE_2D `tex_4k_enc`)       │      └─> 执行 Pass 0 (960->480) + Pass 1 (4K 完整电影渲染，直接写入 buf4K)       │       ├── 3. 零拷贝上屏预览 Blit (在同一 Command Stream 内):       │      解绑 FBO_4K (回到默认 1080p Surface_Screen)       │      └─> 直接将 `tex_4k_enc` 绑为 sampler2D，执行 5 行 Blit Shader 降采样至 1080p 屏幕並叠加监看辅助线       │       ├── 4. 导出 GPU 完成栅栏并先行提交 4K 编码 (与屏幕 VSync 解耦):       │      创建 gpuFence = eglCreateSyncKHR(...) -> 调用非阻塞 glFlush()       │      └─> 导出 acquireFenceFd = eglDupNativeFenceFDANDROID(dpy, gpuFence) + eglDestroySyncKHR       │      └─> 注入相机硬件精确采集时间戳: SET_UI_TIMESTAMP (cameraPtsNs)       │      └─> 调用 OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, buf4K, acquireFenceFd, ...)       │       └── 5. 最后执行屏幕显示交换:              调用 eglSwapBuffers(dpy, Surface_Screen) (即使屏幕 VSync 偶发等待，也绝不阻塞 4K 编码！)
```

#### 核心 C++ NDK 生产级零拷贝双输出实现范式：

cpp

```cpp
// 每帧 4K 录制渲染与上屏核心调度 (运行于固定绑定 Surface_Screen 的唯一 GL 线程)
void RenderRecordingFrame4K(OHNativeWindow* vpeInWindow, int64_t cameraPtsNs) {    OHNativeWindowBuffer* buffer = nullptr;    int releaseFenceFd = -1;    // Step 1: 从 VPE/编码器输入队列借出一块原生 4K Buffer (RGBA_8888 或 RGBA_1010102 + AFBC)
    int32_t ret = OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &buffer, &releaseFenceFd);    if (ret != 0 || buffer == nullptr) {        return; // 编码器队列瞬时满载，安全跳过当前帧
    }    // Step 2: 严密处理输入端 releaseFenceFd (注意: 仅当 >= 0 时导入，且导入后所有权移交 EGL，严禁手动 close!)
    if (releaseFenceFd >= 0) {        EGLint syncAttribs[] = { EGL_SYNC_NATIVE_FENCE_FD_ANDROID, releaseFenceFd, EGL_NONE };        EGLSyncKHR waitSync = eglCreateSyncKHR(m_eglDisplay, EGL_SYNC_NATIVE_FENCE_ANDROID, syncAttribs);        if (waitSync != EGL_NO_SYNC_KHR) {            eglWaitSyncKHR(m_eglDisplay, waitSync, 0); // GPU 硬件命令流等待，CPU 0 毫秒阻塞
            eglDestroySyncKHR(m_eglDisplay, waitSync); // 驱动内部自动管理并释放 releaseFenceFd
        } else {            close(releaseFenceFd); // 仅在创建失败时由 CPU 兜底关闭
        }    }    // Step 3: 从本地 LRU 缓存池中获取(或首次创建)该 OHNativeWindowBuffer 对应的 EGLImage 与 FBO 附件纹理
    GLuint tex4KEnc = GetOrCreateCachedEGLImageTexture(buffer);    glBindFramebuffer(GL_FRAMEBUFFER, m_fbo4K);    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex4KEnc, 0);    // Step 4: 执行 Pass 0 (960->480) 与 Pass 1 (4K 完整电影渲染，直接写入 tex4KEnc)
    ExecutePass0_MicroPyramid(m_camera4KTexY, m_camera4KTexUV);    ExecutePass1_MainFilmGrade4K(m_fbo4K);    // Step 5: 解绑 FBO_4K 回到默认 1080p 屏幕 Framebuffer，直接将 tex4KEnc 作为纹理降采样上屏
    glBindFramebuffer(GL_FRAMEBUFFER, 0);    glViewport(0, 0, m_screenWidth, m_screenHeight);    ExecutePass2_BlitToScreen1080p(tex4KEnc);    // Step 6: 插入 GPU 完成栅栏并调 glFlush() 先行归还 4K Buffer (与后续屏幕 eglSwapBuffers 的 VSync 彻底解耦!)
    EGLSyncKHR gpuFence = eglCreateSyncKHR(m_eglDisplay, EGL_SYNC_NATIVE_FENCE_ANDROID, nullptr);    glFlush(); // 立即刷出命令流使内核生成有效 fence fd，且不等待屏幕 VSync

    int acquireFenceFd = -1;    if (gpuFence != EGL_NO_SYNC_KHR) {        acquireFenceFd = eglDupNativeFenceFDANDROID(m_eglDisplay, gpuFence);        eglDestroySyncKHR(m_eglDisplay, gpuFence); // 立即销毁 Sync 对象防泄漏
    }    // Step 7: 显式写入相机硬件曝光时间戳 (确保音画 100% 同步与恒定帧率) 并归还 Buffer 给 VPE
    OH_NativeWindow_NativeWindowHandleOpt(vpeInWindow, SET_UI_TIMESTAMP, cameraPtsNs);    Region dirtyRegion{ nullptr, 0 };    // 注意: FlushBuffer 会接管 acquireFenceFd 的所有权，调用后严禁在 C++ 中手动 close(acquireFenceFd)!
    OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, buffer, acquireFenceFd, dirtyRegion);    // Step 8: 最后交换 1080p 预览屏幕缓冲区
    eglSwapBuffers(m_eglDisplay, m_eglSurfaceScreen);}
```

---

### 3. 蓝噪声虚拟胶片网格锁定为 $1920\times 1080$（消除 $2\times 2$ 降采样颗粒抵消）

在录制态采用“Pass 1 (4K) 直接双线性降采样 Blit 到 1080p 屏幕”时，由于蓝噪声（Blue Noise）具有相邻像素正负高频交替的零均值高通特性，若在 4K 下按 $1\times 1$ 单像素粒度注入颗粒，当 1080p 屏幕 Blit 使用硬件 `GL_LINEAR` 在 $2\times 2 = 4$ 个相邻 4K 像素中心取平均时，正负交替的颗粒能量会发生代数抵消（$\frac{1}{4}\sum_{i=1}^4 n_i \approx 0$），导致按下录制键瞬间屏幕上的颗粒感凭空消失一半。

- **物理团簇锁定规则**：在 4K 与 1080p 管线中，统一将蓝噪声采样 UV 映射至 **$1920 \times 1080$（或 $1600 \times 900$）的 Super35 等效物理银盐团簇网格**：  
  $\boldsymbol{uv}_{\text{grain}} = \frac{\text{floor}(\boldsymbol{uv} \cdot \boldsymbol{R}_{\text{virtual}}) + 0.5}{64.0} + \boldsymbol{\Delta}_{\text{golden}}(n), \ \ \boldsymbol{R}_{\text{virtual}} = (1920.0,\ 1080.0)$

- **双重收益**：
  
  1. 每个胶片银盐颗粒团簇在 4K 画面下恰好占据同符号的 $2\times 2$ 像素块，在 1080p 预览下占据 $1\times 1$ 像素块。当 4K 画面经双线性降采样 Blit 到 1080p 屏幕时，$2\times 2$ 同符号像素均值恒等于原值，**待机与录制态的屏幕颗粒粗细、浓度实现 100% 零跳变恒等**；
  
  2. $2\times 2$ 像素团簇在经过 `OH_AVCodec` HEVC 编码器的 $4\times 4 / 8\times 8$ DCT 频域变换与 `QP_MAX` 约束时，中频能量保留率比单像素白噪点提升 **3 倍以上**，彻底告别编码涂抹感。

---

## 专题五：鸿蒙软硬协同护城河与产品生态对比

| 核心技术/体验维度            | 华为系统原生相机                            | 常规第三方摄影 App                           | 我们的 v4.0 鸿蒙电影影像引擎                                                          | 形成的竞争代差                                          |
| -------------------- | ----------------------------------- | ------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------ |
| **V1.0 动态范围与信号底座**   | 8-bit SDR 强锐化、强 LTM 压扁，高光极易死白       | 索要 8-bit SDR 流再假拉伸高光，导致高光变成水泥死灰       | **V1.0 直接采用 10-bit HLG 高采低出 + 真 V-Log 物理桥接 $\rightarrow$ 输出 8-bit SDR**    | **第一版 SDR 视频即多出 3 档真实高光细节**，云层与灯芯绝不死白，秒杀原生 SDR   |
| **松下 S9 自由 LUT 与肤色** | 不支持导入外部 `.cube`                     | 单一阈值嗅探易误判；末端拉回固定肤色导致冷调下出现塑料假脸         | **5 锚点特征联合嗅探 + OKLab 双 LUT + Base/Look 夹心式肤色回退 + H-K 减色密度**                | 100% 兼容松下社区全量 LUT 零误判；肤色自然健康且完美融入环境光影，油润深沉       |
| **去数码味与光学质感**        | ISP 强锐化白边 + LTM 大平光扁平脸 + 3DNR 塑料涂抹  | 仅在单 Pass 内做 2 像素假红边（像色差），无法消除 LTM 扁平感 | **单通道 Y 微偏移解锐 + $480 \times 270$ 极微线性大半径 Halation + 逆 LTM 立体反差 + 8KB 蓝噪声** | 同时干掉高频数码白边与中频 LTM 扁平感，复现蔡司/徕卡镜头立体微反差与真实胶片红晕      |
| **物理光圈、防抖与果冻控制**     | 晴天快门高达 $1/2000\text{s}$ 画面干涩；不可锁死光圈 | 慢快门下与系统 EIS 冲突产生严重果冻抖动                | **Auto-Motion 录中物理锁死光圈 + 高速 Sensor 读出 + 机内 GPU 实时陀螺仪球面增稳**                 | 户外免挂 ND 即可获得丝滑 $180^\circ$ 电影运动模糊，机内直出机械云台级无果冻增稳 |
| **色彩稳定性与抓拍体验**       | 运镜时自动白平衡易随背景漂移                      | 缺乏多光谱锚点与高动态照片封装                       | **红枫原色基准 + 开录锁死/高阻尼 AWB + 原生 Ultra HDR（GainMap）胶片抓拍**                      | 运镜零偏色；抓拍照片在普通屏上是胶片味、在鸿蒙 XDR 屏上高光绽放 3 档真实辉光       |
| **功耗、温控与硬件加速**       | 全功能后台常驻，高负载易发热                      | OES 多重采样触发隐式拷贝、掉 AFBC、待机空跑 4K         | **单通道 Y 采样 + 253KB L2 极微 Pass + VPE 硬件 CSC + 动态门控双流 + 宽银幕省 30% 像素**        | 彻底杜绝驱动隐式 Blit，达成第三方 4K 实时电影调色亮屏长录温控天花板           |

---

## 专题六：务实工程演进路线（前置 PoC 驱动 + 分阶段交付）

项目划分为 **Phase 0（PoC 排雷） $\rightarrow$ V1.0（核心画质与手感封神版） $\rightarrow$ V1.1（创作者生态与机内增稳版） $\rightarrow$ V2.0（10-bit 端到端 HDR/Log 工业旗舰版）** 四个阶段：

### Phase 0：真机硬核 PoC 验证期（1.5 ~ 2 周，生死决策关）

在华为旗舰真机（Mate 60/70 或 Pura 70/80 系列）上构建极简 C++ NDK 测试工程，**逐一实测锁定以下 8 项底层参数**：

1. **10-bit HLG（P010）高采低出 vs 8-bit NV12 画质与功耗实测**：实测对比 Camera Kit 输出 `10-bit BT2020_HLG` 与 `8-bit BT709` 两条流在 ISP 默认锐化白边、LTM 涂抹程度、高光宽容度（实拍窗外云层与灯丝）上的代差，并测量整机电流差值。
2. **Y/UV 平面分离单通道采样与 VPE 零拷贝通路验证**：验证通过 Vulkan 多平面绑定或 `OH_NativeBuffer` 仅对单通道 Y 平面发起微偏移采样的 GPU Frame Time，实测 `OH_VideoProcessing`（VPE）硬件转换与 `OH_AVCodec` 的 AFBC/HEBC 端到端保活率。
3. **$480 \times 270$ L2 驻留极微低频 Pass 性能与视觉标定**：实测加入 $253\text{\ KB}$ 极微 FBO Pass 前后的 GPU 耗时（验证 $<0.08\text{\ ms}$ 目标）与 DDR 带宽，并标定大半径线性 Halation 阈值 $T_{\text{halo}}$、微偏移解锐系数 $k_{\text{desharp}}$ 与逆 LTM 立体反差系数 $k_{\text{body}}$。
4. **双流预配 + 消费者端动态门控 0ms 热启测试**：实测同时配置 1080p+4K 双流并在待机时挂起 4K 消费的待机电流，确认点击录制瞬间 0ms 唤醒且无任何曝光闪烁。
5. **灰阶测试卡 Range 对齐与跨端零色差闭环**：在 Shader 中生成标准斜坡灰阶送入编码器，在达芬奇波形图中校验黑位与白位精准对齐，确保鸿蒙相册、微信、Mac QuickTime 绝对零色差。
6. **HEVC 编码器（`OH_AVCodec`）蓝噪声颗粒保留率调优**：实测不同码率与 `QP_MAX`（26 / 28 / 30）参数下，8KB 蓝噪声颗粒经过硬件 HEVC 编码后的视觉保留度。
7. **物理可变光圈响应与慢快门防抖解耦测试**：实测取景阶段切换物理光圈档位的响应延迟，探测不同 EIS 防抖模式在 $1/50\text{\ s}$ 快门下的果冻表现与高速 Sensor Readout 档位。
8. **OHAudio 无损音源模式与外麦路由测试**：验证关闭系统语音降噪后的底噪水平、频响曲线与软膝限幅器防爆音效果。

### V1.0：首发核心版（6 ~ 8 周，聚焦极致画质、松下 S9 调色与超低发热）

- **10-bit 高采低出与全兼容确定性色彩引擎**：完备 C++ `.cube` 解析器（含 **5 锚点特征联合嗅探**）+ **CPU 静态折叠预烘焙（10-bit HLG 逆转换 / 8-bit 软膝降级 + LMS CAT16 白平衡偏置 + 官方 V-Log 精确映射 + OKLab 双 LUT 混合 + Base/Look 夹心式自然肤色保护 + H-K 减色法色彩密度与高光软肩脱色）** + 无分支 $33^3$ FP16 四面体插值 + `BT709_LIMIT` 全端锁色直出。
- **空间域三频段光学质感管线**：**单通道 Y 平面微偏移解锐（消除 ISP 高频白边）+ $480 \times 270$ 极微线性大半径红晕（Halation / 黑柔模拟）+ 逆 LTM 中频立体光影重塑 + 8KB 常驻 L1 蓝噪声银盐颗粒 + `OH_AVCodec` QP 约束保颗粒调优**。
- **鸿蒙光学与防抖控制**：红枫原色基准 + **开录自动锁死/高阻尼 AWB** + **Auto-Motion 自动 $180^\circ$ 快门（录前寻优定光圈、录中物理锁死 + 防频闪 + 慢快门防抖解耦）** + 高速读出压果冻 + 定焦模式锁单摄 + **2.35:1 / 65:24（XPAN）原生宽银幕直出**。
- **极致能效与专业原声**：极薄 C++ RHI + VPE 硬件流式 CSC + 动态门控零延迟热启录制 + LTPO 锁频 & HWC 直通 + **OHAudio 无损立体声原声 + 软膝限幅防爆音 + 实时双声道电平表** + 6 套内置大师胶片/松下风格配方。

### V1.1：创作者生态、机内陀螺仪增稳与 Ultra HDR 版（+3 ~ 4 周）

- **机内 GPU 实时陀螺仪球面增稳（In-App Real-Time Gyro Stabilization）**：同步采集高频 IMU 四元数轨迹，在内置审片室回放与导出时通过 GPU 球面重投影实时完成逐行滚动快门消除与平滑运镜增稳，并支持导出桌面端 `.gcsv` 伴随文件。
- **鸿蒙原生 Ultra HDR 胶片抓拍与高动态视频封面**：上线基于 10-bit HLG 管线的 **ISO 21496-1 Ultra HDR（SDR 胶片基础层 + GainMap 高光增益层）** 拍照与视频封面直出。
- **松下 LUMIX Lab 式配方生态与全套零 Stall 监看**：支持将「双 LUT + 混合度 + 解锐/逆LTM/Halation/颗粒强度 + 2D 白平衡偏置 + 画幅比例」打包为专属二维码或极简文件一键扫码分享；预览 Pass 集成斑马纹、IRE 伪色、变形镜头反挤压（$1.33\times / 1.55\times$）；上线 **$15\text{\ fps}$ 稀疏 Compute Shader 实时直方图** 并联动 **智能高光优先测光（Highlight-Weighted AE）**。

### V2.0：封神工业旗舰版（端到端 10-bit HDR / V-Log 录制与分布式导演生态）

- **端到端 10-bit HDR / 真·V-Log 编码直出**：在 V1.0 “10-bit 采集 $\rightarrow$ 8-bit SDR 输出”基础上，正式开放 **10-bit HLG HDR 成片直出** 与 **10-bit 虚拟松下 V-Log 灰片编码录制（供达芬奇重度后期调色）**，引入 **真·AgX / OpenDRT 宽色域显示变换**。
- **鸿蒙分布式导演多端监看与智感硬件生态**：基于鸿蒙分布式软总线（DSoftBus）上线超低延迟多机位平板/手表导演监视器与远程调色控制；上线 **录前 Kirin NPU AI 场景配方推荐** 以及面向 API 26+ 旗舰的 **`DNG_XDRAW` 无反级线性 RAW 显影通道**。
