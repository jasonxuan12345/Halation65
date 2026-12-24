# H1 · `core/color` 离线验收（鸿蒙 Halation65）

## 本阶段交付

- Node-API 链接 `core/color`，与 PC `tests/native_color_unit` 零算法分叉。
- 独立页面 `ColorH1`：一键复制验收报告；**不依赖 H0 预览/采集**。
- **测试 A**：`IDT=HLG` → `ODT=HLG`，无创意 LUT（`base/look` 强度 0），与 `RunH1NeutralHlgRegression` 同源配方。
- **测试 B**：`IDT=HLG` → `ODT=Rec709 Filmic`，`RGBA16F` 双 LUT 诊断；可用内置参考 LUT 或导入 `.cube`。**不得**把测试 B 结果标称为 HLG 成片。
- DR-008：`ODT=HLG` 时拒绝非零 Rec.709 Base/Look 强度（host `test_h1_host` 与 UI 测试 A 一致）。

## 不在 H1（留给 H2 及以后）

| 能力 | 节点 |
|:---|:---|
| GPU 四面体采样、预览实时 LUT | H2 |
| 录像 HEVC Main10 + BT.2020 HLG 编码与 D5 门禁 | H2 |
| 预览/录像 LUT 三槽双缓冲、音画同步 PoC | H2 |
| 拍照四帧环缓、HEIC 落盘 | H3 |

H1 仅 CPU 烘焙与离线报告；Orchestrator 负责 host 全量色彩回归签名与真机 HAP 安装。