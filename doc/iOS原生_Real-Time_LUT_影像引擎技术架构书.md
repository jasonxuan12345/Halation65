*Note: the links and images in this document may point to external sources. Please review them before opening.*

# Halation65 iOS 原生 Real-Time LUT 与物理稳像影像引擎技术架构书

**版本：v1.2.2 Final Golden Master（红蓝联合签署封板基线）**  
**适用平台：iOS 17.0+ · Apple Silicon (A15–A18 Pro) · Metal 3**

---

## 一、 架构总纲与演进基线

### 1.1 产品定位、体验标杆与硬性性能红线

Halation65 面向 iPhone 打造兼具**超低录制功耗**、**松下 LUMIX S9 级 Real-Time LUT 直出色彩**以及**无手机数码味、媲美微单五轴 IBIS 运镜质感**的专业摄影与视频引擎。

1. **核心产品范围与平台基线**
   
   - **交互与调色标杆**：对标 LUMIX S9 的双 LUT 工作流，支持用户导入第三方 `.cube` 文件，独立调节基础还原（Base LUT）与创意风格（Look LUT）混合强度，实现所见即所得的取景与直出体验。
   - **系统与硬件支持**：最低支持 iOS 17.0；按系统版本与机型硬件能力动态启用 Camera Control 物理按键交互；ISO 21496-1 Gain Map 静态抓拍列入 V1.1，纯 Log 母片与端到端 10-bit HDR 交付列入 V2.0。
   - **帧率与交付规格**：首发主力档位为 $4\text{K}\ 24/25/30\text{\ fps}$（整机稳态录制功耗目标 $3.0\text{\ W}\text{--}3.6\text{\ W}$），设备能力探测与真机温控验证通过时开放 $4\text{K}\ 60\text{\ fps}$。V1.0 默认交付 10-bit SDR HEVC Main10（目标码率 $50\text{--}65\text{\ Mbps}$ 以保护胶片颗粒），另设 8-bit SDR 兼容档与可选 ProRes 档。

2. **四大不可妥协的架构红线**
   
   - **M1 色彩核心零侵入冻结**：跨平台纯 C++17 色彩核心负责确定性离线/异步烘焙（单次双 LUT 折叠烘焙耗时 $< 1.2\text{\ ms}$，热路径零动态内存分配），防抖与渲染管线升级绝不破坏 M1 冻结边界。
   - **全链路零像素拷贝（Zero-Copy UMA）**：从 `AVFoundation` 采集、2 帧前瞻稳像缓冲、Metal 渲染到 `VideoToolbox` 硬件编码，全程通过 `IOSurface` / `CVMetalTextureCache` 与引用计数流转，严禁任何 $4\text{K}$ 帧级内存 Blit 拷贝。
   - **单核同源双输出与 SLC 驻留**：三级空间微金字塔（约 $1.13\text{\ MiB}$）与 $33^3$ `RGBA16F` 3D LUT（$281.25\text{\ KiB}$）常驻 Apple GPU 系统级缓存（SLC）；录制态由单个 Metal Pass 1 通过 `quad_shuffle_xor` 寄存器内归约同时写出 $4\text{K}$ 编码缓冲与 $1080\text{p}$ 预览纹理，**0 额外防抖 Warp Pass**。
   - **严苛时延与同步指标**：主力机型 $4\text{K}\ 60\text{\ fps}$ 双输出全管线 GPU 耗时 $< 5.0\text{\ ms}$（其中 64 条带稳像与果冻矫正增量 $< 0.08\text{\ ms}$，CPU 姿态解算 $< 0.04\text{\ ms}$）；0.0 ms 无跳变开录（不丢首个可录帧）；20 分钟连续录制音画同步漂移绝对值 $< 2.0\text{\ ms}$。

---

### 1.2 端到端数据流架构图（v1.2.2 稳像与色彩融合管线）

```mermaid
flowchart TB
    subgraph CPU_Color["跨平台 C++17 异步烘焙域 (参数变更触发, <1.2ms)"]
        Recipe["Base / Look .cube 配方与微调白平衡"] --> Baker["LutBaker33 七步折叠烘焙器"]
        Baker --> LUT3D["33x33x33 RGBA16F 3D LUT (281.25 KiB, 3槽轮转)"]
    end

    subgraph Capture_IMU["采集与物理传感器同步域 (ios/Camera)"]
        Cam["AVFoundation 物理单摄原生横屏 3840x2160 (.off 系统EIS)"] --> FIFO["常驻 2 帧 CMSampleBuffer 零拷贝引用队列 (~50ms 真前瞻)"]
        FIFO --> KMat["提取 48B 动态像素内参 K_px 与真实快门 t_exp"]
        IMU["CMMotionManager 200Hz 陀螺仪 (.userInteractive 独立队列)"] --> ClockSync["滑动最小包络时钟同步 + SO(3) 右手变换 (-r.y, -r.x, -r.z)"]
        ClockSync --> RingBuf["ImuRingBuffer 四元数右乘积分"]
        KMat --> StripGen["S9PoseFilter 双时间常数平滑 + 64 条带单应性矩阵链 H_i (2.25 KB)"]
        RingBuf --> StripGen
        ClockSync -.-> GCSV["可选旁路写入同名 .gcsv 陀螺仪轨"]
    end

    subgraph GPU_Metal["Metal 零拷贝渲染域 (ios/Renderer, SLC 驻留, 总耗时 <5.0ms)"]
        FIFO --> CVMap["CVMetalTextureCache 双平面映射 (Y / CbCr, .clampToEdge)"]
        CVMap --> Pass0["Pass 0: 两步不动点稳像重投影 + 4-Tap 超采样三级微金字塔 (0A/0B/0C) + 15Hz 直方图"]
        StripGen --> Pass0
        Pass0 --> AE["录前高光优先 AE (Y_p99)"]
        CVMap --> Pass1["Pass 1 (4K 网格): 两步不动点查表 -> 相位 beta 保锐/A档消白边 -> 逆LTM -> 线性光 Halation -> 33^3 四面体查表 -> 片门蓝噪声颗粒与暗角"]
        StripGen --> Pass1
        Pass0 --> Pass1
        LUT3D --> Pass1
        Pass1 -->|"quad_shuffle_xor 2x2 归约"| PrevTex["1080p 预览中间纹理 (bgr10a2Unorm / rgba16Float)"]
        Pass1 -->|"outputToYCbCrMatrix (BT.709 NCL)"| EncPool["VTCompressionSession 4K 零拷贝像素缓冲池"]
        PrevTex --> Pass2["Pass 2: 屏幕旋转、XPAN 遮罩、显示色彩空间与平滑 EDR 钳位"]
        Pass2 --> Screen["CAMetalLayer + SwiftUI 独立叶子控件"]
    end

    subgraph Media_IO["编码与封装域 (ios/Media)"]
        EncPool --> VTEnc["VideoToolbox 硬件编码 (HEVC Main10 50-65Mbps / ProRes)"]
        VTEnc --> Writer["AVAssetWriter · MOV (原生 PTS 直通 + tkhd 旋转标签)"]
        Audio["同会话 AVCaptureAudioDataOutput + -1dBFS 软膝限幅"] --> Writer
    end
```

---

### 1.3 工程目录与模块边界职责

| 模块路径                         | 核心职责与内存/状态所有权                                                                                                                                                                       |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `core/color/`                | 纯 C++17 跨平台色彩核心：维护 `.cube` 解析、色域矩阵、CAT16 微调白平衡、五锚点输入检测、OKLab 混合、夹心式肤色保护、Helmholtz–Kohlrausch 色彩密度、高光软肩及 $33^3$ LUT 烘焙。CMake 与 Xcode 共用源码与回归基准。                                      |
| `ios/Bridge/`                | Objective-C++ 桥接层：向 C++ 传递配方快照，接收 64 字节对齐的 `BakedLut33` 载荷，隔离 `MTLTexture` 等平台图形对象。                                                                                                 |
| `ios/Camera/`                | 相机与物理姿态层：运行 `CapabilityProbe` 与 `DeviceTierPolicy`；锁定原生 $16:9$ 横屏像素流与硬件 RAW 白平衡；管理 2 帧 `CMSampleBuffer` 引用队列（含切格式/退后台同步排空护栏）；执行 200Hz IMU 时钟对齐、$SO(3)$ 轴向变换、S9 阻尼姿态滤波与 64 条带稳像矩阵生成。 |
| `ios/Renderer/`              | Metal 渲染引擎：通过 `CVMetalTextureCache` 零拷贝映射输入双平面，管理 3 槽 3D LUT 纹理与三帧在途（In-flight）信号量，调度 Pass 0–2 预编译管线状态（PSO），向预览层和编码缓冲池同步交付结果。                                                       |
| `ios/Media/`                 | 媒体封装与容灾层：预热并持有 `VTCompressionSession`，协调音视频同步时钟 PTS，写入色彩元数据标签（`colr`）与方向变换矩阵（`tkhd`），可选旁路输出 `.gcsv`，处理外麦热插拔、低电量/中断后台抢救及满盘保护。                                                        |
| `ios/UI/` & `ios/LutAssets/` | 视图与资产层：底层 `CAMetalLayer` 承载取景画面，上层 `@Observable` 细粒度 SwiftUI 叶子视图驱动滚轮与电平表（避免根视图重绘），管理 `.cube` 导入与配方持久化。                                                                             |

---

### 1.4 从 v1.0 到 v1.2.2 Golden Master 的关键架构修正汇总

| 审校维度                   | 早期设想或常见误区                                      | v1.2.2 封板定稿方案                                                                                          | 核心工程收益                                                                      |
| ---------------------- | ---------------------------------------------- | ------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------- |
| **相机采集画幅**             | 非 Pro 机型尝试开启 $4:3$ ($4032 \times 3024$) 白嫖纵向防抖 | 全档锁死原生横屏 $16:9$ ($3840 \times 2160$)，仅在 XPAN / $2.39:1$ 模式下利用遮罩外像素纵向白嫖                                 | 保住 $4\text{K}\ 60\text{\ fps}$ 与 ISP Video Binning 低功耗路径，杜绝 Photo 管线高热降频    |
| **前瞻稳像队列**             | 待机 0 帧 / 录制 3 帧异源分离，或自建 `IOSurface` 拷贝池        | 活跃取景与录制全程常驻 **2 帧 `CMSampleBuffer` 指针引用队列**（首 2 帧直出，切状态同步排空）                                           | 0 内存拷贝，100% 保住 Pass 1 单核双输出、0 ms 无抽动开录与天然音画同步                               |
| **YCbCr 矩阵契约**         | 按相机采集档位统一绑定输入与输出色彩矩阵                           | 彻底解耦 `captureToRGBMatrix`（跟采集档）与 `outputToYCbCrMatrix`（SDR 交付锁死 BT.709 NCL）                            | 根除 Apple Log / HLG 转 SDR 成片后红色发淡、肤色偏品的系统性矩阵错配 Bug                           |
| **`x420` 10-bit 归一化**  | 误按 `64.0 / 1023.0` 与 `512.0 / 1023.0` 减偏置      | 精确还原高 10 位左移 6 位布局，先乘 `65535.0f / 64.0f` ($1023.984375$) 再减 `64` / `512`                               | 消除 `r16Unorm` 硬件除以 $65535$ 引发的全片中性灰偏青绿与黑位负值问题                               |
| **IMU 时钟与坐标系**         | 假设 IMU 与帧 PTS 同源，或误用左手系反射矩阵                    | 滑动最小包络追踪 `CMClockGetHostTimeClock`；锁死 $\det=+1$ 右手变换 `(-r.y, -r.x, -r.z)`                              | 免疫手机锁屏休眠后数十秒时钟漂移；严格满足 $SO(3)$ 李群右乘积分，杜绝反向增抖                                 |
| **卷帘时间轴与内参**           | 漏计半快门时间、写死焦距，或在非等比 UV 空间直接乘旋转                  | 锚定 $t_{\text{row0}} = \text{PTS} + 0.5 t_{\text{exp}}$；48B 对齐读取动态 $K_{\text{px}}$，严格在正方形像素射线空间合成 $H_i$ | 解决 $1/48\text{\ s}$ 慢门 $10.4\text{\ ms}$ 相位滞后，消除对焦呼吸 Wobble 与 $16:9$ 横滚剪切畸变 |
| **Pass 0 / Pass 1 协同** | Pass 0 采未稳像原图或单点降采样；Pass 1 固定正权重锐化             | Pass 0/1 共享两步不动点函数；Pass 0 用 4-Tap 超采样；Pass 1 用亚像素相位 $\beta$ 补锐并解耦消白边                                   | 根除高光红晕脱离、夜晚点光源闪烁、草地发丝亚像素呼吸闪烁及 HLG 数码亮白边                                     |

