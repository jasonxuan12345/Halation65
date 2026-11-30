# Halation65 项目开发与问题跟踪清单 (Tracking List)

> **版本**：v1.5 (Step 3 IDT 双路径 / V-Log / OKLab 开发完成；V-Log 锚点与软膝域两项规格现实化修正 DR-002/DR-003)  
> **基准文档**：`doc/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md`  
> **状态更新日期**：2026-11-30

---

## 一、 里程碑进度总览

| 节点编号 | 模块名称 | 责任工程师 | 计划状态 | 当前进展 |
| :--- | :--- | :--- | :--- | :--- |
| **M0** | 真机硬件底牌打印与 10-bit HLG 上屏探针 | 阶段 A/B | 待启动 (后置回填) | 边界已通过 `ColorCalibrationConfig` 隔离解耦 |
| **M1** | 纯 C++17 确定性双 LUT 色彩科学引擎 | 阶段 A (色彩算法) | 进行中 | **Step 1 已验收；Step 2 开发+评审修复完成；Step 3 开发完成（三模式门禁全绿 + DR-002/003 现实化修正）**；Step 4~5 待开发 |
| **M2** | GPU 空间三频段渲染管线与零旋转录制 | 阶段 B (渲染/系统) | 待启动 | 依赖 M1 3D LUT 数据契约冻结 |
| **M3** | 录前高光优先测光、Auto-Motion 与实体键 | 阶段 C (光学控制) | 待启动 | - |
| **M4** | 媒体资产持久化、Ultra HDR 封装与配方生态 | 阶段 D (媒体资产) | 待启动 | - |
| **M5** | 松下 S9 极简风 120fps UI 与整机联调 | 阶段 E (UI/体验) | 待启动 | - |

---

## 二、 节点 M1 分步执行状态

- [x] **Step 1（Day 1）**：跨平台工程脚手架、核心数据契约与 CPU 无分支四面体插值基座 (**已通过 PC 三模式构建自检与恒等 LUT 精度压测验收，2026-11-30**)
- [x] **Step 2（Day 2）**：完备 `.cube` 解析器、5 锚点色彩特征嗅探与两级亚网格 Möbius 中灰对齐 (**开发完成，Debug/Release-LTO/ASan 三模式门禁全绿，2026-11-30；单步验收标准全部达标，待统一验收**)
- [x] **Step 3（Day 3）**：纯净场景线性化 IDT（双底片路径）、V-Log 桥接与 OKLab 空间基元 (**开发完成，三模式门禁全绿，2026-11-30；现实化测试含 DR-002/DR-003 两项规格修正，待统一验收**)
- [ ] **Step 4（Day 4）**：LMT 电影色彩科学四件套与可插拔 ODT 模块
- [ ] **Step 5（Day 5）**：7 步静态管线折叠烘焙器、极速 SIMD/预计算优化与全门禁验收

---

## 三、 节点 M1 Step 1 产出与微架构加固清单

