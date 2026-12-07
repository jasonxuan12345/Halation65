# M2 Step6 开发与验证记录（2026-12-05）

状态：**Step6实现、CI与手机端自动功能检查通过；M2性能门禁未通过，Exit Gate未关闭。** 代码为 `32c39c2823135a96ce25f917f0122c2295e4d577`，分支 `codex/ios-m2-step6`；开发基线为Step5诊断版 `0fe0e5cb2928f353871ae479820cfeb855300ac8`，M1 `core/color`未修改。最新结果见[Step6真机复核记录](<M2-Step6真机复核记录.md>)。

## 实现范围

- 新增 `ios/Tests/MetalPipelineTests/MetalPipelineBenchmarkTests.swift` 和 XcodeGen unit-test target/scheme。包含全量配方桥接/解析失败原子性、Pass0 18项、Pass1三档双平面与三模式、Pass2 432项/抖动及基准附件、缺证据不能关闭门禁的测试。严格Pass2命令区间预算测试需要在物理设备显式设置 `H65_STRICT_GPU_GATES=1`，默认XCTSkip并给出原因；不将skip当作性能通过。
- Debug启用testability，XCTest host启动时不自动打开相机，避免GPU测试与相机抢资源；Release打包保留原设置。CI增加20项纯Swift门禁策略回归，以及unsigned物理设备XCTest bundle的 `build-for-testing`。后者只编译，不声称在CI执行了物理GPU测试。依据：[Apple testability](https://developer.apple.com/documentation/xcode/adding-tests-to-your-xcode-project)、[XcodeGen规范](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。
- 新增39项ARM64原生ObjC++桥接执行检查：旧入口等价、双LUT加载、两种不透明度及两个WB轴实际影响结果、三底片、非法/空输入与原子替换、非有限值拦截、清除fixture恢复及physical footprint可用性。链接本次构建的真实M1静态库运行，不是替身实现。
- `LutEngineBridge`暴露值类型完整色彩配方：IDT/ODT、双LUT不透明度、色域覆写、双轴WB、CCT、肤色/密度/高光参数及全部M1标定字段，直接映射到M1配方。双cube冷加载成功后同时替换，失败保留旧数据，支持原始文件名判型；仅单生产者队列调用。旧WB入口继续可用。
- `H65OpticalControls`经Swift渲染队列更新解锐、逆LTM、红晕、暗角与颗粒等参数，入口做有限值/范围保护；不在ObjC++桥内增加GPU业务逻辑。
- Mock输出继续使用生产双平面池、每帧Pass0/1与可用drawable的Pass2；GPU完成后原路径审计采样Y/UV范围/10-bit对齐、金字塔非有限值和全LUT checksum。新增mapped wrapper原子存活计数与进程physical footprint采样，两者都只作为诊断代理，不冒充Allocations/Leaks或热路径零分配证明。

## 手机端一键套件

新增顶部“Step 6：一键完整验证（不生成视频）”，自动滚到预览、运行时禁用其他设置，提供单独停止按钮。无需手工配三档，输出 `m2_step6_report.json` 与小进度文件 `m2_step6_progress.json`。

执行顺序：

1. 停相机、排空GPU，在独立worker执行生产Pass0/1/2合成正确性；失败保存结果并停止。
2. 自动选物理后置主摄4K60，依次S AppleLog、A HLG、forceTierBMock=true的B/sRGB；不支持的路由明确记录UNSUPPORTED，不能算三轨覆盖完成。每档核对实际activeColorSpace。
3. 每档各10秒IDLE、REC性能、REC数值审计，再10秒双LUT/双轴WB/三频段120Hz压力。记录实际timer尝试与成功发布频率、slot争用和Bake分布。仅尝试与成功发布都达到119Hz以上（10秒定时容差）时，计入近120Hz自动检查完成；请求120Hz本身不等于实测达到。
4. 每档停采集排空、采样存活wrapper与footprint，保存完整窗口。然后50轮IDLE↔REC（每态至少两个GPU完成帧），50次继承Step2的深睡眠/第二帧有效呈现/揭幕与自动控制恢复测试。
5. 在REC Mock输出继续运行，补足累计10,000个已完成测试窗口帧，补帧最多240秒，保留超时与实际数量；这10,000帧不是传感器回调数。内存样本与所有capture/inflight/drawable/GPU错误不删。
6. 最终排空并恢复进入套件前的采集设置/控制参数；取消、后台或critical中断会保存状态和已完成窗口。压力阶段最多等当前10秒段收尾，睡眠循环可停止。

新运行在合成阶段前先持久化RUNNING报告，避免异常退出后误读上次完整报告。若唤醒失败/中断留下遮罩，恢复采集后需再等第二帧有效呈现才揭幕；恢复失败则保持深睡眠和可重试遮罩，并写入restorationError，不把黑屏状态误报为已恢复。

预计数分钟，取决于设备帧率、Bake速度和50次唤醒。没有写MOV或采集音频，回传只需JSON。定时序列/解析cube是合成fixture，用来确保两个LUT输入和WB轴确实在变化，不是实拍色彩或达芬奇golden reference。

## 验收边界

报告将“自动功能检查”与五项正式门禁分开。五项均保留 passed/failed/notMeasured 状态；缺少Trace/SLC、Allocations/Leaks、真实8s/45s睡眠、观感、59.94输入十分钟节奏、OLED>0.5W与达芬奇匹配证据时，`exitGatePassed`保持false。当前硬门禁不具备自动签字入口。旧Step3条件放行、Step4计时归属、Step5十分钟EDR缺口及150ms间隔尖峰继续保留，不由新套件覆盖或豁免。

正式目标不改：Step6 Pass0<0.5ms、Pass1<3.8ms、Pass2<0.3ms、全管线<5ms、SLC>90%；Step5独立Pass2<0.25ms仍保留。Command区间仅作代理，阶段时长重叠待Trace分离；footprint水平或wrapper排空也不能证明malloc/new=0。

## 本地检查与发布状态

项目/工作流YAML解析、源码括号检查、Pass0六个冻结锚点及diff空白检查通过。当前Windows无相应工具链；新增Swift/XCTest和ObjC++接口已由下述远端CI构建/执行验证。

首次自动审批拒绝本次Step6公开发布后，用户明确回复“允许发布 Step 6 并打包”。已按该授权发布到现有公开仓库 `jasonxuan12345/Halation65` 的新分支 `codex/ios-m2-step6`。真机报告、视频及用户原有未提交修改未包含在发布范围内。

[Actions #49](https://github.com/jasonxuan12345/Halation65/actions/runs/47522640211) 双绿：iOS arm64 Release Swift/C++/Metal零告警、Debug物理设备XCTest bundle零告警 `build-for-testing`、IPA打包；Step6门禁20项与原生桥接39项执行通过。既有Step2 37、Step3 1,585/源码锚点6/历史条件证据、Step4 2,000,028、Step5 144,013、三槽/ABI 2、M1 9、MOV 4回归通过。既有虚拟机M1吞吐计时豁免原样保留，不延伸到GPU门禁。

XCTest的物理GPU方法和严格预算测试尚未通过XCTest执行。手机一键套件已回传：三轨、合成18/3/432项、10,124个测量窗口完成帧、近120Hz压力、50轮切换与50次唤醒自动检查通过；这不等于正式性能/泄漏/观感门禁通过。早期构建的test bundle产生AppIntents元数据提示，已补显式框架依赖并在最终CI中增加零告警检查，未降低告警门槛。

## 给用户的操作

1. 下载[Step6 unsigned IPA](https://github.com/jasonxuan12345/Halation65/actions/runs/47522640211/artifacts/15933058715)，解压后按之前方式重签安装，顶部Git应为 `32c39c2…`。
2. 等相机画面出现，直接点顶部 **“Step 6：一键完整验证（不生成视频）”**。保持手机竖放、应用前台、不要改设置；预计数分钟。它会自动配置三轨、切换模式并进行睡眠/唤醒，短暂遮罩属于测试流程，异常会记录。需要中止时点“停止 Step6”。
3. 结束后，从文件App的Halation65 M0/M0Reports回传 **`m2_step6_report.json` 和 `m2_step6_progress.json`**，可放到电脑 `tests/m2/step6/`；不需要视频。

GitHub制品归档917,807 bytes，归档SHA-256为 `6a7177644266ca649f11c68036c1a2706a261fa807d323beeac3abf69b51f424`，不是内部IPA散列。打包作业已核验arm64、O3/ThinLTO、Info.plist提交号、unsigned属性与ZIP完整性。后续纯文档提交不会改变此安装包。
