# M3 Step3 真机复核记录

> **M3阶段收口（2026-12-06）**：项目已按“实测＋用户指定验收、保留跟踪项”阶段结项，见[M3阶段结项记录](<M3阶段结项记录.md>)。本页单步实测、未测项及历史状态保留，不改写为全量实测PASS。

日期：2026-12-06；设备 iPhone18,2；代码 `50da78bb81ebebdbb95102c534eb4fbc65e86108`。

回传目录 `tests/m3/step3` 累计5份原始JSON、5段MOV，文件名一一对应，大小与手机inspection一致，没有缺失或多余MOV。五份手机自动检查均通过；Windows ffprobe/FFmpeg 全量音视频解码也全部通过，共3,948个视频帧。派生记录见 `tests/m3/step3_review.json` 和 `tests/m3/step3/step3_movie_review.json`；本轮报告和MOV均保存在本地，未推送GitHub。

## 已通过的证据

- 标准928帧、PAD927帧，各约30.9秒；HEVC Main、UHD、8-bit 4:2:0、709/Center、portrait矩阵、视频PTS严格递增，文件内最大视频间隔33.334ms。三段有声片均为AAC-LC/48kHz/Mono，实测平均码率约161.7–164.4kbps，音频包最大间隔21.334ms，无包间时间戳断档，完整解码无错误。
- 音频实际采集为16-bit/48kHz/Mono、机身后麦、measurement。标准片录制前后输出Speaker→BluetoothA2DPOutput、routeEvents 3→5，输入仍为MicrophoneBuiltIn/Back；正常结束，没有音频停流。用户确认录制中戴上、摘下了AirPods，并确认标准/PAD无破音、音量忽大忽小或声音中断。该听感反馈只代表本次录制环境，不额外推断已完成独立街头高声压标定。
- 三段有声片的invalid/overflow/fallback计数增量均为0；录制后pending=0、32槽全部归还。每组50次完整管线构造/销毁的liveOwnerDelta=0；原始1,978项CoreMedia/ceil合成检查全部通过。这补充了此前CI快速突发47次回退的结果，证明本次真机实时录音没有发生池回退，仍不替代Instruments。
- 停流片231帧、7.7秒，音频约6.24秒，终止原因确为 `audioHeartbeat1.5s`，MOV可完整解码；末尾无声符合第6秒主动注入停流，不能当成普通录制缺音。
- 拒绝权限片933帧、31.1秒，permission确为denied；无输入、无音频回调、无AAC设置、无音轨，未被1.5秒音频看门狗误停，完整解码通过。用户确认在系统设置关闭了麦克风权限。
- 后续按要求补回独立标准档拒绝权限测试：`m3_step3_standard_denied_report.json` 的test=standard、permission=denied，源码在该档明确设置forceVideoOnly=false。实际仍自动进入videoOnly，929帧/30.966667秒、无音轨/音频输入/回调/AAC设置、正常按时长结束。视频完整解码通过，最大PTS间隔33.334ms、配置次数2→2，Writer错误与待写数0。初始化音频会话SoloAmbient、数据源unconfigured、回调0，与重新打开App后的未启用音频状态一致；该独立自动降级补测通过。
- 四组configurationCount录制前后均不变；自动音频配置保持false，GPU/VT/Writer错误、身份违规和Writer待写数均为0。编码前丢帧计数标准/PAD/停流/静音分别1/1/3/2，原样保留，不宣称全链路零丢帧。

## 尚未关闭

1. **真实跨界ceil裁剪**：三段有声片trimmedPackets均为0，实际未遇到跨首视频PTS的音频包。首音频相对首视频分别晚48.950394ms（标准）、34.722461ms（PAD）、15.290420ms（停流），均在视频之后；它们不是“裁剪偏差超过1ms”，因为没有触发裁剪。合成精确/分数采样边界检查已通过，但不能写成真实跨界包 `[0,1ms)` 遥测已通过，也不能由此签署长录口型同步。
2. **Instruments及生产录制门禁**：用户只有Windows，50轮完整管线的Instruments Leaks/UAF、Step2零VTPixelTransferSession依然待测。分片、后台封包预算、SIGKILL恢复和长录同步属于Step4/5，本轮诊断MOV不能代替。

结论：五组回传资料完整，已有手机测试场景、听感/AirPods及独立自动无麦降级复核通过，无需再为这五组重录。Step3本轮阶段收尾，状态为COMPLETE_WITH_FOLLOWUPS（阶段完成，保留后续验证项）；以上未测项继续跟踪，不计为实测PASS，也不再要求用户为已有五组重复操作。
