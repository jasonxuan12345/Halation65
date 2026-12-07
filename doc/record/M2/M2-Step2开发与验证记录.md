# M2 Step 2 开发与验证记录

日期：2026-12-05。范围：物理单摄 UHD 定配、S/A/B 路由、两级睡眠、GPU 三帧非阻塞流控。保留 Step 1 严格频率门禁未通过的原始结论。

## 实现

- 继续复用 M0 的能力探测和渲染编码。选择器拒绝虚拟设备、非 UHD/24/30/60 路线和不支持 standard 防抖的格式；S/A/B 依次匹配 Apple Log/HLG/sRGB，forceTierBMock 只选择 420v+sRGB。
- 首次或显式换镜头/格式时，按 activeFormat → 关闭自动 HDR → activeColorSpace → 固定帧时长配置。重复启动相同路线不重设视频格式/时长；录制音频变化仅更新音频输入输出。睡眠、唤醒不调用此重配路径。
- 新增四态 `StreamPowerState`。60fps 档同时满足无活动 8s 与陀螺仪角速度范数低于 0.05 rad/s 持续 8s 后，采集回调丢奇数帧，保持 sensor 60fps 和约 30fps 的实时 GPU 预览。没有新鲜运动数据时不假定静止。点击、滑动及长按均计作触摸活动，按住屏幕时不因空闲时长睡眠；移动恢复全帧转发，不故意等待 GPU 或重启 session。
- 45s 无活动或机身朝下进入深睡眠，先遮罩，再缓存 ISO/曝光/对焦/白平衡、停止采集并排空 GPU。录制中不自动睡眠。计时使用 systemUptime，避免系统时间调整影响门槛。
- 深睡眠恢复在同一物理设备/格式上先钳位并设置控制，再 startRunning。白平衡逐通道限制在 `[1, maxWhiteBalanceGain]`，非有限值回退到合法下界；ISO/曝光时长/对焦位置也限制在硬件范围内。自定义 WB/对焦不支持时使用受支持的 locked 模式，报告记录支持状态。
- `MetalRenderer.swift` 为实际编码路径提供 Semaphore(3) 非阻塞准入，替换 LUT 环里的帧信号量。每个成功准入均在异常退回或 GPU 完成后归还。
- 唤醒门控关联同一帧的 GPU 成功与真实 presentedTime>0；不同帧不能拼接，失败/丢弃/重复/旧代际回调不能触发揭幕。第二个有效呈现帧后遮罩淡出 120ms，之后恢复此前自动控制；用户原有手动锁定模式保留。
- 测试 App 增加第二帧遮罩、50 次深睡眠循环，并导出 `m2_step2_report.json`。保留原 Batch 3 MOV/热状态探针，旧报告同时导出。

