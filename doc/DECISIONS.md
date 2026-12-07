# Halation65 全局工程决策记录 (Global Decision Records)

> **用途**：记录影响全局的架构、算法与数据契约决策（ADR 风格）。每条决策独立编号、可追溯、不可静默推翻。
>
> **维护约定**：
> 1. 编号 `DR-xxx` 全局递增，不复用、不删除；推翻旧决策时追加新条目并在"关联"中双向交叉引用；
> 2. 每条必须完整记录：状态、日期、影响范围、问题背景、决策内容、**被否决的备选方案及否决理由**；
> 3. 状态机：`PROPOSED (提议)` → `ADOPTED (已采纳)` → `SUPERSEDED (被 DR-xxx 取代)`；
> 4. 与 `TRACKING_LIST.md` 的分工：TRACKING 记"做什么/进度"，本文件记"为什么这么做/为什么不做别的"。

---

## DR-001: 1D LUT 解析采用 Adobe .cube 官方规范布局（M 行 × 3 值）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-11-30 |
| **决策人** | 项目负责人（基于 Step 2 专家评审 R1 发现） |
| **影响范围** | `core/color/cube_parser.h/.cpp`（M1 Step 2）；后续 Step 5 烘焙器的 LUT 输入侧 |

### 1. 问题背景（Step 2 专家评审发现 R1）

初版 `cube_parser` 将 `LUT_1D_SIZE M` 的数据段按 **"3M 行 × 每行 1 个值"** 解析：先顺序填满 R 表，再 G 表，再 B 表。

该布局与 **Adobe .cube 官方规范不符**——规范定义 1D LUT 为 **M 行，每行 3 个值**，第 i 行同时是 R/G/B 三条变换曲线在第 i 个采样点 `(i/(M-1))` 上的输出值。

**实际后果**：达芬奇（DaVinci Resolve）、Adobe Photoshop/Lightroom 等行业工具导出的真实 1D `.cube` 均为规范布局，初版解析会因行数不满足 3M 而误判 `kErrTruncated` 直接拒绝——违背本项目"安全吞吐全网任意来源 `.cube` 文件"的核心目标（指导书 Step 2 开发目的第 1 条）。

**暴露路径的教训**：开发期合成测试语料恰好按初版的错误布局生成，三模式门禁全绿——**测试只能证明"实现与语料一致"，不能证明"实现与真实世界一致"**。该缺陷由人工专家评审对照行业规范发现，而非测试发现。

### 2. 决策内容

1. **数据结构**：1D 表采用单表 `std::vector<Vec3f>`（M × RGB），废弃三张独立通道表；
2. **解析语义**：数据段严格按规范读取 M 个三值行，第 i 行 = 三曲线第 i 采样点的 RGB 输出；行数不足 M 判 `kErrTruncated`，多余行宽容忽略；
3. **升维展开**：`Expand1dTo3dGrid` 将三条曲线按各自通道独立线性插值展开为 33³ 网格（红轴最快变化语义不变）；
4. **验收语料红线**：1D 测试语料必须按规范布局构造，且覆盖"三通道独立曲线解耦"用例（R=x / G=√x / B=x² 节点精确校验），禁止再出现与实现共谋的单值行语料。

### 3. 被否决的备选方案

| 备选方案 | 否决理由 |
| :--- | :--- |
| **维持自定义 3M×1 布局，要求用户外部转换** | 与"全网任意来源直吞"目标直接冲突；生态内不存在该布局的工具，等于放弃 1D LUT 互操作 |
| **返回明确不支持状态（指导书允许的宽限路径）** | 规范布局是行业事实标准，"不支持"意味着放弃达芬奇/Adobe 全系 1D 导出文件，兼容面大幅缩水，非最优解 |
| **双布局嗅探兼容（按行数/token 形状自动区分 M×3 与 3M×1）** | 技术上可行（M×3 行数=M、单值行 3M 个可形状区分），但仅为承接一个**无任何工具遵循的假想方言**而引入双路径维护负担与边界歧义，违背"规范即唯一事实"的简洁性原则 |

### 4. 后果与影响

- **行为变更**：旧自定义布局（3M×1）文件不再被接受。经评估，主流调色/摄影工具生态中不存在遵循该布局的导出源，影响可控；
- **互操作收益**：与 Adobe 规范及达芬奇生态对齐，任意规范 1D `.cube` 可直吞；
- **回归验证**：2026-11-30 三模式（Debug / Release-LTO / ASan）门禁全绿，ASan 零报告（详见 `TRACKING_LIST.md` 三.4）。

### 5. 关联

- `TRACKING_LIST.md` 三.4 专家评审修复记录（R1 条目）
- `tests/native_color_unit/test_cube_5anchor_sniffer.cpp` Gate 4（规范布局 1D 压测）
- 指导书 Step 2 开发目的第 1 条（安全吞吐任意来源 .cube）

---

## DR-002: V-Log 中灰锚点修正为官方白皮书数学值 0.4233（全域归一化码值定义）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-11-30（2026-12-01 修订根因与口径） |
| **决策人** | 项目负责人（基于 Step 3 开发期数学核验与 R2 评审复核） |
| **影响范围** | `mobius_align.h`（kVlogMidGreyStd + 关键词表 vlog 条目）、`cst_transform.h/.cpp`（V-Log 正逆变换）、全部测试期望值 |

### 1. 问题背景

指导书 v5.1 将 V-Log 18% 线性中灰锚点写为 **0.4210（42.1% IRE）**。复核证实：
1. **域混淆根因**：`0.4210` 实为**合法域（Legal Range）IRE 百分比**，即 `(433 - 64) / 876 = 42.12%`；而 NDK C++ 浮点管线中的 `.cube` 数据严格在全域归一化码值 `[0, 1]` 空间处理，对应的 **全域码值（Full-Range CV/1023）** 官方真值为 `433 / 1023 = 0.423265... ≈ 0.4233`。
2. 采用 Panasonic 官方白皮书常数公式计算：
   ```
   V-Log(0.18) = 0.241514 × log10(0.18 + 0.00873) + 0.598206 = 0.423307
   ```
   若继续沿用 `0.4210`，将引入固定的 **0.032 EV** 曝光偏置。

