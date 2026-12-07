# M5 真实拍摄应用

更新：2026-12-07。M5 SwiftUI 已接入 M1 色彩烘焙、M2 Metal、M3 HEVC/MOV 与 M4 相机/热控/硬件控制，并合入 main。最新功能和证据见[项目说明](../../../README.md)、[收尾核对](../../../doc/项目收尾核对与遗留任务清单.md)。`M4Snapshot.json` 仅保留最初接入时的来源快照，不代表当前代码基线。

## 构建

```sh
xcodegen generate --spec ios/project-live.yml
xcodebuild -project ios/Halation65Live.xcodeproj -scheme Halation65Live \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

入口为 `App/M5UI/Halation65UIApp.swift`，适配器为 `LiveCameraTransport`。`H65_LIVE_UI` 排除旧验证 App 的 @main，复用现有引擎。`project-ui.yml` 独立构建模拟 UI；Live 的测试宿主和 `--ui-testing` 同样使用模拟采集，不能作为相机真机验收。

Bundle ID 为 `com.halation65.ui`，与独立 UI 演示应用互相更新并保留配方；M0/M4 验证应用独立。未签名 IPA 需要重签安装。应用支持拟物/扁平图标切换。

## 当前功能和边界

- 默认 4K24，按设备实际支持选择原生 1080p/4K 与 24/30/60fps；按采集格式选择 Apple Log/HLG/8-bit，正式成片为 HEVC SDR。
- 双 LUT、10 张内建 Rec.709 表、质感调节、按住对比、配方保存/恢复、独立 LUT 管理；技术 Log 表仅允许用于 Base。
- 曝光补偿、自动/手动快门和 ISO、锁定、WB、点击对焦；硬件按键、热控、暗场和首触唤醒接入 M4。
- 同源麦克风和静音录制，MOV 封包、本机回放/导出与异步相册写入；麦克风或相册拒绝时保留对应降级路径。
- 照片从调色纹理生成 HEIC/JPEG，尺寸随采集配置，4K 照片需 4K 采集；支持方向与 XPAN 实裁切，保存在 `Documents/Photos/`。Live Photo 使用配对图片与 1080p HEVC 环形视频。
- 网格、预览直方图与 XPAN 监看可用；录中暂停直方图，视频 XPAN 不裁切成片。

Live 暂未开放 ProRes、外接麦选择、斑马纹与峰值；没有 Gain Map/HDR 成片交付。原生采集、照片/Live Photo、图标、持续性能功耗与实体硬件仍需真机回归。基线 `e1faa62` 的 M5 Live #13 设备目标构建和模拟器测试通过，不等于全部产品验收完成。

LUT 冷加载和烘焙复用 `M0LutStressRunner` 的单生产队列；每帧画面直接进入 Metal 图层，电平/直方图使用独立遥测状态。后续修改应保留 M4 热控仲裁、六帧编码池及录制/预览背压解耦。
