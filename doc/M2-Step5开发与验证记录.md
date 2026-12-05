# M2 Step 5 开发与验证记录（2026-12-05）

状态：**本地实现与验证入口已补齐；尚未通过 Xcode 编译和真机验收，未生成新 IPA。** 基线为 `eb29f4727eee3fefbc82d64325d03072209dc7d3`，当前改动尚未提交。Step 3 的条件放行和 Step 4 未关闭的性能/Trace/SLC 项继续保留，不改变指导书阈值。

## 实现

- `Pass2Display1Tap.metal` 正常监看仅一次预览 `linear` 采样，四象限旋转与片门遮罩采用 `select`。辅助 33³ LUT 由 function constant 静态开关，按 DR-007 半纹素对齐；正常 PSO 不包含诊断纹理采样。
- `DisplayPipeline.swift` 在采集前建立三底片 × 诊断开关 × Assist 开关 × 三种输出格式的 36 个 PSO，供生产预览与验证共用。辅助 LUT 通过 `setAssistLut` 接入，要求调用方提供同设备、不可变、可读的 33³ RGBA16Float 纹理，其输入/输出契约是显示信号 RGB。未将辅助 LUT 施加到编码母片。
- `MetalRenderer.swift` 新增可独立测试的 `DisplayPowerState`。实际编码仍沿用前四步的 `M0ProbeRenderer`：4K60 REC fair 奇数序列帧选静态 NoPreviewWrite，不获取 drawable、不编码 Pass 2；偶数帧正常双输出，调用 `present(afterMinimumDuration: 0.032)`。截图等待可显示帧，不突破奇数帧门控。24/30fps 录制不按奇偶再减半。Pass 0 继续每个编码帧执行。
- `DisplayRefreshController.swift` 在主线程维护 CADisplayLink 的 ProMotion 请求，fair 为 `CAFrameRateRange(24, 30, 30)`，正常恢复采集帧率；display link 只提供刷新提示，不重复提交相机帧。工程加入 `CADisableMinimumFrameDurationOnPhone`。系统最终刷新率仍须从实际呈现时间确认。[Apple 刷新率提示说明](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange)。
- Headroom 与暗场采用 1.5 秒 smoothstep 过渡，重复策略通知不重启过渡，中途反向从当前值接续。暗场目标为 headroom=1、亮度=0.3；恢复正常为 2/1。软肩从 headroom 2 连续混入，避免指导书示意 `maxH < 2` 在真实 EDR 高光上产生开关跳变。以加权峰值再求比例，减少 half 中的相消误差。
- 暗场输出加入 ±0.5 个 10-bit LSB 的 TPDF 抖动，片门遮罩最后执行，黑边保持精确 RGB=0、alpha=1。删除末端 `saturate` 对浮点 HDR 高光的截断；浮点表面先解码显示信号到线性 sRGB，再做 EDR finishing。
- SDR 表面按指导书设为 BGR10A2 + ITU-R 709 + EDR=false；浮点表面为 RGBA16Float + extendedLinearSRGB + EDR=true。格式切换入口要求停止采集、GPU 排空且未录制；热策略只更新 uniforms，不修改表面或 EDR 属性。重复应用相同格式也不重设 Swapchain。
- 片门参数在 **Pass 1 已复制 uniforms 之后** 才注入 Pass 2，因为 Pass 1 颗粒也读取 cropGate。暗场、旋转和片门调试因此不改变编码母片。

当前 Pass 1 的 BGR10A2 预览仍是 SDR 显示信号。启用浮点表面本身不产生 HDR 源内容，也不能证明 OLED 功耗下降。Pure Log 路由与真实 Assist LUT 配方属于后续接入；本步提供静态 PSO、纹理接口及合成 HDR 高光验证。

## 已完成的本地检查

- Pass 0 六个冻结源码锚点通过；已有 90/90 精度、严格 8/9 与样本 111 的条件放行证据完整性复核通过。这是历史证据复核，不是重新执行真机 GPU。
- 正常路径仅一次预览采样、旋转/finishing 无运行时 if、片门注入晚于 Pass 1、截图不突破门控等源码检查通过；工程/CI YAML 解析及 Step 5 CI 检查项存在性通过，diff 无空白错误。
- 独立 CPU 数值范围研究：峰值 0…32、headroom 1…2，共 16,843,009 个标量样本，数学结果有限、单调且不超 headroom；NumPy FP16 算术近似最大误差 0.0016977467。1,048,576 组抖动输入组合有限、零均值、非零方差且在 ±0.5/1023 内。这些检查**不代替 Metal 编译或 GPU 精度实测**。
- 当前 Windows 环境没有 Swift/Xcode 工具链；新增 Swift 策略测试与 GPU 测试均尚未执行。