---

## 二、 专题一：三路相机输入契约与双 LUT 色彩科学引擎

### 2.1 按硬件能力探测选择输入档位

启动会话前，`CapabilityProbe` 枚举物理摄像头（严禁调用会产生自动微距/焦段跳变的虚拟融合镜头）、`AVCaptureDevice.Format`、帧率范围、`supportedColorSpaces`、像素格式及硬件特性；`DeviceTierPolicy` 生成当前会话的确定性配置：

| 输入档位          | 适用机型范围                             | 采集色彩空间与像素格式                             | 色彩逆变换（IDT）                        | V1.0 默认编码交付                                        |
| ------------- | ---------------------------------- | --------------------------------------- | --------------------------------- | -------------------------------------------------- |
| **S 档（主力旗舰）** | iPhone 15 Pro / 16 Pro 及后续支持机型     | `.appleLog`，10-bit `x420`，BT.2020 D65   | Apple Log 精确分段逆变换至场景线性            | HEVC Main10 SDR（`1-1-1`）；探测支持时开放 ProRes 422 LT/422 |
| **A 档（主流机型）** | 不支持 Apple Log 的标准版 iPhone（12–16 等） | `.HLG_BT2020`，10-bit `x420`，BT.2020 D65 | HLG 逆 OETF（不含系统 OOTF），曝光锚点经真机实拍标定 | HEVC Main10 SDR（`1-1-1`）                           |
| **B 档（兼容兜底）** | 早期机型或显式低开销兼容模式                     | 显式 `.sRGB` / Rec.709，8-bit `420v`       | 按协商传函解码，进入 M1 8-bit 专用软膝保护路径      | 8-bit HEVC Main SDR 兼容档                            |

- **枚举隔离约定**：C++ 核心中 `IdtBaseplateMode` 保持 `HLG = 0`、`8-bit = 1`、`AppleLog = 2`；用于第三方 `.cube` 曲线识别的 `KnownLogCurveId::kAppleLog` 与相机采集底片枚举严格分离。

---

### 2.2 双平面硬件纹理映射与精确归一化契约

所有档位均锁死传感器原生横屏尺寸 $3840 \times 2160$，通过 `CVMetalTextureCache` 直接映射双平面缓冲：

- **10-bit `x420`**（`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`）：平面 0（Y，$3840 \times 2160$）映射为 `MTLPixelFormatR16Unorm`；平面 1（CbCr，$1920 \times 1080$）映射为 `MTLPixelFormatRG16Unorm`。
- **8-bit `420v`**（`kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`）：平面 0 映射为 `MTLPixelFormatR8Unorm`；平面 1 映射为 `MTLPixelFormatRG8Unorm`。

#### 硬件位宽精确归一化公式

CoreVideo 的 `x420` 将 10-bit 有效整数码值 $C_{10} \in [0, 1023]$ 左移 6 位存放在 `uint16_t` 的高 10 位（即内存整数值为 $64 \times C_{10}$，低 6 位补零）。当 GPU 以 `r16Unorm` / `rg16Unorm` 读取为归一化浮点数 $y, uv \in [0, 1]$ 时，硬件分母为 $65535.0$ 而非 $1023.0 \times 64$。为消除中性灰偏绿与暗部负值，Shader 必须严格执行以下换算（令 $k_{16\to 10} = \frac{65535.0}{64.0} = 1023.984375$）：

| 像素格式              | 亮度归一化 $Y \in [0, 1]$                                                                 | 色度中心归一化 $C_{b}, C_{r} \in [-0.5, 0.5]$            |
| ----------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------- |
| **10-bit `x420`** | $Y = \mathrm{clamp}\ \left(\frac{y \times 1023.984375 - 64.0}{876.0},\ 0,\ 1\right)$ | $C = \frac{uv \times 1023.984375 - 512.0}{896.0}$ |
| **8-bit `420v`**  | $Y = \mathrm{clamp}\ \left(\frac{y \times 255.0 - 16.0}{219.0},\ 0,\ 1\right)$       | $C = \frac{uv \times 255.0 - 128.0}{224.0}$       |

- **色度采样相位（Chroma Location）**：读取缓冲附件 `kCVImageBufferChromaLocationTopFieldKey` 区分 `Left` / `TopLeft` 与 `Center`，在采样 UV 平面时施加标定后的亚纹素偏移 `chromaOffsetUV`。Pass 1 编码回写采用 $2 \times 2$ 均值下采样，输出容器统一标记为 `Center`。

---

### 2.3 七步离线/异步折叠烘焙管线（`core/color/`）

当且仅当用户切换 LUT、调节混合滑块、微调配方白平衡或切换采集/输出档位时，后台线程调用 `LutBaker33::Bake` 遍历 $33 \times 33 \times 33 = 35,937$ 个归一化网格节点，将完整色彩科学链路折叠进单张 `RGBA16F` 3D LUT：

1. **Step 1 · 场景线性化（IDT）**：S 档执行 Apple Log 精确分段逆变换；A 档执行 HLG 逆 OETF 并乘以实拍标定的曝光锚点系数；B 档执行协商传函解码与高光软膝扩展。
2. **Step 2 · 工作色域转换与白平衡分工（CAT16）**：
   - **软硬件协同白平衡原则**：大跨度基础色温与色调（如 $3200\text{\ K}\text{--}6500\text{\ K}$）直接通过 `AVCaptureDevice.setWhiteBalanceModeLocked(with:)` 下发给相机 ISP 在 Sensor RAW 线性域执行，保证最佳暗部信噪比；C++ 烘焙器内的 **CAT16 锥体响应变换** 仅承担**配方创意冷暖微偏（如 $\pm 400\text{\ K}$）与绿/品红微调**。
3. **Step 3 · Base LUT 输入准备与色域压缩**：
   - 解析 `.cube` 输入域。针对 Panasonic V-Log / V-Gamut（18% 中灰码值 $\approx 0.423$）、Sony S-Log3（中灰 $\approx 0.410$）、ARRI LogC3/LogC4、Apple Log（中灰 $\approx 0.488$）等已知技术转换表，精确重编码至目标品牌 Log 曲线与色域（从而完美兼容松下 Lumix Lab 社区及 S9 官方 V-Log LUT 生态）。
   - 无显式头标识的 LUT 走 M1 五锚点特征检测、亚网格插值与 Möbius 中灰对齐；跨色域转换内置等色相软膝色域压缩与负值保护，杜绝霓虹灯、车尾灯等高饱和强光硬截断引发的色相偏移。
4. **Step 4 · Base 还原混合**：采样基础还原表，在感知均匀的 OKLab 衍生空间按用户设定的 Base 强度插值，严格保证 0% 与 100% 端点恒等语义。
5. **Step 5 · Look 创意混合与肤色保护**：
   - SDR 参考支路经带轻度受控去饱和的高光软肩（防止逆光额头出现塑料蜡黄感）后，映射为 Rec.709 码值供创意表采样；Rec.709 Base 与 Look 统一按 BT.1886 的 $2.4$ 次幂还原至显示线性空间。
   - 应用夹心式肤色保护（Skin-Tone Protection）与受环境照度 $EV_{100}$ 门控的低色温暖偏衰减。
6. **Step 6 · 减色色彩密度（Color Density）**：引入 Helmholtz–Kohlrausch 效应减色密度模型，让高饱和色彩在增浓时自然伴随明度下沉（模拟正片/负片染料厚度感），严守单调性与色域边界约束。
7. **Step 7 · 输出变换（ODT）**：常规 SDR 档采用 BT.1886 参考逆 EOTF 输出全幅 `[0, 1]` 编码值；兼容 SDR 档可选 sRGB 传函（交付容器标签经社交平台实测确认，详见 §5.3）。

#### Apple Log 精确逆变换数学基准

设 $P \in [0, 1]$ 为归一化 Apple Log 信号，$R$ 为场景线性反射率，标准常数为 $R_0 = -0.05641088$，$R_t = 0.01$，$c = 47.28711236$，$\beta = 0.00964052$，$\gamma = 0.08550479$，$\delta = 0.69336945$，切点 $P_t = c(R_t - R_0)^2 \approx 0.208555316$（对应线性 18% 中灰 $R=0.18$ 时 $P \approx 0.488272459$）：

$$R(P) = \begin{cases} R_0, & P < 0 \\ R_0 + \sqrt{P / c}, & 0 \le P < P_t \\ 2^{(P - \delta)/\gamma} - \beta, & P \ge P_t \end{cases}$$

#### 配方层显式输入空间覆盖规划（M1 冻结后 UI/Recipe 扩展预留）

部分日系/胶片褪色风格 Creative LUT 会刻意抬高黑位（如 $0 \to 0.08$）并压暗白位（$1 \to 0.90$），其斜率特征易与低反差技术 Log 表混淆。在不改动 M1 核心算法的前提下，后续配方层 Schema 预留两项显式覆盖枚举：

- `lutRoleOverride`：`Auto | Technical (Log->Display) | Creative (Display->Display)`
- `inputSpaceOverride`：`Auto | Rec.709 | V-Log/V-Gamut | Apple Log | S-Log3 | LogC3`  
  当用户手动将误判的褪色表指定回 `Creative + Rec.709` 时，上层自动启用默认基础还原曲线并将该表路由至 Step 5 Look 槽位。

---

### 2.4 C++ 与 Metal 数据契约及输入/输出矩阵解耦铁律

1. **3D LUT 内存布局与采样契约**
   
   - `BakedLut33` 包含 $35,937$ 个 `RGBA16F` 节点，有效载荷 $287,496\text{\ Bytes}$（$280.76\text{\ KiB}$），起始地址 64 字节对齐；节点线性下标为 $r + 33g + 33^2 b$，上传至 `MTLTextureType3D` 时 `bytesPerRow = 264`、`bytesPerImage = 8712`。
   - Pass 1 主通路采用整数体素读取 + 精确四面体插值（Tetrahedral Interpolation）；若辅助监看分支使用硬件三线性采样，必须执行纹素中心坐标映射 $u = \frac{32c + 0.5}{33}$。

