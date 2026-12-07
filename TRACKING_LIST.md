# Halation65 项目开发与问题跟踪清单 (Tracking List)

> **版本**：v2.5（收尾核对；M2 按 DR-012 完成，M4 待复测，M5 Live CI 通过）
> **基准文档**：`doc/specs/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md`
> **状态更新日期**：2026-12-07

## 当前状态与遗留任务（2026-12-07）

当前核对代码为 `e1faa62`；[M5 Live #13](https://github.com/jasonxuan12345/Halation65/actions/runs/47783980866) 的设备目标构建、IPA 打包及模拟器模型/Live/UI 测试通过。下面各节保留历史开发记录，旧“待执行”“下一阶段”按当时上下文理解；最新状态与证据边界以本节及[收尾核对清单](doc/项目收尾核对与遗留任务清单.md)为准。

- [x] M1 Step1–5、Apple Log、BT.1886 和 locale 独立解析已实现；原生正确性/零分配有历史回归，真机 <1.2ms 不勾选通过。
- [x] M2 由 DR-012 批准结项：饱和 max<3.5ms、真实 4K60 零掉帧且 GPU P95<12.5ms 的短时证据通过。旧 <5ms、逐 Pass/SLC 不再作为当前结项阻塞。
- [x] M3 按实测＋用户指定验收阶段完成；20 分钟同步、空间压力等指定 PASS 保留来源，不写为新增实测。
- [x] M4 Step1–6、Build A/B、预览与母片背压解耦已实现，代码/契约/宿主自动化通过。
- [x] M5 UI/Live 已合入，LUT 管理与配方、画质预设、原生 1080p/4K、10 张内建 LUT、五锚点 Base 保护、照片/Live Photo 和双图标切换已实现；当前 CI 通过。
- [ ] **A01 / P0**：修复后新包重跑 4K60，要求母片 inFlightDrops=0、maxGap≤25ms；第四轮 3 帧/50.004ms 失败仍保留。
- [ ] **A02 / P1**：M5 整机、支持机型、长时上屏+录像、真实温度功耗、异常停录与播放器回归，覆盖 1080p/4K；补归档 DR-012 引用但当前缺失的两份 M2 JSON。
- [ ] **A03 / P1**：另取长录音画三指标、真实裁剪/空间压力/移动入库/退出恢复的发布实证，不重开既有用户指定 PASS。
- [ ] **A04 / P1**：Instruments 零隐式转换/复制、10,000 帧内存/Leaks/UAF 和设备 XCTest 物理执行。
- [ ] **A05 / P1**：M4 实际 50/60Hz、霓虹、ND、光学曲线、逐帧锁参和实体按键/拿起/触觉/屏幕验证。
- [ ] **A06 / P1**：照片尺寸/画质/方向/XPAN/相册，Live Photo 配对回放、同步/权限/中断及桌面图标真机验证。
- [ ] **A07 / P2**：M1 真机 Bake、标定、ARM 汇编审计与 M1 Tag（本地当前无 Tag）；DR-010 PC 门限为 2.0ms，不沿用旧数值宣称达标。
- [ ] **A08 / P2**：M0 Batch3 全矩阵/ProRes/100 次唤醒与跨端色彩原始材料。
- [ ] **A09 / P2**：许可证、签名/上架材料和支持范围；ProRes/外接麦/峰值斑马纹、Gain Map/分享、HDR/Log 属后续范围。

V1.0 发布验收未完成。以上 A01–A09 与收尾核对文档一致；历史报告与计数不因文档收尾改写。

---

## 一、 里程碑进度总览

| 节点编号 | 模块名称 | 责任工程师 | 计划状态 | 当前进展 |
| :--- | :--- | :--- | :--- | :--- |
| **M0** | iOS 无 Mac 云打包与六项真机验证探针 | 阶段 A/B | 分批验证中 | Batch 0 真机 PASS；Batch 1 功能 PASS_WITH_FOLLOWUPS；Batch 2 基本摸底完成 BASELINE_COMPLETE_WITH_FOLLOWUPS，正确性复测通过，性能与精细标定按 DR-011 转后续阶段；Batch 3 最小验证包已实现，构建 #24 双绿；最终补强包跟进 Actions，真机结果待回传。详见 [M0 真机验证记录](<doc/record/M0/M0真机验证记录.md>) |
| **M1** | 纯 C++17 确定性双 LUT 色彩科学引擎 | 阶段 A (色彩算法) | 功能完成，标定/真机性能待补 | Step1–5、Apple Log/BT.1886 完成；DR-010 三配置10/10，PC双LUT均值1.448/1.761/1.904ms，PC防退化门限2.0ms。真机<1.2ms和最终标定未签字，旧0.931ms不是当前性能结论。 |
| **M2** | GPU 空间三频段渲染管线与零旋转录制 | 阶段 B (渲染/系统) | 阶段完成（DR-012） | 双性能标准短时真机证据通过，旧<5ms被替代；60秒上屏+真实录像、长期温度功耗、内存和画质仍跟踪。旧记录保留当时标准。 |
| **M3** | iOS本机预热编码、Pure Cinema与防丢片录制 | 阶段 C (音视频媒体) | 阶段完成 | Step1–5实现/CI收口，按实测＋用户指定验收结项，未实测项保留。见[M3阶段结项记录](<doc/record/M3/M3阶段结项记录.md>)。 |
| **M4** | 高光优先AE、白平衡、防抖与热控 | 阶段 D (相机控制) | **通过**（代码/契约/自动化；真机复验待补） | Build B 已合入 main。第四轮真机 4K60 吞吐已恢复 60fps；3 帧 inFlightDrops 已在代码侧按预览/母片解耦修复，本地契约与门禁回归已覆盖，**尚未重跑真机 Build B，不把旧 50ms 缺口改写成新真机 PASS**。实体按键/拿起/触觉/屏幕观感仍 PENDING。 |
| **M5** | SwiftUI 取景与整机联调 | 阶段 E (UI/体验) | UI/Live 与新增功能完成，发布待验 | 当前e1faa62的Live #13设备构建/模拟器测试通过；原生1080p/4K、LUT管理、照片/Live Photo、双图标已实现。120fps/整机真机/发布回归未在本轮执行。 |

---

## 二、 节点 M1 分步执行状态

- [x] **Step 1（Day 1）**：跨平台工程脚手架、核心数据契约与 CPU 无分支四面体插值基座 (**已通过 PC 三模式构建自检与恒等 LUT 精度压测验收，2026-11-30**)
- [x] **Step 2（Day 2）**：`.cube` 解析、5 锚点角色判定与两级亚网格 Möbius 中灰对齐（2026-12-01 复审补齐命名、逆向中灰及跨库解析门禁，见 DR-001、DR-002、DR-004、DR-006）
- [x] **Step 3（Day 3）**：两条 IDT 路径、V-Log 桥接与 OKLab（2026-12-01 复审更新烘焙性能和精度门禁，见 DR-003、DR-005、DR-006）
- [x] **Step 4（Day 4）**：LMT 电影色彩科学四件套与可插拔 ODT 模块 (**开发、红蓝两轮对抗收口与三模式门禁验证闭环，2026-12-01，见 DR-007、DR-008**)
- [x] **Step 5（Day 5）**：7 步静态管线折叠烘焙器、极速 SIMD/预计算优化与全门禁验收 (**精度/接缝/零分配/红蓝终审 7 项加固与三模式正确性全过，见 DR-009；`dual LUT 70%` P50 1.098ms 已达标，mean 受笔记本长尾抖动影响待静置/真机复核**)

---

## 三、 节点 M1 Step 1 产出与微架构加固清单

| 文件路径 | 模块类型 | 核心交付与加固内容 |
| :--- | :--- | :--- |
| `core/color/lut_types.h` | 基础契约 | 1. **Vec3f 128-bit 4通道同构化**：`_pad` 参与运算，破除单条 128-bit SIMD 向量化阻碍；<br>2. **ParsedCubeLut 域倒数缓存**：引入 `domain_inv_span` 与 `UpdateDomainInvSpan()`，消灭双 LUT 烘焙热循环中 21 万次 `fdiv` 浮点除法；<br>3. **Float32ToFloat16 次正规数偶数舍入漏洞修补**：修正下溢阈值为 `127u - 25u`，`shift` 改为 `uint32_t` 消除 `-Wsign-conversion`；<br>4. **ARM 单指令 + 零循环魔数浮点转换**：支持 `__ARM_FP16_FORMAT_IEEE` 原生指令，通用软实现采用魔数浮点归一化彻底消除 `while` 循环。 |
| `core/color/tetrahedral_ref.h` | 核心算子 | `SampleLutTetrahedral` 与 `SampleBakedLut33Tetrahedral` 接口定义，保证常数平坦区 100% 零浮点漂移。 |
| `core/color/tetrahedral_ref.cpp` | 核心算子 | 1. **NaN 防御与大尺寸溢出阻断**：`Clamp01` 使用 `!(v > 0.0f)` 拦截 NaN，杜绝 UBSan 浮点转整型 UB；<br>2. **真·无分支 3 比较器排序网络**：固定 3 次三元选择取代 6 分支树，直接生成一维步长偏移，与 GPU Pass 1 GLSL Kuhn 6-四面体剖分严格同构；<br>3. **递推差分 FMA 形式**：插值重构为 `c000 + f0*(cv1-c000) + ...`，对齐 3 条硬件向量 FMA 指令；<br>4. **零除法 Domain 快速通道**：默认 `[0, 1]` 零计算直接透传，非标准域走倒数乘法。 |
| `core/color/CMakeLists.txt` | 构建脚手架 | 采用生成器表达式区分 Debug（`-O0 -g`）与 Release（`-O3` / `/O2`），并在 Release 模式下开启 `INTERPROCEDURAL_OPTIMIZATION` (LTO 跨模块内联)。 |
| `tests/native_color_unit/CMakeLists.txt` | 测试脚手架 | 当开启 `ENABLE_ASAN_UBSAN=ON` 时追加 `-fno-optimize-sibling-calls -O1 -g`，确保获得精准无歧义的符号堆栈回溯。 |

### 三.1 Step 1 PC 三模式验收产出 (2026-11-30)

| 文件路径 / 项 | 模块类型 | 验收产出与验收期加固内容 |
| :--- | :--- | :--- |
| `tests/native_color_unit/test_identity_lut_accuracy.cpp` | 验收压测 | ISSUE-M1-02 全量用例：7 道门禁（网格节点位级精确性 / 10 万随机点 / 对角线+三四面体分界面靶向集 / 连续性与单调性扫描 / NaN-Inf 健壮性 / 非默认与退化 Domain / FP16 转换 65536 位型穷举回环+已知向量+单调性），固定随机种子可复现，退出码门禁化。 |
| `core/color/CMakeLists.txt` | 验收期加固 | MSVC 分支追加 `/utf-8`（修复 CP936 下 UTF-8 中文注释被吞换行引发的 C4819 与语法级联）、`/wd4324`（`alignas(16)/(64)` 填充属设计意图）、`/W3→/W4` 缓存层替换（消除 D9025 重叠告警）。 |
| `tests/native_color_unit/CMakeLists.txt` | 验收期加固 | 注册 `test_identity_lut_accuracy` 目标与 CTest 条目；同步应用 MSVC `/W4 /utf-8 /wd4324` 严格告警链。 |
| 验收环境 | 记录 | Windows 10 x64 + CMake 4.3.3 + Ninja + MSVC BuildTools (VS18, `VCToolsVersion=14.51.36231`) + Windows SDK 10.0.26100.0。 |

### 三.2 Step 2 产出与验收期加固清单 (2026-11-30)

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `core/color/mobius_align.h/.cpp` | 中灰对齐算子 | 1. **10 条官方 Log 曲线、34 个关键词**，按有界命中位置从左到右选输入曲线，同一位置优先长词。裸 `s1/s5/s9` 不充当松下型号证据；<br>2. **亚网格拐点探测**：无关键词的技术 LUT 与独立调用的逆向拐点探测使用 5 点中心差分和三点抛物线插值。创意 LUT 的解析结果保留默认中灰 0.4233；<br>3. **一维 Möbius 对齐** `MapVLogToTargetLogPivot` 保持两端点并固定 V-Log 中灰 0.4233（DR-002）。 |
| `core/color/cube_parser.h/.cpp` | 解析清洗 + 分类 | 1. **流式健壮解析**：CRLF 兼容、注释/TITLE 乱序关键字、1D/3D 双模式（1D 按 Adobe 官方布局 M 行×3 值解析并自动升维 33³ 线性插值）、DOMAIN_MIN/MAX 单值与三值写法、尺寸上限 [2,129] 防 OOM、256MB 文件上限、9 类错误码零异常零崩溃；<br>2. **入口通用编码归一化层**（三.4 评审修复）：UTF-8 BOM 剥离 / UTF-16 双端 BOM 转码 / 无 BOM 端序启发式推断 / 前导控制噪声剥离，不写死单一魔数；<br>3. **5 锚点特征嗅探分类器**：黑位亮度 / V-Log 与 709 中灰双锚点 / 中间调增益 G_mid / 高光软肩 G_hi / 50% 饱和度色度扩张率 R_chroma；判决 = 关键词命中（且无 `709 to ` 逆向标识）或三特征 AND（G_mid>1.45 ∧ G_hi<0.65 ∧ R_chroma>1.25）；<br>4. **解析完成即特征化**：自动回填 `detected_role` 与 `detected_mid_grey_pivot`。 |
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

### 三.5 Step 3 产出与验收实测（2026-12-01）

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `core/color/cst_transform.h/.cpp` | 色彩空间变换基元 | 1. **D65 色域矩阵**覆盖 BT.2020 / Rec.709 / V-Gamut / XYZ D65 全部 16 种组合；<br>2. **IDT 路径 A**由 BT.2408 漫反射白 0.75 导出 κ≈3.7741，幂微调固定 0.18 中灰；<br>3. **IDT 路径 B**对齐 BT.709 中灰，预计算 257 点对数软膝表，逐点高光计算使用 float32；<br>4. **10 条官方 Log 曲线**可从 V-Log 桥接；<br>5. **OKLab/OKLCh**使用有符号三阶 Householder 立方根和双精度解析逆。 |
| `tests/native_color_unit/test_idt_scene_linearization.cpp` | 验收测试 | G1～G7、G9 覆盖矩阵、IDT 和真实 33³ 四面体采样。PerfPreview 测量 21 轮正向烘焙中位数。 |
| `tests/native_color_unit/test_vlog_oklab_bridge.cpp` | 验收测试 | G8 验证 OKLab 往返。G10 检查 10 条曲线的 60 个独立曝光锚点。G11 核对全部 34 个关键词条目的 18% 中灰。 |

| 指导书 / 评审报告验收标准 | 门限 | 实测 | 结论 |
| :--- | :--- | :--- | :--- |
| **G1** 色域矩阵独立色度推导误差 | 元素差 $\le 2\times 10^{-6}$ | 实测最大元素差 $4.92\times 10^{-8}$，松下白皮书比对误差 $\le 10^{-6}$ | PASS ✅ |
| **G2** 路径 B 非中性色跨膝点 C2 连续性 | 中点差值 $\le 10^{-4}$ | 最差中点偏差 $1.79\times 10^{-7}$ | PASS ✅ |
| **G3** 8-bit 灰阶逐码 EV 上界 | $\le 0.15$ EV/码 (默认) | 默认 max_lin=2.0 时为 $0.0797$ EV/码；max_lin=4.0 时为 $0.1404$ EV/码 | PASS ✅ |
| **G4** 33³ 四面体采样保真度 | 中间调与高光 $\le 0.10$ EV | 灰轴和彩色对角线的最差亮度误差 $0.0509$ EV，暗部分开验收线性光和编码误差 | PASS ✅ |
| **G5** 路径 A / B 场景 18% 灰曝光一致性 | 绝对差 $< 10^{-4}$ | 实测差值 $2.98\times 10^{-8}$ | PASS ✅ |
| **G6** BT.2408 基准与覆写双模式 | 误差 $< 10^{-5}$ | E'=0.75 产出 1.0 (0 差)；E'=0.378259 产出 0.18 (0 差)；override=2.16 保持 0.18 | PASS ✅ |
| **G7** gamma_calib 保中灰锚点不变性 | 偏差 $< 10^{-5}$ | 扫描 [0.95, 1.05]，LinearToVLog 输出恒为 $0.423311$ (0 漂移) | PASS ✅ |
| **G8** OKLab [-0.5, 4.0]³ 往返 L1 误差 | $< 10^{-5}$ (撤销 1e-4 放宽) | 50,000 点全域实测最差 L1 为 $2.15\times 10^{-6} < 10^{-5}$；负通道误差 $2.6\times 10^{-8}$ | PASS ✅ |
| **G9** 标定参数全字段 NaN/Inf 混沌注入 | 0 NaN/Inf 泄漏 | 注入 NaN, ±Inf, 1e20 时输出 100% 有限且安全受限 | PASS ✅ |
| **G10** 相机 Log 桥接精度 | $< 0.001$ EV | 10 条曲线各对照 6 个曝光锚点，误差上界 $3.66\times 10^{-6}$ EV | PASS ✅ |
| **G11** kKnownLogPivotTable 白皮书一致性 | $< 10^{-4}$ | 全部 34 个关键词条目的最大偏差为 $4.30\times 10^{-5}$。F-Log 18% 中灰参考值为 0.459318 | PASS ✅ |
| **PerfPreview** 35,937 点正向烘焙 | Release-LTO 中位数 $< 1.0$ ms | i7-11850H 上 21 轮中位数为 0.840 ms。启用 AVX2/FMA 后为 0.468 ms | PASS ✅ |
| 构建（Debug / Release-LTO / ASan） | 源码编译 0 告警、0 错误 | Windows MSVC 下三模式各通过 5 个测试，ASan 无报告 | PASS ✅ |

> 本轮将 DR-006 初版的牛顿迭代更新为三阶 Householder，并收紧 G11 至 $10^{-4}$。见 [DECISIONS.md 的 DR-005 和 DR-006](doc/DECISIONS.md)。

### 三.6 Step 4 产出与验收实测（2026-12-01）

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `core/color/cst_transform.h/.cpp` | 补充光电基元 | 补齐 ITU-R BT.2100 正向 `HlgOetf`（供 V2.0 HDR HLG ODT 编码使用）。 |
| `core/color/color_science.h/.cpp` | LMT 四件套 + ODT | 1. **CIE CAT16 2D 白平衡矩阵预合成**（`PrecomputeCat16WbMatrix`，CIE 1976 $(u',v')$ 偏移 + Y 亮度归一化 + 跨空间等价）；<br>2. **OKLab 感知均匀混合与轻柔高光有理软肩**（`BlendOklab`、`ApplyGentleHighlightShoulder709` 含微弱向 Y 收敛）；<br>3. **红枫 CCT 双照度暗部暖偏解耦**（`ApplyDualIlluminantWarmDamp`，仅阻尼正向暖增量，冷调保真）；<br>4. **夹心式马氏距离肤色保护**（`ApplySandwichSkinProtection`，免 `atan2` 四阶余弦级数椭球过滤 + 无三角 `Sinc-SLERP` + `C_look`/反相 $\tau$ 平滑门控，见 DR-007）；<br>5. **H-K 减色法染料密度**（`ApplyHkSubtractiveDensity`，无三角向量点积 + 寄存器级 $c_{\text{sq}}^{-1/5}$ Halley + Padé `[3/3]` $\exp(-x)$）；<br>6. **可插拔三模式 ODT**（`ApplyPluggableOdt`：SDR 归白脱色 + 恒定色相色域压缩、HDR HLG 除 $\kappa$ 归一化直出、Pure V-Log 短路）及端到端单点评估入口。 |
| `tests/native_color_unit/test_color_science_lmt_odt.cpp` | Step 4 验收压测 | 7 道门禁（G1~G7）：CAT16 矩阵亮度/方向/跨色域不变量、全 IDT/ODT/Base 模式中性灰零偏色红线、HLG HDR 往返、有理软肩连续性、2800K 双照度暗部暖偏 30%~50% 衰减（含端到端 Look LUT）、0°~360° 与 $1e-4$/180° 反相连续性（G5.4/G5.5）、代数 H-K 对撞 double 参考（G6.7）、NaN/Inf 混沌注入防御及 33³ 吞吐基准。 |

| Step 4 验收项 | 门限 | 实测 | 结论 |
| :--- | :--- | :--- | :--- |
| 中性灰零偏色红线 (wb=0, 无色偏 LUT) | RGB 最大差值 $< 10^{-5}$ | 全模式最差通道差 $3.58\times 10^{-7}$；HLG HDR 往返误差 $1.19\times 10^{-7}$ | PASS ✅ |
| 2800K 双照度暗部暖偏解耦 | 相比 5500K 衰减 30%~50% | 算子级衰减 $39.23\%$；端到端暖调 Look LUT 衰减 $33.31\%$；高光保留 $99.46\%$ | PASS ✅ |
| 夹心式肤色保护连续性与对抗门禁 | C1 连续无跳变，$L_{\text{prot}}\equiv L_{\text{look}}$ | 0°~360° $L$ 漂移 $0$；$C_{\text{look}}=10^{-4}$ 跳变 $5.42\times 10^{-8}$；120° 满血保色 `0.0900`；180° 反相最大步差 $3.93\times 10^{-5}$ | PASS ✅ |
| H-K 密度 & 可插拔 ODT | 域内无损、域外保色相、代数精度 $<10^{-6}$ | 代数 H-K 对撞 double 误差 $1.29\times 10^{-7}$；V-Log 中灰 $0.423311$ | PASS ✅ |
| NaN/Inf 混沌防御 & 头文件纯净度 | 0 NaN 泄漏 / 0 平台头文件 | 全部输出有限；`cpp/color/` 零 NDK/EGL/GLES/Vulkan/hilog 引用 | PASS ✅ |
| 构建（Debug / Release-LTO / ASan） | 0 告警、0 错误 | Windows MSVC 下三模式（含 `RelWithDebInfo+ASan`）各通过全部 6 个测试套件，ASan 0 报告 | PASS ✅ |
| 33³ LMT+ODT 直算基准 (Step 5 提示) | Step 5 需 $< 1.2$ ms | 消除 Step 4 三角/`pow`/`exp` 后从 $7.280$ ms 降至 **$5.284$ ms**（剩余主要为逐点 `Rec709Oetf` 的 `std::pow`，待 Step 5 3KB L1 正逆查表消灭） | 待 Step 5 优化 |

> **Step 4 红蓝两轮对抗收口记录（2026-12-01，见 [DECISIONS.md DR-008](doc/DECISIONS.md)）**：
> - **F02（跨品牌 Base LUT 相机色域契约）**：`lut_types.h` 新增 `CameraGamutId`、`GamutDetectSource` 与 `base_input_gamut_override`；`mobius_align` 补齐显式色域关键词（含 `S-Gamut3.Cine`/`S-Gamut3`/`F-Gamut C`/`AWG3`/`AWG4`/`D-Gamut`/`BT.2020`）与曲线默认假设标记；`cst_transform` 补齐 CIE D65 相机色域矩阵与官方负线性值 toe 语义；`color_science` 新增 `ComputeBaseLogLookupCoordinate` 并在 Gate 8 对撞 10 套独立 CIE xy oracle（最差坐标误差 $3.49\times 10^{-8} < 10^{-5}$，`SG3.Cine` vs `SG3` 差 `0.0334`）。
> - **F01 + O05（V2.0 HDR 语义闭环 & BT.2020 压缩）**：解耦 `lin709_ref` 与 `has_valid_look` / `base_opacity=0`，新增 `IsRecipeCombinationSupported` 明确 V1.0 下 HDR 模式不支持直挂显示域 `[0,1]` Rec.709 Base/Look LUT；新增 `GamutCompressConstantHue2020`，Gate 9 验证 HDR 不透明度扫描偏差为 `0.00`、越界色点沿 BT.2020 等亮度射线压缩（`dY=3.73e-9`）。
> - **F03 & 门禁加固**：统一肤色保护窗与轻柔软肩为 $C^1$ 口径，同步更新 `color_science.h` 与 M1 指导书，并在 `G5.6` 增加步长减半归一化单侧一阶导数收敛检验；修正 `FastSincFromSq` 与 `GamutCompressConstantHue709` 注释及低层算子前置域说明；`test_idt_scene_linearization.cpp` 补全跨编译器 ASan 宏检测（`__SANITIZE_ADDRESS__` / `__has_feature(address_sanitizer)`）。
> - **登记为 Step 5 / M0 独立验证项**：Base/Look LUT 输出解码传函（`Rec709InverseOetf` vs 显示参考 `BT.1886 2.4`）需保持唯一统一线性光定义，待 M0 真机 24 色卡与人像实拍再补充验证。

### 三.7 Step 5 产出与验收实测（2026-12-02）

| 文件路径 | 模块类型 | 核心交付内容 |
| :--- | :--- | :--- |
| `core/color/simd_math.h` | 跨平台 SoA SIMD 内核 | `SimdFloat` 对齐 x86 AVX2 (8-wide)、AArch64 NEON (`__aarch64__`/`_M_ARM64` 隔离 ARMv7) 与标量 (4-wide)；零除法 `FastLog2`/`FastExp2`（入口 `[-126,127]` 防负移位翻转）/`FastRsqrt`/`FastSqrtPos`（AVX2 零输入自保护）、`FastPow08FromSqSoA` 自带 `1e-30f` 下界防溢出；零开方 Rec.709 8 阶 Chebyshev 解码与 6 阶编码/`exp(-x)`；标量统一 `std::rint`；AArch64 `float64x2_t` 双精度逆 OKLab 与 `vst4_u16` 零强转交织落盘，AVX2 `std::memcpy` 落盘。 |
| `core/color/lut_baker.h/.cpp` | 33³ 静态烘焙器 | `LutBaker33::Bake` 返回 `BakeStatus`；L1 分块叶子核架构 (`kTile = 256`，`OklabToLegal709FloatTile` / `OklabToLegalLinear709Tile` / `Encode709StoreTile` 降低寄存器溢写)；复用 `ParsedCubeLut::bake_sampling` 元数据缓存；主/副双槽与 `direct_look` 快路径 + `0.081` 接缝与 S-Log2/N-Log 趾部标量回退；两遍 128-bit 四面体顶点插值后转置；消除全局 `Rec709BakeTables` 动态初始化。 |
| `core/color/lut_types.h`、`cube_parser.cpp`、`color_science.h/.cpp` | 契约与清理 | `ParsedCubeLut` 缓存 `bake_sampling` 并在 `UpdateDomainInvSpan()` 失效刷新；移除 `Rec709BakeTables` 全局表并复用无除法 Rec.709 标量核。 |
| `tests/native_color_unit/test_scene_referred_idt_folding.cpp`、`test_baker_perf.cpp` | Step 5 验收压测 | 9 组接缝（含 `Base+Look cascade join`、S-Log2 过零、N-Log 趾部）、11 组场景逐点 ULP、DR-009 拆分 5 组 CIEDE2000 与 Sharma 34 样本校验、1000 轮固定 CPU 耗时与零堆分配/符号审计。 |

| Step 5 验收项 | 门限 | 实测 (Release AVX2+LTCG, i7-11850H) | 结论 |
| :--- | :--- | :--- | :--- |
| **接缝零跳变回归** (9 组单表+双表级联+趾部) | 0 ULP | 9/9 全部 **`0/0/0 ULP`**；Camera Log 近似最大编码误差 `1.19e-7` | PASS ✅ |
| **33³ 全节点逐点对照** (11 组场景) | 超 1 ULP 节点 = 0 | 11/11 全部 `outside one FP16 step = 0`（最大编码差 $\le 0.00024503$） | PASS ✅ |
| **DR-009 折叠精度与网格保真度** (5 组) | fold `< 0.05`；In-gamut `< 1.0`；Full-range $\le$ 理想+`0.05` | fold max = `0.01216`~`0.03736`；In-gamut max = `0.86623`；Full-range max = `1.26834` (FP64 grid `1.26777`) | PASS ✅ |
| **33³ 烘焙性能** (`no LUT` / `Log Base`) | `< 1.20 ms` | CTest：`no LUT` mean `0.577 ms` (P50 `0.530`, P99 `1.121`)；`Log Base` mean `0.663 ms` (P50 `0.579`, P99 `1.419`) | PASS ✅ |
| **33³ 双 LUT 烘焙性能门禁** (`100%` / `70%`) | mean `< 1.20 ms` | `dual LUT 100%` CTest mean **`0.931 ms`** (P50 `0.831`, P99 `1.939`)；`dual LUT 70%` CTest **`P50 1.098 ms`** / mean `1.326 ms` (P99 `3.880`) | 100% PASS ✅ / 70% 均值受抖动待复验 |
| **零堆分配与符号审计** | `allocations == 0`，无堆符号引用 | Debug `_CrtSetAllocHook` / Release `operator new` 计数均 `0`；`baker_allocation_audit` 符号检查 PASS | PASS ✅ |
| **三模式构建与头文件纯净度** | 0 编译告警 / 0 Sanitizer 错误 / 0 平台头文件 | Debug `10/10`、ASan `9/9`（0 报告）、Release `8/10`（两项耗时用例 `idt_scene_linearization` 与 `baker_perf` 受 2.50GHz/34% 负载长尾影响）；`core/color/` 0 平台头文件 | 正确性全绿 ✅ |

> **Step 5 红蓝终审加固说明（2026-12-02）**：完成 `simd_math.h` 7 项安全与 AArch64 NEON 加固（`#elif defined(__aarch64__) || defined(_M_ARM64)` 隔离 ARMv7、AVX2 `FastSqrtPos(0)` 掩码归零、`FastPow08FromSqSoA` 自带 `1e-30f` 下界且保留 `ApplyHkDensitySoA` 旁路 `FastRsqrt` 的 `1e-12f` 保护、`FastExp2`/`FastExp2Scalar` 夹紧 `[-126, 127]` 防负移位符号翻转、`std::rint` 取代 `std::nearbyint`、AArch64 `float64x2_t` 逆 OKLab、`vst4_u16` 与 `std::memcpy` 零强转落盘）。`test_baker_perf` 在代码拆分优化前闲置睿频下曾跑出 `dual LUT 100%` `0.900 ms` / `dual LUT 70%` `1.124 ms` 全过线；本轮最终代码反汇编确认零多余指令，当前均值波动来自笔记本 2.50GHz 基础频/34% 后台负载尾部毛刺（P50 仍为 `1.098 ms < 1.20 ms`），后续在真机 ARM64 独立复核吞吐。

---

## 四、 Step 1 遗留问题与待验收工作项 (Open Issues)

### ISSUE-M1-01: [已验收] PC 端 Debug / Release-LTO / ASan 构建与严格警告自检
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
- **描述**：`lut_types.h` 中的 7 个字段及其默认值
  - `gamma_calib = 1.0f`（待实拍灰卡确认是否需要微调至 $[0.95, 1.05]$）
  - `hlg_diffuse_white_signal = 0.75f`（BT.2408 漫反射白信号，默认导出 κ≈3.7741）
  - `kappa_override = 0.0f`（默认自动导出 κ，正值用于覆写）
  - `inv_s_contrast = 0.22f`（待 Tier B 降级分支与 10-bit 对比反差一致性）
  - `path_b_mid_grey_signal = 0.40900773f`（BT.709 编码的 18% 中灰）
  - `soft_knee_tk = 0.78f`（相对膝点）
  - `soft_knee_max_lin = 2.0f`（线性高光上限，可配置为 4.0f）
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

### ISSUE-M1-06: [已履约] strtof locale 依赖与 std::from_chars 现代化迁移
- **类型**：已知设计取舍闭环 (Resolved Trade-off)
- **背景**：Step 2 专家评审指出，原 ParseFloatToken 采用 strtof 直接受当前宿主 C locale 的十进制分隔符影响。若宿主进程（如 HarmonyOS 或测试端）曾执行 setlocale 到德法区域，会静默导致 .cube 小数点误判解析失败。
- **现代化选项**：C++17 std::from_chars 浮点重载——locale 无关、非抛出式零拷贝（删除 64 字节栈拷贝，提速 2~3 倍）。
- **状态**：CLOSED (IMPLEMENTED_AND_TESTED) (2026-12-01)
- **实现与验证**：MSVC 1924+ 和 libstdc++ 11+（构建日期 20210427 起）使用浮点 `std::from_chars`，libc++ 等标准库使用独立的 ASCII 十进制解析。Gate 9 对比两种转换的普通小数、科学计数法和舍入边界，并检查小数点和正号在德语数字区域设置下的解析。


## 五、M0 Batch 2 交接与 Batch 3（2026-12-04）

阶段口径以 DR-011 为准：M0 确认基本可行性，记录实测和风险，不做完整性能优化。第二轮与补测材料已提交；原始 JSON/PNG、SHA-256 和历史审核结论保持原样。

- [x] M0-B2-C01：2×2 坐标归约修复；64 组零误差，x420/420v 各 256 组双输出读回通过。
- [x] M0-B2-C02：诊断开启的 S/A/B 4K60 热切完整性，1756 帧均被校验，相关错误为 0。
- [x] M0-B2-C03：独立 PoC 3 603 帧，NaN/Inf/负值、量程/低位违例为 0，直方图与红晕上限通过。
- [ ] M0-F01 → M1/M2：Bake <1.2 ms；当前补测 P50 2.772/4.821/4.627 ms，保留原配方和构建选项。
- [ ] M0-F02 → M2：核准逐 Pass GPU 计时，优化双输出；当前纯 GPU P50 7.026/11.168/6.875 ms，未达目标但不阻塞 M0。
- [ ] M0-F03 → M2：在途缓冲与 LUT 槽位竞争；补测在途丢帧 12/18/16，更新跳过 20/31/48，诊断负载与生产负载分开比较。
- [ ] M0-F04 → M2/M4：HLG/8-bit 对拍、零红晕参考、UV 相位/预览颗粒及最终标定。
- [ ] M0-B3-P05：8 秒轻睡眠、45 秒深睡眠、100 次快速唤醒探针；真实/模拟热状态、约 30 Hz 预览及 SDR/EDR 边界记录。需要真机证据。
- [ ] M0-B3-P06：VT 编码池 Metal 写入、关键首帧、同源音频 PTS、HEVC Main10/Main 与支持设备 ProRes 的真实 MOV；文件标签/方向与回放。需要真机证据。
- [x] M0-B3-CI：Batch 3 构建 [#24](https://github.com/jasonxuan12345/Halation65/actions/runs/47333029278) 的 M1 ARM64 regression 和 iOS M0 unsigned IPA 两个 Job 全绿，提交 `4f5361d`；最终补强提交仍须双绿后交付。CI 不代替真机放行。

证据：[第二轮](tests/m0/batch2_2nd/m0_batch2_review.json)、[补测](tests/m0/batch2_2nd_supplement/m0_batch2_review.json)。

Batch 3 最小包已实现手动/自动睡眠、交替 100 次快速唤醒、约 32 ms 热策略轮询、显示回调区间采样、VT 真实源池写入与 HEVC/可选 ProRes MOV、同源麦克风音频、首帧/时间戳和文件首帧解码检查。上述 P05/P06 复选框保持待真机验证。操作见 [Batch 3 真机验证](ios/App/M0Harness/Batch3-真机验证.md)；文件核验工具为 `tests/m0/verify_batch3_movie.py`，4 项解析器测试纳入 ARM64 Job。

## 六、M2 Step 1（2026-12-05）

- [x] 复用 M0 三槽/桥接底座，补齐 Uniform 全字段编译断言、LUT 对齐契约、双平面映射及输出池审计；M1 核心无修改。
- [x] Windows Debug / Release 三槽与 ABI 各 2/2 PASS；10,000 次完整 LUT 大小载荷发布，延迟读取校验零撕裂。
- [x] 测试 App 增加独立的 500Hz / 120Hz、10,000 次专项入口与原始 JSON 导出；分别报告完整性、样本数、抖动和实测频率。
- [x] Apple Silicon CI：`85bd38a` 的 [Actions #27](https://github.com/jasonxuan12345/Halation65/actions/runs/47469806522) 双绿，iOS arm64 Release 零告警编译/IPA 打包及 ARM64 回归通过。
- [x] 真机 `85bd38a`：ABI、x420/420v GPU 预检、10,000 次发布与校验通过；错误/撕裂/跳过均 0，交换抖动 `0.0129167 ms < 0.02 ms`。
- [ ] 严格频率门禁未通过：实测 `499.8935287 / 119.9991890 Hz`，原始报告 `passed=false` 保留；频率边界项处理后再作整体放行。

实现差异、复跑命令、真机操作及判定口径见 [M2 Step 1 开发与验证记录](<doc/record/M2/M2-Step1开发与验证记录.md>)。

## 七、M2 Step 2（2026-12-05）

- [x] 复用物理单摄与 S/A/B 路由，补齐 UHD/standard 防抖校验、自动 HDR 关闭及相同配置复用。
- [x] 60fps 下 8s 静止隔帧轻睡眠、45s/朝下深睡眠、唤醒前控制钳位与第二帧呈现/120ms 揭幕已接入。
- [x] 新增 MetalRenderer 三帧非阻塞准入、纯 Swift 状态机回归、50 次深睡眠循环与 Step 2 JSON 报告。
- [x] `983c3f8` 的 [Actions #29](https://github.com/jasonxuan12345/Halation65/actions/runs/47474696235) 双绿：iOS arm64 Release 零告警编译/IPA 打包、新增 37 项检查、三槽/ABI 2/2 与 ARM64 回归 9/9 通过。
- [x] 真机 S/B 两档：物理 UHD60 路由、8s/45s 睡眠、各 52/52 次深唤醒及第二帧门控通过；用户确认无亮度闪烁、黑白帧或明显对焦重搜。
- [ ] 性能后续：B 唤醒最长 2.743s；采集 OutOfBuffers S/B=387/353，在途丢帧=54/74。保留原始计数，后续分阶段定位。

操作与实现边界见 [M2 Step 2 开发与验证记录](<doc/record/M2/M2-Step2开发与验证记录.md>)。Step 1 频率边界待办继续保留。

## 八、M2 Step 3（2026-12-05）

- [x] 复用三级 Private 金字塔和双域统计，提取统一 Pass 0 编码路径，保证每编码帧更新。
- [x] 直方图帧覆盖全部 UHD 像素；修复 GPU 完成前读回风险，槽位读回绑定帧租约；CPU 百分位采用 nearest-rank 与 UInt64 总量。
- [x] 加入独立排序参考回归、15 个 UHD 合成场景、全金字塔数值审计、plain 帧新鲜性及六组独立 GPU 基准和亮场报告入口。
- [x] `873bdf6` 的 [Actions #31](https://github.com/jasonxuan12345/Halation65/actions/runs/47481195622) 双绿：iOS arm64 Release 零告警编译/IPA 打包、直方图 266 项、Step 2 37 项、三槽/ABI 2/2 与 M1 ARM64 9/9 通过。
- [x] 真机 `873bdf6` 合成 15/15：最大 P99 误差 0.0016115904，13,176,000 个有效分量非有限值/范围违规为 0；plain 零共享内存及更新检查通过。
- [x] S/B 亮场数值审计 602/602、588/588 帧通过；无 NaN/Inf/负值或 GPU/映射/格式/直方图错误；B 在途丢帧 13 次保留。
- [ ] Pass 0 性能未通过：六组 max 均 >=0.45ms；直方图开启 S/A/B mean=0.672250/0.697387/0.607069ms，需优化复测，Step 3 整体未验收。
- [ ] 指导书要求的 Metal System Trace / Xcode GPU Frame Capture 证据未提供；当前以独立 Command Buffer 基准及数值审计记录结果。

实现差异、计时口径与操作见 [M2 Step 3 开发与验证记录](<doc/record/M2/M2-Step3开发与验证记录.md>)。


### Step 3 整包诊断（定位中）

- [x] 原实现与四个候选同包：90 项完整 4K 正确性、54 组白场/斜坡/噪声对照；保存每次 GPU 耗时、完整 bins、输出散列和热状态。
- [x] 分阶段诊断单独采样，成对 CPU/GPU 时钟校准，记录清零、A/B/C 及间隙；正式门禁保持无 counter 的严格 <0.45ms。
- [x] `9c751f9` 的 Actions #33 双绿：iOS arm64 Release 零告警、IPA 打包、Step 3 281/281、Step 2 37/37、三槽/ABI 2/2、M1 ARM64 9/9 和 MOV 4/4 通过。
- [x] `9c751f9` 真机整包采集完成：90/90 正确性，54 组 ×120 个正式耗时，54 组 ×24 个阶段采样；离线 bins/CDF/分布/时钟校准重算吻合。
- [ ] 性能未全部达标：plain 9/9；直方图 baseline/runLength/banked 各 0/9，cooperative 2/9，cooperativeRunLength 5/9。S/A 斜坡与噪声仍需优化，候选未推广。
- [ ] 基线可比性修正：新 baseline 白场直方图比旧包慢 1.79–2.92 倍；诊断重构改变循环/边界检查且采样顺序不同，后续需原样旧内核同包控制，不能把跨包差值当作优化收益。

操作见 [M2 Step 3 整包诊断与取数](<doc/record/M2/M2-Step3整包诊断与取数.md>)。


专家交接：问题、约束口径、两轮数据、基线可比性缺口与专家待答问题见 [M2 Step 3 专家问题说明](<doc/record/M2/M2-Step3专家问题说明.md>)；离线交接包位于 `tests/m2/step3_expert_handoff/M2-Step3专家咨询材料.zip`，含两版精确源码、原始报告、差异和 SHA-256 清单。


### Step 3 专家方案验证包（2026-12-05）

- [x] 诊断五策略：orig_873 / cooperative / gather 1-bank / gather 4-bank / split concurrent；90 项精度、54 组主基准、6 组新旧锚点、36 组并发控制、45 组 3:1 稳态流及54组阶段诊断。生产默认保持 legacy baseline。
- [x] 明确槽租约、360/120 样本数与双口径标志；输出 PSO 属性及真实 counter 能力；顶层显式区分 orig 锚点和生产验收。
- [x] `97b3715` Actions #34 双绿：iOS arm64 Release 零告警/IPA、Step3 1570/1570、源码锚点5/5、Step2 37/37、三槽/ABI 2/2、M1 ARM64 9/9、MOV 4/4。
- [x] 修复版 `a308489` 真机全流程完成：90项全桶/散列、45组稳态流和54组阶段采集完整；见后续复核。
- [ ] 最终生产实采、System Trace与统一性能验收仍未完成。

下载与一次点击取数见 [M2 Step3 专家方案验证包](<doc/record/M2/M2-Step3专家方案验证包.md>)。


### Step3 稳态流闪退修复（2026-12-05）

- [x] 用户崩溃日志确认 stream 收尾信号量被取到0后释放，触发 libdispatch SIGTRAP；修复 drain 等待后恢复3个许可，不改GPU算法与阈值。
- [x] `a308489` 的 Actions #35 双绿；旧错误在 macOS 子进程成功复现，修复回归及 Step3 1586/1586、源码锚点5/5、Step2 37/37、三槽/ABI 2/2、M1 ARM64 9/9、MOV 4/4通过；iOS arm64 Release零告警打包。
- [x] 增加独立 progress JSON，保留启动与测试阶段，避免异常退出无诊断线索。
- [x] 修复版 A19 Pro 完整回传：进度 COMPLETED，90/90 正确性、45/45 稳态流及最终 bins、54/54 阶段采集通过；GPU/租约错误0，收尾闪退本轮未复现。
- [ ] 性能未整体验收：gather单/四桶隔离严格各8/9、建议统计口径各9/9；饱和稳态流S/A全部hist失败，GPU command区间存在重叠，需明确与真实Pass0计时的关系。

当前IPA及取数见 [专家方案验证包](<doc/record/M2/M2-Step3专家方案验证包.md>)，崩溃技术摘录见 `tests/m2/step3_crash_review.json`。


本轮33,120个正式样本、新旧内核同包退化对照、split串/并发与稳态区间复核见 [专家方案真机复核与后续问题](<doc/record/M2/M2-Step3专家方案真机复核与后续问题.md>)，派生数据 `tests/m2/step3_expert_validation_review.json`。


### Step3 条件放行与 Step4（2026-12-05，当前状态）

- [x] 用户批准单桶gather作为唯一生产实现；历史90/90、严格8/9及S白场下标111原样保留，见 [条件放行记录](<doc/record/M2/M2-Step3条件放行记录.md>)。
- [x] Step4实现quad寄存器双输出/三静态模式、感知域逆LTM、焦距呼吸和闭开区间R2；同包加入数值与真实HEVC审计入口。
- [x] `c12d2c8` Actions #40 双绿：iOS arm64 Release `-Werror`零告警、IPA；Step3 1585/源码锚点6/历史90项证据，Step4相位焦距2,000,028项、Step2 37、三槽/ABI 2、M1 9、MOV 4通过。
- [x] Step4真机数值通过：Pass0 18/18、Pass1三档合成/quad写出；3,003帧审计与768,768编码采样点0违规，S/A/B三段MOV共3,776帧完整解码通过；用户反馈无切换跳变、主观略偏好IDLE。
- [ ] Step4性能未关闭：最新实录CommandBuffer均值S/A/B为7.485/7.141/7.175ms；15个去重窗口保留32次在途丢帧，分段计时存在区间归属异常。Trace/SLC及Step3正式结项挂到Step6，见 [Step4真机复核记录](<doc/record/M2/M2-Step4真机复核记录.md>)。

### Step5 实现与 CI（2026-12-05，待真机验收）

- [x] 补齐 Pass2 单采样、无分支旋转/片门、静态 Assist LUT、浮点 EDR 输出、1.5秒软肩/暗场过渡及10-bit抖动。
- [x] fair 4K60 REC 奇数帧 NoPreviewWrite、不取 drawable/不编码 Pass2，偶数帧 `afterMinimumDuration(0.032)`；ProMotion 24/30/30 提示与工程开关；格式变更只允许停采集排空后执行。
- [x] 加入并通过144,013项策略回归；432组生产PSO GPU数值检查、平场抖动审计、独立Pass2基准和两轮10分钟真实HEVC/显示节奏取数已执行，结果见后续复核。
- [x] 本地源码/YAML/diff检查及历史Pass0锚点/证据复核通过；16,843,009个CPU数值样本与1,048,576组抖动范围检查通过，不能替代Metal编译或真机。
- [x] 用户授权后已发布新分支 `codex/ios-m2-step5`；代码 `a462f67` 的 [Actions #43](https://github.com/jasonxuan12345/Halation65/actions/runs/47513408584) 双绿：iOS arm64 Release Swift/C++/Metal零告警与IPA；Step5 144,013、Step4 2,000,028、Step3 1,585/锚点6、Step2 37、三槽/ABI 2、M1 9、MOV 4通过。
- [x] 真机432/432数值、平场抖动、高光保留与奇数帧门控通过；SDR/EDR各完成600秒，两个MOV的轻量元数据/样本数匹配。用户报告无异常、全程静置；未全量解码9GB视频。
- [ ] 性能/节奏未通过：独立Pass2 Command均值0.519/0.558ms，真实整条Command均值11.477/11.263ms；SDR最长呈现间隔150ms、在途丢帧1009，EDR 18013次呈现提交仅8282次正值时间、在途丢帧35。持续59.94输入、EDR 2→1过渡与Trace/OLED待补。见 [Step5真机复核记录](<doc/record/M2/M2-Step5真机复核记录.md>)。
- [x] `0fe0e5c`短测诊断包Actions #44双绿；30秒真机912/912上屏回调均为正值、即时/延后读数一致、61次可见性全为1，在途丢帧0。旧漏记未复现，未证明十分钟修复；仍有7次采集丢帧和150ms尖峰。详见 [短时呈现诊断](<doc/record/M2/M2-Step5短时呈现诊断.md>)。

### Step6 集成套件与门禁（2026-12-05，自动功能通过，正式门禁未闭环）

- [x] 补齐全量配方/双LUT加载与双轴WB桥接、三频段值接口、wrapper存活计数与footprint代理；M1核心未改。
- [x] 一键三轨4K60/forceTierBMock、Mock编码池完成后审计、120Hz配方与光学压力、50轮IDLE↔REC、50次深睡眠与补足10,000个GPU完成帧；不生成MOV，增量保存报告/进度。
- [x] `32c39c2` 的 [Actions #49](https://github.com/jasonxuan12345/Halation65/actions/runs/47522640211) 双绿：iOS Release与设备XCTest构建零告警、IPA；Step6 20项门禁策略和39项原生桥接执行通过，原Step2–5、三槽/ABI、M1、MOV回归通过。
- [x] 真机一键套件COMPLETED、自动功能检查通过：三轨4K60/forceB、合成18/3/432项、10,124个窗口完成帧；6,317帧审计/1,617,152编码采样点0违规，近120Hz三轨通过，50轮切换和50次唤醒成功，排空wrapper0，恢复正常。
- [ ] 正式门禁未闭环：REC Mock Command均值S/A/B=7.406/7.181/7.061ms，高于5ms；窗口丢帧24/1，末测量累计丢帧367/3，均保留。XCTest物理执行、Trace/SLC、Allocations/Leaks、观感/真实睡眠阈值、功耗与Resolve对照未签字。见 [Step6真机复核记录](<doc/record/M2/M2-Step6真机复核记录.md>)。

## 九、M3 Step 1（2026-12-06）

- [x] 两级 C++17 音频限幅、Int16/Float32 双布局、原子电平快照及 C ABI 32×32 KiB 无锁池；M1 核心无修改。
- [x] 独立有界 IOSurface 池、HEVC Main10/Main 预热与 1-1-1、单次 -12903 重建重试、M4 速度提示/码率回退接口。
- [x] Windows Debug / Release / ASan 各 3/3；DSP 2,590 项检查、THD 约 0.103%、热分配 0，80,000 次并发租约及延迟销毁通过。
- [x] App 一键验证两档六帧池、四组 4K30/60 编码和真实无效会话重建；设备 XCTest 纳入现有构建，云端增加 ARM64 Debug / Release / ASan Job。
- [x] 首版代码 `f3658f6` 的 [Actions #62](https://github.com/jasonxuan12345/Halation65/actions/runs/47614415943) 三 Job 全绿：ARM64 音频三配置各 3/3、既有 M1/M2 回归、iOS Release 与设备 XCTest 零告警编译、IPA 打包通过；本地 IPA 提交/架构/优化与 ZIP 检查通过。
- [x] 首轮 iPhone18,2 / iOS27.3 真机：x420/420v 六帧池全部通过；后台通知和停稳门控成立，Flush footprint 下降 47.5156 MiB。返回可自动唤醒，已修正操作说明。
- [x] `0e81115` 的 [Actions #63](https://github.com/jasonxuan12345/Halation65/actions/runs/47616157747) 三 Job 全绿：新增生产 Sink 故障回归 482 项，回调/排空失效保留原缓冲/PTS、强制 IDR 单次重试；原音频三配置、M1/M2 回归与 iOS/XCTest 编译通过，修复 IPA 已校验。
- [x] `0e81115` 修复版真机复测：10/8-bit × 4K30/60 四组均为 2 帧、generation 1→2、恢复 IDR、PTS=[0,1/fps]、排空租约0、错误0，硬编/709/解码顺序及属性状态通过；双档六帧池全部通过。独立逐字段复核与此前后台 47.5156 MiB 回落、DSP 证据共同满足指导书单步标准，**Step 1 验收通过**。原始更新报告 `tests/m3/step1/m3_step1_report_update.json`，派生复核 `tests/m3/step1_update_review.json`。
- [ ] 后续 M3 门禁：Step 2 GPU→VT 零拷贝/色度 VUI 实证，设备 XCTest/Instruments 归属，Step 3–5 音频/Writer/长录同步和混沌验证仍按原计划执行。

实现、API 差异与真机操作见 [M3 Step1 开发与验证记录](<doc/record/M3/M3-Step1开发与验证记录.md>)。

## 十、M3 Step 2（2026-12-06，开发与CI完成，待真机门禁）

- [x] 实采 Pass0/Pass1 直写 Step1 独立六帧池；原子 writerPending>=6 / 池满降为预览；GPU完成只派发编码队列，持续IDR在成功回调后清零；双队列异步排空和诊断Passthrough MOV已接入。
- [x] 末端编码传递/矩阵/Center归约/量化float化，8-bit量化TPDF；Function Constant 9提供32×8 / 30×8有效输出、1KiB半精度色度共享内存的Left六抽头，含Apron写保护、边界钳位与真实2×2预览quad映射。四向物理朝向tkhd开录锁定，SDR层查询itur_709。
- [x] `60ab621` [Actions #65](https://github.com/jasonxuan12345/Halation65/actions/runs/47619101698) 三Job全绿：新增32,522项策略、原子门控与80,000并发租约、MOV核验7项，Step1 482项及DSP三配置、M1/M2回归通过；iOS/Metal/XCTest零告警编译与IPA通过，本地包标识/架构/优化/ZIP已核验。
- [x] 一键生成四个全UHD GPU验证case及10/8-bit两段4K60实录，每段注入一次首GPU失败与1秒pending=8背压；提供Center/Left选择及ffprobe/tkhd/包PTS/全量解码核验工具。
- [x] `60ab621`真机GPU四case通过：49,766,400个Y/UV分量0误差、Left写次数0违规、共享0/1024字节；两段232/234帧首GPU故障注入后的IDR/交接/Writer排空通过。
- [x] MOV原子+ffprobe+trace_headers：双档Main10/Main、原生UHD、1-1-1、Center VUI、首VCL NAL20真IDR、portrait tkhd、包数/严格PTS/DTS一致；全部232/234帧完整解码0错误。最大背压间隔1.0833/1.0667s；142/139编码前丢帧和额外间隔原样保留，普通4K60零丢帧未证。
- [x] 用户确认无花屏/马赛克/方向异常；中间卡顿跳变定位为2.0667→3.1500/3.1333s，符合测试在第2至3秒主动pending=8、丢原始帧的注入。其余短间隔继续单独保留，不签署普通录像零掉帧或全程流畅。
- [ ] Instruments零VTPixelTransferSession/额外像素复制受环境限制待补：用户确认只有Windows，没有Mac；本轮手机测试和回放反馈已完成。当前仅证明Center VUI保留，未取得零转换实证或门禁豁免，Step2尚未整体验收。见 [Step2真机复核记录](<doc/record/M3/M3-Step2真机复核记录.md>)。

实现范围、验证命令与手机操作见 [M3 Step2 开发与验证记录](<doc/record/M3/M3-Step2开发与验证记录.md>)。

## 十一、M3 Step 3（2026-12-06，阶段完成，保留后续验证项）

- [x] 关闭采集会话自动音频配置，预览期挂载已授权的内置单麦；measurement/A2DP/48kHz/10ms请求，实际 ASBD 原子快照及冷启动兜底；无权限显示静音录制并跳过 AAC/心跳。
- [x] 原生独立采集队列借用系统只读 PCM，单次限幅/规范化写入32×32KiB块池；CMBlockBuffer强引用保活/创建失败回滚/池满及超大包回退；SPSC32和严格小于100KiB的首帧微队列、ceil样本裁剪、Mono160kbps动态 AAC 与显式布局。
- [x] 每次开录重置心跳，独立500ms健康检查处理1.5s停流；输出变化保留内置麦不断录，真实输入丢失/中断开始/媒体服务重置请求封包。手机提供标准/PAD/停流/静音测试入口，4K30诊断MOV无Step2的人为pending=8停顿。
- [x] Windows Debug/Release/ASan各3/3，DSP2,602项、四种PCM规范化零分配、80,000并发租约；MOV核验工具4项反例测试通过。
- [x] `50da78b` 的 [Actions #71](https://github.com/jasonxuan12345/Halation65/actions/runs/47625053033) 三Job全绿：ARM64音频三配置、1,978项真实CoreMedia/原生PCM/ASan及50轮owner生命周期、真实AAC-LC Mono48kHz160kbps封装通过，M1/M2回归及iOS/Metal/XCTest编译零告警通过；本地IPA提交/架构/优化/ZIP校验通过。
- [x] 真机四组JSON/MOV配对齐全、手机检查及外部全音视频解码通过，共3,019视频帧。标准/PAD三段音轨为AAC-LC/48kHz/Mono，实时invalid/overflow/fallback增量均0，排空全32槽；50次完整管线生命周期liveOwnerDelta=0。用户确认本次听感无破音/抽吸/中断、录制中戴摘AirPods，标准片输出Speaker→A2DP但内置后麦保持、不停录。
- [x] 停流片7.7秒以audioHeartbeat1.5s结束并可播；真实permission=denied时静音片31.1秒、无音轨/回调且正常封包。用户确认关闭麦权限，但该片test=videoOnly同时强制静音，尚未隔离自动降级。
- [x] 补回独立标准档denied报告及MOV：forceVideoOnly=false时仍自动静音，929帧/30.966667秒，无音轨/回调/AAC设置，配置次数不变且正常按时长结束；完整解码通过。五组共3,948视频帧全部通过，无需为当前五组再重录。
- [ ] 三段trimmedPackets=0，真实跨界裁剪未触发，保留合成通过与实际未测的区别。Instruments Leaks/UAF、Step2零转换门禁仍待补，独立街头高声压标定未单独确认。正式分片/后台预算/SIGKILL恢复及长录同步属于Step4/5。详见 [Step3真机复核记录](<doc/record/M3/M3-Step3真机复核记录.md>)。

Step3本轮开发、CI及五组真机验证已收尾（COMPLETE_WITH_FOLLOWUPS），无需用户重录；上述未测项保留跟踪，不计为实测PASS。

交付包、实现范围与 Windows 手机操作见 [M3 Step3 开发与验证记录](<doc/record/M3/M3-Step3开发与验证记录.md>)；机器可读核验 `tests/m3/step3_ci_review.json`。

## 十二、M3 Step4（2026-12-06，阶段完成，保留后续验证项）

- [x] 独立lifecycle/writer队列及UUID状态机，waitingFirstIDR/recording/waitingNextIDR/finalizing/idle，重复停录合并；同步音视频阻断、CPU提交fence、捕获/渲染屏障、GPU100ms/后台50ms检查、VT排空、FIFO封口、lifecycle finishWriting、idle与Photos IPC拆开。
- [x] 首IDR才创建Writer，10秒MOV分片、PendingRecordings排除备份、实际可用空间2GB/1Hz与音频1.5秒/500ms看门狗；30帧/6MiB编码后溢出以完整GoP恢复，明确记录损失并使零尾帧验收失败。
- [x] 活跃/检查/入库文件强互斥；Photos shouldMoveFile成功才清理，拒绝/失败保留，0字节孤片清理而非零坏片保留。诊断导出使用独立inode的APFS克隆，避免硬链接被Photos拒绝；后台预算到期不回锁收尾队列。
- [x] macOS共享后端ASan：10,000状态/幂等轮次、1,000提交竞争、真实磁盘容量/边界、30×0.3秒真实Writer/270尾帧、NO_IDR惰性文件、真实SIGKILL恢复20秒分片、互斥扫描/保留/克隆/成功后清理通过。Windows门控1/1及MOV核验15项通过。
- [x] 手机提供30次极速启停（每轮8个重复停录）+NO_IDR、25秒实录、音频停流、模拟低空间、25秒后显式崩溃及扫描导出入口；inactive阶段不提前恢复Metal，音频健康快照按录制代次隔离。
- [x] `79af8ba` [Actions #80](https://github.com/jasonxuan12345/Halation65/actions/runs/47632401123) 三Job全绿；iOS/Metal/设备XCTest编译零告警、原音频三配置与M1/M2回归通过。IPA包内提交/arm64/O3/ThinLTO/相册权限说明/无签名/ZIP已核验，清单见`tests/m3/step4_ci_review.json`。
- [x] 真机基础：30轮有声极速启停+NO_IDR，每轮8个重复停录检查通过；极速收尾最大67.181875ms、NO_IDR2.609958ms、普通录制202.012333ms，全部<400ms，GPU100ms内排空、七步齐全、编码/封装尾帧一致且0GoP丢弃/Writer错误。31个MOV共1,051视频帧全音视频解码通过，用户确认无闪退、相册及回放正常；30个短片imported事件齐全，长片完成事件晚于报告快照但用户确认可见。
- [x] 第二轮看门狗：停流241帧/8.1秒以audioHeartbeat1.5s终止，收尾151.554833ms；模拟低空间208帧/7秒以insufficientStorage终止，收尾184.417584ms。两片全音视频449帧解码通过、GPU100ms内排空、七步完整、尾帧计数一致及0Writer错误/GoP丢弃；用户确认两片自动入相册且回放正常。模拟输入不等同真实磁盘填满。派生数据`tests/m3/step4_second_review.json`。
- [x] 第三轮切后台：UIApplicationWillResignActiveNotification触发，154.247167ms安全收尾、GPU100ms内排空、七步完整；179帧尾帧计数一致，全音视频解码通过，目标片imported事件及空pending列表成立，用户确认返回后的保存/相册回放/预览恢复正常。派生数据`tests/m3/step4_background_review.json`。
- [x] 闹钟/来电按用户明确指示“直接记录pass”记为PASS（用户指定验收）；未进行两项独立JSON/MOV或时延复核，不补造数据。记录`tests/m3/step4_interruption_acceptance.json`。
- [x] App异常退出及冷启动录像恢复按用户明确指示记为PASS（用户指定验收），无需继续真机故障注入；未独立复核真机恢复报告/MOV，不补写恢复时长。记录`tests/m3/step4_recovery_acceptance.json`。此项针对App进程退出，不是手机系统崩溃。
- [ ] 普通及后续录像开头有100–133.333ms PTS间隔，保留为前端接收/采集观测，不宣称全链路零丢帧。完成长片无moof不能代替未完成分片恢复实证，真实磁盘压力未测；Step2/3未关闭项原样保留。详见 [Step4真机复核记录](<doc/record/M3/M3-Step4真机复核记录.md>)。

Step4本轮开发、CI及已回传真机验证已收尾（COMPLETE_WITH_FOLLOWUPS）；闹钟/来电/App异常退出恢复按用户指定验收为PASS。真实磁盘压力与启动阶段PTS间隔保留为后续验证项，不计为实测PASS，不宣称全链路零丢帧。

实现与手机操作见 [M3 Step4 开发与验证记录](<doc/record/M3/M3-Step4开发与验证记录.md>)。

## 十三、M3 Step5（2026-12-06，本轮完成，剩余项用户指定验收PASS）

- [x] 当前物理方向10/8-bit各6秒、4K60有声1200秒VFR、25秒M4活跃降载、真实低空间及1.2GB移动入库入口；UUID报告、10秒进度和有界PTS/样本/footprint/热状态摘要。沿用Step4生产协调器，既有用户指定验收不重开。
- [x] 修复目标编码位深与输入IDT耦合：Pass1 FC10/PSO及诊断按目标纹理选择量化、8-bit末端TPDF；同源输入双档对照和四组交叉位深UHD/Left GPU校验入口。M1核心零改动。
- [x] 长录按媒体PTS至少1200秒结束，39次250ms编码前背压保留VFR原始时钟；M4记录真实setter/码率与峰值限流状态、回读、同代次和启用/恢复前后输出，-12900必须0.75码率兜底。首帧裁剪、独立光声相位与绝对初相分开核验，缺失证据不放行。
- [x] `553a894` [Actions #82](https://github.com/jasonxuan12345/Halation65/actions/runs/47638879828) 三Job全绿：音频三配置各3/3、Sink485项、几何32,522项、Python30项、20分钟样本时钟10项及既有M1/M2/Writer/SIGKILL回归通过；iOS/Metal/设备XCTest零告警编译与IPA打包完成。M1原生Job的10条既有告警保留，不能称全部Job零告警。
- [x] Windows DSP三配置/原子门控/Uniform ABI/源码锚点通过；新工具以历史MOV和合成报告适配验证466帧全解码及缺少四方向证据时不误通过，仅计工具验证。IPA提交/arm64/O3/ThinLTO/Metal库/权限/无签名/ZIP及artifact哈希已核验，详见`tests/m3/step5_ci_review.json`。
- [x] 用户明确指示“直接全部pass”：余倒竖屏/横屏左/横屏右双档、跨播放器观感、20分钟VFR及三项同步、1.2GB真实低空间移动入库/2GB看门狗均记PASS（用户指定验收）。未新增这些场景的独立实测，测量值不补写；M4和竖屏/首帧保留已有实测PASS。记录`tests/m3/step5_user_acceptance.json`。
- [ ] 历史证据边界：Step2/3/4保留项、Instruments零隐式转换/零泄漏及设备XCTest物理执行未新增实测，原状态保留；Step5本轮已按用户指定验收完成，无需本轮继续录制，不将指定PASS写成全M3独立实测通过。

安装包、手机操作、Windows核验与证据格式见 [M3 Step5 开发与验证记录](<doc/record/M3/M3-Step5开发与验证记录.md>)。

### Step5 首轮M4真机失败及修复（2026-12-06）

- [x] `tests/m3/step5/1/`原始报告定位`tooManyPendingFrames/mediaError`，4.8165秒提前封包，M4第5秒接口尚未执行；193.788583ms收尾、七步完整，218帧全音视频解码通过。旧VT计数在实际接收前递增，不能把219/218之差直接当作已编码尾帧丢失。报告原`INTERRUPTED`按媒体失败保留，摘要`tests/m3/step5_first_review.json`。
- [x] 修复渲染前及最终编码串行队列的容量检查，满六项只丢未送VT的原始帧，保持六项上限；实际接收后才计VT提交，新增原帧拒绝/峰值/有限诊断，媒体错误显示FAILED。核验器适配真实MOV时间基、明确AAC-LC MIME及声明priming，原失败片仍判失败。
- [x] `bc3f9df` [Actions #84](https://github.com/jasonxuan12345/Halation65/actions/runs/47640567853) 三Job全绿：Sink4,090项含100轮饱和恢复/700输出/300编码前拒绝、Python33项及原媒体/M1/M2回归通过，iOS/Metal/设备XCTest零告警编译；修复IPA提交/arm64/O3/ThinLTO/Metal库/权限/无签名/ZIP已核验。此前#83新增测试签名编译错误已修正，未记为通过。清单`tests/m3/step5_admission_fix_ci_review.json`。
- [x] 第二轮`tests/m3/step5/2/`的`bc3f9df`真机M4与满载修复通过：25.0682秒/1,075帧全解码、201.65ms收尾，启用/恢复status0且同generation1、输出222→659→1075、0媒体错误。423次编码前丢帧、首音频晚55.744182ms及trim0原样保留，不证明吞吐提升、零丢帧或长录同步。摘要`tests/m3/step5_second_review.json`。

### Step5 首帧偏黑（2026-12-06，第三轮竖屏双档真机通过）

- [x] 用户第二轮整体回放正常，但相册首帧偏暗；MOV直接解码确认首帧Y均值86.9069、第二帧265.984、第三帧0.15秒440.173，此后相近场景约440。实际视频含启动瞬态，不能归为仅相册封面缓存；旧报告未记录准备/曝光状态，源端细分原因未证。
- [x] Step5录制前增加IDLE预览就绪屏障：新采集/成功GPU预览帧、持续PTS、曝光/AWB不调整、ISO×时长稳定，并记录有界观测；配置变化重新准备、8秒超时明确失败。自动滚回预览区域，保留全部正式录制帧和PTS，真实暗场不按绝对亮度过滤。
- [x] `d6e39d8` [Actions #85](https://github.com/jasonxuan12345/Halation65/actions/runs/47642362689) 三Job全绿：新增准备策略34项、时间戳10项、Sink4,090项、Python33项及原回归通过；iOS/Metal/设备XCTest零告警编译。IPA提交/arm64/O3/ThinLTO/Metal库/无签名/ZIP核验通过，清单`tests/m3/step5_preview_ready_ci_review.json`。
- [x] 第三轮`tests/m3/step5/3/`：用户确认首帧正常，10/8-bit竖屏271/278帧共549帧全音视频解码、Main10/Main/709/Center/tkhd通过。两档准备0.523824/0.536134秒、成功预览新增23/32帧；第一档明确从AE/AWB调整中等到稳定，正式首帧Y均值402.733（10-bit）/100.095（8-bit），各自随后前缀稳定；首帧修复本轮真机通过。交叉位深GPU四case共49,766,400分量0误差、Left写次数0违规。摘要`tests/m3/step5_third_review.json`。
- [x] 余方向及长录/空间项目按用户“直接全部pass”记为指定验收PASS，本轮收尾；90/87次编码前丢帧、30.85633/37.756173ms首音频偏移及trim0仍原样保留。Step5状态`COMPLETE_WITH_USER_DIRECTED_ACCEPTANCE`，不再安排本轮录制。

## 十四、M3阶段结项（2026-12-06）

- [x] 用户确认“更新相关文档，然后git提交，m3收口”。M3状态为 **阶段完成（实测＋用户指定验收，保留跟踪项）**，机器状态`COMPLETE_WITH_USER_ACCEPTANCE_AND_FOLLOWUPS`。本轮不再安排录制，下一阶段为M4。
- [x] 功能基线`d6e39d8`/Actions #85三Job全绿、IPA已核验；M4活跃接口/编码满载修复和竖屏双档/首帧修复已有真机结果，剩余Step5场景沿用明确的用户指定验收PASS。
- [x] 已汇总[M3阶段结项记录](<doc/record/M3/M3阶段结项记录.md>)及`tests/m3/m3_closure.json`，与Step5用户验收、受测代码和交付包清单关联。原失败报告、实测数值和指定验收来源全部保留。
- [ ] 结项保留项：Instruments零隐式转换/额外复制/零泄漏、设备XCTest物理执行、真实跨界裁剪及独立长录相位等没有新增实测；保留原始丢帧/PTS间隔及M2后续项。本状态不等于五项硬门禁全部独立实测通过或V1.0发布验收通过。

## 十五、M4 Step1（2026-12-06）

- [x] 按M4指导书Step1完成代码接入。新增`MotionTelemetryService.swift`作为全App唯一`CMMotionManager`所有者，使用`.xArbitraryZVertical`融合`rotationRate`，取景25Hz、录制4Hz、深睡/后台0Hz；旧`StreamMotionMonitor`改为读取同一值快照，停用旧监测器不再中断AE运动保护。过期样本与旧代次回调丢弃。
- [x] 新增`ExposureAEController.swift`：Apple Log分段逆变换/HLG逆OETF/BT.1886的256元LUT、UInt64累计的p50/p95/p99、线性高光目标与用户±2EV偏移、夜景单调护栏、0.08EV死区及±0.25EV步进。50Hz默认为24/30fps的1/50s与60fps的1/100s；60Hz为1/48、1/60、1/120；支持30fps/50Hz专业1/100选项。急摇阈值0.6rad/s配合0.25s快门低通；ISO触底连续缩短，持续1.5s提示外置ND。
- [x] `MetalRenderer`拷贝助手由真实`M0ProbeRenderer.addCompletedHandler`直接调用，完成1024字节值拷贝后才派发AE控制队列；诊断百分位同样使用副本。录制时选择既有无直方图Pass0 PSO，含编码背压回退为预览帧的情况。M1及Pass0/Pass1 Shader均零改动。
- [x] `CameraSessionManager`唯一session串行队列负责自定义曝光写入与硬件范围二次钳位；首轮显式接管custom模式，避免系统AE竞争。首次与后续提交均记录并转换曝光回调的设备时钟至session时钟；旧PTS丢弃、300ms无回调/不可达sync熔断、迟到回调令牌隔离。录制/切档/停止/深睡使在途AE代次失效，深睡唤醒完成前保留锁参。M3预览准备检查增加自定义AE收敛状态，避免只依赖系统`isAdjustingExposure`过早开录。
- [x] 本地实际执行：`python tests/ios_m4_step1/verify_contracts.py`的22项静态集成检查、既有Pass0六个Shader冻结锚点、工作流YAML解析及`git diff --check`通过。无M1或Shader源码差异。Swift回归源码覆盖曲线锚点、分段接缝、百分位/溢出、曝光单调/闭环、快门表/连续缩短、硬件钳位、延迟及迟到回调、ND持续时间，已接入既有CI工作流。
- [ ] Windows本机没有Swift/Xcode及可用WSL工具链，本轮未执行Swift数值回归、iOS编译或真机测试。遵循Day19–21连续编码策略，本轮不推送、不触发Actions、不出IPA；待Step2/3完成后在Build A集中编译/装机，验证窗景、50/60Hz灯光、夜景路灯及红蓝霓虹、急摇、ND提示和同步门控。此处代码完成不等于门禁1真机通过。
- [x] M1只读审计：`ambient_cct_kelvin`的标量入口为`ApplyDualIlluminantWarmDamp`；另有`lut_baker.cpp`预计算`ctx.t_cct`后传给SIMD暖光衰减分支，属于同一语义模块的两条实现路径，不能称为源码仅出现一次。未发现额外IDT/ODT消费，也未改冻结核心；Step2反解注入时需同时保持标量与SIMD语义一致。

曝光同步依据：[Apple setExposureModeCustom](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuremodecustom(duration:iso:completionhandler:))、[AVCaptureSession.synchronizationClock](https://developer.apple.com/documentation/avfoundation/avcapturesession/synchronizationclock)；运动采样依据：[Core Motion融合采样与独立操作队列](https://developer.apple.com/documentation/coremotion/cmmotionmanager/startdevicemotionupdates(using:to:withhandler:))。

## 十六、M4 Step2（2026-12-06）

- [x] 新增`CameraWhiteBalanceSanitizer.swift`。全部通道先校验有限性，再钳位至`[1,maxWhiteBalanceGain]`；异常回退当前物理镜头的`lastValidGains`，冷启动回退设备5500K/tint=0标定增益。标定也非法时返回不可用并拒绝硬件写入，不制造`(1,1,1)`兜底。色温换算、开录锁参及深睡恢复共用清洗器；换物理镜头重置缓存。
- [x] 新增`IlluminanceCCTGate.swift`。场景EV100计入0/2/3/4/5/6档ND，CCT的3800→2700K权重与EV的7→8.5权重相乘，输出`d_eff∈[0,0.30]`；“保留环境暖光”直通0。M1反解使用`x=0.5-sin(asin(1-2*d_eff/0.55)/3)`、`CCT_eq=4200-1500*x`，匹配冻结标量/SIMD暖光衰减实现，不改C++。
- [x] 复用Step1的`controlQueue`计算门控，sessionQueue每250ms读取清洗后的硬件照度/CCT。自动变化需达到0.02或新触达端点，并同时满足250ms间隔；不重复烘焙已发布端点。手动ND/保暖开关/双LUT强度/A–B及G–M白平衡绕过自动限频，直接向原单生产者队列请求烘焙。新增取景测试控件；完整2D盘外观仍属于后续UI阶段。
- [x] `M0LutStressRunner`把等效色温及整组手动参数注入现有`H65ColorRecipe`；`LutTextureRing`最终发布接受代次校验。自动更新的最终发布与录制`controlEpoch`共享短临界区；烘焙及纹理上传在锁外进行。录中不接受新自动请求，已有自动结果不能发布；手动通道保留。过期请求合并丢弃，三槽争用只对当前请求异步重试，不阻塞主线程。M2显式LUT压测期间暂停自动照度更新，结束恢复当前手动配方。
- [x] `ExposureAEController.controlEpoch`持有单调代次及最后已提交硬件曝光目标。AE在sessionQueue取得设备锁、钳位后原子认领提交；录制触发立即使未认领的在途结果失效，随后仅由sessionQueue锁定已提交目标及清洗后的WB/焦点。已认领写入和后续开录锁定按同一队列串行；冷启动兜底清洗的硬件值。没有主线程同步等待controlQueue/sessionQueue或持有原子锁调用设备setter。
- [x] M3生产协调器先拒绝重复开录，再立即取得录制代次；异步硬件锁参成功后才进入编码器准备。成功封包及启动失败共用录制控制释放流程，恢复原WB/AF模式后才发布idle，避免上一段的迟到解锁影响下一段。原七步防死锁收尾和异步Photos流程保留；stopToIdle统计包含本次控制释放时间。旧M0/M3探针也在启动/录制功耗状态中复用同一硬件锁参入口。
- [x] 本轮已运行：Step2静态集成22项、Step1回归静态集成22项、Pass0冻结锚点6项、工作流YAML解析、`git diff --check`通过。`core/color/`及Pass0/Pass1 Shader无源码差异。新增`tests/ios_m4_step2/main.swift`覆盖WB缓存/标定/非法值、EV100/ND补偿、门控边界/单调性、M1闭式反解、自动限频及真实控制器的录中/过期请求发布拒绝和手动直通，已加入Apple ARM64 CI入口。
- [ ] 本轮仍无Swift/Xcode编译或真机结果；额外尝试安装本地Swift语法解析器因网络限制失败，不计作语法验证通过。遵循“两包集中验证”策略，不推送、不触发Actions、不出IPA。Swift回归、iOS构建、暖灯/夕阳含ND对照、开录锁参零漂移与UI延迟需在Step3完成后的Build A集中验证；门禁2未标为真机通过。

WB范围及设备锁依据：[Apple setWhiteBalanceModeLocked](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setwhitebalancemodelocked(with:completionhandler:))。无效标定拒绝写入及闭式反解是本项目的防御与适配策略。

## 十七、M4 Step3 / Build A（2026-12-06）

- [x] 新增`StabilizationOpticalSync.swift`，实时链路从相机帧读取`lensPosition`，按物理`uniqueID`独立保存查表，倍率范围0.92–1.10，最远端归一到1.0，tau=0.25s低通；切镜头重置，固定焦点镜头完全短路至1.0。Renderer不再读取内参矩阵；相机不再强制开启内参投递。会话提交并启动后回读实际防抖模式；Pass1 Pre-LUT暗角中心仍为`uvNorm-0.5`，Shader零改写。
- [x] 处理指导书的一处硬件描述差异：Apple明确`lensPosition=1`是最远对焦端，不保证无穷远，也不代表跨设备统一焦距。因此未标定镜头以`uncalibrated_identity`中性表启动，提供本物理镜头近焦倍率和近端/远端/恢复AF操作，用户调整后以`user_calibration`保存。没有编造手机实测曲线；真机标定仍待本包。
- [x] 新增`M4TelemetryRecorder.swift`，4Hz硬件采样、256条有界环形缓冲、5秒定时刷盘、critical及willResignActive强刷（后台任务保护）、明确丢行计数、部分写失败回滚及保留待刷数据。CSV保留原始Y百分位及线性L、误差/步进、硬件ISO/快门/WB、EV100/CCT/实际已发布d_eff、镜头倍率/EIS、去偏运动幅值、热态、代次与sync门控计数。硬件按键延迟未实现，`buttonLatencyMs`留空；屏幕启录延迟另列，不能冒充硬件测量。
- [x] 原始CSV在`Documents/M4Telemetry/`，点“导出当前M4 CSV”或停止验证录像生成独立快照至`Documents/M0Reports/m4_buildA_export_*.csv`。每次启动文件UUID隔离，CSV携带Git提交；用户场景文字按标准CSV转义。M3生产录制协调器负责本次验证片封包/可选相册导入，不另外创建录制路径。
- [x] Build A界面新增场景标签、50/60Hz及专业快门、曝光偏移、近焦光学倍率、对焦端点、可选合成对照双LUT、竖屏录像及CSV导出。沿用预览准备屏障，AE/AWB未稳定则超时拒绝启录；本入口固定竖屏，正式拍摄保持竖屏。自动录像终止会恢复界面并导出CSV。
- [x] 本地已运行Step1/2/3静态集成22/22/15项、Pass0冻结锚点6项与diff空白检查；新增Swift测试覆盖查表、0.25s滤波、定焦短路、环形回绕/丢行、CSV转义、真实文件追加和强刷。已加入现有Apple ARM64工作流。M1及Shader无源码差异。
- [x] 用户授权后已提交并推送`codex/ios-m4-build-a`，最终受测提交`d64769008d7a65fa63e11331d5c7e597b55a1a5e`，[Actions #88](https://github.com/jasonxuan12345/Halation65/actions/runs/47650828939) 三Job全绿。M4 Step1/2/3生产Swift检查分别25,540/4,543/1,017项通过；M1/M2及M3 DSP三配置/媒体/真实分片/SIGKILL恢复回归继续通过。iOS Release应用与Metal、设备XCTest均零告警编译；设备XCTest未在物理手机执行。前两节的“Swift未执行”是当时研发状态，现由本轮云端回归补齐。
- [x] Build A IPA（历史本地临时包；以同段云端 artifact 和哈希记录为准） 已下载核验：1,467,109字节，SHA256 `60c184ce7af7b966dc79d1d9f3ae3a27563bc3af6fa92b2d227e097dde955930`；内嵌Git提交正确、arm64、iOS17、O3/ThinLTO、Metal库、文件共享/权限说明、无签名和ZIP完整性通过。[云端artifact](https://github.com/jasonxuan12345/Halation65/actions/runs/47650828939/artifacts/15988691138)，机器清单`tests/m4/build_a_ci_review.json`。安装方式沿用Sideloadly。
- [x] 首轮#86因计时器闭包的隐式strong/weak self捕获编译失败，已显式指定外层捕获；#87应用及设备测试包编译通过，但Step3测试中的整数`exp`重载歧义失败，已指定Double。最终#88全部通过，不交付失败轮次的包。另补齐Build A录制态与旧热控/休眠UI的同步，录制期间关闭旧自动休眠；完整四态仲裁和IdleTimerCoordinator仍属于后续Step4/5。
- [ ] Step1–3正式真机场景、实测镜头曲线、红蓝霓虹单通道高光余量仍需用户回传；不把CI通过标为门禁1–3真机PASS。原始数据建议回传至已建立的`tests/m4/build_a/`。

### Build A真机操作（旧版高级调试流程留档；新版优先使用一键验证）

1. 用Sideloadly安装本轮IPA并允许相机/运动权限；麦克风/相册按需授权。应用标题为“M4 · Build A相机控制集中验证”，核对界面Git提交与本轮包一致。选择物理镜头、底片档、24/30/60fps并应用；保持竖屏。
2. 在预览分别标记`window`、`night`、`neon`、`warm`、`sunset_ND`等场景，每段保持10–20秒；窗景观察高光收敛，夜间路灯/红蓝霓虹观察是否拉风箱及单色高光剪切。分别核对50Hz/60Hz与24/30/60fps快门，急摇时观察拖影保护；强光ISO触底时检查连续缩短及ND提示。电网频率按实际灯光选择，不把切换设置等同于已验证两种电网。
3. 点“加载合成对照双LUT（可选）”可放大暖光差异。对比室内暖灯与户外夕阳、ND补偿0和实际ND档数、“保留环境暖光”开关及两轴WB/双LUT强度；确认手动跟手、自动不频繁重烘焙。
4. 分别切AF镜头与固定焦点镜头。AF镜头切近端/远端或恢复AF观察CSV的lensPosition；近焦倍率可先调到1.04检查0.25秒低通和独立保存，再根据实际光学效果标定；这一步输入是用户测试值，不是出厂实测。定焦镜头始终scale=1。EIS实际值应为standard（通常rawValue=1），不要把preferred设置当成实际回读。
5. 场景稳定后点“开始M4验证录像（竖屏）”；开录后改变光照、对准暖灯再回窗景，核对ISO/快门/WB锁定和d_eff自动冻结。手动LUT控制仍允许直通，测冻结时先不要动手动控件。点停止后确认视频完整、预览自动控制恢复；再做一次录中切后台，返回后确认安全结束、CSV尾部含willResignActive。
6. 点“导出当前M4 CSV”，通过原文件共享方式拷出`M0Reports/`中的CSV及对应MOV，放到`tests/m4/build_a/`后告知回传位置。原始持续文件位于`M4Telemetry/`；界面导出的是已刷盘独立快照。返回CSV后再做Windows/Python曲线与锁参复核，不提前签字门禁1–3。

镜头位置API依据：[Apple lensPosition](https://developer.apple.com/documentation/avfoundation/avcapturedevice/lensposition)。本轮尚未包含Step4/5完整四态热控、三脚架暗场或硬件按键入口。

## 十八、M4一键验证入口（2026-12-06）

- [x] 默认界面只展示取景、运行提示和“一键开始验证 · 自动设置并保存”；全部原设置折叠到“高级调试（通常不用）”。用户无需逐项选镜头、帧率、曝光、ND、LUT或点应用/保存。
- [x] 自动选择能力探测支持的后置主摄和底片档，应用真实采集配置；依次采集曝光偏移、24/30/60fps及50/60Hz设置、专业快门、暖光/ND输入/手动色彩、各可用后置物理镜头、近远端对焦和EIS回读。测试倍率使用瞬时`validation_fixture`，退出恢复原配置且不覆盖设备标定。
- [x] 自动等待预览稳定，再复用M3生产协调器录制竖屏10秒；结束、异常或手动中止均尝试封包及保存已有资料。自动休眠停用，运行期保屏；后台/取消/critical中断不能标成完整成功。
- [x] 每轮创建独立CSV作用域和结果目录，保存阶段配置/采集时长/错误、实际CSV采样检查、短片信息与未实测项目；导出时只分析本轮数据。JSON、CSV和成功导出的MOV自动生成一个ZIP，结束弹出系统分享面板，之后也可点“分享刚才的结果包”。打包通过系统NSFileCoordinator.forUploading完成，及时复制临时归档；失败时保留原始目录并明确提示。
- [x] 自动检查包括硬件曝光/WB范围、倍率/定焦短路、实际standard防抖、CSV溢出、AE步进、实际d_eff范围及录中4Hz锁参采样。没有录像采样时记NOT_MEASURED；真实电网、夜景霓虹、外置ND与设备实测镜头标定不由自动切换设置冒充PASS。
- [x] 最新受测提交`ce25cf1bddce8b59ed15d355b3997384e5feaeda`，[Actions #90](https://github.com/jasonxuan12345/Halation65/actions/runs/47655155849) 三Job全绿。新增一键Swift检查20项（真实ZIP生成及unzip完整性、CSV作用域隔离、缺测及异常反例、临时标定不落盘）通过，原Step1–3共31,100项及M1/M2/M3回归继续通过；iOS Release/Metal与设备XCTest均零告警编译。UIKit一键流程仍待用户在手机实际运行，不把编译及宿主检查当作手机已通过。
- [x] 下载一键版IPA（历史本地临时包；以同段云端 artifact 和哈希记录为准）：1,576,923字节，SHA256 `6aadf9f6046586f98ae9f7da14b61a5bd5a42a0ccdd14069342440579cfebe58`；内嵌提交、arm64、iOS17、O3/ThinLTO、Metal库、无签名、文件共享与ZIP完整性已核验。沿用Sideloadly安装；[云端artifact](https://github.com/jasonxuan12345/Halation65/actions/runs/47655155849/artifacts/15989124551)，机器清单`tests/m4/oneclick_ci_review.json`。原#88为手动版历史包，当前交付使用#90。
- [x] #89曾因未使用局部变量告警及测试夹具覆盖场景标签而失败，已修正；最终#90全绿。增加后台中断与旧自动唤醒互斥，录制结束时同步修正深睡快照的WB/AF恢复模式；取消/后台不会恢复为未实际唤醒的active状态。其他工作区已有的文档删除保持未提交，不纳入本轮变更。

新版用户操作：安装本轮新版IPA，打开后保持竖屏，点一次“一键开始验证 · 自动设置并保存”。按屏幕提示拿稳或缓慢移动手机，等结束自动弹出结果包分享；无需查找设置、应用配置或手动保存。将结果包回传即可。

归档API依据：[Apple NSFileCoordinator.forUploading](https://developer.apple.com/documentation/foundation/nsfilecoordinator/readingoptions/foruploading)。

### 首轮一键真机回传复核（2026-12-06）

- [x] 用户回传`tests/m4/1/`中的JSON、CSV和MOV，受测提交为`ce25cf1bddce8b59ed15d355b3997384e5feaeda`，runID为`702B3DE5-AD64-4D10-B23E-8BE1C3881681`。本地时间21:44:10至21:45:32，共82秒，26个阶段全部CAPTURED，手机报告10项检查全部PASS。一键运行、实际采集、生产录像封包及结果文件导出已有真机证据；原始ZIP未回传，不追加声称手机归档完整性已独立核验。
- [x] 独立解析356行CSV，其中312条硬件采样：实际EIS全部standard，环形缓冲丢行0，AE绝对步进不超过0.25EV，WB增益均在设备范围，实际d_eff为0–0.0709401。41条录制采样剔除首秒后剩37条，ISO=56.742188、快门=0.019994秒、WB=(1.7971191,1,2.7548828)、d_eff=0及焦点均保持不变；只签署4Hz采样锁定，不代替逐帧结论。
- [x] 三个后置AF镜头均实际执行近端/远端/恢复，临时倍率分别到达约1.03996–1.03997，远端回落至约1.000020，恢复后均为1.0。远端衰减拟合tau分别0.25118/0.25105/0.24836秒，符合0.25秒滤波设计。该结果验证临时测试表响应，不是实测光学标定；本机本轮没有固定焦点镜头样本。
- [x] MOV为3840×2160 HEVC Main10、10.196667秒/306帧、竖屏旋转-90度，含48kHz单声道AAC。FFmpeg对全部视频帧及音轨严格解码退出0、无错误；不由此声称主观画质或编码前零丢帧。首音频时间戳晚41.021ms，保留为同步证据边界，不记为严格音画相位通过。
- [x] 复核摘要及三份原始文件SHA256已保存至`tests/m4/oneclick_first_device_review.json`，14项独立核验均通过。本轮未发现需要重新出包的问题；后续沿用一键设置、自动采集和自动保存方式。
- [ ] 门禁1–3的真实两种电网照明、夜景霓虹、实体ND、实测镜头曲线及逐帧锁定仍按原证据边界保留。AE同步超时计数最大值2会随配置重置，不能当作全轮独立超时总数；唯一willResignActive发生在baseline之前，不能冒充录中切后台测试。Step4/5热控、暗场与硬件按键仍为后续范围。

## 十九、M4 Build B 六帧池修复与第四轮复核（2026-12-07）

- [x] Step4–6代码和一键Build B入口已提交至`codex/ios-m4-build-b`。生产初始化不写DataRateLimits及速度false，正常开录不额外probe(false)；serious提示按录像UUID去重。分类丢帧保留，默认关闭逐帧大日志，六帧输出池和账本不变。M4专用母片门禁校验零编码前/晚到丢帧、平均帧率和最大间隔<=1.5帧周期，不改变M3通用clip.passed。
- [x] 受测提交`8c7230f5f2d4600955b06e93f6f15f467026edd0`，[Actions #103](https://github.com/jasonxuan12345/Halation65/actions/runs/47674617036)三个任务全绿，原生回归、Release App及设备XCTest编译通过；IPA提交号、arm64、ZIP完整性和PNG AppIcon已核验。
- [x] 第四轮13段MOV全部完整音视频解码与封包/时序核验通过，手机159项PASS、2项FAIL。4K30/24及十次30fps启停通过；4K60平均约59.8795fps，编码前/晚到及poolExhausted均为0，编码峰值4/6，持续约45fps的问题本轮未重现。
- [x] 2026-12-07 将 `origin/codex/ios-m4-build-b` 与 `origin/codex/ios-m5-live` 合入 main：保留 main 三份架构/规范文档，共同文件保留 M4 Build B 热控/VT/六帧池/诊断，并收进 M5 UI/Live。
- [x] 4K60 瞬态 inFlightDrops 已按根因修复（代码/契约通过）：录制期预览 drawable 背压或 divisor 3→1 时降级为 `recNoPreviewWrite`，不拒收母片；GPU 完成在串行 hop 前归还三票槽位。详见 `doc/record/M4-BuildB第四轮真机复核.md`。
- [ ] 修复后的 4K60 零 inFlightDrops / maxGap≤25ms **尚未用新包重跑真机**，第四轮 `tests/m4/4/` 仍是旧缺口证据。实体按键、真实拿起、触觉和屏幕观感仍 PENDING。
- [x] 复核证据与边界见`tests/m4/4/device_review.json`和`doc/record/M4-BuildB第四轮真机复核.md`；前三轮复核JSON同步留档，原始MOV、结果ZIP和临时编译包保留本地。
