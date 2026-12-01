# Halation65 · M1 Step 2 & Step 3 独立红队深度复审报告（零信任复验）

| 元信息 | 内容 |
| :--- | :--- |
| **评审对象** | M1 Step 2：`cube_parser` / `mobius_align` / `lut_types` / `tetrahedral_ref`；M1 Step 3：`cst_transform`；`tests/native_color_unit/*`；`CMakeLists.txt` |
| **规格基线** | 《节点 M1 开发指导书》；`M1-Step3-算法评审报告.md`；`doc/DECISIONS.md`；`TRACKING_LIST.md` |
| **评审日期** | 2026-12-01 |
| **评审角色** | 独立于开发团队的首席色彩科学审计官（零信任：独立探针 + 生产库直链，不盲信单测 Oracle / `DECISIONS.md` / `ACCEPTED` 打印） |
| **裁决** | **CHANGES_REQUIRED** |
| **综合评分** | **73 / 100**（数学精度 91 · 边界鲁棒性 72 · 跨端可移植性 76 · 性能就绪度 55） |
| **业务源码** | 本轮 **只审不改**，仓库内零改动 |
| **树外证据** | `C:\Users\xjn3sgh\AppData\Local\Temp\halation_m1_audit\`（`oracle_matrices_logs.mjs`、`oracle_report.json`、`probe.cpp`、`probe_rel.exe`、`build_asan.bat`、`asan\*.exe`） |

---

## 1. 总体放行裁决

**`CHANGES_REQUIRED`**

**摘要**：矩阵、10 路官方 Log 锚点、OKLab 往返与 γ 中灰锚点在工程门禁下成立；无 P0 数学硬伤与崩溃项。存在两项 P1：**(1)** 短型号 / 多曲线文件名会把 S-Log3 等误判为 Panasonic V-Log；**(2)** Step 5 标称 `<1.2 ms` 烘焙预算在标量「软膝 + OKLab」路径上已贴线，且 `ApplyIdtPathB_8BitFallback` 若进热循环会慢两个数量级。另有嗅探 pivot 残留、测试共谋、G4 未测四面体/软膝、文档与旧段落不一致等 P2/P3。

| 维度 | 分数 | 依据摘要 |
| :--- | :---: | :--- |
| 数学精度 | 91 | CIE 推导矩阵、Log 18% 锚点、OKLab、γ 锚点均过门限；接缝为白皮书舍入而非符号错误 |
| 边界鲁棒性 | 72 | 解析对抗强；`s1`/`s5`/`s9`+`vlog`、`SLog3_to_VLog_CST` 误判 |
| 跨端工程可移植性 | 76 | MSVC Debug/Release/ASan 全绿；`__cpp_lib_to_chars` 不能代表 iOS/鸿蒙浮点 `from_chars` |
| 性能就绪度 | 55 | 35937 点「33 点压平 + 软膝 + OKLab」中位 **1.200 ms**（预算内无 Step 4 余量）；整管线 **203.7 ms** |

**验证环境**：11th Gen Intel Core i7-11850H @ 2.50 GHz，单线程。**Debug / Release-LTO**：五套件 `ACCEPTED`。**MSVC `/fsanitize=address`**：五套件 `ACCEPTED`，无 sanitizer 报告（`CMakeLists.txt` 中 `ENABLE_ASAN_UBSAN` 对 MSVC 为空开关；UBSan 未在本机执行）。

---

## 2. 审计方法与四条铁律执行情况

| 铁律 | 执行情况 |
| :--- | :--- |
| **零信任** | 色域矩阵由 CIE 1931 2° 原色 + D65 `(0.3127, 0.3290)` 在 Node 双精度脚本 `oracle_matrices_logs.mjs` 中独立推导；Log 切点 C0/C1 同脚本解析验算；行为由 `probe.cpp` 直链 `cst_transform` / `cube_parser` / `mobius_align` / `tetrahedral_ref` 测量 |
| **反测试共谋** | 指出 G10 `RefEncodeKnownLog` 与 `EncodeKnownLogCurve` 同构（`test_vlog_oklab_bridge.cpp:67-106` vs `cst_transform.cpp:407-458`）；G4 仅为 1D 压平膝点中点插值，未覆盖 33³ 四面体与高饱和软膝 |
| **重证据** | 分级清单含 **文件:行号**、反例 RGB/文件名、定量 EV / ΔE00 / L1 / ms |
| **只审不改** | 未修改 `entry/`、`tests/`、`doc/` 业务交付物 |

---

## 3. 独立数值验算对撞表

### 3.1 色域矩阵（CIE 推导 vs `cst_transform.cpp:44-120`）

| 检查项 | 独立实测 | 门限 | 结论 |
| :--- | :--- | :--- | :--- |
| 推导 double vs 源码十进制字面量 | max elem `4.8e-11` | — | PASS |
| float32 行和偏离 1.0（最差 `V→2020`） | `5.87e-8` | `< 1e-6` | PASS |
| float32 白点 `(1,1,1)` 偏色 | `5.87e-8` | `< 1e-6` | PASS |
| `M(2020→V)·M(709→2020)` vs `M(709→V)` | `5.01e-8` | `< 1e-6` | PASS |
| G1 全 16 对互逆最差元素（Release 单测） | `1.19e-7` | `< 1e-6` | PASS |
| 推导 `V→709` vs 松下白皮书 6 位印刷 | `3.90e-7` | 印刷舍入 ~5e-7 | PASS |

### 3.2 G1 ~ G11 及加测极端反例

| 门控 / 项目 | 独立实测 | 规格门限 | 单测（本轮） | 对撞说明 |
| :--- | :--- | :--- | :--- | :--- |
| **G1** 色域互逆 | worst `1.19e-7` | `< 1e-6` | PASS | 与 NPM 推导一致 |
| **G2** 非中性跨膝 C2 | worst mid dev `1.79e-7` | `< 1e-4` | PASS | 探针射线膝区 `jump_fine` 收敛，非硬折角 |
| **G3** 8-bit 码 16..235 | 高光 EV step `0.0797`；码 18 相对 step **1.872 EV** | hi ≤ 0.15 EV | PASS | 暗部大 EV 被绝对 delta 门限掩盖 |
| **G4** 33³ 折叠（单测语义） | 肩部 worst fold **0.0145 EV** | ≤ 0.10 EV | PASS | **非四面体**；探针暗格中心 **0.872 EV** |
| **G4+** 33³ 四面体（探针） | dark `[0,2]` worst **0.872 EV** / ΔE00 **0.186**；全域 ΔE00 **1.34** | G4 未要求 | — | 膝面穿格时色差可见 |
| **G5** Path B 18% 灰 | err `2.98e-8` | `< 1e-4` | PASS | — |
| **G6** HLG κ / BT.2408 | E'=0.75→1.0；E'=0.378259→0.18 | `< 1e-5` | PASS | — |
| **G7** gamma_calib 锚点 | drift `8.9e-8` @ 0.378259 | `< 1e-5` | PASS | — |
| **G8** OKLab 往返 | worst L1 **2.15e-6**（50k）；网格 `[-0.6,4]³` Linf **1.43e-6** | `< 1e-5` | PASS | 446 点 `L<0`，min L **-0.843** |
| **G9** NaN/Inf 混沌 | 100% 有限 | 0 泄漏 | PASS | — |
| **G10** 10 Log 桥接 | worst EV **1.19e-6** | `< 0.001 EV` | PASS | ⚠️ 与同构 Ref 对撞 |
| **G11** pivot 表 | `Encode(0.18)` vs 表 worst **4.28e-5**（s-log3）；测试打印 worst diff **1.33e-4** | 文档 `< 1e-4` / 测试 `5e-4` | PASS | F-Log 测试真值 `470/1023` 与公式差 **1.33e-4** |
| **V-Log(0.18)** | `0.423311` vs 表 `0.4233` | DR-002 | PASS | 无 `0.421` 魔数 |
| **HLG 超白** | `e'=1.09` clamp→scene **1.0**；延拓 **1.639**（丢 **0.71 stop**） | — | — | `HlgInverseOetf` `cst_transform.cpp:201` |
| **PerfPreview** | 35937 点：Release 打印 **2.745 ms**；探针 mode0 中位 **1.200 ms** | 断言 `< 50 ms` | PASS | **门禁未测 1.2 ms** |

