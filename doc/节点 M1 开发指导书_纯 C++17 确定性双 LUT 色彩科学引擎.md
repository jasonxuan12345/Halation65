# 节点 M1 开发指导书：纯 C++17 确定性双 LUT 色彩科学引擎（v5.1 独立闭环版）

> **文档状态**：可执行开发基线（适配「M0 真机数据后置回填」模式）  
> **对齐基线**：《鸿蒙原生 Real-Time LUT 影像引擎技术架构书（v5.1）》、《ArkTS + NDK C++ 工程目录结构与核心模块职责说明文档（v5.1）》、《项目节点安排与分模块独立开发路线图（v5.1）》  
> **开发角色**：阶段 A —— 色彩算法工程师  
> **运行与验证环境**：100% 个人电脑端（macOS / Windows / Linux，C++17 标准工具链），**严禁引入任何 HarmonyOS NDK、EGL、OpenGL ES 或 Vulkan 头文件**  
> **预计工期**：5 个有效工作日（Step 1 $\sim$ Step 5 逐层锁死）

---

## 一、 M0 未执行前提下的边界切分与参数预留契约

由于当前节点 M0（真机硬件底牌打印与 10-bit HLG 上屏探针）尚未执行，启动 M1 前必须首先明确 **`cpp/color/` 与真机硬件层的解耦边界**，并将所有可能受 M0 真机实测影响的经验常数抽离为独立可注入的标定配置结构 `ColorCalibrationConfig`。

### 1. 为什么 M0 未做完全不影响 M1 100% 闭环？

1. **输入域契约恒定**：无论真机最终在 M0/M2 选择 `samplerExternalOES` 还是 `Y/UV 双平面 + Limited-to-Full Uniform`，送入 $33^3$ 3D LUT 查表器的坐标永远是**已完成 Full-Range 归一化的 $[0.0, 1.0]^3$ 信号**。因此 Limited-to-Full Range 转换属于 GPU Shader（`OpticalModulator`），**不在 M1 `cpp/color/` 内部处理**。
2. **双底片路径全覆盖**：无论真机是否支持 10-bit `P010` 或老旗舰是否因功耗开启“极寒 8-bit 模式”，M1 本身就必须同时实现 **路径 A（10-bit HLG 场景线性化）** 与 **路径 B（8-bit BT.709 反 S 曲线 + 软膝降级）** 两条分支，并在 PC 端同时完成单测。

### 2. M0 待补充参数预留与默认基线表（M0 Backfill Contract）

在 `lut_types.h` 中专门定义 `ColorCalibrationConfig` 结构体，M1 开发与单测期间统一使用 **v5.1 架构书理论推导默认值**；待后续 M0/M2 真机实拍后，仅需通过配置项覆写，**`cpp/color/` 算法代码 0 行重构**：

| 预留字段名               | 物理含义                                               | M1 阶段默认值  | 后续 M0 / 真机回填来源与调整准则                                                                                                                                                                               |
| ------------------- | -------------------------------------------------- | --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `gamma_calib`       | 华为 ISP HLG 输出原厂微反差校正指数 $\gamma_{\text{calib}}$     | `$1.0f$`  | 预留范围 `$[0.95, 1.05]$`。M0 Step 2 实拍窗外高光与手背肤色（或灰阶卡）肉眼确认暗部不发灰即保持 `$1.0f$`。                                                                                                                           |
| `kappa_scale`       | HLG 逆 OETF 后的场景线性光曝光基准缩放因子 $\kappa_{\text{scale}}$ | `$2.16f$` | 将 HLG 编码中灰锚点对齐至线性 `$0.18$`（当 `$E'=0.5$` 时 `$\text{OETF}_{\text{HLG}}^{-1}(0.5) = 1/12 \approx 0.08333$`，乘 `$2.16$` 恰好映射至 `$0.18$` 线性中灰，且 `$E'=1.0$` 映射至线性 `$2.16 \sim 4.0+$` 高光余量）；可根据真机 AE 基线微调。 |
| `inv_s_contrast`    | 路径 B（8-bit `NV12` 降级）反 S 曲线中间调压平系数                 | `$0.22f$` | 压平系统 8-bit ISP 默认叠加的 S 型反差，待真机开启 `forceTierBMock` 对比 10-bit 与 8-bit 画面反差一致性后微调。                                                                                                                   |
| `soft_knee_tk`      | 路径 B 高光二阶有理软膝起始阈值 `$T_k$`                          | `$0.78f$` | 对 8-bit 信号 `$[0.78, 1.0]$` 区间执行平滑高光延展与防偏色脱色保护。                                                                                                                                                    |
| `soft_knee_max_lin` | 路径 B 虚拟线性高光延展上限                                    | `$4.0f$`  | 将 8-bit 中性亮部平滑映射至虚拟线性光 `$[1.0, 4.0]$` 以喂入 V-Log 高光肩部。                                                                                                                                             |

---

## 二、 M1 涉及目录结构与模块单向依赖图

M1 仅操作以下两个目录，模块间严格遵循**自底向上、无环单向依赖**：

```text
RealtimeLutCamera/
├── entry/src/main/cpp/color/                 # [生产代码] 纯 C++17 静态库 (零平台头文件依赖)
│   ├── CMakeLists.txt                        # Step 1 新建
│   ├── lut_types.h                           # Step 1 新建 (全局数据结构与 M0 标定预留槽)
│   ├── tetrahedral_ref.h / .cpp              # Step 1 新建 (CPU 无分支四面体插值器)
│   ├── cube_parser.h / .cpp                  # Step 2 新建 (.cube 解析清洗 + 5 锚点分类器)
│   ├── mobius_align.h / .cpp                 # Step 2 新建 (10 大官方表 + 亚网格抛物线 Möbius 对齐)
│   ├── cst_transform.h / .cpp                # Step 3 新建 (纯净 HLG 逆 OETF / 8-bit 软膝 / V-Log / OKLab)
│   ├── color_science.h / .cpp                # Step 4 新建 (CAT16 / 双照度解耦 / 夹心肤色 / H-K 密度 / ODT)
│   └── lut_baker.h / .cpp                    # Step 5 新建 (IDT-LMT-ODT 7 步静态折叠烘焙器)
│
└── tests/native_color_unit/                  # [PC 单测工程] 直接链接 cpp/color 静态库
    ├── CMakeLists.txt                        # Step 1 新建 (支持 Debug ASan/UBSan 与 Release -O3)
    ├── test_cube_5anchor_sniffer.cpp         # Step 2 新建 (野生/畸形 .cube 与分类准确率单测)
    ├── test_mobius_subgrid_pinning.cpp       # Step 2 新建 (标准表与亚网格拐点连续性单测)
    ├── test_scene_referred_idt_folding.cpp   # Step 5 新建 (全链路 ΔE_00 < 1.0 达芬奇基准比对单测)
    ├── test_baker_perf.cpp                   # Step 5 新建 (< 1.2ms 烘焙耗时与零内存分配压测)
    └── golden_assets/                        # 测试用跨品牌 .cube 样本与标准色卡/人像基准数据
```