### 2. 决策内容

1. 全项目明确统一采用 **Full-Range CV/1023**（全域归一化码值）作为全系 Log 关键词表的唯一取值口径；
2. 纠正 V-Log 标称锚点为官方真值 `0.4233f`（`kVlogMidGreyStd = 0.4233f`）；
3. 关键词表 `kKnownLogPivotTable` 与所有测试断言同步对齐。

### 3. 关联

- `mobius_align.h` 常数定义
- `test_idt_scene_linearization.cpp` 与 `test_vlog_oklab_bridge.cpp` Gate 1
- `DR-004`、`DR-005`

---

## DR-003: 路径 B 软膝阈值按压平后域重归一（原版有理核已被 DR-005 升级替代）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `SUPERSEDED`（已由 **`DR-005`** 升级替代） |
| **日期** | 2026-11-30（2026-12-01 标记替代） |
| **决策人** | 项目负责人（基于 Step 3 开发期可达性分析与算法评审报告） |
| **影响范围** | `cst_transform.cpp` ApplyIdtPathB_8BitFallback 原版有理核实现 |

### 1. 问题背景与历史演进

指导书最初设定路径 B 为：先以反 S 曲线压平（`c_flat = m·(c/m)^(1−βs)`，βs 默认 0.22），再对 `Y > T_k`（默认 0.78）施加软膝延展。但压平后白位仅为 `Y_max = m^βs = 0.18^0.22 = 0.6857 < T_k = 0.78`，致使软膝分支在字面值下成为死分支。

DR-003 初版通过阈值重投影激活了软膝，但后续独立专家评审（见《M1-Step3-算法评审报告.md》）指出了该原版有理软膝核的深层缺陷：
1. **分母正性证明错误**：原版二次分母在 $s_0 > 1$ 的外推区间或极端参数下存在负根风险；
2. **末端斜率爆炸与折叠误差**：原版有理核在 33³ 网格下折叠平滑误差达 0.41 EV；
3. **色度不连续**：跨膝点处非中性彩色产生二阶甚至一阶色度跳跃。

### 2. 替代裁决

本项目已在 **`DR-005`** 中正式采纳“场景 18% 灰显示域锚点校准 + 对数域混合软膝核 + 3D C² 平滑色度窗”，本记录仅保留作为历史可达性演化凭证。

---

## DR-004: 10 大官方 Log 中灰锚点对齐白皮书真值 + 视频博客语义防误判 + DaVinci 方言兼容

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-01 |
| **决策人** | 项目负责人（基于 Step 2 专家评审 R2 闭环） |
| **影响范围** | `mobius_align.h/.cpp`（关键字特征分类与提取）、`cube_parser.cpp`（域解析）、Step 2 全部测试用例期望值 |

### 1. 问题背景（Step 2 专家评审发现 R2）

1. **锚点口径偏差**：对 10 个官方 Log 再次进行了白皮书级严格复核，修正了合法域与全域混用问题（如 Sony S-Log2 官方 18% 灰 CV=347.34，全域归一化真值为 `0.3395f` 而非 IRE 0.320f；DJI D-Log 公式全域真值为 `0.3988f`）；
2. **"vlog" 单词的创意视频博客误判**：随着 `kKnownLogPivotTable` 的引入，纯单词 `"vlog"` 频繁出现在创意生活类滤镜（Video Blog）文件名中（如 `"daily_vlog_warm.cube"`），导致被误判为松下 V-Log 技术还原曲线；
3. **逆向 LUT 拦截过于僵硬**：只拦截了带空格的 `"709 to "`，无法拦截 `"709_to_slog3"`、`"bt709toLogC"` 等常见变体；
4. **DaVinci Resolve 方言**：部分达芬奇导出的 LUT 会使用 `LUT_3D_INPUT_RANGE min max` 来替代 Adobe 的 `DOMAIN_MIN/MAX`，导致误报语法错误。

### 2. 决策内容

1. **锚点公式级对齐**：全系 Log 统一采用白皮书数学公式在 `x = 0.18` 处的计算真值，并增加 G11 单元测试（公式计算值与表内常数误差必须 `< 1e-4`）；
2. **上下文防误判机制**：
   - 引入词边界限定 `ContainsBoundedKeyword`，防止 `vlogger` 左/右侧粘连误命中；
   - 对无连字符的歧义词 `"vlog"`（`ambiguous_vlog_token=true`），强制要求必须具备松下硬件/技术转换上下文（如包含 `"panasonic"`、`"lumix"`、`"to 709"` 等，且不含 `"vlogger"`、`"daily"` 等生活词汇）才可直接短路；否则回退亚网格抛物线（物理曲线探测）；
3. **逆向变体扩展**：增强 `HasReverse709ToLogMarker`，覆盖无空格、下划线、连字符变体，并同时确认 `to` 之后确有 `log` 字眼；
4. **方言与复合支持**：新增 `ParseInputRangeLine` 支持 DaVinci 的 `LUT_3D_INPUT_RANGE` 语法；同文件混杂 1D Shaper 和 3D 尺寸声明时严格返回 `kErrUnsupportedShaper`。

### 3. 关联

`TRACKING_LIST.md` R2 评审记录、`mobius_align.cpp`、`cube_parser.cpp`。

---

## DR-005: Step 3 算法评审彻底重构（矩阵修正、BT.2408 漫反射白、对数混合膝核、OKLab 解析逆）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-01 |
| **决策人** | 首席色彩科学工程师（闭环《M1-Step3-算法评审报告.md》全部 P0~P3 问题） |
| **影响范围** | `lut_types.h`、`cst_transform.h/.cpp`、`test_idt_scene_linearization.cpp`、`test_vlog_oklab_bridge.cpp` |

### 1. 问题背景

