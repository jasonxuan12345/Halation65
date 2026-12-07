# M3 Step3 真机回传目录

将 App 导出的 `m3_step3_*_report.json` 和报告 `clip.movie` 指向的 MOV 放在这里，保持 MOV 原文件名。

先准备权限，运行标准30秒和PAD30秒，回放比较声音。AirPods、模拟停流、模拟无麦及真实拒绝权限冷启动的具体步骤见 [开发与验证记录](<../../../doc/record/M3/M3-Step3开发与验证记录.md>)。

同档同权限重测会覆盖 App 中的 JSON，请先导出上次报告。授权与拒绝权限报告文件名不同。

Windows 离线复核工具：`tests/m3/verify_step3_movies.py`。原始 MOV 为本地测试输入，不自动提交到 Git。