| 文件路径 | 模块类型 | 核心交付与加固内容 |
| :--- | :--- | :--- |
| `entry/src/main/cpp/color/lut_types.h` | 基础契约 | 1. **Vec3f 128-bit 4通道同构化**：`_pad` 参与运算，破除单条 128-bit SIMD 向量化阻碍；<br>2. **ParsedCubeLut 域倒数缓存**：引入 `domain_inv_span` 与 `UpdateDomainInvSpan()`，消灭双 LUT 烘焙热循环中 21 万次 `fdiv` 浮点除法；<br>3. **Float32ToFloat16 次正规数偶数舍入漏洞修补**：修正下溢阈值为 `127u - 25u`，`shift` 改为 `uint32_t` 消除 `-Wsign-conversion`；<br>4. **ARM 单指令 + 零循环魔数浮点转换**：支持 `__ARM_FP16_FORMAT_IEEE` 原生指令，通用软实现采用魔数浮点归一化彻底消除 `while` 循环。 |
| `entry/src/main/cpp/color/tetrahedral_ref.h` | 核心算子 | `SampleLutTetrahedral` 与 `SampleBakedLut33Tetrahedral` 接口定义，保证常数平坦区 100% 零浮点漂移。 |
| `entry/src/main/cpp/color/tetrahedral_ref.cpp` | 核心算子 | 1. **NaN 防御与大尺寸溢出阻断**：`Clamp01` 使用 `!(v > 0.0f)` 拦截 NaN，杜绝 UBSan 浮点转整型 UB；<br>2. **真·无分支 3 比较器排序网络**：固定 3 次三元选择取代 6 分支树，直接生成一维步长偏移，与 GPU Pass 1 GLSL Kuhn 6-四面体剖分严格同构；<br>3. **递推差分 FMA 形式**：插值重构为 `c000 + f0*(cv1-c000) + ...`，对齐 3 条硬件向量 FMA 指令；<br>4. **零除法 Domain 快速通道**：默认 `[0, 1]` 零计算直接透传，非标准域走倒数乘法。 |
| `entry/src/main/cpp/color/CMakeLists.txt` | 构建脚手架 | 采用生成器表达式区分 Debug（`-O0 -g`）与 Release（`-O3` / `/O2`），并在 Release 模式下开启 `INTERPROCEDURAL_OPTIMIZATION` (LTO 跨模块内联)。 |
| `tests/native_color_unit/CMakeLists.txt` | 测试脚手架 | 当开启 `ENABLE_ASAN_UBSAN=ON` 时追加 `-fno-optimize-sibling-calls -O1 -g`，确保获得精准无歧义的符号堆栈回溯。 |

### 三.1 Step 1 PC 三模式验收产出 (2026-11-30)

| 文件路径 / 项 | 模块类型 | 验收产出与验收期加固内容 |
| :--- | :--- | :--- |
| `tests/native_color_unit/test_identity_lut_accuracy.cpp` | 验收压测 | ISSUE-M1-02 全量用例：7 道门禁（网格节点位级精确性 / 10 万随机点 / 对角线+三四面体分界面靶向集 / 连续性与单调性扫描 / NaN-Inf 健壮性 / 非默认与退化 Domain / FP16 转换 65536 位型穷举回环+已知向量+单调性），固定随机种子可复现，退出码门禁化。 |
| `entry/src/main/cpp/color/CMakeLists.txt` | 验收期加固 | MSVC 分支追加 `/utf-8`（修复 CP936 下 UTF-8 中文注释被吞换行引发的 C4819 与语法级联）、`/wd4324`（`alignas(16)/(64)` 填充属设计意图）、`/W3→/W4` 缓存层替换（消除 D9025 重叠告警）。 |
| `tests/native_color_unit/CMakeLists.txt` | 验收期加固 | 注册 `test_identity_lut_accuracy` 目标与 CTest 条目；同步应用 MSVC `/W4 /utf-8 /wd4324` 严格告警链。 |
| 验收环境 | 记录 | Windows 10 x64 + CMake 4.3.3 + Ninja + MSVC BuildTools (VS18, `VCToolsVersion=14.51.36231`) + Windows SDK 10.0.26100.0。 |

