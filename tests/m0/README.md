# M0 真机验证材料

本目录保存 2026-12-03 回传的真机原始报告、PNG 和 Review。阶段结论与待办以 [M0 真机验证记录](../../doc/M0真机验证记录.md) 为准；SHA-256 与大小见 [evidence_manifest.json](evidence_manifest.json)。

- `batch1/`：测试提交 `0833717`，原始 JSON、24 张条纹 PNG、功能 Review。最终报告关联其中 9 张，另外 15 张为较早拍摄的留档，不推断其未记录的测试配置。
- `batch2/`：测试提交 `58d8cd6`，原始 JSON、6 张调试 PNG，以及依据报告字段生成的门禁摘要。构建已通过，真机尚未放行。
- Batch 0 已由用户确认真机 PASS；本次回传中没有 Batch 0 原始 smoke JSON。

原始报告、图片和历史 Batch 1 Review 保留原内容。目录中的构建提交号标识实际被测 IPA，文档/归档提交号不替代它。Batch 1 历史 Review 的待办状态按其导出时点保留，后续进展记录在总验证记录中。

本目录通过 `.gitattributes` 保留 JSON/PNG 的原始字节，避免 Windows/macOS 换行转换使校验和失效。
