# Step4真机回传

先回传极速启停和正常25秒分片测试：`m3_step4_rapid_report.json`、`m3_step4_record_report.json`，以及各clip.movie对应的`recording_*.mov`。

极速启停有31条结果、30段MOV；NO_IDR分支应无文件。后台/闹钟/来电重复使用record按钮会覆盖JSON，请每次先导出到不同子目录。

停流、低空间及崩溃恢复操作见 [开发与验证记录](<../../../doc/record/M3/M3-Step4开发与验证记录.md>)。本目录仅保留本地真机回传，不自动上传GitHub。