**模块编译依赖拓扑**：  
`lut_types.h` $\rightarrow$ `tetrahedral_ref` $\rightarrow$ (`cube_parser` $\rightarrow$ `mobius_align`) & (`cst_transform` $\rightarrow$ `color_science`) $\rightarrow$ `lut_baker`

---

## 三、 分步开发执行详单（Step 1 $\sim$ Step 5）

---

### Step 1（Day 1）：跨平台工程脚手架、核心数据契约与 CPU 无分支四面体插值基座

#### 1. 新建/修改文件清单

- **新建** `entry/src/main/cpp/color/CMakeLists.txt`
- **新建** `entry/src/main/cpp/color/lut_types.h`
- **新建** `entry/src/main/cpp/color/tetrahedral_ref.h`
- **新建** `entry/src/main/cpp/color/tetrahedral_ref.cpp`
- **新建** `tests/native_color_unit/CMakeLists.txt`

#### 2. 开发目的

1. 打通 PC 本地（Clang / GCC / MSVC）C++17 独立构建与 `ASan/UBSan` 内存消毒链路，确保后续所有算法边写边测、毫秒级编译反馈；
2. 冻结 M1 对上层（M2 `RenderThread` / T3 `WorkerThread`）暴露的数据契约与 FP16 内存排布（`RGBA16F` 紧凑对齐 OpenGL ES `glTexSubImage3D`）；
3. 率先实现高精度 CPU 无分支四面体插值器——因为后续 Step 2 的 5 锚点非整数坐标采样、Step 4 的双 LUT 嵌套查表以及 Step 5 的达芬奇像素级比对全部依赖该基础算子。

#### 3. 核心算法与数据结构方案

- **跨平台 IEEE 754 FP32 $\rightarrow$ FP16 转换**：由于 PC 端（x86_64）不一定支持 ARM `__fp16` 原生类型，在 `lut_types.h` 中使用 `uint16_t` 存储半精度浮点，并提供纯位运算无依赖 `Float32ToFloat16(float v)`（在 `#ifdef __ARM_FP16_FORMAT_IEEE` 下自动编译为单指令硬件转换），妥善处理 Inf/NaN、下溢归零与偶数舍入（Round-to-Nearest-Even）。

- **核心类型契约（`lut_types.h`）**：
  
  ```cpp
  namespace lut_engine::color {
  
  struct alignas(16) Vec3f { float r, g, b, _pad = 0.0f; };
  
  enum class IdtBaseplateMode : uint8_t {
      kMaster10BitHlg = 0,   // 路径 A: 10-bit BT2020_HLG_LIMIT 归一化输入
      kArctic8Bit709  = 1    // 路径 B: 8-bit BT709_LIMIT 降级/极寒模式归一化输入
  };
  
  enum class OdtOutputMode : uint8_t {
      kSdrRec709Filmic = 0,  // V1.0 默认: 8-bit BT.709 胶片软肩脱色输出
      kHdrRec2020Hlg   = 1,  // V2.0 扩展: 10-bit BT.2020 HLG 直出
      kPureVLog10Bit   = 2   // V2.0 扩展: 仅步骤 1~3 纯净 V-Log 灰片输出
  };
  
  enum class LutRoleType : uint8_t {
      kAutoDetect      = 0,
      kTechnicalBaseLog = 1, // [Base: Log] 还原型 LUT
      kCreativeLook709  = 2  // [Look: Rec.709] 创意风格型 LUT
  };
  
  struct ColorCalibrationConfig {
      float gamma_calib       = 1.0f;  // M0 待回填: [0.95, 1.05]
      float kappa_scale       = 2.16f; // M0 待回填: HLG 场景线性中灰对齐缩放
      float inv_s_contrast    = 0.22f; // M0/M2 待回填: 8-bit 反 S 曲线压平强度
      float soft_knee_tk      = 0.78f; // 8-bit 软膝起点
      float soft_knee_max_lin = 4.0f;  // 8-bit 虚拟线性高光上限
  };
  
  struct ParsedCubeLut {
      uint32_t dimension = 0;                // N (如 17, 33, 65)
      std::string header_and_name_lower;     // 全小写文件名 + TITLE + 注释
      LutRoleType detected_role = LutRoleType::kCreativeLook709;
      float detected_mid_grey_pivot = 0.421f;// 两级探测得到的 x_pivot
      Vec3f domain_min{0.0f, 0.0f, 0.0f};
      Vec3f domain_max{1.0f, 1.0f, 1.0f};
      std::vector<Vec3f> grid;               // 长度 N^3, 按 R 最快变化或统一索引规约存储
  };
  
  struct DualLutRecipeParams {
      IdtBaseplateMode idt_mode = IdtBaseplateMode::kMaster10BitHlg;
      OdtOutputMode    odt_mode = OdtOutputMode::kSdrRec709Filmic;
      ColorCalibrationConfig calib{};
      const ParsedCubeLut* base_lut = nullptr;
      float base_opacity = 1.0f;             // alpha_1 in [0, 1]
      const ParsedCubeLut* look_lut = nullptr;
      float look_opacity = 1.0f;             // alpha_2 in [0, 1]
      float wb_ab_offset = 0.0f;             // 琥珀-蓝偏移 [-1, 1]
      float wb_gm_offset = 0.0f;             // 绿-品红偏移 [-1, 1]
      float ambient_cct_kelvin = 5500.0f;    // 红枫/AWB 环境色温 (开录锁死)
      float skin_protect_strength = 0.75f;   // beta_protect in [0, 1]
      float hk_density_strength   = 0.25f;   // k_density 减色密度强度
      float highlight_knee_t      = 0.82f;   // T_knee 软肩起点 (录中锁死)
      float highlight_desat_eta   = 0.65f;   // eta_desat 归白脱色强度
  };
  
  // 33x33x33 RGBA16F 紧凑缓冲 (35937 * 4 * 2 = 287,496 Bytes ≈ 281 KB)
  struct alignas(64) BakedLut33 {
      static constexpr uint32_t kDim = 33;
      static constexpr uint32_t kTotalNodes = kDim * kDim * kDim;
      uint16_t rgba16f[kTotalNodes * 4];
  };
  
  } // namespace lut_engine::color
  ```

