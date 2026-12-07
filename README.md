# Halation65

面向 iPhone 的实时调色、视频录制和照片拍摄项目。使用 C++17 双 LUT 色彩核心、Metal 质感渲染、HEVC 录制与 SwiftUI 取景界面，最低目标 iOS 17；硬件功能按系统和设备能力启用。

## 当前状态

2026-12-07，M0–M5 主要功能代码已进入仓库。M2 按 DR-012 阶段完成，M3 按实测与用户指定验收阶段完成；M4 代码与自动化通过，修复后的 4K60 真机复测待补。M5 已接入真实拍摄，新增原生 1080p/4K、内建 LUT、照片、Live Photo 和图标切换。V1.0 发布验收尚未完成。

代码基线 `e1faa62` 的 [M5 Live #13](https://github.com/jasonxuan12345/Halation65/actions/runs/47783980866) 已通过设备目标构建和模拟器测试。各模块结果、真机证据及 P0/P1/P2 待办见[收尾核对](doc/项目收尾核对与遗留任务清单.md)；日常状态见[跟踪清单](TRACKING_LIST.md)。

## 功能概览

- Apple Log / HLG / 8-bit 采集路由，按设备选择原生 1080p 或 4K、24/30/60fps；Live 默认 4K24，输出 HEVC SDR。
- Base/Look 双 LUT、10 张内建 33³ Rec.709 表、`.cube` 导入管理、配方保存恢复，以及技术 Log LUT 仅用于 Base 的保护。
- 细节柔化、局部反差、暗角、光晕、颗粒、对比查看、XPAN 取景、网格和预览直方图；录中暂停直方图。
- 实际曝光/白平衡/对焦、热控和硬件快门接入；同源原声、静音降级、分片录像与本机文件恢复。
- 从调色纹理导出 HEIC/JPEG，4K 采集时可拍 4K 照片；照片 XPAN 实裁切，视频 XPAN 只改取景遮罩。Live Photo 使用配对照片与 1080p HEVC 视频。
- 设置内切换拟物/扁平 App 图标。

新增拍照和图标能力已有代码及有限自动化覆盖，仍需真机验收。Live 暂未开放 ProRes、外接麦选择、斑马纹及峰值；HDR/Gain Map 属后续范围。

## 目录

```text
core/color/       C++17 色彩、解析、插值和烘焙
core/audio/       C++ 音频限幅
ios/App/         M0/M4 验证入口、M5 UI/Live 入口
ios/Camera/      采集、曝光、白平衡、硬件与热控
ios/Renderer/    Metal Pass 0–2、LUT 和资源管理
ios/Media/       编码、音频、MOV、照片与 Live Photo
ios/Bridge/      Swift / Objective-C++ / C++ 桥接
ios/UI/          SwiftUI、配方与内建 LUT 资源
tests/           C++/Swift/Python 测试及真机证据
tools/           内建 LUT 生成脚本
doc/specs/       M0–M4 开发指导书
doc/record/      开发、验证、诊断和结项记录
doc/Archive/     历史方案（保留原样）
review/          历史评审（保留原样）
```

实际文件职责见[目录说明](<doc/iOS 工程目录结构与核心模块职责说明文档.md>)。`ios/LutAssets/` 当前仅占位；LUT/配方实现位于 `ios/UI/Domain/` 和 `ios/UI/Resources/LUTs/`。

## 构建与测试

C++ 色彩测试需要 CMake 3.14+ 和 C++17 编译器，在仓库根执行：

```sh
cmake -S tests/native_color_unit -B build/native_color_unit -DCMAKE_BUILD_TYPE=Debug
cmake --build build/native_color_unit --config Debug
ctest --test-dir build/native_color_unit -C Debug --output-on-failure
```

用另一构建目录和 Release 配置复核性能；Debug 不用于签署性能。原生音频测试：

```sh
cmake -S core/audio -B build/native_audio -DCMAKE_BUILD_TYPE=Debug
cmake --build build/native_audio --config Debug
ctest --test-dir build/native_audio -C Debug --output-on-failure
```

Mac 上安装 Xcode 与 XcodeGen 后，构建真实拍摄应用：

```sh
xcodegen generate --spec ios/project-live.yml
xcodebuild -project ios/Halation65Live.xcodeproj -scheme Halation65Live \
  -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project ios/Halation65Live.xcodeproj -scheme Halation65Live \
  -destination 'platform=iOS Simulator,name=iPhone 16' test
```

模拟器名称应替换为本机可用设备；模拟器使用模拟采集。`project-ui.yml` / `Halation65UI` 是独立演示 UI，`project.yml` / `Halation65M0` 是 M0/M4 验证工程，三者分别记录验收。生成的 `.xcodeproj` 不入库。

[M5 Live 工作流](.github/workflows/ios-m5-live-build.yml)在指定分支 push 和手动触发时构建设备目标、打未签名 IPA 并执行模拟器测试；[M0 原生/验证工作流](.github/workflows/ios-m0-build.yml)及[独立 UI 工作流](.github/workflows/ios-ui-build.yml)仅手动触发。Windows 使用云端 IPA 经 Sideloadly 重签安装；未签名 IPA 不能直接安装。设备构建、模拟器测试和真机实测分别记录。

本地 Python 核验器回归可执行（需 Python 3）：

```sh
python -B -m unittest discover -s tests/m0 -p "test_*.py"
python -B -m unittest discover -s tests/m3 -p "test_*.py"
python -B -m unittest discover -s tests/ios_m2_step3 -p "test_*.py"
```

## 文档索引

- [收尾核对与遗留任务](doc/项目收尾核对与遗留任务清单.md) · [项目跟踪](TRACKING_LIST.md)
- [路线图](<doc/Halation65 iOS 项目节点安排与分模块独立开发路线图.md>) · [技术决策](doc/DECISIONS.md)
- [iOS 架构书](doc/iOS原生_Real-Time_LUT_影像引擎技术架构书.md) · [技术演进方案](doc/Halation65_当前方案路线与iOS平台技术演进方案书.md) · [目录职责](<doc/iOS 工程目录结构与核心模块职责说明文档.md>)
- [M0 指导书](<doc/specs/节点 M0 开发指导书_iOS 无 Mac 云打包与六项真机验证探针.md>)
- [M1 指导书](<doc/specs/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md>)
- [M2 指导书](<doc/specs/节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)
- [M3 指导书](<doc/specs/节点 M3 开发指导书：iOS 纯本机零拷贝预热编码、Pure Cinema 同源原声与防丢片录制引擎.md>)
- [M4 指导书](<doc/specs/节点 M4 开发指导书_iOS 相机控制_四态热控与硬件交互引擎.md>)
- [M0 记录](doc/record/M0/M0真机验证记录.md) · [M2 记录](doc/record/M2/) · [M3 结项](doc/record/M3/M3阶段结项记录.md) · [M4 复核](doc/record/M4-BuildB第四轮真机复核.md)

## 许可证

历史 README 标注 Apache-2.0；仓库尚无许可证全文，发布前需补齐确认。
