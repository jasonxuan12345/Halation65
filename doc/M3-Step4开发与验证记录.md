# M3 Step4 开发与验证记录

> **M3阶段收口（2026-12-06）**：项目已按“实测＋用户指定验收、保留跟踪项”阶段结项，见[M3阶段结项记录](M3阶段结项记录.md)。本页单步实测、未测项及历史状态保留，不改写为全量实测PASS。

日期：2026-12-06。当前状态：阶段完成，保留后续验证项（COMPLETE_WITH_FOLLOWUPS）。本轮开发、CI及已回传真机验证收尾。依据 M3 指导书 Step4，实现录制状态机、七步收尾、10秒分片、空间/音频看门狗和冷启动恢复。开发及CI完成，代码`79af8ba352cce9f5edb5928d548dd9c2f1fa54e9`的 [Actions #80](https://github.com/jasonxuan12345/Halation65/actions/runs/47632401123) 三Job全绿。真机极速启停/普通录制、音频停流/模拟低空间及切后台三轮已通过全量解码和400ms内安全收尾检查，相册及返回预览反馈正常；来电/闹钟按用户指示记为PASS，未做独立数据复核，详见 [本地真机复核](M3-Step4真机复核记录.md)。App异常退出及冷启动录像恢复也按用户指示记为PASS（用户指定验收），无需继续真机故障注入，未取得独立真机恢复实测；Step2/3未关闭门禁保持原状态。

安装包：[Halation65M0-unsigned.ipa](../.tmp/m3-step4-delivery/validated/Halation65M0-unsigned.ipa)，1,266,906字节，SHA256 `8d35e9fbd675201be781176e0738b01b976d0076305caee45f05d3304a3947a4`。已核对包内提交、iOS17.0、arm64、O3/ThinLTO、相册Add权限说明、无签名及ZIP完整性。云端备份：[IPA artifact](https://github.com/jasonxuan12345/Halation65/actions/runs/47632401123/artifacts/15979904057)。核验清单与日志哈希：`tests/m3/step4_ci_review.json`。

## 实现范围

- `VideoRecorderCoordinator.swift` 用独立lifecycleQueue管理idle/waitingFirstIDR/recording/waitingNextIDR/finalizing，UUID区分每段录制；迟到回调和旧看门狗不能停止下一段。重复停录合并等待同一次结果。
- 停录触发点先同步关闭视频/音频入口并申请后台预算，CPU提交屏障覆盖编码至command.commit的区间，封死已通过检查但尚未提交的相机回调。lifecycleQueue依次跨视频/音频/渲染队列屏障、等GPU最多100ms、排空编码队列和VT、跨writerQueue FIFO封口，最后在lifecycleQueue调用finishWriting。后台再补最多50ms检查。GPU超时会保留所有者并异步等真实完成，明确记录超时，不冒险释放仍在用的资源；这条异常路径不能冒充满足400ms。
- writer封口后拒绝append。未收到首IDR不创建AVAssetWriter/真实文件，NO_IDR分支直接收尾；首IDR后才挂载视频format hint、锁定方向和可选AAC输入。后端沿用原桥接类名称，fragmented参数区分Step2/3诊断模式与Step4惰性分片模式。
- `movieFragmentInterval=10s`、不做网络优化。编码前pending>=6或六槽池满只丢原始录制帧；编码后容量30帧/6MiB溢出则显式截断残余GoP、强制请求IDR，在新IDR接收后恢复，不随机保留有依赖的P帧。音频仍使用Step3的32项SPSC及小于100KiB微队列。
- 文件位于`Library/Application Support/PendingRecordings/`，目录排除备份、文件保护允许首次解锁后的后台收尾。真实空间使用volumeAvailableCapacityKey，预检及1Hz巡检阈值为2,000,000,000字节；不把可清理缓存当成可用空间。音频500ms巡检/1.5秒超时仅对有声录制生效。
- Writer完成后在注册表内原子移交active→import claim，立即回到idle并释放GPU/VT录制对象，再异步调用Photos。Photos成功才清理残留原片；拒绝权限/失败保留文件。后台预算到期只记录并结束预算，不同步回锁lifecycleQueue。
- `PendingRecordingRecovery.swift` 启动及前台扫描时原子跳过active和已claim文件，检查isPlayable且duration>0.1；可播文件补入相册，无权限保留待导出。只删除确认0字节的残片，非零不可播文件保留修复机会，不使用无条件删除defer。
- Photos使用shouldMoveFile=true。Apple明确指出移动导入拒绝硬链接/仍打开的文件，因此正常录制释放写盘对象后再入库；验证导出使用APFS clonefile独立inode，而不是硬链接。克隆失败不退回整段数据复制，原片仍保留。[Apple移动导入说明](https://developer.apple.com/documentation/photos/phassetresourcecreationoptions/shouldmovefile?language=objc)、[分片说明](https://developer.apple.com/documentation/avfoundation/avassetwriter/moviefragmentinterval?language=objc)。

## 自动验证范围

Windows原子门控回归通过，覆盖6MiB/30帧上限与回收、强制IDR、80,000次并发租约。Python Step2/3/4共15项反例检查通过，新增Step4四项检查尾帧丢失、400ms/GPU阈值、NO_IDR及残缺/64位MOV atom。

苹果原生ASan回归已执行：10,000次状态/幂等/过期事件检查、1,000次CPU提交屏障竞争、真实磁盘容量读取及2GB边界；真实AVAssetWriter 30×0.3秒共270帧全部保留；真实SIGKILL未收尾子进程后读回20秒可播放分片；active/claim扫描互斥、0字节清理、非零坏片/拒绝入库保留、APFS克隆nlink=1与仅成功后清理通过。AVAssetReader会合并返回多个压缩帧，测试拆成单帧后计数，避免把缓冲数当成帧数。

这些是共享状态/写盘/恢复代码的macOS原生执行；UIKit协调器、Metal实采、400ms停录时延、实际Photos移动和手机来电/闹钟/后台行为仍需要真机验证，不用CI替代。

最终CI同时通过原音频Debug/Release/ASan、1,978项CoreMedia、482项VT恢复、32,522项几何策略及既有M1/M2回归；iOS应用/Metal与设备XCTest编译零告警。设备XCTest仅编译，没有宣称物理执行。

## Windows用户手机操作

1. 沿用以前的Windows签名安装方式。如果此前关闭过本App麦克风权限，先在系统设置重新打开；首页“准备麦克风权限与预览”可确认内置单麦。相册权限可选：允许后验证移动入库，拒绝也应保留待导出录像。
2. 先点“Step4：30次极速启停 + 首帧前停止”。自动执行30段0.3秒，每轮8个重复停录请求，最后增加一次故意不放行视频的NO_IDR停止。预期31条结果、30个MOV，没有第31个空MOV；报告会如实记录每段stopToIdleMS及是否小于400ms。
3. 点“25秒分片实录”正常录一遍。另分别录制并切后台、触发闹钟、来电；每次应安全结束。**同一种测试会覆盖同名JSON，因此每次先导出或放入不同子目录保存**。
4. 麦权限开启后点“音频停流安全封包”，第6秒注入停流，预期约7.5–8秒自动结束；点“模拟低空间”则第6秒把看门狗输入置为1,999,999,999字节，预期下次1Hz巡检结束。低空间项是注入，不代表手机已真的写满。
5. App异常退出恢复已按用户指定验收记为PASS，无需执行本项。以下仅保留测试入口说明：点“准备崩溃恢复测试”，保持前台录满25秒，红色“模拟进程崩溃”按钮出现后再点。App会故意SIGABRT退出，不做正常封包。重新打开后自动扫描；再点“扫描并导出待恢复录像”。这个手机按钮是SIGABRT，CI子进程才是真SIGKILL，两者分别记录；不能用普通上滑退出代替硬终止。
6. 从App文件共享的`Documents/M0Reports`导出`m3_step4_*_report.json`、崩溃前的`m3_step4_crash_progress.json`、重启后的`m3_step4_recovery_report.json`及报告指向的`recording_*.mov`，放到`D:\Dev_App\Halation65\tests\m3\step4`。崩溃前进度与恢复报告文件名不同，避免覆盖对应文件编号。未入相册原片仍在PendingRecordings，扫描导出按钮会生成APFS克隆，避免为导出再占用一份完整录像空间。

不需要一次完成所有手机场景；先回传极速启停与正常25秒录制，闹钟/来电及App异常退出恢复已按用户指定验收记为PASS，无需补做这些真机场景。`tests/m3/verify_step4_movies.py`负责Windows端元数据、包数/尾帧、时延及全音视频解码；恢复出来的未封包MOV需另核对已恢复时长。