### 3.3 Log 曲线切点 C0/C1（白皮书常数，独立解析）

| 曲线 | 切点 x | C0 跳变 | C1 斜率差 | 判定 |
| :--- | :---: | :---: | :---: | :--- |
| V-Log | 0.01 | 3.1e-7 | 1.1e-5 | OK |
| S-Log3 | 0.01125 | ~0 | **1.40**（脚/主段） | 值连续；斜率折角来自官方线性脚 |
| S-Log2 | 无分段 | @0.18: **347.34/1023=0.33953** vs 表 0.3395 | Δ **3.3e-5** | 全域 CV/1023 正确 |
| F-Log2 | 0.000889 | 3.5e-8 | 深暗 | OK |
| F-Log | 0.00089 | 1.01e-4 | 0.39 | 舍入接缝 |
| LogC3 | 0.010591 | 2.5e-7 | 1.9e-5 | OK |
| Apple Log | 0.01 | 2.7e-9 | 3.3e-7 | OK |
| DJI D-Log | 0.0078 | 2.0e-6 | 0.070 | **`+0.0108` 正确**；减号变体会使 log 自变量负 |
| Nikon N-Log | 0.328 | 1.27e-4 | 0.0084 | OK |
| HLG | 0.5 | 1.6e-10 | 8.8e-10 | OK |
| Rec.709 OETF | 0.018 | 2.48e-4 | 标准舍入 | 与注释一致 |