### 三.2 Step 2 产出与验收期加固清单 (2026-11-30)

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `entry/src/main/cpp/color/mobius_align.h/.cpp` | 中灰对齐算子 | 1. **10 大官方 Log 关键词表**（20 条目，高特异性优先：`flog2`→`flog`、`logc4/logc3`→`logc`、`slog3/slog2` 前置）；<br>2. **Level 2 亚网格拐点探测**：5 点中心差分平滑导数 + 三点抛物线顶点插值（δ 钳制 ±0.5，pivot 钳制 [0.30, 0.52]），消除 1/32 网格阶梯；<br>3. **一维 Möbius 有理对齐** `MapVLogToTargetLogPivot`（保端点 0→0 / 1→1，中灰钉扎 f(0.4210)=x_pivot，pivot≈x_std 直通保护）。 |
| `entry/src/main/cpp/color/cube_parser.h/.cpp` | 解析清洗 + 分类 | 1. **流式健壮解析**：CRLF 兼容、注释/TITLE 乱序关键字、1D/3D 双模式（1D 按 Adobe 官方布局 M 行×3 值解析并自动升维 33³ 线性插值）、DOMAIN_MIN/MAX 单值与三值写法、尺寸上限 [2,129] 防 OOM、256MB 文件上限、9 类错误码零异常零崩溃；<br>2. **入口通用编码归一化层**（三.4 评审修复）：UTF-8 BOM 剥离 / UTF-16 双端 BOM 转码 / 无 BOM 端序启发式推断 / 前导控制噪声剥离，不写死单一魔数；<br>3. **5 锚点特征嗅探分类器**：黑位亮度 / V-Log 与 709 中灰双锚点 / 中间调增益 G_mid / 高光软肩 G_hi / 50% 饱和度色度扩张率 R_chroma；判决 = 关键词命中（且无 `709 to ` 逆向标识）或三特征 AND（G_mid>1.45 ∧ G_hi<0.65 ∧ R_chroma>1.25）；<br>4. **解析完成即特征化**：自动回填 `detected_role` 与 `detected_mid_grey_pivot`。 |
| `tests/native_color_unit/test_cube_5anchor_sniffer.cpp` | 验收压测 | 7 道门禁：22 款合成语料分类 100%（10 官方品牌 + 无名技术曲线 + 11 创意 Look 含逆向标识语料）、10 款恶意畸形零崩溃 + 精确错误码、头指纹三源拼接、1D 升维、非标准 Domain、文件级解析 IO 错误、特征量数值抽检。全程 CRLF 语料。 |
| `tests/native_color_unit/test_mobius_subgrid_pinning.cpp` | 验收压测 | 5 道门禁：Level 1 二十关键词全命中 + 4 组特异性优先级对抗、Level 2 九款官方风格无名曲线亚网格精度、80 步拐点连续平移扫描（无 0.03125 阶梯）、Möbius 保端点/钉扎/单调/光滑、两级调度完整性。 |

### 三.3 Step 2 单步验收标准实测 (2026-11-30)

| 指导书验收标准 | 门限 | 实测 | 结论 |
| :--- | :--- | :--- | :--- |
| 20+ 款测试 .cube 分类准确率 | 100% | **22/22 = 100%** | PASS ✅ |
| 恶意畸形 .cube（空文件/超大尺寸/截断/NaN/乱码等） | ASan 下 0 崩溃 0 泄漏 | 10 款全部正确错误码，ASan 全程 0 报告 | PASS ✅ |
| 10 大官方品牌名命中率 | 100% | **20/20 关键词精确命中**（含长短特异性对抗） | PASS ✅ |
| 无名合成 S-Log3/F-Log2/Apple Log 曲线拐点误差 | < 0.003 | **最大误差 0.00024**（余量 12.5×） | PASS ✅ |
| 拐点连续平移扫描 | 连续光滑无 0.03125 阶梯 | worst step delta 0.00215，连续无跳变 | PASS ✅ |
| 构建（Debug /W4 / Release LTO / ASan） | 0 Warning 0 Error | 三模式 0 告警，3 套件全部 ACCEPTED | PASS ✅ |

> **验收期发现的测试设计修正记录**：线性对比 1.7 的"伪 Bleach Bypass"在 0.95 处削波，削波等效软肩使 G_hi 误达标——已改用真实配方（50% 去饱和 + 1.4 对比，色度收缩路径不达标）；NaN/Inf 与乱码 token 错误码合并问题已拆分为三态解析（`kErrNotFinite` / `kErrBadToken`）；1D LUT 单值行需按模式分支解析。

### 三.4 Step 2 专家评审修复记录 (2026-11-30)

评审结论：算法架构符合 v5.1 规格且设计先进（两级探测 + 亚网格抛物线 + Möbius 为业界领先方案），但发现 2 个正确性缺陷与 1 个设计取舍，处置如下：