- **CPU 无分支四面体插值算法（与 Pass 1 GLSL 严格同构）**：  
  对于任意维度为 $N$ 的 3D LUT（注意 `.cube` 标准中 **Red 轴变化最快**：线性下标 $\text{idx}(i_r, i_g, i_b) = (i_b \cdot N + i_g) \cdot N + i_r$，与 OpenGL 3D Texture 内存布局完全一致！），给定输入 $\boldsymbol{c} \in [0, 1]^3$：
  
  1. 计算连续晶格坐标 $\boldsymbol{p} = \text{clamp}(\boldsymbol{c}, 0, 1) \cdot (N - 1)$，整数基点 $\boldsymbol{i}_0 = ⌊ \boldsymbol{p} ⌋$，小数余量 $\boldsymbol{f} = \boldsymbol{p} - \boldsymbol{i}_0 = (f_r, f_g, f_b)$，上界基点 $\boldsymbol{i}_1 = \min(\boldsymbol{i}_0 + 1, N - 1)$。
  2. 利用比较指示量 $g_{rg} = (f_r \ge f_g),\ g_{gb} = (f_g \ge f_b),\ g_{br} = (f_b \ge f_r)$（注意：为防止 $f_r = f_g = f_b$ 中性灰对角线出现三个 `1` 导致顶点越界，CPU 端采用严格不重叠 6 分支或排序置换网络求得排序权重 $f_{\max} \ge f_{\text{mid}} \ge f_{\min}$ 及其对应的两个中间顶点偏移 $\boldsymbol{v}_1, \boldsymbol{v}_2$）：  
     $\boldsymbol{c}_{\text{out}} = (1 - f_{\max})\boldsymbol{c}_{000} + (f_{\max} - f_{\text{mid}})\boldsymbol{c}_{\boldsymbol{v}_1} + (f_{\text{mid}} - f_{\min})\boldsymbol{c}_{\boldsymbol{v}_2} + f_{\min}\boldsymbol{c}_{111}$

#### 4. 参考依据

- 《技术架构书 v5.1》专题一第 1 节“真·GPU 无分支四面体插值（$33^3$ FP16 常驻 L2）”及专题二 Pass 1 `sampleLutTetrahedral` 实现；
- 《工程目录与职责说明文档 v5.1》第三章 `cpp/color/` 目录定义。

#### 5. 输出产物

- 静态库目标 `lut_color_engine`（`liblut_color_engine.a`）；
- `SampleLutTetrahedral(const ParsedCubeLut& lut, Vec3f rgb)` 与 `SampleBakedLut33Tetrahedral(const BakedLut33& baked, Vec3f rgb)` 两个核心函数。

#### 6. 单步验收标准

- PC 端 Debug（开启 `-fsanitize=address,undefined`）与 Release（`-O3`）双模式编译 0 警告通过；
- 构造一张单位恒等（Identity）$33^3$ LUT，随机采样 $100,000$ 个 RGB 坐标（含全套中性灰对角线 $R=G=B$ 坐标），插值输出与原输入最大绝对误差 $< 10^{-6}$（FP32）及 $< 5 \times 10^{-4}$（FP16）。

---

### Step 2（Day 2）：完备 `.cube` 解析器、5 锚点色彩特征嗅探与两级亚网格 Möbius 中灰对齐

#### 1. 新建/修改文件清单

- **新建** `entry/src/main/cpp/color/cube_parser.h` / `cube_parser.cpp`
- **新建** `entry/src/main/cpp/color/mobius_align.h` / `mobius_align.cpp`
- **新建** `tests/native_color_unit/test_cube_5anchor_sniffer.cpp`
- **新建** `tests/native_color_unit/test_mobius_subgrid_pinning.cpp`

#### 2. 开发目的

1. 安全吞吐全网任意来源 `.cube` 文件（兼容 Windows `\r\n`、头部乱序关键字、1D/3D LUT 标识、非标准 `DOMAIN_MIN/MAX`，并对残损文件实现零崩溃防御）；
2. 彻底解决传统单一黑位阈值把“胶片抬黑褪色 Rec.709 LUT”误判为“Log 还原 LUT”导致的画面严重泛白/过曝事故；
3. 彻底消除跨品牌社区 Log LUT（Sony S-Log3 / Fuji F-Log2 / Arri LogC3 / Apple Log 等）套用在 V-Log 管线上产生的 $0.5 \sim 0.8\text{\ EV}$ 中间调曝光漂移，以及整数网格搜索导致的 $0.03125$ 阶梯跳变。

#### 3. 核心算法方案

- **`.cube` 健壮解析器（`cube_parser.cpp`）**：
  
  - 逐行流式解析（禁用异常抛出，返回 `CubeParseStatus` 错误码）；忽略 `#` 注释行，但将前 30 行注释、`TITLE "..."` 内容以及传入的文件名统一转换为 ASCII 小写拼接进 `header_and_name_lower`；
  - 解析 `LUT_3D_SIZE N`（合法范围限定为 $N \in [2, 129]$，防范恶意超大尺寸引发 OOM 攻击；若检测到 `LUT_1D_SIZE` 则可自动升维采样为 $33^3$ 或明确返回不支持状态）；
  - 使用 `strtof` 快速解析 $N^3$ 行三元组，若出现 `NaN/Inf` 或行数不足 $N^3$，立即安全截断返回错误码，绝不越界写内存。

- **5 锚点色彩特征联合嗅探分类器（`ClassifyLutRole5Anchor`）**：  
  利用 Step 1 的四面体插值在归一化坐标上采样 5 组特征量（亮度统一按 Rec.709 系数 $Y = 0.2126 R + 0.7152 G + 0.0722 B$ 计算）：
  
  1. 黑位原点亮度：$Y_0 = Y(\text{LUT}(0, 0, 0))$；
  
  2. V-Log 与 Rec.709 中灰输出点：$\boldsymbol{p}_{\text{vlog}} = \text{LUT}(0.421, 0.421, 0.421)$，$\boldsymbol{p}_{709} = \text{LUT}(0.409, 0.409, 0.409)$；
  
  3. 中间调对比度增益斜率：  
     $G_{\text{mid}} = \frac{Y(\text{LUT}(0.55, 0.55, 0.55)) - Y(\text{LUT}(0.30, 0.30, 0.30))}{0.25}$
  
  4. 高光肩部滚降压缩比：  
     $G_{\text{hi}} = \frac{Y(\text{LUT}(0.95, 0.95, 0.95)) - Y(\text{LUT}(0.75, 0.75, 0.75))}{0.20}$
  
  5. 50% 饱和度色度扩张率 $R_{\text{chroma}}$：取中灰附近偏红/偏绿测试点（如 $\boldsymbol{q}_{\text{in}} = (0.55, 0.35, 0.35)$）经 LUT 前后的色度比值（距中性灰轴的欧氏距离之比 $\frac{\Vert \text{LUT}(\boldsymbol{q}_{\text{in}}) - Y_{\text{out}}\Vert}{\Vert \boldsymbol{q}_{\text{in}} - Y_{\text{in}}\Vert}$，对 R/G/B 三个方向取均值）。
  - **分类判决准则**：
    - 若 `header_and_name_lower` 明确命中 10 大官方 Log 输入关键词（且不含 `"709 to "` 逆向标识），或**同时满足** $G_{\text{mid}} > 1.45$、$G_{\text{hi}} < 0.65$ 且 $R_{\text{chroma}} > 1.25$ $\Rightarrow$ 判定为 `LutRoleType::kTechnicalBaseLog`；
    - 否则（包括 $Y_0 > 0.03$ 但 $G_{\text{mid}} \approx 1.0,\ R_{\text{chroma}} \approx 1.0$ 的胶片褪色 LUT）$\Rightarrow$ 判定为 `LutRoleType::kCreativeLook709`。