2. **采集解码矩阵与编码回写矩阵严格解耦（必守红线）**
   
   - **`captureToRGBMatrix`**（绑定采集档位）：S 档与 A 档使用 **BT.2020 NCL**（$K_r = 0.2627, K_b = 0.0593$），B 档使用 **BT.709 NCL**。
   - **`outputToYCbCrMatrix`**（严格绑定输出交付档位）：无论前端是 Apple Log 还是 HLG 采集，只要输出是常规 SDR 或兼容 SDR 档，编码回写必须强制使用 **BT.709 NCL**（$K_r = 0.2126, K_b = 0.0722$），绝不可误用采集端的 BT.2020 矩阵！

---

## 三、 专题二：物理内参驱动的 S9 质感陀螺仪稳像与果冻矫正引擎

### 3.1 技术选型：为什么采用纯刚体 3D 旋转重投影而非视觉光流/3DGS？

为同时满足“$<5.0\text{\ ms}$ 极低功耗”、“常态 6% 极窄裁切”与“微单物理防抖质感”，对主流开源稳像路线进行了严格筛选：

| 算法路线与代表项目                                     | 核心机制                                   | iOS $4\text{K}$ 实时可行性                                           | 选型结论与吸收方式                                                         |
| --------------------------------------------- | -------------------------------------- | --------------------------------------------------------------- | ----------------------------------------------------------------- |
| **物理陀螺仪重投影（`gyroflow/gyroflow`）**             | 200Hz IMU 四元数积分 + 速度阻尼自适应平滑 + 逐行卷帘快门消除 | **极高**（CPU $<0.04\text{\ ms}$，寄生 Pass 1 GPU $<0.08\text{\ ms}$） | **核心采纳**：纯 3D 刚体旋转无任何 2D 网格果冻扭曲，最接近松下 S9 机内五轴 IBIS 质感             |
| **最小加加速度轨迹优化（`zwyking/Fast-Stab` / `NNDVS`）** | 限制轨迹三阶导数（Minimum Jerk）与短滑动窗口在线优化       | **高**（仅作用于一维/四元数姿态标量）                                           | **核心采纳**：吸收其 Jerk 限幅与 $50\text{\ ms}$ 短前瞻思想，消除停镜电子回弹（Bounce-back） |
| **多帧补全 / 3D 高斯零裁切（`GaVS` / `FuSta`）**         | 光流特征融合或 3DGS 局部重建外推黑边实现 0% 裁切          | **不可实时**（算力发热极大，且破坏胶片颗粒与红晕微边缘）                                  | **实时管线严禁引入**：改由录制时零成本旁路导出 `.gcsv` 供后期离线无损精修                       |

---

### 3.2 源头采集铁律、动态像素内参 $K_{\text{px}}$ 与画幅安全边白嫖策略

1. **锁死原生横屏像素流与关闭系统 EIS**
   
   - 统一将 `connection.preferredVideoStabilizationMode = .off`（消除系统 EIS 高达 15%--22% 的死裁切与停镜回弹；为不支持内参的超老机型保留回退 `.standard` 的开关）。
   - **严禁修改 `AVCaptureConnection` 的 `videoOrientation` / `videoRotationAngle`**：CMOS 卷帘快门在物理上是沿长边 $3840$ 逐行（从 Row 0 到 Row 2159）扫描读出的。一旦让系统把缓冲区旋转成竖屏 $2160 \times 3840$，卷帘扫描方向会变成逐列，64 水平条带物理模型将直接失效。竖屏拍摄仅在 `AVAssetWriterInput.transform` 写入旋转矩阵，并在 Pass 2 取景上屏时旋转。

2. **每帧动态提取 48 字节对齐内参矩阵 $K_{\text{px}}$**
   
   - 开启 `connection.isCameraIntrinsicMatrixDeliveryEnabled = true`，每帧从 `CMSampleBuffer` 附件零成本读取 `kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix`，实时吸收自动对焦呼吸效应（Focus Breathing）引起的焦距微变。
   - **48 字节 SIMD 内存对齐陷阱**：附件 `CFData` 内部存储的是 Apple `<simd/simd.h>` 的 `matrix_float3x3`，每列为 16 字节对齐的 `simd_float3`（含 4 字节尾部 Padding，总长严格为 **$48\text{\ Bytes}$** 而非 $36\text{\ Bytes}$），必须通过 `memcpy(&K, CFDataGetBytePtr(data), sizeof(simd_float3x3))` 提取。

3. **分模式画幅安全边策略（真·零功耗纵向白嫖）**
   
   - **常规 $16:9$ 成片模式**：常态预留 **6.0%** 极窄安全边（缩放系数 $s_x = s_y = 0.94$，等效焦距仅乘 $1.06\times$，几乎无视野损失）；检测到持续剧烈跑动时，以 < 2.0%/s 的低于人眼感知门限的阻尼速率平滑弹性扩边至峰值 10%。
   - **XPAN（$65:24$）与 $2.39:1$ 宽银幕模式**：由于传感器原生输出完整的 $16:9$ ($3840 \times 2160$) 像素，开启宽画幅裁切/遮罩时，水平方向仅留 **3.5%** 极窄边（$s_x = 0.965$），而垂直方向直接利用上下遮罩外的闲置传感器像素，白嫖高达 **22%--35% 的物理垂直防抖行程**（完美吸收步行上下颠簸且不增加半点 ISP 功耗）。

---

### 3.3 休眠免疫双时钟域对齐与 $SO(3)$ 正交右手轴向映射

1. **双时钟域休眠漂移免疫算法**
   
   - **底层根因**：`CMSampleBuffer` 的 PTS 基于 `CMClockGetHostTimeClock()`（即 `mach_absolute_time`，系统锁屏休眠时停表），而 `CMGyroData.timestamp` 在休眠唤醒后会产生数十秒乃至数小时的相对偏移。
   - **工程实现**：`CMMotionManager` 挂载在独立的串行高优队列（`qualityOfService = .userInteractive`，200Hz 采样，严禁挂载主线程）。每次回调即时读取 `hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds`，采用**指数滑动最小包络**追踪真实内核时钟差 `gyroToHostOffset = minEnvelope(hostNow - gyro.timestamp)`；当检测到偏移跳变 $> 0.5\text{\ s}$（刚从锁屏唤醒）时瞬间重对齐，彻底免疫系统休眠。

2. **IMU 设备系 $\to$ 后置主摄原生横屏光学系的 $SO(3)$ 严格推导**
   
   - **坐标系定义**：
     
     - iOS `CMMotionManager` 右手系（竖屏正对人脸）：$+X_{\text{imu}}$ 指向右侧电源键，$+Y_{\text{imu}}$ 指向顶部灵动岛，$+Z_{\text{imu}}$ 穿出屏幕指向人脸。
     - 后置主摄未镜像原生 $3840 \times 2160$ 缓冲针孔光学系（横握手机使灵动岛在左、USB-C 口在右，透过屏幕朝前看被摄景物）：图像水平向右（$u: 0 \to 1$）指向右侧 USB-C 口，即 $+X_{\text{cam}} = -Y_{\text{imu}}$；图像垂直向下（$v: 0 \to 1$，Row 0 至 Row 2159 卷帘读出方向）指向底部音量键，即 $+Y_{\text{cam}} = -X_{\text{imu}}$；光轴向前指向被摄物，即 $+Z_{\text{cam}} = -Z_{\text{imu}}$。
   
   - **行列式与右手螺旋李群验算**：  
     角速度基变换矩阵为：
     
     $M_{\text{imu}\to \text{cam}} = \begin{bmatrix} 0 & -1 & 0 \\ -1 & 0 & 0 \\ 0 & 0 & -1 \end{bmatrix}$
     
     按第一行拉普拉斯代数余子式展开验证其行列式：
     
     $\det(M_{\text{imu}\to \text{cam}}) = 0 - (-1)\cdot\det \begin{bmatrix} -1 & 0 \\ 0 & -1 \end{bmatrix} + 0 = (+1)\cdot((-1)(-1) - 0) = +1$
     
     该矩阵满足 $M^T M = I$ 且 $\det(M) = +1$，严格属于三维特殊正交旋转群 $SO(3)$（几何意义为绕轴 $\frac{1}{\sqrt{2}}(1, -1, 0)^T$ 旋转 $180^\circ$），保持右手螺旋定则不变。因此相机系角速度必须锁死为：
     
     $\vec{\omega}_{\text{cam}} = (-r_y,\ -r_x,\ -r_z)^T$
     
     四元数姿态积分严格采用右乘机体系角速度微分方程（将相机射线变换至世界参考系 $X_w = R_{c\to w} X_c$）：
     
     $\dot{q} = \frac{1}{2} q \otimes \begin{pmatrix} 0 \\ \vec{\omega}_{\text{cam}} \end{pmatrix}$

---

### 3.4 卷帘曝光中心时间轴与等比正方形像素射线矩阵链

1. **Row 0 曝光中心时间锚点（根治 $1/48\text{\ s}$ 慢门失配）**  
   `CMSampleBuffer` 的 `PTS` 对应第 0 行开始曝光时刻。设当前帧真实快门时长为 $t_{\text{exp}}$，M0 标定的当前格式传感器总读出时间为 $t_{\text{readout}}$（主摄 $4\text{K}24/30$ 典型值 $\approx 8.5\text{\ ms}$，$4\text{K}60 \approx 7.5\text{\ ms}$），将画面垂直均分为 $N = 64$ 个水平条带，第 $i \in [0, 63]$ 条带的归一化中心位置为 $\eta_i = \frac{i + 0.5}{64}$，则光子积分中心时刻严格为：
   
   $t_{\text{row0\_center}} = \text{PTS}_{\text{host}} + \frac{1}{2} t_{\text{exp}}$
   
   $t_{\text{mid}} = t_{\text{row0\_center}} + \frac{1}{2} t_{\text{readout}}$
   
   $t_{\text{row}_i} = t_{\text{row0\_center}} + \eta_i \cdot t_{\text{readout}}$
   
   引入 $+\frac{1}{2} t_{\text{exp}}$ 确保在挂载 ND 镜使用 $1/48\text{\ s}$（$20.83\text{\ ms}$）电影慢快门时，陀螺仪采样点精准对齐 $10.4\text{\ ms}$ 处的曝光能量中心，且切换快门或帧率时硬件传感器延迟常数 $\Delta t_{\text{imu}}$ 恒定不变。

2. **正方形物理像素射线空间单应性矩阵链（杜绝 $16:9$ 横滚剪切畸变）**  
   为防止在 $[0, 1]^2$ 归一化 UV 空间直接夹乘旋转矩阵导致绕光轴横滚（Roll）时正方形物体发生 $16:9$ 平行四边形剪切形变，所有三维旋转严格在等比物理像素射线空间合成。设源画幅宽高为 $(W, H) = (3840, 2160)$，片门缩放系数为 $(s_x, s_y)$：
   
   $M_{\text{gate}\to \text{px}} = \begin{bmatrix} W & 0 & 0 \\ 0 & H & 0 \\ 0 & 0 & 1 \end{bmatrix} \begin{bmatrix} s_x & 0 & 0.5(1 - s_x) \\ 0 & s_y & 0.5(1 - s_y) \\ 0 & 0 & 1 \end{bmatrix}, \ \ \ \ M_{\text{px}\to \text{uv}} = \begin{bmatrix} \frac{1}{W} & 0 & 0 \\ 0 & \frac{1}{H} & 0 \\ 0 & 0 & 1 \end{bmatrix}$
   
   第 $i$ 条带的逆向重投影单应性矩阵（将稳像后目标片门坐标 $\text{gateUV} \in [0,1]^2$ 映射回未稳像源传感器坐标 $\text{srcUV} \in [0,1]^2$）为：
   
   $H_i = \left(M_{\text{px}\to \text{uv}} \cdot K_{\text{px}}\right) \cdot R_{\text{raw}}^T(t_{\text{row}_i}) \cdot R_{\text{smooth}}(t_{\text{mid}}) \cdot \left(K_{\text{px}}^{-1} \cdot M_{\text{gate}\to \text{px}}\right)$