《M1-Step3-算法评审报告.md》指出了 Step 3 初始实现的系统性问题：
1. **P0 严重色度错误**：V-Gamut 与 Rec.709 转换矩阵存在系数错误与转置；
2. **膝点色度不连续与 33³ 折叠误差**：原版有理核在 33³ 采样网格下折叠误差高达 0.41 EV，跨膝点产生伪色阶跃；
3. **曝光基准与 M0 锚点漂移**：路径 A 依赖固定 kappa=2.16 缺乏物理白位定义，gamma_calib 调节会导致 18% 中灰锚点漂移；路径 B 混淆了场景 18% 灰信号与显示线性 0.18；
4. **OKLab 负 LMS 钳制不可逆**：负 LMS 钳零破坏了越界色点的双射可逆性。

### 2. 核心架构与数学决策

1. **精确 D65 色域矩阵表（彻底清零 F1 / P0）**：
   - 在 `cst_transform.cpp` 中固化由 CIE 1931 2° 标准原色严谨双精度推导的矩阵表（涵盖 BT.2020、Rec.709、V-Gamut、XYZ D65 全部 16 种组合）；
   - 在测试中引入 G1 独立原色推导校验与松下白皮书 6 位印刷值比对（最大元素误差 `< 5e-8`）。
2. **路径 A：BT.2408 漫反射白基准 + 保锚点幂微调（彻底清零 F4 / F5）**：
   - 引入 `hlg_diffuse_white_signal = 0.75f`（BT.2408 漫反射 100% 白电平），自动导出 $\kappa \approx 3.7741$，实现 `E'=0.3783` 精确映射为 0.18，`E'=0.75` 映射为 1.0；保留 `kappa_override` 兼容旧约定；
   - 重构 `EvalIdtPathACurve1D` 中的 `gamma_calib` 调节公式为围绕 0.18 中灰锚点对称伸缩：当输入为 0.18 时，任意 gamma 输出恒为 0.18，零漂移。
3. **路径 B：对数域混合软膝核 + 3D C² 色度窗（彻底清零 F2 / F3 / F6 / F18）**：
   - 标定参数对齐 BT.709 OETF(0.18) 信号 `0.40900773f`，确保路径 A/B 场景曝光一致；
   - 采用五次 Hermite 窗函数 $w(v) = v^3(10 - 15v + 6v^2)$ 实现对数域渐进混合，将 33³ 网格折叠平滑误差从 0.41 EV 彻底压制到 `< 0.008 EV`（门禁要求 `< 0.10 EV`）；
   - 构造 3D C² 平滑脱色算子，确保任意饱和度与色相方向跨阈值一阶、二阶导数连续，中点偏差 `< 1.2e-7`。
4. **OKLab：有符号立方根与双精度解析逆（彻底清零 F8 / F10）**：
   - 废除负 LMS 钳零，严格使用 Ottosson 规范的 `std::cbrt` 保持奇函数单射可逆性；
   - 采用双精度解析逆矩阵点积，实现 `[-0.5, 4.0]^3` 全域 50,000 点往返误差 $L_1 < 2.2 \times 10^{-6}$（正面达成指导书原始 `< 1e-5` 严苛指标）。
5. **10 大官方相机 Log 官方白皮书精确曲线桥接（彻底清零 F12）**：
   - 增加 `KnownLogCurveId` 枚举与全系 10 款相机 Log 的白皮书闭式编解码实现；
   - 在已知官方 LUT 时走闭式桥接，跨 7 档动态范围理论误差 `< 0.001 EV`。

### 3. 验证与门禁达成

三模式（Debug、Release-LTO、ASan）构建全绿，0 Warning、0 Error，全量通过 G1 ~ G11 严苛门禁，ASan 零报告。

### 4. 关联

- `cst_transform.h/.cpp`、`mobius_align.h/.cpp`、`lut_types.h`
- `tests/native_color_unit/test_idt_scene_linearization.cpp`
- `tests/native_color_unit/test_vlog_oklab_bridge.cpp`
- `review/2026-11-30_M1-Step3-IDT-VLog-OKLab算法评审/M1-Step3-算法评审报告.md`

---

## DR-006: 独立红队复审清零收官（矩阵全互逆、无 libm 内联 cbrt、L1 软膝预计算、白皮书真值解耦）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-01 |
| **决策人** | 首席色彩科学工程师（闭环《M1-Step2-Step3-独立红队深度复审报告.md》全部 P1/P2/P3 问题） |
| **影响范围** | `cst_transform.h/.cpp`、`cube_parser.cpp`、`mobius_align.h/.cpp`、测试套件 G1/G3/G4/G11/PerfPreview |

### 1. 问题背景与红队复审发现

在 M1 Step 3 完成首轮重构后，独立红队通过树外对抗探针与性能微基准发现了若干隐性缺陷与性能瓶颈：
1. **矩阵逆向微小漂移**：`kMatVGamutTo2020` 由中间链推导，与 `kMat2020ToVGamut` 直接互乘存在微小非单位漂移；
2. **社区命名与词法边界陷阱**：`<Log>to<Target>`（如 `VLogtoV709.cube`）连写被词法右边界截断；下划线命名（如 `s_log3.cube`）未在表内穷举；
3. **软膝与立方根微性能瓶颈**：热循环内逐点调用 `std::cbrt`、`std::log` 与 `std::exp`，阻碍 Step 5 全网格 35,937 点达到 `< 1.2ms` 烘焙性能指标；
4. **单测共谋与测试独立性**：G11 门禁以生产函数自验表常数；G3/G4 物理门限未对原点附近离散量化阶跃进行分带说明。

### 2. 核心架构与工程决策

1. **数值精度闭环与全 16 对互逆门禁（关闭 P1-1）**：
   - 采用直接双精度伴随阵求逆得到精确 `kMatVGamutTo2020`，行和严格等于 1.0f，互逆误差 $< 5 \times 10^{-8}$；
   - G1 门禁建立全 16 对正反互逆与全 64 条三元传递链穷举测试（误差 $< 1.2 \times 10^{-7}$）。