- **两级精密中灰拐点探测与 Möbius 映射（`mobius_align.cpp`）**：
  
  1. **Level 1（10 大官方 Log 标准表优先匹配）**：按子串长度从长到短优先扫描（注意顺序：`slog3` 必须在 `slog` 前，`flog2` 必须在 `flog` 前，`logc4`/`logc3` 必须在 `logc` 前！）：
     - `v-log` / `vlog` $\rightarrow 0.421$
     - `s-log3` / `slog3` $\rightarrow 0.410$；`s-log2` / `slog2` $\rightarrow 0.320$
     - `f-log2` / `flog2` $\rightarrow 0.390$；`f-log` / `flog` $\rightarrow 0.459$
     - `logc4` $\rightarrow 0.278$；`logc3` / `logc` $\rightarrow 0.391$
     - `apple log` / `apple_log` / `applelog` $\rightarrow 0.480$
     - `d-log` / `dlog` $\rightarrow 0.398$
     - `n-log` / `nlog` $\rightarrow 0.352$
  2. **Level 2（无标识野生 Log LUT 亚网格回退）**：在中性灰对角线区间 $i \in [\max(2, ⌊ 0.28(N-1) ⌋),\ \min(N-3, ⌈ 0.56(N-1) ⌉)]$ 上计算 **5 点中心差分平滑导数**：  
     $s_i = \frac{-Y_{i+2} + 8 Y_{i+1} - 8 Y_{i-1} + Y_{i-2}}{12}$  
     求得离散最大斜率点 $i^*$ 后，取 $(s_{i^*-1}, s_{i^*}, s_{i^*+1})$ 做**三点抛物线顶点亚网格插值**：  
     $\delta = \text{clamp}\left(\frac{0.5 \cdot (s_{i^*-1} - s_{i^*+1})}{s_{i^*-1} - 2 s_{i^*} + s_{i^*+1}},\ -0.5,\ 0.5\right), \ \ x_{\text{pivot}} = \text{clamp}\left(\frac{i^* + \delta}{N - 1},\ 0.30,\ 0.52\right)$
  3. **一维 Möbius 有理自动对齐**：将标准 V-Log 信号（中灰 $x_{\text{std}} = 0.4210$）保端点（$0\to 0, 1\to 1$）单调映射至目标 LUT 中灰拐点 $x_{\text{pivot}}$：  
     $f_{\text{Möbius}}(x) = \frac{a \cdot x}{1.0 + (a - 1.0) \cdot x}, \ \ a = \frac{x_{\text{pivot}} \cdot (1.0 - 0.4210)}{0.4210 \cdot (1.0 - x_{\text{pivot}})}$

#### 4. 参考依据

- 《技术架构书 v5.1》专题一第 2 节“步骤 3（IDT 末段）：关键词优先 + 5 锚点特征嗅探、官方 V-Log 编码与亚网格 Möbius 中灰拐点对齐”及配套 C++ 参考代码。

#### 5. 输出产物

- `ParseCubeFromBuffer(...)` / `ParseCubeFromFile(...)`；
- `DetectLogLutMidGreyPivot(...)` 与 `MapVLogToTargetLogPivot(float x_vlog, float x_pivot)`；
- 两个独立单测可执行文件：`test_cube_5anchor_sniffer`、`test_mobius_subgrid_pinning`。

#### 6. 单步验收标准

- 构造或导入 20+ 款测试 `.cube`（涵盖 10 大品牌标准还原 LUT、抬黑褪色胶片 Rec.709 LUT、对比度微调 709 LUT），分类准确率 **100%**；
- 输入 6 种恶意畸形 `.cube`（空文件、超大 `LUT_3D_SIZE 9999`、半截断行、`NaN` 污染、乱码字符），在 `ASan/UBSan` 下 **0 崩溃、0 内存泄漏**；
- 10 大官方品牌名命中率 **100%**；对人为抹除文件名的合成 S-Log3 / F-Log2 / Apple Log 还原曲线，三点抛物线求得的 $x_{\text{pivot}}$ 与真实拐点绝对误差 **$< 0.003$**，且对拐点做连续平移扫描时输出连续光滑、无 $0.03125$ 阶梯跳变。

---

### Step 3（Day 3）：纯净场景线性化 IDT（双底片路径）、V-Log 桥接与 OKLab 空间基元

#### 1. 新建/修改文件清单

- **新建** `entry/src/main/cpp/color/cst_transform.h` / `cst_transform.cpp`

#### 2. 开发目的

1. 实现 V1.0 核心差异化底座——**纯净 Scene-Referred 10-bit HLG 逆变换（路径 A）**，严防叠加显示端 OOTF 导致暗部死黑；
2. 实现面向 Tier B 机型与“极寒 8-bit 长录”模式的 **8-bit 反 S 曲线 + 二阶连续有理软膝高光脱色降级（路径 B）**；
3. 提供精确到小数点后 6 位的色域转换矩阵（BT.2020 / V-Gamut / BT.709）、松下官方 V-Log 正逆变换以及 OKLab / OKLCh 感知均匀空间正逆变换。

#### 3. 核心算法方案

