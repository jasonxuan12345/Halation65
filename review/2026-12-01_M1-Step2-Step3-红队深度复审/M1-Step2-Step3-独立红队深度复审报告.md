# Halation65 · M1 Step 2 & Step 3 独立红队深度复审报告

| 元信息 | 内容 |
| :--- | :--- |
| **评审对象** | M1 Step 2：`cube_parser` / `mobius_align` / `lut_types` / `tetrahedral_ref`；M1 Step 3：`cst_transform`；关联测试与 `CMakeLists.txt` |
| **规格基线** | 《节点 M1 开发指导书》；`doc/DECISIONS.md`；`doc/TRACKING_LIST.md` |
| **评审日期** | 2026-12-01 |
| **评审角色** | 独立于开发团队的首席色彩科学审计官（零信任：独立 Python/C++ 探针 + 生产库直链，不盲信单测 Oracle） |
| **裁决** | **CHANGES_REQUIRED** |
| **综合评分** | **71 / 100**（数学精度 86 · 边界鲁棒性 64 · 跨端可移植性 80 · 性能就绪度 42） |
| **业务源码** | 本轮 **只审不改**，仓库内零改动 |
| **树外证据** | `C:\Users\xjn3sgh\AppData\Local\Temp\h65_audit\`（`probe_cube.exe`、`probe_perf.exe`、`probe_path.exe`、`probe_curve.cpp` 导出、`out/*.csv`、`out/cube_probe.log`） |

---

## 0. 总裁决与相对 2026-11-30 评审的增量

上一轮（`review/2026-11-30_M1-Step3-IDT-VLog-OKLab算法评审/`）指出的 **P0 正向 V-Gamut 矩阵错误（F1）**、**κ=2.16 曝光基准（F4）**、**gamma_calib 破坏中灰（F5）**、**路径 B 硬切换脱色（F2）** 等，在当前代码中 **已闭合**（G1~G7/G9 及 OKLab G8 单测全绿；独立 NPM 复算一致）。

本轮增量闭合：

- 路径 A/B/OKLab 数值探针（继承 `h65_audit`）；
- **新建并完成** `.cube` 对抗探针 `probe_cube.cpp`（C1–C9：文件名嗅探、域、locale、线程、1MB 行、8MB 填充等）；
- **Step 5 微基准** `probe_perf.cpp`（33³ 顶点）；
- Release 五套件 **独立复跑**（全部 `ACCEPTED`）。

本轮 **新阻断 / 新严重项** 集中在：

1. **`kMatVGamutTo2020` 与 `inv(kMat2020ToVGamut)` 不自洽**（G1 未覆盖逆对）；
2. **真实世界 `.cube` 文件名 / TITLE 粘连导致的嗅探漏判、误判**；
3. **Step 5 `<1.2ms` 烘焙预算** 与当前「每顶点调 Path B + OKLab double 超越函数」API 形态不兼容。

---

## 1. 总体放行裁决

**`CHANGES_REQUIRED`**

| 维度 | 分数 | 摘要 |
| :--- | :---: | :--- |
| 数学精度 | 86 | 正变换色域、V-Log(0.18)=0.423311、OKLab 往返过关；`M_VG→2020` 逆矩阵错 ~5.7e-4 |
| 边界鲁棒性 | 64 | 解析器抗畸形能力强；嗅探器与自定义域语义有 P1 洞 |
| 跨端工程可移植性 | 80 | MSVC + `std::from_chars` 已验证；AppleClang 低版本 / 注释与 ISSUE 不一致为 P2 |
| 性能就绪度 | 42 | 桌面 Path B 拆分 6.1 ms/33³，组合 ~10.7 ms，远超 1.2 ms |

---

## 2. 评审方法与独立性说明

### 2.1 铁律执行情况

| 铁律 | 执行情况 |
| :--- | :--- |
| 零信任 | 矩阵由 CIE 1931 NPM 独立推导；Log 18% 由白皮书分段公式独立算；C++ 探针链 `lut_color_engine.lib` |
| 反测试共谋 | 指出 G10/G11 与 `EncodeKnownLogCurve` 同构；G3/G4 窗口化暗部 |
| 重证据 | 下文分级清单均含 **文件:行号**、反例输入、定量误差 |
| 只审不改 | 未修改 `entry/`、`tests/`、`doc/` 业务交付物 |

### 2.2 探针与复跑矩阵

| 类别 | 工具 / 动作 |
| :--- | :--- |
| 色域 | `probe_matrices.py` → `cst_transform.cpp` 刮矩阵 + float32 链式 |
| 10 Log | `probe_curves_indep.py` + `probe_curve.cpp` → `curve_dump.csv` |
| 路径 A/B/OKLab | `probe_path.cpp` + `analyze_path.py` → `out/pa_*.csv`、`pb_*.csv`、`ok_roundtrip.csv` |
| `.cube` | `probe_cube.exe` → `out/cube_probe.log` |
| 性能 | `probe_perf.exe`（Release /O2，35937 顶点 ×8 均值） |
| 单测 | `h65_audit/build-vs/Release/test_*.exe` 全量复跑 |
| 文档 UTF-8 | `check_utf8.py` 字节级扫描 |

Python 解释器：`C:\Users\xjn3sgh\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe`（3.12.14；无 `colour` 包，曲线用白皮书公式脚本）。

---

## 3. 独立数值验算对撞表

**说明**：「单测」列为本轮 Release 复跑；「独立」列为树外探针 Oracle。XYZ 矩阵行和≠1 为色度学正常，不以「行和=1」审计 XYZ↔RGB。

| 门控 / 项目 | 独立实测 | 规格门限 | 单测 | 对撞 |
| :--- | :--- | :--- | :--- | :--- |
| G1 `M_2020→VG` | max\|Δ\| 2.55e-8 | <1e-6 | PASS | ✅ |
| G1 `M_2020→709` | 5.05e-8 | <1e-6 | PASS | ✅ |
| G1 `M_709→VG` | 3.13e-8 | <1e-6 | PASS | ✅ |
| G1 `M_VG→709` vs 白皮书 | 3.90e-7 | ≤1e-6 | PASS | ✅ |
| G1 `M_2020→VG · M_709→2020` vs `M_709→VG` | 5.96e-8 | <1e-6 | PASS | ✅ |
| **G1 `M_VG→2020` vs inv(`M_2020→VG`)** | **5.75e-4** | **<1e-6** | **未测** | **❌** |
| G1 `M_VG→2020 @ M_2020→VG − I` (float32) | 5.13e-4 | <1e-6 | 未测 | ❌ |
| RGB 转换矩阵行和 / 白点 | ≤5.7e-8 / 0 | <1e-6 | n/a | ✅ |
| G2 Path B 膝点 C²（压平域、色度正交方向） | worst dev 1.19e-7 | <1e-4 | PASS | ✅ |
| G3 EV/code 码 200–235 | 0.080 / 0.140 | 0.15 / 0.25 | PASS | ✅（窗口化） |
| G3 EV/code 码 17→18 | **1.872 EV** | 指令 16..235 | 未测 | ⚠️ 门禁回避 |
| G4 33³ 高光格 [29..32] 中心四面体 | EV max **0.051** | <0.10 EV | PASS（1D i=8..31） | ✅ |
| G4 暗部格 [0..2] 中心 | EV max **0.872** @ (0.016)³ | 指令要求 | 未测 | ⚠️ |
| G5 Path B 18% 灰 | err 2.98e-8 | <1e-4 | PASS | ✅ |
| G6 κ(漫反射白 0.75) | 3.774118 | 解析一致 | PASS | ✅ |
| G6 `kappa_override=2.16` 遗留锚 | E'=0.5→0.18 | 兼容 | PASS | ✅ |
| G7 γ_calib 中灰不变 | 0 EV 漂移 | 零漂移 | PASS | ✅ |
| G8 OKLab L∞ 网格 [-0.6,4]³ 61³ | **1.43e-6** | <1e-5 | — | ✅ |
| G8 OKLab L1 50k [-0.5,4]³ | 2.15e-6 | <1e-5 | PASS | ✅ |
| G8 负通道 (-0.2,0.1,0.05) L1 | 2.61e-8 | <1e-6 | PASS | ✅ |
| G9 NaN/Inf 标定注入 | 全有限 | 无泄漏 | PASS | ✅ |
| G10 10 曲线 vs 白皮书公式 @18% | max \|dcode\| ~1.7e-7 | — | PASS | ✅* |
| G11 表 vs `EncodeKnownLogCurve(0.18)` | worst 4.28e-5 | <1e-4 | PASS | ⚠️ 共谋 |
| V-Log(0.18) | 0.423311 → **CV 433.05** | 白皮书 433 | PASS | ✅ |
| S-Log2(0.18) | 0.339533 → **CV 347.34** | Sony 347 | PASS | ✅ |
| S-Log3(0.18) | 0.410557 → **CV 420** | 公式420 / 表414 | PASS | ⚠️ 记 DR |
| Path B 12 彩射线输出负通道 | **0** | 无拉负 | n/a | ✅ |
| Path B 膝后 OKLab Δh | 黄 2.27° 其余 ~0° | — | n/a | ✅ |
| `.cube` 指令 7 文件名 | 7/7 符合设计 | 防 vlog 博客误判 | Gate9 子集 | ✅ |

\* G10 单测 `RefEncodeKnownLog` 与生产同构，数值正确但 **不能证明** 相对第三方 Oracle 独立。

### 3.1 路径 A 边缘（独立 `pa_edge.csv`）

| E' 输入 | Linear709 R（中性） |
| :--- | :--- |
| <0 | 0 |
| 0.5 | ~0.3145 |
| 1.0 | 3.77412 |
| 1.001 / 1.09 / inf | **钳在 3.77412**（`HlgInverseOetf` 上限 1.0） |

### 3.2 路径 B 极端参数栅格（`pb_extreme.csv`，108 组合）

- 负输出 / 非有限：**0** 组合；
- `y_max - tk_eff` 最小 **0.0059**，无 log(≤0)；
- `soft_knee_max_lin < y_max` 时 `eff_max` 抬到 `y_max`（显示白映射一致）。

### 3.3 OKLab 负 L 计数（生产 API，无 LMS 钳 0）

网格 `[-0.6,4]³`：负 OKLab L 输入点数 **6117** / 226981（广色域负 RGB 穿透）；往返 L1 仍 <2.15e-6。

---

## 4. `.cube` 对抗探针摘要（C1–C9）

**探针**：`h65_audit/probes/probe_cube.cpp`；日志：`out/cube_probe.log`（~71 KB）。

### 4.1 指令强制 7 文件名（identity 3³）

| 文件名 | role | curve | kw | 结论 |
| :--- | :--- | :--- | :---: | :--- |
| daily_vlog_warm.cube | LOOK | Wild | 0 | ✅ |
| vlogger_lut.cube | LOOK | Wild | 0 | ✅ |
| vlog.cube | LOOK | Wild | 0 | ✅ |
| Panasonic_vlog_base.cube | BASE | VLog | 1 | ✅ |
| Rec709_to_SLog3.cube | LOOK | Wild | 1+rev | ✅ |
| 709-to-VLog.cube | LOOK | Wild | rev | ✅ |
| srgb_to_flog2.cube | LOOK | Wild | 1+rev | ✅ |

### 4.2 额外真实命名（identity 3³）— 漏判 / 误判

| 文件名 | 实测 | 期望 |
| :--- | :--- | :--- |
| VLogtoV709.cube / Panas_Union_VLogToV709.cube | LOOK / Wild | BASE / VLog |
| v_log / s_log3 / n_log / f_log2 / nikon_n_log_z9 | LOOK | 品牌 Base |
| iphone_log.cube | LOOK | Apple Log |
| travel_vlog_lumix.cube | LOOK（travel 否决 lumix） | BASE |
| class5_vlog_warm.cube | BASE（`s5` 误中） | LOOK |
| database_vlog_look.cube | BASE（`base` 误中） | LOOK |
| SLog3_to_VLog.cube | BASE SLog3 | 对数间 CST，非 Base |
| generic.cube + `TITLE "V-Log to V709"` | LOOK（`generic.cubev-log` 无边界） | BASE |

### 4.3 解析器健壮性（抽样）

| 用例 | 状态 |
| :--- | :--- |
| EOF 无换行、CRLF 混排、Tab/逗号分隔、多余行、+0.5、locale de-DE | ok |
| **仅 CR 换行** | **truncated**（只按 `\n` 分词） |
| nan/inf、64 字符 token、0x 十六进制 | 正确拒绝 |
| 1MB 注释行 | ok，~12 ms |
| 8MB 尾换行 `FromBuffer` | ok，~59 ms（**无 256MB 缓冲上限**） |
| shaper 1D+3D | unsupported shaper |
| 8 线程 ×40 ×33³ | ok=320 bad=0 |

### 4.4 自定义域采样

| 声明 | inv_span | LUT(0)/0.5/1 |
| :--- | :--- | :--- |
| `LUT_3D_INPUT_RANGE 1.0 0.0` | **0** | 0 / 0.5 / 1（等同默认域） |
| `LUT_3D_INPUT_RANGE 0.5 0.5` | **0** | 同上 |
| `LUT_3D_INPUT_RANGE -0.5 1.5` | 0.5 | 0.25 / 0.5 / 0.75 ✅ |
| `DOMAIN_MIN 1` `DOMAIN_MAX 0` | 0 | 退化为 Clamp01 |

---

## 5. Step 5 性能微基准（桌面 Release）

| API（每顶点） | 桌面 ms/33³ | 估移动中核 ×3.5 |
| :--- | :---: | :---: |
| Path A 全量 + 2020→VG | 1.78 | 6.2 |
| Path B 拆分（ctx 提升） | **6.13** | **21.5** |
| OKLab 往返 | 3.05 | 10.7 |
| Path A + OKLab + 桥接组合 | 6.31 | 22.1 |
| Path B 拆分 + OKLab + 桥接 | **10.66** | **37.3** |

**预算**：Step 5 全烘焙 **<1.2 ms**（中核单线程）。结论：必须 **1D 表化** Path A/B 压平 + 膝预计算；禁止 35937× `double log/cbrt`。

---

## 6. 单元测试质量评语

| 套件 | Release 复跑 | 评语 |
| :--- | :--- | :--- |
| test_identity_lut_accuracy | ACCEPTED | 扎实，与生产解耦 |
| test_cube_5anchor_sniffer | ACCEPTED | Gate9 覆盖 vlog/逆向/DaVinci/locale；**未覆盖** VLogtoV709、TITLE 粘连、s5/base |
| test_mobius_subgrid_pinning | ACCEPTED | Level1/2 强 |
| test_idt_scene_linearization | ACCEPTED | G1 缺逆矩阵；G3/G4 暗部与全 33³ 覆盖不足 |
| test_vlog_oklab_bridge | ACCEPTED | G10/G11 存在 **共谋**；G8 已收紧至 1e-5 |

历史 **Debug / Release-LTO / ASan** 日志见 `h65_audit/run/*.log`（先前 agent 已绿）。

---

## 7. 文档编码与追溯

| 文件 | UTF-8 | U+FFFD | 乱码 `?` | 残留 0.421 |
| :--- | :---: | :---: | :--- | :--- |
| doc/DECISIONS.md | ✅ | 0 | 0 | 叙述性（域混淆） |
| TRACKING_LIST.md | ✅（含 BOM） | 0 | 1（转码说明） | L55、L119 |
| M1 开发指导书 | ✅ | 0 | 0 | 多处规格 0.421 |

生产 `kKnownLogPivotTable`：**无 0.421**（V-Log 0.4233）。`TRACKING_LIST` 仍写 Möbius `f(0.4210)` 为文档债。

---

## 8. 分级问题清单

### [P0 致命阻断]

无。

---

### [P1 严重缺陷]

#### P1-1 · `kMatVGamutTo2020` 非 `kMat2020ToVGamut` 的数值逆

- **位置**：`entry/src/main/cpp/color/cst_transform.cpp:47-51`
- **证据**：`max|B − inv(A)| = 5.747e-4`；`max|B@A − I| = 5.13e-4`（float32）
- **根因**：注释称由 XYZ 链导出，与 `inv(kMat2020ToVGamut)` 不一致；G1 不测此对（`test_idt_scene_linearization.cpp:172-184`）
- **影响**：`GetColorSpaceMatrix`（`cst_transform.h:88-91`）Step 4/5 预合并若走 VG↔2020 往返，肤色/广色域 **ΔE** 级误差风险
- **最小修复**：用 `inv(kMat2020ToVGamut)` 替换常量表；G1 增加全部 RGB 空间逆对门禁

#### P1-2 · 头指纹文件名与 TITLE 无分隔符

- **位置**：`cube_parser.cpp:492-493`
- **反例**：`generic.cube` + `TITLE "V-Log to V709"` → `generic.cubev-log to v709`，`ContainsBoundedKeyword`（`mobius_align.cpp:17-38`）左侧 `e` 阻断 `v-log`
- **最小修复**：`header_lower` 在文件名后强制 ` `

#### P1-3 · 高频文件名嗅探漏判 / 误判

- **位置**：`mobius_align.cpp:41-66`、`kKnownLogPivotTable`（`mobius_align.h:33-54`）
- **反例**：见 §4.2 表
- **最小修复**：`vlogto`/`v_log`/…；有界 `s5`/`base`；`travel`+`lumix` 不否决

#### P1-4 · 逆序 / 零宽 `LUT_3D_INPUT_RANGE` 静默失效

- **位置**：`cube_parser.cpp:631-643`；`lut_types.h:160-168`；`tetrahedral_ref.cpp:27-28`
- **反例**：`1.0 0.0` / `0.5 0.5` → `inv_span=0` → `Clamp01` 透传
- **最小修复**：`max−min ≤ ε` → `kErrBadToken`

#### P1-5 · Step 5 预算与 API 形态

- **证据**：§5 微基准；热点 `ApplyIdtPathBHighlightKnee`（`cst_transform.cpp:315-320`）、`Linear709ToOklab`（`435-437`）
- **最小修复**：烘焙仅调 33 元 1D 表 + `PreparePathBKneeContext` 一次；OKLab 表或 SIMD float 路径

#### P1-6 · G3/G4 暗部与全格未门禁

- **位置**：`test_idt_scene_linearization.cpp:273`、`303`
- **证据**：17→18 **1.872 EV**；暗格四面体 **0.872 EV**
- **最小修复**：扩展断言或 DR 明示接受

---

### [P2 一般改进]

| ID | 摘要 | 位置 |
| :--- | :--- | :--- |
| P2-1 | G10/G11 与生产公式同构 | `test_vlog_oklab_bridge.cpp:67-106`、`235` |
| P2-2 | S-Log3 公式 420 vs 表 414 | 白皮书对照 |
| P2-3 | `ParseCubeFromBuffer` 无 256MB 上限 | `cube_parser.cpp:472` vs `781` |
| P2-4 | CR-only 行尾 | `cube_parser.cpp:516` |
| P2-5 | γ=0.95 暗部斜率放大 | `pa_curve.csv` 码 64–65 |
| P2-6 | AppleClang `from_chars` / 注释仍提 strtof | `cube_parser.cpp:68-74`、ISSUE-M1-06 |
| P2-7 | 未知关键字 `LUT_3D_OUTPUT_RANGE` 误报 | 边缘用例 |

---

### [P3 细节与下游预警]

| ID | 摘要 | 位置 |
| :--- | :--- | :--- |
| P3-1 | HLG 超白钳 1.0 | `cst_transform.cpp:175-176` |
| P3-2 | 负线性 Log 编码钳 0 | `EncodeKnownLogCurve` 356-357 |
| P3-3 | 负 OKLab L；Step 4 勿对 C 除零 | `cst_transform.h:197-202` |
| P3-4 | `HasReverse709ToLogMarker` 依赖 `p+4` 巧合 | `cube_parser.cpp:185` |
| P3-5 | 文档 0.421 残留与 G11「bit-exact」措辞 | 见 §7 |
| P3-6 | `size 2.0000001` float 吸收为 2 | 可忽略 |

---

## 9. 进入 Step 4 前最终 Check-List

1. [ ] 修正 `kMatVGamutTo2020` + G1 逆对门禁  
2. [ ] 头指纹分隔符 + TITLE 粘连回归  
3. [ ] 嗅探表 / 上下文词（VLogto、v_log、s5/base、travel+lumix）  
4. [ ] 自定义域 `min>=max` 报错  
5. [ ] Step 5 1D 表化 + 禁止 33³ 每点 double 超越函数  
6. [ ] G3 16..235、G4 暗/中/高 33³ 分带或 DR  
7. [ ] G11 真值改为制造商 10-bit 码；S-Log3 420/414 DR  
8. [ ] DR：HLG 超白、负 Log 趾、AppleClang、`from_chars`  
9. [ ] 清理功能路径文档 0.421（叙述可留）  
10. [ ] **逆矩阵 + 嗅探闭合前不启动 Step 4 肤色椭球**（避免错误 Log 拐点 / 色域往返）

---

## 10. 关联产物

| 产物 | 路径 |
| :--- | :--- |
| 可视化对撞表（IDE Canvas） | `C:\Users\xjn3sgh\.cursor\projects\c-Users-xjn3sgh-OneDrive-Bosch-Group-Project-AI-Halation65\canvases\m1-step2-step3-red-team-audit.canvas.tsx` |
| 上轮 Step 3 评审 | `review/2026-11-30_M1-Step3-IDT-VLog-OKLab算法评审/M1-Step3-算法评审报告.md` |

---

*报告结束 · 独立红队 · 2026-12-01*