### 3.4 路径 B 加测（探针 `probe_rel.exe`）

| 反例 | 实测 | 说明 |
| :--- | :--- | :--- |
| 纯红 `(1,0,0)` 满幅 | 压平亮度 **0.204** < `tk_eff=0.750` | 软膝未启动 |
| 白 `(1,1,1)` | 输出场景线性 **(2,2,2)** | 膝启动 |
| 肤色 `(1, 0.82, 0.72)` | 亮度 0.715，膝未启动 | Step 4 勿假设已滚降 |
| 33³ 负通道节点 | **0** | `ApplyIdtPathBHighlightKnee` 入端钳 0 |
| 膝后最大色相旋转 | **2.27°** @ flat_luma 0.890 | OKLab `atan2(b,a)` |
| 极端标定组合 | 0 dip / 0 NaN / 单调 | `inv_s` 0~0.4，`tk` 0.95 等 |

---

## 4. 分级问题清单

### [P0 致命阻断]

无。

---

### [P1 严重缺陷]

#### P1-1 · 短型号 + 「vlog」/ `cst` 语境导致非 V-Log 文件被判 Panasonic V-Log

| 项 | 内容 |
| :--- | :--- |
| **位置** | `mobius_align.cpp:55-63`（`s1`/`s5`/`s9` 硬件词）；`mobius_align.cpp:76-79`（`cst` 技术词）；`mobius_align.h:33-36`（`vlog` 表序）；`cst_transform.cpp:464-465`（V-Log 直通桥接） |
| **复现** | 2³ 恒等 `.cube`，仅改文件名（探针 `ParseCubeFromBuffer`） |

| 文件名 | role | curve | pivot |
| :--- | :--- | :--- | :--- |
| `episode_s1_vlog.cube` | Technical | **V-Log** | 0.4233 |
| `season_s5_vlog.cube` | Technical | **V-Log** | 0.4233 |
| `week_s9_vlog.cube` | Technical | **V-Log** | 0.4233 |
| `SLog3_to_VLog_CST.cube` | Technical | **V-Log（非 S-Log3）** | **0.4233（非 0.4106）** |
| `daily_vlog_warm.cube` / `vlogger_lut.cube` / `vlog.cube` | Creative | Unknown | 回退 0.4233 |
| `Panasonic_vlog_base.cube` | Technical | V-Log | 0.4233 |
| `Rec709_to_SLog3.cube` | Creative | Unknown | **0.4106**（pivot 残留） |

