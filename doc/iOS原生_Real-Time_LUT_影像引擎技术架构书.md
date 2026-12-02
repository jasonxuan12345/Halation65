# Halation65 iOS 原生 Real-Time LUT 影像引擎技术架构书

**架构文档 v1.0 · 2026-12-02**

Halation65 面向 iPhone 提供实时双 LUT 调色、胶片质感取景和 4K 视频录制。首发版本以稳定的电影帧率、可重复的色彩和长时间录制为目标。系统复用纯 C++17 色彩核心，通过 AVFoundation 采集、Metal 渲染、VideoToolbox 编码，最后由 AVAssetWriter 写入 MOV。

项目当前处于 **M1 Step 5 收口**。Step 1–4 已通过回归，Step 5 的烘焙器和测试已实现。12 月 2 日的 Windows 实测中，双 LUT 烘焙均值仍高于 1.2 ms。Apple Log 相机输入和 iOS 工程仍待接入。**M1 色彩核心冻结后开始 iOS M0，六项真机验证全部通过后实施 iOS M2。** [M1 跟踪记录](../TRACKING_LIST.md) · [Step 5 实测记录](../tests/native_color_unit/step5_seam_results.md) · [iOS 演进方案 §5](Halation65_当前方案路线与iOS平台技术演进方案书.md)

## 一、架构总纲

### 1. 产品范围和平台基线

- 以 LUMIX S9 的操作方式为参考。用户可以导入 `.cube`，分别调节基础还原和创意风格，并在录制前看到组合效果。
- 最低版本为 iOS 17。Camera Control 按系统版本和硬件能力启用。Gain Map 抓拍列入 V1.1。
- 首发默认 4K 24/30 fps，设备支持且真机验证通过时开放 4K60。使用选定的物理镜头和一路相机采集，预览和录制在 GPU 内分流。
- Apple Log 和 HLG 是相机输入。V1.0 默认成片是 10-bit SDR HEVC Main10，另提供 8-bit SDR 兼容档。高动态辅助监看从预览分支处理。
- 跨平台色彩核心负责确定性计算。相机、纹理、显示、编码和文件生命周期由 iOS 工程管理。

### 2. 从相机到屏幕和文件

```mermaid
flowchart LR
    Recipe["Base / Look LUT 与调色参数"] --> Baker["C++17 色彩烘焙"]
    Baker --> LUT["33³ RGBA16F LUT"]
    Camera["AVFoundation 单摄 4K"] --> Planes["Core Video Y / UV 平面映射"]
    Planes --> Pyramid["Pass 0 三级微金字塔与直方图"]
    Planes --> Optical["Pass 1 光学处理与四面体查表"]
    Pyramid --> Optical
    Pyramid --> AE["录前高光优先测光"]
    LUT --> Optical
    Optical --> Preview["1080p 预览纹理"]
    Preview --> Display["Pass 2 旋转、遮罩和显示映射"]
    Display --> Layer["CAMetalLayer / SwiftUI 界面"]
    Optical --> Buffer["4K 编码像素缓冲"]
    Buffer --> VT["VideoToolbox"]
    VT --> Writer["AVAssetWriter · MOV"]
    Audio["同会话音频采集与软膝限幅"] --> Writer
```

| 模块 | 负责的数据和状态 |
| --- | --- |
| `core/color/` | 目标目录。维护 `.cube` 解析、色域变换、白平衡、双 LUT 混合、输出变换和 LUT 烘焙。源码当前位于 `entry/src/main/cpp/color/`。 |
| `ios/Bridge/` | 通过 Objective-C++ 调用 C++，传递配方、错误码和紧凑 LUT 数据。平台图形对象由 iOS 侧持有。 |
| `ios/Camera/` | 探测镜头和格式，配置采集会话，发布带时间戳和色彩附件的帧，处理曝光、白平衡和相机启停。 |
| `ios/Renderer/` | 映射输入帧，维护纹理和在途帧，执行 Metal Pass 0–2，向预览和编码器输出各自的结果。 |
| `ios/Media/` | 管理编码器、音画同步、文件写入及中断后的结束写入。 |
| `ios/UI/` 与 `ios/LutAssets/` | 管理取景控件、录制状态、LUT 导入和配方。每帧画面由 Metal 图层显示。 |

