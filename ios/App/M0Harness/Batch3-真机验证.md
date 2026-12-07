# Batch 3 真机基本摸底（PoC 5–6）

依据 DR-011，Batch 2 基本摸底完成。本包只验证睡眠/热策略和真实编码文件的可行性；性能优化、精细画质标定和正式 M3 录制可靠性后置。CI 双绿只代表构建与自动回归通过，以下项目需要真机报告和 MOV。

## 1. 装包与准备

从对应 GitHub Actions 的成功构建下载 `Halation65M0-unsigned.ipa`，按既有 Sideloadly 流程安装。备份旧的 M0Reports，打开确认标题为 Batch 3、Git 为本轮提交、`C++ -O3 · LTO YES_THIN`。等待探测与取景正常，使用后置广角。相机/麦克风授权由系统弹窗申请，拒绝音频时可关闭音频先测视频。自动睡眠默认关闭。

## 2. PoC 5 睡眠与唤醒

1. 选 S AppleLog / 30 fps 并应用。点击轻睡眠，确认状态为 light；点击唤醒。再测试一次深睡眠和唤醒。
2. 打开“8 秒轻睡眠 / 45 秒深睡眠”，不触碰界面。约 8 秒 light，约 45 秒 deep。轻睡眠保留采集并暂停 GPU，深睡眠停止采集且排空 GPU。点击唤醒恢复。关闭自动睡眠再继续其他测试。
3. 点击“100 次快速唤醒”，等待完成。该探针以 150 ms 暂停交替测试 light/deep，不等待每轮 8/45 秒；真实阈值由上一步单独验证。失败即停止，不将未执行次数记为通过。
4. 报告 `sleepEvidence` 记录手动/自动/快速循环来源和进入睡眠时实际 idleSeconds；`wakeEvidence` 应有对应次数；逐项检查 `firstGPUFrameSeen`、`firstPresentedFrameSeen`、`gpuErrorDelta` 与 error。唤醒耗时记录到 GPU 完成及实际呈现回调，5 秒超时记失败。目视确认无黑闪/花屏；程序的首帧计数不替代目视。

## 3. PoC 5 热状态与显示节奏

1. 选 S AppleLog / 60 fps，应用配置。保持“系统实测”，运行一次“10 秒显示节奏采样”。
2. 选“模拟 fair”，等 2 秒后再采样。检查 `displayRuns` 的呈现帧数、`presentationIntervalMS` 和窗口提交/完成帧。预览请求间隔 0.032 秒，4K Pass 0/1 继续处理；显示受采集节奏量化，按实际分布判断，不预填 30 Hz。
3. 模拟 serious，确认策略记录 `serious1Tap=true`；模拟 critical 在录制中触发停止并封装，可用下一节的一条短片检查。模拟值和 `actualThermal` 分开记录，禁止写成真机已过热。
4. 恢复“系统实测”。报告保留约 32 ms 的策略轮询、呈现回调间隔和软钳位状态。当前图层仍为 SDR；1.5 秒从 2 到 1 的 shader 钳位策略不证明 HDR/EDR 内容、功耗或最终 HLG 标定通过。

## 4. PoC 6 真实 VT 编码与 MOV

先用 30 fps，每条录 5–10 秒并说话。每次更改采集档都必须点“应用采集配置”。

1. S AppleLog、HEVC、音频开启，点开始真实录制，再点停止并封装。报告记录 S 采集到 **10-bit SDR Main10 / BT.709 1-1-1** 的文件，不是 Apple Log 母片。
2. A HLG 同样测一条。输出同为 10-bit SDR，并非 HLG 文件；最终 HLG 画质标定仍后置。
3. B Mock 8-bit，打开 forceTierBMock 并应用，再录一条；输出 **8-bit HEVC Main / sRGB 1-13-1**。
4. 在探测支持时尝试 ProRes422LT / ProRes422 短片。记录创建、预热、池映射、编码和写入结果。失败会记录，绝不悄悄换成 HEVC；能力表成功也不等于当前 x420/420v 源池路径一定成功。
5. 可选用 S 60 fps 再测一条，只记录吞吐与丢帧，本批不要求优化到零丢帧。另录一条后切后台，验证尝试结束文件；这是基本探针，不是生产级异常抢救验收。

文件流程：VT 自有源池 → Core Video/Metal 映射 → Pass 1 写入 → GPU 完成 → VT 编码 → AVAssetWriter 压缩视频直通 MOV。10-bit 录制分支将既有 sRGB LUT 信号解码为线性再按 gamma 2.4 编码，预览保持 sRGB；B 保持 sRGB。编码池映射证据不能证明编码器内部从未转换/复制。

音频来自同一 AVCaptureSession，保留原始采集 PTS，首个关键帧确定文件起点。起点前的音频包会丢弃，记录开始偏移与末尾差值；本包不做包内精确裁切、音频限幅或 20 分钟漂移优化。`firstDeliveredCapturePTS` 与 `firstDeliveredCapturePreserved` 另核对首个交付给渲染器的采集帧是否保留；`firstInputPreserved` 只核对首个交给 VT 的帧。两者不等同于传感器/ISP 全链路绝对无丢帧。

## 5. 导出与核验

停止录制后自动写报告，也可点“导出 Batch 3 报告”。从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”复制：

- `m0_batch3_report.json`；退出 App 前导出，避免丢失本次内存中的唤醒与策略历史。
- 所有本轮 `.mov`，以及版本截图、异常说明。

每个 MOV 检查报告的 submitted/encoded/written、首个关键帧 PTS、firstInputPreserved、音频写入数、videoDropsOrFailures、writerStatus、实际编码格式附件、轨道大小与旋转。`movieInspection.firstFrameDecoded=true` 表示从真实文件解码了首帧，仍需相册/目标播放器听声音、核对方向和完整回放。

电脑上执行（替换真实文件名）：

```powershell
python tests/m0/verify_batch3_movie.py S_clip.mov --expected-transfer bt709 --expected-bit-depth 10
python tests/m0/verify_batch3_movie.py B_clip.mov --expected-transfer srgb --expected-bit-depth 8
```

脚本解析视频轨 `colr` 和 `tkhd`，存在 ffprobe 时补查编码尺寸、位深和传函。未安装 ffprobe 会明确显示 FFPROBE_PENDING，不能据此宣称位深/解码通过。ProRes 源路径成功后另核对实际 fourCC、位深和文件体积。

## 6. 基本验收边界

记录真实通过、失败、不支持和未执行。优先确认无崩溃/死锁、缓冲生命周期正确、唤醒可恢复、有可解码可回放的 MOV、标签与方向符合像素契约。真实热升温、功耗、100 次是否全部通过、ProRes 和外部回放以回传材料为准。性能或精细标定不足移交后续，正确性失败不改写成性能豁免。