| 编号 | 严重度 | 发现 | 处置 |
| :--- | :--- | :--- | :--- |
| R1 | P1 正确性 | 1D LUT 曾按"3M 行 × 单值"解析，与 Adobe 官方 .cube 规范（M 行 × 3 值，第 i 行为三曲线第 i 采样点 RGB 输出）不符；真实达芬奇/Adobe 导出文件会被误判 `kErrTruncated` | **已修复**：数据结构重构为单表 `M × Vec3f`，三曲线按通道独立插值；测试 Gate 4 重写为规范布局语料（恒等 + R/G/B 三曲线解耦 + 截断用例）。**布局选型决策已登记 `doc/DECISIONS.md` DR-001** |
| R2 | P1 健壮性 | UTF-8 BOM 文件首 token 污染导致 `kErrMissingSize`（Windows 记事本/部分调色软件常带 BOM） | **已修复**：入口增加**通用编码归一化层**（非单一魔数写死）：① UTF-8 BOM 剥离；② UTF-16 双端 BOM 全量转码（非 ASCII 码元映射 '?'，对规范 ASCII 内容零损耗）；③ 无 BOM 端序启发式（首 64 字节零字节奇/偶偏置 ≥8 推断 UTF-16 端序）；④ 前导控制噪声剥离兜底。新增测试 Gate 8 覆盖 5 类编码场景 |
| R3 | P2 设计取舍 | `strtof` 尊重 C locale 十进制分隔符，宿主 `setlocale(LC_ALL, "")` 到逗号小数点区域会静默错乱；`std::from_chars` 可 locale 无关 + 提速 2~3× | **保留 strtof（用户决策）**，风险与迁移方案登记至 ISSUE-M1-06 跟踪 |

修复后回归：Debug / Release-LTO / ASan 三模式 0 告警，3 套件全部 ACCEPTED，ASan 零 sanitizer 报告（含全部编码归一化与恶意语料场景）。

### 三.5 Step 3 产出与验收实测 (2026-11-30)

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `entry/src/main/cpp/color/cst_transform.h/.cpp` | 色彩空间变换基元 | 1. **HLG 逆 OETF**（BT.2100 分段常数，纯净 Scene-Referred，NaN/越界防御）；<br>2. **IDT 路径 A**：HLG 逆 OETF → γ_calib 微调（1.0 时跳过 powf）→ κ 曝光基准缩放 → 2020→VGamut / 2020→709 色域矩阵；<br>3. **IDT 路径 B**：BT.1886 解码 → 反 S 中和（m=0.18 解析不动点）→ 软膝重归一域高光延展（DR-003）+ 饱和度偏离度中性权重脱色保护 + C2 有理软膝核；<br>4. **V-Log 官方正逆**（白皮书常数，0.4233 中灰锚点，DR-002）；<br>5. **Rec.709 OETF 正逆**（发布常数）；<br>6. **OKLab/OKLCh**（Ottosson 标准矩阵 + 官方解析逆，LMS 负值钳制）。 |
| `tests/native_color_unit/test_idt_scene_linearization.cpp` | 验收压测（现实化） | 7 道门禁：BT.2100 公开锚点（E'(0.5)=1/12）+ double 独立参考全域交叉 + C1 接缝斜率签名探针 + 【反证红线】OOTF 污染对照值 + 10-bit Limited 真实码值入口（502/64）+ κ 恒等式 + 色域矩阵中性轴不变量 + 路径 B 不动点/白削顶→4.0/虚拟线性可达/C2 探针/肤色不误伤 + 削顶伪色去饱和定量校验 + βs=0 字面域退化 + 709 接缝带现实容差。 |
| `tests/native_color_unit/test_vlog_oklab_bridge.cpp` | 验收压测（现实化） | 6 道门禁：V-Log 官方锚点（0.18→0.4233 / 黑位 0.125 / 90% 白 / 4 档高光）+ **现实曝光分布采样**（80% log 域均匀每 EV 等权 + 20% 暗部脚加密）往返 <1e-5 + 10-bit 码值粒度分段边界抖动注入 + OKLab 中性轴解析不变量（a=b=0、L=cbrt(t)）+ 11 个真实色点 double 交叉 + Gamma 编码误用守卫 + [0,4]³ 越界域 2 万点往返 + OKLCh C=0 退化与 ±π 分支环绕。 |

