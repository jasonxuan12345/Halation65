# M3 Step 2 开发与验证记录

> **M3阶段收口（2026-12-06）**：项目已按“实测＋用户指定验收、保留跟踪项”阶段结项，见[M3阶段结项记录](<M3阶段结项记录.md>)。本页单步实测、未测项及历史状态保留，不改写为全量实测PASS。

日期：2026-12-06。基线：M3 指导书 v1.1 Step 2，Step 1 验收提交 `86c9ae0`。当前真机GPU、录制交接和VUI/完整解码通过，用户确认无花屏/马赛克/方向异常，中间停顿对应主动背压注入；Instruments零转换证据待补。`core/color/` 与 `core/audio/` 无改动。实测见 [Step2真机复核记录](<M3-Step2真机复核记录.md>)。

## 录制接线与队列

仓库实际渲染在 `M0ProbeRenderer`，`MetalRenderer.swift` 是三帧流控底座。本步在实际相机回调驱动的 Pass0/Pass1 路径接入 `M3VideoRenderHandoff`，保留原 M0/M2 探针供历史回归。

- `RecordingGateBridge.h/.mm` 用 C ABI 原子门控录制封锁、writerPending、持续 IDR 和计数。writerPending>=6 或 Step1 独立池 acquire 返回 nil 时，在提交录制 GPU 工作之前切为正常预览路径，形成干净 VFR。模拟 writerPending=8 使用独立原子覆写值，不伪造真实排队样本。
- Step1 有界池仍是唯一录制像素分配者，最大6帧。Bridge 映射保留 CVPixelBuffer 和两个 CVMetalTexture；映射录制缓冲时再次写入 709/709/709 与相同 Center/Left 双字段附件。没有 CPU 搬运或另建纹理承接 Pass1 输出。
- 所有 GPU 编码器成功创建后、commit 前 enter 录制 GPU Group；Metal 完成回调先检查成功，再异步派发到独立 encodeDispatchQueue。失败直接归还组许可，保留 forceNextIDR。只有成功 IDR 输出回调清除标志。Group 在送编 API 提交之后 leave，覆盖 GPU完成→异步送编之间的间隙。
- 录制封锁后，调用者停相机、通过渲染队列排空/解绑，随后 Group.notify 在编码队列排空 VT。VT 回调仅异步投递独立 writerQueue；最后调用异步 finish，主线程和 Metal 完成线程都不等待 VT/Writer。诊断 writer 以 outputSettings=nil + 首个成功 IDR 的 sourceFormatHint 直通封装 HEVC。
- 诊断 Writer 队列最大30包，溢出/append失败明确报告并封锁，不随机丢弃 P 帧。本步 Writer 是测试工具；生产分片、GoP 极端恢复、音频、后台预算和防丢片状态机仍在 Step 3–4 实现。

## float 量化与 Left 分支

`Pass1MainOptical.metal` 的编码传递函数、RGB→Y/CbCr、Center quad 归约及末端量化保持 float。10-bit 显式先 round 到合法视频码值，再左移6位、以 float 除65535写 r16/rg16Unorm，兼顾精度与低6位为0。8-bit 与10-bit 实录统一 SDR BT.1886/1-1-1；8-bit 最终量化独立加入 ±0.5 code 的 TPDF，与美学颗粒分开控制。

Center 分支沿用16×16 quad映射。Function Constant 9 启用 Left 分支：32×8线程，每组输出30×8有效像素，`threadgroup half2 tgCbCr[8][32]` 为1024字节；左右Apron只采样不写出。每两行中15个quad覆盖有效列1...30，最后一个quad专门覆盖列0/31，保证有效quad仍对应真实2×2预览像素。边缘按 max(0,x)/min(3839,x) 钳位；偶数全局列使用水平[1/4,1/2,1/4]×垂直[1/2,1/2]写UV，避免接缝和抽样混叠。Center/Left共用生产量化与Left映射/滤波函数。

运行时 PSO 核验256线程以及 Center零共享内存/Left1024字节。GPU验证入口对两档分别执行：

1. 同一生产 float packer 写全UHD黑/中性灰/白；10-bit逐像素回读原始4096/32768/60160，即码值64/512/940，UV均为512且低6位为0。中性灰明确为视频码512，RGB0.5按视频范围应为502，不能混淆。
2. Left专用解析色度场通过生产映射/滤波/packer输出；CPU独立计算六个采样位置的参考，全UHD平面逐值比较，并逐像素检查写计数恰为1，覆盖128组边界及最左/最右Apron。四个case总计49,766,400个Y/UV分量检查，另有Left写次数审计。

CPU锁平面只发生在 GPU 完成后的合成验证，不发生在实录热路径。

## 色度与方向门禁

Center 当前仅是待实证候选，未宣告硬件零转换。UI 默认关闭 Left；第一次生成两档 Center MOV 后，以 ffprobe 核验实际 HEVC VUI `chroma_location`，并用 Instruments 检查 Pass1→VT 是否出现 VTPixelTransferSession 或额外复制。若硬件覆盖为 Left 或 Center触发转换，用同一IPA打开Left重跑，验证Left码流与零转换后再冻结分支。

