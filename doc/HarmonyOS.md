# Halation65 鸿蒙 6/7 开发计划书（方案 B · 静态能力版）

> **文档角色**：Builder 交付物；指导 ArkTS + NDK 真机工程落地，不替代已冻结的 iOS V2.1 规范。  
> **方案 B 铁律**：相机**仅**请求 **P010 + HLG 单源**；色彩科学走 **FP16 双 LUT（IDT-LMT-ODT 折叠为 `33³` 烘焙）**；拍照 **常驻四帧环缓** 防鬼影；录像 **关闭四帧长驻与跨会话纹理池**（对标 iOS `CVMetalTextureCacheFlush`）。  
> **成片目标（拟定，待 H2 PoC）**：录像 **HEVC Main10 + BT.2020 HLG**；**禁止**把 8-bit SDR 标成默认交付偷换「高采低出」；**不提供 SDR 备选或降级开关**，D5 未过则 **停该档**，不静默改 8-bit。  
> **明确不做**：RAW 采集、向系统索要 8-bit 相机输入、无真机依据的性能/画质数字。  
> **SDK 基线**：与 `tools/CameraProbe/build-profile.json5` 一致——`targetSdkVersion: 26.0.0`，`compatibleSdkVersion: 6.0.0(20)`（HarmonyOS 6+ 可安装；能力叙述以 **API 26 / HarmonyOS 7** 为准）。  
> **官方色彩管理**：[Camera Kit ColorManagement](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/arkts-apis-camera-colormanagement/)。  
> **原生桥接**：ArkTS ↔ `core/color` 仅经 **Node-API（N-API）** 薄封装，**不用 JNI**。

---

## 1. 与 iOS「松下 S9」对齐映射

| 维度 | iOS 锚点（只读） | 鸿蒙方案 B |
|:---|:---|:---|
| 默认采集 | Tier-A：**10-bit HLG** + **3840×2160** | **P010 + BT.2020 HLG（Limited）** 单轨 |
| 前端解码 / 中灰 | `core/color/s9_signal_align.*`（`k_mid_gray_gain = 1.427546f`） | NDK 直链 `core/color`；GPU 仅 Limited→Full 与采样 |
| 同源拍照 | `doc/improve/20261210/Halation65_视频流同源拍照与相机质感算法规范_V2.1.md` 四帧环缓 + 陀螺仪 $H_{i\to0}$ | **快门路径常驻 4 槽**；录像模式 **不分配/不保留** 四帧池 |
| 录像预览 | `Pass1MainOptical.metal` + `MicroPyramidResources` | 未来 `harmony/` GPU Pass 1；LUT 输出变换与编码帧 **同一时钟域**（音画同步 PoC 在 H2） |
| 静态高像素 | M5.5 系统 HEIC + GainMap（iOS） | 默认可交付 **4K 原生约 829 万像素**（`3840×2160`）；**24MP 仅 D4 实验**：在 **同一 4K P010 输入** 下用 **四帧融合重建** 出图，与 **单帧放大** 做画质对比，**不要求** 向相机索要更大矩形 |
| 能力摸底 | iOS `M0Harness` | `tools/CameraProbe`（静态枚举 P010/HEIC 字符串）；**本计划不扩 Probe** |

色彩内核以 `tests/native_color_unit/test_s9_signal_align.cpp` 与 `core/color/lut_baker.*` 为 PC 侧唯一回归源；鸿蒙层禁止复制 HLG / LUT 烘焙数学。

---

## 2. 静态 CameraProbe 证据（HarmonyOS 7 · API 26）

> 来源：用户汇总 **离线静态** 报告（非仓库 JSON）；**无任何机型 HLG 已验证**；结论不可外推，仅作协商上限参考。

