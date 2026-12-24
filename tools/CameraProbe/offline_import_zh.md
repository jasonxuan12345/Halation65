# CameraProbe 离线汇总（Node 24 + 内置 SQLite）

## 准备

- 安装 Node.js 24+（已内置 `node:sqlite`，无需 npm 依赖）。
- 真机导出的 JSON：应用内「导出 JSON」或「另存 JSON」得到的 `camera_probe_report.json`。
- 截图：同目录下的 `probe_*.png`（批量截图输出）。

## 批量导入报告与截图

```powershell
cd tools\CameraProbe
node import.mjs batch D:\path\to\device_exports
```

- 递归扫描目录下所有 `.json` 探测报告与同目录 `probe*.png` 截图。
- 写入默认库 `data/probe_aggregate.db`。
- 相同机型+镜头+模式+分辨率+帧率配置会**去重**，`sources` 字段用 `;` 保留多条来源路径。

## 手录 CSV（无 JSON 时）

1. 复制 `templates/manual_devices.csv` 填写。
2. 表头必须与模板完全一致（中文列名）。
3. 「来源」列填写手录渠道（如机房、Borrow 机编号）；留空则使用 `--source` 参数。

```powershell
node import.mjs csv D:\path\manual.csv --source 手录-默认
```

重复行按配置去重，来源合并到 `probe_profile_rows.sources`。

## 自定义数据库路径

```powershell
node import.mjs batch D:\exports --db D:\work\all_devices.db
```

## 与 HAP 兼容版本

本工程**仅面向鸿蒙 6 与 7** 真机安装验证。

`build-profile.json5` 中 `targetSdkVersion` 为 `26.0.0`（编译/目标 API 26），`compatibleSdkVersion` 为 `6.0.0(20)`，即 HAP 可安装下发的**最低系统**为 HarmonyOS 6.0（API 20）。低于此版本的设备无法安装。

## 真机全屏翻页手录流程（无 JSON 导出时）

适用于机房逐台翻看能力、按页截图留存后再手填 CSV 的场景。

1. 在 **鸿蒙 6+** 真机安装 CameraProbe HAP，打开应用后点「重新探测」，等待状态就绪。
2. 点「**全屏翻页**」进入全屏截图翻页模式；底部条显示「上一页 / 页码 / 下一页 / 截本页」。
3. 用上一页、下一页浏览各页（概览、各镜头与模式明细）；可在某一页**停留**核对字段，再点「**截本页**」保存当前页 PNG 到应用沙箱 `files/probe_shots/probe_N.png`。
4. 若需一次保存全部页，可先退出全屏，点「**批量截图**」自动逐页写入同目录 `probe_1.png` … `probe_N.png`。
5. 将 `probe_*.png` 与导出的 `camera_probe_report.json`（若有「导出 JSON」）一并拷到 PC，用上文 **批量导入**；仅截图时按 **手录 CSV** 将屏上读到的机型、镜头、格式、分辨率等填入 `templates/manual_devices.csv` 后执行 `node import.mjs csv`。