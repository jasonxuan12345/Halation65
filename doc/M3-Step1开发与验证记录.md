# M3 Step 1 开发与验证记录

日期：2026-12-06。基线：M3 指导书 v1.1 Step 1；M2 收口提交 `b73c5e7`，沿用 DR-012，不修改 `core/color/`。

## 实现

- `core/audio/`：纯 C++17 两级限幅，默认 +6 dB / PAD 0 dB；-2 dBFS 包络、0.4 ms Attack / 60 ms Release；-1.2 至 -1 dBFS C¹ 软削波。逐帧全声道联动，支持 Float32 / Int16、交错 / 平面格式。Int16 按 32768 归一化，安全截断输出以守住数字天花板。单遍统计输出 Peak/RMS，64 位原子发布一致快照。
- `AudioLimiterBridge.h/.mm`：C ABI，实时处理无 Objective-C 消息、Swift ARC 或锁；预分配 32×32 KiB 原子位图池。每个在用槽位持有一个引用，先归还槽位再减引用；控制端释放后，未归还块继续保活。Step 3 再接 `AudioBlockPoolBox` / `CMBlockBuffer.FreeBlock`。
- `BoundedIOSurfaceBufferPool`：Media 独立池，minimum=4，唯一分配入口硬设 threshold=6；正常背压返回 nil，其他错误抛出；每帧断言 IOSurface 并写入 709/709/709 与同一色度位置附件。后台通知只在调用方确认完整停稳后 Flush；没有停稳门控时不自动清池。
- `VTPrewarmEncoderSink`：硬件 HEVC Main10/Main；Prepare 前注入实时、禁 B 帧、1 秒 GOP、帧率、60/90 Mbps 基准和 1 秒 1.35×峰值；统一 1-1-1。同步 -12903 时缓存档位重建、原缓冲原 PTS 强制 IDR 重试一次；异步失效安排下一帧重建。编码器不持有自建池或渲染器。速度提示不支持时回退 0.75×码率。
- 源缓冲色度位置暂用 Center。VideoToolbox 没有公开的 `kVTCompressionPropertyKey_ChromaLocationTopField` / BottomField 编码属性，使用源图像两字段附件；Step 2 以 VUI 与 Instruments 决定 Center/Left，不能伪造未公开属性或声称已经证明直通。

所有 VT 控制入口要求在 `encodeDispatchQueue`。回调线程只投递，禁止同步回编码队列；主线程、GPU 完成线程和 writerQueue 不等待 VT。Step 1 保留原 M2 测试录制路径，生产渲染接线属于 Step 2。

iOS 17.0 部署兼容：硬件编码强制 specification 与硬件状态查询常量从 iOS 17.4 才开放，因此按可用性判断设置。17.4+ 强制并查询硬编，拒绝软件结果；17.0–17.3 沿用 M0 的系统默认 HEVC 路由，`hardwareVerified` 为 nil，不能当作已执行硬件查询。首次云构建发现此 SDK 可用性错误后修正，部署基线保持 17.0。

## 本地验证

Windows / MSVC 19.51，Debug、Release、ASan（RelWithDebInfo）各 3/3 PASS：

- DSP 2,590 项检查；-12 dBFS 增益误差 0；初始 Attack 窗口软削波执行计数大于 0；所有瞬态输出不超过 -1 dBFS。
- 1 kHz -1 dBFS 正弦稳态峰值 -1.794915676 dBFS；+6 dB / PAD 的 THD 分别 0.102786209% / 0.102789440%，均低于 1%。双精度独立递推校验 Attack、Release 与跨块状态。
- 10,000 块热路径 new/new[] 计数 0；整个 DSP 静态库无未解析堆分配符号；原子电平并发快照一致。
- 四种 PCM/布局、Int16 -32768、源缓冲保持、NaN/Inf 防污染、池 32 槽满池/恢复、释放 owner 后块保活，以及 8 线程共 80,000 次租约竞争通过；ASan 未报告越界或 UAF。

复跑：

```powershell
cmake -S core/audio -B .tmp/m3-audio -G "Visual Studio 18 2026" -A x64
cmake --build .tmp/m3-audio --config Debug --parallel
ctest --test-dir .tmp/m3-audio -C Debug --verbose --no-tests=error
cmake --build .tmp/m3-audio --config Release --parallel
ctest --test-dir .tmp/m3-audio -C Release --verbose --no-tests=error
cmake -S core/audio -B .tmp/m3-audio-asan -G "Visual Studio 18 2026" -A x64 -DH65_AUDIO_ASAN=ON
cmake --build .tmp/m3-audio-asan --config RelWithDebInfo --parallel
# 将 MSVC 的 Hostx64/x64 工具目录加入 PATH，让 ASan 运行库可被加载。
ctest --test-dir .tmp/m3-audio-asan -C RelWithDebInfo --verbose --no-tests=error
```