| 机型 | P010 拍照峰值（面积） | 录像 P010 | `3840×2160` P010 | 备注 |
|:---|:---|:---|:---|
| SKY-AL00 | **3840×2160** | **≤60 fps** 报告上限 | 在列 | 与 LCI/CMM 同语汇 |
| LCI-AL00 | 同上 | 同上 | 在列 | 同上 |
| CMM-AL00 | 同上 | 同上 | 在列 | 同上 |
| VOL-AL00 | **3072×3072** | **≤60 fps** | **未知** | 方幅峰值 ≠ 已确认 16:9 4K |

Probe 实现锚点：`tools/CameraProbe/entry/src/main/ets/service/CameraCapabilityProbe.ets`（`formatLabel` / `peakSummary` 仅分辨率·像素格式，**未**调用 ColorManagement）。

**H0 必须在本机主工程补齐（不靠改 Probe）**

1. `ColorManagement` 能否在 Preview / Video / Photo 设为 **BT.2020 HLG Limited**（读写 API 行为写入工程内 `docs/device_hlg_report.md`，布尔结论供 **D1**）。
2. **10-bit 梯度回读**：全屏阶梯或 TestPattern 经 P010→GPU→回读，确认非 8-bit 量化轨（通过/不通过，不上报虚构 ΔE）。
3. **单机**：时序、热控、编码 QP 一律标「待本机实测」。
4. **HEIC**：Probe 仅证明存在 `HEIC` 格式名；**输入**（相机 P010 最大矩形）与 **输出**（融合后写入 HEIC 的位深/色彩）须在 H3 分别验收，PoC 前不写「10-bit HEIC 已支持」。

复现静态表：`tools/CameraProbe/offline_import_zh.md`（`import.mjs` / `templates/manual_devices.csv`）。

---

## 3. 输入 / 处理 / 输出（术语分离）

### 3.1 输入（相机 → NativeImage / GPU）

| 项 | 定案 |
|:---|:---|
| 像素格式 | `YCBCR_P010` / `YCRCB_P010`（以 `createPreviewOutput` / `createVideoOutput` 协商为准） |
| 色彩 | **目标** ColorManagement → **BT.2020 HLG Limited**；**状态：未验证** |
| 分辨率 / 帧率 | **默认交付 `3840×2160 @ 30 fps`（约 829 万像素/帧）**；60 fps **仅储备**，过 **G3** 才开放 |
| 画幅 | 固定 16:9 源；UI 3:2 / 65:24 / 16:9 只改 `cropRectUV`（V2.1 §二） |

### 3.2 处理（GPU + `core/color` + Node-API）

| 项 | 定案 |
|:---|:---|
| LUT | CPU `BakedLut33`（`lut_baker.cpp`）；GPU `R16G16B16A16` 四面体插值（`doc/specs/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md`） |
| 前端 | `DecodeFrontendSignalToLinearBt2020` / `S9HlgInverseOetf1D`（`s9_signal_align.h`） |
| 桥接 | `entry/src/main/cpp/napi/`（注册 `core/color`；**禁止** JNI） |
| 预览 / 录像 | 同源 Shader；**禁止**请求 8-bit 相机流省电 |
| 帧资源 | **拍照模式**：四帧池 **常驻**直至 idle 释放；**录像模式**：**关**四帧池与 iOS 式长期 `TextureCache` |

### 3.3 输出（封装 / 相册）

| 通道 | 拟定目标 | 输入 vs 输出 | 验收前置 |
|:---|:---|:---|:---|
| **录像** | **HEVC Main10，BT.2020 HLG**（`OH_AVCodec`） | **入**：P010 HLG 场景线；**出**：10-bit HLG 比特流 + 元数据（具体原子 **H2 PoC 后** 列举） | 文件可被系统播放器识别为 HDR/HLG 或文档化例外；**默认交付不得为 8-bit SDR** |
| **拍照** | **HEIC** 主图与预览 **同 LUT / 同 crop** | **入**：协商 P010 矩形（默认 **4K 16:9**，与预览同源）；**出**：位深 **待 H3 PoC**（禁止假设 8-bit）；Ultra HDR / GainMap **不做 iOS 对标** | 连拍 5 张无 OOM；D4 开启时 **四帧重建高像素**，非更大采集 |

