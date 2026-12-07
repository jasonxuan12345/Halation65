# M5 首轮真实功能接入包

此包将 M5 SwiftUI 接入实际 M1 色彩烘焙、M2 Metal 预览/质感、M3 本机 HEVC/MOV 和 M4 相机/热控/硬件控制。默认 4K24。它是基本功能试用包，M4 的后续修复仍会继续；不代表性能、功耗和全部设备验收完成。

M4 基线来自 `D:/Dev_App/Halation65` 在接入开始时的工作区快照（包括未提交的 Step4–6 和部分修复），文件 SHA256 见 `M4Snapshot.json`。接入改动只发生在独立 worktree/分支，原 M4 工作区未被改写。

## 构建

```sh
xcodegen generate --spec ios/project-live.yml
xcodebuild -project ios/Halation65Live.xcodeproj -scheme Halation65Live \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

入口是 `App/M5UI/Halation65UIApp.swift`，实际适配器为 `LiveCameraTransport`。`H65_LIVE_UI` 排除旧验证应用的 @main，保留现有引擎实现；`project-ui.yml` 仍可独立构建模拟 UI。测试宿主和 `--ui-testing` 使用模拟采集，编译同一套真实桥接和适配代码，不会在模拟器上宣称完成相机实测。

Bundle ID `com.halation65.ui`，会更新之前的 UI 演示应用并保留其配方；与 M4 验证应用的 bundle ID 不同。图标由用户提供的 `doc/icon/icon.png` 等比例生成。IPA 未签名，需要按原有方式签名后安装。

## 可以先试的功能

1. 允许相机访问，等待镜头/格式探测完成后检查取景和横竖屏。镜头与采集色彩按实机探测限制。默认 4K24，支持条件允许的 30/60fps。
2. 调整 BASE/LOOK 强度、细节柔化、局部反差、暗角、光晕和颗粒；按住对比；保存/切换配方。默认使用本项目的轻量 Rec.709 基础预设，不冒称真实胶片模拟。
3. 导入 BASE/LOOK `.cube`，观察实际色彩引擎输出。两张表在同一生产队列解析和替换，失败保留上一组；录制前等待最后一次调色更新。
4. 试曝光补偿、快门/ISO 自动与手动、曝光锁定、白平衡自动/手动、点击对焦。参数栏使用实机回读；自动回读不会改脏配方。
5. 点录制后按提示授权麦克风和相册。麦克风拒绝或选静音时输出无声视频；相册拒绝时仍保留本机文件。
6. 开录后检查计时/锁参，停止并等封包完成。右上角「最近录像」可播放和导出；文件也保存在本应用「文件」目录 `Movies/`。相册写入异步完成。
7. 录制中可验证物理快门键/音量键；进入设置、LUT 选择、命名和回放时释放拍摄交互。热控和三脚架暗场来自 M4，首触只唤醒。

首包固定 4K HEVC SDR 成片，采集 Apple Log/HLG 与输出 SDR 分开表示。1080p 输出、ProRes、外接麦克风选择、峰值和斑马纹未开放，避免占位选项被误认为真实功能。网格、曝光直方图和 XPAN 监看裁切可用；录制时为保持 M4 的成本约束暂停直方图显示。XPAN 不裁切录像。

## 后续合并时保留的接缝

- 新增 `CameraSessionManager` 的会话队列 UI 方法：曝光优先/手动约束、白平衡、归一化对焦、缩放和状态回读；仅在 `H65_LIVE_UI` 编译。
- LUT 冷加载和实时烘焙共用现有 `M0LutStressRunner` 单生产队列，未引入第二个 ring 生产者。
- M4 未提交代码的快照后续应与其正式提交逐文件合并，不能用此快照覆盖后续修复。
- 回放使用本机导出副本；图库拒绝/导入失败不删除原始待恢复录像。真机拍摄、音画同步、画质和温度需要用户试用后继续复核。