macOS / Linux 可用 `-DCMAKE_BUILD_TYPE=Debug/Release/RelWithDebInfo`，ASan 加 `-DH65_AUDIO_ASAN=ON`。`core/audio` 和 `tests/native_audio_unit` 均可独立作为 CMake 入口。

## GitHub Actions

现有 `ios-m0-build.yml` 新增独立 M3 ARM64 音频 Job，执行 Debug / Release / ASan 三组并保留完整日志；原 M1/M2 ARM64 回归继续执行。iOS Job 以零告警要求编译 arm64 Release、包含 MediaPipelineTests 的设备 XCTest，以及未签名 IPA。

最终代码 `f3658f6ba315a665ab7ea1932dea50a37409ae95` 的 [Actions #62](https://github.com/jasonxuan12345/Halation65/actions/runs/47614415943) 三个 Job 全绿：

- M3 ARM64 Debug / Release / ASan 各 3/3；每组 DSP 2,590 项、80,000 次并发租约、生命周期和无分配符号检查通过。ARM64 +6 dB 稳态峰值 -1.794921398 dBFS、THD 0.102783919%，增益误差 1.19761978e-9；PAD 峰值 -1.794915676 dBFS、THD 0.102783441%；热路径分配 0。
- M1/M2 原有回归通过，M1 9/9，三槽/ABI 2/2，Swift 策略、配方桥接与 MOV 检查继续保留。
- iOS arm64 Release 和设备 XCTest 零告警编译通过；XCTest 尚未在手机执行。IPA 已下载并验证 ZIP、arm64、最低 iOS 17.0、Git 标识、O3、Thin LTO 及无签名。

本地交付：`.tmp/m3-step1-delivery/Halation65M0-unsigned.ipa`，994,461 字节，SHA-256 `45eedb34cc0ca0f01912fa3cdd3783f4f10be81931fdb431daa25ee7f6d3bbc9`。原始 ARM64 音频日志在 `tests/m3/step1_ci_logs/`，机器可读复核在 `tests/m3/step1_ci_review.json`。Actions #59/#60 的编译失败已保留，分别修复 iOS 17.4 可用性和 CF Copy 出参所有权；#61 首次全绿，#62 包含最终后台取数入口。

## 真机操作与验收边界

1. 用 Actions 的 `Halation65M0-unsigned.ipa` 经现有 Sideloadly 流程重签安装，确认界面 Git 对应本轮提交。
2. 在前台点击 **M3 Step 1：六帧池 / VT 预热与失效重建**。测试暂停相机并排空既有 GPU，然后在后台工作队列串行执行；完成后恢复预览。期间保持 App 前台。
3. 导出 `Documents/M0Reports/m3_step1_report.json`。必须是 `state=COMPLETED`、`automatedChecksPassed=true`，两项池结果与四项编码结果完整。
4. 每个 x420/420v 池需六个不同 IOSurface、双平面 Metal 映射成功、第七次 nil、释放一帧后立刻成功。报告保留六帧 IOSurface 实际分配字节及 Flush 前后 footprint。六帧是硬上限；指导书约 144 MB 是估算，驱动行对齐及进程其他内存必须按实测记录。
5. 两档各 4K30/4K60 编码两帧：首帧 IDR；主动失效原生会话后，下一帧真正经过 -12903 重建并为 IDR；generation 增 1，709 附件齐全，无编码回调错误。速度提示返回值及码率兜底状态单独记录；动态有效性最终仍属 Step 5。
6. 点击 **M3 Step 1：准备真实后台 Flush 验证**，待提示就绪后切到桌面，约 2 秒后返回并轻触唤醒。导出 `m3_step1_background_pool.json`，要求 `state=MEASURED`、`didReceiveBackground=true`、`stoppedGateChecks=1`，核查 Flush 前后 footprint 与 `observedDecrease`。它持有一个没有 GPU/VT 使用的专用 x420 池，真实系统后台通知转发到同一生产池的停稳门控；原一键报告保留前台代理实验数据。进程内存受其他模块影响，仍以 Instruments 的池 VM / IOSurface 回落复核，不能拿此探针冒充活跃录制后台收尾验证。
7. 用有签名 XCTest 的物理设备执行 `MediaPipelineTests`。主报告两项外部门禁保留 NOT_MEASURED；独立后台报告有数据后人工结合 Instruments 签字。

尚无本轮真机报告，不能签发 Step 1 整体验收。Step 2 的 GPU→VT 零拷贝、VUI 色度位置、Metal System Trace，以及后续音频采集/Writer 长录均未在本步冒充完成。

Apple API 依据：[分配阈值](https://developer.apple.com/documentation/corevideo/kcvpixelbufferpoolallocationthresholdkey)、[Flush 行为](https://developer.apple.com/documentation/corevideo/cvpixelbufferpoolflush(_:_:))、[硬件编码强制选项](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder)、[EncodeFrame outputHandler](https://developer.apple.com/documentation/videotoolbox/vtcompressionsession-api-collection)。