---

## 4. 路线图、估时、退出门禁

> 人力：**1 主力** + PC `native_color_unit` 已绿；含签名与真机调试；不含上架。  
> **至 H4 可发行 MVP：约 11 人周**；含可选 **H5：约 13 人周**。

| 阶段 | 人周 | 交付物 | 量化退出门禁 |
|:---|:---|:---|:---|
| **H0** 本机能力收口 | 1.5 | 可编译主工程 HAP；HLG 设置 + 10-bit 梯度回读报告 | **G1**：HLG 设置成功且无 `onError` 警告；**G1b**：`3840×2160` P010 **@30 fps 预览 ≥10 min** 无崩溃；**G1c**：梯度回读 **通过/不通过** 记录在案 |
| **H1** `core/color` 进包 | 2 | Node-API 链 `core/color`；无 GPU 成片 | `tests/native_color_unit` 全绿；**零算法分叉** |
| **H2** 4K30 录像 MVP | 3 | Preview + **Main10 HLG** 录制；录像路径 **关四帧池** | **G2**：默认 **4K30** 端到端；单段 **≥5 min** 无录制线程崩溃；LUT 变换与编码 **音画同步 PoC**（录屏 + 节拍器，主观无可见漂移，**不写 ms 常数**） |
| **H3** 同源四帧拍照 | 2.5 | 常驻四帧融合 + HEIC | **G4**：本机快门至落盘 **<500 ms**（仅本机）；录像↔拍照切换 **无黑屏 >1 帧**（录屏） |
| **H4** 体验对齐 | 2 | 三画幅、拨盘、LUT 双缓冲 | 预览 **≥30 fps**；LUT 切换掉帧计数 **=0**（本机） |
| **H5**（可选） | 2 | 4K60 + 24MP 实验开关 | **G3** / **D4** 未过则 **关断**，**不得** 8-bit 相机或 8-bit 默认成片偷降 |

---

## 5. 首 Sprint（Sprint 0 · 建议 2 周）

**目标**：**不改 `tools/CameraProbe`**，直接落地 **可编译主工程**，在本机得到 **HLG 是否成立** 与 **4K30 纯预览** 布尔结论。

| ID | 任务 | 仓库锚点 | 完成定义 |
|:---|:---|:---|:---|
| **S0-1** | 新建鸿蒙主工程模块 | **`harmony/Halation65/`**（新建；与 Probe 分离） | `hvigorw assembleHap` **Exit 0** |
| **S0-2** | ColorManagement + P010 预览会话 | `harmony/.../camera/PreviewSession.ets` + 官方 ColorManagement API | 本机报告：`hlgSetOk`、协商分辨率、warnings[] |
| **S0-3** | 10-bit 梯度 / 回读 PoC | GPU 全屏阶梯 + CPU 或 GPU 读回 | `gradient10bitOk: boolean` 写入 `docs/device_hlg_report.md` |
| **S0-4** | Node-API 空模块链 `core/color` | `core/color/CMakeLists.txt`、`tests/native_color_unit/`、`harmony/.../cpp/napi/` | 交叉编译通过；host 单测仍全绿 |
| **S0-5** | 4K30 仅预览（无 LUT、无 HEVC） | 同上 Preview 链路 | **30 fps**；`3840×2160` 或本机最大 16:9 P010 **文档化** |

**Sprint 0 不做**：改 Probe、HEVC、四帧融合、24MP 默认、4K60 默认。

---

## 6. 决策点与门禁

