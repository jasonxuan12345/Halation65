# Halation65 鸿蒙 6/7 开发计划书（方案 B · 静态能力版）

> **文档角色**：Builder 交付物；指导 ArkTS + NDK 真机工程落地，不替代已冻结的 iOS V2.1 规范。  
> **方案 B 铁律**：相机**仅**请求 **P010 + HLG 单源**；色彩科学走 **FP16 双 LUT（IDT-LMT-ODT 折叠为 `33³` 烘焙）**；拍照走 **四帧对齐融合**；录像 **关闭帧纹理长驻缓存**（对标 iOS `CVMetalTextureCacheFlush` / 私有纹理池策略）。  
> **明确不做**：RAW 采集、向系统索要 8-bit 降级输入、无真机依据的性能/画质数字。  
> **SDK 基线**：与 `tools/CameraProbe/build-profile.json5` 一致——`targetSdkVersion: 26.0.0`，`compatibleSdkVersion: 6.0.0(20)`（HarmonyOS 6+ 可安装，开发与能力叙述以 **API 26 / HarmonyOS 7** 为准）。  
> **官方色彩管理参考**：[Camera Kit 色彩管理（ColorManagement）](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/arkts-apis-camera-colormanagement/)。

---

## 1. 与 iOS「松下 S9 对齐」的映射关系

| 维度 | iOS 已落地锚点（只读参照） | 鸿蒙方案 B 对应策略 |
|:---|:---|:---|
| 默认采集档位 | Tier-A：`10-bit HLG` + `3840×2160` 底座 | 同等：**P010 + BT.2020 HLG（Limited）** 单轨；无 Apple Log 分档 |
| 前端解码 / 中灰锚点 | `core/color/s9_signal_align.*`（`k_mid_gray_gain = 1.427546f`） | NDK 直接链 `core/color`；Shader 仅做 Limited→Full 与平面采样 |
| 同源拍照 | `doc/improve/20261210/Halation65_视频流同源拍照与相机质感算法规范_V2.1.md` 四帧环缓冲 + 陀螺仪 $H_{i\to0}$ | 同样 **4 槽位环形缓冲**；融合仅在快门路径触发 |
| 录像预览 | `Pass1MainOptical.metal` + `MicroPyramidResources` | 未来 `harmony/` 侧 GPU Pass 1；**录播共用输入，录像不保留跨会话大块缓存** |
| 静态成片（iOS 24MP 分支） | `doc/improve/Halation65 节点 M5.5 工程实施计划…md`（系统 HEIC + GainMap） | 鸿蒙 V1：**实验子项**，不阻塞主路径；见 §6 决策点 D4 |
| 能力摸底工具 | iOS `M0Harness` | `tools/CameraProbe`（已可枚举 `YCBCR_P010` / `YCRCB_P010` / `HEIC`） |

色彩内核以 `tests/native_color_unit/test_s9_signal_align.cpp` 与 `core/color/lut_baker.*` 为 **PC 侧唯一验收源**；鸿蒙层不得复制一套 HLG 数学。

---

## 2. 静态 CameraProbe 证据（截至文档编写时）

> 来源：用户汇总的**离线/静态**探测结果（非本仓库 JSON 落盘）；真机复测前不得写入「已验证 HLG」类表述。

| 机型 | P010 拍照峰值（面积约序） | 录像 P010 峰值 | 4K `3840×2160` P010 | 备注 |
|:---|:---|:---|:---|:---|
| SKY-AL00 | 报告 **3840×2160** | 报告 **60 fps** 上限档 | 在列 | 与其它三台一致语汇 |
| LCI-AL00 | 同上 | 同上 | 在列 | 同上 |
| CMM-AL00 | 同上 | 同上 | 在列 | 同上 |
| VOL-AL00 | 报告 **3072×3072**（面积大） | 报告 **60 fps** | **未知** | 方形峰值≠16:9 4K 已协商 |

**缺口（必须在 Sprint 0 补齐）**

