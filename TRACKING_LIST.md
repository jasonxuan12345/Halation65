# Halation65 项目开发与问题跟踪清单 (Tracking List)

> **版本**：v1.1 (包含 Step 1 微架构优化与质量加固)  
> **基准文档**：`doc/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md`  
> **状态更新日期**：2026-11-30  

---

## 一、 里程碑进度总览

| 节点编号 | 模块名称 | 责任工程师 | 计划状态 | 当前进展 |
| :--- | :--- | :--- | :--- | :--- |
| **M0** | 真机硬件底牌打印与 10-bit HLG 上屏探针 | 阶段 A/B | 待启动 (后置回填) | 边界已通过 `ColorCalibrationConfig` 隔离解耦 |
| **M1** | 纯 C++17 确定性双 LUT 色彩科学引擎 | 阶段 A (色彩算法) | 进行中 | **Step 1 开发与微架构加固完成 (待验收)**；Step 2~5 待开发 |
| **M2** | GPU 空间三频段渲染管线与零旋转录制 | 阶段 B (渲染/系统) | 待启动 | 依赖 M1 3D LUT 数据契约冻结 |
| **M3** | 录前高光优先测光、Auto-Motion 与实体键 | 阶段 C (光学控制) | 待启动 | - |
| **M4** | 媒体资产持久化、Ultra HDR 封装与配方生态 | 阶段 D (媒体资产) | 待启动 | - |
| **M5** | 松下 S9 极简风 120fps UI 与整机联调 | 阶段 E (UI/体验) | 待启动 | - |

---

## 二、 节点 M1 分步执行状态

- [x] **Step 1（Day 1）**：跨平台工程脚手架、核心数据契约与 CPU 无分支四面体插值基座 (**源码与微架构加固已就绪，按指示暂不验收**)
- [ ] **Step 2（Day 2）**：完备 `.cube` 解析器、5 锚点色彩特征嗅探与两级亚网格 Möbius 中灰对齐
- [ ] **Step 3（Day 3）**：纯净场景线性化 IDT（双底片路径）、V-Log 桥接与 OKLab 空间基元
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

---

## 四、 Step 1 遗留问题与待验收工作项 (Open Issues)

### ISSUE-M1-01: [待验收] PC 端 Debug(ASan/UBSan)/Release 双模式构建与严格警告自检
- **类型**：工程构建验收 (Verification)
- **描述**：需要在本地 PC 环境（Clang / GCC / MSVC）下配置执行 CMake 构建，分别核验两个模式：
  1. **Debug / Sanitizer 模式**：开启 `-DENABLE_ASAN_UBSAN=ON`，校验 `-Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow` 编译参数，确认 **0 Warning、0 Error**，确认无符号污染与栈帧丢失；
  2. **Release 模式**：开启 `-O3` 与 LTO 优化，确认跨编译单元链接成功。
- **状态**：`OPEN` (挂起待统一验收)
- **触发时机**：M1 各步骤编写完成后或用户指示统一进入验证阶段时。

### ISSUE-M1-02: [待验收] 恒等 (Identity) 33³ LUT 100,000 点插值误差与对角线连续性压测
- **类型**：算法精度验收 (Numerical Verification)
- **描述**：
  1. 构造标准单位恒等 $33^3$ 3D LUT（即各节点色彩值严格等于节点归一化空间网格坐标）；
  2. 随机采样 100,000 个归一化 RGB 浮点坐标（特别覆盖全对角线 $R=G=B$ 以及四面体分界面 $R=G, G=B, B=R$ 边界点与极端 NaN/Inf 输入）；
  3. 验证 `SampleLutTetrahedral`（FP32）最大绝对误差 $< 10^{-6}$；
  4. 验证 `SampleBakedLut33Tetrahedral`（FP16）最大绝对误差 $< 5 \times 10^{-4}$，确保半精度编解码与递推差分 FMA 算子无阶跃跳变。
- **状态**：`OPEN` (挂起待统一验收)
- **后续动作**：在 `tests/native_color_unit/` 下编写独立测试可执行用例执行全量验证。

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

### ISSUE-M1-05: [架构联动/待实现] Step 2 cube_parser 与 domain_inv_span 零除法快路径对接契约
- **类型**：模块间接口契约 (Interface Contract)
- **描述**：在 `ParsedCubeLut` 中已预留 `domain_inv_span` 与 `UpdateDomainInvSpan()`。后续在编写 Step 2 `cube_parser.cpp` 时，必须在完成 `DOMAIN_MIN` / `DOMAIN_MAX` 的解析赋值后显式调用一次 `out_lut.UpdateDomainInvSpan()`，以使后续 Step 4/Step 5 的四面体查表热循环无缝激活零除法乘法快路径。
- **状态**：`OPEN` (挂起待 Step 2 实现联动)
