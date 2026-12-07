# Batch 1 真机验证

前置：Batch 0 已经用户确认真机 PASS。本批对应 PoC 1–2。2026-12-03 真机功能 Review 已通过并保留性能待办；后续 Batch 2 已实现和回传真机材料，尚未放行。最新结论见 [M0 真机验证记录](<../../../doc/record/M0/M0真机验证记录.md>)，原始材料见 [tests/m0/batch1](../../../tests/m0/batch1/)。

以下为 `0833717` 对应的原始操作流程与统计口径；后续窗口隔离及优化配置复测见 [Batch 2 真机验证](Batch2-真机验证.md)。

2026-12-03 用户确认豁免 GitHub 虚拟化 M1 上的耗时超限。CI 显式启用 `M0_WAIVE_VIRTUALIZED_BAKER_TIMING=ON`：仍运行全部 CTest、记录原始均值/P50/P99，并将超限项标记 `WAIVED`；精度、烘焙状态和零动态分配依旧是硬门禁。该选项默认关闭，不改变普通构建的性能阈值，不代表真机性能验收通过。回归与打包统一使用 Xcode 27 ARM64 镜像。

1. 从本次 Actions 下载 `Halation65M0-unsigned.ipa`，按 Batch 0 的 Sideloadly 流程安装。首次打开会逐物理镜头探测，完成前稍候。
2. 确认默认后置广角的采集状态与档位。分别选 S AppleLog、A HLG、B Mock，点击「应用采集配置」；不支持的组合会明确禁用。`forceTierBMock` 强制显式 `.sRGB + 420v`。
3. 在 S/A 的 `x420` 档打开条纹，面对均匀渐变白墙，点击「保存当前验身条纹 PNG」。截图直接读取 GPU 渲染结果，条纹亮度取原始最近邻像素，避免线性采样制造假的中间码值；截图是 1080×1920 的显示采样，不是完整 4K 原始帧。
4. 切回正常 LUT，手动快速拖动白平衡滑块，再执行「10 秒 / 60Hz LUT 自动扫频热切压测」。建议各档及 24/30/60 fps 分别运行；每次切配置都要点击应用。留意画面撕裂、卡顿与错误计数。
5. 最后点击「导出 Batch 1 报告」，从「文件 → 我的 iPhone → Halation65 M0 → M0Reports」拷回 `m0_batch1_report.json` 和对应 PNG。报告保留本次启动的镜头/档位历史及各次压测；退出 App 前导出。

报告中的 `bakeMS` 仅计 C++ Bake，纹理上传与校验不计入烘焙耗时。`tickIntervalMS` / `ticks` / `elapsedSeconds` 如实反映定时器实际节奏，不将请求 60Hz 等同于实际完成 600 次。`slotContentionAttempts` 是无法立即取得空槽而跳过的更新次数，没有阻塞等待。帧统计是本次启动的累计值，压测使用 `renderBaseline` 与 `renderEnd` 的差量。相机丢帧、在途上限丢帧、无 drawable 丢帧分项记录。

每个 GPU 完成帧对整张 LUT 的 35,937 个 RGBA16F 节点计算校验和，与 CPU 烘焙后的校验值比对；不匹配累加 `tearingErrors`。这是完整负载的校验和检测，不能替代目视验收，也不是数学上无碰撞的完整性证明。相机 `CVPixelBuffer` 和两张 `CVMetalTexture` 由映射对象持有至 GPU 完成。三槽使用单个 64 位原子状态字，把三索引、写预留和 GPU 引用计数一起 CAS，扩展指导书的 8 位索引示意以覆盖多个在途世代，防止 CPU 索引换走后过早覆盖 GPU 在用纹理。

能力表只枚举非虚拟的物理广角/超广角/长焦，包含前后摄。每个 UHD 格式、帧率、色彩组合设置后重新读取动态 `availableVideoPixelFormatTypes`。ProRes 的结果是强制硬件的 4K 会话创建/帧率属性/预热/硬件属性查询结果，持续吞吐、编码 MOV 与标签验证属于 Batch 3。EDR 报告记录当前屏幕的潜在和当前 headroom，本批 SDR 预览不启用 EDR。Camera Control 记录 `supportsControls`，完整交互接入属于后续节点。

验收要求：Actions 两个 Job 全绿、iOS 构建零 warning/error；S/A/B 能力表完整；白墙 x420 条纹无截断；热切无可见撕裂、`tearingErrors` 与 GPU/映射/格式/烘焙错误为 0。真机报告与 PNG Review 放行后才进入 Batch 2。