- **IDT 路径 A（`IdtBaseplateMode::kMaster10BitHlg`）**：
  1. 对归一化输入 $\boldsymbol{E}' \in [0, 1]^3$ 逐通道执行 ITU-R BT.2100 标准分段逆 OETF（常数 $a = 0.17883277,\ b = 0.28466892,\ c = 0.55991073$）：  
     $E = \text{OETF}_{\text{HLG}}^{-1}(E') = \begin{cases} \frac{(E')^2}{3}, & 0 \le E' \le 0.5 \\[1.2ex] \frac{\exp\left((E' - c)/a\right) + b}{12}, & 0.5 < E' \le 1.0 \end{cases}$  
     **【最高数学红线】**：**严禁乘以显示端正向 OOTF $Y_S^{\gamma_{\text{sys}}-1}$（$\gamma_{\text{sys}} \approx 1.2$）**！
  2. 若 M0 回填系数 $\gamma_{\text{calib}} \ne 1.0$，仅做极轻量幂微调 $E \leftarrow E^{\gamma_{\text{calib}}}$（默认 $\gamma_{\text{calib}} = 1.0$ 时跳过 `powf` 节省算力），随后乘以线性曝光基准缩放 $\kappa_{\text{scale}}$（默认 $2.16$）。
  3. 左乘标准 D65 线性色域转换矩阵转换至工作线性空间（当存在 Base Log LUT 时转换至 **Panasonic V-Gamut**；若无 Base LUT 仅跑 709 管线则转换至 **Linear BT.709**）：
     - $\boldsymbol{M}_{\text{BT2020}\to \text{VGamut}}$（由标准 BT.2020 D65 与 Panasonic V-Gamut 原色推导）：  
       $\boldsymbol{M}_{\text{2020}\to \text{VGamut}} = \begin{pmatrix} 0.895154 & 0.088660 & 0.016186 \\ 0.040888 & 0.916368 & 0.042744 \\ -0.015298 & 0.040262 & 0.975036 \end{pmatrix}$
     - $\boldsymbol{M}_{\text{BT2020}\to \text{BT709}}$：  
       $\boldsymbol{M}_{\text{2020}\to \text{709}} = \begin{pmatrix} 1.660491 & -0.587641 & -0.072850 \\ -0.124550 & 1.132900 & -0.008349 \\ -0.018151 & -0.100579 & 1.118730 \end{pmatrix}$
- **IDT 路径 B（`IdtBaseplateMode::kArctic8Bit709` 降级沙盒）**：
  1. **BT.1886 幂解码**：对归一化 8-bit Rec.709 输入 $\boldsymbol{c}'_{709} \in [0, 1]^3$ 解码 $c_{\text{disp}} = (c'_{709})^{2.4}$；
  2. **参数化反 S 曲线中和（Inverse Sigmoid Neutralization）**：以中灰锚点 $m = 0.18$ 为不动点，利用 `inv_s_contrast`（记为 $\beta_s \in [0, 0.4]$）将 ISP 过度拉开的中间调反差适度压平：$c_{\text{flat}} = m \cdot (c_{\text{disp}} / m)^{1.0 - \beta_s}$；
  3. **带高光色度脱色保护的二阶连续有理软膝（Rational Soft-Knee）**：计算亮度 $Y = \text{Luma}_{709}(\boldsymbol{c}_{\text{flat}})$。当 $Y > T_k$（默认 $0.78$）时，首先按饱和度偏离度计算中性度权重（防止单通道硬削顶产生的品红/青色伪影被拉伸放大），对色度分量向 $Y$ 脱色收敛，同时通过有理软膝函数将亮度平滑延展至 `[1.0, soft_knee_max_lin]`（默认 $4.0$），最后若后续需要喂给 V-Log Base LUT，则左乘 $\boldsymbol{M}_{\text{BT709}\to \text{VGamut}}$：  
     $\boldsymbol{M}_{\text{709}\to \text{VGamut}} = \begin{pmatrix} 0.560136 & 0.351185 & 0.088679 \\ 0.070428 & 0.858447 & 0.071125 \\ 0.008318 & 0.098862 & 0.892820 \end{pmatrix}$
- **官方 Panasonic V-Log 正逆变换**：
  - 常数：$x_{\text{cut}} = 0.01$，$y_{\text{cut}} = 0.181$，$b = 0.00873$，$c = 0.241514$，$d = 0.598206$。
  - 正向编码：  
    $V_{\text{Log}}(x) = \begin{cases} 5.6 \cdot x + 0.125, & x < 0.01 \\[1.0ex] c \cdot \log_{10}(x + b) + d, & x \ge 0.01 \end{cases}$
- **Linear Rec.709 $\leftrightarrow$ OKLab / OKLCh 标准变换（注意输入色域契约）**：
  - **关键工程细节**：Björn Ottosson 的标准 OKLab 矩阵定义在 **Linear sRGB / Rec.709（D65）** 空间上！Base LUT 输出的信号通常是经过 Gamma 编码的 Rec.709（约 $\gamma = 2.2 / \text{BT.709\ OETF}$），因此在送入 OKLab 前必须先解码为 **Linear Rec.709**（并对越界负值做 `max(0.0f, v)` 钳制以防立方根 `NaN`）：  
    $\begin{pmatrix} l \\ m \\ s \end{pmatrix} = \begin{pmatrix} 0.4122214708 & 0.5363325363 & 0.0514459929 \\ 0.2119034982 & 0.6806995451 & 0.1073969566 \\ 0.0883024619 & 0.2817188376 & 0.6299787005 \end{pmatrix} \boldsymbol{c}_{\text{lin709}}$  
    $\begin{pmatrix} L \\ a \\ b \end{pmatrix} = \begin{pmatrix} 0.2104542553 & 0.7936177850 & -0.0040720468 \\ 1.9779984951 & -2.4285922050 & 0.4505937099 \\ 0.0259040371 & 0.7827717662 & -0.8086757660 \end{pmatrix} \begin{pmatrix} \sqrt[3]{l} \\ \sqrt[3]{m} \\ \sqrt[3]{s} \end{pmatrix}$
  - 极坐标转换：$C = \sqrt{a^2 + b^2}$，$h = \text{atan2}(b, a) \in (-\pi, \pi]$。

#### 4. 参考依据

- 《技术架构书 v5.1》专题一第 2 节“步骤 1（IDT 前段）：纯净场景线性化”、“步骤 3：官方 Panasonic V-Log 精确数学桥接”、“步骤 4：OKLab/OKLCh 感知均匀混合”；
- ITU-R BT.2100-2 标准文档、Panasonic V-Log/V-Gamut Technical Whitepaper。

#### 5. 输出产物

- `HlgInverseOetf(...)`、`ApplyIdtPathA_10BitHlg(...)`、`ApplyIdtPathB_8BitFallback(...)`；
- `LinearToVLog(...)` / `VLogToLinear(...)`；
- `Rec709Oetf(...)` / `Rec709InverseOetf(...)`、`Linear709ToOklab(...)` / `OklabToLinear709(...)`。

#### 6. 单步验收标准

- 正逆可逆性单测：`VLogToLinear(LinearToVLog(x))` 与 `OklabToLinear709(Linear709ToOklab(rgb))` 在 $[0, 4.0]$ 范围内往返误差 **$< 10^{-5}$**；
- 中灰锚点核验：`LinearToVLog(0.18f)` 输出精确等于 `$0.4210f \pm 0.0005f$`；
- 纯净 HLG 单调性核验：在 $E' = 0.5$ 分段拼接点处左右极限与一阶导数光滑无跳变，暗部 $E' \in [0, 0.2]$ 未被错误附加 $\gamma = 1.2$ 压暗。

---

### Step 4（Day 4）：LMT 电影色彩科学四件套与可插拔 ODT 模块