1. **HLG / `ColorManagement` 是否可在 Preview + Video + Photo 输出链路上设为 BT.2020 HLG Limited**——当前 `CameraCapabilityProbe.ets` **仅枚举 `CameraFormat` 分辨率**，未探测色彩空间（见 `tools/CameraProbe/entry/src/main/ets/service/CameraCapabilityProbe.ets` → `peakSummary` / `formatLabel`）。
2. **本机仅一台真机**：所有时序、热控、编码器 QP 策略均标注为「待本机 + 机房复测」。
3. **HEIC / HEVC 编码能力**：Probe 已列 `HEIC` 拍照格式字符串，**未**验证编码器是否接受 GPU 侧 P010/ARGB 喂入及 HDR 元数据；输出规格在 §4 分「输入 / 处理 / 封装」三列写清。

复现与汇总命令：见 `tools/CameraProbe/offline_import_zh.md`（`node import.mjs batch` / 手录 CSV `templates/manual_devices.csv`）。

---

## 3. 方案 B 技术定案（输入 / 处理 / 输出分离）

### 3.1 输入（相机 → NDK/GPU）

| 项 | 定案 |
|:---|:---|
| 像素格式 | `CAMERA_FORMAT_YCBCR_P010` 或 `CAMERA_FORMAT_YCRCB_P010`（以本机 `createPreviewOutput` / `createVideoOutput` 协商结果为准） |
| 色彩空间 | **目标**：`ColorManagement` 设为 **BT.2020 HLG + Limited Range**（API 见官方 ColorManagement 文档）；**验收前状态：未验证** |
| 分辨率策略 | **默认交付底座 `3840×2160 @ 30 fps`**；60 fps 仅作能力储备，过 **G3 热控门禁** 后开放 |
| 画幅裁剪 | 与 iOS V2.1 相同逻辑：固定 16:9 源，UI 画幅（3:2 / 65:24 / 16:9）仅改 `cropRectUV`（规范见同源拍照 V2.1 §二） |

### 3.2 处理（GPU + `core/color`）

| 项 | 定案 |
|:---|:---|
| LUT | CPU 烘焙 `BakedLut33`（`core/color/lut_baker.cpp`），GPU `R16G16B16A16` 四面体插值（算法基线 `doc/specs/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md`） |
| 前端解码 | `DecodeFrontendSignalToLinearBt2020` / `S9HlgInverseOetf1D`（`s9_signal_align.h`） |
| 录像预览 | 与成片同源 Shader；**禁止**为省电降级 8-bit 相机流 |
| 帧缓存 | 预览：**短生命周期**外存纹理（OES / 多平面）；录像：**不**维持 iOS 式长期 `TextureCache`；四帧池仅在拍照模式或快门时_alloc（对齐 V2.1 PrivateBurstTextureRingBuffer 语义） |

### 3.3 输出（封装 / 系统相册）

| 通道 | 容器 | 位深 / 色彩 | 元数据 |
|:---|:---|:---|:---|
| 录像 | **HEVC**（`OH_AVCodec`） | V1 目标：**8-bit BT.709 Limited** 成片（**高采低出**：从 10-bit HLG 场景线性经 ODT 压至 SDR）；是否在 V2 打开 10-bit HLG 直出另立里程碑 | `colr` / HDR Vivid 相关原子 **待编码 PoC 后**再写验收阈值 |
| 拍照 | **HEIC** | V1 主路径：与预览同LUT 的 SDR 主图；Ultra HDR / Gain Map **不对齐 iOS M5.5 出厂能力**，单独实验轨 | EXIF 镜头信息保留；禁止手搓未文档化的增益图 |

---

## 4. 分期路线图、估时与退出门禁

> 估时按 **1 名主力 + PC 单测环境已就绪**；含 HarmonyOS 编译、签名、真机刷机；**不含**应用商店上架。