iOS 目标目录随 M0 和后续开发建立。CMake 与 Xcode 引用同一份 C++ 源码，并共享色彩基准数据。[iOS 演进方案 §5.1](Halation65_当前方案路线与iOS平台技术演进方案书.md)

## 专题一、三路相机输入与双 LUT 色彩引擎

### 1. 按实际能力选输入

`CapabilityProbe` 枚举物理镜头、可用格式、帧率、`supportedColorSpaces`、像素格式和防抖能力。渲染层检查纹理能力，媒体层检查编码器和相应像素缓冲。`DeviceTierPolicy` 根据这些结果生成本次会话的配置。系统版本和设备型号用于记录测试结果，功能由能力探测决定。[Apple AVCaptureDevice.Format](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format) · [Apple AVCaptureColorSpace](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace)

| 输入档 | 采集 | 色彩处理 | V1.0 输出 |
| --- | --- | --- | --- |
| S | `.appleLog`、10-bit `x420`，BT.2020 D65 | Apple Log 逆变换到场景线性 | HEVC Main10 SDR。ProRes 按探测结果启用。 |
| A | `.HLG_BT2020`、10-bit `x420` | HLG 逆 OETF，曝光锚点按实拍标定 | HEVC Main10 SDR |
| B | 显式 `.sRGB`、8-bit `420v` | 按已协商的传函解码，使用 M1 8-bit 软膝路径 | 8-bit SDR 兼容档 |