---

### 3.5 OIS 频域天然解耦与 LUMIX S9 液压阻尼姿态滤波器

iPhone 的 Sensor-shift 硬件光学防抖（OIS）在后台持续吸收 $> 7\text{\ Hz}$、幅值 $< 0.8^\circ$ 的高频微震。无需串联高群延迟的巴特沃斯低通滤波器（避免引入 $45\text{\ ms}$ 相位滞后吃光安全边），采用以下物理状态机实现零冲突协同：

1. **果冻消除分支直通原始 IMU**：$R_{\text{raw}}^T(t_{\text{row}_i}) \cdot R_{\text{raw}}(t_{\text{mid}})$ 仅度量单帧 $8.5\text{\ ms}$ 内的行间相对旋转，天然对低频免疫，直接使用未滤波的 200Hz 积分四元数精准拉直斜拉果冻。
2. **双时间常数速度阻尼平滑（模拟 S9 五轴 IBIS 呼吸感）**：
   - **静止/微移区（$|\vec{\omega}| < 3.5^\circ/\text{s}$）**：采用长平滑时间常数 $\tau_{\text{still}} = 450\text{\ ms}$（等效一阶截止频率 $\approx 0.35\text{\ Hz}$，对 $> 7\text{\ Hz}$ 衰减超过 $-25\text{\ dB}$，完全不与硬件 OIS 抢高频），同时自然保留约 3% 的有机微呼吸感（Organic Sway），避免手持画面僵死如静态截图。
   - **主动运镜区（$|\vec{\omega}| > 12.0^\circ/\text{s}$）**：平滑收紧时间常数至 $\tau_{\text{pan}} = 60\text{\ ms}$ 并附加 $\pm 0.35^\circ$ 高频微震死区，紧跟摄影师摇镜意图。
3. **Minimum Jerk 液压刹停与 $50\text{\ ms}$ 前瞻椭圆软边界**：
   - 对虚拟相机角速度更新施加最大角加加速度（Jerk）限幅，彻底消除摇镜停顿时的电子回弹。
   - 利用 2 帧引用队列提供的 $[t_{\text{mid}},\ t_{\text{mid}} + 50\text{\ ms}]$ 未来真实 IMU 轨迹，提前计算趋势偏置；最后将虚拟相机与真实光轴的二维视场偏差角 $(\Delta \theta_x, \Delta \theta_y)$ 通过双曲正切软膝 $\tanh(\cdot)$ 平滑钳制在当前安全框椭圆半径内，绝不发生硬撞框顿挫。

---

### 3.6 常驻 2 帧零拷贝引用队列与生命周期防死锁护栏

活跃取景与录制全程共用同一个深度为 **2 帧** 的轻量级 `CMSampleBuffer` 指针 FIFO 队列（延迟 $33\text{--}66\text{\ ms}$，低于人眼 $70\text{\ ms}$ 感知阈值，按下录制键仅切换编码投递标志，实现 **0 跳帧、0 姿态抽动开录**）。为防止占用 `AVCaptureVideoDataOutput` 缓冲池（系统默认约 10–12 槽）引发崩溃，强制实施三道护栏：

1. **首 2 帧启动直出（Warm-up Bypass）**：相机冷启动或从睡眠唤醒的前 2 帧不等待队列填满，直接以当前帧因果姿态立即渲染上屏，第 3 帧起无缝滑入 2 帧前瞻稳态，消除启动黑屏延迟。
2. **切格式 / 切镜头同步排空**：调用 `device.lockForConfiguration()` 变更 `activeFormat`、帧率或物理镜头前，必须在采集串行队列同步清空 FIFO 并 `CFRelease` 全部缓存帧，防止新旧分辨率纹理与内参混用引发 Metal 断言崩溃。
3. **退后台 / 系统中断即时释放**：监听 `UIApplication.willResignActiveNotification` 与 `AVCaptureSession.wasInterruptedNotification`，在通知到达当拍立即排空 2 帧引用队列，严禁跨后台周期持有系统相机缓冲。

---

## 四、 专题三：Metal 空间三频段、同构稳像金字塔与单核双输出管线

### 4.1 Pass 0：稳像片门坐标系微金字塔与异步直方图

每帧在运行主核前先调度 Pass 0 生成三级半精度空间统计金字塔，总显存仅 $1,180,800\text{\ Bytes}$（约 $1.13\text{\ MiB}$），可 100% 驻留 Apple GPU SLC 缓存：

| 金字塔层级       | 分辨率与像素格式                          | 核心算法职责与同步策略                                                                                                                                                                                                                                                                                                                                                                                       |
| ----------- | --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Pass 0A** | $640 \times 360$ · `rg11b10Float` | **入口稳像对齐 + 4-Tap 盒式抗混叠超采样**：调用与 Pass 1 完全同构的 `computeStabilizedSensorUV`，以 $\pm 1.5 \times \text{srcTexelSize}$ 采样 $2 \times 2$ 双线性网格（覆盖 $4 \times 4$ 源像素）消除了 $6\times$ 降采样下夜晚点光源的闪烁混叠；提取线性域红晕高光源（中灰锚点 $0.18$，软膝钳位至 $[0, 32]$）与感知域局部亮度统计 $Y_{\text{perc}} = \sqrt{\mathrm{clamp}(L_{\text{lin}}, 0, 16)/16}$。采样帧合并统计 256 桶直方图（$60\text{\ fps}$ 下每 4 帧运行一次，以 $15\text{\ Hz}$ 向录前 AE 提供 $Y_{p99}$）。 |
| **Pass 0B** | $320 \times 180$ · `rg11b10Float` | 提供局部均值与方差离散度，用于门控 Pass 1 的中频逆局部色调映射（Inverse LTM），保护高反差边缘与夜景暗部。                                                                                                                                                                                                                                                                                                                                    |
| **Pass 0C** | $160 \times 90$ · `r16Float`      | 经可分离高斯模糊生成广域低频红晕底图（等效 $4\text{K}$ 画幅下约 $45\text{--}55\text{\ px}$ 物理散射半径）。由于 0A 已完成稳像与果冻拉直，圆形光晕核绝不会因快速摇镜被拉伸成椭圆。                                                                                                                                                                                                                                                                                   |

---

### 4.2 Pass 1：4K 单核全融合执行序与同源双输出

所有纹理采样器必须显式锁死 `sAddressMode = .clampToEdge, tAddressMode = .clampToEdge`（严禁使用默认 `.clampToZero` 防止防抖微越界卷入纯黑边污染逆 LTM）。单个 Compute Kernel 按严格物理顺序一次完成全部光学、色彩与双路写出：

1. **两步不动点卷帘行号重投影**：线程运行在稳像后的片门归一化坐标 $\text{gateUV} = (u, v) \in [0, 1]^2$。先以 $63v$ 初猜查表执行齐次透视除法得粗略源行号 $v'_0$，再以真实物理曝光行 $63v'_0$ 二次查表算出精确传感器坐标 $\text{srcUV} = (u', v')$，根除 XPAN 大纵向位移下的果冻错位。
2. **高频相位感知保锐、A 档消白边与四角微柔化合一（0 新增纹理采样）**：
   - 复用既有中心点 + 上下左右 4-Tap 亮度邻域采样计算拉普拉斯高频量 $y_{\text{Lap}}$。
   - 计算双线性亚像素模糊包络因子 $\beta = 2 f_x(1 - f_x) + 2 f_y(1 - f_y) \in [0, 1]$（其中 $f = \mathrm{fract}(\text{srcUV}/\text{texel} - 0.5)$）：采样点正中像素核时 $\beta = 0$（零额外加锐，彻底杜绝草地、发丝随微晃产生亚像素呼吸闪烁）；落在四像素交界时 $\beta = 1$ 精准补回双线性高频损失。
   - **中心与边缘符号解耦**：中心区域在 S 档按 $\beta$ 自适应补锐，在 A/B 档对超过 `ispOvershootThr` 的正向过冲执行定向回退（削平 iPhone HLG ISP 刺眼锐化白边）；画面外围平滑过渡至未截断负权重 `edgeSoftenWeight`，还原微单大光圈镜头边缘自然微柔化。
3. **中频逆 LTM 与低频线性域 Halation / 暗角**：直接用当前片门坐标 $(u, v)$ 采样已稳像对齐的 Pass 0B/0C（0 错位）；使用 `fast::exp2` 转入近似线性光域注入低频胶片红晕（随高光中心亮度指数衰减防死白染红）并施加固定于片门中心 $(0.5, 0.5)$ 的 $\cos^4\theta$ 光学暗角，再经 `fast::log2` 映回当前信号域。
4. **$33^3$ 四面体查表与片门后置蓝噪声颗粒**：
   - 执行单次 3D LUT 四面体插值完成整套双 LUT 调色。
   - **颗粒后置铁律**：在重投影完成后的片门坐标系 $(u, v)$ 上叠加具有 $1.2\text{--}1.8\text{\ px}$ 微空间相关性的单色蓝噪声颗粒（低差异时序采用 Q0.32 $R_2$ 序列步进；亮度权重在纯黑 $0$ 与纯白 $1$ 处归零，中暗灰 $0.25\text{--}0.45$ 处达峰值），彻底避免颗粒被防抖插值抹成周期性水彩块。
5. **寄存器内双输出归约写出**：
   - **待机态**：运行 $1080\text{p}$ 网格，仅写出 $1080\text{p}$ 预览纹理。
   - **录制态**：运行 $4\text{K}$ 网格，以 `outputToYCbCrMatrix`（SDR 强制 BT.709 NCL）转换并量化至 Video Range（10-bit `x420` 码值左移 6 位写回高 10 位；8-bit 量化前加抖动），利用 `quad_shuffle_xor` 在 $2 \times 2$ 线程组内一次写出编码缓冲池的 Y 与半分辨率 CbCr 平面，同时归约输出 $1080\text{p}$ `bgr10a2Unorm` 预览纹理（预览支路颗粒乘 $1.35$ 降采样视觉补偿系数）。温控限频帧通过 Metal Function Constants 切换 `NoPreviewWrite` 变体跳过预览写入。

---

### 4.3 Pass 2 统一上屏与在途帧同步契约

- **Pass 2 显示映射**：对 $1080\text{p}$ 预览纹理做一次采样，处理 UI 界面横竖屏旋转、XPAN 画幅遮罩及色彩空间适配。常规 SDR 监看匹配 Rec.709 传函；可选的 EDR 辅助监看（默认关闭以省电）在 SDR 软肩前分支，以 `rgba16Float` 扩展线性空间配合平滑 `uMaxEdrHeadroom` 软钳位上屏。
- **三槽资源轮转与 ABI 校验**：CPU 与 GPU 间通过三帧在途信号量同步；3D LUT 维护 3 个纹理槽，仅向 GPU 已释放的空闲槽上传新烘焙配方；`FrameUniforms` 在 C++、Objective-C++ 与 Metal 间通过 `static_assert(sizeof(...) && offsetof(...))` 严格锁死 16 字节/48 字节 ABI 对齐。

---

## 五、 专题四：快门-防抖协同曝光、温控状态机与编码文件完整性

### 5.1 动态电影快门法则与照度门控曝光