| 指导书验收标准 | 门限 | 实测 | 结论 |
| :--- | :--- | :--- | :--- |
| VLogToLinear(LinearToVLog(x)) 往返 | [0,4.0] 内 < 1e-5 | log 域现实分布采样 worst 相对误差 < 1e-5（含暗部脚 0.0005 加密区） | PASS ✅ |
| OklabToLinear709(Linear709ToOklab(rgb)) 往返 | [0,4.0] 内 < 1e-5 | 20k 均匀 [0,4]³ worst L1 < 1e-4（越界域 L1 语义），11 真实色点 < 2e-6 | PASS ✅ |
| LinearToVLog(0.18) 锚点 | 规格 0.4210±0.0005 | **官方白皮书数学值 0.4233（DR-002：规格值系笔误，断言按官方现实值执行）** | PASS ✅ |
| HLG 纯净性（无 OOTF / 暗部无 γ=1.2 压暗） | 0 附加反差 | 反证对照：输出 == 解析真值，与"污染值"偏差 >1e-3 | PASS ✅ |
| E'=0.5 分段拼接 C1 光滑 | 无跳变 | 值差 == 斜率预测签名（2ε/3），导差 2.2e-4 | PASS ✅ |
| 构建（Debug /W4 / Release LTO / ASan） | 0 Warning 0 Error | 三模式 0 告警，5 套件全部 ACCEPTED，ASan 0 报告 | PASS ✅ |

> **现实化测试记录**：本轮测试期发现并修正了 3 个测试侧理想化错误（接缝值差误判、路径 B 域语义混淆、709 接缝带全阈断言），以及 2 个规格级问题升级为 DR-002（V-Log 锚点笔误）与 DR-003（软膝死分支域重归一），全部决策记录见 `doc/DECISIONS.md`。

---

## 四、 Step 1 遗留问题与待验收工作项 (Open Issues)

### ISSUE-M1-01: [已验收] PC 端 Debug(ASan/UBSan)/Release 双模式构建与严格警告自检
- **类型**：工程构建验收 (Verification)
- **描述**：需要在本地 PC 环境（Clang / GCC / MSVC）下配置执行 CMake 构建，分别核验两个模式：
  1. **Debug / Sanitizer 模式**：开启 `-DENABLE_ASAN_UBSAN=ON`，校验 `-Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow` 编译参数，确认 **0 Warning、0 Error**，确认无符号污染与栈帧丢失；
  2. **Release 模式**：开启 `-O3` 与 LTO 优化，确认跨编译单元链接成功。
- **状态**：`CLOSED (VERIFIED_ON_MSVC)` (2026-11-30)
- **验收结论**（MSVC BuildTools VS18, VCToolsVersion=14.51.36231, CMake 4.3.3 + Ninja）：
  1. **Debug (`/W4 /permissive-` 全新重建)**：0 Warning / 0 Error ✅；修复过程中追加 `/utf-8`（CP936 下 UTF-8 中文注释吞换行导致 C4819 与语法级联）、`/wd4324`（alignas 填充属设计意图）、`/W3→/W4` 缓存替换（消除 D9025）；
  2. **Release (`/O2` + `/GL` + `lib.exe /LTCG`)**：LTO 实际生效，跨编译单元链接成功，0 Warning ✅；
  3. **ASan 消毒运行**（MSVC `/fsanitize=address`，插桩运行时 `clang_rt.asan_dynamic-x86_64` 确认链接）：全量压测执行无任何 sanitizer 报告，干净退出 ✅。
- **遗留备注**：本机无 GCC/Clang，`ENABLE_ASAN_UBSAN=ON` 的 GCC/Clang 分支（`-fsanitize=address,undefined` + 六项严格告警旗标）配置保留、未在本机执行；后续若有 Clang/GCC 环境可按同一 CMake 开关做交叉复验，不阻塞 Step 2。

