# M2 Step4 开发与真机验证

## 本轮范围

生产Pass0固定单桶gather，Step3按用户批准条件放行，详见[M2-Step3条件放行记录](<M2-Step3条件放行记录.md>)。不新增金字塔副本，不再扩展微基准。

Pass1沿用已有三频段和33³四面体基础，实现静态IDLE/REC_DualOut/REC_NoPreviewWrite共享PSO和编码入口。REC按实际`quadgroup_index_in_threadgroup`与`thread_index_in_quadgroup`主动分配逻辑2×2像素，`quad_shuffle_xor`归约色度和预览，线程组共享内存必须为0。温控预览节流的省略呈现帧会选择NoPreview静态PSO，仍逐帧写完整4K编码主片；截图请求例外保留预览写入，复用现有呈现节拍，不修改Step5调度。完整4K网格240×135组、每组16×16；IDLE120×68组，提前屏蔽尾行。

逆LTM的detail与局部均值统一在sqrt(scene-linear/16)域，回写使用信号域差值，避免平场亮度变化。R2固定点状态不变，Float转换仅取高24位，保证相位严格[0,1)。解锐焦距比例读取逐帧内参，按本次采集首个有效fx归一并限制0.85–1.15；无内参回退1，几何中心不读EIS主点。颗粒坐标以cropGate归一片门锚定。

输入S/A按BT.2020解码，B按BT.709；M1当前明确输出SDR sRGB，因此编码输出保持BT.709与原MOV标签契约，非B真实录制保持既有sRGB→gamma2.4转换，不能因为输入矩阵为2020就把输出709 LUT解释成2020。

实时分阶段计数改用同次`MTLDevice.sampleTimestamps`的CPU纳秒/GPU tick成对校准；保留CommandBuffer整体时间。该计数含counter扰动，不能代替Metal System Trace；SLC命中率明确标为未测。

## 安装后一次数值回归

1. 使用本轮Actions双绿IPA，重签安装，顶部Git与交付提交一致。
2. 打开应用，授权相机，等预览正常。选后置主摄、4K帧率60、底片S AppleLog，`forceTierBMock`关闭，点击“应用采集配置”。若S/60不支持，不强行降档冒充S。
3. 点击“Step 4：数值回归（包含 Pass 0）”。此项自动暂停相机，合成S/A/B全部输入，不需换场景或手动改档。前台等待完成。
4. 数值项目包括：生产Pass0 18项全桶/平场/散列；三档各256点非线性LUT独立CPU重心插值对照、逆LTM平场；三模式全4K生产编码、恒定中灰绝对RGB及跨边界/角点YUV码值与低6位对齐；NoPreview前后预览全表面SHA一致、两种REC的Y/UV全表面SHA一致；启动quad输出跨线程组边界8/10bit对照。
5. 取回`M0Reports/m2_step4_report.json`、`m2_step4_progress.json`和`m2_step3_report.json`。没有真机报告前，CI只代表编译/CPU回归，不能写GPU数值通过。

## 每档真实4K60录制

1. 场景固定：明亮有反光金属/灯具、高对比文字与暗部同时入镜；手机支架固定，确保温控nominal，关闭低电量模式。避免全黑、遮住镜头；测试期间不触摸画面、不切后台。
2. 后置主摄、60fps、目标底片S AppleLog；forceTierBMock关闭；模拟温控选system；点击“重置光学默认参数”；调试视图正常。点击应用采集配置，等曝光/对焦稳定。
3. 点击“Step 4：本档 4K60 真实录制审计”。应用自动运行10秒IDLE，然后开启真实HEVC视频录制（本项无音频），预热1秒后分别记录10秒关闭审计和10秒开启审计。约32秒后自动停止并封装MOV。原录制设置完成后恢复。
4. 等明确“实采完成”后导出文件到电脑独立目录，例如`tests/m2/step4/S/`：`m2_step4_report.json`、`m0_batch3_report.json`和对应`m0_batch3_HEVC_*.mov`。Step4 JSON中的liveRuns按标签区分两类窗口；该录制的Batch3 renderWindow为空时，表示窗口已分阶段保存到Step4报告，不是零帧录制。完整保留丢帧与热状态，不以均值隐藏尖峰。
5. 换A HLG，应用配置，重复本项；再换B Mock 8-bit（正常B档，forceTierBMock仍关闭），重复。报告在当前启动中累积各档；每档及时备份，重启应用后内存历史会重置。设备不支持的档位按不可测记录。
6. 数值开审计窗口核对0 GPU/mapping/format错误、完整直方图8,294,400、0 NaN/Inf/负值、编码legal-range/低6位对齐0违规。性能窗口查看Pass0/1/2及整体分布、提交/完成、capture/inflight/noDrawable drops和真实编码结果；有丢帧原样保留。

## 观感与正式门禁

固定相机，对细字/斜线/霓虹色边/均匀灰面，用同一组光学参数在工作模式IDLE和REC DualOut之间切换，按IDLE→REC→IDLE为一轮共30轮。比较亮度、锐度、彩边和颗粒粗细；“保存当前调试视图 PNG”在两种模式各取图，放大400%比较，并记录档位、是否跳变。合成平场检查不能证明复杂实拍完全零跳变。

Mac连接手机，用Instruments的Metal System Trace录制上述同档真实HEVC性能窗口，确认Pass0A/B/C实际活跃区间、Pass1、Pass2及全管线。目标IDLE Pass1<1.1ms，REC Pass1<3.6ms，全管线<5ms，0在途丢帧；缓存性能计数可用时补SLC>92%证据。不可用的计数标记未测，不用private纹理或耗时反推命中率。S/A/B实采Trace作为Step6 Exit Gate统一收口。

API依据：[Metal语言规范](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)、[相机内参交付](https://developer.apple.com/documentation/avfoundation/avcaptureconnection/iscameraintrinsicmatrixdeliveryenabled)。

## CI与交付

代码提交：`c12d2c896ff5cbea3d2c56e6bfbfd4eae0d1e1f6`，分支`codex/ios-m2-step4`。

[Actions #40](https://github.com/jasonxuan12345/Halation65/actions/runs/47497846624) 两个job均success：iOS arm64 Release以Swift/C++/Metal `-Werror`构建并通过零告警检查；ARM64 Step3 1585项、6个生产Shader源码锚点、历史90/90与组合9/9证据复核、旧信号量崩溃复现/修复回归、Step4 2,000,028项相位/焦距检查、Step2 37项、三槽/ABI 2/2、M1 9/9、MOV 4/4通过。既有M1虚拟机吞吐计时豁免保持原范围，不适用于GPU门禁。

[下载 unsigned IPA 制品](https://github.com/jasonxuan12345/Halation65/actions/runs/47497846624/artifacts/15923480507)，按原流程重签安装。GitHub制品归档717,234 bytes，归档SHA-256：`60b0855bf47b98df55fe12e3585fc49c23a3f05b49f4e3b56e6b464d0435a5b9`（不是解包后IPA文件的散列）。顶部Git应为上述代码提交，后续纯文档提交不改变此包。

2026-12-05真机已回传：数值与输出功能通过，三段MOV完整解码通过，用户反馈无切换跳变；整体命令区间>5ms且部分窗口有在途丢帧，分段计时存在区间归属异常，性能与SLC/Trace尚未关闭。详见 [Step4真机复核记录](<M2-Step4真机复核记录.md>)。