2. **Sony S-Log3 锚点口径裁决（关闭 P2-2）**：
   - S-Log3 正式确立采用 Sony 官方白皮书公式标准值 `(420 + 0)/1023 = 0.4106`（说明：部分第三方速查表写为 414，系截断近似，达芬奇色彩科学与 Sony 官方 CTL 均严格采用 420）。
3. **零除法、零 libm 内联立方根与 L1 软膝查表加速（关闭 P1-5）**：
   - 引入 IEEE 754 魔数初值与牛顿迭代结合的内联 `FastSignedCbrt`，消灭外部库函数调用，提速约 10 倍；
   - 在 `PathBKneeContext` 中预计算 257 节点一维软膝查找表（仅 2KB，常驻 L1 Cache），将三维高光软膝延展由微秒级复杂超越函数压缩为 2 条 FMA 线性插值指令，全网格烘焙耗时大幅下降。
4. **物理分带门禁与全域白皮书独立硬编码对撞（关闭 P1-6 / P2-1）**：
   - G11 彻底断绝测试共谋，全系 10 大 Log 均以独立硬编码的厂商白皮书印刷数据做客观对撞（误差 $< 5 \times 10^{-4}$）；
   - G3/G4 全量程扫描补充原点幂律量化几何特性说明（暗部第一量化台阶码 17->18 天然等价于 2:1 曝光比，即 1.872 EV，属量化原点几何恒等式）。
5. **解析器安全性与边界健壮性全面加固（关闭 P1-2 / P1-3 / P1-4 / P2-3 / P2-4）**：
   - 文件名与后续头指纹追加强制空格分隔；
   - 增加缓冲上限保护与经典 Mac 纯 `\r` (CR-only) 行尾兼容；
   - 逆序或零跨度 Domain 严格以 `kErrBadToken` 拒绝；
   - `HasReverse709ToLogMarker` 采用动态长度匹配，杜绝硬编码越界。

### 3. 关联

- `cst_transform.cpp`、`cube_parser.cpp`、`mobius_align.cpp`
- `tests/native_color_unit/test_idt_scene_linearization.cpp`
- `tests/native_color_unit/test_vlog_oklab_bridge.cpp`
- `tests/native_color_unit/test_cube_5anchor_sniffer.cpp`
- `review/2026-12-01_M1-Step2-Step3-红队复审/M1-Step2-Step3-独立红队深度复审报告.md`

---

## DR-007: Step 4 红蓝对抗收敛（无三角 Sinc-SLERP 肤色保护、寄存器级 H-K 代数核、独立软肩基准）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-01 |
| **决策人** | 项目负责人（基于 Step 4 红蓝两轮对抗评审收敛定稿） |
| **影响范围** | `core/color/color_science.cpp`、`tests/native_color_unit/test_color_science_lmt_odt.cpp`；Step 5 加速与 M2 GPU 坐标契约 |

### 1. 问题背景（Step 4 红蓝对抗 Review 发现）

1. **夹心肤色保护拓扑断崖与三角函数开销**：初版在 `C_look = 1e-4` 处做直角坐标/极坐标硬切换（跨界跳变 `0.0456`），在 $|\Delta h| \to 180^\circ$ 存在极角符号翻转风险，且包含无效死分支 `cb < 1e-4f` 与 4 个 `libm` 三角函数（`atan2`/`cos`/`sin`）。
2. **H-K 密度热循环超越函数开销**：逐点调用 `std::pow(C, 1.6f)` 与 `std::exp(-x)` 推高 33³ 耗时。
3. **无 Base LUT 软肩混合语义与参数边界**：`ApplyGentleHighlightShoulder709` 需在极端高光段轻度向亮度轴收敛，同时避免将线性场景光起点 `0.75f` 错误耦合至 OKLab 感知域的 `highlight_knee_t (0.82f)`。

### 2. 决策内容

1. **无三角 Sinc-SLERP + 双平滑门控（`ApplySandwichSkinProtection`）**：
   - 椭球色相过滤采用单位向量点积 + 四阶余弦逆级数代替 `atan2`；
   - 基于 `(lab_look, lab_base)` 真实夹角 $\theta_{\text{blend}}$（由无分支 4 项 `FastAcos` 求得）执行三阶 `Sinc-SLERP`，在保持 `G5.1`（$\Delta h = 38^\circ$ 中心用例）$< 10^{-5}\text{ rad}$ 精度的同时消灭全部 `atan2`/`sin`/`cos`（另在 $|\Delta h| \le 130^\circ$ 全域最大色相误差 `< 0.03°` 约 `4.84e-4 rad`，见 `DR-008`）；
   - 引入平滑门控 $\tau = \text{smoothstep}(0.002, 0.015, C_{\text{look}}) \cdot \text{smoothstep}(-0.95, -0.65, \cos\theta_{\text{blend}})$ 在低色度与反相退化区平滑过渡至直角坐标混合，在 $|\Delta h| \le 130.5^\circ$ 保持 $\tau_{\text{ang}} \equiv 1.0$ 满血保色度。
2. **寄存器级 H-K 代数核（`ApplyHkSubtractiveDensity`）**：
   - 利用 $C^{1.6} = c_{\text{sq}} \cdot (c_{\text{sq}})^{-1/5}$，以 `0x4c2e9800 - (bits * 0xCCCCCCCDull >> 34)` 魔数初值 + 2 次三阶 Halley 迭代求五次方根倒数，配合 Padé `[3/3]` 逼近 $\exp(-x)$（$x \le 0.75$），误差 $1.29 \times 10^{-7}$、零查表、零 `libm` 调用。
3. **线性软肩独立性**：保持 `ApplyGentleHighlightShoulder709` 的线性起点 `0.75f` 与 OKLab `highlight_knee_t` 解耦，仅在 `peak > 0.75f` 压缩段施加随超额量平方渐进的 `0.16 * t_mild^2` 微弱向 $Y$ 收敛。
4. **后续节点明确约定**：
   - **Step 5（`lut_baker`）**：增加 `Rec709Oetf`（$x \ge 0.018$ 按 $\sqrt{x}$ 建 257 点 1KB 表）与 `Rec709InverseOetf`（$c > 0.081$ 建 513 点 2KB 表）L1 快表、配方代数短路与 Path A 增量矩阵 FMA；
   - **M2（GPU Shader）**：Pass 2 硬件三线性 `texture(u_AssistLut3D, c)` 必须应用 `c * (32.0 / 33.0) + (0.5 / 33.0)` 半体素坐标修正。