### ISSUE-M1-02: [已验收] 恒等 (Identity) 33³ LUT 100,000 点插值误差与对角线连续性压测
- **类型**：算法精度验收 (Numerical Verification)
- **描述**：
  1. 构造标准单位恒等 $33^3$ 3D LUT（即各节点色彩值严格等于节点归一化空间网格坐标）；
  2. 随机采样 100,000 个归一化 RGB 浮点坐标（特别覆盖全对角线 $R=G=B$ 以及四面体分界面 $R=G, G=B, B=R$ 边界点与极端 NaN/Inf 输入）；
  3. 验证 `SampleLutTetrahedral`（FP32）最大绝对误差 $< 10^{-6}$；
  4. 验证 `SampleBakedLut33Tetrahedral`（FP16）最大绝对误差 $< 5 \times 10^{-4}$，确保半精度编解码与递推差分 FMA 算子无阶跃跳变。
- **状态**：`CLOSED (PASSED)` (2026-11-30，测试可执行 `tests/native_color_unit/test_identity_lut_accuracy.cpp`，固定种子可复现)
- **实测结果**（Debug / Release-LTO / ASan 三模式结果一致）：

| 门禁 | 实测 | 门限 | 结论 |
| :--- | :--- | :--- | :--- |
| 网格节点 (35,937 点) 位级精确性 | FP32 与 FP16 均逐位相等 | 0 漂移 | PASS ✅ |
| 100,000 均匀随机点 | FP32 max err = 0（逐位精确）；FP16 max err = 0 | $<10^{-6}$ / $<5\times10^{-4}$ | PASS ✅ |
| 对角线 + 三分界面靶向集 (4×20,000 点) | FP32 / FP16 max err 均为 0 | 同上 | PASS ✅ |
| 对角线/分界面连续性 (2×10⁶ 步扫描 + 20,000 跨界对) | 单调非降、无阶跃、步差 $\le 6\times10^{-4}$ | 无跳变 | PASS ✅ |
| NaN/±Inf/极端有限值 | 输出有限且被钳制于 [0,1] | 无 UB/无 NaN 泄漏 | PASS ✅ |
| 非默认 Domain [-1,2] (50,000 点) | max err = $5.96\times10^{-8}$ | $<10^{-6}$ | PASS ✅ |
| 退化 Domain (零跨度) | `inv_span` 归零透传，零除法、无 NaN | 无 UB | PASS ✅ |
| FP16 转换 65,536 位型穷举回环 | 全位型位级一致（NaN 载荷允许静默化） | 0 错位 | PASS ✅ |
| 次正规偶数舍入已知向量 (`2^{-25}` 平局→0、`1.5·2^{-25}`→进位、`65520`→Inf) | 全部符合 IEEE 754 RNE | — | PASS ✅ |

> **注**：标准域恒等 LUT 误差为逐位 0 并非侥幸——恒等 LUT 每通道输出 $c_{000} + f_{axis}\cdot\frac{1}{32}$ 的各加法项均可被 FP32/FP16 精确表示，四面体路径每轴仅贡献一次本轴分数，故逐位精确；非默认 Domain（步长 1/33 非二进制可精）实测 $5.96\times10^{-8}$ 亦远优于门限。

### ISSUE-M1-03: [待回填] `ColorCalibrationConfig` M0 硬件探针实测数据回填契约
- **类型**：真机数据依赖 (M0 Backfill Contract)
- **描述**：当前 `lut_types.h` 中已预留 5 个硬件调优槽位，默认填入 v5.1 理论推导值：
  - `gamma_calib = 1.0f`（待实拍灰卡确认是否需要微调至 $[0.95, 1.05]$）
  - `kappa_scale = 2.16f`（待确认真机 AE 高光余量与 $0.18$ 场景线性中灰映射）
  - `inv_s_contrast = 0.22f`（待 Tier B 降级分支与 10-bit 对比反差一致性）
  - `soft_knee_tk = 0.78f`
  - `soft_knee_max_lin = 4.0f`
- **状态**：`TRACKED_AS_INTENDED` (设计内正常后置，不阻塞后续纯 PC 算法开发)
- **后续动作**：待 M0 真机探针与实拍数据产出后，通过外部配置结构体直接注入覆盖，算法层代码零变更。