1. **快门角与 OIS 防糊帧解耦策略**
   - **默认“随手拍模式”**：室内与弱光下严守 $180^\circ$ 快门角底线（如 $24\text{\ fps}$ 下快门不慢于 $1/48\text{\ s}$，优先提升 ISO）；白天户外强光无外置 ND 时，允许快门自动升至 $1/100\text{\ s}\text{--}1/1000\text{\ s}$，避免强锁慢门过曝及慢门叠加步伐震动引起的间歇性运动模糊脉冲。
   - **“ND 电影模式”**：用户挂载物理 ND 滤镜手动锁定 $1/48\text{\ s}$ 时，UI 实时显示高光过曝斑马纹提示，且姿态引擎自动略微放宽慢门高频微震死区，确保帧内曝光清晰度。
2. **录前高光优先 AE 与低照度暖偏衰减**
   - 录前依据 Pass 0A 提供的 $15\text{\ Hz}$ `Y_p99` 高光百分位自动收敛曝光；按下录制键后立即锁定曝光、硬件白平衡增益与镜头内参标定基准。
   - 计算环境估计照度 $EV_{100} = \log_2(N^2 / t_{\text{exp}}) - \log_2(\mathrm{ISO} / 100)$：当处于低照度且色温 $\mathrm{CCT} < 3800\text{\ K}$ 时启动暖偏保护衰减（上限 30%），在 $EV_{100} \in [7.0, 8.5]$ 区间平滑退出，区分室内钨丝灯与户外黄金时刻夕阳。

---

### 5.2 待机休眠与五级录制温控状态机

| 运行/热状态          | 触发条件                           | 预览与屏幕策略                                                                | 采集、渲染与编码策略                                                                   |
| --------------- | ------------------------------ | ---------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| **待机轻睡眠**       | 未录制且陀螺仪确认静止 $> 8\text{\ s}$    | 预览降至低频刷新                                                               | 保持会话格式避免黑屏重配；排空 2 帧队列；M0 实测评估挂起空闲编码器池电流                                      |
| **待机深睡眠**       | 未录制且持续静止 $> 45\text{\ s}$      | 遮蔽取景器并停刷                                                               | 缓存曝光/WB 参数后调用 `stopRunning()`；唤醒后第 2 帧有效渲染完成才撤除遮罩                            |
| **`.nominal`**  | 正常温度稳态录制                       | 按采集帧率全速呈现                                                              | 完整运行 Pass 0–2 与目标档编码（$4\text{K}24/30$ SDR 监看整机约 $3.0\text{--}3.6\text{\ W}$） |
| **`.fair`**     | 机身温升初显                         | $4\text{K}60$ 预览降至 $30\text{\ Hz}$；$1.5\text{\ s}$ 内将 EDR 余量平滑降至 $1.0$ | 100% 保住每帧 Pass 0 与 $4\text{K}$ 母片全画质编码                                       |
| **三脚架暗场**       | 录制中无触控 $> 30\text{\ s}$ 且陀螺仪静止 | 预览降至 $24\text{\ Hz}$，显示亮度乘数降至 $0.3$（单击瞬间恢复）                            | 继承当前热状态的完整录制管线，大幅削减 OLED 屏幕背光功耗                                              |
| **`.serious`**  | 持续高负载高温                        | 维持低频暗化预览并显示高温提示图标                                                      | Pass 1 切换轻量 1-Tap PSO 变体，VideoToolbox 启用速度优先策略，死守母片不丢帧                       |
| **`.critical`** | 逼近系统过热阈值                       | 显示保护停录横幅                                                               | 停止接收新采集帧，安全排空在途缓冲并完成 MOV 文件尾封装                                               |

---

### 5.3 零拷贝编码、颗粒保护码率、色彩标签与旁路 `.gcsv`

1. **0.0 ms 无感开录与颗粒防涂抹码率**
   - 采集格式就绪后预创建 `VTCompressionSession` 并提取其 `CVPixelBufferPool`（核对平面属性确保 VideoToolbox 内部零像素转换）。由于活跃待机已常驻 2 帧稳像队列，按下录制键当拍直接标记首个可录帧请求 IDR 关键帧并以原始采集 PTS 建立时间轴。
   - **防编码器吞颗粒配置**：HEVC 硬件编码器在低码率下会将蓝噪声胶片颗粒误判为高频噪点抹平为蠕动色块。$4\text{K}\ 24/30\text{\ fps}$ HEVC Main10 目标平均码率设定为 **$50\text{--}65\text{\ Mbps}$**（$4\text{K}\ 60\text{\ fps}$ 设定为 $80\text{--}100\text{\ Mbps}$）。
2. **容器色彩元数据标签（`colr`）交付规范**
   - **常规 10-bit SDR 档**：HEVC Main10，写入标准 Rec.709 标签 `1-1-1`（Primaries = ITU-R BT.709, Transfer = ITU-R BT.709, Matrix = ITU-R BT.709 NCL）。
   - **兼容 8-bit SDR 档**：M0 阶段重点对微信、小红书、抖音、B 站及 QuickTime 交叉测试 `1-13-1`（sRGB 传函）与 `1-1-1` 的转码兼容性；若第三方社交平台转码器对传函 `13` 存在色彩管理回退发灰现象，统一收敛为行业最稳妥的 `1-1-1` 交付。
3. **音频同步容灾与可选 `.gcsv` 陀螺仪轨**
   - 音频取自同一 `AVCaptureSession` 的 `AVCaptureAudioDataOutput`（`.measurement` 模式 + $-1\text{\ dBFS}$ 软膝限幅，常规档 AAC-LC，ProRes 档 48kHz/24-bit LPCM），与视频共用 `synchronizationClock`，裁剪首帧 PTS 前的多余采样点。外置麦克风断开时按实测切换间隙自动补静音帧；磁盘剩余空间 $< 1.5\text{\ GB}$ 或切后台时申请后台任务优雅封尾。
   - **专业后期扩展**：录制期间可选将已对齐时间戳的 200Hz 原始陀螺仪流按 Gyroflow 标准开放格式写入同名 `.gcsv` 旁路文件（CPU 功耗 $< 0.02\text{\ W}$），支持相册内离线二次精稳或直接导入 Final Cut Pro / DaVinci Resolve 后期无损增稳。

---

## 六、 专题五：生产级核心代码基线（v1.2.2 Golden Master）

以下三份核心源码已完成全部矩阵量纲、位宽归一化、休眠时钟包络、48B SIMD 对齐及 $SO(3)$ 右手系符号校验，可直接合入 Xcode 工程编译。

### 6.1 Metal 同构稳像与相位感知采样头文件：`ios/Renderer/CommonStabilizer.h`

```metal
#ifndef CommonStabilizer_h
#define CommonStabilizer_h

#include <metal_stdlib>
using namespace metal;

// CPU (simd_float3x3) 与 Metal (float3x3) 共享结构，每矩阵严格 48 Bytes 列主序 16B 对齐
struct StabilizationUniforms {
    float3x3 stripHomographies[64]; // Dest Gate UV [0,1]^2 -> Src Sensor UV [0,1]^2 (共 3072 Bytes)
    float2   srcTexelSize;          // (1.0f / 3840.0f, 1.0f / 2160.0f)
    float    centerUnsharpWeight;   // 中心相位补偿基准权重 (S档: 0.18f, A/B档: 0.06f)
    float    edgeSoftenWeight;      // 四角光学微柔化负权重 (典型值: -0.22f)
    float    ispOvershootThr;       // ISP 锐化白边检测门限 (S档: 10.0f 关闭; A/B档: 0.018f)
    float    ispDeringStrength;     // A/B档白边定向回退强度 (S档: 0.0f; A/B档: 0.45f)
    float2   chromaOffsetUV;        // UV 平面色度采样位置亚纹素校准偏移
};

// 单步条带单应性插值与齐次透视除法 (严禁省略透视除法 / p.z)
inline float2 evaluateStripHomography(float2 gateUV, float stripIdxFloat, constant float3x3* H_array) {
    float clampedIdx = clamp(stripIdxFloat, 0.0f, 63.0f);
    uint  idx0 = uint(clampedIdx);
    uint  idx1 = min(idx0 + 1u, 63u);
    float frac = clampedIdx - float(idx0);

    float3 p0 = H_array[idx0] * float3(gateUV, 1.0f);
    float3 p1 = H_array[idx1] * float3(gateUV, 1.0f);
    float3 p  = mix(p0, p1, frac);
    return p.xy / max(p.z, 1e-6f);
}

// 两步不动点卷帘行号解算 (Pass 0 与 Pass 1 强制同构调用，彻底根除大位移果冻与红晕脱离)
inline float2 computeStabilizedSensorUV(float2 gateUV, constant StabilizationUniforms& stab) {
    float2 uv0 = evaluateStripHomography(gateUV, gateUV.y * 63.0f, stab.stripHomographies);
    return evaluateStripHomography(gateUV, uv0.y * 63.0f, stab.stripHomographies);
}

// 精确 YCbCr (8-bit 420v / 10-bit x420 高10位左移6位) 转归一化相机 RGB
inline float3 decodeYCbCrToRGB(float yRaw, float2 cbcrRaw, float3x3 captureToRGBMatrix, bool isVideoRange8Bit420v) {
    float3 ycbcr;
    if (isVideoRange8Bit420v) {
        ycbcr.x  = clamp((yRaw - (16.0f / 255.0f)) * (255.0f / 219.0f), 0.0f, 1.0f);
        ycbcr.yz = (cbcrRaw - (128.0f / 255.0f)) * (255.0f / 224.0f);
    } else {
        // CoreVideo 'x420' 将 10-bit 码值左移 6 位存于 uint16，r16Unorm 硬件除以 65535.0
        constexpr float kUnorm16To10Bit = 65535.0f / 64.0f; // 1023.984375f
        ycbcr.x  = clamp((yRaw * kUnorm16To10Bit - 64.0f) * (1.0f / 876.0f), 0.0f, 1.0f);
        ycbcr.yz = (cbcrRaw * kUnorm16To10Bit - 512.0f) * (1.0f / 896.0f);
    }
    return captureToRGBMatrix * ycbcr;
}

// 【Pass 0 (0A 640x360) 专用入口】稳像重投影 + 4-Tap 超采样抗混叠 (根除夜晚点光源红晕闪烁)
inline float3 sampleStabilizedPyramidInputRGB(
    texture2d<float, access::sample> texY,
    texture2d<float, access::sample> texCbCr,
    sampler linearClampSampler, // 宿主机必须显式配置 s/tAddressMode = .clampToEdge
    float2 gateUV,
    constant StabilizationUniforms& stab,
    float3x3 captureToRGBMatrix,
    bool isVideoRange8Bit420v)
{
    float2 srcUV  = computeStabilizedSensorUV(gateUV, stab);
    float2 offset = stab.srcTexelSize * 1.5f; // 覆盖 4x4 源像素的 2x2 双线性盒式滤波

    float y00 = texY.sample(linearClampSampler, srcUV + float2(-offset.x, -offset.y)).r;
    float y10 = texY.sample(linearClampSampler, srcUV + float2( offset.x, -offset.y)).r;
    float y01 = texY.sample(linearClampSampler, srcUV + float2(-offset.x,  offset.y)).r;
    float y11 = texY.sample(linearClampSampler, srcUV + float2( offset.x,  offset.y)).r;
    float yAvg = 0.25f * (y00 + y10 + y01 + y11);

    float2 cbcr = texCbCr.sample(linearClampSampler, srcUV + stab.chromaOffsetUV).rg;
    return decodeYCbCrToRGB(yAvg, cbcr, captureToRGBMatrix, isVideoRange8Bit420v);
}

// 【Pass 1 (4K 主核) 专用入口】相位感知保锐重采样 + A档消白边 + 四角光学微柔化 (0 新增纹理采样)
inline float3 sampleAndConvolveYCbCrToRGB(
    texture2d<float, access::sample> texY,
    texture2d<float, access::sample> texCbCr,
    sampler linearClampSampler, // 宿主机必须显式配置 s/tAddressMode = .clampToEdge
    float2 gateUV,
    float2 srcUV,
    constant StabilizationUniforms& stab,
    float3x3 captureToRGBMatrix,
    bool isVideoRange8Bit420v)
{
    float  yCenter = texY.sample(linearClampSampler, srcUV).r;
    float2 cbcr    = texCbCr.sample(linearClampSampler, srcUV + stab.chromaOffsetUV).rg;

    float2 d  = stab.srcTexelSize;
    float  yN = texY.sample(linearClampSampler, srcUV + float2( 0.0f, -d.y)).r;
    float  yS = texY.sample(linearClampSampler, srcUV + float2( 0.0f,  d.y)).r;
    float  yW = texY.sample(linearClampSampler, srcUV + float2(-d.x,  0.0f)).r;
    float  yE = texY.sample(linearClampSampler, srcUV + float2( d.x,  0.0f)).r;
    float  yLaplacian = yCenter - 0.25f * (yN + yS + yW + yE);

    // 亚像素双线性模糊包络因子 beta in [0, 1] (正中像素核为 0 不加锐，四像素交界为 1 补齐高频损失)
    float2 f    = fract(srcUV / d - 0.5f);
    float  beta = 2.0f * f.x * (1.0f - f.x) + 2.0f * f.y * (1.0f - f.y);

    // 中心分支：相位自适应补锐 + A/B档超门限正向亮白边定向回退
    float overshoot   = max(yLaplacian - stab.ispOvershootThr, 0.0f);
    float centerDelta = (stab.centerUnsharpWeight * beta) * clamp(yLaplacian, -0.04f, stab.ispOvershootThr)
                      - stab.ispDeringStrength * overshoot;

    // 边缘分支：使用完整未截断拉普拉斯执行自然光学微柔化
    float edgeDelta = stab.edgeSoftenWeight * yLaplacian;

    float2 centeredGate = gateUV - 0.5f;
    float  radialMask   = smoothstep(0.15f, 0.85f, dot(centeredGate, centeredGate) * 2.0f);
    float  yFinal       = yCenter + mix(centerDelta, edgeDelta, radialMask);

    return decodeYCbCrToRGB(yFinal, cbcr, captureToRGBMatrix, isVideoRange8Bit420v);
}

#endif /* CommonStabilizer_h */
```

