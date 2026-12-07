# M3 Step 2 真机复核记录

> **M3阶段收口（2026-12-06）**：项目已按“实测＋用户指定验收、保留跟踪项”阶段结项，见[M3阶段结项记录](<M3阶段结项记录.md>)。本页单步实测、未测项及历史状态保留，不改写为全量实测PASS。

日期：2026-12-06。被测提交 `60ab6216da00b7c427013471c21a9ed360f38d87`，设备 iPhone18,2，原始材料在 `tests/m3/step2/`。本轮结论为：**GPU数值、录制交接、码流和完整解码通过；用户确认无花屏/马赛克/方向异常，中间跳跃符合主动背压注入；Step2整体验收仍待Instruments**。派生结论见 `tests/m3/step2_review.json`，完整日志与包时间戳见 `tests/m3/step2_analysis/`。Step2报告未单独记录OS，前一步同设备报告为iOS27.3，不把它当作本轮独立测量。

## GPU与录制报告复核

不只依赖App的 `automatedChecksPassed=true`，已独立重算四个case、两段交接计数及首帧/排空条件。

- 两档各完成float量化和Left六抽头case，共49,766,400个Y/UV分量检查，lumaMismatches/chromaMismatches均为0；两项Left全平面写计数违规为0。10-bit黑/视频中性灰/白严格为64/512/940，高10位无误差；Center共享内存0、Left1024字节与设计一致。
- 合成GPU区间分别为10-bit packer/Left约1.9074/2.8502ms、8-bit约1.7044/3.5810ms。这是合成验证内核计时，不是生产全管线性能结果。
- 两段送编/编码/append计数严格一致：10-bit为232，8-bit为234；GPU提交数233/235，唯一失败各1次为预设故障注入，持续IDR标志均保持到首次成功输出。identityViolations=0、writerPending=0、errors=[]、Writer均COMPLETED。
- SDR层实际查询为itur_709。两段锁定方向均为portrait，矩阵 `[0,1,-1,0,2160,0]`，编码像素仍为3840×2160。其他三种物理朝向未在本轮实拍，四向host策略检查继续作为单独证据。

## MOV、HEVC与全量解码

两段本地原片为66,946,887 / 66,221,776字节，大小与App检查匹配；文件SHA-256保存在派生JSON。

- ffprobe核验：分别为HEVC Main 10 / Main，yuv420p10le / yuv420p，3840×2160，TV视频范围，color_primaries/color_transfer/color_space全为bt709；实际 `chroma_location=center`。
- MOV原子解析：单一视频轨，colr严格1-1-1，tkhd九项固定点值与开录锁定矩阵逐项匹配。
- `trace_headers`直接解析首包SPS/VCL：两档colour_primaries、transfer_characteristics、matrix_coefficients均为1，色度上下字段loc_type均为1（Center）；首个VCL NAL type均为20，确为IDR，不仅依赖通用关键帧标志。
- 包数232/234与Writer append匹配，PTS严格递增，DTS==PTS。约1秒背压对应的最大包间隔为1.083333 / 1.066666秒，VFR间隔保留，无编码后随意删P帧的解码错误。
- 已完整解码全部232/234帧。现有FFmpeg7.1计数解码进程均exit0、stderr为0字节、最终progress=end；FFmpeg9.1核验工具再次全量解码通过，`movies_review.json` 的metadataAndDecodePassed=true。

回调 `formatAttachments` 的Chroma上下字段为absent，但完成MOV的hvcC VUI已明确保留Center。回调字典缺字段不构成色度失败，也不能替代码流核验。

## 丢帧与性能边界

原始preEncodeDroppedFrames为142/139，保留不改写。它合并了模拟pending=8和其他池/Writer压力，没有原因细分，不能把全部计数解释为那1秒注入。

ffprobe包时间戳独立复算：10-bit的231个间隔包含154个1/60s、75个2/60s、1个8/60s和1个65/60s；8-bit的233个间隔包含158个1/60s、73个2/60s、1个7/60s和1个64/60s。首尾之间60fps时间槽缺口共146/142，未全部计入该preEncode计数，阶段归属需额外遥测。这证明受压VFR包时间线和完整可解码，不证明普通4K60场景零掉帧或主观流畅性。

## 剩余验收项

1. Instruments记录实际相机→Pass1→VT编码区间，确认无VTPixelTransferSession隐式转换和额外像素拷贝。当前工作区只有JSON/MOV，无trace；同一IOSurface交接和Center VUI保留不足以证明VT内部零转换。需排除合成GPU平面回读，以及录制结束后M0MovieInspector的BGRA首帧解码活动。

用户确认目前只有Windows，没有可连接iPhone的Mac环境。此项记为受环境限制待补测；本轮手机操作已完成，无需重复现有测试。保留功能/码流/观感通过结果，内部零转换继续为未测，未取得替代证据或门禁豁免，Step2不标成全部验收。
用户已确认背压前后无花屏、马赛克及方向错误；普通4K60连续流畅性仍不能由故障注入片签署。

## 用户回放反馈与中间缺帧定位

用户反馈无花屏、马赛克或方向异常，但中间停顿后突然跳到另一画面。已对照代码与实际包时间戳：测试在tick40设置模拟writerPending=8、tick60清除，每tick约50ms，即约第2至3秒主动阻止原始帧送编；10-bit片的实际缺口为2.066667→3.150000秒，8-bit为2.066667→3.133333秒，分别1.083333/1.066666秒，与该注入对应。

这段原始画面确实没有送入编码器，文件保留原相机PTS，播放器保持上一帧直到后续新帧到来，因此表现为停住再跳变；这项故障注入检查的无花屏恢复符合预期。该结论不把其余75/73个双帧间隔或开头133/117ms间隔全部归因于这1秒注入。位置明细在 `gap_locations.json`，用户反馈已写入派生JSON。

当前Center的码流标签保留已得到证据，无需因色度标签打开Left重跑；保持Center为候选，待零转换取证后冻结。Left合成映射/滤波已通过，但本轮没有Left实录文件。Step2状态保持待最终验收。

## 工具与复核方法

运行 `python tests/m3/verify_step2_movies.py tests/m3/step2/m3_step2_report.json --decode`，使用临时PATH中的ffprobe/ffmpeg9.1。工具来自[FFmpeg下载页](https://ffmpeg.org/download.html)链接的[Gyan Windows构建](https://www.gyan.dev/ffmpeg/builds/)，下载ZIP按发布方SHA-256校验后仅在项目 `.tmp/ffmpeg-review/bin/` 使用；构建包哈希与源文件哈希保存在派生JSON。原有imageio_ffmpeg7.1用于首轮完整计数解码。