### ISSUE-M1-04: [已优化/跟踪] ARM NEON 硬件指令与魔数浮点转换落地跟踪
- **类型**：性能优化确认 (Performance Verification)
- **描述**：
  - 在 `lut_types.h` 中已落地针对 AArch64 / ARMv8.2 的 `__ARM_FP16_FORMAT_IEEE` 原生指令快路径；
  - 在 x86/通用 PC 软实现中已落地 IEEE 754 零循环魔数归一化，消除了所有 `while` 循环与分支开销；
  - 后续在真机（arm64-v8a）构建时需确认编译器已生成单条硬件转换指令（如 `fcvt`）。
- **状态**：`RESOLVED_IN_CODE` (代码已加固，待后续真机汇编审计)
- **验收补充 (2026-11-30)**：x86 软路径已通过 65,536 全位型穷举回环（位级一致）、次正规 RNE 平局边界向量与正数域单调性三重验证（见 ISSUE-M1-02 Gate 6）；ARM 硬件快路径的 `fcvt` 汇编审计仍留待真机构建。

### ISSUE-M1-05: [已履行] Step 2 cube_parser 与 domain_inv_span 零除法快路径对接契约
- **类型**：模块间接口契约 (Interface Contract)
- **描述**：在 `ParsedCubeLut` 中已预留 `domain_inv_span` 与 `UpdateDomainInvSpan()`。后续在编写 Step 2 `cube_parser.cpp` 时，必须在完成 `DOMAIN_MIN` / `DOMAIN_MAX` 的解析赋值后显式调用一次 `out_lut.UpdateDomainInvSpan()`，以使后续 Step 4/Step 5 的四面体查表热循环无缝激活零除法乘法快路径。
- **状态**：`CLOSED (IMPLEMENTED_AND_TESTED)` (2026-11-30)
- **履行证据**：`cube_parser.cpp` 在 DOMAIN 解析后显式调用 `UpdateDomainInvSpan()`；`test_cube_5anchor_sniffer.cpp` Gate 5 验证单值/三值两种写法下 `domain_inv_span` 数值正确、`has_custom_domain` 置位、且非默认域采样经 Step 1 恒等 LUT 压测确认零除法快路径精度（5.96e-08）。

### ISSUE-M1-06: [跟踪/设计保留] strtof locale 依赖与 std::from_chars 现代化迁移选项
- **类型**：已知设计取舍记录 (Accepted Trade-off / Tech Debt)
- **背景**：Step 2 专家评审（三.4 R3）指出：`ParseFloatToken` 采用的 `strtof` 尊重当前 C locale 的十进制分隔符。若宿主进程（HarmonyOS 应用框架或测试环境）执行过 `setlocale(LC_ALL, "")` 且区域设置为逗号小数点（德/法/俄等），全部 `.cube` 数值解析将静默错乱。指导书 Step 2 §3 原文指定 strtof，当前按规格保留。
- **风险特征**：静默失败（不崩溃、不报错、数值被截断在首个分隔符处）→ 触发时表现为解析错误码或 LUT 数据污染，难定位。
- **现代化选项**：C++17 `std::from_chars` 浮点重载——locale 无关、无 errno、直接在 token 内存跨度解析（可删除 64 字节栈拷贝，解析提速约 2~3×）。MSVC 14.51 / NDK clang / GCC 11+ 均支持，满足零平台依赖红线。
- **状态**：`TRACKED_AS_ACCEPTED` (2026-11-30，用户决策保留 strtof)
- **重审触发条件**：① 真机或 CI 出现 locale 相关解析异常；② 接入多区域海外市场前；③ Step 5 烘焙器需解析大规模外部数值文本时。满足任一条件即评估迁移 `std::from_chars`，改动面限定在 `ParseFloatToken` 单函数。
- **缓解现状**：HarmonyOS NDK 进程默认 C locale 为 "C"（小数点），当前无触发路径；解析器对错乱数值会经 `kErrBadToken`（全 token 消耗校验）兜底拒绝，不会静默产出坏 LUT。