B 档需核对采集附件与 M1 路径 B 的信号假设。输出 8-bit 兼容档与相机采集档独立记录。S/A 档切换到 8-bit 输出时，是否同时改用 B 档采集由产品模式和真机结果决定。现有 `IdtBaseplateMode` 保留 HLG = 0 和 8-bit = 1 的值，Apple Log 相机输入计划新增为 2。仓库已有的 `KnownLogCurveId::kAppleLog` 用于相机曲线和 LUT 识别，与采集底片枚举分开。[现有色彩类型](../entry/src/main/cpp/color/lut_types.h) · [iOS 演进方案 §3.1、§4.1](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 2. 双平面输入与采样坐标

4K `x420` 的 Y 平面用 `r16Unorm`，半分辨率 UV 平面用 `rg16Unorm`。`420v` 使用 `r8Unorm` 和 `rg8Unorm`。Metal 按缓冲的平面索引和实际平面尺寸创建纹理。使用缓冲附件、已协商采集配置和 M0 用例确认色域、矩阵、量程及色度位置。[Apple Core Video Texture Cache](https://developer.apple.com/documentation/corevideo/cvmetaltexturecache-q3j)

| 输入 | 若纹理读数为 `y`、`uv`，归一化为全幅亮度和中心色度 |
| --- | --- |
| 10-bit `x420`，有效位在 16 位高位 | `Y = clamp((65535 × y − 4096) / 56064, 0, 1)`，`C = (65535 × uv − 32768) / 57344` |
| 8-bit `420v` | `Y = clamp((255 × y − 16) / 219, 0, 1)`，`C = (255 × uv − 128) / 224` |

按输入矩阵把 Y′CbCr 转成 R′G′B′。送入 `33³` 烘焙 LUT 的坐标是该采集路径中已全幅归一化的 `[0,1]³` 信号。普通调色通路的逐像素查表与 CPU 烘焙使用同一输入契约。

`TopLeft` 与 `Center` 的 UV 相位不同。根据 `kCVImageBufferChromaLocationTopFieldKey`、纹素中心约定和标定图计算偏移。输出 UV 用 2×2 均值时标记为 `Center`，并在编码结果中核对标签。M0 记录附件缺失时每种格式的实测解释。 [iOS 演进方案 §3.1、§5.3](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 3. 七步烘焙

IDT 将相机信号变成与场景光成比例的数值。LMT 处理风格。ODT 将结果映射到选定的输出色域和传函。处理配方时，CPU 遍历固定网格，把三段计算折叠到一张表。每帧由 GPU 按相同的坐标约定做四面体插值。

| 步骤 | 规则 |
| --- | --- |
| 1. 场景线性化 | Apple Log 用分段逆变换。HLG 仅使用逆 OETF 和经验证的曝光标定，保留场景线性定义。8-bit 进入专用解码与软膝路径。 |
| 2. 色域与白平衡 | 从相机色域转到工作色域。CAT16 在锥体响应空间应用冷暖及绿品红偏移。 |
| 3. Base 输入准备 | 解析 `.cube` 和输入域。已知技术 LUT 使用相应品牌 Log 曲线与色域。无明确标识时按 M1 的五锚点检测、亚网格插值和 Möbius 中灰对齐处理。 |
| 4. Base 混合 | 采样基础还原表，在 OKLab 系列空间按强度混合，并保留 0% 和 100% 的端点语义。 |
| 5. Look 混合与肤色保护 | 在 Base 结果上应用创意表。保留夹心式肤色保护和按照度控制的暖偏衰减。V1.0 iOS 方案要求 Rec.709 Base 和 Look 输出统一按 BT.1886 的 2.4 次幂解码。权重和混合共用同一线性定义。 |
| 6. 色彩密度 | 用 Helmholtz–Kohlrausch 减色密度调节颜色，沿用 M1 的边界和单调性约束。 |
| 7. 输出变换 | V1.0 常规档用 SDR 胶片软肩和 Rec.709 OETF，表内 RGB 为全幅编码值。兼容档用 sRGB 输出传函。HDR、纯 Log 与辅助监看使用独立输出约定。 |

现有 Step 4 决策把 Base/Look 解码列为验证项。iOS 方案采用 2.4 次幂作为实现基线，M1 冻结前使用真实色卡和人像基准验收，再记录最终结果。[M1 指导书](<节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md>) · [DR-008、DR-009](DECISIONS.md) · [iOS 演进方案 §3.1](Halation65_当前方案路线与iOS平台技术演进方案书.md)

现有 `kSdrRec709Filmic` 已输出 Rec.709 编码值。iOS 常规档查表后直接进入对应的输出处理。兼容档在输出变换处生成 sRGB 编码值，并复用 SDR 软肩和色域处理。M1 冻结前确认兼容输出接口及基准向量。Base/Look 的 BT.1886 解码属于内部混合步骤。成片传函由所选输出档决定。[现有 SDR 输出代码](../entry/src/main/cpp/color/color_science.cpp)

#### Apple Log 参考值

令 $P$ 为归一化的 Apple Log 信号，$R$ 为对应的场景线性分量。常数为 $R_0=-0.05641088$、$R_t=0.01$、$c=47.28711236$、$\beta=0.00964052$、$\gamma=0.08550479$ 和 $\delta=0.69336945$。

$$
P_t=c(R_t-R_0)^2 \approx 0.208555316,\qquad
R(P)=
\begin{cases}
R_0, & P<0 \\
R_0+\sqrt{P/c}, & 0\le P<P_t \\
2^{(P-\delta)/\gamma}-\beta, & P\ge P_t
\end{cases}
$$

用这些常数推得线性 18% 中灰对应 $P\approx0.488272459$。当前演进方案列出的近似中灰和切点与公式计算值有差异。相机 Apple Log 解码以公式和 OpenColorIO 参考值测试为准。第三方 LUT 风格表的实测中灰仍走 M1 的识别与对齐规则。[OpenColorIO Apple Log 参考实现](https://raw.githubusercontent.com/AcademySoftwareFoundation/OpenColorIO/main/src/OpenColorIO/transforms/builtins/AppleCameras.cpp#L35-L62)

### 4. C++ 与 Metal 的数据契约

- `LutBaker33::Bake` 接收配方并写入调用者提供的 `BakedLut33`。单张表有 35,937 个 RGBA16F 节点。有效载荷为 287,496 字节，起始地址按 64 字节对齐。
- 节点索引为 `r + 33 × g + 33² × b`，对应 Metal 3D 纹理 x/y/z。上传从 `rgba16f` 开始，每行 264 字节，每层 8,712 字节。对象的对齐尾部填充留在 CPU 侧。
- 3D 纹理使用整数顶点读取加四面体权重。边界点和三个颜色轴与 C++ 参考逐项对照。选用归一化纹理采样坐标的辅助路径按 DR-007 做纹素中心映射 `u = (32c + 0.5) / 33`，并独立验证插值方式。
- 后台只在配方、采集档或标定变化时重新烘焙。提交帧时同时固定 LUT 版本、色彩标定和光学参数。渲染读取上一份完整发布的快照，直到下一份准备完成。

[烘焙接口](../entry/src/main/cpp/color/lut_baker.h) · [像素与 LUT 类型](../entry/src/main/cpp/color/lut_types.h) · [iOS M2 指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

## 专题二、Metal 空间三频段与双输出

### 1. Pass 0 每帧计算空间统计

| 层 | 尺寸与格式 | 用途 |
| --- | --- | --- |
| 0A | 640 × 360 · `rg11b10Float` | 当帧红晕源、局部亮度均值与离散程度。采样帧合并运行 256 桶直方图。 |
| 0B | 320 × 180 · `rg11b10Float` | 为径向微柔化和逆局部色调映射提供中尺度统计。 |
| 0C | 160 × 90 · `r16Float` | 为广域红晕提供低频底图。目标为 4K 下约 45–55 像素的支撑半径，核大小由真机实拍确认。 |

三级原始纹理数据为 1,180,800 字节（约 1.13 MiB）。SLC 是系统级缓存，实际缓存命中率由 Metal GPU Counters 验证。**所有录制帧都运行当帧 Pass 0。** 在 60 fps 下可以每四帧计算一次直方图，给录前 AE 提供约 15 Hz 的 `Y_p99`。直方图与图像统计分别控制频率，CPU 在 GPU 完成对应写入后读已完成槽。

红晕能量在近似场景线性域计算，保留约 0.18 的中灰锚点。软膝后的能量钳位到 `[0,32]` 再进入半精度金字塔。解锐与逆 LTM 使用感知域统计，例如 $Y_{\mathrm{perc}}=\sqrt{\operatorname{clamp}(L_{\mathrm{lin}},0,16)/16}$。实拍同时检查异常强光、夜间路灯和暗部噪声。

### 2. Pass 1 画质顺序和分流

1. **高频**处理径向解锐。中心保留细节，画面边缘使用 4-Tap 微柔化。解锐权重根据镜头、焦距和输入档调节。
2. **中频**用局部均值和离散程度限制逆 LTM，保护高反差边缘和夜景。Apple Log 的解锐与逆 LTM 默认强度低于 HLG 档，幅度在真机上标定。
3. **低频**使用 0C 的红晕底图与固定画幅中心的 $\cos^4\theta$ 暗角。红晕在线性光域混合。按从 0B/0C 提取的红晕源注入低频光晕，并用随亮度上升的指数衰减控制高光中心。映回当前相机信号域后再输入折叠 LUT。
4. **调色和颗粒**先执行四面体查表，再在约定的输出域叠加蓝噪声颗粒。颗粒绑定归一化片门坐标，强度受局部纹理和亮度调节。低差异时序沿用 Q0.32 R₂ 步进。8-bit 编码量化前按接口应用小幅抖动。显示端量化单独处理。
5. **各档 PSO** 通过 Metal Function Constants 预编译，覆盖待机预览、录制双输出、录制免预览、采集格式和必要的画质档。PSO 是预编译的 Metal 管线状态。

| 状态 | Pass 1 写入 |
| --- | --- |
| 待机 | 1080p 网格。Y 使用 2×2 预滤波，UV 使用 1:1 纹素采样并应用相位校准。写入 1080p 预览纹理。 |
| 录制 | 4K 网格。直接写编码池的 Y/UV 两平面。同时以 2×2 归约输出 1080p `bgr10a2Unorm` 预览。 |
| 录制且限制预览频率 | 按预览节奏选择 `NoPreviewWrite`。被跳过的预览帧保留 Pass 0、母片像素和编码时间戳。 |

`quad_shuffle_xor` 的 2×2 线程映射由 GPU 测试确认，输出 UV 每块只写一次。预览颗粒补偿从 1.35 起测，补偿仅作用于预览支路的颗粒项。用同一镜头、曝光和 LUT 在待机切录制时检查锐度、色彩与颗粒连续性。[iOS M2 指导书 Step 3–4](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

### 3. Pass 2 统一上屏

Pass 2 对 1080p 中间纹理做一次线性采样，应用方向、XPAN 取景遮罩、显示色彩映射和可选的 EDR 软钳位。编码像素保持传感器行序，文件方向由视频轨的变换矩阵表达。XPAN 监看遮罩和成片裁切是分别配置的输出选项。 [Apple 视频轨方向变换](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/transform)

SDR 图层采用匹配其输入传函的 Rec.709 显示配置。EDR 辅助监看在 SDR 输出变换之前分支，使用能保留参考白以上高光的监看输出。Pass 2 用 `rgba16Float` 和对应的扩展线性色彩空间上屏。若复用 10-bit UNorm 预览纹理，先确定可逆的监看信号编码，并在 Pass 2 还原线性亮度。监看 LUT 或独立变换的选型、显示信号编码和软钳位在 M0 验证。录制过程中保持图层配置稳定，由 `uMaxEdrHeadroom` 平滑调整输出。[Apple 线性 EDR](https://developer.apple.com/documentation/metal/performing-your-own-tone-mapping) · [Apple HDR 显示色彩空间](https://developer.apple.com/documentation/metal/using-color-spaces-to-display-hdr-content)

### 4. 缓冲所有权与帧同步

- 相机回调交出 `CMSampleBuffer`、采集 PTS、像素缓冲和色彩附件。渲染任务持有输入及其 `CVMetalTexture`，直到 GPU 完成对应命令。待机可压缩积压的预览任务。录制分支保留帧序、PTS 和可观察的失败状态。[Apple CVMetalTexture 生命周期](https://developer.apple.com/documentation/corevideo/cvmetaltexturecachecreatetexturefromimage(_:_:_:_:_:_:_:_:_:))
- 用三份 3D 纹理更新 LUT。CPU 可先发布最新烘焙内容。只有 GPU 已释放引用的纹理槽可上传。三帧在途上限与纹理槽的可写状态分别跟踪。没有空槽时，保留当前完整版本，下一帧继续尝试发布最新配方。
- `FrameUniforms` 在 Swift、Objective-C++ 和 Metal 之间共享布局。用 16 字节对齐、字段偏移和大小断言验证 ABI。每个在途帧持有快照与输入输出引用，耗时记录与该帧的采集时间戳关联。
- 编码池缓冲的交接发生在 GPU 写入完成后。编码阶段继续持有该缓冲直到编码器结束使用。预览和编码资源各自回收，后续帧只有在达到安全复用点后才能使用同一槽。

## 专题三、相机控制、温控和取景界面

### 1. 相机状态和画面稳定

会话选定镜头、色彩空间、像素格式、帧率与防抖后保持稳定。支持时用 `.standard` 防抖。暗角中心固定在画幅 `(0.5, 0.5)`。解锐可根据已验证的内参估计平滑调整，避免防抖裁切变化带动画面四角。

| 状态 | 执行方式 |
| --- | --- |
| 活跃待机 | 相机持续采集，GPU 仅写 1080p 取景。 |
| 60 fps 待机轻睡眠 | 静止约 8 秒后减少预览 GPU 更新，相机帧率保持原配置。 |
| 待机深睡眠 | 静止约 45 秒后缓存并钳位曝光、白平衡参数，遮住取景器，再调用 `stopRunning`。 |
| 唤醒 | 恢复会话和已批准的参数。第 2 帧有效渲染后才撤掉遮罩。 |
| 录制 | 冻结曝光、白平衡、色彩标定和输出方向。正常停录或系统中断交给录制协调器结束写入。 |

录前依据直方图高光百分位控制曝光。以 180° 快门为取景基准，在运动场景提高快门下限。强光超过曝光调整能力时提示使用外置 ND。CCT 暖偏衰减按估计照度门控。$EV_{100}=\log_2(N^2/t)-\log_2(\mathrm{ISO}/100)$。低照度且 CCT 小于 3800 K 时启动衰减，$EV_{100}$ 在 7.0–8.5 区间平滑退出，衰减上限 30%。室内暖灯和夕阳分开采样验收。 [iOS 演进方案 §3.3、§3.5](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 2. 录制温控

以 `ProcessInfo.thermalState` 驱动策略。机身实测温度和功耗用于对照测试。

| 情形 | 预览动作 | 录制动作 |
| --- | --- | --- |
| `.nominal` | 满足显示能力时以采集帧率更新。 | 使用完整处理和编码档。 |
| `.fair` | 4K60 下将预览调到约 30 Hz。以 0.032 秒为呈现间隔起点，约 1.5 秒内把 EDR 余量降至 1.0。 | 继续逐帧运行 Pass 0 和 4K 编码。 |
| 三脚架暗场 | 录制中无触控超过 30 秒且低频陀螺仪确认静止时，可启用约 24 Hz 的暗场预览。亮度乘数从 0.3 起测。第一次点击恢复取景。 | 继承当前热状态的录制档。 |
| `.serious` | 延续低频预览并显示温控状态。 | 切到 1-Tap 解锐和编码速度优先，保住录制帧率。 |
| `.critical` | 显示停录状态。 | 结束提交帧，完成文件封装。 |

0.032 秒、暗场乘数和功耗降幅属于验证参数。M0 记录 59.94/60 fps 的实际呈现节奏、帧间隔和功耗曲线。文件录制状态由录制协调器管理，预览调度只读当前策略。 [iOS 演进方案 §4.2](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 3. SwiftUI 取景与操控

底层由 `CAMetalLayer` 显示实时视频。LUT 滚轮、白平衡调节、三频段控件和录制状态放入独立的 SwiftUI 视图。音频电平等高频数据只刷新对应的 `@Observable` 叶子组件与 `Canvas`。稳态录制时使用 Instruments 核对根视图刷新次数。Camera Control 在系统与硬件均支持的条件下接入，基础拍摄控制由屏幕按钮提供。

## 专题四、编码、音频与文件完整性

### 1. 首帧和像素缓冲

1. 相机格式确定后创建并预热 `VTCompressionSession`。读取编码池的平面布局、像素格式和可映射属性。预热目的是把资源准备移到录制前，耗时和待机功耗由 M0 实测。
2. Pass 1 从经验证的编码池取得缓冲并写入 Y/UV。输出采用视频量程。10-bit 的有效码值为 Y 64–940、Cb/Cr 64–960，中性色度为 512。8-bit 对应 Y 16–235、Cb/Cr 16–240 和中性色度 128。`x420` 量化后将 10-bit 码值写入 16 位高位。用端到端产物核验位宽、颗粒与色度位置。
3. 按下录制键后记住第一帧可提交的采集 PTS，并请求关键帧。编码回调确认首个随机访问帧，以其 PTS 建立文件时间轴。记录从按键到首帧采集、提交、编码回调和写入各阶段耗时。
4. 已压缩视频用 `AVAssetWriterInput(outputSettings: nil)` 写入 MOV。文件写入按视频解码时间与音频采样时间协调。ProRes 通过统一编码接口接入，由 M0 决定采用同类直通或专用缓冲池。

VideoToolbox 的源缓冲属性和编码器属性不一致时，编码器可能转换像素。因此零拷贝要用池属性、帧映射和 Instruments 一起验证。方案中“0.0 ms 开录”的验收含义是首个可录采集帧没有因预热、开文件或等待关键帧而丢失。按键到出帧的实测延迟单独记录。[Apple 编码像素缓冲池](https://developer.apple.com/documentation/videotoolbox/vtcompressionsessiongetpixelbufferpool(_:)) · [Apple 写入预编码样本](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/init(mediatype:outputsettings:))

### 2. 色彩标签与交付

| 输出 | 文件里的目标标签和编码 | 检查方式 |
| --- | --- | --- |
| 常规 SDR | 10-bit HEVC Main10，Rec.709 `1-1-1` | 比对像素缓冲附件、编码输出格式和 MOV `colr`。 |
| 兼容 SDR | 8-bit HEVC Main，`1-13-1`，sRGB 传函 | 校验像素按该传函输出，量化前进行抖动。 |
| ProRes | 支持时使用 422 LT/422，色彩标签与选定编码档一致 | 核对真机支持、输出格式、写入带宽和色彩标签。 |

色彩标签覆盖色域、传函、YCbCr 矩阵和色度位置，并与实际像素编码一致。采集 Apple Log 或 HLG 时，生成的 SDR 文件按 SDR 路径验证。核对 `tkhd` 方向后，使用 QuickTime、达芬奇和目标社交播放环境检查显示差异。[Apple 视频色彩标签](https://developer.apple.com/documentation/avfoundation/tagging-media-with-video-color-information) · [iOS 演进方案 §3.4](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 3. 音频时间线和故障处理

音频从同一 `AVCaptureSession` 的 `AVCaptureAudioDataOutput` 获取，使用会话同步时钟。以 `.measurement` 配置采集，保留音频采样时间。经 −1 dBFS 软膝限幅后，常规档写 AAC-LC，ProRes 档可写 48 kHz/24-bit LPCM。编码首帧确认前暂存少量音频和视频样本。确认后丢弃时间轴开始前的样本，必要时裁去音频包头部的多余采样点。[Apple 采集会话同步时钟](https://developer.apple.com/documentation/avfoundation/avcapturesession/synchronizationclock)

外麦拔出时，在音频切回机身麦前按已测间隙补静音，保持时间轴连续。切后台或收到系统中断后，申请可用的后台时间完成结束写入。录制中监测目标卷可用容量，低于 1.5 GB 时触发保护停录。分别验证写入背压、外麦断开、后台抢救和满盘情形，检查文件可播放并记录丢帧及音画偏移。

## 专题五、平台迁移边界与产品取舍

| 范围 | iOS 架构决策 |
| --- | --- |
| 色彩和光学算法 | 复用 M1 C++ 色彩核心和原方案的空间三频段模型。补 Apple Log 相机 IDT、输出解码契约和 Apple Silicon 回归。 |
| 采集与节流 | 采用物理单摄和一次格式配置。由 GPU 预览分流与相机待机状态减少开销。 |
| 图形与同步 | Core Video 平面映射、Metal Pass 0–2、GPU 完成回调和缓冲所有权替代原平台的 EGL/GLES、VPE 与 Surface 同步。三级金字塔沿用 M2 修订后的尺寸。 |
| 曝光与白平衡 | 使用高光优先 AE、固定镜头参数、白平衡锁定和估计照度门控。强光用外置 ND 处理。 |
| V1.0 产品体验 | 实时双 LUT、取景与成片对齐、24/30 fps 电影档、经验证的 4K60 和长时间录制。 |
| 可验证的性能 | 用真机记录 GPU 耗时、帧间隔、内存、SLC 命中率、功耗和成片质量。以同设备同场景比较。 |

[鸿蒙架构书存档](Archive/鸿蒙/鸿蒙原生_Real-Time_LUT_影像引擎技术架构书/鸿蒙原生_Real-Time_LUT_影像引擎技术架构书_v5.0.md) · [iOS 演进方案与 ADR-iOS-01–09](Halation65_当前方案路线与iOS平台技术演进方案书.md)

## 专题六、开发顺序与验收

### 1. M1 先封板

| 项目 | 验收口径 |
| --- | --- |
| 回归 | PC CTest 在 Debug、Release-LTO 和 ASan 全部通过。补齐 Apple Log 输入参考向量及 Base/Look 解码回归。 |
| 烘焙近似 | FP16 实际表与相同网格的理想 FP64 表比较，统一用四面体插值。全测试集最大 $\Delta E_{00}<0.05$。 |
| 端到端采样 | 对照逐像素 FP64 直算。色卡、肤色、灰阶与色域内斜坡平均 $\Delta E_{00}<0.50$、最大值 $<1.00$。跨 BT.2020 折角的全量程斜坡，平均值 $<0.50$、折叠误差最大值 $<0.05$，端到端最大值不超过理想网格最大值加 0.05。 |
| 性能 | 烘焙热路径零动态分配，Release 按规定配方复测 `<1.2 ms`。记录 CPU、编译选项和耗时统计。 |
| 冻结 | 确认输出表格式、色域与传函后打 Git Tag，供 iOS Xcode 工程引用。 |

精度采用 DR-009 的拆分口径。理想 33³ 网格在全量程 HLG 折角用例中的记录峰值为 1.26834，用于识别网格离散误差。[DR-009](DECISIONS.md) · [Step 5 实测](../tests/native_color_unit/step5_seam_results.md)

### 2. M0 真机验证

| PoC | 实测任务 | 输出 |
| --- | --- | --- |
| 1 · 采集 | 枚举镜头、4K24/30/60、底片、硬编、防抖和可选控制能力。 | 镜头与格式能力表，S/A/B 档选择。 |
| 2 · 位宽和 LUT 切换 | 测 `x420` 有效位、黑白与中性色度码，并在高频切换配方时验证多帧在途。 | 无截断的 10-bit 样本，LUT 资源可安全复用的证据。 |
| 3 · 金字塔和直方图 | 测强光过曝、暗部噪点、256 桶归约、读取时机和单帧 GPU 耗时。 | 光学系数初值，NaN 和时序检查记录。 |
| 4 · 双输出 | 比较 4K 编码写入与 1080p 监看，测 UV 相位、颗粒变化和缓存计数。 | `chromaOffsetUV`、预览颗粒补偿、M0 全管线 GPU 耗时目标 `<5.5 ms` 的实测结果。 |
| 5 · 温控和显示 | 待机睡眠、100 次唤醒、HLG 标定、59.94/60 fps 下约 30 Hz 监看、EDR 平滑钳位。 | 功耗、帧间隔、透显时机和设备标定记录。 |
| 6 · 开录和封装 | 编码池是否转换、首帧是否保留、音画 PTS、`colr`、`tkhd` 与 ProRes 可行性。 | 可播放 MOV、元数据核验和编码路线。 |

M0 报告记录设备、系统版本、镜头、格式、帧率、热状态、实测结果与未通过项。主力档的 4K60 双输出以全管线 GPU 耗时小于 5.5 ms 为通过门槛，同时核对可录首帧、文件色彩标签、监看连续性和待机唤醒。ProRes、EDR 或特定控制能力由对应档位探测，无法启用时记录适用设备及回退路径。M2 用报告里的参数和档位作为输入。[iOS 演进方案 §5.3](Halation65_当前方案路线与iOS平台技术演进方案书.md)

### 3. M2 到 V1.0

| 计划窗口 | 阶段 | 交付与验收 |
| --- | --- | --- |
| Day 1–2 | M1 | 色彩核心收口、回归和打 Tag。 |
| Day 3–5 | iOS M0 | 六项真机验证通过。 |
| Day 6–11 | iOS M2 | 交付 Metal 取景与 GPU 写好的 4K Y/UV 缓冲，沿用 M0 编码验证程序检查帧序、PTS 和样片。主力真机 4K60 双输出以 `<5.0 ms` 总 GPU 耗时为结项目标。验证画面连续、母片帧率、色彩精度和缓冲回收。 |
| Day 12–18 | iOS M3 | 接入正式录制协调、编码、音频同步和防丢片。20 分钟录制以音画漂移绝对值小于 2 ms 为验收目标。 |
| Day 19–24 | iOS M4 | 高光 AE、白平衡、防抖、热控和设备控制协同。 |
| Day 25 起 | iOS M5 | SwiftUI 取景和操作、支持机型回归、V1.0 发布验收。 |

排期按有效工作日估算，以各阶段实测结果为准。M2 的逐步实现、GPU 分项预算、泄漏检查和三档回归用例在节点指导书维护。[iOS 演进方案 §5.2](Halation65_当前方案路线与iOS平台技术演进方案书.md) · [iOS M2 指导书](<节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)

### 4. 后续版本

- **V1.1** 在可用设备上验证 ISO 21496-1 Gain Map 抓拍和封面，并推进配方分享、取景辅助能力。
- **V2.0** 验证端到端 10-bit HDR、纯 Log 母片与辅助 LUT 监看。当前核心的纯 V-Log 接口可供跨平台参考。iOS 纯 Apple Log 输出、监看坐标和录制标签分别设计和验收。
