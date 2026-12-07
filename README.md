# Halation65

Halation65 是一个面向 iPhone 的实时调色和视频录制项目。它以松下 LUMIX S9 的拍摄体验为参考，用两张调色查找表（LUT）组合基础色彩和创意风格，并在取景时预览红晕、暗角和胶片颗粒等效果。

目标平台为 iOS 17.0 及以上。iOS 18 及以上的特性按设备能力启用。iOS 工程计划使用 Xcode、Swift、Objective-C++ 和 Metal，并复用现有的 C++17 色彩引擎。

## 当前进度

2026年12月6日，**M3阶段完成（实测＋用户指定验收，保留跟踪项）**。本机HEVC录制、Pure Cinema、分片防丢片及Step1–5开发/CI已收口；M4活跃降载接口、编码满载和首帧偏黑修复取得真机验证，剩余Step5按用户指定验收PASS。未实测的Instruments/泄漏、长录相位等按来源保留，不写成五项硬门禁全量实测通过。下一阶段为M4相机控制。[M3阶段结项记录](doc/M3阶段结项记录.md) · [项目跟踪清单](TRACKING_LIST.md)

M0历史基线：M1 色彩核心与 Apple Log 输入已实现，iOS M0 工程通过 XcodeGen 和 GitHub Actions 云打未签名 IPA。2026 年 12 月 4 日，Batch 0 真机通过，Batch 1 功能通过；Batch 2 的 2×2 修复、热切完整性和 PoC 3 补测通过，按 DR-011 完成基本摸底。CPU/GPU 性能、计时归属、丢帧和精细标定转后续工程阶段，Batch 3 最小验证包已实现，已取得云构建双绿，真机结果待回传。虚拟化 M1 的耗时豁免仅作用于 CI，不改写真机实测。[M0 真机验证记录](doc/M0真机验证记录.md) · [原始材料](tests/m0/README.md)

色差按 DR-009 分开验收烘焙误差和 33³ 网格采样误差。[Step 5 实测记录](tests/native_color_unit/step5_seam_results.md) · [技术决策记录（DR-009）](doc/DECISIONS.md)

## 开发顺序

| 阶段 | 要完成的工作 |
| --- | --- |
| M1 色彩核心 | 完成 Step 5 的精度、零动态内存分配和性能验收。补齐 iOS 相机 Apple Log 输入到场景线性的转换，并确认 Base/Look LUT 统一使用 BT.1886 的 2.4 次幂解码。通过后打 Tag。 |
| iOS M0 真机验证 | 按 Batch 0→1→2→3 验证相机格式、10-bit 精度、LUT 切换、GPU、热控和编码。当前进展与放行结论见 [M0 真机验证记录](doc/M0真机验证记录.md)。 |
| iOS M2 Metal 渲染 | M0 全部通过后开工。实现零拷贝帧输入、三级微金字塔和空间三频段效果，交付 4K 编码像素缓冲与 1080p 预览。 |
| iOS M3 正式录制 | 阶段完成：预热HEVC、同源音频与防丢片；按实测＋用户指定验收收口，保留跟踪项。 |
| iOS M4 相机控制 | 下一阶段：高光优先AE、白平衡、防抖与热控，承接M3接口及保留项。 |
| iOS M5 UI与整体验收 | SwiftUI取景界面和V1.0整体验收。 |

M2 指导书可提前评审。设备能力、GPU 耗时和色度采样参数由 M0 实测确定。M2 用 M0 验证程序检查编码缓冲，M3 接入正式录制。[节点安排与验收路线图](<doc/Halation65 iOS 项目节点安排与分模块独立开发路线图.md>)

## 本地构建与测试

当前用 CMake 独立构建和测试 C++17 色彩核心。安装 CMake 3.14 或更高版本和支持 C++17 的编译器，然后在仓库根目录执行以下命令。[当前色彩核心](core/color/)

```sh
cmake -S tests/native_color_unit -B build/native_color_unit -DCMAKE_BUILD_TYPE=Debug
cmake --build build/native_color_unit --config Debug
cmake -E chdir build/native_color_unit ctest -C Debug --output-on-failure
```

这组命令运行 Debug 回归。Step 5 的烘焙耗时以 Release 测试为准。[测试目录](tests/native_color_unit/) · [Step 5 复测方法](tests/native_color_unit/step5_seam_results.md#性能)

iOS M0 使用 [ios/project.yml](ios/project.yml) 生成工程，由 [GitHub Actions](.github/workflows/ios-m0-build.yml) 在 Apple Silicon / Xcode 27 上构建未签名 IPA，Windows 端用 Sideloadly 重签安装。真机报告与 PNG 导出到 App 的 `Documents/M0Reports/`，回传材料归档到 [tests/m0](tests/m0/README.md)。各模块按节点加入现有目录。[iOS 工程目录与模块职责](<doc/iOS 工程目录结构与核心模块职责说明文档.md>)

## 开发文档

- [iOS 技术架构书](doc/iOS原生_Real-Time_LUT_影像引擎技术架构书.md)
- [iOS 平台演进方案](doc/Halation65_当前方案路线与iOS平台技术演进方案书.md)
- [M1 开发指导书](<doc/节点 M1 开发指导书_纯 C++17 确定性双 LUT 色彩科学引擎.md>)
- [iOS M2 Metal 开发指导书](<doc/节点 M2 开发指导书_iOS 平台 Metal 空间三频段与 SLC 双输出 GPU 渲染引擎.md>)
- [M1 Step 1–4 开发与验收记录](TRACKING_LIST.md)
- [M3阶段结项记录](doc/M3阶段结项记录.md)
- [M3 Step5开发与验收记录](doc/M3-Step5开发与验证记录.md)
- [M0 真机验证记录](doc/M0真机验证记录.md)
- [技术决策记录](doc/DECISIONS.md)

## 许可证

项目原 README 标注为 Apache-2.0。许可证全文待补充。