## 待编译与真机验证

CI 已加入 `tests/ios_m2_step5/main.swift`：144,013 项断言，包含 36,000 个序列的严格奇偶行为、NTSC 抖动独立性、24/30fps 不减半、序列回绕和中途反转/重复过渡。与原 Step 2、3、4、三槽/ABI、M1 回归及 arm64 iOS/Metal 零告警打包一起执行。

应用新增“Step 5：Pass 2 GPU 数值验证”：停相机并排空后，在 detached worker 上运行生产 PSO，恢复相机。432 组数值覆盖三底片、BGR10A2/RGBA16Float/BGRA8、Assist 开关、四方向、裁切开关和三组 headroom/暗场组合。独立 CPU 双线性参考与仿射 LUT 解析参考对照，误差 <0.007、黑边 0、非有限值 0，另验证浮点高光 >1 及 4,096 像素平场抖动非零方差/均值/幅度。保存 `m2_step5_report.json`。两种真实显示尺寸的隔离 Pass 2 基准各预热 8 次、保存 120 个 Command Buffer 耗时统计，不含 drawable 与 counter，不能替代 System Trace 的 <0.25ms 验收。

应用新增“Step 5：10 分钟 fair 真实录制与暗场过渡”：选择并应用 4K60 后启动真实 HEVC，模拟 fair；前 6 秒采样 headroom、暗场开启和恢复，持续到 600 秒。禁自动息屏；切后台、手动停止、取消或真实 critical 会保存中断状态，不能算完成。保存 `m2_step5_live_report.json`、Batch3 报告与 MOV。报告保留输入 PTS 间隔、实际 presentedTime 间隔、drawable/Pass2/minimumDuration 计数、奇数帧违规计数、完整窗口丢帧与错误、过渡采样和实际热状态。GPU 排空后另等候呈现回调，超时仍保留 pending 数，不能伪造完整性。

安装新包后的建议顺序：

1. 运行 GPU 数值入口，确认 432 项、抖动审计与高光保留通过。
2. 分别选择 SDR 与 EDR Float，点击“应用采集配置”；应用后再录制，确认录中 fair/暗场不改表面、不黑闪。切换表面只能在停录后操作。
3. 4K60 下运行 10 分钟实采入口。尽量使用稳定实景并充足散热，备份上述 JSON 与 MOV。检查奇数 fair 录制帧计数 >0，而 oddDrawableRequests/oddPass2Encoded 增量均为 0；源 PTS 是否确为 59.94 必须实算，配置“60”不等于实测 59.94。所有原始间隔、过渡与收尾均保留，不默默裁掉异常。
4. 目视核验 1.5 秒亮度/高光过渡、XPAN 黑边与四方向，结合 Instruments 核验 Pass 2 <0.25ms 和 10 分钟刷新稳定性。低功耗模式、系统热策略与真实显示能力可能影响最终刷新，不能用请求值证明 30Hz。OLED 电源收益与既有 Step 4 Trace/SLC 问题仍留待真机测量。

## 发布与 CI

拟将上述 Step 5 源码、测试和 CI 改动提交到现有公开仓库 `jasonxuan12345/Halation65` 的新分支 `codex/ios-m2-step5`，用于运行已有 GitHub Actions、生成 unsigned IPA。已核对该地址与本地 origin 完全一致，当前基线提交存在于远端，连接账户具备管理/推送权限。

首次自动审批拒绝公开源码上传后，用户于本聊天明确回复“允许”，授权发布这批 Step 5 改动并运行 CI/生成 IPA。现按此授权推进；用户原有 `tests/m0` 改动、实拍文件与其他未跟踪材料不包含在发布范围内。构建结果与制品链接将在完成后补记。

API 对照：[BGR10A2 位布局](https://developer.apple.com/documentation/metal/mtlpixelformat/bgr10a2unorm)、[ProMotion 工程配置](https://developer.apple.com/documentation/quartzcore/optimizing-iphone-and-ipad-apps-to-support-promotion-displays)、[Metal 语言规范](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)。