| **根因** | `s1` 仅有下划线词界，`episode_s1_vlog` 中 `s1` 被当松下型号；硬件词优先于生活词否决。`SLog3_to_VLog_CST` 中 `cst` 开启 V-Log 语境，`vlog` 先于 `slog3` 命中。桥接对 V-Log 直通，不走 S-Log3 闭式。 |
| **定量** | 中灰码差 **0.0127** → 约 **0.174 EV**（S-Log3 @0.18 斜率 ~0.073 码/EV） |
| **最小修复** | 型号 token 不可再分（`s1h` 等）或要求厂牌前缀；多 Log 共存时以 `"to"` 左侧为输入曲线 ID；回归 `episode_s1_vlog` / `SLog3_to_VLog_CST` |

#### P1-2 · Step 5 `<1.2 ms` 无标量余量；Perf 门禁阈值失效

| 项 | 内容 |
| :--- | :--- |
| **位置** | `cst_transform.cpp:341-386`、`388-390`；`test_idt_scene_linearization.cpp:492-527` |
| **复现** | Release `/O2 /GL`，35937 顶点，21 次取中位 |

| 循环内容 | 中位 ms | 最小 ms |
| :--- | :---: | :---: |
| 33 点压平 LUT + 软膝 + OKLab 正 | **1.200** | 1.166 |
| + OKLab 逆（现有 PerfPreview） | **1.927** | 1.792 |
| 每点 `ApplyIdtPathB_8BitFallback` | **203.7** | 182.1 |

| **根因** | 每点 `PreparePathBKneeContext`（257× log/exp）若进循环；双精度 `FastSignedCbrt` / OKLab 仍重；断言 `duration_ms < 50.0` 非 1.2 |
| **移动端** | Cortex-A78 标量吞吐低于本机 2.5 GHz 笔记本核，同循环预估 **~1.9–2.4 ms** |
| **最小修复** | 烘焙单次 `Prepare` + 33 点 1D 表；禁热路径 `ApplyIdtPathB_8BitFallback`；Perf 断言改为 `<1.2` 并含 Step 4/LUT 预算；NEON/SoA 或调整预算依据 |

---

### [P2 一般改进]

| ID | 位置 | 问题 | 证据 / 建议 |
| :--- | :--- | :--- | :--- |
| **P2-1** | `cube_parser.cpp:793-798` | 逆向文件名清 `curve_id` 不清 **pivot** | `Rec709_to_SLog3` pivot 仍 0.4106 |
| **P2-2** | `test_vlog_oklab_bridge.cpp:67-106` | G10 Ref 与生产同构 | 不能检出公式写错 |
| **P2-3** | `test_vlog_oklab_bridge.cpp:235-259` | G11 F-Log 用 `470/1023`；容差 `5e-4` | worst diff **1.33e-4**；`TRACKING_LIST` 写 20 条/4.28e-5，表实 **34** 条 |
| **P2-4** | `test_idt_scene_linearization.cpp:361-366` | G4 非四面体、纯红不经膝 | 暗格四面体 **0.872 EV** |
| **P2-5** | G3 `318-324` | 仅码 200–235 检 EV | 码 18 中性 **1.872 EV**（量化几何） |
| **P2-6** | `cst_transform.cpp:201` | HLG `e'>1` 钳 scene 1.0 | 超白丢 **0.71 stop** |
| **P2-7** | `cst_transform.cpp:404-405` | 负线性 Log 钳 0 | Apple/LogC4 脚趾丢失（`[-0.03,0)` 级） |
| **P2-8** | `cube_parser.cpp:92-95` | `__cpp_lib_to_chars` 不代表浮点可用 | iOS 低版本 / 鸿蒙回退风险 |
| **P2-9** | `mobius_align.cpp` 等 | `<algorithm>` 非直接包含 | MSVC 传递包含侥幸 |

---

### [P3 细节与下游预警]