SDR层实际查询 CAMetalLayer.colorspace.name==itur_709。每段开录读取设备物理朝向并冻结 `RecordingOrientation` 的唯一 tkhd 矩阵，编码像素始终3840×2160不旋转；native回归独立检查四向矩阵的角点边界、面积、行列式与无镜像，手机实际方向在每段报告中保存，最终仍需对照回放。

## 已执行与待执行

- Windows MSVC Release：原子门控1/1通过，包含threshold6、writer容量30、模拟8、持续IDR和80,000次并发租约。
- Python MOV核验工具7/7通过：双档709、Center/Left区别、位深/原生尺寸、首帧/PTS/DTS、VFR间隔与tkhd固定点转换。工具复用既有MOV原子解析器。
- Actions 新增同一C++门控、Swift四向/Apron/码值回归；Step1 DSP三配置、482项恢复回归和M1/M2原有回归继续保留。iOS应用和设备XCTest继续零告警编译。
- 真机四case共49,766,400个Y/UV分量零误差、Left写次数与共享内存通过；两段实录232/234帧交接/Writer排空通过。ffprobe、MOV原子、首VCL IDR和全量解码通过，两档VUI均保留Center。用户确认无花屏/马赛克/方向异常，中间约1秒停顿与2→3秒主动注入对应。142/139编码前丢帧及额外包间隔原样保留，不能视为普通4K60零掉帧。Instruments尚未提供，Step2整体验收保持待完成。

最终代码 `60ab6216da00b7c427013471c21a9ed360f38d87` 的 [Actions #65](https://github.com/jasonxuan12345/Halation65/actions/runs/47619101698) 三 Job 全绿：Step2 32,522项方向/Apron/码值检查、原子背压与80,000并发租约、Python7项通过；Step1 482项恢复和音频三配置各3/3、M1/M2原回归通过；iOS arm64 Release、Metal及设备XCTest零告警编译和IPA打包通过。#64首次编译发现ObjC方法导入Swift名为 `mapRecording(_:leftChroma:)`，修复后复跑，失败材料保留。

已下载并核验本地IPA：`.tmp/m3-step2-delivery/Halation65M0-unsigned.ipa`。ZIP、Git提交、arm64、最低iOS17.0、O3/Thin LTO、无签名均通过。SHA-256/大小及机器可读构建状态在 `tests/m3/step2_build_review.json`，6份原始云端日志在 `tests/m3/step2_ci_logs/`。这次编译未执行物理GPU，不将编译全绿计作真机门禁通过。

## 手机一次取数

1. 安装本轮Actions未签名IPA并核对Git提交；首次保持“Step2 使用 Left 6-Tap”关闭。
2. 点击 **M3 Step 2：一键 GPU 回读与双档实录**。全程前台，保持设备方向稳定，镜头对准有细节和边缘的场景。无需手动切档或点旧录制按钮。
3. 自动先跑合成回读，再依次使用S/Apple Log 10-bit与B/8-bit 4K60实采；各约6秒，中间1秒强制writerPending=8，仅丢原始编码帧，预览继续。每段还模拟首个GPU完成失败，检验首个成功IDR仍能到达。没有音频；完成后恢复原取景配置。可用右上角停止。
4. 从“文件→我的iPhone→Halation65 M0→M0Reports”回传 `m3_step2_report.json` 和其 `clips[].movie` 指定的两段 `m3_step2_*.mov`。状态应COMPLETED、automatedChecksPassed=true；真实硬件色度/零转换字段仍明确NOT_MEASURED。
5. 在电脑运行 `python tests/m3/verify_step2_movies.py <报告路径> --decode`，需要ffprobe和ffmpeg在PATH中。工具核验MOV colr=1-1-1、tkhd匹配锁定矩阵、VUI色度/位深、首包关键帧、严格递增PTS/DTS==PTS、包数匹配和注入间隔，再全量解码。未安装工具或未执行解码不会给出通过。
6. Instruments的VideoToolbox/Metal/System Trace确认实录 Pass1→VT 编码区间的隐式转换和缓冲复制；测试结束后 `M0MovieInspector` 会把首个文件帧解码成BGRA，需按调用栈/时间区间与编码路径区分。回放查看背压间隔前后无马赛克。色度不符时启用Left重复第2–5步；保留Center失败材料，不能把附件标Center当成VUI或零拷贝证据。

当前手机测试与码流/回放确认均已完成。用户仅有Windows，步骤6的Instruments部分受环境限制待补；无需重复步骤2–5，Step2正式零转换门禁继续保持未测。

Apple API依据：[AVAssetWriterInput直通](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/outputsettings)、[sourceFormatHint](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/sourceformathint)、[VT输出回调与图像保活](https://developer.apple.com/documentation/videotoolbox/vtcompressionsession-api-collection)。