#### 1. 新建/修改文件清单

- **新建** `entry/src/main/cpp/color/color_science.h` / `color_science.cpp`

#### 2. 开发目的

1. 实现物理光度学级松下 2D 白平衡偏置（CIE CAT16），避免简单 RGB 增益导致的暗部偏色与高光单通道削顶；
2. 落地华为红枫原色传感器赋能的 **双照度暗部暖偏解耦**（消灭 3000K 暖光“橘子红脸”）与 **夹心式自然肤色保护**（保住创意光影反差，杜绝“剪纸假脸”）；
3. 实现 **H-K 减色法胶片染料密度** 与 **可插拔三模式 ODT**（提前为 V2.0 HDR 直出与纯净 V-Log 双通道监看预留零改动接口）。

#### 3. 核心算法方案

- **1. CIE CAT16 锥体空间 2D 白平衡矩阵预合成（`PrecomputeCat16WbMatrix`）**：
  - **性能优化关键点**：不要在 $35,937$ 次晶格循环内重复计算矩阵求逆！对于同一次烘焙，`wb_ab_offset`（$\Delta_{\text{AB}} \in [-1, 1]$）与 `wb_gm_offset`（$\Delta_{\text{GM}} \in [-1, 1]$）是全局常量，可直接在烘焙循环外预合成为唯一一个 $3 \times 3$ 线性矩阵 $\boldsymbol{M}_{\text{WB}}$：
  - 以标准 D65 白点在 CIE 1960 UCS 下的坐标 $(u_{65} = 0.19783, v_{65} = 0.46832)$ 为中心，将 $\Delta_{\text{AB}}, \Delta_{\text{GM}}$ 映射为微色品偏移（典型满量程步长 $\Delta u_{\max} \approx 0.035, \Delta v_{\max} \approx 0.035$，琥珀正向增 $u, v$，品红正向减 $v$），反算目标白点三刺激值 $\boldsymbol{XYZ}_{\text{target}}$（固定 $Y=1$）。
  - 通过标准 $\boldsymbol{M}_{\text{CAT16}}$ 计算锥体比例 $d_L = L_{\text{tgt}}/L_{\text{D65}},\ d_M = M_{\text{tgt}}/M_{\text{D65}},\ d_S = S_{\text{tgt}}/S_{\text{D65}}$（并做亮度归一化防止整体曝光跳变）：  
    $\boldsymbol{M}_{\text{CAT16}} = \begin{pmatrix} 0.401288 & 0.650173 & -0.051461 \\ -0.250268 & 1.204414 & 0.045854 \\ -0.002079 & 0.048952 & 0.953127 \end{pmatrix}$  
    $\boldsymbol{M}_{\text{WB}} = \left(\boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}}\right)^{-1} \cdot \text{diag}(d_L, d_M, d_S) \cdot \left(\boldsymbol{M}_{\text{CAT16}} \cdot \boldsymbol{M}_{\text{RGB}\to \text{XYZ}}\right)$
- **2. Base LUT 与 Look LUT 的 OKLab 感知均匀混合**：
  - 若挂载了 `base_lut`：查表输出经 Rec.709 逆 OETF 转至 Linear 709，与未套 LUT 的基准 Linear 709 原色同时转入 OKLab，按 $\alpha_1$ 线性插值 $(L, a, b)$ 得到基准还原态 $\boldsymbol{lab}_{\text{base}} = (L_b, a_b, b_b)$（无 `base_lut` 时直接将步骤 2 的场景线性光经轻软肩映射转入 OKLab 作为 $\boldsymbol{lab}_{\text{base}}$）。
  - 若挂载了 `look_lut`：将 $\boldsymbol{lab}_{\text{base}}$ 编码为 Rec.709 喂入 `look_lut` 四面体查表，解码后转回 OKLab 并按 $\alpha_2$ 插值得到 $\boldsymbol{lab}_{\text{look}} = (L_{\text{look}}, a_{\text{look}}, b_{\text{look}})$。
- **3. 红枫原色 CCT 双照度自适应暗部暖偏解耦（`ApplyDualIlluminantWarmDamp`）**：
  - 计算创意偏移量 $\Delta a = a_{\text{look}} - a_b$，$\Delta b = b_{\text{look}} - b_b$。
  - 当环境色温 $\text{CCT} < 4200\text{\ K}$ 且 $\Delta a > 0,\ \Delta b > 0$（即室内暖光叠加创意暖调）时：  
    $t_{\text{cct}} = \text{smoothstep}(4200.0,\ 2700.0,\ \text{CCT}), \ \ \lambda_{\text{warm\_damp}} = 1.0 - 0.55 \cdot t_{\text{cct}} \cdot (1.0 - \text{clamp}(L_b, 0, 1))^2$  
    仅对正向暖分量施加阻尼：$a_{\text{look}} \leftarrow a_b + \lambda_{\text{warm\_damp}} \cdot \Delta a$，$b_{\text{look}} \leftarrow b_b + \lambda_{\text{warm\_damp}} \cdot \Delta b$。
- **4. 夹心式（Sandwich）马氏距离自然肤色保护（`ApplySandwichSkinProtection`）**：
  - 将 $\boldsymbol{lab}_{\text{base}}$ 与阻尼后的 $\boldsymbol{lab}_{\text{look}}$ 转为极坐标 $(L_b, C_b, h_b)$ 与 $(L_{\text{look}}, C_{\text{look}}, h_{\text{look}})$（角度单位统一转为度 $[0^\circ, 360^\circ)$）。
  - 健康东亚/全人种通用肤色中心锚点：$L_{\text{skin}} = 0.68,\ C_{\text{skin}} = 0.09,\ h_{\text{skin}} = 42.0^\circ$；椭球半轴宽容度：$\sigma_L = 0.28,\ \sigma_C = 0.075,\ \sigma_h = 28.0^\circ$。
  - 最小圆周角差 $\Delta h = \min(|h_b - h_{\text{skin}}|,\ 360^\circ - |h_b - h_{\text{skin}}|)$，归一化马氏距离平方：  
    $d_{\text{skin}}^2 = \left(\frac{L_b - L_{\text{skin}}}{\sigma_L}\right)^2 + \left(\frac{C_b - C_{\text{skin}}}{\sigma_C}\right)^2 + \left(\frac{\Delta h}{\sigma_h}\right)^2$
  - 当 $d_{\text{skin}}^2 < 1.0$ 时，四次多项式 $C^1$ 平滑保护权重 $w_{\text{skin}} = \beta_{\text{protect}} \cdot (1.0 - d_{\text{skin}}^2)^2$：
    - **明度 100% 保留创意光影**：$L_{\text{prot}} = L_{\text{look}}$；
    - **色度与色相平滑回退**：$C_{\text{prot}} = (1 - w_{\text{skin}}) C_{\text{look}} + w_{\text{skin}} C_b$，$h_{\text{prot}} = \text{ShortestAngleLerp}(h_{\text{look}}, h_b, w_{\text{skin}})$（注意当 $C_b < 10^{-4}$ 接近纯灰时直接插值直角坐标 $(a, b)$ 防止极角奇点抖动）。
