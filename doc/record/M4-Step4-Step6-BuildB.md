# M4 Step 4–6 / Build B

实现四态热控、15 秒恢复滞回、整数采集帧分频、热控/三脚架纯函数仲裁、1.5 秒渐暗与 0.25 秒唤醒、单一 idle timer 托管、去零偏运动双采样唤醒、硬件首按唤醒防误停、17.2 快门事件与 18.0 自定义 EV 滑块解耦。M1 色彩代码与 Pass 0/1 shader 保持冻结。

首页一次点击运行 Build B：自动重置控制，依次测试可用的 4K60/30/24、模拟四热态、暗场与三种唤醒门控、critical 封包、待机禁录、10 组交替启停。验证包 Release 专门启用 `M4_VALIDATION`；暗场与滞回为 3 秒，实际热态始终有最高保护优先级。普通非验证构建关闭该编译条件即可禁止注入。

每个阶段保存政策及显示审计；CSV 记录实际和注入热态/运动、分频、亮度、HUD、EDR、锁屏及按键遥测。结果报告、CSV、实际录像和显示统计自动保存至 Documents/M0Reports 并打成一个 ZIP，失败/取消/后台同样保留资料；完成自动打开分享。首次相机/麦克风权限由系统询问，应用不能代替授权。

纯逻辑回归在 GitHub Actions 的 ARM64 主机运行，包含 AE 单调、ND EV100、WB、仲裁、滞回、采样重复/缺失、唤醒、防连击与 10000 次并发 epoch 触发。CameraControlTests 随原有设备 XCTest bundle 编译。iOS IPA 使用现有无签名打包流程，安装沿用 Sideloadly 签名；CI 不具备用户证书时不能直接生成已签名直装包。

真实音量键/Camera Control、音量释放、触觉、拿起机身、屏幕黑闪与现场光学效果需要实体操作或观察，自动报告保留 PENDING，不用注入证据冒充通过。critical 小于 400ms 的标准按实测计时判定，不提前承诺。

应用图标使用用户最终指定的 doc/icon/icon.png，保持设计不变，生成不透明 sRGB PNG 与 iPhone AppIcon 资源。CI 封包核对 AppIcon 元数据与 Assets.car。

## 合入 main 与 M4 通过口径（2026-12-07）

`origin/codex/ios-m4-build-b` 与 `origin/codex/ios-m5-live` 已按该顺序合入 main。main 上原有三份架构/规范文档保留；与 M5 的共同文件保留 Build B 热控仲裁、硬件控制、VT 默认参数、六帧编码池和 M4 诊断/测试，同时收进 M5 UI、Live 接入及独立 `project-live.yml` / `project-ui.yml` 构建。

第四轮真机 4K60 吞吐已恢复约 60fps，残留 3 帧 inFlightDrops（开录 nominal 与 previewDivisor 3→1）。代码侧已把录制母片与预览 drawable 背压解耦：录制期不因 `nextDrawable` / 在途压力拒收相机母片，GPU 完成在串行队列 hop 前归还三票。Build B 契约与门禁回归覆盖该场景。

**通过口径**：M4 功能代码、契约校验和可在宿主执行的自动化回归按通过记。第四轮真机包仍是修复前证据；零 inFlightDrops / maxGap≤25ms 以及实体按键、拿起、触觉、屏幕观感必须用新包在真机与实体硬件上复验，本文件不补写未跑过的真机时间戳。
