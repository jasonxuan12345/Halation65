# M5 独立 UI 应用

此目录是独立模拟 UI 入口，按最初 HTML 示例实现界面与本地交互。真实相机、Metal、编码和硬件接入已在 M5 Live 完成，见[当前项目说明](../../../README.md)与[收尾核对](../../../doc/项目收尾核对与遗留任务清单.md)。下面的演示边界仅适用于 `project-ui.yml`，不是当前 Live 功能状态。最低 iOS 17，仅 iPhone，支持竖屏及两个横屏方向。

## 打开与运行

在 Mac 仓库根目录执行：

```sh
xcodegen generate --spec ios/project-ui.yml
open ios/Halation65UI.xcodeproj
```

选择 `Halation65UI` scheme，在模拟器运行即可。真机运行需要设置签名 Team。M5 使用独立 bundle ID `com.halation65.ui`，不覆盖 M4 验证应用。`ios/project.yml`、M0 入口和 M4 实现保持独立。

```sh
xcodebuild -project ios/Halation65UI.xcodeproj -scheme Halation65UI \
  -destination 'platform=iOS Simulator,name=iPhone 16' test
```

用本机实际安装的模拟器名称替换 `iPhone 16`。`iOS M5 UI` 工作流会自动选择 runner 上可用的 iPhone 模拟器，执行模型和界面测试，并提供未签名 IPA、日志和 xcresult。生成 IPA 需工作流完整通过；未签名 IPA 仍需自行签名后安装。

## 已实现范围

- 横竖屏取景布局，右手操作区、配方快速切换、焦段选择、录制按钮和参数栏。
- BASE / LOOK 选择与 0–100% 刻度拨盘，按住对比，取消手势/页面切换/退后台恢复调色画面。
- 细节柔化、局部反差、暗角、光晕、颗粒；色温/色调二维盘、独立拨盘、白平衡预设和自动模式。
- 快门/ISO/白平衡分栏，自动/手动、曝光补偿、曝光锁定、快门帧率约束。
- 配方选择、新建、另存、更新、重命名、删除、JSON 导入与导出。内置配方受保护。外部 LUT 不嵌入配方；跨设备使用时先导入同名 LUT，存在多个同名项时拒绝模糊匹配。
- `.cube` 选择、全文件校验、独立目录复制、删除引用保护；支持独立 17³、33³、65³ 3D LUT。拒绝 1D/混合 LUT、非有限采样、错误数量和无效域。
- 拍摄格式、采集色彩、取景画幅、网格、直方图、斑马纹、峰值、音频输入、触觉、电网频率、三脚架监看节能设置。
- 准备/录制/结束状态，计时、电平、锁参、失败提示、温度提示、过热停止、系统控制避让、暗场首触吞噬及当次录制关闭自动变暗。
- 设置、当前调色和配方在 Application Support 中持久化。滑动时延迟 350ms 合并保存，退后台立即保存。LUT 导入校验在后台任务执行。

## 演示边界

画面是本地 Canvas 街景，真实相机未启用，也不请求相机/麦克风权限。演示录制不会生成视频；停止时明确提示。模拟画面只演示简单的对比度/饱和度/色偏，不代表真实 LUT、质感和白平衡效果。直方图、斑马纹、峰值、电平为演示数据。格式、镜头和麦克风选项不代表设备能力。

主界面长按「演示」可预览热状态与异常停录；录制中点「节能」可检查暗场首触唤醒，点 × 可禁止当次录制再次变暗。设置页也提供热状态和系统浮层预览。

没有随参考文件提供 Noto Sans SC / JetBrains Mono 的本地字体资源，本轮使用系统中文与系统等宽数字替代，维持字体层级及数字排版。参考配色、面板和拨盘均使用原生绘制，无模糊材质与外部资源依赖。

## M4 接入边界

1. 实现 `@MainActor CameraUITransport`，替换 App 入口中的 `MockCameraTransport`。`CameraUICommand` 表达 UI 请求；不要让 SwiftUI 直接访问 sessionQueue、曝光控制器、热控或编码器。
2. 为 `CameraRootView.preview` 注入承载现有 CAMetalLayer 的 `UIViewRepresentable`。每帧图像直接到显示图层，不经 Observable 发布。演示色彩模拟只在 `isDemo == true` 下应用。
3. 由底层确认开录后发送 `recordingStarted`；封包/保存结果明确后发送 `recordingStopped`，错误发 `failure`。接入时由 adapter 管理异步事件代次，拒绝上一轮录制的过期回调。UI 在 starting/stopping 期间禁用重复操作。
4. 曝光锁定、硬件键与屏幕键的统一入口、设备能力筛选、实际白平衡值、ND 提示、视场/方向映射由接入版对齐 M4。`setViewfinderActive(false)` 用于设置页/退后台时释放拍摄交互。
5. 将 M4 有效预览策略映射为 `thermal` / `dimmed` / `systemOverlay`，`wake` 和 `suppressDimming` 回到唯一仲裁器。UI 自身不写系统屏幕亮度和 isIdleTimerDisabled。
6. 电平和直方图通过 `audioLevels` / `histogram` 更新独立 `CameraTelemetryState`，根视图不读取这些高频字段。录制时间使用独立 TimelineView；电平按 30/15Hz 在叶子 Canvas 刷新。真实斑马纹/峰值由预览渲染提供，UI 只下发开关。
7. 将 `.cube` 本地路径和当前配方映射至既有 M1/M2 API。本轮未修改 core/color、Camera、Renderer、Media 或 Bridge。

这轮完成界面与交互后，仍需在 M4 接入版验证实际拍摄能力、保存结果、热控、功耗、根视图重绘和支持机型回归。界面语法检查不替代 Xcode 编译或真机验证。