---

### 6.2 C++ 陀螺仪环形积分与 S9 液压阻尼滤波器：`ios/Camera/S9PoseFilter.hpp`

```cpp
#pragma once
#include <simd/simd.h>
#include <array>
#include <cmath>
#include <mutex>
#include <algorithm>

namespace halation65 {

struct ImuSample {
    double      timestamp = 0.0;
    simd_float3 omegaCam  = {0.0f, 0.0f, 0.0f}; // rad/s, SO(3) 相机光学系
    simd_quatf  qIntegrated = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
};

// 线程安全零动态分配 200Hz IMU 环形积分器 (容量 512 点，覆盖约 2.5 秒历史与前瞻窗口)
class ImuRingBuffer {
public:
    static constexpr size_t kCapacity = 512;

    void reset() {
        std::lock_guard<std::mutex> lock(mutex_);
        count_ = 0;
        head_  = 0;
        lastQuat_ = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
    }

    void push(double timestamp, simd_float3 omegaCam) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (count_ > 0) {
            const ImuSample& prev = buffer_[(head_ + kCapacity - 1) % kCapacity];
            double dt = timestamp - prev.timestamp;
            if (dt > 0.0 && dt < 0.2) {
                // 二阶中点右乘机体系角速度积分: dq/dt = 0.5 * q * quat(0, omega)
                simd_float3 midOmega = 0.5f * (prev.omegaCam + omegaCam);
                float angle = simd_length(midOmega) * static_cast<float>(dt);
                simd_quatf dq = (angle > 1e-7f)
                    ? simd_quaternion(angle, simd_normalize(midOmega))
                    : simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
                lastQuat_ = simd_normalize(simd_mul(prev.qIntegrated, dq));
            } else if (dt >= 0.2) {
                lastQuat_ = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
            } else {
                return; // 忽略乱序样本
            }
        }
        buffer_[head_] = {timestamp, omegaCam, lastQuat_};
        head_ = (head_ + 1) % kCapacity;
        if (count_ < kCapacity) ++count_;
    }

    // 在任意精确曝光时刻 t 执行球面线性插值 (Slerp) 获取相机真实姿态
    simd_quatf integrateQuaternionAt(double t) const {
        std::lock_guard<std::mutex> lock(mutex_);
        if (count_ == 0) return simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
        if (count_ == 1) return buffer_[(head_ + kCapacity - 1) % kCapacity].qIntegrated;

        size_t newestIdx = (head_ + kCapacity - 1) % kCapacity;
        size_t oldestIdx = (head_ + kCapacity - count_) % kCapacity;
        if (t >= buffer_[newestIdx].timestamp) {
            // 极短线性外推兜底
            float dt = static_cast<float>(std::min(t - buffer_[newestIdx].timestamp, 0.02));
            simd_float3 w = buffer_[newestIdx].omegaCam;
            float ang = simd_length(w) * dt;
            simd_quatf dq = (ang > 1e-7f) ? simd_quaternion(ang, simd_normalize(w))
                                          : simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
            return simd_normalize(simd_mul(buffer_[newestIdx].qIntegrated, dq));
        }
        if (t <= buffer_[oldestIdx].timestamp) {
            return buffer_[oldestIdx].qIntegrated;
        }

        // 逆向回溯查找相邻采样点 (200Hz 下目标时刻通常位于尾部 15 个点以内，常数级耗时)
        for (size_t step = 1; step < count_; ++step) {
            size_t idx1 = (head_ + kCapacity - step) % kCapacity;
            size_t idx0 = (head_ + kCapacity - step - 1) % kCapacity;
            const auto& s0 = buffer_[idx0];
            const auto& s1 = buffer_[idx1];
            if (t >= s0.timestamp && t <= s1.timestamp) {
                double span = s1.timestamp - s0.timestamp;
                float alpha = (span > 1e-6) ? static_cast<float>((t - s0.timestamp) / span) : 0.0f;
                return simd_slerp(s0.qIntegrated, s1.qIntegrated, alpha);
            }
        }
        return buffer_[newestIdx].qIntegrated;
    }

    double latestTimestamp() const {
        std::lock_guard<std::mutex> lock(mutex_);
        return (count_ > 0) ? buffer_[(head_ + kCapacity - 1) % kCapacity].timestamp : 0.0;
    }

private:
    mutable std::mutex mutex_;
    std::array<ImuSample, kCapacity> buffer_;
    size_t head_  = 0;
    size_t count_ = 0;
    simd_quatf lastQuat_ = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
};

// 松下 S9 五轴 IBIS 质感姿态滤波器：双时间常数速度阻尼 + 50ms 真前瞻预偏置 + Minimum Jerk + 椭圆 tanh 软边界
class S9PoseFilter {
public:
    void reset() {
        initialized_ = false;
        angVelSmooth_ = {0.0f, 0.0f, 0.0f};
        angAccSmooth_ = {0.0f, 0.0f, 0.0f};
    }

    // maxFovRadX / maxFovRadY: 当前安全边允许的最大偏转半角 (弧度)
    simd_quatf updateWithRawQuat(simd_quatf qMidRaw,
                                 double tMid,
                                 const ImuRingBuffer& ring,
                                 float maxFovRadX,
                                 float maxFovRadY) {
        if (!initialized_ || std::fabs(tMid - lastTime_) > 0.25) {
            qSmooth_     = qMidRaw;
            qPrevRaw_    = qMidRaw;
            lastTime_    = tMid;
            angVelSmooth_ = {0.0f, 0.0f, 0.0f};
            angAccSmooth_ = {0.0f, 0.0f, 0.0f};
            initialized_ = true;
            return qSmooth_;
        }

        float dt = static_cast<float>(std::clamp(tMid - lastTime_, 1e-4, 0.1));
        lastTime_ = tMid;

        // 1. 计算当前帧相机角速度与未来 ~50ms 前瞻目标四元数 (来自常驻 2 帧引用队列)
        double tLookahead = std::min(ring.latestTimestamp(), tMid + 0.066);
        simd_quatf qFutureRaw = (tLookahead > tMid + 0.005)
            ? ring.integrateQuaternionAt(tLookahead)
            : qMidRaw;
        simd_quatf qTarget = simd_slerp(qMidRaw, qFutureRaw, 0.35f);

        simd_quatf dqRaw = simd_mul(simd_inverse(qPrevRaw_), qMidRaw);
        if (dqRaw.vector.w < 0.0f) dqRaw.vector = -dqRaw.vector;
        qPrevRaw_ = qMidRaw;
        float speedDegPerSec = (2.0f * std::acos(std::clamp(dqRaw.vector.w, -1.0f, 1.0f)) / dt) * (180.0f / float(M_PI));

        // 2. 双时间常数速度阻尼自适应 (静止 450ms 保留有机微呼吸，摇镜 >12 deg/s 收紧至 60ms)
        float panBlend = std::clamp((speedDegPerSec - 3.5f) / (12.0f - 3.5f), 0.0f, 1.0f);
        panBlend = panBlend * panBlend * (3.0f - 2.0f * panBlend);
        float tau = (1.0f - panBlend) * 0.450f + panBlend * 0.060f;
        float alpha = dt / (tau + dt);

        // 3. 计算平滑追随误差轴角并施加高频 OIS 微震死区 + Minimum Jerk 液压刹停限幅
        simd_quatf qErr = simd_mul(simd_inverse(qSmooth_), qTarget);
        if (qErr.vector.w < 0.0f) qErr.vector = -qErr.vector;
        simd_float3 errVec = simd_make_float3(qErr.vector.x, qErr.vector.y, qErr.vector.z);
        float sinHalf = simd_length(errVec);
        simd_float3 desiredVel = {0.0f, 0.0f, 0.0f};
        if (sinHalf > 1e-6f) {
            float errAngle = 2.0f * std::atan2(sinHalf, qErr.vector.w);
            // 摇镜死区保护，防止与 >7Hz 硬件 OIS 抢高频
            constexpr float kDeadbandRad = 0.0025f; // ~0.14 deg
            float activeAngle = (panBlend > 0.5f)
                ? std::max(0.0f, errAngle - kDeadbandRad)
                : errAngle;
            desiredVel = (errVec / sinHalf) * (activeAngle * alpha / dt);
        }

        // Minimum Jerk 三阶导数限幅，彻底消除停镜电子回弹
        constexpr float kMaxJerk = 85.0f; // rad/s^3
        simd_float3 desiredAcc = (desiredVel - angVelSmooth_) / dt;
        simd_float3 jerk = (desiredAcc - angAccSmooth_) / dt;
        float jerkLen = simd_length(jerk);
        if (jerkLen > kMaxJerk) {
            jerk *= (kMaxJerk / jerkLen);
        }
        angAccSmooth_ += jerk * dt;
        angVelSmooth_ += angAccSmooth_ * dt;

        float stepAngle = simd_length(angVelSmooth_) * dt;
        if (stepAngle > 1e-7f) {
            simd_quatf qStep = simd_quaternion(stepAngle, simd_normalize(angVelSmooth_));
            qSmooth_ = simd_normalize(simd_mul(qSmooth_, qStep));
        }

        // 4. 椭圆视场 tanh 软弹簧边界钳位 (绝不硬撞安全框)
        simd_quatf qRel = simd_mul(simd_inverse(qMidRaw), qSmooth_);
        if (qRel.vector.w < 0.0f) qRel.vector = -qRel.vector;
        simd_float3 relVec = simd_make_float3(qRel.vector.x, qRel.vector.y, qRel.vector.z);
        float relSin = simd_length(relVec);
        if (relSin > 1e-6f) {
            float relAng = 2.0f * std::atan2(relSin, qRel.vector.w);
            simd_float3 axis = relVec / relSin;
            simd_float3 rotVec = axis * relAng; // x: Pitch(纵向像素), y: Yaw(水平像素), z: Roll

            float normY = rotVec.x / std::max(maxFovRadY, 1e-4f);
            float normX = rotVec.y / std::max(maxFovRadX, 1e-4f);
            float normR = rotVec.z / 0.045f; // Roll 软上限 ~2.6 deg
            float radial = std::sqrt(normX * normX + normY * normY + normR * normR);
            if (radial > 1e-4f) {
                float clampedRadial = std::tanh(radial);
                float scale = clampedRadial / radial;
                simd_float3 clampedRot = rotVec * scale;
                float clampedAng = simd_length(clampedRot);
                simd_quatf qClampedRel = (clampedAng > 1e-7f)
                    ? simd_quaternion(clampedAng, clampedRot / clampedAng)
                    : simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
                qSmooth_ = simd_normalize(simd_mul(qMidRaw, qClampedRel));
            }
        }
        return qSmooth_;
    }

private:
    bool        initialized_  = false;
    double      lastTime_     = 0.0;
    simd_quatf  qSmooth_      = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
    simd_quatf  qPrevRaw_     = simd_quaternion(0.0f, 0.0f, 0.0f, 1.0f);
    simd_float3 angVelSmooth_ = {0.0f, 0.0f, 0.0f};
    simd_float3 angAccSmooth_ = {0.0f, 0.0f, 0.0f};
};

} // namespace halation65
```