### 3. 关联

- `core/color/color_science.cpp`
- `tests/native_color_unit/test_color_science_lmt_odt.cpp`（`G5.4`、`G5.5`、`G6.7`）
- `TRACKING_LIST.md` 三.6

---

## DR-008: Step 4 红蓝两轮对抗收口（跨品牌相机色域契约、V2.0 HDR 边界约束与 C¹ 规格统一）

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-01 |
| **决策人** | 项目负责人（基于 Step 4 红蓝两轮对抗评审共识收敛定稿） |
| **影响范围** | `lut_types.h`、`mobius_align.h/.cpp`、`cube_parser.cpp`、`cst_transform.h/.cpp`、`color_science.h/.cpp`、测试套件、M1 指导书 |

### 1. 问题背景（Step 4 红蓝对抗 Review 共识）

1. **跨品牌 Base LUT 缺相机原色色域转换（F02 / M1 跨步骤契约遗漏）**：原 M1 架构仅将 V-Gamut 线性光经 1D `BridgeVLogToTargetLog` 编码为目标 Log，未转换至目标 LUT 预期的相机原色色域（如 `S-Gamut3.Cine`、`S-Gamut3`、`BT.2020`、`F-Gamut C`、`AWG3`、`AWG4`、`D-Gamut`），且对负线性光 toe 未按各厂商白皮书分别处理。
2. **V2.0 HDR Look 不透明度跨 0 跳变与 BT.2020 域外硬钳（F01 + O05）**：`EvaluateLmtAndOdtFromSceneLinear` 曾以 `has_valid_look` 控制 `lin709_ref` 软肩开关，导致 `kHdrRec2020Hlg` 下 `alpha = 0 -> 1e-8` 产生 `-1.944 EV` 高光跳变（`base_opacity = 0` 亦同源）；同时 HDR ODT 对超 BT.2020 色点执行逐通道硬钳位。
3. **肤色窗与软肩连续性口径不一致（F03）**：指导书第 348 行与 `color_science.cpp` 采用的 $(1-d^2)^2$ 肤色窗和有理软肩数学上为 **$C^1$**，但 `color_science.h:46` 与指导书第 373 行误写为 $C^2$，且 `G5.2` 未以步长归一化导数校验。
4. **文档注释与测试构建宏瑕疵（O01/O02/O06/O07 + ASan）**：`FastSincFromSq` 注释精度范围不准确；`GamutCompressConstantHue709` 需明确为线性 RGB 等亮度射线方向；低层 OKLab 算子需注明工程输入前置约束；`test_idt_scene_linearization.cpp` 需兼容 `RelWithDebInfo + ASan` 的插桩检测宏。

### 2. 核心架构与工程决策