- **5. Helmholtz-Kohlrausch 减色法染料密度（`ApplyHkSubtractiveDensity`）**：  
  $L_{\text{dense}} = L_{\text{prot}} \cdot \exp\left(-k_{\text{density}} \cdot C_{\text{prot}}^{1.6} \cdot w_{\text{hue}}(h_{\text{prot}})\right)$  
  其中色相权重 $w_{\text{hue}}(h) = 1.0 + 0.25 \cos(h - h_{\text{blue\_red}})$（对高饱和蓝天与正红赋予更醇厚的胶片吸光沉稳感，同时在肤色角 $42^\circ$ 附近适度收敛保护肤色通透度）。
- **6. 模块化可插拔 ODT（`ApplyPluggableOdt`）**：
  - **模式 1（V1.0 默认 `kSdrRec709Filmic`）**：对高光软肩区间 $[T_{\text{knee}}, 1.0]$（默认 $T_{\text{knee}} = 0.82$）施加二次 `smoothstep` 归白脱色：  
    $s_{\text{hi}} = \text{smoothstep}(T_{\text{knee}},\ 1.0,\ L_{\text{dense}}), \ \ C_{\text{final}} = C_{\text{prot}} \cdot \left(1.0 - \eta_{\text{desat}} \cdot s_{\text{hi}}^2\right)$  
    转回 Linear Rec.709（对超出色域边界的高饱和点执行恒定色相压缩防单通道硬截断），最后施加标准 BT.709 / sRGB OETF 编码输出 $[0, 1]^3$。
  - **模式 2（V2.0 `kHdrRec2020Hlg`）**：由 OKLab 转回线性空间后左乘 $\boldsymbol{M}_{\text{709}\to \text{2020}}$ 并施加正向 $\text{OETF}_{\text{HLG}}$。
  - **模式 3（V2.0 `kPureVLog10Bit`）**：在 `lut_baker` 中直接短路步骤 4~7，输出步骤 1~3 的纯净 V-Log / V-Gamut 信号。

#### 4. 参考依据

- 《技术架构书 v5.1》专题一第 2 节“步骤 2（LMS CAT16）”、“步骤 4（Base LUT OKLab 混合）”、“步骤 5（夹心式肤色保护与红枫 CCT 解耦）”、“步骤 6（H-K 减色法染料密度）”、“步骤 7（模块化可插拔 ODT）”。

#### 5. 输出产物

- `PrecomputeCat16WbMatrix(...)`、`BlendOklab(...)`、`ApplyDualIlluminantWarmDamp(...)`、`ApplySandwichSkinProtection(...)`、`ApplyHkSubtractiveDensity(...)`、`ApplyPluggableOdt(...)`。

#### 6. 单步验收标准

- 中性灰零偏色红线：当 `wb_ab = 0, wb_gm = 0` 且无创意色偏 LUT 时，任意灰度输入经步骤 2~7 后输出的 $R, G, B$ 三通道差值 **$< 10^{-5}$**；
- 暖光防橘子脸验证：输入 `CCT = 2800K` + 强暖调青橙 Look LUT，暗部至中暗部暖黄增量相比 `CCT = 5500K` 自动衰减 30% ∼ 50%，且高光不泛青；
- 夹心肤色连续性验证：在色相环 $0^\circ \to 360^\circ$ 扫描像素时，$w_{\text{skin}}$ 边界满足 $C^1$（值与一阶导数）连续，无折角硬边，且肤色区明度 $L_{\text{prot}} \equiv L_{\text{look}}$（见 `DR-008`；最终抗色带效果由 Step 5 $33^3$ 渐变斜坡与人像测试直接验证）。

---

### Step 5（Day 5）：7 步静态管线折叠烘焙器、极速 SIMD/预计算优化与全门禁验收

#### 1. 新建/修改文件清单

- **新建** `entry/src/main/cpp/color/lut_baker.h` / `lut_baker.cpp`
- **新建** `tests/native_color_unit/test_scene_referred_idt_folding.cpp`
- **新建** `tests/native_color_unit/test_baker_perf.cpp`

#### 2. 开发目的

1. 将 Step 1 $\sim$ Step 4 的全部数学算子按严格顺序静态折叠进唯一一张 $33 \times 33 \times 33$ `RGBA16F` 3D LUT（以及 V2.0 纯净 V-Log 模式下的双 LUT 输出）；
2. 优化内层循环算力，确保单核单线程全量烘焙耗时稳居 **$< 1.2\text{\ ms}$**（目标冲刺 $0.5 \sim 0.8\text{\ ms}$），从而支撑 M5 阶段用户快速滑动 120fps 拨盘与 2D 白平衡触控盘时后台 T3 线程实时重烘焙零掉帧；
3. 建立标准 CIEDE2000（$\Delta E_{00}$）像素级自动化校验门禁，彻底锁死 M1 交付质量。

#### 3. 核心算法与极速优化方案（`< 1.2ms` 实战秘籍）

- **7 步静态折叠主干流（`LutBaker33::Bake`）**：  
  遍历 $i_b \in [0, 32], i_g \in [0, 32], i_r \in [0, 32]$（共 $35,937$ 个晶格点）：
  1. 晶格归一化输入：$\boldsymbol{c}_{\text{in}} = (i_r / 32.0,\ i_g / 32.0,\ i_b / 32.0)$；
  2. **Step 1 + Step 2 合并执行**：若为路径 A，查 33 元一维预计算表 `hlg_inv_lut[33]` 直接获得 $\kappa_{\text{scale}} \cdot \text{OETF}_{\text{HLG}}^{-1}(i / 32.0)$（**直接消灭 $35,937 \times 3$ 次 `expf/powf` 调用！**），再乘外层预合并好的单矩阵 $\boldsymbol{M}_{\text{IDT\_WB}} = \boldsymbol{M}_{\text{WB}} \cdot \boldsymbol{M}_{\text{2020}\to \text{Target}}$；
  3. **Step 3**：若 `odt_mode == kPureVLog10Bit` 或存在 Log 型 `base_lut`，执行 `LinearToVLog` + `MapVLogToTargetLogPivot`（注：若 `odt_mode == kPureVLog10Bit` 且要求同步生成屏幕监看 LUT，可在此处直接分叉写出 `out_pure_vlog_lut` 并继续向下计算 `out_assist_lut`，一次遍历同时产出两张 LUT！）；
  4. **Step 4**：`base_lut` 四面体查表 + OKLab $\alpha_1$ 混合得到 $\boldsymbol{lab}_{\text{base}}$；
  5. **Step 5**：`look_lut` 四面体查表 + OKLab $\alpha_2$ 混合 + 红枫 `CCT` 暖偏阻尼 + 夹心式自然肤色保护；
  6. **Step 6**：H-K 减色法染料密度明度沉降；
  7. **Step 7**：可插拔 ODT 高光软肩归白脱色与目标编码，调用 `Float32ToFloat16` 写入 `out_lut.rgba16f[(idx * 4) + 0..3]`（Alpha 通道固定写入 FP16 `1.0` 即 `0x3C00`）。