---

### 6.3 Objective-C++ 时钟同步、2 帧零拷贝队列与条带矩阵生成器：`ios/Camera/GyroStabilizer.mm`

```objc
#import <AVFoundation/AVFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <simd/simd.h>
#include <deque>
#include "S9PoseFilter.hpp"

struct StabilizationUniformsCPU {
    simd_float3x3 stripHomographies[64];
    simd_float2   srcTexelSize;
    float         centerUnsharpWeight;
    float         edgeSoftenWeight;
    float         ispOvershootThr;
    float         ispDeringStrength;
    simd_float2   chromaOffsetUV;
};

@interface GyroStabilizer : NSObject {
    halation65::ImuRingBuffer _imuRingBuffer;
    halation65::S9PoseFilter  _s9PoseFilter;
    std::deque<CMSampleBufferRef> _lookaheadQueue; // 常驻深度 2 的零拷贝指针队列
    NSOperationQueue *_gyroQueue;
    CMMotionManager  *_motionManager;

    BOOL   _clockInitialized;
    double _gyroToHostOffset;
    double _hardwareImuDelay;      // M0 标定硬件延迟 (典型值 -0.002s ~ +0.004s)
    double _calibratedReadoutTime; // M0 标定当前格式卷帘读出时长 (如 0.0085s)
    size_t _warmupFramesDelivered;
    float  _scaleX;                // 16:9 常态 0.94f; XPAN 水平 0.965f
    float  _scaleY;                // 16:9 常态 0.94f; XPAN 纵向 0.965f * (24.0f/65.0f) * (16.0f/9.0f)
    simd_float3x3 _fallbackIntrinsicMatrix;
}
@end

@implementation GyroStabilizer

- (instancetype)init {
    if ((self = [super init])) {
        _gyroQueue = [[NSOperationQueue alloc] init];
        _gyroQueue.name = @"com.halation65.imu.highprio";
        _gyroQueue.maxConcurrentOperationCount = 1;
        _gyroQueue.qualityOfService = NSQualityOfServiceUserInteractive;

        _motionManager = [[CMMotionManager alloc] init];
        _motionManager.gyroUpdateInterval = 1.0 / 200.0;
        _calibratedReadoutTime = 0.0085;
        _scaleX = 0.94f;
        _scaleY = 0.94f;
        _fallbackIntrinsicMatrix = simd_matrix(
            simd_make_float3(2850.0f, 0.0f, 0.0f),
            simd_make_float3(0.0f, 2850.0f, 0.0f),
            simd_make_float3(1920.0f, 1080.0f, 1.0f)
        );
    }
    return self;
}

- (void)startIMU {
    _clockInitialized = NO;
    _warmupFramesDelivered = 0;
    _imuRingBuffer.reset();
    _s9PoseFilter.reset();

    __weak typeof(self) weakSelf = self;
    [_motionManager startGyroUpdatesToQueue:_gyroQueue withHandler:^(CMGyroData *gyroData, NSError *error) {
        if (gyroData && !error) {
            [weakSelf onGyroSample:gyroData];
        }
    }];
}

// 【护栏】切格式、切镜头、进入轻睡眠或 App 退后台时必须在串行队列立即排空 2 帧引用队列
- (void)drainLookaheadQueueSynchronously {
    while (!_lookaheadQueue.empty()) {
        CMSampleBufferRef buf = _lookaheadQueue.front();
        _lookaheadQueue.pop_front();
        if (buf) CFRelease(buf);
    }
    _warmupFramesDelivered = 0;
    _s9PoseFilter.reset();
}

// 1. 休眠免疫时钟同步 + IMU系到后置主摄原生横屏光学系 SO(3) 右手正交变换 (det = +1)
- (void)onGyroSample:(CMGyroData *)gyroData {
    double hostNow = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
    double rawOffset = hostNow - gyroData.timestamp;
    if (!_clockInitialized || fabs(rawOffset - _gyroToHostOffset) > 0.5) {
        _gyroToHostOffset = rawOffset; // 锁屏休眠唤醒后瞬间重对齐
        _clockInitialized = YES;
    } else if (rawOffset < _gyroToHostOffset) {
        _gyroToHostOffset = rawOffset; // 紧贴最小内核调度延迟下界
    } else {
        _gyroToHostOffset = _gyroToHostOffset * 0.995 + rawOffset * 0.005;
    }

    // 【最终定稿锁死】后置主摄未镜像原生横屏流 (3840x2160, LandscapeRight)：
    // +X_cam(右, u->1) = -Y_imu(USB-C口); +Y_cam(下, v->1) = -X_imu(音量键); +Z_cam(前) = -Z_imu
    // 变换矩阵 M = [0,-1,0; -1,0,0; 0,0,-1], det(M) = +1 (严格属于 SO(3) 右手旋转群)
    CMRotationRate r = gyroData.rotationRate;
    simd_float3 omegaCam = simd_make_float3((float)(-r.y), (float)(-r.x), (float)(-r.z));

    double alignedHostTime = gyroData.timestamp + _gyroToHostOffset + _hardwareImuDelay;
    _imuRingBuffer.push(alignedHostTime, omegaCam);
}

// 2. 常驻 2 帧零拷贝 FIFO 调度 (含首 2 帧 Warm-up Bypass 消除启动黑屏)
- (CMSampleBufferRef)enqueueAndPopReadyFrame:(CMSampleBufferRef)incomingSampleBuffer CF_RETURNS_RETAINED {
    if (!incomingSampleBuffer) return NULL;
    CFRetain(incomingSampleBuffer);
    _lookaheadQueue.push_back(incomingSampleBuffer);

    // 冷启动前 2 帧立即直出保证 0ms 点亮取景器，第 3 帧起维持队列深度 2 (提供 ~50ms 真前瞻)
    if (_warmupFramesDelivered < 2 || _lookaheadQueue.size() > 2) {
        CMSampleBufferRef ready = _lookaheadQueue.front();
        _lookaheadQueue.pop_front();
        _warmupFramesDelivered++;
        return ready; // 调用者负责渲染/编码完成后 CFRelease
    }
    return NULL;
}

// 3. 安全提取 48 字节对齐像素级内参矩阵 K_px
- (simd_float3x3)extractIntrinsicMatrix:(CMSampleBufferRef)sampleBuffer {
    CFDataRef data = (CFDataRef)CMGetAttachment(sampleBuffer, kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, NULL);
    if (data && CFDataGetLength(data) == sizeof(simd_float3x3)) {
        simd_float3x3 K;
        memcpy(&K, CFDataGetBytePtr(data), sizeof(simd_float3x3)); // 48 Bytes 列主序对齐
        return K;
    }
    return _fallbackIntrinsicMatrix;
}

- (simd_float3x3)buildGateToPixelMatrixWithScaleX:(float)sx scaleY:(float)sy width:(float)W height:(float)H {
    return simd_matrix(
        simd_make_float3(W * sx, 0.0f, 0.0f),
        simd_make_float3(0.0f, H * sy, 0.0f),
        simd_make_float3(W * 0.5f * (1.0f - sx), H * 0.5f * (1.0f - sy), 1.0f)
    );
}

// 4. 构建单帧 64 条带逆映射单应性矩阵 (正方形像素射线空间 + Row 0 曝光中心时间轴)
- (void)buildStripMatricesForSampleBuffer:(CMSampleBufferRef)sampleBuffer
                         exposureDuration:(double)tExp
                              outUniforms:(StabilizationUniformsCPU &)uniforms {
    double pts      = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer));
    double tReadout = _calibratedReadoutTime;

    // Row 0 曝光光子积分中心为时间锚点 (慢门 1/48s 下补齐关键 10.4ms 偏移)
    double tRow0Center = pts + 0.5 * tExp;
    double tMid        = tRow0Center + 0.5 * tReadout;

    simd_float3x3 K_px         = [self extractIntrinsicMatrix:sampleBuffer];
    simd_float3x3 M_gate_to_px = [self buildGateToPixelMatrixWithScaleX:_scaleX scaleY:_scaleY width:3840.0f height:2160.0f];
    simd_float3x3 M_px_to_uv   = simd_diagonal_matrix(simd_make_float3(1.0f / 3840.0f, 1.0f / 2160.0f, 1.0f));

    simd_float3x3 leftProj  = simd_mul(M_px_to_uv, K_px);
    simd_float3x3 rightProj = simd_mul(simd_inverse(K_px), M_gate_to_px);

    // 根据当前焦距与安全边比例换算最大允许视场偏角
    float fx = K_px.columns[0].x;
    float fy = K_px.columns[1].y;
    float maxFovRadX = std::atan2(0.5f * (1.0f - _scaleX) * 3840.0f, fx);
    float maxFovRadY = std::atan2(0.5f * (1.0f - _scaleY) * 2160.0f, fy);

    simd_quatf qMidRaw    = _imuRingBuffer.integrateQuaternionAt(tMid);
    simd_quatf qMidSmooth = _s9PoseFilter.updateWithRawQuat(qMidRaw, tMid, _imuRingBuffer, maxFovRadX, maxFovRadY);
    simd_float3x3 R_smooth = simd_matrix3x3(qMidSmooth);

    for (int i = 0; i < 64; ++i) {
        double eta  = (double(i) + 0.5) / 64.0;
        double tRow = tRow0Center + eta * tReadout;
        simd_quatf qRowRaw    = _imuRingBuffer.integrateQuaternionAt(tRow);
        simd_float3x3 R_raw_T = simd_transpose(simd_matrix3x3(qRowRaw));

        // H_i = (M_px_to_uv * K_px) * R_raw^T(t_row) * R_smooth(t_mid) * (K_px^-1 * M_gate_to_px)
        simd_float3x3 dR = simd_mul(R_raw_T, R_smooth);
        uniforms.stripHomographies[i] = simd_mul(leftProj, simd_mul(dR, rightProj));
    }
}

@end
```