| 阶段 | 周期（人周） | 交付物 | 退出门禁（量化 / 可执行） |
|:---|:---|:---|:---|
| **H0** 能力收口 | 1.5 | CameraProbe 色彩扩展；本机 HLG 验证报告 JSON | G1：`ColorManagement` 设置成功且无回调警告；G1b：本机 `3840×2160` P010 @30fps **连续预览 ≥10 min** 无 `onError` |
| **H1** 色彩 NDK 移植 | 2 | `core/color` 链入 Harmony NDK；无 GPU | `tests/native_color_unit` 全绿；鸿蒙侧 JNI/NDK 薄封装 **0 算法分叉** |
| **H2** 4K30 录像 MVP | 3 | Preview + HEVC 录制；关闭长缓存 | G2：录制 **1080p 先行可选**，但默认档位必须达成 **4K30** 路径跑通；单段 **≥5 min** 无录制线程崩溃；文件可被系统播放器打开 |
| **H3** 同源四帧拍照 | 2.5 | 四帧融合 + HEIC 出图 | G4：快门到文件落盘 **< 500 ms**（仅统计本机，不上报跨机型）；连拍 5 张无 OOM；与录像切换 **无黑屏 > 1 帧**（主观 + 录屏） |
| **H4** 体验对齐 | 2 | 三画幅、拨盘 UI、LUT 切换双缓冲 | LUT 切换 CPU 烘焙 **不丢帧**（掉帧计数器=0，预览 ≥30fps）；画幅切换视野一致（对照 iOS `cropRectUV` 表） |
| **H5** 4K60 与 24MP 实验 | 2（可选） | 特性开关 | 见 §6 **G3 / D4**；未过门禁则 **功能关断**，非 8-bit 降级 |

**合计（至 H4 可发行 MVP）**：约 **11 人周**；含 H5 约 **13 人周**。

---

## 5. 首 Sprint（Sprint 0，建议 2 周）

**目标**：把「静态 P010 列表」推进到「本机 HLG 是否成立」的布尔结论，并敲定 4K30 预览最小工程骨架。

| 序号 | 任务 | 仓库锚点 | 完成定义 |
|:---|:---|:---|:---|
| S0-1 | CameraProbe 增加 **ColorManagement 探测**（可读枚举、当前会话色彩空间、设置 HLG 成败回写 `warnings`） | `tools/CameraProbe/entry/src/main/ets/service/CameraCapabilityProbe.ets`、`ProbeTypes.ets` | 导出 JSON 含 `colorSpaces[]` / `hlgSetOk: boolean` |
| S0-2 | 本机跑通 Probe HAP | `tools/CameraProbe/build-profile.json5`、`entry/src/main/ets/pages/Index.ets` | 生成 `camera_probe_report.json` 入库或手录 CSV |
| S0-3 | 新建鸿蒙主工程骨架（占位） | 建议 `harmony/Halation65/`（**尚不存在**，本 Sprint 只创建目录与 `README` 占位，避免与 `tools/CameraProbe` 混淆） | `hvigorw assembleHap` 编译通过 |
| S0-4 | NDK 链接 `core/color` 空跑单测 | `core/color/CMakeLists.txt`、`tests/native_color_unit/` | 交叉编译或 host 测保持全绿 |
| S0-5 | 4K30 **仅预览** PoC（无 LUT） | 新模块 `harmony/.../camera/PreviewSession.ets` | P010 预览 30fps，分辨率 `3840×2160` 或本机协商最大值文档化 |

**Sprint 0 不做的**：完整 HEVC、四帧融合、24MP、4K60 默认开启。

---

## 6. 决策点与硬性门禁

| ID | 决策问题 | 触发条件 | 选项 A（推荐） | 选项 B | 默认 |
|:---|:---|:---|:---|:---|
| **D1** | HLG 能否绑定 P010 预览/录像 | Sprint 0 结束 | 继续方案 B | **暂停主工程**，提请华为工单 / 文档复核 | 无 HLG 则 **不启动 H2** |
| **D2** | 4K 底座 vs VOL 方形峰值 | 本机为 VOL 或协商非 16:9 | 坚持 16:9 `3840×2160`，接受裁切/视野变窄 | 记录 per-device 最大 16:9 P010 档 | **4K30 16:9 优先** |
| **G3** | 是否默认开放 4K60 | 本机 5 min 4K60 预览 + 录制温升与丢帧 | 设置项默认 **关** | 营销版开启 | **门禁未过则隐藏 60fps** |
| **D4** | 24MP 实验轨 | P010 最大面积 > `3840×2160` 且 HEIC 支持 | 仅实验室开关；四帧融合分辨率 **不超过** 协商 P010 最大矩形 | 放弃，维持 ~12MP 出图 | **不进入 H4 阻断项** |
| **D5** | HEVC 8-bit vs 10-bit 成片 | H2 编码 PoC | V1：8-bit SDR 高采低出 | V2：10-bit HDR 直出 | **V1** |