| ID | 内容 |
| :--- | :--- |
| **P3-1** | `doc/DECISIONS.md`、`TRACKING_LIST.md`、M1 指导书、Step3 评审：UTF-8 合法，无 `U+FFFD`；`TRACKING_LIST.md:110+` 重复旧 Step3 段落，仍写「LMS 负值钳制」— 现实现为有符号 cbrt |
| **P3-2** | 指导书 / 架构书多处仍写 V-Log **0.421**；可执行路径为 **0.4233** |
| **P3-3** | `TRACKING_LIST` 日期 2026-11-30、DR 至 005；**DR-006** 已存在；ISSUE-M1-03 字段名/默认值与 `lut_types.h` 不一致 |
| **P3-4** | Step 4：OKLab `L` 可为负；禁止 `L` 除法；广色域 `2020→709` 青 `(0,1,1)` → R **-0.660**，往返仍 **L1 3e-7** |
| **P3-5** | 解析器：无尾换行、超长注释、subnormal、`RANGE min=max` 拒、`1D+3D` 混排、多 locale、双线程 — 均安全（探针 + Gate 9） |

---

## 5. 八大深水区强制核查摘要

| # | 主题 | 结论 |
| :---: | :--- | :--- |
| 1 | 色域矩阵 / 10 Log | 推导与链式自洽；`0.421` 已清除；S-Log3 脚 C1 折角为规范特性 |
| 2 | 路径 B 几何 | 高饱和满幅多不进膝；33³ 无负节点；四面体暗部 EV 大；极端标定稳定 |
| 3 | 路径 A HLG | κ/γ 锚点正确；超白钳制风险已记录；γ=0.95 暗部放大 ~1.3–1.8× @ 低码 |
| 4 | 广色域 / OKLab | 往返 `<1e-5`；负 L 下游预警 |
| 5 | `.cube` 嗅探 | 生活 vlog 多拒；**s1/s5/s9 + CST 误判**；逆向 pivot 残留 |
| 6 | 跨端 / 性能 | MSVC 三模式绿；**1.2 ms 贴线** |
| 7 | 单测质量 | G10/G11/G4 共谋或覆盖洞；五套件 Debug/Release/ASan 绿 |
| 8 | 文档 | UTF-8 OK；表格与正文债（0.421、旧段落） |

---

## 6. 进入 Step 4 前的最终 Check-List

1. [ ] 修复嗅探：`s1`/`s5`/`s9` 与多 Log `to` 左侧输入曲线；回归 `episode_s1_vlog.cube`、`SLog3_to_VLog_CST.cube`。
2. [ ] 逆向标记时同步清空 `detected_mid_grey_pivot` + `detected_curve_id`。
3. [ ] Step 5：单次 `PreparePathBKneeContext` + 33 点 1D；禁格子循环 `ApplyIdtPathB_8BitFallback`；Perf 断言 `<1.2 ms`（含 Step 4 余量）。
4. [ ] Step 4 LCh/肤色：允许 `L<0`，禁除 `L`；勿恢复 LMS 钳制。
5. [ ] 决议 HLG 超白：钳 1.0 vs 延拓；写入输入归一化契约。
6. [ ] 确认饱和色不进膝、白场可达 scene 2.0 对高光脱色策略的影响。
7. [ ] 重写 G10 异源 Oracle；G11 `<1e-4`；G4 真四面体 + ΔE00。
8. [ ] 清理 `TRACKING_LIST.md:110+` 旧段与指导书 **0.421** 叙述债。

---

## 7. 附录：本轮构建与探针命令索引

| 动作 | 路径 / 命令 |
| :--- | :--- |
| Release 单测 | `tests/native_color_unit/build`，`cmake --build . --config Debug/Release` |
| ASan 五套件 | `halation_m1_audit/build_asan.bat` |
| 矩阵 / Log Oracle | `node halation_m1_audit/oracle_matrices_logs.mjs` → `oracle_report.json` |
| 行为探针 | `probe_rel.exe`（同上目录，链接 `entry/.../color/*.cpp`） |

---

*报告结束 · 2026-12-01 · 零信任红队复验（会话产出归档）*