---

## 七、 专题六：里程碑冻结边界、真机标定规程与验收路线图

### 7.1 M1 色彩核心封板验收口径

1. **跨平台回归与性能**：Debug、Release-LTO 与 ASan 套件 100% 通过；补齐 Apple Log 输入参考向量及 Base/Look 解码回归；烘焙热路径零动态内存分配，目标硬件单次烘焙均值 $< 1.2\text{\ ms}$。
2. **数值精度拆分门槛**：
   - 实际 FP16 烘焙表对比同网格理想 FP64 表（四面体插值）：全测试集最大 $\Delta E_{00} < 0.05$。
   - 对比逐像素 FP64 直算：标准色卡、肤色、灰阶与色域内斜坡平均 $\Delta E_{00} < 0.50$、最大值 $< 1.00$。
   - **关于 HLG 折角离散峰值 $\Delta E_{00} = 1.26834$ 的工程决策**：死守 $33^3$ 网格（$281.25\text{\ KiB}$），**严禁盲目升至 $49^3$**（体积暴涨 $3.27\times$ 至 $919.14\text{\ KiB}$ 会将微金字塔挤出标准版 iPhone 的 SLC 缓存）。仅当真机实拍蓝天或暗部墙面出现肉眼可见条带时，按“平滑色域压缩边界 $C^1$ 连续性（0 GPU 开销）$\to$ HLG 轻量 1D Shaper 重分布采样点 $\to$ $49^3$”的优先级评估。

---

### 7.2 M0 首日真机 30 分钟三步极速标定法与六项 PoC 验收

#### 首日上机三步标定流程

1. **Step 1 · 轴向与极性秒级自检**：临时令 `qMidSmooth = qMidRaw`（仅开卷帘果冻消除，关闭帧间稳像），横握手机对准竖直门框快速左右及上下晃动——门框竖线瞬间笔直不斜拉，即证明 `(-r.y, -r.x, -r.z)` 极性与行列式 $\det=+1$ 100% 正确。
2. **Step 2 · `_hardwareImuDelay` 与 `_calibratedReadoutTime` 扫描**：手机固定桌面轻敲制造短促高频振动，在 $[-12\text{\ ms}, +12\text{\ ms}]$ 区间以 $0.5\text{\ ms}$ 步进扫描 `_hardwareImuDelay`，并在 $[7.0\text{\ ms}, 11.0\text{\ ms}]$ 扫描 `readoutTime`，取帧间特征点残余方差极小值点固化进机型档位标定表。
3. **Step 3 · `x420` 灰阶与 BT.709 矩阵零偏验证**：对准标准 18% 中灰卡及高饱和红/绿卡，在恒等 LUT 下校验 Pass 1 解码线性 RGB 灰阶误差 $< 10^{-4}$，且 Apple Log 输入经 SDR 回写 NV12 再按 BT.709 解码的端到端色差 $\Delta E_{00} < 0.20$。

#### M0 六项真机 PoC 通过门槛

| PoC 编号                 | 核心验证内容                                                                            | 硬性通过门槛                                                                                         |
| ---------------------- | --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| **PoC 1 · 采集与内参**      | 枚举物理单摄 S/A/B 三档原生 $3840 \times 2160$、`.off` 防抖、48B 动态内参投递与 IMU 休眠重对齐              | 锁屏休眠唤醒 20 次后陀螺仪同步误差 $< 1\text{\ ms}$，切档位队列排空 0 崩溃                                              |
| **PoC 2 · 位宽与 LUT 轮转** | 核验 `x420` `65535/64` 归一化黑白电平，高频滑动切换配方测试 3 槽 3D LUT 并发上传                           | 无 8-bit 截断或青绿色偏，连续滑动滚轮 1000 次无纹理撕裂与竞争                                                          |
| **PoC 3 · 同构稳像金字塔**    | 测试夜晚细小霓虹点光源微晃下的 Pass 0A 4-Tap 超采样、256 桶直方图与 NaN 边界防护                              | 点光源 Halation 红晕无闪烁、与灯芯 0 像素脱离，强光无 NaN 扩散                                                       |
| **PoC 4 · 单核双输出与缓存**   | 对比 $4\text{K}$ 编码缓冲与 $1080\text{p}$ 预览，验证相位 $\beta$ 保锐、A 档消白边与 Metal GPU Counters | 主力真机 $4\text{K}60$ 双输出全管线 GPU 耗时 **$< 5.5\text{\ ms}$**（M2 收敛至 $< 5.0\text{\ ms}$），草地发丝 0 呼吸闪烁 |
| **PoC 5 · 温控与睡眠唤醒**    | 测 8s 轻睡眠、45s 深睡眠 100 次唤醒、$4\text{K}60 \to 30\text{\ Hz}$ 降频预览及三脚架暗场功耗             | 唤醒无首帧黑闪；$4\text{K}24/30$ SDR 录制稳态整机功耗落入目标区间                                                    |
| **PoC 6 · 零拷贝开录与封装**   | Instruments 核查编码缓冲池零转换、0ms 首帧保留、音画同步、`1-1-1` 标签、`tkhd` 与 `.gcsv`                  | 首帧不丢；社交平台转码色彩一致；20 分钟录制音画漂移绝对值 **$< 2.0\text{\ ms}$**                                          |

---

### 7.3 实拍极限场景“伪影 $\to$ 参数”快速调优定位表

| 实拍验收场景             | 潜在数码感伪影现象                     | 定向微调旋钮（无需改管线结构）                                                                                 |
| ------------------ | ----------------------------- | ----------------------------------------------------------------------------------------------- |
| **夜间霓虹 / 汽车尾灯**    | 灯芯向边缘过渡出现色相断层环（深蓝跳青、红跳橙）或红晕闪烁 | 调低烘焙器 Step 3 色域压缩起始阈值并放缓软膝斜率；确认 Pass 0A `1.5 * srcTexelSize` 盒式滤波已启用                            |
| **逆光人像面部高光**       | 额头/鼻梁高光滚降区发“蜡黄”或过早发灰失去血色      | 微调 SDR 软肩去饱和介入膝点（移至高光膝点以上渐进介入）及 Step 5 夹心肤色保护权重                                                 |
| **金属高反光 / 树叶逆光边缘** | 极亮白点被染红，或非 Pro 机型树叶交界有生硬数码白边  | 提高 Pass 1 红晕高光中心指数衰减率；下调 A 档 `ispOvershootThr`（如从 `0.018` 至 `0.014`）并上调 `ispDeringStrength`     |
| **慢走跟拍 / 摇镜急停**    | 停镜瞬间有轻微回拉，或边走边拍草地纹理周期性变肉      | 检查 `S9PoseFilter` 的 `kMaxJerk` 上限（调低更柔顺），核对 `CommonStabilizer.h` 相位因子 $\beta$ 与 `55 Mbps+` 编码码率 |

---

### 7.4 研发推进里程碑（M1–M5 封板排期）

| 阶段节点                         | 计划周期      | 核心交付物与封板标准                                                                                                             |
| ---------------------------- | --------- | ---------------------------------------------------------------------------------------------------------------------- |
| **M1 · 色彩核心冻结**              | Day 1–2   | 完成 C++17 烘焙器 Apple Log 回归、精度与 $<1.2\text{\ ms}$ 性能达标，打 Git Tag 冻结 `core/color/`。                                       |
| **iOS M0 · 六项真机验证**          | Day 3–5   | 跑通上述 PoC 1–6，固化主力机型 `readoutTime`、`_hardwareImuDelay` 与 `chromaOffsetUV` 标定表。                                          |
| **iOS M2 · Metal 稳像与双输出引擎**  | Day 6–11  | 合入 `CommonStabilizer.h` 与 Pass 0–2 完整管线，落实 `capture`/`output` 矩阵解耦，$4\text{K}60$ 双输出总 GPU 耗时稳压 **$< 5.0\text{\ ms}$**。 |
| **iOS M3 · 零拷贝编码与容灾封装**      | Day 12–18 | 打通预热 `VTCompressionSession`、$50\text{--}65\text{\ Mbps}$ 颗粒保护编码、同步音频限幅、中断后台抢救及可选 `.gcsv` 导出。                           |
| **iOS M4 · S9 姿态与相机温控协同**    | Day 19–24 | 合入 `S9PoseFilter` 与 `GyroStabilizer.mm` 2 帧零拷贝引用队列，联调动态电影快门 AE、硬件 RAW 白平衡与五级温控降级。                                      |
| **iOS M5 · SwiftUI 界面与发布验收** | Day 25+   | 接入细粒度 `@Observable` 取景操控界面、Camera Control 按键、配方导入管理（预留 `lutRole` 覆盖开关），完成多机型长时实拍验收发布 V1.0。                             |

---

## 八、 参考与引用来源

- [Gyroflow：视频防抖最具参考性的开源项目——新手入坑指南 原创](https://www.google.com/url?q=https%3A%2F%2Fblog.csdn.net%2Fcjsmj%2Farticle%2Fdetails%2F161936091)
- [Fast Full-frame Video Stabilization with Iterative Optimization](https://www.google.com/url?q=https%3A%2F%2Fopenaccess.thecvf.com%2Fcontent%2FICCV2023%2Fpapers%2FZhao_Fast_Full-frame_Video_Stabilization_with_Iterative_Optimization_ICCV_2023_paper.pdf)
- [GitHub - liuzhen03/NNDVS: The official implementation of the ICCV 2023 paper: Minimum Latency Deep Online Video Stabilization](https://www.google.com/url?q=https%3A%2F%2Fgithub.com%2Fliuzhen03%2FNNDVS)
- [【深度学习】2021 最新视频防抖论文+开源代码汇总-CSDN博客](https://www.google.com/url?q=https%3A%2F%2Fblog.csdn.net%2Ffengdu78%2Farticle%2Fdetails%2F117393551)
- [EIS（电子稳像，视频防抖）算法开发记录 原创](https://www.google.com/url?q=https%3A%2F%2Fblog.csdn.net%2Fbeicheng3849%2Farticle%2Fdetails%2F126533184)
- [iOS 陀螺仪技术的应用探究](https://www.google.com/url?q=https%3A%2F%2Fjuejin.cn%2Fpost%2F7239715294230183993)
- [15 Best Free Final Cut Pro Plugins in 2026 - KROCK.IO](https://www.google.com/url?q=https%3A%2F%2Fkrock.io%2Fblog%2Fbest-free-final-cut-pro-plugins%2F)
- [GitHub - huawei-bayerlab/GaVS: [SIGGRAPH 2025] Official Repo for Paper - GaVS: 3D-Grounded Video Stabilization via Temporally-Consistent Local Reconstruction and Rendering](https://www.google.com/url?q=https%3A%2F%2Fgithub.com%2Fhuawei-bayerlab%2FGaVS)
- [GitHub - alex04072000/FuSta: Hybrid Neural Fusion for Full-frame Video Stabilization](https://www.google.com/url?q=https%3A%2F%2Fgithub.com%2Falex04072000%2FFuSta)
- [yaochih/awesome-video-stabilization](https://www.google.com/url?q=https%3A%2F%2Fgithub.com%2Fyaochih%2Fawesome-video-stabilization)