---

## 7. 风险登记（静态阶段）

| 风险 | 影响 | 缓解 |
|:---|:---|:---|
| **HLG 未验证** | 方案 B 输入链不成立 | Sprint 0 必做 D1；Probe 写清 API 返回值 |
| **单机样本** | SKY/LCI/CMM/VOL 结论不可推广 | 机房 JSON 导入 `tools/CameraProbe/data/`；版本号写入报告 |
| **VOL 4K 未知** | 默认 4K 底座协商失败 | per-device 表；UI 显示实际协商分辨率 |
| **热控 / 4K60** | 默认 60fps 导致降亮度、丢帧 | G3 关断；先 4K30 交付 |
| **HEVC 颗粒 + 三频段** | 码率尖峰丢帧 | 沿用架构书 QP 窗口思想（`doc/Archive/鸿蒙/…/v5.0.md` §空间域）；**阈值待 H2 实测** |
| **色彩双重 OOTF** | 暗部发灰、高光过饱和 | 严禁 Shader 再乘显示 OOTF；以 `test_s9_signal_align.cpp` 为回归 |
| **与 iOS 分叉** | 维护成本 | `core/color` 单源；鸿蒙禁止复制 LUT 烘焙逻辑 |

---

## 8. 仓库锚点索引（实施时只改下列域）

```text
Halation65/
├── core/color/                          # 色彩科学唯一源码（鸿蒙 NDK 静态链接）
│   ├── s9_signal_align.{h,cpp}          # HLG / 前端解码 Tier-A
│   ├── lut_baker.{h,cpp}                # FP16 双 LUT 烘焙
│   └── cst_transform.{h,cpp}            # HLG 逆 OETF、kappa
├── tests/native_color_unit/               # PC 回归（含 test_s9_signal_align.cpp）
├── tools/CameraProbe/                     # 能力探测 HAP（API 26）
│   ├── build-profile.json5
│   ├── offline_import_zh.md
│   └── entry/src/main/ets/service/CameraCapabilityProbe.ets
├── doc/improve/20261210/
│   ├── Halation65_iOS视频信号对齐松下S9_VLog管线技术规范_V2.1.md
│   └── Halation65_视频流同源拍照与相机质感算法规范_V2.1.md
├── doc/specs/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md
├── doc/Archive/鸿蒙/鸿蒙原生_Real-Time_LUT_影像引擎技术架构书/  # 历史 v5.x，GPU/编码细节参考
├── ios/                                   # 仅参照，方案 B 不在此分支开发
└── harmony/                               # [待建] 鸿蒙主应用（Sprint 0 起）
```

CMake 占位：`CMakeLists.txt`（根目录）当前仅 `src/bake_om_vlog_lut.c`，**不**承载主应用；主工程以 DevEco `harmony/` 模块为准。

---

## 9. 验收清单（MVP = H4 完成）

- [ ] **输入**：仅 P010；色彩管理 API 显示 HLG Limited；无 8-bit 相机格式回退。
- [ ] **色彩**：切换官方样例 `.cube`（`input/*.cube`）中灰不跳变（人工 + `native_color_unit` 对齐）。
- [ ] **录像**：默认 **4K30 HEVC**；设置内 60fps 受 G3 控制。
- [ ] **拍照**：四帧融合 HEIC；与录像同 LUT、同 `cropRectUV`。
- [ ] **缓存**：录像路径无长期纹理缓存；拍照四帧池在 idle 释放。
- [ ] **文档**：每台新机型一份 Probe JSON 或 CSV 行，注明 `sdkApiVersion` 与 `displayVersion`。
- [ ] **24MP**：若启用，必须在设置标注「实验」且过 D4 评审。

---

## 10. 文档维护

| 字段 | 值 |
|:---|:---|
| 方案代号 | **B**（P010+HLG 单源 / FP16 双 LUT / 四帧拍照 / 录像关缓存） |
| 关联 TASK_SPEC | `.ai/TASK_SPEC.md` → `doc/HarmonyOS.md` |
| 禁止项 | RAW；8-bit 相机输入；编造帧率/延迟/ΔE 数值 |
| 下次更新触发 | D1 本机 HLG 结论；H2 首条 HEVC 样片；G3 温升复测 |