- **确保 `< 1.2ms` 的四项微架构优化硬措施**：
  1. **1D 输入曲线查表化**：晶格输入坐标只有 $33$ 个离散值 $k/32.0\ (k=0\ldots 32)$！因此无论是路径 A 的 $\text{OETF}_{\text{HLG}}^{-1}$ 还是路径 B 的 `powf(x, 2.4)` + 反 S 曲线，在 `Bake()` 入口花 $0.001\text{\ ms}$ 预计算好长度仅为 `33` 的 float 数组，内层循环直接变为 0 开销数组下标读取；
  2. **矩阵外提合并**：在 `Bake()` 外层将色域转换矩阵与 CAT16 白平衡对角适应矩阵提前相乘合并为一个 $3 \times 3$ 矩阵，内层仅剩 9 次乘加；
  3. **快速立方根近似（Fast `cbrtf`）**：标准库 `std::cbrtf` 在部分平台上耗时较高，OKLab 正变换中的 $x^{1/3}$ 可采用 IEEE 754 指数位魔数初值 + 2 次 Halley/Newton 迭代（相对误差 $< 10^{-6}$，速度提升 $4 \sim 6$ 倍且支持编译器 SIMD 自动向量化）；
  4. **热循环零堆分配**：`Bake()` 函数签名直接接收调用方预分配好的 `BakedLut33& out_main_lut` 引用，内部 **0 次 `new / malloc / std::vector` 构造**。

#### 4. 参考依据

- 《技术架构书 v5.1》专题一第 2 节完整 7 步烘焙流程；
- 《开发路线图 v5.1》第二章“节点 M1 Exit Gate”及第四章“每日自检四大红线清单”。

#### 5. 输出产物

- `LutBaker33::Bake(const DualLutRecipeParams& params, BakedLut33& out_main_lut, BakedLut33* out_optional_assist_lut = nullptr)`；
- 像素级精度对比套件 `test_scene_referred_idt_folding`（内置标准 CIEDE2000 $\Delta E_{00}$ 公式计算器）与性能压测套件 `test_baker_perf`。

#### 6. 单步验收标准

- 连续循环烘焙 1,000 次统计 P50 / P99 耗时：单核平均耗时 **$< 1.2\text{\ ms}$**；
- 使用生成的 `BakedLut33` 经 `SampleBakedLut33Tetrahedral` 渲染标准 24 色卡合成测试图与高动态渐变斜坡图，与逐像素 FP64 双精度直算参考图（及达芬奇同节点导出基准图）对比：**平均 $\Delta E_{00} < 0.5$，最大 $\Delta E_{00} < 1.0$**。

---

## 四、 M1 结项硬性门禁核对单（Exit Gates Checklist）

在宣布 M1 完成并切入 M2（真机 GPU 管线集成）前，必须逐项勾选以下全部门禁，**任一项未达标严禁进入 M2**：

- [ ] **门禁 1（纯净依赖审计）**：执行头文件扫描确认 `entry/src/main/cpp/color/` 下所有 `.h/.cpp` 不包含 `<napi/...>`、`<EGL/...>`、`<GLES3/...>`、`<vulkan/...>` 或 `<hilog/...>`，在纯 PC 环境 100% 独立编译通过。
- [ ] **门禁 2（`test_cube_5anchor_sniffer` 全绿）**：20+ 款社区跨品牌 Log 还原 LUT 与抬黑褪色 Rec.709 创意 LUT 分类准确率 **100%**；全部畸形测试文件在 `ASan/UBSan` 下安全返回错误码、零内存违规。
- [ ] **门禁 3（`test_mobius_subgrid_pinning` 全绿）**：10 大相机品牌标准 Log 关键词查表命中率 **100%**；剥离文件名的野生 Log LUT 经 5 点平滑导数 + 三点抛物线插值后中灰拐点误差 **$< 0.003$**，连续曲线无阶梯跳变。
- [ ] **门禁 4（`test_scene_referred_idt_folding` 全绿）**：
  - 确认步骤 1 未误乘显示端正向 OOTF（$Y_S^{\gamma-1}$），暗部灰阶层次通透无压死；
  - 24 色卡与人像测试图对比基准输出：平均 **$\Delta E_{00} < 0.5$**，最大 **$\Delta E_{00} < 1.0$**；
  - 模拟 $3000\text{\ K}$ 室内暖光开启双照度解耦后，肤色健康无“橘子红脸”，夹心式肤色保护下明暗反差 100% 保留。
- [ ] **门禁 5（`test_baker_perf` 全绿）**：Release (`-O3`) 模式下，单次完整 7 步 $33^3$ FP16 折叠预烘焙耗时 **$< 1.2\text{\ ms}$**，且烘焙函数内部堆内存分配次数为 **0**。

---

## 五、 后续补做 M0 后的参数回填与 M2 衔接指引

当您按本指导书完成 M1 并在 PC 端全绿锁死单测后，后续推进顺序如下：

1. **补跑 M0（2 $\sim$ 3 天真机轻量摸底）**：
   - 在华为旗舰真机上跑通 `CapabilityProbe.ets` 与 10-bit HLG 最小上屏探针；
   - 肉眼观察窗外高光与室内暗部：若真机默认 HLG 还原自然，则 `ColorCalibrationConfig` 保持默认值不动；若发现特定机型 ISP 存在轻微反差偏移或曝光基准差异，记录实测最优 `gamma_calib` 与 `kappa_scale`，在 M2 初始化 `DualLutRecipeParams` 时传入即可。
2. **无缝接入 M2（`RenderThread` / `WorkerThread`）**：
   - 在鸿蒙 `entry/src/main/cpp/CMakeLists.txt` 中直接 `add_subdirectory(color)` 并链接 `lut_color_engine`；
   - T3 工作线程调用 `LutBaker33::Bake(...)` 将生成的 `BakedLut33::rgba16f` 写入 `LutDoubleBuffer` 后台槽，T2 渲染线程通过 `glTexSubImage3D(GL_TEXTURE_3D, 0, 0, 0, 0, 33, 33, 33, GL_RGBA, GL_HALF_FLOAT, ptr)` 零转换直接上传至 GPU L2 常驻纹理。