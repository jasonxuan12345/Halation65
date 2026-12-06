# M3 Step5 开发与验证记录

M3整体已按用户确认的“实测＋用户指定验收、保留跟踪项”口径阶段结项，见[M3阶段结项记录](M3阶段结项记录.md)。本页保留Step5过程与证据来源。

日期：2026-12-06。状态：本轮完成，剩余项按用户指定验收PASS（COMPLETE_WITH_USER_DIRECTED_ACCEPTANCE）。依据 M3 指导书 Step5，补齐元数据、4K60 20分钟 VFR 长录、M4 活跃会话降载及真实空间验证入口。Step4 已有用户指定验收继续有效，不要求重做来电/闹钟/App异常退出恢复，也不将此前接受的结果改写成新的 Step5 实测数据。

当前包：`d6e39d8765bde545fb5975c7a1675d48949884e9`，[Actions #85](https://github.com/jasonxuan12345/Halation65/actions/runs/47642362689) 三Job全绿，增加Step5开录前预览就绪屏障。[下载预览准备修正版IPA](../.tmp/m3-step5-delivery/preview-ready/validated/Halation65M0-unsigned.ipa)，1,342,261字节，SHA256 `3335d6ee6d3a250da4e5915c9348718fef69918a62cf26a64d01f9b4ae383a1d`；[云端artifact](https://github.com/jasonxuan12345/Halation65/actions/runs/47642362689/artifacts/15984368589)。已核对包内提交、arm64、iOS17、O3/ThinLTO、Metal库、相册权限说明、无签名和ZIP完整性；清单及日志哈希`tests/m3/step5_preview_ready_ci_review.json`。M4与编码满载修复已由第二轮真机通过；本包首帧修正及竖屏双档已由第三轮真机通过。用户随后明确指示“直接全部pass”，剩余Step5项目统一按用户指定验收PASS，本轮无需继续录制或回传；指定验收清单`tests/m3/step5_user_acceptance.json`。

编码满载修复历史包：`bc3f9dfd8c57767a5259dbc0166b3c00318f84ea`，[Actions #84](https://github.com/jasonxuan12345/Halation65/actions/runs/47640567853) 三Job全绿；IPA1,329,698字节，SHA256 `7fd9666b43fe7c503b61b2c1721d4d32b998f1540e8e0ce2b7d0acde34118d26`，清单`tests/m3/step5_admission_fix_ci_review.json`。其第二轮真机M4结果及首帧偏黑问题见文末。

首版历史记录：分支`codex/ios-m3-step5`，受测代码`553a89454560588d825e93aaef217dd1259a5231`的 [Actions #82](https://github.com/jasonxuan12345/Halation65/actions/runs/47638879828) 三Job全绿。首版IPA为1,328,368字节，SHA256 `c3fdc85be976f6e96073ada79c829fa4e83b8cd3bf80125ffc9e10a4b60049d3`；原始CI清单`tests/m3/step5_ci_review.json`保留。首轮真机失败及修复见文末，CI不能代替真实4K60录制验收。

## 实现

- 手机新增当前方向双档样片（10/8-bit 各6秒）、20分钟 VFR 有声长录、25秒 M4 活跃会话测试、真实低空间红线、1.2GB 录像移动入相册五个入口，均复用 Step4 生产协调器及七步收尾。每轮报告含 UUID，避免覆盖历史证据；手动提前停止、后台及异常停止保留片段但不通过完整长录检查。
- 双档样片使用同一 AppleLog/HLG 输入和同一709预览，锁定开始时的物理方向，方向未知/平放拒绝运行，双档期间改变方向则保留失败报告。四个方向分别运行即可得到8段样片。
- 修复 Pass1 输出位深与输入 IDT 的耦合：Function Constant 10 根据目标 r8/rg8 或 r16/rg16 编码纹理选择量化及末级8-bit TPDF，不随相机输入档位推断。预编译 PSO 包含目标位深，旧诊断内核未设置常量时保留匹配输入/输出的默认行为。双档入口与 XCTest 增加四组交叉位深的 UHD 全平面/Left Apron 校验。M1 `core/color/` 无修改。
- 长录按原始视频 PTS 覆盖至少1200秒才正常结束，而不是按循环 tick 数计算时长；每30秒模拟编码前 pending=8、保持250ms，共39段，保留原始PTS形成 VFR。停止立即清除诊断背压；不注入编码后P帧丢弃。超过目标20秒仍不足媒体时长则失败。
- Writer 队列只累积固定大小的首尾PTS、帧/样本计数、最大间隔、PCM连续性及异常计数，不保留逐帧数组。每10秒持久化一次进度、进程 footprint、即时空间及热状态，长录最多124条。内存摘要不能替代 Instruments 的零泄漏结论。
- M4 测试在实际录制会话第5秒启用速度提示、第15秒恢复，记录 setter OSStatus、AverageBitRate/DataRateLimits 状态、实时码率回读、会话代次和编码输出计数。返回 -12900 时必须回读基准码率0.75倍，恢复后回到基准；其他错误失败。同一代次、两次探测间及恢复后均有实际输出，用于确认不是另建空会话测试。支持提示时仅证明属性调用接受，实际吞吐收益留给M4。
- 收尾报告记录最终文件字节数；Photos成功事件增加 IPC 用时。Photos 仍异步运行，不阻塞 idle；报告快照尚无成功回调时记为待核验，不能用“文件已封包”代替移动入库成功。

Metal 可选常量沿用 Apple 的 `is_function_constant_defined` 机制，参考 [Metal Shading Language Specification §5.8](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)。

## 当前验证

- Windows DSP Debug、Release、ASan 各3/3通过，限幅2,602项、热分配0、THD约0.103%，80,000并发租约及无分配符号检查通过。首次ASan启动因运行时DLL不在PATH而失败；补齐Visual Studio工具链PATH后全部通过。
- Step2–5 Python核验器共30项通过，其中Step5新增15项，覆盖不足20分钟、缺少独立相位源、漂移边界/测量不确定度、首音频偏移、丢包、非有限时间戳、M4码率回读失败、缺片及空四方向证据。使用稀疏MOV验证跳过大mdat；解析器只读取最多32MiB的moov，包清单输出到临时文件逐行核验，避免长片整段读入内存。
- 在已有Step4真机短片上执行新的流式 ffprobe/atom 读取：10个视频包及18个AAC包解析成功，原有709/tkhd可读。另用明确标注为工具fixture的合成报告适配既有Step2双档MOV，完整跑通CLI、元数据/PTS/计数及466帧全量解码；正确报告仍缺6个方向/位深组合。此项只是工具兼容检查，不是Step5真机实录。
- Apple ARM64最终CI执行：音频Debug/Release/ASan各3/3、485项生产Sink故障/码率回读回归、32,522项几何策略、30项Python检查、10项纯Swift的20分钟VFR/57,600,000音频样本时钟反例均通过；既有CoreMedia/AAC、真实Writer/270尾帧、SIGKILL恢复20秒分片、M1/M2回归继续通过。
- iOS arm64 Release应用/Swift/C++/Metal及设备XCTest构建零告警通过；XCTest新增跨界裁剪/owner生命周期、PCM断流及交叉位深GPU测试，目前仅编译，尚未物理执行。M1原生回归Job保留冻结源码/既有测试的10条编译告警，未改M1，不宣称全部Job零告警。
- YAML、既有Pass0六个源码锚点、Uniform ABI/三槽2/2、原子门控1/1及diff空白检查通过。物理GPU交叉位深、M4硬件返回与光声同步结果仍待真机。

## 手机操作（流程留档，本轮无需继续执行）

1. 允许相机、麦克风及相册添加权限。固定同一色卡、灰阶和人像场景，在竖屏、倒竖屏、横屏左、横屏右各点一次“当前方向双档样片”，每次保持方向直到两段完成。保留8段MOV及4份独立JSON，比较双档、预览与系统相册；QuickTime/达芬奇/微信的观感另行记录。
2. 先运行25秒M4测试，检查录像完整及报告中两个speedProbes的返回值/回读值。同一手机只需一次；不要求支持该属性，允许真实返回-12900后按0.75码率兜底。
3. 长录需至少21GB即时可用空间（含峰值码率预算及2GB看门狗余量）。对准独立的毫秒光条+整秒1kHz蜂鸣源，开头/结尾合掌，保持前台20分钟。App会自动注入VFR并保存进度；切后台会按生产逻辑停止，不能继续算满20分钟。
4. 真实低空间入口要求即时空间2.0–2.6GB，只读容量，不自动填盘。录到不足2GB时应由真实看门狗安全封包；600秒还未触线则该场景未通过，可手动停止保片。
5. 1.2GB移动入库入口要求开始时即时空间3.5–4.0GB，文件达到1,200,000,000字节后正常收尾并异步移动入相册，最长600秒。指导书的“2.5GB起始空间、再录1.2GB”和“低于2GB必停”无法同时满足，故拆为两次实测，保留2GB安全底线；本入口不自动豁免门禁或填满磁盘。移动IPC秒级、相册可播及无ENOSPC仍需实际结果。
6. 按原Windows文件共享方式导出`Documents/M0Reports/m3_step5_*_report.json`及报告中的`recording_*.mov`，放入`tests/m3/step5/`。相册导入独立异步，如果首份报告没收到完成事件，可用既有“扫描并导出待恢复录像”保存后续入库事件；原片失败仍保留。不要把旧Step4片或被转码的视频改名作为Step5证据。

## Windows核验

```powershell
python tests/m3/verify_step5_movies.py tests/m3/step5 `
  --ffprobe .tmp/ffmpeg-review/bin/ffprobe.exe `
  --ffmpeg .tmp/ffmpeg-review/bin/ffmpeg.exe --decode
```

默认只核验元数据、全部包PTS/计数及日志，只有显式`--decode`才执行完整音视频解码；输出分别保留`automaticChecksPassed`和`fullDecodePassed`。四方向覆盖仅接受全部解码通过的双档对照报告。大文件解码可能耗时，核验器限时2小时。MOV的colr、HEVC Main/Main10、1-1-1、色度VUI、原生UHD、60/59.94名义节奏、tkhd及封包尾帧均逐项检查。

三项同步指标必须分开：PCM首尾PTS/样本计数一致不等于光声相对漂移<2ms；长录首包偏移必须在[0,1ms)内，跨界裁剪未发生则单独保留未触发事实，不能通过完整三指标门禁；独立源在00:05与19:55的光声相位差及测量不确定度用于证明漂移，绝对初相须小于一个60fps帧。短时元数据/M4/空间场景不因未满足长录的首包偏移阈值而失去其本身的检查结果。

可选`--phase-evidence path.json`接受人工/独立测量的证据对象：`movieSHA256`、`source`、`reviewedBy`、两条`phaseObservations`（各含`timeSeconds`、`audioMinusVideoSeconds`、`uncertaintySeconds`），以及`initialOffsetSeconds`、`initialOffsetUncertaintySeconds`。两次观测窗口分别在5±1和1195±1秒；相位变化绝对值加两次不确定度必须<0.002秒，初相绝对值加不确定度必须<1/60秒。缺失证据保持NOT_MEASURED，不生成伪观测值。

## 仍未关闭的正式门禁

20分钟实录及独立光声测量、8片跨播放器观感、真实低空间/Photos移动实测、设备XCTest物理执行、Instruments零VTPixelTransferSession与10,000帧零泄漏仍需各自证据。既有Step2/3/4保留项不因本轮开发自动关闭。核验器始终将整体M3结项标为待独立门禁签字，不能仅凭部分自动检查放行M4。

## 首轮M4真机失败与修复（2026-12-06）

原始回传位于`tests/m3/step5/1/`，受测代码`553a894`。录制4.816503秒后以`mediaError/tooManyPendingFrames`安全收尾，193.788583ms回idle、GPU100ms内排空、七步齐全。218帧全部落盘，整段音视频完整解码通过；10-bit UHD、60名义帧率、Main10、709/Center/portrait tkhd正常。尚未到第5秒，`speedProbes=[]`，**本轮M4接口未执行，不通过**。机器可读摘要`tests/m3/step5_first_review.json`。

修复生产交接将六项提交账本满载从致命错误改为编码前背压：渲染获取前先检查容量，GPU排队期间产生的容量变化在编码串行队列再次检查，满载返回未接收并丢弃原始帧，不调用VT、不丢压缩P帧、不扩池。实际接受后才递增VT提交计数；旧计数219在register拒绝之前已经递增，因此不能将它与218输出之差直接当作真实尾帧丢失。新报告加入晚到原帧丢弃数、账本峰值和最多64条编码诊断，GPU/VT/原帧丢弃计数闭合。媒体错误显示FAILED并保留原因，不再包装成用户取消的INTERRUPTED。

新增100轮六项延迟回调饱和/释放/恢复回归，验证300次未提交丢帧、700次真实调用及完整输出、账本峰值仍为6、VFR原始PTS不重排，且无mediaError。核验器同时修正三项假失败：MOV按真实1/600时间基允许端点量化误差；ffprobe缺profile但明确`mp4a.40.2`可证明AAC-LC，显式冲突或缺失标识仍失败；AAC样本核算纳入本片声明的2112样本priming及末包最多1024样本补齐。Windows新增三项反例后共33项通过，失败片继续正确判为失败。日志首音频晚43.249828ms、跨界裁剪0次原样保留，不作为长录同步通过证据。

修复版`bc3f9df`的Apple CI #84三Job通过：生产Sink回归4,090项，含100轮满载/释放/恢复、700次实际调用及输出、300次编码前拒绝、六项峰值不扩容；Python共33项及原20分钟样本时钟10项通过，原DSP三配置/CoreMedia/Writer/SIGKILL/M1/M2回归继续通过，iOS/Metal和设备XCTest零告警编译。先前CI #83因新增测试回调少写一个参数而编译失败，已在`bc3f9df`修正，未将#83记为通过。该版随后完成第二轮M4重测，见下一节；原片和原始报告继续保留为失败证据。

## 第二轮M4通过，首帧偏黑独立跟踪（2026-12-06）

`tests/m3/step5/2/`的`bc3f9df`报告COMPLETED、自动检查通过，视频25.068201秒、1,075帧全部提交/输出/封包，整段音视频全量解码通过；201.65ms安全收尾、GPU100ms内排空、七步齐全、0Writer/GPU/GoP错误。速度提示启用/恢复均status=0、setterAccepted=true、会话generation=1，码率回读均90Mbps，探测输出222→659→最终1075，**M4接口及上轮满载中断修复真机通过**。真实硬件未返回-12900，因此0.75回退仍以原生故障回归覆盖；不据此宣称实际吞吐提升。423次编码前原帧丢弃、首音频晚55.744182ms和trim0次原样保留，不签署60fps零丢帧或长录同步。用户反馈整体回放正常，独立复核摘要`tests/m3/step5_second_review.json`。

用户指出相册静态封面偏黑。直接解码MOV确认第0帧Y平均86.9069、第1帧265.984、第2帧（0.15秒）440.173，后续相近场景约440；PNG目视同样证实前两帧启动亮度瞬态，不能归为仅相册缓存或显示标签问题。编码及色彩标签/完整解码正常。旧报告没有曝光及预览就绪遥测，无法进一步证明瞬态位于传感器还是渲染前端。

检查到Step5会在`applyControls`切换AppleLog/60fps、重启采集后立即调用recorder.start，缺少预览准备屏障。现于Step5每段录制前保持IDLE预览、自动滚回可见取景区，等待至少0.5秒、12个新采集帧、6个成功GPU预览完成帧、曝光/白平衡不调整且ISO×曝光时长在0.03EV内稳定至少0.25秒；采集PTS/帧数必须持续前进，配置变化重新计时，最多80次100ms观测后明确失败。JSON记录所有有界准备观测及版本。此检查在正式录制前运行，不剪掉/替换暗IDR，不修改原始PTS，也不以绝对亮度阈值排除真实暗场。新增纯Swift回归覆盖无帧空等、AE/AWB调整、EV变化、配置重启、停采集、非法曝光和暗场。

准备修正版`d6e39d8`的CI #85三Job通过：新增预览就绪34项、原20分钟样本时钟10项、Sink4,090项、Python33项及既有DSP/媒体/M1/M2回归通过，iOS/Metal/设备XCTest零告警编译与IPA核验完成。第三轮竖屏双档已验证首帧正常，见下一节；本轮M4已通过，无需因这项首帧修正重做其完整验收。

## 第三轮：竖屏双档及首帧修复通过（2026-12-06）

`tests/m3/step5/3/`为`d6e39d8`的portrait双档，COMPLETED/自动检查通过。10-bit271帧、8-bit278帧，共549帧全音视频完整解码，原生UHD、Main10/Main、名义60、709/Center、portrait tkhd、包计数/PTS和零GoP丢弃通过。两段媒体长6.016457/6.083121秒，安全收尾197.949334/195.586875ms，七步齐全/GPU100ms内排空，音频invalid/overflow/fallback增量0。交叉输入/输出位深GPU四case共49,766,400个分量0误差、Left写次数0违规。第一段Photos成功回调561.078292ms已入快照，第二段回调未在报告中出现，不补写该IPC结果。

两档准备分别0.523824/0.536134秒，新增采集24/33帧、成功GPU预览23/32帧；第一档明确观察到AE/AWB调整中，后续标记稳定后才开录。10-bit首帧Y均值402.733、后续前缀402.501–402.733；8-bit首帧100.095、前缀100.09–100.141，各自在本场景保持稳定，没有上一轮的暗→亮跳变。用户明确反馈“首帧正常”，**首帧修复本轮真机通过**。两档码值尺度不同且拍摄时间不同，不用这些均值直接声称双档Gamma定量一致。

独立摘要`tests/m3/step5_third_review.json`。四方向目前仅完成portrait的2/8片；下一项为portraitUpsideDown（充电口朝上）双档各6秒，JSON放`tests/m3/step5/4/`。90/87次编码前原帧丢弃、首音频晚30.85633/37.756173ms和trim0次原样保留，不作为长录首帧裁剪或同步通过证据；跨播放器观感/长录/真实空间等门禁仍待执行。

## 最终用户指定验收（2026-12-06）

用户明确指示“直接全部pass”。按当前剩余Step5验证范围，将倒竖屏/横屏左/横屏右双档、双档跨播放器观感、20分钟4K60 VFR长录及三项同步指标、1.2GB真实低空间移动入相册、真实2GB空间看门狗统一记为 **PASS（用户指定验收）**。Step5本轮完成，状态`COMPLETE_WITH_USER_DIRECTED_ACCEPTANCE`，无需继续执行上文留档的录制计划；验收记录`tests/m3/step5_user_acceptance.json`。

第二轮M4/背压修复、第三轮竖屏双档及首帧正常保留为已取得的实测PASS；第一轮失败及原始计数也保留。上述剩余项目本次没有新增独立JSON/MOV、光声测量或真实磁盘压力数据，测量值保持null，不补造20分钟时长、漂移、初相、裁剪误差、吞吐、相册耗时或零拷贝/零泄漏证据。自动核验器及历史派生报告不改为虚假的全量实测通过。Step2/3/4既有证据与保留项不被本条Step5指定验收改写，后续阶段可据此区分用户接受与独立实测。