白平衡越界会触发异常，手动对焦也必须检查硬件支持，依据 [Apple 白平衡 API](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setwhitebalancemodelocked%28with%3Acompletionhandler%3A%29) 和 [手动对焦支持](https://developer.apple.com/documentation/avfoundation/avcapturedevice/islockingfocuswithcustomlenspositionsupported)。帧揭幕使用实际呈现回调，依据 [MTLDrawable presentedTime](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)。

## 自动验证

`tests/ios_m2_step2/main.swift` 编入现有 Actions 的 ARM64 Job，使用 Swift 5 模式、优化编译与 warnings-as-errors。覆盖 8s/45s 边界、未知运动数据、录制态保护、60→30 隔帧、迟到回调、WB 非有限值、相同帧双事件、第二帧门控、乱序/重复/失败/旧代际回调及三帧准入/归还。

Windows 无 Swift/iOS 工具链；已在 Apple Silicon / Xcode 27.1 云端验证。最终代码为 `983c3f823e4c99de2bb46067f712d2562e9fe387`，分支 `codex/ios-m2-step2`，[Actions #29](https://github.com/jasonxuan12345/Halation65/actions/runs/47474696235) 两个 Job 全绿：iOS arm64 Release 编译零告警、IPA 打包上传成功，新增纯 Swift 检查 **37/37**，三槽/ABI **2/2**，M1 ARM64 回归 **9/9**。原有虚拟机吞吐豁免不扩展到真机验收；本轮未修改 M1 核心。原始 Step 1 报告在 Git 中的 SHA-256 与回传字节一致，频率未通过结论保留。

首轮 #28 已双绿；交付前补齐点击以外的拖动/长按活动判定及回归后，#29 完整重编译通过。真机请使用 [#29 测试包](https://github.com/jasonxuan12345/Halation65/actions/runs/47474696235/artifacts/15913124154)，解压后用 Sideloadly 签名安装，并核对 App 顶部 Git 为 `983c3f8`。本记录后续更新仅涉及文档，不改变该测试包中的代码。

## 真机操作

1. 安装新 IPA，选后置物理广角、4K60，先应用正常支持档；再开启 forceTierBMock 并应用，导出报告核对 `forceTierBMock=true`、`pixelFormat=420v`、`activeColorSpace=sRGB`。
2. 开启自动睡眠，固定设备且保持屏幕朝上/朝前。8 秒后应出现 light 状态、连续约 30fps 预览；观察无亮度跳变和重新对焦。移动或触摸应恢复。`captureAudit.lightDropped` 为主动隔帧，单独于采集丢帧/GPU 在途丢帧统计。
3. 连续静置 45 秒应显示“轻触唤醒取景”；也可使用手动深睡眠按钮。触摸后应先产生两个有效呈现帧，再淡出遮罩，之后恢复自动控制；观察无黑屏或过曝闪烁。
4. 点击 **“50 次深睡眠 / 第二帧揭幕验证”**。测试临时禁用自动锁屏，结束后恢复原设置并自动导出。报告应有至少 50 条成功 deep 记录、零失败、每条 `validPresentedFrames>=2`、`configurationUnchangedAcrossWake=true`，且自动控制恢复完成。
5. 从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”取回 `m2_step2_report.json`。测试按钮只加速进入睡眠，不替代 8/45 秒实际门槛验证及人眼画面检查。自动循环通过也不宣称图像观感、功耗或所有设备兼容性已验收。

本步不调整 Step 1 的频率门禁，不重写 M1 色彩核心，不引入新的渲染 Pass 或独立重复管线。本轮 S/B 真机报告和用户观感已确认，结论见下节。

## 2026-12-05 S/B 真机验收

结论：**当前设备 S AppleLog 与强制 B 两条路径的 Step 2 验收通过，性能后续项保留。** 被测版本 `983c3f8`，设备 `iPhone18,2`，iOS 27.3。用户在本轮对话明确确认：“两档均未观察到这些异常”，对应轻睡眠切换与深睡眠揭幕后的亮度闪烁、黑帧/白闪及明显对焦重搜；这是用户观感证据，不是从 JSON 推断。

原始材料：[S 档目录](<../../../tests/m2/step2_S>)、[B 档目录](<../../../tests/m2/step2_B>)，每档三份 JSON；[结构化审核及六份原件 SHA-256](<../../../tests/m2/step2_review.json>)。原文件字节保持不变，已交叉检查三份报告的提交版本、睡眠/唤醒记录与当前配置。

- S 为物理广角 3840×2160@60、Apple Log (`rawValue:3`)、x420、forceTierBMock=false；B 为同一物理设备 UHD60、sRGB (`rawValue:0`)、420v、forceTierBMock=true。实际 standard 防抖均为 rawValue 1，自动 HDR 调整关闭。
- 两档各 **52/52 次深唤醒成功**，包含 2 次自然 45s 深睡眠及 50 次加速循环，失败为 0。104 次唤醒均有 2 个有效 GPU 完成并呈现帧、控制恢复完成和配置未变化记录。
- S 自动轻睡眠 5 次，进入时空闲 `8.056–8.112s`；B 3 次，`8.053–8.087s`。自然深睡眠两档各 2 次，S `45.169–45.173s`，B `45.150–45.154s`；自然深睡眠均确认 sessionRunning=false。
- 轻睡眠到自然深睡眠的连续区间：S 两段接收/转发/主动丢弃分别为 `2217/1109/1108`、`2221/1111/1110`；B 为 `2220/1110/1110`、`2218/1109/1109`。证明约一半回调转发；所有状态快照的采集帧时长仍为 `1/60s`，configurationCount 始终为 2，睡眠/唤醒未增加配置次数。
- 104 次唤醒记录的 WB 三通道均有限且位于 `[1,4]`；S 实测范围 `1–2.4267578`，B `1–2.8688965`。
- 主报告中 S 校验 7,797 个成功渲染帧，B 8,347 帧；GPU、映射、格式、撕裂错误及 NaN/Inf/负值均为 0，最大在途帧数为 3。辅助报告也未出现这些错误。

性能后续项不改写为通过：S 唤醒 P50 `436.782ms`、最大 `544.606ms`；B P50 `723.056ms`、最大 `2742.628ms`（第 35 次，上海时间 12:25:57）。wakeMS 包括恢复、等待呈现、120ms 淡出和控制恢复，不是纯 GPU 耗时；报告无法定位长尾来自哪一阶段。累计采集 OutOfBuffers 丢帧 S/B 为 `387/353`，在途丢帧 `54/74`，不能宣称零丢帧，也不能凭累计计数归因于稳态或重启瞬间。这些指标不违反本步的自动门禁，但保留后续优化。

本次结论限于已测设备的 S/B 路线；没有独立原始陀螺仪/触摸序列，不能额外认定朝下触发及长按细项已由 JSON 单独证明。Step 1 严格频率边界未通过的待办继续保留。