1. **跨品牌相机色域三层契约与厂商负值 Toe（关闭 F02）**：
   - `lut_types.h` 新增 `CameraGamutId` 与 `GamutDetectSource`，明确区分 `kExplicitKeyword`、`kCurveDefaultAssumption`（仅作可覆写假设，避免将 `S-Log3 -> S-Gamut3.Cine` 伪装为确定识别）、`kUserOverride` 与 `kUnknownFallback`；
   - `DualLutRecipeParams` 增加 `base_input_gamut_override`；`cst_transform` 补齐 `S-Gamut3.Cine`（采用 Sony Technical Summary 标准 `G=(0.225, 0.800)`；注：部分早期 Sony RAW Viewer 手册曾印刷 `G=(0.202, 0.872)`，本项目以 Sony Technical Summary / ACES CTL 标准口径为准）、`S-Gamut3`、`F-Gamut C`、`AWG3`、`AWG4`、`D-Gamut`、`BT.2020`、`V-Gamut` 的 CIE 1931 D65 精确矩阵（在 Step 5 中可与白平衡矩阵预合并，0 热循环开销）；
   - `EncodeKnownLogCurve` 按各厂商白皮书官方定义处理负线性光分段/截断语义（如 Apple Log 平方 toe、LogC4 `kT=-0.018057` 截断、N-Log `-0.0075` 截断、S-Log3/LogC3/F-Log/V-Log/D-Log 线性段与 S-Log2 零截断）。
   - Step 5 勘误。S-Log2 改用负值线性段，反射率为零时输出约 `0.0882513`（10 位码值 90）。参见 [Sony 黑位对照表](https://pro.sony/s3/cms-static-content/uploadfile/06/1237494271406.pdf#page=6) 和 [OpenColorIO S-Log2 实现](https://opencolorio.readthedocs.io/projects/config-aces/en/stable/_modules/opencolorio_config_aces/clf/transforms/sony/generate.html)。
2. **V2.0 HDR 语义闭环与 BT.2020 等亮度压缩（关闭 F01 + O05）**：
   - `lin709_ref` 仅由 `odt_mode` 决定，彻底与 `has_valid_look` 及 `base_opacity` 解耦；
   - 新增 `IsRecipeCombinationSupported` 显式约束 V1.0 契约：`kHdrRec2020Hlg` 下不支持直接混入显示域 `[0,1]` Rec.709 Base/Look LUT（完整 HDR 风格迁移留待 V2.0 单独设计黑位、负通道与高光保留语义）；
   - 新增 `GamutCompressConstantHue2020`，对归一化 BT.2020 越界色点沿 BT.2020 等亮度射线压缩至 `[0,1]^3`（域内零开销直通）。
3. **统一收敛为 C¹ 连续性口径（关闭 F03）**：
   - 保留现有 $C^1$ 肤色保护核与软肩核（避免改用 $(1-d^2)^3$ 导致 $d=0.5$ 处肤色保护强度意外下降 25%）；
   - 同步修正 `color_science.h` 与 M1 指导书口径为 $C^1$，并在 `G5.6` 增加步长归一化单侧一阶导数收敛校验；最终视觉抗色带效果仍须在 Step 5 通过 `33^3` 插值渐变斜坡与人像基准测试直接验证。
4. **维持不变项与跨阶段契约登记（O02 / O06 / O07 / LUT 输出传函）**：
   - 维持线性 Rec.709 等亮度射线压缩（O02）、不向热循环注入 `FLT_MAX` 防护分支（O06，改为头文件注明 `|L|,|a|,|b|<=1e6` 工程前置域）、保留 LUT 查表后 `[0,1]` 防过冲钳位（O07）；
   - 将 **Base/Look LUT 输出解码传函（`Rec709InverseOetf` vs 显示参考 `BT.1886 Gamma 2.4`）** 登记为 Step 5 / M0 独立契约验证项（保持唯一统一的线性光定义，严禁仅在权重侧单独补偿）。

### 3. 关联

- `core/color/lut_types.h`、`mobius_align.h/.cpp`、`cube_parser.cpp`、`cst_transform.h/.cpp`、`color_science.h/.cpp`
- `tests/native_color_unit/test_color_science_lmt_odt.cpp`（`G5.6`、`Gate 8`、`Gate 9`）
- `tests/native_color_unit/test_cube_5anchor_sniffer.cpp`、`test_idt_scene_linearization.cpp`
- `review/2026-12-01_203317_M1-Step4-红队对抗审查/M1-Step4-红队对抗审查报告.md`

---

## DR-009: 33³ 门禁拆分（折叠精度 vs 几何极限）、V1.0 HDR 归白语义与跨平台 SoA SIMD 烘焙核

| 属性 | 内容 |
| :--- | :--- |
| **状态** | `ADOPTED`（已采纳） |
| **日期** | 2026-12-02 |
| **决策人** | 项目负责人（基于 M1 Step 5 红蓝多轮对抗收口） |
| **影响范围** | `lut_types.h`、`cube_parser.cpp`、`color_science.h/.cpp`、`simd_math.h`、`lut_baker.cpp`、`test_scene_referred_idt_folding.cpp`、`test_baker_perf.cpp` |

### 1. 问题背景

1. **33³ 离散网格固有采样下界与折叠精度混检**：BT.2020 HLG 全量程斜坡（`Full-range HLG ramps`）在暗部跨越 BT.2020→Rec.709 负通道截断边界时，即使是纯 FP64 理想 33³ 网格（同四面体插值对比逐像素 FP64 直算）最大 $\Delta E_{00}$ 也为 `1.26834 > 1.0`。这是“无前端 Shaper 的均匀 33³ BT.2020 HLG 输入网格 + 线性等亮度负通道截断”的几何采样下界，并非烘焙器近似误差。
2. **HDR 高光末端归白语义**：在 `kHdrRec2020Hlg` 下，`GamutCompressConstantHue2020` 严格保持亮度 $Y_{2020}$ 恒定且通道 $\le 1.0$；当白平衡将中性白推高超过 `1.0` 且 $Y_{2020} \to 1.0$ 时，唯一满足约束的合法 BT.2020 色点即 $(1,1,1)$ 纯白。
3. **标量烘焙瓶颈与 Tiger Lake Gather 惩罚**：逐点标量路径触发 Windows x64 ABI 16 字节 `Vec3f` 栈传递与寄存器溢出（双 LUT 高达 `~20 ms`），且 Intel 第 11 代 CPU 受微码缓解影响 `vgatherdps` 延迟较高、ARM64 NEON 无硬件 gather，同时 `Rec709BakeTables` 存在全局动态初始化与查表开销。

### 2. 核心决策

1. **33³ 门禁拆分为两项独立硬指标**：
   - **烘焙折叠近似精度（Baked FP16 vs 理想 FP64 33³ 网格，同四面体插值）**：全量测试集（24 色卡、合成肤色、灰阶斜坡、色域内斜坡、含 BT.2020 越界折角的全量程斜坡）严格要求 **`max ΔE₀₀ < 0.05`**；
   - **33³ 离散网格端到端采样保真（Baked FP16 vs 逐像素 FP64 直算）**：24 色卡、合成肤色、灰阶斜坡与色域内斜坡要求 **`mean ΔE₀₀ < 0.50` 且 `max ΔE₀₀ < 1.00`**；跨 BT.2020 越界折角的全量程斜坡要求 `mean ΔE₀₀ < 0.50`、`fold_max < 0.05` 且 **`max <= ideal_max + 0.05`**。
2. **V1.0 HDR 高光末端归白保持现状**：维持 `GamutCompressConstantHue2020` 等亮度射线压缩与严格单调不变性，不引入破坏 $Y_{2020}$ 守恒的特例，该物理边界登记备查。
3. **跨平台 SoA SIMD 烘焙核与缓存化采样边界**：
   - 在 `simd_math.h` 建立统一 `SimdFloat` 抽象（x86 AVX2 8-wide / ARM64 NEON 4-wide / 标量 4-wide 兜底），采用无除法 `FastLog2`/`FastExp2` FMA 多项式核（最大误差 `< 4.77e-7`）消除 `Rec709BakeTables` 全局动态初始化与 `vgatherdps`；
   - 3D LUT 四面体查表采用 SoA 计算索引与权重 + 128-bit 顶点对齐加载插值后寄存器转置，兼顾 Tiger Lake AVX2 与 Apple/ARM64 NEON；
   - 将 `BakeLutSampling` 缓存至 `ParsedCubeLut`（解析与 `UpdateDomainInvSpan` 自动维护），恢复 `base_lut` 快路径与 `direct_look`，对双 LUT 级联下 `base_out_709` 同步执行 `0.081` 跨缝检测与 `Movemask` 极少数通道标量精确回退。
   - **终审性能与跨平台数值安全加固（2026-12-02）**：
     - Rec.709 正逆与 `exp(-x)` 采用零除法 Chebyshev 多项式核（零开方 8 阶解码 + 6 阶编码/`exp(-x)`）配合两遍 128-bit 顶点对齐四面体插值，全链路摆脱 `vgatherdps` 与高延迟 `vsqrtps`；`OklabToLegal709FloatTile` / `OklabToLegalLinear709Tile` / `Encode709StoreTile` 与 L1 分块叶子核隔离寄存器压力；
     - 跨平台与边界防呆：以 `#elif defined(__aarch64__) || defined(_M_ARM64)` 隔离 32 位 ARMv7；`FastSqrtPos`（AVX2 零输入掩码归零）与 `FastPow08FromSqSoA`（内部 `1e-30f` 下界自保护，并保留 `ApplyHkDensitySoA` 旁路 `FastRsqrt` 的 `1e-12f` 下界）杜绝零输入 NaN；`FastExp2` 与 NaN 安全的 `FastExp2Scalar` 统一夹紧 `[-126.0f, 127.0f]` 防止负偏置左移翻转符号位；标量舍入统一使用 `std::rint` 避免 Clang 退化为 libm `nearbyint`；AArch64 补齐 `float64x2_t` 双精度逆 OKLab 与 `uint16x4x4_t` + `vst4_u16` 零强转交织落盘，AVX2 落盘统一采用 `std::memcpy`。

### 3. 关联

- `core/color/{lut_types.h, cube_parser.cpp, color_science.h, color_science.cpp, simd_math.h, lut_baker.cpp}`
- `tests/native_color_unit/{baker_test_recipes.h, test_scene_referred_idt_folding.cpp, test_baker_perf.cpp}`


## DR-010 · Apple Log 采集与 SDR 显示线性

- Apple Log（BT.2020）为独立采集档 `kMaster10BitAppleLog = 2`。HLG 和 8-bit 保留枚举值 0、1。Apple Log 分段逆变换保留暗部负值，沿用 BT.2020 色域转换。HLG 曝光标定与 8-bit 软膝各用于对应采集档。
- SDR 参考支路先做软肩，再计算 `ref_code = Rec709Oetf(lin709_ref)`。创意 Base 复用该码值作为输入，参考支路以 `ref_code^2.4` 进入 OKLab。Base 和 Look 查表结果统一按 `c^2.4` 解码，Look 输入用 `x^(1/2.4)`。Base 强度为 100% 时保留直接级联。HDR 保持场景线性。
- 常规 SDR 以 BT.1886 为制作参考，末端采用 `x^(1/2.4)`，成片约定为 BT.709 `1-1-1`。兼容档 `kSdrSrgbFilmic = 3` 采用 sRGB 输出传函，成片约定为 `1-13-1`。两档共用软肩、色域处理和 SIMD 烘焙。纯 V-Log 辅助表沿用常规 SDR。
- M1 验收 Apple Log 分段点、负黑位、过零、中灰及 Apple Log Base 往返。关闭调色效果时核对恒等 LUT 和强度端点，开启默认调色时用色卡和人像复核肤色保护、高光脱色、H-K 密度及暖偏阻尼。按 DR-009 分开验收折叠与网格误差。两种 SDR 输出按各自的参考 EOTF 还原后应得到同一显示线性值，烘焙按现有性能门槛复测。
- M0 核对像素编码、MOV 色彩标签和目标播放环境。在 iPhone 相册、macOS QuickTime 和 BT.1886 参考显示上比对灰阶。macOS 内屏播放 1-1-1 的参考近似为 1.961，两档并排存在亮度差时记录播放环境和测量值。取景器按实际写入图层的信号同步设置 `CAMetalLayer.colorspace`，切换兼容档时核对 sRGB 取景与导出。8-bit 抖动在 Metal 编码分支量化前完成。

Windows x64 数值回归结果为 Debug 10/10、Release AVX2+LTO 10/10、ASan 10/10（含零堆分配与符号审计，三模式均 0 编译告警）。BT.1886 2.4 / 1/2.4 与 `cbrt` 采用对称 `[2/3, 4/3]` 指数-尾数查表 + 7 阶尾项 Estrin 无分支核，Release AVX2+LTO（i7-11850H 2.50 GHz）双 LUT 实测为常规档 Base 100% `1.448 ms`（P50 `1.196 ms`）、Base 70% `1.761 ms`（P50 `1.688 ms`）、兼容档 Base 70% `1.904 ms`（P50 `1.764 ms`）；PC 端防退化性能门禁已放宽为 `mean < 2.0 ms`。Apple Silicon ARM64 NEON 回归（含 `TableLookup8` 可选 `vqtbl2q_u8` 硬件加速核对）、实拍人像与 iPhone M0 取景验收待完成。

[Apple 播放亮度说明](https://developer.apple.com/documentation/avfoundation/evaluating-an-app-s-video-color-using-light-measurement-instruments?language=objc)


## DR-011 · M0 基本摸底边界与 Batch 2 结论（2026-12-04）

状态：ADOPTED。决策人：项目负责人，本轮明确要求 M0 不承担完整性能优化。

M0 用最小真机包确认能力、接口契约、关键正确性和路线可行性，并记录限制。`Bake <1.2 ms`、M0 GPU `<5.5 ms`、M2 GPU `<5.0 ms` 保留为后续优化/工程验收目标；前两项不再阻塞 M0 继续推进。零动态分配和数值正确性不因此豁免；崩溃、资源所有权错误、格式/标签错误和破坏数据的错误仍需处理。

Batch 2 按此边界记为 `BASELINE_COMPLETE_WITH_FOLLOWUPS`，可进入 Batch 3，不代表性能、最终画质或 M0 整体通过。被测提交 `4fdf52c`，证据见 [第二轮](../tests/m0/batch2_2nd/m0_batch2_review.json) 和 [补测](../tests/m0/batch2_2nd_supplement/m0_batch2_review.json)。历史 Review 保留当时的门禁和结论，阶段调整不回写测量结果。

- 原 `quad_shuffle_xor` 将 SIMD quad 等同空间 2×2 邻域的假设不成立；原始诊断仍为 maxError=7。生产归约改为按二维坐标访问 threadgroup 邻域，64 组修正归约误差为 0；S x420 / B 420v 各 256 组输出的 UV/预览误差和低位对齐违例均为 0。后续不得依赖未验证的 lane 到像素映射。
- 诊断开启的 S/A/B 4K60 热切共校验 1756 帧，每个窗口 checksumFrames 与 completed/submitted 相等，撕裂/GPU/映射/格式/烘焙错误均为 0。独立 PoC 3 校验 603 帧，NaN/Inf/负值均为 0，最大红晕 1.90625<=32；编码缓冲 154368 样本无量程或对齐违例；直方图 230400 像素，最后回读约 1.58 us。
- 性能实测不改写为达标：第二轮纯 GPU S/A/B P50 为 7.026/11.168/6.875 ms；补测 Bake P50 为 2.772/4.821/4.627 ms。逐 Pass 计时归属、GPU/CPU 性能、在途丢帧和槽位竞争交给 M1/M2 工程优化。
- 诊断开销与生产负载分开记录。未运行 checksum 时 tearingErrors=0 不构成完整性证据。跳过 LUT 更新与采集/在途丢帧分别统计。
- HLG/8-bit 锁曝光对照、红晕零强度参考、色度/颗粒最终签字交给 M2/M4 标定；Batch 3 仍需验证真实编码、MOV 标签、方向、音画时间戳及基本睡眠/热控可行性。Mock 编码缓冲不能替代真实文件证据。

关联：TRACKING_LIST.md 的 M0 待办、[M0 验证记录](<record/M0/M0真机验证记录.md>)、Batch 3 真机操作说明。


## DR-012 · M2 保守优化、iPhone 双性能标准与节点收口（2026-12-06）

状态为 ADOPTED / M2 CLOSED。决策人为项目负责人。本轮批准合入保守优化、清理临时实验代码、调整性能验收标准，并结束 M2 开发。

### 正式实现

- 4K 录制中心亮度使用 texel 直接读取。IDLE 1080p 继续使用原有 2×2 中心滤波采样。
- sRGB 转 BT.1886 的上段采用相互抵消后的代数表达式，下段保留原有幂函数，输出维持原来的 half 精度边界。
- 两项对应已验证的 expert_conservative。实拍帧、渐变、棋盘格、色块和噪声各 8,192 个抽样位置，共 40,960 个位置，录制 Y/UV 和预览最大差值均为 0。
- 删除临时变体、共享缓存去锐化、替代 LUT、曲线查表、金字塔打包、双探针、双倍 dispatch、离屏矩阵和对应 UI。正式四面体 LUT、旋转网格去锐化、逆 LTM、暗角、光晕、颗粒及正常录制流程沿用原有实现。

### 采用的双性能标准

1. 连续饱和提交的全管线 GPU 基准要求每个有效样本小于 3.5 ms，以最大值检查。使用独立缓冲轮转，记录预热、样本数、均值、P95 和最大值。
2. 真实 4K60 录像要求采集、渲染及编码掉帧均为 0，系统热状态保持稳定，全管线 GPU P95 小于 12.5 ms。P95 口径沿用本轮专家方案，同时保留最大值和超过 16.67 ms 的样本，作为卡顿分析依据。12.5 ms 与 60 fps 的 16.67 ms 周期相差约 4.17 ms。

本决策替代 M2 原有的全管线稳定小于 5 ms 性能验收要求。逐 Pass 门槛和 SLC 命中率转作诊断参考。零拷贝、所有权、格式、色彩标签及数值正确性的要求继续适用于正式流程。自动化规则区分饱和基准、Mock 窗口与真实录像，缺少真实录像或热状态证据时输出 notMeasured。

### 本轮收口证据

设备为 iPhone18,2，系统为 iOS 27.3，输入为 3840×2160、60 fps、S Apple Log。被测提交为 3029adfc0401925b61892666bf63984dd8ae54de。

- burst_rotating 两轮各 120 个有效样本，平均 2.8787 / 2.8912 ms，P95 2.9769 / 2.9901 ms，最大 3.0071 / 3.0025 ms，符合连续饱和基准标准。
- hevc_conservative 的测量窗口为 603 帧，GPU 平均 11.4454 ms，P95 12.1427 ms，最大 13.6007 ms。整个文件包含预热等阶段共 664 帧、11.0667 秒，硬件编码并完成写入，编码掉帧为 0，首帧解码成功。窗口采集、在途及 GPU 错误均为 0，系统热状态起止均为 nominal。
- 37 组重放、74 组实时窗口、130 组输出比对全部完成，failedCases 为空。四组 HEVC 共写入 666 / 663 / 664 / 665 帧，各组编码掉帧均为 0，首帧解码成功。
- 同一图像在连续提交、定时提交和双倍负载下耗时明显变化，支持系统动态平衡功耗和性能的解释。当前记录包含阶段时间戳，实际 GPU 频率、SLC 命中率、带宽及抢占占比仍未直接测量。
- 真实录像证据覆盖约 11 秒离屏双输出窗口，EDR 上屏窗口另有约 10 秒数据。60 秒上屏加真实录像、长时间温度与耗电结果尚未测量。项目负责人依据本轮短时证据批准结束 M2，后续产品场景验证继续引用该证据范围。

原始数据历史路径为 `tests/m2/debug/m2_expert_diagnosis.json`，聚合数据历史路径为 `tests/m2/debug/m2_expert_summary.json`；2026-12-07 收尾核对时两份文件不在当前检出或已跟踪文件中，需补归档，不能据此独立重算本节数值。历次开发记录和真机报告保留各自当时的标准与测量结果。

### 清理后的收尾检查

正式路径回归采用现有 M2 数学、归约、睡眠唤醒、直方图、配方桥接与资源所有权检查，并补充双性能标准边界和旧报告解码兼容性检查。Release iOS 应用及设备 XCTest 由 Actions 编译校验。清理后的手机录像没有在本次收尾中重新运行。