| ID | 问题 | 触发 | A（推荐） | B | 默认 |
|:---|:---|:---|:---|:---|
| **D1** | HLG 能否绑 P010 | Sprint 0 结束 | 继续方案 B | 暂停 H2，提华为工单 | **无 HLG → 不启 H2** |
| **D2** | 4K 16:9 vs VOL 方幅 | 本机 VOL 或协商非 16:9 | 坚持 `3840×2160`，接受裁切 | per-device 最大 16:9 表 | **4K30 16:9 优先** |
| **G3** | 默认 4K60 | 本机 5 min 4K60 预览+录温热 | 设置 **关** | 营销开 | **未过 G3 → 隐藏 60fps** |
| **D4** | 24MP 实验（四帧重建 vs 单帧放大） | H3 四帧融合 + HEIC PoC 过 | 实验室开关：4K 源 **四帧重建** 到目标像素，并保留 **单帧放大** 对照 | 仅维持 4K 单帧 HEIC | **不阻断 H4** |
| **D5** | 录像成片 Main10 HLG | H2 编码 PoC | **唯一交付：HEVC Main10 + BT.2020 HLG** | — | **PoC 失败则停 H2，无 SDR 备选** |

**829 万 vs 24MP**：默认可交付成片对标 **4K 原生**（`3840×2160`）；**24MP 不是更大 P010 输入**，而是 D4 下 **同一 4K 四帧重建** 的实验出图，不与默认 4K 混称。

---

## 7. 风险（静态阶段）

| 风险 | 缓解 |
|:---|:---|
| HLG 未验证 | H0 主工程 + D1 |
| 单机四机型静态表 | 新机型只增 Probe 导入 CSV/JSON，不写「已验证」 |
| VOL 4K 未知 | UI 展示协商结果，D2 |
| 4K60 热控 | G3 关断；先 4K30 |
| Main10 编码器不支持 HLG | D5：**停 H2**，记录 PoC；禁止静默 8-bit 或 SDR 偷换 |
| HEIC 出图位深不明 | H3 分轨测 **输入矩形** vs **HEIC 编码配置** |
| 色彩双重 OOTF | 回归 `test_s9_signal_align.cpp` |

---

## 8. 仓库锚点

```text
Halation65/
├── core/color/                    # 色彩唯一源码（NDK 静态链）
├── tests/native_color_unit/       # PC 回归
├── tools/CameraProbe/             # 静态能力 HAP（本计划不扩功能）
│   └── build-profile.json5        # API 26 基线
├── doc/improve/20261210/          # iOS V2.1 拍照 / S9 信号规范
├── doc/specs/节点 M1 开发指导书_…md
├── CMakeLists.txt                 # 仅 bake_om_vlog_lut，非主 HAP
└── harmony/Halation65/            # [Sprint 0 新建] 主应用 + napi/
```

历史 GPU/编码细节可参考 `doc/Archive/鸿蒙/…/v5.0.md`；**不与本方案 B 默认交付冲突时**才引用。

---

## 9. MVP 验收（H4）

- [ ] **输入**：仅 P010；ColorManagement 为 HLG Limited；无 8-bit 相机回退。
- [ ] **处理**：`core/color` 单源；Node-API 无 JNI；拍照四帧 **常驻**，录像 **关** 四帧池。
- [ ] **录像**：默认 **4K30**；成片 **Main10 HLG**（D5 未过则该档不交付）；60fps 受 G3。
- [ ] **拍照**：HEIC；**输入/输出位深** 在发布说明中写清；D4 24MP 为 **四帧重建实验**，非更大采集。
- [ ] **LUT**：切换 `input/*.cube` 中灰不跳变；H2 音画同步 PoC 通过。
- [ ] **机型**：新设备一条 Probe CSV 或 JSON 行（`sdkApiVersion` / `displayVersion`）。

---

## 10. 维护

| 字段 | 值 |
|:---|:---|
| 方案 | **B**（P010+HLG / FP16 双 LUT / 拍照四帧常驻 / 录像关池 / 拟定 Main10 HLG） |
| TASK_SPEC | `.ai/TASK_SPEC.md` → 本文 |
| 禁止 | RAW；8-bit 相机；编造 fps/ms/ΔE |
| 更新触发 | D1 结论；H2 首条 Main10 样片；H3 HEIC 位深 PoC；G3 |