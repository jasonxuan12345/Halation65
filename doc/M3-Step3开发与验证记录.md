# M3 Step 3 开发与验证记录

> **M3阶段收口（2026-12-06）**：项目已按“实测＋用户指定验收、保留跟踪项”阶段结项，见[M3阶段结项记录](M3阶段结项记录.md)。本页单步实测、未测项及历史状态保留，不改写为全量实测PASS。

日期：2026-12-06。依据《节点 M3 开发指导书》第三步。

当前状态：阶段完成，保留后续验证项（COMPLETE_WITH_FOLLOWUPS）。本轮开发、CI及五组真机测试收尾，无需用户重录；真机五组回传及全量解码通过，独立标准档拒绝麦权限后的自动静音降级补测通过；用户确认听感正常、录制中戴摘AirPods。代码 `50da78bb81ebebdbb95102c534eb4fbc65e86108` 的 [Actions #71](https://github.com/jasonxuan12345/Halation65/actions/runs/47625053033) 三 Job 全绿。真实跨界裁剪及Instruments仍待补，详见 [真机复核记录](M3-Step3真机复核记录.md)。Step2 的 Instruments 零 VTPixelTransferSession 门禁原样保留，Windows 环境限制不构成豁免。

安装包：[Halation65M0-unsigned.ipa](../.tmp/m3-step3-delivery/Halation65M0-unsigned.ipa)，1,155,419字节，SHA256 `ac03a2cf2e88e28fa93ba6cde5ff1106d0c747de203017f6d03eb42d714f46d5`。沿用之前 Windows 重新签名安装方式。已核对包内提交、iOS17.0、arm64、O3/ThinLTO、无签名及 ZIP 完整性。云端备份：[IPA artifact](https://github.com/jasonxuan12345/Halation65/actions/runs/47625053033/artifacts/15977371970)。

## 实现

- `CameraSessionManager` 创建 `AVCaptureSession` 后立即关闭 `automaticallyConfiguresApplicationAudioSession`。已经授权的麦克风在预览配置时挂载，与视频共享采集会话和原始 PTS。Step3 开录仅切换录制入口，不执行相机配置事务；报告比较录制前后的 `configurationCount`。
- `PureCinemaAudioPipeline` 请求 `.playAndRecord`、`.measurement`、A2DP 与默认扬声器、48kHz/10ms，选择内置麦及前/后数据源、单声道。实际回调 ASBD 优先；首包前使用 AVAudioSession 实际采样率/声道。数据源不可选择会明确记录，不能当成物理单麦绑定已通过。
- 系统拒绝/限制麦克风权限时正常预览及静音录像，UI 显示 `videoOnly`，不创建 AAC 输入，不启动音频心跳。已授权但音频设置失败会记录错误，标准档不能借静音模式误通过。
- 原生 `AudioCaptureBridge` 在独立 `audioCaptureQueue` 上读取系统只读 PCM，单次限幅/格式转换写入自有 Float32 interleaved 块，原样保留 PTS；支持 Float32/Int16、interleaved/planar。连续的单麦/交错数据直接借用系统 CMBlockBuffer；多平面路径使用固定栈 ABL，禁止系统额外分配合并载荷。
- `AudioBlockPoolBox` 使用 C++ 64字节对齐的32×32KiB池和 CAS 位图。每个 CMBlockBuffer 通过 `Unmanaged.passRetained` 保活 Swift owner，FreeBlock 先归还槽位再释放 owner；创建失败手动双回滚。池满/超32KiB走一次系统载荷分配，并记录次数。CAS 算法保证 lock-free，并非数学意义上每个线程固定步数完成的 wait-free。
- 采集回调不创建逐包 Swift 对象、闭包或 Dispatch 工作项，不等互斥锁。CoreMedia 元数据对象本身仍由平台创建；“零分配”验证范围是 DSP/音频载荷，不能把它写成整个 CoreMedia 回调零 malloc 的 Instruments 实测结论。
- 原生32项 SPSC 队列交给消费队列；消费队列可等 writer，不阻塞采集。等待首 IDR 的 PCM 微队列总逻辑载荷严格小于98,304字节，不另建无界异步 PCM 队列。队列溢出/无效 PCM 明确触发停录，不能静默漏包。
- 实际首个成功视频 IDR 确定前保存最近音频；整包过早则丢弃，跨界包按有理数 ceil 换算采样点并用 `CMSampleBufferCopySampleBufferForRange` 裁剪，断言裁后相对 IDR 在 `[0,1ms)`。未碰到跨界包时，真实裁剪遥测保持未执行，不能伪造结果。
- AAC-LC 显式 Mono/Stereo channel layout，码率 `min(320000,160000*ch)`，Mono160kbps。诊断 MOV 扩展 Step2 视频 passthrough 封装器，不包含 Step4 正式分片、后台预算或冷启动恢复。
- 心跳使用与 DispatchTime uptime 一致的单调时钟，每次开录重新置 now。独立健康队列500ms轮询，超过1.5s请求停录，避免消费/writer堵塞饿死 watchdog。输出路由变化而内置麦仍在时不断录；内置麦丢失、来电等中断开始或媒体服务重置会请求封包。

## 自动验证

Windows Debug、Release、ASan 各3/3通过；DSP2,602项、四种 PCM 布局转换零分配、源数据不改写；80,000次并发租约/延迟销毁通过。Windows ASan 需将 Visual Studio 的 `clang_rt.asan_dynamic-x86_64.dll` 所在目录加入当前进程 PATH；未加时退出0xc0000135属于缺运行库，补齐后复测通过。

苹果 ARM64 CI 的 Debug/Release/ASan 各3/3通过；真实 CoreMedia/原生采集/ASan 1,978项、50轮 owner 生命周期及四种 PCM 布局通过，覆盖32槽/第33块回退、超大块回退、创建失败回滚、精确/非整采样边界裁剪、微队列上限、心跳重置。真实 AVAssetWriter Mono48kHz/160kbps AAC-LC 接受48,000个PCM帧并完成MOV封装。该项为100包快速离线突发，发生47次池回退，原样保留；不能用它证明真机实时录音零回退。正常录音回退数要从手机报告增量核验。

M1/M2 回归全部通过；iOS arm64 Release Swift/C++/Metal 与设备 XCTest 构建零告警，设备 XCTest 尚未物理执行。核验清单与日志哈希见 `tests/m3/step3_ci_review.json`，本机原始下载日志位于 `.tmp/m3-step3-delivery/`。

`tests/m3/verify_step3_movies.py` 提供 Windows 离线 AAC-LC/Mono/实际采样率、视频709/色度/PTS/包数、音频包连续性和全量音视频解码复核；4项反例测试与 Step2 原7项均通过。分析不会代替听感或 Instruments。

## 手机操作（Windows 用户）

1. 安装本轮重新签名的 IPA，确认首页为“M3 · Step3 Pure Cinema 原声”，关闭自动睡眠。
2. 点击“Step3：准备麦克风权限与预览”，允许麦克风；预览标识应为“Pure Cinema · 内置单麦”。
3. 点击“标准 +6dB · 30秒原声”。安静时正常说话，再录一些较大环境声；让画面保持运动。30秒内可戴上、摘下 AirPods，观察是否中途结束。标准测试没有 Step2 的 pending=8 人为停顿注入。
4. 点击“PAD 0dB · 30秒原声”，以相似音源比较声音电平、抽吸感和破音。分别回放标准/PAD视频，记录主观结果。
5. 点击“模拟停流”，第6秒主动停止音频回调心跳，约第7.5–8秒请求结束并封包；报告应为 `audioHeartbeat1.5s`。末尾缺音是本项主动注入，不用于听感验收。
6. “模拟无麦”只验证软件静音路径。真实拒绝权限另做：系统设置关闭本 App 麦克风权限，彻底退出后冷启动，直接运行标准档，标识应为静音录制，生成可播无音轨 MOV；不要把模拟结果当成真实拒绝权限结果。
7. 用原来的 Windows 文件共享方式导出对应 `m3_step3_*_report.json` 和报告 `clip.movie` 指向的 MOV，放到 `D:\Dev_App\Halation65\tests\m3\step3`。文件名会包含 authorized/denied 权限状态，真实拒绝权限报告不会覆盖已授权标准报告；同档同权限重测则覆盖上次 JSON，可先备份。

这些测试只验证诊断 MOV 的正常封包。生产分片、SIGKILL、后台防丢片和长时间同步仍属于 Step4/5；Windows 无 Instruments 的项目保持待测。
